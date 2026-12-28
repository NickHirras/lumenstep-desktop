# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise room-light choices and a private SensorProxy service."""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time
from types import SimpleNamespace
import unittest
from unittest.mock import Mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate()

from adaptive_brightness import AmbientBrightness, Gio, GLib, LightLevels, SENSOR_IFACE, SENSOR_PATH, SENSOR_SERVICE


class RoomLight(unittest.TestCase):
    def setUp(self):
        self.now = 0
        self.levels = LightLevels(lambda: self.now)

    def stabilize(self, level, unit='lux'):
        self.levels.sample(level, unit)
        self.now += 3
        return self.levels.sample(level, unit)

    def test_dark_and_bright_work_in_opposite_directions(self):
        self.assertTrue(self.stabilize(0))
        self.assertEqual(self.levels.target('brightness', 'panel'), 20)
        self.assertEqual(self.levels.target('kbdBrightness', 'keys'), 100)
        self.assertIsNone(self.levels.target('brightness', 'panel'))
        self.assertTrue(self.stabilize(1500))
        self.assertEqual(self.levels.target('brightness', 'panel'), 100)
        self.assertEqual(self.levels.target('kbdBrightness', 'keys'), 0)
        self.assertEqual(self.levels.target('brightness', 'another-panel'), 100)

    def test_small_fluctuations_and_brief_shadows_do_not_change_levels(self):
        self.assertTrue(self.stabilize(40))
        self.assertEqual(self.levels.target('brightness', 'panel'), 35)
        for level in (59, 61, 59, 61):
            self.assertTrue(self.stabilize(level))
            self.assertIsNone(self.levels.target('brightness', 'panel'))
        self.assertFalse(self.levels.sample(3, 'lux'))
        self.assertFalse(self.levels.sample(35, 'lux'))
        self.assertIsNone(self.levels.target('brightness', 'panel'))
        self.assertTrue(self.stabilize(80))
        self.assertEqual(self.levels.target('brightness', 'panel'), 55)

    def test_manual_changes_hold_until_light_changes_and_leave_other_light_alone(self):
        self.assertTrue(self.stabilize(99, 'vendor'))
        self.levels.note_manual('brightness')
        self.now += 20
        self.assertIsNone(self.levels.target('brightness', 'panel'))
        self.levels.note_manual('brightness')
        self.assertTrue(self.stabilize(2, 'vendor'))
        self.assertIsNone(self.levels.target('brightness', 'panel'))
        self.assertEqual(self.levels.target('kbdBrightness', 'keys'), 100)
        self.now += 10
        self.assertEqual(self.levels.target('brightness', 'panel'), 20)

    def test_invalid_readings_are_ignored(self):
        for level, unit in ((float('nan'), 'lux'), (float('inf'), 'lux'), (-1, 'lux'), (2, '')):
            with self.subTest(level=level, unit=unit):
                self.assertFalse(self.stabilize(level, unit))


