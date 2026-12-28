# SPDX-License-Identifier: GPL-2.0-or-later
"""After Hours, lava: lamps on a shelf. The bulb warms the wax, warm wax rises, cools and sinks again."""
import math
import random

from console_pixels import (Canvas, Light, Plate, clamp, contour, encode, mix, noise, pack, rgb, scale, smooth)

sin = math.sin
# Liquid at the top and the bottom, wax at the top and the bottom, and the light each lamp throws.
LAMPS = ((0x5E0A1E, 0xFF4A12, 0xFF3B14, 0xFFD84A, 0xFF5A1E), (0x06224F, 0x0A9AC4, 0x12C795, 0xC9FF6A, 0x17A8C8),
         (0x200A52, 0x7A2CF0, 0xE02AA8, 0xFF9AD8, 0x9A35EE), (0x3C1503, 0xD98A0A, 0xE8D9B0, 0xFFF6D0, 0xD98A1A),
         (0x0A3A1C, 0x22B84A, 0xF2B51A, 0xFFF27A, 0x30B850))
TOP, BASE = .135, .735           # the glass, as shares of a lamp's height
GLASS = BASE-TOP
EDGE = .94                       # the field's value at the skin of the wax


def half(f):
    """Half the width of a lamp at a height, both in lamp heights."""
    if f < TOP:
        return (.046+.037*f/TOP)*(.7 if f < .008 else 1)
    if f < BASE:
        k = (f-TOP)/GLASS
        return .078+.098*sin(k**.92*1.95)-.004*k
    k = (f-BASE)/(1-BASE)
    if k < .07:
        return .176
    return .166-.094*((k-.07)/.43)**.85 if k < .5 else .072+.086*((k-.5)/.5)**1.25


class Blob:
    def __init__(self, rng, size):
        self.x, self.y, self.vx, self.vy = rng.uniform(-.05, .05), rng.uniform(.05, 1)*GLASS, 0, 0
        self.r, self.warm, self.phase = size, rng.random(), rng.random()*9


