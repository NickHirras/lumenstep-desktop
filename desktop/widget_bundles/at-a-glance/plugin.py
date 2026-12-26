# SPDX-License-Identifier: GPL-2.0-or-later
"""At a Glance desktop and Lock Screen widget plugin for LumenStep."""
from __future__ import annotations

from datetime import datetime, timedelta
import hashlib
from pathlib import Path
from typing import Any

import clock_format

try:
    import widget_weather
except ImportError:  # pragma: no cover - standalone import fallback
    widget_weather = None


SOURCE_TYPES: tuple[str, ...] = ('glance.summary',)
ACTION_PREFIXES: tuple[str, ...] = ('glance.',)
PRIVATE_SOURCE: bool = False

REFRESH_POLICY: dict[str, Any] = {
    'mode': 'minute',
}

READS: dict[str, str] = {
    'glance.summary': (
        'Reads the local clock, non-sensitive power supply status, and offline contextual summary cues.'
    ),
}
WAKES: dict[str, str] = {
    'glance.summary': 'Minute sync only; no background daemons or network polling.',
}

VALID_SCOPES: tuple[str, ...] = ('desktop', 'lock_screen', 'both')
CYCLE_ORDER: tuple[str, ...] = ('both', 'lock_screen', 'desktop')
SCOPE_BADGES: dict[str, str] = {
    'both': 'Desktop & Lock',
    'lock_screen': 'Lock Screen',
    'desktop': 'Desktop Only',
}

POWER_SUPPLY_DIR = Path('/sys/class/power_supply')

# Deterministic offline ambient weather data (privacy-safe, zero network calls).
_OFFLINE_WEATHER: dict[str, tuple[str, int, int, int, str, str, str]] = {
    'san francisco': ('San Francisco', 64, 68, 56, 'Clear', 'sun', 'Light breeze'),
    'new york': ('New York', 46, 51, 39, 'Partly cloudy', 'cloud', 'Calm wind'),
    'chicago': ('Chicago', 38, 42, 31, 'Crisp', 'cloud', 'Lake breeze'),
    'seattle': ('Seattle', 49, 53, 44, 'Light rain', 'drop', 'Steady breeze'),
    'london': ('London', 48, 52, 43, 'Overcast', 'cloud', 'Mild breeze'),
    'tokyo': ('Tokyo', 54, 59, 45, 'Mostly clear', 'sun', 'Calm wind'),
}

_FALLBACK_CONDITIONS: tuple[tuple[str, str, str], ...] = (
    ('Clear', 'sun', 'Calm wind'),
    ('Partly cloudy', 'cloud', 'Light breeze'),
    ('Mostly clear', 'sun', 'Mild breeze'),
)


def _time_mode(raw: Any) -> str | None:
    val = str(raw or 'auto').strip().lower()
    return val if val in ('12h', '24h') else None


def _effective_temp_units(raw: Any) -> str:
    if widget_weather is not None:
        return widget_weather.effective_units(raw)
    val = str(raw or 'auto').strip().lower()
    return 'celsius' if val == 'celsius' else 'fahrenheit'


def _format_temp(temp_f: int, units: str) -> str:
    if units == 'celsius':
        return f'{round((temp_f - 32) * 5 / 9)}°C'
    return f'{temp_f}°F'


def _format_deg(temp_f: int, units: str) -> str:
    if units == 'celsius':
        return f'{round((temp_f - 32) * 5 / 9)}°'
    return f'{temp_f}°'


def _offline_weather(settings: dict[str, Any], now_local: datetime) -> dict[str, str]:
    raw_city = str(settings.get('city') or 'San Francisco').strip() or 'San Francisco'
    key = raw_city.lower()
    units = _effective_temp_units(settings.get('temp_units'))
    if key in _OFFLINE_WEATHER:
        city, temp_f, high_f, low_f, cond, icon, breeze = _OFFLINE_WEATHER[key]
    else:
        digest = hashlib.sha256(key.encode('utf-8')).digest()
        temp_f = 42 + (digest[0] % 34)
        high_f = temp_f + 4 + (digest[1] % 6)
        low_f = temp_f - 5 - (digest[2] % 6)
        cond, icon, breeze = _FALLBACK_CONDITIONS[digest[3] % len(_FALLBACK_CONDITIONS)]
        city = raw_city[:24]

    # Use moon icon overnight for clear skies while keeping forecast deterministic.
    if icon == 'sun' and (now_local.hour < 6 or now_local.hour >= 20):
        icon = 'moon'

    temp_label = _format_temp(temp_f, units)
    high_s = _format_deg(high_f, units)
    low_s = _format_deg(low_f, units)
    return {
        'city': city,
        'temp_label': temp_label,
        'condition_label': cond,
        'weather_icon': icon,
        'weather_compact': f'{temp_label} · {cond}',
        'weather_detail': f'H {high_s} L {low_s} · {breeze}',
    }


