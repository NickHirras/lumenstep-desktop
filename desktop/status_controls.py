# SPDX-License-Identifier: GPL-2.0-or-later
"""Shared status and actions for the network and power indicators."""
import os
import sys
import json
from pathlib import Path
from gi.repository import GLib
import power
import wifi
import bluetooth
from notification_ui import reduced_motion

POPOVER_WIDTH = 320
NETWORK_FIXTURE_NAME = 'lumen-network-test.json'


def connection_detail(data):
    # Connectivity is NetworkManager's most recent assessment. Never initiate
    # a check or infer internet access from a local address.
    state = {'Full': 'Internet access', 'Portal': 'Sign-in required',
             'Limited': 'Limited connectivity', 'None': 'No internet access'}.get(data.get('internet'))
    return ' · '.join(filter(None, (state, data.get('ip'))))


NETWORK_SETTINGS = 'Network Settings…'


def network_rows(rows, data):
    result = list(rows)
    if result:
        result.append(dict(separator=True))
    detail = connection_detail(data)
    if detail:
        result.append(dict(title=detail, disabled=True, status=True))
    result.append(dict(id='network-settings', title=NETWORK_SETTINGS))
    return result


# What the panel shows until the power manager has observed the hardware.
IDLE_POWER = dict(
    manualSaver=False, autoSaver=True, autoSaverPercent=power.LOW_BATTERY_PERCENT,
    stayAwakeMode='off', stayAwakeDuration='1h', stayAwakeRemaining=None,
    effectiveKeepAwake=False, effectiveKeepUnlocked=False, autoAwakeReasons=[],
    agentKeepAwake=True, sshKeepAwakeAc=True, activeRuleSource='ac',
    displayOffSeconds=0, lockDelaySeconds=0, sleepDelaySeconds=0, lidAction='suspend',
)


