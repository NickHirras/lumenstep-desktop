# SPDX-License-Identifier: GPL-2.0-or-later
"""Drive System Settings -> About -> Computer name through its state socket, the keyboard and AT-SPI."""
from __future__ import annotations

import os
from pathlib import Path
import subprocess
import sys
import time
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
if __name__ != '__main__':
    raise unittest.SkipTest('a scripted session, run by desktop/computer-name-ui-test')
import testenv
testenv.isolate(integration=True)

from settings_ui_driver import OUT, Atspi, Driver, appearance, page

ABOUT = 14
SHEET = 'Change Computer Name'
FIELD = 'Computer name'
BUTTON = 'Change computer name'
RULE = 'Use up to 63 letters, digits and hyphens, with a letter or digit first and last.'
HELP = 'Letters, digits and hyphens. Capital letters become small ones.'
WAITING = 'Waiting for permission to change the computer name…'


def about(hostname='maya-laptop'):
    """A made-up computer, as the shell describes one."""
    return dict(brand=dict(id='generic', badge='SAMPLE', vendor='Sample', accent='1766D8'), model='Sample Laptop 16',
                vendor='Sample', modelNumber='SL16', chassis='Laptop', serial='SAMPLE0001', canRevealSerial=False,
                cpu='Sample CPU (8 cores)', architecture='x86_64', gpus=['Sample GPU'], memory='32 GB',
                displays=['Built-in Display · 2880 × 1800 @ 60 Hz'], disks=['Sample SSD · 2 TB'],
                storage=dict(percent=40, summary='800 GB of 2 TB used'), desktop='LumenStep 26.04.1',
                os='Ubuntu 26.04 LTS', kernel='Linux 7.0', windowing='Wayland (native)', renderer='AppKit (native)',
                hostname=hostname, uptime='3 hours', heroSpecs='Sample CPU · 32 GB · 2 TB',
                heroSubtitle=f'Sample · Laptop · {hostname}', heroOs='LumenStep 26.04.1 · Ubuntu 26.04 LTS', busy=False,
                copyText='Sample Laptop 16\nOS: Ubuntu 26.04 LTS')


def push(d, name='maya-laptop', wait=0.4, extra=None, **kw):
    """The About page as the shell describes it."""
    state = dict(page=ABOUT, about=about(name),
                 computerName=dict(dict(name=name, editable=True, reason='', busy=False, result=''), **kw))
    state.update(extra or {})
    return d.push({}, wait=wait, **state)


def settled(d, shown):
    """The sheet takes a moment to come and go."""
    for _ in range(30):
        if (SHEET in d.names()) == shown:
            return True
        time.sleep(0.1)
    return False


def open_sheet(d):
    d.goto('computer name')
    assert page() == 'About', page()
    d.focused(BUTTON)
    assert d.press('space') == [], d.last
    assert settled(d, True), d.names()
    d.focused(FIELD)


def value(d):
    """What the sheet's field holds, as a screen reader reads it."""
    for node in d.nodes():
        if node.get_name() == FIELD and node.get_state_set().contains(Atspi.StateType.EDITABLE):
            return Atspi.Text.get_text(node, 0, Atspi.Text.get_character_count(node))
    raise AssertionError(('no field', d.names()))


def check_page(d):
    push(d)
    assert page() == 'About'
    names = d.names()
    # One row with the name and the way to change it, where the name used to be read under another word.
    assert names.count('Computer name') == 1 and 'Hostname' not in names, names
    assert names.index('Computer name') > names.index('Uptime'), names
    assert names[names.index('Computer name') + 1] == 'maya-laptop', names
    assert BUTTON in names and d.enabled(BUTTON)
    d.goto('computer name')
    d.shot('page-light')
    # A state that says nothing about the name, from an older shell, still shows the summary's.
    d.push({}, page=ABOUT, about=about('older-shell'))
    names = d.names()
    assert names[names.index('Computer name') + 1] == 'older-shell' and BUTTON not in names, names
    push(d)
    print('row, name and Change…')


def check_search(d):
    for query in ('computer name', 'hostname', 'host name', 'rename', 'network'):
        d.key('ctrl+f', 'ctrl+a')
        d.type(query)
        assert 'Computer name, About' in d.names(), (query, d.names())
    d.shot('settings-search')
    d.key('ctrl+a')
    d.type('hostname')
    d.key('Return')
    assert page() == 'About'
    d.focused(BUTTON)
    print('found by computer name, hostname, host name, rename and network')


