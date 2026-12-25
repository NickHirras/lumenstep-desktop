# SPDX-License-Identifier: GPL-2.0-or-later
"""Drive private summaries in Mail through its keyboard and its AT-SPI tree.

Run by mail/summary-test inside a container, under Xvfb. The mailbox, the model
and Assistant are all stand-ins, and the container has no network.
"""
import json
import os
from pathlib import Path
import shutil
import socket
import subprocess
import sys
import threading
import time

import gi
gi.require_version('Atspi', '2.0')
from gi.repository import Atspi, GLib

ROOT, OUT, RUN = Path('/work'), Path(sys.argv[1]), Path(os.environ['LUMEN_RUN'])
FIXTURE, LOCK = Path(os.environ['LUMEN_LOCAL_SUMMARIZE_FIXTURE']), RUN / 'locked'
MAILBOXES = RUN / 'Mailboxes'
READY = 'Summary · On this device (Qwen 3 · 4B)'
WORKING = 'Summarizing on this device…'
MISSING = ('No on-device model is installed yet. Download a local model to summarize mail privately on this '
           'computer, or stage an unsent draft in Assistant.')
BULLETS = ['The gallery confirmed the dates for the North Shore exhibition and gave you the whole west room, '
           'including the wall that catches the afternoon light.',
           'Maya wants to open with the lake photographs and hang the pixel landscapes opposite them.',
           'Bring the first print of Afterglow to the studio on Friday.']
passed = 0


def ok(condition, note):
    global passed
    if not condition:
        raise AssertionError(note)
    passed += 1
    print('ok', note, flush=True)


def until(test, note, seconds=6):
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        found = test()
        if found:
            ok(True, note)
            return found
        time.sleep(.05)
    raise AssertionError(note)


def fixture(**values):
    FIXTURE.write_text(json.dumps(values))


def appearance(name):
    (RUN / 'lumen-appearance').write_text(f'{name} 4263eb 0\n')


def xdo(*args):
    return subprocess.run(['xdotool', *map(str, args)], check=True, capture_output=True, text=True).stdout.strip()


def helpers():
    """The arguments of every summary helper that this part has running."""
    found = []
    for folder in Path('/proc').glob('[0-9]*'):
        try:
            command = (folder / 'cmdline').read_bytes()
            if b'local_summarize.py' in command and str(FIXTURE).encode() in (folder / 'environ').read_bytes():
                found.append(command.decode().rstrip('\0').split('\0'))
        except OSError:
            pass
    return found


def show(node, depth=0):
    """Print the tree, so a failure says what was exposed."""
    if node:
        print(' ' * depth, node.get_role_name(), node.get_name()[:90])
        for index in range(min(30, node.get_child_count())):
            show(node.get_child_at_index(index), depth + 2)


class Assistant(threading.Thread):
    """Accept hand-offs the way Assistant does."""

    def __init__(self):
        super().__init__(daemon=True)
        self.server = socket.socket(socket.AF_UNIX)
        self.server.bind(str(RUN / 'lumen-assistant.sock'))
        self.server.listen(4)
        self.requests = []
        self.start()

    def run(self):
        while True:
            peer, _ = self.server.accept()
            with peer:
                peer.sendall(b'{}\n')
                data = b''.join(iter(lambda: peer.recv(65536), b''))
            self.requests += [json.loads(line) for line in data.splitlines()]


