# SPDX-License-Identifier: GPL-2.0-or-later
"""Time left on a device's battery, from made-up readings at made-up times."""
import json
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

from battery_outlook import DAY, note, phrase

T = 1_800_000_000.0


def run(*readings, charging=False):
    """An entry that was told (seconds after T, percent) in turn."""
    entry = {}
    for after, capacity in readings:
        note(entry, T + after, capacity, charging)
    return entry


def left(capacity, days, fall=10):
    """The words after `fall` points in `days` days, ending at `capacity`."""
    entry = run((0, capacity + fall))
    return phrase(entry, T + days * DAY, capacity, False)


def full(capacity, seconds, rise=10):
    entry = run((0, capacity - rise), charging=True)
    return phrase(entry, T + seconds, capacity, True)


class Discharging(unittest.TestCase):
    def test_the_acceptance_trackpad(self):
        entry = run((0, 90), (DAY, 85), (2 * DAY, 80), (3 * DAY, 75), (4 * DAY, 70))
        self.assertEqual(phrase(entry, T + 4 * DAY, 70, False), 'About 2 weeks left')
        # A device that cannot say whether it charges is taken to be discharging.
        self.assertEqual(phrase(entry, T + 4 * DAY, 70, None), 'About 2 weeks left')

    def test_nothing_until_it_is_earned(self):
        self.assertEqual(left(70, 30, fall=9), '')
        self.assertEqual(left(70, 2.99), '')
        self.assertNotEqual(left(70, 3), '')
        self.assertEqual(phrase({}, T, 70, False), '')
        self.assertEqual(phrase(run((0, 90)), T + 9 * DAY, None, False), '')

    def test_each_boundary(self):
        # 10 points in 10 days is a point a day.
        for capacity, words in ((0, 'Less than a day left'), (1, 'About 1 day left'),
                                (2, 'About 2 days left'), (13, 'About 13 days left'),
                                (14, 'About 2 weeks left'), (20, 'About 2 weeks left'),
                                (21, 'About 3 weeks left'), (62, 'About 8 weeks left'),
                                (63, 'More than 2 months left')):
            self.assertEqual(left(capacity, 10), words, capacity)
        self.assertEqual(left(5, 5), 'About 3 days left')       # 2.5 days, to the nearest.
        self.assertEqual(left(9, 15), 'About 2 weeks left')     # 13.5 days is not "14 days".
        self.assertEqual(left(1, 9), 'Less than a day left')

    def test_a_recharge_in_the_middle_starts_over(self):
        for charging in (True, None):
            entry = run((0, 60), (4 * DAY, 40))
            note(entry, T + 5 * DAY, 100, charging)
            note(entry, T + 6 * DAY, 97, False)
            self.assertEqual(phrase(entry, T + 6 * DAY, 97, False), '')
            note(entry, T + 10 * DAY, 80, False)
            self.assertNotEqual(phrase(entry, T + 10 * DAY, 80, False), '')

    def test_a_point_of_jitter_keeps_the_run(self):
        entry = run((0, 90), (DAY, 85))
        self.assertFalse(note(entry, T + 2 * DAY, 86, False))
        self.assertFalse(note(entry, T + 2 * DAY, 85, None))
        note(entry, T + 4 * DAY, 70, False)
        self.assertEqual(entry['history']['start'], [T, 90])
        # Points creeping up without a word about charging are a rise after all.
        note(entry, T + 5 * DAY, 71, False)
        note(entry, T + 6 * DAY, 72, False)
        self.assertEqual(entry['history']['start'], [T + 6 * DAY, 72])

    def test_a_clock_that_went_back(self):
        entry = run((0, 90), (4 * DAY, 70))
        self.assertEqual(phrase(entry, T + DAY, 70, False), '')
        self.assertTrue(note(entry, T - DAY, 70, False))
        self.assertEqual(entry['history']['start'], [T - DAY, 70])


class Charging(unittest.TestCase):
    def test_words(self):
        # Ten points in 10 minutes is a point a minute.
        self.assertEqual(full(60, 600), 'About 40 min until full')
        self.assertEqual(full(58, 600), 'About 40 min until full')
        self.assertEqual(full(99, 600), 'About 5 min until full')
        self.assertEqual(full(43, 600), 'About 55 min until full')
        self.assertEqual(full(42, 600), 'About 1 hr until full')
        self.assertEqual(full(20, 600), 'About 1 hr 20 min until full')

    def test_nothing_to_say(self):
        self.assertEqual(full(60, 600, rise=4), '')
        self.assertNotEqual(full(60, 600, rise=5), '')
        self.assertEqual(full(100, 600), '')
        self.assertEqual(full(20, 5400), 'About 12 hr until full')
        self.assertEqual(full(20, 5401), '')
        self.assertEqual(full(60, 0), '')

    def test_a_fall_or_unplugging_ends_the_run(self):
        entry = run((0, 40), (600, 50), charging=True)
        self.assertFalse(note(entry, T + 700, 49, True))
        self.assertTrue(note(entry, T + 800, 45, True))
        self.assertEqual(entry['history']['start'], [T + 800, 45])
        self.assertEqual(phrase(entry, T + 900, 45, False), '')
        note(entry, T + 900, 45, False)
        note(entry, T + 1000, 45, True)
        self.assertEqual(entry['history']['start'], [T + 1000, 45])


class Memory(unittest.TestCase):
    def test_garbage_is_no_history(self):
        good = [T, 90]
        for history in (None, 7, 'x', [], {}, {'run': 'down'},
                        {'run': 'sideways', 'start': good, 'last': good},
                        {'run': 'down', 'start': [T], 'last': good},
                        {'run': 'down', 'start': ['a', 90], 'last': good},
                        {'run': 'down', 'start': [float('nan'), 90], 'last': good},
                        {'run': 'down', 'start': [T, 900], 'last': good},
                        {'run': 'down', 'start': [T + 1, 90], 'last': good}):
            entry = {'history': history}
            self.assertEqual(phrase(entry, T + 9 * DAY, 50, False), '', history)
            self.assertTrue(note(entry, T, 50, False), history)
            self.assertEqual(entry['history']['start'], [T, 50])

    def test_unmeasured_readings_change_nothing(self):
        entry = {}
        for capacity in (None, -1, 101, True, 'x'):
            self.assertFalse(note(entry, T, capacity, False))
        self.assertEqual(entry, {})

    def test_it_stays_small_and_survives_json(self):
        entry = {}
        changed = sum(note(entry, T + hour * 3600, 90 - hour // 5, False) for hour in range(100))
        self.assertEqual(changed, 20)       # Written only when the level moved.
        self.assertLess(len(json.dumps(entry['history'])), 120)
        again = json.loads(json.dumps(entry))
        self.assertEqual(again, entry)
        self.assertEqual(phrase(again, T + 99 * 3600, 71, False),
                         phrase(entry, T + 99 * 3600, 71, False))
        self.assertEqual(phrase(again, T + 99 * 3600, 71, False), 'About 2 weeks left')


if __name__ == '__main__':
    unittest.main()
