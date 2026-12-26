# SPDX-License-Identifier: GPL-2.0-or-later
"""Quick Settings desktop widget plugin for LumenStep."""
from __future__ import annotations

from typing import Any


SOURCE_TYPES: tuple[str, ...] = ('system.quick_settings',)
ACTION_PREFIXES: tuple[str, ...] = ('quick_settings.',)
PRIVATE_SOURCE: bool = False

REFRESH_POLICY: dict[str, Any] = {
    'mode': 'event',
}

READS: dict[str, str] = {
    'system.quick_settings': (
        'Tracks user-selected quick toggle states and Settings panel shortcut history in widget state.'
    ),
}
WAKES: dict[str, str] = {
    'system.quick_settings': 'Event-driven only; zero background timers or polling.',
}

TOGGLE_KEYS: tuple[str, ...] = ('internet', 'hotspot', 'vpn', 'data_saver', 'notifications')
NETWORK_KEYS: tuple[str, ...] = ('internet', 'hotspot', 'vpn', 'data_saver')

DEFAULT_TOGGLES: dict[str, bool] = {
    'internet': True,
    'hotspot': False,
    'vpn': True,
    'data_saver': False,
    'notifications': True,
}

TOGGLE_LABELS: dict[str, str] = {
    'internet': 'Internet',
    'hotspot': 'Hotspot',
    'vpn': 'VPN',
    'data_saver': 'Data Saver',
    'notifications': 'Notifications',
}

VALID_PANELS: dict[str, str] = {
    'data_usage': 'Data Usage',
    'display': 'Display & Touch',
    'apps': 'App Info',
}

DEFAULT_DATA_USED_GB = 12.4
DEFAULT_DATA_LIMIT_GB = 20.0


def _current_toggles(state: dict[str, Any]) -> dict[str, bool]:
    raw = state.get('toggles') if isinstance(state, dict) else None
    out = dict(DEFAULT_TOGGLES)
    if isinstance(raw, dict):
        for key in TOGGLE_KEYS:
            if key in raw:
                out[key] = bool(raw[key])
    return out


def _data_usage(settings: dict[str, Any], state: dict[str, Any]) -> tuple[float, float, int]:
    raw_limit = settings.get('data_limit_gb') if isinstance(settings, dict) else None
    try:
        limit_gb = max(1.0, float(raw_limit if raw_limit not in (None, '') else DEFAULT_DATA_LIMIT_GB))
    except (TypeError, ValueError):
        limit_gb = DEFAULT_DATA_LIMIT_GB

    raw_used = state.get('data_used_gb') if isinstance(state, dict) else None
    try:
        used_gb = max(0.0, float(DEFAULT_DATA_USED_GB if raw_used is None else raw_used))
    except (TypeError, ValueError):
        used_gb = DEFAULT_DATA_USED_GB

    pct = min(100, int(round((used_gb / limit_gb) * 100.0)))
    return (round(used_gb, 1), round(limit_gb, 1), pct)


def _format_gb(val: float) -> str:
    return f'{int(val)}' if val.is_integer() else f'{val:.1f}'


def _is_preview_state(broker: Any, state: dict[str, Any]) -> bool:
    if broker is None:
        return True
    preview_map = getattr(broker, '_catalog_preview_state', None)
    if isinstance(preview_map, dict) and any(v is state for v in preview_map.values()):
        return True
    return False


def _maybe_launch_panel(broker: Any, state: dict[str, Any], panel: str) -> bool:
    if _is_preview_state(broker, state):
        return False
    if not bool(getattr(broker, 'personal', False)):
        return False
    if getattr(broker, 'desktop', None) is None:
        return False
    launcher = getattr(broker, '_launch_desktop_target', None)
    if not callable(launcher):
        return False
    try:
        launcher('Settings', [panel])
        return True
    except OSError:
        return False


def refresh_policy(settings: dict[str, Any], state: dict[str, Any]) -> dict[str, Any]:
    return {
        'mode': 'event',
        'effective_mode': 'event',
    }


