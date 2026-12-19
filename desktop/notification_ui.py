# SPDX-License-Identifier: GPL-2.0-or-later
"""Clock-side indicators and a single keyboard-accessible Wayland history layer."""
from datetime import datetime
import math
import os
from pathlib import Path
import time

import cairo
from gi.repository import Atk, Gdk, Gio, GLib, Gtk, GtkLayerShell as Layer, Pango, PangoCairo

import appearance
from notifications import Store, UNKNOWN, POLICY, TOKENS
from switcher import APP_ID_TO_DESKTOP, rounded_rect

APP_ICONS = {desktop.removesuffix('.desktop'): key for key, desktop in APP_ID_TO_DESKTOP.items()}

SIZE = TOKENS['size']
GAP = SIZE['headerInset']


def rgb(palette, key):
    return tuple(v / 255 for v in palette[key][:3])


def bell(palette, counts):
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
        c.move_to(3, 15)
        c.curve_to(6, 11, 2, 3, 10, 3)
        c.curve_to(18, 3, 14, 11, 17, 15)
        c.close_path()
        c.fill() if new else c.stroke()
        c.move_to(10, 2)
        c.line_to(10, 3)
        c.move_to(8, 18)
        c.curve_to(9, 19, 11, 19, 12, 18)
        c.stroke()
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
    action = 'Needs attention' if entry.attention else (
        'New message' if hints.get('category') in ('email.arrived', 'im.received') else 'New notification')
    text = f'{source} · {action}'
    layout = PangoCairo.create_layout(ctx)
    font = Pango.FontDescription(desktop.settings.appearance.state['font_family'])
    font.set_absolute_size(TOKENS['type']['label'][0]*Pango.SCALE)
    layout.set_font_description(font)
    layout.set_text(text, -1)
    space = width - side - 3*GAP
    if layout.get_pixel_size()[0] > space:
        text = source
        layout.set_text(text, -1)
    layout.set_width(space*Pango.SCALE)
    layout.set_ellipsize(Pango.EllipsizeMode.END)
    icon = desktop.switcher.resolver.icon_surface(entry.source, source, side, 2)
    ctx.set_source_rgb(*rgb(palette, 'panel_fg'))
    ctx.mask_surface(icon, GAP, (SIZE['control']-side)/2)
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


