# SPDX-License-Identifier: GPL-2.0-or-later
"""Calendar's reminder program, alone and beside its window. Run by calendar/test-reminders."""
from datetime import datetime, timedelta
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest

from gi.repository import Gio, GLib

sys.path.insert(0, '/source/desktop')
from notifications import Store  # noqa: E402

OUT = Path('/out')
APP = '/opt/LumenCalendar.app/LumenCalendarReminders'
STORES = Path.home() / 'GNUstep/Library/LumenCalendar/Stores'
STATE = STORES.parent / 'Reminders.plist'


class Host(Store):
    """The shell's notification store without its windows."""

    def __init__(self):
        super().__init__()
        self.shown = []

    def notify(self, owner, app, replace, icon, summary, *rest):
        ident = super().notify(owner, app, replace, icon, summary, *rest)
        self.shown.append(summary)
        return ident

    def present(self, entry, hints):
        return True


runtime = Path(tempfile.mkdtemp())
os.environ.update(XDG_RUNTIME_DIR=str(runtime), XDG_DATA_HOME=str(runtime / 'data'), LANG='C.UTF-8',
                  LUMEN_PERSONAL='1', LUMEN_LOCALTIME=str(runtime / 'zone/localtime'))
(runtime / 'data/applications').mkdir(parents=True)
(runtime / 'data/applications/org.lumenstep.calendar.desktop').write_text(
    '[Desktop Entry]\nName=Calendar\nExec=true\nType=Application\n')
(runtime / 'zone').mkdir()
(runtime / 'lumen-appearance').write_text(f"{os.getenv('LUMEN_TEST_APPEARANCE', 'light')} 4263eb 0")
HOST = Host()
HOST.start(Gio.bus_get_sync(Gio.BusType.SESSION))
context = GLib.MainContext.default()


def spin(seconds):
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        while context.iteration(False):
            pass
        time.sleep(.01)


class Reminders(unittest.TestCase):
    def setUp(self):
        shutil.rmtree(STORES.parent, ignore_errors=True)
        STORES.mkdir(parents=True)
        self.folder = Path(tempfile.mkdtemp())
        self.clock = self.folder / 'clock'
        self.offset = 0
        self.set_clock(0)
        self.zone('America/Toronto')
        self.opened = self.folder / 'opened'
        self.script = self.folder / 'start'
        self.script.write_text(f'#!/bin/bash\nprintf "%s\\n" "$*" >>{self.opened}\n')
        self.log = OUT / f'{self.id().rsplit(".", 1)[1]}.log'
        self.log.unlink(missing_ok=True)
        HOST.entries.clear()
        HOST.shown.clear()
        self.events = {}
        self.programs = []

    def tearDown(self):
        for program in self.programs:
            if program.poll() is None:
                program.kill()
            program.wait()
            if program.stdin:
                program.stdin.close()
        self.assertNotRegex(self.text(), r'(?i)exception|unrecognized selector')

    # ---- What a test does ----

    def now(self):
        return datetime.now() + timedelta(seconds=self.offset)

    def set_clock(self, offset):
        self.offset = offset
        fresh = self.folder / 'fresh'
        fresh.write_text(str(offset))
        fresh.rename(self.clock)

    def zone(self, name):
        link = runtime / 'zone/fresh'
        link.symlink_to(f'/usr/share/zoneinfo/{name}')
        link.rename(runtime / 'zone/localtime')
        os.environ['TZ'] = name
        time.tzset()

    def event(self, title, due, before=15, extra='', alarms=None, place='', uid=None):
        """An event whose alert, BEFORE minutes ahead of it, is DUE seconds from now.

        A busy computer needs some of them to read the calendar: what is new and already past is not given."""
        start = self.now() + timedelta(seconds=due, minutes=before)
        self.events[uid or title] = (
            f'BEGIN:VEVENT\nUID:{uid or title}\nSUMMARY:{title}\nLOCATION:{place}\nDTSTART:{start:%Y%m%dT%H%M%S}\n'
            f'DURATION:PT30M\n{extra}'
            + ''.join(f'BEGIN:VALARM\nACTION:DISPLAY\nTRIGGER:-PT{m}M\nEND:VALARM\n' for m in alarms or [before])
            + 'END:VEVENT\n')
        self.save()
        return start

    def save(self):
        fresh = STORES / '.fresh'
        fresh.write_text('BEGIN:VCALENDAR\nVERSION:2.0\n' + ''.join(self.events.values()) + 'END:VCALENDAR\n')
        fresh.rename(STORES / 'Local.ics')

    def start(self, *command):
        with self.log.open('a') as log:
            program = subprocess.Popen(
                command or [APP], stdin=subprocess.PIPE, stdout=log, stderr=log,
                env=dict(os.environ, LUMEN_CALENDAR_CLOCK=str(self.clock), LUMEN_CALENDAR_START=str(self.script)))
        self.programs.append(program)
        return program

    def service(self):
        program = self.start()
        self.wait(lambda: 'reminders are given by' in self.text(), 'it did not start')
        spin(.2)
        return program

    def text(self):
        return self.log.read_text(errors='replace') if self.log.exists() else ''

    def wait(self, true, message, seconds=8):
        end = time.monotonic() + seconds
        while not true():
            if time.monotonic() > end:
                self.fail(f'{message}. Showing {self.showing()}, shown {HOST.shown}\n{self.text()[-3000:]}')
            spin(.05)

    @staticmethod
    def hour(start):
        return f'{start.hour % 12 or 12}:{start:%M}'

    def showing(self):
        return [entry.summary for entry in HOST.entries.values() if entry.actions]

    def entry(self, title):
        return next(e for e in HOST.entries.values() if e.summary == title and e.actions)

    def given(self, *titles, settle=.6):
        """These notifications, each once, and no other."""
        self.wait(lambda: len(HOST.shown) >= len(titles), f'expected {titles}')
        spin(settle)
        self.assertEqual(sorted(HOST.shown), sorted(titles), self.text()[-3000:])
        HOST.shown.clear()


