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

import cairo
import gi
gi.require_version('Gtk', '3.0')
gi.require_version('Gdk', '3.0')
gi.require_version('PangoCairo', '1.0')
from gi.repository import Gdk, GdkPixbuf, Gio, GLib, Gtk, Pango, PangoCairo

from appearance import DEFAULT_ACCENT, DEFAULT_FONT_FAMILY, compute_palette, ensure_contrast, optical_family, rgb_to_hex
import art
from arrangements import Arrangements
from workspace_names import default_name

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
    'LumenNotes': ('Notes', 'org.lumenstep.notes'),
    'LumenInstaller': ('Install LumenStep', 'installer'),
    'LumenRestore': ('Restore LumenStep', 'restore'),
    'LumenWelcome': ('Welcome', 'welcome'),
    'LumenVirtualMachines': ('Virtual Machines', 'virtual-machines'),
    'LumenDictionary': ('Dictionary', 'dictionary'),
    'LumenChess': ('Chess', 'chess'),
    'LumenEditor': ('Editor', 'editor'),
    'LumenAssistant': ('Assistant', 'assistant'),
    'LumenWidgets': ('Widgets', 'widgets'),
    'LumenClipboard': ('Clipboard History', 'clipboard'),
    'LumenTerminal': ('Terminal', 'terminal'),
    'LumenSummon': ('Lumen', 'terminal'),
    'ProjectCenter': ('ProjectCenter', 'projectcenter'),
    'InterfaceBuilder': ('Interface Builder', 'interface-builder'),
    'Gorm': ('Interface Builder', 'interface-builder'),
    'LumenSettings': ('System Settings', 'settings'),
    'LumenCapture': ('Screenshots & Recording', 'capture'),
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
    'LumenNotes': 'org.lumenstep.notes.desktop',
    'LumenInstaller': 'org.lumenstep.installer.desktop',
    'LumenRestore': 'org.lumenstep.restore.desktop',
    'LumenWelcome': 'org.lumenstep.welcome.desktop',
    'LumenVirtualMachines': 'org.lumenstep.virtual-machines.desktop',
    'LumenDictionary': 'org.lumenstep.dictionary.desktop',
    'LumenChess': 'org.lumenstep.chess.desktop',
    'LumenTerminal': 'org.lumenstep.terminal.desktop',
    'LumenSummon': 'org.lumenstep.lumen.desktop',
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


def _desktop_field(info, field: str) -> str:
    try:
        value = info.get_string(field)
    except Exception:
        return ''
    return value.strip() if isinstance(value, str) else ''


