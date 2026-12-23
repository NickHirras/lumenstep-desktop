# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit and GTK3 integration tests for desktop/power.py."""
import json
import os
from pathlib import Path
import socket
import sys
import tempfile
import time
import types
import unittest
from unittest import mock

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import gi
gi.require_version('Gtk', '3.0')
from gi.repository import Gtk, GLib

sys.path.insert(0, str(Path(__file__).resolve().parent))
import power


def _write(path, text):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding='utf-8')


def _pump_gtk(duration=0.0):
    deadline = time.monotonic() + duration
    while True:
        while Gtk.events_pending():
            Gtk.main_iteration_do(False)
        if time.monotonic() >= deadline:
            break
        time.sleep(0.01)


class _SeatControlServer:
    def __init__(self, runtime_dir):
        self.path = Path(runtime_dir) / 'seat-control'
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM)
        self.sock.bind(str(self.path))
        self.sock.setblocking(False)

    def drain(self):
        messages = []
        while True:
            try:
                messages.append(self.sock.recv(256))
            except BlockingIOError:
                break
        return messages

    def close(self):
        self.sock.close()
        self.path.unlink(missing_ok=True)


class SysfsReadTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.sysfs = self.root / 'sys'
        self.procfs = self.root / 'proc'
        self.sysfs.mkdir()
        self.procfs.mkdir()

    def tearDown(self):
        self.tmp.cleanup()

    def test_no_power_hardware(self):
        state = power.read_power_state(self.sysfs, self.procfs)
        self.assertFalse(state['battery']['present'])
        self.assertIsNone(state['battery']['ac_online'])
        self.assertEqual(power.format_battery(state['battery']), 'No battery detected')
        self.assertIsNone(state['backlight'])
        self.assertEqual(state['lid'], {'present': False, 'state': None})
        self.assertEqual(power.format_lid(state['lid']), 'Not present')

    def test_ac_only_no_battery(self):
        _write(self.sysfs / 'class/power_supply/AC/type', 'Mains\n')
        _write(self.sysfs / 'class/power_supply/AC/online', '1\n')
        bat = power.read_battery(self.sysfs)
        self.assertFalse(bat['present'])
        self.assertTrue(bat['ac_online'])
        self.assertEqual(power.format_battery(bat), 'AC power (no battery)')

    def test_ignores_device_scope_and_absent_batteries(self):
        _write(self.sysfs / 'class/power_supply/hidpp_battery_0/type', 'Battery\n')
        _write(self.sysfs / 'class/power_supply/hidpp_battery_0/scope', 'Device\n')
        _write(self.sysfs / 'class/power_supply/hidpp_battery_0/capacity', '55\n')
        _write(self.sysfs / 'class/power_supply/BAT0/type', 'Battery\n')
        _write(self.sysfs / 'class/power_supply/BAT0/present', '0\n')
        _write(self.sysfs / 'class/power_supply/BAT0/capacity', '99\n')
        bat = power.read_battery(self.sysfs)
        self.assertFalse(bat['present'])

    def test_single_battery_and_fallbacks(self):
        _write(self.sysfs / 'class/power_supply/AC/type', 'Mains\n')
        _write(self.sysfs / 'class/power_supply/AC/online', '1\n')
        _write(self.sysfs / 'class/power_supply/BAT0/type', 'Battery\n')
        _write(self.sysfs / 'class/power_supply/BAT0/present', '1\n')
        _write(self.sysfs / 'class/power_supply/BAT0/status', 'Not charging\n')
        _write(self.sysfs / 'class/power_supply/BAT0/energy_now', '30000\n')
        _write(self.sysfs / 'class/power_supply/BAT0/energy_full', '40000\n')
        bat = power.read_battery(self.sysfs)
        self.assertTrue(bat['present'])
        self.assertEqual(bat['capacity'], 75)
        self.assertEqual(bat['status'], 'Not charging')
        self.assertEqual(power.format_battery(bat), '75% · Plugged in, not charging')

        _write(self.sysfs / 'class/power_supply/BAT0/capacity', '104\n')
        _write(self.sysfs / 'class/power_supply/BAT0/status', 'Full\n')
        bat = power.read_battery(self.sysfs)
        self.assertEqual(bat['capacity'], 100)
        self.assertEqual(power.format_battery(bat), '100% · Full')

    def test_multi_battery_energy_weighted(self):
        _write(self.sysfs / 'class/power_supply/BAT0/type', 'Battery\n')
        _write(self.sysfs / 'class/power_supply/BAT0/status', 'Full\n')
        _write(self.sysfs / 'class/power_supply/BAT0/energy_now', '20000\n')
        _write(self.sysfs / 'class/power_supply/BAT0/energy_full', '20000\n')
        _write(self.sysfs / 'class/power_supply/BAT1/type', 'Battery\n')
        _write(self.sysfs / 'class/power_supply/BAT1/status', 'Charging\n')
        _write(self.sysfs / 'class/power_supply/BAT1/energy_now', '20000\n')
        _write(self.sysfs / 'class/power_supply/BAT1/energy_full', '80000\n')
        bat = power.read_battery(self.sysfs)
        self.assertTrue(bat['present'])
        self.assertEqual(bat['status'], 'Charging')
        self.assertEqual(bat['capacity'], 40)

    def test_time_estimates_sysfs_energy_charge_and_thresholds(self):
        # Energy-based discharging: 30 Wh / 24 W = 1.25 hr = 1 hr 15 min.
        _write(self.sysfs / 'class/power_supply/BAT0/type', 'Battery\n')
        _write(self.sysfs / 'class/power_supply/BAT0/status', 'Discharging\n')
        _write(self.sysfs / 'class/power_supply/BAT0/energy_now', '30000000\n')
        _write(self.sysfs / 'class/power_supply/BAT0/energy_full', '40000000\n')
        _write(self.sysfs / 'class/power_supply/BAT0/power_now', '24000000\n')
        bat = power.read_battery(self.sysfs)
        self.assertEqual(bat['time_to_empty'], 4500)
        self.assertIsNone(bat['time_to_full'])
        self.assertEqual(power.format_battery(bat), '75% · 1 hr 15 min left')

        # Energy-based charging with 80% end threshold: (32 - 20) Wh / 14.4 W = 50 min.
        _write(self.sysfs / 'class/power_supply/BAT0/status', 'Charging\n')
        _write(self.sysfs / 'class/power_supply/BAT0/energy_now', '20000000\n')
        _write(self.sysfs / 'class/power_supply/BAT0/power_now', '14400000\n')
        _write(self.sysfs / 'class/power_supply/BAT0/charge_control_end_threshold', '80\n')
        bat = power.read_battery(self.sysfs)
        self.assertEqual(bat['time_to_full'], 3000)
        self.assertEqual(power.format_battery(bat), '50% · 50 min until full')

        # Charge-based battery with signed current_now / current_avg preference.
        for name in ('energy_now', 'energy_full', 'power_now', 'charge_control_end_threshold'):
            (self.sysfs / f'class/power_supply/BAT0/{name}').unlink()
        _write(self.sysfs / 'class/power_supply/BAT0/status', 'Discharging\n')
        _write(self.sysfs / 'class/power_supply/BAT0/charge_now', '1500000\n')
        _write(self.sysfs / 'class/power_supply/BAT0/charge_full', '3000000\n')
        _write(self.sysfs / 'class/power_supply/BAT0/current_now', '-3000000\n')
        _write(self.sysfs / 'class/power_supply/BAT0/current_avg', '-2000000\n')
        bat = power.read_battery(self.sysfs)
        self.assertEqual(bat['time_to_empty'], 2700)
        self.assertEqual(power.format_battery(bat), '50% · 45 min left')

    def test_upower_display_device_and_rate_smoothing(self):
        _write(self.sysfs / 'class/power_supply/BAT0/type', 'Battery\n')
        _write(self.sysfs / 'class/power_supply/BAT0/status', 'Discharging\n')
        _write(self.sysfs / 'class/power_supply/BAT0/energy_now', '30000000\n')
        _write(self.sysfs / 'class/power_supply/BAT0/energy_full', '40000000\n')
        _write(self.sysfs / 'class/power_supply/BAT0/power_now', '60000000\n')

        bus = mock.Mock()
        bus.call_sync.return_value = GLib.Variant(
            '(a{sv})',
            ({
                'State': GLib.Variant('u', 2),
                'TimeToEmpty': GLib.Variant('x', 5100),
                'TimeToFull': GLib.Variant('x', 0),
            },),
        )
        bat = power.read_battery(self.sysfs, bus=bus)
        self.assertEqual(bat['time_to_empty'], 5100)
        self.assertEqual(power.format_battery(bat), '75% · 1 hr 25 min left')

        # Unsettled UPower (TimeToEmpty == 0) falls back to sysfs; zero draw falls back to state label.
        bus.call_sync.return_value = GLib.Variant(
            '(a{sv})',
            ({'State': GLib.Variant('u', 2), 'TimeToEmpty': GLib.Variant('x', 0)},),
        )
        _write(self.sysfs / 'class/power_supply/BAT0/power_now', '0\n')
        bat = power.read_battery(self.sysfs, bus=bus)
        self.assertIsNone(bat['time_to_empty'])
        self.assertEqual(power.format_battery(bat), '75% · Discharging')

        # EMA smoothing keeps consecutive polls steady and resets on plug/unplug transitions.
        history = {}
        r1 = power.smooth_battery_rate(history, 'BAT0', 'Discharging', 10000, 10.0)
        r2 = power.smooth_battery_rate(history, 'BAT0', 'Discharging', 20000, 14.0)
        self.assertEqual(r1, 10000)
        self.assertEqual(r2, 13500)
        r3 = power.smooth_battery_rate(history, 'BAT0', 'Charging', 30000, 18.0)
        self.assertEqual(r3, 30000)

    def test_duration_rounding_and_sanity_clamps(self):
        self.assertEqual(power.format_battery_duration(45 * 60), '45 min')
        self.assertEqual(power.format_battery_duration(61 * 60), '1 hr')
        self.assertEqual(power.format_battery_duration(74 * 60), '1 hr 15 min')
        self.assertEqual(power.format_battery_duration(119 * 60), '2 hr')
        self.assertIsNone(power.format_battery_duration(0))
        self.assertIsNone(power.format_battery_duration(30 * 3600))

        # Bogus <60s spike at 75% is omitted, while <60s near empty/full clamps to 1 min.
        self.assertEqual(
            power.format_battery({'present': True, 'capacity': 75, 'status': 'Discharging', 'time_to_empty': 25}),
            '75% · Discharging',
        )
        self.assertEqual(
            power.format_battery({'present': True, 'capacity': 3, 'status': 'Discharging', 'time_to_empty': 25}),
            '3% · 1 min left',
        )
        self.assertEqual(
            power.format_battery({'present': True, 'capacity': 98, 'status': 'Charging', 'time_to_full': 25}),
            '98% · 1 min until full',
        )
        self.assertEqual(
            power.format_battery({'present': True, 'capacity': 75, 'status': 'Discharging', 'time_to_empty': 30 * 3600}),
            '75% · Discharging',
        )

    def test_first_sorted_backlight_device(self):
        _write(self.sysfs / 'class/backlight/intel_backlight/brightness', '900\n')
        _write(self.sysfs / 'class/backlight/intel_backlight/max_brightness', '1000\n')
        _write(self.sysfs / 'class/backlight/acpi_video0/brightness', '32\n')
        _write(self.sysfs / 'class/backlight/acpi_video0/actual_brightness', '40\n')
        _write(self.sysfs / 'class/backlight/acpi_video0/max_brightness', '100\n')
        bl = power.read_backlight(self.sysfs)
        self.assertEqual(bl['device'], 'acpi_video0')
        self.assertEqual(bl['percent'], 32)

        # Fallback to actual_brightness and minimum 1% clamp.
        (self.sysfs / 'class/backlight/acpi_video0/brightness').unlink()
        _write(self.sysfs / 'class/backlight/acpi_video0/actual_brightness', '0\n')
        bl = power.read_backlight(self.sysfs)
        self.assertEqual(bl['device'], 'acpi_video0')
        self.assertEqual(bl['percent'], 1)

    def test_lid_procfs_and_sysfs_fallback(self):
        # SW_LID bit 0 clear in lowest word (bit 4 set in upper word only).
        _write(self.sysfs / 'class/input/input0/capabilities/sw', '10 0\n')
        self.assertEqual(power.read_lid(self.sysfs, self.procfs), {'present': False, 'state': None})

        # SW_LID bit 0 set in lowest word.
        _write(self.sysfs / 'class/input/input1/capabilities/sw', '0 1\n')
        lid = power.read_lid(self.sysfs, self.procfs)
        self.assertEqual(lid, {'present': True, 'state': None})
        self.assertEqual(power.format_lid(lid), 'Detected')

        # ACPI procfs state takes precedence when readable.
        _write(self.procfs / 'acpi/button/lid/LID0/state', 'state:      closed\n')
        lid = power.read_lid(self.sysfs, self.procfs)
        self.assertEqual(lid, {'present': True, 'state': 'Closed'})
        self.assertEqual(power.format_lid(lid), 'Closed')

        _write(self.procfs / 'acpi/button/lid/LID0/state', 'state:      open\n')
        self.assertEqual(power.read_lid(self.sysfs, self.procfs), {'present': True, 'state': 'Open'})

    def test_all_battery_icons_exist_in_theme(self):
        theme = Gtk.IconTheme.get_default()
        self.assertIsNotNone(theme)
        for status in ('Charging', 'Discharging', 'Full', 'Not charging', 'Unknown'):
            for cap in (None, *range(0, 101)):
                name = power.battery_icon_name(cap, status)
                self.assertTrue(
                    theme.has_icon(name),
                    f'Missing symbolic icon {name!r} for cap={cap}, status={status}',
                )
        self.assertTrue(theme.has_icon('ac-adapter-symbolic'))


class PowerPaneGtkTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.sysfs = self.root / 'sys'
        self.procfs = self.root / 'proc'
        self.runtime = self.root / 'runtime'
        self.sysfs.mkdir()
        self.procfs.mkdir()
        self.runtime.mkdir()
        self.server = _SeatControlServer(self.runtime)

        self.window = Gtk.Window()
        self.box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=10)
        self.window.add(self.box)
        self.bar = Gtk.Box(spacing=1)
        self.bar_window = Gtk.Window()
        self.bar_window.add(self.bar)
        self.shown = 0

    def tearDown(self):
        self.window.destroy()
        self.bar_window.destroy()
        _pump_gtk(0.02)
        self.server.close()
        self.tmp.cleanup()

    def _populate_laptop(self, capacity=73, status='Discharging', brightness=45, max_brightness=100, lid='open'):
        _write(self.sysfs / 'class/power_supply/AC/type', 'Mains\n')
        _write(self.sysfs / 'class/power_supply/AC/online', '0' if status == 'Discharging' else '1')
        _write(self.sysfs / 'class/power_supply/BAT0/type', 'Battery\n')
        _write(self.sysfs / 'class/power_supply/BAT0/present', '1\n')
        _write(self.sysfs / 'class/power_supply/BAT0/status', f'{status}\n')
        _write(self.sysfs / 'class/power_supply/BAT0/capacity', f'{capacity}\n')
        _write(self.sysfs / 'class/backlight/a_panel/brightness', f'{brightness}\n')
        _write(self.sysfs / 'class/backlight/a_panel/max_brightness', f'{max_brightness}\n')
        _write(self.sysfs / 'class/backlight/z_other/brightness', '99\n')
        _write(self.sysfs / 'class/backlight/z_other/max_brightness', '100\n')
        _write(self.procfs / 'acpi/button/lid/LID0/state', f'state:      {lid}\n')

    def _show_power(self):
        self.shown += 1

    def test_positional_signature_and_no_battery_hides_indicator(self):
        with mock.patch.object(power, 'SYS_ROOT', self.sysfs), \
             mock.patch.object(power, 'PROC_ROOT', self.procfs), \
             mock.patch.dict(os.environ, {'XDG_RUNTIME_DIR': str(self.runtime)}):
            pane = power.PowerPane(self.box, self.window, self.bar, self._show_power, True)
            self.window.show_all()
            self.bar_window.show_all()
            _pump_gtk(0.02)

            self.assertIsNone(pane.indicator)
            self.assertEqual(self.bar.get_children(), [])
            self.assertEqual(pane.battery_label.get_text(), 'No battery detected')
            self.assertFalse(pane.brightness_scale.get_sensitive())
            self.assertEqual(pane._format_brightness(pane.brightness_scale, 1), 'Unavailable')
            self.assertEqual(pane.lid_label.get_text(), 'Not present')
            self.assertIn('systemd-logind', pane.lid_note.get_text())
            self.assertTrue(pane.suspend_button.get_sensitive())
            self.assertFalse(pane.warning.get_visible())

    def test_laptop_indicator_pack_end_callback_and_dynamic_toggle(self):
        self._populate_laptop(capacity=73, status='Charging', lid='open')
        pane = power.PowerPane(
            self.box, self.window, self.bar, self._show_power, True,
            sysfs=self.sysfs, procfs=self.procfs, runtime=self.runtime, poll_seconds=0,
        )
        self.bar_window.show_all()
        _pump_gtk(0.02)

        self.assertIsNotNone(pane.indicator)
        self.assertIn(pane.indicator, self.bar.get_children())
        packing = self.bar.query_child_packing(pane.indicator)
        self.assertEqual(packing.pack_type, Gtk.PackType.END)
        self.assertTrue(pane.indicator.get_visible())
        self.assertEqual(pane.indicator_label.get_text(), '73%')
        self.assertIn('73%', pane.indicator.get_tooltip_text())
        self.assertIn('Charging', pane.indicator.get_tooltip_text())

        pane.indicator.clicked()
        _pump_gtk(0.02)
        self.assertEqual(self.shown, 1)

        # Simulate battery removal and verify show_all() keeps it hidden.
        _write(self.sysfs / 'class/power_supply/BAT0/present', '0\n')
        pane.refresh()
        self.bar_window.show_all()
        _pump_gtk(0.02)
        self.assertFalse(pane.indicator.get_visible())

        # Battery returns -> indicator reappears with updated capacity.
        _write(self.sysfs / 'class/power_supply/BAT0/present', '1\n')
        _write(self.sysfs / 'class/power_supply/BAT0/capacity', '58\n')
        _write(self.sysfs / 'class/power_supply/BAT0/status', 'Discharging\n')
        pane.refresh()
        _pump_gtk(0.02)
        self.assertTrue(pane.indicator.get_visible())
        self.assertEqual(pane.indicator_label.get_text(), '58%')

    def test_brightness_slider_sends_exact_ascii_datagram(self):
        self._populate_laptop(brightness=45, max_brightness=100)
        pane = power.PowerPane(
            self.box, self.window, self.bar, self._show_power, True,
            sysfs=self.sysfs, procfs=self.procfs, runtime=self.runtime, poll_seconds=0,
        )
        self.assertTrue(pane.brightness_scale.get_sensitive())
        self.assertEqual(round(pane.brightness_scale.get_value()), 45)
        self.assertEqual(self.server.drain(), [])

        # Rapid changes debounce to a single exact ASCII datagram.
        pane.brightness_scale.set_value(60)
        pane.brightness_scale.set_value(82)
        _pump_gtk(0.18)
        self.assertEqual(self.server.drain(), [b'brightness 82'])

        # External sysfs refresh updates slider without sending another datagram.
        _write(self.sysfs / 'class/backlight/a_panel/brightness', '30\n')
        pane.refresh()
        _pump_gtk(0.15)
        self.assertEqual(round(pane.brightness_scale.get_value()), 30)
        self.assertEqual(self.server.drain(), [])

    def test_disabled_mode_is_read_only(self):
        self._populate_laptop(capacity=64, brightness=50, max_brightness=100, lid='closed')
        pane = power.PowerPane(
            self.box, self.window, self.bar, self._show_power, False,
            sysfs=self.sysfs, procfs=self.procfs, runtime=self.runtime, poll_seconds=0,
        )
        self.assertEqual(pane.battery_label.get_text(), '64% · Discharging')
        self.assertEqual(round(pane.brightness_scale.get_value()), 50)
        self.assertFalse(pane.brightness_scale.get_sensitive())
        self.assertFalse(pane.suspend_button.get_sensitive())
        self.assertEqual(pane.lid_label.get_text(), 'Closed')
        self.assertIsNotNone(pane.seat_note)

        pane.brightness_scale.set_value(90)
        pane.confirm_suspend()
        _pump_gtk(0.15)
        self.assertIsNone(pane.confirm_dialog)
        self.assertEqual(self.server.drain(), [])

    def test_suspend_confirmation_cancel_and_accept(self):
        self._populate_laptop()
        pane = power.PowerPane(
            self.box, self.window, self.bar, self._show_power, True,
            sysfs=self.sysfs, procfs=self.procfs, runtime=self.runtime, poll_seconds=0,
        )
        pane.suspend_button.clicked()
        _pump_gtk(0.02)
        self.assertIsNotNone(pane.confirm_dialog)
        self.assertEqual(self.server.drain(), [])

        pane.confirm_dialog.response(Gtk.ResponseType.CANCEL)
        _pump_gtk(0.02)
        self.assertIsNone(pane.confirm_dialog)
        self.assertEqual(self.server.drain(), [])

        pane.suspend_button.clicked()
        _pump_gtk(0.02)
        self.assertIsNotNone(pane.confirm_dialog)
        pane.confirm_dialog.response(Gtk.ResponseType.ACCEPT)
        _pump_gtk(0.02)
        self.assertIsNone(pane.confirm_dialog)
        self.assertEqual(self.server.drain(), [b'suspend'])

    def test_power_failed_marker_empty_and_with_message(self):
        self._populate_laptop()
        pane = power.PowerPane(
            self.box, self.window, self.bar, self._show_power, True,
            sysfs=self.sysfs, procfs=self.procfs, runtime=self.runtime, poll_seconds=0,
        )
        self.window.show_all()
        _pump_gtk(0.02)
        self.assertFalse(pane.warning.get_visible())

        marker = self.runtime / 'power-failed'
        marker.touch()
        pane.refresh()
        _pump_gtk(0.02)
        self.assertFalse(marker.exists())
        self.assertTrue(pane.warning.get_visible())
        self.assertTrue(len(pane.warning.get_text()) > 0)
        self.assertIsNotNone(pane.error_dialog)
        pane.error_dialog.response(Gtk.ResponseType.CLOSE)
        _pump_gtk(0.02)
        self.assertIsNone(pane.error_dialog)

        marker.write_text('logind denied suspend\n', encoding='utf-8')
        pane.refresh()
        _pump_gtk(0.02)
        self.assertFalse(marker.exists())
        self.assertEqual(pane.warning.get_text(), 'logind denied suspend')
        self.assertIsNotNone(pane.error_dialog)

    def test_missing_seat_control_socket_reports_error(self):
        self._populate_laptop()
        self.server.close()
        pane = power.PowerPane(
            self.box, self.window, self.bar, self._show_power, True,
            sysfs=self.sysfs, procfs=self.procfs, runtime=self.runtime, poll_seconds=0,
        )
        self.assertFalse(pane.request(b'suspend'))
        _pump_gtk(0.02)
        self.assertTrue(pane.warning.get_visible())
        self.assertIn('Power request failed', pane.warning.get_text())
        self.assertIsNotNone(pane.error_dialog)


