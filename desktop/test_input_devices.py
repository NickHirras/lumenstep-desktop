# SPDX-License-Identifier: GPL-2.0-or-later
import json
import sys
import tempfile
import unittest
from pathlib import Path
import xml.etree.ElementTree as ET
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate()

from input_devices import (DEFAULT_KEYS, RESERVED, SHORTCUT_CHOICES, WINDOW_ACTIONS, binding_name,
                           DEFAULTS, Profile, set_dark, system_layout, valid_shortcuts)

ROOT = Path(__file__).resolve().parent.parent


class InputTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name)
        self.profile = Profile(self.home/'first', self.home)
        self.profile.start()

    @patch.dict('os.environ', {'LABWC_PID': '0'})
    def test_login(self):
        p = self.profile
        p.change('layout', 1)
        p.change('second', 2)
        p.change('compose', 1)
        p.change('pad.scrollMethod', 1)
        p.change('pad.sendEventsMode', 1)
        p.change('pad.clickMethod', 1)
        p.change('mouse.speed', 0)
        p.change('stick.speed', 100)
        self.assertFalse((p.config/'environment').read_text().strip())
        other = Profile(self.home/'next', self.home)
        other.start()
        env = (other.config/'environment').read_text()
        self.assertIn('XKB_DEFAULT_LAYOUT=us,gb',env)
        self.assertIn('grp:win_space_toggle,compose:menu',env)
        tree = ET.parse(other.config/'rc.xml')
        self.assertIsNotNone(tree.find('.//keybind[@key="W-l"]'))
        self.assertIsNotNone(tree.find('.//keybind[@key="C-S-Escape"]'))
        for key in ('XF86AudioRaiseVolume', 'XF86AudioLowerVolume', 'XF86AudioMute',
                    'XF86AudioMicMute', 'XF86MonBrightnessUp', 'XF86MonBrightnessDown',
                    'XF86KbdBrightnessUp', 'XF86KbdBrightnessDown', 'XF86KbdLightOnOff',
                    'XF86AudioPlay', 'XF86AudioNext', 'XF86AudioPrev', 'XF86Display',
                    'XF86PowerOff'):
            self.assertIsNotNone(tree.find(f'.//keybind[@key="{key}"]'), f'Missing keybind for {key}')
        for cat, name, expected in [('non-touch','pointerSpeed','-1.00'),
                                    ('pointing-stick','pointerSpeed','1.00'),
                                    ('touchpad','scrollMethod','edge'),
                                    ('touchpad','clickMethod','buttonAreas'),
                                    ('touchpad','sendEventsMode','disabledOnExternalMouse')]:
            self.assertEqual(tree.findtext(f'.//device[@category="{cat}"]/{name}'),expected)

    def test_system_default_is_the_computers_layout(self):
        system = self.home/'keyboard'
        def environment(name, text=None):
            if text is None:
                system.unlink(missing_ok=True)
            else:
                system.write_text(text)
            profile = Profile(self.home/name, self.home, system)
            profile.start()
            return (profile.config/'environment').read_text().split()
        german = 'XKBMODEL="pc105"\nXKBLAYOUT="de"\nXKBVARIANT="nodeadkeys"\nXKBOPTIONS=""\n'
        self.assertEqual(environment('german', german),
                         ['XKB_DEFAULT_LAYOUT=de', 'XKB_DEFAULT_VARIANT=nodeadkeys'])
        self.assertEqual(environment('plain', 'XKBLAYOUT="fr"\nXKBVARIANT=""\n'),
                         ['XKB_DEFAULT_LAYOUT=fr', 'XKB_DEFAULT_VARIANT='])
        # Nothing usable leaves the compositor's own default, and shell is never run.
        self.assertEqual(environment('none'), [])
        self.assertEqual(environment('empty', 'XKBLAYOUT=""\n'), [])
        self.assertEqual(environment('shell', 'XKBLAYOUT="$(touch %s)"\nXKBVARIANT="x"\n' % (self.home/'ran')), [])
        self.assertFalse((self.home/'ran').exists())
        self.assertEqual(system_layout(self.home), ('', ''))
        # A layout the account chose wins, and brings no variant with it.
        system.write_text(german)
        with patch.dict('os.environ', {'LABWC_PID': '0'}):
            self.profile.change('layout', 1)
            self.profile.change('compose', 1)
        chosen = Profile(self.home/'chosen', self.home, system)
        chosen.start()
        self.assertEqual((chosen.config/'environment').read_text().split(),
                         ['XKB_DEFAULT_LAYOUT=us', 'XKB_DEFAULT_VARIANT=', 'XKB_DEFAULT_OPTIONS=compose:menu'])
        # Compose alone keeps the computer's layout.
        (self.home/'.config/lumenstep-input.json').write_text('{"compose": "compose:menu"}')
        compose = Profile(self.home/'compose', self.home, system)
        compose.start()
        self.assertEqual((compose.config/'environment').read_text().split(),
                         ['XKB_DEFAULT_LAYOUT=de', 'XKB_DEFAULT_VARIANT=nodeadkeys', 'XKB_DEFAULT_OPTIONS=compose:menu'])

    @patch('input_devices.reload_compositor')
    def test_scrolling_is_natural_until_chosen(self, reload):
        def scroll(config=None):
            tree = ET.parse((config or self.profile.config)/'rc.xml')
            return [tree.findtext(f'.//device[@category="{category}"]/naturalScroll')
                    for category in ('touchpad', 'non-touch', 'pointing-stick')]
        # An account that never chose follows the default. A pointing stick has no such choice.
        self.assertEqual(self.profile.values, {})
        self.assertEqual(scroll(), ['yes', 'yes', None])
        snapshot = self.profile.snapshot()
        self.assertEqual((snapshot['pad.naturalScroll'], snapshot['mouse.naturalScroll']), (1, 1))
        self.profile.change('mouse.speed', 70)
        self.assertEqual(scroll(), ['yes', 'yes', None])
        # Each device keeps its own choice, now and at the next login.
        self.profile.change('pad.naturalScroll', 0)
        self.assertEqual(scroll(), ['no', 'yes', None])
        self.profile.change('mouse.naturalScroll', 0)
        self.profile.change('pad.naturalScroll', 1)
        self.assertEqual(scroll(), ['yes', 'no', None])
        later = Profile(self.home/'next', self.home)
        later.start()
        self.assertEqual(scroll(later.config), ['yes', 'no', None])
        snapshot = later.snapshot()
        self.assertEqual((snapshot['pad.naturalScroll'], snapshot['mouse.naturalScroll']), (1, 0))

    @patch('input_devices.reload_compositor')
    def test_touchpad_navigation_runtime(self, reload):
        runtime = self.profile.config.parent / 'lumen-touch-settings.json'
        def touch():
            return json.loads(runtime.read_text())

        defaults = {'longPress': True, 'swipeNavigation': True, 'padNatural': True, 'padTwoFinger': True}
        self.assertEqual(touch(), defaults)
        self.assertTrue(all(type(value) is bool for value in touch().values()))
        self.assertEqual(self.profile.snapshot()['pad.navigation'], 1)
        self.profile.change('pad.navigation', 0)
        reload.assert_not_called()
        self.assertEqual(touch(), dict(defaults, swipeNavigation=False))
        self.profile.change('pad.naturalScroll', 0)
        self.profile.change('pad.scrollMethod', 1)
        choices = dict(defaults, swipeNavigation=False, padNatural=False, padTwoFinger=False)
        self.assertEqual(touch(), choices)
        later = Profile(self.home/'next', self.home)
        later.start()
        self.assertEqual(later.snapshot()['pad.navigation'], 0)
        self.assertEqual(json.loads((later.config.parent / runtime.name).read_text()), choices)
        self.assertIsNone(ET.parse(later.config / 'rc.xml').find('.//libinput/device/navigation'))

    def test_gestures_are_independent_and_persist_without_libinput_options(self):
        for key in ('pad.swipeDown', 'pad.spreadDesktop', 'pad.workspaces'):
            self.profile.change(key, 0)
        later = Profile(self.home/'next', self.home)
        later.start()
        flags = json.loads((later.config.parent / 'lumen-touch-settings.json').read_text())
        for key in ('pad.swipeDown', 'pad.spreadDesktop', 'pad.workspaces'):
            self.assertFalse(flags[key])
            self.assertEqual(later.snapshot()[key], 0)
        self.assertEqual(later.snapshot()['pad.swipeUp'], 1)
        self.assertEqual(later.snapshot()['pad.pinchApps'], 1)
        self.assertIsNone(ET.parse(later.config / 'rc.xml').find('.//libinput/device/swipeDown'))

    def test_show_desktop_preserves_preexisting_shortcut(self):
        self.profile.path.parent.mkdir(parents=True, exist_ok=True)
        self.profile.path.write_text(json.dumps({'shortcuts': {'menu': ['Ctrl+Super+D']}}))
        later = Profile(self.home/'next', self.home)
        later.start()
        keys = later.snapshot()['shortcuts']
        self.assertEqual(keys['menu'], ['Ctrl+Super+D'])
        self.assertEqual(keys['desktop'], [])
        self.assertTrue(valid_shortcuts(keys))

    def test_screens_before_sign_in_share_the_scroll_direction(self):
        for path in ('login/greeter/rc.xml', 'restore/rc.xml'):
            if not (ROOT/path).is_file():  # Some test containers mount only desktop/.
                continue
            tree = ET.parse(ROOT/path)
            for group, category in (('mouse', 'non-touch'), ('pad', 'touchpad')):
                self.assertEqual(tree.findtext(f'libinput/device[@category="{category}"]/naturalScroll'),
                                 ('no', 'yes')[DEFAULTS[group + '.naturalScroll']], (path, category))

    @patch('input_devices.reload_compositor')
    def test_arrows_reach_navigation_views(self, reload):
        self.profile.change('mouse.speed', 70)
        keyboard = ET.parse(self.profile.config/'rc.xml').find('keyboard')
        # A later <default/> would reinstall MoveToEdge after the overrides.
        bindings = list(keyboard)
        defaults = max(i for i, node in enumerate(bindings) if node.tag == 'default')
        for arrow in ('Left', 'Right', 'Up', 'Down'):
            matches = [node for node in bindings[defaults+1:] if node.get('key') == 'A-' + arrow]
            self.assertTrue(matches, arrow)
            self.assertEqual([action.get('name') for action in matches[-1].findall('action')], ['None'])

    @patch('input_devices.reload_compositor')
    def test_dark_decorations_survive_input_changes(self, reload):
        runtime = self.home / 'first'
        set_dark(runtime, True)
        set_dark(runtime, True)
        reload.assert_called_once()
        self.profile.change('mouse.speed', 70)
        path = self.profile.config / 'rc.xml'
        self.assertEqual(ET.parse(path).findtext('theme/name'), 'LumenStep-Dark')
        set_dark(runtime, False)
        self.assertEqual(ET.parse(path).findtext('theme/name'), 'LumenStep')

    @patch('input_devices.reload_compositor')
    def test_dark_reload_preserves_window_title_fonts(self, reload):
        runtime = self.home / 'first'
        path = self.profile.config / 'rc.xml'
        for dark in (True, False):
            set_dark(runtime, dark)
            tree = ET.parse(path)
            fonts = tree.findall('theme/font')
            self.assertTrue(fonts)
            self.assertTrue(all(font.get('place') for font in fonts))
            for place in ('ActiveWindow', 'InactiveWindow'):
                font = tree.find(f'theme/font[@place="{place}"]')
                self.assertIsNotNone(font, place)
                self.assertEqual(font.findtext('size'), '11')
                self.assertEqual(font.findtext('weight'), 'bold')

    def test_devices_the_computer_may_never_have(self):
        udev = self.home/'udev'
        def plug(number, *flags):
            (udev/f'c13:{number}').write_text('I:1\nE:ID_INPUT=1\n' + ''.join(f'E:{flag}=1\n' for flag in flags))
        def tabs(profile):
            snapshot = profile.snapshot()
            return [(snapshot[group+'.shown'], snapshot[group+'.present']) for group in ('pad', 'stick')]
        def profile(name='account'):
            return Profile(self.home/name, self.home/name, udev=udev)
        # Shown whenever udev cannot say: no records, or none of an input device.
        self.assertEqual(tabs(profile()), [(1, 1), (1, 1)])
        udev.mkdir()
        (udev/'c13:63').write_text('I:1\n')
        self.assertEqual(tabs(profile()), [(1, 1), (1, 1)])
        self.assertFalse(profile().seen_path.exists())
        # A keyboard, a mouse and a touchpad, and another kind of device that is not looked at.
        plug(64, 'ID_INPUT_KEYBOARD')
        plug(65, 'ID_INPUT_MOUSE')
        plug(66, 'ID_INPUT_TOUCHPAD')
        (udev/'c81:0').write_text('E:ID_INPUT=1\nE:ID_INPUT_POINTINGSTICK=1\n')
        account = profile()
        self.assertEqual(tabs(account), [(1, 1), (0, 0)])
        # A keyboard with a stick is plugged in while Settings is closed, then taken away.
        plug(67, 'ID_INPUT_MOUSE', 'ID_INPUT_POINTINGSTICK')
        account.looked = None  # Two changes can share a file system's clock tick.
        account.look()
        (udev/'c13:67').unlink()
        account.looked = None
        self.assertEqual(tabs(account), [(1, 1), (1, 0)])
        self.assertEqual(tabs(profile()), [(1, 1), (1, 0)])
        self.assertEqual(profile().values, {})
        # Another account that never had one, until it changes a setting of it.
        other = profile('other')
        self.assertEqual(tabs(other), [(1, 1), (0, 0)])
        with patch('input_devices.reload_compositor'):
            other.start()
            other.change('stick.speed', 70)
        self.assertEqual(tabs(other), [(1, 1), (1, 0)])
        # What was remembered is only ever a list of these devices.
        account.seen_path.write_text('{"stick": 1}')
        self.assertEqual(tabs(profile()), [(1, 1), (0, 0)])

    def test_devices_are_read_again_only_after_a_change(self):
        udev = self.home/'udev'
        udev.mkdir()
        (udev/'c13:64').write_text('E:ID_INPUT=1\n')
        account = Profile(self.home/'account', self.home/'account', udev=udev)
        with patch('input_devices.connected', return_value=set()) as read:
            account.look()
            account.look()
            read.assert_called_once()

    def test_stylus_digitizer_detection_and_preferences(self):
        udev = self.home/'udev_stylus'
        udev.mkdir()
        (udev/'c13:64').write_text('E:ID_INPUT=1\nE:ID_INPUT_KEYBOARD=1\n')
        account = Profile(self.home/'s_acc', self.home/'s_acc', udev=udev)
        snap0 = account.snapshot(outputs=['eDP-1', 'DP-1'])
        self.assertEqual((snap0['stylus.present'], snap0['stylus.shown']), (0, 0))

        # Plugging in an I2C-HID pen digitizer reveals and remembers the Stylus tab.
        (udev/'c13:68').write_text('E:ID_INPUT=1\nE:ID_INPUT_TABLET=1\nE:NAME="Wacom HID 527F Pen"\n')
        account.looked = None
        snap1 = account.snapshot(outputs=['eDP-1', 'DP-1'])
        self.assertEqual((snap1['stylus.present'], snap1['stylus.shown']), (1, 1))
        self.assertEqual(snap1['stylus.deviceName'], 'Wacom HID 527F Pen')
        self.assertEqual(snap1['stylus.outputIds'], ['', 'all', 'eDP-1', 'DP-1'])

        with patch('input_devices.reload_compositor'):
            account.start()
            account.change('stylus.output', 'eDP-1')
            account.change('stylus.pressure', 0)
            account.change('stylus.palmRejection', 0)
            account.change('stylus.button1', 1)
            account.change('stylus.button2', 3)
        tree = ET.parse(account.config/'rc.xml')
        self.assertEqual(tree.findtext('tablet/mapToOutput'), 'eDP-1')
        maps = {m.findtext('button'): m.findtext('to') for m in tree.findall('tablet/map')}
        self.assertEqual(maps, {'Stylus': 'Middle', 'Stylus2': 'None'})
        rt = json.loads((self.home/'s_acc/lumen-stylus-settings.json').read_text())
        self.assertEqual(rt, {'pressure': 0, 'palmRejection': False, 'button1': 'erase', 'button2': 'disabled'})

    def test_shortcut_catalog_matches_template_and_avoids_protected_keys(self):
        tree = ET.parse(self.profile.config/'rc.xml')
        labels = [combo for keys in DEFAULT_KEYS.values() for combo in keys]
        self.assertEqual(len(labels), len(set(labels)))
        for label in labels:
            node = tree.find(f'keyboard/keybind[@key="{binding_name(label)}"]/action')
            self.assertIsNotNone(node, label)
            self.assertNotIn(node.get('name'), (None, 'None'), label)
        self.assertTrue(valid_shortcuts(DEFAULT_KEYS))
        self.assertFalse(RESERVED.keys() & set(SHORTCUT_CHOICES))
        self.assertEqual(len(set(map(binding_name, SHORTCUT_CHOICES))), len(SHORTCUT_CHOICES))
        bindings = {node.get('key') for node in tree.findall('keyboard/keybind')}
        fixed = bindings - {binding_name(label) for label in labels}
        self.assertFalse(fixed.intersection(map(binding_name, SHORTCUT_CHOICES)))

    def test_shortcut_modifiers_and_conflicts(self):
        for label, binding in (('Ctrl+Super+B', 'C-W-b'), ('Ctrl+Shift+Left', 'C-S-Left'),
                               ('Ctrl+Alt+Shift+9', 'C-A-S-9'), ('Super+Alt+Q', 'W-A-q'),
                               ('Ctrl+Super+Alt+Shift+/', 'C-W-A-S-slash')):
            self.assertTrue(valid_shortcuts(dict(DEFAULT_KEYS, menu=[label])), label)
            self.assertEqual(binding_name(label), binding)
        for label in ('Ctrl+Super+N', 'Super+Z', 'Super+Right', 'Super+Tab', 'Ctrl+Super+8',
                      'Alt+Left', 'Alt+F4', 'Alt+Tab', 'Alt+Space', 'Super+Alt+Esc', 'Ctrl+Alt+F3',
                      'Ctrl+Super+Alt+Shift+F1', 'Super+Ctrl+K', 'Ctrl+Q', 'Shift+X'):
            self.assertFalse(valid_shortcuts(dict(DEFAULT_KEYS, menu=[label])), label)

    @patch('input_devices.reload_compositor', return_value=True)
    def test_window_and_workspace_actions_move_together(self, reload):
        keys = self.profile.snapshot()['shortcuts']
        keys.update(arrange=['Ctrl+Shift+Y'], workspace=['Super+Z'], workspaces=[],
                    **{'tile-left': ['Ctrl+Super+J', 'Ctrl+Alt+Left'], 'tile-up': [],
                       'tile-down': ['Super+Right'], 'tile-right': ['Super+Down'],
                       'workspace-next': ['Super+Y'], 'workspace-8': ['Ctrl+Shift+8'],
                       'move-next': ['Ctrl+Super+Alt+Shift+Right']})
        for i, name in enumerate(WINDOW_ACTIONS):
            keys[name] = [f'Ctrl+Shift+{i}']
        self.profile.change('shortcuts', keys)
        later = Profile(self.home/'later', self.home)
        later.start()
        self.assertEqual(later.snapshot()['shortcuts'], keys)
        nodes = ET.parse(later.config/'rc.xml').findall('keyboard/keybind')
        actions = {node.get('key'): node.find('action').attrib for node in nodes}
        self.assertEqual(len(actions), len(nodes))
        for old in ('C-W-n', 'C-W-w', 'C-W-Right', 'C-W-8', 'C-W-S-Right'):
            self.assertNotIn(old, actions)
        for old in ('W-Left', 'W-Up'):
            self.assertEqual(actions[old], {'name': 'None'})
        for key, direction in (('C-W-j', 'left'), ('C-A-Left', 'left'), ('W-Down', 'right'), ('W-Right', 'down')):
            self.assertEqual(actions[key], dict(name='SnapToEdge', direction=direction))
        self.assertEqual(actions['C-S-y'], dict(name='ArrangeWindows'))
        self.assertEqual(actions['W-z'], dict(name='CreateWorkspace'))
        self.assertEqual(actions['W-y'], dict(name='GoToWorkspace', to='next', create='yes'))
        self.assertEqual(actions['C-S-8'], dict(name='GoToWorkspace', to='8'))
        self.assertEqual(actions['C-W-A-S-Right'], dict(name='SendToWorkspace', to='next', create='yes', follow='yes'))
        menu = ET.parse(later.config/'menu.xml')
        for i, (_, action) in enumerate(WINDOW_ACTIONS.values()):
            self.assertEqual(actions[f'C-S-{i}'], dict(name=action))
            self.assertIsNotNone(menu.find(f'.//action[@name="{action}"]'))
        later.change('shortcuts', DEFAULT_KEYS)
        self.assertEqual(ET.tostring(ET.parse(later.config/'rc.xml').find('keyboard')),
                         ET.tostring(ET.parse(ROOT/'desktop/config/rc.xml').find('keyboard')))

    @patch('input_devices.reload_compositor', return_value=True)
    def test_shortcut_swap_disable_migrate_and_login(self, reload):
        self.profile.change('summon', 'W-F11')
        keys = self.profile.snapshot()['shortcuts']
        self.assertEqual(keys['summon'], ['Super+F11'])
        keys.update(menu=['Super+N', 'Super+Shift+M'], notifications=['Super+M'], assistant=[],
                    dictation=['Super+D'], summon=['Super+F11', 'Super+Shift+J'])
        self.profile.change('shortcuts', keys)
        self.profile.change('repeatRate', 30)
        saved = json.loads(self.profile.path.read_text())
        self.assertNotIn('summon', saved)
        self.assertNotIn('clipboard', saved['shortcuts'])
        after = Profile(self.home/'next', self.home)
        after.start()
        self.assertEqual(after.snapshot()['shortcuts'], keys)
        self.assertEqual(json.loads((after.config/'shortcuts.json').read_text()), keys)
        nodes = ET.parse(after.config/'rc.xml').findall('keyboard/keybind')
        by_key = {node.get('key'): node for node in nodes}
        self.assertEqual(len(by_key), len(nodes))
        self.assertNotIn('A-d', by_key)
        self.assertEqual(by_key['W-a'].find('action').get('name'), 'None')
        for key in ('W-n', 'W-S-m'):
            self.assertTrue(by_key[key].find('action').get('command').endswith(' focus-menu'))
        for key in ('W-F11', 'W-S-j'):
            self.assertEqual(by_key[key].get('onRelease'), 'yes')
        self.assertEqual(by_key['W-l'].find('action').get('command'), '/usr/lib/lumenstep/lock')

    @patch('input_devices.reload_compositor', return_value=True)
    def test_first_shortcut_edit_preserves_disabled_console(self, reload):
        p = self.profile
        p.change('summon', 'off')
        migrated = Profile(self.home/'migrated', self.home)
        migrated.start()
        self.assertEqual(migrated.snapshot()['shortcuts']['summon'], [])
        migrated.change('shortcuts', dict(migrated.snapshot()['shortcuts'], menu=['Super+B']))
        self.assertEqual(Profile(self.home/'later', self.home).snapshot()['shortcuts']['summon'], [])
        self.assertNotIn('summon', json.loads(p.path.read_text()))

    @patch('input_devices.reload_compositor', return_value=False)
    def test_shortcuts_fail_closed_and_roll_back(self, reload):
        p = self.profile
        for bad in (None, {}, dict(DEFAULT_KEYS, extra=[]), *(
                dict(DEFAULT_KEYS, menu=value) for value in (
                    'Super+Q', ['Super+Q']*2, ['Super+Q', 'Super+B', 'Super+Y'],
                    ['Super+L'], ['Super+Space'], ['Super+Shift+P'], ['Super+N'],
                    ['Super+Return'], ['AltGr+Q'], ['Super+Q"'], [None], [{}], ['F10']))):
            with self.assertRaises(ValueError):
                p.change('shortcuts', bad)
        reload.assert_not_called()
        with self.assertRaises(OSError):
            p.change('shortcuts', dict(DEFAULT_KEYS, menu=[]))
        self.assertEqual(p.snapshot()['shortcuts'], DEFAULT_KEYS)
        self.assertEqual(json.loads((p.config/'shortcuts.json').read_text()), DEFAULT_KEYS)
        self.assertIsNotNone(ET.parse(p.config/'rc.xml').find('keyboard/keybind[@key="W-m"]'))
        p.path.write_text('{"shortcuts":{"menu":["Super+L"]},"repeatRate":35}')
        after = Profile(self.home/'next', self.home)
        self.assertEqual(after.snapshot()['shortcuts'], DEFAULT_KEYS)
        self.assertEqual(after.snapshot()['repeatRate'], 35)

    def test_invalid(self):
        for key,value in [('layout', -1), ('layout','us\nBAD=1'), ('mouse.speed',101),
                          ('pad.tap',2), ('repeatDelay',-100), ('stylus.pressure', 3),
                          ('stylus.button1', 4), ('stylus.output', 'eDP-1;bad'), ('unknown',1)]:
            with self.assertRaises(ValueError):
                self.profile.change(key,value)
        self.profile.path.parent.mkdir(parents=True,exist_ok=True)
        self.profile.path.write_text('{"layout":"untrusted","mouse.speed":-300}')
        self.assertEqual(Profile(self.home/'next',self.home).values, {})


if __name__ == '__main__':
    unittest.main()
