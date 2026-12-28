# SPDX-License-Identifier: GPL-2.0-or-later
"""A reminder with Calendar closed, in a headless session of the real shell. Run by calendar/test-reminders."""
from datetime import datetime, timedelta
import os
from pathlib import Path
import subprocess
import sys
import time

sys.path.insert(0, '/desktop')
import testenv
testenv.isolate(integration=True)

import gi
gi.require_version('Gtk', '3.0')
from gi.repository import Gtk
from unittest.mock import patch

import shell

OUT = Path('/out')


def pump(seconds, done=None, what=''):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        while Gtk.events_pending():
            Gtk.main_iteration_do(False)
        if done and done():
            return
        time.sleep(.02)
    assert not done, f'Timed out waiting for {what}: {[e.summary for e in notes.entries.values()]}'


def shot(name):
    pump(.8)
    subprocess.run(['grim', '-o', 'HEADLESS-1', str(OUT / f'{name}.png')], check=True)


def running(name):
    lines = subprocess.run(['pgrep', '-af', name], capture_output=True, text=True).stdout.splitlines()
    return [line for line in lines if line.split()[1].endswith('/' + name)]


stores = Path.home() / 'GNUstep/Library/LumenCalendar/Stores'
stores.mkdir(parents=True)
due = datetime.now() + timedelta(seconds=9)
start = due + timedelta(minutes=30)
(stores / 'Local.ics').write_text(
    f'BEGIN:VCALENDAR\nVERSION:2.0\nBEGIN:VEVENT\nUID:dentist\nSUMMARY:Dentist\nLOCATION:12 King Street\n'
    f'DTSTART:{start:%Y%m%dT%H%M%S}\nDURATION:PT45M\nBEGIN:VALARM\nACTION:DISPLAY\nTRIGGER:-PT30M\nEND:VALARM\n'
    'END:VEVENT\nEND:VCALENDAR\n')

with patch.object(shell, 'choose_startup_app', return_value=None):
    desktop = shell.Desktop()
notes = desktop.notifications
cues = []
present = notes.present
notes.present = lambda entry, hints: cues.append(entry.summary) or present(entry, hints)

pump(6, lambda: running('LumenCalendarReminders'), 'the reminder program')
assert not running('LumenCalendar'), 'Calendar opened by itself'
pump(12, lambda: cues, 'the reminder')
shot('session-light')
assert cues == ['Dentist'] and not running('LumenCalendar'), cues
entry = next(iter(notes.entries.values()))
assert (entry.name, entry.actions) == ('Calendar', {'default': 'Open', 'snooze': 'Snooze 5 Minutes'}), entry.actions
desktop.toggle_scheme()
notes.toggle()
shot('session-dark')
notes.hide()
desktop.toggle_scheme()
assert notes.activate(entry, 'default')
pump(12, lambda: running('LumenCalendar'), 'Calendar’s window')
pump(3)
shot('session-open')
log = (OUT / 'Calendar Reminders.log').read_text()
assert f'selected {start:%Y-%m-%d}, Dentist' in log, log[-3000:]
assert cues == ['Dentist'] and not notes.entries, (cues, list(notes.entries))
desktop.end_session()
pump(3, lambda: not running('LumenCalendarReminders'), 'the reminder program to leave with the shell')
print('Verified a reminder with Calendar closed, from the session’s start to its end')
