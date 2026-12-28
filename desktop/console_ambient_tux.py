# SPDX-License-Identifier: GPL-2.0-or-later
"""After Hours, Tux: the Linux penguin on the ice, in front of a boot log.

Tux was created by Larry Ewing with The GIMP in 1996. This is an original
drawing of the character: hand-placed curves, inflated into a surface and lit."""
import functools
import math

from console_pixels import Canvas, HOLE, Plate, Sprite, chance, clamp, encode, luma, mix, noise, pack, rgb, scale, smooth

sin, cos = math.sin, math.cos
MID = 132.5                     # the axis of the figure, which is about 265 × 314 units
STEP = 3                        # units between two samples of the surface
KEY = (-.50, -.62, .61)
LOG = ('Linux version 7.0.0 (tux@antarctica) (gcc) #1 SMP PREEMPT_DYNAMIC',
       'Command line: root=/dev/iceberg0 rw quiet fish=plenty', 'BIOS-provided physical RAM map:',
       'Memory: 16316412K/16776704K available', 'rcu: Hierarchical RCU implementation.',
       'smpboot: Allowing 16 CPUs, 0 hotplug CPUs', 'Console: colour dummy device 80x24',
       'sched_clock: stable, marking (1991, 825)', 'pid_max: default: 32768 minimum: 301', 'devtmpfs: initialized',
       'NET: Registered PF_INET protocol family', 'PCI: Using configuration type 1 for base access',
       'EXT4-fs (iceberg0): mounted filesystem with ordered data mode', 'VFS: Mounted root (ext4 filesystem) on device 8:1',
       'usb 1-1: new high-speed USB device number 2 using xhci_hcd', 'input: Flipper Keyboard as /devices/platform/i8042/serio0',
       'clocksource: Switched to clocksource tsc', 'Freeing unused kernel image (initmem) memory: 3072K',
       'Run /sbin/init as init process', 'random: crng init done', 'systemd[1]: Reached target Multi-User System.',
       'thermal: ice shelf within safe limits', 'lumen-shell[512]: Session ready')
TYPE = ' .\'`,:;~=+*oxX#%&@'


def curve(points):
    """A closed Catmull-Rom outline."""
    out, n = [], len(points)
    for i in range(n):
        a, b, c, d = points[i-1], points[i], points[(i+1) % n], points[(i+2) % n]
        for k in range(8):
            t = k/8
            out.append(tuple(.5*(2*b[q]+(c[q]-a[q])*t+(2*a[q]-5*b[q]+4*c[q]-d[q])*t*t+(3*b[q]-a[q]-3*c[q]+d[q])*t**3) for q in (0, 1)))
    return out


def flip(points):
    return [(2*MID-x, y) for x, y in reversed(points)]


def both(right):
    """An outline from its right half. The first and last points lie on the axis."""
    return curve(right+flip(right)[1:-1])


def oval(cx, cy, rx, ry, turn=0):
    return [(cx+cos(a)*rx*cos(turn)-sin(a)*ry*sin(turn), cy+cos(a)*rx*sin(turn)+sin(a)*ry*cos(turn))
            for a in (i/32*math.tau for i in range(32))]


BODY = both([(132.5, 3), (157, 9), (174, 28), (180, 56), (181, 84), (189, 110), (205, 138), (219, 172), (225, 208), (219, 244),
             (200, 272), (168, 286), (132.5, 289)])
BELLY = both([(132.5, 100), (152, 104), (167, 120), (180, 148), (190, 182), (193, 214), (187, 244), (170, 266), (132.5, 275)])
ARM = curve([(182, 112), (201, 131), (222, 158), (241, 189), (247, 218), (240, 232), (227, 226), (214, 204), (203, 176), (193, 146)])
FOOT = curve([(171, 252), (177, 234), (190, 224), (206, 228), (222, 238), (241, 242), (256, 250), (256, 262), (249, 270), (247, 282),
              (235, 291), (223, 291), (212, 300), (193, 305), (177, 300), (169, 284), (167, 267)])
CREASES = (((241, 269), (207, 251)), ((216, 289), (195, 259)))
LIP = both([(132.5, 86), (150, 85), (161, 88), (156, 99), (145, 107), (132.5, 110)])
MOUTH = both([(132.5, 92), (150, 89), (163, 84), (160, 92), (146, 99), (132.5, 102)])
BILL = both([(132.5, 69), (142, 71.5), (153, 78), (165, 84), (160, 89), (147, 95), (132.5, 98)])


