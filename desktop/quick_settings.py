# SPDX-License-Identifier: GPL-2.0-or-later
"""Unified Quick Settings panel model, customizable tile catalog and popover controller."""
from __future__ import annotations

from dataclasses import dataclass
import json
import os
from pathlib import Path
import tempfile
import time

try:
    from gi.repository import GLib
except (ImportError, ValueError):  # pragma: no cover - pure stdlib unit env
    GLib = None

import clock_format
import motion as motion_pref
import media
import peripheral_power
import power as power_mod
from notification_ui import reduced_motion as _ui_reduced_motion

CONFIG_FILENAME = 'quick-settings.json'
MIN_ACTIVE_TILES = 2

DEFAULT_TILES: tuple[str, ...] = (
    'wifi',
    'bluetooth',
    'cast',
    'screen_capture',
    'modes',
    'continuity',
    'mic_access',
    'camera_access',
    'dark_theme',
    'keyboard',
    'keep_awake',
)

SUB_AREAS: frozenset[str] = frozenset({
    'network',
    'bluetooth',
    'sound',
    'cast',
    'power',
    'modes',
    'continuity',
    'privacy',
    'keyboard',
    'stylus',
    'session',
})

VALID_VIEWS: frozenset[str] = frozenset({'main', 'edit', *SUB_AREAS})


@dataclass(frozen=True)
class TileSpec:
    id: str
    title: str
    category: str
    icon: str
    can_toggle: bool = False
    sub_area: str = ''
    short_title: str = ''

    @property
    def has_sub_area(self) -> bool:
        return bool(self.sub_area)

    @property
    def split(self) -> bool:
        return bool(self.can_toggle and self.sub_area)


CATEGORIES: tuple[tuple[str, str, str], ...] = (
    ('connectivity', 'Connectivity', 'wifi'),
    ('utilities', 'Utilities', 'sliders'),
    ('display', 'Display', 'brightness'),
    ('privacy', 'Privacy & Audio', 'shield'),
)

TILE_CATALOG: tuple[TileSpec, ...] = (
    # Connectivity
    TileSpec('wifi', 'Wi-Fi', 'connectivity', 'wifi', can_toggle=True, sub_area='network'),
    TileSpec('bluetooth', 'Bluetooth', 'connectivity', 'bluetooth', can_toggle=True, sub_area='bluetooth'),
    TileSpec('cast', 'Cast', 'connectivity', 'cast', can_toggle=False, sub_area='cast'),
    TileSpec('continuity', 'Phone', 'connectivity', 'share', can_toggle=True, sub_area='continuity'),
    TileSpec('airplane_mode', 'Airplane mode', 'connectivity', 'airplane', can_toggle=True),
    TileSpec('hotspot', 'Phone Hotspot', 'connectivity', 'hotspot', can_toggle=True, sub_area='network', short_title='Hotspot'),
    TileSpec('vpn', 'VPN', 'connectivity', 'vpn', can_toggle=True, sub_area='network'),
    # Utilities
    TileSpec('screen_capture', 'Screen capture', 'utilities', 'capture', can_toggle=False),
    TileSpec('modes', 'Modes', 'utilities', 'modes', can_toggle=True, sub_area='modes'),
    TileSpec('keyboard', 'Keyboard', 'utilities', 'keyboard', can_toggle=True, sub_area='keyboard'),
    TileSpec('stylus', 'Stylus', 'utilities', 'stylus', can_toggle=False, sub_area='stylus'),
    TileSpec('battery_saver', 'Battery Saver', 'utilities', 'battery_saver', can_toggle=True, sub_area='power'),
    TileSpec('keep_awake', 'Stay awake', 'utilities', 'awake', can_toggle=True, sub_area='power'),
    TileSpec('captions', 'Live Captions', 'utilities', 'captions', can_toggle=True),
    TileSpec('dictation', 'Voice Dictation', 'utilities', 'mic', can_toggle=True, sub_area='keyboard', short_title='Dictation'),
    TileSpec('clipboard', 'Clipboard', 'utilities', 'clipboard', can_toggle=False),
    # Display
    TileSpec('dark_theme', 'Dark theme', 'display', 'theme', can_toggle=True),
    TileSpec('reduce_motion', 'Reduce motion', 'display', 'motion', can_toggle=True),
    TileSpec('accent_tint', 'Window tint', 'display', 'tint', can_toggle=True),
    TileSpec('displays', 'Displays', 'display', 'display', can_toggle=False),
    TileSpec('auto_rotate', 'Auto-rotate', 'display', 'rotate', can_toggle=True),
    # Privacy & Audio
    TileSpec('mic_access', 'Mic access', 'privacy', 'mic', can_toggle=True, sub_area='sound'),
    TileSpec('camera_access', 'Camera access', 'privacy', 'camera', can_toggle=False, sub_area='privacy'),
)

TILE_BY_ID: dict[str, TileSpec] = {spec.id: spec for spec in TILE_CATALOG}


def default_config_path() -> Path:
    xdg = (os.environ.get('XDG_CONFIG_HOME') or '').strip()
    base = Path(xdg) if xdg.startswith('/') else Path.home() / '.config'
    return base / 'lumenstep' / CONFIG_FILENAME


def normalize_tile_order(raw) -> list[str]:
    """Deduplicate and filter tile IDs; fall back to defaults if invalid or too short."""
    if not isinstance(raw, (list, tuple)):
        return list(DEFAULT_TILES)
    seen: set[str] = set()
    cleaned: list[str] = []
    for item in raw:
        if isinstance(item, str) and item in TILE_BY_ID and item not in seen:
            seen.add(item)
            cleaned.append(item)
    if len(cleaned) < MIN_ACTIVE_TILES:
        return list(DEFAULT_TILES)
    return cleaned


def load_quick_tiles(*, personal: bool = True, config_path: Path | None = None) -> list[str]:
    path = Path(config_path) if config_path is not None else (default_config_path() if personal else None)
    if path is None or not path.is_file():
        return list(DEFAULT_TILES)
    try:
        data = json.loads(path.read_text(encoding='utf-8'))
    except (OSError, ValueError):
        return list(DEFAULT_TILES)
    if isinstance(data, dict):
        return normalize_tile_order(data.get('tiles'))
    return list(DEFAULT_TILES)


def save_quick_tiles(tiles, *, personal: bool = True, config_path: Path | None = None) -> bool:
    normalized = normalize_tile_order(tiles)
    path = Path(config_path) if config_path is not None else (default_config_path() if personal else None)
    if path is None:
        return False
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
        payload = json.dumps({'version': 1, 'tiles': normalized}, indent=2) + '\n'
        fd, tmp_name = tempfile.mkstemp(prefix='.quick-settings-', suffix='.tmp', dir=str(path.parent))
        try:
            with os.fdopen(fd, 'w', encoding='utf-8') as handle:
                handle.write(payload)
            os.chmod(tmp_name, 0o600)
            os.replace(tmp_name, path)
        except Exception:
            try:
                os.unlink(tmp_name)
            except OSError:
                pass
            raise
        return True
    except OSError:
        return False


def _is_personal(settings) -> bool:
    mod_val = getattr(settings, '_quick_personal', None)
    if isinstance(mod_val, bool):
        return mod_val
    return 'LUMEN_PERSONAL' in os.environ


def _is_reduced() -> bool:
    try:
        if _ui_reduced_motion():
            return True
    except Exception:
        pass
    return motion_pref.reduced()


def _network_bars_from_data(data: dict, net_state: dict) -> int:
    nets = net_state.get('networks') if isinstance(net_state, dict) else None
    if isinstance(nets, list):
        active = next((n for n in nets if isinstance(n, dict) and n.get('connected')), None)
        if active is not None:
            raw_bars = active.get('bars')
            if isinstance(raw_bars, int):
                return max(0, min(4, raw_bars))
            sig = active.get('signal')
            if isinstance(sig, (int, float)):
                return 4 if sig >= 75 else (3 if sig >= 50 else (2 if sig >= 25 else 1))
    if data.get('device'):
        return 4
    return 0


