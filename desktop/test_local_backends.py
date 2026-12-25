# SPDX-License-Identifier: GPL-2.0-or-later
"""Probe, profile and sandbox policy tests with a disposable device inventory."""
from dataclasses import replace
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import testenv
testenv.isolate()
import local_backends as backends
import local_runtime as runtime


class Backends(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.dict(os.environ, XDG_CACHE_HOME=str(self.root)))
        self.model = self.root/'fixture.gguf'
        self.model.touch()
        self.server = self.root/backends.SERVER
        self.server.touch(mode=0o700)
        self.cpu = backends.cpu(self.root)

    def test_vulkan_memory_order_and_stable_identity(self):
        dri, drm = self.root/'dri', self.root/'drm'
        self.enterContext(patch.object(backends, '_DRI', dri))
        self.enterContext(patch.object(backends, '_DRM', drm))
        dri.mkdir()
        for node, memory in [('renderD128', b'4096'), ('renderD129', b'\xff')]:
            (dri/node).touch()
            sys = drm/node/'device'
            (sys/'drm'/'card5').mkdir(parents=True)
            (sys/'mem_info_vram_total').write_bytes(memory)
        devices = list(backends.vulkan(self.root, self.model))
        self.assertEqual([d.node.name for d in devices], ['renderD128', 'renderD129'])
        self.assertEqual(devices[0].label, 'GPU 5 · Vulkan')
        self.assertNotEqual(devices[0].id, devices[1].id)
        card = drm/'renderD128/device/drm/card5'
        card.rename(card.with_name('card1'))
        renamed = next(backends.vulkan(self.root, self.model))
        self.assertEqual(renamed.id, devices[0].id)
        self.assertEqual(renamed.label, 'GPU 1 · Vulkan')

    def test_failed_probes_and_missing_packages_keep_cpu(self):
        def unavailable(runtime_path, model_path):
            yield replace(self.cpu, id='missing', runtime=self.root/'missing')
            raise ValueError('bad driver metadata')

        def disconnected(runtime_path, model_path):
            raise OSError('device vanished')

        with patch.object(backends, 'ACCELERATORS', (unavailable, disconnected)):
            self.assertEqual(backends.discover(self.root, self.model), [self.cpu])

    def test_optional_probes_cannot_replace_cpu_or_repeat_a_candidate(self):
        extra = replace(self.cpu, id='example:0', label='Accelerator')

        def optional(runtime_path, model_path):
            yield replace(extra, id='cpu')
            yield extra
            yield replace(extra, label='Second description')

        with patch.object(backends, 'ACCELERATORS', (optional,)):
            self.assertEqual(backends.discover(self.root, self.model), [extra, self.cpu])

    def test_only_compatible_models_are_offered(self):
        extra = replace(self.cpu, id='fixture', label='Test')

        def optional(runtime_path, model_path):
            if model_path.name == 'fixture.gguf':
                yield extra

        with patch.object(backends, 'ACCELERATORS', (optional,)):
            self.assertEqual(backends.discover(self.root, self.model), [extra, self.cpu])
            self.assertEqual(backends.discover(self.root, self.root/'other.gguf'), [self.cpu])

    def test_rejects_unrelated_nodes_mounts_and_environment(self):
        for device in (replace(self.cpu, node=Path('/dev/null')),
                       replace(self.cpu, node=Path('/dev/dri/card0')),
                       replace(self.cpu, resources=(self.root,)),
                       replace(self.cpu, env=(('LD_PRELOAD', 'example'),))):
            self.assertFalse(device.available())

    def test_sandbox_passes_only_the_selected_node(self):
        args = runtime._command(self.model, '/ipc', self.cpu)
        self.assertNotIn('--dev-bind', args)
        self.assertNotIn('/sys', args)
        self.assertIn('none', args)
        gpu = replace(self.cpu, node=Path('/dev/dri/renderD138'), options=('--device', 'Vulkan0'))
        args = runtime._command(self.model, '/ipc', gpu)
        self.assertEqual(args.count('--dev-bind'), 1)
        index = args.index('--dev-bind')
        self.assertEqual(args[index + 1:index + 3], [str(gpu.node)] * 2)
        self.assertIn('--unshare-all', args)
        self.assertIn('Vulkan0', args)

    def test_profile_ignores_labels_but_tracks_execution_inputs(self):
        def profile(device=self.cpu):
            return runtime._profile(self.model, [device])

        before = profile()
        self.assertEqual(before, profile(replace(self.cpu, label='Renamed')))
        self.assertNotEqual(before, profile(replace(self.cpu, id='other')))
        self.assertNotEqual(before, profile(replace(self.cpu, fingerprint=('driver-v2',))))
        self.assertNotEqual(before, profile(replace(self.cpu, options=('--other',))))
        self.assertNotEqual(before, profile(replace(self.cpu, node=Path('/dev/dri/renderD138'))))
        self.model.write_bytes(b'new weights')
        after_model = profile()
        self.assertNotEqual(before, after_model)
        self.server.write_bytes(b'new runtime')
        after_server = profile()
        self.assertNotEqual(after_model, after_server)
        (self.root/'libfixture.so').touch()
        self.assertNotEqual(after_server, profile())


if __name__ == '__main__':
    unittest.main()
