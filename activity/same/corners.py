"""A hand-written recording of the hard cases, for activity/same-test. Numbers of processes are high so
that none is the program's own."""

SESSION = '0::/user.slice/user-1000.slice/user@1000.service/app.slice/'
SYSTEM = '0::/system.slice/'
# Seconds since the reading before: a quarter, the usual two and five minutes.
GAPS = (0, .25, 2, 2, 300, 2, .25, 2, 2, 2, .25, 2, 2, 2, 2, 2)
# Ticks the whole computer of four processors spent since the reading before. In the fourth none.
SPENT = (0, 100, 800, 0, 120000, 800, 100, 800, 800, 800, 100, 800, 800, 800, 800, 800)


def facts(index):
    clock = 1000 + sum(GAPS[:index + 1])
    return (f'clock {clock}\nwall {1_700_000_000 + clock}\ntick 100\npage 4096\n'
            'user 0 root\nuser 1000 lumen\nuser 1001 guest\n')


def system(index):
    total = 4000 + sum(SPENT[:index + 1])
    user, kernel, wait = total * 3 // 10, total // 10, total // 20
    rest = total - user - kernel - wait
    cores = ''.join(f'cpu{i} {user // 4 + index * i} 0 {kernel // 4} {rest // 4} {wait // 4} 0 0 0 0 0\n'
                    for i in range(4))
    used = 3_000_000 + 250_000 * index
    return dict(
        stat=f'cpu {user} 0 {kernel} {rest} {wait} 0 0 0 0 0\n{cores}ctxt 1\nbtime 1700000000\n',
        meminfo=(f'MemTotal: 16000000 kB\nMemFree: {9_000_000 - used // 4} kB\nMemAvailable: {16_000_000 - used} kB\n'
                 f'Buffers: 120000 kB\nCached: 2400000 kB\nSReclaimable: 300000 kB\nShmem: 90000 kB\n'
                 f'SwapTotal: 8000000 kB\nSwapFree: {8_000_000 - 90_000 * index} kB\n'),
        loadavg=f'{index / 3:.2f} {index / 5:.2f} 0.07 2/400 {200100 + index}\n',
        uptime=f'{86000 + sum(GAPS[:index + 1]):.2f} 1000.00\n',
        cpuinfo='processor\t: 0\nmodel name\t: Made-up Processor 9000 @ 3.00GHz\n')


def proc(name, ppid=1, uid=1000, start=500, state='S', ticks=0, threads=1, nice=0, rss=2000, vsize=40_000_000,
         cmdline=None, cgroup=None, swap=0, wakes=10, io=(0, 0), links=None, files=None, comm=None):
    comm = (comm or name)[:15]
    fields = [state, ppid, ppid, ppid, 0, -1, 0, 0, 0, 0, 0, ticks * 2 // 3, ticks - ticks * 2 // 3, 0, 0,
              20 + nice, nice, threads, 0, start, vsize, rss] + [0] * 30
    status = (f'Name:\t{comm}\nState:\t{state}\nUid:\t{uid}\t{uid}\t{uid}\t{uid}\nVmSwap:\t{swap} kB\n'
              f'voluntary_ctxt_switches:\t{wakes}\nnonvoluntary_ctxt_switches:\t{wakes // 7}\n')
    if cmdline is None:
        cmdline = f'/usr/bin/{name}\0--made-up\0'
    entry = dict(start=str(start), files=dict(
        stat='{} ({}) {}\n'.format(0, comm, ' '.join(map(str, fields))),
        # For a sampler that reads these: run time, waiting and turns on a processor, and pages of memory.
        schedstat=f'{ticks * 10_000_000} 0 {wakes + wakes // 7}\n', statm=f'{vsize // 4096} {rss} 0 0 0 0 0\n',
        status=status, cmdline=cmdline, comm=comm + '\n',
        cgroup=(cgroup or SESSION + f'app-lumen-{name.split()[0] if name.split() else "x"}-1.scope') + '\n',
        io=None if uid != 1000 else
        f'rchar: 1\nwchar: 1\nread_bytes: {io[0]}\nwrite_bytes: {io[1]}\ncancelled_write_bytes: 0\n'),
        links=dict(exe=f'/usr/bin/{comm}', cwd='/home/lumen'))
    entry['links'].update(links or {})
    entry['files'].update(files or {})
    return entry


