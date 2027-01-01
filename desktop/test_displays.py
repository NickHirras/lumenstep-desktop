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
import testenv
testenv.isolate()

import display_default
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
                            current=m.matches(target.current_mode, tolerance_hz=0),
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


def _sample_output(name, width, height, physical_width, *, scale=1, x=0, make='Sample', enabled=True):
    """One `wlr-randr --json` output with a single current mode."""
    item = {
        'name': name, 'description': f'{make} {width}x{height} ({name})', 'make': make,
        'model': f'{width}x{height}', 'serial': None,
        'physical_size': {'width': physical_width, 'height': round(physical_width * height / width)},
        'enabled': enabled,
        'modes': [{'width': width, 'height': height, 'refresh': 60.0, 'preferred': True, 'current': enabled}],
    }
    if enabled:
        item.update(position={'x': x, 'y': 0}, transform='normal', scale=scale, adaptive_sync=False)
    return item


def _outputs(*items):
    return D.parse_wlr_randr_json(json.dumps(list(items)))


# A 14-inch 2880 × 1800 laptop panel, a 27-inch 4K monitor and a 27-inch 5K monitor.
DENSE_LAPTOP = dict(name='eDP-1', width=2880, height=1800, physical_width=302)
ORDINARY_MONITOR = dict(name='DP-1', width=3840, height=2160, physical_width=597)
DENSE_MONITOR = dict(name='DP-2', width=5120, height=2880, physical_width=597)


