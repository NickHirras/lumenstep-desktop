# SPDX-License-Identifier: GPL-2.0-or-later
"""The formats a person chose for their own account: what is kept, what follows it and who is asked.

Everything is in a temporary folder. Nothing asks this computer for its
locales, and nothing is run as root: the helper and `locale -a` are stand-ins.
"""
from __future__ import annotations

import os
from pathlib import Path
import stat
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch
import xml.etree.ElementTree as ET

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import testenv
testenv.isolate()

import account_formats
import clock_format
import region_formats
import widget_weather

ENGLISH = {'LANG': 'en_US.UTF-8'}


class AccountFormats(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name)
        self.file = self.folder / 'config' / clock_format.ACCOUNT_FILE
        self.locales = self.folder / 'locales'
        self.locales.write_text('C\nC.utf8\nPOSIX\nen_US.utf8\n')
        self.asked = self.folder / 'asked'
        helper = self.folder / 'helper'
        # The helper's stand-in makes what Germany needs, and records what it was asked.
        # For India it never ends, as a helper that waits for something does.
        helper.write_text(f'#!/bin/sh\necho "$@" >> {self.asked}\n[ "$3" = IN ] && exec sleep 600\n'
                          f'[ "$3" = DE ] && printf "en_GB.utf8\\nde_DE.utf8\\n" >> {self.locales}\nexit 0\n')
        helper.chmod(0o755)
        self.environ = {**ENGLISH, 'LUMEN_FORMATS_FILE': str(self.file), 'LUMEN_FORMATS_LOCALES': str(self.locales),
                        'LUMEN_FORMATS_HELPER': str(helper), 'PATH': os.environ['PATH']}
        patcher = patch.dict(os.environ, self.environ, clear=True)
        patcher.start()
        self.addCleanup(patcher.stop)

    def test_nothing_chosen_is_the_computers(self):
        self.assertEqual(clock_format.account_formats(), {})
        self.assertEqual(account_formats.country('America/Chicago'), 'US')
        # Several places share them. The one the clock is in is the likeliest.
        self.assertEqual(account_formats.country('Pacific/Guam'), 'GU')
        self.assertEqual(account_formats.country('Europe/Berlin'), 'US')
        self.assertEqual(clock_format.time_conventions().order, 'MDY')
        # A computer the installer gave Britain's formats, and nothing chosen since.
        british = region_formats.settings('GB')
        with patch.dict(os.environ, british):
            self.assertEqual(account_formats.country('Europe/London'), 'GB')

    def test_a_choice_is_kept_for_the_account_and_read_at_once(self):
        wanted = account_formats.choose('DE')
        self.assertEqual(wanted, region_formats.settings('DE'))
        self.assertEqual(stat.S_IMODE(self.file.stat().st_mode), 0o600)
        self.assertEqual(self.file.read_text().splitlines()[0], 'COUNTRY=DE')
        self.assertNotIn('LANG', self.file.read_text())
        self.assertEqual(account_formats.country(), 'DE')
        # The session was started with the United States' formats. The choice comes first.
        with patch.dict(os.environ, {'LC_TIME': 'en_US.UTF-8', 'LC_MEASUREMENT': 'en_US.UTF-8'}):
            found = clock_format.time_conventions()
            self.assertEqual((found.order, found.hours, found.first_weekday), ('DMY', 24, 1))
            self.assertEqual(widget_weather.default_units(), 'celsius')
            # LC_ALL is for whoever is testing one program, and still wins.
            with patch.dict(os.environ, {'LC_ALL': 'en_US.UTF-8'}):
                self.assertEqual(clock_format.time_conventions().order, 'MDY')
        account_formats.choose('US')
        self.assertEqual(clock_format.time_conventions().order, 'MDY')
        self.assertEqual(widget_weather.default_units(), 'fahrenheit')
        self.assertEqual(os.environ['LANG'], 'en_US.UTF-8')

    def test_a_country_nobody_knows_and_a_damaged_file_change_nothing(self):
        for name in ('XX', 'de', '', None, 'DE\nLC_ALL=C', '../..'):
            with self.assertRaises(LookupError):
                account_formats.choose(name)
        self.assertFalse(self.file.exists())
        self.file.parent.mkdir(parents=True)
        self.file.write_text('COUNTRY=DE\nLC_TIME=$(reboot)\nLANG=de_DE.UTF-8\nLC_PAPER=de_DE.UTF-8\nnonsense\n')
        self.assertEqual(clock_format.account_formats(), {'COUNTRY': 'DE', 'LC_PAPER': 'de_DE.UTF-8'})
        self.assertEqual(clock_format.time_conventions().order, 'MDY')

    def test_a_preview_session_keeps_the_choice_with_the_session(self):
        del os.environ['LUMEN_FORMATS_FILE']
        runtime = self.folder / 'runtime'
        runtime.mkdir()
        with patch.dict(os.environ, {'XDG_CONFIG_HOME': str(self.folder / 'home')}):
            account_formats.enter_session(personal=False, runtime=runtime)
            account_formats.choose('GB')
            self.assertFalse((self.folder / 'home').exists())
            # Every app the session starts is told where it is.
            self.assertEqual(os.environ['LUMEN_FORMATS_FILE'], str(runtime / clock_format.ACCOUNT_FILE))
            self.assertEqual(account_formats.country(), 'GB')
            self.assertEqual(clock_format.time_conventions().hours, 24)

    def test_other_apps_get_only_the_names_the_computer_can_use(self):
        wanted = account_formats.choose('DE')
        environ = dict(ENGLISH)
        # Before the computer has the data, nothing that would fail is handed on.
        kept = account_formats.export(wanted, environ=environ)
        self.assertEqual(environ, {**ENGLISH, 'LC_NUMERIC': 'en_US.UTF-8'})
        self.assertEqual(set(kept), set(region_formats.VARIABLES) - {'LC_NUMERIC'})
        self.assertTrue(account_formats.prepare('DE'))
        self.assertEqual(self.asked.read_text(), 'make --country DE\n')
        self.assertEqual(account_formats.export(wanted, environ=environ), [])
        self.assertEqual(environ, {**ENGLISH, **wanted})
        # Asked again, the computer has it all and nobody is run.
        self.assertTrue(account_formats.prepare('DE'))
        self.assertEqual(self.asked.read_text(), 'make --country DE\n')

    def test_a_helper_that_cannot_keeps_the_other_apps_as_they_were(self):
        wanted = account_formats.choose('JP')
        self.assertFalse(account_formats.prepare('JP'))
        environ = {**ENGLISH, 'LC_TIME': 'en_US.UTF-8'}
        self.assertIn('LC_TIME', account_formats.export(wanted, environ=environ))
        self.assertEqual(environ['LC_TIME'], 'en_US.UTF-8')
        # The desktop's own parts do not wait for it.
        self.assertEqual(clock_format.time_conventions().order, 'YMD')
        del os.environ['LUMEN_FORMATS_HELPER']
        with patch('subprocess.Popen') as started:
            self.assertFalse(account_formats.prepare('JP'))      # not an installed session: nobody is asked
            started.assert_not_called()

    def test_a_helper_that_never_ends_is_not_waited_for(self):
        started = []

        class Roots(subprocess.Popen):
            """The helper as it is behind pkexec: another account's, which this one may not end."""

            def __init__(self, *arguments, **options):
                super().__init__(*arguments, **options)
                started.append(self)

            def kill(self):
                raise PermissionError(1, 'Operation not permitted')

        account_formats.choose('IN')
        began = time.monotonic()
        with patch.object(account_formats, 'HELPER_SECONDS', 0.5):
            self.assertFalse(account_formats.prepare('IN', popen=Roots))
        self.assertLess(time.monotonic() - began, 5)
        self.assertEqual(self.asked.read_text(), 'make --country IN\n')
        self.assertIsNone(started[0].poll())
        # The account has its formats all the same, and no app is handed a name that fails.
        self.assertEqual(account_formats.country(), 'IN')
        self.assertIn('LC_TIME', account_formats.export(account_formats.names(), environ=dict(ENGLISH)))
        subprocess.Popen.kill(started[0])
        started[0].wait(5)

    def test_sign_in_hands_the_choice_to_the_session(self):
        self.assertEqual(account_formats.enter_session(), [])
        self.assertNotIn('LC_TIME', os.environ)
        account_formats.choose('DE')
        account_formats.prepare('DE')
        self.assertEqual(account_formats.enter_session(), [])
        self.assertEqual(os.environ['LC_TIME'], 'en_GB.UTF-8')
        self.assertEqual(os.environ['LC_PAPER'], 'de_DE.UTF-8')
        self.assertEqual(os.environ['LANG'], 'en_US.UTF-8')


