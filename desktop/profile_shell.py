# SPDX-License-Identifier: GPL-2.0-or-later
"""Workload for desktop/profile-shell. All instrumentation stays outside the login."""
import json
import os
from pathlib import Path
import resource
import socket
import subprocess
import sys
import time

if __name__ != '__main__' or os.environ.get('WLR_BACKENDS') != 'headless' or not Path('/run/.containerenv').exists():
    raise SystemExit('Run bash desktop/profile-shell in the checkout')

import shell
from gi.repository import GLib

pactl_calls = 0


def count_launches(event, args):
    global pactl_calls
    if event == 'subprocess.Popen' and args[0] == 'pactl':
        pactl_calls += 1


def wait(ms):
    loop = GLib.MainLoop()
    GLib.timeout_add(ms, loop.quit)
    loop.run()


def memory(pid):
    lines = Path(f'/proc/{pid}/smaps_rollup').read_text().splitlines()
    fields = {line.split(':')[0]: int(line.split()[1]) for line in lines if line.startswith(('Pss:', 'Pss_Anon:'))}
    return fields['Pss'], fields['Pss_Anon']


def snapshot():
    assert desktop.layers is layers and layers.process is renderer and renderer.poll() is None
    assert layers.sizes and desktop.settings.data['source']['selected']['id'] == 'mic'
    stat = Path(f'/proc/{renderer.pid}/stat').read_text().rsplit(')', 1)[1].split()
    children = resource.getrusage(resource.RUSAGE_CHILDREN)
    service_pss, service_anon = memory('self')
    renderer_pss, renderer_anon = memory(renderer.pid)
    return dict(seconds=time.monotonic(), python_ms=time.process_time() * 1000,
                appkit_ms=(int(stat[11]) + int(stat[12])) * 1000 / os.sysconf('SC_CLK_TCK'),
                reaped_ms=(children.ru_utime + children.ru_stime) * 1000, pactl=pactl_calls,
                python_pss_kib=service_pss, appkit_pss_kib=renderer_pss,
                python_anon_kib=service_anon, appkit_anon_kib=renderer_anon)


def interval(before, after):
    return {key: round(after[key] - before[key], 2) for key in after}


def cycle():
    desktop.launcher.toggle()
    wait(300)
    assert layers.launcher.search is not None
    desktop.launcher.toggle()
    wait(300)
    assert layers.launcher.search is None


# A private receiver for the initial appearance request normally sent to the seat.
seat = socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM)
seat.bind(str(Path(os.environ['LUMEN_RUN']) / 'seat-control'))
sys.addaudithook(count_launches)
desktop = shell.Desktop()
layers = desktop.layers
renderer = layers.process
try:
    wait(5000)
    start = snapshot()
    wait(30000)
    idle = snapshot()
    subprocess.run(['grim', '/out/idle.png'], check=True)
    for _ in range(5):
        cycle()
    wait(1000)
    warm = snapshot()
    for _ in range(20):
        cycle()
    wait(1000)
    end = snapshot()
    report = dict(python=sys.version.split()[0], bytecode=os.environ['LUMEN_PROFILE_BYTECODE'],
                  programs=len(shell.PROGRAMS), idle=interval(start, idle),
                  python_pss_kib=idle['python_pss_kib'], appkit_pss_kib=idle['appkit_pss_kib'],
                  python_anon_kib=idle['python_anon_kib'], appkit_anon_kib=idle['appkit_anon_kib'],
                  warm_pss_kib=warm['python_pss_kib'] + warm['appkit_pss_kib'],
                  launcher_20_cycles=interval(warm, end))
    Path('/out/result.json').write_text(json.dumps(report, indent=2) + '\n')
finally:
    layers.stop()
    seat.close()
