# SPDX-License-Identifier: GPL-2.0-or-later
"""Output files for applications started by the shell."""
import os
from pathlib import Path
import time


def _open_private(path, flags):
    return os.open(path, flags, 0o600)


def open_log(out, name):
    """Open a log for one launch of an app.

    Installed sessions set LUMEN_LOGS. Each launch then gets its own file, so
    reopening a crashed app keeps the output that explains the crash. The usual
    path under out links to the newest one.
    """
    current = Path(out) / f'{name}.log'
    logs = os.getenv('LUMEN_LOGS')
    if logs:
        try:
            log = open(Path(logs) / f'{name}-{time.strftime("%H%M%S")}.log', 'a', opener=_open_private)
        except OSError:
            log = None
        # Never truncate an earlier log through the link.
        current.unlink(missing_ok=True)
        if log:
            current.symlink_to(log.name)
            return log
    return open(current, 'w', opener=_open_private)
