# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit and headless GTK3/labwc integration tests for desktop/displays.py."""
from __future__ import annotations

from contextlib import nullcontext
import json
import os
from pathlib import Path
import signal
import stat
import subprocess
import sys
import tempfile
import time
from types import SimpleNamespace
import unittest
from unittest import mock

# Ensure `desktop/` is importable whether run from repo root or desktop/
DESKTOP_DIR = Path(__file__).resolve().parent
if str(DESKTOP_DIR) not in sys.path:
    sys.path.insert(0, str(DESKTOP_DIR))

import displays as D


SAMPLE_REAL_JSON = json.dumps([
    {
        'name': 'DP-1',
        'description': 'Dell Inc. DELL U2723QE ABC123 (DP-1)',
        'make': 'Dell Inc.',
        'model': 'DELL U2723QE',
        'serial': 'ABC123',
        'physical_size': {'width': 600, 'height': 340},
        'enabled': True,
        'modes': [
            {'width': 3840, 'height': 2160, 'refresh': 60.000000, 'preferred': True, 'current': True},
            {'width': 3840, 'height': 2160, 'refresh': 59.951000, 'preferred': False, 'current': False},
            {'width': 2560, 'height': 1440, 'refresh': 60.000000, 'preferred': False, 'current': False},
            {'width': 1920, 'height': 1080, 'refresh': 120.000000, 'preferred': False, 'current': False},
            {'width': 1920, 'height': 1080, 'refresh': 60.000000, 'preferred': False, 'current': False},
        ],
        'position': {'x': 0, 'y': 0},
        'transform': 'normal',
        'scale': 1.5,
        'adaptive_sync': False,
    },
    {
        'name': 'HDMI-A-1',
        'description': 'LG Electronics LG ULTRAGEAR XYZ789 (HDMI-A-1)',
        'make': 'LG Electronics',
        'model': 'LG ULTRAGEAR',
        'serial': 'XYZ789',
        'physical_size': {'width': 530, 'height': 300},
        'enabled': True,
        'modes': [
            {'width': 1920, 'height': 1080, 'refresh': 143.998000, 'preferred': True, 'current': False},
            {'width': 1920, 'height': 1080, 'refresh': 60.000000, 'preferred': False, 'current': True},
            {'width': 1280, 'height': 720, 'refresh': 60.000000, 'preferred': False, 'current': False},
        ],
        'position': {'x': 2560, 'y': 0},
        'transform': 'normal',
        'scale': 1.0,
        'adaptive_sync': False,
    },
])

SAMPLE_DISABLED_HEADLESS_JSON = json.dumps([
    {
        'name': 'HEADLESS-1',
        'description': 'Headless output 1',
        'make': None,
        'model': None,
        'serial': None,
        'physical_size': {'width': 0, 'height': 0},
        'enabled': True,
        'modes': [
            {'width': 1280, 'height': 720, 'refresh': 0.0, 'preferred': False, 'current': True},
        ],
        'position': {'x': 0, 'y': 0},
        'transform': 'normal',
        'scale': 1.0,
        'adaptive_sync': False,
    },
    {
        'name': 'HEADLESS-2',
        'description': 'Headless output 2',
        'make': None,
        'model': None,
        'serial': None,
        'physical_size': {'width': 0, 'height': 0},
        'enabled': False,
        'modes': [],
    },
])


class FakeBackend:
    """In-memory display backend for deterministic unit & GTK tests (never touches host)."""

    def __init__(self, outputs: list[D.DisplayOutput]):
        self.outputs = [o.clone() for o in outputs]
        self.apply_calls: list[list[D.DisplayOutput]] = []
        self.dryrun_calls: list[list[D.DisplayOutput]] = []
        self.fail_next_apply: str | None = None
        self.fail_next_dryrun: str | None = None
        self.fail_query: str | None = None

    def is_available(self) -> bool:
        return True

    def query(self) -> list[D.DisplayOutput]:
        if self.fail_query:
            raise D.DisplayError(self.fail_query)
        return [o.clone() for o in self.outputs]

    def build_apply_argv(
        self,
        desired: list[D.DisplayOutput],
        live: list[D.DisplayOutput] | None = None,
        *,
        dryrun: bool = False,
        include_modes: bool = True,
        require_supported_modes: bool = True,
    ) -> list[str]:
        return D.build_wlr_randr_args(
            desired,
            live,
            dryrun=dryrun,
            include_modes=include_modes,
            require_supported_modes=require_supported_modes,
        )

    def dryrun(self, desired: list[D.DisplayOutput], live: list[D.DisplayOutput] | None = None) -> None:
        validated = D.validate_configuration(desired, live, require_supported_modes=True)
        self.dryrun_calls.append([o.clone() for o in validated])
        if self.fail_next_dryrun:
            msg = self.fail_next_dryrun
            self.fail_next_dryrun = None
            raise D.DisplayError(msg)

    def apply(
        self,
        desired: list[D.DisplayOutput],
        live: list[D.DisplayOutput] | None = None,
        *,
        include_modes: bool = True,
        require_supported_modes: bool = True,
    ) -> None:
        validated = D.validate_configuration(
            desired,
            live,
            require_supported_modes=require_supported_modes,
        )
        self.apply_calls.append([o.clone() for o in validated])
        if self.fail_next_apply:
            msg = self.fail_next_apply
            self.fail_next_apply = None
            raise D.DisplayError(msg)

        by_name = {o.name: o for o in validated}
        updated: list[D.DisplayOutput] = []
        for cur in self.outputs:
            if cur.name not in by_name:
                updated.append(cur.clone())
                continue
            target = by_name[cur.name]
            nxt = cur.clone()
            nxt.enabled = target.enabled
            if target.enabled:
                nxt.x = target.x
                nxt.y = target.y
                nxt.scale = target.scale
                nxt.transform = target.transform
                if include_modes and target.current_mode is not None:
                    nxt.current_mode = target.current_mode
                    nxt.modes = [
                        D.DisplayMode(
                            m.width, m.height, m.refresh, m.preferred,
                            current=m.matches(target.current_mode),
                        )
                        for m in nxt.modes
                    ]
            else:
                nxt.current_mode = None
                nxt.modes = [
                    D.DisplayMode(m.width, m.height, m.refresh, m.preferred, current=False)
                    for m in nxt.modes
                ]
            updated.append(nxt)
        self.outputs = updated


