# SPDX-License-Identifier: GPL-2.0-or-later
"""Read the shell's live notification history without exporting sender capabilities."""
import json
import os
import re
import secrets
import weakref

from capture_cli import REPLY_LIMIT
from demo_mode import private_window
from terminal_mcp import redact_terminal_scrollback


_SECTIONS = ('Needs attention', 'New', 'Later', 'Quiet', 'Earlier')
_CODE = re.compile(r'\b(?:otp|2fa|mfa|passcode|one[- ]time|(?:verification|security|login|sign[- ]?in|'
                   r'authentication|confirmation) code|code(?: is)?[ :\-]+\d{4,8}|\d{4,8} is your code)\b', re.I)
_revisions = {}


def _identity(entry):
    # A replacement may have exactly the same sender, ID, time and text.
    # Bind to the live object as well as changes the store makes in place.
    key = id(entry)
    state = (entry.section, entry.seen, entry.snoozed_until, entry.when, entry.name, entry.summary, entry.body)
    current = _revisions.get(key)
    if not current or current[0]() is not entry or current[1] != state:
        ref = weakref.ref(entry, lambda _: _revisions.pop(key, None))
        current = _revisions[key] = (ref, state, secrets.token_urlsafe(16))
    return current[2]


def _allowed(desktop):
    # Demo Mode exceptions apply only to the shell's own surfaces.
    return (not os.getenv('LUMEN_MCP_SESSION_TOKEN')
            and desktop.capture.locked() is False
            and desktop.file_manager._session_modal_blocking() is False
            and desktop.notifications.private() is False)


def _visible(entry):
    return (not entry.transient and not private_window(entry.source, entry.summary)
            and not private_window(entry.name, entry.summary))


def _text(value, limit):
    line = ''.join(c for c in value if c.isprintable() or c in '\t\n')
    line = redact_terminal_scrollback(' '.join(line.split()))
    return line if len(line) <= limit else line[:limit-1] + '…'


def _row(entry):
    app = _text(entry.name, 80)
    summary = _text(entry.summary, 512)
    body = _text(entry.body, 3500)
    # Some senders put the credential label and the value in different fields.
    joined = ' '.join((app, summary, body))
    if _CODE.search(joined) or redact_terminal_scrollback(joined) != joined:
        app, summary, body = 'Private', 'Verification message hidden', ''
    return dict(app=app, summary=summary, body=body, section=entry.section,
                when=entry.when.strftime('%b %d %H:%M'),
                back=entry.snoozed_until.strftime('%b %d %H:%M') if entry.snoozed_until else '')


def _order(entry):
    return (_SECTIONS.index(entry.section), not entry.hazard_key, entry.snoozed_until)


def handle(desktop, args):
    """Main-loop only. The client filters locally and requests only changed rows."""
    if not _allowed(desktop):
        return dict(redacted=True)
    store = desktop.notifications
    live = {_identity(e): e for e in reversed(store.entries.values()) if _visible(e)}
    if not args:
        missed = {e.id for e in store.quiet_entries()}
        result = dict(order=sorted(live, key=lambda key: _order(live[key])),
                      missed=[key for key, e in live.items() if e.id in missed],
                      dnd=store.dnd)
    elif args[0] == 'read' and 2 <= len(args) <= 49:
        # SEQPACKET has a hard reply limit, even for JSON-escaped wide glyphs.
        rows, size, consumed = {}, 256, 0
        for key in args[1:]:
            if key in live:
                row = _row(live[key])
                size += len(json.dumps({key: row}))
                if size > REPLY_LIMIT:
                    break
                rows[key] = row
            consumed += 1
        result = dict(rows=rows, consumed=consumed)
    elif args[0] == 'dismiss' and len(args) == 2:
        target = live.get(args[1])
        if not _allowed(desktop):
            return dict(redacted=True)
        if not target or target.attention or not store.live(target) or _identity(target) != args[1]:
            return dict(dismissed=False)
        store.close(target)
        return dict(dismissed=True)
    else:
        raise ValueError('Invalid inbox request.')
    return result if _allowed(desktop) else dict(redacted=True)
