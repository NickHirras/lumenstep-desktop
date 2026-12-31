# SPDX-License-Identifier: GPL-2.0-or-later
"""Try Your Pen in System Settings, written on with a made-up pen in a headless session.

Run by desktop/pen-trial-test. The pen is the compositor's own tablet with a tool
that this test moves, the settings are the desktop's real input settings in a
runtime folder of the test's, and the compositor reads its side buttons from
them. Nothing of a real account or a real digitizer is read or changed.
"""
from __future__ import annotations

from io import BytesIO
import json
import math
import os
from pathlib import Path
import socket
import subprocess
import sys
import time
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
if __name__ != '__main__':
    raise unittest.SkipTest('a scripted session, run by desktop/pen-trial-test')
import testenv
testenv.isolate(integration=True)
if os.environ.get('WLR_BACKENDS') != 'headless' or os.environ.get('LUMEN_TEST_TABLET') != '1':
    raise SystemExit('Run bash desktop/pen-trial-test instead')

import cairo

from input_devices import Profile

OUT = Path(sys.argv[1])
RUN = Path(os.environ['LUMEN_RUN'])
WIDTH, HEIGHT = 1280, 1000
HEADER = 48     # the window's header is a surface of its own, above the page
TOKENS = json.loads(Path('/docs/hig/tokens.json').read_text())
PAPER = TOKENS['size']['inkTrial']
LIFE = TOKENS['time']['inkTrial'] / 1000
FADE = TOKENS['time']['inkTrialFade'] / 1000
ONLY = os.environ.get('PEN_TRIAL_ONLY', '').split()
REDUCED = os.environ.get('LUMEN_REDUCED_MOTION') == 'YES'

udev = RUN / 'udev'
udev.mkdir()
(udev / 'c13:68').write_text('E:ID_INPUT=1\nE:ID_INPUT_TABLET=1\nE:NAME="Made-up Pen"\n')
profile = Profile(RUN, Path(os.environ['HOME']), udev=udev)
assert (profile.config / 'rc.xml').is_file(), 'the compositor must run on the settings this test changes'
device = socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM)
device.connect(os.environ['XDG_RUNTIME_DIR'] + '/test-touch')
mine, theirs = socket.socketpair()
trace = OUT / 'settings.log'
with trace.open('w') as stream:
    app = subprocess.Popen(
        ['/out/LumenSettings.app/LumenSettings', '-GSBackend', 'libgnustep-wayland',
         '-GSTheme', '/work/build/Lumen.theme', '-GSSuppressAppIcon', 'YES'], stdin=theirs, stderr=stream,
        env=dict(os.environ, LUMEN_SESSION_TEST='1', LUMEN_OUT=str(OUT), WAYLAND_DEBUG='client'))
theirs.close()
mine.setblocking(False)
heard, pending = [], b''
mouse = subprocess.Popen(['python3', '-B', '/desktop/pointer.py'], stdin=subprocess.PIPE, text=True)


def push():
    mine.setblocking(True)
    mine.sendall(json.dumps(dict(
        accounts=0, personal=1, seat=1, manager=0, note='', font_size=14, page=10, tab=6,
        inputs=profile.snapshot(outputs=['eDP-1']))).encode() + b'\n')
    mine.setblocking(False)


def pump(seconds=0.0):
    """Answer System Settings as the desktop does: a changed input setting is applied and sent back."""
    global pending
    end = time.monotonic() + seconds
    while True:
        try:
            pending += mine.recv(65536)
        except BlockingIOError:
            pass
        while b'\n' in pending:
            line, pending = pending.split(b'\n', 1)
            key, value = json.loads(line)
            heard.append(key)
            if key.startswith('input.'):
                profile.change(key[6:], value)
                push()
        assert app.poll() is None, trace.read_text()[-2000:]
        if time.monotonic() >= end:
            return
        time.sleep(0.02)


def choose(**settings):
    """Another choice, made as Settings makes it. The compositor reads its part again."""
    for key, value in settings.items():
        profile.change('stylus.' + key, value)
    push()
    pump(0.5)


def send(kind, x=0, y=0, value=0, wait=0.012):
    device.send(f'{kind} {value} {x / WIDTH} {y / HEIGHT}'.encode())
    time.sleep(wait)