def _has_gtk_display() -> bool:
    if D.Gtk is None or D.Gdk is None:
        return False
    try:
        return D.Gdk.Display.get_default() is not None
    except Exception:
        return False


def _pump_gtk(duration: float = 0.05) -> None:
    deadline = time.monotonic() + duration
    while True:
        while D.Gtk.events_pending():
            D.Gtk.main_iteration_do(False)
        if time.monotonic() >= deadline:
            break
        time.sleep(0.01)


# ---------------------------------------------------------------------------
# Pure Unit Tests
# ---------------------------------------------------------------------------

class TestWlrRandrParsing(unittest.TestCase):
    def test_native_display_labels(self):
        for rate in (0, -1):
            self.assertEqual(D.DisplayMode(1600, 1000, rate).label(), '1600 × 1000')
        self.assertEqual(D.DisplayMode(1600, 1000, 60).label(), '1600 × 1000   60.00 Hz')
        self.assertEqual([D.transform_label(t) for t in D.VALID_TRANSFORMS], [
            'Normal', '90°', '180°', '270°', 'Flipped', 'Flipped 90°', 'Flipped 180°', 'Flipped 270°'])

    def test_parse_real_multi_monitor_json(self):
        outputs = D.parse_wlr_randr_json(SAMPLE_REAL_JSON)
        self.assertEqual([o.name for o in outputs], ['DP-1', 'HDMI-A-1'])
        dp = outputs[0]
        self.assertEqual(dp.make, 'Dell Inc.')
        self.assertEqual(dp.model, 'DELL U2723QE')
        self.assertEqual(dp.serial, 'ABC123')
        self.assertEqual(dp.scale, 1.5)
        self.assertEqual(dp.logical_size(), (2560, 1440))
        self.assertEqual(dp.current_mode.width, 3840)
        self.assertEqual(dp.current_mode.height, 2160)
        self.assertAlmostEqual(dp.current_mode.refresh, 60.0)
        self.assertEqual(len(dp.modes), 5)

        hdmi = outputs[1]
        self.assertEqual(hdmi.x, 2560)
        self.assertEqual(hdmi.y, 0)
        self.assertEqual(hdmi.preferred_mode().width, 1920)
        self.assertAlmostEqual(hdmi.preferred_mode().refresh, 143.998)

    def test_parse_disabled_headless_missing_fields(self):
        outputs = D.parse_wlr_randr_json(SAMPLE_DISABLED_HEADLESS_JSON)
        self.assertEqual(len(outputs), 2)
        h1, h2 = outputs
        self.assertTrue(h1.enabled)
        self.assertEqual(h1.current_mode.refresh, 0.0)
        self.assertEqual(h1.current_mode.mode_arg(), '1280x720')

        self.assertFalse(h2.enabled)
        self.assertEqual(h2.modes, [])
        self.assertIsNone(h2.current_mode)
        self.assertEqual(h2.scale, 1.0)
        self.assertEqual(h2.transform, 'normal')

    def test_parse_rejects_malformed_json(self):
        with self.assertRaises(D.DisplayError):
            D.parse_wlr_randr_json('{not json')
        with self.assertRaises(D.DisplayError):
            D.parse_wlr_randr_json('{"not": "a list"}')

    def test_parse_skips_invalid_output_names(self):
        bad = json.dumps([
            {'name': 'DP-1; rm -rf /', 'enabled': True, 'modes': []},
            {'name': 'bad\nname', 'enabled': True, 'modes': []},
            {'name': 'eDP-1', 'enabled': True, 'modes': [
                {'width': 1920, 'height': 1080, 'refresh': 60.0, 'preferred': True, 'current': True},
            ]},
        ])
        outputs = D.parse_wlr_randr_json(bad)
        self.assertEqual([o.name for o in outputs], ['eDP-1'])