class PowerControls:
    """One live power snapshot and request path for the panel and the console."""
    def __init__(self, settings, can_edit):
        self.settings = settings
        self.can_edit = can_edit
        self.state = {}
        self.output = self.sent = None
        self.serial = 0
        self.unsaved = {}
        self.notice = ''

    def _live_context(self):
        profiles = None
        getter = getattr(self.settings, 'power_profiles_snapshot', None)
        if callable(getter):
            candidate = getter()
            if isinstance(candidate, dict) and isinstance(candidate.get('profiles'), (list, tuple)):
                profiles = candidate
        saver = getattr(self.settings, 'battery_saver', None)
        saver_active = getattr(saver, 'saver_active', None) is True
        return profiles, saver_active

    def _manager_state(self):
        snapshot = getattr(getattr(self.settings, 'power_manager', None), 'snapshot', None)
        live = snapshot() if callable(snapshot) else None
        return dict(IDLE_POWER, **live) if isinstance(live, dict) else dict(IDLE_POWER)

    def update(self, state, *, profiles=None, saver_active=None):
        if profiles is None or saver_active is None:
            live_profiles, live_saver = self._live_context()
            if profiles is None:
                profiles = live_profiles
            if saver_active is None:
                saver_active = live_saver
        battery = state['battery']
        light = state.get('backlight') or {}
        keyboard = state.get('kbd_backlight') or {}
        manager = self._manager_state()
        has_battery = bool(battery['present'])
        adapter = battery.get('ac_online')
        discharging = power.is_discharging(battery)
        if not has_battery:
            source, summary = 'AC power', 'Desktop power · Plugged in'
        else:
            source = 'Plugged in' if adapter else 'On battery' if adapter is False else 'Battery'
            # Source is labeled separately here, unlike the one-line tooltip.
            summary = power.format_battery(dict(battery, ac_online=None))
        if manager['effectiveKeepUnlocked']:
            source += ' · Keep Unlocked'
        elif saver_active and discharging:
            source += ' · Battery Saver'
        elif manager['effectiveKeepAwake']:
            source += ' · Keep Awake'
        available = isinstance(profiles, dict) and profiles.get('available')
        avail_profiles = list(profiles.get('profiles', ())) if available else []
        active_profile = profiles.get('active') if avail_profiles and profiles.get('active') in avail_profiles else ''
        editable = bool(self.can_edit())
        self.state = dict(
            manager,
            # Every computer has power controls. False still dismisses the native popover.
            present=True,
            hasBattery=has_battery,
            source=source,
            summary=summary,
            capacity=battery.get('capacity'),
            charging=battery.get('status') in ('Charging', 'Full'),
            acOnline=power.on_external_power(battery),
            powerWatts=battery.get('power_watts') if battery.get('status') in ('Charging', 'Discharging') else None,
            healthPercent=battery.get('health_percent'),
            cycleCount=battery.get('cycle_count'),
            chargeLimitSupported=bool(battery.get('charge_limit_supported')),
            chargeLimit=battery.get('charge_limit'),
            timeToEmpty=battery.get('time_to_empty'),
            timeToFull=battery.get('time_to_full'),
            saverActive=bool(saver_active),
            device=light.get('device', ''),
            brightness=light.get('percent', 0),
            editable=bool(light and editable),
            kbdDevice=keyboard.get('device', ''),
            kbdBrightness=keyboard.get('percent', 0),
            kbdEditable=bool(keyboard and editable),
            profiles=avail_profiles,
            profileLabels=[power.PROFILE_SHORT_LABELS.get(p, p) for p in avail_profiles],
            profile=active_profile,
            profileEditable=bool(len(avail_profiles) >= 2 and editable),
            tlpActive=bool(profiles.get('tlp_active')) if isinstance(profiles, dict) else False,
            sessionEditable=editable,
            stayAwakeDetail=self.notice or power.stay_awake_detail(manager),
        )
        if self.output:
            self.sync()

    def _read(self):
        return power.shown_power_state(self.settings.live, upower=self.settings.upower)

    def refresh(self):
        state = self._read()
        self.update(state)
        self.settings.sync_power_indicator(state['battery'])

    def change(self, device, value):
        if self.state.get('editable') and type(value) is int and 1 <= value <= 100:
            self._change_light('brightness', device, value)

    def change_kbd_brightness(self, value):
        if self.state.get('kbdEditable') and type(value) is int and 0 <= value <= 100:
            self._change_light('kbdBrightness', self.state['kbdDevice'], value)

    def _change_light(self, key, device, value):
        read = power.read_backlight if key == 'brightness' else power.read_kbd_backlight
        light = read()
        # Hotplug between press and release must never retarget a drag.
        if (not light or light['device'] != device or not self.can_edit()
                or device != self.state['device' if key == 'brightness' else 'kbdDevice']):
            self.refresh()
            return
        self.show_light(key, value)
        self.settings.live.write(key, value, lambda percent: self._send_light(key, percent),
                                 device=device, within=power.level_rounding(light))

    def _send_light(self, key, percent):
        if self.settings.request(f'{power.LIGHTS[key][1]} {percent}'.encode('ascii')) is False:
            self.settings.live.failed(key, percent)
            self.unsaved.pop(key, None)
            self.refresh()
            self.settings.level_shown()

    def show_light(self, key, value):
        """Show a level while the person sets it, without reading the hardware."""
        sensor = getattr(self.settings, 'adaptive_brightness', None)
        if sensor is not None:
            sensor.levels.note_manual(key)
        self.unsaved[key] = value
        self.state = dict(self.state, **{key: value})
        if self.output:
            self.sync()
        self.settings.level_shown()

    def settle(self, key):
        """The person let go. Remember the choice, then show what the hardware made of it."""
        value = self.unsaved.pop(key, None)
        if value is not None and self.can_edit():
            if key == 'brightness':
                self.settings.power_manager.note_brightness(value)
            else:
                self.settings.battery_saver.note_manual_kbd_brightness(value)
        self.refresh()

    def change_profile(self, profile):
        if not (self.state.get('profileEditable')
                and isinstance(profile, str) and profile in self.state.get('profiles', ())):
            return
        self.settings.set_power_mode(profile)

    def set_battery_saver(self, enabled):
        if type(enabled) is not bool or not self.state.get('hasBattery') or not self.can_edit():
            return
        profiles, _ = self._live_context()
        try:
            self.settings.power_manager.set_manual_saver(enabled, profiles=profiles)
        except OSError as error:
            print(f'Battery Saver was not saved: {error}', file=sys.stderr)
            self.settings.error('Battery Saver could not be saved. Check that there is room in your home folder.')
        self.settings.power_changed()

    def set_stay_awake(self, mode, duration=None):
        if (mode not in power.STAY_AWAKE_MODES or duration not in (None, *power.STAY_AWAKE_DURATIONS)
                or not self.can_edit()):
            return
        accepted = self.settings.power_manager.set_stay_awake(mode, duration)
        self.notice = '' if accepted else 'The battery is too low. Connect a power source first.'
        self.settings.power_changed()

    def native(self, layers, message):
        if message['kind'] == 'powerControls':
            if (not self.output or self.output not in layers.sizes or self.layers is not layers
                    or message.get('serial') != self.serial):
                return
            action = message.get('action')
            if action == 'brightness':
                self.change(message.get('device'), message.get('value'))
            elif action == 'kbdBrightness':
                self.change_kbd_brightness(message.get('value'))
            elif action == 'profile':
                self.change_profile(message.get('profile'))
            elif action == 'batterySaver':
                # Property lists carry numbers, so accept 0 and 1 as well.
                if message.get('enabled') in (0, 1):
                    self.set_battery_saver(bool(message['enabled']))
            elif action == 'stayAwake':
                self.set_stay_awake(message.get('mode'), message.get('duration'))
            elif action in ('dismiss', 'settings'):
                self.output = None
                if action == 'settings':
                    self.settings.show(6)
            return
        self.layers = layers
        self.output, self.anchor = message['output'], message['x']
        self.serial += 1
        self.sent = None
        self.notice = ''
        self.update(self._read())

    def sync(self):
        if self.output not in self.layers.sizes or self.settings.desktop.layers is not self.layers:
            self.output = None
            return
        if self.sent != self.state:
            self.layers.send('powerControls', output=self.output, x=self.anchor, serial=self.serial, **self.state)
            self.sent = self.state


