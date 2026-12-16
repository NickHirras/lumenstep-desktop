# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit tests for restart-safe behavior in desktop/shell.py and companion modules.

Run with: PYTHONPATH=desktop /usr/bin/python3 -B -m unittest desktop/test_shell_restart.py
"""
import os
from pathlib import Path
import tempfile
import types
import unittest
from unittest.mock import MagicMock, patch

import gi
gi.require_version('Gtk', '3.0')
gi.require_version('GtkLayerShell', '0.1')
from gi.repository import Gio

import registrar
import settings
import shell
import tray


class ShellRestartFlagTests(unittest.TestCase):
    def test_is_restart(self) -> None:
        self.assertFalse(shell.is_restart({}))
        self.assertFalse(shell.is_restart({'LUMEN_SHELL_RESTART': ''}))
        self.assertTrue(shell.is_restart({'LUMEN_SHELL_RESTART': '1'}))

    def test_should_start_applet_skips_on_restart(self) -> None:
        self.assertTrue(shell.should_start_applet(True, '/usr/bin/nm-applet', restart=False))
        self.assertFalse(shell.should_start_applet(True, '/usr/bin/nm-applet', restart=True))
        self.assertFalse(shell.should_start_applet(False, '/usr/bin/nm-applet', restart=False))
        self.assertFalse(shell.should_start_applet(True, None, restart=False))

    def test_choose_startup_app_skips_on_restart(self) -> None:
        programs = {'Files': ('GWorkspace', []), 'Editor': ('LumenEditor', []), 'Calendar': ('SimpleAgenda', [])}

        # Initial boot launches the configured / default startup app.
        self.assertEqual(
            shell.choose_startup_app(
                restart=False, test=False, lumen_open='Calendar', personal=True,
                startup_pref='Automatic', programs=programs, native=True, welcome_exists=True,
            ),
            'Calendar',
        )
        self.assertEqual(
            shell.choose_startup_app(
                restart=False, test=False, lumen_open=None, personal=True,
                startup_pref='Calendar', programs=programs, native=True, welcome_exists=True,
            ),
            'Calendar',
        )
        self.assertIsNone(
            shell.choose_startup_app(
                restart=False, test=False, lumen_open=None, personal=True,
                startup_pref='None', programs=programs, native=True, welcome_exists=True,
            )
        )
        self.assertEqual(
            shell.choose_startup_app(
                restart=False, test=False, lumen_open=None, personal=True,
                startup_pref='Automatic', programs=programs, native=True, welcome_exists=False,
            ),
            'Files',
        )
        self.assertEqual(
            shell.choose_startup_app(
                restart=False, test=False, lumen_open=None, personal=True,
                startup_pref='Automatic', programs=programs, native=True, welcome_exists=True,
            ),
            'Editor',
        )

        # On shell restart, auto-launch is always suppressed regardless of preferences or LUMEN_OPEN.
        for lumen_open, startup_pref, welcome in [
            ('Calendar', 'Automatic', True),
            (None, 'Calendar', True),
            (None, 'Automatic', False),
            (None, 'Automatic', True),
        ]:
            self.assertIsNone(
                shell.choose_startup_app(
                    restart=True, test=False, lumen_open=lumen_open, personal=True,
                    startup_pref=startup_pref, programs=programs, native=True, welcome_exists=welcome,
                )
            )

        # Test sessions never auto-open a startup app (they run exercise() instead).
        self.assertIsNone(
            shell.choose_startup_app(
                restart=False, test=True, lumen_open='Calendar', personal=True,
                startup_pref='Calendar', programs=programs, native=True, welcome_exists=True,
            )
        )


class ShellRestartWindowReuseTests(unittest.TestCase):
    def _make_stub_desktop(self, live_windows):
        stub = types.SimpleNamespace()
        stub.apps = {}
        stub.buttons = {}
        stub.accounts = None
        stub.accounts_panel = Path('/usr/lib/lumenstep/opt/LumenAccounts.app/LumenAccounts')
        stub.switcher = types.SimpleNamespace(
            live_windows=list(live_windows),
            focus_view=MagicMock(return_value=True),
        )
        stub._pick_window = types.MethodType(shell.Desktop._pick_window, stub)
        stub.focus_window = types.MethodType(shell.Desktop.focus_window, stub)
        stub._running_windows = types.MethodType(shell.Desktop._running_windows, stub)
        stub._focus_existing = types.MethodType(shell.Desktop._focus_existing, stub)
        return stub

    def test_open_focuses_existing_window_after_restart(self) -> None:
        stub = self._make_stub_desktop([
            {'id': 42, 'app_id': 'GWorkspace', 'title': 'Home', 'focused': False, 'minimized': False},
        ])
        with patch.object(shell, 'PROGRAMS', {'Files': ('GWorkspace', ['bash', 'files/start'])}), \
             patch.object(shell.subprocess, 'Popen') as popen:
            result = shell.Desktop.open(stub, 'Files')
        self.assertFalse(result)
        popen.assert_not_called()
        stub.switcher.focus_view.assert_called_once_with(42)

    def test_open_launches_when_not_running(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            stub = self._make_stub_desktop([])
            fake_proc = MagicMock()
            with patch.object(shell, 'OUT', Path(tmp)), \
                 patch.object(shell, 'INSTALLED', False), \
                 patch.object(shell, 'PROGRAMS', {'Files': ('GWorkspace', ['bash', 'files/start'])}), \
                 patch.object(shell.subprocess, 'Popen', return_value=fake_proc) as popen:
                result = shell.Desktop.open(stub, 'Files')
            self.assertFalse(result)
            popen.assert_called_once()
            self.assertIs(stub.apps['Files'], fake_proc)

    def test_online_accounts_focuses_existing_window_after_restart(self) -> None:
        stub = self._make_stub_desktop([
            {'id': 99, 'app_id': 'LumenAccounts', 'title': 'Online Accounts', 'focused': False, 'minimized': False},
        ])
        with patch.object(shell.subprocess, 'Popen') as popen:
            shell.Desktop.online_accounts(stub)
        popen.assert_not_called()
        stub.switcher.focus_view.assert_called_once_with(99)


class ShellRestartIntegrationComponentTests(unittest.TestCase):
    def test_registrar_owns_name_with_replace_flags(self) -> None:
        bus = MagicMock()
        with patch.object(registrar.Gio, 'bus_own_name_on_connection', return_value=1) as own:
            registrar.Registrar(bus, lambda: None)
        expected = Gio.BusNameOwnerFlags.ALLOW_REPLACEMENT | Gio.BusNameOwnerFlags.REPLACE
        own.assert_called_once_with(bus, registrar.NAME, expected, None, None)

    def test_tray_owns_names_with_replace_flags_and_announces_host(self) -> None:
        bus = MagicMock()
        bar = MagicMock()
        fake_settings = MagicMock()
        with patch.object(tray.Gtk, 'Box', return_value=MagicMock()), \
             patch.object(tray.Gio, 'bus_get_sync', return_value=bus), \
             patch.object(tray.Gio, 'bus_own_name_on_connection', return_value=1) as own:
            instance = tray.Tray(bar, fake_settings)
        expected = Gio.BusNameOwnerFlags.ALLOW_REPLACEMENT | Gio.BusNameOwnerFlags.REPLACE
        self.assertEqual(own.call_count, 2)
        watcher_call = own.call_args_list[0]
        self.assertEqual(watcher_call.args[:3], (bus, tray.WATCHER, expected))
        host_call = own.call_args_list[1]
        self.assertEqual(host_call.args[:3], (bus, 'org.kde.StatusNotifierHost.lumenstep', expected))

        # Triggering the name-acquired callback announces StatusNotifierHostRegistered.
        callback = watcher_call.args[3]
        callback(bus, tray.WATCHER)
        bus.emit_signal.assert_called_once_with(
            None, tray.PATH, tray.WATCHER, 'StatusNotifierHostRegistered', None
        )
        self.assertIsNotNone(instance._watcher_id)

    def test_settings_skips_display_restore_on_restart(self) -> None:
        for restart, expect_restore in ((False, True), (True, False)):
            with self.subTest(restart=restart):
                outputs_mock = MagicMock()
                desktop_stub = types.SimpleNamespace(restart=restart)
                env = dict(os.environ)
                env.pop('LUMEN_SHELL_RESTART', None)
                with patch.dict(os.environ, env, clear=True), \
                     patch.object(settings, 'SEAT', True), \
                     patch.object(settings, 'PERSONAL', True), \
                     patch.object(settings, 'ShellAppearance', return_value=MagicMock()), \
                     patch.object(settings, 'Outputs', return_value=outputs_mock), \
                     patch.object(settings, 'Gtk', MagicMock()), \
                     patch.object(settings, 'Gdk', MagicMock()), \
                     patch.object(settings, 'GLib', MagicMock()), \
                     patch.object(settings.media, 'MediaPopover', return_value=MagicMock()), \
                     patch.object(settings.media, 'load_selected_webcam', return_value=None), \
                     patch.object(settings.Settings, 'refresh', return_value=True):
                    settings.Settings(MagicMock(), desktop_stub, Path('/usr/lib/lumenstep'), '/theme')
                if expect_restore:
                    outputs_mock.restore.assert_called_once()
                else:
                    outputs_mock.restore.assert_not_called()


if __name__ == '__main__':
    unittest.main()
