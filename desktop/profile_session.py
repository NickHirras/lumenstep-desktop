# SPDX-License-Identifier: GPL-2.0-or-later
"""Workload for `desktop/profile-shell session`: what a session that is used costs, and who in the shell spends it.

Every thread pool, timer and started command is named after the code that made it, before the shell is imported.
All instrumentation stays outside the login.
"""
from collections import Counter
import ctypes
import gc
import glob
import json
import os
from pathlib import Path
import re
import socket
import subprocess
import sys
import tempfile
import threading
import time
import xml.etree.ElementTree as ElementTree

if __name__ != '__main__' or os.environ.get('WLR_BACKENDS') != 'headless' or not Path('/run/.containerenv').exists():
    raise SystemExit('Run bash desktop/profile-shell session in the checkout')

from concurrent.futures import ThreadPoolExecutor
import gi
gi.require_version('Gtk', '3.0')
gi.require_version('GtkLayerShell', '0.1')
from gi.repository import GLib, Gtk

SECONDS = int(os.environ.get('LUMEN_PROFILE_SECONDS', '30'))
CYCLES = int(os.environ.get('LUMEN_PROFILE_CYCLES', '8'))
OUT = Path('/out')
fired, worked, started, submitted, stirred = (Counter() for _ in range(5))


def owner(function):
    function = getattr(function, 'func', function)
    code = getattr(getattr(function, '__func__', function), '__code__', None)
    name = getattr(function, '__qualname__', type(function).__name__)
    return f'{Path(code.co_filename).stem}.{name}' if code else name


def caller():
    frame = sys._getframe(2)
    while frame.f_code.co_filename.endswith(('thread.py', 'profile_session.py')) and frame.f_back:
        frame = frame.f_back
    return f'{Path(frame.f_code.co_filename).stem}:{frame.f_lineno}'


def name_everything():
    """Count each timer that fires and each job a pool gets, under the name of its code."""
    global idle_add
    idle_add = GLib.idle_add
    begin, submit = ThreadPoolExecutor.__init__, ThreadPoolExecutor.submit

    def named_pool(self, max_workers=None, thread_name_prefix='', *args, **kwargs):
        begin(self, max_workers, thread_name_prefix or caller(), *args, **kwargs)

    def counted_submit(self, function, *args, **kwargs):
        submitted[f'{self._thread_name_prefix} {owner(function)}'] += 1
        return submit(self, function, *args, **kwargs)
    ThreadPoolExecutor.__init__, ThreadPoolExecutor.submit = named_pool, counted_submit

    def count(kind, place):
        add = getattr(GLib, kind)

        def counted(*args, **kwargs):
            args = list(args)
            function = args[place]
            label = f'{kind} {owner(function)}'

            def run(*values):
                fired[label] += 1
                begun = time.thread_time_ns()
                try:
                    return function(*values)
                finally:
                    worked[label] += (time.thread_time_ns() - begun) / 1e6
            args[place] = run
            return add(*args, **kwargs)
        setattr(GLib, kind, counted)
    for kind, place in (('timeout_add', 1), ('timeout_add_seconds', 1), ('idle_add', 0)):
        count(kind, place)

    def audit(event, args):
        if event == 'subprocess.Popen':
            argv = args[1] if isinstance(args[1], (list, tuple)) else [args[1]]
            started[' '.join(os.path.basename(str(part)) for part in argv[:2])[:60]] += 1
    sys.addaudithook(audit)


def wait(seconds):
    loop = GLib.MainLoop()
    source = GLib.Timeout(int(seconds * 1000))
    source.set_callback(lambda *_: loop.quit())
    source.attach(None)
    loop.run()


def rollup(pid):
    fields = {}
    try:
        for line in Path(f'/proc/{pid}/smaps_rollup').read_text().splitlines()[1:]:
            name, value = line.split(':')
            fields[name] = int(value.split()[0])
    except OSError:
        pass
    return fields


def mappings():
    """Private memory of the shell by what holds it. glibc puts each thread's heap at a multiple of 64 MiB."""
    totals, held = Counter(), 'other'
    heap_end = 0
    for line in Path('/proc/self/smaps').read_text().splitlines():
        words = line.split()
        if not words[0].endswith(':'):
            start, end = (int(part, 16) for part in words[0].split('-'))
            path = ' '.join(words[5:])
            if path.startswith('/') or path.startswith('[anon:'):
                held = 'files' if path.startswith('/') else path
            elif path:
                held = path
            elif start % (1 << 26) == 0 or start == heap_end:
                held, heap_end = 'thread heaps', end
            elif end - start >= 1 << 20:
                held = 'large anonymous'
            else:
                held = 'small anonymous'
        elif words[0] == 'Private_Dirty:':
            totals[held] += int(words[1])
    return dict(totals)


