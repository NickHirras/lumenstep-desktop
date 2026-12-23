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
gi.require_version('PangoCairo', '1.0')
from gi.repository import Gdk, GLib, Pango, PangoCairo

from appearance import DEFAULT_ACCENT, DEFAULT_FONT_FAMILY, compute_palette
from switcher import AppResolver

SHADOW_TOP = 18
SHADOW_SIDE = 28
SHADOW_BOTTOM = 34
CARD_WIDTH = 420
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


class UnresponsiveOverlay:
    """Connects to labwc's private unresponsive socket and shows the Force Quit card."""

    def __init__(self, desktop):
        self.desktop = desktop
        self.resolver = AppResolver(desktop)
        self.sock: socket.socket | None = None
        self.io_watch: int | None = None
        self.reconnect_source: int | None = None
        self.rx_buf = b''

        self.prompt: PromptState | None = None
        self.layout: CardLayout | None = None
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

        mon = self._find_monitor(self.prompt.output)
        out_w, out_h = 1600, 1000
        if mon is not None:
            geo = mon.get_geometry()
            out_w, out_h = max(320, geo.width), max(240, geo.height)

        left, top = compute_card_anchor(
            self.prompt.x, self.prompt.y, self.prompt.width, self.prompt.height,
            self.layout.surface_w, self.layout.surface_h,
            out_w, out_h,
        )
        self.desktop.layers.dialogs.prompt(self, left, top)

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
        self._present()

    def resume_dialog(self) -> None:
        if self.prompt is not None:
            self._present()

    def _present(self) -> None:
        self._refresh_layout()

    def _hide(self) -> None:
        if self.desktop.layers:
            self.desktop.layers.dialogs.hide('force')
        self.prompt = None
        self.layout = None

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
