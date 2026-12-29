# SPDX-License-Identifier: GPL-2.0-or-later
"""A shared conversation browser and live view of Assistant turns."""
from collections import Counter
import curses
from console_lists import Collection, Item
import hashlib
import json
import time

from capture_cli import REPLY_LIMIT


_TITLE = 64
_QUERY = 160
_ENTER = ('\n', '\r', curses.KEY_ENTER)
_BACK = ('\x1b', '\x03', '\x04')
_TONES = {'Needs answer': 'warning', 'Permission': 'warning', 'Running': 'accent',
          'Stopping': 'warning', 'Failed': 'error', 'Stopped': 'muted',
          'Completed': 'good', 'New': 'muted', 'Branch': 'muted'}
_CHANGED = 'Conversation changed. Refresh and try again.'


def _revision(thread):
    # A streaming reply should never invalidate an edit to unrelated metadata.
    fields = [thread['id'], thread['title'], bool(thread.get('favorite'))]
    return hashlib.sha256(json.dumps(fields).encode()).hexdigest()


def _state(broker, thread):
    if thread['running']:
        handle = broker._turn_handles.get(thread['id'])
        if handle and handle._cancel_event.is_set():
            return 'Stopping'
        if thread.get('pending_question'):
            return 'Needs answer'
        if thread.get('pending_approval'):
            return 'Permission'
        return 'Running'
    messages = thread['messages']
    if not messages or messages[-1].get('role') != 'assistant':
        return 'New'
    reply = messages[-1]
    if reply.get('copied'):
        return 'Branch'
    if reply.get('error'):
        return 'Failed'
    if reply.get('stopped') or reply.get('text') == 'Stopped.':
        return 'Stopped'
    return 'Completed'


def _matches(thread, query):
    return (not query or query in thread['title'].casefold()
            or any(query in str(m.get('text') or '').casefold() for m in thread['messages']
                   if m.get('role') in ('user', 'assistant')))


def _roster(broker, rows):
    """Who is connected and how many tasks each has under way. Names only, for a glance."""
    seats = {}
    for status in broker.providers_snapshot():
        if status.get('authState') == 'signed_in':
            seats[status['id']] = dict(id=status['id'], name=str(status.get('name') or '')[:40], working=0, waiting=0)
    for row in rows:
        if row['running']:
            pid = row['provider']
            spec = broker._provider_spec(pid)
            seat = seats.setdefault(pid, dict(id=pid, name=spec['name'][:40] if spec.get('id') == pid else pid,
                                              working=0, waiting=0))
            seat['waiting' if row['state'] in ('Needs answer', 'Permission') else 'working'] += 1
    return list(seats.values())[:24]


def _snapshot(broker, topic, query):
    if len(query) > _QUERY or not query.isprintable():
        raise ValueError(f'Search with up to {_QUERY} characters on one line.')
    query = query.strip().casefold()
    rows = []
    # Keep the 40 most relevant matches within the same-user socket budget.
    for thread in sorted(broker.threads, key=lambda t: t.get('updated_at', 0), reverse=True):
        if thread.get('archived'):
            continue
        state = _state(broker, thread)
        if topic == 'agents' and state in ('New', 'Branch'):
            continue
        if not _matches(thread, query):
            continue
        title = ''.join(c if c.isprintable() else ' ' for c in thread['title'][:_TITLE])
        messages = thread['messages']
        latest = messages[-1] if messages and messages[-1].get('role') == 'assistant' else {}
        provider = latest.get('provider') if topic == 'agents' else None
        row = dict(id=thread['id'], title=title, provider=(provider or thread['provider'])[:24],
                   state=state, running=thread['running'], favorite=bool(thread.get('favorite')),
                   revision=_revision(thread))
        if topic == 'agents':
            row.update(chars=len(latest.get('text') or ''), tools=len(latest.get('tools') or []))
            if row['running']:
                row['started'] = int(thread['updated_at'])
        rows.append(row)
    if topic == 'agents':
        rows.sort(key=lambda row: 0 if row['state'] in ('Needs answer', 'Permission')
                  else 1 if row['running'] else 2)
    else:
        rows.sort(key=lambda row: not row['favorite'])
    total = len(rows)
    counts = dict(Counter(r['state'] for r in rows))
    roster = _roster(broker, rows) if topic == 'agents' and not query else None
    rows = rows[:40]
    lines = [f"{r['id']}   {r['state']:<12}   {'[Favorite] ' if r['favorite'] else ''}{r['title']} · {r['provider']}"
             for r in rows]
    if not lines:
        lines.append('No matches.' if query else 'No agent tasks yet.' if topic == 'agents' else 'No conversations.')
    if total > len(rows):
        lines.append(f'Showing {len(rows)} of {total}. Narrow your search.')
    data = dict(threads=rows, counts=counts, total=total, lines=lines)
    if roster is not None:
        data['roster'] = roster
    # JSON escapes non-BMP characters to twelve bytes each. Prefer complete
    # structured metadata over repeating long titles in the plain rendering.
    if len(json.dumps({'result': data})) > REPLY_LIMIT:
        data['lines'] = [f"{r['id']}   {r['state']:<12}   {r['title'][:12]}…" for r in rows]
    return data


