# SPDX-License-Identifier: GPL-2.0-or-later
"""The shell, its panel clock, the formats bridge and System Settings together in a headless session.

Run by desktop/formats-ui-test. The account's choice is a file of the
session, the computer's list of locales is a file of the test, and a script
stands in for the helper that makes a country's locales. No system's locale
is read or changed, and nothing is run as root.
"""
from __future__ import annotations

from datetime import datetime
import os
from pathlib import Path
import subprocess
import sys
import time
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
if __name__ != '__main__':
    raise unittest.SkipTest('a scripted session, run by desktop/formats-ui-test')
import testenv
testenv.isolate(integration=True)

import gi
gi.require_version('Gtk', '3.0')
from gi.repository import Gtk

OUT = Path(sys.argv[1])
folder = Path(os.environ['XDG_RUNTIME_DIR'], 'formats')
folder.mkdir()
locales = folder / 'locales'
locales.write_text('C\nC.utf8\nPOSIX\nen_US.utf8\n')
asked = folder / 'asked'
helper = folder / 'helper'
# The computer can make Britain's data and not Japan's, and asked for Germany's the helper never ends.
helper.write_text(f'#!/bin/sh\necho "$@" >> {asked}\n[ "$3" = DE ] && exec sleep 600\n'
                  f'[ "$3" = GB ] && echo en_GB.utf8 >> {locales}\nexit 0\n')
helper.chmod(0o755)
for name in [name for name in os.environ if name.startswith('LC_')] + ['LUMEN_FORMATS_FILE']:
    os.environ.pop(name, None)
os.environ.update(LANG='en_US.UTF-8', LUMEN_FORMATS_LOCALES=str(locales), LUMEN_FORMATS_HELPER=str(helper))

import account_formats
import clock_format
import shell


def pump(seconds, done=None, what=''):
    deadline = time.monotonic() + seconds
    while True:
        while Gtk.events_pending():
            Gtk.main_iteration_do(False)
        if done is not None and done():
            return
        if time.monotonic() >= deadline:
            break
        time.sleep(0.02)
    assert done is None, f'Timed out waiting for {what}: {settings.formats_state()} {drawn[-3:]}'


def keys(*args):
    subprocess.run(['wtype', *args], check=True)
    pump(0.4)


def shot(name):
    pump(0.6)
    subprocess.run(['grim', '-o', 'HEADLESS-1', str(OUT / f'{name}.png')], check=True)


# Every clock the panel is given, as it is given.
drawn = []
words = clock_format.format_panel_clock


def record(moment, **kw):
    full, short = words(moment, **kw)
    drawn.append(short)
    return full, short


def panel_shows(pattern):
    """The panel's latest clock is on that kind of clock. The minute may turn while looking."""
    return bool(drawn) and drawn[-1] == datetime.now().strftime(pattern)


def choose(country):
    """By keyboard, as a person does: find the row, open the sheet, search, choose, confirm."""
    keys('-M', 'ctrl', '-k', 'f', '-m', 'ctrl')
    keys('-M', 'ctrl', '-k', 'a', '-m', 'ctrl')
    keys('-d', '25', 'formats')
    keys('-k', 'Return')
    keys('-k', 'space')
    keys('-d', '25', country)
    keys('-k', 'Return')
    shot(f'session-{country.replace(" ", "-")}')
    keys('-k', 'Return')


def started_with():
    """The formats an app opened now is given."""
    found = subprocess.run(['sh', '-c', 'echo "$LC_TIME,$LC_PAPER,$LANG"'], capture_output=True, text=True, check=True)
    return found.stdout.strip()


