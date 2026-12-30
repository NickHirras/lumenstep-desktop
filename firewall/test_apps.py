# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise the unprivileged app policy on disposable Flatpak settings."""

import os
from pathlib import Path
import socket
import subprocess
import tempfile
import unittest
from unittest.mock import patch

if __package__:
    from . import apps
else:
    import apps

try:
    from gi.repository import GLib
except ImportError:
    GLib = None


APP = 'org.example.FirewallProbe'
OTHER = 'org.example.SecondApp'
ISOLATED = (Path('/run/.containerenv').is_file()
            and os.environ.get('LUMEN_FIREWALL_FLATPAK_TEST') == '1'
            and os.getuid() != 0)


class Identity(unittest.TestCase):
    def test_only_flatpak_application_ids(self):
        for value in (None, 10, '../../etc/passwd', '--system', 'org.example', 'foo/bar/baz',
                      'org.2example.App', 'my-org.example.App', 'org.example.' + 'a' * 255):
            self.assertFalse(apps.valid_id(value), value)
        self.assertTrue(apps.valid_id(APP))
        self.assertTrue(apps.valid_id('org.example.Probe-App'))

    def test_catalog_uses_installed_id_and_deduplicates(self):
        output = f'Application ID\tName\n{APP}\tProbe\n{APP}\t\n{OTHER}\tOther App\n'
        with patch.object(apps.subprocess, 'run', return_value=subprocess.CompletedProcess(
                [], 0, stdout=output)) as run:
            self.assertEqual(apps.installed_apps(), {APP: 'Probe', OTHER: 'Other App'})
            self.assertEqual(run.call_args.args[0][1:], ['list', '--app', '--columns=application,name'])

    def test_changes_require_account_and_strict_boolean(self):
        self.assertTrue(apps.request({'op': 'app', 'id': APP, 'allowed': 0})['error'])
        with patch.object(apps.os, 'getuid', return_value=0):
            self.assertTrue(apps.request({'op': 'apps'})['error'])


