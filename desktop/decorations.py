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
BUTTONS = {'iconify': 'minimize', 'max': 'maximize', 'max_toggled': 'restore', 'close': 'close'}
TARGET = 32
ICON = 20
STROKE = 1.75


def color(kind, active, hover, dark):
    if kind == 'close' and hover:
        return '#ff9ba9' if dark else '#ac2039'
    if active:
        return '#e8edf6' if dark else '#202b43'
    return '#b8c5db' if dark else '#45526a'


def draw(ctx, kind, active, hover, dark=False):
    rgb = tuple(v / 255 for v in bytes.fromhex(color(kind, active, hover, dark)[1:]))
    if hover:
        ctx.set_source_rgba(*rgb, .06)
        for i, (x, y) in enumerate(((24, 8), (24, 24), (8, 24), (8, 8))):
            ctx.arc(x, y, 8, (i-1)*math.pi/2, i*math.pi/2)
        ctx.close_path()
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
window.active.title.bg.color: #1f242e
window.active.label.text.color: #e8edf6
window.active.border.color: #384255
window.inactive.title.bg.color: #1b202a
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
