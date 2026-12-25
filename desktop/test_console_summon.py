# SPDX-License-Identifier: GPL-2.0-or-later
"""Summon behavior and a walkthrough for the disposable console-test desktop."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import Mock, patch
import xml.etree.ElementTree as ET

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate()

from console_summon import APP_ID, ARGS, Summon
from input_devices import Profile, SUMMON


class ShortcutTests(unittest.TestCase):
    @patch('input_devices.reload_compositor', return_value=True)
    def test_profile_and_live_reload(self, reload):
        with tempfile.TemporaryDirectory() as folder:
            home = Path(folder)
            profile = Profile(home / 'run', home)
            profile.start()
            profile.change('layout', 'us')
            profile.change('second', 'fr')
            profile.change('summonHeight', 72)
            reload.assert_not_called()
            for i, key in enumerate(SUMMON):
                profile.change('summon', i)
                tree = ET.parse(profile.config / 'rc.xml')
                bindings = tree.findall('keyboard/keybind')
                keys = [b.get('key') for b in bindings]
                self.assertEqual(len(keys), len(set(keys)))
                self.assertNotIn('W-space', keys)
                actual = [b.get('key') for b in bindings
                          if b.find('action').get('command', '').endswith(' summon')]
                self.assertEqual(actual, [] if key == 'off' else [key or 'W-F12'])
            self.assertEqual(reload.call_count, len(SUMMON))
            for key, value in [('summon', 'W-l'), ('summon', 'W-space'),
                               ('summonHeight', 29), ('summonHeight', 91)]:
                with self.assertRaises(ValueError):
                    profile.change(key, value)
            saved = Profile(home / 'next', home)
            saved.start()
            self.assertIn('grp:win_space_toggle', (saved.config / 'environment').read_text())
            self.assertEqual(saved.snapshot()['summonHeight'], 72)
            self.assertEqual(saved.values['summon'], 'off')


class SummonTests(unittest.TestCase):
    def setUp(self):
        self.desktop = d = Mock()
        d.capture.locked.return_value = d.file_manager._session_modal_blocking.return_value = False
        d.notifications.sharing_privacy = False
        d.workspaces.active = 0
        d.settings.inputs.values = {}
        self.switcher = d.switcher
        self.switcher.resolver.display_name.return_value = 'Editor'
        self.editor = dict(id=1, pid=21, app_id='LumenEditor', title='Unshared document', focused=True,
                           workspace=0, placement=[17, 1600, 1000, 100, 120, 800, 480])
        self.console = dict(id=2, pid=22, app_id=APP_ID, workspace=0, focused=False,
                            placement=[17, 1600, 1000, 30, 50, 980, 620])
        self.switcher.live_windows = [self.editor]
        self.switcher.snapshot_session.side_effect = lambda done: done(self.switcher.live_windows)
        self.launch = Mock(return_value=Mock(pid=22))
        self.summon = Summon(d, self.launch)
        for name in ('child_watch_add', 'timeout_add_seconds'):
            watcher = patch('console_summon.GLib.' + name)
            watcher.start()
            self.addCleanup(watcher.stop)

    def mapped(self):
        self.summon.toggle()
        self.launch.assert_called_once_with(ARGS)
        self.editor['focused'] = False
        self.console['focused'] = True
        self.switcher.live_windows.append(self.console)
        self.summon.changed(self.switcher.live_windows)

    def test_hide_and_restore(self):
        self.assertEqual(self.summon.menu_label(), 'Summon Lumen     Super+F12')
        self.mapped()
        self.desktop.settings.inputs.values['summon'] = 'W-F11'
        self.assertEqual(self.summon.menu_label(), 'Hide Lumen     Super+F11')
        self.switcher.send_command.assert_called_with('restore_view 2 17 1600 1000 310 75 980 550 0 0 summon')
        self.assertEqual(self.summon.target(), dict(id=1, app_id='LumenEditor', app='Editor'))
        self.switcher.resolver.display_name.assert_called_once_with('LumenEditor', '')
        self.summon.toggle()
        self.switcher.minimize_view.assert_called_once_with(2)
        self.switcher.focus_view.assert_called_with(1)
        self.assertFalse(self.summon.target())
        self.console.update(focused=False, minimized=True)
        self.editor['focused'] = True
        self.desktop.settings.inputs.values['summon'] = 'off'
        self.assertEqual(self.summon.menu_label(), 'Summon Lumen')
        self.summon.toggle()
        self.switcher.send_command.assert_called_with('restore_view 2 17 1600 1000 310 63 980 620 0 0 summon')
        self.switcher.focus_view.assert_called_with(2)
        self.desktop.settings.inputs.values['summonHeight'] = 70
        self.summon.toggle()
        self.switcher.send_command.assert_called_with('restore_view 2 17 1600 1000 310 50 980 700 0 0 summon')
        self.launch.assert_called_once()

    def test_second_press_while_mapping_hides_once(self):
        self.summon.toggle()
        self.summon._timeout(self.launch.return_value)
        self.mapped()
        self.switcher.minimize_view.assert_called_once_with(2)
        self.switcher.focus_view.assert_called_with(1)

    def test_guards(self):
        self.desktop.capture.locked.return_value = True
        self.summon.toggle()
        self.desktop.capture.locked.return_value = False
        self.desktop.file_manager._session_modal_blocking.return_value = True
        self.summon.toggle()
        self.launch.assert_not_called()
        self.desktop.file_manager._session_modal_blocking.return_value = False
        self.mapped()
        self.desktop.notifications.sharing_privacy = True
        self.assertFalse(self.summon.target())
        self.desktop.notifications.sharing_privacy = False
        self.assertTrue(self.summon.target())
        for update in (dict(pid=42), dict(id=7), dict(workspace=1), dict(app_id='org.keepassxc'),
                       dict(title='Incognito'), dict(protected=True), dict(private=True),
                       dict(minimized=True), dict(transient=True)):
            with self.subTest(update):
                self.switcher.live_windows = [dict(self.editor, **update), self.console]
                self.assertFalse(self.summon.target())
        self.switcher.live_windows = [self.editor, self.console]
        self.switcher.sock = object()
        self.assertFalse(self.summon.target())
        self.summon.toggle()
        self.assertNotIn(unittest.mock.call(1), self.switcher.focus_view.call_args_list)

    def test_spoofed_window_and_ordinary_terminal_are_untouched(self):
        self.switcher.live_windows.extend([dict(self.console, id=3, pid=-1),
                                           dict(self.console, id=4, pid=99, app_id='LumenTerminal')])
        self.mapped()
        self.switcher.focus_view.assert_called_once_with(2)

    def test_launch_failure_retries(self):
        self.launch.side_effect = FileNotFoundError()
        self.summon.toggle()
        self.desktop.notifications.notify.assert_called_once()
        self.assertIsNone(self.summon.previous)
        self.launch.side_effect = None
        self.summon.toggle()
        self.assertEqual(self.launch.call_count, 2)
        self.summon._exited(22, 256, self.launch.return_value)
        self.assertFalse(self.summon.starting)
        self.assertIsNone(self.summon.proc)
        self.assertEqual(self.desktop.notifications.notify.call_count, 2)


def check_session():
    """Drive the real global binding and TUI inside desktop/console-test."""
    testenv.isolate(integration=True)
    assert os.environ.get('WLR_BACKENDS') == 'headless' and Path('/run/.containerenv').exists()
    from console_cli import rpc

    def wait_for(predicate):
        end = time.monotonic() + 10
        while time.monotonic() < end:
            rows = rpc(['windows'])['windows']
            if predicate(rows):
                return rows
            time.sleep(.12)
        raise AssertionError(rows)

    def focused(app):
        return lambda rows: any(w['app_id'] == app and w['focused'] for w in rows)

    def toggle():
        subprocess.run(['wtype', '-M', 'logo', '-k', 'F12', '-m', 'logo'], check=True)

    rows = wait_for(focused('LumenEditor'))
    editor = next(w for w in rows if w['focused'])
    toggle()
    rows = wait_for(focused(APP_ID))
    view, = [w for w in rows if w['app_id'] == APP_ID]
    time.sleep(.8)
    assert rpc(['_summon_target']) == dict(id=editor['id'], app='Editor', app_id='LumenEditor')
    subprocess.run(['wtype', '-d', '20', '/windows focus '], check=True)
    toggle()
    rows = wait_for(focused('LumenEditor'))
    assert any(w['id'] == view['id'] and w['minimized'] for w in rows)
    assert not rpc(['_summon_target'])
    toggle()
    rows = wait_for(focused(APP_ID))
    assert [w['id'] for w in rows if w['app_id'] == APP_ID] == [view['id']]
    time.sleep(.45)
    subprocess.run(['grim', '/out/summon.png'], check=True)
    # Complete the draft across the boundary. A new TUI cannot focus Editor.
    subprocess.run(['wtype', '-d', '20', f"@{editor['id']}", '-k', 'Return'], check=True)
    wait_for(focused('LumenEditor'))
    rpc(['windows', 'focus', f"@{view['id']}"])
    wait_for(focused(APP_ID))
    subprocess.run(['wtype', '-s', '200', '-M', 'ctrl', '-k', 'd', '-m', 'ctrl'], check=True)
    wait_for(lambda rows: all(w['app_id'] != APP_ID for w in rows))
