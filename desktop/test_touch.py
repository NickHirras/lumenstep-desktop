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

            # Ctrl+0 reaching the app confirms the modifier is down before
            # the wheel turns. A plain wheel must leave the zoom alone.
            with subprocess.Popen(['wtype', '-M', 'ctrl', '-k', '0', '-s', '1800', '-m', 'ctrl']) as keys:
                assert wait_for(lambda: zoomed(5), 'Ctrl+0 before wheel zoom') == base
                send('wheel -1')
                up = wait_for(lambda: zoomed(6), 'Ctrl+wheel up')
                assert up > base, font_sizes()
                send('wheel 1')
                down = wait_for(lambda: zoomed(7), 'Ctrl+wheel down')
                assert down == base, font_sizes()
                assert keys.wait() == 0
            send('wheel -1')
            time.sleep(.2)
            assert len(font_sizes()) == 7, font_sizes()
            print(f'Ctrl+wheel: {base:g} to {up:g} to {down:g}, plain wheel preserved zoom')
        finally:
            app.terminate()
            try:
                app.wait(timeout=2)
            except subprocess.TimeoutExpired:
                app.kill()
                app.wait(timeout=2)


def nav_files(desktop, pump, capture, background_probe):
    """Exercise Files navigation through touchpad, side buttons and touch edges."""
    runtime = Path(os.environ['XDG_RUNTIME_DIR'])
    trace = OUT / 'nav-files.log'
    root = Path('/tmp/Studio')
    projects = root / 'Projects'
    fieldwork = projects / 'Fieldwork'
    fieldwork.mkdir(parents=True, exist_ok=True)
    fixture = fieldwork / 'NavGesture.md'
    if not fixture.exists():
        fixture.write_text('Navigation fixture.\n')
    device = socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM)
    device.connect(str(runtime / 'test-touch'))

    def send(line):
        device.send(line.encode())

    def wait_for(predicate, description):
        deadline = time.monotonic() + 8
        while time.monotonic() < deadline:
            if predicate():
                return
            time.sleep(.02)
        subprocess.run(['grim', str(OUT / 'nav-files-failed.png')], check=False)
        raise AssertionError(f'Timed out waiting for {description}')

    def at(place):
        rows = [line.split('Files: ', 1)[1] for line in (trace.read_text(errors='replace').splitlines()
                                  if trace.exists() else []) if 'Files: ' in line]
        return bool(rows and rows[-1].startswith(f'{place},'))

    def navigate(path):
        subprocess.run(['wtype', '-M', 'ctrl', '-k', 'l', '-m', 'ctrl'], check=True)
        subprocess.run(['wtype', '-s', '100', str(path), '-k', 'Return'], check=True)
        wait_for(lambda: at(path.name), f'Files to open {path.name}')

    def active_files():
        return next((w for w in json.loads((runtime / 'lumen-windows').read_text())
                     if w['app_id'] == 'LumenFiles' and w['active']), None)

    def edge(direction, distance, partial=False, cancel=False):
        # Begin within 44 px of the Files window edge, then move horizontally.
        window = active_files()
        y = window['y'] + window['height'] / 2
        start = window['x'] + 8 if direction == 'back' else window['x'] + window['width'] - 8
        send(f'down 3 {start / WIDTH} {y / HEIGHT}')
        for i in range(1, 13):
            x = start + distance * i / 12
            send(f'move 3 {x / WIDTH} {y / HEIGHT}')
            time.sleep(.008)
            if partial and i == 6:
                capture('files-nav-partial')
        send('cancel 3' if cancel else 'up 3')

    binary = os.environ.get('LUMEN_TEST_FILES', '/opt/LumenFiles.app/LumenFiles')
    app = subprocess.Popen([
        binary, '-GSBackend', 'libgnustep-wayland', '-GSTheme', '/work/build/Lumen.theme',
        '-GSSuppressAppIcon', 'YES',
    ], stdout=trace.open('w'), stderr=subprocess.STDOUT, env={**os.environ, 'LUMEN_FILES_TEST': '1'})
    try:
        wait_for(lambda: at('Studio'), 'the Files fixture root')
        wait_for(active_files, 'active Files window')
        window = active_files()
        send(f"point 0 {(window['x'] + window['width'] / 2) / WIDTH} "
             f"{(window['y'] + window['height'] / 2) / HEIGHT}")
        navigate(projects)
        navigate(fieldwork)

        subprocess.run(['wtype', '-M', 'alt', '-k', 'Left', '-m', 'alt'], check=True)
        wait_for(lambda: at('Projects'), 'Alt+Left to go Back')
        subprocess.run(['wtype', '-M', 'alt', '-k', 'Right', '-m', 'alt'], check=True)
        wait_for(lambda: at('Fieldwork'), 'Alt+Right to go Forward')
        time.sleep(.2)
        capture('files-nav-before')

        # Natural horizontal scrolling: fingers right means Back, left means Forward.
        # Several updates and one stop must create a single history step.
        send('axis begin -24')
        for _ in range(4):
            send('axis update -24')
        time.sleep(.12)
        assert at('Fieldwork'), 'the touchpad navigated before the axis stopped'
        send('axis stop')
        wait_for(lambda: at('Projects'), 'touchpad scroll right to go Back')
        send('axis begin 24')
        for _ in range(4):
            send('axis update 24')
        send('axis stop')
        wait_for(lambda: at('Fieldwork'), 'touchpad scroll left to go Forward')

        send('button back')
        wait_for(lambda: at('Projects'), 'mouse side button Back')
        send('button forward')
        wait_for(lambda: at('Fieldwork'), 'mouse side button Forward')

        # Edge swipes require 96 px; a short one is canceled without navigation.
        edge('back', 112, cancel=True)
        time.sleep(.3)
        assert at('Fieldwork'), 'a cancelled contact navigated'
        edge('back', 48)
        time.sleep(.3)
        assert at('Fieldwork'), 'a canceled short edge swipe navigated'
        edge('back', 112, partial=True)
        wait_for(lambda: at('Projects'), 'left-edge Back swipe')
        edge('forward', -112)
        wait_for(lambda: at('Fieldwork'), 'right-edge Forward swipe')
        capture('files-nav-after')
        # Leave a real window with usable history behind the shell layer.
        qs = desktop.settings.quick_settings
        qs.toggle_native(desktop.layers, next(iter(desktop.layers.sizes)), WIDTH - 135)
        pump(2, qs.is_open, 'Quick Settings')
        qs.open_subarea('keyboard')
        pump(.6)
        send('point 0 0.86 0.13')
        pump(.15)
        capture('keyboard')
        send('axis begin -54')
        send('axis update -55')
        pump(.15)
        capture('keyboard-back-cue')
        assert qs.view == 'keyboard'
        send('axis stop')
        pump(2, lambda: qs.view == 'main', 'Back to Quick Settings')
        pump(.4)
        capture('quick-settings')
        # The same pointer now rests on the first slider. It keeps that drag.
        send('axis begin 120')
        send('axis stop')
        pump(.25)
        assert qs.view == 'main'
        send('point 0 0.86 0.235')
        pump(.1)
        send('axis begin 120')
        pump(.15)
        capture('keyboard-forward-cue')
        send('axis stop')
        pump(2, lambda: qs.view == 'keyboard', 'Forward to Keyboard')
        pump(.4)
        send('axis begin -120')
        send('axis update 80')
        send('axis stop')
        pump(.3)
        assert qs.view == 'keyboard', 'a reversed swipe navigated'
        # Touch starts at the edge of the 372-unit card, inside a full-screen overlay.
        for x, step, expected in [(1072, 15, 'main'), (1420, -15, 'keyboard')]:
            send(f'down 4 {x / WIDTH} 0.235')
            for i in range(1, 9):
                pump(.02)
                send(f'move 4 {(x + step * i) / WIDTH} 0.235')
            pump(.08)
            send('up 4')
            pump(2, lambda: qs.view == expected, f'card edge to {expected}')
            pump(.4)
        send('point 0 0.84 0.22')
        pump(.15)
        send('button back')
        pump(2, lambda: qs.view == 'main', 'mouse Back to Quick Settings')
        send('button back')
        pump(.25)
        assert qs.is_open() and qs.view == 'main' and at('Fieldwork')
        qs.hide()
        pump(.4)
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as channel:
            channel.connect(str(runtime / 'lumen-tablet.sock'))
            channel.sendall(b'{"cmd":"set_tablet_mode","enabled":true,"has_touch":true}\n')
        pump(4, lambda: desktop.layers.tablet.output, 'tablet mode')

        # The display rotates the raw touchscreen, including an exact zero
        # that becomes the right edge. Stay over wallpaper even in portrait.
        def display(transform, size):
            subprocess.run(['wlr-randr', '--output', 'HEADLESS-1', '--transform', transform], check=True)
            portrait = transform.endswith(('90', '270'))
            width, height = size[::-1] if portrait else size
            pump(4, lambda: desktop.layers.sizes.get('HEADLESS-1') == (width, height), transform)
            pump(.4)
            def raw(x, y):
                u, v = x / width, y / height
                if transform.startswith('flipped'):
                    u = 1 - u
                if transform.endswith('90'):
                    u, v = v, 1 - u
                elif transform.endswith('180'):
                    u, v = 1 - u, 1 - v
                elif transform.endswith('270'):
                    u, v = 1 - v, u
                return f'{u} {v}'

            window = active_files()
            assert window, transform
            y = height - 160 if portrait else height // 2
            if portrait and window['y'] + window['height'] > y:
                y = 90
            return width, y, raw, window

        for transform in ('normal', '90', '180', '270', 'flipped', 'flipped-90',
                          'flipped-180', 'flipped-270'):
            width, y, raw, window = display(transform, (WIDTH, HEIGHT))
            for side, place in [(-1, 'Projects'), (1, 'Fieldwork')]:
                inset = 36 if (side < 0) == transform.startswith('flipped') else 0
                x = inset if side < 0 else width - inset
                assert not (window['x'] <= x < window['x'] + window['width'] and
                            window['y'] <= y < window['y'] + window['height']), (transform, window)
                send(f'down 5 {raw(x, y)}')
                pump(.21)
                for i in range(1, 9):
                    send(f'move 5 {raw(x - side * 16 * i, y + i * 2)}')
                    pump(.012)
                if transform == '90':
                    pump(.1)
                    capture(f'portrait-{place}')
                send('up 5')
                wait_for(lambda: at(place), f'{transform} display edge to {place}')
        print('Files screen navigation over wallpaper retained focus in all eight transforms')
        # On the scaled convertible, start over a different app. The first
        # inward sample can be oblique while the finger settles on the glass.
        subprocess.run(['wlr-randr', '--output', 'HEADLESS-1', '--custom-mode', '1920x1200',
                        '--scale', '1.5', '--transform', 'normal'], check=True)
        pump(4, lambda: desktop.layers.sizes.get('HEADLESS-1') == (1280, 800), 'scaled display')
        probe, presses = background_probe('LumenFiles')
        for transform in ('normal', '90', '180', '270'):
            width, y, raw, window = display(transform, (1280, 800))
            for side, place in [(-1, 'Projects'), (1, 'Fieldwork')]:
                x = 0 if side < 0 else width
                assert not (window['x'] <= min(x, width - 1) < window['x'] + window['width'] and
                            window['y'] <= y < window['y'] + window['height']), (transform, window)
                send(f'down 5 {raw(x, y)}')
                pump(.1)
                send(f'move 5 {raw(x - side * 9, y + 7)}')
                pump(.05)
                send(f'move 5 {raw(x - side * 96, y + 12)}')
                pump(.15)
                if transform in ('90', 'normal') or probe.is_active():
                    capture(f'background-{transform}-{place}')
                assert not probe.is_active() and not presses, (transform, place, presses)
                front = active_files()
                assert front and front['width'] == window['width'], (transform, window, front)
                assert not at(place), 'screen swipe navigated before release'
                send('up 5')
                wait_for(lambda: at(place), f'{transform} over background app to {place}')
                pump(.15)
        send(f'down 5 {raw(x, y)}')
        pump(.05)
        send('up 5')
        pump(3, lambda: probe.is_active() and presses, 'right edge tap reaches background')
        assert len(presses) == 1
        probe.destroy()
        print('Files kept focus across both edges over a background app at 150% in all rotations')
        print('Quick Settings: Keyboard, slider, reversal, inset edges and window isolation passed')
        print('Files navigation: horizontal touchpad, side buttons, 44 px edge starts, threshold and short-swipe cancellation passed')
    finally:
        device.close()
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

    def tap(x, y, *, settle=.4):
        finger('down', x, y)
        pump(.05)
        finger('up')
        pump(settle)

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

        # Held still and lifted, the same item opens its menu.
        finger('down', *field)
        pump(.65)
        held = capture('held')
        finger('up')
        pump(.5)
        assert changed(held, capture('menu-hold')), 'no menu after a hold'
        tap(x + 700, y + 600)
        closed = capture('menu-closed')
        assert not changed(held, closed), 'the menu stayed'
        finger('down', field[0] - 60, field[1])
        pump(.03)
        finger('down', field[0] + 60, field[1], 1)
        pump(.08)
        finger('up')
        pump(.03)
        finger('up', touch_id=1)
        pump(.5)
        assert not changed(closed, capture('two-finger-tap')), 'a two-finger tap opened a menu'

        # One finger still scrolls when it does not rest first.
        drag((x + 400, y + 560), (x + 400, y + 330), held=.02)
        assert changed(held, capture('scrolled')), 'the list stayed'
        assert log('Files').count('FilesDrop: ') == 1, 'a drag without a hold must scroll'
        # The grid and columns use the same gesture, with their own hit testing.
        for key, mode, name, source, folder in [
            ('2', 'grid', 'Afterglow.png', (x + 275, y + 250), (x + 575, y + 150)),
            ('3', 'columns', 'Project Brief.md', (x + 280, y + 312), (x + 250, y + 210)),
        ]:
            subprocess.run(['wtype', '-M', 'ctrl', '-k', key, '-m', 'ctrl'], check=True)
            pump(5, lambda: f'FilesView: {mode}' in log('Files'), mode)
            pump(.45)
            drag(source, folder, shot=f'{mode}-drag-to-folder')
            pump(4, lambda: (studio / 'Notes' / name).exists(), f'{mode} file to arrive')
            pump(4, lambda: not (studio / name).exists(), f'{mode} file to leave')
        print('Touch: header move, refusal, menus, scrolling, and hold-to-drop in all Files views passed')

    def files_scroll():
        studio = Path('/tmp/Studio')
        desktop.open('Files')
        pump(10, lambda: (window('LumenFiles') or {}).get('active'), 'Files')
        pump(5, lambda: 'Studio, 8 items' in log('Files'), 'the short folder')
        w = window('LumenFiles')
        x, y = w['x'], w['y']
        box = (x + 240, y + 210, x + 435, y + 510)

        def count(marker):
            return log('Files').count(marker)

        def swipe(start, label, pair=False):
            presses = count('FilesPress: primary')
            before = capture(f'{label}-before')
            finger('down', *start)
            if pair:
                finger('down', start[0] + 35, start[1], touch_id=1)
            pump(.20)  # Past the usual AppKit click delay, short of a hold.
            for step in range(1, 16):
                sy = start[1] - 10 * step
                finger('move', start[0], sy)
                if pair:
                    finger('move', start[0] + 35, sy, touch_id=1)
                pump(.012)
            pump(.14)
            finger('up')
            if pair:
                finger('up', touch_id=1)
            pump(.3)
            after = capture(f'{label}-after')
            diff = ImageChops.difference(before.crop(box), after.crop(box)).convert('L')
            assert sum(diff.histogram()[16:]) > 1000, f'{label} did not scroll'
            assert count('FilesPress: primary') == presses, f'{label} sent a primary press'

        views = [
            ('1', 'list', (x + 290, y + 368), (x + 200, y + 415)),
            ('2', 'grid', (x + 275, y + 250), (x + 200, y + 415)),
            ('3', 'columns', (x + 280, y + 320), (x + 490, y + 415)),
        ]

        def switch_view(key, mode):
            marker = f'FilesView: {mode}'
            previous = count(marker)
            subprocess.run(['wtype', '-M', 'ctrl', '-k', key, '-m', 'ctrl'], check=True)
            pump(5, lambda: count(marker) == previous + 1, mode)
            pump(.4)

        for key, mode, item, _ in views:
            switch_view(key, mode)
            presses = count('FilesPress: primary')
            drops = count('FilesDrop:')
            drag(item, (item[0], item[1] - 145), held=.20)
            assert count('FilesPress: primary') == presses, f'{mode} short-folder swipe sent a press'
            assert count('FilesDrop:') == drops, f'{mode} short-folder swipe moved a file'
            tap(*item)
            assert count('FilesPress: primary') == presses + 1, f'{mode} short-folder tap was lost'
            print(f'Files {mode}: short-folder swipe suppressed and tap delivered', flush=True)

        for i in range(80):
            (studio / f'Sample {i:02}.txt').write_text('sample')
        pump(5, lambda: 'Studio, 88 items' in log('Files'), 'the added files')
        for key, mode, item, empty in views:
            switch_view(key, mode)
            presses = count('FilesPress: primary')
            finger('down', *item)
            pump(.18)
            assert count('FilesPress: primary') == presses, f'{mode} pressed before tap release'
            finger('up')
            pump(2, lambda: count('FilesPress: primary') == presses + 1, f'{mode} tap')
            pump(.4)
            menus = count('FilesContextMenu: open')
            finger('down', *item)
            pump(.62)
            assert count('FilesContextMenu: open') == menus, f'{mode} opened the menu before release'
            finger('up')
            pump(2, lambda: count('FilesContextMenu: open') == menus + 1, f'{mode} hold menu')
            subprocess.run(['wtype', '-k', 'Escape'], check=True)
            pump(.45)
            swipe(item, mode)
            swipe(empty, f'{mode}-blank')
            swipe(item, f'{mode}-pair', pair=True)
            assert count('FilesContextMenu: open') == menus + 1, f'{mode} swipe opened a menu'

            # A mouse still delivers its press while the button is down.
            ready = runtime / 'pointer-ready'
            ready.unlink(missing_ok=True)
            with subprocess.Popen([sys.executable, '/desktop/pointer.py'],
                                  stdin=subprocess.PIPE, text=True) as pointer:
                pump(3, ready.exists, 'the virtual mouse')
                px, py = item
                pointer.stdin.write(f'{round(px * 1600 / WIDTH)} {round(py * 1000 / HEIGHT)}\n')
                pointer.stdin.flush()
                pump(.12)
                presses = count('FilesPress: primary')
                pointer.stdin.write('down\n')
                pointer.stdin.flush()
                pump(2, lambda: count('FilesPress: primary') == presses + 1, f'{mode} mouse press')
                pointer.stdin.write('up\n')
                pointer.stdin.flush()
                pump(.15)
            print(f'Files {mode}: tap, hold menu, one- and two-finger scroll, mouse press', flush=True)

    def editor_selection():
        note = Path('/tmp/Survey.md')
        numbered = sys.argv[2] == 'editor-numbered'
        if numbered:
            note.write_text("""# Summary

|Team|Where|Keep|
|---|---|---|
|1|north|yes|
|2|south|no|

**To find the sample results:**
1. Change **All examples** at the top to Alpha.
2. Scroll past **Options**. I do not see the recent changes in this section of the list, so they may be further down.
3. If you find entries named Alpha or Beta, select only those two.
""")
        else:
            note.write_text(('**Survey** begins beside the old boathouse with a view of the lake and the pines. '
                             'The crew followed the shore past the breakwater and left a marker by the trail. '
                             'They returned before sunset and wrote down the water level.\n\n') * 18)
        desktop.open('Editor', args=[str(note)])
        pump(10, lambda: (window('LumenEditor') or {}).get('active'), 'Editor')
        pump(.8)
        w = window('LumenEditor')
        x, y = w['x'], w['y']
        finger('down', x + 310, y + 180)
        finger('down', x + 510, y + 180, 1)
        screen.send(f'spread 0 {(x + 275) / WIDTH} {(y + 180) / HEIGHT} '
                    f'{(x + 545) / WIDTH} {(y + 180) / HEIGHT}'.encode())
        finger('up')
        finger('up', touch_id=1)
        pump(.8)
        capture('editor-135')

        def overlay_rows(image):
            # Lens and toolbar each have a wide blue outline. Selection fill and
            # handles alone cannot satisfy this check.
            rows = []
            pixels = image.load()
            for row in range(y + 95, y + w['height'] - 8):
                outline = []
                for col in range(x + 4, x + w['width'] - 4):
                    r, g, b = pixels[col, row]
                    if r < 100 and g < 160 and b > 180:
                        outline.append(col)
                if len(outline) > 100:
                    rows.append((row, outline[0]))
            return rows

        if numbered:
            for name, word, handle, points in (
                ('hold', (300, 420), None, ((510, 420), (480, 454), (340, 487))),
                ('handle', (285, 454), (247, 480), ((480, 480), (510, 446), (145, 446))),
            ):
                start = (x + word[0], y + word[1])
                if handle:
                    tap(x + 350, y + 521)  # Clear the preceding selection outside its range.
                    drag(start)
                    start = (x + handle[0], y + handle[1])
                finger('down', *start)
                pump(.05 if handle else .7)
                for step, (px, py) in enumerate(points, 1):
                    end = (x + px, y + py)
                    glide([start, end], steps=30)
                    pump(.4)
                    assert overlay_rows(capture(f'numbered-{name}-{step}')), (name, step)
                    start = end
                finger('up')
                pump(.5)
                rows = overlay_rows(capture(f'numbered-{name}-actions'))
                assert rows and 35 <= rows[-1][0] - rows[0][0] <= 50, name
                tap(rows[0][1] + 75, (rows[0][0] + rows[-1][0]) / 2)
                copied = subprocess.check_output(['wl-paste', '--no-newline'], stdin=subprocess.DEVNULL,
                                                 text=True, timeout=3)
                assert 'examples at the top to Alpha.\n2. Scroll past Options' in copied, repr(copied)
            print('Touch: paused hold and handle drags across numbered Markdown at 135% passed')
            return

        drag((x + 210, y + 127))
        capture('editor-word')
        drag((x + 258, y + 157), (x + 460, y + 219), held=.05, shot='editor-multiline-lens')
        assert overlay_rows(capture('editor-multiline-actions')), 'no actions across wrapped lines'

        # Move well past the text viewport and leave the finger there while
        # the document scrolls. The moving end must follow the visible text.
        drag((x + 461, y + 225), (x + 210, y + 720), held=.05, shot='editor-edge-lens')
        lens = Image.open(OUT / 'editor-edge-lens.png').convert('RGB')
        assert overlay_rows(lens), 'magnifier disappeared during edge scrolling'
        rows = overlay_rows(capture('editor-edge-actions'))
        assert rows and 35 <= rows[-1][0] - rows[0][0] <= 50, 'editing toolbar is missing or clipped'
        tap(rows[0][1] + 75, (rows[0][0] + rows[-1][0]) / 2)
        copied = subprocess.check_output(['wl-paste', '--no-newline'], stdin=subprocess.DEVNULL,
                                         text=True, timeout=3)
        assert copied.startswith('begins beside the old boathouse') and len(copied) > 250, repr(copied)
        print('Touch: Formatted Markdown at 135%, wrapped handle drag, edge scrolling, lens and Copy passed')

    def glides():
        note = Path('/tmp/Note.txt')
        note.write_text('')
        desktop.open('Editor', args=[str(note)])
        pump(10, lambda: (window('LumenEditor') or {}).get('active'), 'Editor')
        pump(3, lambda: desktop.osk.active_app == 'LumenEditor', 'the focused Wayland app')
        # The keyboard is asked to come at a touch: beside the keys of a laptop it otherwise waits.
        desktop.osk.set_preference('osk.activation', 'touch')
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
        for speed in (4.2, 2, 5):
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
        # The third swipe and its separator must disappear as one native edit.
        capture('editor-before-undo')
        tap(1250, 709)
        pump(.4)
        capture('editor-after-undo')
        # End a glided word with two quick Space taps, then start a sentence.
        finger('down', *path[0])
        glide(path)
        finger('up')
        pump(.4)
        tap(720, 865, settle=.1)
        tap(720, 865)
        capture('editor-glide-period')
        # A tapped key, then a shortcut, and what the app itself wrote down.
        tap(755, 761)
        capture('glided')
        desktop.osk.handle_modifier('ctrl')
        desktop.osk.handle_key('s')
        pump(4, lambda: note.read_text().strip(), 'Editor to save')
        assert note.read_text().strip() == 'Hello hello hello. H', repr(note.read_text())
        print('Touch: keyboard on a tap, long and slow glides, undo, double-space period and shortcut passed')

        # Leave the keyboard up and extend from the first word through the second.
        w = window('LumenEditor')
        x, y = w['x'], w['y']
        drag((x+84, y+74), (x+153, y+74), shot='editor-lens')
        capture('editor-actions')
        tap(x+105, y+30)  # Copy, with Cut, Select All and More beside it
        copied = subprocess.check_output(['wl-paste', '--no-newline'], stdin=subprocess.DEVNULL, text=True, timeout=3)
        assert copied == 'Hello hello', repr(copied)
        assert desktop.osk.visible, 'selection dismissed the keyboard'
        print('Touch: Editor magnifier, selection and Copy with the keyboard open passed')

        # The compositor keeps a finger's coordinates relative to the surface
        # at touch-down. Twenty samples must move the keyboard only once.
        import dock_place
        desktop.preferences.update('dodge', 0)
        prefs = desktop.osk.prefs

        def position():
            return prefs['float_x'], prefs['float_y']

        def floating(x, y):
            desktop.osk.dispatch_native(dict(kind='oskSetFloat', floating=True, x=x, y=y))
            pump(.6)

        floating(300, 180)
        capture('floating-start')
        # 468 by 278, handle ten points above its lower edge.
        grab = (300 + 234, dock_place.PANEL + 180 + 268)
        drag(grab, (grab[0] + 100, grab[1] + 60), held=.05)
        assert position() == (400, 240), position()
        capture('floating-moved')
        drag((grab[0] + 100, grab[1] + 60), (WIDTH - 1, HEIGHT - 1), held=.05)
        bottom = HEIGHT - dock_place.depth(desktop.preferences.size) - dock_place.MARGIN - 8
        corner = (WIDTH - 468 - 8, bottom - dock_place.PANEL - 278)
        assert position() == corner, (position(), corner)
        capture('floating-corner')

        # Reopen with an actual runaway position, then make the keyboard taller.
        # Its handle must still be usable above the Dock.
        desktop.osk.dispatch_native(dict(kind='oskSetFloat', floating=False))
        pump(.5)
        floating(10275, 60241)
        desktop.osk.dispatch_native(dict(kind='oskToggleModifiers'))
        pump(.6)
        capture('floating-recovered')
        drag((corner[0] + 234, bottom - 10), (1, 1), held=.05)
        assert position() == (8, 8), position()
        print('Touch: floating keyboard tracks the finger, stays inside the Dock and recovers off-screen positions')

    def background_probe(app):
        probe = Gtk.Window(title='Background touch probe')
        probe.set_decorated(False)
        check = Gtk.EventBox()
        presses = []
        check.connect('button-press-event', lambda *_: presses.append(True) or True)
        check.add(Gtk.Label(label='Background window'))
        probe.add(check)
        probe.maximize()
        probe.show_all()
        pump(5, lambda: probe.is_maximized() and probe.is_active(), 'background app')
        target = next(w for w in desktop.switcher.live_windows if w['app_id'] == app)
        assert desktop.switcher.focus_view(target['id'])
        pump(5, lambda: window(app)['active'] and not probe.is_active(), f'{app} above the probe')
        pump(.5)
        return probe, presses

    def tablet_edges():
        desktop.osk.set_preference('osk.activation', 'manual')
        desktop.settings.show()
        pump(8, lambda: (window('LumenSettings') or {}).get('active'), 'Settings')
        pump(.8)
        w = window('LumenSettings')
        assert w['x'] > 32
        # Compare the page heading, away from focus and button feedback.
        def heading(name):
            pump(.35)
            page = window('LumenSettings')
            title = capture(name).crop((page['x'] + 240, page['y'] + 54,
                                        page['x'] + 510, page['y'] + 108))
            # The usable area and the heading inset change with the keyboard.
            ink = title.convert('L').point(lambda v: 255 if v < 126 else 0)
            assert ink.getbbox(), name
            return ink.crop(ink.getbbox())
        network = heading('network')
        tap(w['x'] + 90, w['y'] + 304)
        casting = heading('casting')
        assert ImageChops.difference(network, casting).getbbox()
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as channel:
            channel.connect(str(runtime / 'lumen-tablet.sock'))
            channel.sendall(b'{"cmd":"set_tablet_mode","enabled":true,"has_touch":true}\n')
        pump(4, lambda: desktop.layers.tablet.output, 'bottom handle')
        pump(.6)
        start = (5, 400)
        end = (156, 400)
        right = (WIDTH - 5, 400)
        left = (WIDTH - 156, 400)
        def expect(name, image):
            actual = heading(name)
            assert actual.size == image.size and not ImageChops.difference(actual, image).getbbox(), name
        drag(start, end, start, held=.03)
        expect('cancel', casting)
        finger('down', *start)
        glide([start, end])
        finger('cancel')
        expect('interrupted', casting)
        assert window('LumenSettings')['active']
        desktop.osk.show()
        pump(.8)
        keyboard = capture('keyboard')
        drag(start, end, start, held=.03)
        assert desktop.osk.visible
        expect('dismiss-reversed', casting)
        drag(start, end, held=.03, shot='hide-keyboard-cue')
        cue = Image.open(OUT / 'hide-keyboard-cue.png').convert('RGB')
        patch = (0, HEIGHT - 280, 240, HEIGHT - 80)
        diff = ImageChops.difference(cue.crop(patch), keyboard.crop(patch)).convert('L')
        assert sum(diff.histogram()[32:]) > 500, 'no keyboard dismissal cue'
        assert not desktop.osk.visible
        expect('dismiss', casting)
        drag(start, end, held=.03, shot='screen-back-cue')
        expect('screen-back', network)
        drag(right, left, held=.03)
        expect('screen-forward', casting)
        desktop.osk.set_preference('osk.backBoth', True)
        pump(.3)
        drag(right, left, held=.03)
        expect('either-edge', network)
        desktop.osk.set_preference('osk.backBoth', False)
        # A maximized app behind Settings must see an ordinary tap exactly
        # once, but no touch or focus change during a reserved edge swipe.
        probe, presses = background_probe('LumenSettings')
        drag(right, left, right, held=.21)
        expect('background-reversal', network)
        drag(right, left, held=.21, shot='background-forward-cue')
        expect('background-forward', casting)
        drag(start, end, held=.21, shot='background-back-cue')
        expect('background-back', network)
        assert not presses and window('LumenSettings')['active']
        tap(*start)
        pump(4, lambda: probe.is_active() and presses, 'tap reaches background app')
        assert len(presses) == 1
        settings = next(w for w in desktop.switcher.live_windows if w['app_id'] == 'LumenSettings')
        assert desktop.switcher.focus_view(settings['id'])
        pump(4, lambda: window('LumenSettings')['active'] and not probe.is_active(), 'Settings in front')
        finger('down', *start)
        finger('move', start[0] + 9, start[1] + 7)
        pump(.05)
        assert len(presses) == 1
        finger('move', start[0] + 9, start[1] + 50)
        pump(3, lambda: probe.is_active() and len(presses) == 2, 'vertical drag reaches background')
        finger('up')
        probe.destroy()
        print('Tablet screen navigation, dismiss, reversal, background app, tap and both edges passed')

    def tablet_handle():
        desktop.osk.set_preference('osk.activation', 'manual')
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as channel:
            channel.connect(str(runtime / 'lumen-tablet.sock'))
            channel.sendall(b'{"cmd":"set_tablet_mode","enabled":true,"has_touch":true}\n')
        pump(4, lambda: desktop.layers.tablet.output == 'HEADLESS-1', 'bottom handle')
        desktop.settings.show()
        pump(8, lambda: (window('LumenSettings') or {}).get('active'), 'Settings')
        desktop.open('Controls')
        pump(8, lambda: (window('Gallery') or {}).get('active'), 'Controls')

        for transform in ('normal', '90', '180', '270'):
            subprocess.run(['wlr-randr', '--output', 'HEADLESS-1', '--transform', transform], check=True)
            width, height = (HEIGHT, WIDTH) if transform in ('90', '270') else (WIDTH, HEIGHT)
            pump(4, lambda: desktop.layers.sizes.get('HEADLESS-1') == (width, height),
                 f'{transform} output size')
            pump(.6)

            def contact(kind, x=0, y=0, touch_id=0):
                # The mapped touchscreen supplies unrotated sensor coordinates.
                u, v = x / width, y / height
                raw_x, raw_y = {
                    'normal': (u, v), '90': (v, 1 - u),
                    '180': (1 - u, 1 - v), '270': (1 - v, u),
                }[transform]
                screen.send(f'{kind} {touch_id} {raw_x} {raw_y}'.encode())

            middle, bottom = width // 2, height if transform in ('90', '270') else height - 10

            def stroke(dx=0, dy=0, pause=0, reverse=None, second=False, drift=False, cancel=False):
                contact('down', middle, bottom)
                pump(.04)
                for i in range(1, 13):
                    contact('move', middle + dx * i / 12, bottom + dy * i / 12)
                    pump(.008)
                if second:
                    contact('down', middle + 12, bottom, touch_id=1)
                pump(pause)
                if reverse is not None:
                    contact('move', middle + dx * reverse, bottom + dy * reverse)
                    pump(.03)
                if drift:
                    contact('move', middle + dx + 6, bottom + dy)
                    pump(.03)
                assert not desktop.switcher.overview.is_open, f'{transform}: opened before release'
                contact('cancel' if cancel else 'up')
                if second:
                    contact('up', touch_id=1)

            def overview(name):
                pump(4, lambda: desktop.switcher.overview.is_open, f'{transform}: {name}')
                pump(.4)
                capture(f'tablet-{transform}-{name}')
                desktop.switcher.overview.send_cmd({'cmd': 'close'})
                pump(4, lambda: not desktop.switcher.overview.is_open, 'Overview to close')
                pump(.4)

            if transform == 'normal':
                # Inspect the actual scene during one continuous gesture. In
                # particular, holding still must not open or focus anything.
                before = capture('handle-rest')
                contact('down', middle, bottom)
                pump(.04)
                contact('move', middle, bottom - 130)
                pump(.45)
                held = capture('handle-overview')
                assert not desktop.switcher.overview.is_open
                assert window('Gallery')['active']
                contact('move', middle, bottom - 24)
                pump(.16)
                retreat = capture('handle-retreat')
                contact('move', middle, bottom)
                pump(.12)
                contact('up')
                pump(.35)
                restored = capture('handle-cancelled')
                if os.environ.get('LUMEN_REDUCED_MOTION') != '1':
                    assert changed(before, held) and changed(held, retreat), 'windows did not track drag'
                else:
                    assert not changed(before, held), 'windows moved under Reduce Motion'
                assert not changed(before, restored), 'cancel left the preview on screen'
                assert window('Gallery')['active'] and not desktop.switcher.overview.is_open

            stroke(160)
            pump(4, lambda: (window('LumenSettings') or {}).get('active'), f'{transform}: previous window')
            stroke(-160)
            pump(4, lambda: (window('Gallery') or {}).get('active'), f'{transform}: next window')
            contact('down', middle, bottom)
            pump(.05)
            contact('up')
            overview('tap-overview')
            for attempt in ({'dy': -20}, {'dy': -130, 'reverse': 0},
                            {'dy': -130, 'pause': .4, 'reverse': .5},
                            {'dx': 160, 'reverse': .5}, {'dx': -160, 'reverse': -.5},
                            {'dy': -130, 'pause': .4, 'cancel': True},
                            {'dy': -130, 'second': True, 'pause': .4}):
                stroke(**attempt)
                pump(.35)
                assert (window('Gallery') or {}).get('active'), (transform, attempt)
                assert not desktop.switcher.overview.is_open, (transform, attempt)
            stroke(dy=-130, pause=.4)
            overview('held-overview')
            stroke(dy=-130, pause=.4, drift=True)
            overview('drift-overview')
            stroke(dy=-130)
            pump(4, lambda: sum(w.get('minimized', False) for w in desktop.switcher.live_windows) == 2,
                 f'{transform}: desktop')
            pump(.4)
            capture(f'tablet-{transform}-home')
            if transform == 'normal':
                contact('down', middle, bottom)
                pump(.04)
                contact('move', middle, bottom - 130)
                pump(.15)
                capture('handle-apps')
                assert desktop.layers.launcher.search is None
                contact('move', middle, bottom)
                contact('up')
                pump(.2)
                assert desktop.layers.launcher.search is None
            stroke(dy=-130)
            pump(4, lambda: desktop.layers.launcher.search is not None, f'{transform}: All Apps')
            pump(.4)
            capture(f'tablet-{transform}-all-apps')
            subprocess.run(['wtype', '-k', 'Escape'], check=True)
            pump(4, lambda: desktop.layers.launcher.search is None, 'All Apps to close')
            for app in ('LumenSettings', 'Gallery'):
                w = next(w for w in desktop.switcher.live_windows if w['app_id'] == app)
                assert desktop.switcher.focus_view(w['id'])
                pump(4, lambda: (window(app) or {}).get('active'), f'{app} restored')
            print(f'Tablet handle {transform}: switch, tap, cancellation, held Overview, Home and All Apps passed')

    def tablet_dock():
        import dock_place

        def tablet_mode(enabled):
            with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as compositor:
                compositor.connect(str(runtime / 'lumen-tablet.sock'))
                compositor.sendall(json.dumps(dict(cmd='set_tablet_mode', enabled=enabled, has_touch=True)).encode() + b'\n')
            pump(3, lambda: desktop.osk.as_tablet() == enabled, 'tablet state')

        def region(box):
            x, y, w, h = box
            return subprocess.check_output(['grim', '-t', 'ppm', '-g', f'{x},{y} {w}x{h}', '-']).split(b'\n', 3)[-1]

        probe = Gtk.Window(title='Tablet Dock test')
        probe.set_decorated(False)
        check = Gtk.EventBox()
        outside = []
        check.connect('button-press-event', lambda *_: outside.append(True) or True)
        probe.add(check)
        probe.maximize()
        probe.show_all()
        desktop.osk.set_preference('osk.activation', 'manual')
        desktop.preferences.update('dodge', 1)
        desktop.preferences.update('position', 1)
        desktop.preferences.update('tabletDock', 0)
        pump(3, lambda: probe.is_maximized() and probe.get_allocated_height() > HEIGHT - 90,
             'maximized window with the desktop Dock hidden')
        desktop_height = probe.get_allocated_height()
        capture('tablet-dock-unfolded')
        tablet_mode(True)
        pump(3, lambda: probe.get_allocated_height() < desktop_height, 'fixed Dock after folding')
        fixed_height = probe.get_allocated_height()
        capture('tablet-dock-folded-fixed')
        desktop.preferences.update('tabletDock', 2)
        pump(3, lambda: probe.get_allocated_height() == desktop_height, 'desktop Dock override')
        geometry = {
            'bottom': ((WIDTH // 2, HEIGHT - 12), (0, -55), (320, HEIGHT - 80, 800, 45)),
            'left': ((12, (36 + HEIGHT) // 2), (55, 0), (0, 40, 64, 350)),
            'right': ((WIDTH - 12, (36 + HEIGHT) // 2), (-55, 0), (WIDTH - 64, 40, 64, 350)),
        }
        for place, ((x, y), (dx, dy), box) in geometry.items():
            desktop.preferences.update('position', dock_place.POSITIONS.index(place))
            pump(.65)
            hidden = region(box)
            work_area = probe.get_allocated_width(), probe.get_allocated_height()
            capture(f'tablet-dock-{place}-handle')

            tap(x, y)
            pump(3, lambda: region(box) != hidden, f'{place} Dock to open by tap')
            capture(f'tablet-dock-{place}-open')
            assert (probe.get_allocated_width(), probe.get_allocated_height()) == work_area
            tap(WIDTH // 2, HEIGHT // 2)
            pump(3, lambda: region(box) == hidden, f'{place} Dock to dismiss outside')

            drag((x, y), (x + dx, y + dy), held=.05)
            pump(3, lambda: region(box) != hidden, f'{place} Dock to open by pull')
            # Start on Dock chrome away from the icons and move toward its edge.
            close = (x + dx * .8, y + dy * .8)
            drag(close, (x - dx * .1, y - dy * .1), held=.05)
            pump(3, lambda: region(box) == hidden, f'{place} Dock to dismiss by swipe')

        assert outside, 'Outside taps must reach the app'
        desktop.preferences.update('position', 0)
        pump(.5)
        box = geometry['bottom'][2]
        hidden = region(box)
        tap(WIDTH // 2, HEIGHT - 12)
        pump(3, lambda: region(box) != hidden, 'Dock before launch')
        # The keyboard shortcut focuses All Apps, the first Dock item.
        desktop.launcher.focus_request.touch()
        pump(.5)
        subprocess.run(['wtype', '-k', 'Return'], check=True)
        pump(.7)
        subprocess.run(['wtype', '-k', 'Escape'], check=True)
        pump(3, lambda: region(box) == hidden, 'Dock to dismiss when opening All Apps')
        desktop.preferences.update('tabletDock', 1)
        pump(.6)
        fixed = probe.get_allocated_height()
        assert fixed < work_area[1]
        desktop.preferences.update('tabletDock', 2)
        pump(.5)
        desktop.osk.show(manual=True)
        pump(4, lambda: desktop.osk.visible and probe.get_allocated_height() < work_area[1], 'docked keyboard')
        pump(.5)
        bottom = HEIGHT - (work_area[1] - probe.get_allocated_height())
        box = 320, bottom - 82, 800, 40
        hidden = region(box)
        capture('tablet-dock-keyboard-handle')
        tap(WIDTH // 2, bottom - 12)
        pump(3, lambda: region(box) != hidden, 'Dock above the docked keyboard')
        capture('tablet-dock-keyboard-open')
        desktop.preferences.update('position', 1)
        desktop.preferences.update('tabletDock', 0)
        pump(3, lambda: probe.get_allocated_height() == work_area[1] - (HEIGHT - bottom) - 24 - 60,
             'compact fixed Dock above the docked keyboard')
        capture('tablet-dock-keyboard-compact')
        # Simulate a keyboard that leaves too little room for a full row.
        desktop.layers.launcher.dispatch(dict(kind='launcherDockKeyboard',
                                             output='HEADLESS-1', depth=HEIGHT - 130))
        pump(3, lambda: probe.get_allocated_height() == work_area[1] - (HEIGHT - bottom) - 24,
             'All Apps only without reserving another row')
        capture('tablet-dock-keyboard-apps')
        desktop.osk.set_preference('osk.floating', True)
        pump(3, lambda: desktop.osk.visible and probe.get_allocated_height() == fixed_height,
             'regular fixed Dock when the keyboard floats')
        capture('tablet-dock-keyboard-floating')
        desktop.osk.hide(manual=True)
        pump(3, lambda: probe.get_allocated_height() == fixed_height, 'fixed Dock before unfolding')
        tablet_mode(False)
        pump(3, lambda: probe.get_allocated_height() == desktop_height, 'desktop Dock after unfolding')
        assert desktop.preferences.dodge and desktop.preferences.position == 'left'
        print('Tablet Dock: automatic placement, desktop override, handle, compact Dock, '
              'floating keyboard and unfolding passed')

    def menus():
        with (OUT / 'app.log').open('w') as log_file:
            app = subprocess.Popen([
                '/tmp/TouchMenus', '-GSTheme', '/work/build/Lumen.theme',
                '-GSBackend', 'libgnustep-wayland', '-GSSuppressAppIcon', 'YES',
                '-NSInterfaceStyleDefault', 'NSWindows95InterfaceStyle',
                '-NSMenuInterfaceStyle', 'NSWindows95InterfaceStyle',
            ], stdout=log_file, stderr=subprocess.STDOUT)
            try:
                pump(10, lambda: (window('TouchMenus') or {}).get('active'), 'Touch Menus')
                pump(1)
                geometry = window('TouchMenus')
                x, bottom = geometry['x'], geometry['y'] + geometry['height']
                selected = OUT / 'selected'

                def exercise(name, opener, start, end, rows, first_hidden):
                    selected.unlink(missing_ok=True)

                    def snapshot(stage):
                        return capture(f'{name}-{stage}').crop(rows)

                    def idle():
                        assert not selected.exists(), f'{name}: scrolling activated an item'

                    closed = snapshot('closed')
                    tap(*opener)
                    opened = snapshot('open')
                    assert opened.tobytes() != closed.tobytes(), f'{name}: menu did not open'
                    idle()

                    # Move slowly enough to see the list follow the finger before lift.
                    finger('down', *start)
                    pump(.08)
                    for i in range(1, 33):
                        finger('move', start[0], start[1] + (end[1] - start[1]) * i / 32)
                        pump(.026)
                    pump(.25)
                    held = snapshot('drag')
                    assert held.tobytes() != opened.tobytes(), f'{name}: no scrolling while held'
                    idle()
                    finger('up')
                    pump(.22)
                    assert snapshot('released').tobytes() == held.tobytes(), f'{name}: slow release moved the list'
                    idle()

                    finger('down', *start)
                    pump(.08)
                    glide([start, end], steps=7)
                    finger('up')
                    pump(.035)
                    released = snapshot('fling-start')
                    pump(.10)
                    moved = snapshot('fling-moving').tobytes() != released.tobytes()
                    if os.environ.get('LUMEN_REDUCED_MOTION') == '1':
                        assert not moved, f'{name}: coasted under Reduce Motion'
                        # Without coasting it takes another drag to reach rows
                        # that were below the initial viewport.
                        finger('down', *start)
                        pump(.08)
                        glide([start, end], steps=7)
                        finger('up')
                        pump(.2)
                        assert snapshot('drag-again').tobytes() != released.tobytes(), name
                    else:
                        assert moved, f'{name}: no movement after lift'
                        finger('down', *end)
                        pump(.12)
                        stopped = snapshot('fling-stopped')
                        finger('up')
                        pump(.35)
                        assert snapshot('stop-released').tobytes() == stopped.tobytes(), f'{name}: stop changed the menu'
                    idle()

                    tap(*end)
                    assert selected.is_file(), f'{name}: subsequent tap did not activate a row'
                    index = int(selected.read_text())
                    assert index >= first_hidden, f'{name}: tapped an early item after scrolling ({index})'
                    capture(f'{name}-selected')
                    print(f'{name}: dragged, flicked and picked item {index}', flush=True)

                # Keep each crop inside its scrolling rows and away from the search field.
                exercise('global-menu', (199, 18), (213, 769), (213, 650),
                         (167, 75, 285, 243), first_hidden=29)
                exercise('dropdown', (x + 120, bottom - 216),
                         (x + 100, bottom - 52), (x + 100, bottom - 137),
                         (x + 46, bottom - 150, x + 150, bottom - 34), first_hidden=8)
            finally:
                app.terminate()
                app.wait(timeout=5)

    def panel_pull():
        qs = desktop.settings.quick_settings
        alerts = desktop.notifications
        if (os.getenv('LUMEN_TEST_APPEARANCE') == 'dark'
                and desktop.settings.appearance.effective_scheme() != 'dark'):
            desktop.toggle_scheme()
            pump(.6)

        calendar = desktop.clock_popover
        # Clock text, transient indicators and the keyboard move the targets.
        gi.require_version('Atspi', '2.0')
        from gi.repository import Atspi
        Atspi.init()
        targets = {}

        def children(node):
            return (node.get_child_at_index(i) for i in range(node.get_child_count()))

        def locate():
            for app in children(Atspi.get_desktop(0)):
                if app.get_name() != 'LumenShell':
                    continue
                app.clear_cache()
                stack = [app]
                while stack:
                    node = stack.pop()
                    name = (node.get_name() or '').split(',')[0]
                    if name in ('Quick Settings', 'Notifications', 'Date and time'):
                        box = node.get_extents(Atspi.CoordType.WINDOW)
                        if box.width > 0:
                            targets[name] = box.x + box.width // 2
                    stack.extend(children(node))
            return len(targets) == 3

        pump(5, locate, 'the status pill, bell and clock in the accessibility tree')
        quick, bell = targets['Quick Settings'], targets['Notifications']
        print('Panel targets', targets, flush=True)
        # Let the initial wallpaper replace the plain start-up background.
        pump(1)
        crop = (WIDTH - 480, 36, WIDTH, 410)
        before = capture('panel-before').crop(crop)

        def closed():
            return not qs.is_open() and not alerts.history and not calendar.is_open()

        def preview(name, distance):
            pump(.25)
            assert closed(), f'{name}: activated before release'
            image = capture(name).crop(crop)
            bounds = ImageChops.difference(image, before).getbbox()
            if distance:
                assert bounds and abs(bounds[3] - bounds[1] - distance) <= 2, (name, bounds)
            else:
                assert not bounds, (name, bounds)
            return image

        def check(name, x, other, opened, hide):
            finger('down', x, 18)
            finger('move', x, 18 + 32)
            partial = preview(name + '-short', 32)
            finger('move', x, 18 + 92)
            revealed = preview(name + '-tracking', 92)
            if name == 'calendar':
                finger('move', x, 18 + 334)
                grid = preview(name + '-month', 334)
            finger('move', x, 18 + 32)
            back = preview(name + '-reverse', 32)
            assert back.tobytes() == partial.tobytes(), f'{name}: reversal left old content behind'
            finger('up')
            preview(name + '-cancelled', 0)

            # Release back on the original button before the service
            # necessarily replies. A late snapshot must stay dismissed.
            finger('down', x, 18)
            finger('move', x, 18 + 65)
            finger('move', x, 18)
            finger('up')
            preview(name + '-returned', 0)

            finger('down', x, 18)
            finger('move', x + 80, 18 + 44)
            finger('move', x, 18 + 80)
            finger('up')
            preview(name + '-sideways', 0)

            finger('down', x, 18)
            finger('move', x, 18 + 80)
            pump(.2)
            finger('down', other, 18, touch_id=1)
            finger('up')
            finger('up', touch_id=1)
            preview(name + '-second-finger', 0)

            finger('down', x, 18)
            finger('move', x, 18 + 80)
            pump(.2)
            screen.send(b'cancel 0')
            preview(name + '-interrupted', 0)

            finger('down', x, 18)
            finger('move', x, 18 + 92)
            pump(.2)
            assert closed()
            finger('up')
            pump(3, opened, name + ' on release')
            pump(.5)
            result = capture('panel-' + name).crop(crop)
            # Compare the actual header, away from shadows, corners and the grip.
            header = (120, 16, 430, 75)
            diff = ImageChops.difference(revealed.crop(header), result.crop(header)).convert('L')
            assert sum(diff.histogram()[24:]) < 500, f'{name}: preview does not match open controls'
            if name == 'calendar':
                month = (136, 76, 458, 327)
                diff = ImageChops.difference(grid.crop(month), result.crop(month)).convert('L')
                assert sum(diff.histogram()[24:]) < 100, 'month controls or days differ after release'
            hide()
            pump(.5)
            tap(x, 18)
            assert opened(), f'{name}: a tap did not open the panel'
            hide()
            pump(.5)

        check('quick-settings', quick, bell, qs.is_open, qs.hide)
        check('notifications', bell, quick, lambda: alerts.history, alerts.hide)
        check('calendar', targets['Date and time'], quick, calendar.is_open, calendar.hide)
        with subprocess.Popen([sys.executable, '/desktop/pointer.py'], stdin=subprocess.PIPE, text=True) as pointer:
            for x, opened, name in ((quick, qs.is_open, 'Quick Settings'),
                                    (targets['Date and time'], calendar.is_open, 'Calendar')):
                print(f'{round(x * 1600 / WIDTH)} 20\ndown\nup', file=pointer.stdin, flush=True)
                pump(3, opened, name + ' by pointer')
                pump(.4)  # Wait for the new layer to receive keyboard focus.
                subprocess.run(['wtype', '-k', 'Escape'], check=True)
                pump(3, closed, 'Escape to dismiss ' + name)
        print('Panel: progressive reveal, reversal, cancellation, tap, pointer and Escape', flush=True)

    if sys.argv[2] in ('editor-selection', 'editor-numbered', 'nav-files',
                       'tablet-edges', 'tablet-handle', 'tablet-dock', 'menus', 'panel'):
        from unittest.mock import patch
        with patch.object(shell, 'choose_startup_app', return_value=None):
            desktop = shell.Desktop()
    else:
        desktop = shell.Desktop()
    pump(6, lambda: bool(desktop.layers and desktop.layers.sizes), 'the shell')
    # A session without a screen has no keys of its own, which is a tablet. This is a laptop.
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as compositor:
        compositor.connect(str(runtime / 'lumen-tablet.sock'))
        compositor.sendall(b'{"cmd":"set_tablet_mode","enabled":false,"has_touch":true}\n')
    pump(3, lambda: desktop.osk.typing_keyboards == 1, 'a keyboard beside the touchscreen')
    {'drag': drags, 'files-scroll': files_scroll, 'glide': glides,
     'editor-selection': editor_selection, 'editor-numbered': editor_selection,
     'nav-files': lambda: nav_files(desktop, pump, capture, background_probe),
     'tablet-edges': tablet_edges, 'tablet-handle': tablet_handle, 'tablet-dock': tablet_dock,
     'menus': menus, 'panel': panel_pull}[sys.argv[2]]()


if __name__ == '__main__':
    if sys.argv[1:2] == ['shell']:
        (pinches if sys.argv[2] == 'pinch' else main)()
    else:
        raise SystemExit('Run desktop/touch-test')
