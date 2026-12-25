# SPDX-License-Identifier: GPL-2.0-or-later
"""Local command and path pickers. Never open file contents."""
import curses
from itertools import islice
import os
from pathlib import Path
import shlex
import stat

from console_art import glow
from console_attachments import check_identity, dropped_path, file_identity, previewable
from console_composer import matches
from console_lists import Collection, Item
from console_quicklook import breadcrumbs, safe_path
from console_rich import clip, resize_split, width, wrap
from console_storage import file_parent

_BACK = ('\x1b', '\x03', '\x04')


def Picker(view, files=False):
    if files:
        return FilePicker(view)
    from console_palette import CommandPalette
    return CommandPalette(view)


class FilePicker:
    next_tick = None

    def __init__(self, view):
        self.attachment = bool(view.chat)
        self.index = self.adjust = 0
        self.cells = {}
        self.page = 1
        self.parents = []
        root = Path(view.project_root or Path.home())
        self.load(root if safe_path(root) else Path.home())

    def close(self):
        pass

    def load(self, folder, select=None, query=''):
        self.folder = folder
        self.catalog = {}
        self.identities = {}
        self.note = ''
        self.query = query
        try:
            if not safe_path(folder):
                raise ValueError
            # Pin the directory chain even if a folder became a link since selection.
            with file_parent(folder / 'entry') as (parent, _):
                with os.scandir(f'/proc/self/fd/{parent}') as entries:
                    for entry in islice(entries, 4096):
                        path = folder / entry.name
                        if entry.is_symlink() or not safe_path(path):
                            continue
                        if entry.is_dir(follow_symlinks=False):
                            self.catalog[entry.name] = ('', 'Folder')
                        elif (entry.is_file(follow_symlinks=False)
                              and (not self.attachment or dropped_path(str(path)))):
                            try:
                                info = entry.stat(follow_symlinks=False)
                            except OSError:
                                continue
                            if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1:
                                continue
                            self.identities['files', str(path)] = file_identity(info)
                            self.catalog[entry.name] = ('', 'File')
                    if next(entries, None):
                        self.note = 'Large folder · only the first 4096 entries shown'
        except (OSError, ValueError):
            self.note = 'Cannot read folder · Left to go up'
        self.catalog = dict(sorted(self.catalog.items(), key=lambda pair: (pair[1][1] != 'Folder', pair[0].casefold())))
        self.filter()
        if select:
            self.index = next((i for i, (word, _) in enumerate(self.items) if word == select), 0)

    def filter(self):
        self.items = matches(self.catalog, self.query)
        self.index = 0

    def paste(self, text):
        self.query = (self.query + text)[:128]
        self.filter()

    def current(self, path):
        try:
            check_identity(path, self.identities['files', str(path)])
            return True
        except ValueError:
            self.note = 'File changed or unavailable. Reopen the folder.'
            return False

    def choose(self, here=False):
        path = self.folder if here else self.folder / self.items[self.index][0]
        if not here and self.items[self.index][1] == 'Folder':
            self.parents.append(self.query)
            self.load(path)
            return
        if not here and not self.current(path):
            return
        if self.attachment:
            return 'draft', str(path)
        project = here and ((path/'.git').exists() or (path/'lumen').is_file())
        return 'draft', ('/project ' if project else '/files ') + shlex.quote(str(path))

    def collection(self):
        if not self.items:
            return
        rows = [Item(word, word, desc) for word, desc in self.items]

        def actions(i):
            if self.items[i][1] == 'Folder':
                return [('Open folder', '\n')]
            choices = [('Fill path', '\n')]
            if previewable(self.items[i][0]):
                choices.append(('Quick Look', ' '))
            return choices

        return Collection('Files', rows, self.index, actions)

    def key(self, view, key):
        if key in _BACK:
            return 'back'
        if key == curses.KEY_MOUSE:
            _, x, y, _, button = curses.getmouse()
            if button & (curses.BUTTON1_CLICKED | curses.BUTTON1_DOUBLE_CLICKED | curses.BUTTON3_CLICKED):
                if x < self.edge and y in self.cells:
                    self.index = self.cells[y]
                    if button & curses.BUTTON3_CLICKED:
                        return 'actions'
                    if button & curses.BUTTON1_DOUBLE_CLICKED:
                        return self.choose()
                return
            if not button & (curses.BUTTON4_PRESSED | curses.BUTTON5_PRESSED):
                return
            key = curses.KEY_UP if button & curses.BUTTON4_PRESSED else curses.KEY_DOWN
        if key in (curses.KEY_UP, curses.KEY_DOWN, curses.KEY_NPAGE, curses.KEY_PPAGE):
            step = self.page if key in (curses.KEY_NPAGE, curses.KEY_PPAGE) else 1
            if key in (curses.KEY_UP, curses.KEY_PPAGE):
                step = -step
            self.index = max(0, min(len(self.items)-1, self.index+step))
        elif key in (curses.KEY_HOME, curses.KEY_END):
            self.index = 0 if key == curses.KEY_HOME else max(0, len(self.items)-1)
        elif key == curses.KEY_LEFT:
            self.load(self.folder.parent, self.folder.name, self.parents.pop() if self.parents else '')
        elif key == ' ' and self.items and self.items[self.index][1] == 'File':
            path = self.folder / self.items[self.index][0]
            if previewable(path) and self.current(path):
                return 'quicklook', str(path)
        elif not self.attachment and key == '\x0f':
            return self.choose(here=True)
        elif self.items and key in ('\r', '\n', '\t', curses.KEY_ENTER, curses.KEY_RIGHT):
            return self.choose()
        elif (adjust := resize_split(self.adjust, key)) is not None:
            self.adjust = adjust
        elif key in ('\x15', '\b', '\x7f', curses.KEY_BACKSPACE):
            self.query = '' if key == '\x15' else self.query[:-1]
            self.filter()
        elif isinstance(key, str) and key.isprintable():
            self.paste(key)

    def draw(self, view, put, h, w, age=None):
        palette = view.palette
        put(0, 2, 'lumen   /   Choose a file', 'title')
        if w >= 45:
            put(0, w-13, f'{self.index+1 if self.items else 0:4} / {len(self.items)}', 'muted')
        palette.rail(put, 1, w, age)
        prompt = self.query
        while width(prompt) > w-7:
            prompt = prompt[1:]
        put(2, 2, '❯', 'accent')
        put(2, 4, prompt or 'Filter names',
            'text' if prompt else 'muted')
        put(3, 2, breadcrumbs(self.folder, w-4), 'muted')
        start = 5
        split = w >= 72 and h >= 14
        self.edge = max(24, min(w-32, w//2 + self.adjust)) if split else w-1
        self.page = h-start-3
        first = max(0, min(len(self.items)-self.page, self.index-self.page//2))
        self.cells.clear()
        for i, (word, desc) in enumerate(self.items[first:first+self.page], first):
            y = start+i-first
            self.cells[y] = i
            active = i == self.index
            name = word + ('/' if desc == 'Folder' else '')
            row = clip(('› ' if active else '  ') + name, self.edge-4)
            if active:
                put(y, 1, '▌', palette.ink(.3, glow(age, .2)))
                row += ' ' * (self.edge-4-width(row))
            put(y, 2, row, palette.selection(glow(age, .35)) if active else 'text')
        preview = self.items and self.items[self.index][1] == 'File' and previewable(self.items[self.index][0])
        if not self.items:
            put(start, 2, 'No matches' if self.query else 'Empty folder', 'muted')
        elif split:
            for y in range(start, h-3):
                put(y, self.edge, '│', 'rule')
            word, desc = self.items[self.index]
            hint = ('Return opens this folder.' if desc == 'Folder' else
                    'Space opens Quick Look. Return fills the path.' if preview else 'Return fills the path.')
            if preview and word.lower().endswith('.pdf'):
                hint = 'Space previews this PDF. Use PgUp and PgDn to turn pages.'
            lines = [(desc, 'accent'), (word, 'title'), ('', 'text'), (hint, 'muted')]
            y = start
            for text, style in lines:
                for line in wrap(text, w-self.edge-6):
                    if y < h-3:
                        put(y, self.edge+3, line, style)
                        y += 1
        detail = 'Ctrl+B/F Resize' if split else ''
        detail = '← Up   ' + ('' if self.attachment else 'Ctrl+O Use folder   ') + detail
        if preview:
            detail = 'Space Quick Look   ' + detail
        put(h-2, 2, self.note or detail, 'warning' if self.note else 'muted')
        put(h-1, 2, '↑↓  Enter  Esc' if w < 40 else '↑↓ Move   Enter Choose   → Actions   Esc Back', 'accent')
        view.screen.move(2, 4+width(prompt))
        view.screen.refresh()
