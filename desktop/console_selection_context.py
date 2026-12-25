# SPDX-License-Identifier: GPL-2.0-or-later
"""A private, temporary review of the selection behind summoned Lumen."""
import curses
import os
from pathlib import Path
import re
import time

import console_cli
import console_explorer_ops as files
import console_lists as lists
from console_rich import clip, wrap
from console_selection_context_service import ACTIONS, PROMPTS, REVIEW_SECONDS
from console_storage import file_parent

_REQUESTS = {
    'organize': r'organize (?:(?:(?:the|my|these) )?selected|these) files',
    'code': r'explain (?:this|(?:the |my )?selected) code',
    'reply': r'draft (?:a )?reply(?: to (?:this|(?:the )?selected) (?:e-?mail|message))?',
    'next': r"(?:what(?:['’]s| is) next (?:in|on) (?:my )?calendar|show (?:the )?next calendar event)",
    'error': r'explain (?:this|(?:the )?selected) (?:terminal )?error',
    'summary': r'summari[sz]e (?:this|the current|the selected) (?:document|pdf|page)',
}
_ERRORS = (ValueError, OSError, RuntimeError, KeyError, TypeError)
_RETRY = 'Select content in the app and summon Lumen again.'
_PRIVATE = 'Check screen sharing and summon Lumen from the app.'


def route(view, raw):
    if (not getattr(view, 'summoned', False) or not raw or raw.startswith('/')
            or len(raw) > 160 or not raw.isprintable()):
        return False
    text = re.sub(r'^(?:(?:can|could|would) you )?(?:please )?', '', ' '.join(raw.lower().split()))
    for action, pattern in _REQUESTS.items():
        if re.fullmatch(pattern, text.rstrip('?.!')):
            panel = Selection(view, [])
            if panel.browser:
                if panel.target['action'] == action:
                    panel.read()
                else:
                    app = next(name for name, spec in ACTIONS.items() if spec[0] == action)
                    panel.stop('Summon Lumen from ' + app + ' for that request.')
            view.matches = view.file_context = view.last = view.last_result = None
            view.actions = []
            view.set_line('')
            view.panel = panel
            view.sweep.trigger()
            return True
    return False


def _rpc(*args):
    if os.getenv('LUMEN_MCP_SESSION_TOKEN'):
        raise ValueError
    data = console_cli.rpc(['_selection', *args])
    if not data or any(data.get(k) for k in ('redacted', 'sharing', 'locked', 'offline', 'error')):
        raise ValueError
    return data


def _move(paths):
    items = []
    for name in paths:
        path = Path(name)
        with file_parent(path) as (fd, _):
            items.append(files._entry(fd, path))
    return files.prepare_move(items, 'Organized')


