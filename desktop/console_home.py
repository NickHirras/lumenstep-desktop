# SPDX-License-Identifier: GPL-2.0-or-later
"""A quiet prompt snapshot and an explicitly opened, live console home."""
import curses
from console_lists import Collection, Item
from dataclasses import dataclass
from datetime import datetime
import json
import os
import shlex
import time

import console_automation as automation
import console_cli
from console_art import WIDE_COLUMNS
from console_dashboard import Samples
from console_monitor import directory, reading
import console_remote
from console_rich import clip, width
from console_sessions import _THREAD
import console_storage as storage


_SECTIONS = {'status': 'System', 'notifications': 'Notifications', 'chats': 'Recent chats',
             'agents': 'Agent tasks', 'schedule': 'Schedules', 'pin': 'Pinned commands',
             'remote': 'SSH machines'}
_ERRORS = (ValueError, RuntimeError, OSError)
_ENTER = ('\n', '\r', curses.KEY_ENTER)


def _settings(fd):
    raw, _ = storage.read(fd, 'home', 'preference', 4096)
    if raw is None:
        return list(_SECTIONS), []
    try:
        data = json.loads(raw)
        order, stars = data['sections'], data['favorites']
        if (len(raw) <= 4096 and set(data) == {'sections', 'favorites'}
                and isinstance(order, list) and order
                and all(k in _SECTIONS for k in order) and len(set(order)) == len(order)
                and isinstance(stars, list) and len(stars) <= 32
                and all(console_remote._NAME.fullmatch(n) for n in stars)
                and len(set(stars)) == len(stars)):
            return order, stars
    except (ValueError, TypeError, KeyError, RecursionError):
        pass
    raise ValueError('Invalid home preferences.')


def _load():
    try:
        with directory() as fd:
            return _settings(fd)
    except _ERRORS:
        return list(_SECTIONS), []


def _fit(text, cells):
    return text if width(text) <= cells else clip(text, cells-1) + '…'


@dataclass(frozen=True)
class Row:
    section: str
    label: str
    draft: str
    detail: str = ''
    machine: str = ''


def _schedules():
    """Sort daily rules by their next local slot, then event rules and stopped items."""
    now = datetime.now()
    minute, day = now.strftime('%H:%M'), now.date().isoformat()
    rows = []
    with automation._directory(nonblocking=True) as fd:
        for name in automation._names(fd):
            try:
                rule, _ = automation._load(fd, name)
            except ValueError:
                rows.append((3, '', name, 'Unavailable'))
                continue
            when = rule['when']
            if rule['state'] != 'armed':
                rows.append((3, '', name, automation._STATES[rule['state']]))
            elif when in automation.TOPICS:
                rows.append((2, '', name, 'When ' + automation.CONDITIONS[when]))
            else:
                tomorrow = when <= minute or rule['day'] >= day
                rows.append((int(tomorrow), when, name, ('Tomorrow ' if tomorrow else 'Today ') + when))
    return sorted(rows)


def _plural(n, word):
    return f'{n} {word}' + ('' if n == 1 else 's')