with patch.object(shell, 'choose_startup_app', return_value=None), \
        patch.object(clock_format, 'format_panel_clock', record):
    desktop = shell.Desktop()
    settings = desktop.settings
    followed = {name: 0 for name in ('clock_popover', 'widgets')}
    for name in followed:
        part = getattr(desktop, name)
        original = part.on_clock_format_changed

        def count(name=name, original=original):
            followed[name] += 1
            return original()
        part.on_clock_format_changed = count

    try:
        # A session that is nobody's own keeps the choice with itself, and tells its apps where.
        chosen = Path(os.environ['LUMEN_FORMATS_FILE'])
        assert chosen.parent == Path(os.environ['XDG_RUNTIME_DIR']) and not chosen.exists(), chosen
        assert settings.formats_state()['formats'] == dict(
            country='US', language='en_US.UTF-8', words=False, busy=False, result='')
        pump(5, lambda: panel_shows('%-I:%M %p'), 'the panel clock with AM or PM')
        settings.show('desktop')
        pump(10, lambda: settings.channel is not None, 'System Settings to open')
        pump(1)
        shot('session-before')

        # Britain: nobody is asked for a password, the panel follows at once and other apps when next opened.
        choose('united kingdom')
        pump(10, lambda: settings.formats_result == 'changed' and not settings.formats_busy, 'the change')
        assert chosen.read_text().splitlines()[:2] == ['COUNTRY=GB', 'LC_TIME=en_GB.UTF-8'], chosen.read_text()
        assert asked.read_text() == 'make --country GB\n', asked.read_text()
        pump(5, lambda: panel_shows('%H:%M'), 'the panel clock on 24 hours')
        assert followed == dict(clock_popover=1, widgets=1), followed
        assert clock_format.format_date(datetime(2026, 12, 25).date(), year=True) == '25 Dec 2026'
        assert started_with() == 'en_GB.UTF-8,en_GB.UTF-8,en_US.UTF-8', started_with()
        assert settings.formats_state()['formats']['country'] == 'GB'
        shot('session-changed')

        # Japan, which this computer cannot make: the desktop follows, and other apps keep what works.
        choose('japan')
        pump(10, lambda: settings.formats_result == 'kept' and not settings.formats_busy, 'the change the computer cannot finish')
        assert asked.read_text().splitlines()[1:] == ['make --country JP'], asked.read_text()
        assert account_formats.country() == 'JP'
        assert clock_format.date_order() == 'YMD' and clock_format.first_weekday() == 1
        assert followed == dict(clock_popover=2, widgets=2), followed
        # en_DK and ja_JP were not made, so no app is started with a locale that fails.
        assert started_with() == 'en_GB.UTF-8,en_GB.UTF-8,en_US.UTF-8', started_with()
        shot('session-kept')

        # Germany, and a helper that never ends: the row is busy for a bounded while, then says what it says
        # when the computer cannot, and the next change can be made.
        with patch.object(account_formats, 'HELPER_SECONDS', 3):
            choose('germany')
            assert settings.formats_busy and settings.formats_state()['formats']['busy']
            shot('session-waiting')
            pump(15, lambda: settings.formats_result == 'kept' and not settings.formats_busy, 'the helper to be given up')
        assert asked.read_text().splitlines()[2:] == ['make --country DE'], asked.read_text()
        assert account_formats.country() == 'DE' and clock_format.first_weekday() == 1
        assert followed == dict(clock_popover=3, widgets=3), followed
        assert started_with() == 'en_GB.UTF-8,en_GB.UTF-8,en_US.UTF-8', started_with()
        shot('session-not-waited-for')

        # Back to the United States: everything it needs is here, so nobody is asked.
        choose('united states')
        pump(10, lambda: settings.formats_result == 'changed' and not settings.formats_busy, 'the change back')
        assert len(asked.read_text().splitlines()) == 3, asked.read_text()
        pump(5, lambda: panel_shows('%-I:%M %p'), 'the panel clock with AM or PM again')
        assert started_with() == 'en_US.UTF-8,en_US.UTF-8,en_US.UTF-8', started_with()
        print('Verified the shell, panel clock, formats bridge and System Settings together')
    finally:
        if settings.process and settings.process.poll() is None:
            settings.process.terminate()
        settings.time_zone_follower.stop()
        settings.printer_service.shutdown()
        settings.bluetooth_service.shutdown()
        if desktop.layers:
            desktop.layers.stop()
