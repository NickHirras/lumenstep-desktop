# SPDX-License-Identifier: GPL-2.0-or-later
"""The part of `sturdy-test soak` that runs in the test's own session: the real window beside a made-up computer
that never rests, then beside a sensor that does not answer. It uses what activity/bench.py knows of a window."""
import os
import re
import statistics
import subprocess
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import bench  # noqa: E402

OUT = bench.OUT = Path('/work/out')
SECONDS = float(os.environ['STURDY_SOAK'])
SENSOR = Path('/tmp/sim-sys/class/hwmon/hwmon0/temp1_input')
TREE = {'LUMEN_ACTIVITY_PROCESS_ROOT': '/tmp/sturdy-proc'}
WRONG = r'(?i)exception|unrecognized selector|segmentation|abort|error|warning|\bnan\b'


TABS = [(68, 72), (180, 72), (292, 72)]      # on the 1600 by 1000 the pointer counts in


def click(pointer, place):
    for word in (f'{place[0]} {place[1]}', 'down', 'up'):
        print(word, file=pointer.stdin, flush=True)
        time.sleep(.08)


def waits():
    """Whether a reading waits for the sensor: a pipe opens for writing only then. That lets it go, and the next
    reading waits again."""
    try:
        os.close(os.open(SENSOR, os.O_WRONLY | os.O_NONBLOCK))
    except OSError:
        return False
    time.sleep(1)
    return True


def quit_with_keys(app):
    """Close the window as a person does. Returns the exit status and how long it took."""
    began = time.monotonic()
    bench.window(bench.MONITOR, 'focus')
    bench.run('wtype', '-M', 'ctrl', '-k', 'w', '-m', 'ctrl')
    try:
        return app.wait(20), time.monotonic() - began
    except subprocess.TimeoutExpired:
        app.kill()
        app.wait()
        return 'did not close', time.monotonic() - began


def main():
    wrong = []
    made = subprocess.Popen([OUT / 'sturdy', os.environ['STURDY_SEED'], 'churn'], stdout=subprocess.PIPE, text=True,
                            env={**os.environ, 'STURDY_SECONDS': str(SECONDS + 60), 'ASAN_OPTIONS': 'detect_leaks=0'})
    assert made.stdout.readline().strip() == 'ready'
    pointer = subprocess.Popen(['python3', '/desktop/pointer.py'], stdin=subprocess.PIPE, text=True)
    app = bench.launch(bench.MONITOR, ['-View', 'processes', '-Interval', '.25'], more=TREE, log='window.log')
    time.sleep(bench.WARM)
    seen, begun = [], time.monotonic()
    views = 0
    while time.monotonic() - begun < SECONDS and app.poll() is None:
        seen.append((bench.memory(app.pid)['private'], len(os.listdir(f'/proc/{app.pid}/fd'))))
        time.sleep(10)
        # Every view has its turn, more than once in each half.
        if len(seen) % 3 == 0:
            views += 1
            click(pointer, TABS[views % 3])
    if app.poll() is not None:
        print(f'FAIL the window ended by itself with {app.returncode}')
        return 1
    bench.run('grim', str(OUT / 'soak.png'))
    half = len(seen) // 2
    first, second = ([private for private, _ in part] for part in (seen[:half], seen[half:]))
    print(f'{SECONDS:.0f} seconds, {SECONDS * 4:.0f} readings asked for, {views} changes of view. Private memory '
          f'{seen[0][0]} MiB at the start, {statistics.mean(first):.1f} on average in the first half and '
          f'{statistics.mean(second):.1f} in the second, {seen[-1][0]} at the end. '
          f'Files open {seen[0][1]}, then {seen[-1][1]}, at most {max(files for _, files in seen)}.')
    print('Private memory each 10 seconds:', *[private for private, _ in seen])
    code, took = quit_with_keys(app)
    print(f'It closed in {took:.1f} s with {code}.')
    if code:
        wrong.append(f'the window closed with {code}')
    said = bench.text(OUT / 'window.log')
    complaints = [line for line in said.splitlines() if re.search(WRONG, line)]
    print(f'{len(complaints)} complaints in its log, {len(said.splitlines())} lines in all')
    wrong += complaints[:5]

    made.kill()         # or it would put the sensor right
    made.wait()
    # A sensor that does not answer holds the worker, and must hold neither the window nor its end.
    SENSOR.unlink()
    os.mkfifo(SENSOR)
    app = bench.launch(bench.MONITOR, ['-View', 'processes', '-Interval', '.25'], more=TREE, log='window-waits.log')
    time.sleep(3)
    held = waits()
    slowest, before = 0, bench.usage(app.pid)['main']
    for tab in (1, 2, 0, 1, 2):
        began = time.monotonic()
        click(pointer, TABS[tab])
        # The main thread draws the other view when it works again.
        while bench.usage(app.pid)['main'] - before < 2e6 and time.monotonic() - began < 10:
            time.sleep(.02)
        slowest = max(slowest, time.monotonic() - began)
        time.sleep(.5)
        before = bench.usage(app.pid)['main']
    bench.run('grim', str(OUT / 'soak-waits.png'))
    if not held or not waits():
        wrong.append('no reading waited for the sensor, so this tested nothing')
    code, took = quit_with_keys(app)
    print(f'With a reading that waits for a sensor, the slowest change of view began '
          f'within {slowest:.2f} s. The window closed in {took:.1f} s with {code}.')
    if slowest > 5:
        wrong.append('the window did not answer')
    if code:
        wrong.append(f'the window that waited closed with {code}')
    pointer.kill()
    for line in wrong:
        print('FAIL', line)
    return bool(wrong)


sys.exit(main())
