# SPDX-License-Identifier: GPL-2.0-or-later
"""Keyboard and pointer file explorer with local, single-use reviews."""
import curses
from datetime import datetime
import os
from pathlib import Path
import stat
import time

import console_activity
import console_cli
import console_explorer_ops as ops
from console_explorer_ops import open_document
import console_lists as lists
from console_art import glow
from console_attachments import previewable
from console_monitor import size
from console_quicklook import breadcrumbs
from console_rich import clip, width, wrap
from console_storage import file_parent

_BACK = ('\x1b', '\x03', '\x04')
_CHANGES = {'c': 'Copy', 'm': 'Move', 'n': 'Rename', 't': 'Trash'}
_FIELDS = {'Go': 'Go to folder', 'Copy': 'Copy to folder', 'Move': 'Move to folder',
           'Rename': 'New filename', 'Filter': 'Filter names'}


def _date(item):
    try:
        return datetime.fromtimestamp(item.modified_ns // 1_000_000_000).strftime('%Y-%m-%d %H:%M')
    except (OSError, OverflowError, ValueError):
        return 'Unknown date'


class Explorer:
    def __init__(self, view, args):
        args = list(args)
        if args[:1] == ['browse']:
            args = args[1:]
        if len(args) > 1:
            raise ValueError('Use /files browse [PATH].')
        self.private = view.private_desktop
        self.folder = (ops.location(args[0], Path.cwd()) if args else
                       Path(view.project_root or Path.home()))
        if not args and not ops.visible(self.folder):
            self.folder = Path.home()
        self.page = 1
        self.close()
        self.refresh()

    def collection(self):
        # Own the menu so privacy changes revoke it along with any review.
        return None

    def close(self):
        self.next_tick = None
        self.hidden = True
        self.rows, self.cells, self.buttons = [], {}, {}
        self.expanded, self.selected = set(), set()
        self.measurements = {}
        self.index = self.anchor = self.first = 0
        self.limited = False
        self.query = self.note = ''
        self._cancel()

    def _cancel(self):
        self.review = self.menu = None
        self.field = self.text = ''
        self.targets = ()
        self.confirm = False
        self.scroll = self.end = self.pos = 0
        self.buttons.clear()

    def _allowed(self):
        if not os.getenv('LUMEN_MCP_SESSION_TOKEN') and self.private() is True:
            return True
        self.close()
        self.next_tick = time.monotonic() + 1
        return False

    def refresh(self):
        if not self._allowed():
            return
        self.next_tick = time.monotonic() + 1
        if self.hidden:
            self.hidden = False
            try:
                self._load(self.folder)
            except ValueError as exc:
                self.note = str(exc)

    def _load(self, folder, select=None):
        rows, limited = ops.listing(folder)
        self.folder, self.rows, self.limited = folder, rows, limited
        self.expanded.clear()
        self.selected.clear()
        self.measurements.clear()
        self.cells.clear()
        self.first = 0
        self.query = ''
        self.index = self.anchor = next((i for i, row in enumerate(rows) if row.path == select), 0)

    @property
    def current(self):
        return self.rows[self.index] if self.rows else None

    @property
    def identities(self):
        item = self.current
        return {('files', str(item.path)): item.identity} if item else {}

    def _select(self, index, *, toggle=False, extend=False):
        self.index = index
        if extend:
            first, last = sorted((self.anchor, index))
            self.selected = {row for row in self.rows[first:last+1] if not row.folder}
        else:
            self.anchor = index
            if toggle:
                if not self.current.folder:
                    self.selected.symmetric_difference_update([self.current])
            else:
                self.selected.clear()

    def _items(self):
        if self.selected:
            return tuple(row for row in self.rows if row in self.selected)
        return (self.current,) if self.current else ()

    def _branch(self, expand):
        item = self.current
        if expand and item and item.folder:
            if item in self.expanded:
                if self.index+1 < len(self.rows) and self.rows[self.index+1].path.parent == item.path:
                    self._select(self.index+1)
                return
            rows, limited = ops.listing(item.path)
            if not rows:
                self.note = 'No visible items'
                return
            if len(self.rows) + len(rows) > ops.LIST_LIMIT:
                raise ValueError('Enter this folder to see its items.')
            self.limited |= limited
            self.expanded.add(item)
            self.rows[self.index+1:self.index+1] = rows
        elif item in self.expanded:
            self.rows = [row for row in self.rows if item.path not in row.path.parents]
            self.expanded.discard(item)
            self.expanded.intersection_update(self.rows)
        elif item and item.path.parent != self.folder:
            self._select(next(i for i, row in enumerate(self.rows) if row.path == item.path.parent))
        elif not expand:
            self._load(self.folder.parent, self.folder)
        self.selected.clear()
        self.anchor = self.index
        self.cells.clear()

    def _menu(self):
        item = self.current
        actions = []
        if item:
            actions = [('Open', 'o'), ('Reveal in Files', 'r'), ('Info', 'i')]
            if item.folder:
                actions.append(('Collapse', curses.KEY_LEFT) if item in self.expanded else ('Expand', curses.KEY_RIGHT))
            else:
                if previewable(item.path):
                    actions.append(('Quick Look', ' '))
                actions.append(('Toggle selection', 'x'))
            if not any(row.folder for row in self._items()):
                actions += [('Copy…', 'c'), ('Move…', 'm')]
                if len(self.selected) <= 1:
                    actions.append(('Rename…', 'n'))
                actions.append(('Move to Trash…', 't'))
        actions += [('Go to folder…', 'g'), ('Up one folder', 'u'), ('Filter…', '/'), ('Refresh', 'f')]
        label = f'{len(self.selected)} selected' if self.selected else (item.path.name if item else self.folder.name)
        spec = lists.Collection('Files', [lists.Item(0, label)], 0, lambda i: actions)
        self.menu = lists.Browser(spec)
        self.menu.key(curses.KEY_RIGHT)

    def _start(self, action):
        self.targets = self._items()
        if action in _CHANGES.values():
            if not self.targets or any(item.folder for item in self.targets):
                raise ValueError('Select files. Manage folders in Files.')
            if action == 'Rename' and len(self.targets) != 1:
                raise ValueError('Select one file to rename.')
            if action == 'Trash':
                self.review = ops.prepare(action, self.targets)
                self.buttons.clear()
                return
        self.field = action
        self.text = self.targets[0].path.name if action == 'Rename' else ''
        self.pos = len(self.text)
        self.buttons.clear()

    def paste(self, text):
        if self.field and not self.review and text.isprintable() and len(self.text)+len(text) <= 1024:
            self.text = self.text[:self.pos] + text + self.text[self.pos:]
            self.pos += len(text)

    def _edit(self, key):
        if key in _BACK:
            self._cancel()
        elif key in lists.ENTER:
            if not self._allowed():
                return
            if self.field == 'Go':
                self._load(ops.location(self.text, self.folder))
                self._cancel()
            elif self.field == 'Filter':
                self._load(self.folder)
                self.query = self.text
                self.rows = [row for row in self.rows if self.query.casefold() in row.path.name.casefold()]
                self._cancel()
            else:
                self.review = ops.prepare(self.field, self.targets, self.text)
                self.buttons.clear()
        elif key == '\x15':
            self.text, self.pos = '', 0
        elif key in (curses.KEY_BACKSPACE, '\b', '\x7f') and self.pos:
            self.pos -= 1
            self.text = self.text[:self.pos] + self.text[self.pos+1:]
        elif key == curses.KEY_DC:
            self.text = self.text[:self.pos] + self.text[self.pos+1:]
        elif key in (curses.KEY_HOME, curses.KEY_END, curses.KEY_LEFT, curses.KEY_RIGHT):
            self.pos = {curses.KEY_HOME: 0, curses.KEY_END: len(self.text),
                        curses.KEY_LEFT: max(0, self.pos-1), curses.KEY_RIGHT: min(len(self.text), self.pos+1)}[key]
        elif isinstance(key, str):
            self.paste(key)

    def _review_key(self, view, key):
        if key in (*_BACK, *lists.ENTER) or (key == ' ' and not self.confirm):
            self._cancel()
        elif key in ('\t', curses.KEY_BTAB):
            self.confirm = not self.confirm
        elif key == ' ' or key == 'apply':
            if not self._allowed():
                return
            review = self.review
            self._cancel()
            focus = review.destination/review.names[0] if review.action == 'Rename' else self.current.path
            try:
                done = ops.apply(review)
                console_activity.record(view, ['_files', review.action], {})
                result = f'{review.action} complete · {done} ' + ('file' if done == 1 else 'files')
            except ValueError as exc:
                result = str(exc)
            try:
                self._load(self.folder, focus)
            except ValueError:
                self.rows.clear()
                self.selected.clear()
                result += ' · Folder unavailable'
            self.note = result
        else:
            moves = {curses.KEY_UP: -1, curses.KEY_DOWN: 1, curses.KEY_NPAGE: self.page,
                     curses.KEY_PPAGE: -self.page, curses.KEY_HOME: -self.end, curses.KEY_END: self.end}
            self.scroll = min(self.end, max(0, self.scroll + moves.get(key, 0)))

    def _mouse(self):
        _, x, y, _, event = curses.getmouse()
        if event & (curses.BUTTON4_PRESSED | curses.BUTTON5_PRESSED):
            return curses.KEY_UP if event & curses.BUTTON4_PRESSED else curses.KEY_DOWN
        if event & curses.BUTTON1_CLICKED and (x, y) in self.buttons:
            return self.buttons[x, y]
        if self.review or y not in self.cells or x >= self.edge:
            return
        if not event & (curses.BUTTON1_CLICKED | curses.BUTTON1_DOUBLE_CLICKED | curses.BUTTON3_CLICKED):
            return
        index = self.cells[y]
        if self.field:
            row = self.rows[index]
            if self.field in ('Go', 'Copy', 'Move') and row.folder and event & curses.BUTTON1_CLICKED:
                self.text = str(row.path)
                self.pos = len(self.text)
            return
        if event & curses.BUTTON3_CLICKED:
            if self.rows[index] in self.selected:
                self.index = index
            else:
                self._select(index)
            return '\t'
        toggle = bool(event & curses.BUTTON_CTRL) or 2 <= x <= 4
        self._select(index, toggle=toggle, extend=bool(event & curses.BUTTON_SHIFT))
        if not toggle and event & curses.BUTTON1_DOUBLE_CLICKED:
            return 'o'
        if not toggle and self.current.folder and x == self._indent(self.current):
            return curses.KEY_LEFT if self.current in self.expanded else curses.KEY_RIGHT

    def key(self, view, key):
        try:
            if self.hidden:
                return 'back' if key in _BACK else None
            if self.menu:
                key = self.menu.key(key)
                if key is None:
                    return
                self.menu = None
                if key == 'back':
                    return
            elif key == curses.KEY_MOUSE:
                key = self._mouse()
                if key is None:
                    return
            self.note = ''
            if self.review:
                return self._review_key(view, key)
            if self.field:
                return self._edit(key)
            if key in _BACK:
                if self.selected:
                    self.selected.clear()
                elif self.query:
                    if self._allowed():
                        self._load(self.folder)
                else:
                    return 'back'
                return
            moves = {curses.KEY_UP: -1, curses.KEY_DOWN: 1, curses.KEY_SR: -1, curses.KEY_SF: 1,
                     'j': 1, 'k': -1,
                     curses.KEY_PPAGE: -self.page, curses.KEY_NPAGE: self.page,
                     curses.KEY_HOME: -len(self.rows), curses.KEY_END: len(self.rows)}
            if key in moves and self.rows:
                index = min(len(self.rows)-1, max(0, self.index + moves[key]))
                if key in ('j', 'k'):
                    self.index = index
                else:
                    self._select(index, extend=key in (curses.KEY_SR, curses.KEY_SF))
                return
            if not self._allowed():
                return
            item = self.current
            if key in ('\t', curses.KEY_F10):
                self._menu()
            elif key in ('g', '\x0c', '/'):
                self._start('Filter' if key == '/' else 'Go')
            elif key in ('f', curses.KEY_F5):
                self._load(self.folder, item.path if item else None)
            elif key in ('u', curses.KEY_BACKSPACE, '\x7f'):
                self._load(self.folder.parent, self.folder)
            elif key == curses.KEY_LEFT:
                self._branch(False)
            elif item:
                if key in ('x', '\x00'):
                    self._select(self.index, toggle=True)
                    if key == 'x':
                        self.index = min(len(self.rows)-1, self.index+1)
                elif key == '\x01':
                    self.selected = {row for row in self.rows if not row.folder}
                elif key in (*_CHANGES, curses.KEY_F2, curses.KEY_DC):
                    self._start({curses.KEY_F2: 'Rename', curses.KEY_DC: 'Trash'}.get(key, _CHANGES.get(key)))
                elif key in (*lists.ENTER, 'o', ' ', 'r', 'i', curses.KEY_RIGHT):
                    with file_parent(item.path) as (fd, _):
                        item.check(fd)
                    if key == 'r':
                        console_cli.rpc(['files', str(item.path)])
                        self.note = 'Opening Files'
                    elif key == 'i' or (key == ' ' and item.folder):
                        if item.folder:
                            self.measurements[item] = ops.measure(item)
                        self.note = self._summary(item) + ' · ' + _date(item) + ' · ' + stat.filemode(item.mode)
                    elif key == curses.KEY_RIGHT:
                        if item.folder:
                            self._branch(True)
                        else:
                            self._menu()
                    elif item.folder:
                        self._load(item.path)
                    elif key == ' ':
                        if not previewable(item.path):
                            raise ValueError('No preview for this file. Press r to reveal it in Files.')
                        return 'preview', str(item.path)
                    else:
                        open_document(item.path, item.identity)
                        self.note = 'Opening document'
        except (OSError, RuntimeError, ValueError) as exc:
            self.note = str(exc)

    def _summary(self, item):
        if not item.folder:
            return size(item.size)
        if item not in self.measurements:
            return 'i  Calculate size'
        total, count, partial = self.measurements[item]
        return f'{size(total)} · {count} ' + ('file' if count == 1 else 'files') + (' · partial' if partial else '')

    def _indent(self, item):
        return 6 + min(4, len(item.path.parts) - len(self.folder.parts) - 1) * 2

    def _buttons(self, put, y, w, entries, x=2):
        for text, key in entries:
            if x + width(text) > w-2:
                break
            put(y, x, text, 'accent')
            for column in range(x, x+width(text)):
                self.buttons[column, y] = key
            x += width(text) + 3

    def draw(self, view, put, h, w, age=None):
        self.buttons.clear()
        self.cells.clear()
        if self.menu:
            return self.menu.draw(view, put, h, w, age)
        if self.hidden:
            put(1, 2, clip('Files hidden · Check desktop access and sharing', w-4), 'warning')
            put(h-1, 2, 'Esc Back', 'accent')
            view.screen.refresh()
            return
        palette = view.palette
        title = 'lumen  /  Files' if w >= 44 else 'Files'
        count = (f'{len(self.selected)} selected' if self.selected else
                 f'{self.index+1 if self.rows else 0} / {len(self.rows)}' + ('+' if self.limited else ''))
        put(0, 2, title, 'title')
        put(0, w-2-len(count), count, 'muted')
        palette.rail(put, 1, w, age)
        if self.review:
            self._draw_review(put, h, w, palette)
        else:
            put(2, 2, breadcrumbs(self.folder, w-4), 'accent')
            self._draw_rows(put, h, w, palette, age)
            if self.field:
                self._draw_field(view, put, h, w)
            else:
                item = self.current
                buttons = [('Tab Actions', '\t'), ('← Back', curses.KEY_LEFT)]
                if item and item.folder:
                    buttons.append(('Space Size', ' '))
                elif item:
                    if previewable(item.path):
                        buttons.append(('Space Preview', ' '))
                    buttons.append(('x Select', 'x'))
                buttons += [('/ Filter', '/'), ('g Go', 'g'), ('Esc Back', '\x1b')]
                self._buttons(put, h-1, w, buttons)
                hint = 'Enter Open   i Info   f Refresh   Ctrl+A Select files'
                if item and item.folder:
                    right = 'First child' if item in self.expanded else 'Expand'
                    hint = f'Enter Open   → {right}   f Refresh   Ctrl+A Select files'
                if self.selected:
                    hint = 'c Copy   m Move   n Rename   t Trash   j/k Focus   Esc Clear'
                put(h-2, 2, clip(self.note or hint, w-4), 'warning' if self.note else 'muted')
                view.screen.move(4+self.index-self.first if self.rows else 4, 1)
        view.screen.refresh()

    def _draw_rows(self, put, h, w, palette, age):
        self.edge = w - min(38, w//3) if w >= 80 and h >= 15 else w-1
        self.page = h - (9 if self.field else 7)
        self.first = min(max(self.first, self.index-self.page+1), self.index, max(0, len(self.rows)-self.page))
        header = 'Name' if not self.query else 'Filter · ' + self.query
        put(3, 6, clip(header, self.edge-18), 'muted')
        if self.edge >= 44:
            put(3, self.edge-12, '      Size', 'muted')
        if not self.rows:
            put(4, 2, 'No matches' if self.query else 'No visible items', 'muted')
            return
        for y, item in enumerate(self.rows[self.first:self.first+self.page], 4):
            index = self.first + y-4
            self.cells[y] = index
            active = index == self.index
            style = palette.selection(glow(age, .35)) if active else ('accent' if item.folder else 'text')
            if active:
                put(y, 1, '▌', palette.ink(.3, glow(age, .2)))
                put(y, 2, ' '*(self.edge-3), style)
            if not item.folder:
                put(y, 2, '[✓]' if item in self.selected else '[ ]', style)
            x = self._indent(item)
            if x > 6:
                following = self.rows[index+1] if index+1 < len(self.rows) else None
                branch = '├─' if following and item.path.parent in following.path.parents else '└─'
                put(y, x-2, branch, style if active else 'rule')
            marker = ('▾ ' if item in self.expanded else '▸ ') if item.folder else '  '
            label = marker + item.path.name + ('/' if item.folder else '')
            put(y, x, clip(label, self.edge-x-(13 if self.edge >= 44 else 2)), style)
            if self.edge >= 44 and (not item.folder or item in self.measurements):
                value = self._summary(item).split(' · ')[0]
                if item.folder and self.measurements[item][2]:
                    value = '≥' + value
                put(y, self.edge-2-width(value), value, style if active else 'muted')
        if self.edge < w-1:
            item = self.current
            for y in range(3, self.page+4):
                put(y, self.edge, '│', 'rule')
            x = self.edge+3
            lines = [('Folder' if item.folder else 'File', 'accent'), (item.path.name, 'title'),
                     ('', 'text'), (self._summary(item), 'text'), (_date(item), 'muted'),
                     (stat.filemode(item.mode), 'muted')]
            for y, (text, style) in enumerate(lines, 3):
                put(y, x, clip(text, w-x-2), style)
            if self.page >= 9 and not self.field:
                actions = [('Open', 'o'), ('Reveal in Files', 'r')]
                if item.folder:
                    actions.append(('Calculate size', 'i'))
                elif previewable(item.path):
                    actions.append(('Quick Look', ' '))
                for y, (label, key) in enumerate(actions, 10):
                    self._buttons(put, y, w, [(label, key)], x)

    def _draw_field(self, view, put, h, w):
        put(h-5, 2, clip(self.note or _FIELDS[self.field], w-4), 'warning' if self.note else 'title')
        left = self.text[:self.pos]
        while width(left) > w-7:
            left = left[1:]
        put(h-4, 2, '❯', 'accent')
        put(h-4, 4, clip(left+self.text[self.pos:], w-6), 'text')
        self._buttons(put, h-2, w, [('Cancel', '\x1b'), ('Review' if self.field in _CHANGES.values() else 'Go', '\n')])
        put(h-1, 2, clip('Ctrl+U Clear   Enter Continue   Esc Cancel', w-4), 'muted')
        view.screen.move(h-4, 4+width(left))

    def _draw_review(self, put, h, w, palette):
        review = self.review
        label = 'Move to Trash' if review.action == 'Trash' else review.action
        count = len(review.items)
        put(2, 2, clip(f'{label} · {count} ' + ('file' if count == 1 else 'files'), w-4), 'title')
        lines = [f'From  {review.items[0].path.parent}', f'To    {review.destination}', '']
        for item, name in zip(review.items, review.names):
            label = item.path.name
            if review.action == 'Rename':
                label += '  →  ' + name
            lines.append(label + '  ·  ' + size(item.size))
        lines.append('Restore in Files → Trash.' if review.action == 'Trash' else 'No destination file will be replaced.')
        rows = [part for line in lines for part in wrap(line, w-4, preserve=True)]
        self.page = h-7
        self.end = max(0, len(rows)-self.page)
        self.scroll = min(self.scroll, self.end)
        for y, row in enumerate(rows[self.scroll:self.scroll+self.page], 3):
            put(y, 2, row, 'text')
        hint = 'Tab + Space to apply' if w < 52 else 'Tab then Space to apply · Enter cancels'
        if self.end:
            hint = '↑↓ Scroll   ' + hint if w >= 56 else '↑↓   Tab + Space'
        put(h-3, 2, clip(hint, w-4), 'muted')
        for x, label, key, active in [(2, 'Cancel', '\x1b', not self.confirm),
                                      (w-2-len(review.action), review.action, 'apply', self.confirm)]:
            put(h-1, x, label, palette.selection(0) if active else 'accent')
            for column in range(x, x+len(label)):
                self.buttons[column, h-1] = key
