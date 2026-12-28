# SPDX-License-Identifier: GPL-2.0-or-later
"""Drive Welcome by keyboard against a stand-in helper and capture every page.

Nothing here can change an account: the helper is welcome/app/test/fake-helper.
No camera is opened either: the camera is a drawn picture, or one that gives
no picture. No screen is locked: the lock is the file a locked session keeps,
in the test's own runtime folder. Run through welcome/app/ui-test.
"""
import glob
import json
import os
import subprocess
import sys
import tempfile
import time

APP, THEME, OUT, FAKES = sys.argv[1:5]
ONLY = sys.argv[5:]
RUNTIME = os.environ['XDG_RUNTIME_DIR']
PICTURES = f'{APP}/Resources/Pictures'
# With no panel to hand them to, the app's menus take this much off the top of its window.
MENU = 20
# What the camera sees in these tests: a drawn figure, with a red square at its left so a mirrored photo shows.
CAMERA = f'{tempfile.mkdtemp(prefix="welcome-camera-")}/camera.png'
# What a session keeps for as long as its screen is locked.
LOCKED = f'{RUNTIME}/locked'
subprocess.run(['convert', '-size', '640x480', 'gradient:#dbe7f5-#9db7d8',
                '-fill', '#f2c9a0', '-draw', 'circle 350,200 350,290',
                '-fill', '#3b5b92', '-draw', 'ellipse 350,480 170,150 0,360',
                '-fill', '#d9480f', '-draw', 'rectangle 120,60 180,120', f'PNG24:{CAMERA}'], check=True)