class TestDefaultSize(unittest.TestCase):
    """A screen nobody chose a size for starts at the size the sign-in screen gave it."""

    def test_rule_on_sample_panels(self):
        for width, height, physical_width, expected, what in (
            (2880, 1800, 302, 2, '14-inch 2.8K laptop, 242 dpi'),
            (2560, 1600, 344, 2, '16-inch laptop, 189 dpi'),
            (2256, 1504, 285, 2, '13.5-inch 3:2 laptop, 201 dpi'),
            (3840, 2160, 344, 2, '15.6-inch 4K laptop, 283 dpi'),
            (5120, 2880, 597, 2, '27-inch 5K monitor, 218 dpi'),
            (3840, 2160, 597, 1, '27-inch 4K monitor, 163 dpi'),
            (1920, 1200, 302, 1, '14-inch laptop, 161 dpi'),
            (1920, 1080, 294, 1, '13.3-inch laptop, 166 dpi'),
            (2439, 1372, 344, 2, 'just above 180 dpi'),
            (2437, 1372, 344, 1, 'just below 180 dpi'),
            (1920, 1080, 155, 1, 'dense, but too few pixels to double'),
            (2560, 1199, 302, 1, 'short side one pixel under the limit'),
            (2880, 1800, 0, 1, 'no size reported, as on a projector or a virtual screen'),
        ):
            self.assertEqual(display_default.default_scale(width, height, physical_width), expected, what)

    def test_sign_in_screen_scales_dense_panels_still_at_1x(self):
        outputs = [
            _sample_output(**DENSE_LAPTOP),
            _sample_output(**ORDINARY_MONITOR),
            _sample_output(**DENSE_MONITOR, scale=1.5),
            _sample_output('DP-3', 5120, 2880, 597, enabled=False),
            {'name': 'HEADLESS-1', 'enabled': True, 'scale': 1,
             'modes': [{'width': 2880, 'height': 1800, 'refresh': 60.0, 'current': True}]},
        ]
        self.assertEqual(list(display_default.scales(outputs)), [('eDP-1', 2)])

    def test_sign_in_screen_applies_the_rule_through_wlr_randr(self):
        # A stand-in wlr-randr describes the screens and records what it is asked to change.
        with tempfile.TemporaryDirectory() as tmp:
            tool = Path(tmp) / 'wlr-randr'
            tool.write_text(
                '#!/bin/sh\nif [ "$1" = --json ]; then cat "$0.json"; else echo "$@" >>"$0.asked"; fi\n')
            tool.chmod(0o755)
            asked = Path(f'{tool}.asked')
            for screens, expected in (
                ([_sample_output(**DENSE_LAPTOP), _sample_output(**ORDINARY_MONITOR, x=2880)],
                 '--output=eDP-1 --scale=2\n'),
                ([_sample_output(**ORDINARY_MONITOR)], None),
            ):
                Path(f'{tool}.json').write_text(json.dumps(screens))
                asked.unlink(missing_ok=True)
                subprocess.run([sys.executable, '-IB', str(DESKTOP_DIR / 'display_default.py')], check=True,
                               env={'PATH': f'{tmp}:{os.environ.get("PATH", "")}'})
                self.assertEqual(asked.read_text() if asked.exists() else None, expected)

    def test_session_default_for_a_dense_laptop(self):
        desired = D.default_layout(_outputs(_sample_output(**DENSE_LAPTOP)))
        self.assertEqual([(o.name, o.scale_num, o.logical_size(), (o.x, o.y)) for o in desired],
                         [('eDP-1', 240, (1440, 900), (0, 0))])

    def test_session_default_changes_nothing_for_ordinary_or_already_scaled_screens(self):
        for live in (
            _outputs(_sample_output(**ORDINARY_MONITOR)),
            _outputs(_sample_output(**DENSE_LAPTOP, scale=2)),
            _outputs(_sample_output(**DENSE_LAPTOP, scale=1.25)),
            _outputs(_sample_output('HEADLESS-1', 2880, 1800, 0)),
            _outputs(_sample_output(**ORDINARY_MONITOR), _sample_output('eDP-1', 2880, 1800, 302, enabled=False)),
        ):
            self.assertIsNone(D.default_layout(live))

    def test_session_default_keeps_screens_side_by_side(self):
        # The compositor placed the monitor after a laptop panel 2880 units wide.
        live = _outputs(_sample_output(**DENSE_LAPTOP), _sample_output(**ORDINARY_MONITOR, x=2880))
        desired = {o.name: o for o in D.default_layout(live)}
        self.assertEqual((desired['eDP-1'].scale_num, desired['eDP-1'].x), (240, 0))
        self.assertEqual((desired['DP-1'].scale_num, desired['DP-1'].x), (120, 1440))
        # The laptop on the right keeps its side.
        live = _outputs(_sample_output(**ORDINARY_MONITOR), _sample_output(**DENSE_LAPTOP, x=3840))
        desired = {o.name: o for o in D.default_layout(live)}
        self.assertEqual((desired['DP-1'].x, desired['eDP-1'].x, desired['eDP-1'].scale_num), (0, 3840, 240))

    def test_session_default_follows_the_native_width_of_a_rotated_panel(self):
        item = _sample_output(**DENSE_LAPTOP)
        item['transform'] = '90'
        (desired,) = D.default_layout(_outputs(item))
        self.assertEqual((desired.scale_num, desired.transform, desired.logical_size()), (240, '90', (900, 1440)))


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

    def test_retries_misplaced_outputs_once(self):
        backend = D.WlrRandrBackend()
        misplaced = [o.clone() for o in self.outputs]
        misplaced[1].x += 1280
        with mock.patch.object(backend, '_run') as run, mock.patch.object(
                backend, 'query', side_effect=[misplaced, self.outputs]):
            backend.apply(self.outputs)
            self.assertEqual(run.call_count, 2)
        with mock.patch.object(backend, '_run'), mock.patch.object(backend, 'query', return_value=misplaced):
            with self.assertRaises(D.DisplayError):
                backend.apply(self.outputs)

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
        self.assertEqual(D.logical_size(3840, 2160, scale_num=160), (2880, 1620))
        self.assertEqual(D.logical_size(3840, 2160, scale_num=320), (1440, 810))
        self.assertEqual(D.logical_size(3360, 2100, scale_num=280), (1440, 900))
        self.assertEqual(D.logical_size(2880, 1800, 2.25, 'normal'), (1280, 800))
        self.assertEqual(D.logical_size(1920, 1080, 1.0, '90'), (1080, 1920))
        self.assertEqual(D.logical_size(1920, 1080, 1.5, '270'), (720, 1280))

    def test_no_hardcoded_scale_presets(self):
        self.assertFalse(hasattr(D, 'SCALE_PRESETS'))

    def test_get_valid_scales_hardware_aligned(self):
        # 4K UHD (3840x2160): includes exact thirds/quarters, excludes blurry 175%/225%/275%.
        scales_4k = D.get_valid_scales(3840, 2160)
        self.assertEqual(
            [opt.numerator for opt in scales_4k],
            [120, 150, 160, 180, 200, 240, 300, 320, 360, 400],
        )
        self.assertEqual(
            [opt.label for opt in scales_4k],
            ['100%', '125%', '133%', '150%', '167%', '200%', '250%', '267%', '300%', '333%'],
        )
        for bad_num in (210, 270, 280, 330):
            self.assertNotIn(bad_num, [opt.numerator for opt in scales_4k])

        # 4K+ 16:10 (3840x2400): 280/120 (7/3) does NOT divide 3840x2400 evenly (1645.71x1028.57),
        # so it must be excluded, while exact divisors up to 400% (960x600) are included.
        scales_4k_plus = D.get_valid_scales(3840, 2400)
        self.assertEqual(
            [opt.numerator for opt in scales_4k_plus],
            [120, 150, 160, 180, 200, 240, 300, 320, 360, 400, 450, 480],
        )
        self.assertNotIn(280, [opt.numerator for opt in scales_4k_plus])

        # 3360x2100 (16:10): 280/120 (7/3 = 233%) yields exact 1440x900 logical pixels.
        scales_3360 = D.get_valid_scales(3360, 2100)
        nums_3360 = [opt.numerator for opt in scales_3360]
        self.assertIn(280, nums_3360)
        opt_280 = next(opt for opt in scales_3360 if opt.numerator == 280)
        self.assertEqual(opt_280.label, '233%')
        self.assertEqual(opt_280.decimal_label, '2.33')
        self.assertEqual(opt_280.factor, 280 / 120)
        self.assertEqual(D.logical_size(3360, 2100, scale_num=opt_280.numerator), (1440, 900))
        for bad_num in (270, 320, 330):
            self.assertNotIn(bad_num, nums_3360)

        # WQXGA 16:10 (2560x1600): exact 133% (1920x1200) & 267% (960x600), no blurry 150%/175%.
        self.assertEqual(
            [opt.numerator for opt in D.get_valid_scales(2560, 1600)],
            [120, 150, 160, 200, 240, 300, 320],
        )

        # 1080p (1920x1080): 200% (960x540 < 600) is excluded by ergonomic floor.
        self.assertEqual(
            [opt.numerator for opt in D.get_valid_scales(1920, 1080)],
            [120, 150, 160, 180, 200],
        )
        # Portrait orientation yields the exact same hardware-aligned scale set.
        self.assertEqual(D.get_valid_scales(1080, 1920), D.get_valid_scales(1920, 1080))

        # 720p (1280x720) and ultra-low-res panels fall back cleanly to 100%.
        self.assertEqual([opt.numerator for opt in D.get_valid_scales(1280, 720)], [120])
        self.assertEqual([opt.numerator for opt in D.get_valid_scales(640, 480)], [120])

        # Every returned scale across common panels satisfies exact divisibility and logical floor.
        for w, h in ((1920, 1080), (2560, 1440), (2560, 1600), (2880, 1800), (3360, 2100), (3840, 2160), (3840, 2400), (5120, 2880)):
            for opt in D.get_valid_scales(w, h):
                self.assertEqual((w * 120) % opt.numerator, 0)
                self.assertEqual((h * 120) % opt.numerator, 0)
                lw = (w * 120) // opt.numerator
                lh = (h * 120) // opt.numerator
                self.assertGreaterEqual(max(lw, lh), D.MIN_LOGICAL_WIDTH)
                self.assertGreaterEqual(min(lw, lh), D.MIN_LOGICAL_HEIGHT)

    def test_rational_scale_precision_and_wl_fixed_roundtrip(self):
        # Never pass truncated 2-decimal floats like 2.33 to the compositor.
        self.assertEqual(D.format_scale(280 / 120), '2.333333')
        self.assertEqual(D.format_scale(160 / 120), '1.333333')
        self.assertEqual(D.format_scale(200 / 120), '1.666667')
        self.assertEqual(D.format_scale(320 / 120), '2.666667')
        self.assertEqual(D.format_scale(240 / 120), '2')
        self.assertEqual(D.format_scale(150 / 120), '1.25')

        # Every N in [30..480] round-trips losslessly through format_scale -> wl_fixed_t (1/256) -> N/120.
        for num in range(D.MIN_SCALE_NUM, D.MAX_SCALE_NUM + 1):
            formatted = D.format_scale(num / 120.0, scale_num=num)
            wl_fixed = round(float(formatted) * 256.0)
            recovered = D.scale_to_numerator(wl_fixed / 256.0)
            self.assertEqual(recovered, num, f'Failed round-trip for {num}/120 ({formatted})')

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
        self.assertEqual(by_name['DP-1'].scale_num, 240)
        self.assertAlmostEqual(by_name['HDMI-A-1'].current_mode.refresh, 143.998)
        self.assertEqual(by_name['HDMI-A-1'].x, 1920)

    def test_save_and_match_exact_rational_scale_and_legacy_compat(self):
        desired = [o.clone() for o in self.live]
        desired[0].scale_num = 160  # 4/3 = 133%
        desired[1].scale_num = 200  # 5/3 = 167%
        self.store.save_confirmed(desired, self.live)

        raw = json.loads(self.cfg.read_text(encoding='utf-8'))
        saved_mons = next(iter(raw['profiles'].values()))['monitors']
        by_saved = {m['name']: m for m in saved_mons}
        self.assertEqual(by_saved['DP-1']['scale_num'], 160)
        self.assertEqual(by_saved['HDMI-A-1']['scale_num'], 200)

        matched = self.store.match_for_live(self.live)
        self.assertIsNotNone(matched)
        by_name = {o.name: o for o in matched}
        self.assertEqual(by_name['DP-1'].scale_num, 160)
        self.assertEqual(by_name['HDMI-A-1'].scale_num, 200)

        # Legacy profiles without scale_num still load via scale float.
        for mon in saved_mons:
            mon.pop('scale_num', None)
        self.cfg.write_text(json.dumps(raw), encoding='utf-8')
        legacy_matched = self.store.match_for_live(self.live)
        self.assertIsNotNone(legacy_matched)
        by_legacy = {o.name: o for o in legacy_matched}
        self.assertEqual(by_legacy['DP-1'].scale_num, 160)
        self.assertEqual(by_legacy['HDMI-A-1'].scale_num, 200)

    def test_changed_edid_does_not_match(self):
        desired = [o.clone() for o in self.live]
        desired[0].scale = 2.0
        desired[1].scale = 1.25
        self.store.save_confirmed(desired, self.live)

        # Completely different monitors match neither topology nor per-device store.
        both_new = [o.clone() for o in self.live]
        both_new[0].serial = 'DIFFERENT-1'
        both_new[1].serial = 'DIFFERENT-2'
        self.assertIsNone(self.store.match_for_live(both_new))

        # Replacing only DP-1's monitor never applies ABC123's 200% scale to the new
        # serial, while HDMI-A-1 (still XYZ789) retains its saved 125% per-device scale.
        swapped = [o.clone() for o in self.live]
        swapped[0].serial = 'DIFFERENT-SERIAL'
        swapped[0].scale = 1.0
        matched = self.store.match_for_live(swapped)
        self.assertIsNotNone(matched)
        by_name = {o.name: o for o in matched}
        self.assertEqual(by_name['DP-1'].scale, 1.0)
        self.assertEqual(by_name['HDMI-A-1'].scale, 1.25)

    def test_unplugged_monitor_does_not_match_dual_profile(self):
        self.store.save_confirmed(self.live, self.live)
        # Unplugging HDMI-A-1 falls back to DP-1's per-device preference (150%) at (0, 0)
        # even if the compositor initialized DP-1 back at 100%.
        single = [self.live[0].clone()]
        single[0].scale = 1.0
        single[0].x = 640
        fallback_single = self.store.match_for_live(single)
        self.assertIsNotNone(fallback_single)
        self.assertEqual(len(fallback_single), 1)
        self.assertEqual(fallback_single[0].scale, 1.5)
        self.assertEqual((fallback_single[0].x, fallback_single[0].y), (0, 0))

        # Saving an explicit single-monitor profile keeps single & dual topologies separated.
        single_custom = [self.live[0].clone()]
        single_custom[0].scale = 1.75
        self.store.save_confirmed(single_custom, single)

        matched_single = self.store.match_for_live(single)
        matched_dual = self.store.match_for_live(self.live)
        self.assertEqual(matched_single[0].scale, 1.75)
        self.assertEqual({o.name: o.scale for o in matched_dual}['DP-1'], 1.5)

    def test_unsupported_saved_mode_falls_back_safely_on_cable_or_dock_downgrade(self):
        desired = [o.clone() for o in self.live]
        desired[0].scale = 2.0
        desired[1].current_mode = desired[1].modes[0]  # 1920x1080@143.998
        D.move_monitor_direction('HDMI-A-1', 'left', desired)
        self.store.save_confirmed(desired, self.live)

        # Simulate USB-C dock / HDMI cable downgrade: 144Hz mode is no longer advertised,
        # and compositor defaulted outputs to 100% with DP-1 on the left.
        downgraded = [o.clone() for o in self.live]
        downgraded[0].scale = 1.0
        downgraded[0].x, downgraded[1].x = 0, 3840
        downgraded[1].modes = [m for m in downgraded[1].modes if m.refresh < 100]
        matched = self.store.match_for_live(downgraded)
        self.assertIsNotNone(matched)
        by_name = {o.name: o for o in matched}
        # Never returns the unsupported 144Hz mode; falls back to 60Hz at 1920x1080
        # while preserving both the left/right arrangement and DP-1's 200% scale!
        self.assertAlmostEqual(by_name['HDMI-A-1'].current_mode.refresh, 60.0)
        self.assertEqual((by_name['HDMI-A-1'].x, by_name['HDMI-A-1'].y), (0, 0))
        self.assertEqual((by_name['DP-1'].x, by_name['DP-1'].y), (1920, 0))
        self.assertEqual(by_name['DP-1'].scale, 2.0)

    def test_dock_mst_connector_renumbering_preserves_layout_and_scale(self):
        laptop = D.DisplayOutput(
            name='eDP-1',
            description='BOE 0x0A5E (eDP-1)',
            make='BOE',
            model='0x0A5E',
            serial=None,
            enabled=True,
            modes=[D.DisplayMode(1920, 1200, 60.0, preferred=True, current=True)],
            current_mode=D.DisplayMode(1920, 1200, 60.0, preferred=True, current=True),
            x=0,
            y=0,
            scale_num=120,
        )
        dock_dp5 = self.live[0].clone()
        dock_dp5.name = 'DP-5'
        dock_dp5.description = 'Dell Inc. DELL U2723QE ABC123 (DP-5)'
        dock_dp5.x = 1920
        dock_dp5.scale_num = 120
        live_initial = [laptop, dock_dp5]

        # User arranges external Dell on the LEFT at 150% scale, laptop on the RIGHT at 125%.
        configured = [o.clone() for o in live_initial]
        configured[0].scale_num = 150  # 125% -> 1536x960
        configured[1].scale_num = 180  # 150% -> 2560x1440
        D.move_monitor_direction('DP-5', 'left', configured)
        self.assertEqual((configured[1].x, configured[0].x), (0, 2560))
        self.store.save_confirmed(configured, live_initial)

        # Dock reconnects on a different USB-C port / MST connector DP-6;
        # compositor defaults laptop to left (0, 0) and external DP-6 to right at 100% scale.
        laptop_default = laptop.clone()
        laptop_default.x = 0
        laptop_default.scale_num = 120
        dock_dp6 = dock_dp5.clone()
        dock_dp6.name = 'DP-6'
        dock_dp6.description = 'Dell Inc. DELL U2723QE ABC123 (DP-6)'
        dock_dp6.x = 1920
        dock_dp6.scale_num = 120

        matched = self.store.match_for_live([laptop_default, dock_dp6])
        self.assertIsNotNone(matched)
        by_name = {o.name: o for o in matched}
        self.assertEqual(by_name['DP-6'].scale_num, 180)
        self.assertEqual((by_name['DP-6'].x, by_name['DP-6'].y), (0, 0))
        self.assertEqual(by_name['eDP-1'].scale_num, 150)
        self.assertEqual((by_name['eDP-1'].x, by_name['eDP-1'].y), (2560, 0))

    def test_legacy_v1_profile_matches_changed_connector_and_three_monitor_superset(self):
        laptop = D.DisplayOutput(
            name='eDP-1',
            description='BOE 0x0A5E (eDP-1)',
            make='BOE',
            model='0x0A5E',
            serial=None,
            enabled=True,
            modes=[D.DisplayMode(1920, 1200, 60.0, preferred=True, current=True)],
            current_mode=D.DisplayMode(1920, 1200, 60.0, preferred=True, current=True),
            x=2560,
            y=0,
            scale_num=120,
        )
        ext = self.live[0].clone()
        ext.name = 'DP-5'
        ext.description = 'Dell Inc. DELL U2723QE ABC123 (DP-5)'
        ext.x = 0
        ext.y = 0
        ext.scale_num = 180

        # Craft a pre-upgrade v1 file (connector-hashed profile key, no `devices` table).
        legacy_key = D._legacy_profile_key([laptop, ext])
        legacy_doc = {
            'version': 1,
            'profiles': {
                legacy_key: {
                    'monitors': [
                        {
                            'name': 'DP-5',
                            'make': ext.make,
                            'model': ext.model,
                            'serial': ext.serial,
                            'description': ext.description,
                            'enabled': True,
                            'position': {'x': 0, 'y': 0},
                            'scale': 1.5,
                            'scale_num': 180,
                            'transform': 'normal',
                            'mode': ext.current_mode.to_dict(),
                        },
                        {
                            'name': 'eDP-1',
                            'make': laptop.make,
                            'model': laptop.model,
                            'serial': laptop.serial,
                            'description': laptop.description,
                            'enabled': True,
                            'position': {'x': 2560, 'y': 0},
                            'scale': 1.0,
                            'scale_num': 120,
                            'transform': 'normal',
                            'mode': laptop.current_mode.to_dict(),
                        },
                    ],
                },
            },
        }
        self.cfg.write_text(json.dumps(legacy_doc), encoding='utf-8')

        # 1. Reconnecting on DP-7 matches the legacy v1 profile immediately.
        ext_dp7 = ext.clone()
        ext_dp7.name = 'DP-7'
        ext_dp7.description = 'Dell Inc. DELL U2723QE ABC123 (DP-7)'
        ext_dp7.x = 1920
        ext_dp7.scale_num = 120
        laptop_def = laptop.clone()
        laptop_def.x = 0
        matched = self.store.match_for_live([laptop_def, ext_dp7])
        self.assertIsNotNone(matched)
        by_name = {o.name: o for o in matched}
        self.assertEqual(by_name['DP-7'].scale_num, 180)
        self.assertEqual(by_name['DP-7'].x, 0)
        self.assertEqual(by_name['eDP-1'].x, 2560)

        # 2. Adding a brand-new 3rd projector keeps DP-7 at 150% on the left of eDP-1
        #    and packs the projector cleanly on the right.
        projector = self.live[1].clone()
        projector.serial = 'PROJ-999'
        projector.x = 5760
        projector.scale_num = 120
        matched_three = self.store.match_for_live([laptop_def, ext_dp7, projector])
        self.assertIsNotNone(matched_three)
        by_three = {o.name: o for o in matched_three}
        self.assertEqual(by_three['DP-7'].scale_num, 180)
        self.assertEqual(by_three['DP-7'].x, 0)
        self.assertEqual(by_three['eDP-1'].x, 2560)
        self.assertEqual(by_three['HDMI-A-1'].x, 2560 + 1920)

    def test_disabled_panel_in_docked_profile_preserves_per_device_scale(self):
        # First confirm dual setup with DP-1 at 200% and HDMI-A-1 at 125%.
        both_on = [o.clone() for o in self.live]
        both_on[0].scale_num = 240
        both_on[1].scale_num = 150
        self.store.save_confirmed(both_on, self.live)

        # Next confirm clamshell/single-active setup with DP-1 disabled (wlr-randr reports scale 1.0).
        dp_off = [o.clone() for o in self.live]
        dp_off[0].enabled = False
        dp_off[0].scale_num = 120
        dp_off[1].x, dp_off[1].y = 0, 0
        dp_off[1].scale_num = 150
        self.store.save_confirmed(dp_off, self.live)

        # When HDMI-A-1 is unplugged so only DP-1 remains, DP-1 re-enables at its saved 200% scale!
        lone_dp = [self.live[0].clone()]
        lone_dp[0].scale_num = 120
        matched_lone = self.store.match_for_live(lone_dp)
        self.assertIsNotNone(matched_lone)
        self.assertTrue(matched_lone[0].enabled)
        self.assertEqual(matched_lone[0].scale_num, 240)

    def test_twin_serialless_monitors_pair_deterministically_across_mst_renumber(self):
        def twin(name: str, x: int) -> D.DisplayOutput:
            mode = D.DisplayMode(1920, 1080, 60.0, preferred=True, current=True)
            return D.DisplayOutput(
                name=name,
                description=f'Dell Inc. DELL P2419H ({name})',
                make='Dell Inc.',
                model='DELL P2419H',
                serial=None,
                enabled=True,
                modes=[mode],
                current_mode=mode,
                x=x,
                y=0,
                scale_num=120,
            )

        live_initial = [twin('DP-5', 0), twin('DP-6', 1920)]
        desired = [o.clone() for o in live_initial]
        desired[0].transform = '90'  # 1080x1920 on left
        desired[1].x = 1080          # 1920x1080 on right
        self.store.save_confirmed(desired, live_initial)

        # MST renumbers DP-5, DP-6 -> DP-8, DP-10 (verify natural numeric sort DP-8 < DP-10!)
        live_renumbered = [twin('DP-10', 1920), twin('DP-8', 0)]
        matched = self.store.match_for_live(live_renumbered)
        self.assertIsNotNone(matched)
        by_name = {o.name: o for o in matched}
        self.assertEqual(by_name['DP-8'].transform, '90')
        self.assertEqual(by_name['DP-8'].x, 0)
        self.assertEqual(by_name['DP-10'].transform, 'normal')
        self.assertEqual(by_name['DP-10'].x, 1080)

    def test_compositor_session_output_id_dock_and_twin_contract(self):
        import shutil as _shutil
        cc = _shutil.which('cc')
        if not cc:
            self.skipTest('C compiler unavailable')
        header = DESKTOP_DIR / 'session-windows.h'
        c_src = Path(self.tmp.name) / 'check_output_id.c'
        exe = Path(self.tmp.name) / 'check_output_id'
        c_src.write_text(r"""
#include <assert.h>
#include <stddef.h>
struct wl_list { struct wl_list *prev; struct wl_list *next; };
static void list_init(struct wl_list *l) { l->prev = l; l->next = l; }
static void list_insert(struct wl_list *l, struct wl_list *e) {
    e->prev = l; e->next = l->next; l->next = e; e->next->prev = e;
}
#define wl_container_of(ptr, sample, member) \
    (__typeof__(sample))((char *)(ptr) - offsetof(__typeof__(*sample), member))
#define wl_list_for_each(pos, head, member) \
    for (pos = wl_container_of((head)->next, pos, member); \
         &pos->member != (head); \
         pos = wl_container_of(pos->member.next, pos, member))
struct wlr_output { const char *name, *make, *model, *serial; };
struct server { struct wl_list outputs; };
struct output { struct server *server; struct wlr_output *wlr_output; struct wl_list link; };
#define LUMEN_SESSION_OUTPUT_ID_TEST_ONLY 1
#include "session-windows.h"

int main(void) {
    struct server srv;
    list_init(&srv.outputs);
    struct wlr_output w_edp = {"eDP-1", "BOE", "0x0A5E", NULL};
    struct wlr_output w_dp5 = {"DP-5", "Dell Inc.", "DELL U2723QE", "ABC123"};
    struct output o_edp = {&srv, &w_edp, {0}}, o_dp = {&srv, &w_dp5, {0}};
    list_insert(&srv.outputs, &o_edp.link);
    list_insert(&srv.outputs, &o_dp.link);

    unsigned id_edp = session_output_id(&o_edp);
    unsigned id_dp5 = session_output_id(&o_dp);
    assert(id_edp != id_dp5);

    /* Dock reconnects same monitor on DP-6 -> identical session_output_id! */
    w_dp5.name = "DP-6";
    assert(session_output_id(&o_dp) == id_dp5);

    /* Single serial-less external monitor also survives DP-5 -> DP-7. */
    struct wlr_output w_noser = {"DP-5", "Dell Inc.", "DELL P2419H", NULL};
    o_dp.wlr_output = &w_noser;
    unsigned id_noser = session_output_id(&o_dp);
    w_noser.name = "DP-7";
    assert(session_output_id(&o_dp) == id_noser);

    /* Two identical serial-less monitors attached simultaneously stay distinct. */
    struct wlr_output w_twin2 = {"DP-8", "Dell Inc.", "DELL P2419H", NULL};
    struct output o_twin2 = {&srv, &w_twin2, {0}};
    list_insert(&srv.outputs, &o_twin2.link);
    assert(session_output_id(&o_dp) != session_output_id(&o_twin2));

    /* Headless / virtual outputs without EDID stay distinct by connector name. */
    struct server hsrv;
    list_init(&hsrv.outputs);
    struct wlr_output wh1 = {"HEADLESS-1", NULL, NULL, NULL};
    struct wlr_output wh2 = {"HEADLESS-2", NULL, NULL, NULL};
    struct output oh1 = {&hsrv, &wh1, {0}}, oh2 = {&hsrv, &wh2, {0}};
    list_insert(&hsrv.outputs, &oh1.link);
    list_insert(&hsrv.outputs, &oh2.link);
    assert(session_output_id(&oh1) != session_output_id(&oh2));
    return 0;
}
""", encoding='utf-8')
        subprocess.run([cc, '-Wall', '-Wextra', '-Werror', f'-I{header.parent}', str(c_src), '-o', str(exe)], check=True)
        subprocess.run([str(exe)], check=True)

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

    def test_deadline_tracks_the_actual_preview(self):
        wd = D.RollbackWatchdog()
        wd.arm(self._marker_argv(), timeout=0.25)
        wd.set_deadline(time.monotonic() + 10)
        time.sleep(0.45)
        self.assertTrue(wd.active)
        wd.disarm()
        self.assertFalse(self.marker.exists())

    def test_unplugged_output_during_independent_rollback(self):
        fake = self.marker.with_name('randr')
        fake.write_text("""#!/usr/bin/python3
import json, sys, pathlib
if sys.argv[1:] == ['--json']:
    print(json.dumps([{'name':'DP-2'}]))
elif sys.argv[1:] == ['--output=DP-2', '--on']:
    pathlib.Path(__file__).with_name('rolled-back.txt').touch()
else:
    sys.exit(1)
""")
        fake.chmod(0o700)
        cmd = [str(fake), '--output=DP-1', '--on', '--output=DP-2', '--off']
        wd = D.RollbackWatchdog()
        wd.arm(cmd, timeout=10, fallback_argv=cmd)
        self.assertEqual(wd.trigger_rollback(), 0)
        self.assertTrue(self.marker.exists())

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

        # 3. Apply repeating-decimal 133% (160/120) then hide/close Settings -> immediate rollback
        pane.select_output('DP-1')
        for val, btn in pane._scale_buttons:
            if abs(val - (160 / 120)) < 1e-4:
                btn.set_active(True)
                break
        self.assertTrue(pane.apply_changes())
        self.assertEqual({o.name: o.scale_num for o in backend.outputs}['DP-1'], 160)
        self.window.hide()
        _pump_gtk(0.05)
        self.assertFalse(pane._confirming)
        self.assertEqual({o.name: o.scale_num for o in backend.outputs}['DP-1'], 180)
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

    def test_keep_rejects_changed_hardware_and_failed_query(self):
        outputs = D.parse_wlr_randr_json(SAMPLE_REAL_JSON)
        pane, backend = self._make_pane(outputs)
        for failure in ('serial', 'query'):
            pane.select_output('HDMI-A-1')
            pane.arrange_buttons['left'].clicked()
            self.assertTrue(pane.apply_changes())
            if failure == 'serial':
                backend.outputs[0].serial = 'replacement'
            else:
                backend.fail_query = 'unavailable'
            self.assertFalse(pane.confirm_changes())
            self.assertFalse(self.cfg.exists())
            self.assertFalse(pane._confirming)
            self.assertTrue(D.outputs_equivalent(backend.outputs, outputs))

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

        # Drag commits the connector, even if a different display was selected.
        bridge.edit('place', ['HDMI-A-1', -1920, 100])
        self.assertEqual(bridge.selected_name, 'HDMI-A-1')
        self.assertEqual(bridge.get_draft_output('HDMI-A-1').y, 100)
        self.assertFalse(bridge.has_unsaved_changes())
        self.assertEqual(backend.outputs[1].y, 100)
        self.assertFalse(bridge.snapshot()['seconds'])
        bridge.edit('enable', False)
        self.assertEqual([p[5] for p in bridge.snapshot()['positions']], [0])
        bridge.edit('revert', '')
        bridge.edit('select', 0)

        # DP-1 (3840x2160) dynamically exposes exact hardware-aligned scales only.
        snap = bridge.snapshot()
        expected_nums = [120, 150, 160, 180, 200, 240, 300, 320, 360, 400]
        self.assertEqual(snap['scale_nums'], expected_nums)
        self.assertEqual(
            snap['scale_labels'],
            ['100%', '125%', '133%', '150%', '167%', '200%', '250%', '267%', '300%', '333%'],
        )
        self.assertEqual(snap['scales'], [n / 120.0 for n in expected_nums])
        self.assertEqual(snap['scale'], 3)  # DP-1 starts at 180/120 (150%)

        # Select 133% (160/120, index 2), 267% (320/120, index 7), and 300% (360/120, index 8)
        bridge.edit('scale', 2)
        self.assertEqual(bridge.get_draft_output('DP-1').scale_num, 160)
        self.assertEqual(bridge.get_draft_output('DP-1').logical_size(), (2880, 1620))
        self.assertEqual(bridge.snapshot()['scale'], 2)

        bridge.edit('scale', 7)
        self.assertEqual(bridge.get_draft_output('DP-1').scale_num, 320)
        self.assertEqual(bridge.get_draft_output('DP-1').logical_size(), (1440, 810))
        self.assertEqual(bridge.snapshot()['scale'], 7)

        bridge.edit('scale', 8)
        self.assertEqual(bridge.get_draft_output('DP-1').scale_num, 360)
        self.assertEqual(bridge.snapshot()['scale'], 8)

        # Switching DP-1 resolution down to 1920x1080 snaps 300% cleanly to closest valid scale (167%).
        self.assertEqual(len(bridge.snapshot()['modes']), 3)
        bridge.edit('mode', bridge.snapshot()['modes'].index('1920 × 1080'))
        self.assertEqual(bridge.snapshot()['rates'], ['120 Hz', '60 Hz'])
        self.assertTrue(bridge.snapshot()['seconds'])
        self.assertEqual(bridge.get_draft_output('DP-1').scale_num, 200)
        self.assertEqual(bridge.snapshot()['scale_nums'], [120, 150, 160, 180, 200])

        # Switch back to 3840x2160 and test external wl_fixed_t scale canonicalization.
        bridge.edit('revert', '')
        bridge.get_draft_output('DP-1').scale = 2.664062  # wl_fixed_t for 320/120
        snap_wlfixed = bridge.snapshot()
        self.assertEqual(snap_wlfixed['scale_nums'], expected_nums)
        self.assertEqual(snap_wlfixed['scale'], 7)

        # External non-divisible scale (280/120 on 3840x2160) is preserved in sorted order.
        bridge.get_draft_output('DP-1').scale = 2.332031  # wl_fixed_t for 280/120
        snap_custom = bridge.snapshot()
        self.assertEqual(
            snap_custom['scale_nums'],
            [120, 150, 160, 180, 200, 240, 280, 300, 320, 360, 400],
        )
        self.assertEqual(snap_custom['scale_labels'][6], '233%')
        self.assertEqual(snap_custom['scale'], 6)

        # HDMI-A-1 (1920x1080) gets its own monitor-specific dynamic scale list.
        bridge.edit('select', 1)
        self.assertEqual(bridge.snapshot()['scale_nums'], [120, 150, 160, 180, 200])

    def _bridge(self, outputs, *, personal=True):
        import settings as S
        backend = FakeBackend(outputs)
        bridge = S.Outputs(None, None, personal, backend=backend, config_path=self.cfg,
                           confirm_seconds=2, poll_interval_ms=0, use_watchdog=False)
        bridge.changed = lambda: None
        return bridge, backend

    def test_rate_preview_distinguishes_nearby_modes_and_never_disables_the_last_screen(self):
        outputs = D.parse_wlr_randr_json(SAMPLE_REAL_JSON)
        outputs[0].make, outputs[0].model = 'Lenovo Group Limited', 'LEN P24q-20'
        outputs[1].name = 'eDP-1'
        bridge, backend = self._bridge(outputs)
        bridge.refresh(sync=True)
        self.assertEqual(bridge.snapshot()['names'], ['Lenovo P24q-20', 'Built-in display'])
        self.assertEqual(bridge.snapshot()['rates'], ['60 Hz (Recommended)', '59.95 Hz'])
        revision = bridge.snapshot()['revision']
        bridge.edit('select', 1)
        bridge.edit('enable', dict(revision=revision, value=False))
        self.assertFalse(backend.apply_calls, 'a stale switch must not turn off a different display')
        bridge.edit('select', 0)
        bridge.edit('rate', dict(revision=bridge.snapshot()['revision'], value=1))
        self.assertTrue(bridge.snapshot()['seconds'])
        self.assertIn('59.95 Hz', bridge.snapshot()['change'])
        self.assertEqual(backend.outputs[0].active_mode().refresh_mhz, 59951)
        self.assertFalse(self.cfg.exists())
        bridge.edit('keep', None)
        self.assertEqual(bridge.snapshot()['rate'], 1)
        bridge.edit('enable', False)
        bridge.edit('keep', None)
        bridge.edit('select', 1)
        bridge.edit('enable', False)
        self.assertTrue(bridge.snapshot()['enabled'])
        self.assertIn('at least one', bridge.message)
        bridge.edit('select', 0)
        bridge.edit('enable', True)
        self.assertTrue(bridge.snapshot()['seconds'])
        bridge.edit('revert', None)
        self.assertFalse(bridge.snapshot()['enabled'])

    def test_immediate_history_follows_verified_layout_only(self):
        import settings as S
        bridge, backend = self._bridge(D.parse_wlr_randr_json(SAMPLE_REAL_JSON))
        bridge.refresh(sync=True)
        view = S.Settings.__new__(S.Settings)
        view.undo, view.redo, view.displays = [], [], bridge
        before = backend.query()
        bridge.edit('scale', 1, view.remember_layout)
        self.assertEqual(bridge.snapshot()['workspace'], 'Looks like 3072 × 1728')
        scaled = backend.query()
        bridge.edit('move', 'below', view.remember_layout)
        self.assertEqual(len(view.undo), 2)
        backend.fail_next_apply = 'refused'
        view.reverse_edit(False)
        self.assertEqual(len(view.undo), 2)
        self.assertFalse(bridge.has_unsaved_changes())
        view.reverse_edit(False)
        self.assertTrue(D.outputs_equivalent(scaled, backend.query()))
        view.reverse_edit(False)
        self.assertTrue(D.outputs_equivalent(before, backend.query()))
        view.reverse_edit(True)
        self.assertTrue(D.outputs_equivalent(scaled, backend.query()))
        backend.outputs[0].serial = 'replacement'
        bridge.refresh(sync=True)
        count = len(backend.apply_calls)
        view.reverse_edit(False)
        self.assertEqual(len(backend.apply_calls), count)

    def test_keep_retires_old_layout_undo_but_revert_preserves_it(self):
        import settings as S
        bridge, backend = self._bridge(D.parse_wlr_randr_json(SAMPLE_REAL_JSON))
        bridge.refresh(sync=True)
        view = S.Settings.__new__(S.Settings)
        view.undo, view.redo, view.displays = [], [], bridge
        bridge.edit('scale', 1, view.remember_layout)
        bridge.edit('rate', 1)
        bridge.edit('revert', None)
        self.assertEqual(len(view.undo), 1)
        bridge.edit('rate', 1)
        bridge.edit('keep', None, kept=view.kept_display_mode)
        self.assertFalse(view.undo)
        self.assertEqual(backend.outputs[0].active_mode().refresh_mhz, 59951)

    def test_first_sign_in_on_a_dense_laptop_starts_at_2x_without_saving(self):
        bridge, backend = self._bridge(_outputs(_sample_output(**DENSE_LAPTOP)))
        self.assertTrue(bridge.restore())
        self.assertEqual(backend.outputs[0].scale_num, 240)
        self.assertEqual([[o.scale_num for o in call] for call in backend.dryrun_calls], [[240]])
        self.assertEqual(bridge.snapshot()['scale_nums'][bridge.snapshot()['scale']], 240)
        self.assertFalse(self.cfg.exists(), 'a default is not a saved choice')
        # Nothing more to do when the shell asks again in the same compositor.
        self.assertFalse(bridge.restore())
        self.assertEqual(len(backend.apply_calls), 1)
        # The next session starts at 1× again and gets the same default.
        backend.outputs = _outputs(_sample_output(**DENSE_LAPTOP))
        self.assertTrue(bridge.restore())
        self.assertEqual(backend.outputs[0].scale_num, 240)

    def test_a_saved_choice_wins_over_the_default_size(self):
        bridge, backend = self._bridge(_outputs(_sample_output(**DENSE_LAPTOP)))
        self.assertTrue(bridge.restore())
        # The person picks 100% in Displays and keeps it.
        bridge.edit('scale', bridge.snapshot()['scale_nums'].index(120))
        self.assertFalse(bridge.snapshot()['seconds'])
        self.assertTrue(self.cfg.exists())
        self.assertEqual(backend.outputs[0].scale_num, 120)
        # Their next sign-in starts at 1× and stays there.
        backend.outputs = _outputs(_sample_output(**DENSE_LAPTOP))
        bridge.restore()
        self.assertEqual(backend.outputs[0].scale_num, 120)
        self.assertEqual(len(backend.apply_calls), 2, 'only the default and the choice were applied')

    def test_an_account_with_a_saved_layout_is_untouched_by_the_default_size(self):
        saved = _outputs(_sample_output(**DENSE_LAPTOP, scale=1.5))
        D.DisplayConfigStore(self.cfg).save_confirmed(saved, saved)
        bridge, backend = self._bridge(_outputs(_sample_output(**DENSE_LAPTOP)))
        self.assertTrue(bridge.restore())
        self.assertEqual(backend.outputs[0].scale_num, 180)

    def test_default_size_is_for_personal_sessions_and_survives_a_refusal(self):
        bridge, backend = self._bridge(_outputs(_sample_output(**DENSE_LAPTOP)), personal=False)
        self.assertFalse(bridge.restore())
        self.assertEqual(backend.outputs[0].scale_num, 120)

        bridge, backend = self._bridge(_outputs(_sample_output(**DENSE_LAPTOP)))
        backend.fail_next_apply = 'compositor rejected configuration'
        self.assertFalse(bridge.restore(quiet=True))
        self.assertEqual(backend.outputs[0].scale_num, 120)
        self.assertFalse(self.cfg.exists())

    def test_a_dense_monitor_plugged_in_later_starts_at_2x(self):
        laptop = _sample_output(**DENSE_LAPTOP)
        bridge, backend = self._bridge(_outputs(laptop))
        self.assertTrue(bridge.restore())
        backend.outputs = _outputs(dict(laptop, scale=2), _sample_output(**DENSE_MONITOR, x=1440))
        bridge.connection_changed(hotplug=True)
        _pump_gtk(0.22)
        by_name = {o.name: o for o in backend.outputs}
        self.assertEqual((by_name['eDP-1'].scale_num, by_name['eDP-1'].x), (240, 0))
        self.assertEqual((by_name['DP-2'].scale_num, by_name['DP-2'].x), (240, 1440))
        self.assertFalse(self.cfg.exists())

    def test_hotplug_connection_changed_auto_restores_arrangement_and_scale(self):
        import settings as S

        laptop_mode = D.DisplayMode(1920, 1200, 60.0, preferred=True, current=True)
        laptop = D.DisplayOutput(
            name='eDP-1',
            description='BOE 0x0A5E (eDP-1)',
            make='BOE',
            model='0x0A5E',
            serial=None,
            enabled=True,
            modes=[laptop_mode],
            current_mode=laptop_mode,
            x=0,
            y=0,
            scale_num=150,  # 125% -> 1536x960
        )
        ext_dp5 = D.parse_wlr_randr_json(SAMPLE_REAL_JSON)[0]
        ext_dp5.name = 'DP-5'
        ext_dp5.description = 'Dell Inc. DELL U2723QE ABC123 (DP-5)'
        ext_dp5.x = 0
        ext_dp5.y = 0
        ext_dp5.scale_num = 180  # 150% -> 2560x1440

        # Pre-save user's docked setup: Dell on LEFT (0, 0) at 150%, laptop on RIGHT (2560, 0) at 125%.
        docked_saved = [laptop.clone(), ext_dp5.clone()]
        docked_saved[0].x = 2560
        store = D.DisplayConfigStore(self.cfg)
        store.save_confirmed(docked_saved, docked_saved)

        # 1. Start session undocked with only laptop connected at raw 100% scale.
        laptop_raw = laptop.clone()
        laptop_raw.scale_num = 120
        backend = FakeBackend([laptop_raw])
        notifications = []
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
        bridge.changed = lambda: notifications.append(bridge.snapshot())
        self.assertTrue(bridge.restore())
        self.assertEqual(backend.outputs[0].scale_num, 150)

        # 2. Hotplug dock on MST connector DP-6! Compositor defaults laptop to (0, 0) left
        #    and DP-6 to (1536, 0) right at 100% scale.
        ext_dp6_raw = ext_dp5.clone()
        ext_dp6_raw.name = 'DP-6'
        ext_dp6_raw.description = 'Dell Inc. DELL U2723QE ABC123 (DP-6)'
        ext_dp6_raw.x = 1536
        ext_dp6_raw.scale_num = 120
        laptop_left = backend.outputs[0].clone()
        laptop_left.x = 0
        backend.outputs = [laptop_left, ext_dp6_raw]

        bridge.connection_changed(hotplug=True)
        _pump_gtk(0.22)

        self.assertFalse(bridge._confirming)
        by_name = {o.name: o for o in backend.outputs}
        self.assertEqual(by_name['DP-6'].scale_num, 180)
        self.assertEqual((by_name['DP-6'].x, by_name['DP-6'].y), (0, 0))
        self.assertEqual(by_name['eDP-1'].scale_num, 150)
        self.assertEqual((by_name['eDP-1'].x, by_name['eDP-1'].y), (2560, 0))

        # 3. Unplug dock -> automatically restores standalone laptop at (0, 0) and 125% scale.
        laptop_after_unplug = laptop.clone()
        laptop_after_unplug.x = 0
        laptop_after_unplug.scale_num = 120
        backend.outputs = [laptop_after_unplug]
        bridge.connection_changed(hotplug=True)
        _pump_gtk(0.22)

        self.assertEqual(len(backend.outputs), 1)
        self.assertEqual(backend.outputs[0].scale_num, 150)
        self.assertEqual((backend.outputs[0].x, backend.outputs[0].y), (0, 0))
        self.assertTrue(notifications)

    def test_unplugging_the_only_lit_display_turns_the_laptop_panel_back_on(self):
        import settings as S

        mode = D.DisplayMode(1920, 1200, 60.0, preferred=True, current=True)
        laptop = D.DisplayOutput(name='eDP-1', make='BOE', model='0x0A5E', modes=[mode],
                                 current_mode=mode, scale_num=150)
        external = D.parse_wlr_randr_json(SAMPLE_REAL_JSON)[0]
        external.x = external.y = 0
        D.DisplayConfigStore(self.cfg).save_confirmed([laptop], [laptop])
        dark = laptop.clone()
        dark.enabled, dark.current_mode, dark.scale_num = False, None, 120

        class Watchdog:
            armed = []

            def arm(self, argv, timeout, fallback_argv=None): self.armed.append(argv)
            def disarm(self): pass
            def trigger_rollback(self): pass

        backend = FakeBackend([dark, external])
        bridge = S.Outputs(None, None, True, backend=backend, config_path=self.cfg,
                           poll_interval_ms=0, use_watchdog=False)
        bridge.changed = lambda: None
        bridge._watchdog = Watchdog()
        bridge._last_topology = D.topology_signature(backend.outputs)
        backend.outputs = [dark.clone()]
        bridge.connection_changed(hotplug=True)
        _pump_gtk(0.22)

        self.assertTrue(backend.outputs[0].enabled)
        self.assertEqual(backend.outputs[0].scale_num, 150)
        self.assertEqual(Watchdog.armed, [], 'every display was off, so there is no state to restore')


