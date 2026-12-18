# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit tests for login snapshots, exclusions and window matching."""
import json
from pathlib import Path
import plistlib
from tempfile import TemporaryDirectory
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch

import preferences
import session_restore as session
from switcher import AppResolver, WindowSwitcher

PROGRAMS = {'Editor': ('LumenEditor', []), 'Camera': ('LumenCamera', []),
            'Terminal': ('LumenTerminal', []), 'Files': ('GWorkspace', [])}
BOX = [4294967295, 1600, 900, -20, 300, 900, 500]


class RestoreTests(unittest.TestCase):
    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.desktop = Mock()
        self.desktop.switcher.live_windows = []
        self.desktop.switcher.resolver = AppResolver()
        self.desktop.launcher.catalog.apps = {'org.example.browser.desktop': SimpleNamespace(get_executable=lambda: 'other')}
        self.path = self.root / 'state/session.json'
        self.workspace = session.Workspace(self.desktop, PROGRAMS, self.path)
        self.addCleanup(self.workspace.stop_checkpoints)

    def test_private_one_use(self):
        path = self.root / 'state/session.json'
        state = self.workspace.snapshot([dict(app_id='LumenEditor', placement=BOX, title='secret')])
        session.save(state, path)
        self.assertEqual(path.stat().st_mode & 0o777, 0o600)
        self.assertNotIn('secret', path.read_text())
        self.assertEqual(session.consume(path), state)
        self.assertIsNone(session.consume(path))
        for bad in ('{', '[]', '{"version":2,"windows":[]}'):
            path.write_text(bad)
            self.assertIsNone(session.consume(path))
            self.assertFalse(path.exists())

    @patch.object(session.GLib, 'timeout_add_seconds')
    def test_groups_are_local_and_unambiguous(self, timer):
        tile = [987654321, 0, 0, 3000000, 4000000, 3000000]
        windows = [dict(app_id='LumenEditor', id=17, placement=BOX, tile=tile, title='private'),
                   dict(app_id='GWorkspace', id=29, placement=BOX, tile=[*tile[:2], 1, *tile[3:]])]
        state = self.workspace.snapshot(windows)
        self.assertNotIn('987654321', json.dumps(state))
        self.assertNotIn('private', json.dumps(state))
        self.assertEqual([w['tile'][0] for w in state['windows']], [1, 1])
        ambiguous = self.workspace.snapshot(windows + [windows[0]])
        self.assertNotIn('tile', ambiguous['windows'][0])
        self.workspace.restore(state)
        self.desktop.switcher.live_windows = windows
        self.workspace.place()
        commands = [c.args[0] for c in self.desktop.switcher.send_command.call_args_list]
        self.assertTrue(commands[0].endswith(' 1 0 0 3000000 4000000 3000000'))
        self.assertFalse(session.valid_tile([1, 0, 0, 3, 4, '5\nclose_view 1']))

    def test_startup_opt_in(self):
        with patch.object(preferences, 'PROFILE', self.root / 'desktop.json'):
            prefs = preferences.Preferences(self.desktop, True, PROGRAMS)
            self.assertEqual(prefs.startup, 'Automatic')
            prefs.update('startup', prefs.startups.index(preferences.RESTORE))
            self.desktop.startup_changed.assert_called_once()
            self.assertEqual(preferences.load(True, PROGRAMS)[1], preferences.RESTORE)
            self.assertEqual(preferences.load(False, PROGRAMS)[1], 'Automatic')

    def test_periodic_recovery(self):
        windows = [dict(app_id='LumenEditor', placement=BOX, title='private')]
        workspace = self.workspace
        workspace.start_checkpoints()
        workspace.pending['Files'].append({})
        workspace.checkpoint()
        self.desktop.switcher.snapshot_session.assert_not_called()
        workspace.pending.clear()
        workspace.checkpoint()
        callback = self.desktop.switcher.snapshot_session.call_args.args[0]
        with patch.object(session, 'save', wraps=session.save) as save:
            callback(windows)
            callback(windows)
            callback(None)  # An unavailable compositor must preserve the last good file.
            workspace.stop_checkpoints()
            save.assert_called_once()
        self.assertNotIn('private', self.path.read_text())
        state = session.consume(self.path, recover=True)
        self.assertTrue(state.pop('checkpoint'))
        self.assertEqual(state, workspace.snapshot(windows))
        self.assertIsNone(session.consume(self.path, recover=True))

    def test_empty_or_disabled_checkpoint(self):
        workspace = self.workspace
        windows = [dict(app_id='LumenEditor', placement=BOX)]
        workspace.start_checkpoints()
        workspace.capture_checkpoint(windows)
        workspace.capture_checkpoint([])
        workspace.stop_checkpoints()
        self.assertFalse(self.path.exists())
        workspace.start_checkpoints()
        workspace.capture_checkpoint(windows)
        workspace.forget()
        workspace.capture_checkpoint(windows)  # Reply arrives after opt-out.
        self.assertFalse(self.path.exists())
        workspace.write_checkpoint(workspace.snapshot(windows))
        self.assertTrue(self.path.exists())
        self.assertIsNone(session.consume(self.path, recover=False))
        self.assertFalse(self.path.exists())

    def test_logout_during_checkpoint(self):
        switcher = WindowSwitcher.__new__(WindowSwitcher)
        switcher._snapshot_callbacks = []
        switcher.send_command = Mock(return_value=True)
        checkpoint, logout = Mock(), Mock()
        switcher.snapshot_session(checkpoint)
        switcher.snapshot_session(logout)
        switcher.send_command.assert_called_once_with('session_windows')
        switcher._complete_snapshot([])
        checkpoint.assert_called_once_with([])
        logout.assert_called_once_with([])

    def test_logout_overrides_and_cancel(self):
        import shell
        with patch.object(shell, 'PERSONAL', True), \
                patch.object(shell.subprocess, 'check_output', return_value=b'Editor'), \
                patch.object(shell.Gtk, 'MessageDialog') as dialog, \
                patch.object(shell.Gtk.CheckButton, 'new_with_mnemonic') as checkbox:
            for pref, reopen, accept in [('None', True, True), (preferences.RESTORE, False, True),
                                         (preferences.RESTORE, True, False)]:
                desktop = Mock()
                desktop.layers = None
                desktop.confirm_logout = lambda remember: shell.Desktop.confirm_logout(desktop, remember)
                desktop.preferences.startup = pref
                toggle = checkbox.return_value
                toggle.get_active.return_value = reopen
                dialog.return_value.run.return_value = (shell.Gtk.ResponseType.ACCEPT if accept
                                                       else shell.Gtk.ResponseType.CANCEL)
                shell.Desktop.logout(desktop)
                toggle.set_active.assert_called_with(pref == preferences.RESTORE)
                self.assertEqual(desktop.switcher.snapshot_session.called, reopen and accept)
                self.assertEqual(desktop.end_session.called, not reopen and accept)
                self.assertEqual(desktop.workspace.forget.called, not reopen and accept)
                self.assertEqual(desktop.workspace.stop_checkpoints.called, reopen and accept)
                self.assertEqual(desktop.preferences.startup, pref)

    def test_exclusions(self):
        windows = [dict(app_id=a) for a in ('LumenCamera', 'LumenCapture', 'LumenTerminal',
                                             'unregistered', 'browser', '')]
        windows.extend([dict(app_id='GWorkspace', transient=True),
                        dict(app_id='LumenEditor', unresponsive=True)])
        self.assertEqual(self.workspace.snapshot(windows)['windows'], [])

    @patch.object(session.GLib, 'timeout_add_seconds')
    def test_register_once_and_place_multiple(self, timer):
        windows = [dict(app_id='org.example.browser', id=i, placement=BOX, minimized=i == 2)
                   for i in (2, 1)]
        state = self.workspace.snapshot(windows)
        state['windows'].extend([dict(app='unknown.desktop'), dict(app='Camera'),
                                 dict(app='Editor'), dict(app='sh -c bad')])
        self.desktop.switcher.live_windows = [dict(app_id='LumenEditor', id=3)]
        self.workspace.restore(state)
        self.desktop.launcher.launch.assert_called_once_with('org.example.browser.desktop')
        self.desktop.open.assert_not_called()
        self.desktop.switcher.live_windows = windows
        self.workspace.place()
        self.workspace.place()
        commands = [c.args[0] for c in self.desktop.switcher.send_command.call_args_list]
        self.assertEqual(commands, ['restore_view 1 4294967295 1600 900 -20 300 900 500 0 0',
                                    'restore_view 2 4294967295 1600 900 -20 300 900 500 0 1'])

    def test_short_gtk_id(self):
        apps = self.desktop.launcher.catalog.apps
        apps['org.xfce.mousepad.desktop'] = SimpleNamespace(get_executable=lambda: '/usr/bin/mousepad')
        window = dict(app_id='mousepad')
        self.assertEqual(self.workspace.identify(window), 'org.xfce.mousepad.desktop')
        apps['other.mousepad.desktop'] = apps['org.xfce.mousepad.desktop']
        self.assertIsNone(self.workspace.identify(window))

    def test_untrusted_coordinates(self):
        for box in (None, [], [0] * 7, [1, 2, 3, '4\nclose_view 1', 5, 6, 7],
                    [1, 2, 3, 4, 5, 6, 1 << 40]):
            self.assertFalse(session.valid_placement(box))

    def test_terminal_checkpoint(self):
        panes = [dict(host='private', id='remote', cwd='/secret'), dict(host='', id='local', cwd='/work')]
        layout = [dict(tabs=[dict(panes=panes)])]
        with patch.object(session, 'TERMINAL', self.root):
            (self.root / '42.plist').write_bytes(plistlib.dumps(layout))
            win = dict(app_id='LumenTerminal', pid=42)
            state = self.workspace.snapshot([win, win])
            self.assertEqual(len(state['terminal']), 1)
            self.assertNotIn('private', json.dumps(state))
            self.assertNotIn('secret', json.dumps(state))
            self.assertIn('/work', json.dumps(state))
            self.assertFalse(session.app_layout('Terminal', 43))


