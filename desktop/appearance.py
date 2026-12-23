# SPDX-License-Identifier: GPL-2.0-or-later
"""Appearance and Typography settings panes and live GTK3 shell theme engine."""
from __future__ import annotations

import colorsys
from datetime import datetime
import json
import math
import os
from pathlib import Path
import re
import tempfile

import gi
gi.require_version('Gtk', '3.0')
gi.require_version('Gdk', '3.0')
from gi.repository import Gtk, Gdk, GLib, Pango

try:
    import cairo
except ImportError:  # pragma: no cover
    cairo = None

__all__ = [
    'ACCENT_PRESETS',
    'CSS_PRIORITY',
    'DEFAULT_ACCENT',
    'DEFAULT_DARK_TIME',
    'DEFAULT_FONT_FAMILY',
    'DEFAULT_FONT_SIZE',
    'DEFAULT_LIGHT_TIME',
    'DEFAULT_MODE',
    'DEFAULT_TINTED',
    'FONT_SIZE_PRESETS',
    'MAX_FONT_SIZE',
    'MIN_FONT_SIZE',
    'AppearancePane',
    'build_shell_css',
    'compute_palette',
    'contrast_ratio',
    'discover_font_families',
    'ensure_contrast',
    'format_runtime_line',
    'hex_to_rgb',
    'normalize_hex',
    'parse_time_str',
    'pick_on_color',
    'relative_luminance',
    'resolve_scheme',
    'rgb_to_hex',
    'write_runtime_appearance',
]

CONFIG_VERSION = 1
CSS_PRIORITY = 820

DEFAULT_MODE = 'light'
VALID_MODES = ('light', 'dark', 'auto')
DEFAULT_LIGHT_TIME = '07:00'
DEFAULT_DARK_TIME = '19:00'
DEFAULT_ACCENT = '1766D8'
DEFAULT_TINTED = False
DEFAULT_FONT_FAMILY = 'Inter'
DEFAULT_FONT_SIZE = 14
MIN_FONT_SIZE = 10
MAX_FONT_SIZE = 22

ACCENT_PRESETS = (
    ('Lumen Blue', '1766D8'),
    ('Indigo', '4F46E5'),
    ('Teal', '0D9488'),
    ('Emerald', '16A34A'),
    ('Amber', 'D97706'),
    ('Coral', 'E11D48'),
    ('Violet', '7C3AED'),
    ('Slate', '475569'),
)

FONT_SIZE_PRESETS = (
    ('Compact', 12),
    ('Default', 14),
    ('Large', 16),
    ('Extra Large', 18),
)

_PREFERRED_FONTS = (
    'Inter',
    'DejaVu Sans',
    'Liberation Sans',
    'FreeSans',
    'Nimbus Sans',
    'Ubuntu',
    'Cantarell',
    'Noto Sans',
    'DejaVu Serif',
    'Liberation Serif',
    'DejaVu Sans Mono',
    'Liberation Mono',
)

_EXCLUDED_FONT_PREFIXES = (
    'Standard Symbols',
    'D050000L',
    'Z003',
    'Noto Color Emoji',
    'Symbol',
)

_HEX_RE = re.compile(r'^[0-9A-Fa-f]{6}$')
_SHORT_HEX_RE = re.compile(r'^[0-9A-Fa-f]{3}$')
_TIME_RE = re.compile(r'^(\d{1,2}):(\d{2})$')
_FONT_BAD_CHARS_RE = re.compile(r'[\x00-\x1f\x7f"\';{}<>\\]')

# Deep ink vs pure white guarantees >= 4.50:1 WCAG AA contrast on 100% of sRGB colors.
_ON_LIGHT_INK = (4, 6, 12)       # #04060C (L ~= 0.0017)
_ON_DARK_INK = (255, 255, 255)   # #FFFFFF (L = 1.0)


# ---------------------------------------------------------------------------
# Color & WCAG 2.1 contrast utilities
# ---------------------------------------------------------------------------

def normalize_hex(value: str | None, fallback: str | None = DEFAULT_ACCENT) -> str:
    """Return an uppercase 6-char RGB hex string without leading '#'."""
    if isinstance(value, str):
        raw = value.strip().lstrip('#')
        if _HEX_RE.match(raw):
            return raw.upper()
        if _SHORT_HEX_RE.match(raw):
            return ''.join(ch * 2 for ch in raw).upper()
    if fallback is not None:
        return fallback
    raise ValueError(f'Invalid RGB hex color: {value!r}')


def hex_to_rgb(hex6: str) -> tuple[int, int, int]:
    """Convert a 6-char hex string (with or without '#') to an (r, g, b) tuple."""
    clean = normalize_hex(hex6, fallback=None)
    return (int(clean[0:2], 16), int(clean[2:4], 16), int(clean[4:6], 16))


def rgb_to_hex(rgb: tuple[int, int, int]) -> str:
    """Convert an (r, g, b) tuple to an uppercase 6-char hex string without '#'."""
    r, g, b = (max(0, min(255, int(round(c)))) for c in rgb)
    return f'{r:02X}{g:02X}{b:02X}'


def _css_hex(rgb: tuple[int, int, int]) -> str:
    return '#' + rgb_to_hex(rgb).lower()


def _css_rgba(rgb: tuple[int, int, int], alpha: float) -> str:
    r, g, b = (max(0, min(255, int(round(c)))) for c in rgb)
    a = max(0.0, min(1.0, float(alpha)))
    return f'rgba({r}, {g}, {b}, {a:.2f})'


def _mix_rgb(
    a: tuple[int, int, int],
    b: tuple[int, int, int],
    weight_b: float,
) -> tuple[int, int, int]:
    t = max(0.0, min(1.0, float(weight_b)))
    inv = 1.0 - t
    return (
        int(round(a[0] * inv + b[0] * t)),
        int(round(a[1] * inv + b[1] * t)),
        int(round(a[2] * inv + b[2] * t)),
    )


def _rgb_to_hls(rgb: tuple[int, int, int]) -> tuple[float, float, float]:
    return colorsys.rgb_to_hls(rgb[0] / 255.0, rgb[1] / 255.0, rgb[2] / 255.0)


def _hls_to_rgb(h: float, l: float, s: float) -> tuple[int, int, int]:
    r, g, b = colorsys.hls_to_rgb(
        h % 1.0,
        max(0.0, min(1.0, l)),
        max(0.0, min(1.0, s)),
    )
    return (int(round(r * 255)), int(round(g * 255)), int(round(b * 255)))


def relative_luminance(rgb: tuple[int, int, int]) -> float:
    """Compute WCAG 2.1 relative luminance in [0.0, 1.0]."""
    def _lin(ch: int) -> float:
        c = max(0.0, min(1.0, ch / 255.0))
        return c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4

    r, g, b = _lin(rgb[0]), _lin(rgb[1]), _lin(rgb[2])
    return 0.2126 * r + 0.7152 * g + 0.0722 * b


def contrast_ratio(
    rgb1: tuple[int, int, int],
    rgb2: tuple[int, int, int],
) -> float:
    """Compute WCAG 2.1 contrast ratio in [1.0, 21.0]."""
    l1 = relative_luminance(rgb1)
    l2 = relative_luminance(rgb2)
    hi, lo = (l1, l2) if l1 >= l2 else (l2, l1)
    return (hi + 0.05) / (lo + 0.05)


def pick_on_color(
    bg_rgb: tuple[int, int, int],
    dark: tuple[int, int, int] = _ON_LIGHT_INK,
    light: tuple[int, int, int] = _ON_DARK_INK,
) -> tuple[int, int, int]:
    """Select the higher-contrast foreground color (light or dark) on bg_rgb."""
    c_light = contrast_ratio(bg_rgb, light)
    c_dark = contrast_ratio(bg_rgb, dark)
    return light if c_light >= c_dark else dark


def ensure_contrast(
    fg_rgb: tuple[int, int, int],
    bg_rgb: tuple[int, int, int],
    min_ratio: float = 4.5,
) -> tuple[int, int, int]:
    """Adjust fg_rgb lightness toward high-contrast ink while preserving hue."""
    if contrast_ratio(fg_rgb, bg_rgb) >= min_ratio:
        return fg_rgb

    bg_lum = relative_luminance(bg_rgb)
    # Move toward dark ink on light backgrounds, toward white on dark backgrounds.
    target = _ON_LIGHT_INK if bg_lum >= 0.179 else _ON_DARK_INK
    h, l, s = _rgb_to_hls(fg_rgb)
    target_l = 0.04 if target == _ON_LIGHT_INK else 0.97

    # Binary search along lightness in HLS first to preserve hue vibrancy.
    lo, hi = 0.0, 1.0
    best = target
    for _ in range(18):
        mid = (lo + hi) / 2.0
        cand_l = l + (target_l - l) * mid
        cand_s = s * (1.0 - 0.15 * mid)
        cand = _hls_to_rgb(h, cand_l, cand_s)
        if contrast_ratio(cand, bg_rgb) >= min_ratio:
            best = cand
            hi = mid
        else:
            lo = mid

    if contrast_ratio(best, bg_rgb) >= min_ratio:
        return best

    # Guaranteed fallback: blend directly toward target ink.
    for step in range(1, 21):
        cand = _mix_rgb(fg_rgb, target, step / 20.0)
        if contrast_ratio(cand, bg_rgb) >= min_ratio:
            return cand
    return target


def sanitize_font_family(family: str | None) -> str:
    """Clean a font family name for safe use in CSS and Pango."""
    if not isinstance(family, str):
        return DEFAULT_FONT_FAMILY
    cleaned = _FONT_BAD_CHARS_RE.sub('', family).strip()
    return cleaned or DEFAULT_FONT_FAMILY


def sanitize_font_size(size: int | float | str | None) -> int:
    """Clamp desktop font size to the supported pixel range."""
    try:
        val = int(round(float(size)))
    except (TypeError, ValueError):
        return DEFAULT_FONT_SIZE
    return max(MIN_FONT_SIZE, min(MAX_FONT_SIZE, val))


# ---------------------------------------------------------------------------
# Auto local-time schedule helpers
# ---------------------------------------------------------------------------

def parse_time_str(
    text: str | None,
    fallback: tuple[int, int] = (7, 0),
) -> tuple[int, int]:
    """Parse 'HH:MM' into (hour, minute), falling back cleanly on invalid input."""
    if isinstance(text, str):
        match = _TIME_RE.match(text.strip())
        if match:
            hour = int(match.group(1))
            minute = int(match.group(2))
            if 0 <= hour <= 23 and 0 <= minute <= 59:
                return (hour, minute)
    return fallback


def format_time_hm(hour: int, minute: int) -> str:
    """Format hour and minute as zero-padded 24-hour 'HH:MM'."""
    return f'{int(hour) % 24:02d}:{int(minute) % 60:02d}'


def resolve_scheme(
    mode: str,
    light_time: str = DEFAULT_LIGHT_TIME,
    dark_time: str = DEFAULT_DARK_TIME,
    now: datetime | None = None,
) -> str:
    """Resolve effective appearance scheme ('light' or 'dark') for mode & local time."""
    if mode == 'dark':
        return 'dark'
    if mode != 'auto':
        return 'light'

    current = now if now is not None else datetime.now()
    cur_min = current.hour * 60 + current.minute
    lh, lm = parse_time_str(light_time, (7, 0))
    dh, dm = parse_time_str(dark_time, (19, 0))
    light_min = lh * 60 + lm
    dark_min = dh * 60 + dm

    if light_min == dark_min:
        return 'light'
    if light_min < dark_min:
        return 'light' if light_min <= cur_min < dark_min else 'dark'
    # Inverted schedule (e.g. light starts 20:00, dark starts 06:00).
    return 'dark' if dark_min <= cur_min < light_min else 'light'


def describe_auto_schedule(
    light_time: str,
    dark_time: str,
    now: datetime | None = None,
) -> str:
    """Human-readable status line for auto mode."""
    lh, lm = parse_time_str(light_time, (7, 0))
    dh, dm = parse_time_str(dark_time, (19, 0))
    lt = format_time_hm(lh, lm)
    dt = format_time_hm(dh, dm)
    if lt == dt:
        return f'Light and dark times are both {lt} — staying Light'
    scheme = resolve_scheme('auto', lt, dt, now=now)
    if scheme == 'light':
        return f'Active now: Light · switches to Dark at {dt}'
    return f'Active now: Dark · switches to Light at {lt}'


# ---------------------------------------------------------------------------
# Palette derivation & live GTK3 shell CSS
# ---------------------------------------------------------------------------

def _accent_tint_bases(accent_rgb: tuple[int, int, int]) -> tuple[tuple[int, int, int], tuple[int, int, int]]:
    """Derive controlled light and dark tint bases from any accent color.

    Clamping saturation and lightness prevents extreme custom accents (such as
    pure white or pure black or neon hues) from washing out tinted surfaces.
    """
    h, l, s = _rgb_to_hls(accent_rgb)
    # Near-achromatic colors stay subtly neutral.
    tint_s_light = min(s, 0.68)
    tint_l_light = max(0.42, min(0.68, l if s >= 0.08 else 0.56))
    tint_s_dark = min(s, 0.62)
    tint_l_dark = max(0.16, min(0.36, l * 0.55 if s >= 0.08 else 0.24))
    return (
        _hls_to_rgb(h, tint_l_light, tint_s_light),
        _hls_to_rgb(h, tint_l_dark, tint_s_dark),
    )


