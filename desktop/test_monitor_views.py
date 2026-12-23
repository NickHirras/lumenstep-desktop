# SPDX-License-Identifier: GPL-2.0-or-later
"""Run only on the disposable two-output compositor in displays-test."""
import os
import subprocess
import time
import unittest
from unittest.mock import patch
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()


@unittest.skipUnless(os.getenv('LUMEN_PODMAN_INTEGRATION'), 'Requires isolated headless labwc')
class MonitorViewTest(unittest.TestCase):
    def test_hotplug(self):
        import shell
        from settings import D

        def wait_for(condition):
            deadline = time.monotonic() + 5
            while time.monotonic() < deadline:
                while shell.Gtk.events_pending():
                    shell.Gtk.main_iteration_do(False)
                if condition():
                    return
                time.sleep(.02)
            self.fail('Timed out waiting for desktop surfaces')

        backend = D.WlrRandrBackend()
        live = backend.query()
        self.assertEqual({o.name for o in live}, {'HEADLESS-1', 'HEADLESS-2'})
        self.addCleanup(backend.apply, live, live, include_modes=False)
        with patch.object(shell, 'choose_startup_app', return_value=None):
            desktop = shell.Desktop()

        def check(count):
            wait_for(lambda: len(desktop.views) == count and all(
                v.bg and v.panel.get_mapped() and v.dock.get_mapped()
                for v in desktop.views.values()))
            self.assertEqual(len(desktop.global_menu.views), count)
            self.assertEqual(len(desktop.capture.indicators), count)
            self.assertEqual(len(desktop.tray.boxes), count)
            for monitor, view in desktop.views.items():
                for window in (view.wall, view.panel, view.dock):
                    self.assertEqual(shell.Layer.get_monitor(window), monitor)
                self.assertTrue(view.buttons)
                self.assertTrue(view.clock_label.get_text())
                self.assertLessEqual(view.dock.get_allocated_width(), monitor.get_geometry().width)

        check(2)
        wait_for(lambda: desktop.monitor_for_output('HEADLESS-1') is not None)
        target = desktop.monitor_for_output('HEADLESS-1')
        self.assertEqual(desktop.switcher._resolve_monitor('HEADLESS-1')[0], target)
        self.assertEqual(desktop.unresponsive._find_monitor('HEADLESS-1'), target)
        desktop.identify(live)
        self.assertTrue(all(v.badge for v in desktop.views.values()))
        for view in desktop.views.values():
            view.hide_badge()
        buttons = desktop.views[target].panel.get_child().get_children()
        sound = next(b for b in buttons if b.get_accessible().get_name() == 'Media controls')
        sound.clicked()
        self.assertTrue(desktop.settings.popover.get_visible())
        subprocess.run(['wlr-randr', '--output', 'HEADLESS-1', '--off'], check=True)
        check(1)
        self.assertIsNone(desktop.settings._panel_keyboard)
        self.assertFalse(desktop.settings.popover.get_visible())
        subprocess.run(['wlr-randr', '--output', 'HEADLESS-1', '--on', '--transform', '90',
                        '--pos', '1280,0'], check=True)
        check(2)
        wait_for(lambda: any(v.bg.get_width() < v.bg.get_height() for v in desktop.views.values()))


if __name__ == '__main__':
    unittest.main()
