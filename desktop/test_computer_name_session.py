# SPDX-License-Identifier: GPL-2.0-or-later
"""The shell, the computer name bridge and System Settings together in a headless session.

Run by desktop/computer-name-ui-test. A stand-in answers for systemd-hostnamed
on the session's private bus and writes a stand-in for /etc/hostname, the way
hostnamed writes the real one. No computer's name is changed.
"""
from __future__ import annotations

import os
from pathlib import Path
import subprocess
import sys
import time
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
if __name__ != '__main__':
    raise unittest.SkipTest('a scripted session, run by desktop/computer-name-ui-test')
import testenv
testenv.isolate(integration=True)

import gi
gi.require_version('Gtk', '3.0')
from gi.repository import Gtk

from test_computer_name import DENIED, StandIn

OUT = Path(sys.argv[1])
folder = Path(os.environ['XDG_RUNTIME_DIR'], 'name')
folder.mkdir()
os.environ['LUMEN_HOSTNAME'] = str(folder / 'hostname')
hostnamed = StandIn(os.environ['DBUS_SESSION_BUS_ADDRESS'], folder / 'hostname', 'maya-laptop')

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
    assert done is None, f'Timed out waiting for {what}: {settings.computer_name_state()} {hostnamed.calls}'


def keys(*args):
    subprocess.run(['wtype', *args], check=True)
    pump(0.4)


def control(letter):
    """Control held, the letter, Control let go, with time for each to arrive in turn."""
    keys('-M', 'ctrl', '-s', '150', '-k', letter, '-s', '150', '-m', 'ctrl')


def shot(name):
    pump(0.6)
    subprocess.run(['grim', '-o', 'HEADLESS-1', str(OUT / f'{name}.png')], check=True)


def rename(name):
    """By keyboard, as a person does: find the row, open the sheet, type over the name, confirm."""
    control('f')
    control('a')
    keys('-d', '25', 'hostname')
    keys('-k', 'Return')
    keys('-k', 'space')
    control('a')
    keys('-d', '25', name)
    shot(f'session-{name.strip().lower()}')
    keys('-k', 'Return')


def state():
    return settings.computer_name_state()['computerName']


with patch.object(shell, 'choose_startup_app', return_value=None):
    desktop = shell.Desktop()
    settings = desktop.settings
    reads = []
    refresh = settings.refresh_system_info
    settings.refresh_system_info = lambda: (reads.append(state()['name']), refresh())[1]

    try:
        # From sign-in the session reads the stand-in's name, and may change it.
        assert settings.computer_name.enabled and state() == dict(
            name='maya-laptop', editable=True, reason='', busy=False, result=''), state()
        settings.show('about')
        pump(10, lambda: settings.channel is not None, 'System Settings to open')
        pump(2)
        reads.clear()
        shot('session-before')

        # A new name, typed with a capital: the system is asked once, interactively, for the name as it is kept.
        rename('Z16')
        pump(10, lambda: settings.computer_name_result == 'changed' and not settings.computer_name_busy, 'the change')
        assert hostnamed.calls == [('z16', True)], hostnamed.calls
        assert (folder / 'hostname').read_text() == 'z16\n'
        assert state() == dict(name='z16', editable=True, reason='', busy=False, result='changed'), state()
        # About read the computer again, with the new name in effect.
        assert reads[-1] == 'z16', reads
        shot('session-changed')

        # The password prompt is dismissed: nothing changes, and the page says so.
        hostnamed.answer = DENIED
        rename('noor-desktop')
        pump(10, lambda: settings.computer_name_result == 'denied' and not settings.computer_name_busy, 'the refusal')
        assert hostnamed.calls[1:] == [('noor-desktop', True)], hostnamed.calls
        assert (folder / 'hostname').read_text() == 'z16\n'
        assert state() == dict(name='z16', editable=True, reason='', busy=False, result='denied'), state()
        shot('session-refused')

        # A name no computer could have never leaves Settings.
        rename('my laptop')
        pump(1)
        assert len(hostnamed.calls) == 2 and state()['name'] == 'z16', (hostnamed.calls, state())
        shot('session-refused-name')
        keys('-k', 'Escape')

        # Renamed elsewhere, as hostnamectl would: the page is told the name in effect the next time it asks.
        hostnamed.write('renamed-elsewhere')
        control('f')
        control('a')
        keys('-d', '25', 'refresh system')
        keys('-k', 'Return')
        keys('-k', 'space')
        pump(5, lambda: reads[-1] == 'renamed-elsewhere', 'About to read the computer again')
        assert state() == dict(name='renamed-elsewhere', editable=True, reason='', busy=False, result=''), state()
        assert len(hostnamed.calls) == 2
        shot('session-elsewhere')
        print('Verified the shell, computer name bridge and System Settings together')
    finally:
        if settings.process and settings.process.poll() is None:
            settings.process.terminate()
        settings.time_zone_follower.stop()
        settings.printer_service.shutdown()
        settings.bluetooth_service.shutdown()
        hostnamed.stop()
        if desktop.layers:
            desktop.layers.stop()
