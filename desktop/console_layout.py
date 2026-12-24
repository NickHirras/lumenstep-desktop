# SPDX-License-Identifier: GPL-2.0-or-later
"""Live window map. Desk browsing stays local until Switch or Focus."""
from collections import Counter
import curses
import time

import console_cli
import console_lists as lists
from console_rich import clip, width


_ERRORS = (OSError, RuntimeError, ValueError, KeyError, TypeError)
_CHANGED = 'Changed · select again'


def _project(frame, area, cols, rows):
    """Round shared edges once, clipping off-screen frames to the work area."""
    x, y, w, h = frame
    aw, ah = area
    if x >= aw or y >= ah or x+w <= 0 or y+h <= 0:
        return None

    def bounds(start, end, extent, cells):
        left = min(cells-1, max(0, round(start*cells/extent)))
        return left, max(left+1, min(cells, round(end*cells/extent)))

    left, right = bounds(x, x+w, aw, cols)
    top, bottom = bounds(y, y+h, ah, rows)
    return left, top, right-left, bottom-top


def _box(put, x, y, w, h, chosen, label='', detail=''):
    edge = 'accent' if chosen else 'rule'
    if w < 3 or h < 2:
        put(y, x, clip(('◆' if chosen else '▪') + label, w), edge)
        return
    tl, tr, bl, br, bar, side = '┏┓┗┛━┃' if chosen else '┌┐└┘─│'
    put(y, x, tl + bar*(w-2) + tr, edge)
    for row in range(y+1, y+h-1):
        put(row, x, side + ' '*(w-2) + side, edge)
    put(y+h-1, x, bl + bar*(w-2) + br, edge)
    if label and h > 2:
        middle = y+(h-1)//2
        title = clip(('› ' if chosen and w >= 7 else '') + label, w-2)
        put(middle, x+(w-width(title))//2, title, 'title' if chosen else 'text')
        if h >= 5 and 0 < width(detail) <= w-4:
            put(middle+1, x+(w-width(detail))//2, detail, 'muted')


class Layout:
    layout_name = 'layout'

    def __init__(self, view, args):
        if args:
            raise ValueError('Use /layout without arguments.')
        self.rpc = console_cli.rpc
        self.close()
        self.refresh()

    def collection(self):
        # Own the shared browser so sharing can revoke the menu and filter too.
        return None

    def close(self):
        self.data = self.browser = self.next_tick = self.selected = self.desk = None
        self.rows, self.hits = [], []
        self.note = self.hidden = ''

    def _hide(self, message):
        self.close()
        self.hidden = message
        self.next_tick = time.monotonic() + 2

    @property
    def index(self):
        return next((i for i, v in enumerate(self.rows) if v['identity'] == self.selected), -1)

    def _select(self, index):
        self.selected = self.rows[index]['identity']
        self.note = ''

    def _browse(self, desk):
        self.desk = desk
        self.rows = [v for v in self.data['views'] if v['desk'] == desk]
        self.selected = self.browser = None
        self.hits.clear()
        self.note = ''
        if self.rows:
            self._select(next((i for i, v in enumerate(self.rows) if v['focused']), 0))

    def refresh(self):
        try:
            data = self.rpc(['windows', 'layout'])
            if data.get('redacted') or data.get('sharing'):
                return self._hide('Hidden while sharing')
            if data.get('offline') or data.get('locked') or not data.get('desks') or not data.get('revision'):
                return self._hide('Desktop unavailable')
            old = self.data
            recovering = bool(self.hidden)
            self.data, self.hidden = data, ''
            self.next_tick = time.monotonic() + 1
            if not old:
                self._browse(data['active'])
                if recovering:
                    self.selected, self.note = None, '↑↓ Select a window'
                return
            if not any(d['id'] == self.desk for d in data['desks']):
                self._browse(data['active'])
                self.selected, self.note = None, _CHANGED
                return
            self.rows = [v for v in data['views'] if v['desk'] == self.desk]
            self.hits.clear()
            if ((self.selected and self.index < 0) or
                    (self.browser and self.browser.stack and data['revision'] != old['revision'])):
                self.selected = self.browser = None
                self.note = _CHANGED
            if self.browser:
                self.browser.update(self._collection())
        except _ERRORS:
            self._hide('Desktop unavailable')

    def _actions(self, i):
        win = self.rows[i]
        wid = str(win['id'])
        actions = [('Focus', ('focus', wid))]
        destinations = [(f"{d['number']}  {d['name']}", ('move', wid, str(d['id'])))
                        for d in self.data['desks'] if d['id'] != self.desk]
        if win['movable'] and destinations:
            actions.append(('Move to desk', destinations))
        if self.desk != self.data['active']:
            actions.append(('Switch to desk', ('switch', str(self.desk))))
        if win['arrange']:
            positions = [(p.capitalize(), ('tile', wid, p)) for p in win['positions']]
            if positions:
                actions.append(('Tile', positions))
            if win['state'] == 'floating':
                actions.append(('Resize', [(d.capitalize(), ('adjust', wid, d))
                                           for d in ('wider', 'narrower', 'taller', 'shorter')]))
                actions.append(('Center', ('adjust', wid, 'center')))
            else:
                actions.append(('Restore', ('tile', wid, 'restore')))
            if win['state'] != 'maximized':
                actions.append(('Maximize', ('tile', wid, 'maximize')))
        return actions

    def _collection(self):
        items = [lists.Item(v['identity'], f"@{v['id']}  {v['app']}", v['state'], v['output'])
                 for v in self.rows]
        return lists.Collection('Layout', items, self.index, self._actions)

    def _request(self, *action):
        self.browser = None
        self.hits.clear()
        try:
            reply = self.rpc(['windows', 'layout', self.data['revision'], *action])
            if reply.get('redacted'):
                return self._hide('Hidden while sharing')
            self.note = ''
            if action[0] == 'move':
                self.selected = None
                self.note = 'Move requested'
        except _ERRORS as exc:
            self.selected = None
            self.note = ('Placement constrained' if str(exc).startswith('Placement constrained')
                         else 'Check map · reselect')
        self.refresh()

    def _mouse(self):
        _, x, y, _, event = curses.getmouse()
        if event & (curses.BUTTON4_PRESSED | curses.BUTTON5_PRESSED):
            return curses.KEY_UP if event & curses.BUTTON4_PRESSED else curses.KEY_DOWN
        if not event & (curses.BUTTON1_CLICKED | curses.BUTTON1_DOUBLE_CLICKED | curses.BUTTON3_CLICKED):
            return
        for left, top, w, h, kind, value in reversed(self.hits):
            if left <= x < left+w and top <= y < top+h:
                if kind == 'desk':
                    self._browse(value)
                    if event & curses.BUTTON1_DOUBLE_CLICKED:
                        return 's'
                elif kind == 'key':
                    return value
                else:
                    self._select(value)
                    if event & curses.BUTTON3_CLICKED:
                        return curses.KEY_RIGHT
                    if event & curses.BUTTON1_DOUBLE_CLICKED:
                        return '\n'
                return

    def key(self, view, key):
        if self.browser:
            result = self.browser.key(key)
            if result == 'back':
                self.browser = None
            elif result:
                self._select(self.browser.positions[self.browser.selected])
                self._request(*result)
            return
        if key == curses.KEY_MOUSE:
            key = self._mouse()
        if key in lists.BACK:
            return 'back'
        if key == '\x12':
            return self.refresh()
        if self.hidden:
            return
        desks = self.data['desks']
        if key in ('\t', curses.KEY_BTAB, curses.KEY_NPAGE, curses.KEY_PPAGE):
            delta = 1 if key in ('\t', curses.KEY_NPAGE) else -1
            idx = next(i for i, d in enumerate(desks) if d['id'] == self.desk)
            self._browse(desks[(idx+delta) % len(desks)]['id'])
        elif isinstance(key, str) and len(key) == 1 and key in '12345678' and int(key) <= len(desks):
            self._browse(desks[int(key)-1]['id'])
        elif key == 's':
            self._request('switch', str(self.desk))
        elif key == 'n' and self.data['can_create']:
            self._request('create')
        elif key in (curses.KEY_UP, curses.KEY_DOWN, curses.KEY_HOME, curses.KEY_END) and self.rows:
            pos = {curses.KEY_UP: self.index-1, curses.KEY_DOWN: self.index+1,
                   curses.KEY_HOME: 0, curses.KEY_END: len(self.rows)-1}[key]
            self._select(max(0, min(len(self.rows)-1, pos)))
        elif key in lists.ENTER and self.index >= 0:
            self._request('focus', str(self.rows[self.index]['id']))
        elif key == curses.KEY_RIGHT and self.index >= 0:
            self.browser = lists.Browser(self._collection())
            self.browser.key(key)
        elif isinstance(key, str) and key.isprintable():
            self.browser = lists.Browser(self._collection())
            if key != '/':
                self.browser.filter(key)

    def _strip(self, put, palette, w):
        desks = self.data['desks']
        labels = [('● ' if d['id'] == self.data['active'] else '') + f"{d['number']} {d['name']}" for d in desks]
        if sum(map(width, labels))+3*len(desks) > w-3:
            labels = [('●' if d['id'] == self.data['active'] else '') + str(d['number']) for d in desks]
        pad = ' ' if sum(map(width, labels))+3*len(desks) <= w-3 else ''
        x = 1
        for d, label in zip(desks, labels):
            text = pad + label + pad
            put(2, x, text, palette.selection(0) if d['id'] == self.desk else 'muted')
            self.hits.append((x, 2, width(text), 1, 'desk', d['id']))
            x += width(text)+1

    def _map(self, put, palette, h, w):
        wide = w >= 78 and h >= 17
        cols = w-3-(min(w//3, 33) if wide else 0)
        rows = h-7
        x, y = 1, 3
        index = self.index
        target = self.rows[index] if index >= 0 else None
        anchor = target or next(iter(self.rows), None)
        _box(put, x, y, cols, rows, False)
        if not anchor:
            put(y+rows//2, x+2, clip('No visible windows', cols-4), 'muted')
        else:
            # The switcher returns front to back. Keep selection reachable
            # even behind a maximized window, without changing desktop focus.
            counts = Counter(v['app'] for v in self.rows)
            order = sorted(reversed(range(len(self.rows))), key=lambda i: i == index)
            for i in order:
                v = self.rows[i]
                if v['output'] != anchor['output'] or not v['frame']:
                    continue
                rect = _project(v['frame'], v['area'], cols-2, rows-2)
                if not rect:
                    continue
                dx, dy, cw, ch = rect
                left, top = x+1+dx, y+1+dy
                fw, fh = v['frame'][2:]
                label = v['app'] if counts[v['app']] == 1 else f"@{v['id']} {v['app']}"
                _box(put, left, top, cw, ch, i == index, label, f"{fw} × {fh}")
                self.hits.append((left, top, cw, ch, 'window', i))
        if wide:
            side = x+cols+2
            put(y, side, f'Windows  {len(self.rows)}', 'title')
            page = (rows-1)//2
            first = max(0, min(index-page//2, len(self.rows)-page))
            for i in range(first, min(first+page, len(self.rows))):
                v = self.rows[i]
                row = y+1+2*(i-first)
                label = ('› ' if i == index else '  ') + f"@{v['id']}  {v['app']}"
                put(row, side, clip(label, w-side-1), palette.selection(0) if i == index else 'text')
                detail = ('● ' if v['focused'] else '  ') + v['state'] + '  ·  ' + v['output']
                put(row+1, side, clip(detail, w-side-1), 'muted')
                self.hits.append((side, row, w-side-1, 2, 'window', i))
        if target:
            info = f"@{target['id']} {target['app']}  ·  {target['state']}  ·  {target['output']}"
            if target['frame']:
                a, b, c, d = target['frame']
                info += f'  ·  {c} × {d} at {a}, {b}'
            put(h-4, 1, clip(info, w-3), 'title')

    def _controls(self, put, y, w, controls, style):
        x = 1
        for label, key in controls:
            put(y, x, label, style)
            self.hits.append((x, y, width(label), 1, 'key', key))
            x += width(label) + (3 if w >= 62 else 2)

    def draw(self, view, put, h, w, age=None):
        if self.browser:
            return self.browser.draw(view, put, h, w, age)
        palette = view.palette
        self.hits.clear()
        title = 'lumen  /  Layout' if w >= 42 else 'Layout'
        if not self.hidden:
            desk = next(d for d in self.data['desks'] if d['id'] == self.desk)
            title += '  /  ' + desk['name']
            self._strip(put, palette, w)
            self._map(put, palette, h, w)
            if not self.rows:
                controls = [('Tab Browse', '\t'), ('Esc Back', '\x1b')]
            elif self.index < 0:
                controls = [('↑↓ Select', curses.KEY_DOWN), ('Esc Back', '\x1b')]
            elif w >= 56:
                controls = [('↑↓ Select', curses.KEY_DOWN), ('Enter Focus', '\n'),
                            ('→ Actions', curses.KEY_RIGHT), ('/ Filter', '/'), ('Esc Back', '\x1b')]
            else:
                controls = [('↑↓', curses.KEY_DOWN), ('↵ Focus', '\n'), ('→ Menu', curses.KEY_RIGHT)]
            if w >= 56:
                desks = [('Tab Browse desks', '\t'), ('s Switch', 's')]
                if self.data['can_create']:
                    desks.append(('n New desk', 'n'))
            else:
                desks = [('Tab Desk', '\t'), ('s Go', 's'), ('Esc', '\x1b')]
            self._controls(put, h-2, w, controls, 'accent')
            if self.note:
                put(h-1, 1, clip(self.note, w-2), 'warning')
            else:
                self._controls(put, h-1, w, desks, 'muted')
        else:
            put(3, 1, self.hidden, 'warning')
            put(4, 1, clip('Retrying automatically', w-2), 'muted')
            self._controls(put, h-2, w, [('Ctrl+R Retry', '\x12'), ('Esc Back', '\x1b')], 'accent')
        put(0, 1, clip(title, w-3), 'title')
        palette.rail(put, 1, w, age)
        palette.rail(put, h-3, w, age)
        view.screen.move(h-2, 0)
        view.screen.refresh()