def _desktop_wm_class(info) -> str:
    return _desktop_field(info, 'StartupWMClass')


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
    'installer': ('6d8dff', '3147c9', 'M16 6v12 M11 13l5 5 5-5 M7 20v5h18v-5'),
    'restore': ('58c98f', '1d7a5c', 'M9 12a9 9 0 1 1-2 6 M9 6v6h6 M16 11v6l4 2'),
    'dictionary': ('57bade', '175694', 'M16 11q-5-4-10-2v14q5-2 10 2 5-4 10-2V9q-5-2-10 2v14'),
    'chess': ('a68c75', '4b3741', 'M9 7v6l3 3-1 6h10l-1-6 3-3V7h-4v4h-6V7zM8 25h16'),
    'editor': ('31c8c1', '2452b7', 'M7 8h18M7 13h11M7 18h7M7 23h5 M19 15h6m-3 0v10m-3 0h6'),
    'assistant': ('8b7bff', '4c35de', 'M15 6 Q15 15 24 15 Q15 15 15 24 Q15 15 6 15 Q15 15 15 6 Z M24 6v4m-2-2h4'),
    'widgets': ('5a8bff', '2b4acb', 'M6 6h9v9H6z M17 6h9v9h-9z M6 17h9v9H6z M21.5 17v9M17 21.5h9'),
    'clipboard': ('6d9bff', '3a50c8', 'M11 9H8v17h16V9h-3 M12 6h8v5h-8z M12 16h8 M12 21h5'),
    'terminal': ('536985', '131c32', 'M8 10l6 6-6 6m8 0h8'),
    'projectcenter': ('679aff', '4542bc', 'M11 11l-5 5 5 5m10-10 5 5-5 5M18 8l-4 16'),
    'interface-builder': ('e882c7', '693db1', 'M6 8h20v16H6zM6 13h20M13 13v11M17 17h5m-5 3h3'),
    'gorm': ('e882c7', '693db1', 'M6 8h20v16H6zM6 13h20M13 13v11M17 17h5m-5 3h3'),
    'settings': ('7b8ba6', '3c475e', 'M23.48,12.90 23.82,13.90 26.24,14.19 26.24,17.81 23.82,18.10 23.48,19.10 23.01,20.05 24.52,21.97 21.97,24.52 20.05,23.01 19.10,23.48 18.10,23.82 17.81,26.24 14.19,26.24 13.90,23.82 12.90,23.48 11.95,23.01 10.03,24.52 7.48,21.97 8.99,20.05 8.52,19.10 8.18,18.10 5.76,17.81 5.76,14.19 8.18,13.90 8.52,12.90 8.99,11.95 7.48,10.03 10.03,7.48 11.95,8.99 12.90,8.52 13.90,8.18 14.19,5.76 17.81,5.76 18.10,8.18 19.10,8.52 20.05,8.99 21.97,7.48 24.52,10.03 23.01,11.95Z M20 16a4 4 0 1 0-8 0 4 4 0 1 0 8 0Z'),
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
    px_size = max(12, int(round(size * 0.44)))
    desc = Pango.FontDescription(f'{optical_family(px_size)} Bold {px_size}px')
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
    'lumenclipboard',
    'lumenterminal', 'org.lumenstep.terminal',
    'lumencalculator', 'org.lumenstep.calculator',
    'lumennotes', 'org.lumenstep.notes',
    'lumeninstaller', 'org.lumenstep.installer',
    'lumenrestore', 'org.lumenstep.restore',
    'lumenwelcome', 'org.lumenstep.welcome',
    'lumenvirtualmachines', 'org.lumenstep.virtual-machines',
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
        self._cache: dict[tuple, cairo.ImageSurface] = {}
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

        # Snap desktop IDs normally have an instance prefix, while the client
        # reports its own app ID. Match exported aliases only for display and
        # grouping, never to choose a program to launch on session restore.
        # Several apps can share one Flatpak ID or one Snap command name.
        aliases = []
        for key, info in apps.items():
            if '_' in key and _desktop_field(info, 'X-SnapInstanceName'):
                names = (_desktop_field(info, 'X-SnapAppName'), _desktop_field(info, 'X-SnapCommonID'))
            elif key.casefold().startswith(aid_cf):
                names = (_desktop_field(info, 'X-Flatpak'),)
            else:
                continue
            if any(name.casefold().removesuffix('.desktop') == aid_cf for name in names):
                aliases.append((key, info))
        if aliases:
            return aliases[0] if len(aliases) == 1 else (None, None)

        # Reverse-DNS tail stem match (e.g. org.xfce.mousepad <-> mousepad).
        tail_cf = ident.split('.')[-1].casefold()
        for key, info in apps.items():
            stem_cf = key.removesuffix('.desktop').casefold()
            stem_tail = stem_cf.split('.')[-1]
            if stem_cf == tail_cf or ('.' not in ident and stem_tail == aid_cf):
                return key, info

        # Skip shared wrappers and browser web apps. Neither a wrapper name
        # nor a browser executable identifies one particular app.
        for key, info in apps.items():
            if _is_webapp_desktop_entry(key, info):
                continue
            exe = (info.get_executable() or '').split('/')[-1].casefold()
            if exe and exe not in ('env', 'snap', 'flatpak') and (exe == aid_cf or exe == tail_cf):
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

    def settings_icon_ink(self):
        appearance = getattr(getattr(self.desktop, 'settings', None), 'appearance', None)
        if appearance is not None:
            return (*(channel / 255 for channel in appearance.effective_palette()['fg_primary']), 1)

    def icon_surface(self, app_id: str, app_name: str, size: int, scale: int = 1, instance: str = '') -> cairo.ImageSurface:
        scale = max(1, int(scale))
        ink = self.settings_icon_ink()
        cache_key = (app_id or app_name, instance or '', size, scale, ink)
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
          3. 'monogram' — 13.5px bold uppercase initial in tonal chip ink.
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
            # One ink over any frame: subpixel text, which Ubuntu turns on,
            # would fringe the letter red and blue on a transparent chip.
            grey = cairo.FontOptions()
            grey.set_antialias(cairo.ANTIALIAS_GRAY)
            PangoCairo.context_set_font_options(layout.get_context(), grey)
            layout.set_font_description(Pango.FontDescription(f'{DEFAULT_FONT_FAMILY} Bold 13.5px'))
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
        desktop_id, info = self.resolve_desktop_entry(app_id, instance)
        icon = info.get_icon() if info is not None else None
        builtin_key = None
        stock_symbol = 'org.lumenstep.settings-symbolic'
        if desktop_id == 'org.lumenstep.settings.desktop' and (
                icon is None or (isinstance(icon, Gio.ThemedIcon)
                                 and icon.get_names()[:1] == [stock_symbol])):
            from media_keys import _load_symbolic_surface
            ink = self.settings_icon_ink()
            if ink is not None:
                surf = _load_symbolic_surface(stock_symbol, size, scale, ink)
                if surf is not None:
                    return surf
            builtin_key = 'settings'
        elif icon is not None:
            surf = self._load_gicon(icon, size, scale)
            if surf is not None:
                return surf

        # 2. Built-in art.py Cairo icons for core LumenStep dock apps.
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
        self._windows_ready = False
        self._tablet_order: list[int] = []
        self._tablet_focus_requests: list[int] = []
        self._tablet_minimizing: set[int] = set()
        self._pid_by_id: dict[int, int] = {}
        self._window_listeners: list = []
        self._snapshot_callbacks = []
        self._snapshot_timeout = None
        self.selected = 0
        self.active = -1
        self.output_name = ''

        self.layout: SwitcherLayout | None = None
        self.scroll = 0.0
        self.target_scroll = 0.0
        self.delay_source: int | None = None
        self.session_active = False
        self._current_monitor = None
        self._frame_colors = 'reset'
        self._sent_ssd_icons: dict[int, str] = {}
        self._rendered_ssd_stems: set[str] = set()

        self.arrangements = Arrangements(self, surface_factory)
        self.overview = SpatialOverview(self)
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
        self.send_command(f'folio-frame {self._frame_colors}')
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
        self._windows_ready = False
        self.reset_tablet_cycle()
        self._tablet_minimizing.clear()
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

    def folio_frame(self, palette):
        # Inactive and active decorations share the same readable foreground
        # pairs as the shell. Replay on reconnect, including after a shell crash.
        colors = 'reset'
        if palette:
            active = palette['sidebar_bg']
            ink = ensure_contrast(palette['fg_primary'], active, 4.5)
            colors = ''.join(map(rgb_to_hex, (palette['window_bg'], palette['fg_secondary'], active, ink)))
        if colors != self._frame_colors:
            self._frame_colors = colors
            self.send_command(f'folio-frame {colors}')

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
        self.reset_tablet_cycle()
        return bool(view_id) and self.send_command(f'focus_view {int(view_id)}')

    def minimize_view(self, view_id: int) -> bool:
        return bool(view_id) and self.send_command(f'minimize_view {int(view_id)}')

    def close_view(self, view_id: int) -> bool:
        return bool(view_id) and self.send_command(f'close_view {int(view_id)}')

    def request_windows(self) -> bool:
        return self.send_command('list_windows')

    def reset_tablet_cycle(self) -> None:
        self._tablet_order.clear()
        self._tablet_focus_requests.clear()

    @staticmethod
    def _focused_id(windows: list[dict]) -> int:
        return next((w['id'] for w in windows if w.get('focused')), 0)

    def _update_tablet_windows(self, windows: list[dict]) -> None:
        focused = self._focused_id(windows)
        if self._tablet_focus_requests and focused == self._tablet_focus_requests[-1]:
            self._tablet_focus_requests.clear()
        elif focused != self._focused_id(self.live_windows):
            if focused in self._tablet_focus_requests:
                index = self._tablet_focus_requests.index(focused)
                del self._tablet_focus_requests[:index + 1]
            else:
                self.reset_tablet_cycle()
        self._tablet_minimizing.intersection_update(
            w['id'] for w in windows if not w.get('minimized')
        )
        self._windows_ready = True

    def tablet_cycle(self, step: int, workspace: int) -> None:
        if not self._windows_ready:
            return
        eligible = [
            w['id'] for w in self.live_windows
            if w.get('omnipresent') or w.get('workspace', workspace) == workspace
        ]
        # Keep the order from the first swipe as raising a window reorders the
        # compositor's list. Rebuild when the set of available windows changes.
        if set(self._tablet_order) != set(eligible):
            self.reset_tablet_cycle()
            self._tablet_order = eligible
        if not self._tablet_order:
            return
        focused = (self._tablet_focus_requests[-1] if self._tablet_focus_requests
                   else self._focused_id(self.live_windows))
        if focused in self._tablet_order:
            index = (self._tablet_order.index(focused) + step) % len(self._tablet_order)
        else:
            index = 0 if step > 0 else -1
        target = self._tablet_order[index]
        if target != focused and self.send_command(f'focus_view {target}'):
            if target in self._tablet_focus_requests:
                self._tablet_focus_requests.remove(target)
            self._tablet_focus_requests.append(target)

    def tablet_visible(self, output: str, workspace: int) -> list[int]:
        return [
            w['id'] for w in self.live_windows
            if w.get('output') == output and not w.get('minimized')
            and (w.get('omnipresent') or w.get('workspace', workspace) == workspace)
        ]

    def tablet_home(self, output: str, workspace: int) -> bool:
        """Reveal this desktop, or return True when it is already empty."""
        self.reset_tablet_cycle()
        if not self._windows_ready:
            return False
        visible = self.tablet_visible(output, workspace)
        for wid in visible:
            # minimize_view toggles. Wait for the compositor's updated state
            # before another Home can send a command for this window.
            if wid not in self._tablet_minimizing:
                if not self.minimize_view(wid):
                    return False
                self._tablet_minimizing.add(wid)
        return not visible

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
                self._update_tablet_windows(windows)
                self.live_windows = windows
                if need_pid_refresh and not self._snapshot_callbacks:
                    self.send_command('session_windows')
                self.sync_ssd_icons(windows)
                for cb in list(self._window_listeners):
                    cb(list(windows))
        elif kind == 'show':
            self.reset_tablet_cycle()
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
        _, mon_w = self._resolve_monitor(output_name)

        self.layout = compute_layout(len(windows), mon_w, has_duplicates=has_dups)
        if not was_active:
            # A quick Alt+Tab can finish before the delayed overlay appears.
            if self.desktop.layers:
                self.desktop.layers.send('panelDismiss')
            self.scroll = self.layout.target_scroll_for(self.selected, 0.0)
            self.target_scroll = self.scroll
        else:
            self.target_scroll = self.layout.target_scroll_for(self.selected, self.scroll)

        instant = ('LUMEN_SESSION_TEST' in os.environ
                   or 'LUMEN_SWITCHER_INSTANT' in os.environ
                   or was_active)
        if instant:
            self._cancel_delay()
            self._reveal()
        elif self.delay_source is None:
            self.delay_source = GLib.timeout_add(SHOW_DELAY_MS, self._reveal)

    def _cancel_delay(self) -> None:
        if self.delay_source is not None:
            GLib.source_remove(self.delay_source)
            self.delay_source = None

    def resume_dialogs(self) -> None:
        if self.session_active and self.delay_source is None:
            self._reveal()
        if self.overview.is_open:
            self.overview._present(initial=True)

    def _reveal(self) -> bool:
        self.delay_source = None
        if not self.session_active or not self.windows:
            return False
        self.desktop.layers.dialogs.switcher(self)
        return False

    def _hide_now(self) -> None:
        if self.desktop.layers:
            self.desktop.layers.dialogs.hide('switcher')
        self.session_active = False
        self._cancel_delay()

