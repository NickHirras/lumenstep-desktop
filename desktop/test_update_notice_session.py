# SPDX-License-Identifier: GPL-2.0-or-later
"""The shell saying that a restart is needed to finish updating, in a headless session.

Run by desktop/update-notice-test, once for each of two sign-ins that share a
home folder. The pending restart is a file planted in the test's own folder,
and a stand-in answers for the seat service, so nothing is restarted and no
system is asked.
"""
from __future__ import annotations

import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import threading
import time
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
if __name__ != '__main__':
    raise unittest.SkipTest('a scripted session, run by desktop/update-notice-test')
import testenv
testenv.isolate(integration=True)

import gi
gi.require_version('Gtk', '3.0')
from gi.repository import Gtk

OUT, SIGN_IN = Path(sys.argv[1]), sys.argv[2]
planted = Path(os.environ['HOME']) / 'planted'
planted.mkdir(exist_ok=True)
files = dict(restart_file=planted / 'reboot-required', version_file=planted / 'version', boot='one-start')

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
    assert done is None, f'Timed out waiting for {what}: {listed()}'


def keys(*args):
    subprocess.run(['wtype', *args], check=True)
    pump(0.4)


def shot(name):
    pump(0.8)
    subprocess.run(['grim', '-o', 'HEADLESS-1', str(OUT / f'{name}.png')], check=True)


class Seat:
    """Answers the shell as login/seat.py does, and only records what was asked."""
    def __init__(self):
        self.shell, self.ours = socket.socketpair(socket.AF_UNIX, socket.SOCK_SEQPACKET)
        self.asked = []
        threading.Thread(target=self.serve, daemon=True).start()

    def serve(self):
        while True:
            try:
                request = json.loads(self.ours.recv(1024))
            except (OSError, ValueError):
                return
            self.asked.append(request)
            self.ours.send(json.dumps(dict(serial=request['serial'], shared=False, revision='nobody else')).encode())


with patch.object(shell, 'choose_startup_app', return_value=None):
    desktop = shell.Desktop()
notes, leaving, dialogs = desktop.notifications, desktop.leaving, desktop.layers.dialogs
cues = []
present = notes.present
notes.present = lambda entry, hints: cues.append(entry.summary) or present(entry, hints)


def listed():
    return [(e.section, e.name, e.summary) for e in notes.entries.values()]


try:
    pump(3)
    if SIGN_IN == 'first':
        # Nothing is pending: the session starts without a word.
        desktop.watch_updates(**files)
        pump(1)
        assert not listed() and not cues and notes.counts() == (0, 0), (listed(), cues)

        # An update that needs a restart lands while the session runs.
        files['restart_file'].touch()
        pump(8, lambda: listed(), 'the notice')
        pump(1)
        assert listed() == [('New', 'Updates', 'Restart to finish updating')], listed()
        assert cues == ['Restart to finish updating'], cues
        # Ordinary news: the dot, and no warning mark. No window, no focus taken.
        assert notes.counts() == (0, 1) and notes.history is None, notes.counts()
        entry = next(iter(notes.entries.values()))
        assert entry.actions == {'default': 'Restart…'}, entry.actions
        shot('1-cue-light')

        notes.toggle()
        shot('2-list-light')
        notes.hide()
        desktop.toggle_scheme()
        pump(1)
        notes.toggle()
        shot('3-list-dark')
        # Opened, the row says why and offers the way to do it.
        next(row for row in notes.history.rows if row.current()).expand(True)
        shot('3-open-dark')
        notes.hide()
        desktop.toggle_scheme()
        pump(1)

        # Restart… is the star menu's: the seat is asked whether it can, and
        # the same confirmation opens with Cancel in front. Nothing restarts.
        seat = Seat()
        leaving.installed, leaving.channel = True, seat.shell
        notes.toggle()
        assert notes.activate(entry, 'default') and notes.history is None
        pump(8, lambda: 'logout' in dialogs.visible, 'the confirmation')
        assert leaving.pending == 'restart', leaving.pending
        shot('4-confirmation')
        # Cancel holds the keyboard. The confirmation's keys belong to the star
        # menu's tests: where a headless seat drops the key, press Cancel as
        # the layer reports it.
        keys('-s', '120', '-k', 'Return')
        for _ in range(30):
            if by_key := 'logout' not in dialogs.visible:
                break
            pump(0.1)
        if not by_key:
            dialogs.dispatch({'name': 'logout', 'action': 'cancel'})
        pump(5, lambda: 'logout' not in dialogs.visible, 'the confirmation to close')
        assert leaving.pending is None
        # The seat was asked whether a restart is possible and never told to do
        # one. The shell also asks what the star menu may offer, in its own time.
        assert any(r['action'] == 'restart' for r in seat.asked), seat.asked
        assert not any('confirm' in r for r in seat.asked), seat.asked
        # Asked and not done: the notice is still there, read now.
        assert notes.live(entry) and listed() == [('Earlier', 'Updates', 'Restart to finish updating')], listed()
        assert notes.counts() == (0, 0) and cues == ['Restart to finish updating']
        print('Verified one notice for a pending restart and Restart… reaching the confirmation, '
              + ('cancelled from the keyboard' if by_key else 'cancelled without the keyboard'))
    else:
        # Signed in again before restarting: it is in the history, and that is all.
        assert files['restart_file'].exists(), 'the first sign-in planted the pending restart'
        desktop.watch_updates(**files)
        pump(2)
        assert listed() == [('Earlier', 'Updates', 'Restart to finish updating')], listed()
        assert not cues and notes.counts() == (0, 0) and notes.history is None, (cues, notes.counts())
        shot('5-second-sign-in')
        notes.toggle()
        next(row for row in notes.history.rows if row.current()).expand(True)
        shot('6-second-sign-in-list')
        # Dismissed, it stays away for as long as this restart is pending.
        notes.close(next(iter(notes.entries.values())))
        notes.hide()
        desktop.update_notice.shutdown()
        desktop.watch_updates(**files)
        pump(1)
        assert not listed() and not cues, (listed(), cues)
        print('Verified that a second sign-in puts the notice back without a cue, and that dismissing it lasts')
finally:
    if desktop.update_notice:
        desktop.update_notice.shutdown()
    desktop.settings.printer_service.shutdown()
    desktop.settings.bluetooth_service.shutdown()
    if desktop.layers:
        desktop.layers.stop()
