# SPDX-License-Identifier: GPL-2.0-or-later
"""Private, local notification search and single-item dismissal."""
import curses
import os
import re
import time

import console_cli
import console_lists as lists
from console_rich import clip, wrap
from terminal_mcp import redact_terminal_scrollback


_FILTERS = ('All', 'Missed', 'Needs attention', 'New', 'Later', 'Quiet', 'Earlier')
_CHANGED = 'Changed · select again'
_ERRORS = (OSError, ValueError, RuntimeError, KeyError, TypeError, AttributeError)
_MISSED = re.compile(
    r'what (?:notifications |alerts )?did i miss (?:while|when|during) '
    r'(?:(?:my )?(?:notifications|alerts) (?:were|are) (?:silenced|silent|muted|quiet|paused|off)'
    r'|(?:i was )?focused|(?:in |my )?(?:focus session|quiet time|quiet mode|do not disturb|dnd)(?: was on)?)', re.I)
_SEARCH = re.compile(
    r'(?:show|list|find|search|open|check|browse)(?: me| for)? (?:my |the )?(missed )?'
    r'(?:notifications?|alerts?|notification (?:history|inbox))(?: (?:from|about|for|containing|matching) (.+))?', re.I)


def request(raw):
    """Recognize explicit history requests without consuming /notifications or quiet timers."""
    if not raw or raw.startswith('/') or not raw.isprintable():
        return None
    text = re.sub(r'^(?:(?:could|can|would) you )?(?:please )?', '', ' '.join(raw.split()), flags=re.I)
    text = text.rstrip('?.!')
    if _MISSED.fullmatch(text):
        return ['missed']
    if match := _SEARCH.fullmatch(text):
        missed, query = match.groups()
        return (['missed'] if missed else []) + ([query] if query else [])


def route(view, raw):
    args = request(raw)
    if args is None:
        return False
    view.actions = []
    view.matches = view.file_context = view.last = view.last_result = None
    view.set_line('')
    view.panel = Inbox(view, args)
    view.sweep.trigger()
    return True


def _rpc(*args):
    if os.getenv('LUMEN_MCP_SESSION_TOKEN'):
        raise RuntimeError
    data = console_cli.rpc(['_inbox', *args])
    if any(data.get(k) for k in ('redacted', 'sharing', 'locked', 'offline', 'unavailable', 'error')):
        raise RuntimeError
    return data


def _valid_query(text):
    return len(text) <= 128 and text.isprintable() and redact_terminal_scrollback(text) == text


