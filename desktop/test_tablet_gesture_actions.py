# SPDX-License-Identifier: GPL-2.0-or-later
"""Shell dispatch and switcher socket commands for completed tablet gestures."""
import json
from pathlib import Path
import sys
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, call, patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate()

from shell import Desktop
from switcher import WindowSwitcher


def window(wid, **fields):
    return dict(id=wid, output='eDP-1', workspace=0, pid=100 + wid) | fields


class TabletGestureActions(unittest.TestCase):
    def setUp(self):
        self.desktop = Desktop.__new__(Desktop)
        self.desktop.lock_path = Mock()
        self.desktop.lock_path.exists.return_value = False
        self.desktop.workspaces = SimpleNamespace(active=0)
        self.launcher = SimpleNamespace(search=None, context=None, stack=None, toggle=Mock())
        self.desktop.layers = SimpleNamespace(
            sizes={'eDP-1': (1200, 800), 'HDMI-A-1': (1920, 1080)},
            launcher=self.launcher, panel=SimpleNamespace(popup=False),
            controls=SimpleNamespace(output=None), dialogs=SimpleNamespace(visible={}),
        )
        with (patch('switcher.Arrangements') as arrangements, patch('switcher.SpatialOverview') as overview,
              patch.object(WindowSwitcher, '_connect')):
            arrangements.return_value.window.get_visible.return_value = False
            overview.return_value.is_open = False
            self.desktop.switcher = WindowSwitcher(self.desktop, None)
        self.switcher = self.desktop.switcher
        self.switcher.sync_ssd_icons = Mock()
        self.switcher.send_command = Mock(return_value=True)

    def publish(self, *windows):
        self.switcher._handle_message(json.dumps(dict(type='windows', windows=windows)).encode())

    def gesture(self, action, output='eDP-1'):
        self.desktop.tablet_gesture(action, output)

    def test_swipes_keep_window_order_when_focus_reorders_it(self):
        first = window(1, app_id='Files')
        second = window(2, app_id='Files')
        third = window(3, minimized=True)
        other_workspace = window(4, workspace=1)
        self.publish(first | {'focused': True}, second, third, other_workspace)
        self.gesture('previous')
        self.publish(second | {'focused': True}, first, third, other_workspace)
        self.gesture('previous')
        self.publish(third | {'focused': True, 'minimized': False}, second, first, other_workspace)
        self.gesture('next')
        self.assertEqual(self.switcher.send_command.call_args_list,
                         [call('focus_view 2'), call('focus_view 3'), call('focus_view 2')])

    def test_normal_activation_restarts_from_latest_order(self):
        first, second, third = window(1), window(2), window(3)
        self.publish(first | {'focused': True}, second, third)
        self.gesture('previous')
        self.publish(second | {'focused': True}, first, third)
        self.publish(third | {'focused': True}, second, first)
        self.gesture('previous')
        self.assertEqual(self.switcher.send_command.call_args_list,
                         [call('focus_view 2'), call('focus_view 2')])

    def test_swipe_before_focus_update_steps_from_requested_target(self):
        self.publish(window(1, focused=True), window(2), window(3))
        self.gesture('previous')
        self.gesture('previous')
        self.assertEqual(self.switcher.send_command.call_args_list,
                         [call('focus_view 2'), call('focus_view 3')])

    def test_home_waits_until_the_output_is_empty(self):
        other_output = window(4, output='HDMI-A-1')
        other_workspace = window(5, workspace=1)
        minimized = window(3, minimized=True)
        self.publish(window(1), window(2, workspace=1, omnipresent=True),
                     minimized, other_output, other_workspace)
        self.gesture('home')
        self.gesture('home')
        self.launcher.toggle.assert_not_called()
        self.assertEqual(self.switcher.send_command.call_args_list,
                         [call('minimize_view 1'), call('minimize_view 2')])
        self.publish(window(1, minimized=True), window(2, minimized=True),
                     minimized, other_output, other_workspace)
        self.gesture('home')
        self.launcher.toggle.assert_called_once_with('eDP-1')

    def test_rejects_locked_popup_and_unknown_output(self):
        self.publish(window(1), window(2))
        self.desktop.lock_path.exists.return_value = True
        self.gesture('overview')
        self.desktop.lock_path.exists.return_value = False
        self.desktop.layers.panel.popup = True
        self.gesture('previous')
        self.desktop.layers.panel.popup = False
        self.desktop.layers.dialogs.visible['logout'] = 1
        self.gesture('home')
        self.desktop.layers.dialogs.visible.clear()
        self.gesture('home', 'unplugged')
        self.switcher.overview.send_cmd.assert_not_called()
        self.switcher.send_command.assert_not_called()
        self.launcher.toggle.assert_not_called()

    def test_pull_preview_never_commits(self):
        self.desktop.layers.send = Mock()
        self.launcher.apps = Mock()
        self.launcher.apps.catalog.search.return_value = ['Files']
        self.launcher.tile = Mock(return_value={'title': 'Files'})
        self.publish(window(1, focused=True))
        self.desktop.tablet_gesture('preview', 'eDP-1', 41)
        self.desktop.layers.send.assert_called_once_with(
            'tabletPull', output='eDP-1', serial=41, apps=False, rows=[])
        self.launcher.tile.assert_not_called()
        self.publish(window(1, minimized=True))
        self.desktop.tablet_gesture('preview', 'eDP-1', 42)
        self.desktop.layers.send.assert_called_with(
            'tabletPull', output='eDP-1', serial=42, apps=True, rows=[{'title': 'Files'}])
        self.switcher.send_command.assert_not_called()
        self.launcher.toggle.assert_not_called()

    def test_overview_uses_existing_open_command(self):
        self.gesture('overview')
        self.switcher.overview.send_cmd.assert_called_once_with({'cmd': 'open'})

    def test_home_requires_a_window_snapshot(self):
        self.gesture('home')
        self.launcher.toggle.assert_not_called()
        self.publish()
        self.gesture('home')
        self.launcher.toggle.assert_called_once_with('eDP-1')