def _connectivity_label(code):
    return {
        'Full': 'Internet access',
        'Portal': 'Sign-in required',
        'Limited': 'Limited connectivity',
        'None': 'No internet access',
    }.get(code or '', '')


def _network_fixture_path():
    runtime = os.getenv('LUMEN_RUN') or os.getenv('XDG_RUNTIME_DIR')
    if not runtime:
        return None
    return Path(runtime) / NETWORK_FIXTURE_NAME


def load_network_fixture():
    if os.getenv('LUMEN_CONNECTIVITY_TEST') != '1':
        return None
    path = _network_fixture_path()
    if path is None or not path.is_file():
        return None
    try:
        raw = json.loads(path.read_text(encoding='utf-8'))
        return raw if isinstance(raw, dict) else None
    except (OSError, ValueError):
        return None


def _save_network_fixture(data):
    path = _network_fixture_path()
    if path is None or os.getenv('LUMEN_CONNECTIVITY_TEST') != '1':
        return
    try:
        tmp = path.with_suffix('.tmp')
        tmp.write_text(json.dumps(data), encoding='utf-8')
        os.replace(tmp, path)
    except OSError:
        pass


class _ConnectivityPopoverBase:
    """Native overlay card lifecycle for Bluetooth & Network popovers."""
    _name = 'conn'

    def __init__(self, settings):
        self.settings = settings
        self.native_output = None
        self.native_anchor = 0
        self.serial = 0

    def is_open(self):
        return self.native_output is not None

    def _is_reduced(self):
        return reduced_motion()

    def _close_competing(self):
        desktop = getattr(self.settings, 'desktop', None)
        if desktop is not None:
            if getattr(desktop, 'notifications', None) and desktop.notifications.history:
                desktop.notifications.hide()
            if getattr(desktop, 'clock_popover', None) and desktop.clock_popover.is_open():
                desktop.clock_popover.hide()
            if getattr(desktop, 'workspaces', None) and desktop.workspaces.is_open():
                desktop.workspaces.hide()
            if getattr(desktop, 'privacy', None) and desktop.privacy.is_open():
                desktop.privacy.hide()
        pc = getattr(self.settings, 'power_controls', None)
        if pc is not None:
            if pc.output is not None:
                layers = getattr(desktop, 'layers', None)
                pc.output = None
                if layers is not None:
                    layers.send('powerControls', present=False, serial=pc.serial)
        for attr in ('casting_controls', 'bluetooth_controls', 'network_controls'):
            other = getattr(self.settings, attr, None)
            if other is not None and other is not self and other.is_open():
                other.hide()
        qs = getattr(self.settings, 'quick_settings', None)
        if getattr(qs, '_is_quick_settings', False) is True and qs.is_open():
            qs.hide()

    def hide(self):
        if self.native_output is not None:
            layers = getattr(getattr(self.settings, 'desktop', None), 'layers', None)
            self.native_output = None
            if layers is not None:
                layers.send(self._native_kind(), present=False, serial=self.serial)
                layers.panel.redraw()

    def toggle_native(self, layers, output, anchor_x):
        if self.native_output == output:
            self.hide()
            return
        self._close_competing()
        self.serial += 1
        self.native_output = output
        self.native_anchor = int(anchor_x)
        self._on_open()
        self._send_native(present=True)
        layers.panel.redraw()

    def _send_native(self, present=True):
        layers = getattr(getattr(self.settings, 'desktop', None), 'layers', None)
        if layers is None:
            return
        if not present:
            layers.send(self._native_kind(), present=False, serial=self.serial)
            return
        payload = dict(self.popover_state())
        payload['present'] = bool(payload.get('present', True))
        layers.send(
            self._native_kind(),
            serial=self.serial,
            output=self.native_output,
            x=self.native_anchor,
            **payload,
        )

    def sync_appearance(self):
        layers = getattr(getattr(self.settings, 'desktop', None), 'layers', None)
        if layers is not None:
            layers.panel.redraw()
            if self.native_output is not None:
                self._send_native(present=True)

    def _on_open(self):
        pass

