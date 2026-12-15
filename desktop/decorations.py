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


def draw(ctx, name, active, hover):
    ctx.translate(12, 12)
    if name == 'menu':
        if hover:
            ink(ctx, 'dfe5ed')
            ctx.arc(0, 0, 11, 0, math.tau)
            ctx.fill()
        ink(ctx, '465061' if active or hover else '8c94a1')
        for x in (-5, 0, 5):
            ctx.arc(x, 0, 1.55, 0, math.tau)
            ctx.fill()
        return

    fill, edge, mark = COLORS[name.split('_')[0]]
    if not active and not hover:
        fill, edge = 'cbd0d9', 'bdc2cb'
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


def build():
    THEME.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(Path(__file__).parent / 'config/themerc', THEME / 'themerc')
    for name in (*COLORS, 'max_toggled', 'menu'):
        for state in ('active', 'inactive'):
            for variant in ('', '_hover'):
                surface = cairo.ImageSurface(cairo.FORMAT_ARGB32, 24, 24)
                draw(cairo.Context(surface), name, state == 'active', bool(variant))
                surface.write_to_png(str(THEME / f'{name}{variant}-{state}.png'))


if __name__ == '__main__':
    build()
