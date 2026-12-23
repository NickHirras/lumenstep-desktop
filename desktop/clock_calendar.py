# SPDX-License-Identifier: GPL-2.0-or-later
"""Shared read-only Calendar & Agenda popover model and GTK layer-shell view."""
from __future__ import annotations

import calendar as pycal
from datetime import date, datetime, time, timedelta
import json
import os
from pathlib import Path
import plistlib
import re
import socket
import threading
import time as pytime

CALENDAR_PALETTE = (
    '#507ed1',
    '#ae67bd',
    '#3c9b81',
    '#d9822b',
    '#d0506e',
    '#2b9db8',
    '#7d8f2c',
    '#6a5fd0',
    '#b5703a',
    '#667389',
)
_LEGACY_STORE_COLORS = {'Studio': 0, 'Personal': 1, 'Travel': 2}
_MAX_STORE_BYTES = 8 * 1024 * 1024
_ICAL_TIME_RE = re.compile(r'^(\d{4})(\d{2})(\d{2})(?:T(\d{2})(\d{2})(\d{2})?(Z)?)?$')
_OCCURRENCE_UID_RE = re.compile(r'^LumenOccurrence-(\d{4}-\d{2}-\d{2})-(.+)$')
_WEEKDAYS_SHORT = ('Su', 'Mo', 'Tu', 'We', 'Th', 'Fr', 'Sa')
_RRULE_DAYS = {'MO': 0, 'TU': 1, 'WE': 2, 'TH': 3, 'FR': 4, 'SA': 5, 'SU': 6}
_FREQ_MAP = {1: 'YEARLY', 2: 'MONTHLY', 3: 'WEEKLY', 4: 'DAILY'}


def format_header(now: datetime | None = None) -> tuple[str, str]:
    """Return (full_date, tz_label) using the local timezone and real minus sign."""
    if now is None:
        local = datetime.now().astimezone()
    elif now.tzinfo is None:
        local = now.astimezone()
    else:
        local = now
    full_date = f"{local.strftime('%A, %B')} {local.day}, {local.year}"
    offset = local.utcoffset()
    tzname = (local.tzname() or '').strip()
    if offset is None or offset == timedelta(0):
        return full_date, 'UTC'
    total_seconds = int(round(offset.total_seconds()))
    sign = '+' if total_seconds >= 0 else '\u2212'
    abs_minutes = abs(total_seconds) // 60
    hours, minutes = divmod(abs_minutes, 60)
    utc_label = f'UTC{sign}{hours:02d}:{minutes:02d}'
    if tzname and tzname.upper() != 'UTC' and not tzname.startswith(('+', '-')):
        return full_date, f'{tzname} \u00b7 {utc_label}'
    return full_date, utc_label


def month_bounds(year: int, month: int) -> tuple[date, date]:
    """Return inclusive (grid_start, grid_end) covering a Sunday-first 6x7 month grid."""
    first = date(year, month, 1)
    # Python weekday(): Mon=0 .. Sun=6; convert to Sunday-first offset Sun=0 .. Sat=6.
    offset = (first.weekday() + 1) % 7
    grid_start = first - timedelta(days=offset)
    return grid_start, grid_start + timedelta(days=41)


def step_month(year: int, month: int, delta: int) -> tuple[int, int]:
    """Shift (year, month) by delta months, clamped to years 1900..2200."""
    total = (year * 12 + (month - 1)) + delta
    next_year, next_month0 = divmod(total, 12)
    if next_year < 1900:
        return 1900, 1
    if next_year > 2200:
        return 2200, 12
    return next_year, next_month0 + 1


def build_month_grid(
    year: int,
    month: int,
    today: date,
    selected_day: date,
    event_days: set[str] | frozenset[str] | tuple[str, ...] = (),
) -> dict:
    """Build a steady 6x7 Sunday-first month matrix for the calendar popover."""
    event_set = set(event_days)
    start, _ = month_bounds(year, month)
    cells = []
    for idx in range(42):
        day = start + timedelta(days=idx)
        iso = day.isoformat()
        cells.append({
            'date': iso,
            'day': day.day,
            'inMonth': day.month == month and day.year == year,
            'isToday': day == today,
            'isSelected': day == selected_day,
            'hasEvents': iso in event_set,
        })
    return {
        'year': year,
        'month': month,
        'monthTitle': f"{date(year, month, 1).strftime('%B')} {year}",
        'weekdays': list(_WEEKDAYS_SHORT),
        'cells': cells,
    }


def _resolve_uid(objects: list, value):
    if isinstance(value, plistlib.UID):
        idx = value.data
        if 0 <= idx < len(objects):
            return objects[idx]
        return None
    return value


def _classname(objects: list, entry: dict) -> str:
    cls = _resolve_uid(objects, entry.get('$class'))
    if isinstance(cls, dict):
        name = cls.get('$classname')
        if isinstance(name, str):
            return name
    return ''


def _parse_ical_date(raw: str | None) -> tuple[datetime | None, bool]:
    if not isinstance(raw, str):
        return None, False
    match = _ICAL_TIME_RE.match(raw.strip())
    if not match:
        return None, False
    y, mo, d = int(match.group(1)), int(match.group(2)), int(match.group(3))
    try:
        if match.group(4) is None:
            return datetime(y, mo, d, 0, 0), True
        hh, mm, ss = int(match.group(4)), int(match.group(5)), int(match.group(6) or 0)
        dt = datetime(y, mo, d, hh, mm, ss)
        if match.group(7) == 'Z':
            from datetime import timezone
            dt = dt.replace(tzinfo=timezone.utc).astimezone().replace(tzinfo=None)
        return dt, False
    except ValueError:
        return None, False


def _read_hidden_calendars(home: Path) -> set[str]:
    for name in ('LumenCalendar.plist', 'SimpleAgenda.plist'):
        defaults_path = home / 'GNUstep' / 'Defaults' / name
        try:
            if not defaults_path.is_file() or defaults_path.is_symlink():
                continue
            if defaults_path.stat().st_size > _MAX_STORE_BYTES:
                continue
            data = plistlib.loads(defaults_path.read_bytes())
        except (OSError, ValueError, plistlib.InvalidFileException):
            continue
        if not isinstance(data, dict):
            continue
        hidden = data.get('LumenCalendarHidden')
        if isinstance(hidden, list):
            return {item for item in hidden if isinstance(item, str)}
    return set()


