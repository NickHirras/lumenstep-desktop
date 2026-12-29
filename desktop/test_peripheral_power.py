#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit tests for stylus, USI/Wacom digitizer and wireless input battery telemetry."""
from __future__ import annotations

import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate()

import bluetooth
import peripheral_power
from widget_bundles.batteries import plugin as batteries_widget


def _write(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding='utf-8')


class PeripheralPowerTests(unittest.TestCase):
    def setUp(self):
        peripheral_power.clear_stylus_cache()
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.addCleanup(peripheral_power.clear_stylus_cache)
        self.root = Path(tmp.name)
        self.sysfs = self.root / 'power_supply'
        self.sysfs.mkdir()

    def test_flex_5i_usi_i2c_hid_awaiting_live_and_cached_after_lift(self):
        """A Chromebook / Flex 5i I2C-HID USI controller exposes battery only on pen proximity,
        and retains the last reading once the pen lifts away from the glass."""
        # Laptop main battery must never appear as a peripheral.
        bat0 = self.sysfs / 'BAT0'
        _write(bat0 / 'type', 'Battery\n')
        _write(bat0 / 'scope', 'System\n')
        _write(bat0 / 'present', '1\n')
        _write(bat0 / 'status', 'Discharging\n')
        _write(bat0 / 'capacity', '84\n')

        # ELAN I2C-HID touchscreen + USI digitizer (bus 0018 = BUS_I2C).
        usi = self.sysfs / 'hid-0018:04F3:2C82.0001-battery'
        _write(usi / 'type', 'Battery\n')
        _write(usi / 'scope', 'Device\n')
        _write(usi / 'model_name', 'ELAN9008:00 04F3:2C82\n')
        _write(usi / 'device/input/input14/name', 'ELAN9008:00 04F3:2C82 Touchscreen\n')
        _write(usi / 'device/input/input15/name', 'ELAN9008:00 04F3:2C82 Stylus\n')

        # 1. Fresh boot before the pen has touched the display: present=0, capacity=0, Unknown.
        _write(usi / 'present', '0\n')
        _write(usi / 'status', 'Unknown\n')
        _write(usi / 'capacity', '0\n')
        snap = peripheral_power.read_peripheral_batteries(
            self.sysfs, digitizer_present=True, persist_cache=False,
        )
        st = snap['stylus']
        self.assertTrue(st['present'])
        self.assertFalse(st['hasBattery'])
        self.assertTrue(st['batterySupported'])
        self.assertTrue(st['awaitingProximity'])
        self.assertEqual(st['name'], 'Stylus')
        self.assertNotIn('04F3', st['name'])
        self.assertNotIn('ELAN9008', st['name'])
        self.assertIn('Touch the screen with your pen', st['status'])

        # 2. Pen enters proximity and reports 78%.
        _write(usi / 'present', '1\n')
        _write(usi / 'status', 'Discharging\n')
        _write(usi / 'capacity', '78\n')
        snap_live = peripheral_power.read_peripheral_batteries(
            self.sysfs, digitizer_present=True, persist_cache=False,
        )
        st_live = snap_live['stylus']
        self.assertTrue(st_live['hasBattery'])
        self.assertFalse(st_live['awaitingProximity'])
        self.assertFalse(st_live['cached'])
        self.assertEqual(st_live['capacity'], 78)
        self.assertEqual(st_live['shortStatus'], '78%')
        self.assertEqual(st_live['status'], '78% · Ready')

        # Batteries desktop widget also humanizes ELAN I2C-HID stylus cleanly.
        widget_devs = batteries_widget.read_power_supply_devices(self.sysfs)
        self.assertEqual([d['name'] for d in widget_devs], ['Laptop', 'Stylus'])

        # 3. User lifts pen away from screen to open Quick Settings (present drops to 0).
        _write(usi / 'present', '0\n')
        _write(usi / 'status', 'Unknown\n')
        _write(usi / 'capacity', '0\n')
        snap_cached = peripheral_power.read_peripheral_batteries(
            self.sysfs, digitizer_present=True, persist_cache=False,
        )
        st_cached = snap_cached['stylus']
        self.assertTrue(st_cached['hasBattery'])
        self.assertTrue(st_cached['cached'])
        self.assertEqual(st_cached['capacity'], 78)
        self.assertIn('Last read on screen', st_cached['status'])

    def test_thinkpad_z16_wacom_aes_and_ble_precision_pen_plus_wireless_peripherals(self):
        """ThinkPad Wacom AES + Bluetooth BLE Precision Pen 2 + wireless keyboard/mouse/trackpad."""
        # Wacom AES battery charging at 64%
        wacom = self.sysfs / 'wacom_battery_0'
        _write(wacom / 'type', 'Battery\n')
        _write(wacom / 'scope', 'Device\n')
        _write(wacom / 'present', '1\n')
        _write(wacom / 'status', 'Charging\n')
        _write(wacom / 'capacity', '64\n')
        _write(wacom / 'model_name', 'Wacom HID 527F Pen\n')

        # Logitech HID++ wireless mouse with low battery (14%) and duplicate MAC in BlueZ
        mouse = self.sysfs / 'hid-dc:2c:26:11:22:33-battery'
        _write(mouse / 'type', 'Battery\n')
        _write(mouse / 'scope', 'Device\n')
        _write(mouse / 'present', '1\n')
        _write(mouse / 'status', 'Discharging\n')
        _write(mouse / 'capacity', '14\n')
        _write(mouse / 'model_name', 'MX Master 3S\n')

        bt_state = {
            'present': True,
            'powered': True,
            'connected': [
                {
                    'path': '/org/bluez/hci0/dev_DC_2C_26_11_22_33',
                    'address': 'DC:2C:26:11:22:33',
                    'name': 'MX Master 3S',
                    'category': bluetooth.classify_device('input-mouse', 'MX Master 3S'),
                    'battery': 15,
                },
                {
                    'path': '/org/bluez/hci0/dev_AA_BB_CC_00_11_22',
                    'address': 'AA:BB:CC:00:11:22',
                    'name': 'Keychron K3',
                    'category': bluetooth.classify_device('input-keyboard', 'Keychron K3'),
                    'battery': 82,
                },
                {
                    'path': '/org/bluez/hci0/dev_AA_BB_CC_00_11_44',
                    'address': 'AA:BB:CC:00:11:44',
                    'name': 'Magic Trackpad',
                    'category': bluetooth.classify_device('input-mouse', 'Magic Trackpad'),
                    'battery': 91,
                },
            ],
            'paired': [
                {
                    'path': '/org/bluez/hci0/dev_AA_BB_CC_99_88_77',
                    'address': 'AA:BB:CC:99:88:77',
                    'name': 'Lenovo Precision Pen 2',
                    'category': bluetooth.classify_device('input-tablet', 'Lenovo Precision Pen 2'),
                    'battery': 88,
                },
            ],
        }
        self.assertEqual(bluetooth.classify_device('input-tablet', 'Generic Tablet'), 'stylus')
        self.assertEqual(bluetooth.classify_device('', 'Lenovo Precision Pen 2'), 'stylus')

        snap = peripheral_power.read_peripheral_batteries(
            self.sysfs, bluetooth_state=bt_state, digitizer_present=True, persist_cache=False,
        )
        # MX Master 3S deduplicated by MAC address.
        names = [d['name'] for d in snap['devices']]
        self.assertEqual(names.count('MX Master 3S'), 1)
        self.assertIn('Keychron K3', [d['name'] for d in snap['byCategory']['keyboard']])
        self.assertIn('MX Master 3S', [d['name'] for d in snap['byCategory']['mouse']])
        self.assertIn('Magic Trackpad', [d['name'] for d in snap['byCategory']['touchpad']])
        self.assertEqual(len(snap['byCategory']['stylus']), 2)
        # Live in-proximity Wacom reading leads over idle paired BLE reading.
        self.assertTrue(snap['stylus']['charging'])
        self.assertEqual(snap['stylus']['capacity'], 64)
        self.assertEqual(snap['stylus']['shortStatus'], 'Charging · 64%')

    def test_runtime_cache_persists_across_reads(self):
        run_dir = self.root / 'runtime'
        run_dir.mkdir(mode=0o700)
        usi = self.sysfs / 'hid-0018:27C6:0E00.0001-battery'
        _write(usi / 'type', 'Battery\n')
        _write(usi / 'scope', 'Device\n')
        _write(usi / 'present', '1\n')
        _write(usi / 'status', 'Discharging\n')
        _write(usi / 'capacity', '16\n')

        with patch.dict(os.environ, {'LUMEN_RUN': str(run_dir)}):
            snap1 = peripheral_power.read_peripheral_batteries(None, persist_cache=True)
            # Without pointing sysfs=None at self.sysfs, patch SYS_POWER_SUPPLY:
            with patch.object(peripheral_power, 'SYS_POWER_SUPPLY', self.sysfs):
                snap1 = peripheral_power.read_peripheral_batteries(persist_cache=True)
                self.assertEqual(snap1['stylus']['capacity'], 16)
                self.assertTrue(snap1['stylus']['low'])
                self.assertEqual(snap1['stylus']['shortStatus'], 'Low · 16%')

                # Simulate new process (clear in-memory cache) after pen lifted.
                peripheral_power.clear_stylus_cache()
                _write(usi / 'present', '0\n')
                _write(usi / 'capacity', '0\n')
                _write(usi / 'status', 'Unknown\n')
                snap2 = peripheral_power.read_peripheral_batteries(persist_cache=True)
                self.assertEqual(snap2['stylus']['capacity'], 16)
                self.assertTrue(snap2['stylus']['cached'])
                self.assertTrue(snap2['stylus']['low'])


if __name__ == '__main__':
    unittest.main()