class Welcome:
    def __init__(self, first='welcome', size=(960, 640), helper=None, motion=True, pick=None, state=None, source=None,
                 unused=None, text=None, **settings):
        # `state` is an earlier run's folder, for the same account opening Welcome again.
        self.state = state or tempfile.mkdtemp(prefix='welcome-state-')
        self.set(**settings)
        # Without a picture to stand in for it, the camera is one that gives no picture.
        env = dict(os.environ, LUMEN_WELCOME_HELPER=helper or f'{FAKES}/fake-helper', LW_FAKE_STATE=self.state,
                   LUMEN_CAMERA_SOURCE=source or 'none')
        if pick:
            env['LUMEN_WELCOME_PICK'] = pick
        if unused:
            # A camera left on turns off after three minutes. A test asks for it sooner, in seconds here.
            env['LUMEN_CAMERA_UNUSED'] = str(int(unused * 1000))
        if not motion:
            env['LUMEN_REDUCED_MOTION'] = '1'
        try:
            os.unlink(f'{RUNTIME}/lumenstep-welcome.page')
        except OSError:
            pass
        self.log = open(f'{self.state}/app.log', 'w')
        self.process = subprocess.Popen(
            [f'{APP}/LumenWelcome', '-GSTheme', THEME, '-GSSuppressAppIcon', 'YES',
             '-NSInterfaceStyleDefault', 'NSWindows95InterfaceStyle',
             *(['-LumenTextScale', str(text)] if text else [])], env=env, stderr=self.log, stdout=self.log)
        self.window = self.xdo('search', '--sync', '--onlyvisible', '--name', '^Welcome$').split()[0]
        self.xdo('windowmove', self.window, '40', '40', 'windowsize', self.window, str(size[0]), str(size[1]))
        self.xdo('windowfocus', self.window, 'sleep', '.5')
        self.wait(first)

    def set(self, **settings):
        for name, value in settings.items():
            with open(f'{self.state}/{name.replace("_", "-")}', 'w') as file:
                file.write(f'{value}\n')

    def xdo(self, *args):
        return subprocess.run(['xdotool', *args], check=True, capture_output=True, text=True).stdout.strip()

    def page(self):
        try:
            with open(f'{RUNTIME}/lumenstep-welcome.page') as file:
                return file.read().strip()
        except OSError:
            return ''

    def wait(self, page, seconds=10):
        end = time.time() + seconds
        while time.time() < end:
            if self.page() == page:
                # Let the page settle: the transition takes about a third of a second.
                time.sleep(.7)
                return
            if self.process.poll() is not None:
                raise AssertionError(f'The app exited while waiting for {page}:\n' + open(self.log.name).read())
            time.sleep(.05)
        raise AssertionError(f'Expected page {page}, still on {self.page()}')

    def networks(self, seconds=15):
        """Wait until the page has the networks in reach."""
        end = time.time() + seconds
        while not os.path.exists(f'{self.state}/scanned'):
            assert time.time() < end, 'The networks were not asked for'
            time.sleep(.05)
        time.sleep(.6)

    def key(self, *names, pause=.2):
        for name in names:
            self.xdo('key', '--clearmodifiers', name)
            time.sleep(pause)

    def type(self, text):
        self.xdo('type', '--delay', '25', '--clearmodifiers', text)
        time.sleep(.3)

    def go(self, page, *keys):
        """Press the keys, then expect to arrive on the page."""
        self.key(*(keys or ('Return',)))
        self.wait(page)

    def stay(self, page, *keys, settle=.8):
        """Press the keys, and expect to be on the same page afterwards."""
        self.key(*keys)
        time.sleep(settle)
        assert self.page() == page, f'Expected to stay on {page}, now on {self.page()}'

    def shot(self, name, settle=.3):
        time.sleep(settle)
        subprocess.run(['import', '-window', self.window, f'{OUT}/{name}.png'], check=True)

    def calls(self, action=None):
        """What the helper was asked, in order. `online`, `accounts` and the network's status and scan only look."""
        try:
            with open(f'{self.state}/calls') as file:
                calls = file.read().splitlines()
        except OSError:
            return []
        return [call for call in calls if call.split()[0] == action] if action else calls

    def changes(self):
        return [call for call in self.calls()
                if call.split()[0] in ('picture', 'add-account', 'send', 'settings') or call == 'network join']

    def joins(self):
        return self.calls().count('network join')

    def joined(self):
        """The last request to join a network, as the helper was given it."""
        with open(f'{self.state}/join.json') as file:
            return json.load(file)

    def camera_open(self):
        """The camera has a thread of its own in the app for as long as it is open."""
        names = set()
        for task in glob.glob(f'/proc/{self.process.pid}/task/*/comm'):
            try:
                with open(task) as file:
                    names.add(file.read().strip())
            except OSError:
                pass
        return 'lumen-camera' in names

    def camera_closes(self, seconds=2):
        """The camera closes within that time."""
        end = time.time() + seconds
        while self.camera_open() and time.time() < end:
            time.sleep(.05)
        return not self.camera_open()

    def saved_picture(self):
        """The picture the helper was last given, as it was then."""
        return f'{self.state}/saved-picture'

    def sent(self):
        try:
            with open(f'{self.state}/sent') as file:
                return file.read()
        except OSError:
            return None

    def ended(self, seconds=5):
        try:
            self.process.wait(seconds)
        except subprocess.TimeoutExpired:
            raise AssertionError(f'The app did not close. It is on {self.page()}')
        self.close()

    def close(self):
        if self.process.poll() is None:
            self.xdo('key', '--clearmodifiers', 'ctrl+w')
            try:
                self.process.wait(5)
            except subprocess.TimeoutExpired:
                self.process.kill()
                self.process.wait()
                raise AssertionError('The app did not exit when its window closed')
        self.log.close()
        log = open(self.log.name).read()
        if any(word in log.lower() for word in ('exception', 'unrecognized selector', 'assertion')):
            raise AssertionError('The app logged a problem:\n' + log)


def appearance(mode):
    with open(f'{RUNTIME}/lumen-appearance', 'w') as file:
        file.write(f'{mode} 4263EB 0\n')
    time.sleep(.3)


def skip_everything():
    """Return on every page: nothing is changed, and the last page says where each step lives."""
    appearance('light')
    app = Welcome(delay=.3)
    app.shot('01-welcome')
    app.go('picture')
    app.shot('02-picture')
    app.go('accounts')
    app.shot('03-accounts')
    app.go('assistant')
    app.shot('04-assistant')
    app.go('report')
    app.shot('05-report')
    app.go('way')
    app.shot('06-way')
    app.go('done')
    app.shot('07-done-skipped')
    assert app.calls('seen') == ['seen'], app.calls()
    assert not app.changes(), app.changes()
    app.key('Return')
    app.ended()


