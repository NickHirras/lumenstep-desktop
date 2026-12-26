# SPDX-License-Identifier: GPL-2.0-or-later
"""Bundled plugin for LumenStep's Desktop-only Screen Time widget.

Provides an offline, local desktop usage tracker with mocked historical
baselines, interactive focus session logging, range switching, goal stepping,
and optional isolated persistence under
``~/.local/state/lumenstep/widgets/screen-time.json``.
"""
from __future__ import annotations

import json
import os
from pathlib import Path
import tempfile
from typing import Any


SOURCE_TYPES: tuple[str, ...] = ('usage.screen_time',)
ACTION_PREFIXES: tuple[str, ...] = ('screentime.',)
PRIVATE_SOURCE: bool = True

REFRESH_POLICY: dict[str, Any] = {
    'mode': 'adaptive',
    'base': 'event',
    'active': 'polled',
    'interval_seconds': 300,
    'coalesce_seconds': 120,
}

READS: dict[str, str] = {
    'usage.screen_time': (
        'Tracks foreground app durations from compositor window focus events in '
        '~/.local/state/lumenstep/widgets/screen-time.json (with offline mock fallback).'
    ),
}
WAKES: dict[str, str] = {
    'usage.screen_time': (
        'Event-driven on focus changes (0 idle timers at rest); coalesced 5-minute rollup while a window is focused.'
    ),
}

_STORE_REL_PATH = Path('.local') / 'state' / 'lumenstep' / 'widgets' / 'screen-time.json'
_STORE_VERSION = 1

_RANGES: tuple[str, ...] = ('today', 'yesterday', 'week')
_RANGE_LABELS: dict[str, str] = {
    'today': 'Today',
    'yesterday': 'Yesterday',
    'week': '7-Day',
}
_RANGE_SUBTITLES: dict[str, str] = {
    'today': 'Today · Desktop usage',
    'yesterday': 'Yesterday · Desktop usage',
    'week': '7-Day · Daily average',
}
_RANGE_APPS_HEADINGS: dict[str, str] = {
    'today': 'Today · Top apps',
    'yesterday': 'Yesterday · Top apps',
    'week': '7-Day · Top apps',
}

_GOAL_HOURS: tuple[int, ...] = (4, 6, 8)
_FOCUS_INCREMENT_MIN = 15
_MAX_APPS = 8

_DEFAULT_TODAY_APPS: tuple[dict[str, Any], ...] = (
    {'name': 'Code', 'minutes': 112},
    {'name': 'Browser', 'minutes': 68},
    {'name': 'Terminal', 'minutes': 42},
    {'name': 'Mail', 'minutes': 22},
    {'name': 'Notes', 'minutes': 14},
)
_YESTERDAY_APPS: tuple[dict[str, Any], ...] = (
    {'name': 'Browser', 'minutes': 108},
    {'name': 'Code', 'minutes': 96},
    {'name': 'Terminal', 'minutes': 54},
    {'name': 'Mail', 'minutes': 32},
    {'name': 'Notes', 'minutes': 22},
)
_WEEK_AVG_APPS: tuple[dict[str, Any], ...] = (
    {'name': 'Code', 'minutes': 124},
    {'name': 'Browser', 'minutes': 78},
    {'name': 'Terminal', 'minutes': 48},
    {'name': 'Notes', 'minutes': 30},
    {'name': 'Mail', 'minutes': 22},
)

_DEFAULT_FOCUS_MINUTES = 90
_DEFAULT_FOCUS_SESSIONS = 2
_DEFAULT_STREAK_DAYS = 5


def refresh_policy(settings: dict[str, Any], state: dict[str, Any]) -> dict[str, Any]:
    focused = bool(state.get('_live_app_focused', False))
    return {
        'mode': 'adaptive',
        'base': 'event',
        'active': 'polled',
        'interval_seconds': 300,
        'coalesce_seconds': 120,
        'effective_mode': 'polled' if focused else 'event',
    }


def _format_duration(minutes: int) -> str:
    mins = max(0, int(minutes))
    hours, rem = divmod(mins, 60)
    if hours and rem:
        return f'{hours}h {rem:02d}m'
    if hours:
        return f'{hours}h'
    return f'{rem}m'


