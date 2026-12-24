# SPDX-License-Identifier: GPL-2.0-or-later
"""Local command and path pickers. Never open file contents."""
import curses
from itertools import islice
import os
from pathlib import Path
import shlex

from console_art import glow
from console_attachments import dropped_path
from console_cli import candidates
from console_composer import matches
from console_lists import Collection, Item, action_command
from console_quicklook import breadcrumbs, safe_path
from console_rich import clip, resize_split, width, wrap
from console_storage import file_parent

_EXAMPLES = {
    'layout': '/layout', 'tabs': '/tabs save Studio', 'split': '/split status', 'bg': '/bg doctor storage',
    'find': '/find Editor', 'transcript': '/transcript storage',
    'health': '/health save Morning', 'home': '/home customize',
    'diagnose': '/diagnose Why is my laptop running hot?',
    'board': '/board Trails', 'project': '/project ~/Studio',
    'git': '/git branches', 'test': '/test kit-test', 'remote': '/remote doctor studio storage',
    'team': '/team What should we pack for a morning hike?',
    'schedule': '/schedule daily 09:00 Focus', 'plan': '/plan Switch to dark mode',
    'quiet': '/quiet 30m', 'edit': '/edit Focus', 'recipe': '/recipe list',
}
_BACK = ('\x1b', '\x03', '\x04')


