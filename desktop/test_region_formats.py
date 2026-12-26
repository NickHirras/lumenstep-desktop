# SPDX-License-Identifier: GPL-2.0-or-later
"""The formats of a place: the table, the country a time zone belongs to, and
what is written to a system.

    python3 -B -m unittest desktop/test_region_formats.py

Every system here is a temporary folder, and locale-gen and update-locale are
stand-ins that work on it. Nothing asks or changes this machine's locale.
`bash desktop/formats-test` runs the real tools in a disposable container.
"""
from __future__ import annotations

import contextlib
import io
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import clock_format
import region_formats

HERE = Path(__file__).resolve().parent
SUPPORTED = Path('/usr/share/i18n/SUPPORTED')
ENGLISH = 'en_US.UTF-8'


def countries_with_towns():
    found = set()
    for line in (HERE / 'places.tsv').read_text(encoding='utf-8').splitlines():
        fields = line.split('\t')
        if len(fields) == 5 and not line.startswith('#'):
            found.add(fields[3])
    return found


class Table(unittest.TestCase):
    def setUp(self):
        self.rows = region_formats.table()

    def test_every_country_with_a_town_has_formats(self):
        towns = countries_with_towns()
        self.assertGreater(len(towns), 200)
        self.assertEqual(towns - set(self.rows), set())
        text = (HERE / 'formats.tsv').read_text(encoding='utf-8')
        self.assertEqual(len([line for line in text.splitlines() if not line.startswith('#')]), len(self.rows),
                         'a line of the table did not parse')

    @unittest.skipUnless(SUPPORTED.is_file(), 'needs the locales package')
    def test_every_locale_is_one_this_system_can_make(self):
        supported = SUPPORTED.read_text(encoding='utf-8')
        for country, row in self.rows.items():
            for locale in row:
                if locale != '-':
                    self.assertIsNotNone(region_formats._gen_line(locale, supported), f'{country}: {locale}')

    def test_words_stay_english_and_numbers_keep_the_point(self):
        for country, (dates, numbers, *_rest) in self.rows.items():
            self.assertTrue(dates.startswith('en_'), f'{country}: day and month names come from {dates}')
            self.assertTrue(numbers.startswith('en_'), f'{country}: numbers come from {numbers}')
            # The one English locale that writes a decimal comma.
            self.assertNotEqual(numbers, 'en_DK.UTF-8', country)

    def test_what_each_kind_of_country_gets(self):
        def of(country):
            return ' '.join(self.rows[country])
        self.assertEqual(of('US'), ' '.join([ENGLISH] * 6))                 # as before this table existed
        self.assertEqual(of('GB'), ' '.join(['en_GB.UTF-8'] * 6))
        self.assertEqual(of('IN'), ' '.join(['en_IN.UTF-8'] * 6))
        self.assertEqual(of('AU'), ' '.join(['en_AU.UTF-8'] * 6))
        # No English locale of its own: day first on a 24-hour clock, and the country's own for the rest.
        self.assertEqual(of('DE'), 'en_GB.UTF-8 en_US.UTF-8 de_DE.UTF-8 de_DE.UTF-8 de_DE.UTF-8 de_DE.UTF-8')
        # Year first on a 24-hour clock.
        self.assertEqual(of('JP'), 'en_DK.UTF-8 en_US.UTF-8 ja_JP.UTF-8 ja_JP.UTF-8 ja_JP.UTF-8 ja_JP.UTF-8')
        # Day first on a 12-hour clock, and Letter paper from the country's own locale.
        self.assertEqual(of('MX'), 'en_IN.UTF-8 en_US.UTF-8 es_MX.UTF-8 es_MX.UTF-8 es_MX.UTF-8 es_MX.UTF-8')
        # No locale of its own: the world's habits, and money left to the language.
        self.assertEqual(of('AQ'), 'en_GB.UTF-8 en_US.UTF-8 en_GB.UTF-8 en_GB.UTF-8 - -')
        # A territory that shares a currency: paper, units and money, not the telephone.
        self.assertEqual(of('MC'), 'en_GB.UTF-8 en_US.UTF-8 fr_FR.UTF-8 fr_FR.UTF-8 fr_FR.UTF-8 -')
        self.assertEqual(of('GU'), 'en_US.UTF-8 en_US.UTF-8 en_US.UTF-8 en_US.UTF-8 en_US.UTF-8 -')

    def test_the_desktop_clock_follows_the_place(self):
        # glibc writes the first three on a 24-hour clock. The people there do not, and nor does the table.
        for country in ('AU', 'NZ', 'SG', 'IN', 'US', 'CA', 'MX'):
            self.assertEqual(clock_format.conventions(self.rows[country][0]).hours, 12, country)
        for country in ('GB', 'IE', 'DE', 'JP', 'FR', 'ZA'):
            self.assertEqual(clock_format.conventions(self.rows[country][0]).hours, 24, country)

    def test_every_locale_of_the_table_is_one_the_desktop_can_write(self):
        known = clock_format._conventions_table()
        for country, row in self.rows.items():
            for locale in row:
                if locale != '-':
                    self.assertIn(locale.split('.')[0], known, country)
            dates, numbers = (clock_format.conventions(locale) for locale in row[:2])
            # Every country starts with the decimal point and a comma for thousands, whoever is asked.
            self.assertEqual((numbers.decimal, numbers.thousands), ('.', ','), country)
            # Day and month in figures are divided the way the English locale divides them.
            self.assertIn(dates.separator, '/-', country)

    def test_the_kit_has_the_same_table(self):
        import formats
        rows = formats.read_locales((HERE / 'formats-locales.tsv').read_text(encoding='utf-8'))
        self.assertEqual(len(rows), len(clock_format._conventions_table()), 'a line of the table did not parse')
        self.assertEqual((HERE.parent / 'kit' / 'LumenFormatsTable.h').read_text(encoding='utf-8'), formats.kit_header(rows))
        self.assertEqual([row[0] for row in rows], sorted(row[0] for row in rows), 'the apps search it by name')

    def test_settings_name_every_variable(self):
        self.assertEqual(region_formats.settings('DE'), {
            'LC_TIME': 'en_GB.UTF-8', 'LC_NUMERIC': ENGLISH, 'LC_PAPER': 'de_DE.UTF-8',
            'LC_MEASUREMENT': 'de_DE.UTF-8', 'LC_MONETARY': 'de_DE.UTF-8', 'LC_TELEPHONE': 'de_DE.UTF-8',
            'LC_ADDRESS': 'de_DE.UTF-8'})
        self.assertEqual(set(region_formats.settings('AQ').values()), {'en_GB.UTF-8', ENGLISH})
        self.assertEqual(region_formats.settings('MC')['LC_TELEPHONE'], ENGLISH)

    def test_an_unknown_country_has_no_settings(self):
        for country in ('ZZ', '', 'de', 'DEU', '../etc'):
            self.assertIsNone(region_formats.settings(country), country)

    def test_another_language_keeps_its_own_dates_and_numbers(self):
        found = region_formats.settings('AT', 'de_DE.UTF-8')
        self.assertEqual((found['LC_TIME'], found['LC_NUMERIC']), ('de_DE.UTF-8', 'de_DE.UTF-8'))
        self.assertEqual((found['LC_PAPER'], found['LC_MONETARY']), ('de_AT.UTF-8', 'de_AT.UTF-8'))