def compute_palette(
    scheme: str,
    accent_hex: str = DEFAULT_ACCENT,
    tinted: bool = DEFAULT_TINTED,
) -> dict[str, object]:
    """Compute a complete, contrast-verified surface & accent palette.

    When (scheme='light', accent_hex='1766D8', tinted=False), all surface and
    accent colors match LumenStep's existing default shell & settings look.
    """
    eff_scheme = 'dark' if scheme == 'dark' else 'light'
    accent_clean = normalize_hex(accent_hex, DEFAULT_ACCENT)
    accent_rgb = hex_to_rgb(accent_clean)
    is_default_light = (
        eff_scheme == 'light'
        and accent_clean == DEFAULT_ACCENT
        and not tinted
    )

    tint_light, tint_dark = _accent_tint_bases(accent_rgb)
    accent_fg = pick_on_color(accent_rgb)

    # Hover variant of accent: noticeably shifted with its own guaranteed ink.
    ah, al, asat = _rgb_to_hls(accent_rgb)
    if al > 0.35:
        accent_hover_rgb = _hls_to_rgb(ah, max(0.08, al - 0.07), min(1.0, asat * 1.04))
    else:
        accent_hover_rgb = _hls_to_rgb(ah, min(0.92, al + 0.09), min(1.0, asat * 1.04))
    if is_default_light:
        accent_hover_rgb = (20, 88, 188)  # #1458bc from displays.py
    accent_hover_fg = pick_on_color(accent_hover_rgb)

    if eff_scheme == 'light':
        if not tinted:
            window_bg = (243, 245, 249)     # #f3f5f9
            sidebar_bg = (230, 235, 243)    # #e6ebf3
            card_bg = (255, 255, 255)       # #ffffff
            card_border = (225, 230, 237)   # #e1e6ed
            canvas_bg = (234, 240, 248)     # #eaf0f8
            canvas_border = (215, 224, 237) # #d7e0ed
            fg_primary = (25, 34, 55)       # #192237
            fg_secondary = (89, 103, 130)   # #596782
            fg_disabled = (133, 139, 153)   # #858b99
            panel_rgb = (17, 28, 64)
            panel_alpha = 0.82
            dock_rgb = (225, 237, 255)
            dock_alpha = 0.96
            dock_border_rgb = (255, 255, 255)
            dock_border_alpha = 0.45
            menu_bg = (250, 251, 255)       # #fafbff
            menu_border = (199, 203, 216)   # #c7cbd8
            menu_fg = (35, 42, 58)          # #232a3a
            menu_accel = (105, 116, 137)    # #697489
            popover_bg = (247, 249, 252)
            popover_border = (208, 215, 227)
            dialog_bg = window_bg
            switch_trough = (198, 207, 222)
            scale_trough = (216, 224, 236)
            disabled_bg = (215, 224, 237)   # #d7e0ed
            disabled_fg = (124, 138, 163)   # #7c8aa3
            strip_hover = (238, 244, 252)   # #eef4fc
            sidebar_hover = (220, 227, 239)
        else:
            window_bg = _mix_rgb((244, 245, 248), tint_light, 0.10)
            sidebar_bg = _mix_rgb((232, 235, 242), tint_light, 0.16)
            card_bg = _mix_rgb((255, 255, 255), tint_light, 0.045)
            card_border = _mix_rgb((220, 225, 234), tint_light, 0.22)
            canvas_bg = _mix_rgb((235, 239, 246), tint_light, 0.14)
            canvas_border = _mix_rgb((213, 220, 232), tint_light, 0.24)
            fg_primary = ensure_contrast(_mix_rgb((22, 29, 44), tint_dark, 0.18), window_bg, 7.5)
            fg_secondary = ensure_contrast(_mix_rgb((82, 95, 118), tint_dark, 0.16), window_bg, 4.7)
            fg_disabled = ensure_contrast(_mix_rgb((128, 136, 152), tint_dark, 0.12), card_bg, 3.0)
            panel_rgb = _mix_rgb((18, 22, 34), tint_dark, 0.48)
            panel_alpha = 0.86
            dock_rgb = _mix_rgb((232, 238, 248), tint_light, 0.34)
            dock_alpha = 0.96
            dock_border_rgb = _mix_rgb((255, 255, 255), tint_light, 0.24)
            dock_border_alpha = 0.52
            menu_bg = _mix_rgb((250, 251, 253), tint_light, 0.06)
            menu_border = _mix_rgb((200, 206, 219), tint_light, 0.25)
            menu_fg = ensure_contrast(_mix_rgb((31, 38, 52), tint_dark, 0.18), menu_bg, 7.5)
            menu_accel = ensure_contrast(_mix_rgb((96, 108, 130), tint_dark, 0.14), menu_bg, 4.6)
            popover_bg = _mix_rgb((247, 248, 251), tint_light, 0.08)
            popover_border = _mix_rgb((204, 211, 224), tint_light, 0.24)
            dialog_bg = window_bg
            switch_trough = _mix_rgb((196, 204, 218), tint_light, 0.22)
            scale_trough = _mix_rgb((214, 221, 234), tint_light, 0.20)
            disabled_bg = _mix_rgb((216, 222, 233), tint_light, 0.14)
            disabled_fg = ensure_contrast(_mix_rgb((118, 129, 150), tint_dark, 0.12), disabled_bg, 3.0)
            strip_hover = _mix_rgb(card_bg, tint_light, 0.12)
            sidebar_hover = _mix_rgb(sidebar_bg, tint_light, 0.14)

        panel_fg = (255, 255, 255)
        panel_hover = 'rgba(255, 255, 255, 0.19)'
        dock_hover = 'rgba(20, 40, 70, 0.09)'

        if is_default_light:
            btn_bg = (232, 239, 250)       # #e8effa
            btn_hover = (218, 230, 253)    # #dae6fd
            btn_fg = (23, 88, 183)         # #1758b7
            banner_bg = (232, 239, 250)    # #e8effa
            banner_fg = (23, 73, 153)      # #174999
            banner_border = (201, 219, 247)# #c9dbf7
        else:
            btn_bg = _mix_rgb(card_bg, tint_light, 0.14)
            btn_hover = _mix_rgb(card_bg, tint_light, 0.23)
            btn_fg = ensure_contrast(accent_rgb, btn_bg, 4.8)
            banner_bg = _mix_rgb(card_bg, tint_light, 0.14)
            banner_fg = ensure_contrast(accent_rgb, banner_bg, 4.8)
            banner_border = _mix_rgb(card_border, tint_light, 0.34)

        warning_fg = ensure_contrast((154, 52, 18), window_bg, 4.8)   # #9a3412
        error_bg = (253, 236, 236)         # #fdecec
        error_fg = (158, 31, 31)           # #9e1f1f
        error_border = (245, 194, 194)     # #f5c2c2
        input_bg = card_bg
        input_border = _mix_rgb(card_border, fg_secondary, 0.18)
        knob_bg = (255, 255, 255)
        scrollbar_bg = 'rgba(25, 34, 55, 0.24)'
        scrollbar_hover = 'rgba(25, 34, 55, 0.42)'
    else:
        if not tinted:
            window_bg = (21, 25, 35)       # #151923
            sidebar_bg = (16, 20, 29)      # #10141d
            card_bg = (30, 36, 51)         # #1e2433
            card_border = (46, 55, 77)     # #2e374d
            canvas_bg = (25, 31, 45)       # #191f2d
            canvas_border = (45, 54, 75)   # #2d364b
            fg_primary = (237, 242, 251)   # #edf2fb
            fg_secondary = (163, 177, 202) # #a3b1ca
            fg_disabled = (108, 120, 144)  # #6c7890
            panel_rgb = (11, 15, 26)
            panel_alpha = 0.88
            dock_rgb = (22, 28, 44)
            dock_alpha = 0.96
            dock_border_rgb = (255, 255, 255)
            dock_border_alpha = 0.16
            menu_bg = (29, 35, 50)         # #1d2332
            menu_border = (52, 63, 88)     # #343f58
            menu_fg = (237, 242, 251)
            menu_accel = (156, 170, 196)
            popover_bg = (28, 34, 49)
            popover_border = (54, 65, 92)
            dialog_bg = (24, 29, 41)
            switch_trough = (54, 65, 89)
            scale_trough = (48, 58, 80)
            disabled_bg = (39, 46, 63)
            disabled_fg = (122, 134, 158)
            strip_hover = (39, 47, 67)
            sidebar_hover = (27, 34, 49)
        else:
            window_bg = _mix_rgb((19, 22, 30), tint_dark, 0.22)
            sidebar_bg = _mix_rgb((14, 17, 24), tint_dark, 0.26)
            card_bg = _mix_rgb((28, 33, 45), tint_dark, 0.25)
            card_border = _mix_rgb((46, 53, 72), tint_light, 0.24)
            canvas_bg = _mix_rgb((23, 27, 38), tint_dark, 0.24)
            canvas_border = _mix_rgb((44, 51, 70), tint_light, 0.22)
            fg_primary = ensure_contrast(_mix_rgb((239, 243, 251), tint_light, 0.08), card_bg, 9.0)
            fg_secondary = ensure_contrast(_mix_rgb((168, 180, 204), tint_light, 0.14), card_bg, 5.2)
            fg_disabled = ensure_contrast(_mix_rgb((118, 129, 152), tint_light, 0.08), card_bg, 3.0)
            panel_rgb = _mix_rgb((11, 14, 22), tint_dark, 0.42)
            panel_alpha = 0.90
            dock_rgb = _mix_rgb((20, 24, 36), tint_dark, 0.40)
            dock_alpha = 0.96
            dock_border_rgb = _mix_rgb((255, 255, 255), tint_light, 0.28)
            dock_border_alpha = 0.20
            menu_bg = _mix_rgb((26, 31, 43), tint_dark, 0.24)
            menu_border = _mix_rgb((50, 59, 80), tint_light, 0.26)
            menu_fg = ensure_contrast(_mix_rgb((239, 243, 251), tint_light, 0.06), menu_bg, 9.0)
            menu_accel = ensure_contrast(_mix_rgb((162, 175, 199), tint_light, 0.12), menu_bg, 4.8)
            popover_bg = _mix_rgb((25, 30, 42), tint_dark, 0.24)
            popover_border = _mix_rgb((52, 61, 82), tint_light, 0.26)
            dialog_bg = _mix_rgb(window_bg, card_bg, 0.25)
            switch_trough = _mix_rgb((52, 60, 82), tint_dark, 0.25)
            scale_trough = _mix_rgb((46, 54, 74), tint_dark, 0.24)
            disabled_bg = _mix_rgb((38, 44, 60), tint_dark, 0.18)
            disabled_fg = ensure_contrast(_mix_rgb((126, 138, 160), tint_light, 0.08), disabled_bg, 3.0)
            strip_hover = _mix_rgb(card_bg, tint_light, 0.12)
            sidebar_hover = _mix_rgb(sidebar_bg, tint_light, 0.14)

        panel_fg = (243, 246, 252)
        panel_hover = 'rgba(255, 255, 255, 0.16)'
        dock_hover = 'rgba(255, 255, 255, 0.16)'

        btn_bg = _mix_rgb(card_bg, tint_light, 0.22)
        btn_hover = _mix_rgb(card_bg, tint_light, 0.32)
        btn_fg = ensure_contrast(_mix_rgb((236, 242, 252), tint_light, 0.30), btn_bg, 5.5)
        banner_bg = _mix_rgb(card_bg, tint_dark, 0.35)
        banner_fg = ensure_contrast(_mix_rgb((228, 237, 252), tint_light, 0.35), banner_bg, 5.2)
        banner_border = _mix_rgb(card_border, tint_light, 0.35)

        warning_fg = ensure_contrast((253, 186, 116), window_bg, 5.5)  # #fdba74
        error_bg = (59, 27, 34)
        error_fg = (254, 202, 202)
        error_border = (127, 47, 60)
        input_bg = _mix_rgb(window_bg, card_bg, 0.55)
        input_border = _mix_rgb(card_border, fg_secondary, 0.16)
        knob_bg = (244, 247, 252)
        scrollbar_bg = 'rgba(237, 242, 251, 0.24)'
        scrollbar_hover = 'rgba(237, 242, 251, 0.44)'

    # Ensure accent border stays visible even if user selects near-white on light or near-black on dark.
    if contrast_ratio(accent_rgb, card_bg) < 1.8:
        accent_outline = ensure_contrast(accent_rgb, card_bg, 3.2)
    else:
        accent_outline = accent_rgb

    # Slider / switch fill must also remain distinguishable from its trough.
    accent_control = (
        accent_rgb
        if contrast_ratio(accent_rgb, scale_trough) >= 1.7
        else ensure_contrast(accent_rgb, scale_trough, 3.0)
    )
    accent_text_on_card = ensure_contrast(accent_rgb, card_bg, 4.6)
    destructive_bg = (220, 38, 38) if eff_scheme == 'light' else (185, 28, 28)
    destructive_fg = pick_on_color(destructive_bg)

    return {
        'scheme': eff_scheme,
        'accent_hex': accent_clean,
        'tinted': bool(tinted),
        'is_default_light': is_default_light,
        'accent': accent_rgb,
        'accent_fg': accent_fg,
        'accent_hover': accent_hover_rgb,
        'accent_hover_fg': accent_hover_fg,
        'accent_outline': accent_outline,
        'accent_control': accent_control,
        'accent_text_on_card': accent_text_on_card,
        'window_bg': window_bg,
        'sidebar_bg': sidebar_bg,
        'sidebar_hover': sidebar_hover,
        'card_bg': card_bg,
        'card_border': card_border,
        'canvas_bg': canvas_bg,
        'canvas_border': canvas_border,
        'fg_primary': fg_primary,
        'fg_secondary': fg_secondary,
        'fg_disabled': fg_disabled,
        'panel_bg': _css_rgba(panel_rgb, panel_alpha),
        'panel_rgb': panel_rgb,
        'panel_fill': (*panel_rgb, panel_alpha),
        'panel_fg': panel_fg,
        'panel_hover': panel_hover,
        'dock_bg': _css_rgba(dock_rgb, dock_alpha),
        'dock_rgb': dock_rgb,
        'dock_fill': (*dock_rgb, dock_alpha),
        'dock_rim': (*dock_border_rgb, dock_border_alpha),
        'dock_border': _css_rgba(dock_border_rgb, dock_border_alpha),
        'dock_hover': dock_hover,
        'menu_bg': menu_bg,
        'menu_border': menu_border,
        'menu_fg': menu_fg,
        'menu_accel': menu_accel,
        'popover_bg': popover_bg,
        'popover_border': popover_border,
        'dialog_bg': dialog_bg,
        'btn_bg': btn_bg,
        'btn_hover': btn_hover,
        'btn_fg': btn_fg,
        'banner_bg': banner_bg,
        'banner_fg': banner_fg,
        'banner_border': banner_border,
        'warning_fg': warning_fg,
        'error_bg': error_bg,
        'error_fg': error_fg,
        'error_border': error_border,
        'switch_trough': switch_trough,
        'scale_trough': scale_trough,
        'disabled_bg': disabled_bg,
        'disabled_fg': disabled_fg,
        'strip_hover': strip_hover,
        'input_bg': input_bg,
        'input_border': input_border,
        'knob_bg': knob_bg,
        'scrollbar_bg': scrollbar_bg,
        'scrollbar_hover': scrollbar_hover,
        'destructive_bg': destructive_bg,
        'destructive_fg': destructive_fg,
        'accent_contrast': contrast_ratio(accent_rgb, accent_fg),
        'text_contrast': contrast_ratio(fg_primary, card_bg),
        'note_contrast': contrast_ratio(fg_secondary, window_bg),
        'button_contrast': contrast_ratio(btn_fg, btn_bg),
    }


