# SPDX-License-Identifier: GPL-2.0-or-later
"""The Dock at the left and right of the display: geometry and preference, and a real pointer in a session.

`python3 -m unittest test_dock_side.py` runs the first part. Run the second with desktop/dock-stacks-test.
"""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate(integration=__name__ == '__main__')

import gi
gi.require_version('Gtk', '3.0')
gi.require_version('GtkLayerShell', '0.1')
from gi.repository import Gio, GLib, Gtk

import dock_place
import preferences
from native_launcher import NativeLauncher
from tile_pairs import LAYOUT_PAIR, TilePairsController, resolve_snap_target

DISPLAY = 1440, 900
PANEL, SLOT, DEPTH = 36, 56, 64


class DockPlaceTest(unittest.TestCase):
    def setUp(self):
        self.layers = Mock(sizes={'screen': DISPLAY}, scales={'screen': 1})
        self.desktop = self.layers.desktop
        self.desktop.layers = self.layers
        self.desktop.preferences = SimpleNamespace(size=40, dodge=False, position='bottom')
        self.apps = self.desktop.launcher
        self.apps._pinned_keys.return_value = ['a.desktop', 'b.desktop', 'c.desktop']
        self.apps._transient_order = ['d.desktop']
        self.apps._pair_keys.return_value = self.apps._folder_keys.return_value = []
        self.launcher = NativeLauncher(self.layers)

    def zone(self, x, y):
        return self.launcher.dock_drop_zone('screen', x, y)

    def test_drop_zones_at_the_bottom_are_where_they_were(self):
        # Seven slots and a divider, centered, 8 above the bottom.
        left = (1440 - (8 + 7 * SLOT + 12)) / 2
        self.assertEqual(self.zone(left + 30, 860), 'pin')
        self.assertEqual(self.zone(left + 4 + 6 * SLOT + 12 + 1, 860), 'trash')
        self.assertEqual(self.zone(left + 4 + 6 * SLOT + 12 - 1, 860), 'pin')
        self.assertIsNone(self.zone(left - 9, 860))
        self.assertIsNone(self.zone(720, 815))

    def test_drop_zones_at_a_side(self):
        # Three pins, the divider, one running app and System Settings come before Trash.
        trash = PANEL + 4 + 5 * SLOT + 12
        for place, x, away in (('left', 30, 80), ('right', 1410, 1360)):
            self.desktop.preferences.position = place
            with self.subTest(place):
                self.assertEqual(self.zone(x, trash + 28), 'trash')
                self.assertEqual(self.zone(x, trash - 1), 'pin')
                self.assertEqual(self.zone(x, trash + SLOT + 1), 'pin')
                self.assertEqual(self.zone(x, 890), 'pin')      # All Apps
                self.assertIsNone(self.zone(x, 20))             # the panel
                self.assertIsNone(self.zone(away, trash + 28))
                self.assertIsNone(self.zone(720, 880))

    def test_dock_fit_scales_down_before_scrolling(self):
        # Bottom dock at 1440px fits 18 items at full size, scales smoothly for 24, scrolls past floor for 32.
        full = dock_place.fit(1440, 40, 18, True, fixed_slots=3, place='bottom')
        self.assertEqual((full.icon_size, full.pitch, full.overflows), (40, 56, False))
        scaled = dock_place.fit(1440, 40, 24, True, fixed_slots=3, place='bottom')
        self.assertFalse(scaled.overflows)
        self.assertGreaterEqual(scaled.pitch, dock_place.SLOT_MIN)
        self.assertLess(scaled.pitch, 56)
        self.assertGreaterEqual(scaled.icon_size, dock_place.ICON_MIN)
        self.assertLess(scaled.icon_size, 40)
        scrolled = dock_place.fit(1440, 40, 32, True, fixed_slots=3, place='bottom')
        self.assertEqual((scrolled.icon_size, scrolled.pitch, scrolled.overflows),
                         (dock_place.ICON_MIN, dock_place.SLOT_MIN, True))
        self.assertEqual(scrolled.bar_length, 1440 - 2 * dock_place.MARGIN)

        # Large (52/68) and Small (32/48) both floor cleanly at 32/44.
        large_over = dock_place.fit(400, 52, 10, False, fixed_slots=3, place='left')
        small_over = dock_place.fit(400, 32, 10, False, fixed_slots=3, place='left')
        self.assertEqual((large_over.icon_size, large_over.pitch, large_over.overflows), (32, 44, True))
        self.assertEqual((small_over.icon_size, small_over.pitch, small_over.overflows), (32, 44, True))

        # Overflowing side dock anchors Trash right above All Apps.
        self.desktop.preferences.position = 'left'
        self.launcher.room['screen'] = 300
        # 300px tall side dock with 3 pins + 1 running + 3 fixed = 7 slots -> 8 + 7*44 + 12 = 328 > 300 (overflows!)
        trash_top = PANEL + 300 - dock_place.INSET - 2 * dock_place.SLOT_MIN
        self.assertEqual(self.zone(30, trash_top + 20), 'trash')
        self.assertEqual(self.zone(30, trash_top - 4), 'pin')
        self.assertEqual(self.zone(30, trash_top + dock_place.SLOT_MIN + 4), 'pin')

    def test_a_short_side_dock_overflows(self):
        self.desktop.preferences.position = 'left'
        self.assertEqual(self.launcher._dock_length('screen'), 864)
        self.launcher.dock = Mock()
        room = dict(kind='launcherDockRoom', output='screen', length=500)  # an on-screen keyboard
        self.launcher.dispatch(room)
        self.launcher.dispatch(room)
        self.launcher.dock.assert_called_once_with()
        self.assertEqual(self.launcher._dock_length('screen'), 500)
        self.desktop.preferences.position = 'bottom'
        self.assertEqual(self.launcher._dock_length('screen'), 1440)

    def test_windows_tile_beside_the_dock(self):
        tiles = TilePairsController(self.desktop)
        for place, dodge, area in (('bottom', False, (0, 36, 1440, 792)), ('left', False, (64, 36, 1376, 864)),
                                   ('right', False, (0, 36, 1376, 864)), ('left', True, (0, 36, 1440, 864))):
            self.desktop.preferences.position, self.desktop.preferences.dodge = place, dodge
            with self.subTest(place=place, dodge=dodge):
                self.assertEqual(tiles._output_and_work_area('screen'), (DISPLAY, area))
        area, dock = (64, 36, 1376, 864), (0, 36, 64, 864)
        self.assertIsNone(resolve_snap_target(40, 400, DISPLAY, area, [], dock_rect=dock))
        target = resolve_snap_target(80, 400, DISPLAY, area, [], dock_rect=dock)
        self.assertEqual((target.layout, target.cell, target.frame[0]), (LAYOUT_PAIR, 0, 64))
        self.assertIsNone(resolve_snap_target(200, 400, DISPLAY, area, [], dock_rect=dock))

    def test_widgets_leave_the_dock_its_edge(self):
        import widgets
        broker = SimpleNamespace(desktop=self.desktop, _outputs=[dict(name='screen', width=1440, height=900)])
        bounds = {}
        for place in dock_place.POSITIONS:
            self.desktop.preferences.position = place
            bounds[place] = widgets.WidgetBroker._grid_bounds(broker, 'small', 'screen')
        self.assertEqual(bounds['bottom'][:2], (24, 60))
        self.assertGreaterEqual(bounds['left'][0], DEPTH + 24)
        self.assertEqual(bounds['left'][0] % widgets.GRID_GAP, 0)
        self.assertEqual(bounds['right'][0], 24)
        self.assertLessEqual(bounds['right'][2] + 168, 1440 - DEPTH - 24)
        self.assertGreater(bounds['left'][3], bounds['bottom'][3])

    def test_tablet_visibility_and_persistence(self):
        prefs = self.desktop.preferences
        self.desktop.osk = SimpleNamespace(as_tablet=lambda: True)
        prefs.position = 'left'
        for dodge, mode, position, expected in (
                (False, 'automatic', 'bottom', (False, False)),
                (True, 'automatic', 'bottom', (False, False)),
                (True, 'always', 'left', (False, False)),
                (True, 'desktop', 'left', (True, True)),
                (False, 'desktop', 'left', (False, False))):
            with self.subTest(dodge=dodge, mode=mode):
                prefs.dodge, prefs.tablet_dock = dodge, mode
                self.assertEqual(dock_place.position(self.desktop, 'eDP-1'), position)
                self.assertEqual(dock_place.visibility(self.desktop, 'eDP-1'), expected)
                self.assertEqual(dock_place.position(self.desktop, 'HDMI-A-1'), 'left')
                self.assertEqual(dock_place.visibility(self.desktop, 'HDMI-A-1'), (dodge, False))
        self.desktop.osk = SimpleNamespace(as_tablet=lambda: False)
        prefs.tablet_dock = 'automatic'
        prefs.dodge = True
        self.assertEqual(dock_place.position(self.desktop, 'eDP-1'), 'left')
        self.assertEqual(dock_place.visibility(self.desktop, 'eDP-1'), (True, False))

        with tempfile.TemporaryDirectory() as home, \
                patch.object(preferences, 'PROFILE', Path(home) / 'lumenstep-desktop.json') as profile:
            profile.write_text('{"dodge": true, "position": "left"}')
            prefs = preferences.Preferences(self.desktop, True, ())
            self.assertEqual(prefs.tablet_dock, 'automatic')
            prefs.update('tabletDock', 1)
            restored = preferences.Preferences(self.desktop, True, ())
            self.assertEqual(restored.tablet_dock, 'always')
            self.assertTrue(restored.dodge)
            self.assertEqual(restored.position, 'left')
            with self.assertRaises(ValueError):
                prefs.update('tabletDock', 3)
            profile.write_text('{"tablet_dock": "unknown"}')
            self.assertEqual(preferences.Preferences(self.desktop, True, ()).tablet_dock, 'automatic')

    def test_the_position_is_kept(self):
        with tempfile.TemporaryDirectory() as home, \
                patch.object(preferences, 'PROFILE', Path(home) / 'lumenstep-desktop.json') as profile:
            profile.write_text('{"size": 52, "dodge": true}')      # from before there was a choice
            desktop = Mock()
            prefs = preferences.Preferences(desktop, True, ())
            self.assertEqual((prefs.size, prefs.dodge, prefs.position), (52, True, 'bottom'))
            prefs.update('position', 2)
            desktop.move_dock.assert_called_once_with()
            self.assertEqual(json.loads(profile.read_text())['position'], 'right')
            self.assertEqual(preferences.Preferences(desktop, True, ()).position, 'right')
            with self.assertRaises(ValueError):
                prefs.update('position', 3)
            profile.write_text('{"position": "top"}')
            self.assertEqual(preferences.Preferences(desktop, True, ()).position, 'bottom')


