# SPDX-License-Identifier: GPL-2.0-or-later
"""Drive System Settings -> Printers through its state socket, the keyboard and AT-SPI."""
from __future__ import annotations

import copy
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import time
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
if __name__ != '__main__':
    raise unittest.SkipTest('a scripted session, run by desktop/printers-ui-test')
import testenv
testenv.isolate(integration=True)

import gi
gi.require_version('Atspi', '2.0')
from gi.repository import Atspi

APP, THEME, OUT = sys.argv[1:4]


def printer(pid, name, **kw):
    return dict(dict(id=pid, name=name, model='', location='', connection='Network', state='idle', status='Ready',
                     detail='', severity='', default=False, jobs=0, supplies=[], operation=''), **kw)


def supply(name, level, color, low=False):
    return dict(name=name, level=level, color=color, low=low)


def job(jid, title, **kw):
    return dict(dict(id=jid, printer='Studio_Inkjet', printerName='Studio Inkjet', title=title, owner='sam', mine=True,
                     state='pending', status='Waiting', canCancel=True, operation=''), **kw)


def sample(**kw):
    """The shared sample from the bridge contract."""
    state = dict(
        available=True, reason='', loading=False, busy=False, searching=False, error='', canAdvanced=True, default='Office_Laser',
        printers=[
            printer('Office_Laser', 'Office Laser', model='Brother HL-L2350DW', location='Hallway', default=True,
                    supplies=[supply('Black', 62, '#000000')]),
            printer('Studio_Inkjet', 'Studio Inkjet', model='EPSON ET-2800 Series', state='attention',
                    status='Needs attention', detail='Out of paper', severity='warning', jobs=2,
                    supplies=[supply('Black', 80, '#000000'), supply('Cyan', 45, '#00FFFF'),
                              supply('Magenta', 12, '#FF00FF', True), supply('Yellow', 70, '#FFFF00')]),
            printer('Label_Printer', 'Label Printer', connection='USB', state='paused', status='Paused'),
        ],
        jobs=[job(41, 'Quarterly report.pdf', state='stopped', status='Waiting for paper'), job(42, 'Boarding pass.pdf')],
        nearby=[dict(id='n1', name='Kitchen Inkjet', detail='Network', driverless=True, operation=''),
                dict(id='n2', name='Old Plotter', detail='USB · Needs a driver', driverless=False, operation='')])
    state.update(kw)
    return copy.deepcopy(state)


def pending(collection, index, operation):
    state = sample(busy=True)
    state[collection][index]['operation'] = operation
    return state


