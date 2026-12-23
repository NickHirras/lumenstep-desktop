# SPDX-License-Identifier: GPL-2.0-or-later
"""Inspect a completed reply and optionally open one reviewed block as plain text."""
import curses
from console_lists import Collection, Item
from dataclasses import dataclass
import os
from pathlib import Path
import re
import secrets

import console_rich as rich
from console_rich import clip, width, wrap
from console_storage import private_directory


_ENTER = ('\n', '\r', curses.KEY_ENTER)
_BACK = ('\x1b', '\x03', '\x04')
_CHANGED = 'Reply changed. Return to chat and refresh.'
_FENCE = re.compile(r'(`{3,}|~{3,})(.*)')


def available(state):
    if (not state.get('id') or not state.get('revision') or state.get('mode') != 'safe'
            or state.get('running') or state.get('problem')
            or not state.get('messages') or not state.get('last')):
        return False
    last = state['messages'][-1]
    text = last.get('text') or ''
    return bool(last.get('role') == 'assistant' and not last.get('failed') and not last.get('copied')
                and text.strip() and len(text) == last.get('chars'))


@dataclass(frozen=True)
class Block:
    kind: str
    label: str
    text: str
    language: str = ''


def _blocks(text):
    """Match the chat renderer's fences and tables. Preserve original table markup."""
    lines = text.splitlines(keepends=True)
    start = i = 0
    while i < len(lines):
        fence = _FENCE.match(lines[i].lstrip())
        align = rich._fields(lines[i+1]) if not fence and '|' in lines[i] and i+1 < len(lines) else []
        if not fence and not (2 <= len(align) <= 32 and len(rich._fields(lines[i])) == len(align)
                              and all(re.fullmatch(r':?-+:?', a) for a in align)):
            i += 1
            continue
        prose = ''.join(lines[start:i]).strip('\n')
        if prose.strip():
            yield Block('Text', 'Text', prose)
        if fence:
            start = i + 1
            while start < len(lines) and lines[start].strip() != fence[1]:
                start += 1
            if start == len(lines):
                # Never present a partial fence as a complete code extraction.
                yield Block('Text', 'Text', ''.join(lines[i:]))
                return
            code = ''.join(lines[i+1:start])
            if code.strip():
                lang = fence[2].strip()
                yield Block('Code', 'Code' + (' · ' + lang if lang else ''), code, lang)
            else:
                yield Block('Text', 'Text', ''.join(lines[i:start+1]))
            i = start + 1
        else:
            end = i + 2
            while end < len(lines) and len(rich._fields(lines[end])) == len(align):
                end += 1
            label = f'Table · {end-i-2} × {len(align)}'
            yield Block('Table', label, ''.join(lines[i:end]))
            i = end
        start = i
    prose = ''.join(lines[start:]).strip('\n')
    if prose.strip():
        yield Block('Text', 'Text', prose)


def _draft(text, rpc):
    base = Path(os.getenv('XDG_STATE_HOME') or Path.home()/'.local/state')
    folder = base/'lumenstep'/'drafts'
    name = 'Reply-' + secrets.token_hex(8) + '.txt'
    with private_directory(folder, 'draft', create=True) as fd:
        handle = os.open(name, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600, dir_fd=fd)
        try:
            with os.fdopen(handle, 'wb') as stream:
                stream.write(text.encode())
        except OSError:
            os.unlink(name, dir_fd=fd)
            raise
    try:
        rpc(['edit', str(folder/name)])
    except (OSError, RuntimeError, ValueError) as exc:
        raise ValueError(f'Editor unavailable. Saved {folder/name}') from exc


