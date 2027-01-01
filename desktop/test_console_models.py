# SPDX-License-Identifier: GPL-2.0-or-later
"""Private dashboard against tiny files, a fake worker and a disposable profile."""
import curses
from hashlib import sha256
import io
import json
import os
import tempfile
import threading
from types import SimpleNamespace as NS
import unittest
from unittest.mock import Mock, patch

import testenv
testenv.isolate()

from console_art import Palette
import console_models as ui
import console_models_service as service
import console_policy
from console_rich import width
import local_models as models
import local_runtime as runtime


def sample():
    """Read-only reply for the disposable terminal walkthrough."""
    return dict(only=True, available=True, busy=True, status='', running=False, assistant='On This Device',
                performance='automatic', context=4096, actions={'policy': {'disable': 'fixture'}},
                models=[dict(id='qwen3-4b', name='Qwen 3 · 4B', default=True, loaded=True, size='2.50 GB',
                             processors=['GPU 0 · Vulkan', 'CPU']),
                        dict(id='gemma3-1b', name='Gemma 3 · 1B', default=False, loaded=False, size='0.81 GB',
                             processors=['GPU 0 · Vulkan', 'CPU'])],
                worker=dict(device='GPU 0 · Vulkan', ram_mib=1640, vram_mib=2384, streaming=True,
                            tokens_per_second=34.2, context=1270, requests=2, remaining=0))