class SlowBackend(FakeBackend):
    """A compositor that takes its time to answer."""
    delay = .3

    def query(self):
        time.sleep(self.delay)
        return super().query()

    def apply(self, *args, **kwargs):
        time.sleep(self.delay)
        return super().apply(*args, **kwargs)


@unittest.skipUnless(_has_gtk_display(), 'needs a display')
class TestThePanelNeverWaitsForADisplay(unittest.TestCase):
    """The desktop and System Settings share one main loop. Changing a display must not stop it."""
    def setUp(self):
        import settings as S
        self.cfg = Path(self.enterContext(tempfile.TemporaryDirectory())) / 'displays.json'
        self.backend = SlowBackend(_outputs(_sample_output(**DENSE_LAPTOP)))
        self.shown = []
        b = self.bridge = S.Outputs(None, None, True, backend=self.backend, config_path=self.cfg,
                                    confirm_seconds=2, poll_interval_ms=0, use_watchdog=False)
        b.background = True
        b.changed = lambda: self.shown.append(b.snapshot())
        b.live_outputs = [o.clone() for o in self.backend.outputs]
        b.selected_name = b.live_outputs[0].name
        b.draft_outputs = [o.clone() for o in self.backend.outputs]
        b._last_topology = D.topology_signature(self.backend.outputs)
        self.addCleanup(b._on_destroy)
        self.before = self.backend.outputs[0].transform
        self.longest, self.last = 0, time.monotonic()
        timer = D.GLib.timeout_add(5, self.turn)
        self.addCleanup(D.GLib.source_remove, timer)

    def turn(self):
        now = time.monotonic()
        self.longest, self.last = max(self.longest, now - self.last), now
        return True

    def until(self, condition, seconds=8):
        end = time.monotonic() + seconds
        while not condition():
            self.assertLess(time.monotonic(), end, self.bridge.snapshot())
            _pump_gtk(.01)
        self.assertLess(self.longest, .2, 'the main loop stopped while the display changed')

    def choose(self):
        self.last = time.monotonic()
        self.bridge.edit('transform', D.VALID_TRANSFORMS.index('90'))

    def test_scale_is_verified_and_saved_without_presenting_a_sheet(self):
        self.bridge.edit('scale', self.bridge.snapshot()['scale_nums'].index(180))
        self.until(lambda: self.cfg.exists())
        self.assertEqual(self.backend.outputs[0].scale_num, 180)
        self.assertFalse(any(s['seconds'] for s in self.shown))
        self.assertFalse(self.bridge.snapshot()['busy'])

    def seconds(self):
        return self.bridge.snapshot()['seconds']

    def test_apply_then_keep(self):
        self.choose()
        self.assertTrue(self.bridge.snapshot().get('busy'))
        self.bridge.edit('scale', 0)
        self.assertEqual(self.bridge.draft_outputs[0].transform, '90', 'nothing else changes meanwhile')
        self.until(self.seconds)
        self.assertEqual((self.backend.outputs[0].transform, self.bridge.snapshot().get('busy')), ('90', False))
        self.assertFalse(self.cfg.exists(), 'nothing is saved before it is kept')
        self.bridge.edit('keep', None)
        self.until(lambda: self.cfg.exists() and not self.seconds())
        self.assertEqual(self.backend.outputs[0].transform, '90')
        self.assertEqual(self.shown[-1]['message'], 'Display settings saved.')

    def test_the_old_layout_comes_back_by_itself(self):
        self.choose()
        self.until(self.seconds)
        self.until(lambda: self.backend.outputs[0].transform == self.before)
        self.until(lambda: not self.bridge.snapshot().get('busy'))
        self.assertFalse(self.cfg.exists())
        self.assertEqual(self.bridge.draft_outputs[0].transform, self.before)

    def test_revert(self):
        self.choose()
        self.until(self.seconds)
        self.bridge.edit('revert', None)
        self.until(lambda: self.backend.outputs[0].transform == self.before)

    def test_keep_at_the_last_moment_never_leaves_an_unsaved_layout(self):
        self.choose()
        self.until(self.seconds)
        self.bridge._confirm_deadline = time.monotonic() + .1
        self.bridge.edit('keep', None)
        self.until(lambda: not self.seconds() and not self.bridge.snapshot().get('busy'))
        self.assertEqual(self.backend.outputs[0].transform, self.before)
        self.assertFalse(self.cfg.exists())

    def test_settings_closed_while_the_display_changes(self):
        self.choose()
        self.bridge._on_window_closing()
        self.until(lambda: self.backend.apply_calls)
        self.until(lambda: not self.bridge.snapshot().get('busy'))
        self.assertEqual((self.backend.outputs[0].transform, self.seconds()), (self.before, 0))

    def test_a_refusal_puts_the_old_layout_back_and_says_so(self):
        self.backend.fail_next_apply = 'compositor rejected configuration'
        self.choose()
        self.until(lambda: not self.bridge.snapshot().get('busy'))
        self.assertEqual((self.backend.outputs[0].transform, self.seconds()), (self.before, 0))
        self.assertIn('Could not apply display settings', self.shown[-1]['message'])

    def test_a_display_plugged_in_meanwhile_is_looked_at_afterwards(self):
        self.choose()
        self.until(self.seconds)
        self.bridge.edit('keep', None)
        self.bridge.connection_changed(hotplug=True)
        # Keep finishes before the new display is read, and the page shows both.
        self.until(lambda: self.cfg.exists())
        laptop = self.backend.outputs[0]
        self.backend.outputs = [laptop, *_outputs(_sample_output(**DENSE_MONITOR, x=1920))]
        self.bridge.connection_changed(hotplug=True)
        self.until(lambda: len(self.bridge.snapshot().get('names', ())) == 2 and not self.bridge.snapshot().get('busy'))

    def test_a_display_that_changed_since_it_was_arranged_is_shown_not_applied(self):
        self.backend.outputs[0].transform = '90'
        self.last = time.monotonic()
        self.bridge.edit('scale', self.bridge.snapshot()['scale_nums'].index(180))
        self.until(lambda: not self.bridge.snapshot().get('busy'))
        self.assertEqual((self.backend.apply_calls, self.seconds()), ([], 0))
        self.assertEqual(self.bridge.live_outputs[0].transform, '90')

    def test_turning_the_device(self):
        turned = []
        self.last = time.monotonic()
        self.assertTrue(self.bridge.apply_auto_rotation(None, '90', turned.append))
        self.until(lambda: turned)
        self.assertEqual((turned, self.backend.outputs[0].transform), ([True], '90'))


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

    def _reset_labwc_outputs(self, mode1: str = '1920x1200', mode2: str = '1280x720'):
        x2 = int(mode1.split('x')[0])
        subprocess.run([
            'wlr-randr',
            '--output=HEADLESS-1', '--on', f'--custom-mode={mode1}', '--pos=0,0', '--scale=1', '--transform=normal',
            '--output=HEADLESS-2', '--on', f'--custom-mode={mode2}', f'--pos={x2},0', '--scale=1', '--transform=normal',
        ], check=True)

    def test_docked_lid_round_trip(self):
        import settings
        bridge = settings.Outputs(None, None, True, backend=self.backend, config_path=self.cfg)
        self.addCleanup(bridge._on_destroy)
        bridge.changed = lambda: None
        before = self.backend.query()
        bridge._last_topology = D.topology_signature(before)
        properties = {'LidIsClosed': True, 'OnBattery': False}
        proxy = SimpleNamespace(get_cached_property=lambda name: D.GLib.Variant('b', properties[name]))
        seat = SimpleNamespace(_lid_proxy=proxy, displays=bridge, can_control_power=lambda: True,
                               power_manager=SimpleNamespace(config={'ac': {'lid_action': 'docked'}}))
        with mock.patch.object(D, 'is_internal_connector', lambda name: name == 'HEADLESS-1'):
            settings.Settings._dock_changed(seat)
            _pump_gtk(.4)
            by_name = {o.name: o for o in self.backend.query()}
            self.assertFalse(by_name['HEADLESS-1'].enabled, bridge.message)
            self.assertEqual((by_name['HEADLESS-2'].enabled, by_name['HEADLESS-2'].x), (True, 0))
            properties['LidIsClosed'] = False
            settings.Settings._dock_changed(seat)
            _pump_gtk(.4)
            self.assertTrue(D.outputs_equivalent(self.backend.query(), before), bridge.message)
        self.assertFalse(self.cfg.exists())

    def test_settings_reenable_output_with_automatic_mode(self):
        import settings
        bridge = settings.Outputs(None, None, False, backend=self.backend)
        bridge.changed = lambda: None
        bridge.refresh(sync=True)
        for enabled in (False, True):
            bridge.edit('select', next(i for i, o in enumerate(bridge.draft_outputs)
                                       if o.name == 'HEADLESS-2'))
            bridge.edit('enable', enabled)
            self.assertTrue(bridge._confirming, bridge.message)
            self.assertTrue(bridge.confirm_changes(), bridge.message)
            self.assertEqual(bridge.get_draft_output('HEADLESS-2').enabled, enabled)

    def test_real_first_sign_in_default_size_in_labwc(self):
        import settings

        class DenseLaptop(D.WlrRandrBackend):
            """A virtual screen reports no size. Give the first one a 14-inch panel's."""
            def query(self):
                outputs = super().query()
                for out in outputs:
                    if out.name == 'HEADLESS-1':
                        out.physical_width, out.physical_height = 302, 189
                return outputs

        self._reset_labwc_outputs(mode1='2880x1800', mode2='1920x1080')
        bridge = settings.Outputs(None, None, True, backend=DenseLaptop(), config_path=self.cfg,
                                  confirm_seconds=2, poll_interval_ms=0)
        bridge.changed = lambda: None
        self.assertTrue(bridge.restore(), bridge.message)
        live = {o.name: o for o in self.backend.query()}
        self.assertEqual((live['HEADLESS-1'].scale_num, live['HEADLESS-1'].logical_size()), (240, (1440, 900)))
        # The second screen moved up against the narrower first one.
        self.assertEqual((live['HEADLESS-2'].scale_num, live['HEADLESS-2'].x), (120, 1440))
        self.assertFalse(self.cfg.exists())
        self.assertFalse(bridge._watchdog.active)
        self.assertFalse(bridge.restore())

    def test_real_hotplug_topology_change_restores_layout_and_scale_in_labwc(self):
        import settings
        self._reset_labwc_outputs(mode1='1920x1200', mode2='3840x2160')
        bridge = settings.Outputs(
            None,
            None,
            True,
            backend=self.backend,
            config_path=self.cfg,
            confirm_seconds=2,
            poll_interval_ms=0,
        )
        bridge.changed = lambda: None
        bridge.refresh(sync=True)

        # User arranges HEADLESS-2 (4K external) on the LEFT at 150% scale (2560x1440),
        # and HEADLESS-1 (laptop) on the RIGHT at 125% scale (1536x960).
        idx_h1 = next(i for i, o in enumerate(bridge.draft_outputs) if o.name == 'HEADLESS-1')
        bridge.edit('select', idx_h1)
        scale_125 = bridge.snapshot()['scale_nums'].index(150)
        bridge.edit('scale', scale_125)

        idx_h2 = next(i for i, o in enumerate(bridge.draft_outputs) if o.name == 'HEADLESS-2')
        bridge.edit('select', idx_h2)
        scale_150 = bridge.snapshot()['scale_nums'].index(180)
        bridge.edit('scale', scale_150)
        bridge.edit('move', 'left')
        self.assertFalse(bridge._confirming, bridge.message)
        self.assertTrue(self.cfg.exists(), bridge.message)

        # Simulate starting undocked (only HEADLESS-1 visible), then hotplugging HEADLESS-2
        # where labwc initialized HEADLESS-1 on left at 100% and HEADLESS-2 on right at 100%!
        self._reset_labwc_outputs(mode1='1920x1200', mode2='3840x2160')
        bridge._last_topology = (('connector', 'HEADLESS-1', '', ''),)
        bridge.connection_changed(hotplug=True)
        deadline = time.monotonic() + 3.0
        while time.monotonic() < deadline:
            _pump_gtk(0.05)
            live = {o.name: o for o in self.backend.query()}
            if live['HEADLESS-2'].scale_num == 180 and live['HEADLESS-2'].x == 0:
                break
        live = {o.name: o for o in self.backend.query()}
        self.assertEqual(live['HEADLESS-2'].scale_num, 180)
        self.assertEqual((live['HEADLESS-2'].x, live['HEADLESS-2'].y), (0, 0))
        self.assertEqual(live['HEADLESS-1'].scale_num, 150)
        self.assertEqual((live['HEADLESS-1'].x, live['HEADLESS-1'].y), (2560, 0))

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

    def test_real_dynamic_rational_scales_roundtrip_and_geometry(self):
        # 1. Verify 4K UHD (3840x2160) dynamic scales, exact integer logical geometry via GDK,
        #    and lossless wl_fixed_t <-> N/120 round-trip across repeating-decimal scales.
        self._reset_labwc_outputs(mode1='3840x2160', mode2='1280x720')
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
            ['100%', '125%', '133%', '150%', '167%', '200%', '250%', '267%', '300%', '333%'],
        )

        gdk_display = D.Gdk.Display.get_default()
        for target_num, exp_logical, exp_int_scale in (
            (160, (2880, 1620), 2),
            (200, (2304, 1296), 2),
            (320, (1440, 810), 3),
            (360, (1280, 720), 3),
        ):
            pane.select_output('HEADLESS-1')
            clicked = False
            for opt, (_, btn) in zip(pane._scale_options, pane._scale_buttons):
                if opt.numerator == target_num:
                    btn.set_active(True)
                    clicked = True
                    break
            self.assertTrue(clicked, f'Scale {target_num}/120 not offered for 3840x2160')
            _pump_gtk(0.04)
            self.assertTrue(pane.apply_changes(), f'apply_changes failed for {target_num}/120')
            _pump_gtk(0.04)
            self.assertTrue(pane.confirm_changes(), f'confirm_changes failed for {target_num}/120')
            _pump_gtk(0.08)

            live = {o.name: o for o in self.backend.query()}
            self.assertEqual(live['HEADLESS-1'].scale_num, target_num)
            self.assertEqual(live['HEADLESS-1'].logical_size(), exp_logical)
            self.assertFalse(pane.has_unsaved_changes())

            # Verify wlroots xdg-output logical geometry and legacy integer wl_output.scale.
            mon = gdk_display.get_monitor_at_point(0, 0)
            geom = mon.get_geometry()
            self.assertEqual((geom.width, geom.height), exp_logical)
            self.assertEqual(mon.get_scale_factor(), exp_int_scale)

        # 2. Verify 3360x2100 accepts 280/120 (7/3 = 233%) -> exact 1440x900, wl_output.scale=3,
        #    and restores cleanly after reset.
        self._reset_labwc_outputs(mode1='3360x2100', mode2='1280x720')
        pane.refresh(sync=True)
        _pump_gtk(0.08)
        self.assertIn(280, [opt.numerator for opt in pane._scale_options])
        for opt, (_, btn) in zip(pane._scale_options, pane._scale_buttons):
            if opt.numerator == 280:
                self.assertEqual(btn.get_label(), '233%')
                btn.set_active(True)
                break
        _pump_gtk(0.04)
        self.assertTrue(pane.apply_changes())
        _pump_gtk(0.04)
        self.assertTrue(pane.confirm_changes())
        _pump_gtk(0.08)

        live_280 = {o.name: o for o in self.backend.query()}
        self.assertEqual(live_280['HEADLESS-1'].scale_num, 280)
        self.assertEqual(live_280['HEADLESS-1'].logical_size(), (1440, 900))
        self.assertFalse(pane.has_unsaved_changes())
        mon = gdk_display.get_monitor_at_point(0, 0)
        geom = mon.get_geometry()
        self.assertEqual((geom.width, geom.height), (1440, 900))
        self.assertEqual(mon.get_scale_factor(), 3)

        # Reset and verify restore() reapplies exact 280/120 (233% -> 1440x900).
        self._reset_labwc_outputs(mode1='3360x2100', mode2='1280x720')
        self.assertEqual({o.name: o for o in self.backend.query()}['HEADLESS-1'].scale_num, 120)
        self.assertTrue(pane.restore())
        _pump_gtk(0.08)
        self.assertEqual({o.name: o for o in self.backend.query()}['HEADLESS-1'].scale_num, 280)
        geom = gdk_display.get_monitor_at_point(0, 0).get_geometry()
        self.assertEqual((geom.width, geom.height), (1440, 900))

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


