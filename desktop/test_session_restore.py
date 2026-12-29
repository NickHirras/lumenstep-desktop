# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit tests for login snapshots, exclusions and window matching."""
import json
import os
from pathlib import Path
import plistlib
from tempfile import TemporaryDirectory
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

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
            self.assertEqual(preferences.load(True, PROGRAMS), (40, preferences.ALWAYS_RESTORE, False, 'bottom'))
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
        with patch.object(self.workspace, '_show_native_prompt') as show_native:
            self.assertTrue(self.workspace.offer_restore(state))
            show_native.assert_called_once()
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
        with patch.object(self.workspace, '_show_native_prompt'):
            self.assertTrue(self.workspace.offer_restore(state))
        self.workspace.answer_prompt(False)
        self.assertFalse(self.path.exists())
        self.desktop.open.assert_not_called()
        self.assertIsNotNone(self.workspace.timer)
        self.workspace.stop_checkpoints()

        # Launching a live window while the card is waiting dismisses as Start Fresh.
        session.save(state, self.path)
        with patch.object(self.workspace, '_show_native_prompt'):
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
        desktop.layers = Mock()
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
        with patch.object(self.workspace, '_show_native_prompt'):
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
        self.assertIn('Other people are signed in', leave.dialog.call_args.args[1])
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
                'Open apps will close. Your windows and unsaved drafts will be ready when you return.')
            leave.answer(False)

            self.desktop.preferences.startup = 'Automatic'
            leave.request('logout')
            self.assertEqual(
                leave.dialog.call_args.args[1],
                'Open apps will close. LumenStep’s own apps keep unsaved drafts.')
            leave.answer(False)

            leave.power = Mock(return_value={'shared': True, 'revision': 'r1'})
            leave.request('restart')
            self.assertEqual(
                leave.dialog.call_args.args[1],
                'Other people are signed in. They will be signed out too, and lose what they have not saved.')
            leave.answer(False)

        non_personal = session_exit.SessionExit(self.desktop, False, True, False)
        non_personal.later = lambda work, done: done(work())
        non_personal.dialog = Mock()
        self.desktop.preferences.startup = preferences.RESTORE
        with patch.object(session_exit, 'has_unmanaged_windows', return_value=False):
            non_personal.request('logout')
            self.assertEqual(
                non_personal.dialog.call_args.args[1],
                'Open apps will close. LumenStep’s own apps keep unsaved drafts.')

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
                'Open apps will close. LumenStep’s own apps keep unsaved drafts. Save your work in the others first.')
            leave.answer(False)

            leave.power = Mock(return_value={'shared': True, 'revision': 'r2'})
            leave.request('shutdown')
            self.assertEqual(
                leave.dialog.call_args.args[1],
                'Other people are signed in. They will be signed out too, and lose what they have not saved. Save your own work first.')
            leave.answer(False)

    def test_running_terminal_commands_filters_and_caps(self):
        import session_exit
        bus = Mock()
        sessions = [
            {'session_id': 'idle-1', 'running': True, 'host': '', 'foreground_command': '', 'tab': 1, 'cwd': '/home/u'},
            {'session_id': 'ssh-1', 'running': True, 'host': 'prod', 'foreground_command': 'vim', 'tab': 1, 'cwd': '/srv'},
            {'session_id': 'job-1', 'running': True, 'host': '', 'foreground_command': 'rsync', 'tab': 2, 'cwd': '/tmp/backups'},
            {'session_id': 'job-2', 'running': True, 'host': '', 'foreground_command': 'cargo', 'tab': 3, 'cwd': '/tmp/a/b/c/d'},
            {'session_id': 'job-3', 'running': True, 'host': '', 'foreground_command': 'make', 'tab': 4, 'cwd': ''},
            {'session_id': 'job-4', 'running': True, 'host': '', 'foreground_command': 'sleep', 'tab': 5, 'cwd': '/tmp'},
        ]
        bus.call_sync.return_value = SimpleNamespace(
            unpack=lambda: (json.dumps({'ok': True, 'sessions': sessions}),))
        with patch.object(session_exit.Gio, 'bus_get_sync', return_value=bus) as get_bus:
            self.assertEqual(session_exit.running_terminal_commands([{'id': 1, 'app_id': 'LumenEditor'}]), ([], 0))
            get_bus.assert_not_called()
            jobs, more = session_exit.running_terminal_commands([{'id': 2, 'app_id': 'LumenTerminal', 'pid': 99}])
            self.assertEqual(more, 1)
            self.assertEqual([j['command'] for j in jobs], ['rsync', 'cargo', 'make'])
            self.assertEqual([j['id'] for j in jobs], ['job-1', 'job-2', 'job-3'])
            self.assertEqual(jobs[0]['meta'], '/tmp/backups · Tab 2')
            self.assertEqual(jobs[1]['meta'], '…/…/c/d · Tab 3')
            self.assertEqual(jobs[2]['meta'], 'Tab 4')
        with patch.object(session_exit.Gio, 'bus_get_sync',
                          side_effect=session_exit.GLib.Error('no bus')):
            self.assertEqual(session_exit.running_terminal_commands([{'id': 2, 'app_id': 'LumenTerminal'}]), ([], 0))

    def test_terminal_exit_warning_toggle_and_show_action(self):
        import session_exit
        leave = session_exit.SessionExit(self.desktop, True, True, True)
        leave.later = lambda work, done: done(work())
        leave.dialog = Mock()
        self.desktop.preferences.startup = preferences.RESTORE
        self.desktop.preferences.terminal_exit_warning = True
        self.desktop.switcher.live_windows = [
            {'id': 10, 'pid': 101, 'app_id': 'LumenTerminal'},
        ]
        sample = ([{'id': 'pane-2', 'command': 'rsync', 'meta': '~/Backups · Tab 2', 'tab': 2}], 0)
        with patch.object(session_exit, 'has_unmanaged_windows', return_value=False), \
             patch.object(session_exit, 'running_terminal_commands', return_value=sample) as query, \
             patch.object(session_exit, 'focus_terminal_command', return_value=True) as focus_cmd:
            leave.request('logout')
            query.assert_called_once()
            self.assertEqual(leave.dialog.call_args.kwargs['terminal_jobs'], (sample[0][0],))
            # Clicking Show cancels logout, focuses Terminal window, and switches to that pane.
            leave.show_terminal_job(0)
            self.assertIsNone(leave.pending)
            self.desktop.switcher.focus_view.assert_called_once_with(10)
            focus_cmd.assert_called_once_with('pane-2')
            self.desktop.end_session.assert_not_called()

            # Turning off the preference suppresses the query and the inline strip.
            query.reset_mock()
            leave.dialog.reset_mock()
            self.desktop.preferences.terminal_exit_warning = False
            leave.request('logout')
            query.assert_not_called()
            self.assertNotIn('terminal_jobs', leave.dialog.call_args.kwargs)
            leave.answer(False)

    def test_terminal_exit_warning_preference_defaults_on_and_persists(self):
        with patch.object(preferences, 'PROFILE', self.root / 'desktop.json'):
            prefs = preferences.Preferences(self.desktop, True, {})
            self.assertTrue(prefs.terminal_exit_warning)
            prefs.update('session.terminalWarning', False)
            self.assertFalse(prefs.terminal_exit_warning)
            reloaded = preferences.Preferences(self.desktop, True, {})
            self.assertFalse(reloaded.terminal_exit_warning)
            reloaded.update('session.terminalWarning', True)
            self.assertTrue(preferences.load_terminal_exit_warning(True))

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

    def test_apps_that_end_in_a_restart_are_not_reopened(self):
        # Nor is Welcome, which is for a first sign-in and never comes back on its own.
        programs = dict(PROGRAMS, **{'Restore LumenStep': ('LumenRestore', []), 'Install LumenStep': ('LumenInstaller', []),
                                     'Welcome': ('LumenWelcome', [])})
        workspace = session.Workspace(self.desktop, programs, self.path)
        self.addCleanup(workspace.stop_checkpoints)
        for app_id in ('LumenRestore', 'org.lumenstep.restore', 'LumenInstaller', 'org.lumenstep.installer', 'LumenCamera',
                       'LumenWelcome', 'org.lumenstep.welcome'):
            self.assertIsNone(workspace.identify(dict(app_id=app_id)), app_id)
        self.assertEqual(workspace.identify(dict(app_id='LumenEditor')), 'Editor')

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
            'active': 0, 'workspaces': [{'name': 'Workspace 1'}],
        }
        plain = self.workspace.snapshot([dict(app_id='LumenEditor', id=1, placement=BOX, workspace=0)])
        self.assertNotIn('workspaces', plain)
        self.assertNotIn('workspace', plain['windows'][0])

        # Multi-workspace named snapshot persists names, active desk and per-window assignment.
        self.desktop.workspaces.snapshot_state.return_value = {
            'active': 1, 'workspaces': [{'name': 'Workspace 1'}, {'name': 'Studio'}],
        }
        windows = [
            dict(app_id='LumenEditor', id=10, placement=BOX, workspace=0),
            dict(app_id='GWorkspace', id=20, placement=BOX, workspace=1, omnipresent=False),
        ]
        saved = self.workspace.snapshot(windows)
        self.assertEqual(saved['workspaces'], {'names': ['Workspace 1', 'Studio'], 'active': 1})
        self.assertEqual([w['workspace'] for w in saved['windows']], [0, 1])
        self.assertTrue(saved['windows'][1]['front'])

        self.workspace.restore(saved)
        self.desktop.workspaces.restore_workspaces.assert_called_once_with(['Workspace 1', 'Studio'], 1)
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
            session.valid_workspaces({'names': ['Workspace 1', '  Code\n '], 'active': 99}),
            {'names': ['Workspace 1', 'Code'], 'active': 0},
        )

    def test_names_saved_by_an_earlier_release(self):
        self.assertEqual(session.valid_workspaces({'names': ['Desk 1', 'Standing Desk 2', 'Desk 3', ' '], 'active': 2}),
                         {'names': ['Workspace 1', 'Standing Desk 2', 'Workspace 3', 'Workspace 4'], 'active': 2})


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
        for decision in ('cancel', 'primary'):
            self.dialogs.offer_logout('Restart this computer?', 'Open apps will close.', 'Restart')
            serial = self.dialogs.serial
            self.dialogs.dispatch(dict(name='logout', serial=serial, action=decision))
            self.dialogs.dispatch(dict(name='logout', serial=serial, action='primary'))
            self.desktop.leaving.answer.assert_called_once_with(decision == 'primary')
            self.desktop.leaving.answer.reset_mock()

    def test_logout_dialog_terminal_jobs_sizing_and_show_dispatch(self):
        self.desktop.switcher.live_windows = []
        one = [{'id': 'p1', 'command': 'rsync', 'meta': '~/Backups · Tab 2', 'tab': 2}]
        self.dialogs.offer_logout('Restart this computer?', 'Open apps will close.', 'Restart',
                                  terminal_jobs=one)
        sent = self.layers.send.call_args.kwargs
        self.assertEqual(sent['height'], 280)
        self.assertEqual(sent['terminalJobs'], one)
        self.assertNotIn('terminalJobsMore', sent)
        serial = self.dialogs.serial
        self.dialogs.dispatch(dict(name='logout', serial=serial - 1, action='terminal_show', index=0))
        self.desktop.leaving.show_terminal_job.assert_not_called()
        self.dialogs.dispatch(dict(name='logout', serial=serial, action='terminal_show', index=0))
        self.desktop.leaving.show_terminal_job.assert_called_once_with(0)
        self.desktop.leaving.show_terminal_job.reset_mock()

        three = [
            {'id': 'p1', 'command': 'rsync', 'meta': '~/Backups · Tab 2', 'tab': 2},
            {'id': 'p2', 'command': 'cargo', 'meta': '~/Work/app · Tab 3', 'tab': 3},
            {'id': 'p3', 'command': 'make', 'meta': 'Tab 4', 'tab': 4},
        ]
        self.dialogs.offer_logout('Restart this computer?', 'Open apps will close.', 'Restart',
                                  terminal_jobs=three, terminal_jobs_more=2)
        sent_multi = self.layers.send.call_args.kwargs
        self.assertEqual(sent_multi['height'], 218 + 26 + 36 * 3 + 24 + 18)
        self.assertEqual(sent_multi['terminalJobsMore'], 2)
        self.dialogs.hide('logout')

    def test_capture_resume_recovery_dialog_dispatch_and_stale_serial(self):
        self.layers.sizes = {'eDP-1': (1280, 720)}
        self.desktop.switcher.live_windows = []
        for decision in ('cancel', 'primary', 'brief'):
            self.dialogs.offer_capture_resume(
                'Recording webcam disconnected',
                'The webcam is no longer connected.',
                primary='Resume Without Cam',
                secondary='Keep Paused',
                tertiary='Stop & Save',
            )
            serial = self.dialogs.serial
            self.dialogs.dispatch(dict(name='captureResume', serial=serial - 1, action='primary'))
            self.desktop.capture.answer_resume_prompt.assert_not_called()
            self.dialogs.dispatch(dict(name='captureResume', serial=serial, action=decision))
            self.dialogs.dispatch(dict(name='captureResume', serial=serial, action='primary'))
            self.desktop.capture.answer_resume_prompt.assert_called_once_with(decision)
            self.desktop.capture.answer_resume_prompt.reset_mock()

    def test_native_restore_prompt_dispatch(self):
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

    def test_native_restore_recap_rows_and_brief_me_dispatch(self):
        self.layers.sizes = {'HEADLESS-1': (1600, 1000)}
        self.layers.scales = {'HEADLESS-1': 1}
        self.desktop.switcher.resolver = AppResolver()
        apps = [('Editor', 'LumenEditor', 'Editor', 1)]

        # Empty recap keeps baseline minimal card height (278) with no recapRows
        empty_recap = {'schedule': [], 'unfinished': [], 'scenes': [], 'empty': True}
        self.dialogs.offer_restore('Welcome back', 'Reopen Editor?', apps, recap=empty_recap, can_brief=False)
        sent_empty = self.layers.send.call_args.kwargs
        self.assertEqual(sent_empty['height'], 278)
        self.assertNotIn('recapRows', sent_empty)
        self.assertNotIn('canBrief', sent_empty)

        # Populated recap adds structured recapRows and Brief Me… button, and dispatches 'brief'
        rich_recap = {
            'schedule': ['09:30 \u00b7 Design Review', 'All day \u00b7 Studio Sprint'],
            'unfinished': ['2 unsent Mail drafts', '1 Editor draft'],
            'scenes': ['Coding', 'Writing'],
            'empty': False,
        }
        self.dialogs.offer_restore('Welcome back', 'Reopen Editor?', apps, recap=rich_recap, can_brief=True)
        sent_rich = self.layers.send.call_args.kwargs
        self.assertGreater(sent_rich['height'], 278)
        self.assertEqual(sent_rich['canBrief'], 1)
        self.assertEqual(len(sent_rich['recapRows']), 3)
        serial = self.dialogs.serial
        self.dialogs.dispatch(dict(name='restore', serial=serial, action='brief'))
        self.desktop.workspace.answer_prompt.assert_called_once_with(True, brief_me=True)


