# SPDX-License-Identifier: GPL-2.0-or-later
"""Shell-owned Focus controls and one-shot local reminders for the interactive console."""
import hashlib
import json
import os
from pathlib import Path
import re
import secrets
import time

import console_storage as storage
from capture_cli import REPLY_LIMIT
from terminal_mcp import redact_terminal_scrollback

_LIMIT = 128
_BYTES = REPLY_LIMIT - 1024  # Leave space for the response envelope and revision.
_CHANGED = 'Changed elsewhere. Refresh and review again.'


def _directory(create=False):
    root = Path(os.getenv('XDG_STATE_HOME') or Path.home()/'.local/state')
    return storage.private_directory(root/'lumenstep'/'today', 'reminder', create=create, nonblocking=True)


def validate(text):
    if (not isinstance(text, str) or not 1 <= len(text) <= 240 or text.strip() != text
            or not text.isprintable() or redact_terminal_scrollback(text) != text):
        raise ValueError('Use 1–240 printable characters without credentials.')


def _read(fd):
    raw, info = storage.read(fd, 'items', 'reminder', _BYTES)
    if raw is None:
        return [], 'empty'
    try:
        if len(raw) > _BYTES:
            raise ValueError
        items = json.loads(raw)
        if not isinstance(items, list) or len(items) > _LIMIT:
            raise ValueError
        seen = set()
        for item in items:
            if (not isinstance(item, dict) or set(item) != {'id', 'text', 'due', 'claimed'}
                    or not re.fullmatch('[0-9a-f]{24}', item['id']) or item['id'] in seen
                    or type(item['claimed']) is not bool or type(item['due']) is not int
                    or not 0 <= item['due'] < 10**10):
                raise ValueError
            validate(item['text'])
            seen.add(item['id'])
    except (ValueError, TypeError, RecursionError):
        raise ValueError('Cannot read local tasks. Check items.json.') from None
    return items, f'{info.st_ino}-{info.st_ctime_ns}'


def _save(fd, items, revision):
    raw = json.dumps(items).encode()  # Same escaping as ConsoleServer replies.
    if len(raw) > _BYTES or len(items) > _LIMIT:
        raise ValueError('Complete a task to make room.')
    storage.publish(fd, 'items', raw, replace=revision != 'empty')


def _allowed(desktop):
    return (not os.getenv('LUMEN_MCP_SESSION_TOKEN') and not desktop.capture.locked()
            and desktop.notifications.private() is False)


def _focus(controller):
    state = controller.status()
    if not state['active']:
        return dict(active=False)
    # The controller changes this deadline on restart, extend and resume. Keep
    # scene receipts and media details out of the console. Only stop plain timers.
    revision = hashlib.sha256(repr((controller._end_mono, state['duration_minutes'],
                                    state['title'], state['quiet'])).encode()).hexdigest()
    simple = not (state['scene'] or state['play_music'] or state['started_music'] or state['paused'])
    return dict(active=True, remaining=state['remaining_seconds'], quiet=state['quiet'],
                title=redact_terminal_scrollback(state['title']), revision=revision if simple else '')


def handle(desktop, args):
    if not _allowed(desktop):
        raise ValueError('Today requires a private desktop.')
    if args == ['focus']:
        return _focus(desktop.focus_session)
    if len(args) == 2 and args[0] in ('start', 'stop'):
        controller = desktop.focus_session
        state = _focus(controller)
        if args[0] == 'start' and not state['active'] and re.fullmatch(r'[1-9][0-9]{0,2}', args[1]):
            controller.start(duration_minutes=int(args[1]), quiet=True)
        elif args[0] == 'stop' and args[1] and state.get('revision') == args[1]:
            controller.stop()
        else:
            raise ValueError(_CHANGED)
        return _focus(controller)
    if args == ['items']:
        with _directory() as fd:
            items, revision = _read(fd)
        return dict(items=items, revision=revision)
    if len(args) == 4 and args[0] == 'add':
        validate(args[3])
        if not re.fullmatch('[0-9]{1,10}', args[2]):
            raise ValueError('Check the reminder time.')
        due = int(args[2])
        if due and not time.time() < due <= time.time() + 7*86400:
            raise ValueError('Choose a future time this week.')
    elif len(args) != 3 or args[0] != 'done':
        raise ValueError('Unknown Today action.')
    with _directory(create=args[0] == 'add') as fd:
        items, revision = _read(fd)
        if args[1] != revision or not _allowed(desktop):
            raise ValueError(_CHANGED)
        if args[0] == 'add':
            items.append(dict(id=secrets.token_hex(12), text=args[3], due=due, claimed=False))
        else:
            item = next((i for i in items if i['id'] == args[2]), None)
            if item is None:
                raise ValueError(_CHANGED)
            items.remove(item)
        _save(fd, items, revision)
    return dict(saved=True)


def tick(desktop):
    """Claim before posting. Missed reminders stay visible until marked done."""
    try:
        if not _allowed(desktop):
            return True
        with _directory() as fd:
            if fd is None:
                return True
            items, revision = _read(fd)
            now = time.time()
            due = [i for i in items if not i['claimed'] and 0 < i['due'] <= now]
            if not due or not _allowed(desktop):
                return True
            for item in due:
                item['claimed'] = True
            _save(fd, items, revision)
        # No task text in notification history or on a screen that starts
        # sharing between our check and delivery. Honor ordinary quiet policy.
        title = 'Reminder due' if len(due) == 1 else f'{len(due)} reminders due'
        desktop.notifications.notify(None, 'Lumen', 0, '', title, 'Open /today reminders in Lumen.',
                                     [], {'desktop-entry': 'org.lumenstep.lumen',
                                          'x-lumenstep-reminder': due[0]['id']}, -1)
    except (OSError, RuntimeError, ValueError, OverflowError):
        # An unreadable store, a busy writer or a full history must never
        # disable the shell timer. Never log personal content or paths.
        pass
    return True
