# SPDX-License-Identifier: GPL-2.0-or-later
"""Drive the first-start pages by keyboard against a stand-in asker and capture every page.

Nothing here can make an account, join a network or turn anything off: the
asker is first-start/app/test/fake-ask and the shutdown command is a file
that says it was asked. Run through first-start/app/ui-test.
"""
import json
import os
import subprocess
import sys
import tempfile
import time
import traceback

APP, THEME, OUT, FAKES = sys.argv[1:5]
ONLY = sys.argv[5:]
RUNTIME = os.environ['XDG_RUNTIME_DIR']
TRACE = f'{RUNTIME}/lumenstep-first-start.page'
PASSWORD = 'correct horse'
# Where Save Details writes when nothing says otherwise. The container is thrown away.
DETAILS = '/var/tmp/LumenStep first start details.txt'
SCREEN = (1440, 1000)


class FirstStart:
    """One run of the app. Settings are the stand-in's files (see fake-ask)."""

    started = []

    def __init__(self, first='hello', size=None, kept='America/Chicago', synced=False, layout='us',
                 shutdown='ok', limit=None, status_limit=None, details=None, places=None, expect_exit=False,
                 text=None,
                 **settings):
        self.state = tempfile.mkdtemp(prefix='first-start-state-')
        self.set(**settings)
        if os.path.exists(DETAILS):
            os.unlink(DETAILS)
        # The time zone the computer was set up with, as /etc/localtime names it.
        os.symlink(f'/usr/share/zoneinfo/{kept}', f'{self.state}/localtime')
        if synced:
            self.set(synced='yes')
        with open(f'{self.state}/shutdown', 'w') as file:
            file.write(f'#!/bin/sh\necho "$@" >>{self.state}/shutdown-asked\n'
                       + ('exit 0\n' if shutdown == 'ok' else 'exit 1\n'))
        os.chmod(f'{self.state}/shutdown', 0o755)
        env = dict(os.environ, LUMEN_FIRST_START_ASK=f'{FAKES}/fake-ask', LF_FAKE_STATE=self.state,
                   LUMEN_FIRST_START_SYNCED=f'{self.state}/synced',
                   LUMEN_FIRST_START_LOCALTIME=f'{self.state}/localtime',
                   LUMEN_FIRST_START_SHUTDOWN=f'{self.state}/shutdown',
                   LUMEN_GREETER_BACKGROUND='/opt/LumenGreeter.app/Resources/Dusk.png',
                   XKB_DEFAULT_LAYOUT=layout, LANG='en_US.UTF-8')
        if places:
            env['LUMEN_PLACES'] = places
        if details:
            env['LUMEN_FIRST_START_DETAILS'] = details
        if limit:
            env['LUMEN_FIRST_START_LIMIT'] = str(limit)
        if status_limit:
            env['LUMEN_FIRST_START_STATUS_LIMIT'] = str(status_limit)
        try:
            os.unlink(TRACE)
        except OSError:
            pass
        self.log = open(f'{self.state}/app.log', 'w')
        self.process = subprocess.Popen(
            [f'{APP}/LumenFirstStart', '-GSTheme', THEME, '-GSSuppressAppIcon', 'YES',
             '-NSInterfaceStyleDefault', 'NSWindows95InterfaceStyle',
             *(['-LumenTextScale', str(text)] if text else [])], env=env, stderr=self.log, stdout=self.log)
        FirstStart.started.append(self)
        if expect_exit:
            return
        self.window = self.find_window()
        if size:
            self.xdo('windowmove', self.window, '0', '0', 'windowsize', self.window, str(size[0]), str(size[1]))
        self.xdo('windowfocus', self.window, 'sleep', '.5')
        self.wait(first)

    def find_window(self, seconds=60):
        end = time.time() + seconds
        while time.time() < end:
            found = subprocess.run(['xdotool', 'search', '--onlyvisible', '--name', '^LumenStep$'],
                                   capture_output=True, text=True).stdout.split()
            if found:
                return found[0]
            if self.process.poll() is not None:
                break
            time.sleep(.1)
        raise AssertionError('The window did not appear:\n' + open(self.log.name).read())

    def set(self, **settings):
        for name, value in settings.items():
            with open(f'{self.state}/{name.replace("_", "-")}', 'w') as file:
                file.write(f'{value}\n')

    def xdo(self, *args):
        return subprocess.run(['xdotool', *args], check=True, capture_output=True, text=True).stdout.strip()

    def page(self):
        try:
            with open(TRACE) as file:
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
                raise AssertionError(f'The app exited on {self.page()} while waiting for {page}:\n'
                                     + open(self.log.name).read())
            time.sleep(.05)
        raise AssertionError(f'Expected {page}, still on {self.page()}')

    def key(self, *names, pause=.2):
        for name in names:
            self.xdo('key', '--clearmodifiers', name)
            time.sleep(pause)

    def type(self, text):
        if text.isascii():
            self.xdo('type', '--delay', '25', '--clearmodifiers', text)
        else:
            # A letter the keyboard map lacks is mapped in for one keystroke, which takes a moment to settle.
            for letter in text:
                self.xdo('type', '--clearmodifiers', letter)
                time.sleep(.2)
        time.sleep(.3)

    def go(self, page, *keys, seconds=10):
        """Press the keys, then expect to arrive on the page."""
        self.key(*(keys or ('Return',)))
        self.wait(page, seconds)

    def stay(self, page, *keys, settle=.8):
        """Press the keys, and expect to be on the same page afterwards."""
        self.key(*keys)
        time.sleep(settle)
        assert self.page() == page, f'Expected to stay on {page}, now on {self.page()}'
        assert self.process.poll() is None, 'The app exited'

    def shot(self, name, settle=.3):
        time.sleep(settle)
        subprocess.run(['import', '-window', self.window, f'{OUT}/{name}.png'], check=True)

    def calls(self, action=None):
        """What was asked, in order."""
        try:
            with open(f'{self.state}/calls') as file:
                calls = file.read().splitlines()
        except OSError:
            return []
        return [call for call in calls if call == action] if action else calls

    def request(self):
        with open(f'{self.state}/finish.json') as file:
            return json.load(file)

    def shutdowns(self):
        try:
            with open(f'{self.state}/shutdown-asked') as file:
                return file.read().splitlines()
        except OSError:
            return []

    def details(self):
        assert os.stat(DETAILS).st_mode & 0o777 == 0o644, 'Someone helping could not read the saved details'
        with open(DETAILS) as file:
            return file.read()

    def check_log(self):
        self.log.close()
        log = open(self.log.name).read()
        if any(word in log.lower() for word in ('exception', 'unrecognized selector', 'assertion')):
            raise AssertionError('The app logged a problem:\n' + log)

    def ended(self, how, seconds=10):
        """The app left by itself: the owner is signed in, or the sign-in screen takes over."""
        try:
            status = self.process.wait(seconds)
        except subprocess.TimeoutExpired:
            raise AssertionError(f'The app did not leave. It is on {self.page()}')
        assert status == 0, f'The app left with status {status}:\n' + open(self.log.name).read()
        assert self.page() == how, f'Expected to leave as {how}, left as {self.page()}'
        self.check_log()

    def close(self):
        """End a run that is not over. The app has no way out of its own, so the system's is used."""
        assert self.process.poll() is None, f'The app exited by itself on {self.page()}:\n' + open(self.log.name).read()
        self.process.terminate()
        try:
            self.process.wait(5)
        except subprocess.TimeoutExpired:
            self.process.kill()
            self.process.wait()
            raise AssertionError('The app did not end when the system told it to')
        self.check_log()

    # The quick way to a page, with a cable in: no network page, and the kept time zone.
    def to_name(self):
        self.go('place.guess')
        self.go('name')

    def to_password(self, name='Maya Lin'):
        self.to_name()
        self.type(name)
        self.go('password')

    def passwords(self, first=PASSWORD, second=PASSWORD):
        self.type(first)
        self.key('Tab')
        self.type(second)


