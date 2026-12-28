# SPDX-License-Identifier: GPL-2.0-or-later
"""Readings as pictures: histories, shares of a whole and where a window sits.

Every reading keeps its own place and height. A second without one is a dot on the floor, never a zero,
which has a line of its own. Without color the same shapes are built from block characters alone."""
import math

from console_pixels import HOLE, Plate, chance, encode, fit, mix, noise

BLOCKS = '▁▂▃▄▅▆▇█'
GAP = '·'


def _column(history, span, cols, i):
    """The reading shown in column i, where the newest one ends at the right edge."""
    at = int((i+.5)*span/cols)-(span-len(history))
    return history[at] if at >= 0 else None


def spark(put, palette, y, x, cols, history, scale):
    """One row, one column per reading."""
    history = history[-cols:] if cols > 0 else []
    for i in range(cols):
        v = history[i-cols+len(history)] if i >= cols-len(history) else None
        if v is None:
            put(y, x+i, GAP, 'rule')
            continue
        f = max(0, min(1, v/scale))
        style = palette.ink(i/max(1, cols-1))
        if palette.rich:
            style = palette.tint(palette.lift(palette.sink(palette.hue(i/max(1, cols-1)), .3-.3*f), .3*f))
        put(y, x+i, BLOCKS[round(f*7)], style)


