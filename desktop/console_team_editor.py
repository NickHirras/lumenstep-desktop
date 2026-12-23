# SPDX-License-Identifier: GPL-2.0-or-later
"""Local, unsent drafts for a team assignment or another round of questions."""
import curses
from console_lists import Collection, Item

import console_context
from console_rich import clip, width, wrap

ROLE_LIMIT, TASK_LIMIT = 24, 512


def validate(role, task):
    if (not role or not role.isprintable() or role.strip() != role
            or '·' in role or len(role) > ROLE_LIMIT):
        raise ValueError(f'Use 1–{ROLE_LIMIT} characters for the role, without a middle dot.')
    if not task or not task.isprintable() or task.strip() != task or len(task) > TASK_LIMIT:
        raise ValueError(f'Enter a task of 1–{TASK_LIMIT} characters on one line.')


class Draft:
    def __init__(self, destination, assignment=None):
        self.destination = destination
        self.compact_title = 'Ask each separately'
        self.context = None
        self.fields = list(assignment) if assignment else ['']
        self.labels = ('Role', 'Task') if assignment else ('Question',)
        self.limits = (ROLE_LIMIT, TASK_LIMIT) if assignment else (4096,)
        self.field = len(self.fields)-1
        self.pos = len(self.fields[self.field])

    def paste(self, text):
        if self.context is not None:
            return ''
        value = self.fields[self.field]
        text = ' '.join(text.splitlines())
        if not text.isprintable() or len(value)+len(text) > self.limits[self.field]:
            return f'Use up to {self.limits[self.field]} printable characters.'
        self.fields[self.field] = value[:self.pos] + text + value[self.pos:]
        self.pos += len(text)
        return ''

    def collection(self):
        rows = [Item(word, word[9:].capitalize(), desc) for word, (_, desc) in console_context.CHOICES.items()]
        return Collection('Insert summary', rows, self.context, lambda i: [('Insert', '\n')],
                          select=lambda i: setattr(self, 'context', i))

    def context_key(self, key, rpc):
        if key == curses.KEY_MOUSE:
            _, _, y, _, event = curses.getmouse()
            if event & (curses.BUTTON1_CLICKED | curses.BUTTON1_DOUBLE_CLICKED) and 0 <= y-3 < len(console_context.CHOICES):
                self.context = y-3
                if event & curses.BUTTON1_DOUBLE_CLICKED:
                    return self.context_key('\n', rpc)
            elif event & (curses.BUTTON4_PRESSED | curses.BUTTON5_PRESSED):
                key = curses.KEY_UP if event & curses.BUTTON4_PRESSED else curses.KEY_DOWN
        if key in ('\x1b', '\x03', '\x04'):
            self.context = None
        elif key in (curses.KEY_UP, curses.KEY_DOWN):
            self.context = (self.context + (1 if key == curses.KEY_DOWN else -1)) % len(console_context.CHOICES)
        elif key in ('\n', '\r', curses.KEY_ENTER):
            word = list(console_context.CHOICES)[self.context]
            self.context = None
            text = console_context.summary(word, rpc)
            return self.paste((' ' if self.pos else '') + text)
        return ''

    def key(self, key):
        value = self.fields[self.field]
        if key == '\x0b' and self.field == 1:
            self.context = 0
        elif key in ('\t', curses.KEY_BTAB, curses.KEY_UP, curses.KEY_DOWN):
            self.field = (self.field+1) % len(self.fields)
            self.pos = len(self.fields[self.field])
        elif key in ('\x01', curses.KEY_HOME):
            self.pos = 0
        elif key in ('\x05', curses.KEY_END):
            self.pos = len(value)
        elif key == curses.KEY_LEFT:
            self.pos = max(0, self.pos-1)
        elif key == curses.KEY_RIGHT:
            self.pos = min(len(value), self.pos+1)
        elif key in (curses.KEY_BACKSPACE, '\x7f', '\b') and self.pos:
            self.fields[self.field] = value[:self.pos-1] + value[self.pos:]
            self.pos -= 1
        elif key == curses.KEY_DC:
            self.fields[self.field] = value[:self.pos] + value[self.pos+1:]
        elif key == '\x15':
            self.fields[self.field], self.pos = '', 0
        elif isinstance(key, str) and key.isprintable():
            return self.paste(key)
        return ''

    def draw(self, view, put, h, w, age, note):
        if self.context is not None:
            put(2, 2, 'Insert local summary', 'title')
            for i, (word, (_, desc)) in enumerate(console_context.CHOICES.items()):
                chosen = i == self.context
                line = ('❯ ' if chosen else '  ') + word[9:].capitalize()
                if w >= 40:
                    line += ' · ' + desc
                put(3+i, 2, clip(line, w-5), 'accent' if chosen else 'text')
            view.palette.rail(put, h-3, w, age, False)
            put(h-2, 2, 'Enter Add   Esc Back', 'accent')
            put(h-1, 2, '↑↓ Choose category', 'muted')
            view.screen.move(3+self.context, 1)
            view.screen.refresh()
            return
        cells = w-7
        title = self.destination if len(self.fields) == 2 or w >= 55 else self.compact_title
        put(2, 2, clip(title, w-5), 'muted')
        rows = []
        for i, value in enumerate(self.fields):
            focused = i == self.field
            label = self.labels[i] + f'  {len(value)}/{self.limits[i]}'
            rows.append(('accent' if focused else 'muted', ('❯ ' if focused else '  ') + label))
            pos = self.pos
            for line in wrap(value + ' ', cells, True):
                if focused and 0 <= pos < len(line):
                    caret = len(rows), 4+width(line[:pos])
                rows.append(('text', '  ' + line))
                pos -= len(line)
        start = max(0, caret[0]-(h-7)+1)
        for y, (style, row) in enumerate(rows[start:start+h-7], 4):
            put(y, 2, row, style)
        view.palette.rail(put, h-3, w, age, False)
        controls = 'Enter Set  Tab Field' if len(self.fields) == 2 else 'Enter Review'
        hint = 'Ctrl+U Clear Esc Back'
        if self.field == 1:
            if w >= 45:
                controls += '  Ctrl+K Context'
            else:
                hint = 'Ctrl+K Add  Esc Back'
        put(h-2, 2, controls, 'accent')
        put(h-1, 2, note or hint, 'warning' if note else 'muted')
        view.screen.move(4+caret[0]-start, caret[1])
        view.screen.refresh()
