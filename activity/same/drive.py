#!/usr/bin/python3
"""Play each recording to the live and the frozen sampler and fail where their figures differ, but for the
approved changes of wording in wording.py.

    drive.py LIVE REFERENCE SHIM RECORDING... (a .jsonl file, or "corners")

Both programs read the same tree, which changes only between readings, and the same made-up computer of
activity/fixtures.sh, whose figures change here too.
"""
import difflib
import json
import math
import os
import shutil
import re
import resource
import subprocess
import sys
from collections import defaultdict, deque
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
import corners  # noqa: E402
from player import Player, put  # noqa: E402
from wording import RULES, Wording  # noqa: E402

SYS, PROC = '/tmp/sim-sys', '/tmp/sim-proc'


def computer(i):
    """The made-up computer at reading i: traffic, heat, fans, the graphics cards, the battery and pressure."""
    wave = int(1000 * abs(math.sin(i * .4)))
    values = {
        f'{PROC}/diskstats': f'259 0 nvme0n1 {1000 + i * 10} 0 {20000 + i * 9000 + wave * 3} {100 + i * 5} '
                             f'{500 + i * 5} 0 {10000 + i * 3500 + wave} {80 + i * 4} 0 {200 + i * 45} 180\n',
        f'{PROC}/net/dev': 'Inter-| Receive | Transmit\n face |bytes packets errs drop fifo frame compressed multicast|'
                           'bytes packets errs drop fifo colls carrier compressed\n'
                           f' wlan0: {5242880 + i * 700000 + wave * 90} 4000 0 0 0 0 0 0 '
                           f'{1048576 + i * 200000 + wave * 30} 1200 0 0 0 0 0 0\n',
        f'{SYS}/class/hwmon/hwmon0/temp1_input': f'{64000 + wave * 33}\n',
        f'{SYS}/class/hwmon/hwmon1/temp1_input': f'{49500 + i * 700}\n',
        f'{SYS}/class/hwmon/hwmon4/fan1_input': f'{0 if i % 7 == 3 else 3320 + i * 11}\n',
        f'{SYS}/class/hwmon/hwmon4/pwm1': f'{(168 + i * 3) % 256}\n',
        '/tmp/drm/card0/device/gpu_busy_percent': f'{(61 + i * 7) % 101}\n',
        '/tmp/drm/card0/device/mem_info_vram_used': f'{1073741824 + i * 9_000_000}\n',
        '/tmp/drm/card1/device/gpu_busy_percent': f'{(42 + i * 3) % 101}\n',
        '/tmp/drm/card0/device/power/runtime_status': 'suspended\n' if i % 9 in (7, 8) else 'active\n',
        f'{SYS}/class/power_supply/AC/online': '0\n' if i % 8 >= 3 else '1\n',
        f'{SYS}/class/power_supply/BAT0/status': 'Discharging\n' if i % 8 >= 3 else '\n' if i % 16 == 1
                                                 else 'Charging\n',
        f'{SYS}/class/power_supply/BAT0/capacity': f'{max(3, 74 - i * 3)}\n',
        f'{SYS}/class/power_supply/BAT0/power_now': f'{14_500_000 + i * 130_000}\n',
        f'{SYS}/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq': f'{4420000 - i * 9000}\n',
        f'{SYS}/devices/system/cpu/cpu0/thermal_throttle/core_throttle_count': f'{i // 4}\n',
        f'{PROC}/pressure/cpu': f'some avg10={wave / 90:.2f} avg60={wave / 200:.2f} avg300=0.90 total=1200\n',
        f'{PROC}/pressure/memory': f'some avg10={i % 30}.20 avg60=2.10 avg300=1.40 total=2200\n'
                                   f'full avg10={i % 3}.40 avg60=0.20 avg300=0.10 total=300\n',
    }
    return values


