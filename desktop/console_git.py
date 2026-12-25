# SPDX-License-Identifier: GPL-2.0-or-later
"""Interactive local Git browser and review panels for /dev."""
import curses
import os
import re
from dataclasses import dataclass
from itertools import zip_longest
from pathlib import Path

from console_cli import clean
from console_git_repo import Repo, hunks
from console_lists import BACK, ENTER, Collection, Item
from console_rich import clip, width, wrap


def _visible(line):
    return ''.join(c if c.isprintable() else repr(c)[1:-1] for c in line)


def _diff_rows(text, cells, split):
    """Keep unified headers. Pair contiguous removals and additions by row."""
    side = (cells-3)//2
    old, new = [], []
    inside = False
    for line in [*text.removesuffix('\n').split('\n'), None]:
        if split and inside and line and line[0] in '+-':
            (old if line[0] == '-' else new).append(_visible(line))
            continue
        for left, right in zip_longest(old, new, fillvalue=''):
            for a, b in zip_longest(wrap(left, side, True), wrap(right, side, True), fillvalue=''):
                yield a, 'error', b, 'good'
        old.clear()
        new.clear()
        if line is None:
            break
        if split and not inside:
            line = re.sub(r'^index ([0-9a-f]{10})[0-9a-f]+\.\.([0-9a-f]{10})[0-9a-f]+', r'index \1..\2', line)
            if line.startswith(('--- ', '+++ ')):
                line = line.removesuffix('\t')
        line = _visible(line)
        if line.startswith('diff --git '):
            inside = False
        if line.startswith('@@ '):
            inside = True
        if split and inside and line.startswith(' '):
            for part in wrap(line, side, True):
                yield part, 'muted', part, 'muted'
            continue
        style = ('accent' if line.startswith(('@@ ', 'diff --git ')) else
                 'good' if line.startswith('+') else 'error' if line.startswith('-') else 'text')
        for part in wrap(line, cells, True):
            yield part, style, None, None


@dataclass
class Page:
    mode: str
    title: str
    items: list | None = None
    text: str = ''
    data: object = None
    index: int = 0
    scroll: int = 0
    field: str = ''
    caret: int = 0


