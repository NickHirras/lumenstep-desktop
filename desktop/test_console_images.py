# SPDX-License-Identifier: GPL-2.0-or-later
"""Offline image review, transport, broker and provider protocol checks."""
import base64
from io import BytesIO
import json
import os
from pathlib import Path
import socket
import tempfile
import unittest
from unittest.mock import Mock, patch

from PIL import Image
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import assistant_drivers as drivers
from assistant_broker import AssistantBroker
import console_attachments as attachments
import console_image
from capture_cli import LIMIT


class Images(unittest.TestCase):
    def setUp(self):
        self.home = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.dict(os.environ, HOME=str(self.home), XDG_RUNTIME_DIR=str(self.home)))
        self.path = self.home/'Sample.png'
        Image.new('RGBA', (1800, 900), (255, 0, 0, 0)).save(self.path)

    def test_review_binds_source_and_encoded_content(self):
        item = attachments.review(self.path, image=True)
        data = attachments.confirm(item)
        self.assertEqual(item['size'], len(data))
        self.assertTrue(item['preview'])
        with Image.open(BytesIO(data)) as image:
            self.assertEqual(image.size, (1568, 784))
            self.assertEqual(image.getpixel((12, 12)), (255, 255, 255))
        for field in ('pixels', 'preview', 'title'):
            with self.subTest(field=field), self.assertRaises(ValueError):
                attachments.confirm(dict(item, **{field: item[field][1:]}))
        self.path.write_bytes(self.path.read_bytes())
        with self.assertRaisesRegex(ValueError, 'changed'):
            attachments.confirm(item)

    def test_orientation_metadata_and_limits(self):
        photo = self.home/'Photo.jpg'
        exif = Image.Exif()
        exif[274], exif[270] = 6, 'Do not transmit'
        Image.new('RGB', (100, 200)).save(photo, exif=exif)
        data = attachments.confirm(attachments.review(photo, image=True))
        self.assertNotIn(b'Do not transmit', data)
        with Image.open(BytesIO(data)) as image:
            self.assertEqual(image.size, (200, 100))
            self.assertFalse(image.getexif())
        for name, size in [('tall.png', (1, 16001)), ('bad.txt', (1, 1))]:
            path = self.home/name
            Image.new('RGB', size).save(path, format='PNG')
            with self.assertRaises(ValueError):
                attachments.review(path, image=True)

    def test_packet_and_descriptor_lifetime(self):
        left, right = socket.socketpair(type=socket.SOCK_SEQPACKET)
        self.addCleanup(left.close)
        self.addCleanup(right.close)
        argv = ['_chat', 'send-image', 'tid', 'scope', 'Look']
        command = json.dumps(dict(argv=argv)).encode()
        pixels = b'\xff\xd8\xff' + bytes(LIMIT * 2) + b'\xff\xd9'
        console_image.send(left, command, pixels)
        self.assertEqual(console_image.receive(right), (argv, pixels))
        left.send(command)
        with self.assertRaises(ValueError):
            console_image.receive(right)
        with self.assertRaises(ValueError):
            console_image.send(left, command, bytes(console_image.MAX_BYTES + 1))
        fd = os.memfd_create('unsealed', os.MFD_ALLOW_SEALING)
        self.addCleanup(os.close, fd)
        os.write(fd, pixels)
        before = len(os.listdir('/proc/self/fd'))
        for data, count in [(command, 1), (command, 2), (b'???', 1), (b'{"argv":["status"]}', 1),
                            (bytes(LIMIT + 1), 1)]:
            socket.send_fds(left, [data], [fd] * count)
            with self.assertRaises(ValueError):
                console_image.receive(right)
            self.assertEqual(len(os.listdir('/proc/self/fd')), before)
        console_image.send(left, command, b'not a JPEG')
        with self.assertRaises(ValueError):
            console_image.receive(right)

    def test_broker_scope_and_ephemeral_payload(self):
        self.enterContext(patch.dict(os.environ, LUMEN_ASSISTANT_TEST='1'))
        desktop = Mock()
        desktop.mcp.config.enabled = False
        b = AssistantBroker(desktop, runtime_dir=self.home, out_dir=self.home,
                            pref_path=self.home/'settings', threads_path=self.home/'threads',
                            home_dir=self.home, personal=True)
        self.addCleanup(b.shutdown)
        submit = self.enterContext(patch.object(b._pool, 'submit'))
        chat = b.console_chat('new')
        tid = chat['id']
        self.assertTrue(chat['vision'])
        data = attachments.confirm(attachments.review(self.path, image=True))
        for revision in (None, 'stale'):
            with self.assertRaises(ValueError):
                b.send_prompt(tid, 'Look', console_revision=revision, console_image=data)
        with patch.dict(b._find_thread_locked(tid), provider='grok'):
            other = b.console_chat(tid)
            self.assertFalse(other['vision'])
            with self.assertRaises(ValueError):
                b.send_prompt(tid, 'Look', console_revision=other['revision'], console_image=data)
        submit.assert_not_called()
        b.send_prompt(tid, 'Look', console_revision=chat['revision'], console_image=data)
        req = submit.call_args.args[3]
        self.assertEqual((req.image, req.prompt), (data, 'Look'))
        self.assertTrue(b.console_chat(tid)['messages'][0]['image'])
        history = (self.home/'threads').read_bytes()
        self.assertNotIn(base64.b64encode(data), history)
        self.assertNotIn(self.path.name.encode(), history)
        self.assertIn(b'attached_image', history)

    def test_image_protocols_over_stdio(self):
        # Inspect the actual provider process inputs. Never start an installed agent.
        fake = self.home/'fake-agent'
        fake.write_text("""#!/usr/bin/python3
import json, sys
from pathlib import Path
for line in sys.stdin:
    msg = json.loads(line)
    if 'message' in msg:
        Path('blocks').write_text(json.dumps(msg['message']['content']))
        break
    method = msg['method']
    if 'id' not in msg:
        continue
    result = {}
    if method == 'initialize' and not Path('unsupported').exists():
        result = {'agentCapabilities': {'promptCapabilities': {'image': True}}}
    elif method == 'thread/start':
        result = {'thread': {'id': 'code'}}
    elif method == 'session/new':
        result = {'sessionId': 'acp'}
    elif method in ('turn/start', 'session/prompt'):
        params = msg['params']
        Path('blocks').write_text(json.dumps(params.get('input') or params.get('prompt')))
    print(json.dumps(dict(jsonrpc='2.0', id=msg['id'], result=result)), flush=True)
    if method == 'turn/start':
        print(json.dumps(dict(jsonrpc='2.0', method='turn/completed', params={})), flush=True)
""")
        fake.chmod(0o700)
        pixels = attachments.confirm(attachments.review(self.path, image=True))
        req = drivers.TurnRequest(prompt='Describe', cwd=str(self.home), image=pixels)
        output = self.home/'blocks'
        encoded = base64.b64encode(pixels).decode()
        cases = [(drivers.run_claude_turn, [self.home],
                  dict(source=dict(type='base64', media_type='image/jpeg', data=encoded))),
                 (drivers.run_codex_turn, [], dict(url='data:image/jpeg;base64,' + encoded)),
                 (drivers.run_acp_turn, [], dict(mimeType='image/jpeg', data=encoded))]
        for run, extra, expected in cases:
            with self.subTest(driver=run.__name__):
                run(str(fake), req, drivers.TurnCallbacks(), drivers.BaseTurnHandle(), *extra)
                self.assertEqual(json.loads(output.read_text()),
                                 [dict(type='image', **expected), dict(type='text', text=req.prompt)])
                output.unlink()
        (self.home/'unsupported').touch()
        with self.assertRaisesRegex(RuntimeError, 'does not accept pictures'):
            drivers.run_acp_turn(str(fake), req, drivers.TurnCallbacks(), drivers.BaseTurnHandle())
        self.assertFalse(output.exists())
