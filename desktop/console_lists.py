# SPDX-License-Identifier: GPL-2.0-or-later
"""Search and contextual actions shared by terminal collections.

Panels own the data and the meaning of each key. Keep identities, never screen
coordinates or positions, across live updates. A command is always explicit,
never inferred from a searchable label.
"""
import curses
from collections.abc import Callable
from dataclasses import dataclass
import shlex

from console_art import glow
from console_rich import clip, width

ENTER = ('\n', '\r', curses.KEY_ENTER)
BACK = ('\x1b', '\x03', '\x04', curses.KEY_LEFT)


@dataclass(frozen=True)
class Command:
    argv: tuple
    draft: bool = False

    @property
    def line(self):
        return '/' + shlex.join(self.argv)


@dataclass(frozen=True)
class Item:
    id: object
    label: str
    detail: str = ''
    search: str = ''


@dataclass
class Collection:
    title: str
    rows: list[Item]
    index: int
    actions: Callable[[int], list]  # Pairs of label and key, Command or submenu
    shortcuts: str = ''
    select: Callable[[int], None] | None = None

    def focus(self, owner, index):
        if self.select:
            self.select(index)
        else:
            owner.index = index


def action_command(line):
    """Only dispatch complete, known navigation commands from result lists."""
    try:
        argv = tuple(shlex.split(line.removeprefix('/')))
    except ValueError:
        return None
    if not argv or not line.startswith('/'):
        return None
    match argv:
        case ('status' | 'windows' | 'jobs' | 'audio' | 'network' | 'power' | 'apps' | 'workspace'
              | 'chats' | 'agents' | 'health' | 'board' | 'home' | 'layout' | 'tabs' | 'split' | 'find' | 'transcript' | 'preferences' | 'widgets'
              | 'bluetooth' | 'remote' | 'vm' | 'comparisons' | 'schedule' | 'workflow' | 'recipe'
              | 'commands' | 'scene' | 'settings' | 'dev',):
            return Command(argv)
        case ('chat' | 'open' | 'doctor' | 'edit' | 'run' | 'session', _):
            return Command(argv)
        case ('schedule' | 'commands' | 'recipe' | 'widgets' | 'workflow' | 'scene', 'show', _):
            return Command(argv)
        case ('comparisons' | 'assistant' | 'settings', 'open', _):
            return Command(argv)
        case ('bluetooth', 'connect' | 'disconnect', _) | ('jobs', 'show' | 'cancel', _):
            return Command(argv)
        case ('windows', 'focus', _) | ('workspace', 'switch', _) | ('scene', 'apply', _):
            return Command(argv)


