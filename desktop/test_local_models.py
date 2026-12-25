# SPDX-License-Identifier: GPL-2.0-or-later
"""Use an in-memory GGUF stand-in and a private HTTP service, never installed models."""
from hashlib import sha256
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import io
import json
import os
from types import SimpleNamespace
import tempfile
import threading
import unittest
from unittest.mock import Mock, patch

import testenv
testenv.isolate()
import local_models as models
import local_runtime


BODY = b'GGUF' + b'abc' * 200
KEY = 'test-llm'
MESSAGES = [dict(role='user', content='Tell me something.')]


class Response(io.BytesIO):
    def __init__(self, data=BODY, offset=0):
        super().__init__(data[offset:])
        self.status = 206 if offset else 200
        self.headers = {'Content-Range': f'bytes {offset}-{len(data)-1}/{len(data)}'}


class CatalogTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.enterContext(patch.dict(os.environ, HOME=tmp.name, LUMEN_PERSONAL='1', XDG_DATA_HOME=tmp.name))
        spec = models.Model('Tiny', 'company/weights/resolve/revision/tiny.gguf', len(BODY), sha256(BODY).hexdigest())
        self.enterContext(patch.dict(models.CATALOG, {KEY: spec}, clear=True))
        self.enterContext(patch.object(local_runtime, 'status', return_value=dict(
            available=True, loaded='', busy=False, device='')))
        self.fetch = self.enterContext(patch.object(models.urllib.request, 'urlopen', side_effect=lambda *_a, **_kw: Response()))
        self.path = models._file(KEY)
        self.part = self.path.with_suffix('.part')
        models._status = ''
        models._verified.clear()

    def run_job(self, command='install', key=KEY):
        finished = threading.Event()

        def changed():
            if not models._active and not models._connecting:
                finished.set()

        models.action(command, key, changed)
        self.assertTrue(finished.wait(3))
        return models.snapshot()

    def test_persistent_performance_and_bad_input(self):
        self.assertEqual(models.snapshot()['performance'], 'automatic')
        path = self.path.parent/'performance'
        for mode in models.policy.MODES:
            models.action('performance', mode)
            self.assertEqual(path.read_text(), mode)
            self.assertEqual(models.snapshot()['performance'], mode)
            self.assertEqual(path.stat().st_mode & 0o777, 0o600)
        models.action('performance', 'untrusted')
        self.assertEqual(models.snapshot()['performance'], 'gpu-free')
        with patch.dict(os.environ):
            del os.environ['LUMEN_PERSONAL']
            models.action('performance', 'performance')
            self.assertEqual(models.snapshot()['performance'], 'automatic')
        self.assertEqual(models.snapshot()['performance'], 'gpu-free')
        path.write_text('untrusted')
        self.assertEqual(models.snapshot()['performance'], 'automatic')
        self.fetch.assert_not_called()

    def test_install_generate_unload_remove(self):
        state = self.run_job()
        self.assertTrue(state['models'][0]['installed'], state)
        self.assertEqual(self.path.read_bytes(), BODY)
        self.assertEqual(self.path.stat().st_mode & 0o777, 0o600)
        self.assertEqual(models.providers()[0]['defaultModel'], KEY)
        with patch.object(local_runtime, 'generate', return_value='answer') as generate:
            self.assertEqual(models.generate('local', KEY, MESSAGES, print, lambda: False), 'answer')
            self.assertEqual(generate.call_args.args[:2], (self.path, MESSAGES))
        with patch.object(local_runtime, 'unload', return_value=True) as unload:
            models.action('unload', 'sample')
            unload.assert_called_once_with(expected='sample')
        models.action('remove', KEY)
        self.assertFalse(self.path.exists())
        self.assertEqual(models.providers(), [])

    def test_ryzen_files_are_explicit_resumable_and_never_an_assistant_identity(self):
        bundle = ('Tiny', 'rev', tuple((name, len(BODY), sha256(BODY).hexdigest())
                                       for name in ('config.json', 'model.q4nx')))
        self.enterContext(patch.dict(models.ryzen.BUNDLES, {KEY: bundle}))
        supported = self.enterContext(patch.object(local_runtime, 'supports_ryzen', return_value=True))
        item = 'ryzen-' + KEY
        self.assertEqual(len(models.snapshot()['models']), 1)
        state = self.run_job()
        self.assertEqual(self.fetch.call_count, 1)
        self.assertEqual(state['models'][-1]['id'], item)
        self.fetch.side_effect = [Response(), Response(BODY[:10])]
        self.assertTrue(self.run_job('install', item)['models'][-1]['partial'])
        self.fetch.side_effect = [Response(offset=10)]
        self.assertTrue(self.run_job('install', item)['models'][-1]['installed'])
        self.assertEqual(self.fetch.call_args.args[0].get_header('Range'), 'bytes=10-')
        self.assertEqual(self.fetch.call_count, 4)
        self.assertEqual([row['id'] for row in models.providers()[0]['models']], [KEY])
        models.action('default', item)
        self.assertEqual(models.snapshot()['defaultModel'], KEY)
        supported.return_value = False
        self.assertTrue(models.snapshot()['models'][-1]['unavailable'])
        models.action('remove', item)
        self.assertTrue(self.path.is_file())
        self.assertEqual(len(models.snapshot()['models']), 1)
        models.action('install', item)
        self.assertFalse(models._active)
        self.assertEqual(self.fetch.call_count, 4)

    def test_default_only_selects_installed_weights(self):
        self.run_job()
        with patch.dict(models.CATALOG, {'second': models.CATALOG[KEY]}):
            models.action('default', 'second')
            self.assertEqual(models.snapshot()['defaultModel'], KEY)
            models._file('second').write_bytes(BODY)
            models._file('second').chmod(0o600)
            models.action('default', 'second')
            self.assertEqual(models.providers()[0]['defaultModel'], 'second')
            models.action('remove', 'second')
            self.assertEqual(models.snapshot()['defaultModel'], KEY)

    def test_verification_failure_never_publishes_or_generates(self):
        self.fetch.side_effect = lambda *_a, **_kw: Response(bytes(len(BODY)))
        self.assertIn('Verification failed', self.run_job()['status'])
        self.assertFalse(self.path.exists())
        self.assertFalse(self.part.exists())
        self.path.write_bytes(BODY)
        self.path.chmod(0o600)
        with patch.object(local_runtime, 'generate') as generate:
            models.generate('local', KEY, MESSAGES, print, lambda: False)
            self.path.write_bytes(bytes(len(BODY)))
            with self.assertRaisesRegex(ValueError, 'Verification failed'):
                models.generate('local', KEY, MESSAGES, print, lambda: False)
            generate.assert_called_once()

    def test_resume_range_and_server_ignoring_range(self):
        models._ensure_root()
        for offset in (10, 0):
            self.part.write_bytes(BODY[:10])
            self.part.chmod(0o600)
            self.fetch.side_effect = lambda *_a, **_kw: Response(offset=offset)
            self.assertTrue(self.run_job()['models'][0]['installed'])
            self.assertEqual(self.fetch.call_args.args[0].get_header('Range'), 'bytes=10-')
            self.assertEqual(self.path.read_bytes(), BODY)
            models.action('remove', KEY)

    def test_interrupted_download_retains_only_partial(self):
        self.fetch.side_effect = lambda *_a, **_kw: Response(BODY[:12])
        self.assertIn('interrupted', self.run_job()['status'])
        self.assertEqual(self.part.read_bytes(), BODY[:12])
        self.assertFalse(self.path.exists())
        self.fetch.side_effect = lambda *_a, **_kw: Response(offset=13)
        self.assertIn('range', self.run_job()['status'])
        models.action('remove', KEY)
        self.assertFalse(self.part.exists())

    def test_preview_and_untrusted_ids_have_no_side_effects(self):
        models.action('install', '../path')
        with patch.dict(os.environ):
            del os.environ['LUMEN_PERSONAL']
            models.action('install', KEY)
            models.action('connect', 'ollama')
            self.assertFalse(models.snapshot()['allowed'])
            self.assertEqual(models.providers(), [])
            with self.assertRaises(ValueError):
                models.generate('local', KEY, MESSAGES, print, lambda: False)
        self.fetch.assert_not_called()
        self.assertFalse(self.path.parent.exists())

    def test_no_space_or_runtime(self):
        with patch.object(models.shutil, 'disk_usage', return_value=SimpleNamespace(free=1)):
            self.assertIn('storage', self.run_job()['status'])
        local_runtime.status.return_value['available'] = False
        self.assertIn('runtime', self.run_job()['status'])
        self.fetch.assert_not_called()

    def test_symlink_is_not_followed(self):
        models._ensure_root()
        target = self.path.parent / 'unrelated'
        target.write_bytes(b'private')
        self.part.symlink_to(target)
        self.assertFalse(self.run_job()['models'][0]['installed'])
        self.assertEqual(target.read_bytes(), b'private')
        self.fetch.assert_not_called()

    def test_stop_from_activity_and_resume(self):
        started, release, finished = threading.Event(), threading.Event(), threading.Event()

        def download(*_args, **_kw):
            started.set()
            release.wait(2)
            return Response()

        self.fetch.side_effect = download
        desktop = Mock()
        models.action('install', KEY, lambda: finished.set() if not models._active else None)
        self.assertTrue(started.wait(1))
        models.update_activity(desktop)
        control = desktop.activities.set_local.call_args.kwargs['command']
        self.assertTrue(control('stop', None))
        release.set()
        self.assertTrue(finished.wait(2))
        self.assertFalse(self.path.exists())
        self.assertTrue(self.run_job()['models'][0]['installed'])

    def test_optimize_has_same_cancellation_scope(self):
        self.run_job()
        with patch.object(local_runtime, 'optimize', return_value='Optimized for CPU.') as optimize:
            self.assertEqual(self.run_job('optimize')['status'], 'Optimized for CPU.')
            self.assertEqual(optimize.call_args.args[0], self.path)
        self.assertTrue(self.path.exists())

    def test_service_is_opt_in_streams_and_can_be_disconnected(self):
        requests = []

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *args):
                pass

            def do_GET(self):
                requests.append(self.path)
                self.send_response(200)
                self.end_headers()
                self.wfile.write(b'{"data":[{"id":"tiny:4b"},{"id":"bad\\nname"}]}')

            def do_POST(self):
                requests.append((self.path, json.loads(self.rfile.read(int(self.headers['Content-Length'])))))
                self.send_response(200)
                self.end_headers()
                self.wfile.write(b'data: {"choices":[{"delta":{"content":"yes"}}]}\n\ndata: [DONE]\n\n')

        server = ThreadingHTTPServer(('127.0.0.1', 0), Handler)
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        with patch.dict(models.SERVICES, {'ollama': ('Ollama', server.server_port)}):
            self.assertEqual(models.providers(), [])
            self.assertFalse(models.snapshot()['services'][0]['connected'])
            self.assertEqual(requests, [])
            self.run_job('connect', 'ollama')
            self.assertEqual(models.providers()[0]['models'], [dict(id='tiny:4b', label='tiny:4b', efforts=[])])
            received = []
            result = models.generate('ollama', 'tiny:4b', MESSAGES, received.append, lambda: False)
            self.assertEqual(result, 'yes')
            self.assertEqual(received, ['yes'])
            self.assertEqual(requests[0], '/v1/models')
            self.assertEqual(requests[1][0], '/v1/chat/completions')
            self.assertEqual(requests[1][1]['messages'], MESSAGES)
            models.action('disconnect', 'ollama')
            with self.assertRaises(ValueError):
                models.generate('ollama', 'tiny:4b', MESSAGES, received.append, lambda: False)
            self.assertEqual(len(requests), 2)

    def test_stopping_an_external_request_interrupts_a_silent_service(self):
        waiting, cancel, release = threading.Event(), threading.Event(), threading.Event()

        class SilentHandler(BaseHTTPRequestHandler):
            def do_POST(self):
                self.rfile.read(int(self.headers['Content-Length']))
                waiting.set()
                release.wait(4)

        server = ThreadingHTTPServer(('127.0.0.1', 0), SilentHandler)
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        self.addCleanup(release.set)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        with patch.dict(models.SERVICES, {'ollama': ('Ollama', server.server_port)}):
            models._save_services({'ollama': ['tiny']})
            results = []

            def send():
                results.append(models.generate('ollama', 'tiny', MESSAGES, print, cancel.is_set))

            worker = threading.Thread(target=send, daemon=True)
            worker.start()
            self.assertTrue(waiting.wait(2))
            cancel.set()
            worker.join(timeout=1)
            self.assertEqual(results, [''])

    def test_model_stays_bound_until_the_cancelled_worker_exits(self):
        self.run_job()
        started, cancel, release = threading.Event(), threading.Event(), threading.Event()
        results = []

        def respond(path, messages, on_text, cancelled, **kwargs):
            started.set()
            release.wait(3)
            return 'stopped' if cancelled() and path.exists() else 'unexpected'

        def send():
            results.append(models.generate('local', KEY, MESSAGES, print, cancel.is_set))

        with patch.object(local_runtime, 'generate', side_effect=respond):
            worker = threading.Thread(target=send, daemon=True)
            worker.start()
            self.assertTrue(started.wait(2))
            cancel.set()
            try:
                models.action('remove', KEY)
                self.assertTrue(self.path.exists())
                self.assertIn('Stop', models.snapshot()['status'])
                with self.assertRaisesRegex(ValueError, 'busy'):
                    models.monitor('sample')
            finally:
                release.set()
                worker.join(timeout=2)
            self.assertEqual(results, ['stopped'])
        models.action('remove', KEY)
        self.assertFalse(self.path.exists())

    def test_monitor_only_releases_the_sampled_worker(self):
        from console_server import ConsoleServer
        server = SimpleNamespace(desktop=Mock())
        local_runtime.status.return_value.update(
            loaded=KEY + '.gguf', device='CPU', instance='one', remaining=42, prompt='private')
        state = ConsoleServer.handle(server, ['_model_status'])
        self.assertEqual(state, dict(name='Tiny', device='CPU', instance='one', remaining=42, busy=False))
        local_runtime.status.return_value.update(requests=2, last_used=1, ram_mib=30, tokens_per_second=12)
        state = ConsoleServer.handle(server, ['_model_status'])
        self.assertEqual(state['requests'], 2)
        self.assertEqual(state['tokens_per_second'], 12)
        self.assertNotIn('prompt', state)
        self.assertNotIn('vram_mib', state)
        with patch.object(local_runtime, 'unload', side_effect=lambda expected: expected == 'one') as unload:
            with self.assertRaisesRegex(ValueError, 'changed'):
                ConsoleServer.handle(server, ['_model_unload', 'old-worker'])
            self.assertTrue(ConsoleServer.handle(server, ['_model_unload', 'one'])['unloaded'])
            self.assertEqual(unload.call_count, 2)
            with patch.dict(os.environ):
                del os.environ['LUMEN_PERSONAL']
                self.assertEqual(ConsoleServer.handle(server, ['_model_status']), {})
                self.assertEqual(ConsoleServer.handle(server, ['_model_unload', 'one']), {})
                self.assertEqual(unload.call_count, 2)

    def test_stream_uses_reported_tokens_only(self):
        stream = (b'data: {"choices":[{"delta":{"content":"several words "}}]}\n'
                  b'data: {"choices":[{"delta":{"content":"together"}}],"timings":{"predicted_per_second":21.5}}\n'
                  b'data: {"choices":[],"usage":{"completion_tokens":4}}\n'
                  b'data: [DONE]\n')
        stats = {}
        result = local_runtime.read_stream(io.BytesIO(stream), lambda _: None, lambda: False, stats=stats)
        self.assertEqual(result, 'several words together')
        self.assertEqual(stats, dict(tokens_per_second=21.5, tokens=4))
        invalid = stream.replace(b'21.5', b'NaN').replace(b'tokens":4', b'tokens":-1')
        stats = {}
        local_runtime.read_stream(io.BytesIO(invalid), lambda _: None, lambda: False, stats=stats)
        self.assertFalse(stats)

    def test_stream_requires_bounded_complete_answer(self):
        for body in (b'data: {"error":"private"}\n', b'x' * 65537, b'data: [DONE]\n',
                     b'data: {"choices":[{"delta":{"content":"test"},"finish_reason":"length"}]}\n'):
            with self.assertRaises(RuntimeError) as err:
                local_runtime.read_stream(io.BytesIO(body), lambda _: None, lambda: False)
            self.assertNotIn('private', str(err.exception))
        self.assertEqual(local_runtime.read_stream(io.BytesIO(), print, lambda: True), '')


class Recommendations(unittest.TestCase):
    def test_before_download(self):
        with tempfile.TemporaryDirectory() as home, patch.dict(os.environ, HOME=home, LUMEN_PERSONAL='1',
                                                                XDG_DATA_HOME=home):
            for memory, cores, best in [(4, 2, 'qwen3-0.6b'), (8, 4, 'qwen3-1.7b'), (16, 8, 'qwen3-4b')]:
                with patch.object(models, '_capacity', return_value=(memory << 30, cores)):
                    rows = models.snapshot()['models']
                    self.assertEqual([m['id'] for m in rows if m['fit'] == 'Recommended'], [best])
                    self.assertTrue(all('GB' in m['guidance'] and m['size'] and not m['benchmarks'] for m in rows))
                    if memory == 4:
                        self.assertTrue(all(m['fit'] == 'Demanding' for m in rows if m['id'].endswith('-4b')))
            with patch.object(models, '_capacity', return_value=(2 << 30, 2)):
                self.assertTrue(all(m['fit'] == 'Demanding' for m in models.snapshot()['models']))


if __name__ == '__main__':
    unittest.main()