def do_everything():
    """Choose a picture, add an account, set up the assistant and send the report, by keyboard alone."""
    appearance('light')
    app = Welcome(add_delay=1.5)
    app.go('picture')
    # The arrows move the choice across the pictures: the initial, the lantern, the moth, the cat.
    app.key('Right', 'Right', 'Right')
    app.shot('10-picture-chosen')
    assert not app.changes(), 'Choosing a tile changed the picture before Continue'
    app.go('accounts')
    assert app.calls('picture') == [f'picture {PICTURES}/cat.png'], app.calls('picture')
    # Return is Skip here. The way to an account is one Tab away.
    app.key('Tab', 'space')
    app.shot('11-accounts-signing-in')
    assert app.calls('add-account') == ['add-account']
    time.sleep(1.6)
    app.shot('12-accounts-added')
    # With an account connected, Return continues. It does not open the window again.
    app.go('assistant')
    assert app.calls('add-account') == ['add-account']
    app.key('Down')
    app.shot('13-assistant-yes')
    app.go('report')
    assert app.calls('settings') == ['settings ai'], app.calls('settings')
    assert app.sent() is None
    app.key('Down')
    app.shot('14-report-send')
    app.go('way')
    app.go('done')
    # What was sent is what the page showed, to the letter.
    assert app.sent().startswith('LumenStep hardware report 2\n\nComputer: Northwind Aurora 14\n'), app.sent()
    assert app.sent().endswith('Kernel: 6.12.122+deb13-amd64\n')
    app.shot('15-done-everything')
    app.key('Return')
    app.ended()

    # Opened again from All Apps: the report that was sent is not asked for a second time.
    again = Welcome(state=app.state)
    again.go('picture')
    again.go('accounts')
    again.go('assistant')
    again.go('way')
    again.go('done')
    again.shot('16-done-report-already-sent')
    assert again.calls('send') == ['send'], again.calls('send')
    again.key('Return')
    again.ended()


def pictures():
    """A file of the person's own, the way back to the initial, and a picture that cannot be saved."""
    appearance('light')
    app = Welcome(pick=f'{PICTURES}/owl.png')
    app.go('picture')
    app.key('Tab', 'space')
    app.shot('20-picture-file')
    app.go('accounts')
    assert app.calls('picture') == [f'picture {PICTURES}/owl.png'], app.calls('picture')
    # Back keeps the choice, and continuing again saves nothing twice.
    app.go('picture', 'Escape')
    app.go('accounts')
    assert len(app.calls('picture')) == 1
    # The initial is the tile after the chosen file. Choosing it takes the picture away.
    app.go('picture', 'Escape')
    app.key('Right')
    app.go('accounts')
    assert app.calls('picture')[-1] == 'picture --remove', app.calls('picture')
    # A picture the system refuses: the page says so, puts the choice back and lets Continue move on.
    app.go('picture', 'Escape')
    app.set(picture='refused')
    app.key('Down')
    app.stay('picture', 'Return', settle=1.2)
    app.shot('21-picture-refused')
    app.go('accounts')
    assert len(app.calls('picture')) == 3, app.calls('picture')
    app.close()

    # A file that is not a picture never reaches the helper.
    app = Welcome(pick=f'{FAKES}/fake-helper')
    app.go('picture')
    app.key('Tab', 'space')
    app.shot('22-picture-not-a-picture')
    app.go('accounts', 'Return')
    assert not app.changes(), app.changes()
    app.close()

    # A pointer chooses with one click and continues with two.
    app = Welcome()
    app.go('picture')
    app.xdo('mousemove', '--window', app.window, '656', '106', 'click', '1')
    time.sleep(.4)
    app.shot('23-picture-clicked')
    assert app.page() == 'picture' and not app.changes()
    app.xdo('mousemove', '--window', app.window, '756', '106', 'click', '--repeat', '2', '--delay', '80', '1')
    app.wait('accounts')
    assert app.calls('picture') == [f'picture {PICTURES}/cat.png'], app.calls('picture')
    app.close()

    # Opened again by someone who already has a picture: it is the choice, and it is left alone.
    app = Welcome(photo=f'{PICTURES}/lighthouse.png')
    app.go('picture')
    app.shot('24-picture-already-set')
    app.go('accounts')
    assert not app.changes(), app.changes()
    app.close()


def photos():
    return sorted(glob.glob(f'{RUNTIME}/lumenstep-photo-*/*'))


def pixel(path, x, y):
    spot = f'p{{{x},{y}}}'
    found = subprocess.run(['convert', path, '-format', ' '.join(f'%[fx:int(255*{spot}.{c})]' for c in 'rgb'),
                            'info:'], check=True, capture_output=True, text=True).stdout
    return tuple(int(value) for value in found.split())


