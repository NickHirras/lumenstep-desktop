# SPDX-License-Identifier: GPL-2.0-or-later
"""Generate a private labwc configuration from validated session preferences."""
import json
import os
from pathlib import Path
import re
import shutil
import signal
import tempfile
import xml.etree.ElementTree as ET

TEMPLATE = Path(__file__).with_name('config')
# The computer's own layout: the one the installer was told, which the sign-in
# screen and first start read from the same file.
SYSTEM = Path('/etc/default/keyboard')
# What udev says of each device, a file for each. 13 is the number of every input device.
UDEV = Path('/run/udev/data')
# The devices a computer may never have, by the flag the compositor and libinput know them by.
OPTIONAL = {
    'pad': 'ID_INPUT_TOUCHPAD',
    'stick': 'ID_INPUT_POINTINGSTICK',
    'touch': 'ID_INPUT_TOUCHSCREEN',
    'stylus': 'ID_INPUT_TABLET',
}
LAYOUTS = {'': 'System default', 'us': 'English (US)', 'gb': 'English (UK)',
           'ca': 'Canadian', 'au': 'Australian', 'fr': 'French', 'de': 'German',
           'es': 'Spanish', 'latam': 'Latin American', 'it': 'Italian', 'pt': 'Portuguese',
           'br': 'Brazilian', 'se': 'Swedish', 'no': 'Norwegian', 'dk': 'Danish',
           'fi': 'Finnish', 'nl': 'Dutch', 'pl': 'Polish', 'ch': 'Swiss', 'cz': 'Czech'}
SECOND = {'': 'None', **{k:v for k,v in LAYOUTS.items() if k}, 'ru': 'Russian',
          'ua': 'Ukrainian', 'gr': 'Greek', 'il': 'Hebrew', 'ara': 'Arabic'}
COMPOSE = {'': 'System default', 'compose:menu': 'Menu', 'compose:rctrl': 'Right Control',
           'compose:ralt': 'Right Alt', 'compose:caps': 'Caps Lock'}
SUMMON = {'': 'Super+F12', 'W-F11': 'Super+F11', 'W-S-F12': 'Super+Shift+F12', 'off': 'Off'}
CHOICES = {'layout': LAYOUTS, 'second': SECOND, 'compose': COMPOSE, 'summon': SUMMON}
POINTER = {'speed': 50, 'accelProfile': 1}
MOUSE = dict(POINTER, naturalScroll=1, leftHanded=0)
PAD = dict(MOUSE, tap=1, disableWhileTyping=1, sendEventsMode=0, clickMethod=0, scrollMethod=0)
GROUPS = {'mouse': ('non-touch', MOUSE), 'pad': ('touchpad', PAD), 'stick': ('pointing-stick', POINTER)}
DEFAULTS = {f'{group}.{k}': v for group, (_, prefs) in GROUPS.items() for k,v in prefs.items()}
DEFAULTS.update(repeatRate=25, repeatDelay=600, summonHeight=55)
DEFAULTS['pad.navigation'] = 1
DEFAULTS['touch.enabled'] = 1
DEFAULTS['touch.longPress'] = 1
DEFAULTS['touch.output'] = ''
DEFAULTS['stylus.output'] = ''
DEFAULTS['stylus.pressure'] = 1
DEFAULTS['stylus.palmRejection'] = 1
DEFAULTS['stylus.button1'] = 0
DEFAULTS['stylus.button2'] = 0
STYLUS_PRESSURE_NAMES = ('Soft (Light touch)', 'Normal', 'Firm (Controlled)')
STYLUS_BUTTON1_NAMES = ('Secondary click (Select in Notes)', 'Erase', 'Middle click', 'Disabled')
STYLUS_BUTTON2_NAMES = ('Erase (Middle click elsewhere)', 'Secondary click', 'Middle click', 'Disabled')
STYLUS_BUTTON1_TO_LABWC = ('Right', 'Right', 'Middle', 'None')
STYLUS_BUTTON2_TO_LABWC = ('Middle', 'Right', 'Middle', 'None')
STYLUS_BUTTON1_MODES = ('select', 'erase', 'middle', 'disabled')
STYLUS_BUTTON2_MODES = ('erase', 'select', 'middle', 'disabled')
TOUCH_SEND_EVENTS = ('disabled', 'yes')
# The compositor leaves an unwritten option to the device. These defaults are
# ours, so they are written for an account that never chose.
WRITTEN = {key: DEFAULTS[key] for key in ('mouse.naturalScroll', 'pad.naturalScroll')}
OPTIONS = {'accelProfile': ('flat','adaptive'), 'sendEventsMode': ('yes','disabledOnExternalMouse'),
           'clickMethod': ('clickfinger','buttonAreas'), 'scrollMethod': ('twoFinger','edge')}