class Driver:
    def __init__(self, app=APP, **env):
        self.mine, theirs = socket.socketpair()
        self.process = subprocess.Popen(
            [app + '/LumenSettings', '-GSTheme', THEME, '-GSSuppressAppIcon', 'YES'], stdin=theirs,
            env=dict(os.environ, LUMEN_SESSION_TEST='1', LUMEN_OUT=OUT, LUMEN_DESKTOP='1', **env))
        theirs.close()
        self.mine.settimeout(0.1)
        self.buffer, self.last = b'', []
        self.window = self.xdo('search', '--sync', '--onlyvisible', '--name', '^System Settings$').split()[0]
        self.xdo('windowfocus', self.window, 'sleep', '.4')
        self.resize(900, 1240)

    def xdo(self, *args):
        return subprocess.run(['xdotool', *args], check=True, capture_output=True, text=True).stdout.strip()

    def resize(self, width, height):
        self.xdo('windowmove', self.window, '10', '10', 'windowsize', self.window, str(width), str(height), 'sleep', '.5')

    def push(self, printers, wait=0.4, **kw):
        self.mine.sendall(json.dumps(dict(accounts=0, personal=1, seat=1, manager=0, inputs={}, note='',
                                          printers=printers, **kw)).encode() + b'\n')
        return self.messages(wait)

    def messages(self, wait=0.5):
        found, end = [], time.time() + wait
        while time.time() < end:
            try:
                chunk = self.mine.recv(65536)
            except socket.timeout:
                continue
            assert chunk, 'Settings closed its channel unexpectedly'
            self.buffer += chunk
            while b'\n' in self.buffer:
                line, self.buffer = self.buffer.split(b'\n', 1)
                found.append(json.loads(line))
        return found

    def key(self, *names):
        for name in names:
            self.xdo('key', '--clearmodifiers', name)
            time.sleep(0.15)

    def type(self, text):
        self.xdo('type', '--delay', '30', '--clearmodifiers', text)
        time.sleep(0.2)

    def goto(self, query):
        """Reach a control the way a keyboard user does. Clear the query so every page stays listed."""
        self.key('ctrl+f')
        self.key('ctrl+a')
        self.type(query)
        self.key('Return')
        time.sleep(0.15)

    def press(self, *names):
        """Everything these keys send."""
        self.messages(0.1)
        self.key(*names)
        self.last = self.messages()
        return self.last

    def shot(self, name):
        time.sleep(0.5)
        subprocess.run(['import', '-window', self.window, f'{OUT}/{name}.png'], check=True)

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
                return list(walk(app))
        return []

    def names(self):
        return [node.get_name() for node in self.nodes()]

    def node(self, name):
        for _ in range(20):
            for node in self.nodes():
                if node.get_name() == name:
                    return node
            time.sleep(0.1)
        raise AssertionError(f'{name!r} is not exposed: {self.names()}')

    def focus(self):
        time.sleep(0.25)
        return [node.get_name() for node in self.nodes() if node.get_state_set().contains(Atspi.StateType.FOCUSED)]

    def focused(self, name):
        assert self.focus() == [name], (name, self.focus())

    def menu(self):
        """The names in the open menu, or None when no menu is open."""
        menus = [node for node in self.nodes() if node.get_role() == Atspi.Role.MENU]
        assert len(menus) <= 1, [node.get_name() for node in menus]
        if not menus:
            return None
        items = [menus[0].get_child_at_index(index) for index in range(menus[0].get_child_count())]
        roles = (Atspi.Role.MENU_ITEM, Atspi.Role.CHECK_MENU_ITEM)
        assert all(item.get_role() in roles for item in items), [item.get_role_name() for item in items]
        return [item.get_name() for item in items]

    def enabled(self, name):
        return self.node(name).get_state_set().contains(Atspi.StateType.ENABLED)

    def close(self):
        self.process.terminate()
        self.process.wait(5)


def appearance(mode, accent='4263EB', tint=0):
    Path(os.environ['XDG_RUNTIME_DIR'], 'lumen-appearance').write_text(f'{mode} {accent} {tint}\n')
    time.sleep(0.9)


def page():
    return Path(OUT, 'settings-page').read_text().strip()


def check_page(d):
    assert ['printers.pageActive', True] in d.push(sample(), page=18)
    assert page() == 'Printers'
    d.shot('printers-light')
    assert not [m for m in d.push(sample()) if m[0] == 'printers.pageActive'], 'entered twice'
    names = d.names()
    for expected in (
            'Default printer, Office Laser',
            'Office Laser, Default, Ready, Brother HL-L2350DW · Hallway · Network, Black 62%',
            'Studio Inkjet, Needs attention · Out of paper, EPSON ET-2800 Series · Network, '
            'Black 80%, Cyan 45%, Magenta 12% · Low, Yellow 70%',
            'Print Test Page on Office Laser', 'More actions for Office Laser', 'Resume Label Printer',
            'Cancel Quarterly report.pdf on Studio Inkjet', 'Cancel Boarding pass.pdf on Studio Inkjet',
            'Add Kitchen Inkjet', 'Add printer by address', 'Add by address', 'Advanced…'):
        assert expected in names, (expected, names)
    assert 'Add Old Plotter' not in names
    print('page, page-active message and accessible names')


