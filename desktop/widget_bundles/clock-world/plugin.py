# SPDX-License-Identifier: GPL-2.0-or-later
"""Gold-standard reference plugin for LumenStep's Clock & World Clocks widget."""
from __future__ import annotations

from datetime import datetime, timedelta
import re
from typing import Any

import clock_format


SOURCE_TYPES: tuple[str, ...] = ('clock.world_suite',)
ACTION_PREFIXES: tuple[str, ...] = ('clock.',)
PRIVATE_SOURCE: bool = False

REFRESH_POLICY: dict[str, Any] = {
    'mode': 'adaptive',
    'base': 'minute',
    'active': 'second',
}

READS: dict[str, str] = {
    'clock.world_suite': 'Reads the local system clock and computes world city times offline.',
}
WAKES: dict[str, str] = {
    'clock.world_suite': 'Minute sync at rest; 1s only when seconds hand or an alarm is active.',
}

CITY_PRESETS: tuple[tuple[str, ...], ...] = (
    ('New York', 'London', 'Tokyo', 'Sydney'),
    ('San Francisco', 'Paris', 'Berlin', 'Singapore'),
    ('Chicago', 'Zurich', 'Seoul', 'Auckland'),
)

DEFAULT_ALARMS: tuple[dict[str, Any], ...] = (
    {'time': '07:00', 'label': 'Standup', 'enabled': True},
    {'time': '09:30', 'label': 'Focus', 'enabled': False},
    {'time': '18:00', 'label': 'Wrap', 'enabled': False},
)

_ALARM_RE = re.compile(r'^\s*(\d{1,2}):(\d{2})(?:\s+(.*))?$')


def _time_mode(raw: Any) -> str | None:
    val = str(raw or 'auto').strip().lower()
    return val if val in ('12h', '24h') else None


def _seconds_enabled(settings: dict[str, Any], state: dict[str, Any]) -> bool:
    if 'show_seconds' in state:
        return bool(state['show_seconds'])
    return str(settings.get('show_seconds') or 'off').strip().lower() == 'on'


def _alarms(state: dict[str, Any]) -> list[dict[str, Any]]:
    raw = state.get('alarms')
    if isinstance(raw, list) and raw:
        out: list[dict[str, Any]] = []
        for item in raw[:6]:
            if isinstance(item, dict) and item.get('time'):
                out.append({
                    'time': str(item.get('time')),
                    'label': str(item.get('label') or 'Alarm')[:16],
                    'enabled': bool(item.get('enabled', True)),
                })
        if out:
            return out
    return [dict(a) for a in DEFAULT_ALARMS]


def _format_alarm_row(alarm: dict[str, Any], mode: str | None) -> str:
    shown_time = clock_format.format_value(str(alarm.get('time') or '07:00'), mode=mode)
    label = str(alarm.get('label') or '').strip()
    return f'{shown_time} {label}'.strip() if label else shown_time


def _alarm_ringing(state: dict[str, Any]) -> bool:
    return bool(state.get('alarm_ringing', False))


def refresh_policy(settings: dict[str, Any], state: dict[str, Any]) -> dict[str, Any]:
    active = _seconds_enabled(settings, state) or _alarm_ringing(state)
    return {
        'mode': 'adaptive',
        'base': 'minute',
        'active': 'second',
        'effective_mode': 'second' if active else 'minute',
    }


def _city_names(settings: dict[str, Any], state: dict[str, Any]) -> list[str]:
    preset_idx = state.get('city_preset')
    if type(preset_idx) is int:
        return list(CITY_PRESETS[preset_idx % len(CITY_PRESETS)])
    raw = str(settings.get('cities') or '').strip()
    parsed = [c.strip() for c in raw.split(',') if c.strip()][:4]
    return parsed if parsed else list(CITY_PRESETS[0])


