# SPDX-License-Identifier: GPL-2.0-or-later
"""Bounded, read-only snapshots of local Calendar and Mail. No index refresh or account service."""
from dataclasses import dataclass
from datetime import datetime, timedelta
from email.utils import parsedate_to_datetime
import hashlib
from itertools import islice
import os
from pathlib import Path
import plistlib
import re
import stat
import time

import clock_calendar as calendar
from console_find import _folder
from console_recall import public_path
import lumen_mcp
import recall
from terminal_mcp import redact_terminal_scrollback


def clean(value, limit=240):
    text = redact_terminal_scrollback(value[:4096])
    return recall._one_line(recall._strip_url_secrets(text), limit)


def _read(fd, name, limit, *, tail=False):
    source = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=fd)
    with os.fdopen(source, 'rb') as stream:
        info = os.fstat(source)
        if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid()
                or info.st_nlink != 1 or info.st_mode & 0o022):
            raise ValueError('Unsafe store.')
        if info.st_size > limit:
            if not tail:
                raise ValueError('Store too large.')
            stream.seek(-limit, os.SEEK_END)
        data = stream.read(limit + 1)
        if len(data) != min(limit, info.st_size) or os.fstat(source).st_ctime_ns != info.st_ctime_ns:
            raise ValueError('Store changed.')
        return data, info.st_size > limit


def _plist(fd, name):
    try:
        raw, _ = _read(fd, name, 1024 * 1024)
    except FileNotFoundError:
        return {}
    try:
        data = plistlib.loads(raw)
    except Exception:
        # The plist decoder can fail in XML, binary or date parsing.
        raise ValueError('Invalid preferences.') from None
    if not isinstance(data, dict):
        raise ValueError('Invalid preferences.')
    return data


def _hidden(home):
    try:
        with _folder(home/'GNUstep/Defaults') as fd:
            for name in ('LumenCalendar.plist', 'SimpleAgenda.plist'):
                hidden = _plist(fd, name).get('LumenCalendarHidden')
                if hidden is not None:
                    if not isinstance(hidden, list) or not all(isinstance(s, str) for s in hidden):
                        raise ValueError('Invalid calendar visibility.')
                    return set(hidden)
    except FileNotFoundError:
        pass
    return set()


@dataclass(frozen=True)
class Event:
    identity: str
    start: datetime
    end: datetime
    all_day: bool
    title: str
    place: str
    notes: str
    guests: str
    store: str

    def on(self, day):
        return self.start.date() <= day <= (self.end - timedelta(seconds=1)).date()


def _events(raw, source, today):
    # Reuse Recall's component parser (including folded lines and nested alarms)
    # and the clock's date and recurrence rules. Native stores use local or UTC.
    records = recall._components(raw, 'VEVENT')
    first = recall._first
    shadowed = set()
    for rec in records:
        match = calendar._OCCURRENCE_UID_RE.match(first(rec, 'UID'))
        if match:
            shadowed.add((match[2], match[1]))
    tomorrow = today + timedelta(days=1)
    for rec in records:
        if first(rec, 'STATUS').upper() == 'CANCELLED':
            continue
        start, all_day = calendar._parse_ical_date(first(rec, 'DTSTART'))
        if start is None:
            raise ValueError('Missing start time.')
        end, _ = calendar._parse_ical_date(first(rec, 'DTEND'))
        minutes = calendar._parse_ics_duration_minutes(first(rec, 'DURATION'))
        span = end-start if end and end > start else timedelta(minutes=minutes or (1440 if all_day else 60))
        rule = calendar._parse_rrule(first(rec, 'RRULE'))
        if first(rec, 'RRULE') and not rule:
            raise ValueError('Unsupported repeat rule.')
        occurrences = [start]
        if rule:
            occurrences = calendar._expand_recurrence(start, rule, today-timedelta(days=span.days+1), tomorrow)
        excluded = {calendar._parse_ical_date(s)[0] for values in rec.get('EXDATE', ()) for s in values.split(',')}
        for when in occurrences:
            if (when in excluded or (first(rec, 'UID'), when.date().isoformat()) in shadowed
                    or when.date() > tomorrow or when+span <= datetime.combine(today, datetime.min.time())):
                continue
            guests = ', '.join(re.sub('^mailto:', '', s, flags=re.I) for s in rec.get('ATTENDEE', ())[:8])
            identity = hashlib.sha256(first(rec, 'UID').encode()).hexdigest()
            yield Event(identity, when, when+span, all_day, clean(first(rec, 'SUMMARY')) or 'Untitled event',
                        clean(first(rec, 'LOCATION')), clean(first(rec, 'DESCRIPTION'), 1000),
                        clean(guests), clean(source))


