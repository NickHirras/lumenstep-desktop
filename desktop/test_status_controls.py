# SPDX-License-Identifier: GPL-2.0-or-later
"""Synthetic network and backlight state. Never use a live service."""
import json
from pathlib import Path
import socket
import tempfile
import unittest
from unittest.mock import Mock, patch
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import gi
gi.require_version('Gtk', '3.0')
gi.require_version('GtkLayerShell', '0.1')

import live_values
import session_exit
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
        home = dict(ssid='Home', bssid='home', uuid='1', connected=True, saved=True, joinMode='connected', bars=4)
        cafe = dict(ssid='Cafe', bssid='cafe', uuid='', connected=False, saved=False, joinMode='open', bars=2)
        s.data = self.read()
        s.networks, s.saved = [home, cafe], [('Cabin', '2')]
        # A request names one of the networks this page listed, and nothing else.
        for key, value in (('join', ['home', '']), ('join', ['elsewhere', '']), ('join', ['cafe', 1]), ('join', [0, '']),
                           ('connect', 'cafe'), ('forget', '--help'), ('forget', 0)):
            with self.assertRaises(ValueError):
                s.wireless_task(key, value)
        s.pool.submit.assert_not_called()
        for key, value, command in (('join', ['cafe', 'ignored'], None), ('connect', '1', 'up'), ('forget', '2', 'delete')):
            s.network_busy = False
            with patch.object(wifi, 'join') as join, patch.object(wifi, 'nm') as nm:
                s.wireless_task(key, value)
                s.pool.submit.call_args.args[0]()
                if command:
                    nm.assert_called_once_with('connection', command, 'uuid', value)
                else:
                    join.assert_called_once_with('cafe', None)
        with self.assertRaises(ValueError):
            s.wireless_task('saved', '')

    def test_the_list_stays_while_joining_and_is_read_again_after(self):
        s = settings.Settings.__new__(settings.Settings)
        s.live, s.channel, s.pool, s.network_busy = Mock(), object(), Mock(), False
        s.data, s.refresh, s.publish = self.read(), Mock(), Mock()
        cafe = dict(ssid='Cafe', bssid='cafe', uuid='', connected=False, saved=False, joinMode='open', bars=2)
        s.networks, s.saved = [cafe], []
        with patch.object(settings.GLib, 'idle_add', side_effect=lambda job, *args: job(*args)), \
                patch.object(wifi, 'join'), patch.object(wifi, 'nearby_entries', return_value=[]) as look:
            s.wireless_task('join', ['cafe', ''])
            self.assertEqual((s.note, s.networks), ('Connecting…', [cafe]))
            def finish():
                job, done = s.pool.submit.call_args.args[0], s.pool.submit.return_value.add_done_callback.call_args.args[0]
                done(Mock(result=Mock(return_value=job()), exception=Mock(return_value=None)))
            finish()
            self.assertEqual((s.note, s.network_busy), ('Connected to Cafe.', True))
            finish()
            look.assert_called_once_with(rescan=False)
            self.assertEqual((s.note, s.network_busy, s.networks), ('Connected to Cafe.', False, []))


