# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise Linux sampling with disposable procfs and sysfs fixtures."""

from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import testenv
testenv.isolate()
import local_metrics as metrics


class MemorySpeed(unittest.TestCase):
    def test_measures_a_plausible_rate(self):
        self.assertTrue(.1 < metrics.memory_speed(threads=2, size=1 << 22, seconds=.02, rounds=2) < 10_000)


class LocalMetricsTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.proc = self.root / 'proc'
        self.powercap = self.root / 'powercap'
        self.drm = self.root / 'drm'
        self.enterContext(patch.multiple(metrics, _PROC=self.proc, _POWERCAP=self.powercap,
                                         _DRM=self.drm, _PAGE_SIZE=4096))

    def write(self, path, value):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(str(value), encoding='ascii')

    def process(self, pid, ppid, pages, start, state='S'):
        fields = [state, str(ppid), *(['0'] * 17), str(start), '0', str(pages)]
        directory = self.proc / str(pid)
        self.write(directory / 'stat', f"{pid} (name with ) parens) {' '.join(fields)}")
        return directory

    def drm_fd(self, process, fd, client, memory, device='0000:03:00.0'):
        self.write(process / 'fdinfo' / str(fd),
                   f'drm-driver: amdgpu\ndrm-client-id: {client}\ndrm-pdev: {device}\n{memory}')

    def zone(self, dirname, name, value, limit=100_000_000_000):
        zone = self.powercap / dirname
        self.write(zone / 'name', name)
        self.write(zone / 'max_energy_range_uj', limit)
        self.write(zone / 'energy_uj', value)
        return zone

    def snapshot(self, seconds):
        start = seconds * 10 ** 9
        with patch.object(metrics.time, 'clock_gettime_ns', side_effect=[start, start + 1_000]):
            return metrics.energy()

    def test_tree_and_gpu_clients_are_counted_once(self):
        root = self.process(100, 50, 256, 10)
        child = self.process(101, 100, 512, 11)
        grandchild = self.process(103, 101, 256, 15)
        unrelated = self.process(999, 1, 9000, 11)
        self.process(104, 101, 9000, 8)  # Older than its purported parent.
        self.write(root / 'task/100/children', '101 102 999')
        self.write(root / 'task/110/children', '101')
        self.write(child / 'task/111/children', '103 104')
        self.drm_fd(root, 3, 7, 'drm-resident-vram: 2 MiB\ndrm-memory-vram: 2048 KiB')
        self.drm_fd(child, 4, 7, 'drm-memory-vram: 2048 KiB')
        self.drm_fd(child, 5, 8, 'drm-resident-vram: 1048576')
        self.drm_fd(grandchild, 3, 7, 'drm-memory-vram: 512 KiB', device='0000:04:00.0')
        self.drm_fd(grandchild, 4, 9, 'drm-resident-vram: 123 MB')
        self.drm_fd(grandchild, 5, 10, 'drm-total-vram: 42 MiB')
        self.drm_fd(unrelated, 4, 1, 'drm-resident-vram: 100 MiB')
        self.assertEqual(metrics.memory(100), {'ram_mib': 4.0, 'vram_mib': 3.5})

    def test_reported_overlap_omits_vram_for_multiple_clients(self):
        worker = self.process(100, 50, 256, 10)
        self.drm_fd(worker, 3, 7, 'drm-resident-vram: 2 MiB\ndrm-shared-vram: 1 MiB')
        self.assertEqual(metrics.memory(100), {'ram_mib': 1.0, 'vram_mib': 2.0})
        self.drm_fd(worker, 4, 8, 'drm-resident-vram: 1 MiB\ndrm-shared-vram: 1 MiB')
        self.assertEqual(metrics.memory(100), {'ram_mib': 1.0})

    def test_missing_metrics_and_measured_zero(self):
        worker = self.process(100, 50, 0, 10)
        with patch.object(Path, 'iterdir', side_effect=PermissionError):
            self.assertEqual(metrics.memory(100), {'ram_mib': 0.0})
        self.drm_fd(worker, 3, 7, 'drm-memory-vram: 0 KiB')
        self.assertEqual(metrics.memory(100), {'ram_mib': 0.0, 'vram_mib': 0.0})
        self.process(100, 50, 0, 10, state='Z')
        self.assertEqual(metrics.memory(100), {})
        self.assertEqual(metrics.memory(-1), {})
        self.assertEqual(metrics.memory(999), {})

    def test_root_replaced_during_sample(self):
        self.process(100, 50, 256, 10)
        read = metrics._process

        def read_with_replacement(directory):
            sample = read(directory)
            self.process(100, 50, 999, 20)
            return sample

        with patch.object(metrics, '_process', side_effect=read_with_replacement):
            self.assertEqual(metrics.memory(100), {})

    def test_package_delta_ignores_subzones_and_same_counter_alias(self):
        first = self.zone('intel-rapl:0', 'package-0', 5_000_000)
        second = self.zone('intel-rapl:1', 'package-1', 7_000_000)
        self.zone('intel-rapl:0:0', 'core', 6_000_000)
        self.zone('intel-rapl:2', 'psys', 99_000_000)
        (self.powercap / 'alias:0').symlink_to(first, target_is_directory=True)
        before = self.snapshot(0)
        self.write(first / 'energy_uj', 6_000_000)
        self.write(second / 'energy_uj', 9_000_000)
        after = self.snapshot(1)
        self.assertEqual(metrics.joules(before, after), 3.0)
        self.assertEqual(metrics.joules(after, self.snapshot(2)), 0.0)
        self.assertIsNone(metrics.joules(after, before))

    def test_ambiguous_energy_is_unavailable(self):
        zone = self.zone('intel-rapl:0', 'package-0', 5_000_000)
        before = self.snapshot(0)
        self.write(zone / 'energy_uj', 4_999_999)
        self.assertIsNone(metrics.joules(before, self.snapshot(1)))  # Reset or wrap.
        self.write(zone / 'energy_uj', 5_000_001)
        self.assertIsNone(metrics.joules(before, self.snapshot(11)))  # Possible full wrap.
        self.write(zone / 'max_energy_range_uj', 99_000_000_000)
        self.assertIsNone(metrics.joules(before, self.snapshot(1)))
        self.write(zone / 'max_energy_range_uj', 100_000_000_000)
        (zone / 'energy_uj').chmod(0o444)
        self.assertIsNone(metrics.joules(before, self.snapshot(1)))
        self.zone('intel-rapl-mmio:0', 'package-0', 90_000_000)
        self.assertIsNone(self.snapshot(1))  # Distinct counters for the same package.

    def test_powercap_permissions_and_missing_counters(self):
        self.assertIsNone(self.snapshot(0))
        zone = self.zone('intel-rapl:0', 'package-0', 5_000_000)
        before = self.snapshot(0)
        self.zone('intel-rapl:1', 'package-1', 7_000_000)
        self.assertIsNone(metrics.joules(before, self.snapshot(1)))
        real_open = Path.open

        def deny_counter(path, *args, **kwargs):
            if path == zone / 'energy_uj':
                raise PermissionError
            return real_open(path, *args, **kwargs)

        with patch.object(Path, 'open', deny_counter):
            self.assertIsNone(metrics.joules(before, self.snapshot(1)))
        self.write(zone / 'energy_uj', 'invalid')
        self.assertIsNone(self.snapshot(1))

    def test_gpu_busy_reads_only_active_render_device(self):
        node = Path('/dev/dri/renderD128')
        device = self.drm / node.name / 'device'
        status = device / 'power/runtime_status'
        busy = device / 'gpu_busy_percent'
        self.write(busy, 47)
        self.assertIsNone(metrics.gpu_busy(node))
        self.write(status, 'suspended')
        read_text = Path.read_text

        def status_only(path, *args, **kwargs):
            self.assertEqual(path, status)
            return read_text(path, *args, **kwargs)

        with patch.object(Path, 'read_text', status_only):
            self.assertIsNone(metrics.gpu_busy(node))
        self.write(status, 'active')
        self.assertEqual(metrics.gpu_busy(node), 47)
        self.write(busy, 0)
        self.assertEqual(metrics.gpu_busy(node), 0)
        self.write(busy, 101)
        self.assertIsNone(metrics.gpu_busy(node))
        self.assertIsNone(metrics.gpu_busy(Path('/dev/dri/card0')))
        self.assertIsNone(metrics.gpu_busy(None))

    def test_gpu_busy_drops_a_power_state_transition(self):
        with patch.object(Path, 'read_text', side_effect=['active', '48', 'suspending']):
            self.assertIsNone(metrics.gpu_busy(Path('/dev/dri/renderD128')))


if __name__ == '__main__':
    unittest.main()