class BluetoothControls(_ConnectivityPopoverBase):
    """Native popover controller for BlueZ devices."""
    _name = 'bt'

    def __init__(self, settings):
        super().__init__(settings)
        self._syncing_switch = False

    def _native_kind(self):
        return 'bluetoothControls'

    def _indicator_attr(self):
        return 'bluetooth'

    def _title(self):
        return 'Bluetooth'

    def _service(self):
        return getattr(self.settings, 'bluetooth_service', None)

    def popover_state(self):
        svc = self._service()
        bt = svc.snapshot() if svc is not None else bluetooth.parse_managed_objects({})
        return dict(
            present=bool(bt.get('present')),
            powered=bool(bt.get('powered')),
            adapterName=str(bt.get('name') or 'Bluetooth'),
            discoverable=bool(bt.get('discoverable')),
            discovering=bool(bt.get('discovering')),
            connected=list(bt.get('connected') or ()),
            paired=list(bt.get('paired') or ()),
            error=str(bt.get('error') or ''),
            reducedMotion=self._is_reduced(),
        )

    def _on_open(self):
        svc = self._service()
        if svc is not None:
            svc.refresh()

    def on_state_changed(self, _state=None):
        st = self.popover_state()
        if not st['present'] and self.is_open():
            self.hide()
            return
        if self.native_output is not None:
            self._send_native(present=True)

    def set_powered(self, enabled):
        svc = self._service()
        if svc is not None:
            svc.set_powered(bool(enabled))

    def connect_device(self, path):
        svc = self._service()
        if svc is not None and isinstance(path, str):
            svc.connect_device(path)

    def disconnect_device(self, path):
        svc = self._service()
        if svc is not None and isinstance(path, str):
            svc.disconnect_device(path)

    def open_settings(self):
        self.hide()
        self.settings.show('bluetooth')

    def dispatch_native(self, message):
        if message.get('serial') != self.serial:
            return
        action = message.get('action')
        if action == 'dismiss':
            if self.native_output is not None:
                self.native_output = None
                layers = getattr(getattr(self.settings, 'desktop', None), 'layers', None)
                if layers is not None:
                    layers.panel.redraw()
            return
        if action == 'power':
            self.set_powered(bool(message.get('enabled')))
        elif action == 'connect':
            self.connect_device(message.get('path'))
        elif action == 'disconnect':
            self.disconnect_device(message.get('path'))
        elif action == 'openSettings':
            self.open_settings()


class CastingControls(_ConnectivityPopoverBase):
    """Native popover controller for Google Cast, AirPlay 2 and Miracast."""
    _name = 'cast'
    _is_casting_controls = True

    def __init__(self, settings):
        super().__init__(settings)
        self.source_mode = 'screen'
        self.include_audio = True
        self.selected_output = ''
        self.selected_window = None
        self._outputs = []
        self._windows = []

    def _native_kind(self):
        return 'castingControls'

    def _indicator_attr(self):
        return 'cast_indicator'

    def _title(self):
        return 'Cast'

    def _service(self):
        svc = getattr(self.settings, 'casting_service', None)
        return svc if getattr(svc, '_is_casting_service', False) is True else None

    def _refresh_sources(self):
        desktop = getattr(self.settings, 'desktop', None)
        layers = getattr(desktop, 'layers', None) if desktop is not None else None
        if layers is not None and isinstance(getattr(layers, 'sizes', None), dict):
            self._outputs = list(layers.sizes.keys())
        else:
            self._outputs = []
        if self._outputs and self.selected_output not in self._outputs:
            self.selected_output = self._outputs[0]
        win_path = Path(os.getenv('LUMEN_RUN') or os.environ.get('XDG_RUNTIME_DIR') or '/tmp') / 'lumen-windows.json'
        wins = []
        try:
            import capture
            wins = capture.parse_windows_snapshot(win_path)
        except Exception:
            wins = []
        self._windows = wins
        if self.selected_window is not None:
            titles = {(w.get('app_id'), w.get('title')) for w in wins}
            if (self.selected_window.get('app_id'), self.selected_window.get('title')) not in titles:
                self.selected_window = None

    def popover_state(self):
        svc = self._service()
        snap = svc.snapshot() if svc is not None else {
            'enabled': False, 'scanning': False, 'devices': [], 'session': {'state': 'idle'},
            'defaultSource': self.source_mode, 'includeAudio': self.include_audio, 'error': '',
        }
        return dict(
            present=bool(snap.get('enabled', False) or True),
            enabled=bool(snap.get('enabled', False)),
            scanning=bool(snap.get('scanning', False)),
            sourceMode=str(self.source_mode or snap.get('defaultSource') or 'screen'),
            includeAudio=bool(self.include_audio),
            outputs=list(self._outputs),
            selectedOutput=str(self.selected_output or ''),
            windowLabel=(self.selected_window.get('label') if isinstance(self.selected_window, dict) else ''),
            session=dict(snap.get('session') or {'state': 'idle'}),
            devices=list(snap.get('devices') or ()),
            error=str(snap.get('error') or ''),
            reducedMotion=self._is_reduced(),
        )

    def _on_open(self):
        svc = self._service()
        if svc is not None:
            self.source_mode = svc.default_source
            self.include_audio = svc.include_audio
            svc.scan(timeout=1.0)
        self._refresh_sources()

    def on_state_changed(self):
        if self.native_output is not None:
            self._send_native(present=True)

    def open_settings(self):
        self.hide()
        self.settings.show('casting')

    def _pick_window(self):
        desktop = getattr(self.settings, 'desktop', None)
        layers = getattr(desktop, 'layers', None) if desktop is not None else None
        if layers is None or not hasattr(layers, 'controls'):
            return
        self._refresh_sources()
        try:
            import capture
            outputs = capture.discover_outputs()
        except Exception:
            outputs = []
        if not outputs:
            outputs = [dict(name=name, x=0, y=0, width=sz[0], height=sz[1])
                       for name, sz in (getattr(layers, 'sizes', {}) or {}).items()]
        if not self._windows or not outputs:
            return
        prev_output = self.native_output
        prev_anchor = self.native_anchor
        self.hide()

        def picked(win):
            if isinstance(win, dict):
                self.selected_window = win
                self.source_mode = 'window'
            if prev_output and prev_output in (getattr(layers, 'sizes', {}) or {}):
                self.serial += 1
                self.native_output = prev_output
                self.native_anchor = prev_anchor
                self._send_native(present=True)

        layers.controls.start_pick('window', self._windows, outputs, picked)

    def dispatch_native(self, message):
        if message.get('serial') != self.serial:
            return
        action = message.get('action')
        if action == 'dismiss':
            if self.native_output is not None:
                self.native_output = None
                layers = getattr(getattr(self.settings, 'desktop', None), 'layers', None)
                if layers is not None:
                    layers.panel.redraw()
            return
        svc = self._service()
        if action == 'openSettings':
            self.open_settings()
        elif action == 'setMode':
            mode = message.get('mode')
            if mode in ('screen', 'window', 'audio'):
                self.source_mode = mode
                if svc is not None:
                    svc.set_preference('defaultSource', mode)
                if mode == 'window' and self.selected_window is None:
                    self._pick_window()
                    return
                self._send_native(present=True)
        elif action == 'toggleAudio':
            self.include_audio = bool(message.get('enabled'))
            if svc is not None:
                svc.set_preference('includeAudio', self.include_audio)
            self._send_native(present=True)
        elif action == 'pickWindow':
            self._pick_window()
        elif action == 'cycleOutput':
            self._refresh_sources()
            if len(self._outputs) > 1:
                idx = self._outputs.index(self.selected_output) if self.selected_output in self._outputs else 0
                self.selected_output = self._outputs[(idx + 1) % len(self._outputs)]
                self._send_native(present=True)
        elif action == 'cast' and svc is not None:
            target_id = str(message.get('targetId') or '')
            region = None
            wtitle = ''
            if self.source_mode == 'window' and isinstance(self.selected_window, dict):
                w = self.selected_window
                region = (int(w['x']), int(w['y']), int(w['width']), int(w['height']))
                wtitle = str(w.get('title') or w.get('label') or 'Window')
            svc.start_screen_cast(
                target_id,
                source_mode=self.source_mode,
                output_name=self.selected_output or str(self.native_output or ''),
                region=region,
                window_title=wtitle,
                include_audio=self.include_audio,
            )
            self._send_native(present=True)
        elif action == 'stop' and svc is not None:
            svc.stop()
            self._send_native(present=True)
        elif action == 'mediaPlayPause' and svc is not None:
            svc.media_control('toggle')
            self._send_native(present=True)
        elif action == 'scan' and svc is not None:
            svc.scan(timeout=1.2)
            self._send_native(present=True)


