# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise the Notes child process against the same stand-in broker as Camera."""
import hashlib
import io
import json
from pathlib import Path
import stat
import subprocess
import sys
import tempfile
import unittest

NOTES = Path(__file__).resolve().parent
sys.path.insert(0, str(NOTES.parent / 'desktop'))
import testenv
testenv.isolate()
from test_camera_mcp import AssistantSocket, Image


class AskAssistantTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name) / 'home'
        self.runtime = Path(tmp.name) / 'run'
        self.home.mkdir(mode=0o700)
        self.runtime.mkdir(mode=0o700)
        self.env = {'HOME': str(self.home), 'XDG_RUNTIME_DIR': str(self.runtime)}
        self.preview = self.runtime / 'lumen-assistant-preview'
        self.personal = self.home / 'LumenStep/Assistant'

    def invoke(self, data, *flags, success=True):
        child = subprocess.run([NOTES / 'ask-assistant', *flags], input=data, env=self.env,
                               capture_output=True, timeout=15)
        self.assertEqual(child.stderr, b'')
        self.assertEqual(child.returncode, 0 if success else 1, child.stdout)
        result = json.loads(child.stdout)
        if success:
            self.assertEqual(result, {'ok': True, 'staged': True})
        else:
            self.assertFalse(result['ok'])
            self.assertTrue(result['error'])
            self.assertNotIn(b'PRIVATE', child.stdout)
        return result

    def draft(self, data, *flags):
        broker = AssistantSocket(self.runtime / 'lumen-assistant.sock')
        try:
            self.invoke(data, *flags)
        finally:
            broker.close()
        (request,) = broker.requests
        self.assertEqual(set(request), {'op', 'new_thread', 'auto_send', 'prompt', 'attachment'})
        self.assertEqual(request['op'], 'stage_attachment')
        self.assertIs(request['new_thread'], True)
        self.assertIs(request['auto_send'], False)
        self.assertNotIn('PRIVATE', json.dumps(request))
        att = request['attachment']
        path = Path(att.get('file_path') or att['image_path'])
        self.assertEqual(list(path.parent.iterdir()), [path])
        self.assertEqual(stat.S_IMODE(path.parent.stat().st_mode), 0o700)
        self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o600)
        self.assertEqual(att['sha256'], hashlib.sha256(path.read_bytes()).hexdigest())
        self.assertEqual(att['size_bytes'], path.stat().st_size)
        return request['prompt'], att, path

    @unittest.skipUnless(Image, 'Pillow is not installed')
    def test_wireframe_stages_only_visible_pixels_in_preview(self):
        from PIL import PngImagePlugin

        png = io.BytesIO()
        metadata = PngImagePlugin.PngInfo()
        metadata.add_text('Comment', 'PRIVATE')
        image = Image.new('RGB', (60, 30), 'white')
        image.putpixel((10, 5), (26, 46, 66))
        image.save(png, 'PNG', pnginfo=metadata)
        prompt, att, path = self.draft(png.getvalue(), '--wireframe')
        for word in ('ProjectCenter', 'LumenKit', 'HIG'):
            self.assertIn(word, prompt)
        self.assertEqual((att['kind'], att['width'], att['height']), ('image', 60, 30))
        self.assertEqual(path.parent.parent, self.preview)
        self.assertFalse(self.personal.exists())
        self.assertTrue(path.match('inspect-*.png'))
        self.assertNotIn(b'PRIVATE', path.read_bytes())
        with Image.open(path) as staged:
            self.assertEqual(staged.tobytes(), image.tobytes())

    def test_text_is_a_private_attachment_not_a_command(self):
        self.env['LUMEN_PERSONAL'] = '1'
        data = '/PRIVATE\n  Décisions ✓\n'.encode()
        prompt, att, path = self.draft(data, '--text')
        self.assertNotIn('ProjectCenter', prompt)
        self.assertEqual((att['kind'], att['file_kind'], att['lines']), ('file', 'text', 2))
        self.assertEqual(path.parent.parent, self.personal)
        self.assertFalse(self.preview.exists())
        self.assertTrue(path.match('attach-*.txt'))
        self.assertEqual(path.read_bytes(), data)

    def test_text_limit_counts_bytes_and_does_not_truncate(self):
        data = 'π'.encode() * (64 * 1024)
        prompt, _, path = self.draft(data, '--text', '--wireframe')
        self.assertIn('ProjectCenter', prompt)
        self.assertEqual(path.read_bytes(), data)
        result = self.invoke(data + b'x', '--text', success=False)
        self.assertIn('too large', result['error'])
        self.assertEqual(list(self.preview.iterdir()), [path.parent])

    def test_invalid_input_does_not_stage_or_echo_the_selection(self):
        for data, flags in [(b'', []), (b'PRIVATE', []), (b'\x89PNG\r\n\x1a\nPRIVATE', []),
                            (b' \n', ['--text']), (b'PRIVATE\xff', ['--text']), (b'PRIVATE\0', ['--text'])]:
            with self.subTest(size=len(data), flags=flags):
                self.invoke(data, *flags, success=False)
                self.assertFalse(self.preview.exists())
        result = self.invoke(bytes(16 * 1024 * 1024 + 1), success=False)
        self.assertIn('too large', result['error'])
        self.assertFalse(self.preview.exists())

    def test_locked_session_does_not_stage(self):
        (self.runtime / 'locked').touch()
        self.invoke(b'PRIVATE', '--text', success=False)
        self.assertFalse(self.preview.exists())

    def test_failed_handoff_removes_only_its_own_copy(self):
        self.preview.mkdir()
        earlier = self.preview / 'earlier'
        earlier.mkdir()
        self.invoke(b'PRIVATE', '--text', '--wireframe', success=False)
        self.assertEqual(list(self.preview.iterdir()), [earlier])


if __name__ == '__main__':
    unittest.main()