def area(put, palette, y, x, cols, rows, history, scale, span=None, hues=(0, 1), grid=False):
    """A filled line over the last span readings, stretched to the width. hues is the part of the theme it runs through."""
    if cols <= 0 or rows <= 0:
        return
    span = min(span or cols, cols)
    history = list(history)[-span:]
    if rows == 1:
        return spark(put, palette, y, x, cols, [_column(history, span, cols, i) for i in range(cols)], scale)
    if grid:
        for part in ((.25, .5, .75) if rows >= 8 else (.5,)):
            put(y+round(rows*(1-part)), x, '┈'*cols, 'rule')
    if not palette.rich:
        for i in range(cols):
            v = _column(history, span, cols, i)
            if v is None:
                put(y+rows-1, x+i, GAP, 'rule')
                continue
            units = max(1, min(rows*8, round(v/scale*rows*8)))
            for level in range((units+7)//8):
                put(y+rows-1-level, x+i, BLOCKS[min(units-level*8, 8)-1], palette.ink(i/max(1, cols-1)))
        return
    high = rows*8
    slot = cols*4/span
    tops = []
    for px in range(cols*4):
        # Straight lines between readings. Next to a gap the last one holds to the end of its own second.
        at = (px+.5)/slot-.5-(span-len(history))
        own = int(at+.5) if at > -.5 else -1
        v = history[own] if 0 <= own < len(history) else None
        if v is not None:
            other = own+(1 if at > own else -1)
            if 0 <= other < len(history) and history[other] is not None:
                v += (history[other]-v)*abs(at-own)
            v = high-max(1, min(high, v/scale*high))
        tops.append(v)
    # The line is as thick on a slope as on the level: it follows the lowest of three neighbors.
    floors = [v if v is None else max(u for u in tops[max(0, px-1):px+2] if u is not None)+2 for px, v in enumerate(tops)]
    for i in range(cols):
        four = tops[i*4:i*4+4]
        color = palette.hue(hues[0]+(hues[1]-hues[0])*i/max(1, cols-1))
        line = palette.lift(color, .3)
        if all(v is None for v in four):
            put(y+rows-1, x+i, GAP, 'rule')
            continue
        for row in range(rows):
            crest = body = 0
            for n, v in enumerate(four):
                if v is not None:
                    a, b = round(v)-row*8, round(floors[i*4+n])-row*8
                    for j in range(max(0, a), 8):
                        if j < b:
                            crest |= 1 << j*4+n
                        else:
                            body |= 1 << j*4+n
            whole = crest | body
            if not whole:
                continue
            fill = palette.sink(color, .3+.5*(row+.5)/rows)
            if whole.bit_count() == 32:
                glyph, turned = fit(crest)
                ink, paper = (fill, line) if turned else (line, fill)
            else:
                glyph, turned = fit(whole)
                share = crest.bit_count()/whole.bit_count()
                ink, paper = mix(fill, line, min(1, share*2.4)), HOLE
                if turned:
                    ink, paper = paper, ink
            if glyph == ' ':
                if paper == HOLE:
                    continue
                ink = paper
            put(y+row, x+i, glyph, palette.tint(ink, paper))


def share(put, palette, y, x, cols, start, part, fraction):
    """One part of a whole, in its own place on the bar the parts divide."""
    a, b = round(cols*start), round(cols*min(1, start+part))
    if part > 0 and a == b:
        b = min(cols, a+1)
        a = b-1
    for i in range(cols):
        inside = a <= i < b
        if palette.rich:
            color = palette.hue(fraction)
            put(y, x+i, '█' if inside else ' ',
                palette.tint(palette.lift(color, .25*(i-a)/max(1, b-a)) if inside else palette.sink(color, .8), palette.sink(color, .8)))
        else:
            put(y, x+i, '━' if inside else '─', palette.ink(fraction) if inside else 'rule')


def overview(put, palette, y, x, w, h, desks, windows):
    """Every workspace as a display with its windows, for the room under the list."""
    desks = desks[:max(1, (w+3)//19)]
    if not desks or not palette.rich or h < 6 or w < 40:
        return
    cols = min(34, (w+3)//len(desks)-3)
    rows = min(h-1, max(4, round(cols*9/32)))
    for i, desk in enumerate(desks):
        own = [row for row in windows if str(row['workspace']) == str(desk.get('number', i+1))]
        # The focused window stands in front, a floating one over its tiled neighbors.
        own.sort(key=lambda row: (row['focused'], row['placement'] == 'floating'))
        chosen = next((n for n, row in enumerate(own) if row['focused']), -1)
        left = x+i*(cols+3)
        palette.paint(put, y, left, miniature(palette, [place(row['placement']) for row in own], chosen, cols, rows,
                                                        [row['app'] for row in own]))
        put(y+rows, left, (('● ' if desk['active'] else '○ ')+desk['name'])[:cols], 'accent' if desk['active'] else 'muted')


# --- Windows ----------------------------------------------------------------------------

_miniatures = {}


def miniature(palette, places, chosen=None, cols=8, rows=2, names=()):
    """A little display. places are (x, y, width, height) as parts of it, or None for a minimized window."""
    key = tuple(places), tuple(names), chosen, cols, rows, tuple(palette.shades), palette.light
    canvas = _miniatures.get(key)
    if canvas is None:
        w, h = cols*4, rows*8
        large = rows > 3
        p = Plate(w, h)
        top, low, tone = palette.hue(.75), palette.hue(.35), palette.hue(.5)
        dim = .55 if palette.light else .7
        p.grad(0, 0, w, h, palette.sink(top, dim), palette.sink(low, dim-.2), 4)
        if large:
            for x in range(w):
                # The wallpaper: two lines of hills.
                for n, color in enumerate((palette.sink(top, dim+.1), palette.sink(tone, dim+.2))):
                    y = round(h*(.52+.2*n)-h*.2*noise(x/(26-8*n), n, 9+cols))
                    p.rect(x, y, 1, h-y, color)
            p.rect(0, 0, w, 2, palette.sink(tone, .8))
        for i, area_of in enumerate(places):
            if area_of is None:
                # Only its button in the dock is left.
                p.rect(w//2-6, h-3, 12, 2, palette.sink(tone, .2))
                continue
            x, y, a, b = area_of
            x, y, a, b = round(x*w), round(y*h), round(a*w), round(b*h)
            if large and not y:
                y, b = 2, b-2
            front = chosen is None or i == chosen
            page = mix(tone, 0xFFFFFF, .78 if front else .55) if palette.light or front else mix(tone, 0x20243A, .62)
            p.rect(x+1, y+1, a-1, b-1, page)
            p.rect(x+1, y+1, a-1, 4 if large else max(2, b//5), palette.hue(.45) if front else palette.sink(palette.hue(.45), .4))
            if large:
                p.rect(x+a-5, y+2, 2, 2, palette.lift(palette.hue(.45), .6))
                for line, row in enumerate(range(y+16, y+b-4, 4)):
                    # Something that looks like writing.
                    p.rect(x+5, row, max(2, round((a-12)*(.45+.5*chance(line, i, 7)))), 1, mix(page, 0x000000 if front else tone, .3))
        canvas = _miniatures[key] = encode(p)
        for i, (area_of, name) in enumerate(zip(places, names)):
            if area_of and large:
                x, y, a, b = area_of
                col, row, room = round(x*cols)+1, max(1, math.ceil((y*h+5)/8)), round(a*cols)-2
                front = i == chosen
                canvas.put(col, row, name[:room], 0x14162A if front or palette.light else 0xF0F0FA)
        if len(_miniatures) > 60:
            del _miniatures[next(iter(_miniatures))]
    return canvas


def place(name):
    """Where the window list says a window is."""
    if name == 'minimized':
        return None
    if name == 'floating':
        return .16, .2, .68, .62
    x, w = 0, 1
    if 'left' in name:
        w = 2/3 if 'wide' in name else .5
    elif 'right' in name:
        w = 2/3 if 'wide' in name else .5
        x = 1-w
    elif 'middle' in name:
        x, w = 1/3, 1/3
    y, h = (.5, .5) if 'bottom' in name else (0, .5) if 'top' in name else (0, 1)
    return x, y, w, h
