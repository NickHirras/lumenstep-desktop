# SPDX-License-Identifier: GPL-2.0-or-later
"""Search, browse and pin applications in the installed session."""
import math
from pathlib import Path
import time
import subprocess

import cairo
from gi.repository import Gtk, Gdk, Gio, GLib, GtkLayerShell as Layer, Pango
from catalog import Catalog, Pins

SETTINGS = 'org.lumenstep.settings.desktop'

STYLE = b"""
#finder {background:rgba(9,19,43,.36);}
#library {background:#f5f8ff; border:1px solid white; border-radius:20px; padding:18px;}
#library row image {color:#285997;}
#library label {color:#202c46; font:14px Inter;}
#library #hint {color:#566786; font-size:12px;}
#library entry {font:18px Inter; padding:8px; border-radius:12px;}
#library list {background:transparent;}
#library row {padding:7px; border-radius:10px;}
#library row:hover {background:#e9eef9;}
#library row:selected {background:#d6e6ff;}
#library .pin {border:none; box-shadow:none; background:transparent; border-radius:8px;}
#library .pin:hover {background:white;}
#library .pin label {color:#1357b5; font-size:12px;}
#library.dark {background:#1d2638; border-color:#40516b;}
#library.dark row image {color:#a8ccff;}
#library.dark label {color:#edf3ff;}
#library.dark #hint {color:#b5c4db;}
#library.dark entry, #library.dark combobox button, #library.dark .reset {
    background:#293449; color:#edf3ff; border-color:#455772; text-shadow:none;}
#library.dark entry image, #library.dark entry placeholder {color:#b5c4db;}
#library.dark entry:focus {border-color:#89b7ff;}
#library.dark row:hover, #library.dark .pin:hover {background:#303e56;}
#library.dark row:selected {background:#314b74;}
#library.dark .pin label {color:#b2d3ff;}
#library scrolledwindow, #library viewport {background:transparent;}
#dock button.drop-slot {background:rgba(255,255,255,.19); box-shadow:inset 0 0 0 1px rgba(255,255,255,.42);}
#dock .dock-sep {background:rgba(255,255,255,.34); min-width:1px; margin:0 5px;}
"""


def image(icon, size):
    widget = Gtk.Image.new_from_gicon(icon or Gio.ThemedIcon.new('application-x-executable'),
                                     Gtk.IconSize.DIALOG)
    widget.set_pixel_size(size)
    return widget


def pick_window_to_focus(windows):
    """Choose the best window to activate when clicking an app's dock icon."""
    if not windows:
        return None
    if len(windows) == 1:
        return windows[0]
    for i, win in enumerate(windows):
        if win.get('focused'):
            return windows[(i + 1) % len(windows)]
    for win in windows:
        if not win.get('minimized'):
            return win
    return windows[0]


def group_running_windows(windows, resolver, pinned_keys, prev_order=(), *, skip_keys=()):
    """Group live compositor windows by desktop entry or app ID with stable transient ordering."""
    pinned_set = set(pinned_keys)
    skip_set = set(skip_keys)
    windows_by_key = {}
    meta_by_key = {}
    seen_order = []

    for win in windows:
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