class PowerTests(unittest.TestCase):
    def setUp(self):
        self.later = Mock(return_value=1)
        self.settings = Mock(upower=False, live=live_values.LiveValues(later=self.later, cancel=Mock()))
        self.layers = self.settings.desktop.layers
        self.layers.sizes = {'Left': (640, 360)}
        self.allowed = Mock(return_value=True)
        self.controls = controls.PowerControls(self.settings, self.allowed)
        self.light = dict(device='panel', percent=45)
        self.state = dict(battery=dict(present=True, capacity=68, status='Discharging', ac_online=False),
                          backlight=self.light)
        self.enterContext(patch.object(controls.power, 'read_power_state', return_value=self.state))
        self.enterContext(patch.object(controls.power, 'read_backlight', return_value=self.light))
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
        self.settings.request.assert_not_called()
        # Losing the battery changes the contents. Only False dismisses the popover.
        self.state['battery']['present'] = False
        self.controls.update(self.state)
        self.assertTrue(self.layers.send.call_args.kwargs['present'])
        self.assertFalse(self.layers.send.call_args.kwargs['hasBattery'])
        self.send(action='dismiss')
        self.assertIsNone(self.controls.output)
        self.send(action='settings')
        self.settings.show.assert_not_called()

    def test_stale_panel_and_unknown_actions(self):
        for change in (dict(value=True), dict(value=0), dict(value=101), dict(device='other'),
                       dict(action='suspend'), dict(serial=0)):
            self.send(**change)
        self.settings.request.assert_not_called()
        self.open()
        self.send(action='settings')
        self.settings.show.assert_not_called()
        self.send(action='settings', serial=2)
        self.settings.show.assert_called_once_with(6)
        self.settings.request.assert_not_called()

    def test_recheck_device_and_access_for_each_change(self):
        self.light['device'] = 'replacement'
        self.send()
        self.light['device'] = 'panel'
        self.controls.refresh()
        self.allowed.return_value = False
        self.send()
        self.settings.request.assert_not_called()
        self.allowed.return_value = True
        self.controls.refresh()
        self.send()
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

    def test_time_estimate_summary(self):
        self.state['battery']['time_to_empty'] = 4500
        self.controls.update(self.state)
        sent = self.layers.send.call_args.kwargs
        self.assertEqual(sent['summary'], '68% · 1 hr 15 min left')
        self.assertEqual(sent['timeToEmpty'], 4500)


