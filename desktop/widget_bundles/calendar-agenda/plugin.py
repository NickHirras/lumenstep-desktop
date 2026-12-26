# SPDX-License-Identifier: GPL-2.0-or-later
"""Bundled plugin for LumenStep's Desktop-only Calendar Agenda widget."""
from __future__ import annotations

from datetime import date, datetime, timedelta
from pathlib import Path
from typing import Any

import clock_calendar
import clock_format


SOURCE_TYPES: tuple[str, ...] = ('calendar.agenda',)
ACTION_PREFIXES: tuple[str, ...] = ('agenda.',)
PRIVATE_SOURCE: bool = True

REFRESH_POLICY: dict[str, Any] = {
    'mode': 'minute',
}

READS: dict[str, str] = {
    'calendar.agenda': 'Reads local calendar stores on this computer to show today, upcoming days, and the month grid.',
}
WAKES: dict[str, str] = {
    'calendar.agenda': 'Updates every minute so event countdowns and day headings stay current.',
}

_MAX_DAY_OFFSET = 365
_MAX_MONTH_OFFSET = 120
_MAX_REMINDERS = 20
_MAX_REMINDER_LEN = 80
_UPCOMING_DAYS = 14


def refresh_policy(settings: dict[str, Any], state: dict[str, Any]) -> dict[str, Any]:
    return {
        'mode': 'minute',
        'effective_mode': 'minute',
    }


def _time_mode(raw: Any) -> str | None:
    val = str(raw or 'auto').strip().lower()
    return val if val in ('12h', '24h') else None


def _show_all_day(settings: dict[str, Any], state: dict[str, Any]) -> bool:
    if 'show_all_day' in state:
        return bool(state['show_all_day'])
    return str(settings.get('show_all_day') or 'on').strip().lower() != 'off'


def _day_offset(state: dict[str, Any]) -> int:
    raw = state.get('day_offset', 0)
    try:
        val = int(raw)
    except (TypeError, ValueError):
        return 0
    return max(-_MAX_DAY_OFFSET, min(_MAX_DAY_OFFSET, val))


def _month_offset(state: dict[str, Any]) -> int:
    raw = state.get('month_offset', 0)
    try:
        val = int(raw)
    except (TypeError, ValueError):
        return 0
    return max(-_MAX_MONTH_OFFSET, min(_MAX_MONTH_OFFSET, val))


def _reminders(state: dict[str, Any]) -> list[dict[str, str]]:
    raw = state.get('reminders')
    if not isinstance(raw, list):
        return []
    out: list[dict[str, str]] = []
    for item in raw[:_MAX_REMINDERS]:
        if isinstance(item, dict):
            text = str(item.get('text') or '').strip()[:_MAX_REMINDER_LEN]
            if text:
                out.append({
                    'text': text,
                    'date': str(item.get('date') or '').strip(),
                })
        elif isinstance(item, str) and item.strip():
            out.append({'text': item.strip()[:_MAX_REMINDER_LEN], 'date': ''})
    return out


def _day_heading(selected_day: date, today: date) -> str:
    short = clock_format.format_date(selected_day, weekday=True)
    delta = (selected_day - today).days
    if delta == 0:
        return f'Today · {short}'
    if delta == 1:
        return f'Tomorrow · {short}'
    if delta == -1:
        return f'Yesterday · {short}'
    return short


def _plural(count: int, singular: str, plural: str | None = None) -> str:
    if count == 1:
        return f'1 {singular}'
    return f'{count} {plural or (singular + "s")}'


def _format_row_time(ev: dict[str, Any], target_day: date, mode: str | None) -> str:
    if ev.get('allDay'):
        return 'All day'
    occ = ev.get('start')
    if not isinstance(occ, datetime):
        return ''
    if occ.date() < target_day:
        return 'All day'
    return clock_format.format_time(occ, mode=mode)


def _format_time_range(ev: dict[str, Any], target_day: date, mode: str | None) -> str:
    if ev.get('allDay'):
        return 'All day'
    occ = ev.get('start')
    if not isinstance(occ, datetime):
        return 'All day'
    if occ.date() < target_day:
        return 'All day'
    start_s = clock_format.format_time(occ, mode=mode)
    dur = int(ev.get('durationMinutes') or 0)
    if dur <= 0:
        return start_s
    end_dt = occ + timedelta(minutes=dur)
    if end_dt.date() > occ.date():
        return start_s
    return f'{start_s} – {clock_format.format_time(end_dt, mode=mode)}'


def _event_matches(ev: dict[str, Any], *, filt: str, include_all_day: bool) -> bool:
    if not include_all_day and ev.get('allDay'):
        return False
    if filt:
        hay = f"{ev.get('title') or ''} {ev.get('calendar') or ''} {ev.get('location') or ''}".lower()
        if filt not in hay:
            return False
    return True