def _normalize_range(raw: Any, fallback: str = 'today') -> str:
    val = str(raw or '').strip().lower()
    if val in _RANGES:
        return val
    return fallback if fallback in _RANGES else 'today'


def _normalize_goal_hours(raw: Any, fallback: int = 6) -> int:
    try:
        val = int(str(raw).strip().rstrip('hH'))
    except (TypeError, ValueError):
        return fallback if fallback in _GOAL_HOURS else 6
    if val in _GOAL_HOURS:
        return val
    return fallback if fallback in _GOAL_HOURS else 6


def _normalize_apps(raw: Any) -> list[dict[str, Any]]:
    if not isinstance(raw, list):
        return []
    out: list[dict[str, Any]] = []
    for item in raw[:_MAX_APPS]:
        if not isinstance(item, dict):
            continue
        name = str(item.get('name') or '').strip()[:24]
        if not name:
            continue
        try:
            mins = max(0, int(item.get('minutes', 0)))
        except (TypeError, ValueError):
            mins = 0
        if mins <= 0:
            continue
        out.append({'name': name, 'minutes': mins})
    out.sort(key=lambda entry: (-entry['minutes'], entry['name'].lower()))
    return out


def _default_tracker(settings: dict[str, Any]) -> dict[str, Any]:
    apps = [dict(a) for a in _DEFAULT_TODAY_APPS]
    return {
        'today_minutes': sum(a['minutes'] for a in apps),
        'today_focus_minutes': _DEFAULT_FOCUS_MINUTES,
        'focus_sessions_today': _DEFAULT_FOCUS_SESSIONS,
        'streak_days': _DEFAULT_STREAK_DAYS,
        'streak_extended_today': False,
        'goal_hours': _normalize_goal_hours(settings.get('daily_goal_hours'), fallback=6),
        'active_range': _normalize_range(settings.get('default_range'), fallback='today'),
        'today_apps': apps,
    }


def _normalize_nonneg_int(raw: Any, fallback: int) -> int:
    try:
        val = int(raw)
    except (TypeError, ValueError):
        return max(0, int(fallback))
    return max(0, val)


def _merge_tracker(raw: dict[str, Any], defaults: dict[str, Any]) -> dict[str, Any]:
    apps_raw = raw.get('today_apps')
    if isinstance(apps_raw, list):
        apps = _normalize_apps(apps_raw)
    else:
        apps = list(defaults['today_apps'])
    app_sum = sum(a['minutes'] for a in apps)
    today_minutes = _normalize_nonneg_int(raw.get('today_minutes'), app_sum)
    if isinstance(apps_raw, list) and 'today_minutes' not in raw:
        today_minutes = app_sum
    return {
        'today_minutes': today_minutes,
        'today_focus_minutes': _normalize_nonneg_int(
            raw.get('today_focus_minutes'), defaults['today_focus_minutes'],
        ),
        'focus_sessions_today': _normalize_nonneg_int(
            raw.get('focus_sessions_today'), defaults['focus_sessions_today'],
        ),
        'streak_days': _normalize_nonneg_int(raw.get('streak_days'), defaults['streak_days']),
        'streak_extended_today': bool(raw.get('streak_extended_today', defaults['streak_extended_today'])),
        'goal_hours': _normalize_goal_hours(raw.get('goal_hours'), fallback=defaults['goal_hours']),
        'active_range': _normalize_range(raw.get('active_range'), fallback=defaults['active_range']),
        'today_apps': apps,
    }


def _is_preview(broker: Any, state: dict[str, Any]) -> bool:
    if broker is None:
        return True
    if bool(state.get('_preview')) or bool(getattr(broker, 'is_preview', False)):
        return True
    preview_map = getattr(broker, '_catalog_preview_state', None)
    if isinstance(preview_map, dict) and any(v is state for v in preview_map.values()):
        return True
    return False


def _in_preview_map(broker: Any, state: dict[str, Any]) -> bool:
    preview_map = getattr(broker, '_catalog_preview_state', None)
    return isinstance(preview_map, dict) and any(v is state for v in preview_map.values())


