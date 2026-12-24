# SPDX-License-Identifier: GPL-2.0-or-later
"""The console's read-only Recall query and exact-record activation boundary."""
import hashlib
import json
from pathlib import Path
import re
import sqlite3

from terminal_mcp import is_credential_path, redact_terminal_scrollback

RECORDS = ('event', 'contact', 'mail')
KINDS = ('note', 'pdf', *RECORDS)
_SECRET = re.compile(r'token|secret|credential|password|oauth|cookie|\bauth\b|\.(pem|key|p12|pfx|kdbx?)$', re.I)


def public_path(path, home):
    text = str(path)
    return (path.is_absolute() and text.isprintable() and len(text) <= 512
            and not any(part.startswith('.') for part in path.parts)
            and not _SECRET.search(text) and redact_terminal_scrollback(text) == text
            and not is_credential_path(path, home))


def handle(desktop, args):
    """Never accept an action, app, record ID or path from the client."""
    import recall
    if len(args) not in (2, 3) or args[1] not in ('', 'files', *KINDS):
        raise ValueError('Invalid Find request.')
    query, kind, *target = args
    if not query.isprintable() or len(query) > 128 or redact_terminal_scrollback(query) != query:
        raise ValueError('Invalid Find query.')
    actions = desktop.clipboard.actions

    def allowed():
        return (actions.personal and not desktop.notifications.private()
                and actions._search_allowed(query))

    if not allowed():
        return dict(redacted=True)
    kinds = recall.FILE_KINDS if kind == 'files' else ([kind] if kind else KINDS)
    try:
        hits = recall.search_desktop_recall(query, runtime_dir=actions.runtime, personal=True,
                                            kinds=kinds, limit=24,
                                            refresh=False, cached_only=True)
    except (sqlite3.Error, OSError, ValueError, RuntimeError):
        raise ValueError('Recall unavailable.') from None
    if not allowed():
        return dict(redacted=True)
    results = []
    for hit in hits:
        source = hit['kind']
        if source not in KINDS:
            continue
        row = {key: redact_terminal_scrollback(hit[key]) for key in ('title', 'subtitle', 'snippet')}
        row['kind'] = source
        if source in RECORDS:
            record = hit['item_id']
            if (not record or not record.isprintable() or record.startswith('-')
                    or len(record) > 512 or redact_terminal_scrollback(record) != record):
                continue
            # Do not expose message IDs, accept arbitrary app arguments, or
            # activate a replacement with a reused ID and a changed excerpt.
            row['id'] = hashlib.sha256(json.dumps([row, record], sort_keys=True).encode()).hexdigest()
            if target == [row['id']]:
                if not allowed():
                    return dict(redacted=True)
                outcome = recall.outcome_for_hit(hit)
                outcome.pop('query', None)
                result = recall.activate_deep_link_outcome(outcome, desktop=desktop, lock_path=actions.lock_path)
                return dict(opened=bool(result.get('ok')))
        elif public_path(Path(hit['path']), Path.home()):
            row['path'] = hit['path']
        else:
            continue
        results.append(row)
    return dict(opened=False) if target else dict(results=results)