def appearance(mode):
    with open(f'{RUNTIME}/lumen-appearance', 'w') as file:
        file.write(f'{mode} 4263EB 0\n')
    time.sleep(.3)


def tour(prefix, size=None, motion=True, text=None):
    """Every page once, with sample answers, for the screenshots."""
    if not motion:
        os.environ['LUMEN_REDUCED_MOTION'] = '1'
    app = FirstStart(network='wifi', size=size, scan_delay=1.5, text=text)
    app.shot(f'{prefix}-01-hello')
    app.go('internet')
    app.shot(f'{prefix}-02-internet-looking', settle=0)
    time.sleep(1.6)
    # The list has the keyboard and no row has it: nothing is chosen for anyone.
    app.shot(f'{prefix}-02a-internet-arrived')
    app.key('Down')
    app.shot(f'{prefix}-03-internet')
    app.go('internet.password')
    # Too short to be a Wi-Fi password: it is not tried, and it alone is told the length.
    app.type('horse')
    app.stay('internet.password', 'Return')
    app.shot(f'{prefix}-03a-wifi-short')
    app.key('ctrl+a')
    app.type('wrong horse')
    app.key('Return', pause=.25)
    app.shot(f'{prefix}-04-wifi-connecting', settle=0)
    time.sleep(1.5)
    app.shot(f'{prefix}-05-wifi-rejected')
    app.key('ctrl+a')
    app.type(PASSWORD)
    app.go('place.guess')
    app.shot(f'{prefix}-06-zone-kept')
    app.go('place', 'shift+Tab', 'space')
    app.shot(f'{prefix}-07-zone-search')
    app.type('pensa')
    app.key('Return')
    app.shot(f'{prefix}-08-zone-town')
    app.go('name')
    app.type('Maya Lin')
    app.shot(f'{prefix}-09-name')
    app.go('password')
    app.passwords(PASSWORD, 'correct house')
    app.stay('password', 'Return')
    app.shot(f'{prefix}-10-password-differs')
    app.key('ctrl+a')
    app.type(PASSWORD)
    app.set(finish='taken', finish_delay=1.2)
    app.key('Return', pause=.4)
    app.shot(f'{prefix}-11-password-making', settle=0)
    app.wait('name failed taken')
    app.shot(f'{prefix}-12-name-taken')
    app.key('ctrl+a')
    app.type('mayalin')
    app.go('password')
    app.set(finish='account', finish_delay=.3)
    app.go('stop.account failed account')
    app.shot(f'{prefix}-13-stopped')
    app.key('shift+Tab', 'space')
    app.shot(f'{prefix}-14-stopped-saved')
    app.close()

    # Online from the start: no network page, and an estimate with the time to check.
    app = FirstStart(network='online', zone='America/Chicago', synced=True, size=size, text=text)
    time.sleep(1)
    app.go('place.guess')
    app.shot(f'{prefix}-15-zone-estimate')
    app.close()

    # No Wi-Fi and no cable.
    app = FirstStart(network='none', size=size, text=text)
    app.go('internet.none')
    app.shot(f'{prefix}-16-internet-none')
    app.close()
    os.environ.pop('LUMEN_REDUCED_MOTION', None)


