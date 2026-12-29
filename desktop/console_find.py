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
import console_search as search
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
            or any(data.get(k) for k in ('locked', 'redacted', 'offline', 'unavailable', 'protected', 'error')))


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
    return ' '.join(words), search.TYPES.get(kind, kind)


def route(view, raw):
    query = search.request(raw)
    if query is None:
        return False
    if view.record:
        raise ValueError('Finish recording before opening Find.')
    view.matches = view.file_context = view.last = view.last_result = None
    view.actions = []
    view.set_line('')
    view.panel = Find(view, [query])
    view.sweep.trigger()
    return True


def _score(row, words):
    name, detail = row.label.casefold(), row.detail.casefold()
    if words and name == ' '.join(words):
        return -1
    if row.id[0] == 'settings':
        detail += ' ' + row.id[-1] + ' ' + row.search.casefold()
    score = 0
    for word in words:
        if name.startswith(word):
            continue
        if word in name:
            score += 1
        elif word in detail:
            score += 2
        else:
            letters = iter(name)
            if not all(c in letters for c in word):
                return None
            score += 3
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
                alias = {'ai': 'actions', 'clock': 'region', 'wallpaper': 'appearance',
                         'backup': 'backups', 'restore': 'backups', 'history': 'backups', 'timemachine': 'backups',
                         'cast': 'casting', 'widgets': 'desktop'}.get(row)
                if alias and alias in records:
                    continue
                title, keywords = search.PAGES.get(row, (row.capitalize(), ''))
                yield lists.Item(('settings', 'open', row), title, 'System Settings', keywords)
        elif isinstance(row, dict):
            target = row.get('id')
            if verb == 'windows' and type(target) is int and target > 0:
                app = _text(row.get('app')) or _text(row.get('app_id'))
                title = _text(row.get('title')) or app or 'Window'
                detail = f'@{target}' + (' · ' + app if app and app != title else '')
                if type(row.get('workspace')) is int:
                    detail += f' · Workspace {row["workspace"]}'
                yield lists.Item(('windows', 'focus', f'@{target}'), title, detail)
            elif verb == 'open' and _safe(target):
                yield lists.Item(('open', '@' + target), _text(row.get('name')) or target, '@' + target)
            elif verb == 'chat' and _safe(target) and _THREAD.fullmatch(target):
                detail = ' · '.join(filter(None, (_text(row.get('provider')), _text(row.get('state')), target)))
                yield lists.Item(('chat', target), _text(row.get('title')) or 'Conversation', detail,
                                 identity=_text(row.get('revision')))


def can_preview(target):
    return bool(target and target[0] == 'files' and previewable(target[1]))


def _actions(argv):
    if argv[0] in RECORDS:
        return [('Open in ' + _GROUPS[argv[0]][0], 'record'), ('View details', 'details')]
    cmd = lists.Command(argv)
    choices = [(_GROUPS[argv[0]][1], cmd)]
    if can_preview(argv):
        choices.append(('Quick Look', 'preview'))
    elif argv[0] == 'run':
        choices.append(('Show steps', lists.Command(('workflow', 'show', argv[-1]))))
    elif argv[0] == 'chat':
        choices.append(('Open in Assistant', lists.Command(('assistant', 'open', argv[-1]))))
    choices.append(('Edit command', lists.Command(argv, draft=True)))
    if not can_preview(argv):
        choices.append(('View details', 'details'))
    return choices


def _collection(rows):
    multiple = len({row.id[0] for row in rows}) > 1

    def actions(i):
        options = _actions(rows[i].id)
        if multiple:
            options.append(('Only this group', 'group'))
        return options

    return lists.Collection('Find', rows, -1, actions)


