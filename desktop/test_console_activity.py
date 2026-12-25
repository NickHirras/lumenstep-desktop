# SPDX-License-Identifier: GPL-2.0-or-later
"""In-memory activity, keyboard and pointer paths and a disposable plan backend."""
import curses
import os
import sys
from types import SimpleNamespace as NS
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import console_activity as activity
from console_art import Palette
from console_plan_view import Planner
import console_plans as plans
from console_rich import width
import test_console_plan_guard as guard


class ActivityTest(unittest.TestCase):
    def setUp(self):
        self.view = NS(activity=[], plan_undo=[], planner=None, private_desktop=lambda: True,
                       set_line=Mock(), status=Mock(), screen=Mock(), palette=Mock())

    def panel(self, *args):
        self.p = activity.Activity(self.view, list(args))
        return self.p

    def draw(self, h=20, w=90):
        result = []

        def put(y, x, line, style):
            self.assertTrue(0 <= y < h and 0 <= x < w and x+width(line) <= w, (y, x, line))
            result.append(line)
        self.p.draw(self.view, put, h, w)
        return '\n'.join(result)

    def key(self, key):
        return self.p.key(self.view, key)

    def finish(self, planner):
        while planner.running:
            planner.future.exception(timeout=2)
            planner.tick(self.view)

    def test_private_data_and_retention(self):
        secret = 'PRIVATE-MARKER'
        v = self.view
        for verb in ('ask', 'notify', 'logs', 'history', 'files', 'clipboard', 'status', 'help'):
            activity.record(v, [verb, secret], dict(lines=[secret]))
        for flag in ('preview', 'error', 'redacted'):
            activity.record(v, ['theme', 'dark'], {flag: True})
        activity.record(v, ['scene', 'apply', secret, '--dry-run'], dict(changes=[secret]))
        self.assertFalse(v.activity)
        for argv in (['scene', 'apply', secret], ['notes', secret], ['workspace', 'switch', secret],
                     ['audio', 'use', secret], ['windows', 'tile', secret, 'left'], ['open', secret],
                     ['desk', secret], ['bluetooth', 'connect', secret]):
            data = dict(lines=[secret], changes=[secret], before=secret, undo_label=secret, undo='opaque')
            activity.record(v, argv, data)
            self.assertNotIn('undo', data)
            self.assertNotIn('undo_label', data)
        self.assertNotIn(secret, repr(v.activity))
        self.assertNotIn('opaque', repr(v.activity))
        self.assertTrue(all(not e.draft for e in v.activity))
        for query in (secret, 'opaque'):
            self.assertEqual(self.panel(query).browser.visible, [])
        for _ in range(132):
            activity.build(v, 'build', 0)
        self.assertEqual(len(v.activity), 128)
        self.assertTrue(all(e.title == 'Theme build' for e in v.activity))

    def test_search_draft_and_pointer(self):
        self.panel()
        self.assertIn('No activity', self.draw(12, 24))
        activity.record(self.view, ['theme', 'dark'], dict(before='light', undo='a'))
        activity.build(self.view, 'packages', 2)
        activity.build(self.view, 'kit-test', None)
        b = self.panel().browser
        rendered = self.draw()
        self.assertIn('light → dark', rendered)
        self.assertIn('Undo', rendered)
        self.assertIn('Today', rendered)
        self.key(curses.KEY_DOWN)
        anchor = b.selected
        self.key('\x06')
        for c in 'DARK undo':
            self.key(c)
        self.assertEqual(len(b.visible), 1)
        self.key('\n')
        self.assertIn(b.selected.when.strftime('%Y-%m-%d  %H:%M:%S'), self.draw())
        self.assertEqual(self.key('r'), ('draft', '/theme dark'))
        self.key('\x1b')
        self.assertEqual(b.query, 'DARK undo')
        self.key('\x1b')
        self.assertIs(b.selected, anchor)
        self.p.paste('bad\ny')
        self.assertIn('No matches', self.draw())
        self.assertIsNone(self.key('u'))
        self.assertIsNone(self.view.planner)
        self.key('\x1b')
        self.draw(12, 24)
        with patch('curses.getmouse', return_value=(0, 4, 5, 0, curses.BUTTON1_DOUBLE_CLICKED)):
            self.key(curses.KEY_MOUSE)
        self.assertIn('Exit status 2', self.draw(12, 24))
        self.assertEqual(self.key('r'), ('draft', '/build packages'))
        self.assertIsNone(self.view.planner)

    def test_compact_mono_scrollbar_and_context_menu_do_not_dispatch(self):
        self.view.palette = Palette('mono')
        for _ in range(12):
            activity.record(self.view, ['quiet', 'on'], dict(undo='opaque'))
        b = self.panel().browser
        self.draw(12, 24)
        x, y = max(b.track, key=b.track.get)
        with patch('curses.getmouse', return_value=(0, x, y, 0, curses.BUTTON1_DOUBLE_CLICKED)):
            self.key(curses.KEY_MOUSE)
        self.assertIs(b.selected, self.view.activity[-1])
        self.assertFalse(self.p.detail)
        self.draw(12, 24)
        with patch('curses.getmouse', return_value=(0, 4, 4, 0, curses.BUTTON3_CLICKED)):
            self.key(curses.KEY_MOUSE)
        self.assertIn('Review undo', self.draw(12, 24))
        self.p.paste('y')
        self.key(curses.KEY_LEFT)
        self.assertFalse(b.stack)
        self.assertIsNone(self.view.planner)

    def test_unchanged_scene_has_no_activity_entry(self):
        fetch = Mock(return_value=dict(scenes=['Studio'], lines=['Already arranged'], revision='1', changes=[]))
        planner = Planner(fetch, plans.prepare([['scene', 'apply', 'Studio']], fetch))
        planner.key(self.view, '\n')
        planner.key(self.view, 'y')
        self.finish(planner)
        self.assertEqual(planner.outcomes[0][0], 'No change')
        self.assertFalse(self.view.activity)

    def test_plan_and_cancelled_undo_preserve_other_receipts(self):
        v = self.view
        fetch = Mock(side_effect=lambda a: dict(lines=['PRIVATE'], revision='1', undo=a[-1], undo_label='PRIVATE'))
        plan = plans.prepare([['theme', 'dark'], ['quiet', 'on']], fetch)
        p = Planner(fetch, plan, private=True)
        p.key(v, '\n')
        p.key(v, 'y')
        self.finish(p)
        row, = v.activity
        self.assertEqual(len(row.receipts), 2)
        self.assertNotIn('PRIVATE', repr(row))
        self.assertFalse(row.draft)
        self.panel('quiet')
        self.key(curses.KEY_RIGHT)
        self.assertIn('Review undo', self.draw())
        self.key(curses.KEY_DOWN)
        fetch.reset_mock()
        with patch('console_cli.rpc', fetch):
            self.assertEqual(self.key('\n'), 'back')
        p = v.planner
        self.assertEqual(p.phase, 'undo')
        p.key(v, '\n')
        v.private_desktop = lambda: False
        p.key(v, 'y')
        fetch.assert_not_called()
        v.private_desktop = lambda: True
        p.key(v, 'y')
        p.key(v, '\x1b')
        self.finish(p)
        fetch.assert_called_once_with(['_plan', 'undo', 'on'])
        self.assertNotIn('PRIVATE', repr(p.outcomes))
        self.assertEqual([r.token for r in row.receipts], ['dark'])
        self.assertEqual([r.token for r in v.plan_undo], ['dark'])
        self.assertEqual(row.summary, 'Partial undo')
        p = Planner(fetch, receipts=v.plan_undo)
        p.key(v, 'y')
        self.finish(p)
        self.assertFalse(v.plan_undo or row.receipts)
        self.assertEqual(row.summary, 'Undone')

    def test_no_retry_after_unknown_outcome_or_revision_failure(self):
        for message in ('Connection lost.', 'Target changed.'):
            rpc = Mock(side_effect=RuntimeError(message))
            with self.assertRaises(RuntimeError):
                activity.execute(['quiet', '15m'], rpc)
            rpc.assert_called_once()
        rpc = Mock(side_effect=[RuntimeError('Review the plan action before applying it.'), dict(lines=[])])
        self.assertEqual(activity.execute(['theme', 'dark'], rpc), dict(lines=[]))
        self.assertEqual(rpc.call_args.args[0], ['theme', 'dark'])

    def backend(self):
        fixture = guard.PlanGuard()
        fixture.setUp()
        self.addCleanup(fixture.doCleanups)
        return fixture

    def test_direct_commands_guard_later_changes_and_keep_normal_reply(self):
        g = self.backend()
        v = self.view
        v.plan_undo = [plans.Receipt('Another plan', 'unrelated')]
        args = ['theme', 'dark']
        result = activity.execute(args, g.server.handle)
        activity.record(v, args, result)
        self.assertEqual(result, dict(lines=['appearance.mode  dark'], key='appearance.mode', value='dark'))
        row, = v.activity
        activity.record(v, args, activity.execute(args, g.server.handle))
        self.assertEqual(v.activity, [row])
        g.settings.appearance.set_mode('auto')
        self.panel()
        with patch('console_cli.rpc', g.server.handle):
            self.key('u')
        v.planner.key(v, '\x1b')
        self.assertTrue(row.receipts)
        with patch('console_cli.rpc', g.server.handle):
            self.key('u')
        v.planner.key(v, 'y')
        self.finish(v.planner)
        self.assertEqual(row.summary, 'Undo failed')
        self.assertFalse(row.receipts)
        self.assertEqual(g.settings.appearance.state['mode'], 'auto')
        self.assertEqual(v.plan_undo[0].token, 'unrelated')
        quiet = activity.execute(['quiet', '30m'], g.server.handle)
        self.assertTrue(quiet['dnd'])
        g.undo(quiet)
        self.assertFalse(g.store.dnd)
        with self.assertRaisesRegex(ValueError, 'expired'):
            g.undo(quiet)
        with self.assertRaisesRegex(ValueError, 'Unsupported'):
            g.server.handle(['_plan', 'command', 'power', 'keep-unlocked', '1h'])

    def test_direct_audio_and_power(self):
        g = self.backend()
        device = dict(id='a', label='PRIVATE', volume=20, mute=False)
        g.settings.data['sink'] = dict(devices=[device], selected=device)
        with self.assertRaisesRegex(ValueError, 'default device'):
            activity.execute(['audio', 'volume', '50', '@sink-stale'], g.server.handle)
        g.settings.set_media_volume.assert_not_called()
        target = g.server.handle(['audio'])['outputs'][0]['target']
        args = ['audio', 'volume', '50', target]
        data = activity.execute(args, g.server.handle)
        self.assertEqual(data['device_list'], 'audio')
        activity.record(self.view, args, data)
        row, = self.view.activity
        self.assertIn('20% → 50%', row.title)
        self.assertEqual(row.status, 'Requested')
        self.assertNotIn('PRIVATE', repr(row))
        device['volume'] = 50
        plans.undo(row.receipts[0], g.server.handle)
        g.settings.set_media_volume.assert_called_with('sink', 20)
        other = dict(device, id='b', label='Desk Speakers')
        g.settings.data['sink']['devices'].append(other)
        route = activity.execute(['audio', 'use', 'Desk', 'Speakers'], g.server.handle)
        g.settings.set_media_device.assert_called_once_with('sink', 'b')
        g.settings.data['sink']['selected'] = other
        g.undo(route)
        g.settings.set_media_device.assert_called_with('sink', 'a')
        controls = g.power()
        data = activity.execute(['power', 'brightness', '40'], g.server.handle)
        self.assertEqual(data['before'], '60%')
        controls.state['brightness'] = 50
        with self.assertRaisesRegex(ValueError, 'later'):
            g.undo(data)
        controls.state.update(stayAwakeMode='unlocked', stayAwakeDuration='1h', stayAwakeRemaining=1200)
        args = ['power', 'awake', 'off']
        result = g.apply(*args)
        self.assertIsNone(activity.change(args, result).receipt)
        controls.state.update(stayAwakeMode='unlocked', stayAwakeDuration='1h', stayAwakeRemaining=1200)
        self.assertNotIn('undo', activity.execute(args, g.server.handle))

    def test_direct_workspace_preserves_number_resolution_and_later_switches(self):
        g = self.backend()
        for i, desk in enumerate(g.ws.workspaces):
            desk['number'] = i+1
        data = activity.execute(['workspace', 'switch', '2'], g.server.handle)
        g.ws.switch.assert_called_once_with(ws_id=2)
        g.ws.active_id = 2
        g.ws.last_switch['seq'] += 3
        with self.assertRaisesRegex(ValueError, 'later'):
            g.undo(data)
        g.ws.switch.assert_called_once()

    def test_scene_revision_and_expiry(self):
        g = self.backend()
        v = self.view

        def rpc(argv):
            return guard.scenes.handle(g.desktop, argv, [])

        rpc(['scene', 'save', 'PRIVATE'])
        args = ['scene', 'apply', 'PRIVATE']
        for mode in ('dark', 'auto'):
            g.settings.appearance.set_mode(mode)
            revision = rpc([*args, '--dry-run'])['revision']
            cmd = [*args, '--revision', revision]
            activity.record(v, cmd, activity.execute(cmd, rpc))
        current, older = v.activity
        self.assertFalse(older.receipts)
        self.assertEqual(older.summary, 'Undo expired')
        self.assertNotIn('PRIVATE', repr(v.activity))
        plans.undo(current.receipts[0], rpc)
        self.assertEqual(g.settings.appearance.state['mode'], 'auto')
        with self.assertRaisesRegex(ValueError, 'replaced'):
            plans.undo(current.receipts[0], rpc)
