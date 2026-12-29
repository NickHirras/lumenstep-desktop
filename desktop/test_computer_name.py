# SPDX-License-Identifier: GPL-2.0-or-later
"""The computer name bridge against a stand-in for systemd-hostnamed on a private bus.

Nothing here reaches the system bus, /etc/hostname or this computer's name.
The stand-in writes a file in a temporary folder the way hostnamed writes the
real one. desktop/computer-name-test asks the real hostnamed, in a container.
"""
from __future__ import annotations

import os
from pathlib import Path
import shutil
import socket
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

import computer_name

DENIED = 'org.freedesktop.DBus.Error.AccessDenied'
NO_AGENT = 'org.freedesktop.DBus.Error.InteractiveAuthorizationRequired'
FAILED = 'org.freedesktop.DBus.Error.Failed'
_INTERFACE = '''<node><interface name="org.freedesktop.hostname1">
  <method name="SetStaticHostname"><arg type="s" direction="in"/><arg type="b" direction="in"/></method>
</interface></node>'''


def connect(address):
    return Gio.DBusConnection.new_for_address_sync(
        address, Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT | Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION,
        None, None)


class StandIn:
    """systemd-hostnamed's SetStaticHostname on a private bus.

    `answer` is 'allow', or the D-Bus error to refuse with, as hostnamed does
    when polkit says no. `calls` records every request that arrived, with
    whether the caller let the system ask for a password.
    """

    def __init__(self, address, hostname, name='maya-laptop'):
        self.answer = 'allow'
        self.calls = []
        self.hostname = Path(hostname)
        self.write(name)
        self._owned = threading.Event()
        self._loop = None
        self._thread = threading.Thread(target=self._serve, args=(address,), daemon=True)
        self._thread.start()
        if not self._owned.wait(10):
            raise RuntimeError('The stand-in could not take its name on the bus')

    def write(self, name):
        fresh = self.hostname.with_name('.' + self.hostname.name + '.new')
        fresh.write_text(name + '\n')
        os.replace(fresh, self.hostname)

    def _serve(self, address):
        context = GLib.MainContext()
        context.push_thread_default()
        bus = connect(address)
        bus.register_object(computer_name.OBJECT, Gio.DBusNodeInfo.new_for_xml(_INTERFACE).interfaces[0],
                            self._called, None, None)
        Gio.bus_own_name_on_connection(bus, computer_name.SERVICE, Gio.BusNameOwnerFlags.NONE,
                                       lambda *_: self._owned.set(), None)
        self._loop = GLib.MainLoop.new(context, False)
        self._loop.run()
        bus.close_sync(None)
        context.pop_thread_default()

    def _called(self, _bus, _sender, _path, _interface, _method, parameters, invocation):
        name, _ = parameters.unpack()
        # hostnamed goes by the message's own flag. Its second argument no longer decides anything.
        asks = bool(invocation.get_message().get_flags() & Gio.DBusMessageFlags.ALLOW_INTERACTIVE_AUTHORIZATION)
        self.calls.append((name, asks))
        if self.answer != 'allow':
            invocation.return_dbus_error(self.answer, 'Permission denied')
        else:
            self.write(name)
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


VALID = ('z16', 'maya-laptop', 'a', '7', 'x-1-y', 'a' * 63)
INVALID = ('', 'Z16', 'maya laptop', '-laptop', 'laptop-', '-', 'maya_laptop', 'maya.local', 'localhost', 'büro',
           'z16\n', 'z16;reboot', '../etc/passwd', 'a' * 64, None, 7, b'z16', ['z16'], {'name': 'z16'})


