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
from arrangements import group_icon
from catalog import Catalog, Pins
from tile_pairs import (
    LAYOUT_PAIR,
    cell_norm_box,
    is_pair_key,
    pair_accessible_label,
    pair_id_from_key,
    pair_key,
)
from dock_stacks import (
    DockStackPopover,
    MAX_RECENT_FILES,
    RecentFilesStore,
    classify_file,
    draw_kind_glyph,
    folder_accessible_label,
    folder_display_name,
    folder_key,
    folder_path_from_key,
    is_folder_key,
    normalize_folder_path,
    open_folder_in_files,
    open_item_default,
    parse_desktop_actions,
    render_folder_stack_icon,
    scan_folder_stack,
    stack_css_for_palette,
    transfer_files_to_folder,
)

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


def _continuity_service(desktop):
    svc = getattr(desktop, 'continuity', None)
    return svc if getattr(svc, '_is_continuity_service', False) is True else None


def _draw_phone_glyph(ctx, cx, cy, size, rgba):
    s = size / 14.0
    ctx.save()
    ctx.set_source_rgba(*rgba)
    ctx.set_line_width(max(1.1, 1.35 * s))
    ctx.set_line_cap(1)
    ctx.set_line_join(1)
    _pill_capsule(ctx, cx - 3.2 * s, cy - 5.2 * s, 6.4 * s, 10.4 * s, 1.4 * s)
    ctx.stroke()
    ctx.move_to(cx - 1.1 * s, cy + 3.2 * s)
    ctx.line_to(cx + 1.1 * s, cy + 3.2 * s)
    ctx.stroke()
    ctx.restore()


