# SPDX-License-Identifier: GPL-2.0-or-later
"""Ask a system service as root, for an account that sudo lets be root without a password.

login/as-root decides that and says why. Root asks the same service as everyone
else, which then has nothing to authorize. Everyone else is asked by polkit, as
the caller of these functions arranges.

LUMEN_AS_ROOT names a stand-in for the program, so tests never reach sudo.
"""
from __future__ import annotations

import json
import os
import subprocess

_PASSWORD_NEEDED = 125


def program() -> str:
    return os.environ.get('LUMEN_AS_ROOT') or '/usr/lib/lumenstep/as-root'


def _words(value) -> list[str]:
    """One argument as busctl takes it: an array is its length and then its items."""
    if isinstance(value, bool):
        return ['true' if value else 'false']
    if isinstance(value, (list, tuple)):
        return [str(len(value)), *(word for item in value for word in _words(item))]
    return [str(value)]


def call(service: str, path: str, method: str, signature: str = '', *arguments, seconds: int = 25) -> list | None:
    """Call a method of the interface named like the service. Returns what it answered.

    None means that a password is needed and nothing was asked. A call that was
    made and failed raises subprocess.CalledProcessError.
    """
    command = [program(), '--unasked', '/usr/bin/busctl', '--system', '--json=short', f'--timeout={seconds}', '--',
               'call', service, path, service, method]
    if signature:
        command += [signature, *(word for value in arguments for word in _words(value))]
    try:
        result = subprocess.run(command, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                                text=True)
    except OSError:
        return None
    if result.returncode == _PASSWORD_NEEDED:
        return None
    result.check_returncode()
    return json.loads(result.stdout)['data'] if result.stdout.strip() else []
