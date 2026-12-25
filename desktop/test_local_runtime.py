# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise the real worker boundary without a model download or GPU."""
import os
from pathlib import Path
import shutil
import tempfile
import threading
import time
import unittest
from unittest.mock import patch

import testenv
testenv.isolate()
import local_runtime as runtime

# Same socket and protocol as the bundled binary. The assertions run *inside*
# the sandbox, before it can report ready.
SERVER = r'''#!/runtime/python -I
import json, os, socketserver, sys, time
from http.server import BaseHTTPRequestHandler
from pathlib import Path

assert os.environ['HOME'] == '/tmp'
assert 'DBUS_SESSION_BUS_ADDRESS' not in os.environ
assert 'private words' not in repr(sys.argv)
assert not Path('/home').exists()
assert Path('/model.gguf').read_bytes() == b'fixture'
assert len(Path('/proc/net/route').read_text().splitlines()) == 1
try:
    open('/model.gguf', 'ab')
except OSError:
    pass
else:
    sys.exit(1)

class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        self.send_response(200)
        self.end_headers()

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        if body['messages'][0]['content'] == 'oversize':
            self.send_response(400)
            self.end_headers()
            self.wfile.write(b'{"error":{"type":"exceed_context_size_error"}}')
            return
        if body['messages'][0]['content'] == 'block':
            time.sleep(30)
        self.send_response(200)
        self.end_headers()
        self.wfile.write(b'data: {"choices":[{"delta":{"content":"1 2 3"}}]}\n\ndata: [DONE]\n\n')

socketserver.UnixStreamServer('/ipc/ai.sock', Handler).serve_forever()
'''


@unittest.skipUnless(os.access('/usr/bin/bwrap', os.X_OK), 'Requires Bubblewrap')
class Worker(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.dict(os.environ, HOME=str(self.root), XDG_CACHE_HOME=str(self.root),
                                     DBUS_SESSION_BUS_ADDRESS='forbidden'))
        self.path = self.root/'fixture.gguf'
        self.path.write_bytes(b'fixture')
        binary = self.root/'runtime'
        binary.mkdir()
        shutil.copy('/usr/bin/python3', binary/'python')
        (binary/'llama-server').write_text(SERVER)
        (binary/'llama-server').chmod(0o755)
        self.enterContext(patch.object(runtime, '_RUNTIME', binary))
        self.enterContext(patch.object(runtime, '_devices', return_value=[None]))
        self.enterContext(patch.object(runtime, '_idle', 60))
        self.enterContext(patch.object(runtime, '_free_ram', return_value=4096))
        self.addCleanup(runtime.unload)

    def ask(self, content='private words', cancelled=lambda: False):
        return runtime.generate(self.path, [dict(role='user', content=content)], lambda _: None, cancelled)

    def test_sandbox_warm_reuse_and_stale_unload(self):
        self.assertFalse(runtime.status()['loaded'])
        self.assertEqual(self.ask(), '1 2 3')
        first = runtime.status()['instance']
        self.assertEqual(self.ask(), '1 2 3')
        self.assertEqual(runtime.status()['instance'], first)
        self.assertTrue(runtime.unload(expected=first))
        self.ask()
        self.assertFalse(runtime.unload(expected=first))
        self.assertEqual(runtime.status()['loaded'], self.path.name)
        self.assertTrue(runtime.unload())

    def test_pressure_saver_and_cancellation(self):
        self.ask()
        worker = runtime._worker
        runtime.set_power(on_ac=False, saver=False)
        self.assertLessEqual(runtime.status()['remaining'], 60)
        with patch.object(runtime, '_free_ram', return_value=0):
            self.assertTrue(worker.dead.wait(2))
        self.ask()
        runtime.set_power(on_ac=True, saver=True)
        self.assertTrue(runtime._worker.dead.wait(2))
        stop = threading.Event()
        timer = threading.Timer(.5, stop.set)
        timer.start()
        self.addCleanup(timer.cancel)
        start = time.monotonic()
        with self.assertRaises(RuntimeError):
            self.ask('block', stop.is_set)
        self.assertLess(time.monotonic()-start, 3)
        self.assertFalse(runtime.status()['loaded'])

    def test_calibration_has_no_resident_worker(self):
        updates = []
        runtime.optimize(self.path, updates.append, lambda: False)
        self.assertEqual(updates, [0, 1])
        self.assertEqual(runtime._profile(self.path, [None]).read_text(), 'CPU')
        self.assertFalse(runtime.status()['loaded'])

    def test_context_recovery_drops_only_old_pairs(self):
        history = [dict(role='user', content='oversize'), dict(role='assistant', content='previous')]
        text = []
        current = [dict(role='user', content='current')]
        runtime.generate(self.path, history + current, text.append, lambda: False)
        self.assertEqual(text, ['1 2 3'])
        with self.assertRaises(runtime.ContextTooLong):
            self.ask('oversize')

    def test_stop_during_stream_does_not_keep_generating(self):
        stop = threading.Event()
        text = runtime.generate(self.path, [dict(role='user', content='hello')],
                                lambda _: stop.set(), stop.is_set)
        self.assertEqual(text, '')
        self.assertFalse(runtime.status()['loaded'])

    def test_memory_preflight(self):
        with patch.object(runtime, '_free_ram', return_value=100):
            with self.assertRaisesRegex(RuntimeError, 'memory'):
                self.ask()
        self.assertFalse(runtime.status()['loaded'])


if __name__ == '__main__':
    unittest.main()