# ---------------------------------------------------------------------------
# Spatial Overview (Super+Tab / 3-finger swipe up) — AppKit model
# ---------------------------------------------------------------------------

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


def _overview_ws_name(workspaces: list[dict], index: int) -> str:
    if 0 <= index < len(workspaces):
        name = str(workspaces[index].get('name') or '').strip()
        if name:
            return name
    return default_name(index)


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

    ws_list = list(workspaces or [{'index': 0, 'name': default_name(0), 'windows': len(items)}])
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


class SpatialOverview:
    """Connects to labwc's lumen-overview.sock and presents Overview in AppKit."""

    def __init__(self, switcher: WindowSwitcher):
        self.switcher = switcher
        self.desktop = switcher.desktop
        self.resolver = switcher.resolver
        self.showing_desktop = False
        self.pull_output = None
        self.sock: socket.socket | None = None
        self.io_watch: int | None = None
        self.reconnect_source: int | None = None
        self.rx_buf = b''

        self.is_open = False
        self.output_name = ''
        self.active_workspace = 0
        self.workspaces: list[dict] = [{'index': 0, 'name': default_name(0), 'windows': 0}]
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
        self._hooks_attached = False
        self._wrapped_ws_sync = False
        self._dark_signal_id = None
        self._open_serial = 0
        self._native_icons_cache: dict[tuple[str, str, int], str] = {}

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
            'backend': 'appkit',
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
        if self.pull_output is not None:
            self.pull_output = None
            if self.desktop.layers:
                self.desktop.layers.send('navigationPull', end=True)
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
            self.showing_desktop = bool(msg.get('desktop'))
            self._handle_overview_msg(msg)
        elif msg.get('type') == 'navigation':
            self._navigation(msg)

    def _navigation(self, msg):
        layers = self.desktop.layers
        if not layers:
            return
        launcher = layers.launcher
        action, output = msg['action'], msg['output']
        if action == 'end':
            self.pull_output = None
            layers.send('navigationPull', end=True)
        elif action == 'track' and output in layers.sizes:
            # Match navigation_level in overview-gestures.h. Only ship icons once.
            payload = dict(output=output, level=msg['level'], distance=msg['distance'],
                           armed=msg['armed'], down=msg['down'])
            if self.pull_output != output:
                self.pull_output = output
                payload['apps'] = msg['level'] == 3
                payload['rows'] = ([launcher.tile(key) for key in launcher.apps.catalog.search('', None)[:5]]
                                   if payload['apps'] else [])
            layers.send('navigationPull', **payload)
        elif action in ('show', 'hide') and (launcher.search is not None) != (action == 'show'):
            launcher.toggle(output)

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

    def _present(self, *, initial: bool = False) -> None:
        self._send_native(initial=initial)
        self._write_ui_state()

    def _refresh_view(self) -> None:
        if not self.is_open:
            return
        self._send_native(initial=False)
        self._write_ui_state()

    def _hide_now(self) -> None:
        was_open = self.is_open
        self.is_open = False
        self.drag_state = None
        self.drop_pill = None
        if self.desktop.layers:
            self.desktop.layers.dialogs.hide('overview')
        if was_open:
            self._write_ui_state()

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
                self._refresh_view()
        elif action == 'pin_pair':
            if index > 0:
                self._pin_group(index)

    def _pin_group(self, group_id: int, workspace: int | None = None) -> None:
        tp = getattr(self.desktop, 'tile_pairs', None)
        if tp is None:
            return
        tp.pin_live_group(
            int(group_id),
            workspace=workspace,
            on_done=lambda _saved: self._rebuild_model(keep_selection_id=True) or self._refresh_view(),
        )
