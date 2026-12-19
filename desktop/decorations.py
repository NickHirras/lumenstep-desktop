# SPDX-License-Identifier: GPL-2.0-or-later
"""Build labwc's title-bar button variants in the disposable session."""
import math
from pathlib import Path
import shutil

import cairo

THEME = Path.home() / '.local/share/themes/LumenStep/labwc'
# HIG 1.8 paths in a 20-unit box. GTK uses the same paths for its SVGs.
GLYPHS = {
    'close': (((5, 5), (15, 15)), ((15, 5), (5, 15))),
    'minimize': (((5, 7), (10, 12), (15, 7)), ((4, 16), (16, 16))),
    'maximize': (((4, 9), (4, 4), (9, 4)), ((11, 16), (16, 16), (16, 11))),
    'restore': (((9, 4), (9, 9), (4, 9)), ((16, 11), (11, 11), (11, 16))),
}
BUTTONS = {'menu': 'menu', 'iconify': 'minimize', 'max': 'maximize', 'max_toggled': 'restore', 'close': 'close'}
TARGET = 32
ICON = 20
STROKE = 1.75


def color(kind, active, hover, dark):
    if kind == 'close' and hover:
        return '#ff9ba9' if dark else '#ac2039'
    if active:
        return '#e8edf6' if dark else '#202b43'
    return '#b8c5db' if dark else '#45526a'


def _rounded_box(ctx, x, y, w, h, tl, tr, br, bl):
    cap = min(w, h) / 2
    tl, tr, br, bl = (max(0, min(cap, r)) for r in (tl, tr, br, bl))
    ctx.new_path()
    ctx.arc(x + w - tr, y + tr, tr, -math.pi / 2, 0)
    ctx.arc(x + w - br, y + h - br, br, 0, math.pi / 2)
    ctx.arc(x + bl, y + h - bl, bl, math.pi / 2, math.pi)
    ctx.arc(x + tl, y + tl, tl, math.pi, 3 * math.pi / 2)
    ctx.close_path()


def draw(ctx, kind, active, hover, dark=False):
    ink_hex = ('#e8edf6' if active else '#b8c5db') if dark else ('#202b43' if active else '#45526a')
    ink = tuple(v / 255 for v in bytes.fromhex(ink_hex[1:]))
    rgb = tuple(v / 255 for v in bytes.fromhex(color(kind, active, hover, dark)[1:]))
    rest_alpha = (0.08 if active else 0.055) if dark else (0.055 if active else 0.04)
    if kind == 'menu':
        if active:
            fill_hex = '#b5c5ff' if dark else '#2847c7'
            alpha = (0.19 if hover else 0.14) if dark else (0.16 if hover else 0.11)
        else:
            fill_hex = '#b8c5db' if dark else '#45526a'
            alpha = (0.10 if hover else 0.06) if dark else (0.085 if hover else 0.045)
        rgb_fill = tuple(v / 255 for v in bytes.fromhex(fill_hex[1:]))
        ctx.set_source_rgba(*rgb_fill, alpha)
        rad = 6.5 if hover else 8.0
        _rounded_box(ctx, 3, 3, 26, 26, rad, rad, rad, rad)
        ctx.fill()
        return
    if kind == 'close':
        if hover:
            ctx.set_source_rgba(*rgb, 0.18 if dark else 0.14)
            _rounded_box(ctx, 1, 1, 30, 30, 10, 10, 10, 10)
        else:
            ctx.set_source_rgba(*ink, rest_alpha)
            _rounded_box(ctx, 1, 1, 30, 30, 15, 15, 15, 15)
        ctx.fill()
    else:
        alpha = (0.14 if dark else 0.115) if hover else rest_alpha
        ctx.set_source_rgba(*ink, alpha)
        if kind == 'minimize':
            radii = (11, 6, 6, 11) if hover else (15, 4, 4, 15)
            _rounded_box(ctx, 0, 1, 31, 30, *radii)
        else:
            radii = (6, 11, 11, 6) if hover else (4, 15, 15, 4)
            _rounded_box(ctx, 1, 1, 31, 30, *radii)
        ctx.fill()
    ctx.set_source_rgb(*rgb)
    ctx.translate((TARGET-ICON)/2, (TARGET-ICON)/2)
    ctx.set_line_width(STROKE)
    ctx.set_line_cap(cairo.LINE_CAP_ROUND)
    ctx.set_line_join(cairo.LINE_JOIN_ROUND)
    for first, *rest in GLYPHS[kind]:
        ctx.move_to(*first)
        for point in rest:
            ctx.line_to(*point)
    ctx.stroke()


def build(dark=False):
    directory = THEME.parents[1] / 'LumenStep-Dark/labwc' if dark else THEME
    directory.mkdir(parents=True, exist_ok=True)
    source = Path(__file__).parent / 'config/themerc'
    shutil.copyfile(source, directory / 'themerc')
    if dark:
        with (directory / 'themerc').open('a') as stream:
            stream.write("""
window.active.title.bg.color: #252e3f
window.active.label.text.color: #e8edf6
window.active.border.color: #4c6180
window.inactive.title.bg.color: #1f242e
window.inactive.label.text.color: #b8c5db
window.inactive.border.color: #30384a
menu.border.color: #505b70
menu.items.bg.color: #232936
menu.items.text.color: #edf2fc
menu.separator.color: #40495a
osd.bg.color: #1d2331
osd.border.color: #3d475d
osd.label.text.color: #edf2fc
""")
    for name, kind in BUTTONS.items():
        for state in ('active', 'inactive'):
            for variant in ('', '_hover'):
                surface = cairo.ImageSurface(cairo.FORMAT_ARGB32, TARGET, TARGET)
                draw(cairo.Context(surface), kind, state == 'active', bool(variant), dark)
                surface.write_to_png(str(directory / f'{name}{variant}-{state}.png'))


if __name__ == '__main__':
    build()
    build(True)