class ManagedPowerTests(unittest.TestCase):
    """The panel contract with a real manager, on a laptop and a desktop."""
    PROFILES = {'available': True, 'profiles': ['power-saver', 'balanced', 'performance'],
                'active': 'balanced', 'tlp_active': False}
    CONTRACT = set("""present hasBattery source summary capacity charging acOnline powerWatts healthPercent cycleCount
        chargeLimitSupported chargeLimit timeToEmpty timeToFull saverActive manualSaver autoSaver autoSaverPercent
        device brightness editable kbdDevice kbdBrightness kbdEditable profiles profileLabels profile profileEditable
        tlpActive stayAwakeMode stayAwakeDuration stayAwakeRemaining effectiveKeepAwake effectiveKeepUnlocked
        autoAwakeReasons agentKeepAwake sshKeepAwakeAc activeRuleSource displayOffSeconds lockDelaySeconds
        sleepDelaySeconds lidAction""".split())

    def start(self, *, laptop, profiles=PROFILES):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        self.now = 100.0
        supply = (dict(present=True, capacity=84, status='Discharging', ac_online=False, time_to_empty=12000,
                       power_watts=11.4, health_percent=96, cycle_count=112,
                       charge_limit_supported=True, charge_limit=80) if laptop else
                  dict(present=False, capacity=None, status='None', ac_online=None))
        self.power = dict(battery=supply, external_display=False,
                          backlight=dict(device='panel', percent=45, max=100) if laptop else None,
                          kbd_backlight=dict(device='tp::kbd_backlight', percent=50, max=2) if laptop else None,
                          lid=dict(present=laptop, state='Open' if laptop else None))
        s = self.settings = Mock(appearance=None, upower=False,
                                 live=live_values.LiveValues(later=Mock(return_value=1), cancel=Mock()))
        s.request = Mock()
        s.power_profiles_snapshot = lambda: profiles
        s.battery_saver = controls.power.BatterySaver(
            pref_path=root / 'power.json', send_seat=s.request, set_profile=s.set_profile)
        s.power_manager = controls.power.PowerManager(
            s.battery_saver, pref_path=root / 'power.json', runtime_dir=root, idle_path=root / 'idle',
            send_seat=s.request, set_profile=s.set_profile, clock=lambda: self.now)
        self.layers = s.desktop.layers
        self.layers.sizes = {'Left': (640, 360)}
        self.allowed = Mock(return_value=True)
        self.controls = controls.PowerControls(s, self.allowed)
        s.power_changed.side_effect = self.controls.refresh
        self.enterContext(patch.object(controls.power, 'read_power_state', return_value=self.power))
        self.enterContext(patch.object(controls.power, 'read_backlight', return_value=self.power['backlight']))
        self.enterContext(patch.object(controls.power, 'read_kbd_backlight', return_value=self.power['kbd_backlight']))
        s.power_manager.observe(self.power, profiles, can_edit=True)
        self.controls.native(self.layers, dict(kind='panelIndicator', x=420, output='Left'))

    def send(self, action, **values):
        self.controls.native(self.layers, dict(kind='powerControls', action=action, serial=1, **values))
        return self.layers.send.call_args.kwargs

    def test_contract_on_both_kinds_of_computer(self):
        self.start(laptop=True)
        state = self.controls.state
        self.assertEqual(self.CONTRACT - set(state), set())
        self.assertEqual((state['source'], state['summary']), ('On battery', '84% · 3 hr 20 min left'))
        self.assertEqual((state['powerWatts'], state['healthPercent'], state['cycleCount'], state['chargeLimit']),
                         (11.4, 96, 112, 80))
        self.assertTrue(state['kbdEditable'] and state['editable'] and state['hasBattery'])
        json.dumps(state)
        self.start(laptop=False)
        state = self.controls.state
        self.assertEqual(self.CONTRACT - set(state), set())
        self.assertEqual((state['source'], state['summary']), ('AC power', 'Desktop power · Plugged in'))
        self.assertTrue(state['present'] and state['acOnline'] and state['profileEditable'])
        self.assertFalse(state['hasBattery'] or state['editable'] or state['kbdEditable'] or state['brightness'])
        json.dumps(state)

    def test_stay_awake_actions_on_both_kinds_of_computer(self):
        for laptop, source in ((True, 'On battery'), (False, 'AC power')):
            self.start(laptop=laptop)
            sent = self.send('stayAwake', mode='unlocked', duration='1h')
            self.assertEqual((sent['stayAwakeMode'], sent['stayAwakeRemaining']), ('unlocked', 3600))
            self.assertEqual(sent['source'], source + ' · Keep Unlocked')
            self.assertEqual(sent['stayAwakeDetail'], '1 hr left · Will not lock or suspend')
            self.assertTrue(sent['effectiveKeepAwake'] and sent['effectiveKeepUnlocked'])
            sent = self.send('stayAwake', mode='awake', duration='indefinite')
            self.assertEqual(sent['source'], source + ' · Keep Awake')
            self.assertFalse(sent['effectiveKeepUnlocked'])
            for bad in (dict(mode='forever'), dict(mode='awake', duration='9h'), dict(mode=1), {}):
                self.assertEqual(self.send('stayAwake', **bad)['stayAwakeDuration'], 'indefinite')
            self.assertEqual(self.send('stayAwake', mode='off')['source'], source)
            self.allowed.return_value = False
            self.send('stayAwake', mode='awake')
            self.assertEqual(self.settings.power_manager.stay_awake.mode, 'off')

    def test_low_battery_refuses_keep_unlocked_with_a_reason(self):
        self.start(laptop=True)
        self.power['battery']['capacity'] = 9
        self.settings.power_manager.observe(self.power, self.PROFILES, can_edit=True)
        sent = self.send('stayAwake', mode='unlocked', duration='1h')
        self.assertEqual(sent['stayAwakeMode'], 'off')
        self.assertIn('battery is too low', sent['stayAwakeDetail'])
        self.assertNotIn('too low', self.send('stayAwake', mode='awake')['stayAwakeDetail'])

    def test_battery_saver_action(self):
        self.start(laptop=True)
        for bad in (2, 'yes', None):
            self.send('batterySaver', enabled=bad)
        self.assertFalse(self.controls.state['manualSaver'])
        sent = self.send('batterySaver', enabled=1)
        self.assertTrue(sent['manualSaver'] and sent['saverActive'])
        self.assertEqual((sent['source'], sent['displayOffSeconds']), ('On battery · Battery Saver', 120))
        self.assertFalse(self.send('batterySaver', enabled=False)['saverActive'])
        self.start(laptop=False)
        self.assertFalse(self.send('batterySaver', enabled=True)['manualSaver'])

    def test_brightness_keyboard_and_profile_actions(self):
        self.start(laptop=True)
        self.settings.request.reset_mock()
        self.send('brightness', device='panel', value=62)
        for bad in (-1, 101, True, '5'):
            self.send('kbdBrightness', value=bad)
        self.settings.request.assert_called_once_with(b'brightness 62')
        self.send('kbdBrightness', value=0)
        self.settings.request.assert_called_with(b'kbd-brightness 0')
        self.controls.settle('brightness')
        self.assertEqual(self.settings.power_manager.config['battery']['brightness'], 62)
        self.send('profile', profile='performance')
        self.settings.set_power_mode.assert_called_once_with('performance')

        self.start(laptop=False)
        self.settings.request.reset_mock()
        self.send('brightness', device='', value=62)
        self.send('kbdBrightness', value=10)
        self.settings.request.assert_not_called()
        self.send('profile', profile='power-saver')
        self.settings.set_power_mode.assert_called_once_with('power-saver')

    def test_automatic_reason_and_tlp_reach_the_panel(self):
        self.start(laptop=False, profiles=dict(available=False, profiles=[], active=None, tlp_active=True))
        self.settings.power_manager.observe(self.power, {}, can_edit=True, agents=['Claude Code'])
        self.controls.update(self.power)
        state = self.controls.state
        self.assertEqual((state['source'], state['stayAwakeDetail']),
                         ('AC power · Keep Awake', 'Awake while Claude Code runs'))
        self.assertEqual((state['profiles'], state['tlpActive']), ([], True))


