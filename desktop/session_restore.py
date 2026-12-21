# SPDX-License-Identifier: GPL-2.0-or-later
"""One-shot, personal-login workspace. Only catalog IDs and built-ins can launch."""
from collections import Counter, defaultdict
from concurrent.futures import ThreadPoolExecutor
import json
import math
import os
from pathlib import Path
import plistlib
from tempfile import NamedTemporaryFile
from xml.parsers.expat import ExpatError

from gi.repository import GLib

from preferences import RESTORE_MODES

STATE = Path(os.environ.get('XDG_STATE_HOME') or Path.home() / '.local/state') / 'lumenstep/session.json'
RUNTIME = Path(os.environ.get('XDG_RUNTIME_DIR', '/nonexistent'))
TERMINAL = RUNTIME / 'lumen-terminal'
MAX_BYTES = 4 * 1024 * 1024
CHECKPOINT_SECONDS = 30
EXCLUDED = {'lumencamera', 'lumencapture', 'org.lumenstep.camera', 'org.lumenstep.capture'}
PROMPT_TITLE = 'Welcome back'
PROMPT_ICON_SIZE = 32
MAX_PROMPT_ICONS = 6


def format_restore_summary(entries):
    pairs = [(item[-2], int(item[-1])) for item in (entries or ()) if item and item[-2]]
    if not pairs:
        return ''
    if len(pairs) == 1:
        label, count = pairs[0]
        if count > 1:
            return f'Reopen {label} ({count} windows) from your previous session?'
        return f'Reopen {label} from your previous session?'
    named = [f'{label} ({count})' if count > 1 else label for label, count in pairs[:3]]
    if len(pairs) == 2:
        return f'Reopen {named[0]} and {named[1]} from your previous session?'
    if len(pairs) == 3:
        return f'Reopen {named[0]}, {named[1]}, and {named[2]} from your previous session?'
    extra = len(pairs) - 3
    noun = 'app' if extra == 1 else 'apps'
    return f'Reopen {named[0]}, {named[1]}, {named[2]}, and {extra} other {noun}?'


def _rounded_box(ctx, x, y, w, h, r):
    r = min(r, w / 2, h / 2)
    ctx.new_sub_path()
    ctx.arc(x + w - r, y + r, r, -math.pi / 2, 0)
    ctx.arc(x + w - r, y + h - r, r, 0, math.pi / 2)
    ctx.arc(x + r, y + h - r, r, math.pi / 2, math.pi)
    ctx.arc(x + r, y + r, r, math.pi, 3 * math.pi / 2)
    ctx.close_path()


def save(state, path=STATE):
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    data = json.dumps(state, allow_nan=False).encode()
    if len(data) > MAX_BYTES:
        raise ValueError('Session exceeds size limit')
    with NamedTemporaryFile(dir=path.parent, delete=False) as f:
        try:
            f.write(data)
            f.flush()
            os.fsync(f.fileno())
            os.replace(f.name, path)
            sync_directory(path.parent)
        finally:
            Path(f.name).unlink(missing_ok=True)


def sync_directory(directory):
    fd = os.open(directory, os.O_RDONLY | os.O_DIRECTORY)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def discard(path=STATE):
    try:
        path.unlink()
    except FileNotFoundError:
        return
    sync_directory(path.parent)


def _parse_state(data, *, recover=False):
    if len(data) > MAX_BYTES:
        return None
    state = json.loads(data)
    if isinstance(state, dict) and state.get('version') == 1 and isinstance(state.get('windows'), list):
        if recover or not state.get('checkpoint'):
            return state
    return None


def peek(path=STATE, *, recover=False):
    """Read and validate a saved session without unlinking valid state yet."""
    try:
        with path.open('rb') as f:
            data = f.read(MAX_BYTES + 1)
        state = _parse_state(data, recover=recover)
        if state is not None:
            return state
        discard(path)
    except FileNotFoundError:
        pass
    except (ValueError, OSError, RecursionError) as error:
        print('Skipping saved session:', error)
        discard(path)
    return None


