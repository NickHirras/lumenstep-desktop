# SPDX-License-Identifier: GPL-2.0-or-later
"""Frosted-glass Wayland window switcher for the LumenStep shell."""
from __future__ import annotations

from array import array
from collections import Counter
from dataclasses import dataclass
import json
import math
import os
from pathlib import Path
import socket
import time

import cairo
import gi
gi.require_version('Gtk', '3.0')
gi.require_version('Gdk', '3.0')
gi.require_version('GtkLayerShell', '0.1')
gi.require_version('PangoCairo', '1.0')
from gi.repository import Gdk, GdkPixbuf, Gio, GLib, Gtk, GtkLayerShell as Layer, Pango, PangoCairo

from appearance import DEFAULT_ACCENT, DEFAULT_FONT_FAMILY, compute_palette
import art
from arrangements import Arrangements, group_icon

SHADOW_TOP = 24
SHADOW_SIDE = 36
SHADOW_BOTTOM = 44
PLATTER_RADIUS = 24
PLATTER_PAD_X = 22
PLATTER_PAD_TOP = 20
PLATTER_PAD_BOTTOM = 16
FOOTER_GAP = 10
FOOTER_HEIGHT = 48
TILE_DOT_LANE_H = 12
TILE_SUBTITLE_LANE_H = 22
MIN_PLATTER_WIDTH = 288
SHOW_DELAY_MS = 55

# Friendly display names and icon keys for built-in LumenStep and bundled apps.
BUILTIN_APPS: dict[str, tuple[str, str]] = {
    'LumenFiles': ('Files', 'Files'),
    'GWorkspace': ('Files', 'Files'),
    'LumenCalendar': ('Calendar', 'Calendar'),
    'SimpleAgenda': ('Calendar', 'Calendar'),
    'LumenContacts': ('Contacts', 'Contacts'),
    'AddressManager': ('Contacts', 'Contacts'),
    'GNUMail': ('Mail', 'Mail'),
    'LumenMail': ('Mail', 'Mail'),
    'Gallery': ('Controls', 'Controls'),
    'LumenStore': ('Store', 'Store'),
    'LumenPreview': ('Preview', 'preview'),
    'LumenReader': ('Reader', 'reader'),
    'LumenRecorder': ('Recorder', 'recorder'),
    'LumenNowPlaying': ('Now Playing', 'music'),
    'LumenListen': ('Listen', 'music'),
    'LumenWatch': ('Watch', 'tv'),
    'LumenCamera': ('Camera', 'camera'),
    'LumenFonts': ('Fonts', 'fonts'),
    'LumenActivity': ('Activity Monitor', 'activity'),
    'LumenCalculator': ('Calculator', 'calculator'),
    'LumenDictionary': ('Dictionary', 'dictionary'),
    'LumenChess': ('Chess', 'chess'),
    'LumenEditor': ('Editor', 'editor'),
    'LumenAssistant': ('Assistant', 'assistant'),
    'LumenWidgets': ('Widgets', 'widgets'),
    'LumenTerminal': ('Terminal', 'terminal'),
    'ProjectCenter': ('ProjectCenter', 'projectcenter'),
    'InterfaceBuilder': ('Interface Builder', 'interface-builder'),
    'Gorm': ('Interface Builder', 'interface-builder'),
    'LumenSettings': ('System Settings', 'settings'),
    'LumenCapture': ('Screenshot & Recording', 'capture'),
    'featherpad': ('FeatherPad', 'featherpad'),
    'mousepad': ('Mousepad', 'org.xfce.mousepad'),
    'org.xfce.mousepad': ('Mousepad', 'org.xfce.mousepad'),
}

# Explicit mapping from compositor app_id to installed LumenStep desktop file ID.
APP_ID_TO_DESKTOP: dict[str, str] = {
    'LumenFiles': 'org.lumenstep.files.desktop',
    'GWorkspace': 'org.lumenstep.files.desktop',
    'LumenCalendar': 'org.lumenstep.calendar.desktop',
    'SimpleAgenda': 'org.lumenstep.calendar.desktop',
    'LumenContacts': 'org.lumenstep.contacts.desktop',
    'AddressManager': 'org.lumenstep.contacts.desktop',
    'GNUMail': 'org.lumenstep.mail.desktop',
    'LumenMail': 'org.lumenstep.mail.desktop',
    'Gallery': 'org.lumenstep.controls.desktop',
    'LumenStore': 'org.lumenstep.store.desktop',
    'LumenEditor': 'org.lumenstep.editor.desktop',
    'LumenAssistant': 'org.lumenstep.assistant.desktop',
    'LumenWidgets': 'org.lumenstep.widgets.desktop',
    'LumenPreview': 'org.lumenstep.preview.desktop',
    'LumenReader': 'org.lumenstep.reader.desktop',
    'LumenRecorder': 'org.lumenstep.recorder.desktop',
    'LumenListen': 'org.lumenstep.music.desktop',
    'LumenWatch': 'org.lumenstep.tv.desktop',
    'LumenCamera': 'org.lumenstep.camera.desktop',
    'LumenFonts': 'org.lumenstep.fonts.desktop',
    'LumenActivity': 'org.lumenstep.activity.desktop',
    'LumenCalculator': 'org.lumenstep.calculator.desktop',
    'LumenDictionary': 'org.lumenstep.dictionary.desktop',
    'LumenChess': 'org.lumenstep.chess.desktop',
    'LumenTerminal': 'org.lumenstep.terminal.desktop',
    'ProjectCenter': 'org.lumenstep.projectcenter.desktop',
    'InterfaceBuilder': 'org.lumenstep.interface-builder.desktop',
    'Gorm': 'org.lumenstep.interface-builder.desktop',
    'LumenSettings': 'org.lumenstep.settings.desktop',
}

_WEBAPP_PREFIXES = ('chrome-', 'chromium-', 'brave-', 'msedge-', 'vivaldi-')


def _extract_webapp_id(value: str) -> str | None:
    """Extract a normalized Chromium/Chrome PWA identifier from app_id, WMClass, desktop key, or Exec."""
    if not value:
        return None
    s = value.strip()
    if s.endswith('.desktop'):
        s = s[:-8]
    cf = s.casefold()
    if cf.startswith('crx_'):
        token = cf[4:].lstrip('_')
        return token or None
    for prefix in _WEBAPP_PREFIXES:
        if cf.startswith(prefix):
            rest = cf[len(prefix):]
            # Format: <browser>-<app_id_or_host>-<profile>
            if '-' in rest:
                token = rest.rsplit('-', 1)[0]
                if token:
                    return token
    for flag in ('--app-id=', '--app-id '):
        idx = cf.find(flag)
        if idx >= 0:
            after = cf[idx + len(flag):].lstrip()
            if after:
                token = after.split()[0].strip('"\'')
                if token:
                    return token
    return None


def _desktop_wm_class(info) -> str:
    try:
        wm = info.get_string('StartupWMClass') if hasattr(info, 'get_string') else None
    except Exception:
        wm = None
    return (wm or '').strip()


def _desktop_commandline(info) -> str:
    try:
        cmd = info.get_commandline() if hasattr(info, 'get_commandline') else None
    except Exception:
        cmd = None
    return (cmd or '').strip()


def _is_webapp_desktop_entry(key: str, info) -> bool:
    stem_cf = key.removesuffix('.desktop').casefold()
    if any(stem_cf.startswith(p) for p in _WEBAPP_PREFIXES):
        return True
    wm_cf = _desktop_wm_class(info).casefold()
    if wm_cf.startswith('crx_') or any(wm_cf.startswith(p) for p in _WEBAPP_PREFIXES):
        return True
    cmd_cf = _desktop_commandline(info).casefold()
    return '--app-id=' in cmd_cf or '--app-id ' in cmd_cf or '--app=' in cmd_cf

# Crisp vector SVG definitions for LumenStep apps not drawn by art.icon().
VECTOR_SVGS: dict[str, tuple[str, str, str]] = {
    'preview': ('48cfcd', '2261bb', 'M6 8h20v16H6z M6 21l6-6 5 5 4-4 5 5 M20 12h1'),
    'reader': ('ffba46', 'ed5127', 'M8 24h1 M8 17a7 7 0 0 1 7 7 M8 10a14 14 0 0 1 14 14'),
    'recorder': ('ff6b6b', 'c92a2a', 'M13 10a3 3 0 0 1 6 0v5a3 3 0 0 1-6 0z M10 15a6 6 0 0 0 12 0 M16 21v4 M12.5 25h7 M7 13v4 M25 13v4'),
    'music': ('ff789c', 'c42d6f', 'M13 22V10l11-3v12 M13 22a3 2 0 1 1-6 0 3 2 0 1 1 6 0 M24 19a3 2 0 1 1-6 0 3 2 0 1 1 6 0'),
    'tv': ('38bdf8', '4338ca', 'M6 9h20v13H6z M12 6l4 3 4-3 M11 25h10 M14 13l5 2.5-5 2.5z'),
    'camera': ('8598b3', '283044', 'M6 12h5l2-3h6l2 3h5v11H6z M20 17a4 4 0 1 1-8 0 4 4 0 1 1 8 0'),
    'fonts': ('9586ed', '4737a7', 'M7 24l8-17 8 17M10 18h10M6 24h5m8 0h6'),
    'activity': ('44c69f', '12656d', 'M5 17h5l3-9 5 16 3-10 2 3h4'),
    'calculator': ('ffac55', 'df6121', 'M8 7h16v18H8zM8 13h16 M12 17h1m6 0h1m-8 4h1m6 0h1'),
    'dictionary': ('57bade', '175694', 'M16 11q-5-4-10-2v14q5-2 10 2 5-4 10-2V9q-5-2-10 2v14'),
    'chess': ('a68c75', '4b3741', 'M9 7v6l3 3-1 6h10l-1-6 3-3V7h-4v4h-6V7zM8 25h16'),
    'editor': ('31c8c1', '2452b7', 'M7 8h18M7 13h11M7 18h7M7 23h5 M19 15h6m-3 0v10m-3 0h6'),
    'assistant': ('8b7bff', '4c35de', 'M15 6 Q15 15 24 15 Q15 15 15 24 Q15 15 6 15 Q15 15 15 6 Z M24 6v4m-2-2h4'),
    'widgets': ('5a8bff', '2b4acb', 'M6 6h9v9H6z M17 6h9v9h-9z M6 17h9v9H6z M21.5 17v9M17 21.5h9'),
    'terminal': ('536985', '131c32', 'M8 10l6 6-6 6m8 0h8'),
    'projectcenter': ('679aff', '4542bc', 'M11 11l-5 5 5 5m10-10 5 5-5 5M18 8l-4 16'),
    'interface-builder': ('e882c7', '693db1', 'M6 8h20v16H6zM6 13h20M13 13v11M17 17h5m-5 3h3'),
    'gorm': ('e882c7', '693db1', 'M6 8h20v16H6zM6 13h20M13 13v11M17 17h5m-5 3h3'),
    'settings': ('7b8ba6', '3c475e', 'M16 12a4 4 0 1 0 0 8 4 4 0 1 0 0-8z M16 6v3 M16 23v3 M6 16h3 M23 16h3 M9 9l2 2 M21 21l2 2 M23 9l-2 2 M11 21l-2 2'),
    'accounts': ('64b5ff', '2a59d6', 'M16 14a4 4 0 1 0 0-8 4 4 0 1 0 0 8z M8 24c0-4.2 3.6-7 8-7s8 2.8 8 7'),
    'capture': ('59c4ff', '1f5cd8', 'M7 10h18v12H7z M12 16a4 4 0 1 0 8 0 4 4 0 1 0-8 0 M11 10l1.5-2h7L21 10'),
}

FALLBACK_GRADIENTS: tuple[tuple[str, str], ...] = (
    ('5aa9ff', '1c57cc'),
    ('64d2b4', '147a74'),
    ('a78bfa', '5b3fd6'),
    ('f59e6c', 'cf4b3c'),
    ('f472b6', 'be2c77'),
    ('60a5fa', '33418c'),
    ('7dd3fc', '0e7490'),
    ('94a3b8', '334155'),
)


def _hex_rgb(code: str) -> tuple[float, float, float]:
    return tuple(int(code[i:i + 2], 16) / 255.0 for i in (0, 2, 4))


def _rgb(color: tuple[int, int, int]) -> tuple[float, float, float]:
    return (color[0] / 255.0, color[1] / 255.0, color[2] / 255.0)


def _mix(a: tuple[int, int, int], b: tuple[int, int, int], t: float) -> tuple[int, int, int]:
    t = max(0.0, min(1.0, t))
    return tuple(int(round(a[i] + (b[i] - a[i]) * t)) for i in range(3))


def rounded_rect(ctx: cairo.Context, x: float, y: float, w: float, h: float, r: float) -> None:
    r = max(0.0, min(r, w / 2.0, h / 2.0))
    ctx.new_sub_path()
    ctx.arc(x + w - r, y + r, r, -math.pi / 2, 0)
    ctx.arc(x + w - r, y + h - r, r, 0, math.pi / 2)
    ctx.arc(x + r, y + h - r, r, math.pi / 2, math.pi)
    ctx.arc(x + r, y + r, r, math.pi, 1.5 * math.pi)
    ctx.close_path()


def clean_window_subtitle(app_name: str, title: str, app_id: str = '') -> str:
    """Return a clean secondary window title, omitting redundant app names."""
    raw = (title or '').strip()
    if not raw:
        return ''
    app_cf = app_name.strip().casefold()
    raw_cf = raw.casefold()
    if raw_cf == app_cf or (app_id and raw_cf == app_id.strip().casefold()):
        return ''
    for sep in (' — ', ' - ', ' – '):
        for suffix in filter(None, (app_name, app_id)):
            tail = sep + suffix
            if raw_cf.endswith(tail.casefold()) and len(raw) > len(tail):
                trimmed = raw[:-len(tail)].strip()
                if trimmed and trimmed.casefold() != app_cf:
                    return trimmed
                return ''
        for prefix in filter(None, (app_name, app_id)):
            head = prefix + sep
            if raw_cf.startswith(head.casefold()) and len(raw) > len(head):
                trimmed = raw[len(head):].strip()
                if trimmed and trimmed.casefold() != app_cf:
                    return trimmed
                return ''
    return raw


def short_tile_label(subtitle: str, title: str, fallback: str) -> str:
    """Concise label shown under duplicate-app tiles to tell windows apart."""
    text = (subtitle or title or fallback or '').strip()
    if len(text) > 14:
        return text[:13].rstrip() + '…'
    return text


