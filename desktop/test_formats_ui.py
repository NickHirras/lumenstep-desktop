# SPDX-License-Identifier: GPL-2.0-or-later
"""Drive System Settings -> Desktop & Dock -> Formats through its state socket, the keyboard and AT-SPI."""
from __future__ import annotations

from datetime import datetime
import os
from pathlib import Path
import subprocess
import sys
import time
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
if __name__ != '__main__':
    raise unittest.SkipTest('a scripted session, run by desktop/formats-ui-test')
import testenv
testenv.isolate(integration=True)

from settings_ui_driver import OUT, Atspi, Driver, appearance, page
from gi.repository import GLib

DESKTOP = 7
SHEET = 'Change Formats'
SEARCH = 'Search for a country or region'
BUTTON = 'Change formats'
NONE = 'No countries match. Check the spelling, or choose a country nearby that writes dates the same way.'
FOR = 'How dates, times and numbers are written for you. The language stays the same.'
CHANGED = 'Changed. Other apps, such as Firefox, follow the next time you open them.'
KEPT = ('Changed for the desktop and LumenStep’s apps. Other apps, such as Firefox, keep the formats they had, '
        'because this computer could not get them ready.')
FAILED = 'The formats were not changed. Try again.'
BUSY = 'Getting other apps ready for the new formats…'

# How each country writes: the date in figures, 12 or 24 hours, and the line under them.
PLACES = {
    'US': ('United States', '%m/%d/%Y', 12, 'Week starts Sunday · Letter paper'),
    'GB': ('United Kingdom', '%d/%m/%Y', 24, 'Week starts Monday · A4 paper'),
    'DE': ('Germany', '%d/%m/%Y', 24, 'Week starts Monday · A4 paper'),
    'JP': ('Japan', '%Y-%m-%d', 24, 'Week starts Monday · A4 paper'),
    'IN': ('India', '%d/%m/%Y', 12, 'Week starts Sunday · A4 paper'),
    'CA': ('Canada', '%Y-%m-%d', 12, 'Week starts Sunday · Letter paper'),
}


def clock(hours):
    return datetime.now().strftime('%-I:%M %p' if hours == 12 else '%H:%M')


def figures(country, hours=0):
    _, date, own, _ = PLACES[country]
    return f'{datetime.now().strftime(date)} · {clock(hours or own)}'


def row(country, hours=0):
    """The row's value: whose formats, and what a date and a time look like in them now."""
    return f'{PLACES[country][0]} · {figures(country, hours)}'


def example(country, hours=0):
    """The line under the list: everything the country changes."""
    return f'{figures(country, hours)} · 1,234.56\n{PLACES[country][3]}'


def push(d, country='US', wait=0.4, extra=None, **kw):
    """The Desktop & Dock page as the shell describes it, with the clock left to the country."""
    formats = dict(dict(country=country, language='en_US.UTF-8', words=False, busy=False, result=''), **kw)
    state = dict(wallpaper='Dusk', size=1, clockFormat=0, startups=['Restore my session', 'None'], startup=0,
                 widgetsEnabled=1, widgetsCount=0, placeLabel='', formats=formats,
                 timeZone=dict(zone='America/Chicago', editable=True, reason='', busy=False, result=''))
    state.update(extra or {})
    return d.push({}, wait=wait, **state)


def texts(d):
    """Every name on the screen. A sheet that is leaving takes its controls away while they are read: read again."""
    for attempt in range(20):
        try:
            return [name.replace('\u202f', ' ') for name in d.names()]
        except GLib.GError:
            if attempt == 19:
                raise
            time.sleep(0.1)


def says(d):
    """What the Formats row says under itself, whether it is an error, and what the page's own line says."""
    said = d.said()
    row = said['rows'].get('formats.change') or {}
    return row.get('words', ''), bool(row.get('error')), said['strip']


def shows(d, wording):
    """wording() is on show. The minute may turn between asking and looking."""
    for _ in range(3):
        expected = wording()
        if expected in texts(d):
            return expected
        time.sleep(0.4)
    raise AssertionError((wording(), texts(d)))


def closed(d):
    for _ in range(20):
        if SHEET not in d.names():
            return True
        time.sleep(0.1)
    return False


def open_sheet(d):
    d.goto('formats')
    d.focused(BUTTON)
    assert d.press('space') == []
    assert SHEET in d.names()
    d.focused(SEARCH)


def no_locale_names(names):
    """Nobody is shown the name of a locale."""
    found = [name for name in names if 'UTF-8' in name or 'utf8' in name or 'LC_' in name
             or any(part in name for part in ('en_', 'de_', 'ja_', '_US', '_GB', '_DE', '_JP', '_DK'))]
    assert not found, found


