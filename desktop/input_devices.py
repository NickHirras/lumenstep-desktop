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
OPTIONAL = {'pad': 'ID_INPUT_TOUCHPAD', 'stick': 'ID_INPUT_POINTINGSTICK', 'touch': 'ID_INPUT_TOUCHSCREEN'}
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
DEFAULTS['touch.enabled'] = 1
DEFAULTS['touch.longPress'] = 1
DEFAULTS['touch.output'] = ''
TOUCH_SEND_EVENTS = ('disabled', 'yes')
# The compositor leaves an unwritten option to the device. These defaults are
# ours, so they are written for an account that never chose.
WRITTEN = {key: DEFAULTS[key] for key in ('mouse.naturalScroll', 'pad.naturalScroll')}
OPTIONS = {'accelProfile': ('flat','adaptive'), 'sendEventsMode': ('yes','disabledOnExternalMouse'),
           'clickMethod': ('clickfinger','buttonAreas'), 'scrollMethod': ('twoFinger','edge')}


def valid(key, value):
    if key == 'touch.output':
        return isinstance(value, str) and len(value) <= 64 and bool(re.fullmatch(r'[A-Za-z0-9._-]*', value))
    if key in CHOICES:
        return isinstance(value, str) and value in CHOICES[key]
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
    return {group for group, flag in OPTIONAL.items() if f'E:{flag}=1' in flags}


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
            else:
                here = self.present is None or group in self.present
            result[group+'.present'] = int(here)
            result[group+'.shown'] = int(here or group in self.seen
                                         or any(key.startswith(group+'.') for key in self.values))
        out_ids = [''] + [o for o in (outputs or []) if isinstance(o, str) and o]
        out_names = ['Automatic (Built-in display)'] + out_ids[1:]
        cur_out = self.values.get('touch.output', '')
        if cur_out and cur_out not in out_ids:
            out_ids.append(cur_out)
            out_names.append(cur_out)
        result['touch.outputIds'] = out_ids
        result['touch.outputNames'] = out_names
        result['touch.outputIndex'] = out_ids.index(cur_out) if cur_out in out_ids else 0
        for k, options in CHOICES.items():
            result[k] = list(options).index(self.values.get(k,''))
            result[k+'Names'] = list(options.values())
        return result

    def _write_touch_runtime(self, values):
        runtime = self.config.parent
        try:
            payload = {'longPress': bool(values.get('touch.longPress', 1))}
            write(runtime / 'lumen-touch-settings.json', json.dumps(payload).encode())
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
        if key == 'touch.longPress':
            self._write_touch_runtime(new)
            return 'Touch preferences saved.'
        if key in CHOICES and key != 'summon':
            return 'Layout and Compose changes take effect at your next login.'
        self.render(new)
        if not reload_compositor():
            return 'Saved. It takes effect the next time you sign in.'
        return 'Preferences saved. Available features depend on the device.'


if __name__ == '__main__':
    Profile(Path(os.environ['LUMEN_RUN']), Path.home(), SYSTEM).start()