class Git:
    next_tick = None

    def __init__(self, view, args):
        self.view = view
        self.repo = Repo(view.project_root or os.getenv('LUMEN_SOURCE') or Path.cwd())
        self.stack = []
        self.points = {}
        self.note = ''
        self.page_size = 1
        self.last = 0
        self._open(self._status())
        if not args or list(args) == ['status']:
            return
        if len(args) == 2 and args[0] == 'diff':
            self.index = next((i for i, row in enumerate(self.page.items) if row.id[1] == args[1]), -1)
            if self.index < 0:
                raise ValueError('Choose a changed file from /dev git.')
            self._select()
        elif len(args) == 1 and args[0] in ('branches', 'log', 'commit', 'worktrees'):
            self._navigate(args[0])
        else:
            raise ValueError('Use /dev git [status | branches | log | diff PATH | commit | worktrees].')

    @property
    def mode(self):
        return self.page.mode

    @property
    def index(self):
        return self.page.index

    @index.setter
    def index(self, value):
        self.page.index = value

    def close(self):
        self.stack.clear()

    def refresh(self):
        # No polling or changing a review while the user is reading it.
        pass

    def _open(self, page):
        if hasattr(self, 'page'):
            self.stack.append(self.page)
        self.page = page
        self._reset()

    def _reset(self):
        self.ready = False
        self.layout = None
        self.points.clear()
        self.last = 0

    def _status(self):
        rows = [Item(target, clean(target[1]), target[0]) for target in self.repo.changes()]
        branch, head = self.repo.revision()
        self.branch = branch or 'Detached'
        self.head = head
        return Page('status', 'Changes', rows, index=0 if rows else -1)

    def _list(self, mode, data=None):
        if mode == 'status':
            return self._status()
        if mode == 'branches':
            rows = [Item((branch, oid), ('* ' if branch == self.branch else '  ')+clean(branch), oid[:10])
                    for branch, oid in self.repo.branches()]
            title = 'Branches'
        elif mode == 'log':
            name, head, offset = data or (self.branch, self.head, 0)
            data = name, head, offset
            title = 'History · '+clean(name)
            rows = [Item(oid, oid[:9]+'  '+clean(subject), date+'  '+clean(author))
                    for oid, date, author, subject in self.repo.log(head, offset)]
        else:
            title = 'Worktrees'
            rows = [Item(tree, clean(tree.path),
                         ('Locked · ' if tree.locked else 'Missing · ' if tree.prunable else '') +
                         (clean(tree.branch) or 'Detached')) for tree in self.repo.worktrees()]
        return Page(mode, title, rows, data=data, index=0 if rows else -1)

    def _navigate(self, mode):
        if mode == 'commit':
            snap = self.repo.snapshot()
            self._open(Page('commit', 'Prepare commit', text=snap.patch, data=snap))
        else:
            self._open(self._list(mode))

    def _reload(self):
        old = self.page
        data = old.data
        if old.mode == 'log':
            name, head, offset = data
            if name != 'Detached':
                head = dict(self.repo.branches()).get(name, '')
            data = name, head, offset
        page = self._list(old.mode, data)
        if old.index < 0 and old.items:
            page.index = -1
        elif old.items:
            target = old.items[old.index].id
            page.index = next((i for i, row in enumerate(page.items) if row.id == target), -1)
        self.page = page
        self._reset()

    def collection(self):
        p = self.page
        if p.items is None:
            return
        actions = {
            'status': [('Diff', '\n'), ('Branches', 'b'), ('History', 'l'), ('Prepare commit', 'c'), ('Worktrees', 'w')],
            'branches': [('History', '\n')],
            'log': [('Show commit', '\n')],
            'worktrees': [('Inspect', '\n'), ('New worktree', 'a')],
        }[p.mode]
        return Collection('Git · '+p.title, p.items, self.index,
                          lambda i: actions + [('Refresh', 'r')], 'blcwr' if p.mode == 'status' else 'rapn')

    def _select(self):
        p = self.page
        if self.index < 0:
            return
        target = p.items[self.index].id
        if p.mode == 'status':
            snap = self.repo.snapshot(target)
            self._open(Page('diff', target[0]+' · '+target[1], text=snap.patch, data=(target, snap)))
        elif p.mode == 'branches':
            self._open(self._list('log', (*target, 0)))
        elif p.mode == 'log':
            self._open(Page('show', 'Commit '+target[:10], text=self.repo.show(target)))
        elif p.mode == 'worktrees':
            text = '\n'.join([clean(target.path), clean(target.branch) or 'Detached', target.head,
                              'Main worktree' if not self.index else 'Linked worktree',
                              'Locked · '+target.reason if target.locked else 'Unlocked'])
            self._open(Page('tree', 'Worktree', text=text, data=target))

    def _review(self, label, action, details, *data):
        text = f'{label}\n{self.repo.root}\n\n{details}'
        self._open(Page('review', label, text=text, data=(action, data)))

    def _stage(self, partial):
        target, snap = self.page.data
        verb = 'Unstage' if target[0] == 'Staged' else 'Stage'
        idx = self.index if partial else None
        patch = hunks(snap.patch)[idx] if partial else snap.patch
        label = verb + (f' hunk {idx+1}' if partial else ' file')
        detail = f'{snap.branch or "Detached"} · {target[1]}\nOnly the index changes.\n'
        if verb == 'Unstage':
            detail += 'Reverses this patch. Staged-only edits may be lost.\n'
        self._review(label, 'stage', detail+'\n'+patch, target, snap, idx)

    def _confirm(self):
        action, data = self.page.data
        self.ready = False
        root = Path(self.view.project_root or Path.cwd()).expanduser().resolve(strict=True)
        if root != self.repo.root:
            raise ValueError('Project changed. Open Git again.')
        if action == 'draft':
            snap, prompt = data
            if self.repo.snapshot() != snap or self.repo.draft(snap) != prompt:
                raise ValueError('Index changed. Review again.')
            return 'chat', prompt
        if action == 'stage':
            self.repo.stage(*data)
            result = 'Index updated'
        elif action == 'commit':
            oid = self.repo.commit(*data)
            result = 'Committed '+oid[:10]
        elif action == 'add':
            self.repo.add(*data)
            result = 'Created worktree'
        elif action == 'lock':
            self.repo.lock(*data)
            result = 'Unlocked worktree' if data[0].locked else 'Locked worktree'
        else:
            raise ValueError('Unknown Git action.')
        while self.page.items is None:
            self.page = self.stack.pop()
        self._reset()
        self._reload()
        self.note = result

    def _input(self, key):
        p = self.page
        if key in ENTER:
            value = p.field.strip()
            if not value:
                raise ValueError('Enter a name.' if p.mode == 'new' else 'Enter a subject.')
            if p.mode == 'new':
                destination = self.repo.destination(value)
                path, branch, head, _ = destination
                self._review('Add worktree', 'add', f'New branch  {value}\nFolder  {path}\nFrom  {branch}\n{head}',
                             value, destination)
            else:
                author = self.repo.author()
                snap = p.data
                text = (f'Branch  {snap.branch or "Detached"}\n{author[0]} <{author[1]}>\n'
                        f'Local only · no hooks or signing\n\n{value}\n\n{snap.patch}')
                self._review('Commit staged changes', 'commit', text, snap, author, value)
        elif key in ('\x7f', '\b', curses.KEY_BACKSPACE) and p.caret:
            p.field = p.field[:p.caret-1]+p.field[p.caret:]
            p.caret -= 1
        elif key == curses.KEY_DC:
            p.field = p.field[:p.caret]+p.field[p.caret+1:]
        elif key == '\x15':
            p.field, p.caret = '', 0
        elif key in (curses.KEY_HOME, curses.KEY_END, curses.KEY_LEFT, curses.KEY_RIGHT):
            p.caret = {curses.KEY_HOME: 0, curses.KEY_END: len(p.field),
                       curses.KEY_LEFT: max(0, p.caret-1), curses.KEY_RIGHT: min(len(p.field), p.caret+1)}[key]
        elif isinstance(key, str) and key.isprintable():
            self.paste(key)

    def paste(self, text):
        if self.mode in ('new', 'subject'):
            p = self.page
            if len(p.field)+len(text) > (80 if self.mode == 'new' else 512):
                self.note = 'Too long. Shorten the text.'
                return
            p.field = p.field[:p.caret]+clean(text)+p.field[p.caret:]
            p.caret += len(text)

    def key(self, view, key):
        self.note = ''
        try:
            return self._key(key)
        except (OSError, ValueError, RuntimeError) as exc:
            self.note = clean(exc)

    def _key(self, key):
        p = self.page
        editing = p.mode in ('subject', 'new')
        if key in BACK and not (editing and key == curses.KEY_LEFT):
            if not self.stack:
                return 'back'
            self.page = self.stack.pop()
            self._reset()
            return
        if editing:
            return self._input(key)
        if key == curses.KEY_MOUSE:
            _, _, y, _, button = curses.getmouse()
            if y in self.points:
                if button & (curses.BUTTON1_CLICKED | curses.BUTTON1_DOUBLE_CLICKED | curses.BUTTON3_CLICKED):
                    self.index = self.points[y]
                    if button & curses.BUTTON3_CLICKED:
                        return 'actions'
                    if button & curses.BUTTON1_DOUBLE_CLICKED:
                        self._select()
                    return
            if button & (curses.BUTTON4_PRESSED | curses.BUTTON5_PRESSED):
                key = curses.KEY_UP if button & curses.BUTTON4_PRESSED else curses.KEY_DOWN
        pos = self.index if p.items is not None else p.scroll
        last = len(p.items)-1 if p.items is not None else self.last
        moves = {curses.KEY_UP: pos-1, curses.KEY_DOWN: pos+1, curses.KEY_HOME: 0,
                 curses.KEY_END: last, curses.KEY_NPAGE: pos+self.page_size, curses.KEY_PPAGE: pos-self.page_size}
        if key in moves:
            value = min(last, max(0, moves[key]))
            if p.items is not None:
                self.index = value
            else:
                p.scroll = value
                self.ready = False
            return
        if p.items is not None:
            if key in ENTER:
                self._select()
            elif key == 'r':
                self._reload()
            elif p.mode == 'status' and key in ('b', 'l', 'w', 'c'):
                self._navigate({'b': 'branches', 'l': 'log', 'w': 'worktrees', 'c': 'commit'}[key])
            elif p.mode == 'log' and key in ('p', 'n'):
                name, head, offset = p.data
                page = self._list('log', (name, head, max(0, offset+(-100 if key == 'p' else 100))))
                if page.items:
                    self.page = page
                    self._reset()
            elif p.mode == 'worktrees' and key == 'a':
                self._open(Page('new', 'New branch and worktree'))
        elif p.mode == 'diff':
            chunks = hunks(p.text)
            if key in ('p', 'n') and chunks:
                self.index = (self.index+(1 if key == 'n' else -1)) % len(chunks)
                p.scroll = self.starts[self.index] if self.layout else 0
            elif key == 's' or (key == 'h' and chunks):
                self._stage(key == 'h')
        elif p.mode == 'tree' and key == 'k' and self.stack[-1].index > 0:
            label = 'Unlock worktree' if p.data.locked else 'Lock worktree'
            effect = 'Allows Git to prune the entry.' if p.data.locked else 'Protects the entry from pruning.'
            self._review(label, 'lock', p.text+'\n'+effect, p.data, self.repo.linked(p.data))
        elif p.mode == 'commit':
            if key == 'm':
                self._open(Page('subject', 'Commit subject', data=p.data))
            elif key == 'a':
                prompt = self.repo.draft(p.data)
                self._review('Assistant draft', 'draft', 'Open in a new chat. Nothing sent yet.\n\n'+prompt,
                             p.data, prompt)
        elif p.mode == 'review' and key == 'y' and self.ready:
            return self._confirm()

    def _draw_list(self, view, put, w):
        p = self.page
        p.scroll = max(0, min(self.index, max(self.index+1-self.page_size, p.scroll)))
        for y, i in enumerate(range(p.scroll, min(len(p.items), p.scroll+self.page_size)), 3):
            self.points[y] = i
            item = p.items[i]
            selected = i == self.index
            style = view.palette.selection(0) if selected else 'text'
            if selected:
                put(y, 1, ' '*(w-3), style)
            label = ('› ' if selected else '  ')+item.label
            detail = clip(item.detail, w//3)
            if w < 45 and p.mode == 'status':
                label, detail = label[:2]+item.detail[0]+' '+label[2:], ''
            elif w < 45:
                detail = ''
            put(y, 1, clip(label, w-width(detail)-5), style)
            if detail:
                put(y, w-width(detail)-3, detail, style if selected else 'muted')
        if not p.items:
            put(3, 2, 'Working tree clean' if p.mode == 'status' else 'No items', 'muted')
        if p.mode == 'status':
            if w >= 80:
                return 'Enter Diff  b Branches  l History  c Commit  w Worktrees  r Refresh  Esc Back'
            if w >= 50:
                return 'Enter Diff  → Actions  / Filter  Esc Back'
            return 'Enter Diff  w Trees'
        if w < 45:
            return {'worktrees': 'Enter Inspect  a Add', 'log': 'Enter Show  n/p Pages',
                    'branches': 'Enter History  Esc'}[p.mode]
        if p.mode == 'worktrees':
            return 'Enter Inspect  a Add  r Refresh  Esc Back'
        if p.mode == 'log':
            return 'Enter Show  n Older  p Newer  Esc Back'
        return 'Enter History  r Refresh  Esc Back'

    def _draw_text(self, put, w):
        p = self.page
        split = p.mode in ('diff', 'commit', 'show') and w >= 76
        if self.layout != w:
            self.layout = w
            self.rows = list(_diff_rows(p.text, w-4, split))
            self.has_hunks = p.mode == 'diff' and bool(hunks(p.text))
            self.starts = [i for i, (line, style, _, _) in enumerate(self.rows)
                           if style == 'accent' and line.startswith('@@ ')]
        self.last = max(0, len(self.rows)-self.page_size)
        p.scroll = min(p.scroll, self.last)
        for i, (line, style, other, right) in enumerate(self.rows[p.scroll:p.scroll+self.page_size], p.scroll):
            y = 3+i-p.scroll
            if self.has_hunks and i == self.starts[self.index]:
                put(y, 0, '›', 'accent')
            put(y, 2, line, style)
            if other is not None:
                put(y, (w-1)//2, '│', 'rule')
                put(y, (w-1)//2+2, other, right)
        if p.mode == 'review':
            self.ready = p.scroll == self.last
            if not self.ready:
                return 'PgDn More  Esc Cancel'
            return 'y Draft  Esc Cancel' if p.data[0] == 'draft' else 'y Confirm  Esc Cancel'
        if p.mode == 'diff':
            verb = 'Unstage' if p.data[0][0] == 'Staged' else 'Stage'
            if self.has_hunks:
                return f's {verb} file  h Hunk  n/p Select hunk  Esc Back' if w >= 54 else 's File  h Hunk  n/p'
            return f's {verb} file  Esc Back'
        if p.mode == 'commit':
            return 'm Message  a Assistant draft  Esc Back' if w >= 42 else 'm Message  a Draft'
        if p.mode == 'tree' and self.stack[-1].index > 0:
            return ('k Unlock' if p.data.locked else 'k Lock')+'  Esc Back'
        return '↑↓ Scroll  Esc Back'

    def draw(self, view, put, h, w, age=None):
        p = self.page
        self.page_size = max(1, h-6)
        self.points.clear()
        title = ('lumen  /  Git  /  ' if w >= 50 else 'Git · ')+p.title
        put(0, 2, clip(title, w-4), 'title')
        view.palette.rail(put, 1, w, age)
        label = f'{self.branch}  ·  {self.repo.root}'
        detail = '↑↓ Move  → Actions  / Filter  Esc Back'
        if p.items is not None:
            hint = self._draw_list(view, put, w)
            if p.mode == 'status':
                staged = sum(item.id[0] == 'Staged' for item in p.items)
                label = f'{self.branch}  ·  {staged} staged  ·  {self.repo.root}'
                if w < 80:
                    detail = 'b Branches  l Log  c Commit  w Trees  r Refresh' if w >= 50 else 'b Refs l Log c Commit'
            elif p.mode == 'log':
                label = f'{p.data[2]+1}–{p.data[2]+len(p.items)}  ·  {p.data[1][:10]}' if p.items else 'No commits'
        elif p.mode in ('new', 'subject'):
            hint = 'Enter Review  Esc Back' if w >= 25 else 'Enter Review  Esc'
            detail = '←→ Edit  Ctrl+U Clear'
            label = 'Branch name' if p.mode == 'new' else 'Commit subject'
            lines = list(wrap(p.field[:p.caret]+'▏'+p.field[p.caret:], w-4, True))
            first = max(0, next(i for i, line in enumerate(lines) if '▏' in line)-self.page_size+1)
            for y, line in enumerate(lines[first:first+self.page_size], 3):
                put(y, 2, line, 'text')
        else:
            hint = self._draw_text(put, w)
            detail = f'{min(p.scroll+self.page_size, len(self.rows))} / {len(self.rows)}  ·  ↑↓ Scroll'
            if self.has_hunks:
                target = p.data[0]
                source = 'HEAD  →  Index' if target[0] == 'Staged' else 'Index  →  Working tree'
                label = f'Hunk {self.index+1}/{len(self.starts)}  ·  {source}'
            if p.mode == 'review':
                label = 'Review before confirming' if self.ready else 'Read to the end'
        put(2, 2, clip(clean(label), w-4), 'accent')
        put(h-3, 1, clip(self.note or detail, w-3), 'warning' if self.note else 'muted')
        view.palette.rail(put, h-2, w, age, reviewing=p.mode == 'review')
        put(h-1, 1, clip(hint, w-3), 'accent')
        view.screen.move(h-1, 0)
        view.screen.refresh()