def highlight_panel_anchor(surface, anchor):
    """Keep the invoking button lit until its card disappears."""
    if anchor is None:
        return
    context = anchor.get_style_context()
    context.add_class('panel-open')

    def clear(widget):
        context.remove_class('panel-open')
        widget.disconnect(handler)

    handler = surface.connect('unmap', clear)


def panel_popover(anchor):
    """Keep GTK's popup grab and positioning, painting the card inside the tail."""
    popup = Gtk.Popover.new(anchor)
    popup.set_position(Gtk.PositionType.BOTTOM)
    popup.set_constrain_to(Gtk.PopoverConstraint.NONE)
    popup.get_style_context().add_class('panel-popup')
    popup.connect('map', lambda widget: highlight_panel_anchor(widget, widget.get_relative_to()))
    return popup


def build_shell_css(
    scheme: str,
    accent_hex: str = DEFAULT_ACCENT,
    tinted: bool = DEFAULT_TINTED,
    font_family: str = DEFAULT_FONT_FAMILY,
    font_size: int = DEFAULT_FONT_SIZE,
) -> str:
    """Build valid GTK 3.24 CSS covering panel, menus, dock, settings, displays, power, and dialogs."""
    p = compute_palette(scheme, accent_hex, tinted)
    family = sanitize_font_family(font_family)
    size = sanitize_font_size(font_size)

    css_family = f'"{family}", "Inter", sans-serif'
    bar_size = max(10, size - 1)       # 13px at default 14px
    logo_size = size + 1               # 15px at default 14px
    indicator_size = max(10, size - 2) # 12px at default 14px
    heading_size = size + 10           # 24px at default 14px
    note_size = max(10, size - 1)      # 13px at default 14px
    subtle_size = max(10, size - 2)    # 12px at default 14px
    preview_title_size = size + 4

    c = {
        'accent': _css_hex(p['accent']),
        'accent_fg': _css_hex(p['accent_fg']),
        'accent_hover': _css_hex(p['accent_hover']),
        'accent_hover_fg': _css_hex(p['accent_hover_fg']),
        'accent_outline': _css_hex(p['accent_outline']),
        'accent_control': _css_hex(p['accent_control']),
        'accent_text': _css_hex(p['accent_text_on_card']),
        'window_bg': _css_hex(p['window_bg']),
        'sidebar_bg': _css_hex(p['sidebar_bg']),
        'sidebar_hover': _css_hex(p['sidebar_hover']),
        'card_bg': _css_hex(p['card_bg']),
        'card_border': _css_hex(p['card_border']),
        'canvas_bg': _css_hex(p['canvas_bg']),
        'canvas_border': _css_hex(p['canvas_border']),
        'fg': _css_hex(p['fg_primary']),
        'fg_note': _css_hex(p['fg_secondary']),
        'fg_disabled': _css_hex(p['fg_disabled']),
        'panel_bg': p['panel_bg'],
        'panel_fg': _css_hex(p['panel_fg']),
        'panel_hover': p['panel_hover'],
        'dock_bg': p['dock_bg'],
        'dock_border': p['dock_border'],
        'dock_hover': p['dock_hover'],
        'menu_bg': _css_hex(p['menu_bg']),
        'menu_border': _css_hex(p['menu_border']),
        'menu_fg': _css_hex(p['menu_fg']),
        'menu_accel': _css_hex(p['menu_accel']),
        'popover_bg': _css_hex(p['popover_bg']),
        'popover_border': _css_hex(p['popover_border']),
        'dialog_bg': _css_hex(p['dialog_bg']),
        'btn_bg': _css_hex(p['btn_bg']),
        'btn_hover': _css_hex(p['btn_hover']),
        'btn_fg': _css_hex(p['btn_fg']),
        'banner_bg': _css_hex(p['banner_bg']),
        'banner_fg': _css_hex(p['banner_fg']),
        'banner_border': _css_hex(p['banner_border']),
        'warning_fg': _css_hex(p['warning_fg']),
        'error_bg': _css_hex(p['error_bg']),
        'error_fg': _css_hex(p['error_fg']),
        'error_border': _css_hex(p['error_border']),
        'switch_trough': _css_hex(p['switch_trough']),
        'scale_trough': _css_hex(p['scale_trough']),
        'disabled_bg': _css_hex(p['disabled_bg']),
        'disabled_fg': _css_hex(p['disabled_fg']),
        'strip_hover': _css_hex(p['strip_hover']),
        'input_bg': _css_hex(p['input_bg']),
        'input_border': _css_hex(p['input_border']),
        'knob_bg': _css_hex(p['knob_bg']),
        'scrollbar_bg': p['scrollbar_bg'],
        'scrollbar_hover': p['scrollbar_hover'],
        'destructive_bg': _css_hex(p['destructive_bg']),
        'destructive_fg': _css_hex(p['destructive_fg']),
    }

    # Subtle border on checked buttons only when accent matches surface closely.
    accent_btn_border = (
        f'1px solid {c["accent_outline"]}'
        if p['accent_outline'] != p['accent']
        else '1px solid transparent'
    )
    if p['scheme'] == 'light':
        dock_edge = _css_rgba(_mix_rgb(p['card_border'], p['fg_secondary'], 0.22), 0.72)
        dock_top_highlight = 'rgba(255, 255, 255, 0.62)'
        dock_btn_highlight = 'rgba(255, 255, 255, 0.36)'
        dock_active = 'rgba(20, 40, 70, 0.16)'
    else:
        dock_edge = c['dock_border']
        dock_top_highlight = 'rgba(255, 255, 255, 0.12)'
        dock_btn_highlight = 'rgba(255, 255, 255, 0.10)'
        dock_active = 'rgba(255, 255, 255, 0.24)'

    return f"""
/* LumenStep live appearance theme ({p['scheme']} · #{p['accent_hex']} · tinted={int(p['tinted'])}) */

/* Panel */
#bar {{
    background: {c['panel_bg']};
    padding: 0 14px;
}}
#bar menubar > menuitem {{
    padding: 0 10px;
    min-width: 0;
    border-radius: 6px;
}}
#bar menubar > menuitem > check,
#bar menubar > menuitem > radio {{
    min-width: 0;
    min-height: 0;
    margin: 0;
    padding: 0;
    border: none;
}}
#bar button > label,
#bar button > box > label,
#bar > label,
#bar menubar > menuitem > label,
#bar #active-app {{
    color: {c['panel_fg']};
    font-family: {css_family};
    font-size: {bar_size}px;
}}
#bar #logo {{
    min-width: 28px;
}}
#bar #active-app > label,
#bar #logo > label,
#bar #logo > box > label {{
    font-weight: bold;
    font-size: {logo_size}px;
}}
#bar button.indicator > label,
#bar button.indicator > box > label,
#bar button.indicator > widget > box > label {{
    color: {c['panel_fg']};
    font-family: {css_family};
    font-size: {indicator_size}px;
}}
#bar button > image,
#bar button > box > image,
#bar button > widget > box > image,
#bar button.indicator > image,
#bar button.indicator > box > image,
#bar button.indicator > widget > box > image {{
    color: {c['panel_fg']};
    -gtk-icon-palette: success #73dead, warning #ffcb80, error #ff9ba9;
}}
#bar button.panel-open,
#bar button:hover,
#bar menubar > menuitem:hover {{
    background: {c['panel_hover']};
}}

/* Dock */
#dock {{
    background: {c['dock_bg']};
    border: 1px solid {dock_edge};
    box-shadow: inset 0 1px 0 {dock_top_highlight};
    border-radius: 16px;
    padding: 3px;
    color: {c['fg']};
}}
#dock button {{
    padding: 0;
    border: none;
    border-radius: 13px;
    transition: background-color 90ms ease-out, border-radius 90ms ease-out, box-shadow 90ms ease-out;
}}
#dock button:hover {{
    background: {c['dock_hover']};
    border-radius: 13px;
    box-shadow: inset 0 1px 0 {dock_btn_highlight};
}}
#dock button:focus {{
    box-shadow: inset 0 0 0 2px {c['accent_outline']};
}}
#dock button:active {{
    background: {dock_active};
    border-radius: 9px;
    box-shadow: none;
}}
#dock .dock-sep {{
    background: alpha({c['fg']},0.24);
    min-width: 2px;
    margin: 0 5px;
}}

#library {{
    background:{c['window_bg']};
    border:1px solid {c['card_border']};
}}
#library label {{color:{c['fg']}; font-family:{css_family}; font-size:{size}px;}}
#library #hint {{color:{c['fg_note']}; font-size:{subtle_size}px;}}
#library entry, #library button {{
    background:{c['input_bg']};
    color:{c['fg']};
    border:1px solid {c['input_border']};
    text-shadow:none;
    font-family:{css_family};
    font-size:{preview_title_size}px;
}}
#library entry:focus, #library button:focus {{border-color:{c['accent_outline']};}}
#library entry image, #library entry placeholder {{color:{c['fg_note']};}}
#library button:hover, #library flowboxchild:hover {{background:{c['sidebar_hover']};}}
#library flowboxchild:selected {{
    background:alpha({c['accent_outline']},.13);
    box-shadow:inset 0 0 0 2px {c['accent_outline']};
}}
#dock-menu {{
    background: {c['menu_bg']};
    border: 1px solid {c['menu_border']};
    border-radius: 12px;
    padding: 5px;
}}
#dock-menu list, #dock-menu viewport {{background:transparent;}}
#dock-menu row {{min-height:36px; padding:0 10px; border-radius:8px;}}
#dock-menu label {{color:{c['menu_fg']}; font-family:{css_family}; font-size:{size}px;}}
#dock-menu row:hover {{background:{c['dock_hover']};}}
#dock-menu row:selected {{background:{c['accent']};}}
#dock-menu row:selected label {{color:{c['accent_fg']};}}

/* Menus */
menu {{
    background: {c['menu_bg']};
    color: {c['menu_fg']};
    border: 1px solid {c['menu_border']};
    border-radius: 9px;
    padding: 5px;
}}
menuitem {{
    color: {c['menu_fg']};
    padding: 6px 16px;
    font-family: {css_family};
    font-size: {size}px;
    border-radius: 6px;
}}
menuitem > label, menuitem > box > label, menu menu > menuitem > label, menu menu > menuitem > box > label {{
    color: {c['menu_fg']};
}}
menu > menuitem:disabled > label, menu > menuitem:disabled > box > label {{
    color: {c['fg_disabled']};
}}
menu > menuitem > accelerator, menu > menuitem > label > accelerator {{
    color: {c['menu_accel']};
    font-family: {css_family};
    font-size: {subtle_size}px;
}}
menuitem:hover,
menu menuitem:hover {{
    background: {c['accent']};
    color: {c['accent_fg']};
}}
menu > menuitem:hover > label,
menu > menuitem:hover > box > label,
menu > menuitem:hover > accel-label,
menu > menuitem:hover > label > accelerator,
menu > menuitem:hover > box > label > accelerator,
menu > menuitem:hover > accelerator {{
    color: {c['accent_fg']};
}}
menu separator {{
    background: {c['card_border']};
    min-height: 1px;
    margin: 4px 8px;
}}

/* Popovers (including panel Media Controls popover) */
popover,
popover.background {{
    background: {c['popover_bg']};
    color: {c['fg']};
    border: 1px solid {c['popover_border']};
    border-radius: 12px;
    font-family: {css_family};
    font-size: {size}px;
}}
popover.background.panel-popup {{
    background: transparent;
    border: none;
    box-shadow: none;
    padding: 0;
}}
popover.panel-popup > box {{
    background: {c['card_bg']};
    border: 1px solid {c['card_border']};
    border-radius: 14px;
    padding: 12px;
}}
popover label,
#bar popover label {{
    color: {c['fg']};
}}
popover .note,
#bar popover .note {{
    color: {c['fg_note']};
    font-size: {note_size}px;
}}
popover separator {{
    background: {c['card_border']};
    min-height: 1px;
}}
popover button,
#bar popover button {{
    background: {c['btn_bg']};
    color: {c['btn_fg']};
    border: 1px solid transparent;
    border-radius: 8px;
    box-shadow: none;
    text-shadow: none;
    transition: background-color 80ms ease-out, border-radius 80ms ease-out;
    padding: 6px 12px;
}}
popover button label,
popover button > label,
popover button image,
#bar popover button label,
#bar popover button > label,
#bar popover button image {{
    color: {c['btn_fg']};
}}
popover button:hover {{
    background: {c['btn_hover']};
}}
popover button:active {{
    background: {c['btn_hover']};
    border-radius: 5px;
}}
popover button:disabled {{
    background: {c['disabled_bg']};
    color: {c['disabled_fg']};
}}
popover button:disabled label,
popover button:disabled image {{
    color: {c['disabled_fg']};
}}
popover .media-section-title {{
    color: {c['fg_note']};
    font-weight: 600;
    font-size: {note_size}px;
}}
popover button.media-mute {{
    padding: 3px 10px;
    border-radius: 99px;
    font-size: {subtle_size}px;
    border: 1px solid transparent;
}}
popover button.media-mute:active {{
    border-radius: 12px;
}}
popover button.media-mute label,
popover button.media-mute image {{
    color: {c['btn_fg']};
}}
popover button.media-mute.muted,
popover button.media-mute.muted:hover {{
    background: {c['error_bg']};
    color: {c['error_fg']};
    border: 1px solid {c['error_border']};
}}
popover button.media-mute.muted label,
popover button.media-mute.muted image {{
    color: {c['error_fg']};
}}
popover button.media-test-btn {{
    background: {c['btn_bg']};
    color: {c['btn_fg']};
    border: 1px solid {c['banner_border']};
    border-radius: 8px;
    font-weight: 600;
}}
popover button.media-test-btn:hover {{
    background: {c['btn_hover']};
}}
popover button.media-test-btn:active {{
    border-radius: 5px;
}}
popover button.media-settings-btn,
popover button.media-selector {{
    background: transparent;
    color: {c['fg']};
    font-weight: 600;
    border: 1px solid transparent;
    border-radius: 8px;
    padding: 6px 10px;
}}
popover button.media-settings-btn:hover,
popover button.media-selector:hover {{
    background: {c['btn_bg']};
}}
popover button.media-selector:active {{
    border-radius: 5px;
}}
popover button.media-now-playing-btn {{
    background: {c['btn_bg']};
    color: {c['btn_fg']};
    border: 1px solid {c['banner_border']};
    border-radius: 99px;
    padding: 6px 12px;
}}
popover button.media-now-playing-btn label,
popover button.media-now-playing-btn image {{
    color: {c['btn_fg']};
}}
popover button.media-now-playing-btn:hover {{
    background: {c['btn_hover']};
}}
popover button.media-now-playing-btn:active {{
    border-radius: 10px;
}}
popover button.media-footer-outlined {{
    background: {c['card_bg']};
    color: {c['fg']};
    border: 1px solid {c['input_border']};
    border-radius: 99px;
    padding: 6px 12px;
}}
popover button.media-footer-outlined label,
popover button.media-footer-outlined image {{
    color: {c['fg']};
}}
popover button.media-footer-outlined:hover {{
    background: {c['strip_hover']};
    border-color: {c['accent_outline']};
}}
popover button.media-footer-outlined:active {{
    border-radius: 10px;
}}
popover button.media-selector label,
popover button.media-selector image {{
    color: {c['fg']};
}}
popover button.media-selector:disabled {{
    background: {c['disabled_bg']};
    border-color: {c['card_border']};
}}
popover button.media-selector:disabled label,
popover button.media-selector:disabled image {{
    color: {c['disabled_fg']};
}}
popover button.media-selector label.media-section-title {{
    color: {c['fg_note']};
    font-weight: 400;
}}
popover .media-device-scroll {{
    background: {c['card_bg']};
    border: 1px solid {c['card_border']};
    border-radius: 8px;
}}
popover .media-device-scroll viewport {{
    background: transparent;
}}
popover .media-device-list {{
    padding: 4px;
}}
popover button.media-device-row {{
    background: transparent;
    color: {c['fg']};
    border-radius: 8px;
    padding: 5px 8px;
}}
popover button.media-device-row:hover {{
    background: {c['sidebar_hover']};
}}
popover button.media-device-row:active {{
    border-radius: 5px;
}}
popover button.media-device-row label,
popover button.media-device-row image {{
    color: {c['fg']};
}}
popover button.media-device-row.active,
popover button.media-device-row.active:hover {{
    background: {c['accent']};
    color: {c['accent_fg']};
}}
popover button.media-device-row.active label,
popover button.media-device-row.active image {{
    color: {c['accent_fg']};
    font-weight: 600;
}}
popover button.media-device-row:disabled,
popover button.media-device-row.unplugged {{
    background: transparent;
    border-color: transparent;
    color: {c['disabled_fg']};
}}
popover button.media-device-row:disabled label,
popover button.media-device-row.unplugged label {{
    color: {c['disabled_fg']};
}}
popover button.media-device-row.unplugged-first {{
    border-top: 1px solid {c['card_border']};
    border-radius: 0 0 8px 8px;
    margin-top: 3px;
    padding-top: 7px;
}}
popover label.media-unplugged-pill {{
    background: {c['btn_bg']};
    color: {c['disabled_fg']};
    border: 1px solid {c['card_border']};
    border-radius: 999px;
    padding: 1px 7px;
    font-size: 10px;
    font-weight: 600;
}}
popover scale trough {{
    background: {c['scale_trough']};
    border-radius: 4px;
    min-height: 6px;
}}
popover scale highlight {{
    background: {c['accent_control']};
    border-radius: 4px;
}}
popover scale.muted highlight {{
    background: {c['fg_disabled']};
}}
popover scale slider {{
    background: {c['knob_bg']};
    border: 1px solid {c['accent_outline']};
    border-radius: 99px;
}}
popover switch {{
    background: {c['switch_trough']};
    border: 1px solid {c['card_border']};
    border-radius: 99px;
    color: transparent;
}}
popover switch:checked {{
    background: {c['accent_control']};
    border-color: {c['accent_outline']};
}}
popover switch slider {{
    background: {c['knob_bg']};
    border-radius: 99px;
}}
popover switch image {{
    color: transparent;
}}
popover entry,
popover spinbutton,
popover spinbutton entry,
popover spinbutton text {{
    background: {c['input_bg']};
    color: {c['fg']};
    border-color: {c['input_border']};
    caret-color: {c['accent_text']};
    box-shadow: none;
    text-shadow: none;
    transition: none;
    font-family: {css_family};
    font-size: {size}px;
}}
popover entry {{
    border: 1px solid {c['input_border']};
    border-radius: 8px;
    padding: 4px 10px;
}}
popover spinbutton {{
    border: 1px solid {c['input_border']};
    border-radius: 8px;
    padding: 0;
}}
popover spinbutton entry {{
    background: transparent;
    border: none;
    border-radius: 7px 0 0 7px;
    padding: 0 6px;
    min-height: 0;
}}
popover entry:focus,
popover spinbutton:focus,
popover spinbutton entry:focus {{
    border-color: {c['accent_outline']};
}}
popover spinbutton button,
#bar popover spinbutton button {{
    background: transparent;
    color: {c['fg_note']};
    border: none;
    border-left: 1px solid {c['input_border']};
    border-radius: 0;
    padding: 2px 7px;
    min-width: 24px;
}}
popover spinbutton button image,
#bar popover spinbutton button image {{
    color: {c['fg_note']};
}}
popover spinbutton button.up,
#bar popover spinbutton button.up {{
    border-radius: 0 7px 7px 0;
}}
popover spinbutton button:hover,
#bar popover spinbutton button:hover {{
    background: {c['btn_hover']};
    color: {c['btn_fg']};
}}
popover spinbutton button:hover image,
#bar popover spinbutton button:hover image {{
    color: {c['btn_fg']};
}}
popover spinbutton button:disabled,
popover spinbutton:disabled,
popover spinbutton entry:disabled,
popover entry:disabled {{
    background: {c['disabled_bg']};
    color: {c['disabled_fg']};
}}

/* System Settings window & shared controls */
#preferences {{
    background: {c['window_bg']};
    color: {c['fg']};
    font-family: {css_family};
    font-size: {size}px;
}}
#preferences scrolledwindow,
#preferences viewport {{
    background: transparent;
    border: none;
}}
#preferences scrollbar {{
    background: transparent;
    border: none;
}}
#preferences scrollbar slider {{
    background: {c['scrollbar_bg']};
    border-radius: 99px;
    min-width: 6px;
    min-height: 24px;
}}
#preferences scrollbar slider:hover {{
    background: {c['scrollbar_hover']};
}}
#preferences .sidebar {{
    background: {c['sidebar_bg']};
    color: {c['fg']};
    padding: 18px 10px;
}}
#preferences .sidebar row {{
    color: {c['fg']};
    border-radius: 8px;
    padding: 10px 12px;
    margin: 2px 0;
}}
#preferences .sidebar row label,
#preferences .sidebar row image {{
    color: {c['fg']};
}}
#preferences .sidebar row:hover:not(:selected) {{
    background: {c['sidebar_hover']};
}}
#preferences .sidebar row:selected {{
    background: {c['accent']};
    color: {c['accent_fg']};
    border: {accent_btn_border};
}}
#preferences .sidebar row:selected label,
#preferences .sidebar row:selected image {{
    color: {c['accent_fg']};
}}
#preferences .heading {{
    color: {c['fg']};
    font-family: {css_family};
    font-weight: bold;
    font-size: {heading_size}px;
    margin: 0 0 4px;
}}
#preferences .note {{
    color: {c['fg_note']};
    font-family: {css_family};
    font-size: {note_size}px;
}}
#setting-row {{
    background: {c['card_bg']};
    color: {c['fg']};
    border: 1px solid {c['card_border']};
    border-radius: 10px;
    padding: 12px 16px;
}}
#preferences .appearance-card {{
    background: {c['card_bg']};
    color: {c['fg']};
    border: 1px solid {c['card_border']};
    border-radius: 10px;
    padding: 11px 15px;
}}
#setting-row label,
#setting-row image,
#preferences .appearance-card label,
#preferences .appearance-card image {{
    color: {c['fg']};
}}
#setting-row .note,
#preferences .appearance-card .note {{
    color: {c['fg_note']};
}}
#preferences button {{
    background: {c['btn_bg']};
    color: {c['btn_fg']};
    border: 0;
    border-radius: 7px;
    box-shadow: none;
    text-shadow: none;
    transition: none;
    padding: 6px 12px;
    font-family: {css_family};
    font-size: {size}px;
}}
#preferences button label,
#preferences button image {{
    color: {c['btn_fg']};
}}
#preferences button:hover {{
    background: {c['btn_hover']};
}}
#preferences button:checked,
#preferences button:checked:hover {{
    background: {c['accent']};
    color: {c['accent_fg']};
    border: {accent_btn_border};
}}
#preferences button:checked label,
#preferences button:checked image {{
    color: {c['accent_fg']};
}}
#preferences button:disabled {{
    background: {c['disabled_bg']};
    color: {c['disabled_fg']};
}}
#preferences button:disabled label,
#preferences button:disabled image {{
    color: {c['disabled_fg']};
}}
#preferences scale trough {{
    background: {c['scale_trough']};
    border-radius: 4px;
    min-height: 6px;
}}
#preferences scale highlight {{
    background: {c['accent_control']};
    border-radius: 4px;
}}
#preferences scale slider {{
    background: {c['knob_bg']};
    border: 1px solid {c['accent_outline']};
    border-radius: 99px;
    min-width: 16px;
    min-height: 16px;
    box-shadow: none;
}}
#preferences scale value {{
    color: {c['fg_note']};
}}
#preferences switch {{
    background: {c['switch_trough']};
    border: 1px solid {c['card_border']};
    border-radius: 99px;
    color: transparent;
}}
#preferences switch:checked {{
    background: {c['accent_control']};
    border-color: {c['accent_outline']};
}}
#preferences switch slider {{
    background: {c['knob_bg']};
    border-radius: 99px;
}}
#preferences switch image,
#preferences .appearance-card switch image,
#setting-row switch image {{
    color: transparent;
}}
#preferences entry,
#preferences spinbutton,
#preferences spinbutton text {{
    background: {c['input_bg']};
    color: {c['fg']};
    border-color: {c['input_border']};
    caret-color: {c['accent_text']};
    font-family: {css_family};
    font-size: {size}px;
}}
#preferences spinbutton {{
    border: 1px solid {c['input_border']};
    border-radius: 7px;
    padding: 0;
}}
#preferences spinbutton button {{
    background: transparent;
    color: {c['fg_note']};
    border-radius: 0;
    padding: 2px 4px;
    min-width: 18px;
}}
#preferences spinbutton button:hover {{
    background: {c['btn_bg']};
    color: {c['btn_fg']};
}}
#preferences combobox button.combo {{
    background: {c['input_bg']};
    color: {c['fg']};
    border: 1px solid {c['input_border']};
    border-radius: 7px;
    padding: 5px 10px;
}}
#preferences combobox button.combo label,
#preferences combobox button.combo arrow {{
    color: {c['fg']};
}}
#preferences combobox button.combo:hover {{
    background: {c['strip_hover']};
    border-color: {c['accent_outline']};
}}

/* Power page */
#preferences .power-warning {{
    color: {c['warning_fg']};
    font-family: {css_family};
    font-size: {note_size}px;
}}
#preferences button.power-btn {{
    background: {c['card_bg']};
    color: {c['fg']};
    border: 1px solid {c['input_border']};
    border-radius: 8px;
    padding: 6px 14px;
    transition: background-color 80ms ease-out, border-radius 80ms ease-out;
}}
#preferences button.power-btn label,
#preferences button.power-btn image {{
    color: {c['fg']};
}}
#preferences button.power-btn:hover {{
    background: {c['strip_hover']};
    border-color: {c['accent_outline']};
}}
#preferences button.power-btn:active {{
    border-radius: 5px;
}}
#preferences button.power-btn:disabled {{
    background: {c['disabled_bg']};
    color: {c['disabled_fg']};
    border-color: {c['card_border']};
}}
#preferences button.power-btn:disabled label,
#preferences button.power-btn:disabled image {{
    color: {c['disabled_fg']};
}}

/* Displays page */
.displays-canvas-frame,
#preferences .displays-canvas-frame {{
    background: {c['canvas_bg']};
    border: 1px solid {c['canvas_border']};
    border-radius: 10px;
    padding: 4px;
}}
.displays-strip button,
#preferences .displays-strip button {{
    background: {c['card_bg']};
    color: {c['fg']};
    border: 1px solid {c['canvas_border']};
    border-radius: 8px;
    transition: none;
    padding: 6px 12px;
}}
.displays-strip button label,
#preferences .displays-strip button label {{
    color: {c['fg']};
}}
.displays-strip button:hover:not(:checked),
#preferences .displays-strip button:hover:not(:checked) {{
    background: {c['strip_hover']};
}}
.displays-strip button:checked,
#preferences .displays-strip button:checked {{
    background: {c['accent']};
    color: {c['accent_fg']};
    border-color: {c['accent_outline']};
}}
.displays-strip button:checked label,
#preferences .displays-strip button:checked label {{
    color: {c['accent_fg']};
}}
.displays-card,
#preferences .displays-card {{
    background: {c['card_bg']};
    color: {c['fg']};
    border: 1px solid {c['card_border']};
    border-radius: 10px;
    padding: 10px 14px;
}}
.displays-banner,
#preferences .displays-banner {{
    background: {c['banner_bg']};
    color: {c['banner_fg']};
    border: 1px solid {c['banner_border']};
    border-radius: 8px;
    padding: 8px 12px;
    font-family: {css_family};
    font-size: {note_size}px;
}}
.displays-banner-error,
#preferences .displays-banner-error {{
    background: {c['error_bg']};
    color: {c['error_fg']};
    border: 1px solid {c['error_border']};
    border-radius: 8px;
    padding: 8px 12px;
    font-family: {css_family};
    font-size: {note_size}px;
}}
.displays-primary,
#preferences .displays-primary,
dialog .displays-primary {{
    background: {c['accent']};
    color: {c['accent_fg']};
    border: {accent_btn_border};
    transition: none;
    font-weight: bold;
}}
.displays-primary label,
#preferences .displays-primary label,
dialog .displays-primary label {{
    color: {c['accent_fg']};
}}
.displays-primary:hover,
#preferences .displays-primary:hover,
dialog .displays-primary:hover {{
    background: {c['accent_hover']};
    color: {c['accent_hover_fg']};
}}
.displays-primary:hover label,
#preferences .displays-primary:hover label,
dialog .displays-primary:hover label {{
    color: {c['accent_hover_fg']};
}}
.displays-primary:disabled,
#preferences .displays-primary:disabled,
dialog .displays-primary:disabled {{
    background: {c['disabled_bg']};
    color: {c['disabled_fg']};
}}
.displays-primary:disabled label,
#preferences .displays-primary:disabled label,
dialog .displays-primary:disabled label {{
    color: {c['disabled_fg']};
}}
.displays-subtle,
#preferences .displays-subtle {{
    color: {c['fg_note']};
    font-family: {css_family};
    font-size: {subtle_size}px;
}}

/* A transparent shell margin gives the session decision a real shadow. */
#session-review {{
    background: transparent;
    border: none;
    box-shadow: none;
}}
#session-card {{
    margin: 24px;
    padding: 20px 24px;
    background: {c['dialog_bg']};
    border: 1px solid {c['card_border']};
    border-radius: 18px;
    box-shadow: 0 6px 18px rgba(0,0,0,.24);
}}
#session-title {{
    font-size: {size+3}px;
    font-weight: bold;
    margin-bottom: 8px;
}}
#session-card .dialog-action-area {{
    padding: 22px 0 0;
}}
#session-card button {{
    min-width: 80px;
    padding: 6px 12px;
    color: {c['btn_fg']};
    background: {c['btn_bg']};
    border-radius: 10px;
}}
#session-card button label {{ color: {c['btn_fg']}; }}
#session-card button:hover {{ background: {c['btn_hover']}; }}
#session-card button:focus {{
    outline: 2px solid {c['accent']};
    outline-offset: 2px;
}}
#session-card #session-accept {{ background: {c['accent']}; }}
#session-card #session-accept label {{ color: {c['accent_fg']}; }}
#session-card button:active {{ box-shadow: inset 0 0 0 22px rgba(0,0,0,.12); }}

/* Dialogs & MessageDialogs (logout, suspend, errors, display confirm, color/font choosers) */
dialog,
dialog.background,
messagedialog,
messagedialog.background {{
    background: {c['dialog_bg']};
    color: {c['fg']};
    font-family: {css_family};
    font-size: {size}px;
}}
dialog label,
messagedialog label {{
    color: {c['fg']};
}}
dialog headerbar,
messagedialog headerbar {{
    background: {c['sidebar_bg']};
    color: {c['fg']};
    border-bottom: 1px solid {c['card_border']};
    box-shadow: none;
}}
dialog headerbar label,
messagedialog headerbar label {{
    color: {c['fg']};
}}
dialog .dialog-action-area,
messagedialog .dialog-action-area {{
    padding: 6px;
}}
dialog button,
messagedialog button {{
    background: {c['btn_bg']};
    color: {c['btn_fg']};
    border: 1px solid {c['card_border']};
    border-radius: 7px;
    box-shadow: none;
    text-shadow: none;
    transition: none;
    padding: 6px 14px;
    font-family: {css_family};
    font-size: {size}px;
}}
dialog button label,
messagedialog button label {{
    color: {c['btn_fg']};
}}
dialog button:hover,
messagedialog button:hover {{
    background: {c['btn_hover']};
}}
dialog button.suggested-action,
messagedialog button.suggested-action,
dialog button.default,
messagedialog button.default {{
    background: {c['accent']};
    color: {c['accent_fg']};
    border: {accent_btn_border};
    font-weight: bold;
}}
dialog button.suggested-action label,
messagedialog button.suggested-action label,
dialog button.default label,
messagedialog button.default label {{
    color: {c['accent_fg']};
}}
dialog button.destructive-action,
messagedialog button.destructive-action {{
    background: {c['destructive_bg']};
    color: {c['destructive_fg']};
    border-color: transparent;
}}
dialog button.destructive-action label,
messagedialog button.destructive-action label {{
    color: {c['destructive_fg']};
}}
dialog entry,
dialog spinbutton {{
    background: {c['input_bg']};
    color: {c['fg']};
    border: 1px solid {c['input_border']};
    border-radius: 6px;
}}

/* Tooltips */
tooltip,
tooltip.background {{
    background: {c['menu_bg']};
    color: {c['menu_fg']};
    border: 1px solid {c['menu_border']};
    border-radius: 7px;
    font-family: {css_family};
    font-size: {bar_size}px;
}}
tooltip label {{
    text-shadow: none;
    color: {c['menu_fg']};
}}

/* Appearance & Typography page components */
#preferences .appearance-section-title {{
    color: {c['fg']};
    font-weight: bold;
    font-size: {size}px;
}}
#preferences .appearance-badge {{
    background: {c['btn_bg']};
    color: {c['btn_fg']};
    border-radius: 99px;
    padding: 2px 10px;
    font-size: {subtle_size}px;
    font-weight: bold;
}}
#preferences .appearance-mode-card {{
    background: {c['window_bg']};
    color: {c['fg']};
    border: 2px solid {c['card_border']};
    border-radius: 12px;
    padding: 8px 8px 9px;
}}
#preferences .appearance-mode-card label {{
    color: {c['fg']};
    font-weight: 600;
    font-size: {note_size}px;
}}
#preferences .appearance-mode-card:hover {{
    background: {c['strip_hover']};
    border-color: {c['accent_outline']};
}}
#preferences .appearance-mode-card:checked,
#preferences .appearance-mode-card:checked:hover {{
    background: {c['card_bg']};
    color: {c['fg']};
    border: 2px solid {c['accent_outline']};
}}
#preferences .appearance-mode-card:checked label {{
    color: {c['accent_text']};
    font-weight: bold;
}}
#preferences .appearance-swatch {{
    background: transparent;
    border: none;
    border-radius: 99px;
    padding: 0;
    min-width: 34px;
    min-height: 34px;
}}
#preferences .appearance-swatch:hover {{
    background: {c['strip_hover']};
}}
#preferences .appearance-time-sep {{
    color: {c['fg_note']};
    font-weight: bold;
    padding: 0 2px;
}}
#preferences .appearance-schedule-note {{
    color: {c['accent_text']};
    font-size: {subtle_size}px;
}}
#preferences .appearance-contrast-chip-accent {{
    background: {c['accent']};
    color: {c['accent_fg']};
    border: {accent_btn_border};
    border-radius: 6px;
    padding: 3px 9px;
    font-size: {subtle_size}px;
    font-weight: bold;
}}
#preferences .appearance-contrast-chip-soft {{
    background: {c['btn_bg']};
    color: {c['btn_fg']};
    border-radius: 6px;
    padding: 3px 9px;
    font-size: {subtle_size}px;
}}
#preferences .appearance-preview-card {{
    background: {c['card_bg']};
    border: 1px solid {c['card_border']};
    border-radius: 10px;
    padding: 16px 18px;
}}
#preferences .appearance-preview-title {{
    color: {c['fg']};
    font-family: {css_family};
    font-weight: bold;
    font-size: {preview_title_size}px;
}}
#preferences .appearance-preview-body {{
    color: {c['fg']};
    font-family: {css_family};
    font-size: {size}px;
}}
#preferences .appearance-preview-meta {{
    color: {c['fg_note']};
    font-family: {css_family};
    font-size: {subtle_size}px;
}}
"""


