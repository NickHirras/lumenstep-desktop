# SPDX-License-Identifier: GPL-2.0-or-later
"""After Hours. Only sample() touches the desktop. Pictures use aggregate readings and agent names."""
import curses
import datetime
import os
import time

import console_art
from console_lists import Command
import console_home as home
import console_ambient_art as scenes
from console_ambient_art import Track
from console_dashboard import Samples
from console_monitor import METRICS, reading

NAMES = ('hearth', 'campfire', 'railway', 'christmas')
TITLES = ('Hearth', 'Night Shift', 'Midnight Freight', 'Night Shift  /  Christmas')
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


def _tag(ident, name):
    name = ''.join(ch for ch in name if ch.isprintable()).strip()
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
        return [scenes.Camper('', scenes.SPARE[i % 4], state) for i, state in enumerate((states + ['idle']*4)[:max(4, len(states))])]
    return [scenes.Camper(_tag(ident, name), scenes.accent(ident, i), 'wait' if wait else 'work' if work else 'idle', wait or work)
            for i, (ident, (name, work, wait)) in enumerate(seats.items())]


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
        self.stage = self.staged = None
        self.last = time.monotonic()
        self.samples = Samples()
        self.refresh()

    def sample(self):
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
        if self.index in (1, 3):
            data = home._fetch('agents')
            counts = data.get('counts')
            if isinstance(counts, dict) and not home._private(data):
                self.waiting = sum(home._count(counts, k) for k in WAITING)
                self.active = sum(home._count(counts, k) for k in WORKING)
                self.tasks = f'{self.active} working   Waiting for input {self.waiting}'
                self.campers = campers(data, self.active, self.waiting)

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
            self.theme = (self.theme+1) % len(scenes.GRADES)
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
        key = self.index, w, h
        if self.staged != key:
            # A picture keeps its fire and its landscape until the scene or the size changes.
            self.staged = key
            self.stage = (scenes.Hearth(w, h) if self.index == 0 else scenes.Railway(w, h) if self.index == 2
                          else scenes.Camp(w, h, self.index == 3))
        self.stage.calm = self.economy
        c = scenes.Canvas(w, h)
        t = self.t
        values = [s[-1] if s else None for s in self.samples.series.values()]
        cpu, memory, disk, battery, down, up = [reading(k, v) for k, v in zip(METRICS, values)]
        if self.index == 0:
            self.stage.draw(c, t, (values[0] or 0)/100)
            info = f'CPU {cpu}   RAM {memory}   Disk {disk}   Battery {battery}'
        elif self.index == 2:
            self.stage.draw(c, t, [v or 0 for v in values[-2:]], self.tracks)
            info = f'IN > {down}     OUT < {up}'
        else:
            self.stage.draw(c, t, self.campers)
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
            c.put(0, 0, ('  '+title).ljust(w), 229, scenes.BLACK)
            if w >= len(title)+23:
                c.put(w-19, 0, '← →   ?   Esc Back', 245)
            if self.mode == 1 and self.label in ('', 'Sample'):
                info = (
                    f'CPU {cpu}   RAM {memory}   Disk {disk}   Battery {battery}   IN {down}   OUT {up}')
                tape = (info+'       ')*(2+w//len(info))
                start = int(t*5) % (len(info)+7)
                info = tape[start:start+w-4]
            elif self.mode == 2:
                info = 'Story  /  '+self.story(t)
            if self.label == 'Sample' and self.mode != 2:
                info = 'Sample   '+info
            c.put(0, h-1, ('  '+info).ljust(w), 252, scenes.BLACK)
        if self.help:
            lines = ['After Hours', '< >    Change scene', 'Space  Pause motion', 'i      Stats / ticker / story',
                     't      Palette: '+scenes.GRADE_NAMES[self.theme], 'e      Economy', 'f      Hide controls',
                     'Enter  Agents or status', 'Esc    Back']
            for i, line in enumerate(lines):
                c.put((w-31)//2, (h-len(lines))//2+i, (' '+line).ljust(31), 229 if not i else 252, 236)
        c.paint(view.screen, view.palette, scenes.GRADES[self.theme])

    def story(self, t):
        lines = NORTH if self.index == 3 else STORIES
        names = [who.tag for who in self.campers if who.tag]
        if len(names) < 2:
            lines = [line for line in lines if '{' not in line]
        turn = int(t/13)
        a = names[turn % len(names)] if names else ''
        b = names[(turn+1+turn//len(names) % max(1, len(names)-1)) % len(names)] if names else ''
        return lines[turn % len(lines)].format(a=a, b=b)
