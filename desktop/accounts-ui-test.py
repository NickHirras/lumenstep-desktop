# SPDX-License-Identifier: GPL-2.0-or-later
"""Drive the native Online Accounts page with synthetic accounts under Xvfb.

Run inside the disposable test container with the compiled LumenSettings app,
the Lumen theme and an output directory. It never touches a real account, home
or service. The settings socket is a private socketpair, as in the shell.
"""
import json
import os
import socket
import subprocess
import sys
import time

# The sentences a person reads about Drive, from where the shell and the account service keep them.
sys.path[:0] = [os.path.dirname(os.path.abspath(__file__)), os.path.dirname(os.path.abspath(__file__)) + '/../google']
import drive_mount
import online_accounts

APP, THEME, OUT = sys.argv[1:4]
GOOGLE, IMAP, POP, DAV = 'google-1', 'imap-1', 'pop-1', 'dav-1'
ACCOUNTS = [
    dict(id=GOOGLE, email='robin.hill@example.invalid', provider='Google', enabled=['mail', 'calendar', 'contacts'],
         available=['mail', 'calendar', 'contacts', 'files'], attention=False, status='Up to date · 2 minutes ago'),
    dict(id=IMAP, email='robin@mail.example.invalid', provider='IMAP', enabled=['mail'],
         available=['mail'], attention=False, status='Syncing…'),
    dict(id=POP, email='old-box@example.invalid', provider='POP', enabled=['mail'],
         available=['mail'], attention=True, status='Sign-in failed. Check the password.'),
    dict(id=DAV, email='robin@cloud.example.invalid', provider='WebDAV', enabled=['calendar', 'contacts'],
         available=['calendar', 'contacts'], attention=False, status='Up to date · just now'),
]


def state(**online):
    base = dict(loaded=True, accounts=ACCOUNTS, row={}, error='', note='', busy=False, consent=False, added=0)
    base.update(online)
    return dict(accounts=1, personal=1, seat=1, manager=0, inputs={}, note='', page=9, online=base)


class Driver:
    def __init__(self):
        self.mine, theirs = socket.socketpair()
        env = dict(os.environ, LUMEN_SESSION_TEST='1', LUMEN_OUT=OUT)
        self.process = subprocess.Popen([APP + '/LumenSettings', '-GSTheme', THEME, '-GSSuppressAppIcon', 'YES'],
                                        stdin=theirs, env=env)
        theirs.close()
        self.mine.settimeout(.2)
        self.buffer = b''
        self.window = None

    def send(self, payload):
        self.mine.sendall(json.dumps(payload).encode() + b'\n')

    def messages(self, wait=.6):
        found = []
        end = time.time() + wait
        while time.time() < end:
            try:
                chunk = self.mine.recv(65536)
            except socket.timeout:
                continue
            if not chunk:
                raise AssertionError('Settings closed its channel unexpectedly')
            self.buffer += chunk
            while b'\n' in self.buffer:
                line, self.buffer = self.buffer.split(b'\n', 1)
                found.append(json.loads(line))
        return found

    def xdo(self, *args):
        return subprocess.run(['xdotool', *args], check=True, capture_output=True, text=True).stdout.strip()

    def find(self):
        self.window = self.xdo('search', '--sync', '--onlyvisible', '--name', '^System Settings$').split()[0]
        self.xdo('windowfocus', self.window, 'sleep', '.4')

    def click(self, x, y):
        self.xdo('mousemove', '--window', self.window, str(x), str(y), 'sleep', '.1',
                 'mousedown', '1', 'sleep', '.1', 'mouseup', '1', 'sleep', '.3')

    def frames(self):
        with open(f'{OUT}/settings-frames.json', encoding='utf-8') as f:
            return json.load(f)

    def frame(self, key):
        return self.frames()[key]

    def said(self):
        """What the strip under the page says, and what each row says under itself."""
        time.sleep(.4)
        with open(f'{OUT}/settings-notes.json', encoding='utf-8') as f:
            return json.load(f)

    def under(self, key, words, error=False):
        """The row of this control says these words under itself, as an error or not, and the strip does not."""
        said = self.said()
        row = said['rows'].get(key)
        assert row and (row['words'], row['error']) == (words, error), (key, words, error, said)
        assert said['strip'] != words, said
        _, cy, _, height = self.frame(key)
        assert row['top'] >= cy + height / 2 - 1, (key, row, self.frame(key))
        return row

    def click_key(self, key, dx=0):
        cx, cy, _, _ = self.frame(key)
        self.click(cx + dx, cy)

    def type(self, text):
        self.xdo('type', '--delay', '40', '--clearmodifiers', text)
        time.sleep(.2)

    def key(self, name):
        self.xdo('key', '--clearmodifiers', name)
        time.sleep(.3)

    def shot(self, name):
        time.sleep(.5)
        subprocess.run(['import', '-window', self.window, f'{OUT}/{name}.png'], check=True)

    def appearance(self, mode):
        with open(os.environ['XDG_RUNTIME_DIR'] + '/lumen-appearance', 'w') as f:
            f.write(f'{mode} 1766D8 0\n')
        time.sleep(1.2)


