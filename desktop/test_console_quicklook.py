# SPDX-License-Identifier: GPL-2.0-or-later
"""Quick Look stays local until a separate action and never authorizes sending."""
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

import console_attachments as attachments
from console_picker import Picker
from console_quicklook import QuickLook, breadcrumbs
from console_rich import width


class QuickLookTests(unittest.TestCase):
    def setUp(self):
        self.home = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.dict(os.environ, HOME=str(self.home)))
        self.view = Mock(project_root=None, chat=None, line='draft')
        self.folder = self.home/'Blue Hills'
        self.folder.mkdir()
        self.path = self.folder/"June's notes.md"
        self.path.write_text('# Walking\n\n**Distance** 7 km\n' + '星 Trail\n'*40 + 'Last stop')

    def draw(self, look, h=24, w=90):
        calls = []

        def put(y, x, value, style):
            self.assertTrue(0 <= y < h)
            self.assertLess(x + width(value), w)
            calls.append((style, value))

        look.draw(self.view, put, h, w)
        return calls

    def test_only_explicit_preview_reads_and_back_preserves_selection(self):
        (self.folder/'alpha.md').touch()
        (self.folder/'credentials.json').touch()
        with patch('console_attachments.preview') as preview:
            picker = Picker(self.view, files=True)
            picker.paste('blue')
            picker.key(self.view, '\n')
            self.assertEqual(len(picker.items), 2)
            picker.key(self.view, curses.KEY_DOWN)
            self.assertIn(('Quick Look', ' '), picker.collection().actions(1))
            self.assertEqual(picker.key(self.view, ' '), ('quicklook', str(self.path)))
            preview.assert_not_called()
        look = QuickLook(self.path)
        self.assertEqual(look.key(' '), 'back')
        self.assertEqual(picker.index, 1)
        self.assertEqual(picker.key(self.view, '\n')[0], 'draft')
        picker.key(self.view, curses.KEY_LEFT)
        self.assertEqual((picker.folder, picker.query), (self.home, 'blue'))

    def test_markdown_scroll_resize_wheel_and_back(self):
        look = QuickLook(self.path)
        rows = self.draw(look)
        self.assertIn(('title', 'Walking'), rows)
        self.assertIn(('title', 'Distance'), rows)
        self.assertIn(('accent', "Home  ›  Blue Hills  ›  June's notes.md"), rows)
        self.assertTrue(breadcrumbs(self.path, 20).endswith(self.path.name))
        look.key(curses.KEY_NPAGE)
        self.assertEqual(look.scroll, 17)
        with patch('curses.getmouse', return_value=(0, 0, 0, 0, curses.BUTTON4_PRESSED)):
            look.key(curses.KEY_MOUSE)
        self.assertEqual(look.scroll, 16)
        self.draw(look, 12, 24)
        look.key(curses.KEY_END)
        self.assertIn(('text', 'Last stop'), self.draw(look, 12, 24))
        look.key(curses.KEY_HOME)
        self.assertEqual(look.scroll, 0)
        self.assertEqual(look.key('\x1b'), 'back')

    def test_actions_are_requests_and_recheck_identity(self):
        look = QuickLook(self.path)
        with patch('console_attachments.review') as review:
            self.assertIsNone(look.key('y'))
            for key, action in zip('erca', ['editor', 'reveal', 'copy', 'attach']):
                self.assertEqual(look.key(key), (action, str(self.path)))
            look.key('\t')
            self.assertIsNone(look.key('\x1b'))
            look.key(curses.KEY_RIGHT)
            look.key(curses.KEY_END)
            self.assertEqual(look.key('\n'), ('attach', str(self.path)))
            review.assert_not_called()
        replacement = self.home/'new.md'
        replacement.write_bytes(self.path.read_bytes())
        replacement.replace(self.path)
        for key in 'erca':
            with self.subTest(key=key), self.assertRaisesRegex(ValueError, 'changed'):
                look.key(key)

    def test_source_is_inert_and_uses_normal_review(self):
        source = self.home/'test script.py'
        source.write_text('def call():\n\treturn 42\nraise SystemExit\n')
        look = QuickLook(source)
        rows = self.draw(look)
        self.assertIn(('title', 'def'), rows)
        self.assertIn(('warning', '42'), rows)
        self.assertEqual(attachments.dropped_path(str(source)), str(source))
        item = attachments.review(source)
        payload = attachments.confirm(item)
        self.assertNotIn(str(self.home), payload)
        self.assertEqual(attachments.unpack(payload)['text'], source.read_text().expandtabs(4))
        source.write_text('api_key = "example"')
        for read in (QuickLook, attachments.review, lambda _: attachments.confirm(item)):
            with self.assertRaises(ValueError):
                read(source)

    def test_text_size_and_attachment_limits_are_independent(self):
        path = self.home/'lines.txt'
        path.write_text('    indented\n' * 1000)
        self.assertIn(('text', '    indented'), self.draw(QuickLook(path)))
        with self.assertRaises(ValueError):
            attachments.review(path)
        with path.open('wb') as stream:
            stream.truncate(128 * 1024 + 1)
        with patch('builtins.open', side_effect=AssertionError), self.assertRaises(ValueError):
            QuickLook(path)

    def test_no_links_pipes_credential_paths_or_unsafe_content(self):
        parent = self.home/'folder'
        parent.symlink_to(self.folder)
        link = self.home/'alias.md'
        link.symlink_to(self.path)
        pipe = self.home/'pipe.txt'
        os.mkfifo(pipe)
        hard = self.home/'hard.txt'
        hard.hardlink_to(self.path)
        for name in ['.hidden.md', 'auth.json', 'client_secret.json', 'id_rsa.txt',
                     'credentials.json', 'lumenstep-assistant.json', 'bad\u202e.txt']:
            path = self.home/name
            path.write_text('sample')
            with self.subTest(name=name), self.assertRaises(ValueError):
                QuickLook(path)
        for path in [pipe, hard, parent/self.path.name, link, self.folder/'..'/'alias.md']:
            with self.subTest(path=path), self.assertRaises(ValueError):
                QuickLook(path)
        text = self.home/'note.txt'
        for raw in [b'', b'\xff', b'\0', b'\x1b[2J', b'-----BEGIN PRIVATE KEY-----',
                    b'Authorization: Bearer example', b'password=example', 'a\u202eb'.encode()]:
            text.write_bytes(raw)
            with self.subTest(raw=raw), self.assertRaises(ValueError):
                QuickLook(text)

    def test_image_pan_fit_and_no_ocr_or_editor(self):
        from PIL import Image
        path = self.home/'Lake.png'
        Image.new('RGB', (160, 80), 'blue').save(path)
        with patch('console_attachments._ocr', side_effect=AssertionError):
            look = QuickLook(path)
            self.assertTrue(any(isinstance(style, tuple) for style, _ in self.draw(look)))
            look.key('+')
            self.draw(look, 12, 24)
            look.key(curses.KEY_RIGHT)
            self.assertGreater(look.image.center[0], .5)
            look.key('0')
            self.assertEqual(look.image.zoom, 1)
            self.assertIsNone(look.key('e'))
            self.assertEqual(look.key('a'), ('attach', str(path)))
            self.assertEqual(look.key(' '), 'back')
        path.write_bytes(b'invalid')
        with self.assertRaises(ValueError):
            QuickLook(path)
