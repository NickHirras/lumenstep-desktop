# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise the shell console against isolated settings, services and data."""
import json
import os
from pathlib import Path
import tempfile
from types import SimpleNamespace as NS
import unittest
from unittest.mock import Mock, call, patch
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import gi
gi.require_version('Gtk', '3.0')
gi.require_version('GtkLayerShell', '0.1')
from gi.repository import GLib

import clock_format
from activities import ActivitiesController
from bluetooth import ADAPTER_IFACE, DEVICE_IFACE, BluetoothService
from console_services import device_actions, device_candidates, device_review, handle, restore_awake
from displays import DisplayOutput, DisplayMode
from notifications import Store
from privacy import PrivacyAccess, PrivacyTracker, CAP_MIC
from settings import Settings
from status_controls import NETWORK_FIXTURE_NAME, NetworkControls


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
        for _ in range(20):     # Other work that is ready may go first.
            if source.is_destroyed():
                break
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

    def candidates(self, *words):
        return device_candidates(list(words), lambda argv: self.call(*argv))

    def test_audio_actions_bind_the_selected_device(self):
        s = self.settings
        s.set_media_device, s.set_media_volume, s.set_media_mute = Mock(), Mock(), Mock()
        sink = dict(id='dock', label='Speakers', volume=50, mute=False)
        usb = dict(sink, id='usb')
        mic = dict(id='mic', label='Headset', volume=145, mute=True)
        s.data = dict(sink=dict(devices=[sink, usb, dict(sink, id='off', available=False)], selected=sink),
                      source=dict(devices=[mic], selected=mic))
        data = self.call('audio')
        out, other, offline = [d['target'] for d in data['outputs']]
        source = data['inputs'][0]['target']
        self.assertIn('█████░░░░░ 50%', data['lines'][0])
        self.assertEqual(set(self.candidates('audio', 'use')), {out, other})
        self.assertEqual(set(self.candidates('audio', 'input', 'use')), {source})
        actions = dict(device_actions(data))
        self.assertIn(f'/audio volume 55 {out}', actions)
        self.assertIn(f'/audio use {other}', actions)
        self.assertIn(f'/audio input unmute {source}', actions)
        self.assertNotIn(offline, str(actions))
        self.assertFalse(list(device_actions(dict(outputs=[dict(name='DP-1')]))))
        self.call('audio', 'input', 'volume', '150', source)
        s.set_media_volume.assert_called_once_with('source', 150)
        s.data['sink']['selected'] = usb
        for args in [('volume', '55', out), ('mute', out), ('use', 'Speakers'), ('input', 'volume', '151')]:
            with self.assertRaises(ValueError):
                self.call('audio', *args)
        s.set_media_mute.assert_not_called()
        s.set_media_volume.assert_called_once()
        self.call('audio', 'use', out)
        s.set_media_device.assert_called_once_with('sink', 'dock')

    @patch.dict(os.environ, LUMEN_BLUEZ_BUS='')
    def test_bluetooth_review_tracks_the_device_through_changes(self):
        service = self.settings.bluetooth_service = BluetoothService(enabled=False)
        service._call_async = Mock()
        adapter = '/org/bluez/hci0'
        path = adapter + '/dev_private'
        props = dict(Alias='Headphones', Paired=True, Connected=False)
        service._objects = {adapter: {ADAPTER_IFACE: dict(Powered=True)}, path: {DEVICE_IFACE: props},
                            adapter + '/dev_other': {DEVICE_IFACE: dict(props)},
                            adapter + '/dev_nearby': {DEVICE_IFACE: dict(Alias='Nearby')}}
        service._rebuild()
        data = self.call('bluetooth')
        self.assertNotIn('Nearby', str(data))
        self.assertNotIn('private', str(data))
        targets = self.candidates('bluetooth', 'connect')
        self.assertEqual(len(targets), 2)
        with self.assertRaises(ValueError):
            self.call('bluetooth', 'connect', 'Headphones')
        target = data['devices'][1]['target']
        args = ['bluetooth', 'connect', target]
        self.assertIn('/' + ' '.join(args), dict(device_actions(data)))
        self.assertTrue(device_review(args))
        self.assertFalse(device_review([*args, '--dry-run']))
        review = self.call(*args, '--dry-run')
        self.assertIn('Headphones', review['lines'][0])
        self.assertNotIn('private', str(review))
        for state in (dict(Blocked=True), dict(Paired=False), dict(Alias='New name')):
            service._objects[path][DEVICE_IFACE] = dict(props, **state)
            service._rebuild()
            with self.assertRaises(ValueError):
                self.call(*args, '--revision', review['revision'])
        service._call_async.assert_not_called()
        service._objects[path][DEVICE_IFACE] = props
        service._rebuild()
        self.assertTrue(self.call(*args, '--revision', review['revision'])['requested'])
        self.assertEqual(service._call_async.call_args.args, (path, DEVICE_IFACE, 'Connect'))
        self.assertNotIn(target, self.candidates('bluetooth', 'connect'))
        service._call_async.call_args.kwargs['on_done'](True, '')
        props.update(Connected=True)
        service._rebuild()
        self.assertIn(target, self.candidates('bluetooth', 'disconnect'))
        self.call('bluetooth', 'disconnect', target)
        self.assertEqual(service._call_async.call_args.args, (path, DEVICE_IFACE, 'Disconnect'))

    def test_network_reviews_recheck_permissions_profile_and_connection(self):
        s = self.settings
        s.network_controls = NetworkControls(s)
        s.refresh_once = Mock()
        self.enterContext(patch.dict(os.environ, LUMEN_CONNECTIVITY_TEST='1', LUMEN_RUN=self.profile.name))
        fixture = Path(self.profile.name) / NETWORK_FIXTURE_NAME
        fixture.write_text(json.dumps(dict(connection='Lab', vpns=[
            dict(uuid='private', name='Work VPN', active=False),
            dict(uuid='busy', name='Pending', active=False, activating=True)])))
        self.assertTrue(s.network_controls._sync_fixture_if_present())
        data = self.call('network')
        self.assertNotIn('private', str(data))
        target, = self.candidates('network', 'vpn', 'connect')
        self.assertIn('/network vpn connect ' + target, dict(device_actions(data)))
        self.assertIn('/network wifi off', dict(device_actions(data)))
        args = ['network', 'vpn', 'connect', 'Work VPN']
        review = self.call(*args, '--dry-run')
        s.data['vpns'][0]['uuid'] = 'replacement'
        with self.assertRaises(ValueError):
            self.call(*args, '--revision', review['revision'])
        s.refresh_once.assert_not_called()
        s.network_controls._sync_fixture_if_present()
        self.call(*args, '--revision', review['revision'])
        self.assertEqual(self.call('network')['vpns'], ['Work VPN'])
        self.assertIn(target, self.candidates('network', 'vpn', 'disconnect'))
        self.call('network', 'vpn', 'disconnect', target)
        args = ['network', 'wifi', 'off']
        review = self.call(*args, '--dry-run')
        self.assertIn('Lab', str(review['lines']))
        for state in (dict(wifiAllowed=False), dict(connection='Changed'), dict(manager=False)):
            s.data.update(state)
            with self.assertRaises(ValueError):
                self.call(*args, '--revision', review['revision'])
            s.network_controls._sync_fixture_if_present()
        self.assertTrue(self.call('network')['wireless'])
        self.call(*args, '--revision', review['revision'])
        self.assertFalse(self.call('network')['wireless'])
        self.assertEqual(s.refresh_once.call_count, 3)

    @patch.dict(os.environ, NO_COLOR='1')
    def test_tui_pick_review_cancel_and_refresh(self):
        import curses
        import console_cli
        import console_tui

        s = self.settings
        s.data = dict(manager=True, wireless=True, wifiAllowed=True, wifiHardware=True,
                      connection='Lab', deviceType='wifi', vpns=[dict(uuid='id', name='Work VPN')])
        s.network_controls = Mock()

        def rpc(argv):
            if argv == ['status']:
                return dict(lines=['Workspace 1'], personal=False, dnd=False)
            return self.call(*argv)

        self.enterContext(patch.object(console_cli, 'rpc', rpc))
        self.enterContext(patch.object(console_tui, 'candidates',
                                     lambda words, **opts: console_cli.candidates(words, rpc, **opts)))
        screen = Mock()
        screen.getmaxyx.return_value = (20, 65)
        view = console_tui.Console(screen)
        view.set_line('/network')
        view.submit()
        view.draw()
        view.key('\t')
        view.draw()
        view.key(curses.KEY_DOWN)
        view.key('\t')
        self.assertTrue(view.line.startswith('/network vpn connect @vpn-'))
        self.assertFalse(s.network_controls.mock_calls)
        view.draw()
        view.key('\n')
        self.assertEqual(view.pending[0], 'Connect VPN')
        view.draw()
        view.key('\n')
        view.key('\x1b')
        self.assertIsNone(view.pending)
        self.assertFalse(s.network_controls.mock_calls)
        view.set_line('/network vpn connect @work')
        view.draw()
        self.assertEqual(view.options[0][1], 'Work VPN')
        event = (0, 5, min(view.picks), 0, curses.BUTTON1_CLICKED)
        with patch('console_tui.curses.getmouse', return_value=event):
            view.mouse()
        self.assertFalse(s.network_controls.mock_calls)
        view.draw()
        view.key('\n')
        view.key('y')
        s.network_controls.toggle_vpn.assert_called_once_with('id', True)
        view.set_line('/network wifi off')
        view.submit()
        s.data.update(connection='Changed')
        with self.assertRaisesRegex(ValueError, 'changed'):
            view.key('y')
        s.network_controls.set_wifi_powered.assert_not_called()
        # The dashboard itself is safe to recall. No connection details or
        # changes to Wi-Fi or VPN settings enter either history.
        self.assertEqual(view.history, ['/network'])
        self.assertEqual(view.sessions.history, [])

    def test_network_credentials_and_pairing_stay_in_settings(self):
        self.settings.show = Mock()
        for command, action in [('network', 'join'), ('bluetooth', 'pair')]:
            with self.assertRaises(ValueError) as caught:
                self.call(command, action, 'private')
            self.assertNotIn('private', str(caught.exception))
            self.assertFalse(device_review([command, 'open']))
            self.call(command, 'open')
            self.settings.show.assert_called_with(command)

    @patch.dict(os.environ, {'LUMEN_PERSONAL': '1'}, clear=True)
    def test_dashboard_status_limits_hardware_to_private_logins(self):
        d = self.desktop
        d.workspaces = NS(panel_model=lambda: dict(name='Studio', reducedMotion=False))
        d.switcher = NS(live_windows=[])
        d.activities = NS(items=lambda: [])
        self.settings.appearance = NS(state=dict(accent='1766D8'), effective_scheme=lambda: 'light')
        self.settings.data = dict(device='wifi0', deviceType='wifi')
        preview = self.call('status')
        self.assertFalse(preview['personal_login'])
        self.assertEqual((preview['accent'], preview['appearance']), ('1766D8', 'light'))
        self.assertNotIn('device', preview)
        os.environ['LUMEN_LOGIN'] = '1'
        self.settings.power_controls = NS(state=dict(present=True, capacity=76))
        session = self.call('status')
        self.assertTrue(session['personal_login'])
        self.assertEqual((session['device'], session['battery']), ('wifi0', 76))
        self.assertEqual(self.call('network')['deviceType'], 'wifi')
        self.store.set_sharing_privacy(True)
        shared = self.call('status')
        self.assertTrue(shared['sharing'])
        self.assertNotIn('device', shared)
        self.assertNotIn('battery', shared)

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

    def power(self, **changes):
        state = dict(present=True, hasBattery=True, source='On battery', summary='82% · 3 hr left', capacity=82,
                     charging=False, acOnline=False, powerWatts=11.84, healthPercent=92, cycleCount=214,
                     chargeLimitSupported=True, chargeLimit=80, saverActive=False, manualSaver=False,
                     autoSaver=True, autoSaverPercent=20, device='panel', brightness=60, editable=True,
                     kbdDevice='keys', kbdBrightness=40, kbdEditable=True,
                     profiles=['power-saver', 'balanced', 'performance'], profile='balanced',
                     profileEditable=True, tlpActive=False, stayAwakeMode='off', stayAwakeDuration='indefinite',
                     stayAwakeRemaining=None, effectiveKeepAwake=False, effectiveKeepUnlocked=False,
                     autoAwakeReasons=[], activeRuleSource='battery', displayOffSeconds=300,
                     lockDelaySeconds=60, sleepDelaySeconds=0, lidAction='sleep') | changes
        for name in ('PERSONAL', 'SEAT'):
            self.enterContext(patch('settings.' + name, True))
        self.settings.power_controls = Mock(state=state)
        return self.settings.power_controls

    def test_power_summary_covers_laptops_and_desktops(self):
        self.power(stayAwakeMode='awake', stayAwakeDuration='1h', stayAwakeRemaining=2690, effectiveKeepAwake=True,
                   autoAwakeReasons=['Assistant', 'SSH session'])
        data = self.call('power')
        self.assertEqual(data['lines'], [
            '82% · 3 hr left · On battery · 11.8 W', 'Battery  92% health · 214 cycles · 80% limit',
            'On Battery · Display off 5 min · Lock 1 min · Suspend Never', 'Power profile  balanced',
            'Brightness  60%', 'Keyboard brightness  40%', 'Battery Saver  Off · Automatic at 20%',
            'Stay awake  Keep Awake · 45 min left · Auto: Assistant, SSH session'])
        self.assertTrue(data['discharging'])
        self.power(hasBattery=False, source='AC power', summary='No battery', capacity=None, acOnline=True,
                   powerWatts=None, healthPercent=None, cycleCount=None, chargeLimit=None, profile='', profiles=[],
                   tlpActive=True, device='', kbdDevice='', activeRuleSource='ac',
                   autoAwakeReasons=['Claude Code'], effectiveKeepAwake=True)
        data = self.call('power')
        self.assertEqual(data['lines'], ['AC Power · Desktop',
                                         'Plugged In · Display off 5 min · Lock 1 min · Suspend Never',
                                         'Power profile  TLP', 'Stay awake  Auto: Claude Code'])
        self.assertIsNone(data['brightness'])
        self.assertNotIn('/power saver on', dict(device_actions(data)))
        with self.assertRaisesRegex(ValueError, 'battery'):
            self.call('power', 'saver', 'on')
        with self.assertRaisesRegex(ValueError, 'TLP'):
            self.power(tlpActive=True, profileEditable=False)
            self.call('power', 'profile', 'balanced')

    def test_power_changes_validate_before_dispatch(self):
        controls = self.power()
        self.settings.show = Mock()
        for args, expected in ((('brightness', '55'), call.change('panel', 55)),
                               (('kbd-brightness', '0'), call.change_kbd_brightness(0)),
                               (('profile', 'performance'), call.change_profile('performance')),
                               (('saver', 'on'), call.set_battery_saver(True)),
                               (('saver', 'off'), call.set_battery_saver(False)),
                               (('awake', 'on'), call.set_stay_awake('awake', 'indefinite')),
                               (('awake', 'agents'), call.set_stay_awake('awake', 'agents')),
                               (('awake', '2h'), call.set_stay_awake('awake', '2h')),
                               (('awake', 'off'), call.set_stay_awake('off'))):
            controls.reset_mock()
            self.assertTrue(self.call('power', *args)['requested'])
            self.assertEqual(controls.mock_calls, [expected])
        controls.reset_mock()
        for args in (('brightness', '0'), ('brightness', '101'), ('kbd-brightness', '101'), ('kbd-brightness', '-1'),
                     ('profile', 'turbo'), ('saver', 'auto'), ('awake', '3h'), ('awake',), ('keep-unlocked',),
                     ('keep-unlocked', 'on'), ('keep-unlocked', 'off', '--dry-run'), ('open', 'now')):
            with self.subTest(args=args), self.assertRaises(ValueError):
                self.call('power', *args)
        controls.state.update(kbdDevice='')
        with self.assertRaises(ValueError):
            self.call('power', 'kbd-brightness', '50')
        del controls.state['stayAwakeMode']
        for args in (('awake', '1h'), ('keep-unlocked', '1h')):
            with self.assertRaisesRegex(ValueError, 'unavailable'):
                self.call('power', *args)
        self.assertFalse(controls.mock_calls)
        self.call('power', 'open')
        self.settings.show.assert_called_once_with('power')

    def test_keep_unlocked_review_binds_the_current_mode(self):
        controls = self.power()
        args = ['power', 'keep-unlocked', '1h']
        self.assertTrue(device_review(args))
        self.assertFalse(device_review([*args, '--dry-run']))
        self.assertFalse(device_review(['power', 'keep-unlocked', 'off']))
        self.assertFalse(device_review(['power', 'awake', '1h']))
        review = self.call(*args, '--dry-run')
        self.assertTrue(review['preview'])
        text = ' '.join(review['lines'])
        for part in ('for 1 hr', 'will not lock automatically', 'Super+L', 'before suspend'):
            self.assertIn(part, text)
        for bad in (['power', 'keep-unlocked', 'indefinite'], args):
            controls.state['stayAwakeMode'] = 'off' if bad != args else 'awake'
            with self.assertRaisesRegex(ValueError, 'changed'):
                self.call(*bad, '--revision', review['revision'])
        self.assertFalse(controls.mock_calls)
        controls.state['stayAwakeMode'] = 'off'
        self.call(*args, '--revision', review['revision'])
        controls.set_stay_awake.assert_called_once_with('unlocked', '1h')
        controls.reset_mock()
        controls.state['stayAwakeMode'] = 'awake'
        self.assertFalse(self.call('power', 'keep-unlocked', 'off')['requested'])
        self.assertFalse(controls.mock_calls)
        controls.state['stayAwakeMode'] = 'unlocked'
        self.assertIn('/power awake off', dict(device_actions(self.call('power'))))
        self.assertTrue(self.call('power', 'keep-unlocked', 'off')['requested'])
        controls.set_stay_awake.assert_called_once_with('off')

    def test_restoring_an_unlocked_period_never_extends_it(self):
        controls = self.power()
        with patch('console_services.time.monotonic', return_value=100):
            for prior, deadline, expected in (
                    (('unlocked', '1h'), 3690, ('unlocked', '1h')), (('unlocked', '2h'), 3000, ('unlocked', '30m')),
                    (('unlocked', '1h'), 900, ('off',)), (('unlocked', 'agents'), None, ('unlocked', 'agents')),
                    (('awake', '2h'), 900, ('awake', '2h')), (('awake', '2h'), 99, ('off',)),
                    (('off', None), None, ('off',))):
                restore_awake(self.settings, prior, deadline)
                self.assertEqual(controls.set_stay_awake.call_args, call(*expected), prior)

    def test_power_completion(self):
        self.power()
        self.assertIn('keep-unlocked', self.candidates('power'))
        self.assertEqual(self.candidates('power', 'profile'), ('power-saver', 'balanced', 'performance'))
        self.assertIn('agents', self.candidates('power', 'awake'))
        self.assertNotIn('on', self.candidates('power', 'keep-unlocked'))
        self.assertEqual(self.candidates('power', 'keep-unlocked', '1h'), ('--dry-run',))
        for words in (('power', 'keep-unlocked', 'off'), ('power', 'open'), ('power', 'awake', '1h')):
            self.assertFalse(self.candidates(*words))

    @patch.dict(os.environ, NO_COLOR='1')
    def test_tui_power_dashboard_and_unlocked_review(self):
        import console_cli
        import console_tui

        controls = self.power()

        def rpc(argv):
            if argv == ['status']:
                return dict(lines=['Workspace 1'], personal=True, dnd=False)
            return self.call(*argv)

        self.enterContext(patch.object(console_cli, 'rpc', rpc))
        screen = Mock()
        screen.getmaxyx.return_value = (24, 80)
        view = console_tui.Console(screen)
        view.set_line('/power')
        view.submit()
        self.assertEqual(view.dashboard.topic, 'power')
        view.draw()
        view.dashboard.index = next(i for i, r in enumerate(view.dashboard.items) if r['id'] == 'unlocked')
        view.key('\n')
        self.assertEqual(view.line, '/power keep-unlocked 1h')
        view.submit()
        self.assertEqual(view.pending[0], 'Turn on Keep Unlocked')
        view.key('\n')
        view.key('\x1b')
        self.assertFalse(controls.mock_calls)
        view.set_line('/power keep-unlocked 1h')
        view.submit()
        view.key('y')
        controls.set_stay_awake.assert_called_once_with('unlocked', '1h')

    def test_only_safe_settings_and_existing_pages(self):
        s = self.settings
        s.show, s.publish = Mock(), Mock()
        state = dict(mode='light', tinted=False, accent='012345')
        s.appearance = NS(state=state, set_mode=lambda mode: state.update(mode=mode))
        self.desktop.preferences = NS(size=40, dodge=True)
        self.assertEqual(self.call('theme', 'dark')['value'], 'dark')
        self.assertEqual(self.call('settings', 'get', 'dock.size')['value'], 'medium')
        self.assertEqual(self.call('settings', 'get', 'dock.position')['value'], 'bottom')
        s.publish.assert_called_once_with()
        for args in [('set', 'mcp.enabled', '1'), ('set', 'terminal.size', '29'),
                     ('set', 'dock.dodge', 'yes'), ('set', 'appearance.mode', '2'),
                     ('set', 'dock.size', '1'), ('set', 'dock.position', 'top'), ('set', 'clock.format', '13h'), ('open', 'unknown')]:
            with self.assertRaises(ValueError):
                self.call('settings', *args)
        self.call('settings', 'open', 'network')
        s.show.assert_called_once_with('network')
        self.enterContext(patch.object(clock_format, '_session_mode', 'auto'))
        self.enterContext(patch.object(clock_format, 'sync_gsettings_clock_format'))
        self.assertEqual(self.call('settings', 'set', 'clock.format', '24H')['value'], '24h')
        self.assertEqual(self.call('settings', 'get', 'clock.format')['value'], '24h')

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
            myDevices=[dict(name='Pen', connected=True, battery=85, address='secret'),
                       dict(name='11:22:33:44:55:66', path='/dev_secret', paired=True)]))
        self.settings.data = dict(device='eth0', internet='Full', vpns=[
            dict(uuid='secret', name='Office', active=True), dict(name='secret', active=False)])
        self.assertEqual(self.call('network')['vpns'], ['Office'])
        self.assertEqual(self.call('bluetooth')['devices'][0]['battery'], 85)
        self.assertNotIn('11:22:33:44:55:66', str(self.call('bluetooth')))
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
