# SPDX-License-Identifier: GPL-2.0-or-later
"""Clock-side indicators and a single keyboard-accessible Wayland history layer."""
from datetime import datetime
import json
import math
import os
from pathlib import Path
import re
import socket
import threading
import time

import cairo
import gi
for _ns, _ver in (('Atk', '1.0'), ('Gdk', '3.0'), ('Gtk', '3.0'),
                  ('GtkLayerShell', '0.1'), ('Pango', '1.0'), ('PangoCairo', '1.0')):
    gi.require_version(_ns, _ver)
from gi.repository import Atk, Gdk, Gio, GLib, Gtk, GtkLayerShell as Layer, Pango, PangoCairo

import appearance
import clock_format
import dock_place
import doors
from notifications import Store, POWER, PRINTERS, FOCUS, UPDATES, CAPTURE, UNKNOWN, POLICY, TOKENS
import power
import rest
from switcher import APP_ID_TO_DESKTOP, rounded_rect

APP_ICONS = {desktop.removesuffix('.desktop'): key for key, desktop in APP_ID_TO_DESKTOP.items()}
APP_ICONS[POWER] = APP_ICONS[PRINTERS] = APP_ICONS[UPDATES] = 'LumenSettings'
APP_ICONS[FOCUS] = 'LumenCalendar'
APP_ICONS[CAPTURE] = 'LumenCapture'

SIZE = TOKENS['size']
GAP = SIZE['headerInset']


def rgb(palette, key):
    return tuple(v / 255 for v in palette[key][:3])


def bell(palette, counts, swing=0.0):
    side = SIZE['icon']
    surface = cairo.ImageSurface(cairo.FORMAT_ARGB32, 2*side, 2*side)
    surface.set_device_scale(2, 2)
    c = cairo.Context(surface)
    c.set_line_join(cairo.LINE_JOIN_ROUND)
    c.set_line_cap(cairo.LINE_CAP_ROUND)
    c.set_line_width(TOKENS['stroke']['icon'])
    c.set_source_rgb(*rgb(palette, 'panel_fg'))
    warning, new = counts
    if warning:
        c.move_to(10, 1.5)
        c.line_to(19, 17.5)
        c.line_to(1, 17.5)
        c.close_path()
        c.stroke()
        c.move_to(10, 7)
        c.line_to(10, 11)
        c.stroke()
        c.arc(10, 14, 1, 0, math.tau)
        c.fill()
    else:
        c.save()
        if abs(swing) > 1e-4:
            c.translate(10.0, 2.5)
            c.rotate(swing * 0.22)
            c.translate(-10.0, -2.5)
        c.move_to(3, 15)
        c.curve_to(6, 11, 2, 3, 10, 3)
        c.curve_to(18, 3, 14, 11, 17, 15)
        c.close_path()
        c.fill() if new else c.stroke()
        c.move_to(10, 2)
        c.line_to(10, 3)
        c.stroke()
        c.restore()

        c.save()
        if abs(swing) > 1e-4:
            c.translate(10.0, 3.0)
            c.rotate(swing * 0.40)
            c.translate(-10.0, -3.0)
        c.move_to(8, 18)
        c.curve_to(9, 19, 11, 19, 12, 18)
        c.stroke()
        c.restore()
    if new:
        c.arc(17, 4, POLICY['dot']/2, 0, math.tau)
        c.set_source_rgb(*rgb(palette, 'accent'))
        c.fill_preserve()
        c.set_line_width(1.5)
        c.set_source_rgb(*rgb(palette, 'panel_fg'))
        c.stroke()
    return surface


def cue_image(desktop, entry, hints, width):
    palette = desktop.settings.appearance.effective_palette()
    side = SIZE['icon']
    surface = cairo.ImageSurface(cairo.FORMAT_ARGB32, width * 2, SIZE['control'] * 2)
    surface.set_device_scale(2, 2)
    ctx = cairo.Context(surface)
    pill_h = SIZE['control'] - 4
    pill_r = min(16, pill_h / 2)
    rounded_rect(ctx, 0.5, 2.5, width - 1, pill_h - 1, pill_r)
    ctx.set_source_rgba(*rgb(palette, 'accent'), .34)
    ctx.fill_preserve()
    ctx.set_line_width(1.0)
    ctx.set_source_rgba(*rgb(palette, 'panel_fg'), .22)
    ctx.stroke()
    # Never put untrusted app names, subjects, icon paths or body text on the panel.
    source = entry.name if entry.source != UNKNOWN else 'Application'
    if entry.hazard_key:
        action = entry.summary
    else:
        action = 'Needs attention' if entry.attention else (
            'New message' if hints.get('category') in ('email.arrived', 'im.received') else
            'Saved' if entry.source == CAPTURE else 'New notification')
    text = f'{source} · {action}'
    layout = PangoCairo.create_layout(ctx)
    family = appearance.sanitize_font_family(desktop.settings.appearance.state['font_family'])
    font = Pango.FontDescription(f'{family},{appearance.DEFAULT_FONT_FAMILY},Inter')
    font.set_absolute_size(TOKENS['type']['label'][0]*Pango.SCALE)
    layout.set_font_description(font)
    layout.set_text(text, -1)
    space = width - side - 3*GAP
    if layout.get_pixel_size()[0] > space:
        text = source
        layout.set_text(text, -1)
    layout.set_width(space*Pango.SCALE)
    layout.set_ellipsize(Pango.EllipsizeMode.END)
    app = APP_ICONS.get(entry.source, entry.source)
    icon = None
    sym = entry.symbol
    if entry.hazard_key == 'battery':
        sym = 'battery-level-10-symbolic' if entry.hazard_level == 'critical' else 'battery-level-20-symbolic'
    if sym:
        from media_keys import _load_symbolic_surface
        icon = _load_symbolic_surface(sym, side, 2, (*rgb(palette, 'panel_fg'), 1.0))
    if icon is None:
        icon = desktop.switcher.resolver.icon_surface(app, source, side, 2)
    # An app's icon is a full tile, so it keeps its own colors.
    ctx.set_source_surface(icon, GAP, (SIZE['control']-side)/2)
    ctx.paint()
    ctx.set_source_rgb(*rgb(palette, 'panel_fg'))
    ctx.move_to(side+2*GAP, (SIZE['control']-layout.get_pixel_size()[1])/2)
    PangoCairo.show_layout(ctx, layout)
    return surface, text


def ease(curve, elapsed):
    x1, y1, x2, y2 = TOKENS['motion']['curve'][curve]

    def cubic(a, b, t):
        return 3*t*(1-t)*((1-t)*a+t*b)+t**3

    lo, hi = 0., 1.
    for _ in range(12):
        t = (lo+hi)/2
        if cubic(x1, x2, t) < elapsed:
            lo = t
        else:
            hi = t
    return cubic(y1, y2, t)


def digest_colors(palette):
    """Calm accent tint for the digest card, with ink held at 4.5:1 or better on it."""
    dark = palette.get('scheme') == 'dark'
    ground = appearance._mix_rgb(palette['card_bg'], palette['accent_outline'], 0.12 if dark else 0.07)
    return dict(ground=ground,
                border=appearance._mix_rgb(ground, palette['accent_outline'], 0.34),
                ink=appearance.ensure_contrast(palette['fg_primary'], ground, 4.5),
                muted=appearance.ensure_contrast(palette['fg_secondary'], ground, 4.5))


def digest_title(digest):
    if digest['kind'] == 'current':
        return 'Notification summary'
    return 'While You Were Focused' if digest['kind'] == 'focus' else 'While Quiet'


def digest_subtitle(digest):
    names = [f"{g['name']} ({g['count']})" for g in digest['groups']]
    if len(names) > 3:
        names = [*names[:2], f'{len(names) - 2} more apps']
    noun = 'notification' if digest['total'] == 1 else 'notifications'
    return f"{digest['total']} {noun} · {', '.join(names)}"


def assistant_socket(runtime):
    override = os.getenv('LUMEN_ASSISTANT_SOCKET')
    return Path(override) if override else runtime/'lumen-assistant.sock'


def stage_prompt(path, prompt):
    """Leave an unsent draft in Assistant. `stage_attachment` is the broker request that never sends."""
    request = dict(op='stage_attachment', new_thread=True, auto_send=False, prompt=prompt)
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as peer:
        peer.settimeout(2)
        peer.connect(str(path))
        peer.sendall((json.dumps(request) + '\n').encode())
        peer.shutdown(socket.SHUT_WR)
        try:  # The broker writes its state first. Closing early would drop the request.
            while peer.recv(65536):
                pass
        except TimeoutError:
            pass


def _activities_controller(desktop):
    act = getattr(desktop, 'activities', None)
    return act if getattr(act, '_is_activities_controller', False) is True else None