class NativeDialogTests(unittest.TestCase):
    def setUp(self):
        from appearance import compute_palette, DEFAULT_ACCENT
        from native_dialogs import NativeDialogs
        self.layers = Mock()
        self.desktop = self.layers.desktop
        appearance = self.desktop.settings.appearance
        appearance.state = {'font_family': 'Inter'}
        appearance.effective_palette.return_value = compute_palette('light', DEFAULT_ACCENT, False)
        self.dialogs = NativeDialogs(self.layers)

    def test_stale_confirmation_cannot_quit_new_target(self):
        self.dialogs.show('force')
        old = self.dialogs.serial
        self.dialogs.hide('force')
        self.dialogs.show('force')
        self.dialogs.dispatch(dict(name='force', action='primary', serial=old))
        self.desktop.unresponsive._activate_primary.assert_not_called()
        self.dialogs.dispatch(dict(name='force', action='primary', serial=self.dialogs.serial))
        self.desktop.unresponsive._activate_primary.assert_called_once()

    def test_fallback_with_restore_pending(self):
        state = {'windows': [{'app': 'Example', 'private': 'secret'}]}
        self.dialogs.offer_restore(state)
        self.assertNotIn('secret', repr(self.layers.send.call_args))
        self.assertIsNone(self.dialogs.timer)
        with patch('native_dialogs.GLib.timeout_add', return_value=42) as start, \
                patch('native_dialogs.GLib.source_remove') as stop:
            for _ in range(2):
                self.dialogs.dispatch(dict(name='restore', action='shown', serial=self.dialogs.serial))
            start.assert_called_once_with(3000, self.dialogs.resume)
            self.dialogs.fallback()
            stop.assert_called_once_with(42)
        self.desktop.offer_restore.assert_called_once_with(state)
        self.desktop.workspace.restore.assert_not_called()

    def test_cancelled_logout_cannot_be_accepted_later(self):
        self.dialogs.offer_logout(True)
        serial = self.dialogs.serial
        self.dialogs.dispatch(dict(name='logout', serial=serial, action='cancel'))
        self.dialogs.dispatch(dict(name='logout', serial=serial, action='primary', remember=1))
        self.desktop.confirm_logout.assert_not_called()
        self.dialogs.offer_logout(True)
        self.dialogs.dispatch(dict(name='logout', serial=self.dialogs.serial, action='primary', remember=0))
        self.desktop.confirm_logout.assert_called_once_with(False)


if __name__ == '__main__':
    unittest.main()
