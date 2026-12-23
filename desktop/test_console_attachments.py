# SPDX-License-Identifier: GPL-2.0-or-later
"""Review, local OCR and text-only handoff, with disposable data."""
import json
import os
from pathlib import Path
import shlex
import tempfile
import unittest
from unittest.mock import Mock, patch
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import console_attachments as attachments


class AttachmentTests(unittest.TestCase):
    def setUp(self):
        self.home = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.dict(os.environ, HOME=str(self.home)))
        self.note = self.home/"Team's notes.md"
        self.note.write_bytes('星\r\n\t/quiet off\n'.encode())

    def test_drop_is_one_local_reference_without_side_effects(self):
        name = str(self.note)
        native = "'" + name.replace("'", "'\\''") + "'"
        for value in (name, native, shlex.quote(name), shlex.quote(name) + ' ', self.note.as_uri(),
                      self.note.as_uri().replace('file://', 'file://localhost') + '\r\n'):
            self.assertEqual(attachments.dropped_path(value), name)
        self.assertEqual(attachments.dropped_path('~/New.md'), '~/New.md')
        for value in ('file://example.com/data.md', 'file:///bad%0Aname.md', 'file:///bad%FF.md',
                      'https://example.com/data.md', "'/a.md' '/b.md'", "/a.md\n/b.md", '/dev/null',
                      '/foo.md; touch /tmp/done', "'/foo.txt", '', 'word', '$(cat /a.md)'):
            with self.subTest(value=value):
                self.assertIsNone(attachments.dropped_path(value))

    def test_only_reviewed_text_crosses_the_socket(self):
        item = attachments.review(self.note)
        self.assertEqual(item['size'], self.note.stat().st_size)
        self.assertEqual(item['name'], self.note.name)
        self.assertEqual(item['text'], '星\n    /quiet off\n')
        payload = attachments.confirm(item, 'Translate this')
        self.assertNotIn('notes', payload)
        self.assertNotIn(str(self.home), payload)
        self.assertEqual(attachments.unpack(payload), dict(kind='text', title=item['title'], text=item['text']))

    def test_mutation_replacement_and_removal_require_review(self):
        item = attachments.review(self.note)
        with self.assertRaises(ValueError):
            attachments.confirm(item | {'text': 'changed'})
        replacement = self.home/'same.md'
        replacement.write_bytes(self.note.read_bytes())
        replacement.replace(self.note)
        with self.assertRaises(ValueError):
            attachments.confirm(item)
        item = attachments.review(self.note)
        self.note.write_text('Changed')
        with self.assertRaises(ValueError):
            attachments.confirm(item)
        self.note.unlink()
        with self.assertRaises(ValueError):
            attachments.confirm(item)

    def test_no_links_or_hidden_credentials_or_pipes(self):
        private = self.home/'.ssh'
        private.mkdir()
        secret = private/'key.txt'
        secret.write_text('protected')
        link = self.home/'link.md'
        link.symlink_to(self.note)
        parent = self.home/'subdir'
        parent.symlink_to(private)
        pipe = self.home/'fifo.txt'
        os.mkfifo(pipe)
        hardlink = self.home/'key.txt'
        hardlink.hardlink_to(secret)
        credential = self.home/'auth.json'
        credential.write_text('{}')
        for path in (secret, link, parent/'key.txt', pipe, hardlink, credential):
            with self.subTest(path=path), self.assertRaises(ValueError):
                attachments.review(path)

    def test_bounded_text_and_packet(self):
        for bad in (b'', b'\xff', b'X' * 8193, b'\x1b]0;Title', b'a\x00b', b'-----BEGIN PRIVATE KEY-----',
                    b'</attached_context>', 'hidden\u202e.md'.encode()):
            self.note.write_bytes(bad)
            with self.subTest(text=bad[:10]), self.assertRaises(ValueError):
                attachments.review(self.note)
        self.note.write_text('X' * 8192)
        item = attachments.review(self.note)
        self.assertTrue(attachments.confirm(item, 'X' * 4096))
        with self.assertRaises(ValueError):
            attachments.confirm(item, '星' * 4096)

    def test_broker_rejects_malformed_context(self):
        for value in (None, {}, ['text'], ['ocr', {}], ['other', 'x'], [[], 'x'], ['text', '\x1b\t'],
                      ['text', 'x' * 8193], ['ocr', '</attached_context>'], ['text', 'hi', '/folder']):
            with self.subTest(value=str(value)[:32]), self.assertRaises(ValueError):
                attachments.unpack(json.dumps(value))

    def test_local_screenshot_recognition_and_revalidation(self):
        from test_capture_ocr import render_synthetic_inspect_card
        image = render_synthetic_inspect_card(self.home/'Sample.png')
        item = attachments.review(image)
        self.assertEqual(item['kind'], 'ocr')
        self.assertIn('offline', item['text'].lower())
        self.assertEqual(item['size'], image.stat().st_size)
        with patch('capture.extract_ocr_text', side_effect=AssertionError):
            self.assertEqual(attachments.unpack(attachments.confirm(item))['text'], item['text'])
            image.write_bytes(b'replacement')
            with self.assertRaises(ValueError):
                attachments.confirm(item)

    def test_image_format_bounds_and_empty_result(self):
        from PIL import Image
        path = self.home/'Frame.jpg'
        path.write_bytes(b'not an image')
        with self.assertRaises(ValueError):
            attachments.review(path)
        Image.new('RGB', (32, 32)).save(path, format='PNG')
        with self.assertRaises(ValueError):
            attachments.review(path)
        Image.new('RGB', (32, 32)).save(path, format='JPEG')
        with patch('capture.extract_ocr_text', return_value='') as ocr:
            with patch('capture.SCROLL_MAX_PIXELS', 100), self.assertRaises(ValueError):
                attachments.review(path)
            ocr.assert_not_called()
            with self.assertRaisesRegex(ValueError, 'No text'):
                attachments.review(path)
            self.assertFalse(ocr.call_args.args[0].exists())
            self.assertLessEqual(ocr.call_args.kwargs['timeout'], 3)

    def test_broker_sends_text_once_without_changing_grants_or_copying_private_content(self):
        from assistant_broker import AssistantBroker

        self.enterContext(patch.dict(os.environ, LUMEN_ASSISTANT_TEST='1', XDG_RUNTIME_DIR=str(self.home)))
        desktop = Mock()
        desktop.mcp.config.enabled = False
        broker = AssistantBroker(desktop, runtime_dir=self.home, out_dir=self.home, home_dir=self.home,
                                 pref_path=self.home/'settings', threads_path=self.home/'threads', personal=True)
        self.addCleanup(broker.shutdown)
        submit = self.enterContext(patch.object(broker._pool, 'submit'))
        view = broker.console_chat('new')
        tid = view['id']
        thread = broker.threads[0]
        item = attachments.review(self.note)
        payload = attachments.confirm(item, 'Summarize')
        args = ['send', tid, view['revision'], 'Summarize']
        with self.assertRaises(ValueError):
            broker.console_request(args + ['{"path": "/file"}'])
        for update in [dict(mode='full_access'), dict(attachments=[{'text': 'Keep'}]),
                       dict(attached_folders=['/new']), dict(draft_text='Keep this too')]:
            with patch.dict(thread, update), self.assertRaises(ValueError):
                broker.console_request(args + [payload])
        submit.assert_not_called()
        broker.console_request(args + [payload])
        turn = submit.call_args.args[3]
        self.assertEqual([turn.cwd, *turn.attached_folders], view['folders'])
        self.assertFalse(turn.full_access)
        self.assertEqual(turn.prompt, f'<attached_context title="{item["title"]}">\n'
                                      f'{item["text"]}\n</attached_context>\n\nSummarize')
        self.assertEqual(thread['messages'][0]['text'], 'Summarize')
        self.assertTrue(broker.console_chat(tid)['messages'][0]['attached'])
        self.assertNotIn('/quiet off', (self.home/'threads').read_text())
        desktop.mcp.set_enabled.assert_not_called()
