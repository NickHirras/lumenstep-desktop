#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Services of the shell that are made when something asks for them."""
import contextlib
import io
import json
import os
from pathlib import Path
import socket
import stat
import sys
import tempfile
import time
from types import SimpleNamespace
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

from gi.repository import GLib

import desktop_services
import doors
import screen_time


class Service:
    """Answers whoever connects, the way the real ones take their socket over."""
    def __init__(self, server):
        self.server, self.told, self.ended = server, [], False
        server.setblocking(True)

    def greet(self):
        self.server.accept()[0].sendall(b'hello')

    def hidden(self, value):
        self.told.append(value)

    def shutdown(self):
        self.ended = True


class DoorTest(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name)
        self.address = self.folder / 'run' / 'service.sock'
        self.made = []

    def door(self, make=None, **options):
        def ordinary(server):
            self.made.append(Service(server))
            return self.made[-1]
        door = doors.Door('json', make or ordinary, self.address, **options)
        self.addCleanup(door.shutdown)
        return door

    def turn(self, until, seconds=5):
        end = time.monotonic() + seconds
        while not until() and time.monotonic() < end:
            GLib.MainContext.default().iteration(False)
            time.sleep(.002)
        self.assertTrue(until())

    def connect(self):
        client = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.addCleanup(client.close)
        client.settimeout(5)
        client.connect(str(self.address))
        return client

    def test_the_first_connection_makes_the_service_and_reaches_it(self):
        door = self.door()
        self.assertEqual(stat.S_IMODE(self.address.stat().st_mode), 0o600)
        client = self.connect()
        self.assertEqual(self.made, [])
        self.turn(lambda: door.service)
        door.service.greet()
        self.assertEqual(client.recv(16), b'hello')
        self.assertEqual(len(self.made), 1)

    def test_a_request_file_makes_it_now_or_at_the_start(self):
        ask = self.folder / 'out' / 'show-it'
        door = self.door(asked_by=[ask])
        (ask.parent / 'something-else').touch()
        self.turn(lambda: True)
        time.sleep(.1)
        self.turn(lambda: True)
        self.assertIsNone(door.service)
        ask.touch()
        self.turn(lambda: door.service)
        door.shutdown()
        self.assertIsNotNone(self.door(asked_by=[ask]).service)

    def test_a_request_that_is_moved_in_place_counts(self):
        ask = self.folder / 'out' / 'show-it'
        door = self.door(asked_by=[ask])
        (ask.parent / 'draft').write_text('x')
        os.replace(ask.parent / 'draft', ask)
        self.turn(lambda: door.service)

    def test_only_a_running_service_is_told_and_the_last_word_is_kept(self):
        door = self.door()
        door.tell('hidden', 'nobody hears this')
        door.tell('hidden', True, remember=True)
        door.tell('hidden', False, remember=True)
        self.assertIsNone(door.service)
        self.assertEqual(door.open().told, [False])
        door.tell('hidden', True)
        self.assertEqual(door.service.told, [False, True])

    def test_the_desktop_has_it_as_an_attribute(self):
        class Desktop:
            thing = doors.Behind()
        desktop = Desktop()
        self.assertIsNone(getattr(desktop, 'thing', None))
        desktop.doors = {'thing': self.door()}
        self.assertTrue(doors.there(desktop, 'thing'))
        self.assertFalse(doors.there(desktop, 'other'))
        self.assertIsNone(doors.running(desktop, 'thing'))
        self.assertIs(desktop.thing, self.made[0])
        self.assertIs(doors.running(desktop, 'thing'), self.made[0])

    def test_a_desktop_without_doors_works_the_same(self):
        service = SimpleNamespace(seen=[])
        service.hidden = service.seen.append
        desktop = SimpleNamespace(thing=service)
        self.assertTrue(doors.there(desktop, 'thing'))
        doors.tell(desktop, 'thing', 'hidden', 1)
        doors.soon(desktop, 'thing', lambda thing: thing.hidden(2))
        doors.tell(desktop, 'absent', 'hidden', 3)
        self.assertEqual(service.seen, [1, 2])

    def test_soon_does_not_hold_up_the_caller(self):
        door, got = self.door(), []
        door.soon(got.append)
        self.assertEqual((got, self.made), ([], []))
        self.turn(lambda: got)
        door.soon(got.append)
        self.assertEqual(got, [door.service] * 2)

    def test_a_service_that_fails_turns_the_caller_away_and_is_tried_again(self):
        tries = []

        def make(server):
            tries.append(1)
            if len(tries) == 1:
                raise OSError('not today')
            return Service(server)
        door = self.door(make)
        err, sys.stderr = sys.stderr, open(os.devnull, 'w')
        try:
            client = self.connect()
            self.turn(lambda: tries)
        finally:
            sys.stderr.close()
            sys.stderr = err
        self.assertEqual(client.recv(16), b'')
        self.connect()
        self.turn(lambda: door.service)

    def test_making_it_does_not_find_itself(self):
        class Desktop:
            thing = doors.Behind()
        desktop, seen = Desktop(), []

        def make(server):
            seen.append(getattr(desktop, 'thing', None))
            return Service(server)
        desktop.doors = {'thing': self.door(make)}
        self.assertIsNotNone(desktop.thing)
        self.assertEqual(seen, [None])

    def test_making_ahead_keeps_nobody_waiting_when_it_fails(self):
        for module, works in (('json', True), ('no_such_module_here', False)):
            def broken(_server):
                raise ValueError('broken')
            door, told = self.door(None if works else broken), []
            door.module = module
            with contextlib.redirect_stderr(io.StringIO()):
                doors.ready(SimpleNamespace(doors={'thing': door}), ('thing', 'other'),
                            lambda: told.append(door.service))
                self.assertEqual(told, [])
                self.turn(lambda: told)
            self.assertEqual(told, self.made if works else [None])
            door.shutdown()
        doors.ready(SimpleNamespace(), ('thing',), lambda: told.append('at once'))
        self.assertEqual(told[-1], 'at once')

    def test_leaving_closes_the_address_without_making_anything(self):
        door = self.door()
        door.shutdown()
        self.assertFalse(self.address.exists())
        self.assertEqual(self.made, [])
        door.soon()
        other = self.door()
        service = other.open()
        other.shutdown()
        self.assertTrue(service.ended)


