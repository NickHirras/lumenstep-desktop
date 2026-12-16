# SPDX-License-Identifier: GPL-2.0-or-later
"""Supervise seat services for the installed desktop and optional preview."""
import os
from pathlib import Path
import socket
import subprocess


import seat_power


root = Path('/usr/lib/lumenstep')
runtime = Path(os.environ['LUMEN_RUN'])
lock = str(root / 'lock')
installed = bool(os.getenv('LUMEN_INSTALLED'))
delay_file = Path.home() / '.config/lumenstep-idle' if installed else None
children = []


def start(*args):
    child = subprocess.Popen(args)
    children.append(child)
    return child


def monitor():
    try:
        delay = int(delay_file.read_text()) if delay_file else 600
    except (OSError, ValueError):
        delay = 600
    if delay not in (60, 300, 600, 900, 1800, 0):
        delay = 600
    timeout = ['timeout', str(delay), lock] if delay else []
    return start('swayidle', '-w', *timeout,
                 'before-sleep', lock, 'lock', lock)


def run():
    os.environ.pop('LD_LIBRARY_PATH', None)
    with socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM) as control:
        control.bind(str(runtime / 'seat-control'))
        control.settimeout(.4)
        idle = monitor()
        shell = start(root / 'start-shell')
        while shell.poll() is None:
            children[:] = [child for child in children if child is idle or child.poll() is None]
            if idle.poll() is not None:
                (runtime / 'idle-failed').touch()
            try:
                request = control.recv(64)
            except socket.timeout:
                continue
            if request == b'lock':
                if subprocess.run([lock]).returncode:
                    (runtime / 'lock-failed').touch()
            elif installed and (request == b'suspend' or request.startswith((b'brightness ', b'kbd-brightness '))):
                seat_power.handle(request, lock, runtime)
            elif not installed and request in (b'dark', b'light'):
                from desktop.input_devices import set_dark
                set_dark(Path(os.environ["LUMEN_CONFIG_ROOT"]), request == b'dark')
            elif request == b'idle':
                idle.terminate()
                idle.wait()
                children.remove(idle)
                (runtime / 'idle-failed').unlink(missing_ok=True)
                idle = monitor()
        return shell.returncode


try:
    raise SystemExit(run())
finally:
    for child in children:
        if child.poll() is None:
            child.terminate()
    for child in children:
        try:
            child.wait(timeout=3)
        except subprocess.TimeoutExpired:
            child.kill()
            child.wait()