class Browser:
    """A filtered view or nested actions for one collection."""
    def __init__(self, spec, *, root=False):
        self.root = root
        self.query = ''
        self.stack = []
        self.cells = {}
        self.spec = spec
        self.page = 1
        self.selected = spec.rows[spec.index].id if 0 <= spec.index < len(spec.rows) else None
        self.update(spec)

    def update(self, spec, reset=False):
        if self.cells and (reset or self.spec.rows != spec.rows):
            self.cells.clear()
        self.spec = spec
        self.positions = {row.id: i for i, row in enumerate(spec.rows)}
        words = self.query.casefold().split()
        self.visible = spec.rows if not words else [
            row for row in spec.rows if all(word in (row.label + ' ' + row.detail + ' ' + row.search).casefold() for word in words)]
        if reset:
            self.selected = self.visible[0].id if self.visible else None
        self.index = next((i for i, r in enumerate(self.visible) if r.id == self.selected), -1)
        if self.index < 0:
            self.selected = None
            self.stack.clear()
        elif self.stack and self.actions() != self.stack[0][1]:
            # Never reuse an action slot after its meaning has changed.
            self.stack.clear()
            self.cells.clear()
            self.selected = None
            self.index = -1

    def actions(self):
        return self.spec.actions(self.positions[self.selected]) if self.index >= 0 else []

    def filter(self, text):
        self.query = text[:128]
        self.update(self.spec, reset=True)

    def key(self, key):
        if key in BACK:
            if self.stack:
                self.stack.pop()
                if self.stack or self.root or self.query:
                    return
            elif self.root and self.query:
                self.filter('')
                return
            return 'back'
        if key == curses.KEY_MOUSE:
            _, _, y, _, event = curses.getmouse()
            if event & (curses.BUTTON1_CLICKED | curses.BUTTON1_DOUBLE_CLICKED):
                if y not in self.cells:
                    return
                self.move(self.cells[y])
                if not event & curses.BUTTON1_DOUBLE_CLICKED:
                    return
                key = '\n'
            elif event & (curses.BUTTON4_PRESSED | curses.BUTTON5_PRESSED):
                key = curses.KEY_UP if event & curses.BUTTON4_PRESSED else curses.KEY_DOWN
            else:
                return
        idx = self.stack[-1][2] if self.stack else self.index
        size = len(self.stack[-1][1]) if self.stack else len(self.visible)
        moves = {curses.KEY_DOWN: idx+1, curses.KEY_UP: idx-1, curses.KEY_HOME: 0,
                 curses.KEY_END: size-1, curses.KEY_NPAGE: idx+self.page, curses.KEY_PPAGE: idx-self.page}
        if key in moves:
            if size:
                self.move(max(0, min(size-1, moves[key])))
        elif key in (*ENTER, curses.KEY_RIGHT, '\t'):
            if self.index < 0:
                return
            if self.stack:
                _, actions, i = self.stack[-1]
            else:
                actions, i = self.actions(), 0
                if not actions:
                    return
                if key == curses.KEY_RIGHT:
                    self.stack.append([self.visible[self.index].label, actions, 0])
                    return
            label, action = actions[i]
            if isinstance(action, list):
                self.stack.append([label, action, 0])
            elif key == curses.KEY_RIGHT:
                return
            elif key == '\t':
                if isinstance(action, Command):
                    return Command(action.argv, True)
            else:
                return action
        elif not self.stack:
            if key in ('\x15', '\x7f', '\b', curses.KEY_BACKSPACE):
                self.filter('' if key == '\x15' else self.query[:-1])
            elif isinstance(key, str) and key.isprintable():
                self.filter(self.query + key)

    def move(self, index):
        if self.stack:
            self.stack[-1][2] = index
        else:
            self.index = index
            self.selected = self.visible[index].id

    def draw(self, view, put, h, w, age):
        palette = view.palette
        title = self.spec.title
        if self.stack:
            caption, actions, index = self.stack[-1]
            rows = [Item(i, name, '›' if isinstance(op, list) else '') for i, (name, op) in enumerate(actions)]
            title += '  /  Actions'
            header = caption
        else:
            rows, index = self.visible, self.index
            header = '❯ ' + (self.query or 'Type to filter')
        count = f'{index+1} / {len(rows)}'
        put(0, 2, clip('lumen  /  ' + title if w >= 40 else title, w-len(count)-6), 'title')
        put(0, w-2-len(count), count, 'muted')
        palette.rail(put, 1, w, age)
        put(2, 2, clip(header, w-4), 'accent' if self.stack or self.query else 'muted')
        self.page = h-7
        first = max(0, min(index-self.page//2, len(rows)-self.page))
        self.cells.clear()
        for i in range(first, min(len(rows), first+self.page)):
            row, y = rows[i], 4+i-first
            self.cells[y] = i
            active = i == index
            style = palette.selection(glow(age, .35)) if active else 'text'
            if active:
                put(y, 1, '▌', palette.ink(.3, glow(age, .2)))
                put(y, 2, ' '*(w-4), style)
            detail = clip(row.detail, w//2-4) if w >= 52 or self.stack else ''
            put(y, 2, ('› ' if active else '  ') + clip(row.label, w-7-width(detail)), style)
            if detail:
                put(y, w-3-width(detail), detail, style if active else 'muted')
        if not rows:
            put(4, 2, 'No matches' if self.query else 'No items', 'muted')
        palette.rail(put, h-3, w, age)
        if self.stack:
            hint, detail = '↑↓ Move   Enter Choose   ← Back', self.visible[self.index].detail
        elif index < 0:
            hint, detail = ('↑↓ Select' if rows else 'Type to filter'), 'Esc Back'
        else:
            actions = self.actions()
            label = actions[0][0] if actions else 'Unavailable'
            hint = '↑↓ Move   Enter ' + label + '   → Actions   Esc Back'
            detail = rows[index].detail or 'Page Up/Down   Home/End'
            if actions and isinstance(actions[0][1], Command) and width(detail) + 14 < w:
                detail += '   ·   Tab Edit'
            if width(hint) > w-3:
                hint = 'Enter ' + label + '  → Actions'
        put(h-2, 1, clip(hint, w-3), 'accent')
        put(h-1, 1, clip(detail, w-3), 'muted')
        view.screen.move(h-2, 0)
        view.screen.refresh()
