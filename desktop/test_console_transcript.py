# SPDX-License-Identifier: GPL-2.0-or-later
import curses
import os
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

from console_tui import Console


class TranscriptTests(unittest.TestCase):
    def setUp(self):
        home = self.enterContext(tempfile.TemporaryDirectory())
        self.enterContext(patch.dict(os.environ, HOME=home, XDG_STATE_HOME=home, NO_COLOR='1'))
        self.state = dict(lines=['Studio'], personal=True, dnd=False, sharing=False)
        self.fetch = self.enterContext(patch('console_tui.execute', side_effect=self.fetch))
        screen = Mock()
        screen.getmaxyx.return_value = 24, 80
        self.view = Console(screen)

    def fetch(self, argv, **kwargs):
        if argv == ['status']:
            return self.state
        if argv == ['help', 'apps']:
            return dict(lines=['Applications', '❯ /quit', 'Editor'])
        return dict(lines=['Windows', 'Tile left'])

    def submit(self, line):
        self.view.set_line(line)
        self.view.submit()
        self.view.draw()

    def keys(self, *keys):
        for key in keys:
            self.view.key(key)
            self.view.draw()

    def test_search_expand_and_edit_only_the_actual_command(self):
        self.submit('/help apps')
        self.submit('/help windows')
        self.submit('/transcript editor')
        panel = self.view.panel
        self.assertEqual(len(panel.browser.visible), 1)
        self.keys('\n')
        self.assertTrue(panel.expanded)
        self.keys('\x1b')
        self.assertFalse(panel.expanded)
        self.fetch.reset_mock()
        self.keys('\t')
        self.assertEqual(self.view.line, '/help apps')
        self.assertIsNone(self.view.panel)
        self.assertEqual(self.view.history, ['/help apps', '/help windows'])
        self.assertTrue(all(call.args[0] == ['status'] for call in self.fetch.call_args_list))

    def test_pointer_compact_paging_and_copy(self):
        self.submit('/help apps')
        self.submit('/help windows')
        self.keys('\x14')
        panel = self.view.panel
        self.view.screen.getmaxyx.return_value = 12, 28
        self.view.draw()
        with patch('curses.getmouse', return_value=(0, 3, 5, 0, curses.BUTTON1_DOUBLE_CLICKED)):
            self.keys(curses.KEY_MOUSE)
        self.assertTrue(panel.expanded)
        with patch('console_transcript.subprocess.run') as copy:
            self.keys('c')
            self.assertEqual(copy.call_args.kwargs['input'], 'Applications\n❯ /quit\nEditor'.encode())
            copy.side_effect = OSError()
            self.keys('\x1b', curses.KEY_RIGHT, curses.KEY_DOWN, '\n')
            self.assertIn('Could not copy', panel.note)

    def test_transition_to_sharing_blocks_actions_even_before_timer(self):
        self.submit('/help apps')
        self.keys('\x14', '\n')
        self.state.update(sharing=True, presentation=['dashboards', 'titles'])
        with patch('console_transcript.subprocess.run') as copy:
            self.keys('c', '\t')
            copy.assert_not_called()
        self.assertTrue(self.view.panel.hidden)
        self.keys('\x1b')
        self.assertIsNone(self.view.panel)
        self.assertEqual(self.view.line, '')

    def test_memory_only_file_paths_do_not_reappear(self):
        self.submit('/files ~/Documents/Example')
        self.keys('\x14', '\t')
        block, = self.view.panel.blocks
        self.assertEqual((block.title, block.command), ('/files', ''))
        self.keys('\x1b')
        self.submit('/clear')
        self.keys('\x14')
        self.assertEqual(self.view.panel.blocks, [])

    def test_search_jumps_to_matching_output_and_clear_drops_boundaries(self):
        self.submit('/help apps')
        self.view.append(['line'] * 50 + ['Match here'] + ['more'] * 50)
        self.submit('/transcript match')
        self.keys('\n')
        self.assertGreater(self.view.panel.offset, 40)
        self.keys('\x1b', '\x1b', '\x1b', '\x0c')
        self.assertFalse(self.view.output.starts or self.view.rows)

    def test_trim_paging_and_session_switch(self):
        self.submit('/help apps')
        self.view.append(range(605))
        self.keys('\x14', '\n', curses.KEY_NPAGE)
        panel = self.view.panel
        self.assertGreater(panel.offset, 0)
        self.assertEqual(len(panel.blocks[0].lines), 600)
        self.assertFalse(panel.blocks[0].command)
        self.keys('\x1b', '\x1b')
        self.submit('/session Sample')
        self.keys('\x14')
        self.assertFalse(any('Editor' in str(b.lines) for b in self.view.panel.blocks))
