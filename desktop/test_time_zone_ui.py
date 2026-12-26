# SPDX-License-Identifier: GPL-2.0-or-later
"""Drive System Settings -> Desktop & Dock -> Time zone through its state socket, the keyboard and AT-SPI."""
from __future__ import annotations

from datetime import datetime
import os
from pathlib import Path
import subprocess
import sys
import time
import unittest
from zoneinfo import ZoneInfo

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
if __name__ != '__main__':
    raise unittest.SkipTest('a scripted session, run by desktop/time-zone-ui-test')
import testenv
testenv.isolate(integration=True)

from settings_ui_driver import OUT, Atspi, Driver, appearance, page

DESKTOP = 7


def zone_state(zone='America/Chicago', **kw):
    return dict(dict(zone=zone, editable=True, reason='', busy=False, result=''), **kw)


def push(d, zone='America/Chicago', wait=0.4, extra=None, **kw):
    """The Desktop & Dock page as the shell describes it, on a 12-hour clock."""
    state = dict(wallpaper='Dusk', size=1, clockFormat=1, startups=['Restore my session', 'None'], startup=0,
                 widgetsEnabled=1, widgetsCount=0, placeLabel='', timeZone=zone_state(zone, **kw))
    state.update(extra or {})
    return d.push({}, wait=wait, **state)


def clock(zone, hours=12):
    now = datetime.now(ZoneInfo(zone))
    return now.strftime('%-I:%M %p' if hours == 12 else '%H:%M')


def texts(d):
    return [name.replace('\u202f', ' ') for name in d.names()]


def shows(d, wording):
    """wording(zone clock) is on show. The minute may turn between asking and looking."""
    for _ in range(3):
        expected = wording()
        if expected in texts(d):
            return expected
        time.sleep(0.4)
    raise AssertionError((wording(), texts(d)))


SHEET = 'Change Time Zone'
SEARCH = 'Search for a town or city'
BUTTON = 'Change time zone'
IN_USE = '{name} is the time zone in use. It’s {clock} there now.'
CHOSEN = '{name}. It’s {clock} there now.'
US = ['Eastern Time, Same time as New York', 'Central Time, Same time as Chicago', 'Mountain Time, Same time as Denver',
      'Mountain Standard Time, Same time as Phoenix', 'Pacific Time, Same time as Los Angeles',
      'Alaska Time, Same time as Anchorage', 'Hawaii-Aleutian Standard Time, Same time as Honolulu']


def closed(d):
    """The sheet has left the window. It takes a moment to go."""
    for _ in range(20):
        if SHEET not in d.names():
            return True
        time.sleep(0.1)
    return False


def open_sheet(d):
    d.goto('time zone')
    d.focused(BUTTON)
    assert d.press('space') == []
    assert SHEET in d.names()
    d.focused(SEARCH)


def check_page(d):
    push(d, extra=dict(page=DESKTOP))
    assert page() == 'Desktop & Dock'
    names = texts(d)
    # The row sits under Clock format and says the zone by its everyday name, never by its identifier.
    assert names.index('Time zone') == names.index('Clock format') + 2, names
    shows(d, lambda: f'Central Time · {clock("America/Chicago")}')
    assert BUTTON in names and d.enabled(BUTTON)
    assert not [name for name in names if 'America/' in name or 'UTC' in name or 'GMT' in name], names
    d.shot('page-light')
    # The time is on the clock chosen in the row above.
    push(d, extra=dict(clockFormat=2))
    shows(d, lambda: f'Central Time · {clock("America/Chicago", 24)}')
    # Following the formats is whatever the shell says it comes to, so the row and the panel agree.
    push(d, extra=dict(clockFormat=0, clockHours=24))
    shows(d, lambda: f'Central Time · {clock("America/Chicago", 24)}')
    assert 'Clock format, Same as Formats' in texts(d), texts(d)
    push(d, extra=dict(clockFormat=0, clockHours=12))
    shows(d, lambda: f'Central Time · {clock("America/Chicago")}')
    push(d, extra=dict(clockFormat=0))
    shows(d, lambda: f'Central Time · {clock("America/Chicago")}')
    push(d, 'Europe/Berlin')
    shows(d, lambda: f'Central European Time · {clock("Europe/Berlin")}')
    # A zone this system cannot name is not invented, and any zone can still be chosen.
    push(d, '')
    assert 'Unknown' in texts(d)
    open_sheet(d)
    assert not d.enabled('Change')
    d.type('chicago')
    assert d.press('Return') == [] and d.enabled('Change')
    assert d.press('Return') == [['timeZone.set', 'America/Chicago']], d.last
    assert closed(d)
    push(d)
    print('row, everyday name and the chosen clock')


