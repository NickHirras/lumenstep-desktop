# SPDX-License-Identifier: GPL-2.0-or-later
"""What one program can take of the tray. Run inside `dbus-run-session -- xvfb-run`."""
import os
import sys
import time
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()
import gi
gi.require_version('Gtk', '3.0')
from gi.repository import Gio, GLib

import tray

ITEM = Gio.DBusNodeInfo.new_for_xml('''<node><interface name="org.kde.StatusNotifierItem">
<property name="Title" type="s" access="read"/><property name="Menu" type="o" access="read"/><property name="Status" type="s" access="read"/>
<signal name="NewTitle"/></interface></node>''').interfaces[0]


def pump(until, seconds=5):
    end = time.monotonic() + seconds
    while not until() and time.monotonic() < end:
        GLib.MainContext.default().iteration(False)
        time.sleep(.001)
    return until()


class TrayTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tray = tray.Tray(Mock(network_applet=None))

    def setUp(self):
        address = Gio.dbus_address_get_for_bus_sync(Gio.BusType.SESSION)
        self.app = Gio.DBusConnection.new_for_address_sync(
            address, Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT |
            Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION, None, None)
        self.reads, self.title = 0, 'Sample'

    def tearDown(self):
        self.app.close_sync()
        self.assertTrue(pump(lambda: not self.tray.items))  # They leave with the program.

    def prop(self, _bus, _sender, _path, _interface, name):
        self.reads += name == 'Title'
        if name == 'Menu':
            return GLib.Variant('o', '/Menu')
        return GLib.Variant('s', self.title if name == 'Title' else 'Active')

    def register(self, path):
        self.app.register_object(path, ITEM, None, self.prop, None)
        done = []
        self.app.call(self.tray.bus.get_unique_name(), tray.PATH, tray.WATCHER, 'RegisterStatusNotifierItem',
                      GLib.Variant('(s)', (path,)), None, 0, 2000, None,
                      lambda bus, result: done.append(self.finish(bus, result)))
        self.assertTrue(pump(lambda: done))
        return done[0]

    @staticmethod
    def finish(bus, result):
        try:
            bus.call_finish(result)
            return ''
        except GLib.Error as error:
            return error.message

    def test_a_program_that_changes_its_item_all_the_time_is_read_now_and_then(self):
        self.assertEqual(self.register('/one'), '')
        item, = self.tray.items.values()
        self.assertTrue(pump(lambda: item.indicator))
        self.reads, start = 0, time.monotonic()
        self.title = 'Nearly\n\u202edone' + 'x' * 5000
        while time.monotonic() - start < .5:
            for _ in range(20):
                self.app.emit_signal(None, '/one', 'org.kde.StatusNotifierItem', 'NewTitle', None)
            pump(lambda: False, .005)
        self.assertLessEqual(self.reads, 8)
        # The last change is never the one that is dropped.
        self.title = 'Done'
        self.app.emit_signal(None, '/one', 'org.kde.StatusNotifierItem', 'NewTitle', None)
        self.assertTrue(pump(lambda: item.indicator and item.indicator.title == 'Done'))

    def test_a_title_is_one_short_line(self):
        self.title = 'Nearly\n\u202edone' + 'x' * 5000
        self.register('/one')
        item, = self.tray.items.values()
        self.assertTrue(pump(lambda: item.indicator))
        self.assertLessEqual(len(item.indicator.title), tray.TITLE_LENGTH)
        self.assertTrue(item.indicator.title.startswith('Nearly done'))
        self.assertNotRegex(item.indicator.title, '[\n\u202e]')

    def test_one_program_cannot_fill_the_panel(self):
        answers = [self.register(f'/item{i}') for i in range(tray.MAX_PER_PROGRAM + 1)]
        self.assertEqual(set(answers[:-1]), {''})
        self.assertIn('Too many tray items', answers[-1])
        self.assertEqual(len(self.tray.items), tray.MAX_PER_PROGRAM)

    def test_only_the_network_applet_stands_in_for_the_network_menu(self):
        offered = self.tray.settings.set_network_applet
        offered.reset_mock()
        self.register(tray.NETWORK_PATH)
        item, = self.tray.items.values()
        self.assertTrue(pump(lambda: item.indicator or offered.called))
        self.assertFalse(offered.called)
        self.assertEqual(item.indicator.title, 'Sample')  # An item like any other.

    def test_the_network_applet_is_known_by_its_program(self):
        offered = self.tray.settings.set_network_applet
        offered.reset_mock()
        with patch.object(tray, 'NETWORK_PROGRAM', os.path.realpath(sys.executable)):
            self.register(tray.NETWORK_PATH)
            item, = self.tray.items.values()
            self.assertTrue(pump(lambda: offered.called))
        self.assertIs(offered.call_args.args[0], item)
        self.assertIsNone(item.indicator)


if __name__ == '__main__':
    unittest.main()
