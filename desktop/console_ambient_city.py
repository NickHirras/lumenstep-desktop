# SPDX-License-Identifier: GPL-2.0-or-later
"""After Hours, city: a street corner on a rainy night. Diner, jazz bar, hotel, traffic and their reflections."""
import math
import random

from console_pixels import (Canvas, Light, Plate, Sprite, chance, encode, gradient, lettering, mix, noise,
                            pack, rgb, scale, smooth, text_width)

sin = math.sin
RED, PINK, CYAN, AMBER, GREEN, WARM = 0xFF2F4F, 0xFF3FB4, 0x25E6FF, 0xFFB347, 0x3DFFA0, 0xFFCF80
SKY = ((0, 0x050713), (.45, 0x0F1236), (.75, 0x2C1C4E), (1, 0x5E2C56))
WARM_WINDOWS = (0xFFD58A, 0xFFB75E, 0xFFE6B0, 0xFF9D5A)
COOL_WINDOWS = (0x9FD0FF, 0x7FB4EE)
PAINT = ((0xF2B01E, 'taxi'), (0xC0283E, 'coupe'), (0x2A7FA8, 'sedan'), (0xD8DBE6, 'sedan'), (0x3C9A74, 'van'),
         (0x7A4BC4, 'coupe'), (0xE0642A, 'van'))
CAR = {'van': ((1, 4), (1, 23), (4, 26), (41, 26), (50, 15), (57, 13), (58, 5), (56, 4)),
       'coupe': ((0, 5), (1, 12), (8, 14), (17, 21), (31, 21), (40, 13.5), (51, 11), (54, 7), (53, 4), (2, 4)),
       'sedan': ((0, 5), (1, 13), (9, 14.5), (14, 22), (34, 22), (41, 14), (51, 12), (54, 8), (53, 4), (2, 4))}
CAR['taxi'] = CAR['sedan']