@unittest.skipUnless(Gio is not None and shutil.which('dbus-daemon'), 'A private sensor bus requires GObject and dbus-daemon')
class SensorService(unittest.TestCase):
    def setUp(self):
        self.runtime = Path(self.enterContext(tempfile.TemporaryDirectory()))
        daemon = subprocess.Popen(
            ['dbus-daemon', '--session', '--nofork', '--print-address', f'--address=unix:dir={self.runtime}'],
            stdout=subprocess.PIPE, text=True)
        self.addCleanup(daemon.stdout.close)
        self.addCleanup(daemon.wait, 5)
        self.addCleanup(daemon.terminate)
        address = daemon.stdout.readline().strip()
        flags = Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT | Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION
        def connect():
            connection = Gio.DBusConnection.new_for_address_sync(address, flags, None, None)
            self.addCleanup(connection.close_sync, None)
            return connection
        self.service, client = connect(), connect()
        self.interface = Gio.DBusNodeInfo.new_for_xml(f'''
            <node><interface name="{SENSOR_IFACE}">
            <method name="ClaimLight"/><method name="ReleaseLight"/>
            <property name="HasAmbientLight" type="b" access="read"/>
            <property name="LightLevel" type="d" access="read"/>
            <property name="LightLevelUnit" type="s" access="read"/>
            </interface></node>''')
        self.calls = []
        self.properties = dict(HasAmbientLight=GLib.Variant('b', True), LightLevel=GLib.Variant('d', 2),
                               LightLevelUnit=GLib.Variant('s', 'lux'))
        registration = self.service.register_object(SENSOR_PATH, self.interface.interfaces[0], self._call,
                                                    lambda *args: self.properties[args[4]], None)
        self.addCleanup(self.service.unregister_object, registration)
        self._name('RequestName', '(su)', (SENSOR_SERVICE, 0))
        self.sensor = AmbientBrightness(self.runtime, lambda: None, connection=client)
        self.addCleanup(self.sensor.shutdown)
        self.lights = {'brightness': {'device': 'panel'}, 'kbdBrightness': {'device': 'keys'}}
        self.enabled = {'brightness': True, 'kbdBrightness': False}
        self.now = 0
        self.sensor.levels.clock = lambda: self.now
        self.until(lambda: self.sensor.available)

    def _name(self, method, signature, args):
        self.service.call_sync('org.freedesktop.DBus', '/org/freedesktop/DBus', 'org.freedesktop.DBus',
                               method, GLib.Variant(signature, args), None, Gio.DBusCallFlags.NONE, 1000, None)

    def _call(self, _connection, _sender, _path, _iface, method, _parameters, invocation):
        self.calls.append(method)
        invocation.return_value(None)

    def until(self, predicate):
        end = time.monotonic() + 3
        context = GLib.MainContext.default()
        while time.monotonic() < end:
            while context.pending():
                context.iteration(False)
            if predicate():
                return
            time.sleep(.01)
        self.fail(f'Sensor did not reach the expected state (calls {self.calls})')

    def update(self, *, paused=False):
        return self.sensor.update(self.lights, self.enabled, paused=paused)

    def test_independent_outputs_claim_release_and_sensor_return(self):
        self.assertEqual(self.update(), {})
        self.until(lambda: self.sensor.claimed)
        self.assertEqual(self.calls, ['ClaimLight'])
        self.assertEqual(self.update(), {})
        self.now += 3
        self.assertEqual(self.update(), {'brightness': 20})
        self.enabled['kbdBrightness'] = True
        self.assertEqual(self.update(), {'kbdBrightness': 100})
        for marker_name in ('locked', 'display-off', 'display-idle-dim'):
            marker = self.runtime / marker_name
            marker.touch()
            self.until(lambda: self.calls[-1] == 'ReleaseLight')
            self.assertEqual(self.update(), {})
            marker.unlink()
            self.update()
            self.until(lambda: self.sensor.claimed)
        self.assertEqual(self.update(paused=True), {})
        self.until(lambda: self.calls[-1] == 'ReleaseLight')
        self._name('ReleaseName', '(s)', (SENSOR_SERVICE,))
        self.until(lambda: not self.sensor.available)
        self.assertEqual(self.update(), {})
        self._name('RequestName', '(su)', (SENSOR_SERVICE, 0))
        self.until(lambda: self.sensor.available)
        self.update()
        self.until(lambda: self.sensor.claimed)
        self.enabled.clear()
        self.assertEqual(self.update(), {})
        self.until(lambda: self.calls[-1] == 'ReleaseLight')

    def test_sensor_levels_use_the_same_seat_and_live_values_as_manual_controls(self):
        import live_values
        from settings import Settings

        live = live_values.LiveValues(clock=lambda: self.now, later=lambda *_: 1, cancel=lambda _: None)
        settings = SimpleNamespace(adaptive_brightness=self.sensor, live=live, can_control_power=lambda: True,
                                   power_manager=SimpleNamespace(config=dict(adaptive_display=True, adaptive_keyboard=True)),
                                   battery_saver=SimpleNamespace(saver_active=False), request=Mock(return_value=True))
        state = dict(backlight=dict(device='panel', raw=75, max=100),
                     kbd_backlight=dict(device='keys', raw=0, max=2), lid=dict(state='Open'))
        Settings._follow_room_light(settings, state)
        self.until(lambda: self.sensor.claimed)
        Settings._follow_room_light(settings, state)
        self.now += 3
        Settings._follow_room_light(settings, state)
        self.assertEqual([call.args[0] for call in settings.request.call_args_list],
                         [b'brightness 20', b'kbd-brightness 100'])
        self.assertEqual(live.shown('brightness', 75, device='panel'), 20)
        self.assertEqual(live.shown('kbdBrightness', 0, device='keys'), 100)
        settings.battery_saver.saver_active = True
        Settings._follow_room_light(settings, state)
        self.until(lambda: self.calls[-1] == 'ReleaseLight')
        self.assertEqual(settings.request.call_count, 2)
