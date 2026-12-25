# SPDX-License-Identifier: GPL-2.0-or-later
"""Browse the prompt's bounded scrollback. Never parse commands out of output."""
import curses
from dataclasses import dataclass
import subprocess
import time

from console_art import Disclosure
import console_lists as lists
from console_handoff import Outcome, SaveWorkflow
from console_rich import clip, width, wrap


def _count(lines):
    return '1 line' if len(lines) == 1 else f'{len(lines)} lines'


def _hints(cells, *labels):
    hints = '   '.join(filter(None, labels))
    while hints and width(hints) > cells:
        hints = hints.rpartition('   ')[0]
    return hints


@dataclass
class _Heading:
    row: int
    height: int
    title: str
    count: str
    failed: bool
    fraction: float


@dataclass
class Block:
    title: str
    command: str
    lines: list
    outcome: Outcome | None = None

    def item(self, index):
        return lists.Item(index, self.title, _count(self.lines) + '   ·   ' + self.lines[0][1],
                          search=' '.join(text for _, text in self.lines))


class Output:
    """Keep boundaries in step with the prompt's 600 display rows."""
    def __init__(self):
        self.rows = []
        self.starts = {}
        self.folded = set()
        self._reset()

    def _reset(self):
        self.headers = {}
        self.anchor = None
        self.disclosure = Disclosure()

    def clear(self):
        self.rows.clear()
        self.starts.clear()
        self.folded.clear()
        self._reset()

    def begin(self, title='Output', command=''):
        self._reset()
        self.starts[len(self.rows)] = title, command, None

    def finish(self, argv, data):
        if self.starts:
            start = next(reversed(self.starts))
            title, command, _ = self.starts[start]
            count = len(self.rows) - start - self._echo(start)
            self.starts[start] = title, command, Outcome.completed(argv, data, count)

    def fail(self, argv):
        if self.starts:
            start = next(reversed(self.starts))
            title, command, _ = self.starts[start]
            self.starts[start] = title, command, Outcome.failure(argv)

    def _echo(self, start):
        if (self.rows[start:start+1] == [('accent', '')] and len(self.rows) > start+1
                and self.rows[start+1][0] == 'accent'):
            return 2
        return 0

    def trim(self):
        extra = len(self.rows) - 600
        if extra > 0:
            del self.rows[:extra]
            self.starts = {i-extra: start for i, start in self.starts.items() if i >= extra}
            self.folded = {i-extra for i in self.folded if i >= extra}
            self._reset()

    @staticmethod
    def _available(view):
        return (view.command_prompt and not (view.line or view.live or view.pending or view.record
                                             or view.diagnosis or view.options))

    def toggle(self, view, start=None):
        if start is None:
            start = next(reversed(self.headers), None)
        if start not in self.headers or not self._available(view):
            return False
        self.folded.symmetric_difference_update({start})
        self.anchor = start, self.headers[start]
        self.disclosure.turn(view, start, start not in self.folded)
        return True

    def _layout(self, view, w, age):
        lines, headings = [], {}
        boundaries = sorted({0, *self.starts, len(self.rows)})
        for start, end in zip(boundaries, boundaries[1:]):
            echo = self._echo(start) if start in self.starts else 0
            body = self.rows[start+echo:end]
            if start not in self.starts or not body:
                lines.extend((None, style, part) for style, line in self.rows[start:end]
                             for part in wrap(line, w-6))
                continue
            title, _, outcome = self.starts[start]
            opened = start not in self.folded
            fraction = self.disclosure.fraction(view, start, opened, age)
            if lines:
                lines.append((None, 'text', ''))
            row = len(lines)
            lines.append((start, None, ''))
            if fraction:
                parts = [(start, style, part) for style, line in body for part in wrap(line, w-6)]
                lines.extend(parts if fraction == 1 else parts[:round(fraction*len(parts))])
            headings[start] = _Heading(row, len(lines)-row, title, _count(body),
                                       bool(outcome and outcome.failed), fraction)
        return lines, headings

    def draw(self, view, put, top, w, age):
        """Project command boundaries into the viewport without editing the transcript."""
        self.headers.clear()
        page = top-2
        if page <= 0:
            return
        lines, headings = self._layout(view, w, age)
        # Hold the heading in place unless its body needs room. A wheel or
        # page event takes precedence even during a transition.
        if self.anchor:
            start, row = self.anchor
            if start in headings and view.offset == self.last_offset:
                heading = headings[start]
                row = min(row, max(0, page-heading.height))
                view.offset = len(lines)-page-heading.row+row
            else:
                self.anchor = None
            if self.disclosure.target is None:
                self.anchor = None
        self.last_offset = view.offset = max(0, min(view.offset, len(lines)-page))
        first = max(0, len(lines)-page-view.offset)
        visible = lines[first:first+page]
        # Keep a long result reachable even when only its tail fits.
        if page > 3 and visible and visible[0][0] is not None:
            visible[0] = visible[0][0], None, ''
        if self._available(view):
            for row, (start, style, _) in enumerate(visible):
                if style is None:
                    self.headers[start] = row
                    view.picks[row+2] = 'result', start
                elif page <= 3 and start is not None and start not in self.headers:
                    self.headers[start] = row
        current = next(reversed(self.headers), None)
        for row, (start, style, text) in enumerate(visible, 2):
            if style is not None:
                if start is not None:
                    put(row, 2, '│', 'rule')
                put(row, 4, text, style)
                continue
            self._heading(view, put, row, w, headings[start], start == current, start in self.folded)

    @staticmethod
    def _heading(view, put, row, w, heading, current, folded):
        title, count, fraction = heading.title, heading.count, heading.fraction
        if heading.failed:
            title = 'Failed · ' + title if w >= 40 else '! ' + title
        mark = '▸' if fraction < .25 else '▾' if fraction > .75 else '◢'
        put(row, 2, mark, 'error' if heading.failed else 'title')
        action = 'Expand' if folded else 'Collapse'
        transcript = 'Ctrl+T Transcript'
        details = [count]
        if current:
            details = [f'{count}   Ctrl+E {action}   {transcript}',
                       f'{count}   Ctrl+E {action}', 'Ctrl+E ' + action, 'Ctrl+E']
        room = max(width('Ctrl+E'), w-8-min(w//2, width(title)))
        hint = next((s for s in details if width(s) <= room), '')
        limit = w-6-(width(hint)+2 if hint else 0)
        name = title if width(title) <= limit else clip(title, limit-1)+'…'
        put(row, 4, name, 'error' if heading.failed else 'accent')
        if hint:
            put(row, w-2-width(hint), hint, 'muted')
            if hint.endswith(transcript):
                for col in range(w-2-width(transcript), w-2):
                    view.footer_keys[col, row] = '\x14'

    def blocks(self, history):
        end = len(self.rows)
        for start in sorted({0, *self.starts}, reverse=True):
            title, command, outcome = self.starts.get(start, ('Earlier output', '', None))
            lines = self.rows[start+self._echo(start):end]
            end = start
            if lines:
                yield Block(title, command if command in history else '', lines, outcome)


class Transcript:
    def __init__(self, view, args, fetch):
        self.fetch = fetch
        self.hidden = True
        self.workflow = None
        self.blocks = list(view.output.blocks(view.history))
        rows = [block.item(i) for i, block in enumerate(self.blocks)]
        self.browser = lists.Browser(lists.Collection('Transcript', rows, 0, self.actions), root=True)
        self.browser.filter(' '.join(args))
        self.expanded = self.jump = False
        self.disclosure = Disclosure()
        self.page = 1
        self.offset = self.last = 0
        self.note = ''
        self.refresh()

    def refresh(self):
        self.next_tick = time.monotonic() + 1
        try:
            state = self.fetch(['status'])
            self.hidden = (not isinstance(state, dict) or state.get('sharing') is not False
                           or any(state.get(k) for k in ('locked', 'redacted', 'offline', 'unavailable', 'error')))
        except (OSError, ValueError, RuntimeError):
            self.hidden = True
        if self.hidden:
            self.workflow = None
            self.browser.stack.clear()
            self.disclosure = Disclosure()

    def collection(self):
        return None

    def close(self):
        self.next_tick = None

    def actions(self, index):
        actions = [('Expand', 'expand'), ('Copy output', 'copy')]
        if self.blocks[index].command:
            actions.append(('Edit and rerun…', 'edit'))
        if outcome := self.blocks[index].outcome:
            actions.append(('Ask about this…', 'ask'))
            if outcome.failed:
                actions.append(('Explain failed command…', 'explain'))
            elif outcome.verb == 'logs':
                actions.append(('Summarize selected logs…', 'summarize'))
            if outcome.step:
                actions.append(('Save as workflow…', 'workflow'))
        return actions

    def paste(self, text):
        if not self.hidden and not self.workflow and not self.expanded and not self.browser.stack:
            self.browser.filter(self.browser.query + text)

    def key(self, view, key):
        self.note = ''
        browser = self.browser
        if self.hidden:
            if key in lists.BACK:
                return 'back'
            return
        if self.workflow:
            if key in (*lists.ENTER, 'y'):
                self.refresh()
                if self.hidden:
                    return
            result = self.workflow.key(key)
            if result:
                if result == 'saved':
                    self.note = 'Saved. No actions ran.'
                self.workflow = None
            return
        if self.expanded:
            if key == curses.KEY_MOUSE:
                _, _, y, _, event = curses.getmouse()
                if event & curses.BUTTON4_PRESSED:
                    key = curses.KEY_UP
                elif event & curses.BUTTON5_PRESSED:
                    key = curses.KEY_DOWN
                elif y == 0 and event & (curses.BUTTON1_CLICKED | curses.BUTTON1_DOUBLE_CLICKED):
                    key = ' '
            if key in (*lists.BACK, *lists.ENTER, ' ', '\x05', curses.KEY_RIGHT):
                self.expanded = False
                if key == curses.KEY_RIGHT:
                    browser.key(key)
                else:
                    self.disclosure.turn(view, browser.selected, False)
                return
            moves = {curses.KEY_UP: -1, curses.KEY_DOWN: 1, curses.KEY_PPAGE: -self.page,
                     curses.KEY_NPAGE: self.page, curses.KEY_HOME: -self.last, curses.KEY_END: self.last}
            self.offset = min(self.last, max(0, self.offset + moves.get(key, 0)))
            action = 'copy' if key == 'c' else 'edit' if key == '\t' else None
        elif key == '\t' and not browser.stack:
            action = 'edit'
        elif not browser.stack and (key == '\x05' or key == ' ' and not browser.query):
            action = 'expand'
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
            self.disclosure.turn(view, browser.selected, True)
            self.offset = 0
        elif action == 'workflow' and block.outcome and block.outcome.step:
            self.workflow = SaveWorkflow(self.blocks, browser.selected)
        elif action in ('ask', 'explain', 'summarize') and block.outcome:
            try:
                return 'chat', block.outcome.draft(action, block.lines)
            except ValueError as exc:
                self.note = str(exc)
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
        elif self.workflow:
            self.workflow.draw(view, put, h, w, age)
        elif not self.expanded:
            browser = self.browser
            if browser.selected is not None and not browser.stack:
                block = self.blocks[browser.selected]
                if not getattr(view, 'pins', None):
                    toggle = 'Ctrl+E' if browser.query else 'Space'
                    hints = _hints(w-4, toggle + ' Expand', block.command and 'Tab Edit',
                                   block.outcome and 'Ctrl+G Pin')
                    put(3, 2, hints, 'muted')
                # Retract the reader's margin toward the selection. Browser
                # rows and their click targets are available immediately.
                fraction = self.disclosure.fraction(view, browser.selected, False, age)
                if fraction:
                    y = 4 + browser.index-browser.first
                    for row in range(4, h-3):
                        if abs(y-row) <= round(fraction*(h-7)):
                            put(row, 0, '│', 'accent')
            self.browser.draw(view, put, h, w, age)
            if not self.note:
                return
        else:
            block = self.blocks[self.browser.selected]
            fraction = self.disclosure.fraction(view, self.browser.selected, True, age)
            put(0, 2, '▾ ' + clip(block.title, w-6), 'title')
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
            shown = max(1, round(fraction*min(self.page, len(rows))))
            for y, (style, text) in enumerate(rows[self.offset:self.offset+shown], 2):
                put(y, 0, '│', 'rule')
                put(y, 2, text, style)
            view.palette.rail(put, h-3, w, age)
            hints = _hints(w-3, 'Esc Collapse', 'c Copy', '→ Actions', block.command and 'Tab Edit',
                           block.outcome and 'Ctrl+G Pin')
            put(h-2, 1, hints, 'accent')
            page = f'{self.offset+1}–{min(len(rows), self.offset+self.page)} / {len(rows)}'
            detail = '↑↓ Scroll' if self.last else 'Click title to collapse'
            put(h-1, 1, page + ('   ' + detail if width(page+detail) <= w-6 else ''), 'muted')
        if self.note and not self.hidden:
            put(h-1, 1, clip(self.note.ljust(w-3), w-3), 'accent')
        view.screen.move(h-2, 0)
        view.screen.refresh()
