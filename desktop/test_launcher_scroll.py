# SPDX-License-Identifier: GPL-2.0-or-later
"""Scroll All Apps with a wheel, a touchpad, a finger and the scroller.

Run by desktop/launcher-scroll-test inside its own headless session, with made-up
apps. What scrolling did to the selection is read from what Enter then opens.
"""
from io import BytesIO
import os
import socket
import subprocess
import sys
import time
from pathlib import Path
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate(integration=True)

import gi
gi.require_version('Gtk', '3.0')
from gi.repository import Gio, GLib
from PIL import Image, ImageChops, ImageDraw
import native_launcher
import shell

OUT = Path('/out')
WIDTH, HEIGHT = 1440, 900
COUNT, COLUMNS, LINES, PITCH = 63, 5, 4, 100
# The card of five by four apps, in the middle of the display.
LEFT, TOP = WIDTH // 2 - 336, HEIGHT // 2 - 260
GRID = LEFT, TOP + 68, LEFT + 672, TOP + 68 + LINES * PITCH
FAR = COUNT // COLUMNS * PITCH + PITCH - LINES * PITCH


def apps():
    folder = Path.home() / '.local/share/applications'
    folder.mkdir(parents=True, exist_ok=True)
    made = {}
    for i in range(COUNT):
        key = f'sample-{i:02}'
        icon = Image.new('RGBA', (96, 96))
        ImageDraw.Draw(icon).rounded_rectangle((4, 4, 92, 92), 20, fill=f'hsl({i * 47 % 360}, 60%, 50%)')
        icon.save(folder / f'{key}.png')
        (folder / f'{key}.desktop').write_text(
            f'[Desktop Entry]\nType=Application\nName=Sample {i:02}\nExec=true\nIcon={folder / key}.png\n')
        made[f'{key}.desktop'] = Gio.DesktopAppInfo.new_from_filename(str(folder / f'{key}.desktop'))
    return made


