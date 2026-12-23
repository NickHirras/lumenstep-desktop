# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise both pickers from the main prompt and an unsent attachment."""
import curses
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import Mock, patch
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import console_tui
from console_rich import width


class PickerTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.dict(os.environ, HOME=str(self.root), XDG_CONFIG_HOME=str(self.root),
                                     XDG_STATE_HOME=str(self.root), NO_COLOR='1', clear=True))
        self.fetch = self.enterContext(patch('console_tui.execute', side_effect=RuntimeError('offline')))
        self.view = console_tui.Console(Mock())
        self.screen = self.view.screen

    def draw(self, h=24, w=100):
        self.screen.getmaxyx.return_value = h, w
        self.screen.reset_mock()
        self.view.draw()
        for call in self.screen.addstr.call_args_list:
            y, x, text, _ = call.args
            self.assertLess(x + width(text), w)
            self.assertTrue(0 <= y < h)
        return ' '.join(c.args[2] for c in self.screen.addstr.call_args_list)

    def test_fuzzy_search_resize_and_cancel(self):
        view = self.view
        view.set_line('/sta')
        view.pos = 2
        view.key('\x10')
        for char in 'hlth':
            view.key(char)
        self.assertIn('/health save Morning', self.draw())
        initial = view.picker.edge
        view.key('\x06')
        self.draw()
        self.assertGreater(view.picker.edge, initial)
        self.assertIn('/health', self.draw(12, 24))
        self.assertIsNone(view.deadline())
        view.key('\x1b')
        self.assertEqual((view.line, view.pos), ('/sta', 2))
        self.fetch.assert_called_once_with(['status'])

    def test_paste_and_mouse_do_not_dispatch(self):
        view = self.view
        view.key('\x10')
        self.screen.get_wch.side_effect = iter('[200~quiet\r\x1b[201~')
        self.assertTrue(view.read_paste())
        self.assertIsNotNone(view.picker)
        view.key('\x15')
        view.picker.paste('quiet')
        self.draw()
        with patch('curses.getmouse', return_value=(0, 4, 4, 0, curses.BUTTON1_DOUBLE_CLICKED)):
            view.key(curses.KEY_MOUSE)
        self.assertEqual(view.line, '/quiet ')
        self.assertIsNone(view.picker)
        self.fetch.assert_called_once_with(['status'])
        view.pending = ('Review', Mock())
        for key in ('\x10', '\x0f'):
            view.key(key)
        self.assertIsNone(view.picker)
        view.pending[1].assert_not_called()

    def test_browse_does_not_read_or_open_files(self):
        view = self.view
        folder = self.root/'My Studio'
        folder.mkdir()
        file = folder/"June's notes.md"
        file.touch()
        (folder/'ignored').symlink_to(file)
        (folder/'.env').touch()
        view.key('\x0f')
        view.key('\r')
        self.assertEqual(view.picker.items, [(file.name, 'File')])
        view.key(curses.KEY_LEFT)
        self.assertEqual(view.picker.folder, self.root)
        view.key('\n')
        view.key('\n')
        self.assertEqual(console_tui.parse(view.line), ['files', str(file)])
        view.key('\x0f')
        view.key('\r')
        view.key('\x0f')
        self.assertEqual(console_tui.parse(view.line), ['files', str(folder)])
        (folder/'.git').mkdir()
        view.key('\x0f')
        view.key('\r')
        view.key('\x0f')
        self.assertEqual(console_tui.parse(view.line), ['project', str(folder)])
        self.fetch.assert_called_once_with(['status'])

    def test_attachment_path_needs_separate_review(self):
        view = self.view
        (self.root/'sample.txt').touch()
        (self.root/'ignored.bin').touch()
        view.chat = Mock(path_draft=('Draft', 5), review=None)
        with patch('console_attachments.review') as review:
            view.key('\x0f')
            self.assertIn('sample.txt', self.draw())
            self.assertEqual(len(view.picker.items), 1)
            view.key('\n')
            self.assertEqual(view.line, str(self.root/'sample.txt'))
            review.assert_not_called()
            view.key('\x1b')
            self.assertEqual(view.line, 'Draft')
