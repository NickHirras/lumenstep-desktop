# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise keyboard focus with a private home and a monochrome terminal."""
import curses
import os
import tempfile
import unittest
from unittest.mock import Mock, patch
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

from console_chat import Chat
from console_rich import width
from console_tui import Console


class KeyboardTests(unittest.TestCase):
    def setUp(self):
        home = self.enterContext(tempfile.TemporaryDirectory())
        self.enterContext(patch.dict(os.environ, HOME=home, XDG_STATE_HOME=home, XDG_CONFIG_HOME=home,
                                     NO_COLOR='1', LUMEN_REDUCED_MOTION='1'))
        self.fetch = self.enterContext(patch('console_tui.execute', return_value=dict(
            lines=['Desk'], personal=False, dnd=False)))
        self.view = Console(Mock())

    def draw(self, h=7, w=24):
        screen = self.view.screen
        screen.reset_mock()
        screen.getmaxyx.return_value = h, w
        self.view.draw()
        self.assertIsNone(self.view.sweep.start)
        self.assertIsNone(self.view.focus.start)
        rows = [' '*w for _ in range(h)]
        for call in screen.addstr.call_args_list:
            y, x, part, _ = call.args
            self.assertLess(x+width(part), w)
            rows[y] = rows[y][:x]+part+rows[y][x+len(part):]
        return '\n'.join(rows)

    def test_guide_preserves_completion_and_remaps(self):
        view = self.view
        view.prefs['shortcuts'][:2] = ['/network', '']
        self.assertIn('F1 Help', self.draw())
        view.set_line('/')
        self.draw()
        view.key(curses.KEY_DOWN)
        self.draw()
        choice = view.options[view.selected][0]
        view.key(curses.KEY_F1)
        self.assertIn('Keyboard shortcuts', self.draw())
        self.assertIsNone(view.deadline())
        view.screen.get_wch.side_effect = iter('[200~y\r\x1b[201~')
        self.assertTrue(view.read_paste())
        with patch('curses.getmouse', return_value=(0, 4, 2, 0, curses.BUTTON5_PRESSED)):
            view.key(curses.KEY_MOUSE)
        self.assertEqual(view.shortcuts.offset, 1)
        view.key(curses.KEY_NPAGE)
        self.assertGreater(view.shortcuts.offset, 1)
        view.key(curses.KEY_END)
        self.assertIn('back out', self.draw())
        view.key(curses.KEY_HOME)
        rows = self.draw(30, 95)
        self.assertIn('Empty prompt', rows)
        self.assertRegex(rows, r'F2 +/network')
        self.assertRegex(rows, r'F3 +Off')
        view.key('\n')
        self.assertIsNone(view.shortcuts)
        self.assertEqual(view.line, '/')
        self.assertIn('› ' + choice, self.draw())
        view.key('\t')
        self.assertEqual(view.line, '/' + choice + ' ')
        self.fetch.assert_called_once_with(['status'])

    def test_remap_cannot_leave_action_picker_or_review(self):
        view = self.view
        view.actions = [('/windows', 'Browse'), ('/network', 'Show')]
        view.key('\t')
        for h in (7, 8, 9):
            self.assertIn('› /windows', self.draw(h))
        view.key(curses.KEY_DOWN)
        view.key(curses.KEY_F6)
        self.assertIsNone(view.preferences)
        self.assertIn('› /network', self.draw())
        view.key('\t')
        self.assertEqual(view.line, '/network ')
        view.pending = 'Save', Mock()
        view.key(curses.KEY_F1)
        self.assertIsNone(view.shortcuts)
        self.assertIn('Esc Back', self.draw())
        view.pending[1].assert_not_called()

    def test_chat_guide_and_picker_focus(self):
        view = self.view
        state = dict(id='test', title='Conversation', messages=[], name='Provider', model='one',
                     label='One', effort='', mode='safe', location='Local', mcp=False, folders=[],
                     running=False, vision=True, problem='', provider='a', older=False, approval=None)
        with patch('console_chat.rpc', return_value=state) as rpc:
            view.chat = Chat('test')
        view.set_line('An unsent draft')
        view.pos = 2
        view.key(curses.KEY_F1)
        rows = self.draw(28, 80)
        self.assertIn('Ctrl+K', rows)
        self.assertNotIn('Command prompt', rows)
        view.key('\x1b')
        self.assertEqual((view.line, view.pos), ('An unsent draft', 2))
        view.file_prompt()
        self.assertIn('Text  Tab', self.draw())
        view.key('\t')
        self.assertIn('Image  Tab', self.draw())
        view.key('\x1b')
        chat = view.chat
        chat.picked = []
        chat.catalog = dict(agents=[dict(name='Provider ' + str(i), id=str(i)) for i in range(6)])
        chat._pick()
        for i in range(6):
            self.assertIn('❯ Provider ' + str(i), self.draw())
            view.key(curses.KEY_DOWN)
        view.key('\x1b')
        self.assertEqual((view.line, view.pos), ('An unsent draft', 2))
        rpc.assert_called_once()

    def test_footer_navigation_is_inert_during_review(self):
        view = self.view
        self.draw(30, 125)
        pos = next(pos for pos, key in view.footer_keys.items() if key == '\x10')
        with patch('curses.getmouse', return_value=(0, *pos, 0, curses.BUTTON1_CLICKED)):
            view.key(curses.KEY_MOUSE)
            self.assertIsNotNone(view.picker)
            view.key('\x1b')
            action = Mock()
            view.pending = 'Run a command', action
            self.draw(30, 125)
            self.assertFalse(view.footer_keys)
            view.key(curses.KEY_MOUSE)
            self.assertIsNone(view.picker)
            action.assert_not_called()
