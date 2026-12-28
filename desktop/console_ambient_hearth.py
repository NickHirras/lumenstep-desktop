# SPDX-License-Identifier: GPL-2.0-or-later
"""After Hours, hearth: a cabin on a winter evening. The processor's load feeds the fire."""
import math
import random
import time

from console_ambient_fire import Fire, pile
from console_pixels import HOLE, Light, Plate, Sprite, chance, encode, mix, noise, scale, smooth

sin, tau = math.sin, math.tau
LEVELS = 6
WALL, BEAM, PANEL = 0x6B4A3E, 0x4A2A1C, 0x5C3524
STONES = (0x8C7F78, 0x7A6E6A, 0x9A8B7E, 0x6E6263, 0x857062, 0x94867F)
SPINES = (0xA83A32, 0x2F6F7A, 0xD09A3C, 0x3F5E94, 0x7A4A6A, 0x4F8A5A, 0xC9B99A, 0x8A5230, 0x2C4A5C)


class Hearth:
    rate = 12

    def __init__(self, w, h):
        self.w, self.h = w, h
        self.W, self.H = W, H = w*4, h*8
        self.k = k = min(H/192, W/176)
        self.cx = round(W/2/4)*4
        self.floor = round((H-27*k)/8)*8        # where the wall meets the boards
        self.load, self.last, self.level = .25, 0, 2
        # The opening of the firebox, in whole cells.
        self.fw, self.fh = max(4, round(74*k/4))*2, max(4, round(90*k/8))
        self.fx, self.fy = self.cx//4-self.fw//2, self.floor//8-self.fh
        self.plate = Plate(W, H, WALL)
        self.still, self.fire_light = Light(w, h), Light(w, h)
        self.flames, self.coals = [], []
        self.room()
        self.fireplace()
        self.furniture()
        back = encode(self.plate)
        self.light()
        # The glow moves with the flames, less and less with distance, so a flicker repaints only what is near.
        rx, ry = min(W*.5, self.fw*2+64*k), self.fh*8+26*k
        self.flicker = Light(w, h)
        self.flicker.rows = [[tuple(v*smooth(1, .55, math.hypot((x*4+2-self.cx)/rx, (y*4+2-self.floor)/ry)) for v in p)
                              for x, p in enumerate(row)] for y, row in enumerate(self.fire_light.rows)]
        area = int((self.cx-rx)/4), int((self.floor-ry)/8), int((self.cx+rx)/4)+1, h
        whole = self.still.plus(self.fire_light, .95)
        calm = back.under(whole)
        self.levels = [back.under(whole.plus(self.flicker, .17*(i-2)), out=calm.copy(), area=area) for i in range(LEVELS)]
        self.logs = self.front()
        self.fire = Fire(self.fw, self.fh+1, .8, .13, 950)
        self.snow = [(random.Random(i).random(), random.Random(i+99).random(), .5+chance(i, 4)) for i in range(26)]
        self.canvas = self.levels[2].copy()

    def X(self, u):
        return self.cx+u*self.k

    def Y(self, u):
        """Units above the floor."""
        return self.floor-u*self.k

    def box(self, x, y, w, h, c):
        self.plate.rect(self.X(x), self.Y(y), w*self.k, h*self.k, c)

    # --- The room -----------------------------------------------------------------------

    def room(self):
        p, k, W = self.plate, self.k, self.W
        # Plaster in faint broad stripes, a rail, and panels below it.
        wide = max(8, round(11*k/4)*4)
        for i in range(-(-W//wide)):
            if i & 1:
                p.rect(i*wide, 0, wide, self.floor, mix(WALL, 0x7A5648, .6))
        for y in range(0, self.floor, max(8, round(16*k/8)*8)):
            for x in range((y//8 % 2)*wide, W, wide*2):
                p.rect(x+wide//2-1, y+3, 2, 2, 0x8A6350)
        top = round(self.Y(38)/4)*4
        p.rect(0, top, W, self.floor-top, PANEL)
        p.rect(0, top, W, max(2, 3*k), mix(PANEL, 0xC08050, .45))
        p.rect(0, self.floor-6*k, W, 6*k, scale(PANEL, .75))
        step = round(26*k/4)*4
        for x in range(self.cx % step-step//2, W, step):
            p.rect(x, top+7*k, step-6*k, 20*k, scale(PANEL, .82))
            p.rect(x+k, top+8*k, step-8*k, 18*k, mix(PANEL, 0x8A5434, .4))
        # Beams overhead.
        p.rect(0, 0, W, max(8, 8*k), BEAM)
        p.rect(0, max(8, 8*k)-2, W, 2, scale(BEAM, .6))
        # Boards run toward us.
        n = self.H-self.floor
        for y in range(self.floor, self.H, 2):
            f = (y-self.floor)/n
            for i in range(-22, 23):
                a, b = (self.cx+(i+q)*k*(20+13*f) for q in (0, 1))
                p.rect(a, y, b-a, 2, mix(0x7A4526, 0x94582F, round(chance(i, 2)*4)/4))
                p.rect(a, y, 1, 2, 0x3E2214)
        cut = max(4, round(9*k/4)*4)
        for i, y in enumerate(range(self.floor+cut//2, self.H, cut)):
            for j in range(-9, 10):
                x = self.cx+(j*2+i % 2+.5)*k*(24+8*(y-self.floor)/n)
                p.rect(x, y, 20*k, 1, 0x3E2214)

    def fireplace(self):
        """River stone up to the ceiling, a timber mantel and a brick firebox."""
        p, k = self.plate, self.k
        left, right = self.X(-104), self.X(104)
        p.rect(left, 0, right-left, self.floor, 0x3A302E)
        r = random.Random(9)
        y, row = self.floor, 0
        while y > 0:
            high = r.uniform(9, 14)*k
            x = left-r.uniform(0, 10)*k
            while x < right:
                wide = r.uniform(14, 27)*k
                a, b = max(left, x+k*.5), min(right, x+wide-k*.5)
                if b-a > 4*k:
                    c = STONES[r.randrange(len(STONES))]
                    self.stone(a, y-high+k*.5, b-a, high-k, c, r.randrange(999))
                x += wide
            y -= high
        fx, fy, fw, fh = self.fx*4, self.fy*8, self.fw*4, self.fh*8
        # A ring of cut stone around the opening.
        ring = max(4, 9*k)
        p.rect(fx-ring, fy-ring, fw+2*ring, fh+ring, 0x3A302E)
        n = 11
        for i in range(n):
            a = fx-ring+(fw+2*ring)*i/n
            self.stone(a+k*.4, fy-ring-(3*k if i == n//2 else 0), (fw+2*ring)/n-k*.8, ring+(3*k if i == n//2 else 0)-k*.6, 0xA39488, i)
        for side in (fx-ring, fx+fw):
            for i in range(5):
                self.stone(side+k*.4, fy+fh*i/5+k*.4, ring-k*.8, fh/5-k*.8, 0x988A7F, i+int(side))
        # Firebricks, darker toward the flue, with splayed cheeks.
        p.rect(fx, fy, fw, fh, 0x2A1512)
        bh, bw = max(4, round(6*k/4)*4), max(8, round(15*k/4)*4)
        for j in range(-(-fh//bh)):
            for i in range(-1, fw//bw+2):
                a, b = max(fx, fx+i*bw+(j % 2)*bw//2+1), min(fx+fw, fx+(i+1)*bw+(j % 2)*bw//2-1)
                if a < b:
                    c = mix(0x7C3A28, 0x9A4A30, round(chance(i, j)*3)/3)
                    p.rect(a, fy+fh-(j+1)*bh+1, b-a, bh-1, c)
        for y in range(fy, fy+fh):
            q = 11*k*(1-.25*(y-fy)/fh)
            for a, b in ((fx, fx+q), (fx+fw-q, fx+fw)):
                x0, x1 = round(a), round(b)
                p.px[y][x0:x1] = [mix(c, 0x140806, .55) for c in p.px[y][x0:x1]]
        # The hearthstone and the mantel.
        self.box(-112, 5, 224, 5, 0x9A8C82)
        self.box(-112, 5, 224, 1.4, 0xC2B2A4)
        self.box(-112, 0, 224, 5, 0x6A5E58)
        self.box(-110, 113, 220, 10, 0x7E4B2A)
        self.box(-110, 113, 220, 2.2, 0xB87A48)
        self.box(-110, 105, 220, 2, 0x55301A)
        for i in range(26):
            x = -108+216*chance(i, 71)
            self.box(x, 110-5*chance(i, 72), 8+20*chance(i, 73), max(.6, 1/k), 0x6A3C20)
        for x in (-96, 86):
            self.box(x, 103, 10, 10, 0x6A3C20)
            self.box(x+2, 93, 6, 5, 0x55301A)
        self.ornaments()

    def stone(self, x, y, w, h, c, seed):
        """A stone with a rounded outline, a lit edge and a little grain."""
        p = self.plate
        high, low, cut = mix(c, 0xE8DCCB, .3), scale(c, .68), min(w, h)*.28
        for yy in range(max(0, round(y)), min(p.h, round(y+h))):
            f = (yy+.5-y)/h
            inset = cut*max(0, abs(f-.5)*2-.55)/.45
            tone = high if f < .16 else low if f > .82 else c
            p.span(yy, x+inset, x+w-inset, tone)
        for i in range(3):
            a, b = chance(seed, i, 1), chance(seed, i, 2)
            p.rect(x+w*(.15+.6*a), y+h*(.25+.45*b), max(2, w*.16), max(1, h*.09), mix(c, high if i else low, .55))

    def ornaments(self):
        p, k = self.plate, self.k
        top = 113
        # The mountain over the mantel, in a gilt frame.
        self.box(-35, 155, 70, 40, 0xB98542)
        self.box(-35, 155, 70, 1.6, 0xE8BC70)
        self.box(-32, 152, 64, 34, 0x4A2A18)
        x, y, w, h = self.X(-30), self.Y(150), 60*k, 30*k
        for i in range(8):
            p.rect(x, y+h*i/8, w, h/8+1, mix(0x4C6C9A, 0xF2B48A, i/7))
        p.ellipse(x+w*.72, y+h*.36, 3.6*k, 3.6*k, 0xFFE9B8)
        p.poly([(x, y+h*.72), (x+w*.2, y+h*.42), (x+w*.42, y+h*.7), (x+w*.64, y+h*.3), (x+w, y+h*.68), (x+w, y+h), (x, y+h)], 0x5F6E96)
        p.poly([(x+w*.64, y+h*.3), (x+w*.56, y+h*.45), (x+w*.61, y+h*.41), (x+w*.66, y+h*.47), (x+w*.72, y+h*.4)], 0xF4F1F6)
        p.poly([(x, y+h*.86), (x+w*.3, y+h*.62), (x+w*.55, y+h*.8), (x+w*.8, y+h*.66), (x+w, y+h*.82), (x+w, y+h), (x, y+h)], 0x2F5560)
        p.rect(x, y+h*.87, w, h*.13, 0x3F7C8C)
        # A clock that tells the time.
        self.clock = self.X(-56), self.Y(top+13), 9*k
        cx, cy, r = self.clock
        p.poly([(cx-14*k, self.Y(top)), (cx-11*k, cy-6*k), (cx, cy-14*k), (cx+11*k, cy-6*k), (cx+14*k, self.Y(top))], 0x8A4E2A)
        self.box(-71, top+3, 30, 3, 0xA86638)
        p.ellipse(cx, cy, r+k, r+k, 0xD9A650)
        p.ellipse(cx, cy, r-k*.4, r-k*.4, 0xFFF2D6)
        # Candles, a small fir in a pot, a ship in a bottle.
        self.candles = []
        for u, tall in ((50, 15), (59, 21), (68, 12)):
            self.box(u-4, top+2.5, 8, 2.5, 0xC79A4E)
            self.box(u-2, top+2+tall, 4, tall, 0xF3E6CC)
            self.box(u+.8, top+2+tall, 1.2, tall, 0xD2BF9E)
            self.candles.append((self.X(u), self.Y(top+3+tall)))
        self.box(-94, top+7, 11, 7, 0xB0573A)
        for i in range(4):
            q = self.Y(top+7+i*5)
            p.poly([(self.X(-88.5)-(9-2*i)*k, q), (self.X(-88.5), q-9*k), (self.X(-88.5)+(9-2*i)*k, q)], mix(0x2F6B45, 0x4F9A62, i/3))
        self.box(80, top+10, 20, 9, 0x7FA9A8)
        self.box(80, top+10, 20, 2, 0xCFE6E0)
        self.box(100, top+8, 4, 5, 0x9A6A40)
        self.box(85, top+4, 9, 2, 0x6A3C20)
        p.poly([(self.X(89), self.Y(top+4)), (self.X(89), self.Y(top+9)), (self.X(94), self.Y(top+4.6))], 0xFFF2D6)

    def furniture(self):
        p, k = self.plate, self.k
        # A round rug in rings.
        cy, n = self.floor+(self.H-self.floor)*.62, 0
        for f, c in ((1, 0x8A2F2A), (.9, 0xD8B070), (.84, 0x8A2F2A), (.62, 0x2F5560), (.54, 0xD8B070), (.48, 0x8A2F2A), (.24, 0xD8B070)):
            p.ellipse(self.cx, cy, 104*k*f, (self.H-self.floor)*.36*f, c)
        self.window = None
        if self.W/2 > 128*k:
            self.pane()
            self.shelves()
            self.chair()
        if self.W/2 > 150*k:
            self.lamp()
        # A basket of split logs and the fire irons.
        self.box(-100, 13, 24, 13, 0x9A6A3C)
        for i in range(4):
            self.box(-100, 12-i*3.2, 24, 1, 0x6E4826)
        for i, u in enumerate((-96, -89, -82, -93, -86)):
            x, y, r = self.X(u+1), self.Y(15+(i > 2)*5), 3.4*k
            p.ellipse(x, y, r, r, 0x6A3C20)
            p.ellipse(x, y, r*.72, r*.72, 0xD9A468)
            p.ellipse(x, y, r*.3, r*.3, 0xB07A44)
        for i, u in enumerate((86, 91, 96)):
            self.box(u, 46, 1.3, 42, 0x8C8C94)
            self.box(u-1, 48, 3.3, 4, 0xD9A650)
        self.box(88.2, 10, 7, 8, 0x55555E)
        self.box(83, 3, 17, 3, 0x55555E)

    def pane(self):
        """The window on the left. Snow falls behind it."""
        p, k = self.plate, self.k
        wide = min(52, self.W/2/k-112)
        x, y, w, h = round(self.X(-110-wide)/4)*4, round(self.Y(132)/8)*8, round(wide*k/4)*4, round(74*k/8)*8
        self.window = x, y, w, h
        p.rect(x-5*k, y-5*k, w+10*k, h+10*k, 0x7E4B2A)
        for i in range(8):
            p.rect(x, y+h*i/8, w, h/8+1, mix(0x1B2B54, 0x4F6FA4, i/7))
        p.ellipse(x+w*.68, y+h*.24, 6*k, 6*k, 0xF4F1DC)
        for i, (a, tall) in enumerate(((.12, .4), (.34, .55), (.56, .36), (.82, .5))):
            tree = x+w*a
            for j in range(4):
                top = y+h*(1-tall)+j*h*tall*.2
                p.poly([(tree-(3+3*j)*k*.8, top+h*tall*.3), (tree, top), (tree+(3+3*j)*k*.8, top+h*tall*.3)], 0x27466C if i & 1 else 0x20395E)
        p.poly([(x, y+h), (x, y+h*.86), (x+w*.4, y+h*.92), (x+w, y+h*.82), (x+w, y+h)], 0xC3D6EE)
        self.glass = [row[x:x+w] for row in p.px[y:y+h]]
        for q in (.5,):
            p.rect(x+w*q-1.5*k, y, 3*k, h, 0x7E4B2A)
        p.rect(x, y+h*.5-1.5*k, w, 3*k, 0x7E4B2A)
        p.rect(x-8*k, y+h+3*k, w+16*k, 5*k, 0x99603A)
        p.rect(x-8*k, y+h+3*k, w+16*k, k, 0xC68A58)
        # Curtains, tied back.
        for s, edge in ((1, x-9*k), (-1, x+w+9*k)):
            for yy in range(int(y-10*k), int(y+h+12*k)):
                f = (yy-y+10*k)/(h+22*k)
                reach = (15-9*sin(min(1, f/.7)*math.pi/2)**2+(5*smooth(.7, 1, f)))*k
                a, b = sorted((edge, edge+s*reach))
                p.span(yy, a, b, 0xA23C34)
                for q in (.3, .65):
                    p.span(yy, edge+s*reach*q-k*.5, edge+s*reach*q+k*.7, 0x7A2A28)
        p.rect(x-14*k, y-12*k, w+28*k, 2.4*k, 0xD9A650)

    def shelves(self):
        """The bookcase on the right."""
        p, k = self.plate, self.k
        wide = min(58, self.W/2/k-112)
        left, base, top = 116, 0, 128
        self.box(left-3, top+3, wide+30, top+3, 0x6A3C20)
        self.box(left-3, top+3, wide+30, 3, 0xA0673A)
        rows = 5
        for j in range(rows):
            y = base+6+j*(top-6)/rows
            tall = (top-6)/rows-3
            self.box(left, y+tall, wide+30, tall, 0x35200F+0x000806)
            self.box(left, y, wide+30, 3, 0xA0673A)
            u, i = left+1, 0
            while u < left+wide+28:
                n = chance(j, i, 21)
                w = 3+4*chance(j, i, 22)
                if n < .1:
                    # A gap with a pot, a globe or a leaning book.
                    c = (0x4F8A5A, 0x3F7FA0, 0xD0703C)[int(chance(j, i, 23)*3)]
                    p.ellipse(self.X(u+6), self.Y(y+6), 5*k, 6*k, c)
                    p.ellipse(self.X(u+4.6), self.Y(y+7.6), 1.6*k, 2*k, mix(c, 0xFFFFFF, .5))
                    u += 13
                else:
                    high = tall*(.6+.34*chance(j, i, 24))
                    c = SPINES[int(chance(j, i, 25)*len(SPINES))]
                    self.box(u, y+high, w-.5, high, c)
                    self.box(u, y+high*.82, w-.5, max(1/k, 1.2), mix(c, 0xFFE2A0, .55))
                    self.box(u+w-1.4, y+high, .9, high, scale(c, .7))
                    u += w
                i += 1

    def chair(self):
        """A wing chair turned to the fire, with a blanket over its arm."""
        p, k = self.plate, self.k
        c, high, low = 0x3E6E5C, 0x5E9A80, 0x274A3E
        u = -152 if self.W/2 > 172*k else -138

        def at(points):
            return [(self.X(u+a), self.Y(b)) for a, b in points]
        for a in (-20, 18):
            self.box(u+a, -2, 4, 8, 0x55301A)
        p.poly(at(((-24, 2), (-27, 62), (-22, 70), (-6, 72), (2, 66), (4, 30), (2, 2))), c)
        p.poly(at(((-24, 2), (-27, 62), (-22, 70), (-18, 70), (-20, 2))), low)
        p.poly(at(((-12, 34), (-13, 62), (-7, 67), (-1, 62), (0, 34))), high)
        p.poly(at(((-6, 26), (25, 24), (26, 16), (-6, 16))), high)
        p.poly(at(((-8, 40), (20, 38), (26, 34), (24, 28), (-8, 30))), c)
        p.poly(at(((-8, 40), (20, 38), (26, 34), (-8, 36))), high)
        p.poly(at(((-22, 18), (25, 18), (25, 0), (-22, 0))), low)
        p.poly(at(((3, 40), (15, 39), (17, 12), (5, 11))), 0xC9583C)
        for q in (15, 20, 28, 33):
            p.poly(at(((3.6, q+2), (16.4, q+1), (16.4, q), (3.6, q+1))), 0xF0C98A)

    def lamp(self):
        """A reading lamp behind the chair."""
        k, u = self.k, -118
        if self.W/2 < 150*k:
            return
        self.box(u-1, 84, 2, 86, 0xB98542)
        self.box(u-8, 1, 16, 3, 0xB98542)
        self.plate.poly([(self.X(u-14), self.Y(80)), (self.X(u-8), self.Y(100)), (self.X(u+8), self.Y(100)), (self.X(u+14), self.Y(80))], 0xFFE3A8)
        self.lampshade = self.X(u), self.Y(88)

    def light(self):
        k, W, H = self.k, self.W, self.H
        fx, fy, fw, fh = self.fx*4, self.fy*8, self.fw*4, self.fh*8
        still, fire = self.still, self.fire_light
        still.flood(.27, .235, .28)
        for x, y in self.candles:
            still.glow(x, y, 30*k, 30*k, 0xFFC070, .0026)
        if self.window:
            x, y, w, h = self.window
            still.glow(x+w/2, y+h/2, w*1.4, h*1.1, 0x9FC0FF, .0021)
        if hasattr(self, 'lampshade'):
            x, y = self.lampshade
            still.glow(x, y+5*k, 64*k, 84*k, 0xFFD090, .0026)
            still.glow(x, y, 22*k, 20*k, 0xFFE0A0, .0018)
        cy, mouth = fy+fh*.6, fy+fh

        def warm(x, y):
            dx, dy = max(0, abs(x-self.cx)-fw*.34), y-cy
            if fx <= x < fx+fw and fy <= y < mouth:
                # Inside: bright behind the flames, black in the flue.
                f = 1.5*math.exp(-((x-self.cx)/(fw*.42))**2)*smooth(-.05, .75, (y-fy)/fh)+.1
            elif y >= self.floor:
                f = 1.35*math.exp(-math.hypot(dx/1.5, (y-self.floor)*1.1)/(74*k))
            else:
                # The mantel throws a shadow up the wall.
                under = y > self.Y(105)
                f = (.92 if under else .6)*math.exp(-math.hypot(dx, max(0, abs(dy)-fh*.3))/((44 if under else 62)*k))
            return f, f*.62, f*.3
        fire.fall(warm)

    def front(self):
        """Andirons, coals and logs, in front of the flames."""
        k, w = self.k, self.fw
        high = max(3, round(26*k/8))
        self.logs_at = self.fx, self.floor//8-high
        p = Plate(w*4, high*8)
        base, half, r = p.h-9.5*k, w*2*.72, max(2.6, 6.4*k)
        rng = random.Random(3)
        for i in range(int(90)):
            q = rng.gauss(0, .42)
            if abs(q) < 1:
                x, y, s = p.w/2+q*w*2*.86, p.h-rng.random()*5*k*(1-q*q), rng.uniform(1.6, 3.4)*k
                p.ellipse(x, y, s, s*.7, (0x3A1410, 0x5A1C10, 0x2A0E0C)[i % 3])
                if i % 2:
                    self.coals.append((x, y, .8))
        pile(p, p.w/2, base, half, r, self.coals)
        iron = 0x2C2A30
        for s in (-1, 1):
            x = p.w/2+s*w*2*.6
            p.rect(x-1.4*k, base-8*k, 2.8*k, p.h, iron)
            p.ellipse(x, base-9*k, 2.8*k, 2.8*k, 0xD9A650)
            p.rect(x-4*k, p.h-2.4*k, 8*k, 2.4*k, iron)
        # Which cells burn, how strongly, and when they breathe.
        cells = {}
        for x, y, near in self.coals:
            key = int(x)//4, int(y)//8
            cells[key] = cells.get(key, 0)+near
        self.embers = [(self.logs_at[0]+x, self.logs_at[1]+y, min(1, n/9), chance(x, y)*6) for (x, y), n in cells.items() if n > 2]
        return [Sprite(encode(self.under(p, .55+.12*i))) for i in range(LEVELS)]

    @staticmethod
    def under(plate, k):
        """The logs again at another brightness."""
        q, seen = Plate(plate.w, plate.h), {HOLE: HOLE}
        for a, b in zip(plate.px, q.px):
            for c in set(a):
                if c not in seen:
                    seen[c] = scale(c, k)
            b[:] = [seen[c] for c in a]
        return q

    # --- Frames ------------------------------------------------------------------------------

    def draw(self, t, load):
        c, k = self.canvas, self.k
        dt, self.last = t-self.last, t
        if t and dt:
            self.load += (load-self.load)*min(1, abs(dt))
            self.fire.advance(dt if 0 < dt < 1 else 1/self.rate, self.load)
        elif abs(load-self.load) > .15:
            # A still picture jumps to a fire of the right size.
            self.load = load
            self.fire.settle(load)
        want = (self.fire.flicker-.5)/.9*(LEVELS-1)*(.55+.45*self.load)
        if abs(want-self.level) > .7:
            self.level = min(LEVELS-1, max(0, round(want)))
        c.load(self.levels[self.level])
        if self.window:
            self.weather(c, t)
        self.hands(c)
        for i, (x, y) in enumerate(self.candles):
            sway = sin(t*2.1+i)*.5+sin(t*5.3+i*2)*.3
            c.shine(x, y-2*k, 11*k, 12*k, 0xFF9A3C, .5+.06*sway)
            c.shine(x+sway, y-2.5*k, max(2.4, 2*k), max(4.5, 4*k), 0xFFE9A0, 1.3, 1)
        self.fire.draw(c, self.fx, self.fy-1)
        c.stamp(self.logs[self.level], *self.logs_at)
        for x, y, near, phase in self.embers:
            f = near*(.45+.4*self.load)*(.62+.38*sin(t*(.8+phase*.2)+phase*7))
            if 0 <= x < c.w and 0 <= y < c.h:
                add = round(f*12)/12
                c.ink[y][x], c.paper[y][x] = mix(c.ink[y][x], 0xFF9A2C, add), mix(c.paper[y][x], 0xE8400C, add*.3)
        c.shine(self.cx, self.floor-10*k, self.fw*2.4, 16*k, 0xFF6A1C, .16+.03*self.level)
        self.cat(c, t)
        return c

    def hands(self, c):
        """The clock on the mantel."""
        now = time.localtime()
        key = now.tm_hour % 12, now.tm_min, self.level
        if getattr(self, 'told', None) != key:
            self.told = key
            x, y, r = self.clock
            left, top = int(x-r)//4*4, int(y-r)//8*8
            p = Plate((int(2*r)//4+2)*4, (int(2*r)//8+2)*8)
            dark = .5+.05*self.level
            for turn, reach, thick in ((now.tm_min/60, .78, max(1, .9*self.k)), ((now.tm_hour % 12+now.tm_min/60)/12, .5, max(1.6, 1.5*self.k))):
                p.line(x-left, y-top, x-left+sin(turn*tau)*r*reach, y-top-math.cos(turn*tau)*r*reach, scale(0x4A2A1C, dark), thick)
            self.dial = Sprite(encode(p)), left//4, top//8
        c.stamp(*self.dial)

    def weather(self, c, t):
        x, y, w, h = self.window
        bars = x+w/2, y+h/2
        for a, b, v in self.snow:
            px = x+(a*w+t*v*3*self.k+sin(t*.7+a*9)*3*self.k) % w
            py = y+(b*h+t*v*13*self.k) % (h*.97)
            if abs(px-bars[0]) > 3*self.k and abs(py-bars[1]) > 5*self.k:
                c.dot(px, py, 0xE8F0FF)

    def cat(self, c, t):
        """Asleep on the rug. It breathes, and an ear or the tail moves now and then."""
        k = self.k
        breath, ear, tail = int(sin(t*1.1)*1.5+1.5), t % 17 < .3, int(t/2.6) % 7 == 0
        key = breath, ear, tail
        if not hasattr(self, 'cats'):
            self.cats = {}
        if key not in self.cats:
            p = Plate(max(8, round(48*k/4))*4, max(3, round(24*k/8))*8)
            fur, back, dark, belly = 0xC87432, 0xE89A4C, 0x8E4A1E, 0xF2D2A4
            x, y, up = p.w*.52, p.h-1, breath*.7*k
            p.ellipse(x, y+1.5*k, 21*k, 3*k, 0x2A1210)
            for i in range(24):
                f = i/23
                a = math.pi*(.1+f*(.93 if not tail else .84))
                p.ellipse(x+math.cos(a)*19*k, y-2.4*k-sin(a)*(1.5 if f < .8 else 4)*k*(f > .72), 2.5*k, 2.2*k, dark if i % 6 < 2 else fur)
            p.ellipse(x+k, y-7*k-up*.4, 17*k, 7.4*k+up*.5, fur)
            p.ellipse(x+k, y-10*k-up*.8, 14*k, 4.4*k, back)
            for i in range(4):
                p.poly([(x+(i*5-4)*k, y-14*k-up), (x+(i*5-1.6)*k, y-13.6*k-up), (x+(i*5-2)*k, y-8*k)], dark)
            hx, hy = x-14*k, y-7*k
            for s in (-1, 1):
                lift = 1.6*k if ear and s > 0 else 0
                p.poly([(hx+s*6.4*k, hy-3*k), (hx+s*5.6*k, hy-10.4*k-lift), (hx+s*1.4*k, hy-6*k)], fur if s < 0 else dark)
            p.ellipse(hx, hy, 7.6*k, 6.2*k, back)
            p.ellipse(hx, hy+2.6*k, 4*k, 2.8*k, belly)
            for s in (-1, 1):
                p.rect(hx+s*3.6*k-1.3*k, hy-.4*k, 2.6*k, max(1, .8*k), 0x3A1C10)
            p.rect(hx-.8*k, hy+1.4*k, 1.6*k, max(1, k), 0xD96A5A)
            p.ellipse(x-6*k, y-2*k, 7*k, 2.3*k, belly)
            self.cats[key] = Sprite(encode(self.under(p, .82)))
        cat = self.cats[key]
        left, top = round(self.X(34)/4), round((self.floor+15*k)/8)-cat.h
        c.stamp(cat, left, min(top, c.h-cat.h))

