# SPDX-License-Identifier: GPL-2.0-or-later
"""Terminal palette, half-cell artwork and short, input-independent light effects."""
import colorsys
from copy import copy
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
TRAVEL = _tokens['time']['progressTravel'] / 1000
ACTIVITY_DELAY = _tokens['time']['activityDelay'] / 1000
FRAME_MS = 33

# Indexed inks leave the terminal's default background and ANSI palette intact.
# Sample the xterm cube around the hue circle in 15° steps. Its darker
# greens are sparse. Repeat those stops to keep text legible on light surfaces.
HUES = {'ocean': 12, 'violet': 18, 'amber': 2}
# The themed skies use the same two contrast-adjusted wheels as System.
# Nonlinear paths let the horizon and wordmark share a narrower hue range.
SKIES = {
    'aurora': (7, 8, 9, 10, 11, 12, 13, 14, 17, 18, 19, 20),
    'ember': (4, 3, 2, 1, 0, 23, 22, 21, 20, 21, 22, 23),
    'lagoon': (16, 15, 14, 13, 12, 11, 10, 9, 8, 7, 8, 10),
    'solstice': (17, 18, 19, 20, 21, 22, 23, 0, 1, 2, 3, 4),
    'orchid': (13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 0, 1),
    'meadow': (10, 9, 8, 7, 6, 7, 6, 5, 4, 3, 4, 5),
    'glacier': (16, 15, 14, 13, 12, 11, 12, 13, 14, 15, 16, 17),
}
_SELECTIONS = {'violet': 54, 'amber': 94, 'ocean': 23, 'aurora': 29, 'ember': 89, 'orchid': 55,
               'lagoon': 23, 'solstice': 89, 'meadow': 22, 'glacier': 24}

SPECTRUM = (210, 209, 215, 221, 228, 191, 155, 119, 120, 84, 85, 86,
            123, 81, 75, 69, 105, 141, 135, 171, 213, 206, 205, 204)
LIGHT = (124, 88, 94, 94, 58, 58, 58, 22, 22, 22, 23, 23,
         23, 24, 25, 26, 61, 55, 54, 91, 90, 89, 125, 161)


def ramp(theme, light, hue=15):
    wheel = LIGHT if light else SPECTRUM
    hue = HUES.get(theme, hue)
    return [wheel[i % len(wheel)] for i in SKIES.get(theme, range(hue-5, hue+7))]


LOGO = (
    '    ▄      ██',
    '   ▄█▄     ██  ▄▄   ▄▄  ▄▄▄▄▄▄▄▄▄   ▄▄▄▄▄   ▄▄▄▄▄▄',
    ' ▄█████▄   ██  ██   ██  ██  ██  ██ ██▄▄▄██  ██   ██',
    '   ▀█▀     ██  ██   ██  ██  ██  ██ ██       ██   ██',
    '    ▀      ▀█▄  ▀███▀   ██  ██  ██  ▀████▀  ██   ██',
)

# The sky is transparent. Draw the sun behind the peaks, then the lake
# reflection in front. Two scanlines share each terminal cell.
RIDGES = (
    '', '', '',
    '            n                                   n',
    '           nns                                 nns',
    '     n    ssnsv       s                      ssnsvv',
    '    ssv  ssssvvv    ssvv  s              s  sssvvvvv',
    '  ssssvvsssvvvvvv sssvvvvssvv          sssvsssvvvvvvv',
    'sssvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvv',
    'vvvbbvvvvvvvvvvvvvvvbbbbvvvvvvvvvvvvvvvvvvvvvbbbbbbvv',
    'bbbbbbaaavvvvbbbbbbbbbbbbaaaaavvvvvvvvabbbbbbbbbbbbbb',
    'bbbbbbbbbaabbbbbbbbbbbbbbbbaaaaaavaaabbbbbbbbbbbbbbbb',
    '   bbbbbbbbbbbbbbbbbbbbbbbbbbbaaoooabbbbbbbbbbb',
    '        abbbbbaaaaa         pppppppppp     bb',
    '                              oooyoo    a',
    '                     a     a    pp aa',
)
MINI = (
    '', '',
    '    n',
    '   ssv          s',
    '  sssvv  s    ssvv',
    'sssvvvvvssvvvvvvvvv',
    'vvvbbvvvvaaaaavvvvv',
    ' bbbbbbaaaaoooaabb',
    '    aaa   ppppp',
    '           oo',
)
PICTURE_WIDTH = max(map(len, RIDGES))
WIDE_COLUMNS = max(map(len, LOGO)) + PICTURE_WIDTH + 10


