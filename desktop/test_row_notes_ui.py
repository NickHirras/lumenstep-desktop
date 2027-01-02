# SPDX-License-Identifier: GPL-2.0-or-later
"""Drive System Settings page by page and check that what a setting says is under its own row.

The HIG calls this What a row says: a sentence that answers one control goes under that control's
row, an error looks like an error, and the strip at the bottom of the window keeps only what is
about the whole page. The shell's side is hand-written state on the private socket.
"""
from __future__ import annotations

import json
import os
from pathlib import Path
import subprocess
import sys
import time
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
if __name__ != '__main__':
    raise unittest.SkipTest('a scripted session, run by desktop/row-notes-ui-test')
import testenv
testenv.isolate(integration=True)

from settings_ui_driver import OUT, Driver
from usage_samples import samples, usage

import gi
gi.require_version('Atspi', '2.0')
from gi.repository import Atspi  # noqa: E402

PAGES = dict(network=0, sound=1, lock=2, displays=3, appearance=4, typography=5, power=6, desktop=7, input=10, users=11, about=14,
             actions=17, printers=18, privacy=19, casting=20, region=21)
PREVIEW = 'Preview changes last for this session.'
LABEL_SIZE = 13    # LMTypeLabelSize, the text size at which nothing is scaled


def expect(messages, key, value=None):
    for message in messages:
        if message[0] == key and (value is None or message[1] == value):
            return message
    raise AssertionError(f'{key} {value} not in {messages}')


class Page:
    """One page as the shell describes it, and the shell's answers to what the person does there."""
    def __init__(self, d, name, **state):
        self.d, self.name, self.state = d, name, dict(state, page=PAGES[name])
        self.show()

    def show(self, **changes):
        self.state.update(changes)
        return self.d.push({}, **self.state)

    def answer(self, words, request, error=False, **changes):
        """What the shell says became of one request."""
        return self.show(note=words, noteFor=request, noteError=error, notePage=self.state['page'], **changes)

    def under(self, key, words, error=False):
        return self.d.under(key, words, error)

    def strip(self, words=''):
        said = self.d.said()
        assert said['strip'] == words, (self.name, words, said)

    def shot(self, name=None):
        self.d.shot(name or self.name)


def controls():
    return set(json.loads(Path(OUT, 'settings-frames.json').read_text()))


def check_desktop(d):
    page = Page(d, 'desktop', size=1, position=0, dodge=0, widgetsEnabled=1, widgetsCount=0)
    assert {'size', 'position', 'dodge', 'widgets.enabled', 'widgets.browse', 'widgets.create'} <= controls()
    assert not {'browse', 'clock.format', 'startup', 'place.name', 'session.terminalWarning'} & controls()
    hint = 'Move the pointer to the bottom edge to reveal the dock.'
    assert 'dodge' not in d.said()['rows'], d.said()
    still = d.frame('dodge')
    # The dock's hint is about the dock's row.
    page.show(dodge=1)
    page.under('dodge', hint)
    # The hint can make the page taller than the window. Its scroll bar moves everything aside.
    assert d.frame('dodge')[1:] == still[1:], (still, d.frame('dodge'))
    page.strip()
    page.show(position=1)
    page.under('dodge', 'Move the pointer to the left edge to reveal the dock.')
    page.show(position=0)
    page.shot('desktop-dock')
    print('Desktop & Dock: the Dock hint stays with its row, and widgets share the page')


def check_region(d):
    zone = dict(zone='America/Chicago', editable=True, reason='', busy=False, result='')
    page = Page(d, 'region', clockFormat=1, placeLabel='', timeZone=zone,
                formats=dict(country='US', language='en_US.UTF-8', words=False, busy=False, result=''))
    assert {'clock.format', 'timeZone.change', 'formats.change', 'place.name'} <= controls()
    # A time zone that was not changed: under the Time zone row, as an error.
    below = d.frame('place.name')[1] - d.frame('clock.format')[1]
    page.show(timeZone=dict(zone, busy=True))
    page.under('timeZone.change', 'Waiting for permission to change the time zone…')
    page.show(timeZone=dict(zone, result='denied'))
    refused = d.said()['rows']['timeZone.change']
    assert refused['error'] and refused['words'].startswith('The time zone was not changed. It is still '), refused
    assert refused['words'].endswith('Changing it needs an administrator’s password.'), refused
    page.strip()
    # My place: the lookup's answer is under the field that was typed in.
    d.click('place.name')
    d.type('Lisbon')
    expect(d.press('Return'), 'place.set', 'Lisbon')
    failed = 'Could not look that up. Check your connection and try again.'
    page.answer(failed, 'place.set', error=True)
    page.under('place.name', failed, error=True)
    assert d.frame('place.name')[1] - d.frame('clock.format')[1] >= below
    page.shot('region-error')
    # Retry with the same town. When the lookup succeeds, the field folds away.
    expect(d.press('Return'), 'place.set', 'Lisbon')
    page.answer('My place is Lisbon, Portugal.', 'place.set', placeLabel='Lisbon, Portugal', timeZone=zone)
    assert {'place.change', 'place.clear'} <= controls() and 'place.name' not in controls(), controls()
    assert 'Lisbon, Portugal' in d.names(), d.names()
    page.shot('region')
    d.click('place.change')
    d.key('ctrl+a')
    d.type('Porto')
    assert 'Porto' in d.typed(), d.typed()
    assert not d.click('place.cancel'), d.last
    assert 'place.name' not in controls() and 'Lisbon, Portugal' in d.names(), d.names()
    expect(d.click('place.clear'), 'place.clear')
    page.answer('My place was removed.', 'place.clear', placeLabel='')
    page.under('place.name', 'My place was removed.')
    page.strip()
    print('Clock & Region: time zone, My Place, failed lookup, retry, cancel and removal')


def check_wallpaper(d):
    """A damaged picture as the wallpaper leaves its place empty. It used to take Settings with it."""
    damaged, whole = Path(OUT, 'damaged.gif'), Path(OUT, 'whole.png')
    damaged.write_bytes(b'GIF89a\2\0\2\0\0\0\0,\0\0\0\0\2\0\2\0\0\2\2\204Q\0;')     # no colors
    subprocess.run(['convert', '-size', '1600x1000', 'xc:#20C040', str(whole)], check=True)
    page = Page(d, 'appearance', wallpaper=str(damaged))
    page.strip()
    page.show(wallpaper=str(whole))
    time.sleep(0.5)
    page.shot('wallpaper-row')
    # Look for a thumbnail's worth of the test color wherever the sidebar and text put it.
    rgb = subprocess.run(['convert', f'{OUT}/wallpaper-row.png', '-depth', '8', 'rgb:-'],
                         check=True, capture_output=True).stdout
    assert rgb.count(bytes.fromhex('20C040')) > 4000, 'The wallpaper preview did not load'
    print('Appearance: a damaged wallpaper is refused, and a whole one shows')


def check_navigation(d):
    """Every way to Wallpaper puts the keyboard on Browse, including a second visit."""
    d.resize(1140, 920)  # Keep the result list visible beside the focused control.
    Page(d, 'desktop', wallpaper='Dusk', size=1, widgetsEnabled=1, widgetsCount=0)
    for query in ('wallpaper', 'background', 'desktop picture'):
        d.goto(query)
        assert 'Wallpaper, Appearance' in d.names(), (query, d.names())
        d.focused('Browse…')
    # The desktop shortcut uses focusKey even when Settings is already open.
    Page(d, 'appearance', wallpaper='Dusk', focusKey='browse')
    d.focused('Browse…')
    expect(d.press('space'), 'gallery.open')
    d.focused('‹ Appearance')
    assert 'browse' not in controls() and 'back' in controls()
    d.key('space')
    d.focused('Browse…')
    assert {'browse', 'mode.1', 'custom'} <= controls() and 'back' not in controls()
    # A saved town is displayed without an editor. Search and the launcher reach Change.
    Page(d, 'region', placeLabel='Lisbon, Portugal', focusKey='place.name', clockFormat=1)
    expect_focus = d.focus()
    assert len(expect_focus) == 1 and 'Change' in expect_focus[0], expect_focus
    d.goto('my place')
    assert d.focus() == expect_focus, d.focus()
    d.key('space')
    assert 'place.name' in controls() and 'place.cancel' in controls()
    print('Wallpaper aliases, shortcut, keyboard round trip through the gallery and My Place search')


