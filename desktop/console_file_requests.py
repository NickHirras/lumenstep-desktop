# SPDX-License-Identifier: GPL-2.0-or-later
"""Short-lived file selections for local requests. Never repeat a search on approval."""
from dataclasses import dataclass, replace
from datetime import date, timedelta
import os
import re
import time

from console_archives import Archives, check_private
import console_archives_ops as archives
from console_attachments import file_identity
import console_explorer_ops as ops
import console_lists as lists
from console_monitor import size
from console_storage import file_parent

_FIND = re.compile(r'(?:find|show)(?: me)? (?:my )?screen ?shots (?:from )?last week', re.I)
_MOVE = re.compile(r'move (?:them|those|these) (?:into|to) (?:a )?new folder (?:called|named) (.+)', re.I)
_COMPRESS = re.compile(r'(?:compress|zip) (that folder|the folder|it|them)', re.I)
_SCREENSHOT = re.compile(r'screen ?shot.*\.(?:png|jpe?g|webp)', re.I)
_STALE = 'Selection changed or expired. Find the screenshots again.'


@dataclass(frozen=True)
class Selection:
    items: tuple
    expires: float
    folder: ops.Entry | None = None


def _screenshots():
    from capture import default_pictures_dir
    folder = default_pictures_dir()
    archives._visible(folder)
    today = date.today()
    end = today - timedelta(days=today.weekday())
    start = end - timedelta(days=7)
    rows, limited = ops.listing(folder)
    if limited:
        raise ValueError('Too many items to search all of Pictures. Choose the files in /files.')
    results = []
    for row in rows:
        if row.folder or not _SCREENSHOT.fullmatch(row.path.name):
            continue
        try:
            modified = date.fromtimestamp(row.modified_ns // 1_000_000_000)
            archives._visible(row.path)
        except (ValueError, OSError, OverflowError):
            continue
        if start <= modified < end:
            results.append(row)
            if len(results) > ops.BATCH_LIMIT:
                raise ValueError('More than 64 screenshots matched. Select a smaller group in /files.')
    if not results:
        raise ValueError('No screenshots from last week in Pictures. Try /files.')
    return tuple(results)


def _moved(review, completed):
    if len(completed) != len(review.items):
        raise ValueError(_STALE)
    for item, new in zip(review.items, completed):
        if (new.path != review.destination/item.path.name or new.identity[:2] != item.identity[:2]
                or (new.size, new.mode, new.modified_ns) != (item.size, item.mode, item.modified_ns)):
            raise ValueError(_STALE)
    with file_parent(review.destination/'entry') as (fd, _):
        info = os.fstat(fd)
        for new in completed:
            new.check(fd)
    folder = ops.Entry(review.destination, file_identity(info), info.st_mode, info.st_size, info.st_mtime_ns)
    return Selection(tuple(completed), time.monotonic()+300, folder)


class FileRequest(Archives):
    def __init__(self, view, selection):
        super().__init__(view)
        self.selection = selection
        self.expires = selection.expires

    def close(self):
        self.selection = None
        self.items = ()
        super().close()

    def _check(self):
        super()._check()
        if self.view.file_context is not self.selection:
            raise ValueError(_STALE)

    def results(self, items):
        self.items = items
        self._update()

    def _update(self):
        chosen = self.selection.items
        rows = [lists.Item(i, ('[✓] ' if item in chosen else '[ ] ') + item.path.name, size(item.size))
                for i, item in enumerate(self.items)]
        spec = lists.Collection('Screenshots · Last week', rows, 0,
                                lambda i: [('Deselect' if self.items[i] in chosen else 'Select', 'toggle')])
        if self.browser:
            self.browser.stack.clear()
            self.browser.update(spec)
        else:
            self.browser = lists.Browser(spec, root=True)

    def _hint(self, w):
        return f'{len(self.selection.items)} selected · Esc Back'

    def _browse_key(self, key):
        result = self.browser.key(key)
        if result == 'back':
            self._check()
            if not self.selection.items:
                self.view.file_context = None
            return self._leave()
        if result == 'toggle':
            self._check()
            chosen = set(self.selection.items)
            chosen.symmetric_difference_update([self.items[self.browser.selected]])
            self.selection = replace(self.selection, items=tuple(i for i in self.items if i in chosen))
            self.view.file_context = self.selection
            self._update()

    def _lines(self):
        if self.review.action != 'Move':
            yield from super()._lines()
            return
        yield 'From  ' + str(self.review.items[0].path.parent)
        yield 'Create folder  ' + str(self.review.destination)
        yield 'Move these files into it. Stop on the first conflict. No undo.'
        yield ''
        for item in self.review.items:
            yield item.path.name + '  ·  ' + size(item.size)

    def _apply(self, review):
        if review.action != 'Move':
            result = super()._apply(review)
            self.view.file_context = None
            return result
        completed = []
        if ops.prepare_move(review.items, review.destination.name) != review:
            raise ValueError(_STALE)
        self._check()
        done = ops.apply(review, completed=completed)
        try:
            self._check()
            self.view.file_context = _moved(review, completed)
        except (ValueError, OSError):
            self.view.file_context = None
            return f'Moved {done} · Selection cleared. Check the destination in /files.'
        return f'Moved {done} · Try “Compress that folder”'


def route(view, raw):
    if not raw or raw.startswith('/') or len(raw) > 512 or not raw.isprintable():
        return False
    text = re.sub('^please ', '', raw.strip(), flags=re.I)
    find = _FIND.fullmatch(text.rstrip('.?'))
    move = _MOVE.fullmatch(text)
    compress = _COMPRESS.fullmatch(text.rstrip('.?'))
    if not (find or move or compress):
        return False
    if view.record:
        raise ValueError('Finish recording before choosing files.')
    view.matches = None
    view.actions = []
    view.last = view.last_result = None
    view.set_line('')
    try:
        check_private(view)
        if find:
            view.file_context = None
            items = _screenshots()
            view.file_context = Selection(items, time.monotonic()+300)
            panel = FileRequest(view, view.file_context)
            panel.results(items)
        else:
            selection = view.file_context
            if not selection or not selection.items or time.monotonic() >= selection.expires:
                raise ValueError(_STALE)
            panel = FileRequest(view, selection)
            if move:
                name = move[1]
                if (selection.folder or '/' in name or name.strip() != name or name in ('.', '..')):
                    raise ValueError('Choose screenshots and a single new folder name.')
                archives._visible(selection.items[0].path.parent/name)
                panel.review = ops.prepare_move(selection.items, name)
            elif compress[1].lower() == 'them' and not selection.folder:
                panel.review = archives.compress(selection.items)
            else:
                if not selection.folder or compress[1].lower() == 'them':
                    raise ValueError('Move the selected screenshots into a new folder first.')
                panel.review = archives.compress((selection.folder,))
                if set(panel.review.items[1:]) != set(selection.items):
                    raise ValueError(_STALE)
        panel._check()
    except (OSError, ValueError, RuntimeError):
        view.file_context = None
        raise
    view.panel = panel
    view.sweep.trigger()
    return True
