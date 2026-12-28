# SPDX-License-Identifier: GPL-2.0-or-later
"""The lake behind the Lumen wordmark, at this hour of the day.

The sun crosses the sky from six to six and the moon has the rest of the night. The sky, peaks and
water are drawn once for each hour, size and palette. A new view only lifts the sun or moon from behind
the range and passes a glint over the letters and the water, then the picture is still until the next hour."""
import math
import time

from console_pixels import HOLE, Light, Plate, Sprite, chance, clamp, encode, gradient, mix, noise, pack, smooth

LOGO = (
    '    ▄      ██',
    '   ▄█▄     ██  ▄▄   ▄▄  ▄▄▄▄▄▄▄▄▄   ▄▄▄▄▄   ▄▄▄▄▄▄',
    ' ▄█████▄   ██  ██   ██  ██  ██  ██ ██▄▄▄██  ██   ██',
    '   ▀█▀     ██  ██   ██  ██  ██  ██ ██       ██   ██',
    '    ▀      ▀█▄  ▀███▀   ██  ██  ██  ▀████▀  ██   ██',
)
LOGO_WIDTH = max(map(len, LOGO))     # on a terminal without the colors for the picture


def _night(high, cool, warm, light):
    if light:
        sky = ((0, mix(0x9DAADC, high, .12)), (.6, mix(0xC2CCEC, cool, .1)), (1, mix(0xE0E4F6, warm, .06)))
        return sky, mix(0x8E98C2, high, .15), mix(0x66719F, high, .12), 0x2C3558, 0xF6F8FF, 0xFFFFFF, 0xE8ECFA
    sky = ((0, mix(0x03050F, high, .05)), (.4, mix(0x080D24, high, .1)), (.75, mix(0x121B42, high, .16)),
           (1, mix(0x2A3868, cool, .16)))
    return (sky, mix(0x222B4C, high, .14), mix(0x0E1430, high, .08), 0x050812, mix(0xB4C4EA, cool, .1), 0xC4D4FF,
            mix(0x5C6C9C, cool, .2))


def _dawn(high, cool, warm, light):
    if light:
        sky = ((0, mix(high, 0xFFFFFF, .58)), (.6, mix(cool, 0xFFFFFF, .8)), (1, mix(warm, 0xFFEFD2, .84)))
        return sky, mix(high, 0xE6ECFA, .5), mix(high, 0xB8C6E0, .3), mix(cool, 0x16323A, .5), 0xFFFFFF, 0xFFC45E, 0xFFFFFF
    sky = ((0, mix(0x060818, high, .06)), (.4, mix(0x0D1130, high, .22)), (.75, mix(0x33244E, warm, .3)),
           (1, mix(warm, 0xFFB070, .5)))
    return (sky, mix(0x2A3058, high, .22), mix(0x141834, high, .1), 0x060A16, mix(0xE4ECFF, cool, .12), 0xFFE0A0,
            mix(warm, 0xFFC9A0, .5))


def _day(high, cool, warm, light):
    if light:
        sky = ((0, mix(0x9CCBF5, high, .1)), (.6, mix(0xCDE8FB, cool, .08)), (1, mix(0xF6FAF2, warm, .05)))
        return sky, mix(0x9DB4D2, high, .1), mix(0x7FA3A8, cool, .1), 0x2F5A50, 0xFFFFFF, 0xFFD24A, 0xFFFFFF
    sky = ((0, mix(0x0B2A60, high, .1)), (.4, mix(0x174A8A, high, .1)), (.75, mix(0x3C82BE, cool, .1)),
           (1, mix(0xA6D2EA, warm, .08)))
    return (sky, mix(0x566C94, high, .1), mix(0x29475A, cool, .08), 0x0E2A2C, 0xF4F8FF, 0xFFF0BE, 0xEEF5FF)


