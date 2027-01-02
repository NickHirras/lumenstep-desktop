# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise the real worker boundary without a model download or GPU."""
import io
import json
import os
from hashlib import sha256
from pathlib import Path
import shutil
import tempfile
import threading
import time
import unittest
from unittest.mock import patch

import testenv
testenv.isolate()
import local_backends as backends
import local_runtime as runtime
import local_policy as policy
import local_ryzen as ryzen

# Same socket and protocol as the bundled binary. The assertions run *inside*
# the sandbox, before it can report ready.
SERVER = r'''#!/runtime/python -I
import json, os, socketserver, sys, time
from http.server import BaseHTTPRequestHandler
from pathlib import Path

assert os.environ['HOME'] == '/tmp'
assert 'DBUS_SESSION_BUS_ADDRESS' not in os.environ
assert 'private words' not in repr(sys.argv)
assert '--jinja' in sys.argv and '--offline' in sys.argv
assert not Path('/home').exists() and not Path('/run').exists()
assert sorted(os.listdir('/ipc')) == []
assert not [name for name in os.environ if name.startswith(('LUMEN', 'DBUS', 'XDG'))]
assert Path('/model.gguf').read_bytes() == b'fixture'
if '--mmproj' in sys.argv:
    projector = Path(sys.argv[sys.argv.index('--mmproj') + 1])
    assert projector.read_bytes() == b'projector'
    assert '--no-mmproj-offload' in sys.argv
    try:
        projector.open('ab')
    except OSError:
        pass
    else:
        sys.exit(1)
else:
    assert not Path('/projector.gguf').exists()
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
        if 'tools' in body:
            assert body['tool_choice'] == 'auto' and 'grammar' not in body
            for call in (dict(id='c1', function=dict(name=body['tools'][0]['function']['name'], arguments='')),
                         dict(function=dict(arguments='{"query":')), dict(function=dict(arguments='"tide"}'))):
                delta = dict(delta=dict(tool_calls=[dict(index=0, **call)]))
                self.wfile.write(b'data: ' + json.dumps(dict(choices=[delta])).encode() + b'\n\n')
            self.wfile.write(b'data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}\n\ndata: [DONE]\n\n')
            return
        if body['messages'][0]['content'] == 'settings':
            context = sys.argv[sys.argv.index('--ctx-size') + 1]
            text = dict(content=f"{context} {body['cache_prompt']}")
            self.wfile.write(b'data: ' + json.dumps(dict(choices=[dict(delta=text)])).encode() + b'\n\ndata: [DONE]\n\n')
            return
        self.wfile.write(b'data: {"choices":[{"delta":{"content":"1 2 3"}}]}\n\ndata: [DONE]\n\n')

socketserver.UnixStreamServer('/ipc/ai.sock', Handler).serve_forever()
'''

FASTFLOW_SERVER = r'''#!/usr/bin/python3 -I
import json, os, sys
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path

assert not Path('/model.gguf').exists()
assert sys.argv[1:3] == ['serve', 'qwen3:0.6b']
assert os.environ['FLM_DISABLE_UPDATE_CHECK'] == '1'
assert not Path('/home').exists()
assert 'DBUS_SESSION_BUS_ADDRESS' not in os.environ
assert len(Path('/proc/net/route').read_text().splitlines()) == 1
payload = Path('/flm/models/Qwen3-0.6B-NPU2/model.q4nx')
assert payload.read_bytes() == b'data'
try:
    payload.open('ab')
except OSError:
    pass
else:
    sys.exit(1)

class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        assert self.path == '/api/ps'
        self.send_response(200)
        self.end_headers()
        self.wfile.write(b'{"models":[{"model":"qwen3:0.6b","details":{"device":"DEVICE"}}]}')

    def do_POST(self):
        assert self.path == '/v1/chat/completions'
        body = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        assert body['model'] == 'qwen3:0.6b' and not body['chat_template_kwargs']['enable_thinking']
        self.send_response(200)
        self.end_headers()
        self.wfile.write(b'data: {"choices":[{"delta":{"content":"Ryzen 1 2 3"}}]}\n\ndata: [DONE]\n\n')

HTTPServer(('127.0.0.1', 52625), Handler).serve_forever()
'''


@unittest.skipUnless(os.access('/usr/bin/bwrap', os.X_OK), 'Requires Bubblewrap')
class FreeMemory(unittest.TestCase):
    def test_memory_that_graphics_give_back_counts_as_free(self):
        meminfo = Path(self.enterContext(tempfile.TemporaryDirectory()))/'meminfo'
        for text, expected in (('MemTotal: 32098000 kB\nMemAvailable:   13265920 kB\nGPUActive: 0 kB\nGPUReclaim:    15735808 kB\n', 28322),
                               ('MemAvailable:   2048 kB\nHugePages_Total:       0\n', 2), ('MemTotal: 1 kB\n', None)):
            meminfo.write_text(text)
            self.assertEqual(runtime._free_ram(meminfo), expected)


