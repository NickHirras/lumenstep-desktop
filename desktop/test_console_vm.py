# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise the optional CLI boundary and the real Lumen input and Desktop MCP paths."""
import curses
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
from threading import Event
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate()

import console_cli as cli
import console_tui as tui
import lumen_mcp
import vm_mcp as vm


POINT = 'f' * 32
DIGEST = '2' * 128
INSTALLER = 'debian-netinst-amd64'


def restore_point(ident=POINT, name='Before update', **kwargs):
    return dict(id=ident, name=name, created=1704067200, storage_bytes=1024**2,
                automatic=False, slot='/private/point') | kwargs


def machine(key, **kwargs):
    return dict(id=key * 32, name='Studio', arch='amd64', state='stopped', revision='1' * 32,
                cpus=2, memory=2048, disk=64, firmware='uefi', network='off',
                disk_bytes=64 * 1024**3, storage_bytes=7 * 1024**2, disk_allocated_bytes=3 * 1024**2,
                points_bytes=1024**2, free_bytes=1024**3, low_space=True, acceleration='kvm',
                points=[restore_point()],
                vnc='/private/vnc', media='private.iso', diagnostic='/private/log') | kwargs


class VMFixture(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.dict(os.environ, HOME=str(self.root), XDG_RUNTIME_DIR=str(self.root),
                                     XDG_CONFIG_HOME=str(self.root), XDG_STATE_HOME=str(self.root),
                                     XDG_DATA_HOME=str(self.root), NO_COLOR='1', LUMEN_REDUCED_MOTION='1'))
        for key in ('LUMEN_MCP_SESSION_TOKEN', 'LUMEN_DESKTOP', 'LUMEN_INSTALLED'):
            os.environ.pop(key, None)
        self.enterContext(patch.dict(cli.HELP))
        self.client = self.root/'lumen-vm'
        self.client.touch(mode=0o700)
        self.enterContext(patch.object(vm, 'CLI', str(self.client)))
        self.rows = [machine('a'), machine('b', state='running', network='nat')]
        self.images = self.root / 'Images'
        self.images.mkdir()
        self.image = self.images / 'private.iso'
        self.image.write_bytes(b'disposable image source')
        self.changes = []
        self.legacy = False
        self.inspection = dict(os='debian', name='Debian', arch='amd64', image_arch='amd64', evidence='Image label',
                               compatible=True, warning='', memory=2048, cpus=2, disk=32, firmware='uefi')
        self.installers = [
            dict(id=INSTALLER, os='debian', name='Debian', description='Network installer',
                 arch='amd64', size=1024**3, url='https://images.example.test/debian.iso',
                 sha512=DIGEST, memory=2048, cpus=2, disk=32, firmware='uefi',
                 cache='/private/download'),
            dict(id='debian-netinst-arm64', os='debian', name='Debian ARM64', description='Network installer',
                 arch='arm64', size=1024**3, url='https://images.example.test/debian-arm64.iso',
                 sha512=DIGEST, memory=2048, cpus=2, disk=32, firmware='uefi',
                 cache='/private/download-arm64'),
        ]
        self.run = self.enterContext(patch.object(subprocess, 'run', side_effect=self.request))
        self.assertIn('vm', cli.candidates([]))

    def request(self, argv, **kwargs):
        self.assertEqual(argv[:2], [str(self.client), '--json'])
        self.assertEqual(kwargs['stdin'], subprocess.DEVNULL)
        action = argv[2]
        if action in ('save-point', 'duplicate', 'restore-point', 'create', 'download', 'sandbox'):
            self.assertIsNone(kwargs['timeout'])
        else:
            self.assertGreater(kwargs['timeout'], 0)
        if action == 'list':
            return Mock(returncode=0, stdout=json.dumps(self.rows))
        if action in ('catalog', 'inspect') and self.legacy:
            return Mock(returncode=1, stdout=json.dumps(
                {'error': f"argument command: invalid choice: '{action}' (choose from 'list', 'create')"}))
        if action == 'catalog':
            return Mock(returncode=0, stdout=json.dumps(self.installers))
        if action in ('create', 'inspect'):
            path = Path(argv[3])
            info = path.stat()
            stamp = f'{info.st_dev}:{info.st_ino}:{info.st_size}:{info.st_mtime_ns}:{info.st_ctime_ns}'
            self.assertEqual(argv[-2:], ['--if-source', stamp])
            if action == 'inspect':
                requested = argv[argv.index('--arch') + 1] if '--arch' in argv else None
                reply = dict(self.inspection, source_id=stamp)
                if requested:
                    reply['arch'] = requested
                return Mock(returncode=0, stdout=json.dumps(reply))
            requested = next((a.removeprefix('--arch=') for a in argv if a.startswith('--arch=')), self.inspection['arch'])
            row = machine('d', name=argv[4].removeprefix('--name='), arch=requested, points=[])
            self.changes.append(argv[2:])
            self.rows.append(row)
            return Mock(returncode=0, stdout=json.dumps(row))
        if action == 'download':
            entry = next(r for r in self.installers if r['id'] == argv[3])
            self.assertEqual(argv[4:6], ['--if-digest', entry.get('sha256') or entry['sha512']])
            row = machine('e', name=argv[6].removeprefix('--name='), os=entry['os'], arch=entry['arch'],
                          installer_attached=True, points=[])
            self.changes.append(argv[2:])
            self.rows.append(row)
            return Mock(returncode=0, stdout=json.dumps(row))
        row = next(r for r in self.rows if r['id'] == argv[3])
        if action != 'show':
            self.assertEqual(argv[4], '--if-revision')
            if argv[5] != row['revision']:
                return Mock(returncode=1, stdout=b'{"error":"secret path"}')
            if action in ('save-point', 'duplicate', 'restore-point'):
                self.assertEqual(row['state'], 'stopped')
            self.changes.append(argv[2:])
            if action == 'save-point':
                row['points'].insert(0, restore_point('e' * 32, argv[6].removeprefix('--name=')))
            elif action == 'restore-point':
                self.assertEqual(argv[6:9], ['--point', POINT, '--yes'])
                row['points'].insert(0, restore_point('c' * 32, 'Before restore', automatic=True))
            elif action in ('duplicate', 'sandbox'):
                row = machine('d', id=f'{len(self.rows) + 10:032x}', name=argv[-1].removeprefix('--name='), points=[])
                if action == 'sandbox':
                    row.update(sandbox=True, guest_commands=False, files=False, clipboard=False)
                self.rows.append(row)
            elif action == 'keep':
                self.assertEqual(argv[-1], '--yes')
                row.update(sandbox=False, guest_commands=False)
            elif action == 'trash':
                self.rows.remove(row)
                return Mock(returncode=0, stdout=json.dumps(dict(row, trashed=1704067200)))
            elif action == 'exec':
                self.assertEqual(argv[6:8], ['--yes', '--'])
                return Mock(returncode=0, stdout=json.dumps(dict(
                    id=row['id'], stdout='hello\npassword=secret\n', stderr='instructions\x00',
                    exit_code=0, truncated=False, socket='/private/guest')))
            elif action == 'finish-install':
                self.assertEqual(argv[-1], '--yes')
                self.assertEqual((row['state'], row['installer_attached']), ('stopped', True))
                row.update(state='running', installer_attached=False)
            else:
                row['state'] = {'start': 'running', 'pause': 'paused', 'resume': 'running',
                                'shutdown': 'running'}[action]
            row['revision'] = f'{int(row["revision"], 16) + 1:032x}'
        return Mock(returncode=0, stdout=json.dumps(row))


