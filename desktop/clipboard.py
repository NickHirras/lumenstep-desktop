# SPDX-License-Identifier: GPL-2.0-or-later
"""Shell controls only. Clipboard bytes never enter the shell or Settings."""
import os
from pathlib import Path
import socket
import subprocess

from gi.repository import Gio, GLib
from input_devices import write


class Clipboard:
    def __init__(self, desktop, root, out, theme, personal):
        self.desktop = desktop
        self.trigger = out / 'show-clipboard'
        self.profile = Path(os.getenv('XDG_CONFIG_HOME', Path.home()/'.config')) / 'lumenstep-clipboard'
        self.personal = personal
        self.enabled = self.available = False
        self.images = True
        self.error = ''
        self.channel = None
        self.command = [str(root/'opt/LumenClipboard.app'/name)
                        for name in ('clipboard-seat', 'LumenClipboard')]
        self.command += ['-GSBackend', 'libgnustep-wayland', '-GSTheme', theme,
                         '-GSSuppressAppIcon', 'YES', '-NSInterfaceStyleDefault', 'NSWindows95InterfaceStyle']
        self.env = os.environ.copy()
        if os.getenv('LUMEN_INSTALLED'):
            self.env['GNUSTEP_CONFIG_FILE'] = str(root/'runtime.conf')
        if personal:
            try:
                profile = self.profile.read_bytes()
                self.enabled = profile in (b'on\n', b'on-text\n')
                self.images = profile in (b'on\n', b'off\n')
            except OSError:
                pass
        try:
            self.monitor = Gio.File.new_for_path(str(out)).monitor_directory(0, None)
            self.monitor.connect('changed', self.request)
        except GLib.Error:
            self.monitor = None  # Keep menu and Settings access.
        self.start()

    def start(self):
        parent, child = socket.socketpair(type=socket.SOCK_SEQPACKET)
        try:
            with child:
                self.process = subprocess.Popen(self.command, stdin=child, env=self.env,
                                                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        except OSError:
            parent.close()
            return
        self.channel = parent
        GLib.io_add_watch(parent.fileno(), GLib.PRIORITY_DEFAULT, GLib.IO_IN | GLib.IO_HUP, self.receive)
        self.send(self.mode())

    def send(self, command):
        try:
            if self.channel:
                self.channel.send(command, socket.MSG_DONTWAIT)
        except OSError:
            self.channel.close()
            self.process.terminate()
            self.channel = None
            self.available = False

    def receive(self, *_):
        if not self.channel:
            return False
        try:
            event = self.channel.recv(16)
        except OSError:
            event = b''
        if not event:
            self.available = False
            self.channel.close()
            self.channel = None
            self.process.poll()
        elif event == b'paste':
            self.restore(self.channel, self.target)
        elif event == b'ready':
            self.available = True
        elif event in (b'1', b'0'):
            self.set_enabled(event == b'1')
        self.desktop.settings.publish()
        return bool(event)

    def mode(self):
        if self.enabled:
            return b'2' if self.images else b'1'
        return b'0' if self.images else b'T'

    def set_images(self, value):
        if value not in (0, 1):
            raise ValueError()
        self.images = bool(value)
        self.set_enabled(self.enabled)

    def set_enabled(self, value):
        if value not in (0, 1) or (value and not self.available):
            raise ValueError()
        self.error = ''
        try:
            if self.personal:
                on, off = (b'on\n', b'off\n') if self.images else (b'on-text\n', b'off-text\n')
                write(self.profile, on if value else off)
        except OSError:
            self.error = 'Couldn’t save this setting. Check your home folder permissions.'
            value = False
        self.enabled = bool(value)
        self.send(b'!' if self.error else self.mode())

    def request(self, monitor, file, other, event):
        if file.get_basename() == self.trigger.name:
            try:
                self.trigger.unlink()
            except OSError:
                return
            self.show()

    @staticmethod
    def focused(windows):
        return next(((w['id'], w.get('pid', 0)) for w in windows or () if w.get('focused')), None)

    def restore(self, channel, target):
        switcher = self.desktop.switcher

        def validate(windows):
            if channel is self.channel:
                self.send(b'Y' if target and self.focused(windows) == target else b'N')

        def changed(windows):
            if not any(w.get('app_id') == 'LumenClipboard' for w in windows):
                switcher.remove_windows_listener(changed)
                GLib.source_remove(timeout)
                switcher.snapshot_session(validate)

        def expired():
            switcher.remove_windows_listener(changed)
            validate(None)
            return False

        timeout = GLib.timeout_add(750, expired)
        switcher.add_windows_listener(changed)

    def show(self):
        if not self.channel:
            self.start()
        if not self.channel:
            self.desktop.settings.show('clipboard')
            return

        def opened(windows):
            self.target = self.focused(windows)
            pid = self.target[1] if self.target else 0
            output = next((w.get('output') for w in windows or () if w.get('focused')), None)
            monitor, width = self.desktop.switcher._resolve_monitor(output)
            height = monitor.get_geometry().height if monitor else 0
            self.send(f'O{pid} {width} {height}'.encode())

        self.desktop.switcher.snapshot_session(opened)
