# SPDX-License-Identifier: GPL-2.0-or-later
"""The formats of a place: the table, the country a time zone belongs to, and
what is written to a system.

    python3 -B -m unittest desktop/test_region_formats.py

Every system here is a temporary folder, and localedef and update-locale are
stand-ins that work on it. Nothing asks or changes this machine's locale.
`bash desktop/formats-test` runs the real tools in a disposable container.
"""
from __future__ import annotations

import contextlib
import fcntl
import io
import os
from pathlib import Path
import resource
import signal
import stat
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
ARCHIVE = 'usr/lib/locale/locale-archive'
KNOWN = 'de_DE ISO-8859-1\nde_DE.UTF-8 UTF-8\nen_GB.UTF-8 UTF-8\nen_IN UTF-8\nen_US.UTF-8 UTF-8\nja_JP.UTF-8 UTF-8\n'


class System:
    """A folder laid out like an installed Debian, and stand-ins for the three tools that act on it.

    Its archive of locales is a list of their names, one to a line.
    """

    def __init__(self, root):
        self.root = Path(root)
        self.calls = []
        self.generates = True
        # What happens to a tool: 'stopped' ends localedef half-way through the archive it was given.
        self.fate = ''
        for name, text in (('etc/locale.gen', GEN), ('usr/share/i18n/SUPPORTED', KNOWN), (ARCHIVE, 'en_US.utf8\n'),
                           ('etc/locale.conf', '#  File generated by update-locale\nLANG=en_US.UTF-8\n')):
            (self.root / name).parent.mkdir(parents=True, exist_ok=True)
            (self.root / name).write_text(text)
        (self.root / 'etc/default').mkdir()
        (self.root / 'etc/default/locale').symlink_to('../locale.conf')

    def run(self, command, **_options):
        assert command[:2] == ['/usr/sbin/chroot', str(self.root)] and 'LC_ALL=C.UTF-8' in command, command
        tool, *arguments = command[command.index('LC_ALL=C.UTF-8') + 1:]
        out, code = '', 0
        named = {option.partition('=')[0]: option.partition('=')[2] for option in arguments if option.startswith('--')}
        arguments = [argument for argument in arguments if not argument.startswith('--')]
        if tool == 'locale':
            out = 'C\nC.utf8\nPOSIX\n' + (self.root / ARCHIVE).read_text()
        elif tool == 'localedef':
            # Never the archive itself: a copy, in a folder of its own beside it.
            assert named['--prefix'].startswith('/usr/lib/locale/.lumenstep-'), command
            archive = self.root / named['--prefix'].lstrip('/') / ARCHIVE
            if '--list-archive' in named:
                tool, out = 'localedef --list-archive', archive.read_text()
            elif self.fate == 'stopped':
                archive.write_text('half of a')
                raise subprocess.TimeoutExpired(command, 60)
            elif self.generates:
                name = arguments[-1]
                assert arguments[:-1] == ['-i', name.replace('.UTF-8', ''), '-c', '-f', 'UTF-8', '-A',
                                          '/usr/share/locale/locale.alias'], command
                with archive.open('a') as file:
                    file.write(name.replace('.UTF-8', '.utf8') + '\n' + (f'{name}.utf8\n' if '.' not in name else ''))
            else:
                code = 1
        elif tool == 'update-locale':
            path = self.root / named.get('--locale-file', '/etc/locale.conf').lstrip('/')
            kept = [line for line in path.read_text().splitlines()
                    if line.partition('=')[0] not in {pair.partition('=')[0] for pair in arguments}]
            if self.fate == 'cut short':
                path.write_text('')
                code = 1
            else:
                path.write_text('\n'.join(kept + arguments) + '\n')
        else:
            code = 1
        self.calls.append(tool)
        return subprocess.CompletedProcess(command, code, out, 'the tool said why' if code else '')

    def files(self):
        return [(self.root / name).read_bytes() for name in ('etc/locale.gen', ARCHIVE, 'etc/locale.conf')]

    def left_over(self):
        """What a run wrote beside the files it replaces, and did not take away."""
        return sorted(str(path.relative_to(self.root)) for folder in ('etc', 'usr/lib/locale')
                      for path in (self.root / folder).iterdir() if path.name.startswith('.'))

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
        self.assertEqual(self.system.calls, ['locale', 'locale', 'localedef --list-archive', 'localedef', 'localedef',
                                             'localedef --list-archive', 'locale', 'update-locale'])
        self.assertEqual((self.system.root / ARCHIVE).read_text(), 'en_US.utf8\nde_DE.utf8\nen_GB.utf8\n')
        self.assertEqual(self.system.left_over(), [])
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

    def test_a_tool_stopped_half_way_leaves_every_file_whole(self):
        before = self.system.files()
        self.system.fate = 'stopped'
        with self.assertRaisesRegex(region_formats.FormatsError, 'localedef did not finish. The formats were not'):
            self.apply('DE')
        # The list has its new lines, whole, and the archive and the formats are the ones from before.
        self.assertEqual(self.system.enabled(), ['de_DE.UTF-8 UTF-8', 'en_GB.UTF-8 UTF-8', 'en_US.UTF-8 UTF-8'])
        self.assertEqual(self.system.files()[1:], before[1:])
        self.assertEqual(self.system.left_over(), [])
        # The next run finishes what that one began.
        self.system.fate = ''
        self.apply('DE')
        self.assertEqual(self.system.variables(), {'LANG': ENGLISH, **region_formats.settings('DE')})

    def test_a_list_that_cannot_be_written_whole_is_left_as_it_was(self):
        before = self.system.files()
        for failure in (OSError(27, 'File too large'), OSError(28, 'No space left on device'), KeyboardInterrupt()):
            with mock.patch.object(region_formats.os, 'fsync', side_effect=failure), \
                    self.assertRaises((region_formats.FormatsError, KeyboardInterrupt)):
                self.apply('DE')
            self.assertEqual(self.system.files(), before, failure)
            self.assertEqual(self.system.left_over(), [], failure)
        self.assertNotIn('localedef', self.system.calls)

    def test_an_archive_that_lost_a_locale_does_not_take_the_place_of_the_old_one(self):
        before = self.system.files()
        made = self.system.run

        def losing(command, **options):
            done = made(command, **options)
            if self.system.calls[-1] == 'localedef':
                next((self.system.root / 'usr/lib/locale').glob('.lumenstep-*/' + ARCHIVE)).write_text('de_DE.utf8\n')
            return done

        with self.assertRaisesRegex(region_formats.FormatsError, 'left as they were'):
            region_formats.apply('DE', self.system.root, losing)
        self.assertEqual(self.system.files()[1:], before[1:])
        self.assertEqual(self.system.left_over(), [])

    def test_a_locale_file_cut_short_is_left_as_it_was(self):
        self.apply('IN')
        before = self.system.files()
        self.system.fate = 'cut short'
        with self.assertRaisesRegex(region_formats.FormatsError, 'The formats were not changed'):
            self.apply('DE')
        self.assertEqual(self.system.files()[2], before[2])
        self.assertEqual(self.system.variables()['LC_TIME'], 'en_IN.UTF-8')
        self.assertEqual(self.system.left_over(), [])

    def test_what_a_stopped_run_left_beside_the_files_is_cleared(self):
        (self.system.root / 'etc/.locale.gen.lumenstep').write_text('half')
        (self.system.root / 'etc/.locale.conf.lumenstep').write_text('half')
        (self.system.root / 'usr/lib/locale/.lumenstep-old/usr/lib/locale').mkdir(parents=True)
        (self.system.root / 'usr/lib/locale/.lumenstep-old' / ARCHIVE).write_text('half')
        self.apply('DE')
        self.assertEqual(self.system.left_over(), [])
        self.assertEqual(self.system.variables(), {'LANG': ENGLISH, **region_formats.settings('DE')})

    def test_the_files_keep_their_modes(self):
        os.chmod(self.system.root / 'etc/locale.gen', 0o640)
        os.chmod(self.system.root / ARCHIVE, 0o604)
        os.chmod(self.system.root / 'etc/locale.conf', 0o600)
        self.apply('DE')
        self.assertEqual([stat.S_IMODE((self.system.root / name).stat().st_mode)
                          for name in ('etc/locale.gen', ARCHIVE, 'etc/locale.conf')], [0o640, 0o604, 0o600])

    def test_one_run_at_a_time_and_nobody_else_can_make_one_wait(self):
        lock = self.system.root / region_formats.LOCK
        # A lock anyone can take, on the list or the archive, holds nothing up.
        with open(self.system.root / 'etc/locale.gen') as anyone, open(self.system.root / ARCHIVE) as other:
            fcntl.flock(anyone, fcntl.LOCK_EX)
            fcntl.flock(other, fcntl.LOCK_EX)
            self.apply('IN')
        self.assertEqual(stat.S_IMODE(lock.stat().st_mode), 0o600)
        # Another run that never ends is waited for a bounded while, and then nothing is changed.
        before = self.system.files()
        self.system.calls.clear()
        with open(lock) as running, mock.patch.object(region_formats, 'LOCK_SECONDS', 0.3):
            fcntl.flock(running, fcntl.LOCK_EX)
            with self.assertRaisesRegex(region_formats.FormatsError, 'did not finish. They were not changed'):
                self.apply('DE')
        self.assertEqual(self.system.files(), before)
        self.assertEqual(self.system.calls, ['locale'])
        # So is localedef at work on the archive itself, as a package's own locale-gen would be.
        with open(self.system.root / ARCHIVE, 'r+') as archive, mock.patch.object(region_formats, 'LOCK_SECONDS', 0.3):
            held = subprocess.Popen([sys.executable, '-IBc', 'import fcntl, time; fcntl.lockf(0, fcntl.LOCK_EX); '
                                     'print(flush=True); time.sleep(60)'], stdin=archive, stdout=subprocess.PIPE)
            try:
                held.stdout.readline()
                with self.assertRaisesRegex(region_formats.FormatsError, 'did not finish'):
                    self.apply('DE')
            finally:
                held.kill()
                held.wait()
                held.stdout.close()
        self.assertEqual(self.system.files()[1:], before[1:])
        self.assertEqual(self.system.left_over(), [])

    def test_a_lock_that_is_not_the_programs_own_is_refused(self):
        lock = self.system.root / region_formats.LOCK
        lock.parent.mkdir()
        before = self.system.files()
        for plant in (lambda: lock.symlink_to(self.system.root / 'etc/locale.gen'), lambda: lock.mkdir(),
                      lambda: (lock.write_text(''), lock.chmod(0o644))):
            plant()
            with self.assertRaises(region_formats.FormatsError):
                self.apply('DE')
            self.assertEqual(self.system.files(), before)
            lock.rmdir() if lock.is_dir() and not lock.is_symlink() else lock.unlink()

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

    def test_a_run_puts_back_what_its_caller_set_to_stop_it(self):
        # In a process of its own, started the way a caller with bad intent would start it.
        def hobbled():
            resource.setrlimit(resource.RLIMIT_FSIZE, (0, resource.RLIM_INFINITY))
            resource.setrlimit(resource.RLIMIT_CPU, (30, resource.RLIM_INFINITY))
            resource.setrlimit(resource.RLIMIT_NOFILE, (16, resource.getrlimit(resource.RLIMIT_NOFILE)[1]))
            signal.setitimer(signal.ITIMER_REAL, 30)
            signal.signal(signal.SIGCHLD, signal.SIG_IGN)
            signal.pthread_sigmask(signal.SIG_BLOCK, [signal.SIGTERM])
            os.umask(0o777)
            os.close(0)

        report = """
import os, resource, signal, sys
sys.path.insert(0, sys.argv[1])
import region_formats
region_formats._steady()
free = resource.RLIM_INFINITY
print([resource.getrlimit(getattr(resource, name))[0] for name in ('RLIMIT_FSIZE', 'RLIMIT_CPU', 'RLIMIT_CORE')] == [free, free, 0],
      resource.getrlimit(resource.RLIMIT_NOFILE)[0] >= 1024, signal.getitimer(signal.ITIMER_REAL)[0] == 0,
      all(signal.getsignal(getattr(signal, name)) is signal.SIG_IGN for name in
          ('SIGINT', 'SIGQUIT', 'SIGHUP', 'SIGTSTP', 'SIGPIPE', 'SIGALRM', 'SIGXFSZ', 'SIGXCPU')),
      signal.getsignal(signal.SIGCHLD) is signal.SIG_DFL, signal.getsignal(signal.SIGTERM) is signal.SIG_DFL,
      not signal.pthread_sigmask(signal.SIG_BLOCK, []), os.fstat(0).st_rdev == os.stat(os.devnull).st_rdev,
      oct(os.umask(0)))
"""
        done = subprocess.run([sys.executable, '-IBc', report, str(HERE)], preexec_fn=hobbled, capture_output=True,
                              text=True, timeout=20)
        self.assertEqual(done.stdout.split(), ['True'] * 8 + ['0o22'], done.stderr)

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