class ScreenTimeTest(unittest.TestCase):
    def test_it_counts_without_the_service_and_hands_the_count_over(self):
        with tempfile.TemporaryDirectory() as folder:
            listeners, locked, now = [], [False], [1_800_000_000.0]
            switcher = SimpleNamespace(resolver=None, add_windows_listener=listeners.append,
                                       remove_windows_listener=listeners.remove)
            alone = screen_time.Alone(switcher, Path(folder) / 'time.json', lambda: locked[0])
            alone.tracker._clock = lambda: now[0]
            listeners[0]([{'app_id': 'LumenEditor', 'focused': True}])
            now[0] += 120
            listeners[0]([{'app_id': 'LumenFiles', 'focused': True}])
            now[0] += 60
            alone.tracker.pause()
            locked[0] = True
            listeners[0]([{'app_id': 'LumenMail', 'focused': True}])
            now[0] += 600
            tracker = alone.hand_over()
            self.assertEqual(listeners, [])
            apps = {a['name']: a['minutes'] for a in tracker.snapshot()['today']['apps']}
            self.assertEqual(apps, {'Editor': 2, 'Files': 1})


class NeedsTest(unittest.TestCase):
    def test_what_needs_a_service_from_the_first_minute(self):
        with tempfile.TemporaryDirectory() as folder:
            folder = Path(folder)
            self.assertFalse(desktop_services.has_widgets(folder))
            self.assertFalse(desktop_services.has_schedule(folder / 'threads.json'))
            (folder / 'registry.json').write_text(json.dumps({'widgets': []}))
            self.assertFalse(desktop_services.has_widgets(folder))
            (folder / 'registry.json').write_text(json.dumps({'widgets': [{'widget_id': 'clock'}]}))
            self.assertTrue(desktop_services.has_widgets(folder))
            (folder / 'registry.json').write_text('{')
            self.assertFalse(desktop_services.has_widgets(folder))
            (folder / 'threads.json').write_text(json.dumps({'threads': [{'id': 'a'}]}, indent=2))
            self.assertFalse(desktop_services.has_schedule(folder / 'threads.json'))
            (folder / 'threads.json').write_text(json.dumps({'threads': [{'id': 'a', 'schedule': {}}]}, indent=2))
            self.assertTrue(desktop_services.has_schedule(folder / 'threads.json'))
            self.assertFalse(desktop_services.has_personal_reminders(folder / 'personal-app-reminders.json'))
            (folder / 'personal-app-reminders.json').write_text(json.dumps({'reminders': []}), encoding='utf-8')
            self.assertFalse(desktop_services.has_personal_reminders(folder / 'personal-app-reminders.json'))
            (folder / 'personal-app-reminders.json').write_text(json.dumps({'reminders': [{'id': 'oil'}]}), encoding='utf-8')
            self.assertTrue(desktop_services.has_personal_reminders(folder / 'personal-app-reminders.json'))


if __name__ == '__main__':
    unittest.main()