def names(i):
    """What a sensor is called and its limits, which the sampler may show up to 30 readings late. The new ones
    keep the order of the lists and change no alert while the two may differ."""
    return {
        f'{SYS}/class/hwmon/hwmon1/temp1_label': 'Composite\n' if i < 5 else 'Made-up drive\n',
        f'{SYS}/class/hwmon/hwmon1/temp1_crit': '80000\n' if i < 7 else '82000\n',
        f'{SYS}/class/hwmon/hwmon2/temp1_max': '75000\n' if i < 4 else '77000\n',
        f'{SYS}/class/hwmon/hwmon4/fan2_label': 'Left fan\n' if i < 6 else 'Rear fan\n',
    }


def size(count):
    """Bytes as the monitor writes them (formatBytes in ProcSampler.m)."""
    for unit, name, digits in ((1 << 30, 'GiB', 2), (1 << 20, 'MiB', 1), (1 << 10, 'KiB', 0)):
        if count >= unit:
            return f'{count / unit:.{digits}f} {name}'
    return f'{count} B'


class Allowed:
    """The two figures that may be older than the reading, and nothing else.

    A process's swap may be the reference's for that process from any of the previous 8 readings. A sensor's name
    or limit may be the reference's for that sensor from any of the previous 30. Where the live sampler shows such
    a value, it is put into the reference's lines, wherever they say it. Then all lines must be the same.
    """
    SWAPS, NAMES = 8, 30
    PANE = re.compile(r'process (\d+) pane Swap: (.*)')

    def __init__(self):
        self.swaps = defaultdict(lambda: deque(maxlen=self.SWAPS + 1))
        self.sensors = defaultdict(lambda: deque(maxlen=self.NAMES + 1))
        self.used = dict(swap=0, sensor=0)

    @staticmethod
    def report(lines):
        for at, line in enumerate(lines):
            if line.startswith('json report: '):
                return at, json.loads(line[13:].replace('\\n', '\n'), strict=False)
        return None, None

    def note(self, one, report):
        """What the reference read now: swap from the recording, as its lines round it, and names from its report."""
        for pid in [pid for pid in self.swaps if pid not in one['processes']]:
            del self.swaps[pid]
        for pid, entry in one['processes'].items():
            found = re.search(r'\nVmSwap:\s*(\d+)', entry['files'].get('status') or '')
            if self.swaps[pid] and self.swaps[pid][-1][0] != entry['start']:
                self.swaps[pid].clear()
            self.swaps[pid].append((entry['start'], int(found[1]) * 1024 if found else 0))
        for sensor in report['temperatures'] + report['fans']:
            self.sensors[sensor['id']].append(sensor)

    def apply(self, one, figures, expected):
        at, mine = self.report(figures)
        there, theirs = self.report(expected)
        if mine is None or theirs is None:
            return expected
        self.note(one, theirs)
        expected = list(expected)
        shown = dict(found.groups() for found in map(self.PANE.fullmatch, figures) if found)
        bytes_now = {str(p['pid']): p['swapBytes'] for p in mine['processes']}
        chosen = {}
        for index, line in enumerate(expected):
            found = self.PANE.fullmatch(line)
            if not found:
                continue
            pid, text = found.groups()
            values = [value for _, value in self.swaps[pid]]
            fits = [v for v in reversed(values) if size(v) == shown.get(pid) and bytes_now.get(pid, v) == v]
            chosen[pid] = fits[0] if fits else values[-1]
            if text != shown.get(pid) and fits:
                expected[index] = f'process {pid} pane Swap: {size(fits[0])}'
                self.used['swap'] += 1
        # A group's is the sum of its processes'.
        members = {}
        for line in expected:
            found = re.fullmatch(r'(\w+ row \d+) members: (.*)', line)
            if found:
                members[found[1]] = found[2].split()
        for index, line in enumerate(expected):
            found = re.fullmatch(r'(\w+ row \d+) pane Swap: .*', line)
            if found and all(pid in chosen for pid in members.get(found[1], [''])):
                expected[index] = f'{found[1]} pane Swap: {size(sum(chosen[pid] for pid in members[found[1]]))}'

        text = expected[there]
        for process in theirs['processes']:
            pid = str(process['pid'])
            now, was = chosen.get(pid, process['swapBytes']), process['swapBytes']
            if now != was:
                text = re.sub(rf'("pid": {pid}, .*?"swapBytes": ){was}\b', rf'\g<1>{now}', text, count=1)
        live = {sensor['id']: sensor for sensor in mine['temperatures'] + mine['fans']}
        called = {}
        for sensor in theirs['temperatures'] + theirs['fans']:
            other = live.get(sensor['id'], sensor)
            for name in ('label', 'maxCelsius', 'critCelsius'):
                now, was = other.get(name), sensor.get(name)
                if now == was or all(old.get(name) != now for old in self.sensors[sensor['id']]):
                    continue
                self.used['sensor'] += 1
                if name == 'label':
                    called[was] = now
                else:
                    text = re.sub(rf'("id": {re.escape(json.dumps(sensor["id"]))}, .*?"{name}": )[^,]*',
                                  rf'\g<1>{"null" if now is None else format(now, ".2f")}', text, count=1)
        expected[there] = text
        for was, now in called.items():
            expected = [line.replace(was, now) for line in expected]
        return expected


