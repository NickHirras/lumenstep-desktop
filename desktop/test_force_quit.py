# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit tests for Force Quit Applications and Low-Memory Recovery."""
from pathlib import Path
import sys
import unittest
from unittest.mock import MagicMock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv  # noqa: E402

testenv.isolate()

import force_quit as fq  # noqa: E402


class FakeBackend:
    def __init__(self, samples=None, status=None, uid=1000, can_freeze=True, can_cgroup_kill=True):
        self.uid = uid
        self.samples = dict(samples or {})
        self.status = status or fq.MemoryStatus(
            total_bytes=8 * 1024 ** 3,
            available_bytes=2 * 1024 ** 3,
            swap_total_bytes=8 * 1024 ** 3,
            swap_free_bytes=7 * 1024 ** 3,
            psi_some_avg10=0.5,
        )
        self.can_freeze = can_freeze
        self.can_cgroup_kill = can_cgroup_kill
        self.frozen_calls = []
        self.killed_cgroups = []
        self.killed_pids = []
        self.verify_overrides = {}

    def memory_status(self):
        return self.status

    def open_psi_fd(self):
        return None

    def sample_processes(self):
        return dict(self.samples)

    def verify_pid(self, pid, expected_starttime):
        if pid in self.verify_overrides:
            return self.verify_overrides[pid] == expected_starttime
        proc = self.samples.get(pid)
        return proc is not None and proc.starttime == expected_starttime

    def cgroup_fs_path(self, scope_rel):
        return '/sys/fs/cgroup' + scope_rel if scope_rel.startswith('/') else ''

    def set_cgroup_freeze(self, cgroup_path, frozen):
        self.frozen_calls.append((cgroup_path, frozen))
        return self.can_freeze

    def kill_cgroup(self, cgroup_path):
        self.killed_cgroups.append(cgroup_path)
        if not self.can_cgroup_kill:
            return False
        # Remove processes belonging to that cgroup from samples.
        rel = cgroup_path.replace('/sys/fs/cgroup', '', 1)
        for pid in [p for p, s in self.samples.items() if s.cgroup_rel.startswith(rel)]:
            self.samples.pop(pid, None)
        return True

    def kill_pid(self, pid):
        self.killed_pids.append(pid)
        return self.samples.pop(pid, None) is not None


class FakeResolver:
    def display_name(self, app_id, title='', instance=''):
        mapping = {
            'firefox_firefox': 'Firefox',
            'google-chrome': 'Google Chrome',
            'LumenEditor': 'Editor',
        }
        return mapping.get(app_id, app_id or title)


class TestForceQuitParsing(unittest.TestCase):
    def test_parse_proc_stat_handles_spaces_and_parens(self):
        line = '4210 (Web Content (1)) S 4200 4200 4200 0 -1 4194304 10 0 0 0 5 2 0 0 20 0 12 0 987654 123456789 51200 18446744073709551615'
        parsed = fq.parse_proc_stat(line)
        self.assertEqual(parsed, ('Web Content (1)', 4200, 987654, 51200))

    def test_parse_meminfo_and_critical_threshold(self):
        meminfo = '\n'.join([
            'MemTotal:        8000000 kB',
            'MemFree:          100000 kB',
            'MemAvailable:     350000 kB',
            'SwapTotal:       8000000 kB',
            'SwapFree:        4000000 kB',
        ])
        psi = 'some avg10=22.40 avg60=12.10 avg300=4.00 total=123456\nfull avg10=10.00 avg60=5.00 avg300=1.00 total=123\n'
        avg10 = fq.parse_psi_some_avg10(psi)
        self.assertAlmostEqual(avg10, 22.40)
        status = fq.parse_meminfo(meminfo, avg10)
        self.assertTrue(fq.is_critical_memory(status))
        self.assertIn('% used', status.summary_text())

        calm = fq.parse_meminfo(meminfo, 2.0)
        self.assertFalse(fq.is_critical_memory(calm))

    def test_isolated_user_scope_excludes_session_scopes(self):
        self.assertIsNone(fq.isolated_user_scope('/user.slice/user-1000.slice/session-3.scope', 1000))
        self.assertIsNone(fq.isolated_user_scope('/user.slice/user-1000.slice/user@1000.service/session.slice/dbus.service', 1000))
        self.assertIsNone(fq.isolated_user_scope('/user.slice/user-1000.slice/user@1000.service/init.scope', 1000))
        self.assertEqual(
            fq.isolated_user_scope('/user.slice/user-1000.slice/user@1000.service/app.slice/snap.firefox.firefox-123.scope', 1000),
            ('/user.slice/user-1000.slice/user@1000.service/app.slice/snap.firefox.firefox-123.scope', 'snap.firefox.firefox-123.scope'),
        )
        self.assertEqual(
            fq.isolated_user_scope('/user.slice/user-1000.slice/user@1000.service/user.slice/libpod-abc.scope/container', 1000),
            ('/user.slice/user-1000.slice/user@1000.service/user.slice/libpod-abc.scope', 'libpod-abc.scope'),
        )


