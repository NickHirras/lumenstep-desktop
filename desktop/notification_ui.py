# SPDX-License-Identifier: GPL-2.0-or-later
"""Clock-side indicators and a single keyboard-accessible Wayland history layer."""
from collections import OrderedDict
import math
import os
from pathlib import Path
import time

import cairo
from gi.repository import Atk, Gdk, Gio, GLib, Gtk, GtkLayerShell as Layer, Pango, PangoCairo

from notifications import Store, UNKNOWN, POLICY, TOKENS
from switcher import rounded_rect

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
    rounded_rect(ctx, 0, 2, width, SIZE['control']-4, TOKENS['radius']['control'])
    ctx.set_source_rgba(*rgb(palette, 'accent'), .32)
    ctx.fill()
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
        self.refresh = button('Show new activity', self.snapshot)
        self.refresh.set_size_request(154, -1)
        title.add(self.refresh)
        title.add(button('Close', store.hide, 'window-close'))
        root.pack_start(title, False, False, 0)
        tools = Gtk.Box(spacing=GAP)
        self.dnd = Gtk.CheckButton(label='Do Not Disturb')
        self.dnd.set_active(store.dnd)
        self.dnd.connect('toggled', self.set_dnd)
        tools.pack_start(self.dnd, True, True, 0)
        tools.add(button('Notification settings', self.settings, 'preferences-system'))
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
        self.sources.set_size_request(138, -1)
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
        commands.add(button('Mark all seen', self.mark))
        commands.add(button('Clear earlier', self.clear))
        root.pack_end(commands, False, False, 0)
        self.snapshot()
        w.show_all()
        (self.rows[0].header if self.rows else self.search).grab_focus()

    def style(self):
        palette = self.store.desktop.settings.appearance.effective_palette()
        p = {k: '#%02x%02x%02x' % v for k, v in palette.items() if isinstance(v, tuple) and len(v) == 3}
        self.css.load_from_data(f"""
          #history {{ background: transparent; }}
          #history-card {{ background: {p['window_bg']}; color: {p['fg_primary']};
            border: 1px solid {p['card_border']}; border-radius: 12px; padding: 12px; }}
          #history label, #history image {{ color: {p['fg_primary']}; font-size: 14px; }}
          #history label.heading {{ font-weight: 600; font-size: 18px; }}
          #history label.section {{ font-weight: 600; margin-top: 4px; }}
          #history label.muted {{ font-size: 12px; color: {p['fg_secondary']}; }}
          #history .notice {{ border-radius: 8px; padding: 6px; background: {p['card_bg']}; }}
          #history button, #history entry {{ background: {p['btn_bg']}; color: {p['fg_primary']};
            min-height: 32px; min-width: 24px; padding: 0 6px; box-shadow: none; border: none; }}
          #history .notice button {{ background: transparent; }}
          #history button:hover {{ background: {p['btn_hover']}; }}
          #history button:disabled label {{ color: {p['fg_disabled']}; }}
          #history :focus {{ outline: 2px solid {p['accent_outline']}; outline-offset: -2px; }}
          #history .notice button.action label {{ color: {p['accent_text_on_card']}; font-weight: 600; }}
        """.encode())

    def settings(self):
        self.store.hide()
        self.store.desktop.settings.show('notifications')

    def set_dnd(self, switch):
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
        if self.rows:
            self.rows[0].header.grab_focus()

    def populate(self, *_):
        for child in self.list.get_children():
            child.destroy()
        self.rows.clear()
        source = self.sources.get_active_id()
        words = self.search.get_text().casefold().split()
        for section in ('Needs attention', 'New', 'Earlier'):
            groups = OrderedDict()
            for e, initial in self.items:
                if initial != section or not self.store.live(e) or (source and source != e.source):
                    continue
                if words:
                    text = ' '.join((e.name, e.summary, e.body)).casefold()
                    if not all(word in text for word in words):
                        continue
                day = e.when.date() if section == 'Earlier' else None
                groups.setdefault((day, e.group), []).append(e)
            if groups:
                self.list.add(label(section, 'section'))
            last = None
            for (day, _), entries in groups.items():
                if day != last:
                    self.list.add(label(day.strftime('%A, %B %-d'), 'muted'))
                    last = day
                row = Group(self, entries)
                self.rows.append(row)
                self.list.add(row.box)
        if not self.rows:
            self.list.add(label('No matching notifications' if source or words else 'No notifications', 'muted'))
        self.list.show_all()

    def sync(self):
        if not hasattr(self, 'items'):
            return
        snapshot = {e.id for e, _ in self.items if self.store.live(e)}
        self.refresh.set_sensitive(len(snapshot) < len(self.store.entries))
        for row in self.rows:
            row.sync()

    def mark(self):
        for e, section in self.items:
            if section == 'New' and self.store.live(e):
                e.seen = True
        self.store.changed()
        self.items = [(e, e.section) for e, _ in self.items if self.store.live(e)]
        self.populate()

    def clear(self):
        for e, section in self.items:
            if section == 'Earlier':
                self.store.close(e)
        self.populate()

    def key(self, _, event):
        key = event.keyval
        focus = self.window.get_focus()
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
        elif row and key in (Gdk.KEY_Right, Gdk.KEY_Left):
            row.expand(key == Gdk.KEY_Right)
        elif row and focus == row.header and key in (Gdk.KEY_Return, Gdk.KEY_KP_Enter):
            row.invoke(row.current()[0], 'default')
        elif row and key == Gdk.KEY_Delete:
            row.dismiss(getattr(focus, 'notification_entry', row.current()[0]))
        else:
            return False
        return True


