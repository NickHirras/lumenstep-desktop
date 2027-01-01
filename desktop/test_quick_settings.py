#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit and headless Wayland tests for the unified Quick Settings panel & Edit tiles."""
from __future__ import annotations

import json
import os
from pathlib import Path
import stat
import subprocess
import sys
import tempfile
import time
import unittest
from types import SimpleNamespace
from unittest.mock import MagicMock, patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate(integration=__name__ == '__main__' and sys.argv[1:2] not in ([], ['unit']))

import bluetooth
import peripheral_power
import quick_settings as qs_mod


DEVICE_FIXTURE = json.dumps({'devices': [
    {'name': 'MX Master 3S', 'category': 'mouse', 'capacity': 14},
    {'name': 'Magic Keyboard', 'category': 'keyboard', 'capacity': 64, 'charging': True},
    {'name': 'M720 Triathlon', 'category': 'mouse', 'level': 'good'},
    {'name': 'Lumen Pen', 'category': 'stylus', 'capacity': 78, 'readAgo': 720},
    {'name': 'K380', 'category': 'keyboard', 'unread': True},
    {'name': 'Magic Trackpad', 'category': 'touchpad', 'capacity': 82, 'estimate': 'About 3 weeks left'},
]})


class _FakeLayers:
    def __init__(self, desktop):
        self.desktop = desktop
        self.sizes = {'HEADLESS-1': (1440, 900)}
        self.sent = []
        self.panel = MagicMock()
        self.controls = SimpleNamespace(output=None, _stop_media_tests=MagicMock())

    def send(self, kind, **kwargs):
        self.sent.append((kind, kwargs))


class _FakeNotices:
    def __init__(self):
        self.dnd = False
        self._dnd = False
        self.dnd_until = 0.0
        self.sharing_privacy = False
        self.history = None
        self.calls = []

    def private(self):
        return self.sharing_privacy

    def set_preference(self, key, value):
        self.calls.append(('pref', key, value))
        if key == 'dnd':
            self.dnd = bool(value)
            self._dnd = bool(value)
            self.dnd_until = 0.0

    def quiet_for(self, seconds):
        self.calls.append(('quiet_for', seconds))
        self.dnd = True
        self._dnd = False
        self.dnd_until = time.monotonic() + seconds

    def hide(self):
        self.history = None


class _FakeFocus:
    def __init__(self):
        self.active = False
        self.calls = []

    def status(self):
        return {
            'active': self.active,
            'paused': False,
            'label': 'Focus · 25m' if self.active else 'Focus',
            'remaining_seconds': 1500 if self.active else 0,
        }

    def start(self, duration_minutes=25, quiet=True):
        self.calls.append(('start', duration_minutes, quiet))
        self.active = True

    def extend(self, minutes):
        self.calls.append(('extend', minutes))

    def stop(self):
        self.calls.append(('stop',))
        self.active = False


class _FakeContinuity:
    _is_continuity_service = True

    def __init__(self):
        self.enabled = True
        self.calls = []

    def set_enabled(self, val):
        self.calls.append(('enabled', bool(val)))
        self.enabled = bool(val)

    def snapshot(self):
        return {
            'enabled': self.enabled,
            'pairedDevices': [{'id': 'p1', 'name': 'Pixel 9', 'online': True}],
            'error': '',
        }


class _FakeCastingService:
    _is_casting_service = True

    def __init__(self):
        self.calls = []

    def scan(self, timeout=1.0):
        self.calls.append(('scan', timeout))

    def set_preference(self, key, val):
        self.calls.append(('pref', key, val))

    def start_screen_cast(self, target_id, **kwargs):
        self.calls.append(('cast', target_id, kwargs))

    def stop(self):
        self.calls.append(('stop',))

    def media_control(self, cmd):
        self.calls.append(('media', cmd))


