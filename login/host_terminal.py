# SPDX-License-Identifier: GPL-2.0-or-later
"""Launch only the packaged Terminal as the original seat account."""
import os
from pathlib import Path
import pwd
import subprocess

ROOT = Path('/usr/lib/lumenstep')
APP = ROOT / 'opt/LumenTerminal.app/LumenTerminal'


def launch():
    uid = os.getuid()
    if uid == 0 or not os.environ.get('LUMEN_PROFILE') or not APP.is_file():
        return None
    user = pwd.getpwuid(uid)
    seat = Path(os.environ['LUMEN_SEAT_RUNTIME'])
    display = Path(os.environ['XDG_RUNTIME_DIR']) / os.environ['WAYLAND_DISPLAY']
    env = {key: value for key, value in os.environ.items()
           if not key.startswith('LUMEN_') and key not in (
               'LD_LIBRARY_PATH', 'XDG_CONFIG_HOME', 'XDG_DATA_HOME', 'WAYLAND_SOCKET')}
    for key in ('XDG_CONFIG_HOME', 'XDG_DATA_HOME'):
        if os.environ.get('LUMEN_ORIGINAL_' + key):
            env[key] = os.environ['LUMEN_ORIGINAL_' + key]
    env.update(HOME=user.pw_dir, USER=user.pw_name, LOGNAME=user.pw_name,
               SHELL=user.pw_shell or '/bin/sh', XDG_RUNTIME_DIR=str(seat),
               WAYLAND_DISPLAY=str(display), LUMEN_DESKTOP='1', LUMEN_HOST_TERMINAL='1',
               GNUSTEP_CONFIG_FILE=str(ROOT / 'terminal.conf'))
    if 'DBUS_SESSION_BUS_ADDRESS' not in env and (seat / 'bus').is_socket():
        env['DBUS_SESSION_BUS_ADDRESS'] = 'unix:path=' + str(seat / 'bus')
    return subprocess.Popen(
        [str(APP), '-GSBackend', 'libgnustep-wayland', '-GSTheme', str(ROOT / 'work/build/Lumen.theme'),
         '-GSSuppressAppIcon', 'YES', '-NSInterfaceStyleDefault', 'NSWindows95InterfaceStyle'],
        cwd=user.pw_dir, env=env, stdin=subprocess.DEVNULL, start_new_session=True)
