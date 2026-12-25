# SPDX-License-Identifier: GPL-2.0-or-later
"""A pane-local navigator. Only fixed destinations, no command text or private labels."""
import curses
import time

import console_art
import console_queue
from console_rich import clip, width

_LINKS = (
    ('Home', 'home'), ('Today', 'today'), ('Inbox', 'inbox'),
    ('Center', 'center'), ('Windows', 'windows'), ('Files', 'files'),
    ('Find', 'find'), ('Context', 'context'), ('Chats', 'chats'),
    ('Developer', 'dev'), ('Build queue', 'dev queue'), ('Activity', 'activity'),
    ('App selection', 'selection'), ('Models', 'models'), ('Automate', 'automate'),
    ('Tour', 'tour'), ('Sample desktop', 'demo'), ('Favorites', 'favorites'), ('Themes', 'themes'),
)
_GROUPS = {0: 'Overview', 3: 'Desktop', 7: 'Assistant', 9: 'Tools', 15: 'Explore'}
_COLUMNS = 25


def draw_bar(view, put, y, w):
    """Use existing snapshots and pane state, with no extra polls at an idle prompt."""
    import console_tabs

    def button(x, label, key, style):
        put(y, x, label, style)
        for col in range(x, x+width(label)):
            view.footer_keys[col, y] = key

    right = w-2
    jobs = view.sidebar.counts.get('center')
    running = sum(console_tabs.busy(p) for p in view.workspace.views()) if view.workspace else 0
    for count, label, action in ((jobs, 'job', '/jobs'), (running, 'busy pane', '/tabs')):
        if count:
            text = f'{count} {label}' + ('s' if int(count) != 1 else '')
            if right-width(text) >= 8:
                right -= width(text)
                button(right, text, action, 'accent')
                right -= 2
    button(2, '★', '/favorites', 'accent')
    x = 5
    for i, action in enumerate(view.prefs['shortcuts'], 2):
        if not action:
            continue
        label = 'New chat' if action == '/chat new' else action[1:].capitalize()
        if x+width(label)+3 > right:
            break
        key = curses.KEY_F0 + i
        button(x, f'F{i} ', key, view.palette.ink((i-2)/4))
        button(x+3, label, key, 'muted')
        x += width(label)+5


