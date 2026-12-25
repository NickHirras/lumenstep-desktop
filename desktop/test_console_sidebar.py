# SPDX-License-Identifier: GPL-2.0-or-later
"""Navigation and privacy boundaries shared by the console panels."""
import curses
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate()

import console_cli
import console_pins
import console_tabs
import console_tui as tui


class SidebarTests(unittest.TestCase):
    def setUp(self):
        home = self.enterContext(tempfile.TemporaryDirectory())
        self.enterContext(patch.dict(os.environ, HOME=home, XDG_CONFIG_HOME=home, XDG_STATE_HOME=home,
                                     XDG_RUNTIME_DIR=home, NO_COLOR='1', clear=True))
        self.state = dict(lines=['Desk'], dnd=False, personal=False, personal_login=False,
                          window_count=3, new=2, sharing=False)
        self.enterContext(patch('console_tui.execute', return_value=self.state))
        self.enterContext(patch('console_home.cache_summary'))
        self.screen = Mock()
        self.screen.getmaxyx.return_value = 28, 128
        self.view = tui.Console(self.screen)
        self.bar = self.view.sidebar
        self.addCleanup(self.view.stop)

    def submit(self, line):
        self.view.set_line(line)
        self.view.submit()

    def click(self, y, x):
        with patch('curses.getmouse', return_value=(0, x, y, 0, curses.BUTTON1_CLICKED)):
            self.view.key(curses.KEY_MOUSE)

    def test_navigation_with_keyboard_and_pointer(self):
        v = self.view
        v.draw()
        self.assertEqual(self.bar.left, 103)
        self.assertEqual(self.bar.counts, {'windows': '3', 'inbox': '2'})
        v.key(curses.KEY_F11)
        v.key(curses.KEY_END)
        v.key('\n')
        self.assertTrue(v.preferences.gallery)
        v.key('\x1b')
        v.draw()
        self.click(next(y for y, i in self.bar.hits.items() if i == 9), 108)
        self.assertIsInstance(v.panel, tui.console_developer.Developer)
        v.key('\x1b')
        v.draw()
        self.click(0, 124)
        v.draw()
        self.assertIsNone(self.bar.left)

    def test_narrow_and_hidden(self):
        v = self.view
        for size in ((7, 24), (9, 24), (28, 88), (30, 115)):
            self.screen.getmaxyx.return_value = size
            v.draw()
            self.assertIsNone(self.bar.left)
            v.key(curses.KEY_F11)
            v.draw()
            self.assertEqual(self.bar.left, 0 if size[1] < 89 else size[1]-25)
            v.key(curses.KEY_END)
            v.draw()
            self.assertIn(self.bar.index, self.bar.hits.values())
            v.key('\x1b')
            self.assertFalse(self.bar.focus)
        self.submit('/sidebar show')
        v.draw()
        self.assertIsNotNone(self.bar.left)
        self.submit('/sidebar hide')
        v.draw()
        self.assertIsNone(self.bar.left)
        self.submit('/sidebar')
        v.draw()
        self.assertTrue(self.bar.focus)

    def test_draft_and_review_take_priority(self):
        v = self.view
        v.set_line('keep my draft')
        v.draw()
        self.assertEqual(self.bar.left, 103)
        self.click(3, 108)
        v.key(curses.KEY_F11)
        self.assertEqual(v.line, 'keep my draft')
        self.assertFalse(self.bar.focus)
        v.set_line('')
        v.pending = ('Confirm', Mock())
        v.draw()
        self.assertIsNone(self.bar.left)
        v.key(curses.KEY_F11)
        self.assertFalse(self.bar.focus)
        v.pending[1].assert_not_called()

    def test_personal_commands_bypass_history_and_clear_on_sharing(self):
        v = self.view
        with patch('console_cli.rpc', return_value=dict(order=[], missed=[], dnd=False)):
            for line in ('/inbox missed Picnic', 'show notifications about Picnic'):
                self.submit(line)
                self.assertIsInstance(v.panel, tui.console_inbox.Inbox)
                self.assertFalse(v.line)
                self.assertNotIn('Picnic', str(v.history))
                self.assertNotIn('Picnic', str(v.rows))
                v.key('\x1b')
        self.submit('/context')
        self.assertTrue(v.sensitive())
        self.state['sharing'] = True
        v.private_check = v.check_at = 0
        v.advance()
        self.assertIsNone(v.panel)
        self.assertIsNone(v.pins)
        self.assertFalse(self.bar.counts)

    def test_inactive_tab_loses_pins(self):
        v = self.view
        workspace = console_tabs.Workspace(v)
        v.pins = console_pins.Context(items=(object(),))
        v.draw()
        self.assertIn('/context', v.footer_keys.values())
        workspace.command(v, 'tabs', ['new'])
        self.assertIsNot(workspace.tab.current, v)
        self.assertIn(v, workspace.participants())
        self.state['sharing'] = True
        v.check_at = 0
        v.advance()
        self.assertIsNone(v.pins)
        workspace.stop()

    def test_summon_label_uses_only_safe_app_name(self):
        self.view.summoned = True
        with patch('console_tui.rpc', return_value={
                'app': 'Editor', 'title': 'Private file'}) as rpc:
            self.view.status()
            rpc.assert_called_once_with(['_summon_target'])
            self.assertEqual(self.bar.origin, 'Editor')
            self.view.completion_privacy(dict(sharing=True))
            self.assertEqual(self.bar.origin, '')
            self.assertEqual(rpc.call_count, 1)

    def test_remapped_shortcut_and_draft(self):
        v = self.view
        v.prefs['shortcuts'][0] = '/themes'
        v.set_line('working')
        v.key(curses.KEY_F2)
        self.assertEqual(v.line, 'working')
        self.assertIsNone(v.preferences)
        v.set_line('')
        v.key(curses.KEY_F2)
        self.assertTrue(v.preferences.gallery)
        v.key('\x1b')
        self.assertIsNone(v.preferences)

    def test_private_endpoints_are_not_cli_verbs(self):
        with patch('console_cli.rpc') as rpc:
            for verb in ('_today', '_inbox', '_summon_target', '_selection', '_models'):
                with self.assertRaises(ValueError):
                    console_cli.execute([verb])
            rpc.assert_not_called()

    def test_favorites_bar_and_jobs_respect_drafts(self):
        v = self.view
        v.sidebar.update(dict(sharing=False, job_count=2))
        v.prefs['shortcuts'][0] = '/themes'
        v.draw()
        self.assertIn('/jobs', v.footer_keys.values())
        self.assertIn(curses.KEY_F2, v.footer_keys.values())
        x, y = next(cell for cell, key in v.footer_keys.items() if key == '/favorites')
        self.click(y, x)
        self.assertEqual(v.preferences.row, 4)
        v.key('\x1b')
        v.set_line('keep me')
        self.click(y, x)
        v.draw()
        self.assertEqual(v.line, 'keep me')
        self.assertNotIn('/favorites', v.footer_keys.values())
        v.set_line('')
        v.draw()
        x, y = next(cell for cell, key in v.footer_keys.items() if key == curses.KEY_F2)
        self.click(y, x)
        self.assertTrue(v.preferences.gallery)

    def test_standalone_sample_starts_without_desktop_or_preferences(self):
        for command in ('demo', 'tour'):
            with patch('console_tui.execute', side_effect=AssertionError), \
                    patch('console_tui.prefs.load', side_effect=AssertionError), \
                    patch('console_cli.rpc', side_effect=AssertionError):
                v = tui.Console(self.screen, sample=command)
                w = console_tabs.Workspace(v)
                w.draw_frame()
                v.advance()
                self.assertFalse(v.prompt_active)
                self.assertTrue(v.in_demo)
                self.assertTrue(w.dispatch('\x03'))
                w.stop()
            with patch('sys.stdin.isatty', return_value=True), patch('sys.stdout.isatty', return_value=True), \
                    patch('console_tui.run') as run:
                console_cli.main([command])
                run.assert_called_once_with(sample=command)

    def test_samples_own_whole_split_and_discard_paste(self):
        v = self.view
        w = console_tabs.Workspace(v)
        other = tui.Console(self.screen)
        other.set_line('secret draft')
        w.tab.panes.append(other)
        w.notice = 'secret notice'
        self.submit('/demo')
        with patch.object(other, 'draw', side_effect=AssertionError):
            w.draw_frame()
            for key in console_tabs.KEYS:
                w.dispatch(key)
            self.screen.get_wch.side_effect = list('[200~secret paste\x1b[201~')
            w.dispatch('\x1b')
            self.assertFalse(v.panel.browser.query)
            self.assertFalse(v.panel.leaving)
            v.error(RuntimeError('secret error'))
            w.draw_frame()
            self.assertNotIn('secret', str(self.screen.addstr.call_args_list))
            self.assertIs(w.tab.current, v)
            w.dispatch('\x03')
            self.assertTrue(v.panel.leaving)
            w.dispatch('y')
        self.assertFalse(v.in_demo)
        self.assertEqual(other.line, 'secret draft')
        self.assertFalse(v.history)
        w.stop()

    def test_result_click_and_ctrl_e_leave_transcript_and_prompt_editing_intact(self):
        v = self.view
        v.output.begin('/help')
        v.append(['Details'])
        v.draw()
        y = next(y for y, hit in v.picks.items() if isinstance(hit, tuple) and hit[0] == 'result')
        self.click(y, 4)
        self.assertTrue(v.output.folded)
        v.draw()
        v.key('\x05')
        self.assertFalse(v.output.folded)
        v.set_line('draft')
        v.pos = 1
        v.key('\x05')
        self.assertEqual(v.pos, len(v.line))
        self.assertFalse(v.output.folded)
        self.assertIn('Details', str(v.rows))