def request(broker, args):
    """Run on the Assistant broker. Never expose drafts, tool data or raw driver state."""
    with broker._lock:
        if broker.lock_path.exists():
            raise RuntimeError('Session is locked.')
        notifications = getattr(broker.desktop, 'notifications', None)
        private = notifications and notifications.private()
        match args:
            case ['library', ('chats' | 'agents') as topic, query]:
                if private:
                    return dict(threads=[], counts={}, total=0, redacted=True, lines=['Hidden while sharing.'])
                return _snapshot(broker, topic, query)
            case ['library', ('rename' | 'favorite') as action, tid, revision, value]:
                if private:
                    raise ValueError('Details hidden while sharing.')
            case _:
                raise ValueError('Invalid conversation request.')

        thread = broker._find_thread_locked(tid)
        if not thread or thread['id'] != tid or _revision(thread) != revision:
            raise ValueError(_CHANGED)
        if action == 'rename':
            key = 'title'
            value = value.strip()
            if not value or value == 'New Thread' or len(value) > _TITLE or not value.isprintable():
                raise ValueError(f'Choose a title of 1–{_TITLE} characters other than “New Thread”.')
        else:
            key = 'favorite'
            if value not in ('on', 'off'):
                raise ValueError('Choose on or off.')
            value = value == 'on'
        if thread.get('archived'):
            raise ValueError('Restore this conversation in Assistant first.')
        previous = thread.get(key)
        pending = thread.pop('title_pending', None) if action == 'rename' else None
        thread[key] = value
        if broker._save_threads_locked() is False:
            if pending:
                thread['title_pending'] = pending
            if previous is None:
                thread.pop(key)
            else:
                thread[key] = previous
            raise ValueError('Could not save the conversation. Check available space.')
    broker._broadcast_state()
    if action == 'rename':
        broker.titles.request()
    return dict(ok=True)


