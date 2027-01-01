# SPDX-License-Identifier: GPL-2.0-or-later
"""From a reading of the devices' batteries to the notice in the list, with made-up devices."""
import json
import os
from pathlib import Path
import sys
import tempfile
import threading
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

from notifications import GLib, Store
import peripheral_power
import settings


class DeviceBatteryNotices(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name)
        self.fixture = self.folder / 'devices.json'
        patcher = patch.dict(os.environ, {'LUMEN_TEST_PERIPHERAL_POWER': str(self.fixture)})
        patcher.start()
        self.addCleanup(patcher.stop)
        self.enabled = True
        self.sign_in()

    def sign_in(self):
        """A new session: an empty list, and only what was saved of the devices."""
        self.store = Store()
        self.store.present = Mock(return_value=True)
        self.store.chime_hazard = Mock()
        self.store.signal = Mock()
        shell = self.shell = settings.Settings.__new__(settings.Settings)
        shell.desktop = Mock(notifications=self.store)
        shell.batteries = peripheral_power.Batteries(path=self.folder / 'memory.json')
        shell.bluetooth_service = shell.inputs = None
        shell.peripheral_power_sysfs = self.folder / 'no-supplies'
        shell.device_battery_notices_enabled = lambda: self.enabled
        shell.show = Mock()

    def read(self, capacity=None, **device):
        """One status pass with one mouse, or with none."""
        mouse = dict(id='mouse', name='MX Master 3S', category='mouse', capacity=capacity, **device)
        self.fixture.write_text(json.dumps({'devices': [mouse] if capacity is not None else []}))
        worker = threading.Thread(target=self.shell._battery_reading())
        worker.start()
        worker.join()
        context = GLib.MainContext.default()
        while context.iteration(False):
            pass
        return list(self.store.entries.values())

    def test_one_notice_for_each_crossing_and_none_repeated(self):
        self.assertEqual(self.read(62), [])
        notice, = self.read(20)
        self.assertEqual((notice.summary, notice.body, notice.section, notice.symbol),
                         ('MX Master 3S battery is low',
                          '20% left. Charge it or replace its batteries soon.', 'New', 'input-mouse-symbolic'))
        self.assertEqual(notice.actions, {'default': 'Mouse Settings'})
        self.assertEqual(self.read(19), [notice])
        self.store.present.assert_called_once()
        self.store.chime_hazard.assert_not_called()

        self.store.close(notice)                      # dismissed
        self.assertEqual(self.read(19), [])
        self.sign_in()                                # and a new session, as after a resume
        self.assertEqual(self.read(19), [])
        self.assertEqual(self.read(), [])             # disconnected
        self.assertEqual(self.read(19), [])           # and back

        very, = self.read(10)
        self.assertEqual(very.summary, 'MX Master 3S battery is very low')
        self.assertIn('Charge it or replace its batteries soon', very.body)
        self.assertEqual(self.read(9), [very])
        self.assertTrue(self.store.activate(very, 'default'))
        self.shell.show.assert_called_once_with('mouse')
        self.assertEqual(self.read(9), [])

    def test_very_low_takes_the_low_notice_s_place_with_its_own_cue(self):
        low, = self.read(20)
        self.store.next_cue = 0
        self.store.silence.clear()
        very, = self.read(10)
        self.assertEqual(very.notice_key, low.notice_key)
        self.assertEqual(self.store.present.call_count, 2)

    def test_charging_and_leaving_take_the_notice_back(self):
        self.assertEqual(len(self.read(20)), 1)
        self.assertEqual(self.read(21, charging=True), [])
        # A device that has reported charging is only told to charge.
        notice, = self.read(15, rechargeable=True)
        self.assertEqual(notice.body, '15% left. Charge it soon.')
        self.assertEqual(self.read(), [])
        self.assertEqual(self.read(), [])
        self.assertEqual(self.read(15), [])

    def test_switch_off_shows_nothing_and_replays_nothing(self):
        self.enabled = False
        self.assertEqual(self.read(15), [])
        self.enabled = True
        self.assertEqual(self.read(15), [])
        self.assertEqual(len(self.read(8)), 1)

    def test_do_not_disturb_holds_it(self):
        self.store.dnd = True
        notice, = self.read(20)
        self.assertEqual(notice.section, 'New')
        self.store.present.assert_not_called()
        self.store.chime_hazard.assert_not_called()

    def test_a_held_or_unread_reading_says_nothing(self):
        self.assertEqual(self.read(12, readAgo=720), [])
        self.assertEqual(self.read(12, unread=True), [])


if __name__ == '__main__':
    unittest.main()
