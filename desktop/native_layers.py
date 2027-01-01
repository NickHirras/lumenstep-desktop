# SPDX-License-Identifier: GPL-2.0-or-later
"""Private bridge for the AppKit layers."""
from contextlib import suppress
from io import BytesIO
import json
import os
import queue
import random
import socket
import subprocess
import threading
import time

import cairo
from gi.repository import Gio, GLib

import backgrounds
import dock_place
import launch_origin
import motion
from native_controls import NativeControls
from native_panel import NativePanel
from native_dialogs import NativeDialogs
from native_launcher import NativeLauncher
from native_tablet import NativeTablet
from art import wallpaper
import rest

HEARTBEAT_TIMEOUT_SECONDS = 8.0
TICK_STALL_SECONDS = 2.5
WAKE_GRACE_SECONDS = 15.0
PING_SECONDS = 4.0  # each one wakes both processes
PING_REST_SECONDS = 20.0  # while nobody uses the desktop
QUEUE_MAXSIZE = 256
# One event carries every path of a drop, so a few hundred files fit.
MAX_EVENT_BYTES = 4 * 1024 * 1024
MAX_FAST_RESTARTS = 2
RESTART_WINDOW_SECONDS = 60.0
RESTART_DELAY_MS = 250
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
        self.tablet = NativeTablet(self)
        self.sizes = {}
        self.scales = {}
        self.background = desktop.background
        self.crop = getattr(desktop, 'wall_crop', (.5, .5, 1))
        self.wall_revision = 0
        self.last_reveal = None
        self.pending = None
        self.channel = None
        self.process = None
        self._io_threads = ()
        self.generation = 0
        self.sleeping = False
        self.last_resume = None
        self.recovering = False
        self._stopped = False
        self._recover_timer = 0
        self._restarts = []
        self.had_failure = False
        self._system_bus = None
        self._sleep_sub = 0
        now = self.clock()
        self.last_reply = now
        self.last_tick = now
        self.last_ping = now - PING_SECONDS
        self.awaiting_ping = False
        self.silence = 0.0
        self.grace_until = 0.0
        self.panel = NativePanel(self)
        try:
            self._start_helper()
        except OSError as error:
            self._schedule_restart(error)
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
        self.last_ping = now - PING_SECONDS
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
        if not self.sleeping:
            self.last_resume = now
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
                while line := stream.readline(MAX_EVENT_BYTES + 1):
                    if len(line) > MAX_EVENT_BYTES:
                        # Name it: the restart that follows looks like a crash.
                        print(f'LumenShell event is over the size limit: {line[:60]!r}', flush=True)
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
        if self._stopped or self.recovering or self.pending is None:
            return
        if kind != 'ping':
            rest.stir()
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
        with launch_origin.at(self._asked_on(message)):
            self._dispatch(message)

    def _asked_on(self, message):
        """The display of what was chosen, also by keyboard with the pointer on another one."""
        if output := message.get('output'):
            return output
        kind = message.get('kind') or ''
        if kind == 'panelAction':
            return self.panel.output
        if kind.startswith('launcher'):
            shown = (getattr(self.launcher, name, None) for name in ('context', 'stack', 'search'))
            return next((card.get('output') for card in shown if card), None)
        controls = {'quickSettingsControls': getattr(self.desktop.settings, 'quick_settings', None),
                    'calendarControls': getattr(self.desktop, 'clock_popover', None),
                    'privacyControls': getattr(self.desktop, 'privacy', None)}.get(kind)
        return getattr(controls, 'native_output', None)

    def _dispatch(self, message):
        kind = message.get('kind')
        if kind != 'pong':
            rest.stir()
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
        elif kind == 'tabletGesture':
            self.tablet.dispatch(message)
        elif kind == 'tabletDockReveal':
            output = message.get('output')
            osk = getattr(self.desktop, 'osk', None)
            if isinstance(output, str) and output in self.sizes and dock_place.visibility(self.desktop, output)[1]:
                command = dict(dock_reveal=output, reveal=message.get('reveal') is True)
                with suppress(OSError), socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as channel:
                    channel.setblocking(False)
                    channel.connect(str(osk.runtime / 'lumen-tablet.sock'))
                    channel.sendall(json.dumps(command).encode() + b'\n')
        elif kind.startswith('osk'):
            osk = getattr(self.desktop, 'osk', None)
            if osk is not None:
                osk.dispatch_native(message)
        elif kind == 'castingControls':
            self.desktop.settings.casting_controls.dispatch_native(message)
        elif kind == 'bluetoothControls':
            self.desktop.settings.bluetooth_controls.dispatch_native(message)
        elif kind == 'networkControls':
            self.desktop.settings.network_controls.dispatch_native(message)
        elif kind == 'quickSettingsControls':
            self.desktop.settings.quick_settings.dispatch_native(message)
        elif kind.startswith('dialog'):
            self.dialogs.dispatch(message)
        elif kind == 'size':
            output = message['output']
            size = message['width'], message['height']
            scale = message.get('scale', 1)
            if (not 1 <= scale <= 4 or min(size) < 1 or max(size) * scale > 16384
                    or size[0] * size[1] * scale**2 > 40000000):
                self._on_helper_failed()
                return
            self.scales[output] = scale
            self.sizes[output] = size
            self.dock()
            self.render(output, size)
            self._sync_overlays()
        elif kind == 'removed':
            self.sizes.pop(message['output'], None)
            self.scales.pop(message['output'], None)
            self.launcher.keyboard_depth.pop(message['output'], None)
            self._sync_overlays()
            self.dock()
        elif kind in ('activate', 'reorder') or kind.startswith('launcher'):
            self.launcher.dispatch(message)

    def _sync_overlays(self):
        for name in ('dictation', 'captions', 'osk'):
            controller = getattr(self.desktop, name, None)
            if controller is not None:
                controller.on_outputs_changed()

    def render(self, output, size, reveal=None):
        revision = self.wall_revision
        generation = self.generation
        name, crop = self.background, self.crop
        scale = self.scales[output]
        pixels = tuple(n * scale for n in size)

        def asset():
            if revision != self.wall_revision:
                return None  # Skip superseded work still queued on the shared wallpaper worker.
            try:
                image = backgrounds.render(name, *pixels, *crop)
            except Exception as error:  # Whatever is in the file, the desktop has a wallpaper.
                print('Could not show the wallpaper:', type(error).__name__, error, flush=True)
                image = wallpaper(*pixels, False)
            return png(image)

        def ready(job):
            if (generation == self.generation and self.desktop.layers is self and revision == self.wall_revision
                    and self.sizes.get(output) == size and self.scales.get(output) == scale):
                if job.exception():
                    self._on_helper_failed()
                else:
                    self.send('wallpaper', job.result(), output=output, width=size[0], height=size[1],
                              scale=scale, reveal={} if motion.reduced() else (reveal or {}))

        job = self.desktop.wall_pool.submit(asset)
        job.add_done_callback(lambda job: GLib.idle_add(ready, job))

    def prepare_folio(self):
        # Snapshot geometry on the main loop. Decode once per distinct pixel
        # size on the wallpaper worker before asking for the old desktop.
        sizes = {tuple(n * self.scales[key] for n in size) for key, size in self.sizes.items()}

        def prepare(face):
            return {pixels: png(backgrounds.render(face['wallpaper'], *pixels,
                                                   face['x'], face['y'], face.get('zoom', 1)))
                    for pixels in sizes}
        return prepare

    def update_wallpaper(self, x=None, y=None, automatic=False, *, folio=False,
                         origin=None, prepared=None, animate=True, preference='surprise'):
        # Choose once for the entire desktop. A modeset or a new output calls
        # render directly and never replays a reveal. Reject late A → B → A jobs.
        name = self.desktop.background
        reveal = None
        crop = getattr(self.desktop, 'wall_crop', (.5, .5, 1))
        if (folio or self.background != name) and animate and preference != 'off' and not motion.reduced():
            sunrise = name in ('Dawn', 'Dusk')
            effects = {
                'Dawn': ('light', 'dissolve', 'horizon'),
                'Dusk': ('light', 'dissolve', 'horizon'),
                'Aurora': ('horizon', 'drift', 'dissolve'),
                'Fjord': ('horizon', 'drift', 'dissolve'),
                'Canopy': ('light', 'drift', 'dissolve'),
                'Dunes': ('curtain', 'drift', 'light'),
                'Prism': ('iris', 'curtain', 'light'),
                'Obsidian': ('iris', 'curtain', 'dissolve'),
            }.get(name, ('light', 'dissolve', 'curtain', 'iris', 'horizon', 'drift'))
            if automatic:
                effect = 'dissolve'
            elif preference == 'surprise':
                effect = random.choice([k for k in effects if k != self.last_reveal])
            else:
                effect = preference
            self.last_reveal = effect
            reveal = dict(effect=effect, x=(.8125 if sunrise else .5) if x is None else x,
                          y=(.395 if sunrise else .5) if y is None else y)
            switcher = getattr(self.desktop, 'switcher', None)
            if folio and switcher:
                anchor = 'local %d %d' % origin if origin and effect == 'iris' else 'auto'
                if switcher.send_command(f'folio-reveal {effect} {anchor}'):
                    reveal = None  # The compositor owns the entire transition.
        if self.background == name and self.crop == crop:
            return
        self.background, self.crop = name, crop
        self.wall_revision += 1
        for output, size in self.sizes.items():
            scale = self.scales[output]
            pixels = tuple(n * scale for n in size)
            if prepared and pixels in prepared:
                self.send('wallpaper', prepared[pixels], output=output, width=size[0], height=size[1],
                          scale=scale, reveal=reveal or {})
            else:
                self.render(output, size, reveal)
        self._sync_overlays()

    def dock(self):
        self.launcher.dock()
        self.tablet.sync()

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
        often = PING_REST_SECONDS if rest.resting() else PING_SECONDS
        if not self.awaiting_ping and now - self.last_ping >= often - .5:
            self.awaiting_ping, self.last_ping = True, now
            self.send('ping')

    def look(self):
        """Show what changed without a word."""
        if self.recovering:
            return
        self.controls.tick()
        self.panel.tick()
        self.dock()

    def _schedule_restart(self, reason):
        self.had_failure = True
        # Bound crash loops without throwing away the session or giving up
        # permanently after a failed exec (e.g. a package upgrade).
        now = self.clock()
        self._restarts = [t for t in self._restarts if now - t < RESTART_WINDOW_SECONDS]
        delay = RESTART_DELAY_MS
        if len(self._restarts) >= MAX_FAST_RESTARTS:
            delay = max(delay, int((self._restarts[0] + RESTART_WINDOW_SECONDS - now) * 1000) + 1)
        self.recovering = True
        print(f'LumenShell unavailable ({reason}), restarting in {delay} ms', flush=True)
        self._recover_timer = GLib.timeout_add(delay, self._attempt_recover)

    def _reset_for_recovery(self):
        self.tablet.output = ''
        self.sizes.clear()
        self.scales.clear()
        self.controls.sections = None
        self.controls.reset()
        if 'logout' in self.dialogs.visible:
            self.desktop.leaving.answer(False)
        self.dialogs.visible.clear()
        self.dialogs.tiles = None
        self.launcher.signature = None
        self.launcher.keyboard_depth.clear()
        self.launcher.close_menu()
        self.launcher.close_stack()
        self.launcher.search = None
        self.panel.signature = None
        self.panel.popup = False
        self.panel.active.grabbed.clear()
        self.panel.tray.stop()
        self.panel.tray_key = None
        for name in ('clock_popover', 'workspaces', 'privacy'):
            controller = getattr(self.desktop, name, None)
            if controller is not None:
                controller.hide()
        for name in ('dictation', 'captions', 'osk'):
            controller = getattr(self.desktop, name, None)
            if controller is not None:
                controller.on_native_reset()
        settings = self.desktop.settings
        settings.power_controls.output = None
        settings.casting_controls.hide()
        settings.bluetooth_controls.hide()
        settings.network_controls.hide()
        qs = getattr(settings, 'quick_settings', None)
        if getattr(qs, '_is_quick_settings', False) is True:
            qs.hide()

    def _attempt_recover(self):
        if self._stopped or self.desktop.layers is not self:
            self._recover_timer = 0
            return False
        if self.sleeping or (not self.desktop.views and self.in_sleep_grace()):
            return True
        self._recover_timer = 0
        self._restarts.append(self.clock())
        try:
            self._start_helper()
        except OSError as error:
            self._schedule_restart(error)
            return False
        # During a delayed retry the compositor can change its open views.
        # Discard any unsent UI state and rebuild from the live controllers.
        if 'logout' in self.dialogs.visible:
            self.desktop.leaving.answer(False)
        self.dialogs.visible.clear()
        self.dialogs.tiles = None
        self.panel.signature = None
        self.launcher.signature = None
        self.recovering = False
        print('LumenShell restarted', flush=True)
        self.panel.refresh()
        self.dock()
        self.desktop.workspace.sync_appearance()
        self.desktop.switcher.resume_dialogs()
        self.desktop.unresponsive.resume_dialog()
        return False

    def _on_helper_failed(self, gen=None):
        if self._stopped or self.recovering or self.desktop.layers is not self:
            return False
        if gen is not None and gen != self.generation:
            return False
        self.recovering = True
        if capture := getattr(self.desktop, 'capture', None):
            capture.restore_privacy()
        rc = self.process.poll() if self.process is not None else None
        self.generation += 1
        self._stop_helper()
        if rc is not None and rc != 0 and hasattr(self.desktop, 'report_crash'):
            self.desktop.report_crash('LumenShell', rc)
        self._reset_for_recovery()
        self._schedule_restart('renderer exited or stopped responding')
        return False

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