class Notifications(Store):
    def __init__(self, desktop, out, personal):
        profile = Path(os.getenv('XDG_CONFIG_HOME', Path.home()/'.config'))/'lumenstep-notifications.json'
        super().__init__(profile if personal else None)
        self.desktop, self.out = desktop, out
        self.runtime = Path(os.getenv('LUMEN_RUN', os.environ['XDG_RUNTIME_DIR']))
        self.history = self.cue = self.panel_focus = None
        self.gaps = {}
        self.pending = self.animation = 0
        self.known = set()
        self.theme = None
        desktop.global_menu.borrowed_focus = lambda: self.history or self.panel_focus
        self.start(desktop.global_menu.bus)
        if personal and os.getenv('LUMEN_INSTALLED') and Path('/usr/lib/lumenstep/work/mail/start').is_file():
            from mail_alerts import MailAlerts
            self.mail = MailAlerts(self)
            self.mail.poll()
            GLib.timeout_add_seconds(1, self.mail.poll)
        self.monitors = []
        for directory in {self.runtime, out}:
            try:
                monitor = Gio.File.new_for_path(str(directory)).monitor_directory(0, None)
                monitor.connect('changed', self.request)
                self.monitors.append(monitor)
            except GLib.Error:
                pass
        desktop.switcher.add_windows_listener(self.request)
        GLib.timeout_add(200, self.poll)

    def attach(self, view, bar):
        view.panel.connect("focus-in-event", self.panel_focused)
        view.cue = Gtk.DrawingArea()
        view.cue.set_has_window(False)
        view.cue.connect('draw', self.draw, view.monitor)
        view.cue.get_accessible().set_role(Atk.Role.STATUSBAR)
        bar.pack_start(view.cue, True, True, 0)
        view.bell = Gtk.Button()
        view.bell.set_name('notifications')
        view.bell.add(Gtk.Image())
        view.bell.set_size_request(SIZE['target'], -1)
        view.bell.connect('clicked', lambda *_: self.toggle(view.monitor))
        bar.pack_end(view.bell, False, False, 0)
        self.changed()

    def changed(self):
        if not self.pending:
            self.pending = GLib.idle_add(self.update, priority=GLib.PRIORITY_HIGH_IDLE)

    def update(self):
        self.pending = 0
        palette = self.desktop.settings.appearance.effective_palette()
        self.theme = self.desktop.settings.appearance.state
        counts = self.counts()
        verb = 'needs' if counts[0] == 1 else 'need'
        groups = 'group' if counts[1] == 1 else 'groups'
        self.label = f'Notifications, {counts[0]} {verb} attention, {counts[1]} new {groups}'
        self.image = bell(palette, counts)
        for view in self.desktop.views.values():
            view.bell.get_child().set_from_surface(self.image)
            view.bell.get_accessible().set_name(self.label)
            view.bell.get_accessible().set_description('Show notifications (Super+N)')
        if self.desktop.layers:
            self.desktop.layers.panel.redraw()
        if self.history:
            self.history.sync()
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

    def private(self):
        return ((self.runtime/'sharing').exists() or (self.runtime/'presenting').exists()
                or self.desktop.capture.state != 'idle')

    def quiet(self):
        d = self.desktop
        return (self.dnd or self.history or self.panel_focus or self.private()
                or (self.runtime/'locked').exists() or self.focused().get('fullscreen')
                or Gtk.grab_get_current() or (d.menu and d.menu.get_visible())
                or d.settings.popover.get_visible()
                or (getattr(d, 'clock_popover', None) and d.clock_popover.is_open())
                or (d.layers and (d.layers.panel.popup or d.layers.controls.output or d.settings.power_controls.output)))

    def request(self, *args):
        if len(args) == 1 or args[1].get_basename() in (
                'locked', 'sharing', 'presenting', 'focus-panel', 'show-notifications'):
            self.poll()

    def poll(self):
        if self.theme != self.desktop.settings.appearance.state:
            self.changed()
            if self.history:
                self.history.style()
        if self.cue and (self.quiet() or self.available(self.cue[1]) < self.cue[2]):
            self.stop_cue()
        locked = (self.runtime/'locked').exists()
        if self.history and (locked or self.history.monitor not in self.desktop.views
                             or self.private() != self.history.redacted):
            self.hide()
        for name in ('show-notifications', 'focus-panel'):
            try:
                (self.out/name).unlink()
            except OSError:
                continue
            if not locked:
                self.toggle() if name == 'show-notifications' else self.focus_panel()
        return True

    def available(self, monitor):
        view = self.desktop.views.get(monitor)
        if not view:
            return 0
        width = (self.gaps.get(monitor, 0) if self.desktop.layers
                 else view.cue.get_allocated_width())
        return min(POLICY['cueMax'], width - 2*GAP)

    def activate(self, entry, key):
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
        self.cue_text = text
        status = self.desktop.views[monitor].cue.get_accessible()
        status.set_name(text)
        status.emit('visible-data-changed')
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
            view = self.desktop.views.get(self.cue[1])
            if view:
                view.cue.get_accessible().set_name('')
            self.cue = None
            self.paint()

    def paint(self):
        if self.desktop.layers:
            self.desktop.layers.panel.redraw()
        else:
            for view in self.desktop.views.values():
                view.cue.queue_draw()

    def draw(self, area, context, monitor):
        if self.cue and monitor == self.cue[1] and self.available(monitor) >= self.cue[2]:
            context.set_source_surface(self.cue[3], area.get_allocated_width()-GAP-self.cue[2],
                                       (area.get_allocated_height()-SIZE['control'])/2)
            context.paint_with_alpha(self.alpha)

    def hide(self):
        if self.history:
            old, self.history = self.history, None
            old.window.destroy()
            old.rows.clear()

    def toggle(self, monitor=None):
        self.release_panel()
        if self.history:
            self.hide()
            return
        monitor = monitor or self.monitor()
        if not monitor or (self.runtime/'locked').exists():
            return
        self.stop_cue()
        if self.desktop.layers:
            self.desktop.layers.send('panelDismiss')
        self.history = History(self, monitor)

    def release_panel(self):
        if self.panel_focus:
            Layer.set_keyboard_mode(self.panel_focus, Layer.KeyboardMode.NONE)
            self.panel_focus = None

    def focus_panel(self):
        self.hide()
        self.stop_cue()
        if self.desktop.layers:
            self.desktop.layers.send('panelFocus', output=self.output())
        elif (view := self.desktop.views.get(self.monitor())):
            self.release_panel()
            self.panel_focus = view.panel
            Layer.set_keyboard_mode(view.panel, Layer.KeyboardMode.EXCLUSIVE)
            # The change takes effect on the next layer commit. Grabbing a
            # popup before keyboard enter sends Return to the previous app.
            view.panel.queue_draw()
            if view.panel.has_toplevel_focus():
                self.panel_focused(view.panel)

    def panel_focused(self, panel, event=None):
        if panel != self.panel_focus:
            return False
        if self.desktop.menu and self.desktop.menu.get_visible():
            return False
        star = panel.get_child().get_children()[0]
        star.grab_focus()
        star.clicked()
        self.desktop.menu.connect('deactivate', lambda *_: self.release_panel())
        self.desktop.menu.select_first(True)
        return False