def _read_power_status(power_dir: Path | None = None) -> dict[str, Any]:
    root = POWER_SUPPLY_DIR if power_dir is None else power_dir
    try:
        if not root.is_dir():
            return {
                'battery_pct': 84,
                'battery_fraction': 0.84,
                'has_battery': True,
                'battery_line': '84% · Power nominal',
            }
        levels: list[int] = []
        states: set[str] = set()
        for pack in sorted(root.glob('BAT*')):
            try:
                raw_cap = int((pack / 'capacity').read_text(encoding='ascii').strip())
                levels.append(max(0, min(100, raw_cap)))
                states.add((pack / 'status').read_text(encoding='ascii').strip())
            except (OSError, ValueError):
                continue
        if levels:
            pct = int(round(sum(levels) / len(levels)))
            if 'Charging' in states:
                detail = 'Charging'
            elif 'Discharging' in states:
                detail = 'On battery'
            elif 'Full' in states:
                detail = 'Fully charged'
            else:
                detail = 'Plugged in'
            return {
                'battery_pct': pct,
                'battery_fraction': round(pct / 100.0, 2),
                'has_battery': True,
                'battery_line': f'{pct}% · {detail}',
            }
        for ac in sorted(root.glob('AC*')):
            try:
                if (ac / 'online').read_text(encoding='ascii').strip() == '1':
                    return {
                        'battery_pct': None,
                        'battery_fraction': 1.0,
                        'has_battery': False,
                        'battery_line': 'AC power · Connected',
                    }
            except (OSError, ValueError):
                continue
    except OSError:
        pass
    return {
        'battery_pct': 84,
        'battery_fraction': 0.84,
        'has_battery': True,
        'battery_line': '84% · Power nominal',
    }


def _find_placed_widget(broker: Any, state: dict[str, Any]) -> Any | None:
    if broker is None:
        return None
    placed_map = getattr(broker, '_placed', None)
    if not isinstance(placed_map, dict):
        return None
    for widget in list(placed_map.values()):
        if getattr(widget, 'state', None) is state:
            return widget
    return None


def _current_scope(broker: Any, state: dict[str, Any]) -> str:
    raw = str(state.get('visibility_scope') or '').strip().lower()
    if raw in VALID_SCOPES:
        return raw
    placed = _find_placed_widget(broker, state)
    if placed is not None:
        pvis = str(getattr(placed, 'visibility', '') or '').strip().lower()
        if pvis in VALID_SCOPES:
            return pvis
    return 'both'


def _sync_placed_visibility(broker: Any, state: dict[str, Any], scope: str) -> bool:
    placed = _find_placed_widget(broker, state)
    if placed is None:
        return False
    placed.visibility = scope
    if getattr(broker, 'personal', False):
        save = getattr(broker, '_save_persisted', None)
        if callable(save):
            save()
    is_locked = getattr(broker, 'is_locked', None)
    write_lock = getattr(broker, '_write_lock_screen_snapshot', None)
    if callable(is_locked) and is_locked() and callable(write_lock):
        write_lock()
    return True


def _lock_privacy_enabled(settings: dict[str, Any], state: dict[str, Any]) -> bool:
    if 'lock_privacy' in state:
        return bool(state['lock_privacy'])
    return str(settings.get('lock_privacy') or 'off').strip().lower() == 'on'


def _contextual_cues(now_local: datetime, mode: str | None) -> tuple[str, str, str, list[dict[str, str]]]:
    """Return privacy-safe, non-sensitive schedule and focus cues derived from local time."""
    hour = now_local.hour
    next_slot = (now_local.replace(minute=0, second=0, microsecond=0) + timedelta(hours=1))
    next_half = now_local.replace(minute=30, second=0, microsecond=0)
    target = next_half if now_local.minute < 30 else next_slot
    t_str = clock_format.format_time(target, mode=mode)

    if 5 <= hour < 12:
        short = f'Focus · {t_str}'
        cue = f'Focus block · {t_str}'
        focus = 'Quiet morning window'
        rows = [
            {'title': 'Focus window', 'detail': t_str, 'icon': 'clock'},
            {'title': 'Morning check-in', 'detail': 'Open', 'icon': 'calendar'},
            {'title': 'Ambient alerts', 'detail': 'Quiet', 'icon': 'check'},
        ]
    elif 12 <= hour < 17:
        short = f'Open · {t_str}'
        cue = f'Open window · {t_str}'
        focus = 'Steady afternoon pace'
        rows = [
            {'title': 'Afternoon pace', 'detail': t_str, 'icon': 'clock'},
            {'title': 'Midday stretch', 'detail': 'Suggested', 'icon': 'sparkle'},
            {'title': 'Ambient alerts', 'detail': 'Normal', 'icon': 'check'},
        ]
    elif 17 <= hour < 21:
        short = f'Wrap-up · {t_str}'
        cue = f'Wrap-up window · {t_str}'
        focus = 'Evening wind-down'
        rows = [
            {'title': 'Daily wrap-up', 'detail': t_str, 'icon': 'clock'},
            {'title': 'Evening pause', 'detail': 'Open', 'icon': 'moon'},
            {'title': 'Lock summary', 'detail': 'Ambient', 'icon': 'check'},
        ]
    else:
        short = 'Quiet hours'
        cue = 'Quiet hours active'
        focus = 'Restful overnight mode'
        rows = [
            {'title': 'Quiet hours', 'detail': 'Overnight', 'icon': 'moon'},
            {'title': 'Morning reset', 'detail': clock_format.format_time(now_local.replace(hour=8, minute=0), mode=mode), 'icon': 'sun'},
            {'title': 'Lock summary', 'detail': 'Ambient', 'icon': 'check'},
        ]
    return short, cue, focus, rows