def check_gallery(d):
    from backgrounds import Gallery, BUILTINS
    gallery = Gallery(False)
    photo = str(Path(OUT, 'Summer.png'))
    subprocess.run(['convert', '-size', '200x120', 'xc:#20C040', photo], check=True)
    # Reopen on a saved photo well below the first screen.
    folder = Path(OUT, 'pictures')
    folder.mkdir(exist_ok=True)
    for i in range(40):
        (folder/f'{i}.png').write_bytes(Path(photo).read_bytes())
    gallery.sources = [str(folder), photo]
    gallery.current = photo
    d.resize(1140, 920)
    Page(d, 'appearance', wallpaper=photo)
    expect(d.click('browse'), 'gallery.open')
    state = gallery.request('open', None)
    assert state['selected'] >= 40

    def show(state):
        messages = d.push({}, wallpaper=gallery.current, gallery=state)
        generation, start = expect(messages, 'gallery.previews')[1]
        assert start == 0, start
        return d.push({}, previews=gallery.previews(generation, start))

    # Fill the rest of the first viewport and scroll away and back. A return
    # to the first rows should not need another trip to the shell.
    messages = show(state)
    x, y, _, _ = d.frame('gallery.filter')

    def fill(messages):
        while messages:
            generation, start = expect(messages, 'gallery.previews')[1]
            assert start >= len(BUILTINS), start
            messages = d.push({}, previews=gallery.previews(generation, start), wait=0.2)

    fill(messages)
    d.xdo('mousemove', '--window', d.window, str(x), str(y + 150),
          'click', '--repeat', '16', '--delay', '30', '5')
    messages = d.messages()
    expect(messages, 'gallery.previews')
    fill(messages)
    d.xdo('click', '--repeat', '16', '--delay', '30', '4')
    returned = d.messages()
    assert not returned, returned

    d.xdo('mousemove', '--window', d.window, str(x), str(y), 'click', '1')
    expect(d.press('Down', 'Return'), 'gallery.filter', 1)
    show(gallery.request('filter', 1))
    names = d.names()
    assert 'Collection, LumenStep' in names and set(BUILTINS).issubset(names), names
    assert 'Remove source' not in names
    d.shot('wallpapers-lumenstep')
    expect(d.press('Tab', 'Right', 'Return'), 'gallery.pick', 'Dawn')


def check_appearance(d):
    page = Page(d, 'appearance', accent='1766D8', tinted=0, mode=0, lightTime='07:00', darkTime='19:00')
    d.click('custom')
    d.key('ctrl+a')
    d.type('zz')
    assert d.press('Return') == [], d.last
    page.under('custom', 'Enter a hex color such as #1766D8.', error=True)
    page.strip()
    page.shot('theme-colors')
    # The next thing the person does takes the sentence away, and the row keeps its room.
    row = d.frame('tint')
    d.key('ctrl+a')
    d.type('#2F9E44')
    expect(d.press('Return'), 'accent', '#2F9E44')
    page.show(accent='2F9E44')
    assert 'custom' not in d.said()['rows'], d.said()
    assert d.frame('tint') == row, (row, d.frame('tint'))
    # The start times are choices, written the way the person writes times, and only Automatic has them.
    assert 'Light from' not in d.names(), d.names()
    d.goto('start times')
    assert d.press('space') == [['mode', 2]], d.last
    page.show(mode='auto', light_time='07:15', dark_time='19:00')
    d.click('light')
    times = d.menu()
    assert len(times) == 49 and times[14:17] == ['7:00 AM', '7:15 AM', '7:30 AM'], times
    assert d.press('Down', 'Return') == [['schedule', ['07:30', '19:00']]], d.last
    page.show(light_time='07:30')
    d.click('dark')
    assert d.press('Up', 'Return') == [['schedule', ['07:30', '18:30']]], d.last
    page.show(light_time='19:00')
    assert 'Both start at the same time, so the screen stays light.' in d.names(), d.names()
    page.shot('theme-automatic')
    page.show(mode='light')
    assert 'Dark from' not in d.names(), d.names()
    print('Appearance: a color that cannot be read is refused, and Automatic has its start times')


def check_typography(d):
    page = Page(d, 'typography', font_size=14, terminalSize=12, family=0, families=['Inter'], terminalFont=0,
                terminalFonts=['Monospace'])
    d.click('exact.terminalSize')
    d.key('ctrl+a')
    d.type('14')
    expect(d.press('Return'), 'terminalSize', 14)
    page.answer('Restart Terminal to apply its new font.', 'terminalSize', terminalSize=14)
    page.under('exact.terminalSize', 'Restart Terminal to apply its new font.')
    # A number the slider cannot take is refused under that slider, and the other row goes on saying its own.
    d.click('exact.fontSize')
    d.key('ctrl+a')
    d.type('99')
    assert d.press('Return') == [], d.last
    page.under('exact.fontSize', 'Enter a whole number from 10 to 22.', error=True)
    page.under('exact.terminalSize', 'Restart Terminal to apply its new font.')
    page.strip()
    page.shot('fonts')
    print('Fonts & Text Size: a number out of range and the Terminal note are under their sliders')


def check_lock(d):
    page = Page(d, 'lock', personal=1, seat=1, idle=1, lock=1, idleChoices=['1 minute', '5 minutes'],
                lockChoices=['Immediately', 'After 1 minute'], startups=['Restore my session', 'None'], startup=0,
                checkpointSeconds=30, terminalExitWarning=1)
    assert {'startup', 'session.terminalWarning'} <= controls(), controls()
    keys = [key for key in json.loads(Path(OUT, 'settings-frames.json').read_text()) if key in ('idle', 'lock')]
    assert keys, 'the Sign-In & Lock Screen page shows neither delay'
    assert 'Lock right away' in d.names() and 'Lock now' not in d.names(), d.names()
    key = keys[0]
    d.click(key)
    sent = d.press('Down', 'Return')
    assert sent and sent[0][0] == key, sent
    failed = 'Could not apply this setting. Check the value and availability.'
    page.answer(failed, key, error=True)
    page.under(key, failed, error=True)
    page.strip()
    page.shot('lock-screen')
    print('Sign-In & Lock Screen: a setting that could not be applied says so under itself')


