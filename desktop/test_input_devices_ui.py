# SPDX-License-Identifier: GPL-2.0-or-later
"""Headless AT-SPI walkthrough of System Settings -> Input Devices."""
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
    raise unittest.SkipTest('a scripted session, run by desktop/input-devices-ui-test')
import testenv
testenv.isolate(integration=True)

from settings_ui_driver import Atspi, Driver, OUT
from input_devices import DEFAULT_KEYS, RESERVED, SHORTCUT_CHOICES, SHORTCUTS

INPUT_PAGE = 10


def appearance(mode: str) -> None:
    Path(os.environ['XDG_RUNTIME_DIR'], 'lumen-appearance').write_text(
        f'{mode} 1766D8 0\n', encoding='utf-8')


def page() -> str:
    return Path(OUT, 'settings-page').read_text(encoding='utf-8')


def frames() -> dict:
    return json.loads(Path(OUT, 'settings-frames.json').read_text(encoding='utf-8'))


def sample_inputs(**overrides) -> dict:
    base = {
        'layoutNames': ['System default', 'English (US)', 'German'],
        'layout': 1,
        'secondNames': ['None', 'French', 'Spanish'],
        'second': 0,
        'composeNames': ['System default', 'Right Alt', 'Caps Lock'],
        'compose': 1,
        'repeatRate': 25,
        'repeatDelay': 600,
        'shortcutCommands': SHORTCUTS,
        'shortcuts': DEFAULT_KEYS,
        'shortcutChoices': SHORTCUT_CHOICES,
        'shortcutReserved': RESERVED,
        'summonHeight': 55,
        'mouse.speed': 50,
        'mouse.accelProfile': 1,
        'mouse.leftHanded': 0,
        'mouse.naturalScroll': 1,
        'pad.speed': 55,
        'pad.leftHanded': 0,
        'pad.naturalScroll': 1,
        'pad.scrollMethod': 0,
        'pad.clickMethod': 0,
        'pad.tap': 1,
        'pad.disableWhileTyping': 1,
        'pad.sendEventsMode': 0,
        'stick.speed': 60,
        'stick.accelProfile': 1,
    }
    base.update(overrides)
    return base


def sample_dictation() -> dict:
    return {
        'enabled': 0,
        'cleanSpeech': 1,
        'shortcut': 'Alt+D / Super+D',
        'engineLabel': 'Vulkan GPU (RX 6500M)',
        'modelNames': ['Small English (Fast · 252 MB)', 'Large v3 Turbo (Accurate · 547 MB)'],
        'modelIndex': 0,
        'modelReady': 1,
        'selectedModelReady': 1,
        'canPrepare': 1,
    }


def push(d: Driver, inputs=None, extra=None):
    payload = dict(
        accounts=0,
        personal=1,
        seat=1,
        manager=0,
        note='',
        font_size=14,
        inputs=sample_inputs() if inputs is None else inputs,
        dictation=sample_dictation(),
    )
    if extra:
        payload.update(extra)
    d.mine.sendall(json.dumps(payload).encode() + b'\n')
    return d.messages(0.4)


