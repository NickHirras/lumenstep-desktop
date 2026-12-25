# SPDX-License-Identifier: GPL-2.0-or-later
"""Read-only archive navigation and single-use file reviews."""
import curses
import os
from pathlib import Path
import time

import console_activity
import console_archives_ops as archives
import console_lists as lists
from console_monitor import size
from console_rich import clip, width, wrap

_EXPIRED = 'Review expired. Choose the files again.'


def check_private(view):
    if os.getenv('LUMEN_MCP_SESSION_TOKEN') or view.private_desktop() is not True:
        raise ValueError('Check desktop access and screen sharing.')


def open_panel(view, explorer, action):
    check_private(view)
    panel = Archives(view, explorer)
    if action == 'browse':
        panel.archive = archives.browse(explorer.current)
        panel._folder(Path())
    elif action == 'compress':
        panel.review = archives.compress(explorer._items())
    else:
        raise ValueError('Choose Browse or Compress.')
    panel._check()
    view.panel = panel


class Archives:
    tab_title = 'Files'

    def __init__(self, view, explorer=None):
        self.view = view
        self.explorer = explorer
        self.archive = self.review = self.browser = None
        self.stack = []
        self.buttons = {}
        self.scroll = self.end = 0
        self.page = 1
        self.confirm = False
        self.note = ''
        self.expires = time.monotonic() + 300
        self.next_tick = time.monotonic() + 1

    def collection(self):
        return None

    def close(self):
        self.next_tick = None
        self.review = self.archive = self.browser = None
        self.stack.clear()
        self.buttons.clear()
        if self.explorer:
            self.explorer.close()
            self.explorer = None

    def _check(self):
        check_private(self.view)
        if self.next_tick is None or time.monotonic() >= self.expires:
            raise ValueError(_EXPIRED)

    def refresh(self):
        if self.next_tick is None:
            return
        try:
            self._check()
            self.next_tick = time.monotonic() + 1
        except ValueError as exc:
            self.view.file_context = None
            self.close()
            self.note = str(exc)

    def _leave(self, note='', focus=None):
        explorer, self.explorer = self.explorer, None
        self.close()
        if not explorer:
            if note:
                self.view.append([note], 'muted')
            return 'back'
        self.view.panel = explorer
        if explorer._allowed():
            try:
                explorer._load(explorer.folder, focus or (explorer.current and explorer.current.path))
                explorer.note = note
            except (OSError, ValueError):
                explorer.close()
                explorer.refresh()
                explorer.note = (note + ' · ' if note else '') + 'Folder unavailable'

    def _folder(self, folder):
        rows = [lists.Item(m.path, m.path.name + ('/' if m.folder else ''),
                           'Folder' if m.folder else size(m.size))
                for m in self.archive.members if m.path.parent == folder]
        rows.sort(key=lambda row: (row.detail != 'Folder', row.label.casefold()))
        if self.browser:
            self.browser.stack.clear()
            self.stack.append(self.browser)

        def actions(index):
            row = rows[index]
            choices = [('Extract…', 'extract'), ('Extract All…', 'all')]
            if row.detail == 'Folder':
                choices.insert(0, ('Open', 'open'))
            return choices

        name = folder.name or self.archive.source.path.name
        self.browser = lists.Browser(lists.Collection('Archive  /  ' + name, rows, 0, actions), root=True)

    def _browse_key(self, key):
        result = 'all' if key == '\x05' else self.browser.key(key)
        if result == 'back':
            if not self.stack:
                return self._leave()
            self.browser = self.stack.pop()
        elif result == 'open':
            self._folder(self.browser.selected)
        elif result in ('extract', 'all'):
            self._check()
            self.review = archives.extract(self.archive, self.browser.selected if result == 'extract' else None)
            self.browser.stack.clear()
            self.scroll = self.end = 0
            self.buttons.clear()

    def _apply(self, review):
        archives.apply(review, self._check)
        return f'{review.action} complete'

    def _review_key(self, key):
        if key == curses.KEY_MOUSE:
            _, x, y, _, event = curses.getmouse()
            if event & curses.BUTTON1_CLICKED:
                key = self.buttons.get((x, y))
            elif event & (curses.BUTTON4_PRESSED | curses.BUTTON5_PRESSED):
                key = curses.KEY_UP if event & curses.BUTTON4_PRESSED else curses.KEY_DOWN
        if key in (*lists.BACK, *lists.ENTER) or (key == ' ' and not self.confirm):
            if not self.browser:
                return self._leave()
            self.review = None
            self.confirm = False
            self.buttons.clear()
        elif key in ('\t', curses.KEY_BTAB):
            self.confirm = not self.confirm
        elif key == 'f' and self.review.action == 'Compress':
            self._check()
            formats = archives.FORMATS
            ext = formats[(formats.index(self.review.extension)+1) % len(formats)]
            roots = tuple(i for i in self.review.items if i.path.parent == self.review.destination.parent)
            updated = archives.compress(roots, ext)
            if updated.items != self.review.items or updated.folder_id != self.review.folder_id:
                raise ValueError('Selection changed. Choose the files again.')
            self.review = updated
            self.scroll = 0
            self.confirm = False
            self.buttons.clear()
        elif key in (' ', 'apply'):
            self._check()
            review, self.review = self.review, None
            self.buttons.clear()
            note = self._apply(review)
            console_activity.record(self.view, ['_files', review.action], {})
            return self._leave(note, review.destination)
        else:
            moves = {curses.KEY_UP: -1, curses.KEY_DOWN: 1, curses.KEY_NPAGE: self.page,
                     curses.KEY_PPAGE: -self.page, curses.KEY_HOME: -self.end, curses.KEY_END: self.end}
            self.scroll = min(self.end, max(0, self.scroll + moves.get(key, 0)))

    def key(self, view, key):
        if self.next_tick is None:
            return 'back' if key in lists.BACK else None
        try:
            if self.review:
                return self._review_key(key)
            return self._browse_key(key)
        except (OSError, RuntimeError, ValueError) as exc:
            view.file_context = None
            message = str(exc) if isinstance(exc, ValueError) else 'Check the files and destination permissions.'
            return self._leave(message)

    def _lines(self):
        review = self.review
        yield 'From  ' + str(review.archive.source.path if review.archive else review.items[0].path.parent)
        yield 'To    ' + str(review.destination)
        yield 'Keep originals · No replacement · No undo'
        yield ''
        for member in review.members:
            yield str(member.path) + ('/' if member.folder else '  ·  ' + size(member.size))

    def _hint(self, w):
        return 'Read-only · Ctrl+E Extract All' if w >= 34 else '^E Extract All'

    def draw(self, view, put, h, w, age=None):
        self.buttons.clear()
        if self.browser and not self.review:
            if not self.browser.stack:
                put(3, 2, clip(self._hint(w), w-4), 'accent')
            return self.browser.draw(view, put, h, w, age)
        if not self.review:
            put(1, 2, clip(self.note, w-4), 'warning')
            put(h-1, 2, 'Esc Back', 'accent')
            view.screen.refresh()
            return
        review = self.review
        action = review.action
        palette = view.palette
        put(0, 2, clip('lumen  /  Files  /  Review' if w >= 32 else 'Review files', w-4), 'title')
        palette.rail(put, 1, w, age)
        count = len(review.items) if action == 'Move' else len(review.members)
        caption = action + (' ' + review.extension[1:].upper() if action == 'Compress' else '')
        put(2, 2, clip(f'{caption} · {count} ' + ('item' if count == 1 else 'items'), w-4), 'accent')
        rows = [part for line in self._lines() for part in wrap(line, w-4, preserve=True)]
        self.page = h-7
        self.end = max(0, len(rows)-self.page)
        self.scroll = min(self.scroll, self.end)
        for y, row in enumerate(rows[self.scroll:self.scroll+self.page], 3):
            put(y, 2, row, 'text')
        hint = 'Tab then Space to apply · Enter cancels' if w >= 45 else 'Tab + Space to apply'
        if self.end and w >= 55:
            hint = '↑↓ Scroll   ' + hint
        put(h-3, 2, clip(hint, w-4), 'muted')
        buttons = [(2, h-1, 'Cancel', '\x1b', not self.confirm),
                   (w-2-width(action), h-1, action, 'apply', self.confirm)]
        if action == 'Compress':
            buttons.append((2, h-2, 'f Change format', 'f', False))
        for x, y, label, key, active in buttons:
            put(y, x, label, palette.selection(0) if active else 'accent')
            for col in range(x, x+width(label)):
                self.buttons[col, y] = key
            if active:
                view.screen.move(y, x-1)
        view.screen.refresh()
