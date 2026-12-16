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