class Notifications(Store):
    def __init__(self, desktop, out, personal):
        profile = Path(os.getenv('XDG_CONFIG_HOME', Path.home()/'.config'))/'lumenstep-notifications.json'
        super().__init__(profile if personal else None)
        self.desktop, self.out = desktop, out
        self.runtime = Path(os.getenv('LUMEN_RUN', os.environ['XDG_RUNTIME_DIR']))
        self.history = self.cue = None
        self._presentation = None
        self.gaps = {}
        self.pending = self.animation = 0
        self.known = set()
        self.theme = None
        desktop.global_menu.borrowed_focus = lambda: self.history
        self.start(desktop.global_menu.bus)
        if personal and os.getenv('LUMEN_INSTALLED') and Path('/usr/lib/lumenstep/work/mail/start').is_file():
            from mail_alerts import MailAlerts
            self.mail = MailAlerts(self)
            self.mail.poll()
            rest.every_second(self.mail.poll)
        self.monitors = []
        directories = {self.runtime, out}
        for directory in directories:
            try:
                monitor = Gio.File.new_for_path(str(directory)).monitor_directory(0, None)
                monitor.connect('changed', self.request)
                self.monitors.append(monitor)
            except GLib.Error:
                pass
        desktop.switcher.add_windows_listener(self.request)
        self._fast_poll = 0
        if len(self.monitors) == len(directories):
            # File and window events drive updates. Retain a grouped backstop
            # for theme changes, pre-existing requests and missed events.
            rest.every_second(self.poll)
        else:
            self._fast_poll = GLib.timeout_add(200, self.poll)

    def changed(self):
        console = getattr(self.desktop, 'console', None)
        if console:
            console.events.changed('notifications')
            console.events.changed('jobs')  # sharing privacy can change without a new job
        if not self.pending:
            self.pending = GLib.idle_add(self.update, priority=GLib.PRIORITY_HIGH_IDLE)

    def update(self):
        self.pending = 0
        palette = self.desktop.settings.appearance.effective_palette()
        self.theme = self.desktop.settings.appearance.state
        counts = self.counts()
        verb = 'needs' if counts[0] == 1 else 'need'
        groups = 'group' if counts[1] == 1 else 'groups'
        act = _activities_controller(self.desktop)
        live_count = len(act.items()) if act is not None else 0
        self.label = f'Notifications, {counts[0]} {verb} attention, {counts[1]} new {groups}'
        if live_count > 0:
            self.label += f', {live_count} live activit{"y" if live_count == 1 else "ies"}'
        self.image = bell(palette, counts)
        self.desktop.layers.panel.redraw()
        qs = getattr(getattr(self.desktop, 'settings', None), 'quick_settings', None)
        if getattr(qs, '_is_quick_settings', False) is True:
            qs.on_external_change()
        if self.history:
            self.history.dnd.set_active(self.dnd)
            self.history.sync()
            self.history.sync_activities()
        if self.known != self.names.keys():
            self.known = set(self.names)
            if self.desktop.settings.channel:
                self.desktop.settings.publish()
        if self.cue and (self.quiet() or not self.live(self.cue[0]) or
                         self.modes.get(self.cue[0].source, 'panel') != 'panel'):
            self.stop_cue()

    def focused(self):
        return next((w for w in self.desktop.switcher.live_windows if w.get('focused')), {})

    def output(self):
        view = self.focused().get('output')
        if view:
            return view
        if self.desktop.layers:
            return next(iter(self.desktop.layers.sizes), '')
        return ''

    def monitor(self):
        return self.desktop.switcher._resolve_monitor(self.output())[0]

    def external_sharing(self):
        return ((self.runtime/'sharing').exists() or (self.runtime/'presenting').exists()
                or bool(getattr(self, 'sharing_privacy', False)))

    def private(self):
        """Is the screen shared, cast, presented or recorded? The one answer that all of the shell follows."""
        return self.external_sharing() or self.desktop.capture.state != 'idle'

    def hidden(self, surface):
        if (self.runtime/'locked').exists():
            return True
        demo = getattr(self.desktop.capture, 'demo', None)
        return self.private() and (not demo or surface not in demo.visible())

    def cues_hidden(self):
        return self.sharing_privacy and self.hidden('banners')

    def sync_presentation(self):
        continuity = getattr(self.desktop, 'continuity', None)
        if continuity is not None:
            continuity.set_sharing_privacy(self.private())
        # Keep private() asserted for automation, IPC, jobs and background
        # work. Only named views consume the temporary presentation choices.
        demo = getattr(self.desktop.capture, 'demo', None)
        if not demo:
            return
        visible = demo.visible()
        capture = self.desktop.capture
        recording = capture.state != 'idle' and capture.prefs['kind'] == 'recording'
        shield = recording or self.external_sharing() or (self.runtime/'locked').exists()
        state = shield, visible
        if self._presentation == state:
            return
        self._presentation = state
        self.changed()
        for name in ('assistant', 'widgets'):
            doors.tell(self.desktop, name, 'set_presentation_hidden', state[0] and name not in visible, remember=True)

    def visible_digest(self):
        """The digest names senders and subjects. Demo Mode has no choice for it."""
        return None if self.hidden('digest') else self.quiet_digest

    def ambient_preferences_changed(self):
        """Invalidate the open drawer after ambient notification consent changes."""
        if self.history:
            self.history.sync_ambient_digest(admit=True)

    def clear_all(self):
        super().clear_all()
        if self.history:
            self.history.ambient_digest_cleared = True
            self.history.sync_ambient_digest()

    def assistant_available(self):
        return doors.there(self.desktop, 'assistant') or assistant_socket(self.runtime).exists()

    def summarize_digest(self):
        """Open the digest as an unsent Assistant draft. Only the person can send it."""
        prompt = self.quiet_digest_assistant_prompt() if self.visible_digest() else ''
        self.hide()
        if not prompt:
            return
        assistant = getattr(self.desktop, 'assistant', None)
        if assistant is not None:
            if assistant.show(prompt=prompt, auto_send=False, new_thread=True) is False:
                self._assistant_unavailable()
            return

        def deliver():
            try:
                stage_prompt(assistant_socket(self.runtime), prompt)
            except OSError:
                GLib.idle_add(self._assistant_unavailable)
        threading.Thread(target=deliver, daemon=True).start()

    def _assistant_unavailable(self):
        self.desktop.settings.error('Could not open Assistant. Try again.')
        return False

    def on_sharing_privacy_changed(self, active):
        self.sync_presentation()
        if active and self.cue:
            self.stop_cue()
        if self.history and self.hidden('history') != self.history.redacted:
            self.hide()

    def quiet(self):
        d = self.desktop
        return (self.dnd or self.history or self.hidden('banners')
                or (self.runtime/'locked').exists() or self.focused().get('fullscreen')
                or Gtk.grab_get_current()
                or (getattr(d, 'clock_popover', None) and d.clock_popover.is_open())
                or (getattr(d, 'privacy', None) and d.privacy.is_open())
                or (getattr(getattr(getattr(d, 'settings', None), 'quick_settings', None), '_is_quick_settings', False) is True
                    and d.settings.quick_settings.is_open())
                or (d.layers and (d.layers.panel.popup or d.layers.controls.output or d.settings.power_controls.output)))

    def request(self, *args):
        if len(args) > 1 and args[1].get_basename() in ('locked', 'sharing', 'presenting'):
            # Even a marker removed before this event was dispatched ends consent.
            self.desktop.capture.demo.revoke()
        if len(args) > 1 and args[1].get_basename() in ('lock-failed', 'power-failed'):
            self.desktop.settings.refresh(True)     # It says so.
        if len(args) == 1 or args[1].get_basename() in (
                'locked', 'sharing', 'presenting', 'focus-panel', 'focus-menu', 'focus-app-menu', 'show-notifications'):
            rest.stir()
            self.poll()

    def _watch_visibility(self):
        # A grab, lock or sharing change can hide a cue or history immediately.
        if not self._fast_poll:
            self._fast_poll = GLib.timeout_add(200, self._check_visibility)

    def _check_visibility(self):
        if self.cue or self.history:
            return self.poll()
        self._fast_poll = 0
        return False

    def poll(self):
        self.sync_presentation()
        if self.theme != self.desktop.settings.appearance.state:
            self.changed()
            if self.history:
                self.history.style()
        if self.cue and (self.quiet() or self.available(self.cue[1]) < self.cue[2]):
            self.stop_cue()
        locked = (self.runtime/'locked').exists()
        if self.history and (locked or self.history.monitor not in self.desktop.views
                             or self.hidden('history') != self.history.redacted):
            self.hide()
        for name in ('show-notifications', 'focus-panel', 'focus-menu', 'focus-app-menu'):
            request = self.out/name
            try:
                if name == 'focus-app-menu':
                    # Native F10 belongs to the surface that received the key.
                    fd = os.open(request, os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW)
                    with os.fdopen(fd, 'rb') as stream:
                        surface = stream.read(128)
                request.unlink()
            except OSError:
                continue
            if locked:
                continue
            if name == 'focus-app-menu':
                active = self.desktop.global_menu.active()
                if (not active or active != self.desktop.global_menu.current
                        or not self.desktop.layers.panel.active.bridged or surface != str(active[0]).encode()):
                    continue
            if name == 'show-notifications':
                self.toggle()
            else:
                self.focus_panel(menu=name != 'focus-panel')
        return True

    def available(self, monitor):
        width = self.gaps.get(monitor, 0)
        return min(POLICY['cueMax'], width - 2*GAP)

    def activate(self, entry, key):
        if entry.hazard_key:
            if not self.live(entry) or key != 'default':
                return False
            self.hide()
            self.desktop.settings.show('power')
            entry.seen = True
            self.changed()
            return True
        if entry.notice_key:
            # The shell opens its own page, so the list must not cover it.
            done = super().activate(entry, key)
            if done:
                self.hide()
            return done
        if not entry.mail_target:
            return super().activate(entry, key)
        if not self.live(entry) or key != 'default':
            return False
        from mail_alerts import open_message
        try:
            open_message(self.runtime, entry.mail_target)
            self.desktop.open('Mail')
        except OSError:
            self.desktop.settings.error('Could not open Mail. Try again.')
            return False
        entry.seen = True
        self.changed()
        return True

    def present_hazard(self, entry):
        if self.cue and not self.cue[0].hazard_key:
            self.stop_cue()
        return self.present(entry, {'urgency': 2})

    def chime_hazard(self, entry):
        if (not self.chime or self.dnd or self.private()
                or (self.runtime / 'locked').exists()
                or bool(getattr(self.desktop.settings, 'data', {}).get('mute'))):
            return False
        level = 'critical' if entry.hazard_level == 'critical' else 'low'
        return power.play_battery_tone(level, runtime_dir=self.runtime)

    def present(self, entry, hints):
        active = self.desktop.global_menu.current
        if entry.mail_target and active and active[1] == 'Mail':
            return False
        if self.quiet() or self.cue:
            return False
        monitor = self.monitor()
        width = self.available(monitor)
        if width < POLICY['cueMin']:
            return False
        image, text = cue_image(self.desktop, entry, hints, width)
        self.cue = (entry, monitor, width, image, self.output())
        self._watch_visibility()
        self.cue_text = text
        self.started = time.monotonic()
        self.animate = (Gtk.Settings.get_default().get_property('gtk-enable-animations')
                        and os.getenv('LUMEN_REDUCED_MOTION', '').lower() not in ('yes', '1', 'true'))
        self.frame()
        return True

    def frame(self):
        self.animation = 0
        elapsed = (time.monotonic()-self.started)*1000
        enter = TOKENS['motion']['popover'][0] if self.animate else 0
        leave = TOKENS['motion']['dismiss'][0] if self.animate else 0
        end = enter + TOKENS['time']['notification']
        delay = 16
        if elapsed < enter:
            self.alpha = ease('enter', elapsed/enter)
        elif elapsed < end:
            self.alpha = 1
            delay = math.ceil(end-elapsed)
        elif elapsed < end+leave:
            self.alpha = 1-ease('exit', (elapsed-end)/leave)
        else:
            self.stop_cue()
            return
        self.paint()
        self.animation = GLib.timeout_add(delay, self.frame)

    def stop_cue(self):
        if self.cue:
            if self.animation:
                GLib.source_remove(self.animation)
                self.animation = 0
            self.cue = None
            self.paint()

    def paint(self):
        self.desktop.layers.panel.redraw()

    def hide(self):
        if self.history:
            old, self.history = self.history, None
            old.close()
            act = _activities_controller(self.desktop)
            if act is not None:
                act.sync_appearance()

    def pull_header(self, monitor):
        # Reuse the actual heading and Do Not Disturb controls. Leave the
        # message list, focus, cues and backdrop alone until the finger lifts.
        from native_layers import png
        preview = History(self, monitor, preview=True)
        try:
            w = preview.window
            width, height = w.get_allocated_width(), w.get_allocated_height()
            scale = monitor.get_scale_factor()
            image = cairo.ImageSurface(cairo.FORMAT_ARGB32, width * scale, height * scale)
            image.set_device_scale(scale, scale)
            w.draw(cairo.Context(image))
            return png(image), width, height
        finally:
            preview.close()

    def open_cue(self, monitor=None):
        entry = self.cue[0] if self.cue else None
        monitor = monitor or (self.cue[1] if self.cue else None)
        if self.history:
            if entry is not None:
                self.history.focus_entry = entry
                self.history.focus_first()
            return
        self.toggle(monitor, focus_entry=entry)

    def toggle(self, monitor=None, *, focus_activities=False, focus_entry=None, pulled=False):
        if self.history:
            if focus_activities and getattr(self.history, 'activity_rows', None):
                self.history.set_activities_open(True)
                self.history.activity_rows[0].main_btn.grab_focus()
                return
            self.hide()
            return
        monitor = monitor or self.monitor()
        if not monitor or (self.runtime/'locked').exists():
            return
        self.stop_cue()
        if self.desktop.layers:
            self.desktop.layers.send('panelDismiss')
        self.history = History(self, monitor, focus_activities=focus_activities, focus_entry=focus_entry, pulled=pulled)
        self._watch_visibility()
        act = _activities_controller(self.desktop)
        if act is not None:
            act.sync_appearance()

    def focus_panel(self, menu=False):
        self.hide()
        self.stop_cue()
        self.desktop.layers.send('panelMenu' if menu else 'panelFocus', output=self.output())



SPATIAL_FAST = tuple(TOKENS['springs']['spatialFast'])
SPATIAL_DEFAULT = tuple(TOKENS['springs']['spatialDefault'])
EFFECTS_FAST = tuple(TOKENS['springs']['effectsFast'])
EFFECTS_DEFAULT = tuple(TOKENS['springs']['effectsDefault'])


def reduced_motion():
    settings = Gtk.Settings.get_default()
    gtk_anim = settings.get_property('gtk-enable-animations') if settings else True
    return (not gtk_anim
            or os.getenv('LUMEN_REDUCED_MOTION', '').lower() in ('yes', '1', 'true'))


class Spring:
    """Analytical damped harmonic oscillator matching kit/LumenMotion.h."""
    __slots__ = ('value', 'velocity', 'destination', 'updated', 'end', 'omega', 'damping', 'quantum')

    def __init__(self, initial=0.0, spec=SPATIAL_DEFAULT, quantum=0.001):
        self.value = float(initial)
        self.velocity = 0.0
        self.destination = float(initial)
        self.updated = 0.0
        self.end = 0.0
        self.omega, self.damping = float(spec[0]), float(spec[1])
        self.quantum = float(quantum)

    @property
    def active(self):
        return self.end > 0.0

    def advance(self, now=None):
        if not self.end:
            return False
        if now is None:
            now = time.monotonic()
        if now >= self.end:
            self.value = self.destination
            self.velocity = 0.0
            self.end = 0.0
            return False
        t = max(0.0, now - self.updated)
        omega = self.omega if self.omega > 0.0 else 38.0
        zeta = self.damping if self.damping > 0.0 else 1.0
        y0 = self.value - self.destination
        v0 = self.velocity
        if abs(zeta - 1.0) < 1e-6:
            speed = v0 + omega * y0
            decay = math.exp(-omega * t)
            self.value = self.destination + (y0 + speed * t) * decay
            self.velocity = (v0 - omega * speed * t) * decay
        elif zeta < 1.0:
            wd = omega * math.sqrt(1.0 - zeta * zeta)
            decay = math.exp(-zeta * omega * t)
            a = y0
            b = (v0 + zeta * omega * y0) / wd
            c, s = math.cos(wd * t), math.sin(wd * t)
            self.value = self.destination + decay * (a * c + b * s)
            self.velocity = decay * (v0 * c - (zeta * omega * v0 + omega * omega * y0) / wd * s)
        else:
            gamma = omega * math.sqrt(zeta * zeta - 1.0)
            r1 = -omega * zeta + gamma
            r2 = -omega * zeta - gamma
            c1 = (v0 - r2 * y0) / (2.0 * gamma)
            c2 = (r1 * y0 - v0) / (2.0 * gamma)
            e1, e2 = math.exp(r1 * t), math.exp(r2 * t)
            self.value = self.destination + c1 * e1 + c2 * e2
            self.velocity = c1 * r1 * e1 + c2 * r2 * e2
        self.updated = now
        eps = self.quantum if self.quantum > 0.0 else 0.001
        if abs(self.value - self.destination) < eps and abs(self.velocity) < eps * max(10.0, omega):
            self.value = self.destination
            self.velocity = 0.0
            self.end = 0.0
            return False
        return True

    def target(self, destination, now=None, spec=None, quantum=None, reduced=False):
        if now is None:
            now = time.monotonic()
        self.advance(now)
        dest = float(destination)
        if spec is not None:
            omega, damping = float(spec[0]), float(spec[1])
        else:
            omega, damping = self.omega, self.damping
        if quantum is not None:
            self.quantum = float(quantum)
        if reduced:
            self.value = dest
            self.destination = dest
            self.velocity = 0.0
            self.end = 0.0
            self.omega, self.damping = omega, damping
            return
        if (self.destination != dest
                or (not self.end and self.value != dest)
                or self.omega != omega
                or self.damping != damping):
            self.destination = dest
            self.omega, self.damping = omega, damping
            self.updated = now
            self.end = now + 2.0


