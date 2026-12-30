# SPDX-License-Identifier: GPL-2.0-or-later
"""The real Terminal with the real tmux, for the tests beside this file.

    test_NAME.py APP [exporter] [Terminal's own arguments...]

They run in a disposable container on a private bus and display. run_tests.sh starts them under
Xvfb. run_wayland_test.sh starts them in a headless session, where they type as well, with
Terminal (`app`) or LumenMenus.bundle (`menus`) answering on the bus.
"""
import json
import os
from pathlib import Path
import subprocess
import sys
import time

assert os.path.exists('/run/.containerenv'), 'This test starts and ends sessions. Run it in its container.'
assert os.environ.get('TMUX_TMPDIR') and os.environ.get('XDG_RUNTIME_DIR'), 'Use folders of its own'

BUS, PATH, INTERFACE = 'org.lumenstep.terminal', '/org/lumenstep/terminal', 'org.lumenstep.MCP'
app, exporter, app_args = sys.argv[1], (sys.argv[2:3] or ['app'])[0], sys.argv[3:]
types = bool(os.environ.get('WAYLAND_DISPLAY'))
env = dict(os.environ, SHELL='/bin/bash')
env.pop('LUMEN_APP_ID', None)
if exporter == 'menus':
    env['LUMEN_APP_ID'] = BUS
log = open(os.environ.get('TERMINAL_LOG', os.devnull), 'a')
work = Path(os.environ['XDG_RUNTIME_DIR'])
running = []

from gi.repository import Gio, GLib  # noqa: E402  (after the checks above)
bus = Gio.bus_get_sync(Gio.BusType.SESSION)


def call(method, args=None):
    try:
        reply = bus.call_sync(BUS, PATH, INTERFACE, method, args, GLib.VariantType('(s)'),
                              Gio.DBusCallFlags.NO_AUTO_START, 15000, None)
    except GLib.Error:
        return None
    return json.loads(reply.unpack()[0])


def sessions():
    return (call('GetContext') or {}).get('sessions') or []


def active():
    return next((pane['session_id'] for pane in sessions() if pane['active']), None)


def until(ready, what, seconds=20):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        if found := ready():
            return found
        time.sleep(0.1)
    raise AssertionError(f'{what}: {json.dumps(call("GetContext"))[:1500]}\n{tmux("list-sessions")}')


def start(*args):
    proc = subprocess.Popen([app, *app_args, *args], env=env, stdout=log, stderr=log)
    running.append(proc)
    return proc


def crash(proc):
    """End the app and keep its sessions, as a crash does. The next start restores its windows."""
    proc.kill()
    proc.wait()
    until(lambda: not call('GetContext') and not tmux('list-clients'), 'Terminal is still there')


def tmux(*args):
    return subprocess.run(['tmux', '-L', 'lumenstep-terminal', *args], capture_output=True, text=True).stdout.strip()


def run(test, name):
    try:
        test()
        print(f'{name} tests passed ({exporter})')
    finally:
        for proc in running:
            if proc.poll() is None:
                proc.kill()
        tmux('kill-server')