class BatteryIconAndToneTests(unittest.TestCase):
    def test_icon_thresholds_match_20_and_10_percent(self):
        self.assertEqual(power.battery_icon_name(25, 'Discharging'), 'battery-level-30-symbolic')
        self.assertEqual(power.battery_icon_name(21, 'Discharging'), 'battery-level-30-symbolic')
        self.assertEqual(power.battery_icon_name(20, 'Discharging'), 'battery-level-20-symbolic')
        self.assertEqual(power.battery_icon_name(11, 'Discharging'), 'battery-level-20-symbolic')
        self.assertEqual(power.battery_icon_name(10, 'Discharging'), 'battery-level-10-symbolic')
        self.assertEqual(power.battery_icon_name(1, 'Discharging'), 'battery-level-10-symbolic')
        self.assertEqual(power.battery_icon_name(0, 'Discharging'), 'battery-level-0-symbolic')
        self.assertEqual(power.battery_icon_name(14, 'Charging'), 'battery-level-10-charging-symbolic')
        self.assertEqual(power.battery_icon_name(100, 'Full'), 'battery-level-100-charged-symbolic')

    def test_synthesized_battery_tones_and_player_fallback(self):
        import io
        import struct
        import wave

        low_wav = power.build_battery_tone_wav('low')
        crit_wav = power.build_battery_tone_wav('critical')
        self.assertNotEqual(low_wav, crit_wav)

        for raw, expected_sec in ((low_wav, 0.44), (crit_wav, 0.58)):
            with wave.open(io.BytesIO(raw), 'rb') as wf:
                self.assertEqual(wf.getnchannels(), 1)
                self.assertEqual(wf.getsampwidth(), 2)
                self.assertEqual(wf.getframerate(), 44100)
                frames = wf.getnframes()
                self.assertEqual(frames, int(round(expected_sec * 44100)))
                samples = struct.unpack(f'<{frames}h', wf.readframes(frames))
            peak = max(abs(s) for s in samples)
            self.assertGreater(peak, 6000)
            self.assertLessEqual(peak, 31500)
            # Zero-click attack and release at boundaries.
            self.assertEqual(samples[0], 0)
            self.assertLessEqual(abs(samples[-1]), 10)

        with tempfile.TemporaryDirectory() as tmp:
            calls = []
            ok = power.play_battery_tone(
                'critical',
                runtime_dir=tmp,
                which=lambda name: '/usr/bin/pw-play' if name == 'pw-play' else None,
                runner=lambda cmd, **kw: calls.append(cmd),
            )
            self.assertTrue(ok)
            self.assertEqual(len(calls), 1)
            self.assertEqual(calls[0][0], '/usr/bin/pw-play')
            self.assertTrue(Path(calls[0][1]).is_file())
            self.assertFalse(
                power.play_battery_tone('low', runtime_dir=tmp, which=lambda _: None)
            )


