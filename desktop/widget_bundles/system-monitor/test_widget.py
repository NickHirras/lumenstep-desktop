# SPDX-License-Identifier: GPL-2.0-or-later
"""Bundle tests for System Monitor."""
from __future__ import annotations

import ast
import json
from pathlib import Path
import sys
import tempfile
import threading
import unittest

BUNDLE_DIR = Path(__file__).resolve().parent
DESKTOP_DIR = BUNDLE_DIR.parents[1]
if str(DESKTOP_DIR) not in sys.path:
    sys.path.insert(0, str(DESKTOP_DIR))

import testenv  # noqa: E402
testenv.isolate()

import widgets  # noqa: E402


class _FakeBroker:
    is_preview = False


class _FakePreviewBroker:
    is_preview = True


class SystemMonitorBundleTest(unittest.TestCase):
    def setUp(self) -> None:
        self.manifest = json.loads((BUNDLE_DIR / 'widget.json').read_text(encoding='utf-8'))
        self.plugin = widgets.PLUGIN_REGISTRY.get('system-monitor')
        self.assertIsNotNone(self.plugin)
        self.assertIsNotNone(self.plugin.module)

    def test_registration_and_manifest_contract(self) -> None:
        self.assertEqual(self.manifest['id'], 'system-monitor')
        self.assertEqual(self.manifest['category'], 'system_media')
        self.assertEqual(self.manifest['order'], 11)
        self.assertEqual(self.manifest['preferred_size'], 'wide')
        self.assertEqual(self.manifest['sizes'], ['small', 'medium', 'large', 'wide'])
        self.assertEqual(self.manifest['source'], {'type': 'monitor.system'})
        self.assertEqual(self.manifest['refresh']['mode'], 'polled')
        self.assertGreaterEqual(self.manifest['refresh']['interval_seconds'], widgets.POLLED_SECONDS_MIN)
        self.assertEqual(self.plugin.source_types, ('monitor.system',))
        self.assertEqual(self.plugin.action_prefixes, ('sysmon.',))
        self.assertFalse(self.plugin.private_source)

        # Ensure zero collision with legacy system-telemetry / disk-instrument sources.
        self.assertNotIn('system.telemetry', self.plugin.source_types)
        self.assertNotIn('system.disk', self.plugin.source_types)

    def test_16_cell_validation_and_all_pages(self) -> None:
        res = widgets.validate_widget_bundle(self.manifest)
        self.assertTrue(res['valid'], res.get('errors'))
        self.assertEqual(res['cell_count'], 16)
        self.assertLess(res['elapsed_ms'], 100.0)
        for sz in ('small', 'medium', 'large', 'wide'):
            for page_idx in range(3):
                solved = widgets.solve_widget_layout(
                    self.manifest, sz, self.manifest['sample'], state={'page': page_idx},
                )
                self.assertEqual(solved['errors'], [], f'{sz} page {page_idx}: {solved["errors"]}')

    def test_adaptive_polled_and_paused_refresh_policy(self) -> None:
        mod = self.plugin.module
        pol_live = mod.refresh_policy({'live_monitoring': 'on'}, {})
        self.assertEqual(pol_live['mode'], 'polled')
        self.assertEqual(pol_live['effective_mode'], 'polled')
        self.assertGreaterEqual(pol_live['interval_seconds'], widgets.POLLED_SECONDS_MIN)
        self.assertEqual(pol_live['interval_seconds'], 15)
        self.assertEqual(pol_live['coalesce_seconds'], 15)

        pol_paused = mod.refresh_policy({'live_monitoring': 'on'}, {'live': False})
        self.assertEqual(pol_paused['mode'], 'event')
        self.assertEqual(pol_paused['effective_mode'], 'event')

        pol_setting_off = mod.refresh_policy({'live_monitoring': 'off'}, {})
        self.assertEqual(pol_setting_off['mode'], 'event')
        self.assertEqual(pol_setting_off['effective_mode'], 'event')

    def test_synthetic_proc_and_sys_parsers(self) -> None:
        mod = self.plugin.module
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            stat = root / 'stat'
            loadavg = root / 'loadavg'
            meminfo = root / 'meminfo'
            drm = root / 'drm'
            gpu_file = drm / 'card1' / 'device' / 'gpu_busy_percent'
            gpu_file.parent.mkdir(parents=True)
            diskstats = root / 'diskstats'
            netdev = root / 'net_dev'

            # CPU delta: total delta = 100, idle+iowait delta = 25 -> 75% busy.
            stat.write_text('cpu  100 0 50 300 50 0 0 0 0 0\ncpu0 50 0 25 150 25 0 0 0 0 0\n', encoding='utf-8')
            loadavg.write_text('2.00 1.50 1.00 1/200 1234\n', encoding='utf-8')
            first_cpu, prev_cpu, cpu_live = mod.read_cpu_sample(
                None, stat_path=stat, loadavg_path=loadavg, cpu_count=8,
            )
            self.assertTrue(cpu_live)
            self.assertAlmostEqual(first_cpu, 0.25, places=3)
            self.assertIsNotNone(prev_cpu)

            stat.write_text('cpu  150 0 75 320 55 0 0 0 0 0\ncpu0 75 0 38 160 27 0 0 0 0 0\n', encoding='utf-8')
            second_cpu, prev_cpu2, cpu_live2 = mod.read_cpu_sample(
                prev_cpu, stat_path=stat, loadavg_path=loadavg, cpu_count=8,
            )
            self.assertTrue(cpu_live2)
            self.assertAlmostEqual(second_cpu, 0.75, places=3)
            self.assertEqual(prev_cpu2['total'], 600)

            # RAM: 16 GiB total, 4 GiB available -> 75% used.
            total_kb = 16 * 1024 * 1024
            avail_kb = 4 * 1024 * 1024
            meminfo.write_text(f'MemTotal:       {total_kb} kB\nMemAvailable:    {avail_kb} kB\n', encoding='utf-8')
            ram_frac, ram_used, ram_total, ram_live = mod.read_ram_sample(meminfo_path=meminfo)
            self.assertTrue(ram_live)
            self.assertAlmostEqual(ram_frac, 0.75, places=3)
            self.assertAlmostEqual(ram_used, 12.0, places=2)
            self.assertAlmostEqual(ram_total, 16.0, places=2)

            # GPU busy percent: 63%.
            gpu_file.write_text('63\n', encoding='utf-8')
            gpu_frac, gpu_live = mod.read_gpu_sample(drm_dir=drm)
            self.assertTrue(gpu_live)
            self.assertAlmostEqual(gpu_frac, 0.63, places=3)

            # Disk I/O: ignore loop0 & nvme0n1p1, count whole disk nvme0n1.
            # 1 MiB = 2048 sectors of 512 bytes. Over 2s: +40960 read (20 MiB -> 10 MB/s), +20480 write (10 MiB -> 5 MB/s).
            diskstats.write_text(
                '   7       0 loop0 0 0 9999 0 0 0 9999 0 0 0 0 0 0 0\n'
                ' 259       0 nvme0n1 10 0 1000 0 10 0 2000 0 0 0 0 0 0 0\n'
                ' 259       1 nvme0n1p1 10 0 1000 0 10 0 2000 0 0 0 0 0 0 0\n',
                encoding='utf-8',
            )
            r0, w0, prev_disk, disk_live0 = mod.read_disk_sample(None, diskstats_path=diskstats, now_ts=100.0)
            self.assertTrue(disk_live0)
            self.assertEqual((r0, w0), (0.0, 0.0))

            diskstats.write_text(
                '   7       0 loop0 0 0 99999 0 0 0 99999 0 0 0 0 0 0 0\n'
                ' 259       0 nvme0n1 10 0 41960 0 10 0 22480 0 0 0 0 0 0 0\n'
                ' 259       1 nvme0n1p1 10 0 41960 0 10 0 22480 0 0 0 0 0 0 0\n',
                encoding='utf-8',
            )
            r1, w1, _prev_disk2, disk_live1 = mod.read_disk_sample(prev_disk, diskstats_path=diskstats, now_ts=102.0)
            self.assertTrue(disk_live1)
            self.assertAlmostEqual(r1, 10.0, places=3)
            self.assertAlmostEqual(w1, 5.0, places=3)

            # Network: ignore loopback lo, count wlan0.
            # Over 2s: +6 MiB rx (3 MB/s), +2 MiB tx (1 MB/s).
            netdev.write_text(
                'Inter-|   Receive                                                |  Transmit\n'
                ' face |bytes    packets errs drop fifo frame compressed multicast|bytes    packets errs drop fifo colls carrier compressed\n'
                '    lo: 99999999 0 0 0 0 0 0 0 99999999 0 0 0 0 0 0 0\n'
                ' wlan0: 1000000 0 0 0 0 0 0 0 500000 0 0 0 0 0 0 0\n',
                encoding='utf-8',
            )
            rx0, tx0, prev_net, net_live0 = mod.read_net_sample(None, net_dev_path=netdev, now_ts=200.0)
            self.assertTrue(net_live0)
            self.assertEqual((rx0, tx0), (0.0, 0.0))

            netdev.write_text(
                'Inter-|   Receive                                                |  Transmit\n'
                ' face |bytes    packets errs drop fifo frame compressed multicast|bytes    packets errs drop fifo colls carrier compressed\n'
                '    lo: 199999999 0 0 0 0 0 0 0 199999999 0 0 0 0 0 0 0\n'
                f' wlan0: {1000000 + 6 * 1024 * 1024} 0 0 0 0 0 0 0 {500000 + 2 * 1024 * 1024} 0 0 0 0 0 0 0\n',
                encoding='utf-8',
            )
            rx1, tx1, _prev_net2, net_live1 = mod.read_net_sample(prev_net, net_dev_path=netdev, now_ts=202.0)
            self.assertTrue(net_live1)
            self.assertAlmostEqual(rx1, 3.0, places=3)
            self.assertAlmostEqual(tx1, 1.0, places=3)

    def test_missing_files_fallback_to_deterministic_mock(self) -> None:
        mod = self.plugin.module
        missing = Path('/nonexistent-lumen-sysmon-test-dir')
        cpu_f, prev_cpu, cpu_live = mod.read_cpu_sample(
            None, stat_path=missing / 'stat', loadavg_path=missing / 'loadavg',
        )
        self.assertFalse(cpu_live)
        self.assertIsNone(prev_cpu)
        self.assertAlmostEqual(cpu_f, mod.MOCK_CPU_HISTORY[-1] / 100.0, places=3)

        ram_f, ram_used, ram_total, ram_live = mod.read_ram_sample(meminfo_path=missing / 'meminfo')
        self.assertFalse(ram_live)
        self.assertAlmostEqual(ram_f, mod.MOCK_RAM_HISTORY[-1] / 100.0, places=3)
        self.assertGreater(ram_total, ram_used)

        gpu_f, gpu_live = mod.read_gpu_sample(drm_dir=missing / 'drm')
        self.assertFalse(gpu_live)
        self.assertAlmostEqual(gpu_f, mod.MOCK_GPU_HISTORY[-1] / 100.0, places=3)

        dr, dw, prev_d, d_live = mod.read_disk_sample(None, diskstats_path=missing / 'diskstats')
        self.assertFalse(d_live)
        self.assertIsNone(prev_d)
        self.assertEqual((dr, dw), (mod.MOCK_DISK_READ_MBS, mod.MOCK_DISK_WRITE_MBS))

        rx, tx, prev_n, n_live = mod.read_net_sample(None, net_dev_path=missing / 'net_dev')
        self.assertFalse(n_live)
        self.assertIsNone(prev_n)
        self.assertEqual((rx, tx), (mod.MOCK_NET_RX_MBS, mod.MOCK_NET_TX_MBS))

    def test_bounded_history_reset_toggle_and_preview_safety(self) -> None:
        mod = self.plugin.module
        # Preview modes must return mock curves without mutating state.
        for broker, st in ((None, {}), (_FakePreviewBroker(), {}), (_FakeBroker(), {'_preview': True})):
            data = mod.resolve(broker, {'history_samples': '16'}, st)
            self.assertEqual(data['status_label'], 'Sample · 15s')
            self.assertEqual(len(data['cpu_history']), 16)
            self.assertNotIn('prev_cpu', st)

        # Oversized histories must be capped at 16 samples.
        state: dict[str, object] = {
            'cpu_history': list(range(50)),
            'ram_history': list(range(50)),
            'gpu_history': list(range(50)),
            'disk_history': list(range(50)),
            'net_history': list(range(50)),
        }
        for _ in range(5):
            data = mod.resolve(_FakeBroker(), {'history_samples': '16'}, state)
            self.assertLessEqual(len(data['cpu_history']), 16)
            self.assertEqual(len(state['cpu_history']), 16)
            self.assertEqual(len(state['ram_history']), 16)
            self.assertEqual(len(state['gpu_history']), 16)
            self.assertEqual(len(state['disk_history']), 16)
            self.assertEqual(len(state['net_history']), 16)

        # Smaller display window setting slices view output cleanly without growing state.
        data8 = mod.resolve(_FakeBroker(), {'history_samples': '8'}, state)
        self.assertEqual(len(data8['cpu_history']), 8)

        # Broker integration: toggle_live updates refresh policy and reset clears histories.
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            broker = widgets.WidgetBroker(
                widgets_dir=root / 'widgets', runtime_dir=root / 'run', personal=False,
            )
            try:
                inst = broker.install_widget(self.manifest, size='wide', visibility='both')
                self.assertTrue(inst['ok'], inst)
                wid = inst['widget_id']
                self.assertEqual(
                    broker.effective_refresh_policy(broker._placed[wid])['effective_mode'], 'polled',
                )

                pause_res = broker.perform_widget_action(wid, 'sysmon.toggle_live', {})
                self.assertTrue(pause_res['ok'])
                self.assertFalse(pause_res['live'])
                self.assertEqual(
                    broker.effective_refresh_policy(broker._placed[wid])['effective_mode'], 'event',
                )

                # Reset while paused leaves histories empty until live resumes.
                reset_res = broker.perform_widget_action(wid, 'sysmon.reset_history', {})
                self.assertTrue(reset_res['ok'])
                self.assertEqual(broker._placed[wid].state['cpu_history'], [])
                self.assertNotIn('prev_cpu', broker._placed[wid].state)
                self.assertNotIn('prev_disk', broker._placed[wid].state)
                self.assertNotIn('prev_net', broker._placed[wid].state)

                resume_res = broker.perform_widget_action(wid, 'sysmon.toggle_live', {})
                self.assertTrue(resume_res['ok'])
                self.assertTrue(resume_res['live'])
                self.assertEqual(
                    broker.effective_refresh_policy(broker._placed[wid])['effective_mode'], 'polled',
                )
                self.assertEqual(len(broker._placed[wid].state['cpu_history']), 1)

                lock_snap = broker.snapshot_for_lock_screen()
                self.assertEqual([c['widget_id'] for c in lock_snap['widgets']], [wid])
            finally:
                broker.shutdown()

    def test_zero_background_threads_or_timers(self) -> None:
        source = (BUNDLE_DIR / 'plugin.py').read_text(encoding='utf-8')
        tree = ast.parse(source)
        forbidden_imports = {'threading', 'subprocess', 'concurrent', 'asyncio'}
        for node in ast.walk(tree):
            if isinstance(node, ast.Import):
                for alias in node.names:
                    self.assertNotIn(alias.name.split('.')[0], forbidden_imports)
            elif isinstance(node, ast.ImportFrom) and node.module:
                self.assertNotIn(node.module.split('.')[0], forbidden_imports)
            elif isinstance(node, ast.Attribute):
                self.assertNotIn(node.attr, {'sleep', 'timeout_add', 'timeout_add_seconds', 'Timer', 'Thread'})

        before = threading.active_count()
        state: dict[str, object] = {}
        self.plugin.module.resolve(_FakeBroker(), {}, state)
        after = threading.active_count()
        self.assertEqual(before, after)


if __name__ == '__main__':
    unittest.main()