# Dense is a 1920 × 1080 laptop screen at 2×: too short for the card, so the pages fill it.
TOURS = dict(light={}, dark={}, dense=dict(size=(960, 540)), compact=dict(size=(360, 640)),
             small=dict(size=(320, 520)), still=dict(motion=False),
             # The large text setting, at its largest and in between.
             large=dict(text=2), large_dark=dict(text=1.5, size=(1280, 720)),
             large_compact=dict(text=2, size=(360, 640)))


def tours(name):
    appearance('dark' if 'dark' in name else 'light')
    tour(name, **TOURS[name])


def straight_through():
    """Wi-Fi, the time, a name and a password, by keyboard alone: one account is asked for and the app leaves."""
    appearance('light')
    app = FirstStart(network='wifi')
    app.go('internet')
    time.sleep(1.2)
    # Connect with nothing chosen asks for a choice.
    app.stay('internet', 'Return')
    app.key('Down')
    app.go('internet.password')
    app.type(PASSWORD)
    app.go('place.guess')
    app.go('name')
    app.type('Maya Lin')
    app.go('password')
    app.passwords()
    assert not app.calls('finish'), 'Something was made before the last page was answered'
    app.key('Return', pause=.3)
    assert app.page() == 'password working', app.page()
    app.ended('signed-in')
    assert app.request() == dict(name='Maya Lin', login='maya', password=PASSWORD, timezone='America/Chicago'), \
        app.request()
    assert app.calls('finish') == ['finish'], app.calls()
    join = json.load(open(f'{app.state}/join.json'))
    assert join == {'ssid': 'Harbor House', 'password': PASSWORD}, join
    # The passwords went to the askers' standard input and nowhere else.
    for kept in (TRACE, app.log.name, f'{app.state}/calls'):
        assert PASSWORD not in open(kept).read(), f'{kept} holds a password'


