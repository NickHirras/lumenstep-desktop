# SPDX-License-Identifier: GPL-2.0-or-later
"""The time zone bridge against a stand-in for systemd-timedated on a private bus.

Nothing here reaches the system bus or /etc/localtime. The stand-in changes a
link in a temporary folder the way timedated changes the real one.
"""
from __future__ import annotations

import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import gi
gi.require_version('Gtk', '3.0')
from gi.repository import Gio, GLib

import time_zone

DENIED = 'org.freedesktop.DBus.Error.AccessDenied'
NO_AGENT = 'org.freedesktop.DBus.Error.InteractiveAuthorizationRequired'
FAILED = 'org.freedesktop.DBus.Error.Failed'
_INTERFACE = '''<node><interface name="org.freedesktop.timedate1">
  <method name="SetTimezone"><arg type="s" direction="in"/><arg type="b" direction="in"/></method>
</interface></node>'''


def connect(address):
    return Gio.DBusConnection.new_for_address_sync(
        address, Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT | Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION,
        None, None)


class StandIn:
    """systemd-timedated's SetTimezone on a private bus.

    `answer` is 'allow', or the D-Bus error to refuse with, as timedated does
    when polkit says no. `calls` records every request that arrived.
    """

    def __init__(self, address, localtime, zone='America/Chicago'):
        self.answer = 'allow'
        self.calls = []
        self.localtime = Path(localtime)
        self.link(zone)
        self._owned = threading.Event()
        self._loop = None
        self._thread = threading.Thread(target=self._serve, args=(address,), daemon=True)
        self._thread.start()
        if not self._owned.wait(10):
            raise RuntimeError('The stand-in could not take its name on the bus')

    def link(self, zone):
        fresh = self.localtime.with_name('.' + self.localtime.name + '.new')
        fresh.unlink(missing_ok=True)
        os.symlink(f'/usr/share/zoneinfo/{zone}', fresh)
        os.replace(fresh, self.localtime)

    def _serve(self, address):
        context = GLib.MainContext()
        context.push_thread_default()
        bus = connect(address)
        bus.register_object(time_zone.OBJECT, Gio.DBusNodeInfo.new_for_xml(_INTERFACE).interfaces[0],
                            self._called, None, None)
        Gio.bus_own_name_on_connection(bus, time_zone.SERVICE, Gio.BusNameOwnerFlags.NONE,
                                       lambda *_: self._owned.set(), None)
        self._loop = GLib.MainLoop.new(context, False)
        self._loop.run()
        bus.close_sync(None)
        context.pop_thread_default()

    def _called(self, _bus, _sender, _path, _interface, _method, parameters, invocation):
        zone, interactive = parameters.unpack()
        self.calls.append((zone, interactive))
        if not time_zone.valid_zone(zone):
            invocation.return_dbus_error('org.freedesktop.DBus.Error.InvalidArgs',
                                         f"Invalid or not installed time zone '{zone}'")
        elif self.answer != 'allow':
            invocation.return_dbus_error(self.answer, 'Permission denied')
        else:
            self.link(zone)
            invocation.return_value(None)

    def stop(self):
        if self._loop is not None:
            self._loop.quit()
        self._thread.join(5)


def spin(until, seconds=5):
    """Run the main loop until `until()` holds."""
    context = GLib.MainContext.default()
    deadline = time.monotonic() + seconds
    while not until() and time.monotonic() < deadline:
        context.iteration(False)
        time.sleep(0.01)
    return until()


