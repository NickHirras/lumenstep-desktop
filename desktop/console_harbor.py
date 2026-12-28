# SPDX-License-Identifier: GPL-2.0-or-later
"""Dusk over the pier: Tide Hall on its posts, the light on the point and the boats, for the tour."""
import math

from console_banner import colors
from console_pixels import Light, Plate, Sprite, chance, clamp, encode, gradient, mix, noise, scale

COLS, ROWS = 42, 7


class Harbor:
    """A picture of 42 × 7 cells has room for four things. Each is drawn broad, and on the lines of the cells
    wherever it can be, so it stays whole: the hall with its row of lit windows, the sun going down, a sail
    and the light on the point."""
    def __init__(self, ramp, light):
        w, h = COLS*4, ROWS*8
        sky, far, near, dark, white, gold, cloud = colors(ramp, light)
        sea = self.sea = 40
        self.sun = 108
        p = Plate(w, h)
        for y in range(0, h, 4):
            p.rect(0, y, w, 4, gradient(sky, clamp((y+2)/sea)))
        for x, y, n in ((6, 8, 44), (70, 4, 36), (112, 16, 50), (30, 20, 30)):
            p.wash(x, y, n, 2, cloud, .5 if light else .3)
            p.wash(x+n//4, y+2, n//2, 2, cloud, .4 if light else .2)
        # The sun, half under the horizon, and the far side of the bay.
        for y in range(sea-12, sea):
            half = math.sqrt(144-(sea-y-.5)**2)
            p.span(y, self.sun-half, self.sun+half, mix(0xFFF6D8, gold, (y-sea+12)/12))
        haze = mix(far, gradient(sky, 1), .4)
        for x in range(w):
            top = sea-2-4*noise(x/30, 2, 63)*clamp(abs(x-self.sun)/30-.5)
            for y in range(round(top), sea):
                p.set(x, y, haze)
        for y in range(sea, h, 2):
            depth = (y-sea)/(h-sea)
            base = mix(gradient(sky, 1-.6*depth), dark, .25 if light else .5)
            for x in range(0, w, 4):
                wave = noise(x/(10+14*depth), y*.7, 65)
                p.rect(x, y, 4, 2, mix(base, cloud, .28) if wave > .66 else mix(base, near, .4) if wave < .3 else base)
        self.back = encode(p)
        air = Light(COLS, ROWS)
        air.glow(self.sun, sea, 64, 36, gold, .1 if light else .2)
        self.back = self.back.lit(air)
        if not light:
            for i in range(22):
                self.back.dot(chance(i, 1, 66)*w, chance(i, 2, 66)**1.5*20, 0xE4EAFF, .4+.6*chance(i, 3, 66))
        p = Plate(w, h)
        wood = mix(dark, 0x4A3028, .5)
        wall = mix(near, 0xE8D8C8, .6 if light else .22)
        roof = mix(ramp[8], dark, .25 if light else .45)
        lamp = 0xFFB84A if light else 0xFFD27A
        # Tide Hall on its pier: one long roof, a lantern in the middle and six tall windows.
        p.rect(0, sea-4, 68, 4, wood)
        for x in range(4, 68, 12):
            p.rect(x, sea, 4, 8, scale(wood, .7))
        p.rect(8, sea-16, 52, 12, wall)
        p.poly([(4, sea-16), (12, sea-24), (56, sea-24), (64, sea-16)], roof)
        p.rect(4, sea-17, 60, 1, mix(roof, 0xFFFFFF, .3))
        p.rect(28, sea-32, 12, 8, wall)
        p.poly([(24, sea-32), (34, sea-38), (44, sea-32)], roof)
        p.rect(32, sea-30, 4, 6, lamp)
        self.windows = list(range(12, 57, 8))
        for x in self.windows:
            p.rect(x, sea-14, 4, 10, lamp)
        # A sail coming home across the path of the sun.
        x, y = 82, sea+6
        p.poly([(x, y-24), (x, y-3), (x+13, y-3)], mix(white, ramp[2], .1) if light else white)
        p.poly([(x-2, y-18), (x-2, y-3), (x-9, y-3)], mix(white, ramp[9], .45))
        p.poly([(x-11, y-2), (x+15, y-2), (x+11, y+2), (x-8, y+2)], mix(ramp[10], dark, .5))
        # The light on the point: red and white bands, half a cell each.
        self.tower = 140
        p.poly([(116, sea+2), (124, sea-4), (160, sea-4), (168, sea+2)], mix(dark, near, .2))
        red, pale = mix(ramp[10], 0xC0303A, .6), 0xECE6F0
        for n, y in enumerate(range(sea-28, sea-4, 4)):
            band = pale if n & 1 else red
            p.rect(self.tower-4, y, 8, 4, band)
            p.rect(self.tower+2, y, 2, 4, mix(band, dark, .35))
        p.rect(self.tower-6, sea-29, 12, 1, dark)
        p.rect(self.tower-4, sea-36, 8, 7, 0xFFF0B8)
        p.poly([(self.tower-6, sea-36), (self.tower, sea-41), (self.tower+6, sea-36)], roof)
        p.rect(150, sea-12, 12, 8, wall)
        p.poly([(148, sea-12), (156, sea-17), (164, sea-12)], roof)
        p.rect(154, sea-10, 4, 4, lamp)
        self.sprite = Sprite(encode(p))
        self.light = light
        self.still = None

    def draw(self, progress=1):
        """While progress runs to 1 the windows light from the shore outward and the beam turns once."""
        if progress >= 1 and self.still:
            return self.still
        c, sea = self.back.copy(), self.sea
        dim = .4 if self.light else 1
        swing = -math.pi*.9+1.1*(1-min(1, progress))
        for i in range(1, 20):
            c.shine(self.tower+math.cos(swing)*i*5, sea-33+math.sin(swing)*i*2.2, 5+i*.8, 3+i*.4, 0xFFE6B0, .2*dim*(1-i/20))
        for i, y in enumerate(range(sea+2, ROWS*8, 4)):
            # The sun's path on the water.
            c.shine(self.sun+(chance(i, 6, 8)-.5)*8, y, 12+i*7, 4, 0xFFD9A0, .5*dim, 1)
        c.stamp(self.sprite, 0, 0)
        for x in self.windows+[156]:
            on = clamp(progress*2.6-x/80)
            c.shine(x+2, sea-9, 10, 12, 0xFF9A3C, .12*on*dim)
            c.shine(x+2, sea+7, 4, 9, 0xFF9A3C, .3*on*dim)
        c.shine(self.tower, sea-33, 18, 12, 0xFFE2A0, .5*dim)
        c.shine(self.tower, sea+9, 6, 9, 0xFFE2A0, .3*dim)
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
