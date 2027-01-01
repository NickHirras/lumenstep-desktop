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
# The labels are also the canonical form on the private Settings connection.
# Unbound commands from the window menu. Preferences can only select a
# known action here or move an existing binding from the keyboard template.
WINDOW_ACTIONS = {
    'maximize': ('Maximize or Restore Window', 'ToggleMaximize'),
    'minimize': ('Minimize Window', 'Iconify'),
    'fullscreen': ('Toggle Full Screen', 'ToggleFullscreen'),
    'always-on-top': ('Always on Top', 'ToggleAlwaysOnTop'),
    'untile': ('Untile Window', 'Untile'),
    'resize-divider': ('Resize Divider', 'ResizeDivider'),
    'undo-arrangement': ('Undo Arrangement', 'UndoArrangement'),
}
SHORTCUTS = (
    ('menu', 'Focus Menu Bar', 'Desktop & Navigation', ['Super+M']),
    ('panel', 'Open System Menu', 'Desktop & Navigation', ['Super+F10']),
    ('dock', 'Focus Dock', 'Desktop & Navigation', ['Super+F9']),
    ('activity', 'Activity Monitor', 'Desktop & Navigation', ['Ctrl+Shift+Esc']),
    ('actions', 'Actions', 'Actions & Assistant', ['Super+/']),
    ('assistant', 'Assistant', 'Actions & Assistant', ['Super+A']),
    ('quick-insert', 'Quick Insert', 'Actions & Assistant', ['Super+.', 'Alt+I']),
    ('clipboard', 'Clipboard History', 'Productivity', ['Super+V']),
    ('quick-note', 'Quick Note', 'Productivity', ['Super+Shift+N']),
    ('note-clipboard', 'Save Clipboard to Notes', 'Productivity', ['Super+Shift+V']),
    ('summon', 'Summon Lumen', 'Productivity', ['Super+F12']),
    ('notifications', 'Notifications & Activities', 'Notifications & Widgets', ['Super+N']),
    ('widgets-peek', 'Quick Peek Widgets', 'Notifications & Widgets', ['Super+W']),
    ('widgets-create', 'Create My Widget', 'Notifications & Widgets', ['Super+Shift+W']),
    ('capture', 'Screenshots & Recording', 'Capture', ['Print']),
    ('note-area', 'Screen Area to Notes', 'Capture', ['Super+Shift+S']),
    ('dictation', 'Dictation', 'Accessibility', ['Super+D', 'Alt+D']),
    ('captions', 'Live Captions', 'Accessibility', ['Super+Shift+C']),
    ('desktop', 'Show Desktop', 'Windows', ['Ctrl+Super+D']),
    ('overview', 'Window Overview', 'Windows', ['Super+Tab']),
    ('arrange', 'Arrange Windows', 'Windows', ['Super+Z']),
    ('tile-left', 'Tile Window to Left Half', 'Windows', ['Super+Left']),
    ('tile-right', 'Tile Window to Right Half', 'Windows', ['Super+Right']),
    ('tile-up', 'Tile Window to Top Half', 'Windows', ['Super+Up']),
    ('tile-down', 'Tile Window to Bottom Half', 'Windows', ['Super+Down']),
    *((name, title, 'Windows', []) for name, (title, _) in WINDOW_ACTIONS.items()),
    ('pip-corner', 'Move Picture in Picture to Next Corner', 'Windows', ['Super+Shift+P']),
    ('pip-tuck', 'Tuck or Untuck Picture in Picture', 'Windows', ['Super+Shift+T']),
    ('workspaces', 'Show Workspaces', 'Workspaces', ['Ctrl+Super+W']),
    ('workspace', 'New Workspace', 'Workspaces', ['Ctrl+Super+N']),
    ('workspace-prev', 'Previous Workspace', 'Workspaces', ['Ctrl+Super+Left']),
    ('workspace-next', 'Next Workspace', 'Workspaces', ['Ctrl+Super+Right']),
    ('move-prev', 'Move Window to Previous Workspace', 'Workspaces', ['Ctrl+Super+Shift+Left']),
    ('move-next', 'Move Window to Next Workspace', 'Workspaces', ['Ctrl+Super+Shift+Right']),
    *((f'workspace-{i}', f'Switch to Workspace {i}', 'Workspaces', [f'Ctrl+Super+{i}']) for i in range(1, 9)),
)
DEFAULT_KEYS = {name: keys for name, _, _, keys in SHORTCUTS}
RESERVED = {
    'Super': 'All Apps', 'Super+Space': 'Switch Keyboard Layout', 'Super+L': 'Lock Screen',
    'Super+Return': 'Terminal',
    'Super+Alt+Esc': 'Force Quit', 'Alt+Tab': 'Next Window', 'Alt+Shift+Tab': 'Previous Window',
    'Alt+F4': 'Close Window', 'Alt+F3': 'Run Program', 'Alt+Space': 'Window Menu',
    'F13': 'Window Menu',
    **{f'Alt+{d}': 'App Navigation' for d in ('Left', 'Right', 'Up', 'Down')},
    **{f'Ctrl+{logo}Alt+{shift}F{i}': 'Switch Virtual Terminal'
       for logo in ('', 'Super+') for shift in ('', 'Shift+') for i in range(1, 13)},
}
KEY_NAMES = {'Ctrl': 'C', 'Super': 'W', 'Alt': 'A', 'Shift': 'S', 'Esc': 'Escape',
             '.': 'period', '/': 'slash', ',': 'comma', '-': 'minus', '=': 'equal'}


