# SPDX-License-Identifier: GPL-2.0-or-later
"""Foreground review, editing, progress and guarded reversal in Lumen."""
from concurrent.futures import ThreadPoolExecutor
import curses
from console_lists import Collection, Item
import time

import console_plans as plans
import console_activity
import console_recipes as recipes
from console_art import glow

ENTER = ('\n', '\r', curses.KEY_ENTER)
ESC = ('\x1b', '\x03')


class Planner:
    def __init__(self, fetch, plan=None, *, source='On this device', receipts=(), private=False):
        self.fetch = fetch
        self.plan = plan
        self.source = source
        self.private = private
        self.phase = 'draft' if plan else 'undo'
        self.receipts = list(receipts)
        self.index = self.scroll = 0
        self.follow = True
        self.editing = None
        self.note = ''
        self.outcomes = {}
        self.activity = {}
        self.future = None
        self.verify = None
        self.cancel = False
        self.cells = {}

    @property
    def running(self):
        return self.phase in ('checking', 'running', 'verifying', 'reversing')

    @property
    def reversing(self):
        return self.phase in ('undo', 'reversing', 'undone')

    @property
    def size(self):
        return len(self.receipts if self.reversing else self.plan.steps)

    def select(self, index):
        self.index = max(0, min(index, self.size - 1))
        self.follow = True

    def _replace(self, rows, index):
        proposal = plans.prepare(rows, self.fetch)
        if rows != [list(s.argv) for s in self.plan.steps]:
            self.verify = None
        elif self.verify and proposal != self.plan:
            # A default device can change without changing /audio unmute.
            # Keep the diagnosis and its readback bound to the original draft.
            raise ValueError('Target changed. Discard this fix and run the diagnosis again.')
        self.plan = proposal
        self.select(index)
        self.note = ''

    def collection(self):
        if self.editing or self.phase != 'draft':
            return
        rows = [Item(i, label) for i, label in enumerate(step.label for step in self.plan.steps)]
        return Collection('Steps', rows, self.index,
                          lambda i: [('Review', '\n'), ('Edit', 'e'), ('Add step', 'a'),
                                     ('Move up', '['), ('Move down', ']')], 'saedu[]', self.select)

    def key(self, view, key):
        if self.running:
            if key in ESC:
                self.cancel = True
            return
        try:
            self._key(view, key)
        except plans.ERRORS as exc:
            self.note = str(exc)

    def _key(self, view, key):
        if self.editing:
            if key in ESC:
                self.editing = None
                self.note = ''
                view.set_line('')
            elif key in ENTER:
                rows = [list(s.argv) for s in self.plan.steps]
                if self.editing == 'name':
                    self.recipe = recipes.save_draft(view.line.strip(), rows)
                    self.phase = 'save'
                    self.editing = None
                    self.note = ''
                    view.set_line('')
                    return
                at = self.index + int(self.editing == 'add')
                rows[at:at + int(self.editing == 'edit')] = plans.edit(view.line)
                self._replace(rows, at)
                self.editing = None
                view.set_line('')
            else:
                view.edit(key)
            return
        if key in ESC:
            if self.phase in ('review', 'save'):
                self.phase = 'draft'
                self.note = ''
            elif self.phase == 'undo' and self.plan:
                self.phase = 'done'
                self.select(0)
            else:
                view.planner = None
                view.set_line('')
                view.offset = 0
                view.status()
            return
        if key == curses.KEY_MOUSE:
            _, _, y, _, event = curses.getmouse()
            if event & (curses.BUTTON1_CLICKED | curses.BUTTON1_DOUBLE_CLICKED) and y in self.cells:
                self.select(self.cells[y])
                if self.phase == 'draft' and event & curses.BUTTON1_DOUBLE_CLICKED:
                    return self._key(view, '\n')
            elif event & (curses.BUTTON4_PRESSED | curses.BUTTON5_PRESSED):
                self.scroll += -3 if event & curses.BUTTON4_PRESSED else 3
                self.follow = False
            return
        if key in (curses.KEY_PPAGE, curses.KEY_NPAGE):
            self.scroll += max(1, view.screen.getmaxyx()[0]-12) * (-1 if key == curses.KEY_PPAGE else 1)
            self.follow = False
            return
        if key in (curses.KEY_UP, curses.KEY_DOWN):
            self.select(self.index + (1 if key == curses.KEY_DOWN else -1))
            return
        if self.private and self.phase in ('save', 'review', 'undo') and key == 'y' and not view.private_desktop():
            raise ValueError('Check screen sharing and desktop access before approving.')
        if self.phase == 'save' and key == 'y':
            result = self.recipe['apply']()
            self.phase = 'draft'
            self.note = result['lines'][0]
        elif self.phase in ('review', 'undo') and key == 'y':
            self._start(view)
        elif self.phase == 'done' and key == 'u' and self.receipts:
            self.phase = 'undo'
            self.select(0)
        elif self.phase == 'draft':
            rows = [list(s.argv) for s in self.plan.steps]
            i = self.index
            if key in ENTER:
                # Re-resolve in case a missing app or device has become available.
                self._replace(rows, i)
                if self.plan.ready:
                    self.phase = 'review'
                    self.select(0)
                else:
                    self.select(next(j for j, s in enumerate(self.plan.steps) if s.error))
                    self.note = 'Edit or remove the highlighted step.'
            elif key == 's':
                self.editing = 'name'
                self.note = 'Choose a name for this recipe.'
                view.set_line('')
            elif key in ('e', 'a'):
                self.note = ''
                self.editing = 'edit' if key == 'e' else 'add'
                view.set_line(self.plan.steps[i].label if key == 'e' else '')
            elif key == 'd':
                if len(rows) == 1:
                    raise ValueError('Use Esc to discard the last step.')
                rows.pop(i)
                self._replace(rows, i)
            elif key in ('[', ']'):
                j = i + (1 if key == ']' else -1)
                if 0 <= j < len(rows):
                    rows.insert(j, rows.pop(i))
                    self._replace(rows, j)

    def _start(self, view):
        self.select(0)
        self.outcomes = {}
        self.note = ''
        self.cancel = False
        self.pool = ThreadPoolExecutor(max_workers=1, thread_name_prefix='lumen-plan')
        if self.phase == 'undo':
            self.phase = 'reversing'
            self._dispatch()
        else:
            self.phase = 'checking'
            self.future = self.pool.submit(plans.validate, self.plan, self.fetch)

    def _dispatch(self):
        if self.reversing:
            self.future = self.pool.submit(plans.undo, self.receipts[-1-self.index], self.fetch)
        else:
            self.future = self.pool.submit(plans.apply_step, self.plan, self.index, self.fetch)

    def _readback(self):
        # Give asynchronous device notifications time to reach the shell.
        time.sleep(.4)
        return self.verify()

    def tick(self, view):
        """Keep curses responsive. Never queue a later action until the current one returns."""
        if not self.future or not self.future.done():
            return
        future, self.future = self.future, None
        try:
            data = future.result()
            if self.phase == 'verifying':
                _, lines = self.outcomes[self.index]
                self.outcomes[self.index] = ('Verified' if data['verified'] else 'Unconfirmed',
                                             [*lines, *data['lines']])
                view.append(data['lines'], 'good' if data['verified'] else 'warning')
            elif self.phase == 'checking':
                self.phase = 'running'
                if not self.cancel:
                    self._dispatch()
                    return
            else:
                if not self.reversing:
                    self.activity[self.index] = console_activity.change(self.plan.steps[self.index].argv, data)
                token = data.get('undo')
                if token and not self.reversing:
                    label = data.get('undo_label') or self.plan.steps[self.index].label
                    self.receipts.append(plans.Receipt(label, token))
                    view.plan_undo = self.receipts.copy()
                status = 'Requested' if data.get('requested') else 'Undone' if self.reversing else 'Done'
                if data.get('changed') is False or data.get('changes') == []:
                    status = 'No change'
                if data.get('skipped'):
                    status = 'Partial'
                lines = data['lines']
                if self.reversing and self.source == 'Activity':
                    lines = ['Some changes were kept.'] if status == 'Partial' else []
                self.outcomes[self.index] = (status, lines)
                if status == 'Partial' and not self.reversing:
                    self.cancel = True
        except plans.ERRORS as exc:
            if self.phase == 'checking':
                self.pool.shutdown()
                self.phase = 'draft'
                self.note = str(exc)
                return
            uncertain = isinstance(exc, (TimeoutError, ConnectionResetError)) or str(exc).startswith('Connection lost.')
            message = str(exc)
            if self.reversing and self.source == 'Activity':
                message = ('Check the desktop before retrying.' if uncertain else
                           'Undo unavailable. The target may have changed or the action expired.')
            self.outcomes[self.index] = ('Unknown' if uncertain else 'Failed', [message])
            if not self.reversing:
                self.cancel = True
        if not self.cancel and self.index + 1 < self.size:
            self.select(self.index + 1)
            self._dispatch()
            return
        if self.phase == 'running' and self.verify and not self.cancel:
            self.phase = 'verifying'
            self.future = self.pool.submit(self._readback)
            return
        self.pool.shutdown()
        self.phase = 'undone' if self.reversing else 'done'
        self.follow = True
        console_activity.finish(view, self)

    def _controls(self):
        if self.editing == 'name':
            return 'Return  Review recipe    Ctrl+U  Clear    Esc  Cancel'
        if self.phase == 'save':
            return 'y  Save recipe   Esc  Cancel'
        if self.editing:
            return 'Return  Save step    Ctrl+U  Clear    Esc  Cancel edit'
        if self.phase == 'draft':
            return 'Return Review   s Save recipe   e Edit   a Add   d Remove   [ ] Move   Esc Discard'
        if self.phase == 'review':
            return 'y  Run plan   Esc  Edit   PgUp/PgDn  Scroll'
        if self.phase == 'undo':
            return 'y  Undo these changes   Esc  Cancel'
        if self.phase == 'verifying':
            return 'Checking current device state…'
        if self.running:
            return 'Stopping after the current step…' if self.cancel else 'Esc  Stop remaining steps'
        return ('u  Review undo   ' if self.phase == 'done' and self.receipts else '') + 'Esc  Back   PgUp/PgDn  Scroll'

    def draw(self, view, put, h, w, wrap, clip, width, age=None):
        title = {'draft': 'Edit plan', 'review': 'Review plan', 'save': 'Save recipe', 'checking': 'Checking targets',
                 'running': 'Running plan', 'undo': 'Review undo', 'reversing': 'Undoing changes',
                 'verifying': 'Checking device', 'done': 'Plan results', 'undone': 'Undo results'}[self.phase]
        put(0, 2, 'lumen   /   ' + title, 'title')
        for i, letter in enumerate('lumen'):
            put(0, 2+i, letter, view.palette.ink(i/4))
        if width(title) + width(self.source) + 17 < w:
            put(0, w-2-width(self.source), self.source, 'muted')
        put(1, 1, '─' * (w-3), 'rule')
        count = len(self.outcomes)
        if self.running or self.phase in ('done', 'undone'):
            span = max(4, min(32, w-15))
            put(2, 3, f'{count:2}/{self.size:<2}', 'accent')
            for i in range(span):
                filled = i < span * count // self.size
                shine = glow(age, i/span)
                ink = view.palette.ink(i/span, shine) if filled or shine else 'rule'
                put(2, 10+i, '━' if filled else '─', ink)
        elif self.phase == 'save':
            put(2, 3, self.recipe['name'], 'warning')
        elif self.reversing:
            put(2, 3, 'Keep later changes. Apps and Bluetooth connections stay as they are.', 'warning')
        else:
            blocked = sum(bool(s.error) for s in self.plan.steps)
            summary = ('1 step' if self.size == 1 else f'{self.size} steps')
            summary += f'   ·   Needs editing ({blocked})' if blocked else '   ·   No changes yet'
            put(2, 3, summary, 'warning' if blocked else 'accent')

        rows = []
        bounds = []
        for i in range(self.size):
            selected = i == self.index
            start = len(rows)
            if self.reversing:
                label, detail, error = self.receipts[-1-i].label, (), ''
            else:
                step = self.plan.steps[i]
                label, detail, error = step.label, step.lines, step.error
            tone, marker = 'muted', f'{i+1:02}'
            if self.phase != 'undo' and i in self.outcomes:
                status, detail = self.outcomes[i]
                marker, tone = {'Failed': ('× ', 'error'), 'Partial': ('! ', 'warning'),
                                'Unknown': ('? ', 'warning'),
                                'Unconfirmed': ('? ', 'warning'),
                                'Requested': ('↗ ', 'accent')}.get(status, ('✓ ', 'good'))
                label = status + '  ' + label
            elif self.phase in ('done', 'undone'):
                label, detail = 'Skipped  ' + label, ()
            elif self.running and selected:
                marker, tone = '› ', 'accent'
            elif error:
                marker, tone, detail = '! ', 'warning', (error,)
            elif not self.reversing and self.phase in ('draft', 'review'):
                label += '   ·   ' + ('Undo available' if step.reversible else 'No undo')
            for j, line in enumerate(wrap(label, w-11, True)):
                rows.append((i, marker if j == 0 else '', tone, line, 'title' if selected else 'text', True))
            for line in detail:
                for part in wrap(line, w-11, True):
                    rows.append((i, '', tone, part, 'warning' if error or tone == 'error' else 'muted', False))
            bounds.append((start, len(rows)))
            rows.append((i, '', tone, '', 'text', False))

        top = h-5
        space = max(1, top-4)
        if self.follow:
            start, end = bounds[self.index]
            if start < self.scroll or end > self.scroll+space:
                self.scroll = start if end-start > space or start < self.scroll else end-space
        self.scroll = max(0, min(self.scroll, len(rows)-space))
        self.cells = {}
        for y, (i, mark, tone, text, style, header) in enumerate(rows[self.scroll:self.scroll+space], 4):
            self.cells[y] = i
            if i == self.index and header:
                put(y, 1, '▌', view.palette.ink(i/self.size))
                put(y, 2, ' ' * (w-4), view.palette.selection(0))
                style = view.palette.selection(0)
            put(y, 3, mark, tone if i != self.index else style)
            put(y, 7, text, style)
        if len(rows) > space:
            put(2, w-6, ('↑' if self.scroll else ' ') + ('↓' if self.scroll+space < len(rows) else ' '), 'accent')
        if self.note:
            put(top, 2, self.note, 'warning')
        view.palette.rail(put, top+1, w, age, self.phase in ('review', 'undo', 'save'))
        cursor = 1
        if self.editing:
            put(top+2, 1, '❯', 'accent')
            before = clip(view.line[:view.pos][::-1], w-8)[::-1]
            cursor = 4 + width(before)
            placeholder = 'Recipe name' if self.editing == 'name' else 'Describe a step or type /quiet 30m'
            put(top+2, 4, before + view.line[view.pos:] or placeholder, 'text')
        else:
            controls = self._controls()
            if w < 89 and self.phase == 'draft':
                controls = 'Enter Review  e Edit  a Add  d Remove  [ ] Move' if w >= 52 else 'Enter Review  e Edit'
            put(top+2, 2, controls, 'warning' if self.phase in ('review', 'undo', 'save') else 'accent')
        put(top+3, 1, '─' * (w-3), 'rule')
        hint = self._controls() if self.editing else 'PgUp/PgDn  Scroll   ·   Changes require confirmation'
        if self.phase == 'draft' and not self.editing:
            hint = '↑↓ Select   Esc Discard   s Save recipe   PgUp/PgDn Scroll' if w >= 52 else 's Save  a Add  d Drop  Esc Back'
        if self.phase == 'save':
            hint = 'Save these steps locally. No desktop actions will run.'
        if self.phase == 'review':
            hint = 'PgUp/PgDn  Scroll   ·   Targets are checked again before running'
        if self.running or self.phase in ('done', 'undone'):
            hint = 'Requested changes may still be pending. Check the device to verify.' if any(
                status == 'Requested' for status, _ in self.outcomes.values()) else (
                    'Later changes are preserved.' if self.reversing else 'Completed actions stay in effect.')
        put(top+4, 2, hint, 'muted')
        view.screen.move(top+2, cursor)
        view.screen.refresh()