class PowerSettingsTests(unittest.TestCase):
    """Settings edits real rules and never touches a live seat."""
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.enterContext(patch.multiple(settings, SEAT=True, PERSONAL=True, IDLE=self.root / 'idle',
                                         RUNTIME=self.root))
        self.power = dict(
            battery=dict(present=True, capacity=70, status='Discharging', ac_online=False, power_watts=9.04,
                         health_percent=96, cycle_count=112, charge_limit_supported=True, charge_limit=100),
            backlight=dict(device='panel', percent=45, max=100), external_display=False,
            kbd_backlight=dict(device='kbd', percent=50, max=2), lid=dict(present=True, state='Open'))
        self.enterContext(patch.object(settings.power, 'read_power_state', return_value=self.power))
        self.enterContext(patch.object(settings.GLib, 'timeout_add', return_value=1))
        s = self.settings = settings.Settings.__new__(settings.Settings)
        s.channel, s.last, s.note, s.note_page = object(), None, '', 0
        s.undo, s.redo = [], []
        s.desktop = Mock(layers=None)
        s.desktop.preferences.choices = {}
        s.appearance = Mock()
        s.request, s.publish = Mock(), Mock()
        s.can_control_power = lambda: True
        s.live, s.upower = live_values.LiveValues(later=Mock(return_value=1), cancel=Mock()), False
        s.power_profiles = dict(available=True, profiles=['balanced', 'performance'], active='balanced')
        s.charge_limit_pending, s._lid_timer = False, 0
        s.hibernation, s.hibernate_pending = dict(supported=True, delay=0), False
        s._auto_set_power_profile = Mock()
        s.battery_saver = settings.power.BatterySaver(pref_path=self.root / 'power.json', send_seat=s.request)
        s.power_manager = settings.power.PowerManager(
            s.battery_saver, pref_path=self.root / 'power.json', runtime_dir=self.root, idle_path=settings.IDLE,
            send_seat=s.request, set_profile=s._auto_set_power_profile)
        s.power_controls = controls.PowerControls(s, s.can_control_power)
        s.power_manager.observe(self.power, s.power_profiles, can_edit=True)
        s.request.reset_mock()

    def edit(self, key, value):
        self.settings.dispatch(self.settings.channel, [key, value])
        return self.settings.power_data(self.power)

    def test_rules_apply_to_one_source_and_can_be_reversed(self):
        data = self.edit('sleepDelay', ['ac', 3])
        self.assertEqual(data['sources']['ac']['sleepDelay'], 3)
        self.assertEqual(data['sources']['battery']['sleepDelay'], 2)
        self.settings.request.assert_not_called()
        data = self.edit('displayOff', ['battery', 1])
        self.assertEqual(self.settings.power_manager.config['battery']['display_off'], 120)
        self.settings.request.assert_called_once_with(b'idle')
        self.assertEqual(self.settings.note_page, 6)
        self.edit('undo', '')
        self.assertEqual(self.settings.power_manager.config['battery']['display_off'], 300)
        self.edit('undo', '')
        self.assertEqual(self.settings.power_manager.config['ac']['sleep_delay'], 0)
        self.edit('redo', '')
        self.assertEqual(self.settings.power_manager.config['ac']['sleep_delay'], 1800)

    def test_invalid_rules_are_refused(self):
        before = json.dumps(self.settings.power_manager.config)
        for key, value in (('sleepDelay', ['usb', 1]), ('sleepDelay', ['ac', 99]), ('sleepDelay', ['ac', -1]),
                           ('lidAction', ['ac', 'lock']), ('displayOff', 3), ('batterySaver', 2),
                           ('criticalAction', 9)):
            self.edit(key, value)
            self.assertTrue(self.settings.note, (key, value))
        self.assertEqual(json.dumps(self.settings.power_manager.config), before)
        self.assertFalse(self.settings.undo)

    def test_lock_screen_delay_updates_the_file_and_the_active_rule(self):
        self.edit('idle', 0)
        self.assertEqual((self.root / 'idle').read_text(), '60\n')
        config = self.settings.power_manager.config
        self.assertEqual((config['battery']['lock_delay'], config['ac']['lock_delay']), (60, 600))
        self.settings.request.assert_called_once_with(b'idle')
        self.edit('lockDelay', ['battery', 5])
        self.assertEqual((self.root / 'idle').read_text(), '0\n')
        self.assertEqual(settings.idle_index(), 5)

    def test_switches_and_saver_levels(self):
        self.assertFalse(self.edit('agentKeepAwake', 0)['agentKeepAwake'])
        self.assertFalse(self.edit('sshKeepAwake', 0)['sshKeepAwake'])
        self.assertEqual(self.edit('criticalAction', 1)['criticalAction'], 1)
        self.assertTrue(self.settings.device_battery_notices_enabled())
        self.assertFalse(self.edit('deviceBatteryNotices', 0)['deviceBatteryNotices'])
        self.assertFalse(self.settings.device_battery_notices_enabled())
        self.assertFalse(settings.power.load_power_config(self.settings.power_manager.pref_path)['device_battery_notices'])
        data = self.edit('autoSaverLevel', 3)
        self.assertEqual((data['autoSaverLevel'], self.settings.power_manager.config['auto_saver_percent']), (3, 30))
        self.assertEqual(self.edit('autoSaverLevel', 0)['autoSaverLevel'], 0)
        self.assertFalse(self.settings.battery_saver.auto_saver)
        self.settings.apply_preference('autoSaver', True)
        self.assertEqual(self.settings.power_data(self.power)['autoSaverLevel'], 3)
        self.assertEqual(self.edit('batterySaver', 1)['batterySaver'], 1)
        self.edit('undo', '')
        self.assertEqual(self.settings.power_data(self.power)['batterySaver'], 0)

    def test_stay_awake_is_a_session_choice(self):
        data = self.edit('stayAwake', 1)
        self.assertEqual((data['stayAwake'], data['inhibitors']), (1, 'Keep Awake · 1 hr left'))
        self.assertEqual(self.edit('stayAwakeDuration', 4)['inhibitors'], 'Keep Awake · Until turned off')
        self.assertFalse(self.settings.undo)
        self.settings.can_control_power = lambda: False
        self.edit('stayAwake', 0)
        self.assertEqual(self.settings.power_manager.stay_awake.mode, 'awake')
        self.assertTrue(self.settings.note)

    def test_page_details_and_indicator(self):
        data = self.settings.power_data(self.power)
        self.assertEqual((data['battery'], data['health']), ('70% · Discharging · 9.0 W', '96% health · 112 cycles'))
        self.assertEqual(data['source'], 'battery')
        self.assertEqual((data['chargeLimitSupported'], data['chargeLimited']), (True, False))
        self.assertEqual(data['sources']['battery']['ruleProfile'], 0)
        json.dumps(data)
        self.settings.sync_power_indicator(self.power['battery'])
        self.assertIsNone(self.settings.battery.pixbuf)
        self.edit('stayAwake', 2)
        self.assertIsNotNone(self.settings.battery.pixbuf)
        self.assertEqual(self.settings.battery.title, 'Power · 70% · Discharging · Keep Unlocked')
        self.settings.sync_power_indicator(dict(present=False))
        self.assertEqual(self.settings.battery.title, 'Power · AC power · Keep Unlocked')

    def test_the_session_menu_releases_stay_awake_before_it_suspends(self):
        self.edit('stayAwake', 1)
        order = []
        self.settings.request.side_effect = order.append
        leaving = Mock(pending='suspend', status=dict(revision='suspend'), power=lambda action, _: order.append(action),
                       later=lambda work, _: work())
        leaving.desktop.settings = self.settings
        session_exit.SessionExit.ask_power(leaving)
        self.assertEqual(order, [b'idle', 'suspend'])
        # Settings itself has nothing that suspends the computer.
        order.clear()
        self.edit('suspend', '')
        self.assertEqual(order, [])

    def test_charge_limit_waits_for_its_own_reply(self):
        ours, seat = socket.socketpair(socket.AF_UNIX, socket.SOCK_SEQPACKET)
        self.addCleanup(ours.close); self.addCleanup(seat.close)
        exits = self.settings.desktop.leaving = Mock(channel=ours, serial=7)
        self.edit('chargeLimit', 1)
        self.assertTrue(self.settings.charge_limit_pending)
        self.assertIn('permission', self.settings.note)
        work, done = exits.later.call_args.args
        seat.send(json.dumps(dict(serial=3, accepted=True)).encode())
        seat.send(json.dumps(dict(serial=8, error='Charge limit authentication canceled.')).encode())
        self.settings.refresh_once = Mock()
        reply = work()
        self.assertEqual(json.loads(seat.recv(1024)), dict(action='charge-limit', limit=80, serial=8))
        done(reply)
        self.assertEqual(self.settings.note, 'Charge limit authentication canceled.')
        self.assertFalse(self.settings.charge_limit_pending)
        self.edit('chargeLimit', 0)
        done = exits.later.call_args.args[1]
        done(dict(accepted=True, limit=100))
        self.assertEqual(self.settings.note, 'Charging continues to 100%.')
        done(None)
        self.assertIn('Could not change', self.settings.note)

    def test_hibernate_after_waits_for_the_seat(self):
        ours, seat = socket.socketpair(socket.AF_UNIX, socket.SOCK_SEQPACKET)
        self.addCleanup(ours.close); self.addCleanup(seat.close)
        exits = self.settings.desktop.leaving = Mock(channel=ours, serial=1)
        self.settings.refresh_once = Mock()
        data = self.settings.power_data(self.power)
        self.assertEqual((data['hibernateSupported'], data['hibernateAfter']), (True, 0))
        self.assertEqual(data['hibernateChoices'], ['Never', '30 minutes', '1 hour', '2 hours', '4 hours'])
        for bad in (-1, 5, True, '1'):
            self.edit('hibernateAfter', bad)
        exits.later.assert_not_called()
        self.assertTrue(self.edit('hibernateAfter', 3)['hibernatePending'])
        self.edit('hibernateAfter', 1)
        exits.later.assert_called_once()
        work, done = exits.later.call_args.args
        seat.send(json.dumps(dict(serial=2, accepted=True, delay=7200)).encode())
        reply = work()
        self.assertEqual(json.loads(seat.recv(1024)), dict(action='hibernate-after', delay=7200, serial=2))
        done(reply)
        self.assertEqual(self.settings.note, 'Hibernates after 2 hours of suspend on battery.')
        data = self.settings.power_data(self.power)
        self.assertEqual((data['hibernateAfter'], data['hibernatePending']), (3, False))
        self.edit('hibernateAfter', 0)
        exits.later.call_args.args[1](None)
        self.assertIn('Could not change', self.settings.note)
        self.assertEqual(self.settings.power_data(self.power)['hibernateAfter'], 3)
        # A delay from another version, and a computer that can no longer hibernate.
        self.settings.hibernation = dict(supported=False, delay=120)
        data = self.settings.power_data(self.power)
        self.assertEqual((data['hibernateSupported'], data['hibernateAfter']), (True, -1))

    def test_a_window_to_cast_waits_for_the_displays(self):
        desktop = self.settings.desktop = Mock()
        layers = desktop.layers
        layers.sizes = {'DP-1': (800, 600)}
        cast = controls.CastingControls(self.settings)
        cast._refresh_sources = Mock()
        cast._windows = [dict(label='Notes')]
        cast.native_output, cast.serial = 'DP-1', 1
        cast._pick_window()
        # Until they answer, nothing on the panel's loop waits and the popover stays.
        layers.controls.start_pick.assert_not_called()
        self.assertTrue(cast.is_open())
        answer = desktop.capture.with_outputs.return_value
        answer.result.side_effect = OSError
        desktop.capture.with_outputs.call_args.args[0](answer)
        kind, windows, outputs, picked = layers.controls.start_pick.call_args.args
        self.assertEqual((kind, windows), ('window', cast._windows))
        self.assertEqual(outputs, [dict(name='DP-1', x=0, y=0, width=800, height=600)])
        self.assertFalse(cast.is_open())
        picked(cast._windows[0])
        self.assertEqual((cast.source_mode, cast.native_output), ('window', 'DP-1'))
        # An answer that comes after the popover has closed starts nothing.
        cast._pick_window()
        cast.hide()
        desktop.capture.with_outputs.call_args.args[0](answer)
        layers.controls.start_pick.assert_called_once()

    def test_missing_seat_channel_is_reported(self):
        self.settings.desktop.leaving = Mock(channel=None)
        self.edit('chargeLimit', 1)
        self.assertFalse(self.settings.charge_limit_pending)
        self.assertTrue(self.settings.note)

    def test_quick_settings_reexport_and_mutual_dismiss(self):
        import quick_settings
        self.assertIs(controls.QuickSettingsControls, quick_settings.QuickSettingsControls)
        qs = Mock(_is_quick_settings=True)
        qs.is_open.return_value = True
        self.settings.quick_settings = qs
        self.settings.desktop = Mock(notifications=None, clock_popover=None, workspaces=None, privacy=None)
        helper = controls._ConnectivityPopoverBase.__new__(controls._ConnectivityPopoverBase)
        helper.settings = self.settings
        helper._close_competing()
        qs.hide.assert_called_once_with()


if __name__ == '__main__':
    unittest.main()
