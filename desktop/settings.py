# SPDX-License-Identifier: GPL-2.0-or-later
"""System Settings and shared panel controls for the LumenStep shell."""
import os
import json
from pathlib import Path
import shutil
import socket
import subprocess
from concurrent.futures import ThreadPoolExecutor
from gi.repository import Gtk, GLib, Gdk
import displays as D
import power
import wifi
import input_devices
import user_profile
from preferences import SIZES
import appearance as A
import threading
import time
import re

SEAT = 'LUMEN_LOGIN' in os.environ
PERSONAL = 'LUMEN_PERSONAL' in os.environ
RUNTIME = Path(os.getenv('LUMEN_RUN', os.environ['XDG_RUNTIME_DIR']))
TERMINAL = Path.home() / '.config/lumenstep-terminal.json'
IDLE = Path.home() / '.config/lumenstep-idle'
DELAYS = (60, 300, 600, 900, 1800, 0)
NM = PERSONAL and SEAT and 'DBUS_SYSTEM_BUS_ADDRESS' in os.environ and shutil.which('nmcli')
AUDIO = PERSONAL and SEAT and ('LUMEN_INSTALLED' in os.environ or 'PULSE_SERVER' in os.environ)


def command(*args):
    return subprocess.check_output(args, text=True, errors='replace', timeout=5,
        stderr=subprocess.PIPE, env=dict(os.environ, LC_ALL='C.UTF-8', NO_COLOR='1')).strip()


def audio_devices(kind):
    """Keep device IDs separate from labels. Monitor sources capture playback."""
    default = command('pactl', 'get-default-' + kind)
    available = []
    for item in json.loads(command('pactl', '--format=json', 'list', kind + 's')):
        name = item['name']
        if kind == 'source' and (name.endswith('.monitor') or
                item.get('properties', {}).get('device.class') == 'monitor' or
                item.get('monitor_of_sink') not in (None, 'n/a', 4294967295)):
            continue
        available.append(dict(id=name, label=item.get('description') or name,
                              volume=round(max(v['value'] for v in item['volume'].values()) * 100 / 65536),
                              mute=bool(item['mute'])))
    selected = next((d for d in available if d['id'] == default), None)
    return dict(devices=available, selected=selected)


def audio_request(data, key, value):
    kind, action = key.split('.')
    if kind not in ('sink', 'source'):
        raise ValueError()
    group = data[kind]
    if action == 'device':
        if not any(d['id'] == value for d in group['devices']):
            raise ValueError()
        return 'pactl', 'set-default-' + kind, value
    if not group['selected']:
        raise ValueError()
    name = group['selected']['id']
    if action == 'volume' and 0 <= value <= 100:
        return 'pactl', f'set-{kind}-volume', name, f'{value}%'
    if action == 'mute' and value in (0, 1):
        return 'pactl', f'set-{kind}-mute', name, str(value)
    raise ValueError()


def status():
    data = dict(device='', ip='', gateway='', connection='', internet='Unknown', wireless=None,
                volume=None, mute=False)
    if PERSONAL:
        try:
            for line in Path('/proc/net/route').read_text().splitlines()[1:]:
                dev, dest, router, *_ = line.split()
                if dest == '00000000':
                    data.update(device=dev, gateway=socket.inet_ntoa(bytes.fromhex(router)[::-1]))
                    break
            # UDP connect selects a local source address without transmitting a probe.
            with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
                sock.connect(('192.0.2.1', 9))
                data['ip'] = sock.getsockname()[0]
        except OSError:
            pass
    if NM:
        try:
            data['internet'] = command('nmcli', '-c', 'no', 'networking', 'connectivity').capitalize()
            if not data['device']:
                # A local network may have an address but no internet gateway.
                devices = command('nmcli', '-c', 'no', '-t', '-f', 'DEVICE,TYPE,STATE', 'device')
                for entry in devices.splitlines():
                    dev, kind, state = entry.split(':', 2)
                    if kind != 'loopback' and state.startswith('connected'):
                        data['device'] = dev
                        break
            if data['device']:
                if not data['ip']:
                    addr = command('nmcli', '-g', 'IP4.ADDRESS', 'device', 'show', data['device'])
                    data['ip'] = addr.split('/')[0]
                data['connection'] = command('nmcli', '-g', 'GENERAL.CONNECTION', 'device', 'show', data['device'])
            if 'wifi' in command('nmcli', '-g', 'TYPE', 'device').splitlines():
                data['wireless'] = command('nmcli', 'radio', 'wifi') == 'enabled'
        except (OSError, subprocess.SubprocessError):
            pass
    if AUDIO:
        for kind in ('sink', 'source'):
            try:
                data[kind] = audio_devices(kind)
            except (OSError, subprocess.SubprocessError, ValueError, KeyError, TypeError):
                continue
        sink = data.get('sink', {}).get('selected')
        if sink:
            data.update(volume=sink['volume'], mute=sink['mute'])
    return data


