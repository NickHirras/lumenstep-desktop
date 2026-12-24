# SPDX-License-Identifier: GPL-2.0-or-later
"""Whether an account still has Welcome to meet.

Welcome opens once, the first time an account signs in to an installed
LumenStep. The shell asks `due` as it starts. An account that has used
LumenStep before is recorded as having seen it, without opening anything, so
an upgrade never greets someone who is already at home. A new account is
recorded as waiting, and Welcome records that it was seen when its window
appears. A Welcome that never managed to appear is offered again.
"""
import json
import os
import re
import tempfile
from pathlib import Path

SEEN, PENDING = 'seen', 'pending'
# The directories login/session-logs makes, one per session.
_SESSION_LOG = re.compile(r'\d{8}-\d{6}\..{6}')


def record_path(home):
    return Path(home) / '.config/lumenstep-welcome.json'


def read(home):
    """SEEN, PENDING, or None when nothing is recorded yet."""
    try:
        state = json.loads(record_path(home).read_text()).get('state')
    except (OSError, ValueError, AttributeError):
        return None
    return state if state in (SEEN, PENDING) else None


def write(home, state):
    path = record_path(home)
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile('w', dir=path.parent, delete=False) as temp:
        json.dump(dict(version=1, state=state), temp)
        temp.write('\n')
    os.replace(temp.name, path)


def is_live(cmdline='/proc/cmdline'):
    """The session on the LumenStep USB drive belongs to nobody."""
    try:
        return 'boot=live' in Path(cmdline).read_text().split()
    except OSError:
        return False


def used_before(home, current_logs=None):
    """True when this account has run LumenStep before this session.

    Nothing here is written by a first session before the shell starts: the
    preferences are saved only when one changes, and this session's own log
    directory is left out.
    """
    home = Path(home)
    if (home / '.config/lumenstep-desktop.json').exists() or (home / '.lumenstep-imported-v1').exists():
        return True
    logs = Path(os.environ.get('XDG_STATE_HOME') or home / '.local/state') / 'lumenstep/logs'
    current = Path(current_logs).name if current_logs else None
    try:
        return any(_SESSION_LOG.fullmatch(entry.name) and entry.name != current and entry.is_dir()
                   for entry in logs.iterdir())
    except OSError:
        return False


def due(home, *, available, installed, personal, live, restart, test, current_logs=None):
    """True when the shell should open Welcome now. Records what it decides."""
    if not (available and installed and personal) or live or restart or test:
        return False
    state = read(home)
    if state == SEEN:
        return False
    if state is None:
        try:
            if used_before(home, current_logs):
                write(home, SEEN)
                return False
            write(home, PENDING)
        except OSError:
            # A home that cannot keep the record would be greeted at every sign-in.
            return False
    return True
