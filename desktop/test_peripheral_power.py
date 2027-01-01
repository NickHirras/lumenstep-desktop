#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit tests for stylus, USI/Wacom digitizer and wireless input battery telemetry."""
from __future__ import annotations

import json
import os
from pathlib import Path
import sys
import tempfile
import time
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
        self.memory = {}
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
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
            self.sysfs, digitizer_present=True, memory=self.memory,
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
            self.sysfs, digitizer_present=True, memory=self.memory,
        )
        st_live = snap_live['stylus']
        self.assertTrue(st_live['hasBattery'])
        self.assertFalse(st_live['awaitingProximity'])
        self.assertFalse(st_live['cached'])
        self.assertEqual(st_live['capacity'], 78)
        self.assertEqual(st_live['shortStatus'], '78%')
        self.assertEqual(st_live['status'], '78%')

        # Batteries desktop widget also humanizes ELAN I2C-HID stylus cleanly.
        widget_devs = batteries_widget.read_power_supply_devices(self.sysfs)
        self.assertEqual([d['name'] for d in widget_devs], ['Laptop', 'Stylus'])

        # 3. User lifts pen away from screen to open Quick Settings (present drops to 0).
        _write(usi / 'present', '0\n')
        _write(usi / 'status', 'Unknown\n')
        _write(usi / 'capacity', '0\n')
        snap_cached = peripheral_power.read_peripheral_batteries(
            self.sysfs, digitizer_present=True, memory=self.memory,
        )
        st_cached = snap_cached['stylus']
        self.assertTrue(st_cached['hasBattery'])
        self.assertTrue(st_cached['cached'])
        self.assertEqual(st_cached['capacity'], 78)
        # Just lifted, the reading is current. Ten minutes on, it says how old it is.
        self.assertEqual(st_cached['status'], '78%')
        later = peripheral_power.read_peripheral_batteries(
            self.sysfs, digitizer_present=True, memory=self.memory, now=time.time() + 12 * 60,
        )['stylus']
        self.assertEqual(later['status'], '78% · Read 12 min ago')
        self.assertEqual(later['tone'], 'held')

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
            self.sysfs, bluetooth_state=bt_state, digitizer_present=True,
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

    def supply(self, name, **values):
        entry = self.sysfs / name
        for key, value in dict(dict(type='Battery', scope='Device', present='1'), **values).items():
            if value is None:
                (entry / key).unlink(missing_ok=True)
            else:
                _write(entry / key, f'{value}\n')
        return entry

    def read(self, now=1_000_000.0, **kwargs):
        return peripheral_power.read_peripheral_batteries(self.sysfs, memory=self.memory, now=now, **kwargs)

    def bluetooth(self, *devices):
        return {'powered': True, 'connected': list(devices)}

    def test_a_step_device_has_words_and_no_figure_of_its_own(self):
        self.supply('hidpp_battery_0', capacity_level='Normal', status='Discharging', model_name='M720 Triathlon Mouse')
        [mouse] = self.read()['devices']
        self.assertEqual((mouse['capacity'], mouse['steps'], mouse['level']), (None, True, 'good'))
        self.assertEqual((mouse['figure'], mouse['tone'], mouse['words']), ('Good', 'none', ''))
        self.assertEqual(mouse['note'], 'This mouse reports its battery in steps')
        self.assertEqual(mouse['spoken'], 'M720 Triathlon Mouse, battery good')
        self.supply('hidpp_battery_0', capacity_level='Low', capacity='0')
        [mouse] = self.read()['devices']
        self.assertEqual((mouse['figure'], mouse['words'], mouse['low']), ('Low', 'Low battery', True))
        self.supply('hidpp_battery_0', capacity_level='Critical')
        [mouse] = self.read()['devices']
        self.assertEqual((mouse['figure'], mouse['words'], mouse['critical']), ('Very low', 'Very low battery', True))

    def test_bluetooth_alone_cannot_say_whether_it_charges(self):
        item = dict(path='/dev/hp', address='AA:BB:CC:DD:EE:01', name='Studio Headphones',
                    category='headphones', battery=100)
        [device] = self.read(bluetooth_state=self.bluetooth(item))['devices']
        self.assertIsNone(device['charging'])
        self.assertEqual((device['words'], device['full'], device['opens']), ('', False, 'bluetooth'))
        # Still connected with no level: the last one is held. Never read: it has no battery to list.
        silent = dict(item, battery=None)
        [device] = self.read(now=1_000_900.0, bluetooth_state=self.bluetooth(silent))['devices']
        self.assertEqual((device['capacity'], device['words'], device['tone']), (100, 'Read 15 min ago', 'held'))
        self.memory.clear()
        self.assertEqual(self.read(bluetooth_state=self.bluetooth(silent))['devices'], [])

    def test_a_connected_mouse_keeps_its_reading_and_a_gone_one_leaves(self):
        entry = self.supply('hid-dc:2c:26:11:22:33-battery', capacity='14', status='Discharging',
                            model_name='MX Master 3S')
        [mouse] = self.read()['devices']
        self.assertEqual((mouse['words'], mouse['tone'], mouse['figure']), ('Low battery', 'low', '14%'))
        self.assertEqual(mouse['spoken'], 'MX Master 3S, battery 14 percent, low')
        self.assertEqual(mouse['opens'], 'mouse')
        self.supply(entry.name, present='0', capacity=None)
        [mouse] = self.read(now=1_000_300.0)['devices']
        self.assertEqual((mouse['words'], mouse['held'], mouse['capacity']), ('Low battery', False, 14))
        [mouse] = self.read(now=1_000_720.0)['devices']
        self.assertEqual((mouse['words'], mouse['tone'], mouse['readAt']), ('Read 12 min ago', 'held', 1_000_000.0))
        self.assertEqual(mouse['spoken'], 'MX Master 3S, battery 14 percent, low, read 12 minutes ago')
        with patch.object(peripheral_power.clock_format, 'format_time', return_value='9:31 AM'):
            [mouse] = self.read(now=1_007_200.0)['devices']
        self.assertEqual(mouse['words'], 'Read at 9:31 AM')
        for file in entry.iterdir():
            file.unlink()
        entry.rmdir()
        self.assertEqual(self.read()['devices'], [])

    def test_unread_charging_charged_very_low_and_estimate(self):
        self.supply('hid-0005:046D:B001.0001-battery', model_name='Keychron K3', status='Unknown', capacity=None)
        [keyboard] = self.read()['devices']
        self.assertTrue(keyboard['unread'])
        self.assertEqual((keyboard['capacity'], keyboard['figure'], keyboard['tone']), (None, '', 'none'))
        self.assertEqual(keyboard['words'], 'Battery level not read yet')
        self.assertEqual(keyboard['spoken'], 'Keychron K3, battery level not read yet')
        for status, capacity, words, tone in (
                ('Charging', '64', 'Charging', 'filling'), ('Full', '100', 'Charged', 'plenty'),
                ('Discharging', '100', 'Charged', 'plenty'), ('Discharging', '10', 'Very low battery', 'critical'),
                ('Discharging', '62', '', 'plenty')):
            self.supply('hid-0005:046D:B001.0001-battery', status=status, capacity=capacity)
            [keyboard] = self.read()['devices']
            self.assertEqual((keyboard['words'], keyboard['tone']), (words, tone), (status, capacity))
        with patch.object(peripheral_power.battery_outlook, 'phrase', return_value='About 3 weeks left'):
            [keyboard] = self.read()['devices']
            self.assertEqual(keyboard['words'], 'About 3 weeks left')
            self.assertEqual(keyboard['spoken'], 'Keychron K3, battery 62 percent, about 3 weeks left')
            self.supply('hid-0005:046D:B001.0001-battery', capacity='12')
            [keyboard] = self.read()['devices']
            self.assertEqual((keyboard['words'], keyboard['estimate']), ('Low battery', 'About 3 weeks left'))

    def test_having_charged_is_remembered_across_a_reconnect(self):
        self.supply('hid-0005:046D:B002.0001-battery', model_name='Magic Keyboard', capacity='50',
                    status='Charging')
        [first] = self.read()['devices']
        # The same keyboard comes back with another instance number.
        old = self.sysfs / 'hid-0005:046D:B002.0001-battery'
        old.rename(self.sysfs / 'hid-0005:046D:B002.0009-battery')
        self.supply('hid-0005:046D:B002.0009-battery', status='Discharging')
        [again] = self.read()['devices']
        self.assertEqual(again['id'], first['id'])
        self.assertTrue(again['rechargeable'])

    def test_a_receiver_and_bluetooth_show_one_device(self):
        self.supply('hidpp_battery_0', model_name='MX Master 3S', serial_number='4082-1a-2b',
                    capacity='40', status='Discharging')
        item = dict(path='/dev/m', address='DC:2C:26:11:22:33', name='MX Master 3S', category='mouse', battery=45)
        [mouse] = self.read(bluetooth_state=self.bluetooth(item))['devices']
        self.assertEqual((mouse['capacity'], mouse['charging'], mouse['source']), (40, False, 'sysfs'))
        # Unplugging the receiver leaves the same device, known by both its names.
        for file in (self.sysfs / 'hidpp_battery_0').iterdir():
            file.unlink()
        (self.sysfs / 'hidpp_battery_0').rmdir()
        [alone] = self.read(bluetooth_state=self.bluetooth(item))['devices']
        self.assertEqual(alone['id'], mouse['id'])
        # Two of one model are two devices.
        twin = dict(item, path='/dev/n', address='DC:2C:26:11:22:44')
        self.assertEqual(len(self.read(bluetooth_state=self.bluetooth(item, twin))['devices']), 2)

    def test_very_low_then_low_then_lowest_and_no_level_last(self):
        made_up = dict(devices=[
            dict(name='Unread', category='keyboard', unread=True),
            dict(name='Steps', category='mouse', level='good'),
            dict(name='Plenty', category='mouse', capacity=62),
            dict(name='Fuller', category='keyboard', capacity=84),
            dict(name='Low', category='mouse', capacity=18),
            dict(name='Lumen Pen', category='stylus', capacity=78, readAgo=720),
            dict(name='Very low', category='mouse', level='critical'),
        ])
        with patch.dict(os.environ, {'LUMEN_TEST_PERIPHERAL_POWER': json.dumps(made_up)}):
            snap = peripheral_power.read_peripheral_batteries()
        self.assertEqual([d['name'] for d in snap['devices']],
                         ['Very low', 'Low', 'Plenty', 'Lumen Pen', 'Fuller', 'Steps', 'Unread'])
        pen = snap['byCategory']['stylus'][0]
        self.assertEqual((pen['words'], pen['tone']), ('Read 12 min ago', 'held'))
        self.assertEqual(pen['spoken'], 'Lumen Pen, battery 78 percent, read 12 minutes ago')

    def test_memory_is_private_written_on_change_and_never_the_hosts(self):
        path = peripheral_power.memory_path()
        self.assertNotIn(str(Path.home() / '.local'), str(path))
        path.unlink(missing_ok=True)
        self.assertFalse(peripheral_power.save_memory({}))
        self.assertFalse(path.exists())
        self.supply('hid-dc:2c:26:11:22:33-battery', capacity='62', status='Discharging')
        reader = peripheral_power.Batteries()
        reader.read(self.sysfs)
        self.assertEqual(path.stat().st_mode & 0o777, 0o600)
        written = path.stat().st_ino
        reader.read(self.sysfs)
        self.assertEqual(path.stat().st_ino, written, 'an unchanged reading writes nothing')
        [key] = reader.memory
        with reader.lock:
            reader.memory[key]['noticed'] = 'low'
        reader.save()
        self.assertNotEqual(path.stat().st_ino, written)
        self.assertEqual(peripheral_power.load_memory()[key]['noticed'], 'low')
        # A new session holds the reading of a device that stays silent.
        self.supply('hid-dc:2c:26:11:22:33-battery', present='0')
        [device] = peripheral_power.Batteries().read(self.sysfs)['devices']
        self.assertEqual(device['capacity'], 62)
        # A preview neither reads nor writes it, and three months forget a device.
        self.assertTrue(peripheral_power.Batteries(persist=False).read(self.sysfs)['devices'][0]['unread'])
        memory = peripheral_power.load_memory()
        peripheral_power.read_peripheral_batteries(self.sysfs / 'none', memory=memory,
                                                   now=time.time() + 91 * 86400)
        self.assertEqual(memory, {})

if __name__ == '__main__':
    unittest.main()