class Lamp:
    def __init__(self, cx, height, shelf, theme, seed):
        rng = random.Random(seed)
        self.cx, self.height, self.top, self.seed = cx, height, shelf-height, seed
        self.colors = LAMPS[theme]
        self.blobs = [Blob(rng, r) for r in (.060, .053, .047, .041, .036, .031, .027, .023, .019)]
        for i in range(420):
            self.step(i/14, 1/14)

    def step(self, t, dt):
        blobs = self.blobs
        for b in blobs:
            f = b.y/GLASS
            # Small blobs change faster. Everything above the bulb sheds heat.
            b.warm += dt*.045/(b.r+.035)*(.5*(1.14-b.warm) if f > .86 else -(b.warm-.02)*(.42 if f < .24 else .045))
            b.vy += ((.47-b.warm)*.17-b.vy)*dt*1.5
            b.vx += ((noise(t*.16+b.phase, b.phase*3, self.seed)-.5)*.075-b.x*.16-b.vx)*dt*1.2
        for i, a in enumerate(blobs):
            for b in blobs[i+1:]:
                dx, dy, near = b.x-a.x, b.y-a.y, (a.r+b.r)*.82
                d = math.sqrt(dx*dx+dy*dy)+1e-4
                if d < near:
                    k = (near-d)/d*.55*dt
                    a.vx -= dx*k
                    b.vx += dx*k
                    a.vy -= dy*k*.6
                    b.vy += dy*k*.6
        for b in blobs:
            b.x += b.vx*dt
            b.y += b.vy*dt
            if b.y > GLASS-b.r*.35:
                b.y, b.vy = GLASS-b.r*.35, min(0, b.vy)
            if b.y < b.r*.75:
                b.y, b.vy = b.r*.75, max(0, b.vy)
            most = max(.004, half(TOP+b.y)-b.r*.92)
            if abs(b.x) > most:
                b.x, b.vx = math.copysign(most, b.x), b.vx*-.2

    def prepare(self, w, back):
        """What never changes in the glass: where it is, and its liquid, wax and reflections by position."""
        s = self.height
        self.y0 = math.ceil((self.top+TOP*s)/8)
        self.y1 = int((self.top+BASE*s)/8)
        wide = .176*s
        self.x0, self.x1 = max(0, math.floor((self.cx-wide)/4)), min(w, math.ceil((self.cx+wide)/4))
        lt, lb, wt, wb, _ = self.colors
        self.rows = []
        for j in range(2*self.y0, 2*self.y1):
            y = (j*4+2-self.top)/s-TOP
            g, hw = clamp(y/GLASS), half(TOP+y)*s
            lum = .5+.5*g**1.4
            liquid, wax = scale(mix(lt, lb, g**1.7), lum), mix(wt, wb, g**1.15)
            cells = []
            for x in range(self.x0, self.x1):
                e = (x*4+2-self.cx)/hw
                if abs(e) >= 1:
                    cells.append(None)
                    continue
                streak = (smooth(.075, .03, abs(e+.72))*smooth(.05, .16, g)*smooth(.8, .55, g)*.34
                          + smooth(.05, 0, abs(e-.86))*smooth(.2, .4, g)*smooth(.95, .7, g)*.22)
                edge = 1-abs(e)**3.2*.62
                shades = [mix(mix(scale(liquid, edge), wax, q/8*q/8*.24), 0xFFFFFF, streak) for q in range(9)]
                skin = 1-abs(e)**6*.5
                # Wax in eight tones, from its shaded top to where the bulb shows through it.
                tones = []
                for q in range(9):
                    under = q/8
                    c = mix(wax, wb, under*.45)
                    lt_ = (.62+.5*under)*(.88+.2*g)
                    r, gg, b = rgb(c)
                    tones.append(mix(pack(r*lt_*skin+14*under, gg*lt_*(.8+.2*under)*skin+14*under, b*lt_*(.9+.1*under)*skin+10*under), 0xFFFFFF, streak))
                cells.append((shades, tones))
            self.rows.append((y, cells))

    def draw(self, c, t):
        """The wax is where a sum of soft balls passes a level. Only cells near a blob need the sum."""
        s, x0, n = self.height, self.x0, self.x1-self.x0
        unit, first = 4/s, (self.x0*4+2-self.cx)/s
        fields = []
        shapes = [(b.x, b.y, b.r, b.r*b.r*5.6, 1+min(.32, abs(b.vy)*7.5)) for b in self.blobs]
        for y, cells in self.rows:
            f, up = [0.]*n, [0.]*n
            for bx, by, r, reach, st in shapes:
                ay = (y-by)/st
                rest = 1-ay*ay/reach
                if rest <= 0:
                    continue
                span = math.sqrt(rest*reach/st)
                a, z = max(0, int((bx-span-first)/unit)+1), min(n, int((bx+span-first)/unit)+1)
                k, ry = st/reach, ay/r
                for i in range(a, z):
                    d = first+i*unit-bx
                    q = rest-d*d*k
                    if q > 0:
                        p = q*q
                        f[i] += p*q*1.76
                        up[i] += p*ry
            # A molten pool at the bottom.
            low = y-(GLASS-.052)
            if low > -.06:
                for i in range(n):
                    x = first+i*unit
                    pool = (low-.010*sin(x*30+t*.5+self.seed)-.006*sin(x*55-t*.8))/.055
                    if pool > 0:
                        f[i] += pool*pool*1.7+pool*.5
                        up[i] += min(.6, pool*.9)
                    elif pool > -.8:
                        f[i] += .22*(pool+.8)**2
            fields.append((f, up))
        for j in range(self.y1-self.y0):
            y = self.y0+j
            (_, top), (_, bottom) = self.rows[2*j], self.rows[2*j+1]
            (f, fu), (g, gu) = fields[2*j], fields[2*j+1]
            above = fields[2*j-1][0] if j else f
            below = fields[2*j+2][0] if 2*j+2 < len(fields) else g
            row, ink, paper = c.rows[y], c.ink[y], c.paper[y]
            for i in range(n):
                a, b = top[i], bottom[i]
                if a is None or b is None:
                    continue
                p, q = f[i], g[i]
                x = x0+i
                if p < .1 and q < .1:
                    hi, lo = a[0][0], b[0][0]
                elif p > 1.25 and q > 1.25:
                    # Deep inside: tone from which side of its ball this is.
                    hi, lo = a[1][_tone(fu[i], p)], b[1][_tone(gu[i], q)]
                else:
                    l, r = i-1 if i else 0, i+1 if i < n-1 else i
                    sign, swap = contour((above[l]+above[i]+f[l]+p)/4, (above[i]+above[r]+p+f[r])/4,
                                         (g[l]+q+below[l]+below[i])/4, (q+g[r]+below[i]+below[r])/4, EDGE)
                    if sign == ' ':
                        if swap:
                            hi, lo = a[1][_tone(fu[i], p)], b[1][_tone(gu[i], q)]
                        else:
                            hi, lo = a[0][int(min(1, p)*8)], b[0][int(min(1, q)*8)]
                    else:
                        wax, wet = b[1][_tone((fu[i]+gu[i])/2, max(p, q))], b[0][6]
                        row[x] = sign
                        ink[x], paper[x] = (wet, wax) if swap else (wax, wet)
                        continue
                if hi == lo:
                    row[x] = ' '
                    ink[x] = paper[x] = hi
                else:
                    row[x], ink[x], paper[x] = '▀', hi, lo