class Worker(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.dict(os.environ, HOME=str(self.root), XDG_CACHE_HOME=str(self.root),
                                     DBUS_SESSION_BUS_ADDRESS='forbidden'))
        self.path = self.root/'fixture.gguf'
        self.path.write_bytes(b'fixture')
        self.enterContext(patch.object(runtime, '_RUNTIME', self.package('runtime', SERVER)))
        self.enterContext(patch.object(backends, 'ACCELERATORS', ()))
        self.enterContext(patch.object(runtime, '_idle', runtime._AC))
        self.enterContext(patch.object(runtime, '_free_ram', return_value=4096))
        self.addCleanup(runtime.unload)

    def package(self, name, server):
        directory = self.root/name
        directory.mkdir()
        shutil.copy('/usr/bin/python3', directory/'python')
        binary = directory/'llama-server'
        binary.write_text(server)
        binary.chmod(0o755)
        return directory

    def accelerator(self, server, label='Fixture accelerator', **kwargs):
        directory = self.package('accelerator', server)
        device = backends.Device(id='fixture:0', label=label, runtime=directory,
                                 options=('--device', 'Fixture0'),
                                 env=(('GGML_FIXTURE_DEVICE', 'Fixture0'),), **kwargs)

        def discover(runtime_path, model_path):
            self.assertEqual(runtime_path, runtime._RUNTIME)
            self.assertEqual(model_path, self.path)
            return (device,)

        self.enterContext(patch.object(backends, 'ACCELERATORS', (discover,)))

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

    def test_explicit_load_and_short_benchmark_reuse_the_sampled_worker(self):
        def run(instance, benchmark):
            return runtime.exercise(self.path, instance, benchmark, lambda: False)

        self.assertEqual(run('', False), 'CPU')
        first = runtime.status(resources=True)
        self.assertEqual(first['requests'], 0)
        self.assertTrue(first['instance'])
        with self.assertRaisesRegex(RuntimeError, 'Another model was loaded'):
            run('', True)
        with runtime._gate, self.assertRaisesRegex(RuntimeError, 'busy'):
            run(first['instance'], True)
        with patch.object(runtime._Worker, '_stream', autospec=True,
                          side_effect=runtime._Worker._stream) as stream:
            self.assertIn('5 characters', run(first['instance'], True))
            self.assertEqual(stream.call_count, 1)
            self.assertEqual(stream.call_args.args[1], [dict(role='user', content=runtime.SAMPLE)])
            self.assertEqual(stream.call_args.args[3], 32)
        final = runtime.status(resources=True)
        self.assertEqual(final['instance'], first['instance'])
        self.assertEqual(final['requests'], 1)
        self.assertGreater(final['chars_per_second'], 0)
        self.assertNotIn('tokens_per_second', final)
        self.assertNotIn('context', final)
        self.assertFalse(final['streaming'])

    def test_projector_is_read_only_counted_and_part_of_worker_identity(self):
        projector = self.root/'mmproj.gguf'
        projector.write_bytes(b'projector')
        def ask():
            return runtime.generate(self.path, [dict(role='user', content=runtime._vision_sample('blue'))],
                                    lambda _: None, lambda: False, projector=projector)
        self.assertEqual(ask(), '1 2 3')
        first = runtime.status()['instance']
        self.assertEqual(ask(), '1 2 3')
        self.assertEqual(first, runtime.status()['instance'])
        self.ask()
        self.assertNotEqual(first, runtime.status()['instance'])
        runtime.unload()
        with projector.open('wb') as f:
            f.truncate(4 << 30)
        with self.assertRaisesRegex(RuntimeError, 'memory'):
            ask()
        projector.unlink()
        projector.symlink_to(self.path)
        with self.assertRaisesRegex(RuntimeError, 'Download'):
            ask()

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
        devices = runtime._devices(self.path)
        self.assertEqual(policy.fastest(policy.results(runtime._profile(self.path, devices), devices)), 'cpu')
        self.assertFalse(runtime.status()['loaded'])

    def test_calibration_records_two_trials_and_only_numeric_metrics(self):
        with (patch.object(runtime._Worker, '_stream', autospec=True) as stream,
              patch.object(runtime.local_metrics, 'memory', return_value=dict(ram_mib=512, vram_mib=256)),
              patch.object(runtime.local_metrics, 'joules', return_value=2.75)):
            def synthetic(worker, messages, delta, limit, grammar, reuse):
                self.assertFalse(reuse)
                self.assertIn('Count from', messages[0]['content'])
                delta('1 2 3')
                worker.stats['tokens_per_second'] = 17.5
                return '1 2 3'
            stream.side_effect = synthetic
            runtime.optimize(self.path, lambda _: None, lambda: False)
            self.assertEqual(stream.call_count, 2)
        devices = runtime._devices(self.path)
        profile = runtime._profile(self.path, devices)
        self.assertEqual(profile.stat().st_mode & 0o777, 0o600)
        row = policy.results(profile, devices)['cpu']
        self.assertEqual(row['ram_mib'], 512)
        self.assertEqual(row['package_j'], 2.75)
        self.assertEqual(row['tokens_per_second'], 17.5)
        for key in ('startup', 'cold_total', 'cold_first', 'warm_total', 'warm_first'):
            self.assertGreater(row[key], 0)
        self.assertTrue(all(type(v) in (float, int) for v in row.values()))
        self.assertIn('2.75 J', runtime.benchmarks(self.path)[0])
        self.path.write_bytes(b'changed')
        self.assertFalse(runtime.benchmarks(self.path))

    def test_cancel_between_trials_keeps_previous_profile(self):
        runtime.optimize(self.path, lambda _: None, lambda: False)
        profile = runtime._profile(self.path, runtime._devices(self.path))
        before = profile.read_bytes()
        stop = threading.Event()
        def first(worker, messages, delta, limit, grammar, reuse):
            delta('1 2 3')
            stop.set()
            return '1 2 3'
        with patch.object(runtime._Worker, '_stream', first), self.assertRaisesRegex(RuntimeError, 'Stopped'):
            runtime.optimize(self.path, lambda _: None, stop.is_set)
        self.assertEqual(before, profile.read_bytes())
        self.assertFalse(runtime.status()['loaded'])

    def test_power_and_preference_change_only_between_turns(self):
        self.accelerator(SERVER.replace('1 2 3', 'accelerated'))
        def change(_):
            runtime.set_power(on_ac=False, saver=False)
            self.assertTrue(runtime.status()['busy'])
            self.assertFalse(runtime.unload())
            self.assertEqual(runtime.status()['device_id'], 'fixture:0')
        self.assertEqual(runtime.generate(self.path, [dict(role='user', content='hello')],
                                          change, lambda: False), 'accelerated')
        self.assertEqual(self.ask(), '1 2 3')
        runtime.set_power(on_ac=True, saver=False)
        self.assertEqual(self.ask(), 'accelerated')
        policy.save(self.root/'performance', 'gpu-free')
        self.assertEqual(self.ask(), '1 2 3')
        self.assertEqual(self.ask(), '1 2 3')
        sample = runtime.status(resources=True)
        self.assertEqual(sample['requests'], 2)
        self.assertEqual(sample['last_used'], 0)
        self.assertNotIn('tokens_per_second', sample)

    def test_measurements_outlive_a_kernel_update(self):
        devices = runtime._devices(self.path)
        self.assertEqual((runtime.speed(self.path), runtime.memory_speed()), (0, 0))
        row = dict.fromkeys(('startup', 'cold_first', 'cold_total', 'warm_first', 'warm_total'), 1)
        with patch.object(runtime, '_trial', return_value={**row, 'tokens_per_second': 29.7}):
            runtime.optimize(self.path, lambda _: None, lambda: False)
        self.assertEqual(runtime.speed(self.path), 29.7)
        with patch.object(runtime, '_profile', return_value=self.root/'another-kernel'):
            self.assertFalse(runtime.benchmarks(self.path))
            self.assertEqual(runtime.speed(self.path), 29.7)
            self.assertEqual(runtime.speed(self.path, main_memory=True),
                             29.7 if any(backends.main_memory(d) for d in devices) else 0)
            with patch.object(backends, 'main_memory', return_value=False):
                with patch.object(runtime, '_trial', return_value={**row, 'tokens_per_second': 40}):
                    runtime.optimize(self.path, lambda _: None, lambda: False)
                self.assertEqual(runtime.speed(self.path), 40)
                self.assertEqual(runtime.speed(self.path, main_memory=True), 0)

    def test_hardware_measurement_only_ever_rises(self):
        with patch.object(backends, 'nvidia', return_value=False), \
                patch.object(runtime.local_metrics, 'memory_speed', side_effect=(44.9, 21, 60)):
            for expected in (44.9, 44.9, 60):
                runtime.measure_hardware()
                self.assertEqual(runtime.memory_speed(), expected)

    def test_reads_the_memory_of_nvidia_cards_only(self):
        listed = """Available devices:
  Vulkan0: AMD Radeon Graphics (RADV REMBRANDT) (16185 MiB, 15000 MiB free)
  Vulkan1: NVIDIA GeForce RTX 3090 (24576 MiB, 23800 MiB free)
  Vulkan2: NVIDIA T400 (2048 MiB, 2000 MiB free)
"""
        self.assertEqual(runtime._nvidia_memory(listed), 24576 << 20)
        self.assertEqual(runtime._nvidia_memory('Available devices:\n'), 0)

    def test_calibration_reports_unwritable_cache_and_generation_still_works(self):
        cache = self.root/'cache'
        cache.touch()
        with patch.dict(os.environ, XDG_CACHE_HOME=str(cache)):
            updates = []
            result = runtime.optimize(self.path, updates.append, lambda: False)
            self.assertIn('Could not save the result', result)
            self.assertEqual(updates, [0, 1])
            self.assertFalse(runtime.status()['loaded'])
            self.assertEqual(self.ask(), '1 2 3')

    def test_failed_profile_replace_keeps_previous_preference_and_cleans_staging(self):
        profile = runtime._profile(self.path, runtime._devices(self.path))
        profile.parent.mkdir(parents=True)
        profile.write_text('previous')
        with patch.object(runtime.os, 'replace', side_effect=OSError('disk full')):
            result = runtime.optimize(self.path, lambda _: None, lambda: False)
        self.assertIn('Could not save the result', result)
        self.assertEqual(profile.read_text(), 'previous')
        self.assertEqual(list(profile.parent.iterdir()), [profile])
        self.assertFalse(runtime.status()['loaded'])

    def test_optional_backend_runs_its_own_package_with_its_options(self):
        server = SERVER.replace(
            "assert os.environ['HOME'] == '/tmp'",
            "assert sys.argv[sys.argv.index('--device') + 1] == 'Fixture0'\n"
            "assert os.environ['GGML_FIXTURE_DEVICE'] == 'Fixture0'\n"
            "assert os.environ['HOME'] == '/tmp'",
        ).replace('1 2 3', 'accelerated')
        self.accelerator(server)
        self.assertEqual(self.ask(), 'accelerated')
        self.assertEqual(runtime.status()['device'], 'Fixture accelerator')

    def test_npu_requires_a_successful_optimization_and_falls_back_after_failure(self):
        plugin = self.root/'plugin'
        plugin.mkdir()
        (plugin/'libggml-openvino.so').touch()
        server = SERVER.replace("assert os.environ['HOME'] == '/tmp'", """
assert Path(os.environ['GGML_BACKEND_PATH']).is_file()
assert not Path('/plugin/fail').exists()
assert os.environ['LD_LIBRARY_PATH'] == '/runtime:/plugin'
""").replace('1 2 3', 'NPU 1 2 3')
        self.accelerator(server, plugin=plugin/'libggml-openvino.so', requires_optimization=True)
        self.assertEqual(self.ask(), '1 2 3')
        self.assertTrue(runtime.unload())
        # Only the fixture accelerator completes the calibration correctly.
        binary = runtime._RUNTIME/backends.SERVER
        binary.write_text(SERVER.replace('1 2 3', 'wrong'))
        runtime.optimize(self.path, lambda _: None, lambda: False)
        self.assertEqual(self.ask(), 'NPU 1 2 3')
        self.assertTrue(runtime.unload())
        # The runtime is unchanged, but the driver fails on the next launch.
        (plugin/'fail').touch()
        with patch.object(runtime, '_start', wraps=runtime._start) as start:
            self.assertEqual(self.ask(), 'wrong')
        self.assertEqual([call.args[1].id for call in start.call_args_list], ['fixture:0', 'cpu'])
        self.assertEqual(runtime.status()['device_id'], 'cpu')

    def test_hexagon_requires_real_batch_each_trial_and_revalidates_after_unload(self):
        # Simulate the two device mounts with empty files in our disposable home.
        cdsp, heap = self.root/'cdsp', self.root/'heap'
        cdsp.touch()
        heap.touch()
        dsp = self.root/'dsp'
        dsp.mkdir()
        self.enterContext(patch.object(backends, '_CDSP', cdsp))
        self.enterContext(patch.object(backends, '_HEAP', heap))
        self.enterContext(patch.object(backends, '_DSP', dsp))
        self.enterContext(patch.object(backends, '_matches_device', return_value=True))
        batch = 'ggml-hex: HTP0 profile-op OPBATCH|----|n-ops 8|----|----|----|usec 18 cycles 437 start 5 mhz 24.3'
        server = SERVER.replace('class Handler', f"""
assert os.environ['ADSP_LIBRARY_PATH'] == '/runtime'
assert Path('/driver/libcdsprpc.so').is_symlink()
def record():
    print({batch!r}, file=sys.stderr, flush=True)
print('llama_prepare_model_devices: using device HTP0 (Hexagon) (unknown id) - 1024 MiB free', file=sys.stderr)
print('load_tensors: offloaded 29/29 layers to GPU', file=sys.stderr)
print('load_tensors:       HTP0 model buffer size = 512.01 MiB', file=sys.stderr)
if not Path('/runtime/cpu').exists():
    record()
class Handler""").replace("        body = json.loads", """        record()  # Late warm-up output must not satisfy this request.
        print('slot launch_slot_: id  0 | task 0 | processing task, is_child = 0', file=sys.stderr, flush=True)
        if not Path('/runtime/no-batch').exists():
            record()
        body = json.loads""").replace('1 2 3', 'DSP 1 2 3')
        engine = self.package('snapdragon', server)
        device = backends.Device('hexagon:cdsp', 'Hexagon', engine, ('--device', 'HTP0'),
                                 node=cdsp, requires_optimization=True)
        self.enterContext(patch.object(backends, 'ACCELERATORS', (lambda *_: (device,),)))
        self.assertEqual(self.ask(), '1 2 3')
        (engine/'no-batch').touch()
        runtime.optimize(self.path, lambda _: None, lambda: False)
        self.assertIn('Test failed', runtime.benchmarks(self.path)[0])
        (engine/'no-batch').unlink()
        binary = runtime._RUNTIME/backends.SERVER
        binary.write_text(SERVER.replace('1 2 3', 'wrong'))
        self.assertIn('Hexagon', runtime.optimize(self.path, lambda _: None, lambda: False))
        self.assertEqual(self.ask(), 'DSP 1 2 3')
        self.assertEqual(runtime.status()['device_id'], device.id)
        self.assertTrue(runtime.unload())
        (engine/'cpu').touch()
        self.assertEqual(self.ask(), 'wrong')
        self.assertEqual(runtime.status()['device_id'], 'cpu')

    def ryzen_fixture(self, reported='npu'):
        key = 'qwen3-0.6b'
        self.path = self.path.rename(self.root/(key + '.gguf'))
        bundle = ('Qwen3-0.6B-NPU2', 'revision', (('model.q4nx', 4, sha256(b'data').hexdigest()),))
        self.enterContext(patch.dict(ryzen.BUNDLES, {key: bundle}))
        payload = next(ryzen.files(self.root, key))[0]
        payload.write_bytes(b'data')
        # Use the real isolated entry point with a four-byte test manifest.
        worker = self.root/'worker.py'
        worker.write_text(Path(ryzen.__file__).read_text().replace(
            "if __name__ == '__main__':", f"BUNDLES = {{'{key}': {bundle!r}}}\nif __name__ == '__main__':"))
        self.enterContext(patch.object(ryzen, '__file__', str(worker)))
        server = FASTFLOW_SERVER.replace('DEVICE', reported)
        engine = self.package('fastflow', server)
        (engine/backends.SERVER).rename(engine/'flm-real')
        device = backends.Device('ryzen:test', 'Ryzen AI · NPU', engine, (), fastflow=True, requires_optimization=True)
        self.enterContext(patch.object(backends, 'ACCELERATORS', (lambda *_: (device,),)))
        profile = runtime._profile(self.path, runtime._devices(self.path))
        profile.parent.mkdir(parents=True)
        trial = dict(startup=1, cold_first=1, cold_total=2, warm_first=.5, warm_total=1)
        profile.write_text(json.dumps({device.id: trial, 'cpu': {}}))
        return payload

    def test_ryzen_private_stream_grammar_and_return_to_chat(self):
        self.ryzen_fixture()
        self.assertEqual(self.ask(), 'Ryzen 1 2 3')
        self.assertEqual(runtime.status()['device_id'], 'ryzen:test')
        self.assertEqual(runtime.generate(self.path, [dict(role='user', content='plan')],
                                          lambda _: None, lambda: False, grammar='root ::= "1"'), '1 2 3')
        self.assertEqual(runtime.status()['device_id'], 'cpu')
        self.assertEqual(self.ask(), 'Ryzen 1 2 3')
        self.assertTrue(runtime.unload())

    def test_ryzen_rejects_wrong_device_before_sending(self):
        self.ryzen_fixture('gpu')
        self.assertEqual(self.ask(), '1 2 3')
        self.assertEqual(runtime.status()['device_id'], 'cpu')

        result = runtime.optimize(self.path, lambda _: None, lambda: False)
        self.assertIn('Quickest short exchange: CPU. Ryzen AI could not finish', result)

    def test_ryzen_releases_relay_and_server_on_battery_saver(self):
        self.ryzen_fixture()
        self.addCleanup(runtime.set_power, on_ac=True, saver=False)
        self.assertEqual(self.ask(), 'Ryzen 1 2 3')
        worker = runtime._worker
        runtime.set_power(on_ac=False, saver=True)
        self.assertTrue(worker.dead.wait(3))
        self.assertFalse(runtime.status()['loaded'])

    def test_ryzen_rechecks_bound_files_before_running(self):
        self.ryzen_fixture().write_bytes(b'bad!')
        self.assertEqual(self.ask(), '1 2 3')
        self.assertEqual(runtime.status()['device_id'], 'cpu')

    def test_slow_accelerator_does_not_prevent_cpu_calibration(self):
        self.accelerator('#!/runtime/python -I\nimport time\ntime.sleep(30)\n', startup_seconds=.1)
        self.assertEqual(runtime.optimize(self.path, lambda _: None, lambda: False), 'Quickest short exchange: CPU.')
        self.assertFalse(runtime.status()['loaded'])

    def test_unrecognized_profile_data_cannot_create_a_candidate(self):
        devices = runtime._devices(self.path)
        profile = runtime._profile(self.path, devices)
        profile.parent.mkdir(parents=True)
        for saved in (b'/dev/accel/accel1 --device other', b'\xff'):
            profile.write_bytes(saved)
            self.assertEqual(self.ask(), '1 2 3')
            self.assertEqual(runtime.status()['device_id'], 'cpu')
            self.assertTrue(runtime.unload())

    def test_cpu_fallback_when_accelerator_exits_at_startup(self):
        self.accelerator('#!/runtime/python -I\nraise SystemExit(1)\n')
        with patch.object(runtime, '_start', wraps=runtime._start) as start:
            self.assertEqual(self.ask(), '1 2 3')
        self.assertEqual([call.args[1].id for call in start.call_args_list],
                         ['fixture:0', 'cpu'])
        self.assertEqual(runtime.status()['device'], 'CPU')
        sample = runtime.status(resources=True)
        self.assertIn('unavailable', sample['fallback'])
        self.ask()
        self.assertEqual(runtime.status()['instance'], sample['instance'])

    def test_calibration_selects_device_id_with_duplicate_labels(self):
        self.accelerator(SERVER.replace('1 2 3', '4 5 6'), label='CPU')
        self.assertEqual(self.ask(), '4 5 6')
        runtime.optimize(self.path, lambda _: None, lambda: False)
        devices = runtime._devices(self.path)
        self.assertEqual(policy.fastest(policy.results(runtime._profile(self.path, devices), devices)), 'cpu')
        self.assertEqual(self.ask(), '1 2 3')

    def test_context_recovery_drops_only_old_pairs(self):
        history = [dict(role='user', content='oversize'), dict(role='assistant', content='previous')]
        text = []
        current = [dict(role='user', content='current')]
        runtime.generate(self.path, history + current, text.append, lambda: False)
        self.assertEqual(text, ['1 2 3'])
        warm = runtime.status()['instance']
        with self.assertRaises(runtime.ContextTooLong):
            self.ask('oversize')
        self.assertEqual(runtime.status()['instance'], warm, 'a rejected request must not reload the model')

    def test_stop_during_stream_does_not_keep_generating(self):
        stop = threading.Event()
        text = runtime.generate(self.path, [dict(role='user', content='hello')],
                                lambda _: stop.set(), stop.is_set)
        self.assertEqual(text, '')
        self.assertFalse(runtime.status()['loaded'])

    def test_memory_of_the_last_model_may_return_late(self):
        self.ask()
        other = self.root/'other.gguf'
        other.write_bytes(b'fixture')
        with patch.object(runtime, '_free_ram', side_effect=[100, 100, 100] + [4096] * 100):
            self.assertEqual(runtime.generate(other, [dict(role='user', content='hello')], lambda _: None, lambda: False), '1 2 3')
        self.assertEqual(runtime.status()['loaded'], 'other.gguf')

    def test_window_size_and_memory_and_reuse_between_turns(self):
        longer = runtime.Window(16384, 3000)
        ask = [dict(role='user', content='settings')]
        self.assertEqual(runtime.generate(self.path, ask, lambda _: None, lambda: False), '4096 True')
        first = runtime.status()
        self.assertEqual(first['window'], 4096)
        self.assertEqual(runtime.generate(self.path, ask, lambda _: None, lambda: False, window=longer), '16384 True')
        self.assertNotEqual(runtime.status()['instance'], first['instance'])
        self.assertEqual(runtime.status()['window'], 16384)
        # A measurement reads the whole request every time.
        runtime._worker.cancelled = lambda: False
        self.assertEqual(runtime._worker.complete(ask, lambda _: None), '16384 False')
        runtime.unload()
        with patch.object(runtime, '_free_ram', return_value=2500), self.assertRaisesRegex(RuntimeError, 'free memory'):
            runtime.generate(self.path, ask, lambda _: None, lambda: False, window=longer)

    def test_memory_preflight(self):
        with patch.object(runtime, '_free_ram', return_value=100):
            with self.assertRaisesRegex(RuntimeError, 'memory'):
                self.ask()
        self.assertFalse(runtime.status()['loaded'])

    def test_tools_reach_the_worker_only_inside_a_session(self):
        text = []
        messages = [dict(role='user', content='find tides')]
        with runtime.tool_session([TOOL]) as session:
            self.assertEqual(runtime.generate(self.path, messages, text.append, lambda: False), '')
            self.assertEqual(session.tool_calls, [dict(id='c1', name='desktop_search', arguments='{"query":"tide"}')])
            # A custom grammar and tools cannot be combined.
            self.assertEqual(runtime.generate(self.path, messages, text.append, lambda: False, grammar='root ::= "1"'),
                             '1 2 3')
            self.assertEqual(session.tool_calls, [])
        self.assertEqual(text, ['1 2 3'])
        self.assertEqual(self.ask(), '1 2 3')