def _snapshot(view, state, order, stars, samples=None):
    """Only aggregate labels and fixed commands may escape to the idle prompt."""
    if (state.get('sharing') is not False or state.get('locked') or state.get('redacted')
            or state.get('offline') or os.getenv('LUMEN_MCP_SESSION_TOKEN')):
        return [], [], 'Details hidden while sharing' if state.get('sharing') else 'Desktop details unavailable'

    library = {}
    if 'chats' in order or 'agents' in order:
        try:
            library = console_cli.execute(['chats'])
        except _ERRORS:
            library = {'unavailable': True}
        if library.get('redacted') or library.get('sharing') or library.get('locked'):
            return [], [], 'Desktop details hidden'

    summary, rows = [], []
    for key in order:
        command = '/' + key
        if key == 'status':
            jobs = state.get('job_count', 0)
            label = '1 activity' if jobs == 1 else f'{jobs} activities'
            label = _plural(state.get('window_count', 0), 'window') + ' · ' + label
            detail = label
            if state.get('personal_login'):
                samples = samples or Samples()
                samples.system(state.get('battery'))
                metrics = ['CPU', 'Memory', 'Disk']
                if state.get('battery') is not None:
                    metrics.append('Battery')
                values = {k: reading(k, samples.series[k][-1]) for k in metrics}
                label = f"RAM {values['Memory']} · Disk {values['Disk']}"
                detail = '   '.join(f'{k} {v}' for k, v in values.items())
            rows.append(Row(key, detail, command, 'Dashboard'))
        elif key == 'notifications':
            new, attention = state.get('new', 0), state.get('attention', 0)
            label = f'{new} new'
            if attention:
                label = _plural(attention, 'alert') + ' · ' + label
            if state.get('dnd'):
                label += ' · Quiet'
            command = '/notifications open'
            rows.append(Row(key, label, command, 'Open history'))
            quiet = state.get('dnd')
            rows.append(Row(key, 'Resume notifications' if quiet else 'Pause for 30 minutes',
                            '/quiet off' if quiet else '/quiet 30m', 'Do Not Disturb'))
        elif key in ('chats', 'agents'):
            counts = library.get('counts', {})
            agents = key == 'agents'
            if library.get('unavailable'):
                label = 'Unavailable'
            elif agents:
                waiting = counts.get('Needs answer', 0) + counts.get('Permission', 0)
                active = counts.get('Running', 0) + counts.get('Stopping', 0)
                label = f'{active} active'
                if waiting:
                    label = f'{waiting} waiting' + (' · ' + label if active else '')
            else:
                label = _plural(library.get('total', 0), 'chat')
            threads = [r for r in library.get('threads', ()) if bool(r['running']) == agents
                       and _THREAD.fullmatch(r['id'])]
            if agents:
                threads.sort(key=lambda r: r['state'] not in ('Permission', 'Needs answer'))
            for thread in threads[:3]:
                title = ('★ ' if thread.get('favorite') else '') + console_cli.clean(thread['title'])
                rows.append(Row(key, title, '/chat ' + thread['id'], thread['state']))
            rows.append(Row(key, label, command, 'All tasks' if agents else 'Browse chats'))
        elif key == 'schedule':
            try:
                schedules = _schedules()
                label = _plural(len(schedules), 'schedule')
                browse = 'All schedules' if schedules else label
                if schedules and schedules[0][0] < 2:
                    label = schedules[0][3]
                for _, _, name, when in schedules:
                    rows.append(Row(key, name, '/schedule show ' + shlex.quote(name), when))
            except _ERRORS:
                label = browse = 'Unavailable'
            rows.append(Row(key, browse, command, 'Inspect'))
        elif key == 'pin':
            pins = view.sessions.pins
            label = _plural(len(pins), 'pin')
            if not view.sessions.name:
                label, command = 'Session pins', '/session'
            for line in pins:
                rows.append(Row(key, line, line, 'Pinned'))
            if not pins:
                rows.append(Row(key, 'Pin /status' if view.sessions.name else 'Choose a named session',
                                '/pin /status' if view.sessions.name else command, 'Set up pins'))
        else:
            try:
                hosts = console_remote.machines()
                favorites = [name for name in stars if name in hosts]
                label = _plural(len(favorites), 'favorite') if favorites else f'{len(hosts)} saved'
                for name in sorted(hosts, key=lambda n: n not in favorites):
                    favorite = name in favorites
                    rows.append(Row(key, ('★ ' if favorite else '') + name, '/remote connect ' + name,
                                    'Favorite' if favorite else 'Review SSH', name))
            except _ERRORS:
                label = 'Unavailable'
            rows.append(Row(key, 'Manage machines' if label != 'Unavailable' else label, command, 'SSH'))
        summary.append((command, label))
    return summary, rows, ''


def cache_summary(view, state):
    summary, _, hidden = _snapshot(view, state, *_load())
    view.home_summary = summary or [('/doctor', hidden)]


def draw_summary(view, put, y, available_rows, w):
    """Paint a cached snapshot. Never read files or contact the shell during a frame."""
    if w < 66 or available_rows < 4 or not getattr(view, 'home_summary', None):
        return False
    items = [*view.home_summary, ('/home', 'Browse & customize')]
    stride = 2 if available_rows >= 8 else 1
    for i, (draft, label) in enumerate(items):
        row = y + i//2 * stride
        x = 4 if i % 2 == 0 else w//2 + 1
        end = w//2 - 2 if i % 2 == 0 else w-3
        verb = draft.split()[0]
        offset = max(len(verb) + 2, 16 if w >= 88 else 11)
        put(row, x, verb, view.palette.ink(i/max(1, len(items)-1)))
        put(row, x+offset, _fit(label, end-x-offset), 'text')
        view.picks.setdefault(row, []).append((x, draft))
    return True


