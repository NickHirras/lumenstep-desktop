#!/usr/bin/python3
"""Record what Activity Monitor reads of activity/bench-procs' made-up processes, for activity/same-test.

    record.py BENCH_PID READINGS SECONDS_APART OUTPUT

One line of JSON to a reading. Only bench-procs and its children are read, and only in a disposable
container. See README.md beside this for the format and for what is added to what /proc says.
"""
import json
import os
import pwd
import sys
import time

SYSTEM = ('stat', 'meminfo', 'loadavg', 'uptime', 'cpuinfo')
FILES = ('stat', 'status', 'io', 'cmdline', 'cgroup', 'comm', 'schedstat', 'statm')
SESSION = '0::/user.slice/user-1000.slice/user@1000.service/app.slice/'


def read(path):
    try:
        with open(path, 'rb') as file:
            return file.read().decode('latin-1')
    except OSError:
        return None


def link(path):
    try:
        return os.fsencode(os.readlink(path)).decode('latin-1')
    except OSError:
        return None


def ran(pid):
    """How long all threads of a process have run, in nanoseconds. The sampler asks the kernel for it by number."""
    try:
        return f'{time.clock_gettime_ns((~pid << 3) | 2)}\n'
    except OSError:
        return None


def process(pid):
    root = f'/proc/{pid}'
    # First, as the sampler does: what the process does from here on moves it.
    clock = ran(pid)
    files = {name: read(f'{root}/{name}') for name in FILES}
    files['clock'] = clock
    links = {name: link(f'{root}/{name}') for name in ('exe', 'cwd')}
    try:
        numbers = os.listdir(f'{root}/fd')
    except OSError:
        numbers = []
    for number in numbers:
        target = link(f'{root}/fd/{number}')
        info = read(f'{root}/fdinfo/{number}')
        if target is not None and info is not None:
            links[f'fd/{number}'] = target
            files[f'fdinfo/{number}'] = info
    if files['stat'] is None:
        return None
    fields = files['stat'].rsplit(')', 1)[1].split()
    if fields[0] == 'Z':
        return None
    return dict(start=fields[19], ppid=int(fields[1]),
                files={k: v for k, v in files.items() if v is not None},
                links={k: v for k, v in links.items() if v is not None})


def decorate(pid, entry, elapsed):
    """Give the made-up processes what a container's own do not have: units, a graphics card, writes, swap."""
    files, links = entry['files'], entry['links']
    kind, _, number = files.get('comm', '').strip().partition('-')
    number = int(number) if number.isdigit() else 0
    if kind == 'app':
        files['cgroup'] = f'{SESSION}app-lumen-{"Browser" if number % 40 else "org.example.Editor"}-{pid}.scope\n'
        # Two apps in three draw, and every other pair of them shares the card's client.
        if number % 60:
            links['fd/200'] = '/dev/dri/renderD128'
            files['fdinfo/200'] = (f'drm-driver:\tamdgpu\ndrm-client-id:\t{number // 40}\n'
                                   f'drm-engine-gfx:\t{int(elapsed * 1e7 * (1 + number % 7))} ns\n'
                                   f'drm-memory-vram:\t{10240 + number} KiB\n')
    elif kind == 'writer':
        files['cgroup'] = f'{SESSION}backup-sync.service\n'
        lines = files.get('io', '').splitlines()
        files['io'] = ''.join((f'write_bytes: {int(elapsed * (4096 + 97 * number))}' if line.startswith('write_bytes:')
                               else line) + '\n' for line in lines)
        # It writes more than its real clock tells.
        files['clock'] = f'{int(files.get("clock") or 0) + int(elapsed * 1e9)}\n'
    elif kind == 'waker':
        files['cgroup'] = f'{SESSION}pipewire.service\n'
    if number % 40 == 5:
        files['status'] = files.get('status', '').replace('VmSwap:\t       0 kB', f'VmSwap:\t    {number} kB')


def main():
    parent, count, apart, output = int(sys.argv[1]), int(sys.argv[2]), float(sys.argv[3]), sys.argv[4]
    users = ''.join(f'user {u.pw_uid} {u.pw_name}\n' for u in pwd.getpwall())
    begun = time.monotonic()
    with open(output, 'w') as out:
        for index in range(count):
            wait = begun + index * apart - time.monotonic()
            if wait > 0:
                time.sleep(wait)
            clock = time.monotonic()
            facts = (f'clock {clock:.6f}\nwall {time.time():.6f}\ntick {os.sysconf("SC_CLK_TCK")}\n'
                     f'page {os.sysconf("SC_PAGE_SIZE")}\n{users}')
            processes = {}
            for name in os.listdir('/proc'):
                if not name.isdigit():
                    continue
                entry = process(int(name))
                if entry and (int(name) == parent or entry['ppid'] == parent):
                    decorate(int(name), entry, clock - begun)
                    processes[name] = entry
            system = {name: read(f'/proc/{name}') for name in SYSTEM}
            out.write(json.dumps(dict(facts=facts, system=system, processes=processes)) + '\n')
    print(f'recorded {count} readings, {len(processes)} processes in the last')


if __name__ == '__main__':
    main()
