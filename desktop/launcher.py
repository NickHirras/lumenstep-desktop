# SPDX-License-Identifier: GPL-2.0-or-later
"""Shared app catalog, named window choices and GTK shell surfaces."""
import math
import os
from collections import Counter
from pathlib import Path
import time
import subprocess

import cairo
from gi.repository import Gtk, Gdk, Gio, GLib, GtkLayerShell as Layer, Pango
from catalog import Catalog, Pins

GRID = ':apps'
MORE = ':more'
SETTINGS = 'org.lumenstep.settings.desktop'

STYLE = b"""
#finder {background:rgba(9,19,43,.36);}
#library {border-radius:12px; padding:15px;}
#library entry {padding:0 10px; min-height:40px; border-radius:8px;}
#library button {min-height:32px; padding:0 10px; border-radius:8px;}
#library flowbox, #library scrolledwindow, #library viewport {background:transparent;}
#library flowboxchild {padding:4px; border-radius:8px;}
#dock button.drop-slot {background:rgba(92,138,210,.19); border-radius:13px;}
"""


def animations():
    return (os.getenv('LUMEN_REDUCED_MOTION', '').lower() not in ('yes', 'true', '1')
            and Gtk.Settings.get_default().get_property('gtk-enable-animations'))


def dock_layout(width, size, pins, transient):
    """Keep fixed targets and a full-sized overflow slot on compact outputs."""
    keys = pins + transient
    available = max(3, (width - 24 - (12 if transient else 0)) // (size + 16))
    shown = len(keys) if len(keys) + 2 <= available else available - 3
    return pins[:shown], transient[:max(0, shown - len(pins))], keys[shown:]


class WindowNames:
    """A title is display text only. Ordinals survive focus, renames and sibling closes."""
    def __init__(self):
        self.ordinals = {}

    def update(self, groups):
        live = {}
        for key, windows in groups.items():
            ids = {(key, w['id']) for w in windows}
            numbers = {k: self.ordinals[k] for k in ids if k in self.ordinals}
            next_number = max(numbers.values(), default=0)
            titles = Counter(self.title(w) for w in windows)
            for w in windows:
                identity = key, w['id']
                if identity not in numbers:
                    next_number += 1
                    numbers[identity] = next_number
                title = self.title(w)
                if titles[title] > 1:
                    output = w.get('output')
                    if output and sum(self.title(v) == title and v.get('output') == output for v in windows) == 1:
                        title += '  ·  ' + output
                    else:
                        title += '  ·  ' + str(numbers[identity])
                w['label'] = title
            live.update(numbers)
        self.ordinals = live

    @staticmethod
    def title(w):
        return ' '.join((w.get('title') or '').split()) or w.get('app_id') or 'Window'


def group_running_windows(windows, resolver, pinned_keys, prev_order=(), *, skip_keys=()):
    """Group live compositor windows by desktop entry or app ID with stable transient ordering."""
    pinned_set = set(pinned_keys)
    skip_set = set(skip_keys)
    windows_by_key = {}
    meta_by_key = {}
    seen_order = []

    # Compositor IDs increase at creation. The feed itself is in MRU order.
    roots = {w['id']: dict(w) for w in windows if not w.get('parent_id')}
    for child in windows:
        root = roots.get(child.get('parent_id'))
        if root:
            root['dialog'] = True
            if child.get('focused'):
                root['focused'] = True
    for win in sorted(roots.values(), key=lambda w: w['id']):
        app_id = (win.get('app_id') or '').strip()
        instance = (win.get('instance') or '').strip()
        if 'lumencapture' in (app_id.casefold(), instance.casefold()):
            continue
        title = (win.get('title') or '').strip()
        desktop_key, app_info = resolver.resolve_desktop_entry(app_id, instance)
        if desktop_key:
            group_key = desktop_key
        else:
            raw = instance or app_id or f"window:{win.get('id', 0)}"
            group_key = f'app:{raw.casefold()}'
        if group_key not in windows_by_key:
            windows_by_key[group_key] = []
            seen_order.append(group_key)
            meta_by_key[group_key] = {
                'desktop_key': desktop_key,
                'app_info': app_info,
                'app_id': app_id,
                'instance': instance,
                'title': title,
            }
        elif app_info is not None and meta_by_key[group_key]['app_info'] is None:
            meta_by_key[group_key]['app_info'] = app_info
        windows_by_key[group_key].append(win)

    transient_set = {
        k for k in seen_order if k not in pinned_set and k not in skip_set
    }
    transient_order = [k for k in prev_order if k in transient_set]
    existing = set(transient_order)
    for k in seen_order:
        if k in transient_set and k not in existing:
            transient_order.append(k)
            existing.add(k)

    return windows_by_key, transient_order, meta_by_key


def _pill_capsule(ctx, x, y, w, h, rx):
    r = min(rx, w / 2, h / 2)
    ctx.new_sub_path()
    ctx.arc(x + w - r, y + r, r, -math.pi / 2, 0)
    ctx.arc(x + w - r, y + h - r, r, 0, math.pi / 2)
    ctx.arc(x + r, y + h - r, r, math.pi / 2, math.pi)
    ctx.arc(x + r, y + r, r, math.pi, 3 * math.pi / 2)
    ctx.close_path()


def _activities_controller(desktop):
    act = getattr(desktop, 'activities', None)
    return act if getattr(act, '_is_activities_controller', False) is True else None


def draw_activity_badge(ctx, width, height, icon_size, activity, ink, accent, surface_bg, rtl=False):
    """Draw the HIG 16-unit lower-leading activity badge and optional confirmed progress ring."""
    if not activity or not activity.get('show_badge'):
        return
    r = 8.0  # LMSizeDockActivityBadge / 2
    cx = (width - icon_size) * 0.5 + 7.0
    if rtl:
        cx = width - cx
    cy = (height - icon_size) * 0.5 + icon_size - 7.0

    # Contrasting outer halo + opaque circular plate.
    ctx.save()
    ctx.set_source_rgba(*(c / 255.0 for c in surface_bg), 0.96)
    ctx.new_path()
    ctx.arc(cx, cy, r + 1.2, 0.0, math.tau)
    ctx.fill()

    ctx.set_source_rgba(*(c / 255.0 for c in surface_bg), 1.0)
    ctx.new_path()
    ctx.arc(cx, cy, r, 0.0, math.tau)
    ctx.fill()

    progress = activity.get('progress')
    if progress is not None:
        ring_r = r - 1.0
        p = max(0.0, min(1.0, float(progress)))
        ctx.set_line_width(2.0)
        ctx.set_line_cap(cairo.LINE_CAP_ROUND)
        ctx.set_source_rgba(*(c / 255.0 for c in ink), 0.22)
        ctx.new_path()
        ctx.arc(cx, cy, ring_r, 0.0, math.tau)
        ctx.stroke()
        if p > 0.005:
            ctx.set_source_rgb(*(c / 255.0 for c in accent))
            ctx.new_path()
            ctx.arc(cx, cy, ring_r, -math.pi * 0.5, -math.pi * 0.5 + p * math.tau)
            ctx.stroke()
    else:
        ctx.set_line_width(1.0)
        ctx.set_source_rgba(*(c / 255.0 for c in ink), 0.30)
        ctx.new_path()
        ctx.arc(cx, cy, r - 0.5, 0.0, math.tau)
        ctx.stroke()

    ctx.set_source_rgb(*(c / 255.0 for c in ink))
    if activity.get('badge') == 'playback':
        ctx.new_path()
        ctx.move_to(cx - 2.3, cy - 3.6)
        ctx.line_to(cx + 3.4, cy)
        ctx.line_to(cx - 2.3, cy + 3.6)
        ctx.close_path()
        ctx.fill()
    else:
        outer_r, inner_r, hole_r, teeth = 4.3, 3.0, 1.4, 6
        step = math.tau / teeth
        ctx.new_path()
        for i in range(teeth):
            a0 = i * step
            for frac, rad in ((0.0, inner_r), (0.22, outer_r), (0.48, outer_r), (0.70, inner_r)):
                ang = a0 + frac * step - math.pi * 0.5
                px = cx + rad * math.cos(ang)
                py = cy + rad * math.sin(ang)
                if i == 0 and frac == 0.0:
                    ctx.move_to(px, py)
                else:
                    ctx.line_to(px, py)
        ctx.close_path()
        ctx.new_sub_path()
        ctx.arc_negative(cx, cy, hole_r, math.tau, 0.0)
        ctx.close_path()
        ctx.set_fill_rule(cairo.FILL_RULE_EVEN_ODD)
        ctx.fill()
    ctx.restore()


def draw_status(ctx, width, height, count, active, ink, accent):
    if not count:
        return
    line = 24 if active else 16
    pill_h = 2.5
    rx = 1.25
    ctx.set_source_rgb(*(c / 255 for c in (accent if active else ink)))
    _pill_capsule(ctx, (width - line) / 2, height - 4.0, line, pill_h, rx)
    ctx.fill()
    if count > 1:
        text = str(count) if count <= 99 else '99+'
        ctx.select_font_face('Inter', cairo.FONT_SLANT_NORMAL, cairo.FONT_WEIGHT_BOLD)
        ctx.set_font_size(10 if count > 99 else 11)
        x, y, w, h, *_ = ctx.text_extents(text)
        badge_h = 18.0
        badge_w = max(badge_h, math.ceil(w) + 10.0)
        bx = width - badge_w - 3.0
        by = 2.0
        dark_ink = sum(ink) < 384
        halo_c = 1.0 if dark_ink else 0.08
        ctx.set_source_rgba(halo_c, halo_c, halo_c, 0.86)
        _pill_capsule(ctx, bx - 1.25, by - 1.25, badge_w + 2.5, badge_h + 2.5, (badge_h + 2.5) / 2)
        ctx.fill()
        ctx.set_source_rgb(*(c / 255 for c in ink))
        _pill_capsule(ctx, bx, by, badge_w, badge_h, badge_h / 2)
        ctx.fill()
        fg = 1.0 if dark_ink else 0.06
        ctx.set_source_rgb(fg, fg, fg)
        cx, cy = bx + badge_w / 2, by + badge_h / 2
        ctx.move_to(cx - w / 2 - x, cy - h / 2 - y)
        ctx.show_text(text)


class PinnedApps(Gtk.Box):
    """Move the source button as a placeholder while keeping the saved order intact."""

    def __init__(self, keys, change, spacing):
        super().__init__(spacing=spacing, homogeneous=True)
        self.keys = keys
        self.change = change
        self.preview = None
        self.drift = {}
        self.ticking = False
        self.targets = [Gtk.TargetEntry.new('application/x-lumenstep-pin', Gtk.TargetFlags.SAME_APP, 0)]
        self.drag_dest_set(Gtk.DestDefaults.MOTION | Gtk.DestDefaults.DROP, self.targets, Gdk.DragAction.MOVE)
        self.connect('drag-motion', self.motion)
        self.connect('drag-leave', self.reset)
        self.connect('drag-data-received', self.drop)

    def bind_pin(self, button, key):
        button.key = key
        button.drag_source_set(Gdk.ModifierType.BUTTON1_MASK, self.targets, Gdk.DragAction.MOVE)
        button.connect('drag-data-get', lambda w, c, d, *_: d.set(d.get_target(), 8, key.encode()))
        button.connect('drag-begin', self.lift)
        button.connect('drag-end', self.reset)

    def lift(self, button, context):
        # Use the button's actual artwork (including the running mark) at
        # dock scale. Keep its center under the pointer as the slot moves.
        child = button.get_child()
        width, height = child.get_allocated_width(), child.get_allocated_height()
        scale = child.get_scale_factor()
        surface = cairo.ImageSurface(cairo.FORMAT_ARGB32, width*scale, height*scale)
        surface.set_device_scale(scale, scale)
        child.draw(cairo.Context(surface))
        surface.set_device_offset(-width*scale//2, -(height//2+5)*scale)
        Gtk.drag_set_icon_surface(context, surface)

    def slot(self, x):
        # Use fixed slots so moving a button under the pointer can't change the target.
        index = max(0, min(len(self.keys) - 1, x * len(self.keys) // self.get_allocated_width()))
        if self.get_direction() == Gtk.TextDirection.RTL:
            return len(self.keys) - 1 - index
        return index

    def animate(self):
        if self.drift and not self.ticking:
            self.last_tick = time.monotonic()
            self.ticking = True
            self.add_tick_callback(self.advance)

    def advance(self, widget, clock):
        now = time.monotonic()
        dt = now - self.last_tick
        self.last_tick = now
        # Closed-form critically damped spring in slot units. Keep velocity
        # across reversals and use elapsed time even if a frame was skipped.
        decay = math.exp(-32 * dt)
        for key, (x, velocity) in list(self.drift.items()):
            delta = (velocity + 32 * x) * dt
            x, velocity = (x + delta) * decay, (velocity - 32 * delta) * decay
            if abs(x) < .003 and abs(velocity) < .1:
                del self.drift[key]
            else:
                self.drift[key] = x, velocity
        self.queue_draw()
        self.ticking = bool(self.drift)
        return self.ticking

    def do_draw(self, ctx):
        if not self.drift:
            return Gtk.Box.do_draw(self, ctx)
        step = (self.get_allocated_width() + self.get_spacing()) / len(self.keys)
        if self.get_direction() == Gtk.TextDirection.RTL:
            step = -step
        for button in self.get_children():
            ctx.save()
            ctx.translate(round(self.drift.get(button.key, (0, 0))[0] * step), 0)
            self.propagate_draw(button, ctx)
            ctx.restore()
        return False

    def move_gap(self, source, index):
        before = {child: i for i, child in enumerate(self.get_children())}
        self.reorder_child(source, index)
        self.drift.pop(source.key, None)
        if animations():
            for i, child in enumerate(self.get_children()):
                if child != source and i != before[child]:
                    x, velocity = self.drift.get(child.key, (0, 0))
                    self.drift[child.key] = (x + before[child] - i, velocity)
            self.animate()

    def motion(self, box, context, x, y, timestamp):
        source = Gtk.drag_get_source_widget(context)
        if source is None or source.get_parent() != self:
            return False
        index = self.slot(x)
        if self.preview != (source, index):
            self.preview = (source, index)
            source.get_child().set_opacity(0)
            source.get_style_context().add_class('drop-slot')
            self.move_gap(source, index)
        return False

    def reset(self, *_):
        if self.preview:
            source, _ = self.preview
            self.preview = None
            if source.get_parent() == self:
                self.move_gap(source, self.keys.index(source.key))
                source.get_child().set_opacity(1)
                source.get_style_context().remove_class('drop-slot')

    def drop(self, box, context, x, y, data, info, timestamp):
        source = Gtk.drag_get_source_widget(context)
        if source is not None and source.get_parent() == self:
            index = self.slot(x)
            target = self.keys[index]
            if source.key != target and self.change(source.key, target) is not False:
                # drag-leave can precede drag-data-received. Retarget the
                # same spring in either case and finish it after the rebuild.
                self.keys.remove(source.key)
                self.keys.insert(index, source.key)
                self.move_gap(source, index)
        self.reset()


class Launcher:
    def __init__(self, desktop, surface, out, defaults, native, programs=None):
        self.surface = surface
        self.desktop = desktop
        self.native = native
        self.programs = programs
        fixtures = None
        if programs is not None:
            fixtures = {k: (name, programs[name][0]) for k, name in native.items()}
            fixtures[SETTINGS] = ('System Settings', 'LumenSettings')
        self.catalog = Catalog(fixtures)
        self.pins = Pins((k for k in defaults if k in self.catalog.apps), persistent=programs is None)
        self.names = WindowNames()
        desktop.global_menu.window_items = self.app_windows
        self.menu = None
        self.columns = 5
        self._live_windows = []
        self._windows_by_key = {}
        self._activity_by_key = {}
        self._transient_order = []
        self._transient_meta = {}
        self._dock_signature = None
        css = Gtk.CssProvider()
        css.load_from_data(STYLE)
        Gtk.StyleContext.add_provider_for_screen(Gdk.Screen.get_default(), css, 810)
        self.window = surface('launcher', Layer.Layer.OVERLAY, [
            Layer.Edge.TOP, Layer.Edge.BOTTOM, Layer.Edge.LEFT, Layer.Edge.RIGHT])
        Layer.set_keyboard_mode(self.window, Layer.KeyboardMode.EXCLUSIVE)
        self.window.set_name('finder')
        self.window.connect('key-press-event', self.key)
        self.window.connect('delete-event', lambda *_: self.window.hide_on_delete())
        background = Gtk.EventBox()
        background.connect('button-press-event', self.dismiss)
        self.window.add(background)
        self.box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=10,
                           valign=Gtk.Align.CENTER, halign=Gtk.Align.CENTER)
        self.box.set_name('library')
        background.add(self.box)
        header = Gtk.Box(spacing=12)
        self.box.add(header)
        self.search = Gtk.SearchEntry(placeholder_text='Search apps')
        self.search.connect('changed', self.render)
        self.search.connect('stop-search', lambda *_: self.window.hide())
        header.pack_start(self.search, True, True, 0)
        self.categories = Gtk.ComboBoxText()
        header.add(self.categories)
        self.categories.connect('changed', self.render)
        self.categories.set_tooltip_text('Switch categories with Ctrl+Left and Ctrl+Right')
        self.scroll = Gtk.ScrolledWindow()
        self.scroll.set_policy(Gtk.PolicyType.NEVER, Gtk.PolicyType.AUTOMATIC)
        self.box.add(self.scroll)
        self.rows = Gtk.FlowBox(homogeneous=True, column_spacing=4, row_spacing=4,
                                valign=Gtk.Align.START)
        self.rows.set_activate_on_single_click(True)
        self.rows.set_selection_mode(Gtk.SelectionMode.SINGLE)
        self.rows.connect('selected-children-changed', self.selection_changed)
        self.rows.connect('child-activated', lambda _, row: self.open_result(row.key))
        self.scroll.add(self.rows)
        empty = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=12,
                        halign=Gtk.Align.CENTER, valign=Gtk.Align.CENTER)
        empty.add(Gtk.Label(label='No matching apps'))
        reset = Gtk.Button(label='Show all apps')
        reset.get_style_context().add_class('reset')
        reset.connect('clicked', self.reset_search)
        empty.add(reset)
        empty.show_all()
        self.empty = empty
        self.box.add(empty)
        footer = Gtk.Box(spacing=8)
        self.hint = Gtk.Label(xalign=0, ellipsize=Pango.EllipsizeMode.END)
        self.hint.set_name('hint')
        footer.pack_start(self.hint, True, True, 0)
        self.pin = Gtk.Button()
        self.pin.set_tooltip_text('Ctrl+P to pin or unpin. Ctrl+Shift+Left or Right to move a pin.')
        self.pin.connect('clicked', lambda *_: self.toggle_pin())
        footer.add(self.pin)
        self.box.add(footer)
        self.focus_request = out / 'focus-dock'
        self.focus_monitor = Gio.File.new_for_path(str(self.focus_request)).monitor_file(Gio.FileMonitorFlags.NONE, None)
        self.focus_monitor.connect('changed', self.focus_requested)
        self.request = out / 'show-apps'
        self.monitor = Gio.File.new_for_path(str(self.request)).monitor_file(Gio.FileMonitorFlags.NONE, None)
        self.monitor.connect('changed', self.requested)
        self.settings_request = out / 'show-settings'
        self.settings_monitor = Gio.File.new_for_path(str(self.settings_request)).monitor_file(
            Gio.FileMonitorFlags.NONE, None)
        self.settings_monitor.connect('changed', self.open_settings)
        if programs is None:
            self.changes = Gio.AppInfoMonitor.get()
            self.changes.connect('changed', self.refresh)
            if self.catalog.tree is not None:
                self.catalog.tree.connect('changed', self.refresh)
        self.desktop.switcher.add_windows_listener(self.update_windows)

    def open_settings(self, *_):
        if self.settings_request.exists():
            # The request may name a page, such as accounts. A plain touch opens the first.
            try:
                page = self.settings_request.read_text()[:32].strip()
            except (OSError, UnicodeDecodeError):
                page = ''
            self.settings_request.unlink(missing_ok=True)
            self.window.hide()
            self.desktop.settings.show(page or 0)

    def requested(self, *_):
        if self.request.exists():
            self.request.unlink(missing_ok=True)
            self.toggle()

    def refresh(self, *_):
        self.catalog = Catalog()
        if self.catalog.tree is not None:
            self.catalog.tree.connect('changed', self.refresh)
        self.desktop.switcher.resolver.clear_cache()
        if self.desktop.layers:
            self.desktop.layers.launcher.refresh()
        self._sync_windows(rebuild=True)
        if self.window.get_visible():
            self.filters()

    def update_windows(self, windows):
        self._live_windows = list(windows)
        self._sync_windows(rebuild=False)

    def _pinned_keys(self):
        return [k for k in self.pins.order if k in self.catalog.apps and k != SETTINGS]

    def _sync_windows(self, *, rebuild: bool):
        keys = self._pinned_keys()
        old_running = self._windows_by_key
        old_activity = getattr(self, '_activity_by_key', {})
        self._windows_by_key, self._transient_order, self._transient_meta = group_running_windows(
            self._live_windows, self.desktop.switcher.resolver, keys, self._transient_order, skip_keys=(SETTINGS,)
        )
        act = _activities_controller(self.desktop)
        new_activity = {}
        if act is not None:
            active_meta = act.active_app_meta()
            for app_key, ameta in active_meta.items():
                if app_key != SETTINGS and app_key not in keys and app_key not in self._transient_order:
                    self._transient_order.append(app_key)
                if app_key not in self._transient_meta:
                    self._transient_meta[app_key] = {
                        'desktop_key': ameta.get('desktop_key'),
                        'app_info': self.catalog.apps.get(app_key),
                        'app_id': ameta.get('app_id', ''),
                        'icon_key': ameta.get('icon_key', ''),
                        'instance': '',
                        'title': ameta.get('app_name', ''),
                    }
            for app_key in [*keys, *self._transient_order, SETTINGS]:
                summary = act.dock_summary(app_key, len(self._windows_by_key.get(app_key, ())))
                if summary is not None:
                    new_activity[app_key] = summary
        self._activity_by_key = new_activity
        self.names.update(self._windows_by_key)
        new_running = self._windows_by_key
        if self.desktop.layers and (old_running != new_running or old_activity != new_activity):
            self.desktop.layers.panel.changed()
        if self.menu:
            self.refresh_menu()
        if self.desktop.layers:
            self.desktop.layers.launcher.refresh_menu()
        sig = (
            tuple(keys),
            tuple(
                (
                    k,
                    self._transient_meta[k]['desktop_key'],
                    bool(self._transient_meta[k]['app_info'] and self._transient_meta[k]['app_info'].get_icon()),
                    self._transient_meta[k]['app_id'],
                )
                for k in self._transient_order
            ),
            self.desktop.preferences.size,
        )
        if rebuild or sig != self._dock_signature:
            self._dock_signature = sig
            self.dock()
            return

        changed_keys = (
            old_running.keys() | new_running.keys()
            | old_activity.keys() | new_activity.keys()
        )
        for key in changed_keys:
            if (old_running.get(key) != new_running.get(key)
                    or old_activity.get(key) != new_activity.get(key)):
                self.desktop.redraw_app(key)
                for view in self.desktop.views.values():
                    if key in view.buttons:
                        self.name_button(view.buttons[key].get_parent(), key)

    def dismiss(self, _, event):
        rect = self.box.get_allocation()
        if not (rect.x <= event.x < rect.x + rect.width and rect.y <= event.y < rect.y + rect.height):
            self.window.hide()

    def filters(self):
        self.categories.remove_all()
        self.categories.append_text('All Apps')
        for group in sorted(self.catalog.groups):
            self.categories.append_text(group)
        self.categories.set_active(0)

    def reset_search(self, *_):
        self.categories.set_active(0)
        self.search.set_text('')
        self.search.grab_focus()

    def active_output(self):
        return next((w['output'] for w in self._live_windows if w.get('focused') and w.get('output')), None)

    def target(self):
        return self.desktop.monitor_for_output(self.active_output()) or next(iter(self.desktop.views), None)

    def release_dock(self):
        for view in self.desktop.views.values():
            if Layer.get_keyboard_mode(view.dock) == Layer.KeyboardMode.EXCLUSIVE:
                Layer.set_keyboard_mode(view.dock, Layer.KeyboardMode.NONE)

    def focus_requested(self, *_):
        if not self.focus_request.exists():
            return
        self.focus_request.unlink(missing_ok=True)
        workspace = getattr(self.desktop, 'workspace', None)
        if workspace is not None:
            workspace.skip_prompt()
        self.close_menu()
        if self.desktop.layers:
            layers = self.desktop.layers
            layers.send('dockFocus', output=self.active_output() or next(iter(layers.sizes), None))
        elif (view := self.desktop.views.get(self.target())):
            self.window.hide()
            self.release_dock()
            Layer.set_keyboard_mode(view.dock, Layer.KeyboardMode.EXCLUSIVE)
            view.buttons[GRID].get_parent().grab_focus()

    def toggle(self, *_, target=None):
        workspace = getattr(self.desktop, 'workspace', None)
        if workspace is not None:
            workspace.skip_prompt()
        self.close_menu()
        if self.desktop.layers:
            return self.desktop.layers.launcher.toggle(self.active_output())
        self.release_dock()
        if self.window.get_visible():
            self.window.hide()
            return
        target = target or self.target()
        if target is None:
            return
        Layer.set_monitor(self.window, target)
        monitor = target.get_geometry()
        self.columns = max(2, min(5, (monitor.width-64)//124))
        self.rows.set_min_children_per_line(self.columns)
        self.rows.set_max_children_per_line(self.columns)
        width = min(self.columns*128, monitor.width-64)
        height = max(96, min(4, (monitor.height-180)//100)*100-4)
        self.scroll.set_size_request(width, height)
        self.empty.set_size_request(width, height)
        self.search.set_width_chars(6)
        self.search.set_max_width_chars(24)
        self.search.set_text('')
        self.window.show_all()
        self.filters()
        self.search.grab_focus()

    def render(self, *_):
        if self.categories.get_active() < 0:
            return
        for row in self.rows.get_children():
            row.destroy()
        group = self.categories.get_active_text() if self.categories.get_active() else None
        keys = self.catalog.search(self.search.get_text(), group)
        for key in keys:
            row = Gtk.FlowBoxChild()
            row.key = key
            row.set_size_request(-1, 96)
            title = self.title(key)
            stack = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=6, valign=Gtk.Align.CENTER)
            stack.add(Gtk.Image.new_from_surface(self.art(key, 44, self.window.get_scale_factor())))
            name = Gtk.Label(label=title, ellipsize=Pango.EllipsizeMode.END)
            name.set_max_width_chars(1)
            stack.add(name)
            row.add(stack)
            row.set_tooltip_text(title)
            row.get_accessible().set_name(title)
            self.rows.add(row)
        self.rows.show_all()
        self.scroll.set_visible(bool(keys))
        self.empty.set_visible(not keys)
        self.select(0)
        self.selection_changed()
        self.scroll.get_vadjustment().set_value(0)

    def selected(self):
        return next(iter(self.rows.get_selected_children()), None)

    def selection_changed(self, *_):
        row = self.selected()
        self.pin.set_visible(bool(row))
        if row:
            self.pin.set_sensitive(row.key != SETTINGS)
            self.pin.set_label('On Dock' if row.key == SETTINGS else self.pin_label(row.key))
        self.hint.set_text('Arrows  Select     Enter  Open     Ctrl+P  Pin     Esc  Close'
                           if row else 'Try another search or category')

    def select(self, index):
        row = self.rows.get_child_at_index(max(0, index))
        if row:
            self.rows.select_child(row)
            rect = row.get_allocation()
            self.scroll.get_vadjustment().clamp_page(rect.y, rect.y + rect.height)

    def toggle_pin(self):
        row = self.selected()
        if row and row.key != SETTINGS:
            self.change(row.key)
            self.selection_changed()
            self.search.grab_focus()

    def key(self, _, event):
        key = event.keyval
        row = self.selected()
        ctrl = event.state & Gdk.ModifierType.CONTROL_MASK
        if key == Gdk.KEY_Escape:
            self.window.hide()
        elif ctrl and key in (Gdk.KEY_Left, Gdk.KEY_Right):
            direction = 1 if key == Gdk.KEY_Right else -1
            if event.state & Gdk.ModifierType.SHIFT_MASK:
                pins = self._pinned_keys()
                if row and row.key in pins:
                    index = pins.index(row.key) + direction
                    if 0 <= index < len(pins):
                        self.change(row.key, pins[index])
            else:
                index = self.categories.get_active() + direction
                self.categories.set_active(index % (1 + len(self.catalog.groups)))
        elif ctrl and key == Gdk.KEY_p:
            self.toggle_pin()
        elif self.search.has_focus() and row and key in (Gdk.KEY_Up, Gdk.KEY_Down, Gdk.KEY_Left, Gdk.KEY_Right):
            delta = {Gdk.KEY_Up: -self.columns, Gdk.KEY_Down: self.columns, Gdk.KEY_Left: -1, Gdk.KEY_Right: 1}
            self.select(min(len(self.rows.get_children())-1, row.get_index() + delta[key]))
        elif self.search.has_focus() and key in (Gdk.KEY_Return, Gdk.KEY_KP_Enter):
            if row:
                self.open_result(row.key)
            else:
                self.reset_search()
        else:
            return False
        return True

    def open_result(self, key):
        self.window.hide()
        self.activate_app(key, self.desktop.views.get(Layer.get_monitor(self.window)))

    def builtin(self, key):
        # A user's higher-priority desktop file must always run its own Exec.
        if key in self.native and (self.programs is not None or self.catalog.apps[key].get_filename() == str(
                Path('/usr/share/applications') / key)):
            return self.native[key]

    def launch(self, key):
        app = self.catalog.apps.get(key)
        if app is None:
            return
        workspace = getattr(self.desktop, 'workspace', None)
        if workspace is not None:
            workspace.skip_prompt()
        self.window.hide()
        try:
            if key in self.catalog.native:
                return subprocess.Popen(['/usr/bin/lumen-gnustep', self.catalog.native[key]])
            name = self.builtin(key)
            if name:
                return self.desktop.open(name)
            context = Gdk.Display.get_default().get_app_launch_context()
            context.set_timestamp(Gtk.get_current_event_time())
            app.launch([], context)
        except (OSError, GLib.Error) as error:
            self.desktop.settings.error(str(error))

    def activate_app(self, key, view=None):
        windows = self._windows_by_key.get(key, [])
        if len(windows) > 1 and view:
            self.popup(view, key, context=False)
        elif windows:
            self.desktop.switcher.focus_view(windows[0]['id'])
        elif (act := _activities_controller(self.desktop)) is not None and key in getattr(self, '_activity_by_key', {}):
            if not act.show_app(key) and key in self.catalog.apps:
                self.launch(key)
        elif key == SETTINGS:
            self.desktop.settings.show()
        elif key in self.catalog.apps:
            self.launch(key)

    def pin_label(self, key):
        return 'Remove from Dock' if key in self.pins.order else 'Pin to Dock'

    def change(self, key, target=None):
        try:
            self.pins.change(key, target)
        except OSError as error:
            self.desktop.settings.error(str(error))
            return False
        if self.programs is not None:
            self.desktop.dock_names = [self.native[k] for k in self._pinned_keys()]
        # Also called directly as a one-shot GLib idle callback. Returning
        # True would toggle the pin again on every main loop iteration.
        GLib.idle_add(self._sync_windows_idle)

    def _sync_windows_idle(self):
        self._sync_windows(rebuild=True)
        return False

    def title(self, key):
        if key == GRID:
            return 'All Apps'
        if key == MORE:
            return 'More Apps'
        if key == SETTINGS:
            return 'System Settings'
        if key in self.catalog.apps:
            return self.catalog.apps[key].get_display_name()
        meta = self._transient_meta.get(key, {})
        return self.desktop.switcher.resolver.display_name(
            meta.get('app_id', ''), meta.get('title', ''), meta.get('instance', ''))

    def art(self, key, size, scale):
        resolver = self.desktop.switcher.resolver
        if key in (GRID, MORE, SETTINGS):
            from media_keys import _load_symbolic_surface
            ink = self.desktop.settings.appearance.effective_palette()['fg_primary']
            name = {GRID: 'view-app-grid-symbolic', MORE: 'view-more-horizontal-symbolic',
                    SETTINGS: 'preferences-system-symbolic'}[key]
            image = _load_symbolic_surface(name, size, scale, (*[c/255 for c in ink], 1))
            if image:
                return image
        app = self.catalog.apps.get(key)
        if app:
            image = resolver._load_gicon(app.get_icon(), size, scale)
            if image:
                return image
        meta = self._transient_meta.get(key, {})
        ident = self.programs[self.native[key]][0] if self.programs and key in self.native else meta.get('app_id', key)
        return resolver.icon_surface(ident, self.title(key), size, scale, meta.get('instance', ''))

    def status(self, key):
        windows = self._windows_by_key.get(key, ())
        return len(windows), any(w.get('focused') for w in windows)

    def name_button(self, button, key):
        count, active = self.status(key)
        name = self.title(key)
        if key == GRID:
            name += '  ·  Super'
        if count:
            name += f'  ·  {count} window' + ('s' if count != 1 else '')
        if active:
            name += ', active'
        activity = getattr(self, '_activity_by_key', {}).get(key)
        if activity and activity.get('accessible'):
            name += f'  ·  {activity["accessible"]}'
        button.set_tooltip_text(name)
        button.get_accessible().set_name(name)

    def window_items(self, key):
        items = []
        for win in self._windows_by_key.get(key, ()):
            mark = '✓' if win.get('focused') else '−' if win.get('minimized') else '   '
            label = win['label']
            if win.get('minimized'):
                label += '  (Minimized)'
            if win.get('dialog'):
                label += '  (Dialog)'
            wid = win['id']
            # Never fall back to app_id if a row disappears under the pointer.
            items.append((f'window:{wid}', f'{mark}   {label}',
                          lambda i=wid: self.desktop.switcher.focus_view(i)))
        return items

    def app_windows(self, name):
        # The app's exported menu is never modified. These actions and
        # titles stay inside the shell, scoped to the visible native group.
        key = next((k for k, app in self.native.items() if app == name), None)
        return self.window_items(key) if key else []

    def menu_items(self, key, context=True, overflow=()):
        if key == MORE:
            choices = []
            for hidden in overflow:
                rows = self.window_items(hidden)
                if rows:
                    choices.extend((identity, self.title(hidden) + '   ' + label, action)
                                   for identity, label, action in rows)
                elif hidden in self._pinned_keys():
                    choices.append((hidden, self.title(hidden), lambda k=hidden: self.activate_app(k)))
            return choices
        choices = self.window_items(key)
        if not context:
            return choices
        app = self.catalog.apps.get(key)
        windows = self._windows_by_key.get(key, ())
        activity = getattr(self, '_activity_by_key', {}).get(key)
        act = _activities_controller(self.desktop)
        if not windows and activity and act is not None:
            choices.append(('show-activity', 'Show Activity', lambda k=key: act.show_app(k)))
        if key != SETTINGS and app:
            if not windows:
                choices.append(('open', 'Open', lambda: self.launch(key)))
            elif hasattr(app, 'list_actions') and 'new-window' in app.list_actions():
                choices.append(('new', 'New Window', lambda: app.launch_action(
                    'new-window', Gdk.Display.get_default().get_app_launch_context())))
            choices.append(('pin', self.pin_label(key), lambda: self.change(key)))
        if windows:
            ids = [w['id'] for w in windows]
            choices.append(('close', 'Close All' if len(ids) > 1 else 'Close',
                            lambda: [self.desktop.switcher.close_view(i) for i in ids]))
        return choices

    def close_menu(self, *_):
        if self.menu:
            menu, self.menu = self.menu, None
            menu.destroy()
        return True

    def refresh_menu(self):
        menu = self.menu
        choices = self.menu_items(*menu.request)
        if not choices:
            self.close_menu()
            return
        rows = menu.rows
        existing = {item.identity: item for item in rows.get_children()}
        selected = rows.get_selected_row()
        for index, (identity, title, action) in enumerate(choices):
            item = existing.pop(identity, None)
            if not item:
                item = Gtk.ListBoxRow()
                item.identity = identity
                label = Gtk.Label(xalign=0, ellipsize=Pango.EllipsizeMode.MIDDLE)
                item.add(label)
                rows.insert(item, index)
            item.action = action
            item.get_child().set_text(title)
            item.get_accessible().set_name(title)
        for item in existing.values():
            item.destroy()
        menu.card.set_size_request(menu.width, min(menu.limit, len(choices)*36+12))
        menu.show_all()
        if not selected or selected in existing.values():
            first = rows.get_row_at_index(0)
            rows.select_row(first)
            first.grab_focus()

    def popup(self, view, key, context=True):
        self.close_menu()
        anchor = view.buttons.get(key) or view.buttons.get(MORE) or view.buttons[GRID]
        bounds = view.monitor.get_geometry()
        menu = self.menu = self.surface('dock-menu', Layer.Layer.OVERLAY, [
            Layer.Edge.TOP, Layer.Edge.BOTTOM, Layer.Edge.LEFT, Layer.Edge.RIGHT])
        Layer.set_monitor(menu, view.monitor)
        Layer.set_exclusive_zone(menu, -1)
        Layer.set_keyboard_mode(menu, Layer.KeyboardMode.EXCLUSIVE)
        menu.request = key, context, view.overflow
        bottom = view.dock.get_allocated_height()+16
        menu.width = min(360, bounds.width-24)
        menu.limit = max(48, bounds.height-bottom-48)
        center = ((bounds.width-view.dock.get_allocated_width())//2
                  + anchor.translate_coordinates(view.dock, anchor.get_allocated_width()//2, 0)[0])
        menu.card = Gtk.ScrolledWindow(halign=Gtk.Align.START, valign=Gtk.Align.END,
                                      margin_bottom=bottom, margin_start=max(12, min(
                                          center-menu.width//2, bounds.width-menu.width-12)))
        menu.card.set_policy(Gtk.PolicyType.NEVER, Gtk.PolicyType.AUTOMATIC)
        menu.card.set_name('dock-menu')
        menu.rows = Gtk.ListBox()
        menu.rows.set_activate_on_single_click(True)
        menu.card.add(menu.rows)
        background = Gtk.EventBox()
        background.add(menu.card)
        menu.add(background)

        def outside(_, event):
            rect = menu.card.get_allocation()
            if not (rect.x <= event.x < rect.x+rect.width and rect.y <= event.y < rect.y+rect.height):
                return self.close_menu()
            return False

        def activate(_, row):
            action = row.action
            self.close_menu()
            action()

        def menu_key(_, event):
            if event.keyval == Gdk.KEY_Escape:
                return self.close_menu()
            if event.keyval in (Gdk.KEY_Return, Gdk.KEY_KP_Enter, Gdk.KEY_space):
                row = menu.rows.get_selected_row()
                if row:
                    activate(menu.rows, row)
                return True
            return False

        background.connect('button-press-event', outside)
        menu.connect('key-press-event', menu_key)
        menu.rows.connect('row-activated', activate)
        self.refresh_menu()

    def dock_key(self, dock, event, view):
        key = event.keyval
        keys = list(view.buttons)
        index = next((i for i,k in enumerate(keys) if view.buttons[k].get_parent().has_focus()), 0)
        if key in (Gdk.KEY_Left, Gdk.KEY_Right, Gdk.KEY_Home, Gdk.KEY_End):
            pos = {Gdk.KEY_Left: index-1, Gdk.KEY_Right: index+1, Gdk.KEY_Home: 0, Gdk.KEY_End: -1}[key]
            view.buttons[keys[pos % len(keys)]].get_parent().grab_focus()
        elif key in (Gdk.KEY_Escape, Gdk.KEY_Return, Gdk.KEY_KP_Enter, Gdk.KEY_space, Gdk.KEY_Menu,
                     Gdk.KEY_Up) or (key == Gdk.KEY_F10 and event.state & Gdk.ModifierType.SHIFT_MASK):
            if key == Gdk.KEY_Escape:
                Layer.set_keyboard_mode(dock, Layer.KeyboardMode.NONE)
            else:
                self.invoke(view, keys[index], key in (Gdk.KEY_Menu, Gdk.KEY_F10, Gdk.KEY_Up))
        else:
            return False
        return True

    def invoke(self, view, key, context=False):
        Layer.set_keyboard_mode(view.dock, Layer.KeyboardMode.NONE)
        if key == GRID:
            self.toggle(target=view.monitor)
        elif context or key == MORE:
            self.popup(view, key)
        else:
            self.activate_app(key, view)
        return True

    def draw_icon(self, area, ctx, key, size):
        w, h = area.get_allocated_width(), area.get_allocated_height()
        if key in (GRID, MORE, SETTINGS):
            size -= 8
        image = self.art(key, size, area.get_scale_factor())
        ctx.set_source_surface(image, (w-size)/2, (h-size)/2)
        ctx.paint()
        palette = self.desktop.settings.appearance.effective_palette()
        draw_status(ctx, w, h, *self.status(key), palette['fg_primary'], palette['accent_outline'])
        activity = getattr(self, '_activity_by_key', {}).get(key)
        if activity:
            surface_bg = palette.get('card_bg', palette.get('dock_fill', (255, 255, 255))[:3])
            draw_activity_badge(
                ctx, w, h, size, activity,
                palette['fg_primary'], palette['accent_outline'], surface_bg,
                rtl=(area.get_direction() == Gtk.TextDirection.RTL),
            )

    def dock(self):
        if self.desktop.layers:
            return self.desktop.layers.dock()
        for view in self.desktop.views.values():
            self.build_dock(view)

    def build_dock(self, view):
        if self.desktop.layers:
            return self.desktop.layers.dock()
        dock = view.dock.get_child()
        drift = {}
        if not hasattr(view, 'overflow'):
            view.dock.connect('key-press-event', self.dock_key, view)
        focused = next((k for k,a in view.buttons.items() if a.get_parent().has_focus()), GRID)
        for button in dock.get_children():
            if isinstance(button, PinnedApps):
                drift = button.drift.copy()
            button.destroy()
        view.buttons.clear()
        size = self.desktop.preferences.size
        keys, transient, view.overflow = dock_layout(view.monitor.get_geometry().width, size,
                                                    self._pinned_keys(), self._transient_order)
        def add(key, parent=dock):
            button = Gtk.Button()
            self.name_button(button, key)
            area = Gtk.DrawingArea()
            area.set_size_request(size+16, size+16)
            area.connect('draw', self.draw_icon, key, size)
            button.add(area)
            button.connect('clicked', lambda _: self.invoke(view, key))
            button.connect('button-press-event', lambda _, e: e.button == 3 and self.invoke(view, key, True))
            parent.add(button)
            view.buttons[key] = area
            return button

        add(GRID)
        if keys:
            pins = PinnedApps(keys, self.change, 0)
            dock.add(pins)
            for key in keys:
                pins.bind_pin(add(key, pins), key)
            pins.drift = drift
            pins.animate()
        if transient:
            sep = Gtk.Box()
            sep.get_style_context().add_class('dock-sep')
            sep.set_valign(Gtk.Align.CENTER)
            sep.set_size_request(2, size-8)
            dock.add(sep)
            for key in transient:
                add(key)
        if view.overflow:
            add(MORE)
        add(SETTINGS)
        view.dock.show_all()
        view.dock.resize(1, 1)
        if Layer.get_keyboard_mode(view.dock) == Layer.KeyboardMode.EXCLUSIVE:
            view.buttons.get(focused, view.buttons[GRID]).get_parent().grab_focus()
