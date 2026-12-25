# SPDX-License-Identifier: GPL-2.0-or-later
"""After Hours pictures. Nothing here reads the desktop: a scene draws the numbers it is handed.

Cells hold one glyph, an ink and a paper, both xterm-256 indexes. Most of a picture is
ink on black, so texture carries the light; paper is kept for the hot spots."""
import curses
import math
import random

sin = math.sin
BLACK = 16
_STEPS = (0, 95, 135, 175, 215, 255)
RGB = ([(0, 0, 0), (128, 0, 0), (0, 128, 0), (128, 128, 0), (0, 0, 128), (128, 0, 128), (0, 128, 128),
        (192, 192, 192), (128, 128, 128), (255, 0, 0), (0, 255, 0), (255, 255, 0), (0, 0, 255),
        (255, 0, 255), (0, 255, 255), (255, 255, 255)]
       + [(r, g, b) for r in _STEPS for g in _STEPS for b in _STEPS]
       + [(8+10*i,)*3 for i in range(24)])
LIGHT = [(.35*max(c) + .65*(.3*c[0]+.5*c[1]+.2*c[2]))/255 for c in RGB]


def _grade(*stops):
    """A palette is a remap by brightness, so every scene has every palette."""
    return bytes(stops[min(len(stops)-1, int(v*len(stops)))] for v in LIGHT)


GRADES = (None,
          _grade(16, 232, 52, 52, 94, 94, 130, 166, 172, 208, 214, 220, 221, 222, 229),
          _grade(16, 232, 17, 18, 24, 25, 31, 32, 38, 39, 45, 81, 117, 159, 195, 231),
          _grade(16, 232, 22, 22, 28, 28, 34, 34, 40, 40, 46, 83, 120, 157, 194))
GRADE_NAMES = ('Night', 'Amber', 'Frost', 'Phosphor')


def noise(*values):
    """A repeatable fraction for placing texture, stars and trees."""
    n = 0x9E3779B1
    for v in values:
        n = ((n ^ (int(v) & 0xFFFFFFFF)) * 0x85EBCA6B) & 0xFFFFFFFF
        n ^= n >> 13
    n = (n * 0xC2B2AE35) & 0xFFFFFFFF
    return (n ^ (n >> 16)) / 4294967296


def pick(ramp, value):
    return ramp[max(0, min(len(ramp)-1, int(value*len(ramp))))]


class Canvas:
    def __init__(self, w, h):
        self.w, self.h = w, h
        self.rows = [[' '] * w for _ in range(h)]
        self.ink = [bytearray([250]) * w for _ in range(h)]
        self.paper = [bytearray([BLACK]) * w for _ in range(h)]

    def copy(self):
        other = Canvas.__new__(Canvas)
        other.w, other.h = self.w, self.h
        other.rows = [row[:] for row in self.rows]
        other.ink = [row[:] for row in self.ink]
        other.paper = [row[:] for row in self.paper]
        return other

    def load(self, back):
        """Start a frame from a finished backdrop of the same size."""
        for y in range(self.h):
            self.rows[y][:] = back.rows[y]
            self.ink[y][:] = back.ink[y]
            self.paper[y][:] = back.paper[y]

    def blank(self, x, y, art):
        """Clear what a sprite covers, from its first glyph to its last on each row, before it is drawn."""
        for j, line in enumerate(art):
            body = line.strip()
            if body:
                self.put(x+len(line)-len(line.lstrip()), y+j, ' '*len(body), BLACK, BLACK)

    def put(self, x, y, text, ink, paper=None):
        if y < 0 or y >= self.h or x >= self.w or x+len(text) <= 0:
            return
        text = text[max(0, -x):self.w-x]
        x = max(x, 0)
        n = len(text)
        self.rows[y][x:x+n] = text
        self.ink[y][x:x+n] = bytes([ink]) * n
        if paper is not None:
            self.paper[y][x:x+n] = bytes([paper]) * n

    def art(self, x, y, lines, ink, inks=None, paper=None):
        """A sprite. Spaces are holes; inks colors single glyphs."""
        for j, line in enumerate(lines):
            yy = y+j
            if yy < 0 or yy >= self.h:
                continue
            row, colors, back = self.rows[yy], self.ink[yy], self.paper[yy]
            for i, ch in enumerate(line):
                xx = x+i
                if ch != ' ' and 0 <= xx < self.w:
                    row[xx] = ' ' if ch == '\0' else ch
                    colors[xx] = inks.get(ch, ink) if inks else ink
                    if paper is not None:
                        back[xx] = paper

    def dot(self, x, y, ch, ink, paper=None):
        if 0 <= y < self.h and 0 <= x < self.w:
            self.rows[y][x] = ch
            self.ink[y][x] = ink
            if paper is not None:
                self.paper[y][x] = paper

    def paint(self, screen, palette, grade=None):
        if palette.rich:
            def pair(ink, paper):
                try:
                    return palette.pair(ink, paper)
                except curses.error:
                    # A terminal with few color pairs keeps its glyphs and loses some shading.
                    return 0
            for y in range(self.h):
                line = ''.join(self.rows[y])
                ink, paper = self.ink[y], self.paper[y]
                if grade:
                    ink, paper = ink.translate(grade), paper.translate(grade)
                start, a, b = 0, ink[0], paper[0]
                for x in range(1, self.w):
                    if ink[x] != a or paper[x] != b:
                        screen.addstr(y, start, line[start:x], pair(a, b))
                        start, a, b = x, ink[x], paper[x]
                screen.addstr(y, start, line[start:], pair(a, b))
        else:
            # Without color the darkest texture would read as clutter, so it is left out.
            # A bright paper becomes reverse video, which keeps lamps, windows and tags.
            looks = (0, curses.A_BOLD, curses.A_REVERSE)
            for y in range(self.h):
                look = bytes(2 if LIGHT[p] >= .4 else LIGHT[k] >= .62 for k, p in zip(self.ink[y], self.paper[y]))
                line = ''.join(ch if n or LIGHT[k] >= .3 else ' ' for ch, k, n in zip(self.rows[y], self.ink[y], look))
                start = 0
                for x in range(1, self.w):
                    if look[x] != look[start]:
                        screen.addstr(y, start, line[start:x], looks[look[start]])
                        start = x
                screen.addstr(y, start, line[start:], looks[look[start]])
        screen.refresh()


# --- Fire -------------------------------------------------------------------------------

TOP = 63