class Closed(Reminders):
    """No window at all."""

    def test_given_once_snoozed_and_opened(self):
        start = self.event('Dentist', 4, place='Main St 4')
        self.service()
        self.given('Dentist', settle=1.5)
        entry = self.entry('Dentist')
        self.assertEqual(entry.name, 'Calendar')
        self.assertTrue(entry.body.endswith(' · Main St 4'), entry.body)
        HOST.activate(entry, 'snooze')
        spin(.5)
        self.assertEqual(self.showing(), [])
        self.set_clock(290)
        spin(.5)
        self.assertEqual(HOST.shown, [])
        self.set_clock(301)
        self.given('Dentist')
        HOST.activate(self.entry('Dentist'), 'default')
        self.wait(lambda: self.opened.exists() and self.opened.read_text(), 'Calendar was not opened')
        self.assertEqual(self.opened.read_text(), f'-SelectEvent Dentist -SelectDate {start:%Y-%m-%d}\n')
        self.set_clock(700)
        spin(.5)
        self.assertEqual((HOST.shown, self.showing()), ([], []))

    def test_missed_ones_come_together_once(self):
        for minute in range(5):
            self.event(f'Missed {minute}', 600 + 60 * minute)
        self.event('Long past', -90000)
        self.service()
        self.set_clock(3 * 3600)     # as a computer wakes from sleep
        title = '5 reminders while you were away'
        self.given(title)
        entry = self.entry(title)
        self.assertEqual(entry.body, 'Missed 0 · Missed 1 · Missed 2 and 2 more')
        self.assertEqual(sorted(entry.actions), ['default'])
        HOST.close(entry)
        spin(.4)
        self.set_clock(3 * 3600 + 30)
        spin(.5)
        self.assertEqual(HOST.shown, [])
        self.assertNotIn(b'<string>Missed 0</string>', STATE.read_bytes())
        # One alone says what it is.
        self.event('Single', 600)
        spin(.5)
        self.set_clock(5 * 3600)
        self.given('Single')
        # What is older than a day is no longer news.
        self.event('Yesterday', 600)
        spin(.5)
        self.set_clock(40 * 3600)
        spin(.8)
        self.assertEqual(HOST.shown, [])

    def test_a_clock_put_right(self):
        self.event('Early', 3600)
        self.service()
        self.set_clock(3602)         # five hours fast, or one
        self.given('Early')
        self.set_clock(3600)         # a correction of seconds says nothing again
        spin(.8)
        self.assertEqual(HOST.shown, [])
        self.set_clock(0)            # put right: its time is still to come
        spin(.5)
        self.assertEqual(HOST.shown, [])
        self.set_clock(3602)
        self.given('Early')
        self.assertEqual(self.showing(), ['Early'])

    def test_changes_to_the_calendar(self):
        self.service()
        self.event('Added', 4)
        self.given('Added')
        self.events.clear()
        self.save()
        self.wait(lambda: self.showing() == [], 'an alert outlived its event')
        # A new event whose alert time has gone by is not news.
        self.event('Too late', -60)
        spin(1)
        self.assertEqual(HOST.shown, [])
        # A second alert for one date takes the place of the first.
        self.event('Two alerts', 4, before=30, alarms=[30, 20])
        self.given('Two alerts')
        self.set_clock(602)
        self.given('Two alerts')
        self.assertEqual(self.showing(), ['Two alerts'])

    def test_repeating(self):
        start = self.event('Walk', 4, extra='RRULE:FREQ=DAILY\n')
        tomorrow = start + timedelta(days=1)
        self.event('Walk later', 4 + 86400 + 3600, uid=f'LumenOccurrence-{tomorrow:%Y-%m-%d}-Walk')
        self.service()
        self.given('Walk')
        HOST.close(self.entry('Walk'))
        self.set_clock(86400 + 10)   # a date changed on its own has its own alert
        spin(.8)
        self.assertEqual(HOST.shown, [])
        self.set_clock(86400 + 3603)
        self.given('Walk later')
        self.set_clock(2 * 86400 + 3)
        self.given('Walk')

    def test_another_process_goes_on_from_there(self):
        self.event('Answered', 4)
        start = self.event('Unanswered', 4)
        self.event('Asleep', 4)
        first = self.service()
        self.given('Answered', 'Unanswered', 'Asleep')
        HOST.close(self.entry('Answered'))
        HOST.activate(self.entry('Asleep'), 'snooze')
        spin(.4)
        first.kill()
        first.wait()
        spin(.3)
        self.assertEqual(self.showing(), [])
        self.log.unlink()
        self.service()
        self.given('Unanswered')     # an answer cannot reach a process that is gone
        self.assertIn(self.hour(start), self.entry('Unanswered').body)
        self.set_clock(240)          # asleep for five minutes, counted from the answer
        spin(.5)
        self.assertEqual(HOST.shown, [])
        self.set_clock(302)
        self.given('Asleep')
        STATE.write_text('not a list')
        self.programs[-1].kill()
        self.log.unlink()
        self.service()
        spin(.5)
        self.assertEqual(HOST.shown, [])

    def test_time_zone(self):
        self.event('Local time', 4 + 3600)
        self.service()
        spin(.3)
        self.zone('America/Halifax')     # an hour ahead: the event's own hour comes sooner
        self.given('Local time')

    def test_one_owner_and_the_end_of_the_session(self):
        self.event('Once', 3)
        first = self.service()
        second = self.start()
        self.wait(lambda: 'given by another' in self.text(), 'two owners')
        self.given('Once')
        first.stdin.close()          # the shell that started it is gone
        self.assertEqual(first.wait(timeout=5), 0)
        spin(.4)
        self.assertIsNone(second.poll())
        self.given('Once')           # still unanswered, and answerable again

    def test_asleep(self):
        for number in range(300):
            self.event(f'Event {number}', 86400 * 3 + 600 * number)
        self.event('Later today', 1200)
        program = self.service()
        spin(1)

        def switches():
            total = 0
            for task in Path(f'/proc/{program.pid}/task').iterdir():
                total += int(re.search(r'^voluntary_ctxt_switches:\s+(\d+)', (task / 'status').read_text(), re.M)[1])
            return total
        before = switches()
        time.sleep(10)
        woke = switches() - before
        rollup = Path(f'/proc/{program.pid}/smaps_rollup').read_text()
        sizes = {key: int(re.search(rf'^{key}:\s+(\d+)', rollup, re.M)[1]) // 1024 for key in ('Rss', 'Pss', 'Private_Dirty')}
        maps = Path(f'/proc/{program.pid}/maps').read_text()
        print(f'Asleep: {woke} wakeups in 10 s, {sizes} MB, threads {len(os.listdir(f"/proc/{program.pid}/task"))}')
        self.assertEqual(woke, 0)
        self.assertLess(sizes['Private_Dirty'], 24)
        self.assertNotIn('libgnustep-gui', maps)


class Window(Reminders):
    """The window opens and closes around the alerts."""

    def window(self):
        before = self.text().count('LumenCalendar[')
        program = self.start('bash', '/source/calendar/start')
        self.wait(lambda: subprocess.run(['xdotool', 'search', '--onlyvisible', '--name', '^Calendar'],
                                         capture_output=True).stdout, 'no window', 15)
        self.wait(lambda: self.text().count('LumenCalendar[') > before and 'given by' in self.text().split('LumenCalendar[')[-1]
                  or self.text().count('reminders are given by') >= 2, 'the window took no part')
        self.win = subprocess.run(['xdotool', 'search', '--onlyvisible', '--name', '^Calendar'],
                                  capture_output=True, text=True).stdout.split()[0]
        subprocess.run(['xdotool', 'windowfocus', self.win])
        spin(.4)
        return program

    def close(self, program):
        program.send_signal(signal.SIGTERM)
        program.wait(timeout=8)
        spin(.4)

    def press(self, key):
        subprocess.run(['xdotool', 'windowfocus', self.win, 'key', key])

    def test_open_and_closed_around_an_alert(self):
        start = self.event('First', 4)
        self.service()
        self.given('First')
        window = self.window()       # opened on an alert that waits
        self.wait(lambda: 'reminder alert: First' in self.text(), 'the window does not show it')
        self.assertRegex(self.text(), rf'reminder alert: First, (Tomorrow, )?{self.hour(start)}')
        subprocess.run(['import', '-window', self.win, str(OUT / 'waiting.png')])
        self.event('Second', 4)      # one that comes due while it is open
        self.given('Second')
        self.close(window)
        self.assertEqual((HOST.shown, sorted(self.showing())), ([], ['First', 'Second']))
        HOST.close(self.entry('First'))
        # Answered in the window: gone from the notifications.
        window = self.window()
        self.wait(lambda: 'reminder alert: Second' in self.text(), 'not shown again')
        self.press('Escape')
        self.wait(lambda: self.showing() == [], 'answered in the window, and still a notification')
        self.close(window)
        spin(1)
        self.assertEqual(HOST.shown, [])

    def test_snoozed_across_a_close(self):
        self.event('Tea', 4)
        self.service()
        window = self.window()
        self.given('Tea')
        self.wait(lambda: 'reminder alert: Tea' in self.text(), 'the window does not show it')
        self.press('s')
        self.wait(lambda: self.showing() == [], 'snoozed in the window, and still a notification')
        self.close(window)
        self.set_clock(302)
        self.given('Tea')

    def test_the_window_stands_in(self):
        service = self.service()
        window = self.window()
        self.event('Alone', 4)
        service.kill()
        service.wait()
        self.wait(lambda: 'given by this process' in self.text().split('given by another')[-1], 'nobody gives the alerts')
        self.given('Alone')
        self.start()                 # the session starts it again. It waits for its turn.
        self.event('Meanwhile', 4)
        self.given('Meanwhile')
        self.press('Escape')
        self.press('Escape')
        self.wait(lambda: self.showing() == [], 'not answered')
        self.close(window)
        self.event('Afterwards', 4)
        self.given('Afterwards')


if __name__ == '__main__':
    unittest.main(verbosity=2)
