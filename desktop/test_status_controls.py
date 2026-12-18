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


if __name__ == '__main__':
    unittest.main()
