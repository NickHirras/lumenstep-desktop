# SPDX-License-Identifier: GPL-2.0-or-later
"""After Hours, campfire and Christmas: a clearing in the pines where each connected agent has a seat."""
import math
import random

from console_ambient_fire import Fire, log, pile
from console_pixels import HOLE, Light, Plate, Sprite, chance, encode, luma, mix, noise, scale, smooth

sin, cos, tau, pi = math.sin, math.cos, math.tau, math.pi
LEVELS = 6
ACCENTS = {'claude': 0xE8875F, 'codex': 0x4FD0B4, 'antigravity': 0x6AA8FF, 'grok': 0xD4D7DE, 'copilot': 0xAE8CF5,
           'local': 0xA8D67A, 'ollama': 0xDDBB88}
SPARE = (0xF48FC0, 0xF5D042, 0x35C8E0, 0xEB5A9A, 0x7FD67F, 0xAFAAF8, 0xF29A8A, 0x86EFA8)
CODE = '{}<>/;=01()[]'
SKIN = (0xF2C49C, 0xC98A5C, 0xE8B088, 0x8E5A3C, 0xD9A074)
BULBS = (0xFF4A4A, 0x5AE06A, 0xFFD24A, 0x4ACBFF, 0xF06AF0, 0xFF9A3A)


class Camper:
    """Who sits at the fire. state is 'wait', 'work' or 'idle'; count is how many tasks."""
    def __init__(self, tag, ink, state='idle', count=0):
        self.tag, self.ink, self.state, self.count = tag, ink, state, count


def accent(ident, index):
    return ACCENTS.get(ident, SPARE[index % len(SPARE)])