class City:
    rate = 14

    def __init__(self, w, h):
        self.w, self.h = w, h
        self.W, self.H = W, H = w*4, h*8
        self.k = k = min(H/192, W/312)
        self.ox = (W-320*k)/2
        self.ground = round(H*.72/8)*8
        self.road = min(H-8, self.ground+max(8, round(H*.05/8)*8))
        self.rng = random.Random(21)
        self.font = max(4, round(k*.9)*4)
        self.live, self.beacons, self.lamps = [], [], []
        self.plate = Plate(W, H, 0)
        self.light = Light(w, h)
        self.build()
        back = encode(self.plate).lit(self.light)
        back.stamp(*self.disc())
        self.stars = self.scatter(back)
        self.states = [self.freeze(back, state) for state in self.live]
        self.back = back
        for item in self.states:
            back.stamp(item['frames'][0], item['x'], item['y'])
        self.mirror = self.reflect(back)
        self.sprites = {}
        self.cars, self.next = [], [2.5, 1.2]
        self.walkers = [[self.X(60), 7, 0xC23A52, 0], [self.X(250), -5.5, 0x2F9FB0, 2]]
        self.drops = self.drizzle()
        self.last = 0
        self.spawn(0, .66)
        self.spawn(1, .12)
        self.canvas = back.copy()

    def disc(self):
        """The moon, cut out on its own so that its rim is one clean line against any sky."""
        mx, my, r = self.moon
        left, top = int(mx-r)//4*4, int(my-r)//8*8
        p = Plate((int(mx+r)//4+1)*4-left, (int(my+r)//8+1)*8-top)
        tones = 12 if r > 18 else 5
        for y in range(p.h):
            for x in range(p.w):
                dx, dy = (x+.5+left-mx)/r, (y+.5+top-my)/r
                if dx*dx+dy*dy < 1:
                    m = .72+.2*noise(dx*2.2+5, dy*2.2+9, 2)-.22*smooth(.45, .7, noise(dx*1.7+1, dy*1.7+4, 7))
                    m = round(m*tones)/tones
                    p.px[y][x] = pack(250*m, 236*m, 200*m)
        return Sprite(encode(p)), left//4, top//8

    # Units are a 320-wide stage, measured up from the pavement.
    def X(self, u):
        return round((self.ox+u*self.k)/4)*4

    def Y(self, u):
        return round((self.ground-u*self.k)/4)*4

    def L(self, u, least=4):
        return max(least, round(u*self.k/4)*4)

    # --- The street -----------------------------------------------------------------------

    def build(self):
        p, k, W, H, ground = self.plate, self.k, self.W, self.H, self.ground
        for y in range(0, ground, 4):
            p.rect(0, y, W, 4, gradient(SKY, y/ground))
        mx, my, r = self.X(196), max(20*k, self.Y(130)), 12.5*k
        my = max(my, ground-H*.62)
        self.moon = mx, my, r
        self.light.glow(mx, my, r*6, r*6, 0x292B42, 1, 3)
        self.towers(5, 56, 118, 24, 44, 0x1D1A44, .30, .42, 1)
        for y in range(0, ground, 4):
            p.wash(0, y, W, 4, 0x6A2F66, .26*smooth(.35, 1, y/ground))
        self.towers(12, 34, 104, 32, 60, 0x14122E, .36, .78, 2 if k > 1.75 else 1)
        for y in range(ground//2//4*4, ground, 4):
            p.wash(0, y, W, 4, 0x3A1C4C, .22*smooth(.55, 1, y/ground))
        # What the shops cover no longer blinks.
        far, tips = self.live, self.beacons
        before = [row[:] for row in p.px[:ground]]
        self.live, self.beacons = [], []
        for u, shop in ((-92, self.laundry), (12, self.diner), (196, self.hotel), (322, self.noodles),
                        (422, self.laundry), (-196, self.noodles)):
            shop(u)

        def clear(x, y):
            x, y = int(x), int(y)
            return 0 <= x < W and 0 <= y < ground and p.px[y][x] == before[y][x]
        self.live = [e for e in far if all(clear(e['x']+a, e['y']+b) for a in (-1, e['w']) for b in (0, e['h']))] + self.live
        self.beacons = [(x, y, z) for x, y, z in tips if y > 12
                        and all(clear(x+a*k, y+b*k) for a in (-8, 0, 8) for b in (-3, 8))]
        for y in range(ground, self.road):
            for x in range(0, W, 4):
                n = .85+.3*noise(x*.09, y*.5, 4)
                p.rect(x, y, 4, 1, scale(0x2B2436, n*(.7 if (x+y-ground) % self.L(24) < 4 else 1)))
        p.rect(0, self.road-2, W, 2, 0x453B54)
        p.rect(0, self.road, W, H-self.road, 0x09080F)
        self.lamps = [self.X(4), self.X(181), self.X(311)] + ([self.X(-86), self.X(406)] if self.ox > 90*k else [])
        for x in self.lamps:
            self.lamp(x)

    def towers(self, seed, low, high, thin, wide, wall, share, dim, unit):
        r, p, k = random.Random(seed), self.plate, self.k
        x = -r.randrange(7)*4
        while x < self.W:
            w, h = round(r.uniform(thin, wide)*k/4)*4, round(r.uniform(low, high)*k/8)*8
            y, tone = self.ground-h, r.uniform(.8, 1.25)
            p.grad(x, y, w, h, scale(wall, tone*.9), scale(wall, tone*1.6), 8)
            p.wash(x+w-4, y, 4, h, 0, .3)
            kind, roof = r.random(), y
            if kind < .3:
                p.rect(x+4, y-8, w-12, 8, scale(wall, tone*.92))
                roof = y-8
                if kind < .18:
                    p.rect(x+8, y-16, max(4, w-24), 8, scale(wall, tone*.86))
                    roof = y-16
            if r.random() < .45:
                ax, tall = x+(w >> 3)*4+1, self.L(r.uniform(8, 18))
                p.rect(ax, roof-tall, 1, tall, scale(wall, tone*1.6))
                self.beacons.append((ax, roof-tall, r.random()*6))
            tones = COOL_WINDOWS if r.random() < .25 else WARM_WINDOWS
            size, off = 4*unit, scale(wall, tone*.72)
            for yy in range(y+8, self.ground-4, 8*unit):
                for xx in range(x+4, x+w-4-size+1, 8*unit):
                    on = scale(r.choice(tones), dim*r.uniform(.55, 1))
                    lit = r.random() < share
                    p.rect(xx, yy, size, size, on if lit else off)
                    if r.random() < .06:
                        self.window(xx, yy, size, size, off, on, r)
            x += w + (4 if r.random() < .3 else 0)

    def window(self, x, y, w, h, off, on, r):
        tv = r.random() < .2
        shades = [scale(0x7FB0FF, b) for b in (.6, .8, .95)] if tv else [on]
        self.live.append(dict(x=x, y=y, w=w, h=h, draw=lambda p, n, x=x, y=y, w=w, h=h, c=[off, *shades]:
                              p.rect(x, y, w, h, c[n]), frames=1+len(shades), kind='window',
                              period=r.uniform(7, 26), shift=r.random()*50))

    def lamp(self, x):
        p, k, L = self.plate, self.k, self.L
        top, side = self.Y(66), 1 if x < self.W/2 else -1
        hx, post = x+side*L(10), 0x1A1729
        p.rect(x, top, max(2, 2*round(k*.8)), self.ground-top+3, post)
        p.rect(min(x, hx), top, abs(hx-x)+2, 2, post)
        p.rect(hx-L(4), top, L(8), 4, 0xFFF0B8)
        for n in range(14):
            f = n/14
            self.light.glow(hx, top+f*(self.ground-top), (5+20*f)*k, 9*k, WARM, .035*(1-f*.5))
        self.light.glow(hx, top+2, 17*k, 15*k, WARM, .75)
        self.light.glow(hx, self.ground+3, 30*k, 7*k, WARM, .4)

    def sign(self, text, x, y, color, core, bad=None, box=None):
        """Neon lettering. One tube is tired, so its letter has a second, dim state."""
        size, wide = self.font, text_width(text)*self.font

        def draw(p, n):
            if box:
                box(p, n % 3)
            for c, r, letter in lettering(text):
                dim = letter == bad and n >= (3 if box else 1)
                px, py = x+c*size, y+r*size
                p.rect(px, py, size, size, scale(color, .28) if dim else mix(color, core, .34))
                if size >= 8 and not dim:
                    p.rect(px+size//4, py+size//4, size//2, size//2, mix(color, core, .75))
        self.light.glow(x+wide/2, y+size*2.5, wide*.8, size*9.5, color, .32)
        edge = 2*size if box else 0
        self.live.append(dict(x=x-edge, y=y-edge, w=wide+2*edge, h=5*size+2*edge, draw=draw, kind='sign',
                              frames=(3 if box else 1)*(1 if bad is None else 2), chase=bool(box), bad=bad))

    def diner(self, u):
        p, k, L, ground = self.plate, self.k, self.L, self.ground
        x, w, top = self.X(u), L(156), self.Y(56)
        h, r = ground-top, L(10)
        if x > self.W:
            return
        for j in range(h):
            f = j/h
            cut = r-math.sqrt(r*r-(r-j)**2) if j < r else 0
            if f < .17:
                a = .5+.5*math.cos(round(f/.17*6)/6*9.4+.6)
                c = pack(51+107*a, 56+107*a, 77+117*a)
            else:
                c = scale(0x14606A, 1.1-(f-.76)*1.6) if f > .76 else 0x2A2230
            p.span(top+j, x+cut, x+w-cut, c)
        skirt = top+round(h*.76/4)*4
        for xx in range(x+4, x+w-4, 8):
            p.rect(xx, skirt+4, 4, ground-skirt-4, 0x0D3D49)
        p.rect(x, skirt, w, 4, 0x9EA3BD)
        n, gap, wy = 6, 4, top+round(h*.29/4)*4
        ww = int((w-L(16)-gap*(n-1))/n/4)*4
        wx, tall = x+round((w-(ww*n+gap*(n-1)))/8)*4, skirt-wy
        for i in range(n):
            a = wx+i*(ww+gap)
            if i == 4:
                p.rect(a, wy, ww, ground-wy, 0x8C8FA3)
                p.grad(a+4, wy+4, ww-8, ground-wy-8, 0xFFE2A0, 0xD97A35)
                p.rect(a+ww-8, wy+tall*.7, 2, L(6), 0x403333)
                continue
            p.grad(a, wy, ww, tall, 0xFFF0BD, 0xF08A3C)
            p.rect(a, wy+tall-L(6), ww, L(6), 0x7C2F22)
            p.rect(a+ww/2-1, wy, 2, L(4), 0x6B3A22)
            p.ellipse(a+ww/2, wy+L(5), 4.4*k, 2.4*k, 0xFFFFEB)
        self.booths = wx, wy, ww, tall, gap
        thick = max(2, 2*round(k))
        p.rect(x+r*.6, top+round(h*.17/4)*4, w-r*1.2, thick, mix(RED, 0xFFFFFF, .38))
        self.light.glow(x+w/2, top+h*.17, w*.6, 9*k*1.7, RED, .42)
        p.rect(x+2, skirt+4, w-4, max(2, 2*round(k*.7)), mix(CYAN, 0xFFFFFF, .38))
        self.light.glow(x+w/2, skirt+4, w*.6, 7*k*1.7, CYAN, .42)
        size = self.font
        wide, high = text_width('DINER')*size+4*size, size*9
        sx, sy = round((x+w*.44-wide/2)/4)*4, top-high-L(4)
        for q in (.2, .8):
            p.rect(sx+round(wide*q/4)*4, sy+high, 4, L(4), 0x2E263D)

        def board(p, phase):
            p.rect(sx, sy, wide, high, 0x1C0A1E)
            p.rect(sx+size, sy+size, wide-2*size, high-2*size, 0x250A20)
            across, down = wide//size, high//size
            ring = ([(c, 0) for c in range(across)] + [(across-1, r) for r in range(1, down)]
                    + [(c, down-1) for c in range(across-2, -1, -1)] + [(0, r) for r in range(down-2, 0, -1)])
            for i, (c, r) in enumerate(ring):
                p.rect(sx+c*size, sy+r*size, size, size, 0xFFE9A8 if (i-phase) % 3 == 0 else 0x7A3A18)
        self.light.glow(sx+wide/2, sy+high/2, wide*.8, high*1.25, 0x80420F, .32)
        self.sign('DINER', sx+2*size, sy+2*size, RED, 0xFFD9C8, 3, board)
        self.label = round((x+w*.44)/4)-7, int((top+h*.06)/8), 'OPEN 24 HOURS'
        cx, cy = sx+wide+L(16), sy+high
        self.cup = None
        if cx+14*k < x+w:
            p.rect(cx-L(8), cy+L(1), L(18), 4, 0x30203A)
            for a, b, c, d, color in ((-7, 11, 13, 10, 0xFFE9C9), (-5, 1, 9, 2, 0xFFE9C9), (6, 9, 4, 6, 0xFFE9C9), (6, 7, 2, 2, 0x1C0A1E)):
                p.rect(cx+a*k, cy-b*k, c*k, d*k, color)
            self.light.glow(cx, cy-8*k, 22*k, 20*k, AMBER, .28)
            self.cup = cx, cy

    def hotel(self, u):
        p, k, L, ground = self.plate, self.k, self.L, self.ground
        x, w, top, brick = self.X(u), L(110), self.Y(98), 0x4A1F2E
        h = ground-top
        p.grad(x, top, w, h, scale(brick, .55), scale(brick, 1.25))
        for y in range(top+4, ground, 4):
            for xx in range(x, x+w, 4):
                if chance(xx, y, 1) < .13:
                    p.wash(xx, y, 4, 2, scale(brick, 1.35), .5)
        p.rect(x-4, top-4, w+8, 8, 0x6B3546)
        p.rect(x-4, top-4, w+8, 2, 0x9A5262)
        bar, ww, r = self.Y(47), L(9, 8), random.Random(4)
        dx, dy = int((w-L(20))/5/4)*4, int((bar-top-8)/3/4)*4
        for j in range(3):
            for i in range(5):
                a, b = x+L(16)+i*dx, top+8+j*dy
                c = r.choice((0xFFCF7A, 0xFFB35C, 0x8FD6FF, 0xFFE2AC))
                p.rect(a-2, b+ww, ww+4, 2, 0x7D4353)
                if r.random() < .55:
                    p.grad(a, b, ww, ww, c, scale(c, .62))
                    p.rect(a, b, max(2, ww*.25), ww, scale(c, .55))
                else:
                    p.rect(a, b, ww, ww, 0x1A1330)
                if r.random() < .3:
                    self.window(a, b, ww, ww, 0x1A1330, c, r)
        p.rect(x, bar, w, 4, 0x20102A)
        p.grad(x, bar+4, w, ground-bar-4, scale(0x241238, .8), scale(0x241238, 1.3))
        size = self.font
        jx, jy = round((x+w*.42-text_width('JAZZ')*size/2)/4)*4, bar+8
        self.sign('JAZZ', jx, jy, CYAN, 0xE4FFFF, 1)
        wy, dw, gw = jy+size*5+4, L(14, 8), round(w*.62/4)*4
        self.band = None
        if ground-wy >= 8:
            p.grad(x+L(8), wy, gw, ground-wy-4, 0x7A2A8C, 0xC2415E)
            self.band = x+L(8), wy, gw, ground-wy-4
        door = x+w-dw-L(8)
        p.rect(door, ground-L(25), dw, L(25), 0xFF9E58)
        p.rect(door+2, ground-L(25)+2, dw-4, L(25)-2, 0x6B1F33)
        self.light.glow(door+dw/2, ground-L(29), 20*k, 24*k, 0xFF8033, .55)
        self.blade = None
        col, step, row = round(x/4)-1, 2 if k > 1.7 else 1, int((top+L(4))/8)
        left, y0, tall = (col-1)*4-4, (row-1)*8+4, (5*step+1)*8
        if 0 < col < self.w:
            edge = mix(PINK, 0xFFFFFF, .25)
            p.rect(left, y0, 20, tall, edge)
            p.rect(left+2, y0+2, 16, tall-4, 0x16061C)
            self.light.glow(left+10, y0+tall/2, 24*k, tall*.9, PINK, .34)
            self.blade = col, row, step
        tx, tw, th = x+round(w*.7/4)*4, L(18), L(16)
        base = top-4-L(6)
        for xx in (tx+4, tx+tw-6):
            p.rect(xx, base, 2, L(6), 0x241630)
        p.rect(tx, base-th, tw, th, 0x382040)
        p.rect(tx, base-th, 4, th, 0x5D3B58)
        p.poly([(tx-2, base-th), (tx+tw/2, base-th-L(8)), (tx+tw+2, base-th)], 0x2A1734)

    def noodles(self, u):
        p, k, L, ground = self.plate, self.k, self.L, self.ground
        x, w, top, size = self.X(u), L(92), self.Y(62), self.font
        if x > self.W or x+w < 0:
            return
        p.grad(x, top, w, ground-top, scale(0x203A3C, .6), scale(0x203A3C, 1.2))
        p.rect(x-4, top-4, w+8, 8, 0x3A5A58)
        text = 'NOODLE' if text_width('NOODLE')*size < w-8 else 'SOUP'
        wide = text_width(text)*size
        self.sign(text, round((x+(w-wide)/2)/4)*4, top+L(8), AMBER, 0xFFF4CC)
        wy = top+L(8)+size*5+L(8)
        p.grad(x+L(8), wy, w-L(16), ground-wy-L(8), 0xFFD890, 0xC9582C)
        for i in range(6):
            p.rect(x+L(8)+i*L(13), wy, L(11), L(5), 0xA02030)
        for i in range(5):
            lx, ly = x+L(8)+(i+.5)*(w-L(16))/5, wy-L(3)
            self.light.glow(lx, ly, 11*k, 11*k, 0xFF4014, .5)
            p.ellipse(lx, ly, 3.4*k, 4*k, 0xFF6B33)
            p.rect(lx-2*k, ly-.6*k, 4*k, 1.2*k, 0xFFD180)

    def laundry(self, u):
        p, k, L, ground = self.plate, self.k, self.L, self.ground
        x, w, top, size = self.X(u), L(92), self.Y(74), self.font
        if x > self.W or x+w < 0:
            return
        p.grad(x, top, w, ground-top, scale(0x2A2550, .6), scale(0x2A2550, 1.2))
        p.rect(x-4, top-4, w+8, 8, 0x4A4280)
        wide = text_width('WASH')*size
        self.sign('WASH', round((x+(w-wide)/2)/4)*4, top+L(10), GREEN, 0xECFFF2, 2)
        wy = top+L(10)+size*5+L(8)
        p.grad(x+L(8), wy, w-L(16), ground-wy-4, 0xD8F4FF, 0x6FA6C8)
        y, inner = ground-4-L(14), w-L(16)
        for i in range(5):
            cx = x+L(8)+(i+.5)*inner/5
            a, b, c, d = int(cx-6*k)//4*4, y//8*8, L(12), L(14)

            def draw(p, n, cx=cx, y=y, i=i):
                p.rect(cx-6*k, y, 12*k, 14*k, 0xDBE6F5)
                p.ellipse(cx, y+7*k, 4.4*k, 4.4*k, 0x1F335C)
                if i != 3:
                    turn = n*math.tau/6+i
                    p.ellipse(cx+math.cos(turn)*2*k, y+7*k+sin(turn)*2*k, 2*k, 2*k, PINK if i & 1 else AMBER)
            self.live.append(dict(x=a, y=b, w=c, h=d, draw=draw, frames=1 if i == 3 else 6, kind='spin'))

    # --- What moves -----------------------------------------------------------------------

    def freeze(self, back, item):
        """Pre-draw every state of something that switches, under the light it stands in."""
        x0, y0 = max(0, int(item['x'])//4), max(0, int(item['y'])//8)
        x1, y1 = min(self.w, -int(-(item['x']+item['w'])//4)), min(self.h, -int(-(item['y']+item['h'])//8))
        item['x'], item['y'] = x0, y0
        frames = []
        for n in range(item['frames']):
            part = Plate(1, 1)
            part.w, part.h = max(0, x1-x0)*4, max(0, y1-y0)*8
            part.px = [row[x0*4:x1*4] for row in self.plate.px[y0*8:y1*8]]
            shifted = _Shifted(part, x0*4, y0*8)
            item['draw'](shifted, n)
            lamp = Light(1, 1)
            lamp.rows = [row[x0:x1] for row in self.light.rows[y0*2:y1*2]]
            frames.append(Sprite(encode(part).lit(lamp)) if part.w and part.h else Sprite(Canvas(0, 0)))
        item['frames'] = frames
        return item

    def scatter(self, back):
        """Stars only where the sky is open: a blank cell as dark as the night above the haze."""
        out = []
        for i in range(self.w*self.h//16):
            x, y = int(self.rng.random()*self.W), int(self.rng.random()*self.ground*.62)
            c = back.paper[y//8][x//4]
            if y > 8 and sum(rgb(c)) < 150 and math.dist((x, y), self.moon[:2]) > self.moon[2]*2:
                if self.plate.px[y][x] == gradient(SKY, y//4*4/self.ground):
                    out.append((x, y, self.rng.uniform(.3, .9), self.rng.random()*6, self.rng.uniform(.5, 2)))
        return out

    def drizzle(self):
        """Light rain: where each drop starts, how fast it falls and drifts in cells a second, and how near it is."""
        rng = random.Random(33)
        return [(rng.random()*self.w, rng.random()*self.h, rng.uniform(10, 18), rng.uniform(3, 5), rng.random())
                for _ in range(min(170, max(40, self.w*self.h//60)))]

    def rain(self, c, t):
        """The last thing drawn. A drop shows only in a cell of nearly one color, so it never breaks up
        an outline, a sign or a face, and it is a little lighter than what is behind it."""
        for x, y, fall, drift, near in self.drops:
            x, y = int((x-t*drift) % self.w), int((y+t*fall) % self.h)
            g, a, b = c.rows[y][x], c.ink[y][x], c.paper[y][x]
            if g != ' ' and (g != '▀' or sum(abs(p-q) for p, q in zip(rgb(a), rgb(b))) > 60):
                continue
            behind = mix(a, b, .5) if g == '▀' else b
            c.rows[y][x], c.paper[y][x] = '╱' if near > .5 else '╵', behind
            c.ink[y][x] = mix(behind, 0xB4CCF4, .4+.35*near)

    def reflect(self, back):
        """What the wet road keeps of the street, one strip of colors per half row, wide enough to ripple."""
        k, w = self.k, self.w
        rows = 2*self.h-self.road//4
        stretch = min(2.5, self.road*.62/max(1, self.H-self.road))
        base, halves = self.ground//4, {}

        def half(j):
            j = max(0, min(base, j))
            if j not in halves:
                halves[j] = [rgb(back.halves(x, j//2)[j & 1]) for x in range(w)]
            return halves[j]
        out, pad = [], 16
        for d in range(rows):
            f = d/max(1, rows)
            spread, y = max(1, round((1+3*f)*k/2)), base-d*stretch
            sources = [half(round(y+q*spread)) for q in (-1, 0, 1)]
            fade = .62+(.36-.62)*f
            line = []
            for x in range(w):
                wet = fade*(.42+.95*smooth(.25, .7, noise(x*.072/k, d*.28/k, 9)))*.38
                r = g = b = 0
                for s in sources:
                    c = s[x]
                    r, g, b = r+c[0], g+c[1], b+c[2]
                grain = .9+.2*chance(x, d, 3)
                line.append(pack(9*grain+r*wet, 8*grain+g*wet, 15*grain+b*wet))
            out.append(line[pad:0:-1]+line+line[-2:-pad-2:-1])
        dash, lane = max(3, self.L(18)//4), round((self.road+(self.H-self.road)*.46)/4)-self.road//4
        self.dashes = lane, dash
        return out

    def ripple(self, c, t):
        k, w = self.k, self.w
        top, n = self.road//8, len(self.mirror)
        shifted = []
        lane, dash = self.dashes
        for d, line in enumerate(self.mirror):
            f = d/n
            wave = sin(d*2.2/k+t*2.1)*.5+sin(d*.92/k-t*1.3)*.5+(noise(d*.7, t*.8, 6)-.5)
            at = 16+round(wave*(.6+3.2*f)*k*.45)
            row = line[at:at+w]
            if d == lane:
                for x in range(-dash+self.L(6)//4, w, dash*2):
                    a, b = max(0, x), min(w, x+dash)
                    row[a:b] = [mix(p, 0x9E8042, .62) for p in row[a:b]]
            shifted.append(row)
        if n & 1:
            shifted.append(shifted[-1])
        for j in range(n//2):
            c.rows[top+j][:] = ['▀']*w
            c.ink[top+j][:] = shifted[2*j]
            c.paper[top+j][:] = shifted[2*j+1]

    def sprite(self, name, phase, w, h, draw):
        """A small drawing at one of four places inside a cell, made the first time it is needed."""
        key = name, phase
        if key not in self.sprites:
            p = Plate((int(w)//4+2)*4, (int(h)//8+2)*8)
            draw(p, phase)
            self.sprites[key] = Sprite(encode(p))
        return self.sprites[key]

    def spawn(self, lane, at=None):
        paint = self.rng.choice([n for n in range(len(PAINT)) if all(car['paint'] != n for car in self.cars)] or [0])
        k, way = self.k, 1 if lane else -1
        s = k*(1.22 if lane else .92)
        length = (58 if PAINT[paint][1] == 'van' else 54)*s
        x = at*self.W if at is not None else -length-60*k if way > 0 else self.W+60*k
        self.cars.append(dict(paint=paint, lane=lane, way=way, s=s, length=length, x=x,
                              v=(62 if lane else 48)*k*self.rng.uniform(.88, 1.12)))

    def draw_car(self, p, phase, car, wheel):
        s, way, length = car['s'], car['way'], car['length']
        color, kind = PAINT[car['paint']]
        nose, base = length/s, 29*s

        def at(u, v):
            return (phase+u*s if way > 0 else phase+length-u*s), base-v*s

        def poly(points, c):
            p.poly([at(*q) for q in points], c)
        dark, high, glass = scale(color, .42), mix(color, 0xFFFFFF, .42), 0x171F38
        poly(CAR[kind], color)
        if kind == 'van':
            poly(((1, 4), (1, 9), (58, 9), (58, 5), (56, 4)), dark)
            poly(((2, 24.5), (3, 26), (41, 26), (42, 24.5)), high)
            poly(((36, 15), (36, 23), (41, 23), (47, 15)), glass)
            poly(((38, 16), (39, 23), (41, 23), (41, 16)), 0x3C4A6B)
            poly(((6, 13), (6, 21), (30, 21), (30, 13)), mix(color, 0xFFFFFF, .2))
        else:
            low = kind == 'coupe'
            poly(((0, 5), (.5, 8.5), (54, 8.5), (53, 4), (2, 4)), dark)
            poly(((1, 12), (1, 13), (53, 11), (53, 10)), high)
            poly(((12, 14), (18, 19.5), (23.5, 19.5), (23.5, 14)) if low else ((12, 14.5), (15.5, 20.5), (23, 20.5), (23, 14.5)), glass)
            poly(((25.5, 14), (25.5, 19.5), (30, 19.5), (36.5, 14)) if low else ((25, 14.5), (25, 20.5), (33, 20.5), (38, 14.5)), glass)
            poly(((28, 14.5), (30, 20), (32, 20), (31, 14.5)), 0x42526F)
            p.ellipse(*at(28 if low else 29, 16), 2.2*s, 2.6*s, 0x08080F)
            if kind == 'taxi':
                poly(((20, 22), (20, 25.5), (28, 25.5), (28, 22)), 0xFFF2B3)
                for i in range(9):
                    poly(((8+i*4, 9), (8+i*4, 11), (10+i*4, 11), (10+i*4, 9)), 0x141214)
        for u in (11, nose-12):
            a, b = at(u, 4.6)
            p.ellipse(a, b, 5.3*s, 5.3*s, 0x040406)
            p.ellipse(a, b, 2.7*s, 2.7*s, 0x6B7085)
            turn = wheel*math.pi/4
            p.line(a-math.cos(turn)*2.4*s, b-sin(turn)*2.4*s, a+math.cos(turn)*2.4*s, b+sin(turn)*2.4*s, 0x3A3D4C, max(1, round(s*.6)))
        p.ellipse(*at(nose-1, 8.2), 2.4*s, 2*s, 0xFFFADB)
        p.ellipse(*at(.8, 9), 2*s, 1.8*s, 0xFF2929)

    def drive(self, c, lane, t, dt):
        k, W = self.k, self.W
        for car in self.cars:
            if car['lane'] != lane:
                continue
            for other in self.cars:
                gap = (other['x']-car['x'])*car['way']
                if other is not car and other['lane'] == lane and 0 < gap < car['length']+26*k:
                    car['v'] = min(car['v'], other['v'])
            car['x'] += car['v']*car['way']*dt
            s, way, length, x = car['s'], car['way'], car['length'], round(car['x'])
            base = self.road+(self.H-self.road)*(.84 if lane else .27)
            nose, tail = (x+length, x) if way > 0 else (x, x+length)
            # Light thrown on the road, then the car over it.
            for i in range(5):
                c.shine(nose+way*(6+i*11)*s, base-(5-i)*s, (9+3*i)*s, (3.5+i)*s, 0xFFE099, .42*(1-i/6))
            c.shine(nose+way*24*s, base+s, 34*s, 6*s, 0xD9B86B, .55)
            c.shine(tail-way*3*s, base+3*s, 13*s, 8*s, 0xE60A14, .7)
            top = round((base-29*s)/8)*8
            col, phase = x >> 2, x & 3
            wheel = int(car['x']*way/(4*s)) % 4
            sprite = self.sprite(('car', car['paint'], lane, wheel), phase, length+4, 31*s,
                                 lambda p, phase: self.draw_car(p, phase, car, wheel))
            c.stamp(sprite, col, top//8)
            c.shine(nose, base-8*s, 14*s, 10*s, 0xFFE69E, .7)
            c.shine(tail, base-9*s, 11*s, 8*s, 0xFF0D1A, .7)
        self.cars = [car for car in self.cars if -car['length']-80*k < car['x'] < W+80*k]

    def draw_walker(self, p, phase, color, step):
        k = self.k
        x, y, coat = phase+11*k, 29*k, 0x0D0A1A
        swing = sin(step*math.pi/2+.4)*2.6*k
        for side in (1, -1):
            p.poly([(x-1.2*k, y-7*k), (x+1.2*k, y-7*k), (x+side*swing+1.4*k, y), (x+side*swing-.8*k, y)], coat)
        p.poly([(x-3.2*k, y-6*k), (x-2.4*k, y-15*k), (x+2.4*k, y-15*k), (x+3.2*k, y-6*k)], 0x2A1A3A)
        p.ellipse(x, y-17.5*k, 2.3*k, 2.6*k, 0xD49A78)
        for j in range(int(7*k)):
            f = j/(7*k)
            half = 10*k*math.sqrt(1-(1-f)**2)
            p.span(int(y-27*k)+j, x-half, x+half, scale(color, 1.15-f*.45))

    def draw_head(self, p, phase, s, color, hat=False):
        x, y = phase+5*s, 14*s
        p.ellipse(x, y-9*s, 2.7*s, 3*s, color)
        p.poly([(x-4*s, y), (x-3*s, y-6*s), (x+3*s, y-6*s), (x+4*s, y)], color)
        if hat:
            p.rect(x-2*s, y-13*s, 4*s, 2*s, 0xFFFFFF)

    def head(self, c, x, base, s, color, hat=False):
        """Someone behind glass, feet hidden by the counter."""
        x = round(x-5*s)
        top = round((base-14*s)/8)
        c.stamp(self.sprite(('head', color, hat, round(s*8)), x & 3, 11*s, 14*s,
                            lambda p, phase: self.draw_head(p, phase, s, color, hat)), x >> 2, top)

    def people(self, c, t):
        k = self.k
        wx, wy, ww, tall, gap = self.booths
        base, step = wy+tall, ww+gap
        for i, f, color, sway in ((0, .3, 0x3B1622, .7), (0, .75, 0x52202A, .7), (2, .55, 0x3B1622, .45), (5, .4, 0x46202E, 0)):
            self.head(c, wx+i*step+ww*f+sin(t*sway+f*9)*k*1.2*bool(sway), base, k*1.1, color)
        x = wx+step+ww*.2+(.5+.5*sin(t*.22))*ww*2.6
        if 5*k < (x-wx) % step < ww-5*k:
            self.head(c, x, base-2*k, k*1.1, 0xA3324A, True)
        if self.band:
            x, y, w, h = self.band
            for i in range(6):
                self.head(c, x+(i+.5)*w/6+sin(t*1.6+i*2)*k, y+h+2*k, k*.9, 0x1A0824)
            c.shine(x+w*(.5+.35*sin(t*.8)), y+h*.4, w*.3, h, 0x5A1A80, .6)

    def draw(self, t):
        c, k = self.canvas, self.k
        dt, self.last = min(.3, max(0, t-self.last)), t
        c.load(self.back, 0, self.road//8)
        for x, y, b, phase, speed in self.stars:
            c.dot(x, y, 0xD8E0FF, b*(.7+.3*sin(t*speed+phase)))
        for x, y, phase in self.beacons:
            if sin(t*2.1+phase) > .55:
                c.shine(x, y, 9*k, 9*k, 0xCC0D14, .6)
        for n, item in enumerate(self.states):
            kind, frames = item['kind'], item['frames']
            if kind == 'window':
                at = int((t+item['shift'])/item['period'])
                on = chance(n, at, 5) < .6
                frame = (1+int(chance(n, int(t*5), 6)*(len(frames)-1)) if len(frames) > 2 else 1) if on else 0
            elif kind == 'spin':
                frame = int(t*4) % len(frames)
            else:
                tired = item['bad'] is not None and noise(t*.4, n, 77) > .72 and chance(int(t*14), n, 5) < .5
                frame = int(t*5) % 3 + 3*tired if item['chase'] else int(tired)
            if frame:
                c.stamp(frames[frame], item['x'], item['y'])
        x, y, text = self.label
        c.put(x, y, text, 0xFFF2C4)
        if self.blade:
            col, row, step = self.blade
            lit = int(t*1.6) % 9
            for i, ch in enumerate('HOTEL'):
                c.put(col, row+i*step, ch, 0xFFD6F0 if lit >= 5 or i <= lit else 0xC060A0)
        if self.cup:
            cx, cy = self.cup
            for i in range(5):
                f = (t*.35+i/5) % 1
                c.shine(cx+sin(f*7+i+t*.6)*4*k, cy-(14+f*20)*k, 6*k, 6*k, 0xBF9E9E, .42*sin(f*math.pi))
        self.people(c, t)
        for walker in self.walkers:
            x, v, color, phase = walker
            x += v*k*dt
            m = 20*k
            walker[0] = x = -m if x > self.W+m else self.W+m if x < -m else x
            at = round(x-11*k)
            step = int(t*3+phase) % 4
            c.stamp(self.sprite(('walker', color, step), at & 3, 23*k, 30*k,
                                lambda p, phase: self.draw_walker(p, phase, color, step)), at >> 2,
                    round((self.ground+(self.road-self.ground)*.55-29*k)/8))
        self.ripple(c, t)
        for lane in (0, 1):
            self.next[lane] -= dt
            if self.next[lane] <= 0:
                clear = all(car['x'] > 34*k if lane else car['x']+car['length'] < self.W-34*k
                            for car in self.cars if car['lane'] == lane)
                self.next[lane] = self.rng.uniform(3.2, 8.5) if clear else .5
                if clear and len(self.cars) < 5:
                    self.spawn(lane)
        self.drive(c, 0, t, dt)
        mx, my = self.X(172), self.road+(self.H-self.road)*.5
        for i in range(7):
            f = (t*.22+i/7) % 1
            r = (6+15*f)*k
            c.shine(mx+(sin(f*6+i*2)*3+f*12)*k, my-f*52*k, r*1.2, r, 0x99909E, .2*sin(min(1, f*1.15)*math.pi))
        self.drive(c, 1, t, dt)
        self.rain(c, t)
        return c


class _Shifted:
    """Draw in picture coordinates on a small Plate cut from the picture."""
    def __init__(self, plate, dx, dy):
        self.plate, self.dx, self.dy = plate, dx, dy

    def rect(self, x, y, w, h, c):
        x, y = x-self.dx, y-self.dy
        cut_x, cut_y = min(0, x), min(0, y)
        if w+cut_x > 0 and h+cut_y > 0:
            self.plate.rect(max(0, x), max(0, y), w+cut_x, h+cut_y, c)

    def ellipse(self, x, y, rx, ry, c):
        self.plate.ellipse(x-self.dx, y-self.dy, rx, ry, c)
