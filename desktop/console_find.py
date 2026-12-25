# SPDX-License-Identifier: GPL-2.0-or-later
"""Desktop search with local filtering and optional, read-only Recall results."""
from collections import Counter, deque
from contextlib import contextmanager
import curses
from datetime import datetime
import hashlib
from itertools import islice
import os
from pathlib import Path
import stat
import time

import console_cli
from console_attachments import file_identity, previewable
import console_lists as lists
from console_recall import KINDS, RECORDS, public_path
from console_rich import clip, width, wrap
from console_sessions import _THREAD
import console_workflows as workflows
from terminal_mcp import redact_terminal_scrollback


# The verb is also the section key. Labels never become command arguments.
_GROUPS = {
    'windows': ('Windows', 'Focus'), 'files': ('Files', 'Reveal'),
    'open': ('Applications', 'Launch'), 'settings': ('Settings', 'Open'),
    'chat': ('Conversations', 'Resume'), 'run': ('Workflows', 'Review'),
    'event': ('Calendar', 'Open'), 'contact': ('Contacts', 'Open'), 'mail': ('Mail', 'Open'),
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


def _status(panel):
    if os.getenv('LUMEN_MCP_SESSION_TOKEN'):
        return _UNAVAILABLE
    try:
        data = console_cli.rpc(['status'])
        if _private(data) or data.get('sharing') is not False:
            return _HIDDEN if isinstance(data, dict) and data.get('sharing') else _UNAVAILABLE
    except _ERRORS:
        return _UNAVAILABLE
    panel.personal = data.get('personal') is True
    return ''


@contextmanager
def _folder(path):
    # O_NOFOLLOW protects only the last component. Walk each ancestor by fd.
    flags = os.O_DIRECTORY | os.O_NOFOLLOW | os.O_RDONLY
    fd = os.open('/', flags)
    try:
        for part in path.parts[1:]:
            child = os.open(part, flags, dir_fd=fd)
            os.close(fd)
            fd = child
        yield fd
    finally:
        os.close(fd)


def _identity(info):
    if stat.S_ISREG(info.st_mode):
        return file_identity(info)


def _files(project, identities, download_day=None, excluding=None):
    home = Path.home()
    roots = [home/'Downloads'] if download_day else [
        Path(project) if project else Path.cwd(), home, home/'Documents', home/'Downloads']
    private = {home/'GNUstep'/'Library', home/'LumenStep'/'Mail', home/'Mailboxes', workflows.folder().parent,
               Path(os.getenv('XDG_STATE_HOME') or home/'.local/state')/'lumenstep'}
    if os.getenv('LUMEN_MAIL_LOCAL_DIR'):
        private.add(Path(os.environ['LUMEN_MAIL_LOCAL_DIR']))
    pending = deque((path, 0) for path in dict.fromkeys(roots))
    visited = set()
    remaining = 2048
    while pending and remaining and len(visited) < 64:
        root, depth = pending.popleft()
        if (root in visited or root in private or private.intersection(root.parents)
                or not public_path(root, home)):
            continue
        visited.add(root)
        try:
            with _folder(root) as fd, os.scandir(fd) as entries:
                for entry in sorted(islice(entries, min(256, remaining)), key=lambda e: e.name.casefold()):
                    remaining -= 1
                    if entry.name.startswith('.'):
                        continue
                    path = root / entry.name
                    try:
                        if entry.is_dir(follow_symlinks=False):
                            if depth < 4 and entry.name not in ('node_modules', '__pycache__'):
                                pending.append((path, depth + 1))
                            continue
                        if not entry.is_file(follow_symlinks=False) or not public_path(path, home):
                            continue
                        info = entry.stat(follow_symlinks=False)
                        if download_day:
                            modified = datetime.fromtimestamp(info.st_mtime_ns // 1_000_000_000)
                            if modified.date() != download_day:
                                continue
                            if excluding is None and path.suffix.casefold() != '.pdf':
                                continue
                            if excluding == ('files', str(path)):
                                continue
                        identity = _identity(info)
                    except (OSError, RuntimeError, ValueError, OverflowError):
                        continue
                    if identity:
                        target = ('files', str(path))
                        identities[target] = identity
                        yield lists.Item(target, entry.name, 'Home' if root == home else root.name)
        except OSError:
            continue


def _query(text):
    words, kind = [], ''
    for word in text.split():
        if word.casefold().startswith('type:'):
            kind = word[5:].casefold().lstrip('.')
        else:
            words.append(word)
    return ' '.join(words), {'calendar': 'event', 'contacts': 'contact', 'notes': 'note',
                             'file': 'files', 'app': 'open', 'window': 'windows',
                             'workflow': 'run', 'conversation': 'chat'}.get(kind, kind)


def _matches_type(row, kind):
    if not kind or row.id[0] == kind:
        return True
    if row.id[0] == 'files':
        ext = Path(row.label).suffix.lower().lstrip('.')
        return ext in ('md', 'markdown', 'txt', 'org', 'rst') if kind == 'note' else ext == kind
    return False


def _score(row, words):
    name, detail = row.label.casefold(), row.detail.casefold()
    score = 0
    for word in words:
        if name.startswith(word):
            continue
        if word in name or word in detail:
            score += 1
        else:
            letters = iter(name)
            if not all(c in letters for c in word):
                return None
            score += 2
    return score


def _recent_key(target):
    return hashlib.sha256(repr(target).encode()).digest()


def _recall_rows(records, identities):
    for hit in records[:24]:
        if not isinstance(hit, dict):
            continue
        kind = hit.get('kind')
        title, detail, snippet = map(_text, (hit.get('title'), hit.get('subtitle'), hit.get('snippet')))
        if kind in RECORDS and _safe(hit.get('id')) and title:
            yield lists.Item((kind, hit['id']), title, detail, snippet)
        elif kind in ('note', 'pdf') and _safe(hit.get('path')):
            path = Path(hit['path'])
            try:
                if not public_path(path, Path.home()):
                    continue
                with _folder(path.parent) as fd:
                    identity = _identity(os.stat(path.name, dir_fd=fd, follow_symlinks=False))
            except (OSError, RuntimeError):
                continue
            if identity:
                target = ('files', str(path))
                identities[target] = identity
                yield lists.Item(target, path.name, 'Notes · ' + detail if kind == 'note' else detail, snippet)


def _workflows():
    # Bound directory enumeration itself. A workflow is read only at review.
    for name in workflows.names(limit=256):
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


def can_preview(target):
    return bool(target and target[0] == 'files' and previewable(target[1]))


def _actions(argv):
    if argv[0] in RECORDS:
        return [('Open in ' + _GROUPS[argv[0]][0], 'record')]
    cmd = lists.Command(argv)
    choices = [(_GROUPS[argv[0]][1], cmd)]
    if can_preview(argv):
        choices.append(('Quick Look', 'preview'))
    elif argv[0] == 'run':
        choices.append(('Show steps', lists.Command(('workflow', 'show', argv[-1]))))
    elif argv[0] == 'chat':
        choices.append(('Open in Assistant', lists.Command(('assistant', 'open', argv[-1]))))
    choices.append(('Edit command', lists.Command(argv, draft=True)))
    return choices


def _collection(rows):
    return lists.Collection('Find', rows, -1, lambda i: _actions(rows[i].id))


class Find:
    def __init__(self, view, args, *, download_day=None, excluding=None):
        self.project = view.project_root
        # A request for downloaded PDFs stays scoped even when the search is
        # cleared, edited, refreshed after midnight or resumed after sharing.
        self.download_day = download_day
        self.excluding = excluding
        self.recent = view.find_recent = getattr(view, 'find_recent', deque(maxlen=32))
        self.details = True
        self.hidden = self.note = ''
        self.close()
        self.browser.query = console_cli.clean(redact_terminal_scrollback(' '.join(args)[:128]))[:128]
        self.refresh(reset=True)

    def collection(self):
        # Own the Browser so both filter and menu are revoked on a privacy change.
        return None

    def close(self):
        self.next_tick = None
        self.rows, self.identities = [], {}
        self.browser = lists.Browser(_collection([]))

    def _hide(self, reason):
        self.close()
        self.recent.clear()
        self.hidden, self.note = reason, ''
        self.next_tick = time.monotonic() + 1

    def _recall_args(self):
        if self.download_day:
            return
        query, kind = _query(self.browser.query)
        if self.personal and len(query.replace(' ', '')) >= 3 and kind in ('', 'files', *KINDS):
            return ['_find', query, kind]

    def refresh(self, reset=False):
        if reason := _status(self):
            return self._hide(reason)
        rows, missing, identities = [], [], {}
        groups = ('files',) if self.download_day else _GROUPS
        for verb in groups:
            if verb in RECORDS:
                continue
            try:
                if verb == 'files':
                    rows.extend(_files(self.project, identities, self.download_day, self.excluding))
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
        hits = []
        if args := self._recall_args():
            try:
                data = console_cli.rpc(args)
                if _private(data):
                    return self._hide(_UNAVAILABLE)
                hits = list(_recall_rows(data['results'], identities))
            except _ERRORS:
                missing.append('Recall')
        if reason := _status(self):
            return self._hide(reason)
        self.note = 'Unavailable · ' + ', '.join(missing) if missing else ''
        b = self.browser
        if b.selected in self.identities and self.identities[b.selected] != identities.get(b.selected):
            b.selected = None
        self.rows, self.identities = rows, identities
        self._filter(b.query, hits if self.personal else [], reset=reset or bool(self.hidden))
        self.hidden = ''
        self.next_tick = time.monotonic() + 2

    def _filter(self, text, hits=(), reset=True):
        # Only Recall knows whether an indexed body matched. Its snippet need
        # not contain every word, and is dropped on the very next edit.
        b = self.browser
        query, kind = _query(text)
        words = query.casefold().split()
        recent = {key: i for i, key in enumerate(self.recent)}
        matches = {}
        for row in self.rows:
            if _matches_type(row, kind) and (score := _score(row, words)) is not None:
                matches[row.id] = score, row
        for row in hits:
            if _matches_type(row, kind):
                score = _score(row, words)
                matches[row.id] = (score if score is not None else 1), row
        order = {name: i for i, name in enumerate(_GROUPS)}

        def rank(pair):
            score, row = pair
            index = recent.get(_recent_key(row.id), -1) if recent else -1
            return order[row.id[0]], score, -index

        rows = [row for _, row in sorted(matches.values(), key=rank)]
        # The shared browser owns selection and its action stack. Feed it the
        # already filtered collection without applying its substring filter.
        b.query = ''
        b.update(_collection(rows), reset=reset)
        b.query = text
        if reset and self._recall_args():
            self.next_tick = min(self.next_tick or float('inf'), time.monotonic() + .2)

    def paste(self, text):
        b = self.browser
        if not self.hidden and not b.stack:
            self._filter(console_cli.clean(redact_terminal_scrollback((b.query + text)[:128]))[:128])

    def key(self, view, key):
        b = self.browser
        if key in lists.BACK and not b.stack:
            return 'back'
        if self.hidden:
            return
        if not b.stack and isinstance(key, str) and key.isprintable():
            self.paste(key)
            return
        if not b.stack and key in ('\x15', '\x7f', '\b', curses.KEY_BACKSPACE):
            self._filter('' if key == '\x15' else b.query[:-1])
            return
        if not b.stack and key == '\x10':
            self.details = not self.details
            return
        if not b.stack and key == '\x0f' and can_preview(b.selected):
            result = 'preview'
        else:
            result = b.key(key)
        if isinstance(result, lists.Command) or result in ('record', 'preview'):
            # Re-fetch before sending even a draft to the prompt. Never retarget
            # a stale click or menu slot when its original match disappeared.
            target = b.selected
            self.refresh()
            if self.browser.selected != target:
                return
            if result == 'record':
                try:
                    reply = console_cli.rpc([*self._recall_args(), target[1]])
                    if _private(reply):
                        return self._hide(_UNAVAILABLE)
                    if reply.get('opened') is not True:
                        raise ValueError
                except _ERRORS:
                    self.note = 'Could not open this record. Select it again.'
                    b.stack.clear()
                    return
            if not isinstance(result, lists.Command) or not result.draft:
                token = _recent_key(target)
                if token in self.recent:
                    self.recent.remove(token)
                self.recent.append(token)
            if result == 'record':
                return 'back'
            if result == 'preview':
                b.stack.clear()
                return 'preview', target[1]
            return 'run', result
        elif key == curses.KEY_RIGHT:
            if reason := _status(self):
                self._hide(reason)

    def draw(self, view, put, h, w, age=None):
        b, palette = self.browser, view.palette
        if b.stack:
            return b.draw(view, put, h, w, age)
        count = f'{b.index+1} / {len(b.visible)}'
        title = 'Downloads' if self.download_day else 'Find'
        put(0, 2, 'lumen  /  ' + title if w >= 36 else title, 'title')
        put(0, w-2-len(count), count, 'muted')
        palette.rail(put, 1, w, age)
        query = b.query
        while width(query) > w-6:
            query = query[1:]
        placeholder = 'Search the desktop'
        if self.download_day:
            placeholder = 'Filter other downloads' if self.excluding else 'Filter PDF names'
        put(2, 2, '❯ ' + (query or clip(placeholder, w-6)), 'accent' if query else 'muted')
        if self.download_day and not self.hidden:
            label = 'PDFs modified' if w >= 29 and not self.excluding else 'Modified'
            put(3, 2, f'{label} {self.download_day}', 'muted')
        b.cells.clear()
        if self.hidden or not b.visible:
            put(4, 2, clip(self.hidden or 'No matches', w-4), 'muted')
            retry = 'Esc for a wider search' if self.download_day else 'Try a name or ID'
            put(5, 2, clip('Retrying automatically' if self.hidden else retry, w-4), 'muted')
        else:
            split = w * 3 // 5 if self.details and w >= 92 and b.index >= 0 else w
            self._draw_rows(put, palette, h, split)
            if split < w:
                self._draw_details(put, h, w, split)
        palette.rail(put, h-3, w, age)
        hint, detail = 'Esc Back', '↑↓ Select' if b.visible else 'Ctrl+U Clear'
        if self.hidden:
            detail = ''
        elif b.index >= 0:
            verb = _GROUPS[b.selected[0]][1]
            row = b.visible[b.index]
            record = b.selected[0] in RECORDS
            hint = f'↑↓ Move   Enter {verb}   → Actions'
            if can_preview(b.selected):
                hint += '   Ctrl+O Quick Look'
            if not record:
                hint += '   Tab Edit'
            if w >= 92:
                hint += '   Ctrl+P Details'
            hint += '   Esc Back'
            if b.selected[0] in ('open', 'files', 'windows') and width(hint)+14 <= w-3:
                hint += ' & follow up'
            detail = (row.search or row.detail) if record else lists.Command(b.selected).line
            if width(hint) > w-3:
                hint = f'Enter {verb}  →  Esc'
                if w >= 92:
                    hint += '   Ctrl+O Quick Look   Ctrl+P Details' if can_preview(b.selected) else '   Ctrl+P Details'
        put(h-2, 1, clip(hint, w-3), 'accent')
        put(h-1, 1, clip(self.note or detail, w-3), 'muted')
        view.screen.move(h-2, 0)
        view.screen.refresh()

    def _draw_details(self, put, h, w, split):
        row = self.browser.visible[self.browser.index]
        for y in range(4, h-3):
            put(y, split, '│', 'muted')
        lines = [('DETAILS', 'accent'), (row.label, 'title'), (row.detail, 'muted')]
        if row.search:
            lines.append((row.search, 'text'))
        if row.id[0] == 'files':
            lines.append((row.id[1], 'muted'))
        y = 4
        for text, style in lines:
            for line in wrap(text, w-split-4):
                if y >= h-3:
                    return
                put(y, split+2, line, style)
                y += 1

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