class Zones(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        zones = self.root / 'usr/share/zoneinfo'
        for name in ('Europe/Berlin', 'Asia/Kolkata', 'Europe/Kyiv', 'America/Curacao', 'Pacific/Nowhere'):
            (zones / name).parent.mkdir(parents=True, exist_ok=True)
            (zones / name).write_bytes(b'TZif')
        (zones / 'Asia/Calcutta').symlink_to('Kolkata')       # an older name for a zone the towns know
        (zones / 'Europe/Kiev').symlink_to('Kyiv')            # the name the towns use, for a zone since renamed
        (zones / 'zone.tab').write_text('# country\tplace\tzone\nUA\t+5026+03031\tEurope/Kyiv\tmost of Ukraine\n'
                                        'XX\t+0000+00000\tPacific/Nowhere\n')
        self.places = self.root / 'places.tsv'
        self.places.write_text('# town\tstate\tcountry\tcode\tzone\n'
                               'Berlin\t\tGermany\tDE\tEurope/Berlin\nMumbai\t\tIndia\tIN\tAsia/Kolkata\n'
                               'Kiev\t\tUkraine\tUA\tEurope/Kiev\n'
                               'Willemstad\t\tCuraçao\tCW\tAmerica/Curacao\nOtrobanda\t\tCuraçao\tCW\tAmerica/Curacao\n'
                               'Kralendijk\t\tNetherlands Antilles\tAN\tAmerica/Curacao\n')

    def country(self, zone):
        return region_formats.country_of_zone(zone, self.places, self.root)

    def test_a_zone_belongs_to_the_country_of_its_towns(self):
        self.assertEqual(self.country('Europe/Berlin'), 'DE')
        self.assertEqual(self.country('America/Curacao'), 'CW')       # where most of its towns are

    def test_an_older_or_newer_name_is_the_same_zone(self):
        self.assertEqual(self.country('Asia/Calcutta'), 'IN')
        self.assertEqual(self.country('Europe/Kyiv'), 'UA')

    def test_an_older_name_needs_no_file_of_its_own(self):
        # Debian 13 keeps the files of the older names in tzdata-legacy. tzdata's list of links is always there.
        zones = self.root / 'usr/share/zoneinfo'
        (zones / 'Asia/Calcutta').unlink()
        (zones / 'Europe/Kiev').unlink()
        self.assertIsNone(self.country('Asia/Calcutta'))
        (zones / 'tzdata.zi').write_text('# version 2025b\nZ Asia/Kolkata 5:53:28 - LMT 1854 Jun 28\n'
                                         'L Asia/Kolkata Asia/Calcutta\nL Europe/Kyiv Europe/Kiev\n')
        self.assertEqual(self.country('Asia/Calcutta'), 'IN')
        (zones / 'zone.tab').write_text('# nothing\n')
        self.assertEqual(self.country('Europe/Kyiv'), 'UA')           # the towns still say Kiev

    def test_a_zone_without_a_town_is_the_country_tzdata_gives_it(self):
        self.assertEqual(self.country('Pacific/Nowhere'), 'XX')

    def test_anything_else_is_nowhere(self):
        for zone in ('Mars/Olympus', '', '../../etc/passwd', 'Europe/Berlin\n', None, 7):
            self.assertIsNone(self.country(zone), zone)

    def test_the_real_tables_agree(self):
        for zone, country in (('Europe/London', 'GB'), ('America/Chicago', 'US'), ('Asia/Tokyo', 'JP'),
                              ('Australia/Sydney', 'AU'), ('Asia/Kolkata', 'IN'), ('Europe/Berlin', 'DE')):
            self.assertEqual(region_formats.country_of_zone(zone, root=self.root), country, zone)


GEN = '''# This file lists locales that you wish to have built.

# de_DE ISO-8859-1
# de_DE.UTF-8 UTF-8
# en_GB.UTF-8 UTF-8
# en_IN UTF-8
en_US.UTF-8 UTF-8
'''
KNOWN = 'de_DE ISO-8859-1\nde_DE.UTF-8 UTF-8\nen_GB.UTF-8 UTF-8\nen_IN UTF-8\nen_US.UTF-8 UTF-8\nja_JP.UTF-8 UTF-8\n'


class System:
    """A folder laid out like an installed Debian, and stand-ins for the three tools that act on it."""

    def __init__(self, root):
        self.root = Path(root)
        self.calls = []
        self.made = {'C', 'C.utf8', 'POSIX', 'en_US.utf8'}
        self.generates = True
        for name, text in (('etc/locale.gen', GEN), ('usr/share/i18n/SUPPORTED', KNOWN),
                           ('etc/locale.conf', '#  File generated by update-locale\nLANG=en_US.UTF-8\n')):
            (self.root / name).parent.mkdir(parents=True, exist_ok=True)
            (self.root / name).write_text(text)
        (self.root / 'etc/default').mkdir()
        (self.root / 'etc/default/locale').symlink_to('../locale.conf')

    def run(self, command, **_options):
        assert command[:2] == ['/usr/sbin/chroot', str(self.root)] and 'LC_ALL=C.UTF-8' in command, command
        tool, *arguments = command[command.index('LC_ALL=C.UTF-8') + 1:]
        self.calls.append(tool)
        out, code = '', 0
        if tool == 'locale':
            out = '\n'.join(sorted(self.made)) + '\n'
        elif tool == 'locale-gen' and self.generates:
            for line in (self.root / 'etc/locale.gen').read_text().splitlines():
                name, _, charset = line.partition(' ')
                if line and not line.startswith('#') and charset == 'UTF-8':
                    self.made |= {name.replace('.UTF-8', '.utf8')} | ({name, f'{name}.utf8'} if '.' not in name else set())
        elif tool == 'update-locale':
            path = self.root / 'etc/locale.conf'
            kept = [line for line in path.read_text().splitlines()
                    if line.partition('=')[0] not in {pair.partition('=')[0] for pair in arguments}]
            path.write_text('\n'.join(kept + arguments) + '\n')
        else:
            code = 1
        return subprocess.CompletedProcess(command, code, out, 'the tool said why' if code else '')

    def variables(self):
        return region_formats.read_locale_file(self.root)

    def enabled(self):
        return [line for line in (self.root / 'etc/locale.gen').read_text().splitlines()
                if line and not line.startswith('#')]


class Apply(unittest.TestCase):
    def setUp(self):
        self.system = System(self.enterContext(tempfile.TemporaryDirectory()))

    def apply(self, country):
        return region_formats.apply(country, self.system.root, self.system.run)

    def test_germany_is_made_and_written_and_the_language_is_left_alone(self):
        self.assertEqual(self.apply('DE'), region_formats.settings('DE'))
        self.assertEqual(self.system.enabled(), ['de_DE.UTF-8 UTF-8', 'en_GB.UTF-8 UTF-8', 'en_US.UTF-8 UTF-8'])
        self.assertEqual(self.system.variables(), {'LANG': ENGLISH, **region_formats.settings('DE')})
        self.assertEqual(self.system.calls, ['locale', 'locale-gen', 'locale', 'update-locale'])
        # The other encoding of the same locale stays off, and nothing else in the file moved.
        self.assertIn('# de_DE ISO-8859-1', (self.system.root / 'etc/locale.gen').read_text())
        self.assertTrue((self.system.root / 'etc/default/locale').is_symlink())

    def test_a_locale_listed_without_its_encoding_is_found(self):
        self.apply('IN')
        self.assertEqual(self.system.enabled(), ['en_IN UTF-8', 'en_US.UTF-8 UTF-8'])
        self.assertEqual(self.system.variables()['LC_TIME'], 'en_IN.UTF-8')

    def test_a_second_run_changes_nothing(self):
        self.apply('DE')
        before = [(path, path.read_bytes(), path.stat().st_mtime_ns) for path in
                  (self.system.root / 'etc/locale.gen', self.system.root / 'etc/locale.conf')]
        self.system.calls.clear()
        self.apply('DE')
        self.assertEqual(self.system.calls, ['locale'])
        self.assertEqual(before, [(path, path.read_bytes(), path.stat().st_mtime_ns) for path, *_ in before])

    def test_another_place_replaces_every_variable(self):
        self.apply('IN')
        self.apply('DE')
        self.assertEqual(self.system.variables(), {'LANG': ENGLISH, **region_formats.settings('DE')})
        self.apply('US')
        self.assertEqual(set(self.system.variables().values()), {ENGLISH})
        # Locales made for an earlier place stay: another account may still use them.
        self.assertIn('en_IN UTF-8', self.system.enabled())

    def test_a_locale_that_cannot_be_made_leaves_the_formats_alone(self):
        self.system.generates = False
        before = (self.system.root / 'etc/locale.conf').read_bytes()
        with self.assertRaisesRegex(region_formats.FormatsError, 'Could not make de_DE.UTF-8, en_GB.UTF-8'):
            self.apply('DE')
        self.assertEqual((self.system.root / 'etc/locale.conf').read_bytes(), before)
        self.assertNotIn('update-locale', self.system.calls)

    def test_a_system_without_the_data_is_refused_before_anything_is_written(self):
        (self.system.root / 'usr/share/i18n/SUPPORTED').write_text('en_US.UTF-8 UTF-8\n')
        with self.assertRaisesRegex(region_formats.FormatsError, 'no data for de_DE.UTF-8'):
            self.apply('DE')
        self.assertEqual((self.system.root / 'etc/locale.gen').read_text(), GEN)
        self.assertEqual(self.system.variables(), {'LANG': ENGLISH})
        (self.system.root / 'etc/locale.gen').unlink()                  # the locales package is not installed
        with self.assertRaisesRegex(region_formats.FormatsError, 'locales package'):
            self.apply('DE')

    def test_an_unknown_country_is_not_applied(self):
        with self.assertRaises(LookupError):
            self.apply('ZZ')
        self.assertEqual(self.system.calls, [])

    def test_the_formats_in_effect_name_their_country(self):
        # Its territories share the set. The country the money is named after leads.
        self.assertEqual(region_formats.in_effect(self.system.root)[:2], ['US', 'AS'])
        self.apply('DE')
        self.assertEqual(region_formats.in_effect(self.system.root), ['DE'])
        (self.system.root / 'etc/locale.conf').write_text('LANG=en_US.UTF-8\nLC_TIME=fr_FR.UTF-8\n')
        self.assertEqual(region_formats.in_effect(self.system.root), [])               # someone's own choice


class Command(unittest.TestCase):
    def setUp(self):
        self.system = System(self.enterContext(tempfile.TemporaryDirectory()))

    def run_command(self, *arguments):
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            code = region_formats.main([*arguments, '--root', str(self.system.root)])
        return code, out.getvalue(), err.getvalue()

    def test_show_says_what_a_place_would_get_and_changes_nothing(self):
        code, out, _ = self.run_command('show', '--country', 'de')
        self.assertEqual(code, region_formats.DONE)
        self.assertEqual(out.splitlines()[:3], ['COUNTRY=DE', 'LANG=en_US.UTF-8', 'LC_TIME=en_GB.UTF-8'])
        self.assertEqual(self.system.variables(), {'LANG': ENGLISH})

    def test_show_names_the_country_in_effect(self):
        code, out, _ = self.run_command('show')
        self.assertEqual((code, out.splitlines()[0]), (region_formats.DONE, 'COUNTRY=US'))
        (self.system.root / 'etc/locale.conf').write_text('LANG=en_US.UTF-8\nLC_TIME=fr_FR.UTF-8\n')
        self.assertEqual(self.run_command('show')[1].splitlines()[:3], ['COUNTRY=', 'LANG=en_US.UTF-8', 'LC_TIME=fr_FR.UTF-8'])

    def test_an_unknown_place_changes_nothing_and_says_so(self):
        for place in (('--country', 'ZZ'), ('--zone', 'Mars/Olympus'), ('--country', '../etc')):
            code, out, err = self.run_command('apply', *place)
            self.assertEqual((code, out), (region_formats.UNKNOWN, ''), place)
            self.assertIn('Nothing was changed', err)
        self.assertEqual(self.system.variables(), {'LANG': ENGLISH})
        self.assertEqual((self.system.root / 'etc/locale.gen').read_text(), GEN)

    def test_a_wrong_request_is_refused(self):
        for arguments in (('apply',), ('apply', '--zone', 'Europe/Berlin', '--country', 'DE'), ('remove',), ()):
            self.assertEqual(self.run_command(*arguments)[0], region_formats.MISUSED, arguments)

    def test_a_failure_is_reported_as_one(self):
        # An ordinary account may not enter another system, so the real tools are never reached.
        code, out, err = self.run_command('apply', '--country', 'DE')
        self.assertEqual((code, out), (region_formats.FAILED, ''))
        self.assertIn('not changed', err)
        self.assertEqual(self.system.variables(), {'LANG': ENGLISH})

    def test_a_table_that_cannot_be_read_is_a_failure_with_a_reason(self):
        denied = PermissionError(13, 'Permission denied', '/usr/lib/lumenstep/desktop/formats.tsv')
        with mock.patch.object(region_formats, 'table', side_effect=denied):
            for arguments in (('show',), ('apply', '--country', 'DE')):
                code, out, err = self.run_command(*arguments)
                self.assertEqual((code, out), (region_formats.FAILED, ''), arguments)
                self.assertIn('formats.tsv: Permission denied. Nothing was changed.', err)


if __name__ == '__main__':
    unittest.main()