def draw_handoff_badge(ctx, width, height, icon_size, ink, accent, surface_bg, rtl=False):
    """Draw a calm 16-unit upper-leading Continuity handoff badge (no overlap with count or activity)."""
    r = 8.0
    cx = (width - icon_size) * 0.5 + 7.0
    if rtl:
        cx = width - cx
    cy = (height - icon_size) * 0.5 + 7.0
    ctx.save()
    ctx.set_source_rgba(*(c / 255.0 for c in surface_bg), 0.96)
    ctx.new_path()
    ctx.arc(cx, cy, r + 1.2, 0.0, math.tau)
    ctx.fill()
    ctx.set_source_rgba(*(c / 255.0 for c in surface_bg), 1.0)
    ctx.new_path()
    ctx.arc(cx, cy, r, 0.0, math.tau)
    ctx.fill()
    ctx.set_line_width(1.4)
    ctx.set_source_rgb(*(c / 255.0 for c in accent))
    ctx.new_path()
    ctx.arc(cx, cy, r - 0.7, 0.0, math.tau)
    ctx.stroke()
    _draw_phone_glyph(ctx, cx, cy, 9.5, (*(c / 255.0 for c in accent), 1.0))
    ctx.restore()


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

    def __init__(self, keys, change, spacing, *, on_drag_begin=None, on_drag_end=None):
        super().__init__(spacing=spacing, homogeneous=True)
        self.keys = keys
        self.change = change
        self._on_drag_begin = on_drag_begin
        self._on_drag_end = on_drag_end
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
        button.connect('drag-end', self._ended)

    def _ended(self, button, *_):
        self.reset()
        if self._on_drag_end is not None:
            self._on_drag_end(button.key)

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
        if self._on_drag_begin is not None:
            self._on_drag_begin(button.key)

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
        persist = (programs is None or os.getenv('LUMEN_PERSONAL') == '1'
                   or os.getenv('LUMEN_DOCK_PERSIST') == '1')
        self.pins = Pins((k for k in defaults if k in self.catalog.apps), persistent=persist)
        self.recent = RecentFilesStore()
        self.stack_popover = None
        self._folder_monitors = {}
        self._folder_snapshots = {}
        self._dock_file_monitor = None
        self._menu_css = None
        self._drag_catcher = None
        self._tile_drag_committed = False
        self._tile_app_targets = [
            Gtk.TargetEntry.new('application/x-lumenstep-tile-app', Gtk.TargetFlags.SAME_APP, 1),
        ]
        self.names = WindowNames()
        desktop.global_menu.window_items = self.app_windows
        self.menu = None
        self.columns = 5
        self._live_windows = []
        self._windows_by_key = {}
        self._activity_by_key = {}
        self._handoff_by_key = {}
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
        self._setup_dock_watch()
        self._sync_folder_monitors()
        self.desktop.switcher.add_windows_listener(self.update_windows)

    def _setup_dock_watch(self):
        watch_path = getattr(self.pins, 'watch_path', None)
        if not watch_path or self.pins.path is None:
            return
        try:
            watch_path.parent.mkdir(parents=True, exist_ok=True)
            mon = Gio.File.new_for_path(str(watch_path)).monitor_file(
                Gio.FileMonitorFlags.WATCH_MOVES, None
            )
            mon.connect('changed', self._on_dock_file_changed)
            self._dock_file_monitor = mon
        except (OSError, GLib.Error):
            self._dock_file_monitor = None

    def _on_dock_file_changed(self, _mon, _file, _other, event_type):
        if event_type in (
            Gio.FileMonitorEvent.CHANGED,
            Gio.FileMonitorEvent.CREATED,
            Gio.FileMonitorEvent.DELETED,
            Gio.FileMonitorEvent.RENAMED,
            Gio.FileMonitorEvent.MOVED_IN,
            Gio.FileMonitorEvent.MOVED_OUT,
            Gio.FileMonitorEvent.CHANGES_DONE_HINT,
        ):
            if self.pins.reload():
                self._sync_folder_monitors()
                self._sync_windows(rebuild=True)

    def _folder_keys(self):
        return [folder_key(p) for p in self.pins.folder_paths()]

    def _pair_keys(self):
        return [pair_key(p['id']) for p in getattr(self.pins, 'pairs', ())]

    def _start_tile_drag_catcher(self, key, view, *, source='dock'):
        tp = getattr(self.desktop, 'tile_pairs', None)
        if tp is None or view is None or is_pair_key(key) or is_folder_key(key) or key in (GRID, MORE, SETTINGS):
            return
        self._stop_tile_drag_catcher(cancel=True)
        self._tile_drag_committed = False
        geo = view.monitor.get_geometry()
        ow, oh = int(geo.width), int(geo.height)
        out_name = next(
            (o.name for o in (self.desktop.settings.displays._applied_outputs or self.desktop.settings.displays.live_outputs)
             if o.enabled and (o.x, o.y) == (geo.x, geo.y)),
            None,
        ) or self.active_output() or ''
        dock_rect = None
        if source == 'dock':
            dw = max(1, view.dock.get_allocated_width())
            dh = max(1, view.dock.get_allocated_height())
            dock_rect = ((ow - dw) // 2, oh - dh - 8, dw, dh)
        else:
            self.window.hide()
        catcher = self.surface('tile-drag', Layer.Layer.OVERLAY, [
            Layer.Edge.TOP, Layer.Edge.BOTTOM, Layer.Edge.LEFT, Layer.Edge.RIGHT])
        Layer.set_monitor(catcher, view.monitor)
        Layer.set_exclusive_zone(catcher, -1)
        Layer.set_keyboard_mode(catcher, Layer.KeyboardMode.EXCLUSIVE)
        catcher.set_app_paintable(True)
        targets = [
            Gtk.TargetEntry.new('application/x-lumenstep-pin', Gtk.TargetFlags.SAME_APP, 0),
            Gtk.TargetEntry.new('application/x-lumenstep-tile-app', Gtk.TargetFlags.SAME_APP, 1),
        ]
        catcher.drag_dest_set(Gtk.DestDefaults(0), targets, Gdk.DragAction.MOVE | Gdk.DragAction.COPY)

        def _apply_shape(win):
            if source == 'dock' and dock_rect is not None:
                region = cairo.Region(cairo.RectangleInt(0, 0, ow, oh))
                dx, dy, dw, dh = dock_rect
                region.subtract(cairo.Region(cairo.RectangleInt(int(dx), int(dy), int(dw), int(dh))))
                win.input_shape_combine_region(region)
                if win.get_window() is not None:
                    win.get_window().input_shape_combine_region(region, 0, 0)

        def _motion(_w, context, x, y, timestamp):
            tp.update_drag(x, y, output_name=out_name, dock_rect=dock_rect)
            Gdk.drag_status(context, Gdk.DragAction.COPY, timestamp)
            return True

        def _leave(_w, *_):
            tp.update_drag(-1, -1, output_name=out_name, dock_rect=dock_rect)

        def _drop(_w, context, x, y, timestamp):
            self._tile_drag_committed = True
            ok = tp.commit_drag(x, y)
            Gtk.drag_finish(context, ok, False, timestamp)
            self._stop_tile_drag_catcher(cancel=False)
            return True

        def _key(_w, event):
            if event.keyval == Gdk.KEY_Escape:
                self._stop_tile_drag_catcher(cancel=True)
                return True
            return False

        catcher.connect('realize', _apply_shape)
        catcher.connect('map', _apply_shape)
        catcher.connect('drag-motion', _motion)
        catcher.connect('drag-leave', _leave)
        catcher.connect('drag-drop', _drop)
        catcher.connect('key-press-event', _key)
        self._drag_catcher = catcher
        tp.start_drag(key, output_name=out_name, source=source, dock_rect=dock_rect)
        catcher.show_all()

    def _stop_tile_drag_catcher(self, *, cancel=True):
        catcher, self._drag_catcher = self._drag_catcher, None
        if catcher is not None:
            catcher.destroy()
        if cancel:
            tp = getattr(self.desktop, 'tile_pairs', None)
            if tp is not None and not self._tile_drag_committed:
                tp.cancel_drag()
        self._tile_drag_committed = False

    def _folder_snapshot(self, key):
        path = folder_path_from_key(key)
        if not path:
            return None
        snap = scan_folder_stack(path, sort_mode=self.pins.folder_sort(path))
        self._folder_snapshots[key] = snap
        return snap

    def _sync_folder_monitors(self):
        wanted = set(self.pins.folder_paths())
        for existing in list(self._folder_monitors):
            if existing not in wanted:
                try:
                    self._folder_monitors[existing].cancel()
                except Exception:
                    pass
                del self._folder_monitors[existing]
                self._folder_snapshots.pop(folder_key(existing), None)
        for path in wanted:
            if path in self._folder_monitors:
                continue
            if not os.path.isdir(path):
                continue
            try:
                mon = Gio.File.new_for_path(path).monitor_directory(Gio.FileMonitorFlags.NONE, None)
                mon.connect('changed', self._on_folder_contents_changed, path)
                self._folder_monitors[path] = mon
            except GLib.Error:
                pass

    def _on_folder_contents_changed(self, _mon, _file, _other, _event_type, folder_path):
        key = folder_key(folder_path)
        self._folder_snapshot(key)
        if self.stack_popover is not None and self.stack_popover.folder_path == folder_path:
            self.stack_popover.refresh()
        if self.desktop.layers:
            self.desktop.layers.launcher.refresh_stack(folder_path)
        self._sync_windows(rebuild=False)

    def pin_folder(self, path, sort='recent'):
        norm = normalize_folder_path(path)
        if not norm or not os.path.isdir(norm):
            return False
        try:
            changed = self.pins.pin_folder(norm, sort=sort)
        except OSError as error:
            self.desktop.settings.error(str(error))
            return False
        if changed:
            self._sync_folder_monitors()
            self._sync_windows(rebuild=True)
        return changed

    def unpin_folder(self, path):
        norm = normalize_folder_path(path)
        if not norm:
            return False
        if self.stack_popover is not None and self.stack_popover.folder_path == norm:
            self.close_stack()
        if self.desktop.layers and getattr(self.desktop.layers.launcher, 'stack', None):
            if self.desktop.layers.launcher.stack.get('path') == norm:
                self.desktop.layers.launcher.close_stack()
        try:
            changed = self.pins.unpin_folder(norm)
        except OSError as error:
            self.desktop.settings.error(str(error))
            return False
        if changed:
            self._sync_folder_monitors()
            self._sync_windows(rebuild=True)
        return changed

    def set_folder_sort(self, path, sort):
        norm = normalize_folder_path(path)
        if not norm:
            return False
        try:
            changed = self.pins.set_folder_sort(norm, sort)
        except OSError as error:
            self.desktop.settings.error(str(error))
            return False
        if changed:
            self._folder_snapshot(folder_key(norm))
            if self.stack_popover is not None and self.stack_popover.folder_path == norm:
                self.stack_popover.refresh()
            if self.desktop.layers:
                self.desktop.layers.launcher.refresh_stack(norm)
            self._sync_windows(rebuild=False)
        return changed

    def drop_on_folder(self, folder_path, sources, *, move=False):
        created, errors = transfer_files_to_folder(sources, folder_path, move=move)
        if errors and hasattr(self.desktop, 'settings'):
            self.desktop.settings.error('; '.join(errors[:3]))
        if created:
            key = folder_key(folder_path)
            self._folder_snapshot(key)
            if self.stack_popover is not None and self.stack_popover.folder_path == normalize_folder_path(folder_path):
                self.stack_popover.refresh()
            if self.desktop.layers:
                self.desktop.layers.launcher.refresh_stack(folder_path)
            self._sync_windows(rebuild=False)
        return created, errors

    def open_folder_stack(self, key, view=None):
        path = folder_path_from_key(key)
        if not path:
            return
        self.close_menu()
        if self.stack_popover is not None and self.stack_popover.folder_path == path:
            self.close_stack()
            return
        self.close_stack()
        target_view = view or self.desktop.views.get(self.target())
        if target_view is None:
            return
        self.stack_popover = DockStackPopover(self, target_view, path)

    def close_stack(self):
        if self.stack_popover is not None:
            pop, self.stack_popover = self.stack_popover, None
            pop.close()
        if self.desktop.layers:
            self.desktop.layers.launcher.close_stack()

    def _ensure_menu_css(self):
        if not hasattr(self.desktop, 'settings'):
            return
        palette = self.desktop.settings.appearance.effective_palette()
        if self._menu_css is None:
            screen = Gdk.Screen.get_default()
            if screen is None:
                return
            self._menu_css = Gtk.CssProvider()
            Gtk.StyleContext.add_provider_for_screen(screen, self._menu_css, 824)
        self._menu_css.load_from_data(stack_css_for_palette(palette))

    def sync_appearance(self):
        self._ensure_menu_css()
        if self.stack_popover is not None:
            self.stack_popover.sync_appearance()
            self.stack_popover.refresh()
        if self.desktop.layers:
            self.desktop.layers.launcher.refresh_stack()

    def shutdown(self):
        self._stop_tile_drag_catcher(cancel=True)
        self.close_menu()
        self.close_stack()
        if self._dock_file_monitor is not None:
            try:
                self._dock_file_monitor.cancel()
            except Exception:
                pass
            self._dock_file_monitor = None
        for mon in list(self._folder_monitors.values()):
            try:
                mon.cancel()
            except Exception:
                pass
        self._folder_monitors.clear()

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
        old_handoff = getattr(self, '_handoff_by_key', {})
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
        cont = _continuity_service(self.desktop)
        new_handoff = cont.dock_handoff_map() if cont is not None else {}
        for app_key, offers in new_handoff.items():
            if not offers or app_key == SETTINGS:
                continue
            if app_key not in keys and app_key not in self._transient_order:
                self._transient_order.append(app_key)
            if app_key not in self._transient_meta:
                first = offers[0]
                self._transient_meta[app_key] = {
                    'desktop_key': app_key if app_key.endswith('.desktop') else None,
                    'app_info': self.catalog.apps.get(app_key),
                    'app_id': first.get('app_id', ''),
                    'icon_key': '',
                    'instance': '',
                    'title': first.get('app_name', ''),
                }
        self._handoff_by_key = new_handoff
        self.names.update(self._windows_by_key)
        new_running = self._windows_by_key
        if self.desktop.layers and (old_running != new_running or old_activity != new_activity or old_handoff != new_handoff):
            self.desktop.layers.panel.changed()
        if self.menu:
            self.refresh_menu()
        if self.desktop.layers:
            self.desktop.layers.launcher.refresh_menu()
        folder_keys = self._folder_keys()
        folder_sigs = tuple(self._folder_snapshot(fk).signature for fk in folder_keys)
        tp = getattr(self.desktop, 'tile_pairs', None)
        pair_entries = list(getattr(self.pins, 'pairs', ()))
        pair_sigs = tuple(
            (
                p['id'], p['name'], p['layout'], tuple(p['cuts']),
                tuple((m['app'], m['cell']) for m in p['members']),
                bool(tp and tp.live_group_for_pair(p)),
                bool(tp and (lg := tp.live_group_for_pair(p)) and lg[2]),
            )
            for p in pair_entries
        )
        handoff_sig = tuple(
            (k, tuple((o['offer_id'], o['source_name'], o.get('title', '')) for o in v))
            for k, v in sorted(new_handoff.items())
        )
        sig = (
            tuple(keys),
            pair_sigs,
            folder_sigs,
            handoff_sig,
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
            | old_handoff.keys() | new_handoff.keys()
        )
        for key in changed_keys:
            if (old_running.get(key) != new_running.get(key)
                    or old_activity.get(key) != new_activity.get(key)
                    or old_handoff.get(key) != new_handoff.get(key)):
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
            icon_surf = self.art(key, 44, self.window.get_scale_factor())
            stack.add(Gtk.Image.new_from_surface(icon_surf))
            name = Gtk.Label(label=title, ellipsize=Pango.EllipsizeMode.END)
            name.set_max_width_chars(1)
            stack.add(name)
            row.add(stack)
            row.set_tooltip_text(title)
            row.get_accessible().set_name(title)
            if key != SETTINGS:
                row.drag_source_set(Gdk.ModifierType.BUTTON1_MASK, self._tile_app_targets, Gdk.DragAction.COPY)
                row.connect('drag-data-get', lambda _w, _c, d, _i, _t, k=key: d.set(d.get_target(), 8, k.encode()))
                row.connect('drag-begin', lambda _w, ctx, k=key, surf=icon_surf: (
                    Gtk.drag_set_icon_surface(ctx, surf),
                    self._start_tile_drag_catcher(k, self.desktop.views.get(Layer.get_monitor(self.window)), source='launcher'),
                ))
                row.connect('drag-end', lambda *_: self._stop_tile_drag_catcher(cancel=True))
                row.connect('button-press-event', lambda _w, e, k=key: (
                    e.button == 3 and self._open_launcher_context(k)
                ))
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

    def _open_launcher_context(self, key):
        view = self.desktop.views.get(Layer.get_monitor(self.window)) or self.desktop.views.get(self.target())
        self.window.hide()
        if view is not None:
            self.popup(view, key, context=True)
        return True

    def key(self, _, event):
        key = event.keyval
        row = self.selected()
        ctrl = event.state & Gdk.ModifierType.CONTROL_MASK
        alt = event.state & Gdk.ModifierType.MOD1_MASK
        shift = event.state & Gdk.ModifierType.SHIFT_MASK
        if key == Gdk.KEY_Escape:
            self.window.hide()
        elif alt and key in (Gdk.KEY_Left, Gdk.KEY_Right) and row and row.key != SETTINGS:
            tp = getattr(self.desktop, 'tile_pairs', None)
            if tp is not None:
                self.window.hide()
                tp.open_app_tiled(row.key, LAYOUT_PAIR, 0 if key == Gdk.KEY_Left else 1)
                return True
            return False
        elif (key == Gdk.KEY_Menu or (key == Gdk.KEY_F10 and shift)) and row:
            return self._open_launcher_context(row.key)
        elif ctrl and key in (Gdk.KEY_Left, Gdk.KEY_Right):
            direction = 1 if key == Gdk.KEY_Right else -1
            if shift:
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
        if is_pair_key(key):
            pair = self.pins.get_pair(pair_id_from_key(key))
            return pair['name'] if pair else 'Tile Pair'
        if is_folder_key(key):
            return folder_display_name(folder_path_from_key(key) or key)
        if key in self.catalog.apps:
            return self.catalog.apps[key].get_display_name()
        meta = self._transient_meta.get(key, {})
        return self.desktop.switcher.resolver.display_name(
            meta.get('app_id', ''), meta.get('title', ''), meta.get('instance', ''))

    def art(self, key, size, scale):
        if is_pair_key(key):
            pair = self.pins.get_pair(pair_id_from_key(key))
            palette = self.desktop.settings.appearance.effective_palette()
            if pair is not None:
                group = [
                    {'app': m['app'], 'cell': cell_norm_box(pair['layout'], m['cell'], pair['cuts'])}
                    for m in pair['members']
                ]
                return group_icon(self.desktop.switcher.resolver, group, size, scale, palette=palette)
        if is_folder_key(key):
            snap = self._folder_snapshots.get(key) or self._folder_snapshot(key)
            palette = self.desktop.settings.appearance.effective_palette()
            return render_folder_stack_icon(snap, size, scale, palette)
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
        if is_pair_key(key):
            pair = self.pins.get_pair(pair_id_from_key(key))
            tp = getattr(self.desktop, 'tile_pairs', None)
            if pair is not None and tp is not None:
                live = tp.live_group_for_pair(pair)
                if live is not None:
                    return 1, bool(live[2])
            return 0, False
        windows = self._windows_by_key.get(key, ())
        return len(windows), any(w.get('focused') for w in windows)

    def name_button(self, button, key):
        if is_pair_key(key):
            pair = self.pins.get_pair(pair_id_from_key(key))
            name = pair_accessible_label(pair) if pair else 'Tile pair'
            button.set_tooltip_text(name)
            button.get_accessible().set_name(name)
            return
        if is_folder_key(key):
            snap = self._folder_snapshots.get(key) or self._folder_snapshot(key)
            name = folder_accessible_label(snap)
            button.set_tooltip_text(name)
            button.get_accessible().set_name(name)
            return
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
        handoffs = getattr(self, '_handoff_by_key', {}).get(key)
        if handoffs:
            name += f'  ·  Continue from {handoffs[0]["source_name"]}'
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

    def _launch_desktop_action(self, app, action):
        try:
            display = Gdk.Display.get_default()
            context = display.get_app_launch_context() if display is not None else None
            if context is not None:
                context.set_timestamp(Gtk.get_current_event_time())
            if hasattr(app, 'list_actions') and action.id in (app.list_actions() or ()):
                app.launch_action(action.id, context)
                return
            if action.argv:
                subprocess.Popen(list(action.argv), start_new_session=True)
        except (OSError, GLib.Error) as error:
            if hasattr(self.desktop, 'settings'):
                self.desktop.settings.error(str(error))

    def _clear_recent(self, key, app):
        self.recent.clear_for_app(key, app)
        if self.menu:
            self.refresh_menu()
        if self.desktop.layers:
            self.desktop.layers.launcher.refresh_menu()

    def _accept_handoff(self, offer_id):
        cont = _continuity_service(self.desktop)
        if cont is None:
            return
        try:
            cont.accept_handoff(offer_id, desktop=self.desktop)
        except ValueError as err:
            if hasattr(self.desktop, 'settings'):
                self.desktop.settings.error(str(err))

    def _dismiss_handoff(self, offer_id):
        cont = _continuity_service(self.desktop)
        if cont is not None:
            cont.dismiss_handoff(offer_id)

    def _handoff_menu_entries(self, key):
        offers = getattr(self, '_handoff_by_key', {}).get(key) or ()
        entries = []
        for offer in offers:
            oid = offer['offer_id']
            src = offer['source_name']
            title = offer.get('title', '')
            label = f'Continue from {src} · {title}' if title else f'Continue from {src}'
            entries.append((f'handoff:{oid}', label, lambda o=oid: self._accept_handoff(o)))
            entries.append((f'handoff-dismiss:{oid}', 'Dismiss Handoff', lambda o=oid: self._dismiss_handoff(o)))
        return entries

    def menu_items(self, key, context=True, overflow=()):
        if key == MORE:
            choices = []
            for hidden in overflow:
                if is_pair_key(hidden):
                    pid = pair_id_from_key(hidden)
                    choices.append((hidden, self.title(hidden),
                                    lambda p=pid: self.desktop.tile_pairs.activate_pair(p)))
                    continue
                if is_folder_key(hidden):
                    choices.append((hidden, self.title(hidden), lambda k=hidden: self.open_folder_stack(k)))
                    continue
                ho_entries = self._handoff_menu_entries(hidden)
                if ho_entries:
                    choices.extend(ho_entries)
                rows = self.window_items(hidden)
                if rows:
                    choices.extend((identity, self.title(hidden) + '   ' + label, action)
                                   for identity, label, action in rows)
                elif hidden in self._pinned_keys():
                    choices.append((hidden, self.title(hidden), lambda k=hidden: self.activate_app(k)))
            return choices
        if is_pair_key(key):
            pid = pair_id_from_key(key)
            pair = self.pins.get_pair(pid)
            tp = getattr(self.desktop, 'tile_pairs', None)
            if not pair or tp is None:
                return []
            all_pairs = list(getattr(self.pins, 'pairs', ()))
            ids = [p['id'] for p in all_pairs]
            idx = ids.index(pid) if pid in ids else -1
            items = [
                ('pair-open', f'Open {pair["name"]}', lambda p=pid: tp.activate_pair(p)),
                ('pair-rename', 'Rename Tile Pair…', lambda p=pid: tp.prompt_rename_pair(p)),
            ]
            if idx > 0:
                prev_id = ids[idx - 1]
                items.append(('pair-move-left', 'Move Left', lambda a=pid, b=prev_id: tp.reorder_pair(a, b)))
            if 0 <= idx < len(ids) - 1:
                next_id = ids[idx + 1]
                items.append(('pair-move-right', 'Move Right', lambda a=pid, b=next_id: tp.reorder_pair(a, b)))
            items.append(('pair-remove', 'Remove Tile Pair from Dock', lambda p=pid: tp.unpin_pair(p)))
            return items
        if is_folder_key(key):
            path = folder_path_from_key(key)
            if not path:
                return []
            sort_mode = self.pins.folder_sort(path)
            return [
                ('stack-open', 'Open in Files', lambda p=path: open_folder_in_files(self.desktop, p)),
                ('stack-sort-recent', ('✓   ' if sort_mode == 'recent' else '    ') + 'Sort by Recent',
                 lambda p=path: self.set_folder_sort(p, 'recent')),
                ('stack-sort-name', ('✓   ' if sort_mode == 'name' else '    ') + 'Sort by Name',
                 lambda p=path: self.set_folder_sort(p, 'name')),
                ('stack-remove', 'Remove from Dock', lambda p=path: self.unpin_folder(p)),
            ]
        choices = self._handoff_menu_entries(key)
        choices.extend(self.window_items(key))
        if not context:
            return choices
        app = self.catalog.apps.get(key)
        windows = self._windows_by_key.get(key, ())
        activity = getattr(self, '_activity_by_key', {}).get(key)
        act = _activities_controller(self.desktop)
        if not windows and activity and act is not None:
            choices.append(('show-activity', 'Show Activity', lambda k=key: act.show_app(k)))
        if key != SETTINGS and app:
            seen_labels = {label.strip().casefold() for _, label, _ in choices}
            if not windows:
                choices.append(('open', 'Open', lambda: self.launch(key)))
                seen_labels.add('open')
            if hasattr(self.catalog, 'desktop_actions'):
                quick_actions = self.catalog.desktop_actions(key)
            else:
                quick_actions = parse_desktop_actions(app)
            for dact in quick_actions:
                norm_label = dact.name.strip().casefold()
                if norm_label in seen_labels:
                    continue
                seen_labels.add(norm_label)
                choices.append((f'action:{dact.id}', dact.name,
                                lambda a=app, act_obj=dact: self._launch_desktop_action(a, act_obj)))
            recents = self.recent.recent_for_app(key, app, limit=MAX_RECENT_FILES)
            for rf in recents:
                choices.append((f'recent:{rf.path}', rf.label,
                                lambda p=rf.path: open_item_default(self.desktop, p)))
            if recents:
                choices.append(('recent-clear', 'Clear Recent',
                                lambda k=key, a=app: self._clear_recent(k, a)))
        tp = getattr(self.desktop, 'tile_pairs', None)
        if key != SETTINGS and tp is not None and (app or windows):
            partner = tp.active_half_partner(exclude_key=key)
            if partner is not None:
                choices.append((
                    'tile-pair-beside',
                    f'Pair Beside Active Window ({partner["app_name"]})',
                    lambda k=key, p=partner: tp.pair_beside_active(k, p),
                ))
            choices.append(('tile-left', 'Open Tiled · Left Half',
                            lambda k=key: tp.open_app_tiled(k, LAYOUT_PAIR, 0)))
            choices.append(('tile-right', 'Open Tiled · Right Half',
                            lambda k=key: tp.open_app_tiled(k, LAYOUT_PAIR, 1)))
            pin_cand = tp.pin_candidate_for_app(key)
            if pin_cand is not None:
                gid, pair_name, _ = pin_cand
                choices.append((
                    'tile-pin-pair',
                    f'Pin Tile Pair to Dock: {pair_name}',
                    lambda g=gid: tp.pin_live_group(g),
                ))
        if key != SETTINGS and app:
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
        selected = rows.get_selected_row()
        selected_id = getattr(selected, 'identity', None) if selected is not None else None
        for child in rows.get_children():
            child.destroy()

        def _group_of(ident):
            if ident.startswith('handoff:') or ident.startswith('handoff-dismiss:'):
                return 'handoff'
            if ident.startswith('window:'):
                return 'window'
            if ident.startswith('action:'):
                return 'action'
            if ident.startswith('recent:') or ident == 'recent-clear':
                return 'recent'
            if ident.startswith('tile-'):
                return 'tile'
            if ident.startswith('pair-'):
                return 'pair'
            if ident.startswith('stack-'):
                return 'stack'
            return 'app'

        prev_group = None
        first_selectable = None
        restore_row = None
        height_px = 18
        for identity, title, action in choices:
            grp = _group_of(identity)
            if prev_group is not None and grp != prev_group:
                sep_row = Gtk.ListBoxRow()
                sep_row.set_selectable(False)
                sep_row.set_activatable(False)
                sep_row.set_can_focus(False)
                sep_row.get_style_context().add_class('dock-menu-sep')
                sep_row.identity = None
                sep = Gtk.Separator(orientation=Gtk.Orientation.HORIZONTAL)
                sep_row.add(sep)
                rows.add(sep_row)
                height_px += 11
            if grp == 'handoff' and prev_group != 'handoff':
                hdr = Gtk.ListBoxRow()
                hdr.set_selectable(False)
                hdr.set_activatable(False)
                hdr.set_can_focus(False)
                hdr.get_style_context().add_class('dock-menu-hdr')
                hdr.identity = None
                hdr_lbl = Gtk.Label(label='Continuity', xalign=0)
                hdr.add(hdr_lbl)
                rows.add(hdr)
                height_px += 24
            if grp == 'recent' and prev_group != 'recent':
                hdr = Gtk.ListBoxRow()
                hdr.set_selectable(False)
                hdr.set_activatable(False)
                hdr.set_can_focus(False)
                hdr.get_style_context().add_class('dock-menu-hdr')
                hdr.identity = None
                hdr_lbl = Gtk.Label(label='Recent Files', xalign=0)
                hdr.add(hdr_lbl)
                rows.add(hdr)
                height_px += 24
            if grp == 'tile' and prev_group != 'tile':
                hdr = Gtk.ListBoxRow()
                hdr.set_selectable(False)
                hdr.set_activatable(False)
                hdr.set_can_focus(False)
                hdr.get_style_context().add_class('dock-menu-hdr')
                hdr.identity = None
                hdr_lbl = Gtk.Label(label='Tile Window', xalign=0)
                hdr.add(hdr_lbl)
                rows.add(hdr)
                height_px += 24
            item = Gtk.ListBoxRow()
            item.identity = identity
            item.action = action
            item.get_style_context().add_class('dock-menu-item')
            if identity.startswith('handoff:'):
                hbox = Gtk.Box(spacing=8)
                pal = self.desktop.settings.appearance.effective_palette() if hasattr(self.desktop, 'settings') else {}
                acc_rgb = tuple(c / 255.0 for c in pal.get('accent_outline', (66, 99, 235)))
                glyph = Gtk.DrawingArea()
                glyph.set_size_request(16, 16)
                glyph.set_valign(Gtk.Align.CENTER)
                def _draw_ho_glyph(_w, ctx, _row=item, _acc=acc_rgb):
                    sel = _row.is_selected() or bool(_row.get_state_flags() & Gtk.StateFlags.SELECTED)
                    rgba = (1.0, 1.0, 1.0, 1.0) if sel else (*_acc, 1.0)
                    _draw_phone_glyph(ctx, 8, 8, 13.0, rgba)
                    return False
                glyph.connect('draw', _draw_ho_glyph)
                hbox.pack_start(glyph, False, False, 0)
                label = Gtk.Label(label=title, xalign=0, ellipsize=Pango.EllipsizeMode.MIDDLE)
                hbox.pack_start(label, True, True, 0)
                item.add(hbox)
            elif identity.startswith('recent:'):
                hbox = Gtk.Box(spacing=8)
                kind = classify_file(identity[len('recent:'):])
                pal = self.desktop.settings.appearance.effective_palette() if hasattr(self.desktop, 'settings') else {}
                muted_rgb = tuple(c / 255.0 for c in pal.get('fg_secondary', (89, 103, 130)))
                glyph = Gtk.DrawingArea()
                glyph.set_size_request(16, 16)
                glyph.set_valign(Gtk.Align.CENTER)
                glyph.connect('draw', lambda _w, ctx, k=kind, col=muted_rgb: (draw_kind_glyph(ctx, k, 0, 0, 16, col), False)[1])
                hbox.pack_start(glyph, False, False, 0)
                label = Gtk.Label(label=title, xalign=0, ellipsize=Pango.EllipsizeMode.MIDDLE)
                hbox.pack_start(label, True, True, 0)
                item.add(hbox)
            else:
                label = Gtk.Label(label=title, xalign=0, ellipsize=Pango.EllipsizeMode.MIDDLE)
                item.add(label)
            item.get_accessible().set_name(title)
            rows.add(item)
            height_px += 35
            if first_selectable is None:
                first_selectable = item
            if selected_id and identity == selected_id:
                restore_row = item
            prev_group = grp

        menu.card.set_size_request(menu.width, min(menu.limit, height_px))
        menu.show_all()
        target_row = restore_row or first_selectable
        if target_row is not None:
            rows.select_row(target_row)
            target_row.grab_focus()

    def popup(self, view, key, context=True):
        self.close_stack()
        self.close_menu()
        self._ensure_menu_css()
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
            action = getattr(row, 'action', None)
            if action is None:
                return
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
            self.close_stack()
            self.toggle(target=view.monitor)
        elif context or key == MORE:
            self.popup(view, key)
        elif is_pair_key(key):
            self.close_stack()
            tp = getattr(self.desktop, 'tile_pairs', None)
            if tp is not None:
                tp.activate_pair(pair_id_from_key(key))
        elif is_folder_key(key):
            self.open_folder_stack(key, view)
        else:
            self.close_stack()
            self.activate_app(key, view)
        return True

    def draw_icon(self, area, ctx, key, size):
        w, h = area.get_allocated_width(), area.get_allocated_height()
        if key in (GRID, MORE, SETTINGS):
            size -= 8
        image = self.art(key, size, area.get_scale_factor())
        ctx.set_source_surface(image, (w-size)/2, (h-size)/2)
        ctx.paint()
        if is_folder_key(key):
            return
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
        if getattr(self, '_handoff_by_key', {}).get(key):
            surface_bg = palette.get('card_bg', palette.get('dock_fill', (255, 255, 255))[:3])
            draw_handoff_badge(
                ctx, w, h, size,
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
        trailing = [*self._transient_order, *self._pair_keys(), *self._folder_keys()]
        keys, transient, view.overflow = dock_layout(view.monitor.get_geometry().width, size,
                                                    self._pinned_keys(), trailing)
        uri_targets = [Gtk.TargetEntry.new('text/uri-list', Gtk.TargetFlags(0), 0)]

        def _extract_paths(data):
            paths = []
            for uri in (data.get_uris() or ()):
                norm = normalize_folder_path(uri)
                if norm:
                    paths.append(norm)
            return paths

        def _bind_folder_drop(button, dest_key):
            dest_path = folder_path_from_key(dest_key)
            if not dest_path:
                return
            button.drag_dest_set(Gtk.DestDefaults.ALL, uri_targets, Gdk.DragAction.COPY | Gdk.DragAction.MOVE)
            button.connect('drag-motion', lambda w, *_: (w.get_style_context().add_class('drop-slot'), True)[1])
            button.connect('drag-leave', lambda w, *_: w.get_style_context().remove_class('drop-slot'))

            def _received(w, context, _x, _y, data, _info, _ts):
                w.get_style_context().remove_class('drop-slot')
                paths = _extract_paths(data)
                move = bool(context.get_selected_action() == Gdk.DragAction.MOVE)
                if paths:
                    self.drop_on_folder(dest_path, paths, move=move)

            button.connect('drag-data-received', _received)

        def _bind_pin_zone_drop(widget):
            widget.drag_dest_set(Gtk.DestDefaults.ALL, uri_targets, Gdk.DragAction.COPY | Gdk.DragAction.MOVE)
            widget.connect('drag-motion', lambda w, *_: (w.get_style_context().add_class('drop-slot'), True)[1])
            widget.connect('drag-leave', lambda w, *_: w.get_style_context().remove_class('drop-slot'))

            def _received(w, _context, _x, _y, data, _info, _ts):
                w.get_style_context().remove_class('drop-slot')
                for path in _extract_paths(data):
                    if os.path.isdir(path):
                        self.pin_folder(path)

            widget.connect('drag-data-received', _received)

        def add(key, parent=dock):
            button = Gtk.Button()
            self.name_button(button, key)
            area = Gtk.DrawingArea()
            area.set_size_request(size+16, size+16)
            area.connect('draw', self.draw_icon, key, size)
            button.add(area)
            button.connect('clicked', lambda _: self.invoke(view, key))
            button.connect('button-press-event', lambda _, e: e.button == 3 and self.invoke(view, key, True))
            if is_folder_key(key):
                _bind_folder_drop(button, key)
            parent.add(button)
            view.buttons[key] = area
            return button

        add(GRID)
        if keys:
            pins = PinnedApps(
                keys, self.change, 0,
                on_drag_begin=lambda k, v=view: self._start_tile_drag_catcher(k, v, source='dock'),
                on_drag_end=lambda _k: self._stop_tile_drag_catcher(cancel=True),
            )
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
            _bind_pin_zone_drop(sep)
            dock.add(sep)
            for key in transient:
                btn = add(key)
                if not is_pair_key(key) and not is_folder_key(key):
                    btn.drag_source_set(Gdk.ModifierType.BUTTON1_MASK, self._tile_app_targets, Gdk.DragAction.COPY)
                    btn.connect('drag-data-get', lambda _w, _c, d, _i, _t, k=key: d.set(d.get_target(), 8, k.encode()))
                    btn.connect('drag-begin', lambda _w, _c, k=key, v=view: self._start_tile_drag_catcher(k, v, source='dock'))
                    btn.connect('drag-end', lambda *_: self._stop_tile_drag_catcher(cancel=True))
        if view.overflow:
            add(MORE)
        settings_btn = add(SETTINGS)
        _bind_pin_zone_drop(settings_btn)
        view.dock.show_all()
        view.dock.resize(1, 1)
        if Layer.get_keyboard_mode(view.dock) == Layer.KeyboardMode.EXCLUSIVE:
            view.buttons.get(focused, view.buttons[GRID]).get_parent().grab_focus()
