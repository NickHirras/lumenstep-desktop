# SPDX-License-Identifier: GPL-2.0-or-later
"""Countdown & Timers widget plugin for LumenStep Desktop Widgets."""
from __future__ import annotations

from datetime import datetime
import math
import re
import time
from typing import Any

import clock_format


SOURCE_TYPES: tuple[str, ...] = ('timers.countdown',)
ACTION_PREFIXES: tuple[str, ...] = ('timers.',)
PRIVATE_SOURCE: bool = False

REFRESH_POLICY: dict[str, Any] = {
    'mode': 'adaptive',
    'base': 'minute',
    'active': 'second',
}

READS: dict[str, str] = {
    'timers.countdown': 'Tracks countdown timers and quick alarms locally with zero network access.',
}
WAKES: dict[str, str] = {
    'timers.countdown': 'Minute sync at rest; 1s only while a timer is running or ringing.',
}

MAX_DURATION_SEC = 24 * 3600
MAX_RECENT_TIMERS = 6
MAX_ALARMS = 6

PRESETS: dict[str, dict[str, Any]] = {
    'tea': {'id': 'tea', 'label': 'Tea', 'duration_sec': 180, 'icon': 'drop'},
    'break': {'id': 'break', 'label': 'Break', 'duration_sec': 300, 'icon': 'clock'},
    'sprint': {'id': 'sprint', 'label': 'Sprint', 'duration_sec': 900, 'icon': 'bolt'},
    'focus': {'id': 'focus', 'label': 'Focus', 'duration_sec': 1500, 'icon': 'star'},
}
PRESET_ORDER: tuple[str, ...] = ('tea', 'break', 'sprint', 'focus')

DEFAULT_ALARMS: tuple[dict[str, Any], ...] = (
    {'time': '07:30', 'label': 'Stretch', 'enabled': True},
    {'time': '12:30', 'label': 'Lunch', 'enabled': False},
    {'time': '17:00', 'label': 'Wrap', 'enabled': False},
)

_COLON_DURATION_RE = re.compile(r'^\s*(?:(\d{1,2}):)?(\d{1,2}):(\d{2})(?:\s+(.*))?$')
_UNIT_DURATION_RE = re.compile(
    r'^\s*(?:(\d+)\s*(?:h|hr|hrs|hour|hours)\s*)?'
    r'(?:(\d+)\s*(?:m|min|mins|minute|minutes)\s*)?'
    r'(?:(\d+)\s*(?:s|sec|secs|second|seconds)\s*)?'
    r'(.*)$',
    re.IGNORECASE,
)
_ALARM_RE = re.compile(r'^\s*(\d{1,2}):(\d{2})(?:\s+(.*))?$')


def _time_mode(raw: Any) -> str | None:
    val = str(raw or 'auto').strip().lower()
    return val if val in ('12h', '24h') else None


def _default_duration_sec(settings: dict[str, Any]) -> int:
    try:
        mins = int(settings.get('default_minutes') or 5)
    except (TypeError, ValueError):
        mins = 5
    return max(60, min(MAX_DURATION_SEC, mins * 60))


def _default_timer(settings: dict[str, Any]) -> dict[str, Any]:
    dur = _default_duration_sec(settings)
    preset = next((p for p in PRESETS.values() if p['duration_sec'] == dur), None)
    return {
        'id': preset['id'] if preset else 'custom',
        'label': preset['label'] if preset else 'Timer',
        'icon': preset['icon'] if preset else 'clock',
        'duration_sec': dur,
        'remaining_sec': dur,
        'status': 'idle',
        'end_ts': None,
    }


def _clean_timer(raw: Any, fallback: dict[str, Any]) -> dict[str, Any]:
    if not isinstance(raw, dict):
        return dict(fallback)
    try:
        dur = int(raw.get('duration_sec') or fallback['duration_sec'])
    except (TypeError, ValueError):
        dur = int(fallback['duration_sec'])
    dur = max(1, min(MAX_DURATION_SEC, dur))
    try:
        rem = int(raw.get('remaining_sec', dur))
    except (TypeError, ValueError):
        rem = dur
    rem = max(0, min(MAX_DURATION_SEC, rem))
    status = str(raw.get('status') or 'idle').strip().lower()
    if status not in ('idle', 'running', 'paused', 'ringing'):
        status = 'idle'
    end_ts_raw = raw.get('end_ts')
    end_ts: float | None = None
    if status == 'running' and isinstance(end_ts_raw, (int, float)) and not isinstance(end_ts_raw, bool):
        if math.isfinite(float(end_ts_raw)):
            end_ts = float(end_ts_raw)
        else:
            status = 'paused'
    elif status == 'running':
        status = 'paused'
    icon = str(raw.get('icon') or fallback.get('icon') or 'clock').strip() or 'clock'
    return {
        'id': str(raw.get('id') or fallback.get('id') or 'timer')[:24],
        'label': str(raw.get('label') or fallback.get('label') or 'Timer').strip()[:20] or 'Timer',
        'icon': icon,
        'duration_sec': dur,
        'remaining_sec': rem,
        'status': status,
        'end_ts': end_ts,
    }