def expect(messages, key, value=None):
    for message in messages:
        if message[0] == key and (value is None or message[1] == value):
            return message
    raise AssertionError(f'{key} {value} not in {messages}')


ADD_IDLE = 'Google, CalDAV and CardDAV use a secure sign-in window.'
ADD_WAITING = 'Finish in the sign-in window. This page updates when you’re done.'


def check_add_in_view(d):
    """Adding another account is in view as the page opens, between the account menu and that account's switches."""
    def look(first):
        time.sleep(.5)
        frames = d.frames()
        height = int(d.xdo('getwindowgeometry', '--shell', d.window).split('HEIGHT=')[1].split()[0])
        for key in 'accounts.consent', 'accounts.mail':
            _, cy, _, h = frames[key]
            assert frames['accountPicker'][1] < cy < frames[first][1], (key, frames)
            assert cy + h / 2 < height, (key, frames[key], height)
        return frames, height
    frames, height = look(f'accounts.toggle.mail.{GOOGLE}')
    # The status strip takes the bottom of the window. The longest account still shows its last button above it.
    _, cy, _, h = frames[f'accounts.remove.{GOOGLE}']
    assert cy + h / 2 <= height - 56, (cy, h, height)
    d.under('accounts.consent', ADD_IDLE)
    d.shot('accounts-default-size')
    print('Verified both ways to add an account are in view at the default size, above the chosen account\'s switches, and Disconnect… is too')


def check_offer(d):
    """Drive is offered where LumenStep can sign in to it. Elsewhere only a Drive that is already on has a row."""
    def google(**changes):
        return [dict(ACCOUNTS[0], **changes), *ACCOUNTS[1:]]

    def absent():
        time.sleep(.5)
        said = d.said()
        assert switch not in d.frames() and switch not in said['rows'], (d.frames().keys(), said)
        # Nothing is shown disabled and nothing says why: the page does not mention Drive at all.
        assert not said['strip'] and not [row for row in said['rows'].values() if 'Drive' in row['words']], said
    switch, below = f'accounts.toggle.files.{GOOGLE}', f'accounts.remove.{GOOGLE}'
    d.under(switch, 'Turn on to see your Google Drive in Files.')
    d.shot('accounts-drive-offered')
    offered = d.frame(below)[1]
    # A build without a registration with Google: the account service does not offer Drive.
    without = google(available=['mail', 'calendar', 'contacts'])
    d.send(state(accounts=without))
    absent()
    assert d.frame(below)[1] < offered, (d.frame(below), offered)
    d.shot('accounts-drive-not-offered')
    print('Verified an account that is not offered Drive has no Drive row, disabled or otherwise, and no sentence about it')
    # There, a Drive that was turned on before is still on: its row is as it always was.
    d.send(state(accounts=google(enabled=['mail', 'calendar', 'contacts', 'files'],
                                 drive=dict(status=drive_mount.READY, attention=False))))
    d.under(switch, drive_mount.READY)
    assert d.frame(below)[1] == offered, (d.frame(below), offered)
    d.shot('accounts-drive-already-on')
    # Turn it off with the keyboard: from the account's menu, Tab passes the two ways to add an account
    # and goes down the switches to Drive.
    d.click_key('accountPicker')
    d.key('Escape')
    for _ in range(6):
        d.key('Tab')
    d.messages(.1)
    d.key('space')
    expect(d.messages(), 'accounts.toggle', [GOOGLE, 'files', False])
    d.send(state(accounts=google(), busy=True))
    time.sleep(.3)
    # Off, it is gone. Focus is not lost with it: it goes on to what followed the switch.
    d.send(state(accounts=without))
    absent()
    d.shot('accounts-drive-turned-off')
    d.messages(.1)
    d.key('space')
    time.sleep(.6)
    subprocess.run(['import', '-window', 'root', f'{OUT}/accounts-drive-turned-off-focus.png'], check=True)
    assert not [m for m in d.messages(.3) if m[0] == 'accounts.remove'], 'Disconnect asks first'
    d.key('Tab')
    d.key('space')
    expect(d.messages(), 'accounts.remove', GOOGLE)
    d.send(state())
    d.under(switch, 'Turn on to see your Google Drive in Files.')
    d.messages(.1)
    print('Verified a Drive that is already on keeps its row where Drive is not offered, is turned off by keyboard '
          'and is gone, with focus on Disconnect…')


