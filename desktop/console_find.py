# SPDX-License-Identifier: GPL-2.0-or-later
"""Local, metadata-only desktop search. The query never leaves this panel."""
from collections import Counter
import curses
from itertools import islice
import os
from pathlib import Path
import time

import console_cli
import console_lists as lists
from console_rich import clip, width
from console_sessions import _THREAD
import console_workflows as workflows
from terminal_mcp import redact_terminal_scrollback


# The verb is also the section key. Labels never become command arguments.
_GROUPS = {
    'windows': ('Windows', 'Focus'), 'files': ('Files', 'Reveal'),
    'open': ('Applications', 'Launch'), 'settings': ('Settings', 'Open'),
    'chat': ('Conversations', 'Resume'), 'run': ('Workflows', 'Review'),
}
_SOURCES = {'windows': ('windows', 'windows'), 'open': ('apps', 'apps'),
            'settings': ('settings', 'pages'), 'chat': ('chats', 'threads')}
_ERRORS = (OSError, RuntimeError, ValueError, KeyError, TypeError)
_UNAVAILABLE = 'Desktop unavailable'
_HIDDEN = 'Hidden while sharing'


def _text(value):
    if not isinstance(value, str):
        return ''
    return console_cli.clean(redact_terminal_scrollback(value[:512])).strip()


def _safe(value):
    return isinstance(value, str) and value and value == _text(value)


def _private(data):
    return (not isinstance(data, dict) or data.get('sharing', False) is not False
            or any(data.get(k) for k in ('locked', 'redacted', 'offline', 'unavailable')))


def _status():
    if os.getenv('LUMEN_MCP_SESSION_TOKEN'):
        return _UNAVAILABLE
    try:
        data = console_cli.rpc(['status'])
        if _private(data) or data.get('sharing') is not False:
            return _HIDDEN if isinstance(data, dict) and data.get('sharing') else _UNAVAILABLE
    except _ERRORS:
        return _UNAVAILABLE
    return ''


def _files(project):
    home = Path.home()
    roots = [Path(project) if project else Path.cwd(), home, home/'Documents', home/'Downloads']
    for root in dict.fromkeys(roots):
        if not root.is_absolute() or any(p.startswith('.') for p in root.parts) or not _safe(str(root)):
            continue
        try:
            fd = os.open(root, os.O_DIRECTORY | os.O_NOFOLLOW | os.O_RDONLY)
            try:
                with os.scandir(fd) as entries:
                    names = sorted((e.name for e in islice(entries, 256) if not e.name.startswith('.')
                                    and e.is_file(follow_symlinks=False)), key=str.casefold)
            finally:
                os.close(fd)
        except OSError:
            continue
        for name in names:
            path = str(root/name)
            if _safe(path):
                yield lists.Item(('files', path), name, 'Home' if root == home else root.name)


def _workflows():
    # Bound directory enumeration itself. A workflow is read only at review.
    try:
        with workflows._library() as fd, os.scandir(fd) as entries:
            names = [e.name[:-5] for e in islice(entries, 256)
                     if e.name.endswith('.json') and workflows._NAME.fullmatch(e.name[:-5])
                     and e.is_file(follow_symlinks=False)]
    except FileNotFoundError:
        return
    for name in sorted(names, key=str.casefold):
        if _safe(name):
            yield lists.Item(('run', name), name, 'Review steps')


def _items(verb, records):
    if not isinstance(records, list):
        raise ValueError('Invalid search results.')
    for row in records[:512]:
        if verb == 'settings':
            if _safe(row) and row.isidentifier():
                yield lists.Item(('settings', 'open', row), row.capitalize(), 'System Settings')
        elif isinstance(row, dict):
            target = row.get('id')
            if verb == 'windows' and type(target) is int and target > 0:
                app = _text(row.get('app')) or _text(row.get('app_id'))
                title = _text(row.get('title')) or app or 'Window'
                detail = f'@{target}' + (' · ' + app if app and app != title else '')
                if type(row.get('workspace')) is int:
                    detail += f' · Desk {row["workspace"]}'
                yield lists.Item(('windows', 'focus', f'@{target}'), title, detail)
            elif verb == 'open' and _safe(target):
                yield lists.Item(('open', '@' + target), _text(row.get('name')) or target, '@' + target)
            elif verb == 'chat' and _safe(target) and _THREAD.fullmatch(target):
                yield lists.Item(('chat', target), _text(row.get('title')) or 'Conversation', target)


def _actions(argv):
    cmd = lists.Command(argv)
    choices = [(_GROUPS[argv[0]][1], cmd)]
    if argv[0] == 'run':
        choices.append(('Show steps', lists.Command(('workflow', 'show', argv[-1]))))
    elif argv[0] == 'chat':
        choices.append(('Open in Assistant', lists.Command(('assistant', 'open', argv[-1]))))
    choices.append(('Edit command', lists.Command(argv, draft=True)))
    return choices


def _collection(rows):
    return lists.Collection('Find', rows, -1, lambda i: _actions(rows[i].id))