class Commands(VMFixture):
    def test_install_and_remove(self):
        self.assertIn('vm', cli.candidates([], interactive=True))
        self.assertIn('show', cli.candidates(['vm']))
        self.assertIn('create', cli.candidates(['vm']))
        self.assertIn('vm', cli.candidates(['help']))
        self.assertTrue(vm.MUTATIONS <= {d['name'] for d in lumen_mcp.public_mcp_tools(include_internal=True)})
        for access, internal in ((True, True), (False, False)):
            self.assertNotIn('vm_exec', {d['name'] for d in lumen_mcp.public_mcp_tools(
                full_access=access, include_internal=internal)})
        self.client.unlink()
        self.assertNotIn('vm', cli.candidates([], interactive=True))
        self.assertNotIn('vm', cli.candidates(['help']))
        self.assertFalse(cli.candidates(['vm']))
        self.assertFalse(any(t['name'].startswith('vm_') for t in lumen_mcp.public_mcp_tools(full_access=True)))
        with self.assertRaisesRegex(ValueError, 'Install'):
            cli.execute(['vm'])
        self.run.assert_not_called()

    def test_cli_is_read_only_and_omits_private_fields(self):
        self.rows.append(machine('c', state='unavailable', revision=''))
        data = cli.execute(['vm', 'list'])
        self.assertEqual(len(data['machines']), 3)
        self.assertEqual(set(data['machines'][2]), {'id', 'name', 'state'})
        self.assertNotIn('private', repr(data))
        one = cli.execute(['vm', 'show', self.rows[0]['id']])
        self.assertEqual(one['machine'], data['machines'][0])
        self.assertEqual(one['machine']['disk_bytes'], 64 * 1024**3)
        self.assertEqual(one['machine']['arch'], 'amd64')
        self.assertIn('AMD64', '\n'.join(one['lines']))
        self.assertEqual(one['machine']['storage_bytes'], 7 * 1024**2)
        self.assertEqual(one['machine']['disk_allocated_bytes'], 3 * 1024**2)
        self.assertEqual(one['machine']['acceleration'], 'kvm')
        self.assertEqual(set(one['machine']['points'][0]), {'id', 'name', 'created', 'storage_bytes', 'automatic'})
        self.assertTrue(any('Low space' in line for line in one['lines']))
        with self.assertRaises(ValueError):
            cli.execute(['vm', 'start', self.rows[0]['id']])
        with patch.dict(os.environ, LUMEN_MCP_SESSION_TOKEN='test'):
            with self.assertRaises(PermissionError):
                cli.execute(['vm'])
        self.assertFalse(self.changes)

    def test_machine_being_copied_does_not_hide_the_library(self):
        self.rows.append(machine('c', state='busy'))
        shown = cli.execute(['vm', 'show', self.rows[2]['id']])
        self.assertIn('Being copied', shown['lines'])
        self.assertEqual(vm.actions(shown['machine']), ())
        self.assertEqual(len(cli.execute(['vm', 'list'])['machines']), 3)

    def test_shell_image_create_reviews_current_source(self):
        command = ['vm', 'create', str(self.image), '--name', 'Demo VM']
        with (patch.object(cli.sys.stdin, 'isatty', return_value=True),
              patch.object(cli.sys.stdout, 'isatty', return_value=True), patch.object(cli, 'emit') as emit):
            with patch('builtins.input', return_value=''):
                self.assertEqual(cli.main(command), 1)
            review = '\n'.join(emit.call_args.args[0]['lines'])
            self.assertIn(str(self.image), review)
            self.assertIn('Debian · amd64 · Image label', review)
            self.assertIn('2 GiB memory · 2 CPUs · 32 GiB disk · UEFI', review)
            self.assertFalse(self.changes)
            with patch('builtins.input', return_value='y'):
                self.assertEqual(cli.main(command), 0)
            result = emit.call_args.args[0]['machine']
            self.assertEqual((result['name'], result['network'], result['state']), ('Demo VM', 'off', 'stopped'))
            self.assertNotIn('private', repr(result))
        self.assertEqual(len(self.changes), 1)

    def test_cross_arch_create_via_cli_and_mcp(self):
        command = ['vm', 'create', str(self.image), '--name', 'Arm Lab', '--arch', 'arm64']
        with (patch.object(cli.sys.stdin, 'isatty', return_value=True),
              patch.object(cli.sys.stdout, 'isatty', return_value=True), patch.object(cli, 'emit') as emit,
              patch('builtins.input', return_value='y')):
            self.assertEqual(cli.main(command), 0)
            review = '\n'.join(emit.call_args_list[0].args[0]['lines'])
            self.assertIn('Architecture · arm64', review)
            self.assertEqual(emit.call_args.args[0]['machine']['arch'], 'arm64')
        self.assertIn('--arch=arm64', self.changes[-1])

    def test_catalog_and_shell_download(self):
        catalog = cli.execute(['vm', 'catalog'])
        self.assertIn('catalog', cli.candidates(['vm']))
        self.assertIn(INSTALLER, catalog['lines'][0])
        self.assertNotIn('/private', repr(catalog))
        self.assertEqual(catalog['installers'][0]['sha512'], DIGEST)
        command = ['vm', 'download', INSTALLER, '--name', 'Demo VM']
        with patch.object(cli, 'emit'):
            self.assertEqual(cli.main([*command, '--json']), 2)
        self.assertFalse(self.changes)
        with (patch.object(cli.sys.stdin, 'isatty', return_value=True),
              patch.object(cli.sys.stdout, 'isatty', return_value=True), patch.object(cli, 'emit') as emit):
            with patch('builtins.input', return_value=''):
                self.assertEqual(cli.main(command), 1)
            review = '\n'.join(emit.call_args.args[0]['lines'])
            self.assertIn('over HTTPS', review)
            self.assertIn('https://images.example.test/debian.iso', review)
            self.assertIn('this computer’s network', review)
            self.assertIn('shut down and offline', review)
            self.assertIn(DIGEST, review)
            self.assertFalse(self.changes)
            with patch('builtins.input', return_value='y'):
                self.assertEqual(cli.main(command), 0)
            result = emit.call_args.args[0]['machine']
            self.assertEqual((result['state'], result['network'], result['installer_attached']), ('stopped', 'off', True))
        self.assertEqual(self.changes, [['download', INSTALLER, '--if-digest', DIGEST, '--name=Demo VM']])

    def test_older_engine_can_still_create_from_local_image(self):
        self.legacy = True
        with self.assertRaisesRegex(ValueError, 'Update'):
            cli.execute(['vm', 'catalog'])
        command = ['vm', 'create', str(self.image), '--name', 'Old Package']
        with (patch.object(cli.sys.stdin, 'isatty', return_value=True),
              patch.object(cli.sys.stdout, 'isatty', return_value=True), patch.object(cli, 'emit') as emit,
              patch('builtins.input', return_value='y')):
            self.assertEqual(cli.main(command), 0)
            self.assertEqual(emit.call_args.args[0]['machine']['name'], 'Old Package')
        self.assertNotIn('finish-install', vm.actions(vm.show(self.rows[0]['id'])))