class Helper(unittest.TestCase):
    def test_make_takes_a_country_and_nothing_else(self):
        with patch.object(region_formats, 'make') as make:
            for arguments in (['make'], ['make', '--country'], ['make', '--country', 'de'], ['make', '--zone', 'Europe/Berlin'],
                              ['make', '--country', 'DE', '--root', '/tmp'], ['make', '--root', '/tmp', '--country', 'DE'],
                              ['make', '--country=DE'], ['make', '--country', 'DE', 'apply']):
                with self.subTest(arguments=arguments), patch('sys.stderr'):
                    self.assertEqual(region_formats.main(arguments), region_formats.MISUSED)
            make.assert_not_called()
            self.assertEqual(region_formats.main(['make', '--country', 'DE']), region_formats.DONE)
            make.assert_called_once_with('DE')

    def test_only_making_a_countrys_locales_is_free_of_a_password(self):
        policy = ET.parse(HERE / 'org.lumenstep.formats.policy').getroot()
        actions = policy.findall('action')
        self.assertEqual([action.get('id') for action in actions], ['org.lumenstep.formats.make'])
        action = actions[0]
        notes = {note.get('key'): note.text for note in action.findall('annotate')}
        self.assertEqual(notes, {'org.freedesktop.policykit.exec.path': '/usr/lib/lumenstep/desktop/region_formats.py',
                                 'org.freedesktop.policykit.exec.argv1': 'make'})
        self.assertEqual(notes['org.freedesktop.policykit.exec.path'], account_formats.HELPER[1])
        self.assertEqual([action.find(f'defaults/{who}').text for who in ('allow_any', 'allow_inactive', 'allow_active')],
                         ['auth_admin', 'auth_admin', 'yes'])


if __name__ == '__main__':
    unittest.main()
