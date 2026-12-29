# SPDX-License-Identifier: GPL-2.0-or-later
"""When a new ISO is due. No network: releases and dates are made up."""
import datetime
import os
import re
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
import due  # noqa: E402
import test as machines  # noqa: E402

SNAPSHOT = '20270110T000000Z'


def on(year, month, day):
    return datetime.datetime(year, month, day, tzinfo=datetime.timezone.utc)


def release(tag, published, *assets, draft=False):
    return {'tag_name': tag, 'published_at': published, 'draft': draft, 'assets': [{'name': name} for name in assets]}


class Due(unittest.TestCase):
    def reasons(self, iso='26.04.1-1', updater=True, base='26.04.0-1', now=on(2027, 1, 20),
                ubuntu=('26.04', on(2026, 11, 21))):
        return due.reasons(iso, updater, SNAPSHOT, base, now, ubuntu)

    def test_ordinary_release_needs_none(self):
        self.assertEqual(self.reasons(), [])
        self.assertEqual(self.reasons(base='26.04.1-1'), [])

    def test_iso_without_the_updater(self):
        found = due.reasons('26.04.0-1', False, None, '26.04.0-1', on(2027, 1, 20), None)
        self.assertEqual(len(found), 1)
        self.assertIn('cannot update itself', found[0])

    def test_raised_base(self):
        self.assertIn('installer/base', self.reasons(base='26.04.1-2')[0])
        # Versions are compared as dpkg does, not as text.
        self.assertEqual(self.reasons(iso='26.04.10-1', base='26.04.9-1'), [])

    def test_age(self):
        self.assertEqual(self.reasons(now=on(2027, 3, 11)), [])
        self.assertIn('61 days old', self.reasons(now=on(2027, 3, 12))[0])

    def test_ubuntu_point_release(self):
        self.assertIn('Ubuntu 26.04.1', self.reasons(ubuntu=('26.04.1', on(2027, 1, 16)))[0])
        self.assertEqual(self.reasons(ubuntu=None), [])

    def test_newest_release_with_an_iso(self):
        iso = 'lumenstep-{}-amd64.iso'
        releases = [
            release('v0.14.0-1', None, iso.format('0.14.0-1'), draft=True),
            release('v0.13.0-1', '2027-02-01T00:00:00Z', 'lumenstep-apt.tar.gz'),
            release('v0.11.0-1', '2026-12-23T00:00:00Z', iso.format('0.11.0-1')),
            release('v0.12.0-1', '2027-01-11T00:00:00Z', iso.format('0.12.0-1'), iso.format('0.12.0-1') + '.sha256'),
            release('v26.04.1-2', '2027-01-15T00:00:00Z', iso.format('26.04.1-2') + '.buildinfo',
                    iso.format('26.04.1-2') + '.sha256'),
        ]
        self.assertEqual(due.newest_with_iso(releases), 'v26.04.1-2')
        self.assertEqual(due.newest_with_iso(releases[:4]), 'v0.12.0-1')
        self.assertIsNone(due.newest_with_iso(releases[:2]))


class Workflow(unittest.TestCase):
    def test_every_scenario_runs(self):
        """The Live ISO workflow leaves out only what shares a drive."""
        with open(os.path.join(due.ROOT, '.github/workflows/iso.yml')) as file:
            named = ' '.join(re.findall(r'^ +scenarios: (.+)$', file.read(), re.M)).split()
        self.assertEqual(sorted(named), sorted([*machines.SCENARIOS, 'updates']))


if __name__ == '__main__':
    unittest.main()