def side(button, down):
    device.send(f'side {button} {int(down)}'.encode())
    pump(0.3)


def near(x, y, tool='pen'):
    send(f'{tool}-in', x, y)
    send('axis', x, y)
    pump(0.25)


def aside():
    """The compositor leaves its one pointer where the pen was. Put it where no picture is compared."""
    print(f'{(WIDTH - 24) * 1600 // WIDTH} {HEIGHT // 2}', file=mouse.stdin, flush=True)     # of 1600 by 1000


def away(x, y, tool='pen'):
    send(f'{tool}-out', x, y)
    aside()
    pump(0.25)


def write(points, tool='pen', leave=True, pace=0.012):
    """One stroke of (x, y, pressure from 0 to 100)."""
    x, y, pressure = points[0]
    send(f'{tool}-in', x, y)
    send('axis', x, y, pressure)
    send('tip', x, y)
    for x, y, pressure in points[1:]:
        send('axis', x, y, pressure, pace)
    send('lift', x, y)
    if leave:
        send(f'{tool}-out', x, y)
        aside()
    pump(0.25)


def shot(name, cursor=False):
    pump(0.15)
    path = OUT / f'{name}.png'
    subprocess.run(['grim', *(['-c'] if cursor else []), str(path)], check=True)
    return cairo.ImageSurface.create_from_png(str(path))


def look():
    pump(0.1)
    return cairo.ImageSurface.create_from_png(BytesIO(subprocess.check_output(['grim', '-'])))


def frame(key):
    cx, cy, w, h = json.loads((OUT / 'settings-frames.json').read_text())[key]
    return cx - w // 2, cy - h // 2 + HEADER, w, h


def pixels(surface, box):
    """(x, y, (r, g, b)) of every pixel of the box."""
    data, pitch = surface.get_data(), surface.get_stride()
    x0, y0, w, h = box
    for y in range(y0, y0 + h):
        for x in range(x0, x0 + w):
            i = y * pitch + x * 4
            yield x, y, (data[i + 2], data[i + 1], data[i])


def marks(surface, box):
    """The pixels of the box that are not bare paper."""
    blank = next(pixels(surface, (box[0] + 12, box[1] + 12, 1, 1)))[2]
    return {(x, y) for x, y, colour in pixels(surface, box)
            if max(abs(a - b) for a, b in zip(colour, blank)) > 40}


def differs(before, after, box):
    return {(x, y) for (x, y, a), (_, _, b) in zip(pixels(before, box), pixels(after, box)) if a != b}


def commits():
    """How often the window has shown something new."""
    return sum('.commit()' in line for line in trace.read_text(errors='replace').splitlines())


push()
for _ in range(200):
    pump(0.05)
    if (OUT / 'settings-frames.json').exists() and (os.environ['XDG_RUNTIME_DIR'] and
            'LumenSettings' in Path(os.environ['XDG_RUNTIME_DIR'], 'lumen-windows').read_text()):
        break
else:
    raise AssertionError(trace.read_text()[-2000:])
subprocess.run(['wlrctl', 'toplevel', 'maximize', 'app_id:LumenSettings'], check=True)
aside()
pump(1.5)
left, top, wide, tall = frame('stylus.trial')
# Inside the plate's round corners.
paper = (left + 14, top + 2, wide - 28, PAPER - 4)
foot = (left + 14, top + PAPER + 2, wide - 28, tall - PAPER - 4)
assert top + tall < HEIGHT and tall > PAPER + 24, (left, top, wide, tall)
middle = top + PAPER // 2


def wave(y, pressure, x0=left + 60, x1=left + wide - 60, steps=90):
    return [(x0 + (x1 - x0) * i / steps, y + 10 * math.sin(i / 5), pressure) for i in range(steps + 1)]


def wait_clear():
    """Until the paper is bare again: longer than ink lasts, and no longer."""
    end = time.monotonic() + LIFE + FADE + 6
    while time.monotonic() < end:
        pump(0.5)
        if not differs(bare, look(), paper):
            return
    raise AssertionError('ink stayed on the paper')


def part(name):
    if ONLY and name not in ONLY:
        return False
    print(f'--- {name}', flush=True)
    return True


bare = shot('empty')
assert len(marks(bare, paper)) > 300, 'the bare paper says what it is for'

