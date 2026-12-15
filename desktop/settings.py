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
from displays import DisplaysPane
from power import PowerPane
from wifi import Picker
from appearance import AppearancePane

SEAT = 'LUMEN_LOGIN' in os.environ
PERSONAL = 'LUMEN_PERSONAL' in os.environ
RUNTIME = Path(os.getenv('LUMEN_RUN', os.environ['XDG_RUNTIME_DIR']))
IDLE = Path.home() / '.config/lumenstep-idle'
DELAYS = (60, 300, 600, 900, 1800)
NM = PERSONAL and SEAT and 'DBUS_SYSTEM_BUS_ADDRESS' in os.environ and shutil.which('nmcli')
AUDIO = PERSONAL and SEAT and ('LUMEN_INSTALLED' in os.environ or 'PULSE_SERVER' in os.environ)


def command(*args):
    return subprocess.check_output(args, text=True, errors='replace', timeout=5,
        stderr=subprocess.PIPE, env=dict(os.environ, LC_ALL='C.UTF-8', NO_COLOR='1')).strip()


def status():
    data = dict(device='', ip='', gateway='', connection='', internet='Unknown', wireless=None,
                volume=None, mute=False, sink='')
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
        try:
            sink = command('pactl', 'get-default-sink')
            for output in json.loads(command('pactl', '--format=json', 'list', 'sinks')):
                if output['name'] == sink:
                    channel = next(iter(output['volume'].values()))
                    data.update(volume=round(channel['value'] * 100 / 65536),
                                sink=output.get('description') or sink, mute=output['mute'])
                    break
        except (OSError, subprocess.SubprocessError, ValueError, StopIteration, KeyError):
            pass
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
    def __init__(self, bar):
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
        #preferences {background:#f3f5f9; color:#192237; font:14px Inter;}
        #preferences .sidebar {background:#e6ebf3; padding:18px 10px;}
        #preferences .sidebar row {border-radius:8px; padding:10px 12px; margin:2px 0;}
        #preferences .sidebar row:selected {background:#1766d8; color:white;}
        #preferences .heading {font:bold 24px Inter; margin:0 0 4px;}
        #preferences .note {color:#596782; font:13px Inter;}
        #setting-row {background:white; border:1px solid #e1e6ed; border-radius:10px; padding:12px 16px;}
        #preferences button {background:#e8effa; color:#1758b7; border:0; border-radius:7px;
            box-shadow:none; text-shadow:none; padding:6px 12px;}
        #preferences button:hover {background:#dae6fd;}
        #preferences button:checked {background:#1766d8; color:white;}
        #preferences scale highlight, #preferences switch:checked {background:#1766d8;}
        """)
        Gtk.StyleContext.add_provider_for_screen(Gdk.Screen.get_default(), css, 801)
        self.window = Gtk.Window(title='System Settings')
        self.window.set_name('preferences')
        self.window.set_default_size(790, 495)
        self.window.connect('delete-event', lambda w, *_: w.hide_on_delete())
        body = Gtk.Box()
        self.window.add(body)
        self.side = Gtk.ListBox()
        self.side.get_style_context().add_class('sidebar')
        self.side.set_size_request(198, -1)
        sidebar = Gtk.Box(orientation=Gtk.Orientation.VERTICAL)
        body.pack_start(sidebar, False, False, 0)
        self.search = Gtk.SearchEntry()
        self.search.set_placeholder_text('Search settings')
        self.search.set_size_request(170, -1)
        self.search.set_width_chars(12)
        self.search.set_max_width_chars(15)
        self.search.set_margin_start(10)
        self.search.set_margin_end(10)
        self.search.set_margin_bottom(12)
        self.keywords = []
        scroll = Gtk.ScrolledWindow()
        scroll.set_policy(Gtk.PolicyType.NEVER, Gtk.PolicyType.AUTOMATIC)
        scroll.add(self.side)
        sidebar.pack_start(scroll, True, True, 0)
        sidebar.pack_end(self.search, False, False, 0)
        self.search.connect('search-changed', self.filter_pages)
        self.search.connect('stop-search', lambda entry: entry.set_text(''))
        self.side.set_filter_func(self.matches)
        self.window.connect('key-press-event', self.search_shortcut)
        self.stack = Gtk.Stack()
        body.pack_start(self.stack, True, True, 0)
        self.side.connect('row-selected', self.select)
        network = self.page('Network', 'network-wired', 'Connection details for this session')
        self.net = {}
        for title in ('Connection', 'IPv4 address', 'Gateway', 'Internet'):
            self.net[title] = row(network, title, label('Checking…', 'note'))
        self.wifi = row(network, 'Wi-Fi', Gtk.Switch())
        self.wifi.connect('notify::active', self.wireless)
        if NM:
            network.pack_start(button("Wi-Fi networks…", lambda: Picker(self.window, self.refresh_once)), False, False, 0)
        if NM and shutil.which('nm-connection-editor'):
            network.pack_start(button('Manage connections…',
                lambda: subprocess.Popen(['nm-connection-editor'])), False, False, 0)
        sound = self.page('Sound', 'audio-volume-high', 'Output volume and mute')
        self.output = row(sound, 'Output', label('Checking…', 'note'))
        self.audio_controls(sound)
        sound.pack_start(label('Scroll over the speaker in the panel to adjust volume.', 'note'), False, False, 0)
        security = self.page('Lock Screen', 'system-lock-screen',
            'Use your Linux account password to unlock.' if SEAT else
            'This desktop runs in a window. Lock the host computer to secure your session.')
        intervals = Gtk.Box(spacing=3)
        try:
            current = int(IDLE.read_text()) if SEAT and PERSONAL else 600
        except (OSError, ValueError):
            current = 600
        first = None
        for value in DELAYS:
            option = Gtk.RadioButton.new_with_label_from_widget(first, str(value // 60))
            if first is None:
                first = option
            option.set_mode(False)
            option.set_active(value == (current if current in DELAYS else 600))
            option.connect('toggled', self.delay_changed, value)
            intervals.pack_start(option, False, False, 0)
        intervals.set_sensitive(SEAT and PERSONAL)
        row(security, 'Idle time in minutes', intervals)
        lock = row(security, 'Super + L', button('Lock now', self.lock))
        lock.set_sensitive(SEAT)
        self.warning = label('', 'note')
        security.pack_start(self.warning, False, False, 0)
        self.sound = self.indicator(bar, 'audio-volume-high', 'Sound', self.quick_sound)
        self.sound.add_events(Gdk.EventMask.SCROLL_MASK)
        self.sound.connect('scroll-event', self.scroll)
        self.network = self.indicator(bar, 'network-wired', 'Network', self.show)
        displays = self.page('Displays', 'video-display', 'Resolution, scale and arrangement')
        self.displays = DisplaysPane(displays, self.window, SEAT and PERSONAL)
        if SEAT and PERSONAL:
            self.displays.restore()
        appearance = self.page('Appearance', 'applications-graphics', 'Choose colors and schedule light and dark modes')
        self.appearance = AppearancePane(appearance, self.window, PERSONAL)
        fonts = self.page('Typography', 'preferences-desktop-font', 'Font and text size for the desktop shell')
        self.appearance.build_typography(fonts)
        power_index = len(self.stack.get_children())
        power = self.page('Power', 'battery-good', 'Battery, brightness and sleep')
        self.power = PowerPane(power, self.window, bar, lambda: self.show(power_index), SEAT and PERSONAL)
        self.popover = Gtk.Popover.new(self.sound)
        quick = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=8, margin=12)
        self.popover.add(quick)
        self.audio_controls(quick)
        quick.pack_start(button('Sound settings…', lambda: self.show(1)), False, False, 0)
        self.refresh()
        GLib.timeout_add_seconds(4, self.refresh)

    def indicator(self, bar, symbol, title, action):
        b = Gtk.Button(image=icon(symbol))
        b.get_style_context().add_class('indicator')
        b.set_tooltip_text(title)
        b.get_accessible().set_name(title)
        b.connect('clicked', lambda *_: action())
        bar.pack_end(b, False, False, 0)
        return b

    def page(self, title, symbol, hint):
        link = Gtk.Box(spacing=10)
        link.pack_start(icon(symbol), False, False, 0)
        link.pack_start(label(title), False, False, 0)
        synonyms = {'Network': 'wifi wi-fi internet wireless ethernet', 'Sound': 'speaker audio mute',
                    'Lock Screen': 'password security idle timer', 'Power': 'battery brightness sleep suspend',
                    'Displays': 'monitor refresh rotation scaling', 'Desktop & Dock': 'icons wallpaper startup',
                    'Default Apps': 'associations files links browser', 'Appearance': 'light dark color accent tint schedule automatic'}
        self.keywords.append(f'{title} {hint} {synonyms.get(title, "")}'.casefold())
        self.side.add(link)
        box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=10, margin=26)
        box.pack_start(label(title, 'heading'), False, False, 0)
        box.pack_start(label(hint, 'note'), False, False, 4)
        if title == 'Displays':
            # The arrangement pane keeps its apply and reset buttons outside its own scroller.
            self.stack.add_named(box, title)
        else:
            viewport = Gtk.ScrolledWindow()
            viewport.set_policy(Gtk.PolicyType.NEVER, Gtk.PolicyType.AUTOMATIC)
            viewport.add(box)
            self.stack.add_named(viewport, title)
        return box

    def search_shortcut(self, window, event):
        if event.state & Gdk.ModifierType.CONTROL_MASK and event.keyval == Gdk.KEY_f:
            self.search.grab_focus()
            self.search.select_region(0, -1)
            return True
        return False

    def matches(self, item):
        return self.search.get_text().strip().casefold() in self.keywords[item.get_index()]

    def filter_pages(self, entry):
        self.side.invalidate_filter()
        if entry.get_text().strip():
            match = next((r for r in self.side.get_children() if self.matches(r)), None)
            if match:
                self.side.select_row(match)
            entry.set_icon_from_icon_name(Gtk.EntryIconPosition.PRIMARY,
                                          'edit-find-symbolic' if match else 'dialog-warning-symbolic')
            entry.set_tooltip_text(None if match else 'No matching settings')
        else:
            entry.set_icon_from_icon_name(Gtk.EntryIconPosition.PRIMARY, 'edit-find-symbolic')
            entry.set_tooltip_text(None)

    def select(self, side, item):
        if item:
            self.stack.set_visible_child(self.stack.get_children()[item.get_index()])
            if os.getenv('LUMEN_SESSION_TEST'):
                (Path(os.getenv('LUMEN_OUT', '/out')) / 'settings-page').write_text(self.stack.get_visible_child_name())
            if self.stack.get_visible_child_name() == 'Displays':
                self.displays.refresh()
            elif self.stack.get_visible_child_name() == 'Power':
                self.power.refresh()

    def show(self, page=0):
        self.popover.popdown()
        self.search.set_text('')
        self.side.invalidate_filter()
        self.window.show_all()
        self.side.select_row(self.side.get_row_at_index(page))
        self.window.present()
        self.refresh()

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

    def delay_changed(self, option, value):
        if option.get_active():
            IDLE.write_text(str(value)+'\n')
            self.request(b'idle')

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

    def wireless(self, switch, _):
        if not self.updating:
            self.change('nmcli', 'radio', 'wifi', 'on' if switch.get_active() else 'off')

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
        self.network.set_image(icon(symbol if dev else 'network-offline'))
        self.network.set_tooltip_text(title + '  ' + data['ip'])
        for key, value in zip(self.net, (title, data['ip'], data['gateway'] or 'No default route', data['internet'] if dev else 'Offline')):
            self.net[key].set_text(value or 'Unavailable')
        self.wifi.get_parent().set_no_show_all(data['wireless'] is None)
        self.wifi.get_parent().set_visible(data['wireless'] is not None)
        if data['wireless'] is not None:
            self.wifi.get_parent().show_all()
        self.wifi.set_sensitive(data['wireless'] is not None)
        self.wifi.set_active(bool(data['wireless']))
        volume = data['volume']
        silent = data['mute'] or not volume
        self.sound.set_image(icon('audio-volume-muted' if silent else 'audio-volume-high'))
        self.sound.set_tooltip_text('Sound unavailable' if volume is None else 'Muted' if silent else f'Volume {volume}%')
        self.output.set_text('No audio server' if volume is None else
                             'Virtual output' if data['sink'] == 'auto_null' else data['sink'])
        for scale, mute in zip(self.sliders, self.mutes):
            scale.set_sensitive(volume is not None)
            mute.set_sensitive(volume is not None)
            if not self.timeout:
                scale.set_value(volume or 0)
            mute.set_active(data['mute'])
        self.warning.set_text('Automatic lock unavailable' if (RUNTIME / 'idle-failed').exists() else '')
        if (RUNTIME / 'lock-failed').exists():
            (RUNTIME / 'lock-failed').unlink()
            self.error('Screen lock failed. Your session is still unlocked.')
        self.updating = False
        return False