class ChevronGlyph(Gtk.DrawingArea):
    """20x20 HIG disclosure chevron rotating 0 deg -> 90 deg on spatialFast."""
    def __init__(self, history, open_=False):
        super().__init__()
        self.history = history
        self.set_size_request(SIZE['icon'], SIZE['icon'])
        self.set_valign(Gtk.Align.CENTER)
        initial = 1.0 if open_ else 0.0
        self.spring = Spring(initial, SPATIAL_FAST, quantum=0.004)
        self.timer = 0
        self.connect('draw', self._draw)
        self.connect('destroy', self._cleanup)

    def set_open(self, open_, instant=False):
        dest = 1.0 if open_ else 0.0
        self.spring.target(dest, spec=SPATIAL_FAST, quantum=0.004,
                           reduced=instant or reduced_motion())
        if self.spring.active and not self.timer:
            self.timer = GLib.timeout_add(16, self._tick)
        self.queue_draw()

    def _tick(self):
        active = self.spring.advance()
        self.queue_draw()
        if not active:
            self.timer = 0
            return False
        return True

    def _cleanup(self, *_):
        if self.timer:
            GLib.source_remove(self.timer)
            self.timer = 0

    def _draw(self, widget, cr):
        palette = self.history.store.desktop.settings.appearance.effective_palette()
        w = widget.get_allocated_width()
        h = widget.get_allocated_height()
        cr.save()
        cr.translate(w / 2.0, h / 2.0)
        cr.rotate(self.spring.value * (math.pi / 2.0))
        cr.set_line_width(TOKENS['stroke']['icon'])
        cr.set_line_cap(cairo.LINE_CAP_ROUND)
        cr.set_line_join(cairo.LINE_JOIN_ROUND)
        cr.set_source_rgb(*rgb(palette, 'fg_secondary'))
        cr.move_to(-2.2, -4.5)
        cr.line_to(2.6, 0.0)
        cr.line_to(-2.2, 4.5)
        cr.stroke()
        cr.restore()
        return False


class SpringRevealer(Gtk.Bin):
    """Spring-driven clip & crossfade container for disclosures, settles and dismissals."""
    def __init__(self, initial_open=False, history=None):
        super().__init__()
        self.set_has_window(False)
        self.history = history
        self._target = bool(initial_open)
        val = 1.0 if initial_open else 0.0
        self._height = Spring(val, SPATIAL_DEFAULT, quantum=0.004)
        self._alpha = Spring(val, EFFECTS_DEFAULT, quantum=0.005)
        self._slide_x = Spring(0.0, SPATIAL_DEFAULT, quantum=0.15)
        self._slide_y = Spring(0.0, SPATIAL_DEFAULT, quantum=0.15)
        self._highlight = Spring(0.0, EFFECTS_DEFAULT, quantum=0.006)
        self._timer = 0
        self._on_closed = None
        self.connect('destroy', self._cleanup)

    def add(self, widget):
        super().add(widget)
        widget.set_child_visible(self._target)

    def get_reveal_child(self):
        return self._target

    def set_transition_duration(self, _ms):
        pass

    def set_reveal_child(self, open_, instant=False):
        open_ = bool(open_)
        now = time.monotonic()
        snap = instant or reduced_motion()
        self._target = open_
        child = self.get_child()
        if child is not None and open_:
            child.set_child_visible(True)
        self._height.target(1.0 if open_ else 0.0, now, SPATIAL_DEFAULT, 0.004, snap)
        self._alpha.target(1.0 if open_ else 0.0, now, EFFECTS_DEFAULT, 0.005, snap)
        if not open_ and not self._height.active and child is not None:
            child.set_child_visible(False)
        self._schedule()
        self.queue_resize()
        self.queue_draw()

    def pulse_settle(self):
        """Physical settle feedback when marking unseen New stacks into Earlier."""
        if reduced_motion():
            return
        now = time.monotonic()
        self._slide_y.value = -10.0
        self._slide_y.velocity = 0.0
        self._slide_y.target(0.0, now, SPATIAL_DEFAULT, 0.15, False)
        self._highlight.value = 1.0
        self._highlight.velocity = 0.0
        self._highlight.target(0.0, now, EFFECTS_DEFAULT, 0.006, False)
        self._schedule()
        self.queue_draw()

    def collapse_and_destroy(self):
        """Animate height collapse + gentle trailing slide, then destroy widget."""
        child = self.get_child()
        if child is not None:
            child.set_sensitive(False)
            child.set_can_focus(False)
        if reduced_motion() or not self.get_mapped():
            self.destroy()
            return
        now = time.monotonic()
        self._target = False
        self._on_closed = self.destroy
        self._height.target(0.0, now, SPATIAL_DEFAULT, 0.005, False)
        self._alpha.target(0.0, now, EFFECTS_DEFAULT, 0.008, False)
        self._slide_x.target(18.0, now, SPATIAL_DEFAULT, 0.2, False)
        self._schedule()
        self.queue_resize()
        self.queue_draw()

    def _schedule(self):
        if (self._height.active or self._alpha.active or self._slide_x.active
                or self._slide_y.active or self._highlight.active):
            if not self._timer:
                self._timer = GLib.timeout_add(16, self._tick)

    def _tick(self):
        now = time.monotonic()
        h_active = self._height.advance(now)
        a_active = self._alpha.advance(now)
        x_active = self._slide_x.advance(now)
        y_active = self._slide_y.advance(now)
        hl_active = self._highlight.advance(now)
        if h_active or not self._target:
            self.queue_resize()
        self.queue_draw()
        if not (h_active or a_active or x_active or y_active or hl_active):
            self._timer = 0
            child = self.get_child()
            if not self._target and child is not None:
                child.set_child_visible(False)
            if self._on_closed is not None:
                callback, self._on_closed = self._on_closed, None
                callback()
            return False
        return True

    def _cleanup(self, *_):
        if self._timer:
            GLib.source_remove(self._timer)
            self._timer = 0
        self._on_closed = None

    def do_get_request_mode(self):
        return Gtk.SizeRequestMode.HEIGHT_FOR_WIDTH

    def do_get_preferred_width(self):
        child = self.get_child()
        if child is None or not child.get_visible():
            return 0, 0
        return child.get_preferred_width()

    def do_get_preferred_height(self):
        child = self.get_child()
        if child is None or not child.get_visible():
            return 0, 0
        if not self._target and not self._height.active and self._height.value <= 0.001:
            return 0, 0
        min_h, nat_h = child.get_preferred_height()
        if self._target and not self._height.active:
            return min_h, nat_h
        h = max(0, round(nat_h * max(0.0, self._height.value)))
        return h, h

    def do_get_preferred_height_for_width(self, width):
        child = self.get_child()
        if child is None or not child.get_visible():
            return 0, 0
        if not self._target and not self._height.active and self._height.value <= 0.001:
            return 0, 0
        min_h, nat_h = child.get_preferred_height_for_width(max(1, width))
        if self._target and not self._height.active:
            return min_h, nat_h
        h = max(0, round(nat_h * max(0.0, self._height.value)))
        return h, h

    def do_size_allocate(self, allocation):
        self.set_allocation(allocation)
        child = self.get_child()
        if child is None or not child.get_visible():
            return
        if allocation.height <= 0 and not self._target:
            child.set_child_visible(False)
            return
        child.set_child_visible(True)
        width = max(1, allocation.width)
        min_h, nat_h = child.get_preferred_height_for_width(width)
        child_alloc = Gdk.Rectangle()
        child_alloc.x = allocation.x
        child_alloc.width = width
        if self._target and not self._height.active:
            child_alloc.y = allocation.y
            child_alloc.height = max(1, allocation.height)
        else:
            target_h = max(1, min_h, nat_h)
            child_alloc.y = allocation.y + allocation.height - target_h
            child_alloc.height = target_h
        child.size_allocate(child_alloc)

    def do_draw(self, cr):
        alloc = self.get_allocation()
        if alloc.height <= 0:
            return False
        dx = self._slide_x.value
        dy = self._slide_y.value
        alpha = max(0.0, min(1.0, self._alpha.value))
        cr.save()
        if not (self._target and not self._height.active and dx == 0.0 and dy == 0.0):
            pad = 8 if (self._target or dy != 0.0) else 0
            cr.rectangle(-pad, -pad, alloc.width + 2 * pad, alloc.height + 2 * pad)
            cr.clip()
        if dx != 0.0 or dy != 0.0:
            cr.translate(dx, dy)
        if self._alpha.active or alpha < 0.999:
            cr.push_group()
            Gtk.Bin.do_draw(self, cr)
            cr.pop_group_to_source()
            cr.paint_with_alpha(alpha)
        else:
            Gtk.Bin.do_draw(self, cr)
        if self._highlight.value > 0.01 and self.history is not None:
            palette = self.history.store.desktop.settings.appearance.effective_palette()
            rounded_rect(cr, 1.0, 1.0, max(2, alloc.width - 2), max(2, alloc.height - 2), 16)
            cr.set_source_rgba(*rgb(palette, 'accent'), 0.16 * min(1.0, self._highlight.value))
            cr.fill_preserve()
            cr.set_line_width(1.5)
            cr.set_source_rgba(*rgb(palette, 'accent'), 0.45 * min(1.0, self._highlight.value))
            cr.stroke()
        cr.restore()
        return False


def label(text, style='', wrap=False):
    item = Gtk.Label(label=text, xalign=0)
    if style:
        for cls in style.split():
            item.get_style_context().add_class(cls)
    if wrap:
        item.set_line_wrap(True)
        item.set_line_wrap_mode(Pango.WrapMode.WORD_CHAR)
        item.set_width_chars(28)
        item.set_max_width_chars(42)
    else:
        item.set_ellipsize(Pango.EllipsizeMode.END)
        item.set_max_width_chars(1)
    return item


def button(name, callback, icon=None):
    item = Gtk.Button()
    if icon:
        item.add(Gtk.Image.new_from_icon_name(icon+'-symbolic', Gtk.IconSize.MENU))
        item.set_tooltip_text(name)
    else:
        title = tag(name)
        title.set_xalign(.5)
        item.add(title)
    item.get_accessible().set_name(name)
    item.connect('clicked', lambda *_: callback())
    return item


def footer_button(name, callback, accent_badge=False):
    item = Gtk.Button()
    item.get_style_context().add_class('footer-cmd')
    box = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=6, halign=Gtk.Align.CENTER)
    title = Gtk.Label(label=name)
    title.set_ellipsize(Pango.EllipsizeMode.END)
    badge = Gtk.Label(label='0')
    badge.get_style_context().add_class('count')
    if accent_badge:
        badge.get_style_context().add_class('unseen')
    badge.set_no_show_all(True)
    badge.set_valign(Gtk.Align.CENTER)
    box.pack_start(title, False, False, 0)
    box.pack_start(badge, False, False, 0)
    item.add(box)
    item.title_label = title
    item.count_label = badge
    item.get_accessible().set_name(name)
    item.connect('clicked', lambda *_: callback())
    return item


class EmptyBellGlyph(Gtk.DrawingArea):
    """Quiet outline bell illustration for the caught-up empty state."""
    def __init__(self, history):
        super().__init__()
        self.history = history
        self.set_size_request(36, 36)
        self.set_halign(Gtk.Align.CENTER)
        self.connect('draw', self._draw)

    def _draw(self, widget, cr):
        palette = self.history.store.desktop.settings.appearance.effective_palette()
        w, h = widget.get_allocated_width(), widget.get_allocated_height()
        cr.save()
        cr.translate((w - 28) / 2.0, (h - 28) / 2.0)
        cr.scale(1.4, 1.4)
        cr.set_line_join(cairo.LINE_JOIN_ROUND)
        cr.set_line_cap(cairo.LINE_CAP_ROUND)
        cr.set_line_width(1.5)
        cr.set_source_rgba(*rgb(palette, 'fg_secondary'), 0.68)
        cr.move_to(3, 15)
        cr.curve_to(6, 11, 2, 3, 10, 3)
        cr.curve_to(18, 3, 14, 11, 17, 15)
        cr.close_path()
        cr.stroke()
        cr.move_to(10, 1.8)
        cr.line_to(10, 3)
        cr.move_to(8, 18)
        cr.curve_to(9, 19.2, 11, 19.2, 12, 18)
        cr.stroke()
        cr.restore()
        return False


