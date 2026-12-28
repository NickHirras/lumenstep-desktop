# SPDX-License-Identifier: GPL-2.0-or-later
"""Foreground command center. Only refresh collects data. Cards open fixed destinations."""
import curses
from datetime import datetime
import json
import time

import clock_format
from console_art import outcome
from console_dashboard import Samples
from console_home import _count, _fetch, _fit, _hidden, _plural, _private, _threads
import console_lists as lists
from console_monitor import BLOCKS, directory, reading, trace
from console_queue import summary as jobs_summary
from console_rich import clip, width
import console_start as start
import console_storage as storage
from demo_mode import private_window


_SECTIONS = {'status': 'System', 'windows': 'Windows', 'workspace': 'Workspaces',
             'jobs': 'Jobs', 'agents': 'Agents', 'calendar': 'Calendar', 'activity': 'Activity'}
_INTERVAL = {'windows': 4, 'workspace': 4, 'jobs': 2, 'agents': 4, 'calendar': 60}
_ERRORS = (ValueError, RuntimeError, OSError)
_WIDE = 78


def _settings(fd):
    raw, _ = storage.read(fd, 'center', 'preference', 1024)
    if raw is None:
        return list(_SECTIONS), [], False
    if len(raw) <= 1024:
        try:
            data = json.loads(raw)
            order, hidden, compact = data['order'], data['hidden'], data['compact']
            if (set(data) == {'order', 'hidden', 'compact'} and type(compact) is bool
                    and isinstance(order, list) and len(order) == len(_SECTIONS) and set(order) == set(_SECTIONS)
                    and isinstance(hidden, list) and len(set(hidden)) == len(hidden) and set(hidden) < set(order)):
                return order, hidden, compact
        except (ValueError, TypeError, KeyError, RecursionError):
            pass
    raise ValueError('Invalid Center preferences.')


def _windows(data, state):
    rows = []
    for item in data.get('windows') or ():
        if not isinstance(item, dict):
            continue
        title = item.get('title')
        app = start.title(item.get('app')) or 'Window'
        if (not isinstance(title, str) or item.get('protected') or item.get('private')
                or private_window(start.title(item.get('app_id')), title)):
            title = ''
        title = start.title(title)
        label = app + (' · ' + title if title and title != app else '')
        focused = item.get('focused')
        desk = _count(item, 'workspace')
        detail = 'Minimized' if item.get('minimized') else f'Workspace {desk}' if desk else ''
        rows.append((not focused, ('● ' if focused else '  ') + label, detail))
    rows.sort(key=lambda row: row[0])
    return _plural(_count(state, 'window_count'), 'window'), [(s, d) for _, s, d in rows[:5]]


def _card(section, data, state, view, clock):
    """Keep just display text. Never copy drafts, receipt tokens, job handles or thread IDs."""
    if section == 'calendar':
        rows = []
        for name, when, _ in start.upcoming():
            day, _, stamp = when.rpartition(' ')
            formatted = clock_format.format_value(stamp, mode=clock)
            rows.append((name, day+' '+formatted if formatted else when))
        return 'Next 7 days', rows
    if section == 'activity':
        changes = getattr(view, 'activity', ())
        undo = sum(bool(e.receipts) for e in changes)
        badge = f'{undo} with undo' if undo else 'This console'
        return badge, [(clock_format.format_time(e.when, mode=clock) + '  ' + start.title(e.title),
                        'Undo available' if e.receipts else start.title(e.summary)) for e in changes[:5]]
    if section == 'jobs':
        rows = []
        if jobs_summary:
            try:
                rows = [(start.title(label), 'Build') for label in jobs_summary(view)[:3]]
            except _ERRORS:
                rows.append(('Build queue unavailable', ''))
        # Keep measured percentages distinct from arbitrary application labels.
        measured = {}
        source = data.get('jobs')
        if isinstance(source, list):
            for job in source[:40]:
                if isinstance(job, dict) and isinstance(job.get('id'), str):
                    pct = job.get('percent')
                    valid = type(pct) is int and 0 <= pct <= 100 and not job.get('stopping')
                    measured.setdefault(job['id'], pct if valid else None)
        jobs = [(name, measured[ident] if measured[ident] is not None else detail)
                for name, _, detail, ident in start.jobs(data)]
        if data.get('unavailable'):
            jobs = [('Desktop jobs unavailable', '')]
        # Keep both sources visible even if only two lines fit.
        return _plural(_count(state, 'job_count'), 'desktop job'), jobs[:1] + rows + jobs[1:5]
    if data.get('unavailable'):
        return 'Unavailable', [('Ctrl+R to retry', '')]
    if section == 'windows':
        return _windows(data, state)
    if section == 'workspace':
        desks = [d for d in data.get('workspaces') or () if isinstance(d, dict)]
        desks.sort(key=lambda d: not d.get('active'))
        return _plural(len(desks), 'desk'), [
            (('● ' if d.get('active') else '  ') + start.title(d.get('name')),
             _plural(_count(d, 'windows'), 'window')) for d in desks[:5]]
    counts = data.get('counts') if isinstance(data.get('counts'), dict) else {}
    waiting = _count(counts, 'Needs answer') + _count(counts, 'Permission')
    active = _count(counts, 'Running') + _count(counts, 'Stopping')
    badge = f'{waiting} waiting' if waiting else f'{active} active'
    return badge, [(start.title(t.get('title')) or 'Assistant', start.title(t['state']))
                   for t in _threads(data, True)]