TOOL = dict(type='function', function=dict(name='desktop_search', parameters=dict(type='object', properties={})))


class Offload(unittest.TestCase):
    def test_driver_identity_and_real_model_buffers_are_required(self):
        for backend, description, buffer in (
                ('adreno', 'GPUOpenCL (QUALCOMM Adreno(TM) 830)', 'OpenCL'),
                ('openvino', 'OPENVINO0 (GGML_OPENVINO_DEVICE=NPU (selected) - Intel)', 'OPENVINO0')):
            lines = (f'llama_prepare_model_devices: using device {description} (unknown id) - 1024 MiB free\n'
                     'load_tensors: offloaded 29/29 layers to GPU\n'
                     f'load_tensors:     {buffer} model buffer size =   512.01 MiB\n')
            for text, expected in ((lines, True), (lines.replace(description, 'CPU'), False),
                                   (lines.replace('29/29', '0/29'), False),
                                   (lines.replace(buffer + ' model', 'CPU model'), False),
                                   (lines.replace('512.01', '0.00'), False),
                                   (lines.replace('Adreno', 'CPU').replace('NPU', 'CPU'), False)):
                proof = runtime._Offload(backend)
                proof.observe(io.BytesIO(text.encode()))
                self.assertEqual(proof.ready.is_set(), expected, text)

    def test_missing_hardware_can_still_report_a_hexagon_device(self):
        proof = runtime._Offload('hexagon')
        proof.observe(io.BytesIO(
            b'0.00.150.920 E ggml-hex: failed to query HTP version (err 114) defaulting to v73\n'
            b'0.00.688.175 I llama_prepare_model_devices: using device HTP0 (Hexagon) (unknown id) - 0 MiB free\n'))
        self.assertTrue(proof.failed)
        self.assertFalse(proof.ready.is_set())

    def test_wrong_session_or_empty_batch_does_not_count(self):
        batch = b'ggml-hex: HTP0 profile-op OPBATCH|----|n-ops 7|----|----|----|usec 19 cycles 37 start 1 mhz 1.9\n'
        for old, new in ((b'HTP0', b'HTP1'), (b'ops 7', b'ops 0'), (b'cycles 37', b'cycles 0')):
            proof = runtime._Offload('hexagon')
            start = b'slot launch_slot_: id  0 | task 0 | processing task, is_child = 0\n'
            proof.observe(io.BytesIO(start + batch.replace(old, new)))
            self.assertFalse(proof.batch.is_set())
        proof.observe(io.BytesIO(b'ggml-hex: HTP0 dspcall : dsp-rsp failure\n' + batch))
        self.assertTrue(proof.failed)