def icon(name, size=Gtk.IconSize.MENU):
    return Gtk.Image.new_from_icon_name(name+'-symbolic', size)


def label(text, style=''):
    widget = Gtk.Label(label=text, xalign=0)
    widget.set_line_wrap(True)
    widget.set_max_width_chars(48)
    if style:
        widget.get_style_context().add_class(style)
    return widget


def row(box, name, control):
    line = Gtk.Box(spacing=16)
    line.set_name('setting-row')
    line.pack_start(label(name), True, True, 0)
    line.pack_end(control, False, False, 0)
    box.pack_start(line, False, False, 0)
    return control


def button(text, action):
    widget = Gtk.Button(label=text)
    widget.connect('clicked', lambda *_: action())
    return widget


class Settings:
    def __init__(self, bar, desktop, root, theme):
        self.desktop, self.root, self.theme = desktop, root, theme
        self.inputs = (input_devices.Profile(RUNTIME, Path.home()) if os.getenv("LUMEN_INSTALLED")
                       and (RUNTIME / "input-config/rc.xml").is_file() else None)
        self.process = self.channel = None
        self.last = None
        self.profile = {}
        self.profile_busy = False
        self.gallery = {}
        self.networks = self.saved = []
        self.note = ''
        self.appearance = ShellAppearance(None, None, PERSONAL)
        self.displays = Outputs(None, None, SEAT and PERSONAL)
        self.displays.changed = self.publish
        if SEAT and PERSONAL:
            self.displays.restore()
        self.battery = self.indicator(bar, 'battery', 'Power', lambda: self.show(6))
        self.battery.set_no_show_all(True)
        self.battery.hide()
        self.pool = ThreadPoolExecutor(max_workers=1)
        self.pending = self.updating = False
        self.revision = 0
        self.sliders = []
        self.mutes = []
        self.timeout = 0
        self.data = {}
        css = Gtk.CssProvider()
        css.load_from_data(b"""
        #bar button image {color:white;}
        #bar button.indicator {padding:0 6px;}
        """)
        Gtk.StyleContext.add_provider_for_screen(Gdk.Screen.get_default(), css, 801)
        self.sound = self.indicator(bar, 'audio-volume-high', 'Sound', self.quick_sound)
        self.sound.add_events(Gdk.EventMask.SCROLL_MASK)
        self.sound.connect('scroll-event', self.scroll)
        self.network_applet = self.applet_symbol = None
        self.network_symbol = 'network-offline'
        self.network = self.indicator(bar, self.network_symbol, 'Network', self.open_network)
        self.network.connect('button-press-event', self.network_press)
        self.popover = Gtk.Popover.new(self.sound)
        self.popover.set_position(Gtk.PositionType.BOTTOM)
        self.popover.set_constrain_to(Gtk.PopoverConstraint.NONE)
        quick = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=8, margin=12)
        self.popover.add(quick)
        self.audio_controls(quick)
        quick.pack_start(button('Sound settings…', lambda: self.show(1)), False, False, 0)
        self.refresh()
        GLib.timeout_add_seconds(4, self.refresh)

    def open_network(self):
        if self.network_applet:
            self.network_applet.activate(1, self.network)
        else:
            self.show()

    def network_press(self, widget, event):
        if event.button == 3:
            self.show()
            return True
        return False

    def set_network_applet(self, applet, symbol=None):
        self.network_applet = applet
        self.applet_symbol = symbol if symbol and Gtk.IconTheme.get_default().has_icon(symbol+'-symbolic') else None
        self.network.set_image(icon(self.applet_symbol or self.network_symbol))

    def indicator(self, bar, symbol, title, action):
        b = Gtk.Button(image=icon(symbol))
        b.get_style_context().add_class('indicator')
        b.set_tooltip_text(title)
        b.get_accessible().set_name(title)
        b.connect('clicked', lambda *_: action())
        bar.pack_end(b, False, False, 0)
        return b

    def audio_controls(self, parent):
        scale = Gtk.Scale.new_with_range(Gtk.Orientation.HORIZONTAL, 0, 100, 1)
        scale.set_size_request(185, -1)
        scale.set_value_pos(Gtk.PositionType.RIGHT)
        scale.connect('format-value', lambda _, v: f'{v:.0f}%')
        scale.connect('value-changed', self.adjust)
        self.sliders.append(row(parent, 'Volume', scale))
        mute = Gtk.Switch()
        mute.connect('notify::active', self.mute)
        self.mutes.append(row(parent, 'Mute', mute))

    def quick_sound(self):
        if self.data.get('volume') is None:
            self.show(1)
        else:
            self.popover.show_all()
            self.popover.popup()

    def request(self, action):
        try:
            with socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM) as channel:
                channel.settimeout(.25)
                channel.sendto(action, str(RUNTIME / 'seat-control'))
        except OSError as error:
            self.error(str(error))

    def lock(self):
        self.request(b'lock')

    def error(self, text):
        dialog = Gtk.MessageDialog(message_type=Gtk.MessageType.ERROR, text=text,
                                   buttons=Gtk.ButtonsType.CLOSE)
        dialog.connect('response', lambda w, *_: w.destroy())
        dialog.show_all()

    def change(self, *args):
        # Never let a read started before a user edit undo that edit.
        self.revision += 1
        def run():
            try:
                command(*args)
            except (OSError, subprocess.SubprocessError) as error:
                GLib.idle_add(self.error, getattr(error, 'stderr', None) or str(error))
            GLib.idle_add(self.refresh_once)
        self.pool.submit(run)
        return False

    def mute(self, switch, _):
        if not self.updating:
            self.change('pactl', 'set-sink-mute', '@DEFAULT_SINK@', '1' if switch.get_active() else '0')

    def adjust(self, scale):
        if self.updating:
            return
        if self.timeout:
            GLib.source_remove(self.timeout)
        self.timeout = GLib.timeout_add(100, self.set_level, round(scale.get_value()))

    def set_level(self, value):
        self.timeout = 0
        return self.change('pactl', 'set-sink-volume', '@DEFAULT_SINK@', f'{value}%')

    def scroll(self, widget, event):
        if self.data.get('volume') is not None:
            self.sliders[0].set_value(self.sliders[0].get_value() +
                (5 if event.direction == Gdk.ScrollDirection.UP else -5))
        return True

    def refresh_once(self):
        self.refresh()
        return False

    def refresh(self):
        if not self.pending:
            self.pending = True
            revision = self.revision
            self.pool.submit(status).add_done_callback(
                lambda task: GLib.idle_add(self.update, task.result(), revision))
        return True

    def update(self, data, revision):
        self.pending = False
        if revision != self.revision:
            return self.refresh_once()
        self.updating = True
        self.data = data
        dev = data['device']
        title = data['connection'] or dev or ('Offline preview' if not PERSONAL else 'No default route')
        symbol = 'network-wireless' if dev.startswith('wl') else 'network-wired'
        self.network_symbol = symbol if dev else 'network-offline'
        self.network.set_image(icon(self.applet_symbol or self.network_symbol))
        self.network.set_tooltip_text((title + '  ' + data['ip']).strip() +
                                      ('\nRight-click for Network settings' if self.network_applet else ''))
        volume = data['volume']
        silent = data['mute'] or not volume
        self.sound.set_image(icon('audio-volume-muted' if silent else 'audio-volume-high'))
        self.sound.set_tooltip_text('Sound unavailable' if volume is None else 'Muted' if silent else f'Volume {volume}%')
        for scale, mute in zip(self.sliders, self.mutes):
            scale.set_sensitive(volume is not None)
            mute.set_sensitive(volume is not None)
            if not self.timeout:
                scale.set_value(volume or 0)
            mute.set_active(data['mute'])
        state = power.read_power_state()
        battery = state['battery']
        self.battery.set_visible(battery['present'])
        self.battery.set_tooltip_text(power.format_battery(battery))
        if battery['present']:
            self.battery.set_image(Gtk.Image.new_from_icon_name(
                power.battery_icon_name(battery['capacity'], battery['status']), Gtk.IconSize.MENU))
        if (RUNTIME / 'power-failed').exists():
            (RUNTIME / 'power-failed').unlink(missing_ok=True)
            self.error('Power request failed. Check your login session.')
        if self.channel:
            self.publish()
            self.displays.refresh()
        if (RUNTIME / 'lock-failed').exists():
            (RUNTIME / 'lock-failed').unlink()
            self.error('Screen lock failed. Your session is still unlocked.')
        self.updating = False
        return False

    def show(self, page=0):
        self.popover.popdown()
        if self.channel and self.process.poll() is None:
            self.publish(page)
            subprocess.Popen(['wlrctl', 'toplevel', 'focus', 'app_id:LumenSettings'])
            return
        if self.channel:
            self.closed(self.channel)
        self.note = ''
        self.last = None
        self.gallery = {}
        self.networks = self.saved = []
        self.defaults = self.desktop.preferences.defaults()
        self.monospace = {'JetBrainsMonoNFM-Regular': 'JetBrains Mono Nerd Font'}
        if shutil.which('fc-list'):
            result = subprocess.run(['fc-list', ':spacing=100:weight=80:slant=0',
                                     '-f', '%{postscriptname}\t%{family[0]}\n'],
                                    capture_output=True, text=True)
            for line in sorted(result.stdout.splitlines()):
                face, _, label = line.partition('\t')
                if face and label:
                    self.monospace.setdefault(face, label)
        self.terminal = {'face': next(iter(self.monospace)), 'size': 13}
        try:
            config = json.loads(TERMINAL.read_text())
            if config['face'] in self.monospace and type(config['size']) is int and 9 <= config['size'] <= 28:
                self.terminal.update(face=config['face'], size=config['size'])
        except (KeyError, OSError, ValueError, TypeError):
            pass
        self.fonts = A.discover_font_families(self.network, current=self.appearance.state['font_family'])
        self.displays.reset()
        self.displays.refresh()
        env = dict(os.environ)
        if os.getenv('LUMEN_INSTALLED'):
            env['GNUSTEP_CONFIG_FILE'] = str(self.root / 'runtime.conf')
        binary = self.root / 'opt/LumenSettings.app/LumenSettings'
        # A private inherited stream keeps credentials off the filesystem and argv.
        with_child, child = socket.socketpair()
        with child:
            self.process = subprocess.Popen([str(binary), '-GSBackend', 'libgnustep-wayland',
                '-GSTheme', self.theme, '-GSSuppressAppIcon', 'YES'], env=env, stdin=child)
        self.channel = with_child
        threading.Thread(target=self.listen, args=(with_child,), daemon=True).start()
        self.publish(page)
        self.user_action('read', '')
        self.refresh()

    def listen(self, channel):
        try:
            with channel.makefile('rb') as inp:
                while line := inp.readline(65537):
                    if len(line) > 65536:
                        break
                    GLib.idle_add(self.dispatch, channel, json.loads(line))
        except (OSError, ValueError):
            pass
        finally:
            GLib.idle_add(self.closed, channel)

    def closed(self, channel):
        channel.close()
        if self.channel is channel:
            self.channel = self.last = None
            self.displays._on_window_closing()
            self.displays.reset()
            self.process.poll()

    def publish(self, page=None):
        if not self.channel:
            return
        prefs = self.desktop.preferences
        try:
            delay = int(IDLE.read_text()) if PERSONAL and SEAT else 600
        except (ValueError, OSError):
            delay = 600
        state = power.read_power_state()
        data = dict(self.data, **self.appearance.state, fonts=self.fonts, personal=PERSONAL, profile=self.profile,
                    terminalFonts=list(self.monospace.values()), terminalSize=self.terminal['size'],
                    terminalFace=self.terminal['face'], terminalIndex=list(self.monospace).index(self.terminal['face']),
                    inputs=self.inputs.snapshot() if self.inputs else {},
                    seat=SEAT, manager=bool(NM), accounts=bool(os.getenv('LUMEN_INSTALLED')
                    and self.desktop.accounts_panel.exists()), note=self.note, defaults=self.defaults,
                    brightness=(state['backlight'] or {}).get('percent'),
                    lid=power.format_lid(state['lid']), battery=power.format_battery(state['battery']),
                    idle=DELAYS.index(delay) if delay in DELAYS else 2,
                    idleFailed=(RUNTIME / 'idle-failed').exists(), wallpaper=self.desktop.background, gallery=self.gallery,
                    dodge=int(prefs.dodge) if self.desktop.can_dodge else None,
                    size=list(SIZES.values()).index(prefs.size), startups=prefs.startups,
                    startup=prefs.startups.index(prefs.startup), screens=self.displays.snapshot(),
                    networks=[f'{name}   {level}%   {sec or "Open"}' for (name, sec), (_, level, _) in self.networks],
                    saved=[name for name, _ in self.saved])
        if page is not None:
            data['page'] = page
        payload = json.dumps(data).encode() + b'\n'
        if self.last != payload or page is not None:
            try:
                self.channel.sendall(payload)
                self.last = payload
            except OSError:
                self.closed(self.channel)

    def wireless_task(self, key, value):
        channel = self.channel
        if key == 'scan':
            task = wifi.nearby
        elif key == 'saved':
            task = wifi.saved
        elif key == 'join':
            (_, sec), (_, _, address) = self.networks[value[0]]
            if any(tag in sec for tag in ('802.1X', 'WEP', 'OWE')):
                raise ValueError()
            task = lambda: wifi.join(address, value[1] if sec not in ('', '--') else None)
        else:
            uuid = self.saved[value][1]
            task = lambda: wifi.nm('connection', 'up' if key == 'connect' else 'delete', 'uuid', uuid)
        def finish(result):
            if self.channel is not channel:
                return
            if result.exception():
                self.note = 'NetworkManager could not finish. Check credentials or use the connection editor.'
            elif key in ('scan', 'saved'):
                setattr(self, 'networks' if key == 'scan' else 'saved', result.result())
                self.note = 'Select a network.' if result.result() else 'No networks found.'
            else:
                self.note = 'Network updated.'
                self.saved = self.networks = []
            self.refresh()
            self.publish()
        self.saved = self.networks = []
        self.note = 'Contacting NetworkManager…'
        self.pool.submit(task).add_done_callback(lambda result: GLib.idle_add(finish, result))

    def gallery_previews(self, channel, value):
        # Send just this batch. The regular settings snapshot stays small and
        # the AppKit view keeps its current editor, scroll position and focus.
        def finish(task):
            if channel is self.channel:
                try:
                    payload = json.dumps(dict(previews=task.result())).encode() + b'\n'
                    channel.sendall(payload)
                except OSError:
                    self.closed(channel)
        job = self.desktop.wall_pool.submit(self.desktop.gallery.previews, *value)
        job.add_done_callback(lambda task: GLib.idle_add(finish, task))

    def gallery_action(self, channel, action, value):
        def finish(task):
            if task.exception():
                self.note = 'Could not read or save this background. Check the file and permissions.'
            else:
                result = task.result()
                if action == 'pick' and self.desktop.background != result['current']:
                    self.desktop.background = result['current']
                    self.desktop.wall.queue_draw()
                if channel is self.channel:
                    self.gallery = result
            if channel is self.channel:
                self.publish()
        job = self.desktop.wall_pool.submit(self.desktop.gallery.request, action, value)
        job.add_done_callback(lambda task: GLib.idle_add(finish, task))

    def user_action(self, action, value):
        if not (SEAT and PERSONAL and os.getenv('LUMEN_INSTALLED') == '1') or self.profile_busy:
            return
        if action == 'password':
            try:
                subprocess.Popen(['/usr/bin/lumen-terminal'], env=dict(os.environ, LUMEN_CHANGE_PASSWORD='1'))
                self.profile['status'] = 'Follow the prompts in Terminal. Passwords stay hidden as you type.'
            except OSError:
                self.profile['status'] = 'Install lumenstep-terminal to change your password here.'
            self.publish()
            return
        self.profile_busy = True
        self.profile['busy'] = True
        self.profile['status'] = 'Loading profile…' if action == 'read' else 'Saving…'
        self.publish()

        def finish(result):
            self.profile_busy = False
            self.profile.pop('busy', None)
            try:
                self.profile = result.result()
                if action != 'read':
                    self.profile['status'] = 'Profile updated.'
            except ValueError as error:
                self.profile['status'] = str(error)
            except (OSError, GLib.Error, KeyError):
                self.profile['status'] = 'Could not access your profile. Check AccountsService and permissions.'
            if self.channel:
                self.publish()

        self.desktop.wall_pool.submit(user_profile.change, action, value).add_done_callback(
            lambda result: GLib.idle_add(finish, result))

    def dispatch(self, channel, message):
        if channel is not self.channel:
            return
        self.note = ''
        self.last = None
        a = self.appearance
        try:
            key, value = message
            if key.startswith('user.'):
                return self.user_action(key[5:], value)
            if key == 'gallery.previews':
                return self.gallery_previews(channel, value)
            if key.startswith('gallery.'):
                return self.gallery_action(channel, key[8:], value)
            if key.startswith('input.') and self.inputs:
                self.note = self.inputs.change(key[6:], value)
            elif key == 'mode':
                a.set_mode(A.VALID_MODES[value])
            elif key == 'schedule':
                if not all(re.fullmatch(r'(?:[01]\d|2[0-3]):[0-5]\d', t) for t in value):
                    raise ValueError()
                a.set_schedule(*value)
            elif key == 'accent':
                a.set_accent(A.normalize_hex(value, fallback=None))
            elif key == 'tint':
                a.set_tinted(bool(value))
            elif key == 'family':
                a.set_typography(font_family=self.fonts[value])
            elif key == 'fontSize':
                a.set_typography(font_size=value)
            elif key in ('resetFont', 'terminalFont', 'terminalSize'):
                updated = self.terminal.copy()
                if key == 'resetFont':
                    a.reset_typography()
                    updated = {'face': next(iter(self.monospace)), 'size': 13}
                elif key == 'terminalFont' and 0 <= value < len(self.monospace):
                    updated['face'] = list(self.monospace)[value]
                elif key == 'terminalSize' and 9 <= value <= 28:
                    updated['size'] = value
                else:
                    raise ValueError()
                input_devices.write(TERMINAL, json.dumps(updated).encode())
                self.terminal = updated
                self.note = 'Restart Terminal to apply its new font.'
            elif key == 'resetTheme':
                a.reset()
            elif key == 'accounts' and self.desktop.accounts_panel.exists() and os.getenv('LUMEN_INSTALLED'):
                self.desktop.online_accounts()
            elif key == 'lock' and SEAT:
                self.lock()
            elif key == 'idle' and SEAT and PERSONAL:
                IDLE.write_text(str(DELAYS[value]) + '\n')
                self.request(b'idle')
            elif key == 'brightness' and SEAT and PERSONAL and 1 <= value <= 100:
                self.request(f'brightness {value}'.encode())
                GLib.timeout_add(450, self.refresh_once)
                return
            elif key == 'suspend' and SEAT and PERSONAL:
                self.request(b'suspend')
            elif key.startswith(('sink.', 'source.')) and AUDIO:
                return self.change(*audio_request(self.data, key, value))
            elif key == 'wireless' and NM:
                return self.change('nmcli', 'radio', 'wifi', 'on' if value else 'off')
            elif key == 'editor' and NM:
                subprocess.Popen(['nm-connection-editor'])
            elif key in ('scan', 'saved', 'join', 'connect', 'forget') and NM:
                self.wireless_task(key, value)
            elif key.startswith('display.'):
                self.displays.edit(key[8:], value)
            else:
                prefs = self.desktop.preferences
                prefs.update(key, value)
                if key in prefs.choices:
                    self.defaults = prefs.defaults()
        except (TypeError, ValueError, KeyError, IndexError, OSError, GLib.Error, D.DisplayError):
            self.note = 'Could not apply this setting. Check the value and availability.'
        self.publish()