class ActivityProgressBar(Gtk.DrawingArea):
    """4px rounded linear progress bar for measurable live Activities."""
    def __init__(self, history, progress=0.0):
        super().__init__()
        self.history = history
        self.progress = max(0.0, min(1.0, float(progress)))
        self.set_size_request(-1, 6)
        self.set_hexpand(True)
        self.connect('draw', self._draw)

    def set_progress(self, progress):
        self.progress = max(0.0, min(1.0, float(progress)))
        self.queue_draw()

    def _draw(self, widget, cr):
        palette = self.history.store.desktop.settings.appearance.effective_palette()
        w = float(widget.get_allocated_width())
        h = float(widget.get_allocated_height())
        track_h = 4.0
        y = (h - track_h) * 0.5
        r = track_h * 0.5
        rounded_rect(cr, 0.0, y, max(4.0, w), track_h, r)
        cr.set_source_rgba(*rgb(palette, 'fg_secondary'), 0.22)
        cr.fill()
        fill_w = max(track_h, w * self.progress) if self.progress > 0.005 else 0.0
        if fill_w > 0.0:
            rounded_rect(cr, 0.0, y, min(w, fill_w), track_h, r)
            cr.set_source_rgb(*rgb(palette, 'accent'))
            cr.fill()
        return False


def _tnum_label(text, style=''):
    item = label(text, style)
    attrs = Pango.AttrList()
    attrs.insert(Pango.attr_font_features_new('tnum=1'))
    item.set_attributes(attrs)
    return item


class DigestCard:
    """What a quiet period held back, assembled on this computer from the list itself."""
    def __init__(self, history, digest):
        self.history, self.store = history, history.store
        self.box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=6)
        self.box.get_style_context().add_class('digest-card')
        self.box.get_accessible().set_role(Atk.Role.PANEL)
        heading = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=2)
        self.title, self.subtitle = label('', 'digest-title'), label('', 'digest-muted')
        heading.add(self.title)
        heading.add(self.subtitle)
        self.box.add(heading)
        self.highlights = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=4)
        self.box.add(self.highlights)
        if digest['kind'] == 'current':
            self.shown = None
            self.update(digest)
            return
        actions = Gtk.Box(spacing=GAP)
        self.summarize = None
        if self.store.assistant_available():
            self.summarize = button('Summarize in Assistant…', self.store.summarize_digest)
            self.summarize.get_accessible().set_description('Opens a draft. Nothing is sent until you press Send.')
            actions.pack_start(self.summarize, True, True, 0)
        self.dismiss = button('Dismiss', self.store.dismiss_quiet_digest)
        self.dismiss.get_accessible().set_name('Dismiss digest')
        self.dismiss.get_accessible().set_description('The notifications stay in the list')
        actions.pack_start(self.dismiss, self.summarize is None, True, 0)
        self.box.add(actions)
        self.first = self.summarize or self.dismiss
        self.shown = None
        self.update(digest)

    def update(self, digest):
        if digest == self.shown:
            return
        self.shown = digest
        title, subtitle = digest_title(digest), digest_subtitle(digest)
        self.title.set_text(title)
        self.subtitle.set_text(subtitle)
        self.subtitle.set_tooltip_text(', '.join(f"{g['name']} ({g['count']})" for g in digest['groups']))
        self.box.get_accessible().set_name(f'{title}, {subtitle}')
        for child in self.highlights.get_children():
            child.destroy()
        for item in digest['highlights']:
            row = Gtk.Box(spacing=6)
            name = tag(item['name'], 'digest-app')
            name.set_ellipsize(Pango.EllipsizeMode.END)
            name.set_max_width_chars(14)
            row.pack_start(name, False, False, 0)
            row.pack_start(label(item['summary'] or 'New notification', 'digest-line'), True, True, 0)
            self.highlights.add(row)
        self.highlights.show_all()


class ActivityRow:
    """In-place updatable live operation card inside the Super+N Activities section."""
    def __init__(self, history, item):
        self.history = history
        self.item = item
        self.item_id = item.id
        self.activities = _activities_controller(history.store.desktop)
        self.wrap = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=0)
        self.card = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=6)
        self.card.get_style_context().add_class('activity-card')
        self.wrap.add(self.card)

        self.main_btn = Gtk.Button()
        self.main_btn.get_style_context().add_class('activity-main')
        self.main_btn.is_activity_row = True
        self.main_btn.activity_id = item.id
        self.main_btn.connect('clicked', lambda *_: self.open_activity())
        self.card.add(self.main_btn)

        head = Gtk.Box(spacing=GAP)
        icon_surf = history.store.desktop.switcher.resolver.icon_surface(
            item.icon_key, item.app_name, 28, 2
        )
        self.icon_image = Gtk.Image.new_from_surface(icon_surf)
        self.icon_image.set_valign(Gtk.Align.START)
        head.add(self.icon_image)

        lines = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=3)
        head.pack_start(lines, True, True, 0)
        top = Gtk.Box(spacing=6)
        self.app_label = label(item.app_name, 'app')
        self.app_label.set_max_width_chars(18)
        top.add(self.app_label)
        self.badge_label = _tnum_label('', 'activity-pct')
        self.badge_label.set_max_width_chars(-1)
        top.pack_end(self.badge_label, False, False, 0)
        lines.add(top)

        self.title_label = label(item.label, 'activity-title')
        lines.add(self.title_label)
        self.status_label = label('', 'activity-meta')
        self.status_label.set_no_show_all(True)
        lines.add(self.status_label)
        self.progress_bar = ActivityProgressBar(history, item.progress or 0.0)
        self.progress_bar.set_no_show_all(True)
        lines.add(self.progress_bar)
        self.main_btn.add(head)

        self.controls = Gtk.Box(spacing=2)
        self.controls.get_style_context().add_class('activity-controls')
        self.controls.set_no_show_all(True)
        self.card.add(self.controls)

        self._kind = None
        self.prev_btn = self.play_btn = self.next_btn = self.cancel_btn = None
        self.update(item)

    def _build_controls(self, kind):
        for child in self.controls.get_children():
            child.destroy()
        self.prev_btn = self.play_btn = self.next_btn = self.cancel_btn = None
        self._kind = kind
        if kind == 'playback':
            self.controls.set_homogeneous(True)
            self.prev_btn = button('Previous', lambda: self._mpris('previous'))
            self.prev_btn.get_style_context().add_class('seg-first')
            self.prev_btn.is_activity_control = True
            self.play_btn = button('Pause', lambda: self._mpris('pause'))
            self.play_btn.is_activity_control = True
            self.next_btn = button('Next', lambda: self._mpris('next'))
            self.next_btn.get_style_context().add_class('seg-last')
            self.next_btn.is_activity_control = True
            for btn in (self.prev_btn, self.play_btn, self.next_btn):
                self.controls.add(btn)
                btn.show_all()
        else:
            self.controls.set_homogeneous(False)
            self.cancel_btn = button('Cancel', self._cancel)
            self.cancel_btn.get_style_context().add_class('activity-cancel')
            self.cancel_btn.is_activity_control = True
            self.controls.pack_end(self.cancel_btn, False, False, 0)
            self.cancel_btn.show_all()

    def _mpris(self, action):
        if self.activities is not None:
            self.activities.mpris_action(self.item_id, action)

    def _cancel(self):
        if self.activities is not None and self.item.can_stop and not self.item.stopping:
            self.activities.stop(self.item_id)

    def open_activity(self):
        if self.activities is not None and self.activities.show(self.item_id):
            self.history.store.hide()

    def update(self, item):
        self.item = item
        self.app_label.set_text(item.app_name)
        self.title_label.set_text(item.label)
        if item.status:
            self.status_label.set_text(item.status)
            self.status_label.show()
        else:
            self.status_label.hide()

        if item.stopping:
            badge_text = 'Stopping…'
        elif item.measurable:
            badge_text = f'{item.percent}%'
        elif item.kind == 'playback':
            badge_text = 'Playing'
        else:
            # A status line already says what the job is doing, and it may be waiting.
            badge_text = '' if item.status else 'Running'
        self.badge_label.set_text(badge_text)

        if item.measurable and item.progress is not None:
            self.progress_bar.set_progress(item.progress)
            self.progress_bar.show()
        else:
            self.progress_bar.hide()

        acc_parts = [item.app_name, item.label]
        if item.status:
            acc_parts.append(item.status)
        if item.measurable:
            acc_parts.append(f'{item.percent} percent')
        elif item.stopping:
            acc_parts.append('Stopping')
        elif item.kind == 'playback':
            acc_parts.append('Playing')
        self.main_btn.get_accessible().set_name(', '.join(acc_parts))

        if self._kind != item.kind:
            self._build_controls(item.kind)

        if item.kind == 'playback':
            self.controls.show()
            self.prev_btn.set_sensitive(bool(item.can_prev))
            playing = item.playback_status == 'Playing'
            play_lbl = 'Pause' if playing else 'Play'
            self.play_btn.get_child().set_text(play_lbl)
            self.play_btn.get_accessible().set_name(play_lbl)
            self.play_btn.set_sensitive(bool(item.can_pause if playing else item.can_play))
            self.next_btn.set_sensitive(bool(item.can_next))
        else:
            show_ctrl = bool(item.can_stop or item.stopping)
            self.controls.set_visible(show_ctrl)
            if self.cancel_btn is not None:
                text = 'Stopping…' if item.stopping else 'Cancel'
                self.cancel_btn.get_child().set_text(text)
                self.cancel_btn.get_accessible().set_name(f'{text} {item.label}')
                self.cancel_btn.set_sensitive(bool(item.can_stop and not item.stopping))