def photo():
    """A photo from the camera: take, retake and use, every way back, and a camera that gives no picture."""
    appearance('light')
    # A computer with no camera is not offered a photo. After Choose a File comes Back.
    app = Welcome(camera='no', source=CAMERA)
    app.go('picture')
    app.shot('90-picture-no-camera')
    app.key('Tab', 'Tab', 'space')
    app.wait('welcome')
    app.close()

    app = Welcome(source=CAMERA)
    app.go('picture')
    app.shot('91-picture-with-camera')
    assert not app.camera_open(), 'The camera was open before anyone asked for it'
    # Take a Photo is the action after Choose a File.
    app.go('photo', 'Tab', 'Tab', 'space')
    assert app.camera_open()
    app.shot('92-photo-live', settle=.5)
    # Return takes the photo, and the camera is closed before the photo is shown.
    app.go('taken')
    assert not app.camera_open(), 'The camera stayed open after the photo'
    app.shot('93-photo-taken')
    # Retake is the button before Use Photo. It opens the camera again, and Space takes the photo too.
    app.go('photo', 'shift+Tab', 'space')
    assert app.camera_open()
    time.sleep(.5)
    app.go('taken', 'space')
    assert not photos() and not app.changes(), 'A photo was kept before Use Photo'
    # Use Photo is Return. The photo is the choice now, and nothing is saved before Continue.
    app.go('picture')
    app.shot('94-picture-photo-chosen')
    assert not app.changes(), app.changes()
    [taken] = photos()
    assert os.stat(taken).st_mode & 0o777 == 0o600 and os.stat(os.path.dirname(taken)).st_mode & 0o777 == 0o700
    app.go('accounts')
    assert app.calls('picture') == [f'picture {taken}'], app.calls('picture')
    # The photo is the square in the middle of what the camera saw, as a mirror shows it.
    size = subprocess.run(['identify', '-format', '%w %h', app.saved_picture()], check=True, capture_output=True,
                          text=True).stdout
    assert size == '480 480', size
    red, green, blue = pixel(app.saved_picture(), 410, 90)
    assert red > 180 and blue < 80, f'The photo is not mirrored: {red} {green} {blue}'
    red, green, blue = pixel(app.saved_picture(), 70, 90)
    assert blue > 180, f'The photo is not mirrored: {red} {green} {blue}'
    # Back keeps the choice and saves nothing twice. A second photo is saved in its turn.
    app.go('picture', 'Escape')
    app.go('accounts')
    assert len(app.calls('picture')) == 1
    app.go('picture', 'Escape')
    app.go('photo', 'Tab', 'Tab', 'space')
    app.go('taken')
    app.go('picture')
    app.go('accounts')
    assert len(app.calls('picture')) == 2 and app.calls('picture')[1] == f'picture {photos()[0]}', app.calls()
    assert app.calls('picture')[1] != app.calls('picture')[0] and len(photos()) == 1
    app.close()
    assert not photos(), 'A photo was left behind when Welcome closed'

    # Escape on the camera, Back on the camera and Escape on the photo all lead to the pictures as they were.
    app = Welcome(source=CAMERA)
    app.go('picture')
    app.go('photo', 'Tab', 'Tab', 'space')
    app.go('picture', 'Escape')
    assert not app.camera_open(), 'Escape left the camera open'
    app.go('photo', 'Tab', 'Tab', 'space')
    app.go('picture', 'Tab', 'space')
    assert not app.camera_open(), 'Back left the camera open'
    app.go('photo', 'Tab', 'Tab', 'space')
    app.go('taken')
    app.go('picture', 'Escape')
    app.shot('95-picture-photo-given-up')
    assert not photos() and not app.changes()
    # The picture in use is still the choice, so Continue saves nothing.
    app.go('accounts')
    assert not app.changes(), app.changes()
    # Closing the window while the camera is open closes both.
    app.go('picture', 'Escape')
    app.go('photo', 'Tab', 'Tab', 'space')
    app.key('ctrl+w')
    app.ended()
    assert not app.changes() and not photos()

    # A locked screen closes the camera, and unlocking does not open it: the page says the camera is off,
    # and its button turns it on before it takes a photo again.
    app = Welcome(source=CAMERA)
    app.go('picture')
    app.go('photo', 'Tab', 'Tab', 'space')
    assert app.camera_open()
    open(LOCKED, 'w').close()
    try:
        assert app.camera_closes(), 'The camera stayed open on a locked screen'
        assert app.page() == 'photo'
    finally:
        os.unlink(LOCKED)
    time.sleep(1)
    assert not app.camera_open(), 'Unlocking opened the camera'
    app.shot('98-photo-camera-off')
    # Return turns the camera on and takes nothing. The next Return takes the photo.
    app.stay('photo', 'Return')
    assert app.camera_open(), 'The button did not turn the camera on'
    app.shot('99-photo-on-again', settle=.5)
    app.go('taken')
    # A photo is not a camera: it stays through a lock, and is used as before.
    open(LOCKED, 'w').close()
    time.sleep(.5)
    os.unlink(LOCKED)
    app.stay('taken')
    assert not app.camera_open() and not photos()
    app.go('picture')
    assert len(photos()) == 1 and not app.changes()
    # Asked for while the screen is locked, the camera stays closed, and Space turns it on once unlocked.
    open(LOCKED, 'w').close()
    try:
        app.go('photo', 'Tab', 'Tab', 'space')
        time.sleep(.5)
        assert not app.camera_open(), 'The camera opened on a locked screen'
    finally:
        os.unlink(LOCKED)
    app.stay('photo', 'space')
    assert app.camera_open()
    # Leaving the page still closes it.
    app.go('picture', 'Escape')
    assert not app.camera_open()
    app.close()
    assert not photos()

    # A camera left on in a window nobody uses turns itself off: the page says the camera is off, and
    # its button turns it on. A key within the time keeps it on, for longer than the time.
    unused = 2.5
    app = Welcome(source=CAMERA, unused=unused)
    app.go('picture')
    app.go('photo', 'Tab', 'Tab', 'space')
    for _ in range(4):
        time.sleep(unused * .6)
        app.stay('photo', 'shift', settle=0)
    assert app.camera_open(), 'The camera turned off in a window that was in use'
    began = time.time()
    assert app.camera_closes(unused + 3), 'The camera stayed on in a window nobody used'
    assert time.time() - began > unused * .6, 'The camera turned off too soon after a key'
    assert app.page() == 'photo'
    app.shot('98a-photo-left-on')
    appearance('dark')
    app.shot('98b-photo-left-on-dark', settle=.8)
    appearance('light')
    time.sleep(.8)
    # Return turns it on and takes nothing, and the time starts again. The next Return takes the photo.
    app.stay('photo', 'Return', settle=unused * .6)
    assert app.camera_open(), 'The button did not turn the camera on, or the time did not start again'
    app.go('taken')
    # A photo is not a camera: nothing takes it away, however long it is looked at.
    time.sleep(unused + 1)
    app.stay('taken')
    assert not app.camera_open() and not photos()
    app.go('picture')
    assert len(photos()) == 1 and not app.changes()
    app.close()
    assert not photos()

    # A camera that gives no picture: the page says so, Return has nothing to take and the way back works.
    app = Welcome()
    app.go('picture')
    app.go('photo', 'Tab', 'Tab', 'space')
    app.shot('96-photo-starting')
    app.stay('photo', 'Return')
    time.sleep(3.5)
    app.shot('97-photo-no-picture')
    app.stay('photo', 'Return')
    app.go('picture', 'Escape')
    assert not app.camera_open() and not app.changes()
    app.go('accounts')
    app.close()


