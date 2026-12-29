# SPDX-License-Identifier: GPL-2.0-or-later
"""Main prompt completion with disposable history and filesystem fixtures."""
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

import console_cli as cli
import console_tui as tui


class Completion(unittest.TestCase):
    def setUp(self):
        home = self.enterContext(tempfile.TemporaryDirectory())
        self.enterContext(chdir(home))
        self.enterContext(patch.dict(os.environ, HOME=home, XDG_CONFIG_HOME=home,
                                     XDG_STATE_HOME=home, NO_COLOR='1'))
        self.screen = Mock()
        self.screen.getmaxyx.return_value = 20, 80
        self.state = dict(lines=['Desk'], dnd=False, personal=True, sharing=False)
        self.fetch = self.enterContext(patch('console_tui.execute', return_value=self.state))
        self.enterContext(patch('console_home.cache_summary'))
        self.view = tui.Console(self.screen)
        self.fetch.reset_mock()

    def draft(self, line):
        self.view.set_line(line)
        self.view.draw()
        return [word for word, _ in self.view.options]

    def keys(self, *keys):
        for key in keys:
            self.view.key(key)
            self.view.draw()

    def test_right_accepts_newest_full_line_tab_stays_with_menu(self):
        v = self.view
        v.history.extend(['/help jobs', '/help windows'])
        self.draft('/he')
        self.assertEqual(v.ghost, 'lp windows')
        self.assertIn('lp windows', [call.args[2] for call in self.screen.addstr.call_args_list
                                     if call.args[3] == v.palette.styles['muted']])
        self.keys('\t')
        self.assertEqual(v.line, '/help ')
        self.draft('/he')
        self.keys(curses.KEY_DOWN)
        self.assertFalse(v.history_ghost)
        choice = v.options[v.selected][0]
        self.keys('\t')
        self.assertEqual(v.line, '/' + choice + ' ')
        self.draft('/he')
        self.keys(curses.KEY_RIGHT)
        self.assertEqual(v.line, '/help windows')
        self.assertFalse(v.options)
        self.fetch.assert_not_called()
        self.keys('\n')
        self.fetch.assert_any_call(['help', 'windows'], interactive=True)

    def test_history_and_path_completion_are_undoable(self):
        self.view.history.append('/help windows')
        self.draft('/he')
        self.keys(curses.KEY_RIGHT, '\x1f')
        self.assertEqual(self.view.line, '/he')
        Path('Documents').mkdir()
        self.draft('/files ~/Do')
        self.keys('\t', '\x1f')
        self.assertEqual(self.view.line, '/files ~/Do')
        self.assertIn('transcript', self.draft('/help tran'))
        self.assertIn('/find [QUERY]', cli.execute(['help', 'find'], interactive=True)['lines'])
        self.fetch.assert_not_called()

    def test_history_only_dismissal_caret_and_review(self):
        v = self.view
        v.history.append('/jobs cancel task-9')
        self.draft('/jobs cancel task-')
        self.assertEqual(v.ghost, '9')
        self.keys(curses.KEY_LEFT)
        self.assertFalse(v.ghost)
        self.keys(curses.KEY_RIGHT, '\x1b')
        self.assertEqual(v.line, '/jobs cancel task-')
        self.assertFalse(v.ghost)
        self.keys(curses.KEY_UP, curses.KEY_DOWN)
        self.assertEqual(v.line, '/jobs cancel task-')
        self.keys(curses.KEY_RIGHT)
        self.assertEqual(v.line, '/jobs cancel task-9')
        self.assertFalse(v.pending)
        self.fetch.assert_not_called()
        self.keys('\n')
        self.assertEqual(v.pending[0], 'Cancel job')
        self.assertFalse(v.ghost)
        self.fetch.assert_called_once_with(['status'])

    def test_rank_by_frequency_within_match_and_argument_context(self):
        self.view.history.extend(['/workspace switch Studio', '/windows', '/workspace list',
                                  '/settings set appearance.mode dark', '/settings set dock.dodge off'])
        self.assertEqual(self.draft('/w')[:2], ['workspace', 'windows'])
        self.assertEqual(self.draft('/wi')[0], 'windows')
        self.assertEqual(self.draft('/wndws')[0], 'windows')
        self.assertEqual(self.draft('/settings set appearance.mode ')[0], 'dark')
        self.assertEqual(self.draft('/settings set dock.dodge '), ['off', 'on'])
        self.assertEqual(self.draft('/settings set dock.position '), ['bottom', 'left', 'right'])
        self.assertEqual(self.draft('/settings set appearance.tint '), ['on', 'off'])
        self.assertEqual(self.draft('/run "Morning plan" --'), ['--dry-run'])
        self.assertEqual(cli.candidates(['workflow', 'delete', 'Morning', '2']), ('--dry-run',))
        self.assertFalse(self.draft('/record '))
        self.view.record = 'Morning'
        self.assertEqual(self.draft('/record '), ['stop', 'cancel'])

    def test_explorer_and_private_desk_completion(self):
        Path('Demo').mkdir()
        Path('Demo.txt').touch()
        self.assertEqual(self.draft('/files bro')[0], 'browse')
        self.keys('\t')
        self.assertEqual(self.view.line, '/files browse ')
        self.assertEqual(self.draft('/files browse ~/De'), ['~/Demo/'])
        with patch('console_desk.names', return_value=['Morning studio']) as names:
            self.assertEqual(self.draft('/desk Mor'), ['Morning studio'])
            self.keys('\t')
            self.assertEqual(tui.parse(self.view.line), ['desk', 'Morning studio'])
            names.reset_mock()
            self.view.completion_privacy(dict(sharing=True))
            self.assertFalse(self.draft('/desk Mor'))
            names.assert_not_called()

    def test_nested_paths_quote_once_and_read_one_directory_per_level(self):
        folder = Path("Documents/Nora's notes")
        folder.mkdir(parents=True)
        (folder/'旅行 plans.md').touch()
        (folder/'.hidden').touch()
        (folder/'bad\nname').touch()
        (folder/'link').symlink_to(folder.resolve())
        with patch('console_composer.os.scandir', wraps=os.scandir) as scan:
            self.assertEqual(self.draft('/files ~/Do'), ['~/Documents/'])
            self.view.draw()
            self.keys('c')
            self.assertEqual(scan.call_count, 1)
            self.keys('\t')
            self.assertEqual(self.view.line, '/files ~/Documents/')
            self.keys('N', '\t')
            self.assertEqual(tui.parse(self.view.line), ['files', "~/Documents/Nora's notes/"])
            self.assertEqual(len(self.view.options), 1)
            self.keys('旅', '\t')
            self.assertEqual(tui.parse(self.view.line), ['files', "~/Documents/Nora's notes/旅行 plans.md"])
            self.assertEqual(scan.call_count, 3)
        self.fetch.assert_not_called()
        self.assertFalse(self.view.history)
        for raw in ('"Documents/Nora', 'Documents/Nora', str(folder.resolve().parent) + '/N'):
            self.draft('/files ' + raw)
            self.keys('\t')
            self.assertTrue(tui.parse(self.view.line)[1].endswith("Documents/Nora's notes/"))
        self.assertFalse(self.draft('/files ~/missing/'))
        self.assertFalse(self.draft('/project "Documents/Nora\'s notes/旅'))
        self.assertFalse(self.draft('/ask ~/Do'))

    def test_sharing_discards_cached_names_and_recall_keeps_public_commands(self):
        Path('Documents').mkdir()
        v = self.view
        v.history.append('/files ~/Documents/Private')
        self.draft('/files ~/Do')
        self.assertEqual(v.ghost, 'cuments/Private')
        self.assertTrue(v.options)
        self.state['sharing'] = True
        v.check_at = 0
        v.refresh_completion_privacy()
        self.assertFalse(v.ghost or v.cache or v.options)
        with patch('console_composer.os.scandir') as scan:
            self.assertFalse(self.draft('/files ~/Do'))
            self.assertFalse(self.draft('/files @'))
            self.assertFalse(self.draft('/ask @folder:'))
            self.draft('')
            self.keys(curses.KEY_UP, '\x12')
            self.assertFalse(v.options or v.line)
            scan.assert_not_called()
        self.assertEqual(self.draft('/win')[0], 'windows')
        self.assertEqual(self.draft('/theme d')[0], 'dark')
        self.fetch.side_effect = OSError()
        v.check_at = 0
        v.refresh_completion_privacy()
        self.assertFalse(self.draft('/files ~/Do'))
        v.status(dict(self.state, sharing=False))
        self.assertEqual(self.draft('/files ~/Do'), ['~/Documents/'])
        self.assertEqual(v.ghost, 'cuments/Private')

    def test_idle_prompt_rechecks_sharing_without_accepting_stale_history(self):
        v = self.view
        v.history.append('/files ~/Private')
        v.set_line('/files ~/P')

        def events():
            self.assertEqual(v.ghost, 'rivate')
            self.state['sharing'] = True
            v.check_at = 0
            yield curses.error()
            self.assertFalse(v.ghost or v.options)
            yield curses.KEY_RIGHT
            self.assertEqual(v.line, '/files ~/P')
            yield '\x15'
            yield '\x04'

        self.screen.get_wch.side_effect = events()
        self.assertEqual(v.loop(), 0)
        self.fetch.assert_called_once_with(['status'])
