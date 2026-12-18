# SPDX-License-Identifier: GPL-2.0-or-later
"""Narrow power requests from the desktop, executed as the logged-in user."""
from pathlib import Path
import re
import subprocess

BACKLIGHT = Path('/sys/class/backlight')
LEDS = Path('/sys/class/leds')
LOGIN = 'org.freedesktop.login1'
MANAGER = '/org/freedesktop/login1'


def execute(*args):
    subprocess.run(args, check=True, timeout=10, stdin=subprocess.DEVNULL)


def handle(request, lock, runtime):
    # Never accept a path, device name, arbitrary D-Bus method or command from
    # the application namespace. logind checks the caller's seat and access.
    marker = runtime / 'power-failed'
    marker.unlink(missing_ok=True)
    try:
        if request == b'suspend':
            # swaylock -f only returns successfully once the lock is active.
            execute(lock)
            execute('busctl', '--system', 'call', LOGIN, MANAGER,
                    LOGIN + '.Manager', 'Suspend', 'b', 'false')
        elif re.fullmatch(rb'brightness ([1-9][0-9]?|100)', request):
            percent = int(request.split()[1])
            device = next(iter(sorted(BACKLIGHT.iterdir())))
            maximum = int((device / 'max_brightness').read_text())
            if maximum < 1:
                raise ValueError('Invalid brightness range')
            level = max(1, round(maximum * percent / 100))
            execute('busctl', '--system', 'call', LOGIN, MANAGER + '/session/self',
                    LOGIN + '.Session', 'SetBrightness', 'ssu',
                    'backlight', device.name, str(level))
        elif re.fullmatch(rb'kbd-brightness (0|[1-9][0-9]?|100)', request):
            percent = int(request.split()[1])
            device = next(
                p for p in sorted(LEDS.iterdir(), key=lambda p: p.name)
                if 'kbd_backlight' in p.name and p.is_dir()
            )
            maximum = int((device / 'max_brightness').read_text())
            if maximum < 1:
                raise ValueError('Invalid keyboard brightness range')
            level = 0 if percent == 0 else max(1, min(maximum, round(maximum * percent / 100)))
            execute('busctl', '--system', 'call', LOGIN, MANAGER + '/session/self',
                    LOGIN + '.Session', 'SetBrightness', 'ssu',
                    'leds', device.name, str(level))
        else:
            raise ValueError('Invalid power request')
    except (OSError, ValueError, StopIteration, subprocess.SubprocessError):
        marker.touch()


# Machine-wide requests travel on a private socket inherited by the installed
# shell only. The public seat-control datagram never accepts these verbs.
METHODS = {'restart': 'Reboot', 'shutdown': 'PowerOff', 'suspend': 'Suspend'}


def logind(method, interactive=False):
    from gi.repository import GLib, Gio
    bus = Gio.bus_get_sync(Gio.BusType.SYSTEM, None)
    flags = Gio.DBusCallFlags.ALLOW_INTERACTIVE_AUTHORIZATION if interactive else Gio.DBusCallFlags.NONE
    args = GLib.Variant('(b)', (True,)) if interactive else None
    return bus.call_sync(LOGIN, MANAGER, LOGIN + '.Manager', method, args, None,
                         flags, 120000 if interactive else 3000, None).unpack()


def check_power(action):
    import hashlib
    import os
    method = METHODS[action]
    status, = logind('Can' + method)
    if status not in ('yes', 'challenge'):
        return dict(error='Unavailable by system policy' if status == 'no' else 'Unavailable on this computer')
    inhibitors, = logind('ListInhibitors')
    what = 'sleep' if action == 'suspend' else 'shutdown'
    if any(what in item[0].split(':') and item[3] in ('block', 'block-weak') for item in inhibitors):
        return dict(error='Blocked by an active operation')
    if action == 'suspend':
        return dict(shared=False, revision='suspend')
    sessions, = logind('ListSessions')
    # Do not send other users’ identities, titles or work to the shell.
    others = sorted(row[0] for row in sessions if row[0] != os.getenv('XDG_SESSION_ID'))
    return dict(shared=bool(others), revision=hashlib.sha256(repr(others).encode()).hexdigest())


def machine_request(request, lock):
    action = request['action']
    status = check_power(action)
    if 'confirm' not in request or 'error' in status:
        return status
    if request['confirm'] != status['revision']:
        return dict(error='Active sessions changed. Please review again.')
    if action == 'suspend':
        execute(lock)
        execute('busctl', '--system', 'call', LOGIN, MANAGER, LOGIN+'.Manager', 'Suspend', 'b', 'false')
    else:
        logind(METHODS[action], interactive=True)
    return dict(accepted=True)


def serve(channel, lock):
    import json
    from gi.repository import GLib
    with channel:
        while True:
            try:
                packet = channel.recv(1024)
                if not packet:
                    return
                request = json.loads(packet)
                try:
                    result = machine_request(request, lock)
                except (GLib.Error, OSError, subprocess.SubprocessError, KeyError, ValueError, TypeError):
                    result = dict(error='Request unavailable, canceled or denied. Your session is still open.')
                channel.send(json.dumps(dict(result, serial=request.get('serial'))).encode())
            except (OSError, ValueError, AttributeError):
                return
