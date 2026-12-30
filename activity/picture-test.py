#!/usr/bin/python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Play readings and a person's hand into the real window, and fail where a picture made of redrawn parts
differs from the whole window drawn afresh. activity/picture-test runs it in its headless session."""
import os
import random
import re
import subprocess
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent / 'same'))
from corners import SESSION, facts, proc, system  # noqa: E402
from drive import computer  # noqa: E402
from player import Player, put  # noqa: E402

OUT = Path('/work/build/activity/pictures')
APPEARANCE = Path(os.environ['XDG_RUNTIME_DIR'], 'lumen-appearance')
NAMES = ('python3', 'offline-file', 'caf\xc3\xa9', 'gnome-session-binary', 'Web Content', 'labwc', 'ffmpeg', 'xz')
problems = []


class Computer:
    """Forty processes whose figures wander, so that rows change, trade places, end and appear."""
    def __init__(self, root, seed):
        self.player, self.random, self.index = Player(root), random.Random(seed), 0
        self.alive, self.next = {}, 300100
        for _ in range(40):
            self.begin()

    def begin(self):
        pick = self.random
        self.alive[self.next] = dict(name=pick.choice(NAMES), ticks=pick.randrange(500), rss=pick.randrange(500, 90000),
                                     speed=pick.choice((0, 0, 0, 1, 5, 40)), wakes=0, io=0, start=self.next - 299000,
                                     parent=pick.choice(list(self.alive) or [1]))
        self.next += 1

    def step(self, still=False):
        pick = self.random
        if not still:
            for one in self.alive.values():
                if pick.random() < .15:
                    one['speed'] = pick.choice((0, 0, 1, 7, 60, 120))
                one['ticks'] += pick.randrange(one['speed'] + 1)
                one['wakes'] += pick.randrange(one['speed'] * 9 + 1)
                one['io'] += pick.randrange(one['speed'] * 90000 + 1)
                if pick.random() < .2:
                    one['rss'] += pick.randrange(4000)
            if pick.random() < .5:
                del self.alive[pick.choice(list(self.alive))]
            if pick.random() < .6:
                self.begin()
        entries = {}
        for pid, one in self.alive.items():
            entry = proc(one['name'], ppid=one['parent'], start=one['start'], ticks=one['ticks'], rss=one['rss'],
                         wakes=one['wakes'], io=(one['io'], one['io'] // 3), state='R' if one['speed'] > 9 else 'S',
                         cgroup=f'{SESSION}app-lumen-{one["name"].split()[0]}-1.scope')
            entry['files']['stat'] = f'{pid} ' + entry['files']['stat'][2:]
            entries[str(pid)] = entry
        i = self.index
        self.index += 1
        told, base = facts(0), system(0)
        clock = 1000 + 2 * i
        told = re.sub('wall .*', f'wall {1_700_000_000 + clock}', re.sub('clock .*', f'clock {clock}', told))
        busy = sum(one['ticks'] for one in self.alive.values()) % 700
        cores = ''.join(f'cpu{n} {9000 + 60 * i + busy // 4} 0 {900 + 9 * i} {40000 + 130 * i} {10 * i} 0 0 0 0 0\n'
                        for n in range(4))
        base['stat'] = (f'cpu {36000 + 240 * i + busy} 0 {3600 + 36 * i} {160000 + 520 * i} {40 * i} 0 0 0 0 0\n{cores}'
                        'ctxt 1\nbtime 1700000000\n')
        base['meminfo'] = re.sub(r'MemAvailable: \d+', f'MemAvailable: {12_000_000 - pick.randrange(900_000)}',
                                 base['meminfo'])
        self.player.apply(dict(facts=told, system=base, processes=entries))
        for path, text in computer(i).items():
            put(path, text)


class Window:
    def __init__(self, view, look, root):
        self.orders, self.done = '/tmp/picture-orders', Path('/tmp/picture-done')
        for path in (self.orders, self.done):
            Path(path).unlink(missing_ok=True)
        os.mkfifo(self.orders)
        self.done.touch()
        APPEARANCE.write_text(f'{"dark" if look == "dark" else "light"} 4263eb 1\n')
        self.app = subprocess.Popen(
            ['bash', '/work/activity/start', '-GSBackend', 'libgnustep-wayland', '-View', 'system' if view == 'system' else 'processes', '-Interval', '10',
             '-SummaryFolded', 'YES' if view == 'folded' else 'NO',
             *(['-LumenTextScale', '2'] if look == 'large' else [])],
            env=dict(os.environ, LUMEN_ACTIVITY_APP='/work/build/activity/LumenActivity.app/LumenActivity',
                     LUMEN_ACTIVITY_PROCESS_ROOT=root, LA_PICTURE_ORDERS=self.orders, LA_PICTURE_DONE=str(self.done),
                     LD_PRELOAD='/tmp/picture-shim.so', LUMEN_REDUCED_MOTION=str(int(look != 'light'))),
            stdout=open(OUT / 'app.log', 'a'), stderr=subprocess.STDOUT)
        self.pipe = open(self.orders, 'w', buffering=1)
        for _ in range(100):
            if 'LumenActivity' in subprocess.run(['wlrctl', 'toplevel', 'list'], capture_output=True, text=True).stdout:
                break
            time.sleep(.1)
        time.sleep(1)

    def order(self, what):
        count = len(self.done.read_text().splitlines())
        self.pipe.write(what + '\n')
        for _ in range(500):
            if len(self.done.read_text().splitlines()) > count:
                return
            time.sleep(.01)
        raise SystemExit(f'Activity Monitor did not answer to "{what}"')

    def close(self):
        self.app.kill()
        self.app.wait()
        self.pipe.close()
        time.sleep(.3)


# Room for the whole window at every size.
subprocess.run(['wlr-randr', '--output', 'HEADLESS-1', '--custom-mode', '1600x1000'], check=True)
pointer = subprocess.Popen(['python3', '/desktop/pointer.py'], stdin=subprocess.PIPE, text=True)


def point(*events):
    for event in events:
        pointer.stdin.write(event + '\n')
        pointer.stdin.flush()
        time.sleep(.04)


def keys(*words):
    subprocess.run(['wtype', *words], check=True)


def control(key):
    keys('-M', 'ctrl', '-k', key, '-m', 'ctrl')


def shot():
    return subprocess.run(['grim', '-t', 'ppm', '-'], capture_output=True, check=True).stdout


def still(why, moving=False):
    """The screen, once nothing moves on it any more."""
    if moving:
        # A spring ends two seconds after it began, and its last step can be one level of one color.
        time.sleep(2)
    last, same = shot(), 0
    for _ in range(80):
        time.sleep(.08)
        now = shot()
        same = same + 1 if now == last else 0
        if same == 4:
            return now
        last = now
    raise SystemExit(f'The picture never came to rest after {why}')


def save(name, picture):
    (OUT / f'{name}.ppm').write_bytes(picture)
    subprocess.run(['convert', OUT / f'{name}.ppm', OUT / f'{name}.png'], check=True)
    (OUT / f'{name}.ppm').unlink()


def difference(a, b):
    """The rectangle that holds all pixels that differ, and how many do."""
    width, height = map(int, a.split(b'\n', 2)[1].split())
    a, b = a[-width * height * 3:], b[-width * height * 3:]
    spots = [(i // 3 % width, i // 3 // width) for i in range(0, len(a), 3) if a[i:i + 3] != b[i:i + 3]]
    xs, ys = [x for x, _ in spots], [y for _, y in spots]
    return f'{len(spots)} pixels in {min(xs)},{min(ys)} to {max(xs)},{max(ys)}'


def play(view, look):
    root = f'/tmp/picture-{view}-{look}'
    machine = Computer(root, f'{view} {look}')
    machine.step()
    window = Window(view, look, root)
    seen, compared, changed = None, 0, 0

    def check(what, moves=False):
        nonlocal seen, compared, changed
        parts = still(what, look == 'light')
        changed += parts != seen
        if moves and parts == seen:
            raise SystemExit(f'{view}, {look}: nothing changed on the screen after {what}')
        window.order('flood')
        for _ in range(50):
            # The color has to arrive, or the window was not sent again.
            if (flooded := shot()) != parts:
                break
            time.sleep(.02)
        else:
            raise SystemExit('The window was not flooded')
        time.sleep(.06)
        window.order('whole')
        seen = still('a whole drawing')
        if seen == flooded:
            raise SystemExit('The window was not drawn again')
        compared += 1
        if parts != seen:
            name = f'{view}-{look}-{compared}'
            save(name + '-parts', parts)
            save(name + '-whole', seen)
            problems.append(f'{view}, {look}, after {what}: {difference(parts, seen)} differ, see {name}-*.png')
            print('FAIL:', problems[-1])

    def read(times=1, still=False):
        for _ in range(times):
            machine.step(still)
            window.order('read')

    def step(what, *keyed, readings=1):
        if keyed:
            keys(*keyed)
            time.sleep(.15)
        read(readings)
        check(what)

    window.order('read')
    keys('-k', 'F9')
    time.sleep(.4)
    check('the first readings')
    for _ in range(6):
        read()
        check('a reading', moves=True)
    read(5)
    check('five readings in a row', moves=True)
    # The picture is the same when nothing but the time is another: no reading may leave a trace.
    for name, x, y in (('the first', 700, 420), ('another', 640, 560)):
        point(f'{x} {y}')
        time.sleep(.3)
        step(f'the pointer on {name} row')
    point(*(f'{640 + i} {400 + i * 11}' for i in range(20)))
    step('a moving pointer')
    point(*['scroll-down'] * 12)
    step('scrolling down')
    point(*['scroll-up'] * 5)
    step('scrolling up')
    # Where the first rows and the titles of the columns are, in the largest window.
    first, titles = (376, 314) if look == 'large' else (240, 204) if view == 'folded' else (434, 400)
    if view != 'system':
        point(f'120 {first}', 'rdown', 'rup')
        time.sleep(.4)      # Nothing is read while a menu is open.
        step('the menu closed', '-k', 'Escape', readings=2)
        control('f')
        step('a search', 'e')
        step('a longer search', 'n')
        step('no match', 'qqq')
        step('the search cleared', '-k', 'Escape')
        control('i')
        step('the details opened')
        point(f'300 {first}', 'down', 'up')
        step('a selected row', readings=2)
        step('the next row', '-k', 'Down', readings=2)
        control('i')
        step('the details closed')
        # The titles of the columns sort.
        for x in (300, 620, 1000, 1000):
            point(f'{x} {titles}', 'down', 'up')
            step('another order')
        for row in range(3):
            step('an opened row', '-k', 'Right', '-k', 'Down', readings=2)
        step('a closed row', '-k', 'Home', '-k', 'Left', readings=2)
        control('t')
        step('the tree', readings=2)
        control('t')
        control('g')
        step('the flat list')
        control('g')
        step('the apps again')
        # The heading of the summary.
        for _ in range(2):
            point('90 172', 'down', 'up')
            step('the summary turned', readings=2)
    else:
        for _ in range(3):
            step('the next section', '-k', 'Down')
        step('a folded section', '-k', 'Left', readings=2)
        step('an opened section', '-k', 'Right', readings=2)
        step('the last section', '-k', 'End')
        step('the first section', '-k', 'Home')
    for size in ('F6', 'F7', 'F8', 'F9'):
        step(f'the size of {size}', '-k', size, readings=2)
    other = 'light' if look == 'dark' else 'dark'
    for mode in (other, 'light' if other == 'dark' else 'dark'):
        APPEARANCE.write_text(f'{mode} 4263eb 1\n')
        time.sleep(.8)
        step(f'the change to {mode}')
    # Out of sight for two readings, and back.
    home = '2' if view == 'system' else '1'
    control('3')
    read(2)
    control(home)
    time.sleep(.3)
    check('coming back')
    step('a reading after it')
    save(f'{view}-{look}', seen)
    window.close()
    print(f'{view}, {look}: {compared} pictures compared, {changed} of them new')


for look in os.environ['PICTURE_LOOKS'].split():
    for view in os.environ['PICTURE_VIEWS'].split():
        play(view, look)
pointer.stdin.close()
if not problems:
    print('Every picture made of parts is the one the whole window drawn afresh gives.')
sys.exit(bool(problems))
