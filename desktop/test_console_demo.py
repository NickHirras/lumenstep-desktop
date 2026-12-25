# SPDX-License-Identifier: GPL-2.0-or-later
"""The sample desktop never needs a shell or an account."""
import curses
import os
import sys
import tempfile
import unittest
from types import SimpleNamespace
from unittest.mock import Mock, patch

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

from console_art import Light, Palette
from console_demo import Demo
from console_demo_data import ALERTS, MAIL, SEARCH, SAMPLES, TASKS, TOUR
from console_rich import width


class DemoTests(unittest.TestCase):
    def setUp(self):
        home = self.enterContext(tempfile.TemporaryDirectory())
        self.enterContext(patch.dict(os.environ, HOME=home, XDG_CONFIG_HOME=home, XDG_STATE_HOME=home,
                                     LUMEN_REDUCED_MOTION='1', NO_COLOR='1'))
        self.view = SimpleNamespace(palette=Palette('mono'), screen=Mock(), sweep=Light(True))
        self.panel = Demo(self.view, [])

    def keys(self, *keys):
        for key in keys:
            self.assertIsNone(self.panel.key(self.view, key))

    def draw(self, h=28, w=102, age=None):
        lines = [' '*w for _ in range(h)]

        def put(y, x, s, style):
            self.assertIn(y, range(h))
            self.assertGreaterEqual(x, 0)
            self.assertLess(x+width(s), w, (s, x, w))
            if isinstance(style, str):
                self.assertIn(style, self.view.palette.styles)
            lines[y] = lines[y][:x] + s + lines[y][x+width(s):]

        self.panel.draw(self.view, put, h, w, age)
        y, x = self.view.screen.move.call_args.args
        self.assertIn(y, range(h))
        self.assertIn(x, range(w))
        self.assertIn('Fictional', lines[0])
        self.assertIsNone(self.panel.next_tick)
        self.assertIsNone(self.panel.collection())
        return '\n'.join(line.rstrip() for line in lines)

    def mouse(self, x, y, event):
        with patch('curses.getmouse', return_value=(0, x, y, 0, event)):
            self.keys(curses.KEY_MOUSE)

    def test_tour_is_interactive_offline_and_disposable(self):
        for target in ('console_cli.rpc', 'console_cli.execute', 'builtins.open', 'pathlib.Path.open',
                       'socket.socket', 'subprocess.Popen'):
            self.enterContext(patch(target, side_effect=AssertionError(target)))
        self.panel = Demo(self.view, ['ignored'], tour=True)
        for i, section in enumerate(TOUR):
            self.assertEqual(self.panel.section, section)
            self.assertIn(f'Tour {i+1}/{len(TOUR)}', self.draw())
            if section == SEARCH:
                self.keys(*'pier')
                self.assertGreater(len(self.panel.browser.visible), 3)
                self.assertIn('✓ Which year for Pier 6?', self.draw())
            else:
                self.keys('\n')
                self.assertIn('Enter ' + section.action, self.draw())
                self.keys('\n')
                record = SAMPLES[self.panel.opened]
                left = [line.partition('│')[0].strip() for line in self.draw().splitlines()]
                self.assertIn(' '.join(record.outcome.split()), ' '.join(' '.join(left).split()))
                self.assertIn('Enter ' + section.undo, self.draw())
            self.panel.refresh()
            self.keys('\t')
        self.assertIsNone(self.panel.section)
        self.assertIn('1/3 done', self.draw())
        self.assertIn('1 draft', self.draw())
        self.keys('\t', '\t', curses.KEY_BTAB)
        self.assertEqual(self.panel.section, ALERTS)
        self.assertIn('Snoozed', self.draw())
        self.keys(curses.KEY_BTAB)
        self.assertIsNone(self.panel.section)
        self.assertIsNone(self.view.sweep.start)
        self.panel.close()
        self.panel = Demo(self.view, [])
        self.assertIn('3 new', self.draw())
        self.assertIn('0/3 done', self.draw())
        self.assertNotIn('1 draft', self.draw())

    def test_search_related_record_and_return(self):
        self.keys('/', *'pier', curses.KEY_DOWN)
        self.assertEqual(self.panel.browser.selected, 'luca')
        self.keys(curses.KEY_RIGHT, *'see')
        self.assertIn('See Collect catalogues', self.draw())
        self.keys('\n')
        self.assertEqual(self.panel.opened, 'boat')
        self.keys('\n')
        self.assertIn('Reminder set for 17:20.', self.draw())
        self.keys('\x1b')
        self.assertEqual(self.panel.browser.selected, 'luca')
        self.assertEqual(self.panel.browser.query, 'pier')
        self.keys('\x15', *'missing', '\n', curses.KEY_RIGHT)
        self.assertIn('No matches', self.draw(12, 24))
        self.assertIsNone(self.panel.opened)
        self.keys('\x1b', '\x1b', curses.KEY_END, 'm', 'a', 'i', 'l', '\n')
        self.assertEqual(self.panel.section, MAIL)
        self.keys('\x1b', '\x1b')
        self.assertEqual(self.panel.browser.selected, TASKS)

    def test_follow_a_link_without_losing_reader_position(self):
        self.keys('/', *'Iris', '\n')
        self.draw(12, 24)
        self.keys(curses.KEY_END)
        previous = self.panel.scroll
        self.assertIn('→ Related', self.draw())
        self.keys(curses.KEY_RIGHT)
        self.assertIn('← Back to', self.draw())
        self.assertEqual(self.panel.opened, 'iris')
        self.keys('\n', '\x1b')
        self.assertEqual(self.panel.opened, 'proof')
        self.assertEqual(self.panel.scroll, 0)
        self.assertEqual(self.panel.changed, {'iris'})
        self.draw(12, 24)
        self.keys(curses.KEY_END, curses.KEY_RIGHT, '\x1b')
        self.assertEqual(self.panel.scroll, previous)

    def test_clipboard_and_exit_guard(self):
        self.panel.paste('/exit\ny\nsecret')
        self.assertNotIn('secret', self.draw())
        self.keys('\x1b')
        self.assertIn('Leave sample desktop?', self.draw(12, 24))
        self.panel.paste('y')
        self.assertTrue(self.panel.leaving)
        self.keys('\n')
        self.assertFalse(self.panel.leaving)
        self.keys('\x03', '\x1b', '\x04')
        self.assertEqual(self.panel.key(self.view, 'y'), 'back')
        self.view.demo_only = True
        self.panel = Demo(self.view, [], tour=True)
        self.assertEqual(self.panel.key(self.view, '\x1b'), 'back')

    def test_pointer_selection_actions_and_scrollbar(self):
        self.draw()
        self.mouse(4, min(self.panel.browser.cells), curses.BUTTON5_PRESSED)
        self.assertEqual(self.panel.browser.selected, MAIL)
        self.mouse(4, min(self.panel.browser.cells)+1, curses.BUTTON1_DOUBLE_CLICKED)
        self.assertEqual(self.panel.section, MAIL)
        self.draw()
        self.mouse(4, min(self.panel.browser.cells), curses.BUTTON3_CLICKED)
        self.assertIn('Draft reply', self.draw(12, 24))
        self.panel.paste('draft')
        self.keys(curses.KEY_DOWN, curses.KEY_RIGHT)
        self.assertFalse(self.panel.changed)
        self.keys('\n')
        self.assertIn('Unsent reply', self.draw())
        self.keys('\n')
        self.assertNotIn('Unsent reply', self.draw())
        self.keys('\x1b', '\x1b', '/')
        self.draw(24, 88)
        b = self.panel.browser
        self.mouse(*max(b.track, key=b.track.get), curses.BUTTON1_DOUBLE_CLICKED)
        self.assertEqual(b.index, len(SAMPLES)-1)
        self.assertIsNone(self.panel.opened)
        self.draw(24, 88)
        self.mouse(70, max(b.cells), curses.BUTTON1_DOUBLE_CLICKED)
        self.assertIsNone(self.panel.opened)
        self.mouse(3, min(b.cells), curses.BUTTON1_CLICKED)
        self.assertEqual(b.index, b.first)

    def test_small_reader_and_resize_preserve_identity(self):
        self.keys('/', *'Which year', '\n')
        self.draw(12, 24)
        self.keys(curses.KEY_END)
        self.assertGreater(self.panel.scroll, 0)
        self.mouse(1, 4, curses.BUTTON4_PRESSED)
        self.assertLess(self.panel.scroll, self.panel.limit)
        self.keys('\n')
        self.assertIn('catching that!', self.draw(12, 24))
        self.assertIn('Unsent reply to Iris', self.draw())
        self.assertEqual(self.panel.scroll, 0)
        self.keys('\x1b', '\x02')
        self.draw()
        self.assertEqual(self.panel.browser.selected, 'iris')
        self.assertLess(self.panel.adjust, 0)
        self.keys('\x06')
        self.assertEqual(self.panel.adjust, 0)
        self.keys('\x15', *('山'*160))
        self.assertIn('No matches', self.draw(12, 24))

    def test_every_stop_and_sample_in_compact_layouts(self):
        for h, w in ((12, 24), (16, 36), (22, 76), (23, 76), (24, 90)):
            with self.subTest(h=h, w=w):
                self.panel = Demo(self.view, [])
                self.draw(h, w)
                self.keys('\t')
                for section in TOUR:
                    self.draw(h, w)
                    if section != SEARCH:
                        for _ in self.panel.browser.visible:
                            self.keys(curses.KEY_RIGHT)
                            self.draw(h, w)
                            self.keys('\x1b', '\n')
                            self.draw(h, w)
                            self.keys('\n')
                            self.draw(h, w)
                            self.keys('\x1b', curses.KEY_DOWN)
                    self.keys('\t')
                self.assertEqual(self.panel.changed, set(SAMPLES))

    def test_palette_and_motion_change_ink_only(self):
        for name, value in [('COLORS', 256), ('COLOR_PAIRS', 256), ('has_colors', lambda: True),
                            ('use_default_colors', lambda: None), ('init_pair', lambda *a: None),
                            ('color_pair', lambda i: i)]:
            self.enterContext(patch.object(curses, name, value, create=True))
        del os.environ['NO_COLOR']
        self.view.palette = Palette('aurora')
        for bg in ('0', '15'):
            os.environ['COLORFGBG'] = '7;' + bg
            self.view.palette.adapt(None, None)
            self.draw(age=.04)
            self.keys(curses.KEY_END)
            self.assertIn('Verify the year', self.draw())
            self.assertEqual(self.panel.browser.selected, TASKS)