def wifi():
    """A wrong password then the right one, a cable part way, Skip, and a computer with no Wi-Fi."""
    appearance('light')
    app = FirstStart(network='wifi')
    app.go('internet')
    time.sleep(1.2)
    app.key('Down')
    app.go('internet.password')
    # A wrong password is found out slowly: the system waits out its own attempt,
    # about 25 seconds. The page says what it is doing and answers nothing meanwhile.
    app.set(join_delay=25)
    app.type('wrong horse')
    app.key('Return')
    time.sleep(12)
    app.stay('internet.password', 'Return', 'Escape', settle=1)
    app.shot('33-wifi-connecting-long')
    assert app.calls('network join') == ['network join'], app.calls()
    time.sleep(14)
    app.shot('34-wifi-refused')
    app.set(join_delay=0)
    app.key('ctrl+a')
    app.type(PASSWORD)
    app.go('place.guess')
    assert app.calls('network join') == ['network join'] * 2, app.calls()
    # Now online, Back from the time skips the question that is settled.
    app.go('hello', 'Escape')
    app.go('place.guess')
    app.close()

    # A cable plugged in while the list shows is an answer too, and brings an estimate with it.
    app = FirstStart(network='wifi', zone='America/Denver', synced=True)
    app.go('internet')
    time.sleep(1.2)
    app.set(network='cable')
    time.sleep(6)
    app.shot('30-internet-cable')
    app.go('place.guess')
    app.shot('31-zone-after-cable')
    assert not app.calls('network join')
    app.go('name')
    app.type('Maya Lin')
    app.go('password')
    app.passwords()
    app.key('Return')
    app.ended('signed-in')
    assert app.request()['timezone'] == 'America/Denver', app.request()

    # Skip is the plain button beside Connect: Back, Skip, Connect.
    app = FirstStart(network='wifi')
    app.go('internet')
    time.sleep(1.2)
    app.go('place.guess', 'Tab', 'Tab', 'space')
    assert not app.calls('network join')
    # Not online, so Back from the time is the network page again.
    app.go('internet', 'Escape')
    app.close()

    # No Wi-Fi and no cable: a statement. Try Again finds a connection made meanwhile.
    app = FirstStart(network='none')
    app.go('internet.none')
    app.stay('internet.none', 'shift+Tab', 'space', settle=1.2)
    app.shot('32-internet-none-still')
    app.set(network='online')
    app.go('place.guess', 'space')
    app.close()
    app = FirstStart(network='none')
    app.go('internet.none')
    app.go('place.guess')
    app.close()


def time_zone():
    """An estimate with and without a set clock, the time zone the computer keeps, and the search."""
    appearance('light')
    app = FirstStart(network='online', zone='America/Chicago', synced=True, kept='Europe/Berlin')
    time.sleep(1)
    app.go('place.guess')
    app.shot('40-zone-estimate')
    # The estimate is wrong, say on a work network elsewhere: name a town.
    app.go('place', 'shift+Tab', 'space')
    app.type('miami')
    app.stay('place', 'Return')
    app.shot('41-zone-town')
    app.go('name')
    app.type('Maya Lin')
    app.go('password')
    app.passwords()
    app.key('Return')
    app.ended('signed-in')
    assert app.request()['timezone'] == 'America/New_York', app.request()
    assert app.calls('zone') == ['zone'], app.calls()

    # A clock the network has not set shows no time, only the zone's name.
    app = FirstStart(network='online', zone='America/Chicago', kept='Europe/Berlin')
    time.sleep(1)
    app.go('place.guess')
    app.shot('42-zone-estimate-no-clock')
    app.close()

    # No estimate to be had: the zone the computer was set up with is offered, and the page says so.
    app = FirstStart(network='online', kept='Europe/Berlin', synced=True)
    time.sleep(1)
    app.go('place.guess')
    app.shot('43-zone-kept-clock')
    app.go('name')
    app.type('Maya Lin')
    app.go('password')
    app.passwords()
    app.key('Return')
    app.ended('signed-in')
    assert app.request()['timezone'] == 'Europe/Berlin', app.request()

    # Offline, the same, without a time to check.
    app = FirstStart(network='none', kept='America/Denver')
    app.go('internet.none')
    app.go('place.guess')
    app.shot('44-zone-kept-offline')
    # Back and forward again asks the same question.
    app.go('internet.none', 'Escape')
    app.go('place.guess')
    app.close()

    # Without the table of places there is nothing to choose from: the question
    # is left out both ways, and the computer keeps its time zone.
    app = FirstStart(network='online', kept='Europe/Berlin', places='/nonexistent')
    app.go('name')
    app.go('hello', 'Escape')
    app.go('name')
    app.type('Maya Lin')
    app.go('password')
    app.passwords()
    app.key('Return')
    app.ended('signed-in')
    assert app.request()['timezone'] == 'Europe/Berlin', app.request()

    # A computer whose zone was nobody's choice: the keyboard says whose time zones to offer.
    app = FirstStart(network='none', kept='Etc/UTC', layout='de')
    app.go('internet.none')
    app.go('place')
    app.shot('45-zone-search-german-keyboard')
    app.go('name')
    app.type('Maya Lin')
    app.go('password')
    app.passwords()
    app.key('Return')
    app.ended('signed-in')
    assert app.request()['timezone'] == 'Europe/Berlin', app.request()
    app = FirstStart(network='none', kept='Etc/UTC')
    app.go('internet.none')
    app.go('place')
    # Seven zones and nothing chosen for you: Continue asks for a choice.
    app.stay('place', 'Return')
    app.shot('46-zone-search-choose')
    app.close()