def check_change(d):
    open_sheet(d)
    names = d.names()
    assert HELP in names and RULE not in names, names
    assert d.enabled('Change') and d.enabled('Cancel')
    assert value(d) == 'maya-laptop', value(d)
    d.shot('sheet-light')
    # Tab stays in the sheet: the name, Cancel, Change, and around.
    for stop in ('Cancel', 'Change', FIELD):
        d.key('Tab')
        d.focused(stop)
    d.key('shift+Tab')
    d.focused('Change')
    d.key('Tab')
    # The name in use arrives selected, so typing replaces it. Capitals and the spaces around a name are forgiven.
    d.key('ctrl+a')
    d.type(' Z16 ')
    assert value(d) == ' Z16 ', value(d)
    d.shot('typed')
    assert d.press('Return') == [['computerName.set', 'z16']], d.last
    assert settled(d, False)
    d.focused(BUTTON)

    # While the system asks for a password the row waits, with the name still in use.
    push(d, busy=True)
    names = d.names()
    assert names[names.index('Computer name') + 1] == 'maya-laptop' and not d.enabled(BUTTON), names
    d.under('computerName.change', WAITING)
    assert d.press('space') == [] and settled(d, False)
    d.shot('waiting')
    push(d, 'z16', result='changed')
    names = d.names()
    assert names[names.index('Computer name') + 1] == 'z16' and d.enabled(BUTTON), names
    d.under('computerName.change', 'The computer name is now z16.')
    d.focused(BUTTON)
    d.shot('changed')
    push(d, 'z16')
    assert not [name for name in d.names() if name.startswith('The computer name')], d.names()
    print('the name selected, Tab order, a forgiven name, confirm, waiting and the new name')


def check_rules(d):
    """A name no computer could have stays in the sheet, with what to do under the field."""
    open_sheet(d)
    for typed in ('my laptop', '-z16', 'z16-', 'z16.local', 'büro', 'localhost', 'a' * 64, '   '):
        d.key('ctrl+a')
        # After --, so that a name that starts with a hyphen is typed and not read as an option.
        d.xdo('type', '--delay', '30', '--clearmodifiers', '--', typed)
        time.sleep(0.2)
        assert d.press('Return') == [], (typed, d.last)
        names = d.names()
        assert SHEET in names and RULE in names and HELP not in names, (typed, names)
        assert value(d) == typed, (typed, value(d))      # what was typed is kept, to be corrected
        d.focused(FIELD)
    d.shot('refused-name')
    # Correcting it clears the sentence as soon as the name would do, and Return then asks once.
    d.key('ctrl+a')
    d.type('a' * 63)
    names = d.names()
    assert HELP in names and RULE not in names, names
    assert d.press('Return') == [['computerName.set', 'a' * 63]], d.last
    assert settled(d, False)
    # The name already in use is not a change: the sheet goes and nobody is asked for a password.
    open_sheet(d)
    assert d.press('Return') == [] and settled(d, False)
    d.focused(BUTTON)
    open_sheet(d)
    d.key('ctrl+a')
    d.type('Z16')
    assert d.press('Return') == [] and settled(d, False)
    print('names no computer could have, the correction and the name already in use')


def check_refusal(d):
    still = ' It is still z16.'
    for result, wording in (
            ('no-agent', f'The computer name was not changed.{still} This session has no way to ask for an administrator’s password.'),
            ('unavailable', f'The computer name was not changed.{still} The system did not answer. Try again.'),
            ('failed', f'The computer name was not changed.{still} Try again.'),
            ('invalid', f'The computer name was not changed. {RULE}'),
            ('denied', f'The computer name was not changed.{still} Changing it needs an administrator’s password.')):
        push(d, 'z16', result=result)
        d.under('computerName.change', wording, error=True)
        names = d.names()
        assert names[names.index('Computer name') + 1] == 'z16', names
    # Nothing changed, and the way to try again is where focus already is.
    assert d.enabled(BUTTON)
    d.focused(BUTTON)
    d.shot('refusal')
    push(d, 'z16')
    assert not [name for name in d.names() if name.startswith('The computer name was not changed')]
    print('a canceled, refused or failed change leaves the name and says what happened')


def check_cancel(d):
    open_sheet(d)
    assert d.press('Escape') == [] and settled(d, False)
    d.focused(BUTTON)
    # A name typed and then abandoned changes nothing.
    assert d.press('space') == [] and settled(d, True)
    d.key('ctrl+a')
    d.type('abandoned')
    assert d.press('Escape') == [] and settled(d, False)
    # The next sheet starts from the name in use, not from what was abandoned.
    assert d.press('space') == [] and settled(d, True)
    assert value(d) == 'z16', value(d)
    # Close cancels the sheet and keeps the window. Cancel does not answer to Return in the field.
    assert d.press('ctrl+w') == [] and settled(d, False)
    assert page() == 'About'
    d.focused(BUTTON)
    assert d.press('space') == [] and settled(d, True)
    d.key('Tab')
    d.focused('Cancel')
    assert d.press('space') == [] and settled(d, False)
    d.focused(BUTTON)
    print('Escape, Close and Cancel change nothing')


