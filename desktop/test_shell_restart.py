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
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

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
        programs = {'Files': ('LumenFiles', []), 'Editor': ('LumenEditor', []), 'Calendar': ('LumenCalendar', [])}

        # Initial boot launches the configured / default startup app.
        self.assertEqual(
            shell.choose_startup_app(
                restart=False, test=False, lumen_open='Calendar', personal=True,
                startup_pref='Automatic', programs=programs, welcome_exists=True,
            ),
            'Calendar',
        )
        self.assertEqual(
            shell.choose_startup_app(
                restart=False, test=False, lumen_open=None, personal=True,
                startup_pref='Calendar', programs=programs, welcome_exists=True,
            ),
            'Calendar',
        )
        self.assertIsNone(
            shell.choose_startup_app(
                restart=False, test=False, lumen_open=None, personal=True,
                startup_pref='None', programs=programs, welcome_exists=True,
            )
        )
        for restore_pref in (shell.ASK_RESTORE, shell.ALWAYS_RESTORE):
            self.assertIsNone(
                shell.choose_startup_app(
                    restart=False, test=False, lumen_open=None, personal=True,
                    startup_pref=restore_pref, programs=programs, welcome_exists=True,
                )
            )
        self.assertEqual(
            shell.choose_startup_app(
                restart=False, test=False, lumen_open=None, personal=True,
                startup_pref='Automatic', programs=programs, welcome_exists=False,
            ),
            'Files',
        )
        self.assertEqual(
            shell.choose_startup_app(
                restart=False, test=False, lumen_open=None, personal=True,
                startup_pref='Automatic', programs=programs, welcome_exists=True,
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
                    startup_pref=startup_pref, programs=programs, welcome_exists=welcome,
                )
            )

        # Test sessions never auto-open a startup app (they run exercise() instead).
        self.assertIsNone(
            shell.choose_startup_app(
                restart=False, test=True, lumen_open='Calendar', personal=True,
                startup_pref='Calendar', programs=programs, welcome_exists=True,
            )
        )


class ShellRestartWindowReuseTests(unittest.TestCase):
    def _make_stub_desktop(self, live_windows):
        stub = types.SimpleNamespace()
        stub.apps = {}
        stub.redraw_app = MagicMock()
        stub.settings = MagicMock()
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
            self.assertEqual(popen.call_args.kwargs.get('stdin'), shell.subprocess.DEVNULL)
            self.assertIs(stub.apps['Files'], fake_proc)

    def test_online_accounts_opens_embedded_settings(self) -> None:
        stub = self._make_stub_desktop([])
        shell.Desktop.online_accounts(stub)
        stub.settings.show.assert_called_once_with(9)


class ShellRestartIntegrationComponentTests(unittest.TestCase):
    def test_shortcut_retries_when_a_file_watch_is_unavailable(self):
        import assistant_broker
        broker = assistant_broker.AssistantBroker.__new__(assistant_broker.AssistantBroker)
        broker._stopped = False
        broker.show = MagicMock()
        with tempfile.TemporaryDirectory() as output, \
             patch.object(assistant_broker, 'Gio') as gio, patch.object(assistant_broker, 'GLib') as glib:
            broker.out_dir = Path(output)
            broker.trigger_path = broker.out_dir / 'show-assistant'
            gio.File.new_for_path.return_value.monitor_file.side_effect = OSError('watch limit')
            broker._start_trigger_watcher()
            glib.timeout_add.assert_called_once_with(300, broker._poll_tick)
            broker.trigger_path.touch()
            self.assertTrue(broker._poll_tick())
            self.assertTrue(broker._poll_tick())
            broker.show.assert_called_once_with()
            broker._stopped = True
            self.assertFalse(broker._poll_tick())

    def test_registrar_learns_a_windows_program_without_waiting(self) -> None:
        bus, changed, call = MagicMock(), MagicMock(), MagicMock()
        with patch.object(registrar.Gio, 'bus_own_name_on_connection', return_value=1):
            menus = registrar.Registrar(bus, changed)
        for sender in (':1.4', ':1.5'):     # Both number their first window 1.
            menus.call(bus, sender, '', '', 'RegisterWindow', registrar.GLib.Variant('(uo)', (1, '/MenuBar/1')), call)
        bus.call_sync.assert_not_called()
        self.assertIsNone(menus.wayland_menu(40))
        (answer, first), (_, second) = (asked.args[-2:] for asked in bus.call.call_args_list)
        bus.call_finish.return_value = registrar.GLib.Variant('(u)', (40,))
        answer(bus, None, first)
        self.assertEqual(menus.wayland_menu(40), (':1.4', '/MenuBar/1'))
        # A program that left before the answer is not remembered.
        menus.owner(bus, '', '', '', '', registrar.GLib.Variant('(sss)', (':1.5', ':1.5', '')))
        bus.call_finish.return_value = registrar.GLib.Variant('(u)', (50,))
        answer(bus, None, second)
        self.assertIsNone(menus.wayland_menu(50))

    def test_registrar_owns_name_with_replace_flags(self) -> None:
        bus = MagicMock()
        with patch.object(registrar.Gio, 'bus_own_name_on_connection', return_value=1) as own:
            registrar.Registrar(bus, lambda: None)
        expected = Gio.BusNameOwnerFlags.ALLOW_REPLACEMENT | Gio.BusNameOwnerFlags.REPLACE
        own.assert_called_once_with(bus, registrar.NAME, expected, None, None)

    def test_tray_owns_names_with_replace_flags_and_announces_host(self) -> None:
        bus = MagicMock()
        fake_settings = MagicMock()
        with patch.object(tray.Gio, 'bus_get_sync', return_value=bus), \
             patch.object(tray.Gio, 'bus_own_name_on_connection', return_value=1) as own:
            instance = tray.Tray(fake_settings)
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
                     patch.object(settings, 'ShellAppearance', return_value=MagicMock(state={})), \
                     patch.object(settings, 'Outputs', return_value=outputs_mock), \
                     patch.object(settings, 'Gtk', MagicMock()), \
                     patch.object(settings, 'Gdk', MagicMock()), \
                     patch.object(settings, 'GLib', MagicMock()), \
                     patch.object(settings.media, 'load_selected_webcam', return_value=None), \
                     patch.object(settings.Settings, 'refresh', return_value=True):
                    settings.Settings(desktop_stub, Path('/usr/lib/lumenstep'), '/theme')
                if expect_restore:
                    outputs_mock.restore.assert_called_once()
                else:
                    outputs_mock.restore.assert_not_called()