def binding_name(label):
    *mods, key = label.split('+')
    return '-'.join([*(KEY_NAMES[m] for m in mods),
                     key.lower() if len(key) == 1 and key.isalpha() else KEY_NAMES.get(key, key)])


SHORTCUT_CHOICES = sorted(({
    prefix + key
    for prefix in ('Super+', 'Super+Shift+', 'Super+Alt+', 'Super+Alt+Shift+',
                   'Ctrl+Super+', 'Ctrl+Super+Shift+', 'Ctrl+Super+Alt+', 'Ctrl+Super+Alt+Shift+',
                   'Ctrl+Shift+', 'Ctrl+Alt+', 'Ctrl+Alt+Shift+')
    for key in (*'ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789./,=-', *(f'F{i}' for i in range(1, 13)),
                'Left', 'Right', 'Up', 'Down')
} | {key for keys in DEFAULT_KEYS.values() for key in keys}) - RESERVED.keys())


def valid_shortcuts(mapping):
    if not isinstance(mapping, dict) or mapping.keys() != DEFAULT_KEYS.keys():
        return False
    used = set(RESERVED)
    for keys in mapping.values():
        if not isinstance(keys, list) or len(keys) > 2:
            return False
        for key in keys:
            if not isinstance(key, str) or key in used:
                return False
            if key not in SHORTCUT_CHOICES:
                return False
            used.add(key)
    return True


def shortcuts(values):
    keys = {name: list(defaults) for name, defaults in DEFAULT_KEYS.items()}
    if values.get('summon') in SUMMON and values.get('summon'):
        keys['summon'] = [] if values['summon'] == 'off' else [SUMMON[values['summon']]]
    custom = values.get('shortcuts')
    if isinstance(custom, dict):
        keys.update({name: list(combos) for name, combos in custom.items()})
    return keys


# Menu bridges only accept application accelerators. Keep their namespace
# separate from compositor commands, including when the same selector occurs
# in two applications. Menu item numbers and translated titles are ephemeral.
APP_CHOICES = sorted(prefix + key for prefix in (
    'Ctrl+', 'Alt+', 'Ctrl+Alt+', 'Ctrl+Shift+', 'Alt+Shift+', 'Ctrl+Alt+Shift+')
    for key in 'ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789')
MAX_APP_EDITS = 256