def _active_timer(settings: dict[str, Any], state: dict[str, Any]) -> dict[str, Any]:
    fallback = _default_timer(settings)
    return _clean_timer(state.get('active_timer'), fallback)


def _recent_timers(state: dict[str, Any], active: dict[str, Any]) -> list[dict[str, Any]]:
    raw = state.get('recent_timers')
    out: list[dict[str, Any]] = []
    if isinstance(raw, list):
        for item in raw[:MAX_RECENT_TIMERS]:
            if isinstance(item, dict) and item.get('label'):
                try:
                    dur = max(1, min(MAX_DURATION_SEC, int(item.get('duration_sec') or 300)))
                except (TypeError, ValueError):
                    continue
                out.append({
                    'label': str(item.get('label'))[:20],
                    'duration_sec': dur,
                    'icon': str(item.get('icon') or 'clock'),
                })
    if not out:
        for pid in PRESET_ORDER:
            p = PRESETS[pid]
            if p['label'].lower() != active['label'].lower():
                out.append({
                    'label': p['label'],
                    'duration_sec': int(p['duration_sec']),
                    'icon': p['icon'],
                })
    return out[:MAX_RECENT_TIMERS]


def _push_recent(state: dict[str, Any], timer: dict[str, Any]) -> None:
    label = str(timer.get('label') or 'Timer')[:20]
    dur = int(timer.get('duration_sec') or 300)
    icon = str(timer.get('icon') or 'clock')
    cur = state.get('recent_timers')
    items: list[dict[str, Any]] = []
    if isinstance(cur, list):
        for item in cur:
            if isinstance(item, dict) and item.get('label'):
                if str(item.get('label')).lower() == label.lower() and int(item.get('duration_sec') or 0) == dur:
                    continue
                items.append({
                    'label': str(item.get('label'))[:20],
                    'duration_sec': max(1, min(MAX_DURATION_SEC, int(item.get('duration_sec') or 300))),
                    'icon': str(item.get('icon') or 'clock'),
                })
    items.insert(0, {'label': label, 'duration_sec': dur, 'icon': icon})
    state['recent_timers'] = items[:MAX_RECENT_TIMERS]


def _alarms(state: dict[str, Any]) -> list[dict[str, Any]]:
    raw = state.get('alarms')
    if isinstance(raw, list) and raw:
        out: list[dict[str, Any]] = []
        for item in raw[:MAX_ALARMS]:
            if isinstance(item, dict) and item.get('time'):
                out.append({
                    'time': str(item.get('time')),
                    'label': str(item.get('label') or 'Alarm')[:16],
                    'enabled': bool(item.get('enabled', True)),
                })
        if out:
            return out
    return [dict(a) for a in DEFAULT_ALARMS]


def _format_duration(seconds: int) -> str:
    sec = max(0, int(seconds))
    hours, rem = divmod(sec, 3600)
    mins, secs = divmod(rem, 60)
    if hours > 0:
        return f'{hours}:{mins:02d}:{secs:02d}'
    return f'{mins:02d}:{secs:02d}'


def _format_duration_short(seconds: int) -> str:
    sec = max(0, int(seconds))
    if sec >= 3600 and sec % 3600 == 0:
        return f'{sec // 3600}h'
    if sec >= 3600:
        h, r = divmod(sec, 3600)
        return f'{h}h {r // 60}m'
    if sec >= 60 and sec % 60 == 0:
        return f'{sec // 60} min'
    if sec >= 60:
        m, s = divmod(sec, 60)
        return f'{m}m {s}s'
    return f'{sec}s'