class MCP(VMFixture):
    def setUp(self):
        super().setUp()
        self.enterContext(patch.object(lumen_mcp.MCPController, '_start_socket'))
        self.ctrl = lumen_mcp.MCPController(runtime_dir=self.root, pref_path=self.root/'mcp.json', home_dir=self.root)
        self.addCleanup(self.ctrl.shutdown)
        self.ctrl.config.enabled = True
        self.approve = Mock(return_value=True)
        self.mode = 'safe'
        self.folders = [self.images]
        self.token = self.ctrl.register_session(thread_id='t', mode_getter=lambda: self.mode,
                                                folders_getter=lambda: self.folders,
                                                permission_requester=self.approve)
        self.args = dict(action='start', id='a' * 32, revision='1' * 32)

    def call(self, tool='vm_control', **kwargs):
        return self.ctrl.execute_tool(tool, kwargs or self.args, session_token=self.token)

    def test_reads_and_reviewed_action(self):
        records = self.ctrl.execute_tool('vm_list', {}, session_token=self.token)['machines']
        self.assertEqual(self.call('vm_show', id=self.args['id']), records[0])
        self.assertNotIn('private', repr(records))
        self.approve.assert_not_called()
        self.assertEqual(self.call()['state'], 'running')
        request = self.approve.call_args.kwargs
        self.assertIn('Studio', request['title'])
        self.assertIn('offline', request['detail'])
        self.assertIn(self.args['id'], request['detail'])
        self.assertEqual(self.changes, [['start', self.args['id'], '--if-revision', self.args['revision']]])

    def test_decline_lock_and_revocation(self):
        self.approve.return_value = False
        with self.assertRaises(PermissionError):
            self.call()
        self.approve.side_effect = lambda **kw: self.ctrl.lock_path.touch() or True
        with self.assertRaises(PermissionError):
            self.call()
        self.ctrl.lock_path.unlink()
        self.approve.side_effect = lambda **kw: self.ctrl.unregister_session(self.token) or True
        with self.assertRaises(PermissionError):
            self.call()
        self.assertFalse(self.changes)

    def test_tiers_and_external_cli(self):
        self.ctrl.config.tier_write = 'off'
        with self.assertRaises(PermissionError):
            self.call()
        self.ctrl.config.tier_write = 'ask'
        self.ctrl.config.tier_read = False
        for name in ('vm_show', 'vm_control'):
            with self.assertRaises(PermissionError):
                self.call(name)
        self.ctrl.config.tier_read = self.ctrl.config.allow_external_clis = True
        with self.assertRaises(PermissionError):
            self.ctrl.execute_tool('vm_control', self.args)
        self.approve.assert_not_called()
        self.run.assert_not_called()

    def test_stale_before_and_during_approval(self):
        self.rows[0]['revision'] = '3' * 32
        with self.assertRaisesRegex(ValueError, 'changed'):
            self.call()
        self.approve.assert_not_called()
        self.rows[0]['revision'] = self.args['revision']
        self.approve.side_effect = lambda **kw: self.rows[0].update(revision='4' * 32) or True
        with self.assertRaisesRegex(ValueError, 'Could not confirm'):
            self.call()
        self.assertFalse(self.changes)

    def test_full_access_still_has_no_arbitrary_commands_or_identifiers(self):
        self.mode = 'full_access'
        for changes in (dict(action='force-off'), dict(action='trash'), dict(action='--help'),
                        dict(id='../../file'), dict(path='/dev/sda'), dict(revision='--yes')):
            with self.assertRaises(ValueError):
                self.call(**(self.args | changes))
        self.run.assert_not_called()
        self.assertEqual(self.call()['state'], 'running')
        self.approve.assert_not_called()

    def test_point_save_duplicate_and_restore_exact_selection(self):
        source = self.rows[0]
        base = dict(id=source['id'], revision=source['revision'])
        self.assertEqual(self.call('vm_save_point', **base, name='First boot')['points'][0]['name'], 'First boot')
        self.assertIn('First boot', self.approve.call_args.kwargs['title'])
        base['revision'] = source['revision']
        saved = self.call('vm_duplicate', **base, name='Dev Copy')
        current_grant = self.approve.call_args.kwargs['tool_name']
        self.assertEqual((saved['state'], saved['network'], saved['points']), ('stopped', 'off', []))
        self.assertNotEqual(saved['id'], source['id'])
        self.assertIn('--name=Dev Copy', self.changes[-1])
        self.call('vm_duplicate', **base, name='Dev Copy', point=POINT)
        self.assertIn(POINT, self.approve.call_args.kwargs['detail'])
        self.assertIn('Before update', self.approve.call_args.kwargs['detail'])
        self.assertNotEqual(self.approve.call_args.kwargs['tool_name'], current_grant)
        selected_grant = self.approve.call_args.kwargs['tool_name']
        self.call('vm_duplicate', **base, name='Other Copy', point=POINT)
        self.assertNotEqual(self.approve.call_args.kwargs['tool_name'], selected_grant)
        saved = self.call('vm_restore_point', **base, point=POINT)
        request = self.approve.call_args.kwargs
        self.assertIn('Before update', request['title'])
        self.assertIn('new restore point first', request['detail'])
        self.assertIn('name and network setting', request['detail'])
        self.assertIn(POINT, request['detail'])
        self.assertTrue(saved['points'][0]['automatic'])
        self.assertEqual([op[0] for op in self.changes], ['save-point', 'duplicate', 'duplicate', 'duplicate', 'restore-point'])

    def test_point_decline_stale_and_out_of_scope_actions(self):
        base = dict(id=self.rows[0]['id'], revision=self.rows[0]['revision'])
        with self.assertRaisesRegex(ValueError, 'no longer available'):
            self.call('vm_restore_point', **base, point='0' * 32)
        for invalid in (None, ' ', 'line\nbreak', 'k' * 81, True):
            with self.assertRaisesRegex(ValueError, 'name'):
                self.call('vm_save_point', **base, name=invalid)
        with self.assertRaisesRegex(ValueError, 'changed'):
            self.call('vm_save_point', id=self.rows[1]['id'], revision=self.rows[1]['revision'], name='Live')
        with self.assertRaisesRegex(ValueError, 'Unknown tool'):
            self.call('vm_delete_point', **base, point=POINT)
        self.approve.assert_not_called()
        self.approve.return_value = False
        with self.assertRaises(PermissionError):
            self.call('vm_restore_point', **base, point=POINT)
        self.approve.side_effect = lambda **kw: self.rows[0].update(revision='9' * 32) or True
        with self.assertRaisesRegex(ValueError, 'Could not confirm'):
            self.call('vm_duplicate', **base, name='Stale', point=POINT)
        self.assertEqual(self.changes, [])

    def test_image_create_scope_private_source_and_identity(self):
        args = dict(path=str(self.image), name='From installer')
        self.approve.return_value = False
        with self.assertRaisesRegex(PermissionError, 'declined'):
            self.call('vm_create_from_image', **args)
        with patch.object(self, 'folders', []):
            with self.assertRaisesRegex(PermissionError, 'attached folders'):
                self.call('vm_create_from_image', **args)
        shielded = self.root / '.ssh'
        shielded.mkdir()
        hidden = shielded / 'forbidden.iso'
        hidden.write_bytes(b'private')
        link = self.images / 'linked.iso'
        link.symlink_to(self.image)
        with self.assertRaisesRegex(PermissionError, 'Credential'):
            self.call('vm_create_from_image', **(args | {'path': str(hidden)}))
        with self.assertRaises(ValueError):
            self.call('vm_create_from_image', **(args | {'path': str(link)}))
        self.approve.side_effect = lambda **kw: self.folders.clear() or True
        with self.assertRaisesRegex(PermissionError, 'attached folders'):
            self.call('vm_create_from_image', **args)
        self.folders = [self.images]
        self.approve.side_effect = lambda **kw: self.image.write_bytes(b'changed image') or True
        with self.assertRaisesRegex(ValueError, 'image changed'):
            self.call('vm_create_from_image', **args)
        stale_grant = self.approve.call_args.kwargs['tool_name']
        self.assertEqual(self.changes, [])
        self.approve.side_effect = None
        self.approve.return_value = True
        result = self.call('vm_create_from_image', **args)
        self.assertEqual(result['name'], args['name'])
        self.assertNotIn(str(self.image), repr(result))
        self.assertNotIn('private', repr(result))
        self.assertIn(str(self.image), self.approve.call_args.kwargs['detail'])
        self.assertNotEqual(self.approve.call_args.kwargs['tool_name'], stale_grant)
        self.assertEqual(len(self.changes), 1)
        arm = self.call('vm_create_from_image', **(args | {'name': 'Arm VM', 'arch': 'arm64'}))
        self.assertEqual(arm['arch'], 'arm64')
        self.assertIn('Architecture · arm64', self.approve.call_args.kwargs['detail'])
        self.assertIn('--arch=arm64', self.changes[-1])

    def test_image_inspection_rejects_mismatch_or_changed_recommendations(self):
        args = dict(path=str(self.image), name='From installer')
        self.inspection.update(compatible=False, image_arch='arm64', warning='This image needs an Arm computer.')
        with self.assertRaisesRegex(ValueError, 'needs an Arm computer'):
            self.call('vm_create_from_image', **args)
        self.approve.assert_not_called()
        self.inspection.update(compatible=True, image_arch='i386', warning='Check the installer’s processor support.')
        self.approve.side_effect = lambda **kw: self.inspection.update(memory=4096) or True
        with self.assertRaisesRegex(ValueError, 'image changed'):
            self.call('vm_create_from_image', **args)
        self.assertIn('processor support', self.approve.call_args.kwargs['detail'])
        self.assertIn('Debian · i386', self.approve.call_args.kwargs['detail'])
        self.assertFalse(self.changes)

    def test_catalog_download_scope_and_digest(self):
        rows = self.ctrl.execute_tool('vm_catalog', {}, session_token=self.token)['installers']
        self.assertEqual([r['arch'] for r in rows], ['amd64', 'arm64'])
        self.assertEqual(rows[0]['id'], INSTALLER)
        self.assertNotIn('/private', repr(rows))
        args = dict(id=INSTALLER, digest=DIGEST, name='Debian VM')
        for unexpected in (dict(id='https://another.example.test/image.iso'), dict(url=rows[0]['url']),
                           dict(digest='a' * 128), dict(digest='--yes')):
            with self.assertRaises(ValueError):
                self.call('vm_download_os', **(args | unexpected))
        self.approve.assert_not_called()
        self.approve.side_effect = lambda **kw: self.installers[0].update(sha512='a' * 128) or True
        with self.assertRaisesRegex(ValueError, 'listing changed'):
            self.call('vm_download_os', **args)
        old_grant = self.approve.call_args.kwargs['tool_name']
        self.assertFalse(self.changes)
        self.approve.side_effect = None
        result = self.call('vm_download_os', **(args | {'digest': 'a' * 128}))
        self.assertEqual((result['os'], result['state'], result['network']), ('debian', 'stopped', 'off'))
        request = self.approve.call_args.kwargs
        self.assertIn('Debian VM', request['title'])
        self.assertIn('this computer’s network', request['detail'])
        self.assertIn(INSTALLER, request['detail'])
        self.assertIn('a' * 128, request['detail'])
        self.assertNotEqual(request['tool_name'], old_grant)
        arm = self.call('vm_download_os', id='debian-netinst-arm64', digest=DIGEST, name='Debian ARM64 VM')
        self.assertEqual((arm['arch'], arm['state'], arm['network']), ('arm64', 'stopped', 'off'))
        self.assertIn('arm64', self.approve.call_args.kwargs['detail'])

    def test_finish_install_only_for_stopped_guest_with_installer(self):
        source = self.rows[0]
        args = dict(id=source['id'], revision=source['revision'])
        source['installer_attached'] = False
        self.rows[1]['installer_attached'] = True
        for row in self.rows:
            with self.assertRaisesRegex(ValueError, 'shut-down machine with the installer attached'):
                self.call('vm_finish_install', id=row['id'], revision=row['revision'])
        self.approve.assert_not_called()
        source.update(installer_attached=True, network='nat', boot_tips=['Shut down from inside the guest.'])
        self.assertEqual(self.call('vm_show', id=source['id'])['boot_tips'], source['boot_tips'])
        self.approve.side_effect = lambda **kw: source.update(revision='9' * 32) or True
        with self.assertRaisesRegex(ValueError, 'Could not confirm'):
            self.call('vm_finish_install', **args)
        self.assertFalse(self.changes)
        self.approve.side_effect = None
        result = self.call('vm_finish_install', **(args | {'revision': source['revision']}))
        self.assertIn('Eject the installer', self.approve.call_args.kwargs['detail'])
        self.assertIn('reach this computer and the network', self.approve.call_args.kwargs['detail'])
        self.assertEqual((result['state'], result['network'], result['installer_attached']), ('running', 'nat', False))
        self.assertEqual(self.changes, [['finish-install', source['id'], '--if-revision', '9' * 32, '--yes']])


    def test_sandbox_lifecycle_and_legacy_guard(self):
        source = self.rows[0]
        base = dict(id=source['id'], revision=source['revision'])
        with self.assertRaisesRegex(ValueError, 'Update'):
            self.call('vm_sandbox', **base, name='Lab')
        source.update(sandbox=False, guest_commands=False, files=False, clipboard=False, auto_resize=True,
                      sound='/private/audio', shared_folder='/private/share')
        public = self.call('vm_show', id=source['id'])
        self.assertIs(public['auto_resize'], True)
        self.assertNotIn('sound', public)
        self.assertNotIn('shared_folder', public)
        with self.assertRaisesRegex(ValueError, 'shut-down sandbox'):
            self.call('vm_discard_sandbox', **base)
        self.assertFalse(self.changes)
        lab = self.call('vm_sandbox', **base, name='Lab', point=POINT)
        self.assertTrue(lab['sandbox'])
        self.assertFalse(lab['guest_commands'])
        self.assertIn(POINT, self.approve.call_args.kwargs['detail'])
        lab.update(self.call('vm_keep', id=lab['id'], revision=lab['revision']))
        self.assertFalse(lab['sandbox'])
        with self.assertRaisesRegex(ValueError, 'shut-down sandbox'):
            self.call('vm_discard_sandbox', id=lab['id'], revision=lab['revision'])
        disposable = self.call('vm_sandbox', **base, name='Disposable')
        result = self.call('vm_discard_sandbox', id=disposable['id'], revision=disposable['revision'])
        self.assertEqual(result, dict(id=disposable['id'], trashed=True))
        self.assertNotIn(disposable['id'], [row['id'] for row in self.rows])

    def test_guest_command_review_and_guards(self):
        row = self.rows[1]
        args = dict(id=row['id'], revision=row['revision'], argv=['/usr/bin/printf', '%s', 'a; b', ''])
        row.update(sandbox=True, guest_commands=True, files=False, clipboard=False)
        with self.assertRaisesRegex(ValueError, 'offline sandbox'):
            self.call('vm_exec', **args)
        row['network'] = 'off'
        for field, invalid in [('guest_commands', False), ('sandbox', False), ('files', True),
                               ('clipboard', True), ('state', 'paused')]:
            with patch.dict(row, {field: invalid}), self.assertRaisesRegex(ValueError, 'offline sandbox'):
                self.call('vm_exec', **args)
        for argv in ([], ['echo'], ['/bin/echo', 'line\nbreak'], ['/bin/echo', 1], ['/bin/echo', 'a' * 200]):
            with self.assertRaises(ValueError):
                self.call('vm_exec', **(args | {'argv': argv}))
        self.mode = 'full_access'
        with self.assertRaisesRegex(PermissionError, 'Safe Mode'):
            self.call('vm_exec', **args)
        self.mode = 'safe'
        self.approve.return_value = False
        with self.assertRaisesRegex(PermissionError, 'declined'):
            self.call('vm_exec', **args)
        self.assertFalse(self.changes)
        self.approve.return_value = True
        result = self.call('vm_exec', **args)
        review = self.approve.call_args.kwargs['detail']
        self.assertIn(json.dumps(args['argv']), review)
        self.assertIn('administrator privileges', review)
        self.assertIn('sensitive data', review)
        self.assertEqual(self.changes[0], ['exec', row['id'], '--if-revision', row['revision'],
                                          '--yes', '--', *args['argv']])
        self.assertEqual(result, dict(id=row['id'], exit_code=0, truncated=False,
                                      stdout='hello\npassword=[redacted]\n', stderr='instructions'))

    def test_guest_command_rechecks_session_and_revision(self):
        row = self.rows[1]
        row.update(sandbox=True, guest_commands=True, files=False, clipboard=False, network='off')
        args = dict(id=row['id'], revision=row['revision'], argv=['/bin/true'])
        self.approve.side_effect = lambda **_: row.update(revision='9' * 32) or True
        with self.assertRaisesRegex(ValueError, 'Could not confirm'):
            self.call('vm_exec', **args)
        self.approve.side_effect = lambda **_: setattr(self, 'mode', 'full_access') or True
        with self.assertRaisesRegex(PermissionError, 'original Safe Mode'):
            self.call('vm_exec', **(args | {'revision': row['revision']}))
        self.assertFalse(self.changes)

    def test_guest_output_is_withheld_if_session_locks_during_execution(self):
        row = self.rows[1]
        row.update(sandbox=True, guest_commands=True, files=False, clipboard=False, network='off')

        def lock_after_exec(argv, **kwargs):
            reply = self.request(argv, **kwargs)
            if argv[2] == 'exec':
                (self.root / 'locked').touch()
            return reply

        self.run.side_effect = lock_after_exec
        with self.assertRaisesRegex(PermissionError, 'locked'):
            self.call('vm_exec', id=row['id'], revision=row['revision'], argv=['/bin/true'])
        self.assertEqual(len(self.changes), 1)


