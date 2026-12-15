# SPDX-License-Identifier: GPL-2.0-or-later
"""Supervise real-seat services separately from the private application bus."""
import os
from pathlib import Path
import socket
import subprocess
import time

import seat_power
import host_terminal

root = Path('/usr/lib/lumenstep')
runtime = Path(os.environ['XDG_RUNTIME_DIR'])
lock = str(root / 'lock')
profile = os.getenv('LUMEN_PROFILE')
delay_file = Path(profile) / '.config/lumenstep-idle' if profile else None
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
    if delay not in (60, 300, 600, 900, 1800):
        delay = 600
    return start('swayidle', '-w', 'timeout', str(delay), lock,
                 'before-sleep', lock, 'lock', lock)


def run():
    if profile and Path('/run/dbus/system_bus_socket').is_socket():
        # Permit NetworkManager clients without exposing the login or system bus.
        addr = runtime / 'network-bus'
        proxy = start('xdg-dbus-proxy', 'unix:path=/run/dbus/system_bus_socket',
                      str(addr), '--filter', '--talk=org.freedesktop.NetworkManager')
        for _ in range(100):
            if addr.is_socket() or proxy.poll() is not None:
                break
            time.sleep(.02)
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
            if profile and request == b'host-terminal':
                # Fixed launch only. Never interpret arguments from the private session.
                try:
                    app = host_terminal.launch()
                    if app:
                        children.append(app)
                except OSError as error:
                    print('Host Terminal launch failed', error, flush=True)
            elif request == b'lock':
                if subprocess.run([lock]).returncode:
                    (runtime / 'lock-failed').touch()
            elif profile and (request == b'suspend' or request.startswith(b'brightness ')):
                seat_power.handle(request, lock, runtime)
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
