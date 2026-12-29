# SPDX-License-Identifier: GPL-2.0-or-later
"""Batteries widget plugin for LumenStep Desktop Widgets."""
from __future__ import annotations

from pathlib import Path
import re
import time
from typing import Any


SOURCE_TYPES: tuple[str, ...] = ('power.batteries',)
ACTION_PREFIXES: tuple[str, ...] = ('batteries.',)
PRIVATE_SOURCE: bool = False

POLLED_SECONDS_MIN = 15
POLL_REST_SECONDS = 60
POLL_REST_COALESCE = 30
POLL_ALERT_SECONDS = 30
POLL_ALERT_COALESCE = 15

REFRESH_POLICY: dict[str, Any] = {
    'mode': 'adaptive',
    'base': 'event',
    'active': 'polled',
    'interval_seconds': POLL_ALERT_SECONDS,
    'coalesce_seconds': POLL_ALERT_COALESCE,
}

READS: dict[str, str] = {
    'power.batteries': 'Reads host and peripheral battery levels from /sys/class/power_supply offline.',
}
WAKES: dict[str, str] = {
    'power.batteries': 'Event-driven at rest (0 idle timers); coalesced 30s poll only while a low-power alert is active.',
}

THRESHOLDS: tuple[int, ...] = (15, 20, 25)
DEFAULT_THRESHOLD = 20
POWER_SUPPLY_DIR = Path('/sys/class/power_supply')
MAX_SLOTS = 4

MOCK_DEVICES: tuple[dict[str, Any], ...] = (
    {
        'id': 'mock-host',
        'name': 'Laptop',
        'kind': 'host',
        'capacity': 82,
        'status': 'Charging',
        'charging': True,
        'full': False,
    },
    {
        'id': 'mock-headphones',
        'name': 'Headphones',
        'kind': 'peripheral',
        'capacity': 18,
        'status': 'Discharging',
        'charging': False,
        'full': False,
    },
    {
        'id': 'mock-mouse',
        'name': 'Mouse',
        'kind': 'peripheral',
        'capacity': 64,
        'status': 'Discharging',
        'charging': False,
        'full': False,
    },
    {
        'id': 'mock-trackpad',
        'name': 'Trackpad',
        'kind': 'peripheral',
        'capacity': 100,
        'status': 'Full',
        'charging': False,
        'full': True,
    },
)

_PERIPHERAL_TOKENS = (
    'hid', 'bluetooth', 'bt', 'mouse', 'keyboard', 'kbd', 'head', 'buds',
    'airpod', 'trackpad', 'touchpad', 'controller', 'wacom', 'sony', 'xbox',
    'dualshock', 'dualsense', 'gamepad', 'magic', 'logi', 'stylus', 'pen',
)
_HEX_MAC_RE = re.compile(r'^[0-9a-f]{2}(?:[:-][0-9a-f]{2}){5}$', re.IGNORECASE)


def _is_preview(broker: Any, state: dict[str, Any]) -> bool:
    if broker is None:
        return True
    if bool(state.get('_preview')):
        return True
    if bool(getattr(broker, 'is_preview', False)):
        return True
    preview_map = getattr(broker, '_catalog_preview_state', None)
    if isinstance(preview_map, dict) and any(v is state for v in preview_map.values()):
        return True
    return False


def _alerts_enabled(settings: dict[str, Any], state: dict[str, Any]) -> bool:
    if 'alerts_enabled' in state:
        return bool(state['alerts_enabled'])
    return str(settings.get('alerts_enabled') or 'on').strip().lower() != 'off'


def _hide_full(settings: dict[str, Any], state: dict[str, Any]) -> bool:
    if 'hide_full' in state:
        return bool(state['hide_full'])
    return str(settings.get('hide_full') or 'off').strip().lower() == 'on'


def _low_threshold(settings: dict[str, Any], state: dict[str, Any]) -> int:
    raw = state.get('low_threshold') if 'low_threshold' in state else settings.get('low_threshold', DEFAULT_THRESHOLD)
    try:
        val = int(raw)
    except (TypeError, ValueError):
        return DEFAULT_THRESHOLD
    return val if val in THRESHOLDS else DEFAULT_THRESHOLD


