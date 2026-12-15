# SPDX-License-Identifier: GPL-2.0-or-later
import subprocess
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
        self.enterContext(patch.object(seat_power, 'BACKLIGHT', self.devices))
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


if __name__ == '__main__':
    unittest.main()