class Mail:
    def __init__(self, *args, name='mail', **env):
        self.log = OUT / f'{name}.log'
        with self.log.open('wb') as log:
            self.process = subprocess.Popen(
                [str(ROOT / 'build/mail/LumenMail.app/LumenMail'), '-GSTheme', str(ROOT / 'build/Lumen.theme'),
                 '-GSSuppressAppIcon', 'YES', '-NSInterfaceStyleDefault', 'NSWindows95InterfaceStyle',
                 # Ctrl is the menu key, as in the native session.
                 '-GSFirstCommandKey', 'Control_L', '-GSFirstControlKey', 'Super_L', '-GSFirstAlternateKey', 'Alt_L', *args],
                env={**os.environ, 'LUMEN_MAIL_TRACE': '1', **env}, stdout=log, stderr=log)
        self.wait('Mail started')
        self.window = until(lambda: subprocess.run(['xdotool', 'search', '--onlyvisible', '--name', '^(Mail|.* - .*)$'],
                                                   capture_output=True, text=True).stdout.split(), 'the window is open')[-1]
        xdo('windowfocus', self.window, 'sleep', .4)

    def trace(self):
        return self.log.read_text(errors='replace')

    def wait(self, text, start=0, seconds=10):
        until(lambda: text in self.trace()[start:], f'trace: {text}', seconds)

    def key(self, *names):
        for name in names:
            xdo('key', '--clearmodifiers', name)
            time.sleep(.12)

    def size(self, width, height):
        xdo('windowsize', self.window, width, height)
        time.sleep(.5)

    def shot(self, name):
        time.sleep(.5)
        subprocess.run(['import', '-window', self.window, str(OUT / f'{name}.png')], check=True)

    def nodes(self):
        def walk(node):
            for index in range(node.get_child_count()):
                child = node.get_child_at_index(index)
                if child:
                    yield child
                    yield from walk(child)
        desktop = Atspi.get_desktop(0)
        for index in range(desktop.get_child_count()):
            app = desktop.get_child_at_index(index)
            if app and app.get_process_id() == self.process.pid:
                app.clear_cache()
                try:
                    return [(node.get_role_name(), node.get_name(), node) for node in walk(app)]
                except GLib.Error:
                    return []  # A view closed during the walk. The caller looks again.
        return []

    def find(self, name, *roles):
        return next((node for role, text, node in self.nodes() if text == name and (not roles or role in roles)), None)

    def button(self, name):
        return self.find(name, 'push button', 'button')

    def press(self, name):
        node = until(lambda: self.button(name), f'button: {name}')
        node.get_action_iface().do_action(0)
        time.sleep(.1)

    def enabled(self, name):
        node = self.button(name)
        return bool(node) and node.get_state_set().contains(Atspi.StateType.SENSITIVE)

    def text(self, name):
        node = self.find(name, 'text')
        return node and Atspi.Text.get_text(node, 0, Atspi.Text.get_character_count(node))

    def height(self, name):
        return self.find(name, 'text').get_component_iface().get_extents(Atspi.CoordType.SCREEN).height

    def cleared(self, note):
        def gone():
            names = {name for _, name, _ in self.nodes()}
            return names and not names & {READY, WORKING, MISSING, 'Summary', 'Dismiss', 'Stop'}
        until(gone, note)

    def stop(self):
        self.process.terminate()
        self.process.wait(8)


def clipboard():
    script = ("import gi; gi.require_version('Gtk', '3.0'); from gi.repository import Gtk, Gdk; "
              "print(Gtk.Clipboard.get(Gdk.SELECTION_CLIPBOARD).wait_for_text() or '', end='')")
    return subprocess.run([sys.executable, '-c', script], capture_output=True, text=True, timeout=10).stdout