def _steps(*pairs):
    """A 256-entry table from (upper bound, value) steps over the heat range."""
    out = []
    for v in range(256):
        f = min(v, TOP)/TOP
        out.append(next(value for bound, value in pairs if f <= bound))
    return out


FLAME_GLYPH = bytes(map(ord, _steps((.04, ' '), (.1, '.'), (.16, ':'), (.24, '^'), (.34, '*'), (.46, 'x'),
                                    (.6, 's'), (.74, 'S'), (.88, '#'), (1, '$'))))
FLAME_INK = bytes(_steps((.07, 52), (.13, 88), (.2, 124), (.28, 160), (.38, 196), (.47, 202), (.56, 208),
                         (.65, 214), (.74, 220), (.82, 226), (.9, 227), (.96, 229), (1, 230)))
FLAME_PAPER = bytes(_steps((.42, BLACK), (.54, 52), (.66, 88), (.76, 124), (.86, 160), (.94, 196), (1, 202)))


class Fire:
    """Heat climbs a row each step, cooling and wandering as it goes."""
    def __init__(self, w, h, reach, seed=11):
        self.w, self.h = w, h
        self.heat = [bytearray(w) for _ in range(h)]
        self.rng = random.Random(seed)
        self.pool = bytes(self.rng.randrange(256) for _ in range(8192+w))
        # Uneven cooling gives ragged tips. The mean loss per row sets how high flames reach.
        cool = TOP/max(2, reach)
        self.cool = tuple(int(cool*(i+.5)/32 + noise(i, seed)) for i in range(64))
        self.tick = 0

    def step(self, fuel, lean=0):
        heat, w, cool = self.heat, self.w, self.cool
        drift = ((0, 1, 2, 1), (0, 0, 1, 1), (1, 1, 2, 2))[lean]
        randrange = self.rng.randrange
        for y in range(self.h-1):
            below = b'\0' + heat[y+1] + b'\0'
            o = randrange(8192)
            heat[y] = bytearray([v-k if (v := below[x+drift[n & 3]]) > (k := cool[n >> 2]) else 0
                                 for x, n in enumerate(self.pool[o:o+w])])
        heat[-1] = fuel

    def advance(self, t, fuel, calm=False):
        """Catch up with the clock, a few steps at most so a long pause cannot stall a frame.
        A calm fire climbs slowly, one row for each of the few frames economy draws."""
        want = int(t*(4 if calm else 11))
        if want < self.tick:
            self.tick = want
        for i in range(min(3, want-self.tick)):
            self.step(fuel(t), (0, 0, 1, 0, 0, 2)[int(t*.45 + .5*sin(t*.31)) % 6])
        self.tick = want

    def draw(self, c, x0, y0):
        """Flames cover what is behind them; cold cells let it show."""
        for j, heat in enumerate(self.heat):
            y = y0+j
            if y < 0 or y >= c.h or not any(heat):
                continue
            glyphs = heat.translate(FLAME_GLYPH).decode()
            ink, paper = heat.translate(FLAME_INK), heat.translate(FLAME_PAPER)
            lo, hi = max(0, -x0), min(self.w, c.w-x0)
            row, inks, papers = c.rows[y], c.ink[y], c.paper[y]
            for i in range(lo, hi):
                if heat[i] > 2:
                    row[x0+i] = glyphs[i]
                    inks[x0+i] = ink[i]
                    papers[x0+i] = paper[i]


def sparks(c, t, cx, base, spread, rise, count):
    """Embers that leave the fire, cool from yellow to red and drift as they climb."""
    for i in range(count):
        age = (t*(.16+i % 5*.035)+i*.618) % 1
        x = cx + int(spread*(noise(i, 3)*2-1)*(.3+age) + 2.5*sin(i+t*1.7)*age)
        y = base - int(age*rise)
        if 0 <= y < c.h and 0 <= x < c.w and c.paper[y][x] == BLACK:
            c.dot(x, y, "*+'.,"[min(4, int(age*5))], (229, 221, 214, 208, 166, 124, 88)[int(age*7)])


# --- Sky and land ------------------------------------------------------------------------