def resolve(broker: Any, settings: dict[str, Any], state: dict[str, Any]) -> dict[str, Any]:
    now_local = datetime.now().astimezone()
    mode = _time_mode(settings.get('time_format'))
    sec_on = _seconds_enabled(settings, state)
    analog_style = str(settings.get('analog_style') or 'chronograph').strip().lower()
    if analog_style not in ('chronograph', 'scallop'):
        analog_style = 'chronograph'

    offset = now_local.utcoffset() or timedelta(0)
    total_min = int(offset.total_seconds() // 60)
    sign = '+' if total_min >= 0 else '-'
    off_h, off_m = divmod(abs(total_min), 60)
    tz_label = now_local.tzname() or 'Local'
    utc_offset = f'{tz_label} · UTC{sign}{off_h}' + (f':{off_m:02d}' if off_m else '')

    cities_rows: list[dict[str, str]] = []
    solar_fn = None
    try:
        import widgets as widgets_mod
        solar_fn = widgets_mod.compute_solar_sky
    except Exception:
        solar_fn = None
    for city in _city_names(settings, state):
        if solar_fn is not None:
            sky = solar_fn(city, time_format=settings.get('time_format'))
            cities_rows.append({'title': sky['city'], 'detail': sky['clock'], 'icon': sky['symbol']})
        else:
            cities_rows.append({'title': city, 'detail': clock_format.format_time(now_local, mode=mode), 'icon': 'clock'})

    alarms = _alarms(state)
    active_count = sum(1 for a in alarms if a.get('enabled'))
    ringing = _alarm_ringing(state)
    summary = str(state.get('ringing_label') or 'Alarm ringing!') if ringing else (
        'No active alarms' if active_count == 0 else ('1 alarm active' if active_count == 1 else f'{active_count} alarms active')
    )

    def slot(idx: int) -> dict[str, Any]:
        if idx < len(alarms):
            return alarms[idx]
        return {'time': '08:00', 'label': 'Alarm', 'enabled': False}

    a1, a2, a3 = slot(0), slot(1), slot(2)
    return {
        'analog_style': analog_style,
        'hour': now_local.hour,
        'minute': now_local.minute,
        'second': now_local.second if sec_on else None,
        'clock_time': clock_format.format_time(now_local, mode=mode),
        'day_date': clock_format.format_date(now_local, weekday=True),
        'utc_offset': utc_offset,
        'seconds_on': sec_on,
        'cities_rows': cities_rows,
        'alarm_summary': summary,
        'alarm_1_label': _format_alarm_row(a1, mode),
        'alarm_1_on': bool(a1.get('enabled')),
        'alarm_2_label': _format_alarm_row(a2, mode),
        'alarm_2_on': bool(a2.get('enabled')),
        'alarm_3_label': _format_alarm_row(a3, mode),
        'alarm_3_on': bool(a3.get('enabled')),
        'alarms_count': len(alarms),
        'alarm_ringing': ringing,
        'ringing_label': str(state.get('ringing_label') or ''),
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
    if action == 'clock.toggle_seconds':
        new_val = not _seconds_enabled(settings, state)
        state['show_seconds'] = new_val
        return {'ok': True, 'show_seconds': new_val}

    if action == 'clock.cycle_cities':
        cur = state.get('city_preset')
        nxt = (int(cur) + 1) if type(cur) is int else 1
        state['city_preset'] = nxt % len(CITY_PRESETS)
        return {'ok': True, 'city_preset': state['city_preset']}

    if action == 'clock.toggle_alarm':
        alarms = _alarms(state)
        idx = int(args.get('index', 0))
        if 0 <= idx < len(alarms):
            alarms[idx]['enabled'] = not bool(alarms[idx].get('enabled'))
            state['alarms'] = alarms
            return {'ok': True, 'index': idx, 'enabled': alarms[idx]['enabled']}
        return {'ok': False, 'error': 'Alarm index out of range.'}

    if action == 'clock.add_alarm':
        raw = str(args.get('text') or dropped_text or '').strip()
        m = _ALARM_RE.match(raw)
        if not m:
            return {'ok': False, 'error': 'Use HH:MM followed by an optional label.'}
        hh, mm = int(m.group(1)), int(m.group(2))
        if not (0 <= hh <= 23 and 0 <= mm <= 59):
            return {'ok': False, 'error': 'Time must be between 00:00 and 23:59.'}
        label = (m.group(3) or 'Alarm').strip()[:16]
        alarms = _alarms(state)
        alarms.insert(0, {'time': f'{hh:02d}:{mm:02d}', 'label': label, 'enabled': True})
        state['alarms'] = alarms[:6]
        return {'ok': True, 'alarm': state['alarms'][0]}

    if action == 'clock.snooze_alarm':
        state['alarm_ringing'] = False
        state['ringing_label'] = 'Snoozed 9 min'
        return {'ok': True, 'alarm_ringing': False}

    if action == 'clock.dismiss_alarm':
        state['alarm_ringing'] = False
        state['ringing_label'] = ''
        return {'ok': True, 'alarm_ringing': False}

    if action == 'clock.reset_alarms':
        state['alarms'] = [dict(a) for a in DEFAULT_ALARMS]
        state['alarm_ringing'] = False
        state['ringing_label'] = ''
        return {'ok': True}

    return None
