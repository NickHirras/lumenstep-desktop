# SPDX-License-Identifier: GPL-2.0-or-later
"""AppKit shell integration on the private two-output labwc in displays-test."""
from io import BytesIO
import os
import subprocess
import time
import unittest
from unittest.mock import patch


@unittest.skipUnless(os.getenv('LUMEN_PODMAN_INTEGRATION'), 'Requires isolated headless labwc')
class LayerTest(unittest.TestCase):
    def test_layers(self):
        from PIL import Image, ImageChops
        import shell
        from settings import D

        def wait_for(condition):
            deadline = time.monotonic() + 6
            while time.monotonic() < deadline:
                while shell.Gtk.events_pending():
                    shell.Gtk.main_iteration_do(False)
                result = condition()
                if result:
                    return result
                time.sleep(.04)
            self.fail(f'Timed out waiting for {condition}')

        def capture(output):
            frame = subprocess.check_output(['grim', '-o', output, '-s', '1', '-'])
            return Image.open(BytesIO(frame)).convert('RGB')

        def has_dock(image):
            # White envelope centered in the middle tile on both outputs.
            w, h = image.size
            tile = image.crop((w//2-22, h-72, w//2+22, h-32))
            return sum(min(pixel) > 220 for pixel in tile.getdata()) > 50

        backend = D.WlrRandrBackend()
        live = backend.query()
        outputs = {'HEADLESS-1', 'HEADLESS-2'}
        self.assertEqual({o.name for o in live}, outputs)
        self.addCleanup(backend.apply, live, live, include_modes=False)
        with patch.object(shell, 'choose_startup_app', return_value=None):
            desktop = shell.Desktop()
        layers = desktop.layers
        self.assertIsNotNone(layers)
        self.addCleanup(lambda: desktop.layers and desktop.layers.stop())
        wait_for(lambda: layers.sizes.keys() == outputs)
        for view in desktop.views.values():
            self.assertFalse(view.wall.get_mapped() or view.dock.get_mapped())
            self.assertFalse(view.panel.get_mapped())
        self.assertFalse(subprocess.check_output(['wlrctl', 'toplevel', 'list']).strip())
        for output in outputs:
            wait_for(lambda: has_dock(capture(output)))
        wait_for(lambda: all(capture(output).getpixel((100, 200))[0] > 30 for output in outputs))
        before = capture('HEADLESS-1')
        desktop.identify(live)
        wait_for(lambda: ImageChops.difference(before, capture('HEADLESS-1'))
                 .crop((565, 310, 715, 410)).getbbox())
        subprocess.run(['grim', '-s', '1', str(shell.OUT/'identify.png')], check=True)
        subprocess.run(['wlr-randr', '--output', 'HEADLESS-1', '--off'], check=True)
        wait_for(lambda: layers.sizes.keys() == {'HEADLESS-2'})

        # Drive the actual AppKit window, including cancellation and a
        # reversal. pointer.py normalizes absolute positions to 1600x1000.
        pointer = subprocess.Popen(['python3', '/desktop/pointer.py'], stdin=subprocess.PIPE, text=True)
        self.addCleanup(pointer.wait, 3)
        self.addCleanup(pointer.stdin.close)

        def pump(seconds):
            until = time.monotonic() + seconds
            wait_for(lambda: time.monotonic() >= until)

        def point(cmd):
            print(cmd, file=pointer.stdin, flush=True)
            pump(.065)

        def tile(i):
            point(f'{round((640 + (i-3)*56)*1600/1280)} 944')

        before_order = desktop.dock_names.copy()
        subprocess.run(['wtype', '-k', 'Shift_L'], check=True)
        tile(0)
        point('down')
        tile(2)
        tile(1)
        point('up')
        wait_for(lambda: desktop.dock_names[:2] == before_order[1::-1])
        pump(.3)
        tile(1)
        point('down')
        tile(3)
        subprocess.run(['wtype', '-s', '120', '-k', 'Escape'], check=True)
        pump(.15)
        point('up')
        pump(.3)
        self.assertEqual(desktop.dock_names[:2], before_order[1::-1])
        tile(1)
        point('down')
        tile(0)
        point('up')
        wait_for(lambda: desktop.dock_names == before_order)
        tile(-1)
        point('down')
        point('up')
        wait_for(lambda: layers.launcher.search is not None)
        pump(.3)
        subprocess.run(['wtype', '-s', '120', 'term'], check=True)
        wait_for(lambda: layers.launcher.search['query'] == 'term')
        subprocess.run(['wtype', '-s', '120', '-M', 'ctrl', '-k', 'p', '-m', 'ctrl'], check=True)
        wait_for(lambda: 'Terminal' in desktop.dock_names)
        subprocess.run(['wtype', '-s', '120', '-M', 'ctrl', '-M', 'shift', '-k', 'Left',
                        '-m', 'shift', '-m', 'ctrl'], check=True)
        wait_for(lambda: desktop.dock_names[-2] == 'Terminal')
        subprocess.run(['wtype', '-s', '120', '-M', 'ctrl', '-k', 'p', '-m', 'ctrl'], check=True)
        wait_for(lambda: desktop.dock_names == before_order)
        subprocess.run(['wtype', '-s', '120', '-k', 'Escape'], check=True)
        wait_for(lambda: layers.launcher.search is None)
        self.assertFalse(subprocess.check_output(['wlrctl', 'toplevel', 'list']).strip())

        # Measure the change in work area, independent of the client frame.
        # A small dock frees 8 points. Dodge also frees the bottom margin.
        client = shell.Gtk.Window(title='Work area probe')
        client.set_decorated(False)
        client.maximize()
        client.show()
        try:
            wait_for(lambda: client.get_allocated_width() == 1280)
            baseline = client.get_allocated_height()
            desktop.preferences.update('size', 0)
            wait_for(lambda: client.get_allocated_height() == baseline + 8)
            desktop.preferences.update('dodge', 1)
            wait_for(lambda: client.get_allocated_height() == baseline + 72)

            # The maximized probe overlaps the small dock. Sample the fixed
            # icons away from the pointer, menu and running window's tile.
            def icons():
                return capture('HEADLESS-2').crop((430, 650, 740, 705))

            wait_for(lambda: desktop.launcher._transient_order)
            point('1100 700')
            pump(.4)
            hidden = icons()
            desktop.launcher.focus_request.touch()
            wait_for(lambda: icons() != hidden)
            subprocess.run(['wtype', '-s', '120', '-k', 'Escape'], check=True)
            wait_for(lambda: icons() == hidden)
            point('1100 999')
            pump(.4)
            revealed = icons()
            self.assertNotEqual(hidden, revealed)
            point('1018 948')  # Running probe at the right end of the dock.
            point('rdown')
            point('rup')
            wait_for(lambda: layers.launcher.actions)
            point('1100 810')
            point('wheel-down')
            pump(.4)  # Longer than the compositor's hide animation.
            capture('HEADLESS-2').save(shell.OUT/'dock-menu.png')
            self.assertEqual(icons(), revealed)
            self.assertEqual(client.get_allocated_height(), baseline + 72)
            subprocess.run(['wtype', '-s', '120', '-k', 'Escape'], check=True)
            wait_for(lambda: not layers.launcher.actions and icons() == hidden)

            desktop.preferences.update('dodge', 0)
            desktop.preferences.update('size', 1)
            wait_for(lambda: client.get_allocated_height() == baseline)
            self.assertIn(b'Work area probe', subprocess.check_output(
                ['wlrctl', 'toplevel', 'list', 'state:active']))
        finally:
            client.destroy()
        wait_for(lambda: not desktop.launcher._transient_order)
        subprocess.run(['wlr-randr', '--output', 'HEADLESS-1', '--on', '--transform', '90',
                        '--pos', '1280,0', '--scale', '1.5'], check=True)
        wait_for(lambda: layers.sizes.get('HEADLESS-1') == (480, 853))
        wait_for(lambda: layers.scales == {'HEADLESS-1': 2, 'HEADLESS-2': 1})
        wait_for(lambda: has_dock(capture('HEADLESS-1')))
        wait_for(lambda: layers.launcher.overflow.get('HEADLESS-1'))
        self.assertFalse(layers.launcher.overflow['HEADLESS-2'])
        desktop.background = 'Dawn'
        layers.update_wallpaper()
        wait_for(lambda: capture('HEADLESS-2').getpixel((100, 200))[0] > 120)
        self.assertIs(desktop.layers, layers)
        layers.process.kill()
        wait_for(lambda: desktop.layers is None and len(desktop.views) == 2 and all(
            v.bg and v.panel.get_mapped() and v.dock.get_mapped() and v.wall.get_mapped()
            for v in desktop.views.values()))
        self.assertEqual(len(desktop.global_menu.views), 2)
        self.assertTrue(all(v.buttons for v in desktop.views.values()))


if __name__ == '__main__':
    unittest.main()
