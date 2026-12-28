# SPDX-License-Identifier: GPL-2.0-or-later
"""Dusk over the pier: Tide Hall on its posts, the light on the point and the boats, for the tour."""
import math

from console_banner import colors
from console_pixels import Light, Plate, Sprite, chance, clamp, encode, gradient, mix, noise, scale

COLS, ROWS = 42, 7


class Harbor:
    def __init__(self, ramp, light):
        w, h = COLS*4, ROWS*8
        sky, far, near, dark, white, gold, cloud = colors(ramp, light)
        sea = self.sea = 37
        p = Plate(w, h)
        for y in range(0, h, 4):
            p.rect(0, y, w, 4, gradient(sky, clamp((y+2)/sea)))
        for i in range(5):
            x, y, n = chance(i, 3, 61)*w, 4+chance(i, 4, 61)*20, 18+34*chance(i, 5, 61)
            p.wash(round(x), round(y), round(n), 2, cloud, .5 if light else .3)
            p.wash(round(x+n*.2), round(y)+2, round(n*.5), 2, cloud, .4 if light else .2)
        for x in range(w):
            # The far side of the bay.
            top = sea-3-6*noise(x/24, 2, 63)*clamp((w*.75-x)/40+.4)
            for y in range(round(top), sea):
                p.set(x, y, mix(far, gradient(sky, 1), .35))
        for y in range(sea, h):
            depth = (y-sea)/(h-sea)
            for x in range(0, w, 2):
                c = mix(gradient(sky, 1-.7*depth), dark, .2 if light else .45)
                wave = noise(x/(6+9*depth), y*.9, 65)
                p.rect(x, y, 2, 1, mix(c, cloud, .25) if wave > .68 else mix(c, near, .4) if wave < .3 else c)
        self.back = encode(p)
        air = Light(COLS, ROWS)
        air.glow(w*.62, sea, 70, 44, gold, .1 if light else .2)
        self.back = self.back.lit(air)
        if not light:
            for i in range(26):
                self.back.dot(chance(i, 1, 66)*w, chance(i, 2, 66)**1.4*24, 0xE4EAFF, .4+.6*chance(i, 3, 66))
        p = Plate(w, h)
        wood, wall, roof = mix(dark, 0x4A3028, .5), mix(near, 0xE8D8C8, .55 if light else .3), mix(ramp[8], dark, .3 if light else .5)
        lamp = 0xFFB84A if light else 0xFFD27A
        # Tide Hall: a round roof between two wings, on a pier that runs in from the left.
        p.rect(0, sea-3, 104, 3, wood)
        for x in range(4, 104, 12):
            p.rect(x, sea, 2, 8+x//30, scale(wood, .8))
        p.rect(20, sea-17, 56, 14, wall)
        p.poly([(16, sea-16), (22, sea-22), (74, sea-22), (80, sea-16)], roof)
        for x in range(34, 63):
            for y in range(sea-33, sea-20):
                if ((x+.5-48.5)/14)**2+((y-sea+20)/13)**2 < 1:
                    p.set(x, y, mix(roof, 0xFFFFFF, .22) if x < 45 else roof)
        p.rect(48, sea-36, 1, 4, white)
        p.rect(49, sea-36, 5, 2, ramp[9])
        p.rect(34, sea-20, 29, 17, mix(wall, 0xFFFFFF, .12))
        self.windows = []
        for x in (24, 29, 66, 71):
            p.rect(x, sea-13, 3, 6, lamp)
            self.windows.append(x+1)
        for x in (37, 44, 51, 58):
            p.rect(x, sea-16, 3, 12, lamp)
            self.windows.append(x+1)
        self.lamps = []
        for x in range(84, 105, 9):
            p.rect(x, sea-10, 1, 8, wood)
            p.rect(x-1, sea-12, 3, 2, lamp)
            self.lamps.append(x)
        # The light on the point.
        p.poly([(118, sea+3), (127, sea-4), (152, sea-5), (164, sea+4)], mix(dark, near, .25))
        for y in range(sea-28, sea-4):
            half = 3+(y-sea+28)*.11
            p.span(y, 139-half, 139+half, 0xE9E4EE if (y-sea) // 5 % 2 else mix(ramp[10], 0xC0303A, .55))
            p.span(y, 139+half*.4, 139+half, 0xB9B2CC if (y-sea) // 5 % 2 else mix(ramp[10], 0x5A1420, .7))
        p.rect(135, sea-29, 9, 1, dark)
        p.rect(137, sea-33, 5, 4, 0xFFF0B8)
        p.poly([(135, sea-33), (139.5, sea-37), (144, sea-33)], roof)
        p.rect(149, sea-10, 9, 6, wall)
        p.poly([(147, sea-9), (153, sea-14), (160, sea-9)], roof)
        p.rect(152, sea-8, 2, 2, lamp)
        # Two boats coming home.
        for x, y, k in ((112, sea+6, 1), (12, sea+11, 1.25)):
            p.poly([(x, y-13*k), (x, y-2), (x+8*k, y-2)], white if light else mix(white, gold, .25))
            p.poly([(x-1, y-10*k), (x-1, y-2), (x-5*k, y-2)], mix(white, ramp[9], .35))
            p.poly([(x-7*k, y-1), (x+9*k, y-1), (x+6*k, y+2), (x-5*k, y+2)], mix(ramp[10], dark, .5))
        self.sprite = Sprite(encode(p))
        self.light = light
        self.still = None

    def draw(self, progress=1):
        """While progress runs to 1 the lamps come on from the shore outward and the beam turns once."""
        if progress >= 1 and self.still:
            return self.still
        c, sea = self.back.copy(), self.sea
        dim = .4 if self.light else 1
        swing = -math.pi*.86+1.1*(1-min(1, progress))
        for i in range(1, 22):
            c.shine(139+math.cos(swing)*i*5, sea-31+math.sin(swing)*i*2.2, 5+i*.7, 3+i*.4, 0xFFE6B0, .16*dim*(1-i/22))
        c.stamp(self.sprite, 0, 0)
        for x in self.windows+self.lamps:
            on = clamp(progress*2.6-x/80)
            c.shine(x, sea-11, 9, 11, 0xFF9A3C, .13*on*dim)
            c.shine(x, sea+6, 4, 9, 0xFF9A3C, .3*on*dim)
        c.shine(139, sea-31, 17, 11, 0xFFE2A0, .5*dim)
        c.shine(139, sea+9, 6, 9, 0xFFE2A0, .3*dim)
        if progress >= 1:
            self.still = c
        return c


_drawn = {}


def harbor(ramp, light):
    key = tuple(ramp), light
    if key not in _drawn:
        _drawn.clear()
        _drawn[key] = Harbor(ramp, light)
    return _drawn[key]