def _read_sysfs_text(path: Path, limit: int = 128) -> str | None:
    try:
        raw = path.read_text(encoding='utf-8', errors='replace')
    except OSError:
        return None
    text = raw[:limit].strip()
    return text if text else None


def _read_sysfs_int(path: Path) -> int | None:
    text = _read_sysfs_text(path)
    if text is None:
        return None
    try:
        return int(text)
    except ValueError:
        return None


def _is_stylus_supply(entry: Path, model_name: str | None, scope: str) -> bool:
    low = entry.name.lower()
    if low.startswith(('wacom_battery', 'usi')) or any(tok in low for tok in ('stylus', 'wacom', 'pen')):
        return True
    if model_name and any(tok in model_name.lower() for tok in ('stylus', 'wacom', 'pen', 'usi')):
        return True
    if low.startswith('hid-0018:') and scope == 'device':
        return True
    dev_dir = entry / 'device'
    for pattern in ('input/input*/name', '*/input/input*/name'):
        try:
            for nm_path in dev_dir.glob(pattern):
                nm = (_read_sysfs_text(nm_path) or '').lower()
                if any(tok in nm for tok in ('stylus', 'pen', 'wacom', 'usi')):
                    return True
        except OSError:
            pass
    return False


def _humanize_device_name(entry_name: str, model_name: str | None, is_host: bool, host_index: int, *, force_stylus: bool = False) -> str:
    if force_stylus:
        if model_name and not _HEX_MAC_RE.match(model_name):
            cleaned = re.sub(r'\b(?:[0-9a-f]{4}:)?[0-9a-f]{4}:[0-9a-f]{4}(?:\.[0-9a-f]+)?\b', '', model_name, flags=re.IGNORECASE)
            cleaned = re.sub(r'^(?:i2c-)?(?:elan|wacf|wcom|gdix|rayd|atml|nvtk|g2tp|goog)[0-9a-f]{3,4}(?::\d{2})?\b', '', cleaned, flags=re.IGNORECASE)
            cleaned = re.sub(r'\s+', ' ', cleaned).strip(' -:_')
            if cleaned and not cleaned.lower().startswith(('0000:', 'acpi', 'hid')):
                return cleaned[:20]
        return 'Stylus'
    if model_name and not _HEX_MAC_RE.match(model_name):
        cleaned = re.sub(r'\s+', ' ', model_name).strip()
        if cleaned and not cleaned.lower().startswith(('0000:', 'acpi')) and not re.match(r'^(?:elan|wacf|wcom|gdix)[0-9a-f]{3,4}:', cleaned, re.IGNORECASE):
            return cleaned[:20]

    low = entry_name.lower()
    if is_host:
        return 'Laptop' if host_index == 0 else f'Battery {host_index + 1}'
    if any(tok in low for tok in ('headphone', 'headset', 'buds', 'airpod')):
        return 'Headphones'
    if 'trackpad' in low or 'touchpad' in low:
        return 'Trackpad'
    if 'mouse' in low or 'mx_' in low:
        return 'Mouse'
    if 'keyboard' in low or 'kbd' in low:
        return 'Keyboard'
    if any(tok in low for tok in ('controller', 'dualshock', 'dualsense', 'xbox', 'gamepad')):
        return 'Controller'
    if any(tok in low for tok in ('stylus', 'wacom', 'pen')):
        return 'Stylus'

    pretty = re.sub(r'[_-]+', ' ', entry_name).strip()
    pretty = re.sub(r'\b[0-9a-f]{2}(?::[0-9a-f]{2}){2,}\b', '', pretty, flags=re.IGNORECASE).strip()
    if pretty.lower().startswith('hidpp battery'):
        return 'Wireless Device'
    if pretty.lower().startswith('hid '):
        return 'Peripheral'
    return (pretty.title() if pretty else 'Device')[:20]