if part('feel') and not REDUCED:
    # The same hand under each Tip feel, chosen one right after the other, and a line that presses harder.
    rows = [top + 28, top + 68, top + 108]
    for choice, y in zip((0, 1, 2), rows):
        choose(pressure=choice)
        write(wave(y, 35, x1=left + wide // 2))
    choose(pressure=1)
    write([(left + wide // 2 + 40 + i * 3, top + 70 + 8 * math.sin(i / 6), 4 + i) for i in range(90)])
    seen = shot('tip-feel')
    soft, normal, firm = (len(marks(seen, (left + 40, y - 18, wide // 2 - 60, 36))) for y in rows)
    assert soft > normal * 1.1 > firm * 1.21 > 0, (soft, normal, firm)
    light = len(marks(seen, (left + wide // 2 + 40, top + 40, 90, 60)))
    heavy = len(marks(seen, (left + wide // 2 + 220, top + 40, 90, 60)))
    assert heavy > light * 1.5 > 0, (light, heavy)
    assert json.loads((RUN / 'lumen-stylus-settings.json').read_text())['pressure'] == 1
    wait_clear()

if part('fade'):
    # A line written over three seconds. It rests, then goes from where it began at the pace it was
    # written, and the paper is bare again. With Reduce Motion it stays whole and then is gone.
    started = time.monotonic()
    write(wave(middle, 60, steps=150), pace=0.02)
    lifted = time.monotonic()
    assert 2.5 < lifted - started < 4.5, lifted - started
    whole = shot('written')
    inked = marks(whole, paper)
    assert len(inked) > 1500 and not differs(bare, whole, foot)
    third = wide // 3
    head, tail = (left, top, third, PAPER), (left + 2 * third, top, third - 2, PAPER)
    pump(1.5)
    quiet = commits()
    pump(started + LIFE - FADE - 0.6 - time.monotonic())
    assert commits() == quiet, 'ink at rest redraws nothing'
    assert marks(look(), paper) == inked, 'nothing goes before its time'
    if REDUCED:
        pump(lifted + LIFE - 0.5 - time.monotonic())
        assert marks(look(), paper) == inked, 'with Reduce Motion a stroke stays whole'
        pump(1.0)
        assert not differs(bare, shot('gone'), paper), 'and is gone at once'
    else:
        pump(started + LIFE + (lifted - started) * 0.5 - time.monotonic())
        going = shot('going')
        assert not {p for p in marks(going, paper) if p[0] < left + third}, 'the beginning goes first'
        assert len({p for p in marks(going, tail)}) > 300, 'the end is still there'
        assert commits() > quiet
        pump(lifted + LIFE + 0.6 - time.monotonic())
        assert not differs(bare, shot('gone'), paper), 'the paper is bare again'
    pump(1.0)
    quiet = commits()
    pump(2.0)
    assert commits() == quiet, 'bare paper redraws nothing'

if part('tip'):
    # One tip where the mark will start and no arrow, an arrow over the words under the paper, and nothing after.
    x, y = left + 200, middle - 30
    near(x, y)
    hover = shot('tip', cursor=True)
    dot = differs(bare, hover, (left, top, wide, tall))
    assert dot and max(max(abs(px - x), abs(py - y)) for px, py in dot) <= 6, sorted(dot)[:8]
    send('axis', left + 200, top + PAPER + 20)
    arrow = differs(bare, shot('tip-below', cursor=True), (left, top, wide, tall))
    assert len(arrow) > 60 and min(py for _, py in arrow) >= top + PAPER + 10, len(arrow)
    away(x, y)
    assert not differs(bare, look(), (left, top, wide, tall)), 'hovering leaves nothing'

if part('buttons') and not REDUCED:
    # The side buttons as they come from the factory: the lower selects, the upper erases.
    write(wave(top + 100, 60))
    x, y = left + 120, top + 40
    near(x, y)
    rest = look()
    side(1, True)
    lower = shot('lower-button', cursor=True)
    lamp = differs(rest, lower, foot)
    assert lamp and max(px for px, _ in lamp) < left + wide // 3, 'only the lower button lights'
    assert len(differs(rest, lower, (x - 4, y - 4, 30, 30))) > 60, 'the tip is an arrow while it selects'
    send('axis', x, y, 50)
    send('tip', x, y)
    for i in range(60):
        send('axis', x + i * 5, y + 20 * math.sin(i / 9), 50)
    lasso = marks(shot('selecting'), (left + 14, top + 2, wide - 28, 70))
    assert 200 < len(lasso) < 2500, len(lasso)
    side(1, False)      # let go in the middle of it: the tool was chosen at tip-down
    send('lift', x + 300, y)
    pump(0.3)
    assert not differs(rest, look(), foot), 'the lamp is out'
    away(x + 300, y)
    after = look()
    assert not marks(after, (left + 14, top + 2, wide - 28, 60)), 'selecting leaves no ink'
    assert len(marks(after, (left + 14, top + 80, wide - 28, 50))) > 1000, 'the line under it is untouched'

    near(x, y)
    rest = look()
    side(2, True)
    upper = shot('upper-button', cursor=True)
    lamp = differs(rest, upper, foot)
    assert lamp and min(px for px, _ in lamp) > left + 100, 'only the upper button lights'
    send('axis', left + 300, top + 60, 50)
    send('tip', left + 300, top + 60)
    for i in range(12):
        send('axis', left + 300, top + 60 + i * 5, 50)
    send('lift', left + 300, top + 120)
    side(2, False)
    away(left + 300, top + 120)
    assert not differs(bare, shot('erased'), paper), 'the upper button rubs the line out'

    # Off: nothing lights and the tip still writes.
    choose(button2=3)
    near(x, y)
    rest = look()
    side(2, True)
    assert not differs(rest, look(), foot), 'a button that is off lights nothing'
    send('tip', x, y)
    for i in range(40):
        send('axis', x + i * 5, y, 60)
    send('lift', x + 200, y)
    side(2, False)
    pump(0.2)
    assert len(marks(look(), paper)) > 500, 'and the tip writes as ever'

    # The lower button erases, the upper selects: each lights its own lamp and does its own thing.
    choose(button1=1, button2=1)
    assert 'Erase' in profile.snapshot(outputs=['eDP-1'])['stylus.button1Names'][1]
    rest = look()
    side(1, True)
    lamp = differs(rest, shot('lower-erases', cursor=True), foot)
    assert lamp and max(px for px, _ in lamp) < left + wide // 3, 'the lower lamp, now that it erases'
    send('axis', x + 100, y, 50)
    send('tip', x + 100, y)
    send('axis', x + 104, y + 3, 50)
    send('lift', x + 104, y + 3)
    side(1, False)
    away(x, y)
    assert not differs(bare, look(), paper), 'the lower button rubs out too'
    near(x, y)
    rest = look()
    side(2, True)
    lamp = differs(rest, look(), foot)
    assert lamp and min(px for px, _ in lamp) > left + 100, 'the upper lamp, now that it selects'
    side(2, False)
    away(x, y)
    choose(button1=0, button2=0)

if part('eraser') and not REDUCED:
    # The other end of the pen rubs out, with a ring for its reach.
    write(wave(middle, 60))
    written = look()
    near(left + 300, top + 30, 'eraser')
    ring = differs(written, shot('eraser-end', cursor=True), paper)
    assert len(ring) > 30 and (left + 300, top + 30) not in ring, 'a hollow ring shows its reach'
    assert max(max(abs(px - left - 300), abs(py - top - 30)) for px, py in ring) <= 12, 'and nothing else'
    send('tip', left + 300, top + 30)
    for i in range(16):
        send('axis', left + 300, top + 30 + i * 6)
    send('lift', left + 300, top + 126)
    away(left + 300, top + 126, 'eraser')
    assert not differs(bare, look(), paper), 'the back of the pen rubs the line out'

if part('controls'):
    # The pen still presses an ordinary control once, and the desktop hears it.
    sx, sy, sw, sh = frame('input.stylus.palmRejection')
    heard.clear()
    write([(sx + sw // 2, sy + sh // 2, 50)])
    pump(0.6)
    assert heard == ['input.stylus.palmRejection'], heard
    assert json.loads((RUN / 'lumen-stylus-settings.json').read_text())['palmRejection'] is False
    choose(palmRejection=1)
    assert not differs(bare, look(), paper)

shot('end')
mouse.stdin.close()
app.terminate()
assert app.wait(5) is not None
print('Try Your Pen passed: ' + ', '.join(ONLY or ['every part']) + (' with Reduce Motion' if REDUCED else ''))
