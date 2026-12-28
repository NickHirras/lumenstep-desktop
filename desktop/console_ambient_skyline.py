# SPDX-License-Identifier: GPL-2.0-or-later
"""After Hours, skyline: Vesper Quay, an original harbor city that drifts past from dusk to dawn.

Nothing here is drawn twice for the time of day. Buildings are kept in numbered materials, and a
table turns each number into its color for the hour. Only the table changes as night falls."""
import math
import random
import time

from console_pixels import (Canvas, HOLE, Plate, Sprite, chance, clamp, encode, lettering, luma, mix, rgb, scale,
                            smooth, text_width)

sin, cos, tau = math.sin, math.cos, math.tau
CYCLE = 210                         # seconds from one dusk to the next
TURNS = 24                          # pictures of the wheel in a third of a turn
DUSK = dict(s0=0x12355C, s1=0x3F7A8C, s2=0xF09A72, s3=0xFFD394, hill=0x7D8A8C, far=0x4F7184, mid=0x2C5470,
            near=0x16344F, cloud=0xFFC9A0, stars=.1, glow=.75)
NIGHT = dict(s0=0x040A1C, s1=0x081D3A, s2=0x0F4058, s3=0x2A8486, hill=0x14485C, far=0x0F3A54, mid=0x0A2842,
             near=0x07182E, cloud=0x1C5468, stars=1, glow=1)
DAWN = dict(s0=0x25406F, s1=0x5F87A8, s2=0xF2A08C, s3=0xFFE2AC, hill=0x8796A4, far=0x5D7C98, mid=0x365A7E,
            near=0x1C3A5E, cloud=0xFFD8BC, stars=.15, glow=.7)
HOURS = ((0, DUSK), (.06, DUSK), (.24, NIGHT), (.62, NIGHT), (.78, DAWN), (.86, DAWN), (1, DUSK))
TINTS = (0x1F6470, 0x8A4138, 0x1D4A78, 0x2F6A55, 0xA8683A, 0x3A5F8C, 0x73505A)
GOLD, CORAL, MINT, CREAM = 0xFFD27A, 0xFF7A59, 0x86F0CC, 0xFFF1CF
# Every third plot on the quay is a landmark, with its width.
LANDMARKS = (('terminal', 200), ('lighthouse', 34), ('ferris', 84), ('teapot', 84), ('clock', 34),
             ('observatory', 66), ('greenhouse', 96), ('books', 52), ('cat', 54), ('windmill', 58))


def hour(p):
    """The palette at a point of the cycle."""
    i = next(n for n in range(len(HOURS)-1) if p <= HOURS[n+1][0])
    (a, one), (b, two) = HOURS[i], HOURS[i+1]
    f = smooth(0, 1, (p-a)/(b-a))
    return {k: mix(v, two[k], f) if type(v) is int and k not in ('stars', 'glow') else v+(two[k]-v)*f for k, v in one.items()}


class Materials:
    """Colors as recipes. An entry may only refer to earlier ones, so one pass works them all out."""
    def __init__(self):
        self.ids, self.recipes, self.tone = {}, [], []

    def make(self, *recipe):
        if recipe not in self.ids:
            self.ids[recipe] = len(self.recipes)
            self.recipes.append(recipe)
            self.tone.append(self.solve(recipe, self.tone, DUSK, 0))
        return self.ids[recipe]

    def color(self, c):
        return self.make('color', c)

    def role(self, name):
        return self.make('role', name)

    def mix(self, a, b, t):
        return self.make('mix', a, b, round(t, 3))

    def scale(self, a, k):
        return self.make('scale', a, round(k, 3))

    def solve(self, recipe, done, hour, t):
        match recipe:
            case ('color', c):
                return c
            case ('role', name):
                return hour[name]
            case ('mix', a, b, f):
                return mix(done[a], done[b], f)
            case ('scale', a, k):
                return scale(done[a], k)
            case ('paint', c, f):
                # Painted walls lose their color as the light goes.
                return mix(hour['near'], c, f*(.35+.65*(1-hour['stars']*.55)))
            case ('window', on, off, when):
                # Every window has its own bedtime.
                return done[on] if hour['stars'] > when[0] and not when[1] < t/CYCLE % 1 < .74 else done[off]
            case ('bulb', on, off, n):
                return done[on] if int(t*3)+n & 1 else done[off]
            case ('sweep', on, n):
                return 0xFFFFFF if abs(n-t*9 % 70) < 2 else done[on]

    def table(self, hour, t):
        done = []
        for recipe in self.recipes:
            done.append(self.solve(recipe, done, hour, t))
        return done


