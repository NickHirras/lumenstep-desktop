# SPDX-License-Identifier: GPL-2.0-or-later
"""App catalog, Dock model, window choices and launcher commands."""
import math
import os
from collections import Counter
from pathlib import Path
import subprocess
import sys
import threading

import cairo
from gi.repository import Gtk, Gdk, Gio, GLib
from appearance import DEFAULT_FONT_FAMILY
from arrangements import group_icon
from catalog import Catalog, Pins
from open_claims import Claims
from tile_pairs import (
    LAYOUT_PAIR,
    cell_norm_box,
    is_pair_key,
    pair_id_from_key,
    pair_key,
)
from dock_stacks import (
    MAX_RECENT_FILES,
    RecentFilesStore,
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
    transfer_files_to_folder,
)
from desktop_trash import (
    confirm_and_empty_trash,
    empty_trash_now,
    move_paths_to_trash,
    open_trash_in_files,
    render_trash_icon,
    trash_accessible_label,
    trash_dir,
    trash_item_count,
)

GRID = ':apps'
MORE = ':more'
TRASH = ':trash'
SETTINGS = 'org.lumenstep.settings.desktop'


def default_pins(dock, package, browser=None):
    """The dock as it starts out, before anyone rearranges it.

    While LumenStep runs from the USB drive the installer comes first. The app
    that opens web links sits beside Files, whichever browser that is.
    """
    keys = [f'org.lumenstep.{package(name)}.desktop' for name in dock]
    installer = 'org.lumenstep.installer.desktop'
    if installer in keys:
        keys.remove(installer)
        keys.insert(0, installer)
    if browser and browser not in keys:
        files = 'org.lumenstep.files.desktop'
        keys.insert(keys.index(files) + 1 if files in keys else len(keys), browser)
    return keys


def animations():
    return (os.getenv('LUMEN_REDUCED_MOTION', '').lower() not in ('yes', 'true', '1')
            and Gtk.Settings.get_default().get_property('gtk-enable-animations'))