class Sidebar:
    def __init__(self):
        self.mode = 'auto'
        self.focus = False
        self.index = self.first = 0
        self.left = None
        self.hits = {}
        self.counts = {}
        self.origin = ''

    def update(self, state):
        self.counts = {}
        if state.get('sharing') is not False or state.get('redacted') or state.get('locked') or state.get('protected'):
            self.origin = ''
            return
        for name, key in (('windows', 'window_count'), ('inbox', 'new'), ('center', 'job_count')):
            value = state.get(key)
            if type(value) is int and value > 0:
                self.counts[name] = str(value)

    def configure(self, args):
        if not args:
            self.focus = True
        elif args in (['show'], ['hide'], ['auto']):
            self.mode, self.focus = args[0], False
        else:
            raise ValueError('Use /sidebar [show|hide|auto].')

    @staticmethod
    def available(view, *, drawing=False):
        return not ((view.line and not drawing) or view.diagnosis or view.pending or view.record or view.chat or view.planner or view.quicklook
                    or view.picker or view.preferences or view.shortcuts or view.live or view.search is not None
                    or view.browser or view.image_view or view.remotes or view.compare or view.results
                    or view.browsing or view.library or getattr(view.panel, 'custom', False)
                    or view.panel and not getattr(view.panel, 'layout_name', None)
                    or view.dashboard and view.dashboard.monitor and view.dashboard.monitor.mode != 'overview')

    def draw(self, view, put, h, w, age):
        self.hits.clear()
        self.left = None
        if h < 7 or w < 24 or not self.available(view, drawing=True):
            self.focus = False
            return w
        if view.line:
            self.focus = False
        docked = h >= 22 and w >= 89 and (self.focus or self.mode == 'show'
                                         or w >= 120 and self.mode == 'auto')
        if not self.focus and not docked:
            return w
        left = self.left = w-_COLUMNS if docked else 0
        cells = min(w-left-3, 38)
        palette = view.palette
        active = view.dashboard.topic if view.dashboard else getattr(view.panel, 'layout_name', None)
        if docked:
            for y in range(h-3):
                put(y, left, '│', 'rule')
        x = left+2
        put(0, x, 'Navigate' if self.focus else 'F11  Navigate', 'title')
        if docked:
            put(0, w-5, ' › ', 'accent')
        for col in range(cells):
            put(1, x+col, '─', palette.ink(col/cells, console_art.glow(age, col/cells)))
        groups = h >= len(_LINKS) + len(_GROUPS) + 6
        page = min(len(_LINKS), h-6-(len(_GROUPS) if groups else 0))
        self.first = max(0, min(max(self.first, self.index-page+1), self.index, len(_LINKS)-page))
        y = 2
        for i in range(self.first, min(self.first+page, len(_LINKS))):
            label, verb = _LINKS[i]
            if groups and i in _GROUPS:
                put(y, x, _GROUPS[i], palette.ink(i/len(_LINKS)))
                y += 1
            selected = self.focus and i == self.index
            mark = '› ' if selected else '• ' if verb == active else '  '
            style = palette.selection(0) if selected else 'accent' if verb == active else 'text'
            count = self.counts.get(verb, '')
            if verb == 'activity' and view.activity:
                count = str(len(view.activity))
            if verb == 'dev queue' and console_queue.busy(view):
                count = palette.activity(time.monotonic(), view.sweep.enabled)
            put(y, x, (mark+label).ljust(cells-width(count))+count, style)
            self.hits[y] = i
            y += 1
        if page < len(_LINKS) and h >= 9:
            arrows = ('↑' if self.first else '') + ('↓' if self.first+page < len(_LINKS) else '')
            put(h-4, x, f'{arrows}  {self.first+1}–{self.first+page} of {len(_LINKS)}', 'muted')
        if self.focus:
            put(h-2, x, clip('↑↓ Move  Enter Open', cells), 'accent')
            put(h-1, x, 'Esc Back', 'muted')
        elif y+2 < h-3:
            if queue := console_queue.status(view):
                put(y+1, x, clip(queue, cells), 'accent')
                palette.progress(put, y+2, x, cells, None, tick=time.monotonic(), moving=view.sweep.enabled)
            elif view.activity:
                last = view.activity[0]
                mark, style = console_art.outcome(last.status)
                put(y+1, x, 'Latest activity', 'muted')
                put(y+2, x, clip(mark+' '+last.status, cells), style)
            elif not view.dashboard and not view.panel and not view.line:
                put(y+1, x, 'Ctrl+P  Palette', 'muted')
                put(y+2, x, 'F1      Shortcuts', 'muted')
                self.hits[y+1] = '\x10'
                self.hits[y+2] = curses.KEY_F1
        return left

    def key(self, view, key):
        if key == curses.KEY_F11 and self.available(view):
            self.focus = not self.focus
            view.sweep.trigger()
            return True
        if key == curses.KEY_MOUSE and self.left is not None:
            event = curses.getmouse()
            _, x, y, _, buttons = event
            if x < self.left:
                if self.focus:
                    self.focus = False
                    return True
                if not view.dashboard and not view.panel:
                    view.mouse(event)
                    return True
                curses.ungetmouse(*event)
                view.screen.get_wch()
                return False
            if not self.available(view):
                return True
            if buttons & (curses.BUTTON4_PRESSED | curses.BUTTON5_PRESSED):
                self.focus = True
                key = curses.KEY_UP if buttons & curses.BUTTON4_PRESSED else curses.KEY_DOWN
            elif buttons & (curses.BUTTON1_CLICKED | curses.BUTTON1_DOUBLE_CLICKED):
                if y == 0 and self.left and x >= self.left+20:
                    self.mode, self.focus = 'hide', False
                    return True
                if y == 0:
                    self.focus = not self.focus
                    view.sweep.trigger()
                    return True
                if y not in self.hits:
                    return True
                if self.hits[y] in ('\x10', curses.KEY_F1):
                    view.key(self.hits[y])
                    return True
                self.index = self.hits[y]
                self.focus = True
                key = '\n'
            else:
                return True
        if not self.focus:
            return False
        if key in ('\x1b', '\x03', '\x04', curses.KEY_LEFT):
            self.focus = False
        elif key in ('\n', '\r', curses.KEY_ENTER):
            self.focus = False
            if self.available(view):
                view.open_destination(_LINKS[self.index][1])
        else:
            moves = {curses.KEY_DOWN: self.index+1, curses.KEY_UP: self.index-1,
                     curses.KEY_HOME: 0, curses.KEY_END: len(_LINKS)-1,
                     curses.KEY_NPAGE: self.index+len(self.hits), curses.KEY_PPAGE: self.index-len(self.hits)}
            self.index = max(0, min(len(_LINKS)-1, moves.get(key, self.index)))
        view.sweep.trigger()
        return True