def check_search(d):
    d.key('ctrl+f')
    d.type('printer')
    assert page() == 'Printers'
    d.shot('printers-search')
    d.key('Escape')
    for query, target in (
            ('default printer', 'Default printer, Office Laser'), ('manage printers', 'Print Test Page on Office Laser'),
            ('print queue', 'Cancel Quarterly report.pdf on Studio Inkjet'), ('search for printers', 'Search for Printers'),
            ('add printer by address', 'Add by address')):
        d.goto(query)
        assert page() == 'Printers', query
        d.focused(target)
    for query in ('ink', 'airprint', 'test page', 'pause'):
        d.key('ctrl+f', 'ctrl+a')
        d.type(query)
        assert page() == 'Printers', query
    # Leaving and returning, including through an empty result.
    d.key('ctrl+a')
    sent = []
    for query in ('bluetooth', 'printers', 'zzzz'):
        d.key('ctrl+a')
        d.type(query)
        sent += [m for m in d.messages(0.3) if m[0] == 'printers.pageActive']
    active = [m[1] for m in sent]
    assert active and active[-1] == 0 and all(a != b for a, b in zip(active, active[1:])), sent
    d.key('Escape')
    assert ['printers.pageActive', True] in d.push(sample(), page=18)
    print('search, destinations and page-active transitions')


def check_default(d):
    d.goto('default printer')
    assert d.press('space', 'Down', 'Return') == [['printers.default', 'Studio_Inkjet']]
    d.push(pending('printers', 1, 'default'))
    assert not d.enabled('Default printer, Studio Inkjet')
    d.push(sample(default='Studio_Inkjet'))
    d.focused('Default printer, Studio Inkjet')
    none = sample(default='')
    none['printers'][0]['default'] = False
    d.push(none)
    d.focused('Default printer, None')
    d.shot('printers-no-default')
    assert d.press('space', 'Return') == []
    assert d.press('space', 'Down', 'Return') == [['printers.default', 'Office_Laser']]
    d.push(sample())

    # The same choice through assistive technology.
    def checked():
        return [node.get_name() for node in d.nodes() if node.get_state_set().contains(Atspi.StateType.CHECKED)
                and node.get_role() == Atspi.Role.CHECK_MENU_ITEM]

    assert d.menu() is None
    assert Atspi.Action.do_action(d.node('Default printer, Office Laser'), 0)
    d.focused('Office Laser')
    assert d.menu() == ['Office Laser', 'Studio Inkjet', 'Label Printer'] and checked() == ['Office Laser']
    d.key('Down')
    d.focused('Studio Inkjet')
    d.messages(0.1)
    # The same titles name rows elsewhere on the page, so take the item from the menu.
    menu = next(node for node in d.nodes() if node.get_role() == Atspi.Role.MENU)
    assert Atspi.Action.do_action(menu.get_child_at_index(1), 0)
    d.last = d.messages()
    assert d.last == [['printers.default', 'Studio_Inkjet']]
    d.push(sample(default='Studio_Inkjet'))
    assert d.menu() is None
    d.focused('Default printer, Studio Inkjet')
    d.push(none)
    d.key('space')
    assert d.menu() == ['None', 'Office Laser', 'Studio Inkjet', 'Label Printer'] and checked() == ['None']
    d.key('Escape')
    assert d.menu() is None
    d.focused('Default printer, None')
    d.push(sample())
    print('default printer')


def check_actions(d):
    d.goto('manage printers')
    assert d.press('Return') == [['printers.test', 'Office_Laser']]
    assert d.press('Tab', 'space') == []
    d.focused('Pause')
    assert d.menu() == ['Pause', 'Remove…']
    d.shot('printers-menu')
    assert d.press('Down') == []
    d.focused('Remove…')
    assert d.press('Escape') == []
    d.focused('More actions for Office Laser')
    # An update that lands while the menu is open waits for it to close.
    d.key('space')
    d.push(sample(printers=[]))
    assert d.press('Return') == [['printers.pause', 'Office_Laser']]
    assert not any(name and name.startswith('Office Laser, ') for name in d.names())
    d.push(sample())

    d.goto('manage printers')
    assert d.press('Tab', 'Tab', 'Tab', 'Tab', 'space') == [['printers.resume', 'Label_Printer']]
    d.focused('Resume Label Printer')
    assert d.press('F4', 'Return') == [['printers.test', 'Label_Printer']]

    # Cancel is the default. Neither it nor Escape removes anything.
    d.focused('More actions for Label Printer')
    assert d.press('space', 'Down', 'Return') == []
    d.shot('printers-remove')
    assert d.press('Escape') == []
    assert d.press('space', 'Down', 'Return', 'Return') == []
    assert d.press('space', 'Down', 'Return', 'Tab', 'space') == [['printers.remove', 'Label_Printer']]
    time.sleep(0.4)
    d.push(pending('printers', 2, 'remove'))
    assert d.press('space') == [], 'a pending printer accepted a second command'
    d.push(sample())
    print('split button, menu, removal')