class Sky:
    """Stars that twinkle, a faint band of far ones, a crescent and the odd shooting star."""
    def __init__(self, w, depth, moon, seed=73):
        self.w, self.depth, self.moon = w, max(1, depth), moon
        rng = random.Random(seed)
        self.stars = [(rng.randrange(w), rng.randrange(self.depth), rng.random(), rng.random())
                      for _ in range(w*self.depth//16)]
        self.dust = []
        for i in range(w*self.depth//7):
            x = rng.randrange(w)
            y = int(self.depth*(.62 - .5*x/w) + rng.gauss(0, self.depth*.09))
            if 0 <= y < self.depth:
                self.dust.append((x, y, rng.choice('..\'.`,:'), rng.choice((235, 236, 237, 238, 60, 59, 238, 96))))

    def paint(self, c):
        """The part that never moves."""
        for x, y, ch, ink in self.dust:
            c.dot(x, y, ch, ink)
        if self.moon:
            mx, my, r = self.moon
            for j in range(-r, r+1):
                for i in range(-2*r, 2*r+1):
                    if (i/2)**2 + j*j <= r*r+.4 and ((i-r*1.1)/2)**2 + (j+r*.25)**2 > r*r*.82:
                        c.dot(mx+i, my+j, '@#%@&#'[int(noise(i, j)*6)], (230, 229, 229, 223)[int(noise(j, i)*4)])
            for i in range(26):
                a = i*.2417
                x, y = mx + int(2.1*(r+2.3)*math.cos(a)), my + int((r+2.3)*sin(a))
                if 0 <= y < c.h and 0 <= x < c.w and c.rows[y][x] == ' ':
                    c.dot(x, y, '.', 238)

    def draw(self, c, t):
        depth = self.depth
        for x, y, kind, phase in self.stars:
            if y >= c.h or x >= c.w or c.rows[y][x] != ' ' or c.paper[y][x] != BLACK:
                continue
            glint = (.5+.5*sin(t*(.5+2.5*phase)+phase*40))*(1-.6*y/depth)
            if kind < .05:
                c.dot(x, y, '*' if glint > .55 else '+', pick((245, 250, 255, 231), glint))
            elif kind < .2:
                c.dot(x, y, '+', pick((240, 244, 153, 195) if phase < .5 else (240, 244, 223, 230), glint))
            else:
                c.dot(x, y, '.' if kind < .7 else "'", pick((237, 240, 244, 248, 252), glint))
        if depth > 5:
            # One falls now and then, never from the same place.
            period = 37
            age, n = t % period, int(t // period)
            if n and age < 1.1:
                x0 = int(noise(n, 1)*c.w*.7)
                y0 = int(noise(n, 2)*depth*.4)
                for k in range(7):
                    x, y = x0 + int(age*34) - 2*k, y0 + int(age*9) - k//2
                    if 0 <= y < depth and 0 <= x < c.w and c.rows[y][x] in ' .\'':
                        c.dot(x, y, '*' if not k else '-' if k < 4 else '.', (231, 255, 252, 248, 244, 240, 237)[k])


def ridge(w, seed, detail=1):
    """Heights 0..1 across the width. Folded waves give peaks and saddles, not rolling hills."""
    rng = random.Random(seed)
    waves = [(rng.uniform(.035, .06), rng.uniform(0, 6.3), .55), (rng.uniform(.09, .15), rng.uniform(0, 6.3), .3),
             (rng.uniform(.3, .45), rng.uniform(0, 6.3), .15*detail)]
    return [min(1, sum(a*(1-abs(sin(x*f+p))) for f, p, a in waves)) for x in range(w+1)]


def mountains(c, top, bottom, seed, line, fill, cap=None, detail=1, body=.2, rock='.:/\\:.'):
    """A range between two rows: an outline, rock below it and snow near the peaks.
    Returns the outline's row at each column."""
    heights = ridge(c.w, seed, detail)
    span = bottom-top
    ys = [bottom - int(v*span) for v in heights]
    for x in range(c.w):
        y, nxt = ys[x], ys[x+1]
        prev = ys[x-1] if x else y
        ch = '/' if nxt < y else '\\' if prev < y else '^' if prev > y and nxt > y else '_'
        c.dot(x, y, ch, cap if cap and heights[x] > .62 else line)
        for yy in range(y+1, bottom+1):
            c.dot(x, yy, ' ', line)
            snowy = cap and heights[x] > .58 and yy-y <= 1 + int(2*noise(x//3, seed))
            if snowy and noise(x, yy, seed) < .7:
                c.dot(x, yy, "^'.:"[int(noise(x, yy, 7)*4)], cap)
            elif noise(x, yy, seed) < body:
                c.dot(x, yy, rock[int(noise(x, yy, 3)*len(rock))], pick(fill, noise(x, yy, 5)))
    return ys


def pine(c, x, base, height, shade, seed=0, snow=False):
    """One pine in tiers of boughs. shade(x, y, side) inks a cell; side runs -1..1 across the tree."""
    crown = height - max(1, height//5)
    top = base-height+1
    for j in range(crown):
        y = top+j
        half = 0 if not j else 1 + (j-1)//3 + (j-1) % 3
        ledge = j and (j-1) % 3 == 2 or j == crown-1
        for dx in range(-half, half+1):
            ink = shade(x+dx, y, dx/(half or 1))
            if not j:
                ch = '^'
            elif not dx:
                ch = '|'
            elif ledge and abs(dx) < half:
                ch = '_'
            else:
                ch = '/' if dx < 0 else '\\'
            if snow and (not j or (j-1) % 3 == 0 and abs(dx) >= half-1 or noise(x+dx, y, seed) > .9):
                ch, ink = '*' if not j else '~', 255 if LIGHT[ink] > .3 else 110
            c.dot(x+dx, y, ch, ink)
    for y in range(top+crown, base+1):
        c.dot(x, y, '|', shade(x, y, 0))
        if height >= 9:
            c.dot(x-1, y, '|', shade(x-1, y, -1))
            c.dot(x+1, y, ' ', BLACK)


# --- Hearth -----------------------------------------------------------------------------

class Hearth:
    """A firebox seen from close up. The fire grows with the load it is given."""
    calm = False

    def __init__(self, w, h):
        self.w, self.h = w, h
        self.fire = Fire(w, max(2, h-5), (h-5)*.95)
        self.load = .3
        self.back = self.wall()
        for i in range(h+6):
            self.fire.step(self.fuel(i/11))

    def wall(self):
        """Firebricks, lit from below. Three brightnesses follow the fire."""
        layers = []
        for level in range(3):
            c = Canvas(self.w, self.h)
            for y in range(self.h-3):
                depth = y/max(1, self.h-4)
                for x in range(self.w):
                    course = (x + 5*(y % 2)) % 10
                    ch = '_' if course else '|'
                    glow = depth*.75 + .12*level + .12*noise(x//10 + y % 2*7, y) - .05
                    c.dot(x, y, ch, pick((232, 232, 233, 233, 234, 234, 235, 236, 52, 52), glow))
            layers.append(c)
        return layers

    def fuel(self, t):
        """A bed of coals with hot spots that wander, so tongues rise and fall apart."""
        w, power = self.w, .66 + .34*self.load
        bed = [.42 + .1*sin(x*1.9+t*3.1) + .08*sin(x*.23-t*1.1) for x in range(w)]
        n = max(3, w//9)
        for i in range(n):
            center = (i+.5)/n*w + w/n*.45*sin(t*(.21+.07*(i % 3)) + i*2.4)
            strength = .5 + .3*sin(t*(.37+.05*(i % 4)) + i*1.9)
            spread = w/n*(.32 + .08*sin(t*.13+i))
            for x in range(max(0, int(center-2.4*spread)), min(w, int(center+2.4*spread)+1)):
                bed[x] += strength*math.exp(-((x-center)/spread)**2)
        return bytearray(int(TOP*min(1, v*power)) for v in bed)

    def draw(self, c, t, load):
        self.load += (load-self.load)*.08
        fire = self.fire
        fire.advance(t, self.fuel, self.calm)
        c.load(self.back[int(noise(int(t*3.3), 17)*3)])
        fire.draw(c, 0, 1)
        sparks(c, t, c.w//2, c.h-4, c.w*.5, c.h-5, max(6, c.w//6))
        self.logs(c, t)

    def logs(self, c, t):
        """Two courses of split logs on a bed of coals. Cracks in the bark breathe."""
        w = c.w
        for course, (y, ink, hot) in enumerate(((c.h-4, 94, (88, 124, 160, 202)), (c.h-3, 130, (124, 166, 208, 221)))):
            x, i = -4 - 9*course, course*40
            while x < w:
                n = 14 + int(noise(i, 9)*14)
                c.put(x, y, '(@)', 180 if course else 137, 52)
                c.put(x+3+n, y, '(@)', 180 if course else 137, 52)
                for k in range(n):
                    crack = noise(i, k, 5)
                    glow = .5+.5*sin(t*(.9+crack*2)+k*1.3+i)
                    if crack < .28:
                        c.dot(x+3+k, y, '%#'[k % 2], pick(hot, glow*.999), 52)
                    else:
                        c.dot(x+3+k, y, '=-=~='[int(crack*5)], ink, 52)
                x += n+7+int(noise(i, 3)*3)
                i += 1
        for y in (c.h-2, c.h-1):
            for x in range(w):
                glow = .5+.5*sin(t*(.7+1.8*noise(x, y))+x*.9+y)
                c.dot(x, y, '.:.*:.%:*#'[int(noise(x, y, 4)*10)],
                      pick((52, 88, 124, 160, 196, 202, 208, 214), glow*.999), pick((16, 52, 52, 88), glow*.999))


# --- Night Shift ------------------------------------------------------------------------

ACCENTS = {'claude': 209, 'codex': 79, 'antigravity': 75, 'grok': 252, 'copilot': 141, 'local': 150, 'ollama': 180}
SPARE = (212, 220, 45, 203, 114, 147, 216, 123)
WARM = (22, 58, 58, 94, 94, 130, 136, 172, 178, 214)
EARTH = (235, 52, 58, 94, 94, 130, 130, 166, 172, 208, 214, 220)
DRIFT = (60, 67, 103, 110, 146, 180, 216, 223, 230, 231)
CODE = '{}<>/;=01()[]'


class Camper:
    """Who sits at the fire. state is 'wait', 'work' or 'idle'; count is how many tasks."""
    def __init__(self, tag, ink, state='idle', count=0):
        self.tag, self.ink, self.state, self.count = tag, ink, state, count


def accent(ident, index):
    return ACCENTS.get(ident, SPARE[index % len(SPARE)])


class Camp:
    """A clearing at night. The fire lights whatever faces it; everything else keeps the moon."""
    calm = False

    def __init__(self, w, h, snow):
        self.w, self.h, self.snow = w, h, snow
        self.ground = ground = h-5
        self.cx = w//2
        self.fw = max(7, min(21, w//6)) | 1
        self.fh = max(3, min(14, ground-3, int(h*.4)))
        self.fire = Fire(self.fw, self.fh, self.fh*1.25, seed=5)
        self.heat = .5
        self.sky = Sky(w, ground-1, (int(w*.82), max(3, ground//6), 2 if h < 30 else 3))
        self.lights = []
        self.far, self.near = self.plant()
        self.layers = [self.backdrop(level) for level in range(3)]
        for i in range(self.fh+4):
            self.fire.step(self.fuel(i/11))

    def plant(self):
        w, ground, cx = self.w, self.ground, self.cx
        rng = random.Random(4)
        far, near = [], []
        x = rng.randrange(3)
        while x < w:
            edge = abs(x-cx)/(w/2)
            if edge > .38:
                far.append((x, ground-1, min(ground-3, 3+int(edge*4+rng.random()*3)), rng.randrange(99)))
            x += 5+rng.randrange(5)
        tall = min(ground-2, max(7, int(self.h*.52)))
        for side in (-1, 1):
            x, k = cx + side*(w//2-4-rng.randrange(3)), 0
            while abs(x-cx) > w*.3 and tall-3*k > 5:
                near.append((x, ground, tall-3*k+rng.randrange(3)-1, rng.randrange(99)))
                x -= side*(9+rng.randrange(5))
                k += 1
        return far, sorted(near, key=lambda tree: tree[2])

    def shade(self, level, trunk, far):
        cx, fy = self.cx, self.ground-1
        reach, gain = self.w/3.6, (.82, 1, 1.16)[level]*(.55 if far else 1)
        facing = 1 if trunk > cx else -1
        cool = (234, 235, 236, 22, 235, 22) if far else (22, 22, 23, 23, 236, 29, 23)
        if self.snow:
            cool = (236, 238, 23, 60, 238) if far else (23, 23, 60, 24, 66, 238)

        def ink(x, y, side):
            lit = max(0, 1.25-math.hypot((x-cx)/2, y-fy)/reach)*gain*(.58-.42*side*facing)
            return pick(WARM, lit) if lit > .1 else cool[int(noise(x, y, 2)*len(cool))]
        return ink

    def backdrop(self, level):
        w, h, ground, cx, snow = self.w, self.h, self.ground, self.cx, self.snow
        c = Canvas(w, h)
        self.sky.paint(c)
        mountains(c, max(2, int(ground*.34)), ground-2, 21, 60, (235, 236, 237), 250 if snow else 103)
        reach, gain = w/3.4, (.82, 1, 1.16)[level]
        for y in range(ground-1, h):
            for x in range(w):
                lit = max(0, 1.18-math.hypot((x-cx)/2, (y-ground-1)*1.7)/reach)*gain
                r = noise(x, y, 11)
                if snow:
                    ch = '._~-\'.'[int(r*10)] if r < .6 else ' '
                    ink = pick(DRIFT, .3+lit*.7) if lit > .08 else (60, 67, 103, 60, 67)[int(r*50) % 5]
                else:
                    ch = '.,_-.`~_'[int(r*11)] if r < .72 else ' '
                    ink = pick(EARTH, lit) if lit > .08 else (234, 235, 236, 22, 235)[int(r*50) % 5]
                c.dot(x, y, '_' if y == ground-1 and ch == ' ' else ch, ink, BLACK)
        for x, base, height, seed in self.far:
            pine(c, x, base, height, self.shade(level, x, True), seed, snow)
        for x, base, height, seed in self.near:
            pine(c, x, base, height, self.shade(level, x, False), seed, snow)
        if snow and not level:
            # Strings of lights on the two trees nearest the fire, and something under them.
            for x, base, height, seed in self.near[:2]:
                for j in range(2, height - max(1, height//5)):
                    half = 1 + (j-1)//3 + (j-1) % 3
                    for dx in range(-half+1, half, 3):
                        if noise(x+dx, j, seed) < .7:
                            self.lights.append((x+dx+(j % 2), base-height+1+j, noise(dx, j, seed)))
        if snow:
            for x, base, height, seed in self.near[:2]:
                c.put(x-6, base, '[=+=]', 196)
                c.dot(x-4, base, '+', 226)
                c.put(x+2, base, '[|]', 40)
                c.dot(x+3, base, '|', 231)
                c.put(x+6, base, '[#]', 33)
            x = 0 if w >= 70 else -9
            c.blank(x, ground-2, ('  .-.  ', ' (o o) ', '<( : )>', '(__:__)'))
            c.art(x, ground-2, ('  .-.  ', ' (o o) ', '<( : )>', '(__:__)'), 255, {'<': 94, '>': 94, ':': 245, 'o': 245})
            c.dot(x+3, ground-1, '>', 208)
        return c

    def fuel(self, t):
        w = self.fw
        out = bytearray(w)
        for x in range(w):
            u = 2*(x+.5)/w-1
            bell = max(0, 1-u*u*1.1)**1.1
            flick = .82 + .14*sin(t*5.1+x*1.3) + .1*sin(t*2.3-x*.6) + .12*sin(t*.7)
            out[x] = int(TOP*min(1, 1.25*bell*flick*(.72+.28*self.heat)))
        return out

    def seats(self, n):
        """Where everyone sits: big figures if they all fit, small ones if not, the rest in the tent."""
        span = self.cx - 5 - self.fw//2
        for big in (True, False):
            need, gap, most = (10, 7, 15) if big else (7, 5, 10)
            per = (span-gap)//need + 1 if span >= gap else 0
            if not big or self.h >= 20 and 2*per >= n:
                break
        # When some must wait in the tent, it takes the last seat on the right.
        shown = n if n <= 2*per else max(0, 2*per-1)
        each = (shown+1)//2
        slot = need if each < 2 else max(need, min(most, (span-gap)//(each-1)))
        places = []
        for i in range(shown):
            side, k = (-1, 1)[i % 2], i//2
            places.append((self.cx + side*(self.fw//2 + gap + k*slot), self.ground+1+(k % 2 if big else 0), side, k))
        tent = self.cx + (self.fw//2 + gap + (per-1)*slot) if shown < n and per else None
        return big, places, tent

    def draw(self, c, t, campers):
        w, h, ground, cx, snow = self.w, self.h, self.ground, self.cx, self.snow
        working = sum(1 for who in campers if who.state == 'work')
        self.heat += (min(1, .25+working/3)-self.heat)*.05
        # The whole clearing brightens and dims with the fire, a few times a second.
        level = int(noise(int(t*3.3), 17)*3)
        c.load(self.layers[level])
        self.sky.draw(c, t)
        top = ground-self.fh+1
        # Smoke leans with the wind and thins as it climbs.
        for i in range(max(8, self.fh*2)):
            age = (t*(.07+i % 4*.015)+i*.618) % 1
            x = cx + int((6+10*age)*sin(i*1.9+t*.33)*age + 9*age*age)
            y = top - 1 - int(age*(top-2))
            if 0 < y < top and 0 <= x < w and c.rows[y][x] in " .'+" and c.paper[y][x] == BLACK:
                c.dot(x, y, '~(.)\'`'[(i+int(t*2)) % 6], (240, 239, 238, 237, 236, 235, 234)[int(age*7)])
        if snow:
            self.festive(c, t)
        elif w >= 60:
            for i in range(7):
                x = int(noise(i, 31)*w*.3 + 3*sin(t*.31+i*2)) + (0 if i % 2 else int(w*.7))
                y = ground-2-int(noise(i, 32)*5 + 1.5*sin(t*.23+i))
                glow = sin(t*(1.1+.3*i)+i*2.2)
                if glow > .2 and 0 <= x < w and 0 < y < h:
                    c.dot(x, y, '*' if glow > .8 else '.', 190 if glow > .6 else 148)
        self.fire.advance(t, self.fuel, self.calm)
        x0 = cx-self.fw//2
        c.put(x0-2, ground+1, ' '*(self.fw+4), BLACK, 52)
        self.fire.draw(c, x0, top)
        sparks(c, t, cx, top+2, self.fw*.7, min(top, self.fh+4), 5+self.fw//2)
        hot = (130, 172, 214)[level]
        c.art(cx-4, ground, ('.\\\\|//.',), hot, {'|': 94, '.': 208})
        ring = ''.join('oO0oQOo0'[i*5 % 8] for i in range(self.fw+4))
        c.put(x0-2, ground+1, ring, (137, 180, 223)[level], 52)
        big, places, tent = self.seats(len(campers))
        order = sorted(range(len(places)), key=lambda i: places[i][1])
        for i in order:
            x, feet, side, k = places[i]
            (self.figure if big else self.small)(c, t, x, feet, side, k, campers[i], i, level)
        for (x, feet, side, k), who in zip(places, campers):
            self.tag(c, x, feet+1+(0 if big else k % 2), who)
        if tent is not None:
            art = ('   /\\   ', '  /  \\  ', ' / /\\ \\ ', '/_/  \\_\\')
            c.blank(tent-4, ground-2, art)
            c.art(tent-4, ground-2, art, (144, 180, 187)[level])
            rest = campers[len(places):]
            c.put(tent-1, ground+1, '  ', BLACK, 220 if any(who.state == 'wait' for who in rest) else 94)
            text = f'[+{len(rest)}]'
            c.put(tent-len(text)//2, ground+2, text, 250, BLACK)
        self.visitor(c, t)
        if snow:
            for i in range(w*h//26):
                layer = i % 3
                x = int(noise(i, 1)*w + 2.5*sin(t*(.3+.2*layer)+i) + t*(.5+.6*layer)) % w
                y = int(noise(i, 2)*(h-1) + t*(1.1, 2, 3.3)[layer]) % (h-1)
                if c.paper[y][x] == BLACK and c.rows[y][x] in ' .,_-~\'`':
                    c.dot(x, y, ".'*"[layer], (244, 250, 255)[layer])

    def face(self, t, who, i, idle):
        if who.state == 'wait':
            return 'O.O', 226
        eyes = ('o.o', '^.^', '-.-', 'o.o')[idle] if who.state == 'idle' else 'o.o'
        if eyes != '-.-' and (t*.9+i*1.7) % 5 < .2:
            eyes = '-.-'
        return eyes, 153 if who.state == 'work' else 231

    def tag(self, c, x, y, who):
        if not who.tag:
            return
        text = f'[{who.tag}]' if who.count < 2 else f'[{who.tag} x{who.count}]'
        x = max(0, min(self.w-len(text), x-len(text)//2))
        if who.state == 'wait':
            c.put(x, y, text, BLACK, 220)
        else:
            c.put(x, y, text, who.ink, BLACK)

    def figure(self, c, t, x, feet, side, k, who, i, level):
        """A seated camper, nine cells wide, with a prop for what its agent is doing."""
        skin = ((180, 223, 230) if k < 2 else (144, 180, 187))[level]
        idle = int(noise(i, int(t/23+i*.37))*4)
        if idle == 0 and k:
            idle = 1
        eyes, glint = self.face(t, who, i, idle)
        # A little darkness around each figure keeps it apart from the trees behind.
        for y in range(feet-4, feet):
            c.put(x-5, y, ' '*11, BLACK, BLACK)
        if self.snow:
            c.art(x-1, feet-4, ('/^\\',), 196)
            c.dot(x+2*side, feet-4, 'o', 255)
            c.put(x-2, feet-3, '{~~~}', 255, BLACK)
        else:
            lamp = who.ink if who.state != 'work' or int(t*3+i) % 2 else 231
            c.dot(x, feet-4, 'o', lamp)
            c.put(x-2, feet-3, '.-|-.', skin, BLACK)
        c.put(x-3, feet-2, '( '+eyes+' )', skin, BLACK)
        c.put(x-1, feet-2, eyes, glint)
        c.put(x-3, feet-1, '/|___|\\', skin, BLACK)
        c.put(x-2, feet-1, '|___|', who.ink)
        c.put(x-4, feet, '[=======]', 94, BLACK)
        c.dot(x-2, feet, 'd', who.ink)
        c.dot(x+2, feet, 'b', who.ink)
        out = side
        if who.state == 'work':
            c.put(x-2, feet-1, ('[</>]', '[{ }]', '[=>_]', '[</>]', '[.. ]')[int(t*2.2+i) % 5], 159, 24)
            for n in range(3):
                age = (t*.45+n/3+i*.21) % 1
                yy = feet-5-int(age*4)
                xx = x+(n-1)*2+int(1.5*sin(t+n+i))
                if 0 < yy and 0 <= xx < c.w and c.rows[yy][xx] in " .'+" and c.paper[yy][xx] == BLACK:
                    c.dot(xx, yy, CODE[int(noise(int(t*.45+n/3+i*.21), n, i)*len(CODE))], who.ink if age < .55 else 240)
        elif who.state == 'wait':
            beam = (220, 226, 229, 226)[int(t*3) % 4]
            c.put(x+out*5-1, feet-4, '(?)', BLACK, beam)
            c.dot(x+out*5, feet-3, '|', 250)
            c.dot(x+out*5, feet-2, '|', 250)
            c.dot(x+out*4, feet-1, '/' if out > 0 else '\\', skin)
        elif idle == 0:
            done = (t*.05+i*.3) % 1
            c.dot(x-side*4, feet-1, '-', 94)
            c.dot(x-side*5, feet-1, 'o', (255, 230, 223, 222, 179, 137, 208)[int(done*7)])
        elif idle == 1:
            c.dot(x-side*4, feet-1, 'U', 252)
            c.dot(x-side*4, feet-2, "'~ `"[int(t*2+i) % 4], 245)
        elif idle == 2:
            c.dot(x+out*4, feet-3-int(t*.7+i) % 2, 'z', 250)
            c.dot(x+out*5, feet-5+int(t*.7+i) % 2, 'Z', 244)

    def small(self, c, t, x, feet, side, k, who, i, level):
        skin = (180, 223, 230)[level]
        idle = int(noise(i, int(t/23+i*.37))*4)
        eyes, glint = self.face(t, who, i, idle)
        for y in range(feet-3, feet):
            c.put(x-3, y, ' '*7, BLACK, BLACK)
        c.put(x-1, feet-2, '/^\\' if self.snow else '.-.', 196 if self.snow else skin, BLACK)
        c.put(x-2, feet-1, '('+eyes+')', skin, BLACK)
        c.put(x-1, feet-1, eyes, glint)
        c.put(x-2, feet, '/|_|\\', skin, BLACK)
        c.put(x-1, feet, '|_|', who.ink)
        if who.state == 'work':
            c.put(x-1, feet, ('[=]', '[-]')[int(t*3+i) % 2], 159, 24)
            age = (t*.45+i*.21) % 1
            c.dot(x+int(sin(t+i)), feet-3-int(age*3), CODE[int(noise(int(t*.45+i*.21), i)*len(CODE))], who.ink)
        elif who.state == 'wait':
            c.put(x-1, feet-3, '(?)', BLACK, (220, 226, 229, 226)[int(t*3) % 4])
        elif idle == 2:
            c.dot(x+side*2, feet-3, 'z', 250)

    def visitor(self, c, t):
        """Something small crosses the clearing every minute and a half."""
        age = t % 89 - 44
        if 0 < age < 11:
            x = int(age*(c.w+10)/11)-9
            legs = ('/\\ /\\', '\\/ \\/')[int(t*5) % 2]
            c.art(x, c.h-3, ('~(=o.o=)',), 245, {'o': 226, '~': 240})
            c.art(x+2, c.h-2, (legs,), 240)

    def festive(self, c, t):
        for n, (x, y, phase) in enumerate(self.lights):
            if (t*.8+phase*7) % 3 > .5:
                c.dot(x, y, 'o', (196, 46, 226, 51, 201, 208)[(n+int(t*.5+phase*3)) % 6])
        for x, base, height, seed in self.near[:2]:
            c.dot(x, base-height+1, '*', (226, 229, 231, 229)[int(t*4) % 4])
        age = t % 61 - 24
        if 0 < age < 10:
            x = int(age*(c.w+30)/10)-28
            y = 2+int(2*sin(age*.6))
            gallop = int(t*6) % 2
            c.art(x, y, ('          ,_y   ,_y   ,_y', '\\_#_/~~~~~/  )~~/  )~~/  )*'), 180, {'#': 196, '*': 196, '~': 240, 'y': 137})
            c.art(x+10, y+2, (("/|    /|    /|", "|\\    |\\    |\\")[gallop],), 137)


# --- Midnight Freight -------------------------------------------------------------------

ENGINE = ("  __________              ___    ",
          " |          |   _    _    | |    ",
          " |          |__( )__( )___|_|_   ",
          " |__________|________________|_\\_ ",
          "'=(@)==(@)==(@)==(@)-(o)-(o)--\\_>")
CARS = {
    'box': (' _________ ', '|   | |   |', "'-oo---oo-'"),
    'tank': ('  __.-.__  ', '(_________)', "'-oo---oo-'"),
    'coal': (' .:.:.:.:. ', '\\_________/', "'-oo---oo-'"),
    'logs': ('  (=)(=)   ', '_(=)(=)(=)_', "'-oo---oo-'"),
    'coach': (' _________ ', '|[][][][]|', "'-oo---oo-'"),
    'caboose': ('    _[]_   ', '|_[]__[]_|', "'-oo---oo-'"),
}
FREIGHT = ('box', 'tank', 'coal', 'logs', 'box', 'coal')
CAR_INKS = {'box': 174, 'tank': 252, 'coal': 248, 'logs': 137, 'coach': 153, 'caboose': 217}
CAR_PAPERS = {'box': 52, 'tank': 238, 'coal': 236, 'logs': None, 'coach': 24, 'caboose': 88}
SMALL_ENGINE = (' __][_  ', '<[_____]')
STATION = ('        ___________        ',
           '  _____/LUMEN FALLS\\_____  ',
           ' /_______________________\\ ',
           ' | [#]  [#]  |^|  [#] [#] | ',
           ' |___________|_|__________| ')
UNITS = (11, 7)


class Track:
    """Latch a consist at departure so a short transfer can finish crossing."""
    speeds = (10, 13)

    def __init__(self, index):
        self.index = index
        self.departure = self.cars = None

    def train(self, t, width, rate):
        speed, unit = self.speeds[self.index], UNITS[self.index]
        if self.departure is not None and (self.cars or not rate):
            head = int((t-self.departure)*speed)-unit
            if head < width+unit*(self.cars+3):
                return head, self.cars
            self.departure = None
        # A lone inspection engine occasionally visits an idle line.
        if not rate and (t+self.index*19) % 48 > 2:
            return None
        self.cars = min(22, 1+int(math.log2(1+rate/16384))) if rate else 0
        start = width*(.35+.18*self.index) if t < 2 else 0
        self.departure = t-start/speed
        return int(start)-unit, self.cars


class Railway:
    """A valley at night. Downloads cross the near line to the right, uploads the viaduct to the left."""
    calm = False

    def __init__(self, w, h):
        self.w, self.h = w, h
        self.rail = h-4
        self.bank = self.rail-5
        self.deck = max(5, int(h*.42))
        self.piers = max(1, min(5, (self.bank-self.deck)//2))
        self.sky = Sky(w, self.deck-2, (int(w*.2), max(3, self.deck//4), 2 if h < 30 else 3), seed=12)
        self.station = int(w*.58)
        self.back = self.backdrop()

    def backdrop(self):
        w, h, deck, rail, bank = self.w, self.h, self.deck, self.rail, self.bank
        c = Canvas(w, h)
        self.sky.paint(c)
        mountains(c, max(2, int(deck*.18)), deck-1, 5, 103, (236, 237, 238, 60, 238), 252, 1, .6, '.:.\'/\\')
        hills = mountains(c, max(3, int(deck*.66)), deck-1, 9, 65, (22, 22, 23, 22, 29), None, .5, .8, "^^'^\"A")
        # A village on the near slope.
        self.windows = [(x, min(deck-1, hills[x]+1+int(noise(x, 3)*2))) for x in range(w) if noise(x, 77) < .08 and hills[x] < deck-2]
        # The lake.
        for y in range(deck, bank):
            for x in range(w):
                r = noise(x, y, 6)
                if r < .45:
                    c.dot(x, y, '~-_~-'[int(r*11)], (17, 18, 24, 18, 24, 25, 31)[int(r*70) % 7])
        # The viaduct, and what the water keeps of it.
        c.put(0, deck, '='*w, 250)
        for x in range(-3, w, 9):
            c.put(x+2, deck+1, '/"""""\\', 242)
            for y in range(deck+1, deck+1+self.piers):
                c.put(x, y, '||', 245 if y == deck+1 else 241)
            for y in range(deck+1+self.piers, bank):
                if noise(x, y, 2) < .7:
                    c.dot(x + (y % 2), y, ':', 237)
        # The near bank.
        for y in range(bank, h):
            for x in range(w):
                r = noise(x, y, 8)
                edge = y == bank
                if r < (.9 if edge else .55):
                    c.dot(x, y, '_' if edge and r > .3 else '.,\'`"_-'[int(r*13) % 7], (22, 234, 22, 236, 58, 235)[int(r*60) % 6])

        def moonlit(x, y, side):
            return (23, 66, 23)[int(noise(x, y)*3)] if side < -.2 else (22, 235, 22, 236)[int(noise(x, y)*4)]
        for i, x in enumerate((4, 13, 20, w-7, w-17)):
            if abs(x-self.station-13) > 20 and w >= 60:
                pine(c, x, rail-1, max(5, min(self.rail-self.deck-3, 7+int(noise(i, 5)*5))), moonlit, i)
        c.put(0, rail, '='*w, 245)
        c.put(0, rail+1, ''.join('#' if x % 4 == 1 else '-' for x in range(w)), 238)
        x = self.station
        if w >= 60:
            c.blank(x, rail-6, STATION)
            c.art(x, rail-6, STATION, 180, {'#': 220, '^': 220, '_': 137, '=': 137, 'L': 229, 'U': 229, 'M': 229, 'E': 229,
                                             'N': 229, 'F': 229, 'A': 229, 'S': 229})
            c.put(x-3, rail-1, '='*(len(STATION[0])+6), 137, BLACK)
            for lamp in (x-3, x+len(STATION[0])):
                c.put(lamp, rail-4, '(*)', 229)
                c.put(lamp+1, rail-3, '|', 244)
                c.put(lamp+1, rail-2, '|', 244)
        return c

    def draw(self, c, t, rates, tracks):
        w, h, deck, rail, bank = self.w, self.h, self.deck, self.rail, self.bank
        c.load(self.back)
        self.sky.draw(c, t)
        for i, (x, y) in enumerate(self.windows):
            if (t*.05+noise(i, 2)) % 1 > .12:
                c.dot(x, y, '.', (220, 214, 222)[i % 3])
        # The moon lies in the lake as a broken path that widens toward the shore.
        mx = self.sky.moon[0]
        for y in range(deck+1, bank):
            reach = 2+(y-deck)//2
            for k in range(-reach, reach+1):
                x = mx+k+int(1.5*sin(t*.9+y*1.7))
                if 0 <= x < w and c.rows[y][x] not in '|/"\\' and noise(x, y, int(t*2.5)) < .5-.06*abs(k):
                    c.dot(x, y, '~' if noise(x, y) < .7 else '-', (230, 229, 187, 144, 101, 240, 238)[min(6, abs(k))])
        if w >= 60:
            x = self.station
            for i, dx in enumerate((4, 9, 19, 23)):
                if noise(i, int(t/31)) < .85:
                    c.put(x+dx, rail-3, '#', 220, (214, 220, 214, 221)[int(t*1.3+i*1.7) % 4])
            c.put(x+14, rail-3, '^', 16, 220)
        far = tracks[1].train(t, w, rates[1])
        near = tracks[0].train(t, w, rates[0])
        # A lamp at each end of a line: red while a train is on it.
        for busy, x, y in ((near, w-4, rail-1), (far, 1, deck-1)):
            c.put(x, y-2, '(o)', (196 if int(t*2) % 2 else 88) if busy else 46, BLACK)
            c.put(x+1, y-1, '|', 244)
            c.put(x+1, y, '|', 244)
        if far:
            self.far_train(c, t, *far)
        if near:
            self.near_train(c, t, tracks[0], *near)

    def far_train(self, c, t, head, cars):
        w, y, deck = self.w, self.deck-2, self.deck
        x = w-head-8
        c.blank(x, y, SMALL_ENGINE)
        c.art(x, y, SMALL_ENGINE, 250, {'<': 229})
        c.dot(x+3, y+1, '_', 208)
        for k in range(6):
            age = k/6 + (t*1.3) % (1/6)
            xx, yy = x+4+int(age*11), y-1-int(age*3.5)
            if 0 <= xx < w and yy > 0 and c.rows[yy][xx] in " .'+":
                c.dot(xx, yy, 'oOo~.\''[k], (252, 248, 244, 240, 238, 236)[k])
        for j in range(cars):
            cx = x+8+j*7
            last = j == cars-1 and cars > 2
            art = ('.-----.', '=[:::]') if not last else ('.--n--.', '=[:_:]')
            c.blank(cx, y, art)
            c.art(cx, y, art, 160 if last else (110, 131, 250, 137)[j % 4], {':': 221 if (j+cars) % 3 else 239})
        # Lit windows trail in the water under the arches.
        for j in range(cars+1):
            for k in (2, 4):
                rx = x+1+j*7+k
                for depth in range(1, self.bank-deck):
                    xx = rx+int(1.3*sin(t*1.1+depth*1.9+j))
                    if 0 <= xx < w and c.rows[deck+depth][xx] not in '|/"\\' and noise(xx, depth, int(t*3)) < .75-.1*depth:
                        c.dot(xx, deck+depth, ':' if depth < 3 else '.', (221, 178, 136, 94, 58)[min(4, depth-1)])

    def near_train(self, c, t, track, head, cars):
        w, y = self.w, self.rail-5
        x = head-len(ENGINE[0])+UNITS[0]
        spin = int(t*8)
        # The roof line is only as wide as the cab and the stack, so what stands behind the boiler shows above it.
        c.blank(x, y+1, ENGINE[1:])
        # The cab stands a row taller than the boiler and the stack rises at the front.
        for row, lo, hi in ((1, 1, 13), (1, 26, 29), (2, 1, 30), (3, 1, 32)):
            c.put(x+lo, y+row, ' '*(hi-lo), BLACK, 236)
        c.art(x, y, ENGINE, 252, {'@': 255, 'o': 252, '=': 247, '>': 250, "'": 244, '-': 244})
        c.put(x+2, y+3, '__________', 196)
        c.put(x+3, y+1, '[]', 16, 220)
        c.put(x+7, y+1, '[]', 16, 220)
        c.put(x+3, y+4, '@', (202, 208, 214, 208)[spin % 4])
        for wheel in (3, 9, 15):
            c.put(x+wheel+2, y+4, ('==', '=-', '--', '-=')[spin % 4], 250)
        # The headlamp reaches a little way down the line.
        c.put(x+30, y+2, 'D', 16, 229)
        for k in range(1, 26):
            xx = x+32+k
            if 0 <= xx < w:
                fade = (229, 228, 222, 221, 185, 179, 143, 137, 101, 95, 59, 240, 238)[k//2]
                c.ink[self.rail][xx] = fade
                if k < 12 and c.rows[y+3][xx] in " .,'`\"_-" and not self.station-3 <= xx <= self.station+30:
                    c.dot(xx, y+3, '-', fade)
        # Steam: each puff stays where it left the stack and climbs as the engine pulls away.
        for k in range(18):
            born = int(t*3.5)/3.5 - k/3.5
            age = t-born
            px = int((born-track.departure)*track.speeds[0])-len(ENGINE[0])+27 + int(age*1.2+sin(k+age))
            py = y-1-int(age*1.4)
            step = min(13, int(age*2.8))
            if 0 <= px < w and 0 < py and c.rows[py][px] in " .'+*~-_" and c.paper[py][px] == BLACK:
                c.dot(px, py, 'oO8@O()o~.\'`.,'[step], (255, 253, 251, 249, 247, 245, 243, 241, 240, 239, 238, 237, 236, 235)[step])
        kinds = FREIGHT if cars > 3 else ('coach',)
        seed = int(track.departure*7) if track.departure else 0
        for j in range(cars):
            cx = x-11*(j+1)+1
            if cx > w or cx < -12:
                continue
            kind = 'caboose' if j == cars-1 and cars > 2 else kinds[int(noise(j, seed)*len(kinds))]
            art = CARS[kind]
            c.blank(cx, y+2, art)
            if CAR_PAPERS[kind]:
                c.put(cx, y+3, ' '*len(art[1]), BLACK, CAR_PAPERS[kind])
            c.art(cx, y+2, art, CAR_INKS[kind], {'o': 252, "'": 244, '-': 244, '.': 248, ':': 242, '(': 180, ')': 180, '=': 137})
            if kind == 'coach':
                for k in (1, 3, 5, 7):
                    c.put(cx+k, y+3, '[]', 16, 221 if noise(j, k, seed) < .8 else 240)
            elif kind == 'caboose':
                c.put(cx+2, y+3, '[]', 16, 221)
                c.put(cx+6, y+3, '[]', 16, 221)
                c.dot(cx-1, y+3, '*', 196 if int(t*2) % 2 else 88)