def main():
    runtime = Path(os.environ['XDG_RUNTIME_DIR'])
    screen = socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM)
    screen.connect(str(runtime / 'test-touch'))
    pointer = subprocess.Popen(['python3', '/desktop/pointer.py'], stdin=subprocess.PIPE, text=True)
    made = apps()
    keys = list(made)
    with patch.object(shell, 'choose_startup_app', return_value=None):
        desktop = shell.Desktop()

    def pump(seconds, cond=None, what='condition'):
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            while GLib.MainContext.default().iteration(False):
                pass
            if cond is not None and cond():
                return
            time.sleep(.004)
        if cond is not None:
            shot('failed')
            raise AssertionError(f'Timed out waiting for {what}')

    def shot(name):
        path = OUT / f'{name}.png'
        subprocess.run(['grim', str(path)], check=True)
        return Image.open(path).convert('RGB')

    def grid():
        """The part of the card that scrolls, without the scroller."""
        x0, y0, x1, y1 = GRID
        data = subprocess.run(['grim', '-t', 'ppm', '-g', f'{x0 + 12},{y0} {x1 - x0 - 28}x{y1 - y0}', '-'],
                              capture_output=True, check=True).stdout
        return Image.open(BytesIO(data)).convert('RGB')

    def moved(before, after):
        """How far the apps moved up between two pictures, or None when no distance explains it."""
        w, h = before.size
        for d in range(-h + 90, h - 90):
            a = before.crop((0, max(0, d), w, h + min(0, d)))
            b = after.crop((0, max(0, -d), w, h - max(0, d)))
            if ImageChops.difference(a, b).convert('L').point(lambda v: 255 * (v > 24)).histogram()[255] < 40:
                return d
        return None

    def send(*lines):
        for line in lines:
            pointer.stdin.write(line + '\n')
            pointer.stdin.flush()
            pump(.03)

    def move(x, y):
        send(f'{round(x * 1600 / WIDTH)} {round(y * 1000 / HEIGHT)}')

    def key(*args):
        subprocess.run(['wtype', *args], check=True)
        pump(.25)

    def finger(kind, x=0, y=0):
        screen.send(f'{kind} 0 {x / WIDTH} {y / HEIGHT}'.encode())
        pump(.012)

    def slot(index, scrolled=0):
        line, column = divmod(index, COLUMNS)
        return LEFT + 16 + column * 128.8 + 62, TOP + 68 + line * PITCH + 48 - scrolled

    def opened(act, what):
        launcher.activate_app.reset_mock()
        act()
        pump(2, lambda: launcher.activate_app.called, what)
        assert native.search is None
        return launcher.activate_app.call_args.args[0]

    def show():
        native.toggle(output)
        pump(.6)

    try:
        pump(6, lambda: bool(desktop.layers and desktop.layers.sizes), 'the shell')
        launcher, native = desktop.launcher, desktop.layers.launcher
        output = next(iter(desktop.layers.sizes))
        launcher.programs = None
        launcher.catalog.apps.clear()
        launcher.catalog.apps.update(made)
        launcher.catalog.groups = {}
        launcher.catalog.search = lambda query, group=None: [k for k in keys if query.casefold() in k]
        launcher.activate_app = Mock()
        launcher.change = Mock()
        subprocess.run(['wtype', '-k', 'Shift_L'], check=True)
        pump(.5)

        # A wheel, wherever the pointer is on the layer.
        move(40, 200)
        show()
        top = grid()
        shot('top')
        send('wheel-down')
        pump(.3)
        assert moved(top, grid()) == 72, moved(top, grid())
        send('wheel-down')
        pump(.3)
        shot('wheel')
        assert moved(top, grid()) == 144, moved(top, grid())
        send('wheel-up', 'wheel-up', 'wheel-up')
        pump(.3)
        assert moved(top, grid()) == 0, 'the list did not stop at its top'
        send('wheel-down', 'wheel-down', 'wheel-down')
        assert opened(lambda: key('-k', 'Return'), 'Enter to open the selected app') == keys[0]
        print('Wheel: 72 units a notch, stops at the top, the selection stays')

        # A touchpad moves the apps with the fingers, to the last one and no further.
        show()
        move(*slot(6))
        before = grid()
        for _ in range(4):
            send('finger-down')
        pump(.3)
        after = grid()
        shot('touchpad')
        assert moved(before.crop((0, 0, 100, 400)), after.crop((0, 0, 100, 400))) == 60
        for _ in range(FAR // 15 + 10):
            send('finger-down')
        pump(.4)
        shot('end')
        assert native.search['start'] + native.search['count'] >= COUNT
        # A click opens the app under the pointer, not the one that was there.
        move(*slot(COUNT - 1, FAR))
        assert opened(lambda: send('down', 'up'), 'a click on the last app') == keys[-1]
        # The arrows go on from the selected app and bring it back in sight.
        show()
        for _ in range(60):
            send('finger-down')
        key('-k', 'Right')
        shot('arrow-returns')
        assert opened(lambda: key('-k', 'Return'), 'Enter after an arrow') == keys[1]
        print('Touchpad: follows the fingers to the last app, clicks open what is under the pointer, arrows return')

        # A flick goes on after the fingers lift, and a new query ends it at the top.
        show()
        for _ in range(8):
            send('finger-down')
        send('finger-stop')
        pump(.1)
        assert moved(top, grid()) > 125, 'no momentum'
        key('s')
        pump(.6)
        shot('typed')
        # Other rows share the card now, so look at the first line of apps.
        line = lambda picture: picture.crop((0, 0, picture.width, 90))
        assert not ImageChops.difference(line(top), line(grid())).getbbox(), 'the next search did not start at the top'
        key('-k', 'Escape')
        pump(1, lambda: native.search is None, 'Escape')
        print('Flick: coasts, and typing starts again at the top')

        # Arrows and pages as before.
        show()
        key('-k', 'Down', '-k', 'Down', '-k', 'Down', '-k', 'Down', '-k', 'Down')
        shot('keyboard')
        assert opened(lambda: key('-k', 'Return'), 'Enter on the sixth line') == keys[25]
        show()
        key('-k', 'Next', '-k', 'Next')
        assert opened(lambda: key('-k', 'Return'), 'Enter two pages down') == keys[40]
        show()
        # A pin changed out of sight leaves the list where it is.
        for _ in range(4):
            send('wheel-down')
        pump(.3)
        before = grid()
        key('-M', 'ctrl', '-k', 'p', '-m', 'ctrl')
        assert launcher.change.call_args.args[0] == keys[0]
        pump(.4)
        assert moved(before, grid()) == 0, 'a new pin moved the list'
        key('-k', 'Escape')
        print('Keyboard: arrows, pages and pins act on the selected app')

        # The scroller.
        show()
        x = GRID[2] - 7
        move(x, GRID[1] + 30)
        send('down')
        for y in range(40, 420, 20):
            move(x, GRID[1] + y)
        shot('scroller')
        send('up')
        move(*slot(COUNT - 1, FAR))
        assert opened(lambda: send('down', 'up'), 'the last app after dragging the scroller') == keys[-1]
        print('Scroller: drags to the end')

        # One finger scrolls, a tap opens, and neither selects by itself.
        move(40, 200)
        show()
        before = grid()
        finger('down', *slot(12))
        for d in range(5, 185, 5):
            finger('move', slot(12)[0], slot(12)[1] - d)
        pump(.2)
        shot('finger')
        held = moved(before, grid())
        assert held and 160 <= held <= 180, held
        finger('up')
        pump(.6)
        assert opened(lambda: key('-k', 'Return'), 'Enter after a finger') == keys[0]
        show()
        assert opened(lambda: (finger('down', *slot(7)), pump(.05), finger('up')), 'a tap') == keys[7]
        print('Touchscreen: a finger scrolls and a tap opens')

        # Fewer apps than fit do not move, and the list has no scroller.
        move(40, 200)
        show()
        key('sample-1')
        pump(.4)
        before = shot('few')
        send('wheel-down')
        pump(.3)
        assert not ImageChops.difference(before.crop(GRID), shot('few').crop(GRID)).getbbox()
        key('-k', 'Escape')

        desktop.toggle_scheme()
        pump(1)
        show()
        send('wheel-down', 'wheel-down')
        pump(.3)
        shot('other-appearance')
        native.toggle(output)
    finally:
        pointer.stdin.close()
        desktop.launcher.shutdown()
        if desktop.layers:
            desktop.layers.stop()


main()