def names():
    """No name, a name that is all punctuation, and a name that gives no sign-in name of its own."""
    appearance('light')
    app = FirstStart(network='online')
    app.to_name()
    app.stay('name', 'Return')
    app.shot('50-name-empty')
    app.type(':::')
    app.stay('name', 'Return')
    app.key('ctrl+a')
    app.type('山田 花子')
    app.shot('51-name-other-script')
    app.go('password')
    # Back keeps what was typed.
    app.go('name', 'Escape')
    app.go('password')
    app.passwords()
    app.key('Return')
    app.ended('signed-in')
    assert app.request()['name'] == '山田 花子' and app.request()['login'] == 'user', app.request()


def passwords():
    """Too short, and two that differ. Nothing is asked of the system until both are right."""
    appearance('light')
    app = FirstStart(network='online')
    app.to_password()
    app.stay('password', 'Return')
    app.passwords('short', 'short')
    app.stay('password', 'Return')
    app.shot('55-password-short')
    app.key('ctrl+a')
    app.type(PASSWORD)
    app.key('Tab', 'ctrl+a')
    app.type('correct house')
    app.stay('password', 'Return')
    app.shot('56-password-differs')
    assert not app.calls('finish'), app.calls()
    # A password is never copied out of its field. A name is, by the usual keys, though there is no menu.
    app.key('ctrl+a', 'ctrl+c')
    app.go('name', 'Escape')
    app.key('End', 'ctrl+v', 'ctrl+a', 'ctrl+c', 'End', 'ctrl+v')
    # Forward again keeps both password fields.
    app.go('password')
    app.stay('password', 'Return')
    app.key('ctrl+a')
    app.type(PASSWORD)
    app.key('Return')
    app.ended('signed-in')
    assert app.request()['password'] == PASSWORD and app.request()['name'] == 'Maya LinMaya Lin', app.request()['name']


# Where each failure of Finish leaves the person while the computer still has no account.
ANSWERS = dict(name='name', login='name', taken='name', home='name', password='password')
STOPS = {'timezone': 'stop.zone', 'account': 'stop.account', 'rules': 'stop.account', 'bad-request': 'stop.account',
         'failed': 'stop.account', 'unavailable': 'stop.account', 'refused': 'stop.account', 'die': 'stop.account'}