class NamesTest(unittest.TestCase):
    def test_only_a_name_a_computer_can_have_passes(self):
        for name in VALID:
            self.assertTrue(computer_name.valid_name(name), name)
        for name in INVALID:
            self.assertFalse(computer_name.valid_name(name), name)

    def test_the_rule_is_the_installers(self):
        # installer/engine/finish refuses any other name for a new computer, in Bash.
        finish = Path(__file__).resolve().parent.parent / 'installer/engine/finish'
        self.assertIn('[[ $computer =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]]', finish.read_text())
        self.assertEqual(computer_name._NAME.pattern, '[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?')

    def test_the_name_in_effect_is_the_running_systems(self):
        with patch.dict(os.environ):
            os.environ.pop('LUMEN_HOSTNAME', None)
            with patch.object(socket, 'gethostname', return_value='maya-laptop'):
                self.assertEqual(computer_name.current_name(), 'maya-laptop')
            with patch.object(socket, 'gethostname', side_effect=OSError):
                self.assertEqual(computer_name.current_name(), '')

    def test_a_stand_in_replaces_the_systems_name_and_bus(self):
        with tempfile.TemporaryDirectory() as folder, \
                patch.dict(os.environ, LUMEN_HOSTNAME=str(Path(folder, 'hostname'))), \
                patch.object(socket, 'gethostname', side_effect=AssertionError('read this computer’s name')):
            self.assertEqual(computer_name.current_name(), '')      # no file yet
            Path(folder, 'hostname').write_text('noor-desktop\n')
            self.assertEqual(computer_name.current_name(), 'noor-desktop')
            with patch.object(Gio, 'bus_get_sync') as bus:
                computer_name.default_bus()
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
        cls.hostname = cls.folder / 'hostname'
        cls.stand_in = StandIn(cls.address, cls.hostname)
        cls.addClassCleanup(cls.stand_in.stop)
        cls.bus = connect(cls.address)

    def setUp(self):
        self.stand_in.answer = 'allow'
        self.stand_in.write('maya-laptop')
        self.stand_in.calls.clear()
        # No test here may learn or change what this computer is called.
        self.enterContext(patch.object(socket, 'gethostname', side_effect=AssertionError('read this computer’s name')))

    def service(self, **options):
        return computer_name.ComputerNameService(**dict(dict(enabled=True, connect=lambda: self.bus,
                                                             hostname=self.hostname), **options))


class ServiceTest(WithStandIn):
    def test_a_valid_name_is_applied_with_interactive_authorization(self):
        service = self.service()
        self.assertEqual(service.name(), 'maya-laptop')
        self.assertEqual(service.set('z16'), 'z16')
        self.assertEqual(self.stand_in.calls, [('z16', True)])
        self.assertEqual(service.name(), 'z16')

    def test_a_name_no_computer_could_have_never_leaves_the_process(self):
        service = self.service()
        for name in INVALID:
            with self.assertRaises(computer_name.ComputerNameError) as refused:
                service.set(name)
            self.assertEqual(refused.exception.kind, computer_name.INVALID, name)
        self.assertEqual(self.stand_in.calls, [])
        self.assertEqual(service.name(), 'maya-laptop')

    def test_a_canceled_or_refused_authorization_changes_nothing(self):
        service = self.service()
        for answer, kind in ((DENIED, computer_name.DENIED), (NO_AGENT, computer_name.NO_AGENT),
                             (FAILED, computer_name.FAILED),
                             ('org.freedesktop.DBus.Error.InvalidArgs', computer_name.INVALID)):
            self.stand_in.answer = answer
            with self.assertRaises(computer_name.ComputerNameError) as refused:
                service.set('z16')
            self.assertEqual(refused.exception.kind, kind)
            self.assertEqual(service.name(), 'maya-laptop')

    def test_a_missing_service_is_reported_and_a_disabled_one_is_never_asked(self):
        elsewhere = self.service(connect=lambda: connect(self.address))
        with patch.object(computer_name, 'SERVICE', 'org.lumenstep.NobodyHome'):
            with self.assertRaises(computer_name.ComputerNameError) as refused:
                elsewhere.set('z16')
        self.assertEqual(refused.exception.kind, computer_name.UNAVAILABLE)
        preview = self.service(enabled=False, connect=Mock(side_effect=AssertionError('asked for a bus')))
        self.assertEqual(preview.reason, 'preview')
        with self.assertRaises(computer_name.ComputerNameError) as refused:
            preview.set('z16')
        self.assertEqual(refused.exception.kind, computer_name.UNAVAILABLE)
        self.assertEqual(self.stand_in.calls, [])

    def test_a_change_that_did_not_take_is_a_failure(self):
        service = self.service()
        with patch.object(self.stand_in, 'write'):      # answers yes and changes nothing
            with self.assertRaises(computer_name.ComputerNameError) as refused:
                service.set('z16')
        self.assertEqual(refused.exception.kind, computer_name.FAILED)

    def test_an_error_after_the_name_took_is_not_a_failure(self):
        service = self.service()

        def late(*_):
            self.stand_in.write('z16')
            raise GLib.Error('Timeout was reached')
        self.assertEqual(self.service(connect=lambda: Mock(call_sync=late)).set('z16'), 'z16')
        self.assertEqual(service.name(), 'z16')