def click_gesture(d: Driver, name: str):
    # The form can scroll to a search result after its initial layout.
    box = d.node(name).get_extents(Atspi.CoordType.WINDOW)
    d.messages(.1)
    d.xdo('mousemove', '--window', d.window, str(box.x + box.width // 2),
          str(box.y + box.height // 2), 'click', '1')
    return d.messages()


def click_frame(d: Driver, key: str):
    f = frames()[key]
    d.messages(0.1)
    d.xdo('mousemove', '--window', d.window, str(f[0]), str(f[1]), 'sleep', '.2', 'click', '1')
    d.last = d.messages()
    return d.last


def inside_window(d: Driver, key: str):
    cx, cy, w, h = frames()[key]
    width, height = (int(value) for value in d.xdo('getwindowgeometry', '--shell', d.window).split('\n')[3:5]
                     for value in [value.split('=')[1]])
    assert cx - w // 2 >= 0 and cx + w // 2 <= width, (key, cx, w, width)
    assert cy - h // 2 >= 0 and cy + h // 2 <= height, (key, cy, h, height)


def is_selected(d: Driver, name: str) -> bool:
    st = d.node(name).get_state_set()
    return st.contains(Atspi.StateType.SELECTED) or st.contains(Atspi.StateType.CHECKED)


def focus_tab(d: Driver, name: str):
    """Reach the selected tab by keyboard, starting from the text above the tabs."""
    box = d.node('Keyboard, mouse, touchpad and typing by voice').get_extents(Atspi.CoordType.SCREEN)
    d.xdo('mousemove', str(box.x + 12), str(box.y + 8), 'sleep', '.2', 'click', '1')
    for _ in range(5):
        if d.focus() == [name]:
            break
        d.key('Tab')
    d.focused(name)


def check_tabs_and_keyboard(d: Driver):
    push(d, extra=dict(page=INPUT_PAGE, tab=0))
    assert page() == 'Input Devices', page()
    names = d.names()
    # The Device dropdown is gone; segmented tabs expose all 5 devices cleanly.
    for label in ('Keyboard', 'Mouse', 'Touchpad', 'Pointing Stick', 'Dictation'):
        assert label in names, (label, names)
    assert is_selected(d, 'Keyboard') and not is_selected(d, 'Mouse')
    d.shot('keyboard-light')

    # Focus the selected segment tab and cycle across all 5 devices with Right/Left arrows.
    focus_tab(d, 'Keyboard')

    d.key('Right')
    d.focused('Mouse')
    assert is_selected(d, 'Mouse')
    d.shot('mouse-light')

    d.key('Right')
    d.focused('Touchpad')
    assert is_selected(d, 'Touchpad')
    d.shot('touchpad-light')

    d.key('Right')
    d.focused('Pointing Stick')
    assert is_selected(d, 'Pointing Stick')
    # Technical jargon "Linux pointing-stick devices" is gone.
    assert not [n for n in d.names() if 'Linux pointing-stick' in n], d.names()
    d.shot('stick-light')

    d.key('Right')
    d.focused('Dictation')
    assert is_selected(d, 'Dictation')
    assert not [n for n in d.names() if '0600' in n or 'SHA-256' in n], d.names()
    d.shot('dictation-light')

    d.key('Left', 'Left')
    d.focused('Touchpad')
    assert is_selected(d, 'Touchpad')
    print('verified segmented device tabs and arrow-key navigation')


def check_visual_cards_and_search(d: Driver):
    # Search lands directly on Secondary click visual card on Touchpad tab.
    d.goto('secondary click')
    assert page() == 'Input Devices'
    assert any('Two-finger push' in f and 'selected' in f for f in d.focus()), d.focus()
    # Right arrow switches to Corner push and emits input.pad.clickMethod = 1.
    sent = d.press('Right')
    assert sent == [['input.pad.clickMethod', 1]], sent
    push(d, inputs=sample_inputs(**{'pad.clickMethod': 1}))
    assert any('Corner push' in n and 'selected' in n for n in d.names()), d.names()

    # Pointer click on Scroll method visual card ("Along the edge").
    sent = click_frame(d, 'input.pad.scrollMethod.1')
    assert sent == [['input.pad.scrollMethod', 1]], sent

    # Pointer click on Scroll direction visual card ("Traditional").
    sent = click_frame(d, 'input.pad.naturalScroll.0')
    assert sent == [['input.pad.naturalScroll', 0]], sent

    d.goto('Pinch for All Apps')
    assert any('Thumb and three fingers, Pinch together, Windows or All Apps, on' in f
               for f in d.focus()), d.focus()
    assert d.press('space') == [['input.pad.pinchApps', 0]]
    push(d, inputs=sample_inputs(**{'pad.pinchApps': 0}))
    assert click_gesture(d, 'Thumb and three fingers, Spread apart, Show Desktop, on') == [['input.pad.spreadDesktop', 0]]
    d.goto('Swipe to switch workspaces')
    d.shot('touchpad-gestures')

    # Search routes to Mouse primary button visual card.
    d.goto('mouse primary button')
    assert any('Left' in f and 'selected' in f for f in d.focus()), d.focus()
    sent = d.press('Right')
    assert sent == [['input.mouse.leftHanded', 1]], sent
    print('verified visual choice cards by search, keyboard arrows, and pointer clicks')


def check_osk_preferences(d: Driver):
    osk = dict(visible=0, activation=0,
               activationNames=['Automatically', 'When I touch a text field', 'Only when I ask'],
               panelButton=0, swipe=1, predictions=1, adaptLayout=1, autoCaps=1, doubleSpace=1,
               modifierRow=0, modifierRowNames=['Automatic', 'Always shown', 'Hidden until toggled'])
    push(d, extra=dict(page=INPUT_PAGE, tab=0, osk=osk))
    for label, key in (('Adapt keyboard to input field', 'adaptLayout'),
                       ('Capitalize sentences automatically', 'autoCaps'),
                       ('Double-space inserts a period', 'doubleSpace')):
        d.goto(label)
        d.focused(label)
        assert d.press('space') == [[f'osk.{key}', 0]], (label, d.last)
        osk[key] = 0
        push(d, extra=dict(page=INPUT_PAGE, tab=0, osk=osk))
        assert not is_selected(d, label), label
        d.goto(label)
        box = d.node(label).get_extents(Atspi.CoordType.SCREEN)
        d.messages(0.1)
        d.xdo('mousemove', str(box.x + box.width // 2), str(box.y + box.height // 2),
              'sleep', '.1', 'click', '1')
        sent = d.messages()
        assert sent == [[f'osk.{key}', 1]], (label, sent)
        osk[key] = 1
        push(d, extra=dict(page=INPUT_PAGE, tab=0, osk=osk))
        assert is_selected(d, label), label
    d.goto('Double-space inserts a period')
    d.shot('keyboard-automatic-light')
    appearance('dark')
    push(d, extra=dict(page=INPUT_PAGE, tab=0, osk=osk))
    d.goto('Double-space inserts a period')
    d.shot('keyboard-automatic-dark')
    appearance('light')
    print('verified automatic keyboard preferences by search, keyboard and pointer')


def check_touchscreen_tab(d: Driver):
    # Hidden by default when touch.shown is 0/absent; revealed by search or hardware presence.
    push(d, extra=dict(page=INPUT_PAGE, tab=0))
    assert 'Touchscreen' not in d.names(), d.names()
    d.goto('touchscreen')
    assert page() == 'Input Devices'
    assert is_selected(d, 'Touchscreen'), d.names()
    assert 'No touchscreen is connected. These settings apply when you connect one.' in d.names(), d.names()
    d.shot('touchscreen-absent-light')

    # Connected touchscreen exposes the 6th tab, display mapping, long-press, and rotation.
    touch_inputs = sample_inputs(**{
        'touch.shown': 1, 'touch.present': 1, 'touch.enabled': 1, 'touch.longPress': 1,
        'touch.outputNames': ['Automatic (Built-in display)', 'eDP-1'], 'touch.outputIndex': 0,
    })
    extra = dict(
        page=INPUT_PAGE,
        tab=5,
        osk=dict(visible=0, tabletMode=1, hasTouch=1, floating=0, activation=0,
                 activationNames=['Automatically', 'When I touch a text field', 'Only when I ask'],
                 panelButton=0, swipe=1, predictions=1, modifierRow=0,
                 modifierRowNames=['Automatic (Terminal and code)', 'Always shown', 'Hidden until toggled']),
        autorotate=dict(available=1, enabled=1, locked=0, orientation='normal', transform='normal'),
    )
    push(d, inputs=touch_inputs, extra=extra)
    names = d.names()
    assert 'Touchscreen' in names, names
    assert 'Press and hold for secondary click' in names, names
    assert 'Automatic screen rotation' in names, names
    assert 'Show on-screen keyboard' in names, names
    d.shot('touchscreen-light')
    appearance('dark')
    push(d, inputs=touch_inputs, extra=extra)
    d.shot('touchscreen-dark')
    appearance('light')
    print('verified Touchscreen tab visibility, search, light and dark layouts')


def check_stylus_and_wireless_batteries(d: Driver):
    # Hidden by default when stylus.shown is 0/absent; revealed by search or digitizer presence.
    push(d, extra=dict(page=INPUT_PAGE, tab=0))
    assert 'Stylus' not in d.names(), d.names()
    d.goto('pen tip feel')
    assert page() == 'Input Devices'
    assert is_selected(d, 'Stylus'), d.names()
    assert 'No stylus or pen digitizer is connected. These settings apply when you connect one.' in d.names(), d.names()

    stylus_inputs = sample_inputs(**{
        'stylus.shown': 1, 'stylus.present': 1,
        'stylus.deviceName': 'Lenovo Precision Pen 2',
        'stylus.outputNames': ['Automatic (Built-in display)', 'All displays', 'eDP-1'],
        'stylus.outputIndex': 0,
        'stylus.pressure': 1,
        'stylus.palmRejection': 1,
        'stylus.button1': 0,
        'stylus.button2': 0,
    })
    periph_live = {
        'devices': [
            {'id': 'pen0', 'name': 'Lenovo Precision Pen 2', 'category': 'stylus',
             'capacity': 78, 'charging': False, 'full': False, 'low': False, 'critical': False,
             'cached': False, 'hasBattery': True, 'status': '78% · Ready'},
            {'id': 'kb0', 'name': 'Keychron K3 Wireless', 'category': 'keyboard',
             'capacity': 84, 'charging': False, 'full': False, 'low': False, 'critical': False,
             'cached': False, 'hasBattery': True, 'status': 'Connected'},
            {'id': 'ms0', 'name': 'MX Master 3S', 'category': 'mouse',
             'capacity': 16, 'charging': False, 'full': False, 'low': True, 'critical': False,
             'cached': False, 'hasBattery': True, 'status': 'Low battery'},
        ],
        'byCategory': {
            'stylus': [{'id': 'pen0', 'name': 'Lenovo Precision Pen 2', 'category': 'stylus',
                        'capacity': 78, 'charging': False, 'full': False, 'low': False, 'critical': False,
                        'cached': False, 'hasBattery': True, 'status': '78% · Ready'}],
            'keyboard': [{'id': 'kb0', 'name': 'Keychron K3 Wireless', 'category': 'keyboard',
                          'capacity': 84, 'charging': False, 'full': False, 'low': False, 'critical': False,
                          'cached': False, 'hasBattery': True, 'status': 'Connected'}],
            'mouse': [{'id': 'ms0', 'name': 'MX Master 3S', 'category': 'mouse',
                       'capacity': 16, 'charging': False, 'full': False, 'low': True, 'critical': False,
                       'cached': False, 'hasBattery': True, 'status': 'Low battery'}],
            'touchpad': [],
        },
        'stylus': {
            'present': True, 'name': 'Lenovo Precision Pen 2', 'hasBattery': True,
            'batterySupported': True, 'awaitingProximity': False, 'capacity': 78,
            'charging': False, 'full': False, 'low': False, 'critical': False,
            'cached': False, 'status': '78% · Ready', 'shortStatus': '78%',
        },
    }
    push(d, inputs=stylus_inputs, extra=dict(page=INPUT_PAGE, tab=6, peripheralBatteries=periph_live))
    names = d.names()
    assert 'Stylus' in names, names
    assert any('Lenovo Precision Pen 2' in n and '78%' in n for n in names), names
    assert 'Ignore touch while using pen' in names, names
    assert 'Lower button' in names and 'Upper button' in names, names
    # The test area says what the buttons are set to, and a mouse writes on it.
    area = d.node('Pen test area')
    assert area.get_description() == ('Lower button: Secondary click. Upper button: Erase. '
                                      'Ink fades after 10 seconds.'), area.get_description()
    x, y, width, _ = d.frame('stylus.trial')
    d.shot('stylus-light')
    d.xdo('mousemove', '--window', d.window, str(x - width // 4), str(y - 30), 'mousedown', '1',
          *[part for step in range(1, 9) for part in
            ('mousemove', '--window', d.window, str(x - width // 4 + step * width // 16),
             str(y - 30 + (20 if step % 2 else -10)), 'sleep', '.03')],
          'mouseup', '1', 'sleep', '.3')
    d.shot('stylus-written-light')
    assert Path(OUT, 'stylus-written-light.png').read_bytes() != Path(OUT, 'stylus-light.png').read_bytes()
    assert d.messages(0.2) == [], 'writing on the test area changes no setting'

    # Dark appearance + low-battery USI stylus warning state (Flex 5i style).
    periph_low = dict(periph_live, byCategory=dict(periph_live['byCategory'], stylus=[{
        'id': 'usi0', 'name': 'USI Stylus', 'category': 'stylus',
        'capacity': 14, 'charging': False, 'full': False, 'low': True, 'critical': False,
        'cached': True, 'hasBattery': True, 'status': '14% · Low battery (last read on screen)',
    }]))
    appearance('dark')
    push(d, inputs=stylus_inputs, extra=dict(page=INPUT_PAGE, tab=6, peripheralBatteries=periph_low))
    assert any('USI Stylus' in n and '14%' in n for n in d.names()), d.names()
    d.shot('stylus-low-dark')

    # macOS-inspired wireless keyboard and wireless mouse battery cards on Keyboard & Mouse tabs.
    appearance('light')
    push(d, inputs=stylus_inputs, extra=dict(page=INPUT_PAGE, tab=0, peripheralBatteries=periph_live))
    assert any('Keychron K3 Wireless' in n and '84%' in n for n in d.names()), d.names()
    d.shot('keyboard-wireless-battery-light')

    push(d, inputs=stylus_inputs, extra=dict(page=INPUT_PAGE, tab=1, peripheralBatteries=periph_live))
    assert any('MX Master 3S' in n and '16%' in n for n in d.names()), d.names()
    d.shot('mouse-wireless-battery-light')
    print('verified Stylus tab, low-battery warning, and macOS-style Keyboard/Mouse battery cards')


def check_absent_devices(d: Driver):
    """A touchpad or stick this computer never had has no tab, and search still reaches its settings."""
    note = 'No pointing stick is connected. These settings apply when you connect one.'
    absent = {'pad.shown': 1, 'pad.present': 1, 'stick.shown': 0, 'stick.present': 0}
    d.resize(900, 1240)
    push(d, inputs=sample_inputs(**absent), extra=dict(page=INPUT_PAGE, tab=2))
    names = d.names()
    assert 'Pointing Stick' not in names and 'Dictation' in names, names
    d.shot('no-stick-light')

    # The arrows pass over it both ways.
    focus_tab(d, 'Touchpad')
    d.key('Right')
    d.focused('Dictation')
    d.key('Left')
    d.focused('Touchpad')

    # Search opens it, says why it was not there, and it goes when left.
    d.goto('pointing stick speed')
    names = d.names()
    assert is_selected(d, 'Pointing Stick') and note in names, names
    d.shot('no-stick-found')
    push(d, inputs=sample_inputs(**absent), extra=dict(page=INPUT_PAGE, tab=1))
    names = d.names()
    assert 'Pointing Stick' not in names and note not in names, names

    # Plugged in while the page is open: the tab arrives and the focus stays. Unplugged: the tab stays.
    focus_tab(d, 'Mouse')
    push(d, inputs=sample_inputs(**dict(absent, **{'stick.shown': 1, 'stick.present': 1})))
    d.focused('Mouse')
    assert 'Pointing Stick' in d.names(), d.names()
    push(d, inputs=sample_inputs(**dict(absent, **{'stick.shown': 1})), extra=dict(page=INPUT_PAGE, tab=3))
    assert note in d.names(), d.names()

    # A desktop computer with neither, wide, dark and compact.
    neither = sample_inputs(**dict(absent, **{'pad.shown': 0, 'pad.present': 0}))
    appearance('dark')
    push(d, inputs=neither, extra=dict(page=INPUT_PAGE, tab=1))
    names = d.names()
    assert 'Touchpad' not in names and 'Pointing Stick' not in names, names
    d.shot('neither-dark')
    d.resize(320, 640)
    time.sleep(0.4)
    inside_window(d, 'tab')
    d.shot('neither-compact-320')
    push(d, inputs=neither, extra=dict(page=INPUT_PAGE, tab=2))
    assert 'No touchpad is connected. These settings apply when you connect one.' in d.names(), d.names()
    d.shot('touchpad-found-compact-320')
    appearance('light')
    print('verified tabs of absent devices: hidden, passed over, found by search, and back when plugged in')


LAYOUTS = ('System default|Albanian|Arabic|Armenian|Belgian|Bulgarian|Croatian|Czech|Danish|Dutch|English (UK)|English (US)|'
           'Estonian|Finnish|French|French (Canada)|Georgian|German|German (Switzerland)|Greek|Hebrew|Hungarian|Icelandic|Irish|'
           'Italian|Japanese|Latvian|Lithuanian|Norwegian|Polish|Portuguese|Portuguese (Brazil)|Romanian|Serbian|Slovak|'
           'Slovenian|Spanish|Spanish (Latin America)|Swedish|Turkish|Ukrainian').split('|')


def check_long_layout_list(d: Driver):
    """The real list of layouts is long. It is searched by typing, with nothing about it in Settings."""
    d.resize(1040, 720)
    push(d, inputs=sample_inputs(layoutNames=LAYOUTS, layout=LAYOUTS.index('English (US)')), extra=dict(page=INPUT_PAGE, tab=0))
    for mode in ('light', 'dark'):
        appearance(mode)
        d.click('input.layout')
        assert len(d.menu()) == len(LAYOUTS), d.menu()
        d.node('Primary layout, type to search')
        d.shot(f'layouts-{mode}')
        d.type('ger')
        assert d.menu() == ['German', 'German (Switzerland)'], d.menu()
        d.node('Primary layout, search: ger, 2 matches')
        d.shot(f'layouts-ger-{mode}')
        # Escape gives the list back, then closes it. Nothing is chosen and Settings hears neither.
        d.key('Escape')
        assert len(d.menu()) == len(LAYOUTS), d.menu()
        d.key('Escape')
        assert d.menu() is None, d.menu()
        assert not [m for m in d.messages(0.2) if 'input.layout' in str(m)]
    appearance('light')
    # A later word, by keyboard from the closed control, with Return.
    d.type('brazil')
    assert d.menu() == ['Portuguese (Brazil)'], d.menu()
    sent = d.press('Return')
    assert [m for m in sent if 'input.layout' in str(m) and str(LAYOUTS.index('Portuguese (Brazil)')) in str(m)], sent
    print('verified searching a long list of layouts')


def check_compact_and_dark(d: Driver):
    appearance('dark')
    push(d, extra=dict(page=INPUT_PAGE, tab=2))
    d.shot('touchpad-dark')
    d.goto('Swipe to switch workspaces')
    d.shot('touchpad-gestures-dark')
    push(d, extra=dict(page=INPUT_PAGE, tab=2))

    # At 320px compact width, the device selector collapses to icon-only buttons inside the viewport.
    d.resize(320, 640)
    time.sleep(0.4)
    inside_window(d, 'tab')
    for label in ('Keyboard', 'Mouse', 'Touchpad', 'Pointing Stick', 'Dictation'):
        box = d.node(label).get_extents(Atspi.CoordType.WINDOW)
        assert box.x >= 0 and box.x + box.width <= 320 and box.height >= 44, (label, box.x, box.width, box.height)
    d.shot('touchpad-compact-320')

    d.goto('menu bar')
    assert is_selected(d, 'Keyboard'), d.names()
    words = next(name for name in d.names() if 'Super+M' in name)
    assert 'Tab' in words and 'Super+/' in words, words
    box = d.node(words).get_extents(Atspi.CoordType.WINDOW)
    assert 0 <= box.y < box.y + box.height <= 640, (box.y, box.height)
    d.shot('menu-shortcuts-compact')
    d.goto('keyboard shortcuts')
    d.key('Return')
    assert page() == 'Keyboard Shortcuts', page()
    for label in ('Find by Shortcut…', 'Search commands', 'Focus Menu Bar, primary, Super+M',
                  'Focus Menu Bar, alternate, Add Alternate…'):
        box = d.node(label).get_extents(Atspi.CoordType.WINDOW)
        assert 0 <= box.x < box.x + box.width <= 320 and 0 <= box.y < box.y + box.height <= 640, label
    d.shot('shortcuts-compact-dark')
    d.key('Escape')
    assert page() == 'Input Devices', page()

    appearance('light')
    d.resize(900, 1240)
    push(d, extra=dict(font_size=20, page=INPUT_PAGE, tab=2))
    d.shot('touchpad-large-text')
    push(d, inputs=sample_inputs(shortcuts=dict(DEFAULT_KEYS, panel=['Super+F10', 'Super+Shift+M'])),
         extra=dict(page=INPUT_PAGE, tab=7, font_size=28))
    d.click('keys.custom')
    assert 'Open System Menu, alternate, Super+Shift+M' in d.names(), d.names()
    assert not any('Focus Menu Bar' in name for name in d.names()), d.names()
    d.shot('shortcuts-large-text')
    d.click('keys.set.panel')
    assert 'Recording is unavailable in this session.' in d.names(), d.names()
    d.click('keys.remove')
    sent = d.click('keys.save')
    assert ['input.shortcuts', dict(DEFAULT_KEYS, panel=['Super+Shift+M'])] in sent, sent
    print('verified shortcut search, filtering, pointer removal, promotion and unavailable recorder')
    print('verified dark mode, 320px compact icon tabs, and large text scaling')


def check_opening_focus():
    # Cover both the usual first state and the fallback window shown before it arrives.
    initial = dict(page=0, personal=1, inputs=sample_inputs(), font_size=14)
    for delayed in (False, True):
        appearance('dark' if delayed else 'light')
        d = Driver(initial_state=None if delayed else initial)
        try:
            d.resize(420 if delayed else 960, 720)
            if not delayed:
                d.shot('settings-ready')
            d.type('Touch')
            if delayed:
                push(d, extra=initial)
            else:
                push(d)
            d.type('pad')
            assert d.typed() == ['Touchpad'], (d.focus(), d.typed())
            d.shot('settings-first-keys-' + ('compact' if delayed else 'wide'))
            d.key('Return')
            assert page() == 'Input Devices' and is_selected(d, 'Touchpad')
            before = d.focus()
            assert before and not d.typed(), before
            push(d)
            assert d.focus() == before, (before, d.focus())
        finally:
            d.close()
    appearance('light')
    print('verified immediate search and focus after opening a result, with early and late state')


def check_navigation_history(d: Driver):
    def click_button(name):
        box = d.node(name).get_extents(Atspi.CoordType.WINDOW)
        d.xdo('mousemove', '--window', d.window, str(box.x + box.width // 2),
              str(box.y + box.height // 2), 'click', '1')
        d.messages()

    d.resize(1140, 820)
    push(d, extra=dict(page=4, wallpaper='Dusk', gallery=dict(sources=['My Backgrounds'], index=0, total=0)))
    assert not d.enabled('Back') and not d.enabled('Forward')
    d.click('browse')
    assert 'back' in frames()
    d.shot('settings-navigation-wallpaper')
    click_button('Back')
    assert 'browse' in frames() and d.enabled('Forward')
    d.key('alt+Right')
    assert 'back' in frames()

    d.resize(420, 760)
    d.goto('Swipe to go Back and Forward')
    assert page() == 'Input Devices' and is_selected(d, 'Touchpad')
    assert 'input.pad.navigation' in frames()
    d.shot('settings-navigation-touchpad-compact')
    click_button('Back')
    assert '‹ Search results' not in d.names()
    assert 'Swipe to go Back and Forward, Input Devices' in d.names(), d.names()
    click_button('Forward')
    assert '‹ Search results' in d.names()
    assert ['input.pad.navigation', 0] in click_gesture(d, 'Two fingers, Go Back and Forward, on')

    d.key('alt+Left')
    assert '‹ Search results' not in d.names()
    d.key('ctrl+f', 'alt+Left')
    assert 'Swipe to go Back and Forward, Input Devices' in d.names()
    d.key('Escape')
    assert not d.enabled('Forward')
    print('verified Settings history controls, nested Wallpaper, compact search and forward invalidation')


if __name__ == '__main__':
    check_opening_focus()
    d = Driver()
    try:
        check_navigation_history(d)
    except AssertionError:
        d.shot('settings-navigation-failure')
        raise
    finally:
        d.close()
    if os.getenv('LUMEN_SETTINGS_NAVIGATION_ONLY'):
        sys.exit(0)

    d = Driver()
    try:
        check_tabs_and_keyboard(d)
        check_visual_cards_and_search(d)
        check_osk_preferences(d)
        check_touchscreen_tab(d)
        check_stylus_and_wireless_batteries(d)
        check_compact_and_dark(d)
        check_absent_devices(d)
        check_long_layout_list(d)
    except AssertionError:
        d.shot('failure')
        raise
    finally:
        d.close()

    # Under LUMEN_REDUCED_MOTION=YES, scroll direction cards hold completely still (0 moving pixels).
    d = Driver(LUMEN_REDUCED_MOTION='YES')
    try:
        push(d, extra=dict(page=INPUT_PAGE, tab=2))
        d.goto('Swipe to switch workspaces')
        d.shot('reduced-motion-1')
        d.shot('reduced-motion-2')
        diff = subprocess.run(
            ['compare', '-metric', 'AE', f'{OUT}/reduced-motion-1.png', f'{OUT}/reduced-motion-2.png', 'null:'],
            capture_output=True, text=True).stderr.split()[0]
        assert float(diff) == 0, f'{diff} pixels moved under LUMEN_REDUCED_MOTION=YES'
        Path(OUT, 'reduced-motion-2.png').unlink()
    finally:
        d.close()
    print('verified 0 moving pixels under reduced motion')
    print('Verified System Settings -> Input Devices')
