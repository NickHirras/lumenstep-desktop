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

from console_art import SelectionTrail, glow, outcome
from console_rich import clip, width
from console_selection import Menu, Review, Selection, highlights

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
    identity: object = None


@dataclass
class Collection:
    title: str
    rows: list[Item]
    index: int
    actions: Callable[[int], list]  # Pairs of label and key, Command or submenu
    shortcuts: str = ''
    select: Callable[[int], None] | None = None
    group: Callable[[tuple], list] | None = None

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
              | 'commands' | 'scene' | 'settings' | 'dev' | 'center'
              | 'today' | 'inbox' | 'context' | 'sidebar' | 'themes' | 'selection' | 'models'
              | 'ai' | 'automate' | 'tour' | 'demo' | 'favorites',):
            return Command(argv)
        case ('dev', 'git' | 'queue' | 'ci' | 'debs' | 'failures' | 'release'):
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
        self.trail = SelectionTrail()
        self.depth = 0
        self.selected = spec.rows[spec.index].id if 0 <= spec.index < len(spec.rows) else None
        self.identities = {}
        self.before_filter = None
        self.selection = Selection(self.selected if spec.group else None)
        self.update(spec)

    @property
    def marked(self):
        return self.selection.marked

    @property
    def marked_ids(self):
        return tuple(row.id for row in self.visible if row.id in self.marked) if self.marked else ()

    def _invalidate(self):
        self.cells.clear()
        self.track.clear()

    def _sync_marks(self, spec):
        # A recycled row ID does not transfer its mark to another owner.
        identities = {row.id: row.identity for row in spec.rows} if spec.group else {}
        tracked = self.marked | {self.selected, self.selection.anchor}
        if self.before_filter:
            tracked.add(self.before_filter[0])
        lost = {target for target in tracked if target in self.identities
                and (target not in identities or self.identities[target] != identities[target])}
        self.identities = identities
        stale = self.selected in lost or bool(self.marked & lost)
        self.marked.difference_update(lost)
        if self.before_filter and self.before_filter[0] in lost:
            self.before_filter = None
        if self.selection.anchor in lost:
            self.selection.anchor = None
        return stale

    def update(self, spec, reset=False):
        if reset or self.spec.rows != spec.rows:
            self._invalidate()
        self.spec = spec
        self.positions = {row.id: i for i, row in enumerate(spec.rows)}
        stale = self._sync_marks(spec) if spec.group or self.identities else False
        words = self.query.casefold().split()
        self.visible = spec.rows if not words else [
            row for row in spec.rows if all(word in (row.label + ' ' + row.detail + ' ' + row.search).casefold() for word in words)]
        if reset:
            self.selected = self.visible[0].id if self.visible else None
        self.index = next((i for i, r in enumerate(self.visible) if r.id == self.selected), -1)
        if self.index < 0 and self.selected is None and not self.stack:
            return
        if self.index < 0 or (stale and not reset) or (self.stack and (
                self.stack[0].target != self._target() or self.actions() != self.stack[0].actions)):
            # Never reuse a slot after its meaning or the batch changed.
            self.stack.clear()
            self._invalidate()
            self.selected = None
            self.index = -1

    def actions(self):
        if self.index < 0:
            return []
        if self.spec.group and (targets := self.marked_ids):
            return self.spec.group(targets)
        return self.spec.actions(self.positions[self.selected])

    def filter(self, text):
        self._invalidate()
        if self.stack:
            self.stack[-1].filter(text)
        else:
            if self.spec.group and not self.query and text:
                self.before_filter = self.selected, self.first
            self.query = text[:128]
            self.update(self.spec, reset=True)
            if not self.query and self.before_filter:
                target, self.first = self.before_filter
                self.before_filter = None
                if target in self.positions:
                    self.move(self.positions[target])

    def _target(self):
        return self.selected, self.visible[self.index].label

    def _push(self, caption, actions):
        self._invalidate()
        self.stack.append(Menu(caption, actions, self._target()))

    def click(self, index, event):
        """Handle a hit on either a browser row or a dashboard card."""
        target = self.visible[index].id if not self.stack else None
        context = event & curses.BUTTON3_CLICKED
        if self.spec.group and not self.stack:
            if not context and event & (curses.BUTTON_SHIFT | curses.BUTTON_CTRL):
                if event & curses.BUTTON_SHIFT:
                    self.selection.extend(self.visible, index, self.selected)
                else:
                    self.selection.toggle(target)
                self.move(index)
                return
            if not context or target not in self.marked:
                self.selection.reset(target)
        self.move(index)
        if context:
            self.key(curses.KEY_RIGHT)
        elif event & curses.BUTTON1_DOUBLE_CLICKED:
            return self.key('\n')

    def key(self, key, *, edge=None):
        menu = self.stack[-1] if self.stack else None
        if key in BACK:
            self._invalidate()
            if menu:
                if menu.query and key == '\x1b':
                    self.filter('')
                    return
                self.stack.pop()
                if self.stack or self.root or self.query or self.marked:
                    return
            elif self.marked:
                self.selection.reset(self.selected)
                return
            elif self.root and self.query:
                self.filter('')
                return
            return 'back'
        if key == curses.KEY_MOUSE:
            _, x, y, _, event = curses.getmouse()
            if event & (curses.BUTTON4_PRESSED | curses.BUTTON5_PRESSED):
                key = curses.KEY_UP if event & curses.BUTTON4_PRESSED else curses.KEY_DOWN
            elif event & (curses.BUTTON1_CLICKED | curses.BUTTON1_DOUBLE_CLICKED | curses.BUTTON3_CLICKED):
                if edge is not None and x >= edge and not menu:
                    return
                if (x, y) in self.track:
                    if not event & curses.BUTTON3_CLICKED:
                        self.move(self.track[x, y])
                elif y in self.cells:
                    return self.click(self.cells[y], event)
                elif menu and y == 2 and 2 <= x < 4:
                    return self.key(curses.KEY_LEFT)
                return
            else:
                return
        idx = menu.index if menu else self.index
        size = len(menu.visible if menu else self.visible)
        if not menu and self.spec.group:
            if key == '\x00' and idx >= 0:
                self.selection.toggle(self.selected)
                return
            if key == '\x01' and size:
                self.selection.reset(self.visible[0].id)
                self.marked.update(row.id for row in self.visible)
                if idx < 0:
                    self.move(0)
                return
            if key in (curses.KEY_SR, curses.KEY_SF) and size:
                index = min(size-1, max(0, idx + (1 if key == curses.KEY_SF else -1)))
                self.selection.extend(self.visible, index, self.selected)
                self.move(index)
                return
        moves = {curses.KEY_DOWN: idx+1, curses.KEY_UP: idx-1, curses.KEY_HOME: 0,
                 curses.KEY_END: size-1, curses.KEY_NPAGE: idx+self.page, curses.KEY_PPAGE: idx-self.page}
        if key in moves:
            if size:
                self.move(max(0, min(size-1, moves[key])))
        elif key in (*ENTER, curses.KEY_RIGHT, '\t'):
            if idx < 0:
                return
            if menu:
                label, action = menu.visible[idx]
            else:
                actions = self.actions()
                if not actions:
                    return
                count = len(self.marked_ids)
                if key == curses.KEY_RIGHT or count:
                    self._push(f'{count} marked' if count else self.visible[idx].label, actions)
                    return
                label, action = actions[0]
            if isinstance(action, list):
                self._push(label, action)
            elif key == curses.KEY_RIGHT:
                return
            elif key == '\t':
                if isinstance(action, Command):
                    return Command(action.argv, True)
            else:
                return action
        else:
            query = menu.query if menu else self.query
            if key in ('\x15', '\x7f', '\b', curses.KEY_BACKSPACE):
                self.filter('' if key == '\x15' else query[:-1])
            elif isinstance(key, str) and key.isprintable():
                self.filter(query + key)

    def move(self, index):
        if self.stack:
            self.stack[-1].index = index
        else:
            self.index = index
            self.selected = self.visible[index].id
            if self.spec.group and not self.marked:
                self.selection.anchor = self.selected

    def viewport(self, put, palette, h, track_x, index, size):
        if self.page != h-7 or self.depth != len(self.stack):
            self.trail = SelectionTrail()
        self.page = max(2, h-7)
        # Keep the viewport still until the selection reaches its edge.
        if self.depth != len(self.stack):
            self.depth, self.first = len(self.stack), 0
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
        menu = self.stack[-1] if self.stack else None
        query = menu.query if menu else self.query
        if menu:
            index = menu.index
            rows = [Item(i, name, '›' if isinstance(op, list) else '') for i, (name, op) in enumerate(menu.visible)]
            title += '  /  Actions'
            put(2, 2, '← ' + clip(menu.caption, w-6), 'accent')
        else:
            rows, index = self.visible, self.index
        counter = f'{index+1} / {len(rows)}'
        if menu and width(title) > w-len(counter)-6:
            title = 'Actions'
        if width(title) + len(counter) + 16 <= w:
            title = 'lumen  /  ' + title
        put(0, 2, clip(title, w-len(counter)-6), 'title')
        put(0, w-2-len(counter), counter, 'muted')
        palette.rail(put, 1, w, age)
        prompt = query or ('Filter actions' if menu else 'Type to filter')
        while prompt and width(prompt) > w-6:
            prompt = prompt[1:]
        put(3 if menu else 2, 2, '❯ ' + prompt, 'accent' if query else 'muted')
        targets = self.marked_ids
        count = len(targets)
        if not menu:
            status = f'{count} marked' if self.marked else ''
            if count != len(self.marked):
                status += f' · {len(self.marked)-count} hidden'
            if getattr(view, 'pins', None):
                from console_pins import hint
                pinned = hint(view)
                combined = '   '.join(filter(None, (status, pinned)))
                if width(combined) <= w-4:
                    status = combined
            if status:
                put(3, 2, clip(status, w-4), 'accent')
        first = self.viewport(put, palette, h, w-2, index, len(rows))
        self.trail.draw(put, palette, 4+index-first if index >= 0 else None, age)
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
            tone = 'muted'
            if not menu and self.spec.title in ('Activity', 'Build queue', 'Jobs', 'Agents'):
                mark, tone = outcome(row.detail)
                if mark:
                    # Keep the outcome visible even when the row fits only a mark.
                    detail = mark + ' ' + row.detail if width(row.detail)+2 <= w//2-2 else mark
            prefix = '› ' if active else '  '
            if self.marked and not menu:
                prefix += '✓ ' if row.id in self.marked else '  '
            label = clip(row.label, w-5-width(prefix)-width(detail))
            put(y, 2, prefix + label, style)
            if query and menu:
                ink = style if active else palette.styles['accent']
                for start, end in highlights(label, query):
                    put(y, 4+width(label[:start]), label[start:end], ink | curses.A_UNDERLINE)
            if detail:
                put(y, w-3-width(detail), detail, style if active else tone)
        if not rows:
            put(4, 2, 'No matches' if query else 'No items', 'muted')
        palette.rail(put, h-3, w, age)
        if menu:
            hint = '↑↓ Move   Enter Choose   ← Back' if w >= 35 else '↑↓  Enter Pick  ←'
            detail = 'Esc Clear filter' if query else self.visible[self.index].detail
            if count and not query:
                detail = '  ·  '.join(f'@{target}' for target in targets[:3])
                if count > 3:
                    detail += f'  +{count-3}'
            if index >= 0 and width(rows[index].label) > w-7 and not query:
                detail = rows[index].label
            if not rows:
                hint = 'Backspace Edit'
        elif count and index >= 0:
            hint = 'Enter Actions  Esc Clear' if w >= 27 else 'Enter Actions  Esc'
            detail = 'Ctrl+Space Mark   Ctrl+A All   ↑↓ Move'
        elif index < 0:
            hint, detail = ('↑↓ Select' if rows else 'Type to filter'), 'Esc Back'
        else:
            actions = self.actions()
            label = actions[0][0] if actions else 'Unavailable'
            hint = '↑↓ Move   Enter ' + label + '   → Actions   Esc Back'
            detail = rows[index].detail or 'Page Up/Down   Home/End'
            if actions and isinstance(actions[0][1], Command) and width(detail) + 14 < w:
                detail += '   ·   Tab Edit'
            if self.spec.group and width(detail) + 25 <= w:
                detail += '   ·   Ctrl+Space Mark'
            if width(hint) > w-3:
                hint = 'Enter ' + label + '  → Actions'
        put(h-2, 1, clip(hint, w-3), 'accent')
        put(h-1, 1, clip(detail, w-3), 'muted')
        view.screen.move(h-2, 0)
        view.screen.refresh()