class PowerProfilesDbusTests(unittest.TestCase):
    def test_power_profiles_query_and_switch(self):
        self.assertEqual(
            power.read_power_profiles(enabled=False),
            {'available': False, 'profiles': [], 'active': None, 'tlp_active': False},
        )
        self.assertFalse(power.set_power_profile('power-saver', enabled=False))
        self.assertFalse(power.set_power_profile('turbo', enabled=True))

        bus = mock.Mock()
        bus.call_sync.return_value = GLib.Variant(
            '(a{sv})',
            ({
                'ActiveProfile': GLib.Variant('s', 'balanced'),
                'Profiles': GLib.Variant(
                    'aa{sv}',
                    [
                        {'Profile': GLib.Variant('s', 'performance')},
                        {'Profile': GLib.Variant('s', 'power-saver')},
                        {'Profile': GLib.Variant('s', 'balanced')},
                    ],
                ),
            },),
        )
        snap = power.read_power_profiles(bus=bus, enabled=True, tlp_active=True)
        self.assertEqual(
            snap,
            {
                'available': True,
                'profiles': ['power-saver', 'balanced', 'performance'],
                'active': 'balanced',
                'tlp_active': True,
            },
        )

        bus.call_sync.reset_mock()
        bus.call_sync.return_value = None
        self.assertTrue(power.set_power_profile('power-saver', bus=bus, enabled=True))
        service, _, iface, method, params = bus.call_sync.call_args.args[:5]
        self.assertEqual(service, 'org.freedesktop.UPower.PowerProfiles')
        self.assertEqual((iface, method), ('org.freedesktop.DBus.Properties', 'Set'))
        self.assertEqual(params.unpack()[1], 'ActiveProfile')
        self.assertEqual(params.unpack()[2], 'power-saver')


class BatterySaverStateMachineTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.pref_path = self.root / 'config/lumenstep-power.json'
        self.state_path = self.root / 'run/battery-saver.json'
        self.seat_cmds = []
        self.profile_cmds = []
        self.hazards = []
        self.cleared = []
        self.active_profile = 'balanced'
        self.brightness = 80
        self.kbd = 50

    def tearDown(self):
        self.tmp.cleanup()

    def _send_seat(self, cmd):
        self.seat_cmds.append(cmd)
        text = cmd.decode('ascii')
        if text.startswith('brightness '):
            self.brightness = int(text.split()[1])
        elif text.startswith('kbd-brightness '):
            self.kbd = int(text.split()[1])

    def _set_profile(self, prof):
        self.profile_cmds.append(prof)
        self.active_profile = prof
        return True

    def _make_saver(self):
        return power.BatterySaver(
            pref_path=self.pref_path,
            state_path=self.state_path,
            send_seat=self._send_seat,
            set_profile=self._set_profile,
            on_hazard=lambda level, cap, acts: self.hazards.append((level, cap, list(acts))),
            on_clear_hazard=lambda key: self.cleared.append(key),
        )

    def _state(self, capacity, status='Discharging', ac_online=False):
        return {
            'battery': {
                'present': True,
                'capacity': capacity,
                'status': status,
                'ac_online': ac_online,
            },
            'backlight': {'device': 'intel_backlight', 'percent': self.brightness, 'raw': self.brightness, 'max': 100},
            'kbd_backlight': {'device': 'tpacpi::kbd_backlight', 'percent': self.kbd, 'raw': self.kbd, 'max': 100},
            'lid': {'present': True, 'state': 'Open'},
        }

    def _profiles(self):
        return {
            'available': True,
            'profiles': ['power-saver', 'balanced', 'performance'],
            'active': self.active_profile,
        }

    def test_proactive_engage_escalate_hysteresis_and_ac_revert(self):
        saver = self._make_saver()
        saver.observe(self._state(55), self._profiles(), can_edit=True)
        self.assertFalse(saver.saver_active)
        self.assertEqual(self.seat_cmds, [])

        # Drop to 20%: dims 80% -> 48%, turns off keyboard backlight, switches to power-saver, alerts once.
        saver.observe(self._state(20), self._profiles(), can_edit=True)
        self.assertTrue(saver.saver_active)
        self.assertEqual(self.brightness, 48)
        self.assertEqual(self.kbd, 0)
        self.assertEqual(self.active_profile, 'power-saver')
        self.assertEqual(self.seat_cmds, [b'brightness 48', b'kbd-brightness 0'])
        self.assertEqual(self.profile_cmds, ['power-saver'])
        self.assertEqual(len(self.hazards), 1)
        self.assertEqual(self.hazards[0][:2], ('low', 20))

        # Jitter 20% -> 22% -> 19% does not re-trigger or double-dim.
        saver.observe(self._state(22), self._profiles(), can_edit=True)
        saver.observe(self._state(19), self._profiles(), can_edit=True)
        self.assertEqual(len(self.hazards), 1)
        self.assertEqual(self.brightness, 48)

        # Drop to 10%: clamps display to 15% and escalates to critical once.
        saver.observe(self._state(10), self._profiles(), can_edit=True)
        self.assertEqual(self.brightness, 15)
        self.assertEqual(len(self.hazards), 2)
        self.assertEqual(self.hazards[1][:2], ('critical', 10))

        # Reconnect AC at 10%: reverts brightness -> 80%, kbd -> 50%, profile -> balanced, and clears hazard.
        self.seat_cmds.clear()
        self.profile_cmds.clear()
        saver.observe(self._state(10, status='Charging', ac_online=True), self._profiles(), can_edit=True)
        self.assertFalse(saver.saver_active)
        self.assertEqual(saver.alert_stage, 'none')
        self.assertEqual(self.brightness, 80)
        self.assertEqual(self.kbd, 50)
        self.assertEqual(self.active_profile, 'balanced')
        self.assertEqual(self.seat_cmds, [b'brightness 80', b'kbd-brightness 50'])
        self.assertEqual(self.profile_cmds, ['balanced'])
        self.assertEqual(self.cleared, ['battery'])

    def test_dark_room_never_brightens_and_manual_overrides_are_respected(self):
        self.brightness = 12
        self.kbd = 0
        self.active_profile = 'performance'
        saver = self._make_saver()
        saver.observe(self._state(18), self._profiles(), can_edit=True)
        # Brightness at 12% stays at 12% (never bumped up to 15%), while profile drops to power-saver.
        self.assertEqual(self.brightness, 12)
        self.assertEqual(self.seat_cmds, [])
        self.assertEqual(self.active_profile, 'power-saver')

        # Now test manual overrides during active saver.
        self.brightness = 90
        self.seat_cmds.clear()
        self.profile_cmds.clear()
        saver2 = self._make_saver()
        # Reset transient file for clean run.
        self.state_path.unlink(missing_ok=True)
        saver2 = self._make_saver()
        self.active_profile = 'balanced'
        saver2.observe(self._state(19), self._profiles(), can_edit=True)
        self.assertEqual(self.brightness, 54)
        self.assertEqual(self.active_profile, 'power-saver')

        # User manually raises brightness to 75% and switches back to performance.
        self.brightness = 75
        saver2.note_manual_brightness(75)
        self.active_profile = 'performance'
        saver2.note_manual_profile('performance')
        self.seat_cmds.clear()
        self.profile_cmds.clear()

        # Further discharge to 9% must NOT fight user's manual brightness, though critical alert still fires.
        saver2.observe(self._state(9), self._profiles(), can_edit=True)
        self.assertEqual(self.brightness, 75)
        self.assertEqual(self.seat_cmds, [])
        self.assertEqual(self.hazards[-1][:2], ('critical', 9))

        # Reconnecting AC must keep user's chosen 75% and performance profile.
        saver2.observe(self._state(12, status='Charging', ac_online=True), self._profiles(), can_edit=True)
        self.assertEqual(self.brightness, 75)
        self.assertEqual(self.active_profile, 'performance')
        self.assertEqual(self.seat_cmds, [])
        self.assertEqual(self.profile_cmds, [])

    def test_shell_restart_preserves_targets_and_auto_saver_toggle_reverts(self):
        saver = self._make_saver()
        saver.observe(self._state(17), self._profiles(), can_edit=True)
        self.assertEqual(self.brightness, 48)
        self.assertEqual(self.active_profile, 'power-saver')
        self.assertTrue(self.state_path.is_file())

        # Simulated shell restart reloads state_path without double-dimming or duplicate alert.
        self.seat_cmds.clear()
        self.profile_cmds.clear()
        restarted = self._make_saver()
        restarted.observe(self._state(16), self._profiles(), can_edit=True)
        self.assertEqual(self.brightness, 48)
        self.assertEqual(self.seat_cmds, [])
        self.assertEqual(len(self.hazards), 1)

        # Turning off Automatic Battery Saver mid-discharge immediately restores brightness and profile.
        restarted.set_auto_saver(
            False, power_state=self._state(16), profiles=self._profiles(), can_edit=True,
        )
        self.assertFalse(restarted.auto_saver)
        self.assertFalse(restarted.saver_active)
        self.assertEqual(self.brightness, 80)
        self.assertEqual(self.active_profile, 'balanced')
        self.assertEqual(power.load_power_preferences(self.pref_path), {'auto_saver': False})


class BatteryTelemetryTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.sysfs = Path(tmp.name)
        self.battery = self.sysfs / 'class/power_supply/BAT0'

    def supply(self, **values):
        values = dict(dict(type='Battery', status='Discharging', capacity=75, energy_now=54_000_000,
                           energy_full=72_000_000, energy_full_design=80_000_000, power_now=11_400_000,
                           cycle_count=112), **values)
        for name, value in values.items():
            _write(self.battery / name, f'{value}\n')
        return power.read_battery(self.sysfs)

    def test_energy_battery_reports_rate_health_cycles_and_size(self):
        battery = self.supply()
        self.assertEqual(battery['power_watts'], 11.4)
        self.assertEqual(battery['health_percent'], 90)
        self.assertEqual(battery['cycle_count'], 112)
        self.assertEqual((battery['full_wh'], battery['design_wh']), (72.0, 80.0))
        self.assertFalse(battery['charge_limit_supported'])
        self.assertIsNone(battery['charge_limit'])

    def test_rate_is_reported_only_while_energy_moves(self):
        self.assertIsNone(self.supply(status='Full')['power_watts'])
        self.assertIsNone(self.supply(power_now=0)['power_watts'])
        self.assertEqual(self.supply(status='Charging', power_now=-20_700_000)['power_watts'], 20.7)

    def test_health_is_clamped_and_missing_values_stay_unknown(self):
        self.assertEqual(self.supply(energy_full=90_000_000)['health_percent'], 100)
        battery = self.supply(energy_full_design=0, cycle_count=0)
        self.assertIsNone(battery['health_percent'])
        self.assertIsNone(battery['cycle_count'])

    def test_charge_counter_battery_uses_voltage_for_watts(self):
        for name, value in dict(type='Battery', status='Discharging', charge_now=2_000_000,
                                charge_full=4_000_000, charge_full_design=5_000_000,
                                current_now=1_000_000, voltage_now=12_000_000).items():
            _write(self.battery / name, f'{value}\n')
        battery = power.read_battery(self.sysfs)
        self.assertEqual(battery['power_watts'], 12.0)
        self.assertEqual(battery['health_percent'], 80)
        self.assertIsNone(battery['full_wh'])

    def test_charge_limit_threshold_is_normalized(self):
        for raw, expected in ((80, 80), (75, 80), (85, 80), (90, 90), (95, 100), (100, 100), (0, 100)):
            battery = self.supply(charge_control_end_threshold=raw)
            self.assertTrue(battery['charge_limit_supported'], raw)
            self.assertEqual(battery['charge_limit'], expected, raw)

    def test_desktop_has_every_key_without_values(self):
        battery = power.read_battery(self.sysfs)
        self.assertFalse(battery['present'])
        for key in ('power_watts', 'health_percent', 'cycle_count', 'full_wh', 'design_wh', 'charge_limit'):
            self.assertIsNone(battery[key], key)
        self.assertFalse(battery['charge_limit_supported'])
        self.assertTrue(power.on_external_power(battery))


class ActivityDetectionTests(unittest.TestCase):
    UID = 4321

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.procfs = Path(tmp.name)

    def process(self, pid, comm, *argv, uid=UID, state='S (sleeping)'):
        _write(self.procfs / str(pid) / 'comm', comm + '\n')
        _write(self.procfs / str(pid) / 'cmdline', '\0'.join(argv or (comm,)) + '\0')
        _write(self.procfs / str(pid) / 'status', f'Name:\t{comm}\nState:\t{state}\nUid:\t{uid}\t{uid}\t{uid}\t{uid}\n')

    def agents(self, desktop=None):
        return power.detect_active_ai_agents(desktop=desktop, procfs=self.procfs, uid=self.UID)

    def test_agent_commands_and_runtime_scripts(self):
        self.process(10, 'claude')
        self.process(11, 'node', 'node', '/usr/lib/node_modules/@openai/codex/bin/codex.js')
        self.process(12, 'antigravity-acp')
        self.process(13, 'bash', 'bash', '-c', 'echo claude')
        self.process(14, 'node', 'node', '/srv/app/server.js', 'claude')
        self.assertEqual(self.agents(), ['Claude Code', 'Codex', 'Antigravity'])

    def test_other_users_zombies_and_helpers_are_ignored(self):
        self.process(10, 'claude', uid=self.UID + 1)
        self.process(11, 'codex', state='Z (zombie)')
        self.process(12, 'claude', 'claude', '--chrome-native-host')
        self.assertEqual(self.agents(), [])

    def test_unreadable_or_missing_procfs_is_quiet(self):
        (self.procfs / '99').mkdir()
        self.assertEqual(self.agents(), [])
        self.assertEqual(power.scan_agent_processes(self.procfs / 'missing', self.UID), [])

    def test_running_assistant_thread_and_live_activity(self):
        desktop = types.SimpleNamespace(
            assistant=types.SimpleNamespace(threads=[{'running': False}, {'running': True}]),
            activities=types.SimpleNamespace(items=lambda: [
                types.SimpleNamespace(source='mpris', kind='playback', app_id='music'),
                types.SimpleNamespace(source='app', kind='progress', app_id='org.example.Render')]))
        self.process(10, 'codex')
        self.assertEqual(self.agents(desktop), ['Assistant', 'Live Activity', 'Codex'])
        desktop.assistant.threads = [{'running': False}]
        desktop.activities.items = lambda: [types.SimpleNamespace(source='mpris', kind='', app_id='music')]
        self.assertEqual(self.agents(desktop), ['Codex'])
        self.assertEqual(power.desktop_agent_reasons(mock.Mock()), [])

    def logind(self, sessions):
        paths = {f'/s/{i}': props for i, (_, props) in enumerate(sessions)}
        rows = [(str(i), uid, 'user', '', f'/s/{i}') for i, (uid, _) in enumerate(sessions)]
        def call(service, path, interface, method, *args):
            result = (rows,) if method == 'ListSessions' else (paths[path],)
            return types.SimpleNamespace(unpack=lambda: result)
        return types.SimpleNamespace(call_sync=call)

    def test_ssh_sessions_from_logind(self):
        live = dict(Remote=True, Service='sshd', State='active', Class='user')
        count = lambda *rows: power.detect_active_ssh_sessions(bus=self.logind(rows), uid=self.UID)
        self.assertEqual(count((self.UID, live), (self.UID, dict(live, Remote=False))), 2)
        self.assertEqual(count((self.UID, dict(live, Service='', Remote=True))), 1)
        self.assertEqual(count((self.UID, dict(live, Remote=False, Service='greetd')),
                               (self.UID + 1, live), (self.UID, dict(live, State='closing')),
                               (self.UID, dict(live, Class='manager'))), 0)
        self.assertEqual(power.detect_active_ssh_sessions(bus=self.logind([(self.UID, live)]),
                                                          uid=self.UID, enabled=False), 0)

    def test_ssh_falls_back_to_process_titles(self):
        bus = mock.Mock()
        bus.call_sync.side_effect = GLib.Error('no logind')
        self.process(20, 'sshd-session', 'sshd-session: me@pts/3')
        self.process(21, 'sshd-session', 'sshd-session: other@pts/4', uid=self.UID + 1)
        self.process(22, 'sshd', 'sshd: /usr/sbin/sshd -D [listener]')
        self.assertEqual(power.detect_active_ssh_sessions(bus=bus, procfs=self.procfs, uid=self.UID), 1)


class PowerProfileTlpTests(unittest.TestCase):
    def test_tlp_detection_needs_runtime_state_or_an_installed_config(self):
        with tempfile.TemporaryDirectory() as folder:
            runtime, config = Path(folder) / 'run', Path(folder) / 'tlp.conf'
            detect = lambda available, found: power.tlp_is_active(
                available, runtime=runtime, config=config, which=lambda _: found)
            self.assertFalse(detect(False, '/usr/sbin/tlp'))
            config.touch()
            self.assertTrue(detect(False, '/usr/sbin/tlp'))
            self.assertFalse(detect(True, '/usr/sbin/tlp'))
            self.assertFalse(detect(False, None))
            runtime.mkdir()
            self.assertTrue(detect(True, None))


class PowerConfigTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.path = Path(tmp.name) / 'power.json'

    def test_defaults_for_laptops_desktops_and_an_existing_lock_timer(self):
        laptop = power.load_power_config(self.path)
        self.assertEqual(laptop['battery']['sleep_delay'], 900)
        self.assertEqual(laptop['ac']['sleep_delay'], 0)
        self.assertEqual(laptop['ac']['lid_action'], 'docked')
        desktop = power.load_power_config(self.path, has_battery=False, legacy_idle_delay=1800)
        self.assertEqual(desktop['ac']['display_off'], 0)
        self.assertEqual(desktop['ac']['lock_delay'], 1800)

    def test_damaged_values_fall_back_one_by_one(self):
        self.path.write_text(json.dumps(dict(
            auto_saver='yes', auto_saver_percent=True, critical_action='poweroff',
            battery=dict(profile='turbo', brightness=400, sleep_delay=300, lid_action='docked'), ac=[])))
        config = power.load_power_config(self.path)
        self.assertIs(config['auto_saver'], True)
        self.assertEqual(config['auto_saver_percent'], 20)
        self.assertEqual(config['critical_action'], 'suspend')
        self.assertEqual(config['battery']['profile'], 'balanced')
        self.assertIsNone(config['battery']['brightness'])
        self.assertEqual(config['battery']['sleep_delay'], 300)
        self.assertEqual(config['battery']['lid_action'], 'suspend')

    def test_saver_switch_keeps_the_other_rules(self):
        config = power.load_power_config(self.path)
        config['battery']['sleep_delay'] = 1800
        power.save_power_config(config, self.path)
        self.assertEqual(power.save_power_preferences({'auto_saver': False}, self.path), {'auto_saver': False})
        self.assertEqual(power.load_power_preferences(self.path), {'auto_saver': False})
        self.assertEqual(power.load_power_config(self.path)['battery']['sleep_delay'], 1800)


