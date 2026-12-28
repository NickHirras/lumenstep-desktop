# SPDX-License-Identifier: GPL-2.0-or-later
"""Drag running apps among the pins with a real pointer. Run by desktop/dock-stacks-test."""
import json
import os
from pathlib import Path
import subprocess
import sys
import time
from unittest.mock import Mock, patch

import cairo

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate(integration=__name__ == '__main__')

import gi
gi.require_version('Gtk', '3.0')
gi.require_version('GtkLayerShell', '0.1')
from gi.repository import Gio, GLib, Gtk

SHOTS = Path('/shots')
WIDTH, HEIGHT = 1440, 900
SLOT = 56
SAMPLES = {
    'pin-harbor': ('Harbor', (.16, .38, .85)),
    'pin-lantern': ('Lantern', (.92, .56, .18)),
    'pin-meadow': ('Meadow', (.20, .62, .38)),
    'run-comet': ('Comet', (.80, .26, .40)),
    'run-dune': ('Dune', (.50, .34, .78)),
}
UNKNOWN = 'run-unlisted'  # A window whose app has no desktop entry, so it cannot be pinned.


def icon(path, color, letter):
    surface = cairo.ImageSurface(cairo.FORMAT_ARGB32, 128, 128)
    ctx = cairo.Context(surface)
    ctx.arc(64, 64, 54, 0, 7)
    ctx.set_source_rgb(*color)
    ctx.fill()
    ctx.set_source_rgb(1, 1, 1)
    ctx.set_font_size(64)
    box = ctx.text_extents(letter)
    ctx.move_to(64 - box.x_bearing - box.width / 2, 64 - box.y_bearing - box.height / 2)
    ctx.show_text(letter)
    surface.write_to_png(str(path))


