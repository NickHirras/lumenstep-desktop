# SPDX-License-Identifier: GPL-2.0-or-later
"""Console diagnostics run with temporary state, a fake shell and no real services."""
import json
import os
from pathlib import Path
from subprocess import CompletedProcess, TimeoutExpired
import tempfile
import unittest
from unittest.mock import Mock, patch
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import console_local as local


class LocalTests(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.dict(os.environ, HOME=str(self.tmp), XDG_STATE_HOME=str(self.tmp),
                                     XDG_RUNTIME_DIR=str(self.tmp), WAYLAND_DISPLAY='wayland-test',
                                     LUMEN_SOURCE=str(self.tmp / 'trusted checkout')))
        self.state = self.tmp / 'lumenstep'
        self.folder = self.state / 'logs' / '20261222-085000.a9AaBB'
        self.folder.mkdir(parents=True)
        (self.folder.parent / 'latest').symlink_to(self.folder.name)
        self.session = self.folder / 'session.log'
        self.rpc = Mock(side_effect=RuntimeError('No desktop session.'))

    def call(self, *args):
        result = local.handle(list(args), self.rpc)
        self.assertTrue(result['lines'])
        json.dumps(result)
        return result

    def test_read_only_logs(self):
        self.assertEqual(self.call('logs', 'list')['files'], [])
        self.session.write_bytes(b'Noise\nIssue 1\nissue 2\x1b]0;title\a\n')
        (self.folder / 'Files-010203.log').write_text('sample')
        self.assertEqual(self.call('logs', 'list')['files'], ['Files-010203.log', 'session.log'])
        self.assertEqual(self.call('logs', 'Files-010203')['entries'], ['sample'])
        result = self.call('logs', '--find', 'ISSUE', '--lines', '1')
        self.assertEqual(result['entries'], ['issue 2 ]0;title '])
        self.assertTrue(result['truncated'])
        self.assertIn(b'\x1b', self.session.read_bytes())
        self.session.write_bytes(b'prior\n' + b'X' * local.LOG_LIMIT + b'\nend')
        self.assertEqual(self.call('logs', '--find', 'prior')['entries'], [])
        self.assertEqual(self.call('logs', '--lines', '1')['entries'], ['end'])

    def test_untrusted_paths(self):
        (self.folder / 'link.log').symlink_to(self.tmp / 'secret')
        (self.tmp / 'secret').write_text('private')
        os.mkfifo(self.folder / 'pipe.log')
        self.session.write_text('normal')
        self.assertEqual(self.call('logs', 'list')['files'], ['session.log'])
        for name in ('link.log', 'pipe.log', '../session.log', str(self.session)):
            with self.assertRaises(ValueError):
                self.call('logs', name)
        latest = self.folder.parent / 'latest'
        latest.unlink()
        latest.symlink_to(self.tmp)
        (self.tmp / 'session.log').write_text('secret')
        with self.assertRaises(ValueError):
            self.call('logs')

    def test_inspection_never_consumes_or_prints_state(self):
        layout = self.state / 'session.json'
        self.assertEqual(self.call('recover')['layout'], 'absent')
        self.session.write_text('lumenstep-shell-supervisor: shell exited abnormally (exit status 1)\n')
        sample = json.dumps(dict(version=1, checkpoint=True, windows=[dict(title='confidential')]))
        for data, label in ((sample, 'checkpoint'), ('{', 'unreadable')):
            layout.write_text(data)
            info = self.call('recover')
            self.assertEqual(info['layout'], label)
            self.assertEqual(info['abnormal_exits'], 1)
            self.assertNotIn('confidential', json.dumps(info))
            self.assertEqual(layout.read_text(), data)

    @patch('console_local.shutil.disk_usage')
    @patch('console_local.subprocess.run')
    def test_shareable_report_is_offline_and_allowlisted(self, run, disk):
        disk.return_value.free = 1024
        run.return_value = CompletedProcess([], 0, stdout='lumenstep-private\tversion-private\tinstalled\n'
                                            'lumenstep-personal\tsecret\tunpacked\n')
        layout = self.state / 'session.json'
        saved = json.dumps(dict(version=1, checkpoint=True, windows=[dict(title='private', pid=67891)]))
        layout.write_text(saved)
        (self.folder / 'private-app.log').write_text('private')
        raw = (b'lumenstep-shell-supervisor: shell exited abnormally\n' + b'x'*local.LOG_LIMIT +
               b'\n/home/secret/file.txt private@example.com\n'
               b'lumenstep-shell-supervisor: failed to launch shell (secret)\n'
               b'lumenstep-shell-supervisor: shell exited abnormally (secret); crash-loop limit reached\n')
        self.session.write_bytes(raw)
        result = self.call('recover', 'report')
        self.assertEqual(result['report'], dict(layout='checkpoint', window_count=1,
                        session_log='tail', abnormal_exits=1, launch_failures=1, crash_loop=True,
                        installed_packages=1, incomplete_packages=1, low_disk_space=True))
        self.assertIn('last 128 KiB', ' '.join(result['lines']))
        for private in ('private', 'secret', 'personal', '67891', str(self.tmp), self.folder.name):
            self.assertNotIn(private, json.dumps(result))
        self.assertEqual(layout.read_text(), saved)
        self.assertEqual(self.session.read_bytes(), raw)
        self.rpc.assert_not_called()

    @patch('console_local.shutil.disk_usage', side_effect=OSError('/home/secret'))
    @patch('console_local.subprocess.run', side_effect=TimeoutExpired('secret', 5))
    def test_report_missing_or_unsafe_inputs_never_leak(self, run, disk):
        self.assertEqual(self.call('recover', 'report')['report']['layout'], 'absent')
        (self.state / 'session.json').write_text('secret{')
        target = self.tmp / 'secret'
        target.write_bytes(local.ABNORMAL_EXIT)
        self.session.symlink_to(target)
        result = self.call('recover', 'report')
        self.assertNotIn('secret', json.dumps(result))
        report = result['report']
        self.assertEqual(report['layout'], 'unreadable')
        self.assertEqual(report['session_log'], 'unavailable')
        for key in ('abnormal_exits', 'crash_loop', 'installed_packages', 'low_disk_space'):
            self.assertIsNone(report[key])
        self.session.unlink()
        self.session.write_text('no issues')
        report = self.call('recover', 'report')['report']
        self.assertEqual(report['session_log'], 'full')
        self.assertEqual(report['abnormal_exits'], 0)
        self.assertFalse(report['crash_loop'])
        self.rpc.assert_not_called()

    @patch('console_local.subprocess.run')
    def test_offline_diagnostics(self, run):
        run.return_value = CompletedProcess([], 0, stdout='lumenstep-shell\t1.0\tinstalled\n'
            'lumenstep-editor\t1.0\tunpacked\nlumenstep-music\t0.8\tconfig-files\n')
        checks = self.call('doctor')['checks']
        self.assertTrue(checks['session']['unavailable'])
        self.assertFalse(checks['session']['wayland_socket'])
        self.assertIn('free_bytes', checks['storage'])
        self.assertEqual(checks['packages']['incomplete'], ['lumenstep-editor'])
        self.assertEqual(self.call('packages', 'SHELL')['packages'][0]['name'], 'lumenstep-shell')
        self.rpc.assert_called_once_with(['status'])
        run.side_effect = TimeoutExpired('dpkg-query', 5)
        self.assertTrue(self.call('doctor', 'packages')['checks']['packages']['unavailable'])

    @patch('console_local.Path.is_file', return_value=True)
    def test_account_socket_only_from_personal_session(self, is_file):
        def account_socket():
            return self.call('doctor', 'accounts')['checks']['accounts']['account_socket']
        self.assertIsNone(account_socket())
        self.rpc.side_effect = None
        self.rpc.return_value = dict(installed=False, personal=False, account_socket=False)
        self.assertIsNone(account_socket())
        self.rpc.return_value = dict(installed=True, personal=True, account_socket=True)
        self.assertTrue(account_socket())
        self.rpc.assert_called_with(['status'])

    def test_audio_and_network(self):
        self.rpc.side_effect = None
        self.rpc.return_value = dict(lines=['Sample'], outputs=[dict(selected=True, mute=True)])
        self.assertIn('lumen audio unmute', self.call('doctor', 'audio')['lines'][-1])
        self.rpc.return_value = dict(lines=['Offline'], manager=False)
        self.assertIn('NetworkManager', self.call('doctor', 'network')['lines'][-1])

    def test_power(self):
        self.rpc.side_effect = None
        data = self.rpc.return_value = dict(
            lines=['Sample'], available=True, hasBattery=True, discharging=True, profile='performance',
            profileEditable=True, stayAwakeMode='unlocked', autoAwakeReasons=['Assistant'])
        text = ' '.join(self.call('doctor', 'power')['lines'])
        for part in ('Keep Unlocked', 'lumen power awake off', 'Assistant', 'lumen power profile balanced'):
            self.assertIn(part, text)
        data.update(discharging=False, stayAwakeMode='off', autoAwakeReasons=[], acOnline=True, capacity=80, chargeLimit=80)
        self.assertIn('Limited to 80%', self.call('doctor', 'power')['lines'][-1])
        data.update(available=False)
        self.assertEqual(self.call('doctor', 'power')['lines'], ['Sample'])

    @patch('console_local.subprocess.run')
    def test_dev_review_only(self, run):
        root = Path(os.environ['LUMEN_SOURCE'])
        self.assertIsNone(self.call('dev')['checkout'])
        with self.assertRaises(ValueError):
            self.call('dev', 'build')
        for path in ('desktop/shell.py', 'login/local_install.py'):
            (root / path).parent.mkdir(parents=True)
            (root / path).touch()
        script = root / 'lumen'
        script.write_text('#!/bin/sh\nexit 1\n')
        script.chmod(0o700)
        self.assertNotIn('exec', self.call('dev', 'list'))
        self.assertEqual(self.call('dev', 'local-install')['exec'], [str(script), 'local-install'])
        self.assertEqual(self.call('dev', 'upgrade-local')['exec'], [str(script), 'local-install', '--apply'])
        for bad in (['shell'], ['clean'], ['build; echo unsafe'], ['local-install', '--apply']):
            with self.assertRaises(ValueError):
                self.call('dev', *bad)
        script.rename(root / 'original')
        script.symlink_to(root / 'original')
        with self.assertRaises(ValueError):
            self.call('dev', 'build')
        run.assert_not_called()
        self.rpc.assert_not_called()

    def test_bad_syntax(self):
        for args in (['doctor', 'bogus'], ['recover', 'delete'], ['recover', 'report', 'path'], ['logs', '--lines', '-10'],
                     ['logs', '--find'], ['logs', '--lines', '201'], ['packages', 'a', 'b']):
            with self.assertRaises(ValueError):
                self.call(*args)
