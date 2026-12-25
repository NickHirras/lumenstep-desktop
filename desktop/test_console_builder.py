# SPDX-License-Identifier: GPL-2.0-or-later
"""Drive the editor and the shell timer with a disposable library and a fake seat."""
import curses
from datetime import datetime
import json
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import Mock, call, patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate()

from console_art import Palette
import console_automation as automation
import console_builder as builder
from console_rich import width
import console_workflows as workflows


EXAMPLE = 'Every weekday at 9am if on AC power silence notifications for 30 minutes'
UP, DOWN = curses.KEY_UP, curses.KEY_DOWN
ENTER, BACK = '\n', '\x1b'


class BuilderTests(unittest.TestCase):
    def setUp(self):
        root = self.enterContext(tempfile.TemporaryDirectory())
        self.enterContext(patch.dict(os.environ, HOME=root, XDG_CONFIG_HOME=root, XDG_STATE_HOME=root,
                                     NO_COLOR='1', LUMEN_MCP_SESSION_TOKEN='', LUMEN_REDUCED_MOTION='1'))
        self.file = Path(root)/'lumenstep/schedules/Focus.json'
        self.status = {'sharing': False}
        self.rpc = self.enterContext(patch('console_cli.rpc', side_effect=self.serve))
        self.clock = self.enterContext(patch('console_automation.datetime'))
        self.handle = self.enterContext(patch('console_services.handle'))
        self.desktop = d = Mock()
        d.capture.locked.return_value = d.notifications.private.return_value = False
        d.file_manager._session_modal_blocking.return_value = False
        d.settings.power_controls.state = {'acOnline': True}
        d.workspaces.workspaces = [dict(id=1), dict(id=2)]
        d.workspaces.active = 0
        self.timer = automation.Scheduler(d)
        self.view = Mock(record=False, palette=Palette('mono'))
        self.view.private_desktop.return_value = True

    def serve(self, argv):
        if argv == ['status']:
            return self.status
        self.assertEqual(argv, ['power'])
        return self.desktop.settings.power_controls.state

    def draw(self, h=24, w=80):
        visible = []
        def put(y, x, value, style):
            self.assertIn(y, range(h))
            self.assertGreaterEqual(x, 0)
            self.assertLess(x+width(value), w, (y, x, value))
            self.assertTrue(value.isprintable())
            if isinstance(style, str):
                self.assertIn(style, self.view.palette.styles)
            visible.append(value)
        self.panel.draw(self.view, put, h, w)
        return '\n'.join(visible)

    def keys(self, *keys):
        for key in keys:
            self.panel.key(self.view, key)
            self.draw(12, 24)
            self.draw()

    def tick(self, day, hour=9, minute=0):
        self.clock.now.return_value = datetime(2026, 1, day, hour, minute)
        self.assertTrue(self.timer.tick())

    def draft(self):
        self.assertTrue(builder.route(self.view, EXAMPLE))
        self.panel = self.view.panel

    def read(self):
        return automation.read('Focus')[0]

    def test_templates_match_whole_request_and_never_dispatch(self):
        for text, expected in (
                (EXAMPLE, ('Focus', '09:00', True, True, [['quiet', '30m']])),
                ('Use dark mode daily at 12am.', ('Appearance', '00:00', False, False, [['theme', 'dark']])),
                ('Every day at 12:30 PM, turn off do not disturb', ('Focus', '12:30', False, False, [['quiet', 'off']])),
                ('Run Early Meeting weekdays at 08:45 when plugged in', ('Early Meeting', '08:45', True, True, [])),
                ('Switch to light mode and mute notifications for 1h every weekday at 7am',
                 ('Focus', '07:00', True, False, [['theme', 'light'], ['quiet', '1h']]))):
            self.assertEqual(builder.request(text), expected, text)
        for text in ('/automate', 'run Foo', 'open Terminal daily at 4pm', 'use dark mode daily at 9am and quit',
                     'run a; rm daily at 09:00', 'daily at 10am mute notifications\n/theme light',
                     'daily at 9am mute notifications if on battery', 'remind me to use dark mode daily at 9am'):
            self.assertFalse(builder.route(self.view, text), text)
        for text in ('run Focus daily at 24:00', 'use dark mode weekdays at 13pm',
                     'mute notifications for 25h daily at 9am', 'use dark mode and use light mode daily at 9am'):
            with self.assertRaises(ValueError):
                builder.route(self.view, text)
        self.draft()
        self.assertIn('Weekdays at 09:00', self.draw())
        self.keys('d')
        self.assertIn('AC power detected', self.draw())
        self.assertIn('/quiet 30m', self.draw())
        self.keys(ENTER, 'e', ENTER)
        self.assertTrue(self.panel.review)
        self.panel.paste('y')
        self.keys(BACK, 'y')
        self.assertFalse(self.file.parent.exists())
        self.handle.assert_not_called()

    def test_guided_edits_save_off_enable_disable_and_history(self):
        self.panel = builder.Builder(self.view, [])
        self.keys(ENTER, *'Focus', ENTER, ENTER, DOWN, ENTER, '\x15', *'26:75', ENTER)
        self.assertIn('HH:MM', self.panel.note)
        self.keys('\x15', *'21:05', ENTER, DOWN, ENTER, DOWN, ENTER)
        self.assertEqual((self.panel.when, self.panel.weekdays, self.panel.ac), ('21:05', False, True))
        self.keys(DOWN, ENTER, DOWN, ENTER, DOWN, ENTER, curses.KEY_END, ENTER, *'25h', ENTER)
        self.assertIn('24 hours', self.panel.note)
        self.keys('\x15', *'20m', ENTER)
        self.assertEqual(self.panel.steps, [['theme', 'dark'], ['quiet', '20m']])
        self.keys(ENTER, curses.KEY_END, UP, ENTER)
        self.assertEqual(self.panel.steps[0], ['quiet', '20m'])
        self.keys('s', 'y')
        self.assertEqual(self.read()['state'], 'disabled')
        self.assertFalse(workflows.location('Focus').exists())
        self.tick(1, 21, 4)
        self.tick(1, 21, 5)
        self.handle.assert_not_called()
        self.keys('e', 'y', ENTER)
        self.assertIn('Disable', self.panel.note)
        self.tick(2, 21, 4)
        self.tick(2, 21, 5)
        self.keys('h')
        self.assertIn('Completed · 2/2', self.draw())
        self.keys(BACK, 'e', BACK)
        self.assertEqual(self.read()['state'], 'armed')
        self.keys('e', 'y')
        self.assertEqual(self.read()['state'], 'disabled')
        self.keys(BACK, DOWN, ENTER, 'h')
        self.assertIn('Completed · 2/2', self.draw())
        self.assertEqual(self.file.stat().st_mode & 0o777, 0o600)

    def test_confirm_requires_visible_review_and_private_seat(self):
        self.draft()
        self.panel.key(self.view, 'e')
        self.assertIn('More', self.draw(12, 24))
        self.panel.key(self.view, 'y')
        self.assertFalse(self.file.exists())
        self.panel.key(self.view, curses.KEY_END)
        self.assertIn('y Confirm', self.draw(12, 24))
        self.panel.paste('y')
        self.assertFalse(self.file.exists())
        self.status['locked'] = True
        self.keys('y')
        self.assertFalse(self.file.exists())
        self.status.pop('locked')
        self.keys('e')
        self.view.private_desktop.return_value = False
        self.keys('y')
        self.assertFalse(self.file.exists())
        with self.assertRaises(ValueError):
            self.draft()
        self.view.private_desktop.return_value = True
        with patch.dict(os.environ, LUMEN_MCP_SESSION_TOKEN='fake'), self.assertRaises(ValueError):
            self.draft()

    def test_stale_reviews_and_forbidden_workflows(self):
        for i, step in enumerate((['open', 'Terminal'], ['settings', 'set', 'appearance.mode', 'dark'],
                                  ['audio', 'mute'], ['quiet', '2d'], ['theme', 'invalid'])):
            workflows.save(str(i), [step])
            with self.assertRaises(ValueError):
                builder.Builder(self.view, [str(i)])
        workflows.save('Focus', [['quiet', '30m']])
        self.assertTrue(builder.route(self.view, 'Run Focus every weekday at 9am'))
        self.panel = self.view.panel
        self.keys('e')
        workflows.location('Focus').write_text('[["theme","dark"]]')
        self.keys('y')
        self.assertIn('changed', self.panel.note)
        self.assertFalse(self.file.exists())
        self.panel = builder.Builder(self.view, ['Focus'])
        self.keys('e', 'y', 'e')
        other = automation.read('Focus')
        automation.disable('Focus', other)['apply']()
        self.keys('y')
        self.assertIn('changed', self.panel.note)
        self.panel = builder.Builder(self.view, ['Focus'])
        self.keys('e')
        automation.schedule(['stop', 'Focus'])['apply']()
        automation.schedule(['daily', '08:00', 'Focus'])['apply']()
        self.keys('y')
        self.assertIn('changed', self.panel.note)
        self.assertEqual(self.read()['when'], '08:00')
        self.draft()
        self.assertEqual(self.panel.name, 'Focus 2')

    def test_weekend_missing_power_lock_and_no_catchup(self):
        self.draft()
        self.keys('e', 'y')
        self.tick(2, 8, 59)
        self.tick(2)
        self.tick(3)
        self.tick(4)
        self.assertEqual(self.handle.call_count, 1)
        for day, power in enumerate(({}, {'acOnline': False}, {'acOnline': 1}), 5):
            self.desktop.settings.power_controls.state = power
            self.tick(day)
            self.desktop.settings.power_controls.state = {'acOnline': True}
            self.tick(day, 8, 59)
            self.tick(day)
        self.assertEqual([r[1] for r in self.read()['history']], ['done'] + ['skipped']*3)
        self.desktop.capture.locked.return_value = True
        self.tick(8)
        self.desktop.capture.locked.return_value = False
        self.tick(8)
        self.assertEqual(self.handle.call_count, 1)
        self.tick(9)
        self.assertEqual(self.handle.call_count, 2)

    def test_partial_failure_attention_interruption_and_legacy(self):
        steps = [['theme', 'dark'], ['quiet', '30m']]
        workflows.save('Focus', steps)
        automation.schedule(['daily', '09:00', 'Focus'])['apply']()
        rule = self.read()
        self.file.write_text(json.dumps({k: rule[k] for k in automation._BASE}))
        self.handle.side_effect = [None, RuntimeError('private value')]
        self.tick(1, 8, 59)
        self.tick(1)
        self.tick(2)
        rule = self.read()
        self.assertEqual(rule['state'], 'failed')
        self.assertEqual(rule['history'][0][1:], ['failed', 1, steps])
        self.assertNotIn('private value', self.file.read_text())
        notice = self.desktop.notifications.notify
        notice.assert_called_once()
        self.assertNotIn('Focus', str(notice.call_args))
        self.assertIn('/automate', str(notice.call_args))
        self.panel = builder.Builder(self.view, ['Focus'])
        self.keys('h')
        self.assertIn('1/2', self.draw())
        rule.update(state='running', completed=0)
        self.file.write_text(json.dumps(rule))
        self.tick(3)
        self.tick(4)
        self.assertEqual(self.read()['state'], 'interrupted')
        self.assertEqual(notice.call_count, 2)
        self.assertEqual(self.handle.call_args_list, [call(self.desktop, step) for step in steps])

    def test_event_guard_pointer_and_malformed_file(self):
        self.draft()
        self.draw()
        y = next(y for y, index in self.panel.cells.items() if index == 0)
        with patch('curses.getmouse', return_value=(0, 2, y, 0, curses.BUTTON1_DOUBLE_CLICKED)):
            self.keys(curses.KEY_MOUSE)
        self.assertEqual(self.panel.choice, 'WHEN')
        self.keys(curses.KEY_END, UP, ENTER, 'e', 'y')
        self.assertEqual(self.read()['when'], 'workspace')
        self.tick(1)
        self.desktop.settings.power_controls.state = {}
        self.desktop.workspaces.active = 1
        self.tick(1)
        self.desktop.settings.power_controls.state = {'acOnline': True}
        self.tick(1)
        self.handle.assert_not_called()
        rule = self.read()
        for change in (dict(weekdays=True), dict(ac=0), dict(history=['bad']), dict(extra=True),
                       dict(steps=[['open', 'Mail']]), dict(steps=[['quiet', 'on'], ['quiet', 'off']])):
            self.file.write_text(json.dumps(dict(rule, **change)))
            self.desktop.workspaces.active ^= 1
            self.tick(1)
            with self.assertRaises(ValueError):
                self.read()
        self.handle.assert_not_called()

    def test_mid_run_privacy_loss_defers_notice_without_retriggering(self):
        steps = [['theme', 'dark'], ['quiet', '30m']]
        automation.review('Focus', '09:00', False, True, steps, enable=True)['apply']()
        automation.review('Alert', 'notifications', False, False, [['quiet', 'off']], enable=True)['apply']()
        self.panel = builder.Builder(self.view, ['Focus'])
        d = self.desktop
        d.notifications.counts.return_value = (0, 0)
        self.tick(1, 8, 59)
        def share(*_):
            d.notifications.private.return_value = True
        self.handle.side_effect = share
        self.tick(1)
        self.assertEqual(self.read()['state'], 'blocked')
        d.notifications.notify.assert_not_called()
        d.notifications.private.return_value = False
        self.tick(1)
        d.notifications.notify.assert_called_once()
        d.notifications.counts.return_value = (0, 1)
        self.tick(1)
        self.handle.assert_called_once_with(d, steps[0])
        self.keys('h')
        self.assertIn('privacy change · 1/2', self.draw())
        self.assertFalse(self.panel.enabled)

    def test_bounded_history_keeps_old_steps_when_edited(self):
        self.draft()
        self.keys('e', 'y')
        self.tick(1, 8, 59)
        for day in range(1, 29):
            self.tick(day)
        before = self.read()['history']
        self.assertEqual(len(before), 12)
        self.keys('e', 'y', DOWN, DOWN, ENTER, ENTER, 's', 'y')
        self.assertEqual(self.read()['steps'], [['theme', 'light']])
        self.assertEqual(self.read()['history'], before)
        self.assertEqual(before[-1][3], [['quiet', '30m']])

    def test_console_list_and_paste_dispatch(self):
        from console_tui import Console
        state = dict(self.status, lines=['Desk'], personal=False, dnd=False)
        with patch('console_tui.execute', return_value=state), patch('console_home.cache_summary'):
            view = Console(Mock())
            view.screen.getmaxyx.return_value = 24, 80
            builder.route(view, EXAMPLE)
            for key in ('d', BACK, 'e'):
                view.draw()
                view.key(key)
            view.draw()
            view.screen.get_wch.side_effect = list('[200~y\n\x1b[201~')
            self.assertTrue(view.read_paste())
            self.assertFalse(self.file.exists())
            view.key('y')
            self.assertEqual(self.read()['state'], 'armed')
            view.key(BACK)
            self.assertIsNone(view.panel)