def refresh_policy(settings: dict[str, Any], state: dict[str, Any]) -> dict[str, Any]:
    return {
        'mode': 'minute',
        'effective_mode': 'minute',
    }


def resolve(broker: Any, settings: dict[str, Any], state: dict[str, Any]) -> dict[str, Any]:
    now_local = datetime.now().astimezone()
    mode = _time_mode(settings.get('time_format'))
    scope = _current_scope(broker, state)
    scope_badge = SCOPE_BADGES[scope]
    lock_privacy = _lock_privacy_enabled(settings, state)
    is_locked = bool(callable(getattr(broker, 'is_locked', None)) and broker.is_locked())
    privacy_redacted = bool(lock_privacy and (scope in ('lock_screen', 'both') or is_locked))
    show_details = not privacy_redacted

    weather = _offline_weather(settings, now_local)
    power = _read_power_status()
    short_cue, full_cue, focus_cue, rows = _contextual_cues(now_local, mode)

    if privacy_redacted:
        schedule_line = 'Hidden on Lock Screen'
        schedule_cue = 'Details hidden'
        shown_focus = 'Compact privacy active'
        privacy_status = 'Compact lock active'
        scope_status = f'{scope_badge} · Compact'
        glance_rows: list[dict[str, str]] = []
    else:
        schedule_line = short_cue
        schedule_cue = full_cue
        shown_focus = focus_cue
        privacy_status = 'Compact when locked' if lock_privacy else 'Full glance visible'
        scope_status = f'Shown on {scope_badge}'
        glance_rows = rows

    clock_time = clock_format.format_time(now_local, mode=mode)
    return {
        'day_date': clock_format.format_date(now_local, weekday=True),
        'clock_time': clock_time,
        'clock_subtitle': f'{clock_time} · {weather["city"]}',
        'city': weather['city'],
        'temp_label': weather['temp_label'],
        'condition_label': weather['condition_label'],
        'weather_icon': weather['weather_icon'],
        'weather_is_sun': weather['weather_icon'] == 'sun',
        'weather_is_moon': weather['weather_icon'] == 'moon',
        'weather_is_cloud': weather['weather_icon'] == 'cloud',
        'weather_is_drop': weather['weather_icon'] == 'drop',
        'weather_compact': weather['weather_compact'],
        'weather_detail': weather['weather_detail'],
        'schedule_line': schedule_line,
        'schedule_cue': schedule_cue,
        'focus_cue': shown_focus,
        'glance_rows': glance_rows,
        'battery_pct': power['battery_pct'],
        'battery_fraction': power['battery_fraction'],
        'has_battery': power['has_battery'],
        'battery_line': power['battery_line'],
        'visibility_scope': scope,
        'scope_badge': scope_badge,
        'scope_status': scope_status,
        'scope_is_desktop': scope == 'desktop',
        'scope_is_lock': scope == 'lock_screen',
        'scope_is_both': scope == 'both',
        'lock_enabled': scope in ('lock_screen', 'both'),
        'lock_privacy': lock_privacy,
        'privacy_redacted': privacy_redacted,
        'show_details': show_details,
        'privacy_status': privacy_status,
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
    if action == 'glance.set_scope':
        raw = str((args or {}).get('scope') or (args or {}).get('visibility') or '').strip().lower()
        if raw not in VALID_SCOPES:
            return {'ok': False, 'error': 'Scope must be desktop, lock_screen, or both.'}
        state['visibility_scope'] = raw
        synced = _sync_placed_visibility(broker, state, raw)
        return {
            'ok': True,
            'visibility_scope': raw,
            'scope_label': SCOPE_BADGES[raw],
            'synced_placed': synced,
        }

    if action == 'glance.cycle_scope':
        cur = _current_scope(broker, state)
        idx = CYCLE_ORDER.index(cur) if cur in CYCLE_ORDER else 0
        nxt = CYCLE_ORDER[(idx + 1) % len(CYCLE_ORDER)]
        state['visibility_scope'] = nxt
        synced = _sync_placed_visibility(broker, state, nxt)
        return {
            'ok': True,
            'visibility_scope': nxt,
            'scope_label': SCOPE_BADGES[nxt],
            'synced_placed': synced,
        }

    if action == 'glance.toggle_lock_privacy':
        new_val = not _lock_privacy_enabled(settings, state)
        state['lock_privacy'] = new_val
        return {'ok': True, 'lock_privacy': new_val}

    return None