class History:
    """Snapshot grouping and focus stay put until the reader asks to refresh."""
    def __init__(self, store, monitor, *, focus_activities=False, focus_entry=None, preview=False, pulled=False):
        self.pulled = pulled
        self.store, self.monitor = store, monitor
        self.redacted = store.hidden('history')
        self.rows = []
        self.activity_rows = []
        self.activity_widgets = {}
        self.activities_open = True
        self.focus_activities = bool(focus_activities)
        self.focus_entry = focus_entry
        self.activities_section = None
        self.activities_header_btn = None
        self.activities_count_lbl = None
        self.activities_chevron = None
        self.activities_revealer = None
        self.activities_items_box = None
        self.digest_card = None
        self.ambient_digest_card = None
        self.ambient_digest_cleared = False
        self.sections = {}
        self.section_counts = {}
        self._open_timer = 0
        self._open_alpha = Spring(1.0 if reduced_motion() else 0.0, EFFECTS_DEFAULT, quantum=0.008)
        self._closing = False

        self.backdrop = None
        geom = monitor.get_geometry()
        card_width = min(POLICY['listWidth'], max(280, geom.width - 2 * GAP))
        w = self.window = Gtk.OffscreenWindow() if preview else Gtk.Window()
        w.set_title('Notifications')
        w.set_name('history')
        w.set_resizable(False)
        visual = w.get_screen().get_rgba_visual()
        if visual:
            w.set_visual(visual)
        if not preview:
            self._map_layers(w, store, monitor)
        w.set_size_request(card_width, -1)
        w.connect('key-press-event', self.key)
        self.root = root = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=GAP)
        root.set_name('history-card')
        w.add(root)
        self._screen = w.get_screen()
        self.css = Gtk.CssProvider()
        self.style()
        Gtk.StyleContext.add_provider_for_screen(self._screen, self.css, 855)
        w.connect('destroy', self._on_window_destroy)

        title = Gtk.Box(spacing=6)
        title.pack_start(label('Notifications', 'heading'), True, True, 0)
        # Shown only while something waits. Its place in the header keeps the list still when it comes.
        self.refresh = button('Show New', self.snapshot)
        self.refresh.set_tooltip_text('Show new activity')
        self.refresh.get_accessible().set_name('Show new activity')
        self.refresh.set_no_show_all(True)
        self.refresh.get_style_context().add_class('pending')
        settings_btn = button('Notification settings', self.settings, 'applications-system')
        settings_btn.get_style_context().add_class('icon-btn')
        self.close_btn = close_btn = button('Close', store.hide, 'window-close')
        close_btn.get_style_context().add_class('icon-btn')
        for item in (self.refresh, settings_btn, close_btn):
            item.set_valign(Gtk.Align.CENTER)
        title.add(self.refresh)
        title.add(settings_btn)
        title.add(close_btn)
        root.pack_start(title, False, False, 0)

        tools = Gtk.Box(spacing=GAP)
        tools.get_style_context().add_class('dnd-bar')
        dnd_label_hit = Gtk.EventBox()
        dnd_label_hit.set_visible_window(False)
        dnd_text = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, valign=Gtk.Align.CENTER)
        dnd_text.add(label('Do Not Disturb', 'dnd-title'))
        self.dnd_note = label('Alerts wait here, without a sound', 'muted')
        self.dnd_note.show()
        self.dnd_note.set_no_show_all(True)
        self.dnd_note.set_visible(store.dnd)
        dnd_text.add(self.dnd_note)
        dnd_label_hit.add(dnd_text)
        self.dnd = Gtk.Switch(valign=Gtk.Align.CENTER)
        self.dnd.get_accessible().set_name('Do Not Disturb')
        self.dnd.set_active(store.dnd)
        self.dnd.connect('notify::active', self.set_dnd)
        dnd_label_hit.connect('button-press-event',
                              lambda *_: self.dnd.set_active(not self.dnd.get_active()) or True)
        tools.pack_start(dnd_label_hit, True, True, 0)
        tools.add(self.dnd)
        root.pack_start(tools, False, False, 0)
        if preview:
            w.show_all()
            return

        self.error = label('', 'muted', True)
        self.error.set_no_show_all(True)
        root.pack_start(self.error, False, False, 0)
        if self.redacted or not store.owned:
            if not self.redacted and _activities_controller(store.desktop) is not None:
                self._ensure_activities_section(root)
                self.sync_activities(rebuild=True)
            text = ('Notifications are hidden during sharing or capture.' if self.redacted else
                    'Another notification service is handling alerts and history.')
            root.add(label(text, 'muted', True))
            self.refresh.set_sensitive(False)
            w.show_all()
            if self.activities_section is not None:
                self.activities_section.set_visible(bool(self.activity_rows))
            self._start_entrance()
            if self.focus_activities and self.activity_rows:
                self.focus_activities = False
                self.activity_rows[0].main_btn.grab_focus()
            else:
                self.dnd.grab_focus()
            return

        self.filters = filters = Gtk.Box(spacing=GAP)
        self.search = Gtk.SearchEntry()
        self.search.set_placeholder_text('Search')
        self.search.get_accessible().set_name('Search notifications')
        self.search.set_width_chars(6)
        self.search.connect('changed', self.populate)
        filters.pack_start(self.search, True, True, 0)
        self.sources = Gtk.ComboBoxText()
        self.sources.get_accessible().set_name('Filter by application')
        self.sources.set_size_request(124, -1)
        self.sources.get_cells()[0].set_property('ellipsize', Pango.EllipsizeMode.END)
        self.sources.get_cells()[0].set_property('width-chars', 8)
        self.source_handler = self.sources.connect('changed', self.populate)
        filters.add(self.sources)
        root.pack_start(filters, False, False, 0)

        dodge, _ = dock_place.visibility(store.desktop)
        dock_reserve = 0 if dodge or dock_place.position(store.desktop) != 'bottom' else (SIZE['dockSlot'] + 2 * SIZE['dockInset'] + SIZE['dockMargin'])
        max_win_h = max(260, geom.height - SIZE['panel'] - dock_reserve - 2 * GAP)
        max_list_h = max(120, max_win_h - 208)

        self.scroller = scroller = Gtk.ScrolledWindow()
        scroller.set_policy(Gtk.PolicyType.NEVER, Gtk.PolicyType.AUTOMATIC)
        scroller.set_propagate_natural_height(True)
        scroller.set_max_content_height(max_list_h)
        self.list = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=GAP)
        scroller.add(self.list)
        root.pack_start(scroller, True, True, 0)

        self.footer_box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=GAP)
        self.footer_rule = Gtk.Separator()
        self.footer_box.add(self.footer_rule)
        commands = Gtk.Box(spacing=GAP, homogeneous=True)
        self.mark_button = footer_button('Mark all seen', self.mark, accent_badge=True)
        self.clear_button = footer_button('Clear earlier', self.clear, accent_badge=False)
        commands.add(self.mark_button)
        commands.add(self.clear_button)
        self.footer_box.add(commands)
        root.pack_end(self.footer_box, False, False, 0)
        w.show_all()
        self._start_entrance()
        self.snapshot()

    def _map_layers(self, w, store, monitor):
        # Transparent click-outside backdrop placed immediately behind the card.
        bd = self.backdrop = Gtk.Window()
        bd.set_title('Notifications Backdrop')
        bd.set_name('history-backdrop')
        if bd_visual := bd.get_screen().get_rgba_visual():
            bd.set_visual(bd_visual)
        Layer.init_for_window(bd)
        Layer.set_namespace(bd, 'lumenstep-notifications-backdrop')
        Layer.set_monitor(bd, monitor)
        Layer.set_layer(bd, Layer.Layer.OVERLAY)
        Layer.set_keyboard_mode(bd, Layer.KeyboardMode.NONE)
        Layer.set_exclusive_zone(bd, -1)
        for edge in (Layer.Edge.LEFT, Layer.Edge.RIGHT, Layer.Edge.TOP, Layer.Edge.BOTTOM):
            Layer.set_anchor(bd, edge, True)
        bd.set_app_paintable(True)
        bd.connect('draw', self._draw_backdrop)
        backdrop_hit = Gtk.EventBox()
        backdrop_hit.set_visible_window(False)
        backdrop_hit.connect('button-press-event', lambda *_: store.hide() or True)
        bd.add(backdrop_hit)
        bd.show_all()

        Layer.init_for_window(w)
        Layer.set_namespace(w, 'lumenstep-notifications')
        Layer.set_monitor(w, monitor)
        Layer.set_layer(w, Layer.Layer.OVERLAY)
        Layer.set_keyboard_mode(w, Layer.KeyboardMode.EXCLUSIVE)
        Layer.set_exclusive_zone(w, 0)
        for edge in (Layer.Edge.RIGHT, Layer.Edge.TOP):
            Layer.set_anchor(w, edge, True)
            Layer.set_margin(w, edge, GAP)

    @staticmethod
    def _draw_backdrop(_widget, cr):
        cr.set_operator(cairo.OPERATOR_SOURCE)
        cr.set_source_rgba(0, 0, 0, 0)
        cr.paint()
        return True

    def _start_entrance(self):
        if self.pulled or reduced_motion():
            Gtk.Widget.set_opacity(self.root, 1.0)
            return
        self._open_alpha.value = 0.0
        self._open_alpha.target(1.0, spec=EFFECTS_DEFAULT, quantum=0.008, reduced=False)
        Gtk.Widget.set_opacity(self.root, 0.0)
        if not self._open_timer:
            self._open_timer = GLib.timeout_add(16, self._tick_entrance)

    def _tick_entrance(self):
        active = self._open_alpha.advance()
        if not self._closing and self.window is not None:
            Gtk.Widget.set_opacity(self.root, max(0.0, min(1.0, self._open_alpha.value)))
        if not active:
            self._open_timer = 0
            return False
        return True

    def _on_window_destroy(self, *_):
        self._closing = True
        if self._open_timer:
            GLib.source_remove(self._open_timer)
            self._open_timer = 0
        Gtk.StyleContext.remove_provider_for_screen(self._screen, self.css)
        if self.backdrop is not None:
            bd, self.backdrop = self.backdrop, None
            bd.destroy()

    def close(self):
        self._closing = True
        if self._open_timer:
            GLib.source_remove(self._open_timer)
            self._open_timer = 0
        if self.backdrop is not None:
            bd, self.backdrop = self.backdrop, None
            bd.destroy()
        if self.window is not None:
            win, self.window = self.window, None
            if not self.redacted and hasattr(self, 'list'):
                # The scroller only lets go of the list. Its cards point back here, so they would stay for good.
                self.list.destroy()
            win.destroy()
        self.rows.clear()

    def style(self):
        palette = self.store.desktop.settings.appearance.effective_palette()
        p = {k: '#%02x%02x%02x' % v for k, v in palette.items() if isinstance(v, tuple) and len(v) == 3}
        dark = palette.get('scheme') == 'dark'
        count_bg_rgb = appearance._mix_rgb(palette['card_bg'], palette['fg_secondary'], 0.20 if dark else 0.14)
        count_fg_rgb = appearance.ensure_contrast(palette['fg_secondary'], count_bg_rgb, 4.5)
        count_bd_rgb = appearance._mix_rgb(count_bg_rgb, count_fg_rgb, 0.24)
        unseen_bg_rgb = appearance._mix_rgb(palette['card_bg'], palette['accent_outline'], 0.26 if dark else 0.16)
        unseen_fg_rgb = appearance.ensure_contrast(palette['accent'], unseen_bg_rgb, 4.5)
        unseen_bd_rgb = appearance._mix_rgb(unseen_bg_rgb, unseen_fg_rgb, 0.32)
        plate_bg_rgb = (226, 232, 244) if dark else appearance._mix_rgb(palette['card_bg'], palette['fg_primary'], 0.05)
        child_bg_rgb = appearance._mix_rgb(palette['card_bg'], palette['window_bg'], 0.55 if dark else 0.45)
        dnd_bg_rgb = appearance._mix_rgb(palette['window_bg'], palette['card_bg'], 0.65)
        disabled_bd_rgb = appearance._mix_rgb(palette['window_bg'], palette['card_border'], 0.50)

        warn_hex = TOKENS['palette']['dark' if dark else 'light']['warning'].lstrip('#')
        warn_seed = tuple(int(warn_hex[i:i+2], 16) for i in (0, 2, 4))
        warn_bg_rgb = appearance._mix_rgb(palette['card_bg'], warn_seed, 0.10 if dark else 0.09)
        warn_fg_rgb = appearance.ensure_contrast(warn_seed, warn_bg_rgb, 4.5)
        warn_bd_rgb = appearance._mix_rgb(warn_bg_rgb, warn_fg_rgb, 0.42)

        def hx(c):
            return '#' + appearance.rgb_to_hex(c).lower()

        digest = {key: hx(value) for key, value in digest_colors(palette).items()}
        count_bg, count_fg, count_bd = hx(count_bg_rgb), hx(count_fg_rgb), hx(count_bd_rgb)
        unseen_bg, unseen_fg, unseen_bd = hx(unseen_bg_rgb), hx(unseen_fg_rgb), hx(unseen_bd_rgb)
        plate_bg = hx(plate_bg_rgb)
        child_bg = hx(child_bg_rgb)
        dnd_bg = hx(dnd_bg_rgb)
        disabled_bd = hx(disabled_bd_rgb)
        warn_bg, warn_fg, warn_bd = hx(warn_bg_rgb), hx(warn_fg_rgb), hx(warn_bd_rgb)
        shadow_rgba = 'rgba(0,0,0,0.42)' if dark else 'rgba(15,23,42,0.18)'

        look = self.store.desktop.settings.appearance.state
        family = appearance.sanitize_font_family(look.get('font_family'))
        scale = appearance.sanitize_font_size(look.get('font_size')) / appearance.DEFAULT_FONT_SIZE
        radius, pressed = TOKENS['radius']['button'], TOKENS['radius']['buttonPressed']
        css = f"""
          #history, #history-backdrop {{ background: transparent; }}
          #history * {{ font-family: {appearance.font_stack(14, family)}; }}
          #history-card {{ background: {p['window_bg']}; color: {p['fg_primary']};
            border: 1px solid {p['card_border']}; border-radius: 16px; padding: 12px;
            box-shadow: 0 10px 26px {shadow_rgba}; }}
          #history label, #history image {{ color: {p['fg_primary']}; font-size: 14px; }}
          #history label.heading {{ font-weight: 600; font-size: 18px; }}
          #history label.section {{ font-weight: 600; margin-top: 2px; font-size: 13px;
            color: {p['fg_secondary']}; }}
          #history label.section-count {{ font-size: 12px; font-weight: 600;
            color: {p['fg_secondary']}; opacity: 0.85; margin-top: 2px; }}
          #history label.muted {{ font-size: 12px; color: {p['fg_secondary']}; }}
          #history label.empty-title {{ font-size: 15px; font-weight: 600; color: {p['fg_primary']}; }}
          #history .dnd-bar {{ background: {dnd_bg}; border: 1px solid {p['card_border']};
            border-radius: 12px; padding: 8px 12px; }}
          #history label.dnd-title {{ font-weight: 500; }}
          /* The 38 x 22 track of a native switch. Its thumb grows from 12 to 16 when on. */
          #history switch {{ background: {p['switch_trough']}; border: none; box-shadow: none;
            border-radius: 99px; min-width: 38px; min-height: 22px; padding: 0; margin: 0;
            -gtk-outline-radius: 99px; }}
          #history switch:checked {{ background: {p['accent_control']}; }}
          #history switch image {{ color: transparent; -gtk-icon-transform: scale(0); }}
          #history switch slider {{ background: {p['knob_bg']}; border: none; box-shadow: none;
            border-radius: 99px; min-width: 12px; min-height: 12px; margin: 5px; }}
          #history switch:checked slider {{ min-width: 16px; min-height: 16px; margin: 3px; }}
          #history separator {{ background: {p['card_border']}; min-height: 1px; }}

          #history .notice {{ border-radius: 16px; border: 1px solid {p['card_border']};
            padding: 6px; background: {p['card_bg']};
            transition: border-color 120ms ease-out, background-color 120ms ease-out; }}
          #history .notice.unseen-card {{ border-color: {unseen_bd}; }}
          #history .notice.attention {{ background: {warn_bg}; border-color: {warn_bd}; }}
          #history .notice.attention label.attention-tag {{ color: {warn_fg}; font-size: 12px;
            font-weight: 600; }}
          #history .notice.stacked {{ margin: 0 0 8px;
            box-shadow: 0 3px 0 -1px {p['card_bg']}, 0 4px 0 0 {p['card_border']},
                        0 6px 0 -2px {p['card_bg']}, 0 7px 0 -1px {p['card_border']}; }}
          #history .notice image.plate {{ background: {plate_bg};
            border: 1px solid {p['card_border']}; border-radius: 10px; padding: 4px; }}
          #history .notice label.app {{ font-weight: 600; }}
          #history .notice .unread-dot {{ background: {p['accent']}; border-radius: 99px;
            min-width: 7px; min-height: 7px; margin: 0 2px; }}
          #history label.count {{ border-radius: 99px; padding: 1px 8px; font-size: 12px;
            font-weight: 600; background: {count_bg}; color: {count_fg};
            border: 1px solid {count_bd}; }}
          #history label.count.unseen {{ background: {unseen_bg}; color: {unseen_fg};
            border: 1px solid {unseen_bd}; }}
          #history .notice label.preview {{ font-size: 13px; color: {p['fg_secondary']}; }}
          #history .notice button.summary {{ padding: 5px 6px; border-radius: 12px;
            -gtk-outline-radius: 11px; }}

          /* Connected M3 Expressive message cards inside expanded stack */
          #history .notice .detail-list {{ padding: 4px 2px 2px; }}
          #history .notice .detail {{ background: {child_bg}; border: 1px solid {p['card_border']};
            padding: 8px 10px; border-radius: 6px; }}
          #history .notice .detail.first-child {{ border-top-left-radius: 12px;
            border-top-right-radius: 12px; }}
          #history .notice .detail.last-child {{ border-bottom-left-radius: 12px;
            border-bottom-right-radius: 12px; }}
          #history .notice .detail.only-child {{ border-radius: 12px; }}

          /* Digest of the last quiet period */
          #history .digest-card {{ background: {digest['ground']}; border: 1px solid {digest['border']};
            border-radius: 16px; padding: 12px; }}
          #history label.digest-title {{ font-size: 15px; font-weight: 600; color: {digest['ink']}; }}
          #history label.digest-muted {{ font-size: 13px; color: {digest['muted']}; }}
          #history label.digest-app {{ font-size: 13px; font-weight: 600; color: {digest['ink']}; }}
          #history label.digest-line {{ font-size: 13px; color: {digest['ink']}; }}
          #history .digest-card button label {{ font-size: 13px; font-weight: 600; color: {p['fg_primary']}; }}

          /* Buttons & inputs: the native button's round ends, which tighten on press */
          #history button, #history entry {{ background: {p['btn_bg']}; color: {p['fg_primary']};
            min-height: 30px; min-width: 28px; padding: 0 12px; border-radius: {radius}px;
            -gtk-outline-radius: {radius}px;
            box-shadow: none; border: 1px solid {p['card_border']};
            transition: background-color 90ms ease-out, border-radius 90ms cubic-bezier(0.2, 0, 0, 1),
                        border-color 90ms ease-out; }}
          #history button.icon-btn {{ min-width: 28px; min-height: 28px; padding: 0; }}
          #history entry {{ background: {p['input_bg']}; border-color: {p['input_border']}; }}
          #history button.pending {{ background: {p['accent']}; border-color: {p['accent']};
            min-height: 28px; }}
          #history button.pending label {{ color: {p['accent_fg']}; font-size: 13px; font-weight: 600; }}

          #history .notice button {{ background: transparent; border-color: transparent;
            padding: 0 6px; }}
          #history .notice button.card-dismiss {{ min-width: 28px; min-height: 28px;
            padding: 0 4px; border-radius: 10px; opacity: 0.72; }}
          #history .notice button.card-dismiss:not(:disabled):hover {{ opacity: 1.0;
            background: {p['btn_hover']}; }}
          #history .notice button.action {{ background: {p['btn_bg']};
            border-color: {p['card_border']}; padding: 0 10px; }}
          #history .notice button.action label {{ color: {p['accent_text_on_card']}; font-weight: 600; }}
          #history .notice button.snooze-btn {{ background: transparent;
            border-color: {p['card_border']}; padding: 0 10px; }}

          /* Connected snooze choice segment group (4px inner corners, 12px outer corners) */
          #history .notice .times {{ padding-top: 4px; }}
          #history .notice .times button {{ background: {p['btn_bg']};
            border-color: {p['card_border']}; border-radius: 4px; }}
          #history .notice .times button.seg-first {{ border-top-left-radius: 12px;
            border-bottom-left-radius: 12px; }}
          #history .notice .times button.seg-last {{ border-top-right-radius: 12px;
            border-bottom-right-radius: 12px; }}
          #history .notice .times button label {{ font-size: 13px; font-weight: 500; }}

          #history button.small {{ background: transparent; border-color: transparent;
            min-height: 28px; border-radius: 10px; }}
          #history button.small label {{ font-size: 13px; font-weight: 600;
            color: {p['accent_text_on_card']}; }}

          #history button:not(:disabled):hover {{ background: {p['btn_hover']}; }}
          #history .notice button:not(:disabled):hover {{ background: {p['btn_hover']}; }}
          #history .notice button.action:not(:disabled):hover {{ background: {p['btn_hover']}; }}
          #history .notice .times button:not(:disabled):hover {{ background: {p['btn_hover']}; }}
          #history button.small:not(:disabled):hover {{ background: {p['btn_bg']}; }}
          #history button.pending:not(:disabled):hover {{ background: {p['btn_hover']};
            border-color: {p['card_border']}; }}
          #history button.pending:not(:disabled):hover label {{ color: {p['fg_primary']}; }}

          #history button:not(:disabled):active,
          #history .notice button:not(:disabled):active,
          #history .notice button.summary:not(:disabled):active,
          #history .notice button.action:not(:disabled):active,
          #history .notice .times button:not(:disabled):active,
          #history button.small:not(:disabled):active,
          #history button.pending:not(:disabled):active {{ border-radius: {pressed}px; }}

          /* True HIG disabled state: quiet transparent surface, 46% ink, zero hover/press */
          #history button:disabled {{ background: transparent; border-color: {disabled_bd};
            box-shadow: none; }}
          #history .notice button:disabled,
          #history button.icon-btn:disabled {{ border-color: transparent; }}
          #history button:disabled label,
          #history button:disabled image {{ color: {p['fg_disabled']}; }}

          /* Live Activities section inside Super+N */
          #history button.activity-section-header {{ background: transparent;
            border-color: transparent; padding: 2px 4px; min-height: 24px; border-radius: 8px; }}
          #history button.activity-section-header:hover {{ background: {p['btn_hover']}; }}
          #history .activity-card {{ border-radius: 14px; border: 1px solid {unseen_bd};
            padding: 6px; background: {p['card_bg']}; }}
          #history .activity-card button.activity-main {{ background: transparent;
            border-color: transparent; padding: 4px 6px; border-radius: 10px; }}
          #history .activity-card button.activity-main:not(:disabled):hover {{
            background: {p['btn_hover']}; }}
          #history .activity-card label.activity-title {{ font-size: 13px; color: {p['fg_primary']}; }}
          #history .activity-card label.activity-meta {{ font-size: 12px; color: {p['fg_secondary']}; }}
          #history .activity-card label.activity-pct {{ font-size: 12px; font-weight: 600;
            color: {p['accent_text_on_card']}; font-feature-settings: "tnum"; }}
          #history .activity-card .activity-controls button {{ background: {p['btn_bg']};
            border-color: {p['card_border']}; border-radius: 4px; min-height: 28px; padding: 0 10px; }}
          #history .activity-card .activity-controls button.seg-first {{
            border-top-left-radius: 10px; border-bottom-left-radius: 10px; }}
          #history .activity-card .activity-controls button.seg-last {{
            border-top-right-radius: 10px; border-bottom-right-radius: 10px; }}
          #history .activity-card .activity-controls button.activity-cancel {{
            border-radius: 10px; }}
          #history .activity-card .activity-controls button label {{
            font-size: 12px; font-weight: 600; }}

          #history :focus {{ outline: 2px solid {p['accent_outline']}; outline-offset: -2px; }}
        """
        # Sizes above are for the default text size. Follow the one the person chose.
        css = re.sub(r'font-size: (\d+)px', lambda m: f'font-size: {round(int(m[1]) * scale)}px', css)
        self.css.load_from_data(css.encode())

    def settings(self):
        self.store.hide()
        self.store.desktop.settings.show('notifications')

    def set_dnd(self, switch, _):
        if switch.get_active() == self.store.dnd:
            self.dnd_note.set_visible(self.store.dnd)  # Turned on or off elsewhere.
            return
        try:
            self.store.set_preference('dnd', switch.get_active())
            self.dnd_note.set_visible(self.store.dnd)
            self.error.hide()
            self.sync_digest(admit=True)
        except OSError:
            switch.set_active(self.store.dnd)
            self.error.set_text('Could not save Do Not Disturb. Check the settings folder and try again.')
            self.error.show()

    def clear_filters(self):
        with self.sources.handler_block(self.source_handler):
            self.sources.set_active(0)
        if self.search.get_text():
            self.search.set_text('')
        else:
            self.populate()
        self.focus_first()

    def sync_digest(self, admit=False):
        """Keep the card current. Only a new snapshot or the person's own switch may add one."""
        if not hasattr(self, 'items') or self._closing or self.window is None:
            return
        filtering = self.search.get_text().split() or self.sources.get_active_id()
        digest = None if filtering else self.store.visible_digest()
        if self.digest_card and digest:
            self.digest_card.update(digest)
        elif self.digest_card:
            focus = self.window.get_focus()
            held_focus = focus and focus.is_ancestor(self.digest_card.box)
            self.digest_card.box.destroy()
            self.digest_card = None
            if held_focus:
                self.focus_first()
        elif digest and admit:
            self.digest_card = DigestCard(self, digest)
            self.list.pack_start(self.digest_card.box, False, False, 0)
            self.list.reorder_child(self.digest_card.box, 0)
            self.digest_card.box.show_all()

    def sync_ambient_digest(self, admit=False):
        """Refresh or remove the opt-in digest without retaining notification text."""
        if not hasattr(self, 'items') or self._closing or self.window is None:
            return
        if admit:
            self.ambient_digest_cleared = False
        filtering = self.search.get_text().split() or self.sources.get_active_id()
        digest = None
        if (not self.digest_card and not self.ambient_digest_cleared and not filtering and not self.redacted
                and not (self.store.runtime / 'locked').exists()):
            digest = self.store.ambient_digest(
                entry for entry, section in self.items if self.included(entry, section))
        if not digest:
            if self.ambient_digest_card:
                self.ambient_digest_card.box.destroy()
                self.ambient_digest_card = None
            return
        if self.ambient_digest_card:
            self.ambient_digest_card.update(digest)
            return
        self.ambient_digest_card = DigestCard(self, digest)
        self.list.pack_start(self.ambient_digest_card.box, False, False, 0)
        self.list.reorder_child(self.ambient_digest_card.box, 0)
        self.ambient_digest_card.box.show_all()

    def _ensure_activities_section(self, container):
        self.activities_section = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=6)
        self.activities_section.set_no_show_all(True)
        self.activities_header_btn = Gtk.Button()
        self.activities_header_btn.get_style_context().add_class('activity-section-header')
        self.activities_header_btn.connect('clicked', lambda *_: self.set_activities_open(not self.activities_open))
        hdr = Gtk.Box(spacing=6)
        hdr.pack_start(tag('Activities', 'section'), False, False, 0)
        self.activities_count_lbl = tag('', 'section-count')
        hdr.pack_start(self.activities_count_lbl, False, False, 0)
        hdr.pack_start(Gtk.Box(), True, True, 0)
        self.activities_chevron = ChevronGlyph(self, open_=self.activities_open)
        hdr.add(self.activities_chevron)
        self.activities_header_btn.add(hdr)
        hdr.show_all()
        self.activities_section.add(self.activities_header_btn)
        self.activities_revealer = SpringRevealer(initial_open=self.activities_open, history=self)
        self.activities_items_box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=6)
        self.activities_revealer.add(self.activities_items_box)
        self.activities_section.add(self.activities_revealer)
        self.activities_header_btn.show()
        self.activities_revealer.show()
        self.activities_items_box.show()
        self.activity_widgets.clear()
        self.activity_rows.clear()
        container.add(self.activities_section)

    def set_activities_open(self, open_):
        open_ = bool(open_)
        if self.activities_open == open_:
            return
        self.activities_open = open_
        if self.activities_chevron is not None:
            self.activities_chevron.set_open(open_)
        if self.activities_revealer is not None:
            self.activities_revealer.set_reveal_child(open_)
        if self.activities_header_btn is not None:
            self.activities_header_btn.get_accessible().notify_state_change(Atk.StateType.EXPANDED, open_)
            count = len(self.activity_rows)
            self.activities_header_btn.get_accessible().set_name(
                f'Activities, {count} live, ' + ('collapse' if open_ else 'expand')
            )

    def _filtered_activities(self):
        if self.store.hidden('activities'):
            return []
        act = _activities_controller(self.store.desktop)
        if act is None:
            return []
        source = self.sources.get_active_id() if hasattr(self, 'sources') else ''
        words = self.search.get_text().casefold().split() if hasattr(self, 'search') else []
        out = []
        for item in act.items():
            if source and source not in (item.app_id, item.app_key.removesuffix('.desktop'), item.app_key):
                continue
            if words:
                hay = ' '.join((item.app_name, item.label, item.status)).casefold()
                if not all(word in hay for word in words):
                    continue
            out.append(item)
        return out

    def sync_activities(self, rebuild=False):
        if self._closing or self.window is None or self.redacted or self.activities_section is None:
            return
        live = self._filtered_activities()
        live_ids = {it.id for it in live}
        focus = self.window.get_focus() if self.window else None
        focus_removed_idx = None

        # Remove finished / filtered-out rows without breaking surviving focus.
        for idx, row in enumerate(list(self.activity_rows)):
            if rebuild or row.item_id not in live_ids:
                if not rebuild and focus and focus.is_ancestor(row.wrap):
                    focus_removed_idx = idx
                self.activity_widgets.pop(row.item_id, None)
                self.activity_rows.remove(row)
                row.wrap.destroy()

        # Update existing rows in place and append new arrivals in start order.
        for item in live:
            row = self.activity_widgets.get(item.id)
            if row is not None:
                row.update(item)
            else:
                row = ActivityRow(self, item)
                self.activity_widgets[item.id] = row
                self.activity_rows.append(row)
                self.activities_items_box.add(row.wrap)
                row.wrap.show_all()
                row.update(item)

        count = len(self.activity_rows)
        self.activities_section.set_visible(count > 0)
        if self.activities_count_lbl is not None:
            self.activities_count_lbl.set_text(f'·  {count}' if count else '')
        if self.activities_header_btn is not None:
            self.activities_header_btn.get_accessible().set_name(
                f'Activities, {count} live, ' + ('collapse' if self.activities_open else 'expand')
            )
        if focus_removed_idx is not None:
            if self.activity_rows:
                target_idx = min(focus_removed_idx, len(self.activity_rows) - 1)
                self.activity_rows[target_idx].main_btn.grab_focus()
            elif hasattr(self, 'items'):
                self.focus_first()
        if hasattr(self, 'empty'):
            has_notifications = any(r.current() for r in self.rows)
            self.empty.set_visible(not has_notifications and count == 0)
            self.sync_filters()

    def snapshot(self):
        self.items = [(e, e.section) for e in reversed(self.store.entries.values())]
        self.refresh.set_sensitive(False)
        current = self.sources.get_active_id()
        source_names = {e.source: self.store.names.get(e.source, e.name) for e, _ in self.items}
        act = _activities_controller(self.store.desktop)
        if act is not None:
            for item in act.items():
                key = item.app_key.removesuffix('.desktop')
                source_names.setdefault(key, item.app_name)
        with self.sources.handler_block(self.source_handler):
            self.sources.remove_all()
            self.sources.append('', 'All apps')
            for source in sorted(source_names, key=lambda k: source_names[k].casefold()):
                self.sources.append(source, source_names[source])
            if not current or not self.sources.set_active_id(current):
                self.sources.set_active(0)
        self.populate()
        self.focus_first()

    def included(self, entry, section):
        # A timer may wake an item in place. Leave it for the next snapshot,
        # just like a new arrival. Ordinary seen transitions stay put.
        return self.store.live(entry) and (section != 'Later' or entry.snoozed_until is not None)

    def populate(self, *_, open_states=None, settled_bundles=None):
        for child in self.list.get_children():
            child.destroy()
        self.digest_card = None
        self.ambient_digest_card = None
        self.ambient_digest_cleared = False
        self.rows.clear()
        self.sections = {}
        self.section_counts = {}
        source = self.sources.get_active_id()
        words = self.search.get_text().casefold().split()
        filtering = bool(words or source)
        mark = 'Mark matches seen' if filtering else 'Mark all seen'
        self.mark_button.title_label.set_text(mark)
        self.mark_button.get_accessible().set_name(mark)
        sections = {name: {} for name in ('Needs attention', 'New', 'Later', 'Quiet', 'Earlier')}
        for e, initial in self.items:
            if not self.included(e, initial) or (source and source != e.source):
                continue
            if words:
                text = ' '.join((e.name, e.summary, e.body, e.topic)).casefold()
                if not all(word in text for word in words):
                    continue
            sections[initial].setdefault(e.bundle, []).append(e)
        for section, groups in sections.items():
            # Place collapsible Activities section directly between Needs attention and New.
            if section == 'New':
                self._ensure_activities_section(self.list)
            if not groups:
                continue
            strip = Gtk.Box(spacing=6)
            strip.pack_start(tag(section, 'section'), False, False, 0)
            sec_count = tag('', 'section-count')
            strip.pack_start(sec_count, False, False, 0)
            strip.pack_start(Gtk.Box(), True, True, 0)
            if section == 'Quiet':
                self.clear_quiet = button('Clear quiet', lambda: self.clear('Quiet'))
                self.clear_quiet.get_style_context().add_class('small')
                strip.add(self.clear_quiet)
            self.sections[section] = strip
            self.section_counts[section] = sec_count
            self.list.add(strip)
            bundles = list(groups.values())
            if section == 'Later':
                for entries in bundles:
                    entries.sort(key=lambda e: e.snoozed_until.timestamp())
                bundles.sort(key=lambda stack: stack[0].snoozed_until.timestamp())
            for entries in bundles:
                bundle_key = entries[0].bundle
                prior = (open_states or {}).get((section, bundle_key))
                row = Group(self, entries, section, prior_state=prior)
                self.rows.append(row)
                self.list.add(row.wrap)
                if settled_bundles and section == 'Earlier' and bundle_key in settled_bundles:
                    row.wrap.pulse_settle()

        self.empty = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=6)
        self.empty.set_margin_top(18)
        self.empty.set_margin_bottom(18)
        self.empty.add(EmptyBellGlyph(self))
        empty_heading = tag('No matching notifications' if filtering else 'All caught up',
                            'empty-title')
        empty_heading.set_xalign(0.5)
        empty_heading.set_justify(Gtk.Justification.CENTER)
        empty_sub = label('Try a different search term or app filter.' if filtering
                          else 'New alerts and reminders will appear here.', 'muted', True)
        empty_sub.set_xalign(0.5)
        empty_sub.set_justify(Gtk.Justification.CENTER)
        self.empty.add(empty_heading)
        self.empty.add(empty_sub)
        if filtering:
            reset = button('Clear filter', self.clear_filters)
            reset.set_halign(Gtk.Align.CENTER)
            reset.set_margin_top(4)
            self.empty.add(reset)
        self.list.add(self.empty)
        self.list.show_all()
        self.sync_digest(admit=True)
        self.sync_ambient_digest(admit=True)
        self.sync_activities(rebuild=True)
        self.sync()

    def sync(self):
        if not hasattr(self, 'items') or self._closing or self.window is None:
            return
        self.sync_digest()
        self.sync_ambient_digest()
        size = sum(self.included(e, section) for e, section in self.items)
        pending = size < len(self.store.entries)
        self.refresh.set_sensitive(pending)
        self.refresh.get_child().show()
        self.refresh.set_visible(pending)
        active = set()
        per_section = {name: 0 for name in ('Needs attention', 'New', 'Later', 'Quiet', 'Earlier')}
        mark_eligible = 0
        for row in self.rows:
            row.sync()
            if entries := row.current():
                active.add(row.section)
                per_section[row.section] = per_section.get(row.section, 0) + len(entries)
                for e in entries:
                    if not e.attention and not e.snoozed_until and (not e.seen or row.section == 'New'):
                        mark_eligible += 1
        for section, widget in self.sections.items():
            widget.set_visible(section in active)
            if count_lbl := self.section_counts.get(section):
                total = per_section.get(section, 0)
                count_lbl.set_text(f'·  {total}' if total else '')
        self.empty.set_visible(not active and not bool(self.activity_rows))
        self.sync_filters()
        earlier_total = per_section.get('Earlier', 0)
        can_mark = mark_eligible > 0
        can_clear = earlier_total > 0

        self.mark_button.set_sensitive(can_mark)
        self.mark_button.count_label.set_text(str(mark_eligible))
        self.mark_button.count_label.set_visible(can_mark)
        self.mark_button.set_tooltip_text(
            f'Mark {mark_eligible} notification{"s" if mark_eligible != 1 else ""} seen and move New to Earlier'
            if can_mark else 'All visible notifications are already marked seen')

        self.clear_button.set_sensitive(can_clear)
        self.clear_button.count_label.set_text(str(earlier_total))
        self.clear_button.count_label.set_visible(can_clear)
        self.clear_button.set_tooltip_text(
            f'Dismiss {earlier_total} seen notification{"s" if earlier_total != 1 else ""} in Earlier'
            if can_clear else (
                'Mark New notifications seen first, or use × on any card to dismiss it directly'
                if per_section.get('New', 0) else 'No earlier notifications to clear'))

        self.footer_box.set_visible(bool(active))

    def sync_filters(self):
        """Nothing to search means no search field. One in use stays until it is cleared."""
        self.filters.set_visible(bool(
            self.search.get_text() or self.sources.get_active_id() or self.activity_rows
            or any(row.current() for row in self.rows)))

    def mark(self):
        moved_bundles = set()
        preserved = {}
        for row in self.rows:
            entries = row.current()
            if not entries:
                continue
            bundle_key = entries[0].bundle
            if row.section in ('New', 'Quiet'):
                for e in entries:
                    e.seen = True
                if row.section == 'New':
                    moved_bundles.add(bundle_key)
                    if row.open:
                        preserved[('Earlier', bundle_key)] = (True, row.limit, dict(row.replies))
            elif row.open:
                preserved[(row.section, bundle_key)] = (True, row.limit, dict(row.replies))
        self.store.changed()
        self.regroup(open_states=preserved, settled_bundles=moved_bundles)

    def clear(self, section='Earlier'):
        departing = [row for row in self.rows if row.section == section and row.current()]
        if not departing:
            return
        self.ambient_digest_cleared = True
        for row in departing:
            for e in list(row.current()):
                self.store.close(e)
            self.rows.remove(row)
        self.sync()
        self.focus_first()
        for row in departing:
            row.wrap.collapse_and_destroy()

    def focus_first(self):
        if self.focus_activities and self.activity_rows:
            self.focus_activities = False
            self.focus_entry = None
            self.set_activities_open(True)
            self.activity_rows[0].main_btn.grab_focus()
            return
        target_entry, self.focus_entry = self.focus_entry, None
        self.focus_activities = False
        live_rows = [r for r in self.rows if r.current()]
        if target_entry is not None:
            match = next((r for r in live_rows if target_entry in r.entries), None)
            if match is None:
                match = next((r for r in live_rows if any(e.id == target_entry.id for e in r.entries)), None)
            if match is None:
                match = next((r for r in live_rows if r.entries and r.entries[0].bundle == target_entry.bundle), None)
            if match is not None:
                match.header.grab_focus()
                return
        if live_rows:
            live_rows[0].header.grab_focus()
        elif self.activity_rows and self.activities_open:
            self.activity_rows[0].main_btn.grab_focus()
        elif self.activity_rows and self.activities_header_btn is not None:
            self.activities_header_btn.grab_focus()
        elif hasattr(self, 'search') and self.filters.get_visible():
            self.search.grab_focus()
        else:
            self.close_btn.grab_focus()

    def regroup(self, selected=None, open_states=None, settled_bundles=None):
        # A local command may move a row, but never admit a concurrent arrival.
        self.items = [(e, e.section) for e, initial in self.items
                      if e is selected or self.included(e, initial)]
        self.populate(open_states=open_states, settled_bundles=settled_bundles)
        match = next((r for r in self.rows if selected in r.entries), None)
        if match:
            match.header.grab_focus()
        else:
            self.focus_first()

    def key(self, _, event):
        key = event.keyval
        focus = self.window.get_focus()
        if key == Gdk.KEY_Escape and focus and isinstance(focus.get_parent(), Gtk.Box):
            choices = focus.get_parent()
            if choices.get_style_context().has_class('times'):
                choices.revealer.set_reveal_child(False)
                choices.snooze_button.grab_focus()
                return True
        if key == Gdk.KEY_Escape or (key == Gdk.KEY_n and event.state & Gdk.ModifierType.SUPER_MASK):
            self.store.hide()
            return True
        if not hasattr(self, 'items'):
            return False
        if key == Gdk.KEY_f and event.state & Gdk.ModifierType.CONTROL_MASK:
            self.filters.show()
            self.search.grab_focus()
            return True
        rows = [r for r in self.rows if r.current()]
        row = next((r for r in rows if focus and focus.is_ancestor(r.box)), None)
        # Never let Delete touch live Activities or the Activities section header.
        if key == Gdk.KEY_Delete and (
            focus is self.activities_header_btn
            or any(focus and focus.is_ancestor(ar.wrap) for ar in self.activity_rows)
        ):
            return True
        if focus is self.activities_header_btn and key in (Gdk.KEY_Left, Gdk.KEY_Right):
            self.set_activities_open(key == Gdk.KEY_Right)
            return True
        if key in (Gdk.KEY_Up, Gdk.KEY_Down):
            nav = [self.digest_card.first] if self.digest_card else []
            for r in rows:
                if r.section == 'Needs attention':
                    nav.append(r.header)
            if self.activity_rows and self.activities_header_btn is not None:
                nav.append(self.activities_header_btn)
                if self.activities_open:
                    nav.extend(ar.main_btn for ar in self.activity_rows)
            for r in rows:
                if r.section != 'Needs attention':
                    nav.append(r.header)
            if self.digest_card and focus is self.digest_card.dismiss:
                focus = self.digest_card.first
            if nav and (focus in nav or focus == self.search or any(focus and focus.is_ancestor(ar.wrap) for ar in self.activity_rows)):
                step = 1 if key == Gdk.KEY_Down else -1
                if focus in nav:
                    idx = nav.index(focus) + step
                else:
                    idx = 0 if step > 0 else len(nav) - 1
                nav[max(0, min(idx, len(nav) - 1))].grab_focus()
                return True
        if row and key in (Gdk.KEY_Right, Gdk.KEY_Left) and (focus == row.header or key == Gdk.KEY_Left):
            row.expand(key == Gdk.KEY_Right)
        elif row and focus == row.header and key in (Gdk.KEY_Return, Gdk.KEY_KP_Enter):
            entries = row.current()
            if len(entries) == 1 and 'default' in entries[0].actions:
                row.invoke(entries[0], 'default')
            else:
                row.expand(not row.open)
        elif isinstance(focus, Gtk.Button) and key in (Gdk.KEY_space, Gdk.KEY_Return, Gdk.KEY_KP_Enter):
            # Layer-shell keyboard grabs do not always deliver a matching
            # release to the same button when the row changes size.
            if focus.is_sensitive():
                focus.clicked()
        elif row and key == Gdk.KEY_Delete:
            entries = row.current()
            item = getattr(focus, 'notification_entry', None)
            if not item and focus != row.header:
                return False
            if item or len(entries) == 1:
                row.dismiss(item or entries[0])
            else:
                row.expand(True)
        else:
            return False
        return True