def accounts():
    """Offline, a window that never opens, a window closed without signing in, and accounts from before."""
    appearance('light')
    app = Welcome(online='no', add_delay=.3)
    app.go('picture')
    app.go('accounts')
    app.shot('30-accounts-offline')
    # With no connection the action is neither a Tab stop nor something a click can start.
    app.xdo('mousemove', '--window', app.window, '494', '82', 'click', '1')
    time.sleep(.5)
    assert app.page() == 'accounts' and not app.calls('add-account'), 'An account was offered with no connection'
    # The page notices the connection by itself.
    app.set(online='yes')
    time.sleep(.6)
    app.shot('31-accounts-online')
    app.set(add='none')
    app.key('Tab', 'space')
    time.sleep(1)
    app.shot('32-accounts-none-added')
    assert app.calls('add-account') == ['add-account'], app.calls()
    app.set(add='consent')
    app.key('Tab', 'space')
    time.sleep(.6)
    app.shot('33-accounts-window-problem')
    assert len(app.calls('add-account')) == 2
    # Skip is still the answer Return gives.
    app.go('assistant')
    app.close()

    # Skipping while the sign-in window is still open is allowed.
    app = Welcome(add_delay=4)
    app.go('picture')
    app.go('accounts')
    app.key('Tab', 'space')
    app.go('assistant')
    app.close()

    # Opened again with an account already connected: it is listed, and Return continues.
    app = Welcome(accounts='alex@example.com', pages='accounts')
    app.go('accounts')
    app.shot('34-accounts-already-connected')
    app.go('way')
    app.go('done')
    app.shot('35-done-nothing-new')
    assert not app.changes()
    app.close()