class TestCommandBuilderAndSecurity(unittest.TestCase):
    def setUp(self):
        self.outputs = D.parse_wlr_randr_json(SAMPLE_REAL_JSON)

    def test_build_atomic_multi_output_args(self):
        desired = [o.clone() for o in self.outputs]
        desired[0].current_mode = desired[0].modes[1]  # 3840x2160@59.951
        desired[0].scale = 1.25
        desired[1].x = -1920
        desired[1].y = 0
        desired[1].transform = '90'

        argv = D.build_wlr_randr_args(desired, self.outputs)
        self.assertEqual(argv, [
            'wlr-randr',
            '--output=DP-1', '--on', '--mode=3840x2160@59.951000Hz', '--pos=0,0', '--scale=1.25', '--transform=normal',
            '--output=HDMI-A-1', '--on', '--mode=1920x1080@60.000000Hz', '--pos=-1920,0', '--scale=1', '--transform=90',
        ])

    def test_never_turn_off_all_outputs(self):
        desired = [o.clone() for o in self.outputs]
        for o in desired:
            o.enabled = False
        with self.assertRaisesRegex(D.DisplayError, 'At least one display'):
            D.build_wlr_randr_args(desired, self.outputs)

    def test_disabling_one_of_two_outputs_allowed(self):
        desired = [o.clone() for o in self.outputs]
        desired[1].enabled = False
        argv = D.build_wlr_randr_args(desired, self.outputs)
        self.assertIn('--output=HDMI-A-1', argv)
        idx = argv.index('--output=HDMI-A-1')
        self.assertEqual(argv[idx + 1], '--off')

    def test_rejects_unsupported_mode(self):
        desired = [o.clone() for o in self.outputs]
        desired[0].current_mode = D.DisplayMode(7680, 4320, 240.0)
        with self.assertRaisesRegex(D.DisplayError, 'not supported'):
            D.build_wlr_randr_args(desired, self.outputs)

    def test_rejects_shell_injection_and_invalid_values(self):
        for bad_name in ('DP-1; touch /tmp/pwn', 'DP-1 $(id)', 'DP-1\n--off', 'DP-1\x00', ''):
            with self.assertRaises(ValueError):
                D.validate_output_name(bad_name)
        for bad_scale in (0, -1, 0.1, 5.0, float('nan'), float('inf'), True):
            with self.assertRaises(ValueError):
                D.validate_scale(bad_scale)
        with self.assertRaises(ValueError):
            D.validate_transform('diagonal;id')
        with self.assertRaises(ValueError):
            D.validate_coord(True)  # bool is subclass of int!

    def test_backend_never_uses_shell(self):
        backend = D.WlrRandrBackend(binary='/usr/bin/wlr-randr')
        fake_proc = subprocess.CompletedProcess(['/usr/bin/wlr-randr', '--json'], 0, SAMPLE_REAL_JSON, '')
        with mock.patch('subprocess.run', return_value=fake_proc) as run_mock:
            outs = backend.query()
            self.assertEqual(len(outs), 2)
            kwargs = run_mock.call_args.kwargs
            self.assertIs(kwargs['shell'], False)
            self.assertIsInstance(run_mock.call_args.args[0], list)

    def test_backend_dryrun_and_apply_omit_standalone_binary_arg(self):
        desired = [o.clone() for o in self.outputs]
        desired[0].current_mode = desired[0].modes[1]
        desired[0].scale = 2.0
        desired[1].enabled = False
        expected_flags = [
            '--output=DP-1', '--on', '--mode=3840x2160@59.951000Hz', '--pos=0,0', '--scale=2', '--transform=normal',
            '--output=HDMI-A-1', '--off',
        ]
        fake_proc = subprocess.CompletedProcess(['/usr/bin/wlr-randr'], 0, '', '')

        backends = [
            ('explicit', D.WlrRandrBackend(binary='/usr/bin/wlr-randr'), nullcontext()),
            ('which', D.WlrRandrBackend(), mock.patch('shutil.which', return_value='/usr/bin/wlr-randr')),
        ]
        for label, backend, ctx in backends:
            with self.subTest(backend=label), ctx, mock.patch('subprocess.run', return_value=fake_proc) as run_mock:
                backend.dryrun(desired, self.outputs)
                dryrun_cmd = run_mock.call_args.args[0]
                self.assertEqual(dryrun_cmd[0], '/usr/bin/wlr-randr')
                self.assertTrue(all(arg.startswith('--') for arg in dryrun_cmd[1:]))
                self.assertNotIn('/usr/bin/wlr-randr', dryrun_cmd[1:])
                self.assertNotIn('wlr-randr', dryrun_cmd[1:])
                self.assertEqual(dryrun_cmd, ['/usr/bin/wlr-randr', '--dryrun', *expected_flags])
                self.assertIs(run_mock.call_args.kwargs['shell'], False)

                backend.apply(desired, self.outputs)
                apply_cmd = run_mock.call_args.args[0]
                self.assertEqual(apply_cmd[0], '/usr/bin/wlr-randr')
                self.assertTrue(all(arg.startswith('--') for arg in apply_cmd[1:]))
                self.assertNotIn('/usr/bin/wlr-randr', apply_cmd[1:])
                self.assertNotIn('wlr-randr', apply_cmd[1:])
                self.assertEqual(apply_cmd, ['/usr/bin/wlr-randr', *expected_flags])
                self.assertIs(run_mock.call_args.kwargs['shell'], False)

    def test_headless_zero_refresh_omits_at_hz(self):
        outputs = D.parse_wlr_randr_json(SAMPLE_DISABLED_HEADLESS_JSON)
        argv = D.build_wlr_randr_args(outputs, outputs)
        self.assertIn('--mode=1280x720', argv)
        self.assertFalse(any('@0' in arg for arg in argv))


class TestLayoutGeometry(unittest.TestCase):
    def test_logical_size_scale_and_rotation(self):
        self.assertEqual(D.logical_size(3840, 2160, 1.5, 'normal'), (2560, 1440))
        self.assertEqual(D.logical_size(3840, 2160, 2.5, 'normal'), (1536, 864))
        self.assertEqual(D.logical_size(3840, 2160, 3.0, 'normal'), (1280, 720))
        self.assertEqual(D.logical_size(2880, 1800, 2.25, 'normal'), (1280, 800))
        self.assertEqual(D.logical_size(1920, 1080, 1.0, '90'), (1080, 1920))
        self.assertEqual(D.logical_size(1920, 1080, 1.5, '270'), (720, 1280))

    def test_scale_presets_extend_to_300_percent(self):
        self.assertEqual(
            D.SCALE_PRESETS,
            (1.0, 1.25, 1.5, 1.75, 2.0, 2.25, 2.5, 2.75, 3.0),
        )
        for preset in D.SCALE_PRESETS:
            self.assertEqual(D.validate_scale(preset), preset)
            # Every preset must be exact in wl_fixed_t (1/256) and wp_fractional_scale_v1 (1/120).
            self.assertEqual(round(preset * 256), preset * 256)
            self.assertEqual(round(preset * 120), preset * 120)
        self.assertEqual(
            [D.format_scale(s) for s in D.SCALE_PRESETS],
            ['1', '1.25', '1.5', '1.75', '2', '2.25', '2.5', '2.75', '3'],
        )

    def test_move_direction_and_normalization(self):
        outs = D.parse_wlr_randr_json(SAMPLE_REAL_JSON)
        # Initially DP-1 (2560x1440 logical) at 0,0 and HDMI-A-1 (1920x1080) at 2560,0
        D.move_monitor_direction('HDMI-A-1', 'left', outs)
        self.assertEqual((outs[1].x, outs[1].y), (0, 0))
        self.assertEqual((outs[0].x, outs[0].y), (1920, 0))

        D.move_monitor_direction('HDMI-A-1', 'above', outs)
        self.assertEqual(outs[1].y, 0)
        self.assertEqual(outs[0].y, 1080)

        D.move_monitor_direction('HDMI-A-1', 'below', outs)
        self.assertEqual(outs[0].y, 0)
        self.assertEqual(outs[1].y, 1440)

    def test_place_monitor_adjacent_resolves_overlap(self):
        outs = D.parse_wlr_randr_json(SAMPLE_REAL_JSON)
        # Drop HDMI-A-1 directly on top of DP-1 -> must not overlap after placement
        D.place_monitor_adjacent('HDMI-A-1', 100, 100, outs)
        ax, ay = outs[0].x, outs[0].y
        aw, ah = outs[0].logical_size()
        bx, by = outs[1].x, outs[1].y
        bw, bh = outs[1].logical_size()
        self.assertFalse(D._rects_overlap(ax, ay, aw, ah, bx, by, bw, bh))
        self.assertTrue(D._rects_touch(ax, ay, aw, ah, bx, by, bw, bh))
        self.assertEqual(min(ax, bx), 0)
        self.assertEqual(min(ay, by), 0)

    def test_snap_monitor_position(self):
        outs = D.parse_wlr_randr_json(SAMPLE_REAL_JSON)
        # Slightly off from flush right of DP-1 (2560, 0)
        sx, sy = D.snap_monitor_position('HDMI-A-1', 2575, 12, outs, threshold=30)
        self.assertEqual((sx, sy), (2560, 0))

    def test_refresh_label_disambiguation(self):
        modes = [
            D.DisplayMode(1920, 1080, 60.000, preferred=True),
            D.DisplayMode(1920, 1080, 59.944),
            D.DisplayMode(1920, 1080, 59.940),
        ]
        labels = [lbl for _, lbl in D.format_refresh_labels(modes)]
        self.assertEqual(labels, ['60 Hz (Recommended)', '59.944 Hz', '59.940 Hz'])


