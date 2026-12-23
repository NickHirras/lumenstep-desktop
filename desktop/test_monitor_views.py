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

        self.addCleanup(desktop.layers.stop)

        def check(count):
            wait_for(lambda: len(desktop.views) == len(desktop.layers.sizes) == count)
            self.assertEqual(desktop.global_menu.views, [desktop.layers.panel])
            self.assertTrue(all(view.monitor == key for key, view in desktop.views.items()))

        check(2)
        wait_for(lambda: desktop.monitor_for_output('HEADLESS-1') is not None)
        target = desktop.monitor_for_output('HEADLESS-1')
        self.assertEqual(desktop.switcher._resolve_monitor('HEADLESS-1')[0], target)
        self.assertEqual(desktop.unresponsive._find_monitor('HEADLESS-1'), target)
        desktop.identify(live)
        desktop.layers.controls.dispatch(dict(kind='panelIndicator', key='sound',
                                               button=1, output='HEADLESS-1', x=1000))
        self.assertEqual(desktop.layers.controls.output, 'HEADLESS-1')
        subprocess.run(['wlr-randr', '--output', 'HEADLESS-1', '--off'], check=True)
        check(1)
        desktop.layers.controls.tick()
        self.assertIsNone(desktop.layers.controls.output)
        subprocess.run(['wlr-randr', '--output', 'HEADLESS-1', '--on', '--transform', '90',
                        '--pos', '1280,0'], check=True)
        check(2)
        wait_for(lambda: any(w < h for w, h in desktop.layers.sizes.values()))


if __name__ == '__main__':
    unittest.main()
