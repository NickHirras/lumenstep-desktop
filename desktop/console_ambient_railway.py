# SPDX-License-Identifier: GPL-2.0-or-later
"""After Hours, railway: a night valley with two lines. Downloads cross the near line to the right, uploads the
viaduct to the left, and a faster transfer pulls a longer train."""
import math
import random

from console_pixels import Plate, Sprite, chance, encode, mix, noise, scale, smooth

sin, cos, tau = math.sin, math.cos, math.tau
UNITS = (11, 7)                 # cells one car takes on a stage 24 rows high
CREAM, GOLD, LAMP = 0xFFF1CF, 0xFFD27A, 0xFFB454
NAME, BOARD = ' LUMEN FALLS ', 0x1A2C42
FREIGHT = ('box', 'tank', 'coal', 'logs', 'box', 'hopper')
PAINT = {'box': (0xA8483A, 0x3F7F8C, 0xC08A3A, 0x6A7F4A), 'tank': (0xB8BEC8, 0x4A5A78), 'coal': (0x4C5160, 0x5E4A42),
         'logs': (0x5A4A3E,), 'hopper': (0x8A5A7A, 0x7A6A48), 'coach': (0x2F5F9A, 0x7A2E3E), 'caboose': (0xC2382E,)}


class Track:
    """Latch a consist at departure so a short transfer can finish crossing. scale fits the trains to a larger stage."""
    speeds = (10, 13)
    scale = 1

    def __init__(self, index):
        self.index = index
        self.departure = self.cars = None

    @property
    def unit(self):
        return UNITS[self.index]*self.scale

    def train(self, t, width, rate):
        speed, unit = self.speeds[self.index]*self.scale, self.unit
        if self.departure is not None and (self.cars or not rate):
            head = (t-self.departure)*speed-unit
            if head < width+unit*(self.cars+3):
                return round(head, 4), self.cars
            self.departure = None
        # A lone inspection engine occasionally visits an idle line.
        if not rate and (t+self.index*19) % 48 > 2:
            return None
        self.cars = min(22, 1+int(math.log2(1+rate/16384))) if rate else 0
        start = width*(.35+.18*self.index) if t < 2 else 0
        self.departure = t-start/speed
        return round(start-unit, 4), self.cars