def _store_path(broker: Any, state: dict[str, Any]) -> Path | None:
    explicit = state.get('_store_path')
    if (
        explicit
        and not bool(state.get('_preview'))
        and not bool(getattr(broker, 'is_preview', False))
        and not _in_preview_map(broker, state)
    ):
        return Path(str(explicit))
    if _is_preview(broker, state):
        return None
    home_raw = getattr(broker, 'home_dir', None)
    if home_raw is None:
        return None
    home_path = Path(home_raw)
    try:
        is_real_home = home_path.resolve() == Path.home().resolve()
    except OSError:
        return None
    if is_real_home and not bool(getattr(broker, 'personal', False)):
        return None
    return home_path / _STORE_REL_PATH


def _read_store(path: Path) -> dict[str, Any] | None:
    try:
        payload = json.loads(path.read_text(encoding='utf-8'))
    except (OSError, ValueError):
        return None
    return payload if isinstance(payload, dict) else None


def _write_store(path: Path, tracker: dict[str, Any]) -> None:
    payload = {
        'version': _STORE_VERSION,
        'today_minutes': tracker['today_minutes'],
        'today_focus_minutes': tracker['today_focus_minutes'],
        'focus_sessions_today': tracker['focus_sessions_today'],
        'streak_days': tracker['streak_days'],
        'streak_extended_today': tracker['streak_extended_today'],
        'goal_hours': tracker['goal_hours'],
        'active_range': tracker['active_range'],
        'today_apps': tracker['today_apps'],
    }
    encoded = json.dumps(payload, indent=2).encode('utf-8')
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
        fd, tmp_name = tempfile.mkstemp(prefix='.screen-time-', suffix='.tmp', dir=str(path.parent))
        try:
            os.fchmod(fd, 0o600)
            os.write(fd, encoded)
            os.close(fd)
            fd = -1
            os.replace(tmp_name, path)
        finally:
            if fd >= 0:
                os.close(fd)
            if os.path.exists(tmp_name):
                try:
                    os.unlink(tmp_name)
                except OSError:
                    pass
    except OSError:
        return


_TRACKER_KEYS: tuple[str, ...] = (
    'today_minutes',
    'today_focus_minutes',
    'focus_sessions_today',
    'streak_days',
    'streak_extended_today',
    'goal_hours',
    'active_range',
    'today_apps',
)


def _load_tracker(
    broker: Any,
    settings: dict[str, Any],
    state: dict[str, Any],
) -> tuple[dict[str, Any], Path | None]:
    defaults = _default_tracker(settings)
    path = _store_path(broker, state)
    disk = _read_store(path) if path is not None and path.is_file() else None
    merged = _merge_tracker(disk, defaults) if disk is not None else dict(defaults)

    overrides = {k: state[k] for k in _TRACKER_KEYS if k in state}
    if overrides:
        merged = _merge_tracker(overrides, merged)
    return merged, path


def _save_tracker(path: Path | None, state: dict[str, Any], tracker: dict[str, Any]) -> None:
    for key in _TRACKER_KEYS:
        state[key] = tracker[key]
    if path is not None:
        _write_store(path, tracker)


def _range_snapshot(tracker: dict[str, Any]) -> tuple[str, int, list[dict[str, Any]]]:
    active_range = tracker['active_range']
    if active_range == 'yesterday':
        apps = _normalize_apps([dict(a) for a in _YESTERDAY_APPS])
        return active_range, sum(a['minutes'] for a in apps), apps
    if active_range == 'week':
        apps = _normalize_apps([dict(a) for a in _WEEK_AVG_APPS])
        return active_range, sum(a['minutes'] for a in apps), apps
    apps = _normalize_apps(tracker['today_apps'])
    return 'today', max(0, int(tracker['today_minutes'])), apps


def _live_screen_time_snapshot(broker: Any, state: dict[str, Any]) -> dict[str, Any] | None:
    if _is_preview(broker, state):
        return None
    getter = getattr(broker, 'get_screen_time_snapshot', None)
    if not callable(getter):
        return None
    try:
        snap = getter()
    except Exception:
        return None
    if isinstance(snap, dict) and snap.get('has_live_data'):
        return snap
    return None