def consume(path=STATE, *, recover=False):
    """Unlink before parsing or starting anything, including on a failed restore."""
    try:
        with path.open('rb') as f:
            discard(path)
            data = f.read(MAX_BYTES + 1)
        return _parse_state(data, recover=recover)
    except FileNotFoundError:
        pass
    except (ValueError, OSError, RecursionError) as error:
        print('Skipping saved session:', error)
    return None


def app_layout(app, pid):
    # A Settings password PTY deliberately has no workspace checkpoint.
    if type(pid) is not int or pid <= 0:
        return []
    try:
        path = TERMINAL / f'{pid}.plist' if app == 'Terminal' else RUNTIME / f'lumen-files-{pid}.plist'
        with path.open('rb') as f:
            layouts = plistlib.loads(f.read(MAX_BYTES))
        if not isinstance(layouts, list):
            return []
        if app == 'Files':
            return layouts
        for window in layouts:
            for tab in window['tabs']:
                for pane in tab['panes']:
                    if pane.pop('host', ''):
                        pane.clear()  # Remote panes become new local shells.
        return layouts
    except (OSError, ValueError, TypeError, KeyError, AttributeError, ExpatError,
            RecursionError, plistlib.InvalidFileException):
        return []


def prepare_layout(app, layouts):
    directory = TERMINAL if app == 'Terminal' else RUNTIME
    directory.mkdir(mode=0o700, exist_ok=True)
    if not isinstance(layouts, list):
        raise ValueError('Invalid app layout')
    data = plistlib.dumps(layouts)
    with NamedTemporaryFile(dir=directory, prefix='login-', delete=False) as f:
        f.write(data)
        return Path(f.name).name


def valid_placement(box):
    return (isinstance(box, list) and len(box) == 7 and
            all(type(n) is int for n in box) and 0 <= box[0] <= 0xffffffff and
            all(-1000000 <= n <= 1000000 for n in box[1:]) and
            min(box[1], box[2], box[5], box[6]) > 0)


def valid_tile(value):
    # The compositor rechecks individual cells, fractions, and occupancy.
    return (isinstance(value, list) and len(value) == 6
            and all(type(i) is int and 0 <= i <= 0x7fffffff for i in value)
            and value[0] > 0)


def valid_workspace_index(value, count):
    return type(value) is int and 0 <= value < count


def valid_workspaces(value):
    if not isinstance(value, dict):
        return None
    names = value.get('names')
    active = value.get('active', 0)
    if (not isinstance(names, list) or not (1 <= len(names) <= 8)
            or not all(isinstance(n, str) for n in names)):
        return None
    cleaned = [
        ''.join(ch for ch in n if ord(ch) >= 0x20 and ord(ch) != 0x7f).strip()[:32]
        or f'Desk {i + 1}'
        for i, n in enumerate(names)
    ]
    if not valid_workspace_index(active, len(cleaned)):
        active = 0
    return {'names': cleaned, 'active': active}


