# SPDX-License-Identifier: GPL-2.0-or-later
"""One calm notice when updates need a restart, or a new login, to finish.

Updates install on their own (protection/README.md) and never restart the
computer or end a session. Two things can be left over, and the system says
both in a file:

- A restart. Debian writes /run/reboot-required when something it installed
  starts working only after one: a new kernel does, through the hook that
  unattended-upgrades ships, and so do a few packages such as dbus. /run is
  emptied by the restart itself.
- A new login. LumenStep's own packages replace the desktop's files under the
  session that is using them. A session carries the version it started as
  (LUMEN_SESSION_VERSION, from login/lumenstep-session), and the version
  installed now is in /usr/lib/lumenstep/version. When they differ, the panel,
  dock and windows on screen are still the ones from before.

Nothing is polled: the two files are watched. The notice is said once for one
pending restart, or one session, and remembered in the account's state
folder, so signing in again before restarting puts it back in the history
without a word. Dismissing it is remembered the same way.
"""
from __future__ import annotations

import json
import os
from pathlib import Path

from gi.repository import Gio, GLib

from notifications import UPDATES

RESTART_FILE = Path('/run/reboot-required')
VERSION_FILE = Path('/usr/lib/lumenstep/version')
BOOT_FILE = Path('/proc/sys/kernel/random/boot_id')
SETTLE_MS = 1500

# What is said. The action carries the star menu's own label, and leads to the
# same confirmation.
WORDS = {
    'restart': dict(
        summary='Restart to finish updating',
        body='Updates were installed, and some of them start working when this computer restarts. '
             'Keep working, and restart when it suits you.',
        action='Restart…'),
    'logout': dict(
        summary='Log out to finish updating',
        body='LumenStep was updated. Apps you open from now on are the new ones. The panel, the dock '
             'and apps that are already open change over when you log out and back in.',
        action='Log Out…'),
}


def needed(restart_pending, started, installed):
    """What finishing takes: 'restart', 'logout' or nothing.

    A restart ends the session too, so it covers both. A session that does not
    know which version it started as is never told to log out.
    """
    if restart_pending:
        return 'restart'
    if started and installed and started != installed:
        return 'logout'
    return None


def decide(need, state, boot, session):
    """What to do about the notice, and what to remember.

    `state` is what an earlier call returned, possibly in another session.
    Returns ('announce' | 'restore' | 'withdraw' | None, state). 'announce'
    says it for the first time, with a cue. 'restore' puts it back without one:
    it was said already, and the history it was in is gone with the session or
    the shell that held it. Nothing brings back what the person dismissed.
    """
    said = dict(state) if isinstance(state, dict) and state.get('boot') == boot else {}
    said['boot'] = boot
    # A pending restart lasts until the computer restarts. A session that
    # needs a new login is over once there is one.
    if said.get('session') != session:
        said.pop('logout', None)
        said['session'] = session
    if need is None:
        return 'withdraw', said
    earlier = said.get(need)
    if earlier == 'dismissed':
        return 'withdraw', said
    said[need] = 'said'
    return ('restore' if earlier == 'said' else 'announce'), said


def read_text(path):
    try:
        return Path(path).read_text(encoding='utf-8', errors='replace').strip()
    except OSError:
        return ''


class UpdateNotice:
    """Watches the two files and keeps the one notice true."""

    def __init__(self, notices, leave, *, state, started, session, restart_file=RESTART_FILE,
                 version_file=VERSION_FILE, boot=None, settle_ms=SETTLE_MS):
        """`notices` is the notification store. `leave(action)` asks to
        'restart' or 'logout' the way the star menu does. `started` is the
        version this session started as, and `session` anything that is the
        same for as long as the session lasts.
        """
        self.notices, self.leave = notices, leave
        self.state_path = Path(state)
        self.started, self.session = started, session
        self.restart_file, self.version_file = Path(restart_file), Path(version_file)
        self.boot = boot if boot is not None else read_text(BOOT_FILE)
        self.settle_ms = settle_ms
        self.shown = None
        self.active = True
        self.timer = 0
        self.monitors = []
        for path in (self.restart_file, self.version_file):
            try:
                monitor = Gio.File.new_for_path(str(path)).monitor_file(Gio.FileMonitorFlags.WATCH_MOVES, None)
            except GLib.Error:
                continue   # No watch: the check at the next start of a session still sees it.
            monitor.connect('changed', self.changed)
            self.monitors.append(monitor)
        self.check()

    def changed(self, *_):
        # A package's files arrive over a few seconds. Look once they have.
        if not self.timer:
            self.timer = GLib.timeout_add(self.settle_ms, self.settled)

    def settled(self):
        self.timer = 0
        self.check()
        return False

    def need(self):
        return needed(self.restart_file.exists(), self.started, read_text(self.version_file))

    def load(self):
        try:
            return json.loads(self.state_path.read_text(encoding='utf-8'))
        except (OSError, ValueError):
            return {}

    def save(self, state):
        if state == self.load():
            return
        try:
            self.state_path.parent.mkdir(parents=True, exist_ok=True)
            temporary = self.state_path.with_name(self.state_path.name + '.tmp')
            temporary.write_text(json.dumps(state) + '\n', encoding='utf-8')
            os.replace(temporary, self.state_path)
        except OSError:
            pass   # Said again at the next login, at worst.

    def check(self):
        need = self.need()
        what, state = decide(need, self.load(), self.boot, self.session)
        self.save(state)
        if what in ('announce', 'restore') and self.shown != need:
            self.withdraw()
            entry = self.notices.shell_notice(
                f'updates:{need}', source=UPDATES, level='standing', announce=what == 'announce',
                opens=lambda: self.leave(need), dismissed=lambda: self.dismissed(need), **WORDS[need])
            self.shown = need if entry else None
        elif what == 'withdraw':
            self.withdraw()

    def withdraw(self):
        if self.shown:
            self.notices.clear_notice(f'updates:{self.shown}')
            self.shown = None

    def dismissed(self, need):
        if not self.active or self.shown != need:
            return
        self.shown = None
        state = self.load()
        if state.get('boot') == self.boot:
            state[need] = 'dismissed'
            self.save(state)

    def shutdown(self):
        self.active = False
        if self.timer:
            GLib.source_remove(self.timer)
            self.timer = 0
        for monitor in self.monitors:
            monitor.cancel()
        self.monitors = []