def _parse_rrule(raw) -> dict | None:
    if raw is None:
        return None
    if isinstance(raw, str):
        parts = {}
        for chunk in raw.strip().split(';'):
            if '=' not in chunk:
                continue
            k, v = chunk.split('=', 1)
            parts[k.strip().upper()] = v.strip().upper()
        freq = parts.get('FREQ')
        if freq not in ('DAILY', 'WEEKLY', 'MONTHLY', 'YEARLY'):
            return None
        interval = 1
        try:
            interval = max(1, int(parts.get('INTERVAL', '1')))
        except ValueError:
            pass
        count = None
        if 'COUNT' in parts:
            try:
                count = max(0, int(parts['COUNT']))
            except ValueError:
                pass
        until = None
        if 'UNTIL' in parts:
            parsed, _ = _parse_ical_date(parts['UNTIL'])
            if parsed:
                until = parsed.date()
        byday = None
        if 'BYDAY' in parts:
            days = [_RRULE_DAYS[d[-2:]] for d in parts['BYDAY'].split(',') if d[-2:] in _RRULE_DAYS]
            if days:
                byday = sorted(set(days))
        return {'freq': freq, 'interval': interval, 'count': count, 'until': until, 'byday': byday}
    if isinstance(raw, dict):
        freq_val = raw.get('frequency')
        freq = _FREQ_MAP.get(freq_val) if isinstance(freq_val, int) else None
        if isinstance(freq_val, str) and freq_val.upper() in ('DAILY', 'WEEKLY', 'MONTHLY', 'YEARLY'):
            freq = freq_val.upper()
        if not freq:
            return None
        interval = raw.get('interval')
        interval = max(1, int(interval)) if isinstance(interval, int) and interval > 0 else 1
        count = raw.get('count')
        count = int(count) if isinstance(count, int) and count > 0 else None
        until_raw = raw.get('until')
        until = None
        if isinstance(until_raw, str):
            parsed, _ = _parse_ical_date(until_raw)
            if parsed:
                until = parsed.date()
        return {'freq': freq, 'interval': interval, 'count': count, 'until': until, 'byday': None}
    return None


def _expand_recurrence(start_dt: datetime, rule: dict, range_start: date, range_end: date) -> list[datetime]:
    """Expand common DAILY/WEEKLY/MONTHLY/YEARLY rules bounded to [range_start, range_end]."""
    freq = rule['freq']
    interval = rule['interval']
    count = rule['count']
    until = rule['until']
    byday = rule['byday']
    results = []
    emitted = 0
    step = 0
    max_steps = 4000
    base_day = start_dt.date()
    base_time = start_dt.time()

    def accept(occ_date: date) -> bool:
        nonlocal emitted
        if until is not None and occ_date > until:
            return False
        emitted += 1
        if range_start <= occ_date <= range_end:
            results.append(datetime.combine(occ_date, base_time))
        if count is not None and emitted >= count:
            return False
        return True

    while step < max_steps:
        if freq == 'DAILY':
            occ = base_day + timedelta(days=step * interval)
            if occ > range_end or not accept(occ):
                break
        elif freq == 'WEEKLY':
            week_start = base_day - timedelta(days=base_day.weekday()) + timedelta(weeks=step * interval)
            if week_start > range_end:
                break
            days = byday if byday else [base_day.weekday()]
            stop = False
            for wd in days:
                occ = week_start + timedelta(days=wd)
                if occ < base_day:
                    continue
                if occ > range_end or not accept(occ):
                    stop = occ > range_end or (until is not None and occ > until) or (count is not None and emitted >= count)
                    if stop:
                        break
            if stop:
                break
        elif freq == 'MONTHLY':
            total = (base_day.year * 12 + base_day.month - 1) + step * interval
            y, m0 = divmod(total, 12)
            last_day = pycal.monthrange(y, m0 + 1)[1]
            if base_day.day > last_day:
                step += 1
                continue
            occ = date(y, m0 + 1, base_day.day)
            if occ > range_end or not accept(occ):
                break
        elif freq == 'YEARLY':
            y = base_day.year + step * interval
            try:
                occ = date(y, base_day.month, base_day.day)
            except ValueError:
                step += 1
                continue
            if occ > range_end or not accept(occ):
                break
        step += 1
    return results