class ShellAppearance(A.AppearancePane):
    """Keep toolkit publishing and the automatic schedule independent of the window."""
    def apply(self, *, persist=True):
        prior = self._last_applied_scheme
        result = super().apply(persist=persist)
        if self._last_applied_scheme != prior:
            dark = self._last_applied_scheme == 'dark'
            try:
                if SEAT and not os.getenv('LUMEN_INSTALLED'):
                    with socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM) as channel:
                        channel.settimeout(.25)
                        channel.sendto(b'dark' if dark else b'light', str(RUNTIME/'seat-control'))
                else:
                    input_devices.set_dark(RUNTIME, dark)
            except OSError as error:
                print('Could not refresh title bars:', error, flush=True)
        return result

    def _build_appearance_ui(self): pass
    def _sync_appearance_widgets(self): pass
    def _refresh_live_previews(self, palette): pass
    def _update_schedule_note(self): pass


class Outputs(D.DisplaysPane):
    """Use the validated display transaction and watchdog without GTK controls."""
    def _build_ui(self): self.message = ''
    def _connect_lifecycle_signals(self): pass
    def _sync_ui_from_draft(self): pass
    def _update_action_buttons(self): pass
    def _clear_banner(self): self.message = ''
    def _show_banner(self, text, **kwargs): self.message = text

    def reset(self):
        self._revision += 1
        self.live_outputs, self.draft_outputs = [], []
        self.selected_name = None
        self.message = ''

    def _set_unavailable_state(self):
        self.live_outputs, self.draft_outputs = [], []
        self.changed()

    def _apply_queried_outputs(self, outputs, revision, **kwargs):
        if self._confirming:
            return
        if not D.outputs_equivalent(outputs, self.live_outputs) or D.hardware_signature(outputs) != D.hardware_signature(self.live_outputs):
            self.live_outputs = outputs
            self.draft_outputs = [o.clone() for o in outputs]
            self.selected_name = next((o.name for o in outputs if o.enabled), None)
            self.message = ''
        self.changed()

    def _begin_confirmation(self):
        self._confirming = True
        self._confirm_deadline = time.monotonic() + self.confirm_seconds
        self._confirm_remaining = self.confirm_seconds
        self._confirm_timer_id = GLib.timeout_add(250, self.tick)

    def tick(self):
        running = self._on_confirm_tick()
        self.changed()
        return running

    def snapshot(self):
        outputs = self.draft_outputs
        item = self.get_draft_output(self.selected_name)
        data = dict(message=self.message, seconds=self._confirm_remaining if self._confirming else 0)
        if item:
            modes = item.modes
            scales = list(D.SCALE_PRESETS)
            scale = next((i for i, s in enumerate(scales) if abs(s - item.scale) < 1e-3), None)
            if scale is None:
                scales = sorted(scales + [item.scale])
                scale = scales.index(item.scale)
            data.update(names=[o.display_title() for o in outputs], selected=outputs.index(item),
                        enabled=item.enabled, scales=scales, scale=scale,
                        modes=[f'{m.width} × {m.height}   {m.refresh:.2f} Hz' for m in modes],
                        mode=next((i for i,m in enumerate(modes) if m == item.active_mode()), -1),
                        transforms=list(D.VALID_TRANSFORMS), transform=D.VALID_TRANSFORMS.index(item.transform),
                        positions=[(o.name, o.x, o.y, *o.logical_size()) for o in outputs if o.enabled],
                        dirty=self.has_unsaved_changes())
        return data

    def edit(self, key, value):
        if self._confirming:
            if key == 'keep':
                self.confirm_changes()
            elif key == 'revert':
                self._revert_changes()
            return
        outputs = self.draft_outputs
        item = self.get_draft_output(self.selected_name)
        if key == 'select':
            self.selected_name = outputs[value].name
        elif key == 'reset':
            self.draft_outputs = [o.clone() for o in self.live_outputs]
            self.message = ''
        elif key == 'apply':
            self.refresh(sync=True)
            if self.has_unsaved_changes():
                self.apply_changes()
        elif item:
            if key == 'enable':
                if not value and sum(o.enabled for o in outputs) <= 1:
                    self.message = 'Keep at least one display enabled.'
                    return
                item.enabled = bool(value)
                if value:
                    item.current_mode = item.active_mode()
                    D.move_monitor_direction(item.name, 'right', outputs)
            elif key == 'mode':
                item.current_mode = item.modes[value]
            elif key == 'scale':
                item.scale = self.snapshot()['scales'][value]
            elif key == 'transform':
                item.transform = D.VALID_TRANSFORMS[value]
            elif key == 'move':
                D.move_monitor_direction(item.name, value, outputs)
                return
            D.repack_monitors(outputs, item.name if item.enabled else None)
