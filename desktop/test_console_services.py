# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise the shell console against isolated settings, services and data."""
import json
from pathlib import Path
import tempfile
from types import SimpleNamespace as NS
import unittest
from unittest.mock import Mock, patch

import gi
gi.require_version('Gtk', '3.0')
gi.require_version('GtkLayerShell', '0.1')
from gi.repository import GLib

from activities import ActivitiesController
from console_services import handle
from displays import DisplayOutput, DisplayMode
from notifications import Store
from privacy import PrivacyAccess, PrivacyTracker, CAP_MIC
from settings import Settings


class ConsoleServices(unittest.TestCase):
    def setUp(self):
        self.profile = tempfile.TemporaryDirectory()
        self.addCleanup(self.profile.cleanup)
        self.store = Store(Path(self.profile.name) / 'notifications.json')
        self.store.private = lambda: self.store.sharing_privacy
        self.addCleanup(setattr, self.store, 'dnd', False)
        self.settings = Settings.__new__(Settings)
        self.settings.data = {}
        self.desktop = NS(settings=self.settings, notifications=self.store)
        self.settings.desktop = self.desktop

    def call(self, *args):
        result = handle(self.desktop, list(args))
        json.dumps(result)
        self.assertTrue(result['lines'])
        return result

    def test_quiet_timer_never_leaks_into_persisted_preferences(self):
        store = self.store
        self.assertEqual(self.call('quiet', '2h')['remaining_seconds'], 7200)
        store.set_preference('chime', False)
        self.assertFalse(Store(store.profile).dnd)
        self.assertTrue(store.dnd)
        context = GLib.MainContext.default()
        source = context.find_source_by_id(store._dnd_timer)
        self.call('quiet', '30m')
        self.assertTrue(source.is_destroyed())
        source = context.find_source_by_id(store._dnd_timer)
        source.set_ready_time(0)
        context.iteration(False)
        self.assertTrue(source.is_destroyed())
        self.assertFalse(self.call('quiet')['dnd'])

    def test_quiet_respects_manual_dnd_and_sharing(self):
        self.store.set_sharing_privacy(True)
        self.call('quiet', '15m')
        self.store.set_preference('dnd', False)
        self.assertFalse(self.store._dnd_timer)
        self.call('quiet', 'on')
        with self.assertRaises(ValueError):
            self.call('quiet', '2h')
        self.assertTrue(self.store.dnd)
        self.call('quiet', 'off')
        self.assertTrue(self.store.sharing_privacy)
        for invalid in ('0m', '25h', '-3m', '1', '30s'):
            with self.assertRaises(ValueError):
                self.call('quiet', invalid)

    def test_notifications_are_silent_and_private(self):
        self.store.present = Mock()
        result = self.call('notify', 'Report', 'Private content')
        self.assertEqual(self.store.entries[result['id']].section, 'Quiet')
        self.store.present.assert_not_called()
        counts = self.call('notifications')
        self.assertEqual(counts['new'], 0)
        self.assertNotIn('Report', json.dumps(counts))
        self.assertNotIn('Private content', json.dumps(counts))

    def test_audio_revalidates_devices_before_dispatch(self):
        s = self.settings
        s.set_media_device, s.set_media_volume, s.set_media_mute = Mock(), Mock(), Mock()
        sink = dict(id='speaker', label='Dock', available=True, volume=18, mute=False)
        other = dict(sink, id='usb', label='Desk speakers', available=False)
        s.data = dict(sink=dict(devices=[sink, other], selected=sink))
        self.assertTrue(self.call('audio')['outputs'][0]['selected'])
        for args in [('use', 'usb'), ('use', 'not-found'), ('input', 'mute'),
                     ('volume', '-1'), ('volume', '101'), ('volume', '12.5')]:
            with self.assertRaises(ValueError):
                self.call('audio', *args)
        s.set_media_device.assert_not_called()
        s.set_media_volume.assert_not_called()
        s.set_media_mute.assert_not_called()
        other['available'] = True
        self.call('audio', 'use', '@Desk', 'speakers')
        s.set_media_device.assert_called_once_with('sink', 'usb')
        self.call('audio', 'volume', '55')
        s.set_media_volume.assert_called_once_with('sink', 55)
        self.call('audio', 'mute')
        s.set_media_mute.assert_called_once_with('sink', True)

    @patch('settings.PERSONAL', False)
    def test_preview_hides_host_power_data(self):
        self.assertFalse(self.call('power')['available'])
        with self.assertRaises(ValueError):
            self.call('power', 'brightness', '50')

    @patch('settings.PERSONAL', True)
    @patch('settings.SEAT', True)
    def test_power_controls_follow_panel_availability(self):
        controls = self.settings.power_controls = NS(state={}, change=Mock(), change_profile=Mock())
        with self.assertRaises(ValueError):
            self.call('power', 'brightness', '50')
        controls.state.update(present=True, device='backlight', editable=True, profileEditable=True,
                              profiles=['balanced', 'power-saver'], source='Plugged in', summary='70%')
        self.call('power', 'brightness', '50')
        controls.change.assert_called_once_with('backlight', 50)
        with self.assertRaises(ValueError):
            self.call('power', 'profile', 'performance')
        self.call('power', 'profile', 'balanced')
        controls.change_profile.assert_called_once_with('balanced')

    def test_only_safe_settings_and_existing_pages(self):
        s = self.settings
        s.show, s.publish = Mock(), Mock()
        state = dict(mode='light', tinted=False, accent='012345')
        s.appearance = NS(state=state, set_mode=lambda mode: state.update(mode=mode))
        self.desktop.preferences = NS(size=40, dodge=True)
        self.assertEqual(self.call('theme', 'dark')['value'], 'dark')
        self.assertEqual(self.call('settings', 'get', 'dock.size')['value'], 'medium')
        s.publish.assert_called_once_with()
        for args in [('set', 'mcp.enabled', '1'), ('set', 'terminal.size', '29'),
                     ('set', 'dock.dodge', 'yes'), ('set', 'appearance.mode', '2'),
                     ('set', 'dock.size', '1'), ('open', 'unknown')]:
            with self.assertRaises(ValueError):
                self.call('settings', *args)
        self.call('settings', 'open', 'network')
        s.show.assert_called_once_with('network')

    def test_jobs_keep_identity_across_updates_and_hide_during_sharing(self):
        a = self.desktop.activities = ActivitiesController(
            self.desktop, desktop_dirs=[self.profile.name], enable_socket=False, enable_mpris=False)
        self.addCleanup(a.shutdown)
        command = Mock(return_value=True)
        item = dict(app_key='Files', app_id='Files', app_name='Files', icon_key='files',
                    label='Personal.pdf', total=100, can_stop=True, command=command)
        a.set_local('abc', completed=7, **item)
        job = self.call('jobs')['jobs'][0]
        ident = job['id']
        self.assertEqual(job['percent'], 7)
        a.set_local('abc', completed=42, **item)
        self.assertEqual(self.call('jobs')['jobs'][0]['id'], ident)
        self.call('jobs', 'show', ident)
        self.assertEqual(command.call_args.args[0], 'show')
        self.call('jobs', 'cancel', ident)
        self.assertEqual(command.call_args.args[0], 'stop')
        a.drop_local('abc')
        a.set_local('abc', **item)
        with self.assertRaises(ValueError):
            self.call('jobs', 'cancel', ident)
        self.assertEqual(command.call_count, 2)
        self.store.set_sharing_privacy(True)
        self.assertNotIn('Personal.pdf', json.dumps(self.call('jobs')))

    def test_privacy_and_connectivity_snapshots_omit_secrets(self):
        snapshot = PrivacyTracker().update([PrivacyAccess(CAP_MIC, 'call', 'Call', stop_target='secret')])
        self.desktop.privacy = NS(snapshot=lambda: snapshot)
        self.settings.bluetooth_service = NS(state=dict(
            present=True, powered=True, pairingRequest=dict(displayCode='secret'),
            myDevices=[dict(name='Pen', connected=True, battery=85, address='secret')]))
        self.settings.data = dict(device='eth0', internet='Full', vpns=[
            dict(uuid='secret', name='Office', active=True), dict(name='secret', active=False)])
        self.assertEqual(self.call('network')['vpns'], ['Office'])
        self.assertEqual(self.call('bluetooth')['devices'][0]['battery'], 85)
        self.assertEqual(self.call('privacy')['active'][0]['appName'], 'Call')
        for command in ('network', 'bluetooth', 'privacy'):
            self.assertNotIn('secret', json.dumps(self.call(command)))

    def test_displays_use_live_modes_only(self):
        live = DisplayOutput('DP-1', serial='private', current_mode=DisplayMode(1280, 720, 60000))
        self.settings.displays = NS(live_outputs=[live], draft_outputs=[DisplayOutput('DP-2')])
        result = self.call('displays')
        self.assertEqual(result['outputs'][0]['name'], 'DP-1')
        self.assertNotIn('private', json.dumps(result))
        self.assertNotIn('DP-2', json.dumps(result))


if __name__ == '__main__':
    unittest.main()