def app_command(app, command, group, title, defaults):
    """A stable Settings control name and the metadata needed after app exit."""
    if not (isinstance(app, str) and 3 <= len(app) <= 160 and
            re.fullmatch(r'[A-Za-z_][A-Za-z0-9_-]*(?:\.[A-Za-z_][A-Za-z0-9_-]*)+', app)
            and isinstance(command, str) and re.fullmatch(r'[A-Za-z][A-Za-z0-9_.-]{0,95}:?', command)
            and all(isinstance(s, str) and s.strip() and len(s) <= 120 and s.isprintable()
                    for s in (title, group))
            and isinstance(defaults, list) and len(defaults) <= 2
            and all(k in APP_CHOICES for k in defaults) and len(set(defaults)) == len(defaults)):
        return None
    # Keep the whole edit below the Settings socket's 64 KiB request bound.
    from hashlib import blake2s
    name = 'app-' + blake2s((app + '/' + command).encode('ascii'), digest_size=16).hexdigest()
    return name, dict(app=app, command=command, group=group, title=title, defaults=defaults)


def terminal_keys(app):
    if app != 'org.lumenstep.terminal':
        return {}
    return {f'Ctrl+{key}': 'Terminal input' for key in 'ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789'}


def valid_app_keys(keys, used):
    if not isinstance(keys, list) or len(keys) > 2:
        return False
    for key in keys:
        if key not in APP_CHOICES or key in used:
            return False
        used.add(key)
    return True


def runtime_keys(values):
    mapping = shortcuts(values)
    for row in values.get('appShortcuts', {}).values():
        mapping.setdefault('applications', {}).setdefault(row['app'], {})[row['command']] = row['keys']
    return json.dumps(mapping).encode()


def desktop_keys(desktop):
    profile = getattr(getattr(desktop, 'settings', None), 'inputs', None)
    values = getattr(profile, 'values', None)
    if isinstance(values, dict) and (values.get('summon') or values.get('shortcuts')):
        return shortcuts(values)
    return DEFAULT_KEYS


def menu_label(title, keys):
    return title + ('     ' + keys[0] if keys else '')


def render_shortcuts(keyboard, mapping):
    # Resolve every source before replacing any of them, including swaps.
    if mapping == DEFAULT_KEYS:
        return
    by_key = {node.get('key'): node for node in keyboard.findall('keybind')}
    for keys in DEFAULT_KEYS.values():
        for key in keys:
            keyboard.remove(by_key[binding_name(key)])
    # Otherwise <default/> brings back labwc's Maximize or SnapToEdge
    # when a shortcut is moved or removed. A replacement already shadows it.
    used = {key for keys in mapping.values() for key in keys}
    for label in ('Super+A', 'Super+Left', 'Super+Right', 'Super+Up', 'Super+Down'):
        if label not in used:
            ET.SubElement(ET.SubElement(keyboard, 'keybind', key=binding_name(label)), 'action', name='None')
    for name, keys in mapping.items():
        if not keys:
            continue
        if name in WINDOW_ACTIONS:
            source = ET.Element('keybind')
            ET.SubElement(source, 'action', name=WINDOW_ACTIONS[name][1])
        else:
            source = by_key[binding_name(DEFAULT_KEYS[name][0])]
        for key in keys:
            node = ET.SubElement(keyboard, 'keybind', dict(source.attrib, key=binding_name(key)))
            node.extend(source)