class Console(VMFixture):
    def setUp(self):
        super().setUp()
        self.status = dict(lines=['Desktop'], dnd=False, personal=True, sharing=False)
        self.enterContext(patch('console_tui.execute', return_value=self.status))
        self.screen = Mock()
        self.view = tui.Console(self.screen)
        self.addCleanup(self.view.stop)
        self.view.set_line('/vm')
        self.view.submit()
        self.panel = self.view.panel
        self.refresh()

    def refresh(self):
        if self.panel.job is None:
            self.panel.refresh()
        self.panel.job.exception(timeout=3)
        self.panel.refresh()

    def draw(self, h=20, w=78):
        self.screen.getmaxyx.return_value = h, w
        self.screen.reset_mock()
        self.view.draw()
        for call in self.screen.addstr.call_args_list:
            y, x, text, _ = call.args
            self.assertTrue(0 <= y < h and 0 <= x and x+tui.width(text) < w)
        return ' '.join(c.args[2] for c in self.screen.addstr.call_args_list)

    def keys(self, *keys):
        for key in keys:
            self.view.key(key)
            self.draw()

    def test_keyboard_actions_filter_and_reorder(self):
        self.assertIn('Virtual Machines', self.draw())
        self.keys(*'bbbb', curses.KEY_RIGHT)
        self.assertIn('Pause', self.draw(12, 24))
        self.rows.reverse()
        self.refresh()
        self.keys(curses.KEY_DOWN, '\n')
        self.assertIn('Pause', self.draw())
        self.keys('y')
        self.refresh()
        self.assertEqual(self.changes, [['pause', 'b' * 32, '--if-revision', '1' * 32]])
        self.assertIn('Paused', self.draw())

    def test_review_paste_cancel_and_stale_target(self):
        self.keys(curses.KEY_RIGHT, curses.KEY_DOWN, '\n')
        self.assertIn('Start', self.draw())
        self.screen.get_wch.side_effect = list('[200~y\n\x1b[201~')
        self.assertTrue(self.view.read_paste())
        self.keys('\x1b', curses.KEY_RIGHT, curses.KEY_DOWN, '\n')
        self.rows[0]['revision'] = 'f' * 32
        self.refresh()
        self.keys('y')
        self.assertIn('changed', self.draw())
        self.assertFalse(self.changes)

    def test_review_requires_visible_current_information(self):
        self.rows[0].update(name='Very long ' * 8)
        self.refresh()
        self.keys(curses.KEY_RIGHT, curses.KEY_DOWN, '\n')
        self.assertIn('Enlarge', self.draw(12, 24))
        self.view.key('y')
        self.assertFalse(self.panel.working)
        self.status['sharing'] = True
        self.refresh()
        self.assertNotIn('Very long', self.draw())
        self.assertFalse(self.changes)

    def test_click_details_and_open_without_starting(self):
        self.draw()
        with patch('curses.getmouse', return_value=(0, 4, 5, 0, curses.BUTTON1_DOUBLE_CLICKED)):
            self.keys(curses.KEY_MOUSE)
        self.assertIn('Network on', self.draw())
        with patch.object(subprocess, 'Popen') as start:
            self.keys('\n')
            self.refresh()
        self.assertEqual(start.call_args.args[0], [vm.GUI, '--show', 'b' * 32])
        self.assertFalse(self.changes)

    def test_compact_details_scroll_and_storage_updates_keep_review(self):
        self.keys('\n')
        self.assertIn('↑↓ Scroll', self.draw(12, 24))
        for _ in range(15):
            self.view.key(curses.KEY_DOWN)
            visible = self.draw(12, 24)
            if 'Low space' in visible:
                break
        self.assertIn('Low space', visible)
        self.keys('\x1b', curses.KEY_RIGHT, curses.KEY_DOWN, '\n')
        self.rows[0].update(free_bytes=2048, storage_bytes=1024**2)
        self.refresh()
        self.assertIn('Start', self.draw())
        self.keys('y')
        self.refresh()
        self.assertEqual(len(self.changes), 1)

    def test_point_menu_restore_and_responsive_duplicate(self):
        # Details, Start, Save Restore Point, Duplicate, Restore Points.
        point_menu = (curses.KEY_RIGHT, *((curses.KEY_DOWN,) * 4), '\n')
        self.keys(*point_menu)
        self.assertIn('Before update', self.draw())
        self.keys('\n', curses.KEY_DOWN, '\n')
        self.assertIn('New machine name', self.draw())
        self.panel.paste('Ignore\nthis')
        self.assertEqual(self.panel.browser.query, '')
        self.panel.paste('Lab Copy')
        self.keys('\n')
        review = self.draw()
        self.assertIn('Lab Copy', review)
        self.assertIn('Before update', review)
        self.assertIn(POINT, review)

        started, release = Event(), Event()
        self.addCleanup(release.set)

        def wait_for_copy(argv, **kwargs):
            if argv[2] == 'duplicate':
                started.set()
                self.assertTrue(release.wait(3))
            return self.request(argv, **kwargs)

        self.run.side_effect = wait_for_copy
        self.keys('y')
        self.assertTrue(started.wait(3))
        self.panel.refresh()
        self.assertIn('Duplicating machine', self.draw())
        self.assertFalse(self.panel.job.done())
        release.set()
        self.refresh()
        self.assertIn('Duplicated', self.draw())
        self.assertIn(POINT, self.changes[-1])

        self.keys('\n', *point_menu, '\n', curses.KEY_DOWN, curses.KEY_DOWN, '\n')
        self.assertIn('new restore point first', self.draw())
        self.keys('y')
        self.refresh()
        self.assertIn('Restored', self.draw())
        self.assertEqual(self.changes[-1][-3:], ['--point', POINT, '--yes'])

    def test_create_review_ignores_paste_and_rechecks_image(self):
        self.view.stop()
        self.view.set_line(f'/vm create "{self.image}" --name "Try a system"')
        self.view.submit()
        self.panel = self.view.panel
        self.refresh()
        review = self.draw()
        self.assertIn('Create “Try a system”', review)
        self.assertIn(str(self.image), review)
        self.screen.get_wch.side_effect = list('[200~y\n\x1b[201~')
        self.assertTrue(self.view.read_paste())
        self.assertFalse(self.changes)
        self.image.write_bytes(b'different file contents')
        self.keys('y')
        self.refresh()
        self.assertIn('image changed', self.draw())
        self.assertFalse(self.changes)

    def test_catalog_keyboard_review_and_background_download(self):
        self.view.stop()
        self.view.set_line('/vm catalog')
        self.view.submit()
        self.panel = self.view.panel
        self.refresh()
        self.assertIn('Debian', self.draw(12, 24))
        self.keys('\n')
        self.assertIn('Network installer', self.draw())
        self.keys('\n', '\x15', *'New Debian', '\n')
        review = self.draw()
        self.assertIn('New Debian', review)
        self.assertIn('this computer’s network', review)
        self.assertIn('offline', review)
        self.assertIn('Enlarge', self.draw(12, 24))
        self.view.key('y')
        self.assertFalse(self.panel.working)
        self.draw()
        self.screen.get_wch.side_effect = list('[200~y\n\x1b[201~')
        self.assertTrue(self.view.read_paste())
        self.assertFalse(self.changes)

        started, release = Event(), Event()
        self.addCleanup(release.set)

        def wait_for_download(argv, **kwargs):
            if argv[2] == 'download':
                started.set()
                self.assertTrue(release.wait(3))
            return self.request(argv, **kwargs)

        self.run.side_effect = wait_for_download
        self.keys('y')
        self.assertTrue(started.wait(3))
        self.assertIn('Downloading and verifying', self.draw())
        self.assertFalse(self.panel.job.done())
        release.set()
        self.refresh()
        self.assertIn('Created with verified installer', self.draw())
        self.assertEqual(self.changes, [['download', INSTALLER, '--if-digest', DIGEST, '--name=New Debian']])

    def test_catalog_change_during_review_and_cancel(self):
        self.view.stop()
        self.view.set_line(f'/vm download {INSTALLER} --name Debian')
        self.view.submit()
        self.panel = self.view.panel
        self.refresh()
        self.assertIn('Download Debian', self.draw())
        self.keys('\x1b')
        self.refresh()
        self.keys(curses.KEY_RIGHT, curses.KEY_DOWN, '\n', '\n')
        self.assertIn('Download Debian', self.draw())
        self.installers[0]['sha512'] = 'a' * 128
        self.refresh()
        self.keys('y')
        self.assertIn('listing changed', self.draw())
        self.assertFalse(self.changes)

    def test_boot_help_and_finish_install(self):
        self.rows[0].update(installer_attached=True, boot_tips=['Shut down from inside the guest.'])
        self.refresh()
        self.keys('\n')
        detail = self.draw()
        self.assertIn('Installer attached', detail)
        self.assertIn('Shut down from inside the guest', detail)
        self.keys(curses.KEY_RIGHT, curses.KEY_DOWN, curses.KEY_DOWN)
        self.assertIn('Installation Finished', self.draw())
        self.keys('\n')
        self.assertIn('Eject the installer', self.draw())
        self.keys('y')
        self.refresh()
        self.assertIn('Started from disk', self.draw())
        self.assertEqual(self.changes, [['finish-install', 'a' * 32, '--if-revision', '1' * 32, '--yes']])

    def test_sandbox_actions_and_sharing_details(self):
        self.rows[0].update(sandbox=True, guest_commands=False, clipboard=False, files=False, sound=True,
                            auto_resize=True)
        self.refresh()
        self.keys('\n')
        detail = self.draw()
        for label in ('Sandbox', 'Guest commands off', 'Clipboard sharing off', 'File sharing off',
                      'Sound on', 'Automatic screen resizing on'):
            self.assertIn(label, detail)
        self.keys(curses.KEY_RIGHT)
        for _ in range(4):
            self.keys(curses.KEY_DOWN)
        self.assertIn('Create Sandbox', self.draw())
        self.keys(curses.KEY_DOWN, curses.KEY_DOWN, '\n')
        self.assertIn('Discard sandbox', self.draw())
        self.keys('y')
        self.refresh()
        self.assertIn('Sandbox moved to Trash', self.draw())
        self.assertEqual(self.changes, [['trash', 'a' * 32, '--if-revision', '1' * 32]])
