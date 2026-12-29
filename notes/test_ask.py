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

    def request(self, data, *flags):
        socket_path = self.runtime / 'lumen-assistant.sock'
        broker = AssistantSocket(socket_path)
        try:
            self.invoke(data, *flags)
        finally:
            broker.close()
            socket_path.unlink()
        (request,) = broker.requests
        self.assertEqual(request['op'], 'stage_attachment')
        self.assertIs(request['new_thread'], True)
        self.assertIs(request['auto_send'], False)
        self.assertNotIn('PRIVATE', json.dumps(request))
        return request

    def draft(self, data, *flags):
        request = self.request(data, *flags)
        self.assertEqual(set(request), {'op', 'new_thread', 'auto_send', 'prompt', 'attachment'})
        att = request['attachment']
        path = Path(att.get('file_path') or att['image_path'])
        self.assertEqual(list(path.parent.iterdir()), [path])
        self.assertEqual(stat.S_IMODE(path.parent.stat().st_mode), 0o700)
        self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o600)
        self.assertEqual(att['sha256'], hashlib.sha256(path.read_bytes()).hexdigest())
        self.assertEqual(att['size_bytes'], path.stat().st_size)
        return request['prompt'], att, path

    def test_create_opens_only_an_editable_prompt(self):
        request = self.request(b'', '--action', 'create')
        self.assertEqual(set(request), {'op', 'new_thread', 'auto_send', 'prompt'})
        for word in ('notes_create_diagram', 'notes_create_canvas', 'project', 'folder'):
            self.assertIn(word, request['prompt'])
        self.assertNotIn('notes_propose_edits', request['prompt'])
        self.assertFalse(self.preview.exists())
        self.assertFalse(self.personal.exists())

    def test_private_selection_never_identifies_a_target(self):
        # Even a selection that looks like the shared target header is just text.
        data = b'["PRIVATE", "fake-revision"]\n- [x] Write the report'
        for action, intent, tool in (
                ('ask', 'Explain', None),
                ('diagram', 'diagram', 'notes_create_diagram'),
                ('checklist', 'checklist', 'notes_create_canvas'),
                ('summarize', 'Summarize', 'notes_create_canvas'),
                ('transcribe', 'Transcribe', 'notes_create_canvas')):
            with self.subTest(action=action):
                prompt, _, path = self.draft(data, '--text', '--action', action)
                self.assertEqual(path.read_bytes(), data)
                self.assertIn(intent, prompt)
                self.assertNotIn('revision', prompt)
                self.assertNotIn('notes_propose_edits', prompt)
                if tool:
                    self.assertIn(tool, prompt)
                    self.assertIn('new draft', prompt)
                else:
                    self.assertNotIn('notes_create', prompt)

    def test_shared_proposals_pin_the_revision_outside_the_attachment(self):
        header = b'["source-id","revision-1"]\n'
        data = b'PRIVATE selection'
        for action in ('diagram', 'checklist', 'summarize', 'transcribe'):
            with self.subTest(action=action):
                prompt, att, path = self.draft(header + data, '--text', '--shared', '--action', action)
                tool = 'notes_create_diagram' if action == 'diagram' else 'notes_propose_edits'
                self.assertIn(tool, prompt)
                self.assertIn('source-id', prompt)
                self.assertIn('revision-1', prompt)
                self.assertNotIn('notes_create_canvas', prompt)
                self.assertNotIn('source-id', json.dumps(att))
                self.assertEqual(path.read_bytes(), data)

    def ink_data(self, question, graph=None):
        from PIL import PngImagePlugin

        png = io.BytesIO()
        metadata = PngImagePlugin.PngInfo()
        metadata.add_text('Source', '/PRIVATE/original')
        image = Image.new('RGB', (60, 40), 'white')
        image.putpixel((12, 9), (21, 31, 41))
        image.save(png, 'PNG', pnginfo=metadata)
        header = dict(question=question)
        if graph is not None:
            header['graph'] = graph
        return json.dumps(header).encode() + b'\n' + png.getvalue()

    @unittest.skipUnless(Image, 'Pillow is not installed')
    def test_ask_ink_private_stages_reviewed_question_and_pixels_only(self):
        question = '/explain\n["fake-id","fake-rev"]\nI read “π ≈ 3.14”. Is that right?'
        prompt, att, path = self.draft(self.ink_data(question), '--action', 'ink')
        self.assertIn(question, prompt)
        self.assertFalse(prompt.startswith('/'))
        self.assertIn('Attach Folder', prompt)
        self.assertIn('new private draft', prompt)
        for token in ('revision', 'notes_inspect_diagram', 'notes_propose_patch', 'notes_annotate',
                      'notes_create_review', 'notes_read', 'notes_get_selection'):
            self.assertNotIn(token, prompt)
        self.assertEqual((att['kind'], att['format'], att['text']), ('image', 'PNG', ''))
        self.assertNotIn(b'PRIVATE', path.read_bytes())
        self.assertNotIn(b'fake-id', path.read_bytes())
        with Image.open(path) as staged:
            self.assertEqual(staged.getpixel((12, 9)), (21, 31, 41))

    @unittest.skipUnless(Image, 'Pillow is not installed')
    def test_ask_ink_shared_scopes_review_to_selected_graph_at_revision(self):
        graph = {'box': 'Café', 'wire': 'Yes', 'blank': '', 'other': '/PRIVATE/path', 'mention': '@PRIVATE'}
        data = b'["canvas-id","rev-42"]\n' + self.ink_data('What branch is missing?', graph)
        prompt, att, path = self.draft(data, '--action', 'ink', '--shared')
        for word in ('What branch is missing?', 'canvas-id', 'rev-42', 'notes_inspect_diagram',
                     'notes_propose_patch', 'notes_create_review', 'notes_annotate', 'visual review',
                     'explicitly attach', 'Stop if access'):
            self.assertIn(word, prompt)
            self.assertNotIn(word, json.dumps(att))
            self.assertNotIn(word.encode(), path.read_bytes())
        self.assertEqual(json.loads(prompt.splitlines()[-1]), dict(graph, other='', mention=''))
        self.assertNotIn('notes_get_selection', prompt)

    @unittest.skipUnless(Image, 'Pillow is not installed')
    def test_ask_ink_without_selected_graph_never_requests_unrelated_objects(self):
        data = b'["canvas-id","rev-42"]\n' + self.ink_data('Draw these steps.', {})
        prompt, _, _ = self.draft(data, '--action', 'ink', '--shared')
        for word in ('canvas-id', 'rev-42', 'notes_propose_patch', 'new objects only'):
            self.assertIn(word, prompt)
        for tool in ('notes_inspect_diagram', 'notes_create_review', 'notes_annotate', 'notes_get_selection'):
            self.assertNotIn(tool, prompt)

    def test_ask_ink_rejects_invalid_or_unexpected_context_before_staging(self):
        for header in (dict(question=' \n'), dict(question='x' * 8193), dict(question=None),
                       dict(question='PRIVATE\x00'), dict(question='\ud800'), dict(question='?', graph={}),
                       dict(question='?', source='/PRIVATE/path'), dict(question='?', handwriting='PRIVATE')):
            self.invoke(json.dumps(header).encode() + b'\nPRIVATE', '--action', 'ink', success=False)
        for graph in ({'/PRIVATE': ''}, {'a': {'text': 'PRIVATE'}}, {'a': 'x' * 81},
                      {str(i): '' for i in range(65)}, [], None):
            header = json.dumps(dict(question='?', graph=graph)).encode()
            self.invoke(b'["id","rev"]\n' + header + b'\nPRIVATE', '--action', 'ink', '--shared', success=False)
        for data in (b'', b'[' * 1000 + b'\n', b' ' * (96 * 1024) + b'{}\n', b'{"question":"?"}\nPRIVATE'):
            self.invoke(data, '--action', 'ink', success=False)
        self.invoke(b'{"question":"?"}\nPRIVATE', '--action', 'ink', '--text', success=False)
        self.assertFalse(self.preview.exists())
        self.assertFalse(self.personal.exists())

    def test_invalid_target_or_unexpected_selection_stages_nothing(self):
        for header in (b'', b'[]', b'["id"]', b'["id",42]', b'["id","PRIVATE\\nextra"]',
                       b'["id","rev","extra"]', b' ' * 512 + b'["id","rev"]'):
            with self.subTest(header=header):
                result = self.invoke(header + b'\nPRIVATE', '--text', '--shared', '--action', 'diagram', success=False)
                self.assertIn('shared note', result['error'])
        for action in ('ask', 'wireframe', 'create'):
            self.invoke(b'PRIVATE', '--shared', '--action', action, success=False)
        self.invoke(b'PRIVATE', '--action', 'create', success=False)
        self.assertFalse(self.preview.exists())

    @unittest.skipUnless(Image, 'Pillow is not installed')
    def test_shared_diagram_keeps_the_header_out_of_the_picture(self):
        png = io.BytesIO()
        Image.new('RGB', (48, 32), 'white').save(png, 'PNG')
        data = b'["canvas-id","revision-2"]\n' + png.getvalue()
        prompt, att, path = self.draft(data, '--action', 'diagram', '--shared')
        self.assertIn('notes_create_diagram', prompt)
        self.assertIn('revision-2', prompt)
        self.assertEqual((att['kind'], att['width'], att['height']), ('image', 48, 32))
        self.assertNotIn(b'canvas-id', path.read_bytes())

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
        result = self.invoke(b'', '--action', 'create', success=False)
        self.assertIn('Unlock', result['error'])
        self.assertFalse(self.preview.exists())

    def test_failed_handoff_removes_only_its_own_copy(self):
        self.preview.mkdir()
        earlier = self.preview / 'earlier'
        earlier.mkdir()
        self.invoke(b'PRIVATE', '--text', '--wireframe', success=False)
        self.assertEqual(list(self.preview.iterdir()), [earlier])


if __name__ == '__main__':
    unittest.main()
