# SPDX-License-Identifier: GPL-2.0-or-later
"""Drive System Settings -> Users -> Take a Photo through its state socket, the keyboard and AT-SPI.

No camera is opened: the camera is a drawn picture, or one that gives no picture.
No screen is locked: the lock is the file a locked session keeps, in the test's
own runtime folder.
"""
from __future__ import annotations

import base64
import glob
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
if __name__ != '__main__':
    raise unittest.SkipTest('a scripted session, run by desktop/users-photo-ui-test')
import testenv
testenv.isolate(integration=True)

from settings_ui_driver import OUT, Atspi, Driver, appearance, page
from gi.repository import GLib

USERS = 11
RUNTIME = os.environ['XDG_RUNTIME_DIR']
SHEET = 'Take a Photo'
BUTTON = 'Take a Photo…'
STARTING = 'Starting the camera…'
LIVE = 'The camera is on'
SILENT = 'No picture is arriving from the camera. If another app is using it, close that app.'
STILL = 'The photo you took'
OFF = 'The camera is off. It turns off when this window can’t be seen or hasn’t been used for a few minutes.'
# A camera left on turns off after three minutes. The test asks for it sooner, in seconds here.
UNUSED = 2.5
TURN_ON = 'Turn On Camera'
# What a session keeps for as long as its screen is locked.
LOCKED = Path(RUNTIME, 'locked')
# What the camera sees: a drawn figure, with a red square at its left so a mirrored photo shows.
CAMERA = f'{tempfile.mkdtemp(prefix="users-camera-")}/camera.png'
subprocess.run(['convert', '-size', '640x480', 'gradient:#dbe7f5-#9db7d8',
                '-fill', '#f2c9a0', '-draw', 'circle 350,200 350,290',
                '-fill', '#3b5b92', '-draw', 'ellipse 350,480 170,150 0,360',
                '-fill', '#d9480f', '-draw', 'rectangle 120,60 180,120', f'PNG24:{CAMERA}'], check=True)


def push(d, camera=True, wait=0.4, extra=None, **kw):
    """The Users page as the shell describes it, for a made-up account."""
    profile = dict(dict(login='alex', name='Alex Rivera', email='alex@example.com', admin=True, photo='',
                        removable=False), **kw)
    chosen = dict(id='camera', name='Integrated Camera', device='/dev/video0', available=True)
    webcam = dict(devices=[chosen], selected=chosen) if camera else dict(devices=[], selected=None)
    return d.push({}, wait=wait, profile=profile, webcam=webcam, **(extra or {}))


def camera_open(d):
    """The camera has a thread of its own in the app for as long as it is open."""
    names = set()
    for task in glob.glob(f'/proc/{d.process.pid}/task/*/comm'):
        try:
            names.add(Path(task).read_text().strip())
        except OSError:
            pass
    return 'lumen-camera' in names


def photos():
    return sorted(glob.glob(f'{RUNTIME}/lumenstep-photo-*/*'))


def says(d, sentence, seconds=3.0):
    """The picture's place says this to someone who cannot see it."""
    end = time.time() + seconds
    while True:
        said = d.node('Camera').get_description()
        if said == sentence:
            return
        assert time.time() < end, (sentence, said)
        time.sleep(0.2)


def closed(d):
    """The sheet has left the window. It takes a moment to go."""
    for _ in range(20):
        try:
            if SHEET not in d.names():
                return True
        except GLib.GError:
            # One of its parts went while the names were being read.
            pass
        time.sleep(0.1)
    return False


def open_sheet(d):
    d.goto('take a photo')
    d.focused(BUTTON)
    assert d.press('space') == []
    assert SHEET in d.names()
    d.focused('Take Photo')


def pixel(path, x, y):
    spot = f'p{{{x},{y}}}'
    found = subprocess.run(['convert', path, '-format', ' '.join(f'%[fx:int(255*{spot}.{c})]' for c in 'rgb'),
                            'info:'], check=True, capture_output=True, text=True).stdout
    return tuple(int(value) for value in found.split())