def label(text, style='', wrap=False):
    item = Gtk.Label(label=text, xalign=0)
    if style:
        item.get_style_context().add_class(style)
    if wrap:
        item.set_line_wrap(True)
        item.set_line_wrap_mode(Pango.WrapMode.WORD_CHAR)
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
        title = label(name)
        title.set_xalign(.5)
        item.add(title)
    item.get_accessible().set_name(name)
    item.connect('clicked', lambda *_: callback())
    return item


class History:
    """Snapshot grouping and focus stay put until the reader asks to refresh."""
    def __init__(self, store, monitor):
        self.store, self.monitor = store, monitor
        self.redacted = store.private()
        self.rows = []
        w = self.window = Gtk.Window()
        w.set_title('Notifications')
        w.set_name('history')
        visual = w.get_screen().get_rgba_visual()
        if visual:
            w.set_visual(visual)
        Layer.init_for_window(w)
        Layer.set_namespace(w, 'lumenstep-notifications')
        Layer.set_monitor(w, monitor)
        Layer.set_layer(w, Layer.Layer.OVERLAY)
        Layer.set_keyboard_mode(w, Layer.KeyboardMode.EXCLUSIVE)
        Layer.set_exclusive_zone(w, 0)
        for edge in (Layer.Edge.RIGHT, Layer.Edge.TOP, Layer.Edge.BOTTOM):
            Layer.set_anchor(w, edge, True)
            Layer.set_margin(w, edge, GAP)
        w.set_size_request(min(POLICY['listWidth'], monitor.get_geometry().width-2*GAP), -1)
        w.connect('key-press-event', self.key)
        root = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=GAP)
        root.set_name('history-card')
        w.add(root)
        self.css = Gtk.CssProvider()
        self.style()
        Gtk.StyleContext.add_provider_for_screen(w.get_screen(), self.css, 855)
        w.connect('destroy', lambda *_: Gtk.StyleContext.remove_provider_for_screen(w.get_screen(), self.css))
        title = Gtk.Box(spacing=GAP)
        title.pack_start(label('Notifications', 'heading'), True, True, 0)
        self.refresh = button('Show new activity', self.snapshot, 'view-refresh')
        title.add(self.refresh)
        title.add(button('Notification settings', self.settings, 'preferences-system'))
        title.add(button('Close', store.hide, 'window-close'))
        root.pack_start(title, False, False, 0)
        tools = Gtk.Box(spacing=GAP)
        tools.pack_start(label('Do Not Disturb'), True, True, 0)
        self.dnd = Gtk.Switch(valign=Gtk.Align.CENTER)
        self.dnd.get_accessible().set_name('Do Not Disturb')
        self.dnd.set_active(store.dnd)
        self.dnd.connect('notify::active', self.set_dnd)
        tools.add(self.dnd)
        root.pack_start(tools, False, False, 0)
        self.error = label('', 'muted', True)
        self.error.set_no_show_all(True)
        root.pack_start(self.error, False, False, 0)
        if self.redacted or not store.owned:
            text = ('Notifications are hidden during sharing or capture.' if self.redacted else
                    'Another notification service is handling alerts and history.')
            root.add(label(text, 'muted', True))
            self.refresh.set_sensitive(False)
            w.show_all()
            self.dnd.grab_focus()
            return
        filters = Gtk.Box(spacing=GAP)
        self.search = Gtk.SearchEntry()
        self.search.set_placeholder_text('Search notifications')
        self.search.get_accessible().set_name('Search notifications')
        self.search.set_width_chars(6)
        self.search.connect('changed', self.populate)
        filters.pack_start(self.search, True, True, 0)
        self.sources = Gtk.ComboBoxText()
        self.sources.get_accessible().set_name('Filter by application')
        self.sources.set_size_request(120, -1)
        self.sources.get_cells()[0].set_property('ellipsize', Pango.EllipsizeMode.END)
        self.sources.get_cells()[0].set_property('width-chars', 8)
        self.source_handler = self.sources.connect('changed', self.populate)
        filters.add(self.sources)
        root.pack_start(filters, False, False, 0)
        scroller = Gtk.ScrolledWindow()
        scroller.set_policy(Gtk.PolicyType.NEVER, Gtk.PolicyType.AUTOMATIC)
        self.list = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=GAP)
        scroller.add(self.list)
        root.pack_start(scroller, True, True, 0)
        commands = Gtk.Box(spacing=GAP, homogeneous=True)
        self.mark_button = button('Mark all seen', self.mark)
        self.clear_button = button('Clear earlier', self.clear)
        commands.add(self.mark_button)
        commands.add(self.clear_button)
        root.pack_end(commands, False, False, 0)
        w.show_all()
        self.snapshot()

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
        count_bg = '#' + appearance.rgb_to_hex(count_bg_rgb).lower()
        count_fg = '#' + appearance.rgb_to_hex(count_fg_rgb).lower()
        count_bd = '#' + appearance.rgb_to_hex(count_bd_rgb).lower()
        unseen_bg = '#' + appearance.rgb_to_hex(unseen_bg_rgb).lower()
        unseen_fg = '#' + appearance.rgb_to_hex(unseen_fg_rgb).lower()
        unseen_bd = '#' + appearance.rgb_to_hex(unseen_bd_rgb).lower()
        self.css.load_from_data(f"""
          #history {{ background: transparent; }}
          #history-card {{ background: {p['window_bg']}; color: {p['fg_primary']};
            border: 1px solid {p['card_border']}; border-radius: 16px; padding: 12px; }}
          #history label, #history image {{ color: {p['fg_primary']}; font-size: 14px; }}
          #history label.heading {{ font-weight: 600; font-size: 18px; }}
          #history label.section {{ font-weight: 600; margin-top: 4px; }}
          #history label.muted {{ font-size: 12px; color: {p['fg_secondary']}; }}
          #history .notice {{ border-radius: 16px; border: 1px solid {p['card_border']};
            padding: 6px; background: {p['card_bg']}; }}
          #history .notice.stacked {{ margin: 0 0 6px;
            box-shadow: 0 3px 0 -1px {p['card_bg']}, 0 4px 0 0 {p['card_border']}; }}
          #history .notice image.plate {{ background: rgba(255,255,255,.90);
            border: 1px solid {p['card_border']}; border-radius: 9px; padding: 4px; }}
          #history .notice label.app {{ font-weight: 600; }}
          #history .notice label.count {{ border-radius: 99px; padding: 1px 8px; font-size: 12px;
            font-weight: 600; background: {count_bg}; color: {count_fg};
            border: 1px solid {count_bd}; }}
          #history .notice label.unseen {{ background: {unseen_bg}; color: {unseen_fg};
            border: 1px solid {unseen_bd}; }}
          #history button.pending {{ background: {p['accent']}; color: {p['accent_fg']}; }}
          #history button.pending image {{ color: {p['accent_fg']}; }}
          #history .notice label.preview {{ font-size: 13px; color: {p['fg_secondary']}; }}
          #history .notice button.summary {{ padding: 5px 6px; border-radius: 12px; }}
          #history .notice separator {{ background: {p['card_border']}; min-height: 1px; }}
          #history .notice button:hover, #history button.pending:hover {{ background: {p['btn_hover']}; }}
          #history button.pending:hover image {{ color: {p['fg_primary']}; }}
          #history button.small {{ background: transparent; }}
          #history button.small:hover, #history .notice .times button {{ background: {p['btn_bg']}; }}
          #history .notice .times button:hover {{ background: {p['btn_hover']}; }}
          #history .notice .times button label {{ font-size: 13px; }}
          #history button.small label {{ font-size: 13px; color: {p['accent_text_on_card']}; }}
          #history .detail {{ padding: 3px 6px; }}
          #history button, #history entry {{ background: {p['btn_bg']}; color: {p['fg_primary']};
            min-height: 32px; min-width: 24px; padding: 0 8px; border-radius: 12px;
            box-shadow: none; border: 1px solid transparent;
            transition: background-color 80ms ease-out, border-radius 80ms ease-out; }}
          #history entry {{ background: {p['input_bg']}; border-color: {p['input_border']}; }}
          #history .notice button {{ background: transparent; }}
          #history .notice button.action {{ background: {p['btn_bg']}; }}
          #history .notice button.action:hover {{ background: {p['btn_hover']}; }}
          #history button:hover {{ background: {p['btn_hover']}; }}
          #history button:active,
          #history .notice button:active,
          #history .notice button.summary:active,
          #history .notice button.action:active,
          #history .notice .times button:active,
          #history button.small:active,
          #history button.pending:active {{ border-radius: 8px; }}
          #history button:disabled label {{ color: {p['fg_disabled']}; }}
          #history :focus {{ outline: 2px solid {p['accent_outline']}; outline-offset: -2px; }}
          #history .notice button.action label {{ color: {p['accent_text_on_card']}; font-weight: 600; }}
        """.encode())

    def settings(self):
        self.store.hide()
        self.store.desktop.settings.show('notifications')

    def set_dnd(self, switch, _):
        if switch.get_active() == self.store.dnd:
            return
        try:
            self.store.set_preference('dnd', switch.get_active())
            self.error.hide()
        except OSError:
            switch.set_active(self.store.dnd)
            self.error.set_text('Could not save Do Not Disturb. Check the settings folder and try again.')
            self.error.show()

    def snapshot(self):
        self.items = [(e, e.section) for e in reversed(self.store.entries.values())]
        self.refresh.set_sensitive(False)
        current = self.sources.get_active_id()
        with self.sources.handler_block(self.source_handler):
            self.sources.remove_all()
            self.sources.append('', 'All apps')
            for source in sorted({e.source for e, _ in self.items}, key=self.store.names.get):
                self.sources.append(source, self.store.names[source])
            if not current or not self.sources.set_active_id(current):
                self.sources.set_active(0)
        self.populate()
        self.focus_first()

    def included(self, entry, section):
        # A timer may wake an item in place. Leave it for the next snapshot,
        # just like a new arrival. Ordinary seen transitions stay put.
        return self.store.live(entry) and (section != 'Later' or entry.snoozed_until is not None)

    def populate(self, *_):
        for child in self.list.get_children():
            child.destroy()
        self.rows.clear()
        self.sections = {}
        source = self.sources.get_active_id()
        words = self.search.get_text().casefold().split()
        mark = 'Mark matches seen' if words or source else 'Mark all seen'
        self.mark_button.get_child().set_text(mark)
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
            if not groups:
                continue
            strip = Gtk.Box(spacing=GAP)
            strip.pack_start(label(section, 'section'), True, True, 0)
            if section == 'Quiet':
                self.clear_quiet = button('Clear quiet', lambda: self.clear('Quiet'))
                self.clear_quiet.get_style_context().add_class('small')
                self.clear_quiet.set_size_request(112, -1)
                strip.add(self.clear_quiet)
            self.sections[section] = strip
            self.list.add(strip)
            bundles = list(groups.values())
            if section == 'Later':
                for entries in bundles:
                    entries.sort(key=lambda e: e.snoozed_until.timestamp())
                bundles.sort(key=lambda stack: stack[0].snoozed_until.timestamp())
            for entries in bundles:
                row = Group(self, entries, section)
                self.rows.append(row)
                self.list.add(row.box)
        self.empty = label('No matching notifications' if source or words else 'No notifications', 'muted')
        self.list.add(self.empty)
        self.list.show_all()
        self.sync()

    def sync(self):
        if not hasattr(self, 'items'):
            return
        size = sum(self.included(e, section) for e, section in self.items)
        pending = size < len(self.store.entries)
        self.refresh.set_sensitive(pending)
        self.refresh.get_child().set_opacity(1 if pending else .42)
        context = self.refresh.get_style_context()
        (context.add_class if pending else context.remove_class)('pending')
        active = set()
        unseen = False
        for row in self.rows:
            row.sync()
            if entries := row.current():
                active.add(row.section)
                unseen |= any(not e.seen and not e.attention and not e.snoozed_until for e in entries)
        for section, widget in self.sections.items():
            widget.set_visible(section in active)
        self.empty.set_visible(not active)
        self.clear_button.set_sensitive('Earlier' in active)
        self.mark_button.set_sensitive(unseen)

    def mark(self):
        for row in self.rows:
            if row.section in ('New', 'Quiet'):
                for e in row.current():
                    e.seen = True
        self.store.changed()
        self.regroup()

    def clear(self, section='Earlier'):
        for row in self.rows:
            if row.section == section:
                for e in row.current():
                    self.store.close(e)
        self.populate()
        self.focus_first()

    def focus_first(self):
        (self.rows[0].header if self.rows else self.search).grab_focus()

    def regroup(self, selected=None):
        # A local command may move a row, but never admit a concurrent arrival.
        self.items = [(e, e.section) for e, initial in self.items
                      if e is selected or self.included(e, initial)]
        self.populate()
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
                choices.hide()
                choices.snooze_button.grab_focus()
                return True
        if key == Gdk.KEY_Escape or (key == Gdk.KEY_n and event.state & Gdk.ModifierType.SUPER_MASK):
            self.store.hide()
            return True
        if not hasattr(self, 'items'):
            return False
        if key == Gdk.KEY_f and event.state & Gdk.ModifierType.CONTROL_MASK:
            self.search.grab_focus()
            return True
        rows = [r for r in self.rows if r.current()]
        row = next((r for r in rows if focus and focus.is_ancestor(r.box)), None)
        if key in (Gdk.KEY_Up, Gdk.KEY_Down) and rows and (row or focus == self.search):
            step = 1 if key == Gdk.KEY_Down else -1
            index = rows.index(row)+step if row else (0 if step > 0 else len(rows)-1)
            rows[max(0, min(index, len(rows)-1))].header.grab_focus()
        elif row and key in (Gdk.KEY_Right, Gdk.KEY_Left) and (focus == row.header or key == Gdk.KEY_Left):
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
    now = datetime.now()
    return moment.strftime('%-I:%M %p' if moment.date() == now.date() else '%b %-d · %-I:%M %p')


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
    def __init__(self, history, entries, section):
        self.history, self.entries, self.section = history, entries, section
        self.store = history.store
        self.box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL)
        self.box.get_style_context().add_class('notice')
        self.header = Gtk.Button()
        self.header.get_style_context().add_class('summary')
        self.header.connect('clicked', lambda *_: self.expand(not self.open))
        self.box.add(self.header)
        self.reveal = Gtk.Revealer(transition_type=Gtk.RevealerTransitionType.SLIDE_DOWN)
        self.details = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=4)
        self.reveal.add(self.details)
        self.box.add(self.reveal)
        self.open = False
        self.limit = POLICY['stackPage']
        self.replies = {}
        self.rendered = None
        self.signature = None

    def current(self):
        return [e for e in self.entries if self.history.included(e, self.section)]

    def sync(self):
        entries = self.current()
        signature = [(e.id, bool(e.actions), e.seen) for e in entries]
        if self.signature == signature:
            return
        self.signature = signature
        focus = self.history.window.get_focus()
        if not entries:
            if focus and focus.is_ancestor(self.box):
                self.move_focus()
            self.box.hide()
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
        head = Gtk.Box(spacing=GAP)
        app = APP_ICONS.get(e.source, e.source)
        icon = self.store.desktop.switcher.resolver.icon_surface(
            app, e.name if e.source != UNKNOWN else 'Application', SIZE['control'] if app != e.source else 24, 2)
        image = Gtk.Image.new_from_surface(icon)
        if app == e.source:
            image.get_style_context().add_class('plate')
        head.add(image)
        lines = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=4)
        head.pack_start(lines, True, True, 0)
        caption = Gtk.Box(spacing=6)
        name = label(e.name, 'app')
        name.set_max_width_chars(16)
        caption.add(name)
        count = tag(str(len(entries)), 'count')
        if any(not item.seen for item in entries) and self.section in ('New', 'Quiet'):
            count.get_style_context().add_class('unseen')
        if len(entries) > 1 or self.section == 'New' or (self.section == 'Quiet' and not e.seen):
            caption.add(count)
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
        arrow = 'pan-down-symbolic' if self.open else 'pan-end-symbolic'
        head.add(Gtk.Image.new_from_icon_name(arrow, Gtk.IconSize.MENU))
        self.header.add(head)
        head.show_all()
        total = '1 notification' if len(entries) == 1 else f'{len(entries)} notifications'
        self.header.get_accessible().set_name(
            f'{e.name}, {total}, {subject}, {when}, ' +
            ('collapse' if self.open else 'expand'))

    def command(self, box, e, key):
        title = e.actions[key] or ('Open' if key == 'default' else 'Review')
        item = button(title, lambda: self.invoke(e, key))
        item.get_style_context().add_class('action')
        item.set_tooltip_text(title)
        item.set_size_request(88, -1)
        item.notification_entry = e
        box.add(item)

    def expand(self, open_):
        if self.open == open_:
            return
        self.open = open_
        self.header.grab_focus()
        if open_:
            for e in self.current():
                e.seen = True
            self.store.changed()
        self.signature = None
        self.sync()
        self.header.get_accessible().notify_state_change(Atk.StateType.EXPANDED, open_)
        reduced = (not Gtk.Settings.get_default().get_property('gtk-enable-animations')
                   or os.getenv('LUMEN_REDUCED_MOTION', '').lower() in ('yes', '1', 'true'))
        self.reveal.set_transition_duration(0 if reduced else TOKENS['motion']['popover'][0])
        self.reveal.set_reveal_child(open_)

    def messages(self, entries):
        for widget in self.details.get_children():
            widget.destroy()
        groups = threads(entries)
        self.page(self.details, groups, 0, self.limit)
        self.details.show_all()

    def page(self, box, items, offset, end, thread=None):
        # Insert in place. Keep the existing controls and their accessible
        # objects alive when another page opens under them.
        first = None
        for item in items[offset:end]:
            if thread is None:
                branch = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=4)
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
                box.show_all()
                next_item.child_focus(Gtk.DirectionType.TAB_FORWARD)
                control.destroy()

            control = button(name, more)
            control.get_style_context().add_class('small')
            box.add(control)
        return first

    def message(self, box, e):
        box.add(Gtk.Separator())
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
        controls = Gtk.Box(spacing=4)
        content.add(controls)
        keys = sorted(e.actions, key=lambda key: key != 'default')
        inline = 2 if self.history.monitor.get_geometry().width >= POLICY['listWidth'] + 2*GAP else 1
        for key in keys[:inline]:
            self.command(controls, e, key)
        if e.can_snooze:
            if e.snoozed_until:
                snooze = button('Bring back', lambda: self.snooze(e, 0))
                snooze.set_size_request(96, -1)
            else:
                snooze = button('Snooze', lambda: self.choices(e, options, snooze))
                snooze.set_size_request(80, -1)
            snooze.notification_entry = e
            controls.add(snooze)
        dismiss = button('Dismiss', lambda: self.dismiss(e), 'window-close')
        dismiss.notification_entry = e
        dismiss.get_accessible().set_name('Dismiss ' + e.summary)
        controls.pack_end(dismiss, False, False, 0)
        options = Gtk.Box(spacing=4, homogeneous=True)
        options.get_style_context().add_class('times')
        options.set_no_show_all(True)
        content.add(options)
        if len(keys) > inline:
            extra = Gtk.FlowBox(selection_mode=Gtk.SelectionMode.NONE, min_children_per_line=1, max_children_per_line=3)
            for other in keys[inline:]:
                self.command(extra, e, other)
            content.add(extra)
        return content

    def choices(self, e, options, snooze):
        if options.get_visible():
            options.hide()
            return
        options.snooze_button = snooze
        if not options.get_children():
            for minutes, text in ((15, '15 min'), (60, '1 hour'), (240, '4 hours')):
                option = button(text, lambda delay=minutes: self.snooze(e, delay))
                option.notification_entry = e
                options.add(option)
        options.set_no_show_all(False)
        options.show_all()
        options.set_no_show_all(True)
        options.get_children()[0].grab_focus()

    def snooze(self, entry, minutes):
        if self.store.snooze(entry, minutes):
            self.history.regroup(entry)

    def invoke(self, e, key):
        if self.store.activate(e, key):
            self.store.hide()

    def dismiss(self, entry):
        self.store.close(entry)
        self.history.sync()

    def move_focus(self):
        rows = self.history.rows
        i = rows.index(self)
        target = next((r.header for r in rows[i+1:] + rows[:i][::-1] if r.current()), self.history.search)
        target.grab_focus()