def internet():
    """Offline with Wi-Fi, a network comes first: joined, settled by a cable, refused or skipped. Otherwise no page."""
    appearance('light')
    app = Welcome(network='wifi', scan_delay=2)
    app.go('internet')
    app.shot('90-internet-looking', settle=0)
    time.sleep(1.8)
    app.shot('91-internet')
    # Nothing is chosen for anyone. Return with no choice asks for one, and joins nothing.
    app.stay('internet', 'Return')
    app.shot('92-internet-choose')
    app.key('Down')
    app.shot('93-internet-chosen')
    assert not app.joins(), app.calls()
    app.go('internet.password')
    app.shot('94-internet-password')
    # Too short to be a Wi-Fi password: it is not tried, and it alone is told the length.
    app.type('horse')
    app.stay('internet.password', 'Return')
    assert not app.joins(), app.calls()
    app.shot('94a-internet-password-short')
    app.key('ctrl+a')
    app.type('wrong horse')
    app.key('Return', pause=.25)
    app.shot('95-internet-connecting', settle=0)
    time.sleep(1.5)
    # A wrong password is explained beside the field, and what was typed is kept.
    assert app.page() == 'internet.password' and app.joins() == 1
    app.shot('96-internet-password-wrong')
    app.key('ctrl+a')
    app.type('correct horse')
    app.go('picture')
    assert app.joined() == {'ssid': 'Harbor House', 'password': 'correct horse'}, app.joined()
    # Back shows the network as connected, with Continue the one way forward.
    app.go('internet', 'Escape')
    time.sleep(2.6)
    app.shot('97-internet-connected')
    app.go('picture')
    assert app.joins() == 2, 'The network already joined was asked for again'
    # Online now, the accounts page offers its action, and the last page says the computer is online.
    app.go('accounts')
    app.key('Tab', 'space')
    time.sleep(1.4)
    assert app.calls('add-account') == ['add-account'], app.calls()
    for page in ('assistant', 'report', 'way', 'done'):
        app.go(page)
    app.shot('98-done-online')
    app.key('Return')
    app.ended()

    # A cable plugged in while the list is up is an answer too: Continue, with nothing chosen and nothing joined.
    app = Welcome(network='wifi', pages='internet assistant')
    app.go('internet')
    app.stay('internet', 'Return')
    app.set(network='cable')
    time.sleep(5)
    app.shot('100-internet-cable')
    app.go('assistant')
    app.go('way')
    app.go('done')
    app.shot('101-done-cable')
    assert not app.changes(), app.changes()
    app.close()

    # An account that may not join hears why in one sentence. Skip is still there, and the last page says where to connect.
    app = Welcome(network='wifi', join='refused', pages='internet accounts')
    app.go('internet')
    app.key('Down', 'Down')
    app.stay('internet', 'Return', settle=1.6)
    app.shot('102-internet-refused')
    assert app.joined() == {'ssid': 'Tidewater Café Guest'}, app.joined()
    # Skip is two Tab stops on from the list, after Back.
    app.key('Tab', 'Tab', 'space')
    app.wait('accounts')
    app.shot('103-accounts-after-skip')
    app.go('way')
    app.go('done')
    app.shot('104-done-internet-later')
    app.close()

    # A network that will not have this computer says so under the list, and another can be tried.
    app = Welcome(network='wifi', join='failed', pages='internet assistant')
    app.go('internet')
    app.key('Down', 'Down')
    app.stay('internet', 'Return', settle=1.6)
    app.shot('105-internet-failed')
    app.set(join='ok')
    app.go('assistant')
    app.close()

    # Wi-Fi, and no network in reach: the page says so. Return is Skip.
    app = Welcome(network='wifi', reach='none', pages='internet assistant')
    app.key('Return')
    app.wait('internet.none')
    app.shot('106-internet-none-in-reach')
    app.go('assistant')
    app.go('internet.none', 'Escape')
    app.go('welcome', 'Escape')
    assert not app.changes(), app.changes()
    app.close()

    # No Wi-Fi to join with: there is no page, and the accounts page says the computer is offline.
    app = Welcome(network='none')
    app.go('picture')
    app.go('accounts')
    app.shot('107-accounts-offline-no-wifi')
    assert not app.calls('network'), app.calls('network')
    app.close()

    # Online already, by a cable here: no page, and nothing is asked about networks.
    app = Welcome(network='cable')
    app.go('picture')
    app.go('welcome', 'Escape')
    assert not app.calls('network'), app.calls('network')
    app.close()

    # Online by the time the page is reached: it is left out, on the way forward and on the way back.
    app = Welcome(pages='internet picture', network='online')
    app.go('picture')
    app.go('welcome', 'Escape')
    app.go('picture')
    app.go('way')
    app.go('done')
    app.shot('108-done-no-word-of-network')
    app.close()
    # And when it was the only step, the first page turns out to be the last.
    app = Welcome(pages='internet', network='online')
    app.key('Return')
    time.sleep(1.2)
    assert app.page() == 'welcome'
    app.shot('109-welcome-nothing-left')
    app.key('Return')
    app.ended()
    assert not app.changes() and 'network scan' not in app.calls(), app.calls()