def _hue(accent):
    # A neutral or missing accent keeps the default Lumen spectrum.
    if isinstance(accent, str):
        try:
            rgb = bytes.fromhex(accent.removeprefix('#'))
            if len(rgb) == 3 and max(rgb) - min(rgb) > 12:
                return round(colorsys.rgb_to_hsv(*rgb)[0] * 24) % 24
        except ValueError:
            pass
    return 15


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
        if not self.enabled or age >= self.duration or reduced_motion():
            self.start = None
            return None
        return age


def glow(age, fraction):
    if age is None:
        return 0
    t = max(0, age - fraction * SWEEP) * OMEGA
    return round(3 * t * math.exp(1 - t))


class Disclosure:
    """Clip a section on the view's existing frame clock. Reverse from the last painted size."""
    target = None
    position = 0

    def turn(self, view, target, opening):
        self.position = self.origin = self.position if self.target == target else float(not opening)
        self.target = target
        view.sweep.trigger()
        self.start = view.sweep.start

    def fraction(self, view, target, opened, age):
        if self.target != target:
            return float(opened)
        if age is None or self.start != view.sweep.start:
            self.target = None
            return float(opened)
        t = age * OMEGA
        self.position = opened + (self.origin - opened) * (1 + t) * math.exp(-t)
        return self.position


class SelectionTrail:
    """A one-cell accent. Focus, click targets and text always move immediately."""
    target = None

    def draw(self, put, palette, row, age):
        if row is None or age is None or not palette.rich or self.target is None or abs(row-self.target) > 3:
            self.target = self.position = row
            self.speed = 0
            self.when = time.monotonic()
            return
        # Evolve toward the previous target first so reversing direction
        # preserves instantaneous position and velocity across key repeats.
        now = time.monotonic()
        elapsed = now-self.when
        offset = self.position-self.target
        travel = (self.speed + OMEGA*offset) * elapsed
        decay = math.exp(-OMEGA*elapsed)
        self.position = self.target + (offset+travel)*decay
        self.speed = (self.speed-OMEGA*travel)*decay
        self.target, self.when = row, now
        y = round(self.position)
        if y != row:
            put(y, 1, '╹' if y < row else '╻', palette.ink(.5))


def outcome(state):
    """Always pair the mark with the actual state. Unknown never means success."""
    match state.casefold():
        case 'completed' | 'done' | 'verified' | 'succeeded' | 'saved':
            return '✓', 'good'
        case 'failed' | 'error':
            return '×', 'error'
        case 'permission' | 'needs answer' | 'blocked' | 'partial' | 'unknown' | 'unconfirmed':
            return '!', 'warning'
        case 'canceled' | 'cancelled' | 'skipped' | 'stopped':
            return '–', 'muted'
        case 'undone' | 'undo available':
            return '↶', 'accent'
        case 'queued' | 'requested':
            return '○', 'muted'
        case 'running' | 'stopping' | 'canceling':
            return '…', 'accent'
        case _:
            return '', 'muted'