def resolve(broker: Any, settings: dict[str, Any], state: dict[str, Any]) -> dict[str, Any]:
    tracker, _ = _load_tracker(broker, settings, state)
    live = _live_screen_time_snapshot(broker, state)
    if live is not None:
        active_range = tracker['active_range']
        if active_range == 'yesterday':
            bucket = live.get('yesterday') or {'minutes': 0, 'apps': []}
            apps = _normalize_apps(list(bucket.get('apps') or []))
            active_minutes = max(0, int(bucket.get('minutes') or 0))
        elif active_range == 'week':
            bucket = live.get('week') or {'minutes': 0, 'apps': []}
            apps = _normalize_apps(list(bucket.get('apps') or []))
            active_minutes = max(0, int(bucket.get('minutes') or 0))
        else:
            active_range = 'today'
            bucket = live.get('today') or {'minutes': 0, 'apps': []}
            apps = _normalize_apps(list(bucket.get('apps') or []))
            active_minutes = max(0, int(bucket.get('minutes') or 0))
            manual_mins = _normalize_nonneg_int(state.get('manual_focus_minutes'), 0)
            if manual_mins > 0:
                active_minutes += manual_mins
                apps = _add_focus_app_minutes(apps, manual_mins)
        default_feedback = 'Live compositor tracker · Desktop only'
    else:
        active_range, active_minutes, apps = _range_snapshot(tracker)
        default_feedback = 'Local desktop log · Desktop only'

    goal_hours = tracker['goal_hours']
    goal_minutes = goal_hours * 60
    raw_fraction = (active_minutes / goal_minutes) if goal_minutes > 0 else 0.0
    goal_fraction = round(max(0.0, min(1.0, raw_fraction)), 4)
    goal_percent = int(round(raw_fraction * 100)) if goal_minutes > 0 else 0
    goal_met = active_minutes >= goal_minutes

    streak_days = tracker['streak_days']
    streak_text = f'{streak_days}-day focus streak'
    streak_short = f'{streak_days}-day streak'
    if goal_met:
        goal_status_text = f'{goal_percent}% · Goal met'
    else:
        goal_status_text = f'{goal_percent}% of {goal_hours}h goal'

    focus_minutes = tracker['today_focus_minutes']
    focus_time_text = _format_duration(focus_minutes)
    focus_sessions = tracker['focus_sessions_today']
    session_noun = 'session' if focus_sessions == 1 else 'sessions'
    sessions_text = f'{focus_sessions} {session_noun}'

    app_total = sum(a['minutes'] for a in apps)
    top_rows: list[dict[str, str]] = []
    top_rows_compact: list[dict[str, str]] = []
    for entry in apps:
        share = int(round((entry['minutes'] / app_total) * 100)) if app_total > 0 else 0
        dur = _format_duration(entry['minutes'])
        top_rows.append({
            'title': f"{entry['name']} · {share}%",
            'detail': dur,
        })
        top_rows_compact.append({
            'title': entry['name'],
            'detail': dur,
        })
    top_values = [entry['minutes'] for entry in apps]
    if apps and app_total > 0:
        top_share = int(round((apps[0]['minutes'] / app_total) * 100))
        top_app_label = f"Top app: {apps[0]['name']}"
        top_app_summary = f"{apps[0]['name']} {top_share}%"
        top_app_share = f'{top_share}%'
        top_apps_footer = f"Top app: {apps[0]['name']} · {top_share}% of active time"
    else:
        top_app_label = 'Top apps'
        top_app_summary = '0%'
        top_app_share = '0%'
        top_apps_footer = 'No app usage logged yet'

    feedback = str(state.get('feedback') or '').strip() or default_feedback

    return {
        'active_range': active_range,
        'range_label': _RANGE_LABELS[active_range],
        'range_subtitle': _RANGE_SUBTITLES[active_range],
        'apps_heading': _RANGE_APPS_HEADINGS[active_range],
        'active_minutes': active_minutes,
        'active_time_text': _format_duration(active_minutes),
        'goal_hours': goal_hours,
        'goal_minutes': goal_minutes,
        'goal_fraction': goal_fraction,
        'goal_percent': goal_percent,
        'goal_met': goal_met,
        'goal_in_progress': not goal_met,
        'goal_button_label': f'Goal: {goal_hours}h',
        'goal_status_text': goal_status_text,
        'goal_pct_short': f'{goal_percent}% · {streak_days}d streak',
        'streak_days': streak_days,
        'streak_extended_today': tracker['streak_extended_today'],
        'streak_text': streak_text,
        'streak_short': streak_short,
        'focus_minutes': focus_minutes,
        'focus_time_text': focus_time_text,
        'focus_sessions_today': focus_sessions,
        'focus_detail_short': f'{focus_time_text} focus today',
        'sessions_text': sessions_text,
        'focus_subtitle': f'Focused today · {sessions_text} logged',
        'focus_meta_line': f'{streak_text} · {sessions_text}',
        'focus_feedback': feedback,
        'top_app_label': top_app_label,
        'top_app_summary': top_app_summary,
        'top_app_share': top_app_share,
        'top_apps_values': top_values,
        'top_apps_rows': top_rows,
        'top_apps_rows_compact': top_rows_compact,
        'top_apps_footer': top_apps_footer,
    }


