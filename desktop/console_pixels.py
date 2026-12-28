# SPDX-License-Identifier: GPL-2.0-or-later
"""A small picture engine for the console: the standard library is all it needs, and it keeps no terminal state.

Shapes are drawn on a Plate with 4×8 pixels behind every character cell. encode() splits each cell
into two colors and picks the block glyph whose shape fits the split best. Light is kept apart from
shape, two samples per cell, so a lamp can flicker without drawing its wall again. The result is a
Canvas: one glyph, one ink and one paper per cell. Colors are 24-bit integers.

Glass paints them. It wraps the curses screen, so text, keys and resizing stay with curses, and
writes a picture's changed cells itself: curses cannot address more than 255 color pairs at once."""
import curses
import math
import os

from console_rich import width

CW, CH = 4, 8
HOLE = -1                       # a pixel, an ink or a paper that lets what is behind it show
sin, cos, tau = math.sin, math.cos, math.tau


# --- Color ------------------------------------------------------------------------------

def rgb(c):
    return c >> 16, c >> 8 & 255, c & 255


def pack(r, g, b):
    """Clamp three channels of 0–255 into a color."""
    return ((0 if r < 0 else 255 if r > 255 else int(r)) << 16
            | (0 if g < 0 else 255 if g > 255 else int(g)) << 8
            | (0 if b < 0 else 255 if b > 255 else int(b)))


def mix(a, b, t):
    ar, ag, ab = a >> 16, a >> 8 & 255, a & 255
    return (int(ar+((b >> 16)-ar)*t) << 16 | int(ag+((b >> 8 & 255)-ag)*t) << 8 | int(ab+((b & 255)-ab)*t))


def scale(c, k):
    return pack((c >> 16)*k, (c >> 8 & 255)*k, (c & 255)*k)


def glare(c, light, k=1):
    """Add light, a tuple of channels, to a color."""
    return pack((c >> 16)+light[0]*k, (c >> 8 & 255)+light[1]*k, (c & 255)+light[2]*k)


def shade(c, light, k=1):
    """A color in a light, a tuple of channels where 1 leaves it as it is."""
    r, g, b = (c >> 16)*light[0]*k, (c >> 8 & 255)*light[1]*k, (c & 255)*light[2]*k
    return ((255 if r > 255 else int(r)) << 16 | (255 if g > 255 else int(g)) << 8 | (255 if b > 255 else int(b)))


def gradient(stops, t):
    """stops: (position, color) pairs in order."""
    if t <= stops[0][0]:
        return stops[0][1]
    for (a, c), (b, d) in zip(stops, stops[1:]):
        if t <= b:
            return mix(c, d, (t-a)/(b-a))
    return stops[-1][1]


def _near(a, b, gap=22):
    return (abs((a >> 16)-(b >> 16)) + abs((a >> 8 & 255)-(b >> 8 & 255)) + abs((a & 255)-(b & 255))) <= gap


def luma(c):
    """How bright a color looks, 0–1."""
    return ((c >> 16)*.3 + (c >> 8 & 255)*.55 + (c & 255)*.15)/255


def clamp(v, a=0, b=1):
    return a if v < a else b if v > b else v


def smooth(a, b, v):
    t = clamp((v-a)/(b-a))
    return t*t*(3-2*t)


# --- Repeatable chance ------------------------------------------------------------------

def _table():
    n, out = 0x9E3779B1, []
    for _ in range(4096):
        n = (n*1103515245 + 12345) & 0xFFFFFFFF
        out.append(((n ^ n >> 15) & 0xFFFFFF)/0x1000000)
    return out


_CHANCE = _table()


def chance(x, y=0, z=0):
    """A repeatable fraction for placing windows, stars and trees."""
    return _CHANCE[(int(_CHANCE[(x*31+z*977) & 4095]*4096)+y*17+z*5) & 4095]


def noise(x, y, seed=0):
    """Smooth value noise, 0–1."""
    i, j = math.floor(x), math.floor(y)
    u, v = x-i, y-j
    u, v = u*u*(3-2*u), v*v*(3-2*v)
    a, b, c, d = chance(i, j, seed), chance(i+1, j, seed), chance(i, j+1, seed), chance(i+1, j+1, seed)
    return a+(b-a)*u+(c-a)*v+(a-b-c+d)*u*v


# --- Glyphs -----------------------------------------------------------------------------

def _mask(test):
    return sum(1 << y*4+x for y in range(8) for x in range(4) if test(x, y))


FULL = (1 << 32)-1
# '▄' is left out: the same cell is drawn as '▀' with ink and paper exchanged, which light and stars rely on.
_GLYPHS = ([(chr(0x2580+n), _mask(lambda x, y: y >= 8-n)) for n in range(1, 8) if n != 4]
           + [('▀', _mask(lambda x, y: y < 4))]
           + [('▎', _mask(lambda x, y: x < 1)), ('▌', _mask(lambda x, y: x < 2)), ('▊', _mask(lambda x, y: x < 3))]
           + [(ch, _mask(lambda x, y: str((y >> 2)*2+(x >> 1)) in cells))
              for ch, cells in (('▘', '0'), ('▝', '1'), ('▖', '2'), ('▗', '3'), ('▚', '03'))]
           + [('│', _mask(lambda x, y: x == 1)), ('│', _mask(lambda x, y: x == 2)),
              ('─', _mask(lambda x, y: y == 3)), ('─', _mask(lambda x, y: y == 4)), ('━', _mask(lambda x, y: y in (3, 4))),
              ('╱', _mask(lambda x, y: x == 3-(y >> 1))), ('╲', _mask(lambda x, y: x == y >> 1))])
SHAPES = dict(reversed(_GLYPHS))        # glyph → the pixels its ink covers
SHAPES['╵'] = _mask(lambda x, y: x == 1 and y < 4)       # only for rain: fit() would find it everywhere
_fits = {}


def fit(mask):
    """The glyph for a cell whose set bits are ink, and whether ink and paper change places.
    A blank means too little of one color to draw."""
    found = _fits.get(mask)
    if found is None:
        count = mask.bit_count()
        best, found = count+1.5, (' ', False)
        if 33.5-count < best:
            best, found = 33.5-count, (' ', True)
        for ch, shape in _GLYPHS:
            miss = (mask ^ shape).bit_count()
            if miss < best:
                best, found = miss, (ch, False)
            if 32-miss < best:
                best, found = 32-miss, (ch, True)
        _fits[mask] = found
    return found