def check_power(d):
    rule = dict(ruleProfile=1, displayOff=1, lockDelay=1, sleepDelay=1, lidAction=0,
                lidActions=['Suspend', 'Lock screen', 'Do nothing'])
    power = dict(battery='82% · 5 hr 10 min left', source='battery', health='94% · 212 cycles', lidPresent=1,
                 chargeLimitSupported=1, chargeLimited=0, chargeLimitPending=0, hibernateSupported=1, hibernateAfter=0,
                 hibernateChoices=['Never', '30 minutes', '1 hour', '2 hours', '4 hours'], kbdBrightness=50,
                 autoSaverLevels=['Never', 'At 15%', 'At 20%', 'At 30%'], autoSaverLevel=2, agentKeepAwake=1, sshKeepAwake=1,
                 stayAwakeDurations=['30 minutes', '1 hour', '2 hours', 'Until AI agents finish', 'Until you turn it off'], sources=dict(battery=rule, ac=rule),
                 displayOffChoices=['2 minutes', '5 minutes'], lockDelayChoices=['5 minutes', '10 minutes'],
                 sleepDelayChoices=['15 minutes', '30 minutes'])
    modes = dict(powerProfiles=['Power Saver', 'Balanced', 'Performance'], powerProfileIndex=1, powerProfileLabel='Balanced')
    # A desktop computer is not shown a heading with nothing under it.
    page = Page(d, 'power', power=dict(source='ac', sources=dict(ac=rule), sshKeepAwake=1))
    assert 'Brightness and power mode' not in d.names() and 'Battery' not in d.names(), d.names()
    page.show(batteryPresent=1, power=power, brightness=64, **modes)
    assert 'Brightness and power mode' in d.names()
    page.shot('power-laptop')
    sent = d.click('chargeLimit')
    assert sent and sent[0][0] == 'chargeLimit' and sent[0][1] in (1, True), sent
    waiting = 'Waiting for permission to change the charge limit…'
    page.answer(waiting, 'chargeLimit', power=dict(power, chargeLimitPending=1))
    page.under('chargeLimit', waiting)
    still = d.frame('chargeLimit')
    page.answer('Charging stops at 80%.', 'chargeLimit', power=dict(power, chargeLimited=1))
    page.under('chargeLimit', 'Charging stops at 80%.')
    assert d.frame('chargeLimit') == still, (still, d.frame('chargeLimit'))
    page.strip()
    page.shot('power')
    failed = 'Could not change the charge limit. Try again.'
    page.answer(failed, 'chargeLimit', error=True, power=power)
    page.under('chargeLimit', failed, error=True)
    d.click('hibernateAfter')
    sent = d.press('Down', 'Return')
    assert sent == [['hibernateAfter', 1]], sent
    hibernates = 'Hibernates after 30 minutes of suspend on battery.'
    page.answer(hibernates, 'hibernateAfter', power=dict(power, hibernateAfter=1))
    page.under('hibernateAfter', hibernates)
    page.shot('power-hibernate')
    print('Power: the charge limit waits, succeeds and fails under its own switch')

    # Staying awake for now and every time are apart, and nothing on the page suspends the computer.
    page.show(power=power)
    names = d.names()
    assert 'Stay awake for now' in names and 'Stay awake automatically' in names, names
    assert 'For how long' not in names and 'Suspend…' not in names, names
    d.goto('caffeine')
    time.sleep(0.6)     # the page scrolls to the row
    d.click('stayAwake')
    sent = d.press('Down', 'Return')
    assert sent == [['stayAwake', 1]], sent
    page.show(power=dict(power, stayAwake=1, stayAwakeDuration=2))
    d.goto('remote sign-ins')
    time.sleep(0.6)     # the page scrolls to the row
    d.click('stayAwakeDuration')
    sent = d.press('Down', 'Return')
    assert sent == [['stayAwakeDuration', 3]], sent
    page.show(power=dict(power, stayAwake=1, stayAwakeDuration=3, inhibitors='Keep Awake · Until agents finish'))
    page.shot('power-stay-awake')

    # The brightness follows the drag, and nothing the shell reports moves it from under the pointer.
    page.show(brightness=40, power=power)
    at = d.frame('brightness')
    left, y = at[0] - at[2] // 2, at[1]
    d.messages(0.1)
    d.xdo('mousemove', '--window', d.window, str(left + at[2] * 2 // 5), str(y), 'sleep', '.1', 'mousedown', '1')
    during = []
    for step in range(1, 13):
        d.xdo('mousemove', '--window', d.window, str(left + at[2] * 2 // 5 + at[2] * step // 40), str(y))
        during += d.push({}, wait=0.03, **dict(page.state, brightness=40))
    d.xdo('mouseup', '1')
    sent = during + d.messages(0.1)
    levels = [value for key, value in sent if key == 'brightness']
    assert len(during) >= 5 and levels == sorted(levels) and 60 <= levels[-1] <= 80, (during, levels)
    d.push({}, wait=0.15, **dict(page.state, brightness=40))      # a reading from before the last write
    subprocess.run(['import', '-window', d.window, f'{OUT}/power-dragged.png'], check=True)
    page.show(brightness=levels[-1])
    page.shot('power-settled')
    same = subprocess.run(['compare', '-metric', 'AE', '-fuzz', '4%', f'{OUT}/power-dragged.png',
                           f'{OUT}/power-settled.png', 'null:'], capture_output=True, text=True).stderr
    assert float(same.split()[0]) < 40, same
    print(f'Power: {len(during)} brightness changes while the button was down, ending at {levels[-1]}')


def check_sound_and_displays(d):
    """The words for what the microphone and a display can do, and the old ones where a search still finds them."""
    mic = dict(id='mic', label='Built-in Microphone', volume=80, mute=False, available=True)
    out = dict(id='out', label='Speakers', volume=40, mute=False, available=True)
    page = Page(d, 'sound', source=dict(devices=[mic], selected=mic, can_test=True), sink=dict(devices=[out], selected=out, can_test=True))
    expect(d.click('source.autoLevel'), 'source.autoLevel')
    assert {'Test microphone', 'Adjust for me'} <= set(d.names()), d.names()
    page.shot()
    page = Page(d, 'displays', screens=dict(
        names=['Built-in display'], selected=0, enabled=True, positions=[], workspace='Looks like 1280 × 800',
        modes=['2560 × 1600 (Recommended)', '1920 × 1200'], rates=['120 Hz', '60 Hz'], rate=1,
        mode=0, scales=[1, 2], scale_labels=['100%', '200%'], scale=1, transforms=['Normal', 'Left'], transform=0))
    assert 'Resolution' in d.names(), d.names()
    assert not {'Identify', 'Use this display', 'Move selected display'} & set(d.names())
    page.shot()
    d.resize(1100, 820)
    for old, key in (('auto-level', 'Adjust microphone for me, Sound'), ('refresh rate', 'Refresh rate, Displays')):
        d.goto(old)
        assert key in d.names(), (old, d.names())
    d.key('Escape')
    page.show()
    d.click('wallpaper.link')
    assert Path(OUT, 'settings-page').read_text().strip() == 'Appearance'
    expect(d.press('space'), 'gallery.open')
    print('Sound and Displays: everyday words, old search terms and direct access to Wallpaper')


def check_displays(d):
    """One completed gesture sends one edit. Off displays are still reachable."""
    d.resize(1060, 815)
    screens = dict(names=['Lenovo P24q-20', 'Built-in display'], connectors=['DP-9', 'eDP-1'],
                   positions=[['DP-9', 0, 0, 2048, 1152, 0], ['eDP-1', 2048, 0, 1536, 960, 1]],
                   selected=0, enabled=True, scale_labels=['100%', '125%'], scale=1, workspace='Looks like 2048 × 1152',
                   modes=['2560 × 1440 (Recommended)', '1920 × 1080'], mode=0, rates=['59.95 Hz', '50 Hz'], rate=0,
                   transforms=['Landscape', 'Portrait right'], transform=0)
    d.push({}, page=3, screens=screens, autorotate=dict(available=False))
    names = set(d.names())
    assert {'Looks like 2048 × 1152', 'Refresh rate', '1 · Lenovo P24q-20'} <= names, names
    assert not {'Apply Changes', 'Reset', 'Monitor', 'Automatic screen rotation'} & names, names
    assert d.said()['footerHeight'] == 0
    d.shot('displays-pair')
    expect(d.click('display.identify'), 'display.identify')
    expect(d.click('display.select', 65), 'display.select', 1)
    d.push({}, screens=dict(screens, selected=1, rates=['60 Hz']))
    assert 'Refresh rate' not in d.names()
    expect(d.press('1'), 'display.select', 0)
    d.push({}, screens=screens)
    expect(d.press('Right'), 'display.move', 'right')
    expect(d.click('display.move.below'), 'display.move', 'below')
    x, y, _, _ = d.frame('display.select')
    d.xdo('mousemove', '--window', d.window, str(x-70), str(y), 'mousedown', '1',
          'mousemove_relative', '0', '170', 'sleep', '.2', 'mouseup', '1')
    placed = d.messages()
    assert len(placed) == 1 and placed[0][0] == 'display.place' and placed[0][1][0] == 'DP-9', placed
    d.click('display.scale')
    expect(d.press('Up', 'Return'), 'display.scale', 0)
    d.push({}, screens=dict(screens, scale=0, workspace='Looks like 2560 × 1440', message='Display settings saved.'),
           canUndo=True, canUndoLayout=True)
    assert 'Undo' in d.names()
    d.shot('displays-undo')
    d.push({}, screens=screens, canUndo=True, canUndoLayout=True)
    assert d.said()['footerHeight'] > 0 and 'Undo' in d.names()
    expect(d.press('ctrl+z'), 'undo')
    box = d.node('Undo').get_extents(Atspi.CoordType.SCREEN)
    d.xdo('mousemove', str(box.x + box.width // 2), str(box.y + box.height // 2), 'click', '1')
    expect(d.messages(), 'undo')
    d.push({}, screens=dict(screens, revision=7))
    d.click('display.rate')
    assert not d.press('Down', 'Escape')
    d.click('display.rate')
    expect(d.press('Down', 'Return'), 'display.rate', dict(revision=7, value=1))
    d.push({}, screens=dict(screens, busy=True, rate=1))
    assert d.said()['footerHeight'] > 0
    d.push({}, screens=dict(screens, seconds=15, rate=1, change='Lenovo P24q-20 · 2560 × 1440   50 Hz'))
    d.shot('displays-preview')
    expect(d.press('Escape'), 'display.revert')
    d.push({}, screens=dict(screens, busy=True))
    d.push({}, screens=screens)
    assert d.said()['footerHeight'] == 0
    d.focused('Refresh rate, 59.95 Hz')
    expect(d.click('display.enable'), 'display.enable', 0)
    off = dict(screens, positions=[['eDP-1', 0, 0, 1536, 960, 1]], enabled=False)
    d.push({}, screens=dict(off, seconds=15, change='Lenovo P24q-20 · Off'))
    expect(d.press('Tab', 'Tab', 'space'), 'display.keep')
    d.push({}, screens=off)
    d.shot('displays-off')
    expect(d.click('display.enable'), 'display.enable', 1)
    d.push({}, screens=dict(off, selected=1, enabled=True))
    assert 'At least one display must stay on.' in d.names()
    assert not d.click('display.enable')
    expect(d.click('display.select', 60), 'display.select', 0)
    print('Displays: map, placement, scale, undo, preview, keyboard focus and off screens')


def check_adaptive_brightness(d):
    screen = dict(names=['Built-in Display'], selected=0, enabled=True, positions=[], modes=['1920 × 1200'],
                  mode=0, scales=[1], scale_labels=['100%'], scale=0, transforms=['Normal'], transform=0)
    page = Page(d, 'displays', screens=screen)
    assert 'autoDisplayBrightness' not in json.loads(Path(OUT, 'settings-frames.json').read_text())
    page.show(adaptiveBrightness=dict(autoDisplayBrightness=0))
    page.shot('adaptive-display-off')
    d.goto('automatic brightness')
    d.focused('Automatic brightness')
    expect(d.press('space'), 'autoDisplayBrightness', 1)
    page.show(adaptiveBrightness=dict(autoDisplayBrightness=1))
    d.key('Escape')
    page.shot('adaptive-display-on')
    d.resize(650, 825)
    d.goto('automatic brightness')
    d.focused('Automatic brightness')
    expect(d.press('space'), 'autoDisplayBrightness', 0)
    page.show(adaptiveBrightness=dict(autoDisplayBrightness=0))
    d.key('Escape')
    page.shot('adaptive-display-compact')
    d.resize(900, 1240)
    page = Page(d, 'power', power=dict(kbdBrightness=50))
    assert 'autoKeyboardBrightness' not in json.loads(Path(OUT, 'settings-frames.json').read_text())
    page.show(adaptiveBrightness=dict(autoKeyboardBrightness=0))
    expect(d.click('autoKeyboardBrightness'), 'autoKeyboardBrightness', 1)
    page.show(adaptiveBrightness=dict(autoKeyboardBrightness=1))
    page.shot('adaptive-keyboard-on')
    print('Adaptive brightness: unsupported controls are hidden, and both switches accept input')


def check_input(d):
    inputs = {'layoutNames': ['System default', 'English (US)', 'German'], 'layout': 1,
              'secondNames': ['None', 'French', 'Spanish'], 'second': 0,
              'composeNames': ['System default', 'Right Alt', 'Caps Lock'], 'compose': 1, 'repeatRate': 25,
              'repeatDelay': 600, 'summonNames': ['Super+F12', 'F12', 'Ctrl+`'], 'summon': 0, 'summonHeight': 55}
    page = Page(d, 'input', tab=0, font_size=14, inputs=inputs)
    d.click('input.second')
    expect(d.press('Down', 'Return'), 'input.second', 1)
    later = 'Layout and Compose changes take effect at your next login.'
    page.answer(later, 'input.second', inputs=dict(inputs, second=1))
    page.under('input.second', later)
    page.strip()
    page.shot('keyboard')
    refused = 'Choose a different primary layout first.'
    page.answer(refused, 'input.second', error=True, inputs=inputs)
    page.under('input.second', refused, error=True)
    print('Keyboard & Input: what changing a layout did is under that layout')


def check_about(d):
    about = dict(brand=dict(id='generic', badge='SAMPLE', vendor='Sample', accent='1766D8'), model='Sample Laptop 16',
                 vendor='Sample', modelNumber='SL16', chassis='Laptop', serial='', serialProtected=True, canRevealSerial=True,
                 cpu='Sample CPU (8 cores)', architecture='x86_64', gpus=['Sample GPU'], memory='32 GB',
                 displays=['Built-in Display · 2880 × 1800 @ 60 Hz'], disks=['Sample SSD · 2 TB'],
                 storage=dict(percent=40, summary='800 GB of 2 TB used'), desktop='LumenStep', os='Debian GNU/Linux 13 (trixie)',
                 kernel='Linux 6.12', windowing='Wayland (native)', renderer='AppKit (native)', hostname='sample',
                 uptime='3 hours', heroSpecs='Sample CPU · 32 GB · 2 TB', heroSubtitle='Sample · Laptop · sample',
                 heroOs='LumenStep · Debian GNU/Linux 13 (trixie)', busy=False,
                 copyText='Sample Laptop 16\nOS: Debian GNU/Linux 13 (trixie)')
    page = Page(d, 'about', about=about)
    d.messages(0.6)
    assert d.click('about.copy') == [], d.last
    said = d.said()['rows'].get('about.copy')
    assert said and said['words'] in ('System information copied to the clipboard.', 'Could not copy system information.'), d.said()
    assert said['error'] == said['words'].startswith('Could not'), said
    page.strip()
    page.shot('about-copy')
    # The serial number may need an administrator. What became of asking is under Reveal….
    # The row can be below the window, so the keyboard goes to it, which brings it into view.
    d.goto('serial number')
    expect(d.press('space'), 'about.serial')
    page.answer('Reading the serial number…', 'about.serial')
    page.under('about.serial', 'Reading the serial number…')
    failed = 'Could not read the hardware serial number.'
    page.answer(failed, 'about.serial', error=True)
    page.under('about.serial', failed, error=True)
    page.strip()
    # A computer name that was not changed: under the Computer name row, as an error.
    name = dict(name='sample', editable=True, reason='', busy=False, result='')
    page.answer('', 'about.serial', computerName=dict(name, busy=True))
    page.under('computerName.change', 'Waiting for permission to change the computer name…')
    page.show(computerName=dict(name, result='denied'))
    page.under('computerName.change', 'The computer name was not changed. It is still sample. '
               'Changing it needs an administrator’s password.', error=True)
    page.show(computerName=dict(name, name='z16', result='changed'))
    page.under('computerName.change', 'The computer name is now z16.')
    page.strip()
    page.shot('about')
    print('About: what Copy System Info, Reveal… and renaming the computer did is under their own buttons')


def check_privacy(d):
    recent = dict(enabled=True, days=30, excluded=[], retention=[1, 7, 30, 90, 0], limit=200)
    page = Page(d, 'privacy', recent=recent)
    assert d.click('recent.clear') == [], d.last
    expect(d.press('Tab', 'space'), 'recent.clear')
    page.answer('Recent file history cleared.', 'recent.clear')
    page.under('recent.clear', 'Recent file history cleared.')
    page.strip()
    page.shot('privacy')
    failed = 'Could not clear recent file history. Try again.'
    page.answer(failed, 'recent.clear', error=True)
    page.under('recent.clear', failed, error=True)
    print('Privacy: clearing recent files answers under its button, after the sheet')


def check_users(d):
    profile = dict(login='alex', name='Alex Rivera', email='alex@example.com', admin=True, photo='', removable=True)
    page = Page(d, 'users', profile=profile, webcam=dict(devices=[], selected=None))
    expect(d.click('user.remove'), 'user.remove')
    words = "That couldn't be saved. Try again."
    page.show(profile=dict(profile, status=words, statusFor='user.remove', statusError=True))
    page.under('user.remove', words, error=True)
    page.strip()
    page.shot('users')
    # A change nobody on the page asked for is said to the page.
    page.show(profile=dict(profile, status='Loading profile…', statusFor='user.read', statusError=False))
    page.strip('Loading profile…')
    print('Users: what a button did is under it, and a reload is said to the page')


def check_printers(d):
    printers = dict(available=True, reason='', loading=False, busy=False, searching=False, error='', canAdvanced=True,
                    default='', printers=[], jobs=[], nearby=[])
    page = Page(d, 'printers')
    d.push(printers, page=PAGES['printers'])
    assert d.click('printers.addAddress') == [], d.last
    words = 'Enter the printer’s host name, IP address or ipp:// address.'
    page.d.under('printers.address', words, error=True)
    page.strip()
    page.shot('printers')
    print('Printers: an empty address is refused under the address field')


def check_casting(d):
    casting = dict(enabled=True, isolated=False, scanning=False, devices=[], session={}, error='', note='')
    page = Page(d, 'casting', casting=casting)
    assert d.click('casting.addAddress') == [], d.last
    page.under('casting.address', 'Enter a TV IP address or hostname.', error=True)
    page.strip()
    page.shot('casting')
    # What there is to cast to comes before the choices, and the address nobody needs at first is last.
    order = [d.frame(key)[1] for key in ('casting.scan', 'casting.defaultSource', 'casting.quality', 'casting.address')]
    assert order == sorted(order), order
    assert not [name for name in d.names() if 'port 8009' in str(name) or 'encoder' in str(name)], d.names()
    # A device that would not be paired with says why under itself, and what is about no device stays in the strip.
    devices = [dict(id=f'airplay:{n}', name=name, protocol='airplay2', protocolLabel='AirPlay 2', online=True, requiresPin=True)
               for n, name in enumerate(('Sample’s MacBook Pro', 'Living Room TV'))]
    refused = 'Sample’s MacBook Pro only accepts its owner’s Apple devices.'
    page.show(casting=dict(casting, devices=devices))
    expect(d.click('casting.pair.airplay:0'), 'casting.pair', 'airplay:0')
    # While the device has yet to show its code, its row says what to do there and takes the request back.
    hint = 'If Sample’s MacBook Pro asks whether to allow this computer, accept it there. Its code comes next.'
    page.show(casting=dict(casting, devices=[dict(devices[0], pairing=True), devices[1]], note=hint, noteTarget='airplay:0'))
    page.under('cast.row.airplay:0', hint, error=False)
    page.strip()
    page.shot('casting-pairing')
    expect(d.click('casting.pairCancel'), 'casting.pairCancel')
    # A cast can be stopped at the top of the page and on the device.
    page.show(casting=dict(casting, devices=[dict(devices[0], active=True), devices[1]], note='',
                           session=dict(state='casting', status='Casting', targetName=devices[0]['name'], protocolLabel='AirPlay 2')))
    assert 'Now Casting' in d.names(), d.names()
    for key in ('casting.stop', 'casting.stop.device'):
        expect(d.click(key), 'casting.stop')
    assert d.frame('casting.stop')[1] < d.frame('casting.scan')[1] < d.frame('casting.stop.device')[1]
    page.show(casting=dict(casting, devices=devices))
    page.show(casting=dict(casting, devices=devices, error=refused, errorTarget='airplay:0'))
    page.under('cast.row.airplay:0', refused, error=True)
    page.strip()
    page.shot('casting-refused')
    page.show(casting=dict(casting, devices=devices, error='Selected TV is no longer available.', errorTarget=''))
    page.strip('Selected TV is no longer available.')
    # Forgetting a device says what it will take to cast to it again.
    known = [dict(devices[1], paired=True), dict(devices[0], id='cast:den', name='Den TV', protocol='googlecast', manual=True)]
    page.show(casting=dict(casting, devices=known))
    for tid, name, again in (('airplay:1', 'Living Room TV', 'type its code or password'), ('cast:den', 'Den TV', 'enter its address')):
        assert d.click('casting.forget.' + tid) == [], d.last
        words = ' '.join(str(name) for name in d.names())
        assert f'Forget “{name}”?' in words and f'To cast to it again, you will have to {again}.' in words, words
        page.shot('casting-forget')
        d.key('Escape')
    # Each device is pictured as what it is.
    page.show(casting=dict(casting, devices=[
        dict(devices[1], kind='tv', active=True), dict(devices[0], kind='computer'),
        dict(devices[1], id='airplay:2', name='Kitchen', kind='speaker')],
        session=dict(state='casting', status='Casting', targetName='Living Room TV', protocolLabel='AirPlay 2')))
    page.shot('casting-kinds')
    # It says what the device is. The technology is there only to tell two of the same name and kind apart.
    said = [name for name in d.names() if name]
    for words in ('Living Room TV, TV · Casting', 'Sample’s MacBook Pro, Mac', 'Kitchen, Speaker', 'Living Room TV · Casting'):
        assert words in said, (words, said)
    assert not [name for name in said if 'AirPlay' in name and 'It needs' not in name], said
    twice = [dict(devices[1], kind='tv'), dict(devices[1], id='cast:1', kind='tv', protocol='googlecast', protocolLabel='Google Cast')]
    page.show(casting=dict(casting, devices=twice + [dict(devices[1], id='airplay:3', name='Bedroom', kind='tv')]))
    said = d.names()
    for words in ('Living Room TV, TV · AirPlay 2', 'Living Room TV, TV · Google Cast', 'Bedroom, TV'):
        assert words in said, (words, said)
    page.shot('casting-twice')
    # With large text the words on a device's own buttons grow as the page's do, and not only the buttons.
    page.show(casting=dict(casting, devices=devices), font_size=20)
    page.shot('casting-large')
    heights = {}
    for key in ('casting.scan', 'casting.cast.airplay:0'):
        x, y, width, height = d.frame(key)
        crop = subprocess.run(['convert', f'{OUT}/casting-large.png', '-crop',
                               f'{width - 28}x{height - 8}+{x - width // 2 + 14}+{y - height // 2 + 4}', '+repage',
                               '-colorspace', 'Gray', '-fuzz', '25%', '-trim', '-format', '%h', 'info:'],
                              check=True, capture_output=True, text=True).stdout
        heights[key] = int(crop)
    assert abs(heights['casting.scan'] - heights['casting.cast.airplay:0']) <= 4, heights
    page.show(font_size=LABEL_SIZE)
    print('Casting: an empty address is refused under the address field, and a device speaks under its own row')


def check_pairing(d):
    """The question a device asks while it is being paired, from each place that asks one."""
    page = Page(d, 'casting', casting=dict(enabled=True, devices=[]))
    count = [0]

    def ask(source, kind, name, code='', wrong=False, **more):
        count[0] += 1
        request = dict(id=count[0], source=source, kind=kind, deviceName=name, displayCode=code, wrong=wrong)
        page.show(**{'bluetooth': {}, 'casting': dict(enabled=True, devices=[]), 'continuity': {}, **more, source: dict(pairingRequest=request)})
        time.sleep(0.4)
        return request

    def gone():
        return not [node for node in d.nodes() if node.get_role() == Atspi.Role.DIALOG]

    def focused():
        return next(node for node in d.nodes() if node.get_state_set().contains(Atspi.StateType.FOCUSED))

    def field():
        d.focused('Code')
        return focused()

    # A TV shows four digits. Only digits can be typed, and not one more.
    ask('casting', 'pin', 'Living Room TV')
    asked = d.node('Pair with “Living Room TV”?')
    assert asked.get_role() == Atspi.Role.DIALOG, asked.get_role_name()
    assert asked.get_description() == 'It is showing 4 digits. Type them here.', asked.get_description()
    d.focused('Code')
    page.shot('code-casting')
    d.type('4a8')
    assert d.press('Return') == [], d.last
    assert 'Type all 4 digits.' in field().get_description() and not gone()
    page.shot('code-short')
    d.type(' 2973')
    expect(d.press('Return'), 'casting.pairing.reply', [1, True, '4829'])
    assert gone()
    # The shell says the same thing until the device has answered. It is not asked again.
    page.show(casting=dict(enabled=True, devices=[], pairingRequest=dict(id=1, source='casting', kind='pin', deviceName='Living Room TV')))
    assert gone()
    # Every button is reached with Tab, and Return answers with the one that has the ring.
    ask('casting', 'pin', 'Living Room TV')
    d.type('48')
    assert not d.press('Tab')
    page.shot('code-cancel')
    expect(d.press('Return'), 'casting.pairing.reply', [2, False, ''])
    ask('casting', 'pin', 'Living Room TV')
    expect(d.press('Escape'), 'casting.pairing.reply', [3, False, ''])

    # A speaker's password is asked for in the same sheet, hidden, and once more when it was not right.
    for wrong in (False, True):
        ask('casting', 'password', 'Kitchen Speaker', wrong=wrong)
        said = d.node('“Kitchen Speaker” asks for a password').get_description()
        d.focused('Password')
        assert ('That is not its password.' in said) == wrong, said
        page.shot('password-wrong' if wrong else 'password')
        assert d.press('Return') == [] and not gone()       # nothing typed yet
        d.focused('Password')
        d.type('sesame 7')
        page.shot('password-typed')
        assert not any('sesame' in str(name) for name in d.names())
        assert 'sesame' not in Atspi.Text.get_text(focused(), 0, -1)
        expect(d.press('Return'), 'casting.pairing.reply', [count[0], True, 'sesame 7'])

    # Bluetooth: digits for a passkey, letters too for a PIN, which old devices keep in their manual.
    ask('bluetooth', 'passkey', 'Desk Keyboard')
    d.type('48x29134')
    page.shot('code-passkey')
    expect(d.press('Return'), 'bluetooth.pairing.reply', [count[0], True, '482913'])
    ask('bluetooth', 'pin', 'Old Printer')
    assert 'try 0000' in d.node('Pair with “Old Printer”?').get_description()
    page.shot('code-pin')
    d.type('ab12')
    expect(d.press('Return'), 'bluetooth.pairing.reply', [count[0], True, 'ab12'])
    # The same code on both screens: Return alone does not pair, and the code is heard.
    ask('bluetooth', 'confirm', 'Sample Phone', '482 913')
    assert d.node('Pair with “Sample Phone”?').get_description() == 'Choose Pair only if it shows the same code. 482 913'
    page.shot('code-compare')
    expect(d.press('Return'), 'bluetooth.pairing.reply', [count[0], False, ''])
    ask('continuity', 'confirm', 'Studio Tablet', '7F3A09C1')
    expect(d.press('Tab', 'Return'), 'continuity.pairing.reply', [count[0], True])
    # A code to type on the device itself has nothing to answer here.
    ask('bluetooth', 'display', 'Desk Keyboard', '204 815')
    page.shot('code-display')
    assert 'Pair' not in d.names() and 'Cancel' not in d.names(), d.names()
    expect(d.press('Return'), 'bluetooth.pairing.reply', [count[0], False, ''])

    # The device gives up while the code is being typed: the sheet goes, nothing is sent, and the row says why.
    gave_up = '“Desk Speaker” didn’t finish pairing. Put it in pairing mode again, then choose Pair.'
    ask('bluetooth', 'pin', 'Desk Speaker')
    d.type('12')
    d.messages(0.1)
    sent = page.show(bluetooth=dict(present=True, available=True, powered=True, error=gave_up))
    assert not [m for m in sent if 'pairing' in m[0]] and gone(), sent
    # The page can be used again, and the next device asks as usual, with none of the old code.
    ask('bluetooth', 'pin', 'Desk Speaker')
    assert Atspi.Text.get_character_count(field()) == 0
    # Another device's question takes the place of one that was withdrawn at the same moment.
    ask('casting', 'pin', 'Kitchen')
    d.node('Pair with “Kitchen”?')
    d.press('Escape')

    # It follows the text size, the window, fingers and the reading direction, and each button stays in the window.
    for look, size, state in (('large', (900, 720), dict(font_size=26)), ('compact', (320, 300), {}), ('compact-large', (320, 480), dict(font_size=26)),
                              ('touch', (900, 720), dict(osk=dict(touch=1)))):
        d.resize(*size)
        for kind, code in (('pin', ''), ('confirm', '482 913')):
            ask('bluetooth', kind, 'Sample’s Living Room Headphones', code, **dict(dict(font_size=LABEL_SIZE, osk={}), **state))
            page.shot(f'code-{kind}-{look}')
            if kind == 'pin':
                box, button = field().get_extents(Atspi.CoordType.WINDOW), d.node('Pair').get_extents(Atspi.CoordType.WINDOW)
                assert box.y >= 0 and box.y + box.height <= button.y, (look, 'the field is out of sight', box.y, box.height, button.y)
            for name in ('Cancel', 'Pair'):
                box = d.node(name).get_extents(Atspi.CoordType.WINDOW)
                assert box.x >= 0 and box.y >= 0 and box.x + box.width <= size[0] and box.y + box.height <= size[1], (look, kind, name, box.x, box.y, box.width, box.height)
                assert look != 'touch' or box.height >= 44, (look, box.height)
            expect(d.press('Escape'), 'bluetooth.pairing.reply', [count[0], False, ''])
    d.resize(900, 720)
    page.show(osk={}, font_size=LABEL_SIZE, bluetooth={})
    print('Pairing: codes from TVs, keyboards, phones and old devices, and a device that gives up')


def check_assistant_accounts(d):
    def install(messages):
        return [m for m in messages if m[0] == 'assistant.install']

    providers = [
        dict(id='claude', name='Claude Code', installed=True, authState='signed_in',
             statusLabel='Connected', summarySubtitle='Default: Opus · High'),
        dict(id='codex', name='OpenAI Codex', installed=True, authState='signed_in',
             statusLabel='Connected', summarySubtitle='Default: GPT-6.3-Astra · Medium'),
        dict(id='grok', name='Grok Build', installed=True, authState='needs_login',
             statusLabel='Sign-in needed', summarySubtitle='Installed · sign in once with your browser'),
        dict(id='copilot', name='GitHub Copilot', installed=False, statusLabel='Not installed',
             summarySubtitle='Not installed on this computer', installCommand='sample-installer'),
    ]
    assistant = dict(providers=providers, providerNames=[p['name'] for p in providers])
    d.resize(980, 1020)
    page = Page(d, 'actions', tab=0, assistant=assistant, inputs=dict(shortcuts=dict(
        assistant=['Super+K'], actions=['Super+/'])))
    names = d.names()
    assert {'Open Assistant (Super+K)', 'Super+K', 'Super+/', 'Shift+Enter', 'Claude Code, Connected, Opus · High',
            'Grok Build, Signed out', 'GitHub Copilot, Not installed'} <= set(names), names
    page.shot('assistant-accounts')
    expect(d.click('assistant.open'), 'assistant.open')
    expect(d.click('assistant.login.grok'), 'assistant.login', 'grok')
    expect(d.click('assistant.login.claude'), 'assistant.login', 'claude')
    d.click('assistant.defaultProvider')
    expect(d.press('Down', 'Return'), 'assistant.defaultProvider', 'codex')
    assert not install(d.click('assistant.install.copilot'))
    assert 'Install GitHub Copilot?' in d.names(), d.names()
    page.shot('assistant-installer')
    assert not install(d.press('Escape'))
    assert not install(d.click('assistant.install.copilot'))
    assert install(d.press('Tab', 'space')) == [['assistant.install', 'copilot']], d.last
    assert not install(d.click('assistant.install.copilot'))
    providers[-1]['installCommand'] = 'updated-installer'
    page.show()
    assert not install(d.press('Tab', 'space'))
    page.under('assistant.install.copilot', 'The installer changed. Choose Install again to review it.', error=True)
    d.resize(420, 1050)
    page.show(inputs=dict(shortcuts=dict(assistant=[], actions=[])), font_size=2*LABEL_SIZE)
    assert 'Open Assistant (Super+K)' not in d.names() and 'Off' in d.names(), d.names()
    page.shot('assistant-accounts-large')


def check_actions(d):
    page = Page(d, 'actions', tab=1, assistant={}, mcp=dict(enabled=True, tierWrite='ask'))
    # The second choice says what it does: "Off" read as never asked as easily as never done.
    d.click('mcp.tierWrite')
    assert d.menu() == ['Ask Every Time', 'Never'], d.menu()
    page.shot('actions-ai-writes')
    d.press('Down')
    assert d.press('Return') == [['mcp.tierWrite', 1]], d.last
    page.show(mcp=dict(enabled=True, tierWrite='off'))
    assert 'Save items, change settings & move to Trash, Never' in d.names(), d.names()
    print('Actions & AI: saving, changing settings and moving to Trash is asked about every time, or never done')
    # Unsupervised Mode skips the choices above it, so it is one choice read before them. Choosing it
    # asks first, and Return keeps Safe Mode.
    start, sheet = 'New conversations start in', 'Enable Full Access (Unsupervised Mode)?'
    asked = lambda messages: [m for m in messages if m[0] == 'assistant.fullAccessDefault']  # the page also refreshes
    names = d.names()
    assert start in names and 'In Safe Mode' in names, names
    assert d.frame('mcp.enabled')[1] < d.frame('assistant.fullAccessDefault')[1] < d.frame('mcp.tierRead')[1]
    assert not any('Unsupervised Mode (Full Access)…' == name for name in names), names
    d.click('assistant.fullAccessDefault')
    assert d.menu() == ['Safe Mode', 'Unsupervised Mode (Full Access)'], d.menu()
    page.shot('actions-ai-start')
    d.press('Down')
    assert asked(d.press('Return')) == [] and sheet in d.names(), (d.last, d.names())
    page.shot('actions-ai-unsupervised-sheet')
    assert asked(d.press('Return')) == [] and sheet not in d.names(), d.last
    assert start + ', Safe Mode' in d.names(), d.names()
    d.click('assistant.fullAccessDefault')
    d.press('Down')
    assert asked(d.press('Return')) == [] and sheet in d.names(), d.last
    assert asked(d.press('Tab', 'space')) == [['assistant.fullAccessDefault', True]], d.last
    page.show(assistant=dict(fullAccessDefault=True))
    assert start + ', Unsupervised Mode (Full Access)' in d.names(), d.names()
    assert any(name.startswith('Assistant changes your Home folder and apps without asking.')
               for name in d.names()), d.names()
    assert d.enabled('Read open windows, notes & screen text'), 'a conversation locked back to Safe Mode follows these'
    page.shot('actions-ai-unsupervised')
    d.click('assistant.fullAccessDefault')
    d.press('Up')
    assert asked(d.press('Return')) == [['assistant.fullAccessDefault', False]], d.last
    page.show(assistant={}, tab=0)
    print('Actions & AI: new conversations start in Safe Mode, or in Unsupervised Mode once its sheet is confirmed')
    d.click('assistant.toggleAddCustom')
    assert d.click('assistant.saveCustom') == [], d.last
    page.under('assistant.saveCustom', 'Enter both an agent name and an ACP executable command.', error=True)
    page.strip()
    page.shot('actions-ai')
    print('Actions & AI: an agent with no name or command is refused under Add Agent')


def check_actions_tabs(d):
    """Actions & AI is six tabs. Each shows its own settings, search lands on the tab that holds what was
    asked for, and narrow windows retain all six choices with the current title underneath."""
    tabs = ['Assistant', 'Permissions', 'Local AI', 'Actions', 'Connections', 'Usage']
    own = ['Add Custom Agent…', 'In Safe Mode', 'On-Device Models', 'Selection Services (Super+/)',
           'External Terminal & IDE Agents (MCP)', 'Check Again']
    service = dict(id='translate', label='Translate', provider='Qwen 3', location='device', enabled=True)
    page = Page(d, 'actions', assistant=dict(usage=usage(samples()['plenty'])), mcp=dict(enabled=True), actionsProviders=[service],
                localModels=dict(available=True, models=[], services=[]))

    def shown():
        names = d.names()
        return [tabs[index] for index, name in enumerate(own) if name in names]

    def click(name):
        box = d.node(name).get_extents(Atspi.CoordType.SCREEN)
        # Pressed and let go apart: a tab follows the pointer until the button comes up.
        d.xdo('mousemove', str(box.x + box.width // 2), str(box.y + box.height // 2), 'sleep', '.2',
              'mousedown', '1', 'sleep', '.2', 'mouseup', '1', 'sleep', '.4')

    assert all(name in d.names() for name in tabs), d.names()
    assert shown() == ['Assistant'], shown()
    click('Connections')
    assert shown() == ['Connections'], shown()
    page.shot('actions-ai-connections')
    # One Tab stop: the arrow keys change the tab and keep the focus on it.
    click('Manage your assistants, local models and desktop actions.')
    for _ in range(6):
        if d.focus() == ['Connections']:
            break
        d.key('Tab')
    d.focused('Connections')
    d.key('Left')
    assert shown() == ['Actions'] and d.focus() == ['Actions'], (shown(), d.focus())
    page.shot('actions-ai-recall')
    d.key('Left')
    assert shown() == ['Local AI'] and d.focus() == ['Local AI'], (shown(), d.focus())
    page.shot('actions-ai-device')
    # What the shell says next leaves the tab alone.
    page.show(mcp=dict(enabled=True, tierWrite='off'))
    assert shown() == ['Local AI'], shown()
    d.goto('trash')
    assert shown() == ['Permissions'], shown()
    d.focused('Save items, change settings & move to Trash, Never')
    d.goto('external terminal')
    assert shown() == ['Connections'], shown()
    d.goto('usage limits')
    assert shown() == ['Usage'], shown()
    d.focused('Check Again')
    d.goto('default assistant')
    assert shown() == ['Assistant'], shown()
    # All six tabs stay accessible even when only the icons fit.
    for width in (872, 640):
        d.resize(width, 1240)
        assert all(name in d.names() for name in tabs), (width, d.names())
    page.shot('actions-ai-narrow')
    d.resize(320, 1240)
    page.show(font_size=28)
    time.sleep(0.6)
    names = d.names()
    assert all(name in names for name in tabs) and shown() == ['Assistant'], names
    for name in tabs:
        box = d.node(name).get_extents(Atspi.CoordType.WINDOW)
        assert 0 <= box.x < box.x + box.width <= 320 and box.height >= 44, (name, box.x, box.width, box.height)
    assert names.count('Assistant') == 2, names  # Tab and heading
    page.shot('actions-ai-narrow-large-text')
    d.goto('trash')
    names = d.names()
    assert names.count('Permissions') == 2 and shown() == ['Permissions'], names
    d.resize(900, 1240)
    page.show(font_size=LABEL_SIZE)
    time.sleep(0.6)
    assert all(name in d.names() for name in tabs) and shown() == ['Permissions'], d.names()
    print('Actions & AI: six tabs, by pointer, arrow keys and search, including icons with large text')


def check_network(d):
    around = [dict(id='u-home', name='Studio Wi-Fi', bars=4, state='connected'),
              dict(id='u-cabin', name='Cabin', bars=2, state='saved'),
              dict(id='00:11:22:33:44:55', name='Neighbor Net', bars=3, state='password'),
              dict(id='00:11:22:33:44:66', name='Corner Cafe', bars=1, state='open'),
              dict(id='00:11:22:33:44:77', name='Campus', bars=3, state='editor')]
    page = Page(d, 'network', manager=1, canScan=0, wireless=0, wifiHardware=1, wifiAllowed=1, connection='Wired',
                internet='Full', ip='192.0.2.10', gateway='192.0.2.1', networks=[], saved=[])
    assert 'Search for networks' in d.names()
    # The page looks around by itself, once, as soon as Wi-Fi is on.
    expect(page.show(canScan=1, wireless=1), 'scan')
    page.answer('Looking for networks…', 'scan', networkBusy=1)
    page.under('scan', 'Looking for networks…')
    assert not page.answer('No networks found. Move closer to your router and search again.', 'scan', networkBusy=0)
    page.under('scan', 'No networks found. Move closer to your router and search again.')
    page.strip()
    failed = "Couldn't look for networks. Try again."
    page.answer(failed, 'scan', error=True)
    page.under('scan', failed, error=True)
    page.shot('network-failed')
    page.answer('', 'scan', networks=around, connection='Studio Wi-Fi')
    page.shot('network')
    shown = d.names()
    for name in ('Join Neighbor Net', 'Join Corner Cafe', 'Connect to Cabin', 'Forget Studio Wi-Fi'):
        assert name in shown, (name, shown)
    assert expect(d.click('wifi.connect.u-cabin'), 'connect')[1] == 'u-cabin'
    assert expect(d.click('wifi.join.00:11:22:33:44:66'), 'join')[1] == ['00:11:22:33:44:66', '']

    # A password is asked for under its own network, survives news, and leaves with the request.
    join = 'wifi.join.00:11:22:33:44:55'
    assert not d.click(join)
    # The bridge calls every secret field Password. The row's label says which network.
    d.focused('Password')
    assert 'Password for Neighbor Net' in d.names()
    d.type('open')
    page.show(ip='192.0.2.11')
    d.type('sesame')
    page.shot('network-password')
    assert expect(d.press('Return'), 'join')[1] == ['00:11:22:33:44:55', 'opensesame']
    page.answer('Connecting…', 'join', networkBusy=1)
    wrong = "Couldn't connect to this network. If it has a password, check it and try again."
    page.answer(wrong, 'join', error=True, networkBusy=0)
    page.under('password', wrong, error=True)
    page.shot('network-wrong-password')
    d.click('wifi.cancel')
    assert 'Password for Neighbor Net' not in d.names()
    d.focused('Join Neighbor Net')

    # Forgetting asks first, and names the network it is about.
    assert not d.click('wifi.forget.u-cabin')
    assert 'Forget Cabin?' in ' '.join(d.names()), d.names()
    page.shot('network-forget')
    assert not d.press('Escape')
    print('Network: it looks by itself, each network has its own row, and answers are under what asked')


def check_preview(d):
    """What is about the whole app stays in the strip."""
    d.push({}, page=PAGES['lock'], personal=0, idle=1, lock=1)
    assert d.said()['strip'] == PREVIEW, d.said()
    d.shot('preview-strip')
    print('A preview session: its one sentence is about the whole app and stays in the strip')


def check_stopping(d):
    """Asked to stop while it draws, Settings stops: it quits after the event, not inside the signal."""
    zone = dict(zone='America/Chicago', editable=True, reason='', busy=False, result='')
    for turn in range(15):
        d = d if not turn else Driver()
        d.push({}, wait=0.3, page=PAGES['desktop'], wallpaper='Dusk', size=1, dodge=0, clockFormat=1,
               startups=['Restore my session', 'None'], startup=0, widgetsEnabled=1, widgetsCount=0, placeLabel='',
               timeZone=zone)
        for page in ('network', 'appearance', 'typography', 'power', 'desktop', 'region', 'lock', 'about'):
            d.mine.sendall(json.dumps(dict(page=PAGES[page])).encode() + b'\n')
            time.sleep(0.01 * (turn % 7))
        d.close()
    print('Asked to stop while it draws a page, Settings stops, fifteen times of fifteen')


CHECKS = [check_desktop, check_region, check_wallpaper, check_navigation, check_gallery, check_appearance, check_typography, check_lock, check_power, check_sound_and_displays, check_displays, check_adaptive_brightness, check_input, check_about,
          check_privacy, check_users, check_printers, check_casting, check_pairing, check_assistant_accounts, check_actions, check_actions_tabs,
          check_network, check_preview,
          check_stopping]


def main():
    only = os.environ.get('ROW_NOTES_ONLY', '').split()
    failed = []
    for check in CHECKS:
        if only and check.__name__[6:] not in only:
            continue
        d = Driver()
        try:
            check(d)
        except Exception as error:
            if not os.environ.get('ROW_NOTES_EXPLORE'):
                print('last messages:', d.last)
                d.shot('failure')
                raise
            failed.append(check.__name__)
            print(f'FAILED {check.__name__}: {error!r}'[:1500])
            try:
                print('  controls:', sorted(json.loads(Path(OUT, 'settings-frames.json').read_text())))
                print('  said:', d.said())
                d.shot('failure-' + check.__name__[6:])
            except Exception as again:
                print('  ', again)
        finally:
            d.close()
    assert not failed, failed
    print('Verified what each row says, page by page')


main()