class Skyline:
    rate = 8
    wet = None

    def __init__(self, w, h):
        self.w, self.h = w, h
        self.W, self.H = w*4, h*8
        self.k = k = max(.4, self.H/192)
        self.unit = max(1, round(k*.85))
        self.base = round(self.H*.775/8)*8
        self.water = min(self.h-1, (self.base+max(4, round(6*k/4)*4)+7)//8)*8
        self.m = Materials()
        self.near = self.m.role('near')
        self.cream, self.gold, self.coral = map(self.m.color, (CREAM, GOLD, CORAL))
        self.letter = 4*max(1, int(k*1.04))
        r = random.Random(5)
        self.stars = [(int(r.random()*self.W), int(r.random()*self.base*.72), r.uniform(.4, 1), r.random()*6, r.uniform(.5, 2))
                      for _ in range(self.w*self.h//18)]
        self.lanterns = [(r.random(), r.random(), r.uniform(.6, 1.2), r.random()*9) for _ in range(9)]
        self.back = self.strip(31, 34, lambda r, i: dict(
            type='far', w=self.s4(r.uniform(12, 30)), h=self.s4(r.uniform(22, 78)*(1.25 if r.random() < .2 else 1)),
            kind=r.randrange(6), tone=round(r.uniform(.9, 1.12), 2)))
        self.middle = self.strip(47, 30, lambda r, i: dict(
            type='mid', w=self.s4(r.uniform(24, 46)), h=self.s8(r.uniform(36, 92)), kind=r.randrange(7),
            tone=round(r.uniform(.88, 1.2), 2), gap=self.s4(8) if r.random() < .3 else 0))
        self.front = self.strip(11, 3*len(LANDMARKS), self.plot)
        self.sprites = {}
        self.sky, self.night = Canvas(w, h), Canvas(w, h)
        self.canvas = Canvas(w, h)
        self.version = None

    # Lengths in units of a 192-high stage, snapped to whole or half cells.
    def s4(self, v):
        return max(4, round(v*self.k/4)*4)

    def s8(self, v):
        return max(8, round(v*self.k/8)*8)

    def plot(self, r, i):
        if i % 3 == 0:
            kind, wide = LANDMARKS[i//3]
            wide = self.s4(wide)
            if kind == 'terminal':
                wide = max(wide, text_width('VESPER QUAY')*self.letter+self.s4(24))
            return dict(type=kind, w=wide, gap=self.s4(6))
        return dict(type='house', w=self.s4(r.uniform(26, 46)), h=self.s8(r.uniform(26, 62)), kind=r.randrange(6),
                    tint=r.randrange(len(TINTS)), shop=r.random() < .6, gap=self.s4(8) if r.random() < .35 else 0)

    @staticmethod
    def strip(seed, count, make):
        """A row of buildings that repeats."""
        r, items, x = random.Random(seed), [], 0
        for i in range(count):
            item = make(r, i)
            item.update(x=x, seed=seed*100+i)
            x += item['w']+item.get('gap', 0)
            items.append(item)
        return items, x

    def visible(self, strip, offset, lead):
        items, wide = strip
        start = -(offset % wide)
        while start < self.W+lead:
            for item in items:
                x = start+item['x']
                if -lead < x+item['w'] and x < self.W+lead:
                    yield item, x
            start += wide

    # --- Drawing ---------------------------------------------------------------------------

    def paint(self, c, f):
        return self.m.make('paint', TINTS[c], f)

    def lit(self, on, off, seed, i, j, share):
        """A window: its own color, whether it is ever on, and when its people go to bed."""
        n = chance(seed, i, j)
        if n > share:
            return off
        v = chance(seed+7, i, j)
        warm = self.m.mix(on, self.m.color(CORAL if v < .25 else MINT if v < .4 else CREAM), .3)
        return self.m.make('window', warm, off, (round(chance(seed+3, i, j)*.28, 1), round(.3+chance(seed+9, i, j)*.6, 1)))

    def windows(self, p, x, y, w, h, seed, share, on, off):
        u = self.unit
        step, size = 8*u, 4*u
        n = max(1, int((w-4)//step))
        left = int((w-(n*step-size))/2)
        for j in range(int(h//step)):
            for i in range(n):
                p.rect(x+left+i*step, round((y+j*step+2*u)/4)*4, size, size+(u if u > 1 else 0), self.lit(on, off, seed, i, j, share))

    def draw_far(self, p, item, x, base):
        w, h, k, m = item['w'], item['h'], self.k, self.m
        c = m.mix(m.scale(m.role('far'), item['tone']), m.role('s3'), .1)
        y, kind = base-h, item['kind']
        p.rect(x, y, w, h, c)
        if kind == 0:
            p.poly([(x, y), (x+w/2, y-12*k), (x+w, y)], c)
        elif kind == 1:
            p.rect(x+4, y-8, max(4, w-8), 8, c)
        elif kind == 2:
            p.rect(x+w/2-1, y-14*k, 2, 14*k, c)
        elif kind == 3:
            p.ellipse(x+w/2, y, w/2, w/2.4, c)
        on = m.mix(c, self.gold, .6)
        for j in range(int(h//8)-1):
            for i in range(int(w//8)-1):
                if chance(item['seed'], i, j) < .26:
                    p.rect(x+4+i*8, y+4+j*8, 4, 4, m.make('window', on, c, (round(chance(i, j, 3)*.3, 1), round(.4+chance(i, j, 4)*.6, 1))))

    def draw_mid(self, p, item, x, base):
        w, h, k, m, kind = item['w'], item['h'], self.k, self.m, item['kind']
        c = m.scale(m.role('mid'), item['tone'])
        y = base-h
        if kind == 0:
            p.rect(x+4, y-8, w-8, 8, c)
            p.rect(x+8, y-16, max(4, w-16), 8, c)
            p.rect(x+w/2-1, y-16-14*k, 2, 14*k, c)
        elif kind == 1:
            p.poly([(x, y), (x, y-14*k), (x+w, y)], c)
        elif kind == 2:
            p.ellipse(x+w/2, y, w/2, w/2.6, c)
        elif kind == 3:
            p.poly([(x, y), (x+w/2, y-24*k), (x+w, y)], c)
        elif kind == 4:
            for i in range(3):
                p.poly([(x+i*w/3, y), (x+i*w/3, y-8*k), (x+(i+1)*w/3, y)], c)
        p.rect(x, y, w, h, c)
        p.rect(x+w-4, y, 4, h, m.scale(c, .8))
        self.windows(p, x, y+4, w-2, h-4, item['seed'], .42, m.mix(c, self.gold, .8), m.scale(c, .8))

    def draw_house(self, p, item, x, base):
        m, k, w, h, kind, seed = self.m, self.k, item['w'], item['h'], item['kind'], item['seed']
        c = self.paint(item['tint'], .62)
        high, low, y = m.mix(c, self.cream, .13), m.scale(c, .74), base-h
        s4, s8 = self.s4, self.s8
        if kind == 0:
            p.poly([(x-2, y), (x+w/2, y-s8(13)), (x+w+2, y)], low)
            p.rect(x+w*.7, y-s8(12), s4(4), s8(10), low)
        elif kind == 1:
            p.rect(x+4, y-8, w-8, 8, c)
            p.rect(x+8, y-16, w-16, 8, low)
        elif kind == 2:
            tx, t = x+w*.55, s4(13)
            for q in (2, t-4):
                p.rect(tx+q, y-5*k, 2, 5*k, low)
            p.rect(tx, y-16*k, t, 11*k, m.mix(low, m.color(TINTS[1]), .3))
            p.poly([(tx-2, y-16*k), (tx+t/2, y-22*k), (tx+t+2, y-16*k)], low)
        elif kind == 3:
            green = m.mix(m.color(0x2F7A4C), self.near, .45)
            for i in range(3):
                p.ellipse(x+w*(.2+i*.3), y, 6*k, 7*k, green)
        elif kind == 4:
            p.rect(x+w/2-1, y-20*k, 2, 20*k, low)
            p.rect(x+w/2-2, y-20*k-3, 4, 4, m.make('bulb', self.coral, low, seed))
        else:
            p.ellipse(x+w/2, y, w/2, s8(12), c)
        p.rect(x, y, w, h, c)
        p.rect(x, y, 2, h, high)
        p.rect(x+w-4, y, 4, h, low)
        p.rect(x, y, w, 2, high)
        ground = s8(15) if item['shop'] else 8
        self.windows(p, x, y+4, w-4, h-ground-4, seed, .55, self.gold, m.scale(c, .6))
        if item['shop']:
            sy = base-ground
            glass = m.mix(self.gold, self.coral, round(chance(seed)*.45, 1))
            p.rect(x+4, sy+4, w-12, ground-4, glass)
            p.rect(x+4+(w-12)*.62, sy+4, s4(5), ground-4, low)
            stripe = self.coral if chance(seed, 2) < .5 else m.color(0x2FAE9C)
            for i in range(-(-w//8)):
                p.rect(x+i*8, sy, min(4, w-i*8), 6, stripe)
                p.rect(x+i*8+4, sy, max(0, min(4, w-i*8-4)), 6, self.cream)

    def draw_terminal(self, p, item, x, base):
        m, k, w, h, cream = self.m, self.k, item['w'], self.s8(34), self.cream
        c = self.paint(0, .8)
        low, y = m.scale(c, .7), base-h
        p.rect(x, y, w, h, c)
        p.rect(x-4, y-4, w+8, 4, m.mix(c, cream, .35))
        p.rect(x, base-4, w, 4, low)
        wide = self.s8(18)
        n = int((w-8)//wide)
        left = round((w-n*wide)/2)
        for i in range(n):
            ax, aw = x+left+i*wide+4, wide-8
            r = aw/2
            ay = y+8+r
            p.ellipse(ax+r, ay, r, r, self.gold)
            for j in range(4):
                top = ay+(base-4-ay)*j/4
                p.rect(ax, top, aw, base-4-top, m.mix(self.gold, m.color(0xF0955A), j/3))
            if chance(i, 3) < .6:
                px = ax+r+(chance(i, 5)-.5)*r
                p.rect(px-1.5*k, base-4-9*k, 3*k, 9*k, low)
                p.ellipse(px, base-4-10.5*k, 1.8*k, 2*k, low)
        f = self.letter
        tw = text_width('VESPER QUAY')*f
        sx, sy = x+round((w-tw)/8)*4, y-4-f*5-self.s8(9)
        for i in range(9):
            p.rect(sx+round(tw*i/32)*4, sy+f*5, 2, y-sy-f*5, low)
        p.rect(sx-2*f, sy-f, tw+4*f, 7*f, m.mix(m.scale(self.near, .55), m.color(0x140D1A), .5))
        p.rect(sx-2*f, sy-f, tw+4*f, 2, self.coral)
        p.rect(sx-2*f, sy+6*f-2, tw+4*f, 2, self.coral)
        ink = m.color(0xFFC48F)
        for a, b, _ in lettering('VESPER QUAY'):
            p.rect(sx+a*f, sy+b*f, f, f, m.make('sweep', ink, a+b))

    def draw_lighthouse(self, p, item, x, base):
        m, k = self.m, self.k
        cx, h = x+item['w']/2, 92*k
        top = base-h
        red, white = m.mix(m.color(0xD8503F), self.near, .25), m.mix(m.color(0xF4EAD6), self.near, .28)
        p.rect(x, base-self.s8(10), item['w'], self.s8(10), self.paint(4, .6))
        p.rect(x+4, base-self.s8(10)+4, 4, 4, self.gold)
        for y in range(int(top+14*k), base-self.s8(6)):
            f = (y-top-14*k)/(h-14*k)
            half, band = (6.5+4.5*f)*k, white if int(f*6) & 1 else red
            p.span(y, cx-half, cx+half, band)
            p.span(y, cx+half*.35, cx+half, m.scale(band, .72))
        p.rect(cx-9*k, top+12*k, 18*k, max(2, 2*k), m.scale(red, .5))
        p.rect(cx-5*k, top+3*k, 10*k, 9*k, self.cream)
        p.poly([(cx-7*k, top+3*k), (cx, top-6*k), (cx+7*k, top+3*k)], m.scale(red, .7))

    def draw_ferris(self, p, item, x, base, turn):
        """Twelve cabins in four colors: a third of a turn brings the same picture round again."""
        m, k = self.m, self.k
        r, cx, cy = 35*k, x+item['w']/2, base-44*k
        c = m.mix(self.near, self.cream, .42)
        for s in (-1, 1):
            p.poly([(cx-k, cy), (cx+k, cy), (cx+s*17*k+2*k, base), (cx+s*17*k-2*k, base)], c)
        a, thick = turn*tau/3/TURNS, max(1, round(k*.8))
        for i in range(12):
            b = a+i/12*tau
            p.line(cx, cy, cx+cos(b)*r, cy+sin(b)*r, c, thick)
        rim, dot = m.mix(c, self.cream, .25), max(2, 1.6*k)
        for q in (1, .56):
            n = round(r*q*3)
            for i in range(n):
                b = i/n*tau
                p.rect(cx+cos(b)*r*q-dot/2, cy+sin(b)*r*q-dot/2, dot, dot, rim)
        cabins = [m.color(q) for q in (CORAL, GOLD, MINT, 0x7FC8FF)]
        for i in range(12):
            b = a+i/12*tau
            gx, gy = cx+cos(b)*r, cy+sin(b)*r
            p.rect(gx-3*k, gy, 6*k, 5*k, cabins[i % 4])
            p.rect(gx-3*k, gy, 6*k, max(1, k), self.cream)
        p.ellipse(cx, cy, 4*k, 4*k, self.gold)
        s8 = self.s8(8)
        p.rect(x+4, base-s8, item['w']-8, s8, self.paint(1, .7))
        for i in range(int((item['w']-12)//8)+1):
            p.rect(x+6+i*8, base-s8, 4, 4, m.make('bulb', self.gold, self.coral, i))

    def draw_teapot(self, p, item, x, base):
        """The Teapot Hotel."""
        m, k = self.m, self.k
        cx, cy, rx, ry = x+item['w']*.47, base-27*k, 26*k, 25*k
        c = self.paint(1, 1.05)
        high, low = m.mix(c, self.cream, .22), m.scale(c, .72)
        for i in range(26):
            b = -1.9+i/25*3.8
            p.ellipse(cx-rx*.9-cos(b)*12*k, cy-2*k+sin(b)*13*k, 2.7*k, 2.7*k, low)
        p.poly([(cx+rx*.75, cy+9*k), (cx+rx+12*k, cy-17*k), (cx+rx+18*k, cy-17*k), (cx+rx*.8, cy-4*k)], c)
        p.rect(cx+rx+10*k, cy-19*k, 10*k, 3*k, high)
        p.ellipse(cx, cy, rx, ry, c)
        p.ellipse(cx-rx*.34, cy-ry*.36, rx*.46, ry*.42, m.mix(c, high, .55))
        p.rect(cx-rx*.72, base-5*k, rx*1.44, 5*k, low)
        p.ellipse(cx, cy-ry+2*k, 15*k, 6*k, low)
        p.ellipse(cx, cy-ry-5*k, 4*k, 4*k, self.gold)
        size = 4*self.unit
        for j in range(-2, 2):
            for i in range(-2, 2):
                a, b = round(cx/4)*4+i*2*size+size/2, round(cy/8)*8+j*2*size
                if ((a+size/2-cx)/rx)**2+((b+size/2-cy)/ry)**2 < .68:
                    p.rect(a, b, size, size, self.lit(self.gold, m.scale(c, .55), item['seed'], i, j, .72))
        p.rect(cx-4*k, base-self.s8(11), 8*k, self.s8(11), self.cream)

    def draw_clock(self, p, item, x, base, minute):
        """The tower keeps local time."""
        m, k = self.m, self.k
        cx, w, h = x+item['w']/2, self.s4(22), self.s8(80)
        left, y, c = round((cx-w/2)/2)*2, base-h, self.paint(4, .72)
        low = m.scale(c, .72)
        p.rect(left, y, w, h, c)
        p.rect(left, y, 2, h, m.mix(c, self.cream, .2))
        p.rect(left+w-4, y, 4, h, low)
        p.poly([(left-3*k, y), (cx, y-24*k), (left+w+3*k, y)], m.mix(self.near, m.color(0x2F8F86), .6))
        p.rect(cx-1, y-30*k, 2, 8*k, self.gold)
        r = min(w*.44, 10*k)
        cy, hand = y+r+4*k, m.color(0x1F1F33)
        p.ellipse(cx, cy, r+1, r+1, low)
        p.ellipse(cx, cy, r-.5, r-.5, self.cream)
        for turn, reach, thick in ((minute % 60/60, .8, max(1, k)), (minute/720, .5, max(2, 1.8*k))):
            p.line(cx, cy, cx+sin(turn*tau)*r*reach, cy-cos(turn*tau)*r*reach, hand, thick)
        self.windows(p, left, cy+r+6*k, w-2, base-cy-r-8*k, item['seed'], .5, self.gold, m.scale(c, .55))

    def draw_observatory(self, p, item, x, base):
        m, k = self.m, self.k
        cx, w, h = x+item['w']/2, item['w']-8, self.s8(28)
        y, c, r = base-h, self.paint(5, .8), w*.42
        low, dome = m.scale(c, .7), m.mix(self.near, m.color(0xDFE7EA), .58)
        p.rect(x+4, y, w, h, c)
        p.rect(x+4, y, w, 3, m.mix(c, self.cream, .35))
        self.windows(p, x+4, y+4, w, h-4, item['seed'], .5, self.gold, m.scale(c, .55))
        dx, dy = cos(-1.05), sin(-1.05)
        p.poly([(cx+dx*l-dy*q*k, y+dy*l+dx*q*k) for l, q in ((r*.5, -3), (r+13*k, -3.4), (r+13*k, 3.4), (r*.5, 3))], low)
        for j in range(int(r)):
            half = math.sqrt(r*r-j*j)
            p.span(int(y)-j, cx-half, cx+half, dome)
            p.span(int(y)-j, cx+half*.3, cx+half, m.scale(dome, .78))
            if .2*r < j < .97*r:
                p.span(int(y+dy*j), cx+dx*j-2.6*k, cx+dx*j+2.6*k, m.color(0x1A2942))
        p.rect(cx-r-2*k, y-3*k, r*2+4*k, 3*k, low)

    def draw_greenhouse(self, p, item, x, base):
        m, k, w = self.m, self.k, item['w']
        cx, y, big = x+w/2, base-self.s8(18), w*.29
        pale, deep, frame = m.color(0xC8FFD0), m.color(0x2F9A6A), m.mix(self.near, self.cream, .55)

        def dome(dx, r, yy):
            for j in range(int(r)):
                half = math.sqrt(r*r-j*j)
                p.span(int(yy)-j, cx+dx-half, cx+dx+half, m.mix(pale, deep, .25+.7*int(j/r*8)/8))
        dome(-w*.32, w*.165, base-6*k)
        dome(w*.32, w*.165, base-6*k)
        p.rect(cx-w*.485, base-6*k, w*.97, 6*k, m.mix(pale, deep, .3))
        for j in range(4):
            top = y+(base-y)*j/4
            p.rect(cx-big, top, big*2, base-top, m.mix(m.mix(pale, deep, .25), pale, j/3))
        dome(0, big, y)
        leaf = m.color(0x125238)
        for px, tall in ((-.6, 22), (-.15, 34), (.32, 27), (.7, 18), (-1.05, 12), (1.12, 13)):
            a, b = cx+px*big, base-tall*k
            p.rect(a-k*.7, b, max(1, 1.5*k), tall*k, leaf)
            for q in range(6):
                turn = -.3-q/5*2.55
                p.line(a, b, a+cos(turn)*9*k, b+sin(turn)*6*k+3*k, leaf, max(2, 2*k))
        for q in (-.62, 0, .62):
            for j in range(int(big)):
                a = cx+q*math.sqrt(big*big-j*j)
                p.span(int(y)-j, a, a+max(1, .8*k), frame)
        p.rect(cx-big, y-1, big*2, 2, frame)
        p.rect(cx-2*k, y-big-7*k, 4*k, 8*k, frame)
        p.rect(x, base-4*k, w, 4*k, m.scale(frame, .6))

    def draw_books(self, p, item, x, base):
        """The library is a stack of books."""
        m, k, y, size = self.m, self.k, base, 4*self.unit
        for i, tint in enumerate((0xB5483C, 0x2F8A86, 0xD99A3C, 0x31598F, 0x8B4A5E)):
            h = self.s8(12) if i == 4 else max(16, self.s8(17))
            a, w = x+int((0, 4, -2, 5, 1)[i]*k), item['w']-(0, 4, 2, 8, 12)[i]*k
            y -= h
            c = m.make('paint', tint, .8)
            p.rect(a, y, w, h-1, c)
            p.rect(a, y, w, 2, m.mix(c, self.cream, .25))
            p.rect(a+w-5*k, y+2, 5*k, h-4, m.mix(self.near, self.cream, .7))
            p.rect(a+5*k, y, 2*k, h-1, m.mix(c, self.gold, .7))
            for q in range(int((w-20*k)/(2*size))):
                p.rect(a+11*k+q*2*size, y+h//8*4, size, size, self.lit(self.gold, m.scale(c, .55), item['seed']+i, q, 1, .7))
        p.rect(x+item['w']/2-4*k, base-self.s8(12), 8*k, self.s8(12), self.cream)

    def draw_cat(self, p, item, x, base, look):
        """The Night Cat building. look is 0 for a blink, 1–3 for where it looks."""
        m, k, h = self.m, self.k, self.s8(64)
        w, y = self.s4(48), base-h
        c, cx = self.paint(2, .55), x+w/2
        low, rose = m.scale(c, .72), m.mix(c, self.coral, .6)
        for a, b, d, e in ((0, .05, .38, .1), (1, .95, .62, .9)):
            p.poly([(x+w*a, y+2), (x+w*b, y-15*k), (x+w*d, y+2)], c)
            p.poly([(x+w*(a+(.08 if not a else -.08)), y+2), (x+w*e, y-8*k), (x+w*(d+(-.11 if not a else .11)), y+2)], rose)
        p.rect(x, y, w, h, c)
        p.rect(x, y, 2, h, m.mix(c, self.cream, .12))
        p.rect(x+w-4, y, 4, h, low)
        for s in (-1, 1):
            ex, ey = cx+s*w*.23, y+13*k
            p.ellipse(ex, ey, 7*k, 7*k if look else max(1.2, k), m.color(0xE4FF8C))
            if look:
                p.ellipse(ex+(look-2)*2.4*k, ey, 2*k, 5.5*k, m.color(0x0D141F))
            for q in (0, 1):
                p.line(cx+s*7*k, y+(24+q*3)*k, cx+s*19*k, y+(22+q*6)*k, m.mix(c, self.cream, .55), max(1, round(k*.7)))
        p.poly([(cx-3*k, y+21*k), (cx+3*k, y+21*k), (cx, y+25*k)], self.coral)
        self.windows(p, x, y+self.s8(33), w-4, h-self.s8(33)-self.s8(8), item['seed'], .6, self.gold, m.scale(c, .55))
        p.rect(cx-5*k, base-self.s8(8), 10*k, self.s8(8), self.cream)
        for i in range(22):
            f = i/21
            p.ellipse(x+w+(sin(f*3.6)*7+(look-2)*f)*k, base-4*k-f*34*k, 2.2*k, 2.2*k, low)

    def draw_windmill(self, p, item, x, base, turn):
        m, k = self.m, self.k
        cx, top, c = x+item['w']/2, base-58*k, m.mix(self.near, self.cream, .52)
        low, door = m.scale(c, .75), self.paint(1, .9)
        p.poly([(cx-9*k, top), (cx+9*k, top), (cx+15*k, base), (cx-15*k, base)], c)
        p.poly([(cx+3*k, top), (cx+9*k, top), (cx+15*k, base), (cx+5*k, base)], low)
        p.ellipse(cx, top, 10*k, 9*k, self.paint(1, 1))
        for q in (20, 36):
            p.rect(cx-3*k, top+q*k, 5*k, 6*k, self.gold)
        p.rect(cx-4*k, base-11*k, 8*k, 11*k, door)
        sail = m.mix(c, self.cream, .72)
        for i in range(4):
            b = (turn/16+i)*tau/4
            dx, dy, a, n, wide = cos(b), sin(b), 6*k, 31*k, 7.5*k
            p.poly([(cx+dx*a, top+dy*a), (cx+dx*n, top+dy*n), (cx+dx*n-dy*wide, top+dy*n+dx*wide), (cx+dx*a-dy*wide, top+dy*a+dx*wide)], sail)
            p.line(cx, top, cx+dx*n, top+dy*n, low, max(1, 1.4*k))
        p.ellipse(cx, top, 2.6*k, 2.6*k, self.coral)

    def draw_whale(self, p, phase, beat):
        """The evening airship."""
        m, k = self.m, self.k
        x, y, w = phase+34*k, 24*k, (-1, -.4, .4, 1)[beat]
        c = m.mix(m.role('far'), m.color(0x4F93A8), .6)
        belly, low, high = m.mix(c, self.cream, .55), m.scale(c, .8), m.mix(c, self.cream, .22)

        def at(points):
            return [(x+a*k, y+q*k) for a, q in points]
        p.poly(at(((46, -2), (60, -5+w*3), (72, -12+w*6), (68, -3+w*5), (73, 5+w*6), (60, 1+w*3), (46, 5))), low)
        for a in range(int(-30*k), int(54*k)):
            f = (a/k+30)/84
            up = 13*math.sqrt(max(0, 1-((f-.32)/(.32 if f < .32 else .7))**2))*k
            down = up*.86
            for lo, hi, tone in ((-up, down*(.28+.4*f), c), (down*(.28+.4*f), down, belly), (-up, -up+2*k, high)):
                p.rect(x+a, y+lo, 1, hi-lo, tone)
        p.poly(at(((-2, 5), (9, 5), (17, 15+w*1.5), (8, 13))), low)
        p.ellipse(x-19*k, y-k, 1.7*k, 1.9*k, m.color(0x0A121F))
        p.rect(x+k, y+15*k, 22*k, 7*k, self.paint(1, 1))
        for q in (0, 7, 14):
            p.rect(x+(3+q)*k, y+17*k, 4*k, 3*k, self.gold)
        for q in (3, 20):
            p.rect(x+q*k, y+10*k, 1, 5*k, low)

    def draw_tram(self, p, phase):
        m, k, car, h = self.m, self.k, self.s8(30), self.s8(13)
        c = m.mix(self.near, self.coral, .72)
        glass = m.color(0xFFF0B8)
        for i in range(4):
            x = phase+i*car
            p.rect(x+(0 if i else 3), 0, car-2-(4 if i == 3 else 0), h, c)
            p.rect(x, 3, car-2, h-3, c)
            p.rect(x, h-4, car-2, 2, self.cream)
            for j in range(car//(8*self.unit)):
                p.rect(x+4+j*8*self.unit, 4, 8*self.unit-3, max(4, h-10), glass)

    def draw_boat(self, p, phase, s, tint, sail):
        m = self.m
        x, y, c = phase+16*s, 36*s if sail else 18*s, m.mix(self.near, m.color(tint), .75)

        def at(points):
            return [(x+a*s, y+b*s) for a, b in points]
        if sail:
            p.poly(at(((0, -4), (0, -34), (14, -6))), m.mix(self.near, self.cream, .8))
            p.poly(at(((-2, -5), (-2, -28), (-12, -6))), m.mix(self.near, self.coral, .8))
            p.rect(x-1.5*s, y-35*s, max(1, 1.3*s), 32*s, m.scale(self.near, .8))
        else:
            p.rect(x-7*s, y-11*s, 13*s, 9*s, m.mix(self.near, self.cream, .72))
            for q in (-5, .5):
                p.rect(x+q*s, y-9*s, 3.5*s, 4*s, self.gold)
            p.rect(x-3*s, y-17*s, 4*s, 6*s, self.coral)
        p.poly(at(((-15, 0), (-9, -2), (16, -3), (12, 5), (-10, 5))), c)
        p.poly(at(((-13, 0), (15, -2.6), (15, -1.4), (-12, 1.4))), self.cream)
        p.rect(x-15*s, y-6*s, 2*s, 2.5*s, self.cream)

    def draw_tree(self, p, phase):
        m, k = self.m, self.k
        x, y = phase+8*k, 24*k
        leaf = m.mix(m.color(0x2C7A58), self.near, .5)
        p.rect(x-k, y-9*k, 2*k, 9*k, m.scale(leaf, .5))
        p.ellipse(x, y-14*k, 7*k, 7.5*k, leaf)
        p.ellipse(x-2*k, y-16*k, 4*k, 4*k, m.mix(leaf, self.cream, .16))

    # --- Frames ------------------------------------------------------------------------------

    def sprite(self, key, x, w, h, draw):
        # Everything moves by half cells: an edge there is one clean glyph, and a building is drawn twice, not four times.
        key = *key, x & 2
        if key not in self.sprites:
            if len(self.sprites) > 900:
                self.sprites.clear()
            p = Plate((int(w)//4+2)*4, -(-int(h)//8)*8)
            draw(p, x & 2)
            self.sprites[key] = Sprite(encode(p, lambda c: luma(self.m.tone[c])))
        sprite = self.sprites[key]
        if len(self.colors) < len(self.m.recipes):
            self.solve()
        return sprite.under(self.colors, self.version)

    def solve(self):
        self.colors = self.m.table(self.hour, self.t)

    def building(self, c, item, x, variant=()):
        """Buildings stand on the quay, so a sprite's last row is the ground."""
        margin = round(24*self.k) if item['type'] in ('cat', 'windmill') else 8
        tall = self.base//8*8
        high = {'far': item.get('h', 0)+32*self.k, 'mid': item.get('h', 0)+34*self.k+16, 'house': item.get('h', 0)+24*self.k+16}
        h = min(tall, -(-int(high.get(item['type'], 118*self.k))//8)*8)
        left = x-margin
        sprite = self.sprite((item['type'], item['seed'], *variant), left, item['w']+2*margin, h,
                             lambda p, phase: getattr(self, 'draw_'+item['type'])(p, item, phase+margin, h, *variant))
        c.stamp(sprite, left >> 2, (tall-h)//8)

    def heavens(self, p):
        """The sky for this hour: bands of color, the sun or the moon and drifting cloud."""
        hour, k, W, base, sky = self.hour, self.k, self.W, self.base, self.sky
        for y in range(self.water//8):
            halves = []
            for j in (0, 1):
                f = clamp((y*8+j*4)/base)
                halves.append(mix(hour['s0'], hour['s1'], f/.27) if f < .27 else mix(hour['s1'], hour['s2'], (f-.27)/.31)
                              if f < .58 else mix(hour['s2'], hour['s3'], clamp((f-.58)/.26)))
            sky.rows[y][:] = ['▀']*self.w
            sky.ink[y][:], sky.paper[y][:] = [halves[0]]*self.w, [halves[1]]*self.w
        late = p+1 if p < .5 else p
        if .7 < late < 1.18:
            q = (late-.7)/.48
            x, y, r = (.1+.74*q)*W, base-sin(q*math.pi)*.56*self.H+12*k, 19*k
            c = mix(0xFFF0C0, 0xFF8A62, smooth(.5, .95, q)*.8)
            sky.shine(x, y, r*4.6, r*4.6, mix(c, CORAL, .3), .34, 3)
            disc = Plate((int(2*r)//4+2)*4, (int(2*r)//8+2)*8)
            left, top = int(x-r)//4*4, int(y-r)//8*8
            disc.ellipse(x-left, y-top, r, r, c)
            for i in range(4):
                disc.wash(0, y-top+r*(.18+i*.22), disc.w, max(1, (.8+i*.7)*k), hour['s2'], .75)
            sky.stamp(Sprite(encode(disc)), left//4, top//8)
        if .08 < p < .76:
            q = (p-.08)/.68
            x, y, r = (.12+.76*q)*W, base-sin(q*math.pi)*.62*self.H+10*k, 13*k
            sky.shine(x, y, r*5, r*5, 0x5FB0A8, .3, 3)
            disc = Plate((int(2*r)//4+2)*4, (int(2*r)//8+2)*8)
            left, top = int(x-r)//4*4, int(y-r)//8*8
            disc.ellipse(x-left, y-top, r, r, mix(hour['s1'], 0xFFFFFF, .12))
            for yy in range(disc.h):
                for xx in range(disc.w):
                    if disc.px[yy][xx] != HOLE and math.hypot(xx+left-x-r*.52, yy+top-y+r*.22) > r*.92:
                        disc.px[yy][xx] = 0xFFEEC2
            sky.stamp(Sprite(encode(disc)), left//4, top//8)
        for i in range(7):
            w = (46+i*13 % 40)*k
            x, y = W+w-(self.t*(1.1+i*.22)*k+i*97*k) % (W+2*w), self.H*(.1+i*.37 % .42)
            for dx, dy, s in ((0, 0, 1), (-.24, -4, .5), (.16, -4, .42), (.1, 4, .7)):
                a, b = int((x+dx*w-w*s/2)/4), int((x+dx*w+w*s/2)/4)
                j = round((y+dy)/4)
                if 0 <= j < base//4:
                    part = sky.paper[j//2] if j & 1 else sky.ink[j//2]
                    for q in range(max(0, a), min(self.w, b)):
                        if sky.rows[j//2][q] == '▀':
                            part[q] = mix(part[q], hour['cloud'], .2)

    def ridge(self, c, t):
        k, hill = self.k, self.hour['hill']
        off = int(t*2.2*k/4)
        for x in range(self.w):
            u = (x+off)*4/k
            y = self.base-(30+17*sin(u*.013)+9*sin(u*.037+1)+3*sin(u*.11))*k
            row = int(y//8)
            level = int((8-y % 8))
            if 0 <= row < self.base//8:
                c.paper[row][x], c.rows[row][x], c.ink[row][x] = c.mean(x, row), ' ▁▂▃▄▅▆▇█'[level], hill
            for yy in range(row+1, self.base//8):
                c.rows[yy][x], c.ink[yy][x], c.paper[yy][x] = ' ', hill, hill

    def draw(self, t):
        c, k, W, base = self.canvas, self.k, self.W, self.base
        self.t = t
        p = t/CYCLE % 1
        # The hour moves the whole picture a shade at a time. Blinking bulbs need the table more often.
        version = int(t*3)
        if version != self.version:
            fresh = self.version is None or version//3 != self.version//3 or version < self.version
            self.version, self.hour = version, hour(p)
            if fresh:
                self.heavens(p)
            self.solve()
            # Stars twinkle slowly, so the sky with its stars is made with the table, not with every frame.
            night = self.night
            night.load(self.sky, 0, self.water//8)
            if self.hour['stars'] > .12:
                for x, y, b, phase, speed in self.stars:
                    night.dot(x, y, 0xFFF8D8, b*self.hour['stars']*(.62+.38*sin(t*speed+phase)))
        now, glow = self.hour, self.hour['glow']
        c.load(self.night, 0, self.water//8)
        self.ridge(c, t)
        fade = clamp(now['stars']*1.4-.4)
        for x, y, v, s in self.lanterns:
            y = base*(1-(y+t*.011*v) % 1*1.05)
            x = (x*W-t*2.4*k*v+sin(t*.5+s)*6*k) % W
            f = smooth(.95, .75, y/base)*smooth(0, .12, y/base)*fade
            if f > .05:
                c.shine(x, y, 10*k, 10*k, 0xFF8A3C, .55*f)
                c.shine(x, y, 4*k+3, 4*k+4, 0xFFC46A, 1.4*f, 1)
        span = W+190*k
        x, y = W+60*k-(t*7.5*k+W*.52) % span, self.H*.2+round(sin(t*.5)*.9)*8
        if x > -120*k:
            beat, left, top = int((sin(t*1.1)+1)*1.99), int(x-34*k), round((y-24*k)/8)
            c.stamp(self.sprite(('whale', beat), left, 112*k, 48*k, lambda q, phase: self.draw_whale(q, phase, beat)), left >> 2, top)
            c.shine(x+12*k, y+19*k, 22*k, 11*k, GOLD, .3*glow)
        for item, x in self.visible(self.back, int(t*4*k), 20*k):
            self.building(c, item, x)
        for item, x in self.visible(self.middle, int(t*7.5*k), 20*k):
            self.building(c, item, x)
        self.tram(c, t)
        no = int(t*14*k-46*k)
        landmarks = []
        for item, x in self.visible(self.front, no, 190*k):
            if item['type'] == 'house':
                self.building(c, item, x)
                if item['shop']:
                    c.shine(x+item['w']/2, base-2, item['w']*.6, 9*k, GOLD, .22*glow)
            else:
                landmarks.append((item, x))
        for item, x in landmarks:
            self.landmark(c, item, x, t, glow)
        self.quay(c, no, glow)
        self.reflect(c, t)
        n = self.H-self.water
        for x, y, s, tint, sail in ((W+40*k-(t*11*k+W*.62) % (W+260*k), self.water+n*.42, k*.85, 0x2F8A86, True),
                                    (W+60*k-(t*25*k+W*.1) % (W+420*k), self.water+n*.8, k*1.15, CORAL, False)):
            left, top = int(x-16*s), round((y-(36 if sail else 18)*s+sin(t*1.2+x*.01)*.8*s)/8)
            c.stamp(self.sprite(('boat', sail), left, 34*s, (44 if sail else 25)*s,
                                lambda q, phase: self.draw_boat(q, phase, s, tint, sail)), left >> 2, top)
            c.shine(x-14*s, y-5*s, 11*s, 9*s, GOLD, .7*glow)
            c.shine(x-14*s, y+9*s, 5*s, 13*s, GOLD, .4*glow)
        if now['stars'] < .75:
            self.birds(c, t)
        return c

    def birds(self, c, t):
        k, lead = self.k, self.W*1.1-(t*9*self.k) % (self.W*1.6)
        for i in range(7):
            x, y = int(lead+(i+1)//2*10*k) >> 2, int(self.H*.17+(-1 if i % 2 else 1)*((i+1)//2)*8) >> 3
            if 0 <= x < self.w and 0 < y < self.h and c.rows[y][x] in ' ▀':
                w = sin(t*7+i*1.3)
                c.put(x, y, 'v' if w > .25 else '^' if w < -.35 else '~', scale(self.hour['near'], .9))

    def tram(self, c, t):
        k, W = self.k, self.W
        y = self.base//8-round(58*k/8)
        rail = mix(mix(self.hour['near'], self.hour['mid'], .4), CREAM, .12)
        pier, gap, off = mix(self.hour['near'], self.hour['mid'], .4), round(62*k), int(t*11*k)
        wide = max(1, self.s4(4)//4)
        for x in range(-(off % gap), W+4*wide, gap):
            a = x >> 2
            for j in range(y, self.base//8):
                pad = 1 if j == y else 0
                for i in range(max(0, a-pad), min(self.w, a+wide+pad)):
                    c.rows[j][i], c.ink[j][i], c.paper[j][i] = ' ', pier, pier
        for i in range(self.w):
            c.paper[y][i] = c.paper[y][i] if c.rows[y][i] != '▀' else c.mean(i, y)
        c.rows[y][:] = ['▀']*self.w
        c.ink[y][:] = [rail]*self.w
        car = self.s8(30)
        long, h = 4*car, self.s8(13)
        x = round((t*46*k+W*.3) % (W*2.6+long)-long)
        if x < W:
            c.stamp(self.sprite(('tram',), x, long, h, self.draw_tram), x >> 2, y-h//8)
            c.shine(x+long, y*8-h*.4, 26*k, 9*k, CREAM, .6)
            c.shine(x+long/2, y*8, long*.6, 12*k, GOLD, .22*glow_of(self.hour))

    def landmark(self, c, item, x, t, glow):
        k, W, base, kind = self.k, self.W, self.base, item['type']
        cx = x+item['w']/2
        if kind == 'ferris':
            c.shine(cx, base-44*k, 47*k, 47*k, 0xFF9A6A, .16*glow)
            self.building(c, item, x, (int(t*.16/(tau/3)*TURNS) % TURNS,))
            for i in range(0, 12, 2):
                b = t*.16+i/12*tau
                c.shine(cx+cos(b)*35*k, base-44*k+sin(b)*35*k+2*k, 7*k, 7*k, (CORAL, GOLD, MINT, 0x7FC8FF)[i % 4], .3*glow)
        elif kind == 'windmill':
            self.building(c, item, x, (int(t*.55/(tau/4)*16) % 16,))
        elif kind == 'clock':
            now = time.localtime()
            self.building(c, item, x, (now.tm_hour % 12*60+now.tm_min,))
            c.shine(cx, base-self.s8(80)+14*k, 24*k, 24*k, CREAM, .22*glow)
        elif kind == 'cat':
            blink = (t+2) % 5.2
            self.building(c, item, x, (0 if blink < .18 or .34 < blink < .5 else 2+round(sin(t*.35)*1.2),))
            for s in (-1, 1):
                c.shine(x+self.s4(48)*(.5+s*.23), base-self.s8(64)+13*k, 13*k, 12*k, 0xC8FF70, .25*glow)
        else:
            if kind == 'greenhouse':
                c.shine(cx, base-22*k, item['w']*.75, 52*k, 0x5AFFB0, .24*glow)
            self.building(c, item, x)
        if kind == 'terminal':
            c.shine(cx, base-self.s8(34)-4-self.letter*2.5-self.s8(9), text_width('VESPER QUAY')*self.letter*.66, self.letter*9, CORAL, .16*glow)
        elif kind == 'lighthouse':
            self.beam(c, cx, base-84.5*k, t*.75, glow)
        elif kind == 'teapot':
            x, y = x+item['w']*.47+41*k, base-48*k
            tone = mix(self.hour['cloud'], CREAM, .4)
            for i in range(7):
                f = (t*.16+i/7) % 1
                c.shine(x+(sin(f*6+i)*5+f*13)*k, y-f*40*k, (5+9*f)*k, (5+8*f)*k, tone, .3*sin(min(1, f*1.1)*math.pi))
        elif kind == 'observatory' and self.hour['stars'] > .3:
            y, r = base-self.s8(28), (item['w']-8)*.42
            for i in range(14):
                f = i/14
                c.shine(cx+cos(-1.05)*(r+f*120*k), y+sin(-1.05)*(r+f*120*k), (5+5*f)*k, (8+5*f)*k, MINT, .13*(1-f)*self.hour['stars'])

    def beam(self, c, cx, y, turn, glow):
        k, ahead = self.k, cos(turn)
        long, way = 170*k*abs(ahead), 1 if ahead > 0 else -1
        for i in range(int(long)//4):
            f = i*4/long
            x = int(cx+way*i*4)//4
            if not 0 <= x < self.w:
                continue
            half, power = (4+15*f)*k, .42*(1-f)**1.3*min(1, abs(ahead)*1.6)*glow
            mid = y-f*6*k
            for j in range(max(0, int((mid-half)/8)), min(self.water//8, int((mid+half)/8)+1)):
                edge = 1-((j*8+4-mid)/half)**2
                if edge > 0:
                    a = power*edge
                    r, g, b = int(255*a), int(224*a), int(148*a)
                    for part in (c.ink[j], c.paper[j]):
                        q = rgb(part[x])
                        part[x] = min(255, q[0]+r) << 16 | min(255, q[1]+g) << 8 | min(255, q[2]+b)
        near = max(0, sin(turn))**6
        c.shine(cx, y, (14+26*near)*k, (12+22*near)*k, GOLD, .62*glow)

    def quay(self, c, no, glow):
        k, near, base = self.k, self.hour['near'], self.base
        stone = mix(near, 0x8D8478, .34)
        high, seam = mix(stone, CREAM, .3), scale(stone, .7)
        for j in range(base//8, self.water//8):
            first = j == base//8
            c.rows[j][:] = ['▔' if first else ' ']*self.w
            c.ink[j][:], c.paper[j][:] = [high if first else stone]*self.w, [stone]*self.w
        gap = round(56*k)
        for i in range(no//gap-1, (no+self.W)//gap+2):
            x = i*gap-no
            for j in range(base//8, self.water//8):
                if 0 <= (a := (x+gap//2) >> 2) < self.w:
                    c.rows[j][a], c.ink[j][a] = '│', seam
            if chance(i, 9) < .55:
                left = int(x+gap*.45-8*k)
                c.stamp(self.sprite(('tree',), left, 16*k, 24*k, self.draw_tree), left >> 2, base//8-(-(-int(24*k)//8)))
            a, top = x >> 2, round((base-22*k)/8)
            if 0 <= a < self.w:
                for j in range(top, base//8):
                    c.paper[j][a], c.rows[j][a], c.ink[j][a] = c.mean(a, j), '▎', scale(near, .7)
                c.paper[top-1][a], c.rows[top-1][a], c.ink[top-1][a] = c.mean(a, top-1), '▅', CREAM
            c.shine(x+1, base-23*k, 13*k, 12*k, GOLD, .42*glow)

    def reflect(self, c, t):
        """The water turns the finished street over, stretches it and pulls it apart in bands."""
        k, w, top = self.k, self.w, self.water//8
        if self.wet and 0 < t-self.wet[0] < .16:
            # Water is slow to answer. Every other frame shows the ripples of the one before.
            for part, kept in zip((c.rows, c.ink, c.paper), self.wet[1]):
                part[top:] = [row[:] for row in kept]
            return
        n, now = self.H-self.water, self.hour
        tint = mix(now['near'], now['s1'], .45)
        stretch = min(3.2, self.water*.62/max(1, n))
        halves = {}

        def half(j):
            j = max(0, min(2*top-1, j))
            if j not in halves:
                y = j >> 1
                g, a, b = c.rows[y], c.ink[y], c.paper[y]
                halves[j] = ([q if s == '▄' else p for s, q, p in zip(g, a, b)] if j & 1
                             else [p if s in ' ▄▁▂▃▎' else q for s, q, p in zip(g, a, b)])
            return halves[j]
        rows = []
        for d in range(2*(self.h-top)):
            f = d*4/n
            amp = (.5+5*f)*k/4
            shift = round(sin(d*3.6/k+t*1.7)*amp+sin(d*1.5/k-t*1.1)*amp*.7)
            m, band = 1-(.74-.32*f), .94+.1*sin(d*2.5/k-t*.9)
            line, seen = half(2*top-1-round(d*stretch)), {}
            out = []
            for q in line:
                s = seen.get(q)
                if s is None:
                    s = seen[q] = scale(mix(q, tint, m), band)
                out.append(s)
            if shift:
                out = out[-shift:]+out[:-shift] if abs(shift) < w else out
            rows.append(out)
        for i in range(int(self.W/(11*k))):
            d = int(chance(i, 4)*(len(rows)-1))+1
            long = max(1, int((4+chance(i, 6)*9)*k/4))
            x = int((chance(i, 5)*self.W*1.2-t*(16+12*d/len(rows))*k) % (self.W*1.2)/4)-long
            a = .5+.5*sin(t*1.3+i*1.9)
            if a > .35 and d < len(rows):
                for q in range(max(0, x), min(w, x+long)):
                    rows[d][q] = mix(rows[d][q], CREAM, .26*a)
        for j in range(self.h-top):
            c.rows[top+j][:] = ['▀']*w
            c.ink[top+j][:], c.paper[top+j][:] = rows[2*j], rows[2*j+1]
        self.wet = t, [[row[:] for row in part[top:]] for part in (c.rows, c.ink, c.paper)]


def glow_of(hour):
    return hour['glow']
