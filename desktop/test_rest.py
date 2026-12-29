# SPDX-License-Identifier: GPL-2.0-or-later
"""What the shell asks for at rest: services answer once and say when that changes, and its own checks slow down."""
from collections import Counter
import os
import subprocess
import sys
import time
import unittest
from types import SimpleNamespace
from unittest.mock import Mock, patch

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import gi
gi.require_version('Gtk', '3.0')
from gi.repository import Gio, GLib

import held
import rest


def turn(until, seconds=5):
    context, end = GLib.MainContext.default(), time.monotonic() + seconds
    while not until() and time.monotonic() < end:
        context.iteration(False) or time.sleep(.005)
    return until()


class HeldAnswers(unittest.TestCase):
    """On a bus of the test's own."""

    def setUp(self):
        self.bus_process = subprocess.Popen(['dbus-daemon', '--session', '--nofork', '--print-address'],
                                            stdout=subprocess.PIPE, text=True)
        self.addCleanup(self.bus_process.wait)
        self.addCleanup(self.bus_process.stdout.close)
        self.addCleanup(self.bus_process.kill)
        self.address = self.bus_process.stdout.readline().strip()
        self.now, self.told = 100.0, []
        self.service = self.connect()
        self.held = held.Held(lambda: self.told.append(1), bus=self.connect(), clock=lambda: self.now)
        self.addCleanup(self.held.stop)
        self.asked = Mock(side_effect=iter(range(100)))

    def connect(self):
        bus = Gio.DBusConnection.new_for_address_sync(
            self.address, Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT
            | Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION, None, None)
        self.addCleanup(bus.close_sync, None)
        return bus

    def name(self, call='RequestName', name=held.NM):
        values = GLib.Variant('(su)', (name, 0)) if call == 'RequestName' else GLib.Variant('(s)', (name,))
        self.service.call_sync('org.freedesktop.DBus', '/org/freedesktop/DBus', 'org.freedesktop.DBus', call,
                               values, None, 0, -1, None)

    def say(self, interface, member, values):
        self.service.emit_signal(None, '/org/freedesktop/NetworkManager/Devices/1', interface, member, values)
        self.service.flush_sync(None)

    def changed(self, interface):
        self.say(held.PROPERTIES, 'PropertiesChanged', GLib.Variant('(sa{sv}as)', (interface, {}, [])))

    def read(self, key=None):
        return self.held.read('network', key, self.asked)

    def heard(self):
        """Wait for the next word, and forget it."""
        said = turn(lambda: len(self.told))
        self.told.clear()
        return bool(said)

    def test_each_reading_asks_while_no_service_says_when_it_changes(self):
        self.assertEqual([self.read(), self.read()], [0, 1])

    def test_an_answer_is_kept_until_the_service_says_something(self):
        self.name()
        self.assertTrue(self.heard())
        self.assertEqual([self.read(), self.read(), self.read('another route')], [0, 0, 1])
        self.changed(held.NM + '.Device')
        self.assertTrue(self.heard())
        self.assertEqual([self.read(), self.read()], [2, 2])
        self.say(held.NM + '.Settings', 'NewConnection', GLib.Variant('(o)', ('/a',)))
        self.say(held.NM + '.Settings', 'ConnectionRemoved', GLib.Variant('(o)', ('/a',)))
        self.assertTrue(self.heard())
        turn(lambda: self.told, .5)
        self.assertFalse(self.told, 'one change was told more than once')
        self.assertEqual(self.read(), 3)

    def test_the_strength_of_a_network_is_no_news(self):
        self.name()
        self.heard()
        self.read()
        self.changed(held.NM + '.AccessPoint')
        self.changed(held.NM + '.Device.Statistics')
        self.assertFalse(turn(lambda: self.told, .5))
        self.assertEqual(self.read(), 0)

    def test_a_service_that_ends_or_an_old_answer_is_asked_again(self):
        self.name()
        self.heard()
        self.read()
        self.now += held.KEPT_SECONDS + 1
        self.assertEqual(self.read(), 1)
        self.name('ReleaseName')
        self.assertTrue(self.heard())
        self.assertEqual([self.read(), self.read()], [2, 3])

    def test_a_change_while_asking_is_not_overwritten(self):
        self.name()
        self.heard()

        def slow():
            self.held.forget()
            return 'before'
        self.assertEqual(self.held.read('network', None, slow), 'before')
        self.assertEqual(self.read(), 0)


