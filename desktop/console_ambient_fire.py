# SPDX-License-Identifier: GPL-2.0-or-later
"""A fire for the After Hours scenes: a small fluid simulation, coarse enough for plain Python.

Heat rises through a flow that cannot be squeezed, curls at its edges and cools as it goes. The grid has
about a thousand cells. The picture is drawn finer than that, with noise that climbs with the flames."""
import math
import random

from console_pixels import CH, CW, clamp, contour, gradient, mix, noise, pack, smooth

sin = math.sin
RAMP = ((0, 0x050003), (.07, 0x290305), (.16, 0x6B0805), (.28, 0xBD1C05), (.42, 0xF54A08), (.58, 0xFF850F),
        (.74, 0xFFBF33), (.88, 0xFFE880), (1, 0xFFFAD6))
ALPHA = ((0, 0), (.07, .12), (.16, .55), (.28, .86), (.42, .97), (.58, 1))
TONES = 40
FLAME = [gradient(RAMP, i/(TONES-1)) for i in range(TONES)]
EDGE = .15                      # heat at the outline of a flame


def _veil(t):
    for (a, p), (b, q) in zip(ALPHA, ALPHA[1:]):
        if t <= b:
            return p+(q-p)*(t-a)/(b-a)
    return 1


VEIL = [_veil(i/(TONES-1)) for i in range(TONES)]
SOLID = next(i for i, a in enumerate(VEIL) if a > .9)