class QuickSettingsUnitTests(unittest.TestCase):
    def _make_rig(self, *, personal=False, config_path=None, has_battery=True, wifi_hw=True):
        notices = _FakeNotices()
        focus = _FakeFocus()
        continuity = _FakeContinuity()
        cast_svc = _FakeCastingService()
        priv = MagicMock()
        priv.is_open.return_value = False
        priv.snapshot.return_value = {
            'visible': False, 'caps': [], 'active_apps': [], 'recent_apps': [],
            'screen_sharing': False, 'mic_muted': False,
        }
        dic = MagicMock()
        dic.snapshot.return_value = {'enabled': True, 'state': 'idle', 'modelLabel': 'Whisper'}
        leaving = SimpleNamespace(
            installed=True, channel=object(), logout_action='logout',
            capabilities={}, request=MagicMock(),
        )
        appearance = SimpleNamespace(
            _dark=False, _tinted=False, state={'tinted': False},
            effective_scheme=lambda: 'dark' if appearance._dark else 'light',
            set_tinted=lambda v: (setattr(appearance, '_tinted', bool(v)), appearance.state.__setitem__('tinted', bool(v))),
        )
        desktop = SimpleNamespace(
            layers=None,
            notifications=notices,
            focus_session=focus,
            continuity=continuity,
            privacy=priv,
            dictation=dic,
            leaving=leaving,
            capture=SimpleNamespace(state='idle', on_trigger=MagicMock()),
            clipboard=SimpleNamespace(enabled=False, show=MagicMock()),
            clock_popover=MagicMock(is_open=MagicMock(return_value=False)),
            workspaces=MagicMock(is_open=MagicMock(return_value=False)),
            media_keys=SimpleNamespace(playing=MagicMock()),
            captions=None,
            toggle_scheme=lambda: setattr(appearance, '_dark', not appearance._dark),
        )
        layers = _FakeLayers(desktop)
        desktop.layers = layers

        net_state = {
            'present': True, 'device': 'wlan0', 'deviceType': 'wifi',
            'connection': 'Studio Wi-Fi', 'connectivityLabel': 'Internet access',
            'ip': '192.168.1.42', 'manager': True,
            'wifiHardware': wifi_hw, 'wireless': wifi_hw, 'wifiAllowed': True,
            'networks': [
                {'ssid': 'Studio Wi-Fi', 'bssid': '00:11', 'bars': 4, 'signal': 92, 'connected': True, 'saved': True},
                {'ssid': 'Office 5G', 'bssid': '00:22', 'bars': 3, 'signal': 74, 'connected': False, 'saved': True},
            ],
            'phoneHotspot': {'available': True, 'deviceId': 'p1', 'name': 'Pixel 9', 'connected': False},
            'vpns': [{'uuid': 'vpn-1', 'name': 'Work WireGuard', 'active': False}],
            'error': '',
        }
        bt_state = {
            'present': True, 'powered': True,
            'connected': [{'path': '/dev/hp', 'name': 'Studio Headphones', 'battery': 85}],
            'paired': [{'path': '/dev/kb', 'name': 'Lumen Keyboard', 'battery': 62}],
            'error': '',
        }
        power_state = {
            'hasBattery': has_battery,
            'capacity': 78 if has_battery else None,
            'charging': False,
            'acOnline': not has_battery,
            'summary': '78% · 4 hr left' if has_battery else 'AC power',
            'saverActive': False,
            'manualSaver': False,
            'effectiveKeepAwake': False,
            'effectiveKeepUnlocked': False,
            'stayAwakeMode': 'off',
            'sessionEditable': True,
            'brightness': 64 if has_battery else 0,
            'editable': has_battery,
            'device': 'amdgpu_bl1' if has_battery else '',
        }
        net_ctrl = MagicMock(native_output=None)
        net_ctrl.popover_state.side_effect = lambda: dict(net_state)
        net_ctrl.set_wifi_powered.side_effect = lambda v: net_state.__setitem__('wireless', bool(v))
        bt_ctrl = MagicMock(native_output=None)
        bt_ctrl.popover_state.side_effect = lambda: dict(bt_state)
        bt_ctrl.set_powered.side_effect = lambda v: bt_state.__setitem__('powered', bool(v))
        cast_ctrl = MagicMock(_is_casting_controls=True, native_output=None,
                              source_mode='screen', include_audio=True,
                              _outputs=['HEADLESS-1', 'DP-1'], selected_output='HEADLESS-1')
        cast_ctrl.popover_state.return_value = {'present': True, 'enabled': True, 'session': {'state': 'idle'}, 'devices': []}
        power_ctrl = MagicMock(output=None, serial=1, state=power_state)

        settings = SimpleNamespace(
            desktop=desktop,
            appearance=appearance,
            data={
                'device': 'wlan0', 'deviceType': 'wifi', 'connection': 'Studio Wi-Fi',
                'sink': {'selected': {'id': 'spk', 'label': 'Speakers', 'volume': 55, 'mute': False, 'available': True},
                         'devices': [{'id': 'spk', 'label': 'Speakers', 'available': True}]},
                'source': {'selected': {'id': 'mic', 'label': 'Mic', 'volume': 80, 'mute': False, 'available': True},
                           'devices': [{'id': 'mic', 'label': 'Mic', 'available': True}]},
                'webcam': {'selected': {'id': 'cam0', 'label': 'Integrated Camera', 'available': True},
                           'devices': [{'id': 'cam0', 'label': 'Integrated Camera', 'available': True}]},
                'captions': {'enabled': False, 'source': 'system'},
            },
            network_controls=net_ctrl,
            bluetooth_controls=bt_ctrl,
            casting_controls=cast_ctrl,
            casting_service=cast_svc,
            continuity_service=continuity,
            power_controls=power_ctrl,
            bluetooth_service=MagicMock(),
            inputs=None,
            channel=None,
            show=MagicMock(),
            lock=MagicMock(),
            refresh=MagicMock(),
            set_media_volume=MagicMock(),
            set_media_mute=MagicMock(),
            set_media_device=MagicMock(),
            toggle_captions=MagicMock(),
            publish=MagicMock(),
            displays=None,
        )
        ctrl = qs_mod.QuickSettingsControls(settings, personal=personal, config_path=config_path)
        settings.quick_settings = ctrl
        return SimpleNamespace(
            ctrl=ctrl, settings=settings, desktop=desktop, layers=layers,
            notices=notices, focus=focus, continuity=continuity, cast_svc=cast_svc,
            priv=priv, dic=dic, leaving=leaving, appearance=appearance,
            net_ctrl=net_ctrl, bt_ctrl=bt_ctrl, cast_ctrl=cast_ctrl, power_ctrl=power_ctrl,
            net_state=net_state, bt_state=bt_state, power_state=power_state,
        )

    def test_defaults_normalization_corrupt_json_and_persistence(self):
        self.assertEqual(qs_mod.normalize_tile_order(['wifi', 'wifi', 'bogus', 'bluetooth']), ['wifi', 'bluetooth'])
        self.assertEqual(qs_mod.normalize_tile_order(['only_one']), list(qs_mod.DEFAULT_TILES))
        self.assertEqual(qs_mod.normalize_tile_order('not-a-list'), list(qs_mod.DEFAULT_TILES))

        with tempfile.TemporaryDirectory() as tmp:
            cfg = Path(tmp) / 'quick-settings.json'
            cfg.write_text('{bad json', encoding='utf-8')
            self.assertEqual(qs_mod.load_quick_tiles(personal=True, config_path=cfg), list(qs_mod.DEFAULT_TILES))

            # Personal saves atomically with 0600 permissions.
            self.assertTrue(qs_mod.save_quick_tiles(['wifi', 'vpn', 'dark_theme'], personal=True, config_path=cfg))
            self.assertEqual(stat.S_IMODE(cfg.stat().st_mode), 0o600)
            self.assertEqual(qs_mod.load_quick_tiles(personal=True, config_path=cfg), ['wifi', 'vpn', 'dark_theme'])

            # Preview (personal=False, no config_path) never writes to disk.
            with patch.dict(os.environ, {'XDG_CONFIG_HOME': tmp}):
                self.assertFalse(qs_mod.save_quick_tiles(['wifi', 'modes'], personal=False))
                self.assertFalse((Path(tmp) / 'lumenstep' / qs_mod.CONFIG_FILENAME).exists())

    def test_edit_tiles_add_remove_floor_reorder_move_and_reset(self):
        with tempfile.TemporaryDirectory() as tmp:
            cfg = Path(tmp) / 'qs.json'
            rig = self._make_rig(personal=True, config_path=cfg)
            ctrl = rig.ctrl
            self.assertEqual(tuple(ctrl.active_tiles), qs_mod.DEFAULT_TILES)
            self.assertTrue(ctrl.add_tile('vpn'))
            self.assertFalse(ctrl.add_tile('vpn'))
            self.assertFalse(ctrl.add_tile('unknown_tile'))
            self.assertIn('vpn', ctrl.active_tiles)

            self.assertTrue(ctrl.reorder_tile('vpn', 'wifi'))
            self.assertEqual(ctrl.active_tiles[0], 'vpn')
            self.assertTrue(ctrl.move_tile('vpn', 2))
            self.assertEqual(ctrl.active_tiles[2], 'vpn')
            self.assertFalse(ctrl.move_tile('vpn', 0))

            # Enforce MIN_ACTIVE_TILES = 2 floor.
            for tid in list(ctrl.active_tiles):
                if len(ctrl.active_tiles) <= qs_mod.MIN_ACTIVE_TILES:
                    self.assertFalse(ctrl.remove_tile(tid))
                else:
                    self.assertTrue(ctrl.remove_tile(tid))
            self.assertEqual(len(ctrl.active_tiles), qs_mod.MIN_ACTIVE_TILES)
            self.assertEqual(len(json.loads(cfg.read_text())['tiles']), qs_mod.MIN_ACTIVE_TILES)

            ctrl.reset_tiles()
            self.assertEqual(tuple(ctrl.active_tiles), qs_mod.DEFAULT_TILES)

    def test_panel_model_variants(self):
        rig = self._make_rig(has_battery=True)
        model = rig.ctrl.panel_model()
        self.assertTrue(model['visible'])
        self.assertEqual(model['networkKind'], 'wifi')
        self.assertEqual(model['networkBars'], 4)
        self.assertTrue(model['bluetoothConnected'])
        self.assertTrue(model['hasBattery'])
        self.assertEqual(model['batteryPercent'], 78)
        self.assertFalse(model['quietActive'])

        # Ethernet + Quiet + Keep Unlocked + Charging
        rig.settings.data['device'] = 'enp3s0'
        rig.settings.data['deviceType'] = 'ethernet'
        rig.notices.dnd = True
        rig.power_state.update(charging=True, saverActive=True, effectiveKeepUnlocked=True)
        m2 = rig.ctrl.panel_model()
        self.assertEqual(m2['networkKind'], 'ethernet')
        self.assertTrue(m2['quietActive'])
        self.assertTrue(m2['charging'])
        self.assertTrue(m2['batterySaver'])
        self.assertIn('Keep Unlocked', m2['accessibleLabel'])

        # Airplane mode
        rig.ctrl._airplane_on = True
        self.assertEqual(rig.ctrl.panel_model()['networkKind'], 'airplane')

        # AC-only desktop hides battery gauge
        desktop_rig = self._make_rig(has_battery=False)
        self.assertFalse(desktop_rig.ctrl.panel_model()['hasBattery'])
        # A connected device reports a battery, so the chip is its.
        chip = desktop_rig.ctrl.popover_state()['batteryChip']
        self.assertEqual((chip['category'], chip['text']), ('bluetooth', '85%'))

    def test_auto_rotate_and_dictation_tiles_do_only_their_own_work(self):
        rig = self._make_rig()
        rig.desktop.autorotate = MagicMock()
        rig.dic.snapshot.return_value = dict(enabled=True)
        rig.ctrl._toggle_tile('auto_rotate')
        rig.desktop.autorotate.toggle.assert_called_once_with()
        rig.dic.toggle.assert_not_called()
        rig.ctrl._toggle_tile('dictation')
        rig.dic.toggle.assert_called_once_with()
        rig.desktop.autorotate.toggle.assert_called_once_with()
        rig.dic.snapshot.return_value = dict(enabled=False)
        rig.ctrl._toggle_tile('auto_rotate')
        rig.settings.show.assert_not_called()
        rig.ctrl._toggle_tile('dictation')
        rig.settings.show.assert_called_once_with('dictation')

    def test_stylus_tile_autosurface_subarea_and_power_device_batteries(self):
        rig = self._make_rig()
        # Without a digitizer, default tiles stay at the 11 standard tiles.
        st0 = rig.ctrl.popover_state()
        self.assertNotIn('stylus', [t['id'] for t in st0['tiles']])

        # Still, Power sub-area already surfaces Bluetooth peripheral batteries!
        rig.ctrl.open_subarea('power')
        pwr_sub = rig.ctrl.popover_state()['subarea']
        self.assertTrue(any(p['name'] == 'Studio Headphones' and p['capacity'] == 85 for p in pwr_sub['peripherals']))

        # On a laptop with a digitizer & stylus battery, Stylus fills the 12th tile slot automatically.
        fixture = json.dumps({
            'digitizerPresent': True,
            'devices': [
                {'id': 'pen0', 'name': 'Lenovo Precision Pen 2', 'category': 'stylus', 'capacity': 78, 'charging': False},
                {'id': 'kb0', 'name': 'Keychron K3', 'category': 'keyboard', 'capacity': 84, 'charging': False},
                {'id': 'ms0', 'name': 'MX Master 3S', 'category': 'mouse', 'capacity': 14, 'charging': False},
            ],
        })
        fake_inputs = MagicMock()
        fake_inputs.snapshot.return_value = {
            'stylus.present': 1, 'stylus.shown': 1,
            'stylus.deviceName': 'Lenovo Precision Pen 2',
            'stylus.pressure': 1, 'stylus.palmRejection': 1,
        }
        rig.settings.inputs = fake_inputs
        rig.desktop.open = MagicMock()
        with patch.dict(os.environ, {'LUMEN_TEST_PERIPHERAL_POWER': fixture}):
            rig.ctrl.open_subarea('main')
            main_state = rig.ctrl.popover_state()
            stylus_tile = next((t for t in main_state['tiles'] if t['id'] == 'stylus'), None)
            self.assertIsNotNone(stylus_tile)
            self.assertEqual(stylus_tile['subtitle'], '78%')
            model = rig.ctrl.panel_model()
            self.assertIn('Lenovo Precision Pen 2: 78%', model['hint'])
            self.assertIn('MX Master 3S: 14% · Low battery', model['hint'])
            self.assertNotIn('Keychron', model['hint'])
            self.assertIn('MX Master 3S, battery 14 percent, low', model['accessibleLabel'])
            self.assertNotIn('Precision Pen', model['accessibleLabel'])

            # Opening Stylus sub-area exposes battery, tip feel, palm rejection, and quick tools.
            rig.ctrl.open_subarea('stylus')
            sub = rig.ctrl.popover_state()['subarea']
            self.assertEqual(sub['name'], 'Lenovo Precision Pen 2')
            self.assertEqual(sub['capacity'], 78)
            self.assertTrue(sub['hasBattery'])

            rig.ctrl.serial = 42
            rig.ctrl.native_output = 'HEADLESS-1'
            rig.ctrl.dispatch_native({'serial': 42, 'action': 'stylusAction', 'sub': 'pressure', 'value': 0})
            fake_inputs.change.assert_called_with('stylus.pressure', 0)
            rig.ctrl.dispatch_native({'serial': 42, 'action': 'stylusAction', 'sub': 'palmRejection', 'enabled': False})
            fake_inputs.change.assert_called_with('stylus.palmRejection', 0)
            rig.ctrl.dispatch_native({'serial': 42, 'action': 'stylusAction', 'sub': 'newNote'})
            rig.desktop.open.assert_called_once_with('Notes')

    def test_device_battery_rows_say_the_models_words_figures_and_tones(self):
        rig = self._make_rig(has_battery=False)
        with patch.dict(os.environ, {'LUMEN_TEST_PERIPHERAL_POWER': DEVICE_FIXTURE}):
            rig.ctrl.open_subarea('power')
            rows = rig.ctrl.popover_state()['subarea']['peripherals']
            said = {r['name']: (r['words'], r['figure'], r['tone']) for r in rows}
            self.assertEqual(said, {
                'MX Master 3S': ('Low battery', '14%', 'low'),
                'Magic Keyboard': ('Charging', '64%', 'filling'),
                'M720 Triathlon': ('', 'Good', 'none'),
                'Lumen Pen': ('Read 12 min ago', '78%', 'held'),
                'K380': ('Battery level not read yet', '', 'none'),
                'Magic Trackpad': ('About 3 weeks left', '82%', 'plenty'),
            })
            # Every device is listed, the one that needs attention first.
            self.assertEqual(len(rows), 6)
            self.assertEqual(rows[0]['name'], 'MX Master 3S')
            self.assertEqual(rows[0]['spoken'], 'MX Master 3S, battery 14 percent, low')
            self.assertEqual(rows[0]['opens'], 'mouse')
            self.assertNotIn('Connected', ''.join(r['words'] + r['spoken'] for r in rows))
        many = [{'name': f'Mouse {i}', 'category': 'mouse', 'capacity': 40 + i} for i in range(9)]
        with patch.dict(os.environ, {'LUMEN_TEST_PERIPHERAL_POWER': json.dumps({'devices': many})}):
            self.assertEqual(len(rig.ctrl.popover_state()['subarea']['peripherals']), 9)

    def test_chip_shows_the_lowest_device_only_without_a_computer_battery(self):
        desk = self._make_rig(has_battery=False)
        with patch.dict(os.environ, {'LUMEN_TEST_PERIPHERAL_POWER': DEVICE_FIXTURE}):
            chip = desk.ctrl.popover_state()['batteryChip']
            self.assertEqual(chip, dict(visible=True, category='mouse', tone='low', text='14%',
                                        label='MX Master 3S, battery 14 percent, low'))
            laptop = self._make_rig(has_battery=True).ctrl.popover_state()['batteryChip']
            self.assertEqual((laptop['text'], laptop['percent'], laptop['label']), ('78%', 78, 'Battery 78%'))
            self.assertNotIn('category', laptop)
        # No device, or only one that has not been read: no chip.
        for devices in ([], [{'name': 'K380', 'category': 'keyboard', 'unread': True}]):
            with patch.dict(os.environ, {'LUMEN_TEST_PERIPHERAL_POWER': json.dumps({'devices': devices})}):
                self.assertFalse(desk.ctrl.popover_state()['batteryChip']['visible'])

    def test_bluetooth_shows_what_power_shows_of_a_battery(self):
        self.assertEqual(bluetooth.classify_device('input-mouse', 'Magic Trackpad'), 'touchpad')
        self.assertEqual(bluetooth.classify_device('', 'Logitech Touchpad T650'), 'touchpad')
        self.assertEqual(bluetooth.classify_device('input-mouse', 'MX Master 3S'), 'mouse')
        self.assertEqual(bluetooth.classify_device('input-keyboard', 'Keyboard with Touchpad'), 'keyboard')
        self.assertEqual(bluetooth.classify_device('input-gaming', 'Wireless Controller'), 'controller')
        with patch.dict(os.environ, {'LUMEN_TEST_PERIPHERAL_POWER': json.dumps({'devices': [
                {'id': 'dev:aa:bb:cc:dd:ee:ff', 'name': 'Renamed', 'capacity': 64, 'charging': True},
                {'name': 'MX Master 3S', 'category': 'mouse', 'capacity': 14}]})}):
            snapshot = peripheral_power.read_peripheral_batteries()
        state = bluetooth.with_batteries({'connected': [
            {'name': 'Magic Keyboard', 'address': 'AA:BB:CC:DD:EE:FF', 'battery': 60},
            {'name': 'MX Master 3S', 'address': '11:22:33:44:55:66', 'battery': None},
            {'name': 'Studio Headphones', 'address': '', 'battery': 85},
        ]}, snapshot)
        by_name = {d['name']: d for d in state['connected']}
        self.assertEqual((by_name['Magic Keyboard']['batteryFigure'], by_name['Magic Keyboard']['batteryCharging']),
                         ('64%', True))
        self.assertEqual((by_name['MX Master 3S']['batteryFigure'], by_name['MX Master 3S']['batteryTone']),
                         ('14%', 'low'))
        self.assertNotIn('batteryFigure', by_name['Studio Headphones'])

    def test_back_and_forward_stay_within_the_open_popover(self):
        rig = self._make_rig()
        ctrl = rig.ctrl

        def send(action, **extra):
            ctrl.dispatch_native(dict(serial=ctrl.serial, action=action, **extra))

        ctrl.toggle_native(rig.layers, 'HEADLESS-1', 1320)
        for page in sorted(qs_mod.VALID_VIEWS - {'main'}):
            send('setView', view=page)
            self.assertEqual(ctrl.view, page)
            send('back')
            self.assertEqual(ctrl.view, 'main')
            self.assertEqual(ctrl.popover_state()['forwardView'], page)
            updates = len(rig.layers.sent)
            send('back')
            self.assertEqual(len(rig.layers.sent), updates)
            send('forward')
            self.assertEqual(ctrl.view, page)
            self.assertFalse(ctrl.popover_state()['forwardView'])
            send('back')

        send('setView', view='keyboard')
        send('back')
        send('setView', view='edit')
        send('back')
        self.assertEqual(ctrl.popover_state()['forwardView'], 'edit')
        send('dismiss')
        send('forward')
        self.assertEqual(ctrl.view, 'main')
        ctrl.toggle_native(rig.layers, 'HEADLESS-1', 1320)
        send('forward')
        self.assertEqual(ctrl.view, 'main')
        self.assertFalse(ctrl.popover_state()['forwardView'])

    def test_tile_toggles_subarea_forwards_stale_serial_and_mutual_dismiss(self):
        rig = self._make_rig()
        ctrl = rig.ctrl
        rig.net_ctrl.native_output = 'HEADLESS-1'
        rig.bt_ctrl.native_output = 'HEADLESS-1'
        rig.power_ctrl.output = 'HEADLESS-1'
        rig.layers.controls.output = 'HEADLESS-1'
        rig.notices.history = object()

        ctrl.toggle_native(rig.layers, 'HEADLESS-1', 1320)
        self.assertTrue(ctrl.is_open())
        rig.net_ctrl.hide.assert_called_once()
        rig.bt_ctrl.hide.assert_called_once()
        self.assertIsNone(rig.power_ctrl.output)
        self.assertIsNone(rig.layers.controls.output)
        self.assertIsNone(rig.notices.history)
        serial = ctrl.serial

        # Stale serial is ignored.
        ctrl.dispatch_native({'serial': serial - 1, 'action': 'toggleTile', 'id': 'dark_theme'})
        self.assertFalse(rig.appearance._dark)

        # Toggle tiles across controllers.
        for tid in ('wifi', 'bluetooth', 'modes', 'continuity', 'mic_access', 'dark_theme',
                    'airplane_mode', 'airplane_mode', 'hotspot', 'vpn', 'battery_saver',
                    'keep_awake', 'captions', 'dictation', 'accent_tint', 'keyboard', 'auto_rotate'):
            ctrl.dispatch_native({'serial': serial, 'action': 'toggleTile', 'id': tid})
        self.assertTrue(rig.appearance._dark)
        self.assertTrue(rig.appearance._tinted)
        rig.net_ctrl.set_wifi_powered.assert_called()
        rig.bt_ctrl.set_powered.assert_called()
        rig.net_ctrl.toggle_phone_hotspot.assert_called_once_with('p1', True)
        rig.net_ctrl.toggle_vpn.assert_called_once_with('vpn-1', True)
        rig.power_ctrl.set_battery_saver.assert_called_once_with(True)
        rig.power_ctrl.set_stay_awake.assert_called_once_with('awake', '1h')
        rig.settings.toggle_captions.assert_called_once()
        rig.dic.toggle.assert_called_once()
        rig.settings.set_media_mute.assert_called_once_with('source', True)

        # Agents already hold sleep off: the tile says so, and still turns on and off.
        def tile():
            found = ctrl._resolve_tile(qs_mod.TILE_BY_ID['keep_awake'])
            return found['active'], found['subtitle']
        power = rig.power_ctrl.state
        self.assertEqual(tile(), (False, 'Off'))
        for changes, shown, wanted in (
                (dict(effectiveKeepAwake=True), (False, 'Automatic'), ('awake', '1h')),
                (dict(stayAwakeMode='awake', stayAwakeRemaining=3600), (True, '1 hr left'), ('off', None)),
                (dict(stayAwakeRemaining=None), (True, 'On'), ('off', None)),
                (dict(stayAwakeMode='unlocked', effectiveKeepUnlocked=True), (True, 'Unlocked'), ('off', None))):
            power.update(changes)
            self.assertEqual(tile(), shown)
            ctrl.dispatch_native({'serial': serial, 'action': 'toggleTile', 'id': 'keep_awake'})
            rig.power_ctrl.set_stay_awake.assert_called_with(*wanted)

        with patch.object(qs_mod, '_set_reduced_motion_default') as set_rm:
            ctrl.dispatch_native({'serial': serial, 'action': 'toggleTile', 'id': 'reduce_motion'})
            set_rm.assert_called_once()

        # Activation tiles.
        ctrl.dispatch_native({'serial': serial, 'action': 'activateTile', 'id': 'screen_capture'})
        rig.desktop.capture.on_trigger.assert_called_once()
        ctrl.toggle_native(rig.layers, 'HEADLESS-1', 1320)
        serial = ctrl.serial
        ctrl.dispatch_native({'serial': serial, 'action': 'activateTile', 'id': 'clipboard'})
        rig.desktop.clipboard.show.assert_called_once()
        ctrl.toggle_native(rig.layers, 'HEADLESS-1', 1320)
        serial = ctrl.serial
        ctrl.dispatch_native({'serial': serial, 'action': 'activateTile', 'id': 'displays'})
        rig.settings.show.assert_called_with('displays')

        # Sub-area forwards.
        ctrl.toggle_native(rig.layers, 'HEADLESS-1', 1320)
        serial = ctrl.serial
        ctrl.dispatch_native({'serial': serial, 'action': 'networkAction', 'sub': 'connectWifi',
                              'ssid': 'Office 5G', 'bssid': '00:22', 'password': 'pw'})
        rig.net_ctrl.connect_wifi.assert_called_once()
        ctrl.dispatch_native({'serial': serial, 'action': 'bluetoothAction', 'sub': 'disconnect', 'path': '/dev/hp'})
        rig.bt_ctrl.disconnect_device.assert_called_once_with('/dev/hp')
        ctrl.dispatch_native({'serial': serial, 'action': 'castAction', 'sub': 'setMode', 'mode': 'window'})
        ctrl.dispatch_native({'serial': serial, 'action': 'castAction', 'sub': 'cast', 'targetId': 'tv1'})
        ctrl.dispatch_native({'serial': serial, 'action': 'powerAction', 'sub': 'profile', 'profile': 'power-saver'})
        rig.power_ctrl.change_profile.assert_called_once_with('power-saver')
        ctrl.dispatch_native({'serial': serial, 'action': 'modesAction', 'sub': 'quietFor', 'seconds': 1800})
        ctrl.dispatch_native({'serial': serial, 'action': 'modesAction', 'sub': 'focusStart', 'minutes': 25})
        ctrl.dispatch_native({'serial': serial, 'action': 'privacyAction', 'sub': 'stopSharing'})
        rig.priv.stop_sharing.assert_called_once()
        ctrl.dispatch_native({'serial': serial, 'action': 'keyboardAction', 'sub': 'toggleDictation'})
        ctrl.dispatch_native({'serial': serial, 'action': 'keyboardAction', 'sub': 'toggleOsk'})
        ctrl.dispatch_native({'serial': serial, 'action': 'sessionAction', 'target': 'lock'})
        rig.settings.lock.assert_called_once()