def check_drive(d):
    """Turning Drive on for a Google account: what the page says from the switch to the files in Files."""
    def google(**changes):
        return [dict(ACCOUNTS[0], enabled=['mail', 'calendar', 'contacts', 'files'], **changes), *ACCOUNTS[1:]]
    def about(sentence, error, service='files'):
        return dict(id=GOOGLE, service=service, text=sentence, error=error)

    def drive(sentence, attention=False):
        return google(drive=dict(status=sentence, attention=attention))
    switch, below = f'accounts.toggle.files.{GOOGLE}', f'accounts.remove.{GOOGLE}'
    address = ACCOUNTS[0]['email']
    # Off, the row says what turning it on is for, so its room is there before anything happens.
    d.under(switch, 'Turn on to see your Google Drive in Files.')
    still, lower = d.frame(switch), [d.frame(below)[1]]

    def settled(words, error=False):
        """The sentence is under the switch, which has not moved. What is below never moves back up."""
        d.under(switch, words, error)
        assert d.frame(switch) == still, (words, d.frame(switch), still)
        lower.append(d.frame(below)[1])
        assert lower[-1] >= lower[-2], (words, lower)
    d.messages(.1)
    d.click_key(switch)
    expect(d.messages(), 'accounts.toggle', [GOOGLE, 'files', True])
    # Google asks in the browser. Until that is over the row says what is happening, under the switch,
    # and the page holds still.
    # The sign-in can be stopped: while everything else waits, this one switch stays usable, and turning
    # it off is the person's way out.
    waiting = state(accounts=google(), busy=True, signIn=GOOGLE, row=about(online_accounts.DRIVE_SIGN_IN, False))
    d.send(waiting)
    settled(online_accounts.DRIVE_SIGN_IN)
    d.shot('accounts-drive-signing-in')
    d.click_key(f'accounts.toggle.calendar.{GOOGLE}')
    assert not [m for m in d.messages(.4) if m[0] == 'accounts.toggle'], 'the other switches wait'
    print('Verified the Drive switch asks for Drive and the page waits for the browser, with the sentence under it')
    d.click_key(switch)
    expect(d.messages(), 'accounts.toggle', [GOOGLE, 'files', False])
    # Turned off, the sign-in is being stopped and nothing more can be asked of it.
    d.send(state(busy=True))
    settled('Turn on to see your Google Drive in Files.')
    d.click_key(switch)
    assert not [m for m in d.messages(.4) if m[0] == 'accounts.toggle'], 'a switch waits while its sign-in stops'
    d.send(state())
    settled('Turn on to see your Google Drive in Files.')
    # Cancel on Google's page: nothing went wrong, so the row says it plainly.
    d.send(state(row=about(drive_mount.CANCELLED, False)))
    settled(drive_mount.CANCELLED)
    d.shot('accounts-drive-cancelled')
    print('Verified a sign-in can be turned off while it waits, and that Cancel on Google\'s page is said plainly')
    d.send(state(accounts=drive('Getting Drive ready…')))
    settled('Getting Drive ready…')
    d.shot('accounts-drive-getting-ready')
    d.send(state(accounts=drive(drive_mount.READY)))
    settled(drive_mount.READY)
    d.shot('accounts-drive-ready')
    # Drive stopped. That is about Drive and not about the account, whose own line stays as it was.
    d.send(state(accounts=drive(drive_mount.STOPPED, True)))
    settled(drive_mount.STOPPED, error=True)
    d.shot('accounts-drive-stopped')
    # The sign-in went wrong: Drive is off again, and the row says what to do.
    for name, sentence in (('different-account', drive_mount.DIFFERENT.format(email=address)),
                           ('not-finished', drive_mount.UNFINISHED), ('not-set-up', drive_mount.NOT_SET_UP)):
        d.send(state(row=about(sentence, True)))
        settled(sentence, error=True)
        d.shot(f'accounts-drive-{name}')
    d.send(state())
    settled('Turn on to see your Google Drive in Files.')
    assert lower[-1] == max(lower), lower
    regular = d.under(switch, 'Turn on to see your Google Drive in Files.')['height']
    print('Verified every Drive sentence is under the Drive switch, which never moved, and that the row '
          f'kept the room of its longest sentence: what is below went from {lower[0]} to {lower[-1]}')
    # A compact window: the sentence wraps under its row.
    d.xdo('windowsize', d.window, '320', '760', 'sleep', '.4')
    d.send(waiting)
    assert d.under(switch, online_accounts.DRIVE_SIGN_IN)['height'] > regular, 'a long sentence takes more lines at 320'
    d.shot('accounts-drive-signing-in-compact')
    d.send(state(row=about(drive_mount.UNFINISHED, True)))
    d.under(switch, drive_mount.UNFINISHED, error=True)
    d.shot('accounts-drive-not-finished-compact')
    d.xdo('windowsize', d.window, '825', '1000', 'sleep', '.6')
    # Another switch that could not be changed says so under itself.
    refused = "That didn't work. Unlock your saved passwords if asked, then try again."
    d.send(state(row=about(refused, True, 'contacts')))
    d.under(f'accounts.toggle.contacts.{GOOGLE}', refused, error=True)
    d.under(switch, 'Turn on to see your Google Drive in Files.')
    d.shot('accounts-switch-refused')
    # What a switch of another account said has no row on this page, so the strip says it.
    d.send(state(row=dict(id=IMAP, service='mail', text=refused, error=True)))
    assert d.said()['strip'] == refused and switch in d.said()['rows'], d.said()
    print('Verified another switch says what went wrong under itself, and the strip speaks for a switch not on the page')
    d.send(state())
    time.sleep(.3)
    d.messages(.1)
    print('Captured Drive signing in, getting ready, ready, stopped and three ways the sign-in fails')


