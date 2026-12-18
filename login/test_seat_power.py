# SPDX-License-Identifier: GPL-2.0-or-later
import json
import socket
import subprocess
import threading
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import seat_power


class SeatPowerTests(unittest.TestCase):
    def setUp(self):
        area = tempfile.TemporaryDirectory()
        self.addCleanup(area.cleanup)
        self.runtime = Path(area.name)
        self.marker = self.runtime / 'power-failed'
        self.devices = self.runtime / 'backlight'
        self.devices.mkdir()
        self.leds = self.runtime / 'leds'
        self.leds.mkdir()
        self.enterContext(patch.object(seat_power, 'BACKLIGHT', self.devices))
        self.enterContext(patch.object(seat_power, 'LEDS', self.leds))
        self.run_command = self.enterContext(patch.object(seat_power, 'execute'))

    def send(self, data):
        seat_power.handle(data, '/test/lock', self.runtime)

    def test_lock_failure_blocks_suspend(self):
        self.run_command.side_effect = subprocess.CalledProcessError(1, 'lock')
        self.send(b'suspend')
        self.run_command.assert_called_once_with('/test/lock')
        self.assertTrue(self.marker.exists())

    def test_suspend_is_after_lock_and_noninteractive(self):
        self.send(b'suspend')
        lock, sleep = self.run_command.call_args_list
        self.assertEqual(lock.args, ('/test/lock',))
        self.assertEqual(sleep.args[-3:], ('Suspend', 'b', 'false'))

    def test_no_device_and_invalid_requests(self):
        for request in (b'brightness 50', b'brightness 0', b'brightness 101',
                        b'brightness 1 /tmp', b'suspend now'):
            self.send(request)
            self.assertTrue(self.marker.exists())
        self.run_command.assert_not_called()

    def test_hardware_range_and_recovery(self):
        self.send(b'brightness 1')
        for name in ('gpu-z', 'gpu-a'):
            node = self.devices / name
            node.mkdir()
            (node / 'max_brightness').write_text('20')
        for percent, expected in ((1, '1'), (50, '10'), (100, '20')):
            self.send(f'brightness {percent}'.encode())
            self.assertEqual(self.run_command.call_args.args[-5:],
                             ('SetBrightness', 'ssu', 'backlight', 'gpu-a', expected))
            self.assertFalse(self.marker.exists())

    def test_keyboard_backlight_range_and_validation(self):
        # Non-kbd LEDs are ignored.
        capslock = self.leds / 'input0::capslock'
        capslock.mkdir()
        (capslock / 'max_brightness').write_text('1')
        self.send(b'kbd-brightness 50')
        self.assertTrue(self.marker.exists())
        self.run_command.assert_not_called()

        for request in (b'kbd-brightness -1', b'kbd-brightness 101', b'kbd-brightness 50 extra'):
            self.send(request)
            self.assertTrue(self.marker.exists())
        self.run_command.assert_not_called()

        kbd = self.leds / 'tpacpi::kbd_backlight'
        kbd.mkdir()
        (kbd / 'max_brightness').write_text('2')
        for percent, expected in ((0, '0'), (50, '1'), (100, '2')):
            self.send(f'kbd-brightness {percent}'.encode())
            self.assertEqual(self.run_command.call_args.args[-5:],
                             ('SetBrightness', 'ssu', 'leds', 'tpacpi::kbd_backlight', expected))
            self.assertFalse(self.marker.exists())


class MachinePowerTests(unittest.TestCase):
    def setUp(self):
        self.calls = []
        self.answers = {'CanPowerOff': ('yes',), 'CanReboot': ('challenge',), 'CanSuspend': ('yes',),
                        'ListSessions': ([],), 'ListInhibitors': ([],)}
        def fake(method, interactive=False):
            self.calls.append((method, interactive))
            return self.answers.get(method, ())
        self.enterContext(patch.object(seat_power, 'logind', fake))
        self.execute = self.enterContext(patch.object(seat_power, 'execute'))

    def test_private_channel_rechecks_policy_before_dispatch(self):
        server, client = socket.socketpair(socket.AF_UNIX, socket.SOCK_SEQPACKET)
        thread = threading.Thread(target=seat_power.serve, args=(server, 'lock'), daemon=True)
        thread.start()
        with client:
            client.settimeout(2)
            def send(serial, **request):
                client.send(json.dumps(dict(serial=serial, **request)).encode())
                reply = json.loads(client.recv(1024))
                self.assertEqual(reply['serial'], serial)
                return reply
            revision = send(1, action='shutdown')['revision']
            self.answers['CanPowerOff'] = ('no',)
            self.assertIn('error', send(2, action='shutdown', confirm=revision))
            self.assertIn('error', send(3, action='Hibernate'))
            self.assertFalse(any(interactive for _, interactive in self.calls))
            self.assertIn('revision', send(4, action='restart'))
        thread.join(2)
        self.assertFalse(thread.is_alive())
        self.execute.assert_not_called()

    def test_confirm_and_recheck(self):
        for action, method in [('restart', 'Reboot'), ('shutdown', 'PowerOff')]:
            request = dict(action=action)
            state = seat_power.machine_request(request, 'lock')
            self.assertFalse(state['shared'])
            request['confirm'] = state['revision']
            self.assertTrue(seat_power.machine_request(request, 'lock')['accepted'])
            self.assertEqual(self.calls[-1], (method, True))
        self.assertEqual(len([k for k, interactive in self.calls if interactive]), 2)
        self.execute.assert_not_called()

    def test_changed_sessions_inhibitors_and_denial(self):
        request = dict(action='shutdown')
        request['confirm'] = seat_power.machine_request(request,'lock')['revision']
        self.answers['ListSessions'] = ([('other', 1001, 'private')],)
        self.assertIn('error', seat_power.machine_request(request,'lock'))
        state = seat_power.check_power('shutdown')
        self.assertTrue(state['shared'])
        self.assertNotIn('private', repr(state))
        request['confirm'] = state['revision']
        self.answers['ListInhibitors'] = ([('shutdown:sleep', 'secret', 'reason', 'block')],)
        self.assertIn('error', seat_power.machine_request(request,'lock'))
        self.answers['CanPowerOff'] = ('no',)
        self.assertIn('error', seat_power.machine_request(request,'lock'))
        self.assertFalse(any(interactive for _, interactive in self.calls))

    def test_suspend_requires_lock_and_no_arbitrary_methods(self):
        with self.assertRaises(KeyError):
            seat_power.machine_request({'action':'Hibernate'}, 'lock')
        self.execute.side_effect = OSError()
        with self.assertRaises(OSError):
            seat_power.machine_request(dict(action='suspend', confirm='suspend'), 'lock')
        self.execute.assert_called_once_with('lock')


if __name__ == '__main__':
    unittest.main()