def check_search(d):
    for query in ('time zone', 'timezone', 'clock', 'date', 'travel'):
        d.key('ctrl+f', 'ctrl+a')
        d.type(query)
        assert 'Time zone, Desktop & Dock' in d.names(), (query, d.names())
    d.shot('settings-search')
    d.key('Return')
    assert page() == 'Desktop & Dock'
    d.focused(BUTTON)
    print('found by time zone, timezone, clock, date and travel')


def check_choose(d):
    open_sheet(d)
    names = texts(d)
    # This country's zones from east to west, the one in use chosen, and nothing to confirm yet.
    assert [name for name in names if name.endswith(tuple(zone.split(', ')[1] for zone in US))] == US, names
    shows(d, lambda: IN_USE.format(name='Central Time', clock=clock('America/Chicago')))
    assert not d.enabled('Change') and d.enabled('Cancel')
    d.shot('sheet-light')
    assert d.press('Return') == [] and SHEET in d.names(), 'Return confirmed a choice nobody made'
    # Tab stays in the sheet and passes a verb that cannot answer. The list speaks its chosen row.
    for stop in (US[1], 'Cancel', SEARCH):
        d.key('Tab')
        d.focused(stop)
    d.key('shift+Tab')
    d.focused('Cancel')
    d.key('Tab')

    # A town finds its zone. Pensacola keeps the time already in use, so there is nothing to change.
    d.type('pensa')
    assert [name for name in texts(d) if 'Pensacola' in name] == ['Pensacola, Florida · Central Time'], texts(d)
    d.shot('search')
    assert d.press('Return') == []
    shows(d, lambda: IN_USE.format(name='Central Time', clock=clock('America/Chicago')))
    assert not d.enabled('Change')
    assert d.press('Return') == [] and SHEET in d.names()
    # Escape clears the search first and keeps the town chosen, on top of the suggestions.
    d.key('Escape')
    names = texts(d)
    assert SHEET in names and names.index('Pensacola, Florida · Central Time') < names.index(US[0]), names
    d.type('qqqq')
    assert 'No towns match. Check the spelling, or try a larger town nearby that keeps the same time.' in d.names()
    d.key('Escape')

    # Another zone: the arrows move the offer, Return takes it, and the line says the time there.
    d.type('denver')
    names = texts(d)
    assert names.index('Mountain Time, Same time as Denver') < names.index('Denver, Colorado · Mountain Time'), names
    d.key('Down')
    assert d.press('Return') == []
    shows(d, lambda: CHOSEN.format(name='Mountain Time', clock=clock('America/Denver')))
    assert d.enabled('Change')
    d.shot('chosen')
    for stop in ('Denver, Colorado · Mountain Time', 'Cancel', 'Change'):
        d.key('Tab')
        d.focused(stop)
    assert d.press('Return') == [['timeZone.set', 'America/Denver']], d.last
    assert closed(d)
    d.focused(BUTTON)

    # While the system asks for a password the row waits, with the zone still in effect.
    push(d, busy=True)
    names = texts(d)
    assert 'Waiting for permission to change the time zone…' in names and not d.enabled(BUTTON), names
    shows(d, lambda: f'Central Time · {clock("America/Chicago")}')
    assert d.press('space') == [] and closed(d)
    d.shot('waiting')
    push(d, 'America/Denver', result='changed')
    shows(d, lambda: f'Mountain Time · {clock("America/Denver")}')
    assert 'The time zone is now Mountain Time.' in d.names() and d.enabled(BUTTON)
    d.focused(BUTTON)
    d.shot('changed')
    print('suggestions, town search, unchanged zone, arrows, Tab order, confirm, waiting and the new zone')


def check_refusal(d):
    open_sheet(d)
    shows(d, lambda: IN_USE.format(name='Mountain Time', clock=clock('America/Denver')))
    d.type('new york')
    assert d.press('Return') == []
    shows(d, lambda: CHOSEN.format(name='Eastern Time', clock=clock('America/New_York')))
    # Return in the search confirms once something else is chosen.
    assert d.press('Return') == [['timeZone.set', 'America/New_York']], d.last
    push(d, 'America/Denver', busy=True)
    still = ' It is still Mountain Time.'
    for result, wording in (
            ('no-agent', f'The time zone was not changed.{still} This session has no way to ask for an administrator’s password.'),
            ('unavailable', f'The time zone was not changed.{still} The system’s time service did not answer. Try again.'),
            ('failed', f'The time zone was not changed.{still} Try again.'),
            ('invalid', 'The time zone was not changed. This computer does not have that time zone.'),
            ('denied', f'The time zone was not changed.{still} Changing it needs an administrator’s password.')):
        push(d, 'America/Denver', result=result)
        assert wording in d.names(), (result, d.names())
        shows(d, lambda: f'Mountain Time · {clock("America/Denver")}')
    # Nothing changed, and the way to try again is where focus already is.
    assert d.enabled(BUTTON)
    d.focused(BUTTON)
    d.shot('refusal')
    push(d, 'America/Denver')
    assert not [name for name in d.names() if name.startswith('The time zone was not changed')]
    print('a canceled, refused or failed change leaves the zone and says what happened')