class Picker:
    next_tick = None

    def __init__(self, view, files=False):
        self.files = files
        self.attachment = bool(view.chat)
        self.can_open = not view.line and not files
        self.folder = None
        self.query = self.note = ''
        self.index = self.adjust = 0
        self.cells = {}
        self.page = 1
        if files:
            self.parents = []
            root = Path(view.project_root or Path.home())
            self.load(root if safe_path(root) else Path.home())
        else:
            self.catalog = candidates([], interactive=True)
            self.filter()

    def close(self):
        pass

    def load(self, folder, select=None, query=''):
        self.folder = folder
        self.catalog = {}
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
        self.items = matches(self.catalog, self.query if self.files else self.query.lstrip('/'))
        self.index = 0

    def paste(self, text):
        self.query = (self.query + text)[:128]
        self.filter()

    def choose(self, here=False, draft=False):
        if not self.files:
            if self.can_open and not draft and (command := action_command('/' + self.items[self.index][0])):
                return 'run', command
            return 'draft', '/' + self.items[self.index][0] + ' '
        path = self.folder if here else self.folder / self.items[self.index][0]
        if not here and self.items[self.index][1] == 'Folder':
            self.parents.append(self.query)
            self.load(path)
            return
        if self.attachment:
            return 'draft', str(path)
        project = here and ((path/'.git').exists() or (path/'lumen').is_file())
        return 'draft', ('/project ' if project else '/files ') + shlex.quote(str(path))

    def example(self):
        return _EXAMPLES[self.items[self.index][0]]

    def collection(self):
        if not self.items:
            return
        rows = [Item(word, word, desc) for word, desc in self.items]

        def actions(i):
            word, kind = self.items[i]
            if self.files:
                if kind == 'Folder':
                    return [('Open folder', '\n')]
                return [('Fill path', '\n'), ('Quick Look', ' ')]
            options = [('Open', '\n')] if self.can_open and action_command('/' + word) else []
            options.append(('Fill prompt', '\t'))
            if word in _EXAMPLES:
                options.append(('Use example', 'example'))
            return options

        return Collection('Files' if self.files else 'Commands', rows, self.index, actions)

    def key(self, view, key):
        if key in _BACK:
            return 'back'
        if key == curses.KEY_MOUSE:
            _, x, y, _, button = curses.getmouse()
            if button & (curses.BUTTON1_CLICKED | curses.BUTTON1_DOUBLE_CLICKED):
                if x < self.edge and y in self.cells:
                    self.index = self.cells[y]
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
        elif not self.files and key == curses.KEY_LEFT:
            return 'back'
        elif self.files and key == curses.KEY_LEFT:
            self.load(self.folder.parent, self.folder.name, self.parents.pop() if self.parents else '')
        elif self.files and key == ' ' and self.items and self.items[self.index][1] == 'File':
            return 'quicklook', str(self.folder / self.items[self.index][0])
        elif self.files and not self.attachment and key == '\x0f':
            return self.choose(here=True)
        elif self.items and key in ('\r', '\n', '\t', curses.KEY_ENTER, curses.KEY_RIGHT):
            return self.choose(draft=key == '\t')
        elif (adjust := resize_split(self.adjust, key)) is not None:
            self.adjust = adjust
        elif key in ('\x15', '\b', '\x7f', curses.KEY_BACKSPACE):
            self.query = '' if key == '\x15' else self.query[:-1]
            self.filter()
        elif isinstance(key, str) and key.isprintable():
            self.paste(key)

    def draw(self, view, put, h, w, age=None):
        palette = view.palette
        put(0, 2, 'lumen   /   ' + ('Choose a file' if self.files else 'Command palette'), 'title')
        if w >= 45:
            put(0, w-13, f'{self.index+1 if self.items else 0:4} / {len(self.items)}', 'muted')
        palette.rail(put, 1, w, age)
        prompt = self.query
        while width(prompt) > w-7:
            prompt = prompt[1:]
        put(2, 2, '❯', 'accent')
        put(2, 4, prompt or ('Filter names' if self.files else 'Search commands and descriptions'),
            'text' if prompt else 'muted')
        start = 4
        if self.files:
            put(3, 2, breadcrumbs(self.folder, w-4), 'muted')
            start += 1
        split = w >= 72 and h >= 14
        self.edge = max(24, min(w-32, w//2 + self.adjust)) if split else w-1
        self.page = h-start-3
        first = max(0, min(len(self.items)-self.page, self.index-self.page//2))
        self.cells.clear()
        for i, (word, desc) in enumerate(self.items[first:first+self.page], first):
            y = start+i-first
            self.cells[y] = i
            active = i == self.index
            name = word + ('/' if desc == 'Folder' else '') if self.files else '/' + word
            row = clip(('› ' if active else '  ') + name, self.edge-4)
            if active:
                put(y, 1, '▌', palette.ink(.3, glow(age, .2)))
                row += ' ' * (self.edge-4-width(row))
            put(y, 2, row, palette.selection(glow(age, .35)) if active else 'text')
        if not self.items:
            put(start, 2, 'No matches' if self.query else 'Empty folder', 'muted')
        elif split:
            for y in range(start, h-3):
                put(y, self.edge, '│', 'rule')
            word, desc = self.items[self.index]
            if self.files:
                hint = ('Return opens this folder.' if desc == 'Folder' else
                        'Space opens Quick Look. Return fills the path.')
                lines = [(desc, 'accent'), (word, 'title'), ('', 'text'), (hint, 'muted')]
            else:
                lines = [('/' + word + ' ' + self.catalog[word][0], 'accent'), ('', 'text'),
                         (desc, 'text'), ('', 'text')]
                if word in _EXAMPLES:
                    lines += [('Example', 'muted'), (_EXAMPLES[word], 'title'), ('', 'text')]
                hint = 'Enter opens this view. Tab fills the prompt.' if self.can_open and action_command('/' + word) else 'Enter fills the prompt.'
                lines += [(hint, 'muted')]
            y = start
            for text, style in lines:
                for line in wrap(text, w-self.edge-6):
                    if y < h-3:
                        put(y, self.edge+3, line, style)
                        y += 1
        elif not self.files:
            put(h-3, 2, self.items[self.index][1], 'muted')
        detail = 'Ctrl+B/F Resize' if split else ''
        if self.files:
            preview = 'Space Quick Look   ' if self.items and self.items[self.index][1] == 'File' else ''
            detail = preview + '← Up   ' + ('' if self.attachment else 'Ctrl+O Use folder   ') + detail
        put(h-2, 2, self.note or detail, 'warning' if self.note else 'muted')
        put(h-1, 2, '↑↓  Enter  Esc' if w < 40 else '↑↓ Move   Enter Choose   → Actions   Esc Back', 'accent')
        view.screen.move(2, 4+width(prompt))
        view.screen.refresh()
