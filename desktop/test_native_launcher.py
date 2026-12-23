# SPDX-License-Identifier: GPL-2.0-or-later
"""Installed launcher contract with an in-memory catalog and no real profile."""
import unittest
from unittest.mock import Mock, patch
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import gi
gi.require_version('Gtk', '3.0')
gi.require_version('GtkLayerShell', '0.1')
from native_launcher import NativeLauncher, GRID, SETTINGS


class NativeLauncherTest(unittest.TestCase):
    def setUp(self):
        self.layers = Mock(sizes={'screen': (1600, 1000)}, scales={'screen': 1})
        self.desktop = self.layers.desktop
        self.desktop.layers = self.layers
        self.desktop.dock_names = []
        self.apps = self.desktop.launcher
        self.apps.status.return_value = (0, False)
        self.keys = [f'app{i}.desktop' for i in range(25)]
        self.apps.catalog.apps = dict.fromkeys(self.keys + [SETTINGS])
        self.apps.catalog.groups = {'Other': self.keys}
        self.apps.catalog.search.return_value = self.keys
        self.apps._pinned_keys.return_value = self.keys[:3]
        self.launcher = NativeLauncher(self.layers)
        self.launcher.tile = Mock(side_effect=lambda key: dict(key=key))
        self.launcher.dock = Mock()

    def test_ranked_pages_and_key_bursts(self):
        self.launcher.dispatch(dict(kind='activate', key=GRID, output='screen'))
        message = self.layers.send.call_args.kwargs
        self.assertTrue(message['show'])
        self.assertEqual(message['total'], 25)
        self.assertEqual(len(message['rows']), 20)
        self.assertTrue(message['rows'][2]['pinned'])
        self.assertFalse(message['rows'][3]['pinned'])
        with patch('native_launcher.GLib.idle_add') as idle:
            for seq, query in enumerate(('a', 'ab', 'abc'), 1):
                self.launcher.dispatch(dict(kind='launcherQuery', query=query, sequence=seq, group=1, start=22))
            idle.assert_called_once()
            idle.call_args.args[0]()
        self.apps.catalog.search.assert_called_with('abc', 'Other')
        message = self.layers.send.call_args.kwargs
        self.assertEqual(message['sequence'], 3)
        self.assertFalse(message['show'])
        self.assertEqual([row['key'] for row in message['rows']], self.keys[22:])

    def test_stale_catalog_and_fixed_tiles(self):
        self.launcher.toggle()
        self.launcher.dispatch(dict(kind='launcherPin', key=SETTINGS))
        self.launcher.dispatch(dict(kind='reorder', key=self.keys[0], target=SETTINGS))
        self.launcher.dispatch(dict(kind='reorder', key=self.keys[4], target=self.keys[0]))
        self.launcher.dispatch(dict(kind='launcherMove', key=self.keys[0], direction=-1))
        self.apps.change.assert_not_called()
        self.launcher.dispatch(dict(kind='launcherMove', key=self.keys[0], direction=1))
        self.apps.change.assert_called_once_with(self.keys[0], self.keys[1])
        del self.apps.catalog.apps[self.keys[0]]
        self.launcher.dispatch(dict(kind='launcherOpen', key=self.keys[0]))
        self.apps.activate_app.assert_not_called()
        self.launcher.dispatch(dict(kind='launcherOpen', key=self.keys[1]))
        self.apps.activate_app.assert_called_once_with(self.keys[1])
        self.assertIsNone(self.launcher.search)

    def test_overflow_folder_keeps_the_invoking_output_and_anchor(self):
        from dock_stacks import folder_key
        from launcher import Launcher, MORE

        folder = folder_key('/tmp/Downloads')
        self.apps.menu_items.side_effect = lambda *a, **kw: Launcher.menu_items(self.apps, *a, **kw)
        self.apps.title.return_value = 'Downloads'
        self.launcher.overflow['other'] = [folder]
        self.layers.launcher = self.launcher
        self.apps.desktop = self.desktop
        self.launcher.open_stack = Mock()
        self.launcher.menu(MORE, dict(output='other', offset=120, bottom=73), context=False)
        self.launcher.dispatch(dict(kind='launcherAction', generation=self.launcher.generation, index=0))
        key, anchor = self.launcher.open_stack.call_args.args
        self.assertEqual(key, folder)
        self.assertEqual((anchor['output'], anchor['offset'], anchor['bottom']), ('other', 120, 73))

    def test_chooser_revalidates_live_rows(self):
        action = Mock()
        self.apps.status.return_value = (2, True)
        self.apps.menu_items.return_value = [('window:1', 'First', action), ('window:2', 'Second', action)]
        self.launcher.dispatch(dict(kind='activate', key=self.keys[0], output='screen'))
        self.apps.activate_app.assert_not_called()
        first = self.layers.send.call_args.kwargs
        self.assertTrue(first['show'])
        self.assertFalse(first['context'])
        self.apps.menu_items.return_value = [('window:2', 'Revised', action)]
        self.launcher.refresh_menu()
        current = self.layers.send.call_args.kwargs
        self.assertFalse(current['show'])
        self.assertEqual(current['rows'], [dict(key='window:2', title='Revised')])
        self.launcher.dispatch(dict(kind='launcherAction', index=0, generation=first['generation']))
        action.assert_not_called()
        self.apps.menu_items.return_value = []
        self.launcher.refresh_menu()
        self.layers.send.assert_called_with('launcherHide')
        self.assertFalse(self.launcher.actions)

    def test_menu_actions_expire_at_next_open_or_dismissal(self):
        action = Mock()
        self.apps.menu_items.return_value = [('new', 'New Window', action)]
        request = dict(kind='launcherContext', key=self.keys[0], output='screen', offset=20, bottom=100)
        self.launcher.dispatch(request)
        first = self.layers.send.call_args.kwargs['generation']
        self.launcher.dispatch(request)
        second = self.layers.send.call_args.kwargs['generation']
        self.launcher.dispatch(dict(kind='launcherAction', index=0, generation=first))
        self.launcher.dispatch(dict(kind='launcherAction', index=-1, generation=second))
        action.assert_not_called()
        self.launcher.dispatch(dict(kind='launcherAction', index=0, generation=second))
        self.launcher.dispatch(dict(kind='launcherAction', index=0, generation=second))
        action.assert_called_once()
        self.launcher.dispatch(request)
        self.launcher.dispatch(dict(kind='launcherClosed'))
        self.launcher.dispatch(dict(kind='launcherAction', index=0, generation=second+1))
        action.assert_called_once()


if __name__ == '__main__':
    unittest.main()