def _dusk(high, cool, warm, light):
    if light:
        sky = ((0, mix(0xB4A6DE, high, .15)), (.6, mix(0xF0C2CC, warm, .08)), (1, mix(0xFFD89C, warm, .08)))
        return sky, mix(0xA58FC0, high, .15), mix(0x8A6F96, warm, .1), 0x4A3048, 0xFFF0E8, 0xFF9A44, 0xFFE4CC
    sky = ((0, mix(0x0E0B2A, high, .08)), (.4, mix(0x2C1848, high, .12)), (.75, mix(0x7E2E50, warm, .15)),
           (1, mix(0xFF9444, warm, .12)))
    return (sky, mix(0x43284E, high, .15), mix(0x20122C, warm, .06), 0x0C0610, mix(0xFFC4A4, warm, .15), 0xFFAE58,
            mix(0xFF8E62, warm, .2))


# How each part of the day differs besides its colors: the strength of the stars, of the light in the air, of
# the lamp in the cabin and of a shade behind the letters, then how much of the forest the water takes on.
_PARTS = {_night: (1.25, .26, 1, 0, .42), _dawn: (1, .34, 1, 0, .42), _day: (0, .3, 0, .62, .3), _dusk: (.45, .4, 1, .1, .42)}
_TIMES = ((0, _night), (4, _night), (6, _dawn), (8, _day), (16, _day), (18, _dusk), (20, _night), (24, _night))


def _moment(hour):
    """The two parts of the day an hour lies between, and how far it is into the second."""
    for (a, one), (b, two) in zip(_TIMES, _TIMES[1:]):
        if a <= hour < b:
            return one, two, (hour-a)/(b-a) if one is not two else 0
    raise ValueError(hour)


def now():
    """The hour on this computer's clock."""
    return time.localtime().tm_hour


def remaining():
    """Seconds until the picture changes. It is never early."""
    at = time.localtime()
    return 3600-at.tm_min*60-min(59, at.tm_sec)


def colors(ramp, light, hour=6):
    """Sky stops from the zenith to the horizon, then far and near rock, forest, snow, sun or moon and cloud."""
    one, two, t = _moment(hour)
    found, *others = one(ramp[7], ramp[6], ramp[10], light)
    if t:
        later, *more = two(ramp[7], ramp[6], ramp[10], light)
        found = tuple((at, mix(gradient(found, at), gradient(later, at), t)) for at in sorted({at for at, _ in found+later}))
        others = [mix(a, b, t) for a, b in zip(others, more)]
    return found, *others


def _wordmark(x, y):
    """Whether a point is inside the wordmark, 210 × 40 pixels: a star, then five round letters."""
    if x < 34:
        return (abs(x-15.5)/16)**.62+(abs(y-20)/20)**.62 < 1
    if 44 <= x < 60:
        return x < 52 and y < 27 or y >= 26 and (x < 52 or y >= 32) and math.hypot(x-58, y-26) < 14
    if y < 12:
        return False
    if 62 <= x < 90:
        return x < 70 and y < 27 or x >= 82 or y >= 26 and 6 <= math.hypot(x-76, y-26) < 14
    if 98 <= x < 142:
        return (x < 106 or y < 25 and (4.6 <= math.hypot(x-111, y-25) < 13 or 4.6 <= math.hypot(x-129, y-25) < 13)
                or y >= 25 and (116 <= x < 124 or x >= 134))
    if 149 <= x < 177:
        d = math.hypot(x-163, y-26)
        return d < 14 and (d >= 6.4 and not (x > 163 and 28 <= y < 32) or 24 <= y < 28)
    if 184 <= x < 212:
        return x < 192 or y < 26 and 6 <= math.hypot(x-198, y-26) < 14 or y >= 26 and x >= 204
    return False


_LETTERS, _STAR = 212, 44        # the width of the wordmark, and of its star with the gap after it


