# SPDX-License-Identifier: GPL-2.0-or-later
"""Frosted-glass unresponsive-window and Force Quit overlay card for LumenStep."""
from __future__ import annotations

from dataclasses import dataclass
import json
import math
import os
from pathlib import Path
import socket

import cairo
import gi
gi.require_version('Gtk', '3.0')
gi.require_version('Gdk', '3.0')
gi.require_version('GtkLayerShell', '0.1')
gi.require_version('PangoCairo', '1.0')
from gi.repository import Gdk, GLib, Gtk, GtkLayerShell as Layer, Pango, PangoCairo

from appearance import DEFAULT_ACCENT, DEFAULT_FONT_FAMILY, compute_palette
from switcher import AppResolver, rounded_rect

SHADOW_TOP = 18
SHADOW_SIDE = 28
SHADOW_BOTTOM = 34
CARD_WIDTH = 420
CARD_RADIUS = 18
CARD_PAD_X = 22
CARD_PAD_TOP = 20
CARD_PAD_BOTTOM = 18
ICON_SIZE = 44
BTN_HEIGHT = 34
BTN_GAP = 10
BTN_MIN_W = 92


@dataclass(frozen=True)
class PromptState:
    view_id: int
    pid: int
    app_id: str
    title: str
    app_name: str
    reason: str
    shared_windows: int
    output: str
    x: int
    y: int
    width: int
    height: int


@dataclass(frozen=True)
class Rect:
    x: float
    y: float
    w: float
    h: float

    def contains(self, px: float, py: float) -> bool:
        return self.x <= px <= self.x + self.w and self.y <= py <= self.y + self.h


@dataclass(frozen=True)
class CardLayout:
    surface_w: int
    surface_h: int
    card: Rect
    secondary_btn: Rect
    primary_btn: Rect
    body_text: str
    heading_text: str
    secondary_label: str
    primary_label: str

    def hit_test(self, px: float, py: float) -> str:
        if self.primary_btn.contains(px, py):
            return 'primary'
        if self.secondary_btn.contains(px, py):
            return 'secondary'
        if self.card.contains(px, py):
            return 'card'
        return 'outside'


def _rgb(color: tuple[int, int, int]) -> tuple[float, float, float]:
    return (color[0] / 255.0, color[1] / 255.0, color[2] / 255.0)


def build_prompt_copy(prompt: PromptState) -> tuple[str, str, str, str]:
    name = prompt.app_name or 'This application'
    if prompt.reason == 'force_quit':
        heading = f'Force quit {name}?'
        body = 'Unsaved changes in this application will be lost.'
        secondary = 'Cancel'
    else:
        heading = f'{name} is not responding'
        body = 'You can wait a moment for it to recover, or force it to quit.'
        secondary = 'Wait'
    if prompt.shared_windows > 1:
        body += f' Force quitting will close all {prompt.shared_windows} windows of this application.'
    return heading, body, secondary, 'Force Quit'


def compute_card_layout(prompt: PromptState, font_family: str = DEFAULT_FONT_FAMILY) -> CardLayout:
    heading, body, secondary, primary = build_prompt_copy(prompt)
    card_w = CARD_WIDTH
    text_x = CARD_PAD_X + ICON_SIZE + 16
    text_w = card_w - text_x - CARD_PAD_X

    # Measure wrapped heading and body height with an offscreen Pango layout.
    probe = cairo.ImageSurface(cairo.FORMAT_ARGB32, 16, 16)
    pctx = cairo.Context(probe)

    h_layout = PangoCairo.create_layout(pctx)
    h_layout.set_font_description(Pango.FontDescription(f'{font_family} SemiBold 14.5px'))
    h_layout.set_width(int(text_w * Pango.SCALE))
    h_layout.set_wrap(Pango.WrapMode.WORD_CHAR)
    h_layout.set_text(heading, -1)
    _, h_ext = h_layout.get_pixel_extents()

    b_layout = PangoCairo.create_layout(pctx)
    b_layout.set_font_description(Pango.FontDescription(f'{font_family} 12.5px'))
    b_layout.set_width(int(text_w * Pango.SCALE))
    b_layout.set_wrap(Pango.WrapMode.WORD_CHAR)
    b_layout.set_spacing(int(3 * Pango.SCALE))
    b_layout.set_text(body, -1)
    _, b_ext = b_layout.get_pixel_extents()

    content_h = max(ICON_SIZE, h_ext.height + 6 + b_ext.height)
    card_h = int(math.ceil(CARD_PAD_TOP + content_h + 20 + BTN_HEIGHT + CARD_PAD_BOTTOM))

    surface_w = card_w + 2 * SHADOW_SIDE
    surface_h = card_h + SHADOW_TOP + SHADOW_BOTTOM
    card_rect = Rect(float(SHADOW_SIDE), float(SHADOW_TOP), float(card_w), float(card_h))

    btn_y = card_rect.y + card_rect.h - CARD_PAD_BOTTOM - BTN_HEIGHT
    primary_w = 112.0
    secondary_w = float(BTN_MIN_W)
    primary_x = card_rect.x + card_rect.w - CARD_PAD_X - primary_w
    secondary_x = primary_x - BTN_GAP - secondary_w

    return CardLayout(
        surface_w=surface_w,
        surface_h=surface_h,
        card=card_rect,
        secondary_btn=Rect(secondary_x, btn_y, secondary_w, float(BTN_HEIGHT)),
        primary_btn=Rect(primary_x, btn_y, primary_w, float(BTN_HEIGHT)),
        body_text=body,
        heading_text=heading,
        secondary_label=secondary,
        primary_label=primary,
    )