class NamesTest(unittest.TestCase):
    def test_only_this_systems_zones_pass(self):
        for name in ('America/Chicago', 'Europe/Berlin', 'America/Argentina/Buenos_Aires', 'UTC', 'Etc/UTC'):
            self.assertTrue(time_zone.valid_zone(name), name)
        for name in ('', 'Nowhere/Town', '../etc/passwd', 'America/../../etc/passwd', '/usr/share/zoneinfo/UTC',
                     'America//Chicago', 'America/Chicago/', 'America/Chicago\n', 'America/Chicago;reboot',
                     'America/Chi cago', 'zone.tab', 'posix/America/Chicago', 'right/UTC', 'localtime', 'posixrules',
                     'America', 'A' * 65, None, 7, b'UTC', ['UTC']):
            self.assertFalse(time_zone.valid_zone(name), name)

    def test_the_zone_in_effect_is_read_as_systemd_reads_it(self):
        with tempfile.TemporaryDirectory() as folder:
            link = Path(folder, 'localtime')
            self.assertEqual(time_zone.system_zone(link), 'UTC')        # no file means UTC
            link.symlink_to('/usr/share/zoneinfo/Europe/Berlin')
            self.assertEqual(time_zone.system_zone(link), 'Europe/Berlin')
            link.unlink()
            link.symlink_to('../usr/share/zoneinfo/America/Chicago')
            self.assertEqual(time_zone.system_zone(link), 'America/Chicago')
            for target in ('/usr/share/zoneinfo/Nowhere/Town', '/etc/passwd', '/usr/share/zoneinfo/../../etc/passwd'):
                link.unlink()
                link.symlink_to(target)
                self.assertIsNone(time_zone.system_zone(link), target)
            link.unlink()
            shutil.copy('/usr/share/zoneinfo/Europe/Berlin', link)      # a copy has no name
            self.assertIsNone(time_zone.system_zone(link))

    def test_a_stand_in_replaces_the_systems_file_and_bus(self):
        with tempfile.TemporaryDirectory() as folder, \
                patch.dict(os.environ, LUMEN_LOCALTIME=str(Path(folder, 'localtime'))):
            Path(folder, 'localtime').symlink_to('/usr/share/zoneinfo/Asia/Tokyo')
            self.assertEqual(time_zone.system_zone(), 'Asia/Tokyo')
            with patch.object(Gio, 'bus_get_sync') as bus:
                time_zone.default_bus()
            bus.assert_called_once_with(Gio.BusType.SESSION, None)