class Lake:
    def __init__(self, cols, rows, ramp, light, hour):
        self.cols, self.rows, self.ramp, self.light = cols, rows, ramp, light
        one, two, t = _moment(hour)
        self.starry, self.airy, self.lit, self.veil, self.murk = (a+(b-a)*t for a, b in zip(_PARTS[one], _PARTS[two]))
        self.sunny = 6 <= hour <= 18
        w, h = self.w, self.h = cols*4, rows*8
        # The letters grow with the picture, in steps that keep their strokes whole. A narrow picture
        # leaves the star out, so the word still has air on both sides.
        self.size = 1.5 if rows >= 10 and w >= 1.5*_LETTERS+150 else 1
        self.skip = _STAR if w < _LETTERS+40 else 0
        wide = (_LETTERS-self.skip)*self.size
        self.at = max(0, min(12, (w-wide)//8*4))
        self.sky, self.far, self.near, self.forest, self.snow, self.gold, self.cloud = colors(ramp, light, hour)
        self.shore = shore = round(h*.8)
        clear = self.at+wide                        # where the letters end
        self.gap = round((clear+(w-clear)*.42)/4)*4 if w-clear > 60 else w+24     # between the high peaks
        self.radius = r = max(6, min(15, h*.13))
        # Across the open sky beside the word, east to west. Without the room only its light is seen.
        way = (hour-6)/12 if self.sunny else (hour-19) % 24/10
        self.sun = round((clear+r+18+(w-clear-2*r-30)*way)/4)*4 if w-clear > 60 else w+24
        p = Plate(w, h)
        self.range(p, clear)
        # At noon and midnight it stands high, clear of the peaks. Low in the sky it looks over the ridge before it.
        high = math.sin(math.pi*way)
        ridge = min((next((y for y in range(shore) if p.px[y][x] != HOLE), shore)
                     for x in range(max(0, round(self.sun-r/2)), min(w, round(self.sun+r/2)))), default=shore)
        self.rise = max(r+1, min(shore-h*(.26+.4*high), ridge+r*(.3-1.1*high))), shore+r+4
        self.back = self.heaven(clear)
        self.trees(p, clear)
        self.land = Sprite(encode(p))
        self.water = Sprite(encode(self.surface()))
        self.ball, self.reach = self.disk()
        self.points = [(x, y) for y in range(round(40*self.size)) for x in range(round((_LETTERS-self.skip)*self.size))
                       if _wordmark((x+.5)/self.size+self.skip, (y+.5)/self.size)]
        self.letters = self.word(None)
        self.still = None

    def heaven(self, clear):
        w, h, shore = self.w, self.h, self.shore
        p = Plate(w, h)
        for y in range(0, h, 4):
            c = gradient(self.sky, clamp((y+2)/shore))
            p.rect(0, y, w, 4, c)
            if self.veil and not self.light:
                # A bright sky deepens toward the letters, which are light themselves.
                deep = mix(c, mix(0x081C44, self.ramp[7], .06), self.veil)
                for x in range(0, w, 4):
                    p.rect(x, y, 4, 4, mix(c, deep, smooth(clear+70, clear-20, x)))
        for i in range(3+w//90):
            # Long clouds, lit from below where the sun comes up.
            x, y = chance(i, 11, 3)*w*1.1-w*.1, shore*(.2+.62*chance(i, 12, 3))
            long, near = 40+90*chance(i, 13, 3), math.exp(-((x+40-self.sun)/(w*.3))**2)
            for j in range(3):
                a = x+long*(.22*j*chance(i, j, 14))
                thin = 1 if self.light or a > clear else .4       # light letters need the dark behind them
                p.wash(round(a), round(y)+j*2-2, round(long*(1-.25*j)), 2, self.cloud,
                       (.5 if self.light else .1+.3*near)*(.6+.2*j)*thin)
        back = encode(p)
        air = Light(self.cols, self.rows)
        air.glow(self.sun, (shore-h*.2+self.rise[0])/2 if self.rise[0] < shore-h*.42 else shore-h*.2, w*.34, h*.85, self.gold, self.airy*(.35 if self.light else 1), 1.6)
        for row in air.rows:
            # The glow stays off the letters.
            for x in range(min(self.cols, round(clear/4)+16)):
                k = .15+.85*smooth(clear-20, clear+60, x*4)
                row[x] = row[x][0]*k, row[x][1]*k, row[x][2]*k
        back = back.lit(air)
        if not self.light and self.starry:
            for i in range(self.cols*self.rows//11):
                x, y = chance(i, 1, 3)*w, chance(i, 2, 3)**1.3*shore*.75
                if math.hypot((x-self.sun)/4, y-self.rise[0]) > self.radius*1.6:
                    back.dot(x, y, 0xE4EAFF, min(1, self.starry*(.35+.65*chance(i, 3, 3))*(1-.6*y/shore)))
        return back

    def range(self, p, clear):
        w, h, shore = self.w, self.h, self.shore
        room = max(40, w-clear)
        haze = gradient(self.sky, .97)
        peaks = [(x, tall*.5, 46, 0) for x, tall in ((clear*.1, .22), (clear*.38, .3), (clear*.66, .24), (clear*.9, .34))]
        step = max(54, room/max(2, round(room/84)))
        n = 0
        while clear+n*step < w+step:
            # The high peaks stand beside the word, never behind it: the first slope starts where the letters end.
            half = step*.8
            x = clear+8+half+n*step
            if abs(x-self.gap) < step*.45:
                x += step*.42
            peaks.append((x, .38+.16*chance(n, 5, 41), half, 0))
            n += 1
        for i in range(max(2, round(w/60))):
            x = (i+.5*chance(i, 6, 41))*w/max(2, round(w/60))
            away = clamp((x-clear+20)/80)
            peaks.append((x, (.1+.05*chance(i, 7, 41))+(.14+.1*chance(i, 8, 41))*away, 40+20*away, 1))
        for x0, tall, half, rank in peaks:
            tall *= h
            color = (self.far, self.near)[rank]
            top = round(shore-tall)
            dark = mix(color, 0x7F90B8 if self.light else 0x05060E, .3 if self.light else .5)
            bright = mix(color, self.gold, .2 if self.light else .3)
            for y in range(max(0, top), shore):
                f = (y-top)/tall
                ridge = x0+(noise(y/5, x0, 3)-.5)*9*min(1, f*4)
                a = x0-half*f**1.12*(.9+.2*noise(y/4, x0, 5))
                b = x0+half*f**1.12*(.9+.2*noise(y/4, x0, 6))
                fade = (.5 if rank == 0 else .3)*smooth(.35, 1, f)
                for x in range(max(0, round(a)), min(w, round(b)+1)):
                    sunny = (x > ridge) == (self.sun > x0)
                    c = bright if sunny else dark
                    if rank == 0 and tall > h*.36 and y-top < tall*.3+5*noise(x/3.2, 3, 7)-abs(x-ridge)*.12:
                        c = mix(self.snow, self.gold, .3) if sunny else mix(self.snow, self.far, .5)
                    elif noise((x-ridge)/4+y/3, y/6, 9) > .68:
                        c = mix(c, dark if sunny else bright, .35)
                    p.set(x, y, mix(c, haze, fade))

    def trees(self, p, clear):
        w, h, shore = self.w, self.h, self.shore
        x = -3
        i = 0
        while x < w+4:
            edge = max(clamp((x-w*.86)/(w*.14)), clamp((w*.05-x)/(w*.05))*.5)
            tall = h*(.05+.05*chance(i, 21, 5)+.22*edge*(.5+.5*chance(i, 22, 5)))
            if abs(x-self.gap) < 26:
                tall *= .4
            for y in range(round(shore-tall), shore+1):
                f = (y-shore+tall)/max(1, tall)
                reach = tall*.26*(f*.9+.05)*(.6+.55*(f*4 % 1))+.4
                p.span(y, x-reach, x+reach, self.forest)
            x += 3+4*chance(i, 23, 5)
            i += 1
        p.rect(0, shore-1, w, 2, self.forest)
        if h >= 60 and w-clear > 110:
            # A cabin on the far shore. Its lamp burns from dusk until the morning.
            x = round((self.gap+(w-self.gap)*.52)/4)*4
            p.rect(x, shore-7, 14, 7, mix(self.forest, 0x3A2620, .6))
            p.poly([(x-3, shore-6), (x+7, shore-13), (x+17, shore-6)], mix(self.forest, 0x20161C, .5))
            pane = mix(0x2B3A48, 0xFFC765, self.lit)
            p.rect(x+3, shore-5, 3, 3, pane)
            p.rect(x+9, shore-5, 3, 3, pane)
            self.lamp = x+7

    lamp = None

    def surface(self):
        w, h, shore = self.w, self.h, self.shore
        p = Plate(w, h)
        for y in range(shore+1, h):
            depth = (y-shore)/max(1, h-shore)
            base = gradient(self.sky, 1-.62*depth)
            base = mix(base, self.forest, .18 if self.light else self.murk)
            for x in range(0, w, 2):
                c = base
                wave = noise(x/(7+12*depth), y*.9, 21)
                if wave > .66:
                    c = mix(c, self.cloud, .3 if self.light else .22)
                elif wave < .3:
                    c = mix(c, self.near, .4)
                p.rect(x, y, 2, 1, c)
        return p

    def disk(self):
        """The sun or the moon: a sprite, so the ridges cross in front of it."""
        r = self.radius
        size = math.ceil(r/8)*8+8
        p = Plate(size*2, size*2)
        for y in range(size*2):
            for x in range(size*2):
                if math.hypot(x+.5-size, y+.5-size) < r:
                    if self.sunny:
                        p.set(x, y, mix(0xFFF3CC, self.gold, clamp((y-size+r)/(2*r)+.1)))
                    else:
                        # Seas on the moon, in a few flat tones so they encode cleanly.
                        sea = smooth(.45, .7, noise((x-size)/r*1.7+1, (y-size)/r*1.7+4, 7))*(math.hypot(x+.5-size, y+.5-size) < r-4)
                        m = 1-round(sea*2)/2*.16
                        p.set(x, y, pack(250*m, 246*m, 232*m))
        return Sprite(encode(p)), size

    def word(self, glint):
        """The letters in the theme's gradient. glint is where a band of light crosses them."""
        wide, tall = (_LETTERS-self.skip)*self.size, 40*self.size
        p = Plate(math.ceil(wide/4)*4, math.ceil((tall+4)/8)*8)
        stops = [(i/(len(self.ramp)-1), c) for i, c in enumerate(self.ramp)]
        run = [gradient(stops, i/63) for i in range(64)]
        for x, y in self.points:
            c = run[min(63, int((x+y*.7)/(wide+tall)*63))]
            c = mix(c, 0x000000, .12) if self.light else mix(c, 0xFFFFFF, .5*(1-y/tall)**1.5)
            if glint is not None:
                c = mix(c, 0xFFFFFF, .95*math.exp(-((x-y*.6)/wide-glint)**2*90))
            p.set(x, y+4, c)
        return Sprite(encode(p))

    def draw(self, progress=1):
        """progress runs from 0 to 1 while the sun or moon comes up. At 1 the picture is complete."""
        if progress >= 1 and self.still:
            return self.still
        c = self.back.copy()
        up = 1-(1-clamp(progress*1.25))**3
        cy = self.rise[1]+(self.rise[0]-self.rise[1])*up
        c.stamp(self.ball, (self.sun-self.reach) >> 2, round((cy-self.reach)/8))
        c.stamp(self.land, 0, 0)
        c.stamp(self.water, 0, 0)
        k = (.3 if self.light else .5)*(1 if self.sunny else .75)
        c.shine(self.sun, cy, self.radius*4.5, self.radius*3, self.gold, k*.45*up)
        for i, y in enumerate(range(self.shore+4, self.h, 4)):
            # A broken path of light under the sun.
            reach = (7+i*4)*(.7+.7*chance(i, 5, 8))
            c.shine(self.sun+(chance(i, 6, 8)-.5)*10, y, reach*1.6, 4, self.gold, k*1.2*up, 1)
        if self.lamp and self.lit:
            c.shine(self.lamp, self.shore-4, 26, 14, 0xFF9A3C, .35*self.lit)
            c.shine(self.lamp, self.shore+6, 9, 7, 0xFF9A3C, .4*self.lit)
        if progress < 1:
            c.shine(progress*self.w*1.15, self.h*.9, 60, 10, 0xFFFFFF, .3*(1-progress))
        c.stamp(self.letters if progress >= 1 else self.word(progress*1.5-.2), self.at >> 2, 0)
        if progress >= 1:
            self.still = c
        return c


_drawn = {}


def lake(cols, rows, ramp, light):
    """This hour's picture. Keep those of the last few sizes, palettes and panes."""
    key = cols, rows, tuple(ramp), light, now()
    picture = _drawn.pop(key, None) or Lake(cols, rows, ramp, light, key[-1])
    _drawn[key] = picture
    while len(_drawn) > 32:
        del _drawn[next(iter(_drawn))]
    return picture