def refusals():
    """Settings that will not open and a report that will not send never trap anyone."""
    appearance('light')
    app = Welcome(settings='fail', send='fail', pages='assistant report')
    app.go('assistant')
    app.key('Down')
    app.stay('assistant', 'Return')
    app.shot('40-assistant-settings-problem')
    # The choice went back to Not now, so Return moves on without trying again.
    app.go('report')
    assert app.calls('settings') == ['settings ai'], app.calls('settings')
    app.key('Down')
    app.go('way')
    assert app.calls('send') == ['send'] and app.sent() is None
    app.go('done')
    # A report that was not sent is not thanked for. The page says it can be sent from System Settings, as if it had
    # been declined.
    app.shot('41-done-report-not-sent')
    app.close()

    # A report that could not be put together is not offered at all.
    app = Welcome(report='none', pages='assistant report')
    app.go('assistant')
    app.go('way')
    app.close()


def fewer_steps():
    """A computer that can offer less shows less, down to a greeting alone."""
    appearance('light')
    app = Welcome(pages='picture')
    app.go('picture')
    app.go('way')
    app.go('done')
    app.key('Return')
    app.ended()

    app = Welcome(pages='', name='')
    app.shot('50-welcome-nothing-to-set-up')
    assert app.calls('seen') == ['seen']
    app.key('Return')
    app.ended()

    # Without its helper Welcome still greets, and offers nothing it cannot do.
    app = Welcome(helper='/nonexistent/helper')
    app.shot('51-welcome-no-helper')
    app.key('Return')
    app.ended()

    # A helper that is slow to say who is signed in does not hold the window back for long.
    started = time.time()
    app = Welcome(delay=30)
    assert time.time() - started < 12, 'Welcome waited for a slow helper'
    app.key('Return')
    app.ended()


def ways_out():
    """Not Now, Escape and closing the window all leave everything as it was."""
    appearance('light')
    app = Welcome()
    app.key('Tab', 'space')
    app.ended()
    assert app.calls('seen') == ['seen'] and not app.changes()

    app = Welcome()
    app.go('picture')
    app.key('Right')
    # Back is Escape on every page that has one, and it saves nothing.
    app.go('welcome', 'Escape')
    app.go('picture')
    app.go('accounts')
    app.go('picture', 'Escape')
    app.key('ctrl+w')
    app.ended()
    assert app.calls('picture') == [f'picture {PICTURES}/lantern.png'], app.calls('picture')
    # The whole circle of Tab stops comes back to the pictures.
    app = Welcome()
    app.go('picture')
    app.key('Tab', 'Tab', 'Tab', 'Tab', 'Tab', 'Right')
    app.go('accounts')
    assert app.calls('picture') == [f'picture {PICTURES}/lantern.png'], app.calls('picture')
    app.close()
    # Shift+Tab walks the same circle the other way: Continue, then Back.
    app = Welcome()
    app.go('picture')
    app.key('shift+Tab', 'space')
    app.wait('accounts')
    app.go('picture', 'Escape')
    app.key('shift+Tab', 'shift+Tab', 'space')
    app.wait('welcome')
    assert not app.changes(), app.changes()
    app.close()
    # Finding your way has nothing to decide. The keyboard starts on Continue, Tab
    # and Shift+Tab walk its two actions, Escape goes back and nothing is asked of the helper.
    app = Welcome(pages='assistant')
    app.go('assistant')
    app.go('way')
    app.go('assistant', 'Escape')
    app.go('way')
    app.key('Tab', 'space')
    app.wait('assistant')
    app.go('way')
    app.key('shift+Tab', 'space')
    app.wait('assistant')
    app.go('way')
    app.key('Tab', 'Tab', 'space')
    app.wait('done')
    assert not app.changes(), app.changes()
    app.close()