class Resting(unittest.TestCase):
    def setUp(self):
        self.now, self.minute = 100.0, 1
        self.seconds = rest.Seconds(clock=lambda: self.now, minute=lambda: self.minute)
        self.addCleanup(lambda: [self.seconds.stop(check) for check in list(self.seconds.checks)])
        self.count = Counter()
        self.seconds.every_second(lambda: self.count.update(['look']))
        self.seconds.every_second(lambda: self.count.update(['always']), always=True)
        self.seconds.allow()

    def looks(self, seconds):
        self.count.clear()
        for _ in range(seconds):
            self.now += 1
            self.assertTrue(self.seconds.tick())
        self.assertEqual(self.count['always'], seconds)
        return self.count['look']

    def test_a_quiet_shell_looks_every_ten_seconds(self):
        self.assertEqual(self.looks(rest.AWAKE_SECONDS - 1), rest.AWAKE_SECONDS - 1)
        self.assertEqual(self.looks(60), 6)
        self.seconds.stir()
        self.assertEqual(self.looks(3), 3)

    def test_the_clock_changes_on_time(self):
        self.looks(20)
        self.assertEqual(self.looks(1), 0)
        self.minute += 1
        self.assertEqual(self.looks(1), 1)

    def test_nothing_rests_while_a_part_is_busy(self):
        busy = [True]
        self.seconds.every_second(lambda: None, busy=lambda: busy[0])
        self.assertEqual(self.looks(60), 60)
        busy.clear(), busy.append(False)
        self.assertLess(self.looks(60), 13)

    def test_without_events_that_wake_it_nothing_rests(self):
        self.seconds.allow(False)
        self.assertEqual(self.looks(60), 60)

    def test_a_check_that_fails_keeps_the_others(self):
        self.seconds.every_second(lambda: 1 / 0)
        self.seconds.every_second(lambda: self.count.update(['later']))
        self.seconds.stir()
        with patch('traceback.print_exc') as said:
            self.looks(3)
        self.assertEqual((self.count['later'], said.call_count), (3, 3))


class StatusReading(unittest.TestCase):
    def setUp(self):
        try:
            import settings
        except (ImportError, ValueError, RuntimeError) as error:
            self.skipTest(str(error))
        self.module = settings
        self.enterContext(patch.object(settings, 'AUDIO', True))
        closed = lambda: SimpleNamespace(native_output=None)
        self.settings = settings.Settings.__new__(settings.Settings)
        vars(self.settings).update(
            channel=None, looked=time.monotonic(), pulse=SimpleNamespace(live=True), refresh=Mock(),
            desktop=SimpleNamespace(layers=SimpleNamespace(controls=SimpleNamespace(output=None))),
            power_controls=SimpleNamespace(output=None), power_manager=SimpleNamespace(settling=False),
            network_controls=closed(), bluetooth_controls=closed(), casting_controls=closed(), quick_settings=closed())

    def looks(self):
        self.settings.refresh.reset_mock()
        self.assertTrue(self.settings._look())
        return self.settings.refresh.called

    def test_it_is_read_often_only_while_it_shows_or_nothing_tells(self):
        s = self.settings
        self.assertFalse(self.looks())
        for thing, name, value in ((s, 'channel', object()), (s.power_controls, 'output', 'HEADLESS-1'),
                                   (s.desktop.layers.controls, 'output', 'HEADLESS-1'),
                                   (s.quick_settings, 'native_output', 'HEADLESS-1'),
                                   (s.network_controls, 'native_output', 'HEADLESS-1'),
                                   (s.power_manager, 'settling', True), (s.pulse, 'live', False)):
            with self.subTest(name), patch.object(thing, name, value):
                self.assertTrue(self.looks())
        s.looked -= self.module.REST_SECONDS
        self.assertTrue(self.looks())

    def test_news_during_a_reading_asks_for_another(self):
        self.settings.pending = True
        self.settings._news()
        self.assertTrue(self.settings.look_again)


if __name__ == '__main__':
    unittest.main()
