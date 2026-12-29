# SPDX-License-Identifier: GPL-2.0-or-later
"""A real Electron app's menu in the panel, in a headless session. Run by desktop/electron-menu-test."""
import os
from pathlib import Path
import subprocess
import sys
import time
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
if __name__ != '__main__':
    raise unittest.SkipTest('a scripted session, run by desktop/electron-menu-test')
import testenv
testenv.isolate(integration=True)

import gi
gi.require_version('Gtk', '3.0')
from gi.repository import Gio, Gtk

import shell
from registrar import NAME, OWNER_FLAGS

OUT, SCENE = Path('/out'), os.environ['SCENE']
LOG = OUT / 'app.log'
LOG.touch()
# Where the panel puts each title. pointer.py speaks of a display of 1600 × 1000.
TITLES = {'File': 112, 'Edit': 156, 'View': 204}


def pump(seconds, done=None, what=''):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        while Gtk.events_pending():
            Gtk.main_iteration_do(False)
        if done is not None and done():
            return
        time.sleep(.02)
    assert done is None, f'Timed out waiting for {what}: {desktop.global_menu.current}, {LOG.read_text()!r}'


def shot(name):
    subprocess.run(['grim', '-o', 'HEADLESS-1', str(OUT / f'{name}.png')], check=True)


def click(x, y):
    for line in (f'{x + 1} {y}', f'{x} {y}', 'down', 'up'):
        print(line, file=pointer.stdin, flush=True)
        pump(.1)
    pump(.5)


def keys(*args):
    subprocess.run(['wtype', *args], check=True)
    pump(.3)


def rows(*path):
    found = panel.active.rows()
    for title in path:
        found = next(row for row in found if row.get('title') == title)['children']
    return {row['title']: row for row in found if 'title' in row}


def said(line):
    pump(3, lambda: line in LOG.read_text().splitlines(), line)
    LOG.write_text('')


def open_menu(title):
    click(TITLES[title], 18)
    pump(3, lambda: panel.popup and rows(title), f'the {title} menu')
    pump(.3)


def choose(title, *presses):
    """Open a menu with the pointer and walk to a command with the keyboard."""
    open_menu(title)
    for key in (*presses, 'Return'):
        keys('-k', key)
    pump(3, lambda: not panel.popup, 'the menu to close')


def clipboard():
    pump(.4)
    return subprocess.run(['timeout', '3', 'wl-paste', '-n'], stdin=subprocess.DEVNULL,
                          capture_output=True, text=True).stdout


def published():
    return desktop.global_menu.current and desktop.global_menu.current[2] == 'DBusMenu'


def one_window(title):
    """The menu is there, and each kind of command reaches the window behind it."""
    pump(10, published, 'the menu')
    pump(3, lambda: list(rows()) == ['File', 'Edit', 'View'], 'its titles')
    open_menu('File')
    file = rows('File')
    assert file['New Chat']['shortcut'] == 'Ctrl+N' and file['Unavailable']['disabled'], file
    assert file['Send']['shortcut'] == 'Ctrl+Enter' and file['Forget']['shortcut'] == 'Shift+Delete', file
    shot('file')
    keys('-k', 'Escape')
    choose('File', 'Down')
    said(f'New Chat · {title}')
    choose('View', 'Down')
    said(f'Sidebar false · {title}')
    choose('View', 'Down', 'Down', 'Right', 'Down')
    said(f'Bigger · {title}')
    # Electron's own commands ask which page has the focus.
    # Wayland lets a program copy only after a key or a click in its own window.
    keys('-k', 'Right')
    choose('Edit', 'Up')
    choose('Edit', 'Down', 'Down', 'Down', 'Down')
    assert clipboard() == f'Words of {title}', clipboard()


def single():
    one_window('First')
    # The shell comes back after a crash and the app, still running, tells it again.
    registrar = desktop.global_menu.registrar
    registrar.local_windows.clear()
    registrar.entries.clear()
    desktop.global_menu.refresh()
    assert not published()
    Gio.bus_unown_name(registrar._name_id)
    pump(.5)
    registrar._name_id = Gio.bus_own_name_on_connection(registrar.bus, NAME, OWNER_FLAGS, None, None)
    pump(5, published, 'the menu again')
    pump(1, lambda: list(rows()) == ['File', 'Edit', 'View'], 'its titles again')
    pump(.5)
    shot('again')
    choose('File', 'Up')
    pump(5, lambda: not registrar.local_windows, 'the window to close')


def framed():
    one_window('Framed')


def same():
    pump(10, lambda: 'opened · Second' in LOG.read_text(), 'the second window')
    said('opened · Second')
    pump(10, published, 'the shared menu')
    pump(1)
    choose('File', 'Down')
    said('New Chat · Second')
    subprocess.run(['wlrctl', 'toplevel', 'focus', 'title:First'], check=True)
    pump(1)
    pump(5, published, 'the menu of the first window')
    choose('File', 'Down')
    said('New Chat · First')


def different():
    pump(10, lambda: 'opened · Second' in LOG.read_text(), 'the second window')
    said('opened · Second')
    pump(4)
    assert not published(), 'A menu that belongs to another window'


with patch.object(shell, 'choose_startup_app', return_value=None):
    desktop = shell.Desktop()
panel = desktop.layers.panel
pointer = subprocess.Popen([sys.executable, '/desktop/pointer.py'], text=True, stdin=subprocess.PIPE)
with (OUT / 'electron.log').open('w') as log:
    client = subprocess.Popen(['/opt/electron/electron', '--no-sandbox', '--disable-gpu', '--ozone-platform=wayland',
                               '/desktop/electron'], stdout=log, stderr=log)
try:
    globals()[SCENE]()
finally:
    shot('last')
    client.terminate()
    client.wait(timeout=10)
    pointer.terminate()
