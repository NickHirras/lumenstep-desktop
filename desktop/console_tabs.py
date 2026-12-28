# SPDX-License-Identifier: GPL-2.0-or-later
"""Own console views and their timers. Only a short list of view names can be restored."""
import curses
from dataclasses import dataclass
import json
import os
from pathlib import Path
import re
import select
import signal
import subprocess
import sys
import time

import console_queue
import console_storage as storage
from console_cli import clean, CHOICES
from console_rich import clip, width

MAX_TABS = 8
VIEWS = ('prompt', 'center', 'status', 'windows', 'apps', 'jobs', 'power', 'network', 'workspace', 'audio', 'layout')
KEYS = {curses.KEY_F7: 'new', curses.KEY_F8: 'next', curses.KEY_F9: 'split',
        curses.KEY_F10: 'zoom', curses.KEY_F12: 'close'}
_NAME = re.compile(r'[\w-][\w -]{0,39}')
ERRORS = (ValueError, OSError, RuntimeError)


def directory(create=False):
    root = Path(os.environ.get('XDG_STATE_HOME') or Path.home()/'.local/state')
    return storage.private_directory(root/'lumenstep'/'console-tabs', 'workspace', create=create)


def names():
    with directory() as fd:
        return storage.names(fd, _NAME.fullmatch, 32, 'workspace')


def saved(action, name, layout=None):
    if not _NAME.fullmatch(name):
        raise ValueError('Use up to 40 letters, numbers, spaces, underscores or dashes.')
    with directory(action == 'save') as fd:
        raw, info = storage.read(fd, name, 'workspace', 4096)
        if action == 'save':
            if raw is not None:
                raise ValueError('Name already in use. Choose another name or remove the saved layout first.')
            if len(storage.names(fd, _NAME.fullmatch, 32, 'workspace')) >= 32:
                raise ValueError('Remove a saved layout first.')
            storage.publish(fd, name, json.dumps(layout).encode())
            return
        if raw is None:
            raise ValueError('No such layout. Use /tabs list.')
        identity = info.st_dev, info.st_ino, info.st_ctime_ns
        if action == 'identity':
            return identity
        if action == 'remove':
            if identity != layout:
                raise ValueError('The saved layout changed. Review it again.')
            os.unlink(name + '.json', dir_fd=fd)
            return
        try:
            data = json.loads(raw)
            if (isinstance(data, list) and 1 <= len(data) <= MAX_TABS and all(
                    isinstance(row, list) and 1 <= len(row) <= 2 and all(v in VIEWS for v in row)
                    for row in data)):
                return (data, identity) if action == 'snapshot' else data
        except (ValueError, RecursionError):
            pass
        raise ValueError('This saved layout is damaged.')


def topic(view):
    if view.dashboard and view.dashboard.topic in VIEWS:
        return view.dashboard.topic
    if getattr(view.panel, 'layout_name', None) in VIEWS:
        return view.panel.layout_name
    return 'prompt'


def busy(view):
    return bool((view.panel and (getattr(view.panel, 'proc', None) or getattr(view.panel, 'running', False)))
                or (view.chat and view.chat.state.get('running'))
                or (view.planner and view.planner.running)
                or (view.compare and view.compare.next_tick))


@dataclass
class Tab:
    panes: list
    focus: int = 0
    zoom: bool = False
    completed: bool = False
    running: bool = False

    @property
    def current(self):
        return self.panes[self.focus]

    def label(self):
        view = self.current
        if view.chat:
            return 'Chat'
        if view.panel:
            return getattr(view.panel, 'tab_title', type(view.panel).__name__)
        return topic(view).capitalize()