class Find:
    scope = ''

    def __init__(self, view, args, *, download_day=None, excluding=None):
        self.project = view.project_root
        # A request for downloaded PDFs stays scoped even when the search is
        # cleared, edited, refreshed after midnight or resumed after sharing.
        self.download_day = download_day
        self.excluding = excluding
        self.recent = view.find_recent = getattr(view, 'find_recent', deque(maxlen=32))
        self.details = True
        self.hidden = self.note = ''
        self._reset()
        self.browser.query = console_cli.clean(redact_terminal_scrollback(' '.join(args)[:128]))[:128]
        self.refresh(reset=True, submitted=True)

    def _verify(self, view, target):
        self.refresh(submitted=target[0] == 'chat' and bool(self.conversations))
        return self.browser.selected == target

    def collection(self):
        # Own the Browser so both filter and menu are revoked on a privacy change.
        return None

    def close(self):
        self._reset()

    def _reset(self):
        self.inspector = None
        self.next_tick = None
        self.rows, self.identities = [], {}
        self.conversations = []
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
        if kind == 'document':
            kind = 'files'
        if self.personal and len(query.replace(' ', '')) >= 3 and kind in ('', 'files', *KINDS):
            return ['_find', query, kind]

    def refresh(self, reset=False, *, submitted=False):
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
        query, kind = _query(self.browser.query)
        if args := self._recall_args():
            try:
                data = console_cli.rpc(args)
                if _private(data):
                    return self._hide(_UNAVAILABLE)
                hits = list(_recall_rows(data['results'], identities))
            except _ERRORS:
                missing.append('Recall')
        # Only a submitted query may search conversation text. The library
        # returns matching metadata, never the message, draft or tool output.
        if submitted:
            self.conversations = []
            if (not self.download_day and self.personal and kind in ('', 'chat')
                    and len(query.replace(' ', '')) >= 3):
                try:
                    data = console_cli.execute(['chats', query])
                    if _private(data):
                        return self._hide(_UNAVAILABLE)
                    self.conversations = list(_items('chat', data['threads']))
                except _ERRORS:
                    missing.append('Conversation text')
        if reason := _status(self):
            return self._hide(reason)
        self.note = 'Unavailable · ' + ', '.join(missing) if missing else ''
        b = self.browser
        if b.selected in self.identities and self.identities[b.selected] != identities.get(b.selected):
            b.selected = None
        current = {row.id: row for row in rows if row.id[0] == 'chat'}
        self.conversations = [row for row in self.conversations if row.identity and row == current.get(row.id)]
        if self.personal:
            hits.extend(self.conversations)
        else:
            self.conversations.clear()
        if b.selected and b.selected[0] == 'chat' and b.index >= 0:
            if current.get(b.selected) != b.visible[b.index]:
                b.selected = None
        self.rows, self.identities = rows, identities
        self._filter(b.query, hits if self.personal else [], reset=reset or bool(self.hidden))
        if self.inspector and (not b.selected or self.inspector.row != b.visible[b.index]):
            self.inspector = None
        self.hidden = ''
        self.next_tick = time.monotonic() + 2

    def _filter(self, text, hits=(), reset=True):
        # Only Recall knows whether an indexed body matched. Its snippet need
        # not contain every word, and is dropped on the very next edit.
        b = self.browser
        if reset and text != b.query:
            self.conversations.clear()
        query, kind = _query(text)
        words = query.casefold().split()
        recent = {key: i for i, key in enumerate(self.recent)}
        matches = {}
        for row in self.rows:
            if search.matches_type(row, kind) and (score := _score(row, words)) is not None:
                matches[row.id] = score, row
        for row in hits:
            if search.matches_type(row, kind):
                score = _score(row, words)
                matches[row.id] = (score if score is not None else 2), row
        order = {name: i for i, name in enumerate(_GROUPS)}

        def rank(pair):
            score, row = pair
            index = recent.get(_recent_key(row.id), -1) if recent else -1
            return order[row.id[0]], score, -index

        # A follow-up is an ordered subset of the original list.
        ranked = matches.values() if self.scope else sorted(matches.values(), key=rank)
        rows = [row for _, row in ranked]
        # The shared browser owns selection and its action stack. Feed it the
        # already filtered collection without applying its substring filter.
        b.query = ''
        b.update(_collection(rows), reset=reset)
        b.query = text
        if reset and self._recall_args():
            self.next_tick = min(self.next_tick or float('inf'), time.monotonic() + .2)

    def paste(self, text):
        b = self.browser
        if not self.hidden and not b.stack and not self.inspector:
            self._filter(console_cli.clean(redact_terminal_scrollback((b.query + text)[:128]))[:128])

    def key(self, view, key):
        b = self.browser
        if self.inspector:
            if self.inspector.key(view, key) == 'back':
                self.inspector = None
            return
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
        if not b.stack and key == '\x12':
            self.refresh(reset=not b.visible, submitted=True)
            return
        if not b.stack and key == '\x10':
            self.details = not self.details
            return
        if not b.stack and key == '\x0f' and b.selected:
            result = 'preview' if can_preview(b.selected) else 'details'
        else:
            result = b.key(key)
        if result == 'group':
            query, _ = _query(b.query)
            kind = {'open': 'app', 'run': 'workflow'}.get(b.selected[0], b.selected[0])
            scoped = f'type:{kind} {query}'
            b.stack.clear()
            if len(scoped) > 128:
                self.note = 'Shorten the search before adding a filter.'
                return
            b.query = scoped
            self.refresh(submitted=True)
            return
        if isinstance(result, lists.Command) or result in ('record', 'preview', 'details'):
            # Re-fetch before sending even a draft to the prompt. Never retarget
            # a stale click or menu slot when its original match disappeared.
            target = b.selected
            if not self._verify(view, target):
                return
            if result == 'details':
                from console_followup import Details
                row = b.visible[b.index]
                b.stack.clear()
                lines = [text for text, style in self._details(row) if style != 'title']
                self.inspector = Details(_GROUPS[target[0]][0], row.label, lines)
                self.inspector.row = row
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
        if self.inspector:
            return self.inspector.draw(view, put, h, w, age)
        if b.stack:
            return b.draw(view, put, h, w, age)
        count = f'{b.index+1} / {len(b.visible)}'
        title = self.scope or ('Downloads' if self.download_day else 'Find')
        put(0, 2, 'lumen  /  ' + title if w >= 36 else title, 'title')
        put(0, w-2-len(count), count, 'muted')
        palette.rail(put, 1, w, age)
        query = b.query
        while width(query) > w-6:
            query = query[1:]
        placeholder = 'Filter these results' if self.scope else 'Search the desktop'
        if self.download_day and not self.scope:
            placeholder = 'Filter other downloads' if self.excluding else 'Filter PDF names'
        put(2, 2, '❯ ' + (query or clip(placeholder, w-6)), 'accent' if query else 'muted')
        if self.scope and not self.hidden:
            put(3, 2, clip('From your search · Esc to follow up', w-4), 'muted')
        elif self.download_day and not self.hidden:
            label = 'PDFs modified' if w >= 29 and not self.excluding else 'Modified'
            put(3, 2, f'{label} {self.download_day}', 'muted')
        elif not self.hidden and self.personal:
            phrase, kind = _query(b.query)
            if kind in ('', 'chat') and len(phrase.replace(' ', '')) >= 3:
                put(3, 2, clip('Ctrl+R Search conversation text', w-4), 'muted')
        b.cells.clear()
        if self.hidden or not b.visible:
            put(4, 2, clip(self.hidden or 'No matches', w-4), 'muted')
            retry = 'Ctrl+U Clear filter' if self.scope else 'Try a name or ID'
            if self.download_day:
                retry = 'Esc for a wider search'
            if self.hidden:
                retry = 'Esc Back' if self.scope else 'Retrying automatically'
            put(5, 2, clip(retry, w-4), 'muted')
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
            hint += '   Ctrl+O Quick Look' if can_preview(b.selected) else '   Ctrl+O Inspect'
            if not record:
                hint += '   Tab Edit'
            if w >= 92:
                hint += '   Ctrl+P Details'
            hint += '   Esc Back'
            if b.selected[0] in ('open', 'files', 'windows') and width(hint)+14 <= w-3:
                hint += ' & follow up'
            detail = row.search or row.detail
            if not record and not row.search:
                detail = lists.Command(b.selected).line
            if width(hint) > w-3:
                hint = f'Enter {verb}  →  Esc'
                if w >= 92:
                    hint += '   Ctrl+O Quick Look   Ctrl+P Details' if can_preview(b.selected) else '   Ctrl+P Details'
        put(h-2, 1, clip(hint, w-3), 'accent')
        put(h-1, 1, clip(self.note or detail, w-3), 'muted')
        view.screen.move(h-2, 0)
        view.screen.refresh()

    def _details(self, row):
        lines = [(row.label, 'title'), (row.detail, 'muted')]
        if row.search:
            lines.append((row.search, 'text'))
        if row.id[0] == 'chat' and row in self.conversations:
            query, _ = _query(self.browser.query)
            if _score(row, query.casefold().split()) is None:
                lines.append(('Match in conversation text', 'text'))
        if row.id[0] == 'files':
            identity = self.identities[row.id]
            lines.append((f'Modified {search.modified(identity)} · {identity[3]:,} B', 'text'))
            lines.append((row.id[1], 'muted'))
        return lines

    def _draw_details(self, put, h, w, split):
        row = self.browser.visible[self.browser.index]
        for y in range(4, h-3):
            put(y, split, '│', 'muted')
        y = 4
        for text, style in [('DETAILS', 'accent'), *self._details(row)]:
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
