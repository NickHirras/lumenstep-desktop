# SPDX-License-Identifier: GPL-2.0-or-later
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate()

from native_tablet import NativeTablet, output_for


class NativeTabletTest(unittest.TestCase):
    def setUp(self):
        self.desktop = SimpleNamespace(
            osk=SimpleNamespace(as_tablet=Mock(return_value=True)),
            preferences=SimpleNamespace(position='bottom', tablet_dock='automatic', dodge=True),
            lock_path=Mock(),
            tablet_gesture=Mock(),
            tile_pairs=SimpleNamespace(_drag=None),
        )
        self.desktop.lock_path.exists.return_value = False
        self.layers = SimpleNamespace(desktop=self.desktop, sizes={'HDMI-A-1': (), 'eDP-1': ()}, send=Mock())
        self.tablet = NativeTablet(self.layers)

    def test_only_internal_display_gets_navigation(self):
        self.assertEqual(output_for(self.desktop, self.layers.sizes), 'eDP-1')
        self.assertEqual(output_for(self.desktop, {'HDMI-A-1': ()}), '')
        self.assertEqual(output_for(self.desktop, {'DSI': ()}), 'DSI')

    def test_only_conflicting_desktop_override_hides_navigation(self):
        self.desktop.preferences.tablet_dock = 'desktop'
        self.assertEqual(output_for(self.desktop, self.layers.sizes), '')
        self.desktop.preferences.position = 'left'
        self.assertEqual(output_for(self.desktop, self.layers.sizes), 'eDP-1')
        self.desktop.preferences.position = 'bottom'
        self.desktop.preferences.dodge = False
        self.assertEqual(output_for(self.desktop, self.layers.sizes), 'eDP-1')

    def test_sync_only_sends_changes_and_unfolding_hides(self):
        self.tablet.sync()
        self.tablet.sync()
        self.layers.send.assert_called_once_with('tabletHandle', output='eDP-1')
        self.desktop.osk.as_tablet.return_value = False
        self.tablet.sync()
        self.layers.send.assert_called_with('tabletHandle', output='')

    def test_dispatch_checks_current_output_action_lock_and_drag(self):
        self.tablet.sync()
        self.tablet.dispatch(dict(output='HDMI-A-1', action='previous'))
        self.tablet.dispatch(dict(output='eDP-1', action='bad'))
        self.desktop.tile_pairs._drag = {'active': True}
        self.tablet.dispatch(dict(output='eDP-1', action='previous'))
        self.desktop.tile_pairs._drag = None
        self.desktop.lock_path.exists.return_value = True
        self.tablet.dispatch(dict(output='eDP-1', action='overview'))
        self.desktop.tablet_gesture.assert_not_called()
        self.tablet.sync()
        self.layers.send.assert_called_with('tabletHandle', output='')
        self.desktop.lock_path.exists.return_value = False
        self.tablet.sync()
        for action in ('previous', 'next', 'home', 'overview'):
            self.tablet.dispatch(dict(output='eDP-1', action=action))
            self.desktop.tablet_gesture.assert_called_with(action, 'eDP-1')
        self.assertEqual(self.desktop.tablet_gesture.call_count, 4)
        del self.layers.sizes['eDP-1']
        self.tablet.dispatch(dict(output='eDP-1', action='home'))
        self.assertEqual(self.desktop.tablet_gesture.call_count, 4)


if __name__ == '__main__':
    unittest.main()