def _run_shell_integration():
    import gi
    gi.require_version('Gio', '2.0')
    gi.require_version('Gtk', '3.0')
    from gi.repository import Gio, Gtk
    import shell
    from test_connectivity_ui import MockBlueZServer, sample_network_fixture

    runtime = Path(os.environ['XDG_RUNTIME_DIR'])
    shots_dir = Path('/shots')
    os.environ['LUMEN_BLUEZ_BUS'] = 'session'
    os.environ['LUMEN_CONNECTIVITY_TEST'] = '1'
    os.environ['LUMEN_RUN'] = str(runtime)
    fixture_path = runtime / 'lumen-network-test.json'
    fixture_path.write_text(json.dumps(sample_network_fixture()), encoding='utf-8')

    bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
    mock = MockBlueZServer(bus, service_name='org.bluez')

    def pump(seconds: float = 0.0, cond=None):
        deadline = time.monotonic() + seconds
        while True:
            while Gtk.events_pending():
                Gtk.main_iteration_do(False)
            if cond is not None and cond():
                return
            if time.monotonic() >= deadline:
                break
            time.sleep(0.02)
        if cond is not None:
            raise AssertionError(f'Timed out waiting for condition; view={desktop.settings.quick_settings.view}')

    def capture(filename: str):
        subprocess.run(['grim', '-o', 'HEADLESS-1', str(shots_dir / filename)], check=True)

    with patch.object(shell, 'choose_startup_app', return_value=None):
        desktop = shell.Desktop()

    try:
        pump(5.0, lambda: desktop.layers is not None and bool(desktop.layers.sizes))
        pump(4.0, lambda: desktop.settings.bluetooth_service.state['present'])
        desktop.settings.refresh_once()
        pump(1.5, lambda: desktop.settings.data.get('connection') == 'Studio Wi-Fi')

        # Pause background refreshes & wait for in-flight poll before seeding synthetic fixtures.
        pump(2.0, lambda: not desktop.settings.pending)
        orig_refresh = desktop.settings.refresh
        orig_update = desktop.settings.update
        orig_pc_update = desktop.settings.power_controls.update
        orig_pc_refresh = getattr(desktop.settings.power_controls, 'refresh', None)
        desktop.settings.refresh = lambda *a, **k: None
        desktop.settings.update = lambda *a, **k: None
        desktop.settings.power_controls.update = lambda *a, **k: None
        if orig_pc_refresh is not None:
            desktop.settings.power_controls.refresh = lambda *a, **k: None

        # Seed realistic sample audio output/input, webcam, and laptop battery so main + sub-areas look real.
        desktop.settings.data['sink'] = {
            'selected': {'id': 'spk', 'label': 'Built-in Speakers', 'volume': 64, 'mute': False, 'available': True, 'index': 1},
            'devices': [
                {'id': 'spk', 'label': 'Built-in Speakers', 'available': True},
                {'id': 'hp', 'label': 'Studio Headphones', 'available': True},
            ],
        }
        desktop.settings.data['source'] = {
            'selected': {'id': 'mic', 'label': 'Internal Microphone', 'volume': 88, 'mute': False, 'available': True, 'index': 2},
            'devices': [
                {'id': 'mic', 'label': 'Internal Microphone', 'available': True},
            ],
        }
        desktop.settings.data['webcam'] = {
            'selected': {'id': 'cam0', 'label': 'Integrated Camera', 'available': True},
            'devices': [
                {'id': 'cam0', 'label': 'Integrated Camera', 'available': True},
            ],
        }
        desktop.settings.power_controls.state = {
            'hasBattery': True, 'capacity': 78, 'charging': False, 'acOnline': False,
            'summary': '78% · 4 hr 15 min left', 'source': 'On battery',
            'saverActive': False, 'manualSaver': False,
            'effectiveKeepAwake': False, 'effectiveKeepUnlocked': False,
            'sessionEditable': True, 'stayAwakeMode': 'off', 'stayAwakeDuration': '1h',
            'profiles': ['power-saver', 'balanced', 'performance'],
            'profileLabels': ['Saver', 'Balanced', 'Performance'],
            'profile': 'balanced', 'profileEditable': True,
            'brightness': 72, 'editable': True, 'device': 'amdgpu_bl1',
        }
        if desktop.settings.appearance.effective_scheme() == 'dark':
            desktop.toggle_scheme()
            pump(0.4)
        qs = desktop.settings.quick_settings
        qs.sync()
        pump(0.4)

        out_name = next(iter(desktop.layers.sizes))
        panel_w = desktop.layers.sizes[out_name][0]
        # Verify idle top panel carries no separate permanent device icons.
        idle_keys = {i['key'] for i in desktop.layers.controls.indicators()}
        for omitted in ('network', 'bluetooth', 'sound', 'battery', 'cast', 'capture'):
            assert omitted not in idle_keys, f'unexpected idle indicator {omitted} in {idle_keys}'
        print(f'1. Idle panel clean (keys={sorted(idle_keys)}); pill model={qs.panel_model()}')

        # Capture the calm idle top panel + click the unified Quick Settings pill by pointer.
        subprocess.run(['wlrctl', 'pointer', 'move', str(panel_w - 135), '18'], check=False)
        capture('quick-settings-panel-idle-light.png')

        qs.toggle_native(desktop.layers, out_name, panel_w - 135)
        pump(0.8, lambda: qs.is_open())
        pump(0.45)
        capture('quick-settings-main-light.png')

        def alt_arrow(key):
            subprocess.run(['wtype', '-M', 'alt', '-k', key, '-m', 'alt'],
                           check=True, timeout=10)

        # Browse between the root and real pages through the layer-window key path.
        alt_arrow('Left')
        pump(0.25)
        assert qs.is_open() and qs.view == 'main'
        # The right-hand Keyboard tile opens details, while its left half toggles the OSK.
        subprocess.run(['wlrctl', 'pointer', 'move', '-9999', '-9999'], check=True)
        subprocess.run(['wlrctl', 'pointer', 'move', '1340', '450'], check=True)
        subprocess.run(['wlrctl', 'pointer', 'click', 'left'], check=True)
        pump(2.0, lambda: qs.view == 'keyboard')
        alt_arrow('Left')
        pump(2.0, lambda: qs.view == 'main')
        subprocess.run(['wtype', '-k', 'Return'], check=True)
        pump(2.0, lambda: qs.view == 'keyboard')  # Back restored the opener's focus.
        alt_arrow('Left')
        pump(2.0, lambda: qs.view == 'main')
        for page in ('keyboard', 'edit'):
            qs.open_subarea(page)
            pump(0.35)
            alt_arrow('Left')
            pump(2.0, lambda: qs.view == 'main')
            alt_arrow('Right')
            pump(2.0, lambda: qs.view == page)
            pump(0.25)
            capture(f'quick-settings-{page}-forward.png')
            alt_arrow('Left')
            pump(2.0, lambda: qs.view == 'main')
        print('Keyboard and Edit tiles follow Alt+Left and Alt+Right inside Quick Settings.')

        desktop.toggle_scheme()
        pump(0.6)
        capture('quick-settings-main-dark.png')

        # Edit tiles (Dark then Light) + add/remove/reset roundtrip.
        qs.open_subarea('edit')
        pump(0.45)
        capture('quick-settings-edit-dark.png')
        desktop.toggle_scheme()
        pump(0.6)
        capture('quick-settings-edit-light.png')

        assert qs.add_tile('vpn')
        assert qs.remove_tile('vpn')
        qs.reset_tiles()
        assert tuple(qs.active_tiles) == qs_mod.DEFAULT_TILES
        print('2. Main & Edit tiles (Light/Dark + add/remove/reset) verified')

        # Sub-areas: Wi-Fi (Light), Bluetooth (Dark), Sound (Light).
        qs.open_subarea('network')
        pump(0.55)
        capture('quick-settings-subarea-wifi-light.png')

        desktop.toggle_scheme()
        qs.open_subarea('bluetooth')
        pump(0.55)
        capture('quick-settings-subarea-bluetooth-dark.png')

        desktop.toggle_scheme()
        qs.open_subarea('sound')
        pump(0.55)
        capture('quick-settings-subarea-sound-light.png')

        # Power, with Stay awake on: how long it lasts is asked in the same place.
        desktop.settings.power_controls.state.update(stayAwakeMode='awake', stayAwakeDuration='agents')
        for name in ('light', 'dark'):
            qs.open_subarea('power')
            pump(0.55)
            capture(f'quick-settings-subarea-power-{name}.png')
            desktop.toggle_scheme()

        # Stylus tile, Stylus sub-area & Device Batteries in Power sub-area on a pen-capable laptop.
        os.environ['LUMEN_TEST_PERIPHERAL_POWER'] = json.dumps({
            'digitizerPresent': True,
            'devices': [
                {'id': 'pen0', 'name': 'Lenovo Precision Pen 2', 'category': 'stylus', 'capacity': 78, 'charging': False},
                {'id': 'kb0', 'name': 'Keychron K3', 'category': 'keyboard', 'capacity': 84, 'charging': False},
                {'id': 'ms0', 'name': 'MX Master 3S', 'category': 'mouse', 'capacity': 16, 'charging': False},
            ],
        })
        try:
            qs.open_subarea('main')
            pump(0.55)
            assert any(t['id'] == 'stylus' and t['subtitle'] == '78%' for t in qs.popover_state()['tiles'])
            capture('quick-settings-stylus-tile-light.png')

            qs.open_subarea('stylus')
            pump(0.55)
            capture('quick-settings-subarea-stylus-light.png')

            desktop.toggle_scheme()
            pump(0.55)
            capture('quick-settings-subarea-stylus-dark.png')

            qs.open_subarea('power')
            pump(0.55)
            capture('quick-settings-subarea-power-devices-dark.png')
            desktop.toggle_scheme()
            pump(0.55)
            capture('quick-settings-subarea-power-devices-light.png')

            # Every kind of row: low, charging, steps, held, unread and an estimate.
            os.environ['LUMEN_TEST_PERIPHERAL_POWER'] = DEVICE_FIXTURE
            for name in ('light', 'dark'):
                qs.open_subarea('power')
                qs.sync()
                pump(0.55)
                capture(f'quick-settings-device-batteries-{name}.png')
                qs.open_subarea('stylus')
                qs.sync()
                pump(0.55)
                capture(f'quick-settings-stylus-held-{name}.png')
                desktop.toggle_scheme()

            # A computer with no battery of its own: the chip is the lowest device.
            pc = desktop.settings.power_controls
            with patch.dict(pc.state, hasBattery=False, capacity=None, summary='AC power', source='Power Adapter'):
                for name in ('light', 'dark'):
                    qs.open_subarea('main')
                    qs.sync()
                    pump(0.55)
                    capture(f'quick-settings-device-chip-{name}.png')
                    desktop.toggle_scheme()
        finally:
            os.environ.pop('LUMEN_TEST_PERIPHERAL_POWER', None)

        desktop.settings.power_controls.state.update(stayAwakeDuration='1h', stayAwakeRemaining=3600)
        qs.open_subarea('main')
        pump(0.55)
        capture('quick-settings-awake-light.png')
        desktop.settings.power_controls.state.update(stayAwakeMode='off', stayAwakeRemaining=None)
        qs.open_subarea('network')
        pump(0.55)

        # Stepped Escape unwind: sub-area -> main -> closed.
        subprocess.Popen(['wtype', '-s', '60', '-k', 'Escape'])
        pump(2.0, lambda: qs.is_open() and qs.view == 'main')
        subprocess.Popen(['wtype', '-s', '60', '-k', 'Escape'])
        pump(2.0, lambda: not qs.is_open())
        print('3. Sub-areas (Wi-Fi/Bluetooth/Sound/Power) & stepped Escape unwind verified')

        # Wi-Fi password: pointer and keyboard, through redraws and state updates.
        def click(x, y):
            subprocess.run(['wlrctl', 'pointer', 'move', '-9999', '-9999'], check=True)
            subprocess.run(['wlrctl', 'pointer', 'move', str(x), str(y)], check=True)
            pump(0.15)
            subprocess.run(['wlrctl', 'pointer', 'click', 'left'], check=True)
            pump(0.3)

        def type_keys(*args):
            subprocess.run(['wtype', '-s', '60', *args], check=True, timeout=10)
            pump(0.3)

        # The card is 372 wide, 8 from the right edge. Rows are 42 apart from y=158.
        row, field, join = (1200, 303), (1240, 366), (1373, 399)
        joined = []
        net_ctrl = desktop.settings.network_controls
        with patch.object(net_ctrl, 'connect_wifi',
                          side_effect=lambda entry, password=None: joined.append((entry['ssid'], password))):
            qs.toggle_native(desktop.layers, out_name, panel_w - 135)
            pump(2.0, lambda: qs.is_open())
            qs.open_subarea('network')
            pump(0.8)
            click(*row)
            alt_arrow('Left')
            pump(0.25)
            assert qs.view == 'network'  # The password editor owns its keys.
            type_keys('open')          # The field has the keyboard as soon as it appears.
            qs.sync()                  # A refresh arrives while typing.
            pump(0.4)
            type_keys('sesame')
            capture('quick-settings-wifi-password-light.png')
            type_keys('-k', 'Return')
            assert joined == [('Neighbor Net', 'opensesame')], joined

            joined.clear()
            click(*row)
            click(*field)              # Clicking into the field keeps it usable.
            type_keys('click')
            subprocess.run(['wlrctl', 'pointer', 'move', '0', '-120'], check=True)
            pump(0.3)                  # Hovering a row redraws the card.
            click(*field)
            type_keys('-k', 'End', 'ed-in')
            desktop.toggle_scheme()
            pump(0.6)
            capture('quick-settings-wifi-password-dark.png')
            desktop.toggle_scheme()
            pump(0.6)
            click(*join)
            assert joined == [('Neighbor Net', 'clicked-in')], joined

            joined.clear()
            click(*row)
            type_keys('discarded')
            type_keys('-k', 'Escape')  # Escape leaves only the prompt.
            assert qs.is_open() and qs.view == 'network' and not joined
            click(*row)
            type_keys('fresh', '-k', 'Return')
            assert joined == [('Neighbor Net', 'fresh')], joined
            qs.hide()
            pump(2.0, lambda: not qs.is_open())

            # On a short display the prompt opens below the fold and is scrolled into view.
            joined.clear()
            busy = sample_network_fixture()
            busy['networks'] += [dict(busy['networks'][-1], ssid=f'Flat {i}', bssid=f'00:11:22:33:55:0{i}')
                                 for i in range(1, 7)]
            fixture_path.write_text(json.dumps(busy), encoding='utf-8')
            subprocess.run(['wlr-randr', '--output', 'HEADLESS-1', '--custom-mode', '1024x500'], check=True)
            pump(4.0, lambda: next(iter(desktop.layers.sizes.values()))[0] == 1024)
            pump(0.5)
            qs.toggle_native(desktop.layers, out_name, 1024 - 135)
            pump(2.0, lambda: qs.is_open())
            qs.open_subarea('network')
            pump(0.8)
            click(1024 - 240, 303)
            type_keys('compact')
            capture('quick-settings-wifi-password-compact.png')
            type_keys('-k', 'Return')
            assert joined == [('Neighbor Net', 'compact')], joined
            qs.hide()
            pump(2.0, lambda: not qs.is_open())
            fixture_path.write_text(json.dumps(sample_network_fixture()), encoding='utf-8')
            subprocess.run(['wlr-randr', '--output', 'HEADLESS-1', '--custom-mode', '1440x900'], check=True)
            pump(4.0, lambda: next(iter(desktop.layers.sizes.values()))[0] == 1440)
        print('4. Wi-Fi password by pointer and keyboard verified')

        # Dragging a slider: heard while the button is down, evenly, and moved by nobody else.
        from testpointer import virtual_pointer
        pc = desktop.settings.power_controls
        heard, times = [], []
        sock, move, button = virtual_pointer(1440, 900)
        # The card is 372 wide, 8 from the right edge, 14 inside. Brightness is its first row.
        y = 115
        def drag(start, stop, steps=24):
            move(start, y)
            pump(0.1)
            button(True)
            for i in range(1, steps + 1):
                move(start + (stop - start) * i / steps, y)
                if i % 6 == 0:
                    qs.sync()       # A reading from before the drag: 72 percent.
                pump(0.016)
        def hear(_device, value):
            heard.append(value)
            times.append(time.monotonic())
        with patch.object(pc, 'change', side_effect=hear):
            qs.toggle_native(desktop.layers, out_name, panel_w - 135)
            pump(2.0, lambda: qs.is_open())
            pump(0.6)
            drag(1120, 1260)
            while_down = list(heard)
            assert len(while_down) >= 5 and while_down == sorted(while_down), while_down
            gaps = [b - a for a, b in zip(times, times[1:])]
            assert max(gaps) < 0.2, gaps
            capture('quick-settings-drag-held.png')
            button(False)
            pump(0.1)
            qs.sync()               # Still the old reading.
            pump(0.2)
            capture('quick-settings-drag-released.png')
            chosen = heard[-1]
            assert chosen >= 40 and heard == sorted(heard), heard
            pc.state = dict(pc.state, brightness=chosen)
            qs.sync()               # The light has followed.
            pump(0.8)
            capture('quick-settings-drag-settled.png')
            slider = ['convert', '-crop', '290x38+1074+96', '+repage']
            for name in ('held', 'released'):
                seen = [subprocess.run([*slider, str(shots_dir / f'quick-settings-drag-{n}.png'), 'rgb:-'],
                                       check=True, capture_output=True).stdout for n in (name, 'settled')]
                # Only the pressed look may differ, so the bar's end is compared, not every pixel.
                row = 290 * 3 * 3
                ends = [max((x for x in range(240) if abs(p[row + 3 * x + 2] - p[row + 3 * x + 5]) > 40), default=0)
                        for p in seen]
                assert abs(ends[0] - ends[1]) <= 6, (name, ends)
            heard.clear()
            subprocess.run(['wtype', '-s', '60', '-k', 'Right', '-k', 'Right', '-k', 'Right'], check=True, timeout=10)
            pump(0.4)
            assert heard == [chosen + 1, chosen + 2, chosen + 3], (chosen, heard)
            qs.hide()
            pump(2.0, lambda: not qs.is_open())
        sock.close()
        print(f'5. Slider drag verified: {len(while_down)} writes while held, ending at {chosen}')

        # Reduce Motion (0 ms instant settle).
        os.environ['LUMEN_REDUCED_MOTION'] = 'YES'
        try:
            qs.toggle_native(desktop.layers, out_name, panel_w - 135)
            pump(0.4, lambda: qs.is_open())
            assert qs.popover_state()['reducedMotion'] is True
            qs.hide()
            pump(0.3, lambda: not qs.is_open())
        finally:
            os.environ.pop('LUMEN_REDUCED_MOTION', None)
        print('6. Reduce Motion (0 ms settle) verified')
    finally:
        if 'orig_refresh' in locals():
            desktop.settings.refresh = orig_refresh
        if 'orig_update' in locals():
            desktop.settings.update = orig_update
        if 'orig_pc_update' in locals():
            desktop.settings.power_controls.update = orig_pc_update
        if 'orig_pc_refresh' in locals() and orig_pc_refresh is not None:
            desktop.settings.power_controls.refresh = orig_pc_refresh
        desktop.settings.quick_settings.hide()
        desktop.settings.bluetooth_service.shutdown()
        mock.stop()
        fixture_path.unlink(missing_ok=True)
        if desktop.layers:
            desktop.layers.stop()


if __name__ == '__main__':
    mode = sys.argv[1] if len(sys.argv) > 1 else 'unit'
    if mode == 'unit':
        suite = unittest.defaultTestLoader.loadTestsFromTestCase(QuickSettingsUnitTests)
        res = unittest.TextTestRunner(verbosity=2).run(suite)
        raise SystemExit(0 if res.wasSuccessful() else 1)
    if mode == 'shell':
        _run_shell_integration()
    else:
        raise SystemExit(f'Unknown mode: {mode}')