class Command(unittest.TestCase):
    def test_a_large_projector_stays_off_the_graphics_card(self):
        gpu = backends.Device('vulkan:0', 'GPU 0 · Vulkan', runtime._RUNTIME, ('--device', 'Vulkan0'))
        for size, kept in ((152, False), (769, True)):
            with patch.object(runtime, '_weights_mib', return_value=size):
                args = runtime._command(Path('/models/m.gguf'), '/ipc-dir', gpu, Path('/models/p.gguf'))
            self.assertEqual('--no-mmproj-offload' in args, kept)

    def test_sandbox_mounts_are_exact(self):
        cpu_dev = backends.cpu(runtime._RUNTIME)
        node = Path('/dev/dri/renderD128')
        vk_dev = backends.Device('vulkan:0', 'GPU 0 · Vulkan', runtime._RUNTIME,
                                 ('--device', 'Vulkan0', '--fit', 'on', '--fit-target', '768'),
                                 node=node, resources=backends._DRIVER_FILES)
        with patch.dict(os.environ, DBUS_SESSION_BUS_ADDRESS='unix:path=/secret/bus', LUMEN_RUN='/secret'):
            for device in (cpu_dev, vk_dev):
                args = runtime._command(Path('/models/m.gguf'), '/ipc-dir', device)
                split = args.index('/runtime/' + backends.SERVER)
                sandbox, server = args[:split], args[split:]
                mounts = [tuple(sandbox[i:i + 3]) for i, arg in enumerate(sandbox) if 'bind' in arg]
                expected = [('--ro-bind', '/usr/lib', '/usr/lib'), ('--ro-bind-try', '/usr/lib64', '/lib64'),
                            ('--bind', '/ipc-dir', '/ipc')]
                if device.node is not None:
                    expected += [('--dev-bind', str(node), str(node)), ('--ro-bind-try', '/sys', '/sys'),
                                 ('--ro-bind-try', '/usr/share/vulkan', '/usr/share/vulkan'),
                                 ('--ro-bind-try', '/usr/share/libdrm', '/usr/share/libdrm')]
                expected += [('--ro-bind', str(runtime._RUNTIME), '/runtime'),
                             ('--ro-bind', '/models/m.gguf', '/model.gguf')]
                self.assertEqual(mounts, expected)
                for flag in ('--unshare-all', '--die-with-parent', '--cap-drop'):
                    self.assertIn(flag, sandbox)
                self.assertNotIn('--share-net', sandbox)
                for flag in ('--jinja', '--offline', '--no-ui', '--no-context-shift'):
                    self.assertEqual(server.count(flag), 1)
                self.assertEqual(server[server.index('--ctx-size') + 1], '4096')
                longer = runtime._command(Path('/models/m.gguf'), '/ipc-dir', device, context=16384)
                self.assertEqual(longer[longer.index('--ctx-size') + 1], '16384')
                self.assertEqual(server[server.index('--reasoning') + 1], 'off')
                for word in ('mcp', 'dbus', 'secret', 'lumen-'):
                    self.assertNotIn(word, ' '.join(args).lower())