def agenda(today):
    home = Path.home()
    hidden = _hidden(home)
    results = []
    partial = False
    remaining = 1024 * 1024
    deadline = time.monotonic()+.25
    with _folder(home/'GNUstep/Library/LumenCalendar/Stores') as fd, os.scandir(fd) as entries:
        for i, entry in enumerate(entries):
            if i >= 64 or time.monotonic() >= deadline:
                partial = True
                break
            name = entry.name
            if name.startswith('.') or not name.lower().endswith('.ics') or 'local:'+name[:-4] in hidden:
                continue
            try:
                raw, _ = _read(fd, name, remaining)
                remaining -= len(raw)
                upper = raw.upper()
                if (upper.count(b'BEGIN:VEVENT') >= recall.MAX_STORE_RECORDS
                        or b'TZID=' in upper or upper.count(b'RRULE:') > 64):
                    partial = True
                    continue
                for event in _events(raw, name[:-4], today):
                    results.append(event)
                    if len(results) == 512 or time.monotonic() >= deadline:
                        partial = True
                        break
                if len(results) == 512:
                    break
            except (OSError, ValueError, OverflowError):
                partial = True
    return sorted(set(results), key=lambda e: (e.start, e.title, e.store)), partial


@dataclass(frozen=True)
class Message:
    subject: str
    sender: str
    body: str
    date: str
    folder: str
    unread: bool
    stamp: float
    identity: str


def _message(raw, name, flags, index):
    headers = re.split(rb'\r?\n\r?\n', raw, maxsplit=1)[0]
    if not re.search(rb'(?im)^(?:From|Subject|Message-ID):', headers):
        raise ValueError('Not a mail message.')
    msg = lumen_mcp.parse_mail_message(raw)
    if re.search(rb'(?im)^Content-Disposition:[ \t]*attachment', headers):
        msg['body'] = ''
    status = re.search(rb'(?im)^Status:[ \t]*([a-z]+)', headers)
    unread = not (status and re.search(rb'[RO]', status[1], re.I))
    key = msg['message_id'] or ('idx:' + str(index) if index is not None else '')
    if not key and flags:
        raise ValueError('Cannot resolve flags for a partial mailbox.')
    override = flags.get(key, {})
    if not isinstance(override, dict) or type(override.get('unread', unread)) is not bool:
        raise ValueError('Invalid mail flags.')
    try:
        stamp = parsedate_to_datetime(msg['date']).timestamp()
    except (ValueError, TypeError, OverflowError, OSError):
        stamp = 0
    return Message(clean(msg['subject']), clean(msg['from']), clean(msg['body'], 1200), clean(msg['date']),
                   clean(name), override.get('unread', unread), stamp, hashlib.sha256(raw).hexdigest())


def matches(msg, query):
    """'from Sarah about the project' requires Sarah in the sender, never merely in the body."""
    sender = re.fullmatch(r'from (.+?)(?: about (?:the )?(.+))?', query, re.I)
    if sender:
        if not all(word in msg.sender.casefold() for word in sender[1].casefold().split()):
            return False
        query = sender[2] or ''
    text = ' '.join((msg.subject, msg.sender, msg.body)).casefold()
    return all(word in text for word in query.casefold().split())


def mail(personal):
    home = Path.home()
    override = os.getenv('LUMEN_MAIL_LOCAL_DIR')
    roots = [Path(override)] if override else [home/'Mailboxes', home/'GNUstep/Library/LumenMail/Mailboxes']
    if not personal and not override:
        roots.insert(0, Path('/tmp/Mailboxes'))
    for root in roots:
        if '..' in root.parts or not public_path(root, home):
            raise ValueError('Invalid mailbox location.')
        try:
            with _folder(root) as fd:
                if os.fstat(fd).st_uid != os.getuid():
                    raise ValueError('Mailbox unavailable.')
                return _mailboxes(root, fd)
        except FileNotFoundError:
            continue
    raise ValueError('No local mailboxes.')


def _mailboxes(root, fd):
    flags = _plist(fd, '.lumen-flags.plist')
    with os.scandir(fd) as entries:
        names = [e.name for e in islice(entries, 65)]
    partial = len(names) > 64
    remaining = recall.MAX_MAILBOX_TAIL
    items = {}
    deadline = time.monotonic() + .35
    for name in sorted(names[:64], key=lambda n: (n.casefold() != 'inbox', n)):
        if (not public_path(root/name, Path.home()) or name.lower() in ('drafts', 'trash', 'sent', 'junk', 'spam')
                or name.endswith(('.msf', '.lock', '.json', '.plist'))):
            continue
        if remaining <= 0:
            partial = True
            break
        try:
            raw, tail = _read(fd, name, remaining, tail=True)
            remaining -= len(raw)
            if tail:
                partial = True
                start = lumen_mcp._MBOX_SEPARATOR.search(raw, 1)
                raw = raw[start.start():] if start else b''
            if not isinstance(flags.get(name, {}), dict):
                raise ValueError('Invalid mail flags.')
        except (ValueError, OSError):
            partial = True
            continue
        for index, start, end in reversed(lumen_mcp.split_mbox(raw)):
            if len(items) >= recall.MAX_MESSAGES or time.monotonic() >= deadline:
                partial = True
                remaining = 0
                break
            try:
                if end-start > 256*1024:
                    partial = True
                    continue
                msg = _message(raw[start:end], name, flags.get(name, {}), None if tail else index)
            except Exception:
                # MIME decoders can raise a variety of errors on untrusted data.
                partial = True
                continue
            items[name, msg.identity] = msg
    return sorted(items.values(), key=lambda m: -m.stamp), partial