def _read_capacity(entry: Path) -> int | None:
    cap = _read_sysfs_int(entry / 'capacity')
    if cap is not None:
        return max(0, min(100, cap))
    for now_key, full_key in (('energy_now', 'energy_full'), ('charge_now', 'charge_full')):
        now_v = _read_sysfs_int(entry / now_key)
        full_v = _read_sysfs_int(entry / full_key)
        if now_v is not None and full_v is not None and full_v > 0:
            return max(0, min(100, int(round((now_v / full_v) * 100.0))))
    return None


def read_power_supply_devices(root: Path | None = None) -> list[dict[str, Any]]:
    """Parse Linux /sys/class/power_supply entries into normalized battery dicts."""
    base = root if root is not None else POWER_SUPPLY_DIR
    try:
        entries = sorted(base.iterdir(), key=lambda p: p.name.lower())
    except OSError:
        return []

    hosts: list[dict[str, Any]] = []
    peripherals: list[dict[str, Any]] = []

    for entry in entries:
        try:
            if not entry.is_dir():
                continue
        except OSError:
            continue

        present = _read_sysfs_text(entry / 'present')
        if present == '0':
            continue

        supply_type = (_read_sysfs_text(entry / 'type') or '').lower()
        if supply_type and supply_type != 'battery':
            continue

        cap = _read_capacity(entry)
        if cap is None:
            continue

        name_low = entry.name.lower()
        scope = (_read_sysfs_text(entry / 'scope') or '').lower()
        if not supply_type and not name_low.startswith(('bat', 'cmb')) and not any(tok in name_low for tok in _PERIPHERAL_TOKENS):
            continue

        is_peripheral = scope == 'device' or (
            scope != 'system' and any(tok in name_low for tok in _PERIPHERAL_TOKENS)
        )
        is_host = (scope == 'system') or (not is_peripheral and name_low.startswith(('bat', 'cmb')))
        if not is_host:
            is_peripheral = True

        raw_status = _read_sysfs_text(entry / 'status') or 'Unknown'
        status_low = raw_status.lower()
        charging = status_low == 'charging'
        full = (status_low == 'full') or (cap >= 100 and not charging)
        status = 'Charging' if charging else ('Full' if full else ('Discharging' if status_low == 'discharging' else raw_status[:14]))

        model_name = _read_sysfs_text(entry / 'model_name')
        is_stylus = (not is_host) and _is_stylus_supply(entry, model_name, scope)
        friendly = _humanize_device_name(entry.name, model_name, is_host, len(hosts), force_stylus=is_stylus)
        dev = {
            'id': entry.name[:32],
            'name': friendly,
            'kind': 'host' if is_host else 'peripheral',
            'capacity': cap,
            'status': status,
            'charging': charging,
            'full': full,
        }
        if is_host:
            hosts.append(dev)
        else:
            peripherals.append(dev)

    peripherals.sort(key=lambda d: (d['capacity'], d['name'].lower()))
    return (hosts + peripherals)[:MAX_SLOTS]


def _load_devices(broker: Any, state: dict[str, Any]) -> tuple[list[dict[str, Any]], bool]:
    """Return (devices, is_live). Preview never touches disk."""
    if not _is_preview(broker, state):
        live = read_power_supply_devices()
        if live:
            return (live, True)
    return ([dict(d) for d in MOCK_DEVICES], False)


def _low_devices(devices: list[dict[str, Any]], threshold: int) -> list[dict[str, Any]]:
    return [d for d in devices if not d['charging'] and d['capacity'] <= threshold]


def _short_device_label(name: str) -> str:
    low = name.lower()
    if low.startswith('headphone') or low.startswith('headset'):
        return 'HP'
    if low.startswith('trackpad') or low.startswith('touchpad'):
        return 'Pad'
    if low.startswith('keyboard'):
        return 'Kbd'
    if low.startswith('controller'):
        return 'Ctrl'
    return name[:6]


