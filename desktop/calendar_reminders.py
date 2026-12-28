# SPDX-License-Identifier: GPL-2.0-or-later
"""Keeps the program that gives Calendar's reminders running while the session lasts.

It has no window, sleeps until the next alert, and leaves when the pipe it was started with
closes, so it never outlives the shell. See calendar/AgendaReminders.inc.
"""
import os
from pathlib import Path
import subprocess
import time

from gi.repository import GLib

from app_logs import open_log

FIRST_WAIT, LONGEST_WAIT = 1, 300


class CalendarReminders:
    def __init__(self, root, out, calendar, installed):
        self.command = [str(root / 'opt/LumenCalendar.app/LumenCalendarReminders')]
        self.out = out
        # Open on a notification starts Calendar the way the Dock does.
        self.env = dict(os.environ, LUMEN_CALENDAR_START=os.path.abspath(calendar))
        if installed:
            self.env['GNUSTEP_CONFIG_FILE'] = str(root / 'runtime.conf')
        self.process = None
        self.timer = 0
        self.wait = FIRST_WAIT
        self.start()

    def start(self):
        self.timer = 0
        try:
            with open_log(self.out, 'Calendar Reminders') as log:
                self.process = subprocess.Popen(self.command, cwd=Path.home(), env=self.env, stdin=subprocess.PIPE,
                                                stdout=log, stderr=subprocess.STDOUT)
        except OSError:
            return GLib.SOURCE_REMOVE  # This Calendar has no such program. Its window gives the alerts.
        self.started = time.monotonic()
        GLib.child_watch_add(self.process.pid, self.ended)
        return GLib.SOURCE_REMOVE

    def ended(self, _pid, status):
        self.process.returncode = os.waitstatus_to_exitcode(status)
        self.process.stdin.close()
        self.process = None
        if time.monotonic() - self.started > LONGEST_WAIT:
            self.wait = FIRST_WAIT
        self.timer = GLib.timeout_add_seconds(self.wait, self.start)
        self.wait = min(2 * self.wait, LONGEST_WAIT)

    def shutdown(self):
        if self.timer:
            GLib.source_remove(self.timer)
            self.timer = 0
        if self.process:
            self.process.stdin.close()
