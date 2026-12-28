# SPDX-License-Identifier: GPL-2.0-or-later
"""Drive System Settings -> Users -> Password by keyboard and AT-SPI, with desktop/password-stand-in as passwd."""
from __future__ import annotations

import os
from pathlib import Path
import shutil
import subprocess
import sys
import time
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
if __name__ != '__main__':
    raise unittest.SkipTest('a scripted session, run by desktop/password-ui-test')
import testenv
testenv.isolate(integration=True)

from gi.repository import GLib
from settings_ui_driver import APP, OUT, Atspi, Driver, appearance, page

USERS = 11
BUTTON, SHEET = 'Change password', 'Change Password'
CURRENT, NEW, AGAIN, SHOW = 'Current password', 'New password', 'New password again', 'Show passwords'
WORKING = 'Changing your password…'
KEPT = 'Your password is the same as before.'
CHANGED = 'Your password was changed. Use the new one the next time you sign in or unlock the screen.'
UNSURE = ('Settings can’t tell whether your password changed. Before you sign out, lock the screen and try the new '
          'password, then the old one.')
ACCOUNT = Path(os.environ['HOME'], 'account')
FIRST = 'old brown fox'
typed = set()       # every password this test types anywhere


def push(d, wait=0.4, font_size=13, **kw):
    profile = dict(login='alex', name='Alex Rivera', email='alex@example.com', admin=True, photo='', removable=False,
                   passwordless=False)
    return d.push({}, wait=wait, page=USERS, font_size=font_size, profile=dict(profile, **kw), webcam=dict(devices=[], selected=None))


def wait_for(what, check, seconds=5):
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        try:
            if check():
                return
        except GLib.GError:
            pass        # something it was reading went away
        time.sleep(0.1)
    raise AssertionError(what)


def open_sheet(d):
    d.goto('change password')
    wait_for('Users did not open', lambda: page() == 'Users')
    d.focused(BUTTON)
    assert d.press('space') == [], d.last
    wait_for('the sheet did not open', lambda: SHEET in d.names())
    d.focused(CURRENT)


def answerable(d, name):
    """Whether this field takes typing now. Its label has the same name."""
    field, = [node for node in d.nodes() if node.get_role() == Atspi.Role.PASSWORD_TEXT and node.get_name() == name]
    return field.get_state_set().contains(Atspi.StateType.ENABLED)


def fill(d, current=None, new=None, again=None):
    """Type into the fields from Current password on. None leaves a field as it is."""
    for text in (current, new, new if again is None else again):
        if text is not None:
            typed.add(text)
            d.key('ctrl+a')
            d.type(text)
        d.key('Tab')


def secret_free(d):
    """No name, description or text of anything on the screen holds a password."""
    for node in d.nodes():
        words = [node.get_name(), node.get_description()]
        if 'Text' in node.get_interfaces():
            words.append(Atspi.Text.get_text(node, 0, Atspi.Text.get_character_count(node)))
        for secret in typed:
            assert not any(secret in (each or '') for each in words), words


def answered(d, words, key):
    """The sheet stays, says this under the field, and the keyboard is in it."""
    wait_for((words, d.names()), lambda: words in d.names(), 8)
    assert SHEET in d.names() and WORKING not in d.names(), d.names()
    d.focused(key)
    secret_free(d)


def closed(d):
    wait_for('the sheet stayed', lambda: SHEET not in d.names())
    d.focused(BUTTON)


def check_page(d):
    push(d)
    names = d.names()
    assert names.count('Password') == 1 and BUTTON in names, names
    assert not any('Terminal' in name for name in names), names
    for query in ('password', 'login', 'passphrase', 'unlock'):
        d.key('ctrl+f', 'ctrl+a')
        d.type(query)
        assert 'Change password, Users' in d.names(), (query, d.names())
    d.key('ctrl+a')
    d.type('change password')
    d.key('Return')
    d.shot('row')
    print('The row, found by password, login, passphrase and unlock')