def reading(program):
    lines = []
    for line in program.stdout:
        if line == b'=== end\n':
            return lines
        lines.append(line.decode('utf-8', 'replace').rstrip('\n'))
    raise SystemExit(f'{program.args[0]} stopped during a reading, status {program.wait()}')


def play(name, readings, live, reference, shim, wording, files=None, crowd=None, stop=None):
    """`files` is how many files the live program may have open, soft and hard, and `crowd` the reading at
    which it finds all but one of them taken. Before the reading `stop` it closes all it kept, which changes no
    figure. (It then looks at every open file again, so it may find a graphics card's before the reference does,
    which looks every eighth reading. No recording opens one just before.)"""
    root = f'/tmp/same/{name}{f"-{files}-files" if files else ""}'
    shutil.rmtree(root, ignore_errors=True)
    player = Player(root)
    watched = Path(f'/tmp/same-{name}.stderr')
    environment = dict(os.environ, LUMEN_ACTIVITY_PROCESS_ROOT=root)
    extra = {key: str(at) for key, at in (('SAME_CROWD', crowd), ('SAME_STOP', stop)) if at}

    def few():
        if files:
            resource.setrlimit(resource.RLIMIT_NOFILE, (files, files))

    allowed = Allowed()
    with watched.open('wb') as errors:
        programs = [
            subprocess.Popen([live], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=errors,
                             preexec_fn=few,
                             env=dict(environment, LD_PRELOAD=shim, LA_BENCH_WATCH_PROC='1', **extra)),
            subprocess.Popen([reference], stdin=subprocess.PIPE, stdout=subprocess.PIPE, env=environment)]
        compared = 0
        for index, one in enumerate(readings):
            player.apply(one)
            for path, text in {**computer(index), **names(index)}.items():
                put(path, text)
            for program in programs:
                program.stdin.write(b'read\n')
                program.stdin.flush()
            try:
                figures, expected = map(reading, programs)
            except SystemExit:
                print(watched.read_text(errors='replace')[-3000:])
                raise
            expected = wording.apply(allowed.apply(one, figures, wording.read(expected)))
            if figures != expected:
                for which, lines in (('live', figures), ('reference', expected)):
                    Path(f'out/{name}-{which}.txt').write_text('\n'.join(lines) + '\n')
                print(f'FAIL: {name}, reading {index + 1}: the live sampler shows other figures than the reference')
                difference = difflib.unified_diff(expected, figures, 'reference', 'live', n=0, lineterm='')
                for _, line in zip(range(30), difference):
                    print(line[:300])
                raise SystemExit(1)
            listed = sum(line.startswith('process ') and ' identity: ' in line for line in figures)
            if not figures or not figures[0].endswith('available 1') or listed < len(one['processes']) * .9:
                raise SystemExit(f'FAIL: {name}, reading {index + 1}: {listed} of {len(one["processes"])} processes '
                                 'were read. The two agree about too little to mean anything.')
            compared += len(figures)
        for program in programs:
            program.stdin.close()
            if program.wait():
                raise SystemExit(f'FAIL: {program.args[0]} ended with status {program.returncode}')
    real = [line for line in watched.read_text(errors='replace').splitlines() if line.startswith('real /proc:')]
    if real:
        raise SystemExit(f'FAIL: {name}: the sampler read the real /proc {len(real)} times, first {real[0]}')
    print(f'{name}{f", {files} files" if files else ""}: {len(readings)} readings, {compared} figures the same, '
          f'nothing read from the real /proc. {allowed.used["swap"]} times a swap and {allowed.used["sensor"]} times '
          'a sensor\'s name or limit was that of an earlier reading')