from quick_settings import QuickSettingsControls  # noqa: E402,F401

class NetworkControls(_ConnectivityPopoverBase):
    """Native popover controller replacing nm-applet menu."""
    _name = 'net'

    def __init__(self, settings):
        super().__init__(settings)
        self._syncing_wifi = False
        self._syncing_vpns = False
        self._networks = []
        self._vpns = []
        self._busy = False
        self._connecting_ssid = ''
        self._error = ''
        self._prompt_entry = None
        self._password_widget = None
        self._refresh_gen = 0

    def _native_kind(self):
        return 'networkControls'

    def _indicator_attr(self):
        return 'network'

    def _title(self):
        return 'Network'

    def _clear_prompt(self):
        self._prompt_entry = None

    def hide(self):
        self._clear_prompt()
        super().hide()

    def _sync_fixture_if_present(self):
        fix = load_network_fixture()
        if fix is None:
            return False
        self.settings.data.update(
            manager=bool(fix.get('manager', True)),
            device=fix.get('device', ''),
            deviceType=fix.get('deviceType', 'wifi'),
            connection=fix.get('connection', ''),
            ip=fix.get('ip', ''),
            gateway=fix.get('gateway', ''),
            internet=fix.get('internet', 'Full'),
            wifiHardware=bool(fix.get('wifiHardware', True)),
            wireless=bool(fix.get('wireless', True)),
            wifiAllowed=bool(fix.get('wifiAllowed', True)),
            vpns=[dict(v) for v in fix.get('vpns') or ()],
        )
        self._networks = [dict(n) for n in fix.get('networks') or ()]
        self._vpns = [dict(v) for v in fix.get('vpns') or ()]
        return True

    def _continuity_service(self):
        svc = getattr(self.settings, 'continuity_service', None)
        if getattr(svc, '_is_continuity_service', False) is True:
            return svc
        desktop = getattr(self.settings, 'desktop', None)
        svc = getattr(desktop, 'continuity', None) if desktop is not None else None
        return svc if getattr(svc, '_is_continuity_service', False) is True else None

    def _phone_hotspot_state(self):
        svc = self._continuity_service()
        if svc is not None:
            hs = svc.phone_hotspot()
            if isinstance(hs, dict) and hs.get('available'):
                return dict(hs)
        fix = load_network_fixture()
        if isinstance(fix, dict) and isinstance(fix.get('phoneHotspot'), dict):
            hs = fix['phoneHotspot']
            if hs.get('available'):
                return dict(hs)
        return None

    def popover_state(self):
        data = getattr(self.settings, 'data', {}) or {}
        if load_network_fixture() is not None and not self._networks and not self._vpns:
            self._sync_fixture_if_present()
        vpns = list(self._vpns or data.get('vpns') or ())
        wireless_hw = bool(data.get('wifiHardware')) or data.get('wireless') is not None
        wireless_on = bool(data.get('wireless'))
        networks = list(self._networks) if wireless_on else []
        conn_name = data.get('connection') or (
            'Ethernet' if data.get('deviceType') == 'ethernet' and data.get('device') else
            (data.get('device') or 'Not connected')
        )
        return dict(
            present=True,
            device=str(data.get('device') or ''),
            deviceType=str(data.get('deviceType') or ''),
            connection=str(conn_name),
            connectivityLabel=_connectivity_label(data.get('internet')),
            ip=str(data.get('ip') or ''),
            manager=bool(data.get('manager')),
            wifiHardware=wireless_hw,
            wireless=wireless_on,
            wifiAllowed=bool(data.get('wifiAllowed', True)),
            busy=bool(self._busy),
            connectingSsid=str(self._connecting_ssid or ''),
            networks=networks[:6],
            phoneHotspot=self._phone_hotspot_state(),
            vpns=vpns,
            error=str(self._error or ''),
            reducedMotion=self._is_reduced(),
        )

    def _on_open(self):
        self._error = ''
        self._clear_prompt()
        self.refresh_popover()

    def on_status_updated(self):
        if os.getenv('LUMEN_CONNECTIVITY_TEST') == '1' and load_network_fixture() is not None:
            self._sync_fixture_if_present()
        elif not self._vpns and isinstance(self.settings.data.get('vpns'), list):
            self._vpns = list(self.settings.data['vpns'])
        if self.native_output is not None:
            self._send_native(present=True)

    def refresh_popover(self):
        if self._sync_fixture_if_present():
            self._busy = False
            self._push_update()
            return
        data = self.settings.data or {}
        if not data.get('manager'):
            self._networks = []
            self._vpns = []
            self._busy = False
            self._push_update()
            return
        pool = getattr(self.settings, 'pool', None)
        if pool is None:
            return
        self._refresh_gen += 1
        gen = self._refresh_gen
        want_wifi = bool(wifi.can_scan(data))
        self._busy = True
        self._push_update()

        def probe():
            nets = []
            if want_wifi:
                try:
                    nets = wifi.quick_wifi_networks(rescan=False)
                except Exception:
                    nets = []
            vpns = wifi.vpn_profiles()
            return nets, vpns

        def finish(task):
            if gen != self._refresh_gen:
                return False
            self._busy = False
            try:
                nets, vpns = task.result()
                self._networks = nets
                self._vpns = vpns
            except Exception as err:
                self._error = wifi.redact_error(err)
            self._push_update()
            return False

        pool.submit(probe).add_done_callback(lambda task: GLib.idle_add(finish, task))

    def _push_update(self):
        if self.native_output is not None:
            self._send_native(present=True)

    def set_wifi_powered(self, enabled):
        want = bool(enabled)
        self._error = ''
        self._clear_prompt()
        fix = load_network_fixture()
        if fix is not None:
            fix['wireless'] = want
            if not want:
                fix['connection'] = ''
                fix['ip'] = ''
                fix['internet'] = 'None'
                for n in fix.get('networks') or ():
                    n['connected'] = False
            _save_network_fixture(fix)
            self._sync_fixture_if_present()
            self._push_update()
            self.settings.refresh_once()
            return
        data = self.settings.data or {}
        if not (data.get('manager') and data.get('wifiHardware') and data.get('wifiAllowed')):
            self._error = 'Wi-Fi switching is unavailable.'
            self._push_update()
            return
        self._busy = True
        self.settings.expect_wireless(want)
        self._push_update()

        def run():
            wifi.nm('radio', 'wifi', 'on' if want else 'off')

        def finish(task):
            self._busy = False
            if task.exception():
                self.settings.live.failed('wireless', want)
                self._error = wifi.redact_error(task.exception())
            self.settings.refresh_once()
            self.refresh_popover()
            return False

        self.settings.pool.submit(run).add_done_callback(lambda task: GLib.idle_add(finish, task))

    def connect_wifi(self, entry, password=None):
        if not isinstance(entry, dict):
            return
        if self._busy and self._connecting_ssid:
            return
        ssid = str(entry.get('ssid') or '')
        mode = entry.get('joinMode') or wifi.join_mode(entry.get('security', ''), bool(entry.get('connected')))
        if mode == 'editor':
            self.open_settings()
            return
        self._error = ''
        if mode == 'password' and not entry.get('saved'):
            if not isinstance(password, str) or not password or any(c in password for c in '\r\n\0'):
                self._error = 'Enter a valid Wi-Fi password.'
                self._push_update()
                if self._password_widget is not None:
                    self._password_widget.grab_focus()
                return
        fix = load_network_fixture()
        if fix is not None:
            for n in fix.get('networks') or ():
                is_target = n.get('ssid') == ssid
                n['connected'] = is_target
                if is_target:
                    n['saved'] = True
                    n['joinMode'] = 'connected'
                elif n.get('joinMode') == 'connected':
                    n['joinMode'] = 'open' if n.get('security') == 'Open' else 'password'
            fix['connection'] = ssid
            fix['deviceType'] = 'wifi'
            fix['wireless'] = True
            fix['internet'] = 'Full'
            fix['ip'] = fix.get('ip') or '192.168.1.42'
            _save_network_fixture(fix)
            self._clear_prompt()
            self._sync_fixture_if_present()
            self._push_update()
            self.settings.refresh_once()
            return

        retry_prompt = dict(entry) if (mode == 'password' and not entry.get('saved')) else None
        self._clear_prompt()
        self._busy = True
        self._connecting_ssid = ssid
        self._push_update()

        def run():
            wifi.connect_quick(entry, password=password)

        def finish(task):
            self._busy = False
            self._connecting_ssid = ''
            if task.exception():
                self._error = wifi.redact_error(task.exception(), secret=password)
                if retry_prompt is not None and self._prompt_entry is None and self.is_open():
                    self._prompt_entry = retry_prompt
            else:
                self._clear_prompt()
            self.settings.refresh_once()
            self.refresh_popover()
            if self._error and self._password_widget is not None:
                self._password_widget.grab_focus()
            return False

        self.settings.pool.submit(run).add_done_callback(lambda task: GLib.idle_add(finish, task))

    def toggle_phone_hotspot(self, device_id, connect):
        want = bool(connect)
        self._error = ''
        svc = self._continuity_service()
        if svc is not None and svc.phone_hotspot() is not None:
            if not svc.toggle_phone_hotspot(device_id, want):
                self._error = 'Could not update Phone Hotspot.'
            self._push_update()
            return
        fix = load_network_fixture()
        if isinstance(fix, dict) and isinstance(fix.get('phoneHotspot'), dict):
            fix['phoneHotspot']['connected'] = want
            _save_network_fixture(fix)
            self._push_update()

    def toggle_vpn(self, uuid, active):
        want = bool(active)
        self._error = ''
        fix = load_network_fixture()
        if fix is not None:
            for v in fix.get('vpns') or ():
                if v.get('uuid') == uuid:
                    v['active'] = want
            _save_network_fixture(fix)
            self._sync_fixture_if_present()
            self._push_update()
            self.settings.refresh_once()
            return

        self._busy = True
        self._push_update()

        def run():
            wifi.toggle_vpn(uuid, want)

        def finish(task):
            self._busy = False
            if task.exception():
                self._error = wifi.redact_error(task.exception())
            self.settings.refresh_once()
            self.refresh_popover()
            return False

        self.settings.pool.submit(run).add_done_callback(lambda task: GLib.idle_add(finish, task))

    def open_settings(self):
        self.hide()
        self.settings.show(0)

    def dispatch_native(self, message):
        if message.get('serial') != self.serial:
            return
        action = message.get('action')
        if action == 'dismiss':
            if self.native_output is not None:
                self.native_output = None
                layers = getattr(getattr(self.settings, 'desktop', None), 'layers', None)
                if layers is not None:
                    layers.panel.redraw()
            return
        if action == 'wifiPower':
            self.set_wifi_powered(bool(message.get('enabled')))
        elif action == 'connectWifi':
            ssid = message.get('ssid') or ''
            bssid = message.get('bssid') or ''
            entry = next(
                (n for n in self._networks if (bssid and n.get('bssid') == bssid) or n.get('ssid') == ssid),
                None,
            )
            if entry is not None:
                pw = message.get('password')
                self.connect_wifi(entry, password=pw if isinstance(pw, str) and pw else None)
        elif action == 'toggleHotspot':
            self.toggle_phone_hotspot(message.get('deviceId'), bool(message.get('connect')))
        elif action == 'toggleVpn':
            self.toggle_vpn(message.get('uuid'), bool(message.get('active')))
        elif action == 'openSettings':
            self.open_settings()