def _format_alarm_row(alarm: dict[str, Any], mode: str | None) -> str:
    shown_time = clock_format.format_value(str(alarm.get('time') or '07:30'), mode=mode)
    label = str(alarm.get('label') or '').strip()
    return f'{shown_time} {label}'.strip() if label else (shown_time or str(alarm.get('time') or ''))


def _matching_alarm(alarms: list[dict[str, Any]], now_local: datetime, state: dict[str, Any]) -> str | None:
    hm = f'{now_local.hour:02d}:{now_local.minute:02d}'
    minute_key = f'{now_local.date().isoformat()} {hm}'
    if state.get('dismissed_alarm_key') == minute_key:
        return None
    for alarm in alarms:
        if alarm.get('enabled') and str(alarm.get('time')) == hm:
            label = str(alarm.get('label') or 'Alarm').strip()
            return f'{hm} {label}'.strip()
    return None


def _timer_is_active(settings: dict[str, Any], state: dict[str, Any]) -> bool:
    if bool(state.get('timer_ringing', False)) or bool(state.get('alarm_ringing', False)):
        return True
    timer = _active_timer(settings, state)
    return timer['status'] in ('running', 'ringing')


def parse_duration_spec(raw: str) -> tuple[int, str] | tuple[None, str]:
    """Parse inline custom timers like `MM:SS label`, `1:05:00 Roast`, or `10m Pasta`."""
    text = str(raw or '').strip()
    if not text:
        return (None, 'Enter a duration such as 10m Pasta or 05:00 Tea.')

    m_col = _COLON_DURATION_RE.match(text)
    if m_col:
        hh = int(m_col.group(1) or 0)
        mm = int(m_col.group(2))
        ss = int(m_col.group(3))
        if m_col.group(1) is not None and mm > 59:
            return (None, 'Minutes must be between 00 and 59.')
        if ss > 59:
            return (None, 'Seconds must be between 00 and 59.')
        total = hh * 3600 + mm * 60 + ss
        if not (1 <= total <= MAX_DURATION_SEC):
            return (None, 'Duration must be between 1s and 24h.')
        label = (m_col.group(4) or 'Timer').strip()[:20] or 'Timer'
        return (total, label)

    m_unit = _UNIT_DURATION_RE.match(text)
    if m_unit and any(m_unit.group(i) is not None for i in (1, 2, 3)):
        hh = int(m_unit.group(1) or 0)
        mm = int(m_unit.group(2) or 0)
        ss = int(m_unit.group(3) or 0)
        total = hh * 3600 + mm * 60 + ss
        if not (1 <= total <= MAX_DURATION_SEC):
            return (None, 'Duration must be between 1s and 24h.')
        label = (m_unit.group(4) or 'Timer').strip()[:20] or 'Timer'
        return (total, label)

    return (None, 'Use 10m Pasta, 90s Tea, or MM:SS label.')


def refresh_policy(settings: dict[str, Any], state: dict[str, Any]) -> dict[str, Any]:
    active = _timer_is_active(settings, state)
    return {
        'mode': 'adaptive',
        'base': 'minute',
        'active': 'second',
        'effective_mode': 'second' if active else 'minute',
    }


