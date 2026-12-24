# SPDX-License-Identifier: GPL-2.0-or-later
"""Route requests from the main console prompt. No implicit Assistant handoff."""
from datetime import date, timedelta
import curses
import os
import re
import time

from console_cli import HELP, INTERACTIVE
from console_intents import blocked, parse
from console_rich import clip, width, wrap
import console_inference
import console_lists as lists
import console_plans as plans
from terminal_mcp import redact_terminal_scrollback


_DOWNLOADS = re.compile(
    r'(?:(?:can|could|would|will) you )?(?:please )?'
    r'(?:find|show|locate|look for|search for|where (?:is|are)) (?:me )?'
    r'(?:(?:my|the|a|all) )?(?:'
    r'(?:pdfs?(?: files?)? (?:that )?(?:i downloaded|downloaded|in (?:my )?downloads)'
    r'|downloaded pdfs?(?: files?)?) (today|yesterday)'
    r"|(today|yesterday)['’]s (?:downloaded pdfs?|pdfs? in (?:my )?downloads)"
    r'|pdfs? (?:from )?(today|yesterday) in (?:my )?downloads)(?:,? please)?[.!?]?')


def route(view, raw):
    """Called after local diagnosis, before ordinary command and plan dispatch."""
    if not raw or raw.startswith('/') or not raw.isprintable() or len(raw) > 4096:
        return False
    text = ' '.join(raw.casefold().split())
    if match := _DOWNLOADS.fullmatch(text):
        if view.record:
            raise ValueError('Finish recording before opening Find.')
        from console_find import Find
        day = date.today() - timedelta(days=1 if 'yesterday' in match.groups() else 0)
        view.panel = Find(view, [], download_day=day)
        view.last = view.last_result = None
        view.actions = []
        view.set_line('')
        view.sweep.trigger()
        return True

    # Keep bare command syntax. A longer or unsupported download request
    # must not silently turn into a desktop-wide Find or Recall query.
    first = raw.partition(' ')[0]
    quiet = first == 'quiet' and re.search(r'\b(?:until|till)\b', text)
    downloads = first == 'find' and re.search(r'\bdownloaded\b', text)
    if (first in HELP or first in INTERACTIVE) and not (quiet or downloads):
        return False
    steps = parse(raw)
    if any(row[0] != '?' for row in steps) or view.record:
        view.propose(steps)
        return True

    _offer(view, raw)
    return True


def plan(view, request):
    """Explicit model selection is interactive only. Ordinary /plan stays deterministic."""
    mode, _, text = request.partition(' ')
    if mode not in ('local', 'assistant'):
        return view.propose(parse(request))
    if view.record:
        raise ValueError('Finish recording before making a plan.')
    if not text.strip():
        view.set_line('/plan ' + mode + ' ')
        return
    _offer(view, text.strip(), mode)


def _offer(view, raw, mode=None):
    # Keep unmatched text out of command recall, activity rows and saved transcripts.
    view.actions = []
    view.last = view.last_result = None
    view.set_line('')
    if (len(raw) > 4096 - len('/ask ') or not raw.isprintable() or view.hide_suggestions
            or os.getenv('LUMEN_MCP_SESSION_TOKEN') or redact_terminal_scrollback(raw) != raw):
        view.append(['Cannot use that request. Try /examples or edit a plan with /plan.'], 'muted')
        return
    if mode == 'assistant':
        return view.plan_chat(raw)
    view.panel = Request(raw)
    if mode == 'local' or (view.prefs.get('local_model') and not blocked(raw)):
        view.panel.start(view)
    view.sweep.trigger()