def resolve(broker: Any, settings: dict[str, Any], state: dict[str, Any]) -> dict[str, Any]:
    eff_settings = settings if isinstance(settings, dict) else {}
    eff_state = state if isinstance(state, dict) else {}
    toggles = _current_toggles(eff_state)

    net_link = str(eff_settings.get('default_network') or 'Wi-Fi').strip()
    if net_link not in ('Wi-Fi', 'Ethernet'):
        net_link = 'Wi-Fi'

    active_names = [TOGGLE_LABELS[k] for k in TOGGLE_KEYS if toggles[k]]
    active_count = len(active_names)
    net_active = sum(1 for k in NETWORK_KEYS if toggles[k])

    used_gb, limit_gb, pct = _data_usage(eff_settings, eff_state)
    used_s = _format_gb(used_gb)
    limit_s = _format_gb(limit_gb)

    if toggles['data_saver']:
        data_usage_short = f'Saver · {used_s}/{limit_s} GB'
        data_usage_label = f'Data Saver · {used_s} / {limit_s} GB'
        data_saver_detail = 'Limiting background'
        data_saver_status = 'Data Saver on · Limiting bg'
    else:
        data_usage_short = f'{used_s} / {limit_s} GB'
        data_usage_label = f'Data Usage · {used_s} / {limit_s} GB'
        data_saver_detail = 'Standard use'
        data_saver_status = 'Data Saver off · Standard'

    last_panel = str(eff_state.get('last_opened_panel') or '').strip()
    last_label = VALID_PANELS.get(last_panel, '')
    if last_label:
        shortcut_status = f'Last opened: {last_label}'
        last_panel_status = f'Last shortcut: {last_label}'
    else:
        shortcut_status = 'Jump to System Settings'
        last_panel_status = 'No shortcut opened yet'

    internet_on = toggles['internet']
    hotspot_on = toggles['hotspot']
    vpn_on = toggles['vpn']
    data_saver_on = toggles['data_saver']
    notifications_on = toggles['notifications']

    active_summary = f'{active_count} of {len(TOGGLE_KEYS)} active'
    active_summary_long = (
        f'{active_summary} · ' + ', '.join(active_names[:3]) + (f' +{active_count - 3}' if active_count > 3 else '')
        if active_names else 'All toggles off'
    )

    hotspot_vpn_detail = (
        'Both on' if hotspot_on and vpn_on
        else 'Hotspot on' if hotspot_on
        else 'VPN on' if vpn_on
        else 'Off'
    )

    return {
        'active_summary': active_summary,
        'active_summary_long': active_summary_long,
        'network_summary': f'{net_active} of {len(NETWORK_KEYS)} network on · {net_link if internet_on else "Offline"}',
        'device_summary': f'Notifications {"on" if notifications_on else "off"} · Data Saver {"on" if data_saver_on else "off"}',
        'shortcut_status': shortcut_status,
        'last_panel_status': last_panel_status,
        'internet_on': internet_on,
        'hotspot_on': hotspot_on,
        'vpn_on': vpn_on,
        'data_saver_on': data_saver_on,
        'notifications_on': notifications_on,
        'internet_detail': f'{net_link} connected' if internet_on else 'Offline',
        'hotspot_detail': 'Sharing' if hotspot_on else 'Off',
        'vpn_detail': 'Protected' if vpn_on else 'Disconnected',
        'data_saver_detail': data_saver_detail,
        'notifications_detail': 'Alerts allowed' if notifications_on else 'Muted',
        'data_used_gb': used_gb,
        'data_limit_gb': limit_gb,
        'data_usage_short': data_usage_short,
        'data_usage_label': data_usage_label,
        'data_usage_line': f'Data: {used_s} / {limit_s} GB ({pct}%)',
        'data_saver_status': data_saver_status,
        'status_rows': [
            {'title': 'Internet', 'detail': f'{net_link} on' if internet_on else 'Offline', 'icon': 'bolt'},
            {'title': 'Hotspot & VPN', 'detail': hotspot_vpn_detail, 'icon': 'check'},
            {'title': 'Notifications', 'detail': 'Allowed' if notifications_on else 'Muted', 'icon': 'sparkle'},
        ],
    }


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
    payload = args if isinstance(args, dict) else {}

    if action == 'quick_settings.toggle':
        key = str(payload.get('key') or '').strip().lower()
        if key not in TOGGLE_KEYS:
            return {'ok': False, 'error': f'Unknown toggle key: {key!r}.'}
        toggles = _current_toggles(state)
        if 'value' in payload and isinstance(payload['value'], bool):
            new_val = payload['value']
        else:
            new_val = not toggles[key]
        toggles[key] = new_val
        state['toggles'] = toggles
        active_count = sum(1 for k in TOGGLE_KEYS if toggles[k])
        return {
            'ok': True,
            'key': key,
            'enabled': new_val,
            'active_count': active_count,
            'total_count': len(TOGGLE_KEYS),
        }

    if action == 'quick_settings.open_panel':
        panel = str(payload.get('panel') or '').strip().lower()
        if panel not in VALID_PANELS:
            return {'ok': False, 'error': f'Unknown settings panel: {panel!r}.'}
        state['last_opened_panel'] = panel
        launched = _maybe_launch_panel(broker, state, panel)
        return {
            'ok': True,
            'panel': panel,
            'panel_label': VALID_PANELS[panel],
            'launched': launched,
        }

    if action == 'quick_settings.reset':
        state['toggles'] = dict(DEFAULT_TOGGLES)
        state['last_opened_panel'] = ''
        return {
            'ok': True,
            'toggles': dict(DEFAULT_TOGGLES),
            'active_count': sum(1 for v in DEFAULT_TOGGLES.values() if v),
        }

    return None
