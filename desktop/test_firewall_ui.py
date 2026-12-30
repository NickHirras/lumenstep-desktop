# SPDX-License-Identifier: GPL-2.0-or-later
"""Walk the Firewall page with the native Settings window and a fake state socket."""
from __future__ import annotations

from time import time
import unittest

if __name__ != '__main__':
    raise unittest.SkipTest('a scripted session, run by desktop/firewall-ui-test')

import testenv
testenv.isolate(integration=True)

from settings_ui_driver import Atspi, Driver, appearance, page

FIREWALL = 23
UUID = 'c6a6c070-207f-4806-a172-29aba4e736fc'
DEVICE = '192.0.2.12'
SERVICE = 'Website Preview'
SHARE = 'Share a Service'
SHARE_BUTTON = 'Share a Service…'
FIELD = 'Device IP address'
SHARE_REFUSAL = 'Enter an IPv4 or IPv6 address, such as 192.0.2.12.'


def push(driver, *, route=None, extra=None, **changes):
    firewall = dict(enabled=True, network='Studio Wi-Fi', uuid=UUID, interface='wlan0',
                    profile='public', rules=[], events=[], connections=[], error='', busy=False,
                    pending=False, mode='managed')
    firewall.update(changes)
    state = dict(firewall=firewall, **(extra or {}))
    if route is not None:
        state['page'] = route
    return driver.push({}, **state)


def command(op, **fields):
    return [['firewall', dict(op=op, **fields)]]