class Palette:
    def __init__(self, theme='system'):
        self.variant = theme
        self.styles = dict(text=0, muted=curses.A_DIM, accent=curses.A_BOLD,
                           emphasis=getattr(curses, 'A_ITALIC', curses.A_UNDERLINE),
                           title=curses.A_BOLD, error=curses.A_BOLD, chosen=curses.A_REVERSE,
                           good=curses.A_BOLD, warning=curses.A_BOLD, rule=curses.A_DIM)
        self.pairs = {}
        self.rich = False
        if theme == 'mono' or 'NO_COLOR' in os.environ or not curses.has_colors():
            return
        try:
            curses.use_default_colors()
        except curses.error:
            return
        self.rich = curses.COLORS >= 256 and curses.COLOR_PAIRS >= 256
        if self.rich:
            self.adapt(None, None)
        elif curses.COLORS >= 8 and curses.COLOR_PAIRS >= 6:
            for role, fg in zip(('accent', 'title', 'error', 'good', 'warning'), (6, 4, 1, 2, 3)):
                self.styles[role] |= self.pair(fg)

    def adapt(self, scheme, accent):
        if not self.rich:
            if self.variant == 'mono':
                self._appearance = scheme, accent
            return
        # An explicit terminal background takes priority over the desktop.
        bg = os.getenv('COLORFGBG', '').split(';')[-1]
        # LumenStep Terminal uses a dark canvas even on a light desktop.
        native = (os.getenv('TERM_PROGRAM') == 'LumenStepTerminal'
                  or os.getenv('TMUX', '').split(',')[0].endswith('/lumenstep-terminal'))
        light = bg in ('7', '15', '231') if bg.isdecimal() else scheme == 'light' and not native
        hue = _hue(accent)
        if getattr(self, 'theme', None) == (light, hue):
            return
        self.theme = light, hue
        self.light = light
        self.ramp = ramp(self.variant, light, hue)
        # Reuse pair IDs after a theme change. Curses may expose only 255.
        self.pairs.clear()
        inks = (124, 22, 94, 240, 250) if light else (210, 115, 222, 146, 60)
        for role, fg in zip(('error', 'good', 'warning', 'muted', 'rule'), inks):
            self.styles[role] = self.pair(fg)
        self.styles['accent'] = self.pair(self.ramp[5])
        self.styles['title'] = self.pair(self.ramp[8]) | curses.A_BOLD

    def pair(self, fg, bg=-1):
        if (fg, bg) not in self.pairs:
            index = len(self.pairs) + 1
            curses.init_pair(index, fg, bg)
            self.pairs[fg, bg] = curses.color_pair(index)
        return self.pairs[fg, bg]

    def preview(self, theme):
        """Use the live pair cache without redefining any colors on screen."""
        if theme == self.variant:
            return self
        if theme == 'mono':
            return Palette('mono')
        if self.variant == 'mono':
            # A saved Mono theme can still preview color on a capable terminal.
            # The palette constructor enforces NO_COLOR and the terminal limits.
            if not hasattr(self, '_preview'):
                self._preview = Palette()
            self._preview.adapt(*getattr(self, '_appearance', (None, None)))
            return self._preview.preview(theme)
        if not self.rich:
            return self
        sample = copy(self)
        sample.variant = theme
        sample.ramp = ramp(theme, self.light, self.theme[1])
        sample.styles = dict(self.styles, accent=self.pair(sample.ramp[5]),
                             title=self.pair(sample.ramp[8]) | curses.A_BOLD)
        return sample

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
        if self.variant in _SELECTIONS:
            return self.pair(231, _SELECTIONS[self.variant])
        return self.pair(231, (24, 24, 25, 25)[shine])

    def activity(self, tick, moving):
        """Use the job's own refresh clock. No animation timer while idle."""
        if not moving or not self.rich or not tick or reduced_motion():
            return '…'
        return '⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏'[int(tick*7) % 10]

    def progress(self, put, y, x, cells, fraction, *, tick=None, moving=False):
        """Show only confirmed work. An unknown total travels on the job's own clock."""
        if cells <= 0:
            return
        if fraction is None:
            if not (moving and self.rich and tick is not None) or reduced_motion():
                put(y, x, '┄' * cells, self.styles['muted'])
                return
            crest = int(tick / TRAVEL * cells) % cells
            for i in range(cells):
                distance = (crest-i) % cells
                glyph = '╸━▓▒░'[distance] if distance < 5 else '─'
                put(y, x+i, glyph, self.ink(i/max(1, cells-1), max(0, 3-distance)))
            return
        units = int(max(0, min(1, fraction)) * cells * 8)
        for i in range(cells):
            fill = min(8, max(0, units - 8*i))
            if fill:
                put(y, x+i, '▏▎▍▌▋▊▉█'[fill-1], self.ink(i/max(1, cells-1)))
            else:
                put(y, x+i, '·' if i == cells-1 else '─', self.styles['rule'])

    def stream(self, put, w, tick, moving):
        self.progress(put, 1, 2, min(24, (w-5)//2), None, tick=tick, moving=moving)

    def rail(self, put, y, w, age, reviewing=False):
        if reviewing:
            put(y, 1, '─' * (w-3), 'warning')
            return
        # Reveal the destination gradient behind the glint. The rail is
        # continuous from the first frame, even if a new view interrupts it.
        if not self.rich:
            age = None
        crest = round((age-1/OMEGA)/SWEEP * (w-4)) + 1 if age is not None else w
        for x in range(1, w-2):
            if x > crest:
                put(y, x, '─', self.styles['rule'])
                continue
            f = (x-1) / max(1, w-4)
            shine = glow(age, f)
            ch = '◆' if x == crest else '━' if shine == 3 else '─'
            put(y, x, ch, self.ink(f, shine))

    def banner(self, put, y, w, age, landscape):
        if w < max(map(len, LOGO)) + 6:
            # A short lockup leaves room for the prompt in a narrow split.
            for i, ch in enumerate('✦  L U M E N'):
                fraction = i/11
                put(y, 3+i, ch, self.ink(fraction, glow(age, fraction)))
            return
        wide = landscape and w >= WIDE_COLUMNS
        picture = self.rich and w >= max(map(len, LOGO)) + max(map(len, MINI)) + 10
        for row, line in enumerate(LOGO):
            for x, ch in enumerate(line):
                if ch != ' ':
                    f = (x + row) / 55
                    shine = glow(age, f * (.58 if picture else 1))
                    # The leading edge catches the light before the solid fill.
                    if shine == 3 and ch == '█':
                        ch = '▓'
                    put(y+row, 4+x, ch, self.ink(f, shine))
        if not picture:
            return
        ridges = RIDGES if wide else MINI
        size = max(map(len, ridges))
        left = w-size-4
        top = y-1 if wide else y
        center, radius = (34, 5) if wide else (11, 3)
        # Ease the disk up from behind the mountains. A settled or reduced
        # motion frame goes straight to the final position.
        progress = 1 if age is None else min(1, max(0, age / SWEEP - .28) / .72)
        sun_y = radius - 1 + round(radius * (1-progress)**2)
        colors = dict(n=153, s=self.ramp[6], v=99, b=61, a=105, y=229, o=222, p=216)
        if self.variant in SKIES:
            colors.update(s=self.ramp[2], v=self.ramp[7], b=self.ramp[9], a=self.ramp[4])
        if self.light:
            colors.update(n=117, y=214, o=208, p=203)

        def pixel(x, row):
            key = ridges[row][x] if x < len(ridges[row]) else ' '
            if key == ' ' and (x-center)**2 + (row-sun_y)**2 < (radius-.25)**2:
                key = 'y' if row < sun_y else 'o' if row <= sun_y+1 else 'p'
            if key in 'po' and row > radius*2 and glow(age, .65 + .3*x/size) > 1:
                key = 'y'
            return colors.get(key, -1)

        # Thin bands of light sweep across the sky before the sun settles.
        # Draw behind the terrain so no part of a ridge or the sun is erased.
        if wide:
            for x in range(size):
                phase = x * .19 + .9 * (1-progress)
                ridge = 1.35 + .8*math.sin(phase) + .48*math.cos(phase*1.6)
                row = round(ridge)
                if pixel(x, 2*row) == pixel(x, 2*row+1) == -1:
                    f = x/(size-1)
                    glyph = '⠉⠒⠤⣀'[min(3, int((ridge-row+.5)*4))]
                    put(top+row, left+x, glyph, self.ink(f, glow(age, .42+.5*f)))
        for row in range(0, len(ridges), 2):
            for x in range(size):
                fg, bg = pixel(x, row), pixel(x, row+1)
                if fg == bg == -1:
                    continue
                if fg == -1:
                    ch, fg, bg = '▄', bg, -1
                elif fg == bg:
                    ch, bg = '█', -1
                else:
                    ch = '▀'
                put(top+row//2, left+x, ch, self.pair(fg, bg))
        if wide:
            # A few far pines and reflected glints on the near shore.
            for x, row, glyph in ((2, 4, '▲'), (3, 4, '▴'), (17, 4, '▴'), (48, 4, '▲'),
                                  (49, 4, '▴'), (6, 7, '╴'), (10, 7, '─'), (15, 7, '╶'),
                                  (25, 6, '╴'), (43, 7, '╶'), (46, 6, '─')):
                tone = .82 if row == 4 else .45
                put(top+row, left+x, glyph, self.ink(tone, glow(age, .58+.42*x/size)))
        stars = ((1, 2), (6, 1), (16, 0), (21, 2), (25, 1), (41, 2), (45, 0), (51, 1))
        for x, row in (stars if wide else ((1, 0), (7, 1), (16, 0))):
            f = x/size
            shine = glow(age, .58 + .42*f)
            put(top+row, left+x, '✦' if shine > 1 else '+' if x % 3 == 0 else '·', self.ink(f, shine))
