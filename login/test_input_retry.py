# SPDX-License-Identifier: GPL-2.0-or-later
"""The second try for touchscreens, against a made-up bus whose devices share their power."""
import sys
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from io import StringIO
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import input_retry

GOODIX, ELAN, PAD = 'i2c-GDIX0000:00', 'i2c-ELAN0001:00', 'i2c-SYNA0000:00'
HID = 'acpi:{}:PNP0C50:'


class InputRetryTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.bus = self.root / 'bus/i2c'
        (self.bus / 'devices').mkdir(parents=True)
        (self.root / 'driver').mkdir()
        self.tried, self.fitted = [], set()

    def device(self, name, adapter, modalias, works=False):
        real = self.root / 'devices' / adapter / name
        real.mkdir(parents=True)
        if modalias:
            (real / 'modalias').write_text(modalias + '\n')
        (self.bus / 'devices' / name).symlink_to(real)
        if works:
            (real / 'driver').symlink_to(self.root / 'driver')

    def probe(self, name):
        self.tried.append(name)
        if name in self.fitted:
            (self.bus / 'devices' / name / 'driver').symlink_to(self.root / 'driver')

    def retry(self):
        with redirect_stdout(StringIO()), redirect_stderr(StringIO()):
            return input_retry.retry(self.bus, self.probe)

    def flex(self, fitted, works=None):
        """Lenovo's Flex 5i Chromebook: one of two touchscreens, and a touchpad elsewhere."""
        self.fitted = {fitted}
        self.device('i2c-3', 'pci', None)
        self.device(ELAN, 'i2c-3', 'acpi:ELAN0001:', works == ELAN)
        self.device(GOODIX, 'i2c-3', HID.format('GDIX0000'), works == GOODIX)
        self.device(PAD, 'i2c-5', HID.format('SYNA0000'), True)

    def test_the_fitted_one_of_two_comes_back(self):
        self.flex(GOODIX)
        self.assertEqual(self.retry(), [GOODIX])
        self.assertEqual(self.tried, [ELAN, GOODIX])

    def test_nothing_shares_a_try_with_one_that_came_back(self):
        self.flex(ELAN)
        self.assertEqual(self.retry(), [ELAN])
        self.assertEqual(self.tried, [ELAN])

    def test_a_working_one_never_loses_its_power(self):
        self.flex(GOODIX, works=GOODIX)
        self.assertEqual(self.retry(), [])
        self.assertEqual(self.tried, [])

    def test_each_is_tried_once_when_none_answers(self):
        self.flex(None)
        self.assertEqual(self.retry(), [])
        self.assertEqual(self.tried, [ELAN, GOODIX])

    def test_other_devices_are_left_alone(self):
        self.device('i2c-10EC5682:00', 'i2c-0', 'acpi:10EC5682:')
        self.device('0-0050', 'i2c-1', 'i2c:spd5118')
        self.assertEqual(self.retry(), [])
        self.assertEqual(self.tried, [])

    def test_a_refused_try_does_not_end_the_others(self):
        self.flex(GOODIX)
        took = self.probe

        def refuse(name):
            if name == ELAN:
                raise OSError('gone')
            took(name)
        self.probe = refuse
        self.assertEqual(self.retry(), [GOODIX])

    def test_the_kernel_is_asked_by_name(self):
        input_retry.probe(GOODIX, self.bus)
        self.assertEqual((self.bus / 'drivers_probe').read_text(), GOODIX)

    def test_a_computer_without_the_bus(self):
        self.assertEqual(input_retry.retry(self.root / 'none', self.probe), [])


if __name__ == '__main__':
    unittest.main()