class Surface:
    """A clipped region of the same curses screen. Only the owner flushes frames."""
    def __init__(self, root, left, height, columns):
        self.root, self.left, self.size = root, left, (height, columns)

    def getmaxyx(self):
        return self.size

    def erase(self):
        pass

    def refresh(self):
        pass

    def addstr(self, y, x, text, attr):
        self.root.addstr(y+1, x+self.left, text, attr)

    def picture(self, y, x, canvas, grade=0):
        self.root.picture(y+1, x+self.left, canvas, grade)

    def move(self, y, x):
        self.root.move(y+1, x+self.left)

    def __getattr__(self, key):
        return getattr(self.root, key)


class Workspace:
    def __init__(self, first):
        self.root = first.screen
        self.saved_cursor = None
        self.tabs = [Tab([first])]
        self.index = 0
        self.hits = []
        self.divider = None
        self.notice = ''
        self.factory = type(first)
        first.workspace = self

    @property
    def tab(self):
        return self.tabs[self.index]

    def views(self):
        for tab in self.tabs:
            yield from tab.panes

    def create(self, name):
        if name not in VIEWS:
            raise ValueError('Choose a view: ' + ', '.join(VIEWS))
        view = self.factory(self.root)
        view.workspace = self
        if name != 'prompt':
            try:
                view.set_line('/' + name)
                view.submit()
            except ERRORS:
                view.stop()
                raise
        return view

    def insert(self, layout, background=False, restore=False):
        current = self.tab.current
        replace = (restore and len(self.tabs) == len(self.tab.panes) == 1
                   and not (current.rows or current.sessions.name or current.sessions.recent or current.project_root
                            or current.record or current.pending or current.plan_undo))
        if len(layout) + len(self.tabs) - int(replace) > MAX_TABS:
            raise ValueError('Close a tab first. Up to eight can be open.')
        new = []
        try:
            for row in layout:
                tab = Tab([])
                new.append(tab)
                for name in row:
                    tab.panes.append(self.create(name))
        except ERRORS:
            for tab in new:
                for pane in tab.panes:
                    pane.stop()
            raise
        if replace:
            current.stop()
            self.tabs = new
            return new[0]
        self.tabs[self.index+1:self.index+1] = new
        if not background:
            self.index += 1
        return new[0]

    def close(self):
        tab = self.tab
        view = tab.current
        if (view.record or view.trigger or view.pending or view.line or view.planner or view.preferences
                or any(getattr(view.panel, k, None) for k in ('proc', 'draft', 'workflow', 'running'))
                or view.chat and (view.chat.review or view.chat.attachment or view.chat.path_draft is not None)):
            self.notice = 'Finish or cancel the current work before closing.'
            return
        if len(self.tabs) == len(tab.panes) == 1:
            if console_queue.busy(view):
                self.notice = 'Cancel jobs in /dev queue before quitting.'
                return
            return True
        view.stop()
        tab.panes.pop(tab.focus)
        tab.focus, tab.zoom = 0, False
        if not tab.panes:
            self.tabs.pop(self.index)
            self.index = min(self.index, len(self.tabs)-1)

    def command(self, view, verb, args):
        if view.record or view.trigger:
            raise ValueError('Finish recording or disarm the trigger first.')
        view.set_line('')
        if verb == 'bg':
            if len(self.tabs) >= MAX_TABS:
                raise ValueError('Close a tab first.')
            check = Check(args)
            try:
                tab = self.insert([['prompt']], background=True)
            except ERRORS:
                check.close()
                raise
            tab.current.panel = check
            tab.running = True
            return
        if verb == 'split':
            args = ['split', *args]
        return self.navigate(view, args)

    def navigate(self, view, args):
        match args:
            case []:
                view.append([f'{i+1}  {t.label()}' + (' · split' if len(t.panes) == 2 else '')
                             + (' · busy' if any(busy(p) for p in t.panes) else '')
                             for i, t in enumerate(self.tabs)] +
                            ['F7 New   F8 Next   F9 Split or switch pane   F10 Zoom   F12 Close',
                             '/tabs save NAME   /tabs list   /tabs open NAME   /tabs remove NAME'])
            case ['new'] | ['new', _]:
                self.insert([[args[1] if len(args) == 2 else 'prompt']])
            case ['next'] | ['prev']:
                self.index = (self.index + (1 if args[0] == 'next' else -1)) % len(self.tabs)
            case [number] if number.isdecimal() and 1 <= int(number) <= len(self.tabs):
                self.index = int(number)-1
            case ['split'] | ['split', _]:
                if len(self.tab.panes) == 1:
                    self.tab.panes.append(self.create(args[1] if len(args) == 2 else 'prompt'))
                elif len(args) == 2:
                    raise ValueError('Close a pane with F12 before opening another.')
                self.tab.focus = 1-self.tab.focus
            case ['zoom']:
                if len(self.tab.panes) < 2:
                    raise ValueError('Use F9 to split this tab first.')
                self.tab.zoom = not self.tab.zoom
            case ['close']:
                return self.close()
            case ['list']:
                view.append(names() or ['No saved layouts. Use /tabs save NAME.'])
            case ['save', name]:
                saved('save', name, [[topic(v) for v in t.panes] for t in self.tabs])
                view.append(['Saved tab layout. Private views reopen as empty prompts.'])
            case ['open', name]:
                self.insert(saved('open', name), restore=True)
            case ['remove', name]:
                identity = saved('identity', name)

                def remove():
                    saved('remove', name, identity)
                    view.append(['Removed saved layout. Open tabs are unchanged.'])
                view.pending = 'Remove saved layout ' + name, remove
            case _:
                raise ValueError('Use /tabs for navigation or /tabs list for saved layouts.')

    def shortcut(self, key):
        view = self.tab.current
        if view.trigger:
            self.notice = 'Disarm the trigger before switching tabs.'
            return
        return self.navigate(view, [KEYS[key]])

    def draw(self):
        tab = self.tab
        self.hits.clear()
        self.divider = None
        h, w = self.root.getmaxyx()
        if tab.current.in_demo or h < 9 or w < 24 or (len(self.tabs) == len(tab.panes) == 1 and not self.notice):
            tab.current.screen = self.root
            tab.current.draw()
            return
        self.root.erase()
        palette = tab.current.palette
        if len(tab.panes) == 2 and not tab.zoom and w >= 81:
            self.divider = w//2
            for y in range(1, h):
                self.root.addstr(y, self.divider, '│', palette.styles['rule'])
        for i, pane in enumerate(tab.panes):
            if self.divider is None and i != tab.focus:
                continue
            x = self.divider+1 if self.divider and i else 0
            pane.screen = Surface(self.root, x, h-1, self.divider if self.divider and not i else w-x)
            pane.palette = palette
            pane.draw()
            if i == tab.focus:
                cursor = self.root.getyx()
        hint = ('F8 Next  F9 Pane  F12 Close' if w >= 78 else 'F8 Next')
        if queue := console_queue.status(tab.current):
            hint = queue + '   ' + hint if w >= 92 else queue
        if len(tab.panes) == 2:
            hint = f'Pane {tab.focus+1}/2  ' + hint
        if self.notice:
            self.root.addstr(0, 1, clip(clean(self.notice), w-3), palette.styles['warning'])
        else:
            hint = clip(hint, w-17)
            available = w-width(hint)-4 if w >= 48 else w-2
            size = max(11, min(21, available//len(self.tabs)))
            start = max(0, self.index-available//size+1)
            x = 1
            for i in range(start, len(self.tabs)):
                if x+size > available+1:
                    break
                item = self.tabs[i]
                mark = '●' if item.completed else ' '
                if item.running:
                    mark = palette.activity(time.monotonic(), tab.current.sweep.enabled)
                text = clip(f'{mark}{i+1} {item.label()}', size-1)
                self.root.addstr(0, x, text.ljust(size-1), palette.selection(0) if i == self.index else palette.styles['muted'])
                self.hits.append((x, x+size-1, i))
                x += size
            if w >= 48:
                self.root.addstr(0, w-width(hint)-2, hint, palette.styles['accent'])
        self.root.move(*cursor)
        self.root.refresh()

    def mouse(self):
        device, x, y, z, event = curses.getmouse()
        if y == 0:
            if not self.tab.current.trigger and event & (curses.BUTTON4_PRESSED | curses.BUTTON5_PRESSED):
                self.index = (self.index + (-1 if event & curses.BUTTON4_PRESSED else 1)) % len(self.tabs)
                return
            if event & (curses.BUTTON1_CLICKED | curses.BUTTON1_DOUBLE_CLICKED):
                for left, right, index in self.hits:
                    if left <= x < right and not self.tab.current.trigger:
                        self.index = index
            return
        if self.divider:
            if x == self.divider:
                return
            side = int(x > self.divider)
            if side != self.tab.focus:
                if not self.tab.current.trigger and event & (curses.BUTTON1_CLICKED | curses.BUTTON1_DOUBLE_CLICKED):
                    self.tab.focus = side
                return  # A focus click never activates a background control.
            if side:
                x -= self.divider+1
        # Requeue a pane-local event for existing list and dashboard handlers.
        curses.ungetmouse(device, x, y-1, z, event)
        if self.root.get_wch() == curses.KEY_MOUSE:
            return self.tab.current.key(curses.KEY_MOUSE)

    def visible(self, pane):
        return pane is self.tab.current or self.divider is not None and pane in self.tab.panes

    def participants(self):
        for tab in self.tabs:
            for pane in tab.panes:
                if (tab is self.tab or busy(pane) or pane.live or pane.quicklook
                        or pane.background_privacy()):
                    yield pane

    def cursor(self, hide):
        # Visibility belongs to the whole terminal, even with two panes.
        if self.saved_cursor == -1 or hide == (self.saved_cursor is not None):
            return
        try:
            if hide:
                self.saved_cursor = curses.curs_set(0)
            else:
                curses.curs_set(self.saved_cursor)
                self.saved_cursor = None
        except curses.error:
            # Some terminals cannot change cursor visibility.
            self.saved_cursor = -1

    def draw_frame(self):
        self.cursor(getattr(self.tab.current.panel, 'hide_cursor', False) is True)
        for tab in self.tabs:
            running = any(busy(p) for p in tab.panes)
            if tab.running and not running:
                tab.completed = True
            tab.running = running
        self.draw()
        self.tab.completed = False

    def dispatch(self, key):
        view = self.tab.current
        # Sample data owns the entire terminal, including when opened from a split.
        if view.in_demo:
            if key == '\x1b' and view.read_paste():
                return
            return view.key(key)
        if key in KEYS:
            self.notice = ''
            try:
                return self.shortcut(key)
            except ERRORS as exc:
                self.notice = str(exc)
                return
        self.notice = ''
        if key == curses.KEY_MOUSE and isinstance(view.screen, Surface):
            return self.mouse()
        if key == '\x1b' and view.read_paste():
            return
        if view.key(key):
            return self.close()

    def loop(self):
        while True:
            view = self.tab.current
            try:
                console_queue.advance(view)
                self.draw_frame()
                panes = list(self.participants())
                delays = [p.delay(visible=self.visible(p)) for p in panes]
                delays.append(console_queue.delay(view))
                streams = [p.stream for p in panes if p.stream]
                delay = min((ms for ms in delays if ms >= 0), default=-1)
                # Keep curses in charge of buffered keys, resize and mouse input.
                # A quiet stream should not repaint all panes ten times a second.
                deadline = time.monotonic() + delay/1000 if delay >= 0 else None
                while True:
                    self.root.timeout(100 if streams and (delay < 0 or delay > 100) else delay)
                    try:
                        key = self.root.get_wch()
                        break
                    except curses.error:
                        key = None
                        if not streams or select.select(streams, [], [], 0)[0]:
                            break
                        if deadline is not None:
                            delay = round((deadline-time.monotonic())*1000)
                            if delay <= 0:
                                break
                hidden = view.hide_suggestions
                if view.prompt_active and key is not None:
                    view.refresh_completion_privacy()
                if hidden != view.hide_suggestions and key in ('\n', '\r', curses.KEY_ENTER, curses.KEY_MOUSE):
                    continue
                if key is not None and self.dispatch(key):
                    return 0
                # A desk creates its tabs before applying the scene. Refresh
                # the foreground prompt on focus, without polling idle tabs.
                if self.tab.current is not view:
                    view.file_context = None
                    self.tab.current.private_check = self.tab.current.check_at = 0
                    if topic(self.tab.current) == 'prompt':
                        self.tab.current.status()
                for pane in list(self.participants()):
                    try:
                        pane.advance()
                    except ERRORS as exc:
                        pane.error(exc)
            except KeyboardInterrupt:
                view.key('\x03')
            except ERRORS as exc:
                view.error(exc)

    def stop(self):
        self.cursor(False)
        console_queue.stop(self.tab.current)
        for pane in self.views():
            pane.stop()


class Check:
    """Run only read-only diagnostics. Keep output bounded, in memory, and off the prompt."""
    def __init__(self, args):
        if args not in (['doctor'], ['packages']) and not (
                len(args) == 2 and args[0] == 'doctor' and args[1] in CHOICES['doctor']):
            raise ValueError('Use /bg doctor [TOPIC] or /bg packages.')
        launcher = Path(__file__).with_name('lumen')
        self.tab_title = args[0].capitalize()
        self.title = ' '.join(args)
        self.status = 'Running'
        self.data = bytearray()
        self.offset = 0
        self.next_tick = time.monotonic()
        self.end = self.next_tick + 30
        self.proc = subprocess.Popen([sys.executable, '-IB', launcher if launcher.exists() else '/usr/bin/lumen', *args],
                                     stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                     start_new_session=True)
        os.set_blocking(self.proc.stdout.fileno(), False)

    def close(self):
        if self.proc:
            if self.proc.poll() is None:
                try:
                    os.killpg(self.proc.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
            self.proc.wait()
            self.proc.stdout.close()
            self.proc = self.next_tick = None

    def refresh(self):
        chunk = self.proc.stdout.read(16384)
        if chunk:
            self.data.extend(chunk)
        self.next_tick = time.monotonic() + .1
        if len(self.data) > 131072 or time.monotonic() >= self.end:
            self.status = 'Stopped · output or time limit'
            self.close()
        elif chunk == b'' and self.proc.poll() is not None:
            self.status = 'Completed' if not self.proc.returncode else 'Failed'
            self.close()

    def collection(self):
        return None

    def key(self, view, key):
        if key in ('\x1b', '\x03', '\x04'):
            return 'back'
        if key == curses.KEY_MOUSE:
            event = curses.getmouse()[-1]
            if event & curses.BUTTON4_PRESSED:
                key = curses.KEY_UP
            elif event & curses.BUTTON5_PRESSED:
                key = curses.KEY_DOWN
        self.offset += {curses.KEY_UP: -1, curses.KEY_DOWN: 1, curses.KEY_PPAGE: -8, curses.KEY_NPAGE: 8}.get(key, 0)

    def draw(self, view, put, h, w, age=None):
        from console_rich import wrap
        put(0, 2, f'/{self.title}   ·   {self.status}', 'title')
        view.palette.rail(put, 1, w, age)
        if self.proc:
            view.palette.stream(put, w, self.next_tick, view.sweep.enabled)
        lines = [part for line in self.data.decode('utf-8', 'replace').splitlines()
                 for part in wrap(clean(line), w-4)]
        self.offset = max(0, min(self.offset, len(lines)-h+5))
        for i, line in enumerate(lines[self.offset:self.offset+h-5], 3):
            put(i, 2, line)
        put(h-2, 2, ('Esc Cancel' if self.proc else 'Esc Back') + '   ↑↓ Scroll', 'accent')
        view.screen.move(h-2, 0)
        view.screen.refresh()