def failures():
    """Every way making the account can fail: one sentence beside the answer at fault, or a stop page."""
    appearance('light')
    for code, step in ANSWERS.items():
        app = FirstStart(network='online', finish=code, finish_delay=.3)
        app.to_password()
        app.passwords()
        app.go(f'{step} failed {code}')
        app.shot(f'60-turned-down-{code}')
        # Asked whether first start is still due, once at launch and once after the failure.
        assert app.calls('status') == ['status'] * 2, app.calls()
        app.set(finish='ok')
        if step == 'password':
            # The page stays and both fields are kept.
            app.key('ctrl+a')
            app.type('another horse')
            app.key('Tab', 'ctrl+a')
            app.type('another horse')
        else:
            # The field at fault has the keyboard: the name, or the sign-in name that now shows.
            app.key('ctrl+a')
            app.type('Maya' if code == 'name' else 'maya2')
            app.shot(f'61-corrected-{code}')
            app.go('password')
        app.key('Return')
        app.ended('signed-in')
        request = app.request()
        if step == 'password':
            assert request['password'] == 'another horse'
        elif code == 'name':
            assert request['name'] == 'Maya' and request['login'] == 'maya', request
        else:
            assert request['name'] == 'Maya Lin' and request['login'] == 'maya2', request

    for mode, page in STOPS.items():
        code = 'failed' if mode == 'die' else mode
        app = FirstStart(network='online', finish=mode, finish_delay=.3)
        app.to_password()
        app.passwords()
        app.go(f'{page} failed {code}')
        app.shot(f'62-stopped-{mode}')
        assert app.calls('status') == ['status'] * 2, app.calls()
        # Save Details is in the page, before its action.
        app.key('shift+Tab', 'space')
        details = app.details()
        assert f'"code":"{code}"' in details.replace(' ', ''), details
        for typed in (PASSWORD, 'Maya', 'maya'):
            assert typed not in details, f'The saved details hold "{typed}"'
        app.key('Tab')
        if mode == 'timezone':
            # The one answer at fault is asked again, and the others stand.
            app.set(finish='ok')
            app.go('place.guess')
            app.go('name')
            app.go('password')
            app.key('Return')
        else:
            # Failing again keeps the page, and says so.
            app.stay(f'{page} failed {code}', 'Return', settle=1.2)
            if mode == 'account':
                app.shot('63-stopped-again')
            app.set(finish='ok')
            app.key('Return')
        app.ended('signed-in')
        assert app.request()['login'] == 'maya' and app.request()['password'] == PASSWORD

    # Details that cannot be saved: the page says so and stays.
    app = FirstStart(network='online', finish='account', finish_delay=.3, details='/nonexistent')
    app.to_password()
    app.passwords()
    app.go('stop.account failed account')
    app.stay('stop.account failed account', 'shift+Tab', 'space')
    app.shot('64-details-not-saved')
    assert not os.path.exists(DETAILS)
    app.close()

    # The account exists after all: the app leaves, and the sign-in screen has someone to offer.
    for mode in ('sign-in', 'die-made'):
        app = FirstStart(network='online', finish=mode, finish_delay=.3, sign_in_delay=.3)
        app.to_password()
        app.passwords()
        app.key('Return')
        app.ended('left')
    app = FirstStart(network='online', finish='refused')
    app.to_password()
    app.passwords()
    app.set(status='refused')
    app.key('Return')
    app.ended('left')


def never_answering():
    """A helper that never answers: the page says it is still working, then stops, and the person can try again."""
    appearance('light')
    app = FirstStart(network='online', finish='hang', limit=5)
    app.to_password()
    app.passwords()
    app.key('Return')
    time.sleep(3)
    assert app.page() == 'password working', app.page()
    app.shot('70-still-working')
    # Nothing answers while it works: not the keys, not Back.
    app.stay('password working', 'Escape', 'Return')
    app.wait('stop.slow failed slow', 15)
    app.shot('71-stopped-slow')
    app.set(finish='ok')
    app.key('Return')
    app.ended('signed-in')
    assert app.calls('finish') == ['finish'] * 2, app.calls()

    # Nothing says whether an account exists either. The app leaves, and the
    # session starts it again if the computer still has none.
    app = FirstStart(network='online', finish='hang', limit=2, status_limit=2)
    app.to_password()
    app.passwords()
    app.set(status='hang')
    app.key('Return')
    app.ended('left', 15)


def starts():
    """What the app finds when it starts: an account already made, no helper, and a start after a crash."""
    appearance('light')
    app = FirstStart(status='refused', expect_exit=True)
    app.ended('left')

    app = FirstStart(status='unavailable', first='stop.unavailable')
    app.shot('75-stopped-unavailable')
    app.stay('stop.unavailable', 'Return', settle=1.2)
    app.shot('76-stopped-unavailable-still')
    app.set(status='armed')
    app.go('hello')
    app.close()

    # A helper that says nothing at all.
    app = FirstStart(status='hang', status_limit=2)
    app.wait('stop.unavailable')
    app.close()

    # Killed part way and started again by the session: the first page, and
    # the network that was joined is still joined.
    app = FirstStart(network='wifi')
    app.go('internet')
    time.sleep(1.2)
    app.key('Down')
    app.go('internet.password')
    app.type(PASSWORD)
    app.go('place.guess')
    app.go('name')
    app.type('Maya')
    app.process.kill()
    app.process.wait()
    again = FirstStart(network='online')
    again.go('place.guess')
    again.go('name')
    again.type('Maya Lin')
    again.go('password')
    again.passwords()
    again.key('Return')
    again.ended('signed-in')