def local_mail():
    """States, actions and privacy, with a mailbox file on this computer."""
    assistant = Assistant()
    shutil.copytree('/mail-seed' if Path('/mail-seed').is_dir() else '/seed', MAILBOXES)
    mail = Mail('-LOCALMAILDIR', str(MAILBOXES), name='local', LUMEN_DESKTOP='1')
    mail.key('Down')
    until(lambda: mail.enabled('Summarize'), 'the toolbar offers Summarize for an open message')

    fixture(bullets=BULLETS, delay_ms=1200)
    mail.key('ctrl+shift+s')
    until(lambda: mail.find(WORKING, 'label'), 'Ctrl+Shift+S shows that work is in progress')
    ok(mail.enabled('Stop'), 'Stop is offered while the model works')
    running = helpers()
    ok(len(running) == 1 and running[0][-1] == '--summarize-stdin', 'the message is not an argument')
    mail.shot('working-light')
    until(lambda: mail.find(READY, 'label'), 'the card names the device and the model')
    text = mail.text('Summary')
    ok(text.replace('• ', '').split('\n') == BULLETS, 'the bullets can be read')
    ok(mail.height('Summary') > 100, 'every line of the bullets has room')
    mail.shot('ready-light')
    copied = '\n'.join(f'• {bullet}' for bullet in BULLETS)
    mail.key('Tab', 'Tab')
    mail.shot('focus-light')
    mail.key('space')
    mail.shot('copied-light')
    until(lambda: clipboard() == copied, 'Tab and Space reach Copy Summary, which copies plain text')
    mail.key('Tab', 'space')
    mail.cleared('Tab and Space reach Dismiss, which removes the card')

    fixture(bullets=BULLETS)
    mail.press('Summarize')
    until(lambda: mail.find(READY), 'the toolbar button starts a summary')
    mail.key('Escape')
    mail.cleared('Escape removes the card')
    ok(mail.enabled('Summarize'), 'the message stays open')
    mail.press('Summarize')
    until(lambda: mail.find(READY), 'a second summary is ready')
    mail.key('Down')
    mail.cleared('choosing another message removes the card')

    fixture(delay_ms=60_000)
    mail.press('Summarize')
    until(helpers, 'a slow summary is running')
    mail.press('Stop')
    mail.cleared('Stop removes the card')
    until(lambda: not helpers(), 'Stop ends the helper')
    mail.press('Summarize')
    until(helpers, 'a slow summary starts again')
    mail.key('Up')
    mail.cleared('another message ends the work')
    until(lambda: not helpers(), 'its helper is gone')

    fixture(status='error', error='Not enough memory for this model.')
    mail.press('Summarize')
    until(lambda: mail.find('Not enough memory for this model.', 'label'), 'a failure is explained')
    mail.shot('error-light')
    fixture(bullets=BULLETS)
    mail.press('Try Again')
    until(lambda: mail.find(READY), 'Try Again uses the same message')
    mail.press('Dismiss')

    fixture(status='not_installed')
    mail.press('Summarize')
    until(lambda: mail.find(MISSING, 'label'), 'a missing model is explained')
    mail.shot('missing-light')
    mail.press('Set Up On-Device Models…')
    until(lambda: {'op': 'open_settings'} in assistant.requests, 'Set Up opens Actions & AI')
    until(lambda: mail.enabled('Ask Assistant…'), 'the actions are available again')
    mail.press('Ask Assistant…')
    until(lambda: mail.find('The draft is in Assistant. Nothing was sent.', 'label'), 'the hand-off is confirmed')
    staged = assistant.requests[-1]
    ok((staged['op'], staged['auto_send'], staged['new_thread']) == ('stage_attachment', False, True),
       'Assistant holds an unsent draft')
    ok(len(staged['attachment']['text']) > 40, 'the draft holds the message')
    mail.press('Dismiss')
    mail.cleared('Dismiss removes the explanation')

    fixture(bullets=BULLETS)
    mail.press('Summarize')
    until(lambda: mail.find(READY), 'a summary is on screen before the lock')
    LOCK.touch()
    mail.cleared('locking removes the summary')
    before = len(mail.trace())
    mail.key('ctrl+shift+s')
    time.sleep(.5)
    ok('Mail summary: working' not in mail.trace()[before:] and not helpers(), 'nothing starts while locked')
    until(lambda: not mail.enabled('Summarize'), 'Summarize is unavailable while locked')
    LOCK.unlink()
    until(lambda: mail.enabled('Summarize'), 'Summarize returns after the lock')
    fixture(delay_ms=60_000)
    mail.press('Summarize')
    until(helpers, 'a slow summary starts before the lock')
    LOCK.touch()
    until(lambda: not helpers(), 'locking ends the work')
    LOCK.unlink()
    until(lambda: mail.enabled('Summarize'), 'Summarize returns again')

    mail.press('Summarize')
    until(helpers, 'a slow summary runs at quit')
    mail.stop()
    until(lambda: not helpers(), 'quitting ends the helper')