def sse(*choices, done=True):
    body = b''.join(b'data: ' + json.dumps(dict(choices=[choice])).encode() + b'\n\n' for choice in choices)
    return io.BytesIO(body + (b'data: [DONE]\n\n' if done else b''))


def call(index=0, call_id=None, **function):
    entry = dict(index=index, function=function)
    if call_id:
        entry['id'] = call_id
    return dict(delta=dict(tool_calls=[entry]))


class ToolStream(unittest.TestCase):
    def read(self, body, tools=(TOOL,), cancelled=lambda: False):
        text = []
        with runtime.tool_session(tools) as session:
            try:
                return runtime.read_stream(body, text.append, cancelled), text, session.tool_calls
            finally:
                self.calls = session.tool_calls

    def test_assembles_interleaved_calls_without_text(self):
        answer, text, calls = self.read(sse(
            dict(delta=dict(role='assistant', content=None)),
            call(0, 'a', name='files_list', arguments='{"pa'), call(1, 'b', name='mail_list_folders', arguments=''),
            call(0, arguments='th":"/x"}'), call(1, arguments='{}'), dict(delta={}, finish_reason='tool_calls')))
        self.assertEqual((answer, text), ('', []))
        self.assertEqual(calls, [dict(id='a', name='files_list', arguments='{"path":"/x"}'),
                                 dict(id='b', name='mail_list_folders', arguments='{}')])

    def test_streams_text_beside_a_call(self):
        answer, text, calls = self.read(sse(dict(delta=dict(content='Let me ')), dict(delta=dict(content='check.')),
                                            call(0, 'a', name='files_list', arguments='{}')))
        self.assertEqual((answer, text, len(calls)), ('Let me check.', ['Let me ', 'check.'], 1))

    def test_malformed_and_oversized_calls_are_not_recorded(self):
        for entries in ('files_list', [5], [dict(index=-1)], [dict(index='0')], [dict(index=0, function='x')],
                        [dict(index=0, function=dict(name=5))], [dict(index=0, id=5)]):
            with self.subTest(entries=entries), self.assertRaisesRegex(RuntimeError, 'incomplete'):
                self.read(sse(dict(delta=dict(tool_calls=entries))))
            self.assertEqual(self.calls, [])
        chunk = call(0, arguments='x' * 30000)
        with self.assertRaisesRegex(RuntimeError, 'too long'):
            self.read(sse(call(0, 'a', name='files_list'), chunk, chunk, chunk))
        self.assertEqual(self.calls, [])
        # Many indexes cannot grow the table either.
        _, _, calls = self.read(sse(*(call(i, name='files_list') for i in range(500))))
        self.assertEqual(len(calls), 8)
        with self.assertRaisesRegex(RuntimeError, 'incomplete'):
            self.read(sse(call(0, 'a', name='files_list'), done=False))
        with self.assertRaisesRegex(RuntimeError, 'limit'):
            self.read(sse(call(0, 'a', name='files_list', arguments='{"a'), dict(delta={}, finish_reason='length')))
        with self.assertRaisesRegex(RuntimeError, 'No text'):
            self.read(sse(dict(delta={}, finish_reason='stop')))

    def test_cancel_mid_call(self):
        body = sse(*[call(0, 'a', name='files_list', arguments='{')] * 50)
        polls = iter([False, False, False])
        self.assertEqual(self.read(body, cancelled=lambda: next(polls, True)), ('', [], []))
        self.assertGreater(len(body.read()), 0, 'reading must stop at once')

    def test_inactive_session_keeps_dropping_calls(self):
        body = [call(0, 'a', name='files_list', arguments='{}'), dict(delta={}, finish_reason='tool_calls')]
        for tools in (None, []):
            with self.assertRaisesRegex(RuntimeError, 'No text'):
                self.read(sse(*body), tools)
            self.assertEqual(self.calls, [])
        self.assertEqual(self.read(sse(*body, dict(delta=dict(content='Hi'))), None), ('Hi', ['Hi'], []))
        # The malformed entries above never mattered without a session.
        self.assertEqual(self.read(sse(dict(delta=dict(content='Hi', tool_calls='junk'))), None)[0], 'Hi')

    def test_sessions_nest_and_stay_on_their_thread(self):
        seen = []
        with runtime.tool_session([TOOL]) as outer:
            with runtime.tool_session():
                self.assertIsNone(runtime._tools.session)
            self.assertIs(runtime._tools.session, outer)
            other = threading.Thread(target=lambda: seen.append(getattr(runtime._tools, 'session', None)))
            other.start()
            other.join()
        self.assertEqual(seen, [None])
        self.assertIsNone(runtime._tools.session)


if __name__ == '__main__':
    unittest.main()