POINTER = {'speed': 50, 'accelProfile': 1}
MOUSE = dict(POINTER, naturalScroll=1, leftHanded=0)
PAD = dict(MOUSE, tap=1, disableWhileTyping=1, sendEventsMode=0, clickMethod=0, scrollMethod=0)
GROUPS = {'mouse': ('non-touch', MOUSE), 'pad': ('touchpad', PAD), 'stick': ('pointing-stick', POINTER)}
DEFAULTS = {f'{group}.{k}': v for group, (_, prefs) in GROUPS.items() for k,v in prefs.items()}
DEFAULTS.update(repeatRate=25, repeatDelay=600, summonHeight=55)
GESTURES = ('pad.swipeUp', 'pad.swipeDown', 'pad.spreadDesktop', 'pad.pinchApps', 'pad.workspaces')
DEFAULTS.update(dict.fromkeys(GESTURES, 1))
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
# The compositor tells an app that draws only the click a side button is set to, never which button
# it was. A button that selects is a secondary click and one that erases a middle click, so that
# wayland/WaylandPen.inc can tell the two apart.
STYLUS_BUTTON1_NAMES = ('Secondary click (Select in Notes)', 'Erase (Middle click elsewhere)', 'Middle click', 'Disabled')
STYLUS_BUTTON2_NAMES = ('Erase (Middle click elsewhere)', 'Secondary click (Select in Notes)', 'Middle click', 'Disabled')
STYLUS_BUTTON1_TO_LABWC = ('Right', 'Middle', 'Middle', 'None')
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
    try:
        pid = int(os.environ.get('LABWC_PID', '0'))
    except ValueError:
        return False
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
        if isinstance(obj, dict) and isinstance(obj.get('shortcuts'), dict):
            saved = dict(DEFAULT_KEYS, **obj['shortcuts'])
            # An existing custom assignment takes precedence over a new default.
            if 'desktop' not in obj['shortcuts'] and any(
                    isinstance(keys, list) and 'Ctrl+Super+D' in keys for keys in obj['shortcuts'].values()):
                saved['desktop'] = obj['shortcuts']['desktop'] = []
            if valid_shortcuts(saved):
                self.values.pop('summon', None)
                self.values['shortcuts'] = obj['shortcuts']
        self.load_app_shortcuts(obj if isinstance(obj, dict) else {})
        self.udev, self.looked, self.present = udev, None, None
        self.tablet_name = ''
        self.seen_path = home / '.local/state/lumenstep/input-devices.json'
        try:
            seen = json.loads(self.seen_path.read_text())
        except (OSError, ValueError):
            seen = []
        self.seen = {group for group in OPTIONAL if isinstance(seen, list) and group in seen}

    def load_app_shortcuts(self, profile):
        saved = profile.get('appShortcuts')
        self.app_catalog = {}
        self.app_reserved = {}
        if not isinstance(saved, dict) or len(saved) > MAX_APP_EDITS:
            return
        used = {}
        blocked = set(RESERVED).union(*shortcuts(self.values).values())
        for name, row in saved.items():
            if not isinstance(row, dict):
                return
            entry = app_command(*(row.get(k) for k in ('app', 'command', 'group', 'title', 'defaults')))
            if not entry or name != entry[0] or not valid_app_keys(
                    row.get('keys'), used.setdefault(row['app'], blocked.union(terminal_keys(row['app'])))):
                return
        # While the app is closed, remember which keys its other commands
        # occupy, without storing any labels or paths from the rest of the menu.
        guards = profile.get('appOccupied')
        if isinstance(guards, dict):
            occupied = {app: [key for key in guards[app] if key in APP_CHOICES]
                        for app in used if isinstance(guards.get(app), list)}
            if occupied:
                self.values['appOccupied'] = occupied
        for app in used:
            self.app_reserved[app] = dict.fromkeys(self.values.get('appOccupied', {}).get(app, ()),
                                                   'another command in this app')
            self.app_reserved[app].update(terminal_keys(app))
        if saved:
            self.values['appShortcuts'] = saved
            self.app_catalog = {name: {k: v for k, v in row.items() if k != 'keys'}
                                for name, row in saved.items()}

    def offer_commands(self, app, commands, reserved):
        # Keep the live catalog in memory only. On disk retain just the
        # customized rows, so Settings can restore them after the app exits.
        self.app_catalog.update(commands)
        self.app_reserved[app] = {**reserved, **terminal_keys(app)}

    def change_app_shortcuts(self, mapping):
        if not isinstance(mapping, dict) or len(mapping) > MAX_APP_EDITS:
            raise ValueError()
        blocked = set(RESERVED).union(*shortcuts(self.values).values())
        used = {}
        saved = {}
        for name, keys in mapping.items():
            row = self.app_catalog.get(name)
            if not row:
                raise ValueError()
            if keys == row['defaults']:
                continue
            app = row['app']
            if (not valid_app_keys(keys, used.setdefault(app, set())) or blocked.intersection(keys)
                    or any(key in self.app_reserved.get(app, {}) for key in keys)):
                raise ValueError()
            saved[name] = dict(row, keys=list(keys))
        for name, row in self.app_catalog.items():
            if name not in saved and any(key in used.get(row['app'], ()) for key in row['defaults']):
                raise ValueError()
        new = dict(self.values)
        new.pop('appOccupied', None)
        if saved:
            new['appShortcuts'] = saved
            occupied = {app: set(self.app_reserved.get(app, {})).intersection(APP_CHOICES) for app in used}
            for name, row in self.app_catalog.items():
                if name not in saved and row['app'] in occupied:
                    occupied[row['app']].update(row['defaults'])
            new['appOccupied'] = {app: sorted(keys) for app, keys in occupied.items() if keys}
        else:
            new.pop('appShortcuts', None)
        # The app owns dispatch. Leave the compositor and other windows alone.
        write(self.config / 'shortcuts.json', runtime_keys(new))
        try:
            write(self.path, json.dumps(new).encode())
        except OSError:
            write(self.config / 'shortcuts.json', runtime_keys(self.values))
            raise
        self.values = new
        return 'Application shortcuts updated.'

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
        result.pop('appOccupied', None)
        result.update(appShortcuts={k: v['keys'] for k, v in self.values.get('appShortcuts', {}).items()},
                      appCommands=self.app_catalog, appReserved=self.app_reserved,
                      appChoices=APP_CHOICES)
        groups = {}
        for row in self.app_catalog.values():
            groups.setdefault(row['group'], set()).add(row['app'])
        app_rows = []
        for name, row in sorted(self.app_catalog.items(), key=lambda p: (p[1]['app'], p[1]['title'])):
            group = row['group']
            if len(groups[group]) > 1:
                group += ' (' + row['app'] + ')'
            app_rows.append((name, row['title'], 'App · ' + group, row['defaults']))
        result.update(shortcuts=shortcuts(self.values), shortcutCommands=(*SHORTCUTS, *app_rows), shortcutReserved=RESERVED,
                      shortcutChoices=SHORTCUT_CHOICES)
        return result

    def _write_touch_runtime(self, values):
        runtime = self.config.parent
        try:
            payload = {
                **{key: False for key in GESTURES if not values.get(key, DEFAULTS[key])},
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
        mapping = shortcuts(values)
        render_shortcuts(tree.find('keyboard'), mapping)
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
        write(self.config / 'shortcuts.json', runtime_keys(values))

    def change(self, key, value):
        if key == 'appShortcuts':
            return self.change_app_shortcuts(value)
        if key == 'shortcuts':
            if not valid_shortcuts(value):
                raise ValueError()
            used = set().union(*value.values())
            if any(used.intersection(row['keys']) for row in self.values.get('appShortcuts', {}).values()):
                raise ValueError()
            new = dict(self.values)
            new.pop('summon', None)
            new['shortcuts'] = {k: list(v) for k, v in value.items() if v != DEFAULT_KEYS[k]}
            # Keep the old profile and menu hints if writing or signalling fails.
            try:
                self.render(new)
                write(self.path, json.dumps(new).encode())
                if not reload_compositor():
                    raise OSError('Could not reload keyboard shortcuts')
            except OSError:
                self.render(self.values)
                write(self.path, json.dumps(self.values).encode())
                raise
            self.values = new
            return 'Keyboard shortcuts updated.'
        if key == 'summon' and 'shortcuts' in self.values:
            raise ValueError()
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
        if key == 'pad.navigation' or key in GESTURES:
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