def _fmt_remaining(seconds: int) -> str:
    mins = max(1, (int(seconds) + 59) // 60)
    if mins >= 60:
        h, m = divmod(mins, 60)
        return f'{h}h {m}m' if m else f'{h}h'
    return f'{mins}m'


def _safe_media_sections(settings) -> list[dict]:
    try:
        from native_controls import media_sections
        return media_sections(getattr(settings, 'data', {}) or {})
    except Exception:
        return []


def _safe_captions_state(desktop) -> dict:
    try:
        from native_controls import captions_state
        return captions_state(desktop)
    except Exception:
        return {'enabled': False, 'source': 'system', 'sourceLabel': 'System Audio', 'subtitle': 'Off'}


def _set_reduced_motion_default(want: bool, personal: bool) -> None:
    motion_pref.follow(bool(want))
    try:
        from settings import animate_gtk
        animate_gtk(not want)
    except Exception:
        pass
    if not personal:
        return
    try:
        import plistlib
        defaults_path = Path.home() / 'GNUstep/Defaults/NSGlobalDomain.plist'
        defaults_path.parent.mkdir(parents=True, exist_ok=True)
        existing = {}
        if defaults_path.is_file():
            try:
                loaded = plistlib.loads(defaults_path.read_bytes())
                if isinstance(loaded, dict):
                    existing = loaded
            except Exception:
                existing = {}
        existing['LumenReducedMotion'] = bool(want)
        fd, tmp_name = tempfile.mkstemp(prefix='.nsglobal-', suffix='.tmp', dir=str(defaults_path.parent))
        try:
            with os.fdopen(fd, 'wb') as handle:
                handle.write(plistlib.dumps(existing, fmt=plistlib.FMT_XML))
            os.chmod(tmp_name, 0o600)
            os.replace(tmp_name, defaults_path)
        except Exception:
            try:
                os.unlink(tmp_name)
            except OSError:
                pass
            raise
    except Exception:
        pass


class QuickSettingsControls:
    """Unified Quick Settings status cluster and multi-view popover controller."""
    _is_quick_settings = True

    def __init__(self, settings, *, personal: bool | None = None, config_path: Path | None = None):
        self.settings = settings
        self._personal = _is_personal(settings) if personal is None else bool(personal)
        self._config_path = Path(config_path) if config_path is not None else None
        cfg_file = self._config_path if self._config_path is not None else (default_config_path() if self._personal else None)
        self._has_saved_tiles: bool = bool(cfg_file is not None and cfg_file.is_file())
        self.active_tiles: list[str] = load_quick_tiles(
            personal=self._personal,
            config_path=self._config_path,
        )
        self.native_output: str | None = None
        self.native_anchor: int = 0
        self.serial: int = 0
        self.view: str = 'main'
        self.forward_view: str = ''
        self.selected_edit_tile: str = ''
        self._airplane_on: bool = False
        self._airplane_restore: dict[str, bool] = {}

    def is_open(self) -> bool:
        return self.native_output is not None

    def _desktop(self):
        return getattr(self.settings, 'desktop', None)

    def _layers(self):
        desktop = self._desktop()
        return getattr(desktop, 'layers', None) if desktop is not None else None

    def _persist_tiles(self) -> None:
        if save_quick_tiles(self.active_tiles, personal=self._personal, config_path=self._config_path):
            self._has_saved_tiles = True

    # ------------------------------------------------------------------
    # State helpers
    # ------------------------------------------------------------------

    def _bluetooth_state(self) -> dict:
        bt_ctrl = getattr(self.settings, 'bluetooth_controls', None)
        if bt_ctrl is not None and hasattr(bt_ctrl, 'popover_state'):
            try:
                st = bt_ctrl.popover_state()
                if isinstance(st, dict):
                    return st
            except Exception:
                pass
        svc = getattr(self.settings, 'bluetooth_service', None)
        if svc is not None and hasattr(svc, 'snapshot'):
            try:
                st = svc.snapshot()
                if isinstance(st, dict):
                    return st
            except Exception:
                pass
        return {'present': False, 'powered': False, 'connected': [], 'paired': [], 'error': ''}

    def _network_state(self) -> dict:
        net_ctrl = getattr(self.settings, 'network_controls', None)
        if net_ctrl is not None and hasattr(net_ctrl, 'popover_state'):
            try:
                st = net_ctrl.popover_state()
                if isinstance(st, dict):
                    return st
            except Exception:
                pass
        data = getattr(self.settings, 'data', {}) or {}
        return {
            'present': True,
            'device': str(data.get('device') or ''),
            'deviceType': str(data.get('deviceType') or ''),
            'connection': str(data.get('connection') or 'Not connected'),
            'connectivityLabel': '',
            'ip': str(data.get('ip') or ''),
            'manager': bool(data.get('manager')),
            'wifiHardware': bool(data.get('wifiHardware')) or data.get('wireless') is not None,
            'wireless': bool(data.get('wireless')),
            'wifiAllowed': bool(data.get('wifiAllowed', True)),
            'networks': [],
            'phoneHotspot': None,
            'vpns': list(data.get('vpns') or ()),
            'error': '',
        }

    def _casting_service(self):
        svc = getattr(self.settings, 'casting_service', None)
        return svc if getattr(svc, '_is_casting_service', False) is True else None

    def _casting_state(self) -> dict:
        cast_ctrl = getattr(self.settings, 'casting_controls', None)
        if getattr(cast_ctrl, '_is_casting_controls', False) is True:
            try:
                st = cast_ctrl.popover_state()
                if isinstance(st, dict):
                    return st
            except Exception:
                pass
        return {
            'present': True, 'enabled': False, 'scanning': False,
            'sourceMode': 'screen', 'includeAudio': True,
            'outputs': [], 'selectedOutput': '', 'windowLabel': '',
            'session': {'state': 'idle'}, 'devices': [], 'error': '',
        }

    def _continuity_service(self):
        svc = getattr(self.settings, 'continuity_service', None)
        if getattr(svc, '_is_continuity_service', False) is True:
            return svc
        desktop = self._desktop()
        svc = getattr(desktop, 'continuity', None) if desktop is not None else None
        return svc if getattr(svc, '_is_continuity_service', False) is True else None

    def _inputs_snapshot(self) -> dict:
        inputs = getattr(self.settings, 'inputs', None)
        if inputs is not None and hasattr(inputs, 'snapshot'):
            try:
                snap = inputs.snapshot()
                if isinstance(snap, dict):
                    return snap
            except Exception:
                pass
        return {}

    def _peripheral_batteries(self) -> dict:
        # The shell's settings read the devices with the status, off the main loop.
        stored = getattr(self.settings, 'peripheral_snapshot', None)
        snapshot = stored() if callable(stored) else None
        if isinstance(snapshot, dict):
            return snapshot
        # Stand-in settings with no status pass, in tests.
        bt = self._bluetooth_state()
        inp = self._inputs_snapshot()
        # Use custom sysfs only when unit tests inject power_supply_dir; avoid touching host /sys in mocked unit rigs
        # unless inputs/personal or LUMEN_TEST_PERIPHERAL_POWER is active.
        custom_sysfs = getattr(self.settings, 'peripheral_power_sysfs', None)
        if custom_sysfs is None and not self._personal and getattr(self.settings, 'inputs', None) is None and not os.environ.get('LUMEN_TEST_PERIPHERAL_POWER'):
            return peripheral_power.read_peripheral_batteries(
                Path('/nonexistent-lumen-preview-power-supply'),
                bluetooth_state=bt,
                digitizer_present=False,
            )
        return peripheral_power.read_peripheral_batteries(
            custom_sysfs,
            bluetooth_state=bt,
            digitizer_present=bool(inp.get('stylus.present') or inp.get('stylus.shown')),
            digitizer_name=str(inp.get('stylus.deviceName') or ''),
        )

    def _stylus_state(self, periph: dict | None = None) -> dict:
        pb = periph if isinstance(periph, dict) else self._peripheral_batteries()
        st = dict(pb.get('stylus') or {})
        inp = self._inputs_snapshot()
        dig_shown = bool(inp.get('stylus.shown') or inp.get('stylus.present') or st.get('present'))
        if not st.get('present'):
            st = {}     # A digitizer that is only expected gets the words below.
        pressure_idx = inp.get('stylus.pressure', 1)
        if not isinstance(pressure_idx, int) or not (0 <= pressure_idx <= 2):
            pressure_idx = 1
        palm = bool(inp.get('stylus.palmRejection', 1)) if inp else True
        cap = st.get('capacity')
        return {
            'present': bool(st.get('present') or dig_shown),
            'shown': dig_shown,
            'name': str(st.get('name') or inp.get('stylus.deviceName') or 'Stylus'),
            'status': str(st.get('status') or ('Pen digitizer ready' if dig_shown else 'No stylus or pen digitizer detected')),
            'shortStatus': str(st.get('shortStatus') or ('Ready' if dig_shown else 'Unavailable')),
            'hasBattery': bool(st.get('hasBattery')),
            'batterySupported': bool(st.get('batterySupported')),
            'awaitingProximity': bool(st.get('awaitingProximity')),
            'capacity': int(cap) if isinstance(cap, int) and not isinstance(cap, bool) else 0,
            **{key: str(st.get(key) or '') for key in ('figure', 'words', 'tone', 'spoken')},
            **{key: bool(st.get(key)) for key in ('steps', 'held')},
            'charging': bool(st.get('charging')),
            'low': bool(st.get('low')),
            'critical': bool(st.get('critical')),
            'palmRejection': palm,
            'pressureIndex': pressure_idx,
            'pressureLabels': ['Soft', 'Normal', 'Firm'],
            'canEdit': getattr(self.settings, 'inputs', None) is not None,
        }

    def _power_peripherals(self, periph: dict | None = None) -> list[dict]:
        """Device Batteries, in the model's order: very low, low, then the lowest first. The list scrolls."""
        pb = periph if isinstance(periph, dict) else self._peripheral_batteries()
        return [{
            'id': str(dev.get('id') or ''),
            'name': str(dev.get('name') or 'Device'),
            'category': str(dev.get('category') or 'bluetooth'),
            # What the meter fills. `tone` says whether there is a meter and `figure` what is written.
            'capacity': int(dev.get('capacity') or 0),
            **{key: str(dev.get(key) or '') for key in ('words', 'figure', 'tone', 'spoken', 'note', 'estimate')},
            'opens': str(dev.get('opens') or 'bluetooth'),
            **{key: bool(dev.get(key)) for key in ('low', 'critical', 'steps', 'held', 'unread')},
        } for dev in pb.get('devices') or () if isinstance(dev, dict)]

    def _power_state(self) -> dict:
        pc = getattr(self.settings, 'power_controls', None)
        raw = getattr(pc, 'state', None)
        return dict(raw) if isinstance(raw, dict) else {}

    def _notifications(self):
        desktop = self._desktop()
        n = getattr(desktop, 'notifications', None) if desktop is not None else None
        return n if n is not None and hasattr(n, 'dnd') else None

    def _focus_controller(self):
        desktop = self._desktop()
        fc = getattr(desktop, 'focus_session', None) if desktop is not None else None
        return fc if fc is not None and hasattr(fc, 'status') else None

    def _privacy_controller(self):
        desktop = self._desktop()
        priv = getattr(desktop, 'privacy', None) if desktop is not None else None
        return priv if priv is not None and hasattr(priv, 'snapshot') else None

    def _dictation_controller(self):
        desktop = self._desktop()
        dic = getattr(desktop, 'dictation', None) if desktop is not None else None
        return dic if dic is not None and hasattr(dic, 'snapshot') else None

    def _audio_sink(self) -> dict:
        data = getattr(self.settings, 'data', {}) or {}
        group = data.get('sink') or {}
        sel = group.get('selected') or {}
        vol = sel.get('volume', data.get('volume'))
        muted = sel.get('mute', data.get('mute', False))
        return {
            'present': bool(sel or vol is not None),
            'editable': bool(sel.get('id') and sel.get('available', True)),
            'device': str(sel.get('id') or ''),
            'label': str(sel.get('label') or ('No audio output' if not sel else 'Output')),
            'value': max(0, min(100, int(round(vol)))) if isinstance(vol, (int, float)) else 0,
            'muted': bool(muted),
        }

    def _audio_source(self) -> dict:
        data = getattr(self.settings, 'data', {}) or {}
        group = data.get('source') or {}
        sel = group.get('selected') or {}
        vol = sel.get('volume', data.get('input_volume'))
        muted = sel.get('mute', data.get('input_mute', False))
        return {
            'present': bool(sel or vol is not None),
            'device': str(sel.get('id') or ''),
            'label': str(sel.get('label') or ('No microphone' if not sel else 'Microphone')),
            'value': max(0, min(150, int(round(vol)))) if isinstance(vol, (int, float)) else 0,
            'muted': bool(muted),
        }

    def _privacy_snapshot(self) -> dict:
        priv = self._privacy_controller()
        if priv is None:
            return {'visible': False, 'caps': [], 'active_apps': [], 'recent_apps': [], 'screen_sharing': False, 'mic_muted': False}
        try:
            snap = priv.snapshot()
            return dict(snap) if isinstance(snap, dict) else {}
        except Exception:
            return {}

    def _dark_active(self) -> bool:
        app = getattr(self.settings, 'appearance', None)
        if app is not None and hasattr(app, 'effective_scheme'):
            try:
                return app.effective_scheme() == 'dark'
            except Exception:
                pass
        return False

    def _tint_active(self) -> bool:
        app = getattr(self.settings, 'appearance', None)
        st = getattr(app, 'state', None)
        return bool(isinstance(st, dict) and st.get('tinted'))

    def _session_state(self) -> dict:
        desktop = self._desktop()
        leaving = getattr(desktop, 'leaving', None) if desktop is not None else None
        installed = bool(getattr(leaving, 'installed', False)) if leaving is not None else False
        has_seat = bool(getattr(leaving, 'channel', None)) if leaving is not None else False
        caps = getattr(leaving, 'capabilities', {}) if leaving is not None else {}
        if not isinstance(caps, dict):
            caps = {}
        logout_action = getattr(leaving, 'logout_action', 'end') if leaving is not None else 'end'
        can_lock = bool(os.getenv('LUMEN_LOGIN'))

        def err_for(key: str) -> str:
            if not installed:
                return ''
            if not has_seat:
                return 'Unavailable'
            info = caps.get(key)
            return str(info.get('error') or '') if isinstance(info, dict) else ''

        return {
            'installed': installed,
            'canLock': can_lock,
            'canSuspend': installed and has_seat and not err_for('suspend'),
            'canLogout': leaving is not None,
            'canRestart': installed and has_seat and not err_for('restart'),
            'canShutdown': installed and has_seat and not err_for('shutdown'),
            'logoutLabel': 'Log Out…' if logout_action == 'logout' else 'End Nested Session…',
            'suspendError': err_for('suspend'),
            'restartError': err_for('restart'),
            'shutdownError': err_for('shutdown'),
        }

    def _modes_state(self) -> dict:
        notices = self._notifications()
        dnd = bool(getattr(notices, 'dnd', False)) if notices is not None else False
        dnd_until = float(getattr(notices, 'dnd_until', 0.0) or 0.0) if notices is not None else 0.0
        rem = max(0, int(round(dnd_until - time.monotonic()))) if dnd and dnd_until > 0 else 0
        focus_ctrl = self._focus_controller()
        focus = focus_ctrl.status() if focus_ctrl is not None else {
            'active': False, 'paused': False, 'label': 'Focus', 'remaining_seconds': 0,
        }
        sharing = bool(notices.private()) if notices is not None else False
        return {
            'dnd': dnd,
            'dndIndefinite': bool(dnd and rem == 0 and getattr(notices, '_dnd', False)),
            'dndRemaining': rem,
            'dndLabel': f'Quiet · {_fmt_remaining(rem)}' if rem > 0 else ('Quiet' if dnd else 'Off'),
            'sharingPrivacy': sharing,
            'focus': dict(focus) if isinstance(focus, dict) else {'active': False},
        }

    def _continuity_state(self) -> dict:
        svc = self._continuity_service()
        if svc is None or not hasattr(svc, 'snapshot'):
            return {'enabled': False, 'pairedDevices': []}
        try:
            snap = svc.snapshot()
            return dict(snap) if isinstance(snap, dict) else {'enabled': False, 'pairedDevices': []}
        except Exception:
            return {'enabled': False, 'pairedDevices': []}

    def _keyboard_state(self) -> dict:
        inputs = getattr(self.settings, 'inputs', None)
        layout_label = 'System default'
        if inputs is not None and hasattr(inputs, 'snapshot'):
            try:
                snap = inputs.snapshot()
                names = snap.get('layoutNames') or []
                idx = snap.get('layout', 0)
                if isinstance(idx, int) and 0 <= idx < len(names):
                    layout_label = str(names[idx])
                sec_names = snap.get('secondNames') or []
                sec_idx = snap.get('second', 0)
                if isinstance(sec_idx, int) and 0 < sec_idx < len(sec_names):
                    layout_label += f' + {sec_names[sec_idx]}'
            except Exception:
                pass
        dic = self._dictation_controller()
        dic_snap = dic.snapshot() if dic is not None else {'enabled': False, 'state': 'idle'}
        osk = getattr(self._desktop(), 'osk', None)
        osk_snap = osk.snapshot() if osk is not None and hasattr(osk, 'snapshot') else {}
        return {
            'layouts': layout_label,
            'dictationShortcut': dic_snap.get('shortcut', ''),
            'dictationEnabled': bool(dic_snap.get('enabled')),
            'dictationState': str(dic_snap.get('state') or 'idle'),
            'dictationModel': str(dic_snap.get('modelLabel') or ''),
            'oskAvailable': osk is not None,
            'oskVisible': bool(osk_snap.get('visible')),
            'oskFloating': bool(osk_snap.get('floating')),
            'oskModifiers': bool(osk._show_modifiers()) if osk is not None and hasattr(osk, '_show_modifiers') else False,
            'oskTabletMode': bool(osk_snap.get('tabletMode')),
            'oskOpens': str(osk_snap.get('opens') or ''),
            'canEdit': inputs is not None,
        }

    # ------------------------------------------------------------------
    # Top-panel status cluster model
    # ------------------------------------------------------------------

    def panel_model(self) -> dict:
        data = getattr(self.settings, 'data', {}) or {}
        net = self._network_state()
        bt = self._bluetooth_state()
        sink = self._audio_sink()
        pwr = self._power_state()
        modes = self._modes_state()
        priv = self._privacy_snapshot()

        if self._airplane_on:
            net_kind = 'airplane'
            net_bars = 0
            net_label = 'Airplane mode'
        elif data.get('deviceType') == 'ethernet' or str(data.get('device') or '').startswith(('en', 'eth')):
            net_kind = 'ethernet' if data.get('device') else 'offline'
            net_bars = 4 if data.get('device') else 0
            net_label = f"Ethernet · {net.get('connection')}" if data.get('device') else 'Offline'
        elif net.get('wireless') and (net.get('device') or any(n.get('connected') for n in net.get('networks') or ())):
            net_kind = 'wifi'
            net_bars = _network_bars_from_data(data, net)
            conn_name = net.get('connection') or 'Connected'
            net_label = f'Wi-Fi · {conn_name}'
        else:
            net_kind = 'offline'
            net_bars = 0
            net_label = 'Wi-Fi off' if net.get('wifiHardware') and not net.get('wireless') else 'Offline'

        bt_connected = bool(bt.get('present') and bt.get('powered') and bt.get('connected'))
        bt_label = ''
        if bt_connected:
            first_name = (bt['connected'][0].get('name') or 'Device') if isinstance(bt['connected'][0], dict) else 'Device'
            bt_label = f'Bluetooth connected · {first_name}'
        elif bt.get('present') and bt.get('powered'):
            bt_label = 'Bluetooth on'

        has_battery = bool(pwr.get('hasBattery'))
        raw_cap = pwr.get('capacity')
        bat_pct = max(0, min(100, int(raw_cap))) if isinstance(raw_cap, (int, float)) else 0
        charging = bool(pwr.get('charging'))
        ac_online = bool(pwr.get('acOnline'))
        bat_saver = bool(pwr.get('saverActive') or pwr.get('manualSaver'))
        keep_awake = bool(pwr.get('effectiveKeepAwake'))
        keep_unlocked = bool(pwr.get('effectiveKeepUnlocked'))
        quiet_active = bool(modes['dnd'] or (modes['focus'] or {}).get('active'))

        vol_val = int(sink['value'])
        muted = bool(sink['muted'])
        vol_label = 'Muted' if muted else f'Volume {vol_val}%'

        parts = ['Quick Settings', net_label]
        if bt_connected:
            parts.append('Bluetooth connected')
        if quiet_active:
            parts.append('Quiet')
        parts.append(vol_label)
        if has_battery:
            parts.append(f'Battery {bat_pct}%' + (' charging' if charging else ''))
        if keep_unlocked:
            parts.append('Keep Unlocked')
        elif keep_awake:
            parts.append('Keep Awake')

        hint_lines = [net_label]
        if bt_label:
            hint_lines.append(bt_label)
        if quiet_active:
            hint_lines.append('Modes: ' + (modes['focus'].get('label') if (modes['focus'] or {}).get('active') else modes['dndLabel']))
        hint_lines.append(f'Sound: {vol_label}' + (f" ({sink['label']})" if sink['present'] else ''))
        if has_battery:
            hint_lines.append(str(pwr.get('summary') or f'{bat_pct}%'))
        periph = self._peripheral_batteries()
        for pdev in periph.get('devices') or ():
            # A stylus is always told of, another device once it needs attention.
            said = ' · '.join(part for part in (pdev.get('figure'), pdev.get('words')) if part)
            if said and (pdev.get('low') or pdev.get('category') == 'stylus'):
                hint_lines.append(f"{pdev['name']}: {said}")
            if pdev.get('low'):
                parts.append(pdev['spoken'])

        return dict(
            visible=True,
            networkKind=net_kind,
            networkBars=net_bars,
            networkLabel=net_label,
            bluetoothPresent=bool(bt.get('present')),
            bluetoothConnected=bt_connected,
            quietActive=quiet_active,
            volume=vol_val,
            muted=muted,
            hasBattery=has_battery,
            batteryPercent=bat_pct,
            charging=charging,
            acOnline=ac_online,
            batterySaver=bat_saver,
            keepAwake=keep_awake,
            keepUnlocked=keep_unlocked,
            screenSharing=bool(priv.get('screen_sharing')),
            accessibleLabel=', '.join(parts),
            hint='\n'.join(hint_lines),
        )

    # ------------------------------------------------------------------
    # Tile resolution for main & Edit tiles views
    # ------------------------------------------------------------------

    def _resolve_tile(self, spec: TileSpec, *, periph: dict | None = None) -> dict:
        net = self._network_state()
        bt = self._bluetooth_state()
        cast = self._casting_state()
        modes = self._modes_state()
        cont = self._continuity_state()
        sink = self._audio_sink()
        src = self._audio_source()
        pwr = self._power_state()
        priv = self._privacy_snapshot()
        caps = _safe_captions_state(self._desktop())
        kb = self._keyboard_state()
        dark = self._dark_active()
        tinted = self._tint_active()
        reduced = _is_reduced()

        active = False
        enabled = True
        subtitle = ''
        can_toggle = spec.can_toggle

        if spec.id == 'wifi':
            if net.get('wifiHardware'):
                active = bool(net.get('wireless')) and not self._airplane_on
                conn_name = net.get('connection') or ''
                if active:
                    subtitle = conn_name if conn_name and conn_name != 'Not connected' else 'On'
                else:
                    subtitle = 'Off'
            else:
                active = bool(net.get('device'))
                subtitle = net.get('connection') or ('Ethernet' if active else 'Offline')
                can_toggle = False
        elif spec.id == 'bluetooth':
            if bt.get('present'):
                active = bool(bt.get('powered')) and not self._airplane_on
                conn_list = bt.get('connected') or []
                if active and conn_list:
                    subtitle = str(conn_list[0].get('name') or 'Connected')
                else:
                    subtitle = 'On' if active else 'Off'
            else:
                enabled = False
                subtitle = 'Unavailable'
                can_toggle = False
        elif spec.id == 'cast':
            sess = cast.get('session') or {}
            is_casting = sess.get('state') in ('connecting', 'pairing', 'casting')
            active = bool(is_casting)
            if is_casting:
                subtitle = str(sess.get('targetName') or 'Casting')
            elif cast.get('enabled'):
                subtitle = 'Ready'
            else:
                subtitle = 'Preview'
        elif spec.id == 'screen_capture':
            capture = getattr(self._desktop(), 'capture', None)
            st = getattr(capture, 'state', 'idle')
            active = st in ('recording', 'paused', 'countdown')
            subtitle = 'Recording' if st == 'recording' else ('Paused' if st == 'paused' else '')
        elif spec.id == 'modes':
            focus_act = bool((modes.get('focus') or {}).get('active'))
            active = bool(modes['dnd'] or focus_act)
            if focus_act:
                subtitle = str((modes.get('focus') or {}).get('label') or 'Focus')
            elif modes['dnd']:
                subtitle = modes['dndLabel']
            else:
                subtitle = ''
        elif spec.id == 'continuity':
            active = bool(cont.get('enabled'))
            phones = cont.get('pairedDevices') or []
            near = next((p for p in phones if p.get('online')), None)
            if not active:
                subtitle = 'Off'
            elif near is not None:
                subtitle = str(near.get('name') or 'Nearby')
            else:
                subtitle = 'Away' if phones else 'Not paired'
        elif spec.id == 'mic_access':
            has_src = bool(src['present'])
            active = has_src and not bool(src['muted'])
            mic_live = any(
                isinstance(a, dict) and 'mic' in (a.get('caps') or ())
                for a in (priv.get('active_apps') or ())
            )
            if not has_src:
                subtitle = 'Unavailable'
                can_toggle = False
            elif mic_live and active:
                subtitle = 'In use'
            else:
                subtitle = 'Available' if active else 'Muted'
        elif spec.id == 'camera_access':
            cam_live = any(
                isinstance(a, dict) and 'camera' in (a.get('caps') or ())
                for a in (priv.get('active_apps') or ())
            )
            secs = _safe_media_sections(self.settings)
            web_sec = next((s for s in secs if s.get('key') == 'webcam'), {})
            has_cam = bool(web_sec.get('devices'))
            active = has_cam or cam_live
            subtitle = 'In use' if cam_live else ('Available' if has_cam else 'None')
        elif spec.id == 'dark_theme':
            active = dark
            subtitle = 'On' if dark else 'Off'
        elif spec.id == 'keyboard':
            if kb.get('oskVisible'):
                subtitle = 'Shown'
                active = True
            elif kb.get('oskTabletMode'):
                subtitle = 'Tablet mode'
                active = False
            else:
                subtitle = kb['layouts'] if kb['layouts'] != 'System default' else ''
                active = bool(kb['dictationState'] == 'listening')
        elif spec.id == 'stylus':
            st = self._stylus_state(periph)
            if st['present']:
                active = bool(st['hasBattery'] or st['present'])
                subtitle = st['shortStatus']
            else:
                active = False
                subtitle = 'Unavailable'
        elif spec.id == 'auto_rotate':
            ar = getattr(self._desktop(), 'autorotate', None)
            if ar is None:
                subtitle = 'Unavailable'
                can_toggle = False
                enabled = False
            else:
                ar_snap = ar.snapshot()
                if not ar_snap.get('available'):
                    subtitle = 'Unavailable'
                    can_toggle = False
                    enabled = False
                else:
                    active = bool(ar_snap.get('enabled'))
                    subtitle = 'On' if active else 'Locked'
        elif spec.id == 'airplane_mode':
            active = self._airplane_on
            subtitle = 'On' if active else 'Off'
        elif spec.id == 'hotspot':
            hs = net.get('phoneHotspot')
            if isinstance(hs, dict) and hs.get('available'):
                active = bool(hs.get('connected'))
                subtitle = str(hs.get('name') or 'Phone') if not active else 'Connected'
            else:
                subtitle = 'Unavailable'
                can_toggle = False
        elif spec.id == 'vpn':
            vpns = net.get('vpns') or []
            active_vpn = next((v for v in vpns if isinstance(v, dict) and v.get('active')), None)
            active = active_vpn is not None
            if active_vpn:
                subtitle = str(active_vpn.get('name') or 'Connected')
            elif vpns:
                subtitle = str(vpns[0].get('name') or 'Off')
            else:
                subtitle = 'No profiles'
                can_toggle = False
        elif spec.id == 'battery_saver':
            has_bat = bool(pwr.get('hasBattery'))
            active = bool(pwr.get('saverActive') or pwr.get('manualSaver'))
            if not has_bat:
                subtitle = 'AC power'
                can_toggle = False
            else:
                subtitle = 'On' if active else 'Off'
        elif spec.id == 'keep_awake':
            # The switch is the person's own choice. Agents and remote sign-ins hold sleep off without it.
            mode = pwr.get('stayAwakeMode') or 'off'
            active = mode != 'off'
            left = power_mod.format_battery_duration(pwr.get('stayAwakeRemaining'))
            if mode == 'unlocked':
                subtitle = 'Unlocked'
            elif active:
                subtitle = f'{left} left' if left else 'On'
            else:
                subtitle = 'Automatic' if pwr.get('effectiveKeepAwake') else 'Off'
            if not pwr.get('sessionEditable'):
                can_toggle = False
        elif spec.id == 'captions':
            active = bool(caps.get('enabled'))
            subtitle = str(caps.get('sourceLabel') or 'On') if active else 'Off'
        elif spec.id == 'dictation':
            active = bool(kb['dictationEnabled'] and kb['dictationState'] == 'listening')
            subtitle = 'Listening' if active else ('Ready' if kb['dictationEnabled'] else 'Off')
        elif spec.id == 'clipboard':
            cb = getattr(self._desktop(), 'clipboard', None)
            active = bool(getattr(cb, 'enabled', False))
            subtitle = 'On' if active else 'Off'
        elif spec.id == 'reduce_motion':
            active = reduced
            subtitle = 'On' if active else 'Off'
        elif spec.id == 'accent_tint':
            active = tinted
            subtitle = 'On' if active else 'Off'
        elif spec.id == 'displays':
            displays = getattr(self.settings, 'displays', None)
            live_outs = [o for o in (getattr(displays, 'live_outputs', None) or ()) if getattr(o, 'enabled', False)]
            subtitle = f'{len(live_outs)} active' if live_outs else ''

        title = spec.short_title if (spec.short_title and not spec.has_sub_area) else spec.title
        acc = f'{spec.title}, {subtitle}' if subtitle else spec.title
        if can_toggle:
            acc += ', on' if active else ', off'
        return dict(
            id=spec.id,
            title=title,
            fullTitle=spec.title,
            subtitle=subtitle,
            category=spec.category,
            icon=spec.icon,
            active=bool(active),
            enabled=bool(enabled),
            canToggle=bool(can_toggle),
            hasSubArea=bool(spec.has_sub_area),
            subArea=spec.sub_area,
            split=bool(can_toggle and spec.has_sub_area),
            accessibleLabel=acc,
        )

    def _catalog_payload(self) -> list[dict]:
        active_set = set(self.active_tiles)
        groups = []
        for cat_id, cat_title, cat_icon in CATEGORIES:
            items = [
                dict(
                    id=spec.id,
                    title=spec.title,
                    icon=spec.icon,
                    category=spec.category,
                    added=spec.id in active_set,
                )
                for spec in TILE_CATALOG
                if spec.category == cat_id
            ]
            groups.append(dict(id=cat_id, title=cat_title, icon=cat_icon, tiles=items))
        return groups

    # ------------------------------------------------------------------
    # Popover state
    # ------------------------------------------------------------------

    def popover_state(self) -> dict:
        pwr = self._power_state()
        sink = self._audio_sink()
        has_bat = bool(pwr.get('hasBattery'))
        raw_cap = pwr.get('capacity')
        bat_pct = max(0, min(100, int(raw_cap))) if isinstance(raw_cap, (int, float)) else 0
        charging = bool(pwr.get('charging'))
        bat_saver = bool(pwr.get('saverActive') or pwr.get('manualSaver'))
        bat_text = f'{bat_pct}%'
        bat_label = f'Battery {bat_pct}%' + (' charging' if charging else '')

        brightness_present = bool(pwr.get('editable') or pwr.get('brightness'))
        brightness_val = max(0, min(100, int(pwr.get('brightness') or 0)))

        periph = self._peripheral_batteries()
        stylus_snap = self._stylus_state(periph)
        tile_ids = list(self.active_tiles)
        if 'stylus' not in tile_ids and stylus_snap.get('shown') and not self._has_saved_tiles:
            tile_ids.append('stylus')
        tiles = [self._resolve_tile(TILE_BY_ID[tid], periph=periph) for tid in tile_ids if tid in TILE_BY_ID]

        battery_chip = dict(visible=has_bat, percent=bat_pct, charging=charging, saver=bat_saver,
                            text=bat_text, label=bat_label)
        # Without a battery of its own, the computer's chip shows the lowest device that reports one.
        lowest = None if has_bat else next((d for d in periph.get('devices') or () if d.get('figure')), None)
        if lowest is not None:
            battery_chip = dict(visible=True, category=lowest['category'], tone=lowest['tone'],
                                text=lowest['figure'], label=lowest['spoken'])

        subarea: dict = {}
        if self.view == 'network':
            subarea = self._network_state()
        elif self.view == 'bluetooth':
            subarea = self._bluetooth_state()
        elif self.view == 'sound':
            subarea = dict(
                sections=_safe_media_sections(self.settings),
                captions=_safe_captions_state(self._desktop()),
            )
        elif self.view == 'cast':
            subarea = self._casting_state()
        elif self.view == 'power':
            subarea = dict(pwr, peripherals=self._power_peripherals(periph))
        elif self.view == 'modes':
            subarea = self._modes_state()
        elif self.view == 'continuity':
            subarea = self._continuity_state()
        elif self.view == 'privacy':
            priv = self._privacy_controller()
            if priv is not None:
                try:
                    subarea = priv.popover_state()
                except Exception:
                    subarea = {'mode': 'hidden', 'activeApps': [], 'recentApps': [], 'screenSharing': False, 'micMuted': False}
            else:
                subarea = {'mode': 'hidden', 'activeApps': [], 'recentApps': [], 'screenSharing': False, 'micMuted': False}
            secs = _safe_media_sections(self.settings)
            web_sec = next((s for s in secs if s.get('key') == 'webcam'), None)
            if web_sec is not None:
                subarea['webcam'] = web_sec
        elif self.view == 'keyboard':
            subarea = self._keyboard_state()
        elif self.view == 'stylus':
            subarea = stylus_snap
        elif self.view == 'session':
            subarea = self._session_state()

        return dict(
            present=True,
            view=self.view,
            forwardView=self.forward_view,
            reducedMotion=_is_reduced(),
            canEditPower=bool(pwr.get('sessionEditable')),
            isDefaultTiles=(tuple(self.active_tiles) == DEFAULT_TILES),
            canRemoveTile=(len(self.active_tiles) > MIN_ACTIVE_TILES),
            selectedEditTile=self.selected_edit_tile,
            dark=self._dark_active(),
            airplaneMode=self._airplane_on,
            quietActive=bool(self._modes_state()['dnd'] or (self._modes_state().get('focus') or {}).get('active')),
            batteryChip=battery_chip,
            brightness=dict(
                present=brightness_present,
                editable=bool(pwr.get('editable')),
                value=brightness_val,
                device=str(pwr.get('device') or ''),
            ),
            volume=sink,
            tiles=tiles,
            catalog=self._catalog_payload(),
            session=self._session_state(),
            subarea=subarea,
        )

    # ------------------------------------------------------------------
    # Popover lifecycle
    # ------------------------------------------------------------------

    def _close_competing(self) -> None:
        desktop = self._desktop()
        if desktop is not None:
            if getattr(desktop, 'notifications', None) and desktop.notifications.history:
                desktop.notifications.hide()
            if getattr(desktop, 'clock_popover', None) and getattr(desktop.clock_popover, 'is_open', lambda: False)():
                desktop.clock_popover.hide()
            if getattr(desktop, 'workspaces', None) and getattr(desktop.workspaces, 'is_open', lambda: False)():
                desktop.workspaces.hide()
            if getattr(desktop, 'privacy', None) and getattr(desktop.privacy, 'is_open', lambda: False)():
                desktop.privacy.hide()
        for attr in ('casting_controls', 'bluetooth_controls', 'network_controls'):
            other = getattr(self.settings, attr, None)
            if other is not None and getattr(other, 'native_output', None):
                other.hide()
        pc = getattr(self.settings, 'power_controls', None)
        if pc is not None and getattr(pc, 'output', None) is not None:
            layers = self._layers()
            pc.output = None
            if layers is not None:
                layers.send('powerControls', present=False, serial=pc.serial)
        layers = self._layers()
        if layers is not None and getattr(getattr(layers, 'controls', None), 'output', None) is not None:
            layers.controls.output = None
            stop_fn = getattr(layers.controls, '_stop_media_tests', None)
            if callable(stop_fn):
                stop_fn()

    def hide(self) -> None:
        if self.native_output is not None:
            layers = self._layers()
            self.native_output = None
            self.view = 'main'
            self.forward_view = ''
            self.selected_edit_tile = ''
            if layers is not None:
                layers.send('quickSettingsControls', present=False, serial=self.serial)
                layers.panel.redraw()

    def toggle_native(self, layers, output: str, anchor_x: int, *, view: str = 'main',
                      pull_height: int = 0) -> None:
        if self.native_output == output and (view == 'main' or self.view == view):
            self.hide()
            return
        self._close_competing()
        self.serial += 1
        self.native_output = output
        self.native_anchor = int(anchor_x)
        self.view = view if view in VALID_VIEWS else 'main'
        self.forward_view = ''
        self.selected_edit_tile = ''
        self._on_open_view(self.view)
        self._send_native(present=True, pull_height=pull_height)
        layers.panel.redraw()

    def _on_open_view(self, view: str) -> None:
        if view == 'network':
            net_ctrl = getattr(self.settings, 'network_controls', None)
            if net_ctrl is not None and hasattr(net_ctrl, 'refresh_popover'):
                net_ctrl.refresh_popover()
        elif view == 'bluetooth':
            svc = getattr(self.settings, 'bluetooth_service', None)
            if svc is not None and hasattr(svc, 'refresh'):
                svc.refresh()
        elif view == 'sound':
            ref = getattr(self.settings, 'refresh', None)
            if callable(ref):
                ref()
        elif view == 'cast':
            svc = self._casting_service()
            if svc is not None:
                svc.scan(timeout=1.0)
            cast_ctrl = getattr(self.settings, 'casting_controls', None)
            if getattr(cast_ctrl, '_is_casting_controls', False) is True:
                cast_ctrl._refresh_sources()
        elif view == 'power':
            pc = getattr(self.settings, 'power_controls', None)
            if pc is not None and hasattr(pc, 'refresh'):
                try:
                    pc.refresh()
                except Exception:
                    pass

    def send_state(self) -> None:
        """Send only this panel's own state. The top bar has not changed."""
        if self.native_output is not None:
            self._send_native(present=True)

    def _send_native(self, present: bool = True, *, pull_height: int = 0) -> None:
        layers = self._layers()
        if layers is None:
            return
        if not present:
            layers.send('quickSettingsControls', present=False, serial=self.serial)
            return
        payload = self.popover_state()
        layers.send(
            'quickSettingsControls',
            serial=self.serial,
            output=self.native_output,
            x=self.native_anchor,
            pullHeight=pull_height,
            **payload,
        )

    def sync(self) -> None:
        layers = self._layers()
        if layers is not None:
            layers.panel.redraw()
            if self.native_output is not None:
                self._send_native(present=True)

    def sync_appearance(self) -> None:
        self.sync()

    def on_external_change(self, *_args) -> None:
        self.sync()

    # ------------------------------------------------------------------
    # Tile actions & customization
    # ------------------------------------------------------------------

    def _toggle_airplane(self) -> None:
        net = self._network_state()
        bt = self._bluetooth_state()
        if not self._airplane_on:
            self._airplane_restore = {
                'wifi': bool(net.get('wireless')),
                'bluetooth': bool(bt.get('powered')),
            }
            self._airplane_on = True
            net_ctrl = getattr(self.settings, 'network_controls', None)
            if net_ctrl is not None and net.get('wifiHardware') and net.get('wireless'):
                net_ctrl.set_wifi_powered(False)
            bt_ctrl = getattr(self.settings, 'bluetooth_controls', None)
            if bt_ctrl is not None and bt.get('present') and bt.get('powered'):
                bt_ctrl.set_powered(False)
        else:
            self._airplane_on = False
            restore = dict(self._airplane_restore)
            self._airplane_restore.clear()
            net_ctrl = getattr(self.settings, 'network_controls', None)
            if net_ctrl is not None and restore.get('wifi') and net.get('wifiHardware'):
                net_ctrl.set_wifi_powered(True)
            bt_ctrl = getattr(self.settings, 'bluetooth_controls', None)
            if bt_ctrl is not None and restore.get('bluetooth') and bt.get('present'):
                bt_ctrl.set_powered(True)
        self.sync()

    def _toggle_tile(self, tile_id: str) -> None:
        if tile_id == 'wifi':
            net = self._network_state()
            net_ctrl = getattr(self.settings, 'network_controls', None)
            if net_ctrl is not None and net.get('wifiHardware'):
                want = not bool(net.get('wireless')) or self._airplane_on
                if want:
                    self._airplane_on = False
                net_ctrl.set_wifi_powered(want)
        elif tile_id == 'bluetooth':
            bt = self._bluetooth_state()
            bt_ctrl = getattr(self.settings, 'bluetooth_controls', None)
            if bt_ctrl is not None and bt.get('present'):
                want = not bool(bt.get('powered')) or self._airplane_on
                if want:
                    self._airplane_on = False
                bt_ctrl.set_powered(want)
        elif tile_id == 'modes':
            notices = self._notifications()
            if notices is not None:
                focus_ctrl = self._focus_controller()
                if focus_ctrl is not None and focus_ctrl.status().get('active'):
                    focus_ctrl.stop()
                else:
                    notices.set_preference('dnd', not bool(notices.dnd))
        elif tile_id == 'continuity':
            svc = self._continuity_service()
            if svc is not None:
                svc.set_enabled(not svc.enabled)
        elif tile_id == 'mic_access':
            src = self._audio_source()
            if src['present']:
                self.settings.set_media_mute('source', not src['muted'])
        elif tile_id == 'dark_theme':
            desktop = self._desktop()
            if desktop is not None and hasattr(desktop, 'toggle_scheme'):
                desktop.toggle_scheme()
        elif tile_id == 'airplane_mode':
            self._toggle_airplane()
        elif tile_id == 'hotspot':
            net = self._network_state()
            hs = net.get('phoneHotspot')
            net_ctrl = getattr(self.settings, 'network_controls', None)
            if isinstance(hs, dict) and hs.get('available') and net_ctrl is not None:
                net_ctrl.toggle_phone_hotspot(hs.get('deviceId'), not bool(hs.get('connected')))
            else:
                self.open_subarea('network')
                return
        elif tile_id == 'vpn':
            net = self._network_state()
            vpns = net.get('vpns') or []
            net_ctrl = getattr(self.settings, 'network_controls', None)
            if vpns and net_ctrl is not None:
                target = next((v for v in vpns if isinstance(v, dict) and v.get('active')), vpns[0])
                net_ctrl.toggle_vpn(target.get('uuid'), not bool(target.get('active')))
            else:
                self.open_subarea('network')
                return
        elif tile_id == 'battery_saver':
            pwr = self._power_state()
            pc = getattr(self.settings, 'power_controls', None)
            if pwr.get('hasBattery') and pc is not None:
                want = not bool(pwr.get('saverActive') or pwr.get('manualSaver'))
                pc.set_battery_saver(want)
            else:
                self.open_subarea('power')
                return
        elif tile_id == 'keep_awake':
            pwr = self._power_state()
            pc = getattr(self.settings, 'power_controls', None)
            if pwr.get('sessionEditable') and pc is not None:
                want = 'awake' if (pwr.get('stayAwakeMode') or 'off') == 'off' else 'off'
                pc.set_stay_awake(want, '1h' if want == 'awake' else None)
            else:
                self.open_subarea('power')
                return
        elif tile_id == 'captions':
            toggle_fn = getattr(self.settings, 'toggle_captions', None)
            if callable(toggle_fn):
                toggle_fn()
            else:
                caps = getattr(self._desktop(), 'captions', None)
                if getattr(caps, '_is_captions_controller', False) is True:
                    caps.toggle()
        elif tile_id == 'keyboard':
            osk = getattr(self._desktop(), 'osk', None)
            if osk is not None:
                osk.toggle()
            else:
                self.open_subarea('keyboard')
                return
        elif tile_id == 'auto_rotate':
            ar = getattr(self._desktop(), 'autorotate', None)
            if ar is not None:
                ar.toggle()
        elif tile_id == 'dictation':
            dic = self._dictation_controller()
            if dic is not None and dic.snapshot().get('enabled'):
                dic.toggle()
            else:
                self.hide()
                self.settings.show('dictation')
                return
        elif tile_id == 'reduce_motion':
            _set_reduced_motion_default(not _is_reduced(), self._personal)
        elif tile_id == 'accent_tint':
            app = getattr(self.settings, 'appearance', None)
            if app is not None and hasattr(app, 'set_tinted'):
                app.set_tinted(not self._tint_active())
                if getattr(self.settings, 'channel', None):
                    self.settings.publish()
        self.sync()

    def _activate_tile(self, tile_id: str) -> None:
        spec = TILE_BY_ID.get(tile_id)
        if spec is None:
            return
        if spec.id == 'screen_capture':
            self.hide()
            capture = getattr(self._desktop(), 'capture', None)
            if capture is not None:
                capture.on_trigger()
            return
        if spec.id == 'clipboard':
            self.hide()
            cb = getattr(self._desktop(), 'clipboard', None)
            if cb is not None:
                cb.show()
            return
        if spec.id == 'displays':
            self.hide()
            self.settings.show('displays')
            return
        if spec.has_sub_area:
            self.open_subarea(spec.sub_area)
        else:
            self._toggle_tile(tile_id)

    def open_subarea(self, subarea: str) -> None:
        if subarea not in VALID_VIEWS or subarea == self.view:
            return
        self.forward_view = self.view if subarea == 'main' else ''
        self.view = subarea
        self.selected_edit_tile = ''
        self._on_open_view(subarea)
        self.sync()

    def add_tile(self, tile_id: str) -> bool:
        if tile_id not in TILE_BY_ID or tile_id in self.active_tiles:
            return False
        self.active_tiles.append(tile_id)
        self.selected_edit_tile = tile_id
        self._persist_tiles()
        self.sync()
        return True

    def remove_tile(self, tile_id: str) -> bool:
        if tile_id not in self.active_tiles or len(self.active_tiles) <= MIN_ACTIVE_TILES:
            return False
        self.active_tiles.remove(tile_id)
        if self.selected_edit_tile == tile_id:
            self.selected_edit_tile = ''
        self._persist_tiles()
        self.sync()
        return True

    def reorder_tile(self, from_id: str, to_id: str) -> bool:
        if from_id == to_id or from_id not in self.active_tiles or to_id not in self.active_tiles:
            return False
        src_idx = self.active_tiles.index(from_id)
        dst_idx = self.active_tiles.index(to_id)
        item = self.active_tiles.pop(src_idx)
        self.active_tiles.insert(dst_idx, item)
        self.selected_edit_tile = from_id
        self._persist_tiles()
        self.sync()
        return True

    def move_tile(self, tile_id: str, delta: int) -> bool:
        if tile_id not in self.active_tiles or not isinstance(delta, int) or delta == 0:
            return False
        idx = self.active_tiles.index(tile_id)
        dst = max(0, min(len(self.active_tiles) - 1, idx + delta))
        if dst == idx:
            return False
        item = self.active_tiles.pop(idx)
        self.active_tiles.insert(dst, item)
        self.selected_edit_tile = tile_id
        self._persist_tiles()
        self.sync()
        return True

    def reset_tiles(self) -> None:
        self.active_tiles = list(DEFAULT_TILES)
        self.selected_edit_tile = ''
        self._persist_tiles()
        self._has_saved_tiles = False
        self.sync()

    # ------------------------------------------------------------------
    # Event dispatch from AppKit
    # ------------------------------------------------------------------

    def dispatch_native(self, message: dict) -> None:
        if not self.is_open() or message.get('serial') != self.serial:
            return
        action = message.get('action')
        if action == 'dismiss':
            self.native_output = None
            self.view = 'main'
            self.forward_view = ''
            self.selected_edit_tile = ''
            layers = self._layers()
            if layers is not None:
                layers.panel.redraw()
            return
        if action == 'setView':
            target = str(message.get('view') or 'main')
            self.open_subarea(target)
            return
        if action == 'back':
            self.open_subarea('main')
            return
        if action == 'forward':
            if self.view == 'main' and self.forward_view:
                self.open_subarea(self.forward_view)
            return
        if action == 'openSettings':
            page = message.get('page')
            self.hide()
            if page is not None and page != '':
                self.settings.show(page)
            else:
                self.settings.show()
            return
        if action == 'toggleTile':
            self._toggle_tile(str(message.get('id') or ''))
            return
        if action == 'activateTile':
            self._activate_tile(str(message.get('id') or ''))
            return
        if action == 'selectEditTile':
            tid = str(message.get('id') or '')
            self.selected_edit_tile = tid if tid in self.active_tiles else ''
            self.sync()
            return
        if action == 'addTile':
            self.add_tile(str(message.get('id') or ''))
            return
        if action == 'removeTile':
            tid = str(message.get('id') or self.selected_edit_tile or '')
            self.remove_tile(tid)
            return
        if action == 'reorderTile':
            self.reorder_tile(str(message.get('fromId') or ''), str(message.get('toId') or ''))
            return
        if action == 'moveTile':
            delta = message.get('delta')
            if type(delta) is int:
                self.move_tile(str(message.get('id') or self.selected_edit_tile or ''), delta)
            return
        if action == 'resetTiles':
            self.reset_tiles()
            return
        if action == 'toggleDark':
            self._toggle_tile('dark_theme')
            return
        if action == 'brightness':
            pc = getattr(self.settings, 'power_controls', None)
            val = message.get('value')
            dev = message.get('device') or self._power_state().get('device', '')
            if pc is not None and type(val) is int and 1 <= val <= 100:
                pc.change(dev, val)
            return
        if action in ('volume', 'mute', 'mediaDevice'):
            kind = str(message.get('kindKey') or message.get('mediaKind') or 'sink')
            device = str(message.get('device') or '')
            group = (getattr(self.settings, 'data', {}) or {}).get(kind) or {}
            if action == 'mediaDevice' and kind in ('sink', 'source', 'webcam'):
                if any(d.get('id') == device and d.get('available', True) for d in group.get('devices', ())):
                    self.settings.set_media_device(kind, device)
                self.sync()
                return
            sel = group.get('selected') or {}
            if kind in ('sink', 'source') and device and device == sel.get('id') and sel.get('available', True):
                val = message.get('value')
                max_vol = media.max_volume_for_kind(kind)
                if action == 'volume' and type(val) is int and 0 <= val <= max_vol:
                    self.settings.set_media_volume(kind, val)
                elif action == 'mute' and type(val) is bool:
                    self.settings.set_media_mute(kind, val)
                self.sync()
            return
        if action == 'toggleCaptions':
            self._toggle_tile('captions')
            return
        if action == 'nowPlaying':
            self.hide()
            media_keys = getattr(self._desktop(), 'media_keys', None)
            if media_keys is not None and getattr(media_keys, 'playing', None) is not None:
                media_keys.playing.show()
            return
        if action == 'sessionAction':
            target = str(message.get('target') or '')
            if target == 'powerSettings':
                self.hide()
                self.settings.show('power')
                return
            if target == 'lock':
                self.hide()
                self.settings.lock()
                return
            desktop = self._desktop()
            leaving = getattr(desktop, 'leaving', None) if desktop is not None else None
            if leaving is None:
                return
            if target == 'logout':
                self.hide()
                leaving.request(leaving.logout_action)
            elif target in ('suspend', 'restart', 'shutdown'):
                self.hide()
                leaving.request(target)
            return
        if action == 'modesAction':
            sub = str(message.get('sub') or '')
            notices = self._notifications()
            focus = self._focus_controller()
            if sub == 'dnd' and notices is not None:
                notices.set_preference('dnd', bool(message.get('value')))
            elif sub == 'quietFor' and notices is not None:
                secs = message.get('seconds')
                if type(secs) is int and 0 < secs <= 86400:
                    try:
                        notices.quiet_for(secs)
                    except ValueError:
                        pass
            elif sub == 'focusStart' and focus is not None:
                mins = message.get('minutes')
                if type(mins) is int and 1 <= mins <= 240:
                    try:
                        focus.start(duration_minutes=mins, quiet=True)
                    except Exception:
                        pass
            elif sub == 'focusExtend' and focus is not None:
                try:
                    focus.extend(15)
                except Exception:
                    pass
            elif sub == 'focusStop' and focus is not None:
                try:
                    focus.stop()
                except Exception:
                    pass
            self.sync()
            return
        if action == 'privacyAction':
            sub = str(message.get('sub') or '')
            priv = self._privacy_controller()
            if sub == 'toggleMicMute' and priv is not None:
                priv.toggle_mic_mute()
            elif sub == 'stopSharing' and priv is not None:
                priv.stop_sharing()
            elif sub == 'openSettings':
                self.hide()
                self.settings.show('sound')
                return
            self.sync()
            return
        if action == 'keyboardAction':
            sub = str(message.get('sub') or '')
            osk = getattr(self._desktop(), 'osk', None)
            if sub == 'toggleOsk' and osk is not None:
                osk.toggle()
                self.sync()
                return
            if sub == 'toggleModifiers' and osk is not None:
                osk.dispatch_native({'kind': 'oskToggleModifiers'})
                self.sync()
                return
            if sub == 'toggleFloating' and osk is not None:
                osk.dispatch_native({'kind': 'oskSetFloat', 'floating': not bool(osk.prefs.get('floating'))})
                self.sync()
                return
            if sub == 'toggleDictation':
                self._toggle_tile('dictation')
                return
            if sub == 'openSettings':
                self.hide()
                self.settings.show('keyboard')
                return
        if action == 'networkAction':
            net_ctrl = getattr(self.settings, 'network_controls', None)
            if net_ctrl is None:
                return
            sub = str(message.get('sub') or '')
            if sub == 'wifiPower':
                net_ctrl.set_wifi_powered(bool(message.get('enabled')))
            elif sub == 'connectWifi':
                ssid = str(message.get('ssid') or '')
                bssid = str(message.get('bssid') or '')
                nets = net_ctrl.popover_state().get('networks') or []
                entry = next(
                    (n for n in nets if (bssid and n.get('bssid') == bssid) or n.get('ssid') == ssid),
                    None,
                )
                if entry is not None:
                    pw = message.get('password')
                    net_ctrl.connect_wifi(entry, password=pw if isinstance(pw, str) and pw else None)
            elif sub == 'toggleHotspot':
                net_ctrl.toggle_phone_hotspot(message.get('deviceId'), bool(message.get('connect')))
            elif sub == 'toggleVpn':
                net_ctrl.toggle_vpn(message.get('uuid'), bool(message.get('active')))
            self.sync()
            return
        if action == 'bluetoothAction':
            bt_ctrl = getattr(self.settings, 'bluetooth_controls', None)
            if bt_ctrl is None:
                return
            sub = str(message.get('sub') or '')
            if sub == 'power':
                bt_ctrl.set_powered(bool(message.get('enabled')))
            elif sub == 'connect':
                bt_ctrl.connect_device(message.get('path'))
            elif sub == 'disconnect':
                bt_ctrl.disconnect_device(message.get('path'))
            self.sync()
            return
        if action == 'castAction':
            cast_ctrl = getattr(self.settings, 'casting_controls', None)
            svc = self._casting_service()
            if getattr(cast_ctrl, '_is_casting_controls', False) is not True:
                return
            sub = str(message.get('sub') or '')
            if sub == 'setMode':
                mode = str(message.get('mode') or '')
                if mode in ('screen', 'window', 'audio'):
                    cast_ctrl.source_mode = mode
                    if svc is not None:
                        svc.set_preference('defaultSource', mode)
            elif sub == 'toggleAudio':
                cast_ctrl.include_audio = bool(message.get('enabled'))
                if svc is not None:
                    svc.set_preference('includeAudio', cast_ctrl.include_audio)
            elif sub == 'cycleOutput':
                cast_ctrl._refresh_sources()
                if len(cast_ctrl._outputs) > 1:
                    idx = cast_ctrl._outputs.index(cast_ctrl.selected_output) if cast_ctrl.selected_output in cast_ctrl._outputs else 0
                    cast_ctrl.selected_output = cast_ctrl._outputs[(idx + 1) % len(cast_ctrl._outputs)]
            elif sub == 'cast' and svc is not None:
                target_id = str(message.get('targetId') or '')
                svc.start_screen_cast(
                    target_id,
                    source_mode=cast_ctrl.source_mode,
                    output_name=cast_ctrl.selected_output or str(self.native_output or ''),
                    include_audio=cast_ctrl.include_audio,
                )
            elif sub == 'stop' and svc is not None:
                svc.stop()
            elif sub == 'mediaPlayPause' and svc is not None:
                svc.media_control('toggle')
            elif sub == 'scan' and svc is not None:
                svc.scan(timeout=1.2)
            self.sync()
            return
        if action == 'powerAction':
            pc = getattr(self.settings, 'power_controls', None)
            if pc is None:
                return
            sub = str(message.get('sub') or '')
            if sub == 'stayAwake':
                pc.set_stay_awake(message.get('mode'), message.get('duration'))
            elif sub == 'profile':
                pc.change_profile(message.get('profile'))
            elif sub == 'batterySaver':
                if message.get('enabled') in (0, 1, False, True):
                    pc.set_battery_saver(bool(message.get('enabled')))
            elif sub == 'brightness':
                pc.change(message.get('device') or self._power_state().get('device', ''), message.get('value'))
            elif sub == 'kbdBrightness':
                pc.change_kbd_brightness(message.get('value'))
            self.sync()
            return
        if action == 'stylusAction':
            sub = str(message.get('sub') or '')
            desktop = self._desktop()
            if sub == 'newNote':
                self.hide()
                if desktop is not None and hasattr(desktop, 'open'):
                    desktop.open('Notes')
                return
            if sub == 'capture':
                self.hide()
                cap = getattr(desktop, 'capture', None) if desktop is not None else None
                if cap is not None and hasattr(cap, 'on_trigger'):
                    cap.on_trigger()
                return
            inputs = getattr(self.settings, 'inputs', None)
            if inputs is not None and hasattr(inputs, 'change'):
                if sub == 'palmRejection':
                    inputs.change('stylus.palmRejection', 1 if message.get('enabled') else 0)
                elif sub == 'pressure':
                    val = message.get('value')
                    if type(val) is int and 0 <= val <= 2:
                        inputs.change('stylus.pressure', val)
                if getattr(self.settings, 'channel', None):
                    self.settings.publish()
            self.sync()
            return