class Inbox:
    tab_title = 'Inbox'

    def __init__(self, view, args):
        if view.record:
            raise ValueError('Finish recording before opening Inbox.')
        self.close()
        if args and args[0].casefold() == 'missed':
            self.scope = 'Missed'
            args = args[1:]
        query = ' '.join(args)
        if not _valid_query(query):
            raise ValueError('Use a short search without credentials.')
        self.refresh(admit=True)
        if self.browser and query:
            self.browser.filter(query)

    def collection(self):
        # Own the browser so privacy loss revokes menus and the filter as well.
        return None

    def close(self):
        self.rows = {}
        self.missed = set()
        self.browser = self.next_tick = self.detail = self.review = None
        self.note = ''
        self.scope = 'All'
        self.offset = self.pending = 0
        self.page = 1
        self.dnd = False

    def _spec(self):
        items = []
        for key, row in self.rows.items():
            section = row['section']
            if self.scope == 'Missed':
                if key not in self.missed:
                    continue
            elif self.scope not in ('All', section):
                continue
            label = row['app'] + ' · ' + (row['summary'] or 'Notification')
            info = section + ' · ' + row['when']
            items.append(lists.Item(key, label, info, row['body']))

        def actions(i):
            result = [('Details', 'details')]
            if self.rows[items[i].id]['section'] != 'Needs attention':
                result.append(('Dismiss…', 'dismiss'))
            return result

        return lists.Collection(self.scope, items, 0, actions)

    def refresh(self, *, admit=False):
        try:
            snapshot = _rpc()
            order = snapshot['order']
            self.missed = set(snapshot['missed'])
            self.dnd = snapshot['dnd']
            # Keep the reading position stable. Only admit additions on demand.
            missing = [key for key in order if key not in self.rows]
            if admit or not self.browser:
                while missing:
                    page = _rpc('read', *missing[:48])
                    if not 0 < page['consumed'] <= min(48, len(missing)):
                        raise ValueError
                    self.rows.update(page['rows'])
                    del missing[:page['consumed']]
            self.rows = {key: self.rows[key] for key in order if key in self.rows}
            self.pending = len(order) - len(self.rows)
            spec = self._spec()
            if not self.browser:
                self.browser = lists.Browser(spec, root=True)
            else:
                selected = self.browser.selected
                self.browser.update(spec)
                if selected and not self.browser.selected:
                    self.detail = self.review = None
                    self.note = _CHANGED
                elif admit and not selected and self.browser.visible:
                    self.browser.move(0)
            self.next_tick = time.monotonic() + .75
        except _ERRORS:
            self.close()

    def paste(self, text):
        b = self.browser
        if b and not (b.stack or self.detail or self.review):
            query = b.query + console_cli.clean(text)
            if _valid_query(query):
                b.filter(query)
            else:
                self.note = 'Check pasted search'

    def _approve(self):
        key, self.review = self.review, None
        try:
            dismissed = _rpc('dismiss', key)['dismissed']
        except _ERRORS:
            self.close()
            return
        self.detail = None
        self.refresh()
        if self.browser:
            self.note = 'Dismissed' if dismissed else _CHANGED

    def _scroll(self, key):
        if key == curses.KEY_MOUSE:
            event = curses.getmouse()[-1]
            if event & curses.BUTTON4_PRESSED:
                key = curses.KEY_UP
            elif event & curses.BUTTON5_PRESSED:
                key = curses.KEY_DOWN
        positions = {curses.KEY_UP: self.offset-1, curses.KEY_DOWN: self.offset+1,
                     curses.KEY_PPAGE: self.offset-self.page, curses.KEY_NPAGE: self.offset+self.page,
                     curses.KEY_HOME: 0, curses.KEY_END: 10000}
        self.offset = max(0, positions.get(key, self.offset))

    def key(self, view, key):
        b = self.browser
        if not b:
            if key in lists.BACK:
                return 'back'
            if key == '\x12':
                self.refresh(admit=True)
            return
        self.note = ''
        if self.review:
            if key in lists.BACK or key == 'n':
                self.review = None
            elif key == 'y':
                self._approve()
            else:
                self._scroll(key)
            return
        if self.detail and key in lists.BACK:
            self.detail = None
            return
        if key == '\x12':
            self.refresh(admit=True)
            return
        if key == curses.KEY_DC and not b.stack and b.selected:
            action = 'dismiss'
        elif self.detail:
            self._scroll(key)
            return
        elif not b.stack and key in ('\t', curses.KEY_BTAB):
            step = 1 if key == '\t' else -1
            self.scope = _FILTERS[(_FILTERS.index(self.scope)+step) % len(_FILTERS)]
            b.update(self._spec(), reset=True)
            return
        else:
            action = b.key(key)
        if action == 'back':
            return 'back'
        if action in ('details', 'dismiss'):
            b.stack.clear()
            self.offset = 0
            if action == 'details':
                self.detail = b.selected
            elif self.rows[b.selected]['section'] != 'Needs attention':
                self.review = b.selected
            else:
                self.note = 'Review in Notifications'

    def draw(self, view, put, h, w, age=None):
        b = self.browser
        if b and not (self.detail or self.review):
            b.spec.title = 'Inbox · ' + self.scope if w >= 36 else self.scope
            if not b.stack:
                line = 'Tab Filter' if w >= 36 else 'Tab'
                if self.scope == 'Missed':
                    period = 'While quiet' if self.dnd else 'Last quiet period' if w >= 36 else 'Last quiet'
                    line += ' · ' + period
                if self.note:
                    line = self.note
                if self.pending:
                    new = f'Ctrl+R Show {self.pending} new'
                    line = f'{self.note}   {new}' if self.note and w >= 52 else new
                elif not self.note and w >= 76:
                    line += '   Ctrl+R Refresh'
                    if b.selected and self.rows[b.selected]['section'] != 'Needs attention':
                        line += '   Del Review dismissal'
                put(3, 2, clip(line, w-4), 'accent')
                if not b.visible and not b.query:
                    hint = 'Tab Other filters' if self.scope != 'All' else 'Ctrl+R Refresh'
                    put(5, 2, clip(hint, w-4), 'muted')
            return b.draw(view, put, h, w, age)
        palette = view.palette
        palette.rail(put, 1, w, age, reviewing=bool(self.review))
        palette.rail(put, h-3, w, age, reviewing=bool(self.review))
        if not b:
            put(0, 2, 'Inbox hidden', 'title')
            for i, line in enumerate(wrap('Check screen sharing and desktop access.', w-4)):
                put(3+i, 2, line, 'muted')
            hint, footer = 'Ctrl+R Retry', 'Esc Back'
        else:
            row = self.rows[self.review or self.detail]
            title = 'Dismiss this alert?' if self.review else 'Inbox · Details'
            put(0, 2, title, 'title')
            put(2, 2, clip(row['app'], w-4), 'accent')
            meta = row['section'] + ' · ' + row['when']
            if row['back']:
                meta += ' · Back ' + row['back']
            lines = [(line, role) for value, role in ((meta, 'muted'), (row['summary'], 'title'),
                                                      (row['body'], 'text')) for line in wrap(value, w-4)]
            self.page = h-7
            self.offset = min(self.offset, max(0, len(lines)-self.page))
            for i, (line, role) in enumerate(lines[self.offset:self.offset+self.page]):
                put(4+i, 2, line, role)
            hint = '↑↓ Scroll   Esc Back'
            footer = 'Review in Notifications' if row['section'] == 'Needs attention' else 'Del Dismiss…'
            if self.review:
                hint, footer = 'y Dismiss · Esc Keep', 'History only'
                if w >= 60:
                    footer = 'Removes this notification from history only.'
        put(h-2, 1, clip(hint, w-3), 'accent')
        put(h-1, 1, clip(footer, w-3), 'muted')
        view.screen.move(h-2, 0)
        view.screen.refresh()