class PowerManagerTests(unittest.TestCase):
    PROFILES = {'available': True, 'profiles': list(power.PROFILE_ORDER), 'active': 'balanced'}

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.now = 1000.0
        self.sent, self.modes, self.locks = [], [], []
        self.light = 80
        self.manager = self.make()

    def make(self, **options):
        saver = power.BatterySaver(pref_path=self.root / 'power.json', state_path=self.root / 'saver.json',
                                   send_seat=self.send, set_profile=self.modes.append)
        return power.PowerManager(
            saver, pref_path=self.root / 'power.json', runtime_dir=self.root, idle_path=self.root / 'idle',
            send_seat=self.send, set_profile=self.modes.append, lock=lambda: self.locks.append(1),
            clock=lambda: self.now, **options)

    def send(self, command):
        self.sent.append(command)
        if command.startswith(b'brightness '):
            self.light = int(command.split()[1])

    def state(self, capacity=80, ac=False, *, battery=True, lid='Open', display=False):
        supply = (dict(present=True, capacity=capacity, status='Charging' if ac else 'Discharging', ac_online=ac)
                  if battery else dict(present=False, capacity=None, status='None', ac_online=None))
        return dict(battery=supply, kbd_backlight=None, external_display=display,
                    backlight=dict(device='panel', percent=self.light, max=100) if battery else None,
                    lid=dict(present=battery, state=lid if battery else None))

    def observe(self, *args, agents=(), ssh=0, locked=False, can_edit=True, **options):
        self.manager.observe(self.state(*args, **options), self.PROFILES, can_edit=can_edit,
                             agents=agents, ssh_sessions=ssh, locked=locked)

    def policy(self):
        return json.loads((self.root / 'power-policy.json').read_text())

    def test_policy_document_has_the_seat_schema(self):
        self.observe()
        self.assertEqual(self.policy(), dict(
            lock_delay=300, display_off=300, dim_delay=240, dim_percent=40, restore_percent=80,
            sleep_delay=900, sleep_action='suspend', keep_awake=False, keep_unlocked=False,
            lid_inhibit_sleep=False))
        self.assertEqual((self.root / 'idle').read_text(), '300\n')
        self.assertEqual(self.sent, [b'idle'])
        self.observe()
        self.assertEqual(self.sent, [b'idle'])

    def test_desktop_policy_never_dims_or_blanks_by_default(self):
        self.observe(battery=False)
        policy = self.policy()
        self.assertEqual((policy['display_off'], policy['dim_delay'], policy['sleep_delay']), (0, 0, 0))
        self.assertEqual(policy['lock_delay'], 600)
        self.assertFalse(policy['lid_inhibit_sleep'])
        self.assertEqual(self.manager.snapshot()['activeRuleSource'], 'ac')

    def test_read_only_session_writes_and_sends_nothing(self):
        self.observe(4, can_edit=False)
        self.assertEqual(self.sent, [])
        self.assertEqual(sorted(p.name for p in self.root.iterdir()), ['saver.json'])

    def test_source_change_applies_profile_and_brightness(self):
        self.observe()
        self.manager.note_profile('power-saver')
        self.manager.note_brightness(45)
        self.light = 45
        self.observe(ac=True)
        self.manager.note_profile('performance')
        self.manager.note_brightness(90)
        self.light = 90
        self.modes.clear(); self.sent.clear()
        self.observe()
        self.assertEqual(self.modes, ['power-saver'])
        self.assertIn(b'brightness 45', self.sent)
        self.modes.clear()
        self.observe(ac=True)
        self.assertEqual(self.modes, ['performance'])
        self.assertIn(b'brightness 90', self.sent)
        saved = power.load_power_config(self.root / 'power.json')
        self.assertEqual((saved['battery']['brightness'], saved['ac']['brightness']), (45, 90))

    def test_brightness_keys_are_remembered_but_idle_dimming_is_not(self):
        self.observe(); self.observe()
        self.light = 60
        self.observe()
        self.assertEqual(self.manager.config['battery']['brightness'], 60)
        self.light = self.policy()['dim_percent']
        self.observe()
        self.assertEqual(self.manager.config['battery']['brightness'], 60)
        self.assertEqual(self.policy()['restore_percent'], 60)

    def test_battery_saver_clamps_timers_and_keeps_rules(self):
        self.observe()
        self.manager.set_rule('battery', 'display_off', 0)
        self.manager.set_rule('battery', 'sleep_delay', 0)
        self.manager.set_manual_saver(True, profiles=self.PROFILES)
        policy = self.policy()
        self.assertEqual((policy['display_off'], policy['sleep_delay']), (120, 300))
        self.assertTrue(self.manager.saver.saver_active)
        self.assertEqual(self.modes, ['power-saver'])
        self.manager.note_brightness(30)
        self.assertIsNone(self.manager.config['battery']['brightness'])
        self.manager.set_manual_saver(False, profiles=self.PROFILES)
        self.assertEqual((self.policy()['display_off'], self.policy()['sleep_delay']), (0, 0))
        self.manager.set_rule('battery', 'display_off', 60)
        self.manager.set_manual_saver(True, profiles=self.PROFILES)
        self.assertEqual(self.policy()['display_off'], 60)

    def test_automatic_saver_threshold(self):
        self.observe(28)
        self.assertFalse(self.manager.saver.saver_active)
        self.manager.set_auto_saver_percent(30, profiles=self.PROFILES)
        self.assertTrue(self.manager.saver.saver_active)
        self.manager.set_manual_saver(False, profiles=self.PROFILES)
        self.observe(27)
        self.assertFalse(self.manager.saver.saver_active)
        with self.assertRaises(ValueError):
            self.manager.set_auto_saver_percent(50)

    def test_critical_battery_sleeps_once_per_discharge(self):
        self.observe(6)
        self.manager.set_option('critical_action', 'hybrid-sleep')
        self.manager.set_stay_awake('awake', 'indefinite')
        self.observe(5); self.observe(4)
        self.assertEqual(self.sent.count(b'hybrid-sleep'), 1)
        self.assertEqual(self.manager.stay_awake.mode, 'off')
        self.assertFalse(self.policy()['keep_awake'])
        self.assertLess(self.sent.index(b'idle'), self.sent.index(b'hybrid-sleep'))
        self.manager = self.make(restore=True)
        self.observe(4)
        self.assertEqual(self.sent.count(b'hybrid-sleep'), 1)
        self.observe(4, ac=True)
        self.observe(4)
        self.assertEqual(self.sent.count(b'hybrid-sleep'), 2)

    def test_low_battery_ends_keep_unlocked_and_automatic_reasons(self):
        self.observe(11, agents=['Codex'])
        self.assertTrue(self.manager.set_stay_awake('unlocked', 'indefinite'))
        self.assertTrue(self.policy()['keep_unlocked'])
        self.observe(10, agents=['Codex'])
        self.assertFalse(self.policy()['keep_unlocked'])
        self.assertFalse(self.policy()['keep_awake'])
        self.assertFalse(self.manager.set_stay_awake('unlocked'))
        self.assertTrue(self.manager.set_stay_awake('awake', '1h'))
        self.observe(9)
        self.assertEqual(self.manager.stay_awake.mode, 'awake')

    def test_locking_ends_keep_unlocked_only(self):
        self.observe()
        for lock in (self.manager.note_lock, lambda: self.observe(locked=True), self.manager.prepare_suspend):
            self.manager.set_stay_awake('unlocked', 'indefinite')
            lock()
            self.assertFalse(self.policy()['keep_unlocked'])
            self.assertEqual(self.manager.stay_awake.mode, 'off')
        self.manager.set_stay_awake('awake', 'indefinite')
        self.manager.note_lock()
        self.assertEqual(self.manager.stay_awake.mode, 'awake')

    def test_explicit_suspend_releases_the_inhibitor_for_a_moment(self):
        self.observe()
        self.manager.set_stay_awake('awake', 'indefinite')
        self.assertTrue(self.policy()['keep_awake'])
        self.manager.prepare_suspend()
        self.assertFalse(self.policy()['keep_awake'])
        self.now += power.SUSPEND_RELEASE_SECONDS + 1
        self.observe()
        self.assertTrue(self.policy()['keep_awake'])

    def test_timed_choice_expires(self):
        self.observe()
        self.manager.set_stay_awake('awake', '30m')
        self.assertEqual(self.manager.snapshot()['stayAwakeRemaining'], 1800)
        self.now += 1799
        self.observe()
        self.assertTrue(self.policy()['keep_awake'])
        self.now += 1
        self.observe()
        self.assertFalse(self.policy()['keep_awake'])
        self.assertIsNone(self.manager.snapshot()['stayAwakeRemaining'])

    def test_agent_duration_follows_agent_work(self):
        self.observe()
        self.manager.set_option('agent_keep_awake', False)
        self.manager.set_stay_awake('awake', 'agents')
        self.now += 10
        self.observe()
        self.assertEqual(self.manager.stay_awake.mode, 'awake')
        self.now += 100
        self.observe(agents=['Claude Code'])
        self.assertEqual(self.manager.stay_awake.mode, 'awake')
        self.observe()
        self.assertEqual(self.manager.stay_awake.mode, 'off')

    def test_automatic_reasons_follow_their_switches(self):
        self.observe(agents=['Claude Code'], ssh=1)
        self.assertEqual(self.manager.auto_reasons, ['Claude Code'])
        self.observe(ac=True, agents=['Claude Code'], ssh=1)
        self.assertEqual(self.manager.auto_reasons, ['Claude Code', 'SSH session'])
        self.assertFalse(self.policy()['keep_unlocked'])
        self.manager.set_option('agent_keep_awake', False)
        self.manager.set_option('ssh_keep_awake_ac', False)
        self.assertFalse(self.policy()['keep_awake'])

    def test_stay_awake_survives_a_shell_restart_but_not_a_new_login(self):
        self.observe()
        self.manager.set_stay_awake('unlocked', '1h')
        self.now += 600
        self.manager = self.make(restore=True)
        self.observe()
        self.assertEqual(self.manager.snapshot()['stayAwakeRemaining'], 3000)
        self.assertTrue(self.policy()['keep_unlocked'])
        self.manager = self.make()
        self.observe()
        self.assertFalse(self.policy()['keep_unlocked'])

    def test_lid_rules(self):
        self.observe()
        self.manager.set_rule('battery', 'lid_action', 'lock')
        self.assertTrue(self.policy()['lid_inhibit_sleep'])
        self.observe(lid='Closed'); self.observe(lid='Closed')
        self.assertEqual(len(self.locks), 1)
        self.observe(ac=True, display=False)
        self.assertFalse(self.policy()['lid_inhibit_sleep'])
        self.observe(ac=True, display=True)
        self.assertTrue(self.policy()['lid_inhibit_sleep'])
        with self.assertRaises(ValueError):
            self.manager.set_rule('battery', 'lid_action', 'docked')

    def test_rules_edit_the_inactive_source_without_touching_the_seat(self):
        self.observe()
        self.sent.clear()
        self.manager.set_rule('ac', 'lock_delay', 1800)
        self.assertEqual(self.sent, [])
        self.assertEqual((self.root / 'idle').read_text(), '300\n')
        self.manager.set_rule('battery', 'lock_delay', 60)
        self.assertEqual((self.root / 'idle').read_text(), '60\n')
        self.assertEqual(self.sent, [b'idle'])
        for bad in (('usb', 'lock_delay', 60), ('ac', 'lock_delay', 61), ('ac', 'lock_delay', False)):
            with self.assertRaises(ValueError):
                self.manager.set_rule(*bad)

    def test_captions_and_panel_icon(self):
        detail = lambda **state: power.stay_awake_detail(state)
        self.assertEqual(detail(stayAwakeMode='unlocked', stayAwakeDuration='1h', stayAwakeRemaining=2520),
                         '42 min left · Blocks idle lock & sleep')
        self.assertEqual(detail(stayAwakeMode='off', autoAwakeReasons=['Claude Code']), 'Awake while Claude Code runs')
        self.assertEqual(detail(stayAwakeMode='off', autoAwakeReasons=[]), '')
        self.assertEqual(power.power_caption(dict(source='On battery', powerWatts=11.4)), 'On battery · 11.4 W')
        self.assertEqual(power.power_caption(dict(source='AC power', powerWatts=None)), 'AC power')
        self.assertEqual([power.delay_name(v) for v in (60, 300, 3600, 7200, 0)],
                         ['1 minute', '5 minutes', '1 hour', '2 hours', 'Never'])
        self.assertEqual(power.panel_icon_name(dict(present=False)), 'ac-adapter-symbolic')
        full = dict(present=True, capacity=80, status='Discharging', ac_online=False)
        self.assertIsNone(power.panel_icon(full))
        def corner(battery, **flags):
            image = power.panel_icon(battery, **flags)
            offset = 28 * image.get_rowstride() + 28 * image.get_n_channels()
            return image.get_width(), tuple(image.get_pixels()[offset:offset + 3])
        self.assertEqual(corner(full, keep_awake=True, keep_unlocked=True), (36, (0xFF, 0xCB, 0x80)))
        self.assertEqual(corner(dict(present=False), keep_awake=True), (36, (0x73, 0xDE, 0xAD)))
        self.assertIsNotNone(power.panel_icon(dict(full, capacity=15)))


if __name__ == '__main__':
    unittest.main(verbosity=2)
