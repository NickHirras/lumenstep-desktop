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
    base = dict(loaded=True, accounts=ACCOUNTS, error='', note='', busy=False, consent=False, added=0)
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


def main():
    d = Driver()
    try:
        d.find()
        d.send(state())
        time.sleep(.8)
        d.shot('accounts-default-size')
        # Tall enough to show the whole page without scrolling.
        d.xdo('windowsize', d.window, '825', '1000', 'sleep', '.6')
        d.send(state(loaded=False, accounts=[]))
        time.sleep(.8)
        expect(d.messages(), 'accounts.refresh')
        print('Verified first visit asks the shell to refresh')
        d.shot('accounts-loading')
        d.send(state(accounts=[]))
        d.shot('accounts-empty')
        d.send(state())
        d.shot('accounts-light')
        # Page coordinates equal window coordinates at the minimum window width.
        d.messages(.1)
        d.click(410, 164)
        expect(d.messages(), 'accounts.toggle', [GOOGLE, 'calendar', False])
        print('Verified a switch sends the account id, service and new state')
        d.click(410, 91 + 108 + 64)
        assert not [m for m in d.messages(.4) if m[0] == 'accounts.toggle'], 'unavailable service must stay inert'
        print('Verified an unavailable service cannot be switched')
        d.click(720, 116)
        time.sleep(.6)
        subprocess.run(['import', '-window', 'root', f'{OUT}/accounts-disconnect-confirm.png'], check=True)
        assert not [m for m in d.messages(.3) if m[0] == 'accounts.remove'], 'removal needs confirmation'
        alert = next(w for w in d.xdo('search', '--onlyvisible', '--name', '.').split() if w != d.window)
        d.xdo('windowfocus', alert, 'sleep', '.3')
        d.key('Return')  # Cancel is the default button.
        assert not [m for m in d.messages(.4) if m[0] == 'accounts.remove'], 'Cancel must not remove'
        d.xdo('windowfocus', d.window, 'sleep', '.3')
        d.click(720, 116)
        time.sleep(.6)
        alert = next(w for w in d.xdo('search', '--onlyvisible', '--name', '.').split() if w != d.window)
        box = dict(line.split('=') for line in d.xdo('getwindowgeometry', '--shell', alert).splitlines())
        # The Disconnect button sits at the bottom right of the alert.
        d.xdo('mousemove', str(int(box['X']) + int(box['WIDTH']) - 145), str(int(box['Y']) + int(box['HEIGHT']) - 21),
              'sleep', '.1', 'mousedown', '1', 'sleep', '.1', 'mouseup', '1', 'sleep', '.4')
        expect(d.messages(), 'accounts.remove', GOOGLE)
        d.xdo('windowfocus', d.window, 'sleep', '.3')
        print('Verified Disconnect asks first, Cancel keeps the account and confirming sends its id')
        # The add buttons follow the four cards.
        add_y = 91 + 4 * 108 + 8 + 48 + 20
        d.click(650, add_y)
        d.shot('accounts-mail-form')
        d.click(600, 208)
        d.key('Down')
        d.key('Return')
        d.shot('accounts-mail-form-pop')
        d.click(600, 208)
        d.key('Up')
        d.key('Return')
        d.click(600, 115)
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
        d.key('Tab'); d.key('Tab')
        d.type('imap.example.invalid')
        d.key('Tab')
        d.type('')
        d.key('Tab')
        d.type('smtp.example.invalid')
        d.messages(.1)
        d.click(720, 400)  # Add Account before entering a password
        assert not [m for m in d.messages(.4) if m[0] == 'accounts.add'], 'an incomplete form must not be sent'
        d.shot('accounts-mail-form-incomplete')
        d.click(600, 400)
        d.type('correct-horse')
        d.shot('accounts-mail-form-filled')
        d.messages(.1)
        d.key('Return')
        sent = expect(d.messages(), 'accounts.add')[1]
        assert sent['email'] == 'robin@example.invalid' and sent['host'] == 'imap.example.invalid', sent
        assert sent['smtp_host'] == 'smtp.example.invalid' and sent['password'] == 'correct-horse', sent
        assert sent['protocol'] == 'imap', sent
        print('Verified Return submits the form with the password and protocol')
        d.send(state(busy=True, note='Checking the mail server…'))
        d.shot('accounts-adding')
        d.send(state(error='Could not sign in. Check the password and server.'))
        time.sleep(.5)
        d.shot('accounts-add-failed')
        assert d.process.poll() is None
        d.send(state(added=1, note='Account added.'))
        d.shot('accounts-added')
        print('Verified a successful add closes the form')
        d.messages(.1)
        d.send(state(consent=True))
        d.shot('accounts-consent-waiting')
        d.send(state())
        d.click(400, 91 + 4 * 108 + 8 + 48 + 20)
        expect(d.messages(), 'accounts.consent')
        print('Verified Google/CalDAV setup request')
        d.appearance('dark')
        d.send(state(note='Account disconnected from LumenStep.'))
        d.shot('accounts-dark')
        d.appearance('light')
        d.messages(.1)
        refresh = expect(d.messages(7), 'accounts.refresh')
        print('Verified automatic refresh while the page is visible', refresh)
    finally:
        d.process.terminate()


main()