PARTS = dict(processes=1, activity=2, commands=4, temperatures=8, power=16, disk=32, network=64, pressure=128,
             graphics=256)
# What a reading may be asked for: the lists alone, the Services list, an overview, the charts, one part at a time.
SETS = [[0], [1], [3], [5], [7], [1 | 8 | 16 | 32], [8 | 16 | 32 | 64 | 128 | 256], [8], [16], [256], [3 | 16],
        [127], [505],       # what the window asks for on Overview and on Resources. Processes is 7, Services 5
        # By turns. A part that comes back has no rate and a gap in its chart, so only what is always asked for
        # is compared.
        [511, 1], [5, 7, 511, 1 | 64]]


def parts(name, readings, live):
    """Each set of needs in a program of its own beside a full reading. What is asked for must be the same to the
    last digit, and what is left out must read as unavailable."""
    root = f'/tmp/same/{name}-parts'
    shutil.rmtree(root, ignore_errors=True)
    player = Player(root)
    environment = dict(os.environ, LUMEN_ACTIVITY_PROCESS_ROOT=root)

    def start(needs):
        return subprocess.Popen([live, *map(str, needs)], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                stderr=subprocess.DEVNULL, env=environment)
    full, others = start([511]), [(needs, start(needs)) for needs in SETS]
    compared = 0
    for index, one in enumerate(readings):
        player.apply(one)
        for path, text in {**computer(index), **names(index)}.items():
            put(path, text)
        for program in [full] + [program for _, program in others]:
            program.stdin.write(b'read\n')
            program.stdin.flush()
        whole = reading(full)
        for needs, program in others:
            always = needs[0]
            for each in needs:
                always &= each
            asked = ('system ', *(part for part, bit in PARTS.items() if always & bit))
            figures = reading(program)
            wrong = [line for line in figures if line.startswith('shown although')]
            figures = [line for line in figures if line.startswith(asked)]
            expected = [line for line in whole if line.startswith(asked)]
            if wrong or figures != expected or any(not any(line.startswith(part) for line in expected) for part in asked):
                print(f'FAIL: {name}, reading {index + 1}, needs {needs}: not what a full reading shows')
                for _, line in zip(range(20), wrong + list(
                        difflib.unified_diff(expected, figures, 'full', 'asked', n=0, lineterm=''))):
                    print(line[:300])
                raise SystemExit(1)
            compared += len(figures)
    for program in [full] + [program for _, program in others]:
        program.stdin.close()
        if program.wait():
            raise SystemExit(f'FAIL: a program with needs {program.args[1:]} ended with status {program.returncode}')
    print(f'{name}, in parts: {len(SETS)} sets of needs, {len(readings)} readings, {compared} lines the same as a '
          'full reading\'s')


def main():
    live, reference, shim = sys.argv[1:4]
    wording = Wording()
    for name in sys.argv[4:]:
        if name == 'corners':
            recorded = corners.readings()
        else:
            with open(name) as file:
                recorded = [json.loads(line) for line in file]
        name = Path(name).stem
        play(name, recorded, live, reference, shim, wording)
        # Few files, and then hardly one that is free.
        play(name, recorded[:16], live, reference, shim, wording, files=256, crowd=5, stop=7)
        parts(name, recorded[:16], live)
    print('approved changes of wording, times each applied: ' +
          ', '.join(f'{rule} {wording.used[rule]}' for rule in RULES))
    unused = [rule for rule in RULES if not wording.used[rule]]
    if unused:
        raise SystemExit(f'FAIL: nothing in the recordings tried: {", ".join(unused)}')


if __name__ == '__main__':
    main()