def _event_span_days(start_dt: datetime, duration_minutes: int, all_day: bool) -> tuple[date, date]:
    first = start_dt.date()
    if all_day:
        span_days = max(1, duration_minutes // 1440) if duration_minutes > 0 else 1
        return first, first + timedelta(days=span_days - 1)
    end_dt = start_dt + timedelta(minutes=max(0, duration_minutes - 1))
    return first, max(first, end_dt.date())


def _store_color(name: str, fallback_index: int) -> str:
    idx = _LEGACY_STORE_COLORS.get(name, fallback_index)
    return CALENDAR_PALETTE[idx % len(CALENDAR_PALETTE)]


def _parse_store_file(path: Path, color: str, range_start: date, range_end: date) -> list[dict]:
    try:
        if not path.is_file() or path.is_symlink():
            return []
        size = path.stat().st_size
        if size <= 0 or size > _MAX_STORE_BYTES:
            return []
        archive = plistlib.loads(path.read_bytes())
    except (OSError, ValueError, plistlib.InvalidFileException):
        return []
    if not isinstance(archive, dict):
        return []
    objects = archive.get('$objects')
    if not isinstance(objects, list):
        return []

    raw_events = []
    shadowed = set()
    for obj in objects:
        if not isinstance(obj, dict) or _classname(objects, obj) != 'Event':
            continue
        title = _resolve_uid(objects, obj.get('title'))
        title = title.strip() if isinstance(title, str) else ''
        if not title:
            title = '(No title)'
        uid = _resolve_uid(objects, obj.get('uid'))
        uid = uid if isinstance(uid, str) else ''
        location = _resolve_uid(objects, obj.get('location'))
        location = location.strip() if isinstance(location, str) else ''
        all_day = bool(_resolve_uid(objects, obj.get('allDay')))
        duration = _resolve_uid(objects, obj.get('duration'))
        duration_minutes = int(duration) if isinstance(duration, (int, float)) and duration > 0 else 0
        sdate_obj = _resolve_uid(objects, obj.get('sdate'))
        ical_raw = _resolve_uid(objects, sdate_obj.get('icalTime')) if isinstance(sdate_obj, dict) else None
        start_dt, date_only = _parse_ical_date(ical_raw)
        if start_dt is None:
            continue
        if date_only:
            all_day = True
        rrule_obj = _resolve_uid(objects, obj.get('rrule'))
        rule = None
        if isinstance(rrule_obj, str):
            rule = _parse_rrule(rrule_obj)
        elif isinstance(rrule_obj, dict):
            nested = _resolve_uid(objects, rrule_obj.get('rrule') or rrule_obj.get('icalString'))
            rule = _parse_rrule(nested if nested is not None else rrule_obj)
        exc_match = _OCCURRENCE_UID_RE.match(uid)
        if exc_match:
            shadowed.add((exc_match.group(2), exc_match.group(1)))
        raw_events.append((uid, title, start_dt, duration_minutes, all_day, location, rule))

    events = []
    for uid, title, start_dt, duration_minutes, all_day, location, rule in raw_events:
        if rule is not None:
            occurrences = _expand_recurrence(start_dt, rule, range_start - timedelta(days=2), range_end)
        else:
            occurrences = [start_dt]
        for occ in occurrences:
            if uid and (uid, occ.date().isoformat()) in shadowed:
                continue
            first, last = _event_span_days(occ, duration_minutes, all_day)
            if last < range_start or first > range_end:
                continue
            events.append({
                'title': title,
                'location': location,
                'allDay': all_day,
                'start': occ,
                'durationMinutes': duration_minutes,
                'firstDate': first,
                'lastDate': last,
                'color': color,
                'calendar': path.name,
            })
    return events


def _unescape_ical_text(raw: str) -> str:
    out = []
    i = 0
    n = len(raw)
    while i < n:
        ch = raw[i]
        if ch == '\\' and i + 1 < n:
            nxt = raw[i + 1]
            if nxt in ('n', 'N'):
                out.append('\n')
            elif nxt in ('\\', ';', ','):
                out.append(nxt)
            else:
                out.append(nxt)
            i += 2
            continue
        out.append(ch)
        i += 1
    return ''.join(out)


def _parse_ics_duration_minutes(raw: str) -> int:
    s = raw.strip().upper()
    if not s.startswith('P'):
        return 0
    s = s[1:]
    days = hours = minutes = seconds = weeks = 0
    in_time = False
    num = ''
    for ch in s:
        if ch == 'T':
            in_time = True
            continue
        if ch.isdigit():
            num += ch
            continue
        val = int(num) if num else 0
        num = ''
        if ch == 'W':
            weeks = val
        elif ch == 'D':
            days = val
        elif in_time and ch == 'H':
            hours = val
        elif in_time and ch == 'M':
            minutes = val
        elif in_time and ch == 'S':
            seconds = val
    return weeks * 7 * 1440 + days * 1440 + hours * 60 + minutes + (seconds // 60)


def _parse_ics_file(path: Path, cal_name: str, color: str, range_start: date, range_end: date) -> list[dict]:
    try:
        if not path.is_file() or path.is_symlink():
            return []
        size = path.stat().st_size
        if size <= 0 or size > _MAX_STORE_BYTES:
            return []
        text = path.read_bytes().decode('utf-8', 'replace')
    except OSError:
        return []
    unfolded: list[str] = []
    for raw_line in text.splitlines():
        if raw_line.startswith((' ', '\t')) and unfolded:
            unfolded[-1] += raw_line[1:]
        else:
            unfolded.append(raw_line)
    raw_events = []
    shadowed = set()
    depth = 0
    in_event = False
    fields: dict[str, tuple[str, str]] = {}
    for line in unfolded:
        upper = line.strip().upper()
        if upper == 'BEGIN:VEVENT':
            in_event = True
            depth = 1
            fields = {}
            continue
        if not in_event:
            continue
        if upper.startswith('BEGIN:'):
            depth += 1
            continue
        if upper == 'END:VEVENT':
            in_event = False
            depth = 0
            dtstart_params, dtstart_val = fields.get('DTSTART', ('', ''))
            start_dt, date_only = _parse_ical_date(dtstart_val)
            if start_dt is None:
                continue
            all_day = date_only or ('VALUE=DATE' in dtstart_params.upper() and 'DATE-TIME' not in dtstart_params.upper())
            duration_minutes = 0
            if 'DURATION' in fields:
                duration_minutes = _parse_ics_duration_minutes(fields['DURATION'][1])
            elif 'DTEND' in fields:
                end_dt, _ = _parse_ical_date(fields['DTEND'][1])
                if end_dt is not None and end_dt > start_dt:
                    duration_minutes = int((end_dt - start_dt).total_seconds() // 60)
            if all_day and duration_minutes <= 0:
                duration_minutes = 1440
            title = _unescape_ical_text(fields.get('SUMMARY', ('', ''))[1]).strip() or '(No title)'
            uid = _unescape_ical_text(fields.get('UID', ('', ''))[1]).strip()
            location = _unescape_ical_text(fields.get('LOCATION', ('', ''))[1]).strip()
            rule = _parse_rrule(fields['RRULE'][1]) if 'RRULE' in fields else None
            exc_match = _OCCURRENCE_UID_RE.match(uid)
            if exc_match:
                shadowed.add((exc_match.group(2), exc_match.group(1)))
            raw_events.append((uid, title, start_dt, duration_minutes, all_day, location, rule))
            continue
        if upper.startswith('END:'):
            depth = max(1, depth - 1)
            continue
        if depth != 1 or ':' not in line:
            continue
        prop, val = line.split(':', 1)
        if ';' in prop:
            key, params = prop.split(';', 1)
        else:
            key, params = prop, ''
        fields[key.strip().upper()] = (params, val)

    events = []
    for uid, title, start_dt, duration_minutes, all_day, location, rule in raw_events:
        if rule is not None:
            occurrences = _expand_recurrence(start_dt, rule, range_start - timedelta(days=2), range_end)
        else:
            occurrences = [start_dt]
        for occ in occurrences:
            if uid and (uid, occ.date().isoformat()) in shadowed:
                continue
            first, last = _event_span_days(occ, duration_minutes, all_day)
            if last < range_start or first > range_end:
                continue
            events.append({
                'title': title,
                'location': location,
                'allDay': all_day,
                'start': occ,
                'durationMinutes': duration_minutes,
                'firstDate': first,
                'lastDate': last,
                'color': color,
                'calendar': cal_name,
            })
    return events


def read_local_events_in_range(
    range_start: date,
    range_end: date,
    home: str | Path | None = None,
) -> list[dict]:
    """Read local LumenCalendar (.ics) or legacy SimpleAgenda events strictly read-only."""
    base = Path(home) if home is not None else Path.home()
    ics_dir = base / 'GNUstep' / 'Library' / 'LumenCalendar' / 'Stores'
    hidden = _read_hidden_calendars(base)
    if ics_dir.is_dir():
        try:
            ics_entries = [p for p in sorted(ics_dir.iterdir(), key=lambda p: p.name)
                           if not p.name.startswith('.') and p.suffix.lower() == '.ics']
        except OSError:
            ics_entries = []
        if ics_entries:
            events = []
            for idx, entry in enumerate(ics_entries):
                cal_name = entry.stem
                if f'local:{cal_name}' in hidden:
                    continue
                events.extend(_parse_ics_file(entry, cal_name, _store_color(cal_name, idx), range_start, range_end))
            return events

    store_dir = base / 'GNUstep' / 'Library' / 'SimpleAgenda'
    if not store_dir.is_dir():
        return []
    try:
        entries = sorted(store_dir.iterdir(), key=lambda p: p.name)
    except OSError:
        return []
    events = []
    for idx, entry in enumerate(entries):
        if entry.name.startswith('.'):
            continue
        if f'local:{entry.name}' in hidden:
            continue
        events.extend(_parse_store_file(entry, _store_color(entry.name, idx), range_start, range_end))
    return events


def _format_time_12h(dt: datetime) -> str:
    hour12 = dt.hour % 12 or 12
    suffix = 'AM' if dt.hour < 12 else 'PM'
    return f'{hour12}:{dt.minute:02d} {suffix}'


def _format_event_time(ev: dict, target_day: date) -> str:
    if ev.get('allDay'):
        return 'All day'
    start_dt: datetime = ev['start']
    duration = int(ev.get('durationMinutes') or 0)
    if start_dt.date() < target_day:
        return 'All day'
    if duration <= 0:
        return _format_time_12h(start_dt)
    end_dt = start_dt + timedelta(minutes=duration)
    if end_dt.date() > start_dt.date():
        return _format_time_12h(start_dt)
    start_h12 = start_dt.hour % 12 or 12
    end_h12 = end_dt.hour % 12 or 12
    start_ap = 'AM' if start_dt.hour < 12 else 'PM'
    end_ap = 'AM' if end_dt.hour < 12 else 'PM'
    if start_ap == end_ap:
        return f'{start_h12}:{start_dt.minute:02d} \u2013 {end_h12}:{end_dt.minute:02d} {end_ap}'
    return f'{start_h12}:{start_dt.minute:02d} {start_ap} \u2013 {end_h12}:{end_dt.minute:02d} {end_ap}'


def group_events_by_day(events: list[dict], range_start: date, range_end: date) -> dict[str, list[dict]]:
    """Index event dicts by ISO date string across [range_start, range_end]."""
    grouped: dict[str, list[dict]] = {}
    for ev in events:
        first = max(range_start, ev['firstDate'])
        last = min(range_end, ev['lastDate'])
        cur = first
        while cur <= last:
            grouped.setdefault(cur.isoformat(), []).append(ev)
            cur += timedelta(days=1)
    for iso, items in grouped.items():
        items.sort(key=lambda e: (0 if e.get('allDay') else 1, e['start'].hour, e['start'].minute, e['title'].casefold()))
    return grouped


def _format_day_heading(selected_day: date, today: date) -> str:
    short = f"{selected_day.strftime('%a, %b')} {selected_day.day}"
    if selected_day == today:
        return f'Today \u00b7 {short}'
    if selected_day == today + timedelta(days=1):
        return f'Tomorrow \u00b7 {short}'
    return short


def build_state(
    *,
    today: date,
    selected_day: date,
    year: int,
    month: int,
    events: list[dict],
    now: datetime | None = None,
    limit: int = 4,
    focus: dict | None = None,
) -> dict:
    """Build the full JSON-serializable popover state shared by GTK and AppKit shells."""
    full_date, tz_label = format_header(now)
    grid_start, grid_end = month_bounds(year, month)
    grouped = group_events_by_day(events, grid_start, grid_end)
    grid = build_month_grid(year, month, today, selected_day, set(grouped.keys()))
    day_items = grouped.get(selected_day.isoformat(), [])
    shown = []
    for ev in day_items[:limit]:
        shown.append({
            'title': ev['title'],
            'time': _format_event_time(ev, selected_day),
            'location': ev.get('location') or '',
            'allDay': bool(ev.get('allDay')),
            'color': ev.get('color') or CALENDAR_PALETTE[0],
        })
    focus_state = (
        dict(focus)
        if isinstance(focus, dict)
        else {'active': False, 'label': 'Focus', 'presets': [25, 45]}
    )
    return {
        'fullDate': full_date,
        'tzLabel': tz_label,
        'today': today.isoformat(),
        'selectedDay': selected_day.isoformat(),
        'selectedHeading': _format_day_heading(selected_day, today),
        **grid,
        'events': shown,
        'moreCount': max(0, len(day_items) - limit),
        'emptyText': 'No events scheduled',
        'focus': focus_state,
    }


def _socket_exchange(sock_path: Path, payload: dict, timeout: float = 1.0) -> dict | None:
    try:
        raw = (json.dumps(payload) + '\n').encode('utf-8')
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as client:
            client.settimeout(timeout)
            client.connect(str(sock_path))
            client.sendall(raw)
            chunks = []
            total = 0
            while total < 4 * 1024 * 1024:
                buf = client.recv(16384)
                if not buf:
                    break
                chunks.append(buf)
                total += len(buf)
                if buf.endswith(b'\n'):
                    break
        data = json.loads(b''.join(chunks).decode('utf-8'))
        return data if isinstance(data, dict) else None
    except (OSError, ValueError, UnicodeDecodeError):
        return None


def _parse_online_row(row: dict, color: str, cal_name: str) -> dict | None:
    if not isinstance(row, dict):
        return None
    title = row.get('title')
    values = row.get('values') if isinstance(row.get('values'), list) else []
    if not isinstance(title, str) or not title.strip():
        title = values[0] if values and isinstance(values[0], str) else ''
    title = (title or '').strip() or '(No title)'
    location = values[3].strip() if len(values) > 3 and isinstance(values[3], str) else ''
    all_day = bool(row.get('allDay'))
    try:
        start_ts = float(row.get('start'))
        end_ts = float(row.get('end'))
    except (TypeError, ValueError):
        return None
    try:
        start_dt = datetime.fromtimestamp(start_ts).astimezone().replace(tzinfo=None)
        if all_day:
            first = None
            last = None
            if len(values) > 1 and isinstance(values[1], str):
                try:
                    first = date.fromisoformat(values[1][:10])
                except ValueError:
                    pass
            if len(values) > 2 and isinstance(values[2], str):
                try:
                    last = date.fromisoformat(values[2][:10])
                except ValueError:
                    pass
            first = first or start_dt.date()
            if last is None:
                end_dt = datetime.fromtimestamp(end_ts).astimezone().replace(tzinfo=None)
                last = end_dt.date()
            days = max(1, (last - first).days)
            return {
                'title': title,
                'location': location,
                'allDay': True,
                'start': datetime.combine(first, time.min),
                'durationMinutes': days * 1440,
                'firstDate': first,
                'lastDate': first + timedelta(days=days - 1),
                'color': color,
                'calendar': cal_name,
            }
        duration = int(max(0, round((end_ts - start_ts) / 60.0)))
        first, last = _event_span_days(start_dt, duration, False)
        return {
            'title': title,
            'location': location,
            'allDay': False,
            'start': start_dt,
            'durationMinutes': duration,
            'firstDate': first,
            'lastDate': last,
            'color': color,
            'calendar': cal_name,
        }
    except (OSError, OverflowError, ValueError):
        return None


def fetch_online_events_in_range(
    range_start: date,
    range_end: date,
    runtime_dir: str | Path | None = None,
    home: str | Path | None = None,
    timeout: float = 1.0,
    failed: list[str] | None = None,
) -> list[dict]:
    """Best-effort read-only query against $LUMEN_RUN/library.sock (run off main thread).

    `failed` collects each calendar that did not answer, or `*` when the list itself did not, so
    a caller can tell "no events" from "no answer".
    """
    run_env = runtime_dir if runtime_dir is not None else os.getenv('LUMEN_RUN')
    if not run_env:
        return []
    sock_path = Path(run_env) / 'library.sock'
    if not sock_path.exists():
        return []
    reply = _socket_exchange(sock_path, {'service': 'calendar', 'op': 'sources'}, timeout=timeout)
    if not reply or not isinstance(reply.get('sources'), list):
        if failed is not None:
            failed.append('*')
        return []
    base = Path(home) if home is not None else Path.home()
    hidden = _read_hidden_calendars(base)
    start_ts = int(datetime.combine(range_start, time.min).timestamp())
    end_ts = int(datetime.combine(range_end + timedelta(days=1), time.min).timestamp())
    events = []
    for idx, src in enumerate(reply['sources']):
        if not isinstance(src, dict):
            continue
        key = src.get('source')
        if not isinstance(key, str) or not key or key in hidden:
            continue
        cal_name = src.get('name') if isinstance(src.get('name'), str) else 'Calendar'
        color = CALENDAR_PALETTE[(idx + 3) % len(CALENDAR_PALETTE)]
        listing = _socket_exchange(
            sock_path,
            {
                'service': 'calendar',
                'op': 'list',
                'source': key,
                'offset': 0,
                'limit': 200,
                'start': start_ts,
                'end': end_ts,
            },
            timeout=timeout,
        )
        if not listing or not isinstance(listing.get('rows'), list):
            if failed is not None:
                failed.append(key)
            continue
        for row in listing['rows']:
            parsed = _parse_online_row(row, color, cal_name)
            if parsed is not None:
                parsed['source'] = key
                events.append(parsed)
    return events


class CalendarPopover:
    """Controller for both the GTK layer-shell popover and the AppKit shell card."""

    def __init__(self, desktop, surface_factory=None, *, now_fn=None, home=None):
        self.desktop = desktop
        self.surface_factory = surface_factory
        self._now_fn = now_fn or (lambda: datetime.now().astimezone())
        self._home = home
        self.window = None
        self.css = None
        self.native_output = None
        self.native_anchor = 0
        self.serial = 0
        self._online_cache: dict[tuple[int, int], tuple[float, list[dict]]] = {}
        self._online_inflight: set[tuple[int, int]] = set()
        now = self._now_fn()
        self.year = now.year
        self.month = now.month
        self.selected_day = now.date()

    def _reset_to_today(self):
        now = self._now_fn()
        self.year = now.year
        self.month = now.month
        self.selected_day = now.date()

    def _events_for_month(self, year: int, month: int) -> list[dict]:
        start, end = month_bounds(year, month)
        local = read_local_events_in_range(start, end, home=self._home)
        cached = self._online_cache.get((year, month))
        online = cached[1] if cached else []
        self._maybe_refresh_online(year, month, start, end)
        return [*local, *online]

    def _maybe_refresh_online(self, year: int, month: int, start: date, end: date):
        run_env = os.getenv('LUMEN_RUN')
        if not run_env or not (Path(run_env) / 'library.sock').exists():
            return
        key = (year, month)
        now_mono = pytime.monotonic()
        cached = self._online_cache.get(key)
        if key in self._online_inflight or (cached and now_mono - cached[0] < 60.0):
            return
        self._online_inflight.add(key)

        def worker():
            rows = fetch_online_events_in_range(start, end, runtime_dir=run_env, home=self._home, timeout=1.0)
            from gi.repository import GLib

            def done():
                self._online_inflight.discard(key)
                self._online_cache[key] = (pytime.monotonic(), rows)
                if self.year == year and self.month == month:
                    if self.window is not None:
                        self._render_gtk()
                    if self.native_output is not None and self.desktop.layers:
                        self._send_native(present=True)
                return False

            GLib.idle_add(done)

        threading.Thread(target=worker, daemon=True).start()

    def _focus_controller(self):
        ctrl = getattr(self.desktop, 'focus_session', None)
        return ctrl if ctrl is not None and callable(getattr(ctrl, 'popover_model', None)) else None

    def on_focus_changed(self):
        if self.window is not None:
            self._render_gtk()
        if self.native_output is not None and getattr(self.desktop, 'layers', None):
            self._send_native(present=True)

    def state(self) -> dict:
        now = self._now_fn()
        events = self._events_for_month(self.year, self.month)
        focus_ctrl = self._focus_controller()
        focus_model = focus_ctrl.popover_model() if focus_ctrl is not None else None
        return build_state(
            today=now.date(),
            selected_day=self.selected_day,
            year=self.year,
            month=self.month,
            events=events,
            now=now,
            focus=focus_model,
        )

    def open_calendar_app(self):
        self.hide()
        self.desktop.open('Calendar')

    def is_open(self) -> bool:
        return self.window is not None or self.native_output is not None

    def hide(self):
        if self.window is not None:
            self.window.destroy()
            self.window = None
        if self.native_output is not None:
            layers = getattr(self.desktop, 'layers', None)
            self.native_output = None
            if layers is not None:
                layers.send('calendarControls', present=False, serial=self.serial)
                layers.panel.redraw()

    def _apply_action(self, action: str, value: str | None = None):
        if action == 'prevMonth':
            self.year, self.month = step_month(self.year, self.month, -1)
        elif action == 'nextMonth':
            self.year, self.month = step_month(self.year, self.month, 1)
        elif action == 'today':
            self._reset_to_today()
        elif action == 'selectDay' and isinstance(value, str):
            try:
                chosen = date.fromisoformat(value)
            except ValueError:
                return
            self.selected_day = chosen
            if (chosen.year, chosen.month) != (self.year, self.month):
                self.year, self.month = chosen.year, chosen.month
        elif action in ('focusStart25', 'focusStart45', 'focusExtend', 'focusStop'):
            focus_ctrl = self._focus_controller()
            if focus_ctrl is None:
                return
            try:
                if action == 'focusStart25':
                    focus_ctrl.start(duration_minutes=25, quiet=True)
                elif action == 'focusStart45':
                    focus_ctrl.start(duration_minutes=45, quiet=True)
                elif action == 'focusExtend':
                    focus_ctrl.extend(15)
                elif action == 'focusStop':
                    focus_ctrl.stop()
            except Exception:
                return
        elif action == 'openCalendar':
            self.open_calendar_app()
            return
        elif action == 'dismiss':
            self.hide()
            return

    # --- AppKit shell bridge ------------------------------------------------

    def _send_native(self, present: bool):
        layers = getattr(self.desktop, 'layers', None)
        if layers is None:
            return
        if not present:
            layers.send('calendarControls', present=False, serial=self.serial)
            return
        payload = self.state()
        layers.send(
            'calendarControls',
            present=True,
            serial=self.serial,
            output=self.native_output,
            x=self.native_anchor,
            **payload,
        )

    def toggle_native(self, layers, output: str, anchor_x: int):
        if self.native_output == output:
            self.hide()
            return
        if self.desktop.notifications.history:
            self.desktop.notifications.hide()
        if getattr(self.desktop, 'privacy', None) and self.desktop.privacy.is_open():
            self.desktop.privacy.hide()
        pc = self.desktop.settings.power_controls
        if pc.output is not None:
            pc.output = None
            layers.send('powerControls', present=False, serial=pc.serial)
        if pc.popup is not None:
            pc.popup.close()
        self.serial += 1
        self.native_output = output
        self.native_anchor = int(anchor_x)
        self._reset_to_today()
        self._send_native(present=True)
        layers.panel.redraw()

    def dispatch_native(self, message: dict):
        if message.get('serial') != self.serial:
            return
        action = message.get('action')
        if action == 'dismiss':
            if self.native_output is not None:
                self.native_output = None
                layers = getattr(self.desktop, 'layers', None)
                if layers is not None:
                    layers.panel.redraw()
            return
        if action == 'openCalendar':
            self.open_calendar_app()
            return
        self._apply_action(action, message.get('date'))
        if self.native_output is not None:
            self._send_native(present=True)

    # --- GTK layer-shell popover -------------------------------------------

    def toggle(self, monitor, _button=None):
        if self.window is not None:
            same = self._monitor == monitor
            self.hide()
            if same:
                return
        if getattr(self.desktop, 'menu', None) and self.desktop.menu.get_visible():
            self.desktop.menu.cancel()
        if getattr(self.desktop, 'notifications', None) and self.desktop.notifications.history:
            self.desktop.notifications.hide()
        if getattr(self.desktop, 'privacy', None) and self.desktop.privacy.is_open():
            self.desktop.privacy.hide()
        if getattr(self.desktop, 'settings', None):
            if self.desktop.settings.popover and self.desktop.settings.popover.get_visible():
                self.desktop.settings.popover.popdown()
            if self.desktop.settings.power_controls.popup is not None:
                self.desktop.settings.power_controls.popup.close()
        self._monitor = monitor
        self._reset_to_today()
        self._build_gtk(monitor)
        from appearance import highlight_panel_anchor
        highlight_panel_anchor(self.window, _button)

    def _style_gtk(self):
        import gi
        gi.require_version('Gtk', '3.0')
        from gi.repository import Gtk
        import appearance

        palette = self.desktop.settings.appearance.effective_palette()
        p = {k: '#%02x%02x%02x' % v for k, v in palette.items() if isinstance(v, tuple) and len(v) == 3}
        dark = palette.get('scheme') == 'dark'
        hover_rgba = 'rgba(255,255,255,0.10)' if dark else 'rgba(15,23,42,0.06)'
        active_rgba = 'rgba(255,255,255,0.16)' if dark else 'rgba(15,23,42,0.12)'
        selected_bg = '#' + appearance.rgb_to_hex(
            appearance._mix_rgb(palette['card_bg'], palette['accent'], 0.28 if dark else 0.16)
        ).lower()
        selected_fg = '#' + appearance.rgb_to_hex(
            appearance.ensure_contrast(palette['accent'], appearance._mix_rgb(
                palette['card_bg'], palette['accent'], 0.28 if dark else 0.16
            ), 4.5)
        ).lower()
        if self.css is None:
            self.css = Gtk.CssProvider()
        self.css.load_from_data(f"""
          #clock-calendar-overlay {{ background: transparent; }}
          #calendar-card {{
            background: {p['card_bg']};
            color: {p['fg_primary']};
            border: 1px solid {p['card_border']};
            border-radius: 16px;
            padding: 0;
            box-shadow: 0 8px 24px rgba(0, 0, 0, {0.38 if dark else 0.16});
          }}
          #calendar-card .cal-date {{ font-size: 16px; font-weight: 700; color: {p['fg_primary']}; }}
          #calendar-card .cal-tz {{ font-size: 12px; color: {p['fg_secondary']}; }}
          #calendar-card .cal-month {{ font-size: 14px; font-weight: 600; color: {p['fg_primary']}; }}
          #calendar-card .cal-weekday {{ font-size: 11px; font-weight: 600; color: {p['fg_secondary']}; }}
          #calendar-card .cal-heading {{ font-size: 13px; font-weight: 700; color: {p['fg_primary']}; }}
          #calendar-card .cal-muted {{ font-size: 12px; color: {p['fg_secondary']}; }}
          #calendar-card .cal-event-title {{ font-size: 13px; font-weight: 600; color: {p['fg_primary']}; }}
          #calendar-card .cal-event-meta {{ font-size: 12px; color: {p['fg_secondary']}; }}
          #calendar-card .cal-divider {{ background: {p['card_border']}; min-height: 1px; }}
          #calendar-card button.cal-nav,
          #calendar-card button.cal-focus,
          #calendar-card button.cal-open {{
            background: transparent;
            color: {p['fg_primary']};
            border: 1px solid {p['card_border']};
            border-radius: 8px;
            padding: 4px 10px;
            min-height: 28px;
            box-shadow: none;
            transition: background-color 80ms ease-out, border-radius 80ms ease-out;
          }}
          #calendar-card button.cal-focus {{
            border-radius: 14px;
            padding: 3px 10px;
            font-size: 12px;
            font-weight: 600;
          }}
          #calendar-card button.cal-nav:hover,
          #calendar-card button.cal-focus:hover,
          #calendar-card button.cal-open:hover {{ background: {hover_rgba}; }}
          #calendar-card button.cal-nav:active,
          #calendar-card button.cal-focus:active,
          #calendar-card button.cal-open:active {{ background: {active_rgba}; border-radius: 5px; }}
          #calendar-card .cal-focus-active {{
            font-size: 12.5px;
            font-weight: 700;
            color: {p['fg_primary']};
          }}
          #calendar-card button.cal-day {{
            background: transparent;
            color: {p['fg_primary']};
            border: 1px solid transparent;
            border-radius: 8px;
            padding: 2px 0;
            min-width: 38px;
            min-height: 32px;
            font-size: 12px;
            box-shadow: none;
            transition: background-color 80ms ease-out, border-radius 80ms ease-out;
          }}
          #calendar-card button.cal-day.other-month {{ color: {p['fg_secondary']}; opacity: 0.62; }}
          #calendar-card button.cal-day:hover {{ background: {hover_rgba}; }}
          #calendar-card button.cal-day:active {{ background: {active_rgba}; border-radius: 5px; }}
          #calendar-card button.cal-day.today {{ border: 1px solid {p['accent']}; font-weight: 700; }}
          #calendar-card button.cal-day.selected {{
            background: {selected_bg};
            color: {selected_fg};
            border: 1px solid {p['accent_outline']};
            font-weight: 700;
            border-radius: 10px;
          }}
          #calendar-card .cal-dot {{ background: {p['accent']}; border-radius: 99px; min-width: 4px; min-height: 4px; }}
          #calendar-card .cal-dot-spacer {{ min-width: 4px; min-height: 4px; }}
          #calendar-card .cal-event-row {{ padding: 4px 0; }}
          #calendar-card .cal-event-bar {{ border-radius: 2px; min-width: 3px; }}
        """.encode('utf-8'))

    def _build_gtk(self, monitor):
        import gi
        gi.require_version('Gdk', '3.0')
        gi.require_version('Gtk', '3.0')
        gi.require_version('GtkLayerShell', '0.1')
        from gi.repository import Gdk, Gtk, GtkLayerShell as Layer

        win = self.window = Gtk.Window()
        win.set_title('Calendar Popover')
        win.set_name('clock-calendar-overlay')
        visual = win.get_screen().get_rgba_visual()
        if visual:
            win.set_visual(visual)
        Layer.init_for_window(win)
        Layer.set_namespace(win, 'lumenstep-calendar')
        Layer.set_monitor(win, monitor)
        Layer.set_layer(win, Layer.Layer.OVERLAY)
        Layer.set_keyboard_mode(win, Layer.KeyboardMode.EXCLUSIVE)
        Layer.set_exclusive_zone(win, -1)
        for edge in (Layer.Edge.TOP, Layer.Edge.BOTTOM, Layer.Edge.LEFT, Layer.Edge.RIGHT):
            Layer.set_anchor(win, edge, True)

        self._style_gtk()
        Gtk.StyleContext.add_provider_for_screen(win.get_screen(), self.css, 856)
        win.connect('destroy', lambda *_: Gtk.StyleContext.remove_provider_for_screen(win.get_screen(), self.css))
        win.connect('key-press-event', self._on_key)

        backdrop = Gtk.EventBox()
        backdrop.set_visible_window(False)
        backdrop.connect('button-press-event', self._on_backdrop_press)
        win.add(backdrop)

        layout = Gtk.Box(orientation=Gtk.Orientation.VERTICAL)
        backdrop.add(layout)
        top_row = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL)
        top_row.set_margin_top(44)
        top_row.set_margin_end(8)
        top_row.set_margin_start(8)
        layout.pack_start(top_row, False, False, 0)

        self.card = Gtk.EventBox()
        self.card.set_name('calendar-card')
        self.card.set_size_request(min(360, max(280, monitor.get_geometry().width - 16)), -1)
        self.card.connect('button-press-event', lambda *_: True)
        top_row.pack_end(self.card, False, False, 0)

        self.content = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=10)
        self.content.set_margin_top(16)
        self.content.set_margin_bottom(16)
        self.content.set_margin_start(16)
        self.content.set_margin_end(16)
        self.card.add(self.content)
        self._render_gtk()
        win.show_all()

    def _on_backdrop_press(self, _widget, _event):
        self.hide()
        return True

    def _on_key(self, _widget, event):
        from gi.repository import Gdk

        if event.keyval == Gdk.KEY_Escape:
            self.hide()
            return True
        if event.keyval in (Gdk.KEY_Left, Gdk.KEY_Right, Gdk.KEY_Up, Gdk.KEY_Down):
            delta = {
                Gdk.KEY_Left: -1,
                Gdk.KEY_Right: 1,
                Gdk.KEY_Up: -7,
                Gdk.KEY_Down: 7,
            }[event.keyval]
            self.selected_day = self.selected_day + timedelta(days=delta)
            self.year, self.month = self.selected_day.year, self.selected_day.month
            self._render_gtk()
            return True
        return False

    def _render_gtk(self):
        from gi.repository import Gtk, Pango

        if self.window is None:
            return
        self._style_gtk()
        for child in self.content.get_children():
            self.content.remove(child)

        st = self.state()

        # Header: full date & timezone
        head = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=2)
        date_lbl = Gtk.Label(label=st['fullDate'], xalign=0)
        date_lbl.get_style_context().add_class('cal-date')
        tz_lbl = Gtk.Label(label=st['tzLabel'], xalign=0)
        tz_lbl.get_style_context().add_class('cal-tz')
        head.pack_start(date_lbl, False, False, 0)
        head.pack_start(tz_lbl, False, False, 0)
        self.content.pack_start(head, False, False, 0)

        # Month navigation bar
        nav = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=6)
        month_lbl = Gtk.Label(label=st['monthTitle'], xalign=0)
        month_lbl.get_style_context().add_class('cal-month')
        nav.pack_start(month_lbl, True, True, 0)

        for label_text, a11y, action in (
            ('\u2039', 'Previous month', 'prevMonth'),
            ('Today', 'Jump to today', 'today'),
            ('\u203a', 'Next month', 'nextMonth'),
        ):
            btn = Gtk.Button(label=label_text)
            btn.get_style_context().add_class('cal-nav')
            btn.get_accessible().set_name(a11y)
            btn.connect('clicked', lambda _, act=action: (self._apply_action(act), self._render_gtk()))
            nav.pack_start(btn, False, False, 0)
        self.content.pack_start(nav, False, False, 0)

        # 6x7 Sunday-first month grid
        grid = Gtk.Grid()
        grid.set_row_spacing(2)
        grid.set_column_spacing(2)
        grid.set_column_homogeneous(True)
        for col, wd in enumerate(st['weekdays']):
            lbl = Gtk.Label(label=wd)
            lbl.get_style_context().add_class('cal-weekday')
            grid.attach(lbl, col, 0, 1, 1)
        for idx, cell in enumerate(st['cells']):
            row, col = divmod(idx, 7)
            btn = Gtk.Button()
            btn.get_style_context().add_class('cal-day')
            if not cell['inMonth']:
                btn.get_style_context().add_class('other-month')
            if cell['isToday']:
                btn.get_style_context().add_class('today')
            if cell['isSelected']:
                btn.get_style_context().add_class('selected')
            box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=1, valign=Gtk.Align.CENTER)
            box.pack_start(Gtk.Label(label=str(cell['day'])), False, False, 0)
            dot = Gtk.Box(halign=Gtk.Align.CENTER)
            dot.get_style_context().add_class('cal-dot' if cell['hasEvents'] else 'cal-dot-spacer')
            box.pack_start(dot, False, False, 0)
            btn.add(box)
            btn.get_accessible().set_name(cell['date'])
            btn.connect('clicked', lambda _, iso=cell['date']: (self._apply_action('selectDay', iso), self._render_gtk()))
            grid.attach(btn, col, row + 1, 1, 1)
        self.content.pack_start(grid, False, False, 0)

        divider = Gtk.Box()
        divider.get_style_context().add_class('cal-divider')
        self.content.pack_start(divider, False, False, 0)

        # Selected day heading & agenda list
        heading = Gtk.Label(label=st['selectedHeading'], xalign=0)
        heading.get_style_context().add_class('cal-heading')
        self.content.pack_start(heading, False, False, 0)

        if not st['events']:
            empty = Gtk.Label(label=st['emptyText'], xalign=0)
            empty.get_style_context().add_class('cal-muted')
            self.content.pack_start(empty, False, False, 0)
        else:
            for ev in st['events']:
                row_box = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=8)
                row_box.get_style_context().add_class('cal-event-row')
                swatch = Gtk.DrawingArea()
                swatch.set_size_request(3, 28)
                color_hex = ev['color']

                def draw_bar(_area, ctx, hex_c=color_hex):
                    r = int(hex_c[1:3], 16) / 255.0
                    g = int(hex_c[3:5], 16) / 255.0
                    b = int(hex_c[5:7], 16) / 255.0
                    ctx.set_source_rgb(r, g, b)
                    ctx.rectangle(0, 2, 3, max(12, _area.get_allocated_height() - 4))
                    ctx.fill()
                    return True

                swatch.connect('draw', draw_bar)
                row_box.pack_start(swatch, False, False, 0)

                text_col = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=1)
                title_lbl = Gtk.Label(label=ev['title'], xalign=0)
                title_lbl.set_ellipsize(Pango.EllipsizeMode.END)
                title_lbl.get_style_context().add_class('cal-event-title')
                meta_text = ev['time'] + (f" \u00b7 {ev['location']}" if ev['location'] else '')
                meta_lbl = Gtk.Label(label=meta_text, xalign=0)
                meta_lbl.set_ellipsize(Pango.EllipsizeMode.END)
                meta_lbl.get_style_context().add_class('cal-event-meta')
                text_col.pack_start(title_lbl, False, False, 0)
                text_col.pack_start(meta_lbl, False, False, 0)
                row_box.pack_start(text_col, True, True, 0)
                self.content.pack_start(row_box, False, False, 0)
            if st['moreCount'] > 0:
                more = Gtk.Label(label=f"+{st['moreCount']} more in Calendar", xalign=0)
                more.get_style_context().add_class('cal-muted')
                self.content.pack_start(more, False, False, 0)

        # Compact Focus Session row (zero vertical shift between idle and active)
        focus_div = Gtk.Box()
        focus_div.get_style_context().add_class('cal-divider')
        self.content.pack_start(focus_div, False, False, 0)

        focus_st = st.get('focus') if isinstance(st.get('focus'), dict) else {'active': False}
        focus_row = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=6)
        if focus_st.get('active'):
            focus_lbl = Gtk.Label(label=str(focus_st.get('label') or 'Focus'), xalign=0)
            focus_lbl.set_ellipsize(Pango.EllipsizeMode.END)
            focus_lbl.get_style_context().add_class('cal-focus-active')
            focus_row.pack_start(focus_lbl, True, True, 0)

            ext_btn = Gtk.Button(label='+15m')
            ext_btn.get_style_context().add_class('cal-focus')
            ext_btn.set_sensitive(bool(focus_st.get('canExtend', True)))
            ext_btn.get_accessible().set_name('Extend Focus session by 15 minutes')
            ext_btn.connect('clicked', lambda *_: (self._apply_action('focusExtend'), self._render_gtk()))
            focus_row.pack_start(ext_btn, False, False, 0)

            end_btn = Gtk.Button(label='End')
            end_btn.get_style_context().add_class('cal-focus')
            end_btn.get_accessible().set_name('End Focus session')
            end_btn.connect('clicked', lambda *_: (self._apply_action('focusStop'), self._render_gtk()))
            focus_row.pack_start(end_btn, False, False, 0)
        else:
            focus_lbl = Gtk.Label(label='Focus', xalign=0)
            focus_lbl.get_style_context().add_class('cal-heading')
            focus_row.pack_start(focus_lbl, True, True, 0)

            for btn_label, a11y_name, act in (
                ('Focus 25m', 'Start 25 minute Focus session', 'focusStart25'),
                ('45m', 'Start 45 minute Focus session', 'focusStart45'),
            ):
                fbtn = Gtk.Button(label=btn_label)
                fbtn.get_style_context().add_class('cal-focus')
                fbtn.get_accessible().set_name(a11y_name)
                fbtn.connect('clicked', lambda _, a=act: (self._apply_action(a), self._render_gtk()))
                focus_row.pack_start(fbtn, False, False, 0)
        self.content.pack_start(focus_row, False, False, 0)

        open_btn = Gtk.Button(label='Open Calendar')
        open_btn.get_style_context().add_class('cal-open')
        open_btn.connect('clicked', lambda *_: self.open_calendar_app())
        self.content.pack_start(open_btn, False, False, 2)
        self.content.show_all()