def check_page(d):
    push(d, extra=dict(page=USERS))
    assert page() == 'Users', page()
    pictures = ['Choose Picture…', BUTTON, 'Remove Picture']
    assert [name for name in d.names() if name in pictures] == pictures, d.names()
    assert d.enabled(BUTTON) and not camera_open(d)
    d.shot('page-light')
    # A computer with no camera is not offered a photo, and one that gains a camera is.
    push(d, camera=False)
    assert BUTTON not in d.names() and 'Choose Picture…' in d.names(), d.names()
    d.shot('page-no-camera')
    push(d)
    assert BUTTON in d.names()
    # While the account is being saved, no second change is started.
    push(d, busy=True, status='Saving…')
    assert not d.enabled(BUTTON)
    push(d)
    # Bundled profile illustrations appear inline and send the chosen picture path by keyboard.
    names = d.names()
    assert 'Save' not in names, names
    for avatar in ('Paper lantern', 'Luna moth', 'Dusk fox', 'Tea bowl'):
        assert avatar in names, (avatar, names)
    d.goto('take a photo')
    d.key('Tab')  # Remove Picture is disabled with no photo, so 1 Tab lands on Profile illustrations
    sent = d.press('Right', 'Right', 'Right', 'Return')
    assert len(sent) == 1 and sent[0][0] == 'user.photo' and sent[0][1].endswith('/fox.png'), sent
    # Full name and Email auto-save when edited and blurred without per-row Save buttons.
    d.goto('full name')
    d.key('ctrl+a')
    d.type('Alex Morgan')
    sent = d.press('Tab')
    assert ['user.name', 'Alex Morgan'] in sent, sent
    push(d)
    print('offered beside Choose Picture, only with a camera, plus bundled avatar gallery and auto-save')


def check_search(d):
    for query in ('take a photo', 'camera', 'avatar'):
        d.key('ctrl+f', 'ctrl+a')
        d.type(query)
        assert 'Take a photo, Users' in d.names(), (query, d.names())
    d.key('ctrl+a')
    d.type('take a photo')
    d.key('Return')
    assert page() == 'Users'
    d.focused(BUTTON)
    print('found by take a photo, camera and avatar')


def check_take(d):
    open_sheet(d)
    # The camera is open now and not before, and the place of the picture says so.
    assert camera_open(d)
    says(d, LIVE)
    names = d.names()
    assert 'Retake' not in names and 'Use Photo' not in names and 'Cancel' in names, names
    d.shot('sheet-live')
    assert not d.messages(0.1) and not photos()
    # Tab stays in the sheet.
    for stop in ('Cancel', 'Take Photo'):
        d.key('Tab')
        d.focused(stop)
    # Return takes the photo. The camera closes at once and the verb becomes Use Photo.
    assert d.press('Return') == []
    assert not camera_open(d), 'The camera stayed open after the photo'
    says(d, STILL)
    d.focused('Use Photo')
    assert 'Take Photo' not in d.names() and not photos()
    d.shot('sheet-photo')
    for stop in ('Retake', 'Cancel', 'Use Photo'):
        d.key('Tab')
        d.focused(stop)
    # Retake opens the camera again, and Space on the button takes the photo too.
    d.key('Tab')
    assert d.press('space') == []
    assert camera_open(d)
    d.focused('Take Photo')
    says(d, LIVE)
    assert 'Retake' not in d.names()
    assert d.press('space') == []
    d.focused('Use Photo')
    assert not camera_open(d)
    # Use Photo sends the photo the way a chosen file goes.
    sent = d.press('Return')
    assert len(sent) == 1 and sent[0][0] == 'user.photo', sent
    taken = sent[0][1]
    assert [taken] == photos(), (taken, photos())
    assert os.stat(taken).st_mode & 0o777 == 0o600 and os.stat(os.path.dirname(taken)).st_mode & 0o777 == 0o700
    # It is the square in the middle of what the camera saw, as a mirror shows it.
    size = subprocess.run(['identify', '-format', '%m %w %h', taken], check=True, capture_output=True, text=True).stdout
    assert size == 'PNG 480 480', size
    red, green, blue = pixel(taken, 410, 90)
    assert red > 180 and blue < 80, f'The photo is not mirrored: {red} {green} {blue}'
    assert pixel(taken, 70, 90)[2] > 180, 'The photo is not mirrored'
    assert closed(d)
    d.focused(BUTTON)
    # The file stays while the account is being saved and goes once it has been.
    push(d, busy=True, status='Saving…')
    assert photos() == [taken]
    push(d, photo=base64.b64encode(Path(taken).read_bytes()).decode(), removable=True, status='Profile updated.')
    assert not photos(), 'The photo was left behind after the account had it'
    d.shot('page-photo-saved')
    print('take, retake and use by keyboard, mirrored, and nothing left behind')


