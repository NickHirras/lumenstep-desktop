# SPDX-License-Identifier: GPL-2.0-or-later
"""A quiet prompt snapshot and an explicitly opened, live console home."""
import curses
from console_lists import Collection, Item
from dataclasses import dataclass
from datetime import datetime, timedelta
from itertools import islice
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
import console_start as start
from console_start import remember_project as remember_project
import console_storage as storage


_SECTIONS = {'status': 'System', 'notifications': 'Notifications', 'issues': 'System issues',
             'agents': 'Assistant tasks', 'calendar': 'Upcoming events', 'project': 'Recent projects',
             'tabs': 'Saved layouts', 'jobs': 'Live activities', 'pin': 'Pinned commands',
             'chats': 'Recent chats', 'schedule': 'Schedules', 'remote': 'SSH machines'}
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
    target: object = None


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
                rows.append((5, '', name, 'Unavailable'))
                continue
            when = rule['when']
            condition = ' · AC only' if rule.get('ac') else ''
            if rule['state'] != 'armed':
                rows.append((5, '', name, automation._STATES[rule['state']] + condition))
            elif when in automation.TOPICS:
                rows.append((4, '', name, 'When ' + automation.CONDITIONS[when] + condition))
            else:
                days = int(when <= minute or rule['day'] >= day)
                if rule.get('weekdays'):
                    while (now.weekday() + days) % 7 >= 5:
                        days += 1
                label = ('Today', 'Tomorrow')[days] if days < 2 else (now + timedelta(days=days)).strftime('%A')
                rows.append((days, when, name, f'{label} {when}{condition}'))
    return sorted(rows)


def _plural(n, word):
    return f'{n} {word}' + ('' if n == 1 else 's')


def _fetch(topic):
    try:
        data = console_cli.execute([topic])
        if isinstance(data, dict):
            return data
    except _ERRORS:
        pass
    return {'unavailable': True}


def _private(data):
    return any(data.get(k) for k in ('sharing', 'locked', 'redacted', 'offline', 'error'))


def _hidden(state):
    return (state.get('sharing') is not False or _private(state) or state.get('unavailable')
            or os.getenv('LUMEN_MCP_SESSION_TOKEN'))


def _count(data, key):
    n = data.get(key)
    return n if type(n) is int and 0 <= n <= 999999 else 0


def _issues(values):
    if (values.get('Disk') or 0) >= 90:
        yield Row('issues', 'Home disk nearly full', '/doctor storage', reading('Disk', values['Disk']))
    if (values.get('Memory') or 0) >= 90:
        yield Row('issues', 'High memory use', '/status', reading('Memory', values['Memory']))
    if values.get('Battery') is not None and values['Battery'] <= 15:
        yield Row('issues', 'Low battery', '/power', reading('Battery', values['Battery']))


def _threads(library, agents):
    items = library.get('threads')
    if not isinstance(items, list) or library.get('unavailable'):
        return []
    threads = [r for r in items[:40] if isinstance(r, dict) and r.get('running') is agents
               and isinstance(r.get('id'), str) and _THREAD.fullmatch(r['id'])
               and isinstance(r.get('state'), str)]
    if agents:
        threads.sort(key=lambda r: r['state'] not in ('Permission', 'Needs answer'))
    return threads[:3]