def no_way_out():
    """Nothing closes the window or quits the app, and Escape on the first page does nothing."""
    appearance('light')
    app = FirstStart(network='online')
    for keys in ('Escape', 'ctrl+w', 'ctrl+q', 'alt+F4', 'ctrl+m'):
        app.stay('hello', keys, settle=.4)
    app.go('place.guess')
    for keys in ('ctrl+w', 'ctrl+q', 'alt+F4'):
        app.stay('place.guess', keys, settle=.4)
    # Escape is Back, as far as the first page and no further.
    app.go('hello', 'Escape')
    app.stay('hello', 'Escape')
    assert app.xdo('search', '--onlyvisible', '--name', '^LumenStep$').split() == [app.window]
    # The system's own word ends it, as at shutdown.
    app.close()


def keyboard():
    """Tab and Shift+Tab around a page, and Shut Down at the end of the way round."""
    appearance('light')
    app = FirstStart(network='online')
    app.to_name()
    # Backwards from the decision is the last stop: Shut Down. One press only asks for another.
    app.key('shift+Tab', 'space')
    app.shot('80-shut-down-asked')
    time.sleep(.5)
    assert not app.shutdowns(), app.shutdowns()
    app.key('space')
    time.sleep(.6)
    assert app.shutdowns() == ['poweroff --no-wall --no-ask-password'], app.shutdowns()
    app.close()

    app = FirstStart(network='online', shutdown='refused')
    app.to_name()
    app.type('Maya Lin')
    # Forwards: the name, Change Sign-In Name, Back, Continue, Shut Down.
    app.key('Tab', 'Tab', 'Tab', 'Tab', 'space')
    # The second press counts for twelve seconds and no longer.
    time.sleep(13)
    app.key('space')
    time.sleep(.5)
    assert not app.shutdowns(), app.shutdowns()
    app.key('space')
    time.sleep(.8)
    assert len(app.shutdowns()) == 1, app.shutdowns()
    # The system refused: the page says how else to turn the computer off, and carries on.
    app.shot('81-shut-down-refused')
    # One more Tab is the name again, and the one after it the way to a sign-in name of one's own.
    app.key('Tab', 'End')
    app.type(' Okafor')
    app.key('Tab', 'space')
    app.shot('82-sign-in-name')
    app.key('ctrl+a')
    app.type('mayao')
    app.go('password')
    app.passwords()
    app.key('Return')
    app.ended('signed-in')
    assert app.request()['name'] == 'Maya Lin Okafor' and app.request()['login'] == 'mayao', app.request()

    # On the password page Shut Down is off while the account is made.
    app = FirstStart(network='online', finish_delay=2)
    app.to_password()
    app.passwords()
    app.key('Return')
    app.key('Tab', 'Tab', 'Tab', 'space', 'space', pause=.1)
    app.ended('signed-in')
    assert not app.shutdowns(), app.shutdowns()


def main():
    scenarios = dict(straight_through=straight_through, wifi=wifi, time_zone=time_zone, names=names,
                     passwords=passwords, failures=failures, never_answering=never_answering, starts=starts,
                     no_way_out=no_way_out, keyboard=keyboard)
    scenarios.update({f'tour_{name}': lambda name=name: tours(name) for name in TOURS})
    failed = []
    for name, scenario in scenarios.items():
        if ONLY and name not in ONLY and not (name.startswith('tour_') and 'tours' in ONLY):
            continue
        said = name.replace('_', ' ')
        try:
            scenario()
        except Exception:
            # Say what the screen showed, and leave nothing behind for the next scenario to find.
            traceback.print_exc()
            subprocess.run(['import', '-window', 'root', f'{OUT}/failed-{name}.png'])
            for app in FirstStart.started:
                if app.process.poll() is None:
                    app.process.kill()
                    app.process.wait()
            os.environ.pop('LUMEN_REDUCED_MOTION', None)
            failed.append(said)
            print(f'First start {said} FAILED', flush=True)
        else:
            print(f'First start {said} passed', flush=True)
        FirstStart.started.clear()
    if failed:
        sys.exit('Failed: ' + ', '.join(failed))


if __name__ == '__main__':
    main()