def card(client, nanoseconds, kib=4096, driver='amdgpu'):
    return (f'pos:\t0\ndrm-driver:\t{driver}\ndrm-client-id:\t{client}\ndrm-engine-gfx:\t{nanoseconds} ns\n'
            f'drm-engine-capacity-gfx:\t2\ndrm-engine-dec:\t{nanoseconds // 4} ns\ndrm-memory-vram:\t{kib} KiB\n')


def processes(i):
    spent = sum(SPENT[1:i + 1])
    all = {
        1: proc('systemd', ppid=0, uid=0, start=1, cgroup='0::/init.scope', cmdline='/sbin/init\0'),
        2: proc('kthreadd', ppid=0, uid=0, start=2, cmdline='', cgroup='0::/', vsize=0, rss=0),
        200000: proc('kworker/0:1-eve', ppid=2, uid=0, start=3, state='I', cmdline='', cgroup='0::/', vsize=0,
                     rss=0, wakes=10 + 40 * i),
        # One processor's worth of the time, none of it, and a counter that goes backwards.
        200010: proc('one-core', start=100, state='R', ticks=spent // 4, threads=4, wakes=100 + 900 * i,
                     io=(4096 * spent, 1000 * i)),
        200011: proc('idle-one', start=101, ticks=7),
        200012: proc('backwards', start=102, ticks=max(0, 900 - 80 * i), wakes=max(0, 9000 - 700 * i),
                     io=(max(0, 10_000_000 - 900_000 * i), max(0, 5_000_000 - 400_000 * i)), swap=1234),
        # The graphics card: two files and a child with the same client, and a second client.
        200020: proc('painter', start=200, threads=8, rss=90_000, links={
            'fd/3': '/dev/dri/renderD128', 'fd/4': '/dev/dri/renderD128', 'fd/5': '/dev/dri/card1',
            'fd/6': '/tmp/a file'}, files={
            'fdinfo/3': card(7, 4_000_000 * spent), 'fdinfo/4': card(7, 4_000_000 * spent),
            'fdinfo/5': card(9, 1_000_000 * spent, 999, 'i915'), 'fdinfo/6': 'pos:\t0\n'}),
        200021: proc('painter-child', ppid=200020, start=201, links={'fd/3': '/dev/dri/renderD128'},
                     files={'fdinfo/3': card(7, 4_000_000 * spent)}),
        200022: proc('slower', start=202, links={'fd/9': '/dev/dri/renderD128'},
                     files={'fdinfo/9': card(11, max(0, 9_000_000_000 - 2_000_000_000 * i))}),
        # Names.
        200030: proc('we ird) (na) me', start=300, cmdline='we ird) (na) me\0-x (y)\0'),
        200031: proc('bad-bytes', start=301, cmdline='/opt/b\xff\xfe\xc3(\0caf\xc3\xa9\0\x01\ttab\0new\nline\0'),
        200032: proc('very-long', start=302, cmdline='/usr/bin/very-long\0' + 'argument ' * 11_000 + '\0'),
        200033: proc('chromium-browser-renderer', start=303, rss=50_000,
                     cmdline='/usr/lib/chromium/chromium-browser-renderer\0--type=renderer\0'),
        200034: proc('python3', start=304, comm='lumen-long-scri',
                     cmdline='/usr/bin/python3\0/usr/bin/lumen-long-script-name\0'),
        200035: proc('caf\xc3\xa9', start=305, cgroup=SESSION + 'app-flatpak-org.mozilla.firefox-991.scope'),
        200036: proc('firefox', start=306, ticks=spent // 16, cgroup=SESSION + 'app-flatpak-org.mozilla.firefox-991.scope'),
        # Services, priorities, states and a tree.
        200040: proc('pipewire', start=400, nice=-11, cgroup=SESSION + 'pipewire.service', wakes=100 * i * i),
        200041: proc('NetworkManager', uid=0, start=401, cgroup=SYSTEM + 'NetworkManager.service', ticks=3 * i),
        200042: proc('dbus-daemon', start=402, nice=19, cgroup=SESSION + 'dbus.service', state='D'),
        200043: proc('stopped', ppid=200042, start=403, state='T'),
        200044: proc('grandchild', ppid=200043, start=404, state='R', ticks=spent // 100),
        200045: proc('orphan', ppid=999999, start=405),
        200046: proc('zombie', ppid=200042, start=406, state='Z', cmdline='', vsize=0, rss=0),
        # Another account's: its io and open files cannot be read.
        200050: proc('guest-shell', uid=1001, start=600, ticks=spent // 50,
                     files={'fd': None, 'fdinfo': None}, links={}),
    }
    # Ends between two readings.
    if i < 3:
        all[200060] = proc('short-lived', start=700, ticks=50 * i)
    # A number used again, by another account's program that started later.
    if i < 4:
        all[200061] = proc('first-owner', start=701, ticks=4000 + 10 * i, wakes=5000, io=(9_000_000, 9_000_000))
    else:
        all[200061] = proc('second-owner', uid=1001, start=88000, ticks=i, wakes=3)
    # The same, but the new one is the same program of the same account with lower counts. Its clock, which
    # readings() gives it, says what the old one's did.
    all[200064] = proc('twin', start=702 if i < 6 else 90000, ticks=300 if i < 6 else 2, wakes=700 if i < 6 else 4,
                       io=(70_000, 70_000) if i < 6 else (4096 * (i - 5), 0), rss=3000 if i < 6 else 50,
                       cmdline=f'/usr/bin/twin\0--turn={i >= 6}\0')
    # Wakes and works without a whole tick of processor time, and gives its account away.
    all[200070] = proc('no-ticks', uid=1000 if i < 5 else 1001, start=950, ticks=9, wakes=20 + (3 * i if i % 3 else 0),
                       io=(4096 * (i // 2), 100 * i) if i < 5 else (0, 0))
    # What others do to a process that sleeps: swap it out and in, move it to another unit, change its
    # priority, take its memory, end its parent and wake it.
    all[200071] = proc('swapped-out', start=951, swap=300 * i * i if i != 9 else 0)
    all[200072] = proc('moved', start=952, cgroup=SESSION + ('pipewire.service' if i < 4 else 'backup-sync.service'))
    all[200073] = proc('sleeper', ppid=200072 if i < 7 else 1, start=953, nice=0 if i < 3 else 5,
                       state='D' if i % 4 == 3 else 'R' if i % 4 == 2 else 'S', rss=5000 - 90 * i,
                       threads=2, vsize=40_000_000)
    # Becomes another program, and opens a graphics card later.
    all[200074] = proc('launcher' if i < 5 else 'game', start=954, ticks=2 * i, links={} if i < 7 else {
        'fd/7': '/dev/dri/renderD128'}, files={} if i < 7 else {'fdinfo/7': card(21, 700_000_000 * (i - 6))})
    # Appears and is gone before its other files can be read.
    if i in (2, 3, 6):
        ghost = proc('ghost', start=800 + i)
        ghost['files'] = dict(stat=ghost['files']['stat'])
        ghost['links'] = {}
        all[200062] = ghost
    # A stat that is cut short.
    cut = proc('cut-short', start=900, ticks=10 * i)
    if i in (2, 5):
        cut['files']['stat'] = cut['files']['stat'][:40]
    all[200063] = cut
    for pid, entry in all.items():
        if 'stat' in entry['files'] and entry['files']['stat'].startswith('0 '):
            entry['files']['stat'] = f'{pid} ' + entry['files']['stat'][2:]
    return {str(pid): entry for pid, entry in all.items()}


def did(entry):
    """What of a process only its own running can change. Others may swap it out, wake it or stop it."""
    files = dict(entry['files'])
    files['status'] = '\n'.join(line for line in files.get('status', '').split('\n')
                                if not line.startswith(('VmSwap', 'State')))
    return [files.get(name) for name in ('status', 'io', 'cmdline', 'comm', 'schedstat')], entry['links']


def readings():
    """The readings, with the clock of each process: it moves on exactly when the process did something."""
    played, before = [], {}
    for i in range(len(GAPS)):
        now = processes(i)
        for pid, entry in now.items():
            old = before.get(pid)
            clock = 5000 if not old or old['start'] != entry['start'] else (
                int(old['files']['clock']) + (did(old) != did(entry)) * 1700)
            entry['files']['clock'] = f'{clock}\n'
        played.append(dict(facts=facts(i), system=system(i), processes=now))
        before = now
    return played