def _snapshot(view, state, order, stars, samples=None):
    """Only aggregate labels and fixed commands may escape to the idle prompt."""
    if _hidden(state):
        return [], [], 'Details hidden while sharing' if state.get('sharing') else 'Desktop details unavailable'

    live = samples is not None
    chats = _fetch('chats') if 'chats' in order else {}
    if _private(chats):
        return [], [], 'Desktop details hidden'
    # The chats endpoint ranks favorites first. A large library may have
    # running tasks outside its 40-row response.
    separate = 'chats' not in order or live and _count(chats, 'total') > 40
    tasks = _fetch('agents') if 'agents' in order and separate else chats
    if _private(tasks):
        return [], [], 'Desktop details hidden'
    jobs = _count(state, 'job_count')
    job_label = '1 activity' if jobs == 1 else f'{jobs} activities'
    activity = _fetch('jobs') if live and 'jobs' in order and jobs else {}
    if _private(activity):
        return [], [], 'Desktop details hidden'

    metrics = {}
    if state.get('personal_login') is True and ('status' in order or 'issues' in order):
        samples = samples or Samples()
        battery = state.get('battery')
        if type(battery) not in (int, float) or not 0 <= battery <= 100:
            battery = None
        samples.system(battery)
        keys = ['CPU', 'Memory', 'Disk'] + (['Battery'] if battery is not None else [])
        metrics = {k: samples.series[k][-1] for k in keys}

    summary, rows = [], []
    for key in order:
        command = '/' + key
        if key == 'status':
            label = _plural(_count(state, 'window_count'), 'window') + ' · ' + job_label
            detail = label
            if metrics:
                values = {k: reading(k, v) for k, v in metrics.items()}
                label = f"RAM {values['Memory']} · Disk {values['Disk']}"
                detail = '   '.join(f'{k} {v}' for k, v in values.items())
            rows.append(Row(key, detail, command, 'Dashboard'))
        elif key == 'issues':
            issues = list(_issues(metrics))
            if not issues:
                continue
            rows.extend(issues)
            label, command = _plural(len(issues), 'issue'), '/health'
        elif key == 'project':
            projects = start.projects(view)
            if not projects:
                continue
            label = _plural(len(projects), 'project')
            for root, ident in projects:
                rows.append(Row(key, root.name, '/project ' + shlex.quote(str(root)),
                                'Current' if root == view.project_root else root.parent.name, target=ident))
        elif key == 'tabs':
            layouts = list(start.layouts())
            if not layouts:
                continue
            label, command = _plural(len(layouts), 'layout'), '/tabs list'
            for name, layout in layouts[:3]:
                rows.append(Row(key, name, '/tabs open ' + shlex.quote(name),
                                _plural(len(layout), 'tab'), target=layout))
            if len(layouts) > 3:
                rows.append(Row(key, 'All layouts', command, label))
        elif key == 'calendar':
            events = start.upcoming()
            if not events:
                continue
            command = '/open Calendar'
            label = '3+ events' if len(events) > 3 else _plural(len(events), 'event')
            for name, when, ident in events[:3]:
                rows.append(Row(key, name, command, when, target=ident))
        elif key == 'jobs':
            if not jobs:
                continue
            label = job_label
            for name, draft, detail, ident in islice(start.jobs(activity), 3):
                rows.append(Row(key, name, draft, detail, target=ident))
            rows.append(Row(key, label, command, 'All activities'))
        elif key == 'notifications':
            new, attention = _count(state, 'new'), _count(state, 'attention')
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
            agents = key == 'agents'
            library = tasks if agents else chats
            counts = library.get('counts')
            if not isinstance(counts, dict):
                counts = {}
            if library.get('unavailable'):
                label = 'Unavailable'
            elif agents:
                waiting = _count(counts, 'Needs answer') + _count(counts, 'Permission')
                active = _count(counts, 'Running') + _count(counts, 'Stopping')
                label = f'{active} active'
                if waiting:
                    label = f'{waiting} waiting' + (' · ' + label if active else '')
            else:
                label = _plural(_count(library, 'total'), 'chat')
            for thread in _threads(library, agents):
                title = ('★ ' if thread.get('favorite') else '') + start.title(thread.get('title'))
                rows.append(Row(key, title, '/chat ' + thread['id'], start.title(thread['state'])))
            rows.append(Row(key, label, command, 'All tasks' if agents else 'Browse chats'))
        elif key == 'schedule':
            try:
                schedules = _schedules()
                label = _plural(len(schedules), 'schedule')
                browse = 'All schedules' if schedules else label
                if schedules and schedules[0][0] < 4:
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
    # The shell can lock or start sharing while local sources are being read.
    if live:
        latest = _fetch('status')
        if _hidden(latest) or latest.get('personal_login') != state.get('personal_login'):
            return [], [], 'Desktop details hidden'
    if not summary:
        summary = [('/home customize', 'Choose sections')]
        rows = [Row(order[0], 'No items to show', '/home customize', 'Customize')]
    return summary, rows, ''


def cache_summary(view, state):
    summary, _, hidden = _snapshot(view, state, *_load())
    view.home_summary = [('/doctor', hidden)] if hidden else summary


def draw_summary(view, put, y, available_rows, w):
    """Paint a cached snapshot. Never read files or contact the shell during a frame."""
    if w < 34 or available_rows < 4 or not getattr(view, 'home_summary', None):
        return False
    columns = 2 if w >= 66 else 1
    items = view.home_summary[:columns*available_rows-1]
    if items[0][0] != '/home customize':
        items.append(('/home', 'Browse & customize'))
    needed = (len(items)+columns-1)//columns
    stride = 2 if available_rows >= 2*needed-1 else 1
    verbs = [draft if draft == '/open Calendar' else draft.split()[0] for draft, _ in items]
    offsets = [max([16 if w >= 88 else 11] + [len(v)+2 for v in verbs[c::columns]])
               for c in range(columns)]
    for i, (draft, label) in enumerate(items):
        row = y + i//columns * stride
        x = 4 if i % columns == 0 else w//2 + 1
        end = w//2 - 2 if columns == 2 and i % 2 == 0 else w-3
        offset = offsets[i % columns]
        cells = end-x-offset
        if width(label) > cells:
            label = 'Customize' if draft == '/home' else label.partition(' · ')[0]
        put(row, x, verbs[i], view.palette.ink(i/max(1, len(items)-1)))
        put(row, x+offset, _fit(label, cells), 'warning' if draft == '/health' else 'text')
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
            state = _fetch('status')
            summary, rows, self.hidden = _snapshot(self.view, state, self.order, self.stars, self.samples)
            self.view.home_summary = [('/doctor', self.hidden)] if self.hidden else summary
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
        return row.section, row.draft, row.target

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
                         '/session', '/schedule', '/remote', '/jobs', '/power', '/doctor storage',
                         '/tabs list', '/home customize')
                or line.startswith(('/chat ', '/remote connect ', '/schedule show ', '/jobs show ')))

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
            if button & (curses.BUTTON1_CLICKED | curses.BUTTON1_DOUBLE_CLICKED | curses.BUTTON3_CLICKED) and y in self.cells:
                self.selected = self.cells[y]
                if button & curses.BUTTON3_CLICKED:
                    return 'actions'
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