def sizes():
    """Text size, direction, narrow windows and dark appearance."""
    shutil.copytree('/mail-seed' if Path('/mail-seed').is_dir() else '/seed', MAILBOXES)
    for name, width, flags in (('ready-dark', 1280, ()),
                               ('large-light', 1280, ('-LumenTextScale', '2')),
                               ('compact-light', 320, ()),
                               ('compact-large-dark', 320, ('-LumenTextScale', '2')),
                               ('rtl-light', 1280, ('-LumenRightToLeft', 'YES'))):
        appearance('dark' if 'dark' in name else 'light')
        fixture(bullets=BULLETS)
        mail = Mail('-LOCALMAILDIR', str(MAILBOXES), '-LumenReducedMotion', 'YES', *flags, name=name, LUMEN_DESKTOP='1')
        mail.size(width, 640 if width == 320 else 820)
        mail.key('Down', 'Return')
        mail.key('ctrl+shift+s')
        until(lambda: mail.find(READY), f'{name}: the card is shown')
        ok(mail.enabled('Copy Summary') and mail.enabled('Dismiss'), f'{name}: its actions can be reached')
        mail.shot(name)
        if name == 'compact-light':
            fixture(status='not_installed')
            mail.key('ctrl+shift+s')
            until(lambda: mail.find(MISSING), f'{name}: a missing model is explained')
            mail.shot('compact-missing')
        mail.stop()


def online_mail():
    """Messages that may not be read and unsent drafts come from the account service."""
    drafts = RUN / 'maildata/drafts'
    drafts.mkdir(parents=True)
    (drafts / 'draft-aa.json').write_text(json.dumps(dict(
        id='aa', updated=1770000000, subject='Print proofs', body='Review by Friday',
        source='mail:alex@example.invalid/inbox')))
    library = subprocess.Popen([sys.executable, '-IB', str(ROOT / 'mail/fake-library.py'),
                                str(RUN / 'library.sock'), str(OUT / 'writes.log')])
    until((RUN / 'library.sock').exists, 'the sample account service is running')
    fixture(bullets=BULLETS)
    mail = Mail(name='online', LUMEN_INSTALLED='1', LUMEN_PERSONAL='1', LUMEN_MAIL_DATA_DIR=str(RUN / 'maildata'))
    mail.wait('Mail view: Inbox rows=50')

    def refused(note):
        before = len(mail.trace())
        mail.key('ctrl+shift+s')
        time.sleep(.6)
        ok('Mail summary' not in mail.trace()[before:] and not helpers(), note)

    refused('nothing starts without a message')
    before = len(mail.trace())
    mail.key('Down')
    mail.wait('Mail body: loaded', before)
    time.sleep(.6)
    mail.key('ctrl+shift+s')
    mail.wait('Mail summary: ready', before)
    mail.shot('online-html')
    for folder, y, note in (('Team Shared', 489, 'a restricted message is left alone'),
                            ('Unsent Drafts', 563, 'a draft is left alone')):
        before = len(mail.trace())
        xdo('mousemove', '--window', mail.window, 105, y, 'sleep', .1, 'mousedown', 1, 'sleep', .1, 'mouseup', 1)
        mail.wait(f'Mail view: {folder}', before)
        if folder == 'Team Shared':
            mail.wait('Mail summary: cleared', before)
        mail.key('Down')
        mail.wait('Mail selected:', before)
        time.sleep(.5)
        refused(note)
        mail.shot(f'online-{folder.split()[0].lower()}')
    mail.stop()
    library.terminate()
    library.wait(5)


if __name__ == '__main__':
    try:
        {'local': local_mail, 'sizes': sizes, 'online': online_mail}[sys.argv[2]]()
    except AssertionError:
        subprocess.run(['import', '-window', 'root', str(OUT / f'{sys.argv[2]}-failure.png')])
        for app in range(Atspi.get_desktop(0).get_child_count()):
            show(Atspi.get_desktop(0).get_child_at_index(app))
        raise
    print(f'Verified {passed} checks')
