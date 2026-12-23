# SPDX-License-Identifier: GPL-2.0-or-later
"""Home uses disposable stores, synthetic shell replies and no SSH process."""
import curses
from datetime import datetime
import os
from pathlib import Path
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import console_automation as automation
from console_art import Palette
import console_home as home
import console_remote
from console_rich import width
from console_sessions import Sessions
import console_workflows as workflows


class HomeTests(unittest.TestCase):
    def setUp(self):
        root = self.enterContext(tempfile.TemporaryDirectory())
        self.root = Path(root)
        self.enterContext(patch.dict(os.environ, HOME=root, XDG_CONFIG_HOME=root,
                                     XDG_RUNTIME_DIR=root, XDG_STATE_HOME=root, NO_COLOR='1',
                                     LUMEN_MCP_SESSION_TOKEN=''))
        self.state = dict(sharing=False, personal_login=False, job_count=1, new=3, attention=1)
        self.library = dict(total=2, counts={'Needs answer': 1, 'Completed': 1}, threads=[
            dict(id='t-0123abcd', title='Private notes', running=False, state='Completed'),
            dict(id='t-abcdef00', title='東京', running=True, state='Needs answer')])
        self.fetch = self.enterContext(patch('console_cli.execute',
            side_effect=lambda argv: {('status',): self.state, ('chats',): self.library}[tuple(argv)]))
        self.enterContext(patch('console_cli.rpc', return_value=self.state))
        self.ssh = self.enterContext(patch('console_remote.subprocess.Popen', side_effect=AssertionError))
        self.sample = self.enterContext(patch('console_home.Samples.system', autospec=True, side_effect=AssertionError))
        self.view = SimpleNamespace(sessions=Sessions(), picks={}, palette=Palette('mono'), screen=Mock())
        self.path = self.root/'lumenstep'/'console'/'home.json'

    def select(self, panel, draft):
        panel.key(self.view, curses.KEY_HOME)
        for row in panel.rows:
            if row.draft == draft:
                self.assertEqual(panel.rows[panel.index], row)
                return
            panel.key(self.view, curses.KEY_DOWN)
        self.fail(draft)

    def test_cached_summary_never_polls_or_keeps_names(self):
        console_remote.change(['add', 'Mars', 'user@private.invalid'])['apply']()
        home.cache_summary(self.view, self.state)
        self.fetch.assert_called_once_with(['chats'])
        self.fetch.reset_mock()
        for w in (66, 80, 120):
            self.view.picks = {}
            def put(y, x, text, style):
                self.assertLess(x+width(text), w)
                self.assertIn(y, range(10, 14))
            self.assertTrue(home.draw_summary(self.view, put, 10, 4, w))
            commands = [cmd for row in self.view.picks.values() for _, cmd in row]
            self.assertIn('/home', commands)
            self.assertIn('/notifications open', commands)
        self.assertFalse(home.draw_summary(self.view, put, 10, 3, 80))
        self.assertNotIn('Private', str(self.view.home_summary))
        self.assertNotIn('Mars', str(self.view.home_summary))
        self.assertIn('1 waiting', str(self.view.home_summary))
        self.fetch.assert_not_called()
        self.assertFalse(self.path.exists())

    def test_metrics_require_personal_login_and_reset_after_sharing(self):
        def sample(samples, battery):
            for key, value in zip(('CPU', 'Memory', 'Disk', 'Battery'),
                                  (17 if samples.series['CPU'] else None, 48, 32, battery)):
                samples.series[key].append(value)
        self.sample.side_effect = sample
        self.state.update(personal_login=True, battery=82)
        panel = home.Home(self.view, [])
        self.assertIn('RAM 48% · Disk 32%', str(self.view.home_summary))
        self.assertIn('CPU —', panel.rows[0].label)
        panel.refresh()
        self.assertIn('CPU 17%', panel.rows[0].label)
        self.assertIn('Battery 82%', panel.rows[0].label)
        self.state['sharing'] = True
        panel.refresh()
        self.assertEqual(self.sample.call_count, 2)
        self.state['sharing'] = False
        panel.refresh()
        self.assertIn('CPU —', panel.rows[0].label)

    def test_prompt_integration_opens_notification_history(self):
        from console_tui import Console
        self.state.update(lines=['Desk'], dnd=False, personal=False)
        screen = Mock()
        screen.getmaxyx.return_value = (28, 120)
        with patch('console_tui.execute', return_value=self.state) as run:
            view = Console(screen)
            view.draw()
            self.assertIn('/home', [c.args[2] for c in screen.addstr.call_args_list])
            self.assertIsNone(view.deadline())
            view.set_line('/home')
            view.submit()
            view.draw()
            self.assertIsNotNone(view.deadline())
            view.key('c')
            self.assertIsNone(view.deadline())
            view.key('\x1b')
            view.key(curses.KEY_DOWN)
            view.key('\n')
            self.assertEqual(view.line, '')
            self.assertIsNone(view.panel)
            self.assertIsNone(view.deadline())
            run.assert_any_call(['notifications', 'open'], interactive=True)

    def test_sharing_lock_and_missing_status_erase_rows(self):
        panel = home.Home(self.view, [])
        self.select(panel, '/chat t-0123abcd')
        self.state['sharing'] = True
        with patch('console_home._schedules', side_effect=AssertionError):
            self.assertIsNone(panel.key(self.view, '\n'))
            for self.state in ({}, {'sharing': False, 'locked': True}, {'redacted': True}):
                panel.refresh()
                self.assertNotIn('Private', str(panel.rows))
                self.assertNotIn('notifications', str(self.view.home_summary))
                self.assertFalse(panel.cells)
        self.state = dict(sharing=False)
        self.library['redacted'] = True
        panel.refresh()
        self.assertTrue(panel.hidden)
        self.fetch.side_effect = OSError('secret')
        panel.refresh()
        self.assertNotIn('secret', str(panel.rows))

    def test_stable_target_and_drafts(self):
        panel = home.Home(self.view, [])
        self.assertIsNotNone(panel.next_tick)
        self.select(panel, '/chat t-abcdef00')
        self.library['threads'].insert(0, dict(id='t-aaaaaaaa', title='Other',
                                               running=True, state='Permission'))
        panel.refresh()
        self.assertEqual(panel.key(self.view, '\n'), ('draft', '/chat t-abcdef00'))
        self.library['threads'].pop()
        panel.refresh()
        self.assertEqual(panel.index, -1)
        self.assertIsNone(panel.key(self.view, '\n'))
        for target in ('/notifications open', '/quiet 30m', '/session'):
            self.select(panel, target)
            self.assertEqual(panel.key(self.view, '\n'), ('draft', target))
        self.state['dnd'] = True
        panel.refresh()
        self.select(panel, '/quiet off')
        self.assertEqual(panel.key(self.view, '\x1b'), 'back')
        panel.close()
        self.assertIsNone(panel.next_tick)
        self.assertFalse(panel.rows)

    def test_schedules_session_pins_and_favorites(self):
        for name, when in [('Later', '08:00'), ('Desk time', '11:00'), ('Event', 'jobs')]:
            workflows.save(name, [['theme', 'dark']])
            automation.schedule(['on' if when == 'jobs' else 'daily', when, name])['apply']()
        self.enterContext(patch('console_home.datetime')).now.return_value = datetime(2026, 1, 1, 10)
        for name in ('Mars', 'Venus'):
            console_remote.change(['add', name, 'user@private.invalid'])['apply']()
        self.view.sessions.handle(['session', 'Studio'])
        self.view.sessions.handle(['pin', '/status'])
        panel = home.Home(self.view, [])
        self.assertIn('Today 11:00', str(self.view.home_summary))
        self.assertIn('Tomorrow 08:00', str(panel.rows))
        self.assertIn('When a live activity', str(panel.rows))
        self.assertIn(home.Row('pin', '/status', '/status', 'Pinned'), panel.rows)
        self.select(panel, "/schedule show 'Desk time'")
        self.assertEqual(panel.key(self.view, '\n'), ('draft', "/schedule show 'Desk time'"))
        self.select(panel, '/remote connect Venus')
        panel.key(self.view, 'f')
        self.assertEqual(panel.key(self.view, '\n'), ('draft', '/remote connect Venus'))
        panel = home.Home(self.view, [])
        self.assertEqual([r.machine for r in panel.rows if r.machine], ['Venus', 'Mars'])
        self.assertNotIn('private.invalid', str(panel.rows) + self.path.read_text())
        self.assertEqual(self.path.stat().st_mode & 0o777, 0o600)
        self.ssh.assert_not_called()

    def test_customize_and_concurrent_edit(self):
        panel = home.Home(self.view, ['customize'])
        other = home.Home(self.view, ['customize'])
        self.assertIsNone(panel.next_tick)
        panel.key(self.view, '-')
        panel.key(self.view, ' ')
        other.key(self.view, ' ')
        self.assertIn('changed elsewhere', other.note)
        self.assertIsNone(panel.key(self.view, '\x1b'))
        self.assertNotIn('status', [r.section for r in panel.rows])
        self.assertEqual(panel.rows[0].section, 'notifications')
        self.assertNotIn('/status', dict(self.view.home_summary))
        self.path.unlink()
        self.path.symlink_to(self.root/'missing')
        panel = home.Home(self.view, ['customize'])
        panel.key(self.view, ' ')
        self.assertIn('Cannot save', panel.note)
        self.assertTrue(self.path.is_symlink())

    def test_mono_resize_click_and_no_io_in_draw(self):
        panel = home.Home(self.view, [])
        self.fetch.reset_mock()
        for h, w in ((12, 24), (16, 42), (20, 62), (30, 120)):
            parts = []
            def put(y, x, text, style):
                self.assertLess(x+width(text), w, text)
                self.assertIn(y, range(h))
                parts.append(text)
            panel.draw(self.view, put, h, w)
            self.assertIn('›', parts)
            y = list(panel.cells)[1]
            with patch('curses.getmouse', return_value=(0, 4, y, 0, curses.BUTTON1_CLICKED)):
                panel.key(self.view, curses.KEY_MOUSE)
            self.assertEqual(panel.selected, panel.cells[y])
        self.fetch.assert_not_called()


if __name__ == '__main__':
    unittest.main()