def looks(name, mode, size, motion=True, text=None):
    appearance(mode)
    # A laptop that has not been online yet: the network is the first step.
    app = Welcome(size=size, motion=motion, add_delay=.6, source=CAMERA, network='wifi', text=text)
    app.shot(f'{name}-1-welcome')
    app.go('internet')
    app.networks()
    app.key('Down')
    app.shot(f'{name}-1a-internet')
    app.go('internet.password')
    app.type('correct horse')
    app.shot(f'{name}-1b-internet-password')
    app.go('picture')
    app.key('Right', 'Right')
    app.shot(f'{name}-2-picture')
    # The camera and the photo, then back with the photo given up.
    app.go('photo', 'Tab', 'Tab', 'space')
    app.shot(f'{name}-2a-photo', settle=.5)
    # The camera turned off because nobody could see it, and turned on again.
    open(LOCKED, 'w').close()
    try:
        assert app.camera_closes()
    finally:
        os.unlink(LOCKED)
    app.shot(f'{name}-2a-photo-off', settle=.5)
    app.stay('photo', 'Return')
    assert app.camera_open()
    app.go('taken')
    app.shot(f'{name}-2b-taken')
    app.go('picture', 'Escape')
    app.go('accounts')
    app.key('Tab', 'space')
    time.sleep(1.2)
    app.shot(f'{name}-3-accounts')
    app.go('assistant')
    app.shot(f'{name}-4-assistant')
    app.go('report')
    app.shot(f'{name}-5-report')
    app.go('way')
    app.shot(f'{name}-6-way')
    app.go('done')
    app.shot(f'{name}-7-done')
    app.key('Return')
    app.ended()


def dark():
    looks('60-dark', 'dark', (960, 640))


def compact():
    looks('70-compact', 'light', (360, 640))
    looks('75-compact-dark', 'dark', (360, 640))
    # The smallest the window goes, 320 × 520 under the menus this display puts in the window:
    # the four facts are still whole, above the actions.
    appearance('light')
    app = Welcome(size=(320, 520 + MENU), pages='internet assistant', network='wifi', join='refused')
    app.go('internet')
    time.sleep(.6)
    app.key('Down', 'Down')
    # The longest line the list can show under it: a join this account is refused.
    app.stay('internet', 'Return', settle=1.6)
    app.shot('77-smallest-internet-refused')
    app.key('Up')
    app.go('internet.password')
    app.shot('77-smallest-internet-password')
    app.go('internet', 'Escape')
    app.key('Tab', 'Tab', 'space')
    app.wait('assistant')
    app.go('way')
    app.shot('78-smallest-way')
    app.close()


def large_text():
    """The large text setting: every page is still walked by the same keys, and nothing is cut off."""
    looks('90-large', 'light', (960, 640), text=2)
    looks('93-large-dark', 'dark', (1200, 800), text=1.5)
    looks('96-large-compact', 'dark', (360, 640), text=2)
    appearance('light')


def reduced_motion():
    """With Reduce Motion on, every page arrives without travelling and the flow still works."""
    looks('80-reduced', 'light', (960, 640), motion=False)
    appearance('light')


SCENARIOS = [skip_everything, do_everything, pictures, photo, accounts, internet, refusals, fewer_steps, ways_out,
             dark, compact, large_text, reduced_motion]

for scenario in SCENARIOS:
    if ONLY and scenario.__name__ not in ONLY:
        continue
    print(f'--- {scenario.__name__}', flush=True)
    scenario()
print('Welcome pages passed')
