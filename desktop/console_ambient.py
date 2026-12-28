# SPDX-License-Identifier: GPL-2.0-or-later
"""After Hours. Only sample() touches the desktop. Pictures use aggregate readings and agent names."""
import curses
import datetime
import os
import time

import console_art
from console_lists import Command
import console_home as home
from console_ambient_camp import Camp, Camper, SPARE, accent
from console_ambient_city import City
from console_ambient_hearth import Hearth
from console_ambient_lava import Lava
from console_ambient_railway import Railway, Track
from console_ambient_skyline import Skyline
from console_ambient_tux import Tux
from console_dashboard import Samples
from console_monitor import METRICS, reading
from console_pixels import Canvas, GRADES, GRADE_NAMES, mix, plain
from console_rich import width

NAMES = ('hearth', 'campfire', 'railway', 'christmas', 'city', 'skyline', 'tux', 'lava')
TITLES = ('Hearth', 'Night Shift', 'Midnight Freight', 'Night Shift  /  Christmas', 'After the Rain', 'Vesper Quay',
          'Tux  /  after Larry Ewing', 'Slow Wax')
ICONS = '\uf06d\uf1bb\uf238\uf06b\uf0f4\uf21a\uf17c\uf0eb'
CAMPS, RAILWAY = (1, 3), 2
STAGES = (Hearth, lambda w, h: Camp(w, h, False), Railway, lambda w, h: Camp(w, h, True), City, Skyline, Tux, Lava)
# Where each picture starts, so its first frame and its still are composed ones.
START = (0, 0, 0, 0, 14, 4, 0, 0)
SETTLE = .12
# What goes on a name tag. An agent the owner added keeps the start of its own name.
TAGS = {'claude': 'Claude', 'codex': 'Codex', 'antigravity': 'Antigravity', 'grok': 'Grok', 'copilot': 'Copilot',
        'local': 'Local', 'ollama': 'Ollama'}
WAITING = ('Permission', 'Needs answer')
WORKING = ('Running', 'Stopping')
# {a} and {b} are two agents at the fire. Lines without them serve an empty camp.
STORIES = ('{a} has been roasting the same marshmallow for 47 minutes.',
           '{a} > Has anyone seen my context window?   {b} > You left it in the other branch.',
           'A raccoon has requested access to the pantry. {a} is reviewing the request.',
           'The kettle is thinking.',
           '{b} says the stars are just very distant status lights.',
           'An owl hoots twice. Nobody remembers the password.',
           '{a} and {b} agree the fire needs one more log. Neither gets up.')
NORTH = ('Workshop  *  Checking the list again.', 'Sleigh Ops  *  Clearing the runway.',
         'Kitchen  *  Verifying the cookie-to-milk ratio.', 'Rudolph  *  Beacon online.',
         '{a}  *  Wrapping the last present. {b} is holding the ribbon.',
         'Frosty  *  Asks that the fire stay over there.')

QUIET = {
    0: ('The cat has claimed the warm half of the rug.', 'The third shelf is alphabetical. The others are honest.',
        'The kettle is thinking.', 'Snow until morning, says the window.'),
    2: ('Lumen Falls. Change here for the uplink.', 'The 23:59 carries mail, timber and one very large archive.',
        'The stationmaster has set the clock by the packets again.'),
    4: ('The diner never closes. It has never found the switch.', 'Tonight: the Off-by-One Trio, until one.',
        'Two umbrellas, one direction.', 'The hotel has one room left. It is the lift.'),
    5: ('Vesper Quay. Mind the gap between sky and water.', 'The whale runs every evening, weather permitting.',
        'The library is returning itself, one volume at a time.', 'The Night Cat building has seen you.'),
    6: ('Tux was created by Larry Ewing in 1996. This is a new drawing of him.', 'fish=plenty. All is well.',
        'Uptime of the iceberg: about ten thousand years.'),
    7: ('Nothing here is urgent.', 'Warm wax rises. So can you, eventually.', 'The green one is thinking it over.')}


def _tag(ident, name):
    name = ''.join(ch for ch in name if ch.isprintable() and width(ch) == 1).strip()
    return TAGS.get(ident) or name[:12].rstrip() or 'Agent'