def refresh_policy(settings: dict[str, Any], state: dict[str, Any]) -> dict[str, Any]:
    alert_active = _alerts_enabled(settings, state) and bool(state.get('low_power_alert_active', False))
    if alert_active:
        iv = max(POLLED_SECONDS_MIN, POLL_ALERT_SECONDS)
        coal = max(1, min(iv, POLL_ALERT_COALESCE))
        return {
            'mode': 'adaptive',
            'base': 'event',
            'active': 'polled',
            'interval_seconds': iv,
            'coalesce_seconds': coal,
            'effective_mode': 'polled',
        }
    return {
        'mode': 'adaptive',
        'base': 'event',
        'active': 'polled',
        'effective_mode': 'event',
    }


def _slot_fields(prefix: str, dev: dict[str, Any] | None, threshold: int, alerts_on: bool) -> dict[str, Any]:
    if dev is None:
        return {
            f'{prefix}_visible': False,
            f'{prefix}_name': '',
            f'{prefix}_pct': 0,
            f'{prefix}_sublabel': '',
            f'{prefix}_charging': False,
            f'{prefix}_show_normal': False,
            f'{prefix}_show_charging': False,
            f'{prefix}_show_low': False,
            f'{prefix}_show_ok': False,
        }
    cap = int(dev['capacity'])
    charging = bool(dev['charging'])
    full = bool(dev['full'])
    is_low = alerts_on and not charging and cap <= threshold
    if is_low:
        sublabel = 'Low battery'
    elif charging:
        sublabel = 'Charging'
    elif full:
        sublabel = 'Full'
    else:
        sublabel = str(dev['status'] or 'On battery')[:14]

    return {
        f'{prefix}_visible': True,
        f'{prefix}_name': str(dev['name'])[:20],
        f'{prefix}_pct': cap,
        f'{prefix}_sublabel': sublabel,
        f'{prefix}_charging': charging,
        f'{prefix}_show_normal': (not charging) and (not is_low),
        f'{prefix}_show_charging': charging and (not is_low),
        f'{prefix}_show_low': is_low,
        f'{prefix}_show_ok': not is_low,
    }


def resolve(broker: Any, settings: dict[str, Any], state: dict[str, Any]) -> dict[str, Any]:
    preview = _is_preview(broker, state)
    devices, is_live = _load_devices(broker, state)
    alerts_on = _alerts_enabled(settings, state)
    hide_full = _hide_full(settings, state)
    threshold = _low_threshold(settings, state)

    low_list = _low_devices(devices, threshold)
    alert_active = alerts_on and bool(low_list)
    if not preview:
        state['low_power_alert_active'] = alert_active

    visible = [
        d for d in devices
        if d['kind'] == 'host' or not (hide_full and d['full'])
    ]
    if not visible:
        visible = devices[:1]

    any_charging = any(d['charging'] for d in devices)
    charging_dev = next((d for d in devices if d['charging']), None)
    lowest_dev = min(devices, key=lambda d: d['capacity'])
    pol = refresh_policy(settings, {**state, 'low_power_alert_active': alert_active})
    pol_label = f"Poll {pol['interval_seconds']}s" if pol.get('effective_mode') == 'polled' else 'Event-driven'

    if alert_active:
        low_dev = min(low_list, key=lambda d: d['capacity'])
        alert_title = 'Low alert'
        alert_short = f"Low: {low_dev['capacity']}%"
        alert_banner = f"Low: {low_dev['name']} {low_dev['capacity']}% (≤ {threshold}%)"
        alerts_status = f"Alert active · {pol_label}"
    else:
        alert_title = ''
        alert_short = ''
        alert_banner = ''
        alerts_status = (
            f"All above {threshold}% · {pol_label}" if alerts_on else f"Alerts paused · {pol_label}"
        )

    if charging_dev is not None:
        status_title = 'Charging'
        status_banner = f"Charging · {charging_dev['name']} {charging_dev['capacity']}%"
    else:
        status_title = 'All healthy'
        status_banner = f"{len(visible)} {'device' if len(visible) == 1 else 'devices'} · All healthy"

    dev_count_txt = f"{len(visible)} {'device' if len(visible) == 1 else 'devices'}"
    header_parts = [dev_count_txt]
    if alert_active:
        header_parts.append(f'{len(low_list)} low')
    elif any_charging:
        header_parts.append('charging')
    elif hide_full and len(visible) < len(devices):
        header_parts.append('full hidden')

    device_rows: list[dict[str, str]] = []
    for dev in visible[:MAX_SLOTS]:
        is_low = alerts_on and not dev['charging'] and dev['capacity'] <= threshold
        suffix = 'Low' if is_low else ('Chg' if dev['charging'] else ('Full' if dev['full'] else ''))
        detail = f"{dev['capacity']}% {suffix}" if suffix else f"{dev['capacity']}%"
        icon = 'bolt' if (dev['charging'] or is_low) else 'check'
        device_rows.append({'title': str(dev['name']), 'detail': detail, 'icon': icon})

    source_summary = 'Live /sys/class/power_supply' if is_live else 'Sample peripherals · Offline'
    if state.get('refresh_count'):
        source_summary = f"{source_summary} · Updated"

    out: dict[str, Any] = {
        'any_charging': any_charging,
        'alert_active': alert_active,
        'banner_normal': not alert_active,
        'alert_title': alert_title,
        'alert_short': alert_short,
        'alert_banner': alert_banner,
        'status_title': status_title,
        'status_banner': status_banner,
        'header_status': ' · '.join(header_parts),
        'count_short': dev_count_txt,
        'lowest_label': f"{_short_device_label(lowest_dev['name'])} {lowest_dev['capacity']}%",
        'alerts_enabled': alerts_on,
        'hide_full': hide_full,
        'threshold_pct': threshold,
        'threshold_short': f'≤ {threshold}%',
        'threshold_label': f'Threshold: {threshold}%',
        'poll_badge': pol_label,
        'alerts_status': alerts_status,
        'alerts_detail': f'Alert when discharging at or below {threshold}%',
        'hide_full_detail': 'Keep host laptop visible; hide 100% peripherals',
        'source_summary': source_summary,
        'device_rows': device_rows,
    }
    for idx in range(MAX_SLOTS):
        dev = visible[idx] if idx < len(visible) else None
        out.update(_slot_fields(f'dev{idx + 1}', dev, threshold, alerts_on))
    return out