class Workspace:
    def __init__(self, desktop, programs, path=STATE):
        self.desktop = desktop
        self.switcher = desktop.switcher
        self.builtins = {ident.casefold(): name for name, (ident, _) in programs.items()
                         if ident.casefold() not in EXCLUDED}
        self.builtins['lumensettings'] = 'System Settings'
        self.app_ids = {name: ident for name, (ident, _) in programs.items()
                        if ident.casefold() not in EXCLUDED}
        self.app_ids['System Settings'] = 'LumenSettings'
        self.launcher = getattr(desktop, 'launcher', None)
        self.pending = defaultdict(list)
        self.seen = set()
        self.scheduled = None
        self.candidates = None
        self.front = None
        self.path = path
        self.timer = self.writer = self.last_checkpoint = None
        self.prompt_state = None
        self.prompt_apps = ()
        self.prompt_dialog = None
        self.prompt_hidden = False
        self.saved_workspaces = None

    def _should_checkpoint(self):
        prefs = getattr(self.desktop, 'preferences', None)
        startup = getattr(prefs, 'startup', None)
        return startup in RESTORE_MODES if isinstance(startup, str) else True

    def start_checkpoints(self):
        if not self.timer:
            self.writer = ThreadPoolExecutor(max_workers=1, thread_name_prefix='workspace')
            self.timer = GLib.timeout_add_seconds(CHECKPOINT_SECONDS, self.checkpoint)

    def stop_checkpoints(self):
        if self.timer:
            GLib.source_remove(self.timer)
            self.timer = None
            # A late write must never undo an opt-out or an explicit logout.
            self.writer.shutdown(wait=True)
            self.writer = self.last_checkpoint = None

    def forget(self):
        self.close_prompt(discard_saved=False)
        self.stop_checkpoints()
        discard(self.path)

    def restorable_apps(self, state):
        if not isinstance(state, dict) or not isinstance(state.get('windows'), list):
            return []
        catalog = self.launcher.catalog.apps if self.launcher else {}
        counts = Counter()
        order = []
        for win in state['windows']:
            if not isinstance(win, dict) or not isinstance(win.get('app'), str):
                continue
            key = win['app']
            if key in self.builtins.values() or (key in catalog and not key.startswith('org.lumenstep.')):
                if key not in counts:
                    order.append(key)
                counts[key] += 1
        resolver = getattr(self.switcher, 'resolver', None)
        result = []
        for key in order:
            if key in self.app_ids:
                app_id, label = self.app_ids[key], key
            else:
                info = catalog.get(key)
                app_id = key.removesuffix('.desktop')
                getter = getattr(info, 'get_display_name', None) or getattr(info, 'get_name', None)
                label = (getter() if callable(getter) else '') or (
                    resolver.display_name(app_id) if resolver else app_id
                )
            result.append((key, app_id, label, counts[key]))
        return result

    def offer_restore(self, state):
        apps = self.restorable_apps(state)
        if not apps:
            return False
        self.close_prompt(discard_saved=False)
        self.prompt_state = state
        self.prompt_apps = tuple(apps)
        self.prompt_hidden = False
        self.switcher.add_windows_listener(self._watch_prompt_windows)
        self._show_prompt_ui()
        return True

    def _watch_prompt_windows(self, windows):
        if self.prompt_state is not None and any(not w.get('transient') for w in (windows or ())):
            self.skip_prompt()

    def _show_prompt_ui(self):
        if self.prompt_state is None or self.prompt_hidden:
            return
        layers = getattr(self.desktop, 'layers', None)
        if layers is not None:
            self._show_native_prompt()
            return
        self._present_gtk_prompt()

    def _show_native_prompt(self):
        if self.prompt_dialog is not None:
            dialog, self.prompt_dialog = self.prompt_dialog, None
            dialog.destroy()
        body = format_restore_summary(self.prompt_apps)
        self.desktop.layers.dialogs.offer_restore(PROMPT_TITLE, body, self.prompt_apps)

    def present_gtk_prompt(self):
        if self.prompt_state is not None and not self.prompt_hidden:
            self._present_gtk_prompt()

    def _present_gtk_prompt(self):
        if self.prompt_dialog is not None:
            return
        import cairo
        import gi
        gi.require_version('Gtk', '3.0')
        gi.require_version('GtkLayerShell', '0.1')
        from gi.repository import Gdk, Gtk, GtkLayerShell as Layer

        screen = Gdk.Screen.get_default()
        if screen is None:
            return
        body = format_restore_summary(self.prompt_apps)
        dialog = Gtk.Dialog(modal=True, use_header_bar=0)
        self.prompt_dialog = dialog
        Layer.init_for_window(dialog)
        Layer.set_namespace(dialog, 'lumenstep-session-restore')
        Layer.set_layer(dialog, Layer.Layer.TOP)
        Layer.set_keyboard_mode(dialog, Layer.KeyboardMode.EXCLUSIVE)
        views = getattr(self.desktop, 'views', None) or {}
        monitor = next(iter(views), None)
        if monitor is not None:
            Layer.set_monitor(dialog, monitor)
        dialog.set_title(PROMPT_TITLE)
        dialog.set_name('session-review')
        dialog.set_decorated(False)
        dialog.set_resizable(False)
        rgba = screen.get_rgba_visual()
        if rgba is not None:
            dialog.set_visual(rgba)
        card = dialog.get_content_area()
        card.set_name('session-card')
        heading = Gtk.Label(label=PROMPT_TITLE, xalign=0)
        heading.set_name('session-title')
        detail = Gtk.Label(label=body, xalign=0)
        detail.set_line_wrap(True)
        detail.set_max_width_chars(44)
        card.pack_start(heading, False, False, 0)
        card.pack_start(detail, False, False, 0)

        apps = self.prompt_apps
        limit = MAX_PROMPT_ICONS if len(apps) <= MAX_PROMPT_ICONS else MAX_PROMPT_ICONS - 1
        visible_apps = apps[:limit]
        more = max(0, len(apps) - limit)
        strip = Gtk.DrawingArea()
        slots = len(visible_apps) + (1 if more else 0)
        strip.set_size_request(max(48, slots * 48 + max(0, slots - 1) * 10), 54)
        strip.set_margin_top(14)
        strip.set_halign(Gtk.Align.START)

        def draw_strip(widget, ctx):
            appearance = getattr(getattr(self.desktop, 'settings', None), 'appearance', None)
            palette = appearance.effective_palette() if appearance else {
                'fg_primary': (28, 36, 52), 'fg_secondary': (92, 102, 122), 'scheme': 'light',
            }
            ink = palette['fg_primary']
            muted = palette['fg_secondary']
            dark = palette.get('scheme') == 'dark'
            scale = max(1, widget.get_scale_factor())
            resolver = getattr(self.switcher, 'resolver', None)
            for idx, (_, app_id, label, count) in enumerate(visible_apps):
                x, y = idx * 58.0, 4.0
                ctx.set_source_rgba(*(c / 255.0 for c in ink), 0.06)
                _rounded_box(ctx, x, y, 48.0, 48.0, 12.0)
                ctx.fill_preserve()
                ctx.set_source_rgba(*(c / 255.0 for c in ink), 0.12)
                ctx.set_line_width(1.0)
                ctx.stroke()
                if resolver is not None:
                    surf = resolver.icon_surface(app_id, label, PROMPT_ICON_SIZE, scale)
                    ctx.save()
                    ctx.set_source_surface(surf, x + 8.0, y + 8.0)
                    ctx.paint()
                    ctx.restore()
                if count > 1:
                    text = str(count) if count <= 99 else '99+'
                    ctx.select_font_face('Inter', cairo.FONT_SLANT_NORMAL, cairo.FONT_WEIGHT_BOLD)
                    ctx.set_font_size(10.5)
                    xb, yb, tw, th, *_ = ctx.text_extents(text)
                    bw = max(17.0, math.ceil(tw) + 9.0)
                    bh = 17.0
                    bx = x + 48.0 - bw + 3.0
                    by = y - 3.0
                    halo = 0.08 if dark else 1.0
                    ctx.set_source_rgba(halo, halo, halo, 0.88)
                    _rounded_box(ctx, bx - 1.2, by - 1.2, bw + 2.4, bh + 2.4, (bh + 2.4) / 2.0)
                    ctx.fill()
                    ctx.set_source_rgb(*(c / 255.0 for c in ink))
                    _rounded_box(ctx, bx, by, bw, bh, bh / 2.0)
                    ctx.fill()
                    fg = 0.06 if dark else 1.0
                    ctx.set_source_rgb(fg, fg, fg)
                    ctx.move_to(bx + bw / 2.0 - tw / 2.0 - xb, by + bh / 2.0 - th / 2.0 - yb)
                    ctx.show_text(text)
            if more:
                x, y = len(visible_apps) * 58.0, 4.0
                ctx.set_source_rgba(*(c / 255.0 for c in ink), 0.06)
                _rounded_box(ctx, x, y, 48.0, 48.0, 12.0)
                ctx.fill_preserve()
                ctx.set_source_rgba(*(c / 255.0 for c in ink), 0.12)
                ctx.set_line_width(1.0)
                ctx.stroke()
                text = f'+{more}'
                ctx.select_font_face('Inter', cairo.FONT_SLANT_NORMAL, cairo.FONT_WEIGHT_BOLD)
                ctx.set_font_size(13.0)
                xb, yb, tw, th, *_ = ctx.text_extents(text)
                ctx.set_source_rgb(*(c / 255.0 for c in muted))
                ctx.move_to(x + 24.0 - tw / 2.0 - xb, y + 24.0 - th / 2.0 - yb)
                ctx.show_text(text)
            return False

        strip.connect('draw', draw_strip)
        card.pack_start(strip, False, False, 0)
        acc = dialog.get_accessible()
        acc.set_name(PROMPT_TITLE)
        acc.set_description(body)
        fresh = dialog.add_button('Start Fresh', Gtk.ResponseType.CANCEL)
        accept = dialog.add_button('Restore', Gtk.ResponseType.ACCEPT)
        accept.set_name('session-accept')
        buttons = dialog.get_action_area()
        buttons.set_layout(Gtk.ButtonBoxStyle.END)
        buttons.set_spacing(12)
        dialog.set_default_response(Gtk.ResponseType.ACCEPT)

        def respond(widget, response):
            if self.prompt_dialog is widget:
                self.prompt_dialog = None
            widget.destroy()
            self.answer_prompt(response == Gtk.ResponseType.ACCEPT)

        def key(widget, event):
            if event.keyval == Gdk.KEY_Escape:
                widget.response(Gtk.ResponseType.CANCEL)
            elif event.keyval in (Gdk.KEY_Left, Gdk.KEY_Right):
                target = fresh if widget.get_focus() == accept else accept
                target.grab_focus()
            elif event.keyval in (Gdk.KEY_Return, Gdk.KEY_KP_Enter):
                widget.response(
                    Gtk.ResponseType.CANCEL if widget.get_focus() == fresh else Gtk.ResponseType.ACCEPT
                )
            else:
                return False
            return True

        dialog.connect('key-press-event', key)
        dialog.connect('response', respond)
        dialog.show_all()
        accept.grab_focus()

    def _hide_prompt_ui(self):
        layers = getattr(self.desktop, 'layers', None)
        if layers is not None:
            layers.dialogs.hide('restore')
        if self.prompt_dialog is not None:
            dialog, self.prompt_dialog = self.prompt_dialog, None
            dialog.destroy()

    def set_prompt_visible(self, visible):
        if self.prompt_state is None:
            return
        want_hidden = not visible
        if self.prompt_hidden == want_hidden:
            return
        self.prompt_hidden = want_hidden
        if want_hidden:
            self._hide_prompt_ui()
        else:
            self._show_prompt_ui()

    def sync_appearance(self):
        if self.prompt_state is None or self.prompt_hidden:
            return
        if getattr(self.desktop, 'layers', None) is not None:
            self._show_native_prompt()
        elif self.prompt_dialog is not None:
            self.prompt_dialog.queue_draw()

    def close_prompt(self, *, discard_saved=True):
        was_open = self.prompt_state is not None or self.prompt_dialog is not None
        self.prompt_state = None
        self.prompt_apps = ()
        self.prompt_hidden = False
        if was_open:
            self.switcher.remove_windows_listener(self._watch_prompt_windows)
        self._hide_prompt_ui()
        if discard_saved:
            discard(self.path)

    def answer_prompt(self, accepted):
        if self.prompt_state is None:
            return
        state = self.prompt_state
        # Unlink the snapshot before launching restored apps to avoid crash loops.
        self.close_prompt(discard_saved=True)
        if accepted:
            self.restore(state)
        if self._should_checkpoint():
            self.start_checkpoints()

    def skip_prompt(self):
        if self.prompt_state is not None:
            self.answer_prompt(False)

    def checkpoint(self):
        if not self.pending:
            self.switcher.snapshot_session(self.capture_checkpoint)
        return True

    def capture_checkpoint(self, windows):
        # A timed-out compositor request isn't an empty workspace.
        if self.writer and windows is not None:
            self.writer.submit(self.write_checkpoint, self.snapshot(windows))

    def write_checkpoint(self, state):
        # Keep serialization and durable writes off the shell's UI thread.
        if state == self.last_checkpoint:
            return
        try:
            if state['windows']:
                save(dict(state, checkpoint=True), self.path)
            else:
                discard(self.path)
            self.last_checkpoint = state
        except (ValueError, OSError, TypeError, RecursionError) as error:
            print('Could not checkpoint workspace:', error)

    def identify(self, window):
        aid = window.get('app_id', '').casefold()
        if not aid or window.get('transient') or aid in EXCLUDED:
            return None
        if aid in self.builtins:
            return self.builtins[aid]
        if self.launcher:
            # Never use the switcher's fuzzy icon/name guesses to start a program.
            for ident in (window.get('instance'), aid):
                key, _ = self.switcher.resolver.match_catalog_entry(
                    ident, self.launcher.catalog.apps, allow_fallback=False)
                if key and not key.startswith('org.lumenstep.'):
                    return key
            # Some GTK clients report just "mousepad" for org.xfce.mousepad.
            # Require both the ID suffix and executable, with no ambiguity.
            if '.' not in aid:
                matches = [key for key, info in self.launcher.catalog.apps.items()
                           if not key.startswith('org.lumenstep.')
                           and key.casefold().endswith(f'.{aid}.desktop')
                           and Path(info.get_executable() or '').name.casefold() == aid]
                if len(matches) == 1:
                    return matches[0]
        return None

    def snapshot(self, windows):
        result = dict(version=1, windows=[], terminal=[])
        processes = {}
        groups = {}
        ws_ctrl = getattr(self.desktop, 'workspaces', None)
        ws_state = ws_ctrl.snapshot_state() if ws_ctrl is not None and hasattr(ws_ctrl, 'snapshot_state') else None
        ws_names = []
        ws_active = 0
        if isinstance(ws_state, dict) and isinstance(ws_state.get('workspaces'), list) and ws_state['workspaces']:
            ws_names = [str(w.get('name') or f'Desk {i + 1}') for i, w in enumerate(ws_state['workspaces'][:8])]
            ws_active = int(ws_state.get('active', 0)) if 0 <= int(ws_state.get('active', 0)) < len(ws_names) else 0
        save_ws = bool(ws_names) and (len(ws_names) > 1 or ws_names != ['Desk 1'] or ws_active != 0)
        if save_ws:
            result['workspaces'] = {'names': ws_names, 'active': ws_active}
        counts = Counter(self.identify(w) for w in windows)
        # labwc lists the front window first. Save in creation order to
        # match multi-window clients even when their focus order changes.
        front = None
        if save_ws:
            front = next(
                (w for w in windows if not w.get('minimized') and self.identify(w) and w.get('workspace', 0) == ws_active),
                None,
            )
        if front is None:
            front = next((w for w in windows if not w.get('minimized') and self.identify(w)), None)
        for win in sorted(windows, key=lambda w: w.get('id', 0)):
            key = self.identify(win)
            if not key or win.get('unresponsive'):
                continue
            if key == 'Files':
                result['files'] = app_layout(key, win.get('pid'))
            if key == 'Terminal':
                pid = win.get('pid')
                if pid not in processes:
                    processes[pid] = app_layout(key, pid)
                    result['terminal'].extend(processes[pid])
                if not processes[pid]:
                    continue
            placement = win.get('return_placement') or win.get('placement')
            entry = dict(app=key, placement=placement, front=win is front,
                         minimized=bool(win.get('minimized')),
                         maximized=bool(win.get('maximized')))
            if save_ws and valid_workspace_index(win.get('workspace'), len(ws_names)):
                entry['workspace'] = int(win['workspace'])
            if save_ws and win.get('omnipresent') is True:
                entry['omnipresent'] = True
            result['windows'].append(entry)
            tile = win.get('tile')
            if counts[key] == 1 and valid_tile(tile) and valid_placement(placement):
                # Group labels are local to this snapshot. Never persist a live ID.
                group = groups.setdefault(tile[0], len(groups) + 1)
                result['windows'][-1]['tile'] = [group, *tile[1:]]
        return result

    def restore(self, state):
        catalog = self.launcher.catalog.apps if self.launcher else {}
        self.saved_workspaces = valid_workspaces(state.get('workspaces'))
        if self.saved_workspaces is not None:
            ws_ctrl = getattr(self.desktop, 'workspaces', None)
            if ws_ctrl is not None and hasattr(ws_ctrl, 'restore_workspaces'):
                ws_ctrl.restore_workspaces(self.saved_workspaces['names'], self.saved_workspaces['active'])
        for win in state['windows']:
            if not isinstance(win, dict) or not isinstance(win.get('app'), str):
                continue
            key = win['app']
            if key in self.builtins.values() or (key in catalog and not key.startswith('org.lumenstep.')):
                self.pending[key].append(win)
        self.unique = {key for key, saved in self.pending.items() if len(saved) == 1}
        existing = {self.identify(w) for w in self.switcher.live_windows}
        for key in existing:
            self.pending.pop(key, None)
        if not self.pending:
            return
        self.switcher.add_windows_listener(self.schedule)
        GLib.timeout_add_seconds(15, self.finish)
        for key in list(self.pending):
            try:
                if key == 'System Settings':
                    self.desktop.settings.show()
                elif key in self.builtins.values():
                    env = {}
                    if key in ('Files', 'Terminal'):
                        env[f'LUMEN_{key.upper()}_LAYOUT'] = prepare_layout(key, state.get(key.lower(), []))
                    self.desktop.open(key, restore_env=env)
                else:
                    self.launcher.launch(key)
            except (ValueError, TypeError, OverflowError, RecursionError, OSError, GLib.Error) as error:
                print('Skipping unavailable login app:', key, error)
                self.pending.pop(key, None)

    def schedule(self, windows):
        # Files and other clients briefly map a startup window before their
        # actual document windows. Only place views that survived startup.
        candidates = frozenset(w['id'] for w in windows if self.identify(w) in self.pending)
        if self.candidates == candidates:
            return
        self.candidates = candidates
        # Measure from the last candidate change. A transient view from
        # a slower app may appear just before the first app's deadline.
        if self.scheduled:
            GLib.source_remove(self.scheduled)
        self.scheduled = GLib.timeout_add(500, self.place) if candidates else None

    def place(self):
        self.scheduled = None
        windows = self.switcher.live_windows
        counts = Counter(self.identify(w) for w in windows)
        for window in sorted(windows, key=lambda w: w['id']):
            wid = window['id']
            if wid in self.seen:
                continue
            key = self.identify(window)
            if key not in self.pending:
                continue
            self.seen.add(wid)
            saved = self.pending[key].pop(0)
            if not self.pending[key]:
                del self.pending[key]
            if saved.get('front') is True and not saved.get('minimized'):
                self.front = wid
            if (self.saved_workspaces is not None
                    and valid_workspace_index(saved.get('workspace'), len(self.saved_workspaces['names']))):
                self.switcher.send_command(f"move_view_workspace {wid} {saved['workspace']}")
            box = saved.get('placement')
            if valid_placement(box):
                args = [wid, *box, int(saved.get('maximized') is True), int(saved.get('minimized') is True)]
                if key in self.unique and counts[key] == 1 and valid_tile(saved.get('tile')):
                    args.extend(saved['tile'])
                self.switcher.send_command('restore_view ' + ' '.join(map(str, args)))
        if not self.pending:
            if self.saved_workspaces is not None:
                self.switcher.send_command(f"switch_workspace {self.saved_workspaces['active']}")
            # Avoid taking focus from an unrelated app started during login.
            if self.front and all(w['id'] in self.seen for w in windows if w.get('focused')):
                self.switcher.focus_view(self.front)
            self.finish()

    def finish(self):
        if self.scheduled:
            GLib.source_remove(self.scheduled)
            self.scheduled = None
        self.front = None
        self.saved_workspaces = None
        self.pending.clear()
        self.switcher.remove_windows_listener(self.schedule)
        return False
