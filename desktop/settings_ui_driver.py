# SPDX-License-Identifier: GPL-2.0-or-later
"""Shared AT-SPI driver for isolated System Settings walkthroughs."""
from __future__ import annotations

import functools
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import time

import gi
gi.require_version('Atspi', '2.0')
from gi.repository import Atspi, GLib

APP, THEME, OUT = sys.argv[1:4]


def steady(read):
    """Read again when a control goes away while the page is being read, as it does when the page changes."""
    @functools.wraps(read)
    def again(*args):
        for _ in range(9):
            try:
                return read(*args)
            except GLib.Error:
                time.sleep(0.1)
        return read(*args)
    return again


class Driver:
    def __init__(self, app=APP, *, initial_state=None, **env):
        self.mine, theirs = socket.socketpair()
        self.process = subprocess.Popen(
            [app + '/LumenSettings', '-GSTheme', THEME, '-GSSuppressAppIcon', 'YES'], stdin=theirs,
            env=dict(os.environ, LUMEN_SESSION_TEST='1', LUMEN_OUT=OUT, LUMEN_DESKTOP='1', **env))
        theirs.close()
        self.mine.settimeout(0.1)
        self.buffer, self.last = b'', []
        if initial_state is not None:
            self.mine.sendall(json.dumps(initial_state).encode() + b'\n')
        self.window = self.find()
        self.xdo('windowfocus', self.window, 'sleep', '.4')
        self.resize(900, 1240)

    def find(self):
        """The window, once it is up. The search itself fails when another window goes away under it."""
        end = time.monotonic() + 30
        while True:
            try:
                return self.xdo('search', '--sync', '--onlyvisible', '--name', '^System Settings$').split()[0]
            except (subprocess.CalledProcessError, IndexError):
                if self.process.poll() is not None or time.monotonic() > end:
                    raise
                time.sleep(0.2)

    def xdo(self, *args):
        return subprocess.run(['xdotool', *args], check=True, capture_output=True, text=True).stdout.strip()

    def resize(self, width, height):
        self.xdo('windowmove', self.window, '10', '10', 'windowsize', self.window, str(width), str(height), 'sleep', '.5')

    def push(self, printers, wait=0.4, **kw):
        self.mine.sendall(json.dumps(dict(dict(accounts=0, personal=1, seat=1, manager=0, inputs={}, note='',
                                               printers=printers), **kw)).encode() + b'\n')
        return self.messages(wait)

    def messages(self, wait=0.5):
        found, end = [], time.time() + wait
        while time.time() < end:
            try:
                chunk = self.mine.recv(65536)
            except socket.timeout:
                continue
            assert chunk, 'Settings closed its channel unexpectedly'
            self.buffer += chunk
            while b'\n' in self.buffer:
                line, self.buffer = self.buffer.split(b'\n', 1)
                found.append(json.loads(line))
        return found

    def key(self, *names):
        for name in names:
            self.xdo('key', '--clearmodifiers', name)
            time.sleep(0.15)

    def type(self, text):
        self.xdo('type', '--delay', '30', '--clearmodifiers', text)
        time.sleep(0.2)

    def goto(self, query):
        """Reach a control the way a keyboard user does. Clear the query so every page stays listed."""
        self.key('ctrl+f')
        self.key('ctrl+a')
        self.type(query)
        end = time.monotonic() + 10
        while query not in self.typed() and time.monotonic() < end:
            time.sleep(0.1)         # Return opens what matches so far
        self.key('Return')
        time.sleep(0.15)

    def typed(self):
        """What the field with the keyboard holds, as assistive technology reads it."""
        return [Atspi.Text.get_text(node, 0, -1) for node in self.nodes()
                if node.get_state_set().contains(Atspi.StateType.FOCUSED) and node.is_text()]

    def press(self, *names):
        """Everything these keys send."""
        self.messages(0.1)
        self.key(*names)
        self.last = self.messages()
        return self.last

    def frame(self, key):
        """Where the control with this key is in the window: centre x, centre y, width and height."""
        for _ in range(50):         # a busy computer draws a page late
            try:
                return json.loads(Path(OUT, 'settings-frames.json').read_text())[key]
            except (KeyError, ValueError):
                time.sleep(0.1)
        raise AssertionError(f'{key!r} is not on the page')

    def click(self, key, dx=0):
        """Everything a click on this control sends."""
        x, y, _, _ = self.frame(key)
        self.messages(0.1)
        self.xdo('mousemove', '--window', self.window, str(x + dx), str(y), 'sleep', '.1',
                 'mousedown', '1', 'sleep', '.1', 'mouseup', '1', 'sleep', '.3')
        self.last = self.messages()
        return self.last

    def said(self):
        """What the strip under the page says, and what each row says under itself."""
        time.sleep(0.4)
        return json.loads(Path(OUT, 'settings-notes.json').read_text())

    def under(self, key, words, error=False):
        """The row of this control says these words under itself, as an error or not, and the strip does not.
        A screen reader finds them too. The HIG calls this What a row says."""
        said = self.said()
        row = said['rows'].get(key)
        assert row and (row['words'], row['error']) == (words, error), (key, words, error, said)
        assert said['strip'] != words, said
        _, y, _, height = self.frame(key)
        if row['card']:         # a device's card holds what is said about it, under the rest
            assert y - height / 2 + 36 < row['top'] < row['top'] + row['height'] <= y + height / 2 - 4, (key, row, self.frame(key))
        else:
            assert row['top'] >= y + height / 2 - 1, (key, row, self.frame(key))
        assert words in self.names(), (words, self.names())
        return row

    def shot(self, name):
        time.sleep(0.5)
        subprocess.run(['import', '-window', self.window, f'{OUT}/{name}.png'], check=True)

    @steady
    def nodes(self):
        def walk(node):
            for index in range(node.get_child_count()):
                child = node.get_child_at_index(index)
                if child:
                    yield child
                    yield from walk(child)
        desktop = Atspi.get_desktop(0)
        for index in range(desktop.get_child_count()):
            app = desktop.get_child_at_index(index)
            if app and app.get_process_id() == self.process.pid:
                app.clear_cache()
                return list(walk(app))
        return []

    @steady
    def names(self):
        return [node.get_name() for node in self.nodes()]

    @steady
    def node(self, name):
        for _ in range(20):
            for node in self.nodes():
                if node.get_name() == name:
                    return node
            time.sleep(0.1)
        raise AssertionError(f'{name!r} is not exposed: {self.names()}')

    @steady
    def focus(self):
        time.sleep(0.25)
        return [node.get_name() for node in self.nodes() if node.get_state_set().contains(Atspi.StateType.FOCUSED)]

    def focused(self, name):
        assert self.focus() == [name], (name, self.focus())

    @steady
    def menu(self):
        """The names in the open menu, or None when no menu is open."""
        menus = [node for node in self.nodes() if node.get_role() == Atspi.Role.MENU]
        assert len(menus) <= 1, [node.get_name() for node in menus]
        if not menus:
            return None
        items = [menus[0].get_child_at_index(index) for index in range(menus[0].get_child_count())]
        roles = (Atspi.Role.MENU_ITEM, Atspi.Role.CHECK_MENU_ITEM)
        assert all(item.get_role() in roles for item in items), [item.get_role_name() for item in items]
        return [item.get_name() for item in items]

    @steady
    def enabled(self, name):
        return self.node(name).get_state_set().contains(Atspi.StateType.ENABLED)

    def close(self):
        self.process.terminate()
        try:
            self.process.wait(5)
        except subprocess.TimeoutExpired:
            self.process.kill()
            raise AssertionError('System Settings did not stop when asked') from None


def appearance(mode, accent='4263EB', tint=0):
    Path(os.environ['XDG_RUNTIME_DIR'], 'lumen-appearance').write_text(f'{mode} {accent} {tint}\n')
    time.sleep(0.9)


def page():
    return Path(OUT, 'settings-page').read_text().strip()