def check_cancel(d):
    open_sheet(d)
    assert d.press('Escape') == [] and closed(d)
    assert not camera_open(d), 'Escape left the camera open'
    d.focused(BUTTON)
    # A photo taken and then given up is not kept anywhere.
    assert d.press('space') == []
    says(d, LIVE)
    assert d.press('Return') == []
    d.focused('Use Photo')
    assert d.press('Escape') == [] and closed(d)
    assert not photos() and not camera_open(d)
    # Close cancels the sheet and keeps the window. Cancel is one Tab from the verb.
    assert d.press('space') == [] and SHEET in d.names()
    assert d.press('ctrl+w') == [] and closed(d)
    assert page() == 'Users' and not camera_open(d)
    assert d.press('space') == [] and SHEET in d.names()
    d.key('Tab')
    d.focused('Cancel')
    assert d.press('space') == [] and closed(d)
    assert not camera_open(d) and not photos()
    d.focused(BUTTON)
    print('Escape, Close and Cancel change nothing and close the camera')


def lock(d):
    """Lock and unlock, as far as an app can tell. The camera closes, and unlocking does not open it."""
    LOCKED.touch()
    try:
        says(d, OFF)
        assert not camera_open(d), 'The camera stayed open on a locked screen'
    finally:
        LOCKED.unlink()
    time.sleep(1)
    assert not camera_open(d), 'Unlocking opened the camera'
    says(d, OFF)


