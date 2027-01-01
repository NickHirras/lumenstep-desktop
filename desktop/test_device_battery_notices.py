# SPDX-License-Identifier: GPL-2.0-or-later
"""When a device's low battery is said, with made-up devices and no session."""
import json
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

from device_battery_notices import decide, key, text


def mouse(capacity=62, **changes):
    device = {'id': 'aa:bb', 'name': 'MX Master 3S', 'category': 'mouse', 'capacity': capacity,
              'steps': False, 'level': None, 'charging': False, 'rechargeable': False,
              'held': False, 'unread': False, 'opens': 'mouse',
              'low': capacity is not None and capacity <= 20,
              'critical': capacity is not None and capacity <= 10}
    device.update(changes)
    return device


def stepped(level, **changes):
    return mouse(None, steps=True, level=level, low=level in ('low', 'critical'),
                 critical=level == 'critical', **changes)


class Decision(unittest.TestCase):
    def test_the_acceptance_path(self):
        entry = {}
        self.assertIsNone(decide(entry, mouse(62)))
        self.assertEqual(decide(entry, mouse(20)), 'low')
        # Dismissed, asleep, reconnected, a new session: the entry is all that is kept.
        entry = json.loads(json.dumps(entry))
        self.assertIsNone(decide(entry, mouse(20)))
        self.assertIsNone(decide(entry, mouse(None)))
        self.assertIsNone(decide(entry, mouse(20)))
        self.assertEqual(decide(entry, None), 'withdraw')
        self.assertEqual(entry['noticed'], 'low')
        self.assertIsNone(decide(entry, mouse(20)))
        self.assertEqual(decide(entry, mouse(10)), 'critical')
        self.assertEqual(text(mouse(10), 'critical')['body'],
                         '10% left. Charge it or replace its batteries soon.')
        self.assertIsNone(decide(entry, mouse(9)))
        self.assertIsNone(decide(entry, mouse(18)))      # Between the levels is not recovery.
        self.assertIsNone(decide(entry, mouse(25)))
        self.assertEqual(decide(entry, mouse(10, charging=True)), 'withdraw')
        self.assertIsNone(decide(entry, mouse(11, charging=True)))
        self.assertEqual(entry['noticed'], '')
        self.assertEqual(decide(entry, mouse(20)), 'low')
        self.assertEqual(decide(entry, mouse(26)), 'withdraw')
        self.assertEqual(decide(entry, mouse(20)), 'low')

    def test_arrives_already_low_or_very_low(self):
        self.assertEqual(decide({}, mouse(15)), 'low')
        entry = {}
        self.assertEqual(decide(entry, mouse(5)), 'critical')
        self.assertIsNone(decide(entry, mouse(5)))
        self.assertIsNone(decide(entry, mouse(15)))
        # Already charging when it arrives: nothing to say.
        self.assertIsNone(decide({}, mouse(5, charging=True)))

    def test_coming_back_recovered_is_silent(self):
        entry = {}
        decide(entry, mouse(15))
        decide(entry, None)
        self.assertIsNone(decide(entry, mouse(90)))
        self.assertEqual(entry, {'noticed': ''})
        self.assertIsNone(decide(entry, None))
        self.assertEqual(decide(entry, mouse(15)), 'low')

    def test_held_and_unread_decide_nothing(self):
        for changes in ({'held': True}, {'unread': True}):
            entry = {}
            self.assertIsNone(decide(entry, mouse(5, **changes)))
            self.assertEqual(entry, {})
            decide(entry, mouse(15))
            before = dict(entry)
            self.assertIsNone(decide(entry, mouse(90, **changes)))
            self.assertIsNone(decide(entry, mouse(5, **changes)))
            self.assertEqual(entry, before)

    def test_steps(self):
        entry = {}
        self.assertIsNone(decide(entry, stepped('good')))
        self.assertEqual(decide(entry, stepped('low')), 'low')
        self.assertIsNone(decide(entry, stepped('low')))
        self.assertEqual(decide(entry, stepped('critical')), 'critical')
        self.assertIsNone(decide(entry, stepped(None)))
        self.assertIsNone(decide(entry, stepped('low')))
        self.assertEqual(decide(entry, stepped('good')), 'withdraw')
        self.assertEqual(text(stepped('low'), 'low')['body'],
                         'Charge it or replace its batteries soon.')

    def test_garbage_in_the_entry(self):
        for noticed in (None, 3, [], {}, 'yes'):
            entry = {'noticed': noticed}
            self.assertEqual(decide(entry, mouse(15)), 'low', noticed)
            self.assertEqual(entry['noticed'], 'low')
            self.assertIsNone(decide({'noticed': noticed}, None))


class Words(unittest.TestCase):
    def test_the_notice(self):
        self.assertEqual(text(mouse(14), 'low'), {
            'summary': 'MX Master 3S battery is low',
            'body': '14% left. Charge it or replace its batteries soon.',
            'button': 'Mouse Settings', 'opens': 'mouse'})
        self.assertEqual(text(mouse(14, rechargeable=True), 'low')['body'],
                         '14% left. Charge it soon.')
        self.assertEqual(text(mouse(None, rechargeable=True), 'critical')['body'], 'Charge it soon.')
        self.assertEqual(text(mouse(8), 'critical')['summary'], 'MX Master 3S battery is very low')

    def test_every_button(self):
        for category, button in (('mouse', 'Mouse Settings'), ('keyboard', 'Keyboard Settings'),
                                 ('touchpad', 'Touchpad Settings'), ('stylus', 'Stylus Settings'),
                                 ('headphones', 'Bluetooth Settings'),
                                 ('speaker', 'Bluetooth Settings'),
                                 ('controller', 'Bluetooth Settings'),
                                 ('bluetooth', 'Bluetooth Settings')):
            self.assertEqual(text(mouse(category=category), 'low')['button'], button, category)

    def test_the_key(self):
        self.assertEqual(key('aa:bb'), 'device-battery:aa:bb')


if __name__ == '__main__':
    unittest.main()
