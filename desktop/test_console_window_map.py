# SPDX-License-Identifier: GPL-2.0-or-later
"""Disposable compositor snapshots and a monochrome terminal for /layout."""
import curses
import os
import sys
import tempfile
from types import SimpleNamespace as NS
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import gi
gi.require_version('GtkLayerShell', '0.1')
import console_layout as layout
import console_plans as plans
import console_scenes as scenes
from console_art import Palette
from console_rich import width
from test_console_scenes import window


class WindowMap(unittest.TestCase):
    def setUp(self):
        self.wins = [window(19, pid=971862), window(20, 'LumenFiles', focused=False,
                     placement=[42, 1200, 900, 700, 450, 440, 400])]
        self.ws = Mock(workspaces=[dict(id=31+i, index=i, number=1+i, name=name, active=i == 0, windows=0)
                                   for i, name in enumerate(('Work', 'Workspace 2'))],
                       active=0, active_id=31, count=2, max_count=8)
        self.sw = Mock()
        self.sw.resolver.display_name.side_effect = lambda app, *_: app.removeprefix('Lumen')
        self.desktop = NS(workspaces=self.ws, switcher=self.sw, capture=Mock(), file_manager=Mock(),
                          notifications=Mock(), tile_pairs=NS(_next_restore_label=lambda: 123))
        self.desktop.notifications.private.return_value = False
        self.desktop.capture.locked.return_value = False
        self.desktop.file_manager._session_modal_blocking.return_value = False
        self.view = NS(palette=Palette('mono'), screen=Mock())
        self.rpc = self.enterContext(patch.object(layout.console_cli, 'rpc', side_effect=self.run_request))

    def run_request(self, argv):
        return scenes.handle(self.desktop, argv, self.wins)

    def snapshot(self):
        return self.run_request(['windows', 'layout'])

    def draw(self, panel, w=96, h=24):
        screen = [[' '] * w for _ in range(h)]

        def put(y, x, text, style='text'):
            self.assertTrue(0 <= y < h and 0 <= x < w-1 and x+width(text) <= w-1, (w, h, y, x, text))
            if isinstance(style, str):
                self.assertIn(style, self.view.palette.styles)
            screen[y][x:x+len(text)] = text

        panel.draw(self.view, put, h, w)
        return '\n'.join(''.join(line).rstrip() for line in screen)

    def test_live_tile_cuts_and_clipped_edges(self):
        self.wins[0]['tile'] = [81, 0, 0, 3600000, 4000000, 3000000]
        self.wins[1]['tile'] = [81, 0, 1, 3600000, 4000000, 3000000]
        left, right = self.snapshot()['views']
        self.assertEqual(left['frame'], [0, 0, 720, 900])
        self.assertEqual(right['frame'], [720, 0, 480, 900])
        self.assertEqual(layout._project(left['frame'], left['area'], 100, 25), (0, 0, 60, 25))
        self.assertEqual(layout._project(right['frame'], right['area'], 100, 25), (60, 0, 40, 25))
        self.assertEqual(layout._project([-12, -8, 42, 38], [100, 100], 20, 10), (0, 0, 6, 3))
        self.assertIsNone(layout._project([-30, 0, 10, 50], [100, 100], 20, 10))
        self.assertNotIn('right', left['positions'])
        self.wins[1].update(minimized=True)
        self.assertIsNone(self.snapshot()['views'][1]['frame'])

    def test_private_and_transient_windows_never_leave_shell(self):
        self.wins.extend([window(21, 'KeePassXC'), window(22, title='Private Browsing'),
                          window(23, protected=True), window(24, private=True),
                          window(25, transient=True, parent_id=19), window(26, omnipresent=True)])
        data = self.snapshot()
        self.assertEqual([v['id'] for v in data['views']], [19, 20])
        self.assertFalse(data['views'][0]['movable'])
        for token in ('Confidential', '971862', 'KeePass', 'placement', 'title', 'app_id'):
            self.assertNotIn(token, str(data))
        self.desktop.notifications.private.return_value = True
        self.assertTrue(self.snapshot()['redacted'])
        result = self.run_request(['windows', 'layout', data['revision'], 'focus', '19'])
        self.assertTrue(result['redacted'])
        self.sw.focus_view.assert_not_called()
        self.desktop.capture.locked.return_value = True
        with self.assertRaises(ValueError):
            self.snapshot()

    def test_revision_guards_replacement_and_destination(self):
        command = ['windows', 'layout', self.snapshot()['revision'], 'move', '19', '32']
        self.wins.reverse()
        self.run_request(command)
        self.ws.move_window.assert_called_once_with(19, index=1, follow=False)
        self.wins[1]['pid'] += 1
        with self.assertRaisesRegex(ValueError, 'changed'):
            self.run_request(command)
        command[2] = self.snapshot()['revision']
        self.ws.workspaces[1]['id'] += 1
        with self.assertRaisesRegex(ValueError, 'changed'):
            self.run_request(command)
        self.assertEqual(self.ws.move_window.call_count, 1)

    def test_review_pair_against_one_live_arrangement(self):
        self.wins[1]['app_id'] = 'LumenTerminal'
        rows = plans.parse('Put Terminal on the right and Editor on the left')
        plan = plans.prepare(rows, self.run_request)
        self.assertTrue(plan.ready, plan.report())
        self.assertEqual(len(plan.steps), 1)
        self.assertEqual(plan.steps[0].lines, ('Terminal @20 → right · DP-1', 'Editor @19 → left · DP-1'))
        self.assertFalse(plan.steps[0].reversible)
        plans.validate(plan, self.run_request)
        self.sw.send_command.assert_not_called()
        self.wins[0]['pid'] += 1
        with self.assertRaisesRegex(ValueError, 'changed'):
            plans.validate(plan, self.run_request)
        with self.assertRaisesRegex(ValueError, 'changed'):
            plans.apply_step(plan, 0, self.run_request)
        self.wins[0]['pid'] -= 1
        self.sw.sock = object()
        with self.assertRaisesRegex(ValueError, 'changed'):
            plans.apply_step(plan, 0, self.run_request)
        plan = plans.prepare(rows, self.run_request)
        self.desktop.notifications.private.return_value = True
        with self.assertRaisesRegex(ValueError, 'Hidden'):
            plans.apply_step(plan, 0, self.run_request)
        self.assertFalse(plans.prepare(rows, self.run_request).ready)
        self.desktop.notifications.private.return_value = False
        self.sw.send_command.assert_not_called()
        result = plans.apply_step(plan, 0, self.run_request)
        self.assertEqual(len(result['_verify']), 2)
        first, second = self.sw.send_command.call_args_list
        self.assertIn('restore_view 20 ', first.args[0])
        self.assertIn('123 0 1 3000000', first.args[0])
        self.assertIn('restore_view 19 ', second.args[0])
        self.assertIn('123 0 0 3000000', second.args[0])

    def test_ambiguous_unavailable_or_occupied_tiles_stay_blocked(self):
        def review(text):
            return plans.prepare(plans.parse(text), self.run_request)

        pair = 'Place Files left and Editor right'
        for text in ('Put Files left and Editor left', 'Place Editor left and Editor right',
                     'Snap Missing left', 'Snap Edit right', pair + ' and switch to workspace Work'):
            self.assertFalse(review(text).ready, text)
        for change in (dict(minimized=True), dict(workspace=1), dict(protected=True),
                       dict(placement=[88, 1200, 900, 90, 90, 630, 404])):
            with patch.dict(self.wins[0], change):
                self.assertFalse(review(pair).ready, change)
        self.wins.append(window(21))
        self.assertIn('@19, @21', review(pair).steps[0].error)
        self.assertTrue(review('Place Files left and @21 right').ready)
        self.wins[-1].update(private=True, tile=[81, 0, 1, 3600000, 4000000, 3000000])
        self.assertFalse(review('Tile Files left').ready)
        self.assertFalse(review(pair).ready)
        self.sw.send_command.assert_not_called()

    def test_placement_and_custom_inputs(self):
        prefix = ['windows', 'layout', self.snapshot()['revision']]
        for args in (['adjust', '19', '-100'], ['adjust', '19', 'wider', '2'],
                     ['tile', '19', 'untrusted'], ['focus', 'Editor']):
            with self.assertRaises(ValueError):
                self.run_request(prefix + args)
        self.sw.send_command.assert_not_called()
        self.run_request(prefix + ['adjust', '19', 'wider'])
        self.sw.send_command.assert_called_once_with('restore_view 19 42 1200 900 90 90 750 404 0 0')
        self.run_request(prefix + ['adjust', '19', 'center'])
        self.sw.send_command.assert_called_with('restore_view 19 42 1200 900 285 248 630 404 0 0')
        self.run_request(prefix + ['tile', '19', 'left'])
        self.assertIn('123 0 0 3000000', self.sw.send_command.call_args.args[0])
        self.wins[0]['maximized'] = True
        data = self.snapshot()
        self.assertEqual(data['views'][0]['frame'], [0, 0, 1200, 900])
        self.run_request(['windows', 'layout', data['revision'], 'tile', '19', 'restore'])
        self.sw.send_command.assert_called_with('restore_view 19 42 1200 900 90 90 630 404 0 0')

    def test_mouse_keyboard_filter_and_targets(self):
        panel = layout.Layout(self.view, [])
        text = self.draw(panel)
        self.assertIn('Editor', text)
        self.assertIn('Files', text)
        x, y, *_ = next(hit for hit in panel.hits if hit[-2:] == ('window', 1))
        with patch.object(curses, 'getmouse', return_value=(0, x, y, 0, curses.BUTTON1_CLICKED)):
            panel.key(self.view, curses.KEY_MOUSE)
        self.sw.focus_view.assert_not_called()
        self.assertEqual(panel.index, 1)
        self.wins.reverse()
        panel.refresh()
        self.assertEqual(panel.index, 0)
        panel.key(self.view, '\n')
        self.sw.focus_view.assert_called_once_with(20)
        panel.key(self.view, '/')
        for c in 'editor':
            panel.key(self.view, c)
        panel.key(self.view, curses.KEY_RIGHT)
        self.assertIn('Resize', self.draw(panel))
        panel.key(self.view, curses.KEY_DOWN)
        panel.key(self.view, '\n')
        panel.key(self.view, '\n')
        self.ws.move_window.assert_called_once_with(19, index=1, follow=False)
        panel.key(self.view, '\t')
        self.assertIn('No visible windows', self.draw(panel))
        self.ws.switch.assert_not_called()
        panel.key(self.view, 's')
        self.ws.switch.assert_called_once_with(ws_id=32)

    def test_menu_revocation_redaction_and_recovery(self):
        panel = layout.Layout(self.view, [])
        panel.key(self.view, curses.KEY_RIGHT)
        self.wins[0]['minimized'] = True
        panel.refresh()
        self.assertIsNone(panel.browser)
        self.assertEqual(panel.index, -1)
        panel.key(self.view, curses.KEY_RIGHT)
        panel.key(self.view, '\n')
        self.sw.focus_view.assert_not_called()
        panel.key(self.view, curses.KEY_DOWN)
        panel.key(self.view, curses.KEY_RIGHT)
        self.desktop.notifications.private.return_value = True
        panel.refresh()
        self.assertIsNone(panel.browser)
        self.assertIsNone(panel.data)
        self.assertFalse(panel.hits or panel.rows)
        self.assertNotIn('Editor', self.draw(panel))
        self.desktop.notifications.private.return_value = False
        self.rpc.side_effect = RuntimeError('sensitive upstream error')
        panel.refresh()
        self.assertIn('Desktop unavailable', self.draw(panel))
        self.rpc.side_effect = self.run_request
        panel.key(self.view, '\x12')
        self.assertIn('Editor', self.draw(panel))
        panel.close()
        self.assertIsNone(panel.next_tick)

    def test_console_dispatch_and_paste(self):
        from console_tui import Console
        home = self.enterContext(tempfile.TemporaryDirectory())
        self.enterContext(patch.dict(os.environ, HOME=home, XDG_CONFIG_HOME=home, XDG_STATE_HOME=home,
                                    NO_COLOR='1', LUMEN_REDUCED_MOTION='1'))
        self.enterContext(patch('console_tui.execute', return_value=dict(lines=['Work'], dnd=False, personal=False)))
        view = Console(Mock())
        view.screen.getmaxyx.return_value = (12, 24)
        view.panel = layout.Layout(view, [])
        view.draw()
        view.key(curses.KEY_DOWN)
        view.key(curses.KEY_RIGHT)
        view.draw()
        view.screen.get_wch.side_effect = iter('[200~\n\x1b[201~')
        self.assertTrue(view.read_paste())
        self.sw.focus_view.assert_not_called()
        view.key('\n')
        self.sw.focus_view.assert_called_once_with(20)
        view.key('\x1b')
        self.assertIsNone(view.panel)

    def test_delayed_placement_verification_hides_sharing_transition(self):
        argv = ['windows', 'layout', self.snapshot()['revision'], 'adjust', '19', 'wider']
        reply = Mock()
        self.sw.snapshot_session.side_effect = lambda callback: callback(self.wins)
        with patch.object(scenes.GLib, 'timeout_add') as timer:
            scenes.dispatch(self.desktop, argv, reply)
            reply.assert_not_called()
            self.desktop.notifications.private.return_value = True
            timer.call_args.args[1]()
        self.assertTrue(reply.call_args.args[0]['redacted'])
        self.assertNotIn('Editor', str(reply.call_args))

    def test_duplicate_labels_removal_and_mouse_focus(self):
        self.wins[1]['app_id'] = self.wins[0]['app_id']
        panel = layout.Layout(self.view, [])
        text = self.draw(panel, 76, 26)
        self.assertIn('@20 Editor', text)
        panel.key(self.view, curses.KEY_RIGHT)
        self.wins.pop(0)
        panel.refresh()
        panel.key(self.view, curses.KEY_RIGHT)
        panel.key(self.view, '\n')
        self.sw.focus_view.assert_not_called()
        self.draw(panel, 76, 26)
        x, y, *_ = next(hit for hit in panel.hits if hit[-2:] == ('window', 0))
        with patch.object(curses, 'getmouse', return_value=(0, x, y, 0, curses.BUTTON1_DOUBLE_CLICKED)):
            panel.key(self.view, curses.KEY_MOUSE)
        self.sw.focus_view.assert_called_once_with(20)

    def test_size_bounds_and_second_monitor(self):
        self.wins[1]['output'] = 'HDMI-2'
        panel = layout.Layout(self.view, [])
        self.assertNotIn('Files', self.draw(panel, 74, 28))
        panel.key(self.view, curses.KEY_DOWN)
        self.assertIn('HDMI-2', self.draw(panel, 74, 28))
        for w, h in ((24, 12), (25, 17), (56, 14), (78, 17), (110, 36)):
            self.draw(panel, w, h)
        panel.key(self.view, curses.KEY_RIGHT)
        self.draw(panel, 24, 12)
