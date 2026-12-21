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
        self.desktop.layers = None
        self.desktop.views = {}
        self.desktop.preferences.startup = preferences.ASK_RESTORE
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

    def test_fresh_default_preserves_explicit_automatic_and_migrates_legacy_restore(self):
        with patch.object(preferences, 'PROFILE', self.root / 'desktop.json'):
            prefs = preferences.Preferences(self.desktop, True, PROGRAMS)
            self.assertEqual(prefs.startup, preferences.ASK_RESTORE)
            preferences.PROFILE.write_text('{"startup":"Restore my previous session"}')
            self.assertEqual(preferences.load(True, PROGRAMS)[1], preferences.ASK_RESTORE)
            preferences.PROFILE.write_text('{"startup":"Automatic"}')
            self.assertEqual(preferences.load(True, PROGRAMS)[1], 'Automatic')
            prefs.update('startup', prefs.startups.index(preferences.ALWAYS_RESTORE))
            self.desktop.startup_changed.assert_called_once()
            self.assertEqual(preferences.load(True, PROGRAMS), (40, preferences.ALWAYS_RESTORE, False))
            self.assertEqual(preferences.load(False, PROGRAMS)[1], 'Automatic')

    def test_peek_validates_without_consuming_until_answered(self):
        state = self.workspace.snapshot([
            dict(app_id='LumenEditor', id=1, placement=BOX),
            dict(app_id='LumenTerminal', id=2, pid=42, placement=BOX),
        ])
        session.save(state, self.path)
        self.assertEqual(session.peek(self.path), state)
        self.assertTrue(self.path.exists())
        for bad in ('{', '[]', '{"version":2,"windows":[]}'):
            self.path.write_text(bad)
            self.assertIsNone(session.peek(self.path))
            self.assertFalse(self.path.exists())

    def test_format_restore_summary_variants(self):
        self.assertEqual(session.format_restore_summary([]), '')
        self.assertEqual(
            session.format_restore_summary([('Editor', 1)]),
            'Reopen Editor from your previous session?',
        )
        self.assertEqual(
            session.format_restore_summary([('Terminal', 2)]),
            'Reopen Terminal (2 windows) from your previous session?',
        )
        self.assertEqual(
            session.format_restore_summary([('Editor', 1), ('Files', 1)]),
            'Reopen Editor and Files from your previous session?',
        )
        self.assertEqual(
            session.format_restore_summary([('Editor', 1), ('Files', 1), ('Terminal', 2)]),
            'Reopen Editor, Files, and Terminal (2) from your previous session?',
        )
        self.assertEqual(
            session.format_restore_summary([('Editor', 1), ('Files', 1), ('Terminal', 2), ('Browser', 1)]),
            'Reopen Editor, Files, Terminal (2), and 1 other app?',
        )

    @patch.object(session.GLib, 'source_remove')
    @patch.object(session.GLib, 'timeout_add_seconds', return_value=77)
    def test_welcome_back_prompt_accept_skip_and_window_dismiss(self, timer, remove):
        state = self.workspace.snapshot([dict(app_id='LumenEditor', id=1, placement=BOX)])
        self.assertFalse(self.workspace.offer_restore({'version': 1, 'windows': [{'app': 'Camera'}]}))

        # Accept ('Restore') unlinks the snapshot first, restores apps, and starts checkpoints.
        session.save(state, self.path)
        with patch.object(self.workspace, '_present_gtk_prompt') as show_gtk:
            self.assertTrue(self.workspace.offer_restore(state))
            show_gtk.assert_called_once()
        self.assertTrue(self.path.exists())
        self.assertIsNone(self.workspace.timer)
        self.workspace.answer_prompt(True)
        self.assertFalse(self.path.exists())
        self.desktop.open.assert_called_once_with('Editor', restore_env={})
        self.assertIsNotNone(self.workspace.timer)
        self.workspace.stop_checkpoints()
        self.workspace.finish()
        self.desktop.open.reset_mock()

        # Start Fresh ('Escape') retires the snapshot without opening saved windows.
        session.save(state, self.path)
        with patch.object(self.workspace, '_present_gtk_prompt'):
            self.assertTrue(self.workspace.offer_restore(state))
        self.workspace.answer_prompt(False)
        self.assertFalse(self.path.exists())
        self.desktop.open.assert_not_called()
        self.assertIsNotNone(self.workspace.timer)
        self.workspace.stop_checkpoints()

        # Launching a live window while the card is waiting dismisses as Start Fresh.
        session.save(state, self.path)
        with patch.object(self.workspace, '_present_gtk_prompt'):
            self.assertTrue(self.workspace.offer_restore(state))
        self.workspace._watch_prompt_windows([{'id': 9, 'app_id': 'GWorkspace', 'transient': True}])
        self.assertIsNotNone(self.workspace.prompt_state)
        self.workspace._watch_prompt_windows([{'id': 10, 'app_id': 'GWorkspace'}])
        self.assertIsNone(self.workspace.prompt_state)
        self.assertFalse(self.path.exists())
        self.desktop.open.assert_not_called()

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

    def test_session_choice_is_never_written_by_logout(self):
        from session_exit import SessionExit
        desktop = self.desktop
        desktop.switcher.live_windows = []
        desktop.workspace = self.workspace
        leave = SessionExit(desktop, True, True, False)
        for pref in (preferences.ASK_RESTORE, preferences.ALWAYS_RESTORE, 'None', 'Automatic'):
            desktop.preferences.startup = pref
            leave.request('logout')
            leave.answer(False)
            desktop.end_session.assert_not_called()
            leave.request('logout')
            leave.commit([])
            desktop.end_session.assert_called_once()
            desktop.end_session.reset_mock()
            leave.pending = None
            self.assertEqual(self.workspace.path.exists(), pref in preferences.RESTORE_MODES)
            self.workspace.forget()
            desktop.preferences.update.assert_not_called()

        # Logging out before answering Welcome back with no new windows keeps the pending snapshot.
        saved = self.workspace.snapshot([dict(app_id='LumenEditor', id=1, placement=BOX)])
        session.save(saved, self.path)
        desktop.preferences.startup = preferences.ASK_RESTORE
        with patch.object(self.workspace, '_present_gtk_prompt'):
            self.assertTrue(self.workspace.offer_restore(saved))
        leave.request('logout')
        leave.commit([])
        self.assertEqual(session.peek(self.path), saved)

    def test_checkpoint_failure_allows_cancel_or_fresh_preparation(self):
        from session_exit import SessionExit
        leave = SessionExit(self.desktop, True, True, False)
        leave.dialog = Mock()
        self.desktop.preferences.startup = preferences.RESTORE
        self.desktop.switcher.live_windows = []
        with patch.object(session, 'save', side_effect=OSError('disk full')):
            for retry in (False, True):
                leave.request('logout')
                leave.commit([])
                self.assertEqual(leave.dialog.call_args.args[-1], 'Retry')
                self.desktop.end_session.assert_not_called()
                self.desktop.switcher.snapshot_session.assert_not_called()
                leave.answer(retry)
        self.desktop.switcher.snapshot_session.assert_called_once_with(leave.prepare)
        self.assertEqual(self.desktop.workspace.start_checkpoints.call_count, 2)

    def test_power_denial_cannot_end_or_disable_recovery(self):
        from session_exit import SessionExit
        for personal, seat, installed in [(False, True, False), (True, False, False), (False, False, False)]:
            leave = SessionExit(self.desktop, personal, seat, installed)
            leave.request('shutdown')
            self.assertIsNone(leave.pending)
        leave = SessionExit(self.desktop, True, True, True)
        leave.later = lambda work, done: done(work())
        self.desktop.preferences.startup = preferences.RESTORE
        self.desktop.workspace.snapshot.return_value = {"version":1,"windows":[]}
        self.desktop.workspace.path = self.path
        leave.power = Mock(side_effect=[{'shared':True,'revision':'first'}, {'error':'denied'}])
        leave.dialog = Mock()
        leave.request('restart')
        leave.request('shutdown')
        self.assertIn('Other sessions', leave.dialog.call_args.args[1])
        leave.commit([])
        leave.power.assert_called_with('restart','first')
        self.desktop.settings.error.assert_called_once_with('denied')
        self.desktop.workspace.start_checkpoints.assert_called_once()
        self.desktop.end_session.assert_not_called()
        self.assertIsNone(leave.pending)

    def test_review_never_closes_or_assumes_an_empty_snapshot(self):
        from session_exit import SessionExit
        leave = SessionExit(self.desktop, True, True, False)
        leave.dialog = Mock()
        leave.request('logout')
        leave.prepare(None)
        self.desktop.settings.error.assert_called_once()
        leave.request('logout')
        leave.prepare([{'id':123}])
        self.assertEqual(leave.dialog.call_count, 3)
        leave.prepared((dict(id=123, app_id='LumenTerminal'), {}))
        self.assertTrue(leave.dialog.call_args.args[1].startswith('Terminal is '))
        leave.answer(True)
        self.desktop.switcher.focus_view.assert_called_once_with(123)
        self.desktop.end_session.assert_not_called()

    def test_has_unmanaged_windows_checks_session_bus_participants(self):
        import session_exit
        bus = Mock()
        bus.call_sync.return_value = SimpleNamespace(
            unpack=lambda: (['org.freedesktop.DBus', 'org.lumenstep.Session.p101'],))
        with patch.object(session_exit.Gio, 'bus_get_sync', return_value=bus) as get_bus:
            self.assertFalse(session_exit.has_unmanaged_windows([]))
            self.assertFalse(session_exit.has_unmanaged_windows([{'id': 1}]))
            self.assertFalse(session_exit.has_unmanaged_windows([{'id': 2, 'pid': 202, 'transient': True}]))
            get_bus.assert_not_called()
            self.assertFalse(session_exit.has_unmanaged_windows([{'id': 1, 'pid': 101}]))
            self.assertTrue(session_exit.has_unmanaged_windows([
                {'id': 1, 'pid': 101}, {'id': 2, 'pid': 202}]))
        with patch.object(session_exit.Gio, 'bus_get_sync',
                          side_effect=session_exit.GLib.Error('no bus')):
            self.assertTrue(session_exit.has_unmanaged_windows([{'id': 1, 'pid': 101}]))

    def test_logout_copy_is_calm_when_only_native_session_apps_are_open(self):
        import session_exit
        leave = session_exit.SessionExit(self.desktop, True, True, True)
        leave.later = lambda work, done: done(work())
        leave.dialog = Mock()
        self.desktop.switcher.live_windows = [{'id': 1, 'pid': 101, 'app_id': 'LumenEditor'}]
        with patch.object(session_exit, 'has_unmanaged_windows', return_value=False):
            self.desktop.preferences.startup = preferences.RESTORE
            leave.request('logout')
            self.assertEqual(
                leave.dialog.call_args.args[1],
                'Open apps will close. Your workspace and unsaved drafts will be ready when you return.')
            leave.answer(False)

            self.desktop.preferences.startup = 'Automatic'
            leave.request('logout')
            self.assertEqual(
                leave.dialog.call_args.args[1],
                'Open apps will close. Unsaved drafts in native apps are saved automatically.')
            leave.answer(False)

            leave.power = Mock(return_value={'shared': True, 'revision': 'r1'})
            leave.request('restart')
            self.assertEqual(
                leave.dialog.call_args.args[1],
                'Other sessions are active. Everyone will be signed out.')
            leave.answer(False)

        non_personal = session_exit.SessionExit(self.desktop, False, True, False)
        non_personal.later = lambda work, done: done(work())
        non_personal.dialog = Mock()
        self.desktop.preferences.startup = preferences.RESTORE
        with patch.object(session_exit, 'has_unmanaged_windows', return_value=False):
            non_personal.request('logout')
            self.assertEqual(
                non_personal.dialog.call_args.args[1],
                'Open apps will close. Unsaved drafts in native apps are saved automatically.')

    def test_logout_copy_warns_when_unmanaged_foreign_windows_are_open(self):
        import session_exit
        leave = session_exit.SessionExit(self.desktop, True, True, True)
        leave.later = lambda work, done: done(work())
        leave.dialog = Mock()
        self.desktop.preferences.startup = preferences.RESTORE
        self.desktop.switcher.live_windows = [
            {'id': 1, 'pid': 101, 'app_id': 'LumenEditor'},
            {'id': 2, 'pid': 202, 'app_id': 'org.example.browser'},
        ]
        with patch.object(session_exit, 'has_unmanaged_windows', return_value=True):
            leave.request('logout')
            self.assertEqual(
                leave.dialog.call_args.args[1],
                'Open apps will close. Native drafts are saved automatically; save work in other apps first.')
            leave.answer(False)

            leave.power = Mock(return_value={'shared': True, 'revision': 'r2'})
            leave.request('shutdown')
            self.assertEqual(
                leave.dialog.call_args.args[1],
                'Other sessions are active. Everyone will be signed out. Save work in other apps before continuing.')
            leave.answer(False)

    @patch.object(session.GLib, 'source_remove')
    @patch.object(session.GLib, 'timeout_add', side_effect=[8,9])
    def test_replace_splash_before_placing_real_window(self, timer, remove):
        self.workspace.pending['Editor'].append({})
        self.workspace.schedule([dict(app_id='LumenEditor', id=2)])
        self.workspace.schedule([dict(app_id='LumenEditor', id=2, title='Changed')])
        self.workspace.schedule([dict(app_id='LumenEditor', id=3)])
        self.assertEqual(timer.call_count, 2)
        remove.assert_called_once_with(8)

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

    @patch.object(session.GLib, 'timeout_add_seconds')
    def test_multi_workspace_snapshot_and_restore(self, timer):
        # Single default workspace keeps snapshot unchanged (no workspace keys).
        self.desktop.workspaces = Mock()
        self.desktop.workspaces.snapshot_state.return_value = {
            'active': 0, 'workspaces': [{'name': 'Desk 1'}],
        }
        plain = self.workspace.snapshot([dict(app_id='LumenEditor', id=1, placement=BOX, workspace=0)])
        self.assertNotIn('workspaces', plain)
        self.assertNotIn('workspace', plain['windows'][0])

        # Multi-workspace named snapshot persists names, active desk and per-window assignment.
        self.desktop.workspaces.snapshot_state.return_value = {
            'active': 1, 'workspaces': [{'name': 'Desk 1'}, {'name': 'Studio'}],
        }
        windows = [
            dict(app_id='LumenEditor', id=10, placement=BOX, workspace=0),
            dict(app_id='GWorkspace', id=20, placement=BOX, workspace=1, omnipresent=False),
        ]
        saved = self.workspace.snapshot(windows)
        self.assertEqual(saved['workspaces'], {'names': ['Desk 1', 'Studio'], 'active': 1})
        self.assertEqual([w['workspace'] for w in saved['windows']], [0, 1])
        self.assertTrue(saved['windows'][1]['front'])

        self.workspace.restore(saved)
        self.desktop.workspaces.restore_workspaces.assert_called_once_with(['Desk 1', 'Studio'], 1)
        self.desktop.switcher.live_windows = windows
        self.workspace.place()
        commands = [c.args[0] for c in self.desktop.switcher.send_command.call_args_list]
        self.assertEqual(commands[0], 'move_view_workspace 10 0')
        self.assertTrue(commands[1].startswith('restore_view 10 '))
        self.assertEqual(commands[2], 'move_view_workspace 20 1')
        self.assertTrue(commands[3].startswith('restore_view 20 '))
        self.assertEqual(commands[4], 'switch_workspace 1')

    def test_invalid_workspaces_ignored(self):
        for bad in (None, [], {}, {'names': []}, {'names': ['x'] * 9}, {'names': [123]}):
            self.assertIsNone(session.valid_workspaces(bad))
        self.assertEqual(
            session.valid_workspaces({'names': ['Desk 1', '  Code\n '], 'active': 99}),
            {'names': ['Desk 1', 'Code'], 'active': 0},
        )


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

    def test_cancelled_logout_cannot_be_accepted_later(self):
        self.desktop.switcher.live_windows = []
        for decision in ('cancel','primary','fallback'):
            self.dialogs.offer_logout('Restart this computer?', 'Open apps will close.', 'Restart')
            serial = self.dialogs.serial
            if decision == 'fallback':
                self.dialogs.fallback()
            else:
                self.dialogs.dispatch(dict(name='logout', serial=serial, action=decision))
            self.dialogs.dispatch(dict(name='logout', serial=serial, action='primary'))
            self.desktop.leaving.answer.assert_called_once_with(decision == 'primary')
            self.desktop.leaving.answer.reset_mock()

    def test_native_restore_prompt_dispatch_and_fallback(self):
        self.layers.sizes = {'HEADLESS-1': (1600, 1000)}
        self.layers.scales = {'HEADLESS-1': 2}
        self.desktop.switcher.resolver = AppResolver()
        apps = [('Editor', 'LumenEditor', 'Editor', 1), ('Terminal', 'LumenTerminal', 'Terminal', 2)]
        for decision in ('primary', 'cancel'):
            self.dialogs.offer_restore('Welcome back', 'Reopen Editor and Terminal (2)?', apps)
            serial = self.dialogs.serial
            self.dialogs.dispatch(dict(name='restore', serial=serial, action=decision))
            self.dialogs.dispatch(dict(name='restore', serial=serial, action='primary'))
            self.desktop.workspace.answer_prompt.assert_called_once_with(decision == 'primary')
            self.desktop.workspace.answer_prompt.reset_mock()
        self.dialogs.offer_restore('Welcome back', 'Reopen Editor?', apps[:1])
        self.dialogs.fallback()
        self.desktop.workspace.present_gtk_prompt.assert_called_once()



if __name__ == '__main__':
    unittest.main()
