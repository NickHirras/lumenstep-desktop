# SPDX-License-Identifier: GPL-2.0-or-later
"""Synthetic network and backlight state. Never use a live service."""
import unittest
from unittest.mock import Mock, patch

import gi
gi.require_version('Gtk', '3.0')
gi.require_version('GtkLayerShell', '0.1')
from gi.repository import Gtk

import settings
import status_controls as controls
import wifi


class NetworkTests(unittest.TestCase):
    def read(self, radio='enabled', hardware='enabled', permission='yes'):
        data = dict(ip='', device='', manager=False)
        query = Mock(side_effect=[r'wl0:wifi:connected:Studio\: West', '192.0.2.4/24',
                                  f'portal:{hardware}:{radio}',
                                  'org.freedesktop.NetworkManager.enable-disable-wifi:' + permission])
        wifi.read_status(data, query)
        return data

    def test_state_and_permission(self):
        data = self.read()
        self.assertEqual(data['connection'], 'Studio: West')
        self.assertEqual(controls.connection_detail(data), 'Sign-in required · 192.0.2.4')
        self.assertTrue(wifi.can_scan(data))
        self.assertFalse(wifi.can_scan(self.read(hardware='disabled')))
        self.assertFalse(wifi.can_scan(self.read(radio='disabled')))
        self.assertFalse(self.read(permission='no')['wifiAllowed'])
        data = dict(manager=False)
        wifi.read_status(data, Mock(side_effect=OSError()))
        self.assertFalse(data['manager'])
        self.assertFalse(wifi.can_scan(data))

    def test_network_footer_keeps_exported_choices(self):
        settings = Mock(data=self.read())
        original = [dict(title='VPN', children=[dict(title='Studio')])]
        rows = controls.network_rows(original, settings.data)
        self.assertEqual(rows[:1], original)
        self.assertEqual(rows[-1]['id'], 'network-settings')
        menu = Gtk.Menu()
        self.addCleanup(menu.destroy)
        vpn = Gtk.MenuItem(label='VPN')
        menu.append(vpn)
        for _ in range(2):
            controls.network_footer(menu, settings)
            menu.show_all()
            first, rule, info, action = menu.get_children()
            self.assertEqual(first, vpn)
            self.assertFalse(info.get_sensitive())
            self.assertEqual(action.get_label(), controls.NETWORK_SETTINGS)
        action.activate()
        settings.show.assert_called_once_with()

    def test_join_modes_and_guards(self):
        self.assertEqual(wifi.join_mode('WPA2', True), 'connected')
        self.assertEqual(wifi.join_mode('WPA2', False), 'password')
        self.assertEqual(wifi.join_mode('WPA2 802.1X', False), 'editor')
        self.assertEqual(wifi.join_mode('--', False), 'open')
        s = settings.Settings.__new__(settings.Settings)
        s.channel, s.pool, s.network_busy = object(), Mock(), False
        s.data = self.read(hardware='disabled')
        s.wireless_task('scan', '')
        with self.assertRaises(ValueError):
            s.wireless_task('wireless', 1)
        s.data = self.read(permission='no')
        with self.assertRaises(ValueError):
            s.wireless_task('wireless', 0)
        s.networks = [(('Sample', 'WPA2'), (True, 42, 'sample'))]
        for index in (-1, 0):
            with self.assertRaises(ValueError):
                s.wireless_task('join', [index, ''])
        s.pool.submit.assert_not_called()
        s.networks = [(('Sample', '--'), (False, 42, 'sample'))]
        with patch.object(wifi, 'join') as join:
            s.wireless_task('join', [0, 'ignored'])
            s.pool.submit.call_args.args[0]()
            join.assert_called_once_with('sample', None)
            with self.assertRaises(ValueError):
                s.wireless_task('saved', '')