@unittest.skipUnless(shutil.which('dbus-daemon'), 'dbus-daemon is required')
class WithStandIn(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.folder = Path(cls.enterClassContext(tempfile.TemporaryDirectory()))
        cls.daemon = subprocess.Popen(
            ['dbus-daemon', '--session', '--nofork', '--print-address', f'--address=unix:dir={cls.folder}'],
            stdout=subprocess.PIPE, text=True)
        cls.addClassCleanup(cls.daemon.wait)
        cls.addClassCleanup(cls.daemon.terminate)
        cls.address = cls.daemon.stdout.readline().strip()
        cls.localtime = cls.folder / 'localtime'
        cls.stand_in = StandIn(cls.address, cls.localtime)
        cls.addClassCleanup(cls.stand_in.stop)
        cls.bus = connect(cls.address)

    def setUp(self):
        self.stand_in.answer = 'allow'
        self.stand_in.link('America/Chicago')
        self.stand_in.calls.clear()

    def service(self, **options):
        return time_zone.TimeZoneService(**dict(dict(enabled=True, connect=lambda: self.bus,
                                                     localtime=self.localtime), **options))


class ServiceTest(WithStandIn):
    def test_a_valid_zone_is_applied_with_interactive_authorization(self):
        service = self.service()
        self.assertEqual(service.zone(), 'America/Chicago')
        self.assertEqual(service.set('America/New_York'), 'America/New_York')
        self.assertEqual(self.stand_in.calls, [('America/New_York', True)])
        self.assertEqual(service.zone(), 'America/New_York')

    def test_a_name_that_is_not_a_zone_never_leaves_the_process(self):
        service = self.service()
        for name in ('Nowhere/Town', '../etc/passwd', '', 'America/Chicago;reboot', None):
            with self.assertRaises(time_zone.TimeZoneError) as refused:
                service.set(name)
            self.assertEqual(refused.exception.kind, time_zone.INVALID)
        self.assertEqual(self.stand_in.calls, [])
        self.assertEqual(service.zone(), 'America/Chicago')

    def test_a_canceled_or_refused_authorization_changes_nothing(self):
        service = self.service()
        for answer, kind in ((DENIED, time_zone.DENIED), (NO_AGENT, time_zone.NO_AGENT), (FAILED, time_zone.FAILED)):
            self.stand_in.answer = answer
            with self.assertRaises(time_zone.TimeZoneError) as refused:
                service.set('Europe/Berlin')
            self.assertEqual(refused.exception.kind, kind)
            self.assertEqual(service.zone(), 'America/Chicago')

    def test_a_missing_service_is_reported_and_a_disabled_one_is_never_asked(self):
        elsewhere = self.service(connect=lambda: connect(self.address))
        with patch.object(time_zone, 'SERVICE', 'org.lumenstep.NobodyHome'):
            with self.assertRaises(time_zone.TimeZoneError) as refused:
                elsewhere.set('Europe/Berlin')
        self.assertEqual(refused.exception.kind, time_zone.UNAVAILABLE)
        preview = self.service(enabled=False, connect=Mock(side_effect=AssertionError('asked for a bus')))
        self.assertEqual(preview.reason, 'preview')
        with self.assertRaises(time_zone.TimeZoneError) as refused:
            preview.set('Europe/Berlin')
        self.assertEqual(refused.exception.kind, time_zone.UNAVAILABLE)
        self.assertEqual(self.stand_in.calls, [])

    def test_a_change_that_did_not_take_is_a_failure(self):
        service = self.service()
        with patch.object(self.stand_in, 'link'):       # answers yes and changes nothing
            with self.assertRaises(time_zone.TimeZoneError) as refused:
                service.set('Europe/Berlin')
        self.assertEqual(refused.exception.kind, time_zone.FAILED)

    def test_the_follower_reports_a_change_made_anywhere(self):
        seen = []
        follower = time_zone.Follower(seen.append, localtime=self.localtime)
        self.addCleanup(follower.stop)
        self.assertEqual(follower.zone, 'America/Chicago')
        self.stand_in.link('Asia/Tokyo')        # as timedatectl would, with no Settings involved
        self.assertTrue(spin(lambda: seen))
        self.assertEqual(seen, ['Asia/Tokyo'])
        self.assertFalse(follower.check())      # the same zone is not reported twice
        Path(self.folder, 'unrelated').write_text('x')
        spin(lambda: False, 0.3)
        self.assertEqual(seen, ['Asia/Tokyo'])


class BridgeTest(WithStandIn):
    """System Settings' private channel: what the page asks for and what it is told."""

    def setUp(self):
        super().setUp()
        import settings
        self.settings = settings
        self.view = settings.Settings.__new__(settings.Settings)
        self.view.channel = object()
        self.view.note, self.view.note_page, self.view.last = '', 0, None
        self.view.undo, self.view.redo = [], []
        self.view.desktop, self.view.appearance, self.view.inputs = Mock(), Mock(), None
        self.view.publish = Mock()
        self.view.time_zone = self.service()
        self.view.time_zone_busy, self.view.time_zone_result = False, ''
        self.view.time_zone_follower = time_zone.Follower(self.view._time_zone_changed, localtime=self.localtime)
        self.addCleanup(self.view.time_zone_follower.stop)
        self.applied = self.enterContext(patch.object(time_zone, 'apply_to_process'))

    def ask(self, zone):
        self.view.dispatch(self.view.channel, ['timeZone.set', zone])
        spin(lambda: not self.view.time_zone_busy)
        return self.view.time_zone_state()['timeZone']

    def test_a_chosen_zone_is_applied_and_everything_showing_time_follows(self):
        self.assertEqual(self.view.time_zone_state()['timeZone'],
                         dict(zone='America/Chicago', editable=True, reason='', busy=False, result=''))
        self.view.dispatch(self.view.channel, ['timeZone.set', 'America/New_York'])
        self.assertTrue(self.view.time_zone_state()['timeZone']['busy'])    # the page waits with the prompt
        self.view.dispatch(self.view.channel, ['timeZone.set', 'Asia/Tokyo'])  # a second click asks nothing more
        self.assertTrue(spin(lambda: not self.view.time_zone_busy))
        self.assertEqual(self.view.time_zone_state()['timeZone'],
                         dict(zone='America/New_York', editable=True, reason='', busy=False, result='changed'))
        self.assertEqual(self.stand_in.calls, [('America/New_York', True)])
        self.assertEqual(self.view.note_page, self.settings.PAGES['desktop'])
        self.applied.assert_called_once_with('America/New_York')
        self.view.desktop.layers.panel.redraw.assert_called_once_with()
        self.view.desktop.clock_popover.on_time_zone_changed.assert_called_once_with()
        self.view.desktop.widgets.on_time_zone_changed.assert_called_once_with()

    def test_an_invalid_name_is_refused_before_the_system_is_asked(self):
        for name in ('Nowhere/Town', '../../etc/passwd', '', 7, None, ['America/Chicago'], {'zone': 'UTC'}):
            self.assertEqual(self.ask(name), dict(zone='America/Chicago', editable=True, reason='', busy=False,
                                                  result='invalid'), name)
        self.assertEqual(self.stand_in.calls, [])
        self.applied.assert_not_called()

    def test_a_canceled_authorization_leaves_everything_as_it_was(self):
        self.stand_in.answer = DENIED
        self.assertEqual(self.ask('Europe/Berlin'), dict(zone='America/Chicago', editable=True, reason='',
                                                         busy=False, result='denied'))
        self.assertEqual(self.stand_in.calls, [('Europe/Berlin', True)])
        self.applied.assert_not_called()
        self.view.desktop.layers.panel.redraw.assert_not_called()
        self.view.desktop.clock_popover.on_time_zone_changed.assert_not_called()
        # The page keeps saying so until the next request, then tries again.
        self.stand_in.answer = 'allow'
        self.assertEqual(self.ask('Europe/Berlin')['result'], 'changed')
        self.assertEqual(self.view.time_zone.zone(), 'Europe/Berlin')

    def test_the_zone_already_in_effect_asks_nothing(self):
        self.assertEqual(self.ask('America/Chicago')['result'], '')
        self.assertEqual(self.stand_in.calls, [])

    def test_a_preview_session_is_read_only_and_says_why(self):
        self.view.time_zone = self.service(enabled=False, connect=Mock(side_effect=AssertionError('asked for a bus')))
        self.assertEqual(self.ask('Europe/Berlin'), dict(zone='America/Chicago', editable=False, reason='preview',
                                                         busy=False, result='unavailable'))
        self.assertEqual(self.stand_in.calls, [])

    def test_a_change_made_elsewhere_reaches_the_page_and_the_clock(self):
        self.stand_in.link('Australia/Sydney')
        self.assertTrue(spin(lambda: self.applied.called))
        self.applied.assert_called_once_with('Australia/Sydney')
        self.view.desktop.layers.panel.redraw.assert_called_once_with()
        self.view.publish.assert_called()
        self.assertEqual(self.view.time_zone_state()['timeZone']['zone'], 'Australia/Sydney')

    def test_a_change_made_elsewhere_forgets_the_last_refusal(self):
        self.stand_in.answer = DENIED
        self.assertEqual(self.ask('Europe/Berlin')['result'], 'denied')
        self.stand_in.link('Australia/Sydney')
        self.assertTrue(spin(lambda: self.applied.called))
        # "It is still Central Time" would no longer be true.
        self.assertEqual(self.view.time_zone_state()['timeZone'],
                         dict(zone='Australia/Sydney', editable=True, reason='', busy=False, result=''))

    def test_only_an_installed_login_or_a_stand_in_may_change_it(self):
        installed = {'LUMEN_INSTALLED': '1', 'DBUS_SYSTEM_BUS_ADDRESS': 'unix:path=/x'}
        for seated, environment, allowed in (
                (True, {}, False), (True, {'LUMEN_INSTALLED': '1'}, False), (True, installed, True),
                (False, installed, False),      # a nested desktop on an installed computer
                (False, {'LUMEN_LOCALTIME': str(self.localtime)}, True)):
            with patch.dict(os.environ, environment), patch.object(self.settings, 'PERSONAL', seated), \
                    patch.object(self.settings, 'SEAT', seated):
                for name in ('LUMEN_INSTALLED', 'DBUS_SYSTEM_BUS_ADDRESS', 'LUMEN_LOCALTIME'):
                    if name not in environment:
                        os.environ.pop(name, None)
                self.assertEqual(self.settings.may_change_time_zone(), allowed, (seated, environment))


class ProcessTest(unittest.TestCase):
    def test_this_process_follows_a_stand_in_through_tz(self):
        script = ('import os, sys, time, time_zone\n'
                  'os.symlink("/usr/share/zoneinfo/Asia/Tokyo", os.environ["LUMEN_LOCALTIME"])\n'
                  'time_zone.apply_to_process()\n'
                  'print(time.strftime("%Z"), os.environ["TZ"])\n')
        with tempfile.TemporaryDirectory() as folder:
            environment = dict(os.environ, LUMEN_LOCALTIME=str(Path(folder, 'localtime')), TZ='America/Chicago')
            done = subprocess.run([sys.executable, '-B', '-c', script], env=environment, check=True,
                                  capture_output=True, text=True, cwd=os.path.dirname(os.path.abspath(__file__)))
        self.assertEqual(done.stdout.split(), ['JST', 'Asia/Tokyo'])

    def test_without_a_stand_in_tz_is_left_alone(self):
        with patch.dict(os.environ), patch.object(time_zone.time, 'tzset') as reread:
            os.environ.pop('LUMEN_LOCALTIME', None)
            os.environ.pop('TZ', None)
            time_zone.apply_to_process('Asia/Tokyo')
            self.assertNotIn('TZ', os.environ)
        reread.assert_called_once_with()


if __name__ == '__main__':
    unittest.main()