def check_cancel(d):
    open_sheet(d)
    assert d.press('Escape') == [] and closed(d)
    d.focused(BUTTON)
    # A choice made and then abandoned changes nothing. Escape clears the search before it cancels.
    assert d.press('space') == []
    d.type('miami')
    assert d.press('Return') == [] and d.enabled('Change')
    assert d.press('Escape') == [] and SHEET in d.names()
    assert d.press('Escape') == [] and closed(d)
    # Close cancels the sheet and keeps the window.
    assert d.press('space') == [] and SHEET in d.names()
    assert d.press('ctrl+w') == [] and closed(d)
    assert page() == 'Desktop & Dock'
    d.focused(BUTTON)
    print('Escape and Close cancel')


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
        click('Choose a wallpaper and customize your dock')
    assert click(BUTTON) == [] and SHEET in d.names()
    assert click('Pacific Time, Same time as Los Angeles') == []
    shows(d, lambda: CHOSEN.format(name='Pacific Time', clock=clock('America/Los_Angeles')))
    assert click('Cancel') == [] and closed(d)
    assert click(BUTTON) == []
    assert click('Pacific Time, Same time as Los Angeles') == []
    assert click('Change') == [['timeZone.set', 'America/Los_Angeles']], d.last
    assert closed(d)
    # The same button through assistive technology.
    assert Atspi.Action.do_action(d.node(BUTTON), 0)
    time.sleep(0.4)
    assert SHEET in d.names()
    d.key('Escape')
    d.xdo('mousemove', '5', '5')
    print('pointer and assistive action')


def check_read_only(d):
    """A preview or nested desktop shows the zone and says where to change it."""
    push(d, editable=False, reason='preview')
    names = texts(d)
    assert BUTTON not in names and 'Use the host computer to change the time zone.' in names, names
    shows(d, lambda: f'Central Time · {clock("America/Chicago")}')
    d.goto('time zone')
    assert page() == 'Desktop & Dock' and closed(d)
    d.shot('read-only')
    push(d)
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
    push(d, 'America/Denver', result='denied')
    d.shot('refusal-dark')
    push(d)
    d.shot('page-dark')
    open_sheet(d)
    d.type('pensa')
    d.shot('search-dark')
    d.key('Escape')
    d.shot('sheet-dark')
    # At 320 units the sheet keeps its search, at least three rows, its line and both actions.
    d.resize(320, 560)
    for name in (SHEET, SEARCH, US[0], US[1], US[2], 'Cancel', 'Change'):
        inside(d, name)
    shows(d, lambda: IN_USE.format(name='Central Time', clock=clock('America/Chicago')))
    d.shot('sheet-dark-320')
    d.type('pensa')
    d.key('Return')
    d.shot('search-dark-320')
    appearance('light')
    d.shot('search-320')
    d.key('Escape', 'Escape')
    assert closed(d)
    d.focused(BUTTON)
    d.shot('page-320')
    push(d, 'America/Denver', result='denied')
    d.shot('refusal-320')
    # Larger text reaches the row, the sheet's words and its actions.
    push(d, extra=dict(font_size=22))
    d.shot('page-320-large-text')
    d.resize(900, 1240)
    d.key('space')
    for name in (SHEET, SEARCH, 'Cancel', 'Change'):
        inside(d, name)
    d.shot('sheet-large-text')
    d.key('Escape')
    push(d)
    print('dark, 320 units and large text')


def check_minute(d):
    """The row and the sheet show a clock, so both follow the minute."""
    open_sheet(d)
    before = clock('America/Chicago')
    time.sleep(61 - datetime.now().second)
    after = clock('America/Chicago')
    assert after != before
    assert IN_USE.format(name='Central Time', clock=after) in texts(d), (after, texts(d))
    # The sheet takes a moment to go, and what a screen reader sees cannot be read while it goes.
    assert d.press('Escape') == [] and closed(d)
    assert f'Central Time · {after}' in texts(d), (after, texts(d))
    print('the clock turns with the minute')


if __name__ == '__main__':
    appearance('light')
    d = Driver()
    try:
        for check in (check_page, check_search, check_choose, check_refusal, check_cancel, check_pointer,
                      check_read_only, check_sizes, check_minute):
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
        push(d, extra=dict(page=DESKTOP))
        d.goto('time zone')
        d.key('space')
        # The caret in the search field blinks. Nothing else may move.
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
    print('Verified System Settings -> Time zone')