class Surface:
    """A flat shape made round: height rises from its outline, and light falls on the slopes. The samples
    are the same for every terminal size, so this work is done once."""
    def __init__(self, outline, depth, shade, step=STEP):
        self.outline, self.step = outline, step
        xs, ys = [p[0] for p in outline], [p[1] for p in outline]
        self.x, self.y = min(xs)-2*step, min(ys)-2*step
        w = self.w = int((max(xs)-self.x)/step)+4
        h = self.h = int((max(ys)-self.y)/step)+4
        p = Plate(w, h)
        p.poly([((x-self.x)/step, (y-self.y)/step) for x, y in outline], 1)
        n = w*h
        inside = [c == 1 for line in p.px for c in line]
        far, slant = [1e6 if q else 0. for q in inside], math.sqrt(2)
        for order, near in ((range(w+1, n-w-1), ((-1, 1), (-w, 1), (-w-1, slant), (1-w, slant))),
                            (range(n-w-2, w, -1), ((1, 1), (w, 1), (w+1, slant), (w-1, slant)))):
            (a, p1), (b, p2), (c, p3), (d, p4) = near
            for i in order:
                if far[i]:
                    far[i] = min(far[i], far[i+a]+p1, far[i+b]+p2, far[i+c]+p3, far[i+d]+p4)
        r = depth/step
        z = [math.sqrt(1-(1-min(1, (d-.5)/r))**2)*r if d else 0. for d in far]
        # Smooth the height so the middle does not crease.
        reach = max(1, round(r*.16))
        for turn in range(4):
            s, old = (w if turn & 1 else 1), z
            z = [sum(v for v, q in zip(old[i-reach*s:i+reach*s+1:s], inside[i-reach*s:i+reach*s+1:s]) if q)
                 / max(1, sum(inside[i-reach*s:i+reach*s+1:s])) if q and reach*s <= i < n-reach*s else 0. for i, q in enumerate(inside)]
        self.color = [None]*n
        for i in range(w+1, n-w-1):
            if inside[i]:
                nx, ny = self.slope(z, inside, i, 1), self.slope(z, inside, i, w)
                size = math.sqrt(nx*nx+ny*ny+1)
                y, x = divmod(i, w)
                self.color[i] = shade(self.x+(x+.5)*step, self.y+(y+.5)*step, nx/size, ny/size, 1/size, far[i]*step)
        # Colors run on a little past the outline, for pixels between two samples.
        for _ in range(2):
            now = self.color[:]
            for i in range(w+1, n-w-1):
                if now[i] is None:
                    near = [now[i+d] for d in (1, -1, w, -w, w+1, w-1, 1-w, -1-w) if now[i+d]]
                    if near:
                        self.color[i] = tuple(sum(v)/len(near) for v in zip(*near))

    @staticmethod
    def slope(z, inside, i, d):
        if inside[i+d] and inside[i-d]:
            return (z[i-d]-z[i+d])/2
        return z[i]-z[i+d] if inside[i+d] else z[i-d]-z[i] if inside[i-d] else 0

    def at(self, x, y):
        """The color at a point, between four samples."""
        x, y = (x-self.x)/self.step-.5, (y-self.y)/self.step-.5
        i, j = int(x), int(y)
        if not (0 <= i < self.w-1 and 0 <= j < self.h-1):
            return None
        x, y, at = x-i, y-j, j*self.w+i
        four = self.color[at], self.color[at+1], self.color[at+self.w], self.color[at+self.w+1]
        share = (1-x)*(1-y), x*(1-y), (1-x)*y, x*y
        total = sum(s for c, s in zip(four, share) if c)
        if not total:
            return next((c for c in four if c), None)
        return tuple(sum(c[q]*s for c, s in zip(four, share) if c)/total for q in range(len(next(c for c in four if c))))

    def paint(self, plate, k, ox, oy, clip=None):
        """Onto a plate: a sharp outline, and one color for every half cell inside it."""
        mask = Plate(plate.w, plate.h)
        mask.poly([(x*k+ox, y*k+oy) for x, y in self.outline], 1)
        top = max(0, int(self.y*k+oy)//4)
        for j in range(top, min(plate.h//4, int((self.y+self.h*self.step)*k+oy)//4+1)):
            rows = mask.px[j*4:j*4+4]
            if not any(1 in row for row in rows):
                continue
            for i in range(max(0, int(self.x*k+ox)//4), min(plate.w//4, int((self.x+self.w*self.step)*k+ox)//4+1)):
                spot = [row[i*4:i*4+4] for row in rows]
                if not any(1 in part for part in spot):
                    continue
                c = self.at((i*4+2-ox)/k, (j*4+2-oy)/k)
                if c is None:
                    continue
                c, veil = pack(*(v*255 for v in c[:3])), c[3] if len(c) > 3 else 1
                for part, row in zip(spot, plate.px[j*4:j*4+4]):
                    for q in range(4):
                        if part[q] == 1 and (clip is None or row[i*4+q] in clip):
                            row[i*4+q] = c if veil >= 1 else mix(row[i*4+q], c, veil)


def _shine(nx, ny, nz, power):
    lx, ly, lz = KEY[0], KEY[1], KEY[2]+1
    return clamp((nx*lx+ny*ly+nz*lz)/math.sqrt(lx*lx+ly*ly+lz*lz))**power


def _lit(nx, ny, nz):
    return nx*KEY[0]+ny*KEY[1]+nz*KEY[2]


def _blend(a, b, t):
    return tuple(p+(q-p)*t for p, q in zip(a, b))


def _unit(c):
    return tuple(v/255 for v in rgb(c))


def _black(x, y, nx, ny, nz, d):
    """Glossy blue-black, a warm key light and a cold rim."""
    df, sp = clamp(_lit(nx, ny, nz)), _shine(nx, ny, nz, 22)
    rim = (1-nz)**2.2*clamp(nx*.85-ny*.25+.12)
    left = (1-nz)**2.5*clamp(-nx*.7-ny*.4)
    return (.030+.085*df+.60*sp+.10*rim+.16*left, .034+.095*df+.63*sp+.42*rim+.19*left, .052+.135*df+.70*sp+.62*rim+.26*left)


def _wing(x, y, *n):
    return *(v*1.12+.012 for v in _black(x, y, *n)), smooth(120, 172, y)


def _orange(high, low):
    high, low = _unit(high), _unit(low)

    def shade(x, y, nx, ny, nz, d):
        sp = _shine(nx, ny, nz, 26)*.55
        c = _blend(low, high, clamp(clamp(.30+.80*_lit(nx, ny, nz))*1.05))
        return c[0]+sp, c[1]+sp*.95, c[2]+sp*.7
    return shade


def _belly(x, y, nx, ny, nz, d):
    s = clamp(clamp(.36+.72*_lit(nx, ny, nz))*1.05-smooth(118, 98, y)*.35-smooth(225, 285, y)*.2)*smooth(-3, 9, d)
    return _blend(_unit(0x5D6D92), _unit(0xFFFDF4), s)


def _white(x, y, nx, ny, nz, d):
    s = clamp(.45+.62*_lit(nx, ny, nz)-smooth(66, 80, y)*.12)
    return _blend(_unit(0x7F8DB0), (1, 1, 1), s*smooth(-2, 3, d))


def _foot(side):
    skin = _orange(0xFFC21F, 0xB34A00)

    def shade(x, y, nx, ny, nz, d):
        dark = tilt = 0
        for (ax, ay), (bx, by) in CREASES:
            if side < 0:
                ax, bx = 2*MID-ax, 2*MID-bx
            vx, vy = bx-ax, by-ay
            t = clamp(((x-ax)*vx+(y-ay)*vy)/(vx*vx+vy*vy))
            ex, ey = x-ax-vx*t, y-ay-vy*t
            f = math.exp(-(math.hypot(ex, ey)/(7.5*(1-t*.55)))**2)*(1-t*.9)
            dark, tilt = max(dark, f), tilt+(ex*.5+ey*.62)/9*f
        c, m = skin(x, y, nx, ny, nz, d), clamp(1-dark*.42-tilt*.35, .4, 1.2)
        return c[0]*(1+(m-1)*.75), c[1]*m, c[2]*m
    return shade


_parts = []


def parts():
    """Every surface from back to front."""
    if not _parts:
        _parts.extend((
            Surface(BODY, 62, _black), Surface(BELLY, 46, _belly), Surface(ARM, 17, _wing), Surface(flip(ARM), 17, _wing),
            Surface(FOOT, 17, _foot(1)), Surface(flip(FOOT), 17, _foot(-1)),
            Surface(oval(116, 57, 14.5, 20, .06), 12, _white, 1.6), Surface(oval(149, 57, 14.5, 20, -.06), 12, _white, 1.6),
            Surface(LIP, 11, _orange(0xF59A12, 0x8A3400), 2), Surface(BILL, 15, _orange(0xFFD23A, 0xC25A00), 2)))
    return _parts


class Tux:
    rate = 8

    def __init__(self, w, h):
        self.w, self.h = w, h
        self.W, self.H = W, H = w*4, h*8
        k = self.k = min(H*.95/312, W*.96/236)
        self.ox, self.oy = W/2-MID*k, H/2-156*k+k
        self.floor = self.oy+296*k
        self.ice = round((self.floor-26*k)/4)*4
        self.plate = Plate(W, H, 0)
        self.backdrop()
        self.free = [line[:] for line in self.plate.px]
        self.figure()
        self.sprite = self.typeset()
        self.eyes = {}
        self.wall = self.paper()
        self.shown = None
        self.canvas = Canvas(w, h)

    def backdrop(self):
        """A cold glow behind him and a pool of light on the ice."""
        p, k, W, H = self.plate, self.k, self.W, self.H
        for y in range(0, H, 4):
            for x in range(0, W, 4):
                dx, dy = (x+2-W/2)/H, (y+2-H*.42)/H
                if y < self.ice:
                    g = math.exp(-(dx*dx*.67+dy*dy)*4.6)
                    c = .012+.055*g, .020+.15*g, .045+.27*g
                else:
                    f = (y-self.ice)/(H-self.ice+1)
                    g = math.exp(-dx*dx*2.2)*(.3+.35*f)
                    dark = 1-.82*math.exp(-((x+2-W/2)/(108*k))**4-((y+2-self.floor)/(13*k))**2)
                    c = (.03+.3*g)*dark, (.055+.52*g)*dark, (.1+.72*g)*dark
                p.rect(x, y, 4, 4, pack(*(v*255 for v in c)))

    def figure(self):
        p, k, ox, oy = self.plate, self.k, self.ox, self.oy
        body, belly, arm, wing, foot, paw, left, right, lip, bill = parts()
        body.paint(p, k, ox, oy)
        for part in (belly, arm, wing, foot, paw, left, right, lip):
            part.paint(p, k, ox, oy)
        self.shape(MOUTH, 0x4C1A03)
        bill.paint(p, k, ox, oy)
        if k > .6:
            for x in (126.5, 138.5):
                p.ellipse(x*k+ox, 77.5*k+oy, max(1, 1.6*k), max(1, 1.1*k), 0x5A2400)

    def shape(self, outline, c, plate=None):
        (plate or self.plate).poly([(x*self.k+self.ox, y*self.k+self.oy) for x, y in outline], c)

    def typeset(self):
        """Smooth parts are set in type, contours stay as blocks. Returns only the figure."""
        p, k = self.plate, self.k
        mine = Plate(self.W, self.H)
        for row, free, out in zip(p.px, self.free, mine.px):
            out[:] = [c if c != f else HOLE for c, f in zip(row, free)]
        c = encode(mine)
        for y in range(self.h):
            for x in range(self.w):
                g, a, b = c.rows[y][x], c.ink[y][x], c.paper[y][x]
                if g not in ('▀', ' ') or a == HOLE or b == HOLE:
                    continue
                ux, uy = abs(x*4+2-self.W/2)/k, (y*8+4-self.oy)/k
                if ux < 34 and 34 < uy < 104:
                    continue            # the face stays clear
                l = (luma(a)+luma(b))/2
                if abs(luma(a)-luma(b)) > .05+l*.06:
                    continue
                tone = clamp(l**.62+(chance(x, y, 5)-.5)*.07)
                ch = TYPE[max(1, round(tone*(len(TYPE)-1)))]
                paper = mix(a, b, .5)
                up, down = (1.3, .9) if l > .62 else (1.7, .87)
                c.rows[y][x], c.paper[y][x] = ch, scale(paper, down)
                c.ink[y][x] = pack(*(v*up+9 for v in rgb(paper)))
        return Sprite(c)

    def look(self, gaze, lid):
        """The eyes: where he looks, and how far the lids are down (0, 1 or 2)."""
        key = gaze, lid
        if key not in self.eyes:
            k, ox, oy = self.k, self.ox, self.oy
            left, top = int((98*k+ox)//4), int((34*k+oy)//8)
            wide, tall = math.ceil((167*k+ox)/4)-left, math.ceil((82*k+oy)/8)-top
            part = Plate(self.W, self.H)
            for y in range(top*8, min(self.H, (top+tall)*8)):
                part.px[y][left*4:(left+wide)*4] = self.plate.px[y][left*4:(left+wide)*4]
            skin = 0x20242F
            if k >= .85:
                for x in (121, 144):
                    x += gaze*2.2
                    self.shape(oval(x, 61, 7.6, 10.6), 0x030406, part)
                    self.shape(oval(x-2.9, 56.4, 2.7, 3.4), 0xFFFFFF, part)
            else:
                # Small terminals: whole half cells keep his gaze clean.
                wide_eye, high = max(4, round(15*k/4)*4), max(4, round(20*k/4)*4)
                gap, y, m = max(4, round(3.6*k/4)*4), round((oy+51*k)/4)*4, round(self.W/8)*4
                for x in (m-gap-wide_eye, m+gap):
                    part.rect(x, y, wide_eye, high, 0x030406)
                    if wide_eye >= 8:
                        part.rect(x+2, y, 2, 4, 0xFFFFFF)
            if lid:
                for cx, turn in ((116, .06), (149, -.06)):
                    cover = Plate(self.W, self.H)
                    self.shape(oval(cx, 57, 15, 20.5, turn), 1, cover)
                    edge = (57 if lid == 1 else 74)*k+oy
                    for y in range(top*8, min(self.H, (top+tall)*8)):
                        for x in range(left*4, (left+wide)*4):
                            if cover.px[y][x] == 1 and y < edge:
                                part.px[y][x] = 0x3A4152 if y > edge-1.8*k else skin
                # The bill is in front of the lids.
                _, _, _, _, _, _, _, _, _, bill = parts()
                bill.paint(part, k, ox, oy)
            cut = Plate(wide*4, tall*8)
            cut.px = [row[left*4:(left+wide)*4] for row in part.px[top*8:(top+tall)*8]]
            cut.h = len(cut.px)
            self.eyes[key] = Sprite(encode(cut)), left, top
        return self.eyes[key]

    def paper(self):
        """The backdrop, with the ink its log lines are written in."""
        p = Plate(self.W, self.H)
        p.px = self.free
        c = encode(p)
        for y in range(self.h):
            for x in range(self.w):
                base = c.mean(x, y)
                r, g, b = rgb(base)
                c.rows[y][x], c.paper[y][x], c.ink[y][x] = ' ', base, pack(r*1.7+6, g*1.6+10, b*1.5+14)
        return c

    @functools.lru_cache(maxsize=256)
    def line(self, n):
        """Line n of a log that never ends."""
        text = f'[{(n*.0731+n*n*.0003) % 9999:12.6f}] {LOG[n % len(LOG)]}'
        i = n*7+3
        while len(text) < self.w:
            text += '   '+LOG[i % len(LOG)]
            i += 5
        return text[:self.w]

    def draw(self, t):
        c = self.canvas
        # The log moves up a line every few seconds, and the newest line is still being typed.
        first = int(t/3)
        typed = int((t % 3)*60) if first else self.w
        key = first, min(typed, self.w)
        if key != self.shown:
            c.load(self.wall)
            for y in range(self.h):
                c.rows[y][:] = self.line(first+y)
            c.rows[-1][:] = self.line(first+self.h-1)[:typed].ljust(self.w)
            if typed < self.w:
                c.rows[-1][typed] = '█'
            c.stamp(self.sprite, 0, 0)
            self.shown = key
        wink = (t+1.4) % 6.1
        lid = 2 if .14 < wink < .4 else 1 if wink < .5 else 0
        gaze = (0, 0, 1, 0, -1, 0, 0, 1)[int(t/4.7) % 8]
        c.stamp(*self.look(gaze, lid))
        return c