class Find:
    def __init__(self, view, args):
        self.project = view.project_root
        self.hidden = self.note = ''
        self.browser = lists.Browser(_collection([]))
        self.refresh()
        self.paste(' '.join(args))

    def collection(self):
        # Own the Browser so both filter and menu are revoked on a privacy change.
        return None

    def close(self):
        self.next_tick = None
        self.browser = lists.Browser(_collection([]))

    def _hide(self, reason):
        self.close()
        self.hidden, self.note = reason, ''
        self.next_tick = time.monotonic() + 1

    def refresh(self):
        if reason := _status():
            return self._hide(reason)
        rows, missing = [], []
        for verb in _GROUPS:
            try:
                if verb == 'files':
                    rows.extend(_files(self.project))
                elif verb == 'run':
                    rows.extend(_workflows())
                else:
                    topic, field = _SOURCES[verb]
                    data = console_cli.execute([topic]) if topic == 'chats' else console_cli.rpc([topic])
                    if _private(data):
                        return self._hide(_UNAVAILABLE)
                    rows.extend(_items(verb, data[field]))
            except _ERRORS:
                missing.append(_GROUPS[verb][0])
        if reason := _status():
            return self._hide(reason)
        self.note = 'Unavailable · ' + ', '.join(missing) if missing else ''
        self.browser.update(_collection(rows), reset=bool(self.hidden))
        self.hidden = ''
        self.next_tick = time.monotonic() + 2

    def paste(self, text):
        b = self.browser
        if not self.hidden and not b.stack:
            b.filter(console_cli.clean(redact_terminal_scrollback((b.query + text)[:128])))

    def key(self, view, key):
        b = self.browser
        if key in lists.BACK and not b.stack:
            return 'back'
        if self.hidden:
            return
        if isinstance(key, str) and key.isprintable():
            self.paste(key)
            return
        result = b.key(key)
        if isinstance(result, lists.Command):
            # Re-fetch before sending even a draft to the prompt. Never retarget
            # a stale click or menu slot when its original match disappeared.
            target = b.selected
            self.refresh()
            if self.browser.selected == target:
                return 'run', result
        elif key == curses.KEY_RIGHT:
            if reason := _status():
                self._hide(reason)

    def draw(self, view, put, h, w, age=None):
        b, palette = self.browser, view.palette
        if b.stack:
            return b.draw(view, put, h, w, age)
        count = f'{b.index+1} / {len(b.visible)}'
        put(0, 2, 'lumen  /  Find' if w >= 36 else 'Find', 'title')
        put(0, w-2-len(count), count, 'muted')
        palette.rail(put, 1, w, age)
        query = b.query
        while width(query) > w-6:
            query = query[1:]
        put(2, 2, '❯ ' + (query or clip('Search the desktop', w-6)), 'accent' if query else 'muted')
        b.cells.clear()
        if self.hidden or not b.visible:
            put(4, 2, clip(self.hidden or 'No matches', w-4), 'muted')
            put(5, 2, clip('Retrying automatically' if self.hidden else 'Try a name or ID', w-4), 'muted')
        else:
            self._draw_rows(put, palette, h, w)
        palette.rail(put, h-3, w, age)
        hint, detail = 'Esc Back', '↑↓ Select' if b.visible else 'Ctrl+U Clear'
        if self.hidden:
            detail = ''
        elif b.index >= 0:
            verb = _GROUPS[b.selected[0]][1]
            hint = f'↑↓ Move   Enter {verb}   → Actions   Tab Edit   Esc Back'
            detail = lists.Command(b.selected).line
            if width(hint) > w-3:
                hint = f'Enter {verb}  →  Esc'
        put(h-2, 1, clip(hint, w-3), 'accent')
        put(h-1, 1, clip(self.note or detail, w-3), 'muted')
        view.screen.move(h-2, 0)
        view.screen.refresh()

    def _draw_rows(self, put, palette, h, w):
        b = self.browser
        counts = Counter(row.id[0] for row in b.visible)
        # Reserve a heading for the first visible group even halfway through it.
        room = h-7
        first = max(0, b.index-room//2)
        while b.index-first+1 + len({row.id[0] for row in b.visible[first:b.index+1]}) > room:
            first += 1
        y, previous = 4, None
        for i in range(first, len(b.visible)):
            row = b.visible[i]
            group = row.id[0]
            if group != previous:
                if y+1 >= h-3:
                    break
                put(y, 2, clip(f'{_GROUPS[group][0].upper()}  {counts[group]}', w-4), 'accent')
                previous = group
                y += 1
            b.cells[y] = i
            active = i == b.index
            style = palette.selection(0) if active else 'text'
            if active:
                put(y, 1, '▌', palette.ink(.3))
                put(y, 2, ' '*(w-4), style)
            detail = clip(row.detail, w//2-4) if w >= 44 else ''
            put(y, 2, ('› ' if active else '  ') + clip(row.label, w-7-width(detail)), style)
            if detail:
                put(y, w-3-width(detail), detail, style if active else 'muted')
            y += 1
            if y >= h-3:
                break
        b.page = max(1, len(b.cells))