def resolve(broker: Any, settings: dict[str, Any], state: dict[str, Any]) -> dict[str, Any]:
    now_ts = time.time()
    now_local = datetime.fromtimestamp(now_ts).astimezone()
    mode = _time_mode(settings.get('time_format'))
    show_eta = str(settings.get('show_eta') or 'on').strip().lower() != 'off'

    timer = _active_timer(settings, state)
    status = timer['status']
    remaining = timer['remaining_sec']
    eta_text = ''

    if status == 'running' and timer['end_ts'] is not None:
        left = timer['end_ts'] - now_ts
        if left <= 0:
            remaining = 0
            status = 'ringing'
        else:
            remaining = max(1, int(math.ceil(left)))
            if show_eta:
                end_dt = datetime.fromtimestamp(timer['end_ts']).astimezone()
                eta_text = clock_format.format_time(end_dt, mode=mode)
    elif status == 'ringing' or bool(state.get('timer_ringing', False)):
        remaining = 0
        status = 'ringing'

    duration = max(1, timer['duration_sec'])
    timer_ringing = status == 'ringing'
    timer_running = status == 'running'
    timer_paused = status == 'paused'
    fraction = 0.0 if timer_ringing else max(0.0, min(1.0, remaining / duration))

    if timer_ringing:
        status_label = "Time's up"
        active_meta = f"{timer['label']} finished"
        headline = f"{timer['label']} · Time's up"
        primary_btn_label = 'Restart'
        ringing_msg = f"{timer['label']} is done!"
    elif timer_running:
        status_label = 'Running'
        active_meta = f'Running · Ends {eta_text}' if eta_text else 'Running'
        headline = f"{timer['label']} · {active_meta}"
        primary_btn_label = 'Pause'
        ringing_msg = ''
    elif timer_paused:
        status_label = 'Paused'
        active_meta = f'Paused · {_format_duration_short(remaining)}'
        headline = f"{timer['label']} · Paused"
        primary_btn_label = 'Start'
        ringing_msg = ''
    else:
        status_label = 'Ready'
        active_meta = f'Ready · {_format_duration_short(duration)}'
        headline = f"{timer['label']} · {active_meta}"
        primary_btn_label = 'Start'
        ringing_msg = ''

    remaining_text = _format_duration(remaining)
    recent_rows = [
        {'title': item['label'], 'detail': _format_duration(item['duration_sec']), 'icon': item['icon']}
        for item in _recent_timers(state, timer)
    ]

    alarms = _alarms(state)
    active_alarms = sum(1 for a in alarms if a.get('enabled'))
    alarm_ringing = bool(state.get('alarm_ringing', False))
    ringing_label = str(state.get('alarm_ringing_label') or '').strip()
    if alarm_ringing and not ringing_label:
        ringing_label = _matching_alarm(alarms, now_local, state) or 'Alarm ringing!'
    if alarm_ringing:
        alarm_summary = f'{ringing_label} ringing!'
    elif active_alarms == 0:
        alarm_summary = 'No active alarms'
    elif active_alarms == 1:
        alarm_summary = '1 alarm active'
    else:
        alarm_summary = f'{active_alarms} alarms active'

    def slot(idx: int) -> dict[str, Any]:
        if idx < len(alarms):
            return alarms[idx]
        return {'time': '08:00', 'label': 'Alarm', 'enabled': False}

    a1, a2, a3 = slot(0), slot(1), slot(2)
    timer_error = str(state.get('timer_error') or '').strip()
    alarm_error = str(state.get('alarm_error') or '').strip()

    return {
        'active_label': timer['label'],
        'active_remaining': remaining_text,
        'active_duration_text': _format_duration_short(duration),
        'active_status': status_label,
        'active_meta': active_meta,
        'active_headline': headline,
        'active_summary': f"Active: {timer['label']} · {remaining_text}",
        'active_eta': eta_text,
        'progress_fraction': round(fraction, 4),
        'timer_running': timer_running,
        'timer_paused': timer_paused,
        'timer_ringing': timer_ringing,
        'timer_not_ringing': not timer_ringing,
        'primary_btn_label': primary_btn_label,
        'ringing_message': ringing_msg,
        'timer_error': timer_error,
        'timer_no_error': not timer_error,
        'recent_rows': recent_rows,
        'alarm_summary': alarm_summary,
        'alarm_1_label': _format_alarm_row(a1, mode),
        'alarm_1_on': bool(a1.get('enabled')),
        'alarm_2_label': _format_alarm_row(a2, mode),
        'alarm_2_on': bool(a2.get('enabled')),
        'alarm_3_label': _format_alarm_row(a3, mode),
        'alarm_3_on': bool(a3.get('enabled')),
        'alarms_count': len(alarms),
        'alarm_error': alarm_error,
        'alarm_no_error': not alarm_error,
        'alarm_ringing': alarm_ringing,
        'alarm_ringing_label': ringing_label,
    }


def _start_new_timer(
    state: dict[str, Any],
    *,
    timer_id: str,
    label: str,
    duration_sec: int,
    icon: str,
    now_ts: float,
    switch_to_timer: bool = True,
) -> dict[str, Any]:
    dur = max(1, min(MAX_DURATION_SEC, int(duration_sec)))
    timer = {
        'id': timer_id[:24],
        'label': label.strip()[:20] or 'Timer',
        'icon': icon or 'clock',
        'duration_sec': dur,
        'remaining_sec': dur,
        'status': 'running',
        'end_ts': now_ts + dur,
    }
    state['active_timer'] = timer
    state['timer_ringing'] = False
    state['timer_error'] = ''
    _push_recent(state, timer)
    if switch_to_timer:
        state['page'] = 0
    return timer