def check_page(d):
    push(d, extra=dict(page=DESKTOP))
    assert page() == 'Desktop & Dock'
    names = texts(d)
    # The row sits under Time zone: the country by its name, with a date and a time as they are written now.
    assert names.index('Formats') > names.index('Time zone'), names
    assert names.index('Formats') < names.index(BUTTON), names
    shows(d, lambda: row('US'))
    assert d.enabled(BUTTON)
    no_locale_names(names)
    # The clock in the row above follows the country until someone chooses 12 or 24 hours, and says so in
    # words anyone reads: it is named after this row, not after a mechanism.
    assert 'Clock format, Same as Formats' in names, names
    assert not [name for name in names if 'locale' in name.lower() or 'automatic' in name.lower()], names
    # The row says what it is for under itself from the start, so nothing moves when it has more to say.
    assert says(d) == (FOR, False, ''), says(d)
    d.shot('page-light')
    for country in ('GB', 'DE', 'JP', 'IN', 'CA'):
        push(d, country)
        shows(d, lambda: row(country))
    # The clock chosen in the row above comes before the country's own, as it does in the panel.
    push(d, 'US', extra=dict(clockFormat=2))
    shows(d, lambda: row('US', 24))
    push(d, 'GB', extra=dict(clockFormat=1))
    shows(d, lambda: row('GB', 12))
    # Formats that are no one country's, as someone set by hand: a date and a time, and no name invented.
    push(d, '')
    shows(d, lambda: figures('US'))
    assert not [name for name in texts(d) if name.startswith(' · ')], texts(d)
    push(d)
    print('row, the country by name and a date and a time in its formats')


def check_search(d):
    for query in ('formats', 'region', 'date', 'decimal', 'monday', 'paper', 'celsius'):
        d.key('ctrl+f', 'ctrl+a')
        d.type(query)
        assert 'Formats, Desktop & Dock' in d.names(), (query, d.names())
    d.shot('settings-search')
    d.key('ctrl+a')
    d.type('formats')
    d.key('Return')
    assert page() == 'Desktop & Dock'
    d.focused(BUTTON)
    print('found by formats, region, date, decimal, monday, paper and celsius')


def check_choose(d):
    open_sheet(d)
    names = texts(d)
    # The country in use first and chosen, then every country in the order of the alphabet, and nothing to confirm yet.
    listed = [name for name in names if name in ('United States', 'Afghanistan', 'Albania', 'Algeria', 'Zimbabwe')]
    assert listed == ['United States', 'Afghanistan', 'Albania', 'Algeria', 'Zimbabwe'], names
    shows(d, lambda: example('US'))
    assert not d.enabled('Change') and d.enabled('Cancel')
    no_locale_names(names)
    d.shot('sheet-light')
    assert d.press('Return') == [] and SHEET in d.names(), 'Return confirmed a choice nobody made'
    for stop in ('United States', 'Cancel', SEARCH):
        d.key('Tab')
        d.focused(stop)

    # Typing finds a country. Its dates, times and numbers are shown before anything is changed.
    d.type('united k')
    assert 'United Kingdom' in texts(d) and 'Germany' not in texts(d), texts(d)
    assert d.press('Return') == []
    shows(d, lambda: example('GB'))
    assert d.enabled('Change')
    d.shot('chosen')
    d.key('Escape')
    assert SHEET in d.names()
    d.type('qqqq')
    assert NONE in d.names()
    d.key('Escape')
    # The arrows move the offer among the matches, and each shows its own example.
    # The best match is offered first: a name that begins with what was typed, before one that only has it.
    d.type('ja')
    listed = [name for name in texts(d) if name in ('Azerbaijan', 'Jamaica', 'Japan', 'Svalbard and Jan Mayen')]
    assert listed == ['Jamaica', 'Japan', 'Svalbard and Jan Mayen', 'Azerbaijan'], texts(d)
    d.key('Down')
    assert d.press('Return') == []
    shows(d, lambda: example('JP'))
    d.key('Escape')
    d.type('india')
    assert d.press('Return') == []
    shows(d, lambda: example('IN'))
    d.key('Escape')
    d.type('germany')
    assert d.press('Return') == []
    shows(d, lambda: example('DE'))
    no_locale_names(texts(d))
    for stop in ('Germany', 'Cancel', 'Change'):
        d.key('Tab')
        d.focused(stop)
    # One answer and no password: the country, by its code, goes to the shell.
    assert d.press('Return') == [['formats.set', 'DE']], d.last
    assert closed(d)
    d.focused(BUTTON)

    # The desktop has changed already. While the computer gets other apps ready the row waits.
    where = d.node(BUTTON).get_extents(Atspi.CoordType.WINDOW)
    push(d, 'DE', busy=True)
    assert says(d) == (BUSY, False, '') and not d.enabled(BUTTON), says(d)
    shows(d, lambda: row('DE'))
    assert d.press('space') == [] and closed(d)
    d.shot('waiting')
    push(d, 'DE', result='changed')
    assert says(d) == (CHANGED, False, '') and d.enabled(BUTTON), says(d)
    d.shot('changed')
    # A computer that cannot make the country's data says what follows and what does not. The change happened.
    push(d, 'DE', result='kept')
    assert says(d) == (KEPT, False, ''), says(d)
    d.shot('kept')
    # Only a change that did not happen is an error, with its mark.
    push(d, 'US', result='failed')
    assert says(d) == (FAILED, True, ''), says(d)
    shows(d, lambda: row('US'))
    d.shot('failed')
    # Whatever the row said, its button stayed where it was.
    after = d.node(BUTTON).get_extents(Atspi.CoordType.WINDOW)
    assert (where.x, where.y) == (after.x, after.y), ((where.x, where.y), (after.x, after.y))
    push(d)
    assert says(d) == (FOR, False, ''), says(d)
    print('names in order, search, examples, arrows, Tab order, confirm, waiting and what follows')


