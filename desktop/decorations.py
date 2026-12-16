# SPDX-License-Identifier: GPL-2.0-or-later
"""Build labwc's title-bar button variants in the disposable session."""
import math
from pathlib import Path
import shutil

import cairo

THEME = Path.home() / '.local/share/themes/LumenStep/labwc'
# Fill, edge, hover mark. Keep these independent of the shell's GTK palette.
COLORS = {
    'close': ('ff6159', 'df4b43', '781710'),
    'iconify': ('ffbe35', 'e3a31a', '784500'),
    'max': ('32c858', '21ad46', '075725'),
}


def ink(ctx, hex_rgb):
    ctx.set_source_rgb(*(v / 255 for v in bytes.fromhex(hex_rgb)))


def draw(ctx, name, active, hover, dark=False):
    ctx.translate(12, 12)
    if name == 'menu':
        if hover:
            ink(ctx, '37455a' if dark else 'dfe5ed')
            ctx.arc(0, 0, 11, 0, math.tau)
            ctx.fill()
        ink(ctx, ('dce5f2' if dark else '465061') if active or hover else '8c94a1')
        for x in (-5, 0, 5):
            ctx.arc(x, 0, 1.55, 0, math.tau)
            ctx.fill()
        return

    fill, edge, mark = COLORS[name.split('_')[0]]
    if not active and not hover:
        fill, edge = ('586278', '485368') if dark else ('cbd0d9', 'bdc2cb')
    ctx.arc(0, 0, 6.6, 0, math.tau)
    ink(ctx, fill)
    ctx.fill_preserve()
    ink(ctx, edge)
    ctx.set_line_width(.8)
    ctx.stroke()
    if not hover:
        return

    ink(ctx, mark)
    ctx.set_line_width(1.6)
    ctx.set_line_cap(cairo.LINE_CAP_ROUND)
    if name == 'close':
        for sign in (-1, 1):
            ctx.move_to(-2.7, sign * 2.7)
            ctx.line_to(2.7, -sign * 2.7)
        ctx.stroke()
    elif name == 'iconify':
        ctx.move_to(-3.5, 0)
        ctx.line_to(3.5, 0)
        ctx.stroke()
    elif name == 'max':
        for _ in range(2):
            ctx.move_to(-3.4, -3.4)
            ctx.line_to(1.6, -3.4)
            ctx.line_to(-3.4, 1.6)
            ctx.fill()
            ctx.rotate(math.pi)
    else:
        for _ in range(2):
            ctx.move_to(-.7, -.7)
            ctx.line_to(-.7, -4.5)
            ctx.line_to(-4.5, -.7)
            ctx.fill()
            ctx.rotate(math.pi)


def build(dark=False):
    directory = THEME.parents[1] / 'LumenStep-Dark/labwc' if dark else THEME
    directory.mkdir(parents=True, exist_ok=True)
    source = Path(__file__).parent / 'config/themerc'
    shutil.copyfile(source, directory / 'themerc')
    if dark:
        with (directory / 'themerc').open('a') as stream:
            stream.write("""
window.active.title.bg.color: #202530
window.active.label.text.color: #edf2fc
window.active.border.color: #384255
window.inactive.title.bg.color: #1b202a
window.inactive.label.text.color: #a6b0c3
window.inactive.border.color: #30384a
menu.border.color: #505b70
menu.items.bg.color: #232936
menu.items.text.color: #edf2fc
menu.separator.color: #40495a
osd.bg.color: #1d2331
osd.border.color: #3d475d
osd.label.text.color: #edf2fc
""")
    for name in (*COLORS, 'max_toggled', 'menu'):
        for state in ('active', 'inactive'):
            for variant in ('', '_hover'):
                surface = cairo.ImageSurface(cairo.FORMAT_ARGB32, 24, 24)
                draw(cairo.Context(surface), name, state == 'active', bool(variant), dark)
                surface.write_to_png(str(directory / f'{name}{variant}-{state}.png'))


if __name__ == '__main__':
    build()
    build(True)