class WelcomeRecapTests(unittest.TestCase):
    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.base = Path(tmp.name)
        self.home = self.base / 'home'
        self.state = self.base / 'state'
        self.config = self.base / 'config'
        self.runtime = self.base / 'run'
        for d in (self.home, self.state, self.config, self.runtime):
            d.mkdir(parents=True, exist_ok=True)

    def test_empty_profile_stays_minimal_and_quiet(self):
        from datetime import datetime
        recap = session.collect_welcome_recap(
            personal=True,
            locked=False,
            now=datetime(2026, 12, 23, 8, 30),
            home=self.home,
            state_home=self.state,
            config_home=self.config,
            runtime_dir=self.runtime,
        )
        self.assertTrue(recap['empty'])
        self.assertEqual(recap['schedule'], [])
        self.assertEqual(recap['unfinished'], [])
        self.assertEqual(recap['scenes'], [])

    @patch.object(session.clock_format, '_session_mode', '24h')
    def test_collects_schedule_unfinished_counts_and_scenes_without_leaking_bodies_or_preview(self):
        from datetime import datetime

        # 1. Seed Calendar events (1 past event, 1 all-day, 3 upcoming -> capped at 3)
        ics_dir = self.home / 'GNUstep/Library/LumenCalendar/Stores'
        ics_dir.mkdir(parents=True)
        (ics_dir / 'Personal.ics').write_text(
            'BEGIN:VCALENDAR\r\nVERSION:2.0\r\n'
            'BEGIN:VEVENT\r\nUID:e-past\r\nSUMMARY:Early Workout\r\nDTSTART:20261223T060000\r\nDURATION:PT45M\r\nEND:VEVENT\r\n'
            'BEGIN:VEVENT\r\nUID:e-all\r\nSUMMARY:Release Freeze\r\nDTSTART;VALUE=DATE:20261223\r\nEND:VEVENT\r\n'
            'BEGIN:VEVENT\r\nUID:e-1\r\nSUMMARY:Architecture Sync\r\nDTSTART:20261223T093000\r\nDURATION:PT30M\r\nEND:VEVENT\r\n'
            'BEGIN:VEVENT\r\nUID:e-2\r\nSUMMARY:Design Critique\r\nDTSTART:20261223T133000\r\nDURATION:PT60M\r\nEND:VEVENT\r\n'
            'BEGIN:VEVENT\r\nUID:e-3\r\nSUMMARY:Late Retro\r\nDTSTART:20261223T160000\r\nDURATION:PT30M\r\nEND:VEVENT\r\n'
            'END:VCALENDAR\r\n',
            encoding='utf-8',
        )

        # 2. Seed unsent Mail drafts with confidential subject/body (must NEVER appear in recap!)
        mail_drafts = self.state / 'lumenstep/mail/drafts'
        mail_drafts.mkdir(parents=True)
        (mail_drafts / 'draft-1111.json').write_text(
            json.dumps({'id': '1111', 'to': 'ceo@secret.invalid', 'subject': 'TOP_SECRET_ACQUISITION', 'body': 'PRIVATE_BODY_99'}),
            encoding='utf-8',
        )
        (mail_drafts / 'draft-2222.json').write_text(
            json.dumps({'id': '2222', 'to': 'hr@secret.invalid', 'subject': 'CONFIDENTIAL_COMP', 'body': 'PRIVATE_SALARY'}),
            encoding='utf-8',
        )

        # 3. Seed dirty Editor & Preview recovery drafts + clean empty Preview checkpoint + session.plist
        editor_drafts = self.state / 'lumenstep/drafts'
        editor_drafts.mkdir(parents=True)
        (editor_drafts / 'scratch-1.txt').write_text('PRIVATE_EDITOR_NOTES', encoding='utf-8')

        preview_dir = self.state / 'lumenstep/preview'
        preview_dir.mkdir(parents=True)
        (preview_dir / 'session.plist').write_bytes(plistlib.dumps({'format': '1', 'tabs': ['/a.pdf']}))
        (preview_dir / 'clean-doc.plist').write_bytes(plistlib.dumps({}))
        (preview_dir / 'dirty-doc.plist').write_bytes(plistlib.dumps({'annotations': ['PRIVATE_ANNOTATION']}))
        (preview_dir / 'dirty-doc.plist.lock').write_text('', encoding='utf-8')

        # 4. Seed parked Terminal sessions (2 local panes + 1 remote pane which is excluded)
        term_dir = self.runtime / 'lumen-terminal'
        term_dir.mkdir(parents=True)
        os.chmod(term_dir, 0o700)
        (term_dir / 'parked-404.plist').write_bytes(
            plistlib.dumps([
                {
                    'tabs': [
                        {'panes': [{'id': 'p1', 'cwd': '/work'}, {'id': 'p2', 'cwd': '/docs'}, {'id': 'p3', 'host': 'prod.invalid'}]}
                    ]
                }
            ])
        )

        # 5. Seed 4 saved scenes -> capped at 3 sorted names
        scenes_dir = self.config / 'lumenstep'
        scenes_dir.mkdir(parents=True)
        scenes_path = scenes_dir / 'scenes.json'
        scenes_path.write_text(
            json.dumps({
                'version': 1,
                'scenes': {
                    'Writing': {'desk': 'Workspace 1', 'mode': 'light', 'dnd': None, 'windows': []},
                    'Coding': {'desk': 'Workspace 1', 'mode': 'dark', 'dnd': None, 'windows': []},
                    'Focus': {'desk': 'Workspace 1', 'mode': 'dark', 'dnd': True, 'windows': []},
                    'Zeta': {'desk': 'Workspace 1', 'mode': 'dark', 'dnd': None, 'windows': []},
                },
            }),
            encoding='utf-8',
        )
        os.chmod(scenes_path, 0o600)

        now_9am = datetime(2026, 12, 23, 9, 0)
        recap = session.collect_welcome_recap(
            personal=True,
            locked=False,
            now=now_9am,
            home=self.home,
            state_home=self.state,
            config_home=self.config,
            runtime_dir=self.runtime,
        )
        self.assertFalse(recap['empty'])
        self.assertEqual(
            recap['schedule'],
            [
                'All day \u00b7 Release Freeze',
                '09:30 \u00b7 Architecture Sync',
                '13:30 \u00b7 Design Critique',
            ],
        )
        self.assertEqual(
            recap['counts'],
            {
                'mail_drafts': 2,
                'editor_drafts': 1,
                'preview_drafts': 1,
                'terminal_sessions': 2,
            },
        )
        self.assertIn('2 unsent Mail drafts', recap['unfinished'])
        self.assertIn('1 Editor draft', recap['unfinished'])
        self.assertIn('1 Preview draft', recap['unfinished'])
        self.assertIn('2 parked Terminal sessions', recap['unfinished'])
        self.assertEqual(recap['scenes'], ['Coding', 'Focus', 'Writing'])

        # Privacy check: zero message bodies, email recipients, or document contents in serialized recap
        dumped = json.dumps(recap)
        for secret in ('TOP_SECRET', 'PRIVATE_BODY', 'ceo@secret', 'CONFIDENTIAL_COMP', 'PRIVATE_EDITOR', 'PRIVATE_ANNOTATION', 'prod.invalid'):
            self.assertNotIn(secret, dumped)

        # Preview isolation (personal=False), Lock Screen (locked=True), and Greeter (_greetd) never collect personal recap!
        preview_recap = session.collect_welcome_recap(
            personal=False,
            locked=False,
            now=now_9am,
            home=self.home,
            state_home=self.state,
            config_home=self.config,
            runtime_dir=self.runtime,
        )
        self.assertTrue(preview_recap['empty'])

        locked_recap = session.collect_welcome_recap(
            personal=True,
            locked=True,
            now=now_9am,
            home=self.home,
            state_home=self.state,
            config_home=self.config,
            runtime_dir=self.runtime,
        )
        self.assertTrue(locked_recap['empty'])

        with patch.dict('os.environ', {'USER': '_greetd'}):
            greeter_recap = session.collect_welcome_recap(
                personal=True,
                locked=False,
                now=now_9am,
                home=self.home,
                state_home=self.state,
                config_home=self.config,
                runtime_dir=self.runtime,
            )
            self.assertTrue(greeter_recap['empty'])

    @patch.object(session.GLib, 'source_remove')
    @patch.object(session.GLib, 'timeout_add_seconds', return_value=88)
    def test_brief_me_prefills_unsent_assistant_prompt_and_preserves_startup_preference(self, _timer, _remove):
        desktop = Mock()
        desktop.layers = None
        desktop.views = {}
        desktop.preferences.startup = preferences.ASK_RESTORE
        desktop.switcher.live_windows = []
        desktop.switcher.resolver = AppResolver()
        desktop.launcher.catalog.apps = {}
        desktop.assistant = Mock(personal=True)

        path = self.state / 'session.json'
        progs = {**PROGRAMS, 'Assistant': ('LumenAssistant', [])}
        ws = session.Workspace(desktop, progs, path)
        self.addCleanup(ws.stop_checkpoints)

        self.assertTrue(ws._assistant_available())
        saved = ws.snapshot([dict(app_id='LumenEditor', id=1, placement=BOX)])
        session.save(saved, path)

        with patch.object(ws, '_show_native_prompt'):
            self.assertTrue(ws.offer_restore(saved, recap={'schedule': [], 'unfinished': [], 'scenes': [], 'empty': True}))

        ws.answer_prompt(True, brief_me=True)
        self.assertFalse(path.exists())
        desktop.open.assert_called_once_with('Editor', restore_env={})
        desktop.assistant.show.assert_called_once_with(
            prompt=session.MORNING_BRIEFING_PROMPT,
            auto_send=False,
        )
        desktop.preferences.update.assert_not_called()
        ws.finish()


if __name__ == '__main__':
    unittest.main()