def campers(data, active, waiting):
    """One camper per connected agent. An older shell lists tasks only, so seat the agents seen there;
    with neither, seat unnamed campers for the totals."""
    seats = {}
    roster = data.get('roster')
    if isinstance(roster, list):
        for row in roster[:24]:
            if isinstance(row, dict) and isinstance(row.get('id'), str) and isinstance(row.get('name'), str):
                seats[row['id']] = [row['name'], home._count(row, 'working'), home._count(row, 'waiting')]
    elif isinstance(data.get('threads'), list):
        for row in data['threads']:
            if isinstance(row, dict) and isinstance(row.get('provider'), str):
                seat = seats.setdefault(row['provider'], ['', 0, 0])
                seat[1] += row.get('state') in WORKING
                seat[2] += row.get('state') in WAITING
    if not seats:
        states = ['wait']*waiting + ['work']*active
        return [Camper('', SPARE[i % 4], state) for i, state in enumerate((states + ['idle']*4)[:max(4, len(states))])]
    return [Camper(_tag(ident, name), accent(ident, i), 'wait' if wait else 'work' if work else 'idle', wait or work)
            for i, (ident, (name, work, wait)) in enumerate(seats.items())]


class Ambient:
    hide_cursor = True

    def __init__(self, view, args):
        if len(args) > 1 or args and args[0] not in NAMES:
            raise ValueError('Use /ambient ' + ', '.join(NAMES[:-1]) + f' or {NAMES[-1]}.')
        today = datetime.date.today()
        self.index = NAMES.index(args[0]) if args else (3 if (today.month, today.day) == (12, 25) else 0)
        self.theme = self.mode = 0
        self.paused = self.help = self.full = False
        self.motion = view.prefs['motion'] == 'system'
        self.economy = bool(os.getenv('SSH_CONNECTION'))
        self.icons = os.getenv('TERM_PROGRAM') == 'LumenStepTerminal' and view.palette.rich
        self.t = self.due = self.frame = 0
        self.fresh, self.shown = True, None
        self.personal = None
        self.tracks = [Track(0), Track(1)]
        self.stages, self.size, self.canvas, self.resized = {}, None, None, 0
        self.stage = None
        self.last = time.monotonic()
        self.samples = Samples()
        self.refresh()

    def sample(self):
        was = self.seats()
        self.read()
        # A picture that stands still shows each reading. One that moves has it in a moment anyway, unless
        # the people in it changed: a name that is to be hidden goes at once.
        if self.still or self.paused or was != self.seats():
            self.fresh = True

    def seats(self):
        return [vars(who) for who in getattr(self, 'campers', ())]

    def read(self):
        state = home._fetch('status')
        self.still = not self.motion or console_art.reduced_motion() or state.get('reduced_motion')
        self.active = self.waiting = 0
        self.tasks = 'Agents unavailable'
        self.campers = campers({}, 0, 0)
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
        if self.index in CAMPS:
            data = home._fetch('agents')
            counts = data.get('counts')
            if isinstance(counts, dict) and not home._private(data):
                self.waiting = sum(home._count(counts, k) for k in WAITING)
                self.active = sum(home._count(counts, k) for k in WORKING)
                self.tasks = f'{self.active} working   Waiting for input {self.waiting}'
                self.campers = campers(data, self.active, self.waiting)

    def refresh(self):
        """Take a reading when one is due and say when to come back. The console also wakes for reasons of
        its own, several times a second. Time in the scene moves only when the scene's own clock says so,
        and a moment that was drawn is not drawn again."""
        now = time.monotonic()
        if now >= self.due:
            self.sample()
            self.due = now+1
        moving = not self.paused and not self.still
        interval = .25 if self.economy else 1/(self.stage.rate if self.stage else 12)
        if not moving:
            self.last = now
        elif now >= self.frame-.002:
            self.t += min(.3, now-self.last)
            self.last = now
            self.frame = self.frame+interval if now-self.frame < interval else now+interval
        self.next_tick = min(self.due, self.frame) if moving else self.due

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
            self.theme = (self.theme+1) % len(GRADES)
        elif key in ('\r', '\n', curses.KEY_ENTER):
            return 'run', Command(('agents' if self.index in CAMPS else 'status',))
        self.fresh = True
        self.refresh()

    def draw(self, view, put, h, w, age=None):
        if time.monotonic() >= self.due:
            self.refresh()
        rich = view.palette.rich and hasattr(view.screen, 'picture')
        if h < 12 or w < 33:
            put(0, 0, 'Enlarge · Esc Back')
            view.screen.refresh()
            return
        if not rich:
            w -= 1                      # curses cannot fill the last cell of a screen
        c = self.picture(w, h)
        if not self.full or self.help:
            self.captions(c, w, h, rich)
        if self.help:
            self.keys(c, w, h)
        if rich:
            view.screen.picture(0, 0, c, self.theme)
        else:
            plain(c, view.screen, getattr(view.palette, 'light', False), scene=self.index)
        view.screen.refresh()

    def picture(self, w, h):
        """This moment's picture. The caller may write on it."""
        now = time.monotonic()
        if self.size != (w, h):
            self.size, self.resized = (w, h), now
            self.stages.clear()
        stage = self.stages.get(self.index)
        if stage is None:
            if self.canvas and (self.canvas.w, self.canvas.h) != (w, h) and now-self.resized < SETTLE:
                # Setting a scene takes a moment. While a window is dragged, the last picture is cut to fit.
                self.next_tick = min(self.next_tick or now+SETTLE, now+SETTLE)
                return self.cut(w, h)
            stage = self.stages[self.index] = STAGES[self.index](w, h)
        elif self.shown == (self.index, self.t) and not self.fresh and (self.canvas.w, self.canvas.h) == (w, h):
            return self.canvas.copy()
        self.stage, self.fresh, self.shown = stage, False, (self.index, self.t)
        t = self.t+START[self.index]
        if self.index == 0:
            c = stage.draw(t, (self.values()[0] or 0)/100)
        elif self.index == RAILWAY:
            if self.still:
                # A still shows the trains of this reading, not of the one it started with.
                self.tracks = [Track(0), Track(1)]
            c = stage.draw(t, [v or 0 for v in self.values()[-2:]], self.tracks)
        elif self.index in CAMPS:
            c = stage.draw(t, self.campers)
        else:
            c = stage.draw(t)
        self.canvas = c
        return c.copy()

    def cut(self, w, h):
        old, c = self.canvas, Canvas(w, h)
        dx, dy = (w-old.w)//2, h-old.h
        for y in range(max(0, dy), h):
            for mine, theirs in ((c.rows, old.rows), (c.ink, old.ink), (c.paper, old.paper)):
                part = theirs[y-dy][max(0, -dx):max(0, -dx)+w]
                mine[y][max(0, dx):max(0, dx)+len(part)] = part
        return c

    def values(self):
        return [s[-1] if s else None for s in self.samples.series.values()]

    def captions(self, c, w, h, rich=True):
        cpu, memory, disk, battery, down, up = [reading(k, v) for k, v in zip(METRICS, self.values())]
        stats = f'CPU {cpu}   RAM {memory}   Disk {disk}   Battery {battery}'
        info = f'IN > {down}     OUT < {up}' if self.index == RAILWAY else self.tasks if self.index in CAMPS else stats
        if self.label and self.label != 'Sample':
            info = self.label
        for y in (0, h-1):
            # A dark pane over the picture keeps text readable on any scene. Without color it is plain black.
            for x in range(w):
                c.paper[y][x] = mix(c.mean(x, y), 0x04060C, .78) if rich else 0x04060C
                c.rows[y][x] = ' '
        title = (ICONS[self.index]+'  ' if self.icons else '')+TITLES[self.index]
        if self.economy:
            title += '  Eco'
        if self.paused:
            title += '  [motion paused]'
        c.put(2, 0, title, 0xFFE9B8)
        if w >= len(title)+23:
            c.put(w-19, 0, '← →   ?   Esc Back', 0xAEB6C4)
        if self.mode == 1 and self.label in ('', 'Sample'):
            info = f'{stats}   IN {down}   OUT {up}'
            tape = (info+'       ')*(2+w//len(info))
            start = int(self.t*5) % (len(info)+7)
            info = tape[start:start+w-4]
        elif self.mode == 2:
            info = 'Story  /  '+self.story(self.t)
        if self.label == 'Sample' and self.mode != 2:
            info = 'Sample   '+info
        c.put(2, h-1, info[:w-3], 0xE4E6EA)

    def keys(self, c, w, h):
        lines = ['After Hours', '< >    Change scene', 'Space  Pause motion', 'i      Stats / ticker / story',
                 't      Palette: '+GRADE_NAMES[self.theme], 'e      Economy', 'f      Hide controls',
                 'Enter  Agents or status', 'Esc    Back']
        for i, line in enumerate(lines):
            c.put((w-31)//2, (h-len(lines))//2+i, (' '+line).ljust(31), 0xE4E6EA if i else 0xFFE9B8, 0x141824)

    def story(self, t):
        lines = NORTH if self.index == 3 else QUIET.get(self.index, STORIES)
        names = [who.tag for who in self.campers if who.tag]
        if len(names) < 2:
            lines = [line for line in lines if '{' not in line]
        turn = int(t/13)
        a = names[turn % len(names)] if names else ''
        b = names[(turn+1+turn//len(names) % max(1, len(names)-1)) % len(names)] if names else ''
        return lines[turn % len(lines)].format(a=a, b=b)