class CastingControls(_ConnectivityPopoverBase):
    """Native popover controller for Google Cast, AirPlay 2 and Miracast."""
    _name = 'cast'
    _is_casting_controls = True

    def __init__(self, settings):
        super().__init__(settings)
        self.source_mode = 'screen'
        self.include_audio = True
        self.selected_output = ''
        self.selected_window = None
        self._outputs = []
        self._windows = []

    def _native_kind(self):
        return 'castingControls'

    def _indicator_attr(self):
        return 'cast_indicator'

    def _title(self):
        return 'Cast'

    def _service(self):
        svc = getattr(self.settings, 'casting_service', None)
        return svc if getattr(svc, '_is_casting_service', False) is True else None

    def _refresh_sources(self):
        desktop = getattr(self.settings, 'desktop', None)
        layers = getattr(desktop, 'layers', None) if desktop is not None else None
        if layers is not None and isinstance(getattr(layers, 'sizes', None), dict):
            self._outputs = list(layers.sizes.keys())
        else:
            self._outputs = []
        if self._outputs and self.selected_output not in self._outputs:
            self.selected_output = self._outputs[0]
        win_path = Path(os.getenv('LUMEN_RUN') or os.environ.get('XDG_RUNTIME_DIR') or '/tmp') / 'lumen-windows.json'
        wins = []
        try:
            import capture
            wins = capture.parse_windows_snapshot(win_path)
        except Exception:
            wins = []
        self._windows = wins
        if self.selected_window is not None:
            titles = {(w.get('app_id'), w.get('title')) for w in wins}
            if (self.selected_window.get('app_id'), self.selected_window.get('title')) not in titles:
                self.selected_window = None

    def popover_state(self):
        svc = self._service()
        snap = svc.snapshot() if svc is not None else {
            'enabled': False, 'scanning': False, 'devices': [], 'session': {'state': 'idle'},
            'defaultSource': self.source_mode, 'includeAudio': self.include_audio, 'error': '',
        }
        return dict(
            present=bool(snap.get('enabled', False) or True),
            enabled=bool(snap.get('enabled', False)),
            scanning=bool(snap.get('scanning', False)),
            sourceMode=str(self.source_mode or snap.get('defaultSource') or 'screen'),
            includeAudio=bool(self.include_audio),
            outputs=list(self._outputs),
            selectedOutput=str(self.selected_output or ''),
            windowLabel=(self.selected_window.get('label') if isinstance(self.selected_window, dict) else ''),
            session=dict(snap.get('session') or {'state': 'idle'}),
            devices=list(snap.get('devices') or ()),
            error=str(snap.get('error') or ''),
            reducedMotion=self._is_reduced(),
        )

    def _on_open(self):
        svc = self._service()
        if svc is not None:
            self.source_mode = svc.default_source
            self.include_audio = svc.include_audio
            svc.scan(timeout=1.0)
        self._refresh_sources()

    def on_state_changed(self):
        if self.native_output is not None:
            self._send_native(present=True)

    def open_settings(self):
        self.hide()
        self.settings.show('casting')

    def _pick_window(self):
        desktop = getattr(self.settings, 'desktop', None)
        layers = getattr(desktop, 'layers', None) if desktop is not None else None
        if layers is None or not hasattr(layers, 'controls'):
            return
        self._refresh_sources()
        try:
            import capture
            outputs = capture.discover_outputs()
        except Exception:
            outputs = []
        if not outputs:
            outputs = [dict(name=name, x=0, y=0, width=sz[0], height=sz[1])
                       for name, sz in (getattr(layers, 'sizes', {}) or {}).items()]
        if not self._windows or not outputs:
            return
        prev_output = self.native_output
        prev_anchor = self.native_anchor
        self.hide()

        def picked(win):
            if isinstance(win, dict):
                self.selected_window = win
                self.source_mode = 'window'
            if prev_output and prev_output in (getattr(layers, 'sizes', {}) or {}):
                self.serial += 1
                self.native_output = prev_output
                self.native_anchor = prev_anchor
                self._send_native(present=True)

        layers.controls.start_pick('window', self._windows, outputs, picked)

    def dispatch_native(self, message):
        if message.get('serial') != self.serial:
            return
        action = message.get('action')
        if action == 'dismiss':
            if self.native_output is not None:
                self.native_output = None
                layers = getattr(getattr(self.settings, 'desktop', None), 'layers', None)
                if layers is not None:
                    layers.panel.redraw()
            return
        svc = self._service()
        if action == 'openSettings':
            self.open_settings()
        elif action == 'setMode':
            mode = message.get('mode')
            if mode in ('screen', 'window', 'audio'):
                self.source_mode = mode
                if svc is not None:
                    svc.set_preference('defaultSource', mode)
                if mode == 'window' and self.selected_window is None:
                    self._pick_window()
                    return
                self._send_native(present=True)
        elif action == 'toggleAudio':
            self.include_audio = bool(message.get('enabled'))
            if svc is not None:
                svc.set_preference('includeAudio', self.include_audio)
            self._send_native(present=True)
        elif action == 'pickWindow':
            self._pick_window()
        elif action == 'cycleOutput':
            self._refresh_sources()
            if len(self._outputs) > 1:
                idx = self._outputs.index(self.selected_output) if self.selected_output in self._outputs else 0
                self.selected_output = self._outputs[(idx + 1) % len(self._outputs)]
                self._send_native(present=True)
        elif action == 'cast' and svc is not None:
            target_id = str(message.get('targetId') or '')
            region = None
            wtitle = ''
            if self.source_mode == 'window' and isinstance(self.selected_window, dict):
                w = self.selected_window
                region = (int(w['x']), int(w['y']), int(w['width']), int(w['height']))
                wtitle = str(w.get('title') or w.get('label') or 'Window')
            svc.start_screen_cast(
                target_id,
                source_mode=self.source_mode,
                output_name=self.selected_output or str(self.native_output or ''),
                region=region,
                window_title=wtitle,
                include_audio=self.include_audio,
            )
            self._send_native(present=True)
        elif action == 'stop' and svc is not None:
            svc.stop()
            self._send_native(present=True)
        elif action == 'mediaPlayPause' and svc is not None:
            svc.media_control('toggle')
            self._send_native(present=True)
        elif action == 'scan' and svc is not None:
            svc.scan(timeout=1.2)
            self._send_native(present=True)


from quick_settings import QuickSettingsControls  # noqa: E402,F401