def check_preferences(d):
    delivery = dict(chime=True, apps=[dict(id='org.example.Mail', name='Mail', mode='panel')])
    d.send(dict(state(), page=12, notifications=delivery, canUndo=True, canRedo=True))
    d.shot('notifications-light')
    d.key('ctrl+f')
    d.type('chime')
    d.key('Return')
    d.key('space')
    assert expect(d.messages(), 'notifications', ['chime', False])[1][1] is False
    d.key('ctrl+z')
    d.key('ctrl+shift+z')
    assert d.messages() == [['undo', ''], ['redo', '']]
    # Undo and Redo came from the menu. The failure answers the chime switch, so it is said under that switch.
    failed = 'Could not save notification preferences. Check the notification service and try again.'
    d.send(dict(notifications=delivery, notePage=12, noteFor='notifications', noteError=True, note=failed))
    d.under('chime', failed, error=True)
    d.shot('notifications-failed')
    d.key('Tab')
    d.key('space')
    d.key('Down')
    d.key('Return')
    expect(d.messages(), 'notifications', ['org.example.Mail', 'history'])
    d.xdo('windowsize', d.window, '320', '560', 'sleep', '.4')
    d.shot('notifications-compact')
    print('Verified search, chime, undo and redo, recovery, and delivery by app ID')

    # Keep the preview decision attached to its owner. Only the shell owns the deadline.
    for keys, action in [(('Return',), 'revert'), (('Tab', 'Tab', 'Escape'), 'revert'),
                         (('Tab', 'Tab', 'space'), 'keep')]:
        d.send(dict(page=3, screens={'seconds': 15}))
        d.shot('display-review')
        for key in keys:
            d.key(key)
        assert d.messages() == [['display.' + action, '']]
        d.send(dict(page=3, screens={}))
        time.sleep(.4)
    print('Verified the default and Escape revert display changes, and explicit Keep works')
    d.key('ctrl+w')
    assert d.process.wait(timeout=4) == 0