def main():
    import shell

    apps_dir = Path.home() / '.local/share/applications'
    apps_dir.mkdir(parents=True, exist_ok=True)
    infos, windows = {}, []
    for app_id, (name, color) in SAMPLES.items():
        image = apps_dir / f'{app_id}.png'
        icon(image, color, name[0])
        entry = apps_dir / f'{app_id}.desktop'
        entry.write_text(f'[Desktop Entry]\nType=Application\nName={name}\nExec=true\n'
                         f'Icon={image}\nStartupWMClass={app_id}\n')
        infos[entry.name] = Gio.DesktopAppInfo.new_from_filename(str(entry))
    os.environ['LUMEN_DOCK_PERSIST'] = '1'
    dock_json = Path.home() / '.config/lumenstep/dock.json'
    dock_json.parent.mkdir(parents=True, exist_ok=True)
    pins = ['pin-harbor.desktop', 'pin-lantern.desktop', 'pin-meadow.desktop']
    comet, dune = 'run-comet.desktop', 'run-dune.desktop'
    dock_json.write_text(json.dumps(pins))

    pointer = subprocess.Popen(['python3', '/desktop/pointer.py'], stdin=subprocess.PIPE, text=True)
    with patch.object(shell, 'choose_startup_app', return_value=None):
        desktop = shell.Desktop()

    def pump(seconds=0.0, cond=None):
        deadline = time.monotonic() + seconds
        while True:
            while GLib.MainContext.default().iteration(False):
                pass
            if cond is not None and cond():
                return
            if time.monotonic() >= deadline:
                assert cond is None, 'Timed out waiting for a condition'
                return
            time.sleep(.01)

    def send(text):
        pointer.stdin.write(text + '\n')
        pointer.stdin.flush()

    def move(x, y):
        send(f'{round(x * 1600 / WIDTH)} {round(y * 1000 / HEIGHT)}')
        pump(.015)

    def tiles():
        return [':apps', *launcher._pinned_keys(), *launcher._transient_order, 'settings', 'trash']

    def center(key):
        """The middle of a tile, from the layout the shell draws."""
        keys = tiles()
        index, first = keys.index(key), 1 + len(launcher._pinned_keys())
        left = (WIDTH - (8 + len(keys) * SLOT + 12)) / 2
        return left + 4 + index * SLOT + (12 if index >= first else 0) + SLOT / 2

    def drag(key, points, *, held=None, drop=True):
        """Hold a tile, visit each point, and let go there."""
        at = center(key), row
        move(*at)
        pump(.1)
        send('down')
        pump(.08)
        for target in points:
            for step in range(1, 13):
                move(at[0] + (target[0] - at[0]) * step / 12, at[1] + (target[1] - at[1]) * step / 12)
            at = target
        pump(.45)
        if held:
            held()
        if drop:
            send('up')
        pump(.6)

    def shot(name):
        subprocess.run(['grim', str(SHOTS / f'dock-pins-{name}.png')], check=True)

    def dock_pixels():
        move(WIDTH / 2, 300)
        pump(.7)
        return subprocess.run(['grim', '-t', 'ppm', '-g', f'300,{HEIGHT - 84} 840x84', '-'],
                              capture_output=True, check=True).stdout

    def expect(order, transient):
        pump(3, lambda: launcher.pins.order == order and launcher._transient_order == transient)
        assert json.loads(dock_json.read_text()) == order, dock_json.read_text()

    def reset(order=pins):
        launcher.pins._write(list(order), [], [], explicit_apps=True)
        launcher._transient_order = [comet, dune, unknown]
        launcher._sync_windows(rebuild=True)
        pump(.6)

    try:
        pump(6, lambda: desktop.layers is not None and bool(desktop.layers.sizes))
        launcher = desktop.launcher
        row = HEIGHT - 8 - 32
        if desktop.settings.appearance.effective_scheme() == 'dark':
            desktop.toggle_scheme()
        launcher.programs = None  # Any installed app, as in a real session.
        launcher.catalog.apps.update(infos)
        launcher.pins.pairs = []
        for app_id in ('run-comet', 'run-dune', UNKNOWN):
            title = SAMPLES.get(app_id, ('Unlisted',))[0]
            windows.append(subprocess.Popen(
                ['python3', '-B', '/desktop/test_tile_pairs.py', 'app', app_id, title, '#345', '0']))
            count = len(windows)
            pump(8, lambda: len(launcher._transient_order) == count)
        unknown = next(k for k in launcher._transient_order if k.startswith('app:'))
        reset()
        assert launcher._transient_order == [comet, dune, unknown], launcher._transient_order
        before = dock_pixels()

        # Between two pins. Nothing is saved until the drop.
        between = (center(pins[1]) - SLOT / 2, row)

        def held():
            assert launcher.pins.order == pins
            shot('between-light')
        shot('before-light')
        drag(dune, [between], held=held)
        expect([pins[0], dune, *pins[1:]], [comet, unknown])
        shot('after-light')
        assert launcher.status(dune)[0] == 1, 'Pinning must keep the window'
        print('Dropped a running app between two pins')

        # The menu says what happens: the pin goes, the running app stays.
        label, action = next((label, fn) for key, label, fn in launcher.menu_items(dune) if key == 'pin')
        assert label == 'Unpin from Dock', label
        desktop.layers.launcher.dispatch(dict(kind='launcherContext', key=dune, output='HEADLESS-1',
                                              offset=center(dune) - WIDTH / 2, bottom=80))
        pump(.5)
        shot('menu-light')
        subprocess.run(['wtype', '-k', 'Escape'], check=True)
        pump(.3)
        action()
        pump(3, lambda: launcher.pins.order == pins)
        pump(.5)
        assert dune in launcher._transient_order and launcher.status(dune)[0] == 1
        label = next(label for key, label, _ in launcher.menu_items(dune) if key == 'pin')
        assert label == 'Pin to Dock', label
        print('Unpin from Dock keeps the running app')

        # First and last places.
        reset()
        drag(comet, [(center(pins[0]), row)])
        expect([comet, *pins], [dune, unknown])
        reset()
        drag(comet, [(center(comet) - 26, row)])
        expect([*pins, comet], [dune, unknown])
        print('Reached the first and last places')

        # Nothing changes for a small slip, a drag to the right, Escape, or an app with no entry.
        reset()
        drag(comet, [(center(comet) - 9, row)])
        drag(comet, [(center(unknown), row)])
        drag(unknown, [between])
        drag(dune, [between, (center(dune), row)])
        drag(dune, [between], drop=False,
             held=lambda: (subprocess.run(['wtype', '-k', 'Escape'], check=True), pump(.4)))
        send('up')
        pump(.3)
        expect(pins, [comet, dune, unknown])
        assert dock_pixels() == before, 'A canceled drag must leave the dock as it was'
        print('Canceled drags leave the dock alone')

        # A curved drag leaves the top edge of the dock and comes back.
        drag(dune, [(center(comet), row - 90), (between[0], row - 60), between])
        expect([pins[0], dune, *pins[1:]], [comet, unknown])
        print('A drag that leaves the dock and returns still pins')

        # Pins reorder as before, also after leaving the dock.
        reset()
        drag(pins[0], [(center(pins[2]), row)])
        expect([pins[1], pins[2], pins[0]], [comet, dune, unknown])
        drag(pins[0], [(center(pins[2]), row - 90), (center(pins[1]), row)])
        expect(pins, [comet, dune, unknown])
        print('Pins reorder')

        # A pin that could not be saved goes back.
        with patch.object(launcher.pins, '_write', side_effect=OSError('No space left')), \
                patch.object(desktop.settings, 'error', Mock()) as error:
            drag(dune, [between])
            error.assert_called_once()
        assert launcher.pins.order == pins
        assert dock_pixels() == before, 'The dock must show the pins that are saved'
        print('A failed save puts the app back')

        # Without animations, in dark.
        desktop.toggle_scheme()
        Gtk.Settings.get_default().set_property('gtk-enable-animations', False)
        reset()
        drag(comet, [between], held=lambda: shot('between-dark'))
        expect([pins[0], comet, *pins[1:]], [dune, unknown])
        shot('after-dark')
        print('Pinned without animations')

        # A dock that hides stays for the whole drag.
        desktop.preferences.update('dodge', 1)
        reset()
        move(WIDTH / 2, HEIGHT - 1)
        pump(.6)
        drag(dune, [(center(comet), row - 90), between])
        expect([pins[0], dune, *pins[1:]], [comet, unknown])
        print('Pinned from a dock that hides')
    finally:
        for window in windows:
            window.terminate()
        pointer.stdin.close()
        desktop.launcher.shutdown()
        if desktop.layers:
            desktop.layers.stop()


if __name__ == '__main__':
    main()
