# SPDX-License-Identifier: GPL-2.0-or-later
"""Reduce motion for the compositor and the shell.

The choice lasts in one place: the LumenReducedMotion default that every
native app reads. The compositor and the shell do not read defaults, so each
session keeps a flag file that says the same. The session writes it from the
default before it starts the compositor, and System Settings rewrites it when
the choice changes.
"""
import os
from pathlib import Path
import plistlib

FLAG = 'lumen-reduced-motion'
YES = ('yes', 'true', '1')


def flag(env=None):
    """Where the compositor looks: the runtime directory of the login, not of one session."""
    runtime = (os.environ if env is None else env).get('XDG_RUNTIME_DIR')
    return Path(runtime) / FLAG if runtime else None


def chosen(home=None):
    """Whether the account turned Reduce motion on, as AppKit reads the default."""
    path = (home or Path.home()) / 'GNUstep/Defaults/NSGlobalDomain.plist'
    try:
        value = plistlib.loads(path.read_bytes()).get('LumenReducedMotion')
    except Exception:  # Missing, unreadable, or not a dictionary in XML or binary form.
        return False
    if isinstance(value, str):
        return value.strip().lower() in YES
    return isinstance(value, (bool, int, float)) and bool(value)


def follow(reduced, env=None):
    """Make the session's flag say `reduced`."""
    path = flag(env)
    if path is None:
        return
    if reduced:
        path.write_text('1\n')
    else:
        path.unlink(missing_ok=True)


def reduced(env=None):
    """Whether this session reduces motion, by its environment or by the account's choice."""
    env = os.environ if env is None else env
    path = flag(env)
    return env.get('LUMEN_REDUCED_MOTION', '').strip().lower() in YES or bool(path and path.exists())


if __name__ == '__main__':
    follow(chosen())
