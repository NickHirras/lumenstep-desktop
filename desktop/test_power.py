# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit and GTK3 integration tests for desktop/power.py."""
import os
from pathlib import Path
import socket
import sys
import tempfile
import time
import unittest
from unittest import mock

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
            {'available': False, 'profiles': [], 'active': None},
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
        snap = power.read_power_profiles(bus=bus, enabled=True)
        self.assertEqual(
            snap,
            {
                'available': True,
                'profiles': ['power-saver', 'balanced', 'performance'],
                'active': 'balanced',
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


if __name__ == '__main__':
    unittest.main(verbosity=2)
