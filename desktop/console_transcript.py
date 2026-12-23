# SPDX-License-Identifier: GPL-2.0-or-later
"""Browse the prompt's bounded scrollback. Never parse commands out of output."""
import curses
from dataclasses import dataclass
import subprocess
import time

import console_lists as lists
from console_rich import clip, wrap


@dataclass
class Block:
    title: str
    command: str
    lines: list

    def item(self, index):
        count = len(self.lines)
        label = '1 line' if count == 1 else f'{count} lines'
        return lists.Item(index, self.title, label + '   ·   ' + self.lines[0][1],
                          search=' '.join(text for _, text in self.lines))


class Output:
    """Keep boundaries in step with the prompt's 600 display rows."""
    def __init__(self):
        self.rows = []
        self.starts = {}

    def clear(self):
        self.rows.clear()
        self.starts.clear()

    def begin(self, title='Output', command=''):
        self.starts[len(self.rows)] = title, command

    def trim(self):
        extra = len(self.rows) - 600
        if extra > 0:
            del self.rows[:extra]
            self.starts = {i-extra: start for i, start in self.starts.items() if i >= extra}

    def blocks(self, history):
        end = len(self.rows)
        for start in sorted({0, *self.starts}, reverse=True):
            title, command = self.starts.get(start, ('Earlier output', ''))
            lines = self.rows[start:end]
            end = start
            if lines[:1] == [('accent', '')] and len(lines) > 1 and lines[1][0] == 'accent':
                lines = lines[2:]  # Prompt echo, already represented by the heading.
            if lines:
                yield Block(title, command if command in history else '', lines)


class Transcript:
    def __init__(self, view, args, fetch):
        self.fetch = fetch
        self.hidden = True
        self.refresh()
        self.blocks = list(view.output.blocks(view.history))
        rows = [block.item(i) for i, block in enumerate(self.blocks)]
        self.browser = lists.Browser(lists.Collection('Transcript', rows, 0, self.actions), root=True)
        self.browser.filter(' '.join(args))
        self.expanded = self.jump = False
        self.page = 1
        self.offset = self.last = 0
        self.note = ''

    def refresh(self):
        self.next_tick = time.monotonic() + 1
        try:
            state = self.fetch(['status'])
            self.hidden = (state.get('sharing') is not False or state.get('locked')
                           or state.get('redacted') or state.get('offline'))
        except (OSError, ValueError, RuntimeError):
            self.hidden = True

    def collection(self):
        return None

    def close(self):
        self.next_tick = None

    def actions(self, index):
        actions = [('Expand', 'expand'), ('Copy output', 'copy')]
        if self.blocks[index].command:
            actions.append(('Edit and rerun…', 'edit'))
        return actions

    def paste(self, text):
        if not self.hidden and not self.expanded and not self.browser.stack:
            self.browser.filter(self.browser.query + text)

    def key(self, view, key):
        self.note = ''
        browser = self.browser
        if self.hidden:
            if key in lists.BACK:
                return 'back'
            return
        if self.expanded:
            if key == curses.KEY_MOUSE:
                event = curses.getmouse()[-1]
                if event & curses.BUTTON4_PRESSED:
                    key = curses.KEY_UP
                elif event & curses.BUTTON5_PRESSED:
                    key = curses.KEY_DOWN
            if key in (*lists.BACK, *lists.ENTER):
                self.expanded = False
                return
            moves = {curses.KEY_UP: -1, curses.KEY_DOWN: 1, curses.KEY_PPAGE: -self.page,
                     curses.KEY_NPAGE: self.page, curses.KEY_HOME: -self.last, curses.KEY_END: self.last}
            self.offset = min(self.last, max(0, self.offset + moves.get(key, 0)))
            action = 'copy' if key == 'c' else 'edit' if key == '\t' else None
        elif key == '\t' and not browser.stack:
            action = 'edit'
        else:
            action = browser.key(key)
        if action == 'back':
            return 'back'
        if not action or browser.selected is None:
            return
        self.refresh()
        if self.hidden:
            return
        browser.stack.clear()
        block = self.blocks[browser.selected]
        if action == 'expand':
            self.expanded = self.jump = True
            self.offset = 0
        elif action == 'edit':
            if block.command:
                return 'draft', block.command
            self.note = 'This command is not available in history.'
        elif action == 'copy':
            data = '\n'.join(text for _, text in block.lines)
            try:
                subprocess.run(['/usr/bin/wl-copy', '--type', 'text/plain;charset=utf-8'],
                               input=data.encode(), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                               check=True, timeout=2)
                self.note = 'Copied output'
            except (OSError, subprocess.SubprocessError):
                self.note = 'Could not copy. Check the Wayland clipboard.'

    def draw(self, view, put, h, w, age=None):
        if self.hidden:
            put(0, 2, 'Transcript', 'title')
            put(2, 2, 'Hidden · Check desktop and screen sharing', 'warning')
            put(h-2, 2, 'Esc Back', 'accent')
        elif not self.expanded:
            self.browser.draw(view, put, h, w, age)
            if not self.note:
                return
        else:
            block = self.blocks[self.browser.selected]
            put(0, 2, clip(block.title, w-4), 'title')
            view.palette.rail(put, 1, w, age)
            rows = [(style, part) for style, text in block.lines for part in wrap(text, w-5, True)]
            self.page = h-5
            if self.jump:
                self.jump = False
                words = self.browser.query.casefold().split()
                # Land near the first hit even when the result spans many screens.
                self.offset = next((max(0, i-2) for i, (_, line) in enumerate(rows)
                                    if any(word in line.casefold() for word in words)), 0)
            self.last = max(0, len(rows)-self.page)
            self.offset = min(self.offset, self.last)
            for y, (style, text) in enumerate(rows[self.offset:self.offset+self.page], 2):
                put(y, 2, text, style)
            view.palette.rail(put, h-3, w, age)
            edit = '   Tab Edit' if block.command else ''
            put(h-2, 1, 'Esc Collapse   c Copy' + edit, 'accent')
            put(h-1, 1, f'{self.offset+1}–{min(len(rows), self.offset+self.page)} / {len(rows)}   ↑↓ Scroll', 'muted')
        if self.note and not self.hidden:
            put(h-1, 1, self.note.ljust(w-3), 'accent')
        view.screen.move(h-2, 0)
        view.screen.refresh()
