# SPDX-License-Identifier: GPL-2.0-or-later
"""Search and contextual actions shared by terminal collections.

Panels own the data and the meaning of each key. Keep identities, never screen
coordinates or positions, across live updates. A command is always explicit,
never inferred from a searchable label.
"""
import curses
import math
from collections.abc import Callable
from dataclasses import dataclass
import shlex

from console_art import OMEGA, glow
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
        case ('files' | 'desk' | 'activity' | 'status' | 'windows' | 'jobs' | 'audio' | 'network' | 'power' | 'apps' | 'workspace'
              | 'chats' | 'agents' | 'health' | 'board' | 'home' | 'layout' | 'tabs' | 'split' | 'examples' | 'find' | 'transcript' | 'preferences' | 'widgets'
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
        self.first = 0
        self.track = {}
        self.cursor = self.trail = None
        self.depth = 0
        self.selected = spec.rows[spec.index].id if 0 <= spec.index < len(spec.rows) else None
        self.update(spec)

    def update(self, spec, reset=False):
        if (self.cells or self.track) and (reset or self.spec.rows != spec.rows):
            self.cells.clear()
            self.track.clear()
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

    def key(self, key, *, edge=None):
        if key in BACK:
            self.track.clear()
            if self.stack:
                self.stack.pop()
                if self.stack or self.root or self.query:
                    return
            elif self.root and self.query:
                self.filter('')
                return
            return 'back'
        if key == curses.KEY_MOUSE:
            _, x, y, _, event = curses.getmouse()
            if edge is not None and x >= edge and not self.stack and event & (
                    curses.BUTTON1_CLICKED | curses.BUTTON1_DOUBLE_CLICKED | curses.BUTTON3_CLICKED):
                return
            if event & curses.BUTTON3_CLICKED:
                if self.stack or y not in self.cells or (x, y) in self.track:
                    return
                self.move(self.cells[y])
                key = curses.KEY_RIGHT
            elif event & (curses.BUTTON1_CLICKED | curses.BUTTON1_DOUBLE_CLICKED):
                if (x, y) in self.track:
                    # Jump to a relative position. Never activate the item.
                    self.move(self.track[x, y])
                    return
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
                    self.track.clear()
                    self.stack.append([self.visible[self.index].label, actions, 0])
                    return
            label, action = actions[i]
            if isinstance(action, list):
                self.track.clear()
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

    def viewport(self, put, palette, h, track_x, index, size):
        self.page = max(2, h-7)
        # Keep the viewport still until the selection reaches its edge.
        if self.depth != len(self.stack):
            self.depth, self.first, self.cursor, self.trail = len(self.stack), 0, None, None
        edge = min(2, self.page//4)
        first = max(index+edge+1-self.page, min(self.first, index-edge))
        first = self.first = max(0, min(first, size-self.page))
        self.track.clear()
        if size > self.page:
            thumb = max(1, round(self.page*self.page/size))
            start = round(first*(self.page-thumb)/(size-self.page))
            for n in range(self.page):
                on = start <= n < start+thumb
                put(4+n, track_x, '┃' if on else '│', palette.ink(n/self.page) if on else 'rule')
                self.track[track_x, 4+n] = round(n*(size-1)/(self.page-1))
        return first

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
        if self.stack and width(title) > w-len(count)-6:
            title = 'Actions'
        put(0, 2, clip('lumen  /  ' + title if w >= 40 else title, w-len(count)-6), 'title')
        put(0, w-2-len(count), count, 'muted')
        palette.rail(put, 1, w, age)
        put(2, 2, clip(header, w-4), 'accent' if self.stack or self.query else 'muted')
        first = self.viewport(put, palette, h, w-2, index, len(rows))
        # The actual selection and click targets move immediately. Only the
        # leading accent follows the HIG spring between adjacent rows.
        position = 4 + index-first
        if self.cursor != position:
            self.trail, self.cursor = self.cursor, position
        if age is None or index < 0:
            self.trail = None
        if self.trail is not None and 0 < abs(self.trail-position) <= 3:
            t = age * OMEGA
            distance = (self.trail-position)*(1+t)*math.exp(-t)
            y = position + round(distance)
            if y != position and 4 <= y < h-3:
                put(y, 1, '╹' if distance < 0 else '╻', palette.ink((y-4)/self.page))
        self.cells.clear()
        for i in range(first, min(len(rows), first+self.page)):
            row, y = rows[i], 4+i-first
            self.cells[y] = i
            active = i == index
            style = palette.selection(glow(age, 0)) if active else 'text'
            if active:
                put(y, 1, '▌', palette.ink((y-4)/self.page, glow(age, .12)))
                put(y, 2, ' '*(w-4), style)
            detail = clip(row.detail, w//2-4) if w >= 52 or self.stack else ''
            put(y, 2, ('› ' if active else '  ') + clip(row.label, w-7-width(detail)), style)
            if detail:
                put(y, w-3-width(detail), detail, style if active else 'muted')
        if not rows:
            put(4, 2, 'No matches' if self.query else 'No items', 'muted')
        palette.rail(put, h-3, w, age)
        if self.stack:
            hint = '↑↓ Move   Enter Choose   ← Back' if w >= 35 else '↑↓  Enter Pick  ←'
            detail = self.visible[self.index].detail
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
