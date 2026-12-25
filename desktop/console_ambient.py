# SPDX-License-Identifier: GPL-2.0-or-later
"""After Hours. Only sample() touches the desktop. Pictures use aggregate readings."""
import curses
import datetime
import math
import os
import random
import time

import console_art
from console_lists import Command
import console_home as home
from console_dashboard import Samples
from console_monitor import METRICS, reading

NAMES = ('hearth', 'campfire', 'railway', 'christmas')
TITLES = ('Hearth', 'Night Shift', 'Midnight Freight', 'Night Shift  /  Christmas')
# Indexed terminal colors on a solid night sky. Keep every sprite one cell per glyph.
NIGHT = (233, 237, 240, 245, 250, 255, 24, 37, 115, 52, 88, 160, 202, 208, 220, 229)
AMBER = (232, 234, 236, 94, 173, 223, 52, 130, 215, 52, 88, 166, 202, 214, 220, 230)
FROST = (233, 235, 238, 245, 252, 255, 25, 38, 87, 17, 19, 26, 33, 45, 123, 195)
COALS = ' .:;+xX%#@'
STORIES = ('Someone has been roasting the same marshmallow for 47 minutes.',
           'A raccoon has requested access to the pantry.',
           'The kettle is thinking.',
           'An owl hoots twice. Nobody remembers the password.')
NORTH = ('Workshop  *  Checking the list again.', 'Sleigh Ops  *  Clearing the runway.',
         'Kitchen  *  Verifying the cookie-to-milk ratio.', 'Rudolph  *  Beacon online.')


class Canvas:
    def __init__(self, w, h):
        self.w, self.h = w, h
        self.rows = [[' '] * w for _ in range(h)]
        self.colors = [bytearray(w) for _ in range(h)]

    def put(self, x, y, text, ink):
        if y < 0 or y >= self.h or x >= self.w:
            return
        text = text[max(0, -x):self.w-x]
        x = max(x, 0)
        self.rows[y][x:x+len(text)] = text
        self.colors[y][x:x+len(text)] = bytes([ink]) * len(text)

    def paint(self, screen, palette, colors):
        attrs = [palette.pair(c, colors[0]) for c in colors] if palette.rich else [
            curses.A_BOLD if i >= 12 or i in (5, 8) else 0 for i in range(16)]
        for y, (row, inks) in enumerate(zip(self.rows, self.colors)):
            line = ''.join(row)
            start = 0
            for x in range(1, self.w+1):
                if x == self.w or inks[x] != inks[start]:
                    screen.addstr(y, start, line[start:x], attrs[inks[start]])
                    start = x
        screen.refresh()


