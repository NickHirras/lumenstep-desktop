# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise the Settings socket commands without contacting a real firewall."""
import os
import sys
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import gi
gi.require_version('Gtk', '3.0')
gi.require_version('GtkLayerShell', '0.1')
import settings


class FirewallSettings(unittest.TestCase):
    def setUp(self):
        self.view = settings.Settings.__new__(settings.Settings)
        self.view.channel = object()
        self.view.publish = Mock()
        self.view.firewall = {}

    def send(self, key, value):
        self.view.dispatch(self.view.channel, [key, value])

    @patch('settings.subprocess.run')
    def test_preview_never_calls_helper(self, run):
        self.send('firewall.pageActive', True)
        self.send('firewall', {'op': 'enable'})
        run.assert_not_called()
        self.assertNotIn('enabled', self.view.firewall)
        self.assertIn('installed', self.view.firewall['error'])

    @patch('settings.TEST', False)
    @patch('settings.installed_login', return_value=True)
    @patch('settings.threading.Thread')
    def test_one_change_at_a_time(self, thread, installed):
        self.send('firewall', {'op': 'enable'})
        self.send('firewall', {'op': 'disable'})
        thread.assert_called_once()
        self.assertTrue(self.view.firewall['busy'])
        self.view._firewall_finished({'enabled': True}, 'enable')
        self.view._firewall_finished({'connections': ['test']}, 'connections')
        self.assertTrue(self.view.firewall['enabled'])
        self.view._firewall_finished({'apps': [], 'appsNote': 'Unavailable'}, 'apps')
        self.view._firewall_finished({'enabled': True}, 'status')
        self.assertEqual(self.view.firewall['appsNote'], 'Unavailable')
        self.send('firewall.pageActive', False)
        self.assertNotIn('apps', self.view.firewall)
        self.assertNotIn('appsNote', self.view.firewall)
        self.assertNotIn('connections', self.view.firewall)
        self.view._firewall_finished({'connections': ['late']}, 'connections')
        self.assertNotIn('connections', self.view.firewall)
        self.view._firewall_finished({'error': 'Unavailable'}, 'status')
        self.assertNotIn('enabled', self.view.firewall)
        self.assertFalse(self.view.firewall['busy'])