# ---------------------------------------------------------------------------
# Runtime IPC file ($XDG_RUNTIME_DIR/lumen-appearance) & personal config
# ---------------------------------------------------------------------------

def format_runtime_line(scheme: str, accent_hex: str, tinted: bool) -> str:
    """Format the single-line ASCII runtime appearance token line.

    Format: '<light|dark> <RRGGBB> <0|1>\\n' (no leading '#' on hex accent).
    """
    eff_scheme = 'dark' if scheme == 'dark' else 'light'
    accent_clean = normalize_hex(accent_hex, DEFAULT_ACCENT)
    tint_flag = '1' if tinted else '0'
    return f'{eff_scheme} {accent_clean} {tint_flag}\n'


def _atomic_write_bytes(target: Path, payload: bytes, prefix: str) -> Path:
    target.parent.mkdir(parents=True, exist_ok=True)
    tmp_path = None
    try:
        with tempfile.NamedTemporaryFile(
            mode='wb',
            dir=str(target.parent),
            prefix=prefix,
            delete=False,
        ) as handle:
            tmp_path = Path(handle.name)
            handle.write(payload)
            handle.flush()
            try:
                os.fsync(handle.fileno())
            except OSError:
                pass
        os.replace(str(tmp_path), str(target))
        tmp_path = None
        return target
    finally:
        if tmp_path is not None:
            try:
                tmp_path.unlink(missing_ok=True)
            except OSError:
                pass