@dataclass(frozen=True)
class SwitcherLayout:
    count: int
    tile_w: int
    tile_h: int
    label_h: int
    icon_size: int
    tile_gap: int
    show_tile_subtitles: bool
    strip_view_w: int
    strip_total_w: int
    strip_x: float
    strip_y: float
    platter_x: float
    platter_y: float
    platter_w: int
    platter_h: int
    canvas_w: int
    canvas_h: int
    scrollable: bool

    @property
    def strip_h(self) -> int:
        return self.tile_h + self.label_h

    def tile_x(self, index: int, scroll: float) -> float:
        return self.strip_x + index * (self.tile_w + self.tile_gap) - scroll

    def max_scroll(self) -> float:
        return max(0.0, float(self.strip_total_w - self.strip_view_w))

    def target_scroll_for(self, index: int, current_scroll: float) -> float:
        if not self.scrollable or self.count <= 0:
            return 0.0
        step = self.tile_w + self.tile_gap
        tile_left = index * step
        tile_right = tile_left + self.tile_w
        margin = step * 0.5
        scroll = current_scroll
        if tile_left - margin < scroll:
            scroll = tile_left - margin
        elif tile_right + margin > scroll + self.strip_view_w:
            scroll = tile_right + margin - self.strip_view_w
        return max(0.0, min(self.max_scroll(), scroll))

    def hit_test_tile(self, x: float, y: float, scroll: float) -> int | None:
        if not (self.strip_x <= x <= self.strip_x + self.strip_view_w
                and self.strip_y <= y <= self.strip_y + self.strip_h):
            return None
        step = self.tile_w + self.tile_gap
        local_x = (x - self.strip_x) + scroll
        if local_x < 0:
            return None
        idx = int(local_x // step)
        offset = local_x - idx * step
        if 0 <= idx < self.count and offset <= self.tile_w:
            return idx
        return None

    def point_in_platter(self, x: float, y: float) -> bool:
        return (self.platter_x <= x <= self.platter_x + self.platter_w
                and self.platter_y <= y <= self.platter_y + self.platter_h)


def compute_layout(
    count: int,
    monitor_width: int,
    *,
    has_duplicates: bool = False,
) -> SwitcherLayout:
    """Compute responsive geometry for the floating glass switcher."""
    n = max(1, int(count))
    mon_w = max(480, int(monitor_width))
    max_platter_w = min(int(mon_w * 0.86), 1160)
    max_strip_w = max(160, max_platter_w - 2 * PLATTER_PAD_X)

    if n <= 8 and mon_w >= 1100:
        tile_w, tile_h, icon_size, tile_gap = 100, 96, 64, 8
    elif n <= 11 and mon_w >= 900:
        tile_w, tile_h, icon_size, tile_gap = 88, 88, 56, 6
    else:
        tile_w, tile_h, icon_size, tile_gap = 80, 84, 52, 6

    label_h = TILE_SUBTITLE_LANE_H if has_duplicates else TILE_DOT_LANE_H

    strip_total_w = n * tile_w + max(0, n - 1) * tile_gap
    scrollable = strip_total_w > max_strip_w
    strip_view_w = max_strip_w if scrollable else strip_total_w

    platter_w = max(MIN_PLATTER_WIDTH, strip_view_w + 2 * PLATTER_PAD_X)
    platter_h = PLATTER_PAD_TOP + tile_h + label_h + FOOTER_GAP + FOOTER_HEIGHT + PLATTER_PAD_BOTTOM

    platter_x = float(SHADOW_SIDE)
    platter_y = float(SHADOW_TOP)
    strip_x = platter_x + (platter_w - strip_view_w) / 2.0
    strip_y = platter_y + PLATTER_PAD_TOP

    canvas_w = platter_w + 2 * SHADOW_SIDE
    canvas_h = platter_h + SHADOW_TOP + SHADOW_BOTTOM

    return SwitcherLayout(
        count=n,
        tile_w=tile_w,
        tile_h=tile_h,
        label_h=label_h,
        icon_size=icon_size,
        tile_gap=tile_gap,
        show_tile_subtitles=has_duplicates,
        strip_view_w=strip_view_w,
        strip_total_w=strip_total_w,
        strip_x=strip_x,
        strip_y=strip_y,
        platter_x=platter_x,
        platter_y=platter_y,
        platter_w=platter_w,
        platter_h=platter_h,
        canvas_w=canvas_w,
        canvas_h=canvas_h,
        scrollable=scrollable,
    )


def _svg_icon_pixbuf(key: str, size: int) -> GdkPixbuf.Pixbuf | None:
    spec = VECTOR_SVGS.get(key)
    if not spec:
        return None
    start, end, path = spec
    svg = (
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{size}" height="{size}" viewBox="0 0 32 32">'
        f'<linearGradient id="g" x2="0" y2="1"><stop stop-color="#{start}"/>'
        f'<stop offset="1" stop-color="#{end}"/></linearGradient>'
        f'<rect x="1" y="1" width="30" height="30" rx="7" fill="url(#g)"/>'
        f'<path d="{path}" stroke="white" stroke-width="1.8" stroke-linecap="round" '
        f'stroke-linejoin="round" fill="none"/></svg>'
    )
    try:
        loader = GdkPixbuf.PixbufLoader.new_with_type('svg')
        loader.set_size(size, size)
        loader.write(svg.encode('utf-8'))
        loader.close()
        return loader.get_pixbuf()
    except GLib.Error:
        return None


def _render_monogram_surface(label: str, size: int, scale: int) -> cairo.ImageSurface:
    px = max(16, size * scale)
    surf = cairo.ImageSurface(cairo.FORMAT_ARGB32, px, px)
    surf.set_device_scale(scale, scale)
    ctx = cairo.Context(surf)
    seed = sum((i + 1) * ord(ch) for i, ch in enumerate(label or 'A'))
    top, bot = FALLBACK_GRADIENTS[seed % len(FALLBACK_GRADIENTS)]
    pad = size * (1.0 / 32.0)
    side = size - 2 * pad
    rounded_rect(ctx, pad, pad, side, side, side * 0.23)
    grad = cairo.LinearGradient(0, pad, 0, pad + side)
    grad.add_color_stop_rgb(0, *_hex_rgb(top))
    grad.add_color_stop_rgb(1, *_hex_rgb(bot))
    ctx.set_source(grad)
    ctx.fill()

    letter = next((ch.upper() for ch in (label or '') if ch.isalnum()), 'A')
    layout = PangoCairo.create_layout(ctx)
    desc = Pango.FontDescription(f'Inter Bold {max(12, int(round(size * 0.44)))}px')
    layout.set_font_description(desc)
    layout.set_text(letter, -1)
    _, logical = layout.get_pixel_extents()
    ctx.set_source_rgba(1, 1, 1, 0.96)
    ctx.move_to((size - logical.width) / 2.0 - logical.x,
                (size - logical.height) / 2.0 - logical.y)
    PangoCairo.show_layout(ctx, layout)
    return surf


# Built-in LumenStep/GNUstep app IDs whose SSD header chip artwork is drawn
# directly by labwc from desktop/app-icons.h. Keep in sync with
# lm_match_builtin_ssd_icon_path().
BUILTIN_SSD_APP_IDS: frozenset[str] = frozenset({
    'lumensettings', 'systempreferences', 'org.lumenstep.settings',
    'lumeneditor', 'org.lumenstep.editor',
    'lumenassistant', 'org.lumenstep.assistant',
    'lumenterminal', 'org.lumenstep.terminal',
    'lumencalculator', 'org.lumenstep.calculator',
    'lumenlisten', 'lumenmusic', 'lumennowplaying', 'org.lumenstep.music',
    'lumenwatch', 'lumentv', 'org.lumenstep.tv',
    'lumenpreview', 'org.lumenstep.preview',
    'lumenreader', 'org.lumenstep.reader',
    'lumenrecorder', 'org.lumenstep.recorder',
    'lumenstore', 'org.lumenstep.store',
    'lumendictionary', 'org.lumenstep.dictionary',
    'lumenfonts', 'org.lumenstep.fonts',
    'lumenactivity', 'org.lumenstep.activity',
    'lumenchess', 'org.lumenstep.chess',
    'lumencamera', 'lumencapture', 'lumenclip', 'org.lumenstep.camera',
    'gallery', 'lumencontrols', 'org.lumenstep.controls',
    'lumenfiles', 'gworkspace', 'org.lumenstep.files',
    'lumencalendar', 'simpleagenda', 'org.lumenstep.calendar',
    'lumencontacts', 'addressmanager', 'org.lumenstep.contacts',
    'gnumail', 'lumenmail', 'org.lumenstep.mail',
    'projectcenter', 'org.lumenstep.projectcenter',
    'interfacebuilder', 'org.lumenstep.interface-builder', 'gorm', 'org.lumenstep.gorm',
})


def is_builtin_ssd_app(app_id: str) -> bool:
    return bool(app_id) and app_id.strip().casefold() in BUILTIN_SSD_APP_IDS


def sanitize_ssd_icon_key(raw: str) -> str:
    """Sanitize a window identifier for SSD icon filenames (matches lm_sanitize_icon_key)."""
    if not raw:
        return ''
    s = raw.lstrip('.')
    out: list[str] = []
    for ch in s:
        if len(out) >= 96:
            break
        o = ord(ch)
        if (ord('a') <= o <= ord('z')) or (ord('0') <= o <= ord('9')) or ch in '._-':
            out.append(ch)
        elif ord('A') <= o <= ord('Z'):
            out.append(ch.lower())
        else:
            out.append('_')
    return ''.join(out)


def _parse_net_wm_icon(cardinals, target_px: int = 36) -> cairo.ImageSurface | None:
    """Parse X11 _NET_WM_ICON cardinal data into a premultiplied Cairo ARGB32 surface."""
    if not cardinals:
        return None
    n = len(cardinals)
    idx = 0
    best: tuple[int, int, int] | None = None
    best_score: tuple[int, int] | None = None
    while idx + 2 <= n:
        w = int(cardinals[idx])
        h = int(cardinals[idx + 1])
        count = w * h
        if w <= 0 or h <= 0 or w > 1024 or h > 1024 or idx + 2 + count > n:
            break
        dim = max(w, h)
        # Prefer the smallest icon >= target_px; otherwise the largest available.
        score = (0, dim) if dim >= target_px else (1, -dim)
        if best_score is None or score < best_score:
            best_score = score
            best = (w, h, idx + 2)
        idx += 2 + count
    if best is None:
        return None
    w, h, start = best
    pixels = array('I')
    for val in cardinals[start:start + w * h]:
        argb = int(val) & 0xFFFFFFFF
        a = (argb >> 24) & 0xFF
        if a == 255:
            pixels.append(argb)
        elif a == 0:
            pixels.append(0)
        else:
            r = (((argb >> 16) & 0xFF) * a + 127) // 255
            g = (((argb >> 8) & 0xFF) * a + 127) // 255
            b = ((argb & 0xFF) * a + 127) // 255
            pixels.append((a << 24) | (r << 16) | (g << 8) | b)
    buf = bytearray(pixels.tobytes())
    return cairo.ImageSurface.create_for_data(buf, cairo.FORMAT_ARGB32, w, h, w * 4)


def _load_x11_net_wm_icon(xid: int, target_px: int = 36) -> cairo.ImageSurface | None:
    if xid <= 0 or not os.environ.get('DISPLAY'):
        return None
    dpy = None
    try:
        from Xlib import X, Xatom, display as xdisplay
        dpy = xdisplay.Display()
        atom = dpy.intern_atom('_NET_WM_ICON')
        win = dpy.create_resource_object('window', int(xid))
        prop = win.get_full_property(atom, Xatom.CARDINAL)
        if prop is None:
            prop = win.get_full_property(atom, X.AnyPropertyType)
        if prop is None or not prop.value:
            return None
        return _parse_net_wm_icon(prop.value, target_px=target_px)
    except Exception:
        return None
    finally:
        if dpy is not None:
            try:
                dpy.close()
            except Exception:
                pass


def _mute_inactive_surface(
    src: cairo.ImageSurface,
    saturation: float = 0.35,
    alpha_scale: float = 0.82,
) -> cairo.ImageSurface:
    """Desaturate and soften opacity of a premultiplied ARGB32 surface for unfocused chips."""
    src.flush()
    w = src.get_width()
    h = src.get_height()
    stride = src.get_stride()
    raw = array('I')
    raw.frombytes(bytes(src.get_data()))
    sat = max(0.0, min(1.0, float(saturation)))
    asc = max(0.0, min(1.0, float(alpha_scale)))
    out_px = array('I', [0] * len(raw))
    for i, px in enumerate(raw):
        a = (px >> 24) & 0xFF
        if a == 0:
            continue
        r = (px >> 16) & 0xFF
        g = (px >> 8) & 0xFF
        b = px & 0xFF
        # Luminance is linear in premultiplied RGB space.
        yp = 0.2126 * r + 0.7152 * g + 0.0722 * b
        na = max(0, min(255, int(round(a * asc))))
        nr = max(0, min(na, int(round((yp + (r - yp) * sat) * asc))))
        ng = max(0, min(na, int(round((yp + (g - yp) * sat) * asc))))
        nb = max(0, min(na, int(round((yp + (b - yp) * sat) * asc))))
        out_px[i] = (na << 24) | (nr << 16) | (ng << 8) | nb
    out = cairo.ImageSurface.create_for_data(bytearray(out_px.tobytes()), cairo.FORMAT_ARGB32, w, h, stride)
    sx, sy = src.get_device_scale()
    out.set_device_scale(sx, sy)
    return out


class AppResolver:
    """Resolve friendly display names and crisp cached Cairo icons for windows."""

    def __init__(self, desktop=None):
        self.desktop = desktop
        self._cache: dict[tuple[str, str, int, int], cairo.ImageSurface] = {}
        self._builtin_cf = {k.casefold(): (k, v) for k, v in BUILTIN_APPS.items()}
        self._desktop_map_cf = {k.casefold(): v for k, v in APP_ID_TO_DESKTOP.items()}
        self._headless_theme: Gtk.IconTheme | None = None

    def clear_cache(self) -> None:
        self._cache.clear()

    def _get_icon_theme(self) -> Gtk.IconTheme | None:
        if Gdk.Screen.get_default() is not None:
            theme = Gtk.IconTheme.get_default()
            if theme is not None:
                return theme
        if self._headless_theme is None:
            self._headless_theme = Gtk.IconTheme.new()
        return self._headless_theme

    def _catalog_apps(self) -> dict:
        launcher = getattr(self.desktop, 'launcher', None)
        catalog = getattr(launcher, 'catalog', None) if launcher else None
        return getattr(catalog, 'apps', {}) if catalog else {}

    def match_catalog_entry(self, ident: str, apps: dict, *, allow_fallback: bool) -> tuple[str | None, object | None]:
        if not ident:
            return None, None
        aid_cf = ident.casefold()

        # 1. Explicit desktop key, LumenStep built-in mapping and exact desktop file IDs.
        if ident in apps:
            return ident, apps[ident]
        mapped = self._desktop_map_cf.get(aid_cf)
        if mapped and mapped in apps:
            return mapped, apps[mapped]
        candidates = [
            f'{ident}.desktop',
            f'{ident.lower()}.desktop',
            f'org.lumenstep.{ident.lower().removeprefix("lumen")}.desktop',
        ]
        for key in candidates:
            if key in apps:
                return key, apps[key]

        # 2. Exact case-insensitive desktop stem match.
        for key, info in apps.items():
            if key.removesuffix('.desktop').casefold() == aid_cf:
                return key, info

        # 3. Exact StartupWMClass match (covers Chrome PWAs, Electron, XWayland apps).
        for key, info in apps.items():
            wm = _desktop_wm_class(info)
            if wm and wm.casefold() == aid_cf:
                return key, info

        # 4. Browser web-app ID match (bridges chrome-<id>-Default, crx_<id>, --app-id=<id>).
        web_id = _extract_webapp_id(ident)
        if web_id:
            for key, info in apps.items():
                if (
                    _extract_webapp_id(key) == web_id
                    or _extract_webapp_id(_desktop_wm_class(info)) == web_id
                    or _extract_webapp_id(_desktop_commandline(info)) == web_id
                ):
                    return key, info

        if not allow_fallback:
            return None, None

        # 5. Reverse-DNS tail stem match (e.g. org.xfce.mousepad <-> mousepad).
        tail_cf = ident.split('.')[-1].casefold()
        for key, info in apps.items():
            stem_cf = key.removesuffix('.desktop').casefold()
            stem_tail = stem_cf.split('.')[-1]
            if stem_cf == tail_cf or ('.' not in ident and stem_tail == aid_cf):
                return key, info

        # 6. Executable basename match, excluding browser web apps so regular
        # Chrome/Chromium windows never collide with installed PWA entries.
        for key, info in apps.items():
            if _is_webapp_desktop_entry(key, info):
                continue
            exe = (info.get_executable() or '').split('/')[-1].casefold()
            if exe and (exe == aid_cf or exe == tail_cf):
                return key, info

        return None, None

    def resolve_desktop_entry(self, app_id: str, instance: str = '') -> tuple[str | None, object | None]:
        """Resolve a window's app_id/instance to (desktop_file_id, Gio.AppInfo | None)."""
        apps = self._catalog_apps()
        inst = (instance or '').strip()
        aid = (app_id or '').strip()

        # On XWayland, WM_CLASS instance (e.g. crx_<id>) is more specific than class (Google-chrome).
        if apps and inst and inst.casefold() != aid.casefold():
            key, info = self.match_catalog_entry(inst, apps, allow_fallback=False)
            if key:
                return key, info

        if apps and aid:
            key, info = self.match_catalog_entry(aid, apps, allow_fallback=True)
            if key:
                return key, info

        if apps and inst and inst.casefold() != aid.casefold():
            key, info = self.match_catalog_entry(inst, apps, allow_fallback=True)
            if key:
                return key, info

        # Known built-in desktop ID even if not in catalog.apps (e.g. System Settings).
        mapped = self._desktop_map_cf.get(aid.casefold()) if aid else None
        if mapped:
            return mapped, apps.get(mapped)

        # Fallback lookup for NoDisplay=true desktop entries via Gio.DesktopAppInfo.
        desktop_cls = getattr(Gio, 'DesktopAppInfo', None)
        if desktop_cls is not None:
            for cand in filter(None, (inst, aid)):
                for fname in (f'{cand}.desktop', f'{cand.lower()}.desktop'):
                    try:
                        info = desktop_cls.new(fname)
                    except Exception:
                        info = None
                    if info is not None:
                        return fname, info

        return None, None

    def _find_desktop_app(self, app_id: str, instance: str = ''):
        return self.resolve_desktop_entry(app_id, instance)[1]

    def display_name(self, app_id: str, title: str = '', instance: str = '') -> str:
        # Check specific XWayland instance desktop match first (e.g. Chrome PWAs).
        if instance and instance.casefold() != (app_id or '').casefold():
            _, inst_info = self.resolve_desktop_entry('', instance)
            if inst_info and inst_info.get_display_name():
                return inst_info.get_display_name()
        if app_id in BUILTIN_APPS:
            return BUILTIN_APPS[app_id][0]
        if app_id and app_id.casefold() in self._builtin_cf:
            return self._builtin_cf[app_id.casefold()][1][0]
        catalog_apps = self._catalog_apps()
        if app_id in catalog_apps:
            cat_name = catalog_apps[app_id].get_display_name()
            if cat_name:
                return cat_name
        info = self._find_desktop_app(app_id, instance)
        if info:
            name = info.get_display_name()
            if name:
                return name
        names = getattr(getattr(self.desktop, 'global_menu', None), 'names', None) or {}
        if app_id in names:
            return names[app_id]
        if app_id:
            if _extract_webapp_id(app_id) and title and title.strip():
                return title.strip()[:32]
            parts = app_id.split('.')
            tail = parts[-1]
            if tail.lower() in ('py', 'sh', 'pl', 'rb', 'bin') and len(parts) >= 2:
                if title and title.strip():
                    return title.strip()[:32]
                tail = parts[-2]
            if tail.startswith('Lumen') and len(tail) > 5:
                tail = tail[5:]
            return tail[:1].upper() + tail[1:] if tail else 'Window'
        return (title or 'Window').strip()[:32]

    def icon_surface(self, app_id: str, app_name: str, size: int, scale: int = 1, instance: str = '') -> cairo.ImageSurface:
        scale = max(1, int(scale))
        cache_key = (app_id or app_name, instance or '', size, scale)
        cached = self._cache.get(cache_key)
        if cached is not None:
            return cached
        surf = self._build_icon_surface(app_id, app_name, size, scale, instance)
        if len(self._cache) > 96:
            self._cache.clear()
        self._cache[cache_key] = surf
        return surf

    def _pixbuf_to_surface(self, pixbuf: GdkPixbuf.Pixbuf, size: int, scale: int) -> cairo.ImageSurface:
        px = size * scale
        if pixbuf.get_width() != px or pixbuf.get_height() != px:
            pixbuf = pixbuf.scale_simple(px, px, GdkPixbuf.InterpType.BILINEAR)
        surf = cairo.ImageSurface(cairo.FORMAT_ARGB32, px, px)
        surf.set_device_scale(scale, scale)
        ctx = cairo.Context(surf)
        ctx.scale(1.0 / scale, 1.0 / scale)
        Gdk.cairo_set_source_pixbuf(ctx, pixbuf, 0, 0)
        ctx.paint()
        return surf

    def _load_theme_icon(self, icon_name: str, size: int, scale: int) -> cairo.ImageSurface | None:
        if not icon_name:
            return None
        theme = self._get_icon_theme()
        if theme is None:
            return None
        try:
            info = theme.lookup_icon_for_scale(
                icon_name, size, scale, Gtk.IconLookupFlags.FORCE_SIZE)
            if info:
                pb = info.load_icon()
                if pb:
                    return self._pixbuf_to_surface(pb, size, scale)
        except GLib.Error:
            return None
        return None

    def _load_gicon(self, gicon, size: int, scale: int) -> cairo.ImageSurface | None:
        if gicon is None:
            return None
        theme = self._get_icon_theme()
        if theme is None:
            return None
        try:
            info = theme.lookup_by_gicon_for_scale(
                gicon, size, scale, Gtk.IconLookupFlags.FORCE_SIZE)
            if info:
                pb = info.load_icon()
                if pb:
                    return self._pixbuf_to_surface(pb, size, scale)
        except GLib.Error:
            return None
        return None

    def _ssd_icon_candidates(
        self,
        desktop_key: str | None,
        desktop_info,
        app_id: str,
        instance: str,
        x_class: str,
    ) -> list[str]:
        raw: list[str] = []
        if desktop_info is not None:
            gicon = desktop_info.get_icon()
            if isinstance(gicon, Gio.ThemedIcon):
                raw.extend(gicon.get_names() or ())
        if desktop_key:
            stem = desktop_key.removesuffix('.desktop')
            raw.extend([stem, stem.lower(), stem.split('.')[-1].lower()])
        for ident in (app_id, instance, x_class):
            if not ident:
                continue
            cf = ident.casefold()
            if cf in self._builtin_cf:
                raw.append(self._builtin_cf[cf][1][1])
            raw.extend([ident, ident.lower(), ident.split('.')[-1].lower()])
        return list(dict.fromkeys(c for c in raw if c))

    def _load_symbolic_chip_pair(
        self,
        candidates: list[str],
        act_rgb: tuple[float, float, float],
        inact_rgb: tuple[float, float, float],
    ) -> tuple[cairo.ImageSurface, cairo.ImageSurface] | None:
        theme = self._get_icon_theme()
        if theme is None:
            return None
        sym_names: list[str] = []
        for name in candidates:
            if name.endswith('-symbolic'):
                sym_names.append(name)
            else:
                sym_names.append(f'{name}-symbolic')
        for sym_name in dict.fromkeys(sym_names):
            try:
                info = theme.lookup_icon_for_scale(
                    sym_name, 16, 2, Gtk.IconLookupFlags.FORCE_SIZE)
                if info is None or not info.is_symbolic():
                    continue
                pb_act, _ = info.load_symbolic(Gdk.RGBA(*act_rgb, 1.0), None, None, None)
                pb_inact, _ = info.load_symbolic(Gdk.RGBA(*inact_rgb, 1.0), None, None, None)
                if pb_act is None or pb_inact is None:
                    continue
            except GLib.Error:
                continue
            surfs: list[cairo.ImageSurface] = []
            for pb in (pb_act, pb_inact):
                if pb.get_width() != 32 or pb.get_height() != 32:
                    pb = pb.scale_simple(32, 32, GdkPixbuf.InterpType.BILINEAR)
                surf = cairo.ImageSurface(cairo.FORMAT_ARGB32, 64, 64)
                surf.set_device_scale(2.0, 2.0)
                ctx = cairo.Context(surf)
                ctx.set_operator(cairo.OPERATOR_SOURCE)
                ctx.set_source_rgba(0, 0, 0, 0)
                ctx.paint()
                ctx.set_operator(cairo.OPERATOR_OVER)
                ctx.translate(8.0, 8.0)
                ctx.scale(0.5, 0.5)
                Gdk.cairo_set_source_pixbuf(ctx, pb, 0, 0)
                ctx.paint()
                surf.flush()
                surfs.append(surf)
            return surfs[0], surfs[1]
        return None

    def render_ssd_chip_surfaces(
        self,
        app_id: str,
        instance: str = '',
        title: str = '',
        x_class: str = '',
        xid: int = 0,
        *,
        dark: bool = False,
    ) -> tuple[cairo.ImageSurface, cairo.ImageSurface, str]:
        """Render 64x64 (@2x, 32x32 logical) active/inactive SSD app chip overlays.

        Cascade:
          1. 'symbolic' — installed *-symbolic SVG tinted to tonal chip ink (16x16 logical).
          2. 'supplied' / 'x11' — real full-color icon inset at 18x18 (rx=4.5), softly
             desaturated and dimmed when inactive.
          3. 'monogram' — 13.5px Inter Bold uppercase initial in tonal chip ink.
        """
        if dark:
            act_rgb = (0xB5 / 255.0, 0xC5 / 255.0, 1.0)
            inact_rgb = (0xB8 / 255.0, 0xC5 / 255.0, 0xDB / 255.0)
        else:
            act_rgb = (0x28 / 255.0, 0x47 / 255.0, 0xC7 / 255.0)
            inact_rgb = (0x45 / 255.0, 0x52 / 255.0, 0x6A / 255.0)

        desktop_key, desktop_info = self.resolve_desktop_entry(app_id, instance or x_class)
        candidates = self._ssd_icon_candidates(desktop_key, desktop_info, app_id, instance, x_class)

        # Tier 1: real symbolic icon tinted to tonal chip ink.
        sym_pair = self._load_symbolic_chip_pair(candidates, act_rgb, inact_rgb)
        if sym_pair is not None:
            return sym_pair[0], sym_pair[1], 'symbolic'

        # Tier 2: real supplied full-color icon inset at 18x18 (rx=4.5).
        supplied: cairo.ImageSurface | None = None
        tier = 'supplied'
        if desktop_info is not None:
            supplied = self._load_gicon(desktop_info.get_icon(), 18, 2)
        if supplied is None:
            for cand in candidates:
                if cand.endswith('-symbolic'):
                    continue
                supplied = self._load_theme_icon(cand, 18, 2)
                if supplied is not None:
                    break
        if supplied is None and xid > 0:
            supplied = _load_x11_net_wm_icon(xid, target_px=36)
            if supplied is not None:
                tier = 'x11'

        if supplied is not None:
            surf_act = cairo.ImageSurface(cairo.FORMAT_ARGB32, 64, 64)
            surf_act.set_device_scale(2.0, 2.0)
            ctx = cairo.Context(surf_act)
            ctx.set_operator(cairo.OPERATOR_SOURCE)
            ctx.set_source_rgba(0, 0, 0, 0)
            ctx.paint()
            ctx.set_operator(cairo.OPERATOR_OVER)
            rounded_rect(ctx, 7.0, 7.0, 18.0, 18.0, 4.5)
            ctx.clip()
            sw = max(1, supplied.get_width())
            sh = max(1, supplied.get_height())
            ctx.translate(7.0, 7.0)
            ctx.scale(18.0 / float(sw), 18.0 / float(sh))
            # Ignore source device scale so the full bitmap fits 18x18 logical units.
            pat = cairo.SurfacePattern(supplied)
            pat.set_filter(cairo.FILTER_BEST)
            pat.set_matrix(cairo.Matrix())
            src_sx, src_sy = supplied.get_device_scale()
            if src_sx != 1.0 or src_sy != 1.0:
                ctx.scale(src_sx, src_sy)
            ctx.set_source(pat)
            ctx.paint()
            surf_act.flush()
            surf_inact = _mute_inactive_surface(surf_act, saturation=0.35, alpha_scale=0.82)
            return surf_act, surf_inact, tier

        # Tier 3: tonal 1-letter monogram fallback.
        label = self.display_name(app_id, title, instance or x_class)
        letter = next((ch.upper() for ch in (label or app_id or '') if ch.isalnum()), 'A')
        surfs: list[cairo.ImageSurface] = []
        for rgb in (act_rgb, inact_rgb):
            surf = cairo.ImageSurface(cairo.FORMAT_ARGB32, 64, 64)
            surf.set_device_scale(2.0, 2.0)
            ctx = cairo.Context(surf)
            ctx.set_operator(cairo.OPERATOR_SOURCE)
            ctx.set_source_rgba(0, 0, 0, 0)
            ctx.paint()
            ctx.set_operator(cairo.OPERATOR_OVER)
            layout = PangoCairo.create_layout(ctx)
            layout.set_font_description(Pango.FontDescription('Inter Bold 13.5px'))
            layout.set_text(letter, -1)
            ink, _ = layout.get_extents()
            scale_p = float(Pango.SCALE)
            ix, iy = ink.x / scale_p, ink.y / scale_p
            iw, ih = ink.width / scale_p, ink.height / scale_p
            ctx.set_source_rgb(*rgb)
            ctx.move_to(16.0 - iw / 2.0 - ix, 16.0 - ih / 2.0 - iy)
            PangoCairo.show_layout(ctx, layout)
            surf.flush()
            surfs.append(surf)
        return surfs[0], surfs[1], 'monogram'

    def _build_icon_surface(self, app_id: str, app_name: str, size: int, scale: int, instance: str = '') -> cairo.ImageSurface:
        # 1. Installed desktop catalog icon (covers third-party, Chrome PWAs & installed LumenStep apps).
        info = self._find_desktop_app(app_id, instance)
        if info:
            surf = self._load_gicon(info.get_icon(), size, scale)
            if surf is not None:
                return surf

        # 2. Built-in art.py Cairo icons for core LumenStep dock apps.
        builtin_key = None
        if app_id in BUILTIN_APPS:
            builtin_key = BUILTIN_APPS[app_id][1]
        elif app_id and app_id.casefold() in self._builtin_cf:
            builtin_key = self._builtin_cf[app_id.casefold()][1][1]
        elif info is not None:
            wm_cf = _desktop_wm_class(info).casefold()
            if wm_cf in self._builtin_cf:
                builtin_key = self._builtin_cf[wm_cf][1][1]

        if builtin_key in ('Store', 'Files', 'Calendar', 'Contacts', 'Mail', 'Controls'):
            px = size * scale
            surf = cairo.ImageSurface(cairo.FORMAT_ARGB32, px, px)
            surf.set_device_scale(scale, scale)
            ctx = cairo.Context(surf)
            ctx.scale(size / 52.0, size / 52.0)
            art.icon(ctx, builtin_key)
            return surf

        # 3. Crisp built-in vector SVG art for additional LumenStep & system apps.
        if builtin_key in VECTOR_SVGS:
            pb = _svg_icon_pixbuf(builtin_key, size * scale)
            if pb is not None:
                return self._pixbuf_to_surface(pb, size, scale)

        # 4. System icon theme lookup for Linux / GTK / Qt apps.
        candidates = []
        if builtin_key:
            candidates.append(builtin_key)
        if instance:
            candidates.extend([instance, instance.lower()])
        if app_id:
            candidates.extend([app_id, app_id.lower(), app_id.split('.')[-1].lower()])
        for candidate in dict.fromkeys(c for c in candidates if c):
            surf = self._load_theme_icon(candidate, size, scale)
            if surf is not None:
                return surf

        # 5. Graceful LumenStep gradient monogram squircle fallback.
        return _render_monogram_surface(app_name or app_id, size, scale)


def draw_switcher(
    ctx: cairo.Context,
    layout: SwitcherLayout,
    windows: list[dict],
    *,
    selected: int,
    anim_sel: float,
    scroll: float,
    hover: int | None,
    opacity: float,
    palette: dict,
    font_family: str,
    resolver: AppResolver,
    scale: int = 1,
) -> None:
    """Render the complete frosted-glass window switcher onto a transparent Cairo surface."""
    if not windows or opacity <= 0.001:
        return

    is_dark = palette.get('scheme') == 'dark'
    tinted = bool(palette.get('tinted'))
    accent_rgb = _rgb(palette.get('accent_outline') or palette.get('accent') or (23, 102, 216))
    fg_primary = _rgb(palette.get('fg_primary') or ((239, 243, 251) if is_dark else (22, 29, 44)))
    fg_secondary = _rgb(palette.get('fg_secondary') or ((168, 180, 204) if is_dark else (82, 95, 118)))

    ctx.save()
    # Subtle pop-in scale around platter center.
    pop = 0.96 + 0.04 * opacity
    cx = layout.platter_x + layout.platter_w / 2.0
    cy = layout.platter_y + layout.platter_h / 2.0
    if pop < 0.999:
        ctx.translate(cx, cy)
        ctx.scale(pop, pop)
        ctx.translate(-cx, -cy)

    px, py, pw, ph = layout.platter_x, layout.platter_y, layout.platter_w, layout.platter_h

    # 1. Silky multi-pass ambient + contact drop shadow (zero visible banding).
    shadow_steps = 14
    for s in range(shadow_steps, 0, -1):
        t = s / float(shadow_steps)
        spread = 2.0 + 24.0 * (t ** 1.25)
        dy = 1.5 + 17.0 * (t ** 1.35)
        falloff = math.exp(-3.1 * t * t)
        alpha = (0.048 if is_dark else 0.034) * falloff * opacity
        rounded_rect(ctx, px - spread * 0.52, py + dy - spread * 0.28,
                     pw + spread * 1.04, ph + spread * 0.88,
                     PLATTER_RADIUS + spread * 0.42)
        if is_dark:
            ctx.set_source_rgba(0.01, 0.02, 0.05, alpha)
        else:
            ctx.set_source_rgba(0.05, 0.09, 0.22, alpha)
        ctx.fill()

    # 2. Translucent frosted-glass platter fill.
    if is_dark:
        base_top = _mix((27, 33, 47), palette.get('card_bg', (27, 33, 47)), 0.70 if tinted else 0.30)
        base_bot = _mix((19, 24, 35), palette.get('window_bg', (19, 24, 35)), 0.70 if tinted else 0.30)
        top_a, bot_a = 0.95 * opacity, 0.92 * opacity
    else:
        base_top = _mix((251, 253, 255), palette.get('window_bg', (244, 246, 250)), 0.55 if tinted else 0.18)
        base_bot = _mix((238, 243, 252), palette.get('sidebar_bg', (230, 235, 243)), 0.65 if tinted else 0.30)
        top_a, bot_a = 0.96 * opacity, 0.94 * opacity

    rounded_rect(ctx, px, py, pw, ph, PLATTER_RADIUS)
    bg_grad = cairo.LinearGradient(0, py, 0, py + ph)
    bg_grad.add_color_stop_rgba(0.0, *_rgb(base_top), top_a)
    bg_grad.add_color_stop_rgba(1.0, *_rgb(base_bot), bot_a)
    ctx.set_source(bg_grad)
    ctx.fill()

    # 3. Inner luminous specular rim + crisp outer hairline edge.
    rounded_rect(ctx, px + 1.0, py + 1.0, pw - 2.0, ph - 2.0, PLATTER_RADIUS - 1.0)
    rim = cairo.LinearGradient(0, py, 0, py + ph)
    if is_dark:
        rim.add_color_stop_rgba(0.0, 1.0, 1.0, 1.0, 0.22 * opacity)
        rim.add_color_stop_rgba(0.45, 1.0, 1.0, 1.0, 0.08 * opacity)
        rim.add_color_stop_rgba(1.0, 1.0, 1.0, 1.0, 0.05 * opacity)
    else:
        rim.add_color_stop_rgba(0.0, 1.0, 1.0, 1.0, 0.92 * opacity)
        rim.add_color_stop_rgba(0.5, 1.0, 1.0, 1.0, 0.45 * opacity)
        rim.add_color_stop_rgba(1.0, 1.0, 1.0, 1.0, 0.28 * opacity)
    ctx.set_source(rim)
    ctx.set_line_width(1.2)
    ctx.stroke()

    rounded_rect(ctx, px + 0.5, py + 0.5, pw - 1.0, ph - 1.0, PLATTER_RADIUS - 0.5)
    if is_dark:
        ctx.set_source_rgba(0.0, 0.0, 0.0, 0.48 * opacity)
    else:
        ctx.set_source_rgba(0.08, 0.13, 0.25, 0.14 * opacity)
    ctx.set_line_width(1.0)
    ctx.stroke()

    # 4. Icon strip (clipped horizontally when scrollable).
    ctx.save()
    ctx.rectangle(layout.strip_x - 4, layout.strip_y - 6,
                  layout.strip_view_w + 8, layout.strip_h + 12)
    ctx.clip()

    # Animated gliding selection squircle with delicate accent glow.
    sel_x = layout.strip_x + anim_sel * (layout.tile_w + layout.tile_gap) - scroll
    sel_y = layout.strip_y
    sel_r = 18.0
    rounded_rect(ctx, sel_x - 2.0, sel_y - 2.0, layout.tile_w + 4.0, layout.tile_h + 4.0, sel_r + 2.0)
    ctx.set_source_rgba(*accent_rgb, (0.14 if is_dark else 0.09) * opacity)
    ctx.fill()

    rounded_rect(ctx, sel_x, sel_y, layout.tile_w, layout.tile_h, sel_r)
    if is_dark:
        ctx.set_source_rgba(1.0, 1.0, 1.0, 0.075 * opacity)
        ctx.fill_preserve()
        ctx.set_source_rgba(*accent_rgb, 0.21 * opacity)
        ctx.fill()
    else:
        ctx.set_source_rgba(1.0, 1.0, 1.0, 0.68 * opacity)
        ctx.fill_preserve()
        ctx.set_source_rgba(*accent_rgb, 0.10 * opacity)
        ctx.fill()

    # Crisp luminous accent ring around the selected tile.
    rounded_rect(ctx, sel_x + 0.8, sel_y + 0.8, layout.tile_w - 1.6, layout.tile_h - 1.6, sel_r - 0.8)
    ctx.set_source_rgba(*accent_rgb, (0.86 if is_dark else 0.78) * opacity)
    ctx.set_line_width(1.6)
    ctx.stroke()

    # Whisper-quiet hover tile wash (when pointer hovers over a non-selected tile).
    if hover is not None and 0 <= hover < len(windows) and hover != selected:
        hx = layout.tile_x(hover, scroll)
        rounded_rect(ctx, hx, sel_y, layout.tile_w, layout.tile_h, sel_r)
        if is_dark:
            ctx.set_source_rgba(1.0, 1.0, 1.0, 0.065 * opacity)
        else:
            ctx.set_source_rgba(0.06, 0.11, 0.24, 0.045 * opacity)
        ctx.fill()

    # Pre-count app names to know which tiles need mini disambiguation subtitles.
    app_names = [
        resolver.display_name(w.get('app_id', ''), w.get('title', ''), w.get('instance', ''))
        for w in windows
    ]
    counts = Counter(app_names)

    # Render each window tile.
    for i, win in enumerate(windows):
        tx = layout.tile_x(i, scroll)
        if tx + layout.tile_w < layout.strip_x - 12 or tx > layout.strip_x + layout.strip_view_w + 12:
            continue

        app_id = win.get('app_id', '')
        instance = win.get('instance', '')
        app_name = app_names[i]
        title = win.get('title', '')
        minimized = bool(win.get('minimized'))
        unresponsive = bool(win.get('unresponsive'))
        focused = bool(win.get('focused'))

        # Tactile lift on the highlighted tile; every icon shares the same centerline.
        has_dup_tag = layout.show_tile_subtitles and counts[app_name] > 1
        proximity = max(0.0, 1.0 - abs(anim_sel - i))
        icon_scale = 1.0 + 0.055 * proximity
        icon_sz = layout.icon_size
        icon_cx = tx + layout.tile_w / 2.0
        icon_cy = sel_y + layout.tile_h / 2.0

        # Delicate icon contact shadow.
        ctx.save()
        ctx.translate(icon_cx, icon_cy)
        ctx.scale(icon_scale, icon_scale)
        sh_alpha = (0.28 if is_dark else 0.16) * (0.6 if minimized else 1.0) * opacity
        rounded_rect(ctx, -icon_sz / 2.0 + 2, -icon_sz / 2.0 + 4.5,
                     icon_sz - 4, icon_sz - 4, icon_sz * 0.22)
        ctx.set_source_rgba(0.02, 0.04, 0.10, sh_alpha)
        ctx.fill()

        # Crisp app icon.
        surf = (group_icon(resolver, win['group'], icon_sz, scale) if win.get('group')
                else resolver.icon_surface(app_id, app_name, icon_sz, scale, instance))
        ctx.set_source_surface(surf, -icon_sz / 2.0, -icon_sz / 2.0)
        ctx.paint_with_alpha((0.52 if (minimized or unresponsive) else 1.0) * opacity)

        # Unresponsive crimson warning badge (takes precedence over minimized badge).
        if unresponsive:
            br = 8.5
            bx = icon_sz / 2.0 - br + 1.5
            by = icon_sz / 2.0 - br + 1.5
            ctx.new_sub_path()
            ctx.arc(bx, by, br + 1.2, 0, math.tau)
            ctx.set_source_rgba(*(base_bot[c] / 255.0 for c in range(3)), 0.95 * opacity)
            ctx.fill()
            ctx.new_sub_path()
            ctx.arc(bx, by, br, 0, math.tau)
            ctx.set_source_rgba(0.86, 0.22, 0.28, 0.98 * opacity)
            ctx.fill()
            ctx.set_source_rgba(1.0, 1.0, 1.0, 0.96 * opacity)
            ctx.set_line_width(1.8)
            ctx.set_line_cap(cairo.LINE_CAP_ROUND)
            ctx.move_to(bx, by - 3.6)
            ctx.line_to(bx, by + 0.6)
            ctx.stroke()
            ctx.new_sub_path()
            ctx.arc(bx, by + 3.4, 1.1, 0, math.tau)
            ctx.fill()
        elif minimized:
            br = 8.5
            bx = icon_sz / 2.0 - br + 1.5
            by = icon_sz / 2.0 - br + 1.5
            ctx.new_sub_path()
            ctx.arc(bx, by, br + 1.2, 0, math.tau)
            ctx.set_source_rgba(*(base_bot[c] / 255.0 for c in range(3)), 0.95 * opacity)
            ctx.fill()
            ctx.new_sub_path()
            ctx.arc(bx, by, br, 0, math.tau)
            ctx.set_source_rgba(0.95, 0.68, 0.16, 0.96 * opacity)
            ctx.fill()
            ctx.set_source_rgba(0.35, 0.19, 0.0, 0.92 * opacity)
            ctx.set_line_width(1.8)
            ctx.set_line_cap(cairo.LINE_CAP_ROUND)
            ctx.move_to(bx - 3.6, by)
            ctx.line_to(bx + 3.6, by)
            ctx.stroke()
        ctx.restore()

        # Subtle origin/active indicator dot below the tile squircle (echoes the dock running dot).
        if focused and not has_dup_tag:
            dot_y = sel_y + layout.tile_h + (13.0 if layout.show_tile_subtitles else 7.5)
            ctx.new_sub_path()
            ctx.arc(icon_cx, dot_y, 2.4, 0, math.tau)
            if i == selected:
                ctx.set_source_rgba(*accent_rgb, 0.95 * opacity)
            elif is_dark:
                ctx.set_source_rgba(1.0, 1.0, 1.0, 0.72 * opacity)
            else:
                ctx.set_source_rgba(0.16, 0.22, 0.36, 0.58 * opacity)
            ctx.fill()

        # Mini window-title subtitle in the dedicated lane below duplicate-app tiles.
        if has_dup_tag:
            sub = clean_window_subtitle(app_name, title, app_id)
            tag = short_tile_label(sub, title, f'#{i + 1}')
            p_layout = PangoCairo.create_layout(ctx)
            p_layout.set_font_description(Pango.FontDescription(f'{font_family} 11px'))
            p_layout.set_ellipsize(Pango.EllipsizeMode.END)
            p_layout.set_alignment(Pango.Alignment.CENTER)
            p_layout.set_width(int((layout.tile_w - 10) * Pango.SCALE))
            p_layout.set_text(tag, -1)
            ctx.set_source_rgba(*(fg_primary if i == selected else fg_secondary),
                                (0.94 if i == selected else 0.78) * opacity)
            ctx.move_to(tx + 5, sel_y + layout.tile_h + 6.0)
            PangoCairo.show_layout(ctx, p_layout)

    ctx.restore()

    # Subtle scroll chevrons when more tiles exist off-edge.
    if layout.scrollable:
        max_sc = layout.max_scroll()
        chev_y = layout.strip_y + layout.tile_h / 2.0
        ctx.set_line_width(2.0)
        ctx.set_line_cap(cairo.LINE_CAP_ROUND)
        ctx.set_line_join(cairo.LINE_JOIN_ROUND)
        if scroll > 2.0:
            ctx.set_source_rgba(*fg_secondary, 0.65 * opacity)
            lx = px + 11.5
            ctx.move_to(lx + 3.5, chev_y - 5.5)
            ctx.line_to(lx - 2.0, chev_y)
            ctx.line_to(lx + 3.5, chev_y + 5.5)
            ctx.stroke()
        if scroll < max_sc - 2.0:
            ctx.set_source_rgba(*fg_secondary, 0.65 * opacity)
            rx = px + pw - 11.5
            ctx.move_to(rx - 3.5, chev_y - 5.5)
            ctx.line_to(rx + 2.0, chev_y)
            ctx.line_to(rx - 3.5, chev_y + 5.5)
            ctx.stroke()

    # 5. Subtle hairline divider above the centered typography footer.
    strip_bottom = layout.strip_y + layout.strip_h
    div_y = strip_bottom + FOOTER_GAP * 0.45
    ctx.set_source_rgba(1.0, 1.0, 1.0, (0.08 if is_dark else 0.45) * opacity)
    ctx.set_line_width(1.0)
    ctx.move_to(px + 24, div_y + 0.5)
    ctx.line_to(px + pw - 24, div_y + 0.5)
    ctx.stroke()
    if not is_dark:
        ctx.set_source_rgba(0.08, 0.13, 0.25, 0.07 * opacity)
        ctx.move_to(px + 24, div_y - 0.5)
        ctx.line_to(px + pw - 24, div_y - 0.5)
        ctx.stroke()

    # 6. Centered App Name + Window Title typography footer.
    sel_idx = max(0, min(len(windows) - 1, selected))
    sel_win = windows[sel_idx]
    sel_app = app_names[sel_idx]
    sel_sub = clean_window_subtitle(sel_app, sel_win.get('title', ''), sel_win.get('app_id', ''))
    if sel_win.get('group'):
        sel_app = ' + '.join(resolver.display_name(m['app'], '') for m in sel_win['group'])
        sel_sub = 'Down to choose a window'
    sel_min = bool(sel_win.get('minimized'))
    sel_unresp = bool(sel_win.get('unresponsive'))

    footer_top = strip_bottom + FOOTER_GAP + 4
    text_w = max(120, pw - 44)

    # Primary line: App Name (Semibold).
    title_layout = PangoCairo.create_layout(ctx)
    title_layout.set_font_description(Pango.FontDescription(f'{font_family} SemiBold 15px'))
    title_layout.set_ellipsize(Pango.EllipsizeMode.END)
    title_layout.set_alignment(Pango.Alignment.CENTER)
    title_layout.set_width(int(text_w * Pango.SCALE))
    title_layout.set_text(sel_app, -1)
    _, title_ext = title_layout.get_pixel_extents()

    has_second = bool(sel_sub or sel_min or sel_unresp)
    primary_y = footer_top if has_second else footer_top + 10
    ctx.set_source_rgba(*fg_primary, 0.98 * opacity)
    ctx.move_to(px + (pw - text_w) / 2.0, primary_y)
    PangoCairo.show_layout(ctx, title_layout)

    # Secondary line: Window Title + optional Not Responding / Minimized pill.
    if has_second:
        sec_y = primary_y + max(20, title_ext.height) + 3
        badge_w = 0
        badge_gap = 0
        badge_layout = None
        if sel_unresp or sel_min:
            badge_layout = PangoCairo.create_layout(ctx)
            badge_layout.set_font_description(Pango.FontDescription(f'{font_family} SemiBold 10.5px'))
            badge_layout.set_text('Not Responding' if sel_unresp else 'Minimized', -1)
            _, b_ext = badge_layout.get_pixel_extents()
            badge_w = b_ext.width + 14
            badge_gap = 8 if sel_sub else 0

        sub_w = 0
        sub_layout = None
        if sel_sub:
            sub_layout = PangoCairo.create_layout(ctx)
            sub_layout.set_font_description(Pango.FontDescription(f'{font_family} 12.5px'))
            sub_layout.set_ellipsize(Pango.EllipsizeMode.END)
            avail = max(40, text_w - badge_w - badge_gap)
            sub_layout.set_width(int(avail * Pango.SCALE))
            sub_layout.set_text(sel_sub, -1)
            _, s_ext = sub_layout.get_pixel_extents()
            sub_w = min(avail, s_ext.width)

        total_w = sub_w + badge_gap + badge_w
        start_x = px + (pw - total_w) / 2.0

        if sub_layout is not None:
            ctx.set_source_rgba(*fg_secondary, 0.92 * opacity)
            ctx.move_to(start_x, sec_y)
            PangoCairo.show_layout(ctx, sub_layout)

        if badge_layout is not None:
            bx = start_x + sub_w + badge_gap
            by = sec_y + 1.0
            bh = 17.0
            rounded_rect(ctx, bx, by, badge_w, bh, bh / 2.0)
            if sel_unresp:
                if is_dark:
                    ctx.set_source_rgba(0.92, 0.27, 0.33, 0.24 * opacity)
                    ctx.fill()
                    ctx.set_source_rgba(1.0, 0.56, 0.60, 0.96 * opacity)
                else:
                    ctx.set_source_rgba(0.84, 0.18, 0.24, 0.14 * opacity)
                    ctx.fill()
                    ctx.set_source_rgba(0.72, 0.13, 0.19, 0.96 * opacity)
            elif is_dark:
                ctx.set_source_rgba(0.96, 0.72, 0.22, 0.20 * opacity)
                ctx.fill()
                ctx.set_source_rgba(0.98, 0.80, 0.36, 0.95 * opacity)
            else:
                ctx.set_source_rgba(0.85, 0.52, 0.04, 0.14 * opacity)
                ctx.fill()
                ctx.set_source_rgba(0.62, 0.34, 0.0, 0.95 * opacity)
            _, b_ext = badge_layout.get_pixel_extents()
            ctx.move_to(bx + (badge_w - b_ext.width) / 2.0, by + (bh - b_ext.height) / 2.0 - 0.5)
            PangoCairo.show_layout(ctx, badge_layout)

    ctx.restore()


class WindowSwitcher:
    """Connects to labwc's private switcher socket and renders the floating overlay."""

    def __init__(self, desktop, surface_factory):
        self.desktop = desktop
        self.resolver = AppResolver(desktop)
        self.sock: socket.socket | None = None
        self.io_watch: int | None = None
        self.reconnect_source: int | None = None
        self.rx_buf = b''

        self.windows: list[dict] = []
        self.live_windows: list[dict] = []
        self._pid_by_id: dict[int, int] = {}
        self._window_listeners: list = []
        self._snapshot_callbacks = []
        self._snapshot_timeout = None
        self.selected = 0
        self.active = -1
        self.output_name = ''
        self.hover: int | None = None

        self.layout: SwitcherLayout | None = None
        self.anim_sel = 0.0
        self.scroll = 0.0
        self.target_scroll = 0.0
        self.opacity = 0.0
        self.last_tick = 0.0
        self.anim_source: int | None = None
        self.delay_source: int | None = None
        self.session_active = False
        self._current_monitor = None
        self._sent_ssd_icons: dict[int, str] = {}
        self._rendered_ssd_stems: set[str] = set()

        self.window = surface_factory('switcher', Layer.Layer.OVERLAY, [])
        Layer.set_exclusive_zone(self.window, -1)
        Layer.set_keyboard_mode(self.window, Layer.KeyboardMode.NONE)
        self.window.set_app_paintable(True)
        self.window.set_decorated(False)
        self.window.set_resizable(False)

        self.area = Gtk.DrawingArea()
        self.area.add_events(
            Gdk.EventMask.POINTER_MOTION_MASK
            | Gdk.EventMask.LEAVE_NOTIFY_MASK
            | Gdk.EventMask.BUTTON_PRESS_MASK
            | Gdk.EventMask.SCROLL_MASK
            | Gdk.EventMask.SMOOTH_SCROLL_MASK
        )
        self.area.connect('draw', self._on_draw)
        self.area.connect('motion-notify-event', self._on_motion)
        self.area.connect('leave-notify-event', self._on_leave)
        self.area.connect('button-press-event', self._on_button_press)
        self.area.connect('scroll-event', self._on_scroll)
        self.window.add(self.area)
        self.area.show()

        self.arrangements = Arrangements(self, surface_factory)
        self.overview = SpatialOverview(self, surface_factory)
        self._connect()

    def _socket_path(self) -> Path | None:
        runtime = os.environ.get('XDG_RUNTIME_DIR')
        if not runtime:
            return None
        return Path(runtime) / 'lumen-switcher.sock'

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
        self._sent_ssd_icons.clear()
        self.send_command(f'tile_rtl {int(Gtk.Widget.get_default_direction() == Gtk.TextDirection.RTL)}')
        self.request_windows()
        self.rx_buf = b''
        self.io_watch = GLib.io_add_watch(
            s.fileno(),
            GLib.IOCondition.IN | GLib.IOCondition.HUP | GLib.IOCondition.ERR,
            self._on_socket_event,
        )
        return False

    def _disconnect(self, reconnect: bool = True) -> None:
        self.arrangements.hide()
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
        if getattr(self, 'overview', None) is not None:
            self.overview.shutdown()
        self._hide_now()
        self._disconnect(reconnect=False)

    def add_windows_listener(self, callback) -> None:
        if callback not in self._window_listeners:
            self._window_listeners.append(callback)
        if self.live_windows:
            callback(list(self.live_windows))

    def remove_windows_listener(self, callback):
        if callback in self._window_listeners:
            self._window_listeners.remove(callback)

    def snapshot_session(self, callback):
        # Logout can share an in-flight checkpoint request.
        self._snapshot_callbacks.append(callback)
        if len(self._snapshot_callbacks) > 1:
            return
        if self.send_command('session_windows'):
            self._snapshot_timeout = GLib.timeout_add(750, self._complete_snapshot, None)
        else:
            self._complete_snapshot(None)

    def _complete_snapshot(self, windows):
        if self._snapshot_timeout and windows is not None:
            GLib.source_remove(self._snapshot_timeout)
        self._snapshot_timeout = None
        callbacks, self._snapshot_callbacks = self._snapshot_callbacks, []
        for callback in callbacks:
            callback(windows)
        return False

    def send_command(self, line: str) -> bool:
        if self.sock is None:
            return False
        try:
            self.sock.sendall((line + '\n').encode('utf-8'))
            return True
        except OSError:
            self._disconnect(reconnect=True)
            return False

    def focus_view(self, view_id: int) -> bool:
        return bool(view_id) and self.send_command(f'focus_view {int(view_id)}')

    def minimize_view(self, view_id: int) -> bool:
        return bool(view_id) and self.send_command(f'minimize_view {int(view_id)}')

    def close_view(self, view_id: int) -> bool:
        return bool(view_id) and self.send_command(f'close_view {int(view_id)}')

    def request_windows(self) -> bool:
        return self.send_command('list_windows')

    def _ssd_icon_dir(self) -> Path | None:
        runtime = os.environ.get('XDG_RUNTIME_DIR')
        if not runtime:
            return None
        path = Path(runtime) / 'lumen-ssd-icons'
        try:
            path.mkdir(mode=0o700, parents=True, exist_ok=True)
            os.chmod(path, 0o700)
        except OSError:
            return None
        return path

    @staticmethod
    def _write_surface_atomic(surf: cairo.ImageSurface, dest: Path) -> bool:
        tmp = dest.with_name(f'.{dest.name}.{os.getpid()}.tmp')
        try:
            surf.write_to_png(str(tmp))
            os.replace(tmp, dest)
            return True
        except Exception:
            try:
                tmp.unlink(missing_ok=True)
            except OSError:
                pass
            return False

    def sync_ssd_icons(self, windows: list[dict] | None = None, *, force: bool = False) -> None:
        """Pre-render light/dark SSD chip overlays for 3rd-party windows and notify labwc."""
        if windows is None:
            windows = self.live_windows
        icon_dir = self._ssd_icon_dir()
        if icon_dir is None:
            return
        live_ids = {int(w.get('id') or 0) for w in windows if isinstance(w, dict)}
        for stale in list(self._sent_ssd_icons):
            if stale not in live_ids:
                del self._sent_ssd_icons[stale]

        for w in windows:
            if not isinstance(w, dict):
                continue
            wid = int(w.get('id') or 0)
            if wid <= 0:
                continue
            app_id = str(w.get('app_id') or '')
            if is_builtin_ssd_app(app_id):
                continue
            instance = str(w.get('instance') or '')
            title = str(w.get('title') or '')
            x_class = str(w.get('x_class') or '')
            xid = int(w.get('xid') or 0)

            if _extract_webapp_id(app_id) or _extract_webapp_id(instance):
                base_stem = sanitize_ssd_icon_key(instance or app_id) or f'win-{wid}'
            elif app_id:
                base_stem = sanitize_ssd_icon_key(app_id) or f'win-{wid}'
            else:
                base_stem = f'win-{wid}'

            stem = base_stem
            if not force and wid in self._sent_ssd_icons:
                prev_stem = self._sent_ssd_icons[wid]
                if prev_stem == base_stem or prev_stem.startswith(f'{base_stem}-x'):
                    stem = prev_stem

            def _files_present(s: str) -> bool:
                return all(
                    (icon_dir / f'{s}-{mode}-{state}.png').is_file()
                    for mode in ('light', 'dark')
                    for state in ('active', 'inactive')
                )

            if force or stem not in self._rendered_ssd_stems or not _files_present(stem):
                light_act, light_inact, tier = self.resolver.render_ssd_chip_surfaces(
                    app_id, instance, title, x_class, xid, dark=False,
                )
                dark_act, dark_inact, _ = self.resolver.render_ssd_chip_surfaces(
                    app_id, instance, title, x_class, xid, dark=True,
                )
                if tier == 'x11' and xid > 0:
                    stem = sanitize_ssd_icon_key(f'{base_stem}-x{xid}') or f'win-{wid}'
                ok = (
                    self._write_surface_atomic(light_act, icon_dir / f'{stem}-light-active.png')
                    and self._write_surface_atomic(light_inact, icon_dir / f'{stem}-light-inactive.png')
                    and self._write_surface_atomic(dark_act, icon_dir / f'{stem}-dark-active.png')
                    and self._write_surface_atomic(dark_inact, icon_dir / f'{stem}-dark-inactive.png')
                )
                if not ok:
                    continue
                self._rendered_ssd_stems.add(stem)

            if force or self._sent_ssd_icons.get(wid) != stem:
                if self.send_command(f'ssd_icon {wid} {stem}'):
                    self._sent_ssd_icons[wid] = stem

    def _on_socket_event(self, _fd, condition) -> bool:
        if self.sock is None:
            return False
        if condition & (GLib.IOCondition.HUP | GLib.IOCondition.ERR):
            self._hide_now()
            self._disconnect(reconnect=True)
            return False
        try:
            chunk = self.sock.recv(16384)
        except BlockingIOError:
            return True
        except OSError:
            self._hide_now()
            self._disconnect(reconnect=True)
            return False
        if not chunk:
            self._hide_now()
            self._disconnect(reconnect=True)
            return False
        self.rx_buf += chunk
        while b'\n' in self.rx_buf:
            raw_line, self.rx_buf = self.rx_buf.split(b'\n', 1)
            if raw_line:
                self._handle_message(raw_line)
        return True

    def _handle_message(self, raw_line: bytes) -> None:
        try:
            msg = json.loads(raw_line.decode('utf-8', 'replace'))
        except ValueError:
            return
        kind = msg.get('type')
        if kind == 'arrange':
            self.arrangements.update(msg)
        elif kind == 'hide':
            self._hide_now()
        elif kind == 'session' and isinstance(msg.get('windows'), list):
            for w in msg['windows']:
                if isinstance(w, dict):
                    wid = int(w.get('id') or 0)
                    wpid = int(w.get('pid') or 0)
                    if wid > 0 and wpid > 0:
                        self._pid_by_id[wid] = wpid
            for lw in self.live_windows:
                if isinstance(lw, dict):
                    wid = int(lw.get('id') or 0)
                    if wid in self._pid_by_id and not lw.get('pid'):
                        lw['pid'] = self._pid_by_id[wid]
            self._complete_snapshot(msg['windows'])
        elif kind == 'windows':
            windows = msg.get('windows')
            if isinstance(windows, list):
                live_ids = {int(w.get('id') or 0) for w in windows if isinstance(w, dict)}
                for stale_id in list(self._pid_by_id):
                    if stale_id not in live_ids:
                        del self._pid_by_id[stale_id]
                need_pid_refresh = False
                for w in windows:
                    if isinstance(w, dict):
                        wid = int(w.get('id') or 0)
                        wpid = int(w.get('pid') or 0)
                        if wid > 0 and wpid > 0:
                            self._pid_by_id[wid] = wpid
                        elif wid in self._pid_by_id:
                            w['pid'] = self._pid_by_id[wid]
                        elif wid > 0:
                            need_pid_refresh = True
                self.live_windows = windows
                if need_pid_refresh and not self._snapshot_callbacks:
                    self.send_command('session_windows')
                self.sync_ssd_icons(windows)
                for cb in list(self._window_listeners):
                    cb(list(windows))
        elif kind == 'show':
            windows = msg.get('windows')
            if not isinstance(windows, list) or not windows:
                self._hide_now()
                return
            self._show_state(
                windows,
                int(msg.get('selected', 0)),
                int(msg.get('active', -1)),
                str(msg.get('output') or ''),
            )

    def _current_appearance(self) -> tuple[dict, str]:
        appearance = getattr(getattr(self.desktop, 'settings', None), 'appearance', None)
        if appearance is not None:
            pal = appearance.effective_palette()
            font = getattr(appearance, '_state', {}).get('font_family') or DEFAULT_FONT_FAMILY
            return pal, font
        return compute_palette('light', DEFAULT_ACCENT, False), DEFAULT_FONT_FAMILY

    def _resolve_monitor(self, output_name: str):
        display = Gdk.Display.get_default()
        if display is None:
            return None, 1280
        n = display.get_n_monitors()
        chosen = self.desktop.monitor_for_output(output_name)
        if output_name and chosen is None:
            for i in range(n):
                mon = display.get_monitor(i)
                model = getattr(mon, 'get_model', lambda: None)() or ''
                if output_name == model or output_name in model:
                    chosen = mon
                    break
        if chosen is None:
            chosen = display.get_primary_monitor() or (display.get_monitor(0) if n > 0 else None)
        width = chosen.get_geometry().width if chosen else 1280
        return chosen, width

    def _show_state(self, windows: list[dict], selected: int, active: int, output_name: str) -> None:
        was_active = self.session_active
        self.session_active = True
        self.windows = windows
        self.selected = max(0, min(len(windows) - 1, selected))
        self.active = active
        self.output_name = output_name

        app_names = [
            self.resolver.display_name(w.get('app_id', ''), w.get('title', ''), w.get('instance', ''))
            for w in windows
        ]
        has_dups = any(c > 1 for c in Counter(app_names).values())
        mon, mon_w = self._resolve_monitor(output_name)
        if mon is not None and not self.window.get_visible() and mon is not self._current_monitor:
            Layer.set_monitor(self.window, mon)
            self._current_monitor = mon

        self.layout = compute_layout(len(windows), mon_w, has_duplicates=has_dups)
        if not was_active:
            # A quick Alt+Tab can finish before the delayed overlay appears.
            if self.desktop.layers:
                self.desktop.layers.send('panelDismiss')
            self.anim_sel = float(self.selected)
            self.scroll = self.layout.target_scroll_for(self.selected, 0.0)
            self.target_scroll = self.scroll
            self.hover = None
            self.opacity = 0.0
        else:
            self.target_scroll = self.layout.target_scroll_for(self.selected, self.scroll)

        self.area.set_size_request(self.layout.canvas_w, self.layout.canvas_h)
        self.window.resize(self.layout.canvas_w, self.layout.canvas_h)

        instant = ('LUMEN_SESSION_TEST' in os.environ
                   or 'LUMEN_SWITCHER_INSTANT' in os.environ
                   or was_active)
        if self.window.get_visible():
            self._start_anim()
            self.area.queue_draw()
        elif instant:
            self._cancel_delay()
            self._reveal()
        elif self.delay_source is None:
            self.delay_source = GLib.timeout_add(SHOW_DELAY_MS, self._reveal)

    def _cancel_delay(self) -> None:
        if self.delay_source is not None:
            GLib.source_remove(self.delay_source)
            self.delay_source = None

    def _reveal(self) -> bool:
        self.delay_source = None
        if not self.session_active or not self.windows:
            return False
        if 'LUMEN_SESSION_TEST' in os.environ or 'LUMEN_SWITCHER_INSTANT' in os.environ:
            self.opacity = 1.0
        if self.desktop.layers:
            self.desktop.layers.dialogs.switcher(self)
            return False
        self.window.show()
        self._start_anim()
        self.area.queue_draw()
        return False

    def _hide_now(self) -> None:
        if self.desktop.layers:
            self.desktop.layers.dialogs.hide('switcher')
        self.session_active = False
        self._cancel_delay()
        if self.anim_source is not None:
            GLib.source_remove(self.anim_source)
            self.anim_source = None
        self.hover = None
        self.opacity = 0.0
        if self.window.get_visible():
            self.window.hide()

    def _start_anim(self) -> None:
        if self.anim_source is None:
            self.last_tick = time.monotonic()
            self.anim_source = GLib.timeout_add(16, self._tick_anim)

    def _tick_anim(self) -> bool:
        if not self.session_active or not self.window.get_visible():
            self.anim_source = None
            return False
        now = time.monotonic()
        dt = max(0.001, min(0.05, now - self.last_tick))
        self.last_tick = now

        still_moving = False
        if self.opacity < 1.0:
            self.opacity = min(1.0, self.opacity + dt / 0.095)
            if self.opacity < 1.0:
                still_moving = True

        factor = 1.0 - math.exp(-dt * 26.0)
        sel_diff = self.selected - self.anim_sel
        if abs(sel_diff) > 0.004:
            self.anim_sel += sel_diff * factor
            still_moving = True
        else:
            self.anim_sel = float(self.selected)

        sc_diff = self.target_scroll - self.scroll
        if abs(sc_diff) > 0.35:
            self.scroll += sc_diff * factor
            still_moving = True
        else:
            self.scroll = self.target_scroll

        self.area.queue_draw()
        if not still_moving:
            self.anim_source = None
            return False
        return True

    def _set_cursor(self, name: str) -> None:
        gdk_win = self.window.get_window()
        if gdk_win is None:
            return
        cursor = Gdk.Cursor.new_from_name(gdk_win.get_display(), name)
        gdk_win.set_cursor(cursor)

    def _on_motion(self, _widget, event) -> bool:
        if not self.layout or not self.session_active:
            return False
        idx = self.layout.hit_test_tile(event.x, event.y, self.scroll)
        if idx != self.hover:
            self.hover = idx
            self._set_cursor('pointer' if idx is not None else 'default')
            self.area.queue_draw()
        return True

    def _on_leave(self, _widget, _event) -> bool:
        if self.hover is not None:
            self.hover = None
            self._set_cursor('default')
            self.area.queue_draw()
        return True

    def _on_button_press(self, _widget, event) -> bool:
        if not self.layout or not self.session_active:
            return False
        idx = self.layout.hit_test_tile(event.x, event.y, self.scroll)
        if idx is not None:
            if event.button == 1:
                self.send_command(f'commit {idx}')
            elif event.button == 2:
                self.send_command(f'close {idx}')
            return True
        if not self.layout.point_in_platter(event.x, event.y):
            self.send_command('cancel')
        return True

    def _on_scroll(self, _widget, event) -> bool:
        if not self.session_active:
            return False
        delta = 0
        if event.direction == Gdk.ScrollDirection.UP or event.direction == Gdk.ScrollDirection.LEFT:
            delta = -1
        elif event.direction == Gdk.ScrollDirection.DOWN or event.direction == Gdk.ScrollDirection.RIGHT:
            delta = 1
        elif event.direction == Gdk.ScrollDirection.SMOOTH:
            ok, dx, dy = event.get_scroll_deltas()
            if ok:
                axis = dx if abs(dx) > abs(dy) else dy
                if axis > 0.15:
                    delta = 1
                elif axis < -0.15:
                    delta = -1
        if delta != 0:
            self.send_command(f'step {delta}')
        return True

    def _on_draw(self, widget, ctx: cairo.Context) -> bool:
        ctx.set_operator(cairo.OPERATOR_SOURCE)
        ctx.set_source_rgba(0, 0, 0, 0)
        ctx.paint()
        ctx.set_operator(cairo.OPERATOR_OVER)
        if not self.layout or not self.windows:
            return True
        palette, font_family = self._current_appearance()
        scale = widget.get_scale_factor() or 1
        draw_switcher(
            ctx,
            self.layout,
            self.windows,
            selected=self.selected,
            anim_sel=self.anim_sel,
            scroll=self.scroll,
            hover=self.hover,
            opacity=max(0.01, self.opacity),
            palette=palette,
            font_family=font_family,
            resolver=self.resolver,
            scale=scale,
        )
        return True


# ---------------------------------------------------------------------------
# Spatial Overview (Super+Tab / 3-finger swipe up) — GTK & AppKit shared model
# ---------------------------------------------------------------------------

OVERVIEW_SPATIAL_SLOW = (24.0, 0.82)
OVERVIEW_DRAG_THRESHOLD = 6.0
OVERVIEW_MAX_WORKSPACES = 8


def _overview_reduced_motion() -> bool:
    env = os.environ.get('LUMEN_REDUCED_MOTION', '')
    if env and env.lower() not in ('0', 'no', 'false'):
        return True
    rt = os.environ.get('XDG_RUNTIME_DIR')
    if rt and (Path(rt) / 'lumen-reduced-motion').exists():
        return True
    settings = Gtk.Settings.get_default()
    if settings is not None:
        try:
            if not settings.get_property('gtk-enable-animations'):
                return True
        except Exception:
            pass
    return False


class _OverviewSpring:
    """Analytical damped harmonic oscillator for spatialSlow (omega=24, zeta=0.82)."""

    def __init__(self, value: float = 0.0, spec: tuple[float, float] = OVERVIEW_SPATIAL_SLOW, quantum: float = 0.004):
        self.value = float(value)
        self.velocity = 0.0
        self.destination = float(value)
        self.omega, self.damping = float(spec[0]), float(spec[1])
        self.quantum = float(quantum)
        self.updated = time.monotonic()
        self.active = False

    def target(self, dest: float, *, reduced: bool = False) -> None:
        now = time.monotonic()
        if self.active:
            self.advance(now)
        self.destination = float(dest)
        self.updated = now
        if reduced:
            self.value = self.destination
            self.velocity = 0.0
            self.active = False
            return
        self.active = (
            abs(self.value - self.destination) >= self.quantum
            or abs(self.velocity) >= self.quantum * max(10.0, self.omega)
        )
        if not self.active:
            self.value = self.destination
            self.velocity = 0.0

    def advance(self, now: float | None = None) -> bool:
        if not self.active:
            return False
        t_now = time.monotonic() if now is None else now
        dt = max(0.0, min(0.1, t_now - self.updated))
        self.updated = t_now
        if dt == 0.0:
            return True
        w, z = self.omega, self.damping
        x0 = self.value - self.destination
        v0 = self.velocity
        if z < 1.0 - 1e-6:
            wd = w * math.sqrt(1.0 - z * z)
            e = math.exp(-z * w * dt)
            c = math.cos(wd * dt)
            sn = math.sin(wd * dt)
            c2 = (v0 + z * w * x0) / wd
            x = e * (x0 * c + c2 * sn)
            v = e * ((c2 * wd - z * w * x0) * c - (x0 * wd + z * w * c2) * sn)
        elif z <= 1.0 + 1e-6:
            e = math.exp(-w * dt)
            c2 = v0 + w * x0
            x = e * (x0 + c2 * dt)
            v = e * (v0 - w * c2 * dt)
        else:
            root = math.sqrt(z * z - 1.0)
            r1 = -w * (z - root)
            r2 = -w * (z + root)
            c2 = (v0 - r1 * x0) / (r2 - r1)
            c1 = x0 - c2
            x = c1 * math.exp(r1 * dt) + c2 * math.exp(r2 * dt)
            v = c1 * r1 * math.exp(r1 * dt) + c2 * r2 * math.exp(r2 * dt)
        self.value = self.destination + x
        self.velocity = v
        if abs(x) < self.quantum and abs(v) < self.quantum * max(10.0, w):
            self.value = self.destination
            self.velocity = 0.0
            self.active = False
        return self.active


def _point_in_rect(px: float, py: float, r: list[float] | tuple[float, float, float, float]) -> bool:
    return r[0] <= px <= r[0] + r[2] and r[1] <= py <= r[1] + r[3]


def _overview_ws_name(workspaces: list[dict], index: int) -> str:
    if 0 <= index < len(workspaces):
        name = str(workspaces[index].get('name') or '').strip()
        if name:
            return name
    return f'Desk {index + 1}'


def filter_overview_windows(
    windows: list[dict],
    workspaces: list[dict],
    *,
    active_workspace: int,
    query: str,
    resolver: AppResolver,
) -> list[dict]:
    """Filter and group windows for Spatial Overview (active desk or cross-desk search)."""
    q = (query or '').strip().casefold()
    eligible: list[dict] = []
    for raw_idx, w in enumerate(windows or ()):
        if not isinstance(w, dict):
            continue
        if w.get('transient') or int(w.get('parent_id') or 0) != 0 or w.get('pip'):
            continue
        win_ws = int(w.get('workspace', 0))
        omni = bool(w.get('omnipresent'))
        app_id = str(w.get('app_id') or '')
        instance = str(w.get('instance') or '')
        title = str(w.get('title') or '')
        app_name = resolver.display_name(app_id, title, instance)
        subtitle = clean_window_subtitle(app_name, title, app_id)
        if q:
            hay = f'{title} {app_name} {app_id}'.casefold()
            if q not in hay:
                continue
        elif win_ws != active_workspace and not omni:
            continue
        eligible.append({
            'id': int(w.get('id') or 0),
            'app_id': app_id,
            'instance': instance,
            'title': title or app_name,
            'app_name': app_name,
            'subtitle': subtitle,
            'workspace': win_ws,
            'workspace_name': _overview_ws_name(workspaces, win_ws),
            'omnipresent': omni,
            'cross_workspace': bool(q and win_ws != active_workspace and not omni),
            'minimized': bool(w.get('minimized')),
            'maximized': bool(w.get('maximized')),
            'fullscreen': bool(w.get('fullscreen')),
            'focused': bool(w.get('focused')),
            'unresponsive': bool(w.get('unresponsive')),
            'group_id': int(w.get('group_id') or 0),
            'cell': int(w.get('cell') or 0),
            'tile_layout': int(w.get('tile_layout') or 0),
            '_order': raw_idx,
        })

    if q:
        eligible.sort(key=lambda it: (0 if (it['workspace'] == active_workspace or it['omnipresent']) else 1,
                                      it['workspace'], it['_order']))

    # Keep tiled siblings sharing a non-zero group_id contiguous and sorted by cell.
    ordered: list[dict] = []
    seen_groups: dict[tuple[int, int], list[dict]] = {}
    group_order: list[tuple[int, int] | dict] = []
    for it in eligible:
        gid = it['group_id']
        if gid > 0:
            key = (it['workspace'], gid)
            if key not in seen_groups:
                seen_groups[key] = []
                group_order.append(key)
            seen_groups[key].append(it)
        else:
            group_order.append(it)

    for entry in group_order:
        if isinstance(entry, tuple):
            members = sorted(seen_groups[entry], key=lambda m: (m['cell'], m['_order']))
            size = len(members)
            for pos, m in enumerate(members):
                m.pop('_order', None)
                m['group_size'] = size
                m['group_pos'] = pos
                ordered.append(m)
        else:
            entry.pop('_order', None)
            entry['group_size'] = 1
            entry['group_pos'] = 0
            ordered.append(entry)
    return ordered


def compute_overview_layout(
    items: list[dict],
    workspaces: list[dict],
    monitor_w: int,
    monitor_h: int,
    *,
    max_workspaces: int = OVERVIEW_MAX_WORKSPACES,
    tile_pairs=None,
) -> dict:
    """Compute responsive geometry for the Workspace Strip, Search bar, and card grid."""
    mw = max(640, int(monitor_w))
    mh = max(480, int(monitor_h))

    ws_list = list(workspaces or [{'index': 0, 'name': 'Desk 1', 'windows': len(items)}])
    pill_h = 38.0
    pill_gap = 10.0
    strip_y = 48.0
    strip_pad_x = 12.0

    est_ws_widths = [max(108.0, min(184.0, 74.0 + len(_overview_ws_name(ws_list, i)) * 7.8))
                     for i in range(len(ws_list))]
    new_label_w = 148.0
    max_strip_inner = max(280.0, mw - 96.0)
    raw_total = sum(est_ws_widths) + new_label_w + pill_gap * len(ws_list)
    scale_x = min(1.0, max_strip_inner / raw_total) if raw_total > 0 else 1.0
    ws_widths = [max(68.0, w * scale_x) for w in est_ws_widths]
    new_w = max(92.0, new_label_w * scale_x)

    inner_w = sum(ws_widths) + new_w + pill_gap * len(ws_list)
    strip_w = inner_w + 2.0 * strip_pad_x
    strip_x = (mw - strip_w) / 2.0

    pill_rects: list[list[float]] = []
    cx = strip_x + strip_pad_x
    for pw in ws_widths:
        pill_rects.append([round(cx, 1), round(strip_y, 1), round(pw, 1), pill_h])
        cx += pw + pill_gap
    new_pill_rect = [round(cx, 1), round(strip_y, 1), round(new_w, 1), pill_h]
    strip_rect = [round(strip_x, 1), round(strip_y - 6.0, 1), round(strip_w, 1), pill_h + 12.0]

    search_w = min(460.0, max(260.0, mw - 96.0))
    search_h = 40.0
    search_rect = [round((mw - search_w) / 2.0, 1), 104.0, round(search_w, 1), search_h]

    side_pad = max(48.0, round(mw * 0.055))
    grid_top = 166.0
    grid_bottom = mh - 128.0
    grid_w = max(320.0, mw - 2.0 * side_pad)
    grid_h = max(200.0, grid_bottom - grid_top)
    grid_rect = [round(side_pad, 1), round(grid_top, 1), round(grid_w, 1), round(grid_h, 1)]

    n = len(items)
    if n == 0:
        return {
            'canvas_w': mw,
            'canvas_h': mh,
            'strip_rect': strip_rect,
            'pill_rects': pill_rects,
            'new_pill_rect': new_pill_rect,
            'new_pill_enabled': len(ws_list) < max_workspaces,
            'search_rect': search_rect,
            'grid_rect': grid_rect,
            'card_rects': [],
            'close_rects': [],
            'group_boxes': [],
            'cols': 1,
        }

    # Build contiguous tile-pair runs so paired siblings stay together on one row.
    runs: list[list[int]] = []
    idx = 0
    while idx < n:
        gid = int(items[idx].get('group_id') or 0)
        ws_i = int(items[idx].get('workspace') or 0)
        if gid > 0:
            run = [idx]
            idx += 1
            while (idx < n and int(items[idx].get('group_id') or 0) == gid
                   and int(items[idx].get('workspace') or 0) == ws_i):
                run.append(idx)
                idx += 1
            runs.append(run)
        else:
            runs.append([idx])
            idx += 1

    card_gap = 24.0
    row_gap = 28.0
    max_cols = min(4, max(1, int((grid_w + card_gap) // (220.0 + card_gap))))
    if n == 1:
        cols = 1
    elif n == 2:
        cols = min(2, max_cols)
    elif n <= 4:
        cols = min(2 if mw < 1180 else n, max_cols)
    elif n <= 6:
        cols = min(3, max_cols)
    else:
        cols = max_cols

    def pack_rows(col_limit: int) -> list[list[int]]:
        rows: list[list[int]] = []
        cur: list[int] = []
        for run in runs:
            if len(run) <= col_limit:
                if cur and len(cur) + len(run) > col_limit:
                    rows.append(cur)
                    cur = []
                cur.extend(run)
            else:
                for item_idx in run:
                    if len(cur) >= col_limit:
                        rows.append(cur)
                        cur = []
                    cur.append(item_idx)
        if cur:
            rows.append(cur)
        return rows

    rows = pack_rows(cols)
    num_rows = max(1, len(rows))
    max_row_len = max(len(r) for r in rows)
    avail_cw = (grid_w - (max_row_len - 1) * card_gap) / max_row_len
    avail_ch = (grid_h - (num_rows - 1) * row_gap) / num_rows

    card_w = min(380.0 if n <= 2 else 340.0, max(180.0, avail_cw))
    card_h = min(250.0 if n <= 2 else 224.0, max(136.0, avail_ch))
    # Maintain a pleasing ~1.48 card aspect ratio.
    if card_w / card_h > 1.62:
        card_w = card_h * 1.56
    elif card_h / card_w > 0.78:
        card_h = card_w * 0.70

    total_grid_h = num_rows * card_h + (num_rows - 1) * row_gap
    y0 = grid_top + max(0.0, (grid_h - total_grid_h) / 2.0)

    card_rects: list[list[float]] = [[0.0, 0.0, 0.0, 0.0]] * n
    close_rects: list[list[float]] = [[0.0, 0.0, 0.0, 0.0]] * n
    group_boxes: list[dict] = []

    for r_idx, row in enumerate(rows):
        row_w = len(row) * card_w + (len(row) - 1) * card_gap
        rx = grid_rect[0] + max(0.0, (grid_w - row_w) / 2.0)
        ry = y0 + r_idx * (card_h + row_gap)
        for pos, item_idx in enumerate(row):
            cx_card = round(rx + pos * (card_w + card_gap), 1)
            cy_card = round(ry, 1)
            cw = round(card_w, 1)
            ch = round(card_h, 1)
            card_rects[item_idx] = [cx_card, cy_card, cw, ch]
            close_rects[item_idx] = [round(cx_card + cw - 34.0, 1), round(cy_card + 9.0, 1), 24.0, 24.0]

        # Emit shared visual container box for adjacent tiled siblings on the same row.
        i = 0
        while i < len(row):
            idx_a = row[i]
            gid = int(items[idx_a].get('group_id') or 0)
            ws_a = int(items[idx_a].get('workspace') or 0)
            if gid > 0:
                j = i + 1
                while (j < len(row)
                       and int(items[row[j]].get('group_id') or 0) == gid
                       and int(items[row[j]].get('workspace') or 0) == ws_a):
                    j += 1
                if j - i >= 2:
                    r0 = card_rects[row[i]]
                    rl = card_rects[row[j - 1]]
                    pad = 10.0
                    gx = round(r0[0] - pad, 1)
                    gy = round(r0[1] - pad - 26.0, 1)
                    gw = round((rl[0] + rl[2]) - r0[0] + 2.0 * pad, 1)
                    gh = round(r0[3] + 2.0 * pad + 26.0, 1)
                    is_pinned = False
                    if tile_pairs is not None and hasattr(tile_pairs, 'is_live_group_pinned'):
                        try:
                            is_pinned = bool(tile_pairs.is_live_group_pinned(gid, workspace=ws_a))
                        except Exception:
                            is_pinned = False
                    group_boxes.append({
                        'x': gx,
                        'y': gy,
                        'w': gw,
                        'h': gh,
                        'group_id': gid,
                        'workspace': ws_a,
                        'label': 'Paired' if (j - i) == 2 else 'Tiled Group',
                        'pinned': is_pinned,
                        'pin_label': 'Pinned ✓' if is_pinned else 'Pin Pair',
                        'pin_rect': [round(gx + gw - 88.0, 1), round(gy + 4.0, 1), 78.0, 22.0],
                    })
                i = j
            else:
                i += 1

    return {
        'canvas_w': mw,
        'canvas_h': mh,
        'strip_rect': strip_rect,
        'pill_rects': pill_rects,
        'new_pill_rect': new_pill_rect,
        'new_pill_enabled': len(ws_list) < max_workspaces,
        'search_rect': search_rect,
        'grid_rect': grid_rect,
        'card_rects': card_rects,
        'close_rects': close_rects,
        'group_boxes': group_boxes,
        'cols': max(1, max_row_len),
    }


def _draw_overview_badge(
    ctx: cairo.Context,
    text: str,
    x: float,
    y: float,
    bg: tuple[float, float, float, float],
    fg: tuple[float, float, float, float],
    font_family: str,
) -> float:
    layout = PangoCairo.create_layout(ctx)
    layout.set_font_description(Pango.FontDescription(f'{font_family} SemiBold 10.5px'))
    layout.set_text(text, -1)
    _, ext = layout.get_pixel_extents()
    bw = ext.width + 12.0
    bh = 18.0
    rounded_rect(ctx, x, y, bw, bh, bh / 2.0)
    ctx.set_source_rgba(*bg)
    ctx.fill()
    ctx.set_source_rgba(*fg)
    ctx.move_to(x + (bw - ext.width) / 2.0 - ext.x, y + (bh - ext.height) / 2.0 - ext.y)
    PangoCairo.show_layout(ctx, layout)
    return bw


def draw_overview(
    ctx: cairo.Context,
    layout: dict,
    items: list[dict],
    workspaces: list[dict],
    *,
    active_workspace: int = 0,
    selected: int = 0,
    hover_card: int | None = None,
    hover_close: int | None = None,
    hover_pill: int | str | None = None,
    hover_pin_group: int | None = None,
    drop_pill: int | str | None = None,
    drag_state: dict | None = None,
    query: str = '',
    opacity: float = 1.0,
    scale_factor: int = 1,
    palette: dict,
    font_family: str,
    resolver: AppResolver,
) -> None:
    """Render Spatial Overview (Workspace Strip, Search bar, tile groups, window cards)."""
    if opacity <= 0.005:
        return
    mw = float(layout['canvas_w'])
    mh = float(layout['canvas_h'])
    is_dark = palette.get('scheme') == 'dark'
    tinted = bool(palette.get('tinted'))
    accent_rgb = _rgb(palette.get('accent_outline') or palette.get('accent') or (66, 99, 235))
    accent_fill = _rgb(palette.get('accent') or (66, 99, 235))
    fg_primary = _rgb(palette.get('fg_primary') or ((232, 237, 246) if is_dark else (32, 43, 67)))
    fg_secondary = _rgb(palette.get('fg_secondary') or ((184, 197, 219) if is_dark else (69, 82, 106)))
    card_bg = _rgb(palette.get('card_bg') or ((36, 41, 53) if is_dark else (255, 255, 255)))
    card_border = _rgb(palette.get('card_border') or ((55, 63, 82) if is_dark else (203, 210, 224)))
    win_bg = _rgb(palette.get('window_bg') or ((23, 26, 33) if is_dark else (246, 248, 252)))

    # 1. Backdrop scrim
    if is_dark:
        scrim = _mix((11, 15, 24), palette.get('window_bg', (23, 26, 33)), 0.55 if tinted else 0.25)
        ctx.set_source_rgba(*_rgb(scrim), 0.85 * opacity)
    else:
        scrim = _mix((226, 232, 244), palette.get('window_bg', (246, 248, 252)), 0.55 if tinted else 0.30)
        ctx.set_source_rgba(*_rgb(scrim), 0.88 * opacity)
    ctx.rectangle(0, 0, mw, mh)
    ctx.fill()

    # Subtle reveal scale around screen center.
    ctx.save()
    pop = 0.965 + 0.035 * opacity
    if pop < 0.999:
        ctx.translate(mw / 2.0, mh / 2.0)
        ctx.scale(pop, pop)
        ctx.translate(-mw / 2.0, -mh / 2.0)

    # 2. Top Workspace Strip container + live workspace pills
    sx, sy, sw, sh = layout['strip_rect']
    rounded_rect(ctx, sx, sy + 5.0, sw, sh, 16.0)
    ctx.set_source_rgba(0.02, 0.04, 0.10, (0.34 if is_dark else 0.11) * opacity)
    ctx.fill()
    rounded_rect(ctx, sx, sy, sw, sh, 16.0)
    ctx.set_source_rgba(*card_bg, (0.90 if is_dark else 0.92) * opacity)
    ctx.fill_preserve()
    ctx.set_source_rgba(*card_border, 0.85 * opacity)
    ctx.set_line_width(1.0)
    ctx.stroke()

    ws_list = list(workspaces or [{'index': 0, 'name': 'Desk 1', 'windows': len(items)}])
    for i, rect in enumerate(layout['pill_rects']):
        px, py, pw, ph = rect
        is_active = (i == active_workspace)
        is_hover = (hover_pill == i)
        is_drop = (drop_pill == i)
        rounded_rect(ctx, px, py, pw, ph, 11.0)
        if is_drop:
            ctx.set_source_rgba(*accent_fill, (0.34 if is_dark else 0.22) * opacity)
        elif is_active:
            ctx.set_source_rgba(*accent_fill, (0.24 if is_dark else 0.15) * opacity)
        elif is_hover:
            ctx.set_source_rgba(*fg_primary, (0.11 if is_dark else 0.06) * opacity)
        else:
            ctx.set_source_rgba(*fg_primary, (0.04 if is_dark else 0.025) * opacity)
        ctx.fill_preserve()
        if is_drop:
            ctx.set_source_rgba(*accent_rgb, 0.98 * opacity)
            ctx.set_line_width(2.2)
        elif is_active:
            ctx.set_source_rgba(*accent_rgb, 0.88 * opacity)
            ctx.set_line_width(1.4)
        else:
            ctx.set_source_rgba(*card_border, 0.55 * opacity)
            ctx.set_line_width(1.0)
        ctx.stroke()

        # Ordinal chip
        chip_x, chip_y, chip_sz = px + 8.0, py + (ph - 20.0) / 2.0, 20.0
        rounded_rect(ctx, chip_x, chip_y, chip_sz, chip_sz, 6.0)
        if is_active or is_drop:
            ctx.set_source_rgba(*accent_fill, 0.96 * opacity)
            ctx.fill()
            chip_fg = (1.0, 1.0, 1.0, 0.98 * opacity)
        else:
            ctx.set_source_rgba(*fg_primary, (0.12 if is_dark else 0.08) * opacity)
            ctx.fill()
            chip_fg = (*fg_secondary, 0.96 * opacity)
        ol = PangoCairo.create_layout(ctx)
        ol.set_font_description(Pango.FontDescription(f'{font_family} Bold 10.5px'))
        ol.set_text(str(i + 1), -1)
        _, oext = ol.get_pixel_extents()
        ctx.set_source_rgba(*chip_fg)
        ctx.move_to(chip_x + (chip_sz - oext.width) / 2.0 - oext.x,
                    chip_y + (chip_sz - oext.height) / 2.0 - oext.y)
        PangoCairo.show_layout(ctx, ol)

        # Workspace name + optional count badge
        name = _overview_ws_name(ws_list, i)
        wcount = int(ws_list[i].get('windows', 0)) if i < len(ws_list) else 0
        count_space = 26.0 if pw >= 88 else 0.0
        nl = PangoCairo.create_layout(ctx)
        nl.set_font_description(Pango.FontDescription(f'{font_family} SemiBold 12.5px'))
        nl.set_ellipsize(Pango.EllipsizeMode.END)
        nl.set_width(int(max(20.0, pw - 36.0 - count_space) * Pango.SCALE))
        nl.set_text(name, -1)
        _, next_ext = nl.get_pixel_extents()
        ctx.set_source_rgba(*(fg_primary if (is_active or is_drop) else fg_secondary), 0.97 * opacity)
        ctx.move_to(px + 33.0, py + (ph - next_ext.height) / 2.0 - next_ext.y)
        PangoCairo.show_layout(ctx, nl)

        if count_space > 0:
            ct = str(wcount)
            cl = PangoCairo.create_layout(ctx)
            cl.set_font_description(Pango.FontDescription(f'{font_family} SemiBold 10.5px'))
            cl.set_text(ct, -1)
            _, cext = cl.get_pixel_extents()
            bw = max(18.0, cext.width + 8.0)
            bx = px + pw - bw - 7.0
            by = py + (ph - 18.0) / 2.0
            rounded_rect(ctx, bx, by, bw, 18.0, 9.0)
            ctx.set_source_rgba(*fg_primary, (0.12 if is_dark else 0.07) * opacity)
            ctx.fill()
            ctx.set_source_rgba(*fg_secondary, 0.92 * opacity)
            ctx.move_to(bx + (bw - cext.width) / 2.0 - cext.x,
                        by + (18.0 - cext.height) / 2.0 - cext.y)
            PangoCairo.show_layout(ctx, cl)

    # + New Workspace pill
    nx, ny, nw, nh = layout['new_pill_rect']
    new_enabled = bool(layout.get('new_pill_enabled', True))
    is_new_drop = (drop_pill == 'new') and new_enabled
    is_new_hover = (hover_pill == 'new') and new_enabled
    rounded_rect(ctx, nx, ny, nw, nh, 11.0)
    if is_new_drop:
        ctx.set_source_rgba(*accent_fill, (0.34 if is_dark else 0.22) * opacity)
        ctx.fill_preserve()
        ctx.set_source_rgba(*accent_rgb, 0.98 * opacity)
        ctx.set_line_width(2.2)
    else:
        ctx.set_source_rgba(*fg_primary, ((0.10 if is_dark else 0.06) if is_new_hover else 0.03) * opacity)
        ctx.fill_preserve()
        ctx.set_source_rgba(*card_border, (0.85 if new_enabled else 0.40) * opacity)
        ctx.set_line_width(1.0)
    ctx.stroke()
    add_text = '+ New Workspace' if nw >= 122 else '+ Desk'
    al = PangoCairo.create_layout(ctx)
    al.set_font_description(Pango.FontDescription(f'{font_family} SemiBold 12px'))
    al.set_text(add_text, -1)
    _, aext = al.get_pixel_extents()
    ctx.set_source_rgba(*(fg_primary if is_new_drop else fg_secondary), (0.95 if new_enabled else 0.45) * opacity)
    ctx.move_to(nx + (nw - aext.width) / 2.0 - aext.x, ny + (nh - aext.height) / 2.0 - aext.y)
    PangoCairo.show_layout(ctx, al)

    # 3. Search / type-to-filter bar
    fx, fy, fw, fh = layout['search_rect']
    rounded_rect(ctx, fx, fy, fw, fh, 12.0)
    ctx.set_source_rgba(*card_bg, (0.92 if is_dark else 0.96) * opacity)
    ctx.fill_preserve()
    ctx.set_source_rgba(*(accent_rgb if query else card_border), (0.92 if query else 0.85) * opacity)
    ctx.set_line_width(1.5 if query else 1.0)
    ctx.stroke()

    # Crisp vector magnifying glass icon
    ix, iy = fx + 19.0, fy + fh / 2.0
    ctx.set_source_rgba(*(accent_rgb if query else fg_secondary), 0.92 * opacity)
    ctx.set_line_width(1.75)
    ctx.set_line_cap(cairo.LINE_CAP_ROUND)
    ctx.new_sub_path()
    ctx.arc(ix - 1.5, iy - 1.5, 5.5, 0, math.tau)
    ctx.stroke()
    ctx.move_to(ix + 2.6, iy + 2.6)
    ctx.line_to(ix + 6.8, iy + 6.8)
    ctx.stroke()

    count_text = ''
    if query:
        count_text = '1 match' if len(items) == 1 else f'{len(items)} matches'
    text_avail = fw - 44.0 - (76.0 if count_text else 14.0)
    display_q = f'{query}│' if query else 'Type to filter windows across workspaces…'
    sl = PangoCairo.create_layout(ctx)
    sl.set_font_description(Pango.FontDescription(f'{font_family} 13px'))
    sl.set_ellipsize(Pango.EllipsizeMode.END)
    sl.set_width(int(max(60.0, text_avail) * Pango.SCALE))
    sl.set_text(display_q, -1)
    _, sext = sl.get_pixel_extents()
    ctx.set_source_rgba(*(fg_primary if query else fg_secondary), (0.98 if query else 0.78) * opacity)
    ctx.move_to(fx + 36.0, fy + (fh - sext.height) / 2.0 - sext.y)
    PangoCairo.show_layout(ctx, sl)
    if count_text:
        ml = PangoCairo.create_layout(ctx)
        ml.set_font_description(Pango.FontDescription(f'{font_family} SemiBold 11px'))
        ml.set_text(count_text, -1)
        _, mext = ml.get_pixel_extents()
        ctx.set_source_rgba(*accent_rgb, 0.94 * opacity)
        ctx.move_to(fx + fw - mext.width - 14.0 - mext.x,
                    fy + (fh - mext.height) / 2.0 - mext.y)
        PangoCairo.show_layout(ctx, ml)

    # 4. Tile-pair shared group containers
    for gb in layout.get('group_boxes', ()):
        gx, gy, gw, gh = gb['x'], gb['y'], gb['w'], gb['h']
        rounded_rect(ctx, gx, gy, gw, gh, 18.0)
        ctx.set_source_rgba(*accent_fill, (0.09 if is_dark else 0.06) * opacity)
        ctx.fill_preserve()
        ctx.set_source_rgba(*accent_rgb, (0.48 if is_dark else 0.36) * opacity)
        ctx.set_line_width(1.2)
        ctx.stroke()
        gl = PangoCairo.create_layout(ctx)
        gl.set_font_description(Pango.FontDescription(f'{font_family} SemiBold 11px'))
        gl.set_text(str(gb.get('label') or 'Paired'), -1)
        _, gext = gl.get_pixel_extents()
        ctx.set_source_rgba(*accent_rgb, 0.94 * opacity)
        ctx.move_to(gx + 14.0, gy + (30.0 - gext.height) / 2.0 - gext.y)
        PangoCairo.show_layout(ctx, gl)
        pin_rect = gb.get('pin_rect')
        if pin_rect and len(pin_rect) == 4:
            bx, by, bw, bh = pin_rect
            gid = int(gb.get('group_id') or 0)
            is_pinned = bool(gb.get('pinned'))
            is_pin_hov = (hover_pin_group == gid)
            rounded_rect(ctx, bx, by, bw, bh, bh / 2.0)
            if is_pinned:
                ctx.set_source_rgba(*accent_fill, (0.28 if is_dark else 0.16) * opacity)
                ctx.fill_preserve()
                ctx.set_source_rgba(*accent_rgb, 0.65 * opacity)
            elif is_pin_hov:
                ctx.set_source_rgba(*accent_fill, 0.96 * opacity)
                ctx.fill_preserve()
                ctx.set_source_rgba(*accent_rgb, 0.98 * opacity)
            else:
                ctx.set_source_rgba(*card_bg, (0.86 if is_dark else 0.92) * opacity)
                ctx.fill_preserve()
                ctx.set_source_rgba(*accent_rgb, (0.62 if is_dark else 0.48) * opacity)
            ctx.set_line_width(1.0)
            ctx.stroke()
            pl = PangoCairo.create_layout(ctx)
            pl.set_font_description(Pango.FontDescription(f'{font_family} SemiBold 10.5px'))
            pl.set_text(str(gb.get('pin_label') or 'Pin Pair'), -1)
            _, pext = pl.get_pixel_extents()
            if is_pin_hov and not is_pinned:
                ctx.set_source_rgba(1.0, 1.0, 1.0, 0.98 * opacity)
            else:
                ctx.set_source_rgba(*accent_rgb, 0.96 * opacity)
            ctx.move_to(bx + (bw - pext.width) / 2.0 - pext.x,
                        by + (bh - pext.height) / 2.0 - pext.y)
            PangoCairo.show_layout(ctx, pl)

    # 5. Window cards (NO Close All button anywhere)
    dragged_idx = drag_state.get('index') if (drag_state and drag_state.get('active')) else None
    if not items:
        el = PangoCairo.create_layout(ctx)
        el.set_font_description(Pango.FontDescription(f'{font_family} SemiBold 16px'))
        el.set_text('No matching windows' if query else 'No windows on this workspace', -1)
        _, eext = el.get_pixel_extents()
        gx, gy, gw, gh = layout['grid_rect']
        ctx.set_source_rgba(*fg_secondary, 0.85 * opacity)
        ctx.move_to(gx + (gw - eext.width) / 2.0 - eext.x,
                    gy + (gh - eext.height) / 2.0 - eext.y)
        PangoCairo.show_layout(ctx, el)

    for i, item in enumerate(items):
        rect = layout['card_rects'][i]
        card_alpha = opacity * (0.36 if dragged_idx == i else 1.0)
        _draw_overview_card(
            ctx, rect, layout['close_rects'][i], item,
            selected=(i == selected),
            hovered=(i == hover_card),
            close_hovered=(i == hover_close),
            show_close=(i == selected or i == hover_card or i == hover_close),
            is_dark=is_dark,
            opacity=card_alpha,
            accent_rgb=accent_rgb,
            accent_fill=accent_fill,
            fg_primary=fg_primary,
            fg_secondary=fg_secondary,
            card_bg=card_bg,
            card_border=card_border,
            win_bg=win_bg,
            font_family=font_family,
            resolver=resolver,
            scale_factor=scale_factor,
        )

    # 6. Bottom calm hint pill positioned cleanly above the dock
    hint = 'Arrows / Tab  Navigate    Enter  Switch    Type  Filter    Drag to desk  Move    Delete  Close    Esc  Cancel'
    hl = PangoCairo.create_layout(ctx)
    hl.set_font_description(Pango.FontDescription(f'{font_family} 11.5px'))
    hl.set_text(hint, -1)
    _, hext = hl.get_pixel_extents()
    hp_w = hext.width + 28.0
    hp_h = 28.0
    hp_x = (mw - hp_w) / 2.0
    hp_y = mh - 114.0
    rounded_rect(ctx, hp_x, hp_y, hp_w, hp_h, 14.0)
    ctx.set_source_rgba(*card_bg, (0.88 if is_dark else 0.90) * opacity)
    ctx.fill_preserve()
    ctx.set_source_rgba(*card_border, 0.72 * opacity)
    ctx.set_line_width(1.0)
    ctx.stroke()
    ctx.set_source_rgba(*fg_secondary, 0.94 * opacity)
    ctx.move_to(hp_x + (hp_w - hext.width) / 2.0 - hext.x,
                hp_y + (hp_h - hext.height) / 2.0 - hext.y)
    PangoCairo.show_layout(ctx, hl)

    ctx.restore()

    # 7. Compact floating drag ghost positioned below pointer so drop pills remain visible
    if dragged_idx is not None and 0 <= dragged_idx < len(items):
        item = items[dragged_idx]
        src_r = layout['card_rects'][dragged_idx]
        gw = max(148.0, min(184.0, src_r[2] * 0.50))
        gh = max(98.0, min(124.0, src_r[3] * 0.50))
        gx = max(8.0, min(mw - gw - 8.0, float(drag_state.get('x', 0.0)) - gw / 2.0))
        gy = max(8.0, min(mh - gh - 34.0, float(drag_state.get('y', 0.0)) + 26.0))
        _draw_overview_card(
            ctx, [gx, gy, gw, gh], [gx + gw - 30.0, gy + 8.0, 22.0, 22.0], item,
            selected=True,
            hovered=False,
            close_hovered=False,
            show_close=False,
            is_dark=is_dark,
            opacity=0.95,
            accent_rgb=accent_rgb,
            accent_fill=accent_fill,
            fg_primary=fg_primary,
            fg_secondary=fg_secondary,
            card_bg=card_bg,
            card_border=card_border,
            win_bg=win_bg,
            font_family=font_family,
            resolver=resolver,
            scale_factor=scale_factor,
        )
        if drop_pill is not None:
            dest_label = 'Move to New Workspace' if drop_pill == 'new' else f'Move to {_overview_ws_name(ws_list, int(drop_pill))}'
            _draw_overview_badge(
                ctx, dest_label, gx + 10.0, gy + gh + 6.0,
                (*accent_fill, 0.97), (1.0, 1.0, 1.0, 0.99), font_family,
            )


def _draw_overview_card(
    ctx: cairo.Context,
    rect: list[float],
    close_rect: list[float],
    item: dict,
    *,
    selected: bool,
    hovered: bool,
    close_hovered: bool,
    show_close: bool,
    is_dark: bool,
    opacity: float,
    accent_rgb: tuple[float, float, float],
    accent_fill: tuple[float, float, float],
    fg_primary: tuple[float, float, float],
    fg_secondary: tuple[float, float, float],
    card_bg: tuple[float, float, float],
    card_border: tuple[float, float, float],
    win_bg: tuple[float, float, float],
    font_family: str,
    resolver: AppResolver,
    scale_factor: int,
) -> None:
    x, y, w, h = rect
    r = 14.0
    # Soft ambient contact shadow
    for s in (10.0, 5.0):
        rounded_rect(ctx, x - s * 0.25, y + s * 0.55, w + s * 0.5, h + s * 0.4, r + s * 0.25)
        ctx.set_source_rgba(0.02, 0.04, 0.10, (0.16 if is_dark else 0.06) * opacity)
        ctx.fill()

    # Card surface
    rounded_rect(ctx, x, y, w, h, r)
    ctx.set_source_rgba(*card_bg, (0.96 if is_dark else 0.98) * opacity)
    ctx.fill_preserve()
    if selected:
        ctx.set_source_rgba(*accent_rgb, 0.96 * opacity)
        ctx.set_line_width(2.4)
    elif hovered:
        ctx.set_source_rgba(*accent_rgb, 0.55 * opacity)
        ctx.set_line_width(1.5)
    else:
        ctx.set_source_rgba(*card_border, 0.90 * opacity)
        ctx.set_line_width(1.0)
    ctx.stroke()

    # Top mini window header strip
    header_h = 34.0
    ctx.save()
    rounded_rect(ctx, x + 1.0, y + 1.0, w - 2.0, h - 2.0, r - 1.0)
    ctx.clip()
    ctx.set_source_rgba(*fg_primary, (0.045 if is_dark else 0.03) * opacity)
    ctx.rectangle(x, y, w, header_h)
    ctx.fill()

    # Tonal preview well
    well_top = y + header_h + 6.0
    well_h = max(48.0, h - header_h - 52.0)
    well_pad = 10.0
    rounded_rect(ctx, x + well_pad, well_top, w - 2.0 * well_pad, well_h, 9.0)
    ctx.set_source_rgba(*win_bg, (0.88 if is_dark else 0.96) * opacity)
    ctx.fill_preserve()
    ctx.set_source_rgba(*card_border, 0.45 * opacity)
    ctx.set_line_width(1.0)
    ctx.stroke()

    # Subtle decorative window content lines behind icon
    line_y = well_top + 12.0
    ctx.set_source_rgba(*fg_secondary, (0.09 if is_dark else 0.07) * opacity)
    for frac in (0.42, 0.68, 0.54):
        if line_y + 6.0 > well_top + well_h - 8.0:
            break
        rounded_rect(ctx, x + well_pad + 12.0, line_y, (w - 2.0 * well_pad - 24.0) * frac, 5.0, 2.5)
        ctx.fill()
        line_y += 12.0

    # Centered app icon inside preview well
    icon_sz = max(36, min(58, int(round(min(w, well_h) * 0.52))))
    surf = resolver.icon_surface(item['app_id'], item['app_name'], icon_sz, scale_factor, item.get('instance', ''))
    ctx.set_source_surface(surf, round(x + (w - icon_sz) / 2.0), round(well_top + (well_h - icon_sz) / 2.0))
    ctx.paint_with_alpha((0.56 if item.get('minimized') else 1.0) * opacity)
    ctx.restore()

    # Header app name & badges (leave room for × close button on right when visible)
    badge_x = x + 10.0
    badge_y = y + 8.0
    if item.get('fullscreen'):
        badge_x += _draw_overview_badge(
            ctx, 'Full Screen', badge_x, badge_y,
            (*accent_fill, (0.30 if is_dark else 0.16) * opacity),
            (*accent_rgb, 0.98 * opacity), font_family,
        ) + 6.0
    elif item.get('minimized'):
        badge_x += _draw_overview_badge(
            ctx, 'Minimized', badge_x, badge_y,
            (0.95, 0.68, 0.16, (0.26 if is_dark else 0.18) * opacity),
            (0.98, 0.82, 0.42, 0.96 * opacity) if is_dark else (0.58, 0.34, 0.0, 0.96 * opacity),
            font_family,
        ) + 6.0
    elif item.get('group_id', 0) > 0:
        badge_x += _draw_overview_badge(
            ctx, 'Tiled', badge_x, badge_y,
            (*accent_fill, (0.22 if is_dark else 0.12) * opacity),
            (*accent_rgb, 0.94 * opacity), font_family,
        ) + 6.0

    if item.get('cross_workspace') and badge_x + 48.0 < x + w - 36.0:
        _draw_overview_badge(
            ctx, item.get('workspace_name') or f"Desk {item['workspace'] + 1}",
            badge_x, badge_y,
            (*fg_primary, (0.18 if is_dark else 0.10) * opacity),
            (*fg_primary, 0.94 * opacity), font_family,
        )

    # Individual card close button (hover/focus only)
    if show_close:
        cx_c, cy_c, cw_c, ch_c = close_rect
        rounded_rect(ctx, cx_c, cy_c, cw_c, ch_c, cw_c / 2.0)
        if close_hovered:
            ctx.set_source_rgba(0.84, 0.18, 0.25, 0.95 * opacity)
            ctx.fill()
            x_col = (1.0, 1.0, 1.0, 0.98 * opacity)
        else:
            ctx.set_source_rgba(*fg_primary, (0.16 if is_dark else 0.09) * opacity)
            ctx.fill()
            x_col = (*fg_primary, 0.90 * opacity)
        ctx.set_source_rgba(*x_col)
        ctx.set_line_width(1.6)
        ctx.set_line_cap(cairo.LINE_CAP_ROUND)
        m = 7.5
        ctx.move_to(cx_c + m, cy_c + m)
        ctx.line_to(cx_c + cw_c - m, cy_c + ch_c - m)
        ctx.move_to(cx_c + cw_c - m, cy_c + m)
        ctx.line_to(cx_c + m, cy_c + ch_c - m)
        ctx.stroke()

    # Footer: mini icon + window title + app name subtitle
    foot_y = y + h - 41.0
    small_icon = resolver.icon_surface(item['app_id'], item['app_name'], 20, scale_factor, item.get('instance', ''))
    ctx.set_source_surface(small_icon, round(x + 12.0), round(foot_y + 6.0))
    ctx.paint_with_alpha(opacity)

    tx = x + 39.0
    tw = max(40.0, w - 50.0)
    tl = PangoCairo.create_layout(ctx)
    tl.set_font_description(Pango.FontDescription(f'{font_family} SemiBold 12.5px'))
    tl.set_ellipsize(Pango.EllipsizeMode.END)
    tl.set_width(int(tw * Pango.SCALE))
    tl.set_text(item['title'], -1)
    ctx.set_source_rgba(*fg_primary, 0.98 * opacity)
    ctx.move_to(tx, foot_y + 1.0)
    PangoCairo.show_layout(ctx, tl)

    sub_text = item['app_name']
    if item.get('cross_workspace'):
        sub_text = f"{item['app_name']} · {item['workspace_name']}"
    elif item.get('subtitle'):
        sub_text = f"{item['app_name']} · {item['subtitle']}"
    sub_l = PangoCairo.create_layout(ctx)
    sub_l.set_font_description(Pango.FontDescription(f'{font_family} 11px'))
    sub_l.set_ellipsize(Pango.EllipsizeMode.END)
    sub_l.set_width(int(tw * Pango.SCALE))
    sub_l.set_text(sub_text, -1)
    ctx.set_source_rgba(*fg_secondary, 0.88 * opacity)
    ctx.move_to(tx, foot_y + 18.0)
    PangoCairo.show_layout(ctx, sub_l)


class SpatialOverview:
    """Connects to labwc's lumen-overview.sock and presents Overview in GTK or AppKit."""

    def __init__(self, switcher: WindowSwitcher, surface_factory):
        self.switcher = switcher
        self.desktop = switcher.desktop
        self.resolver = switcher.resolver
        self.sock: socket.socket | None = None
        self.io_watch: int | None = None
        self.reconnect_source: int | None = None
        self.rx_buf = b''

        self.is_open = False
        self.output_name = ''
        self.active_workspace = 0
        self.workspaces: list[dict] = [{'index': 0, 'name': 'Desk 1', 'windows': 0}]
        self.items: list[dict] = []
        self.layout: dict | None = None
        self.query = ''
        self.selected = 0
        self.hover_card: int | None = None
        self.hover_close: int | None = None
        self.hover_pill: int | str | None = None
        self.hover_pin_group: int | None = None
        self.drop_pill: int | str | None = None
        self.drag_state: dict | None = None
        self.opacity_spring = _OverviewSpring(0.0, OVERVIEW_SPATIAL_SLOW, quantum=0.004)
        self.anim_source: int | None = None
        self._hooks_attached = False
        self._wrapped_dialogs = None
        self._wrapped_ws_sync = False
        self._dark_signal_id = None
        self._current_monitor = None
        self._open_serial = 0
        self._native_icons_cache: dict[tuple[str, str, int], str] = {}

        # GTK overlay window
        edge = Layer.Edge
        self.window = surface_factory('overview', Layer.Layer.OVERLAY,
                                      [edge.TOP, edge.BOTTOM, edge.LEFT, edge.RIGHT])
        self.window.set_title('Spatial Overview')
        self.window.get_accessible().set_name('Spatial Overview')
        Layer.set_exclusive_zone(self.window, -1)
        Layer.set_keyboard_mode(self.window, Layer.KeyboardMode.EXCLUSIVE)
        self.window.set_app_paintable(True)
        self.window.set_decorated(False)
        self.window.set_resizable(False)
        self.window.connect('key-press-event', self._on_key_press)

        self.overlay_box = Gtk.Overlay()
        self.area = Gtk.DrawingArea()
        self.area.add_events(
            Gdk.EventMask.POINTER_MOTION_MASK
            | Gdk.EventMask.BUTTON1_MOTION_MASK
            | Gdk.EventMask.LEAVE_NOTIFY_MASK
            | Gdk.EventMask.BUTTON_PRESS_MASK
            | Gdk.EventMask.BUTTON_RELEASE_MASK
        )
        self.area.connect('draw', self._on_draw)
        self.area.connect('motion-notify-event', self._on_motion)
        self.area.connect('leave-notify-event', self._on_leave)
        self.area.connect('button-press-event', self._on_button_press)
        self.area.connect('button-release-event', self._on_button_release)
        self.overlay_box.add(self.area)

        from gi.repository import Atk
        self.announcer = Gtk.Label()
        self.announcer.get_accessible().set_role(Atk.Role.STATUSBAR)
        self.announcer.set_halign(Gtk.Align.START)
        self.announcer.set_valign(Gtk.Align.START)
        self.announcer.set_opacity(0.0)
        self.overlay_box.add_overlay(self.announcer)
        self.overlay_box.set_overlay_pass_through(self.announcer, True)
        self.window.add(self.overlay_box)
        self.area.show()
        self.announcer.show()
        self.overlay_box.show()

        self._connect()
        GLib.idle_add(self._ensure_hooks)

    def _socket_path(self) -> Path | None:
        runtime = os.environ.get('XDG_RUNTIME_DIR')
        return Path(runtime) / 'lumen-overview.sock' if runtime else None

    def _state_dump_path(self) -> Path | None:
        if not (os.environ.get('LUMEN_SESSION_TEST') or os.environ.get('LUMEN_OVERVIEW_TEST')):
            return None
        runtime = os.environ.get('XDG_RUNTIME_DIR')
        return Path(runtime) / 'lumen-overview-ui.json' if runtime else None

    def _write_ui_state(self) -> None:
        path = self._state_dump_path()
        if path is None:
            return
        pal, _ = self.switcher._current_appearance()
        payload = {
            'open': self.is_open,
            'backend': 'appkit' if self.desktop.layers else 'gtk',
            'output': self.output_name,
            'active_workspace': self.active_workspace,
            'query': self.query,
            'selected': self.selected,
            'scheme': pal.get('scheme', 'light'),
            'reduced_motion': _overview_reduced_motion(),
            'drag_active': bool(self.drag_state and self.drag_state.get('active')),
            'drop_pill': self.drop_pill,
            'workspaces': [
                {'index': i, 'name': _overview_ws_name(self.workspaces, i), 'windows': int(ws.get('windows', 0))}
                for i, ws in enumerate(self.workspaces)
            ],
            'items': [
                {
                    'id': it['id'],
                    'title': it['title'],
                    'app_id': it['app_id'],
                    'app_name': it['app_name'],
                    'workspace': it['workspace'],
                    'workspace_name': it['workspace_name'],
                    'cross_workspace': it['cross_workspace'],
                    'group_id': it['group_id'],
                    'group_size': it['group_size'],
                    'fullscreen': it['fullscreen'],
                    'minimized': it['minimized'],
                }
                for it in self.items
            ],
            'layout': self.layout,
        }
        tmp = path.with_name(f'.{path.name}.{os.getpid()}.tmp')
        try:
            tmp.write_text(json.dumps(payload), encoding='utf-8')
            os.chmod(tmp, 0o600)
            os.replace(tmp, path)
        except OSError:
            try:
                tmp.unlink(missing_ok=True)
            except OSError:
                pass

    def _ensure_hooks(self) -> bool:
        if not self._hooks_attached:
            ws = getattr(self.desktop, 'workspaces', None)
            if ws is not None:
                ws.add_listener(self._on_workspaces_changed)
                self._sync_workspaces_from_controller(ws.snapshot_state())
                if not self._wrapped_ws_sync and hasattr(ws, 'sync_appearance'):
                    orig_sync = ws.sync_appearance

                    def wrapped_sync(*args, **kwargs):
                        res = orig_sync(*args, **kwargs)
                        if self.is_open:
                            self._refresh_view()
                        return res

                    ws.sync_appearance = wrapped_sync
                    self._wrapped_ws_sync = True
                self._hooks_attached = True
            self.switcher.add_windows_listener(self._on_windows_changed)
            settings = Gtk.Settings.get_default()
            if settings is not None and self._dark_signal_id is None:
                self._dark_signal_id = settings.connect(
                    'notify::gtk-application-prefer-dark-theme',
                    lambda *_: self.is_open and self._refresh_view(),
                )
        layers = getattr(self.desktop, 'layers', None)
        if layers is not None and getattr(layers, 'dialogs', None) is not self._wrapped_dialogs:
            dialogs = layers.dialogs
            orig_dispatch = dialogs.dispatch
            orig_fallback = dialogs.fallback

            def wrapped_dispatch(message):
                if message.get('name') == 'overview':
                    msg_serial = int(message.get('serial') or 0)
                    if self.is_open and msg_serial >= self._open_serial:
                        self.dispatch_native(message)
                    return
                return orig_dispatch(message)

            def wrapped_fallback():
                had_overview = 'overview' in dialogs.visible
                orig_fallback()
                if had_overview and self.is_open:
                    self._present_gtk()

            dialogs.dispatch = wrapped_dispatch
            dialogs.fallback = wrapped_fallback
            self._wrapped_dialogs = dialogs
        return False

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
        self._hide_now()
        self._disconnect(reconnect=False)

    def send_cmd(self, payload: dict) -> bool:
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
            self._hide_now()
            self._disconnect(reconnect=True)
            return False
        try:
            chunk = self.sock.recv(16384)
        except BlockingIOError:
            return True
        except OSError:
            self._hide_now()
            self._disconnect(reconnect=True)
            return False
        if not chunk:
            self._hide_now()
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
        if msg.get('type') == 'overview':
            self._handle_overview_msg(msg)

    def _sync_workspaces_from_controller(self, state: dict) -> None:
        ws_items = state.get('workspaces')
        if isinstance(ws_items, list) and ws_items:
            self.workspaces = [dict(w) for w in ws_items]
        self.active_workspace = int(state.get('active', self.active_workspace))

    def _on_workspaces_changed(self, state: dict) -> None:
        self._sync_workspaces_from_controller(state)
        if self.is_open:
            self._rebuild_model(keep_selection_id=True)
            self._refresh_view()

    def _on_windows_changed(self, _windows: list[dict]) -> None:
        if self.is_open:
            self._rebuild_model(keep_selection_id=True)
            self._refresh_view()

    def _handle_overview_msg(self, msg: dict) -> None:
        self._ensure_hooks()
        want_open = bool(msg.get('open'))
        self.output_name = str(msg.get('output') or self.output_name)
        if 'active_workspace' in msg:
            self.active_workspace = int(msg['active_workspace'])
        if not want_open:
            self._hide_now()
            return

        ws_ctrl = getattr(self.desktop, 'workspaces', None)
        if ws_ctrl is not None:
            self._sync_workspaces_from_controller(ws_ctrl.snapshot_state())
        self.switcher.request_windows()
        was_open = self.is_open
        self.is_open = True
        if not was_open:
            self.query = ''
            self.selected = 0
            self.hover_card = self.hover_close = self.hover_pill = self.hover_pin_group = self.drop_pill = None
            self.drag_state = None
            if self.desktop.layers:
                self.desktop.layers.send('panelDismiss')
            self.switcher._hide_now()
            if getattr(self.desktop, 'workspaces', None):
                self.desktop.workspaces.hide()
            if getattr(self.desktop, 'clock_popover', None):
                self.desktop.clock_popover.hide()
            if getattr(self.desktop, 'privacy', None):
                self.desktop.privacy.hide()
            self._rebuild_model(keep_selection_id=False)
            self._present(initial=True)
        else:
            self._rebuild_model(keep_selection_id=True)
            self._refresh_view()

    def _resolve_monitor_size(self) -> tuple[object, int, int]:
        mon, mon_w = self.switcher._resolve_monitor(self.output_name)
        mon_h = mon.get_geometry().height if mon is not None else 900
        if self.desktop.layers and self.output_name in self.desktop.layers.sizes:
            mon_w, mon_h = self.desktop.layers.sizes[self.output_name]
        return mon, int(mon_w), int(mon_h)

    def _rebuild_model(self, *, keep_selection_id: bool) -> None:
        prev_id = self.items[self.selected]['id'] if (keep_selection_id and 0 <= self.selected < len(self.items)) else None
        self.items = filter_overview_windows(
            self.switcher.live_windows,
            self.workspaces,
            active_workspace=self.active_workspace,
            query=self.query,
            resolver=self.resolver,
        )
        if prev_id is not None:
            for idx, it in enumerate(self.items):
                if it['id'] == prev_id:
                    self.selected = idx
                    break
            else:
                self.selected = min(self.selected, max(0, len(self.items) - 1))
        else:
            self.selected = 0
        _, mon_w, mon_h = self._resolve_monitor_size()
        self.layout = compute_overview_layout(
            self.items, self.workspaces, mon_w, mon_h,
            max_workspaces=OVERVIEW_MAX_WORKSPACES,
            tile_pairs=getattr(self.desktop, 'tile_pairs', None),
        )
        self._announce()

    def _announce(self) -> None:
        n = len(self.items)
        ws_name = _overview_ws_name(self.workspaces, self.active_workspace)
        if self.query:
            text = f"Spatial Overview, filter {self.query}, {n} matching {'window' if n == 1 else 'windows'}"
        else:
            text = f"Spatial Overview, {ws_name}, {n} {'window' if n == 1 else 'windows'}"
        if 0 <= self.selected < n:
            cur = self.items[self.selected]
            text += f". Selected: {cur['title']}, {cur['app_name']}"
            if cur.get('fullscreen'):
                text += ', Full Screen'
            elif cur.get('minimized'):
                text += ', Minimized'
            if cur.get('cross_workspace'):
                text += f", on {cur['workspace_name']}"
        self.announcer.get_accessible().set_name(text)
        self.announcer.get_accessible().emit('visible-data-changed')

    def _present(self, *, initial: bool = False) -> None:
        if self.desktop.layers:
            self._send_native(initial=initial)
        else:
            self._present_gtk()
        self._write_ui_state()

    def _present_gtk(self) -> None:
        mon, mon_w, mon_h = self._resolve_monitor_size()
        if mon is not None and mon is not self._current_monitor:
            Layer.set_monitor(self.window, mon)
            self._current_monitor = mon
        self.area.set_size_request(mon_w, mon_h)
        if not self.window.get_visible():
            reduced = _overview_reduced_motion()
            self.opacity_spring.value = 1.0 if reduced else 0.0
            self.opacity_spring.velocity = 0.0
            self.opacity_spring.target(1.0, reduced=reduced)
            self.window.show()
            if self.opacity_spring.active and self.anim_source is None:
                self.anim_source = GLib.timeout_add(16, self._tick_anim)
        self.area.queue_draw()

    def _refresh_view(self) -> None:
        if not self.is_open:
            return
        if self.desktop.layers:
            self._send_native(initial=False)
        elif self.window.get_visible():
            self.area.queue_draw()
        self._write_ui_state()

    def _hide_now(self) -> None:
        was_open = self.is_open
        self.is_open = False
        self.drag_state = None
        self.drop_pill = None
        if self.anim_source is not None:
            GLib.source_remove(self.anim_source)
            self.anim_source = None
        if self.desktop.layers:
            self.desktop.layers.dialogs.hide('overview')
        if self.window.get_visible():
            self.window.hide()
        if was_open:
            self._write_ui_state()

    def _tick_anim(self) -> bool:
        if not self.is_open or not self.window.get_visible():
            self.anim_source = None
            return False
        if _overview_reduced_motion():
            self.opacity_spring.target(1.0, reduced=True)
            self.area.queue_draw()
            self.anim_source = None
            return False
        moving = self.opacity_spring.advance()
        self.area.queue_draw()
        if not moving:
            self.anim_source = None
            return False
        return True

    def _send_native(self, *, initial: bool) -> None:
        from native_controls import artwork
        layers = self.desktop.layers
        if layers is None or self.layout is None:
            return
        self._ensure_hooks()
        out_name = self.output_name or next(iter(layers.sizes), '')
        scale = layers.scales.get(out_name, 1)
        cards = []
        for it in self.items:
            key = (it['app_id'], it.get('instance', ''), scale)
            img_b64 = self._native_icons_cache.get(key)
            if img_b64 is None:
                surf = self.resolver.icon_surface(it['app_id'], it['app_name'], 56, scale, it.get('instance', ''))
                img_b64 = artwork(surf)
                if len(self._native_icons_cache) > 64:
                    self._native_icons_cache.clear()
                self._native_icons_cache[key] = img_b64
            cards.append({
                'id': it['id'],
                'title': it['title'],
                'app_id': it['app_id'],
                'app_name': it['app_name'],
                'subtitle': it['subtitle'],
                'workspace': it['workspace'],
                'workspace_name': it['workspace_name'],
                'cross_workspace': it['cross_workspace'],
                'minimized': it['minimized'],
                'maximized': it['maximized'],
                'fullscreen': it['fullscreen'],
                'focused': it['focused'],
                'group_id': it['group_id'],
                'group_size': it['group_size'],
                'image': img_b64,
            })
        ws_payload = [
            {
                'index': i,
                'name': _overview_ws_name(self.workspaces, i),
                'windows': int(ws.get('windows', 0)),
                'active': (i == self.active_workspace),
            }
            for i, ws in enumerate(self.workspaces)
        ]
        layers.dialogs.show(
            'overview',
            output=out_name,
            width=self.layout['canvas_w'],
            height=self.layout['canvas_h'],
            layout=self.layout,
            workspaces=ws_payload,
            active_workspace=self.active_workspace,
            cards=cards,
            selected=self.selected,
            query=self.query,
            animate=int(initial and not _overview_reduced_motion()),
            reducedMotion=int(_overview_reduced_motion()),
        )
        if initial:
            self._open_serial = int(layers.dialogs.visible.get('overview') or 0)

    def dispatch_native(self, message: dict) -> None:
        action = message.get('action')
        index = int(message.get('index', 0) or 0)
        if action == 'cancel':
            self.send_cmd({'cmd': 'close', 'restore_focus': True})
            self._hide_now()
        elif action == 'activate':
            target_id = int(message.get('view_id') or 0)
            if not target_id and 0 <= index < len(self.items):
                target_id = self.items[index]['id']
            if target_id:
                self.send_cmd({'cmd': 'activate', 'view_id': target_id})
                self._hide_now()
        elif action == 'close_view':
            target_id = int(message.get('view_id') or 0)
            if not target_id and 0 <= index < len(self.items):
                target_id = self.items[index]['id']
            if target_id:
                self.send_cmd({'cmd': 'close_view', 'view_id': target_id})
        elif action == 'switch_workspace':
            self.send_cmd({'cmd': 'switch_workspace', 'index': index})
        elif action == 'create_workspace':
            self.send_cmd({'cmd': 'create_workspace', 'switch': True})
        elif action == 'move_view':
            target_id = int(message.get('view_id') or 0)
            create = bool(message.get('create'))
            if target_id:
                payload = {'cmd': 'move_view', 'view_id': target_id, 'follow': False}
                if create:
                    payload['create'] = True
                else:
                    payload['workspace'] = index
                self.send_cmd(payload)
        elif action == 'query':
            new_q = str(message.get('query') or '')[:64]
            if new_q != self.query:
                self.query = new_q
                self.selected = 0
                self._rebuild_model(keep_selection_id=False)
                self._refresh_view()
        elif action == 'select':
            if 0 <= index < len(self.items) and index != self.selected:
                self.selected = index
                self._announce()
                self._refresh_view()
        elif action == 'pin_pair':
            if index > 0:
                self._pin_group(index)

    # --- Shared hit-testing & navigation ---

    def _hit_pin_group(self, x: float, y: float) -> tuple[int, int] | None:
        if not self.layout:
            return None
        for gb in self.layout.get('group_boxes', ()):
            pin_rect = gb.get('pin_rect')
            if pin_rect and _point_in_rect(x, y, pin_rect):
                return int(gb['group_id']), int(gb.get('workspace', self.active_workspace))
        return None

    def _pin_group(self, group_id: int, workspace: int | None = None) -> None:
        tp = getattr(self.desktop, 'tile_pairs', None)
        if tp is None:
            return
        tp.pin_live_group(
            int(group_id),
            workspace=workspace,
            on_done=lambda _saved: self._rebuild_model(keep_selection_id=True) or self._refresh_view(),
        )

    def _hit_pill(self, x: float, y: float) -> int | str | None:
        if not self.layout:
            return None
        for i, rect in enumerate(self.layout['pill_rects']):
            if _point_in_rect(x, y, rect):
                return i
        if self.layout.get('new_pill_enabled') and _point_in_rect(x, y, self.layout['new_pill_rect']):
            return 'new'
        return None

    def _hit_card_and_close(self, x: float, y: float) -> tuple[int | None, int | None]:
        if not self.layout:
            return None, None
        for i, crect in enumerate(self.layout['close_rects']):
            if _point_in_rect(x, y, crect):
                return i, i
        for i, rect in enumerate(self.layout['card_rects']):
            if _point_in_rect(x, y, rect):
                return i, None
        return None, None

    def _move_selection(self, delta: int) -> None:
        n = len(self.items)
        if n == 0:
            return
        self.selected = (self.selected + delta) % n
        self._announce()
        self._refresh_view()

    # --- GTK event handlers ---

    def _on_key_press(self, _widget, event) -> bool:
        if not self.is_open:
            return False
        key = event.keyval
        state = event.state
        ctrl = bool(state & (Gdk.ModifierType.CONTROL_MASK | Gdk.ModifierType.MOD4_MASK))
        alt = bool(state & Gdk.ModifierType.MOD1_MASK)
        shift = bool(state & Gdk.ModifierType.SHIFT_MASK)

        if key == Gdk.KEY_Escape:
            if self.drag_state:
                self.drag_state = None
                self.drop_pill = None
                self._refresh_view()
                return True
            if self.query:
                self.query = ''
                self.selected = 0
                self._rebuild_model(keep_selection_id=False)
                self._refresh_view()
                return True
            self.send_cmd({'cmd': 'close', 'restore_focus': True})
            self._hide_now()
            return True

        if key in (Gdk.KEY_Return, Gdk.KEY_KP_Enter):
            if 0 <= self.selected < len(self.items):
                self.send_cmd({'cmd': 'activate', 'view_id': self.items[self.selected]['id']})
                self._hide_now()
            return True

        if key in (Gdk.KEY_Delete, Gdk.KEY_KP_Delete) or (ctrl and key in (Gdk.KEY_w, Gdk.KEY_W)):
            if not self.query and 0 <= self.selected < len(self.items):
                self.send_cmd({'cmd': 'close_view', 'view_id': self.items[self.selected]['id']})
            return True

        if ctrl and key in (Gdk.KEY_p, Gdk.KEY_P):
            if 0 <= self.selected < len(self.items):
                cur = self.items[self.selected]
                if int(cur.get('group_id') or 0) > 0 and int(cur.get('group_size') or 1) >= 2:
                    self._pin_group(int(cur['group_id']), workspace=int(cur.get('workspace', self.active_workspace)))
                    return True

        if ctrl and key in (Gdk.KEY_u, Gdk.KEY_U):
            if self.query:
                self.query = ''
                self.selected = 0
                self._rebuild_model(keep_selection_id=False)
                self._refresh_view()
            return True

        if key == Gdk.KEY_BackSpace:
            if self.query:
                self.query = self.query[:-1]
                self.selected = 0
                self._rebuild_model(keep_selection_id=False)
                self._refresh_view()
            return True

        cols = int((self.layout or {}).get('cols') or 1)
        if key in (Gdk.KEY_Right, Gdk.KEY_Tab) and not shift:
            self._move_selection(1)
            return True
        if key in (Gdk.KEY_Left, Gdk.KEY_ISO_Left_Tab) or (key == Gdk.KEY_Tab and shift):
            self._move_selection(-1)
            return True
        if key == Gdk.KEY_Down:
            if self.selected + cols < len(self.items):
                self.selected += cols
                self._announce()
                self._refresh_view()
            return True
        if key == Gdk.KEY_Up:
            if self.selected - cols >= 0:
                self.selected -= cols
                self._announce()
                self._refresh_view()
            return True

        if not ctrl and not alt:
            uni = Gdk.keyval_to_unicode(key)
            if uni >= 32 and uni != 127 and len(self.query) < 64:
                self.query += chr(uni)
                self.selected = 0
                self._rebuild_model(keep_selection_id=False)
                self._refresh_view()
                return True
        return False

    def _on_motion(self, _widget, event) -> bool:
        if not self.is_open or not self.layout:
            return False
        x, y = float(event.x), float(event.y)
        if self.drag_state is not None:
            dx = x - self.drag_state['start_x']
            dy = y - self.drag_state['start_y']
            if not self.drag_state['active'] and math.hypot(dx, dy) >= OVERVIEW_DRAG_THRESHOLD:
                self.drag_state['active'] = True
            self.drag_state['x'] = x
            self.drag_state['y'] = y
            if self.drag_state['active']:
                self.drop_pill = self._hit_pill(x, y)
            self.area.queue_draw()
            self._write_ui_state()
            return True

        pill = self._hit_pill(x, y)
        pin_hit = self._hit_pin_group(x, y)
        pin_gid = pin_hit[0] if pin_hit is not None else None
        card, close_idx = self._hit_card_and_close(x, y)
        if (pill != self.hover_pill or card != self.hover_card
                or close_idx != self.hover_close or pin_gid != self.hover_pin_group):
            self.hover_pill = pill
            self.hover_pin_group = pin_gid
            self.hover_card = card
            self.hover_close = close_idx
            self.area.queue_draw()
        return True

    def _on_leave(self, _widget, _event) -> bool:
        if self.drag_state is None and (self.hover_card is not None or self.hover_pill is not None
                                        or self.hover_close is not None or self.hover_pin_group is not None):
            self.hover_card = self.hover_close = self.hover_pill = self.hover_pin_group = None
            self.area.queue_draw()
        return True

    def _on_button_press(self, _widget, event) -> bool:
        if not self.is_open or not self.layout or event.button != 1:
            return False
        x, y = float(event.x), float(event.y)
        pill = self._hit_pill(x, y)
        if pill is not None:
            if pill == 'new':
                self.send_cmd({'cmd': 'create_workspace', 'switch': True})
            else:
                self.send_cmd({'cmd': 'switch_workspace', 'index': int(pill)})
            return True

        pin_hit = self._hit_pin_group(x, y)
        if pin_hit is not None:
            self._pin_group(pin_hit[0], workspace=pin_hit[1])
            return True

        if _point_in_rect(x, y, self.layout['search_rect']):
            return True

        card, close_idx = self._hit_card_and_close(x, y)
        if close_idx is not None and 0 <= close_idx < len(self.items):
            self.send_cmd({'cmd': 'close_view', 'view_id': self.items[close_idx]['id']})
            return True
        if card is not None and 0 <= card < len(self.items):
            self.selected = card
            self.drag_state = {
                'index': card,
                'view_id': self.items[card]['id'],
                'start_x': x,
                'start_y': y,
                'x': x,
                'y': y,
                'active': False,
            }
            self.drop_pill = None
            self.area.queue_draw()
            return True

        # Empty scrim click closes Overview restoring prior focus.
        self.send_cmd({'cmd': 'close', 'restore_focus': True})
        self._hide_now()
        return True

    def _on_button_release(self, _widget, event) -> bool:
        if not self.is_open or not self.layout or self.drag_state is None or event.button != 1:
            return False
        x, y = float(event.x), float(event.y)
        drag = self.drag_state
        self.drag_state = None
        target_pill = self._hit_pill(x, y) if drag['active'] else None
        self.drop_pill = None
        if drag['active']:
            # Only dropping onto a workspace pill (or + New Workspace) acts;
            # upward flicks and empty-space drops cancel safely without closing!
            if target_pill == 'new' and self.layout.get('new_pill_enabled'):
                self.send_cmd({'cmd': 'move_view', 'view_id': drag['view_id'], 'create': True, 'follow': False})
            elif isinstance(target_pill, int):
                self.send_cmd({'cmd': 'move_view', 'view_id': drag['view_id'], 'workspace': target_pill, 'follow': False})
            self.area.queue_draw()
            self._write_ui_state()
            return True

        card, _ = self._hit_card_and_close(x, y)
        if card == drag['index'] and 0 <= card < len(self.items):
            self.send_cmd({'cmd': 'activate', 'view_id': drag['view_id']})
            self._hide_now()
        return True

    def _on_draw(self, widget, ctx: cairo.Context) -> bool:
        ctx.set_operator(cairo.OPERATOR_SOURCE)
        ctx.set_source_rgba(0, 0, 0, 0)
        ctx.paint()
        ctx.set_operator(cairo.OPERATOR_OVER)
        if not self.is_open or not self.layout:
            return True
        palette, font_family = self.switcher._current_appearance()
        scale = widget.get_scale_factor() or 1
        op = 1.0 if _overview_reduced_motion() else max(0.01, min(1.0, self.opacity_spring.value))
        draw_overview(
            ctx,
            self.layout,
            self.items,
            self.workspaces,
            active_workspace=self.active_workspace,
            selected=self.selected,
            hover_card=self.hover_card,
            hover_close=self.hover_close,
            hover_pill=self.hover_pill,
            hover_pin_group=self.hover_pin_group,
            drop_pill=self.drop_pill,
            drag_state=self.drag_state,
            query=self.query,
            opacity=op,
            scale_factor=scale,
            palette=palette,
            font_family=font_family,
            resolver=self.resolver,
        )
        return True
