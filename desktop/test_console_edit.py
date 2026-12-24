# SPDX-License-Identifier: GPL-2.0-or-later
"""Terminal editing with disposable drafts, history and desktop responses."""
import curses
import os
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import console_tui as tui


class PromptEditing(unittest.TestCase):
    def setUp(self):
        home = self.enterContext(tempfile.TemporaryDirectory())
        self.enterContext(patch.dict(os.environ, HOME=home, XDG_STATE_HOME=home,
                                     XDG_CONFIG_HOME=home, NO_COLOR='1'))
        self.execute = self.enterContext(patch('console_tui.execute', return_value={
            'lines': ['Desk'], 'personal': False, 'dnd': False}))
        self.view = tui.Console(Mock())
        self.execute.reset_mock()

    def keys(self, *keys):
        for key in keys:
            self.view.key(key)

    def escape(self, sequence):
        self.view.screen.get_wch.side_effect = iter(sequence)
        self.assertTrue(self.view.read_paste())

    def test_word_motion_and_kill_mid_line(self):
        v = self.view
        v.set_line('one  café  界')
        self.escape('[1;5D')
        self.assertEqual(v.pos, 11)
        self.keys('\x17')
        self.assertEqual((v.line, v.pos), ('one  界', 5))
        self.keys('\x19')
        self.assertEqual((v.line, v.pos), ('one  café  界', 11))
        self.keys('\x01')
        self.escape('[1;5C')
        self.assertEqual(v.pos, 3)
        with patch('curses.keyname', side_effect=[b'kRIT5', b'kLFT5']):
            self.keys(curses.KEY_MAX+1)
            self.assertEqual(v.pos, 9)
            self.keys(curses.KEY_MAX+2)
            self.assertEqual(v.pos, 5)
        self.keys('\x0b', '\x0b', '\x19')
        self.assertEqual(v.line, 'one  café  界')
        self.keys('\x1f', '\x1f')
        self.assertEqual((v.line, v.pos), ('one  café  界', 5))
        self.execute.assert_not_called()

    def test_kill_to_logical_end_and_join(self):
        v = self.view
        v.set_line('one two\nthree')
        v.pos = 4
        self.keys('\x0b')
        self.assertEqual(v.line, 'one \nthree')
        self.keys('\x0b')
        self.assertEqual(v.line, 'one three')
        self.keys('\x19')
        self.assertEqual((v.line, v.pos), ('one \nthree', 5))

    def test_undo_typing_deletes_completion_clear_and_paste(self):
        v = self.view
        self.keys(*'/wind')
        v.options = [('windows', '')]
        self.keys('\t')
        self.assertEqual(v.line, '/windows ')
        self.keys('\x1f')
        self.assertEqual(v.line, '/wind')
        self.keys(curses.KEY_LEFT, *'abc', curses.KEY_DC, curses.KEY_BACKSPACE)
        self.keys('\x1f', '\x1f')
        self.assertEqual((v.line, v.pos), ('/winabcd', 7))
        self.escape('[95;5u')
        self.assertEqual((v.line, v.pos), ('/wind', 4))
        self.escape('[200~A\nB\x1b[201~')
        self.assertEqual((v.line, v.pos), ('/winA Bd', 7))
        self.keys('\x15', '\x1f', '\x1f')
        self.assertEqual((v.line, v.pos), ('/wind', 4))
        self.keys('\x1f', '\x1f')
        self.assertEqual((v.line, v.pos), ('', 0))
        self.execute.assert_not_called()

    def test_last_argument_uses_current_recall_and_never_submits(self):
        v = self.view
        for line in ('/files "~/Notes/Jay\'s list"', '/help', '/ask secret'):
            v.set_line(line)
            v.submit()
        self.assertEqual(v.history, ['/files "~/Notes/Jay\'s list"', '/help'])
        self.execute.reset_mock()
        v.set_line('/open')
        self.escape('.')
        self.assertEqual(tui.parse(v.line), ['open', "~/Notes/Jay's list"])
        self.keys('\x1f')
        self.assertEqual(v.line, '/open')
        self.execute.assert_not_called()
        v.set_line('/session off')
        v.submit()
        self.escape('.')
        self.assertFalse(v.line)

    def test_no_undo_or_yank_after_submit_cancel_or_history_change(self):
        v = self.view
        for finish in ('\n', '\x03', curses.KEY_UP):
            if finish == curses.KEY_UP:
                v.sessions.remember(['help'])
            v.set_line('/ask secret')
            self.keys('\x17', *'private', finish)
            original = v.line
            self.keys('\x19', '\x1f')
            self.assertEqual(v.line, original)
            self.assertFalse(v.edits.killed or v.edits.undo)
            self.assertEqual(v.history, ['/help'] if finish == curses.KEY_UP else [])

    def test_chat_plan_search_and_review_keep_their_keys(self):
        v = self.view
        v.sessions.remember(['theme', 'dark'])
        v.set_line('Draft')
        v.chat = chat = Mock(path_draft=None, review=None, attachment=None)
        with patch('console_results.Results') as results:
            self.keys('\x17')
            results.assert_called_once()
            v.results = None
        chat.state = {'mode': 'safe'}
        with patch.object(v, 'private_desktop', return_value=True):
            self.keys('\x0b', '\x19')
        chat.menu.control.assert_called_once_with(v, '\x0b', tui.rpc)
        chat.preview.assert_called_once()
        v.chat = None
        v.planner = Mock()
        self.keys('\x17')
        v.planner.key.assert_called_once_with(v, '\x17')
        v.planner = None
        self.keys('\x12', *'filter', '\x17', '\x1f')
        self.escape('.')
        self.assertEqual(v.line, 'filter')
        self.keys('\x1b')
        self.assertEqual(v.line, 'Draft')
        v.pending = 'Confirm', Mock()
        self.keys('\x0b', '\x17', '\x19', '\x1f')
        self.escape('.')
        v.pending[1].assert_not_called()
        self.assertEqual(v.line, 'Draft')
        self.execute.assert_not_called()

    def test_no_truncated_insert_at_limit(self):
        v = self.view
        v.set_line('a' * 4096)
        self.keys('\x17', 'b')
        with self.assertRaises(ValueError):
            self.keys('\x19')
        v.sessions.remember_local('/open ' + 'c'*4090)
        v.pos = 0
        self.keys(*'abcdef')
        with self.assertRaises(ValueError):
            self.escape('.')
        self.assertEqual(v.line, 'abcdefb')
