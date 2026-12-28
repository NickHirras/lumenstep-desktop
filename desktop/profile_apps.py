# SPDX-License-Identifier: GPL-2.0-or-later
"""Workload for desktop/profile-apps: how long each app takes to open, and what it costs when nothing happens."""
import glob
import json
import os
from pathlib import Path
import subprocess
import threading
import time

if __name__ != '__main__' or os.environ.get('WLR_BACKENDS') != 'headless' or not Path('/run/.containerenv').exists():
    raise SystemExit('Run bash desktop/profile-apps in the checkout')

import numpy
import shell
from gi.repository import GLib

OUT = Path('/out')
MOST = {'front': 20, 'minimized': 12}           # wakeups a second at rest, from docs/hig/native-apps.md
ALIVE = {'Controls'}                            # the gallery shows its progress controls at work
WORKSPACE = (slice(37, 820), slice(0, 1440))     # between the panel and the Dock
LOOK = ['-GSBackend', 'libgnustep-wayland', '-GSTheme', '/work/build/Lumen.theme', '-GSSuppressAppIcon', 'YES',
        '-NSInterfaceStyleDefault', 'NSWindows95InterfaceStyle', '-NSMenuInterfaceStyle', 'NSWindows95InterfaceStyle']
EXTRA = {
    'Settings': None,
    'Clip': ['env', 'LUMEN_APP_ID=org.lumenstep.clip', '/opt/LumenClip.app/LumenClip', '/tmp/clip.mp4', *LOOK],
    'Virtual Machines': ['env', 'LUMEN_APP_ID=org.lumenstep.virtual-machines',
                         '/opt/LumenVirtualMachines.app/LumenVirtualMachines', *LOOK],
    'Restore LumenStep': ['bash', 'restore/start'],
    'Install LumenStep': ['bash', 'installer/start'],
    'Welcome': ['bash', 'welcome/start'],
}


def wait(seconds, ready=lambda: False):
    """Turn the shell's own loop, as the login does."""
    end, context = time.monotonic() + seconds, GLib.MainContext.default()
    while time.monotonic() < end and not ready():
        if not context.iteration(False):
            time.sleep(.002)


def frame():
    raw = subprocess.run(['grim', '-t', 'ppm', '-'], stdout=subprocess.PIPE, check=True).stdout
    head = raw.split(b'\n', 3)
    width, height = map(int, head[1].split())
    return numpy.frombuffer(head[3], numpy.uint8).reshape(height, width, 3)[WORKSPACE]


def family(pid):
    """An app and everything it started."""
    parents = {}
    for stat in glob.glob('/proc/[0-9]*/stat'):
        try:
            fields = Path(stat).read_text().rsplit(')', 1)[1].split()
        except OSError:
            continue
        parents.setdefault(int(fields[1]), []).append(int(stat.split('/')[2]))
    found, look = [], [pid]
    while look:
        one = look.pop()
        found.append(one)
        look += parents.get(one, [])
    return found


def usage(pid):
    """Wakeups, CPU milliseconds and memory in MiB, of the app and what it started."""
    wakes = cpu = pss = anon = 0
    for one in family(pid):
        for task in glob.glob(f'/proc/{one}/task/*'):
            try:
                status = Path(task, 'status').read_text()
                wakes += int(status.split('\nvoluntary_ctxt_switches:')[1].split()[0])
                cpu += int(Path(task, 'schedstat').read_text().split()[0]) / 1e6
            except OSError:
                pass
        try:
            for line in Path(f'/proc/{one}/smaps_rollup').read_text().splitlines():
                if line.startswith('Pss:'):
                    pss += int(line.split()[1]) / 1024
                elif line.startswith('Pss_Anon:'):
                    anon += int(line.split()[1]) / 1024
        except OSError:
            pass
    return dict(wakes=wakes, cpu=cpu, pss=pss, anon=anon)


def threads(pid):
    """Wakeups so far of each thread, to find the one that does not rest."""
    found = {}
    for one in family(pid):
        for task in glob.glob(f'/proc/{one}/task/*'):
            try:
                status = Path(task, 'status').read_text()
            except OSError:
                continue
            found[status.split('Name:\t')[1].split('\n')[0] + ' ' + task.split('/')[4]] = int(
                status.split('\nvoluntary_ctxt_switches:')[1].split()[0])
    return found


def windows():
    return {w['id']: w for w in desktop.switcher.live_windows if w.get('app_id')}


def forget_files():
    """Have the kernel read an app from the disk again, except what the running session uses."""
    for root in ('/opt', '/work/build', '/usr/lib', '/usr/local', '/usr/share/fonts', '/usr/share/icons', '/seed'):
        for folder, _dirs, names in os.walk(root):
            for name in names:
                try:
                    fd = os.open(os.path.join(folder, name), os.O_RDONLY | os.O_NOFOLLOW)
                    os.posix_fadvise(fd, 0, 0, os.POSIX_FADV_DONTNEED)
                    os.close(fd)
                except OSError:
                    pass


def start(name):
    if name == 'Settings':
        desktop.settings.show(0)
    elif EXTRA.get(name):
        shell.spawn_app(name, EXTRA[name], None, None)
    else:
        desktop.open(name)


def close(pid):
    for one in reversed(family(pid)):
        try:
            os.kill(one, 9)
        except OSError:
            pass
    wait(1.2)


