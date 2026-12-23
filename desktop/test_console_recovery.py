# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise recovery in a private prompt with no desktop or live devices."""
import curses
import os
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import console_commands
import console_recovery
from console_tui import Console


class Recovery(unittest.TestCase):
    def setUp(self):
        home = self.enterContext(tempfile.TemporaryDirectory())
        self.enterContext(patch.dict(os.environ, HOME=home, XDG_STATE_HOME=home, XDG_CONFIG_HOME=home,
                                     NO_COLOR='1', LUMEN_REDUCED_MOTION='1'))
        self.execute = self.enterContext(patch('console_tui.execute', return_value=dict(
            lines=['Desk'], personal=False, dnd=False)))
        self.view = Console(Mock())
        self.view.screen.getmaxyx.return_value = 24, 80
        self.execute.reset_mock()

    def press(self, key):
        self.view.key(key)
        self.view.screen.reset_mock()
        self.view.draw()
        return '\n'.join(call.args[2] for call in self.view.screen.addstr.call_args_list)

    def enter(self, line):
        self.view.set_line(line)
        self.view.draw()
        return self.press('\n')

    def test_ranked_menu_edits_only_the_command(self):
        v = self.view
        suffix = '  move  @12 "Writing Room"  '
        screen = self.enter('/windwos' + suffix)
        self.assertIn('Did you mean', screen)
        self.assertIn('Enter/Tab edit', screen)
        self.assertIn('› /windows', screen)
        self.assertNotIn('Writing Room', str(v.rows))
        self.assertGreater(len(v.options), 1)
        second = v.options[1][0]
        self.assertIn('› ' + second, self.press(curses.KEY_DOWN))
        self.assertIn('› /windows', self.press(curses.KEY_UP))
        self.press(curses.KEY_ENTER)
        self.assertEqual(v.line, '/windows' + suffix)
        self.assertEqual(v.pos, len(v.line))
        self.assertFalse(v.corrections)
        self.assertFalse(v.history)
        self.assertFalse(v.pending)
        self.execute.assert_not_called()

    def test_compact_tab_escape_and_manual_edit(self):
        v = self.view
        v.screen.getmaxyx.return_value = 7, 24
        self.assertIn('› /windows', self.enter('/windwos'))
        self.press(curses.KEY_DOWN)
        selected = v.options[v.selected][0]
        v.screen.getmaxyx.return_value = 25, 80
        self.assertIn('› ' + selected, self.press(curses.KEY_RESIZE))
        self.press('\t')
        self.assertEqual(v.line, selected + ' ')
        self.enter('/windwos')
        self.press('\x1b')
        self.assertFalse(v.options)
        self.assertEqual(v.line, '/windwos')
        self.press('\n')
        self.press('\x7f')
        self.assertEqual(v.line, '/windwo')
        self.assertFalse(v.corrections)
        self.execute.assert_not_called()

    def test_mouse_and_custom_command_stay_in_editor(self):
        console_commands.handle(['save', 'recap', 'Summarize {topic}'])['apply']()
        v = self.view
        self.enter('/recpa topic="Private notes"')
        self.assertEqual(v.options[0], ('/recap', 'Custom command'))
        self.assertNotIn('Summarize', str(v.rows))
        row = next(y for y, pick in v.picks.items() if pick == 0)
        with patch('curses.getmouse', return_value=(0, 4, row, 0, curses.BUTTON1_DOUBLE_CLICKED)):
            self.press(curses.KEY_MOUSE)
        self.assertEqual(v.line, '/recap topic="Private notes"')
        self.assertIsNone(v.chat)
        self.execute.assert_not_called()

    def test_corrections_dismiss_on_share_and_undo_is_local(self):
        self.enter('/windwos')
        self.press('\n')
        self.assertFalse(self.view.options or self.view.ghost)
        self.press('\x1f')
        self.assertEqual(self.view.line, '/windwos')
        console_commands.handle(['save', 'recap', 'Summarize {topic}'])['apply']()
        self.enter('/recpa')
        self.assertTrue(self.view.corrections)
        self.view.completion_privacy(dict(sharing=True))
        self.assertFalse(self.view.corrections)
        self.enter('/recpa')
        self.assertNotIn('/recap', dict(self.view.options))
        self.execute.assert_not_called()

    def test_no_match_or_oversize(self):
        self.assertIn('/help', self.enter('/zzzzzzzz'))
        self.assertFalse(self.view.options)
        with self.assertRaisesRegex(ValueError, 'Shorten'):
            console_recovery.replace_command('/w ' + 'x'*4093, '/windows')
        self.execute.assert_not_called()

    def test_validation_errors_retain_diagnostics_and_draft(self):
        v = self.view
        for line, error, hint in (
                ('/windows focus', 'Use windows list, focus TARGET, move TARGET DESK or tile TARGET POSITION.', 'choose a window'),
                ('/windows focus Editor', 'Multiple matching windows. Use a number from the list.', '/windows list'),
                ('/audio voluem 50', 'Try lumen audio [volume N|use DEVICE]', '/audio volume'),
                ('/audio volume', 'Try lumen audio [volume N|use DEVICE]', '/audio volume 50'),
                ('/audio volume loud', 'Enter a whole number from 0 to 100.', '/audio volume 50'),
                ('/audio mute', 'No selected sink device', '/audio use @ID'),
                ('/power brightness 45', 'Display brightness control is unavailable in this session.', '/doctor power'),
                ('/bluetooth connect Headphones', 'Choose one available target for connect from lumen bluetooth.', '/bluetooth')):
            with self.subTest(line=line):
                self.execute.reset_mock()
                self.execute.side_effect = RuntimeError(error)
                v.rows.clear()
                v.set_line(line)
                self.press('\n')
                self.assertIn(('error', error), v.rows)
                self.assertIn(hint, v.rows[-1][1])
                self.assertEqual(v.line, line)
                self.assertFalse(v.options)
                self.assertIsNone(v.pending)
                self.execute.assert_called_once()

    def test_uncertain_outcome_is_not_a_validation_failure(self):
        self.execute.side_effect = RuntimeError('Connection lost. Check the desktop before retrying.')
        self.view.set_line('/audio mute')
        with self.assertRaisesRegex(RuntimeError, 'Connection lost'):
            self.view.submit()
        self.assertFalse(self.view.corrections)
        self.execute.assert_called_once()


if __name__ == '__main__':
    unittest.main()
