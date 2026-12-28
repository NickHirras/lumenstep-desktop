#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""The shell keeps Calendar's reminder program running and takes it along when it leaves."""
from pathlib import Path
import tempfile
import time
import unittest
from unittest.mock import patch

import testenv
testenv.isolate()

from gi.repository import GLib  # noqa: E402

import calendar_reminders  # noqa: E402


def spin(until, seconds=8):
    end = time.monotonic() + seconds
    while not until() and time.monotonic() < end:
        GLib.MainContext.default().iteration(False)
        time.sleep(.01)
    return until()


class Reminders(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.program = self.root / 'opt/LumenCalendar.app/LumenCalendarReminders'
        self.program.parent.mkdir(parents=True)
        self.said = self.root / 'said'

    def give(self, script):
        self.program.write_text(f'#!/bin/bash\necho "$LUMEN_CALENDAR_START $GNUSTEP_CONFIG_FILE" >>{self.said}\n{script}\n')
        self.program.chmod(0o755)
        return calendar_reminders.CalendarReminders(self.root, self.root, 'calendar/start-installed', True)

    def starts(self):
        return self.said.read_text().splitlines() if self.said.exists() else []

    def test_leaves_with_the_shell(self):
        reminders = self.give('cat\necho gone >>' + str(self.said))
        self.assertTrue(spin(self.starts))
        self.assertEqual(self.starts(), [f'{Path.cwd()}/calendar/start-installed {self.root}/runtime.conf'])
        reminders.shutdown()
        self.assertTrue(spin(lambda: self.starts()[-1] == 'gone'), 'it outlived the shell')

    def test_starts_again_and_then_less_often(self):
        with patch.object(calendar_reminders, 'FIRST_WAIT', 0):
            reminders = self.give('exit 1')
            self.addCleanup(reminders.shutdown)
            reminders.wait = 1
            self.assertTrue(spin(lambda: len(self.starts()) == 2), 'it was not started again')
            self.assertTrue(spin(lambda: reminders.timer))
            self.assertEqual(reminders.wait, 4)
            reminders.shutdown()
            self.assertFalse(spin(lambda: len(self.starts()) > 2, 2.5))

    def test_a_calendar_without_it(self):
        reminders = calendar_reminders.CalendarReminders(self.root, self.root, 'calendar/start', False)
        self.assertIsNone(reminders.process)
        self.assertFalse(reminders.timer)
        reminders.shutdown()


if __name__ == '__main__':
    unittest.main()
