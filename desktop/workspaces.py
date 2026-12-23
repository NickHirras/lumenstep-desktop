# SPDX-License-Identifier: GPL-2.0-or-later
"""Dynamic virtual desktops (workspaces) controller and GTK pill/popover."""
from __future__ import annotations

import json
import math
import os
from pathlib import Path
import socket
import time

import cairo
import gi
gi.require_version('Atk', '1.0')
gi.require_version('Gdk', '3.0')
gi.require_version('Gtk', '3.0')
gi.require_version('GtkLayerShell', '0.1')
gi.require_version('Pango', '1.0')
gi.require_version('PangoCairo', '1.0')
from gi.repository import Atk, Gdk, GLib, Gtk, GtkLayerShell as Layer, Pango, PangoCairo

from notification_ui import SPATIAL_DEFAULT, Spring, reduced_motion

MAX_WORKSPACES = 8
MAX_NAME_LEN = 32
POPOVER_WIDTH = 300


def sanitize_name(raw: str | None) -> str:
    """Trim whitespace, remove control characters, and cap length."""
    if not isinstance(raw, str):
        return ''
    cleaned = ''.join(ch for ch in raw if ord(ch) >= 0x20 and ord(ch) != 0x7f).strip()
    if len(cleaned) > MAX_NAME_LEN:
        cleaned = cleaned[:MAX_NAME_LEN].rstrip()
    return cleaned


def accessible_label(workspaces: list[dict], active: int) -> str:
    """Return the HIG-required accessible label for the top-panel pill."""
    count = max(1, len(workspaces))
    idx = max(0, min(count - 1, int(active)))
    if not workspaces:
        return 'Workspaces, Desk 1 of 1'
    name = sanitize_name(workspaces[idx].get('name')) or f'Desk {idx + 1}'
    default_name = f'Desk {idx + 1}'
    if name == default_name:
        return f'Workspaces, {default_name} of {count}'
    return f'Workspaces, {name} ({idx + 1} of {count})'


def build_popover_state(
    state: dict,
    *,
    renaming_index: int | None = None,
    focused_row: int | None = None,
    draft_name: str = '',
) -> dict:
    """Normalize workspace state for popover rendering (GTK or AppKit)."""
    workspaces = list(state.get('workspaces') or ())
    count = len(workspaces)
    active = max(0, min(max(0, count - 1), int(state.get('active', 0))))
    focused = active if focused_row is None else max(0, min(count, int(focused_row)))
    return {
        'active': active,
        'count': count,
        'max': int(state.get('max', MAX_WORKSPACES)),
        'canCreate': count < int(state.get('max', MAX_WORKSPACES)),
        'canRemove': count > 1,
        'renamingIndex': renaming_index if (renaming_index is not None and 0 <= renaming_index < count) else -1,
        'draftName': sanitize_name(draft_name),
        'focusedRow': focused,
        'reducedMotion': bool(state.get('reduced_motion', False)),
        'workspaces': [
            {
                'index': i,
                'number': i + 1,
                'id': int(ws.get('id', i + 1)),
                'name': sanitize_name(ws.get('name')) or f'Desk {i + 1}',
                'active': i == active,
                'windows': max(0, int(ws.get('windows', 0))),
                'tiled': max(0, int(ws.get('tiled', 0))),
            }
            for i, ws in enumerate(workspaces)
        ],
    }


def _rounded_rect(ctx: cairo.Context, x: float, y: float, w: float, h: float, r: float) -> None:
    r = max(0.0, min(r, w / 2.0, h / 2.0))
    ctx.new_sub_path()
    ctx.arc(x + w - r, y + r, r, -math.pi / 2, 0)
    ctx.arc(x + w - r, y + h - r, r, 0, math.pi / 2)
    ctx.arc(x + r, y + h - r, r, math.pi / 2, math.pi)
    ctx.arc(x + r, y + r, r, math.pi, 1.5 * math.pi)
    ctx.close_path()


