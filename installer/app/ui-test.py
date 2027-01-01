# SPDX-License-Identifier: GPL-2.0-or-later
"""Drive the installer app by keyboard against stand-in helpers and capture every page.

Nothing here can reach a drive: the engine and the network helper are the
scripts in installer/app/test. Run through installer/app/ui-test.
"""
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time

APP, THEME, OUT, FAKES = sys.argv[1:5]
ONLY = sys.argv[5:]
RUNTIME = os.environ['XDG_RUNTIME_DIR']
PASSWORD = 'tide pool 42'
GB = 1000 ** 3


class Installer:
    def __init__(self, drives='windows', network='none', install='ok', size=(960, 640), app=APP, text=None, **settings):
        self.state = tempfile.mkdtemp(prefix='installer-state-')
        self.saved = f'{self.state}/details.txt'
        self.set(drives=drives, network=network, install=install, **settings)
        with open(f'{self.state}/details.log', 'w') as log:
            log.write('Sample engine log\nuser password hash [hidden]\n')
        power = f'{self.state}/power'
        with open(power, 'w') as script:
            script.write(f'#!/bin/sh\necho "$@" >{self.state}/powered\n')
        os.chmod(power, 0o755)
        env = dict(os.environ, LUMEN_INSTALLER_ENGINE=f'{FAKES}/fake-engine',
                   LUMEN_INSTALLER_NETWORK=f'{FAKES}/fake-network', LI_FAKE_STATE=self.state,
                   LUMEN_INSTALLER_UPDATE=f'{FAKES}/fake-update',
                   LUMEN_INSTALLER_SHUTDOWN=power, LUMEN_INSTALLER_DETAILS=f'{self.state}/details.log',
                   LUMEN_INSTALLER_SAVE_TO=self.saved,
                   # Whether the network has set the clock, and what LumenStep started from.
                   LUMEN_INSTALLER_SYNCED=f'{self.state}/synced', LUMEN_INSTALLER_MOUNTS=f'{self.state}/mounts')
        try:
            os.unlink(f'{RUNTIME}/lumenstep-installer.page')
        except OSError:
            pass
        self.log = open(f'{self.state}/app.log', 'w')
        self.process = subprocess.Popen(
            [f'{app}/LumenInstaller', '-GSTheme', THEME, '-GSSuppressAppIcon', 'YES',
             '-NSInterfaceStyleDefault', 'NSWindows95InterfaceStyle',
             *(['-LumenTextScale', str(text)] if text else [])], env=env, stderr=self.log, stdout=self.log)
        self.size = size
        self.find_window()
        self.wait('welcome')

    def find_window(self, seconds=60):
        """The app's window: its first, or the one it opens after an update,
        which may carry the number the first one had."""
        end = time.time() + seconds
        while True:
            found = subprocess.run(['xdotool', 'search', '--onlyvisible', '--name', '^Install LumenStep$'],
                                   capture_output=True, text=True).stdout.split()
            if found:
                break
            if time.time() > end or self.process.poll() is not None:
                raise AssertionError('The app has no window:\n' + open(self.log.name).read())
            time.sleep(.1)
        self.window = found[0]
        self.xdo('windowmove', self.window, '40', '40', 'windowsize', self.window, str(self.size[0]), str(self.size[1]))
        self.xdo('windowfocus', self.window, 'sleep', '.5')

    def set(self, **settings):
        for name, value in settings.items():
            with open(f'{self.state}/{name.replace("_", "-")}', 'w') as file:
                file.write(f'{value}\n')

    def xdo(self, *args):
        return subprocess.run(['xdotool', *args], check=True, capture_output=True, text=True).stdout.strip()

    def page(self):
        try:
            with open(f'{RUNTIME}/lumenstep-installer.page') as file:
                return file.read().strip()
        except OSError:
            return ''

    def wait(self, page, seconds=10, settle=.7):
        end = time.time() + seconds
        while time.time() < end:
            if self.page() == page:
                # Let the page settle: the transition takes about a third of a second.
                time.sleep(settle)
                return
            if self.process.poll() is not None:
                raise AssertionError(f'The app exited while waiting for {page}:\n' + open(self.log.name).read())
            time.sleep(.05)
        raise AssertionError(f'Expected page {page}, still on {self.page()}')

    def key(self, *names, pause=.2):
        for name in names:
            self.xdo('key', '--clearmodifiers', name)
            time.sleep(pause)

    def type(self, text):
        self.xdo('type', '--delay', '25', '--clearmodifiers', text)
        time.sleep(.3)

    def click_erase(self):
        """Click where the page's trailing action sits."""
        size = dict(line.split('=') for line in self.xdo('getwindowgeometry', '--shell', self.window).splitlines())
        self.xdo('mousemove', '--window', self.window, str(int(size['WIDTH']) - 90), str(int(size['HEIGHT']) - 44),
                 'sleep', '.1', 'mousedown', '1', 'sleep', '.1', 'mouseup', '1')
        self.xdo('mousemove', '--window', self.window, str(int(size['WIDTH']) // 2), '20')

    def reach_erase(self):
        """Erasing takes a deliberate reach. The button answers a second after
        the page appears, and Tab moves to it from the way back."""
        time.sleep(1.2)
        self.key('Tab')

    def replace(self):
        """A drive that holds a system asks first whether to keep it. Take its place."""
        self.go('how')
        self.key('Down')
        self.go('confirm')

    def go(self, page, *keys):
        """Press the keys, then expect to arrive on the page."""
        self.key(*(keys or ('Return',)))
        self.wait(page)

    def shot(self, name, settle=.3):
        time.sleep(settle)
        subprocess.run(['import', '-window', self.window, f'{OUT}/{name}.png'], check=True)

    def request(self):
        with open(f'{self.state}/request.json') as file:
            return json.load(file)

    def checks(self):
        """How often the archive was asked for a newer installer."""
        try:
            with open(f'{self.state}/update-checks') as file:
                return len(file.readlines())
        except OSError:
            return 0

    def close(self, expect_exit=True):
        if self.process.poll() is None:
            self.xdo('key', '--clearmodifiers', 'ctrl+w')
            try:
                self.process.wait(5)
            except subprocess.TimeoutExpired:
                self.process.kill()
                self.process.wait()
                if expect_exit:
                    raise AssertionError('The app did not exit when its window closed')
        self.log.close()
        log = open(self.log.name).read()
        if any(word in log.lower() for word in ('exception', 'unrecognized selector', 'assertion')):
            raise AssertionError('The app logged a problem:\n' + log)

    # The questions between the welcome and the drive, answered from the keyboard.
    def answer(self, shots=None, name='Maya Lin'):
        shots = shots or (lambda _: None)
        self.go('keyboard')
        shots('keyboard')
        self.go('internet.none')
        shots('offline')
        self.go('name')
        self.type(name)
        shots('name')
        self.go('password')
        self.type(PASSWORD)
        self.key('Tab')
        self.type(PASSWORD)
        shots('password')
        self.go('place')
        self.type('chic')
        self.key('Return')
        shots('place')
        self.go('drive')


def appearance(mode):
    with open(f'{RUNTIME}/lumen-appearance', 'w') as file:
        file.write(f'{mode} 4263EB 0\n')
    time.sleep(.3)


def whole_drive():
    """The whole flow on one drive with Windows, offline, by keyboard alone."""
    appearance('light')
    app = Installer(probe_delay=6)
    app.shot('01-welcome')
    # The drives are still being looked at, so the app says so instead of guessing.
    app.go('checking')
    app.shot('02-checking')
    app.wait('keyboard', 12)
    app.shot('03-keyboard')
    # Typing offers a match without choosing it. Return takes the offer, not the page.
    app.type('germ')
    app.shot('04-keyboard-search')
    app.key('Return')
    assert app.page() == 'keyboard'
    app.key('Tab', 'Tab')
    app.type('zy')
    app.shot('05-keyboard-chosen')
    app.go('internet.none')
    app.shot('06-offline')
    # Try Again finds no change and says so. Offline is still a way forward.
    app.key('shift+Tab', 'space', pause=.6)
    time.sleep(.8)
    app.shot('07-offline-still')
    app.key('Tab')
    app.go('name')
    app.shot('08-name-empty')
    # Continuing without a name explains what is missing and stays put.
    app.key('Return')
    assert app.page() == 'name'
    app.shot('09-name-missing')
    app.type('Maya Lin')
    app.shot('10-name')
    app.go('password')
    app.type('short')
    app.key('Return')
    assert app.page() == 'password'
    app.shot('11-password-short')
    app.key('ctrl+a')
    app.type(PASSWORD)
    app.key('Tab')
    app.type(PASSWORD + 'x')
    app.key('Return')
    assert app.page() == 'password'
    app.shot('12-password-mismatch')
    app.key('ctrl+a')
    app.type(PASSWORD)
    app.shot('13-password')
    # Offline, the keyboard is the only hint. Germany keeps one time, so that
    # is the answer until another is chosen.
    app.go('place')
    app.shot('14-place-suggested')
    # A town anywhere is a search away. Return takes the offer, not the page.
    app.type('chic')
    app.shot('16-place-search')
    app.key('Return')
    assert app.page() == 'place'
    app.shot('17-place')
    app.go('drive')
    app.shot('18-drive')
    # The drive holds Windows, so the app asks before assuming it should go.
    app.go('how')
    app.shot('18a-how')
    app.key('Down')
    app.shot('18b-how-replace')
    app.go('confirm')
    app.shot('19-confirm')
    # Return and Escape are both the safe way out of the confirmation.
    app.go('how')
    app.go('confirm')
    app.go('how', 'Escape')
    # The button that erases sits where Continue was. A second click that
    # lands on it as the page arrives does nothing.
    app.key('Return', pause=0)
    app.wait('confirm', settle=0)
    app.click_erase()
    time.sleep(.3)
    assert app.page() == 'confirm' and not os.path.exists(f'{app.state}/request.json'), 'An early click erased the drive'
    app.go('how', 'Escape')
    # Escape goes back a page everywhere else. Answers are kept.
    app.go('drive', 'Escape')
    app.go('place', 'Escape')
    app.shot('20-place-kept')
    app.go('drive')
    app.go('how')
    app.go('confirm')
    assert not os.path.exists(f'{app.state}/request.json'), 'The engine was asked to install before the confirmation'
    # Erasing takes a deliberate reach: move to the action, then press it.
    app.reach_erase()
    app.shot('21-confirm-erase-focused')
    app.set(pace=0.35)
    app.go('installing', 'space')
    time.sleep(1.6)
    app.shot('22-installing')
    app.wait('done', 30)
    app.shot('23-done')
    request = app.request()
    assert request['action'] == 'install' and request['mode'] == 'erase', request
    assert request['drive'] == {'path': '/dev/nvme0n1', 'size': 500 * 1000 ** 3, 'model': 'Samsung SSD 980 PRO 500GB'}, request
    user = request['user']
    assert (user['name'], user['login'], user['password']) == ('Maya Lin', 'maya', PASSWORD), {**user, 'password': '…'}
    # Named for the kind of computer this runs on.
    assert user['computer'] in ('maya-laptop', 'maya-desktop', 'maya-computer'), user['computer']
    assert request['timezone'] == 'America/Chicago' and request['language'] == 'en_US.UTF-8', request
    assert request['keyboard'] == {'layout': 'de', 'variant': ''}, request['keyboard']
    app.key('Return')
    time.sleep(.8)
    assert os.path.exists(f'{app.state}/powered'), 'Shut Down did not shut down'
    # Off, so the USB drive can come out. Quietly: a broadcast would flash on
    # the screen as the desktop closes.
    assert open(f'{app.state}/powered').read().split() == ['poweroff', '--no-wall']
    app.close()


def wifi():
    """Joining Wi-Fi: a wrong password, then the right one."""
    appearance('light')
    app = Installer(network='wifi', scan_delay=2.5)
    app.go('keyboard')
    app.go('internet')
    app.shot('30-internet-looking', settle=0)
    time.sleep(2.2)
    app.shot('31-internet')
    # Connect with nothing chosen asks for a choice.
    app.key('Return')
    app.shot('32-internet-choose')
    app.key('Down')
    app.shot('33-internet-chosen')
    app.go('internet.password')
    app.shot('34-wifi-password')
    # Too short to be a Wi-Fi password: it is not tried, and it alone is told the length.
    app.type('horse')
    app.key('Return')
    assert app.page() == 'internet.password' and not os.path.exists(f'{app.state}/join.json')
    app.shot('34a-wifi-short')
    app.key('ctrl+a')
    app.type('wrong horse')
    app.key('Return', pause=.25)
    app.shot('35-wifi-connecting', settle=0)
    time.sleep(1.5)
    assert app.page() == 'internet.password'
    app.shot('36-wifi-rejected')
    app.key('ctrl+a')
    app.type('correct horse')
    app.go('name')
    join = json.load(open(f'{app.state}/join.json'))
    assert join == {'ssid': 'Harbor House', 'password': 'correct horse'}, join
    # Now online, Back from the name skips the question that is settled.
    app.go('keyboard', 'Escape')
    app.close()


def apple_silicon():
    for look, size in (('light', (960, 640)), ('dark', (360, 640))):
        appearance(look)
        app = Installer(drives='apple-silicon', size=size)
        app.go('stop.appleSilicon')
        app.shot(f'apple-silicon-{look}')
        app.key('shift+Tab', 'space')
        assert '"code":"apple-silicon"' in open(app.saved).read().replace(' ', '')
        assert not os.path.exists(f'{app.state}/request.json')
        app.key('Tab', 'Return')
        app.process.wait(5)


def stops():
    """Every way the flow stops, each with its next step and a saved report."""
    appearance('light')
    app = Installer(drives='small')
    app.go('stop.small')
    app.shot('40-stop-small')
    # Saving the details writes them where asked, without secrets.
    app.key('shift+Tab', 'space')
    time.sleep(.6)
    app.shot('41-stop-small-saved')
    details = open(app.saved).read()
    assert 'DA4016' in details and 'Sample engine log' in details, details
    assert 'SERIAL-MUST-NOT-BE-SAVED' not in details, 'The saved details hold a serial number'
    # A larger drive appears. Check Again carries on.
    app.set(drives='windows')
    app.key('Tab')
    app.go('keyboard')
    app.close()

    for scenario, page, shot in (('none', 'stop.none', '42-stop-none'), ('broken', 'stop.check', '43-stop-check'),
                                 ('not-live', 'stop.usb', '44-stop-usb')):
        app = Installer(drives=scenario)
        app.go(page)
        app.shot(shot)
        app.close()

    for scenario, page, shot in (('changed', 'stop.changed', '45-stop-changed'),
                                 ('before', 'stop.before', '46-stop-before'),
                                 ('middle', 'stop.failed', '47-stop-failed'),
                                 ('silent', 'stop.failed', None),
                                 ('lost', 'stop.unknown', '50-stop-unknown')):
        app = Installer(install=scenario)
        app.answer()
        app.replace()
        app.reach_erase()
        app.key('space')
        app.wait(page, 30)
        if shot:
            app.shot(shot)
        if scenario == 'middle':
            app.key('shift+Tab', 'space')
            time.sleep(.6)
            details = open(app.saved).read()
            assert 'install-failed' in details and 'Input/output error' in details, details
            assert PASSWORD not in details and 'SERIAL' not in details, 'The saved details hold a secret'
            app.shot('48-stop-failed-saved')
            # Try Again looks at the drives afresh and returns to the choice, answers intact.
            app.set(install='ok')
            app.key('Tab')
            app.go('drive')
            app.shot('49-drive-after-failure')
            # The same drive, so the answer about Windows stands.
            app.go('how')
            app.go('confirm')
            app.reach_erase()
            app.go('installing', 'space')
            app.wait('done', 30)
            assert app.request()['user']['password'] == PASSWORD
        app.close()


def variants():
    """Other drives, dark, compact and Reduce Motion."""
    appearance('light')
    app = Installer(drives='two')
    app.answer()
    app.shot('60-drive-several')
    # Nothing is chosen for you when there is more than one drive.
    app.key('Return')
    assert app.page() == 'drive'
    app.shot('61-drive-choose')
    app.key('Down', 'Down')
    app.shot('62-drive-second')
    # A drive that holds files and no system is not asked about keeping one.
    app.key('Up')
    app.go('confirm')
    app.shot('63-confirm-files')
    app.close()

    for scenario, shot in (('locked', '64-confirm-locked'), ('empty', '65-confirm-empty')):
        app = Installer(drives=scenario)
        app.answer()
        app.go('confirm')
        app.shot(shot)
        app.close()

    appearance('dark')
    app = Installer(network='wifi')
    app.shot('70-dark-welcome')
    app.go('keyboard')
    app.shot('71-dark-keyboard')
    app.go('internet')
    time.sleep(1.2)
    app.key('Down')
    app.shot('72-dark-internet')
    app.go('name', 'Tab', 'Tab', 'space')
    app.type('Zoë Müller')
    # Changing the sign-in name shows the field for it, filled with the suggestion.
    app.key('Tab', 'space')
    app.shot('73-dark-name-login')
    app.key('ctrl+a')
    app.type('Root')
    app.key('Return')
    assert app.page() == 'name'
    app.shot('74-dark-login-invalid')
    app.key('ctrl+a')
    app.type('zoe')
    app.go('password')
    app.type(PASSWORD)
    app.key('Tab')
    app.type(PASSWORD)
    app.go('place')
    app.type('zurich')
    app.key('Return')
    app.go('drive')
    app.shot('75-dark-drive')
    app.replace()
    app.shot('76-dark-confirm')
    # By pointer this time. The page has been in view for more than a second.
    app.set(pace=0.3)
    time.sleep(.5)
    app.click_erase()
    app.wait('installing')
    time.sleep(1.2)
    app.shot('77-dark-installing')
    app.wait('done', 30)
    app.shot('78-dark-done')
    assert app.request()['user']['login'] == 'zoe' and app.request()['user']['name'] == 'Zoë Müller'
    assert app.request()['timezone'] == 'Europe/Zurich'
    app.close()

    appearance('light')
    app = Installer(size=(360, 640), drives='two')
    app.shot('80-compact-welcome')
    app.go('keyboard')
    app.shot('81-compact-keyboard')
    app.go('internet.none')
    app.shot('82-compact-offline')
    app.go('name')
    app.type('Maya Lin')
    app.shot('83-compact-name')
    app.go('password')
    app.type(PASSWORD)
    app.key('Tab')
    app.type(PASSWORD)
    # The keyboard's country keeps several times, so its zones are offered
    # and none is chosen. Continuing without one says what is missing.
    app.go('place')
    app.shot('84a-compact-place-zones')
    app.key('Return')
    assert app.page() == 'place'
    app.shot('84b-compact-place-missing')
    app.type('chic')
    app.key('Return')
    app.shot('84-compact-place')
    app.go('drive')
    app.key('Down', 'Down')
    app.shot('85-compact-drive')
    app.replace()
    app.shot('86-compact-confirm')
    app.close()

    os.environ['LUMEN_REDUCED_MOTION'] = '1'
    app = Installer()
    app.go('keyboard')
    app.shot('90-reduced-keyboard', settle=0)
    app.close()
    del os.environ['LUMEN_REDUCED_MOTION']


def large_text():
    """The large text setting, in the window as it opens and in the least room."""
    for prefix, mode, size, text in (('300-large', 'light', (960, 640), 2), ('320-large-dark', 'dark', (1200, 800), 1.5),
                                     ('340-large-compact', 'light', (360, 640), 2)):
        appearance(mode)
        app = Installer(size=size, drives='two', text=text)
        app.shot(f'{prefix}-1-welcome')
        app.go('keyboard')
        app.shot(f'{prefix}-2-keyboard')
        app.go('internet.none')
        app.shot(f'{prefix}-3-offline')
        app.go('name')
        app.type('Maya Lin')
        app.shot(f'{prefix}-4-name')
        app.go('password')
        app.type(PASSWORD)
        app.key('Tab')
        app.type(PASSWORD)
        app.shot(f'{prefix}-5-password')
        app.go('place')
        app.type('chic')
        app.key('Return')
        app.shot(f'{prefix}-6-place')
        app.go('drive')
        app.key('Down', 'Down')
        app.shot(f'{prefix}-7-drive')
        app.replace()
        app.shot(f'{prefix}-8-confirm')
        app.reach_erase()
        app.go('installing', 'space')
        app.shot(f'{prefix}-9-installing')
        app.wait('done', 30)
        app.shot(f'{prefix}-10-done')
        app.close()
    appearance('light')


def beside():
    """Installing beside the system already on a drive, and every reason not to."""
    appearance('light')
    app = Installer()
    app.answer()
    app.go('how')
    app.shot('100-how')
    # Keeping what is there is the first answer, and Return takes it.
    app.go('share')
    app.shot('101-share')
    app.key('Down')
    app.shot('102-share-more', settle=.9)
    app.key('Down')
    app.shot('103-share-less', settle=.9)
    app.key('Up')
    app.go('confirm')
    app.shot('104-confirm-beside')
    # Return and Escape are the safe way out here too, and the choice is kept.
    app.go('share')
    app.go('confirm')
    app.go('share', 'Escape')
    app.shot('105-share-kept')
    app.go('confirm')
    # An early click on the action does nothing, as when erasing.
    app.go('share', 'Escape')
    app.key('Return', pause=0)
    app.wait('confirm', settle=0)
    app.click_erase()
    time.sleep(.3)
    assert app.page() == 'confirm' and not os.path.exists(f'{app.state}/request.json'), 'An early click changed the drive'
    app.reach_erase()
    app.shot('106-confirm-beside-focused')
    app.set(pace=0.35)
    app.go('installing', 'space')
    time.sleep(1.6)
    app.shot('107-installing-beside')
    app.wait('done', 30)
    app.shot('108-done-beside')
    request = app.request()
    assert request['mode'] == 'beside', request['mode']
    assert request['beside'] == {'volume': '/dev/nvme0n1p3', 'keep': 284 * GB}, request['beside']
    assert request['drive']['path'] == '/dev/nvme0n1', request['drive']
    app.close()

    # Each reason a drive cannot be shared has its own page, and none of them
    # asks the engine to do anything.
    for scenario, page, shot in (('asleep', 'stop.asleepWindows', '110-stop-asleep'),
                                 ('unclean', 'stop.uncleanWindows', '111-stop-unclean'),
                                 ('bitlocker', 'stop.locked', '112-stop-bitlocker'),
                                 ('full', 'stop.room', '113-stop-room'),
                                 ('several', 'stop.several', '114-stop-several'),
                                 ('ubuntu', 'stop.sameStart', '115-stop-same-start'),
                                 ('old', 'stop.layout', '116-stop-layout')):
        app = Installer(drives=scenario)
        app.answer()
        app.go('how')
        app.go(page)
        app.shot(shot)
        assert not os.path.exists(f'{app.state}/request.json'), 'The engine was asked to install'
        if scenario == 'asleep':
            # Back returns to the question: the drive can still be used another way.
            app.go('how', 'Escape')
            app.go(page)
            # Still asleep: Check Again looks, and says so again.
            app.key('Return')
            app.wait(page, 12)
            # Windows was restarted the right way. Check Again carries on to sharing.
            app.set(drives='windows')
            app.key('Return')
            app.wait('share', 12)
            app.shot('117-share-after-check')
        if scenario == 'bitlocker':
            # Replacing a locked drive is still possible, and says what it cannot see.
            app.go('how', 'Escape')
            app.key('Down')
            app.go('confirm')
            app.shot('118-confirm-bitlocker-replace')
        app.close()

    # A Linux that nothing could name is still a system. The question is
    # asked, keeping it stops with the reason, and replacing it says what goes.
    app = Installer(drives='unnamed')
    app.answer()
    app.go('how')
    app.shot('127-how-unnamed')
    app.go('stop.layout')
    app.shot('128-stop-layout-unnamed')
    assert not os.path.exists(f'{app.state}/request.json'), 'The engine was asked to install'
    app.go('how', 'Escape')
    app.key('Down')
    app.go('confirm')
    app.shot('129-confirm-unnamed-replace')
    app.close()

    # Room for only one way to share: nothing to choose, so the question is not asked.
    app = Installer(drives='tight')
    app.answer()
    app.go('how')
    app.go('confirm')
    app.shot('120-confirm-beside-tight')
    app.go('how')
    app.close()

    # Beside Linux.
    app = Installer(drives='debian')
    app.answer()
    app.go('how')
    app.shot('121-how-linux')
    app.go('share')
    app.shot('122-share-linux')
    app.go('confirm')
    app.shot('123-confirm-beside-linux')
    app.reach_erase()
    app.go('installing', 'space')
    app.wait('done', 30)
    app.shot('124-done-beside-linux')
    assert app.request()['beside'] == {'volume': '/dev/nvme0n1p2', 'keep': 145 * GB}, app.request()['beside']
    app.close()

    # The engine looks once more before it changes anything. What it finds
    # then is explained the same way, and nothing was changed.
    app = Installer(install='asleep')
    app.answer()
    app.go('how')
    app.go('share')
    app.go('confirm')
    app.reach_erase()
    app.key('space')
    app.wait('stop.asleepWindows', 30)
    app.shot('125-stop-asleep-late')
    app.set(install='ok')
    app.key('Return')
    app.wait('share', 12)
    app.close()

    # A failure after the drive was changed never claims otherwise.
    app = Installer(install='middle')
    app.answer()
    app.go('how')
    app.go('share')
    app.go('confirm')
    app.reach_erase()
    app.key('space')
    app.wait('stop.failedBeside', 30)
    app.shot('126-stop-failed-beside')
    app.key('shift+Tab', 'space')
    time.sleep(.6)
    details = open(app.saved).read()
    assert 'install-failed' in details and PASSWORD not in details and 'SERIAL' not in details, details
    app.key('Tab')
    app.go('drive')
    app.close()

    appearance('dark')
    app = Installer()
    app.answer()
    app.go('how')
    app.shot('130-dark-how')
    app.go('share')
    app.shot('131-dark-share')
    app.go('confirm')
    app.shot('132-dark-confirm-beside')
    app.close()
    app = Installer(drives='asleep')
    app.answer()
    app.go('how')
    app.go('stop.asleepWindows')
    app.shot('133-dark-stop-asleep')
    app.close()

    appearance('light')
    app = Installer(size=(360, 640))
    app.answer()
    app.go('how')
    app.shot('140-compact-how')
    app.go('share')
    app.shot('141-compact-share')
    app.go('confirm')
    app.shot('142-compact-confirm-beside')
    app.close()
    app = Installer(size=(360, 640), drives='full')
    app.answer()
    app.go('how')
    app.go('stop.room')
    app.shot('143-compact-stop-room')
    app.close()

    os.environ['LUMEN_REDUCED_MOTION'] = '1'
    app = Installer()
    app.answer()
    app.go('how')
    app.go('share')
    app.key('Down')
    app.shot('150-reduced-share', settle=.1)
    app.close()
    del os.environ['LUMEN_REDUCED_MOTION']


DISC = '/dev/sr0 /run/live/medium iso9660 ro,noatime 0 0'


def time_zone():
    """Online, the time zone is an estimate to confirm. A town settles it otherwise."""
    appearance('light')
    app = Installer(network='online', zone='America/Chicago', synced='yes', mounts=DISC)
    app.go('keyboard')
    app.go('name')
    app.type('Maya Lin')
    app.go('password')
    app.type(PASSWORD)
    app.key('Tab')
    app.type(PASSWORD)
    # The clock is the question: anyone can check a time against their phone.
    app.go('place.guess')
    app.shot('200-zone-guess')
    app.go('drive')
    app.go('place.guess', 'Escape')
    # The estimate is wrong, say on a work network elsewhere: name a town.
    app.go('place', 'shift+Tab', 'space')
    app.shot('201-zone-search')
    app.type('pensa')
    app.shot('202-zone-search-typed')
    app.key('Return')
    assert app.page() == 'place'
    app.shot('203-zone-town')
    # Clearing the search keeps the town in sight above the country's zones.
    app.key('ctrl+a', 'BackSpace')
    app.shot('204-zone-town-kept')
    app.type('atlantis')
    app.shot('205-zone-no-match')
    app.key('ctrl+a')
    app.type('miami')
    app.key('Return')
    app.go('drive')
    # Back from the search is back to the estimate, which is the answer again.
    app.go('place', 'Escape')
    app.go('place.guess', 'Escape')
    app.go('drive')
    app.replace()
    app.reach_erase()
    app.set(pace=0.3)
    app.go('installing', 'space')
    time.sleep(1.2)
    # Started from a disc, so the words name a disc.
    app.shot('206-installing-disc')
    app.wait('done', 30)
    app.shot('207-done-disc')
    assert app.request()['timezone'] == 'America/Chicago', app.request()['timezone']
    app.close()

    # A town chosen by hand is what is installed.
    app = Installer(network='online', zone='America/Chicago', synced='yes')
    app.go('keyboard')
    app.go('name')
    app.type('Maya Lin')
    app.go('password')
    app.type(PASSWORD)
    app.key('Tab')
    app.type(PASSWORD)
    app.go('place.guess')
    app.go('place', 'shift+Tab', 'space')
    app.type('miami')
    app.key('Return')
    app.go('drive')
    # The choice stands on the way back, and going on again.
    app.go('place', 'Escape')
    app.shot('208-zone-town-returned')
    app.go('drive')
    app.replace()
    app.reach_erase()
    app.set(pace=0.2)
    app.go('installing', 'space')
    app.wait('done', 30)
    assert app.request()['timezone'] == 'America/New_York', app.request()['timezone']
    app.close()

    # Before the network has set the clock, a time would prove nothing. The
    # zone is named and no time is shown.
    app = Installer(network='online', zone='Europe/Berlin')
    app.go('keyboard')
    app.go('name')
    app.type('Maya Lin')
    app.go('password')
    app.type(PASSWORD)
    app.key('Tab')
    app.type(PASSWORD)
    app.go('place.guess')
    app.shot('209-zone-guess-no-clock')
    app.close()

    # An answer that names no zone of this system is no estimate.
    app = Installer(network='online', zone='Mars/Olympus_Mons', synced='yes')
    app.go('keyboard')
    app.go('name')
    app.type('Maya Lin')
    app.go('password')
    app.type(PASSWORD)
    app.key('Tab')
    app.type(PASSWORD)
    app.go('place')
    # From the search field the arrows walk the suggestions, and Return takes
    # the one they stopped on: the second of the country's zones.
    app.key('Down', 'Down', 'Return')
    app.go('drive')
    app.replace()
    app.reach_erase()
    app.set(pace=0.2)
    app.go('installing', 'space')
    app.wait('done', 30)
    assert app.request()['timezone'] == 'America/Chicago', app.request()['timezone']
    app.close()

    # A cable plugged in on the Wi-Fi page is an answer too.
    app = Installer(network='wifi', zone='America/Chicago', synced='yes')
    app.go('keyboard')
    app.go('internet')
    time.sleep(1.2)
    app.shot('210-internet-before-cable')
    app.set(network='cable')
    time.sleep(6)
    app.shot('211-internet-cable')
    app.go('name')
    app.type('Maya Lin')
    app.go('password')
    app.type(PASSWORD)
    app.key('Tab')
    app.type(PASSWORD)
    app.go('place.guess')
    app.close()

    for mode, size, prefix in (('dark', (960, 640), '212-dark'), ('light', (360, 640), '214-compact')):
        appearance(mode)
        app = Installer(network='online', zone='America/Chicago', synced='yes', size=size)
        app.go('keyboard')
        app.go('name')
        app.type('Maya Lin')
        app.go('password')
        app.type(PASSWORD)
        app.key('Tab')
        app.type(PASSWORD)
        app.go('place.guess')
        app.shot(f'{prefix}-zone-guess')
        app.go('place', 'shift+Tab', 'space')
        app.type('pensa')
        app.key('Return')
        app.shot(f'{prefix}-zone-town')
        app.go('drive')
        app.close()
    appearance('light')

    os.environ['LUMEN_REDUCED_MOTION'] = '1'
    app = Installer(network='online', zone='America/Chicago', synced='yes')
    app.go('keyboard')
    app.go('name')
    app.type('Maya Lin')
    app.go('password')
    app.type(PASSWORD)
    app.key('Tab')
    app.type(PASSWORD)
    app.go('place.guess')
    app.shot('216-reduced-zone-guess', settle=0)
    app.close()
    del os.environ['LUMEN_REDUCED_MOTION']


def language():
    """A second language adds the language question. Choosing it changes the copy."""
    appearance('light')
    bundle = tempfile.mkdtemp(prefix='installer-app-') + '/LumenInstaller.app'
    shutil.copytree(APP, bundle)
    os.mkdir(f'{bundle}/Resources/Deutsch.lproj')
    with open(f'{bundle}/Resources/Deutsch.lproj/Localizable.strings', 'w') as table:
        table.write('"language.name" = "Deutsch";\n"language.locale" = "de_DE.UTF-8";\n'
                    '"keyboard.title" = "Wähle deine Tastatur";\n"action.continue" = "Weiter";\n'
                    '"action.back" = "Zurück";\n')
    app = Installer(app=bundle)
    app.go('language')
    app.shot('95-language')
    app.key('Down')
    app.shot('96-language-chosen')
    app.go('keyboard')
    app.shot('97-keyboard-translated')
    app.close()


def update():
    """A newer installer: offered once online, declined, installed, and every way it can fail."""
    appearance('light')
    # Offline, the archive is never asked and no page is added.
    app = Installer()
    app.go('keyboard')
    app.go('internet.none')
    app.go('name')
    assert app.checks() == 0, 'The archive was asked without a connection'
    app.close()

    # Online with nothing newer: asked once, and the flow is as it always was.
    app = Installer(network='online')
    app.go('keyboard')
    app.go('name')
    assert app.checks() == 1, app.checks()
    app.close()

    # A newer installer is offered before the name. Not Now carries on, and
    # the offer does not come back.
    app = Installer(network='online', update='newer')
    app.go('keyboard')
    app.go('update')
    app.shot('160-update')
    app.key('shift+Tab')
    app.shot('161-update-not-now-focused')
    app.go('name', 'space')
    assert not os.path.exists(f'{app.state}/update.json'), 'Not Now updated the installer'
    app.go('keyboard', 'Escape')
    app.go('name')
    assert app.checks() == 1, app.checks()
    app.close()

    # Back from the offer returns to the keyboard, and the offer is still there.
    app = Installer(network='online', update='newer')
    app.go('keyboard')
    app.go('update')
    app.go('keyboard', 'Escape')
    app.go('update')
    app.close()

    # Update Installer is the default. The app closes and opens again where it
    # was, with the keyboard that was chosen, and asks nothing twice.
    app = Installer(network='online', update='newer', update_pace=1.6, probe_delay=2.5)
    app.go('checking')
    app.wait('keyboard', 12)
    app.type('germ')
    app.key('Return')
    app.go('update')
    pid = app.process.pid
    app.key('Return', pause=.5)
    app.shot('162-update-getting', settle=.3)
    assert app.page() == 'update'
    # Nothing answers while it works: not the keyboard, not closing the window.
    app.key('Escape', 'Return', 'ctrl+w')
    time.sleep(1.4)
    assert app.page() == 'update' and app.process.poll() is None, 'The update was interrupted'
    app.shot('163-update-working', settle=0)
    app.wait('checking', 15, settle=0)
    app.find_window()
    app.shot('164-update-reopened', settle=.2)
    app.wait('name', 15)
    app.shot('165-update-name')
    assert app.process.pid == pid and app.process.poll() is None
    assert json.load(open(f'{app.state}/update.json')) == {'version': '0.12.0-1'}
    # The reopened app is the one that was just installed. It does not ask the archive again.
    assert app.checks() == 1, f'The archive was asked {app.checks()} times'
    app.type('Maya Lin')
    app.go('password')
    app.type(PASSWORD)
    app.key('Tab')
    app.type(PASSWORD)
    app.go('place')
    app.type('chic')
    app.key('Return')
    app.go('drive')
    app.replace()
    app.reach_erase()
    app.go('installing', 'space')
    app.wait('done', 30)
    assert app.request()['keyboard'] == {'layout': 'de', 'variant': ''}, app.request()['keyboard']
    assert app.request()['user']['name'] == 'Maya Lin'
    app.close()
    # Going back shows the keyboard that was chosen before the update.
    app = Installer(network='online', update='newer', update_pace=.2)
    app.go('keyboard')
    app.type('germ')
    app.key('Return')
    app.go('update')
    app.key('Return')
    app.wait('checking', 15, settle=0)
    app.find_window()
    app.wait('name', 15)
    app.go('keyboard', 'Escape')
    app.shot('166-update-keyboard-kept')
    app.close()

    # Joining Wi-Fi is when the computer goes online, so the offer follows it.
    app = Installer(network='wifi', update='newer')
    app.go('keyboard')
    app.go('internet')
    time.sleep(1.2)
    app.key('Down')
    app.go('internet.password')
    app.type('correct horse')
    app.go('update')
    assert app.checks() == 1, app.checks()
    app.close()

    # An archive that never answers holds the flow for a few seconds at most.
    app = Installer(network='online', update='silent')
    started = time.time()
    app.go('keyboard')
    app.key('Return')
    app.wait('name', 12, settle=0)
    waited = time.time() - started
    assert waited < 9, f'A silent archive held the flow for {waited:.1f} seconds'
    app.close()
    # Someone who reads the welcome for a while does not wait at all.
    app = Installer(network='online', update='silent')
    time.sleep(6.5)
    app.go('keyboard')
    started = time.time()
    app.key('Return')
    app.wait('name', 5, settle=0)
    assert time.time() - started < 1.5, 'The flow waited for an answer it had given up on'
    app.close()

    # An update that fails with the old installer intact carries on with it.
    app = Installer(network='online', update='fails', update_pace=.3)
    app.go('keyboard')
    app.go('update')
    app.go('name')
    app.go('keyboard', 'Escape')
    app.go('name')
    app.close()

    # One that leaves the installer in doubt stops, and says what to do.
    app = Installer(network='online', update='broken', update_pace=.3)
    app.go('keyboard')
    app.go('update')
    app.go('stop.update')
    app.shot('167-stop-update')
    app.key('shift+Tab', 'space')
    time.sleep(.6)
    details = open(app.saved).read()
    assert '"installer":"unknown"' in details.replace(' ', ''), details
    app.close()

    appearance('dark')
    app = Installer(network='online', update='newer', update_pace=2)
    app.go('keyboard')
    app.go('update')
    app.shot('170-dark-update')
    app.key('Return', pause=.6)
    app.shot('171-dark-update-getting', settle=.2)
    app.wait('checking', 15, settle=0)
    app.find_window()
    app.wait('name', 15)
    app.close()
    app = Installer(network='online', update='broken', update_pace=.2)
    app.go('keyboard')
    app.go('update')
    app.go('stop.update')
    app.shot('172-dark-stop-update')
    app.close()

    appearance('light')
    app = Installer(size=(360, 640), network='online', update='newer', update_pace=2, probe_delay=2.5)
    app.go('checking')
    app.wait('keyboard', 12)
    app.go('update')
    app.shot('180-compact-update')
    app.key('Return', pause=.6)
    app.shot('181-compact-update-getting', settle=.2)
    app.wait('checking', 15, settle=0)
    app.find_window()
    app.shot('182-compact-update-reopened', settle=.2)
    app.wait('name', 15)
    app.close()
    app = Installer(size=(360, 640), network='online', update='broken', update_pace=.2)
    app.go('keyboard')
    app.go('update')
    app.go('stop.update')
    app.shot('183-compact-stop-update')
    app.close()

    os.environ['LUMEN_REDUCED_MOTION'] = '1'
    app = Installer(network='online', update='newer', update_pace=2)
    app.go('keyboard')
    app.key('Return')
    app.wait('update', settle=0)
    app.shot('190-reduced-update', settle=0)
    app.key('Return', pause=.8)
    app.shot('191-reduced-update-getting', settle=0)
    app.wait('checking', 15, settle=0)
    app.find_window()
    app.wait('name', 15)
    app.close()
    del os.environ['LUMEN_REDUCED_MOTION']


def someone_else():
    """Set Up for Someone Else: no name and no password are asked, and the
    confirmation and the last page say what happens at the first start."""
    def other(app):
        """From the name field to the button, by keyboard: past the sign-in
        name's button and Back. In a session the window's own buttons come
        after Continue, so the way there is forward."""
        app.key('Tab', 'Tab', 'Tab')

    def click_other(app):
        """Click the button beside Continue."""
        size = dict(line.split('=') for line in app.xdo('getwindowgeometry', '--shell', app.window).splitlines())
        app.xdo('mousemove', '--window', app.window, str(int(size['WIDTH']) - 250), str(int(size['HEIGHT']) - 44),
                'sleep', '.1', 'mousedown', '1', 'sleep', '.1', 'mouseup', '1')
        app.xdo('mousemove', '--window', app.window, str(int(size['WIDTH']) // 2), '20')

    def for_someone_else(request):
        assert request['account'] == 'first-start', request
        # Named for the kind of computer this runs on, and for nobody.
        assert list(request['user']) == ['computer'], list(request['user'])
        assert request['user']['computer'] in ('lumenstep-laptop', 'lumenstep-desktop', 'lumenstep-computer'), request
        sent = json.dumps(request)
        assert PASSWORD not in sent and 'Maya' not in sent and 'maya' not in sent, 'an answer about a person was sent'

    appearance('light')
    app = Installer()
    app.go('keyboard')
    app.go('internet.none')
    app.go('name')
    app.shot('220-name-offered')
    # Return is still Continue, and Continue still asks for a name.
    app.key('Return')
    assert app.page() == 'name'
    other(app)
    app.shot('221-name-other-focused')
    # No password is asked: the next question is the time zone.
    app.go('place', 'space')
    app.shot('222-other-place')
    app.type('chic')
    app.key('Return')
    app.go('drive')
    app.replace()
    app.shot('223-other-confirm')
    # Back from each changed page, and never by way of a password.
    app.go('how', 'Escape')
    app.go('drive', 'Escape')
    app.go('place', 'Escape')
    app.go('name', 'Escape')
    app.shot('224-other-name-again')
    other(app)
    app.go('place', 'space')
    app.shot('225-other-place-kept')
    app.go('drive')
    app.go('how')
    app.go('confirm')
    assert not os.path.exists(f'{app.state}/request.json'), 'The engine was asked to install before the confirmation'
    app.reach_erase()
    app.go('installing', 'space')
    app.wait('done', 30)
    app.shot('226-other-done')
    request = app.request()
    for_someone_else(request)
    assert request['mode'] == 'erase' and request['timezone'] == 'America/Chicago', request
    assert request['keyboard'] == {'layout': 'us', 'variant': ''}, request['keyboard']
    app.key('Return')
    time.sleep(.8)
    assert open(f'{app.state}/powered').read().split() == ['poweroff', '--no-wall']
    app.close()

    # Someone who started to set it up for themselves and then chose the
    # button: what they typed stays in its fields and is not sent. By pointer.
    app = Installer(drives='empty')
    app.answer()
    app.go('place', 'Escape')
    app.go('password', 'Escape')
    app.go('name', 'Escape')
    click_other(app)
    app.wait('place')
    app.go('drive')
    app.go('confirm')
    app.shot('227-other-confirm-empty')
    app.go('drive', 'Escape')
    app.go('place', 'Escape')
    app.go('name', 'Escape')
    app.shot('228-other-name-kept')
    # A name and Continue is the ordinary answer again, and it is the one sent.
    app.go('password')
    app.shot('229-own-password-kept')
    app.go('place')
    app.go('drive')
    app.go('confirm')
    app.shot('230-own-confirm')
    app.reach_erase()
    app.go('installing', 'space')
    app.wait('done', 30)
    app.shot('231-own-done')
    request = app.request()
    assert 'account' not in request, request
    assert (request['user']['name'], request['user']['login'], request['user']['password']) == ('Maya Lin', 'maya', PASSWORD)
    # The computer is named after its owner again.
    assert request['user']['computer'].startswith('maya-'), request['user']['computer']
    app.close()

    # Beside Windows, after joining Wi-Fi: the last page says what a second
    # system means, who makes the account, and that the network is not kept.
    app = Installer(network='wifi')
    app.go('keyboard')
    app.go('internet')
    time.sleep(1.2)
    app.key('Down')
    app.go('internet.password')
    app.type('correct horse')
    app.go('name')
    click_other(app)
    app.wait('place')
    app.type('chic')
    app.key('Return')
    app.go('drive')
    app.go('how')
    app.go('share')
    app.go('confirm')
    app.shot('232-other-confirm-beside')
    app.reach_erase()
    app.go('installing', 'space')
    app.wait('done', 30)
    app.shot('233-other-done-beside-wifi')
    request = app.request()
    for_someone_else(request)
    assert request['mode'] == 'beside', request
    app.close()

    # A failed installation keeps the answer: Try Again leads back to the drive.
    app = Installer(drives='empty', install='middle')
    app.go('keyboard')
    app.go('internet.none')
    app.go('name')
    other(app)
    app.go('place', 'space')
    app.type('chic')
    app.key('Return')
    app.go('drive')
    app.go('confirm')
    app.reach_erase()
    app.go('installing', 'space')
    app.wait('stop.failed', 30)
    app.set(install='ok')
    app.key('Return')
    app.wait('drive', 15)
    app.go('confirm')
    app.reach_erase()
    app.go('installing', 'space')
    app.wait('done', 30)
    for_someone_else(app.request())
    app.close()

    # A USB drive made before first start existed: the name page is as it
    # was, with no such button. The same keys reach Continue.
    app = Installer(first_start='no')
    app.go('keyboard')
    app.go('internet.none')
    app.go('name')
    app.shot('234-name-older-usb')
    app.type('Maya Lin')
    other(app)
    app.go('password', 'space')
    app.close()

    for mode, size, prefix in (('dark', (960, 640), '240-dark'), ('light', (360, 640), '245-compact')):
        appearance(mode)
        app = Installer(size=size)
        app.go('keyboard')
        app.go('internet.none')
        app.go('name')
        app.shot(f'{prefix}-name-offered')
        other(app)
        app.shot(f'{prefix}-name-other-focused')
        app.go('place', 'space')
        app.type('chic')
        app.key('Return')
        app.go('drive')
        app.replace()
        app.shot(f'{prefix}-other-confirm')
        app.reach_erase()
        app.go('installing', 'space')
        app.wait('done', 30)
        app.shot(f'{prefix}-other-done')
        for_someone_else(app.request())
        app.close()
    # The most there is to say, in the least room: a shared drive, for someone else.
    app = Installer(size=(360, 640))
    app.go('keyboard')
    app.go('internet.none')
    app.go('name')
    other(app)
    app.go('place', 'space')
    app.type('chic')
    app.key('Return')
    app.go('drive')
    app.go('how')
    app.go('share')
    app.go('confirm')
    app.shot('249-compact-other-confirm-beside')
    app.reach_erase()
    app.go('installing', 'space')
    app.wait('done', 30)
    app.shot('250-compact-other-done-beside')
    app.close()

    os.environ['LUMEN_REDUCED_MOTION'] = '1'
    app = Installer()
    app.go('keyboard')
    app.go('internet.none')
    app.go('name')
    other(app)
    app.key('space')
    app.wait('place', settle=0)
    app.shot('251-reduced-other-place', settle=0)
    app.close()
    del os.environ['LUMEN_REDUCED_MOTION']


def main():
    scenarios = dict(whole_drive=whole_drive, wifi=wifi, stops=stops, variants=variants, beside=beside,
                     time_zone=time_zone, language=language, update=update, someone_else=someone_else,
                     large_text=large_text, apple_silicon=apple_silicon)
    for name, scenario in scenarios.items():
        if ONLY and name not in ONLY:
            continue
        scenario()
        print(f'Installer {name.replace("_", " ")} passed', flush=True)


if __name__ == '__main__':
    main()