def write_runtime_appearance(
    scheme: str,
    accent_hex: str,
    tinted: bool,
    runtime_dir: Path | str | None = None,
) -> Path | None:
    """Atomically write effective appearance tokens to $XDG_RUNTIME_DIR/lumen-appearance."""
    if runtime_dir is None:
        env_dir = os.environ.get('XDG_RUNTIME_DIR')
        if not env_dir:
            return None
        base = Path(env_dir)
    else:
        base = Path(runtime_dir)

    target = base / 'lumen-appearance'
    line = format_runtime_line(scheme, accent_hex, tinted)
    payload = line.encode('ascii')
    return _atomic_write_bytes(target, payload, prefix='.lumen-appearance.')


def default_config_path(config_path: Path | str | None = None) -> Path:
    if config_path is not None:
        return Path(config_path)
    xdg = os.environ.get('XDG_CONFIG_HOME')
    root = Path(xdg) if xdg else (Path.home() / '.config')
    return root / 'lumenstep-appearance.json'


def default_state() -> dict[str, object]:
    return {
        'mode': DEFAULT_MODE,
        'light_time': DEFAULT_LIGHT_TIME,
        'dark_time': DEFAULT_DARK_TIME,
        'accent': DEFAULT_ACCENT,
        'tinted': DEFAULT_TINTED,
        'font_family': DEFAULT_FONT_FAMILY,
        'font_size': DEFAULT_FONT_SIZE,
    }


def sanitize_state(raw: dict | None) -> dict[str, object]:
    state = default_state()
    if not isinstance(raw, dict):
        return state
    mode = raw.get('mode')
    if mode in VALID_MODES:
        state['mode'] = mode
    lh, lm = parse_time_str(raw.get('light_time'), (7, 0))
    dh, dm = parse_time_str(raw.get('dark_time'), (19, 0))
    state['light_time'] = format_time_hm(lh, lm)
    state['dark_time'] = format_time_hm(dh, dm)
    state['accent'] = normalize_hex(raw.get('accent'), DEFAULT_ACCENT)
    state['tinted'] = bool(raw.get('tinted', DEFAULT_TINTED))
    state['font_family'] = sanitize_font_family(raw.get('font_family'))
    state['font_size'] = sanitize_font_size(raw.get('font_size'))
    return state


def load_config(path: Path) -> dict[str, object]:
    try:
        data = json.loads(path.read_text(encoding='utf-8'))
    except (OSError, ValueError):
        return default_state()
    return sanitize_state(data)


def save_config(path: Path, state: dict[str, object]) -> bool:
    clean = sanitize_state(state)
    payload = (json.dumps({'version': CONFIG_VERSION, **clean}, indent=2, sort_keys=True) + '\n').encode('utf-8')
    try:
        _atomic_write_bytes(path, payload, prefix='.lumenstep-appearance.')
        return True
    except OSError:
        return False


def discover_font_families(widget: Gtk.Widget | None = None, current: str = DEFAULT_FONT_FAMILY) -> list[str]:
    """Return sorted UI-suitable installed font families with preferred UI fonts first."""
    installed: set[str] = set()
    if widget is not None:
        try:
            ctx = widget.get_pango_context()
            if ctx is not None:
                for fam in ctx.list_families():
                    name = sanitize_font_family(fam.get_name())
                    if name and not any(name.startswith(pref) for pref in _EXCLUDED_FONT_PREFIXES):
                        installed.add(name)
        except Exception:
            pass

    ordered: list[str] = []
    seen: set[str] = set()
    for name in _PREFERRED_FONTS:
        if (not installed or name in installed) and name not in seen:
            ordered.append(name)
            seen.add(name)

    for name in sorted(installed, key=str.casefold):
        if name not in seen:
            ordered.append(name)
            seen.add(name)

    for required in (DEFAULT_FONT_FAMILY, sanitize_font_family(current)):
        if required and required not in seen:
            ordered.insert(0, required)
            seen.add(required)
    return ordered


# ---------------------------------------------------------------------------
# Cairo helpers for mode preview thumbnails and accent swatches
# ---------------------------------------------------------------------------

def _rounded_rect(cr, x: float, y: float, w: float, h: float, r: float) -> None:
    r = max(0.0, min(r, w / 2.0, h / 2.0))
    cr.new_sub_path()
    cr.arc(x + w - r, y + r, r, -math.pi / 2.0, 0.0)
    cr.arc(x + w - r, y + h - r, r, 0.0, math.pi / 2.0)
    cr.arc(x + r, y + h - r, r, math.pi / 2.0, math.pi)
    cr.arc(x + r, y + r, r, math.pi, 3.0 * math.pi / 2.0)
    cr.close_path()


def _set_rgb(cr, rgb: tuple[int, int, int], alpha: float = 1.0) -> None:
    cr.set_source_rgba(rgb[0] / 255.0, rgb[1] / 255.0, rgb[2] / 255.0, alpha)


