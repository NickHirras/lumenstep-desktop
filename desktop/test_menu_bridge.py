# SPDX-License-Identifier: GPL-2.0-or-later
"""Read an app's menu as the panel and Actions do, while its commands change with no event. Run by desktop/menu-bridge-test."""
import json
import os
from pathlib import Path
import struct
import subprocess
import sys
import time
from types import SimpleNamespace
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
if __name__ != '__main__':
    raise unittest.SkipTest('a scripted session, run by desktop/menu-bridge-test')
import testenv
testenv.isolate(integration=True)

from gi.repository import Gio, GLib

import actions_broker
from native_panel import Menu
from registrar import LUMEN

APP_ID = 'org.lumenstep.bridge'
STATE = Path('/tmp/bridge')
SNAPSHOT = Path(os.environ['XDG_RUNTIME_DIR'], 'lumen-active')
APP = ['/tmp/menu-bridge-app', '-GSTheme', '/work/build/Lumen.theme', '-GSBackend', 'libgnustep-wayland',
       '-GSSuppressAppIcon', 'YES', '-NSInterfaceStyleDefault', 'NSWindows95InterfaceStyle',
       '-NSMenuInterfaceStyle', 'NSWindows95InterfaceStyle']


def turn(seconds, ready=lambda: False):
    """Turn the loop the readers answer on. True when `ready` came to be."""
    end, context = time.monotonic() + seconds, GLib.MainContext.default()
    while time.monotonic() < end:
        if not context.iteration(False):
            time.sleep(.005)
        if ready():
            return True
    return False


def looks():
    """How often the app validated an item, and how often it filled the menu that refills itself."""
    return struct.unpack('<2Q', (STATE / 'counts').read_bytes())


def active():
    fields = SNAPSHOT.read_bytes().decode().split('\0') if SNAPSHOT.exists() else []
    return fields if len(fields) > 4 and fields[2] == 'DBusMenu' else None


def mark(name, on=True):
    (STATE / name).touch() if on else (STATE / name).unlink()