def compute_card_anchor(
    win_x: int,
    win_y: int,
    win_w: int,
    win_h: int,
    surface_w: int,
    surface_h: int,
    out_w: int,
    out_h: int,
    top_bar: int = 36,
) -> tuple[int, int]:
    """Return clamped (margin_left, margin_top) centering the card over the target window."""
    if win_w > 0 and win_h > 0:
        cx = win_x + win_w / 2.0
        cy = win_y + win_h / 2.0
    else:
        cx = out_w / 2.0
        cy = out_h / 2.0

    left = int(round(cx - surface_w / 2.0))
    top = int(round(cy - surface_h / 2.0))

    min_left = max(0, 12 - SHADOW_SIDE)
    max_left = max(min_left, out_w - surface_w + SHADOW_SIDE - 12)
    min_top = max(0, top_bar + 12 - SHADOW_TOP)
    max_top = max(min_top, out_h - surface_h + SHADOW_BOTTOM - 16)

    left = max(min_left, min(left, max_left))
    top = max(min_top, min(top, max_top))
    return left, top


def render_card(
    ctx: cairo.Context,
    layout: CardLayout,
    prompt: PromptState,
    resolver: AppResolver,
    *,
    scheme: str = 'light',
    accent: str = DEFAULT_ACCENT,
    tinted: bool = False,
    palette: dict | None = None,
    font_family: str = DEFAULT_FONT_FAMILY,
    hover: str = '',
    pressed: str = '',
    scale: int = 1,
) -> None:
    if palette is None:
        palette = compute_palette(scheme, accent, tinted)
    is_dark = palette.get('scheme', scheme) == 'dark'
    fg_primary = _rgb(palette.get('fg_primary') or ((239, 243, 251) if is_dark else (25, 34, 55)))
    fg_secondary = _rgb(palette.get('fg_secondary') or ((168, 180, 204) if is_dark else (89, 103, 130)))
    surface_rgb = _rgb(palette.get('card_bg') or ((30, 36, 48) if is_dark else (250, 251, 255)))
    border_rgb = _rgb(palette.get('card_border') or ((64, 74, 96) if is_dark else (203, 211, 224)))

    c = layout.card
    ctx.save()
    ctx.set_operator(cairo.OPERATOR_CLEAR)
    ctx.paint()
    ctx.set_operator(cairo.OPERATOR_OVER)

    # Soft layered drop shadow matching switcher.py aesthetic.
    shadows = (
        (16, 12, 0.045 if not is_dark else 0.14),
        (10, 7, 0.065 if not is_dark else 0.18),
        (4, 3, 0.08 if not is_dark else 0.22),
    )
    for spread, dy, alpha in shadows:
        rounded_rect(ctx, c.x - spread, c.y - spread + dy,
                     c.w + 2 * spread, c.h + 2 * spread, CARD_RADIUS + spread * 0.45)
        ctx.set_source_rgba(0.03, 0.05, 0.10, alpha)
        ctx.fill()

    # Frosted glass card body.
    rounded_rect(ctx, c.x, c.y, c.w, c.h, CARD_RADIUS)
    card_grad = cairo.LinearGradient(0, c.y, 0, c.y + c.h)
    if is_dark:
        top_a, bot_a = 0.94, 0.96
    else:
        top_a, bot_a = 0.96, 0.93
    card_grad.add_color_stop_rgba(0, *surface_rgb, top_a)
    card_grad.add_color_stop_rgba(1, *surface_rgb, bot_a)
    ctx.set_source(card_grad)
    ctx.fill_preserve()

    # Inner sheen & crisp rim.
    ctx.set_line_width(1.0)
    if is_dark:
        ctx.set_source_rgba(1.0, 1.0, 1.0, 0.14)
    else:
        ctx.set_source_rgba(*border_rgb, 0.72)
    ctx.stroke()

    # Top inner highlight hairline.
    rounded_rect(ctx, c.x + 1.0, c.y + 1.0, c.w - 2.0, c.h - 2.0, CARD_RADIUS - 1.0)
    ctx.set_line_width(1.0)
    ctx.set_source_rgba(1.0, 1.0, 1.0, 0.09 if is_dark else 0.55)
    ctx.stroke()

    # App icon on left.
    ix = c.x + CARD_PAD_X
    iy = c.y + CARD_PAD_TOP
    icon_surf = resolver.icon_surface(prompt.app_id, prompt.app_name, ICON_SIZE, scale)
    ctx.save()
    ctx.translate(ix, iy)
    ctx.set_source_surface(icon_surf, 0, 0)
    ctx.paint()
    ctx.restore()

    # Status warning badge on bottom-right corner of icon.
    bx = ix + ICON_SIZE - 8.5
    by = iy + ICON_SIZE - 8.5
    ctx.arc(bx, by, 8.5, 0, math.tau)
    ctx.set_source_rgba(*surface_rgb, 1.0)
    ctx.fill()
    ctx.arc(bx, by, 6.8, 0, math.tau)
    ctx.set_source_rgb(0.86, 0.22, 0.28)
    ctx.fill()
    # Exclamation mark inside warning badge.
    ctx.set_source_rgb(1.0, 1.0, 1.0)
    ctx.set_line_width(1.7)
    ctx.set_line_cap(cairo.LINE_CAP_ROUND)
    ctx.move_to(bx, by - 3.3)
    ctx.line_to(bx, by + 0.5)
    ctx.stroke()
    ctx.arc(bx, by + 3.1, 1.0, 0, math.tau)
    ctx.fill()

    # Heading and body text.
    tx = c.x + CARD_PAD_X + ICON_SIZE + 16
    tw = c.w - (CARD_PAD_X + ICON_SIZE + 16) - CARD_PAD_X
    ty = c.y + CARD_PAD_TOP

    h_layout = PangoCairo.create_layout(ctx)
    h_layout.set_font_description(Pango.FontDescription(f'{font_family} SemiBold 14.5px'))
    h_layout.set_width(int(tw * Pango.SCALE))
    h_layout.set_wrap(Pango.WrapMode.WORD_CHAR)
    h_layout.set_text(layout.heading_text, -1)
    _, h_ext = h_layout.get_pixel_extents()
    ctx.set_source_rgba(*fg_primary, 0.98)
    ctx.move_to(tx, ty)
    PangoCairo.show_layout(ctx, h_layout)

    b_layout = PangoCairo.create_layout(ctx)
    b_layout.set_font_description(Pango.FontDescription(f'{font_family} 12.5px'))
    b_layout.set_width(int(tw * Pango.SCALE))
    b_layout.set_wrap(Pango.WrapMode.WORD_CHAR)
    b_layout.set_spacing(int(3 * Pango.SCALE))
    b_layout.set_text(layout.body_text, -1)
    ctx.set_source_rgba(*fg_secondary, 0.94)
    ctx.move_to(tx, ty + h_ext.height + 6)
    PangoCairo.show_layout(ctx, b_layout)

    # Secondary button (Wait / Cancel).
    sb = layout.secondary_btn
    rounded_rect(ctx, sb.x, sb.y, sb.w, sb.h, 9.0)
    if pressed == 'secondary':
        ctx.set_source_rgba(1, 1, 1, 0.16) if is_dark else ctx.set_source_rgba(0.1, 0.15, 0.25, 0.12)
    elif hover == 'secondary':
        ctx.set_source_rgba(1, 1, 1, 0.12) if is_dark else ctx.set_source_rgba(0.1, 0.15, 0.25, 0.08)
    else:
        ctx.set_source_rgba(1, 1, 1, 0.07) if is_dark else ctx.set_source_rgba(0.1, 0.15, 0.25, 0.045)
    ctx.fill_preserve()
    ctx.set_line_width(1.0)
    ctx.set_source_rgba(1, 1, 1, 0.16) if is_dark else ctx.set_source_rgba(*border_rgb, 0.85)
    ctx.stroke()

    s_layout = PangoCairo.create_layout(ctx)
    s_layout.set_font_description(Pango.FontDescription(f'{font_family} SemiBold 12.5px'))
    s_layout.set_text(layout.secondary_label, -1)
    _, s_ext = s_layout.get_pixel_extents()
    ctx.set_source_rgba(*fg_primary, 0.96)
    ctx.move_to(sb.x + (sb.w - s_ext.width) / 2.0 - s_ext.x,
                sb.y + (sb.h - s_ext.height) / 2.0 - s_ext.y)
    PangoCairo.show_layout(ctx, s_layout)

    # Primary destructive button (Force Quit).
    pb = layout.primary_btn
    rounded_rect(ctx, pb.x, pb.y, pb.w, pb.h, 9.0)
    if pressed == 'primary':
        p_top, p_bot = (0.68, 0.14, 0.20), (0.60, 0.11, 0.17)
    elif hover == 'primary':
        p_top, p_bot = (0.82, 0.18, 0.24), (0.72, 0.14, 0.20)
    else:
        p_top, p_bot = (0.88, 0.24, 0.29), (0.78, 0.18, 0.24)
    p_grad = cairo.LinearGradient(0, pb.y, 0, pb.y + pb.h)
    p_grad.add_color_stop_rgb(0, *p_top)
    p_grad.add_color_stop_rgb(1, *p_bot)
    ctx.set_source(p_grad)
    ctx.fill_preserve()
    ctx.set_line_width(1.0)
    ctx.set_source_rgba(1.0, 1.0, 1.0, 0.18)
    ctx.stroke()

    p_layout = PangoCairo.create_layout(ctx)
    p_layout.set_font_description(Pango.FontDescription(f'{font_family} SemiBold 12.5px'))
    p_layout.set_text(layout.primary_label, -1)
    _, p_ext = p_layout.get_pixel_extents()
    ctx.set_source_rgba(1.0, 1.0, 1.0, 0.98)
    ctx.move_to(pb.x + (pb.w - p_ext.width) / 2.0 - p_ext.x,
                pb.y + (pb.h - p_ext.height) / 2.0 - p_ext.y)
    PangoCairo.show_layout(ctx, p_layout)

    ctx.restore()


