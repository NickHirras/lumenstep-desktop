# SPDX-License-Identifier: GPL-2.0-or-later
"""The part of activity/bench that runs in the test's own session, and the report of what it found.

    bench.py session            measure, in the headless session activity/bench started
    bench.py report RESULT      print a result as a table
    bench.py compare RESULT BASELINE
    bench.py gate STAIR RESULT GATES
"""
import bisect
import glob
import json
import os
import re
import shutil
import signal
import struct
import subprocess
import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
OUT = Path('/work/build/activity/bench')
SHIM = OUT / 'bench-shim.so'
MONITOR, FLOOR, COVER = 'LumenActivity', 'bench-floor', 'bench-cover'
WARM = 8            # seconds a window gets to settle before anything is done to it
AGE = 30            # seconds after it showed that a window is measured, the monitor and the empty one alike. By then the
                    # work of starting is over for both. The bridges of an app are busy for up to 20 seconds.
# Which feature a moment of processor time belongs to: the first of these found anywhere in the stack.
FEATURES = [
    ('Power: GPU time of each process', r'findCardFiles|readCardFile|parseCardFile|creditCards'),
    ('Names: service and app group', r'readNames|unitIn|deriveAppGroup|stripTrailingInstanceToken'),
    ('Power: battery share', r'shareBattery|powerScore'),
    ('Process list: read every process', r'sampleProcesses'),
    ('Sensors: temperatures, fans, power, disk, network, pressure', r'LASystemTelemetry|LAPowerStatus|LADiskStats|'
     r'LANetworkStats|LAPressureStats|LATempSensor|LAFanSensor'),
    ('GPU cards', r'LAGPU'),
    ('CPU, memory and load', r'sampleCPU|sampleMemory|sampleLoadAndUptime'),
    ('Snapshot: copy and free', r'LAProcSampler.*(initWithPrevious|dealloc)|LAPages.*dealloc|LAProcessEntry.*dealloc'),
    ('Services list', r'LAServiceList|sampleServices|rebuildServices'),
    ('Process list: sort and filter', r'filteredProcesses|LAOutline|LAKeepingOrder|compareProcesses|flattenProcessTree'),
    ('Process list: draw rows', r'LAProcessList.*drawRect'),
    ('Process list: selection and accessibility', r'LAProcessList.*replace|LMAccessibility|LMSelection|'
     r'lumenAccessibility|LumenAccessibility|atspi|Atspi'),
    ('Summary and System: draw charts', r'LAReadout.*draw|LMChart|drawHistory|drawRing|LAReadout'),
    ('Inspector', r'LAInspector|inspectDetail|publishDetail'),
    ('Window layout and status line', r'LAMonitor.*(layout|status|publish)'),
    ('Menu bar', r'LumenMenus|DBusMenu|dbusmenu|menuNeedsUpdate|LMMenu'),
    ('Header and bar buttons', r'LMBarButton|LMHeader|LMPillMark|LABarButton'),
    ('Theme: other drawing', r'LumenTheme|\bLM[A-Z]'),
    ('Wayland: send the picture', r'WaylandCairo|wl_|lumenPresent|WLFrame'),
]
DRAWS = {'libcairo', 'libpixman-1', 'libfreetype', 'libfontconfig', 'libharfbuzz', 'libpango-1.0', 'libpangocairo-1.0'}
FOLDED, OPEN = ['-SummaryFolded', 'YES'], ['-SummaryFolded', 'NO']
SCENARIOS = [  # name, view, state, more arguments, processes it runs with ('all' or the first population)
    # The list alone, and with the summary above it, which reads the sensors too and draws two charts.
    ('processes', 'processes', 'front', FOLDED, 'all'),
    ('processes with summary', 'processes', 'front', OPEN, 'all'),
    ('system', 'system', 'front', [], 'first'),
    ('services', 'services', 'front', [], 'first'),
    ('minimized', 'processes', 'minimized', OPEN, 'first'),         # by the compositor
    ('minimized by app', 'processes', 'self-minimized', OPEN, 'first'),
    ('covered', 'processes', 'covered', OPEN, 'first'),
    ('paused', 'processes', 'paused', OPEN, 'first'),
    ('pointer resting', 'processes', 'resting', FOLDED, 'first'),
    ('pointer moving', 'processes', 'moving', FOLDED, 'first'),
]


def text(path):
    try:
        return Path(path).read_text(errors='replace')
    except OSError:
        return ''


def names():
    source = (HERE / 'bench-shim.c').read_text()
    return re.findall(r'"(\w+)"', source.split('/* names */')[1].split('/* end */')[0])


def family(pid):
    parents = {}
    for stat in glob.glob('/proc/[0-9]*/stat'):
        fields = text(stat).rsplit(')', 1)[-1].split()
        if len(fields) > 1:
            parents.setdefault(int(fields[1]), []).append(int(stat.split('/')[2]))
    found, look = [], [pid]
    while look:
        one = look.pop()
        found.append(one)
        look += parents.get(one, [])
    return found


