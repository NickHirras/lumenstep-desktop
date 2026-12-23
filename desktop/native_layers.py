# SPDX-License-Identifier: GPL-2.0-or-later
"""Private bridge for the opt-in AppKit layers."""
from contextlib import suppress
from io import BytesIO
import json
import os
import queue
import signal
import socket
import subprocess
import threading
import time

import cairo
from gi.repository import Gio, GLib

import backgrounds
from native_controls import NativeControls
from native_panel import NativePanel
from native_dialogs import NativeDialogs
from native_launcher import NativeLauncher
from art import wallpaper

HEARTBEAT_TIMEOUT_SECONDS = 8.0
TICK_STALL_SECONDS = 2.5
WAKE_GRACE_SECONDS = 15.0
QUEUE_MAXSIZE = 256
MAX_WAKE_RESTARTS = 2
WAKE_RESTART_WINDOW_SECONDS = 60.0
WAKE_RESTART_DELAY_MS = 250
LOGIN1_SERVICE = 'org.freedesktop.login1'
LOGIN1_PATH = '/org/freedesktop/login1'
LOGIN1_MANAGER = 'org.freedesktop.login1.Manager'


def png(surface):
    buffer = BytesIO()
    surface.write_to_png(buffer)
    return buffer.getvalue()


class NativeLayers:
    def __init__(self, desktop, theme, root, programs, *, clock=time.monotonic, system_bus=None):
        self.desktop = desktop
        self.theme = theme
        self.root = root
        self.programs = programs
        self.clock = clock
        self.controls = NativeControls(self)
        self.dialogs = NativeDialogs(self)
        self.launcher = NativeLauncher(self)
        self.sizes = {}
        self.scales = {}
        self.background = desktop.background
        self.pending = None
        self.channel = None
        self.process = None
        self._io_threads = ()
        self.generation = 0
        self.sleeping = False
        self.recovering = False
        self._stopped = False
        self._recover_timer = 0
        self._wake_restarts = []
        self._system_bus = None
        self._sleep_sub = 0
        now = self.clock()
        self.last_reply = now
        self.last_tick = now
        self.awaiting_ping = False
        self.silence = 0.0
        self.grace_until = 0.0
        self._start_helper()
        self.panel = NativePanel(self)
        self._subscribe_sleep(system_bus)

    def _helper_env(self):
        env = os.environ.copy()
        if (self.root / 'runtime.conf').is_file():
            env['GNUSTEP_CONFIG_FILE'] = str(self.root / 'runtime.conf')
        return env

    def _start_helper(self):
        self.generation += 1
        gen = self.generation
        pending = queue.Queue(maxsize=QUEUE_MAXSIZE)
        channel, child = socket.socketpair()
        try:
            with child:
                process = subprocess.Popen([
                    str(self.root / 'opt/LumenShell.app/LumenShell'), '-GSBackend', 'libgnustep-wayland',
                    # Cairo's hinted advances differ between the logical
                    # layout and 2x layer buffers, leaving gaps between runs.
                    '-GSFontHinting', '17', '-GSTheme', self.theme, '-GSSuppressAppIcon', 'YES'],
                    stdin=child, env=self._helper_env())
        except OSError:
            channel.close()
            raise
        now = self.clock()
        self.pending = pending
        self.channel = channel
        self.process = process
        self.last_reply = now
        self.last_tick = now
        self.awaiting_ping = False
        self.silence = 0.0
        reader = threading.Thread(target=self.listen, args=(gen, channel), daemon=True)
        writer = threading.Thread(target=self.write, args=(gen, channel, pending), daemon=True)
        self._io_threads = (reader, writer)
        reader.start()
        writer.start()

    def _stop_helper(self):
        channel, pending, process, threads = (
            self.channel, self.pending, self.process, self._io_threads
        )
        self.channel = None
        self._io_threads = ()
        if channel is not None:
            with suppress(OSError):
                channel.shutdown(socket.SHUT_RDWR)
            channel.close()
        # Wake the writer even if the peer went away while the queue was idle.
        if pending is not None:
            with suppress(queue.Full):
                pending.put_nowait(None)
        if process is not None:
            try:
                process.wait(timeout=.25)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()
        current = threading.current_thread()
        for worker in threads:
            if worker is not current and worker.is_alive():
                worker.join(timeout=.25)

    def _subscribe_sleep(self, system_bus=None):
        bus = system_bus
        if bus is None:
            if os.getenv('LUMEN_INSTALLED') != '1' or 'LUMEN_SESSION_TEST' in os.environ:
                return
            try:
                bus = Gio.bus_get_sync(Gio.BusType.SYSTEM, None)
            except (GLib.Error, OSError):
                return
        try:
            self._sleep_sub = bus.signal_subscribe(
                LOGIN1_SERVICE,
                LOGIN1_MANAGER,
                'PrepareForSleep',
                LOGIN1_PATH,
                None,
                Gio.DBusSignalFlags.NONE,
                self._on_sleep_signal,
            )
            self._system_bus = bus
        except (GLib.Error, OSError):
            self._system_bus = None
            self._sleep_sub = 0

    def _unsubscribe_sleep(self):
        if self._system_bus is not None and self._sleep_sub:
            with suppress(GLib.Error, OSError):
                self._system_bus.signal_unsubscribe(self._sleep_sub)
        self._system_bus = None
        self._sleep_sub = 0

    def _on_sleep_signal(self, _bus, _sender, _path, _iface, _signal, params):
        if params is not None and params.get_type_string() == '(b)':
            sleeping, = params.unpack()
            self.prepare_for_sleep(sleeping)

    def prepare_for_sleep(self, sleeping):
        now = self.clock()
        self.sleeping = bool(sleeping)
        self.awaiting_ping = False
        self.silence = 0.0
        self.last_reply = now
        self.last_tick = now
        grace = WAKE_GRACE_SECONDS * 2 if self.sleeping else WAKE_GRACE_SECONDS
        self.grace_until = max(self.grace_until, now + grace)
        if not self.sleeping and not self.recovering and self.desktop.layers is self:
            self.panel.redraw()

    def in_sleep_grace(self, now=None):
        current = self.clock() if now is None else now
        return self.sleeping or current < self.grace_until

    def note_reply(self):
        self.last_reply = self.clock()
        self.awaiting_ping = False
        self.silence = 0.0

    def listen(self, gen=None, channel=None):
        if gen is None:
            gen = self.generation
        if channel is None:
            channel = self.channel
        try:
            with channel.makefile('rb') as stream:
                while line := stream.readline(8193):
                    if len(line) > 8192:
                        break
                    message = json.loads(line)
                    if gen == self.generation:
                        self.note_reply()
                    GLib.idle_add(self._dispatch_gen, gen, message)
        except (ValueError, OSError):
            pass
        finally:
            GLib.idle_add(self._on_helper_failed, gen)

    def write(self, gen=None, channel=None, pending=None):
        # Never block the GTK service loop on an image or a stalled child.
        if gen is None:
            gen = self.generation
        if channel is None:
            channel = self.channel
        if pending is None:
            pending = self.pending
        try:
            while packet := pending.get():
                message, data = packet
                channel.sendall(json.dumps(message).encode() + b'\n')
                if data:
                    channel.sendall(data)
        except OSError:
            GLib.idle_add(self._on_helper_failed, gen)

    def send(self, kind, data=b'', **fields):
        if self.recovering or self.pending is None:
            return
        try:
            self.pending.put_nowait((dict(kind=kind, length=len(data), **fields), data))
        except queue.Full:
            GLib.idle_add(self._on_helper_failed, self.generation)

    def _dispatch_gen(self, gen, message):
        if gen != self.generation or self.recovering:
            return False
        self.dispatch(message)
        return False

    def dispatch(self, message):
        if self.desktop.layers is not self:
            return
        self.note_reply()
        kind = message.get('kind')
        if kind.startswith('panel'):
            self.panel.dispatch(message)
        elif kind in ('mediaControls', 'controlCapture', 'powerControls'):
            self.controls.dispatch(message)
        elif kind == 'calendarControls':
            self.desktop.clock_popover.dispatch_native(message)
        elif kind == 'workspaceControls':
            self.desktop.workspaces.dispatch_native(message)
        elif kind == 'privacyControls':
            self.desktop.privacy.dispatch_native(message)
        elif kind == 'dictationPill':
            self.desktop.dictation.dispatch_native(message)
        elif kind == 'captionsBar':
            self.desktop.captions.dispatch_native(message)
        elif kind == 'bluetoothControls':
            self.desktop.settings.bluetooth_controls.dispatch_native(message)
        elif kind == 'networkControls':
            self.desktop.settings.network_controls.dispatch_native(message)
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
        if self.recovering:
            return
        now = self.clock()
        dt = max(0.0, now - self.last_tick)
        self.last_tick = now
        if dt > TICK_STALL_SECONDS:
            # Our own 1s timer stalled (e.g. systemd cgroup freeze across
            # sleep/resume while CLOCK_MONOTONIC advanced during s2idle).
            self.silence = 0.0
            self.awaiting_ping = False
            self.last_reply = now
            self.grace_until = max(self.grace_until, now + WAKE_GRACE_SECONDS)
        elif self.in_sleep_grace(now):
            self.silence = 0.0
        elif self.awaiting_ping:
            self.silence += dt
            if self.silence > HEARTBEAT_TIMEOUT_SECONDS:
                self._on_helper_failed(self.generation)
                return
        self.awaiting_ping = True
        self.send('ping')
        self.controls.tick()
        self.panel.tick()
        self.dock()

    def _can_wake_recover(self, now):
        if not self.in_sleep_grace(now):
            return False
        if self.process is not None and self.process.poll() == -signal.SIGKILL:
            return False
        self._wake_restarts = [
            t for t in self._wake_restarts if now - t <= WAKE_RESTART_WINDOW_SECONDS
        ]
        return len(self._wake_restarts) < MAX_WAKE_RESTARTS

    def _reset_for_recovery(self):
        self.sizes.clear()
        self.scales.clear()
        self.controls.sections = None
        self.controls.fallback()
        if 'logout' in self.dialogs.visible:
            self.desktop.leaving.answer(False)
        self.dialogs.visible.clear()
        self.dialogs.tiles = None
        self.launcher.signature = None
        self.launcher.close_menu()
        self.launcher.search = None
        self.panel.signature = None
        self.panel.popup = False
        self.panel.active.grabbed.clear()
        self.panel.tray.stop()
        self.panel.tray_key = None
        popover = getattr(self.desktop, 'clock_popover', None)
        if popover is not None and getattr(popover, 'native_output', None) is not None:
            popover.native_output = None
        ws_ctrl = getattr(self.desktop, 'workspaces', None)
        if ws_ctrl is not None and getattr(ws_ctrl, 'native_output', None) is not None:
            ws_ctrl.native_output = None
        priv_ctrl = getattr(self.desktop, 'privacy', None)
        if priv_ctrl is not None and getattr(priv_ctrl, 'native_output', None) is not None:
            priv_ctrl.native_output = None
        dict_ctrl = getattr(self.desktop, 'dictation', None)
        if dict_ctrl is not None and hasattr(dict_ctrl, 'on_native_reset'):
            dict_ctrl.on_native_reset()
        cap_ctrl = getattr(self.desktop, 'captions', None)
        if cap_ctrl is not None and hasattr(cap_ctrl, 'on_native_reset'):
            cap_ctrl.on_native_reset()
        power_controls = getattr(getattr(self.desktop, 'settings', None), 'power_controls', None)
        if power_controls is not None:
            power_controls.output = None
        for attr in ('bluetooth_controls', 'network_controls'):
            ctrl = getattr(getattr(self.desktop, 'settings', None), attr, None)
            if ctrl is not None:
                ctrl.native_output = None

    def _attempt_recover(self):
        if self.desktop.layers is not self:
            self._recover_timer = 0
            self.recovering = False
            return False
        now = self.clock()
        if not self.desktop.views and now < self.grace_until:
            return True
        self._recover_timer = 0
        try:
            self._start_helper()
        except OSError:
            self.recovering = False
            self.failed()
            return False
        self.recovering = False
        print('AppKit layers restarted after sleep/wake interruption', flush=True)
        self.panel.refresh()
        self.dock()
        workspace = getattr(self.desktop, 'workspace', None)
        if workspace is not None:
            workspace.sync_appearance()
        return False

    def _on_helper_failed(self, gen=None):
        if self.desktop.layers is not self:
            return False
        if gen is not None and gen != self.generation:
            return False
        if self.recovering:
            return False
        now = self.clock()
        if self._can_wake_recover(now):
            self._wake_restarts.append(now)
            self.recovering = True
            self.generation += 1
            self._stop_helper()
            self._reset_for_recovery()
            self._recover_timer = GLib.timeout_add(WAKE_RESTART_DELAY_MS, self._attempt_recover)
            return False
        self.failed()
        return False

    def failed(self):
        if self.desktop.layers is self:
            print('AppKit layers unavailable, restoring GTK surfaces', flush=True)
            self.desktop.layers = None
            self.stop()
            self.dialogs.fallback()
            self.controls.fallback()
            dict_ctrl = getattr(self.desktop, 'dictation', None)
            if dict_ctrl is not None and hasattr(dict_ctrl, 'on_native_fallback'):
                dict_ctrl.on_native_fallback()
            cap_ctrl = getattr(self.desktop, 'captions', None)
            if cap_ctrl is not None and hasattr(cap_ctrl, 'on_native_fallback'):
                cap_ctrl.on_native_fallback()
            for view in self.desktop.views.values():
                self.desktop.global_menu.attach(view.commands)
                view.panel.show_all()
                view.wall.show_all()
                getattr(self.desktop, "launcher", self.desktop).build_dock(view)

    def stop(self):
        if self._stopped:
            return
        self._stopped = True
        if self._recover_timer:
            GLib.source_remove(self._recover_timer)
            self._recover_timer = 0
        self.recovering = False
        self.generation += 1
        self._unsubscribe_sleep()
        self.panel.stop()
        self._stop_helper()
