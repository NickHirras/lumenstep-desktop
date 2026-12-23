# SPDX-License-Identifier: GPL-2.0-or-later
"""Terminal palette, half-cell artwork and short, input-independent light effects."""
import curses
import json
import math
import os
from pathlib import Path
import time

# Use the same token sources as the shell without importing Gtk on a Linux TTY.
_here = Path(__file__).resolve().parent
for _path in (_here / 'tokens.json', _here.parent / 'docs/hig/tokens.json', Path('/opt/lumen/tokens.json')):
    if _path.is_file():
        _tokens = json.loads(_path.read_text())
        break
else:
    raise FileNotFoundError('Missing LumenStep design tokens')
SWEEP = _tokens['motion']['copyPulse'][0] / 1000
OMEGA = _tokens['springs']['effectsDefault'][0]
FRAME_MS = 33

# Indexed inks leave the terminal's default background and ANSI palette intact.
SPECTRUM = (121, 86, 80, 81, 117, 111, 147, 141, 177, 213, 218)
LIGHT = (23, 29, 30, 24, 25, 26, 61, 55, 90, 126, 125)
LOGO = (
    '    ▄      ██',
    '   ▄█▄     ██  ▄▄   ▄▄  ▄▄▄▄▄▄▄▄▄   ▄▄▄▄▄   ▄▄▄▄▄▄',
    ' ▄█████▄   ██  ██   ██  ██  ██  ██ ██▄▄▄██  ██   ██',
    '   ▀█▀     ██  ██   ██  ██  ██  ██ ██       ██   ██',
    '    ▀      ▀█▄  ▀███▀   ██  ██  ██  ▀████▀  ██   ██',
)

# Distant and near ridges, reflected sunset. Each pair of scanlines shares a
# single terminal row. The blank sky is transparent to the user's theme.
RIDGES = (
    '                                  yy',
    '                                yyyyyy',
    '                               yyyyyyyy',
    '            s                 yyyyyyyyyy        s',
    '           ssv                oooooooooo       ssv',
    '     s    sssvv       s       ooooooooo      ssssvv',
    '    ssv  ssssvvv    ssvv  s    ppppppp   s  sssvvvvv',
    '  ssssvvsssvvvvvv sssvvvvssvv   ppppp  sssvsssvvvvvvv',
    'sssvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvv',
    'vvvbbvvvvvvvvvvvvvvvbbbbvvvvvvvvvvvvvvvvvvvvvbbbbbbvv',
    'bbbbbbaaavvvvbbbbbbbbbbbbaaaaavvvvvvvvabbbbbbbbbbbbbb',
    'bbbbbbbbbaabbbbbbbbbbbbbbbbaaaaaavaaabbbbbbbbbbbbbbbb',
    '   bbbbbbbbbbbbbbbbbbbbbbbbbbbaaabbbbbbbbbbbbbb',
    '        bbbbbbbbbbb         ppppppp        bb',
    '                              ppp       a',
    '                           a     aa',
)
PICTURE_WIDTH = max(map(len, RIDGES))
WIDE_COLUMNS = max(map(len, LOGO)) + PICTURE_WIDTH + 10
PIXELS = {'y': 229, 'o': 222, 'p': 216, 's': 147, 'v': 99, 'b': 61, 'a': 105, ' ': -1}


def reduced_motion():
    runtime = os.getenv('XDG_RUNTIME_DIR')
    return (os.getenv('LUMEN_REDUCED_MOTION', '').lower() in ('yes', '1', 'true')
            or bool(runtime and (Path(runtime) / 'lumen-reduced-motion').exists()))


class Light:
    """A single critically damped impulse, staggered across a fixed surface."""
    def __init__(self, enabled, travel=1):
        self.enabled = enabled
        self.duration = travel * SWEEP + 5 / OMEGA
        self.start = None

    def trigger(self):
        self.start = time.monotonic() if self.enabled and not reduced_motion() else None

    def sample(self, now):
        if self.start is None:
            return None
        age = now - self.start
        if age >= self.duration or reduced_motion():
            self.start = None
            return None
        return age