class Camp:
    rate = 10

    def __init__(self, w, h, snow):
        self.w, self.h, self.snow = w, h, snow
        if snow:
            self.rate = 8               # snow, lights and the northern lights cost more, and none of them hurries
        self.W, self.H = W, H = w*4, h*8
        self.k = k = H/192
        self.cx = W//8*4
        self.edge = round(H*.70/8)*8             # where the trees meet the clearing
        self.base = min(H-24, round(H*.825/8)*8)  # where the fire stands
        self.half = min(H*.27, W*.13)           # half the width of the logs
        self.last, self.level, self.heat = 0, 2, .5
        self.plate = Plate(W, H, 0)
        self.trees, self.lights = [], []
        self.land()
        back = encode(self.plate)
        light, flicker = Light(w, h), Light(w, h)
        flicker.fall(self.glow)
        light.flood(1, 1, 1)
        whole = light.plus(flicker, .9)
        calm = back.under(whole)
        reach = H*.9
        soft = Light(w, h)
        soft.rows = [[tuple(v*smooth(1, .5, math.hypot((x*4+2-self.cx)/reach, (y*4+2-self.base)/(H*.7))) for v in p)
                      for x, p in enumerate(row)] for y, row in enumerate(flicker.rows)]
        area = int((self.cx-reach)/4), 0, int((self.cx+reach)/4)+1, h
        self.levels = [back.under(whole.plus(soft, .13*(i-2)), out=calm.copy(), area=area) for i in range(LEVELS)]
        self.stars = self.sky(back)
        cols, rows = max(7, round(self.half*2.9/4)) | 1, max(4, round(self.base/8*.86))
        self.fire = Fire(cols, rows, .66, .07, 700, seed=5)
        self.fire_at = self.cx//4-cols//2, self.base//8-rows+1
        self.logs()
        self.figures, self.props = {}, {}
        self.canvas = back.copy()
        rng = random.Random(8)
        self.flakes = [(rng.random()*W, rng.random()*H, rng.choice((1, 1, 2, 3)), rng.random()*9)
                       for _ in range(w*h//(18 if snow else 999999))]

    # --- The clearing ---------------------------------------------------------------------

    def land(self):
        p, k, W, H, edge, snow = self.plate, self.k, self.W, self.H, self.edge, self.snow
        top, low = (0x050B1E, 0x1B3358) if snow else (0x040716, 0x15233F)
        for y in range(0, edge, 4):
            p.rect(0, y, W, 4, mix(top, low, (y/edge)**1.5))
        mx, my, r = self.moon = W*.8, max(26*k, H*.15), 9*k
        p.ellipse(mx, my, r, r, 0xF4EED2)
        p.ellipse(mx+r*.5, my-r*.18, r*.88, r*.88, mix(top, low, (my/edge)**1.5))
        # Two ranges with snow on them.
        for n, (level, swing, body, cap) in enumerate(((.50, .26, 0x18264A, 0x6E86B4), (.60, .18, 0x111C38, 0x4E6694))):
            line = [edge*(level+.12)-swing*edge*self.peaks(x/k, 21+n*7) for x in range(W)]
            for x, y in enumerate(line):
                top_y = int(y)
                deep = max(0, edge*(level+.03)-y)*(.35+.5*noise(x/k*.12, 3, n))+(noise(x/k*.45, 8, n)-.35)*7*k
                slope = line[min(W-1, x+3)]-line[max(0, x-3)]
                for yy in range(max(0, top_y), edge):
                    p.px[yy][x] = (cap if slope < 0 else scale(cap, .72)) if yy < y+deep else body
        rng = random.Random(4)
        # Three ranks of pines. The nearest frame the clearing.
        for rank, (tall, color, gap) in enumerate(((.17, 0x0F1C2C, 5), (.27, 0x0D1A20, 8), (.5, 0x0A1614, 17))):
            x = -rng.random()*20*k
            row = []
            while x < W+16*k:
                away = abs(x-self.cx)/(W/2)
                if rank < 2 or away > .55 and abs(x-self.cx) > self.half+56*k:
                    high = H*tall*rng.uniform(.72, 1.2)*(.62+.6*min(1.1, away))
                    row.append((x, edge+(1+2*rank)*k, high, rng.randrange(99)))
                x += gap*k*rng.uniform(1, 2.1)
            for x, base, high, seed in row:
                self.pine(x, base, high, color, seed, rank)
            self.trees = row
        # The ground.
        n = H-edge
        for y in range(edge, H, 4):
            f = (y-edge)/n
            for x in range(0, W, 4):
                v = noise(x/(9+26*f)/k*1.4, y/(4*k), 3)
                if snow:
                    c = mix(0x33496E, 0x5C769E, round((.25+.6*v)*6)/6)
                else:
                    c = mix(0x15171B, 0x272119, round(v*4)/4)
                p.rect(x, y, 4, 4, c)
        if snow:
            for i in range(9):
                x, y = W*chance(i, 5), edge+n*(.1+.8*chance(i, 6))
                p.ellipse(x, y, 40*k*(.5+chance(i, 7)), 3*k, 0x6A84AC)
            self.festive_land()
        else:
            for i in range(W//9):
                x, y = W*chance(i, 5), edge+n*(.06+.9*chance(i, 6)**1.4)
                for j in (-1, 0, 1):
                    p.line(x+j*1.6*k, y, x+j*3*k, y-(3+3*chance(i, j, 7))*k, (0x24361F, 0x2C3E24, 0x1C2C1C)[i % 3])
        # Scorched earth and a ring of stones, the far half behind the fire.
        p.ellipse(self.cx, self.base+3*k, self.half*1.32, 8.5*k, 0x171310)
        self.ring(p, 1)

    @staticmethod
    def peaks(x, seed):
        out, amp, f = 0, .55, .011
        for i in range(4):
            out += amp*(1-abs(sin(x*f+chance(seed, i)*6.3)))
            amp, f = amp*.42, f*2.3
        return out

    def pine(self, x, base, high, color, seed, rank):
        """Sawtooth boughs, brighter on the side that faces the fire."""
        p, k = self.plate, self.k
        half, tiers = high*.23, 5+rank*2
        facing = 1 if x < self.cx else -1
        warm = mix(color, 0x3C3A26, .55 if rank else .3)
        cold = mix(color, 0x4C6A9A if self.snow else 0x2C4058, .4)
        p.rect(x-high*.018, base-high*.12, max(1, high*.036), high*.12, scale(color, .7))
        y0 = int(base-high)
        for y in range(max(0, y0), int(base-high*.07)):
            f = (y-y0)/(high*.93)
            tier = f*tiers % 1
            reach = half*(f*.86+.08)*(.55+.55*tier)*(1+.12*(chance(y//2, seed)-.5))
            p.span(y, x-reach, x+reach, color)
            lit = reach*(.5-.32*tier)
            a, b = (x+reach*.3, x+reach) if facing > 0 else (x-reach, x-reach*.3)
            if tier > .45 and rank:
                p.span(y, a, b, warm)
            if self.snow and tier < .34:
                p.span(y, x-reach*.92, x+reach*.92, 0x8AA2C8 if rank == 2 else 0x5C7298 if rank else 0x3A4E74)
            elif rank == 2 and tier < .16:
                a, b = (x-reach, x-reach*.2) if facing > 0 else (x+reach*.2, x+reach)
                p.span(y, a, b, cold)

    def festive_land(self):
        """Two dressed trees, presents and a snowman."""
        p, k = self.plate, self.k
        self.dressed = []
        for side in (-1, 1):
            near = [t for t in self.trees if (t[0]-self.cx)*side > 0 and 16*k < t[0] < self.W-16*k]
            if near:
                self.dressed.append(min(near, key=lambda t: abs(t[0]-self.cx)))
        for x, base, high, seed in self.dressed:
            for i in range(int(high/k/3.6)):
                f = .1+.82*chance(seed, i, 1)
                reach = high*.23*(f*.86+.08)*.82
                self.lights.append((x+reach*(chance(seed, i, 2)*2-1), base-high+f*high*.93, i))
            self.lights.append((x, base-high-k, -1))
            for i, (dx, w, h, c, bow) in enumerate(((-13, 11, 9, 0xC23A3A, 0xF6D66A), (0, 9, 6, 0x3F8A56, 0xF2F2F2), (10, 12, 11, 0x3A62B0, 0xFFC23A))):
                a, b = x+(dx-w/2)*k, base+(5+i % 2*3)*k
                p.rect(a, b-h*k, w*k, h*k, c)
                p.rect(a, b-h*k, w*k, 1.6*k, mix(c, 0xFFFFFF, .25))
                p.rect(a+w*k*.42, b-h*k, 1.8*k, h*k, bow)
                p.ellipse(a+w*k*.36, b-(h+1.3)*k, 2*k, 1.4*k, bow)
                p.ellipse(a+w*k*.62, b-(h+1.3)*k, 2*k, 1.4*k, bow)

    def snowman(self, p, x, y):
        k = self.k
        for dy, r, c in ((9, 10.5, 0xB9CBE6), (24, 7.6, 0xCBDAF0), (35, 5.6, 0xDCE8F8)):
            p.ellipse(x, y-dy*k, r*k, r*.95*k, c)
            p.ellipse(x+r*.28*k, y-(dy+r*.2)*k, r*.62*k, r*.6*k, mix(c, 0xFFFFFF, .5))
        p.rect(x-6*k, y-41*k, 12*k, 1.8*k, 0x2A2A38)
        p.rect(x-3.8*k, y-49*k, 7.6*k, 8*k, 0x2A2A38)
        p.rect(x-3.8*k, y-43.4*k, 7.6*k, 1.8*k, 0xC23A3A)
        for a in (-2, 2):
            p.ellipse(x+(a+1)*k, y-36.4*k, .9*k, .9*k, 0x1C1C28)
        p.poly([(x+k, y-34.8*k), (x+9*k, y-33.6*k), (x+k, y-33*k)], 0xF08A34)
        p.poly([(x-6*k, y-31*k), (x+6.4*k, y-31*k), (x+6*k, y-28.4*k), (x-6*k, y-28.4*k)], 0xC23A3A)
        p.rect(x+2.6*k, y-29*k, 3*k, 9*k, 0xA22E30)
        for q in (18, 23, 27):
            p.ellipse(x+1.4*k, y-q*k, .9*k, .9*k, 0x1C1C28)
        for s in (-1, 1):
            p.line(x+s*7*k, y-25*k, x+s*15*k, y-32*k, 0x5A3A24, max(1, 1.2*k))
            p.line(x+s*12.6*k, y-30*k, x+s*16*k, y-29*k, 0x5A3A24, max(1, k))

    def ring(self, p, far, left=0, top=0):
        k, rng = self.k, random.Random(12+far)
        n = 7
        for i in range(n):
            a = pi*(i+.5)/n+(pi if far else 0)
            x, y = self.cx-left+cos(a)*self.half*1.24, self.base-top+4*k+sin(a)*8*k
            w, h = rng.uniform(5.4, 7.4)*k, rng.uniform(3.4, 4.6)*k
            c = (0x5A5250, 0x4C4648, 0x625650)[i % 3]
            p.ellipse(x, y, w, h, scale(c, .5))
            toward = -1 if x > self.cx-left else 1
            p.ellipse(x+toward*w*.14, y-h*.2, w*.78, h*.7, c)
            p.ellipse(x+toward*w*.3, y-h*.38, w*.42, h*.36, mix(c, 0xFFB070, .45))

    def glow(self, x, y):
        """How the fire lights the land, as a multiple of the night."""
        dx, dy = abs(x-self.cx)/self.H, (y-self.base)/self.H
        if y >= self.edge:
            f = (3 if self.snow else 9)*math.exp(-math.hypot(dx, dy*2.4)*3.4)
            return f, f*(.42 if self.snow else .46), f*(.02 if self.snow else .1)
        f = 4.2*math.exp(-math.hypot(dx, dy*1.15)*4.4)
        return f, f*.42, f*.1

    def sky(self, back):
        rng, out = random.Random(73), []
        for i in range(self.w*self.edge//8//11):
            x, y = int(rng.random()*self.W), int(rng.random()*self.edge*.72)
            if self.plate.px[y][x] == self.plate.px[y//4*4][0] and self.plate.px[min(self.H-1, y+5)][x] in (self.plate.px[min(self.H-1, y+5)//4*4][0],):
                if math.dist((x, y), self.moon[:2]) > self.moon[2]*2:
                    out.append((x, y, rng.uniform(.25, 1), rng.random()*6, rng.uniform(.5, 2.4)))
        return out

    def logs(self):
        """What stands in front of the flames."""
        k = self.k
        high, wide = max(3, round(30*k/8)), int(self.half*3.1/4)
        self.logs_at = self.cx//4-wide//2, self.base//8-high+max(2, round(14*k/8))
        left, top = self.logs_at[0]*4, self.logs_at[1]*8
        p, coals = Plate(wide*4, high*8), []
        r = max(2.4, 5.6*k)
        pile(p, self.cx-left, self.base-top, self.half, r, coals)
        self.ring(p, 0, left, top)
        cells = {}
        for x, y, near in coals:
            key = int(x)//4, int(y)//8
            cells[key] = cells.get(key, 0)+near
        self.embers = [(self.logs_at[0]+x, self.logs_at[1]+y, min(1, n/9), chance(x, y)*6) for (x, y), n in cells.items() if n > 2]
        self.stack = [Sprite(encode(tinted(p, .5+.13*i))) for i in range(LEVELS)]

    # --- People ---------------------------------------------------------------------------

    def seats(self, n):
        """Where everyone sits: big figures if they all fit, smaller ones if not, the rest in the tent."""
        near = self.half*1.32
        for size in (1, .84, .7):
            size *= self.k*1.06
            need = max(7, math.ceil(31*size/4))
            first = math.ceil((near+18*size)/4)
            span = self.cx//4-first-math.ceil(12*size/4)
            per = span//need+1 if span >= 0 else 0
            if 2*per >= n:
                break
        shown = n if n <= 2*per else max(0, 2*per-1)
        each = (shown+1)//2
        slot = need if each < 2 else max(need, min(round(need*1.45), span//(each-1)))
        places = [(self.cx//4+(-1, 1)[i % 2]*(first+i//2*slot), (-1, 1)[i % 2], i//2) for i in range(shown)]
        tent = self.cx//4+first+(per-1)*slot if shown < n and per else None
        return size, slot, places, tent

    def figure(self, who, pose, size, side, k, step, i):
        """A seated camper as a sprite. Drawn facing right, turned round for the far side of the fire."""
        key = who.ink, pose, round(size, 2), side, min(k, 3), step, i % 5
        if key not in self.figures:
            if len(self.figures) > 300:
                self.figures.clear()
            wide, tall = math.ceil(46*size/4), math.ceil(58*size/8)
            p = Plate(wide*4, tall*8)
            s, x, y = size, p.w/2-3*size, p.h-2*size
            c, skin = who.ink, SKIN[i % 5]
            low, high, jeans = scale(c, .6), mix(c, 0xFFF4D8, .3), (0x3C4A6E, 0x4A4458, 0x3A5058)[i % 3]

            def at(points):
                return [(x+a*s, y-b*s) for a, b in points]

            def oval(a, b, rx, ry, c):
                p.ellipse(x+a*s, y-b*s, rx*s, ry*s, c)
            # The log they sit on.
            log(p, x+13*s, y-4.4*s, x-15*s, y-4.4*s, 4.6*s, 7+i % 5)
            asleep, up = pose == 'sleep', step*.6
            lean = 2 if asleep else 0
            # Back leg, body, hood, face.
            p.poly(at(((0, 13), (10, 14), (13, 11), (12, 1), (8, 1), (8, 8), (0, 7))), scale(jeans, .7))
            p.poly(at(((-9, 8), (-10, 17), (-7+lean, 27+up), (3+lean, 28+up), (6, 19), (6, 8))), c)
            p.poly(at(((-9, 8), (-10, 17), (-7+lean, 27+up), (-4+lean, 27+up), (-6, 16), (-5, 8))), low)
            p.poly(at(((2+lean, 27+up), (4+lean, 26+up), (6, 19), (6, 9), (4, 9), (4, 18))), high)
            hx, hy = -.5+lean*1.6, 34+up-lean*1.2
            oval(hx-1, hy, 8.4, 8.6, c)
            oval(hx-3, hy-.4, 5.8, 7.4, low)
            oval(hx+2, hy-.4, 6.2, 6.4, skin)
            oval(hx+4, hy-1.2, 4.4, 4.8, mix(skin, 0xFFE8B8, .4))
            p.poly(at(((hx-6, hy+4), (hx-1, hy+8.8), (hx+5, hy+6.4), (hx+3.6, hy+3.6), (hx-2, hy+4.6))), c)
            eye = max(1, .9*s)
            if asleep or pose.endswith('blink'):
                for q in (2.4, 6):
                    p.rect(x+(hx+q-.9)*s, y-(hy+.2)*s, max(2, 2*s), max(1, .7*s), 0x2A1A18)
            else:
                for q in (2.6, 6.2):
                    p.rect(x+(hx+q-.5)*s, y-(hy+1.6)*s, max(eye, 1.3*s), max(2, 2.4*s), 0x1C1218)
            if pose.startswith('wait'):
                oval(hx+5, hy-3.6, 1.1, 1.2, 0x6A2A22)
            else:
                p.rect(x+(hx+3.6)*s, y-(hy-3)*s, 2.4*s, max(1, .6*s), 0x9A5040)
            if self.snow:
                p.poly(at(((hx-8.4, hy+3.4), (hx-5, hy+13), (hx-11, hy+15), (hx+1, hy+12), (hx+8.4, hy+3.4))), 0xD0302E)
                p.poly(at(((hx-8.6, hy+5.4), (hx+8.4, hy+5.2), (hx+8.2, hy+2.6), (hx-8.6, hy+2.8))), 0xF4F0EA)
                oval(hx-11, hy+14.6, 2.3, 2.3, 0xF4F0EA)
            # Front leg.
            p.poly(at(((-3, 13), (11, 15), (15, 12), (14.4, 2), (10, 2), (10, 9.6), (-4, 7))), jeans)
            p.poly(at(((9.4, 0), (9.4, 3), (14.6, 3), (18.4, .4), (18.4, -.6), (9.4, -.6))), 0x5A3A28)
            arm = max(2, 3.6*s)

            def sleeve(points, end=True):
                spots = at(points)
                for a, b in zip(spots, spots[1:]):
                    p.line(*a, *b, mix(c, low, .35), arm)
                if end:
                    p.ellipse(*spots[-1], 1.9*s, 1.9*s, skin)
            if pose.startswith('work'):
                p.poly(at(((7, 15.4), (18, 15.4), (18, 14), (7, 14))), 0xAEB6C4)
                p.poly(at(((17, 15), (22, 26), (23.4, 25.6), (18.6, 14))), 0x8A93A6)
                p.poly(at(((16.6, 15.6), (21.4, 26), (22.2, 25.6), (17.6, 15.2))), 0x9FF0FF)
                sleeve(((-1, 24), (2, 17), (10+step, 16.6)))
            elif pose.startswith('wait'):
                sleeve(((0, 24), (8, 28), (12, 38+step)))
                self.lantern(p, x+14*s, y-(37+step)*s, s)
            elif pose.startswith('roast'):
                a, b = at(((11, 19), (27, 25+step*.6)))
                p.line(*a, *b, 0xB08050, max(1, s))
                p.ellipse(*b, 2.7*s, 2.2*s, 0xFFF2DC)
                p.ellipse(b[0]+s, b[1]+.8*s, 1.5*s, 1.2*s, 0xD99A58)
                sleeve(((-1, 24), (3, 18), (11, 19)))
            elif pose.startswith('mug'):
                p.rect(x+9*s, y-22*s, 5*s, 5.6*s, 0xE8E4DA)
                p.rect(x+13.4*s, y-20.6*s, 2*s, 2.6*s, 0xE8E4DA)
                p.rect(x+9*s, y-19.4*s, 5*s, 1.4*s, 0xC8503C)
                sleeve(((-1, 24), (2, 17), (9.6, 19)))
            else:
                sleeve(((-1, 23), (3, 16), (8, 14.6)))
            # The fire lights the side that faces it.
            far = (1.08, .92, .8, .7)[min(k, 3)]
            for line in p.px:
                for z in range(p.w//4):
                    f = far*(.44+.72*smooth(.1, .72, z*4/p.w))
                    for q in range(z*4, z*4+4):
                        if line[q] != HOLE and line[q] != 0x9FF0FF:
                            line[q] = shaded(line[q], round(f*9)/9)
            if side > 0:
                p.px = [line[::-1] for line in p.px]
            self.figures[key] = Sprite(encode(p))
        return self.figures[key]

    @staticmethod
    def lantern(p, x, y, s):
        p.line(x, y-s, x, y+1.6*s, 0x4A4038, max(1, .8*s))
        p.rect(x-3*s, y+1.4*s, 6*s, 1.6*s, 0x5A4C40)
        p.rect(x-2.6*s, y+3*s, 5.2*s, 6*s, 0xFFE28A)
        p.rect(x-3*s, y+9*s, 6*s, 1.6*s, 0x5A4C40)

    def person(self, c, t, who, x, side, k, size, slot, i):
        idle = int(chance(i, int(t/23+i*.37), 3)*4)
        pose = {'work': 'work', 'wait': 'wait'}.get(who.state) or ('roast', 'mug', 'sleep', 'mug')[idle if idle or not k else 1]
        if pose != 'sleep' and (t*.9+i*1.7) % 5 < .2:
            pose += 'blink'
        step = int(t*(2.6 if who.state == 'work' else 1.6 if who.state == 'wait' else .8)+i*.6) & 1
        sprite = self.figure(who, pose, size, side, k, step, i)
        feet = min(self.h-2, (self.base+round(6*self.k))//8+(1 if k & 1 else 0))
        turn = -side                    # which way they face
        c.stamp(sprite, x-sprite.w//2, feet-sprite.h+1)
        px, py = x*4+2, feet*8+8
        if who.state == 'work':
            c.shine(px+turn*13*size, py-26*size, 17*size, 17*size, 0x3FB8D8, .3 if self.snow else .42)
            for n in range(3):
                age = (t*.32+n/3+i*.21) % 1
                a, b = x+(n-1)*2+round(1.4*sin(t+n+i))+turn, (py-48*size)/8-age*max(3, 26*size/8)
                if age < .92:
                    self.glyph(c, a, int(b), CODE[int(chance(int(t*.32+n/3+i*.21), n, i)*len(CODE))], mix(who.ink, 0xFFFFFF, .25), 1-age)
        elif who.state == 'wait':
            c.shine(px+turn*11*size, py-34*size, 26*size, 26*size, 0xFFB040, .42+.06*sin(t*3+i))
            a, b = x, max(2, int((py-50*size)/8)-1)
            bright = 0xFFD84A if int(t*2+i) & 1 else 0xFFEFA0
            c.put(a-1, b, ' ? ', 0x201400, bright)
            c.put(a, b+1, '▼', bright)
        elif pose.startswith('mug'):
            for n in range(3):
                age = (t*.3+n/3+i*.2) % 1
                c.shine(px+turn*(9+1.5*sin(age*7+n))*size, py-(27+age*14)*size, 3.4*size, 4*size, 0x9A9AA8, .5*(1-age))
        elif pose == 'sleep':
            for n in range(2):
                age = (t*.25+n/2+i*.2) % 1
                self.glyph(c, x-turn*(1+int(age*3)), int((py-44*size)/8-age*3), 'zZ'[n], 0xC8D4F0, 1-age)

    @staticmethod
    def glyph(c, x, y, ch, ink, k):
        if 0 <= x < c.w and 0 < y < c.h:
            c.put(x, y, ch, mix(c.mean(x, y), ink, min(1, k*1.6)))

    def tag(self, c, x, y, who, slot):
        """A name tag. Its first mark says the state, so color is never needed to read it."""
        if not who.tag:
            return
        mark = {'wait': '?', 'work': '▸'}.get(who.state, '·')
        count = f' ×{who.count}' if who.count > 1 else ''
        name = who.tag[:max(3, 2*slot-6-len(count))]
        text = f' {mark} {name}{count} '
        x = max(0, min(self.w-len(text), x-len(text)//2))
        if who.state == 'wait':
            c.put(x, y, text, 0x1C1200, 0xFFCB45)
        else:
            c.put(x, y, text, who.ink if luma(who.ink) > .4 else mix(who.ink, 0xFFFFFF, .3), 0x10131C)

    def draw(self, t, campers):
        c, k, w, h = self.canvas, self.k, self.w, self.h
        dt, self.last = t-self.last, t
        heat = min(1, .26+.16*sum(who.state == 'work' for who in campers))
        if t and dt:
            self.fire.advance(dt if 0 < dt < 1 else 1/self.rate, heat)
        elif heat != self.heat:
            self.fire.settle(heat)
        self.heat = heat
        want = (self.fire.flicker-.5)/.9*(LEVELS-1)
        if abs(want-self.level) > .7:
            self.level = min(LEVELS-1, max(0, round(want)))
        c.load(self.levels[self.level])
        if self.snow:
            self.northern(c, t)
        for x, y, b, phase, speed in self.stars:
            c.dot(x, y, 0xDCE6FF, b*(.66+.34*sin(t*speed+phase)))
        self.shooting(c, t)
        if self.snow:
            self.festive(c, t)
        else:
            self.fireflies(c, t)
        # Smoke leans with the wind and thins as it climbs.
        top = self.base-self.fire.rows*8*.62
        for i in range(6):
            age = (t*.07+i/6) % 1
            c.shine(self.cx+(sin(i*1.9+t*.33)*9*age+30*age*age)*k, top-age*(top-8*k), (7+18*age)*k, (8+14*age)*k, 0x3A3A48, .5*sin(age*pi))
        self.fire.draw(c, *self.fire_at)
        c.stamp(self.stack[self.level], *self.logs_at)
        for x, y, near, phase in self.embers:
            f = near*(.6+.4*sin(t*(.8+phase*.2)+phase*7))
            if 0 <= x < w and 0 <= y < h:
                add = round(f*7)/10
                c.ink[y][x], c.paper[y][x] = mix(c.ink[y][x], 0xFF9A2C, add), mix(c.paper[y][x], 0xE8400C, add*.2)
        c.shine(self.cx, self.base, self.half*1.5, 13*k, 0xFF6A1C, .22+.03*self.level)
        size, slot, places, tent = self.seats(len(campers))
        for i in sorted(range(len(places)), key=lambda i: places[i][2] & 1):
            x, side, n = places[i]
            self.person(c, t, campers[i], x, side, n, size, slot, i)
        low = min(h-3, (self.base+round(6*k))//8+2)
        if tent is not None:
            self.shelter(c, t, tent, campers[len(places):], size, low)
        self.visitor(c, t)
        for x, y, layer, phase in self.flakes:
            a, b = (x+sin(t*(.3+.2*layer)+phase)*5*k+t*(1.6+1.6*layer)*k) % self.W, (y+t*(5, 9, 14)[layer-1]*k) % self.H
            c.dot(a, b, (0x8FA6CC, 0xC4D4EE, 0xFFFFFF)[layer-1])
        for (x, side, n), who in zip(places, campers):
            self.tag(c, x, low+(n & 1 if low+1 < h-1 else 0), who, slot)
        return c

    # --- Around the fire --------------------------------------------------------------------

    def shelter(self, c, t, x, rest, size, low):
        """The tent keeps everyone who does not fit at the fire."""
        waiting = any(who.state == 'wait' for who in rest)
        key = 'tent', waiting
        if key not in self.props:
            s = size
            p = Plate(math.ceil(48*s/4)*4, math.ceil(42*s/8)*8)
            m, b = p.w/2, p.h
            p.poly([(m-22*s, b), (m, b-36*s), (m+22*s, b)], 0x5C7A4E)
            p.poly([(m, b-36*s), (m+22*s, b), (m+9*s, b)], 0x3E5638)
            p.poly([(m-22*s, b), (m, b-36*s), (m-9*s, b)], 0x86A468)
            p.poly([(m-9*s, b), (m, b-28*s), (m+9*s, b)], 0xFFC04A if waiting else 0x8A5A2A)
            p.poly([(m-2*s, b), (m, b-26*s), (m+6*s, b)], 0xFFE08A if waiting else 0x4A2E1A)
            p.line(m, b-40*s, m, b-34*s, 0x8A6A4A, max(1, s))
            self.props[key] = Sprite(encode(p))
        sprite = self.props[key]
        c.stamp(sprite, x-sprite.w//2, low-sprite.h)
        text = f' +{len(rest)} '
        c.put(x-len(text)//2, low, text, 0x1C1200 if waiting else 0xE8E0D0, 0xFFCB45 if waiting else 0x10131C)

    def fireflies(self, c, t):
        for i in range(9):
            x = self.W*(chance(i, 31)*.3+(0 if i & 1 else .7))+9*sin(t*.31+i*2)*self.k
            y = self.edge+(chance(i, 32)*30-14+5*sin(t*.23+i))*self.k
            glow = sin(t*(.9+.2*i)+i*2.2)
            if glow > .1:
                c.shine(x, y, 5*self.k+2, 5*self.k+3, 0xB8E04A, .8*glow)

    def shooting(self, c, t):
        """One falls now and then, never from the same place."""
        age, n = t % 37-9, int(t//37)
        if 0 < age < 1.2:
            x, y = self.W*(.1+.5*chance(n, 1)), self.edge*(.06+.25*chance(n, 2))
            for i in range(22):
                a = age*150*self.k-i*1.9*self.k
                if a > 0:
                    c.dot(x+a, y+a*.28, mix(0x8FA6E0, 0xFFFFFF, 1-i/22), (1-i/22)*(1.2-age))

    def visitor(self, c, t):
        """Something small crosses the clearing every minute and a half."""
        age, k = t % 89-44, self.k
        if not 0 < age < 13:
            return
        frame = int(t*6) & 1
        if ('fox', frame) not in self.props:
            p = Plate(math.ceil(34*k/4)*4, math.ceil(16*k/8)*8)
            b = p.h
            for i, x in enumerate((11, 14, 21, 24)):
                a = (2.2 if (i+frame) & 1 else -1.6)*k
                p.line(x*k, b-6*k, x*k+a, b-1, 0x3A2420, max(1, 1.5*k))
            p.poly([(0, b-9*k), (5*k, b-12*k), (11*k, b-9*k), (10*k, b-5.4*k), (4*k, b-6*k)], 0xC8622C)
            p.poly([(0, b-9*k), (4*k, b-11.4*k), (3.6*k, b-6.4*k)], 0xF0E4D8)
            p.ellipse(17*k, b-8*k, 9*k, 3.6*k, 0xD87238)
            p.poly([(23*k, b-8*k), (25*k, b-15*k), (27*k, b-12*k), (29*k, b-14.6*k), (29.6*k, b-10*k), (33.6*k, b-7.6*k), (27*k, b-6*k)], 0xE8823E)
            p.poly([(28*k, b-7*k), (33.6*k, b-7.6*k), (27*k, b-6*k)], 0xF0E4D8)
            p.rect(29*k, b-10*k, max(1, k), max(1, k), 0x1C1010)
            self.props['fox', frame] = Sprite(encode(tinted(p, .6)))
        sprite = self.props['fox', frame]
        c.stamp(sprite, int(age*(self.w+2*sprite.w)/13)-sprite.w, min(self.h-1, self.edge//8+1)-sprite.h+1)

    def festive(self, c, t):
        k = self.k
        for x, y, i in self.lights:
            if i < 0:
                c.shine(x, y, 9*k+2, 9*k+3, 0xFFE07A, 1+.2*sin(t*3))
            elif (t*.8+i*.37) % 3 > .5:
                c.shine(x, y, max(3, 2.6*k), max(4.6, 3*k), BULBS[(i+int(t*.5+i*.3)) % 6], .95, 1)
        if self.w >= 64:
            if 'snowman' not in self.props:
                p = Plate(math.ceil(36*k/4)*4, math.ceil(50*k/8)*8)
                self.snowman(p, 17*k, p.h)
                self.props['snowman'] = Sprite(encode(tinted(p, .8)))
            c.stamp(self.props['snowman'], max(0, round(3*k)), self.edge//8+2-self.props['snowman'].h)
        self.sleigh(c, t)

    aurora = None

    def northern(self, c, t):
        """Northern lights over the sky. They drift slowly, so the sky under them is good for a few frames:
        it is kept for each brightness of the fire, and the stars come out on top of it."""
        if self.aurora is None or not 0 <= t-self.aurora[0] < .3:
            self.aurora = t, self.curtain(t), {}
        _, cells, skies = self.aurora
        sky = skies.get(self.level)
        if sky is None:
            touched = sorted({j for j, x, tone, f in cells})
            sky = skies[self.level] = {j: (c.rows[j][:], c.ink[j][:], c.paper[j][:]) for j in touched}
            for j, x, tone, f in cells:
                rows, inks, papers = sky[j]
                g = rows[x]
                if g == '▀' or g == ' ':
                    papers[x] = mix(papers[x], tone, f)
                    if g != ' ':
                        inks[x] = mix(inks[x], tone, f)
        for j, (rows, inks, papers) in sky.items():
            c.rows[j][:], c.ink[j][:], c.paper[j][:] = rows, inks, papers

    def curtain(self, t):
        k, cells = self.k, []
        for x in range(self.w):
            u = x*4/k
            a = sin(u*.021+t*.13)+.6*sin(u*.047-t*.09)
            y, tall = (30+13*a)*k, (17+9*sin(u*.06+t*.3))*k
            strength = .42+.26*sin(u*.033+t*.21)
            for j in range(max(0, int((y-tall)/8)), min(self.edge//8, int((y+tall*.3)/8)+1)):
                d = (j*8+4-y)/tall
                f = strength*(max(0, 1+d) if d < 0 else max(0, 1-d*3.3))
                if f > .02:
                    cells.append((j, x, mix(0x7A4AE0, 0x3AF0A0, smooth(-1, -.2, d)), round(f*24)/24))
        return cells

    def sleigh(self, c, t):
        age, k = t % 61-18, self.k
        if not 0 < age < 14:
            return
        frame = int(t*5) & 1
        if ('sleigh', frame) not in self.props:
            p = Plate(math.ceil(128*k/4)*4, math.ceil(30*k/8)*8)
            ink, gold = 0x1A1420, 0xD9A650
            y = 15*k
            p.poly([(2*k, y-3*k), (6*k, y+6*k), (25*k, y+6*k), (29*k, y-k), (24*k, y), (20*k, y+k), (8*k, y+k), (5*k, y-5*k)], 0xB02A2C)
            p.line(2*k, y+10*k, 28*k, y+10*k, gold, max(1, 1.2*k))
            p.line(28*k, y+10*k, 32*k, y+6*k, gold, max(1, 1.2*k))
            p.ellipse(9*k, y-3*k, 5*k, 5.6*k, 0x7A5030)
            p.ellipse(18*k, y-3*k, 4.4*k, 5*k, 0xC8302E)
            p.ellipse(19*k, y-9*k, 2.8*k, 2.8*k, 0xF2C49C)
            p.ellipse(20*k, y-7*k, 2.6*k, 2.4*k, 0xF8F4EE)
            p.poly([(15.6*k, y-10*k), (20*k, y-15*k), (13*k, y-14*k)], 0xD0302E)
            for i in range(4):
                a, b = (45+i*20)*k, y-(i*1.2)*k
                p.line(29*k, y-2*k, a, b, gold, 1)
                p.ellipse(a, b, 5.8*k, 3*k, 0x8A5E3C)
                p.poly([(a+4*k, b-k), (a+8*k, b-7*k), (a+12*k, b-6*k), (a+10*k, b-3.4*k), (a+6*k, b+2*k)], 0x9A6C46)
                p.line(a+8*k, b-7*k, a+7*k, b-12*k, 0xC8A878, max(1, .8*k))
                p.line(a+9*k, b-7*k, a+11*k, b-11.6*k, 0xC8A878, max(1, .8*k))
                for q, (u, v) in enumerate(((-4, -3), (-2.6, 2), (3, -2), (4.4, 4))):
                    v = v if frame else -v
                    p.line(a+u*k, b+2*k, a+(u+v)*k, b+8*k, 0x6A4630, max(1, k))
            self.nose = 45*k+3*20*k+12*k, y-9*k
            self.props['sleigh', frame] = Sprite(encode(p))
        sprite = self.props['sleigh', frame]
        x, y = int(age*(self.w+sprite.w)/14)-sprite.w, round((24*k+9*k*sin(age*.6))/8)
        c.stamp(sprite, x, y)
        c.shine(x*4+self.nose[0], y*8+self.nose[1], 9*k, 9*k, 0xFF2A2A, 1.1)
        for i in range(16):
            c.dot(x*4-i*5*k, y*8+18*k+sin(i*1.3+t*2)*5*k, 0xFFE8A0, 1-i/16)


def shaded(c, f):
    """Firelight warms what it reaches. What it does not is left to the moon."""
    warm = min(1, max(0, f-.4)/.7)
    r, g, b = (c >> 16)*f*(1.0+.12*warm), (c >> 8 & 255)*f*(1.02-.08*warm), (c & 255)*f*(1.18-.42*warm)
    return min(255, int(r)) << 16 | min(255, int(g)) << 8 | min(255, int(b))


def tinted(plate, k):
    """A plate again at another brightness."""
    q, seen = Plate(plate.w, plate.h), {HOLE: HOLE}
    for a, b in zip(plate.px, q.px):
        for c in set(a):
            if c not in seen:
                seen[c] = scale(c, k)
        b[:] = [seen[c] for c in a]
    return q