class Bridge(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        STATE.mkdir()
        cls.app = subprocess.Popen(APP, env=dict(os.environ, LUMEN_APP_ID=APP_ID))
        cls.addClassCleanup(cls.app.kill)
        assert turn(15, active), ('No menu for the panel', cls.app.poll(), active(),
            subprocess.run(['wlrctl', 'toplevel', 'list'], capture_output=True))
        cls.surface, _, _, cls.name, cls.path = active()[:5]
        assert cls.path == LUMEN
        cls.bus = Gio.bus_get_sync(Gio.BusType.SESSION)

    def setUp(self):
        for name in ('ended', 'paused', 'collected', 'toggled', 'shared', 'intercept', 'fallback', 'sheet'):
            (STATE / name).unlink(missing_ok=True)
        self.global_menu = SimpleNamespace(bus=self.bus)
        self.menu = Menu(self, 'app')
        self.menu.dbus(self.name, self.path)
        self.addCleanup(self.menu.stop)
        self.assertTrue(turn(5, lambda: self.top()))
        turn(2)

    def changed(self, *_):
        self.menu.cache = None

    def top(self):
        return next((r for r in self.menu.rows() if r['title'] in ('Job', 'Work')), None)

    def command(self, *titles):
        return next(r for r in self.top()['children'] if r.get('title') in titles)

    def assertRests(self, seconds, what):
        before = looks()
        turn(seconds)
        self.assertEqual(looks(), before, what)

    def layout(self):
        """Every item as GetLayout answers it, by its title."""
        found, tree = {}, self.bus.call_sync(
            self.name, self.path, 'com.canonical.dbusmenu', 'GetLayout', GLib.Variant('(iias)', (0, -1, [])),
            None, Gio.DBusCallFlags.NONE, 3000, None).unpack()[1]
        look = [tree]
        while look:
            _, properties, children = look.pop()
            found[properties.get('label')] = properties
            look += children
        return found

    def test_an_idle_app_does_not_look_at_its_menu(self):
        self.assertRests(11, 'in front')
        subprocess.run(['wlrctl', 'toplevel', 'minimize', 'state:active'], check=True)
        turn(1)
        self.assertRests(6, 'minimized')
        subprocess.run(['wlrctl', 'toplevel', 'focus', 'title:Bridge'], check=True)
        self.assertTrue(turn(3, active))

    def test_a_menu_is_right_when_it_opens_and_while_it_is_open(self):
        self.assertTrue(self.command('Collect')['disabled'])
        mark('ended')
        mark('paused')
        self.assertRests(2, 'the change came with no event')
        key = self.top()['id']
        self.menu.dispatch(key, 'opened')
        self.assertTrue(turn(.8, lambda: not self.command('Collect')['disabled']))
        self.assertEqual(self.command('Pause', 'Resume')['title'], 'Resume')
        self.assertTrue(self.command('Resume')['checked'])
        # Still open. The panel asks again each second.
        mark('ended', False)
        mark('paused', False)
        self.assertTrue(turn(2, lambda: self.command('Collect')['disabled']))
        self.assertTrue(turn(.5, lambda: self.command('Pause', 'Resume')['title'] == 'Pause'))
        self.menu.dispatch(key, 'closed')
        turn(1)
        self.assertRests(3, 'the menu closed')

    def test_actions_offers_what_can_be_done_now(self):
        mark('ended')
        turn(1)
        session = actions_broker.AppMenuSession(
            self, (self.surface, 'Bridge', 'DBusMenu', self.name, self.path), 1, lambda: None)
        self.addCleanup(session.stop)

        def collect():
            return next((c['enabled'] for c in session.commands() if c['label'] == 'Collect'), None)
        self.assertTrue(turn(2, lambda: collect() is not None))
        self.assertTrue(collect(), 'the first list')
        mark('ended', False)
        self.assertTrue(turn(2, lambda: collect() is False), 'while it shows')
        session.stop()
        turn(1)
        self.assertRests(3, 'Actions closed')

    def test_a_program_that_reads_the_tree_gets_it_as_it_is(self):
        for ended in (True, False):
            mark('ended', ended)
            mark('paused', ended)
            turn(1.2)
            found = self.layout()
            self.assertEqual(found['Collect'].get('enabled', True), ended)
            self.assertIn('Resume' if ended else 'Pause', found)

    def test_running_app_updates_and_removes_desktop_shortcut(self):
        path = SNAPSHOT.parent / 'input-config' / 'shortcuts.json'
        path.parent.mkdir(exist_ok=True)
        self.addCleanup(path.unlink, missing_ok=True)
        for keys, expected in [(['Super+Shift+M'], [['Super', 'Shift', 'm']]), ([], None)]:
            path.write_text(json.dumps({'actions': keys}))
            self.assertEqual(self.layout()['Actions…'].get('shortcut'), expected)

    def bindings(self, changes, app_id=APP_ID):
        path = SNAPSHOT.parent / 'input-config' / 'shortcuts.json'
        path.parent.mkdir(exist_ok=True)
        self.addCleanup(path.unlink, missing_ok=True)
        temp = path.with_suffix('.tmp')
        temp.write_text(json.dumps({'applications': {app_id: changes}}))
        temp.replace(path)

    def press(self, key, *modifiers):
        args = ['wtype']
        for mod in modifiers:
            args.extend(('-M', mod))
        args.extend(('-k', key))
        for mod in reversed(modifiers):
            args.extend(('-m', mod))
        subprocess.run(args, check=True)
        turn(.18)

    def test_only_stable_commands_offer_app_shortcuts(self):
        found = self.layout()
        for title, command, default in [('Collect', 'collect:', 'Ctrl+J'), ('Pause', 'pause:', ''),
                                         ('Stable', 'jobs.start', '')]:
            self.assertEqual(found[title].get('x-lumen-app'), APP_ID, found[title])
            self.assertEqual(found[title]['x-lumen-command'], command)
            self.assertEqual(found[title]['x-lumen-default'], default)
        for title in ('About', 'Command 0', 'Device', 'Tagged', 'Represented', 'Actions…',
                      'Unavailable', 'Invalid', 'Duplicate A', 'Duplicate B'):
            self.assertFalse(any(k.startswith('x-lumen-') for k in found[title]), title)

    def test_live_shortcuts_replace_disable_and_restore(self):
        self.bindings({'collect:': ['Ctrl+Alt+G', 'Alt+Shift+7']})
        row = self.layout()['Collect']
        self.assertEqual(row['shortcut'], [['Control', 'Alt', 'g']])
        self.assertEqual(row['x-lumen-alternate'], 'Alt+Shift+7')
        self.assertEqual(row['x-lumen-default'], 'Ctrl+J')
        mark('intercept')
        self.press('g', 'ctrl', 'alt')
        mark('ended')
        self.press('j', 'ctrl')
        self.assertFalse((STATE / 'collected').exists())
        self.press('g', 'ctrl', 'alt')
        self.assertEqual((STATE / 'collected').read_bytes(), b'x')
        self.press('7', 'alt', 'shift')
        self.assertEqual((STATE / 'collected').read_bytes(), b'xx')
        self.bindings({'collect:': []})
        self.press('j', 'ctrl')
        row = self.layout()['Collect']
        self.assertNotIn('shortcut', row)
        self.assertNotIn('x-lumen-alternate', row)
        self.assertEqual(row['x-lumen-default'], 'Ctrl+J')
        self.assertFalse((STATE / 'fallback').exists())
        self.assertTrue(turn(2, lambda: 'shortcut' not in self.command('Collect') and
                              not self.command('Collect')['disabled']))
        self.menu.dispatch(self.command('Collect')['id'], 'clicked')
        self.assertTrue(turn(2, lambda: (STATE / 'collected').read_bytes() == b'xxx'))
        mark('intercept', False)
        self.press('g', 'ctrl', 'alt')
        self.assertEqual((STATE / 'collected').read_bytes(), b'xxx')
        self.bindings({'collect:': []}, 'org.lumenstep.other')
        self.press('j', 'ctrl')
        self.assertEqual((STATE / 'collected').read_bytes(), b'xxxx')
        self.assertEqual(self.layout()['Collect']['shortcut'], [['Control', 'j']])

    def test_new_shortcut_follows_identity_and_respects_sheet(self):
        self.bindings({'pause:': ['Ctrl+Shift+P'], 'jobs.start': ['Alt+G']})
        self.press('p', 'ctrl', 'shift')
        self.assertEqual((STATE / 'toggled').read_bytes(), b'x')
        mark('paused')
        mark('sheet')
        turn(.5)
        self.press('p', 'ctrl', 'shift')
        self.assertEqual((STATE / 'toggled').read_bytes(), b'x')
        mark('sheet', False)
        turn(.5)
        self.press('p', 'ctrl', 'shift')
        self.assertEqual((STATE / 'toggled').read_bytes(), b'xx')
        appearance = SNAPSHOT.parent / 'lumen-appearance'
        self.addCleanup(appearance.unlink, missing_ok=True)
        appearance.write_text('dark 4263eb 0\n')
        turn(.6)
        self.press('g', 'alt')
        self.assertEqual((STATE / 'shared').read_bytes(), b'x')
        row = self.layout()['Resume']
        self.assertEqual(row['shortcut'], [['Control', 'Shift', 'p']])
        self.assertEqual(row['x-lumen-default'], '')
        self.bindings({})
        self.assertNotIn('shortcut', self.layout()['Resume'])
        turn(1)
        self.assertRests(2, 'after rebinding')

    def test_reassignment_and_unusable_bindings_never_invoke_the_wrong_item(self):
        mark('ended')
        mark('intercept')
        self.bindings({'collect:': [], 'pause:': ['Ctrl+J']})
        self.press('j', 'ctrl')
        self.assertEqual((STATE / 'toggled').read_bytes(), b'x')
        self.assertFalse((STATE / 'collected').exists())
        for invalid in ('other:', 'tagged:', 'represented:', 'jobs.duplicate', 'missing:'):
            self.bindings({invalid: ['Ctrl+J']})
            self.press('j', 'ctrl')
        self.bindings({'collect:': ['Ctrl+K'], 'pause:': ['Ctrl+K']})
        self.press('k', 'ctrl')
        for name in ('fallback', 'tagged', 'represented', 'shared', 'collected'):
            self.assertFalse((STATE / name).exists(), name)
        self.assertEqual((STATE / 'toggled').read_bytes(), b'x')
        for bad in (['Super+A'], ['Shift+P'], [42], 'Ctrl+G', ['Alt+M', 'Ctrl+K', 'Ctrl+L']):
            self.bindings({'collect:': bad})
            self.assertEqual(self.layout()['Collect']['shortcut'], [['Control', 'j']])

    def test_a_shortcut_works_as_soon_as_its_command_does(self):
        subprocess.run(['wtype', '-M', 'ctrl', '-k', 'j', '-m', 'ctrl'], check=True)
        turn(1)
        self.assertFalse((STATE / 'collected').exists())
        mark('ended')
        turn(1)
        subprocess.run(['wtype', '-M', 'ctrl', '-k', 'j', '-m', 'ctrl'], check=True)
        self.assertTrue(turn(2, (STATE / 'collected').exists))

    def test_a_title_in_the_panel_follows_at_once(self):
        self.assertEqual(self.top()['title'], 'Job')
        mark('renamed')
        self.assertTrue(turn(1, lambda: self.top()['title'] == 'Work'))

    def test_only_bare_f10_requests_the_focused_menu(self):
        request = Path('/out/focus-app-menu')
        request.unlink(missing_ok=True)
        self.addCleanup(request.unlink, missing_ok=True)
        for modifier in ('shift', 'ctrl', 'alt'):
            subprocess.run(['wtype', '-M', modifier, '-k', 'F10', '-m', modifier], check=True)
            self.assertFalse(turn(.25, request.exists), modifier)
        subprocess.run(['wtype', '-k', 'F10'], check=True)
        self.assertTrue(turn(2, request.exists))
        self.assertEqual(request.read_text(), self.surface)


if __name__ == '__main__':
    if unittest.main(exit=False, verbosity=2).result.wasSuccessful():
        Path('/out/passed').write_text('passed\n')
