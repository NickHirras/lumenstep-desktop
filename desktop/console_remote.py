# SPDX-License-Identifier: GPL-2.0-or-later
"""Explicit SSH destinations. No discovery, arbitrary shell commands or stored credentials."""
import curses
from console_lists import Collection, Item
import json
import os
from pathlib import Path
import re
import select
import signal
import subprocess
import time

import console_local
import console_storage as storage
from console_cli import clean
from console_rich import clip, wrap

_NAME = re.compile(r'[a-zA-Z0-9][a-zA-Z0-9_-]{0,31}')
_DEST = re.compile(r'(?:[a-zA-Z0-9_][a-zA-Z0-9_.-]{0,63}@)?[a-zA-Z0-9][a-zA-Z0-9_.-]{0,252}')
_LIMIT = 128 * 1024
_CHECKS = {'1': 'storage', '2': 'power', '3': 'network', '4': 'packages'}
_USAGE = 'Use /remote, /remote add NAME [USER@]HOST, /remote remove NAME or /remote doctor NAME [TOPIC].'
_CHANGED = 'The destination changed. Reopen /remote to review it.'


def _folder(create=False):
    base = Path(os.getenv('XDG_CONFIG_HOME') or Path.home()/'.config')
    return storage.private_directory(base/'lumenstep'/'remotes', 'remote', create=create)


def _read(fd, name):
    if not _NAME.fullmatch(name):
        raise ValueError('Choose a short machine name using letters, digits, dashes or underscores.')
    raw, _ = storage.read(fd, name, 'remote', 512)
    if raw is None:
        raise ValueError('Unknown machine. Use /remote to see saved destinations.')
    try:
        dest = json.loads(raw)
    except (UnicodeError, ValueError, RecursionError):
        dest = None
    if not isinstance(dest, str) or not _DEST.fullmatch(dest):
        raise ValueError(f'Invalid SSH destination for {name}.')
    return dest


def machines():
    with _folder() as fd:
        return {n: _read(fd, n) for n in storage.names(fd, _NAME.fullmatch, 32, 'remote')}


def change(args):
    if len(args) == 3 and args[0] == 'add':
        _, name, dest = args
        if not _NAME.fullmatch(name) or not _DEST.fullmatch(dest):
            raise ValueError('Use a short name and a hostname or SSH alias, optionally prefixed with user@.')
        adding = True
    elif len(args) == 2 and args[0] == 'remove':
        _, name = args
        with _folder() as fd:
            dest = _read(fd, name)
        adding = False
    else:
        raise ValueError(_USAGE)

    def apply():
        with _folder(create=adding) as fd:
            if adding:
                if len(storage.names(fd, _NAME.fullmatch, 32, 'remote')) >= 32:
                    raise ValueError('Remove a machine first. Up to 32 can be saved.')
                try:
                    storage.publish(fd, name, json.dumps(dest).encode())
                except FileExistsError:
                    raise ValueError('That machine name is already in use.') from None
            else:
                if _read(fd, name) != dest:
                    raise ValueError(_CHANGED)
                os.unlink(name + '.json', dir_fd=fd)
        return dict(lines=[('Saved ' if adding else 'Removed ') + name + '.'], actions=[('/remote', 'Machines')])

    action = 'Save' if adding else 'Remove'
    return dict(lines=[f'{action} {name} · {dest}', 'Only the local bookmark changes.'],
                actions=[], confirm=action + ' machine', apply=apply)


def command(name, dest, query):
    if os.getenv('LUMEN_MCP_SESSION_TOKEN'):
        raise ValueError('Remote access is unavailable in agent sessions.')
    if os.getenv('LUMEN_DESKTOP') or os.getenv('LUMEN_INSTALLED'):
        from console_cli import rpc
        state = rpc(['status'])
        if not state.get('personal') or state.get('sharing'):
            raise ValueError('Use SSH from a personal desktop when screen sharing is off.')
    if query not in ([], ['status'], ['doctor']) and not (
            len(query) == 2 and query[0] == 'doctor' and query[1] in console_local.TOPICS):
        raise ValueError(_USAGE)
    with _folder() as fd:
        if _read(fd, name) != dest:
            raise ValueError(_CHANGED)
    # OpenSSH combines the command words on the remote side. Only constants
    # from the allowlist above are permitted after the destination.
    # A shared master could reuse an earlier session's forwarding settings.
    return ['/usr/bin/ssh', '-T' if query else '-t', '-S', 'none', '-a', '-x', '-oClearAllForwardings=yes',
            '-oStrictHostKeyChecking=yes', '-oConnectTimeout=6', '-oEscapeChar=none',
            *(['-oBatchMode=yes'] if query else []), '--', dest, '/usr/bin/lumen',
            *query, *(['--json'] if query else [])]


