# SPDX-License-Identifier: GPL-2.0-or-later
"""Private bridge for the opt-in AppKit layers in the disposable desktop."""
import base64
from contextlib import suppress
from io import BytesIO
import json
import queue
import socket
import subprocess
import threading
import time

import cairo
from gi.repository import GLib

import backgrounds
from art import icon, wallpaper


def png(surface):
    buffer = BytesIO()
    surface.write_to_png(buffer)
    return buffer.getvalue()


class NativeLayers:
    def __init__(self, desktop, pinned, theme):
        self.desktop = desktop
        self.pinned = list(pinned)
        self.sizes = {}
        self.background = desktop.background
        self.signature = None
        self.pending = queue.Queue(maxsize=32)
        self.last_reply = time.monotonic()
        self.channel, child = socket.socketpair()
        try:
            with child:
                self.process = subprocess.Popen([
                    '/opt/LumenShell.app/LumenShell', '-GSBackend', 'libgnustep-wayland',
                    '-GSTheme', theme, '-GSSuppressAppIcon', 'YES'], stdin=child)
        except OSError:
            self.channel.close()
            raise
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
        if kind == 'size':
            output = message['output']
            size = message['width'], message['height']
            if min(size) < 1 or max(size) > 16384 or size[0] * size[1] > 40000000:
                self.failed()
                return
            self.sizes[output] = size
            self.render(output, size)
        elif kind == 'removed':
            self.sizes.pop(message['output'], None)
        elif kind == 'activate':
            key = message.get('key')
            if key in self.pinned:
                self.desktop._activate_dock_app(key)
            elif key in self.desktop._transient_windows:
                self.desktop._activate_transient_app(key)

    def render(self, output, size):
        name = self.background

        def asset():
            try:
                image = backgrounds.render(name, *size)
            except backgrounds.ERRORS:
                image = wallpaper(*size, False)
            return png(image)

        def ready(job):
            if (self.desktop.layers is self and self.background == name
                    and self.sizes.get(output) == size):
                if job.exception():
                    self.failed()
                else:
                    self.send('wallpaper', job.result(), output=output, width=size[0], height=size[1])

        job = self.desktop.wall_pool.submit(asset)
        job.add_done_callback(lambda job: GLib.idle_add(ready, job))

    def update_wallpaper(self):
        self.background = self.desktop.background
        for output, size in self.sizes.items():
            self.render(output, size)

    def dock(self):
        d = self.desktop
        appearance = d.settings.appearance
        running = [k for k in self.pinned if k in d.apps or d._dock_windows.get(k)]
        signature = (tuple(d._transient_order), running, d.preferences.size, d.preferences.dodge,
                     appearance.effective_scheme(), appearance.effective_accent(), appearance.state['tinted'])
        if self.signature == signature:
            return
        self.signature = signature
        palette = appearance.effective_palette()
        tiles = []
        for key in self.pinned + d._transient_order:
            if key in self.pinned:
                image = cairo.ImageSurface(cairo.FORMAT_ARGB32, 52, 52)
                icon(cairo.Context(image), key)
                title = key
            else:
                meta = d._transient_meta[key]
                resolver = d.switcher.resolver
                title = resolver.display_name(meta['app_id'], meta['title'], meta['instance'])
                image = resolver.icon_surface(meta['app_id'], title, 52, 1, meta['instance'])
            tiles.append(dict(key=key, title=title, image=base64.b64encode(png(image)).decode(),
                              running=key in running or key not in self.pinned))
        self.send('dock', tiles=tiles, pinned=len(self.pinned), size=d.preferences.size,
                  dodge=d.preferences.dodge, fill=palette['dock_fill'], border=palette['dock_rim'],
                  dark=palette['scheme'] == 'dark')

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
        self.dock()

    def failed(self):
        if self.desktop.layers is self:
            print('AppKit layers unavailable, restoring GTK surfaces', flush=True)
            self.desktop.layers = None
            self.stop()
            for view in self.desktop.views.values():
                view.wall.show_all()
                self.desktop.build_dock(view)

    def stop(self):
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