def opened(name, picture=''):
    """Open an app and watch the screen. Return its process and what happened when."""
    known, before = set(windows()), frame()
    frames, going = [], [True]

    def watch():
        while going[0]:
            seen, now = time.monotonic(), frame()
            # Most frames show nothing new. Keep one copy of those.
            frames.append((seen, frames[-1][1] if frames and numpy.array_equal(now, frames[-1][1]) else now))
    watcher = threading.Thread(target=watch)
    begun = time.monotonic()
    start(name)
    watcher.start()
    fresh = lambda: [w for i, w in windows().items() if i not in known and w.get('pid')]
    wait(60, fresh)
    if not fresh():
        going[0] = False
        watcher.join()
        subprocess.run(['grim', str(OUT / f'{name}-missing.png')])
        log = shell.OUT / f'{name}.log'
        print(windows(), log.read_text(errors='replace')[-1500:] if log.is_file() else 'No log')
        return None, {}
    pid = fresh()[0]['pid']
    # Until two seconds have passed without a change that counts.
    settled = [time.monotonic(), frames[-1][1]]

    def still():
        last = frames[-1][1]
        if last is not settled[1] and changed(last, settled[1]) > .002:
            settled[:] = [time.monotonic(), last]
        return time.monotonic() - settled[0] > 2
    wait(12, still)
    going[0] = False
    watcher.join()
    cpu = usage(pid)['cpu']
    final = frames[-1][1]
    area = numpy.argwhere(different(final, before))
    if not len(area):
        return pid, {}
    (top, left), (bottom, right) = (numpy.percentile(area, side, axis=0).astype(int) for side in (1, 99))
    box = (slice(top, bottom + 1), slice(left, right + 1))
    shown = next((i for i, (_t, f) in enumerate(frames) if changed(f[box], before[box]) > .3), 0)
    done = len(frames) - 1
    while done and changed(frames[done - 1][1][box], final[box]) <= .004:
        done -= 1
    result = dict(first=round((frames[shown][0] - begun) * 1000), complete=round((frames[max(done, shown)][0] - begun) * 1000),
                  missing=round(changed(frames[shown][1][box], final[box]) * 100, 1), cpu=round(cpu),
                  step=round((frames[-1][0] - frames[0][0]) * 1000 / max(1, len(frames) - 1)))
    if picture:
        save(frames[shown][1], OUT / f'{name}-{picture}-first.png')
        save(final, OUT / f'{name}-{picture}-final.png')
    return pid, result


def different(one, other):
    return (numpy.abs(one.astype(numpy.int16) - other) > 14).any(axis=2)


def changed(one, other):
    return float(different(one, other).mean())


def save(image, path):
    height, width, _ = image.shape
    subprocess.run(['convert', 'ppm:-', str(path)], input=b'P6\n%d %d\n255\n' % (width, height) + image.tobytes(), check=True)


def idle(name, seconds):
    pid, _times = opened(name)
    if not pid:
        return {}
    wait(8)
    rows = {}
    for state in ('front', 'minimized'):
        if state == 'minimized':
            subprocess.run(['wlrctl', 'toplevel', 'minimize', 'state:active'], check=True)
            wait(3)
        before = threads(pid)
        begun, one = time.monotonic(), usage(pid)
        wait(seconds)
        two, spent = usage(pid), time.monotonic() - begun
        rows[state] = dict(wakes=round((two['wakes'] - one['wakes']) / spent, 1),
                           cpu=round((two['cpu'] - one['cpu']) / spent / 10, 2),
                           pss=round(two['pss'], 1), anon=round(two['anon'], 1),
                           threads={n: round((w - before.get(n, 0)) / spent, 1) for n, w in threads(pid).items()
                                    if w - before.get(n, 0) > spent})
    rows['processes'] = [Path(f'/proc/{p}/cmdline').read_bytes().replace(b'\0', b' ').decode()[:90] for p in family(pid)]
    close(pid)
    return rows


subprocess.run(['ffmpeg', '-v', 'error', '-f', 'lavfi', '-i', 'testsrc2=s=640x360:d=5', '/tmp/clip.mp4'])
desktop = shell.Desktop()
report = {}
try:
    wait(6)
    names = [n for n in os.environ['LUMEN_PROFILE_APPS'].split(',') if n]
    if names == ['all']:
        names = [*shell.PROGRAMS, *EXTRA]
    kind, count = os.environ['LUMEN_PROFILE_KIND'], int(os.environ['LUMEN_PROFILE_COUNT'])
    for name in names:
        try:
            if kind == 'idle':
                report[name] = idle(name, count)
            else:
                runs = []
                for turn in range(count + 1):
                    if turn == 0:
                        forget_files()
                    pid, times = opened(name, 'cold' if turn == 0 else 'warm' if turn == count else '')
                    if pid:
                        close(pid)
                    runs.append(times)
                report[name] = runs
        except Exception as error:
            report[name] = repr(error)
        print(name, json.dumps(report[name]), flush=True)
    if kind == 'idle':
        restless = [f'{name} {state}: {report[name][state]["wakes"]} wakeups a second, at most {most}'
                    for name in names if name not in ALIVE for state, most in MOST.items()
                    if isinstance(report[name], dict) and report[name] and report[name][state]['wakes'] > most]
        missing = [name for name in names if not isinstance(report[name], dict) or not report[name]]
        report['failed'] = restless + [f'{name} did not open' for name in missing]
        print('\n'.join(report['failed']) or 'Every app rests')
finally:
    (OUT / f"{os.environ['LUMEN_PROFILE_NAME']}.json").write_text(json.dumps(report, indent=1) + '\n')
    desktop.layers.stop()