def _effective_status(timer: dict[str, Any], state: dict[str, Any], now_ts: float) -> str:
    if bool(state.get('timer_ringing', False)):
        return 'ringing'
    if timer['status'] == 'running' and timer['end_ts'] is not None and timer['end_ts'] <= now_ts:
        return 'ringing'
    return timer['status']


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
    now_ts = time.time()

    if action == 'timers.toggle':
        timer = _active_timer(settings, state)
        status = _effective_status(timer, state, now_ts)
        if status == 'running' and timer['end_ts'] is not None:
            left = max(0, int(math.ceil(timer['end_ts'] - now_ts)))
            if left == 0:
                timer['remaining_sec'] = 0
                timer['status'] = 'ringing'
                timer['end_ts'] = None
                state['timer_ringing'] = True
            else:
                timer['remaining_sec'] = left
                timer['status'] = 'paused'
                timer['end_ts'] = None
                state['timer_ringing'] = False
        elif status == 'ringing':
            timer['remaining_sec'] = timer['duration_sec']
            timer['status'] = 'running'
            timer['end_ts'] = now_ts + timer['duration_sec']
            state['timer_ringing'] = False
        else:
            rem = timer['remaining_sec'] if timer['remaining_sec'] > 0 else timer['duration_sec']
            timer['remaining_sec'] = rem
            timer['status'] = 'running'
            timer['end_ts'] = now_ts + rem
            state['timer_ringing'] = False
        state['active_timer'] = timer
        state['timer_error'] = ''
        return {'ok': True, 'status': timer['status'], 'remaining_sec': timer['remaining_sec']}

    if action == 'timers.start':
        preset_key = str(args.get('preset') or '').strip().lower()
        if preset_key in PRESETS:
            p = PRESETS[preset_key]
            timer = _start_new_timer(
                state, timer_id=p['id'], label=p['label'],
                duration_sec=int(p['duration_sec']), icon=p['icon'],
                now_ts=now_ts, switch_to_timer=not bool(args.get('stay')),
            )
            return {'ok': True, 'timer': dict(timer)}
        timer = _active_timer(settings, state)
        rem = timer['remaining_sec'] if timer['remaining_sec'] > 0 else timer['duration_sec']
        timer['remaining_sec'] = rem
        timer['status'] = 'running'
        timer['end_ts'] = now_ts + rem
        state['active_timer'] = timer
        state['timer_ringing'] = False
        state['timer_error'] = ''
        return {'ok': True, 'timer': dict(timer)}

    if action == 'timers.pause':
        timer = _active_timer(settings, state)
        if timer['status'] == 'running' and timer['end_ts'] is not None:
            timer['remaining_sec'] = max(0, int(math.ceil(timer['end_ts'] - now_ts)))
            timer['end_ts'] = None
            timer['status'] = 'ringing' if timer['remaining_sec'] == 0 else 'paused'
            state['timer_ringing'] = timer['status'] == 'ringing'
            state['active_timer'] = timer
        return {'ok': True, 'status': timer['status'], 'remaining_sec': timer['remaining_sec']}

    if action == 'timers.reset':
        timer = _active_timer(settings, state)
        timer['remaining_sec'] = timer['duration_sec']
        timer['status'] = 'idle'
        timer['end_ts'] = None
        state['active_timer'] = timer
        state['timer_ringing'] = False
        state['timer_error'] = ''
        return {'ok': True, 'status': 'idle', 'remaining_sec': timer['remaining_sec']}

    if action == 'timers.add_minute':
        try:
            delta = int(args.get('seconds', 60))
        except (TypeError, ValueError):
            delta = 60
        delta = max(1, min(3600, delta))
        timer = _active_timer(settings, state)
        status = _effective_status(timer, state, now_ts)
        if status == 'running' and timer['end_ts'] is not None:
            new_end = min(now_ts + MAX_DURATION_SEC, timer['end_ts'] + delta)
            timer['end_ts'] = new_end
            timer['remaining_sec'] = max(1, int(math.ceil(new_end - now_ts)))
            timer['duration_sec'] = max(timer['duration_sec'], timer['remaining_sec'])
        elif status == 'ringing':
            timer['remaining_sec'] = delta
            timer['duration_sec'] = max(timer['duration_sec'], delta)
            timer['status'] = 'running'
            timer['end_ts'] = now_ts + delta
            state['timer_ringing'] = False
        else:
            timer['remaining_sec'] = min(MAX_DURATION_SEC, timer['remaining_sec'] + delta)
            timer['duration_sec'] = max(timer['duration_sec'], timer['remaining_sec'])
        state['active_timer'] = timer
        state['timer_error'] = ''
        return {'ok': True, 'status': timer['status'], 'remaining_sec': timer['remaining_sec']}

    if action == 'timers.start_preset':
        preset_key = str(args.get('preset') or '').strip().lower()
        p = PRESETS.get(preset_key)
        if p is None:
            return {'ok': False, 'error': f'Unknown preset {preset_key!r}.'}
        timer = _start_new_timer(
            state, timer_id=p['id'], label=p['label'],
            duration_sec=int(p['duration_sec']), icon=p['icon'],
            now_ts=now_ts, switch_to_timer=not bool(args.get('stay')),
        )
        return {'ok': True, 'timer': dict(timer)}

    if action == 'timers.add_custom':
        raw = str(args.get('text') or dropped_text or '').strip()
        duration_sec, result = parse_duration_spec(raw)
        if duration_sec is None:
            state['timer_error'] = result
            return {'ok': False, 'error': result}
        timer = _start_new_timer(
            state, timer_id='custom', label=result,
            duration_sec=duration_sec, icon='clock',
            now_ts=now_ts, switch_to_timer=not bool(args.get('stay')),
        )
        return {'ok': True, 'timer': dict(timer)}

    if action == 'timers.restart':
        timer = _active_timer(settings, state)
        timer['remaining_sec'] = timer['duration_sec']
        timer['status'] = 'running'
        timer['end_ts'] = now_ts + timer['duration_sec']
        state['active_timer'] = timer
        state['timer_ringing'] = False
        state['timer_error'] = ''
        return {'ok': True, 'timer': dict(timer)}

    if action == 'timers.dismiss':
        timer = _active_timer(settings, state)
        if _effective_status(timer, state, now_ts) == 'ringing':
            timer['remaining_sec'] = timer['duration_sec']
            timer['status'] = 'idle'
            timer['end_ts'] = None
            state['active_timer'] = timer
        state['timer_ringing'] = False
        state['alarm_ringing'] = False
        state['alarm_ringing_label'] = ''
        now_local = datetime.fromtimestamp(now_ts).astimezone()
        state['dismissed_alarm_key'] = f'{now_local.date().isoformat()} {now_local.hour:02d}:{now_local.minute:02d}'
        state['timer_error'] = ''
        state['alarm_error'] = ''
        return {'ok': True, 'timer_ringing': False, 'alarm_ringing': False}

    if action == 'timers.toggle_alarm':
        alarms = _alarms(state)
        try:
            idx = int(args.get('index', 0))
        except (TypeError, ValueError):
            return {'ok': False, 'error': 'Invalid alarm index.'}
        if 0 <= idx < len(alarms):
            alarms[idx]['enabled'] = not bool(alarms[idx].get('enabled'))
            state['alarms'] = alarms
            state['alarm_error'] = ''
            return {'ok': True, 'index': idx, 'enabled': alarms[idx]['enabled']}
        return {'ok': False, 'error': 'Alarm index out of range.'}

    if action == 'timers.add_alarm':
        raw = str(args.get('text') or dropped_text or '').strip()
        m = _ALARM_RE.match(raw)
        if not m:
            err = 'Use HH:MM followed by an optional label.'
            state['alarm_error'] = err
            return {'ok': False, 'error': err}
        hh, mm = int(m.group(1)), int(m.group(2))
        if not (0 <= hh <= 23 and 0 <= mm <= 59):
            err = 'Time must be between 00:00 and 23:59.'
            state['alarm_error'] = err
            return {'ok': False, 'error': err}
        label = (m.group(3) or 'Alarm').strip()[:16] or 'Alarm'
        alarms = _alarms(state)
        alarms.insert(0, {'time': f'{hh:02d}:{mm:02d}', 'label': label, 'enabled': True})
        state['alarms'] = alarms[:MAX_ALARMS]
        state['alarm_error'] = ''
        return {'ok': True, 'alarm': dict(state['alarms'][0])}

    if action == 'timers.reset_alarms':
        state['alarms'] = [dict(a) for a in DEFAULT_ALARMS]
        state['alarm_ringing'] = False
        state['alarm_ringing_label'] = ''
        state['alarm_error'] = ''
        return {'ok': True}

    return None