_EMPTY = {'windows': 'No windows open', 'workspace': 'No workspaces', 'jobs': 'No jobs running',
          'agents': 'No active agents', 'calendar': 'No upcoming local events', 'activity': 'No changes yet'}


class Center:
    layout_name = 'center'

    def __init__(self, view, args):
        if args and args not in (['customize'], ['compact']):
            raise ValueError('Use /center, /center compact or /center customize.')
        self.view = view
        self.note = ''
        try:
            with directory() as fd:
                self.settings = _settings(fd)
        except _ERRORS:
            self.settings = list(_SECTIONS), [], False
            self.note = 'Check center.json and permissions.'
        self.order, self.excluded, self.compact = self.settings
        if args == ['compact']:
            self.compact = True
        self.custom = args == ['customize']
        self.selected = self.sections[0]
        self.cells = {}
        self.scroll = 0
        self.page = 1
        self.clock_mode = clock_format.effective_clock_format()
        self._clear()
        self.refresh()

    @property
    def sections(self):
        return [s for s in self.order if self.custom or s not in self.excluded]

    @property
    def index(self):
        return self.sections.index(self.selected)

    def _clear(self, message=''):
        self.hidden = message
        self.personal = None
        self.samples = Samples()
        self.cards = {}
        self.due = {}
        self.counts = None
        self.cells.clear()

    def close(self):
        self._clear()
        self.next_tick = None

    def _allowed(self, state):
        if _hidden(state):
            self._clear('Hidden while sharing' if state.get('sharing') else 'Desktop unavailable')
            return False
        personal = state.get('personal_login') is True
        if self.personal is not None and self.personal != personal:
            self._clear('Desktop changed')
            return False
        self.personal = personal
        self.hidden = ''
        return True

    def refresh(self):
        self.cells.clear()
        if self.custom:
            self.next_tick = None
            return
        now = time.monotonic()
        self.next_tick = now + 1
        visible = getattr(getattr(self.view, 'workspace', None), 'visible', None)
        if (getattr(self.view, 'browser', None) or getattr(self.view, 'compact', False)
                or visible and not visible(self.view)):
            # The filter and action menu contain only fixed section names.
            self._clear()
            return
        state = _fetch('status')
        if not self._allowed(state):
            return
        stamp = datetime.now()
        self.clock = stamp.strftime('%a %d %b   ') + clock_format.format_time(stamp, mode=self.clock_mode, seconds=True)
        counts = (_count(state, 'window_count'), state.get('workspace'), _count(state, 'job_count'))
        if self.counts and counts[:2] != self.counts[:2]:
            self.due['windows'] = self.due['workspace'] = 0
        if self.counts and counts[2] != self.counts[2]:
            self.due['jobs'] = 0
        self.counts = counts
        check = False
        for section in self.sections:
            if section == 'status':
                if self.personal:
                    battery = state.get('battery')
                    if type(battery) not in (float, int) or not 0 <= battery <= 100:
                        battery = None
                    self.samples.system(battery)
                    self.samples.network(state.get('device'), False)
                else:
                    self.samples.preview()
                continue
            if now < self.due.get(section, 0):
                continue
            data = {}
            if section in _INTERVAL:
                self.due[section] = now + _INTERVAL[section]
                empty = (section == 'jobs' and not counts[2]) or (section == 'windows' and not counts[0])
                if not empty or (section == 'jobs' and jobs_summary):
                    check = True
                if section != 'calendar' and not empty:
                    data = _fetch(section)
                    if _private(data):
                        self._clear('Details hidden')
                        return
            self.cards[section] = _card(section, data, state, self.view, self.clock_mode)
        # The desktop may lock or start sharing while another service responds.
        if check:
            self._allowed(_fetch('status'))

    def _save(self, order, excluded, compact):
        try:
            with directory(create=True) as fd:
                if _settings(fd) != self.settings:
                    self.note = 'Changed elsewhere. Reopen /center.'
                    return
                raw = json.dumps(dict(order=order, hidden=excluded, compact=compact)).encode()
                storage.publish(fd, 'center', raw, replace=True)
        except _ERRORS:
            self.note = 'Cannot save. Check center.json and permissions.'
            return
        self.settings = order, excluded, compact
        self.order, self.excluded, self.compact = self.settings
        self.cells.clear()
        self.note = 'Saved' if self.custom else ''

    def collection(self):
        if self.hidden:
            return None
        rows = [lists.Item(s, _SECTIONS[s], '/open Calendar' if s == 'calendar' else '/' + s)
                for s in self.sections]

        def actions(i):
            if self.custom:
                return [('Toggle', ' '), ('Move up', '+'), ('Move down', '-')]
            verb = 'Fill prompt' if rows[i].id == 'calendar' else 'Open'
            return [(verb, '\n'), ('Expand' if self.compact else 'Compact', 'm'), ('Customize', 'c')]

        return lists.Collection('Center', rows, self.index, actions, ' +-cm' if self.custom else 'cm',
                                lambda i: setattr(self, 'selected', rows[i].id))

    def key(self, view, key):
        self.note = ''
        if key in lists.BACK and not (self.custom and key in ('\x1b', curses.KEY_LEFT)):
            return 'back'
        if key == 'c' or key in lists.BACK:
            self.custom = not self.custom
            self._clear()
            if self.selected not in self.sections:
                self.selected = self.sections[0]
            self.scroll = 0
            self.refresh()
            return
        if key == '\x12':
            self.due.clear()
            self.refresh()
            return
        if self.hidden:
            return
        if key == curses.KEY_MOUSE:
            _, x, y, _, event = curses.getmouse()
            if event & (curses.BUTTON4_PRESSED | curses.BUTTON5_PRESSED):
                key = curses.KEY_UP if event & curses.BUTTON4_PRESSED else curses.KEY_DOWN
            else:
                hit = next((s for left, right, s in self.cells.get(y, ()) if left <= x < right), None)
                if not hit or not event & (curses.BUTTON1_CLICKED | curses.BUTTON1_DOUBLE_CLICKED | curses.BUTTON3_CLICKED):
                    return
                self.selected = hit
                if event & curses.BUTTON3_CLICKED:
                    return 'actions'
                if not event & curses.BUTTON1_DOUBLE_CLICKED:
                    return
                key = '\n'
        i = self.index
        moves = {curses.KEY_UP: i-1, curses.KEY_DOWN: i+1, curses.KEY_HOME: 0, curses.KEY_END: len(self.sections)-1,
                 curses.KEY_PPAGE: i-self.page, curses.KEY_NPAGE: i+self.page}
        if key in moves:
            self.selected = self.sections[max(0, min(moves[key], len(self.sections)-1))]
        elif key == 'm':
            self._save(self.order, self.excluded, not self.compact)
        elif self.custom:
            order, excluded = self.order.copy(), self.excluded.copy()
            if key in (*lists.ENTER, ' '):
                if self.selected in excluded:
                    excluded.remove(self.selected)
                elif len(excluded) == len(order)-1:
                    self.note = 'Keep one section.'
                    return
                else:
                    excluded.append(self.selected)
            elif key in ('+', '-'):
                j = i + (-1 if key == '+' else 1)
                if not 0 <= j < len(order):
                    return
                order[i], order[j] = order[j], order[i]
            else:
                return
            self._save(order, excluded, self.compact)
        elif key in lists.ENTER and self._allowed(_fetch('status')):
            if self.selected == 'calendar':
                return 'draft', '/open Calendar'
            return 'run', lists.Command((self.selected,))

    def _metrics(self, put, y, x, cells, height):
        palette = self.view.palette
        keys = ['CPU', 'Memory', '↓ Down']
        if self.samples.series['Battery'] and self.samples.series['Battery'][-1] is not None:
            keys.append('Battery')
        inline = cells < _WIDE-6
        for i, key in enumerate(keys):
            ink = palette.ink(i/(len(keys)-1))
            series = self.samples.series[key]
            value = reading(key, series[-1] if series else None)
            label = 'Network ↓' if key == '↓ Down' else key
            if inline:
                left, top = x, y+i
                limit = x+cells
                chart_x = x + (10 if cells >= 30 else 5)
                if cells < 30:
                    label = {'Memory': 'RAM', 'Network ↓': '↓', 'Battery': 'Bat'}.get(label, label)
                span = min(60, limit-width(value)-1-chart_x)
                chart_y, levels = top, 1
            else:
                left = x + i*(cells+3)//len(keys)
                limit = x + (i+1)*(cells+3)//len(keys)-3
                if i:
                    for row in range(height):
                        put(y+row, left-2, '│', 'rule')
                top, chart_x, chart_y = y, left, y+1
                span = min(60, limit-left)
                levels = height-1-int(height >= 4)
                if width(label)+1+width(value) > limit-left:
                    label = 'Net ↓' if width(value)+6 <= limit-left else '↓'
            put(top, left, label, ink)
            low = key == 'Battery' and series[-1] <= 15
            put(top, limit-width(value), value, 'warning' if low else 'title')
            history, values, scale = trace(self.samples, key, span)
            for row in range(levels):
                floor = 8*(levels-row-1)
                line = ''
                for v in history:
                    units = 0 if v is None else max(1, round(v/scale * 8*levels))
                    line += BLOCKS[min(8, units-floor)-1] if units > floor else ' '
                pad = '·' if row == levels-1 else ' '
                put(chart_y+row, chart_x, pad*(span-len(line)), 'rule')
                put(chart_y+row, chart_x+span-len(line), line, ink)
            if not inline and height >= 4:
                if key == '↓ Down':
                    up = self.samples.series['↑ Up']
                    caption = '↑ ' + reading('↑ Up', up[-1] if up else None)
                elif values:
                    caption = f'Peak {max(values):.0f}%'
                    average = f'  Avg {sum(values)/len(values):.0f}%'
                    if width(caption+average) <= limit-left:
                        caption += average
                else:
                    caption = 'No reading yet'
                put(y+height-1, left, clip(caption, limit-left), 'muted')

    def _section(self, put, section, y, x, cells, size):
        palette = self.view.palette
        ink = palette.ink(list(_SECTIONS).index(section)/(len(_SECTIONS)-1))
        for row in range(y, y+size):
            self.cells.setdefault(row, []).append((x, x+cells, section))
        selected = section == self.selected
        tone = palette.selection(0) if selected else ink
        title = _SECTIONS[section]
        if self.custom:
            title = ('[ ] ' if section in self.excluded else '[x] ') + title
            badge = '' if cells < 38 else 'Hidden' if section in self.excluded else 'Visible'
        elif section == 'status':
            badge = 'Sample' if not self.personal else '1s'
            if cells >= 38:
                badge = 'Sample charts' if not self.personal else 'Live  ·  1s intervals'
        else:
            badge, rows = self.cards[section]
        end = x+cells
        put(y, x, '▌' if selected else ' ', ink)
        put(y, x+1, ('› ' if selected else '  ') + title + ' ', tone)
        gap = cells-5-width(title)-width(badge)
        if gap >= 0:
            if gap and not self.custom:
                put(y, x+4+width(title), '─'*gap, 'rule')
            put(y, end-width(badge), badge, 'muted')
        if self.custom:
            return
        if section == 'status':
            self._metrics(put, y+1, x+3, cells-3, size-1)
            return
        if not rows:
            put(y+1, x+3, _fit(_EMPTY[section], cells-3), 'muted')
        for j, (name, detail) in enumerate(rows[:size-1], 1):
            color = 'muted'
            if type(detail) is int:
                percent, detail = detail, f'{detail}%'
                color = 'accent'
                if cells >= 34:
                    span = min(20, cells//3)
                    palette.progress(put, y+j, end-5-span, span, percent/100)
                    put(y+j, x+3, _fit(name, cells-span-10), 'text')
                    put(y+j, end-width(detail), detail, color)
                    continue
            elif section in ('activity', 'agents'):
                mark, color = outcome(detail)
                if mark and width(detail)+2 <= cells-10:
                    detail = mark + ' ' + detail
            if width(detail) > cells-10:
                detail = ''
            space = cells-3-(width(detail)+2 if detail else 0)
            put(y+j, x+3, _fit(name, space), 'text')
            if detail:
                put(y+j, end-width(detail), detail, color)

    def _body(self, put, space, w):
        # Pair neighboring sections. History always spans the full width.
        bands = []
        for s in self.sections:
            if (not self.custom and w >= _WIDE and s != 'status' and bands
                    and len(bands[-1]) == 1 and bands[-1][0] != 'status'):
                bands[-1].append(s)
            else:
                bands.append([s])
        count = len(bands) - int(['status'] in bands)
        system = 0
        if ['status'] in bands and not self.custom:
            if w < _WIDE:
                battery = self.samples.series['Battery']
                system = 4 + int(bool(battery) and battery[-1] is not None)
            elif self.compact:
                system = 3
            else:
                system = max(3, min(6, space - 5*count))
        if self.custom:
            size = 1
            gap = int(space >= len(bands)*2-1)
        else:
            remaining = space-system
            gap = int(not self.compact and remaining >= count*4)
            size = 2 if self.compact else max(3, min(6, remaining//max(1, count)-gap))
        sizes = [system if band == ['status'] and not self.custom else size for band in bands]
        current = next(i for i, band in enumerate(bands) if self.selected in band)
        self.scroll = min(self.scroll, current)
        while sum(sizes[self.scroll:current+1]) + gap*(current-self.scroll) > space:
            self.scroll += 1
        while self.scroll and sum(sizes[self.scroll-1:]) + gap*(len(bands)-self.scroll) <= space:
            self.scroll -= 1
        y = 2
        self.page = 0
        for band, height in zip(bands[self.scroll:], sizes[self.scroll:]):
            if y+height > space+2:
                break
            self.page += len(band)
            for col, s in enumerate(band):
                x = 1 if not col else w//2+1
                end = w-2 if col or len(band) == 1 else w//2-2
                self._section(put, s, y, x, end-x, height)
            y += height+gap

    def draw(self, view, put, h, w, age=None):
        palette = view.palette
        self.cells.clear()
        if h < 12 or w < 24:
            put(0, 0, clip('Enlarge · Esc Back', w-1), 'muted')
            view.screen.refresh()
            return
        title = 'Customize' if self.custom else 'Center'
        put(0, 2, 'lumen  /  ' + title, 'title')
        for i, letter in enumerate('lumen'):
            put(0, 2+i, letter, palette.ink(i/4))
        position = f'{self.index+1}/{len(self.sections)}'
        if w >= 28 or not self.custom:
            put(0, w-2-len(position), position, 'muted')
        if self.personal is not None and w >= 30+width(self.clock):
            put(0, w-9-width(self.clock), self.clock, 'muted')
        palette.rail(put, 1, w, age)
        if self.custom:
            action, hint = 'Space Show or hide   + Move up   - Move down', 'Changes save immediately   Esc Done'
            if w < 48:
                action, hint = 'Space Show or hide', '+/- Move   Esc Done'
        elif self.hidden or self.personal is None:
            put(3, 2, self.hidden or 'Refreshing…', 'warning')
            action, hint = 'Ctrl+R Refresh', 'Esc Back'
        else:
            command = '/open Calendar' if self.selected == 'calendar' else '/' + self.selected
            verb = 'Fill' if self.selected == 'calendar' else 'Open'
            mode = 'Expand' if self.compact else 'Compact'
            action = f'Enter {verb} {command}   → Actions   / Filter'
            if self.selected == 'activity':
                action = 'Enter /activity to review undo   → Actions   / Filter'
            hint = f'↑↓ Move   c Customize   m {mode}   Ctrl+R Refresh   Esc Back'
            if width(hint) > w-4:
                hint = f'↑↓  c Edit  m {mode}  Esc Back'
            if width(action) > w-4:
                action = f'Enter {command}'
            if width(hint) > w-4:
                hint = '↑↓  c Edit  m  Esc'
        if self.custom or self.personal is not None:
            self._body(put, h-5, w)
        put(h-3, 1, '─'*(w-3), 'rule')
        put(h-2, 2, _fit(action, w-4), 'accent')
        put(h-1, 2, _fit(self.note or hint, w-4), 'warning' if self.note else 'muted')
        view.screen.move(h-2, 0)
        view.screen.refresh()