def dock_layout(width, size, pins, transient, *, fixed_slots=2):
    """Keep fixed targets and a full-sized overflow slot on compact outputs."""
    keys = pins + transient
    available = max(fixed_slots + 1, (width - 24 - (12 if transient else 0)) // (size + 16))
    shown = len(keys) if len(keys) + fixed_slots <= available else max(0, available - fixed_slots - 1)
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
        ctx.select_font_face(DEFAULT_FONT_FAMILY, cairo.FONT_SLANT_NORMAL, cairo.FONT_WEIGHT_BOLD)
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


class Launcher:
    def __init__(self, desktop, out, defaults, native, programs=None):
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
        self._folder_monitors = {}
        self._folder_snapshots = {}
        self._dock_file_monitor = None
        self._trash_monitor = None
        self._trash_count = trash_item_count()
        self.names = WindowNames()
        desktop.global_menu.window_items = self.app_windows
        self._live_windows = []
        self._windows_by_key = {}
        self._activity_by_key = {}
        self._handoff_by_key = {}
        self._transient_order = []
        self._transient_meta = {}
        self._dock_signature = None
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
            # An app installed or removed changes which kinds of file no app opens.
            self.claims = Claims()
            self.changes.connect('changed', self.claims.refresh)
            self.claims.refresh()
            if self.catalog.tree is not None:
                self.catalog.tree.connect('changed', self.refresh)
        self._setup_dock_watch()
        self._setup_trash_watch()
        self._sync_folder_monitors()
        self.desktop.switcher.add_windows_listener(self.update_windows)

    def _setup_trash_watch(self):
        tdir = trash_dir()
        try:
            mon = Gio.File.new_for_path(str(tdir)).monitor_directory(Gio.FileMonitorFlags.NONE, None)
            mon.connect('changed', self._on_trash_changed)
            self._trash_monitor = mon
        except GLib.Error:
            self._trash_monitor = None

    def _on_trash_changed(self, *_):
        self.refresh_trash()

    def refresh_trash(self):
        count = trash_item_count()
        if count != self._trash_count:
            self._trash_count = count
            self._sync_windows(rebuild=True)

    def _file_job(self, work, done):
        """Handle files away from the main loop. A film dropped on a folder takes minutes to copy."""
        def finished(result, errors):
            if errors and hasattr(self.desktop, 'settings'):
                self.desktop.settings.error('; '.join(errors[:3]))
            if result:
                done()

        def run():
            try:
                result, errors = work()
            except Exception as exc:
                print('A file job of the Dock failed:', exc, file=sys.stderr, flush=True)
                result, errors = None, ['The files could not be handled.']
            GLib.idle_add(finished, result, errors)

        threading.Thread(target=run, name='dock-files', daemon=True).start()

    def trash_files(self, paths):
        paths = list(paths or ())
        self._file_job(lambda: move_paths_to_trash(paths), self.refresh_trash)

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
        if self.desktop.layers:
            self.desktop.layers.launcher.refresh_stack(folder_path)
        self._sync_windows(rebuild=False)

    # A person reads what happened and what to do. The system's own words go to the log.
    def _dock_not_saved(self, error):
        print('Dock not saved:', error, file=sys.stderr, flush=True)
        self.desktop.settings.error('Could not change the Dock. Check that your home folder has free space, then try again.')

    def _launch_failed(self, app, error):
        print('App not started:', error, file=sys.stderr, flush=True)
        self.desktop.settings.error(f'{app.get_display_name()} could not open. It may have been moved or removed. '
                                    'If it keeps happening, install it again.')

    def pin_folder(self, path, sort='recent'):
        norm = normalize_folder_path(path)
        if not norm or not os.path.isdir(norm):
            return False
        try:
            changed = self.pins.pin_folder(norm, sort=sort)
        except OSError as error:
            self._dock_not_saved(error)
            return False
        if changed:
            self._sync_folder_monitors()
            self._sync_windows(rebuild=True)
        return changed

    def unpin_folder(self, path):
        norm = normalize_folder_path(path)
        if not norm:
            return False
        if self.desktop.layers and getattr(self.desktop.layers.launcher, 'stack', None):
            if self.desktop.layers.launcher.stack.get('path') == norm:
                self.desktop.layers.launcher.close_stack()
        try:
            changed = self.pins.unpin_folder(norm)
        except OSError as error:
            self._dock_not_saved(error)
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
            self._dock_not_saved(error)
            return False
        if changed:
            self._folder_snapshot(folder_key(norm))
            if self.desktop.layers:
                self.desktop.layers.launcher.refresh_stack(norm)
            self._sync_windows(rebuild=False)
        return changed

    def drop_on_folder(self, folder_path, sources, *, move=False):
        def created():
            self._folder_snapshot(folder_key(folder_path))
            if self.desktop.layers:
                self.desktop.layers.launcher.refresh_stack(folder_path)
            self._sync_windows(rebuild=False)

        self._file_job(lambda: transfer_files_to_folder(sources, folder_path, move=move), created)

    def sync_appearance(self):
        if self.desktop.layers:
            self.desktop.layers.launcher.refresh_stack()

    def shutdown(self):
        self.desktop.layers.launcher.close_menu()
        self.desktop.layers.launcher.close_stack()
        if self._dock_file_monitor is not None:
            try:
                self._dock_file_monitor.cancel()
            except Exception:
                pass
            self._dock_file_monitor = None
        if self._trash_monitor is not None:
            try:
                self._trash_monitor.cancel()
            except Exception:
                pass
            self._trash_monitor = None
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

    def active_output(self):
        return next((w['output'] for w in self._live_windows if w.get('focused') and w.get('output')), None)

    def focus_requested(self, *_):
        if not self.focus_request.exists():
            return
        self.focus_request.unlink(missing_ok=True)
        workspace = getattr(self.desktop, 'workspace', None)
        if workspace is not None:
            workspace.skip_prompt()
        layers = self.desktop.layers
        layers.send('dockFocus', output=self.active_output() or next(iter(layers.sizes), None))

    def toggle(self, *_):
        workspace = getattr(self.desktop, 'workspace', None)
        if workspace is not None:
            workspace.skip_prompt()
        self.desktop.layers.launcher.toggle(self.active_output())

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
            self._launch_failed(app, error)

    def activate_app(self, key):
        windows = self._windows_by_key.get(key, [])
        if windows:
            self.desktop.switcher.focus_view(windows[0]['id'])
        elif (act := _activities_controller(self.desktop)) is not None and key in getattr(self, '_activity_by_key', {}):
            if not act.show_app(key) and key in self.catalog.apps:
                self.launch(key)
        elif key == SETTINGS:
            self.desktop.settings.show()
        elif key in self.catalog.apps:
            self.launch(key)

    def pin_label(self, key):
        return 'Unpin from Dock' if key in self.pins.order else 'Pin to Dock'

    def change(self, key, target=None):
        try:
            self.pins.change(key, target)
        except OSError as error:
            self._dock_not_saved(error)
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
        if key == TRASH:
            return 'Trash'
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
        if key == TRASH:
            palette = self.desktop.settings.appearance.effective_palette()
            return render_trash_icon(trash_item_count() > 0, size, scale, palette)
        if key in (GRID, MORE, SETTINGS):
            from media_keys import _load_symbolic_surface
            ink = self.desktop.settings.appearance.effective_palette()['fg_primary']
            name = {GRID: 'view-app-grid-symbolic', MORE: 'view-more-horizontal-symbolic',
                    SETTINGS: 'org.lumenstep.settings-symbolic'}[key]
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
        if key == TRASH:
            return 0, False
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
                self._launch_failed(app, error)

    def _clear_recent(self, key, app):
        self.recent.clear_for_app(key, app)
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

    def menu_items(self, key, context=True, overflow=(), *, anchor=None):
        if key == MORE:
            choices = []
            for hidden in overflow:
                if is_pair_key(hidden):
                    pid = pair_id_from_key(hidden)
                    choices.append((hidden, self.title(hidden),
                                    lambda p=pid: self.desktop.tile_pairs.activate_pair(p)))
                    continue
                if is_folder_key(hidden):
                    choices.append((hidden, self.title(hidden),
                                    lambda k=hidden: self.desktop.layers.launcher.open_stack(k, anchor or {})))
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
        if key == TRASH:
            tcount = trash_item_count()
            items = [('trash-open', 'Open Trash', lambda: open_trash_in_files(self.desktop))]
            if tcount > 0:
                items.append(('trash-empty', 'Empty Trash…',
                              lambda: confirm_and_empty_trash(self.desktop, lambda: self._file_job(
                                  empty_trash_now, self.refresh_trash))))
            return items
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
                ('stack-remove', 'Unpin from Dock', lambda p=path: self.unpin_folder(p)),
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
            widgets_svc = getattr(self.desktop, 'widgets', None)
            if widgets_svc is not None and hasattr(widgets_svc, 'install_app_launcher'):
                choices.append(('add-to-desktop', 'Add to Desktop',
                                lambda k=key: widgets_svc.install_app_launcher(k)))
        if windows:
            ids = [w['id'] for w in windows]
            choices.append(('close', 'Close All' if len(ids) > 1 else 'Close',
                            lambda: [self.desktop.switcher.close_view(i) for i in ids]))
        return choices

    def dock(self):
        self.desktop.layers.dock()
