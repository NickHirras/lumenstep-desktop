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
        self.assertEqual(power.format_lid(lid), 'Present (state unavailable)')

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


if __name__ == '__main__':
    unittest.main(verbosity=2)