def _draw_desktop_scene(cr, w: float, h: float, pal: dict[str, object]) -> None:
    """Paint a crisp miniature LumenStep desktop scene using a computed palette."""
    is_dark = pal['scheme'] == 'dark'

    # Wallpaper sky gradient
    grad = cairo.LinearGradient(0, 0, w, h)
    if is_dark:
        top = _mix_rgb((18, 28, 56), pal['accent'], 0.18 if pal['tinted'] else 0.06)
        bot = _mix_rgb((36, 48, 86), pal['accent'], 0.22 if pal['tinted'] else 0.08)
    else:
        top = _mix_rgb((118, 174, 240), pal['accent'], 0.16 if pal['tinted'] else 0.0)
        bot = _mix_rgb((210, 229, 250), pal['accent'], 0.18 if pal['tinted'] else 0.0)
    grad.add_color_stop_rgb(0.0, top[0] / 255.0, top[1] / 255.0, top[2] / 255.0)
    grad.add_color_stop_rgb(1.0, bot[0] / 255.0, bot[1] / 255.0, bot[2] / 255.0)
    cr.set_source(grad)
    cr.rectangle(0, 0, w, h)
    cr.fill()

    # Top panel bar
    bar_h = 11.0
    _set_rgb(cr, pal['panel_rgb'], 0.88)
    cr.rectangle(0, 0, w, bar_h)
    cr.fill()
    _set_rgb(cr, pal['panel_fg'], 0.90)
    _rounded_rect(cr, 6, 3.5, 18, 3.5, 1.8)
    cr.fill()
    _rounded_rect(cr, w - 22, 3.5, 16, 3.5, 1.8)
    cr.fill()

    # Miniature Settings window
    wx, wy, ww, wh = 12.0, 17.0, w - 24.0, h - 32.0
    # Drop shadow
    _rounded_rect(cr, wx + 1, wy + 2, ww, wh, 6.0)
    cr.set_source_rgba(0.0, 0.0, 0.0, 0.24 if is_dark else 0.12)
    cr.fill()

    # Window shell clipped to rounded rect
    cr.save()
    _rounded_rect(cr, wx, wy, ww, wh, 6.0)
    cr.clip()

    # Window background
    _set_rgb(cr, pal['window_bg'])
    cr.rectangle(wx, wy, ww, wh)
    cr.fill()

    # Sidebar
    sw = ww * 0.30
    _set_rgb(cr, pal['sidebar_bg'])
    cr.rectangle(wx, wy, sw, wh)
    cr.fill()

    # Selected sidebar pill in accent
    _set_rgb(cr, pal['accent'])
    _rounded_rect(cr, wx + 4, wy + 8, sw - 8, 9, 3.0)
    cr.fill()
    _set_rgb(cr, pal['accent_fg'], 0.85)
    _rounded_rect(cr, wx + 7, wy + 11, sw - 16, 3, 1.5)
    cr.fill()

    # Inactive sidebar rows
    _set_rgb(cr, pal['fg_secondary'], 0.45)
    _rounded_rect(cr, wx + 7, wy + 22, sw - 15, 3, 1.5)
    cr.fill()
    _rounded_rect(cr, wx + 7, wy + 30, sw - 18, 3, 1.5)
    cr.fill()

    # Main content cards
    cx = wx + sw + 6
    cw = ww - sw - 12
    # Card 1 with accent switch
    _set_rgb(cr, pal['card_bg'])
    _rounded_rect(cr, cx, wy + 8, cw, 16, 4.0)
    cr.fill_preserve()
    _set_rgb(cr, pal['card_border'])
    cr.set_line_width(0.9)
    cr.stroke()

    _set_rgb(cr, pal['fg_primary'], 0.72)
    _rounded_rect(cr, cx + 5, wy + 14.5, cw * 0.42, 3, 1.5)
    cr.fill()
    _set_rgb(cr, pal['accent_control'])
    _rounded_rect(cr, cx + cw - 17, wy + 12.5, 12, 7, 3.5)
    cr.fill()
    _set_rgb(cr, pal['knob_bg'])
    cr.arc(cx + cw - 8.5, wy + 16.0, 2.4, 0, 2 * math.pi)
    cr.fill()

    # Card 2 with accent button
    _set_rgb(cr, pal['card_bg'])
    _rounded_rect(cr, cx, wy + 28, cw, 16, 4.0)
    cr.fill_preserve()
    _set_rgb(cr, pal['card_border'])
    cr.set_line_width(0.9)
    cr.stroke()

    _set_rgb(cr, pal['fg_secondary'], 0.55)
    _rounded_rect(cr, cx + 5, wy + 34.5, cw * 0.36, 3, 1.5)
    cr.fill()
    _set_rgb(cr, pal['btn_bg'])
    _rounded_rect(cr, cx + cw - 24, wy + 32, 19, 8, 3.0)
    cr.fill()
    _set_rgb(cr, pal['btn_fg'], 0.85)
    _rounded_rect(cr, cx + cw - 20, wy + 35, 11, 2.2, 1.1)
    cr.fill()

    cr.restore()

    # Crisp outer window outline
    _rounded_rect(cr, wx + 0.5, wy + 0.5, ww - 1, wh - 1, 6.0)
    _set_rgb(cr, pal['card_border'], 0.9)
    cr.set_line_width(1.0)
    cr.stroke()

    # Bottom floating dock
    dw = w * 0.44
    dx = (w - dw) / 2.0
    dy = h - 10.5
    _set_rgb(cr, pal['dock_rgb'], 0.72 if is_dark else 0.55)
    _rounded_rect(cr, dx, dy, dw, 7.5, 3.8)
    cr.fill()
    icon_colors = (pal['accent'], (56, 189, 248), (52, 211, 153), (251, 146, 60))
    step = (dw - 10) / len(icon_colors)
    for idx, ic in enumerate(icon_colors):
        _set_rgb(cr, ic, 0.95)
        _rounded_rect(cr, dx + 5 + idx * step + 1, dy + 1.5, max(4.0, step - 3.0), 4.5, 1.5)
        cr.fill()


# ---------------------------------------------------------------------------
# Helpers matching Settings layout conventions
# ---------------------------------------------------------------------------

def _label(text: str, style: str = '', wrap: bool = True) -> Gtk.Label:
    widget = Gtk.Label(label=text, xalign=0)
    if wrap:
        widget.set_line_wrap(True)
        widget.set_max_width_chars(48)
    if style:
        widget.get_style_context().add_class(style)
    return widget


def _make_time_spin(maximum: int) -> Gtk.SpinButton:
    adj = Gtk.Adjustment(value=0, lower=0, upper=maximum, step_increment=1, page_increment=5)
    spin = Gtk.SpinButton(adjustment=adj, climb_rate=1, digits=0)
    spin.set_numeric(True)
    spin.set_wrap(True)
    spin.set_width_chars(2)
    spin.set_max_width_chars(2)
    spin.connect('output', _format_two_digit_spin)
    return spin


def _format_two_digit_spin(spin: Gtk.SpinButton) -> bool:
    spin.set_text(f'{spin.get_value_as_int():02d}')
    return True


# ---------------------------------------------------------------------------
# AppearancePane
# ---------------------------------------------------------------------------

