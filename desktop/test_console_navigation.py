# SPDX-License-Identifier: GPL-2.0-or-later
"""Keyboard and pointer integration with a disposable desktop and project."""
from contextlib import chdir
import curses
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import console_cli
import console_edit as edit
import console_tabs
import console_tui as tui


class Navigation(unittest.TestCase):
    def setUp(self):
        home = self.enterContext(tempfile.TemporaryDirectory())
        self.enterContext(chdir(home))
        self.enterContext(patch.dict(os.environ, HOME=home, XDG_CONFIG_HOME=home, XDG_STATE_HOME=home,
                                     XDG_RUNTIME_DIR=home, NO_COLOR='1', clear=True))
        self.home = Path(home)
        self.state = dict(lines=['Desk'], dnd=False, personal=False, personal_login=False, sharing=False)
        self.apps = [dict(id=x+'.desktop', name=x) for x in ('Editor', 'Terminal', 'Editor Pro')]
        self.fetch = self.enterContext(patch('console_tui.execute', side_effect=self.request))
        self.enterContext(patch('console_home.cache_summary'))
        screen = Mock()
        screen.getmaxyx.return_value = 28, 106
        self.view = tui.Console(screen)
        self.addCleanup(self.view.stop)

    def request(self, argv, **opts):
        if argv == ['status']:
            return self.state
        if argv == ['apps']:
            return dict(lines=['Applications'], apps=self.apps)
        self.fail(f'Unexpected action {argv}')

    def submit(self, line):
        self.view.set_line(line)
        self.view.submit()

    def keys(self, *keys):
        for key in keys:
            self.view.key(key)

    def test_return_to_filtered_selection_after_reorder(self):
        v = self.view
        self.submit('/apps')
        self.keys(*'edit', curses.KEY_DOWN, '\x1b', '\x1b')
        self.assertEqual(v.matches.rows[v.matches.index].label, 'Editor Pro')
        self.assertEqual(len(v.matches.rows), 2)
        self.apps.reverse()
        self.submit('/dev')
        self.keys(curses.KEY_DOWN, edit.BACK)
        self.assertEqual((v.browser.query, v.browser.selected), ('edit', 'Editor Pro.desktop'))
        self.keys(edit.FORWARD)
        self.assertEqual(v.panel.browser.selected, 'queue')
        self.keys(edit.BACK, '\x1b', '\x1b')
        self.submit('/forward')
        self.assertEqual(v.panel.browser.selected, 'queue')
        self.keys('\x1b')
        self.submit('/clear')
        self.assertFalse(v.navigation.past or v.navigation.future)

    def test_queue_navigation_and_review_boundaries(self):
        v = self.view
        workspace = console_tabs.Workspace(v)
        self.submit('/dev')
        self.keys(curses.KEY_DOWN, '\n')
        self.assertIsInstance(v.panel, tui.console_queue.Queue)
        self.keys(edit.BACK)
        self.assertEqual(v.panel.browser.selected, 'queue')
        self.keys(edit.FORWARD, 'a')
        self.assertEqual(v.panel.mode, 'tasks')
        self.keys(edit.BACK)
        self.assertEqual(v.panel.mode, 'tasks')
        self.keys('\x1b', '\x1b')
        with patch('console_queue.busy', return_value=True):
            self.assertFalse(workspace.dispatch('\x04'))
            self.assertIn('/dev queue', workspace.notice)
        self.assertTrue(workspace.dispatch('\x04'))

    def test_project_tasks_are_drafts_and_never_replayed(self):
        v = self.view
        self.submit('/dev')
        self.keys(*'upgrade-local', '\n')
        self.assertEqual(v.line.strip(), '/dev upgrade-local')
        self.keys(edit.BACK)
        self.assertEqual(v.line.strip(), '/dev upgrade-local')
        v.set_line('')
        self.submit('/back')
        self.assertEqual(v.panel.browser.selected, 'upgrade-local')
        v.draw()
        self.keys('\x1b', '\x1b')
        self.submit('/dev')
        self.assertFalse(v.navigation.future)
        self.assertIn('git', console_cli.candidates(['dev'], interactive=True))
        self.assertIn('debs', console_cli.candidates(['dev']))

    def test_click_and_privacy_revocation(self):
        v = self.view
        self.submit('/apps')
        self.keys('\x1b')
        v.draw()
        x, y = next(k for k, value in v.footer_keys.items() if value == edit.BACK)
        with patch('curses.getmouse', return_value=(0, x, y, 0, curses.BUTTON1_CLICKED)):
            self.keys(curses.KEY_MOUSE)
        self.assertEqual(v.dashboard.topic, 'apps')
        self.keys('\x1b')
        self.state['sharing'] = True
        v.completion_privacy(self.state)
        self.assertFalse(v.navigation.past or v.matches)
        self.keys(edit.BACK)
        self.assertIsNone(v.dashboard)

    def test_files_restore_only_current_folder_identity(self):
        v = self.view
        folder = self.home / 'Reports'
        folder.mkdir()
        for name in ('a.txt', 'b.txt', 'c.md'):
            (folder / name).touch()
        self.submit('/files browse Reports')
        self.keys('/', *'txt', '\n', curses.KEY_DOWN)
        self.assertEqual(v.panel.current.path.name, 'b.txt')
        self.keys(edit.BACK)
        self.assertEqual(v.panel.current.path.name, 'b.txt')
        self.keys('\x1b', '\x1b')
        self.submit('/dev')
        folder.rename(self.home / 'Old')
        folder.mkdir()
        self.keys(edit.BACK)
        self.assertIsInstance(v.panel, tui.console_developer.Developer)

    def test_both_file_panes_return_to_their_folders(self):
        root = self.home / 'Project'
        (root / 'Archive').mkdir(parents=True)
        (root / 'Archive' / 'Draft').touch()
        self.submit('/dev')
        self.keys('\x1b')
        self.submit('/files browse Project')
        self.keys('p', ']', '/', *'Dra', '\n', edit.BACK)
        self.assertIsInstance(self.view.panel, tui.console_developer.Developer)
        self.keys(edit.FORWARD)
        files = self.view.panel
        self.assertTrue(files.right)
        self.assertEqual(files.other.folder, root)
        self.assertEqual(files.current.path.name, 'Draft')
        self.assertEqual(files.query, 'Dra')

    def test_project_entry_only_drafts_and_history_is_editable(self):
        self.submit('/dev')
        self.keys(*'choose', '\n')
        self.assertEqual(self.view.line, '/project ')
        self.view.set_line('')
        self.submit('/dev queue')
        self.keys('\x1b', curses.KEY_UP)
        self.assertEqual(self.view.line, '/dev queue')
        self.assertIsNone(self.view.panel)

    def test_missing_app_is_not_replaced_by_another_selection(self):
        self.submit('/apps')
        self.keys(*'edit', curses.KEY_DOWN, '\x1b', '\x1b')
        self.apps.pop()
        self.submit('/back')
        self.assertIsNone(self.view.browser.selected)
        self.keys('\n')
        self.assertIsNotNone(self.view.dashboard)

    def test_apps_group_review_only(self):
        v = self.view
        self.submit('/apps')
        with patch.object(v, 'propose') as propose:
            self.keys('\x00', curses.KEY_DOWN, '\x00', '\n', '\n')
            propose.assert_called_once()
            self.assertTrue(propose.call_args.kwargs['private'])
            self.assertEqual(len(propose.call_args.args[0]), 2)
            self.assertIsNone(v.dashboard)
            self.assertIsNone(v.browser)