def main(places):
    import shell
    from test_dock_pins import SAMPLES, icon

    shots = Path('/shots')
    width, height = DISPLAY
    apps_dir = Path.home() / '.local/share/applications'
    apps_dir.mkdir(parents=True, exist_ok=True)
    infos, windows = {}, []
    for app_id, (name, color) in SAMPLES.items():
        icon(apps_dir / f'{app_id}.png', color, name[0])
        entry = apps_dir / f'{app_id}.desktop'
        entry.write_text(f'[Desktop Entry]\nType=Application\nName={name}\nExec=true\n'
                         f'Icon={apps_dir / app_id}.png\nStartupWMClass={app_id}\n')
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
        send(f'{round(x * 1600 / width)} {round(y * 1000 / height)}')
        pump(.015)

    def key(*args):
        subprocess.run(['wtype', '-s', '120', *args], check=True)
        pump(.3)

    def shot(name):
        subprocess.run(['grim', str(shots / f'dock-side-{name}.png')], check=True)

    def pixels(x, y, w, h):
        data = subprocess.run(['grim', '-t', 'ppm', '-g', f'{x},{y} {w}x{h}', '-'],
                              capture_output=True, check=True).stdout
        return data.split(b'\n', 3)[-1]

    def bottom_dock():
        move(width / 2, 300)
        pump(.7)
        return pixels(300, height - 84, 840, 84)

    def center(name):
        """The middle of a slot along a side."""
        if name == ':apps':
            return height - 4 - SLOT / 2
        tiles = [*launcher._pinned_keys(), *launcher._transient_order, 'settings', 'trash']
        index = tiles.index(name)
        return PANEL + 4 + index * SLOT + (12 if index >= len(launcher._pinned_keys()) else 0) + SLOT / 2

    def drag(name, points, held=None):
        at = across, center(name)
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
        send('up')
        pump(.6)

    def reset():
        launcher.pins._write(list(pins), [], [], explicit_apps=True)
        launcher._transient_order = [comet, dune]
        launcher._sync_windows(rebuild=True)
        pump(.6)

    try:
        pump(6, lambda: desktop.layers is not None and bool(desktop.layers.sizes))
        launcher, native = desktop.launcher, desktop.layers.launcher
        output = next(iter(desktop.layers.sizes))
        if desktop.settings.appearance.effective_scheme() == 'dark':
            desktop.toggle_scheme()
        launcher.programs = None
        launcher.catalog.apps.update(infos)
        launcher.pins.pairs = []
        for app_id in ('run-comet', 'run-dune'):
            windows.append(subprocess.Popen(
                ['python3', '-B', '/desktop/test_tile_pairs.py', 'app', app_id, SAMPLES[app_id][0], '#345', '0']))
            count = len(windows)
            pump(8, lambda: len(launcher._transient_order) == count)
        reset()
        before = bottom_dock()
        shot('bottom-' + places[0])

        # Measure changes of the work area, whatever frame the window has.
        probe = Gtk.Window(title='Work area')
        probe.set_decorated(False)
        probe.maximize()
        sizes = []

        def grown():
            """How much wider and taller the window is than above a Dock at the bottom."""
            return probe.get_allocated_width() - sizes[0], probe.get_allocated_height() - sizes[1]

        probe.show()
        pump(1.5)
        sizes += [probe.get_allocated_width(), probe.get_allocated_height()]
        probe.hide()
        pump(.5)

        papers = Path.home() / 'Papers'
        papers.mkdir()
        for name in ('Harbor.txt', 'Lantern.txt', 'Meadow.txt'):
            (papers / name).write_text(name)

        # A desktop icon at the edge that the Dock takes.
        placed = desktop.widgets.install_app_launcher(
            pins[2], x=24 if places[0] == 'left' else width - 96, y=300, output=output)
        assert placed['ok'], placed

        def icons():
            return next(dict(x=w.x, y=w.y) for w in desktop.widgets._placed.values()
                        if w.widget_id == placed['widget_id'])

        at = icons()['x']
        assert at < DEPTH if places[0] == 'left' else at + 72 > width - DEPTH, at
        pump(1)

        for place in places:
            across, inward = (DEPTH / 2, 1) if place == 'left' else (width - DEPTH / 2, -1)
            edge = 0 if place == 'left' else width - DEPTH

            def dock():
                return pixels(edge, PANEL, DEPTH, height - PANEL)

            desktop.preferences.update('position', dock_place.POSITIONS.index(place))
            pump(3, lambda: native.room.get(output) == height - PANEL)
            move(width / 2, 300)
            pump(.7)
            shot(f'{place}-light')

            # Flush with the panel, the edge and the bottom: every corner has the Dock's own fill.
            # It lets a little of the wallpaper through, so the fill is not the same everywhere.
            inside = 1 if place == 'left' else width - 3
            fill = pixels(inside, 600, 2, 2)
            for y in (PANEL, height - 2):
                assert max(abs(a - b) for a, b in zip(pixels(inside, y, 2, 2), fill)) <= 6, \
                    f'The Dock does not reach {y} at the {place}'

            # The name shows beside the icon.
            quiet = pixels(edge + inward * DEPTH + (0 if place == 'left' else -40), round(center(pins[1])) - 14, 100, 28)
            # The first motion of a session only enters the Dock, wherever it is. The second hovers.
            move(across + inward * 4, center(pins[1]) + 4)
            pump(.3)
            move(across, center(pins[1]))
            pump(.9)
            shot(f'{place}-name')
            assert pixels(edge + inward * DEPTH + (0 if place == 'left' else -40),
                          round(center(pins[1])) - 14, 100, 28) != quiet, 'No name beside the icon'

            # Pin between two pins, reorder, and unpin on Trash.
            between = across, center(pins[1]) - SLOT / 2
            drag(dune, [between], held=lambda: shot(f'{place}-drag'))
            pump(3, lambda: launcher.pins.order == [pins[0], dune, *pins[1:]])
            reset()
            drag(pins[0], [(across, center(pins[2]))])
            pump(3, lambda: launcher.pins.order == [pins[1], pins[2], pins[0]])
            reset()
            drag(pins[0], [(across + inward * 90, center(pins[1])), (across, center('trash'))])
            pump(3, lambda: launcher.pins.order == pins[1:])
            # The empty part of the Dock takes nothing, and the pin stays.
            reset()
            drag(pins[0], [(across + inward * 90, center(pins[1])), (across, center('trash') + 120)])
            assert launcher.pins.order == pins, launcher.pins.order

            # Menus open beside the slot, by pointer and by keyboard.
            move(across, center(dune))
            send('rdown')
            send('rup')
            pump(3, lambda: bool(native.actions))
            pump(.4)
            shot(f'{place}-menu')
            assert native.context['position'] == place
            assert abs(native.context['offset'] - center(dune)) <= 1, (native.context, center(dune))
            key('-k', 'Escape')
            pump(3, lambda: not native.actions)
            launcher.focus_request.touch()
            pump(.5)
            key('-k', 'Down', '-s', '60', '-k', 'Down', '-s', '60', '-k', 'Right' if place == 'left' else 'Left')
            pump(3, lambda: bool(native.actions))
            assert native.context['key'] == pins[1], native.context
            key('-k', 'Escape')
            print(f'{place}: names, drags and menus work beside the Dock')

            # Windows get the rest of the display, and all of it when the Dock dodges them.
            probe.show()
            pump(4, lambda: grown() == (-DEPTH, 72))
            shown = dock()
            desktop.preferences.update('dodge', 1)
            pump(4, lambda: grown() == (0, 72))
            move(width / 2, 500)
            pump(.7)
            hidden = dock()
            assert hidden != shown, 'The Dock did not slide away'
            move(width / 2, height - 1)
            pump(.5)
            assert dock() == hidden, 'The bottom edge must not bring it back'
            move(0 if place == 'left' else width - 1, 500)
            pump(.6)
            assert dock() != hidden, f'The {place} edge must bring it back'
            shot(f'{place}-dodge')
            move(width / 2, 500)
            pump(.6)
            assert dock() == hidden
            desktop.preferences.update('dodge', 0)
            pump(4, lambda: grown() == (-DEPTH, 72))
            probe.hide()
            pump(.5)
            print(f'{place}: windows keep clear of the Dock, and it dodges at its own edge')

            # On a short display, slots shrink to the 44/32 floor and the middle strip scrolls with edge fades + chevrons.
            subprocess.run(['wlr-randr', '--output', output, '--custom-mode', '1440x400'], check=True)
            pump(4, lambda: native.room.get(output) == 400 - PANEL and bool(native.overflow.get(output)))
            pump(.5)
            shot(f'{place}-short')
            short_before = pixels(edge, PANEL + 4, DEPTH, 400 - PANEL - 4 - 3 * dock_place.SLOT_MIN - 12)
            # Scroll down with mouse wheel over the side dock strip.
            send(f'{round(across * 1600 / width)} {round(120 * 1000 / 400)}')
            pump(.15)
            for _ in range(3):
                send('wheel-down')
                pump(.08)
            pump(.4)
            short_scrolled = pixels(edge, PANEL + 4, DEPTH, 400 - PANEL - 4 - 3 * dock_place.SLOT_MIN - 12)
            assert short_scrolled != short_before, f'{place}: wheel scroll did not move overflowing side dock'
            shot(f'{place}-short-scrolled')
            # Click the top back chevron to scroll back toward the start.
            send(f'{round(across * 1600 / width)} {round((PANEL + 14) * 1000 / 400)}')
            pump(.15)
            send('down')
            pump(.08)
            send('up')
            pump(.5)
            short_back = pixels(edge, PANEL + 4, DEPTH, 400 - PANEL - 4 - 3 * dock_place.SLOT_MIN - 12)
            assert short_back != short_scrolled, f'{place}: top chevron click did not scroll back'
            subprocess.run(['wlr-randr', '--output', output, '--custom-mode', f'{width}x{height}'], check=True)
            pump(4, lambda: native.room.get(output) == height - PANEL and not native.overflow.get(output))
            print(f'{place}: a short display scales to floor and scrolls with wheel and chevrons')

            # A docked keyboard takes its room from the Dock too, and gives it back.
            desktop.osk.show(manual=True)
            pump(5, lambda: native.room.get(output) < height - PANEL - 150)
            pump(.6)
            shot(f'{place}-keyboard')
            length = native.room[output]
            assert max(abs(a - b) for a, b in zip(pixels(inside, PANEL + length - 3, 2, 2), fill)) <= 6, length
            desktop.osk.hide(manual=True)
            pump(4, lambda: native.room.get(output) == height - PANEL)
            print(f'{place}: the Dock ends above a docked keyboard')

            # A folder's stack opens beside its slot.
            launcher.pins._write(list(pins), [{'path': str(papers), 'sort': 'name'}], [], explicit_apps=True)
            launcher._sync_windows(rebuild=True)
            pump(.6)
            move(across, center('settings'))
            send('down')
            send('up')
            pump(3, lambda: native.stack is not None)
            pump(.8)
            assert native.stack['position'] == place, native.stack
            assert abs(native.stack['offset'] - center('settings')) <= 1, native.stack
            shot(f'{place}-stack')
            key('-k', 'Escape')
            pump(3, lambda: native.stack is None)
            reset()

            # A desktop icon under the Dock's new place moved out of its way.
            spot = icons()
            assert spot['x'] >= DEPTH if place == 'left' else spot['x'] + 72 <= width - DEPTH, spot
            print(f'{place}: stacks open beside the Dock, and desktop icons make room')

            desktop.toggle_scheme()
            pump(.8)
            shot(f'{place}-dark')
            desktop.toggle_scheme()
            pump(.5)

        desktop.preferences.update('position', 0)
        pump(1)
        assert bottom_dock() == before, 'Back at the bottom, the Dock must be exactly as it was'

        if places == ['left']:
            # Bottom dock: smooth scaling down to the 44/32 floor, then fade-and-scroll with wheel and chevrons.
            subprocess.run(['wlr-randr', '--output', output, '--custom-mode', '620x900'], check=True)
            pump(4, lambda: desktop.layers.sizes.get(output) == (620, 900) and not native.overflow.get(output))
            pump(.5)
            shot('bottom-scaled')

            # Eight slots can still fit at 460 pixels by reducing their pitch.
            compact_width = 360
            subprocess.run(['wlr-randr', '--output', output, '--custom-mode', f'{compact_width}x900'], check=True)
            pump(4, lambda: desktop.layers.sizes.get(output) == (compact_width, 900) and bool(native.overflow.get(output)))
            pump(.5)
            shot('bottom-scroll-light')
            bot_before = pixels(8 + dock_place.SLOT_MIN + 10, 900 - DEPTH - 8, 280, DEPTH)
            send(f'{round(200 * 1600 / compact_width)} {round((900 - 40) * 1000 / 900)}')
            pump(.15)
            for _ in range(3):
                send('wheel-down')
                pump(.08)
            pump(.4)
            bot_scrolled = pixels(8 + dock_place.SLOT_MIN + 10, 900 - DEPTH - 8, 280, DEPTH)
            assert bot_scrolled != bot_before, 'bottom: wheel scroll did not move overflowing bottom dock'
            shot('bottom-scroll-moved')
            # Click the left back chevron to scroll back.
            chev_x = 8 + dock_place.INSET + dock_place.SLOT_MIN + dock_place.ANCHOR_SEP + 12
            send(f'{round(chev_x * 1600 / compact_width)} {round((900 - 40) * 1000 / 900)}')
            pump(.15)
            send('down')
            pump(.08)
            send('up')
            pump(.5)
            bot_back = pixels(8 + dock_place.SLOT_MIN + 10, 900 - DEPTH - 8, 280, DEPTH)
            assert bot_back != bot_scrolled, 'bottom: left chevron click did not scroll back'
            desktop.toggle_scheme()
            pump(.8)
            shot('bottom-scroll-dark')
            desktop.toggle_scheme()
            pump(.5)

            subprocess.run(['wlr-randr', '--output', output, '--custom-mode', f'{width}x{height}'], check=True)
            pump(4, lambda: desktop.layers.sizes.get(output) == (width, height) and not native.overflow.get(output))
            print('bottom: scales smoothly to floor and scrolls with wheel and chevrons')
        print('The Dock at the bottom is unchanged')
    finally:
        for window in windows:
            window.terminate()
        pointer.stdin.close()
        desktop.doors['widgets'].shutdown()
        desktop.launcher.shutdown()
        if desktop.layers:
            desktop.layers.stop()


if __name__ == '__main__':
    main(sys.argv[1:] or ('left', 'right'))