def click_name(driver, name, *, editable=False):
    node = next((node for node in driver.nodes() if node.get_name() == name and
                 node.get_state_set().contains(Atspi.StateType.EDITABLE)), None) if editable else driver.node(name)
    assert node is not None, (name, driver.names())
    box = node.get_extents(Atspi.CoordType.SCREEN)
    assert box.width > 0 and box.height > 0, (name, box)
    driver.messages(0.1)
    driver.xdo('mousemove', str(box.x + box.width // 2), str(box.y + box.height // 2), 'sleep', '.2', 'click', '1')
    return driver.messages()


def choose(driver, name, item):
    names = [control for control in driver.names() if control.startswith(name + ', ')]
    assert len(names) == 1, (name, names)
    assert click_name(driver, names[0]) == []
    assert item in driver.menu(), driver.menu()
    assert click_name(driver, item) == []


def opens_and_checks_status(driver):
    push(driver, route=0)
    assert page() == 'Network'
    assert click_name(driver, 'Network') == []
    assert click_name(driver, 'Open Firewall') == [['firewall.pageActive', True]]
    assert page() == 'Firewall'
    driver.focused('Refresh Status')
    assert driver.press('space') == command('status')
    driver.shot('firewall-light')
    assert click_name(driver, 'Back') == [['firewall.pageActive', False]]
    assert page() == 'Network'
    driver.goto('firewall status')
    assert page() == 'Firewall'
    driver.focused('Refresh Status')
    assert 'On · Unrequested incoming connections are blocked.' in driver.names()
    assert 'Studio Wi-Fi · Public' in driver.names()
    print('Network link, Back, search, keyboard focus and Refresh Status')


def share_and_stop(driver):
    driver.goto('share a service')
    driver.focused(SHARE_BUTTON)
    assert driver.press('space') == []
    assert SHARE in driver.names()
    driver.focused(f'Service, {SERVICE}')
    driver.shot('firewall-share')
    assert driver.press('Return') == []
    driver.focused(FIELD)
    assert SHARE_REFUSAL in driver.names()
    driver.type('invalid')
    assert driver.press('Return') == []
    driver.focused(FIELD)
    driver.key('ctrl+a')
    driver.type(DEVICE)
    add = dict(action='allow', direction='in', proto='tcp', port=3000, peer=DEVICE,
               scope='network', uuid=UUID, minutes=15, label=SERVICE)
    assert driver.press('Return') == command('add', **add)
    driver.focused(SHARE_BUTTON)

    rule = dict(add, id='test-sharing-rule', expires=int(time()) + 900, active=True)
    push(driver, rules=[rule], busy=True)
    driver.under('firewall.share', 'Waiting for the firewall…')
    push(driver, rules=[rule])
    assert SERVICE in driver.names()
    driver.shot('firewall-sharing-active')
    assert click_name(driver, f'Stop sharing {SERVICE}') == command('remove', id=rule['id'])
    push(driver)
    driver.focused(SHARE_BUTTON)
    pending = dict(pending=True, pendingId='another-change', pendingUntil=int(time()) + 25)
    push(driver, rules=[rule], **pending)
    stop = f'Stop sharing {SERVICE}'
    assert driver.enabled(stop)
    for _ in range(10):
        if driver.focus() == [stop]:
            break
        driver.key('Tab')
    driver.focused(stop)
    assert driver.press('space') == command('remove', id=rule['id'])
    push(driver, **pending)
    driver.focused('Refresh Status')
    push(driver)
    print('one-device share, validation, wait, immediate stop with and without a pending change, and focus restoration')


def cancel_or_broaden(driver):
    driver.goto('share a service')
    driver.key('space')
    choose(driver, 'Share with', 'Devices on This Network')
    assert 'Any device that can reach this computer through this network can connect.' in driver.names()
    choose(driver, 'Duration', 'Until Removed')
    assert click_name(driver, 'Share') == []
    assert 'Share Until Removed?' in driver.names()
    assert driver.press('Return') == []
    assert 'Share Until Removed?' not in driver.names()
    driver.focused(SHARE_BUTTON)

    driver.key('space')
    choose(driver, 'Share with', 'Devices on This Network')
    choose(driver, 'Duration', '1 Hour')
    push(driver, uuid='replacement-network')
    assert click_name(driver, 'Share') == []
    assert 'The network changed. Close this form and open it again on the network you want.' in driver.names()
    assert driver.press('Escape') == []
    driver.key('space')
    choose(driver, 'Share with', 'Devices on This Network')
    choose(driver, 'Duration', '1 Hour')
    assert click_name(driver, 'Share') == command('add', action='allow', direction='in', proto='tcp',
        port=3000, peer='any', scope='network', uuid='replacement-network', minutes=60, label=SERVICE)
    push(driver, pending=True, pendingId='test-undo', pendingUntil=int(time()) + 25)
    assert click_name(driver, 'Undo') == command('undo', id='test-undo')
    push(driver)
    print('whole-network sharing, permanent review cancellation, network change and Undo')


def advanced_diagnostics(driver):
    driver.goto('advanced rules')
    driver.focused('Show Rules')
    assert driver.press('space') == []
    assert 'The profile follows the saved connection. A wired connection may use the same profile in different places.' in driver.names()
    assert click_name(driver, 'Add Rule…') == []
    assert 'Add Firewall Rule' in driver.names()
    choose(driver, 'Action', 'Block')
    choose(driver, 'Direction', 'Outgoing')
    choose(driver, 'Protocol', 'UDP')
    choose(driver, 'Applies on', 'Work Networks')
    click_name(driver, 'Port', editable=True)
    driver.type('65536')
    assert driver.press('Return') == []
    driver.focused('Port')
    assert 'Enter a port number from 1 to 65535.' in driver.names()
    driver.key('ctrl+a')
    driver.type('53')
    click_name(driver, 'Device address or range', editable=True)
    driver.type('192.0.2.0/24')
    assert driver.press('Return') == command('add', action='block', direction='out', proto='udp',
        port=53, peer='192.0.2.0/24', scope='work', minutes=15, label='')
    push(driver, pending=True, pendingId='test-new-rule', pendingUntil=int(time()) + 25)
    assert click_name(driver, 'Keep Changes') == command('confirm', id='test-new-rule')
    push(driver)

    driver.goto('firewall diagnostics')
    driver.focused('Show Diagnostics')
    assert driver.press('space') == []
    driver.key('Tab')
    driver.focused('Check Connections')
    assert driver.press('space') == command('connections')
    push(driver, events=['TCP connection to port 3000 was blocked.'], connections=['TCP 192.0.2.5:3000 · Listening'])
    assert 'TCP connection to port 3000 was blocked.' in driver.names()
    assert 'TCP 192.0.2.5:3000 · Listening' in driver.names()
    driver.shot('firewall-diagnostics')
    print('custom outbound UDP block, range, profile scope and connection diagnostics')


def forwarded_rule(driver):
    driver.goto('advanced rules')
    driver.focused('Hide Rules')
    assert click_name(driver, 'Add Rule…') == []
    choose(driver, 'Action', 'Block')
    choose(driver, 'Direction', 'Forwarded')
    assert any('destination address and port after translation' in name for name in driver.names())
    click_name(driver, 'Port', editable=True)
    driver.type('443')
    click_name(driver, 'Device address or range', editable=True)
    driver.type('2001:db8::/64')
    driver.shot('firewall-forwarded-form')
    assert driver.press('Return') == command('add', action='block', direction='forward', proto='tcp',
        port=443, peer='2001:db8::/64', scope='network', uuid=UUID, minutes=15, label='')
    rule = dict(id='test-forward-rule', label='Guest web server', action='block', direction='forward',
        proto='tcp', port=443, peer='2001:db8::/64', scope='network', uuid=UUID, active=True)
    push(driver, rules=[rule])
    assert any(name.startswith('Block forwarded · TCP 443 · To 2001:db8::/64 · Studio Wi-Fi')
               for name in driver.names())
    print('forwarded rule, translated destination help, IPv6 range and rule label')


def app_network_access(driver):
    app = dict(id='org.example.Photos', name='Example Photos', allowed=True, editable=True, reason='')
    toggle = f"Network access for {app['name']}"
    fixed = dict(id='org.example.Reader', name='Example Reader', allowed=False, editable=False,
                 reason='Blocked by the app’s Flatpak permissions.')
    push(driver, enabled=False)
    driver.goto('app network access')
    driver.focused('Check Apps')
    assert driver.press('space') == command('apps')
    push(driver, enabled=False, apps=[app, fixed])
    assert f"Flatpak · {fixed['reason']}" in driver.names()
    assert driver.node(toggle).get_state_set().contains(Atspi.StateType.CHECKED)
    driver.focused('Refresh Apps')
    driver.key('Tab')
    driver.focused('Filter apps')
    driver.key('Tab')
    driver.focused(toggle)
    assert driver.press('space') == []
    driver.focused('Cancel')
    assert 'Block App Network Access?' in driver.names()
    assert any('Example Photos will lose access' in name and 'Quit and reopen' in name for name in driver.names())
    driver.shot('firewall-app-review')
    assert driver.press('Return') == []
    driver.focused(toggle)
    assert driver.node(toggle).get_state_set().contains(Atspi.StateType.CHECKED)
    assert driver.press('space', 'Tab', 'space') == command('app', id=app['id'], allowed=False)
    push(driver, enabled=False, apps=[dict(app, allowed=False), fixed])
    assert not driver.node(toggle).get_state_set().contains(Atspi.StateType.CHECKED)
    assert 'Flatpak · Network access blocked.' in driver.names()
    driver.shot('firewall-apps')
    assert click_name(driver, toggle) == []
    assert 'Restore Flatpak Network Permissions?' in driver.names()
    assert click_name(driver, 'Restore Permissions') == command('app', id=app['id'], allowed=True)
    push(driver, enabled=False, apps=[app, fixed])
    assert driver.node(toggle).get_state_set().contains(Atspi.StateType.CHECKED)
    assert driver.press('space') == []
    push(driver, enabled=False, apps=[])
    assert click_name(driver, 'Block Access') == []
    assert 'No apps found.' in driver.names()
    print('Flatpak access with firewall off, read-only permission, cancel, block, restore and app removal during review')


def mixed_app_network_access(driver):
    snap = dict(id='snap:opaque-key', identifier='sample-player', name='Sample Player', kind='snap',
                allowed=True, editable=True)
    native = dict(id='native:opaque-key', identifier='example-maps.desktop', name='Example Maps',
                  kind='native', allowed=True, editable=True)
    classic = dict(id='snap:classic-key', identifier='sample-builder', name='Sample Builder', kind='snap',
                   allowed=True, editable=False, reason='Classic confinement gives this app network access.')
    flatpak = dict(id='org.example.Photos', identifier='org.example.Photos', name='Example Photos',
                   kind='flatpak', allowed=True, editable=True)
    push(driver, apps=[flatpak, snap, classic, native])
    driver.goto('app network access')
    driver.shot('firewall-apps-all')
    note = 'Couldn’t read Flatpak apps. Refresh to try again.'
    push(driver, apps=[snap, classic, native], appsNote=note)
    driver.goto('app network access')
    assert note in driver.names()
    assert f"Snap · {classic['reason']}" in driver.names()
    assert 'Network access for Sample Builder' not in driver.names()
    snap_toggle = 'Network access for Sample Player'
    driver.shot('firewall-apps-mixed')
    assert click_name(driver, snap_toggle) == []
    assert 'Block Snap Network Access?' in driver.names()
    assert any('everyone on this computer' in name and 'an administrator' in name
               and snap['identifier'] in name and 'Restart the app and its services' in name for name in driver.names())
    driver.shot('firewall-snap-review')
    assert driver.press('Return') == []
    driver.focused(snap_toggle)
    assert driver.press('space', 'Tab', 'space') == command('app', id=snap['id'], allowed=False)
    push(driver, apps=[dict(snap, allowed=False), classic, native], appsNote=note)
    assert click_name(driver, snap_toggle) == []
    assert any('previously connected network permissions' in name for name in driver.names())
    assert click_name(driver, 'Restore Access') == command('app', id=snap['id'], allowed=True)

    others = [dict(id=f'flatpak:app{i}', name=f'Installed App {i}', kind='flatpak', allowed=True)
              for i in range(45)]
    apps = others + [snap, classic, native]
    push(driver, apps=apps, appsNote=note)
    assert 'Showing 40 of 48 apps' in driver.names()
    driver.goto('app network access')
    driver.key('Tab')
    driver.focused('Filter apps')
    driver.type('native maps')
    assert 'native maps' in driver.typed()
    assert 'Installed App 0' not in driver.names()
    push(driver, apps=apps, appsNote=note)
    assert 'native maps' in driver.typed()
    native_toggle = 'Run Offline for Example Maps'
    driver.key('Tab')
    driver.focused(native_toggle)
    assert not driver.node(native_toggle).get_state_set().contains(Atspi.StateType.CHECKED)
    assert driver.press('space') == []
    assert 'Run App Offline?' in driver.names()
    assert any('New LumenStep launches' in name and 'Terminal launches' in name and native['identifier'] in name
               and 'sound' in name and 'desktop services' in name for name in driver.names())
    driver.shot('firewall-native-review')
    assert click_name(driver, 'Run Offline') == command('app', id=native['id'], allowed=False)
    push(driver, apps=others + [snap, classic, dict(native, allowed=False)], appsNote=note)
    assert driver.node(native_toggle).get_state_set().contains(Atspi.StateType.CHECKED)
    assert click_name(driver, native_toggle) == []
    assert click_name(driver, 'Turn Off') == command('app', id=native['id'], allowed=True)
    push(driver, apps=apps, appsNote=note)
    driver.key('Shift+Tab')
    driver.focused('Filter apps')
    driver.key('Escape')
    assert 'Showing 40 of 48 apps' in driver.names()
    assert click_name(driver, 'Show More Apps') == []
    assert native_toggle in driver.names()
    print('mixed app sources, partial results, Snap scope, native preference, searching and expanding the app list')


def check_appearance(driver):
    appearance('dark')
    push(driver, route=FIREWALL, extra=dict(font_size=26),
         error='Couldn’t change the firewall. Try again.')
    driver.resize(320, 300)
    driver.goto('firewall status')
    driver.focused('Refresh Status')
    control = driver.node('Refresh Status')
    box = control.get_extents(Atspi.CoordType.WINDOW)
    assert control.get_state_set().contains(Atspi.StateType.SHOWING) and box.y >= 60 and box.y + box.height <= 210, box
    driver.shot('firewall-dark-compact')
    x, _, width, _ = driver.frame('firewall.status')
    assert 0 <= x - width / 2 < x + width / 2 <= 320, driver.frame('firewall.status')
    push(driver, route=FIREWALL, mode='external', error='Another firewall manages this computer.')
    names = driver.names()
    assert 'Managed by another firewall.' in names
    assert SHARE_BUTTON not in names and 'Turn Off…' not in names
    app = dict(id='org.example.Photos', name='Example Photos', allowed=True, editable=True, reason='')
    push(driver, route=FIREWALL, mode='external', apps=[app], extra=dict(font_size=26))
    driver.goto('app network access')
    driver.focused('Refresh Apps')
    driver.key('Tab')
    driver.focused('Filter apps')
    driver.key('Tab')
    driver.focused('Network access for Example Photos')
    assert driver.press('space') == []
    driver.focused('Cancel')
    for button in ('Cancel', 'Block Access'):
        box = driver.node(button).get_extents(Atspi.CoordType.WINDOW)
        assert box.width > 0 and 0 <= box.x < box.x + box.width <= 320, (button, box)
    driver.shot('firewall-app-review-dark-compact')
    assert driver.press('Escape') == []
    print('dark compact 200% text, app review and read-only external firewall')


appearance('light')
driver = Driver(LUMEN_REDUCED_MOTION='YES')
try:
    driver.resize(1100, 860)
    for check in (opens_and_checks_status, share_and_stop, cancel_or_broaden, advanced_diagnostics,
                  forwarded_rule, app_network_access, mixed_app_network_access, check_appearance):
        check(driver)
except AssertionError:
    print('last messages:', driver.last, 'names:', driver.names())
    driver.shot('failure')
    raise
finally:
    driver.close()