class Results:
    """Own selection, search and review independently of the conversation draft."""
    def __init__(self, state, rpc):
        if not available(state):
            raise ValueError('Choose a complete Safe Mode reply. Ctrl+O opens the full thread.')
        self.rpc = rpc
        self.thread, self.revision, self.last = state['id'], state['revision'], state['last']
        self.text = state['messages'][-1]['text']
        self.blocks = list(_blocks(self.text.replace('\r\n', '\n')))
        self.index = self.scroll = self.match = 0
        self.review = self.find = None
        self.note = self.query = ''
        self.matches = []
        self.jump = None
        self.layout = None
        self.page = 1
        self.cells = {}

    def _open(self):
        block = self.review
        self.review = None
        self.scroll = self.previous_scroll
        try:
            current = self.rpc(['_chat', self.thread])
            if (not available(current) or current['id'] != self.thread or current['last'] != self.last
                    or current['revision'] != self.revision or current['messages'][-1]['text'] != self.text):
                raise ValueError(_CHANGED)
            _draft(block.text, self.rpc)
            self.note = 'Opening a plain text copy in Editor.'
        except (ValueError, RuntimeError, OSError) as exc:
            self.note = str(exc)

    def paste(self, text):
        if self.find is not None and text.isprintable():
            self.find = (self.find + text)[:120]

    def _find_key(self, key):
        if key in _BACK:
            self.find = None
        elif key in _ENTER:
            self.query = self.find.strip()
            self.find = None
            if not self.query:
                self.matches = []
                return
            needle = self.query.casefold()
            self.matches = [(i, n) for i, block in enumerate(self.blocks)
                            for n, line in enumerate(block.text.splitlines()) if needle in line.casefold()]
            if self.matches:
                self._match(0)
            else:
                self.note = 'No matching lines. Press / to search again.'
        elif key in (curses.KEY_BACKSPACE, '\x7f', '\b'):
            self.find = self.find[:-1]
        elif key == '\x15':
            self.find = ''
        elif isinstance(key, str):
            self.paste(key)

    def _match(self, index):
        self.match = index % len(self.matches)
        self.index, self.jump = self.matches[self.match]

    def _select(self, index):
        self.matches = []
        self.jump = None
        self.index = index % len(self.blocks)
        self.scroll = 0

    def collection(self):
        if self.review is None and self.find is None:
            rows = [Item(i, block.label, block.text.strip().split('\n', 1)[0])
                    for i, block in enumerate(self.blocks)]
            return Collection('Reply blocks', rows, self.index,
                              lambda i: [('Review in Editor', 'e'), ('Find', '/')], '/nNe', self._select)

    def key(self, key):
        self.note = ''
        if self.find is not None:
            return self._find_key(key)
        if key in _BACK:
            if self.review:
                self.review = None
                self.scroll = self.previous_scroll
            elif self.matches:
                self._select(self.index)
            else:
                return 'back'
        elif key == curses.KEY_MOUSE:
            try:
                _, x, y, _, button = curses.getmouse()
            except curses.error:
                return
            if button & curses.BUTTON4_PRESSED:
                self.scroll -= 3
            elif button & curses.BUTTON5_PRESSED:
                self.scroll += 3
            elif not self.review and button & (curses.BUTTON1_CLICKED | curses.BUTTON1_DOUBLE_CLICKED):
                for (row, left, right), index in self.cells.items():
                    if y == row and left <= x < right:
                        self._select(index)
                        if button & curses.BUTTON1_DOUBLE_CLICKED:
                            return self.key('\n')
                        break
        elif key in (curses.KEY_UP, curses.KEY_DOWN):
            self.scroll += 1 if key == curses.KEY_DOWN else -1
        elif key in (curses.KEY_PPAGE, curses.KEY_NPAGE):
            self.scroll += self.page if key == curses.KEY_NPAGE else -self.page
        elif key in (curses.KEY_HOME, curses.KEY_END):
            self.scroll = 0 if key == curses.KEY_HOME else len(self.text)*8
        elif self.review:
            if key == 'y':
                self._open()
        elif key in ('\t', curses.KEY_RIGHT):
            self._select(self.index+1)
        elif key in (curses.KEY_BTAB, curses.KEY_LEFT):
            self._select(self.index-1)
        elif key in ('/', '\x06'):
            self.find = ''
        elif key in ('n', 'N') and self.matches:
            self._match(self.match + (1 if key == 'n' else -1))
        elif key == 'e' or key in _ENTER:
            block = self.blocks[self.index]
            if any(c not in '\t\n' and not c.isprintable() for c in block.text):
                self.note = 'Contains hidden characters. Cannot open in Editor.'
                return
            self.review = block
            self.previous_scroll, self.scroll = self.scroll, 0

    def _rows(self, cells):
        block = self.blocks[self.index]
        if self.matches or self.review:
            # Show source lines, even if a hit normally hides in Markdown syntax.
            target = self.matches[self.match][1] if self.matches and not self.review else None
            for i, line in enumerate(block.text.splitlines()):
                for part in wrap(line.expandtabs(4), cells, True):
                    yield 'chosen' if i == target else 'text', part
        elif block.kind == 'Code':
            yield from rich.code_rows(block.text.splitlines(), cells, block.language)
        else:
            for style, line in rich.markdown(block.text, cells):
                if isinstance(style, tuple) or width(line) <= cells:
                    yield style, line
                else:
                    for part in wrap(line, cells):
                        yield style, part

    def draw(self, view, put, h, w, age=None):
        palette = view.palette
        self.cells = {}
        block = self.blocks[self.index]
        total = len(self.blocks)
        title = 'Open in Editor' if self.review else 'Reply results'
        brand = 'lumen   /   ' if w >= 44 else ''
        put(0, 2, brand+title, 'warning' if self.review else 'title')
        if brand:
            for i, ch in enumerate('lumen'):
                put(0, 2+i, ch, palette.ink(i/4))
        if w >= 52:
            put(0, w-2-len(self.thread), self.thread, 'muted')
        put(1, 1, '─'*(w-3), 'rule')
        side = min(32, w//3) if w >= 78 and total > 1 and not self.review else 0
        self.page = h-7
        if side:
            put(2, 3, f'Blocks   {self.index+1} / {total}', 'accent')
            count = self.page//2
            first = max(0, min(self.index-count//2, total-count))
            for i in range(first, min(first+count, total)):
                y = 4 + (i-first)*2
                active = i == self.index
                label = ('❯ ' if active else '  ') + f'{i+1:02}  ' + self.blocks[i].label
                label = clip(label, side-4)
                if active:
                    put(y, 1, '▌', palette.ink(i/max(1, total-1)))
                    label += ' '*(side-4-width(label))
                put(y, 2, label, palette.selection(0) if active else 'text')
                excerpt = self.blocks[i].text.lstrip().split('\n', 1)[0].lstrip('#| ')
                put(y+1, 4, clip(excerpt, side-6), 'muted')
                self.cells[y, 1, side] = self.cells[y+1, 1, side] = i
            for y in range(2, h-3):
                put(y, side, '│', 'rule')
        left = side+3
        cells = w-left-3
        if self.review:
            put(2, left, clip('Private .txt copy   ·   ' + block.label, cells), 'warning')
        elif side:
            put(2, left, clip(block.label, cells), 'title')
        else:
            label = f'{self.index+1}/{total}  {block.label}'
            put(2, 2, clip(label, w-12), 'title')
            put(2, w-9, '‹   ›', 'accent')
            self.cells[2, w-10, w-6] = self.index-1
            self.cells[2, w-6, w-2] = self.index+1
        layout = (self.index, cells, bool(self.review), self.matches[self.match] if self.matches else None)
        if layout != self.layout:
            self.rows = list(self._rows(cells))
            self.layout = layout
        rows = self.rows
        if self.jump is not None and not self.review:
            self.scroll = next((i for i, (style, _) in enumerate(rows) if style == 'chosen'), 0)
            self.jump = None
        self.scroll = min(max(0, self.scroll), max(0, len(rows)-self.page))
        if len(rows) > self.page:
            end = self.scroll+self.page
            position = f'{self.scroll+1}–{end}/{len(rows)}'
            arrows = ('↑' if self.scroll else ' ') + ('↓' if end < len(rows) else ' ')
            put(3, w-6-len(position), position, 'muted')
            put(3, w-5, arrows, 'accent')
        for y, (style, line) in enumerate(rows[self.scroll:self.scroll+self.page], 4):
            if isinstance(style, tuple):
                x = left
                for role, part in style:
                    put(y, x, part, role)
                    x += width(part)
            else:
                put(y, left, line, style)
        palette.rail(put, h-3, w, None if self.review else age, bool(self.review))
        cursor = 1
        if self.review:
            controls = 'y  Open in Editor   Esc  Cancel'
            hint = 'Save a private text copy. No commands run.   PgUp/PgDn Scroll'
            if w < 36:
                controls = 'y Open  Esc Cancel'
        elif self.find is not None:
            part = clip(self.find[::-1], w-10)[::-1]
            controls, hint = 'Find   '+part, 'Return Find   Ctrl+U Clear   Esc Cancel'
            cursor = 2+width(controls)
        else:
            controls = 'Tab Block   ↑↓ Scroll   → Actions   / Find   e Editor   Esc Back'
            size = f'{len(block.text):,} characters'
            hint = f'{size}   ·   PgUp/PgDn Scroll   Return Review .txt copy'
            if w < 66:
                controls, hint = 'Tab Block  ↑↓ Scroll', '/ Find  e Edit  Esc Back'
                if w < 28:
                    hint = '/ Find e Edit Esc ←'
            if self.matches:
                controls = f'{self.match+1}/{len(self.matches)} lines   ·   {self.query}'
                hint = 'n/N Next/previous   e Open in Editor   Esc Clear search'
                if w < 60:
                    hint = 'n/N Move   Esc Clear'
        put(h-2, 2, clip(controls, w-4), 'warning' if self.review else 'accent')
        put(h-1, 2, clip(self.note or hint, w-4), 'warning' if self.note else 'muted')
        view.screen.move(h-2, cursor)
        view.screen.refresh()
