# SPDX-License-Identifier: GPL-2.0-or-later
"""Keyboard editor for a local recording. This panel never executes its rows."""
import curses
from console_lists import Collection, Item
import shlex

import console_workflows as workflows
from console_plan_view import ENTER, ESC
from console_plan_targets import resolve


class WorkflowEditor:
    """Use the console's plan panel and its editable line, including paste handling."""

    running = False

    def __init__(self, name):
        self.name = name
        self.rows, self.original = (workflows.snapshot(name) if workflows.location(name).exists()
                                    else ([], None))
        self.index = self.scroll = 0
        self.phase = 'draft'
        self.editing = None
        self.note = ''
        self.history = []
        self.cells = {}
        self.follow = True

    def tick(self, view):
        # All edits are local. There is no pending service operation.
        pass

    def _select(self, index):
        self.index = max(0, min(index, len(self.rows)-1))
        self.follow = True

    def _change(self, rows, index):
        if len(rows) > 32:
            raise ValueError('Up to 32 steps. Delete one first.')
        self.history = [*self.history[-31:], (self.rows, self.index)]
        self.rows = rows
        self._select(index)
        self.note = ''

    def _finish(self, view):
        view.planner = None
        view.set_line('')
        view.offset = 0

    def collection(self):
        if self.editing or self.phase != 'draft':
            return
        rows = [Item(i, label) for i, label in enumerate(shlex.join(step) for step in self.rows)]
        return Collection('Steps', rows, self.index,
                          lambda i: [('Review', '\n'), ('Edit', 'e'), ('Add step', 'a'),
                                     ('Move up', '['), ('Move down', ']')], 'saedu[]', self._select)

    def key(self, view, key):
        try:
            self._key(view, key)
        except (OSError, ValueError, RuntimeError) as exc:
            self.note = str(exc)

    def _key(self, view, key):
        if self.editing:
            if key in ENTER:
                step = shlex.split(view.line.strip().removeprefix('/'))
                if not workflows.recordable(step):
                    raise ValueError('Enter one recordable action such as /quiet 30m.')
                if step[0] in ('quiet', 'theme') or step[:2] == ['audio', 'volume']:
                    resolve(step, None)
                i = self.index + int(self.editing == 'add' and bool(self.rows))
                rows = self.rows.copy()
                rows[i:i + int(self.editing == 'edit')] = [step]
                self._change(rows, i)
            elif key not in ESC:
                view.edit(key)
                return
            self.editing = None
            self.note = ''
            view.set_line('')
            return
        if key in ESC:
            if self.phase == 'review':
                self.phase = 'draft'
                self.note = ''
            else:
                self._finish(view)
            return
        if key == curses.KEY_MOUSE:
            _, _, y, _, event = curses.getmouse()
            if event & (curses.BUTTON1_CLICKED | curses.BUTTON1_DOUBLE_CLICKED) and y in self.cells:
                self._select(self.cells[y])
                if self.phase == 'draft' and event & curses.BUTTON1_DOUBLE_CLICKED:
                    return self._key(view, '\n')
            elif event & (curses.BUTTON4_PRESSED | curses.BUTTON5_PRESSED):
                self.scroll += -3 if event & curses.BUTTON4_PRESSED else 3
                self.follow = False
            return
        if key in (curses.KEY_PPAGE, curses.KEY_NPAGE):
            self.scroll += max(1, view.screen.getmaxyx()[0]-8) * (-1 if key == curses.KEY_PPAGE else 1)
            self.follow = False
        elif key in (curses.KEY_UP, curses.KEY_DOWN):
            self._select(self.index + (1 if key == curses.KEY_DOWN else -1))
        elif self.phase == 'review':
            if key == 'y':
                workflows.save_edits(self.name, self.rows, self.original)
                self._finish(view)
                view.append([f'Saved workflow {self.name}. No actions ran.'], 'good')
        elif key in ENTER or key == 's':
            if not self.rows:
                raise ValueError('Press a to add a step.')
            self.phase = 'review'
            self.note = ''
            self._select(0)
        elif key == 'a' or key == 'e' and self.rows:
            self.note = ''
            self.editing = 'add' if key == 'a' else 'edit'
            view.set_line('' if key == 'a' else '/' + shlex.join(self.rows[self.index]))
        elif key in ('u', '\x1a') and self.history:
            self.rows, index = self.history.pop()
            self._select(index)
            self.note = ''
        elif key == 'd' and self.rows:
            self._change(self.rows[:self.index] + self.rows[self.index+1:], self.index)
        elif key in ('[', ']'):
            target = self.index + (1 if key == ']' else -1)
            if 0 <= target < len(self.rows):
                rows = self.rows.copy()
                rows.insert(target, rows.pop(self.index))
                self._change(rows, target)

    def draw(self, view, put, h, w, wrap, clip, width, age=None):
        review = self.phase == 'review'
        title = 'Review workflow' if review else 'Edit workflow'
        put(0, 1, title, 'title')
        put(0, w-7, f'{len(self.rows):2}/32', 'accent')
        # Keep the complete destination visible, even with wide characters
        # in a narrow terminal. At 24 columns a 48-character name fits 5 rows.
        name = self.name
        top = 1
        while name:
            part = clip(name, w-2)
            put(top, 1, part, 'warning' if review else 'accent')
            name = name[len(part):]
            top += 1
        put(top, 1, '─' * (w-3), 'rule')
        top += 1
        rows = []
        for i, step in enumerate(self.rows):
            for j, text in enumerate(wrap('/' + shlex.join(step), w-8, True)):
                rows.append((i, f'{i+1:02}' if not j else '  ', text))
        if not rows:
            put(top, 1, 'a  Add the first step', 'title')
            if top+1 < h-4:
                put(top+1, 1, 'Try /quiet 30m', 'muted')
        space = h-top-4
        if rows and self.follow:
            start = next(j for j, row in enumerate(rows) if row[0] == self.index)
            end = next((j for j, row in enumerate(rows) if row[0] > self.index), len(rows))
            if start < self.scroll or end > self.scroll+space:
                self.scroll = start if start < self.scroll or end-start > space else end-space
        self.scroll = max(0, min(self.scroll, len(rows)-space))
        self.cells = {}
        for y, (index, number, text) in enumerate(rows[self.scroll:self.scroll+space], top):
            self.cells[y] = index
            selected = index == self.index
            put(y, 1, ('› ' if selected else '  ') + number + '  ' + text,
                view.palette.selection(0) if selected else 'text')
        if len(rows) > space:
            put(top-1, w-4, ('↑' if self.scroll else ' ') + ('↓' if self.scroll+space < len(rows) else ' '), 'accent')
        put(h-4, 1, self.note or ('Save only · never run' if review else '↑↓ Select  [ ] Move'),
            'warning' if self.note else 'muted')
        view.palette.rail(put, h-3, w, age, review)
        cursor = 1
        if self.editing:
            before = clip(view.line[:view.pos][::-1], w-5)[::-1]
            cursor = 3 + width(before)
            put(h-2, 1, '❯', 'accent')
            put(h-2, 3, before + view.line[view.pos:] or '/quiet 30m', 'text' if view.line else 'muted')
            hint = 'Enter Add   Esc Back' if self.editing == 'add' else 'Enter Keep   Esc Back'
        elif review:
            put(h-2, 1, 'y Save   Esc Edit', 'warning')
            hint = 'PgUp/PgDn Scroll'
        else:
            put(h-2, 1, 'a Add  e Edit  d Drop', 'accent')
            hint = '↵ Review  Esc Discard' if w < 38 else 'Enter Review   u Undo   Esc Discard'
        put(h-1, 1, hint, 'muted')
        view.screen.move(h-2, cursor)
        view.screen.refresh()