_contours = {}


def contour(a, b, c, d, level):
    """The glyph for a cell that an outline crosses, from the values at its corners: top left, top right,
    bottom left, bottom right. Like fit(), it also says whether ink and paper change places."""
    gap = max(abs(a-level), abs(b-level), abs(c-level), abs(d-level)) or 1
    key = round((a-level)/gap*6), round((b-level)/gap*6), round((c-level)/gap*6), round((d-level)/gap*6)
    found = _contours.get(key)
    if found is None:
        a, b, c, d = key
        mask = 0
        for y in range(8):
            f = (y+.5)/8
            l, r = a+(c-a)*f, b+(d-b)*f
            for x in range(4):
                if l+(r-l)*(x+.5)/4 > 0:
                    mask |= 1 << y*4+x
        found = _contours[key] = fit(mask)
    return found


# --- Shapes -----------------------------------------------------------------------------

class Plate:
    """Pixels, square on a normal font. Color HOLE erases."""
    def __init__(self, w, h, color=HOLE):
        self.w, self.h = w, h
        self.px = [[color]*w for _ in range(h)]

    def set(self, x, y, c):
        if 0 <= x < self.w and 0 <= y < self.h:
            self.px[int(y)][int(x)] = c

    def span(self, y, a, b, c):
        if 0 <= y < self.h:
            a, b = max(0, round(a)), min(self.w, round(b))
            if a < b:
                self.px[y][a:b] = [c]*(b-a)

    def rect(self, x, y, w, h, c):
        a, b = max(0, round(x)), min(self.w, round(x+w))
        if a < b:
            line = [c]*(b-a)
            for row in self.px[max(0, round(y)):max(0, round(y+h))]:
                row[a:b] = line

    def wash(self, x, y, w, h, c, t):
        """Blend a color over what is there."""
        a, b = max(0, round(x)), min(self.w, round(x+w))
        seen = {HOLE: HOLE}
        for row in self.px[max(0, round(y)):max(0, round(y+h))]:
            part = row[a:b]
            for p in set(part):
                if p not in seen:
                    seen[p] = mix(p, c, t)
            row[a:b] = [seen[p] for p in part]

    def grad(self, x, y, w, h, top, bottom, step=4):
        """A vertical gradient in bands of half a cell, so each still encodes to one glyph."""
        y0, y1 = round(y), round(y+h)
        at = y0
        while at < y1:
            end = min(y1, (at//step+1)*step)
            self.rect(x, at, w, end-at, mix(top, bottom, (at-y0)/max(1, y1-y0-step) if at-y0 < y1-y0-step else 1))
            at = end

    def ellipse(self, cx, cy, rx, ry, c):
        if rx <= 0 or ry <= 0:
            return
        for y in range(max(0, math.floor(cy-ry)), min(self.h, math.ceil(cy+ry)+1)):
            d = (y+.5-cy)/ry
            if d*d < 1:
                half = rx*math.sqrt(1-d*d)
                self.span(y, cx-half, cx+half, c)

    def poly(self, points, c):
        """Filled polygon, even-odd rule."""
        lo = max(0, math.floor(min(p[1] for p in points)))
        hi = min(self.h-1, math.ceil(max(p[1] for p in points)))
        edges = list(zip(points, points[1:]+points[:1]))
        for y in range(lo, hi+1):
            yc = y+.5
            xs = sorted(px+(yc-py)/(qy-py)*(qx-px) for (px, py), (qx, qy) in edges if (py <= yc) != (qy <= yc))
            for a, b in zip(xs[::2], xs[1::2]):
                self.span(y, a, b, c)

    def line(self, x0, y0, x1, y1, c, thick=1):
        n = max(1, math.ceil(max(abs(x1-x0), abs(y1-y0))))
        for i in range(n+1):
            x, y = x0+(x1-x0)*i/n, y0+(y1-y0)*i/n
            if thick <= 1:
                self.set(math.floor(x), math.floor(y), c)
            else:
                self.rect(x-thick/2, y-thick/2, thick, thick, c)

    def text(self, x, y, text, size, c):
        """Block lettering. size is the edge of one letter pixel."""
        for col, row, _ in lettering(text):
            self.rect(x+col*size, y+row*size, size, size, c)


_FONT = {
    'A': '.#. #.# ### #.# #.#', 'B': '##. #.# ##. #.# ##.', 'C': '.## #.. #.. #.. .##', 'D': '##. #.# #.# #.# ##.',
    'E': '### #.. ##. #.. ###', 'F': '### #.. ##. #.. #..', 'G': '.### #... #.## #..# .###', 'H': '#.# #.# ### #.# #.#',
    'I': '# # # # #', 'J': '..# ..# ..# #.# .#.', 'K': '#.# #.# ##. #.# #.#', 'L': '#.. #.. #.. #.. ###',
    'M': '#...# ##.## #.#.# #...# #...#', 'N': '#..# ##.# #.## #..# #..#', 'O': '.#. #.# #.# #.# .#.',
    'P': '##. #.# ##. #.. #..', 'Q': '.##. #..# #..# #.## .###', 'R': '##. #.# ##. #.# #.#', 'S': '.## #.. .#. ..# ##.',
    'T': '### .#. .#. .#. .#.', 'U': '#.# #.# #.# #.# ###', 'V': '#...# #...# .#.#. .#.#. ..#..',
    'W': '#...# #...# #.#.# ##.## #...#', 'X': '#.# #.# .#. #.# #.#', 'Y': '#.# #.# .#. .#. .#.',
    'Z': '### ..# .#. #.. ###', ' ': '.. .. .. .. ..'}
_FONT = {ch: [[p == '#' for p in row] for row in rows.split()] for ch, rows in _FONT.items()}


def text_width(text):
    return sum(len(_FONT[ch][0])+1 for ch in text)-1


def lettering(text):
    """(column, row, letter) for every lit pixel of a sign."""
    x = 0
    for n, ch in enumerate(text):
        for r, row in enumerate(_FONT[ch]):
            for c, on in enumerate(row):
                if on:
                    yield x+c, r, n
        x += len(_FONT[ch][0])+1


class Light:
    """Additive light, two samples per cell. Coordinates are pixels, like a Plate's."""
    def __init__(self, cols, rows):
        self.w, self.h = cols, rows*2
        self.rows = [[(0., 0., 0.)]*cols for _ in range(rows*2)]

    def glow(self, cx, cy, rx, ry, color, k=1, power=2):
        """A soft pool. color is a 24-bit color, k its strength at the center."""
        r, g, b = rgb(color)
        for j in range(max(0, int((cy-ry)/4)), min(self.h, int((cy+ry)/4)+1)):
            d = (j*4+2-cy)/ry
            rest = 1-d*d
            if rest <= 0:
                continue
            row, half = self.rows[j], rx*math.sqrt(rest)
            for i in range(max(0, int((cx-half)/4)), min(self.w, int((cx+half)/4)+1)):
                e = (i*4+2-cx)/rx
                f = rest-e*e
                if f > 0:
                    f = k*f**power
                    o = row[i]
                    row[i] = o[0]+r*f, o[1]+g*f, o[2]+b*f

    def plus(self, other, k=1):
        both = Light.__new__(Light)
        both.w, both.h = self.w, self.h
        both.rows = [[(a[0]+b[0]*k, a[1]+b[1]*k, a[2]+b[2]*k) for a, b in zip(p, q)] for p, q in zip(self.rows, other.rows)]
        return both

    def flood(self, r, g, b):
        """The same light everywhere."""
        for row in self.rows:
            row[:] = [(o[0]+r, o[1]+g, o[2]+b) for o in row]

    def fall(self, shape):
        """Light from a function of pixel position, for whole-picture falloff."""
        for j, row in enumerate(self.rows):
            row[:] = [(o[0]+n[0], o[1]+n[1], o[2]+n[2])
                      for o, n in ((o, shape(i*4+2, j*4+2)) for i, o in enumerate(row))]


def _over(a, b):
    return (min(255, (a >> 16)+(b >> 16)) << 16 | min(255, (a >> 8 & 255)+(b >> 8 & 255)) << 8
            | min(255, (a & 255)+(b & 255)))


_pools = {}


def _pool(px, py, rx, ry, color, k, power):
    """What a light adds to each cell around it, as rows of packed colors. Lamps repeat, so these are kept."""
    key = px, py, rx, ry, color, k, power
    found = _pools.get(key)
    if found is None:
        if len(_pools) > 1500:
            _pools.clear()
        found, (r, g, b) = [], rgb(color)
        rx, ry, k = max(rx, 1), max(ry, 1), k/32
        for y in range((py-ry)//8, (py+ry)//8+1):
            rest = 1-((y*8+4-py)/ry)**2
            if rest <= 0:
                continue
            half = rx*math.sqrt(rest)
            first, add = math.ceil((px-half-2)/4), []
            for x in range(first, math.floor((px+half-2)/4)+1):
                f = k*max(0, rest-((x*4+2-px)/rx)**2)**power
                add.append(pack(r*f, g*f, b*f))
            if any(add):
                found.append((y, first, add))
        _pools[key] = found
    return found


# --- Cells ------------------------------------------------------------------------------

class Canvas:
    """Cells. A glyph of '' or a paper of HOLE is a gap that a sprite leaves alone."""
    def __init__(self, w, h, paper=0):
        self.w, self.h = w, h
        self.rows = [[' ']*w for _ in range(h)]
        self.ink = [[paper]*w for _ in range(h)]
        self.paper = [[paper]*w for _ in range(h)]

    def copy(self):
        other = Canvas.__new__(Canvas)
        other.w, other.h = self.w, self.h
        other.rows, other.ink, other.paper = ([row[:] for row in part] for part in (self.rows, self.ink, self.paper))
        return other

    def load(self, back, y0=0, y1=None):
        """Take rows from a finished picture of the same size."""
        for mine, theirs in ((self.rows, back.rows), (self.ink, back.ink), (self.paper, back.paper)):
            for y in range(y0, self.h if y1 is None else y1):
                mine[y][:] = theirs[y]

    def put(self, x, y, text, ink, paper=None):
        """Characters. Without a paper they stand on what is there."""
        if not 0 <= y < self.h or x >= self.w or x+len(text) <= 0:
            return
        text = text[max(0, -x):self.w-x]
        x = max(0, x)
        n = len(text)
        if paper is None:
            for i in range(x, x+n):
                self.paper[y][i] = self.mean(i, y)
        else:
            self.paper[y][x:x+n] = [paper]*n
        self.rows[y][x:x+n] = text
        self.ink[y][x:x+n] = [ink]*n

    def mean(self, x, y):
        """One color for a whole cell."""
        paper = self.paper[y][x]
        shape = SHAPES.get(self.rows[y][x])
        return mix(paper, self.ink[y][x], shape.bit_count()/32) if shape else paper

    def halves(self, x, y):
        """The colors of a cell's upper and lower half."""
        g, a, b = self.rows[y][x], self.ink[y][x], self.paper[y][x]
        shape = SHAPES.get(g)
        if not shape:
            return b, b
        if g == '▄':
            return b, a
        return mix(b, a, (shape & 0xFFFF).bit_count()/16), mix(b, a, (shape >> 16).bit_count()/16)

    def pair(self, x, y, top, bottom):
        """Set the two halves of a cell."""
        if top == bottom:
            self.rows[y][x] = ' '
            self.ink[y][x] = self.paper[y][x] = top
        else:
            self.rows[y][x] = '▀'
            self.ink[y][x], self.paper[y][x] = top, bottom

    def stamp(self, sprite, x, y):
        """Draw a sprite. A cell it only partly covers keeps the background as its paper."""
        for j in range(max(0, -y), min(sprite.h, self.h-y)):
            runs, edges = sprite.runs[j]
            row, ink, paper = self.rows[y+j], self.ink[y+j], self.paper[y+j]
            for a, b, g, i, p in runs:
                lo, hi = max(a, -x), min(b, self.w-x)
                if lo < hi:
                    if hi-lo != b-a:
                        g, i, p = g[lo-a:hi-a], i[lo-a:hi-a], p[lo-a:hi-a]
                    row[x+lo:x+hi], ink[x+lo:x+hi], paper[x+lo:x+hi] = g, i, p
            for a, g, i, p in edges:
                if 0 <= (at := x+a) < self.w:
                    if i == HOLE:
                        i = self.mean(at, y+j)
                    if p == HOLE:
                        p = self.mean(at, y+j)
                    row[at], ink[at], paper[at] = g, i, p

    def dot(self, x, y, color, k=1, only=None):
        """A braille point at pixel x, y: stars, sparks, snow. It leaves a cell with a shape in it alone."""
        cx, cy = int(x) >> 2, int(y) >> 3
        if not (0 <= cx < self.w and 0 <= cy < self.h) or x < 0 or y < 0:
            return
        g = self.rows[cy][cx]
        if g == '▀' and _near(self.ink[cy][cx], self.paper[cy][cx]):
            # A cell of a smooth sky is as good as blank.
            g, self.paper[cy][cx] = ' ', mix(self.ink[cy][cx], self.paper[cy][cx], .5)
        bit = (1, 8, 2, 16, 4, 32, 64, 128)[(int(y) & 7) >> 1 << 1 | (int(x) & 3) >> 1]
        if g == ' ':
            base = self.paper[cy][cx]
            if only is not None and not only(base):
                return
            self.rows[cy][cx] = chr(0x2800+bit)
            self.ink[cy][cx] = mix(base, color, k) if k < 1 else color
        elif '\u2800' <= g <= '\u28ff':
            self.rows[cy][cx] = chr(ord(g) | bit)

    def shine(self, cx, cy, rx, ry, color, k=1, power=2):
        """A moving light, added straight to the cells it reaches. Pixel coordinates."""
        if rx <= 0 or ry <= 0:
            return
        cx, cy = round(cx), round(cy)
        left, top = cx >> 2, cy >> 3
        for dy, dx, add in _pool(cx & 3, cy & 7, round(rx), round(ry), color, round(k*32), power):
            y, x = top+dy, left+dx
            if not 0 <= y < self.h or x >= self.w or x+len(add) <= 0:
                continue
            if x < 0:
                add, x = add[-x:], 0
            end = min(self.w, x+len(add))
            for part in (self.ink[y], self.paper[y]):
                # Three channels are added at once. A carry between them shows which cells must be clamped.
                part[x:end] = [s if not (c ^ d ^ (s := c+d)) & 0x1010100 else _over(c, d) for c, d in zip(part[x:end], add)]

    def lit(self, light, x0=0, y0=0, x1=None, y1=None, out=None):
        """This picture under a Light of the same size, optionally only a part of it."""
        out = out or self.copy()
        x1, y1 = self.w if x1 is None else min(self.w, x1), self.h if y1 is None else min(self.h, y1)
        x0, y0 = max(0, x0), max(0, y0)
        for y in range(y0, y1):
            up, down = light.rows[2*y], light.rows[2*y+1]
            row, ink, paper = self.rows[y], self.ink[y], self.paper[y]
            grow, gink, gpaper = out.rows[y], out.ink[y], out.paper[y]
            for x in range(x0, x1):
                u, d = up[x], down[x]
                g, a, b = row[x], ink[x], paper[x]
                if g == ' ':
                    a = glare(b, u)
                    b = glare(b, d)
                    if _near(a, b, 3):
                        a = b
                    else:
                        g = '▀'
                elif g == '▄':
                    a, b = glare(a, d), glare(b, u)
                elif g == '▀':
                    a, b = glare(a, u), glare(b, d)
                else:
                    m = (u[0]+d[0])/2, (u[1]+d[1])/2, (u[2]+d[2])/2
                    a, b = glare(a, m), glare(b, m)
                grow[x], gink[x], gpaper[x] = g, a, b
        return out

    def under(self, light, k=1, out=None, area=None):
        """This picture in the glow of a Light: what no light reaches is black, and 1 shows a color as it was drawn."""
        out = out or self.copy()
        x0, y0, x1, y1 = area or (0, 0, self.w, self.h)
        for y in range(max(0, y0), min(self.h, y1)):
            up, down = light.rows[2*y], light.rows[2*y+1]
            row, ink, paper = self.rows[y], self.ink[y], self.paper[y]
            grow, gink, gpaper = out.rows[y], out.ink[y], out.paper[y]
            for x in range(max(0, x0), min(self.w, x1)):
                u, d, g = up[x], down[x], row[x]
                a, b = ink[x], paper[x]
                if g == ' ':
                    a, b = shade(b, u, k), shade(b, d, k)
                    if _near(a, b, 3):
                        a = b
                    else:
                        g = '▀'
                elif g == '▀':
                    a, b = shade(a, u, k), shade(b, d, k)
                elif g == '▄':
                    a, b = shade(a, d, k), shade(b, u, k)
                else:
                    m = (u[0]+d[0])/2, (u[1]+d[1])/2, (u[2]+d[2])/2
                    a, b = shade(a, m, k), shade(b, m, k)
                grow[x], gink[x], gpaper[x] = g, a, b
        return out


class Sprite:
    """Cells that may have gaps, sorted into solid runs and edge cells so drawing one is mostly slices."""
    def __init__(self, cells):
        self.w, self.h = cells.w, cells.h
        self.version, self.shown, self.ids, self.now = None, None, None, None
        self.runs = []
        for y in range(cells.h):
            g, i, p = cells.rows[y], cells.ink[y], cells.paper[y]
            runs, edges, x = [], [], 0
            while x < cells.w:
                if not g[x]:
                    x += 1
                elif i[x] == HOLE or p[x] == HOLE:
                    edges.append((x, g[x], i[x], p[x]))
                    x += 1
                else:
                    a = x
                    while x < cells.w and g[x] and i[x] != HOLE and p[x] != HOLE:
                        x += 1
                    runs.append((a, x, g[a:x], i[a:x], p[a:x]))
            self.runs.append((runs, edges))


    def under(self, colors, version):
        """The same sprite with its color numbers looked up in a table, kept until its own colors change."""
        if self.version != version:
            self.version = version
            if self.ids is None:
                self.ids = sorted({c for runs, edges in self.runs for run in runs for part in run[3:] for c in part}
                                  | {c for runs, edges in self.runs for edge in edges for c in edge[2:]} - {HOLE})
            now = [colors[c] for c in self.ids]
            if now != self.now:
                shown = Sprite.__new__(Sprite)
                shown.w, shown.h = self.w, self.h
                shown.runs = [([(a, b, g, [colors[c] for c in i], [colors[c] for c in p]) for a, b, g, i, p in runs],
                               [(a, g, i if i == HOLE else colors[i], p if p == HOLE else colors[p]) for a, g, i, p in edges])
                              for runs, edges in self.runs]
                self.now, self.shown = now, shown
        return self.shown


def encode(plate, key=luma):
    """Turn a Plate into cells. key says how bright a color is, for telling two groups apart."""
    cols, rows = plate.w//CW, plate.h//CH
    out = Canvas(cols, rows)
    bright = {HOLE: -1}
    bits = [1 << n for n in range(32)]
    for cy in range(rows):
        lines = plate.px[cy*CH:cy*CH+CH]
        grow, gink, gpaper = out.rows[cy], out.ink[cy], out.paper[cy]
        flat = all(line == lines[0] for line in lines)
        l0, l1, l2, l3, l4, l5, l6, l7 = lines
        for cx in range(cols):
            a = cx*4
            b = a+4
            if flat:
                px = l0[a:b]*8
            else:
                px = l0[a:b]+l1[a:b]+l2[a:b]+l3[a:b]+l4[a:b]+l5[a:b]+l6[a:b]+l7[a:b]
            kinds = set(px)
            if len(kinds) == 1:
                c = px[0]
                if c == HOLE:
                    grow[cx] = ''
                gink[cx] = gpaper[cx] = c
                continue
            if len(kinds) == 2:
                ink, paper = kinds
                if ink == HOLE:
                    ink, paper = paper, ink
                mask = sum([bit for bit, p in zip(bits, px) if p == ink])
            else:
                count = {}
                for p in px:
                    count[p] = count.get(p, 0)+1
                for p in count:
                    if p not in bright:
                        bright[p] = key(p)
                if HOLE in count and count[HOLE] >= 4:
                    group = [p for p in count if p != HOLE]
                    paper = HOLE
                else:
                    count.pop(HOLE, None)
                    # Two groups, told apart by the widest gap in brightness weighed by how much is on each side.
                    order = sorted(count, key=bright.get)
                    best, cut, total = -1, 1, sum(count.values())
                    left = 0
                    for n in range(1, len(order)):
                        left += count[order[n-1]]
                        score = (bright[order[n]]-bright[order[n-1]]+.004)*min(left, total-left)
                        if score > best:
                            best, cut = score, n
                    group = order[cut:]
                    paper = max(order[:cut], key=count.get)
                ink = max(group, key=count.get)
                group = set(group)
                mask = sum([bit for bit, p in zip(bits, px) if p in group])
            g, swap = fit(mask)
            if swap:
                ink, paper = paper, ink
            if g == ' ':
                if paper == HOLE:
                    grow[cx] = ''
                    continue
                ink = paper
            grow[cx], gink[cx], gpaper[cx] = g, ink, paper
    return out


# --- Terminals --------------------------------------------------------------------------

_STEPS = (0, 95, 135, 175, 215, 255)
_ENTRIES = [(r, g, b) for r in _STEPS for g in _STEPS for b in _STEPS] + [(8+10*i,)*3 for i in range(24)]     # from 16 on


def _miss(r, g, b):
    """How far a color is off, from the error in each channel. An error in hue shows more than one in brightness."""
    return 9*r*r + 11*g*g + 8*b*b - 2*(r+g+b)**2


def _aim(c):
    """The palette has few dark colors but many grays. A dark color aims a little past its own hue, or it would lose it."""
    r, g, b = rgb(c)
    k = .9*max(0, 1-max(r, g, b)/130)
    m = (r+g+b)/3
    return [min(255, max(0, v+(v-m)*k)) for v in (r, g, b)]


def _around(r, g, b, grays=1):
    """The entries around a color, with how far each is off in every channel."""
    sides = []
    for v in (r, g, b):
        i = 0 if v < 95 else min(5, int(v-55)//40)
        sides.append((i, min(5, i+1)))
    near = round(((3*r+5*g+2*b)/10-8)/10)
    found = {36*i+6*j+k for i in sides[0] for j in sides[1] for k in sides[2]}
    found.update(216+max(0, min(23, near+d)) for d in range(1-grays, grays))
    return [(n+16, r-x, g-y, b-z) for n in sorted(found) for x, y, z in (_ENTRIES[n],)]


_nearest = {}


def xterm(c):
    """The nearest entry of the 256-color palette, leaving the terminal's own sixteen alone."""
    found = _nearest.get(c)
    if found is None:
        if len(_nearest) > 40000:
            _nearest.clear()
        found = _nearest[c] = min(_around(*_aim(c)), key=lambda e: _miss(*e[1:]))[0]
    return found


_blends = {}


def blend(c):
    """Two entries of the 256-color palette, the share of the second that together come closest to a
    color, and the one entry to use where there is no room to mix. The palette has few dark colors and
    many pictures are of the night, so a color between two entries is woven from both. A quiet pair is
    preferred to an exact one: a pattern of unlike colors would show."""
    key = c & 0xF8F8F8 | c >> 5 & 0x070707          # 32 steps a channel. Black and white stay whole.
    found = _blends.get(key)
    if found is None:
        some = _around(*_aim(key), 2)
        one, *_ = min(some, key=lambda e: _miss(*e[1:]))
        best, found = min(_miss(*e[1:]) for e in some), (one, one, 0., one)
        for m, (p, r, g, b) in enumerate(some):
            for q, u, v, w in some[m+1:]:
                apart = _miss(r-u, g-v, b-w)
                # A weave has a quarter, a half or three quarters of the second entry.
                for f in (.25, .5, .75):
                    miss = _miss(r+(u-r)*f, g+(v-g)*f, b+(w-b)*f) + .1*f*(1-f)*apart
                    if miss < best:
                        best, found = miss, (p, q, f, one)
        if len(_blends) > 40000:
            _blends.clear()
        _blends[key] = found
    return found


def true_color():
    return os.getenv('COLORTERM', '').lower() in ('truecolor', '24bit') or 'direct' in os.getenv('TERM', '')


GRADES = (None,
          ((0, 0x030100), (.18, 0x2B0F02), (.4, 0x8A3A06), (.65, 0xE8850F), (.85, 0xFFC54A), (1, 0xFFF3C8)),
          ((0, 0x01040A), (.18, 0x06203A), (.4, 0x14568A), (.65, 0x3CA6D8), (.85, 0x9ADCF6), (1, 0xF4FCFF)),
          ((0, 0x000401), (.18, 0x04240C), (.4, 0x0B6A26), (.65, 0x25C24A), (.85, 0x84F29A), (1, 0xE6FFEA)))
GRADE_NAMES = ('Night', 'Amber', 'Frost', 'Phosphor')


class _Codes(dict):
    """Colors to the end of an SGR sequence, one lookup each after the first."""
    def __init__(self, lead, grade):
        self.lead, self.grade = lead, grade

    def __missing__(self, c):
        shown = gradient(self.grade, luma(c)**.8) if self.grade else c
        self[c] = code = '\x1b[%d;2;%d;%d;%dm' % (self.lead, *rgb(shown))
        return code


class _Weave(dict):
    """Colors to their two palette entries and the share of the second."""
    def __init__(self, grade):
        self.grade = grade

    def __missing__(self, c):
        self[c] = found = blend(gradient(self.grade, luma(c)**.8) if self.grade else c)
        return found


WEAVE = _Weave(None)


def woven(look):
    """Whether a cell with this ink, paper, weight and turn is a picture's: two colors and nothing else."""
    return look[0] is not None and look[1] is not None and not look[2] and not look[3]


class Painter:
    """Writes the cells of a Canvas that changed since the last frame."""
    def __init__(self, true=None):
        self.true = true_color() if true is None else true
        self.codes = {}
        self.old = self.place = None

    def forget(self, y=None):
        """Draw everything again, or one row of the picture."""
        if y is None:
            self.old = None
        elif self.old and 0 <= y < len(self.old[0]):
            for part in self.old:
                part[y] = [None]*self.place[2]

    def frame(self, canvas, top, left, grade=0):
        place = top, left, canvas.w, canvas.h, grade
        if place != self.place:
            self.place, self.old = place, None
        if grade not in self.codes or len(self.codes[grade][0]) > 60000:
            self.codes[grade] = ((_Codes(38, GRADES[grade]), _Codes(48, GRADES[grade])) if self.true
                                 else (_Weave(GRADES[grade]),))
        fresh = self.old is None
        if fresh:
            self.old = [[None]*canvas.h for _ in range(3)]
        oldg, oldi, oldp = self.old
        out = []
        add = out.append
        if self.true:
            inks, papers = self.codes[grade]
            ink = paper = None
        else:
            cell = self.woven(out, *self.codes[grade])
        for y in range(canvas.h):
            g, a, b = canvas.rows[y], canvas.ink[y], canvas.paper[y]
            if fresh:
                dirty = range(canvas.w)
            elif g == oldg[y] and a == oldi[y] and b == oldp[y]:
                continue
            else:
                dirty = [x for x, (p, q, r, s, t, u) in enumerate(zip(g, oldg[y], b, oldp[y], a, oldi[y]))
                         if p != q or r != s or t != u and p != ' ']
            oldg[y], oldi[y], oldp[y] = g[:], a[:], b[:]
            at = -1
            if self.true:
                # Exact color is most of what a terminal is sent, so its cells are written here, not in a call each.
                for x in dirty:
                    if x != at:
                        add(f'\x1b[{top+y+1};{left+x+1}H')
                    at = x+1
                    ch = g[x]
                    if b[x] != paper:
                        paper = b[x]
                        add(papers[paper])
                    if ch != ' ' and a[x] != ink:
                        ink = a[x]
                        add(inks[ink])
                    add(ch)
                continue
            for x in dirty:
                if x != at:
                    add(f'\x1b[{top+y+1};{left+x+1}H')
                cell(x, y, g[x], a[x], b[x])
                at = x+1
        return ''.join(out)

    @staticmethod
    def woven(out, pairs):
        """Cells in the 256-color palette. A flat cell mixes its two entries with a shade glyph, which is
        finer than any pattern of cells. A cell with a shape in it has no room for that and takes the nearer
        entry. Either way a color always comes out the same, so nothing shimmers."""
        add, now = out.append, [None, None]

        def cell(x, y, ch, a, b):
            p, q, f, one = pairs[b]
            if ch == '▀':
                other = pairs[a]
                if other[0] == p and other[1] == q and -.26 < f-other[2] < .26:
                    # Two halves a shade apart, as in a sky: one cell of the tone between them.
                    ch, f = ' ', (f+other[2])/2
            if ch == ' ':
                n = int(f*4+.5)
                if n == 0 or p == q:
                    b = p
                elif n == 4:
                    b = q
                else:
                    ch, a, b = '░▒▓'[n-1], q, p
            else:
                b, a = one, pairs[a][3]
                if a == b and _letter(ch):
                    p, q, f, _ = pairs[b]
                    a = q if a == p else p          # lettering never dissolves into its paper
            if b != now[1]:
                add(f'\x1b[48;5;{b}m')
                now[1] = b
            if ch != ' ' and a != now[0]:
                add(f'\x1b[38;5;{a}m')
                now[0] = a
            add(ch)
        return cell


def _letter(g):
    return g not in ('', ' ') and g not in SHAPES and not '\u2800' <= g <= '\u28ff'


# --- One color ----------------------------------------------------------------------------
#
# Without color a picture is printed in the terminal's own ink: full for what is lit, faint for what
# lies in shadow, each in four densities. That makes eight tones where bold and reverse video alone
# give two. An outline against the dark keeps its shape to a quarter of a cell.

_QUADS = ' ▘▝▀▖▌▞▛▗▚▐▜▄▙▟█'       # bit 1 upper left, 2 upper right, 4 lower left, 8 lower right
# (tone, glyph, look) from black to full ink. Looks: 0 plain, 1 bold, 2 reverse, 3 faint.
_SCALES = (((.14, ' ', 0), (.36, '░', 0), (.58, '▒', 0), (.8, '▓', 0), (9, '█', 0)),
           ((.07, ' ', 0), (.17, '░', 3), (.29, '▒', 3), (.42, '▓', 3), (.6, '█', 3), (.82, '▓', 0), (9, '█', 0)))
_covers = {}
_tones = {}
_prints = {}


def _cover(g):
    """How much of each quarter of a cell a glyph's ink fills."""
    found = _covers.get(g)
    if found is None:
        shape = FULL & 0xFFFF0000 if g == '▄' else SHAPES.get(g, 0)
        found = _covers[g] = tuple(sum(shape >> (y*4+x) & 1 for y in range(j, j+4) for x in range(i, i+2))/8
                                   for j in (0, 4) for i in (0, 2))
    return found


_exposure = [.2, .82]
_metered = [None, .2, .82]


def tone(c):
    """How much ink a color gets on a dark screen, 0–1, at the exposure the picture was given. The curve
    is steep: a few clear tones and firm shapes read better in one ink than a faithful gray."""
    found = _tones.get(c)
    if found is None:
        v = (luma(c)**.5-_exposure[0])/(_exposure[1]-_exposure[0])
        found = _tones[c] = 0 if v < .03 else min(1, v)**1.45
    return found


def expose(canvas, scene=None):
    """Set black and white by what the picture holds, as a camera does: its darkest third goes black and
    its lightest tenth white. A warm room and a night sky then both use the whole of the scale.
    A new scene is metered at once. After that the reading is averaged over a few seconds and the
    setting stays until it is clearly off, so a flame does not pump it."""
    seen = sorted(luma(c)**.5 for y in range(0, canvas.h, 2)
                  for row in (canvas.ink[y], canvas.paper[y]) for c in row[y & 2::3])
    if not seen:
        return
    lo, hi = seen[int(len(seen)*.35)], seen[int(len(seen)*.9)]
    lo = min(lo, .5)
    hi = max(hi, lo+.3, .5)
    scene = scene, canvas.w, canvas.h
    fresh, _metered[0] = _metered[0] != scene, scene
    for i, now in enumerate((lo, hi)):
        _metered[i+1] = now if fresh else _metered[i+1]+(now-_metered[i+1])*.06
        want = round(_metered[i+1]*40)/40
        if want != _exposure[i] and (fresh or abs(_metered[i+1]-_exposure[i]) > .06):
            _exposure[i] = want
            _tones.clear()
            _prints.clear()


def _print(g, a, b, place, light, faint):
    """One cell without color: its glyph and a look."""
    a, b = tone(a), tone(b)
    if light:
        a, b = 1-a, 1-b
    if _letter(g):
        if abs(a-b) >= .2:
            # Lettering that was meant to be read: a sign, a tag, a caption.
            return (g, 2) if b > a else (g, 1 if a > .8 else 3 if a < .5 and faint else 0)
        g = ' '
    elif '\u2800' <= g <= '\u28ff':
        if a-b > .25 and b < .4:
            return g, 0 if a > .6 or not faint else 3
        g = ' '
    if g == ' ':
        a = b
    elif g != '▚' and (a < .12 and b > .85 or b < .12 and a > .85):
        # Black against white keeps the finer glyph.
        return g, 2 if b > a else 0
    quarters = [b+(a-b)*f for f in _cover(g)]
    low, high = min(quarters), max(quarters)
    v = sum(quarters)/4
    flat = next((g, look) for top, g, look in _SCALES[faint] if v < top)
    if high-low > .16:
        # A shape is worth more than a tone. Its lit side keeps its place to the quarter, in full ink or
        # faint, and its dark side goes black, unless one even tone is much nearer the truth.
        middle = (low+high)/2
        bits = sum(1 << n for n, q in enumerate(quarters) if q > middle)
        even = sum((q-v)**2 for q in quarters)
        best = None
        for ink, look in ((.5, 3), (1, 0)) if faint else ((1, 0),):
            miss = sum((q-(ink if bits >> n & 1 else 0))**2 for n, q in enumerate(quarters))
            if best is None or miss < best[0]:
                best = miss, look
        if best[0] < even*1.6:
            return _QUADS[bits], best[1]
    return flat


def plain(canvas, screen, light=False, faint=None, scene=None):
    """A picture without color: shades of the terminal's ink, faint ink, bold and reverse video only."""
    looks = (0, curses.A_BOLD, curses.A_REVERSE, curses.A_DIM)
    if faint is None:
        faint = _dims()
    expose(canvas, scene)
    if len(_prints) > 200000:
        _prints.clear()
    for y in range(canvas.h):
        row, papers = canvas.rows[y], canvas.paper[y]
        place = (y & 1)*2+light*4+faint*8
        line, look = [], []
        for x, (g, a, b) in enumerate(zip(row, canvas.ink[y], papers)):
            key = g, a, b, place+(x & 1)
            found = _prints.get(key)
            if found is None:
                found = _prints[key] = _print(g, a, b, key[3] & 3, light, faint)
            line.append(found[0])
            look.append(found[1])
        text = [out == g and _letter(g) for g, out in zip(row, line)]
        for x, g in enumerate(row):
            # Lettering stands on one even strip: the blanks of a sign or a tag look like its letters.
            if g == ' ':
                near = (x-1 if x and text[x-1] and papers[x-1] == papers[x]
                        else x+1 if x+1 < canvas.w and text[x+1] and papers[x+1] == papers[x] else None)
                if near is not None:
                    line[x], look[x] = ' ', 2 if look[near] == 2 else 0
        start = 0
        for x in range(1, canvas.w+1):
            if x == canvas.w or look[x] != look[start]:
                screen.addstr(y, start, ''.join(line[start:x]), looks[look[start]])
                start = x


def _dims():
    """Whether the terminal has faint ink."""
    try:
        return bool(curses.tigetstr('dim'))
    except curses.error:
        return False


def sgr(fg, bg=None, bold=False, turned=False, true=True):
    out = '\x1b[0' + ';1'*bold + ';7'*turned
    for lead, c in ((38, fg), (48, bg)):
        if c is not None:
            out += ';%d;2;%d;%d;%d' % (lead, *rgb(c)) if true else f';{lead};5;{xterm(c)}'
    return out + 'm'


class Tint(int):
    """A curses attribute that also knows its exact color. curses draws the nearest pair, Glass the rest.
    Turned, ink and paper change places: a hole in the shape of the glyph, showing the terminal's own background."""
    fg = bg = None
    bold = turned = False

    def __new__(cls, attr, fg=None, bg=None, bold=False, turned=False):
        self = super().__new__(cls, attr | (curses.A_BOLD if bold else 0))
        self.fg, self.bg, self.bold, self.turned = fg, bg, bold, turned
        return self

    def __or__(self, other):
        return Tint(int(self), self.fg, self.bg, True, self.turned) if other == curses.A_BOLD else int(self) | other


class Glass:
    """The curses screen with exact color on top.

    Tinted text goes to curses first, in the nearest pair, so curses always knows which glyph is where and
    clears it when it goes. A tint without a pair, such as the wordmark's, would show for a moment without its
    color, so curses holds no-break spaces there, which it never clears with the rest of a line. A picture owns
    its rectangle in the same way, and curses draws the whole screen once when the picture leaves."""
    def __init__(self, screen, write=None, true=None):
        self.screen = screen
        self.true = true_color() if true is None else true
        self.write = write or _write
        self.size = self.held = None
        self.waiting = False
        self.begin()
        self.was = {}, {}
        self.painters = {}
        self.looks = {}

    def begin(self):
        self.tints, self.lines, self.pictures = {}, {}, []

    def __getattr__(self, key):
        return getattr(self.screen, key)

    def erase(self):
        """Forget the frame. curses hears of it once there is text: a picture alone may leave it nothing to do."""
        self.begin()
        self.waiting = True

    def settle(self):
        self.waiting = False
        self.screen.erase()
        for y, x, canvas, _ in self.pictures:
            self.fill(y, x, canvas)

    def fill(self, y, x, canvas):
        rows, columns = self.screen.getmaxyx()
        for j in range(canvas.h):
            # curses cannot write the last cell of the screen without moving on from it.
            self.screen.addstr(y+j, x, '\xa0'*(canvas.w-(y+j == rows-1 and x+canvas.w == columns)), 0)

    def clearok(self, flag):
        self.size = None
        self.screen.clearok(flag)

    def addstr(self, y, x, text, attr=0):
        if self.waiting:
            self.settle()
        self.screen.addstr(y, x, '\xa0'*width(text) if isinstance(attr, Tint) and not attr else text, attr)
        self.lines.setdefault(y, []).append((x, text, int(attr)))
        row = self.tints.get(y)
        # A palette of 256 already has the exact color of a pair, chosen for contrast.
        if isinstance(attr, Tint) and (self.true or not attr):
            if row is None:
                row = self.tints[y] = {}
            look = attr.fg, attr.bg, attr.bold, attr.turned
            if len(text) == 1:
                row[x] = text, look
                return
            for ch in text:
                cells = 1 if ch < '\u0300' or '\u2500' <= ch < '\u2a00' else width(ch)
                if cells:
                    row[x] = ch, look
                    if cells == 2:
                        row.pop(x+1, None)
                    x += cells
                elif x-1 in row:
                    row[x-1] = row[x-1][0]+ch, look
        elif row:
            for i in range(x, x+width(text)):
                row.pop(i, None)

    def picture(self, y, x, canvas, grade=0):
        self.pictures.append((y, x, canvas, grade))
        if not self.waiting:
            self.fill(y, x, canvas)

    def refresh(self):
        size = self.screen.getmaxyx()
        fresh = size != self.size
        self.size = size
        places = [(y, x, canvas.w, canvas.h) for y, x, canvas, _ in self.pictures]
        if self.waiting and (fresh or places != self.held):
            self.settle()
        self.held = None if self.lines else places
        self.waiting = False
        painters = {}
        for y, x, canvas, grade in self.pictures:
            painters[y, x, canvas.w, canvas.h] = self.painters.pop((y, x, canvas.w, canvas.h), None) or Painter(self.true)
        if self.painters:
            # A picture left or moved. curses believes its cells are blank.
            self.screen.redrawwin()
            fresh = True
        self.painters = painters
        tints, lines = self.was
        parts = []
        bare = {y for y, row in tints.items() if y < size[0] and row.keys()-self.tints.get(y, {}).keys()}
        for y in bare:
            # curses does not know that a glyph it left in place still has our color. It draws the whole line
            # again, across any picture beside it.
            self.screen.redrawln(y, 1)
        for y, x, canvas, grade in self.pictures:
            painter = painters[y, x, canvas.w, canvas.h]
            if fresh:
                painter.forget()
            for row in bare:
                painter.forget(row-y)
            parts.append(painter.frame(canvas, y, x, grade))
        for y, row in self.tints.items():
            # curses may repaint any part of a line it touches, so a changed line is tinted again as a whole.
            if row and (fresh or y in bare or row != tints.get(y) or self.lines.get(y) != lines.get(y)):
                parts.append(self._tint(y, row))
        self.was = self.tints, self.lines
        text = ''.join(parts)
        if text:
            self.write('\x1b[?2026h')
        self.screen.refresh()
        if text:
            # Save and restore the cursor with its attributes, which belong to curses.
            self.write('\x1b7'+text+'\x1b8\x1b[?2026l')

    def _tint(self, y, row):
        out, at, style = [], -1, None
        for x in sorted(row):
            ch, look = row[x]
            if x != at:
                out.append(f'\x1b[{y+1};{x+1}H')
            if not self.true and woven(look):
                # A picture laid as text, such as the wordmark: its colors are woven like any picture's.
                if style != 'woven':
                    out.append('\x1b[0m')
                    cell, style = Painter.woven(out, WEAVE), 'woven'
                cell(x, y, ch, look[0], look[1])
                at = x+1
                continue
            if look != style:
                out.append(self.looks.get(look) or self.looks.setdefault(look, sgr(*look, self.true)))
                style = look
            out.append(ch)
            at = x+1 if ch < '\u1100' or '\u2500' <= ch < '\u2a00' else -1
        return ''.join(out)


def _write(text):
    data = memoryview(text.encode())
    while data:
        data = data[os.write(1, data):]
