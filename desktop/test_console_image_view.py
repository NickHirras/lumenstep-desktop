# SPDX-License-Identifier: GPL-2.0-or-later
"""The local picture inspector is a read-only child of attachment review."""
import curses
from io import BytesIO
import os
from pathlib import Path
import struct
import tempfile
import unittest
from unittest.mock import Mock, patch

from PIL import Image
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import console_attachments as attachments
from console_art import Palette, SWEEP
from console_chat import Chat
import console_image_view as preview
from console_rich import width
from console_tui import Console


class ImageViewTests(unittest.TestCase):
    def setUp(self):
        self.home = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.dict(os.environ, HOME=str(self.home), NO_COLOR='1',
                                     XDG_RUNTIME_DIR=str(self.home), LUMEN_REDUCED_MOTION='YES'))
        self.path = self.home/'Inspection card.png'
        image = Image.new('RGB', (480, 240), 'navy')
        image.paste('yellow', (240, 0, 480, 240))
        image.save(self.path)
        self.item = attachments.review(self.path, image=True)
        self.view = preview.ImageView(self.item)

    def test_fit_uses_cell_aspect_in_both_views(self):
        for px, expected in [(400, 40), (500, 50)]:
            with patch('fcntl.ioctl', return_value=struct.pack('4H', 20, 100, 1000, px)):
                rows = preview.thumbnail(self.item['pixels'])
                self.assertEqual(len(rows), 10)
                self.assertTrue(all(sum(len(text) for _, text in row) == expected for row in rows))
                box, size = self.view._viewport(80, 10)
                self.assertEqual(box, (0, 0, 480, 240))
                self.assertEqual(size, (expected, 10))
                narrow = preview.thumbnail(self.item['pixels'], 20)
                self.assertEqual(len(narrow), 200 // expected)
        with patch.dict(os.environ, TMUX='/tmp/tmux-1000/lumenstep-terminal,128,0'):
            with patch('fcntl.ioctl', return_value=struct.pack('4H', 24, 80, 1280, 768)):
                self.assertEqual(preview._aspect(), 2.5)
            with patch('fcntl.ioctl', return_value=struct.pack('4H', 24, 80, 720, 432)):
                self.assertEqual(preview._aspect(), 2)
        with patch('fcntl.ioctl', side_effect=OSError), patch.dict(os.environ, TERM_PROGRAM='LumenStepTerminal'):
            self.assertEqual(preview._aspect(), 2.5)

    def test_navigation_zoom_fit_and_resize_stay_in_bounds(self):
        for key in ('+', '=', '+', '+', '+', '+'):
            self.view.key(key)
        self.assertEqual(self.view.zoom, 32)
        for width, height in ((20, 6), (120, 30), (40, 60)):
            self.view._viewport(width, height)
            for key in (curses.KEY_RIGHT, curses.KEY_DOWN, curses.KEY_LEFT, curses.KEY_UP):
                for _ in range(140):
                    self.view.key(key)
                box, size = self.view._viewport(width, height)
                self.assertTrue(0 <= box[0] < box[2] <= 480)
                self.assertTrue(0 <= box[1] < box[3] <= 240)
                self.assertTrue(0 < size[0] <= width and 0 < size[1] <= height)
                if key == curses.KEY_DOWN:
                    self.assertEqual(box[2:], (480, 240))
            self.assertEqual(box[:2], (0, 0))
        with patch('curses.getmouse', return_value=(0, 0, 0, 0, curses.BUTTON5_PRESSED)):
            self.view.key(curses.KEY_MOUSE)
        self.assertEqual(self.view.zoom, 16)
        with patch('curses.getmouse', return_value=(0, 0, 0, 0, curses.BUTTON4_PRESSED)):
            self.view.key(curses.KEY_MOUSE)
        self.assertEqual(self.view.zoom, 32)
        self.view.key('0')
        self.assertEqual(self.view._viewport(20, 6)[0], (0, 0, 480, 240))
        for key in ('\n', '\r', '\x1b', curses.KEY_ENTER):
            self.assertEqual(self.view.key(key), 'back')

    def test_monochrome_no_motion_compact_and_wide(self):
        terminal = Mock(palette=Palette())
        for h, w in ((12, 24), (18, 40), (24, 80), (65, 160)):
            picture = []
            def put(y, x, value, style):
                self.assertTrue(0 <= y < h and 0 <= x and x+width(value) < w)
                if isinstance(style, tuple):
                    text, attr = preview.cell(terminal.palette, style, value)
                    self.assertEqual(attr, 0)
                    picture.extend(text)

            with patch('curses.init_pair') as init:
                self.view.draw(terminal, put, h, w)
                init.assert_not_called()
            self.assertGreater(len(set(picture)), 1)

    def test_adaptive_colors_reuse_slots_for_reversed_halves(self):
        del os.environ['NO_COLOR']
        self.enterContext(patch.multiple(curses, COLORS=256, COLOR_PAIRS=256, create=True))
        self.enterContext(patch('curses.has_colors', return_value=True))
        self.enterContext(patch('curses.use_default_colors'))
        init = self.enterContext(patch('curses.init_pair'))
        self.enterContext(patch('curses.color_pair', side_effect=lambda i: i))
        palette = Palette()
        for theme in ('dark', 'light'):
            palette.adapt(theme, None)
            for i in range(24):
                palette.banner(lambda *args: None, 5, 120, SWEEP*i/24, True)
            self.assertLess(len(palette.pairs), 84)
            indices = set()
            for i in range(18):
                for j in range(18):
                    glyphs, index = preview.cell(palette, ((i, 18+i), (j, 18+j)), '░░')
                    indices.add(index)
                    self.assertEqual(glyphs, ('▀' if i < j else '▄' if i > j else ' ') * 2)
            self.assertEqual(len(indices), 171)
            self.assertTrue(all(83 < i < 255 for i in indices))
        init.reset_mock()
        preview.cell(palette, ((0, 23), (1, 15)), ' ')
        preview.cell(palette, ((1, 15), (0, 23)), ' ')
        self.assertEqual(init.call_count, 1)

    def test_viewer_does_not_dispatch_or_change_the_review(self):
        self.enterContext(patch('console_tui.execute', return_value=dict(lines=['Desk'], dnd=False, personal=False)))
        state = dict(id='t-12345678', revision='known', name='Offline', model='test',
                     label='', effort='', mode='safe', mcp=False, title='New thread',
                     problem='', folders=[], vision=True, running=False, location='On this device')
        rpc = self.enterContext(patch('console_chat.rpc', return_value=state))
        screen = Mock()
        screen.getmaxyx.return_value = (12, 24)
        console = Console(screen)
        chat = console.chat = Chat('new')
        chat.attachment = self.item
        console.set_line('Describe this card')
        console.key('\n')
        review = chat.review
        self.assertIn('Image preview', chat.hint())
        rpc.reset_mock()
        self.path.write_bytes(b'Changed after review')
        console.key('i')
        console.draw()
        with Image.open(BytesIO(self.item['pixels'])) as frozen:
            self.assertEqual(console.image_view.image.tobytes(), frozen.tobytes())
        console.key('+')
        console.key('y')
        screen.get_wch.side_effect = iter('[200~\ny\x1b[201~')
        self.assertTrue(console.read_paste())
        self.assertIsNotNone(console.image_view)
        self.assertIsNone(console.deadline())
        console.key('\x1b')
        self.assertIsNone(console.image_view)
        self.assertIs(chat.review, review)
        self.assertEqual(console.line, 'Describe this card')
        with self.assertRaisesRegex(ValueError, 'changed'):
            console.key('y')
        rpc.assert_not_called()