def check_pointer(d):
    """The same commands by pointer, aimed through each control's reported position."""
    def click(name):
        d.messages(0.1)
        box = d.node(name).get_extents(Atspi.CoordType.SCREEN)
        assert box.width > 0 and box.height > 0, (name, box.x, box.y, box.width, box.height)
        d.xdo('mousemove', str(box.x + box.width // 2), str(box.y + box.height // 2),
              'sleep', '.3', 'click', '1')
        d.last = d.messages()
        return d.last

    d.push(sample())
    # With no window manager, the first clicks only activate the app and its window.
    for _ in range(2):
        click('Add printers and manage print queues')
    assert click('Print Test Page on Office Laser') == [['printers.test', 'Office_Laser']]
    assert click('Resume Label Printer') == [['printers.resume', 'Label_Printer']]
    assert click('Cancel Quarterly report.pdf on Studio Inkjet') == [['printers.job.cancel', 41]]
    assert click('Add Kitchen Inkjet') == [['printers.add', 'n1']]
    more = 'More actions for Office Laser'
    assert d.menu() is None
    assert click(more) == []
    assert d.menu() == ['Pause', 'Remove…'] and d.enabled('Pause') and d.enabled('Remove…')
    assert click('Pause') == [['printers.pause', 'Office_Laser']]
    assert d.menu() is None, 'a closed menu is still exposed'
    assert click('More actions for Label Printer') == []
    assert d.menu() == ['Print Test Page', 'Remove…']
    assert Atspi.Action.do_action(d.node('Print Test Page'), 0)
    d.last = d.messages()
    assert d.last == [['printers.test', 'Label_Printer']]
    assert d.menu() is None
    assert click(more) == []
    assert click('Remove…') == []
    assert click('Cancel') == [], 'Cancel in the review sheet removed the printer'
    assert 'Remove printer?' not in d.names()
    assert click('Search for Printers') == [['printers.search', True]]
    assert click('Advanced…') == [['printers.advanced', None]]
    d.xdo('mousemove', '5', '5')
    print('pointer')


def check_pending(d):
    d.push(pending('printers', 0, 'test'), wait=0.9)
    assert not d.enabled('Print Test Page on Office Laser') and not d.enabled('More actions for Office Laser')
    assert d.enabled('Print Test Page on Studio Inkjet')
    assert any(name and name.startswith('Office Laser, Default, Ready, printing a test page') for name in d.names())
    d.push(pending('jobs', 0, 'cancel'), wait=0.9)
    assert not d.enabled('Cancel Quarterly report.pdf on Studio Inkjet')
    assert d.enabled('Cancel Boarding pass.pdf on Studio Inkjet')
    state = pending('nearby', 0, 'add')
    state['printers'][0]['operation'] = 'test'
    state['jobs'][0]['operation'] = 'cancel'
    d.push(state, wait=0.9)
    assert not d.enabled('Add Kitchen Inkjet')
    d.shot('printers-pending')
    d.push(sample())
    print('pending rows')


def check_queue_and_add(d):
    d.goto('print queue')
    assert d.press('Tab', 'space') == [['printers.job.cancel', 42]]
    others = sample()
    others['jobs'] = [job(43, 'Poster.pdf', mine=False, owner='alex', canCancel=False)]
    d.push(others)
    assert 'Poster.pdf, Waiting, Studio Inkjet · alex' in d.names()
    assert not any(name and name.startswith('Cancel ') for name in d.names())
    d.push(sample())

    d.goto('search for printers')
    assert d.press('space') == [['printers.search', True]]
    d.push(sample(searching=True, nearby=[]), wait=0.9)
    d.shot('printers-searching')
    d.focused('Stop Searching')
    assert d.press('space') == [['printers.search', False]]
    d.push(sample())
    assert d.press('Tab', 'space') == [['printers.add', 'n1']]
    print('queue, search and add')


def check_address(d):
    d.goto('add printer by address')
    assert d.press('Return') == [], 'an empty address was sent'
    d.shot('printers-address-empty')
    d.type('printr.local')
    # A state update must keep the text and the caret.
    d.key(*['Left'] * 7)
    d.push(sample(searching=True))
    d.type('e')
    assert d.press('Return') == [['printers.addAddress', 'printer.local']]
    d.push(sample(busy=True))
    d.push(sample(error='Could not reach that printer. Check the address and try again.'))
    d.shot('printers-address-error')
    assert 'Could not reach that printer. Check the address and try again.' in d.names()
    d.focused('Add by address')
    assert d.press('Return') == [['printers.addAddress', 'printer.local']], 'the address was not kept'
    # Leaving the field is not a submission. The button sends the same text.
    assert d.press('Tab') == []
    d.focused('Add printer by address')
    assert d.press('space') == [['printers.addAddress', 'printer.local']]
    d.push(sample(busy=True))
    added = sample()
    added['printers'].append(printer('printer_local', 'Printer'))
    d.push(added)
    d.goto('add printer by address')
    assert not any(m[0] == 'printers.addAddress' for m in d.press('Return')), 'the address was not cleared'
    # Also clears while the field still owns the caret, and takes new text there.
    d.push(sample())
    d.type('10.0.0.7')
    assert d.press('Return') == [['printers.addAddress', '10.0.0.7']]
    d.push(sample(busy=True))
    d.push(added)
    d.focused('Add by address')
    d.type('ipp')
    assert d.press('Return') == [['printers.addAddress', 'ipp']]
    # Navigating away keeps the unsent text.
    d.push(sample())
    d.goto('bluetooth')
    d.goto('add printer by address')
    assert d.press('Return') == [['printers.addAddress', 'ipp']]
    d.key('ctrl+a', 'BackSpace')
    print('address')


def check_advanced(d):
    d.goto('add printer by address')
    assert d.press('Tab', 'Tab', 'space') == [['printers.advanced', None]]
    d.push(sample(canAdvanced=False))
    assert not d.enabled('Advanced…')
    print('advanced')


def check_edges(d):
    odd = sample(jobs=[], nearby=[], default='HP.Color.LaserJet.MFP')
    odd['printers'] = [
        printer('HP.Color.LaserJet.MFP', 'HP Color LaserJet Pro MFP M479fdw in the second floor east wing copy room by the kitchen',
                model='HP Color LaserJet Pro MFP M479fdw with a very long model description', location='Second floor east wing copy room',
                default=True, state='attention', severity='error', status='Needs attention',
                detail='The paper is jammed behind the rear door. Open the door, remove the sheet and close it again.',
                supplies=[supply('White', 90, '#FFFFFF'), supply('Dark gray', 55, '#171A21'), supply('Gloss enhancer', 3, '#CCCCCC', True),
                          supply('Unknown', 40, 'none'), supply('Empty', 0, '#00FFFF', True), supply('Full', 100, '#00FFFF')]),
        printer('a.b.', 'Short', state='paused', status='Paused')]
    d.push(odd)
    d.goto('manage printers')
    assert d.press('Return') == [['printers.test', 'HP.Color.LaserJet.MFP']]
    assert d.press('Tab', 'Tab', 'Return') == [['printers.resume', 'a.b.']]
    d.shot('printers-long-light')
    appearance('dark')
    d.shot('printers-long-dark')
    d.resize(320, 1240)
    d.shot('printers-long-320')
    d.resize(900, 1240)
    appearance('light')
    d.push(sample(printers=[], jobs=[], nearby=[], default=''))
    assert not any(name and name.startswith('Default printer') for name in d.names())
    d.shot('printers-empty')
    d.push(sample(printers=[], jobs=[], nearby=[], default='', loading=True, busy=True))
    names = d.names()
    assert 'Looking for your printers…' in names and 'Print Queue' not in names, names
    assert not any(name and name.startswith('No printers yet') for name in names), names
    d.shot('printers-loading')
    d.push(sample(error='The printer did not answer.'))
    d.shot('printers-error')
    print('long names, dotted ids, supplies and empty states')


def check_unavailable(d):
    for reason, words in (('preview', 'Use the host computer to manage printers.'),
                          ('missing', 'Printing support is not installed. Install the cups and python3-cups packages to add printers.'),
                          ('stopped', 'The print service is not running.')):
        d.push(dict(available=False, reason=reason))
        names = d.names()
        assert words in names and ('Try Again' in names) == (reason == 'stopped'), (reason, names)
        assert 'Advanced…' not in names and 'Print Queue' not in names
        d.shot(f'printers-{reason}')
    d.goto('printers')
    d.focused('Try Again')
    assert d.press('space') == [['printers.refresh', None]]
    print('unavailable states')


def check_scroll(d):
    """A card's own buttons scroll into view, and updates leave the page where it is."""
    d.resize(900, 420)
    d.push(sample())
    d.goto('print queue')
    d.shot('printers-scrolled')
    before = Path(OUT, 'printers-scrolled.png').read_bytes()
    d.push(sample())
    d.shot('printers-scrolled-after')
    same = subprocess.run(['compare', '-metric', 'AE', f'{OUT}/printers-scrolled.png', f'{OUT}/printers-scrolled-after.png', 'null:'],
                          capture_output=True, text=True).stderr.split()[0]
    assert before and float(same) == 0, f'{same} pixels moved'
    d.focused('Cancel Quarterly report.pdf on Studio Inkjet')
    Path(OUT, 'printers-scrolled-after.png').unlink()
    d.resize(900, 1240)
    print('scroll position')


def check_sizes(d):
    appearance('dark')
    d.push(sample(), page=18)
    d.shot('printers-dark')
    d.resize(320, 1290)
    d.shot('printers-dark-320')
    appearance('light')
    d.shot('printers-320')
    d.push(pending('printers', 0, 'pause'), wait=0.9)
    d.shot('printers-320-pending')
    d.push(sample(), font_size=22)
    d.shot('printers-320-large-text')
    d.resize(900, 1290)
    d.shot('printers-large-text')
    d.push(sample())
    # A tinted appearance with another accent repaints the page and keeps it legible.
    d.shot('printers-plain')
    for mode in ('light', 'dark'):
        appearance(mode, 'D6336C', 1)
        d.shot(f'printers-tinted-{mode}')
    changed = subprocess.run(['compare', '-metric', 'AE', f'{OUT}/printers-plain.png', f'{OUT}/printers-tinted-light.png', 'null:'],
                             capture_output=True, text=True).stderr.split()[0]
    assert float(changed) > 0, 'the tint and accent did not reach the page'
    Path(OUT, 'printers-plain.png').unlink()
    appearance('light')
    print('Dark, 320 units, large text and tint')


if __name__ == '__main__':
    appearance('light')
    d = Driver()
    try:
        for check in (check_page, check_search, check_default, check_actions, check_pointer, check_pending, check_queue_and_add,
                      check_address, check_advanced, check_edges, check_unavailable, check_scroll, check_sizes):
            check(d)
    except AssertionError:
        print('last messages:', d.last)
        d.shot('failure')
        raise
    finally:
        d.close()
    d = Driver(APP.replace('/LumenSettings.app', '/rtl/LumenSettings.app'), LUMEN_REDUCED_MOTION='YES')
    try:
        d.push(sample(), page=18)
        d.shot('printers-rtl')
        d.goto('manage printers')
        d.key('Left')
        d.focused('More actions for Office Laser')
        d.push(pending('printers', 0, 'test'), wait=0.9)
        d.resize(320, 1290)
        d.shot('printers-rtl-320-pending')
        # Under reduced motion the indicator is a still mark.
        d.shot('printers-rtl-still')
        same = subprocess.run(['compare', '-metric', 'AE', f'{OUT}/printers-rtl-320-pending.png', f'{OUT}/printers-rtl-still.png', 'null:'],
                              capture_output=True, text=True).stderr.split()[0]
        assert float(same) == 0, f'{same} pixels moved under reduced motion'
        Path(OUT, 'printers-rtl-still.png').unlink()
        print('right to left and reduced motion')
    finally:
        d.close()
    print('Verified System Settings -> Printers')
