# SPDX-License-Identifier: GPL-2.0-or-later
"""Small, read-only sources for Home. Only selected project roots live beyond a snapshot."""
from datetime import datetime, timedelta
from itertools import islice
import os
from pathlib import Path
import re
import stat

import console_cli
from console_recall import public_path
import console_tabs
from terminal_mcp import redact_terminal_scrollback


def title(value):
    if isinstance(value, str):
        return console_cli.clean(redact_terminal_scrollback(value[:256])).strip()
    return ''


def _identity(root):
    try:
        info = root.lstat()
        if stat.S_ISDIR(info.st_mode):
            return info.st_dev, info.st_ino
    except OSError:
        pass


def remember_project(view):
    """Called after /project succeeds. Never infer projects from arbitrary command history."""
    root = view.project_root
    if (not root or os.getenv('LUMEN_MCP_SESSION_TOKEN') or getattr(view, 'hide_suggestions', False)
            or not public_path(root, Path.home())):
        return
    ident = _identity(root)
    if ident:
        owner = getattr(view, 'workspace', None) or view
        previous = getattr(owner, 'recent_projects', [])
        owner.recent_projects = [(root, ident)] + [item for item in previous if item[0] != root][:4]


def projects(view):
    owner = getattr(view, 'workspace', None) or view
    return [(root, ident) for root, ident in getattr(owner, 'recent_projects', [])
            if _identity(root) == ident]


def layouts():
    """Use the same private file and view allowlist checks as /tabs open."""
    try:
        names = console_tabs.names()
    except (OSError, ValueError):
        return
    for name in names:
        try:
            layout = console_tabs.saved('open', name)
        except (OSError, ValueError):
            continue
        yield name, tuple(map(tuple, layout))


def jobs(data):
    items = data.get('jobs')
    if not isinstance(items, list):
        return
    seen = set()
    for job in items[:40]:
        if not isinstance(job, dict):
            continue
        ident = job.get('id')
        if (not isinstance(ident, str) or not re.fullmatch(r'[a-zA-Z0-9_-]{1,64}', ident)
                or ident in seen):
            continue
        seen.add(ident)
        percent = job.get('percent')
        detail = title(job.get('app'))
        if job.get('stopping'):
            detail = 'Canceling'
        elif type(percent) is int and 0 <= percent <= 100:
            detail = f'{percent}%'
        command = '/jobs show ' + ident if job.get('can_show') is True else '/jobs'
        yield title(job.get('label')) or 'Activity', command, detail, ident


def upcoming():
    """Local Calendar only. Cap the directory walk, input bytes and date range before parsing."""
    try:
        import clock_calendar
        home = Path.home()
        folder = home/'GNUstep/Library/LumenCalendar/Stores'
        defaults = home/'GNUstep/Defaults'
        if (folder.resolve(strict=True) != folder or defaults.resolve() != defaults
                or any((defaults/name).is_symlink() for name in ('LumenCalendar.plist', 'SimpleAgenda.plist'))):
            return []
        hidden = clock_calendar._read_hidden_calendars(home)
        now = datetime.now()
        today = now.date()
        last = today + timedelta(days=6)
        events = []
        remaining = 512 * 1024
        with os.scandir(folder) as entries:
            for entry in islice(entries, 64):
                path = Path(entry.path)
                if (path.name.startswith('.') or path.suffix.lower() != '.ics'
                        or 'local:' + path.stem in hidden):
                    continue
                info = entry.stat(follow_symlinks=False)
                if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid()
                        or info.st_nlink != 1 or info.st_size > remaining):
                    continue
                remaining -= info.st_size
                try:
                    events.extend(clock_calendar._parse_ics_file(path, path.stem, '', today, last))
                except (ValueError, OverflowError):
                    continue
    except (ImportError, OSError, ValueError, RuntimeError, OverflowError):
        return []

    upcoming = []
    seen = set()
    for event in sorted(events, key=lambda e: e['start']):
        start = event['start']
        if start < now and not event['allDay']:
            continue
        days = (start.date() - today).days
        day = 'Today' if days <= 0 else 'Tomorrow' if days == 1 else start.strftime('%a')
        when = day + (' · All day' if event['allDay'] else start.strftime(' %H:%M'))
        name = title(event['title']) or 'Untitled event'
        # Calendar opens at the app level. Collapse indistinguishable rows so
        # each selection still has exactly one identity across refreshes.
        ident = event['calendar'], start, name, event['allDay']
        if ident in seen:
            continue
        seen.add(ident)
        upcoming.append((name, when, ident))
        if len(upcoming) == 4:  # Three visible rows and a "more" indicator.
            break
    return upcoming