def check_unseen(d):
    """A camera nobody can see is closed, and opens again only because the person asks."""
    open_sheet(d)
    says(d, LIVE)
    lock(d)
    # The sheet stays. Its verb turns the camera on, and keeps the keyboard.
    names = d.names()
    assert SHEET in names and TURN_ON in names and 'Cancel' in names, names
    assert 'Take Photo' not in names and 'Retake' not in names and 'Use Photo' not in names, names
    d.focused(TURN_ON)
    d.shot('sheet-camera-off')
    for stop in ('Cancel', TURN_ON):
        d.key('Tab')
        d.focused(stop)
    assert not d.messages(0.1) and not photos()
    # Return turns it on and takes nothing. The verb takes the photo again.
    assert d.press('Return') == []
    assert camera_open(d)
    says(d, LIVE)
    d.focused('Take Photo')
    assert TURN_ON not in d.names()
    # A photo is not a camera: it stays through a lock.
    assert d.press('Return') == []
    says(d, STILL)
    LOCKED.touch()
    time.sleep(0.6)
    LOCKED.unlink()
    says(d, STILL)
    d.focused('Use Photo')
    # Retake, a lock, then Space and a click on the button, which turn the camera on too.
    d.key('Tab')
    d.focused('Retake')
    assert d.press('space') == []
    says(d, LIVE)
    lock(d)
    d.focused(TURN_ON)
    assert d.press('space') == []
    says(d, LIVE)
    lock(d)
    box = d.node(TURN_ON).get_extents(Atspi.CoordType.SCREEN)
    d.xdo('mousemove', str(box.x + box.width // 2), str(box.y + box.height // 2), 'sleep', '.3', 'click', '1')
    says(d, LIVE)
    d.xdo('mousemove', '5', '5')
    # Cancel still leaves everything as it was.
    lock(d)
    assert d.press('Escape') == [] and closed(d)
    assert not camera_open(d) and not photos()
    d.focused(BUTTON)
    print('a locked screen closes the camera, and only Turn On Camera opens it again')


def check_left_on(d):
    """A camera left on in a window nobody uses turns itself off, and opens again only because the person asks."""
    push(d, extra=dict(page=USERS))
    open_sheet(d)
    says(d, LIVE)
    # A key within the time keeps it on, for longer than the time: Tab goes to Cancel and back.
    for _ in range(4):
        time.sleep(UNUSED * 0.6)
        d.key('Tab')
    d.focused('Take Photo')
    assert camera_open(d), 'The camera turned off in a window that was in use'
    began = time.time()
    says(d, OFF, seconds=UNUSED + 3)
    assert time.time() - began > UNUSED * 0.6, 'The camera turned off too soon after a key'
    assert not camera_open(d), 'The camera stayed open after the sheet said it was off'
    names = d.names()
    assert SHEET in names and TURN_ON in names and 'Take Photo' not in names, names
    d.focused(TURN_ON)
    assert not d.messages(0.1) and not photos()
    d.shot('sheet-left-on')
    appearance('dark')
    time.sleep(0.8)
    d.shot('sheet-left-on-dark')
    appearance('light')
    time.sleep(0.8)
    # Return turns it on and takes nothing, and the time starts again.
    assert d.press('Return') == []
    says(d, LIVE)
    time.sleep(UNUSED * 0.6)
    assert camera_open(d), 'The time did not start again when the camera was turned on'
    # A photo is not a camera: nothing takes it away, however long it is looked at.
    assert d.press('Return') == []
    says(d, STILL)
    time.sleep(UNUSED + 1)
    says(d, STILL)
    d.focused('Use Photo')
    assert d.press('Escape') == [] and closed(d)
    assert not camera_open(d) and not photos()
    print('a camera left on turns itself off, and only Turn On Camera opens it again')


def check_pointer(d):
    """The same by pointer, aimed through each control's reported position."""
    def click(name):
        d.messages(0.1)
        box = d.node(name).get_extents(Atspi.CoordType.SCREEN)
        assert box.width > 0 and box.height > 0, (name, box.x, box.y, box.width, box.height)
        d.xdo('mousemove', str(box.x + box.width // 2), str(box.y + box.height // 2), 'sleep', '.3', 'click', '1')
        d.last = d.messages()
        return d.last

    # With no window manager, the first clicks only activate the app and its window.
    for _ in range(2):
        click('Manage your local account on this computer')
    assert click(BUTTON) == [] and SHEET in d.names()
    says(d, LIVE)
    assert click('Take Photo') == []
    says(d, STILL)
    assert click('Retake') == []
    says(d, LIVE)
    assert click('Take Photo') == []
    assert click('Cancel') == [] and closed(d)
    assert not photos() and not camera_open(d)
    assert click(BUTTON) == []
    says(d, LIVE)
    assert click('Take Photo') == []
    sent = click('Use Photo')
    assert len(sent) == 1 and sent[0][0] == 'user.photo', sent
    assert closed(d)
    # The account is saved, as the shell would report it, and the photo's file goes.
    push(d, busy=True, status='Saving…')
    push(d, removable=True, status='Profile updated.')
    assert not photos()
    # The same button through assistive technology.
    assert Atspi.Action.do_action(d.node(BUTTON), 0)
    time.sleep(0.4)
    assert SHEET in d.names()
    d.key('Escape')
    assert closed(d)
    d.xdo('mousemove', '5', '5')
    print('pointer and assistive action')


def inside(d, name):
    """A control lies within the window, so nothing a person needs is cut off."""
    box = d.node(name).get_extents(Atspi.CoordType.WINDOW)
    width, height = (int(value) for value in d.xdo('getwindowgeometry', '--shell', d.window).split('\n')[3:5]
                     for value in [value.split('=')[1]])
    assert box.x >= 0 and box.y >= 0 and box.x + box.width <= width and box.y + box.height <= height, (
        name, box.x, box.y, box.width, box.height, width, height)
    return box


def check_sizes(d):
    appearance('dark')
    push(d)
    d.shot('page-dark')
    open_sheet(d)
    says(d, LIVE)
    d.shot('sheet-live-dark')
    # At 320 units the sheet keeps its picture, square, and its actions.
    d.resize(320, 560)
    for name in (SHEET, 'Cancel', 'Take Photo'):
        inside(d, name)
    box = inside(d, 'Camera')
    assert box.width == box.height and box.width >= 160, (box.width, box.height)
    d.shot('sheet-live-dark-320')
    # The camera off, at the same size: the sentence fits the picture's place and the verb fits the window.
    lock(d)
    for name in (SHEET, 'Camera', 'Cancel', TURN_ON):
        inside(d, name)
    d.shot('sheet-camera-off-dark-320')
    assert d.press('Return') == []
    says(d, LIVE)
    assert d.press('Return') == []
    for name in ('Camera', 'Retake', 'Cancel', 'Use Photo'):
        inside(d, name)
    d.shot('sheet-photo-dark-320')
    appearance('light')
    d.shot('sheet-photo-320')
    assert d.press('Escape') == [] and closed(d)
    d.focused(BUTTON)
    d.shot('page-320')
    # Larger text reaches the page, the sheet's words and its actions. The page is drawn again when it is opened.
    push(d, extra=dict(font_size=22, page=USERS))
    d.shot('page-320-large-text')
    d.resize(900, 1240)
    open_sheet(d)
    for name in (SHEET, 'Camera', 'Cancel', 'Take Photo'):
        inside(d, name)
    says(d, LIVE)
    d.shot('sheet-large-text')
    differing = subprocess.run(['compare', '-metric', 'AE', f'{OUT}/sheet-live.png', f'{OUT}/sheet-large-text.png',
                                'null:'], capture_output=True, text=True).stderr.split()[0]
    assert float(differing) > 0, 'Larger text did not reach the sheet'
    d.key('Escape')
    assert closed(d)
    push(d, extra=dict(page=USERS))
    print('dark, 320 units and large text')


if __name__ == '__main__':
    appearance('light')
    d = Driver(LUMEN_CAMERA_SOURCE=CAMERA)
    try:
        for check in (check_page, check_search, check_take, check_cancel, check_pointer, check_unseen, check_sizes):
            check(d)
    except AssertionError:
        print('last messages:', d.last)
        d.shot('failure')
        raise
    finally:
        d.close()

    d = Driver(LUMEN_CAMERA_SOURCE=CAMERA, LUMEN_CAMERA_UNUSED=str(int(UNUSED * 1000)))
    try:
        check_left_on(d)
    except AssertionError:
        print('last messages:', d.last)
        d.shot('failure')
        raise
    finally:
        d.close()

    # A camera that gives no picture: the sheet says so, there is nothing to take and the way back works.
    d = Driver(LUMEN_CAMERA_SOURCE='none')
    try:
        push(d, extra=dict(page=USERS))
        open_sheet(d)
        says(d, STARTING)
        assert d.press('Return') == [] and 'Use Photo' not in d.names()
        says(d, SILENT, seconds=8)
        d.shot('sheet-no-picture')
        assert d.press('Return') == [] and 'Use Photo' not in d.names() and SHEET in d.names()
        assert d.press('Escape') == [] and closed(d)
        assert not camera_open(d)
        d.focused(BUTTON)
    except AssertionError:
        d.shot('failure')
        raise
    finally:
        d.close()
    print('a camera that gives no picture')

    # Reduced motion: the sheet is in place at once, the photo holds still, and the app leaves cleanly with it open.
    d = Driver(LUMEN_REDUCED_MOTION='YES', LUMEN_CAMERA_SOURCE=CAMERA)
    try:
        push(d, extra=dict(page=USERS))
        open_sheet(d)
        says(d, LIVE)
        assert d.press('Return') == []
        d.shot('sheet-still')
        d.shot('sheet-still-again')
        same = subprocess.run(['compare', '-metric', 'AE', f'{OUT}/sheet-still.png', f'{OUT}/sheet-still-again.png', 'null:'],
                              capture_output=True, text=True).stderr.split()[0]
        assert float(same) == 0, f'{same} pixels moved under reduced motion'
        Path(OUT, 'sheet-still-again.png').unlink()
        # Leaving with the camera open closes it with the app.
        d.key('Tab')
        d.key('space')
        says(d, LIVE)
        assert camera_open(d)
    finally:
        d.close()
    assert d.process.returncode in (0, -15), d.process.returncode
    assert not photos()
    print('reduced motion and leaving with the camera open')
    print('Verified System Settings -> Users -> Take a Photo')