def main():
    d = Driver()
    try:
        d.find()
        d.send(state())
        time.sleep(.8)
        check_add_in_view(d)
        # Tall enough to show the whole page without scrolling, and all of it on the screen,
        # so that a capture has the line under the page as well.
        d.xdo('windowmove', d.window, '10', '10', 'windowsize', d.window, '825', '1000', 'sleep', '.6')
        d.send(state(loaded=False, accounts=[]))
        time.sleep(.8)
        expect(d.messages(), 'accounts.refresh')
        print('Verified first visit asks the shell to refresh')
        d.shot('accounts-loading')
        d.send(state(accounts=[]))
        d.under('accounts.consent', ADD_IDLE)
        d.shot('accounts-empty')
        d.send(state())
        d.shot('accounts-light')
        # Switch by its label, then select another account and test a disabled service.
        d.messages(.1)
        d.click_key(f'accounts.toggle.calendar.{GOOGLE}', dx=-180)
        expect(d.messages(), 'accounts.toggle', [GOOGLE, 'calendar', False])
        print('Verified a switch sends the account id, service and new state')
        d.click_key('accountPicker')
        d.key('Down')
        d.key('Return')
        d.send(state(accounts=list(reversed(ACCOUNTS))))
        time.sleep(.5)
        d.click_key(f'accounts.toggle.calendar.{IMAP}')
        assert not [m for m in d.messages(.4) if m[0] == 'accounts.toggle'], 'unavailable service must stay inert'
        d.send(state())
        time.sleep(.3)
        d.click_key('accountPicker')
        d.key('Home')
        d.key('Return')
        print('Verified an unavailable service cannot be switched')
        check_offer(d)
        check_drive(d)
        d.click_key(f'accounts.remove.{GOOGLE}')
        time.sleep(.6)
        subprocess.run(['import', '-window', 'root', f'{OUT}/accounts-disconnect-confirm.png'], check=True)
        assert not [m for m in d.messages(.3) if m[0] == 'accounts.remove'], 'removal needs confirmation'
        d.key('Return')  # Cancel is the default action in the owner-bound sheet.
        assert not [m for m in d.messages(.4) if m[0] == 'accounts.remove'], 'Cancel must not remove'
        d.click_key(f'accounts.remove.{GOOGLE}')
        d.key('Tab')
        d.key('space')
        expect(d.messages(), 'accounts.remove', GOOGLE)
        # An account that could not be disconnected says so under its own Disconnect button.
        d.send(state(row=dict(id=GOOGLE, service='remove', text="That didn't work. Try again.", error=True)))
        d.under(f'accounts.remove.{GOOGLE}', "That didn't work. Try again.", error=True)
        d.shot('accounts-disconnect-failed')
        d.send(state())
        print('Verified Disconnect asks first, Cancel keeps the account, confirming sends its id and a failure is under the button')
        d.click_key('accounts.mail')
        time.sleep(.3)
        d.shot('accounts-mail-form')
        d.click_key('accounts.protocol')
        d.key('Down')
        d.key('Return')
        d.shot('accounts-mail-form-pop')
        d.click_key('accounts.protocol')
        d.key('Up')
        d.key('Return')
        d.click_key('draft.email')
        d.type('robin@example.invalid')
        # A background refresh redraws the page and must keep text and focus.
        d.send(state(accounts=ACCOUNTS[:3]))
        time.sleep(.5)
        d.type('x')
        d.send(state(accounts=ACCOUNTS[:3], error='Refresh failed. Showing the last known accounts.'))
        time.sleep(.5)
        d.type('y')
        d.shot('accounts-mail-form-typing')
        print('Verified typing survives a refresh')
        d.key('BackSpace'); d.key('BackSpace')
        d.send(state(accounts=ACCOUNTS[:3]))
        time.sleep(.5)
        d.key('Tab'); d.key('Tab'); d.key('Tab')
        d.type('imap.example.invalid')
        d.key('Tab')
        d.type('')
        d.key('Tab')
        d.type('smtp.example.invalid')
        d.messages(.1)
        d.click_key('accounts.submit')  # Add Account before entering a password
        assert not [m for m in d.messages(.4) if m[0] == 'accounts.add'], 'an incomplete form must not be sent'
        d.under('accounts.submit', 'Enter your email address, both server names and your password.', error=True)
        d.shot('accounts-mail-form-incomplete')
        d.click_key('draft.password')
        d.type('correct-horse')
        d.shot('accounts-mail-form-filled')
        d.messages(.1)
        d.key('Return')
        sent = expect(d.messages(), 'accounts.add')[1]
        assert sent['email'] == 'robin@example.invalid' and sent['host'] == 'imap.example.invalid', sent
        assert sent['smtp_host'] == 'smtp.example.invalid' and sent['password'] == 'correct-horse', sent
        assert sent['protocol'] == 'imap', sent
        print('Verified Return submits the form with the password and protocol')
        # What became of Add Account is under Add Account.
        def adding(words, error=False, **more):
            return state(row=dict(id='', service='add', text=words, error=error), **more)
        d.send(adding('Checking the mail server…', busy=True))
        d.under('accounts.submit', 'Checking the mail server…')
        d.shot('accounts-adding')
        d.send(adding('Could not sign in. Check the password and server.', error=True))
        d.under('accounts.submit', 'Could not sign in. Check the password and server.', error=True)
        d.shot('accounts-add-failed')
        assert d.process.poll() is None
        # The form closes, so that the account was added is said to the page.
        d.send(state(added=1, note='Account added.'))
        assert d.said()['strip'] == 'Account added.', d.said()
        d.shot('accounts-added')
        print('Verified a successful add closes the form')
        d.messages(.1)
        d.send(state())
        time.sleep(.3)
        still = d.frame(f'accounts.toggle.mail.{GOOGLE}')
        d.send(state(consent=True))
        d.under('accounts.consent', ADD_WAITING)
        assert d.frame(f'accounts.toggle.mail.{GOOGLE}') == still, 'waiting for the sign-in window moves nothing'
        d.shot('accounts-consent-waiting')
        d.click_key('accounts.consent')
        assert not [m for m in d.messages(.4) if m[0] == 'accounts.consent'], 'one sign-in window at a time'
        d.send(state())
        d.under('accounts.consent', ADD_IDLE)
        d.click_key('accounts.consent')
        expect(d.messages(), 'accounts.consent')
        missing = 'Could not open the account sign-in window.'
        d.send(state(row=dict(id='', service='consent', text=missing, error=True)))
        d.under('accounts.consent', missing, error=True)
        assert d.frame(f'accounts.toggle.mail.{GOOGLE}') == still, 'a failure moves nothing'
        d.shot('accounts-consent-failed')
        d.send(state())
        # A compact window: the label goes above, and the two buttons wrap under it.
        d.xdo('windowsize', d.window, '320', '760', 'sleep', '.4')
        d.shot('accounts-add-compact')
        d.xdo('windowsize', d.window, '825', '1000', 'sleep', '.6')
        print('Verified Google/CalDAV setup request, and that a window which did not open is said under its button')
        d.appearance('dark')
        d.send(state(note='Account disconnected from LumenStep.'))
        d.shot('accounts-dark')
        d.appearance('light')
        d.messages(.1)
        refresh = expect(d.messages(7), 'accounts.refresh')
        print('Verified automatic refresh while the page is visible', refresh)
        check_preferences(d)
    finally:
        d.process.terminate()


main()