def check_typing(d):
    open_sheet(d)
    fields = [node for node in d.nodes() if node.get_role() == Atspi.Role.PASSWORD_TEXT]
    assert [node.get_name() for node in fields] == [CURRENT, NEW, AGAIN], [node.get_name() for node in fields]
    for stop in (NEW, AGAIN, SHOW, 'Cancel', 'Change', CURRENT):
        d.key('Tab')
        d.focused(stop)
    d.shot('sheet')
    # The empty field with the keyboard is one color: where the text goes, and the margin around it.
    place = fields[0].get_extents(Atspi.CoordType.WINDOW)
    middle = place.y + place.height // 2
    colors = [subprocess.run(['convert', f'{OUT}/sheet.png', '-crop', f'1x1+{x}+{middle}', '-depth', '8', 'txt:'],
                             check=True, capture_output=True, text=True).stdout.splitlines()[-1].split()[2]
              for x in (place.x + 6, place.x + place.width // 2)]
    assert colors[0] == colors[1], colors
    # Nothing typed, then too short, then not the same twice: nothing is asked of the system.
    d.key('Return')
    answered(d, 'Enter the password you sign in with now.', CURRENT)
    fill(d, FIRST, 'short')
    d.key('Return')
    d.focused(NEW)
    assert 'Use at least 8 characters.' in d.names()
    d.shot('too-short')
    d.key('shift+Tab')
    fill(d, None, 'green river stone', 'green river stome')
    d.key('Return')
    answered(d, 'This is not the same as the new password. Type it again.', AGAIN)
    d.shot('not-the-same')
    # Shown on request, and hidden again. A screen reader and the clipboard never get it.
    d.key('Tab', 'space')
    d.shot('shown')
    secret_free(d)
    d.key('shift+Tab', 'ctrl+a', 'ctrl+c', 'Tab', 'space')
    d.shot('hidden-again')
    assert not (ACCOUNT / 'called').exists(), 'passwd was started'
    d.key('Escape')
    closed(d)
    # The next sheet starts empty.
    open_sheet(d)
    d.key('Return')
    answered(d, 'Enter the password you sign in with now.', CURRENT)
    d.key('Escape')
    closed(d)
    print('Empty, short and different answers stay in the sheet, and the passwords show on request only')


def check_refusals(d):
    open_sheet(d)
    fill(d, 'wrong old one', 'green river stone')
    d.key('Return')
    wait_for('it does not say it is working', lambda: WORKING in d.names(), 2)
    answered(d, 'That isn’t your current password. Check Caps Lock.', CURRENT)
    d.shot('wrong-current')
    # Only the wrong one is typed again. Each refusal of the new one empties both of its fields.
    d.type(FIRST)
    for new, words in (('password one', 'Too easy to guess. Try three or four unrelated words.'),
                       ('alike brown fox', 'Too much like the password you have now. Change it more.'),
                       ('rule breaker', 'This computer doesn’t allow this password: “The password offends the house '
                        'rules”. Choose another one.'),
                       (FIRST, 'This is the password you have now. Choose a different one.')):
        typed.add(new)
        if d.focus() == [CURRENT]:
            d.key('Tab')
            d.key('ctrl+a')
        d.type(new)
        d.key('Tab', 'ctrl+a')
        d.type(new)
        d.key('Return')
        answered(d, words, NEW)
    d.shot('refused')
    assert (ACCOUNT / 'password').read_text() == FIRST
    d.key('Escape')
    closed(d)
    print('Each refusal is said under its field, in plain words')


def check_cancel(d):
    open_sheet(d)
    fill(d, FIRST, 'slow green river')
    d.key('Return')
    d.focused('Cancel')
    wait_for('passwd did not start', lambda: (ACCOUNT / 'slow').exists())
    names = d.names()
    assert WORKING in names and not d.enabled('Change') and not answerable(d, NEW) and not d.enabled(SHOW), names
    d.shot('working')
    d.focused('Cancel')
    # While it runs, no program's arguments or variables hold what was typed, and Settings cannot be read.
    for entry in Path('/proc').iterdir():
        if entry.name.isdigit():
            try:
                shown = (entry / 'cmdline').read_bytes() + (entry / 'environ').read_bytes()
            except OSError:
                continue
            assert not any(secret.encode() in shown for secret in typed), shown
    try:
        open(f'/proc/{d.process.pid}/mem', 'rb').close()
        raise AssertionError('another program can read what Settings holds')
    except PermissionError:
        pass
    pid = int((ACCOUNT / 'slow').read_text())
    d.key('Escape')
    closed(d)
    wait_for('passwd was left behind', lambda: not Path(f'/proc/{pid}').exists())
    assert (ACCOUNT / 'password').read_text() == FIRST
    assert CHANGED not in d.names() and UNSURE not in d.names()
    print('Canceled while it ran: passwd is gone and the password is as it was')


def check_change(d):
    open_sheet(d)
    fill(d, FIRST, 'final green river')
    d.key('Return')
    wait_for('Cancel still answers', lambda: not d.enabled('Cancel'))
    d.key('Escape')
    assert SHEET in d.names() and WORKING in d.names()
    wait_for('it never finished', lambda: SHEET not in d.names(), 12)
    closed(d)
    d.under('user.password', CHANGED)
    d.shot('changed')
    assert (ACCOUNT / 'password').read_text() == 'final green river'
    # An account that has no password yet.
    (ACCOUNT / 'password').write_text('')
    push(d, passwordless=True)
    open_sheet(d)
    assert 'Leave this empty if you sign in without one.' in d.names()
    d.key('Escape')
    closed(d)
    print('Changed, said under the row, with the keyboard back on Change…')


def check_looks(d):
    (ACCOUNT / 'password').write_text(FIRST)
    for name, size, font in (('compact', (330, 700), 13), ('wide', (900, 700), 13), ('large', (900, 1000), 20)):
        d.resize(*size)
        push(d, font_size=font)
        open_sheet(d)
        fill(d, 'wrong old one', 'green river stone')
        d.key('Return')
        answered(d, 'That isn’t your current password. Check Caps Lock.', CURRENT)
        d.shot(f'sheet-{name}')
        # What was typed sits in the middle of its field, at any text size.
        field, = [node for node in d.nodes() if node.get_role() == Atspi.Role.PASSWORD_TEXT and node.get_name() == NEW]
        box = field.get_extents(Atspi.CoordType.WINDOW)
        left, top, _, height = map(int, subprocess.run(
            ['convert', f'{OUT}/sheet-{name}.png', '-crop', f'{box.width - 10}x{box.height - 10}+{box.x + 5}+{box.y + 5}', '+repage',
             '-fuzz', '15%', '-trim', '-format', '%[fx:page.x] %[fx:page.y] %w %h', 'info:'],
            check=True, capture_output=True, text=True).stdout.split())
        assert left >= 6 and abs(top + height / 2 - (box.height - 10) / 2) <= 3, (name, left, top, height, box.height)
        d.key('Escape')
        closed(d)
    print('Compact, wide and with large text')


def check_nothing_told(d):
    """The shell service never hears of it, and passwd was never given a password but on its terminal."""
    assert not any('password' in str(message) for message in heard), heard
    called = (ACCOUNT / 'called').read_text()
    for secret in typed:
        assert secret not in called and not any(secret in str(message) for message in heard), secret
        for file in Path(OUT).glob('settings-*'):
            assert secret not in file.read_text(errors='replace'), (file, secret)
    print('Nothing typed left the sheet')


def check_stuck():
    """The system that never answers after the last step, a program that is missing and one that hangs."""
    d = Driver()
    push(d)
    open_sheet(d)
    fill(d, FIRST, 'stuck green river')
    d.key('Return')
    wait_for('it waits for good', lambda: SHEET not in d.names(), 35)
    d.under('user.password', UNSURE, error=True)
    d.shot('unsure')
    d.close()


def check_broken(kind):
    app = str(Path(os.environ['HOME'], 'Broken.app'))
    shutil.copytree(APP, app)
    helper = Path(app, 'change-password')
    helper.unlink()
    if kind == 'hung':
        helper.write_text('#!/bin/sh\ntrap "" TERM\ncat >/dev/null\nsleep 200\n')
        helper.chmod(0o755)
    d = Driver(app)
    push(d)
    open_sheet(d)
    fill(d, FIRST, 'green river stone')
    d.key('Return')
    if kind == 'gone':
        words = f'Settings couldn’t start the change. {KEPT} Restart this computer and try again.'
        wait_for(d.names(), lambda: words in d.names())
        d.focused('Change')
        d.shot('gone')
        d.key('Escape')
        closed(d)
    else:
        wait_for('it waits for good', lambda: SHEET not in d.names(), 75)
        d.under('user.password', UNSURE, error=True)
    d.close()


heard = []


def main():
    ACCOUNT.mkdir(exist_ok=True)
    (ACCOUNT / 'password').write_text(FIRST)
    part = sys.argv[4]
    appearance(os.environ.get('LUMEN_TEST_APPEARANCE', 'light'))
    if part == 'stuck':
        check_stuck()
        check_broken('gone')
        print('A passwd that never ends and a missing helper: each says what to do')
        return
    if part == 'hung':
        check_broken('hung')
        print('A helper that never answers: Settings stops waiting and says what to do')
        return
    d = Driver()
    listen = d.messages
    d.messages = lambda wait=0.5: heard.extend(found := listen(wait)) or found
    push(d)
    checks = dict(answers=(check_page, check_typing, check_refusals), changes=(check_cancel, check_change, check_looks))
    for check in (*checks[part], check_nothing_told):
        try:
            check(d)
        except Exception:
            d.shot('failure')
            raise
    d.close()


main()