class Group:
    def __init__(self, history, entries):
        self.history, self.entries = history, entries
        self.store = history.store
        self.box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=4)
        self.box.get_style_context().add_class('notice')
        strip = Gtk.Box(spacing=4)
        self.box.add(strip)
        self.header = Gtk.Button()
        self.header.connect('clicked', lambda *_: self.expand(not self.details.get_visible()))
        strip.pack_start(self.header, True, True, 0)
        heading = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=4)
        self.caption = label('', 'muted')
        self.subject = label('')
        heading.add(self.caption)
        heading.add(self.subject)
        line = Gtk.Box(spacing=GAP)
        self.arrow = Gtk.Image.new_from_icon_name('pan-end-symbolic', Gtk.IconSize.MENU)
        line.add(self.arrow)
        line.pack_start(heading, True, True, 0)
        self.header.add(line)
        self.dismiss_button = button('Dismiss latest notification', self.dismiss_latest,
                                     'window-close')
        strip.add(self.dismiss_button)
        self.actions = Gtk.Box()
        self.box.add(self.actions)
        self.details = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=GAP)
        self.details.set_no_show_all(True)
        self.box.add(self.details)
        self.signature = None
        self.sync()

    def current(self):
        return [e for e in self.entries if self.store.live(e)]

    def sync(self):
        entries = self.current()
        signature = [(e.id, bool(e.actions)) for e in entries]
        if self.signature == signature:
            return
        self.signature = signature
        if not entries:
            focus = self.history.window.get_focus()
            if focus and focus.is_ancestor(self.box):
                self.move_focus()
            self.box.hide()
            return
        e = entries[0]
        unit = 'messages' if e.stable and e.stable[1] == 'conversation' else 'notifications'
        count = f'  ·  {len(entries)} {unit}' if len(entries) > 1 else ''
        caption = e.name + '  ·  ' + e.when.strftime('%-I:%M %p') + count
        self.caption.set_text(caption)
        self.subject.set_text(e.summary or 'Notification')
        self.header.get_accessible().set_name(f'{caption}, {e.summary}, expand or collapse')
        for item in self.actions.get_children():
            item.destroy()
        if e.actions:
            key = 'default' if 'default' in e.actions else next(iter(e.actions))
            self.action(self.actions, e, key)
            self.actions.show_all()
        if self.details.get_visible():
            self.expand(True)

    def action(self, box, e, key):
        name = e.actions[key] or ('Open' if key == 'default' else 'Review')
        command = button(name, lambda: self.invoke(e, key))
        command.get_style_context().add_class('action')
        command.get_child().set_max_width_chars(22)
        command.set_tooltip_text(name)
        command.set_size_request(96, -1)
        command.notification_entry = e
        box.add(command)

    def expand(self, open_):
        for widget in self.details.get_children():
            widget.destroy()
        self.arrow.set_from_icon_name('pan-down-symbolic' if open_ else 'pan-end-symbolic', Gtk.IconSize.MENU)
        self.header.get_accessible().notify_state_change(Atk.StateType.EXPANDED, open_)
        if not open_:
            self.details.hide()
            return
        for e in self.current():
            e.seen = True
            if self.details.get_children():
                self.details.add(Gtk.Separator())
            self.details.add(label(e.name + '  ·  ' + e.when.strftime('%-I:%M %p'), 'muted'))
            self.details.add(label(e.summary, wrap=True))
            if e.body:
                self.details.add(label(e.body, wrap=True))
            actions = Gtk.FlowBox()
            actions.set_selection_mode(Gtk.SelectionMode.NONE)
            actions.set_min_children_per_line(1)
            actions.set_max_children_per_line(3)
            for key in e.actions:
                self.action(actions, e, key)
            dismiss = button('Dismiss', lambda item=e: self.dismiss(item))
            dismiss.notification_entry = e
            actions.add(dismiss)
            self.details.add(actions)
        self.details.set_no_show_all(False)
        self.details.show_all()
        self.details.set_no_show_all(True)
        self.store.changed()

    def invoke(self, e, key):
        if self.store.activate(e, key):
            for entry in self.current():
                entry.seen = True
            self.store.hide()

    def dismiss_latest(self):
        if entries := self.current():
            self.dismiss(entries[0])

    def dismiss(self, entry):
        self.store.close(entry)
        if not self.current():
            self.move_focus()

    def move_focus(self):
        rows = self.history.rows
        i = rows.index(self)
        target = next((r.header for r in rows[i+1:] + rows[:i][::-1] if r.current()), self.history.search)
        target.grab_focus()