class AppearancePane:
    """GTK3 Appearance settings page, live shell CSS engine, and Typography builder.

    Args:
        box: Vertical Gtk.Box created by Settings.page(...) (already contains
            title and description inside scrollable Settings).
        window: Parent Settings Gtk.Window (used for transient dialogs).
        personal: True in personal sessions where settings persist to disk.
    """

    def __init__(
        self,
        box: Gtk.Box,
        window: Gtk.Window | None,
        personal: bool = False,
        *,
        config_path: Path | str | None = None,
        runtime_dir: Path | str | None = None,
        now_fn=None,
        schedule_poll_seconds: int = 30,
    ):
        self.box = box
        self.window = window
        self.personal = bool(personal)
        self._config_path = default_config_path(config_path)
        self._runtime_dir = Path(runtime_dir) if runtime_dir is not None else None
        self._now_fn = now_fn if callable(now_fn) else datetime.now
        self._schedule_poll_seconds = max(0, int(schedule_poll_seconds))

        self._updating = False
        self._destroyed = False
        self._schedule_timer = 0
        self._last_applied_scheme: str | None = None
        self._css_provider: Gtk.CssProvider | None = None
        self._css_screen: Gdk.Screen | None = None
        self._css_errors: list[str] = []
        self._color_dialog: Gtk.ColorChooserDialog | None = None
        self._font_dialog: Gtk.FontChooserDialog | None = None

        # Typography widgets (populated when build_typography(box) is called)
        self._typo_box: Gtk.Box | None = None
        self._font_combo: Gtk.ComboBoxText | None = None
        self._font_families: list[str] = []
        self._size_scale: Gtk.Scale | None = None
        self._size_preset_buttons: list[tuple[int, Gtk.ToggleButton]] = []
        self._typo_preview_meta: Gtk.Label | None = None
        self._typo_reset_btn: Gtk.Button | None = None

        # Load persisted state only in personal sessions.
        if self.personal:
            self._state = load_config(self._config_path)
        else:
            self._state = default_state()

        self._init_css_provider()
        self._build_appearance_ui()
        self._sync_appearance_widgets()
        self.apply(persist=False)
        self._ensure_schedule_timer()

        if self.box is not None:
            self.box.connect('destroy', self._on_destroy)

    # ------------------------------------------------------------------
    # Public state & inspection API
    # ------------------------------------------------------------------

    @property
    def state(self) -> dict[str, object]:
        return dict(self._state)

    @property
    def config_path(self) -> Path:
        return self._config_path

    def effective_scheme(self) -> str:
        """Return currently active effective scheme: 'light' or 'dark'."""
        return resolve_scheme(
            str(self._state['mode']),
            str(self._state['light_time']),
            str(self._state['dark_time']),
            now=self._now_fn(),
        )

    def effective_accent(self) -> str:
        """Return uppercase 6-char RGB hex accent without leading '#'."""
        return normalize_hex(str(self._state['accent']), DEFAULT_ACCENT)

    def effective_palette(self) -> dict[str, object]:
        """Return computed surface & accent color palette for current settings."""
        return compute_palette(
            self.effective_scheme(),
            self.effective_accent(),
            bool(self._state['tinted']),
        )

    def set_mode(self, mode: str) -> None:
        """Programmatically change appearance mode ('light', 'dark', or 'auto')."""
        if mode not in VALID_MODES:
            raise ValueError(f'Unsupported mode: {mode!r}')
        self._state['mode'] = mode
        self._sync_appearance_widgets()
        self.apply(persist=True)
        self._ensure_schedule_timer()

    def set_schedule(self, light_time: str, dark_time: str) -> None:
        """Set auto mode local light/dark transition times ('HH:MM')."""
        lh, lm = parse_time_str(light_time, (7, 0))
        dh, dm = parse_time_str(dark_time, (19, 0))
        self._state['light_time'] = format_time_hm(lh, lm)
        self._state['dark_time'] = format_time_hm(dh, dm)
        self._sync_appearance_widgets()
        self.apply(persist=True)

    def set_accent(self, hex_color: str) -> None:
        """Set accent color from any 3- or 6-char hex string (with or without '#')."""
        self._state['accent'] = normalize_hex(hex_color, fallback=None)
        self._sync_appearance_widgets()
        self.apply(persist=True)

    def set_tinted(self, tinted: bool) -> None:
        """Enable or disable accent-tinted surfaces."""
        self._state['tinted'] = bool(tinted)
        self._sync_appearance_widgets()
        self.apply(persist=True)

    def set_typography(self, font_family: str | None = None, font_size: int | None = None) -> None:
        """Set GTK desktop font family and/or pixel size."""
        if font_family is not None:
            self._state['font_family'] = sanitize_font_family(font_family)
        if font_size is not None:
            self._state['font_size'] = sanitize_font_size(font_size)
        self._sync_typography_widgets()
        self.apply(persist=True)

    def reset(self, *, include_typography: bool = False) -> None:
        """Reset appearance settings (and optionally typography) to defaults."""
        defaults = default_state()
        for key in ('mode', 'light_time', 'dark_time', 'accent', 'tinted'):
            self._state[key] = defaults[key]
        if include_typography:
            self._state['font_family'] = defaults['font_family']
            self._state['font_size'] = defaults['font_size']
            self._sync_typography_widgets()
        self._sync_appearance_widgets()
        self.apply(persist=True)
        self._ensure_schedule_timer()

    def reset_typography(self) -> None:
        """Reset GTK desktop font family and size to LumenStep defaults."""
        self._state['font_family'] = DEFAULT_FONT_FAMILY
        self._state['font_size'] = DEFAULT_FONT_SIZE
        self._sync_typography_widgets()
        self.apply(persist=True)

    def check_schedule(self) -> bool:
        """Re-evaluate auto schedule and re-apply if the effective scheme changed.

        Returns True when the effective scheme changed.
        """
        if self._state['mode'] != 'auto':
            return False
        current_scheme = self.effective_scheme()
        self._update_schedule_note()
        if current_scheme != self._last_applied_scheme:
            self.apply(persist=False)
            return True
        return False

    # ------------------------------------------------------------------
    # Live application (GTK CSS + Gtk.Settings + GNUstep runtime IPC + persistence)
    # ------------------------------------------------------------------

    def _init_css_provider(self) -> None:
        screen = Gdk.Screen.get_default()
        if screen is None:
            return
        provider = Gtk.CssProvider()
        provider.connect('parsing-error', self._on_css_error)
        Gtk.StyleContext.add_provider_for_screen(screen, provider, CSS_PRIORITY)
        self._css_provider = provider
        self._css_screen = screen

    def _on_css_error(self, _provider, _section, error) -> None:
        self._css_errors.append(str(error))

    def apply(self, *, persist: bool = True) -> dict[str, object]:
        """Apply live shell CSS, Gtk.Settings, atomic runtime file, and optional persistence."""
        scheme = self.effective_scheme()
        accent = self.effective_accent()
        tinted = bool(self._state['tinted'])
        font_family = sanitize_font_family(str(self._state['font_family']))
        font_size = sanitize_font_size(self._state['font_size'])

        palette = compute_palette(scheme, accent, tinted)
        css_text = build_shell_css(scheme, accent, tinted, font_family, font_size)

        if self._css_provider is not None:
            self._css_errors.clear()
            self._css_provider.load_from_data(css_text.encode('utf-8'))

        # Keep GTK native dialogs and widgets aligned with dark preference and desktop font.
        gtk_settings = Gtk.Settings.get_default()
        if gtk_settings is not None:
            try:
                gtk_settings.set_property('gtk-application-prefer-dark-theme', scheme == 'dark')
            except (TypeError, ValueError):
                pass
            try:
                # GTK font-name uses typographic points (~0.75 * px at 96 DPI).
                pt_size = max(8, round(font_size * 0.75))
                gtk_settings.set_property('gtk-font-name', f'{font_family} {pt_size}')
            except (TypeError, ValueError):
                pass

        # Share effective colors with GNUstep via atomic runtime file.
        try:
            write_runtime_appearance(scheme, accent, tinted, runtime_dir=self._runtime_dir)
        except OSError:
            pass

        if persist and self.personal:
            save_config(self._config_path, self._state)

        if os.getenv('LUMEN_SESSION'):
            from toolkit import publish
            try:
                publish(palette, font_family, font_size)
            except (GLib.Error, OSError) as exc:
                print('Could not publish application appearance:', exc, flush=True)
        self._last_applied_scheme = scheme
        self._refresh_live_previews(palette)
        return palette

    # ------------------------------------------------------------------
    # Appearance Page UI Construction
    # ------------------------------------------------------------------

    def _build_appearance_ui(self) -> None:
        # 1. Mode selector card (Light / Dark / Auto with live Cairo mini-desktops)
        mode_card = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=10)
        mode_card.get_style_context().add_class('appearance-card')

        mode_header = Gtk.Box(spacing=8)
        mode_header.pack_start(_label('Theme mode', 'appearance-section-title'), True, True, 0)
        self.mode_badge = _label('Light', 'appearance-badge', wrap=False)
        mode_header.pack_end(self.mode_badge, False, False, 0)
        mode_card.pack_start(mode_header, False, False, 0)

        cards_row = Gtk.Box(spacing=10)
        cards_row.set_homogeneous(True)
        self.mode_buttons: dict[str, Gtk.RadioButton] = {}
        self._mode_previews: dict[str, Gtk.DrawingArea] = {}

        first_radio: Gtk.RadioButton | None = None
        for mode_key, title in (('light', 'Light'), ('dark', 'Dark'), ('auto', 'Auto')):
            btn = Gtk.RadioButton.new_from_widget(first_radio)
            if first_radio is None:
                first_radio = btn
            btn.set_mode(False)
            btn.get_style_context().add_class('appearance-mode-card')
            btn.get_accessible().set_name(f'{title} mode')

            inner = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=6)
            area = Gtk.DrawingArea()
            area.set_size_request(132, 78)
            area.set_hexpand(True)
            area.connect('draw', self._draw_mode_preview, mode_key)
            inner.pack_start(area, True, True, 0)

            caption = Gtk.Label(label=title)
            caption.set_halign(Gtk.Align.CENTER)
            inner.pack_start(caption, False, False, 0)

            btn.add(inner)
            btn.connect('toggled', self._on_mode_toggled, mode_key)
            cards_row.pack_start(btn, True, True, 0)
            self.mode_buttons[mode_key] = btn
            self._mode_previews[mode_key] = area

        mode_card.pack_start(cards_row, False, False, 0)
        self.box.pack_start(mode_card, False, False, 0)

        # 2. Auto schedule card (shown only when mode == 'auto')
        self.schedule_card = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=8)
        self.schedule_card.get_style_context().add_class('appearance-card')

        sched_top = Gtk.Box(spacing=16)
        sched_top.set_homogeneous(True)

        self.light_hour_spin = _make_time_spin(23)
        self.light_min_spin = _make_time_spin(59)
        self.dark_hour_spin = _make_time_spin(23)
        self.dark_min_spin = _make_time_spin(59)

        for spin in (
            self.light_hour_spin,
            self.light_min_spin,
            self.dark_hour_spin,
            self.dark_min_spin,
        ):
            spin.connect('value-changed', self._on_schedule_spin_changed)

        self.light_hour_spin.get_accessible().set_name('Light start hour')
        self.light_min_spin.get_accessible().set_name('Light start minute')
        self.dark_hour_spin.get_accessible().set_name('Dark start hour')
        self.dark_min_spin.get_accessible().set_name('Dark start minute')

        sched_top.pack_start(
            self._make_time_group('Light starts', self.light_hour_spin, self.light_min_spin),
            True,
            True,
            0,
        )
        sched_top.pack_start(
            self._make_time_group('Dark starts', self.dark_hour_spin, self.dark_min_spin),
            True,
            True,
            0,
        )
        self.schedule_card.pack_start(sched_top, False, False, 0)

        self.schedule_status_label = _label('', 'appearance-schedule-note')
        self.schedule_card.pack_start(self.schedule_status_label, False, False, 0)
        self.box.pack_start(self.schedule_card, False, False, 0)

        # 3. Accent color swatches + custom color picker card
        accent_card = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=10)
        accent_card.get_style_context().add_class('appearance-card')

        accent_header = Gtk.Box(spacing=8)
        accent_header.pack_start(_label('Accent color', 'appearance-section-title'), True, True, 0)
        self.accent_label = _label('Lumen Blue · #1766D8', 'note', wrap=False)
        accent_header.pack_end(self.accent_label, False, False, 0)
        accent_card.pack_start(accent_header, False, False, 0)

        swatch_row = Gtk.Box(spacing=6)
        self.swatch_buttons: dict[str, Gtk.Button] = {}
        self._swatch_areas: dict[str, Gtk.DrawingArea] = {}

        for name, hex6 in ACCENT_PRESETS:
            btn = Gtk.Button()
            btn.get_style_context().add_class('appearance-swatch')
            btn.set_tooltip_text(f'{name} (#{hex6})')
            btn.get_accessible().set_name(f'Accent {name}')
            area = Gtk.DrawingArea()
            area.set_size_request(32, 32)
            area.connect('draw', self._draw_swatch, hex6, False)
            btn.add(area)
            btn.connect('clicked', self._on_preset_accent_clicked, hex6)
            swatch_row.pack_start(btn, False, False, 0)
            self.swatch_buttons[hex6] = btn
            self._swatch_areas[hex6] = area

        # Custom color swatch button
        self.custom_accent_btn = Gtk.Button()
        self.custom_accent_btn.get_style_context().add_class('appearance-swatch')
        self.custom_accent_btn.set_tooltip_text('Choose custom accent color…')
        self.custom_accent_btn.get_accessible().set_name('Custom accent color')
        self._custom_swatch_area = Gtk.DrawingArea()
        self._custom_swatch_area.set_size_request(32, 32)
        self._custom_swatch_area.connect('draw', self._draw_swatch, None, True)
        self.custom_accent_btn.add(self._custom_swatch_area)
        self.custom_accent_btn.connect('clicked', self._on_custom_accent_clicked)
        swatch_row.pack_start(self.custom_accent_btn, False, False, 0)

        self.custom_text_btn = Gtk.Button(label='Custom…')
        self.custom_text_btn.connect('clicked', self._on_custom_accent_clicked)
        swatch_row.pack_end(self.custom_text_btn, False, False, 0)

        accent_card.pack_start(swatch_row, False, False, 0)
        self.box.pack_start(accent_card, False, False, 0)

        # 4. Tinted surfaces & live readability card
        surface_card = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=10)
        surface_card.get_style_context().add_class('appearance-card')

        tint_row = Gtk.Box(spacing=16)
        tint_text = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=2)
        tint_text.pack_start(_label('Tinted surfaces', 'appearance-section-title'), False, False, 0)
        tint_text.pack_start(
            _label('Blend a subtle accent wash into windows, sidebars, menus, and panel.', 'note'),
            False,
            False,
            0,
        )
        tint_row.pack_start(tint_text, True, True, 0)
        self.tinted_switch = Gtk.Switch()
        self.tinted_switch.set_valign(Gtk.Align.CENTER)
        self.tinted_switch.get_accessible().set_name('Tinted surfaces')
        self.tinted_switch.connect('notify::active', self._on_tinted_toggled)
        tint_row.pack_end(self.tinted_switch, False, False, 0)
        surface_card.pack_start(tint_row, False, False, 0)

        # Compact contrast preview bar
        contrast_row = Gtk.Box(spacing=8)
        chip_accent = Gtk.Label(label='Primary')
        chip_accent.get_style_context().add_class('appearance-contrast-chip-accent')
        chip_soft = Gtk.Label(label='Button')
        chip_soft.get_style_context().add_class('appearance-contrast-chip-soft')
        self.contrast_label = _label('', 'note')
        self.contrast_label.set_valign(Gtk.Align.CENTER)
        contrast_row.pack_start(chip_accent, False, False, 0)
        contrast_row.pack_start(chip_soft, False, False, 0)
        contrast_row.pack_start(self.contrast_label, True, True, 4)
        surface_card.pack_start(contrast_row, False, False, 0)

        self.box.pack_start(surface_card, False, False, 0)

        # 5. Footer: session persistence note + Reset button
        footer = Gtk.Box(spacing=12)
        if not self.personal:
            self.session_note = _label(
                'Preview session — appearance changes apply live but are not saved.',
                'note',
            )
        else:
            self.session_note = _label(
                'Changes apply immediately across the shell and GNUstep apps.',
                'note',
            )
        self.session_note.set_valign(Gtk.Align.CENTER)
        footer.pack_start(self.session_note, True, True, 0)

        self.reset_button = Gtk.Button(label='Reset to defaults')
        self.reset_button.connect('clicked', lambda *_: self.reset())
        footer.pack_end(self.reset_button, False, False, 0)
        self.box.pack_start(footer, False, False, 0)

    def _make_time_group(
        self,
        title: str,
        hour_spin: Gtk.SpinButton,
        min_spin: Gtk.SpinButton,
    ) -> Gtk.Box:
        group = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=5)
        lbl = _label(title, wrap=False)
        lbl.set_valign(Gtk.Align.CENTER)
        group.pack_start(lbl, True, True, 0)

        picker = Gtk.Box(spacing=2)
        picker.pack_start(hour_spin, False, False, 0)
        sep = Gtk.Label(label=':')
        sep.get_style_context().add_class('appearance-time-sep')
        picker.pack_start(sep, False, False, 0)
        picker.pack_start(min_spin, False, False, 0)
        group.pack_end(picker, False, False, 0)
        return group

    # ------------------------------------------------------------------
    # Fonts & Typography Page UI Construction (separate Settings page)
    # ------------------------------------------------------------------

    def build_typography(self, box: Gtk.Box) -> Gtk.Box:
        """Populate the Fonts & Typography settings page inside `box`."""
        self._typo_box = box

        # 1. Live typography preview card
        preview_card = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=6)
        preview_card.get_style_context().add_class('appearance-preview-card')
        preview_card.pack_start(_label('LumenStep Desktop', 'appearance-preview-title'), False, False, 0)
        preview_card.pack_start(
            _label('The quick brown fox jumps over the lazy dog — 0123456789.', 'appearance-preview-body'),
            False,
            False,
            0,
        )
        self._typo_preview_meta = _label('', 'appearance-preview-meta')
        preview_card.pack_start(self._typo_preview_meta, False, False, 0)
        box.pack_start(preview_card, False, False, 0)

        # 2. Desktop font family row
        font_row = Gtk.Box(spacing=12)
        font_row.set_name('setting-row')
        font_row.pack_start(_label('Desktop font'), True, True, 0)

        font_controls = Gtk.Box(spacing=8)
        self._font_combo = Gtk.ComboBoxText()
        self._font_combo.get_accessible().set_name('Desktop font family')
        self._populate_font_combo()
        self._font_combo.connect('changed', self._on_font_combo_changed)
        font_controls.pack_start(self._font_combo, False, False, 0)

        browse_btn = Gtk.Button(label='Choose…')
        browse_btn.connect('clicked', self._on_font_dialog_clicked)
        font_controls.pack_start(browse_btn, False, False, 0)

        font_row.pack_end(font_controls, False, False, 0)
        box.pack_start(font_row, False, False, 0)

        # 3. Text size slider row
        size_row = Gtk.Box(spacing=16)
        size_row.set_name('setting-row')
        size_row.pack_start(_label('Text size'), True, True, 0)

        self._size_scale = Gtk.Scale.new_with_range(
            Gtk.Orientation.HORIZONTAL,
            MIN_FONT_SIZE,
            MAX_FONT_SIZE,
            1,
        )
        self._size_scale.set_size_request(200, -1)
        self._size_scale.set_digits(0)
        self._size_scale.set_value_pos(Gtk.PositionType.RIGHT)
        self._size_scale.get_accessible().set_name('Desktop text size')
        self._size_scale.connect('format-value', lambda _s, v: f'{int(round(v))} px')
        self._size_scale.connect('value-changed', self._on_size_scale_changed)
        size_row.pack_end(self._size_scale, False, False, 0)
        box.pack_start(size_row, False, False, 0)

        # 4. Size presets row
        presets_row = Gtk.Box(spacing=16)
        presets_row.set_name('setting-row')
        presets_row.pack_start(_label('Size presets'), True, True, 0)

        pills = Gtk.Box(spacing=4)
        self._size_preset_buttons = []
        for title, px in FONT_SIZE_PRESETS:
            pill = Gtk.ToggleButton(label=title)
            pill.connect('toggled', self._on_size_preset_toggled, px)
            pills.pack_start(pill, False, False, 0)
            self._size_preset_buttons.append((px, pill))

        presets_row.pack_end(pills, False, False, 0)
        box.pack_start(presets_row, False, False, 0)

        # 5. Footer: scope note + Reset typography button
        footer = Gtk.Box(spacing=12)
        note_text = (
            'Applies to the panel, menus, Settings, and GTK dialogs.'
            if self.personal else
            'Applies to the GTK desktop shell for this session only.'
        )
        note = _label(note_text, 'note')
        note.set_valign(Gtk.Align.CENTER)
        footer.pack_start(note, True, True, 0)

        self._typo_reset_btn = Gtk.Button(label='Reset font')
        self._typo_reset_btn.connect('clicked', lambda *_: self.reset_typography())
        footer.pack_end(self._typo_reset_btn, False, False, 0)
        box.pack_start(footer, False, False, 0)

        self._sync_typography_widgets()
        return box

    def _populate_font_combo(self) -> None:
        if self._font_combo is None:
            return
        self._font_combo.remove_all()
        self._font_families = discover_font_families(
            self._typo_box or self.box,
            current=str(self._state['font_family']),
        )
        for family in self._font_families:
            self._font_combo.append_text(family)

    # ------------------------------------------------------------------
    # Widget synchronization & live preview drawing
    # ------------------------------------------------------------------

    def _sync_appearance_widgets(self) -> None:
        self._updating = True
        try:
            mode = str(self._state['mode'])
            for key, btn in self.mode_buttons.items():
                btn.set_active(key == mode)

            lh, lm = parse_time_str(str(self._state['light_time']), (7, 0))
            dh, dm = parse_time_str(str(self._state['dark_time']), (19, 0))
            self.light_hour_spin.set_value(lh)
            self.light_min_spin.set_value(lm)
            self.dark_hour_spin.set_value(dh)
            self.dark_min_spin.set_value(dm)

            is_auto = mode == 'auto'
            self.schedule_card.set_no_show_all(not is_auto)
            self.schedule_card.set_visible(is_auto)
            if is_auto:
                self.schedule_card.show_all()

            self.tinted_switch.set_active(bool(self._state['tinted']))

            accent = self.effective_accent()
            preset_names = {hx: name for name, hx in ACCENT_PRESETS}
            name = preset_names.get(accent, 'Custom')
            self.accent_label.set_text(f'{name} · #{accent}')
            self._update_schedule_note()
        finally:
            self._updating = False

    def _sync_typography_widgets(self) -> None:
        if self._typo_box is None:
            return
        self._updating = True
        try:
            family = sanitize_font_family(str(self._state['font_family']))
            size = sanitize_font_size(self._state['font_size'])
            if self._font_combo is not None:
                if family not in self._font_families:
                    self._font_families.insert(0, family)
                    self._font_combo.prepend_text(family)
                self._font_combo.set_active(self._font_families.index(family))
            if self._size_scale is not None:
                self._size_scale.set_value(size)
            for px, pill in self._size_preset_buttons:
                pill.set_active(px == size)
            if self._typo_preview_meta is not None:
                self._typo_preview_meta.set_text(
                    f'Panel · Menus · Settings · Dialogs  —  {family}, {size} px'
                )
        finally:
            self._updating = False

    def _update_schedule_note(self) -> None:
        mode = str(self._state['mode'])
        scheme = self.effective_scheme()
        if mode == 'auto':
            self.mode_badge.set_text(f'Auto ({scheme.capitalize()})')
            self.schedule_status_label.set_text(
                describe_auto_schedule(
                    str(self._state['light_time']),
                    str(self._state['dark_time']),
                    now=self._now_fn(),
                )
            )
        else:
            self.mode_badge.set_text(scheme.capitalize())
            self.schedule_status_label.set_text('')

    def _refresh_live_previews(self, palette: dict[str, object]) -> None:
        self._update_schedule_note()
        accent_cr = palette['accent_contrast']
        text_cr = palette['text_contrast']
        grade = 'AAA' if min(accent_cr, text_cr) >= 7.0 else 'AA'
        self.contrast_label.set_text(
            f'Readable {grade} · Accent {accent_cr:.1f}:1 · Text {text_cr:.1f}:1'
        )
        for area in self._mode_previews.values():
            area.queue_draw()
        for area in self._swatch_areas.values():
            area.queue_draw()
        self._custom_swatch_area.queue_draw()
        if self._typo_preview_meta is not None:
            family = sanitize_font_family(str(self._state['font_family']))
            size = sanitize_font_size(self._state['font_size'])
            self._typo_preview_meta.set_text(
                f'Panel · Menus · Settings · Dialogs  —  {family}, {size} px'
            )

    def _draw_mode_preview(self, area: Gtk.DrawingArea, cr, mode_key: str) -> bool:
        if cairo is None:
            return False
        alloc = area.get_allocation()
        w, h = float(alloc.width), float(alloc.height)
        if w <= 2 or h <= 2:
            return False

        accent = self.effective_accent()
        tinted = bool(self._state['tinted'])

        cr.save()
        _rounded_rect(cr, 0.5, 0.5, w - 1.0, h - 1.0, 8.0)
        cr.clip()

        if mode_key == 'light':
            _draw_desktop_scene(cr, w, h, compute_palette('light', accent, tinted))
        elif mode_key == 'dark':
            _draw_desktop_scene(cr, w, h, compute_palette('dark', accent, tinted))
        else:
            # Auto: split cleanly down the middle (Light left, Dark right).
            cr.save()
            cr.rectangle(0, 0, w / 2.0, h)
            cr.clip()
            _draw_desktop_scene(cr, w, h, compute_palette('light', accent, tinted))
            cr.restore()

            cr.save()
            cr.rectangle(w / 2.0, 0, w - w / 2.0, h)
            cr.clip()
            _draw_desktop_scene(cr, w, h, compute_palette('dark', accent, tinted))
            cr.restore()

            cr.set_source_rgba(1.0, 1.0, 1.0, 0.72)
            cr.set_line_width(1.2)
            cr.move_to(w / 2.0, 0)
            cr.line_to(w / 2.0, h)
            cr.stroke()

        cr.restore()

        # Subtle frame outline
        _rounded_rect(cr, 0.5, 0.5, w - 1.0, h - 1.0, 8.0)
        cr.set_source_rgba(0.5, 0.55, 0.65, 0.35)
        cr.set_line_width(1.0)
        cr.stroke()
        return True

    def _draw_swatch(
        self,
        area: Gtk.DrawingArea,
        cr,
        hex6: str | None,
        is_custom: bool,
    ) -> bool:
        if cairo is None:
            return False
        alloc = area.get_allocation()
        w, h = float(alloc.width), float(alloc.height)
        cx, cy = w / 2.0, h / 2.0
        radius = min(w, h) / 2.0 - 4.0
        if radius <= 2:
            return False

        active_accent = self.effective_accent()
        preset_hexes = {hx for _, hx in ACCENT_PRESETS}
        custom_active = active_accent not in preset_hexes

        if is_custom:
            selected = custom_active
            if custom_active:
                fill_rgb = hex_to_rgb(active_accent)
                _set_rgb(cr, fill_rgb)
                cr.arc(cx, cy, radius, 0, 2 * math.pi)
                cr.fill()
            else:
                # Subtle multi-hue conic color wheel ring indicating custom color picker.
                segments = 24
                for idx in range(segments):
                    a0 = (idx / segments) * 2.0 * math.pi
                    a1 = ((idx + 1) / segments) * 2.0 * math.pi + 0.04
                    r, g, b = colorsys.hsv_to_rgb(idx / segments, 0.78, 0.92)
                    cr.set_source_rgb(r, g, b)
                    cr.move_to(cx, cy)
                    cr.arc(cx, cy, radius, a0, a1)
                    cr.close_path()
                    cr.fill()
                # Inner center dot
                pal = self.effective_palette()
                _set_rgb(cr, pal['card_bg'])
                cr.arc(cx, cy, radius * 0.44, 0, 2 * math.pi)
                cr.fill()
                # Plus glyph
                _set_rgb(cr, pal['fg_primary'])
                cr.set_line_width(1.6)
                cr.move_to(cx - 3.5, cy)
                cr.line_to(cx + 3.5, cy)
                cr.move_to(cx, cy - 3.5)
                cr.line_to(cx, cy + 3.5)
                cr.stroke()
                fill_rgb = pal['accent']
        else:
            selected = active_accent == hex6
            fill_rgb = hex_to_rgb(hex6 or DEFAULT_ACCENT)
            _set_rgb(cr, fill_rgb)
            cr.arc(cx, cy, radius, 0, 2 * math.pi)
            cr.fill()

        # Subtle rim so very bright or very dark swatches stay visible on any background.
        cr.set_source_rgba(0.5, 0.55, 0.65, 0.35)
        cr.set_line_width(1.0)
        cr.arc(cx, cy, radius, 0, 2 * math.pi)
        cr.stroke()

        if selected:
            pal = self.effective_palette()
            ring_rgb = pal['accent_outline']
            _set_rgb(cr, ring_rgb)
            cr.set_line_width(2.0)
            cr.arc(cx, cy, radius + 2.8, 0, 2 * math.pi)
            cr.stroke()

            # High-contrast checkmark inside the active swatch
            ink = pick_on_color(fill_rgb)
            _set_rgb(cr, ink)
            cr.set_line_width(2.1)
            cr.set_line_cap(cairo.LINE_CAP_ROUND)
            cr.set_line_join(cairo.LINE_JOIN_ROUND)
            cr.move_to(cx - 4.3, cy + 0.3)
            cr.line_to(cx - 1.2, cy + 3.4)
            cr.line_to(cx + 4.7, cy - 3.1)
            cr.stroke()

        return True

    # ------------------------------------------------------------------
    # Signal handlers
    # ------------------------------------------------------------------

    def _on_mode_toggled(self, button: Gtk.RadioButton, mode_key: str) -> None:
        if self._updating or not button.get_active():
            return
        self.set_mode(mode_key)

    def _on_schedule_spin_changed(self, _spin: Gtk.SpinButton) -> None:
        if self._updating:
            return
        lt = format_time_hm(self.light_hour_spin.get_value_as_int(), self.light_min_spin.get_value_as_int())
        dt = format_time_hm(self.dark_hour_spin.get_value_as_int(), self.dark_min_spin.get_value_as_int())
        self._state['light_time'] = lt
        self._state['dark_time'] = dt
        self.apply(persist=True)

    def _on_preset_accent_clicked(self, _button: Gtk.Button, hex6: str) -> None:
        if self._updating:
            return
        self.set_accent(hex6)

    def _on_custom_accent_clicked(self, _button: Gtk.Button) -> None:
        if self._color_dialog is not None:
            self._color_dialog.present()
            return
        parent = self.window if isinstance(self.window, Gtk.Window) else None
        dialog = Gtk.ColorChooserDialog(title='Choose Accent Color', transient_for=parent)
        dialog.set_use_alpha(False)
        rgba = Gdk.RGBA()
        r, g, b = hex_to_rgb(self.effective_accent())
        rgba.red, rgba.green, rgba.blue, rgba.alpha = r / 255.0, g / 255.0, b / 255.0, 1.0
        dialog.set_rgba(rgba)
        dialog.connect('response', self._on_color_dialog_response)
        self._color_dialog = dialog
        dialog.show_all()

    def _on_color_dialog_response(self, dialog: Gtk.ColorChooserDialog, response: int) -> None:
        if self._color_dialog is dialog:
            self._color_dialog = None
        if response == Gtk.ResponseType.OK:
            rgba = dialog.get_rgba()
            hex6 = rgb_to_hex((
                int(round(rgba.red * 255)),
                int(round(rgba.green * 255)),
                int(round(rgba.blue * 255)),
            ))
            self.set_accent(hex6)
        dialog.destroy()

    def _on_tinted_toggled(self, switch: Gtk.Switch, _pspec) -> None:
        if self._updating:
            return
        self.set_tinted(switch.get_active())

    def _on_font_combo_changed(self, combo: Gtk.ComboBoxText) -> None:
        if self._updating:
            return
        text = combo.get_active_text()
        if text:
            self.set_typography(font_family=text)

    def _on_font_dialog_clicked(self, _button: Gtk.Button) -> None:
        if self._font_dialog is not None:
            self._font_dialog.present()
            return
        parent = self.window if isinstance(self.window, Gtk.Window) else None
        dialog = Gtk.FontChooserDialog(title='Choose Desktop Font', transient_for=parent)
        family = sanitize_font_family(str(self._state['font_family']))
        pt_size = max(8, round(sanitize_font_size(self._state['font_size']) * 0.75))
        dialog.set_font(f'{family} {pt_size}')
        dialog.connect('response', self._on_font_dialog_response)
        self._font_dialog = dialog
        dialog.show_all()

    def _on_font_dialog_response(self, dialog: Gtk.FontChooserDialog, response: int) -> None:
        if self._font_dialog is dialog:
            self._font_dialog = None
        if response == Gtk.ResponseType.OK:
            desc = dialog.get_font_desc()
            if desc is not None:
                fam = sanitize_font_family(desc.get_family())
                raw_size = desc.get_size()
                if raw_size > 0:
                    if desc.get_size_is_absolute():
                        px = round(raw_size / Pango.SCALE)
                    else:
                        px = round((raw_size / Pango.SCALE) / 0.75)
                    self.set_typography(font_family=fam, font_size=px)
                else:
                    self.set_typography(font_family=fam)
        dialog.destroy()

    def _on_size_scale_changed(self, scale: Gtk.Scale) -> None:
        if self._updating:
            return
        px = sanitize_font_size(scale.get_value())
        if px != self._state['font_size']:
            self.set_typography(font_size=px)

    def _on_size_preset_toggled(self, pill: Gtk.ToggleButton, px: int) -> None:
        if self._updating:
            return
        if pill.get_active():
            if px != self._state['font_size']:
                self.set_typography(font_size=px)
        elif px == self._state['font_size']:
            # Keep active preset checked if clicked again while already selected.
            self._updating = True
            try:
                pill.set_active(True)
            finally:
                self._updating = False

    # ------------------------------------------------------------------
    # Auto schedule timer & lifecycle cleanup
    # ------------------------------------------------------------------

    def _ensure_schedule_timer(self) -> None:
        if self._schedule_timer:
            GLib.source_remove(self._schedule_timer)
            self._schedule_timer = 0
        if (
            not self._destroyed
            and self._state['mode'] == 'auto'
            and self._schedule_poll_seconds > 0
        ):
            self._schedule_timer = GLib.timeout_add_seconds(
                self._schedule_poll_seconds,
                self._on_schedule_tick,
            )

    def _on_schedule_tick(self) -> bool:
        if self._destroyed or self._state['mode'] != 'auto':
            self._schedule_timer = 0
            return False
        self.check_schedule()
        return True

    def cleanup(self, *, remove_css: bool = False) -> None:
        """Stop background timers, close open dialogs, and optionally detach CSS."""
        self._destroyed = True
        if self._schedule_timer:
            GLib.source_remove(self._schedule_timer)
            self._schedule_timer = 0
        for attr in ('_color_dialog', '_font_dialog'):
            dlg = getattr(self, attr)
            if dlg is not None:
                dlg.destroy()
                setattr(self, attr, None)
        if remove_css and self._css_provider is not None and self._css_screen is not None:
            Gtk.StyleContext.remove_provider_for_screen(self._css_screen, self._css_provider)
            self._css_provider = None
            self._css_screen = None

    def _on_destroy(self, *_args) -> None:
        self.cleanup(remove_css=False)