class Probe:
    """One cancellable, size-limited check. Share the same path between CLI and TUI."""
    def __init__(self, name, dest, query):
        self.end = time.monotonic() + 15
        self.buffer = bytearray()
        self.proc = subprocess.Popen(command(name, dest, query), stdin=subprocess.DEVNULL,
                                     stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                                     start_new_session=True)
        os.set_blocking(self.proc.stdout.fileno(), False)

    def close(self):
        if self.proc.poll() is None:
            try:
                os.killpg(self.proc.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            self.proc.wait()
        self.proc.stdout.close()

    def poll(self):
        if time.monotonic() >= self.end:
            raise ValueError('The SSH check timed out. Check the connection and try again.')
        part = self.proc.stdout.read(16384)
        if part:
            self.buffer.extend(part)
            if len(self.buffer) > _LIMIT:
                raise ValueError('The remote report is too large. Choose a single doctor topic.')
        if part != b'' or self.proc.poll() is None:
            return
        if self.proc.returncode == 255:
            raise ValueError('SSH failed. Verify the host key and key-based login in Terminal first.')
        if self.proc.returncode == 127:
            raise ValueError('Install LumenStep on the remote machine first.')
        try:
            report = json.loads(self.buffer)
        except (ValueError, RecursionError, UnicodeError):
            report = None
        if isinstance(report, dict) and isinstance(report.get('error'), str):
            raise ValueError('Remote error · ' + clean(report['error'])[:250])
        lines = report.get('lines') if isinstance(report, dict) else None
        if self.proc.returncode or not isinstance(lines, list) or not all(isinstance(s, str) for s in lines):
            raise ValueError('Expected a Lumen JSON report. Check the remote installation and login scripts.')
        report['lines'] = [clean(s) for s in lines]
        return report


def request(args):
    if len(args) not in (2, 3) or args[0] not in ('doctor', 'status', 'connect'):
        raise ValueError(_USAGE)
    verb, name, *topic = args
    if topic and (verb != 'doctor' or topic[0] not in console_local.TOPICS):
        raise ValueError('Use /remote doctor NAME followed by a topic from /help doctor.')
    with _folder() as fd:
        dest = _read(fd, name)
    return name, dest, [] if verb == 'connect' else [verb, *topic]


def handle(args):
    if not args or args == ['list']:
        hosts = machines()
        return dict(machines=hosts, lines=[f'{n}   {d}' for n, d in hosts.items()] or
                    ['No machines saved. Use /remote add NAME HOST inside Lumen.'])
    name, dest, query = request(args)
    if not query:
        raise ValueError('Use /remote connect NAME inside Lumen to review the connection.')
    probe = Probe(name, dest, query)
    try:
        while (report := probe.poll()) is None:
            select.select([probe.proc.stdout], [], [], .1)
    finally:
        probe.close()
    return dict(machine=name, destination=dest, query=query, report=report,
                lines=[f'{name} · {dest}', *report['lines']])


class Remotes:
    def __init__(self, args):
        self.hosts = machines()
        self.names = list(self.hosts)
        self.index = self.scroll = 0
        self.reports = {}
        self.probe = self.next_tick = self.review = None
        self.cells = {}
        self.page = 1
        self.review_visible = False
        if args and args != ['list']:
            name, dest, query = request(args)
            if self.hosts.get(name) != dest:
                raise ValueError(_CHANGED)
            self.index = self.names.index(name)
            self.start(query)

    @property
    def name(self):
        return self.names[self.index]

    def close(self):
        if self.probe:
            self.probe.close()
        self.probe = self.next_tick = None

    def start(self, query):
        dest = self.hosts[self.name]
        self.scroll = 0
        if not query:
            self.review_visible = False
            self.review = f'Open Lumen on {self.name} via SSH to {dest}? Commands will run there. Ctrl+D returns here.'
            return
        self.query = ' '.join(query)
        self.probe = Probe(self.name, dest, query)
        self.reports[self.name] = ['Checking ' + ' '.join(query) + '…']
        self.next_tick = time.monotonic()

    def refresh(self):
        try:
            report = self.probe.poll()
            if report is None:
                self.next_tick = time.monotonic() + .08
                return
            self.reports[self.name] = [self.query.capitalize() + time.strftime('  ·  %H:%M:%S'), *report['lines']]
        except (ValueError, OSError) as error:
            self.reports[self.name] = [str(error)]
        self.close()

    def collection(self):
        if self.review or self.probe:
            return
        rows = [Item(name, name, self.hosts[name]) for name in self.names]
        checks = [(topic.title(), key) for key, topic in _CHECKS.items()]
        return Collection('SSH machines', rows, self.index,
                          lambda i: [('Check', 'd'), ('Status', 's'), ('Connect…', 'c'), ('Check service', checks)],
                          'adsc1234')

    def key(self, key):
        if key in ('\x1b', '\x03', '\x04'):
            if self.probe:
                self.close()
                self.reports[self.name] = ['Check canceled.']
            elif self.review:
                self.review = None
            else:
                return 'back'
        elif self.review:
            if key == 'y' and self.review_visible:
                self.review = None
                return command(self.name, self.hosts[self.name], [])
        elif self.probe:
            return
        elif key == 'a':
            return 'add'
        elif self.names:
            if key == curses.KEY_MOUSE:
                _, x, y, _, button = curses.getmouse()
                if button & (curses.BUTTON1_CLICKED | curses.BUTTON1_DOUBLE_CLICKED) and y in self.cells and x < self.edge:
                    self.index, self.scroll = self.cells[y], 0
                    if button & curses.BUTTON1_DOUBLE_CLICKED:
                        return self.key('\n')
                elif button & (curses.BUTTON4_PRESSED | curses.BUTTON5_PRESSED):
                    if x < self.edge:
                        self.index = max(0, min(len(self.names)-1,
                                               self.index + (-1 if button & curses.BUTTON4_PRESSED else 1)))
                        self.scroll = 0
                    else:
                        self.scroll += -3 if button & curses.BUTTON4_PRESSED else 3
            elif key in (curses.KEY_UP, curses.KEY_DOWN):
                self.index = (self.index + (1 if key == curses.KEY_DOWN else -1)) % len(self.names)
                self.scroll = 0
            elif key in (curses.KEY_NPAGE, curses.KEY_PPAGE):
                self.scroll += self.page if key == curses.KEY_NPAGE else -self.page
            elif key in _CHECKS:
                self.start(['doctor', _CHECKS[key]])
            elif key in ('\n', '\r', curses.KEY_ENTER, 'd', 's', 'c'):
                self.start([] if key == 'c' else ['status' if key == 's' else 'doctor'])

    def draw(self, view, put, h, w, age=None):
        self.cells.clear()
        from console_art import glow
        palette = view.palette
        put(0, 2, 'lumen   /   SSH machines', 'title')
        for i, ch in enumerate('lumen'):
            put(0, 2+i, ch, palette.ink(i/4))
        if self.names and w >= 40:
            put(0, w-10, f'{self.index+1:2} / {len(self.names)}', 'muted')
        put(1, 1, '─' * (w-3), 'rule')
        row, x = 2, 2
        self.review_visible = False
        if self.review:
            lines = list(wrap(self.review, w-4))
            self.review_visible = len(lines) <= h-5
            if not self.review_visible:
                lines = list(wrap('Enlarge to review the full destination.', w-4))
            hint = 'y Open   Esc Cancel' if self.review_visible else 'Esc Cancel'
        elif self.names:
            split = w >= 78 and h >= 16
            self.edge = min(w//3, 36) if split else w-1
            count = min(len(self.names), h-6 if split else max(1, (h-7)//3))
            first = max(0, self.index-count+1)
            if split:
                put(row, 2, 'SAVED MACHINES', 'muted')
                row += 2
            for i in range(first, first+count):
                n = self.names[i]
                self.cells[row] = i
                label = n if split else f'{n}   {self.hosts[n]}'
                active = i == self.index
                if active:
                    put(row, 1, '▌', palette.ink(.15, glow(age, .12)))
                value = ('› ' if active else '  ') + label
                put(row, 2, clip(value.ljust(self.edge-3), self.edge-3),
                    palette.selection(0) if active else 'text')
                row += 1
            if split:
                for y in range(2, h-3):
                    put(y, self.edge, '│', 'rule')
                x, row = self.edge+3, 2
                put(row, x, self.name, 'title')
                row += 1
            else:
                put(row, 1, '─' * (w-3), 'rule')
                row += 1
            cols = w-x-2
            detail = self.reports.get(self.name)
            if detail is None:
                detail = ['Return  Run a health check', 's       Desktop status', 'c       Open remote Lumen']
                if split:
                    detail += ['', 'Diagnostics', '1  Storage       2  Power', '3  Network       4  Packages']
                    if h >= 22:
                        detail += ['', 'Checks use your existing SSH login.', 'No connection until you choose an action.']
            lines = [s for line in [self.hosts[self.name], '', *detail] for s in wrap(line, cols)]
            hint = 'Esc Cancel check' if self.probe else '↑↓ Move   Enter Check   → Actions   / Filter   c Connect   a Add   Esc Back'
        else:
            lines = list(wrap('Save an SSH destination with /remote add studio user@studio.local. '
                              'Verify the host in Terminal first. Lumen never saves passwords.', w-4))
            hint = 'a Add   Esc Back'
        self.page = h-3-row
        self.scroll = min(max(0, self.scroll), max(0, len(lines)-self.page))
        for i, line in enumerate(lines[self.scroll:self.scroll+self.page]):
            style = 'text'
            if self.names and not self.review and i+self.scroll == 0:
                style = 'accent'
            put(row+i, x, line, style)
        if self.names and not self.review and not self.probe and w < 86:
            hint = '↑↓  Enter Check  Esc' if w < 38 else '↑↓  Enter Check   c Connect   Esc'
            put(h-2, 1, 's Status  a Add  1–4 Checks', 'muted')
        else:
            put(h-2, 1, '─' * (w-3), 'rule')
        put(h-1, 1, hint, 'muted')
        view.screen.move(0, 1)
        view.screen.refresh()