class Fire:
    """Flames in a box of cells. bed is the share of the width that burns, line the height of the
    burning bed above the bottom of the box as a share of its height."""
    def __init__(self, cols, rows, bed=.5, line=.12, grid=1000, seed=7):
        self.cols, self.rows = cols, rows
        w, h = cols*CW, rows*CH
        s = self.s = max(4, math.sqrt(w*h/grid))
        nx, ny = self.nx, self.ny = math.ceil(w/s)+3, math.ceil(h/s)+3
        n = nx*ny
        self.u, self.v, self.heat, self.p = ([0.]*n for _ in range(4))
        self.power, self.flicker, self.clock = .5, 1, 0
        self.bed, self.line = bed, line
        self.rng = random.Random(seed)
        self.xs = [(int(g), g-int(g)) for g in ((x*CW+CW/2)/s+1 for x in range(cols))]
        self.ys = [(int(g), g-int(g)) for g in ((y*4+2)/s+1 for y in range(rows*2))]
        self.at = [(x, y) for y in range(ny) for x in range(nx)]
        self.keep = [0. if x in (0, nx-1) or y == ny-1 else .55 if y < 2 else 1. for x, y in self.at]
        self.chill = [2.2*smooth(.34, .02, y/ny) for x, y in self.at]
        # Fine turbulence that scrolls up with the flames, wide enough to tile.
        wide, tall = self.grain_w, self.grain_h = cols+37, 96
        fine = max(3., s/CW*1.5)
        self.grain = [[(noise(x/fine, y/fine/1.6, seed)*.65+noise(x/fine*2.1, y/fine*1.3, seed+1)*.35-.5)
                       for x in range(wide)] for y in range(tall+12)]
        for y in range(12):
            self.grain[y] = [a*y/12+b*(1-y/12) for a, b in zip(self.grain[y], self.grain[tall+y])]
        self.sparks = []
        self.field = [[0]*cols for _ in range(rows*2)]
        for _ in range(26):
            self.step(1/12)

    def step(self, dt):
        nx, ny = self.nx, self.ny
        n = nx*ny
        u, v, heat = self.u, self.v, self.heat
        self.clock += dt
        clock, power, rng = self.clock, self.power, self.rng
        lift = ny*3.4*dt*(.72+.4*power)
        gust = (sin(clock*.37)*.5+sin(clock*.91+1)*.35+(noise(clock*1.3, 4)-.5)*.9)*ny*.2*dt
        # The bed: hot spots that wander over the logs.
        middle, half = nx/2, max(1.5, nx*self.bed/2*(.6+.4*power))
        row = ny-2-int(ny*self.line)
        for x in range(max(1, int(middle-half)), min(nx-1, int(middle+half)+2)):
            q = (x-middle)/half
            env = max(0, 1-q*q)**.8
            h = env*smooth(.35, .65, noise(q*3.6+10, clock*2.1, 11)*.65+noise(q*8+3, clock*4.6, 12)*.35+env*(.2+.14*power))
            h *= .8+.35*power
            for y in range(row-max(1, round(ny*.05)), row+2):
                i = y*nx+x
                if h > heat[i]:
                    heat[i] += (h*(1.1+.06*power)-heat[i])*.85
                v[i] -= h*ny*1.2*dt
                u[i] += (noise(x*.3, clock*4, 9)-.5)*ny*1.8*dt
        u = [(a+gust*h)*.85 for a, h in zip(u, heat)]
        v = [(a-lift*h)*.945 for a, h in zip(v, heat)]
        # Swirls die in a coarse grid. This puts back some of what is lost.
        lo, hi = nx, n-nx
        curl = [(b-a-d+c)*.5 for a, b, c, d in zip(v[lo-1:hi-1], v[lo+1:hi+1], u[:hi-nx], u[lo+nx:])]
        size = [0.]*nx+[a if a > 0 else -a for a in curl]+[0.]*nx
        eps = 5.2*dt
        for i, (w, l, r, a, b) in enumerate(zip(curl, size[lo-1:], size[lo+1:], size, size[lo+nx:]), lo):
            if w > .4 or w < -.4:
                gx, gy = r-l, b-a
                f = eps*w/(math.sqrt(gx*gx+gy*gy)+1e-3)
                u[i] += gy*f
                v[i] -= gx*f
        # Pressure, starting from the last answer.
        div = [((b-a+d-c)*.5) for a, b, c, d in zip(u[lo-1:hi-1], u[lo+1:hi+1], v[:hi-nx], v[lo+nx:])]
        p, edge = self.p, [0.]*nx
        for _ in range(6):
            p = edge+[(a+b+c+d-e)*.25 for a, b, c, d, e in zip(p[lo-1:], p[lo+1:], p, p[lo+nx:], div)]+edge
        self.p = p
        keep = self.keep
        u = edge+[(a-(r-l)*.5)*k for a, l, r, k in zip(u[lo:hi], p[lo-1:], p[lo+1:], keep[lo:])]+edge
        v = edge+[(a-(r-l)*.5)*k for a, l, r, k in zip(v[lo:hi], p, p[lo+nx:], keep[lo:])]+edge
        # Everything moves with the flow. A cell asks where its contents came from.
        # Only the air around the flames is followed: flames rise as far as six cells in a step. Further out
        # the air keeps its speed, which the pressure above goes on shaping.
        nu, nv, nh = u[:], v[:], [0.]*n
        xmax, ymax, exp, chill = nx-1.01, ny-1.01, math.exp, self.chill
        cool = dt*(1.3-.75*power)
        spans = [(min(hot), max(hot)) if hot else None
                 for hot in ([x for x, h in enumerate(heat[y*nx:y*nx+nx]) if h > .003] for y in range(ny))]
        for row in range(1, ny-1):
            near = [s for s in spans[max(0, row-2):row+7] if s]
            if not near:
                continue
            for i in range(row*nx+max(1, min(s[0] for s in near)-4), row*nx+min(nx-1, max(s[1] for s in near)+5)):
                x = i % nx-u[i]*dt
                y = row-v[i]*dt
                x = 0 if x < 0 else xmax if x > xmax else x
                y = 0 if y < 0 else ymax if y > ymax else y
                xi, yi = int(x), int(y)
                fx, fy = x-xi, y-yi
                j = yi*nx+xi
                k = j+nx
                wa, wb, wc, wd = (1-fx)*(1-fy), fx*(1-fy), (1-fx)*fy, fx*fy
                nu[i] = u[j]*wa+u[j+1]*wb+u[k]*wc+u[k+1]*wd
                nv[i] = v[j]*wa+v[j+1]*wb+v[k]*wc+v[k+1]*wd
                h = heat[j]*wa+heat[j+1]*wb+heat[k]*wc+heat[k+1]*wd
                if h > .003:
                    # Slow while hot, sudden once thin, so tongues taper and snap off.
                    h -= cool*(.4+.8*h+exp(-h*6)+chill[i])
                    nh[i] = h if h > 0 else 0.
        self.u, self.v, self.heat = nu, nv, nh
        aim = clamp(sum(nh)/(half*2*ny*(.2+.2*power)), .5, 1.4)
        self.flicker += (aim-self.flicker)*.5
        self.spray(dt)

    def spray(self, dt):
        """Sparks ride the flow."""
        rng, h, w = self.rng, self.rows*CH, self.cols*CW
        if rng.random() < dt*(6+22*self.power):
            self.sparks.append([w/2+(rng.random()-.5)*w*self.bed, h*(.9-self.line), 0, -h*rng.uniform(.4, .9), 0, rng.uniform(.8, 2.6), rng.random()*9])
        kept = []
        for s in self.sparks[-40:]:
            s[4] += dt
            i = min(self.ny-1, max(0, int(s[1]/self.s+1)))*self.nx+min(self.nx-1, max(0, int(s[0]/self.s+1)))
            s[2] += (self.u[i]*self.s+sin(s[4]*5+s[6])*h*.12-s[2])*.25
            s[3] += (self.v[i]*self.s-h*.16-s[3])*.25
            s[0] += s[2]*dt
            s[1] += s[3]*dt
            if s[4] < s[5]:
                kept.append(s)
        self.sparks = kept

    def advance(self, dt, power):
        self.power += (power-self.power)*min(1, dt*1.4)
        self.step(min(max(dt, .02), .11))

    def settle(self, power):
        """Burn for a while at once, for a picture that does not move."""
        self.power = power
        for _ in range(16):
            self.step(1/12)

    def draw(self, c, x0, y0):
        """Flames over a canvas, with the box's upper left corner in this cell."""
        nx, heat, cols = self.nx, self.heat, self.cols
        lift, top = int(self.clock*self.rows*1.5), TONES-1
        last, field = None, []
        for j, (yi, f) in enumerate(self.ys):
            a = heat[yi*nx:yi*nx+nx]
            b = heat[yi*nx+nx:yi*nx+2*nx]
            if not any(a) and not any(b):
                field.append(None)
                continue
            r = [p+(q-p)*f for p, q in zip(a, b)]
            grain = self.grain[(j+lift) % self.grain_h]
            field.append([r[i]+(r[i+1]-r[i])*g+m*(.27 if r[i] > .03 else 0) for (i, g), m in zip(self.xs, grain)])
        zero = [0.]*cols
        rows = [zero if row is None else row for row in field]+[zero]
        for y in range(self.rows):
            if field[2*y] is None and field[2*y+1] is None or not 0 <= y0+y < c.h:
                continue
            above, up, down, below = rows[2*y-1] if y else zero, rows[2*y], rows[2*y+1], rows[2*y+2]
            row, ink, paper = c.rows[y0+y], c.ink[y0+y], c.paper[y0+y]
            first, end = max(0, -x0), min(cols, c.w-x0)
            for x in [x for x, (p, q) in enumerate(zip(up, down)) if (p >= .02 or q >= .02) and first <= x < end]:
                p, q = up[x], down[x]
                if p < EDGE and q < EDGE and (p > .07 or q > .07) and 0 < x < cols-1 and max(
                        up[x-1], up[x+1], down[x-1], down[x+1], above[x], below[x]) < EDGE:
                    # A veil of dull red around the flame.
                    at = x0+x
                    back = c.mean(at, y0+y)
                    row[at], ink[at], paper[at] = '▀', mix(back, FLAME[6], clamp(p*3)), mix(back, FLAME[6], clamp(q*3))
                    continue
                at = x0+x
                hot = int(p*top) if p < 1 else top
                low = int(q*top) if q < 1 else top
                hot, low = max(0, hot), max(0, low)
                if hot >= SOLID and low >= SOLID:
                    if hot == low:
                        row[at] = ' '
                        ink[at] = paper[at] = FLAME[hot]
                    else:
                        row[at], ink[at], paper[at] = '▀', FLAME[hot], FLAME[low]
                    continue
                l, r = max(0, x-1), min(cols-1, x+1)
                a, b = (above[l]+above[x]+up[l]+p)/4, (above[x]+above[r]+p+up[r])/4
                d, e = (down[l]+q+below[l]+below[x])/4, (q+down[r]+below[x]+below[r])/4
                if a < EDGE and b < EDGE and d < EDGE and e < EDGE:
                    continue                # outside the outline: nothing of the flame shows here
                g, swap = contour(a, b, d, e, EDGE)
                back = c.mean(at, y0+y)
                tone = max(hot, low, int(EDGE*top)+1)
                flame = mix(back, FLAME[tone], max(.6, VEIL[tone]))
                if g == ' ':
                    if swap:
                        a, b = mix(back, FLAME[max(hot, 5)], max(.5, VEIL[hot])), mix(back, FLAME[max(low, 5)], max(.5, VEIL[low]))
                        row[at], ink[at], paper[at] = '▀', a, b
                elif swap:
                    row[at], ink[at], paper[at] = g, back, flame
                else:
                    row[at], ink[at], paper[at] = g, flame, back
        for x, y, _, _, age, life, phase in self.sparks:
            f = 1-age/life
            b = min(1, f*1.7)*(.75+.25*sin(age*30+phase))
            c.dot(x0*CW+x, y0*CH+y, pack(255*b, 199*b*(.35+.65*f), 82*b*f), 1)