def usage(pid, alone=False):
    """Processor nanoseconds of the main thread and of everything else the app ran, and how often a thread woke.

    `alone` leaves out what the process started: the session's compositor started the test itself.
    """
    wakes = 0
    for one in [pid] if alone else family(pid):
        for task in glob.glob(f'/proc/{one}/task/*'):
            status = text(task + '/status')
            if '\nvoluntary_ctxt_switches:' in status:
                wakes += int(status.split('\nvoluntary_ctxt_switches:')[1].split()[0])
    # A thread that ended takes its own count with it. The process keeps the sum, and that of children that ended.
    tick = 1e9 / os.sysconf('SC_CLK_TCK')
    whole = text(f'/proc/{pid}/stat').rsplit(')', 1)[-1].split()
    total = sum(int(n) for n in whole[11:13 if alone else 15]) * tick if len(whole) > 14 else 0
    for one in [] if alone else family(pid)[1:]:
        child = text(f'/proc/{one}/stat').rsplit(')', 1)[-1].split()
        total += sum(int(n) for n in child[11:13]) * tick if len(child) > 14 else 0
    main = int((text(f'/proc/{pid}/schedstat').split() or [0])[0])
    return dict(main=main, others=max(0, total - main), total=total, wakes=wakes)


def memory(pid):
    """MiB by what holds it. `private` is what goes away when the app ends."""
    kinds = dict(heap=0, buffers=0, libraries=0, fonts=0, files=0, stack=0)
    total = dict(pss=0, rss=0, private=0)
    kind = 'heap'
    for line in text(f'/proc/{pid}/smaps').splitlines():
        first = line.split(None, 1)[0]
        if not first.endswith(':'):
            path = line.split(None, 5)[5] if len(line.split(None, 5)) > 5 else ''
            kind = ('heap' if not path or path == '[heap]' else 'stack' if path.startswith('[stack') else
                    'buffers' if 'memfd:' in path or '/dev/shm' in path or '(deleted)' in path else
                    'fonts' if re.search(r'\.(ttf|otf|ttc|pcf)|fontconfig', path) else
                    'libraries' if '.so' in path or path.endswith(('/LumenActivity', '/bench-floor', '/Lumen')) else
                    'heap' if path.startswith('[') else 'files')
            continue
        number = int(line.split()[1]) / 1024 if line.split()[1].isdigit() else 0
        if first == 'Pss:':
            kinds[kind] += number
            total['pss'] += number
        elif first == 'Rss:':
            total['rss'] += number
        elif first in ('Private_Clean:', 'Private_Dirty:'):
            total['private'] += number
    return {**{k: round(v, 1) for k, v in total.items()}, 'by': {k: round(v, 1) for k, v in kinds.items()}}


def counts(path):
    try:
        raw = Path(path).read_bytes()
    except OSError:
        return {}
    return dict(zip(names(), struct.unpack(f'<{len(raw) // 8}Q', raw)))


def compositor():
    for stat in glob.glob('/proc/[0-9]*/stat'):
        if '(labwc' in text(stat):
            return int(stat.split('/')[2])
    return 0


def run(*command, **more):
    return subprocess.run(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, **more).stdout


def population(count, churn=0):
    made = subprocess.Popen([OUT / 'bench-procs', str(count), str(churn)], stdout=subprocess.PIPE, text=True)
    assert made.stdout.readline().strip() == 'ready'
    time.sleep(1)
    return made


def end(made):
    made.kill()
    made.wait()
    time.sleep(1.5)


def window(app, verb=None):
    listed = run('wlrctl', 'toplevel', 'list')
    if verb:
        run('wlrctl', 'toplevel', verb, f'app_id:{app}')
        time.sleep(1)
    return app in listed


def launch(name, arguments=(), more=None, log='app.log'):
    env = {**os.environ, **(more or {})}
    out = open(OUT / log, 'w')
    if name == MONITOR:
        command = ['bash', '/work/activity/start', '-GSBackend', 'libgnustep-wayland', *arguments]
    else:
        command = [OUT / name, '-GSTheme', '/work/build/Lumen.theme', '-GSBackend', 'libgnustep-wayland',
                   '-GSSuppressAppIcon', 'YES', '-NSInterfaceStyleDefault', 'NSWindows95InterfaceStyle',
                   '-NSMenuInterfaceStyle', 'NSWindows95InterfaceStyle', *arguments]
    app = subprocess.Popen(command, env=env, stdout=out, stderr=out)
    for _ in range(100):
        if window(name):
            break
        time.sleep(.1)
    else:
        raise SystemExit(f'{name} showed no window: {text(OUT / log)[-600:]}')
    app.shown = time.monotonic()
    window(name, 'maximize')
    return app


def ripen(app):
    """Wait until the window is as old as all of them are when they are measured."""
    time.sleep(max(0, app.shown + AGE - time.monotonic()))


def close(app):
    if app.args[0] == 'bash' and app.args[1] == '-c':
        os.killpg(app.pid, signal.SIGTERM)
    app.terminate()
    try:
        app.wait(5)
    except subprocess.TimeoutExpired:
        app.kill()
        app.wait()
    time.sleep(.5)


def measured(pid, seconds, interval):
    """What one reading costs and what a second at rest costs, over `seconds`."""
    labwc = compositor()
    one, drawn, begun = usage(pid), usage(labwc, True), time.monotonic()
    time.sleep(seconds)
    two, shown, spent = usage(pid), usage(labwc, True), time.monotonic() - begun
    readings = spent / interval
    main, whole = (two['main'] - one['main']) / 1e6, (two['total'] - one['total']) / 1e6
    return dict(
        main_ms=round(main / readings, 2), worker_ms=round(max(0, whole - main) / readings, 2),
        cpu_ms=round(whole / readings, 2), core_percent=round(whole / spent / 10, 3),
        compositor_ms=round((shown['total'] - drawn['total']) / 1e6 / readings, 2),
        wakes=round((two['wakes'] - one['wakes']) / spent, 1), memory=memory(pid),
        threads=len(glob.glob(f'/proc/{pid}/task/*')), files=len(os.listdir(f'/proc/{pid}/fd')))