def on_action(
    broker: Any,
    action: str,
    args: dict[str, Any],
    settings: dict[str, Any],
    state: dict[str, Any],
    *,
    dropped_paths: list[str] | None = None,
    dropped_text: str | None = None,
) -> dict[str, Any] | None:
    if action == 'batteries.toggle_alerts':
        new_val = not _alerts_enabled(settings, state)
        state['alerts_enabled'] = new_val
        devices, _is_live = _load_devices(broker, state)
        threshold = _low_threshold(settings, state)
        active = new_val and bool(_low_devices(devices, threshold))
        state['low_power_alert_active'] = active
        return {'ok': True, 'alerts_enabled': new_val, 'low_power_alert_active': active}

    if action == 'batteries.cycle_threshold':
        cur = _low_threshold(settings, state)
        nxt = THRESHOLDS[(THRESHOLDS.index(cur) + 1) % len(THRESHOLDS)]
        state['low_threshold'] = nxt
        devices, _is_live = _load_devices(broker, state)
        active = _alerts_enabled(settings, state) and bool(_low_devices(devices, nxt))
        state['low_power_alert_active'] = active
        return {'ok': True, 'low_threshold': nxt, 'low_power_alert_active': active}

    if action == 'batteries.toggle_hide_full':
        new_val = not _hide_full(settings, state)
        state['hide_full'] = new_val
        return {'ok': True, 'hide_full': new_val}

    if action == 'batteries.refresh':
        devices, is_live = _load_devices(broker, state)
        threshold = _low_threshold(settings, state)
        active = _alerts_enabled(settings, state) and bool(_low_devices(devices, threshold))
        state['low_power_alert_active'] = active
        state['last_refresh_ts'] = time.time()
        state['refresh_count'] = int(state.get('refresh_count') or 0) + 1
        return {
            'ok': True,
            'device_count': len(devices),
            'source': 'sysfs' if is_live else 'fallback',
            'low_power_alert_active': active,
        }

    return None