class Library:
    """Use stable thread IDs even as live tasks change rank."""
    def __init__(self, topic, rpc, query=''):
        self.topic, self.rpc, self.query = topic, rpc, query
        self.selected = self.target = None
        self.before = (None, 0)
        self.editing = None
        self.text = self.note = ''
        self.pos = self.scroll = 0
        self.cells = {}
        self.page = 1
        self.refresh(select=True)

    def refresh(self, *, select=False):
        self.next_tick = None
        try:
            data = self.rpc(['_chat', 'library', self.topic, self.query])
        except (OSError, RuntimeError, ValueError) as exc:
            data = dict(threads=[], total=0, counts={}, lines=[str(exc)], unavailable=True)
        self.data = data
        self.rows = data['threads']
        self.cells = {}
        if self.topic == 'agents' and not data.get('unavailable') and self.editing != 'rename':
            self.next_tick = time.monotonic() + 1
        if data.get('unavailable') or data.get('redacted'):
            self.editing = self.selected = self.target = None
            self.before = (None, 0)
            self.query = self.text = self.note = ''
            return
        if self.index < 0:
            self.selected = self.rows[0]['id'] if select and self.rows else None

    @property
    def index(self):
        return next((i for i, row in enumerate(self.rows) if row['id'] == self.selected), -1)

    def paste(self, text):
        if self.editing:
            limit = _TITLE if self.editing == 'rename' else _QUERY
            if not text.isprintable() or len(self.text) + len(text) > limit:
                self.note = f'Use one line of up to {limit} characters.'
                return
            self.note = ''
            self.text = self.text[:self.pos] + text + self.text[self.pos:]
            self.pos += len(text)

    def _edit(self, key):
        if key in _BACK:
            self.editing = self.target = None
            self.text = self.note = ''
            self.refresh()
        elif key in _ENTER:
            if self.editing == 'rename':
                self._change(self.target, 'rename', self.text)
            else:
                if not self.query:
                    self.before = self.selected, self.scroll
                self.query = self.text.strip()
                self.text = ''
                self.editing = None
                if not self.query:
                    self.selected, self.scroll = self.before
                self.refresh(select=True)
        elif key == '\x15':
            self.text, self.pos = '', 0
        elif key in (curses.KEY_HOME, '\x01'):
            self.pos = 0
        elif key in (curses.KEY_END, '\x05'):
            self.pos = len(self.text)
        elif key == curses.KEY_LEFT:
            self.pos = max(0, self.pos - 1)
        elif key == curses.KEY_RIGHT:
            self.pos = min(len(self.text), self.pos + 1)
        elif key in (curses.KEY_BACKSPACE, '\b', '\x7f') and self.pos:
            self.text = self.text[:self.pos-1] + self.text[self.pos:]
            self.pos -= 1
        elif key == curses.KEY_DC:
            self.text = self.text[:self.pos] + self.text[self.pos+1:]
        elif isinstance(key, str) and key.isprintable():
            self.paste(key)

    def _change(self, row, action, value):
        try:
            self.rpc(['_chat', 'library', action, row['id'], row['revision'], value])
        except (OSError, RuntimeError, ValueError) as exc:
            self.note = str(exc)
            if self.note == _CHANGED:
                self.editing = None
        else:
            self.editing = None
        if not self.editing:
            self.text = ''
            self.target = None
        self.refresh()

    def collection(self):
        if self.editing or self.data.get('redacted') or self.data.get('unavailable'):
            return
        rows = [Item(r['id'], r['title'], r['provider'] + ' · ' + r['state']) for r in self.rows]

        def actions(i):
            favorite = 'Remove favorite' if self.rows[i]['favorite'] else 'Favorite'
            return [('Open', '\n'), (favorite, 'f'), ('Rename', 'r'), ('New chat', 'n')]

        return Collection(self.topic.title(), rows, self.index, actions, '/nfr',
                          lambda i: setattr(self, 'selected', rows[i].id))

    def key(self, key):
        self.note = ''
        if self.editing:
            self._edit(key)
            return
        if key in _BACK:
            if not self.query or key == '\x04':
                return 'back'
            self.query = ''
            self.selected, self.scroll = self.before
            self.refresh(select=True)
            return
        if key == '\x12':
            self.refresh(select=not self.rows)
            return
        if self.data.get('redacted') or self.data.get('unavailable'):
            return
        if key == '\t':
            self.topic = 'chats' if self.topic == 'agents' else 'agents'
            self.refresh(select=True)
        elif key in ('/', '\x06'):
            self.editing, self.text = 'search', self.query
            self.pos = len(self.text)
        elif key == 'n':
            return 'new'
        elif key == curses.KEY_MOUSE:
            _, _, y, _, button = curses.getmouse()
            if button & (curses.BUTTON1_CLICKED | curses.BUTTON1_DOUBLE_CLICKED) and y in self.cells:
                self.selected = self.cells[y]
                if button & curses.BUTTON1_DOUBLE_CLICKED:
                    return self.key('\n')
            elif button & (curses.BUTTON4_PRESSED | curses.BUTTON5_PRESSED):
                self.key(curses.KEY_UP if button & curses.BUTTON4_PRESSED else curses.KEY_DOWN)
        elif self.rows:
            i = self.index
            if key in (curses.KEY_UP, curses.KEY_DOWN, curses.KEY_NPAGE, curses.KEY_PPAGE):
                step = 1 if key in (curses.KEY_UP, curses.KEY_DOWN) else self.page
                i += -step if key in (curses.KEY_UP, curses.KEY_PPAGE) else step
                self.selected = self.rows[max(0, min(i, len(self.rows)-1))]['id']
            elif i >= 0:
                row = self.rows[i]
                if key in _ENTER:
                    return self.selected
                if key == 'f':
                    self._change(row, 'favorite', 'off' if row['favorite'] else 'on')
                elif key == 'r':
                    self.editing, self.target = 'rename', row
                    self.text = row['title']
                    self.pos = len(self.text)
                    self.next_tick = None

    def draw(self, view, put, h, w, wrap, clip, width, age=None):
        palette = view.palette
        agents = self.topic == 'agents'
        title = 'Background agents' if agents else 'Conversations'
        put(0, 2, 'lumen  /  ' + (title if w >= 30 else self.topic.capitalize()), 'title')
        for i, letter in enumerate('lumen'):
            put(0, 2+i, letter, palette.ink(i/4))
        if w >= 42 and self.next_tick:
            put(0, w-9, '● Live', 'good')
        put(1, 1, '─' * (w-3), 'rule')
        counts = self.data['counts']
        wait = counts.get('Needs answer', 0) + counts.get('Permission', 0)
        total = self.data['total']
        if agents:
            summary = f"{wait} waiting   ·   {counts.get('Running', 0)} running   ·   {total} total"
        else:
            stars = sum(r['favorite'] for r in self.rows)
            summary = f"{total} conversation{'s' if total != 1 else ''}   ·   {stars} favorite{'s' if stars != 1 else ''}"
        if self.query:
            summary = f'Search “{self.query}”   ·   {total} found'
        if self.rows or self.query:
            position = f'{self.index+1}/{len(self.rows)}' if self.rows else ''
            put(2, 2, clip(summary, w-len(position)-5), 'accent')
            if position:
                put(2, w-2-len(position), position, 'muted')
        if not self.rows:
            for i, line in enumerate(wrap(self.data['lines'][0], w-6)):
                if i < h-7:
                    put(4+i, 3, line, 'muted')
        stride = 3 if h >= 23 else 2
        self.page = max(1, (h-7)//stride)
        self.cells = {}
        idx = self.index
        if idx >= 0:
            self.scroll = min(idx, max(self.scroll, idx+1-self.page))
        self.scroll = max(0, min(self.scroll, len(self.rows)-self.page))
        for i in range(self.scroll, min(len(self.rows), self.scroll+self.page)):
            row = self.rows[i]
            y = 4 + (i-self.scroll)*stride
            self.cells[y] = self.cells[y+1] = row['id']
            selected = i == idx
            tone = 'text'
            if selected:
                tone = palette.selection(0)
                put(y, 1, '▌', palette.ink(i/max(1, len(self.rows)-1)))
                put(y, 2, ' ' * (w-4), tone)
            mark = ('❯ ' if selected else '  ') + ('[Favorite] ' if row['favorite'] else '')
            name = mark + row['title']
            put(y, 3, name if width(name) <= w-6 else clip(name, w-7)+'…', tone)
            state = row['state']
            put(y+1, 5, state, _TONES[state])
            details = row['id'] + '   ·   ' + row['provider']
            if agents:
                if row['chars']:
                    details += f"   ·   {row['chars']:,} characters"
                elif state == 'Running':
                    details += '   ·   Awaiting reply'
                if row['tools']:
                    details += f"   ·   {row['tools']} tool" + ('s' if row['tools'] > 1 else '')
            if w >= 34:
                cells = w-22
                if agents and row['running'] and w >= 86:
                    elapsed = max(0, int(time.time() - row['started']))
                    put(y+1, w-10, f'{elapsed//60:02}:{elapsed%60:02}', 'accent')
                    cells -= 10
                put(y+1, 20, clip(details, cells), 'muted')
            else:
                put(y+1, w-6, row['id'][-4:], 'muted')
        palette.rail(put, h-3, w, age)
        cursor = 0
        if self.editing:
            label = 'Rename' if self.editing == 'rename' else 'Search'
            before = clip(self.text[:self.pos][::-1], w-13)[::-1]
            cursor = 10 + width(before)
            put(h-2, 2, label, 'accent')
            put(h-2, 10, before+self.text[self.pos:], 'text')
            hint = 'Return Save' if self.editing == 'rename' else 'Return Search'
            hint += '   Ctrl+U Clear   Esc Cancel'
        else:
            controls = '↑↓ Move   Enter Open   → Actions   / Search   f Favorite   n New'
            hint = ('Tab Conversations' if agents else 'Tab Agents') + '   Ctrl+R Refresh   Esc Back'
            if w < 68:
                controls, hint = '↑↓ Enter / Find f Fav', 'r Name n New Esc Back'
                if w >= 36:
                    hint = 'r Name  n New  Tab Swap  Esc Back'
            if not self.rows:
                controls = 'n New   / Search'
            if self.data.get('redacted') or self.data.get('unavailable'):
                controls, hint = 'Ctrl+R Refresh', 'Esc Back'
            elif self.rows and idx < 0:
                controls = 'Choose a conversation with ↑↓'
            put(h-2, 1, controls, 'accent')
        put(h-1, 1, self.note or hint, 'warning' if self.note else 'muted')
        view.screen.move(h-2, cursor)
        view.screen.refresh()