def valid(key, value):
    if key in ('touch.output', 'stylus.output'):
        return isinstance(value, str) and len(value) <= 64 and bool(re.fullmatch(r'[A-Za-z0-9._-]*', value))
    if key in CHOICES:
        return isinstance(value, str) and value in CHOICES[key]
    if key == 'stylus.pressure':
        return type(value) is int and 0 <= value <= 2
    if key in ('stylus.button1', 'stylus.button2'):
        return type(value) is int and 0 <= value <= 3
    low, high = {'repeatRate': (1,60), 'repeatDelay': (200,1200), 'summonHeight': (30,90),
                 'speed': (0,100)}.get(key.split('.')[-1], (0,1))
    return key in DEFAULTS and type(value) is int and low <= value <= high


def write(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as f:
        f.write(data)
    os.replace(f.name, path)


def system_layout(path):
    """The computer's layout and variant, ('', '') when it names none.

    Only the two identifiers are read. The file is shell, and is never run."""
    try:
        text = path.read_text(errors='replace')
    except OSError:
        return '', ''
    found = [re.search(rf'^{key}="([a-zA-Z0-9_,+-]+)"$', text, re.M) for key in ('XKBLAYOUT', 'XKBVARIANT')]
    layout, variant = (m.group(1) if m else '' for m in found)
    return (layout, variant) if layout else ('', '')


def connected(udev):
    """Which of OPTIONAL are connected, or None when udev does not say."""
    flags = set()
    try:
        for record in udev.glob('c13:*'):
            try:
                flags.update(record.read_text(errors='replace').splitlines())
            except FileNotFoundError:  # Unplugged since it was listed.
                pass
    except OSError:
        return None
    if 'E:ID_INPUT=1' not in flags:
        return None
    found = {group for group, flag in OPTIONAL.items() if f'E:{flag}=1' in flags}
    if 'E:ID_INPUT_TABLET_PAD=1' in flags:
        found.add('stylus')
    return found


def connected_tablet_name(udev):
    """A clean hardware name for the first tablet/digitizer udev record, or ''."""
    try:
        records = sorted(udev.glob('c13:*'))
    except OSError:
        return ''
    for record in records:
        try:
            lines = record.read_text(errors='replace').splitlines()
        except OSError:
            continue
        if 'E:ID_INPUT_TABLET=1' not in lines and 'E:ID_INPUT_TABLET_PAD=1' not in lines:
            continue
        for line in lines:
            if line.startswith(('E:NAME=', 'E:ID_MODEL_FROM_DATABASE=', 'E:ID_MODEL=')):
                val = line.partition('=')[2].strip().strip('"')
                if val:
                    return val
    return ''


def reload_compositor():
    pid = int(os.environ.get('LABWC_PID', '0'))
    if pid <= 1 or Path(f'/proc/{pid}/exe').readlink().name not in ('labwc-native', 'labwc-xwayland', 'labwc'):
        return False
    os.kill(pid, signal.SIGHUP)
    return True


def set_dark(runtime, dark):
    path = runtime / 'input-config/rc.xml'
    if not path.is_file():
        return
    tree = ET.parse(path)
    name = tree.find('theme/name')
    target = 'LumenStep-Dark' if dark else 'LumenStep'
    if name.text != target:
        name.text = target
        write(path, ET.tostring(tree.getroot(), encoding='utf-8'))
        reload_compositor()


# The one answer of change() that means nothing was saved.
REFUSED = 'Choose a different primary layout first.'


class Profile:
    def __init__(self, runtime, home, system=None, udev=UDEV):
        self.config = runtime / 'input-config'
        self.system = system
        self.path = home / '.config/lumenstep-input.json'
        try:
            obj = json.loads(self.path.read_text())
        except (OSError, ValueError):
            obj = {}
        self.values = {k:v for k,v in obj.items() if valid(k,v)} if isinstance(obj,dict) else {}
        self.udev, self.looked, self.present = udev, None, None
        self.tablet_name = ''
        self.seen_path = home / '.local/state/lumenstep/input-devices.json'
        try:
            seen = json.loads(self.seen_path.read_text())
        except (OSError, ValueError):
            seen = []
        self.seen = {group for group in OPTIONAL if isinstance(seen, list) and group in seen}

    def look(self):
        """Notice the devices connected now, and remember them for this account."""
        try:
            changed = self.udev.stat().st_mtime_ns
        except OSError:
            changed = None
        if changed is not None and changed == self.looked:
            return
        self.looked = changed
        self.present = connected(self.udev)
        self.tablet_name = connected_tablet_name(self.udev) if self.present and 'stylus' in self.present else ''
        if self.present and not self.present <= self.seen:
            self.seen |= self.present
            try:
                write(self.seen_path, json.dumps(sorted(self.seen)).encode())
            except OSError:
                pass  # Remembered until the end of this session.

    def snapshot(self, outputs=None):
        self.look()
        result = {**DEFAULTS, **self.values}
        for group in OPTIONAL:
            if group == 'touch':
                here = ((self.present is not None and 'touch' in self.present)
                        or os.getenv('LUMEN_TOUCH_PRESENT') == '1')
            elif group == 'stylus':
                here = ((self.present is not None and 'stylus' in self.present)
                        or os.getenv('LUMEN_STYLUS_PRESENT') == '1')
            else:
                here = self.present is None or group in self.present
            result[group+'.present'] = int(here)
            result[group+'.shown'] = int(here or group in self.seen
                                         or any(key.startswith(group+'.') for key in self.values))
        live_outs = [o for o in (outputs or []) if isinstance(o, str) and o]
        out_ids = [''] + live_outs
        out_names = ['Automatic (Built-in display)'] + live_outs
        cur_out = self.values.get('touch.output', '')
        if cur_out and cur_out not in out_ids:
            out_ids.append(cur_out)
            out_names.append(cur_out)
        result['touch.outputIds'] = out_ids
        result['touch.outputNames'] = out_names
        result['touch.outputIndex'] = out_ids.index(cur_out) if cur_out in out_ids else 0

        stylus_out_ids = ['', 'all'] + [o for o in live_outs if o != 'all']
        stylus_out_names = ['Automatic (Built-in display)', 'All displays'] + [o for o in live_outs if o != 'all']
        cur_stylus_out = self.values.get('stylus.output', '')
        if cur_stylus_out and cur_stylus_out not in stylus_out_ids:
            stylus_out_ids.append(cur_stylus_out)
            stylus_out_names.append(cur_stylus_out)
        result['stylus.outputIds'] = stylus_out_ids
        result['stylus.outputNames'] = stylus_out_names
        result['stylus.outputIndex'] = stylus_out_ids.index(cur_stylus_out) if cur_stylus_out in stylus_out_ids else 0
        result['stylus.pressureNames'] = list(STYLUS_PRESSURE_NAMES)
        result['stylus.button1Names'] = list(STYLUS_BUTTON1_NAMES)
        result['stylus.button2Names'] = list(STYLUS_BUTTON2_NAMES)
        result['stylus.deviceName'] = self.tablet_name
        for k, options in CHOICES.items():
            result[k] = list(options).index(self.values.get(k,''))
            result[k+'Names'] = list(options.values())
        return result

    def _write_touch_runtime(self, values):
        runtime = self.config.parent
        try:
            payload = {
                'longPress': bool(values.get('touch.longPress', DEFAULTS['touch.longPress'])),
                'swipeNavigation': bool(values.get('pad.navigation', DEFAULTS['pad.navigation'])),
                'padNatural': bool(values.get('pad.naturalScroll', DEFAULTS['pad.naturalScroll'])),
                'padTwoFinger': values.get('pad.scrollMethod', DEFAULTS['pad.scrollMethod']) == 0,
            }
            write(runtime / 'lumen-touch-settings.json', json.dumps(payload).encode())
        except OSError:
            pass
        try:
            b1 = values.get('stylus.button1', DEFAULTS['stylus.button1'])
            b2 = values.get('stylus.button2', DEFAULTS['stylus.button2'])
            stylus_payload = {
                'pressure': int(values.get('stylus.pressure', DEFAULTS['stylus.pressure'])),
                'palmRejection': bool(values.get('stylus.palmRejection', DEFAULTS['stylus.palmRejection'])),
                'button1': STYLUS_BUTTON1_MODES[b1] if 0 <= b1 < len(STYLUS_BUTTON1_MODES) else 'select',
                'button2': STYLUS_BUTTON2_MODES[b2] if 0 <= b2 < len(STYLUS_BUTTON2_MODES) else 'erase',
            }
            write(runtime / 'lumen-stylus-settings.json', json.dumps(stylus_payload).encode())
        except OSError:
            pass

    def start(self):
        shutil.copytree(TEMPLATE, self.config)
        self.render(self.values)
        # Apply layout only at login, even if a later pointer change reloads labwc.
        opts = []
        env = []
        primary = self.values.get('layout')
        secondary = self.values.get('second')
        if primary:
            if secondary and secondary != primary:
                primary += ',' + secondary
                opts.append('grp:win_space_toggle')
            env.extend(['XKB_DEFAULT_LAYOUT=' + primary, 'XKB_DEFAULT_VARIANT='])
        elif self.system:
            # "System default" is the computer's layout, not the compositor's.
            layout, variant = system_layout(self.system)
            if layout:
                env.extend(['XKB_DEFAULT_LAYOUT=' + layout, 'XKB_DEFAULT_VARIANT=' + variant])
        if self.values.get('compose'):
            opts.append(self.values['compose'])
        if opts:
            env.append('XKB_DEFAULT_OPTIONS=' + ','.join(opts))
        write(self.config / 'environment', ('\n'.join(env)+'\n').encode())
        self._write_touch_runtime(self.values)

    def render(self, values):
        tree = ET.parse(TEMPLATE / 'rc.xml')
        # Pointer and keyboard changes must retain the live decoration theme.
        if (self.config / 'rc.xml').is_file():
            tree.find('theme/name').text = ET.parse(self.config / 'rc.xml').findtext('theme/name')
        shortcut = values.get('summon')
        if shortcut:
            keyboard = tree.find('keyboard')
            binding = keyboard.find('keybind[@key="W-F12"]')
            if shortcut == 'off':
                keyboard.remove(binding)
            else:
                binding.set('key', shortcut)
        for k in ('repeatRate','repeatDelay'):
            if k in values:
                ET.SubElement(tree.find('keyboard'), k).text = str(values[k])
        devices = ET.SubElement(tree.getroot(), 'libinput')
        for group, (category, prefs) in GROUPS.items():
            node = ET.SubElement(devices, 'device', category=category)
            for name in prefs:
                value = values.get(group+'.'+name, WRITTEN.get(group+'.'+name))
                if value is None:
                    continue
                if name == 'speed':
                    name, text = 'pointerSpeed', f'{(value-50)/50:.2f}'
                else:
                    text = OPTIONS.get(name, ('no','yes'))[value]
                ET.SubElement(node, name).text = text
        touch_enabled = values.get('touch.enabled', 1)
        if not touch_enabled:
            tnode = ET.SubElement(devices, 'device', category='touch')
            ET.SubElement(tnode, 'sendEventsMode').text = TOUCH_SEND_EVENTS[0]
        elif 'touch.enabled' in values:
            tnode = ET.SubElement(devices, 'device', category='touch')
            ET.SubElement(tnode, 'sendEventsMode').text = TOUCH_SEND_EVENTS[1]
        touch_out = values.get('touch.output', '')
        if touch_out:
            ET.SubElement(tree.getroot(), 'touch', mapToOutput=touch_out)
        stylus_out = values.get('stylus.output', '')
        b1 = values.get('stylus.button1', DEFAULTS['stylus.button1'])
        b2 = values.get('stylus.button2', DEFAULTS['stylus.button2'])
        if stylus_out or b1 != DEFAULTS['stylus.button1'] or b2 != DEFAULTS['stylus.button2']:
            tablet_node = ET.SubElement(tree.getroot(), 'tablet')
            if stylus_out:
                ET.SubElement(tablet_node, 'mapToOutput').text = stylus_out
            b1_to = STYLUS_BUTTON1_TO_LABWC[b1]
            b2_to = STYLUS_BUTTON2_TO_LABWC[b2]
            m1 = ET.SubElement(tablet_node, 'map')
            ET.SubElement(m1, 'button').text = 'Stylus'
            ET.SubElement(m1, 'to').text = b1_to
            m2 = ET.SubElement(tablet_node, 'map')
            ET.SubElement(m2, 'button').text = 'Stylus2'
            ET.SubElement(m2, 'to').text = b2_to
        self._write_touch_runtime(values)
        write(self.config / 'rc.xml', ET.tostring(tree.getroot(), encoding='utf-8'))

    def change(self, key, value):
        if key in CHOICES and type(value) is int and 0 <= value < len(CHOICES[key]):
            value = list(CHOICES[key])[value]
        if not valid(key,value):
            raise ValueError()
        new = dict(self.values, **{key:value})
        if key == 'second' and value and (not new.get('layout') or new['layout'] == value):
            return REFUSED
        if key == 'layout' and (not value or new.get('second') == value):
            new['second'] = ''
        write(self.path, json.dumps(new).encode())
        self.values = new
        if key == 'summonHeight':
            return 'Saved for the next time you summon Lumen.'
        if key == 'pad.navigation':
            self._write_touch_runtime(new)
            return 'Touchpad preferences saved.'
        if key == 'touch.longPress':
            self._write_touch_runtime(new)
            return 'Touch preferences saved.'
        if key in ('stylus.pressure', 'stylus.palmRejection'):
            self._write_touch_runtime(new)
            return 'Stylus preferences saved.'
        if key in CHOICES and key != 'summon':
            return 'Layout and Compose changes take effect at your next login.'
        self.render(new)
        if not reload_compositor():
            return 'Saved. It takes effect the next time you sign in.'
        return 'Preferences saved. Available features depend on the device.'


if __name__ == '__main__':
    Profile(Path(os.environ['LUMEN_RUN']), Path.home(), SYSTEM).start()