def check_pointer(d):
    """The same change by pointer, aimed through each control's reported position."""
    def click(name):
        d.messages(0.1)
        box = d.node(name).get_extents(Atspi.CoordType.SCREEN)
        assert box.width > 0 and box.height > 0, (name, box.x, box.y, box.width, box.height)
        d.xdo('mousemove', str(box.x + box.width // 2), str(box.y + box.height // 2), 'sleep', '.3', 'click', '1')
        d.last = d.messages()
        return d.last

    # With no window manager, the first clicks only activate the app and its window.
    for _ in range(2):
        click('Uptime')
    assert click(BUTTON) == [] and settled(d, True)
    assert click('Cancel') == [] and settled(d, False)
    assert click(BUTTON) == [] and settled(d, True)
    d.key('ctrl+a')
    d.type('noor-desktop')
    assert click('Change') == [['computerName.set', 'noor-desktop']], d.last
    assert settled(d, False)
    # The same button through assistive technology.
    assert Atspi.Action.do_action(d.node(BUTTON), 0)
    assert settled(d, True)
    d.key('Escape')
    assert settled(d, False)
    d.xdo('mousemove', '5', '5')
    print('pointer and assistive action')


def check_read_only(d):
    """A preview or nested desktop shows the name and says where to change it."""
    push(d, 'lumenstep-preview', extra=dict(computerName=dict(name='', editable=False, reason='preview', busy=False,
                                                               result='')))
    names = d.names()
    assert BUTTON not in names and 'Use the host computer to change the computer name.' in names, names
    assert names[names.index('Computer name') + 1] == 'lumenstep-preview', names
    # Searching for it shows the row. There is nothing there to press, so the keyboard lands on no other command.
    d.goto('computer name')
    assert page() == 'About' and settled(d, False)
    assert not {'Copy System Info', 'Refresh'} & set(d.focus()), d.focus()
    assert d.press('space') == [] and settled(d, False)
    d.shot('read-only')
    push(d, 'z16')
    print('read-only with the reason')


def inside(d, name):
    """A control lies within the window, so nothing a person needs is cut off."""
    box = d.node(name).get_extents(Atspi.CoordType.WINDOW)
    width, height = (int(value) for value in d.xdo('getwindowgeometry', '--shell', d.window).split('\n')[3:5]
                     for value in [value.split('=')[1]])
    assert box.x >= 0 and box.y >= 0 and box.x + box.width <= width and box.y + box.height <= height, (
        name, box.x, box.y, box.width, box.height, width, height)


def check_sizes(d):
    appearance('dark')
    push(d, 'z16', result='denied')
    d.goto('computer name')
    d.shot('refusal-dark')
    push(d, 'z16')
    d.shot('page-dark')
    open_sheet(d)
    d.shot('sheet-dark')
    d.key('ctrl+a')
    d.type('my laptop')
    d.key('Return')
    d.shot('refused-name-dark')
    # At 320 units the sheet keeps its words, the name, what to do about it and both actions.
    d.resize(320, 560)
    for name in (SHEET, RULE, 'Cancel', 'Change'):
        inside(d, name)
    d.shot('refused-name-dark-320')
    appearance('light')
    d.shot('refused-name-320')
    d.key('Escape')
    assert settled(d, False)
    d.focused(BUTTON)
    d.shot('page-320')
    push(d, 'z16', result='denied')
    d.shot('refusal-320')
    # Larger text reaches the row, the sheet's words and its actions.
    push(d, 'z16', extra=dict(font_size=22))
    d.shot('page-320-large-text')
    d.resize(900, 1240)
    d.key('space')
    assert settled(d, True)
    for name in (SHEET, HELP, 'Cancel', 'Change'):
        inside(d, name)
    d.shot('sheet-large-text')
    d.key('Escape')
    assert settled(d, False)
    push(d, 'z16')
    print('dark, 320 units and large text')


if __name__ == '__main__':
    appearance('light')
    d = Driver()
    try:
        for check in (check_page, check_search, check_change, check_rules, check_refusal, check_cancel, check_pointer,
                      check_read_only, check_sizes):
            check(d)
    except AssertionError:
        print('last messages:', d.last)
        d.shot('failure')
        raise
    finally:
        d.close()
    # Reduced motion: the sheet is in place at once, and the app leaves cleanly with it open.
    d = Driver(LUMEN_REDUCED_MOTION='YES')
    try:
        push(d)
        d.goto('computer name')
        d.key('space')
        # The caret in the field blinks. Nothing else may move.
        d.key('Tab')
        d.shot('sheet-still')
        d.shot('sheet-still-again')
        same = subprocess.run(['compare', '-metric', 'AE', f'{OUT}/sheet-still.png', f'{OUT}/sheet-still-again.png', 'null:'],
                              capture_output=True, text=True).stderr.split()[0]
        assert float(same) == 0, f'{same} pixels moved under reduced motion'
        Path(OUT, 'sheet-still-again.png').unlink()
        assert SHEET in d.names()
    finally:
        d.close()
    assert d.process.returncode in (0, -15), d.process.returncode
    print('reduced motion and leaving with the sheet open')
    print('Verified System Settings -> Computer name')