class TestForceQuitGroupingAndSafety(unittest.TestCase):
    def _build_samples(self):
        mb = 1024 * 1024
        return {
            # Protected shell/compositor/session daemons
            100: fq.ProcessSample(100, 1, 10, 'labwc-native', '/usr/lib/lumenstep/opt/lumen/labwc-native', 80 * mb, '/user.slice/user-1000.slice/session-3.scope'),
            101: fq.ProcessSample(101, 100, 11, 'LumenShell', '/usr/lib/lumenstep/opt/LumenShell.app/LumenShell', 90 * mb, '/user.slice/user-1000.slice/session-3.scope'),
            102: fq.ProcessSample(102, 100, 12, 'python3', '/usr/bin/python3 /usr/lib/lumenstep/desktop/shell.py', 70 * mb, '/user.slice/user-1000.slice/session-3.scope'),
            103: fq.ProcessSample(103, 1, 13, 'pipewire', '/usr/bin/pipewire', 40 * mb, '/user.slice/user-1000.slice/user@1000.service/session.slice/pipewire.service'),
            # Firefox scope (2 processes totaling 900 MB)
            200: fq.ProcessSample(200, 1, 20, 'firefox', '/snap/firefox/firefox', 500 * mb, '/user.slice/user-1000.slice/user@1000.service/app.slice/snap.firefox.firefox-1.scope'),
            201: fq.ProcessSample(201, 200, 21, 'Web Content', '/snap/firefox/firefox -contentproc', 400 * mb, '/user.slice/user-1000.slice/user@1000.service/app.slice/snap.firefox.firefox-1.scope'),
            # Hung Editor in session scope (120 MB)
            300: fq.ProcessSample(300, 102, 30, 'LumenEditor', '/opt/LumenEditor.app/LumenEditor', 120 * mb, '/user.slice/user-1000.slice/session-3.scope'),
            # Heavy headless podman container (1.8 GB)
            400: fq.ProcessSample(400, 1, 40, 'ffmpeg', 'ffmpeg -i in.mp4 out.mp4', 1800 * mb, '/user.slice/user-1000.slice/user@1000.service/user.slice/libpod-deadbeef.scope/container'),
            # Small headless scope (20 MB, below threshold)
            500: fq.ProcessSample(500, 1, 50, 'sleep', 'sleep 999', 20 * mb, '/user.slice/user-1000.slice/user@1000.service/app.slice/tiny-1.scope'),
        }

    def test_collect_groups_sorts_and_excludes_protected(self):
        samples = self._build_samples()
        windows = [
            {'pid': 101, 'app_id': 'LumenShell', 'title': 'Shell', 'unresponsive': False},
            {'pid': 200, 'app_id': 'firefox_firefox', 'title': 'Docs', 'unresponsive': False},
            {'pid': 300, 'app_id': 'LumenEditor', 'title': 'Notes.md', 'unresponsive': True},
        ]
        entries = fq.collect_force_quit_entries(
            samples,
            windows,
            FakeResolver(),
            uid=1000,
            self_pid=102,
            paused_cgroups=set(),
            cgroup_path_fn=lambda rel: '/sys/fs/cgroup' + rel,
        )
        names = [e.name for e in entries]
        # Hung Editor comes first, then Container (1800 MB), then Firefox (900 MB); protected and tiny excluded.
        self.assertEqual(names, ['Editor', 'Container (ffmpeg)', 'Firefox'])
        self.assertTrue(entries[0].unresponsive)
        self.assertEqual(entries[1].rss_bytes, 1800 * 1024 * 1024)
        self.assertEqual(entries[2].rss_bytes, 900 * 1024 * 1024)
        self.assertEqual(entries[2].process_count, 2)

    def test_low_memory_pauses_top_isolated_hog_and_unfreezes_on_close(self):
        samples = self._build_samples()
        backend = FakeBackend(samples=samples)
        desktop = MagicMock()
        desktop.switcher.live_windows = [
            {'pid': 200, 'app_id': 'firefox_firefox', 'title': 'Docs', 'unresponsive': False},
        ]
        desktop.switcher.resolver = FakeResolver()
        desktop.notifications.locked = False
        desktop._was_locked = False

        now = [100.0]
        ctrl = fq.ForceQuitController(desktop, backend=backend, test_mode=True, clock=lambda: now[0])
        ctrl.show_low_memory()

        self.assertTrue(ctrl.visible)
        self.assertEqual(ctrl.mode, 'low_memory')
        expected_cg = '/sys/fs/cgroup/user.slice/user-1000.slice/user@1000.service/user.slice/libpod-deadbeef.scope'
        self.assertIn(expected_cg, ctrl.paused_cgroups)
        self.assertEqual(backend.frozen_calls, [(expected_cg, True)])
        self.assertTrue(ctrl.entries[0].paused)

        ctrl.hide()
        self.assertFalse(ctrl.visible)
        self.assertEqual(ctrl.paused_cgroups, set())
        self.assertEqual(backend.frozen_calls[-1], (expected_cg, False))

    def test_two_step_confirmation_and_pid_starttime_revalidation(self):
        samples = self._build_samples()
        backend = FakeBackend(samples=samples, can_cgroup_kill=False)
        desktop = MagicMock()
        desktop.switcher.live_windows = [
            {'pid': 300, 'app_id': 'LumenEditor', 'title': 'Notes.md', 'unresponsive': True},
            {'pid': 200, 'app_id': 'firefox_firefox', 'title': 'Docs', 'unresponsive': False},
        ]
        desktop.switcher.resolver = FakeResolver()

        ctrl = fq.ForceQuitController(desktop, backend=backend, test_mode=True)
        ctrl.show_manual()
        self.assertIsNone(ctrl.confirm_target)

        # Request confirmation on Editor (index 0); nothing killed yet!
        ctrl.handle_action('request_kill', 0)
        self.assertIsNotNone(ctrl.confirm_target)
        self.assertEqual(ctrl.confirm_target.name, 'Editor')
        self.assertEqual(backend.killed_pids, [])

        # Cancel returns to list without killing.
        ctrl.handle_action('cancel')
        self.assertIsNone(ctrl.confirm_target)
        self.assertTrue(ctrl.visible)
        self.assertEqual(backend.killed_pids, [])

        # Simulate PID 300 being recycled with a different starttime before confirm: must NOT kill!
        ctrl.handle_action('request_kill', 0)
        backend.verify_overrides[300] = 999999
        ctrl.handle_action('confirm_kill')
        self.assertEqual(backend.killed_pids, [])
        self.assertIn('already closed', ctrl.status_text)

        # Now confirm killing Firefox (valid PIDs 200, 201).
        firefox_idx = next(i for i, e in enumerate(ctrl.entries) if e.name == 'Firefox')
        ctrl.handle_action('request_kill', firefox_idx)
        ctrl.handle_action('confirm_kill')
        self.assertEqual(set(backend.killed_pids), {200, 201})
        self.assertIn('Force quit Firefox', ctrl.status_text)
        self.assertNotIn('Firefox', [e.name for e in ctrl.entries])
        ctrl.shutdown()

    def test_cgroup_kill_used_for_isolated_scope_and_unfreezes(self):
        samples = self._build_samples()
        backend = FakeBackend(samples=samples, can_cgroup_kill=True)
        desktop = MagicMock()
        desktop.switcher.live_windows = []
        desktop.switcher.resolver = FakeResolver()
        desktop.notifications.locked = False
        desktop._was_locked = False

        ctrl = fq.ForceQuitController(desktop, backend=backend, test_mode=True)
        ctrl.show_low_memory()
        self.assertEqual(ctrl.entries[0].name, 'Container (ffmpeg)')
        ctrl.handle_action('request_kill', 0)
        ctrl.handle_action('confirm_kill')

        expected_cg = '/sys/fs/cgroup/user.slice/user-1000.slice/user@1000.service/user.slice/libpod-deadbeef.scope'
        self.assertEqual(backend.killed_cgroups, [expected_cg])
        self.assertEqual(ctrl.paused_cgroups, set())
        self.assertIn('Force quit Container (ffmpeg)', ctrl.status_text)
        ctrl.shutdown()

    def test_low_memory_suppressed_while_locked(self):
        samples = self._build_samples()
        backend = FakeBackend(samples=samples)
        desktop = MagicMock()
        desktop.switcher.live_windows = []
        desktop.switcher.resolver = FakeResolver()
        desktop.notifications.locked = True
        desktop._was_locked = True

        ctrl = fq.ForceQuitController(desktop, backend=backend, test_mode=True)
        ctrl.show_low_memory()
        self.assertFalse(ctrl.visible)
        self.assertEqual(backend.frozen_calls, [])
        ctrl.shutdown()


if __name__ == '__main__':
    unittest.main()