def _add_focus_app_minutes(apps: list[dict[str, Any]], minutes: int) -> list[dict[str, Any]]:
    updated = [dict(a) for a in apps]
    for entry in updated:
        if entry['name'].lower() == 'focus':
            entry['minutes'] += minutes
            return _normalize_apps(updated)
    updated.append({'name': 'Focus', 'minutes': minutes})
    return _normalize_apps(updated)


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
    tracker, path = _load_tracker(broker, settings, state)

    if action == 'screentime.cycle_range':
        cur = tracker['active_range']
        nxt = _RANGES[(_RANGES.index(cur) + 1) % len(_RANGES)]
        tracker['active_range'] = nxt
        state['feedback'] = f'Showing {_RANGE_LABELS[nxt]} usage'
        _save_tracker(path, state, tracker)
        return {'ok': True, 'active_range': nxt, 'range_label': _RANGE_LABELS[nxt]}

    if action == 'screentime.log_focus':
        tracker['today_minutes'] += _FOCUS_INCREMENT_MIN
        tracker['today_focus_minutes'] += _FOCUS_INCREMENT_MIN
        tracker['focus_sessions_today'] += 1
        tracker['today_apps'] = _add_focus_app_minutes(tracker['today_apps'], _FOCUS_INCREMENT_MIN)
        state['manual_focus_minutes'] = _normalize_nonneg_int(state.get('manual_focus_minutes'), 0) + _FOCUS_INCREMENT_MIN
        if not tracker['streak_extended_today']:
            tracker['streak_days'] += 1
            tracker['streak_extended_today'] = True
        state['feedback'] = f'Logged +{_FOCUS_INCREMENT_MIN}m focus · {tracker["streak_days"]}-day streak'
        _save_tracker(path, state, tracker)
        return {
            'ok': True,
            'today_minutes': tracker['today_minutes'],
            'today_focus_minutes': tracker['today_focus_minutes'],
            'focus_sessions_today': tracker['focus_sessions_today'],
            'streak_days': tracker['streak_days'],
        }

    if action == 'screentime.cycle_goal':
        cur = tracker['goal_hours']
        nxt = _GOAL_HOURS[(_GOAL_HOURS.index(cur) + 1) % len(_GOAL_HOURS)]
        tracker['goal_hours'] = nxt
        state['feedback'] = f'Daily goal set to {nxt}h'
        _save_tracker(path, state, tracker)
        return {'ok': True, 'goal_hours': nxt, 'goal_minutes': nxt * 60}

    if action == 'screentime.reset_today':
        if tracker['streak_extended_today'] and tracker['streak_days'] > 0:
            tracker['streak_days'] -= 1
        tracker['today_minutes'] = 0
        tracker['today_focus_minutes'] = 0
        tracker['focus_sessions_today'] = 0
        tracker['streak_extended_today'] = False
        tracker['today_apps'] = []
        state['manual_focus_minutes'] = 0
        if not _is_preview(broker, state):
            reset_fn = getattr(broker, 'reset_screen_time_today', None)
            if callable(reset_fn):
                reset_fn()
        state['feedback'] = 'Today usage reset to 0m'
        _save_tracker(path, state, tracker)
        return {
            'ok': True,
            'today_minutes': 0,
            'today_focus_minutes': 0,
            'focus_sessions_today': 0,
            'streak_days': tracker['streak_days'],
        }

    return None
