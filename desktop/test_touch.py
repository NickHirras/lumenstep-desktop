# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise touch drags, menus, keyboard glides, and native pinch zoom.

Run by desktop/touch-test inside its own headless session.
"""
import json
import math
import os
import re
import socket
import subprocess
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate(integration=sys.argv[1:2] == ['shell'])

OUT = Path('/out')
WIDTH, HEIGHT = 1440, 900


def pinches():
    runtime = Path(os.environ['XDG_RUNTIME_DIR'])
    trace = OUT / 'terminal.log'

    def wait_for(read, description):
        deadline = time.monotonic() + 8
        while time.monotonic() < deadline:
            if result := read():
                return result
            time.sleep(.02)
        subprocess.run(['grim', str(OUT / 'pinch-failed.png')], check=False)
        raise AssertionError(f'Timed out waiting for {description}')

    def window():
        snapshot = runtime / 'lumen-windows'
        if not snapshot.exists():
            return None
        return next((w for w in json.loads(snapshot.read_text())
                     if w['app_id'] == 'LumenTerminal' and w['active']), None)

    def font_sizes():
        return re.findall(r'zoom fontSize=(\d+\.\d+)', trace.read_text(errors='replace'))

    def zoomed(count):
        sizes = font_sizes()
        return float(sizes[-1]) if len(sizes) >= count else None

    def capture(name):
        subprocess.run(['grim', str(OUT / f'{name}.png')], check=True)

    with socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM) as device, trace.open('w') as log:
        device.connect(str(runtime / 'test-touch'))
        binary = os.environ.get('LUMEN_TEST_TERMINAL', '/opt/LumenTerminal.app/LumenTerminal')
        app = subprocess.Popen([
            binary, '-GSBackend', 'libgnustep-wayland', '-GSTheme', '/work/build/Lumen.theme',
            '-GSSuppressAppIcon', 'YES', '--hold', '-e', '/bin/sh', '-c',
            "printf 'Touch zoom\nTerminal follows a pinch.\n'; exec sleep 30",
        ], stdout=log, stderr=log, env={**os.environ, 'LUMEN_TERMINAL_TEST': '1'})
        try:
            w = wait_for(window, 'the active native Terminal')
            x, y = w['x'] + w['width'] / 2, w['y'] + w['height'] / 2

            def send(line):
                device.send(line.encode())

            subprocess.run(['wtype', '-k', 'Shift_L'], check=True)
            time.sleep(.3)
            subprocess.run(['wtype', '-M', 'ctrl', '-k', '0', '-m', 'ctrl'], check=True)
            base = wait_for(lambda: zoomed(1), 'the baseline font size')
            capture('pinch-before')
            send(f'down 0 {(x - 60) / WIDTH} {y / HEIGHT}')
            send(f'down 1 {(x + 60) / WIDTH} {y / HEIGHT}')
            send(f'spread 0 {(x - 90) / WIDTH} {y / HEIGHT} {(x + 90) / WIDTH} {y / HEIGHT}')
            send('up 0')
            send('up 1')
            enlarged = wait_for(lambda: zoomed(2), 'touchscreen pinch to enlarge text')
            assert abs(enlarged - base * 1.5) < .15, (base, enlarged)
            capture('pinch-touchscreen')

            send(f'point 0 {x / WIDTH} {y / HEIGHT}')
            send('pinch 0 0')
            send('pinch 1 .75')
            smaller = wait_for(lambda: zoomed(3), 'touchpad pinch to shrink text')
            assert abs(smaller - enlarged * .75) < .15, (enlarged, smaller)
            capture('pinch-touchpad')
            send('pinch 2 1')
            restored = wait_for(lambda: zoomed(4), 'cancelled touchpad pinch to restore the font')
            assert restored == enlarged, (enlarged, restored)
            print(f'Pinch: touchscreen {base:g} to {enlarged:g}, touchpad {enlarged:g} to '
                  f'{smaller:g}, cancellation restored {restored:g}')
        finally:
            app.terminate()
            try:
                app.wait(timeout=2)
            except subprocess.TimeoutExpired:
                app.kill()
                app.wait(timeout=2)

def main():
    import gi
    gi.require_version('Gtk', '3.0')
    from gi.repository import Gtk
    from PIL import Image, ImageChops
    import shell

    runtime = Path(os.environ['XDG_RUNTIME_DIR'])
    screen = socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM)
    screen.connect(str(runtime / 'test-touch'))

    def pump(seconds, cond=None, what='condition'):
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            while Gtk.events_pending():
                Gtk.main_iteration_do(False)
            if cond is not None and cond():
                return
            time.sleep(.005)
        if cond is not None:
            capture('failed')
            raise AssertionError(f'Timed out waiting for {what}')

    def capture(name):
        path = OUT / f'{name}.png'
        subprocess.run(['grim', str(path)], check=True)
        return Image.open(path).convert('RGB')

    def changed(before, after):
        """Whether more of the window looks different than a highlight or the clock."""
        box = (170, 270, 990, 740)
        diff = ImageChops.difference(before.crop(box), after.crop(box)).convert('L').point(lambda v: 255 * (v > 16))
        return diff.histogram()[255] > 9000

    def finger(kind, x=0, y=0, touch_id=0):
        screen.send(f'{kind} {touch_id} {x / WIDTH} {y / HEIGHT}'.encode())

    def glide(points, steps=20, touch_id=0):
        for (x0, y0), (x1, y1) in zip(points, points[1:]):
            for i in range(1, steps + 1):
                finger('move', x0 + (x1 - x0) * i / steps, y0 + (y1 - y0) * i / steps, touch_id)
                pump(.008)

    def log(name):
        path = OUT / f'{name}.log'
        return path.read_text(errors='replace') if path.exists() else ''

    def window(app):
        rows = json.loads((runtime / 'lumen-windows').read_text())
        return next((w for w in rows if w['app_id'] == app), None)

    def tap(x, y):
        finger('down', x, y)
        pump(.05)
        finger('up')
        pump(.4)

    def drag(start, *stops, held=.62, shot=None):
        """Rest a finger at start, carry it over the stops and lift it."""
        finger('down', *start)
        pump(held)
        glide([start, *stops])
        pump(.25)
        if shot:
            capture(shot)
        finger('up')
        pump(.6)

    def drags():
        desktop.open('Controls')
        pump(10, lambda: (window('Gallery') or {}).get('active'), 'Controls')
        pump(.8)

        # A header follows a finger with no hold, less the pixels before the move begins.
        before = window('Gallery')
        drag((before['x'] + 500, before['y'] + 24), (before['x'] + 460, before['y'] + 4), held=.05)
        after = window('Gallery')
        assert before['x'] - 40 <= after['x'] <= before['x'] - 15, (before, after)
        x, y = after['x'], after['y']

        # Let go over nothing that takes it, the source hears so and the sample
        # can be dragged again.
        tap(x + 96, y + 464)
        text, target, title = (x + 440, y + 364), (x + 842, y + 356), (x + 500, y + 24)
        drag(text, title)
        pump(2, lambda: 'Drag ended cancel' in log('Controls'), 'the refused drag to end')
        drag(text, target, shot='drag-to-target')
        pump(2, lambda: 'Drop received North Shore' in log('Controls'), 'the text to drop')
        pump(2, lambda: 'Drag ended copy' in log('Controls'), 'the source to finish')

        # Files: enough of them to scroll, dropped into a folder of the same list.
        studio = Path('/tmp/Studio')
        desktop.open('Files')
        pump(10, lambda: (window('LumenFiles') or {}).get('active'), 'Files')
        for i in range(30):
            (studio / f'Sample {i:02}.txt').write_text('sample')
        pump(5, lambda: 'Studio, 38 items' in log('Files'), 'the added files')
        pump(.8)
        w = window('LumenFiles')
        x, y = w['x'], w['y']
        notes, field, checklist = (x + 280, y + 239), (x + 290, y + 368), (x + 290, y + 411)
        capture('files')
        drag(checklist, notes, shot='drag-to-folder')
        pump(4, lambda: (studio / 'Notes/Launch Checklist.txt').exists(), 'the file to arrive')
        pump(4, lambda: not (studio / 'Launch Checklist.txt').exists(), 'the file to leave')
        pump(.8)

        # Held still and lifted, the same item opens its menu. So do two fingers.
        finger('down', *field)
        pump(.65)
        held = capture('held')
        finger('up')
        pump(.5)
        assert changed(held, capture('menu-hold')), 'no menu after a hold'
        tap(x + 700, y + 600)
        assert not changed(held, capture('menu-closed')), 'the menu stayed'
        finger('down', field[0] - 60, field[1])
        pump(.03)
        finger('down', field[0] + 60, field[1], 1)
        pump(.08)
        finger('up')
        pump(.03)
        finger('up', touch_id=1)
        pump(.5)
        assert changed(held, capture('menu-two-fingers')), 'no menu after a two-finger tap'
        tap(x + 700, y + 600)

        # One finger still scrolls when it does not rest first.
        drag((x + 400, y + 560), (x + 400, y + 330), held=.02)
        assert changed(held, capture('scrolled')), 'the list stayed'
        assert log('Files').count('FilesDrop: ') == 1, 'a drag without a hold must scroll'
        print('Touch: header move, hold to drag, refusal, menus and scrolling passed')

    def glides():
        note = Path('/tmp/Note.txt')
        note.write_text('')
        desktop.open('Editor', args=[str(note)])
        pump(10, lambda: (window('LumenEditor') or {}).get('active'), 'Editor')
        pump(.8)
        assert not desktop.osk.visible, 'the keyboard showed before a finger asked for it'
        w = window('LumenEditor')
        tap(w['x'] + 400, w['y'] + 200)
        pump(3, lambda: desktop.osk.visible, 'the keyboard after a tap on the text')
        pump(.8)
        generation = desktop.layers.generation
        path = [(755, 761), (392, 709), (1073, 761), (1028, 709)]  # h, e, l, o
        # Three hundred points, over 8 KB if all were sent. Then a finger so slow
        # that no single step is worth a point.
        for speed in (4.2, 2):
            desktop.osk.last_word_committed = ''
            finger('down', *path[0])
            pump(.03)
            for start, stop in zip(path, path[1:]):
                glide([start, stop], steps=int(math.dist(start, stop) / speed) + 1)
            capture('glide')
            finger('up')
            pump(2, lambda: desktop.osk.last_word_committed or desktop.layers.recovering, 'the word')
            pump(.4)
            assert desktop.layers.generation == generation and not desktop.layers.recovering, 'the shell restarted'
        # A tapped key, then a shortcut, and what the app itself wrote down.
        tap(755, 761)
        capture('glided')
        desktop.osk.handle_modifier('ctrl')
        desktop.osk.handle_key('s')
        pump(4, lambda: note.read_text().strip(), 'Editor to save')
        assert note.read_text().strip() == 'Hello hello h', note.read_text()
        print('Touch: keyboard on a tap, long and slow glides, a key and a shortcut passed')

    desktop = shell.Desktop()
    pump(6, lambda: bool(desktop.layers and desktop.layers.sizes), 'the shell')
    {'drag': drags, 'glide': glides}[sys.argv[2]]()


if __name__ == '__main__':
    if sys.argv[1:2] == ['shell']:
        (pinches if sys.argv[2] == 'pinch' else main)()
    else:
        raise SystemExit('Run desktop/touch-test')