class UnresponsiveOverlay:
    """Connects to labwc's private unresponsive socket and shows the Force Quit card."""

    def __init__(self, desktop, surface_factory):
        self.desktop = desktop
        self.resolver = AppResolver(desktop)
        self.sock: socket.socket | None = None
        self.io_watch: int | None = None
        self.reconnect_source: int | None = None
        self.rx_buf = b''

        self.prompt: PromptState | None = None
        self.layout: CardLayout | None = None
        self.hover = ''
        self.pressed = ''
        self._current_monitor = None

        edge = Layer.Edge
        self.window = surface_factory('unresponsive', Layer.Layer.OVERLAY, [edge.TOP, edge.LEFT])
        Layer.set_exclusive_zone(self.window, -1)
        Layer.set_keyboard_mode(self.window, Layer.KeyboardMode.ON_DEMAND)
        self.window.set_app_paintable(True)
        self.window.set_decorated(False)
        self.window.set_resizable(False)
        self.window.add_events(Gdk.EventMask.KEY_PRESS_MASK)
        self.window.connect('key-press-event', self._on_key_press)
        self.window.connect('delete-event', lambda *_: (self._activate_secondary(), True)[1])

        self.area = Gtk.DrawingArea()
        self.area.set_can_focus(True)
        self.area.add_events(
            Gdk.EventMask.POINTER_MOTION_MASK
            | Gdk.EventMask.LEAVE_NOTIFY_MASK
            | Gdk.EventMask.BUTTON_PRESS_MASK
            | Gdk.EventMask.BUTTON_RELEASE_MASK
        )
        self.area.connect('draw', self._on_draw)
        self.area.connect('motion-notify-event', self._on_motion)
        self.area.connect('leave-notify-event', self._on_leave)
        self.area.connect('button-press-event', self._on_button_press)
        self.area.connect('button-release-event', self._on_button_release)
        self.window.add(self.area)
        self.area.show()

        self._connect()

    def _socket_path(self) -> Path | None:
        runtime = os.environ.get('XDG_RUNTIME_DIR')
        if not runtime:
            return None
        return Path(runtime) / 'lumen-unresponsive.sock'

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
            self.reconnect_source = GLib.timeout_add(400, self._connect)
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
            self.reconnect_source = GLib.timeout_add(800, self._connect)

    def shutdown(self) -> None:
        if self.reconnect_source is not None:
            GLib.source_remove(self.reconnect_source)
            self.reconnect_source = None
        self._hide()
        self._disconnect(reconnect=False)

    def on_theme_changed(self) -> None:
        self.resolver.clear_cache()
        if self.prompt is not None:
            self._refresh_layout()
            self.area.queue_draw()

    def _send_command(self, line: str) -> None:
        if self.sock is None:
            return
        try:
            self.sock.sendall((line + '\n').encode('utf-8'))
        except OSError:
            self._disconnect(reconnect=True)

    def _current_appearance(self) -> tuple[dict, bool, str]:
        appearance = getattr(getattr(self.desktop, 'settings', None), 'appearance', None)
        if appearance is not None:
            pal = appearance.effective_palette()
            state = getattr(appearance, '_state', {}) or {}
            font = state.get('font_family') or DEFAULT_FONT_FAMILY
            tinted = bool(state.get('tinted_surfaces', False))
            return pal, tinted, font
        return compute_palette('light', DEFAULT_ACCENT, False), False, DEFAULT_FONT_FAMILY

    def _find_monitor(self, output_name: str):
        display = Gdk.Display.get_default()
        if display is None:
            return None
        n = display.get_n_monitors()
        if output_name:
            matched = self.desktop.monitor_for_output(output_name)
            if matched is not None:
                return matched
            for i in range(n):
                mon = display.get_monitor(i)
                if mon is not None and (mon.get_model() == output_name
                                        or getattr(mon, 'get_connector', lambda: '')() == output_name):
                    return mon
        return display.get_primary_monitor() or (display.get_monitor(0) if n > 0 else None)

    def _refresh_layout(self) -> None:
        if self.prompt is None:
            return
        _, _, font_family = self._current_appearance()
        self.layout = compute_card_layout(self.prompt, font_family)
        self.area.set_size_request(self.layout.surface_w, self.layout.surface_h)
        self.window.resize(self.layout.surface_w, self.layout.surface_h)

        mon = self._find_monitor(self.prompt.output)
        out_w, out_h = 1600, 1000
        if mon is not None:
            geo = mon.get_geometry()
            out_w, out_h = max(320, geo.width), max(240, geo.height)
            if mon is not self._current_monitor:
                Layer.set_monitor(self.window, mon)
                self._current_monitor = mon

        left, top = compute_card_anchor(
            self.prompt.x, self.prompt.y, self.prompt.width, self.prompt.height,
            self.layout.surface_w, self.layout.surface_h,
            out_w, out_h,
        )
        if self.desktop.layers:
            self.desktop.layers.dialogs.prompt(self, left, top)
            return
        Layer.set_margin(self.window, Layer.Edge.LEFT, left)
        Layer.set_margin(self.window, Layer.Edge.TOP, top)

    def _show_prompt(self, payload: dict) -> None:
        view_id = int(payload.get('id', 0))
        if view_id <= 0:
            return
        app_id = str(payload.get('app_id', '') or '')
        title = str(payload.get('title', '') or '')
        app_name = self.resolver.display_name(app_id, title)
        self.prompt = PromptState(
            view_id=view_id,
            pid=int(payload.get('pid', -1)),
            app_id=app_id,
            title=title,
            app_name=app_name,
            reason=str(payload.get('reason', 'unresponsive') or 'unresponsive'),
            shared_windows=max(1, int(payload.get('shared_windows', 1))),
            output=str(payload.get('output', '') or ''),
            x=int(payload.get('x', 0)),
            y=int(payload.get('y', 0)),
            width=int(payload.get('width', 0)),
            height=int(payload.get('height', 0)),
        )
        self.hover = ''
        self.pressed = ''
        self._present()

    def _present(self) -> None:
        self._refresh_layout()
        if self.desktop.layers:
            return
        self.window.show()
        self.area.grab_focus()
        self.area.queue_draw()

    def _hide(self) -> None:
        if self.desktop.layers:
            self.desktop.layers.dialogs.hide('force')
        self.prompt = None
        self.layout = None
        self.hover = ''
        self.pressed = ''
        if self.window.get_visible():
            self.window.hide()

    def _activate_secondary(self) -> None:
        if self.prompt is None:
            return
        cmd = 'cancel' if self.prompt.reason == 'force_quit' else 'wait'
        vid = self.prompt.view_id
        self._hide()
        self._send_command(f'{cmd} {vid}')

    def _activate_primary(self) -> None:
        if self.prompt is None:
            return
        vid = self.prompt.view_id
        self._hide()
        self._send_command(f'kill {vid}')

    def _handle_message(self, payload: dict) -> None:
        msg_type = payload.get('type')
        if msg_type == 'prompt':
            self._show_prompt(payload)
        elif msg_type == 'dismiss':
            vid = int(payload.get('id', 0))
            if self.prompt is not None and (vid == 0 or vid == self.prompt.view_id):
                self._hide()

    def _on_socket_event(self, _fd, condition) -> bool:
        if self.sock is None:
            return False
        if condition & (GLib.IOCondition.HUP | GLib.IOCondition.ERR):
            self._hide()
            self._disconnect(reconnect=True)
            return False
        try:
            chunk = self.sock.recv(16384)
        except BlockingIOError:
            return True
        except OSError:
            self._hide()
            self._disconnect(reconnect=True)
            return False
        if not chunk:
            self._hide()
            self._disconnect(reconnect=True)
            return False
        self.rx_buf += chunk
        while b'\n' in self.rx_buf:
            line, self.rx_buf = self.rx_buf.split(b'\n', 1)
            text = line.decode('utf-8', errors='replace').strip()
            if not text:
                continue
            try:
                payload = json.loads(text)
            except json.JSONDecodeError:
                continue
            if isinstance(payload, dict):
                self._handle_message(payload)
        return True

    def _on_draw(self, widget, ctx) -> bool:
        if self.prompt is None or self.layout is None:
            return False
        palette, tinted, font_family = self._current_appearance()
        scale = max(1, int(widget.get_scale_factor()))
        render_card(
            ctx,
            self.layout,
            self.prompt,
            self.resolver,
            scheme=palette.get('scheme', 'light'),
            tinted=tinted,
            palette=palette,
            font_family=font_family,
            hover=self.hover,
            pressed=self.pressed,
            scale=scale,
        )
        return True

    def _on_motion(self, _widget, event) -> bool:
        if self.layout is None:
            return False
        hit = self.layout.hit_test(event.x, event.y)
        nxt = hit if hit in ('primary', 'secondary') else ''
        if nxt != self.hover:
            self.hover = nxt
            self.area.queue_draw()
        return True

    def _on_leave(self, _widget, _event) -> bool:
        if self.hover or self.pressed:
            self.hover = ''
            self.pressed = ''
            self.area.queue_draw()
        return True

    def _on_button_press(self, _widget, event) -> bool:
        if event.button != 1 or self.layout is None:
            return False
        hit = self.layout.hit_test(event.x, event.y)
        if hit in ('primary', 'secondary'):
            self.pressed = hit
            self.area.queue_draw()
            return True
        if hit == 'outside':
            self._activate_secondary()
            return True
        return True

    def _on_button_release(self, _widget, event) -> bool:
        if event.button != 1 or self.layout is None:
            return False
        prev = self.pressed
        self.pressed = ''
        hit = self.layout.hit_test(event.x, event.y)
        if prev and prev == hit:
            if hit == 'primary':
                self._activate_primary()
            elif hit == 'secondary':
                self._activate_secondary()
            return True
        self.area.queue_draw()
        return True

    def _on_key_press(self, _widget, event) -> bool:
        if self.prompt is None:
            return False
        if event.keyval == Gdk.KEY_Escape:
            self._activate_secondary()
            return True
        if (event.keyval in (Gdk.KEY_Return, Gdk.KEY_KP_Enter)
                and self.prompt.reason == 'force_quit'
                and (event.state & Gdk.ModifierType.CONTROL_MASK)):
            self._activate_primary()
            return True
        return False
