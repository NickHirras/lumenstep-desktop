# SPDX-License-Identifier: GPL-2.0-or-later
"""Keyboard and pointer file explorer with local, single-use reviews."""
import curses
from datetime import datetime
import os
from pathlib import Path
import stat
import time

import console_activity
import console_cli
import console_explorer_ops as ops
import console_explorer_compare as inspect_files
from console_explorer_ops import open_document
import console_lists as lists
from console_art import glow
from console_attachments import previewable
from console_monitor import size
from console_rich import clip, width, wrap
from console_storage import file_parent

_BACK = ('\x1b', '\x03', '\x04')
_CHANGES = {'c': 'Copy', 'm': 'Move', 'n': 'Rename', 't': 'Trash'}
_FIELDS = {'Go': 'Go to folder', 'Copy': 'Copy to folder', 'Move': 'Move to folder',
           'Rename': 'New filename', 'Restore': 'Restore to folder', 'Filter': 'Filter names'}


def _name(item):
    return item.original.name if isinstance(item, ops.Trashed) else item.path.name


def _date(item):
    try:
        return datetime.fromtimestamp(item.modified_ns // 1_000_000_000).strftime('%Y-%m-%d %H:%M')
    except (OSError, OverflowError, ValueError):
        return 'Unknown date'


def _same_date_size(item, existing):
    return (stat.S_ISREG(existing.mode) and item.size == existing.size
            and item.modified_ns == existing.modified_ns)


class _Pane:
    def __init__(self, folder):
        self.folder = folder
        self.folder_id = None
        self.rows, self.cells = [], {}
        self.expanded, self.selected = set(), set()
        self.measurements = {}
        self.index = self.anchor = self.first = 0
        self.limited = False
        self.query = ''
        self.edge = 0

    def _load(self, folder, select=None, expected=None, query=''):
        if folder == ops._trash():
            rows, limited = ops.trash_listing()
            self.folder_id = None
        else:
            rows, limited, self.folder_id = ops.listing(folder, expected=expected, with_identity=True)
        if query:
            rows = [row for row in rows if query.casefold() in _name(row).casefold()]
        self.folder, self.rows, self.limited = folder, rows, limited
        self.expanded.clear()
        self.selected.clear()
        self.measurements.clear()
        self.cells.clear()
        self.first = 0
        self.query = query
        self.index = self.anchor = next((i for i, row in enumerate(rows) if row.path == select), 0)

    @property
    def current(self):
        return self.rows[self.index] if self.rows else None

    def _select(self, index, *, toggle=False, extend=False):
        self.index = index
        if extend:
            first, last = sorted((self.anchor, index))
            self.selected = {row for row in self.rows[first:last+1] if not row.folder}
        else:
            self.anchor = index
            if toggle:
                if not self.current.folder:
                    self.selected.symmetric_difference_update([self.current])
            else:
                self.selected.clear()

    def location(self):
        return self.folder, self.folder_id, self.current.path if self.current else None, self.query, self.first

    @classmethod
    def reopen(cls, location):
        folder, identity, selected, query, first = location
        pane = cls(folder)
        pane._load(folder, selected, identity, query)
        pane.first = min(first, pane.index)
        return pane

    def _items(self):
        if self.selected:
            return tuple(row for row in self.rows if row in self.selected)
        return (self.current,) if self.current else ()

    def _branch(self, expand):
        item = self.current
        if expand and item and item.folder:
            if item in self.expanded:
                if self.index+1 < len(self.rows) and self.rows[self.index+1].path.parent == item.path:
                    self._select(self.index+1)
                return
            rows, limited = ops.listing(item.path)
            if not rows:
                raise ValueError('No visible items')
            if len(self.rows) + len(rows) > ops.LIST_LIMIT:
                raise ValueError('Enter this folder to see its items.')
            self.limited |= limited
            self.expanded.add(item)
            self.rows[self.index+1:self.index+1] = rows
        elif item in self.expanded:
            self.rows = [row for row in self.rows if item.path not in row.path.parents]
            self.expanded.discard(item)
            self.expanded.intersection_update(self.rows)
        elif item and item.path.parent != self.folder:
            self._select(next(i for i, row in enumerate(self.rows) if row.path == item.path.parent))
        elif not expand:
            self._load(self.folder.parent, self.folder)
        self.selected.clear()
        self.anchor = self.index
        self.cells.clear()

    def _summary(self, item):
        if not item.folder:
            return size(item.size)
        if item not in self.measurements:
            return 'i  Calculate size'
        total, count, partial = self.measurements[item]
        return f'{size(total)} · {count} ' + ('file' if count == 1 else 'files') + (' · partial' if partial else '')

    def _indent(self, item):
        return 6 + min(4, len(item.path.parts) - len(self.folder.parts) - 1) * 2


class Explorer:
    def __init__(self, view, args, *, restore=None):
        args = list(args)
        if args[:1] == ['browse']:
            args = args[1:]
        if len(args) > 1:
            raise ValueError('Use /files browse [PATH].')
        self.private = view.private_desktop
        folder = (ops.location(args[0], Path.cwd()) if args else
                  Path(view.project_root or Path.home()))
        if not args and not ops.visible(folder):
            folder = Path.home()
        self.pane = _Pane(folder)
        self.saved = None
        self.page = 1
        self.close()
        if restore is None:
            self.refresh()
        elif self._allowed():
            active, other, self.right = restore
            self.pane = _Pane.reopen(active)
            self.other = _Pane.reopen(other) if other else None
            self.hidden = False
            self.next_tick = time.monotonic() + 1

    def collection(self):
        # Own the menu so privacy changes revoke it along with any review.
        return None

    def close(self):
        self.next_tick = None
        self.hidden = True
        self.pane = _Pane((self.saved or self.pane).folder)
        self.other = self.saved = None
        self.right = False
        self.history, self.redo = [], []
        self.buttons = {}
        self.regions = []
        self.note = ''
        self._cancel()

    def _cancel(self):
        self.review = self.menu = self.conflict = self.report = None
        self.history_mode = ''
        self.skip = set()
        self.each = None
        self.field = self.text = ''
        self.targets = ()
        self.confirm = False
        self.scroll = self.end = self.pos = 0
        self.buttons.clear()

    def _allowed(self):
        if not os.getenv('LUMEN_MCP_SESSION_TOKEN') and self.private() is True:
            return True
        self.close()
        self.next_tick = time.monotonic() + 1
        return False

    def refresh(self):
        if not self._allowed():
            return
        self.next_tick = time.monotonic() + 1
        if self.hidden:
            self.hidden = False
            try:
                self._load(self.folder)
            except ValueError as exc:
                self.note = str(exc)

    def location(self):
        if (self.field or self.review or self.menu or self.conflict or self.report or self.saved
                or self.selected or not self.pane.folder_id
                or self.other and (self.other.selected or not self.other.folder_id)):
            return
        return self.pane.location(), self.other.location() if self.other else None, self.right

    def _load(self, folder, select=None):
        self.pane._load(folder, select)
        self.buttons.clear()

    def _items(self):
        return self.pane._items()

    @property
    def folder(self):
        return self.pane.folder

    @property
    def rows(self):
        return self.pane.rows

    @property
    def current(self):
        return self.pane.current

    @property
    def selected(self):
        return self.pane.selected

    @property
    def index(self):
        return self.pane.index

    @index.setter
    def index(self, index):
        self.pane.index = index

    @property
    def first(self):
        return self.pane.first

    @property
    def query(self):
        return self.pane.query

    @property
    def limited(self):
        return self.pane.limited

    @property
    def expanded(self):
        return self.pane.expanded

    @property
    def measurements(self):
        return self.pane.measurements

    @property
    def identities(self):
        item = self.current
        return {('files', str(item.path)): item.identity} if item else {}

    def _menu(self):
        item = self.current
        actions = []
        if self.saved:
            if item:
                actions = [('Restore…  R', 'R'), ('Restore To…', 'm'), ('Info', 'i'), ('Toggle selection', 'x')]
            actions.append(('Leave Trash', 'T'))
        else:
            if item:
                actions = [('Open', 'o'), ('Reveal in Files', 'r'), ('Info', 'i')]
                if item.folder:
                    actions.append(('Collapse', curses.KEY_LEFT) if item in self.expanded else
                                   ('Expand', curses.KEY_RIGHT))
                else:
                    if previewable(item.path):
                        actions.append(('Quick Look', ' '))
                    actions.append(('Toggle selection', 'x'))
                    if item.path.name.lower().endswith(('.zip', '.tar', '.tar.gz', '.tar.xz', '.tar.bz2',
                                                       '.tgz', '.tbz2', '.txz')):
                        actions.append(('Browse archive  a', 'a'))
                if not any(row.folder for row in self._items()):
                    if self.other:
                        actions += [('Copy to other pane…  C', 'C'), ('Move to other pane…  M', 'M')]
                    rename = 'Batch rename…' if len(self.selected) > 1 else 'Rename…'
                    actions += [('Copy…', 'c'), ('Move…', 'm'), (rename, 'n'),
                                ('Move to Trash…', 't'), ('Compare files  =', '=')]
                actions.append(('Compress…  A', 'A'))
            actions.append(('Close other pane  p' if self.other else 'Open second pane  p', 'p'))
            if self.other:
                actions.append(('Switch panes  F6', ']'))
            actions += [('Find duplicates  d', 'd'), ('Browse Trash  T', 'T'),
                        ('Go to folder…', 'g'), ('Parent folders  b', 'b'), ('Up one folder', 'u')]
        for label, stack, key in [('Undo', self.history, 'z'), ('Redo', self.redo, 'Z')]:
            if stack:
                action, _, completed = stack[-1]
                actions.append((f'{label} {action} ({len(completed)})  {key}', key))
        actions += [('Filter…', '/'), ('Refresh', 'f')]
        label = f'{len(self.selected)} selected' if self.selected else (_name(item) if item else self.folder.name)
        spec = lists.Collection('Trash' if self.saved else 'Files', [lists.Item(0, label)], 0, lambda i: actions)
        self.menu = lists.Browser(spec)
        self.menu.key(curses.KEY_RIGHT)

    def _switch(self):
        if self.other and not self.saved:
            self.pane, self.other = self.other, self.pane
            self.right = not self.right
            self.buttons.clear()

    def _trash(self):
        self.regions.clear()
        if self.saved:
            self.pane, self.saved = self.saved, None
        else:
            pane = _Pane(ops._trash())
            pane._load(pane.folder)
            self.saved, self.pane = self.pane, pane
        self.buttons.clear()

    def _undo(self, redo):
        stack = self.redo if redo else self.history
        if not stack:
            raise ValueError('Nothing to redo.' if redo else 'Nothing to undo.')
        _, previous, completed = stack[-1]
        self.history_mode = 'Redo' if redo else 'Undo'
        try:
            self.review = ops.inverse(previous, completed)
        except ops.Collision:
            raise
        except ValueError:
            self.history_mode = ''
            raise
        self.buttons.clear()

    def _start(self, action):
        self.targets = self._items()
        if action in _CHANGES.values():
            if not self.targets or any(item.folder for item in self.targets):
                raise ValueError('Select files. Manage folders in Files.')
            if action == 'Trash':
                self.review = ops.prepare(action, self.targets)
                self.buttons.clear()
                return
        self.field = action
        self.text = ''
        if action == 'Rename':
            self.text = self.targets[0].path.name if len(self.targets) == 1 else 'File {n}{ext}'
        self.pos = len(self.text)
        self.buttons.clear()

    def paste(self, text):
        if (self.field and not (self.review or self.conflict)
                and text.isprintable() and len(self.text)+len(text) <= 1024):
            self.text = self.text[:self.pos] + text + self.text[self.pos:]
            self.pos += len(text)

    def _edit(self, key):
        if key in _BACK:
            self._cancel()
        elif key in lists.ENTER:
            if not self._allowed():
                return
            if self.field == 'Go':
                self._load(ops.location(self.text, self.folder))
                self._cancel()
            elif self.field == 'Filter':
                self.pane._load(self.folder, query=self.text)
                self._cancel()
            else:
                self.review = ops.prepare(self.field, self.targets, self.text)
                self.buttons.clear()
        elif key == '\x15':
            self.text, self.pos = '', 0
        elif key in (curses.KEY_BACKSPACE, '\b', '\x7f') and self.pos:
            self.pos -= 1
            self.text = self.text[:self.pos] + self.text[self.pos+1:]
        elif key == curses.KEY_DC:
            self.text = self.text[:self.pos] + self.text[self.pos+1:]
        elif key in (curses.KEY_HOME, curses.KEY_END, curses.KEY_LEFT, curses.KEY_RIGHT):
            self.pos = {curses.KEY_HOME: 0, curses.KEY_END: len(self.text),
                        curses.KEY_LEFT: max(0, self.pos-1), curses.KEY_RIGHT: min(len(self.text), self.pos+1)}[key]
        elif isinstance(key, str):
            self.paste(key)

    def _review_key(self, view, key):
        if key in (*_BACK, *lists.ENTER) or (key == ' ' and not self.confirm):
            self._cancel()
        elif key in ('\t', curses.KEY_BTAB):
            self.confirm = not self.confirm
        elif key == ' ' or key == 'apply':
            if not self._allowed():
                return
            self._commit(view)
        else:
            self._scroll(key)

    def _scroll(self, key):
        moves = {curses.KEY_UP: -1, curses.KEY_DOWN: 1, curses.KEY_NPAGE: self.page,
                 curses.KEY_PPAGE: -self.page, curses.KEY_HOME: -self.end, curses.KEY_END: self.end}
        self.scroll = min(self.end, max(0, self.scroll + moves.get(key, 0)))

    def _conflict_key(self, key):
        proposal = self.conflict
        if key in _BACK:
            self._cancel()
            return
        if key == '\x15' and self.field:
            self.conflict = None
            self.text, self.pos = '', 0
        elif key == 'e':
            self.each = 0
        elif key == curses.KEY_LEFT and self.each is not None:
            self.each = self.each-1 if self.each else None
        elif key in ('k', 's', *lists.ENTER):
            conflicts = proposal.conflicts if self.each is None else [proposal.conflicts[self.each]]
            for c in conflicts:
                if key == 's' or (key in lists.ENTER and _same_date_size(proposal.items[c.index], c.existing)):
                    self.skip.add(c.index)
                else:
                    self.skip.discard(c.index)
            if self.each is not None and self.each+1 < len(proposal.conflicts):
                self.each += 1
            else:
                self.review = ops.resolve(proposal, self.skip)
                self.conflict = None
                if not self.review:
                    self._cancel()
                    self.note = 'All files skipped. Nothing changed.'
        else:
            return self._scroll(key)
        self.scroll = 0
        self.buttons.clear()

    def _commit(self, view):
        review, mode = self.review, self.history_mode
        self._cancel()
        completed = []
        try:
            done = ops.apply(review, completed=completed)
            result = f'{review.action} complete · {done} ' + ('file' if done == 1 else 'files')
        except ValueError as exc:
            result = str(exc)
        if review.skipped:
            result += f' · {len(review.skipped)} skipped'
        if completed:
            action = review.action
            if mode:
                stack = self.history if mode == 'Undo' else self.redo
                action, previous, _ = stack.pop()
                # Reversing our own rename changes ctime. Refresh only exact
                # earlier results that just returned to the same path and inode.
                returned = {(item.path, item.identity[:2]): item for item in completed}
                fresh = {old: returned.get((old.path, old.identity[:2]), old) for old in previous.items}
                for i, (label, plan, results) in enumerate(stack):
                    stack[i] = label, plan, tuple(fresh.get(item, item) for item in results)
            else:
                self.redo.clear()
            target = self.redo if mode == 'Undo' else self.history
            target.append((action, review, tuple(completed)))
            del target[:-32]
            result += ' · Z Redo' if mode == 'Undo' else ' · z Undo'
            console_activity.record(view, ['_files', review.action], {})
        for pane in (self.pane, self.other, self.saved):
            if not pane:
                continue
            if pane != self.pane and pane.folder not in (review.destination, review.items[0].path.parent):
                continue
            focus = pane.current.path if pane.current else None
            if completed and completed[0].path.parent == pane.folder:
                focus = completed[0].path
            try:
                marks = pane.selected.copy() if pane is not self.pane else set()
                pane._load(pane.folder, focus, query=pane.query if pane is not self.pane else '')
                pane.selected = marks.intersection(pane.rows)
            except ValueError:
                pane.rows.clear()
                pane.selected.clear()
                pane.cells.clear()
                result += ' · Folder unavailable'
        self.note = result

    def _mouse(self):
        _, x, y, _, event = curses.getmouse()
        if event & (curses.BUTTON4_PRESSED | curses.BUTTON5_PRESSED):
            up = event & curses.BUTTON4_PRESSED
            if not (self.report or self.review or self.conflict or self.field):
                for offset, pane in self.regions:
                    if pane is self.other and offset <= x < offset+pane.edge and pane.rows:
                        pane._select(max(0, min(len(pane.rows)-1, pane.index+(-1 if up else 1))))
                        return
            return curses.KEY_UP if up else curses.KEY_DOWN
        if event & curses.BUTTON1_CLICKED and (x, y) in self.buttons:
            return self.buttons[x, y]
        if self.review or self.conflict or self.report:
            return
        if not event & (curses.BUTTON1_CLICKED | curses.BUTTON1_DOUBLE_CLICKED | curses.BUTTON3_CLICKED):
            return
        for offset, pane in self.regions:
            if offset <= x < offset+pane.edge and y in pane.cells:
                index = pane.cells[y]
                x -= offset
                break
        else:
            return
        if self.field:
            row = pane.rows[index]
            if self.field in ('Go', 'Copy', 'Move') and row.folder and event & curses.BUTTON1_CLICKED:
                self.text = str(row.path)
                self.pos = len(self.text)
            return
        if pane is self.other:
            self._switch()
        if event & curses.BUTTON3_CLICKED:
            if self.rows[index] in self.selected:
                self.pane.index = index
            else:
                self.pane._select(index)
            return '\t'
        toggle = bool(event & curses.BUTTON_CTRL) or 2 <= x <= 4
        self.pane._select(index, toggle=toggle, extend=bool(event & curses.BUTTON_SHIFT))
        if not toggle and event & curses.BUTTON1_DOUBLE_CLICKED:
            return 'o'
        if not toggle and self.current.folder and x == self.pane._indent(self.current):
            return curses.KEY_LEFT if self.current in self.expanded else curses.KEY_RIGHT

    def key(self, view, key):
        try:
            if self.hidden:
                return 'back' if key in _BACK else None
            if self.menu:
                key = self.menu.key(key)
                if key is None:
                    return
                self.menu = None
                if key == 'back':
                    return
            elif key == curses.KEY_MOUSE:
                key = self._mouse()
                if key is None:
                    return
            self.note = ''
            if self.report:
                if key in (*_BACK, *lists.ENTER, curses.KEY_LEFT):
                    self._cancel()
                else:
                    self._scroll(key)
                return
            if self.conflict:
                return self._conflict_key(key)
            if self.review:
                return self._review_key(view, key)
            if self.field:
                return self._edit(key)
            if key in _BACK:
                if self.selected:
                    self.selected.clear()
                elif self.query:
                    if self._allowed():
                        self._load(self.folder)
                elif self.saved:
                    self._trash()
                else:
                    return 'back'
                return
            moves = {curses.KEY_UP: -1, curses.KEY_DOWN: 1, curses.KEY_SR: -1, curses.KEY_SF: 1,
                     'j': 1, 'k': -1,
                     curses.KEY_PPAGE: -self.page, curses.KEY_NPAGE: self.page,
                     curses.KEY_HOME: -len(self.rows), curses.KEY_END: len(self.rows)}
            if key in moves and self.rows:
                index = min(len(self.rows)-1, max(0, self.index + moves[key]))
                if key in ('j', 'k'):
                    self.pane.index = index
                else:
                    self.pane._select(index, extend=key in (curses.KEY_SR, curses.KEY_SF))
                return
            if not self._allowed():
                return
            item = self.current
            if key in ('\t', curses.KEY_F10):
                self._menu()
            elif key == '/' or (not self.saved and key in ('g', '\x0c')):
                self._start('Filter' if key == '/' else 'Go')
            elif key in ('f', curses.KEY_F5):
                self._load(self.folder, item.path if item else None)
            elif key == 'T':
                self._trash()
            elif key in ('z', 'Z', '\x1a'):
                self._undo(key == 'Z')
            elif item and key in ('x', '\x00'):
                self.pane._select(self.index, toggle=True)
                if key == 'x':
                    self.pane.index = min(len(self.rows)-1, self.index+1)
            elif key == '\x01':
                self.pane.selected = {row for row in self.rows if not row.folder}
            elif self.saved:
                if key in ('u', curses.KEY_LEFT, curses.KEY_BACKSPACE, '\x7f'):
                    self._trash()
                elif item and key in (*lists.ENTER, 'o', 'R'):
                    self.review = ops.prepare('Restore', self._items())
                    self.buttons.clear()
                elif item and key == 'm':
                    self._start('Restore')
                elif item and key == curses.KEY_RIGHT:
                    self._menu()
                elif item and key in ('i', ' '):
                    self.report = 'Trash', [str(item.original), item.deleted, size(item.size)]
            elif isinstance(key, tuple):
                pane, path = key
                if pane is self.other:
                    self._switch()
                if path != self.folder:
                    self._load(path, self.folder)
            elif key == 'b':
                paths = list(self.folder.parents)
                if not paths:
                    return
                rows = [lists.Item(path, path.name or '/', str(path)) for path in paths]
                self.menu = lists.Browser(lists.Collection(
                    'Parent folders', rows, 0, lambda i: [('Go', (self.pane, paths[i]))]))
            elif key == 'p':
                self.regions.clear()
                if self.other:
                    self.other = None
                    self.right = False
                else:
                    pane = _Pane(self.folder)
                    if item and item.folder:
                        pane._load(item.path, expected=item.identity[:2])
                    else:
                        pane._load(self.folder)
                    self.other = pane
                self.buttons.clear()
            elif key in (']', curses.KEY_F6):
                self._switch()
            elif key == 'd':
                self.report = 'Duplicates', inspect_files.duplicates(self.rows, self.limited)
                self.buttons.clear()
            elif key == '=':
                items = self._items()
                if len(items) == 1 and self.other and self.other.current:
                    items += (self.other.current,)
                self.report = 'Compare', inspect_files.compare(items)
                self.buttons.clear()
            elif item and key in ('C', 'M') and self.other:
                self.review = ops.prepare('Copy' if key == 'C' else 'Move', self._items(),
                                          str(self.other.folder), expected_parent=self.other.folder_id)
                self.buttons.clear()
            elif item and key in ('a', 'A'):
                try:
                    import console_archives
                except ImportError:
                    raise ValueError('Archives are unavailable. Open the selection in Files.') from None
                console_archives.open_panel(view, self, 'browse' if key == 'a' else 'compress')
            elif key in ('u', curses.KEY_BACKSPACE, '\x7f'):
                self._load(self.folder.parent, self.folder)
            elif key == curses.KEY_LEFT:
                self.pane._branch(False)
            elif item:
                if key in (*_CHANGES, curses.KEY_F2, curses.KEY_DC):
                    self._start({curses.KEY_F2: 'Rename', curses.KEY_DC: 'Trash'}.get(key, _CHANGES.get(key)))
                elif key in (*lists.ENTER, 'o', ' ', 'r', 'i', curses.KEY_RIGHT):
                    with file_parent(item.path) as (fd, _):
                        item.check(fd)
                    if key == 'r':
                        console_cli.rpc(['files', str(item.path)])
                        self.note = 'Opening Files'
                    elif key == 'i' or (key == ' ' and item.folder):
                        if item.folder:
                            self.measurements[item] = ops.measure(item)
                        self.note = self.pane._summary(item) + ' · ' + _date(item) + ' · ' + stat.filemode(item.mode)
                    elif key == curses.KEY_RIGHT:
                        if item.folder:
                            self.pane._branch(True)
                        else:
                            self._menu()
                    elif item.folder:
                        self._load(item.path)
                    elif key == ' ':
                        if not previewable(item.path):
                            raise ValueError('No preview for this file. Press r to reveal it in Files.')
                        return 'preview', str(item.path)
                    else:
                        open_document(item.path, item.identity)
                        self.note = 'Opening document'
        except ops.Collision as exc:
            self.conflict = exc.proposal
            self.buttons.clear()
            self.note = str(exc)
        except (OSError, RuntimeError, ValueError) as exc:
            self.note = str(exc)

    def _buttons(self, put, y, w, entries, x=2):
        for text, key in entries:
            if x + width(text) > w-2:
                break
            put(y, x, text, 'accent')
            for column in range(x, x+width(text)):
                self.buttons[column, y] = key
            x += width(text) + 3

    def draw(self, view, put, h, w, age=None):
        self.buttons.clear()
        self.regions = []
        if self.menu:
            return self.menu.draw(view, put, h, w, age)
        if self.hidden:
            put(1, 2, clip('Files hidden · Check desktop access and sharing', w-4), 'warning')
            put(h-1, 2, 'Esc Back', 'accent')
            view.screen.refresh()
            return
        palette = view.palette
        title = 'lumen  /  Files' if w >= 44 else 'Files'
        count = (f'{len(self.selected)} selected' if self.selected else
                 f'{self.index+1 if self.rows else 0} / {len(self.rows)}' + ('+' if self.limited else ''))
        if self.saved:
            title = 'Trash'
        elif self.other:
            side = 'Right' if self.right else 'Left'
            title = title+' · '+side if w >= 38 else side
        put(0, 2, clip(title, w-5-len(count)), 'title')
        put(0, w-2-len(count), count, 'muted')
        palette.rail(put, 1, w, age)
        if self.report:
            self._document(put, h, w, *self.report)
            self._buttons(put, h-1, w, [('Esc Back', '\x1b'), ('↑', curses.KEY_UP), ('↓', curses.KEY_DOWN)])
        elif self.conflict:
            self._draw_conflict(put, h, w)
        elif self.review:
            self._draw_review(put, h, w, palette)
        else:
            self.page = h - (9 if self.field else 7)
            self.regions = [(0, self.pane)]
            if self.other and not self.saved and w >= 64:
                left, right = (self.other, self.pane) if self.right else (self.pane, self.other)
                self.regions = [(0, left), (w//2, right)]
                for y in range(2, self.page+4):
                    put(y, w//2-1, '│', 'rule')
            for offset, pane in self.regions:
                cells = w//2 if len(self.regions) == 2 else w
                def local(y, x, text, style):
                    put(y, x+offset, text, style)
                self._path(local, pane, offset, cells)
                self._draw_rows(local, h, cells, palette, age, pane)
            if self.field:
                self._draw_field(view, put, h, w)
            else:
                self._footer(put, h, w)
                x = next(offset for offset, pane in self.regions if pane is self.pane)
                view.screen.move(4+self.index-self.first if self.rows else 4, x+1)
        view.screen.refresh()

    def _path(self, put, pane, offset, cells):
        if self.saved:
            if not self.field:
                self._buttons(put, 2, cells, [('‹ Back to files', 'T')])
            return
        active = pane is self.pane
        if self.other:
            put(2, 1, '›' if active else ' ', 'accent')
        # Measure from the leaf so hits cover exactly the visible character cells.
        x = cells-4
        parts = []
        for path in (pane.folder, *pane.folder.parents):
            name = 'Home' if path == Path.home() else (path.name or '/')
            if width(name) > x:
                if not parts:
                    parts.append(('…'+clip(name[::-1], x-1)[::-1], path))
                elif x >= 1:
                    parts.append(('…', path))
                break
            parts.append((name, path))
            x -= width(name)+3
            if path == Path.home() or x <= 0:
                break
        x = 2
        for name, path in reversed(parts):
            put(2, x, name, 'accent' if active else 'muted')
            if not self.field:
                for col in range(x, x+width(name)):
                    self.buttons[offset+col, 2] = pane, path
            x += width(name)
            if path != pane.folder:
                put(2, x, ' › ', 'rule')
                x += 3

    def _footer(self, put, h, w):
        item = self.current
        buttons = [('Tab Actions', '\t')]
        if self.saved:
            buttons += [('R Restore', 'R'), ('m Restore To', 'm'), ('Esc Back', '\x1b')]
            hint = f'{item.deleted} · {item.original}' if item else 'Esc Back'
        else:
            buttons += [('F6 Switch', ']'), ('C Copy', 'C'), ('M Move', 'M')] if self.other else [('p Panes', 'p')]
            if item and item.folder:
                buttons.append(('Space Size', ' '))
            elif item:
                if previewable(item.path):
                    buttons.append(('Space Preview', ' '))
                buttons.append(('x Select', 'x'))
            buttons += [('/ Filter', '/'), ('g Go', 'g'), ('T Trash', 'T'), ('Esc Back', '\x1b')]
            hint = 'Enter Open   i Info   f Refresh   Ctrl+A Select files'
            if item and item.folder:
                right = 'First child' if item in self.expanded else 'Expand'
                hint = f'Enter Open   → {right}   f Refresh   Ctrl+A Select files'
            if self.selected:
                hint = 'c Copy   m Move   n Rename   t Trash   j/k Focus   Esc Clear'
            if self.other:
                hint = 'F6 Switch   C Copy   M Move   = Compare   p Close other pane'
        if w < 32:
            buttons[0] = ('Tab Menu', '\t')
        self._buttons(put, h-1, w, buttons)
        put(h-2, 2, clip(self.note or hint, w-4), 'warning' if self.note else 'muted')

    def _draw_rows(self, put, h, w, palette, age, pane):
        pane.cells.clear()
        pane.edge = w - min(38, w//3) if w >= 80 and h >= 15 and not (self.other or self.saved) else w-1
        pane.first = min(max(pane.first, pane.index-self.page+1), pane.index, max(0, len(pane.rows)-self.page))
        header = 'Name' if not pane.query else 'Filter · ' + pane.query
        put(3, 6, clip(header, pane.edge-18), 'muted')
        if pane.edge >= 44:
            put(3, pane.edge-12, '      Size', 'muted')
        if not pane.rows:
            put(4, 2, 'No matches' if pane.query else 'No visible items', 'muted')
            return
        for y, item in enumerate(pane.rows[pane.first:pane.first+self.page], 4):
            index = pane.first + y-4
            pane.cells[y] = index
            active = index == pane.index and pane is self.pane
            if index == pane.index and not active:
                put(y, 1, '›', 'muted')
            style = palette.selection(glow(age, .35)) if active else ('accent' if item.folder else 'text')
            if active:
                put(y, 1, '▌', palette.ink(.3, glow(age, .2)))
                put(y, 2, ' '*(pane.edge-3), style)
            if not item.folder:
                put(y, 2, '[✓]' if item in pane.selected else '[ ]', style)
            x = pane._indent(item)
            if x > 6:
                following = pane.rows[index+1] if index+1 < len(pane.rows) else None
                branch = '├─' if following and item.path.parent in following.path.parents else '└─'
                put(y, x-2, branch, style if active else 'rule')
            marker = ('▾ ' if item in pane.expanded else '▸ ') if item.folder else '  '
            label = marker + _name(item) + ('/' if item.folder else '')
            put(y, x, clip(label, pane.edge-x-(13 if pane.edge >= 44 else 2)), style)
            if pane.edge >= 44 and (not item.folder or item in pane.measurements):
                value = pane._summary(item).split(' · ')[0]
                if item.folder and pane.measurements[item][2]:
                    value = '≥' + value
                put(y, pane.edge-2-width(value), value, style if active else 'muted')
        if pane.edge < w-1 and not self.saved:
            item = pane.current
            for y in range(3, self.page+4):
                put(y, pane.edge, '│', 'rule')
            x = pane.edge+3
            lines = [('Folder' if item.folder else 'File', 'accent'), (item.path.name, 'title'),
                     ('', 'text'), (pane._summary(item), 'text'), (_date(item), 'muted'),
                     (stat.filemode(item.mode), 'muted')]
            for y, (text, style) in enumerate(lines, 3):
                put(y, x, clip(text, w-x-2), style)
            if self.page >= 9 and not self.field:
                actions = [('Open', 'o'), ('Reveal in Files', 'r')]
                if item.folder:
                    actions.append(('Calculate size', 'i'))
                elif previewable(item.path):
                    actions.append(('Quick Look', ' '))
                for y, (label, key) in enumerate(actions, 10):
                    self._buttons(put, y, w, [(label, key)], x)

    def _draw_field(self, view, put, h, w):
        prompt = _FIELDS[self.field]
        if self.field == 'Rename' and len(self.targets) > 1:
            prompt = '{n}  {name}  {ext}   ·   Number, original stem and extension'
        put(h-5, 2, clip(self.note or prompt, w-4), 'warning' if self.note else 'title')
        left = self.text[:self.pos]
        while width(left) > w-7:
            left = left[1:]
        put(h-4, 2, '❯', 'accent')
        put(h-4, 4, clip(left+self.text[self.pos:], w-6), 'text')
        self._buttons(put, h-2, w, [('Cancel', '\x1b'), ('Go' if self.field in ('Go', 'Filter') else 'Review', '\n')])
        put(h-1, 2, clip('Ctrl+U Clear   Enter Continue   Esc Cancel', w-4), 'muted')
        view.screen.move(h-4, 4+width(left))

    def _draw_review(self, put, h, w, palette):
        review = self.review
        label = 'Move to Trash' if review.action == 'Trash' else review.action
        if self.history_mode:
            label = f'{self.history_mode} · {label}'
        count = len(review.items)
        source = 'Trash' if review.action == 'Restore' else review.items[0].path.parent
        dest = 'Trash' if review.action == 'Trash' else review.destination
        lines = [f'From  {source}', f'To    {dest}', '']
        for item, name in zip(review.items, review.names):
            before = str(item.original) if isinstance(item, ops.Trashed) else item.path.name
            if name != before:
                before += '  →  ' + name
            lines.append(before + '  ·  ' + size(item.size))
        lines.extend('Skip  ' + _name(item) for item in review.skipped)
        lines.append('Restore with T Trash.' if review.action == 'Trash' else 'No destination file will be replaced.')
        self._document(put, h, w, f'{label} · {count} ' + ('file' if count == 1 else 'files'), lines)
        hint = 'Tab + Space to apply' if w < 52 else 'Tab then Space to apply · Enter cancels'
        if self.end:
            hint = '↑↓ Scroll   ' + hint if w >= 56 else '↑↓   Tab + Space'
        put(h-3, 2, clip(hint, w-4), 'muted')
        for x, label, key, active in [(2, 'Cancel', '\x1b', not self.confirm),
                                      (w-2-len(review.action), review.action, 'apply', self.confirm)]:
            put(h-1, x, label, palette.selection(0) if active else 'accent')
            for column in range(x, x+len(label)):
                self.buttons[column, h-1] = key

    def _document(self, put, h, w, title, lines):
        put(2, 2, clip(title, w-4), 'title')
        rows = [part for line in lines for part in wrap(line, w-4, preserve=True)]
        self.page = h-7
        self.end = max(0, len(rows)-self.page)
        self.scroll = min(self.scroll, self.end)
        for y, row in enumerate(rows[self.scroll:self.scroll+self.page], 3):
            style = 'text'
            if title == 'Compare' and row.startswith(('+', '-', '@@')):
                style = 'warning' if row.startswith('-') else 'accent'
            elif row.startswith('Group ') or '  →  ' in row:
                style = 'accent'
            put(y, 2, row, style)
        if self.end and not self.review:
            put(h-3, 2, clip(f'↑↓ Scroll   {self.scroll+1}–{self.scroll+self.page} / {len(rows)}', w-4), 'muted')

    def _draw_conflict(self, put, h, w):
        review = self.conflict
        total = len(review.conflicts)
        title = f'{total} of {len(review.items)} names in use'
        conflicts = review.conflicts
        if self.each is not None:
            title = f'Name {self.each+1} of {total} in use'
            conflicts = [conflicts[self.each]]
        lines = []
        for c in conflicts:
            item = review.items[c.index]
            for label, entry in [('From', item), ('Here', c.existing)]:
                path = entry.original if isinstance(entry, ops.Trashed) else entry.path
                kind = 'File' if stat.S_ISREG(entry.mode) else ('Folder' if entry.folder else 'Other')
                lines += [f'{label}  {path}', f'{kind} · {size(entry.size)} · {_date(entry)}']
            lines.append('Keep Both  →  ' + c.alternative)
            lines.append('Same size and date · Enter skips' if _same_date_size(item, c.existing)
                         else 'Enter keeps both')
            lines.append('')
        self._document(put, h, w, title, lines)
        actions = [('k Keep Both', 'k'), ('s Skip', 's')]
        self._buttons(put, h-2, w, actions)
        actions = [('Esc Cancel', '\x1b')]
        if self.each is not None:
            actions.insert(0, ('← Back', curses.KEY_LEFT))
        elif total > 1:
            actions.insert(0, ('e Each', 'e'))
        self._buttons(put, h-1, w, actions)