class WithoutPasswordTest(unittest.TestCase):
    """The system's own service, asked through sudo first. Both are made up here."""

    def rename(self, *replies, takes=False):
        """Rename to z16 with sudo's replies made up. Returns what sudo was asked and whether polkit's way was used."""
        names = ['maya-laptop']

        def sudo(command, **_):
            reply = replies[len(asked)]
            asked.append(command)
            if takes and len(asked) == 2:
                names.append('z16')
            if isinstance(reply, Exception):
                raise reply
            return subprocess.CompletedProcess(command, 0, stdout='')
        asked = []
        bus = Mock()
        bus.call_sync.side_effect = lambda *_: names.append('z16')
        with patch.dict(os.environ), patch.object(computer_name.subprocess, 'run', side_effect=sudo), \
                patch.object(Gio, 'bus_get_sync', return_value=bus), \
                patch.object(socket, 'gethostname', side_effect=lambda: names[-1]):
            os.environ.pop('LUMEN_HOSTNAME', None)
            self.assertEqual(computer_name.ComputerNameService(enabled=True).set('z16'), 'z16')
        return asked, bus.call_sync.called

    def test_polkit_is_asked_only_when_sudo_needs_a_password(self):
        refused = subprocess.CalledProcessError(1, 'sudo')
        asked, polkit = self.rename(None, None, takes=True)
        self.assertFalse(polkit)
        self.assertEqual([command[:4] for command in asked],
                         [['/usr/bin/sudo', '-k', '-n', '-l'], ['/usr/bin/sudo', '-k', '-n', '--']])
        self.assertEqual(asked[1][-4:], ['SetStaticHostname', 'sb', 'z16', 'false'])
        # A late answer says nothing about what happened. Go by the system.
        self.assertFalse(self.rename(None, subprocess.TimeoutExpired('sudo', 15), takes=True)[1])
        for replies in ((refused,), (None, refused), (FileNotFoundError(),)):
            self.assertTrue(self.rename(*replies)[1], replies)

    def test_a_stand_in_is_never_asked_through_sudo(self):
        with tempfile.TemporaryDirectory() as folder:
            hostname = Path(folder, 'hostname')
            hostname.write_text('maya-laptop\n')
            bus = Mock()
            bus.call_sync.side_effect = lambda *_: hostname.write_text('z16\n')
            with patch.dict(os.environ, LUMEN_HOSTNAME=str(hostname)), patch.object(Gio, 'bus_get_sync', return_value=bus), \
                    patch.object(computer_name.subprocess, 'run', side_effect=AssertionError('asked sudo')):
                self.assertEqual(computer_name.ComputerNameService(enabled=True).set('z16'), 'z16')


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
        self.view.refresh_system_info = Mock()
        self.view.computer_name = self.service()
        self.view.computer_name_busy, self.view.computer_name_result = False, ''

    def state(self):
        return self.view.computer_name_state()['computerName']

    def ask(self, name):
        self.view.dispatch(self.view.channel, ['computerName.set', name])
        spin(lambda: not self.view.computer_name_busy)
        return self.state()

    def test_a_typed_name_is_applied_and_about_reads_the_computer_again(self):
        self.assertEqual(self.state(), dict(name='maya-laptop', editable=True, reason='', busy=False, result=''))
        self.view.dispatch(self.view.channel, ['computerName.set', 'z16'])
        self.assertTrue(self.state()['busy'])       # the page waits with the prompt
        self.view.dispatch(self.view.channel, ['computerName.set', 'other'])    # a second click asks nothing more
        self.assertTrue(spin(lambda: not self.view.computer_name_busy))
        self.assertEqual(self.state(), dict(name='z16', editable=True, reason='', busy=False, result='changed'))
        self.assertEqual(self.stand_in.calls, [('z16', True)])
        self.assertEqual(self.settings.setting_page('computerName.set'), self.settings.PAGES['about'])
        self.view.refresh_system_info.assert_called_once_with()
        self.view.publish.assert_called()

    def test_an_invalid_name_is_refused_before_the_system_is_asked(self):
        for name in INVALID:
            self.assertEqual(self.ask(name), dict(name='maya-laptop', editable=True, reason='', busy=False,
                                                  result='invalid'), name)
        self.assertEqual(self.stand_in.calls, [])
        self.view.refresh_system_info.assert_not_called()

    def test_a_canceled_authorization_leaves_the_name_as_it_was(self):
        self.stand_in.answer = DENIED
        self.assertEqual(self.ask('z16'), dict(name='maya-laptop', editable=True, reason='', busy=False,
                                               result='denied'))
        self.assertEqual(self.stand_in.calls, [('z16', True)])
        self.view.refresh_system_info.assert_not_called()
        # The page keeps saying so until the next request, then tries again.
        self.stand_in.answer = 'allow'
        self.assertEqual(self.ask('z16')['result'], 'changed')
        self.assertEqual(self.view.computer_name.name(), 'z16')

    def test_the_name_already_in_use_asks_nothing(self):
        self.assertEqual(self.ask('maya-laptop')['result'], '')
        self.assertEqual(self.stand_in.calls, [])

    def test_anything_else_the_person_does_forgets_the_last_answer(self):
        self.stand_in.answer = DENIED
        self.assertEqual(self.ask('z16')['result'], 'denied')
        self.view.refresh_system_info.reset_mock()
        self.view.dispatch(self.view.channel, ['about.refresh', None])
        self.view.refresh_system_info.assert_called_once_with()
        self.assertEqual(self.state()['result'], '')

    def test_a_name_set_elsewhere_is_what_the_page_is_told_next(self):
        self.stand_in.write('noor-desktop')     # as hostnamectl would, with no Settings involved
        self.assertEqual(self.state()['name'], 'noor-desktop')

    def test_a_preview_session_is_read_only_and_reads_no_name(self):
        self.view.computer_name = self.service(enabled=False,
                                               connect=Mock(side_effect=AssertionError('asked for a bus')))
        self.assertEqual(self.ask('z16'), dict(name='', editable=False, reason='preview', busy=False,
                                               result='unavailable'))
        self.assertEqual(self.stand_in.calls, [])

    def test_only_an_installed_login_or_a_stand_in_may_change_it(self):
        installed = {'LUMEN_INSTALLED': '1', 'DBUS_SYSTEM_BUS_ADDRESS': 'unix:path=/x'}
        for seated, environment, allowed in (
                (True, {}, False), (True, {'LUMEN_INSTALLED': '1'}, False), (True, installed, True),
                (False, installed, False),      # a nested desktop on an installed computer
                (False, {'LUMEN_HOSTNAME': str(self.hostname)}, True)):
            with patch.dict(os.environ, environment), patch.object(self.settings, 'PERSONAL', seated), \
                    patch.object(self.settings, 'SEAT', seated):
                for name in ('LUMEN_INSTALLED', 'DBUS_SYSTEM_BUS_ADDRESS', 'LUMEN_HOSTNAME'):
                    if name not in environment:
                        os.environ.pop(name, None)
                self.assertEqual(self.settings.may_change_computer_name(), allowed, (seated, environment))


if __name__ == '__main__':
    unittest.main()