class Dashboard(unittest.TestCase):
    def setUp(self):
        home = self.enterContext(tempfile.TemporaryDirectory())
        self.enterContext(patch.dict(os.environ, HOME=home, XDG_DATA_HOME=home, XDG_CONFIG_HOME=home,
                                     LUMEN_PERSONAL='1', LUMEN_MCP_SESSION_TOKEN=''))
        self.desktop = NS(capture=NS(locked=Mock(return_value=False)), notifications=NS(private=Mock(return_value=False)),
                          file_manager=NS(_session_modal_blocking=Mock(return_value=False)),
                          assistant=NS(config=NS(default_provider='codex')), settings=Mock())
        self.view = NS(record=False, screen=Mock(), palette=Palette('mono'), prefs={'preferred': []})
        spec = models.Model('Small', 'unused', 4, sha256(b'tiny').hexdigest())
        self.enterContext(patch.dict(models.CATALOG, {'tiny': spec, 'other': models.Model(
            'Large', 'unused', 4, spec.digest)}, clear=True))
        self.enterContext(patch.multiple(models, _active='', _in_use={}, _stop=threading.Event(),
                                         _trial={}, _verified={}, _status=''))
        self.file = models._ensure_root()/'tiny.gguf'
        self.file.write_bytes(b'tiny')
        self.live = dict(available=True, busy=False, loaded='', device='', instance='', remaining=0,
                         device_id='/private/driver', prompt='sensitive', reply='private reply')
        self.enterContext(patch.object(runtime, 'status', return_value=self.live))
        self.enterContext(patch.object(runtime, 'processors', return_value=['CPU', 'GPU 0 · Vulkan', 'Intel NPU']))
        self.worker = self.enterContext(patch.object(runtime, 'exercise', return_value='CPU'))
        self.enterContext(patch.object(models, '_external', side_effect=AssertionError))
        self.enterContext(patch.object(models, '_download', side_effect=AssertionError))
        self.rpc = self.enterContext(patch.object(ui.console_cli, 'rpc', side_effect=self.rpc_request))

    def rpc_request(self, argv):
        self.assertEqual(argv[0], '_models')
        return self.request(*argv[1:])

    def request(self, *args):
        return service.handle(self.desktop, list(args))

    def draw(self, panel, cols=84, rows=23):
        lines = [[' '] * cols for _ in range(rows)]

        def put(y, x, text, style='text'):
            self.assertTrue(0 <= y < rows and 0 <= x and x + width(text) < cols, (x, y, text))
            lines[y][x:x+len(text)] = text

        panel.draw(self.view, put, rows, cols)
        return '\n'.join(''.join(line).rstrip() for line in lines)

    def test_walkthrough_and_live_metrics(self):
        self.rpc.side_effect = None
        self.rpc.return_value = sample()
        panel = ui.Models(self.view, [])
        screen = self.draw(panel)
        for text in ('Live speed', '34.2 tokens/s', '1,270 / 4,096 tokens', '1,640 MiB',
                     '2,384 MiB', 'NPU n/a', 'Qwen 3', 'Gemma 3', 'text only', 'Local Only on'):
            self.assertIn(text, screen)
        panel.paste('speed')
        panel.key(self.view, '\n')
        self.assertIn('34.2 tokens/s', self.draw(panel, 24, 12))
        self.rpc.return_value['worker'].update(streaming=False, tokens_per_second=41)
        panel.refresh()
        self.assertIn('41.0 tokens/s', self.draw(panel))
        self.assertIn('Last speed', self.draw(panel))

    def test_each_model_says_what_it_accepts(self):
        self.rpc.side_effect = None
        reply = self.rpc.return_value = sample()
        reply['models'][1].update(id='gemma4-26b', name='Gemma 4 · 26B A4B', vision=True, tools=True, context=16384)
        panel = ui.Models(self.view, [])
        screen = self.draw(panel, 120, 30)
        self.assertIn('text and images', screen)
        self.assertIn('text only', screen)
        details = '\n'.join(panel.details['gemma4-26b'])
        self.assertIn('16,384 tokens', details)
        self.assertIn('One image', details)
        self.assertIn('4,096 tokens', '\n'.join(panel.details['qwen3-4b']))

    def test_no_probe_unknown_usage_and_provider_handoffs(self):
        panel = ui.Models(self.view, [])
        screen = self.draw(panel)
        for text in ('OpenAI Codex', '— / 4,096', 'CPU · GPU · NPU', 'No model loaded'):
            self.assertIn(text, screen)
        panel.key(self.view, '\n')
        self.assertIn('No images', self.draw(panel))
        panel.key(self.view, '\x1b')
        panel.paste('New chats')
        self.assertEqual(panel.key(self.view, '\n')[1].line, '/preferences')
        panel.key(self.view, '\x15')
        panel.paste('Assistant default')
        self.assertEqual(panel.key(self.view, '\n')[1].line, '/settings open models')
        self.worker.assert_not_called()
        self.assertEqual(self.rpc.call_count, 1)
        for hidden in ('sensitive', '/private', 'private reply', str(self.file)):
            self.assertNotIn(hidden, json.dumps(self.request()))

    def test_policy_review_requires_real_key_and_fresh_value(self):
        panel = ui.Models(self.view, [])
        panel.paste('Local Only')
        panel.key(self.view, '\n')
        panel.paste('y\n')
        panel.key(self.view, 'y')
        self.assertFalse(console_policy.local_only())
        self.assertIn('↓ More', self.draw(panel, 24, 12))
        panel.key(self.view, curses.KEY_END)
        self.assertIn('y Confirm', self.draw(panel, 24, 12))
        panel.key(self.view, 'y')
        self.assertTrue(console_policy.local_only())
        panel.key(self.view, '\n')
        self.assertIn('cloud', self.draw(panel))
        console_policy.set_local_only(False)
        panel.refresh()
        self.assertIsNone(panel.review)
        self.assertIn('Changed', self.draw(panel))
        self.assertFalse(console_policy.local_only())

    def test_unload_identity_and_menu_invalidation(self):
        self.live.update(loaded='tiny.gguf', device='CPU', instance='first')
        panel = ui.Models(self.view, [])
        self.draw(panel)
        with patch.object(curses, 'getmouse', return_value=(0, 6, 4, 0, curses.BUTTON3_CLICKED)):
            panel.key(self.view, curses.KEY_MOUSE)
        self.assertIn('Unload', self.draw(panel))
        self.live['instance'] = 'second'
        panel.refresh()
        self.assertFalse(panel.browser.stack)
        stale = self.request()['actions']['tiny']['unload']
        self.live['instance'] = 'third'
        with patch.object(runtime, 'unload', return_value=True) as unload:
            with self.assertRaises(ValueError):
                self.request('apply', stale)
            self.live['busy'] = True
            self.assertNotIn('tiny', self.request()['actions'])
            unload.assert_not_called()
            self.live['busy'] = False
            self.request('apply', self.request()['actions']['tiny']['unload'])
            unload.assert_called_once_with(expected='third')

    def test_review_key_binding_and_real_job(self):
        from gi.repository import GLib
        done = threading.Event()
        self.enterContext(patch.object(GLib, 'idle_add', side_effect=lambda fn: fn()))
        self.desktop.settings._models_changed.side_effect = lambda: not models._active and done.set()
        panel = ui.Models(self.view, [])
        panel.key(self.view, curses.KEY_RIGHT)
        panel.paste('Benchmark')
        panel.key(self.view, '\n')
        self.assertIn('32 output tokens', ' '.join(self.draw(panel).split()))
        panel.key(self.view, '\x1b')
        self.worker.assert_not_called()
        panel.key(self.view, curses.KEY_RIGHT)
        panel.paste('Load')
        panel.key(self.view, '\n')
        self.assertIn('No prompt', self.draw(panel))
        panel.key(self.view, 'y')
        self.assertTrue(done.wait(2))
        self.worker.assert_called_once()
        self.assertEqual(self.worker.call_args.args[:3], (self.file, '', False))
        panel.refresh()
        self.assertIn('Loaded · CPU', self.draw(panel))

    def test_expired_and_wrong_targets_never_reach_worker(self):
        token = self.request()['actions']['tiny']['load']
        self.file.unlink()
        self.file.write_bytes(b'xxxx')
        with self.assertRaises(ValueError):
            self.request('apply', token)
        for args in (['install', 'tiny'], ['apply', 'benchmark', 'user prompt'], ['apply', 'ollama']):
            with self.assertRaises(ValueError):
                self.request(*args)
        done = threading.Event()
        models.start_trial('load', 'tiny', models._fingerprint(self.file), '', lambda: not models._active and done.set())
        self.assertTrue(done.wait(2))
        self.assertIn('file is damaged', self.request()['status'])
        self.worker.assert_not_called()

    def test_vision_trial_reviews_and_verifies_the_pair(self):
        spec = models.CATALOG['tiny']
        models.CATALOG['tiny'] = models.Model(spec.name, spec.source, spec.size, spec.digest,
                                              projector=models.Artifact('Projection', 'unused', 4, spec.digest))
        self.assertFalse(self.request()['models'])
        path = models._projector('tiny')
        path.write_bytes(b'tiny')
        token = self.request()['actions']['tiny']['load']
        path.unlink()
        path.write_bytes(b'xxxx')
        with self.assertRaises(ValueError):
            self.request('apply', token)
        for data in (b'xxxx', b'tiny'):
            path.write_bytes(data)
            done = threading.Event()
            fingerprint = models.dashboard()['installed']['tiny']
            models.start_trial('load', 'tiny', fingerprint, '', lambda: not models._active and done.set())
            self.assertTrue(done.wait(2))
            if data == b'xxxx':
                self.worker.assert_not_called()
        self.worker.assert_called_once()
        self.assertEqual(self.worker.call_args.kwargs, dict(projector=path))

    def test_bounded_trial_stop_and_timeout(self):
        started, finished = threading.Event(), threading.Event()

        def run(path, expected, benchmark, cancelled):
            self.assertTrue(benchmark)
            started.set()
            self.assertTrue(models._stop.wait(2))
            self.assertTrue(cancelled())
            return 'CPU'

        def changed():
            if not models._active:
                finished.set()

        self.worker.side_effect = run
        token = self.request()['actions']['tiny']['benchmark']
        models.start_trial('benchmark', 'tiny', models._fingerprint(self.file), '', changed)
        self.assertTrue(started.wait(2))
        with self.assertRaises(ValueError):
            self.request('apply', token)
        stop = self.request()['actions']['job']['stop']
        self.request('apply', stop)
        self.assertTrue(finished.wait(2))
        self.assertIn('Stopped', self.request()['status'])
        with self.assertRaises(ValueError):
            self.request('apply', stop)
        finished.clear()
        with patch.object(models, 'TRIAL_SECONDS', 0):
            models.start_trial('load', 'tiny', models._fingerprint(self.file), '', changed)
            self.assertTrue(finished.wait(2))
        self.assertIn('Time limit', self.request()['status'])
        self.assertEqual(self.worker.call_count, 1)

    def test_default_and_unsupported_states(self):
        models._file('other').write_bytes(b'tiny')
        self.request('apply', self.request()['actions']['other']['default'])
        self.assertEqual(models.dashboard()['default'], 'other')
        self.live['available'] = False
        self.assertNotIn('load', self.request()['actions'].get('tiny', {}))
        self.assertIn('Runtime unavailable', self.draw(ui.Models(self.view, [])))
        self.file.unlink()
        models._file('other').unlink()
        self.assertIn('No installed models', self.draw(ui.Models(self.view, [])))
        del os.environ['LUMEN_PERSONAL']
        self.assertIn('Preview only', self.draw(ui.Models(self.view, [])))
        self.worker.assert_not_called()

    def test_lock_during_dispatch_drops_approval(self):
        token = self.request()['actions']['policy']['enable']
        self.desktop.capture.locked.side_effect = [False, True]
        self.assertEqual(self.request('apply', token), dict(redacted=True))
        self.assertFalse(console_policy.local_only())

    def test_redact_on_privacy_loss_and_retry(self):
        panel = ui.Models(self.view, [])
        panel.key(self.view, curses.KEY_RIGHT)
        self.desktop.notifications.private.return_value = True
        panel.refresh()
        self.assertFalse(panel.browser or panel.data or panel.details or panel.next_tick)
        self.assertNotIn('Small', self.draw(panel, 24, 12))
        self.desktop.notifications.private.return_value = False
        self.rpc.side_effect = OSError('private error')
        panel.key(self.view, '\x12')
        self.assertNotIn('private error', self.draw(panel))
        self.rpc.side_effect = self.rpc_request
        panel.key(self.view, '\x12')
        self.assertIn('Small', self.draw(panel))
        os.environ['LUMEN_MCP_SESSION_TOKEN'] = 'agent'
        panel.refresh()
        self.assertFalse(panel.browser)
        self.assertEqual(self.request(), dict(redacted=True))

    def test_usage_is_bounded_and_never_derived_from_chunks(self):
        def read(extra):
            message = dict(choices=[dict(delta=dict(content='several words'))], **extra)
            stream = b'data: ' + json.dumps(message).encode() + b'\ndata: [DONE]\n'
            stats = {}
            runtime.read_stream(io.BytesIO(stream), lambda _: None, lambda: False, stats=stats)
            return stats.get('context')

        self.assertEqual(read(dict(timings=dict(prompt_n=30, predicted_n=3))), 33)
        self.assertEqual(read(dict(usage=dict(prompt_tokens=23, completion_tokens=4))), 27)
        for value in (True, -1, 1e20, '4', None, 4096):
            self.assertIsNone(read(dict(usage=dict(prompt_tokens=value, completion_tokens=4))))
        self.assertIsNone(read({}))


if __name__ == '__main__':
    unittest.main()
