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


if __name__ == '__main__':
    unittest.main()