class Railway:
    rate = 12

    def __init__(self, w, h):
        self.w, self.h = w, h
        self.W, self.H = W, H = w*4, h*8
        self.k = k = max(.5, H/192)
        self.deck = round(H*.43/8)*8             # the top of the viaduct
        self.shore = round(H*.73/8)*8
        self.rail = min(H-16, round(H*.885/8)*8)
        self.moon = W*.2, max(24*k, H*.14), 10*k
        self.houses, self.lamps, self.sprites = [], [], {}
        self.station = None
        self.plate = Plate(W, H, 0)
        self.sky()
        self.land()
        self.bridge()
        self.lake()
        self.bank()
        self.back = encode(self.plate)
        for x, y, r, c, f in self.lamps:
            self.back.shine(x, y, r, r, c, f)
        rng = random.Random(12)
        self.stars = [(x, y, rng.uniform(.25, 1), rng.random()*6, rng.uniform(.5, 2.4))
                      for x, y in ((int(rng.random()*W), int(rng.random()*self.deck)) for _ in range(w*self.deck//8//9))
                      if y < self.skyline[x]-6*k and math.dist((x, y), self.moon[:2]) > self.moon[2]*2]
        self.canvas = self.back.copy()

    # --- The valley -------------------------------------------------------------------------

    def sky(self):
        p, W, k = self.plate, self.W, self.k
        n = self.deck
        for y in range(0, n, 4):
            f = y/n
            c = mix(0x050A1E, 0x14305C, f/.55) if f < .55 else mix(0x14305C, 0x3E6E8E, (f-.55)/.45)
            p.rect(0, y, W, 4, c)
        x, y, r = self.moon
        p.ellipse(x, y, r, r, 0xB9AE8C)
        for a, b, q in ((-.3, -.2, .26), (.25, .3, .2), (.35, -.35, .14), (-.15, .45, .13)):
            p.ellipse(x+a*r, y+b*r, q*r, q*r, 0x948A6E)
        self.lamps.append((x, y, r*5, 0x4A6EA8, .42))
        rng = random.Random(6)
        for i in range(5):
            a, b, wide = rng.random()*W, n*rng.uniform(.18, .6), rng.uniform(40, 90)*k
            for q in range(3):
                p.wash(a-wide*(.5-.12*q), b+q*4, wide*(1-.3*q), 4, 0x6E8FB8, .16)

    def ridge(self, level, swing, seed, rough=1):
        def peak(x):
            out, amp, f = 0, .55, .0105
            for i in range(5):
                out += amp*(1-abs(sin(x*f+chance(seed, i)*6.3)))
                amp, f = amp*.43*rough, f*2.25
            return out
        return [self.deck*level-swing*self.deck*peak(x/self.k) for x in range(self.W)]

    def land(self):
        p, k, W, n = self.plate, self.k, self.W, self.deck
        self.skyline = [n]*W
        for i, (level, swing, rock, dark, cap) in enumerate(((1.02, .72, 0x33507C, 0x24395E, 0xDCE8F6), (1.12, .46, 0x24436A, 0x1A3252, 0x8FAACB))):
            line = self.ridge(level, swing, 5+i*4)
            for x, y in enumerate(line):
                self.skyline[x] = min(self.skyline[x], y)
                left, right = line[max(0, x-4)], line[min(W-1, x+4)]
                bright = right > left                   # the moon is on the left
                snow = max(0, n*(level-.36)-y)*(.5+.55*noise(x/k*.13, 3, i))+(noise(x/k*.5, 8, i)-.4)*8*k
                for yy in range(max(0, int(y)), n):
                    deep = yy-y
                    # Facets follow the slope, so the rock looks folded.
                    fold = noise((x+(yy-y)*(.8 if bright else -.8))/k*.09, yy/k*.03, 7+i) > .52
                    if deep < snow:
                        p.px[yy][x] = mix(cap, rock, .0 if bright and not fold else .38 if bright != fold else .55)
                    else:
                        p.px[yy][x] = mix(rock if bright != fold else dark, 0x4E7E98, .5*smooth(.5, 1.05, yy/n))
        # Wooded hills and a village between them.
        hills = self.ridge(1.13, .26, 9, .5)
        for x in range(W):
            y = hills[x]
            tree = abs((x/k+3*chance(int(x/k/5), 4)) % 5-2.5)*1.9*(.7+.6*chance(int(x/k/5), 7))
            for yy in range(max(0, int(y+tree*k-5*k)), n):
                p.px[yy][x] = 0x123248 if (yy-y) < 9*k else 0x0E2838
        rng = random.Random(3)
        middle = W*.72 if W > 220*k else W*.6
        for i in range(max(5, int(W/k/18))):
            x = int(middle+rng.gauss(0, 1)*50*k) if i < 11 else rng.randrange(W)
            if not 6*k < x < W-10*k:
                continue
            y = min(n-1.5*k, hills[x]+rng.uniform(8, 17)*k)
            w, h = rng.uniform(5, 8)*k, rng.uniform(4, 6)*k
            p.rect(x-w/2, y-h, w, h, 0x24405A)
            p.poly([(x-w/2-k, y-h), (x, y-h-4*k), (x+w/2+k, y-h)], 0xB9CBE0 if i % 3 else 0x7E4A4A)
            q = max(2, 1.6*k)
            p.rect(x-w*.24-q/2, y-h*.72, q, q, GOLD)
            p.rect(x+w*.24-q/2, y-h*.72, q, q, LAMP)
            self.houses.append((x, y-h*.5, i))
            self.lamps.append((x, y-h*.4, 7*k, 0xFFB050, .28))
        # A church, because every valley has one.
        x = int(middle)
        y = min(n-1, hills[min(W-1, x)]+14*k)
        p.rect(x-3*k, y-15*k, 6*k, 15*k, 0x35546C)
        p.poly([(x-4*k, y-15*k), (x, y-28*k), (x+4*k, y-15*k)], 0x1C3448)
        p.rect(x-k, y-12*k, 2*k, 3.4*k, GOLD)

    def bridge(self):
        """Stone arches across the lake."""
        p, k, W, top = self.plate, self.k, self.W, self.deck
        self.gap = round(38*k/4)*4
        thick, foot = max(8, round(8*k/4)*4), round((top+(self.shore-top)*.62)/8)*8
        self.foot = foot
        stone, high, low = 0x6B7488, 0x98A3B6, 0x454D62
        for y in range(top, foot, 4):
            # Through the arches: the far shore, then open water.
            f = (y-top)/(foot-top)
            p.rect(0, y, W, 4, mix(0x16384C, 0x0D2A40, f) if f < .3 else mix(0x1A4660, 0x12344E, f))
        pier = max(4, round(9*k/4)*4)
        for i in range(-1, W//self.gap+2):
            x = i*self.gap+self.gap//3
            for y in range(top+4, foot):
                f = (y-top)/(foot-top)
                p.span(y, x-pier/2-f*1.6*k, x+pier/2+f*1.6*k, stone)
                p.span(y, x-pier/2-f*1.6*k, x-pier/2-f*1.6*k+max(1, 1.6*k), high)
                p.span(y, x+pier/2-2.4*k, x+pier/2+f*1.6*k, low)
            for y in range(top+thick, foot, max(3, round(4*k))):
                p.rect(x-pier/2+((y//max(3, round(4*k))) % 2)*2*k, y, 3*k, max(1, k*.6), low)
            # The spandrels: stone above each arch.
            r = (self.gap-pier)/2
            mid = x+self.gap/2
            for y in range(top+thick//2, int(top+thick/2+r)+1):
                d = 1-((top+thick/2+r-y)/r)**2 if y < top+thick/2+r else 1
                reach = r*math.sqrt(max(0, d))
                a, b = mid-self.gap/2, mid-reach
                p.span(y, a, b, stone)
                p.span(y, b-max(1, 1.4*k), b, low)
                p.span(y, mid+reach, mid+self.gap/2, stone)
                p.span(y, mid+reach, mid+reach+max(1, 1.4*k), high)
            p.rect(x-pier/2-2*k, foot-3*k, pier+4*k, 3*k, low)
        p.rect(0, top, W, thick/2, stone)
        p.rect(0, top, W, max(1, 1.4*k), high)
        p.rect(0, top+thick/2, W, max(1, k), low)

    def lake(self):
        p, W, foot, shore, top = self.plate, self.W, self.foot, self.shore, self.deck
        n = max(1, shore-foot)
        for y in range(foot, min(self.H-3, shore+round(8*self.k)), 4):
            up = max(0, foot-1-int((y-foot)*1.5))
            f = (y-foot)/n
            shift = round((noise(y*.21, 4)-.5)*10*self.k*(.3+f))
            row = p.px[up]
            row = row[shift:]+row[:shift]
            seen = {}
            for i in range(4):
                p.px[y+i][:] = [seen[c] if c in seen else seen.setdefault(c, mix(mix(c, 0x0F3350, .62+.15*f), 0x061626, .3*f)) for c in row]

    def bank(self):
        """The near side: grass, the station, the line and what grows beside it."""
        p, k, W, H, shore, rail = self.plate, self.k, self.W, self.H, self.shore, self.rail
        for x in range(W):
            edge = shore+(noise(x/k*.05, 2)-.5)*7*k
            for y in range(int(edge), H):
                f = (y-shore)/(H-shore)
                p.px[y][x] = mix(0x1B3A36, 0x0C1C20, round(f*5)/5) if y > edge+2*k else 0x3E6A58
        for i in range(W//5):
            x, y = W*chance(i, 5), shore+(rail-shore)*(.15+.8*chance(i, 6))
            for j in (-1, 0, 1):
                p.line(x+j*1.5*k, y, x+j*2.6*k, y-(2.4+3*chance(i, j, 7))*k, (0x2C5448, 0x20443C, 0x3A6450)[i % 3])
        # Ballast, sleepers and the rails.
        p.rect(0, rail, W, 7*k, 0x2C2E38)
        for i in range(int(W/(1.6*k))):
            p.rect(W*chance(i, 1), rail+7*k*chance(i, 2), max(1, 1.4*k), max(1, k), (0x3E414E, 0x20222A)[i & 1])
        step = max(8, round(8*k/4)*4)
        for x in range(0, W, step):
            p.rect(x, rail+1.6*k, step*.5, 2.6*k, 0x4A3628)
        p.rect(0, rail, W, max(1, 1.6*k), 0xAAB4C6)
        # A fence and wild flowers on this side of the line.
        low = rail+9*k
        for i in range(int(W/(13*k))+1):
            x = i*13*k
            p.rect(x, low, 2*k, H-low, 0x4A4038)
            p.rect(x, low, max(1, .7*k), H-low, 0x7A6A58)
        for y in (low+2.4*k, low+7*k):
            p.rect(0, y, W, max(1, 1.6*k), 0x5A4E42)
        for i in range(W//7):
            x, y = W*chance(i, 15), H-(1+7*chance(i, 16))*k
            p.line(x, H, x+(chance(i, 17)-.5)*4*k, y, (0x2C5A48, 0x1E4438)[i & 1], max(1, k*.7))
            if i % 5 == 0:
                p.ellipse(x, y, 1.3*k, 1.3*k, (0xE8D9F0, 0xF0C860, 0xE07A8A)[i % 3])
        if W >= 230*k and self.w >= 60:
            self.halt()
        rng = random.Random(9)
        for i in range(int(W/k/14)):
            x = rng.random()*W
            if self.station and self.station[0]-14*k < x < self.station[1]+14*k:
                continue
            tall = rng.uniform(24, 46)*k
            if x < W*.34 or x > W*.9 or rng.random() < .15:
                self.pine(x, rail-2*k, min(tall, rail-self.deck-14*k), i)

    def pine(self, x, base, high, seed):
        p, k, half = self.plate, self.k, high*.24
        p.rect(x-k*.8, base-high*.14, max(1, 1.6*k), high*.14, 0x2A2420)
        for y in range(int(base-high), int(base-high*.08)):
            f = (y-base+high)/(high*.92)
            tier = f*6 % 1
            reach = half*(f*.86+.08)*(.55+.55*tier)
            p.span(y, x-reach, x+reach, 0x0C2A2C)
            p.span(y, x-reach, x-reach*(.35+.4*tier), 0x1E4C4C if tier < .75 else 0x163C3E)

    def halt(self):
        """Lumen Falls: a timber station with lit windows and a clock."""
        p, k, W, rail = self.plate, self.k, self.W, self.rail
        x, base, w, h = round(W*.56/4)*4, rail-5*k, 92*k, 23*k
        self.station = x-12*k, x+w+12*k
        p.rect(x-14*k, rail-5*k, w+28*k, 5*k, 0x5E626E)
        p.rect(x-14*k, rail-5*k, w+28*k, max(1, 1.2*k), 0xC9B98A)
        wall, trim = 0x7A4B3A, 0xE8D9B4
        p.rect(x, base-h, w, h, wall)
        for i in range(int(w/(4*k))):
            p.rect(x+i*4*k, base-h, max(1, .6*k), h, 0x68402F)
        p.poly([(x-7*k, base-h), (x+7*k, base-h-13*k), (x+w-7*k, base-h-13*k), (x+w+7*k, base-h)], 0x394A60)
        for i in range(4):
            y = base-h-13*k*(i+.4)/4
            p.rect(x-7*k+14*k*(i+.4)/4, y, w+14*k-28*k*(i+.4)/4, max(1, .6*k), 0x2C3A4E)
        p.rect(x-7*k, base-h-1.4*k, w+14*k, 2.4*k, trim)
        # The middle gable with its clock, no higher than the ridge.
        m = x+w/2
        p.poly([(m-17*k, base-h), (m, base-h-13*k), (m+17*k, base-h)], wall)
        p.line(m-17*k, base-h, m, base-h-13*k, trim, max(1, 1.6*k))
        p.line(m+17*k, base-h, m, base-h-13*k, trim, max(1, 1.6*k))
        p.ellipse(m, base-h-5.6*k, 4.2*k, 4.2*k, trim)
        p.ellipse(m, base-h-5.6*k, 3.3*k, 3.3*k, 0xFFF8E4)
        p.line(m, base-h-5.6*k, m, base-h-8*k, 0x2A2430, max(1, .8*k))
        p.line(m, base-h-5.6*k, m+1.7*k, base-h-4.7*k, 0x2A2430, max(1, .8*k))
        # The nameboard stands on the roof, above the tallest stack, so no train ever hides it.
        self.label = NAME if w < 150 else ' '+' '.join(NAME.strip()).replace('   ', '     ')+' '
        col, row = round(m/4)-len(self.label)//2, int((rail-34*k)//8)-1
        self.name = col, row
        a, b, wide = col*4, row*8, len(self.label)*4
        for q in (a+6*k, a+wide-6*k):
            p.rect(q-k, b+8, max(2, 2*k), max(0, base-h-13*k-b-8)+2*k, 0x2C3A4E)
        p.rect(a-2, b-2, wide+4, 12, trim)
        p.rect(a, b, wide, 8, BOARD)
        self.panes = []
        for u in (.07, .22, .69, .84):
            a, b = x+w*u, base-h+6*k
            p.rect(a-k, b-k, 10*k, 11*k, trim)
            p.rect(a, b, 8*k, 9*k, GOLD)
            p.rect(a+3.6*k, b, max(1, .8*k), 9*k, trim)
            p.rect(a, b+4*k, 8*k, max(1, .7*k), trim)
            self.panes.append((a+4*k, b+4*k))
            self.lamps.append((a+4*k, base+2*k, 12*k, 0xFFA848, .3))
        p.rect(m-5*k, base-15*k, 10*k, 15*k, trim)
        p.rect(m-4*k, base-14*k, 8*k, 14*k, 0xF2B45A)
        p.rect(m-.4*k, base-14*k, max(1, .8*k), 14*k, trim)
        for side in (-1, 1):
            q = m+side*(w/2+10*k)
            p.rect(q-.6*k, base-22*k, max(1, 1.2*k), 22*k, 0x3A4252)
            p.poly([(q-3*k, base-22*k), (q-2*k, base-26*k), (q+2*k, base-26*k), (q+3*k, base-22*k)], 0xFFF0C0)
            self.lamps += [(q, base-24*k, 17*k, LAMP, .8), (q, base+k, 18*k, LAMP, .32)]
        # A bench, a trunk and someone who waits.
        p.rect(x+w*.36, base-4*k, 8*k, 1.4*k, 0x8A5A3A)
        p.rect(x+w*.36+k, base-3*k, k, 3*k, 0x5A3A28)
        p.rect(x+w*.36+6*k, base-3*k, k, 3*k, 0x5A3A28)
        q = x+w*1.02
        p.rect(q-2*k, base-9*k, 4*k, 9*k, 0x2A3350)
        p.ellipse(q, base-11*k, 2*k, 2.2*k, 0xD9A074)
        p.rect(q-2.4*k, base-13.6*k, 4.8*k, 1.6*k, 0x1C2030)
        p.rect(q+3*k, base-4*k, 4.4*k, 4*k, 0x8A4A30)

    # --- Rolling stock ------------------------------------------------------------------------

    def sprite(self, key, x, w, h, draw):
        key = *key, int(x) & 3
        if key not in self.sprites:
            if len(self.sprites) > 500:
                self.sprites.clear()
            p = Plate((math.ceil(w)//4+2)*4, math.ceil(h/8)*8)
            draw(p, int(x) & 3)
            self.sprites[key] = Sprite(encode(p))
        return self.sprites[key]

    @staticmethod
    def wheel(p, x, y, r, turn, c=0x3A3F4E, spokes=4):
        p.ellipse(x, y, r, r, 0x14161E)
        p.ellipse(x, y, r*.78, r*.78, c)
        for i in range(spokes):
            a = (turn+i/spokes)*math.pi
            p.line(x-cos(a)*r*.7, y-sin(a)*r*.7, x+cos(a)*r*.7, y+sin(a)*r*.7, 0x9AA4B8, max(1, r*.16))
        p.ellipse(x, y, r*.24, r*.24, 0xD9A650)

    def engine(self, p, x, turn):
        """A 4-6-0 facing right, 62 units long with its tender. y grows down to the rail."""
        k, b = self.k, p.h
        body, high, low, red = 0x2B4A58, 0x5C8496, 0x182C38, 0xC23A30

        def box(a, y, w, h, c):
            p.rect(x+a*k, b-y*k, w*k, h*k, c)
        # Tender.
        box(0, 17, 17, 13, body)
        box(0, 17, 17, 1.4, high)
        box(1, 13, 15, 1, 0xD9A650)
        p.poly([(x+k, b-17*k), (x+4*k, b-21*k), (x+9*k, b-20*k), (x+13*k, b-21.6*k), (x+16*k, b-17*k)], 0x15171E)
        box(0, 5, 17, 2, low)
        # Cab.
        box(19, 27, 12, 22, body)
        box(17.4, 29, 15.4, 2.4, red)
        box(21, 24, 7.6, 7, GOLD)
        box(24.4, 24, .9, 7, body)
        box(19, 12, 12, 1, 0xD9A650)
        # Boiler with bands, domes and the stack.
        box(31, 21, 26, 13, body)
        box(31, 21, 26, 2, high)
        box(31, 11, 26, 3, low)
        for a in (36, 43, 50):
            box(a, 21, 1, 12, 0xD9A650)
        p.ellipse(x+38*k, b-21*k, 3.4*k, 4*k, 0xD9A650)
        p.ellipse(x+45*k, b-21*k, 2.8*k, 3*k, body)
        box(50.6, 28, 4, 8, low)
        p.poly([(x+49*k, b-31*k), (x+56*k, b-31*k), (x+54.8*k, b-27*k), (x+50.4*k, b-27*k)], low)
        box(49, 31.6, 7, 1.2, red)
        p.ellipse(x+57*k, b-14.6*k, 2.6*k, 6.4*k, low)
        box(56, 21.4, 4, 4.6, 0xD9A650)
        box(58, 20.6, 2.6, 3, 0xFFFBE0)
        box(19, 8, 40, 2, red)
        p.poly([(x+57*k, b-8*k), (x+64*k, b-.4*k), (x+56*k, b-.4*k)], red)
        for i in range(3):
            self.wheel(p, x+(27+i*9.6)*k, b-4.6*k, 4.6*k, turn/8+i*.1)
        for a in (50.4, 55.6):
            self.wheel(p, x+a*k, b-2.6*k, 2.6*k, turn/8, spokes=2)
        for a in (4, 13):
            self.wheel(p, x+a*k, b-3*k, 3*k, turn/8, spokes=2)
        q = turn/8*tau
        p.line(x+(27+2.4*cos(q))*k, b-(4.6-2.4*sin(q))*k, x+(46.2+2.4*cos(q))*k, b-(4.6-2.4*sin(q))*k, 0xDCE2EC, max(1, 1.4*k))

    def car(self, p, x, kind, color, seed, last):
        """One car, as long as its place in the train less the coupling."""
        k, b = self.k, p.h
        long = round(UNITS[0]*4*k)-round(3*k)
        c = PAINT[kind][color % len(PAINT[kind])]
        c = mix(c, 0x14263C, .22)
        high, low = mix(c, CREAM, .28), scale(c, .66)

        def box(a, y, w, h, c):
            p.rect(x+a, b-y*k, w, h*k, c)
        box(-3*k, 6, long+6*k, 1.2, 0x20242E)
        box(0, 6.6, long, 2, 0x20242E)
        if kind == 'box':
            box(0, 24, long, 18, c)
            box(0, 25, long, 1.6, high)
            for i in range(1, 9):
                box(long*i/9, 23, max(1, .6*k), 16, low)
            box(long*.36, 23, long*.28, 16.4, low)
            box(long*.38, 22.4, long*.24, 15.2, mix(c, low, .45))
            box(long*.08, 17, long*.2, 5, mix(high, CREAM, .3))
        elif kind == 'tank':
            r = 7.6*k
            y = b-15*k
            p.ellipse(x+r*.7, y, r*.7, r, c)
            p.ellipse(x+long-r*.7, y, r*.7, r, low)
            p.rect(x+r*.7, y-r, long-1.4*r, 2*r, c)
            p.rect(x+r*.4, y-r*.78, long-.8*r, r*.34, high)
            p.rect(x+r*.4, y+r*.45, long-.8*r, r*.5, low)
            p.rect(x+long*.42, y-r-3*k, long*.16, 3.6*k, c)
            box(long*.48, 23, long*.05, 15.4, low)
        elif kind in ('coal', 'hopper'):
            p.poly([(x, b-19*k), (x+long, b-19*k), (x+long*(1 if kind == 'coal' else .86), b-7*k), (x+long*(0 if kind == 'coal' else .14), b-7*k)], c)
            box(0, 20, long, 1.6, high)
            for i in range(1, 7):
                box(long*i/7, 18.6, max(1, .8*k), 10, low)
            heap = 0x181A22 if kind == 'coal' else 0xB89A5E
            for i in range(5):
                p.ellipse(x+long*(.14+.18*i), b-19.6*k, long*.13, (2.6+2*chance(seed, i))*k, heap)
                p.ellipse(x+long*(.12+.18*i), b-(21+chance(seed, i))*k, long*.04, k, mix(heap, 0xC8D4E8, .35))
            box(0, 19.4, long, 1.6, high)
        elif kind == 'logs':
            for y in (b-10.6*k, b-16.2*k):
                p.rect(x+k, y-2.6*k, long-2*k, 5.2*k, 0x7A5030)
                p.rect(x+k, y-2.6*k, long-2*k, 1.4*k, 0xA87848)
                p.rect(x+k, y+1.8*k, long-2*k, k, 0x54341E)
            p.rect(x+k, b-21*k, long-2*k, 3*k, 0x8A5C36)
            for q in (.06, .5, .92):
                box(long*q, 23, max(2, 1.4*k), 17, 0x3E4454)
        elif kind == 'coach':
            box(0, 25, long, 19, c)
            box(-k, 26.4, long+2*k, 2.4, 0x3A4456)
            box(0, 12, long, 1.2, 0xE8C878)
            n = 5
            for i in range(n):
                on = chance(seed, i, 3) < .85
                box(long*(.05+.19*i), 21, long*.14, 7, GOLD if on else 0x2A3A50)
                if on and chance(seed, i, 4) < .5:
                    p.ellipse(x+long*(.12+.19*i), b-15.4*k, 1.7*k, 1.9*k, 0x6A4030)
        else:
            box(0, 20, long, 13, c)
            box(0, 21.6, long, 1.8, 0x4A2420)
            box(long*.34, 28, long*.3, 7, c)
            box(long*.31, 29.4, long*.36, 1.8, 0x4A2420)
            for q in (.12, .42, .7):
                box(long*q, 17.4 if q != .42 else 27, long*.14, 5, GOLD)
        for a in (.14, .28, .72, .86):
            self.wheel(p, x+long*a, b-2.8*k, 2.8*k, 0, spokes=0)

    def small(self, p, x, kind, color, seed):
        """The far line: 26 units an engine or car, seen across the lake."""
        k, b, long = self.k, p.h, round(UNITS[1]*4*self.k)-round(1.6*self.k)

        def box(a, y, w, h, c):
            p.rect(x+a*long, b-y*k, max(1, w*long), h*k, c)
        if kind == 'engine':
            box(.12, 8, .66, 5.4, 0x39566A)
            box(.12, 8, .66, 1, 0x6E94A8)
            box(.74, 11.6, .24, 9, 0x39566A)
            box(.71, 12.6, .3, 1.4, 0xC23A30)
            box(.79, 9.8, .13, 3.4, GOLD)
            box(.2, 12, .09, 4, 0x24384A)
            box(.17, 12.8, .15, 1.2, 0x24384A)
            box(.42, 9.4, .12, 2, 0xD9A650)
            box(.05, 7.6, .08, 2.4, 0xFFFBE0)
            p.poly([(x+.12*long, b-3*k), (x, b), (x+.14*long, b)], 0xC23A30)
            wheels = (.22, .4, .58, .82)
        else:
            c = mix((0x9A4A40, 0x3F6F8C, 0xB08A4A, 0x5E7A5A)[color % 4], 0x1E3A50, .25)
            box(0, 11, .96, 8.6, c)
            box(0, 11.8, .96, 1.2, mix(c, CREAM, .35))
            for i in range(4):
                box(.08+.22*i, 9, .14, 3.4, GOLD if chance(seed, i) < .8 else 0x24384A)
            if kind == 'last':
                box(.3, 14, .36, 3, c)
                box(.9, 9, .08, 2, 0xFF3A2A)
            wheels = (.18, .34, .64, .8)
        for a in wheels:
            p.ellipse(x+a*long, b-1.6*k, 1.6*k, 1.6*k, 0x161A24)

    # --- Frames -----------------------------------------------------------------------------------

    def draw(self, t, rates, tracks):
        c, k, w = self.canvas, self.k, self.w
        c.load(self.back)
        for x, y, b, phase, speed in self.stars:
            c.dot(x, y, 0xE4ECFF, b*(.66+.34*sin(t*speed+phase)))
        for x, y, i in self.houses:
            if (t*.05+chance(i, 2)) % 1 > .85:
                c.shine(x, y, 6*k, 6*k, 0xFFC060, .4)
            # Chimney smoke over the village.
            if i % 3 == 0:
                for q in range(3):
                    age = (t*.08+q/3+chance(i)) % 1
                    c.shine(x+(2+7*age)*k, y-(5+15*age)*k, (3+4*age)*k, (4+4*age)*k, 0x5A6E8A, .45*sin(age*math.pi))
        for track in tracks:
            track.scale = k
        far = tracks[1].train(t, w, rates[1])
        near = tracks[0].train(t, w, rates[0])
        self.water(c, t, far)
        if far:
            self.across(c, t, tracks[1], *far)
        self.signal(c, self.W-14*k, self.rail, near, t)
        self.signal(c, 10*k, self.deck, far, t)
        if self.station:
            for i, (x, y) in enumerate(self.panes):
                c.shine(x, y, 6*k, 7*k, 0xFFB050, .24+.07*sin(t*1.3+i*1.7))
        if near:
            self.passing(c, t, tracks[0], *near)
        if self.station:
            # The name is written last: steam drifts behind the board, never over its letters.
            c.put(*self.name, self.label, CREAM, BOARD)
        return c

    def signal(self, c, x, base, busy, t):
        """Red, and a lowered arm of light, while a train is on the line; green when it is clear."""
        k, col, row = self.k, int(x) >> 2, base//8-1
        tall = max(2, round(24*k/8))
        for j in range(tall):
            if 0 <= row-j < c.h:
                c.paper[row-j][col] = c.mean(col, row-j)
                c.rows[row-j][col], c.ink[row-j][col] = '│', 0x8A94A8
        top = row-tall
        if top >= 0:
            on = busy and int(t*2) & 1
            tone = (0xFF4A3A if on else 0x8A2A24) if busy else 0x4AF08A
            c.put(col-1, top, ' ● ' if busy else ' ○ ', tone, 0x141A26)
            if on or not busy:
                c.shine(x+2, top*8+4, 11*k, 11*k, tone, .5)

    def water(self, c, t, far):
        """The moon's path, small waves, and the lit windows of a train on the bridge."""
        k, W = self.k, self.W
        a, z = self.foot//8, self.shore//8
        mx = self.moon[0]
        for y in range(a, z):
            f = (y-a+.5)/max(1, z-a)
            reach = (7+26*f)*k
            for i in range(-int(reach//4), int(reach//4)+1):
                x = int(mx/4+i+1.4*sin(t*.9+y*1.7))
                if 0 <= x < c.w:
                    g = 1-abs(i*4)/reach
                    s = chance(x, y, int(t*3))
                    if s < .75*g:
                        c.put(x, y, '━' if s < .3*g else '─', mix(0x9ABEDC, 0xFFF4D0, g))
            for i in range(self.w//14):
                x = int((chance(i, y, 3)*self.w+t*(.7+.8*f)) % (self.w+6))-3
                glint = sin(t*(.8+chance(i, y))+i*2)
                if glint > .3:
                    for q in range(1+int(2*k)):
                        if 0 <= x+q < c.w and c.rows[y][x+q] in ' ▀':
                            c.put(x+q, y, '─', mix(c.mean(x+q, y), 0x8FC4DC, .45*glint))
        if far:
            head, cars = far
            unit = UNITS[1]*k
            for j in range(cars+1):
                x = W-(head-unit*j)*4-unit*4+UNITS[1]*2*k
                if -30*k < x < W+30*k:
                    for q in range(2):
                        y = self.foot+(6+15*q)*k
                        if y < self.shore:
                            c.shine(x+3*sin(t*1.3+q*2+j)*k, y, 11*k, 9*k, GOLD, (.34-.13*q))

    def across(self, c, t, track, head, cars):
        """Uploads leave to the left over the viaduct."""
        k, deck, unit = self.k, self.deck, UNITS[1]*4*self.k
        x = self.W-head*4-unit
        top = deck//8-math.ceil(15*k/8)
        for j in range(cars, -1, -1):
            a = x+j*unit
            if -unit-8 < a < self.W+8:
                kind = 'engine' if not j else 'last' if j == cars and cars > 2 else 'car'
                left = int(a)
                sprite = self.sprite(('far', kind, j % 4, j % 7), left, unit, math.ceil(15*k/8)*8,
                                     lambda p, q: self.small(p, q, kind, j, j % 7))
                c.stamp(sprite, left >> 2, top)
                c.shine(a+unit/2, deck-6*k, unit*.7, 11*k, GOLD, .13)
        c.shine(x-6*k, deck-6*k, 24*k, 9*k, 0xFFE9B0, .5)
        speed = track.speeds[1]*k*4
        self.steam(c, t, 14, lambda born: self.W-(born-track.departure)*speed+.24*unit, deck-14*k, .62)

    def passing(self, c, t, track, head, cars):
        """Downloads arrive from the left on the near line. The head of a train is the engine's cow-catcher."""
        k, rail, unit = self.k, self.rail, UNITS[0]*4*self.k
        nose = (head+UNITS[0]*k)*4
        x = nose-64*k
        seed = int(track.departure*7) if track.departure else 0
        kinds = FREIGHT if cars > 3 else ('coach',)
        c.shine(nose+30*k, rail-12*k, 46*k, 13*k, 0xFFE9B0, .34)
        c.shine(nose+16*k, rail+k, 34*k, 6*k, 0xFFE9B0, .4)
        tall = math.ceil(33*k/8)*8
        for j in range(cars):
            a = x-unit*(j+1)
            if not -unit-8 < a < self.W+8:
                continue
            kind = 'caboose' if j == cars-1 and cars > 2 else kinds[int(chance(j, seed)*len(kinds))]
            color = int(chance(j, seed, 2)*4)
            left = int(a)
            sprite = self.sprite((kind, color, j % 5), left-round(4*k), unit+8*k, tall,
                                 lambda p, q: self.car(p, q+round(4*k), kind, color, j % 5, j == cars-1))
            c.stamp(sprite, left-round(4*k) >> 2, (rail-tall)//8)
            if kind == 'coach':
                c.shine(a+unit/2, rail+2*k, unit*.6, 7*k, GOLD, .4)
            elif kind == 'caboose':
                c.shine(a+2*k, rail-14*k, 7*k, 8*k, 0xFF3A2A, .9 if int(t*2) & 1 else .3)
        turn = int(t*9) % 8
        left = int(x)
        c.stamp(self.sprite(('engine', turn), left, 66*k, tall, lambda p, q: self.engine(p, q, turn)), left >> 2, (rail-tall)//8)
        c.shine(x+25*k, rail-18*k, 13*k, 11*k, 0xFF9A3A, .32+.12*sin(t*9))
        c.shine(x+59*k, rail-19*k, 8*k, 8*k, 0xFFF0C0, 1.1)
        c.shine(x+24*k, rail-3*k, 9*k, 6*k, 0xFF6A1C, .5+.2*sin(t*11))
        speed = track.speeds[0]*k*4
        self.steam(c, t, 20, lambda born: (born-track.departure)*speed-64*k+52.6*k, rail-34*k, 1)

    def steam(self, c, t, count, stack, y, size):
        """Each puff stays where it left the stack and climbs as the engine pulls away."""
        k = self.k
        for n in range(count, -1, -1):
            born = (int(t*4)-n)/4
            age = t-born
            f = age*4/count
            if age < 0 or f >= 1:
                continue
            x = stack(born)+sin(n*2.4)*2*k*f
            r = (4.5+13*f**.7)*k*size
            c.shine(x, y-(3+age*11*size)*k, r*1.15, r, 0x9FB2CC, .62*(1-f)**1.2)