def fire(c, center, base, width, height, t, load):
    # Advect the ridges sideways more strongly near the tips.
    left = center - width//2
    sin = math.sin
    peaks = [.54 + .25*load + .16*sin(i*.34+t*2) + .13*sin(i*.75-t*3)
             + .1*sin(i*1.65+t*4) for i in range(width)]
    ripple = [.08*sin(i-t*6) for i in range(width+2*height)]
    for j in range(height):
        k = j/height
        drift = round(k*(2*sin(t*3-k*5) + 1.5*sin(k*11-t*4)))
        for i in range(width):
            edge = 1 - abs(2*i/width-1)**3 if width < c.w else 1
            heat = (peaks[(i+drift) % width]*edge-k)*1.36 + ripple[j*2+i]
            if heat <= 0:
                continue
            level = min(9, 1+int(heat*9))
            x = left+i
            if 0 <= x < c.w:
                c.rows[base-j][x] = COALS[level]
                c.colors[base-j][x] = 9 + level*6//9
    for i in range(width//2):
        age = (t*(.22+i%5*.04)+i*.618) % 1
        x = center + int(width*.42*sin(i*77)+age*3*sin(i+t*2))
        c.put(x, base-int(age*(base+1)), '.*+'[i%3], 14-int(age*5))


def sky(c, t, snow=False):
    rng = random.Random(73)
    for i in range(c.w*c.h//16):
        x, y = rng.randrange(c.w), rng.randrange(c.h)
        if snow and i%2:
            c.put((x+int(t+2*math.sin(t+y))) % c.w, int(y+t*(1+i%3)) % c.h, '.*'[i%3 == 0], 4)
        elif y < c.h*.55:
            c.put(x, y, '+.'[i%7 != 0], 4 if math.sin(t+i) > .88 else 2)
    for i, row in enumerate((" ,--.", "(:   ", " ‘---")):
        c.put(c.w*4//5, i+1, row, 15)
    if t%73 < 2 and t > 2:
        c.put(int(t%73*c.w/2), 1+int(t%73), '---*', 5)


def camp(c, t, active, waiting, snow):
    sky(c, t, snow)
    mid, ground = c.w//2, c.h-4
    for x in range(0, c.w, 2):
        y = ground - int(c.h*(.22+.13*math.sin(x*.116)+.09*math.sin(x*.32)))
        c.put(x, y, '/\\', 2)
        c.put(x, ground+1, '._' if x%6 else '  ', 3 if snow else 1)
    for side in (-1, 1):
        for i in range(max(1, c.w//32)):
            x = mid + side*(c.w//3+i*7)
            size = min(14, c.h//3+i%3)
            c.put(x, ground, '|', 3)
            for j in range(size):
                r = min(5, (j+1)//2)
                c.put(x-r, ground-size+j, '/' + ('_' if snow else '^')*max(0, 2*r-1)+'\\', 6+j%2)
                if snow and j%2:
                    c.put(x+r//2, ground-size+j, 'o', 11 if j%4 == 1 else 14)
            if snow:
                c.put(x, ground-size-1, '*', 14)
    for i in range(4 if c.w >= 76 else 2):
        x = mid + (-1 if i%2 == 0 else 1)*(min(14, c.w//3)+i//2*13)
        y = ground - (2 if i >= 2 else 0)
        asleep = i >= active+waiting
        eyes = '-.-' if asleep or (t+i)%5 < .2 else 'o.o'
        if snow:
            c.put(x-1, y-5, r' /\_', 11)
        hat = '/___\\o' if snow else ' .-. '
        c.put(x-2, y-4, hat, 11 if snow else 4)
        c.put(x-2, y-3, '('+eyes+')', 15 if math.sin(t*5+i) > 0 else 13)
        c.put(x-3, y-2, ' /===\\ ' if snow else ' /|_|\\ ', 11 if snow else 8)
        c.put(x-3, y-1, ' /   \\ ' if asleep else '[_____]', 4)
        c.put(x-3, y, ' /   \\ ', 3)
        if i < waiting:
            c.put(x+4, y-4, '?', 15)
            c.put(x+3, y-3, '[#]', 14)
        elif asleep:
            c.put(x+3, y-4-int(t%3), 'z', 3)
        else:
            c.put(x-1, y-1, ('---', '-_-', '_--')[int(t*4+i)%3], 8)
    c.put(mid-6, ground, r'===\\\///===', 12)
    fire(c, mid, ground-1, min(15, c.w//3), max(3, c.h//3), t, min(1, active/4))
    for dx in range(-10, 11):
        c.put(mid+dx, ground+1, '._'[dx%2], 9+int(4*(1-abs(dx)/11)))
    if snow and 24 < t%60 < 36:
        c.put(int((t%60-24)*(c.w+24)/12)-24, 3, r'\___/~~>o<~~>o<~~>o<', 14)
    if snow:
        c.put(mid-5, ground+1, '[=|=] [|]', 11)
    if 44 < t%89 < 55:
        c.put(int((t%89-44)*c.w/11)-6, ground+1, r'=(o.o)~', 4)


class Track:
    """Latch a consist at departure so a short transfer can finish crossing."""
    def __init__(self, index):
        self.index = index
        self.departure = self.cars = None

    def train(self, t, width, rate):
        speed = 10+self.index*3
        if self.departure is not None and (self.cars or not rate):
            head = int((t-self.departure)*speed)-8
            if head < width+8*self.cars:
                return head, self.cars
            self.departure = None
        # A lone inspection engine occasionally visits an idle line.
        if not rate and (t+self.index*19) % 48 > 2:
            return None
        self.cars = min(22, 1+int(math.log2(1+rate/16384))) if rate else 0
        start = width*(.35+.18*self.index) if t < 2 else 0
        self.departure = t-start/speed
        return int(start)-8, self.cars


def railway(c, t, rates, tracks):
    sky(c, t)
    for x in range(c.w):
        y = int(c.h*(.32+.085*math.sin(x*.13)+.045*math.sin(x*.37)))
        for j in range(y, c.h//2):
            c.put(x, j, '/\\'[x%2] if j == y else ':', 2 if j == y else 1)
    x = c.w*2//3-7
    for j, row in enumerate(('  __________  ', ' / LUMEN    \\ ', '/____________\\', '| []  ||  [] |')):
        c.put(x, c.h//2-4+j, row, 14 if j == 3 else 4)
    # The signal lamps remain visible between trains.
    for index, speed in enumerate(rates):
        y = c.h//2+index*max(4, c.h//4)+3
        c.put(0, y, '=='*(c.w//2+1), 3)
        c.put(0, y+1, ' |  '*(c.w//4+1), 2)
        c.put(c.w-4 if not index else 2, y-2, 'o', 8 if speed else 11)
        c.put(c.w-4 if not index else 2, y-1, '|', 3)
        train = tracks[index].train(t, c.w, speed)
        if not train:
            continue
        head, cars = train
        direction = 1 if not index else -1
        if index:
            head = c.w-head-8
        for j in range(cars):
            pos = head-direction*8*(j+1)
            c.put(pos, y-2, '-[####]-', 6+j%3 if not index else 12+j%3)
            c.put(pos, y-1, ' o    o ', 4)
        c.put(head, y-3, '  _||__ ' if not index else ' __||_  ', 4)
        c.put(head, y-2, '|_____/>' if not index else '<\\_____|', 15)
        c.put(head, y-1, ' O-O-oo ', 5)
        for j in range(3):
            c.put(head+3-direction*(j*3+int(t*4)%3), y-4-j, 'oO.'[j], 3-j)


class Ambient:
    hide_cursor = True

    def __init__(self, view, args):
        if len(args) > 1 or args and args[0] not in NAMES:
            raise ValueError('Use /ambient hearth, campfire, railway or christmas.')
        today = datetime.date.today()
        self.index = NAMES.index(args[0]) if args else (3 if (today.month, today.day) == (12, 25) else 0)
        self.theme = self.mode = 0
        self.paused = self.help = self.full = False
        self.motion = view.prefs['motion'] == 'system'
        self.economy = bool(os.getenv('SSH_CONNECTION'))
        self.icons = os.getenv('TERM_PROGRAM') == 'LumenStepTerminal' and view.palette.rich
        self.t = self.due = 0
        self.personal = None
        self.tracks = [Track(0), Track(1)]
        self.last = time.monotonic()
        self.samples = Samples()
        self.refresh()

    def sample(self):
        state = home._fetch('status')
        self.still = not self.motion or console_art.reduced_motion() or state.get('reduced_motion')
        self.active = self.waiting = 0
        self.tasks = 'Agents unavailable'
        self.label = ''
        if home._hidden(state):
            if self.personal is not None:
                self.tracks = [Track(0), Track(1)]
            self.personal = None
            self.samples = Samples()
            self.label = 'Offline' if state.get('unavailable') else 'Details hidden'
            return
        personal = state.get('personal_login') is True
        if personal != self.personal:
            self.samples = Samples()
            self.tracks = [Track(0), Track(1)]
            self.personal = personal
        if personal:
            self.samples.system(state.get('battery'))
            self.samples.network(state.get('device'), False)
        else:
            self.label = 'Sample'
            self.samples.preview()
        if self.index in (1, 3):
            data = home._fetch('agents')
            counts = data.get('counts')
            if isinstance(counts, dict) and not home._private(data):
                self.waiting = sum(home._count(counts, k) for k in ('Permission', 'Needs answer'))
                self.active = sum(home._count(counts, k) for k in ('Running', 'Stopping'))
                self.tasks = f'{self.active} working   Waiting for input {self.waiting}'

    def refresh(self):
        now = time.monotonic()
        if now >= self.due:
            self.sample()
            self.due = now+1
        if not self.paused and not self.still:
            self.t += min(.3, now-self.last)
        self.last = now
        interval = .25 if self.economy else .083
        self.next_tick = self.due if self.paused or self.still else min(self.due, now+interval)

    def close(self):
        self.next_tick = None

    def key(self, view, key):
        if key == '?' or self.help and key == '\x1b':
            self.help = not self.help
        elif key in ('\x1b', '\x03', 'q'):
            return 'back'
        elif key in (curses.KEY_LEFT, curses.KEY_RIGHT):
            self.index = (self.index + (1 if key == curses.KEY_RIGHT else -1)) % len(NAMES)
            self.due = 0
        elif key == ' ':
            self.paused = not self.paused
        elif key == 'f':
            self.full = not self.full
        elif key == 'i':
            self.mode = (self.mode+1) % 3
        elif key == 'e':
            self.economy = not self.economy
        elif key == 't':
            self.theme = (self.theme+1) % 3
        elif key in ('\r', '\n', curses.KEY_ENTER):
            return 'run', Command(('agents' if self.index in (1, 3) else 'status',))
        self.refresh()

    def draw(self, view, put, h, w, age=None):
        if time.monotonic() >= self.due:
            self.refresh()
        w -= 1
        if h < 12 or w < 32:
            put(0, 0, 'Enlarge · Esc Back')
            view.screen.refresh()
            return
        c = Canvas(w, h)
        t = self.t
        values = [s[-1] if s else None for s in self.samples.series.values()]
        cpu, memory, disk, battery, down, up = [reading(k, v) for k, v in zip(METRICS, values)]
        if self.index == 0:
            fire(c, w//2, h-1, w, h-1, t, (values[0] or 0)/100)
            info = f'CPU {cpu}   RAM {memory}   Disk {disk}   Battery {battery}'
        elif self.index == 2:
            railway(c, t, values[-2:], self.tracks)
            info = f'IN > {down}     OUT < {up}'
        else:
            camp(c, t, self.active, self.waiting, self.index == 3)
            info = self.tasks
        if self.label and self.label != 'Sample':
            info = self.label
        if not self.full or self.help:
            icon = ('\uf06d', '\uf1bb', '\uf238', '\uf06b')[self.index]+'  ' if self.icons else ''
            title = icon+TITLES[self.index]
            if self.economy:
                title += '  Eco'
            if self.paused:
                title += '  [motion paused]'
            c.put(0, 0, ('  '+title).ljust(w), 15)
            if w >= len(title)+23:
                c.put(w-19, 0, '← →   ?   Esc Back', 4)
            if self.mode == 1 and self.label in ('', 'Sample'):
                info = (
                    f'CPU {cpu}   RAM {memory}   Disk {disk}   Battery {battery}   IN {down}   OUT {up}')
                tape = (info+'       ')*(2+w//len(info))
                start = int(t*5) % (len(info)+7)
                info = tape[start:start+w-4]
            elif self.mode == 2:
                stories = NORTH if self.index == 3 else STORIES
                info = 'Story  /  '+stories[int(t/13)%len(stories)]
            if self.label == 'Sample' and self.mode != 2:
                info = 'Sample   '+info
            c.put(0, h-1, ('  '+info).ljust(w), 5)
        if self.help:
            lines = ['After Hours', '< >    Change scene', 'Space  Pause motion', 'i      Stats / ticker / story',
                     't      Palette', 'e      Economy', 'f      Hide controls', 'Enter  Agents or status', 'Esc    Back']
            for i, line in enumerate(lines):
                c.put((w-31)//2, (h-len(lines))//2+i, (' '+line).ljust(31), 15 if not i else 5)
        c.paint(view.screen, view.palette, (NIGHT, AMBER, FROST)[self.theme])