def glow(age, fraction):
    if age is None:
        return 0
    t = max(0, age - fraction * SWEEP) * OMEGA
    return round(3 * t * math.exp(1 - t))


class Palette:
    def __init__(self):
        self.styles = dict(text=0, muted=curses.A_DIM, accent=curses.A_BOLD,
                           title=curses.A_BOLD, error=curses.A_BOLD, chosen=curses.A_REVERSE,
                           good=curses.A_BOLD, warning=curses.A_BOLD, rule=curses.A_DIM)
        self.pairs = {}
        self.rich = False
        if 'NO_COLOR' in os.environ or not curses.has_colors():
            return
        try:
            curses.use_default_colors()
        except curses.error:
            return
        self.rich = curses.COLORS >= 256 and curses.COLOR_PAIRS >= 256
        bg = os.getenv('COLORFGBG', '').split(';')[-1]
        self.light = bg in ('7', '15', '231')
        self.ramp = LIGHT if self.light else SPECTRUM
        if self.rich:
            inks = ((24, 55, 124, 22, 94, 240, 250) if self.light else
                    (81, 147, 210, 115, 222, 146, 60))
            for role, fg in zip(('accent', 'title', 'error', 'good', 'warning', 'muted', 'rule'), inks):
                self.styles[role] = self.pair(fg)
        elif curses.COLORS >= 8 and curses.COLOR_PAIRS >= 6:
            for role, fg in zip(('accent', 'title', 'error', 'good', 'warning'), (6, 4, 1, 2, 3)):
                self.styles[role] |= self.pair(fg)

    def pair(self, fg, bg=-1):
        if (fg, bg) not in self.pairs:
            index = len(self.pairs) + 1
            curses.init_pair(index, fg, bg)
            self.pairs[fg, bg] = curses.color_pair(index)
        return self.pairs[fg, bg]

    def ink(self, fraction, shine=0):
        if not self.rich:
            return self.styles['accent' if fraction < .4 else 'title']
        color = self.ramp[round(fraction * (len(self.ramp)-1))]
        if shine:
            color = ((25, 18, 16) if self.light else (153, 195, 231))[shine-1]
        return self.pair(color)

    def selection(self, shine):
        if not self.rich:
            return self.styles['chosen']
        if self.light:
            return self.pair(17, (153, 153, 117, 117)[shine])
        return self.pair(231, (24, 24, 25, 25)[shine])

    def banner(self, put, y, w, age, landscape):
        wide = landscape and self.rich and w >= WIDE_COLUMNS
        for row, line in enumerate(LOGO):
            for x, ch in enumerate(line):
                if ch != ' ':
                    f = (x + row) / 55
                    put(y+row, 4+x, ch, self.ink(f, glow(age, f * (.58 if wide else 1))))
        if not wide:
            return
        left = w-PICTURE_WIDTH-4
        for i in range(0, len(RIDGES), 2):
            for x, (a, b) in enumerate(zip(RIDGES[i].ljust(PICTURE_WIDTH), RIDGES[i+1].ljust(PICTURE_WIDTH))):
                if a == b == ' ':
                    continue
                if a == b:
                    ch, fg, bg = ' ', -1, PIXELS[a]
                elif a == ' ':
                    ch, fg, bg = '▄', PIXELS[b], -1
                else:
                    ch, fg, bg = '▀', PIXELS[a], PIXELS[b]
                if i >= 12 and fg == PIXELS['p'] and glow(age, .58 + .42*x/PICTURE_WIDTH) > 1:
                    fg = PIXELS['y']
                put(y-1+i//2, left+x, ch, self.pair(fg, bg))
        for x, row, ch in ((1, 2, '·'), (6, 1, '+'), (16, 0, '·'), (21, 2, '·'),
                           (25, 1, '+'), (41, 2, '·'), (45, 0, '+'), (51, 1, '·')):
            f = x/PICTURE_WIDTH
            shine = glow(age, .58 + .42*f)
            put(y-1+row, left+x, '+' if shine > 1 else ch, self.ink(f, shine))