def check_cancel(d):
    open_sheet(d)
    d.type('japan')
    assert d.press('Return') == []
    # Escape clears the search first, then cancels. Nothing is sent.
    d.key('Escape')
    assert SHEET in d.names()
    assert d.press('Escape') == [] and closed(d)
    d.focused(BUTTON)
    shows(d, lambda: row('US'))
    # Someone with Britain's formats whose clock is in Chicago: both likely answers lead the list.
    push(d, 'GB')
    open_sheet(d)
    names = texts(d)
    listed = [name for name in names if name in ('United Kingdom', 'United States', 'Afghanistan', 'Zimbabwe')]
    assert listed == ['United Kingdom', 'United States', 'Afghanistan', 'Zimbabwe'], names
    shows(d, lambda: example('GB'))
    assert not d.enabled('Change')
    d.key('Escape')
    assert closed(d)
    push(d)
    # The clock chosen above is the one in every example.
    push(d, extra=dict(clockFormat=2))
    open_sheet(d)
    shows(d, lambda: example('US', 24))
    d.key('Escape')
    assert closed(d)
    push(d)
    print('Escape cancels, and the chosen clock is in the examples')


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
    assert click('Albania') == []
    assert click('Cancel') == [] and closed(d)
    assert click(BUTTON) == []
    assert click('Albania') == []
    assert click('Change') == [['formats.set', 'AL']], d.last
    assert closed(d)
    assert Atspi.Action.do_action(d.node(BUTTON), 0)
    time.sleep(0.4)
    assert SHEET in d.names()
    d.key('Escape')
    d.xdo('mousemove', '5', '5')
    print('pointer and assistive action')


def inside(d, name):
    """A control lies within the window, so nothing a person needs is cut off."""
    box = d.node(name).get_extents(Atspi.CoordType.WINDOW)
    width, height = (int(value) for value in d.xdo('getwindowgeometry', '--shell', d.window).split('\n')[3:5]
                     for value in [value.split('=')[1]])
    assert box.x >= 0 and box.y >= 0 and box.x + box.width <= width and box.y + box.height <= height, (
        name, box.x, box.y, box.width, box.height, width, height)


def check_sizes(d):
    appearance('dark')
    push(d, 'GB', result='changed')
    d.shot('page-dark')
    open_sheet(d)
    d.shot('sheet-dark')
    d.type('germ')
    d.key('Return')
    d.shot('chosen-dark')
    # At 320 units the sheet keeps its search, at least three rows, its example and both actions.
    d.key('Escape')
    d.resize(320, 560)
    for name in (SHEET, SEARCH, 'United Kingdom', 'United States', 'Afghanistan', 'Cancel', 'Change'):
        inside(d, name)
    d.shot('sheet-dark-320')
    d.type('japan')
    d.key('Return')
    shows(d, lambda: example('JP'))
    inside(d, example('JP'))
    d.shot('chosen-dark-320')
    appearance('light')
    d.shot('chosen-320')
    d.key('Escape', 'Escape')
    assert closed(d)
    d.focused(BUTTON)
    d.shot('page-320')
    # Larger text reaches the row, the sheet's words and its actions.
    push(d, 'GB', extra=dict(font_size=22))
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
    """The row and the sheet show a time, so both follow the minute."""
    open_sheet(d)
    before = clock(12)
    time.sleep(61 - datetime.now().second)
    assert clock(12) != before
    assert example('US') in texts(d), (example('US'), texts(d))
    d.key('Escape')
    assert row('US') in texts(d), (row('US'), texts(d))
    print('the examples turn with the minute')


if __name__ == '__main__':
    appearance('light')
    d = Driver()
    try:
        for check in (check_page, check_search, check_choose, check_cancel, check_pointer, check_sizes, check_minute):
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
        d.goto('formats')
        d.key('space')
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
    print('Verified System Settings -> Formats')