class WorkspaceController:
    """Shared IPC client + GTK Workspace Pill & Popover + AppKit bridge."""

    def __init__(self, desktop, surface_factory=None):
        self.desktop = desktop
        self.surface_factory = surface_factory
        self.sock: socket.socket | None = None
        self.io_watch = None
        self.reconnect_source = None
        self.rx_buf = b''
        self.listeners = []

        self.workspaces: list[dict] = [
            {'index': 0, 'number': 1, 'id': 1, 'name': 'Desk 1', 'active': True, 'windows': 0, 'tiled': 0}
        ]
        self.active = 0
        self.active_id = 1
        self.count = 1
        self.max_count = MAX_WORKSPACES
        self.reduced_motion = False
        self.last_switch = {'from': 0, 'to': 0, 'direction': 0, 'reduced_motion': False, 'seq': 0}

        # GTK pill widgets keyed by MonitorView
        self._pills: dict[object, dict] = {}
        self._dot_spring = Spring(0.0, SPATIAL_DEFAULT, quantum=0.005)
        self._dot_timer = 0
        self._dot_ready = False

        # GTK popover state
        self.window = None
        self._monitor = None
        self.css = None
        self.card = None
        self.content = None
        self.focused_row = 0
        self.renaming_index: int | None = None
        self._reveal_spring = Spring(1.0, SPATIAL_DEFAULT, quantum=0.004)
        self._reveal_timer = 0

        # AppKit popover state
        self.native_output: str | None = None
        self.native_anchor = 0
        self.serial = 0

        self._load_state_file()
        self._connect()

    def _runtime_dir(self) -> Path | None:
        raw = os.environ.get('XDG_RUNTIME_DIR')
        return Path(raw) if raw else None

    def _socket_path(self) -> Path | None:
        rt = self._runtime_dir()
        return rt / 'lumen-workspaces.sock' if rt else None

    def _state_path(self) -> Path | None:
        rt = self._runtime_dir()
        return rt / 'lumen-workspaces' if rt else None

    def is_reduced_motion(self) -> bool:
        if self.reduced_motion or reduced_motion():
            return True
        rt = self._runtime_dir()
        if rt and (rt / 'lumen-reduced-motion').exists():
            return True
        return False

    def _load_state_file(self) -> None:
        path = self._state_path()
        if path is None:
            return
        try:
            data = json.loads(path.read_text(encoding='utf-8'))
            if isinstance(data, dict) and data.get('type') == 'state':
                self._apply_state(data, notify=False)
        except (OSError, ValueError):
            pass

    def _connect(self) -> bool:
        self.reconnect_source = None
        path = self._socket_path()
        if path is None:
            return False
        s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        s.setblocking(False)
        try:
            s.connect(str(path))
        except OSError:
            s.close()
            self.reconnect_source = GLib.timeout_add(300, self._connect)
            return False
        self.sock = s
        self.rx_buf = b''
        self.io_watch = GLib.io_add_watch(
            s.fileno(),
            GLib.IOCondition.IN | GLib.IOCondition.HUP | GLib.IOCondition.ERR,
            self._on_socket_event,
        )
        return False

    def _disconnect(self, reconnect: bool = True) -> None:
        if self.io_watch is not None:
            GLib.source_remove(self.io_watch)
            self.io_watch = None
        if self.sock is not None:
            try:
                self.sock.close()
            except OSError:
                pass
            self.sock = None
        self.rx_buf = b''
        if reconnect and self.reconnect_source is None:
            self.reconnect_source = GLib.timeout_add(600, self._connect)

    def shutdown(self) -> None:
        self.hide()
        if self._dot_timer:
            GLib.source_remove(self._dot_timer)
            self._dot_timer = 0
        if self._reveal_timer:
            GLib.source_remove(self._reveal_timer)
            self._reveal_timer = 0
        if self.reconnect_source is not None:
            GLib.source_remove(self.reconnect_source)
            self.reconnect_source = None
        self._disconnect(reconnect=False)

    def _send(self, payload: dict) -> bool:
        if self.sock is None:
            return False
        try:
            self.sock.sendall((json.dumps(payload, separators=(',', ':')) + '\n').encode('utf-8'))
            return True
        except OSError:
            self._disconnect(reconnect=True)
            return False

    def _on_socket_event(self, _fd, condition) -> bool:
        if self.sock is None:
            return False
        if condition & (GLib.IOCondition.HUP | GLib.IOCondition.ERR):
            self._disconnect(reconnect=True)
            return False
        try:
            chunk = self.sock.recv(16384)
        except BlockingIOError:
            return True
        except OSError:
            self._disconnect(reconnect=True)
            return False
        if not chunk:
            self._disconnect(reconnect=True)
            return False
        self.rx_buf += chunk
        while b'\n' in self.rx_buf:
            raw_line, self.rx_buf = self.rx_buf.split(b'\n', 1)
            if raw_line:
                self._handle_line(raw_line)
        return True

    def _handle_line(self, raw_line: bytes) -> None:
        try:
            msg = json.loads(raw_line.decode('utf-8', 'replace'))
        except ValueError:
            return
        if not isinstance(msg, dict):
            return
        kind = msg.get('type')
        if kind == 'state':
            self._apply_state(msg)
        elif kind == 'popover':
            self._handle_popover_signal(str(msg.get('output') or ''))

    def _apply_state(self, msg: dict, *, notify: bool = True) -> None:
        items = msg.get('workspaces')
        if not isinstance(items, list) or not items:
            return
        self.workspaces = [dict(w) for w in items if isinstance(w, dict)]
        if not self.workspaces:
            return
        self.count = len(self.workspaces)
        self.active = max(0, min(self.count - 1, int(msg.get('active', 0))))
        self.active_id = int(msg.get('active_id', self.workspaces[self.active].get('id', 1)))
        self.max_count = max(1, int(msg.get('max', MAX_WORKSPACES)))
        self.reduced_motion = bool(msg.get('reduced_motion', False))
        ls = msg.get('last_switch')
        if isinstance(ls, dict):
            self.last_switch = dict(ls)

        instant = not self._dot_ready or self.is_reduced_motion()
        self._dot_spring.target(float(self.active), spec=SPATIAL_DEFAULT, reduced=instant)
        self._dot_ready = True
        if self._dot_spring.active and not self._dot_timer:
            self._dot_timer = GLib.timeout_add(16, self._tick_dot)

        if self.renaming_index is not None and self.renaming_index >= self.count:
            self.renaming_index = None
        if self.focused_row > self.count:
            self.focused_row = self.active

        if not notify:
            return
        self._sync_all_pills()
        if self.window is not None and self.renaming_index is None:
            self._render_gtk()
        layers = getattr(self.desktop, 'layers', None)
        if layers is not None:
            layers.panel.redraw()
            if self.native_output is not None:
                self._send_native(present=True)
        for cb in list(self.listeners):
            cb(self.snapshot_state())

    def _tick_dot(self) -> bool:
        if self.is_reduced_motion():
            self._dot_spring.target(float(self.active), reduced=True)
            self._dot_timer = 0
            for info in self._pills.values():
                info['area'].queue_draw()
            return False
        now = GLib.get_monotonic_time() * 1e-6
        moving = self._dot_spring.advance(now)
        for info in self._pills.values():
            info['area'].queue_draw()
        if not moving:
            self._dot_timer = 0
            return False
        return True

    def _handle_popover_signal(self, output_name: str) -> None:
        layers = getattr(self.desktop, 'layers', None)
        if layers is not None:
            target = output_name or next(iter(layers.sizes), '')
            if target:
                w = layers.sizes.get(target, (1280, 800))[0]
                self.toggle_native(layers, target, max(160, w - 220))
            return
        mon = self.desktop.monitor_for_output(output_name) if output_name else None
        if mon is None:
            mon = next(iter(getattr(self.desktop, 'views', {})), None)
        if mon is not None:
            self.toggle(mon)

    # --- Public commands ---

    def add_listener(self, cb) -> None:
        if cb not in self.listeners:
            self.listeners.append(cb)

    def remove_listener(self, cb) -> None:
        if cb in self.listeners:
            self.listeners.remove(cb)

    def accessible_label(self) -> str:
        return accessible_label(self.workspaces, self.active)

    def snapshot_state(self) -> dict:
        return {
            'active': self.active,
            'active_id': self.active_id,
            'count': self.count,
            'max': self.max_count,
            'reduced_motion': self.is_reduced_motion(),
            'last_switch': dict(self.last_switch),
            'workspaces': [dict(w) for w in self.workspaces],
        }

    def panel_model(self) -> dict:
        name = sanitize_name(self.workspaces[self.active].get('name')) if self.workspaces else 'Desk 1'
        return {
            'visible': self.count > 1,
            'active': self.active,
            'activeId': self.active_id,
            'count': self.count,
            'max': self.max_count,
            'name': name or f'Desk {self.active + 1}',
            'accessibleLabel': self.accessible_label(),
            'reducedMotion': self.is_reduced_motion(),
            'switchSeq': int(self.last_switch.get('seq', 0)),
        }

    def switch(self, *, index: int | None = None, ws_id: int | None = None,
               to: str | None = None, create: bool = False) -> bool:
        if ws_id is not None:
            return self._send({'cmd': 'switch', 'id': int(ws_id)})
        if index is not None:
            return self._send({'cmd': 'switch', 'index': int(index)})
        if to:
            return self._send({'cmd': 'switch', 'to': str(to), 'create': bool(create)})
        return False

    def switch_relative(self, delta: int) -> bool:
        return self.switch(to='next' if delta > 0 else 'prev', create=False)

    def create(self, name: str | None = None, switch: bool = True) -> bool:
        payload: dict = {'cmd': 'create', 'switch': bool(switch)}
        clean = sanitize_name(name)
        if clean:
            payload['name'] = clean
        return self._send(payload)

    def rename(self, index: int, name: str) -> bool:
        clean = sanitize_name(name)
        if not clean:
            return False
        return self._send({'cmd': 'rename', 'index': int(index), 'name': clean})

    def remove(self, index: int) -> bool:
        if self.count <= 1:
            return False
        return self._send({'cmd': 'remove', 'index': int(index)})

    def move_window(self, view_id: int = 0, *, index: int | None = None,
                    to: str | None = None, follow: bool = True,
                    preserve_tile: bool = False) -> bool:
        payload: dict = {
            'cmd': 'move_window',
            'view_id': int(view_id),
            'follow': bool(follow),
            'preserve_tile': bool(preserve_tile),
        }
        if index is not None:
            payload['index'] = int(index)
        elif to:
            payload['to'] = str(to)
        return self._send(payload)

    def pin_window(self, view_id: int, omnipresent: bool) -> bool:
        return self._send({'cmd': 'pin_window', 'view_id': int(view_id), 'omnipresent': bool(omnipresent)})

    def restore_workspaces(self, names: list[str], active: int = 0) -> bool:
        cleaned = [sanitize_name(n) or f'Desk {i + 1}' for i, n in enumerate(names[:MAX_WORKSPACES])]
        if not cleaned:
            return False
        idx = max(0, min(len(cleaned) - 1, int(active)))
        return self._send({'cmd': 'restore_workspaces', 'names': cleaned, 'active': idx})

    # --- GTK Top-Panel Pill ---

    def _pill_palette(self) -> dict:
        appearance = getattr(getattr(self.desktop, 'settings', None), 'appearance', None)
        if appearance is not None:
            return appearance.effective_palette()
        return {
            'scheme': 'dark',
            'panel_fg': (255, 255, 255),
            'card_bg': (255, 255, 255),
            'card_border': (203, 210, 224),
            'fg_primary': (32, 43, 67),
            'fg_secondary': (69, 82, 106),
            'accent': (66, 99, 235),
            'accent_outline': (40, 71, 199),
        }

    def attach(self, view, bar: Gtk.Box) -> None:
        btn = Gtk.Button()
        btn.set_name('workspace-pill')
        btn.set_no_show_all(True)
        btn.add_events(Gdk.EventMask.SCROLL_MASK | Gdk.EventMask.SMOOTH_SCROLL_MASK)
        btn.set_tooltip_text('Workspaces (Ctrl+Super+W)')
        area = Gtk.DrawingArea()
        area.set_size_request(72, 26)
        area.show()
        btn.add(area)
        btn.connect('clicked', lambda b: self.toggle(view.monitor, b))
        btn.connect('scroll-event', self._on_pill_scroll)
        area.connect('draw', self._draw_pill, view)
        bar.pack_end(btn, False, False, 4)
        self._pills[view] = {'button': btn, 'area': area, 'compact': False}
        self.sync_view(view)

    def _on_pill_scroll(self, _widget, event) -> bool:
        if self.count <= 1:
            return False
        if event.direction in (Gdk.ScrollDirection.UP, Gdk.ScrollDirection.LEFT):
            self.switch_relative(-1)
            return True
        if event.direction in (Gdk.ScrollDirection.DOWN, Gdk.ScrollDirection.RIGHT):
            self.switch_relative(1)
            return True
        if event.direction == Gdk.ScrollDirection.SMOOTH:
            ok, dx, dy = event.get_scroll_deltas()
            if ok:
                axis = dy if abs(dy) >= abs(dx) else dx
                if axis < -0.15:
                    self.switch_relative(-1)
                    return True
                if axis > 0.15:
                    self.switch_relative(1)
                    return True
        return False

    def _measure_pill_width(self, area: Gtk.DrawingArea, compact: bool) -> tuple[int, str]:
        name = sanitize_name(self.workspaces[self.active].get('name')) if self.workspaces else 'Desk 1'
        label = f'{self.active + 1}/{self.count}' if compact else (name or f'Desk {self.active + 1}')
        if len(label) > 16 and not compact:
            label = label[:15].rstrip() + '…'
        dots_w = self.count * 9 + 5
        layout = area.create_pango_layout(label)
        desc = Pango.FontDescription('Inter Medium 12px')
        layout.set_font_description(desc)
        text_w, _ = layout.get_pixel_size()
        return max(60, min(192, 9 + dots_w + 8 + text_w + 10)), label

    def sync_view(self, view) -> None:
        info = self._pills.get(view)
        if not info:
            return
        btn = info['button']
        area = info['area']
        alloc_w = view.panel.get_allocated_width()
        compact = 1 < alloc_w <= 1152
        info['compact'] = compact
        visible = self.count > 1 and not getattr(self.desktop, 'layers', None)
        btn.set_visible(visible)
        label = self.accessible_label()
        acc = btn.get_accessible()
        acc.set_name(label)
        acc.set_description('Switch, rename, or create workspaces (Ctrl+Super+W)')
        if visible:
            width, _ = self._measure_pill_width(area, compact)
            area.set_size_request(width, 26)
            area.queue_draw()

    def _sync_all_pills(self) -> None:
        for view in list(self._pills):
            if view.panel.get_toplevel():
                self.sync_view(view)
            else:
                self._pills.pop(view, None)

    def _draw_pill(self, area: Gtk.DrawingArea, ctx: cairo.Context, view) -> bool:
        if self.count <= 1:
            return False
        info = self._pills.get(view)
        compact = bool(info and info.get('compact'))
        btn = info['button'] if info else None
        state_flags = btn.get_state_flags() if btn else Gtk.StateFlags.NORMAL
        pressed = bool(state_flags & Gtk.StateFlags.ACTIVE)
        hovered = bool(state_flags & Gtk.StateFlags.PRELIGHT)
        is_open = self.window is not None and self._monitor == view.monitor

        pal = self._pill_palette()
        fg = tuple(c / 255.0 for c in pal['panel_fg'][:3])
        w = float(area.get_allocated_width())
        h = float(area.get_allocated_height())
        radius = 5.0 if pressed else 8.0

        fill_alpha = 0.24 if is_open else (0.19 if hovered else 0.11)
        _rounded_rect(ctx, 0.5, 0.5, w - 1.0, h - 1.0, radius)
        ctx.set_source_rgba(*fg, fill_alpha)
        ctx.fill_preserve()
        ctx.set_source_rgba(*fg, 0.28 if is_open else 0.18)
        ctx.set_line_width(1.0)
        ctx.stroke()

        # Draw workspace indicator dots with elongated active pill gliding on spatialDefault
        n = self.count
        pos = float(self.active) if self.is_reduced_motion() else max(0.0, min(float(n - 1), self._dot_spring.value))
        dot_y = h * 0.5
        dot_x = 9.0
        for i in range(n):
            proximity = max(0.0, 1.0 - abs(pos - i))
            dw = 5.0 + 9.0 * proximity
            alpha = 0.42 + 0.58 * proximity
            _rounded_rect(ctx, dot_x, dot_y - 2.5, dw, 5.0, 2.5)
            ctx.set_source_rgba(*fg, alpha)
            ctx.fill()
            dot_x += dw + 4.0

        # Text label
        _, label = self._measure_pill_width(area, compact)
        dots_end = dot_x + 4.0
        text_avail = max(12.0, w - dots_end - 8.0)
        layout = PangoCairo.create_layout(ctx)
        desc = Pango.FontDescription('Inter Medium 12px')
        layout.set_font_description(desc)
        layout.set_ellipsize(Pango.EllipsizeMode.END)
        layout.set_width(int(text_avail * Pango.SCALE))
        layout.set_text(label, -1)
        _, th = layout.get_pixel_size()
        ctx.set_source_rgba(*fg, 0.96)
        ctx.move_to(dots_end, (h - th) * 0.5)
        PangoCairo.show_layout(ctx, layout)
        return True

    def sync_appearance(self) -> None:
        self._sync_all_pills()
        if self.window is not None:
            self._style_gtk()
            self._render_gtk()
        layers = getattr(self.desktop, 'layers', None)
        if layers is not None:
            layers.panel.redraw()
            if self.native_output is not None:
                self._send_native(present=True)

    # --- Popover coordination ---

    def is_open(self) -> bool:
        return self.window is not None or self.native_output is not None

    def hide(self) -> None:
        if self._reveal_timer:
            GLib.source_remove(self._reveal_timer)
            self._reveal_timer = 0
        self.renaming_index = None
        if self.window is not None:
            self.window.destroy()
            self.window = None
            self._sync_all_pills()
        if self.native_output is not None:
            layers = getattr(self.desktop, 'layers', None)
            self.native_output = None
            if layers is not None:
                layers.send('workspaceControls', present=False, serial=self.serial)
                layers.panel.redraw()

    def _close_competing(self) -> None:
        if getattr(self.desktop, 'menu', None) and self.desktop.menu.get_visible():
            self.desktop.menu.cancel()
        if getattr(self.desktop, 'notifications', None) and self.desktop.notifications.history:
            self.desktop.notifications.hide()
        if getattr(self.desktop, 'clock_popover', None) and self.desktop.clock_popover.is_open():
            self.desktop.clock_popover.hide()
        if getattr(self.desktop, 'privacy', None) and self.desktop.privacy.is_open():
            self.desktop.privacy.hide()
        if getattr(self.desktop, 'settings', None):
            if self.desktop.settings.popover and self.desktop.settings.popover.get_visible():
                self.desktop.settings.popover.popdown()
            pc = self.desktop.settings.power_controls
            if pc.popup is not None:
                pc.popup.close()

    # --- AppKit popover bridge ---

    def _send_native(self, present: bool) -> None:
        layers = getattr(self.desktop, 'layers', None)
        if layers is None:
            return
        if not present:
            layers.send('workspaceControls', present=False, serial=self.serial)
            return
        payload = build_popover_state(
            self.snapshot_state(),
            renaming_index=self.renaming_index,
            focused_row=self.focused_row,
        )
        layers.send(
            'workspaceControls',
            present=True,
            serial=self.serial,
            output=self.native_output,
            x=self.native_anchor,
            **payload,
        )

    def toggle_native(self, layers, output: str, anchor_x: int) -> None:
        if self.native_output == output:
            self.hide()
            return
        self._close_competing()
        pc = self.desktop.settings.power_controls
        if pc.output is not None:
            pc.output = None
            layers.send('powerControls', present=False, serial=pc.serial)
        self.serial += 1
        self.native_output = output
        self.native_anchor = int(anchor_x)
        self.focused_row = self.active
        self.renaming_index = None
        self._send_native(present=True)
        layers.panel.redraw()

    def dispatch_native(self, message: dict) -> None:
        if message.get('serial') != self.serial:
            return
        action = message.get('action')
        if action == 'dismiss':
            if self.native_output is not None:
                self.native_output = None
                layers = getattr(self.desktop, 'layers', None)
                if layers is not None:
                    layers.panel.redraw()
            return
        if action == 'switch':
            self.switch(index=int(message.get('index', 0)))
            self.hide()
        elif action == 'create':
            self.create(name=message.get('name'), switch=True)
        elif action == 'rename':
            self.rename(int(message.get('index', 0)), str(message.get('name') or ''))
        elif action == 'remove':
            self.remove(int(message.get('index', 0)))

    # --- GTK layer-shell popover ---

    def toggle(self, monitor, _button=None) -> None:
        if self.window is not None:
            same = self._monitor == monitor
            self.hide()
            if same:
                return
        self._close_competing()
        self._monitor = monitor
        self.focused_row = self.active
        self.renaming_index = None
        self._build_gtk(monitor)
        self._sync_all_pills()

    def _style_gtk(self) -> None:
        import appearance

        pal = self._pill_palette()
        p = {k: '#%02x%02x%02x' % v for k, v in pal.items() if isinstance(v, tuple) and len(v) == 3}
        dark = pal.get('scheme') == 'dark'
        hover = 'rgba(255,255,255,0.09)' if dark else 'rgba(15,23,42,0.06)'
        active_bg = '#' + appearance.rgb_to_hex(
            appearance._mix_rgb(pal['card_bg'], pal['accent'], 0.22 if dark else 0.14)
        ).lower()
        accent_fg = '#' + appearance.rgb_to_hex(
            appearance.ensure_contrast(pal['accent'], appearance._mix_rgb(
                pal['card_bg'], pal['accent'], 0.22 if dark else 0.14
            ), 4.5)
        ).lower()
        if self.css is None:
            self.css = Gtk.CssProvider()
        self.css.load_from_data(f"""
          #workspaces-overlay {{ background: transparent; }}
          #workspaces-card {{
            background: {p['card_bg']};
            color: {p['fg_primary']};
            border: 1px solid {p['card_border']};
            border-radius: 12px;
            box-shadow: 0 12px 32px rgba(0, 0, 0, {0.42 if dark else 0.18});
          }}
          #workspaces-card .ws-title {{ font-size: 13px; font-weight: 700; color: {p['fg_primary']}; }}
          #workspaces-card .ws-meta {{ font-size: 12px; color: {p['fg_secondary']}; }}
          #workspaces-card .ws-divider {{ background: {p['card_border']}; min-height: 1px; }}
          #workspaces-card .ws-row {{
            border-radius: 8px;
            border: 1px solid transparent;
            padding: 3px 4px;
            transition: background-color 80ms ease-out;
          }}
          #workspaces-card .ws-row:hover {{ background: {hover}; }}
          #workspaces-card .ws-row.is-active {{
            background: {active_bg};
            border-color: {p['accent_outline']};
          }}
          #workspaces-card .ws-row.is-focused:not(.is-active) {{
            box-shadow: inset 0 0 0 2px {p['accent_outline']};
          }}
          #workspaces-card button.ws-select {{
            background: transparent;
            border: none;
            box-shadow: none;
            padding: 4px 6px;
            color: {p['fg_primary']};
            min-height: 30px;
          }}
          #workspaces-card .ws-ordinal {{
            background: {hover};
            color: {p['fg_secondary']};
            border-radius: 6px;
            min-width: 22px;
            min-height: 22px;
            font-size: 11px;
            font-weight: 700;
          }}
          #workspaces-card .ws-row.is-active .ws-ordinal {{
            background: {p['accent']};
            color: #ffffff;
          }}
          #workspaces-card .ws-name {{
            font-size: 13px;
            font-weight: 600;
            color: {p['fg_primary']};
          }}
          #workspaces-card .ws-row.is-active .ws-name {{ color: {accent_fg}; }}
          #workspaces-card .ws-badge {{
            font-size: 11px;
            color: {p['fg_secondary']};
            padding: 1px 6px;
            border-radius: 6px;
            background: {hover};
          }}
          #workspaces-card button.ws-icon {{
            background: transparent;
            border: none;
            box-shadow: none;
            color: {p['fg_secondary']};
            min-width: 26px;
            min-height: 26px;
            padding: 0;
            border-radius: 6px;
          }}
          #workspaces-card button.ws-icon:hover {{
            background: {hover};
            color: {p['fg_primary']};
          }}
          #workspaces-card button.ws-remove:hover {{
            color: #ac2039;
          }}
          #workspaces-card entry.ws-entry {{
            background: {p['card_bg']};
            color: {p['fg_primary']};
            border: 1px solid {p['accent_outline']};
            border-radius: 6px;
            padding: 2px 6px;
            min-height: 26px;
            font-size: 13px;
          }}
          #workspaces-card button.ws-add {{
            background: transparent;
            color: {p['fg_primary']};
            border: 1px solid {p['card_border']};
            border-radius: 8px;
            padding: 6px 10px;
            min-height: 32px;
            font-size: 13px;
            font-weight: 600;
            box-shadow: none;
          }}
          #workspaces-card button.ws-add:hover {{ background: {hover}; }}
          #workspaces-card button.ws-add.is-focused {{
            box-shadow: inset 0 0 0 2px {p['accent_outline']};
          }}
          #workspaces-card button.ws-add:disabled {{ opacity: 0.46; }}
        """.encode('utf-8'))

    def _build_gtk(self, monitor) -> None:
        win = self.window = Gtk.Window()
        win.set_title('Workspaces')
        win.set_name('workspaces-overlay')
        win.get_accessible().set_name('Workspaces')
        win.get_accessible().set_role(Atk.Role.PANEL)
        visual = win.get_screen().get_rgba_visual()
        if visual:
            win.set_visual(visual)
        Layer.init_for_window(win)
        Layer.set_namespace(win, 'lumenstep-workspaces')
        Layer.set_monitor(win, monitor)
        Layer.set_layer(win, Layer.Layer.OVERLAY)
        Layer.set_keyboard_mode(win, Layer.KeyboardMode.EXCLUSIVE)
        Layer.set_exclusive_zone(win, -1)
        for edge in (Layer.Edge.TOP, Layer.Edge.BOTTOM, Layer.Edge.LEFT, Layer.Edge.RIGHT):
            Layer.set_anchor(win, edge, True)

        self._style_gtk()
        Gtk.StyleContext.add_provider_for_screen(win.get_screen(), self.css, 857)
        win.connect('destroy', lambda *_: Gtk.StyleContext.remove_provider_for_screen(win.get_screen(), self.css))
        win.connect('key-press-event', self._on_key)

        backdrop = Gtk.EventBox()
        backdrop.set_visible_window(False)
        backdrop.connect('button-press-event', lambda *_: (self.hide(), True)[1])
        win.add(backdrop)

        layout = Gtk.Box(orientation=Gtk.Orientation.VERTICAL)
        backdrop.add(layout)
        top_row = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL)
        top_row.set_margin_top(42)
        card_w = min(POPOVER_WIDTH, max(240, monitor.get_geometry().width - 24))
        mon_w = monitor.get_geometry().width
        margin_end = 12
        for mv, info in self._pills.items():
            if getattr(mv, 'monitor', None) == monitor:
                btn = info['button']
                coords = btn.translate_coordinates(mv.panel, 0, 0)
                if coords is not None:
                    px, _ = coords
                    pw = max(1, btn.get_allocated_width())
                    center_x = px + pw // 2
                    left = max(12, min(mon_w - card_w - 12, center_x - card_w // 2))
                    margin_end = max(12, mon_w - left - card_w)
                break
        top_row.set_margin_end(margin_end)
        top_row.set_margin_start(12)
        layout.pack_start(top_row, False, False, 0)

        self.card = Gtk.EventBox()
        self.card.set_name('workspaces-card')
        self.card.set_size_request(card_w, -1)
        self.card.connect('button-press-event', lambda *_: True)
        top_row.pack_end(self.card, False, False, 0)

        self.content = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=6)
        self.content.set_margin_top(12)
        self.content.set_margin_bottom(12)
        self.content.set_margin_start(12)
        self.content.set_margin_end(12)
        self.card.add(self.content)
        self._render_gtk()

        if self.is_reduced_motion():
            self._reveal_spring.target(1.0, reduced=True)
            self.card.set_opacity(1.0)
            top_row.set_margin_top(42)
        else:
            self._reveal_spring = Spring(0.0, SPATIAL_DEFAULT, quantum=0.004)
            self._reveal_spring.target(1.0, spec=SPATIAL_DEFAULT, reduced=False)
            self.card.set_opacity(0.0)
            self._top_row = top_row
            top_row.set_margin_top(34)
            self._reveal_timer = GLib.timeout_add(16, self._tick_reveal)
        win.show_all()

    def _tick_reveal(self) -> bool:
        if self.window is None or self.card is None:
            self._reveal_timer = 0
            return False
        if self.is_reduced_motion():
            self._reveal_spring.target(1.0, reduced=True)
            self.card.set_opacity(1.0)
            if hasattr(self, '_top_row'):
                self._top_row.set_margin_top(42)
            self._reveal_timer = 0
            return False
        now = GLib.get_monotonic_time() * 1e-6
        moving = self._reveal_spring.advance(now)
        p = max(0.0, min(1.0, self._reveal_spring.value))
        self.card.set_opacity(p)
        if hasattr(self, '_top_row'):
            self._top_row.set_margin_top(int(round(34 + 8 * self._reveal_spring.value)))
        if not moving:
            self._reveal_timer = 0
            return False
        return True

    def _on_key(self, _widget, event) -> bool:
        key = event.keyval
        if self.renaming_index is not None:
            if key == Gdk.KEY_Escape:
                self.renaming_index = None
                self._render_gtk()
                return True
            return False

        if key == Gdk.KEY_Escape:
            self.hide()
            return True
        max_row = self.count if self.count < self.max_count else self.count - 1
        if key == Gdk.KEY_Down:
            self.focused_row = (self.focused_row + 1) % (max_row + 1)
            self._render_gtk()
            return True
        if key == Gdk.KEY_Up:
            self.focused_row = (self.focused_row - 1) % (max_row + 1)
            self._render_gtk()
            return True
        if key in (Gdk.KEY_Return, Gdk.KEY_KP_Enter):
            if self.focused_row == self.count:
                self.create(switch=True)
            else:
                self.switch(index=self.focused_row)
                self.hide()
            return True
        if key in (Gdk.KEY_F2, Gdk.KEY_r, Gdk.KEY_R) and self.focused_row < self.count:
            self.renaming_index = self.focused_row
            self._render_gtk()
            return True
        if key in (Gdk.KEY_Delete, Gdk.KEY_KP_Delete) and self.focused_row < self.count and self.count > 1:
            self.remove(self.focused_row)
            return True
        if Gdk.KEY_1 <= key <= Gdk.KEY_8:
            target = key - Gdk.KEY_1
            if target < self.count:
                self.switch(index=target)
                self.hide()
                return True
        return False

    def _render_gtk(self) -> None:
        if self.window is None or self.content is None:
            return
        self._style_gtk()
        for child in self.content.get_children():
            self.content.remove(child)

        st = build_popover_state(
            self.snapshot_state(),
            renaming_index=self.renaming_index,
            focused_row=self.focused_row,
        )

        # Header
        head = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=8)
        title = Gtk.Label(label='Workspaces', xalign=0)
        title.get_style_context().add_class('ws-title')
        meta = Gtk.Label(label=f"{st['count']} of {st['max']}", xalign=1)
        meta.get_style_context().add_class('ws-meta')
        head.pack_start(title, True, True, 0)
        head.pack_end(meta, False, False, 0)
        self.content.pack_start(head, False, False, 2)

        rename_entry = None
        for ws in st['workspaces']:
            idx = ws['index']
            row = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=4)
            row.get_style_context().add_class('ws-row')
            if ws['active']:
                row.get_style_context().add_class('is-active')
            if idx == st['focusedRow']:
                row.get_style_context().add_class('is-focused')

            ord_lbl = Gtk.Label(label=str(ws['number']))
            ord_lbl.get_style_context().add_class('ws-ordinal')
            ord_lbl.set_valign(Gtk.Align.CENTER)
            row.pack_start(ord_lbl, False, False, 4)

            if idx == st['renamingIndex']:
                entry = Gtk.Entry()
                entry.set_text(ws['name'])
                entry.set_max_length(MAX_NAME_LEN)
                entry.get_style_context().add_class('ws-entry')
                entry.get_accessible().set_name(f"Rename workspace {ws['number']}")

                def commit_rename(w, target_idx=idx):
                    new_name = sanitize_name(w.get_text())
                    self.renaming_index = None
                    if new_name:
                        self.rename(target_idx, new_name)
                    else:
                        self._render_gtk()

                entry.connect('activate', commit_rename)
                row.pack_start(entry, True, True, 0)
                rename_entry = entry
            else:
                select_btn = Gtk.Button()
                select_btn.get_style_context().add_class('ws-select')
                inner = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=6)
                name_lbl = Gtk.Label(label=ws['name'], xalign=0)
                name_lbl.set_ellipsize(Pango.EllipsizeMode.END)
                name_lbl.get_style_context().add_class('ws-name')
                inner.pack_start(name_lbl, True, True, 0)
                win_count = ws['windows']
                badge_text = 'Empty' if win_count == 0 else str(win_count)
                badge = Gtk.Label(label=badge_text)
                badge.get_style_context().add_class('ws-badge')
                badge.set_valign(Gtk.Align.CENTER)
                inner.pack_end(badge, False, False, 0)
                select_btn.add(inner)
                win_word = 'window' if win_count == 1 else 'windows'
                select_btn.get_accessible().set_name(
                    f"{ws['name']}, {win_count} {win_word}" + (', active' if ws['active'] else '')
                )
                select_btn.connect('clicked', lambda _, i=idx: (self.switch(index=i), self.hide()))
                row.pack_start(select_btn, True, True, 0)

                edit_btn = Gtk.Button(label='✎')
                edit_btn.get_style_context().add_class('ws-icon')
                edit_btn.set_tooltip_text('Rename workspace (F2)')
                edit_btn.get_accessible().set_name(f"Rename {ws['name']}")
                edit_btn.connect('clicked', lambda _, i=idx: (setattr(self, 'renaming_index', i), self._render_gtk()))
                row.pack_end(edit_btn, False, False, 0) if not st['canRemove'] else row.pack_start(edit_btn, False, False, 0)

            if st['canRemove']:
                rm_btn = Gtk.Button(label='×')
                rm_btn.get_style_context().add_class('ws-icon')
                rm_btn.get_style_context().add_class('ws-remove')
                rm_btn.set_tooltip_text('Remove workspace (windows move to neighbor)')
                rm_btn.get_accessible().set_name(f"Remove {ws['name']}")
                rm_btn.connect('clicked', lambda _, i=idx: self.remove(i))
                row.pack_end(rm_btn, False, False, 0)

            self.content.pack_start(row, False, False, 0)

        div = Gtk.Box()
        div.get_style_context().add_class('ws-divider')
        self.content.pack_start(div, False, False, 2)

        add_btn = Gtk.Button()
        add_btn.get_style_context().add_class('ws-add')
        if st['focusedRow'] == st['count']:
            add_btn.get_style_context().add_class('is-focused')
        add_inner = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=6)
        add_lbl = Gtk.Label(label='+ New Workspace', xalign=0)
        hint_lbl = Gtk.Label(label='Ctrl+Super+N', xalign=1)
        hint_lbl.get_style_context().add_class('ws-meta')
        add_inner.pack_start(add_lbl, True, True, 0)
        add_inner.pack_end(hint_lbl, False, False, 0)
        add_btn.add(add_inner)
        add_btn.set_sensitive(st['canCreate'])
        add_btn.get_accessible().set_name('New Workspace')
        add_btn.connect('clicked', lambda *_: self.create(switch=True))
        self.content.pack_start(add_btn, False, False, 0)

        self.content.show_all()
        if rename_entry is not None:
            rename_entry.grab_focus()
            rename_entry.select_region(0, -1)