def _read_events(broker: Any, range_start: date, range_end: date) -> list[dict[str, Any]]:
    home_raw = getattr(broker, 'home_dir', None) if broker is not None else None
    if home_raw is None:
        return []
    try:
        return clock_calendar.read_local_events_in_range(range_start, range_end, home=Path(home_raw))
    except (OSError, ValueError):
        return []


def resolve(broker: Any, settings: dict[str, Any], state: dict[str, Any]) -> dict[str, Any]:
    now_local = datetime.now().astimezone()
    today = now_local.date()
    mode = _time_mode(settings.get('time_format')) or clock_format.effective_clock_format()
    include_all_day = _show_all_day(settings, state)
    filt = str(settings.get('calendar_filter') or '').strip().lower()

    d_off = _day_offset(state)
    selected_day = today + timedelta(days=d_off)
    m_off = _month_offset(state)
    if m_off:
        cal_year, cal_month = clock_calendar.step_month(selected_day.year, selected_day.month, m_off)
    else:
        cal_year, cal_month = selected_day.year, selected_day.month

    grid_start, grid_end = clock_calendar.month_bounds(cal_year, cal_month)
    upcoming_end = today + timedelta(days=_UPCOMING_DAYS)
    range_start = min(grid_start, today, selected_day)
    range_end = max(grid_end, upcoming_end, selected_day)

    raw_events = _read_events(broker, range_start, range_end)
    filtered_events = [
        ev for ev in raw_events
        if _event_matches(ev, filt=filt, include_all_day=include_all_day)
    ]

    grouped = clock_calendar.group_events_by_day(filtered_events, range_start, range_end)
    event_days = {
        iso for iso, items in grouped.items()
        if items
    }
    grid = clock_calendar.build_month_grid(cal_year, cal_month, today, selected_day, event_days)
    month_event_days = sum(1 for cell in grid['cells'] if cell.get('inMonth') and cell.get('hasEvents'))

    day_items = grouped.get(selected_day.isoformat(), [])
    day_rows: list[dict[str, str]] = [
        {
            'title': str(ev.get('title') or '(No title)'),
            'detail': _format_row_time(ev, selected_day, mode),
            'icon': 'calendar' if ev.get('allDay') else 'clock',
        }
        for ev in day_items[:6]
    ]

    selected_heading = _day_heading(selected_day, today)
    all_day_count = sum(1 for ev in day_items if ev.get('allDay'))
    if not day_items:
        agenda_count_label = 'Clear'
        selected_summary = 'No events scheduled'
        selected_header_line = f'{selected_heading} · Clear'
        selected_meta_line = f'{selected_heading} · No events'
    elif all_day_count:
        agenda_count_label = _plural(len(day_items), 'event')
        selected_summary = f'{agenda_count_label} · {all_day_count} all-day'
        selected_header_line = f'{selected_heading} · {agenda_count_label}'
        selected_meta_line = f'{selected_heading} · {agenda_count_label} ({all_day_count} all-day)'
    else:
        agenda_count_label = _plural(len(day_items), 'event')
        selected_summary = f'{agenda_count_label} scheduled'
        selected_header_line = f'{selected_heading} · {agenda_count_label}'
        selected_meta_line = f'{selected_heading} · {agenda_count_label}'

    # Pick next event for the selected day (timed future events get live ISO countdown).
    next_ev: dict[str, Any] | None = None
    timed_candidates: list[tuple[datetime, dict[str, Any]]] = []
    for ev in day_items:
        if ev.get('allDay'):
            continue
        occ = ev.get('start')
        if not isinstance(occ, datetime):
            continue
        occ_aware = occ if occ.tzinfo is not None else occ.astimezone()
        if selected_day == today and occ_aware < now_local - timedelta(minutes=15):
            continue
        timed_candidates.append((occ_aware, ev))
    timed_candidates.sort(key=lambda pair: pair[0])

    if timed_candidates:
        next_dt, next_ev = timed_candidates[0]
        if next_dt > now_local:
            next_target_iso = next_dt.isoformat()
            next_countdown_label = _format_time_range(next_ev, selected_day, mode)
            next_badge = 'NEXT EVENT'
        else:
            next_target_iso = ''
            next_countdown_label = f'Now · {_format_time_range(next_ev, selected_day, mode)}'
            next_badge = 'IN PROGRESS'
    elif day_items:
        next_ev = day_items[0]
        next_target_iso = ''
        next_countdown_label = 'All day · No timed events'
        next_badge = 'ALL DAY'
    else:
        next_target_iso = ''
        next_countdown_label = 'Clear · No events'
        next_badge = 'SCHEDULE'

    next_title = str(next_ev.get('title') or '(No title)') if next_ev else 'No upcoming events'
    next_location = (str(next_ev.get('location') or '').strip() if next_ev else '') or (
        'Local calendar' if next_ev else 'Nothing scheduled'
    )
    if next_ev and not next_ev.get('allDay') and next_target_iso:
        wide_countdown_label = f'{next_title} · {_format_row_time(next_ev, selected_day, mode)}'
    elif next_ev and not next_ev.get('allDay'):
        wide_countdown_label = f'Now · {next_title}'
    elif next_ev:
        wide_countdown_label = f'All day · {next_title}'
    else:
        wide_countdown_label = 'Clear · No events'

    # Upcoming multi-day events list across [today, today + 14 days].
    upcoming_rows: list[dict[str, str]] = []
    for offset in range(_UPCOMING_DAYS + 1):
        cur_day = today + timedelta(days=offset)
        cur_items = grouped.get(cur_day.isoformat(), [])
        for ev in cur_items:
            if cur_day == today and not ev.get('allDay'):
                occ = ev.get('start')
                if isinstance(occ, datetime):
                    occ_aware = occ if occ.tzinfo is not None else occ.astimezone()
                    if occ_aware < now_local - timedelta(minutes=15):
                        continue
            day_tag = 'Today' if offset == 0 else ('Tmrw' if offset == 1 else cur_day.strftime('%a'))
            when = f'{day_tag} · All day' if ev.get('allDay') else f'{day_tag} {_format_row_time(ev, cur_day, mode)}'
            upcoming_rows.append({
                'title': str(ev.get('title') or '(No title)'),
                'detail': when,
                'icon': 'calendar' if ev.get('allDay') else 'clock',
            })
            if len(upcoming_rows) >= 6:
                break
        if len(upcoming_rows) >= 6:
            break

    reminders = _reminders(state)
    reminders_rows: list[dict[str, str]] = [
        {'title': item['text'], 'detail': 'Note', 'icon': 'bookmark'}
        for item in reminders[:6]
    ]
    upcoming_combined = (reminders_rows[:2] + upcoming_rows)[:6]

    return {
        'selected_heading': selected_heading,
        'selected_header_line': selected_header_line,
        'selected_meta_line': selected_meta_line,
        'agenda_count_label': agenda_count_label,
        'next_event_badge': next_badge,
        'next_target_iso': next_target_iso,
        'next_countdown_label': next_countdown_label,
        'wide_countdown_label': wide_countdown_label,
        'next_title': next_title,
        'next_location': next_location,
        'all_day_shown': include_all_day,
        'day_events': day_rows,
        'upcoming_heading': f'NEXT {_UPCOMING_DAYS} DAYS',
        'upcoming_events': upcoming_rows,
        'upcoming_combined': upcoming_combined,
        'reminders_heading': f'LOCAL REMINDERS ({len(reminders)})',
        'reminders_summary': _plural(len(reminders), 'local note') if reminders else 'No local notes',
        'reminders_rows': reminders_rows,
        'has_reminders': bool(reminders),
        'monthTitle': grid['monthTitle'],
        'month_event_days_label': _plural(month_event_days, 'event day'),
        'selected_summary': selected_summary,
        'weekdays': grid['weekdays'],
        'cells': grid['cells'],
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
    if action == 'agenda.step_day':
        try:
            delta = int(args.get('delta', 1))
        except (TypeError, ValueError):
            return {'ok': False, 'error': 'Day step must be an integer.'}
        new_offset = max(-_MAX_DAY_OFFSET, min(_MAX_DAY_OFFSET, _day_offset(state) + delta))
        state['day_offset'] = new_offset
        state['month_offset'] = 0
        return {'ok': True, 'day_offset': new_offset}

    if action == 'agenda.go_today':
        state['day_offset'] = 0
        state['month_offset'] = 0
        return {'ok': True, 'day_offset': 0, 'month_offset': 0}

    if action == 'agenda.step_month':
        try:
            delta = int(args.get('delta', 1))
        except (TypeError, ValueError):
            return {'ok': False, 'error': 'Month step must be an integer.'}
        new_moff = max(-_MAX_MONTH_OFFSET, min(_MAX_MONTH_OFFSET, _month_offset(state) + delta))
        state['month_offset'] = new_moff
        return {'ok': True, 'month_offset': new_moff}

    if action == 'agenda.toggle_all_day':
        new_val = not _show_all_day(settings, state)
        state['show_all_day'] = new_val
        return {'ok': True, 'show_all_day': new_val}

    if action == 'agenda.add_reminder':
        raw = str(args.get('text') or dropped_text or '').strip()
        if not raw:
            return {'ok': False, 'error': 'Enter a reminder note first.'}
        text = raw[:_MAX_REMINDER_LEN]
        selected_day = date.today() + timedelta(days=_day_offset(state))
        entry = {'text': text, 'date': selected_day.isoformat()}
        reminders = _reminders(state)
        reminders.insert(0, entry)
        state['reminders'] = reminders[:_MAX_REMINDERS]
        return {'ok': True, 'reminder': entry, 'count': len(state['reminders'])}

    if action == 'agenda.clear_reminders':
        state['reminders'] = []
        return {'ok': True, 'count': 0}

    return None
