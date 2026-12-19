# SPDX-License-Identifier: GPL-2.0-or-later
"""Private bridge for the opt-in AppKit layers."""
from contextlib import suppress
from io import BytesIO
import json
import os
import queue
import socket
import subprocess
import threading
import time

import cairo
from gi.repository import GLib

import backgrounds
from native_controls import NativeControls
from native_panel import NativePanel
from native_dialogs import NativeDialogs
from native_launcher import NativeLauncher
from art import wallpaper


def png(surface):
    buffer = BytesIO()
    surface.write_to_png(buffer)
    return buffer.getvalue()


class NativeLayers:
    def __init__(self, desktop, theme, root, programs):
        self.desktop = desktop
        self.programs = programs
        self.controls = NativeControls(self)
        self.dialogs = NativeDialogs(self)
        self.launcher = NativeLauncher(self)
        self.sizes = {}
        self.scales = {}
        self.background = desktop.background
        self.pending = queue.Queue(maxsize=32)
        self.last_reply = time.monotonic()
        env = os.environ.copy()
        if (root / 'runtime.conf').is_file():
            env['GNUSTEP_CONFIG_FILE'] = str(root / 'runtime.conf')
        self.channel, child = socket.socketpair()
        try:
            with child:
                self.process = subprocess.Popen([
                    str(root / 'opt/LumenShell.app/LumenShell'), '-GSBackend', 'libgnustep-wayland',
                    # Cairo's hinted advances differ between the logical
                    # layout and 2x layer buffers, leaving gaps between runs.
                    '-GSFontHinting', '17', '-GSTheme', theme, '-GSSuppressAppIcon', 'YES'], stdin=child, env=env)
        except OSError:
            self.channel.close()
            raise
        self.panel = NativePanel(self)
        threading.Thread(target=self.listen, daemon=True).start()
        threading.Thread(target=self.write, daemon=True).start()

    def listen(self):
        try:
            with self.channel.makefile('rb') as stream:
                while line := stream.readline(8193):
                    if len(line) > 8192:
                        break
                    GLib.idle_add(self.dispatch, json.loads(line))
        except (ValueError, OSError):
            pass
        finally:
            GLib.idle_add(self.failed)

    def write(self):
        # Never block the GTK service loop on an image or a stalled child.
        try:
            while packet := self.pending.get():
                message, data = packet
                self.channel.sendall(json.dumps(message).encode() + b'\n')
                if data:
                    self.channel.sendall(data)
        except OSError:
            GLib.idle_add(self.failed)

    def send(self, kind, data=b'', **fields):
        try:
            self.pending.put_nowait((dict(kind=kind, length=len(data), **fields), data))
        except queue.Full:
            GLib.idle_add(self.failed)

    def dispatch(self, message):
        if self.desktop.layers is not self:
            return
        self.last_reply = time.monotonic()
        kind = message.get('kind')
        if kind.startswith('panel'):
            self.panel.dispatch(message)
        elif kind in ('mediaControls', 'controlCapture', 'powerControls'):
            self.controls.dispatch(message)
        elif kind == 'calendarControls':
            self.desktop.clock_popover.dispatch_native(message)
        elif kind.startswith('dialog'):
            self.dialogs.dispatch(message)
        elif kind == 'size':
            output = message['output']
            size = message['width'], message['height']
            scale = message.get('scale', 1)
            if (not 1 <= scale <= 4 or min(size) < 1 or max(size) * scale > 16384
                    or size[0] * size[1] * scale**2 > 40000000):
                self.failed()
                return
            self.scales[output] = scale
            self.sizes[output] = size
            self.dock()
            self.render(output, size)
        elif kind == 'removed':
            self.sizes.pop(message['output'], None)
            self.scales.pop(message['output'], None)
            self.dock()
        elif kind in ('activate', 'reorder') or kind.startswith('launcher'):
            self.launcher.dispatch(message)

    def render(self, output, size):
        name = self.background
        scale = self.scales[output]
        pixels = tuple(n * scale for n in size)

        def asset():
            try:
                image = backgrounds.render(name, *pixels)
            except backgrounds.ERRORS:
                image = wallpaper(*pixels, False)
            return png(image)

        def ready(job):
            if (self.desktop.layers is self and self.background == name
                    and self.sizes.get(output) == size and self.scales.get(output) == scale):
                if job.exception():
                    self.failed()
                else:
                    self.send('wallpaper', job.result(), output=output, width=size[0], height=size[1], scale=scale)

        job = self.desktop.wall_pool.submit(asset)
        job.add_done_callback(lambda job: GLib.idle_add(ready, job))

    def update_wallpaper(self):
        self.background = self.desktop.background
        for output, size in self.sizes.items():
            self.render(output, size)

    def dock(self):
        self.launcher.dock()

    def show_osd(self, state, timeout):
        from media_keys import _load_symbolic_surface, _draw_fallback_icon
        appearance = self.desktop.settings.appearance
        p = appearance.effective_palette()
        tint = p['fg_secondary' if state.muted else 'fg_primary']
        color = (*[v / 255 for v in tint], 1.0)
        image = _load_symbolic_surface(state.icon, 32, 1, color)
        if image is None:
            image = cairo.ImageSurface(cairo.FORMAT_ARGB32, 32, 32)
            _draw_fallback_icon(cairo.Context(image), state.icon, 0, 0, 32, color)
        self.send('osd', png(image), title=state.title, value=state.value_text, level=state.level,
                  subtitle=state.subtitle, font=appearance.state['font_family'], timeout=timeout,
                  surface=(*p['card_bg'], 1), border=(*p['card_border'], .8),
                  ink=(*p['fg_primary'], 1), muted=(*p['fg_secondary'], 1),
                  accent=(*p['fg_secondary' if state.muted else 'accent'], .55 if state.muted else 1))

    def tick(self):
        if time.monotonic() - self.last_reply > 8:
            self.failed()
            return
        self.send('ping')
        self.controls.tick()
        self.panel.tick()
        self.dock()

    def failed(self):
        if self.desktop.layers is self:
            print('AppKit layers unavailable, restoring GTK surfaces', flush=True)
            self.desktop.layers = None
            self.stop()
            self.dialogs.fallback()
            self.controls.fallback()
            for view in self.desktop.views.values():
                self.desktop.global_menu.attach(view.commands)
                view.panel.show_all()
                view.wall.show_all()
                getattr(self.desktop, "launcher", self.desktop).build_dock(view)

    def stop(self):
        self.panel.stop()
        with suppress(OSError):
            self.channel.shutdown(socket.SHUT_RDWR)
        self.channel.close()
        # Wake the writer even if the peer went away while the queue was idle.
        with suppress(queue.Full):
            self.pending.put_nowait(None)
        try:
            self.process.wait(timeout=.25)
        except subprocess.TimeoutExpired:
            self.process.kill()
            self.process.wait()