def heaps():
    """What malloc holds, and how much of that is free."""
    libc = ctypes.CDLL(None)
    libc.fdopen.restype = ctypes.c_void_p
    libc.fdopen.argtypes = ctypes.c_int, ctypes.c_char_p
    libc.malloc_info.argtypes = ctypes.c_int, ctypes.c_void_p
    libc.fclose.argtypes = ctypes.c_void_p,
    with tempfile.TemporaryFile() as file:
        stream = libc.fdopen(os.dup(file.fileno()), b'w')
        libc.malloc_info(0, stream)
        libc.fclose(stream)
        file.seek(0)
        tree = ElementTree.fromstring(file.read())
    rows = []
    for heap in tree.findall('heap'):
        free = sum(int(total.get('size')) for total in heap.findall('total') if total.get('type') in ('fast', 'rest'))
        size = int(heap.find("system[@type='current']").get('size'))
        rows.append(dict(kib=size // 1024, free_kib=free // 1024))
    mapped = tree.find("total[@type='mmap']")
    return dict(count=len(rows), main=rows[0], threads_kib=sum(r['kib'] for r in rows[1:]),
                threads_free_kib=sum(r['free_kib'] for r in rows[1:]), mmap_kib=int(mapped.get('size')) // 1024)


def memory():
    now = rollup('self')
    return dict(private_kib=now['Private_Dirty'], pss_kib=now['Pss'], anon_kib=now['Pss_Anon'],
                python_blocks=sys.getallocatedblocks(), modules=len(sys.modules),
                threads=threading.active_count(), held=mappings(), malloc=heaps())


def session():
    """Each process of the session, without what the benchmark itself runs."""
    rows = {}
    for folder in glob.glob('/proc/[0-9]*'):
        pid = int(folder[6:])
        try:
            argv = Path(folder, 'cmdline').read_bytes().replace(b'\0', b' ').decode(errors='replace').strip()
        except OSError:
            continue
        if not argv or re.match(r'(bash|sh|sleep|timeout|dbus-run-session|parecord|/\S*init|catatonit)\b|.*(dbusmock|profile_services|system-bus)', argv):
            continue
        use = rollup(pid)
        if use:
            rows[f'{pid} {argv[:70]}'] = dict(pss_kib=use['Pss'], anon_kib=use['Pss_Anon'])
    return rows


def tasks(pid):
    rows = {}
    for folder in glob.glob(f'/proc/{pid}/task/*'):
        try:
            status, spent = Path(folder, 'status').read_text(), Path(folder, 'schedstat').read_text()
        except OSError:
            continue
        rows[int(folder.split('/')[-1])] = (status.split('Name:\t')[1].split('\n')[0],
                                            int(status.split('\nvoluntary_ctxt_switches:')[1].split()[0]), int(spent.split()[0]))
    return rows


def rates(before, after, seconds, names):
    rows = []
    for tid, (name, wakes, spent) in after.items():
        old = before.get(tid, (name, 0, 0))
        rows.append(dict(name=names.get(tid, name), wakes=round((wakes - old[1]) / seconds, 2),
                         cpu=round((spent - old[2]) / seconds / 1e7, 3)))
    rows.sort(key=lambda row: -row['wakes'])
    return dict(wakes=round(sum(r['wakes'] for r in rows), 1), cpu=round(sum(r['cpu'] for r in rows), 2),
                threads=[r for r in rows if r['wakes'] >= .05])


def rest(name, seconds=SECONDS):
    """Leave the session alone and count what still happens."""
    if not seconds:
        return
    renderer = desktop.layers.process.pid
    counters = [(kind, Counter(counter)) for kind, counter in
                (('timers', fired), ('timer_ms', worked), ('jobs', submitted), ('commands', started), ('stirs', stirred))]
    begun, shell_before, renderer_before = time.monotonic(), tasks('self'), tasks(renderer)
    wait(seconds)
    spent = time.monotonic() - begun
    names = {thread.native_id: thread.name for thread in threading.enumerate()}
    row = dict(phase=name, seconds=round(spent, 1), shell=rates(shell_before, tasks('self'), spent, names),
               renderer=rates(renderer_before, tasks(renderer), spent, {}))
    for (kind, before), counter in zip(counters, (fired, worked, submitted, started, stirred)):
        row[kind] = {key: round((value - before[key]) / spent, 2) for key, value in counter.most_common()
                     if value - before[key]}
    row['memory'] = memory()
    phases.append(row)
    print(name, row['shell']['wakes'], 'wakeups/s', row['shell']['cpu'], '%', row['memory']['private_kib'], 'KiB', flush=True)


class Stalls(threading.Thread):
    """Ask the shell's loop for a moment every 10 ms while it is used, and note how long each action kept it waiting."""

    def __init__(self, add):
        super().__init__(daemon=True)
        self.add, self.action, self.waits, self.done = add, '', {}, False
        self.during, self.collected, self.began = {}, Counter(), 0
        self.main = threading.main_thread().ident
        gc.callbacks.append(self.collecting)

    def collecting(self, phase, _info):
        if phase == 'start':
            self.began = time.monotonic()
        else:
            self.collected[self.action] = max(self.collected[self.action], (time.monotonic() - self.began) * 1000)

    def run(self):
        while not self.done:
            answered, asked = threading.Event(), time.monotonic()
            action = self.action
            self.add(lambda: answered.set() and False, priority=GLib.PRIORITY_HIGH)
            if not answered.wait(.016):
                frame, code = sys._current_frames().get(self.main), []
                while frame and len(code) < 8:
                    if 'importlib' not in frame.f_code.co_filename:
                        code.append(f'{Path(frame.f_code.co_filename).stem}:{frame.f_lineno}')
                    frame = frame.f_back
                answered.wait()
                self.during.setdefault(action, {})[round((time.monotonic() - asked) * 1000)] = ' < '.join(code)
            # Totals only, so that the measuring does not grow the process it measures.
            wait, seen = (time.monotonic() - asked) * 1000, self.waits.setdefault(action, [0, 0, 0])
            seen[:] = max(seen[0], wait), seen[1] + (wait > 16), seen[2] + 1
            time.sleep(.01)

    def report(self):
        """For each action, the longest wait in ms, how many were over a frame, how many there were, the longest garbage
        collection and what the shell was doing in the slowest waits."""
        return {action: dict(worst_ms=round(worst, 1), late=late, asked=asked,
                             collected_ms=round(self.collected[action], 1),
                             during=dict(sorted(self.during.get(action, {}).items(), reverse=True)[:4]))
                for action, (worst, late, asked) in self.waits.items() if action}


def end(name):
    process = desktop.apps.get(name)
    if process is not None and process.poll() is None:
        process.terminate()


def command(*argv, text=None):
    """Run a command while the shell's loop turns, since the shell is what many of them wait for."""
    process = subprocess.Popen(argv, stdin=subprocess.PIPE if text else subprocess.DEVNULL)
    if text:
        process.stdin.write(text)
        process.stdin.close()
    end = time.monotonic() + 10
    while process.poll() is None and time.monotonic() < end:
        wait(.02)
    if process.returncode is None:
        process.kill()
        raise TimeoutError(argv[0])


def key(*args):
    command('wtype', *args)


def launcher():
    desktop.launcher.toggle()
    wait(.4)
    key('calc')
    wait(.5)
    if desktop.layers.launcher.search is not None:
        desktop.launcher.toggle()
    wait(.3)


def panels():
    output, settings = next(iter(desktop.layers.sizes)), desktop.settings
    for control in (settings.quick_settings, desktop.clock_popover, settings.network_controls, desktop.workspaces):
        control.toggle_native(desktop.layers, output, 1400)
        wait(.35)
        control.toggle_native(desktop.layers, output, 1400)
        wait(.15)


def notices():
    for number in range(6):
        command('notify-send', '-a', f'Program {number % 3}', '-i', 'mail-unread',
                f'Message {number}', 'Lunch is at noon, bring the drawings. ' * 3)
        wait(.1)


def history():
    desktop.notifications.toggle()
    wait(.6)
    desktop.notifications.toggle()
    wait(.2)


def apps():
    for name in ('Editor', 'Files', 'Calculator'):
        desktop.open(name)
        wait(1.6)
        desktop.switcher.snapshot_session(lambda _windows: None)
        end(name)
        wait(.4)


def settings():
    desktop.settings.show(0)
    wait(1.5)
    for page in ('displays', 'sound', 'actions', 'about'):
        desktop.settings.show(page)
        wait(.5)
    desktop.settings.process.terminate()
    wait(.5)


def assistant():
    desktop.assistant.show()
    wait(1.8)
    command('pkill', '-f', 'LumenAssistant.app/LumenAssistant')
    wait(.5)


def clipboard():
    for number in range(4):
        command('wl-copy', text=f'Copied line {number}\n'.encode() * 40)
        wait(.1)
    desktop.clipboard.show()
    wait(.6)
    key('-k', 'Escape')
    wait(.3)


def look():
    desktop.toggle_scheme()
    wait(1)
    desktop.toggle_scheme()
    wait(1)


def sound():
    for level in ('40%', '55%', '70%'):
        command('pactl', 'set-sink-volume', '@DEFAULT_SINK@', level)
        wait(.15)


def weigh(module):
    """Note what private memory each part of the shell takes while it is made."""
    def weighed(name, make):
        def made(*args, **kwargs):
            before, began = rollup('self')['Private_Dirty'], time.monotonic()
            try:
                return make(*args, **kwargs)
            finally:
                parts[name] = dict(kib=rollup('self')['Private_Dirty'] - before, ms=round((time.monotonic() - began) * 1000))
        return made
    for name, value in list(vars(module).items()):
        if isinstance(value, type) and value.__module__ not in ('builtins', 'pathlib') and not name.startswith('_') \
                and name not in ('PaletteWindow', 'MonitorView', 'Desktop', 'Path', 'ThreadPoolExecutor') \
                and Path(getattr(sys.modules.get(value.__module__), '__file__', '') or '/').parent == Path('/tmp/desktop'):
            setattr(module, name, weighed(name, value))


ACTIONS = (launcher, panels, notices, history, apps, settings, assistant, clipboard, look, sound)
if os.environ.get('LUMEN_PROFILE_ACTIONS'):
    ACTIONS = tuple(globals()[name] for name in os.environ['LUMEN_PROFILE_ACTIONS'].split(','))

name_everything()
at_start = memory()
import shell
imported = memory()
parts = {}
weigh(shell)
if 'rest' in sys.modules:   # What keeps the shell from resting. An older one never does.
    import rest as resting
    stir = resting.stir

    def named_stir():
        code = sys._getframe(1).f_code
        stirred[f'{Path(code.co_filename).stem}.{code.co_qualname}:{sys._getframe(2).f_code.co_name}'] += 1
        stir()
    resting.stir = named_stir
seat = socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM)
seat.bind(str(Path(os.environ['LUMEN_RUN']) / 'seat-control'))
desktop = shell.Desktop()
constructed = memory()
phases, growth, cycles, failures = [], Counter(), [], Counter()
report = dict(python=sys.version.split()[0], seconds=SECONDS, cycles=CYCLES, programs=len(shell.PROGRAMS),
              start=at_start, imported=imported, constructed=constructed, parts=parts)
helpers = []
try:
    wait(10)
    rest('quiet')
    report['session'] = session()
    report['services'] = [name for name, door in getattr(desktop, 'doors', {}).items() if door.service]

    if not CYCLES:
        raise SystemExit

    # A computer that is used: other programs exist, and some start and end all day.
    helpers.append(subprocess.Popen(['bash', '-c', 'for i in {1..300}; do sleep infinity & done; wait # churn']))
    helpers.append(subprocess.Popen(['bash', '-c', 'while :; do /bin/true; read -rt .5 <> <(:); done # churn']))
    wait(3)
    rest('programs starting')
    recorder = subprocess.Popen(['parecord', '--device=mic', '/dev/null'], stderr=subprocess.DEVNULL)
    wait(2)
    rest('microphone in use')
    recorder.terminate()
    recorder.wait()
    wait(8)

    stalls = Stalls(idle_add)
    stalls.start()
    for turn in range(CYCLES):
        for action in ACTIONS:
            stalls.action = f'{"first" if not turn else "later"} {action.__name__}'
            before = rollup('self')['Private_Dirty']
            try:
                action()
            except Exception as error:
                failures[f'{action.__name__}: {error!r}'[:300]] += 1
            growth[f'{"first" if not turn else "later"} {action.__name__}'] += rollup('self')['Private_Dirty'] - before
        cycles.append(dict(private_kib=rollup('self')['Private_Dirty'], renderer_kib=rollup(desktop.layers.process.pid).get('Private_Dirty'),
                           threads=threading.active_count(), blocks=sys.getallocatedblocks()))
        print('cycle', turn, cycles[-1], flush=True)
    stalls.done = True
    report['stalls'] = stalls.report()
    for helper in helpers:
        helper.terminate()
    command('pkill', '-f', 'sleep infinity')
    wait(10)
    rest('quiet after use')
    report['session_after'] = session()

    gc.collect()
    report['after_gc'] = memory()
    report['widgets'] = dict(Counter(type(thing).__name__ for thing in gc.get_objects()
                                     if isinstance(thing, Gtk.Widget)).most_common(20))
    ctypes.CDLL(None).malloc_trim(0)
    report['after_trim'] = memory()
finally:
    report.update(phases=phases, growth_kib=dict(growth), cycle=cycles, failures=dict(failures), commands=dict(started.most_common(40)))
    (OUT / 'session.json').write_text(json.dumps(report, indent=1) + '\n')
    desktop.layers.stop()
    seat.close()
    os._exit(0)