def point(x, y):
    # wlrctl only moves by a distance. Go to the corner first.
    run('wlrctl', 'pointer', 'move', '-4000', '-4000')
    run('wlrctl', 'pointer', 'move', str(x), str(y))


def wander():
    """Move the pointer down and up the list, a third of a row at a time, thirty times a second."""
    return subprocess.Popen(['bash', '-c', 'while :; do for d in 12 -12; do for i in {1..60}; do '
                             'wlrctl pointer move 0 $d; sleep .03; done; done; done'], start_new_session=True)


def arrange(state, cover):
    """Put the monitor's window in `state`. Returns a window that covers it, to close afterwards."""
    if state == 'minimized':
        window(MONITOR, 'minimize')
    elif state == 'self-minimized':
        for tries in range(1, 4):
            run('wtype', '-M', 'ctrl', '-k', 'm', '-m', 'ctrl')      # Window > Minimize
            time.sleep(1)
            if subprocess.run(['wlrctl', 'toplevel', 'find', f'app_id:{MONITOR}', 'state:minimized'],
                              stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0:
                break
            print(f'  Ctrl+M did not minimize the window, time {tries}', flush=True)
        else:
            raise SystemExit('Ctrl+M does not minimize the window')
    elif state == 'covered':
        cover = launch(FLOOR, log='cover.log')
        window(FLOOR, 'focus')
    elif state in ('paused', 'paused-left'):
        run('wtype', '-M', 'ctrl', '-k', 'p', '-m', 'ctrl')
        if state == 'paused-left':
            run('wtype', '-k', 'Tab')           # out of the search field, whose caret blinks
    elif state in ('resting', 'moving'):
        point(700, 300)
        cover = wander() if state == 'moving' else None
    time.sleep(2)
    return cover


def settled(interval=.25):
    """Memory once the Flight Recorder holds its sixty readings, which takes two minutes at the usual pace."""
    app = launch(MONITOR, ['-View', 'processes', '-Interval', str(interval)])
    time.sleep(WARM + 70 * interval)
    try:
        (OUT / 'smaps-settled').write_text(text(f'/proc/{app.pid}/smaps'))
        return memory(app.pid)
    finally:
        close(app)


def holders(path):
    """Who asked for the program's memory, biggest first: bytes held, pieces held, pieces ever, bytes at the peak, and the frames."""
    raw, places, named = Path(path).read_bytes(), [], {}
    symbols = Symbols(Path(f'{path}.maps').read_text(), text(f'{path}.methods'))
    for at in range(0, len(raw) - 223, 224):
        size, count, ever, most, *frames = struct.unpack('<28Q', raw[at:at + 224])
        stack = []
        for address in frames:
            if not address:
                break
            if address not in named:
                named[address] = '!'.join(symbols.name(address - 1))
            stack.append(named[address])
        places.append((size, count, ever, most, stack))
    return sorted(places, key=lambda p: -p[0])


def live(name, arguments, tag, seconds):
    """What holds the window's memory after `seconds`: by mapping, who asked for it, and what is free and still kept.

    Twice, as remembering who asked takes memory too and moves the rest about.
    """
    found = {}
    for how in ('LA_BENCH_HEAP', 'LA_BENCH_LIVE'):
        path = OUT / (f'live-{tag}' if how == 'LA_BENCH_LIVE' else f'heap-{tag}')
        app = launch(name, arguments, {'LD_PRELOAD': str(SHIM), how: str(path)})
        time.sleep(seconds)
        try:
            if how == 'LA_BENCH_HEAP':
                (OUT / f'smaps-{tag}').write_text(text(f'/proc/{app.pid}/smaps'))
                found['memory'] = memory(app.pid)
            os.kill(app.pid, signal.SIGRTMIN + 7)
            time.sleep(3)
            if how == 'LA_BENCH_HEAP':
                os.kill(app.pid, signal.SIGRTMIN + 8)
                time.sleep(.5)
                found['trimmed'] = memory(app.pid)
        finally:
            close(app)
    places = holders(OUT / f'live-{tag}')
    with open(OUT / f'live-{tag}.txt', 'w') as out:
        for size, count, ever, most, stack in places:
            print(f'{size} {count} {ever} {most} ' + ' < '.join(stack), file=out)
    return dict(held=round(sum(p[0] for p in places) / 2**20, 1),
                most=round(sum(p[3] for p in places) / 2**20, 1), pieces=sum(p[1] for p in places), **found)


def cost(view, state, more, interval, seconds):
    app = launch(MONITOR, ['-View', view, '-Interval', str(interval), *more])
    time.sleep(WARM)
    cover = arrange(state, None)
    ripen(app)
    try:
        return measured(app.pid, seconds, interval)
    finally:
        if cover:
            close(cover)
        close(app)


class Symbols:
    """Names for the places a profile holds, from each program's and library's own table."""

    def __init__(self, maps, methods=''):
        """`methods` is where each Objective-C method is, from bench-shim.c: most libraries have no names for them."""
        self.spans, self.tables, bases = [], {}, {}
        self.methods = sorted((int(line.split(None, 1)[0], 16), line.split(None, 1)[1])
                              for line in methods.splitlines() if ' ' in line)
        self.places = [m[0] for m in self.methods]
        for line in maps.splitlines():
            parts = line.split(None, 5)
            if len(parts) < 6 or not parts[5].startswith('/'):
                continue
            low, high = (int(n, 16) for n in parts[0].split('-'))
            bases[parts[5]] = min(bases.get(parts[5], low), low)
            self.spans.append((low, high, parts[5]))
        self.spans.sort()
        self.starts, self.bases = [s[0] for s in self.spans], bases

    def table(self, path):
        if path not in self.tables:
            found = {}
            for flags in (['-D'], []):
                for line in run('nm', '-n', '--defined-only', *flags, path).splitlines():
                    parts = line.split()
                    if len(parts) == 3 and parts[1] in 'tTwW':
                        found.setdefault(int(parts[0], 16), parts[2])
            self.tables[path] = (sorted(found), found)
        return self.tables[path]

    def name(self, address):
        at = bisect.bisect_right(self.starts, address) - 1
        if at < 0 or address >= self.spans[at][1]:
            return '?', '?'
        path = self.spans[at][2]
        order, found = self.table(path)
        where = bisect.bisect_right(order, address - self.bases[path]) - 1
        module = path.rsplit('/', 1)[1].split('.so')[0]
        # The nearest name before the address, whichever table has it.
        near = bisect.bisect_right(self.places, address) - 1
        if near >= 0 and self.places[near] >= (order[where] + self.bases[path] if where >= 0 else self.bases[path]):
            return module, self.methods[near][1]
        return module, found[order[where]] if where >= 0 else '?'


def profile(path, main):
    """Shares of processor time by feature for the main thread and for the others, and the busiest functions."""
    try:
        raw, maps = Path(path).read_bytes(), Path(f'{path}.maps').read_text()
    except OSError:
        return {}
    symbols, named = Symbols(maps), {}
    shares = {'main': {}, 'others': {}}
    inside, own, total = {}, {}, {'main': 0, 'others': 0}
    for at in range(0, len(raw) - 255, 256):
        thread, count, *frames = struct.unpack('<32Q', raw[at:at + 256])
        stack = []
        for address in frames[:min(count, 30)]:
            if address not in named:
                named[address] = symbols.name(address - 1)
            stack.append(named[address])
        while stack and stack[0][0] == 'bench-shim':
            stack.pop(0)
        stack = stack[1:]      # the kernel's way back from the signal
        if not stack:
            continue
        who = 'main' if thread == main else 'others'
        total[who] += 1
        joined = ' '.join(f'{m}!{s}' for m, s in stack)
        feature = next((name for name, pattern in FEATURES if re.search(pattern, joined)), None)
        if not feature:
            modules = {m for m, _ in stack}
            feature = ('Wayland: send the picture' if modules & {'libgnustep-wayland-032', 'libwayland-client'} else
                       'Drawing in the toolkit' if modules & DRAWS else
                       'Menu bar and accessibility over D-Bus' if modules & {'libdbus-1', 'libgio-2.0', 'libglib-2.0',
                                                                            'libgobject-2.0', 'libatspi'} else
                       'Run loop: its own turns' if who == 'main' else 'Threads of the toolkit')
        shares[who][feature] = shares[who].get(feature, 0) + 1
        own[stack[0][0]] = own.get(stack[0][0], 0) + 1
        for symbol in {f'{m}!{s}' for m, s in stack if m in (MONITOR, 'Lumen', 'bench-sampler') and s != '?'}:
            inside[symbol] = inside.get(symbol, 0) + 1
    moments = total['main'] + total['others']
    if not moments:
        return {}
    share = lambda table, of: {k: round(v / of, 3) for k, v in sorted(table.items(), key=lambda i: -i[1])}
    return dict(moments=moments, main_share=round(total['main'] / moments, 3),
                main=share(shares['main'], max(1, total['main'])),
                others=share(shares['others'], max(1, total['others'])),
                by_library=share(own, moments), busiest=dict(list(share(inside, moments).items())[:40]))


def wire(log, start):
    """What the window sent the compositor since byte `start` of its protocol log: pictures and their size."""
    sent = text(log)[start:]
    commits = len(re.findall(r'-> wl_surface[@#]\d+\.commit\(', sent))
    pixels = sum(int(w) * int(h) for w, h in re.findall(
        r'-> wl_surface[@#]\d+\.damage(?:_buffer)?\(-?\d+, -?\d+, (\d+), (\d+)\)', sent))
    return commits, pixels


def stalls(log):
    lengths = [int(line.split()[2]) for line in text(log).splitlines() if line.startswith('stall ')]
    return dict(longest_ms=max(lengths, default=0), over_100_ms=sum(1 for n in lengths if n >= 100))


def counted(name, arguments, state, interval, seconds, tag):
    """The window with the shim in it: files opened, memory asked for, how often it asks what happened, where the time goes."""
    shim = {'LA_BENCH_COUNTS': f'/tmp/counts-{tag}', 'LA_BENCH_PROFILE': str(OUT / f'profile-{tag}'),
            'LD_PRELOAD': str(SHIM)}
    Path(shim['LA_BENCH_COUNTS']).unlink(missing_ok=True)
    app = launch(name, arguments, shim)
    time.sleep(WARM)
    cover = arrange(state, None)
    ripen(app)
    try:
        before = counts(shim['LA_BENCH_COUNTS'])
        os.kill(app.pid, signal.SIGRTMIN + 5)
        time.sleep(seconds)
        os.kill(app.pid, signal.SIGRTMIN + 6)
        time.sleep(.5)
        after = counts(shim['LA_BENCH_COUNTS'])
    finally:
        if cover:
            close(cover)
        close(app)
    readings = seconds / interval
    found = {k: round((after[k] - before.get(k, 0)) / readings, 1) for k in after}
    found['files_opened'] = round(sum(v for k, v in found.items() if k.startswith(('proc_', 'sys_', 'elsewhere'))), 1)
    found['polls_a_second'] = round(found.pop('waits') * readings / seconds, 1)
    found['profile'] = profile(shim['LA_BENCH_PROFILE'], app.pid)
    return found


def watched(name, arguments, state, interval, seconds, tag, keys=None):
    """Another look, with the protocol log and the stall watch: both are too slow to have beside the profile."""
    watch = {'WAYLAND_DEBUG': 'client', 'LUMEN_STALL_LOG': str(OUT / f'stalls-{tag}.log'), 'LUMEN_STALL_MS': '50'}
    Path(watch['LUMEN_STALL_LOG']).unlink(missing_ok=True)
    log = f'wire-{tag}.log'
    app = launch(name, arguments, watch, log)
    time.sleep(WARM)
    cover = arrange(state, None)
    try:
        Path(watch['LUMEN_STALL_LOG']).write_text('')
        start = len(text(OUT / log))
        if keys:
            keys()
        time.sleep(seconds)
        commits, pixels = wire(OUT / log, start)
    finally:
        if cover:
            close(cover)
        close(app)
    readings = seconds / interval
    return dict(pictures_sent=round(commits / readings, 2), megapixels_redrawn=round(pixels / readings / 1e6, 3),
                stalls=stalls(watch['LUMEN_STALL_LOG']))


def explain(view, state, more, interval, seconds):
    tag = '-'.join([view, state, *more]).replace('--', '-')
    arguments = ['-View', view, '-Interval', str(interval), *more]
    return {**counted(MONITOR, arguments, state, interval, seconds, tag),
            **watched(MONITOR, arguments, state, interval, min(seconds, 12), tag)}


def busy_hands():
    """Someone who searches, sorts, turns the tree and the groups on and walks down a long list."""
    def press(*keys, wait=.25):
        run('wtype', *keys)
        time.sleep(wait)
    for letter in 'idle':
        press(letter)
    press('-k', 'Escape')
    press('-M', 'ctrl', '-k', 't', '-m', 'ctrl', wait=1)
    press('-M', 'ctrl', '-k', 't', '-m', 'ctrl', wait=1)
    press('-M', 'ctrl', '-k', 'g', '-m', 'ctrl', wait=1)
    press('-M', 'ctrl', '-k', 'g', '-m', 'ctrl', wait=1)
    for _ in range(12):
        press('-k', 'Next', wait=.15)
    press('-M', 'ctrl', '-k', 'i', '-m', 'ctrl', wait=1)
    for _ in range(12):
        press('-k', 'Down', wait=.15)
    press('-k', 'End', wait=.5)
    press('-k', 'Home', wait=.5)


def sampler(*arguments, more=None, program='bench-sampler'):
    done = subprocess.run([OUT / program, *map(str, arguments)], env={**os.environ, **(more or {})},
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    try:
        found = json.loads(done.stdout.strip().splitlines()[-1])
    except (ValueError, IndexError):
        found = dict(failed=done.returncode, said=(done.stdout + done.stderr)[-800:])
    if 'counts' in found:
        each = dict(zip(names(), found.pop('counts')))
        found['files_opened'] = round(sum(v for k, v in each.items() if k.startswith(('proc_', 'sys_', 'elsewhere'))))
        found['opened'] = {k: v for k, v in each.items() if v and k.startswith(('proc_', 'sys_', 'elsewhere'))}
        found['allocations'], found['allocated_bytes'] = round(each['allocations']), round(each['allocated_bytes'])
    return found, done.stderr


def session():
    parts = os.environ['BENCH_PARTS'].split()
    seconds, interval = float(os.environ['BENCH_SECONDS']), 2
    populations = [int(n) for n in os.environ['BENCH_PROCESSES'].split()]
    result = dict(seconds=seconds, interval=interval, age=AGE, window='1920x1200 maximized', cores=os.cpu_count(),
                  kernel=os.uname().release, machine=text('/proc/cpuinfo').split('model name\t: ')[-1].split('\n')[0],
                  parts=parts)

    def save():
        (OUT / 'result.json.part').write_text(json.dumps(result, indent=1))

    # The first window of a session also starts the accessibility service. Nobody measures that one.
    close(launch(MONITOR, ['-Interval', str(interval)]))

    for count in populations:
        made = population(count)
        key = str(count)
        print(f'{count} processes', flush=True)
        if 'sampler' in parts:
            shim = {'LD_PRELOAD': str(SHIM), 'LA_BENCH_COUNTS': '/tmp/counts-sampler'}
            readings = 1000 if count <= 500 else 200
            found, _ = sampler('samples', readings)
            tallied, _ = sampler('samples', min(readings, 300), more=shim)
            for name in ('files_opened', 'opened', 'allocations', 'allocated_bytes'):
                found[name] = tallied.get(name)
            sampler('samples', 300, more={**shim, 'LA_BENCH_PROFILE': str(OUT / f'profile-sampler-{count}')})
            found['profile'] = profile(OUT / f'profile-sampler-{count}', -1).get('others', {})
            paced, _ = sampler('paced', 40)
            found['paced'] = {k: paced.get(k) for k in ('samples', 'cpu_us', 'cpu_us_median', 'cpu_us_p95', 'failed', 'said')}
            found['kept_files'], _ = sampler('kept')
            found['clock'], _ = sampler('clock') if count <= 500 else ({}, '')
            found['floors'], _ = sampler('floors')
            found['parts'], _ = sampler('parts')
            # The sensors of the computer the test runs on, read-only: a made-up one answers at once.
            real, _ = sampler('parts', more={'LUMEN_ACTIVITY_SYS_ROOT': '', 'LUMEN_ACTIVITY_PROC_ROOT': ''})
            found['real_sensors'] = {k: real.get(k) for k in ('telemetry', 'gpus')}
            result.setdefault('sampler', {})[key] = found
            save()
        for name, view, state, more, where in SCENARIOS:
            if os.environ.get('BENCH_STATES') and name not in os.environ['BENCH_STATES'].split(','):
                continue
            if where == 'first' and count != populations[0]:
                continue
            if 'app' in parts:
                print(f'  {name}', flush=True)
                result.setdefault('app', {}).setdefault(key, {})[name] = cost(view, state, more, interval, seconds)
                save()
            if 'explain' in parts:
                print(f'  {name}, explained', flush=True)
                result.setdefault('explain', {}).setdefault(key, {})[name] = explain(view, state, more, interval, seconds)
                save()
        if 'settled' in parts or 'app' in parts and not os.environ.get('BENCH_STATES'):
            result.setdefault('settled', {})[key] = settled()
            save()
        if 'explain' in parts and count == populations[-1] and not os.environ.get('BENCH_STATES'):
            print('  busy hands', flush=True)
            found = watched(MONITOR, ['-View', 'processes', '-Interval', str(interval)], 'front', interval, 4,
                            'busy-hands', busy_hands)
            result['busy_hands'] = dict(processes=count, stalls=found['stalls'])
            save()
        end(made)

    if 'live' in parts:
        made = population(populations[0])
        wait = WARM + 70 * .25
        print('who holds the memory', flush=True)
        result['live'] = dict(
            monitor=live(MONITOR, ['-View', 'overview', '-Interval', '.25'], 'monitor', wait),
            empty=live(FLOOR, [], 'empty', WARM), menu=live(FLOOR, ['-Menu', 'YES'], 'menu', WARM))
        end(made)
        save()

    if 'floor' in parts:
        print('empty window', flush=True)
        # One window for each state, so that all of them are as old as the monitor's.
        shutil.copy(OUT / FLOOR, OUT / COVER)
        result['floor'] = {}
        for state, arguments, wanted in (('front', [], seconds), ('minimized', [], min(seconds, 15)),
                                         ('menu', ['-Menu', 'YES'], seconds), ('covered', [], min(seconds, 15))):
            app = launch(FLOOR, arguments, log='floor.log')
            time.sleep(WARM)
            cover = None
            if state == 'minimized':
                window(FLOOR, 'minimize')
            elif state == 'covered':        # as the monitor is, by another of its kind under a name of its own
                cover = launch(COVER, log='cover.log')
                window(COVER, 'focus')
            ripen(app)
            result['floor'][state] = measured(app.pid, wanted, interval)
            if state == 'front':
                (OUT / 'smaps-floor').write_text(text(f'/proc/{app.pid}/smaps'))
            if cover:
                close(cover)
            close(app)
        if 'explain' in parts:
            result['floor']['why'] = counted(FLOOR, [], 'front', interval, seconds, 'floor')
        save()

    if 'soak' in parts:
        long, fast = float(os.environ['BENCH_SOAK']), .25
        print(f'{long:.0f} seconds with processes that come and go', flush=True)
        made = population(populations[0], 20)
        app = launch(MONITOR, ['-View', 'processes', '-Interval', str(fast)], log='soak.log')
        time.sleep(WARM)
        seen = []
        begun = time.monotonic()
        while time.monotonic() - begun < long and app.poll() is None:
            use = memory(app.pid)
            seen.append(dict(at=round(time.monotonic() - begun), pss=use['pss'], private=use['private'],
                             files=len(os.listdir(f'/proc/{app.pid}/fd')),
                             threads=len(glob.glob(f'/proc/{app.pid}/task/*'))))
            time.sleep(10)
        half = seen[len(seen) // 2:]
        alive = app.poll() is None
        run('wtype', '-M', 'ctrl', '-k', 'w', '-m', 'ctrl')
        try:
            left = app.wait(8)
        except subprocess.TimeoutExpired:
            left = 'did not close'
            close(app)
        said = text(OUT / 'soak.log')
        result['soak'] = dict(
            seconds=long, readings=round(long / fast), survived=alive, exit=left,
            complaints=len(re.findall(r'(?i)exception|unrecognized selector|segmentation|abort', said)),
            pss_first=seen[1]['pss'] if len(seen) > 1 else None, pss_last=seen[-1]['pss'] if seen else None,
            private_growth_second_half=round(half[-1]['private'] - half[0]['private'], 1) if half else None,
            files_first=seen[0]['files'] if seen else None, files_last=seen[-1]['files'] if seen else None,
            threads_last=seen[-1]['threads'] if seen else None, seen=seen)
        found, _ = sampler('samples', 10000)
        result['soak']['sampler'] = {k: found.get(k) for k in (
            'samples', 'growth_bytes', 'growth_samples', 'files_left_open', 'cpu_us_max', 'failed', 'said')}
        end(made)
        save()

    if 'sanitize' in parts:
        print('sanitizers', flush=True)
        made = population(populations[0], 20)
        checks = {'ASAN_OPTIONS': 'detect_leaks=0:halt_on_error=0', 'UBSAN_OPTIONS': 'print_stacktrace=1'}
        found, said = sampler('churn', 400, more=checks, program='bench-sanitized')
        (OUT / 'sanitize.log').write_text(said)
        result['sanitize'] = dict(readings=found.get('samples'), failed=found.get('failed'),
                                  address=len(re.findall(r'ERROR: AddressSanitizer', said)),
                                  undefined=len(re.findall(r'runtime error:', said)),
                                  kinds=sorted(set(re.findall(r'runtime error: ([^\n]{0,70})', said)))[:12])
        end(made)
        save()

    (OUT / 'result.json').write_text(json.dumps(result, indent=1))


def table(rows):
    widths = [max(len(str(row[i])) for row in rows) for i in range(len(rows[0]))]
    for at, row in enumerate(rows):
        print('| ' + ' | '.join(str(cell).ljust(widths[i]) if i == 0 else str(cell).rjust(widths[i])
                                for i, cell in enumerate(row)) + ' |')
        if at == 0:
            print('| ' + ' | '.join('-' * (w - (i > 0)) + (':' if i else '') for i, w in enumerate(widths)) + ' |')
    print()


def report(result):
    print(f"Activity Monitor on {result['machine']}, {result['cores']} processors, Linux {result['kernel']}. "
          f"One reading every {result['interval']} s, {result['window']}, each state for {result['seconds']:.0f} s.\n")
    for count, views in result.get('app', {}).items():
        print(f'**The window, {count} made-up processes**\n')
        rows = [['State', 'CPU a reading', 'main', 'worker', 'compositor', '% of a core', 'wakeups/s', 'PSS',
                 'RSS', 'private']]
        for name, m in views.items():
            rows.append([name, f"{m['cpu_ms']} ms", m['main_ms'], m['worker_ms'], m['compositor_ms'],
                         m['core_percent'], m['wakes'], f"{m['memory']['pss']} MiB", m['memory']['rss'],
                         m['memory']['private']])
        table(rows)
        full = result.get('settled', {}).get(count)
        if full:
            print(f"Once the Flight Recorder is full: PSS {full['pss']} MiB, RSS {full['rss']}, private {full['private']}. "
                  'By what holds it, MiB of PSS: ' + ', '.join(f'{k} {v}' for k, v in full['by'].items())
                  + (('. Empty window: ' + ', '.join(f'{k} {v}' for k, v in result['floor']['front']['memory']['by'].items()))
                     if 'floor' in result else '') + '\n')
    if 'floor' in result:
        rows = [['Empty window', 'CPU a reading', 'main', 'compositor', '% of a core', 'wakeups/s', 'PSS', 'RSS', 'private']]
        for state, m in result['floor'].items():
            if state == 'why':
                continue
            rows.append([state, f"{m['cpu_ms']} ms", m['main_ms'], m['compositor_ms'], m['core_percent'], m['wakes'],
                         f"{m['memory']['pss']} MiB", m['memory']['rss'], m['memory']['private']])
        table(rows)
    for count, views in result.get('explain', {}).items():
        print(f'**Why, {count} processes** (a reading)\n')
        rows = [['State', 'files opened', 'allocations', 'MiB asked for', 'polls/s', 'pictures sent',
                 'megapixels redrawn', 'longest stall']]
        for name, m in views.items():
            rows.append([name, m['files_opened'], m['allocations'], round(m['allocated_bytes'] / 2**20, 1),
                         m['polls_a_second'], m['pictures_sent'], m['megapixels_redrawn'],
                         f"{m['stalls']['longest_ms']} ms"])
        if count == next(iter(result['explain'])) and 'why' in result.get('floor', {}):
            m = result['floor']['why']
            rows.append(['empty window', m['files_opened'], m['allocations'], round(m['allocated_bytes'] / 2**20, 1),
                         m['polls_a_second'], '', '', ''])
            views = {**views, 'empty window': m}
        table(rows)
        for name, m in views.items():
            shares = m.get('profile') or {}
            if not shares:
                continue
            print(f"{name}: main thread {shares['main_share']:.0%} of {shares['moments']} moments. " + ', '.join(
                f'{k} {v:.0%}' for k, v in list(shares['main'].items())[:7]) + '\n')
    for count, m in result.get('sampler', {}).items():
        print(f"**The sampler alone, {m.get('processes', count)} processes**\n")
        rows = [['A reading', 'value'],
                ['CPU, mean', f"{m['cpu_us'] / 1000:.2f} ms"], ['CPU, 95th percentile', f"{m['cpu_us_p95'] / 1000:.2f} ms"],
                ['in the kernel', f"{m['kernel_share']:.0%}"], ['files opened', m['files_opened']],
                ['read calls', m['read_calls']], ['allocations', m['allocations']],
                ['bytes asked for', m['allocated_bytes']], ['kept per snapshot', f"{m['kept_per_snapshot_bytes'] / 1024:.0f} KiB"],
                ['kept by 60 snapshots', f"{m['kept_60_bytes'] / 2**20:.1f} MiB"]]
        table(rows)
        if m.get('paced'):
            print(f"Half a second apart, when every program that wakes at all has run: {m['paced']['cpu_us'] / 1000:.2f} ms, "
                  f"95th percentile {m['paced']['cpu_us_p95'] / 1000:.2f} ms.\n")
        if m.get('kept_files'):
            k = m['kept_files']
            print(f"Files kept open: {k['files']}. The kernel holds {k['bytes_a_file']} bytes for each, "
                  f"{k['hidden_bytes'] / 2**20:.2f} MiB that no program is charged for. After stopping "
                  f"{k['files_after_stop']} are open.\n")
        if m.get('clock'):
            print(f"A process's clock stood still {m['clock']['stood_still']} times, and "
                  f"{m['clock']['changed_all_the_same']} times its files changed all the same.\n")
        print('Kernel floor, microseconds to read one file of every process: ' + ', '.join(
            f'{k} {v}' for k, v in m['floors'].items() if k != 'processes') + '\n')
        print('Each part by itself, microseconds: ' + ', '.join(
            f'{k} {v}' for k, v in m['parts'].items() if k != 'processes') + '\n')
        if m.get('real_sensors'):
            print(f"On this computer's own sensors, microseconds: sensors {m['real_sensors']['telemetry']}, "
                  f"graphics cards {m['real_sensors']['gpus']}\n")
        print('Where a reading goes: ' + ', '.join(f'{k} {v:.0%}' for k, v in list(m['profile'].items())[:8]) + '\n')
    if 'busy_hands' in result:
        print(f"Searching, sorting and walking a list of {result['busy_hands']['processes']}: "
              f"longest stall {result['busy_hands']['stalls']['longest_ms']} ms, "
              f"{result['busy_hands']['stalls']['over_100_ms']} over 100 ms.\n")
    if 'soak' in result:
        s = result['soak']
        print(f"**{s['readings']} readings in {s['seconds']:.0f} s while processes come and go**: "
              f"{'survived' if s['survived'] else 'DIED'}, exit {s['exit']}, {s['complaints']} complaints in its log, "
              f"PSS {s['pss_first']} → {s['pss_last']} MiB, private memory {s['private_growth_second_half']:+} MiB over "
              f"the second half, open files {s['files_first']} → {s['files_last']}. Sampler alone over "
              f"{s['sampler'].get('samples')} readings: {s['sampler'].get('growth_bytes')} bytes more kept, "
              f"{s['sampler'].get('files_left_open')} files left open.\n")
    if 'sanitize' in result:
        s = result['sanitize']
        print(f"**Sanitizers, {s['readings']} readings**: {s['address']} address errors, {s['undefined']} undefined "
              f"behaviours{': ' + '; '.join(s['kinds']) if s['kinds'] else ''}.\n")


def flat(value, path=''):
    if isinstance(value, dict):
        for key, inner in value.items():
            yield from flat(inner, f'{path}/{key}' if path else key)
    elif isinstance(value, (int, float)) and not isinstance(value, bool):
        yield path, value


def compare(result, baseline):
    """The figures a change is held to, beside the baseline's."""
    watched = re.compile(r'^app/\d+/[^/]+/(cpu_ms|main_ms|worker_ms|compositor_ms|wakes)$|^settled/\d+/(pss|rss|private)$|'
                         r'^sampler/\d+/(cpu_us|files_opened|allocations|kept_60_bytes)$|'
                         r'^explain/\d+/[^/]+/(files_opened|megapixels_redrawn)$|^busy_hands/stalls/longest_ms$')
    then = dict(flat(baseline))
    rows = [['Figure', 'baseline', 'now', 'change']]
    for path, now in flat(result):
        if watched.match(path) and path in then:
            change = f'{(now - then[path]) / then[path]:+.0%}' if then[path] else '—'
            rows.append([path, then[path], now, change])
    table(rows)


def figure(result, path):
    """The figure at "a/b/c" of a result. KeyError when the result has none."""
    for key in path.split('/'):
        if not isinstance(result, dict):
            raise KeyError(path)
        result = result[key]
    return result


def judge(result, check):
    """One gate's line: the figure, its limit and whether it passes. A figure the result lacks fails."""
    name = check['figure'] + (f" above {check['above']}" if 'above' in check else '')
    limit = ('reported only' if check.get('report') else
             f"= {json.dumps(check['equals'])}" if 'equals' in check else f"<= {check['max']}")
    try:
        value = figure(result, check['figure'])
        if 'above' in check:
            value = round(value - figure(result, check['above']), 3)
        passed = (True if check.get('report') else
                  value == check['equals'] if 'equals' in check else value <= check['max'])
    except (KeyError, TypeError):
        return name, 'missing', limit, False
    return name, json.dumps(value), limit, passed


def gate(stair, result, gates):
    """Every check of this stair and of those before it. Exits 1 if one fails."""
    stairs = [s for s in gates['stairs'] if s['stair'] <= stair]
    if stair not in [s['stair'] for s in stairs]:
        sys.exit(f'There is no gate {stair}.')
    failed = count = 0
    for each in stairs:
        for check in each['checks']:
            name, value, limit, passed = judge(result, check)
            print(f"stair {each['stair']}  {'PASS' if passed else 'FAIL'}  {name}: {value}  (limit {limit})")
            failed += not passed
            count += 1
    print(f'{count - failed} of {count} checks pass' + (f', {failed} FAIL' if failed else ''))
    sys.exit(1 if failed else 0)


if __name__ == '__main__':
    if sys.argv[1] == 'session':
        session()
    elif sys.argv[1] == 'report':
        report(json.loads(Path(sys.argv[2]).read_text()))
    elif sys.argv[1] == 'compare':
        compare(json.loads(Path(sys.argv[2]).read_text()), json.loads(Path(sys.argv[3]).read_text()))
    elif sys.argv[1] == 'gate':
        gate(int(sys.argv[2]), *(json.loads(Path(path).read_text()) for path in sys.argv[3:5]))
