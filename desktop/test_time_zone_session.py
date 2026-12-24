# SPDX-License-Identifier: GPL-2.0-or-later
"""The shell, its panel clock, the time zone bridge and System Settings together in a headless session.

Run by desktop/time-zone-ui-test. A stand-in answers for systemd-timedated on
the session's private bus and moves a stand-in for /etc/localtime, the way
timedated moves the real one. No system's time zone is read or changed.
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
from zoneinfo import ZoneInfo

sys.path.insert(0, str(Path(__file__).resolve().parent))
if __name__ != '__main__':
    raise unittest.SkipTest('a scripted session, run by desktop/time-zone-ui-test')
import testenv
testenv.isolate(integration=True)

import gi
gi.require_version('Gtk', '3.0')
from gi.repository import Gtk

from test_time_zone import DENIED, StandIn

OUT = Path(sys.argv[1])
folder = Path(os.environ['XDG_RUNTIME_DIR'], 'zone')
folder.mkdir()
os.environ['LUMEN_LOCALTIME'] = str(folder / 'localtime')
os.environ.pop('TZ', None)
timedated = StandIn(os.environ['DBUS_SESSION_BUS_ADDRESS'], folder / 'localtime', 'America/Chicago')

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
    assert done is None, f'Timed out waiting for {what}: {settings.time_zone_state()} {timedated.calls}'


def keys(*args):
    subprocess.run(['wtype', *args], check=True)
    pump(0.4)


def shot(name):
    pump(0.6)
    subprocess.run(['grim', '-o', 'HEADLESS-1', str(OUT / f'{name}.png')], check=True)


def wall(zone):
    """The time a clock in that zone shows now, as the panel words it."""
    return clock_format.format_time(datetime.now(ZoneInfo(zone)).replace(tzinfo=None))


# Every clock the panel is given, as it is given.
drawn = []
words = clock_format.format_panel_clock


def record(moment, **kw):
    full, short = words(moment, **kw)
    drawn.append(short)
    return full, short


def panel_shows(zone):
    """The panel's latest clock is that zone's. The minute may turn while looking."""
    return bool(drawn) and drawn[-1] == wall(zone) == clock_format.format_time(datetime.now())


def choose(town):
    """By keyboard, as a person does: find the row, open the sheet, search, choose, confirm."""
    keys('-M', 'ctrl', '-k', 'f', '-m', 'ctrl')
    keys('-M', 'ctrl', '-k', 'a', '-m', 'ctrl')
    keys('-d', '25', 'time zone')
    keys('-k', 'Return')
    keys('-k', 'space')
    keys('-d', '25', town)
    keys('-k', 'Return')
    shot(f'session-{town.replace(" ", "-")}')
    keys('-k', 'Return')


with patch.object(shell, 'choose_startup_app', return_value=None), \
        patch.object(clock_format, 'format_panel_clock', record):
    desktop = shell.Desktop()
    settings = desktop.settings
    panel = desktop.layers.panel
    followed = {name: 0 for name in ('clock_popover', 'widgets')}
    for name in followed:
        part = getattr(desktop, name)
        original = part.on_time_zone_changed

        def count(name=name, original=original):
            followed[name] += 1
            return original()
        part.on_time_zone_changed = count

    try:
        # From sign-in the session keeps the stand-in's zone, and may change it.
        assert settings.time_zone.enabled and settings.time_zone.zone() == 'America/Chicago'
        pump(5, lambda: panel_shows('America/Chicago'), 'the panel clock in Central Time')
        assert time.strftime('%Z') in ('CST', 'CDT'), time.strftime('%Z')
        settings.show('desktop')
        pump(10, lambda: settings.channel is not None, 'System Settings to open')
        pump(1)
        shot('session-before')

        # Denver: the system is asked once, interactively, and everything showing time follows.
        choose('denver')
        pump(10, lambda: settings.time_zone_result == 'changed' and not settings.time_zone_busy, 'the change')
        assert timedated.calls == [('America/Denver', True)], timedated.calls
        assert settings.time_zone.zone() == 'America/Denver' and os.environ['TZ'] == 'America/Denver'
        assert time.strftime('%Z') in ('MST', 'MDT'), time.strftime('%Z')
        pump(5, lambda: panel_shows('America/Denver'), 'the panel clock in Mountain Time')
        assert followed == dict(clock_popover=1, widgets=1), followed
        # An app opened from now on starts in the new zone.
        started = subprocess.run(['date', '+%Z'], capture_output=True, text=True, check=True).stdout.strip()
        assert started in ('MST', 'MDT'), started
        assert settings.time_zone_state()['timeZone'] == dict(
            zone='America/Denver', editable=True, reason='', busy=False, result='changed')
        shot('session-changed')

        # The password prompt is dismissed: nothing changes anywhere, and the page says so.
        timedated.answer = DENIED
        choose('new york')
        pump(10, lambda: settings.time_zone_result == 'denied' and not settings.time_zone_busy, 'the refusal')
        assert timedated.calls[1:] == [('America/New_York', True)], timedated.calls
        assert settings.time_zone.zone() == 'America/Denver' and os.environ['TZ'] == 'America/Denver'
        assert time.strftime('%Z') in ('MST', 'MDT') and followed == dict(clock_popover=1, widgets=1), followed
        pump(1)
        assert panel_shows('America/Denver')
        shot('session-refused')

        # Changed elsewhere, as timedatectl would: the session follows, and the refusal is forgotten.
        timedated.link('Europe/Berlin')
        pump(5, lambda: settings.time_zone_follower.zone == 'Europe/Berlin', 'the change made elsewhere')
        assert time.strftime('%Z') in ('CET', 'CEST') and followed == dict(clock_popover=2, widgets=2), followed
        pump(5, lambda: panel_shows('Europe/Berlin'), 'the panel clock in Berlin')
        assert settings.time_zone_state()['timeZone'] == dict(
            zone='Europe/Berlin', editable=True, reason='', busy=False, result='')
        assert len(timedated.calls) == 2
        shot('session-elsewhere')
        print('Verified the shell, panel clock, time zone bridge and System Settings together')
    finally:
        if settings.process and settings.process.poll() is None:
            settings.process.terminate()
        settings.time_zone_follower.stop()
        settings.printer_service.shutdown()
        settings.bluetooth_service.shutdown()
        timedated.stop()
        if desktop.layers:
            desktop.layers.stop()
