# SPDX-License-Identifier: GPL-2.0-or-later
"""Offline launches use disposable desktop entries and local test sockets."""

import json
import os
from pathlib import Path
import socket
import sys
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

import native

try:
    from gi.repository import Gio
except ImportError:
    Gio = None


@unittest.skipUnless(Gio is not None, 'requires GIO desktop entries')
class NativeTests(unittest.TestCase):
    def setUp(self):
        if os.getuid() == 0:
            self.skipTest('run as a disposable non-root account')
        parent = '/fixtures' if os.getenv('LUMEN_FIREWALL_NATIVE_TEST') == '1' else None
        self.temp = TemporaryDirectory(dir=parent)
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.config = self.root / 'config'
        self.addCleanup(patch.stopall)
        patch('gi.repository.GLib.get_user_config_dir', return_value=str(self.config)).start()
        self.app = self.entry('fixture.desktop', '/bin/true %% %f %c %k')
        patch.object(native, 'installed_apps', return_value={'fixture.desktop': self.app}).start()

    def entry(self, identifier, command, metadata=''):
        path = self.root / identifier
        path.write_text(f'[Desktop Entry]\nType=Application\nName=Local Fixture\nPath=/\nExec={command}\n{metadata}')
        return Gio.DesktopAppInfo.new_from_filename(str(path))

    def test_entry_fields_are_argv(self):
        self.assertEqual(native.argv_for(self.app),
                         ['/bin/true', '%', 'Local Fixture', self.app.get_filename()])
        self.assertFalse(native.valid_id('../../bad.desktop'))

    def test_offline_recent_document_uses_the_desktop_entry_field(self):
        path = '/home/user/Test document'
        self.assertEqual(native.argv_for(self.app, arguments=(path,))[2], path)
        entry = self.entry('uri.desktop', '/bin/true %U --end')
        self.assertEqual(native.argv_for(entry, arguments=(path,)),
                         ['/bin/true', 'file:///home/user/Test%20document', '--end'])

    def test_packaged_and_indirect_entries_are_excluded(self):
        for command, metadata in (
                ('/bin/true', 'Terminal=true\n'),
                ('/bin/true', 'DBusActivatable=true\n'),
                ('/bin/true', 'X-SnapInstanceName=fixture\n'),
                ('/bin/true', 'X-Flatpak=org.example.Fixture\n'),
                ('/usr/bin/env flatpak run org.example.Fixture', ''),
                ('/bin/true %Z', '')):
            with self.subTest(command=command, metadata=metadata):
                app = self.entry('unsupported.desktop', command, metadata)
                with self.assertRaises(native.AppError):
                    native.argv_for(app)

    def test_remembers_and_recovers_when_isolation_is_unavailable(self):
        with patch.object(native, 'require_tools'):
            result = native.request(dict(op='app', id='fixture.desktop', allowed=False))
            self.assertEqual(result['error'], '')
            self.assertEqual(result['apps'][0]['status'], 'blocked')
            self.assertTrue(native.blocked('fixture.desktop'))
        with patch.object(native, 'require_tools', side_effect=native.AppError(native.UNAVAILABLE)):
            row, = native.request(dict(op='apps'))['apps']
            self.assertTrue(row['editable'])
            self.assertFalse(row['canRunOffline'])
            result = native.request(dict(op='app', id='fixture.desktop', allowed=True))
            self.assertEqual(result['error'], '')
            self.assertFalse(native.blocked('fixture.desktop'))

    def test_one_shot_preserves_the_choice(self):
        with patch.object(native, 'launch') as launch:
            result = native.request(dict(op='run-offline', id='fixture.desktop'))
        launch.assert_called_once_with(self.app)
        self.assertEqual(result['error'], '')
        self.assertFalse(native.blocked('fixture.desktop'))

    @unittest.skipUnless(os.getenv('LUMEN_FIREWALL_NATIVE_TEST') == '1',
                         'run firewall/apps-test for the real namespace')
    def test_isolates_tcp_and_session_ipc_and_keeps_wayland(self):
        # The host here is the disposable container. There is no external network.
        report = self.root / 'report.json'
        runtime = Path(os.environ['XDG_RUNTIME_DIR'])
        with socket.socket() as server, socket.socket(socket.AF_UNIX) as display:
            server.bind(('127.0.0.1', 0))
            server.listen(1)
            display.bind(str(runtime / 'wayland-fixture'))
            display.listen(1)
            display.settimeout(5)
            script = self.root / 'probe.py'
            script.write_text("""
import json, os, pathlib, socket, sys
runtime = pathlib.Path(os.environ['XDG_RUNTIME_DIR'])
with socket.socket(socket.AF_UNIX) as display:
    display.connect(str(runtime / os.environ['WAYLAND_DISPLAY']))
try:
    with socket.create_connection(('127.0.0.1', int(sys.argv[2])), timeout=1):
        accessible = True
except OSError:
    accessible = False
pathlib.Path(sys.argv[1]).write_text(json.dumps({
    'namespace': os.readlink('/proc/self/ns/net'), 'loopbackReached': accessible,
    'hostSocketVisible': pathlib.Path(sys.argv[3]).exists(),
    'bus': os.environ.get('DBUS_SESSION_BUS_ADDRESS'),
}))
""")
            private_socket = runtime / 'online-app'
            private_socket.touch()
            isolated_args = [report, server.getsockname()[1], private_socket]
            command = ' '.join(f'"{arg}"' for arg in [sys.executable, script, *isolated_args])
            app = self.entry('probe.desktop', command)
            with patch.dict(os.environ, {'WAYLAND_DISPLAY': 'wayland-fixture'}):
                process = native.launch(app)
            try:
                connection, _ = display.accept()
                connection.close()
                self.assertEqual(process.wait(timeout=5), 0)
            finally:
                if process.poll() is None:
                    process.kill()
                    process.wait()
        result = json.loads(report.read_text())
        self.assertNotEqual(result['namespace'], os.readlink('/proc/self/ns/net'))
        self.assertFalse(result['loopbackReached'])
        self.assertFalse(result['hostSocketVisible'])
        self.assertNotEqual(result['bus'], os.environ.get('DBUS_SESSION_BUS_ADDRESS'))
        self.assertFalse(native.blocked('probe.desktop'))

    def test_namespace_failure_does_not_start_the_app(self):
        with patch.object(native, 'BWRAP', '/bin/false'), patch.object(
                native, 'display_socket', return_value=self.root / 'fake-wayland'):
            with self.assertRaisesRegex(native.AppError, 'Could not open the app offline'):
                native.launch(self.app)


if __name__ == '__main__':
    unittest.main()