class PowerTests(unittest.TestCase):
    def setUp(self):
        self.settings = Mock()
        self.layers = self.settings.desktop.layers
        self.layers.sizes = {'Left': (640, 360)}
        self.allowed = Mock(return_value=True)
        self.controls = controls.PowerControls(self.settings, self.allowed)
        self.light = dict(device='panel', percent=45)
        self.state = dict(battery=dict(present=True, capacity=68, status='Discharging', ac_online=False),
                          backlight=self.light)
        self.enterContext(patch.object(controls.power, 'read_power_state', return_value=self.state))
        self.open()

    def open(self):
        self.controls.native(self.layers, dict(kind='panelIndicator', x=420, output='Left'))

    def send(self, **changes):
        action = dict(kind='powerControls', action='brightness', serial=1, device='panel', value=46)
        self.controls.native(self.layers, dict(action, **changes))

    def test_live_state_read_only_and_dismissal(self):
        self.assertTrue(self.layers.send.call_args.kwargs['editable'])
        self.assertEqual(self.layers.send.call_args.kwargs['source'], 'On battery')
        self.allowed.return_value = False
        self.controls.update(self.state)
        self.assertFalse(self.layers.send.call_args.kwargs['editable'])
        self.send()
        self.assertFalse(self.controls.timer)
        self.state['battery']['present'] = False
        self.controls.update(self.state)
        self.assertFalse(self.layers.send.call_args.kwargs['present'])
        self.assertIsNone(self.controls.output)
        self.send(action='settings')
        self.settings.show.assert_not_called()

    def test_stale_panel_and_unknown_actions(self):
        for change in (dict(value=True), dict(value=0), dict(value=101), dict(device='other'),
                       dict(action='suspend'), dict(serial=0)):
            self.send(**change)
        self.assertFalse(self.controls.timer)
        self.open()
        self.send(action='settings')
        self.settings.show.assert_not_called()
        self.send(action='settings', serial=2)
        self.settings.show.assert_called_once_with(6)
        self.settings.request.assert_not_called()

    def test_recheck_device_and_access_at_commit(self):
        with patch.object(controls.GLib, 'timeout_add', return_value=1) as schedule:
            self.send()
            _, commit, device, value = schedule.call_args.args
            self.light['device'] = 'replacement'
            commit(device, value)
            self.light['device'] = device
            self.allowed.return_value = False
            commit(device, value)
            self.settings.request.assert_not_called()
            self.allowed.return_value = True
            commit(device, value)
            self.settings.request.assert_called_once_with(b'brightness 46')

    def test_battery_saver_badge_and_power_profile_selection(self):
        self.settings.power_profiles_snapshot.return_value = {
            'available': True,
            'profiles': ['power-saver', 'balanced', 'performance'],
            'active': 'power-saver',
        }
        self.settings.battery_saver = Mock(saver_active=True)
        self.controls.update(self.state)
        sent = self.layers.send.call_args.kwargs
        self.assertEqual(sent['source'], 'On battery · Battery Saver')
        self.assertEqual(sent['profiles'], ['power-saver', 'balanced', 'performance'])
        self.assertEqual(sent['profileLabels'], ['Saver', 'Balanced', 'Performance'])
        self.assertEqual(sent['profile'], 'power-saver')
        self.assertTrue(sent['profileEditable'])

        self.controls.native(self.layers, dict(kind='powerControls', action='profile',
                                               serial=1, profile='balanced'))
        self.settings.set_power_mode.assert_called_once_with('balanced')
        self.settings.set_power_mode.reset_mock()
        self.controls.native(self.layers, dict(kind='powerControls', action='profile',
                                               serial=1, profile='invalid'))
        self.settings.set_power_mode.assert_not_called()

    def test_time_estimate_summary_and_open_popover_tooltip_suppression(self):
        self.state['battery']['time_to_empty'] = 4500
        self.controls.update(self.state)
        sent = self.layers.send.call_args.kwargs
        self.assertEqual(sent['summary'], '68% · 1 hr 15 min left')
        self.assertEqual(sent['timeToEmpty'], 4500)

        # Simulate an active GTK PowerPopover anchor receiving periodic tooltip refreshes.
        anchor = Gtk.Button()
        anchor.set_tooltip_text('Power · 68% · 1 hr 15 min left')
        self.assertTrue(anchor.get_has_tooltip())
        popup = Mock(anchor=anchor)
        anchor.set_has_tooltip(False)
        self.controls.popup = popup
        try:
            anchor.set_tooltip_text('Power · 67% · 1 hr 10 min left')
            self.controls.update(self.state)
            self.assertFalse(anchor.get_has_tooltip())
        finally:
            self.controls.popup = None
            anchor.destroy()


if __name__ == '__main__':
    unittest.main()