class Request:
    """Offer a choice when rules miss. Never escalate a local failure to a provider."""
    tab_title = 'Request'

    def __init__(self, raw):
        self.raw = raw
        self.proc = self.next_tick = self.steps = None
        self.note = ''
        self.scroll = 0
        self.buttons = {}
        try:
            console_inference.paths()
            self.local_hint = 'Use the local model to draft a plan offline.'
        except (OSError, ValueError):
            self.local_hint = 'Local model unavailable. See /help plan for setup.'

    def collection(self):
        return None

    def start(self, view):
        if blocked(self.raw):
            self.note = 'Use a direct request without conditions or destructive actions.'
            return
        if not view.private_desktop():
            raise ValueError('Check screen sharing and desktop access before drafting.')
        try:
            self.proc = console_inference.Generation(self.raw)
        except (OSError, ValueError) as exc:
            self.note = str(exc) if isinstance(exc, ValueError) else 'Could not start the local model. See /help plan.'
            return
        self.note = ''
        self.next_tick = time.monotonic()
        self.scroll = 0

    def _stop(self):
        if self.proc:
            self.proc.close()
        self.proc = self.next_tick = None

    def close(self):
        self._stop()
        self.raw, self.steps = '', None

    def refresh(self):
        if not self.proc:
            return
        try:
            self.steps = self.proc.poll()
            if self.steps is None:
                self.next_tick = time.monotonic() + .1
                return
        except (OSError, ValueError) as exc:
            self.note = str(exc) if isinstance(exc, ValueError) else 'Could not read the local proposal.'
        self._stop()
        self.scroll = 0

    def key(self, view, key):
        if key == curses.KEY_MOUSE:
            _, x, y, _, button = curses.getmouse()
            if button & (curses.BUTTON1_CLICKED | curses.BUTTON1_DOUBLE_CLICKED):
                key = self.buttons.get((x, y))
            elif button & (curses.BUTTON4_PRESSED | curses.BUTTON5_PRESSED):
                key = curses.KEY_UP if button & curses.BUTTON4_PRESSED else curses.KEY_DOWN
        if key in ('\x1b', '\x03', '\x04', curses.KEY_LEFT):
            return 'back'
        if key in (curses.KEY_UP, curses.KEY_DOWN, curses.KEY_PPAGE, curses.KEY_NPAGE):
            step = max(1, view.screen.getmaxyx()[0]-6) if key in (curses.KEY_PPAGE, curses.KEY_NPAGE) else 1
            self.scroll += -step if key in (curses.KEY_UP, curses.KEY_PPAGE) else step
            return
        if self.proc:
            return
        if key == 'l' and not self.steps:
            self.start(view)
            return
        if key == 'x':
            return 'run', lists.Command(('examples',))
        if key not in ('e', 'a', 'y', *lists.ENTER):
            return
        if not view.private_desktop():
            raise ValueError('Check screen sharing and desktop access before drafting.')
        if key == 'a':
            return 'assistant-plan', self.raw
        if key == 'y':
            return 'draft', '/ask ' + self.raw
        if key in lists.ENTER and self.steps:
            return 'local-plan', self.steps
        return 'draft', self.raw

    def _rows(self):
        if self.note:
            yield self.note, 'warning'
        if self.proc:
            yield 'Drafting on this device. No network access.', 'accent'
        elif self.steps:
            yield 'Check the proposed steps against your request.', 'accent'
            for i, step in enumerate(self.steps, 1):
                yield f'  {i:02}  {plans.command(step)}', 'title'
            yield 'Return opens the plan editor. Nothing has changed.', 'muted'
        elif not self.note:
            yield 'No local match. Press Enter to edit or try one of the options below.', 'accent'
        yield '', 'text'
        yield 'Your request', 'muted'
        yield self.raw, 'title'
        if not self.proc and not self.steps:
            yield '', 'text'
            yield 'On this computer', 'accent'
            yield '  x   Browse examples and edit one at the prompt.', 'text'
            yield '  l   ' + self.local_hint, 'text'
            yield '', 'text'
            yield 'With Assistant', 'accent'
            yield '  a   Review a message asking for a desktop plan.', 'text'
            yield '  y   Draft a general question with /ask.', 'text'
            yield '', 'text'
            yield 'Nothing goes to a provider until you confirm.', 'muted'

    def draw(self, view, put, h, w, age=None):
        palette = view.palette
        title = 'On-device model' if self.proc or self.steps else 'Desktop request'
        put(0, 2, ('lumen  /  ' if w >= 36 else '') + title, 'title')
        palette.rail(put, 1, w, age)
        if self.proc:
            palette.stream(put, w, self.next_tick, view.sweep.enabled)
        rows = [(s, part) for line, s in self._rows() for part in (wrap(line, w-4) if line else [''])]
        page = h-6
        self.scroll = max(0, min(self.scroll, len(rows)-page))
        for y, (style, line) in enumerate(rows[self.scroll:self.scroll+page], 3):
            put(y, 2, clip(line, w-4), style)
        if len(rows) > page:
            put(h-3, 2, f'↑↓ {self.scroll+1}–{self.scroll+page}/{len(rows)}', 'muted')
        else:
            palette.rail(put, h-3, w, age)
        self.buttons.clear()
        wide = w >= 50
        if self.proc:
            actions = [[], [('\x1b', 'Esc Cancel')]]
        else:
            primary = ('\n', 'Enter Inspect' if wide else '↵ Plan') if self.steps else ('l', 'l Local model' if wide else 'l Local')
            actions = [[primary, ('a', 'a Assistant plan' if wide else 'a Assistant')],
                       [('e', 'e Edit' if wide else 'e'), ('y', 'y Draft /ask' if wide else 'y Ask'),
                        ('x', 'x Examples' if wide else 'x Ex'), ('\x1b', 'Esc Back' if wide else 'Esc')]]
        for y, buttons in enumerate(actions, h-2):
            x = 2
            for key, label in buttons:
                put(y, x, label, 'accent' if y == h-2 else 'muted')
                for col in range(x, x+width(label)):
                    self.buttons[col, y] = key
                x += width(label) + (3 if wide else 1)
        view.screen.move(h-2, 0)
        view.screen.refresh()