class ClipboardRestartAndIndicatorTests(unittest.TestCase):
    def test_profile_flags_and_indicator_states(self) -> None:
        import clipboard
        import socket

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            out = root / 'out'
            run_dir = root / 'run'
            cfg_dir = root / 'cfg'
            out.mkdir()
            run_dir.mkdir()
            cfg_dir.mkdir()
            (cfg_dir / 'lumenstep-clipboard').write_bytes(b'on-text\nno-panel\nlock-clear\n')

            listener = socket.socket(socket.AF_UNIX, socket.SOCK_SEQPACKET)
            sock_path = run_dir / 'lumenstep-clipboard.sock'
            listener.bind(str(sock_path))
            listener.listen(2)
            self.addCleanup(listener.close)

            light_palette = {'panel_fg': (28, 32, 38)}
            dark_palette = {'panel_fg': (242, 244, 248)}
            desktop_stub = types.SimpleNamespace(
                settings=types.SimpleNamespace(
                    appearance=types.SimpleNamespace(effective_palette=lambda: light_palette),
                    publish=MagicMock(),
                ),
                layers=None,
            )

            with patch.dict(os.environ, {'LUMEN_RUN': str(run_dir), 'XDG_CONFIG_HOME': str(cfg_dir)}), \
                 patch.object(clipboard.subprocess, 'Popen') as popen:
                instance = clipboard.Clipboard(desktop_stub, root, out, '/theme', personal=True)
                peer, _ = listener.accept()
                self.addCleanup(peer.close)
                popen.assert_not_called()
                self.assertTrue(instance.enabled)
                self.assertFalse(instance.images)
                self.assertFalse(instance.panel)
                self.assertTrue(instance.clear_on_lock)
                self.assertTrue(instance.persist)
                self.assertEqual(peer.recv(16), b'1LP')

                instance.set_persist(False)
                self.assertEqual((cfg_dir / 'lumenstep-clipboard').read_bytes(),
                                 b'on-text\nno-panel\nlock-clear\nno-persist\n')
                self.assertEqual(peer.recv(16), b'1LM')

                instance.set_persist(True)
                self.assertEqual((cfg_dir / 'lumenstep-clipboard').read_bytes(),
                                 b'on-text\nno-panel\nlock-clear\n')
                self.assertEqual(peer.recv(16), b'1LP')

                instance.available = True
                self.assertFalse(instance.indicator_visible())
                instance.set_panel(True)
                self.assertTrue(instance.indicator_visible())
                self.assertEqual((cfg_dir / 'lumenstep-clipboard').read_bytes(), b'on-text\nlock-clear\n')
                self.assertEqual(instance.indicator_label(), 'Clipboard History, empty')
                empty_bytes = bytes(instance.image.get_data())

                instance.count = 3
                instance.refresh_indicator()
                self.assertEqual(instance.indicator_label(), 'Clipboard History, 3 items')
                populated_bytes = bytes(instance.image.get_data())
                self.assertNotEqual(empty_bytes, populated_bytes)

                desktop_stub.settings.appearance = types.SimpleNamespace(effective_palette=lambda: dark_palette)
                instance.sync_appearance()
                self.assertNotEqual(populated_bytes, bytes(instance.image.get_data()))

                instance.set_images(True)
                self.assertEqual(peer.recv(16), b'2LP')
                instance.set_clear_on_lock(False)
                self.assertEqual(peer.recv(16), b'2KP')
                self.assertEqual((cfg_dir / 'lumenstep-clipboard').read_bytes(), b'on\n')
                instance.disconnect_for_restart()

            # Preview / non-personal mode never enables disk persistence on the seat helper.
            (cfg_dir / 'lumenstep-clipboard').write_bytes(b'on\nno-persist\n')
            with patch.dict(os.environ, {'LUMEN_RUN': str(run_dir), 'XDG_CONFIG_HOME': str(cfg_dir)}), \
                 patch.object(clipboard.subprocess, 'Popen') as popen:
                instance = clipboard.Clipboard(desktop_stub, root, out, '/theme', personal=True)
                peer2, _ = listener.accept()
                self.addCleanup(peer2.close)
                popen.assert_not_called()
                self.assertFalse(instance.persist)
                self.assertEqual(peer2.recv(16), b'2KM')
                instance.disconnect_for_restart()

                preview = clipboard.Clipboard(desktop_stub, root, out, '/theme', personal=False)
                peer3, _ = listener.accept()
                self.addCleanup(peer3.close)
                self.assertTrue(preview.persist)
                self.assertEqual(preview.mode(), b'0KM')
                preview.disconnect_for_restart()


if __name__ == '__main__':
    unittest.main()