@unittest.skipUnless(_has_gtk_display(), 'needs a display')
class TestDockedLid(unittest.TestCase):
    def setUp(self):
        import settings as S
        self.cfg = Path(self.enterContext(tempfile.TemporaryDirectory())) / 'displays.json'
        self.backend = FakeBackend(_outputs(
            _sample_output('eDP-1', 3456, 2160, 348, scale=2),
            _sample_output('HDMI-A-1', 3840, 2160, 700, x=1728, scale=1.333333)))
        self.b = S.Outputs(None, None, True, backend=self.backend, config_path=self.cfg,
                           poll_interval_ms=0, use_watchdog=False)
        self.b.changed = lambda: None
        self.addCleanup(self.b._on_destroy)
        self.b._last_topology = D.topology_signature(self.backend.outputs)

    def lid(self, closed):
        with mock.patch.object(self.b, 'connection_changed'):
            self.b.set_docked(closed)
        self.b.check_connection()

    def test_close_reopen(self):
        before = self.backend.query()
        self.lid(True)
        panel, benq = self.backend.outputs
        self.assertFalse(panel.enabled)
        self.assertEqual((benq.enabled, benq.x, benq.scale_num), (True, 0, before[1].scale_num))
        self.b.check_connection()
        self.assertEqual(len(self.backend.apply_calls), 1)
        self.lid(False)
        self.assertTrue(D.outputs_equivalent(self.backend.outputs, before))
        self.assertFalse(self.cfg.exists())

    def test_unplug(self):
        self.lid(True)
        self.backend.outputs.pop()
        self.b.check_connection()
        self.assertTrue(self.backend.outputs[0].enabled)
        self.assertEqual(self.backend.outputs[0].scale_num, 240)

    def test_swap_monitor_while_closed(self):
        self.lid(True)
        self.backend.outputs[1] = _outputs(_sample_output(**ORDINARY_MONITOR))[0]
        self.b.check_connection()
        self.assertFalse(self.backend.outputs[0].enabled)
        self.lid(False)
        self.assertTrue(all(o.enabled for o in self.backend.outputs))
        self.assertEqual(self.backend.outputs[1].name, 'DP-1')
        self.assertFalse(self.cfg.exists())

    def test_battery_and_explicit_suspend_leave_both_displays_alone(self):
        import settings
        for battery, rule in ((True, 'docked'), (False, 'suspend'), (False, 'lock')):
            props = {'LidIsClosed': True, 'OnBattery': battery}
            proxy = SimpleNamespace(get_cached_property=lambda name: D.GLib.Variant('b', props[name]))
            seat = SimpleNamespace(_lid_proxy=proxy, displays=self.b, can_control_power=lambda: True,
                                   power_manager=SimpleNamespace(config={'ac': {'lid_action': rule}}))
            settings.Settings._dock_changed(seat)
            self.assertFalse(self.b._docked)
            self.assertFalse(self.b._debounce_id)

    def test_no_external_or_failed_transaction(self):
        self.backend.outputs[1].enabled = False
        self.lid(True)
        self.assertFalse(self.backend.apply_calls)
        self.backend.outputs[1].enabled = True
        self.backend.fail_next_dryrun = 'refused'
        self.b.check_connection()
        self.assertTrue(self.backend.outputs[0].enabled)
        self.assertFalse(self.cfg.exists())


if __name__ == '__main__':
    unittest.main(verbosity=2)