def _draw_running_dot(ctx, width, height):
    cx = width / 2.0
    cy = height - 3.0
    ctx.new_sub_path()
    ctx.set_source_rgba(0, 0, 0, 0.28)
    ctx.arc(cx, cy, 3.0, 0, 6.29)
    ctx.fill()
    ctx.new_sub_path()
    ctx.set_source_rgb(1, 1, 1)
    ctx.arc(cx, cy, 2.4, 0, 6.29)
    ctx.fill()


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
        # Use the button's actual artwork (including the running dot) at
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
        if self.get_settings().get_property('gtk-enable-animations'):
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
    def __init__(self, desktop, surface, out, defaults, native):
        self.desktop = desktop
        self.native = native
        self.catalog = Catalog()
        self.pins = Pins(k for k in defaults if k in self.catalog.apps)
        self._live_windows = []
        self._windows_by_key = {}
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
        self.rows = Gtk.ListBox()
        empty = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=12,
                        halign=Gtk.Align.CENTER, valign=Gtk.Align.CENTER)
        empty.add(Gtk.Label(label='No matching apps'))
        reset = Gtk.Button(label='Show all apps')
        reset.get_style_context().add_class('reset')
        reset.connect('clicked', self.reset_search)
        empty.add(reset)
        empty.show_all()
        self.rows.set_placeholder(empty)
        self.rows.connect('row-activated', lambda _, row: self.launch(row.key))
        self.scroll.add(self.rows)
        self.hint = Gtk.Label()
        self.hint.set_name('hint')
        self.box.add(self.hint)
        self.request = out / 'show-apps'
        self.monitor = Gio.File.new_for_path(str(self.request)).monitor_file(Gio.FileMonitorFlags.NONE, None)
        self.monitor.connect('changed', self.requested)
        self.settings_request = out / 'show-settings'
        self.settings_monitor = Gio.File.new_for_path(str(self.settings_request)).monitor_file(
            Gio.FileMonitorFlags.NONE, None)
        self.settings_monitor.connect('changed', self.open_settings)
        self.changes = Gio.AppInfoMonitor.get()
        self.changes.connect('changed', self.refresh)
        self.catalog.tree.connect('changed', self.refresh)
        if getattr(self.desktop, 'switcher', None) is not None:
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
        self.catalog.tree.connect('changed', self.refresh)
        if getattr(self.desktop, 'switcher', None) is not None:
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
        resolver = getattr(getattr(self.desktop, 'switcher', None), 'resolver', None)
        keys = self._pinned_keys()
        if resolver is not None:
            old_running = set(self._windows_by_key)
            self._windows_by_key, self._transient_order, self._transient_meta = group_running_windows(
                self._live_windows, resolver, keys, self._transient_order, skip_keys=(SETTINGS,)
            )
            new_running = set(self._windows_by_key)
        else:
            old_running = set()
            new_running = set()
            self._windows_by_key = {}
            self._transient_order = []
            self._transient_meta = {}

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

        changed = old_running ^ new_running
        for key in changed:
            self.desktop.redraw_app(key)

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

    def toggle(self, *_, target=None):
        if self.desktop.layers:
            return self.desktop.layers.launcher.toggle()
        if self.window.get_visible():
            self.window.hide()
            return
        style = self.box.get_style_context()
        if self.desktop.settings.appearance.effective_scheme() == 'dark':
            style.add_class('dark')
        else:
            style.remove_class('dark')
        if target is None:
            target = next(iter(self.desktop.views), None)
        if target is None:
            return
        Layer.set_monitor(self.window, target)
        monitor = target.get_geometry()
        self.scroll.set_size_request(min(540, monitor.width - 80), min(390, monitor.height - 210))
        self.search.set_text('')
        self.filters()
        self.window.show_all()
        self.search.grab_focus()

    def render(self, *_):
        if self.categories.get_active() < 0:
            return
        for row in self.rows.get_children():
            row.destroy()
        group = self.categories.get_active_text() if self.categories.get_active() else None
        for key in self.catalog.search(self.search.get_text(), group):
            app = self.catalog.apps[key]
            row = Gtk.ListBoxRow()
            row.key = key
            line = Gtk.Box(spacing=12)
            line.add(image(app.get_icon(), 34))
            name = Gtk.Label(label=app.get_display_name(), xalign=0)
            name.set_ellipsize(Pango.EllipsizeMode.END)
            name.set_tooltip_text(app.get_description() or key)
            line.pack_start(name, True, True, 0)
            if key == SETTINGS:
                line.add(Gtk.Label(label='On Dock'))
            else:
                pin = Gtk.Button(label=self.pin_label(key))
                row.pin = pin
                pin.get_style_context().add_class('pin')
                pin.connect('clicked', lambda button, k=key: self.change(k, button=button))
                line.add(pin)
            row.add(line)
            self.rows.add(row)
        self.rows.show_all()
        self.select(0)
        self.hint.set_text('↑ ↓  Select     Enter  Open     Ctrl + P  Pin / unpin     Esc  Close'
                           if self.rows.get_selected_row() else 'Try a different search or category     Esc  Close')
        self.scroll.get_vadjustment().set_value(0)

    def select(self, index):
        row = self.rows.get_row_at_index(index)
        if row:
            self.rows.select_row(row)
            rect = row.get_allocation()
            self.scroll.get_vadjustment().clamp_page(rect.y, rect.y + rect.height)

    def key(self, _, event):
        key = event.keyval
        row = self.rows.get_selected_row()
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
        elif row and row.key != SETTINGS and ctrl and key == Gdk.KEY_p:
            self.change(row.key, button=row.pin)
        elif self.search.has_focus() and row and key in (Gdk.KEY_Up, Gdk.KEY_Down):
            self.select(row.get_index() + (1 if key == Gdk.KEY_Down else -1))
        elif self.search.has_focus() and row and key in (Gdk.KEY_Return, Gdk.KEY_KP_Enter):
            self.launch(row.key)
        else:
            return False
        return True

    def builtin(self, key):
        # A user's higher-priority desktop file must always run its own Exec.
        if key in self.native and self.catalog.apps[key].get_filename() == str(
                Path('/usr/share/applications') / key):
            return self.native[key]

    def launch(self, key, *, new_window: bool = False):
        app = self.catalog.apps.get(key)
        if app is None:
            return
        self.window.hide()
        try:
            if key in self.catalog.native:
                return subprocess.Popen(['/usr/bin/lumen-gnustep', self.catalog.native[key]])
            name = self.builtin(key)
            if name and not new_window:
                return self.desktop.open(name)
            context = Gdk.Display.get_default().get_app_launch_context()
            context.set_timestamp(Gtk.get_current_event_time())
            app.launch([], context)
        except (OSError, GLib.Error) as error:
            self.desktop.settings.error(str(error))

    def activate_app(self, group_key):
        windows = self._windows_by_key.get(group_key)
        if windows:
            target = pick_window_to_focus(windows)
            if target is not None:
                self.desktop.focus_window(target)
                return
        if group_key == SETTINGS:
            self.desktop.settings.show()
        elif group_key in self.catalog.apps:
            self.launch(group_key)

    def pin_label(self, key):
        return 'Remove from Dock' if key in self.pins.order else 'Pin to Dock'

    def change(self, key, target=None, button=None):
        try:
            self.pins.change(key, target)
        except OSError as error:
            self.desktop.settings.error(str(error))
            return False
        if button:
            button.set_label(self.pin_label(key))
        # Also called directly as a one-shot GLib idle callback. Returning
        # True would toggle the pin again on every main loop iteration.
        GLib.idle_add(self._sync_windows_idle)

    def _sync_windows_idle(self):
        self._sync_windows(rebuild=True)
        return False

    def _window_menu_items(self, windows):
        items = []
        if len(windows) > 1:
            for win in windows[:8]:
                label = (win.get('title') or win.get('app_id') or 'Window').strip()
                if len(label) > 36:
                    label = label[:35].rstrip() + '…'
                if win.get('minimized'):
                    label += ' (Minimized)'
                items.append((label, lambda w=win: self.desktop.focus_window(w)))
        elif len(windows) == 1:
            win = windows[0]
            items.append(('Show' if win.get('minimized') else 'Focus',
                          lambda w=win: self.desktop.focus_window(w)))
        return items

    def menu_items(self, key):
        windows = list(self._windows_by_key.get(key) or ())
        choices = self._window_menu_items(windows)
        if key != SETTINGS and key in self.catalog.apps:
            choices.append(('New Window' if windows else 'Open',
                            lambda: self.launch(key, new_window=bool(windows))))
            choices.append((self.pin_label(key), lambda: self.change(key)))
        if windows:
            close_label = 'Close All' if len(windows) > 1 else 'Close'
            choices.append((close_label, lambda: [self.desktop.close_window(w) for w in windows]))
        return choices

    def context(self, button, event, key):
        if event.button == 3 and (choices := self.menu_items(key)):
            self.desktop.show_menu(button, choices)
            return True
        return False

    def _is_running(self, group_key, builtin_name=None):
        if self._windows_by_key.get(group_key):
            return True
        return bool(builtin_name and builtin_name in self.desktop.apps)

    def running(self, widget, ctx, group_key, builtin_name=None):
        if self._is_running(group_key, builtin_name):
            _draw_running_dot(ctx, widget.get_allocated_width(), widget.get_allocated_height())

    def _draw_fallback_icon(self, area, ctx, group_key, size):
        meta = self._transient_meta.get(group_key) or {}
        resolver = getattr(getattr(self.desktop, 'switcher', None), 'resolver', None)
        if resolver is not None:
            app_id = meta.get('app_id', '')
            instance = meta.get('instance', '')
            title = meta.get('title', '')
            name = resolver.display_name(app_id, title, instance)
            scale = area.get_scale_factor() or 1
            surf = resolver.icon_surface(app_id, name, size, scale, instance)
            w = area.get_allocated_width()
            h = area.get_allocated_height()
            x = (w - size) / 2.0
            y = (h - size) / 2.0
            ctx.set_source_surface(surf, x, y)
            ctx.paint()
        if self._is_running(group_key):
            _draw_running_dot(ctx, area.get_allocated_width(), area.get_allocated_height())

    def dock(self):
        for view in self.desktop.views.values():
            self.build_dock(view)

    def build_dock(self, view):
        if self.desktop.layers:
            return self.desktop.layers.dock()
        dock = view.dock.get_child()
        drift = {}
        for button in dock.get_children():
            if isinstance(button, PinnedApps):
                drift = button.drift.copy()
            button.destroy()
        view.buttons.clear()
        keys = self._pinned_keys()
        transient = [k for k in self._transient_order if k in self._transient_meta and k not in keys and k != SETTINGS]
        total_slots = max(1, len(keys) + len(transient) + 2)
        sep_px = 12 if transient else 0
        width = view.monitor.get_geometry().width
        size = min(self.desktop.preferences.size, max(16, (width - 40 - sep_px) // total_slots - 14))

        def add(title, icon, action, parent=dock):
            button = Gtk.Button()
            button.set_tooltip_text(title)
            button.get_accessible().set_name(title)
            widget = image(icon, size)
            widget.set_size_request(size, size + 16)
            widget.set_valign(Gtk.Align.FILL)
            button.add(widget)
            button.connect('clicked', action)
            parent.add(button)
            return button

        add('All Apps  ·  Super', Gio.ThemedIcon.new('view-app-grid-symbolic'),
            lambda _: self.toggle(target=view.monitor))
        if keys:
            pins = PinnedApps(keys, self.change, dock.get_spacing())
            dock.add(pins)
            pins.drift = drift
            pins.animate()
        for key in keys:
            app = self.catalog.apps[key]
            icon = app.get_icon()
            button = add(app.get_display_name(), icon, lambda _, k=key: self.activate_app(k), pins)
            name = self.builtin(key)
            child = button.get_child()
            if name:
                view.buttons[name] = child
            view.buttons[key] = child
            child.connect_after('draw', self.running, key, name)
            button.connect('button-press-event', self.context, key)
            pins.bind_pin(button, key)

        if transient:
            sep = Gtk.Box()
            sep.get_style_context().add_class('dock-sep')
            sep.set_valign(Gtk.Align.CENTER)
            sep.set_size_request(1, max(12, size - 6))
            dock.add(sep)
            resolver = getattr(getattr(self.desktop, 'switcher', None), 'resolver', None)
            for group_key in transient:
                meta = self._transient_meta[group_key]
                app_info = meta.get('app_info')
                gicon = app_info.get_icon() if app_info is not None else None
                if app_info is not None and app_info.get_display_name():
                    title = app_info.get_display_name()
                elif resolver is not None:
                    title = resolver.display_name(meta.get('app_id', ''), meta.get('title', ''), meta.get('instance', ''))
                else:
                    title = meta.get('title') or meta.get('app_id') or 'App'
                if gicon is not None:
                    button = add(title, gicon, lambda _, k=group_key: self.activate_app(k))
                    child = button.get_child()
                    child.connect_after('draw', self.running, group_key, None)
                else:
                    button = Gtk.Button()
                    button.set_tooltip_text(title)
                    button.get_accessible().set_name(title)
                    area = Gtk.DrawingArea()
                    area.set_size_request(size, size + 16)
                    area.connect('draw', self._draw_fallback_icon, group_key, size)
                    button.add(area)
                    button.connect('clicked', lambda _, k=group_key: self.activate_app(k))
                    dock.add(button)
                    child = area
                view.buttons[group_key] = child
                button.connect('button-press-event', self.context, group_key)

        settings_btn = add('System Settings', Gio.ThemedIcon.new('preferences-system-symbolic'),
                           lambda _: self.desktop.settings.show())
        settings_child = settings_btn.get_child()
        view.buttons[SETTINGS] = settings_child
        settings_child.connect_after('draw', self.running, SETTINGS, None)
        settings_btn.connect('button-press-event', self.context, SETTINGS)
        view.dock.show_all()
        view.dock.resize(1, 1)
