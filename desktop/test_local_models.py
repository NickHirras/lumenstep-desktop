# SPDX-License-Identifier: GPL-2.0-or-later
"""Use an in-memory GGUF stand-in and a private HTTP service, never installed models."""
from hashlib import sha256
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import io
import json
import os
from pathlib import Path
from types import SimpleNamespace
import tempfile
import threading
import unittest
from unittest.mock import Mock, patch

import testenv
testenv.isolate()
import local_backends as backends
import local_models as models
import local_runtime


BODY = b'GGUF' + b'abc' * 200
KEY = 'test-llm'
VISION = 'smolvlm-500m'
PROJECTOR = b'GGUF' + b'projector' * 100
MESSAGES = [dict(role='user', content='Tell me something.')]
IMAGE_MESSAGES = [dict(role='user', content=[
    dict(type='text', text='Describe this.'),
    dict(type='image_url', image_url=dict(url='data:image/png;base64,AA==')),
])]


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
            self.assertEqual(generate.call_args.kwargs, dict(grammar=None))
        with patch.object(local_runtime, 'unload', return_value=True) as unload:
            models.action('unload', 'sample')
            unload.assert_called_once_with(expected='sample')
        models.action('remove', KEY)
        self.assertFalse(self.path.exists())
        self.assertEqual(models.providers(), [])

    def add_vision(self):
        spec = models.Model('SmolVLM · 500M (vision)', 'test/weights', len(BODY), sha256(BODY).hexdigest(),
                            projector=models.Artifact('SmolVLM image projector', 'test/projector',
                                                      len(PROJECTOR), sha256(PROJECTOR).hexdigest()))
        self.enterContext(patch.dict(models.CATALOG, {VISION: spec}))
        return models._file(VISION), models._projector(VISION)

    def test_vision_download_stops_and_resumes_as_one_job(self):
        weights, projector = self.add_vision()
        part = projector.with_suffix('.part')
        with patch.object(models.shutil, 'disk_usage', return_value=SimpleNamespace(free=(64 << 20) + len(BODY))):
            self.assertIn('storage', self.run_job('install', VISION)['status'])
        self.fetch.assert_not_called()

        self.fetch.side_effect = [Response(), Response(PROJECTOR[:12])]
        finished = threading.Event()

        def changed():
            if not models._active:
                finished.set()
            elif part.exists() and models._progress > len(BODY) / (len(BODY) + len(PROJECTOR)):
                models.action('cancel', VISION)

        models.action('install', VISION, changed)
        self.assertTrue(finished.wait(3))
        state = models.snapshot()
        self.assertIn('Download stopped', state['status'])
        row = next(row for row in state['models'] if row['id'] == VISION)
        self.assertTrue(row['partial'])
        self.assertFalse(row['installed'])
        self.assertTrue(weights.exists())
        self.assertFalse(projector.exists())
        self.assertEqual(part.read_bytes(), PROJECTOR[:12])
        self.assertEqual(models.providers(), [])
        self.assertEqual(state['defaultModel'], '')
        with self.assertRaisesRegex(ValueError, 'not on this computer'):
            models.generate('local', VISION, IMAGE_MESSAGES, print, lambda: False)
        self.fetch.side_effect = [Response(PROJECTOR, offset=12)]
        state = self.run_job('install', VISION)
        self.assertIn('is ready', state['status'])
        self.assertEqual(state['progress'], 1)
        self.assertEqual(self.fetch.call_count, 3)
        request = self.fetch.call_args.args[0]
        self.assertEqual(request.full_url, 'https://huggingface.co/test/projector')
        self.assertEqual(request.get_header('Range'), 'bytes=12-')
        self.assertEqual(projector.read_bytes(), PROJECTOR)
        self.assertEqual(projector.stat().st_mode & 0o777, 0o600)
        self.assertEqual(models.providers()[0]['vision_models'], [VISION])
        self.assertEqual(models.providers()[0]['summarySubtitle'], 'Offline · Text and images')
        weights.with_suffix('.part').touch()
        models.action('remove', VISION)
        self.assertFalse(any(p.exists() for p in (weights, projector, weights.with_suffix('.part'), part)))
        self.assertEqual(models.providers(), [])

    def test_vision_rejects_unverified_projector_and_passes_verified_paths(self):
        weights, projector = self.add_vision()
        self.fetch.side_effect = [Response(), Response(bytes(len(PROJECTOR)))]
        self.assertIn('arrived damaged', self.run_job('install', VISION)['status'])
        self.assertFalse(projector.exists())
        self.assertFalse(projector.with_suffix('.part').exists())
        self.fetch.side_effect = [Response(PROJECTOR)]
        with patch.object(local_runtime, 'benchmarks', return_value=[]) as benchmarks, \
                patch.object(local_runtime, 'generate', return_value='answer') as generate, \
                patch.object(local_runtime, 'optimize', return_value='Optimized for CPU.') as optimize:
            self.run_job('install', VISION)
            benchmarks.assert_called_once_with(weights, projector=projector)
            self.assertEqual(models.generate('local', VISION, IMAGE_MESSAGES, print, lambda: False), 'answer')
            self.assertEqual(generate.call_args.args[:2], (weights, IMAGE_MESSAGES))
            self.assertEqual(generate.call_args.kwargs, dict(grammar=None, projector=projector))
            self.assertEqual(self.run_job('optimize', VISION)['status'], 'Optimized for CPU.')
            self.assertEqual(optimize.call_args.args[0], weights)
            self.assertEqual(optimize.call_args.kwargs, dict(projector=projector))
            for path in (weights, projector):
                with self.subTest(path=path.name):
                    good = path.read_bytes()
                    path.write_bytes(bytes(len(good)))
                    with self.assertRaisesRegex(ValueError, 'file is damaged'):
                        models.generate('local', VISION, IMAGE_MESSAGES, print, lambda: False)
                    self.assertIn('file is damaged', self.run_job('optimize', VISION)['status'])
                    path.write_bytes(good)
            generate.assert_called_once()
            optimize.assert_called_once()

    def test_multimodal_lists_never_reach_text_only_or_external_services(self):
        self.run_job()
        models._save_services({'ollama': [VISION]})
        with patch.object(local_runtime, 'generate') as generate, patch.object(models, '_external') as external:
            for provider, key in [('local', KEY), ('ollama', VISION)]:
                with self.assertRaisesRegex(ValueError, 'model that supports images'):
                    models.generate(provider, key, IMAGE_MESSAGES, print, lambda: False)
            generate.assert_not_called()
            external.assert_not_called()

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
        self.assertIn('arrived damaged', self.run_job()['status'])
        self.assertFalse(self.path.exists())
        self.assertFalse(self.part.exists())
        self.path.write_bytes(BODY)
        self.path.chmod(0o600)
        with patch.object(local_runtime, 'generate') as generate:
            models.generate('local', KEY, MESSAGES, print, lambda: False)
            self.path.write_bytes(bytes(len(BODY)))
            with self.assertRaisesRegex(ValueError, 'file is damaged'):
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
        self.assertIn('could not continue', self.run_job()['status'])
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
        self.assertIn('On This Device to install', self.run_job()['status'])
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

    def test_a_large_download_is_tested_and_kept_whatever_happens(self):
        with patch.object(models, '_TEST_ABOVE', 0), patch.object(local_runtime, 'optimize') as optimize:
            for outcome, words in ((['Quickest short exchange: CPU.'], 'Quickest short exchange: CPU.'),
                                   (RuntimeError('no'), 'Choose Optimize to try again.'),
                                   (models._Paused(), 'The speed test was stopped.')):
                optimize.side_effect = outcome
                state = self.run_job()
                self.assertIn(words, state['status'])
                self.assertTrue(state['models'][0]['installed'])
                models.action('remove', KEY)
            self.assertEqual(optimize.call_count, 3)
        with patch.object(local_runtime, 'optimize') as optimize:
            self.run_job()
            optimize.assert_not_called()

    def test_optimize_has_same_cancellation_scope(self):
        with patch.object(local_runtime, 'benchmarks', return_value=[]) as benchmarks:
            self.run_job()
            benchmarks.assert_called_once_with(self.path)
        with patch.object(local_runtime, 'optimize', return_value='Optimized for CPU.') as optimize:
            self.assertEqual(self.run_job('optimize')['status'], 'Optimized for CPU.')
            self.assertEqual(optimize.call_args.args[0], self.path)
            self.assertEqual(optimize.call_args.kwargs, {})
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
                self.assertIn('in use', models.snapshot()['status'])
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
    def test_vision_catalog_reports_combined_storage_and_memory(self):
        with patch.object(models, '_capacity', return_value=(8 << 30, 4)):
            row = next(row for row in models.snapshot()['models'] if row['id'] == VISION)
        self.assertEqual(row['name'], 'SmolVLM · 500M (vision)')
        self.assertEqual(row['detail'], 'ggml-org · Apache 2.0')
        self.assertEqual(row['terms'], '')
        self.assertEqual(row['size'], '0.55 GB')
        self.assertIn('Allow about 1.6 GB of memory.', row['guidance'])
        self.assertFalse(row['recommended'])
        self.assertTrue(models.supports_vision(VISION))
        self.assertFalse(models.supports_vision('gemma3-4b'))
        self.assertFalse(models.supports_vision('unknown'))
        self.assertEqual(models._projector(VISION).name, 'smolvlm-500m-mmproj.gguf')
        with self.assertRaises(ValueError):
            models._projector('gemma3-4b')

    def test_context_follows_installed_memory(self):
        with patch.object(local_runtime, '_devices', return_value=[backends.cpu(Path('/runtime'))]) as devices:
            for memory, expected in ((8, (4096, 4096, 4096)), (16, (16384, 8192, 4096)), (32, (16384, 8192, 16384))):
                # A computer reports a little less than it has.
                with patch.object(models, '_capacity', return_value=(int((memory - .9) * (1 << 30)), 10)):
                    self.assertEqual(tuple(models.context('local', key) for key in ('qwen3-4b', 'gemma4-12b', 'gemma4-26b')),
                                     expected, memory)
                    for key in ('qwen3-0.6b', 'gemma3-4b', VISION, 'unknown'):
                        self.assertEqual(models.context('local', key), 4096)
                    self.assertEqual(models.context('ollama', 'qwen3-4b'), 4096)
            with patch.object(models, '_capacity', return_value=(31 << 30, 10)):
                window = models._window('qwen3-4b')
                self.assertGreater(window.spare_mib, local_runtime.SPARE_MIB)
                # A neural processor only runs the window it was checked with.
                devices.return_value.append(backends.Device('openvino:0', 'NPU', Path('/runtime'), ()))
                self.assertEqual(models.context('local', 'qwen3-4b'), 4096)

    def test_larger_gemma_sees_pictures_and_uses_tools(self):
        for key in ('gemma4-12b', 'gemma4-26b'):
            self.assertTrue(models.supports_vision(key) and models.CATALOG[key].tools)
            self.assertFalse(models.CATALOG[key].terms)
        self.assertFalse(models.CATALOG[VISION].tools)

    def test_default_falls_back_to_the_best_download(self):
        with patch.object(models, '_capacity', return_value=(31 << 30, 10)), \
                patch.object(models, '_expect_quick_large', return_value=True), \
                patch.object(models, '_fingerprint', return_value=None):
            for installed, best in (({'qwen3-0.6b', 'qwen3-4b'}, 'qwen3-4b'), ({'gemma3-1b'}, 'gemma3-1b'),
                                    ({'qwen3-4b', 'gemma4-26b'}, 'gemma4-26b'), (set(), '')):
                with patch.object(models, '_installed', side_effect=lambda key: key in installed):
                    self.assertEqual(models._default(), best)

    def test_before_download(self):
        with tempfile.TemporaryDirectory() as home, patch.dict(os.environ, HOME=home, LUMEN_PERSONAL='1',
                                                                XDG_DATA_HOME=home):
            for memory, cores, best in [(4, 2, 'qwen3-0.6b'), (8, 4, 'qwen3-1.7b'), (16, 8, 'qwen3-4b'),
                                         (31, 6, 'qwen3-4b'), (31, 10, 'gemma4-26b')]:
                with patch.object(models, '_capacity', return_value=(memory << 30, cores)), \
                        patch.object(local_runtime, 'memory_speed', return_value=105):
                    rows = models.snapshot()['models']
                    self.assertEqual([m['id'] for m in rows if m['fit'] == 'Recommended'], [best])
                    self.assertTrue(all('GB' in m['guidance'] and m['size'] and not m['benchmarks'] for m in rows))
                    if memory == 4:
                        self.assertTrue(all(m['fit'] == 'Demanding' for m in rows if m['id'].endswith('-4b')))
            with patch.object(models, '_capacity', return_value=(2 << 30, 2)):
                self.assertTrue(all(m['fit'] == 'Demanding' for m in models.snapshot()['models']))

    def test_large_model_needs_a_sign_that_it_will_be_quick(self):
        # GB/s of memory, graphics memory, speed of the 4B in main memory, speed of the 26B itself
        for memory, card, peer, large, best in (
                (0, 0, 0, 0, 'qwen3-4b'),               # nothing is known yet
                (105, 0, 0, 0, 'gemma4-26b'),           # Apple M1 Pro
                (45, 4278190080, 0, 0, 'qwen3-4b'),     # Ryzen 6950H with a 4 GB card
                (45, 4278190080, 29.7, 0, 'gemma4-26b'),  # the same after Optimize, on its built-in graphics
                (45, 4278190080, 14.4, 0, 'qwen3-4b'),  # the same without built-in graphics
                (45, 17163091968, 0, 0, 'gemma4-26b'),  # a 16 GB card
                (45, 8 << 30, 0, 0, 'qwen3-4b'),
                (105, 17163091968, 29.7, 6, 'qwen3-4b'),  # a result outranks every sign
                (45, 0, 14.4, 13.4, 'gemma4-26b')):
            with self.subTest(memory=memory, card=card, peer=peer, large=large), \
                    patch.object(models, '_capacity', return_value=(31 << 30, 16)), \
                    patch.object(local_runtime, 'memory_speed', return_value=memory), \
                    patch.object(local_runtime, 'graphics_memory', return_value=card), \
                    patch.object(models, '_speed', side_effect=lambda key, **_: {'qwen3-4b': peer, 'gemma4-26b': large}.get(key, 0)):
                self.assertEqual(models._recommendation(), best)
                row = next(row for row in models.snapshot()['models'] if row['id'] == 'gemma4-26b')
                self.assertEqual(row['recommended'], best == 'gemma4-26b')
                if large == 6:
                    self.assertEqual(row['fit'], 'Demanding')
                    self.assertIn('Slow here, at 6 tokens a second.', row['guidance'])
                elif best != 'gemma4-26b':
                    self.assertEqual(row['fit'], 'Compatible')
                    self.assertIn('Replies may be slow on this computer.', row['guidance'])

    def test_hardware_is_measured_once_and_only_for_a_large_model(self):
        finished = threading.Event()
        with patch.dict(os.environ, LUMEN_PERSONAL='1'), patch.object(models, '_measuring', False), \
                patch.object(models, '_expect_quick_large', return_value=False), \
                patch.object(local_runtime, 'measure_hardware') as measure, \
                patch.object(models, '_capacity', return_value=(15 << 30, 16)) as capacity:
            models.measure(finished.set)
            measure.assert_not_called()
            capacity.return_value = (31 << 30, 16)
            models.measure(finished.set)
            self.assertTrue(finished.wait(3))
            models.measure(finished.set)
            measure.assert_called_once_with()

    def test_queue_drain_and_cancel_queued_download(self):
        with tempfile.TemporaryDirectory() as tmp, \
                patch.dict(os.environ, HOME=tmp, LUMEN_PERSONAL='1', XDG_DATA_HOME=tmp):
            body1 = b'GGUF' + b'1' * 120
            body2 = b'GGUF' + b'2' * 120
            m1 = models.Model('One', 'o/r/resolve/' + 'a' * 40 + '/one.gguf', len(body1), sha256(body1).hexdigest())
            m2 = models.Model('Two', 'o/r/resolve/' + 'a' * 40 + '/two.gguf', len(body2), sha256(body2).hexdigest())
            started, release, done = threading.Event(), threading.Event(), threading.Event()
            with patch.dict(models.CATALOG, {'one': m1, 'two': m2}, clear=True), \
                    patch.object(local_runtime, 'status', return_value=dict(available=True, loaded='', busy=False, device='')), \
                    patch.object(local_runtime, 'processors', return_value=['CPU']):
                models._queued.clear()
                models._active = ''

                def fake_open(req, timeout=20):
                    if req.full_url.endswith('/one.gguf'):
                        started.set()
                        release.wait(2)
                        return Response(body1)
                    return Response(body2)

                def on_change():
                    if not models._active and not models._queued and models._installed('two'):
                        done.set()

                with patch.object(models.urllib.request, 'urlopen', side_effect=fake_open):
                    models.action('install', 'one', on_change)
                    self.assertTrue(started.wait(1))
                    models.action('install', 'two', on_change)
                    row2 = next(r for r in models.snapshot()['models'] if r['id'] == 'two')
                    self.assertTrue(row2['queued'])
                    # Cancel queued item removes it cleanly, then re-queue and let drain run.
                    models.action('cancel', 'two', on_change)
                    self.assertFalse(next(r for r in models.snapshot()['models'] if r['id'] == 'two')['queued'])
                    models.action('install', 'two', on_change)
                    release.set()
                    self.assertTrue(done.wait(3))
                    self.assertTrue(models._installed('one'))
                    self.assertTrue(models._installed('two'))

    def test_install_hf_multishard_and_remove_cleans_custom(self):
        import local_hf
        part1, part2 = b'GGUF' + b'a' * 100, b'b' * 80
        sha = 'c' * 40
        fix = {
            'search': [],
            'repos': {
                'acme/Split-MoE-GGUF': {
                    'id': 'acme/Split-MoE-GGUF',
                    'sha': sha,
                    'pipeline_tag': 'text-generation',
                    'cardData': {'license': 'apache-2.0'},
                    'gguf': {'architecture': 'qwen3moe', 'context_length': 65536, 'chat_template': '{% if tools %}ok{% endif %}'},
                    'context_mib': 32,
                    'expert_count': 64,
                    'expert_used_count': 8,
                    'siblings': [
                        {'rfilename': 'Split-Q4_K_M-00001-of-00002.gguf', 'lfs': {'size': len(part1), 'sha256': sha256(part1).hexdigest()}},
                        {'rfilename': 'Split-Q4_K_M-00002-of-00002.gguf', 'lfs': {'size': len(part2), 'sha256': sha256(part2).hexdigest()}},
                    ],
                },
            },
        }
        with tempfile.TemporaryDirectory() as tmp, \
                patch.dict(os.environ, HOME=tmp, LUMEN_PERSONAL='1', XDG_DATA_HOME=tmp, LUMEN_HF_FIXTURE=json.dumps(fix)), \
                patch.object(local_runtime, 'status', return_value=dict(available=True, loaded='', busy=False, device='')), \
                patch.object(local_runtime, 'processors', return_value=['CPU']):
            models._queued.clear()
            models._active = ''
            done = threading.Event()

            def fake_open(req, timeout=20):
                return Response(part1 if '00001-of-00002' in req.full_url else part2)

            with patch.object(models.urllib.request, 'urlopen', side_effect=fake_open):
                mid = models.install_hf('acme/Split-MoE-GGUF', 'q4_k_m',
                                        lambda: done.set() if not models._active and not models._queued else None)
                self.assertTrue(done.wait(3))
            self.assertIn(mid, models.all_models())
            self.assertTrue(models._installed(mid))
            # 64 GB host unlocks 32K+ context on a 65536-token model with low KV cost.
            with patch.object(models, '_capacity', return_value=(64 << 30, 16)), \
                    patch.object(local_runtime, 'fixed_context', return_value=False):
                self.assertEqual(models.context('local', mid), 65536)
            models.action('remove', mid)
            self.assertNotIn(mid, models.all_models())
            self.assertFalse(models._shard_path(mid, 1).exists())
            self.assertFalse(models._shard_path(mid, 2).exists())

    def test_import_gguf_valid_and_rejections(self):
        import test_local_gguf
        with tempfile.TemporaryDirectory() as tmp, \
                patch.dict(os.environ, HOME=tmp, LUMEN_PERSONAL='1', XDG_DATA_HOME=tmp), \
                patch.object(local_runtime, 'status', return_value=dict(available=True, loaded='', busy=False, device='')), \
                patch.object(local_runtime, 'processors', return_value=['CPU']):
            models._queued.clear()
            models._active = ''
            src_dir = Path(tmp) / 'downloads'
            src_dir.mkdir()
            valid = src_dir / 'my-qwen.gguf'
            valid.write_bytes(test_local_gguf._build_gguf([
                ('general.architecture', *test_local_gguf._string('qwen3')),
                ('general.name', *test_local_gguf._string('My Local Qwen')),
                ('qwen3.block_count', *test_local_gguf._uint32(12)),
                ('qwen3.context_length', *test_local_gguf._uint32(32768)),
                ('qwen3.embedding_length', *test_local_gguf._uint32(1024)),
                ('qwen3.attention.head_count', *test_local_gguf._uint32(8)),
                ('qwen3.attention.head_count_kv', *test_local_gguf._uint32(4)),
                ('tokenizer.chat_template', *test_local_gguf._string('{% if tools %}ok{% endif %}')),
            ]))
            proj = src_dir / 'mmproj-only.gguf'
            proj.write_bytes(test_local_gguf._build_gguf([('general.architecture', *test_local_gguf._string('clip'))]))
            notpl = src_dir / 'no-template.gguf'
            notpl.write_bytes(test_local_gguf._build_gguf([('general.architecture', *test_local_gguf._string('qwen3'))]))
            badarch = src_dir / 'alien.gguf'
            badarch.write_bytes(test_local_gguf._build_gguf([
                ('general.architecture', *test_local_gguf._string('alien_99')),
                ('tokenizer.chat_template', *test_local_gguf._string('ok')),
            ]))
            link = src_dir / 'link.gguf'
            link.symlink_to(valid)

            with self.assertRaisesRegex(ValueError, 'symbolic links'):
                models.import_gguf(link)
            with self.assertRaisesRegex(ValueError, 'image projector'):
                models.import_gguf(proj)
            with self.assertRaisesRegex(ValueError, 'not supported'):
                models.import_gguf(badarch)
            with self.assertRaisesRegex(ValueError, 'no chat template'):
                models.import_gguf(notpl)

            # Remove extra mmproj so valid imports as text-only cleanly.
            proj.unlink()
            done = threading.Event()
            mid = models.import_gguf(valid, lambda: done.set() if not models._active else None)
            self.assertTrue(done.wait(3))
            self.assertTrue(models._installed(mid))
            self.assertEqual(models.get_model(mid).origin, 'imported')
            self.assertEqual(models.get_model(mid).name, 'My Local Qwen')
            models.action('remove', mid)
            self.assertNotIn(mid, models.all_models())


if __name__ == '__main__':
    unittest.main()