def stamp(moment):
    clock = clock_format.format_time(moment)
    return clock if moment.date() == datetime.now().date() else f'{clock_format.format_date(moment)} · {clock}'


def tag(text, style='muted'):
    item = label(text, style)
    item.set_max_width_chars(-1)
    return item


def threads(entries):
    # Never infer a thread from the subject or the sender's display name.
    groups = {}
    for e in entries:
        key = e.group if e.stable and e.stable[2] else e.id
        groups.setdefault(key, []).append(e)
    return list(groups.values())


class Group:
    """One application in one section. Only build message controls on disclosure."""
    def __init__(self, history, entries, section, prior_state=None):
        self.history, self.entries, self.section = history, entries, section
        self.store = history.store
        self.wrap = SpringRevealer(initial_open=True, history=history)
        self.box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL)
        self.box.get_style_context().add_class('notice')
        if section == 'Needs attention':
            self.box.get_style_context().add_class('attention')
        self.wrap.add(self.box)

        self.top_row = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=2)
        self.header = Gtk.Button()
        self.header.get_style_context().add_class('summary')
        self.header.connect('clicked', lambda *_: self.expand(not self.open))
        self.top_row.pack_start(self.header, True, True, 0)

        self.stack_dismiss = None
        if section != 'Needs attention':
            self.stack_dismiss = button('Dismiss', self.dismiss_stack, 'window-close')
            self.stack_dismiss.get_style_context().add_class('card-dismiss')
            self.stack_dismiss.set_valign(Gtk.Align.START)
            self.stack_dismiss.set_margin_top(4)
            self.top_row.pack_end(self.stack_dismiss, False, False, 0)
        self.box.add(self.top_row)

        was_open = bool(prior_state and prior_state[0])
        self.reveal = SpringRevealer(initial_open=was_open, history=history)
        self.details = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=3)
        self.details.get_style_context().add_class('detail-list')
        self.reveal.add(self.details)
        self.box.add(self.reveal)
        self.open = was_open
        self.limit = prior_state[1] if prior_state else POLICY['stackPage']
        self.replies = dict(prior_state[2]) if prior_state else {}
        self.chevron = None
        self.rendered = None
        self.signature = None
        self._departing = False

    def current(self):
        return [e for e in self.entries if self.history.included(e, self.section)]

    def sync(self):
        if self._departing:
            return
        entries = self.current()
        signature = [(e.id, bool(e.actions), e.seen) for e in entries]
        if self.signature == signature:
            return
        self.signature = signature
        focus = self.history.window.get_focus() if self.history.window else None
        if not entries:
            self._departing = True
            if focus and focus.is_ancestor(self.box):
                self.move_focus()
            if self in self.history.rows:
                self.history.rows.remove(self)
            self.wrap.collapse_and_destroy()
            return
        self.summary(entries)
        content = [(e.id, bool(e.actions)) for e in entries]
        if self.open and self.rendered != content:
            if focus and focus.is_ancestor(self.details):
                self.header.grab_focus()
            self.messages(entries)
            self.rendered = content

    def summary(self, entries):
        if child := self.header.get_child():
            child.destroy()
        e = entries[0]
        groups = threads(entries)
        style = self.box.get_style_context()
        stacked = len(entries) > 1 and not self.open
        (style.add_class if stacked else style.remove_class)('stacked')
        has_unseen = any(not item.seen for item in entries) and self.section in ('New', 'Quiet')
        (style.add_class if has_unseen else style.remove_class)('unseen-card')

        head = Gtk.Box(spacing=GAP)
        app = APP_ICONS.get(e.source, e.source)
        if e.symbol:
            image = Gtk.Image.new_from_icon_name(e.symbol, Gtk.IconSize.LARGE_TOOLBAR)
            image.set_pixel_size(24)
        else:
            icon = self.store.desktop.switcher.resolver.icon_surface(
                app, e.name if e.source != UNKNOWN else 'Application', SIZE['control'] if app != e.source else 24, 2)
            image = Gtk.Image.new_from_surface(icon)
        image.set_valign(Gtk.Align.START)
        if e.symbol or app == e.source:
            image.get_style_context().add_class('plate')
        head.add(image)

        lines = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=3)
        head.pack_start(lines, True, True, 0)
        caption = Gtk.Box(spacing=6)
        name = label(e.name, 'app')
        name.set_max_width_chars(16)
        caption.add(name)

        if self.section == 'Needs attention':
            warn_lbl = tag('Needs attention' if len(entries) == 1 else f'{len(entries)} alerts',
                           'attention-tag')
            caption.add(warn_lbl)
        elif len(entries) > 1:
            count = tag(str(len(entries)), 'count')
            if has_unseen:
                count.get_style_context().add_class('unseen')
            caption.add(count)
        elif has_unseen:
            dot = Gtk.Box()
            dot.get_style_context().add_class('unread-dot')
            dot.set_valign(Gtk.Align.CENTER)
            caption.add(dot)

        when = ('Back ' if e.snoozed_until else '') + stamp(e.snoozed_until or e.when)
        caption.pack_end(tag(when), False, False, 0)
        lines.add(caption)
        subject = e.summary or 'Notification'
        if not self.open:
            lines.add(label(subject))
            if len(groups) > 1:
                lines.add(label(groups[1][0].summary, 'preview'))
            elif e.topic and self.section == 'Quiet':
                lines.add(label(e.topic.capitalize(), 'preview'))

        self.chevron = ChevronGlyph(self.history, open_=self.open)
        head.add(self.chevron)
        self.header.add(head)
        head.show_all()

        total = '1 notification' if len(entries) == 1 else f'{len(entries)} notifications'
        self.header.get_accessible().set_name(
            f'{e.name}, {total}, {subject}, {when}, ' +
            ('collapse' if self.open else 'expand'))
        if self.stack_dismiss is not None:
            dismiss_title = (f'Dismiss {subject}' if len(entries) == 1
                             else f'Dismiss {len(entries)} {e.name} notifications')
            self.stack_dismiss.set_tooltip_text(dismiss_title)
            self.stack_dismiss.get_accessible().set_name(dismiss_title)

    def command(self, box, e, key):
        title = e.actions[key] or ('Open' if key == 'default' else 'Review')
        item = button(title, lambda: self.invoke(e, key))
        item.get_style_context().add_class('action')
        item.set_tooltip_text(title)
        item.set_size_request(84, -1)
        item.notification_entry = e
        box.add(item)

    def expand(self, open_):
        if self.open == open_:
            return
        was_open = self.open
        self.open = open_
        self.header.grab_focus()
        if open_:
            for e in self.current():
                e.seen = True
            self.store.changed()
        self.signature = None
        self.sync()
        if self.chevron is not None:
            self.chevron.set_open(was_open, instant=True)
            self.chevron.set_open(open_, instant=False)
        self.header.get_accessible().notify_state_change(Atk.StateType.EXPANDED, open_)
        self.reveal.set_reveal_child(open_)

    def messages(self, entries):
        for widget in self.details.get_children():
            widget.destroy()
        groups = threads(entries)
        self.page(self.details, groups, 0, self.limit)
        self._refresh_connected_radii()
        self.details.show_all()

    def _refresh_connected_radii(self):
        cards = []

        def collect(container):
            for ch in container.get_children():
                if isinstance(ch, Gtk.Box) and ch.get_style_context().has_class('detail'):
                    cards.append(ch)
                elif isinstance(ch, Gtk.Container):
                    collect(ch)

        collect(self.details)
        total = len(cards)
        for idx, card in enumerate(cards):
            ctx = card.get_style_context()
            for cls in ('first-child', 'last-child', 'only-child'):
                ctx.remove_class(cls)
            if total == 1:
                ctx.add_class('only-child')
            elif idx == 0:
                ctx.add_class('first-child')
            elif idx == total - 1:
                ctx.add_class('last-child')

    def page(self, box, items, offset, end, thread=None):
        # Insert in place. Keep the existing controls and their accessible
        # objects alive when another page opens under them.
        first = None
        for item in items[offset:end]:
            if thread is None:
                branch = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=3)
                box.add(branch)
                key = item[0].group
                child = self.page(branch, item, 0, self.replies.get(key, 1), key)
            else:
                child = self.message(box, item)
            first = first or child
        if end < len(items):
            remaining = len(items) - end
            name = f'Show more ({remaining} remaining)'
            if thread is not None:
                name = '1 earlier message' if remaining == 1 else f'{remaining} earlier messages'

            def more():
                if not self.open or self.rendered != [(e.id, bool(e.actions)) for e in self.current()]:
                    self.sync()
                    return
                limit = end + POLICY['stackPage']
                if thread is None:
                    self.limit = limit
                else:
                    self.replies[thread] = limit
                next_item = self.page(box, items, end, limit, thread)
                self._refresh_connected_radii()
                box.show_all()
                next_item.child_focus(Gtk.DirectionType.TAB_FORWARD)
                control.destroy()

            control = button(name, more)
            control.get_style_context().add_class('small')
            box.add(control)
        return first

    def message(self, box, e):
        content = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=4)
        content.get_style_context().add_class('detail')
        box.add(content)
        meta = stamp(e.when)
        if e.snoozed_until:
            meta = 'Back at ' + stamp(e.snoozed_until)
        elif e.topic and self.section == 'Quiet':
            meta = e.topic.capitalize() + '  ·  ' + meta
        content.add(label(meta, 'muted'))
        content.add(label(e.summary, 'app', wrap=True))
        if e.body:
            content.add(label(e.body, wrap=True))
        controls = Gtk.Box(spacing=6)
        content.add(controls)
        keys = sorted(e.actions, key=lambda key: key != 'default')
        inline = 2 if self.history.monitor.get_geometry().width >= POLICY['listWidth'] + 2*GAP else 1
        for key in keys[:inline]:
            self.command(controls, e, key)

        options_rev = SpringRevealer(initial_open=False, history=self.history)
        options = Gtk.Box(spacing=2, homogeneous=True)
        options.get_style_context().add_class('times')
        options.revealer = options_rev
        options_rev.add(options)

        if e.can_snooze:
            if e.snoozed_until:
                snooze = button('Bring back', lambda: self.snooze(e, 0))
                snooze.get_style_context().add_class('snooze-btn')
                snooze.set_size_request(96, -1)
            else:
                snooze = button('Snooze', lambda: self.choices(e, options, options_rev, snooze))
                snooze.get_style_context().add_class('snooze-btn')
                snooze.set_size_request(78, -1)
            snooze.notification_entry = e
            controls.add(snooze)
        dismiss = button('Dismiss', lambda: self.dismiss(e), 'window-close')
        dismiss.notification_entry = e
        dismiss.get_accessible().set_name('Dismiss ' + e.summary)
        controls.pack_end(dismiss, False, False, 0)
        content.add(options_rev)
        if len(keys) > inline:
            extra = Gtk.FlowBox(selection_mode=Gtk.SelectionMode.NONE, min_children_per_line=1, max_children_per_line=3)
            for other in keys[inline:]:
                self.command(extra, e, other)
            content.add(extra)
        return content

    def choices(self, e, options, options_rev, snooze):
        if options_rev.get_reveal_child():
            options_rev.set_reveal_child(False)
            return
        options.snooze_button = snooze
        if not options.get_children():
            specs = ((15, '15 min', 'seg-first'), (60, '1 hour', ''), (240, '4 hours', 'seg-last'))
            for minutes, text, seg_cls in specs:
                option = button(text, lambda delay=minutes: self.snooze(e, delay))
                if seg_cls:
                    option.get_style_context().add_class(seg_cls)
                option.notification_entry = e
                options.add(option)
            options.show_all()
        options_rev.set_reveal_child(True)
        options.get_children()[0].grab_focus()

    def snooze(self, entry, minutes):
        if self.store.snooze(entry, minutes):
            self.history.regroup(entry)

    def invoke(self, e, key):
        if self.store.activate(e, key):
            self.store.hide()

    def dismiss_stack(self):
        entries = list(self.current())
        if not entries:
            return
        focus = self.history.window.get_focus() if self.history.window else None
        if focus and focus.is_ancestor(self.box):
            self.move_focus()
        self._departing = True
        if self in self.history.rows:
            self.history.rows.remove(self)
        for e in entries:
            self.store.close(e)
        self.history.sync()
        self.wrap.collapse_and_destroy()

    def dismiss(self, entry):
        self.store.close(entry)
        self.history.sync()

    def move_focus(self):
        rows = self.history.rows
        if self not in rows:
            self.history.focus_first()
            return
        i = rows.index(self)
        target = next((r.header for r in rows[i+1:] + rows[:i][::-1] if r.current()), self.history.search)
        target.grab_focus()