class TestPersistenceAndHardwareSafety(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.cfg = Path(self.tmp.name) / 'lumenstep-displays.json'
        self.store = D.DisplayConfigStore(self.cfg)
        self.live = D.parse_wlr_randr_json(SAMPLE_REAL_JSON)

    def tearDown(self):
        self.tmp.cleanup()

    def test_save_and_match_exact_hardware(self):
        desired = [o.clone() for o in self.live]
        desired[0].scale = 2.0
        desired[1].current_mode = desired[1].modes[0]  # 1920x1080@143.998
        desired[1].x = 1920

        self.store.save_confirmed(desired, self.live)
        self.assertTrue(self.cfg.exists())
        mode_bits = stat.S_IMODE(self.cfg.stat().st_mode)
        self.assertEqual(mode_bits, 0o600)

        matched = self.store.match_for_live(self.live)
        self.assertIsNotNone(matched)
        by_name = {o.name: o for o in matched}
        self.assertEqual(by_name['DP-1'].scale, 2.0)
        self.assertAlmostEqual(by_name['HDMI-A-1'].current_mode.refresh, 143.998)
        self.assertEqual(by_name['HDMI-A-1'].x, 1920)

    def test_changed_edid_does_not_match(self):
        self.store.save_confirmed(self.live, self.live)
        swapped = [o.clone() for o in self.live]
        swapped[0].serial = 'DIFFERENT-SERIAL'
        self.assertIsNone(self.store.match_for_live(swapped))

    def test_unplugged_monitor_does_not_match_dual_profile(self):
        self.store.save_confirmed(self.live, self.live)
        single = [self.live[0].clone()]
        self.assertIsNone(self.store.match_for_live(single))

        # Saving single-monitor profile keeps BOTH profiles safely separated
        single_custom = [self.live[0].clone()]
        single_custom[0].scale = 1.75
        self.store.save_confirmed(single_custom, single)

        matched_single = self.store.match_for_live(single)
        matched_dual = self.store.match_for_live(self.live)
        self.assertEqual(matched_single[0].scale, 1.75)
        self.assertEqual({o.name: o.scale for o in matched_dual}['DP-1'], 1.5)

    def test_unsupported_saved_mode_rejected_on_cable_downgrade(self):
        desired = [o.clone() for o in self.live]
        desired[1].current_mode = desired[1].modes[0]  # 1920x1080@143.998
        self.store.save_confirmed(desired, self.live)

        # Simulate HDMI cable downgrade: 144Hz mode is no longer advertised
        downgraded = [o.clone() for o in self.live]
        downgraded[1].modes = [m for m in downgraded[1].modes if m.refresh < 100]
        self.assertIsNone(self.store.match_for_live(downgraded))

    def test_corrupt_or_all_off_saved_file_rejected(self):
        self.cfg.write_text('{corrupt json!!!', encoding='utf-8')
        self.assertIsNone(self.store.match_for_live(self.live))

        # Craft a tampered profile where all outputs are disabled
        self.store.save_confirmed(self.live, self.live)
        raw = json.loads(self.cfg.read_text(encoding='utf-8'))
        for prof in raw['profiles'].values():
            for mon in prof['monitors']:
                mon['enabled'] = False
        self.cfg.write_text(json.dumps(raw), encoding='utf-8')
        self.assertIsNone(self.store.match_for_live(self.live))


class TestIndependentRollbackWatchdog(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.marker = Path(self.tmp.name) / 'rolled-back.txt'

    def tearDown(self):
        self.tmp.cleanup()

    def _marker_argv(self, text: str = 'rolled-back') -> list[str]:
        return [
            sys.executable, '-c',
            'import sys, pathlib; pathlib.Path(sys.argv[1]).write_text(sys.argv[2])',
            str(self.marker), text,
        ]

    def test_confirm_disarms_without_running_rollback(self):
        wd = D.RollbackWatchdog()
        wd.arm(self._marker_argv('should-not-run'), timeout=0.5)
        wd.disarm()
        time.sleep(0.6)
        self.assertFalse(self.marker.exists())

    def test_explicit_rollback_runs_immediately(self):
        wd = D.RollbackWatchdog()
        wd.arm(self._marker_argv('explicit'), timeout=10.0)
        rc = wd.trigger_rollback()
        self.assertEqual(rc, 0)
        self.assertEqual(self.marker.read_text(), 'explicit')

    def test_timeout_triggers_independent_rollback(self):
        wd = D.RollbackWatchdog()
        wd.arm(self._marker_argv('timed-out'), timeout=0.25)
        deadline = time.monotonic() + 3.0
        while not self.marker.exists() and time.monotonic() < deadline:
            time.sleep(0.03)
        wd.disarm()
        self.assertTrue(self.marker.exists())
        self.assertEqual(self.marker.read_text(), 'timed-out')

    def test_fallback_runs_when_primary_fails(self):
        wd = D.RollbackWatchdog()
        failing_primary = [sys.executable, '-c', 'import sys; sys.exit(1)']
        wd.arm(failing_primary, timeout=10.0, fallback_argv=self._marker_argv('fallback-ok'))
        rc = wd.trigger_rollback()
        self.assertEqual(rc, 0)
        self.assertEqual(self.marker.read_text(), 'fallback-ok')

    def test_sigkill_parent_crash_triggers_immediate_rollback(self):
        ready = Path(self.tmp.name) / 'ready'
        child_code = (
            'import sys, time, pathlib; '
            f'sys.path.insert(0, {str(DESKTOP_DIR)!r}); '
            'import displays as D; '
            'wd = D.RollbackWatchdog(); '
            f'wd.arm({self._marker_argv("crash-rollback")!r}, timeout=30.0); '
            f'pathlib.Path({str(ready)!r}).write_text("armed"); '
            'time.sleep(60)'
        )
        proc = subprocess.Popen([sys.executable, '-c', child_code], shell=False)
        try:
            deadline = time.monotonic() + 5.0
            while not ready.exists() and time.monotonic() < deadline:
                time.sleep(0.02)
            self.assertTrue(ready.exists(), 'Child failed to arm watchdog')

            # Hard crash parent process with SIGKILL
            os.kill(proc.pid, signal.SIGKILL)
            proc.wait(timeout=3.0)

            # Detached watchdog must immediately see pipe EOF and execute rollback
            deadline = time.monotonic() + 3.0
            while not self.marker.exists() and time.monotonic() < deadline:
                time.sleep(0.03)
            self.assertTrue(self.marker.exists(), 'Watchdog did not rollback after parent SIGKILL')
            self.assertEqual(self.marker.read_text(), 'crash-rollback')
        finally:
            if proc.poll() is None:
                proc.kill()
                proc.wait(timeout=2.0)


# ---------------------------------------------------------------------------
# Headless GTK3 Widget & Flow Tests (uses FakeBackend, real GTK3/Cairo)
# ---------------------------------------------------------------------------

@unittest.skipUnless(_has_gtk_display(), 'Requires GTK3 display (run under headless labwc in Podman)')
class TestDisplaysPaneGTK(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.cfg = Path(self.tmp.name) / 'lumenstep-displays.json'
        self.window = D.Gtk.Window(title='System Settings')
        self.window.set_name('preferences')
        self.window.set_default_size(790, 495)
        self.window.connect('delete-event', lambda w, *_: w.hide_on_delete())
        self.box = D.Gtk.Box(orientation=D.Gtk.Orientation.VERTICAL, spacing=10, margin=26)
        self.window.add(self.box)

    def tearDown(self):
        self.window.destroy()
        _pump_gtk(0.03)
        self.tmp.cleanup()

    def _make_pane(self, outputs, *, personal=True, confirm_seconds=2):
        backend = FakeBackend(outputs)
        pane = D.DisplaysPane(
            self.box,
            self.window,
            personal,
            backend=backend,
            config_path=self.cfg,
            confirm_seconds=confirm_seconds,
            poll_interval_ms=0,
            use_watchdog=False,
        )
        self.window.show_all()
        pane.refresh(sync=True)
        _pump_gtk(0.05)
        return pane, backend

    def test_single_monitor_cannot_be_disabled_and_window_show_all_respects_hidden(self):
        single = [D.parse_wlr_randr_json(SAMPLE_REAL_JSON)[0]]
        pane, _backend = self._make_pane(single)

        # Hidden banner/strip/arrange_row stay hidden even after window.show_all()
        self.window.show_all()
        _pump_gtk(0.03)
        self.assertFalse(pane.banner.get_visible())
        self.assertFalse(pane.strip.get_visible())
        self.assertFalse(pane.arrange_row.get_visible())

        # Enable switch must be insensitive on sole monitor
        self.assertTrue(pane.enable_switch.get_active())
        self.assertFalse(pane.enable_switch.get_sensitive())

    def test_multi_monitor_controls_revert_timeout_close_and_confirm(self):
        outputs = D.parse_wlr_randr_json(SAMPLE_REAL_JSON)
        pane, backend = self._make_pane(outputs, personal=True, confirm_seconds=1)

        self.assertTrue(pane.strip.get_visible())
        self.assertTrue(pane.arrange_row.get_visible())
        self.assertFalse(pane.apply_btn.get_sensitive())

        # Change scale on DP-1 to 200% and move HDMI-A-1 to the left
        for val, btn in pane._scale_buttons:
            if abs(val - 2.0) < 1e-3:
                btn.set_active(True)
                break
        pane.select_output('HDMI-A-1')
        pane.arrange_buttons['left'].clicked()
        _pump_gtk(0.03)
        self.assertTrue(pane.has_unsaved_changes())
        self.assertTrue(pane.apply_btn.get_sensitive())

        # 1. Apply then click Revert -> rolls back and does NOT persist
        self.assertTrue(pane.apply_changes())
        _pump_gtk(0.03)
        self.assertTrue(pane._confirming)
        self.assertEqual({o.name: o.scale for o in backend.outputs}['DP-1'], 2.0)
        pane._confirm_dialog.response(D.Gtk.ResponseType.CANCEL)
        _pump_gtk(0.03)
        self.assertFalse(pane._confirming)
        self.assertEqual({o.name: o.scale for o in backend.outputs}['DP-1'], 1.5)
        self.assertFalse(self.cfg.exists())

        # 2. Apply then let confirmation countdown time out -> auto rollback, NO persist
        pane.select_output('DP-1')
        for val, btn in pane._scale_buttons:
            if abs(val - 1.25) < 1e-3:
                btn.set_active(True)
                break
        self.assertTrue(pane.apply_changes())
        self.assertEqual({o.name: o.scale for o in backend.outputs}['DP-1'], 1.25)
        _pump_gtk(1.35)
        self.assertFalse(pane._confirming)
        self.assertEqual({o.name: o.scale for o in backend.outputs}['DP-1'], 1.5)
        self.assertFalse(self.cfg.exists())

        # 3. Apply then hide/close Settings window -> immediate rollback, NO persist
        pane.select_output('DP-1')
        for val, btn in pane._scale_buttons:
            if abs(val - 1.75) < 1e-3:
                btn.set_active(True)
                break
        self.assertTrue(pane.apply_changes())
        self.assertEqual({o.name: o.scale for o in backend.outputs}['DP-1'], 1.75)
        self.window.hide()
        _pump_gtk(0.05)
        self.assertFalse(pane._confirming)
        self.assertEqual({o.name: o.scale for o in backend.outputs}['DP-1'], 1.5)
        self.assertFalse(self.cfg.exists())

        # 4. Apply failure -> immediate rollback, error banner, NO persist
        self.window.show_all()
        pane.select_output('DP-1')
        for val, btn in pane._scale_buttons:
            if abs(val - 2.0) < 1e-3:
                btn.set_active(True)
                break
        backend.fail_next_apply = 'compositor rejected configuration'
        self.assertFalse(pane.apply_changes())
        self.assertFalse(pane._confirming)
        self.assertTrue(pane.banner.get_visible())
        self.assertIn('compositor rejected', pane.banner.get_text())
        self.assertFalse(self.cfg.exists())

        # 5. Apply then Keep Changes -> persists confirmed profile!
        self.assertTrue(pane.apply_changes())
        _pump_gtk(0.03)
        pane._confirm_dialog.response(D.Gtk.ResponseType.ACCEPT)
        _pump_gtk(0.03)
        self.assertFalse(pane._confirming)
        self.assertEqual({o.name: o.scale for o in backend.outputs}['DP-1'], 2.0)
        self.assertTrue(self.cfg.exists())

        # 6. Simulate fresh personal login -> restore() reapplies saved 2.0 scale
        backend.outputs = D.parse_wlr_randr_json(SAMPLE_REAL_JSON)
        self.assertEqual({o.name: o.scale for o in backend.outputs}['DP-1'], 1.5)
        self.assertTrue(pane.restore())
        self.assertEqual({o.name: o.scale for o in backend.outputs}['DP-1'], 2.0)

    def test_non_personal_never_persists_or_restores(self):
        outputs = D.parse_wlr_randr_json(SAMPLE_REAL_JSON)
        pane, backend = self._make_pane(outputs, personal=False, confirm_seconds=2)

        self.assertTrue(pane.session_note.get_visible())
        pane.select_output('DP-1')
        for val, btn in pane._scale_buttons:
            if abs(val - 2.0) < 1e-3:
                btn.set_active(True)
                break
        self.assertTrue(pane.apply_changes())
        pane.confirm_changes()
        self.assertEqual({o.name: o.scale for o in backend.outputs}['DP-1'], 2.0)
        self.assertFalse(self.cfg.exists())

        # Even if a config file exists on disk, personal=False restore() is a no-op
        store = D.DisplayConfigStore(self.cfg)
        store.save_confirmed(backend.outputs, backend.outputs)
        backend.outputs = D.parse_wlr_randr_json(SAMPLE_REAL_JSON)
        self.assertFalse(pane.restore())
        self.assertEqual({o.name: o.scale for o in backend.outputs}['DP-1'], 1.5)

    def test_external_change_detected_on_refresh(self):
        outputs = D.parse_wlr_randr_json(SAMPLE_REAL_JSON)
        pane, backend = self._make_pane(outputs, personal=True)

        # Make a local unsaved edit first
        pane.select_output('DP-1')
        for val, btn in pane._scale_buttons:
            if abs(val - 2.0) < 1e-3:
                btn.set_active(True)
                break
        self.assertTrue(pane.has_unsaved_changes())

        # External tool changes HDMI-A-1 scale to 1.25
        backend.outputs[1].scale = 1.25
        pane.refresh(sync=True)
        _pump_gtk(0.03)
        self.assertEqual({o.name: o.scale for o in pane.live_outputs}['HDMI-A-1'], 1.25)
        self.assertFalse(pane.has_unsaved_changes())
        self.assertIn('changed externally', pane.banner.get_text())

    def test_resolution_refresh_orientation_async_refresh_and_canvas_drag(self):
        outputs = D.parse_wlr_randr_json(SAMPLE_REAL_JSON)
        backend = FakeBackend(outputs)
        pane = D.DisplaysPane(
            self.box,
            self.window,
            True,
            backend=backend,
            config_path=self.cfg,
            confirm_seconds=2,
            poll_interval_ms=0,
            use_watchdog=False,
        )
        self.window.show_all()
        # Test default async refresh() path (as called by Settings on page open)
        self.assertTrue(pane.refresh())
        deadline = time.monotonic() + 2.0
        while not pane.live_outputs and time.monotonic() < deadline:
            _pump_gtk(0.02)
        self.assertEqual(len(pane.live_outputs), 2)

        # Switch DP-1 resolution to 1920x1080 and pick 120 Hz + Portrait Right (90)
        pane.select_output('DP-1')
        pane.resolution_combo.set_active_id('1920x1080')
        _pump_gtk(0.02)
        rate_120_id = next(
            mid for mid, mode in pane._rate_entries.items() if abs(mode.refresh - 120.0) < 0.1
        )
        pane.refresh_combo.set_active_id(rate_120_id)
        pane.transform_combo.set_active_id('90')
        _pump_gtk(0.02)

        self.assertTrue(pane.apply_changes())
        self.assertTrue(pane.confirm_changes())
        dp_live = {o.name: o for o in backend.outputs}['DP-1']
        self.assertEqual((dp_live.current_mode.width, dp_live.current_mode.height), (1920, 1080))
        self.assertAlmostEqual(dp_live.current_mode.refresh, 120.0)
        self.assertEqual(dp_live.transform, '90')

        # Exercise Cairo rendering across multiple monitor states (0, 2 enabled, 1 disabled)
        if D.cairo is not None:
            surface = D.cairo.ImageSurface(D.cairo.FORMAT_ARGB32, 520, 168)
            cr = D.cairo.Context(surface)
            alloc = D.Gdk.Rectangle()
            alloc.width = 520
            alloc.height = 168
            pane.canvas.size_allocate(alloc)
            pane.canvas._on_draw(pane.canvas, cr)

            # Simulate canvas drag of HDMI-A-1 to the left of DP-1
            rect = pane.canvas._rects['HDMI-A-1']
            ev = SimpleNamespace(button=1, x=rect[0] + 10.0, y=rect[1] + 10.0)
            self.assertTrue(pane.canvas._on_press(pane.canvas, ev))
            ev_move = SimpleNamespace(x=10.0, y=rect[1] + 10.0)
            self.assertTrue(pane.canvas._on_motion(pane.canvas, ev_move))
            self.assertTrue(pane.canvas._on_release(pane.canvas, ev))
            self.assertTrue(pane.has_unsaved_changes())

            # Disable HDMI-A-1 and render with disabled tray
            pane.select_output('HDMI-A-1')
            pane.enable_switch.set_active(False)
            pane.canvas._on_draw(pane.canvas, cr)

            # Empty outputs render cleanly
            pane.draft_outputs = []
            pane.canvas._on_draw(pane.canvas, cr)

    def test_settings_outputs_snapshot_and_scale_selection(self):
        import settings as S

        outputs = D.parse_wlr_randr_json(SAMPLE_REAL_JSON)
        backend = FakeBackend(outputs)
        bridge = S.Outputs(
            None,
            None,
            True,
            backend=backend,
            config_path=self.cfg,
            confirm_seconds=2,
            poll_interval_ms=0,
            use_watchdog=False,
        )
        bridge.changed = lambda: None
        bridge.refresh(sync=True)

        snap = bridge.snapshot()
        self.assertEqual(snap['scales'], [1.0, 1.25, 1.5, 1.75, 2.0, 2.25, 2.5, 2.75, 3.0])
        self.assertEqual(snap['scale'], 2)  # DP-1 starts at 1.5 (150%)

        # Select 250% (index 6) and 300% (index 8)
        bridge.edit('scale', 6)
        self.assertEqual(bridge.get_draft_output('DP-1').scale, 2.5)
        self.assertEqual(bridge.snapshot()['scale'], 6)

        bridge.edit('scale', 8)
        self.assertEqual(bridge.get_draft_output('DP-1').scale, 3.0)
        self.assertEqual(bridge.snapshot()['scale'], 8)

        # Near-preset float within tolerance maps to the preset without duplicating it
        bridge.get_draft_output('DP-1').scale = 2.5001
        snap_near = bridge.snapshot()
        self.assertEqual(snap_near['scales'], [1.0, 1.25, 1.5, 1.75, 2.0, 2.25, 2.5, 2.75, 3.0])
        self.assertEqual(snap_near['scale'], 6)

        # External custom non-preset scale is inserted in sorted order
        bridge.get_draft_output('DP-1').scale = 2.332031
        snap_custom = bridge.snapshot()
        self.assertEqual(
            snap_custom['scales'],
            [1.0, 1.25, 1.5, 1.75, 2.0, 2.25, 2.332031, 2.5, 2.75, 3.0],
        )
        self.assertEqual(snap_custom['scale'], 6)


# ---------------------------------------------------------------------------
# Real Headless labwc + wlr-randr Integration Tests (inside Podman only)
# ---------------------------------------------------------------------------

@unittest.skipUnless(
    os.environ.get('LUMEN_PODMAN_INTEGRATION') == '1' and _has_gtk_display(),
    'Run inside headless labwc in localhost/lumen-desktop Podman with LUMEN_PODMAN_INTEGRATION=1',
)
class TestLiveLabwcWlrRandrIntegration(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.cfg = Path(self.tmp.name) / 'lumenstep-displays.json'
        self.backend = D.WlrRandrBackend()
        self._reset_labwc_outputs()

        self.window = D.Gtk.Window(title='System Settings')
        self.window.set_name('preferences')
        self.window.set_default_size(790, 495)
        self.window.connect('delete-event', lambda w, *_: w.hide_on_delete())
        self.box = D.Gtk.Box(orientation=D.Gtk.Orientation.VERTICAL, spacing=10, margin=26)
        self.window.add(self.box)

    def tearDown(self):
        self.window.destroy()
        _pump_gtk(0.05)
        self._reset_labwc_outputs()
        self.tmp.cleanup()

    def _reset_labwc_outputs(self):
        subprocess.run([
            'wlr-randr',
            '--output=HEADLESS-1', '--on', '--pos=0,0', '--scale=1', '--transform=normal',
            '--output=HEADLESS-2', '--on', '--pos=1280,0', '--scale=1', '--transform=normal',
        ], check=True)

    def test_real_apply_revert_timeout_confirm_restore_and_external_detection(self):
        pane = D.DisplaysPane(
            self.box,
            self.window,
            True,
            config_path=self.cfg,
            confirm_seconds=2,
            watchdog_grace_seconds=2.0,
            poll_interval_ms=0,
        )
        self.window.show_all()
        pane.refresh(sync=True)
        _pump_gtk(0.08)

        self.assertEqual(len(pane.live_outputs), 2)

        # 1. Disable HEADLESS-2 -> Apply -> auto timeout rollback restores HEADLESS-2!
        pane.select_output('HEADLESS-2')
        pane.enable_switch.set_active(False)
        _pump_gtk(0.05)
        self.assertTrue(pane.apply_changes())
        live_mid = {o.name: o for o in self.backend.query()}
        self.assertFalse(live_mid['HEADLESS-2'].enabled)

        _pump_gtk(2.5)
        live_after = {o.name: o for o in self.backend.query()}
        self.assertTrue(live_after['HEADLESS-2'].enabled)
        self.assertFalse(self.cfg.exists())

        # 1b. Change scale -> Apply -> close/hide window -> immediate real rollback
        pane.select_output('HEADLESS-1')
        for val, btn in pane._scale_buttons:
            if abs(val - 2.0) < 1e-3:
                btn.set_active(True)
                break
        self.assertTrue(pane.apply_changes())
        self.assertAlmostEqual({o.name: o for o in self.backend.query()}['HEADLESS-1'].scale, 2.0, places=2)
        self.window.hide()
        _pump_gtk(0.08)
        self.assertAlmostEqual({o.name: o for o in self.backend.query()}['HEADLESS-1'].scale, 1.0, places=2)
        self.assertFalse(self.cfg.exists())
        self.window.show_all()
        _pump_gtk(0.05)

        # 2. Change HEADLESS-1 scale to 1.5 and move HEADLESS-2 to left -> Apply -> Keep -> Persist
        pane.select_output('HEADLESS-1')
        for val, btn in pane._scale_buttons:
            if abs(val - 1.5) < 1e-3:
                btn.set_active(True)
                break
        pane.select_output('HEADLESS-2')
        pane.arrange_buttons['left'].clicked()
        _pump_gtk(0.05)
        self.assertTrue(pane.apply_changes())
        _pump_gtk(0.05)
        self.assertTrue(pane.confirm_changes())
        self.assertTrue(self.cfg.exists())

        live_kept = {o.name: o for o in self.backend.query()}
        self.assertAlmostEqual(live_kept['HEADLESS-1'].scale, 1.5, places=2)
        self.assertEqual(live_kept['HEADLESS-2'].x, 0)
        self.assertEqual(live_kept['HEADLESS-1'].x, 1280)

        # 3. Reset labwc manually, then verify restore() reapplies confirmed layout
        self._reset_labwc_outputs()
        self.assertAlmostEqual({o.name: o for o in self.backend.query()}['HEADLESS-1'].scale, 1.0, places=2)
        self.assertTrue(pane.restore())
        live_restored = {o.name: o for o in self.backend.query()}
        self.assertAlmostEqual(live_restored['HEADLESS-1'].scale, 1.5, places=2)
        self.assertEqual(live_restored['HEADLESS-2'].x, 0)

        # 4. External wlr-randr change triggers GDK signal -> pane updates automatically
        subprocess.run(['wlr-randr', '--output=HEADLESS-2', '--off'], check=True)
        deadline = time.monotonic() + 2.0
        while time.monotonic() < deadline:
            _pump_gtk(0.05)
            by_name = {o.name: o for o in pane.live_outputs}
            if 'HEADLESS-2' in by_name and not by_name['HEADLESS-2'].enabled:
                break
        by_name = {o.name: o for o in pane.live_outputs}
        self.assertFalse(by_name['HEADLESS-2'].enabled)

    def test_real_high_scale_presets_roundtrip_and_restore(self):
        pane = D.DisplaysPane(
            self.box,
            self.window,
            True,
            config_path=self.cfg,
            confirm_seconds=2,
            watchdog_grace_seconds=2.0,
            poll_interval_ms=0,
        )
        self.window.show_all()
        pane.refresh(sync=True)
        _pump_gtk(0.08)

        labels = [btn.get_label() for _, btn in pane._scale_buttons]
        self.assertEqual(
            labels,
            ['100%', '125%', '150%', '175%', '200%', '225%', '250%', '275%', '300%'],
        )

        for target in (2.25, 2.5, 2.75, 3.0):
            pane.select_output('HEADLESS-1')
            for val, btn in pane._scale_buttons:
                if abs(val - target) < 1e-3:
                    btn.set_active(True)
                    break
            _pump_gtk(0.03)
            self.assertTrue(pane.apply_changes(), f'apply_changes failed for scale {target}')
            _pump_gtk(0.03)
            self.assertTrue(pane.confirm_changes(), f'confirm_changes failed for scale {target}')
            live = {o.name: o for o in self.backend.query()}
            self.assertEqual(live['HEADLESS-1'].scale, target)
            self.assertFalse(pane.has_unsaved_changes())

        # Verify restore reapplies the last confirmed high-DPI scale (300%)
        self._reset_labwc_outputs()
        self.assertEqual({o.name: o for o in self.backend.query()}['HEADLESS-1'].scale, 1.0)
        self.assertTrue(pane.restore())
        self.assertEqual({o.name: o for o in self.backend.query()}['HEADLESS-1'].scale, 3.0)

    def test_real_sigkill_gui_crash_triggers_independent_wlr_randr_rollback(self):
        ready = Path(self.tmp.name) / 'applied'
        child_script = f"""
import pathlib, sys
sys.path.insert(0, {str(DESKTOP_DIR)!r})
import displays as D

win = D.Gtk.Window()
box = D.Gtk.Box(orientation=D.Gtk.Orientation.VERTICAL)
win.add(box)
pane = D.DisplaysPane(box, win, True, config_path={str(self.cfg)!r}, confirm_seconds=20, poll_interval_ms=0)
win.show_all()
pane.refresh(sync=True)
pane.select_output('HEADLESS-1')
for val, btn in pane._scale_buttons:
    if abs(val - 2.0) < 1e-3:
        btn.set_active(True)
        break
assert pane.apply_changes(), 'apply_changes failed'
pathlib.Path({str(ready)!r}).write_text('applied')
D.Gtk.main()
"""
        proc = subprocess.Popen([sys.executable, '-c', child_script], shell=False)
        try:
            deadline = time.monotonic() + 5.0
            while not ready.exists() and time.monotonic() < deadline:
                time.sleep(0.05)
            self.assertTrue(ready.exists(), 'Child GUI failed to apply change')

            # Confirm labwc actually switched HEADLESS-1 to scale 2.0
            live_mid = {o.name: o for o in self.backend.query()}
            self.assertAlmostEqual(live_mid['HEADLESS-1'].scale, 2.0, places=2)

            # SIGKILL the GUI process mid-confirmation!
            os.kill(proc.pid, signal.SIGKILL)
            proc.wait(timeout=3.0)

            # Independent watchdog must restore HEADLESS-1 scale back to 1.0
            deadline = time.monotonic() + 4.0
            restored = False
            while time.monotonic() < deadline:
                live_now = {o.name: o for o in self.backend.query()}
                if abs(live_now['HEADLESS-1'].scale - 1.0) < 0.05:
                    restored = True
                    break
                time.sleep(0.05)
            self.assertTrue(restored, 'Independent watchdog did not restore labwc scale after GUI SIGKILL')
            self.assertFalse(self.cfg.exists(), 'Unconfirmed crashed change must never be persisted')
        finally:
            if proc.poll() is None:
                proc.kill()
                proc.wait(timeout=2.0)


if __name__ == '__main__':
    unittest.main(verbosity=2)