@unittest.skipUnless(GLib, 'Requires PyGObject for the Flatpak key-file format.')
class Override(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.directory = Path(temporary.name) / 'overrides'
        self.path = self.directory / APP
        self.directory.mkdir()

    def change(self, allowed):
        apps.change(self.directory, APP, allowed, GLib)

    def row(self):
        return apps.app_rows(self.directory, {APP: 'Probe'}, GLib)[0]

    def test_default_block_restore(self):
        self.assertEqual(self.row()['status'], 'default')
        self.assertTrue(self.row()['default'])
        self.change(False)
        self.assertEqual(self.row()['status'], 'blocked')
        self.assertIn('shared=!network;', self.path.read_text())
        blocked = self.path.read_bytes()
        self.change(False)
        self.assertEqual(self.path.read_bytes(), blocked)
        self.change(True)
        self.assertEqual(self.row()['status'], 'default')
        self.assertFalse(self.path.exists())

    def test_restore_preserves_permissions_and_comments(self):
        others = '# Café\n[Context]\n# Leave IPC shared\nshared=network;ipc;\nsockets=wayland;\n\n'
        others += '[Environment]\nNOTE=value\n'
        self.path.write_text(others)
        self.change(False)
        self.assertIn('shared=!network;ipc;', self.path.read_text())
        self.change(True)
        self.assertEqual(self.path.read_text(), others)

    def test_restore_keeps_existing_context(self):
        self.path.write_text('# Keep this context\n[Context]\n')
        self.change(False)
        self.change(True)
        self.assertEqual(self.path.read_text(), '# Keep this context\n[Context]\n')

    def test_external_deny_cannot_be_removed(self):
        content = '[Context]\nshared=!network;ipc;\n'
        self.path.write_text(content)
        self.assertEqual(self.row()['status'], 'external')
        self.assertFalse(self.row()['editable'])
        with self.assertRaises(apps.AppError):
            self.change(True)
        self.assertEqual(self.path.read_text(), content)

    def test_unreadable_override_is_read_only(self):
        target = self.directory.parent / 'target'
        target.write_text('[Context]\nshared=network;\n')
        self.path.symlink_to(target)
        self.assertEqual(self.row()['status'], 'unavailable')
        with self.assertRaises(OSError):
            self.change(False)
        self.assertEqual(target.read_text(), '[Context]\nshared=network;\n')
        self.path.unlink()
        self.path.write_text('[Context\nshared=ipc;\n')
        self.assertEqual(self.row()['status'], 'unavailable')

    def test_concurrent_edit_is_not_overwritten(self):
        self.path.write_text('[Context]\nshared=network;\n')
        override = apps.Override(self.path, GLib)
        changed = '[Context]\nshared=ipc;!network;\n'
        self.path.write_text(changed)
        with self.assertRaises(apps.AppError):
            override.set_allowed(False)
        self.assertEqual(self.path.read_text(), changed)


@unittest.skipUnless(ISOLATED and GLib, 'Requires a disposable Flatpak test container.')
class Flatpak(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix='firewall-flatpak-')
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        environment = patch.dict(os.environ, {
            'HOME': str(self.root),
            'XDG_DATA_HOME': str(self.root / 'data'),
            'XDG_CONFIG_HOME': str(self.root / 'config'),
            'XDG_CACHE_HOME': str(self.root / 'cache'),
            'FLATPAK_USER_DIR': str(self.root / 'user'),
            'FLATPAK_SYSTEM_DIR': str(self.root / 'system'),
        })
        environment.start()
        self.addCleanup(environment.stop)
        arch = self.flatpak('--default-arch')
        platform = 'org.example.FirewallPlatform'
        runtime = f'{platform}/{arch}/stable'
        for path in ('runtime/usr/bin', 'runtime/files', 'app/files/bin', 'app/export'):
            (self.root / path).mkdir(parents=True)
        (self.root / 'runtime/metadata').write_text(
            f'[Runtime]\nname={platform}\nruntime={runtime}\nsdk={runtime}\n')
        (self.root / 'app/metadata').write_text(
            f'[Application]\nname={APP}\nruntime={runtime}\nsdk={runtime}\ncommand=probe\n'
            '[Context]\nshared=network;ipc;\n')
        subprocess.run(['cc', '-static', '-x', 'c', '-o', 'app/files/bin/probe', '-'],
                       input=PROBE, text=True, check=True, cwd=self.root, timeout=15)
        self.flatpak('build-export', '--runtime', 'repo', 'runtime', 'stable')
        self.flatpak('build-export', 'repo', 'app', 'stable')
        repo_url = (self.root / 'repo').as_uri()
        # Initialize an empty system repository using the disposable user's permissions.
        with patch.dict(os.environ, {'FLATPAK_USER_DIR': os.environ['FLATPAK_SYSTEM_DIR']}):
            self.flatpak('remote-add', '--user', '--no-gpg-verify', 'fixture', repo_url)
        self.flatpak('remote-add', '--user', '--no-gpg-verify', 'fixture', repo_url)
        self.flatpak('install', '--user', '-y', 'fixture', APP)

    def flatpak(self, *args):
        result = subprocess.run([apps.FLATPAK, *args], cwd=self.root, capture_output=True,
                                text=True, timeout=30)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        return result.stdout.strip()

    def set_allowed(self, allowed):
        reply = apps.request({'op': 'app', 'id': APP, 'allowed': allowed})
        self.assertFalse(reply['error'], reply)
        [app] = reply['apps']
        self.assertEqual(app['id'], APP)
        self.assertEqual(app['allowed'], allowed)

    def test_flatpak_consumes_and_restores_the_override(self):
        self.assertIn(APP, apps.installed_apps())
        self.flatpak('override', '--user', '--nosocket=wayland', APP)
        self.assertIn('network;', self.flatpak('info', '--show-permissions', APP))
        self.set_allowed(False)
        permissions = self.flatpak('info', '--show-permissions', APP)
        self.assertNotIn('network;', permissions.replace('!network;', ''))
        self.assertIn('!wayland;', self.flatpak('override', '--show', '--user', APP))
        self.set_allowed(True)
        self.assertIn('network;', self.flatpak('info', '--show-permissions', APP))
        self.assertIn('!wayland;', self.flatpak('override', '--show', '--user', APP))
        self.set_allowed(False)
        self.flatpak('override', '--user', '--unshare=network', APP)
        reply = apps.request({'op': 'app', 'id': APP, 'allowed': True})
        self.assertTrue(reply['error'], reply)
        self.assertEqual(reply['apps'][0]['status'], 'external')

    def test_restore_keeps_a_default_flatpak_block(self):
        self.flatpak('override', '--user', '--unshare=network')
        before = self.flatpak('info', '--show-permissions', APP)
        self.set_allowed(False)
        self.set_allowed(True)
        self.assertEqual(self.flatpak('info', '--show-permissions', APP), before)
        self.assertIn('!network;', self.flatpak('override', '--show', '--user'))

    def test_flatpak_separates_the_app_network_namespace(self):
        launch = ('run', '--no-documents-portal', '--no-a11y-bus', '--no-session-bus', APP)
        for version, family, loopback in (('4', socket.AF_INET, '127.0.0.1'),
                                         ('6', socket.AF_INET6, '::1')):
            with self.subTest(version=version), socket.socket(family, socket.SOCK_STREAM) as listener:
                listener.bind((loopback, 0))
                listener.listen()
                port = str(listener.getsockname()[1])
                self.assertEqual(self.flatpak(*launch, version, port).splitlines()[-1], '1 0')
                self.set_allowed(False)
                self.assertEqual(self.flatpak(*launch, version, port).splitlines()[-1], '0 1')
                self.set_allowed(True)
                self.assertEqual(self.flatpak(*launch, version, port).splitlines()[-1], '1 0')


PROBE = r"""
#include <arpa/inet.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/socket.h>
#include <unistd.h>

int main(int argc, char **argv)
{
    if (argc != 3) return 1;
    unsigned short port = htons(atoi(argv[2]));
    struct sockaddr_in ipv4 = {
        .sin_family = AF_INET,
        .sin_port = port,
        .sin_addr.s_addr = htonl(INADDR_LOOPBACK),
    };
    struct sockaddr_in6 ipv6 = {
        .sin6_family = AF_INET6,
        .sin6_port = port,
        .sin6_addr = IN6ADDR_LOOPBACK_INIT,
    };
    int family = argv[1][0] == '6' ? AF_INET6 : AF_INET;
    const struct sockaddr *address = family == AF_INET6 ?
        (struct sockaddr *)&ipv6 : (struct sockaddr *)&ipv4;
    socklen_t size = family == AF_INET6 ? sizeof ipv6 : sizeof ipv4;
    int outgoing = socket(family, SOCK_STREAM, 0);
    int incoming = socket(family, SOCK_STREAM, 0);
    if (outgoing < 0 || incoming < 0) return 1;
    int connects = connect(outgoing, address, size) == 0;
    int binds = bind(incoming, address, size) == 0;
    printf("%d %d\n", connects, binds);
    close(outgoing);
    close(incoming);
    return 0;
}
"""