def log(plate, x0, y0, x1, y1, r, seed, heart=None, glow=None):
    """One split log, cut face at its far end. heart is where the fire is, for the light on the bark:
    (x, reach). glow collects the cracks that burn."""
    long = math.hypot(x1-x0, y1-y0)
    dx, dy = (x1-x0)/long, (y1-y0)/long
    end = r*.45
    for y in range(max(0, int(min(y0, y1)-r)), min(plate.h, int(max(y0, y1)+r)+2)):
        for x in range(max(0, int(min(x0, x1)-r)), min(plate.w, int(max(x0, x1)+r)+2)):
            px, py = x+.5-x0, y+.5-y0
            a, d = px*dx+py*dy, (py*dx-px*dy)/r
            cap = a/end if a < 0 else (a-long)/end if a > long else 0
            if d*d+cap*cap >= 1:
                continue
            up = -d if dx >= 0 else d
            q = ((a-long)/end)**2+d*d
            if a > long-end and q < .86:
                tone, color = .62+.2*math.cos(math.sqrt(q)*13), (184, 107, 51)
            else:
                bark = .62+.62*noise(a/r*.8+seed*9, d*2.6, seed)
                tone, color = bark*(.2+.72*smooth(-.5, 1.05, up)), (150, 74, 34)
            near = math.exp(-((x-heart[0])/heart[1])**2) if heart else 0
            tone = round(tone*(.8+.75*near)*7)/7
            plate.px[y][x] = pack(color[0]*tone, color[1]*tone, color[2]*tone)
            if glow is not None and noise(a/r*1.5, d*2.4, seed+40) > .72-.1*near and near > .25 and a < long-end:
                glow.append((x, y, near))


def pile(plate, cx, base, half, r, glow):
    """The logs in front of a fire."""
    heart = cx, half*.75
    log(plate, cx-half*.92, base-r*.1, cx+half*.86, base-r*.6, r*1.05, 4, heart, glow)
    log(plate, cx+half*.58, base-r*1.7, cx-half*.72, base+r*.7, r*.95, 6, heart, glow)
    log(plate, cx-half*.46, base-r*1.5, cx+half*.64, base+r*.9, r, 5, heart, glow)