class Selection:
    tab_title = 'Selection'

    def __init__(self, view, args):
        if args:
            raise ValueError('Use /selection over an app.')
        if view.record:
            raise ValueError('Finish recording before opening Selection.')
        self.close()
        self.note = _PRIVATE
        if not getattr(view, 'summoned', False):
            self.note = 'Choose Summon Lumen from the desktop menu over the app.'
            return
        try:
            target = _rpc()
            if target.get('reason'):
                self.note = target['app'] + ' · ' + target['reason']
                return
            app = target['app']
            action, label, scope = ACTIONS[app]
            if target['action'] != action or not target['target']:
                return
        except _ERRORS:
            return
        self.target = target
        self.next_tick = time.monotonic() + .75
        self.note = ''
        spec = lists.Collection(app, [lists.Item(action, label, scope)], 0,
                                lambda i: [('Review ' + scope.lower(), 'read')])
        self.browser = lists.Browser(spec, root=True)

    def collection(self):
        return None

    def close(self):
        self.target = self.browser = self.next_tick = None
        self.clear_review()

    def clear_review(self):
        self.review = self.move = None
        self.lines = []
        self.offset = self.end = 0
        self.page = 1
        self.expires = None
        self.confirm = False
        self.buttons = {}

    def stop(self, note):
        self.close()
        self.note = note

    def refresh(self):
        if not self.target:
            return
        try:
            now = time.monotonic()
            if self.target != _rpc() or (self.expires and now >= self.expires):
                raise ValueError
            self.next_tick = now + .75
        except _ERRORS:
            self.stop(_PRIVATE)

    def read(self):
        action = self.target['action']
        try:
            data = _rpc(self.target['target'], action)
            self.review = data['review']
            self.expires = time.monotonic() + REVIEW_SECONDS
            if action == 'organize':
                self.move = _move(data['paths'])
                self.lines = ['Create ' + str(self.move.destination),
                              'Move the files below. Stop on the first conflict.', '']
                self.lines.extend(str(item.path) for item in self.move.items)
            else:
                if action in PROMPTS:
                    self.lines = [PROMPTS[action], '']
                self.lines.extend(data['text'].split('\n'))
            self.browser.stack.clear()
            self.refresh()
        except _ERRORS:
            if action == 'organize':
                self.stop('Choose files in one folder without an existing Organized folder.')
            elif action == 'next':
                self.stop('No next event available on this day.')
            else:
                self.stop('No readable selection. Check size and privacy. ' + _RETRY)

    def approve(self, view):
        action = self.target['action']
        if action == 'next':
            return
        try:
            if self.move and files.prepare_move(self.move.items, self.move.destination.name) != self.move:
                raise ValueError
            if _rpc(self.target['target'], action, self.review)['approved'] is not True:
                raise ValueError
        except _ERRORS:
            self.stop('Review expired or selection unavailable. ' + _RETRY)
            return
        if self.move:
            try:
                count = files.apply(self.move)
            except (OSError, ValueError) as exc:
                self.stop(str(exc) if isinstance(exc, ValueError) else 'Check the folder in Files.')
                return
            view.append([f'Moved {count} into Organized.'], 'muted')
        self.close()
        return 'back'

    def key(self, view, key):
        if not self.browser:
            return 'back' if key in lists.BACK else None
        if not self.review:
            action = self.browser.key(key)
            if action == 'read':
                self.read()
            elif action == 'back':
                return 'back'
            return
        if key == curses.KEY_MOUSE:
            _, x, y, _, event = curses.getmouse()
            if event & curses.BUTTON1_CLICKED:
                key = self.buttons.get((x, y))
            elif event & (curses.BUTTON4_PRESSED | curses.BUTTON5_PRESSED):
                key = curses.KEY_UP if event & curses.BUTTON4_PRESSED else curses.KEY_DOWN
        if key in (*lists.BACK, *lists.ENTER) or (key == ' ' and not self.confirm):
            self.clear_review()
        elif key in ('\t', curses.KEY_BTAB) and self.target['action'] != 'next':
            self.confirm = not self.confirm
        elif key in (' ', 'apply'):
            return self.approve(view)
        else:
            moves = {curses.KEY_UP: -1, curses.KEY_DOWN: 1, curses.KEY_PPAGE: -self.page,
                     curses.KEY_NPAGE: self.page, curses.KEY_HOME: -self.end, curses.KEY_END: self.end}
            self.offset = max(0, min(self.end, self.offset + moves.get(key, 0)))

    def draw(self, view, put, h, w, age=None):
        if self.next_tick and time.monotonic() >= self.next_tick:
            self.refresh()
        if self.browser and not self.review:
            if not self.browser.stack:
                line = 'Ready · Return to read locally' if w >= 36 else 'Enter to read'
                put(3, 2, line, 'accent')
            return self.browser.draw(view, put, h, w, age)
        self.buttons.clear()
        palette = view.palette
        title = self.target['app'] if self.target else 'Selection unavailable'
        put(0, 2, clip(title, w-4), 'title')
        palette.rail(put, 1, w, age, reviewing=bool(self.review))
        if not self.review:
            lines = list(wrap(self.note, w-4))
            for i, line in enumerate(lines[:h-3]):
                put(i+2, 2, line, 'warning')
            put(h-1, 2, 'Esc Back', 'accent')
        else:
            read_only = self.target['action'] == 'next'
            if read_only:
                caption = 'Next on selected day'
            elif self.move:
                caption = f'Move {len(self.move.items)} · No undo'
            else:
                caption = 'Assistant draft · Save locally without sending' if w >= 52 else 'Assistant draft only'
            put(2, 2, clip(caption, w-4), 'accent')
            rows = [part for line in self.lines for part in wrap(line.expandtabs(4), w-4, True)]
            self.page = max(1, h-5)
            self.end = max(0, len(rows)-self.page)
            self.offset = min(self.offset, self.end)
            for y, row in enumerate(rows[self.offset:self.offset+self.page], 3):
                put(y, 2, row, 'text')
            hint = '↑↓ Scroll · Esc Back' if read_only else 'Tab + Space to apply'
            if not read_only and w >= 44:
                hint = '↑↓ Scroll · Tab + Space to apply'
            put(h-2, 2, hint, 'muted')
            buttons = [(2, 'Done' if read_only else 'Cancel', '\x1b', not self.confirm)]
            if not read_only:
                label = 'Move' if self.move else 'Save draft'
                buttons.append((w-2-len(label), label, 'apply', self.confirm))
            for x, label, key, active in buttons:
                put(h-1, x, label, palette.selection(0) if active else 'accent')
                for col in range(x, x+len(label)):
                    self.buttons[col, h-1] = key
        view.screen.move(h-2, 0)
        view.screen.refresh()