class Home:
    def __init__(self, view, args):
        if args and args != ['customize']:
            raise ValueError('Use /home or /home customize.')
        self.view = view
        self.order, self.stars = _load()
        self.custom = bool(args)
        self.rows, self.cells = [], {}
        self.note = self.hidden = ''
        self.selected = None
        self.page, self.scroll = 1, 0
        self.samples = Samples()
        self.refresh()

    def refresh(self):
        if self.custom:
            keys = self.order + [k for k in _SECTIONS if k not in self.order]
            rows = [Row(k, _SECTIONS[k], k) for k in keys]
        else:
            try:
                state = console_cli.execute(['status'])
            except _ERRORS:
                state = {}
            summary, rows, self.hidden = _snapshot(self.view, state, self.order, self.stars, self.samples)
            self.view.home_summary = summary or [('/doctor', self.hidden)]
            if self.hidden:
                self.samples = Samples()
                rows = [Row('status', self.hidden, '/doctor', 'Local checks')]
        self.rows, self.cells = rows, {}
        if self.selected is None:
            self.selected = self._identity(0)
        elif self.index < 0:
            # Do not silently act on a replacement after an update.
            self.selected = ()
        self.next_tick = None if self.custom else time.monotonic()+2

    def close(self):
        self.next_tick = None
        self.rows.clear()
        self.cells.clear()
        self.selected = None
        self.samples = None
        self.stars = []

    def _identity(self, i):
        row = self.rows[i]
        return row.section, row.draft

    @property
    def index(self):
        return next((i for i in range(len(self.rows)) if self._identity(i) == self.selected), -1)

    def _save(self, order, stars):
        try:
            with directory(create=True) as fd:
                if _settings(fd) != (self.order, self.stars):
                    self.note = 'Home changed elsewhere. Reopen /home.'
                    return
                storage.publish(fd, 'home', json.dumps(dict(sections=order, favorites=stars)).encode(),
                                replace=True)
        except _ERRORS:
            self.note = 'Cannot save. Check home.json and permissions.'
            return
        self.order, self.stars = order, stars
        self.refresh()
        self.note = 'Saved'

    def _customize(self):
        self.custom = not self.custom
        self.selected = None
        self.scroll = 0
        self.refresh()

    @staticmethod
    def primary(line):
        # Never run a pinned setting, custom command or recording by selecting it.
        return (line in ('/status', '/doctor', '/notifications open', '/agents', '/chats',
                         '/session', '/schedule', '/remote')
                or line.startswith(('/chat ', '/remote connect ', '/schedule show ')))

    def collection(self):
        rows = [Item(self._identity(i), row.label, _SECTIONS[row.section]) for i, row in enumerate(self.rows)]

        def actions(i):
            row = self.rows[i]
            if self.custom:
                return [('Toggle', ' '), ('Move up', '+'), ('Move down', '-')]
            options = [('Open' if self.primary(row.draft) else 'Fill prompt', '\n')]
            if row.machine:
                options.append(('Toggle favorite', 'f'))
            return options + [('Customize Home', 'c')]

        return Collection('Home', rows, self.index, actions, ' +-c' if self.custom else 'cf',
                          lambda i: setattr(self, 'selected', rows[i].id))

    def key(self, view, key):
        self.note = ''
        if key in ('\x1b', '\x03', '\x04'):
            if self.custom and key == '\x1b':
                self._customize()
                return
            return 'back'
        if key == 'c':
            self._customize()
            return
        if key == '\x12':
            self.refresh()
            return
        if key == curses.KEY_MOUSE:
            _, _, y, _, button = curses.getmouse()
            if button & (curses.BUTTON1_CLICKED | curses.BUTTON1_DOUBLE_CLICKED) and y in self.cells:
                self.selected = self.cells[y]
                if button & curses.BUTTON1_DOUBLE_CLICKED:
                    return self.key(view, '\n')
                return
            if not button & (curses.BUTTON4_PRESSED | curses.BUTTON5_PRESSED):
                return
            key = curses.KEY_UP if button & curses.BUTTON4_PRESSED else curses.KEY_DOWN
        i = self.index
        if key in (curses.KEY_UP, curses.KEY_DOWN, curses.KEY_PPAGE, curses.KEY_NPAGE,
                   curses.KEY_HOME, curses.KEY_END):
            step = self.page if key in (curses.KEY_PPAGE, curses.KEY_NPAGE) else 1
            i += -step if key in (curses.KEY_UP, curses.KEY_PPAGE) else step
            if key == curses.KEY_HOME:
                i = 0
            elif key == curses.KEY_END:
                i = len(self.rows)-1
            self.selected = self._identity(max(0, min(i, len(self.rows)-1)))
        elif i >= 0 and self.custom:
            order = self.order.copy()
            section = self.rows[i].section
            if key in (*_ENTER, ' '):
                if section not in order:
                    order.append(section)
                elif len(order) == 1:
                    self.note = 'Keep one section.'
                    return
                else:
                    order.remove(section)
            elif key in ('+', '-') and section in order:
                j = i + (-1 if key == '+' else 1)
                if not 0 <= j < len(order):
                    return
                order[i], order[j] = order[j], order[i]
            else:
                return
            self._save(order, self.stars)
        elif i >= 0 and (key in _ENTER or key == 'f'):
            # Check privacy again even when an input arrives just before a tick.
            self.refresh()
            if self.index < 0:
                return
            row = self.rows[self.index]
            if key in _ENTER:
                return 'draft', row.draft
            if row.machine:
                current = {r.machine for r in self.rows if r.machine}
                stars = [s for s in self.stars if s in current and s != row.machine]
                if row.machine not in self.stars:
                    stars.append(row.machine)
                self._save(self.order, stars)

    def draw(self, view, put, h, w, age=None):
        palette = view.palette
        title = 'Customize' if self.custom else 'Home'
        put(0, 2, 'lumen  /  ' + title, 'title')
        for i, letter in enumerate('lumen'):
            put(0, 2+i, letter, palette.ink(i/4))
        if w >= 38 and not self.custom:
            put(0, w-10, 'Hidden' if self.hidden else '● Live', 'muted' if self.hidden else 'good')
        put(1, 1, '─' * (w-3), 'rule')
        idx = self.index
        current = self.rows[idx] if idx >= 0 else None
        position = f'{idx+1}/{len(self.rows)}'
        first = 2
        if w >= 80 and h >= 27 and not self.custom and not self.hidden:
            palette.banner(put, 4, w, age, landscape=True)
            first = 12 if w >= WIDE_COLUMNS else 10
        heading = 'Home sections' if self.custom else 'Activity & shortcuts'
        if current is None:
            heading = 'Choose with ↑↓'
        elif w < 62 and not self.custom:
            heading = _SECTIONS[current.section]
        put(first, 2, _fit(heading, w-6-len(position)), 'accent')
        put(first, w-2-len(position), position, 'muted')
        first += 2 if h-first >= 17 else 1
        space = h-4-first
        stride = 2 if space >= 2*len(self.rows)-1 else 1
        self.page = (space+stride-1)//stride
        separate = (stride == 1 and not self.custom and
                    space >= len(self.rows)+len(self.order)-1)
        if idx >= 0:
            self.scroll = min(idx, max(self.scroll, idx+1-self.page))
        self.scroll = max(0, min(self.scroll, len(self.rows)-self.page))
        self.cells.clear()
        previous = None
        y = first-stride
        for i in range(self.scroll, min(len(self.rows), self.scroll+self.page)):
            row = self.rows[i]
            y += stride
            if separate and previous and previous != row.section:
                y += 1
            self.cells[y] = self._identity(i)
            tone = 'text'
            if i == idx:
                tone = palette.selection(0)
                put(y, 1, '▌', palette.ink(i/max(1, len(self.rows)-1)))
                put(y, 2, ' '*(w-4), tone)
                put(y, 2, '›', tone)
            x = 4
            if self.custom:
                put(y, x, '[x]' if row.section in self.order else '[ ]', tone)
                x += 4
            elif w >= 62:
                if row.section != previous:
                    put(y, x, _SECTIONS[row.section], tone if i == idx else
                        palette.ink(list(_SECTIONS).index(row.section)/(len(_SECTIONS)-1)))
                x += 19
            previous = row.section
            edge = w-3
            if w >= 42 and not self.custom:
                detail = _fit(row.detail, min(42, (edge-x)//2))
                edge -= width(detail)
                put(y, edge, detail, tone if i == idx else 'muted')
                edge -= 2
            put(y, x, _fit(row.label, edge-x), tone)
        palette.rail(put, h-4, w, age)
        if self.custom:
            action, hint = 'Space Show or hide', '+ Move up   - Move down   Esc Done'
            if w < 40:
                hint = '+/- Move   Esc Done'
            preview = 'Changes save immediately'
        else:
            verb = 'Open' if self.index >= 0 and self.primary(self.rows[self.index].draft) else 'Fill prompt'
            action = f'↑↓ Move   Enter {verb}   → Actions   / Filter   c Customize   Esc Back'
            if current and current.machine:
                action = '↑↓ Move   Enter Review   → Actions   f Favorite   c Customize   Esc Back'
            preview = current.draft if current else 'Choose with ↑↓'
            hint = ''
            if w < width(action)+3:
                action = '↑↓ Move   c Customize'
                hint = f'Enter {verb}   Esc Back'
                if current and current.machine:
                    action = 'f Favorite   c Edit'
                elif current and w < 42:
                    action = _fit(current.detail, w-13) + '  ·  c Edit'
        put(h-3, 2, _fit(preview, w-4), 'accent')
        put(h-2, 1, _fit(action, w-3), 'text')
        put(h-1, 1, _fit(self.note or hint, w-3), 'warning' if self.note else 'muted')
        view.screen.move(h-2, 0)
        view.screen.refresh()
