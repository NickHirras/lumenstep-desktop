# SPDX-License-Identifier: GPL-2.0-or-later
"""The shell, the compositor and System Settings together: a camera nobody can see is closed.

Run by desktop/users-photo-ui-test in a headless session. The window is
minimized the way the dock does it, sent to a workspace that is not on show,
the screen is "locked" with the file a locked session keeps, and the screen of
the test's own compositor is turned off. No camera is opened: the camera is a
drawn picture. No screen is locked: the file is made in the test's own runtime
folder. No account is read: a session that is not installed has none, so the
page is given a made-up one.
"""
from __future__ import annotations

import glob
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
if __name__ != '__main__':
    raise unittest.SkipTest('a scripted session, run by desktop/users-photo-ui-test')
import testenv
testenv.isolate(integration=True)

import gi
gi.require_version('Gtk', '3.0')
from gi.repository import Gtk

OUT = Path(sys.argv[1])
LOCKED = Path(os.environ['LUMEN_RUN'], 'locked')
# What the camera sees: a drawn figure, with a red square at its left.
CAMERA = f'{tempfile.mkdtemp(prefix="users-camera-")}/camera.png'
subprocess.run(['convert', '-size', '640x480', 'gradient:#dbe7f5-#9db7d8',
                '-fill', '#f2c9a0', '-draw', 'circle 350,200 350,290',
                '-fill', '#3b5b92', '-draw', 'ellipse 350,480 170,150 0,360',
                '-fill', '#d9480f', '-draw', 'rectangle 120,60 180,120', f'PNG24:{CAMERA}'], check=True)
# Set before the shell is loaded: it reads the cameras from here, and Settings inherits the picture.
os.environ['LUMEN_CAMERA_SOURCE'] = CAMERA
os.environ['LUMEN_MEDIA_TEST_WEBCAMS'] = json.dumps([dict(device='/dev/video-drawn', name='Integrated Camera')])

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
    assert done is None, f'Timed out waiting for {what}: {window()}'


def keys(*args):
    subprocess.run(['wtype', *args], check=True)
    pump(0.4)


def shot(name):
    pump(0.6)
    subprocess.run(['grim', '-o', 'HEADLESS-1', str(OUT / f'{name}.png')], check=True)


def camera_open():
    """The camera has a thread of its own in Settings for as long as it is open."""
    names = set()
    for task in glob.glob(f'/proc/{settings.process.pid}/task/*/comm'):
        try:
            names.add(Path(task).read_text().strip())
        except OSError:
            pass
    return 'lumen-camera' in names


def window():
    """Settings' window, as the compositor tells the dock about it."""
    return next((w for w in desktop.switcher.live_windows
                 if isinstance(w, dict) and w.get('app_id') == 'LumenSettings'), None)


def closes(what):
    pump(5, lambda: not camera_open(), f'the camera to close when {what}')


def turn_on():
    """Return on the sheet's button, which now turns the camera on."""
    keys('-k', 'Return')
    pump(5, camera_open, 'the camera to open when asked')
    pump(1)


with patch.object(shell, 'choose_startup_app', return_value=None):
    desktop = shell.Desktop()
    settings = desktop.settings
    try:
        # Outside an installed session the shell reads no account and saves none.
        settings.profile = dict(login='alex', name='Alex Rivera', email='alex@example.com', admin=True, photo='',
                                removable=False)
        settings.show('users')
        pump(10, lambda: settings.channel is not None, 'System Settings to open')
        pump(10, lambda: window() is not None, 'the dock to hear of the window')
        pump(1)
        assert not camera_open(), 'The camera was open before anyone asked for it'

        # By keyboard, as a person does: find the action, open the sheet.
        keys('-M', 'ctrl', '-k', 'f', '-m', 'ctrl')
        keys('-M', 'ctrl', '-k', 'a', '-m', 'ctrl')
        keys('-d', '25', 'take a photo')
        keys('-k', 'Return')
        keys('-k', 'space')
        pump(5, camera_open, 'the camera to open with the sheet')
        pump(1)
        shot('session-live')

        # Minimized the way the dock does it: the compositor hides the window and tells the app nothing else.
        desktop.minimize_window(window())
        pump(5, lambda: window().get('minimized'), 'the window to be minimized')
        closes('its window is minimized')
        shot('session-minimized')
        desktop.focus_window(window())
        pump(5, lambda: not window().get('minimized') and window().get('focused'), 'the window to come back')
        pump(2)
        assert not camera_open(), 'The camera opened by itself when its window came back'
        shot('session-back-camera-off')
        turn_on()
        shot('session-on-again')

        # A workspace that is not on show: a new one, as Ctrl+Super+N makes it, and back.
        assert desktop.workspaces.create(switch=True)
        pump(5, lambda: desktop.workspaces.active == 1, 'the new workspace')
        closes('its workspace is not on show')
        assert desktop.workspaces.switch(index=0)
        pump(5, lambda: desktop.workspaces.active == 0, 'the first workspace again')
        pump(2)
        assert not camera_open(), 'The camera opened by itself when its workspace came back'
        desktop.focus_window(window())
        pump(1)
        turn_on()

        # A locked screen, by the session's own mark.
        LOCKED.touch()
        try:
            closes('the screen is locked')
        finally:
            LOCKED.unlink()
        pump(2)
        assert not camera_open(), 'The camera opened by itself when the screen was unlocked'
        shot('session-unlocked-camera-off')
        turn_on()

        # A screen that is turned off without a lock, the way the session does it after a while unused.
        subprocess.run(['wlopm', '--off', 'HEADLESS-1'], check=True)
        try:
            closes('the screen is turned off')
        finally:
            subprocess.run(['wlopm', '--on', 'HEADLESS-1'], check=True)
        pump(2)
        assert not camera_open(), 'The camera opened by itself when the screen came back on'
        shot('session-screen-on-camera-off')
        turn_on()

        # A photo can still be taken, and Escape leaves everything as it was.
        keys('-k', 'Return')
        pump(3, lambda: not camera_open(), 'the photo to be taken')
        shot('session-photo')
        keys('-k', 'Escape')
        pump(1)
        assert settings.process.poll() is None, 'System Settings did not survive'
        print('Verified that a camera nobody can see is closed, and opens again only when asked')
    except AssertionError:
        shot('session-failure')
        raise
    finally:
        if settings.process and settings.process.poll() is None:
            settings.process.terminate()
        settings.time_zone_follower.stop()
        settings.printer_service.shutdown()
        settings.bluetooth_service.shutdown()
        if desktop.layers:
            desktop.layers.stop()
