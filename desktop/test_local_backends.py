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

    def intel_fixture(self):
        runtime_dir = self.root/'inference'
        runtime_dir.mkdir()
        self.server.rename(runtime_dir/backends.SERVER)
        plugin = self.root/'inference-openvino'
        plugin.mkdir()
        for lib in ('libopenvino.so.2651', 'libopenvino_intel_npu_plugin.so', 'libggml-openvino.so'):
            (plugin/lib).touch()
        for lib in ('libze_loader.so.1', 'libze_intel_npu.so.1', 'libnpu_driver_compiler.so'):
            (self.root/lib).touch()
        sys = self.root/'accel3/device'
        sys.mkdir(parents=True)
        (sys/'vendor').write_text('0x8086\n')
        (sys/'device').write_text('0x643e\n')
        (sys/'driver').symlink_to(self.root/'intel_vpu')
        (self.root/'intel_vpu').mkdir()
        self.enterContext(patch.object(backends, '_ACCEL', self.root))
        self.enterContext(patch.object(backends, '_INTEL_LIB', self.root))
        self.enterContext(patch.object(backends.os, 'uname')).return_value.machine = 'x86_64'
        self.model = self.root/'qwen3-4b.gguf'
        return runtime_dir, plugin, sys

    def test_which_graphics_use_main_memory(self):
        root = self.root / 'graphics'
        dri, drm, pci = root / 'dri', root / 'drm', root / 'pci'
        dri.mkdir(parents=True)
        self.enterContext(patch.object(backends, '_DRI', dri))
        self.enterContext(patch.object(backends, '_DRM', drm))
        for number, address, files, shared in (
                (128, '0000:03:00.0', dict(vendor='0x1002', mem_info_vram_total='4278190080', mem_info_vram_vendor='samsung'), False),
                (129, '0000:e8:00.0', dict(vendor='0x1002', mem_info_vram_total='536870912'), True),
                (130, '0000:00:02.0', dict(vendor='0x8086'), True),
                (131, '0000:04:00.0', dict(vendor='0x8086'), False),
                (132, '0000:01:00.0', dict(vendor='0x10de'), False),
                (133, '406400000.gpu', {}, True)):
            self.assertFalse(backends.nvidia() and number <= 132)
            node = dri / f'renderD{number}'
            node.touch()
            (drm / node.name).mkdir(parents=True)
            (pci / address).mkdir(parents=True)
            (drm / node.name / 'device').symlink_to(pci / address)
            for name, text in files.items():
                (pci / address / name).write_text(text + '\n')
            device = backends.Device(f'vulkan:{number}', 'GPU', root, (), node=node)
            self.assertEqual(backends.main_memory(device), shared, address)
        self.assertTrue(backends.nvidia())
        self.assertEqual(backends.graphics_memory(), 4278190080)
        self.assertTrue(backends.main_memory(backends.cpu(root)))
        self.assertFalse(backends.main_memory(backends.Device('openvino:0', 'NPU', root, ())))

    def test_hybrid_laptop_orders_igpu_ahead_of_undersized_dgpu(self):
        root = self.root / 'hybrid'
        dri, drm, pci = root / 'dri', root / 'drm', root / 'pci'
        dri.mkdir(parents=True)
        self.enterContext(patch.object(backends, '_DRI', dri))
        self.enterContext(patch.object(backends, '_DRM', drm))
        for number, address, files in (
                (128, '0000:03:00.0', dict(vendor='0x1002', mem_info_vram_total=str(4 << 30), mem_info_vram_vendor='samsung')),
                (129, '0000:e8:00.0', dict(vendor='0x1002', mem_info_vram_total=str(512 << 20)))):
            node = dri / f'renderD{number}'
            node.touch()
            (drm / node.name).mkdir(parents=True)
            (pci / address).mkdir(parents=True)
            (drm / node.name / 'device').symlink_to(pci / address)
            for name, text in files.items():
                (pci / address / name).write_text(text + '\n')
        small = self.root / 'small.gguf'
        small.write_bytes(b'x')
        with patch.object(backends.os, 'sysconf', side_effect=lambda k: (32 << 30) // 4096 if k == 'SC_PHYS_PAGES' else 4096):
            # 2.5 GB model fits inside the 4 GB dGPU -> dGPU first.
            with patch.object(Path, 'stat', autospec=True) as mock_stat:
                def fake_stat(p, *a, **kw):
                    s = os.lstat(p)
                    if p == small:
                        return type('S', (), {'st_size': 2500 << 20, 'st_mode': s.st_mode, 'st_mtime_ns': s.st_mtime_ns})()
                    return s
                mock_stat.side_effect = fake_stat
                self.assertEqual([d.node.name for d in backends.vulkan(self.root, small)], ['renderD128', 'renderD129'])
            # 15 GB model exceeds the 4 GB dGPU -> iGPU using main memory comes first.
            with patch.object(Path, 'stat', autospec=True) as mock_stat:
                def fake_stat(p, *a, **kw):
                    s = os.lstat(p)
                    if p == small:
                        return type('S', (), {'st_size': 15 << 30, 'st_mode': s.st_mode, 'st_mtime_ns': s.st_mtime_ns})()
                    return s
                mock_stat.side_effect = fake_stat
                self.assertEqual([d.node.name for d in backends.vulkan(self.root, small)], ['renderD129', 'renderD128'])

    def test_npu_sandbox_and_profile(self):
        base, plugin, _ = self.intel_fixture()
        device, = backends.intel_npu(base, self.model)
        self.assertEqual(device.node, Path('/dev/accel/accel3'))
        self.assertTrue(device.requires_optimization)
        args = runtime._command(self.model, '/ipc', device)
        self.assertEqual(args.count('--dev-bind'), 1)
        self.assertNotIn('/dev/dri', args)
        i = args.index(str(plugin))
        self.assertEqual(args[i-1:i+2], ['--ro-bind', str(plugin), '/plugin'])
        self.assertEqual(args[args.index('GGML_BACKEND_PATH')+1], '/plugin/libggml-openvino.so')
        self.assertEqual(args[args.index('GGML_OPENVINO_DEVICE')+1], 'NPU')
        self.assertEqual(args[args.index('--device')+1], 'OPENVINO0')
        self.assertNotIn('/plugin', runtime._command(self.model, '/ipc', backends.cpu(base)))

        def profile():
            return runtime._profile(self.model, list(backends.intel_npu(base, self.model)))

        before = profile()
        (plugin/'libggml-openvino.so').write_bytes(b'updated')
        after = profile()
        self.assertNotEqual(before, after)
        (self.root/'libze_intel_npu.so.1').write_bytes(b'updated')
        self.assertNotEqual(after, profile())

    def test_npu_requires_compatible_arch_model_driver_and_package(self):
        base, plugin, sys = self.intel_fixture()

        def candidates():
            return list(backends.intel_npu(base, self.model))

        self.assertEqual(len(candidates()), 1)
        for model in ('gemma3-1b.gguf', 'unknown.gguf'):
            self.assertFalse(list(backends.intel_npu(base, self.root/model)))
        with patch.object(backends.os, 'uname') as uname:
            uname.return_value.machine = 'aarch64'
            self.assertFalse(candidates())
        (sys/'vendor').write_text('0x1002')
        self.assertFalse(candidates())
        (sys/'vendor').write_text('0x8086')
        for path in (sys/'driver', self.root/'libze_intel_npu.so.1',
                     self.root/'libnpu_driver_compiler.so', plugin/'libopenvino_intel_npu_plugin.so'):
            hidden = path.rename(self.root/'absent')
            self.assertFalse(candidates())
            hidden.rename(path)
        self.assertEqual(len(candidates()), 1)

    def test_intel_split_compiler_needs_both_libraries(self):
        base, _, _ = self.intel_fixture()
        (self.root/'libnpu_driver_compiler.so').unlink()
        (self.root/'libopenvino_intel_npu_compiler.so').touch()
        self.assertFalse(list(backends.intel_npu(base, self.model)))
        (self.root/'libopenvino_intel_npu_compiler_loader.so').touch()
        self.assertEqual(len(list(backends.intel_npu(base, self.model))), 1)

    def test_ryzen_discovery_requires_xdna2_engine_and_complete_bundle(self):
        key = 'qwen3-0.6b'
        model = self.root/(key + '.gguf')
        base = self.root/'inference'
        engine = self.root/'inference-ryzen'
        (engine/'xclbins'/'Tiny').mkdir(parents=True)
        (engine/'flm-real').touch(mode=0o700)
        sys = self.root/'accel2/device'
        sys.mkdir(parents=True)
        (sys/'vendor').write_text('0x1022')
        (sys/'device').write_text('0x1502')
        (self.root/'amdxdna').mkdir()
        (sys/'driver').symlink_to(self.root/'amdxdna')
        self.enterContext(patch.object(backends, '_ACCEL', self.root))
        self.enterContext(patch.object(backends.os, 'uname')).return_value.machine = 'x86_64'
        self.enterContext(patch.dict(backends.ryzen.BUNDLES, {key: ('Tiny', 'v1', (('model.q4nx', 2, 'hash'),))}))
        supports = self.enterContext(patch.object(backends, '_has_avx512', return_value=True))
        self.assertFalse(list(backends.ryzen_devices(base, key)))
        (sys/'device').write_text('0x17f0')
        supports.return_value = False
        self.assertFalse(list(backends.ryzen_devices(base, key)))
        supports.return_value = True
        self.assertEqual(len(list(backends.ryzen_devices(base, key))), 1)
        self.assertFalse(list(backends.amd_npu(base, model)))
        payload = next(backends.ryzen.files(self.root, key))[0]
        payload.write_bytes(b'ok')
        device, = backends.amd_npu(base, model)
        self.assertTrue(device.requires_optimization)
        args = runtime._command(model, '/ipc', device)
        self.assertEqual(args.count('--dev-bind'), 1)
        self.assertIn('/dev/accel/accel2', args)
        self.assertIn('/flm/models/Tiny/model.q4nx', args)
        self.assertNotIn('/model.gguf', args)
        self.assertIn('--unshare-all', args)
        payload.unlink()
        payload.symlink_to(self.server)
        self.assertFalse(list(backends.amd_npu(base, model)))

    def test_snapdragon_requires_arm_features_known_firmware_and_matching_drivers(self):
        model = self.root/'qwen3-0.6b.gguf'
        base = self.root/'inference'
        engine = self.root/'inference-snapdragon'
        engine.mkdir()
        (engine/backends.SERVER).touch(mode=0o700)
        for name in ('libggml-hexagon.so.1', 'libggml-opencl.so.1', 'libllama-server-impl.so'):
            (engine/name).touch()
        for version in (73, 75, 79, 81, 85):
            (engine/f'libggml-htp-v{version}.so').touch()
        board = 'Qualcomm Technologies, Inc. Hamoa IoT EVK'
        for name in ('_ARM_LIB', '_TREE', '_DSP', '_DRI', '_DRM'):
            self.enterContext(patch.object(backends, name, self.root))
        arch = self.enterContext(patch.object(backends.os, 'uname')).return_value
        arch.machine = 'aarch64'
        read = backends._read
        features = 'asimdhp fphp asimddp'
        self.enterContext(patch.object(backends, '_read', side_effect=lambda path:
                                      features if str(path) == '/proc/cpuinfo' else read(path)))
        (self.root/'model').write_text(board + '\0')
        (self.root/'compatible').write_text('vendor,board\0qcom,x1e80100\0')
        (self.root/'libOpenCL.so.1').touch()
        (self.root/'libcdsprpc.so.1').touch()
        shell = self.root/backends._DSP_BOARDS[board]/'dsp/cdsp/fastrpc_shell_unsigned_3'
        shell.parent.mkdir(parents=True)

        def candidates(path=model):
            return list(backends.snapdragon(base, path))

        self.assertFalse(candidates())
        shell.touch()
        npu, = candidates()
        self.assertTrue(npu.requires_optimization)
        with patch.object(backends, '_matches_device', return_value=True) as valid:
            self.assertTrue(npu.available())
            valid.side_effect = [True, False]
            self.assertFalse(npu.available())
            self.assertFalse(replace(npu, node=Path('/dev/fastrpc-cdsp-secure')).available())
        args = runtime._command(model, '/ipc', npu)
        self.assertEqual([args[i+1] for i, key in enumerate(args) if key == '--dev-bind'],
                         ['/dev/fastrpc-cdsp', '/dev/dma_heap/system'])
        self.assertIn('GGML_HEXAGON_PROFILE', args)
        self.assertIn('ADSP_LIBRARY_PATH', args)
        self.assertNotIn('OCL_ICD_VENDORS', args)
        self.assertEqual(args[args.index('--device')+1], 'HTP0')
        shell.write_bytes(b'new shell')
        self.assertNotEqual(npu.signature(), candidates()[0].signature())
        for key in ('qwen3-4b', 'smolvlm-500m', 'unknown'):
            self.assertFalse(candidates(self.root/(key + '.gguf')))
        arch.machine = 'x86_64'
        self.assertFalse(candidates())
        arch.machine = 'aarch64'
        features = 'asimdhp fphp'
        self.assertFalse(candidates())
        features += ' asimddp'
        (engine/'libggml-htp-v73.so').unlink()
        self.assertFalse(candidates())
        (engine/'libggml-htp-v73.so').touch()
        (self.root/'model').write_text('Unknown')
        self.assertFalse(candidates())
        (self.root/'libOpenCL_adreno.so.1').touch()
        sys = self.root/'renderD135/device'
        sys.mkdir(parents=True)
        self.assertFalse(candidates())
        (sys/'driver').symlink_to(self.root/'msm')
        (self.root/'msm').mkdir()
        gpu, = candidates()
        self.assertTrue(gpu.requires_optimization)
        args = runtime._command(model, '/ipc', gpu)
        self.assertEqual(args.count('--dev-bind'), 1)
        self.assertIn('OCL_ICD_VENDORS', args)
        self.assertEqual(args[args.index('--device')+1], 'GPUOpenCL')
        self.assertNotIn('/dev/fastrpc-cdsp', args)
        self.assertNotIn('/dev/dma_heap/system', args)
        (self.root/'compatible').write_text('other,board')
        self.assertFalse(candidates())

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