def _tone(up, field):
    """0–8, from the shaded top of a ball to its glowing underside."""
    v = 4+up*5.2
    return 0 if v < 0 else 8 if v > 8 else int(v)


class Lava:
    rate = 10

    def __init__(self, w, h):
        self.w, self.h = w, h
        self.W, self.H = W, H = w*4, h*8
        self.shelf = round(H*.905/8)*8
        height = self.shelf*.95
        n = max(1, min(5, int((W/H-.05)/.52)))
        n -= not n & 1
        gap = W/max(1, n+.12)
        self.lamps = []
        for i in range(n):
            k = i-(n-1)//2
            self.lamps.append(Lamp(round((W/2+k*gap)/4)*4, height*(1, .84, .92)[abs(k)], self.shelf,
                                   {0: 0, -1: 1, 1: 2}.get(k, 3 if k < 0 else 4), 11+i*7))
        self.last = 0
        self.back = self.room()
        for lamp in self.lamps:
            lamp.prepare(w, self.back)
        self.canvas = self.back.copy()

    def room(self):
        """Seventies wallpaper lit by the lamps, and a polished shelf."""
        W, H, shelf = self.W, self.H, self.shelf
        p = Plate(W, H, 0x120D18)
        cell = max(24, round(H*.25/8)*8)
        r = cell/2
        rows = math.ceil(shelf/(r/2))+2
        for row in range(0, rows+1):
            y = row*r/2
            for i in range(-1, W//cell+3):
                x = (i*cell-cell/2 if row & 1 else i*cell)+(W/2) % cell
                for q, tone in ((1, 60), (.82, 200), (.62, 90), (.44, 156)):
                    p.ellipse(x, y+r, r*q, r*q, tone << 16 | tone << 8 | tone)
        p.rect(0, shelf, W, H-shelf, 0)
        # The pattern is a gray of how much it reflects. Light gives it its color.
        light = Light(self.w, self.h)
        for lamp in self.lamps:
            r, g, b = rgb(lamp.colors[4])
            for j in range(shelf//4):
                dy = (j*4+2-lamp.top)/lamp.height-.5
                line = light.rows[j]
                fade = 1-.35*(j*4/shelf)**6
                for i in range(self.w):
                    dx = (i*4+2-lamp.cx)/lamp.height
                    d = dx*dx*1.9+dy*dy*1.1
                    k = (.5*math.exp(-d*5.2)+.13*math.exp(-d*1.1))*fade/210
                    o = line[i]
                    line[i] = o[0]+r*k, o[1]+g*k, o[2]+b*k
        for row in light.rows[:shelf//4]:
            row[:] = [(a+.022, b+.02, c+.034) for a, b, c in row]
        c = encode(p).under(light)
        for lamp in self.lamps:
            self.metal(p, lamp)
        solid = encode(p)
        for lamp in self.lamps:
            a, b = int((lamp.cx-.19*lamp.height)//4), math.ceil((lamp.cx+.19*lamp.height)/4)
            for y in range(max(0, int(lamp.top)//8), shelf//8):
                for x in range(max(0, a), min(self.w, b)):
                    if abs(x*4+2-lamp.cx) < half((y*8+4-lamp.top)/lamp.height)*lamp.height+2:
                        g, i, q = solid.rows[y][x], solid.ink[y][x], solid.paper[y][x]
                        # A cell on the outline keeps the wall on its other side.
                        wall = c.mean(x, y)
                        gray = {60 * 0x10101, 200 * 0x10101, 90 * 0x10101, 156 * 0x10101, 0x120D18}
                        c.rows[y][x], c.ink[y][x], c.paper[y][x] = g, wall if i in gray else i, wall if q in gray else q
        self.shine(c)
        return c

    def metal(self, p, lamp):
        """Cap and base of brushed metal, and the glass between them in its resting color."""
        s, light = lamp.height, rgb(lamp.colors[4])
        lt, lb = lamp.colors[:2]
        for y in range(max(0, int(lamp.top)), self.shelf):
            f = (y+.5-lamp.top)/s
            hw = half(f)*s
            a, b = max(0, math.ceil(lamp.cx-hw-.5)), min(self.W, int(lamp.cx+hw+.5))
            if TOP <= f < BASE:
                g = (f-TOP)/GLASS
                p.span(y, a, b, scale(mix(lt, lb, g**1.7), (.5+.5*g**1.4)*.8))
                continue
            cap = f < TOP
            f = (y//4*4+2-lamp.top)/s
            k = f/TOP if cap else (f-BASE)/(1-BASE)
            tilt = .85 if cap else .62-.4*k if k < .5 else .62+.86*(k-.5)
            tint = smooth(.2, 1, k)*.35 if cap else smooth(.55, 0, k)*.4 if k < .5 else .06
            for x in range(a, b):
                e = (x//2*2+1-lamp.cx)/hw
                m = (.1+.62*math.exp(-((e+.45)/.17)**2)+.26*math.exp(-((e-.55)/.12)**2)+.1*math.exp(-((e+.05)/.3)**2))
                v, ed, near = m*tilt*(1.4 if not cap and k < .07 else 1)*255, 1-min(1, abs(e))**5*.55, tint*(.35+m)
                p.px[y][x] = pack((v*.92+light[0]*near)*ed, (v*.86+light[1]*near)*ed, (v*.9+light[2]*near)*ed)

    def shine(self, c):
        """The shelf: dark wood that keeps a blurred, fading picture of the lamps."""
        for y in range(self.shelf//8, self.h):
            for x in range(self.w):
                two = []
                for j in (0, 1):
                    at = y*8+j*4+2
                    f = (at-self.shelf)/(self.H-self.shelf)
                    grain = .6+.7*noise(x*.05, at*.4+3*noise(x*.08, at*.05, 2), 3)
                    r, g, b = 22*grain, 11*grain, 7*grain
                    for lamp in self.lamps:
                        lr, lg, lb = rgb(lamp.colors[4])
                        d = (x*4+2-lamp.cx)/lamp.height
                        k = math.exp(-d*d*9)*(.42-.2*f)*grain
                        r, g, b = r+lr*k*.55, g+lg*k*.4, b+lb*k*.4
                    up = self.shelf//8-1-int((at-self.shelf)*1.6/8)
                    k = .42*(1-f*.65)
                    if up >= 0:
                        for q in (-1, 0, 1):
                            mr, mg, mb = rgb(c.mean(max(0, min(self.w-1, x+q)), up))
                            r, g, b = r+mr*k/3, g+mg*k/3, b+mb*k/3
                    two.append(pack(r, g, b))
                if y == self.shelf//8:
                    two[0] = mix(two[0], 0xFFE0C0, .16)
                c.pair(x, y, *two)

    def draw(self, t):
        c = self.canvas
        dt, self.last = t-self.last, t
        dt = dt if 0 <= dt < 1 else 1/self.rate
        for lamp in self.lamps:
            lamp.step(t, min(dt, .25))
            lamp.draw(c, t)
        return c
