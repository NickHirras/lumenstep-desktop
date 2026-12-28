# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit tests for hardware auto-rotation math, IIO fallback, and controller policy."""
from __future__ import annotations

import json
import os
from pathlib import Path
import stat
import sys
import tempfile
from types import SimpleNamespace
import unittest
import unittest.mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate()

import autorotate as ar


class AutoRotateTests(unittest.TestCase):
    def test_accel_vector_and_mount_matrix(self):
        self.assertEqual(ar.accel_to_orientation(0.0, -9.8, 0.0), 'normal')
        self.assertEqual(ar.accel_to_orientation(0.0, 9.8, 0.0), 'bottom-up')
        self.assertEqual(ar.accel_to_orientation(-9.8, 0.0, 0.0), 'left-up')
        self.assertEqual(ar.accel_to_orientation(9.8, 0.0, 0.0), 'right-up')
        # Flat on table is ignored to avoid unwanted rotations.
        self.assertIsNone(ar.accel_to_orientation(0.1, 0.1, 9.8))

        with tempfile.TemporaryDirectory() as tmp:
            dev = Path(tmp) / 'iio:device0'
            dev.mkdir()
            (dev / 'in_accel_x_raw').write_text('0\n', encoding='utf-8')
            (dev / 'in_accel_y_raw').write_text('1000\n', encoding='utf-8')
            (dev / 'in_accel_z_raw').write_text('0\n', encoding='utf-8')
            (dev / 'in_accel_scale').write_text('0.00981\n', encoding='utf-8')
            # Invert Y with mount_matrix so raw +Y reads as normal landscape.
            (dev / 'mount_matrix').write_text('1, 0, 0; 0, -1, 0; 0, 0, 1\n', encoding='utf-8')
            self.assertEqual(ar.find_iio_accelerometer(Path(tmp)), dev)
            self.assertEqual(ar.read_iio_orientation(dev), 'normal')

    def test_controller_lock_rotation_and_persistence(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            cfg = root / 'autorotate.json'
            applied: list[str] = []
            desktop = SimpleNamespace(settings=None)
            ctrl = ar.AutoRotateController(
                desktop,
                runtime=root,
                personal=True,
                config_path=cfg,
                iio_root=root / 'no-iio',
                apply_transform=lambda _out, tr: (applied.append(tr), True)[1],
            )
            self.assertFalse(ctrl.available)
            self.assertEqual(ctrl._iio_timer, 0)

            ctrl.available = True
            self.assertTrue(ctrl.handle_orientation('left-up', immediate=True))
            self.assertEqual(applied, ['90'])
            self.assertEqual(ctrl.transform, '90')

            # Locking rotation stops subsequent flips and saves 0600 preference.
            ctrl.set_enabled(False)
            self.assertEqual(stat.S_IMODE(cfg.stat().st_mode), 0o600)
            self.assertFalse(ctrl.handle_orientation('right-up', immediate=True))
            self.assertEqual(applied, ['90'])
            self.assertFalse(ar.load_enabled(cfg))

            # Screen lock also pauses automatic rotation.
            ctrl.set_enabled(True)
            ctrl._locked = True
            self.assertFalse(ctrl.handle_orientation('bottom-up', immediate=True))
            self.assertEqual(applied, ['90'])
            ctrl.shutdown()

    def controller(self, desktop, **more):
        root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        ctrl = ar.AutoRotateController(desktop, runtime=root, personal=False, iio_root=root / 'none', **more)
        self.addCleanup(ctrl.shutdown)
        ctrl.available = True
        return ctrl

    @unittest.skipIf(ar.GLib is None, 'needs GLib')
    def test_the_panel_never_waits_for_the_sensor(self):
        class Sensor:
            """Answers when the test says so, and fails at waiting."""
            def __init__(self): self.asked, self.fail = [], False
            def call_sync(self, name, *_): raise AssertionError(f'{name} held up the panel')
            def call(self, name, _args, _flags, _timeout, _cancel, answered, claim):
                self.asked.append((name, answered, claim))
            def call_finish(self, _answer):
                if self.fail:
                    raise ar.GLib.Error('no answer')
            def get_cached_property(self, _name): return ar.GLib.Variant('s', 'left-up')
            def answer(self, at=-1): self.asked[at][1](self, None, self.asked[at][2])
            def disconnect(self, *_): pass
        applied = []
        ctrl = self.controller(SimpleNamespace(settings=None),
                               apply_transform=lambda _out, tr: (applied.append(tr), True)[1])
        sensor = ctrl._proxy = Sensor()
        ctrl._backend = 'dbus'
        ctrl._sync_polling()
        ctrl._sync_polling()
        self.assertEqual([name for name, *_ in sensor.asked], ['ClaimAccelerometer'])
        sensor.answer()
        self.assertEqual(ctrl._latest, 'left-up')
        # Turned off and on again before the first answers arrive: only the last one counts.
        ctrl.set_enabled(False)
        ctrl.set_enabled(True)
        self.assertEqual([name for name, *_ in sensor.asked],
                         ['ClaimAccelerometer', 'ReleaseAccelerometer', 'ClaimAccelerometer'])
        sensor.fail = True
        sensor.answer(1)
        self.assertTrue(ctrl._claimed)
        sensor.answer(2)
        self.assertFalse(ctrl._claimed, 'a sensor that did not answer is asked again')
        ctrl._sync_polling()
        self.assertEqual(len(sensor.asked), 4)

    @unittest.skipIf(ar.GLib is None, 'needs GLib')
    def test_turning_again_while_the_display_still_turns_ends_the_right_way_up(self):
        turns = []
        displays = SimpleNamespace(apply_auto_rotation=lambda _out, tr, finished: (turns.append((tr, finished)), True)[1])
        ctrl = self.controller(SimpleNamespace(settings=SimpleNamespace(displays=displays)))
        ctrl.handle_orientation('left-up', immediate=True)
        ctrl.handle_orientation('right-up', immediate=True)
        ctrl.handle_orientation('normal', immediate=True)
        self.assertEqual([tr for tr, _ in turns], ['90'], 'one turn at a time')
        with unittest.mock.patch.object(ar.GLib, 'timeout_add', side_effect=lambda _ms, act, *a: act(*a) and 1 or 1):
            turns[0][1](True)
        self.assertEqual([tr for tr, _ in turns], ['90', 'normal'])
        turns[1][1](True)
        self.assertEqual((ctrl.orientation, ctrl.transform), ('normal', 'normal'))


if __name__ == '__main__':
    unittest.main()
