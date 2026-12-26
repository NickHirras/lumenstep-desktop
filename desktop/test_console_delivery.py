# SPDX-License-Identifier: GPL-2.0-or-later
"""Disposable package and GitHub fixtures. No APT, host package database or network."""
import curses
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate()

import console_delivery as delivery
from console_delivery import ci, debs
from console_rich import width

HEAD = 'a' * 40
VERSION = '1.0-1+local.20261224.214500'


class DeliveryTests(unittest.TestCase):
    def setUp(self):
        self.home = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.root = self.home / 'Local work'
        self.folder = self.root / 'build/packages'
        self.folder.mkdir(parents=True)
        self.enterContext(patch.dict(os.environ, HOME=str(self.home), LUMEN_SOURCE=str(self.root),
                                     PATH='/usr/bin:/bin', GH_TOKEN='secret', clear=True))
        for name in ('desktop/shell.py', 'login/local_install.py', 'lumen'):
            file = self.root / name
            file.parent.mkdir(exist_ok=True)
            file.write_text('raise AssertionError("Never execute a project fixture")')
        (self.root / 'lumen').chmod(0o755)
        self.view = Mock(project_root=None)
        self.installed = {'lumenstep-shell': '1.0-1', 'lumenstep-archive': '1.0-1', 'lumenstep-browser': '1.0-1'}
        # The real installer's selection logic sees only these disposable records.
        self.enterContext(patch.object(debs.installer, 'query_installed_packages', return_value=self.installed))
        self.enterContext(patch.object(debs.installer, 'compare_versions', side_effect=lambda a, op, b: a < b))
        self.enterContext(patch.object(debs.installer, 'read_deb_lumen_depends',
                                       side_effect=lambda p: ['lumenstep-runtime'] if 'shell_' in p.name else []))
        self.enterContext(patch('subprocess.check_output', return_value='amd64\n'))
        self.read = self.enterContext(patch('subprocess.run', side_effect=self.metadata))
        self.enterContext(patch.object(delivery.console_project, '_check'))
        self.origin = self.enterContext(patch.object(delivery.console_project, '_git', return_value=ci.WEB + '.git\n'))
        self.head = self.enterContext(patch.object(delivery.console_project, '_head', return_value=HEAD))

    def metadata(self, argv, **kwargs):
        self.assertEqual(argv[:2], ['/usr/bin/dpkg-deb', '-f'])
        self.assertEqual(argv[3:], ['Package', 'Version', 'Architecture'])
        self.assertEqual(Path(argv[2]).parent, self.folder)
        return subprocess.CompletedProcess(argv, 0, Path(argv[2]).read_text())

    def package(self, name, version=VERSION, arch='amd64'):
        file = self.folder / f'lumenstep-{name}_{version}_{arch}.deb'
        file.write_text(f'Package: lumenstep-{name}\nVersion: {version}\nArchitecture: {arch}\n')
        return file

    def builds(self):
        self.package('shell')
        self.package('runtime')
        self.package('developer', arch='all')

    def panel(self, *args):
        self.p = delivery.Delivery(self.view, list(args))
        self.addCleanup(self.p.close)
        return self.p

    def key(self, key):
        return self.p.key(self.view, key)

    def draw(self, h=40, w=92):
        result = []

        def put(y, x, line, style):
            self.assertTrue(0 <= y < h and 0 <= x < w and width(line)+x <= w, (y, x, line))
            result.append(line)

        self.p.draw(self.view, put, h, w)
        return '\n'.join(result)

    def test_empty_and_inventory(self):
        self.panel('packages')
        self.assertIn('No local builds', self.draw(12, 24))
        self.key('\n')
        self.assertIn('local-packages', self.draw())
        self.key('\x1b')
        self.builds()
        self.key('\x12')
        self.assertIn('Review upgrade', self.draw())
        result = delivery.handle(['packages'])
        self.assertEqual([row['name'] for row in result['packages']],
                         ['lumenstep-developer', 'lumenstep-runtime', 'lumenstep-shell'])
        self.assertNotIn('exec', result)
        self.read.assert_not_called()
        self.p.paste('shell')
        self.key(curses.KEY_RIGHT)
        self.assertIn('Inspect', self.draw(12, 24))
        self.key('\n')
        self.assertIn(VERSION, self.draw())
        self.key('\x1b')
        self.key('\x1b')
        self.assertEqual(self.p.browser.query, '')
        self.view.external.assert_not_called()

    def test_pointer_and_stale_selection(self):
        self.builds()
        self.panel('packages')
        self.draw(12, 24)
        with patch('curses.getmouse', return_value=(0, 4, 7, 0, curses.BUTTON1_DOUBLE_CLICKED)):
            self.key(curses.KEY_MOUSE)
        self.assertIn('lumenstep-shell', self.draw())
        self.key('\x1b')
        self.package('shell').unlink()
        self.key('\x12')
        self.key('\n')
        self.assertIsNone(self.p.browser.selected)
        self.assertEqual(self.p.mode, 'packages')
        self.view.external.assert_not_called()

    def test_install_review_and_explicit_handoff(self):
        self.builds()
        data = delivery.handle(['packages', 'review'])
        self.assertEqual(data['selected'], ['lumenstep-runtime', 'lumenstep-shell'])
        self.assertEqual(data['skipped'], ['lumenstep-developer'])
        self.assertEqual(data['removed'], ['lumenstep-browser'])
        self.assertTrue(data['preview'])
        self.assertNotIn('exec', data)
        self.panel('packages')
        self.key('\n')
        self.draw(12, 24)
        self.key('y')
        self.key(curses.KEY_END)
        self.assertIn('y Start APT', self.draw(12, 24))
        self.p.paste('y\n')
        self.key('\n')
        self.view.external.assert_not_called()
        self.key('\x1b')
        self.key('\n')
        text = self.draw()
        for fragment in ['Remove lumenstep-browser', 'new → ' + VERSION, '1.0-1 → ' + VERSION,
                         './lumen local-install --apply', 'Log out', 'sudo apt']:
            self.assertIn(fragment, text)
        self.assertEqual(self.key('y'), 'back')
        self.view.external.assert_called_once_with([str(self.root / 'lumen'), 'local-install', '--apply'],
                                                   str(self.root), 'upgrade-local')

    def test_changed_approval_cannot_run(self):
        self.builds()
        path = next(self.folder.glob('*shell*'))
        for changed in (path, self.root / 'login/local_install.py', self.root / 'lumen', None):
            with self.subTest(changed=changed):
                self.panel('packages', 'review')
                self.assertIn('y Start APT', self.draw())
                if changed:
                    replacement = self.home / 'replacement'
                    replacement.write_bytes(changed.read_bytes())
                    replacement.chmod(changed.stat().st_mode)
                    replacement.replace(changed)
                else:
                    self.installed['lumenstep-shell'] = '2.0-1'
                self.key('y')
                self.assertIn('changed', self.draw())
                self.key('y')
                self.view.external.assert_not_called()

    def test_selected_project_and_commit_must_stay_current(self):
        self.builds()
        (self.root / '.git').mkdir()
        self.view.project_root = self.root
        os.environ['LUMEN_SOURCE'] = str(self.home / 'another checkout')
        self.panel('packages', 'review')
        self.assertIn('Checkout HEAD · ' + HEAD, self.draw())
        self.head.return_value = 'b'*40
        self.key('y')
        self.assertIn('changed', self.draw())
        self.view.external.assert_not_called()

    def test_invalid_metadata_links_mixed_versions_and_architecture(self):
        self.builds()
        file = next(self.folder.glob('*shell*'))
        file.write_text('Package: lumenstep-other')
        self.panel('packages', 'review')
        self.assertIn('metadata', self.draw())
        self.package('shell')
        duplicate = self.package('shell', '1.1')
        self.assertRaisesRegex(ValueError, 'Multiple', delivery.handle, ['packages', 'review'])
        file.unlink()
        self.assertRaisesRegex(ValueError, 'mixes', delivery.handle, ['packages', 'review'])
        duplicate.unlink()
        self.package('shell', arch='arm64')
        self.assertRaisesRegex(ValueError, 'match this system', delivery.handle, ['packages', 'review'])
        file.symlink_to(self.root / 'lumen')
        self.assertRaisesRegex(ValueError, 'regular files', delivery.handle, ['packages'])
        self.view.external.assert_not_called()

    def test_ci_preview_restricted_to_lumenstep_and_rechecked(self):
        with patch('subprocess.Popen') as spawn:
            self.assertEqual(delivery.handle(['ci'])['repository'], ci.REPOSITORY)
            self.panel('ci')
            self.assertIn(ci.HOST, self.draw())
            self.p.paste('y')
            self.key('\n')
            self.head.return_value = 'b'*40
            self.key('y')
            self.assertIn('changed', self.draw())
            self.origin.return_value = 'git@github.com:' + ci.REPOSITORY + '.git'
            self.panel('ci')
            self.draw()
            self.origin.return_value = 'https://github.com/team/demo.git'
            self.key('y')
            self.assertIn('GitHub origin', self.draw())
            for url in ('https://secret@github.com/' + ci.REPOSITORY, ci.WEB + '.evil', 'http://localhost'):
                self.origin.return_value = url
                self.assertRaises(ValueError, delivery.handle, ['ci'])
            spawn.assert_not_called()

    def start_fixture(self, command):
        self.panel('ci')
        self.draw()
        popen = subprocess.Popen

        def local(argv, **options):
            self.assertEqual(argv, ['/usr/bin/python3', '-IB', ci.__file__, HEAD])
            self.assertEqual(options['env'], {'LC_ALL': 'C.UTF-8', 'PATH': '/usr/bin:/bin'})
            self.assertEqual(options['cwd'], '/')
            return popen(command, **options)

        with patch('subprocess.Popen', local):
            self.key('y')
        self.assertTrue(self.p.running)
        return self.p.proc

    def test_ci_completed_timeout_cancel_and_close(self):
        self.start_fixture(['/bin/echo', 'Actions success'])
        end = time.monotonic()+3
        while self.p.running and time.monotonic() < end:
            self.p.refresh()
            time.sleep(.01)
        self.assertIn('Actions success', self.draw())
        self.assertIsNone(self.p.next_tick)
        self.key('r')
        self.assertEqual(self.p.mode, 'ci')
        for action in ('timeout', 'cancel', 'close'):
            proc = self.start_fixture(['/bin/sleep', '10'])
            if action == 'timeout':
                self.p.deadline = 0
                self.p.refresh()
                self.assertIn('timed out', self.draw())
            elif action == 'cancel':
                self.key('\x1b')
                self.assertIn('canceled', self.draw())
            else:
                self.p.close()
            self.assertIsNotNone(proc.poll())
            self.assertIsNone(self.p.next_tick)

    def test_no_agent_dispatch(self):
        self.builds()
        os.environ['LUMEN_MCP_SESSION_TOKEN'] = 'test'
        with patch('subprocess.Popen') as spawn:
            for args in (['packages', 'review'], ['ci']):
                self.panel(*args)
                self.draw()
                self.key('y')
                self.assertIn('unavailable', self.draw())
            spawn.assert_not_called()
            self.view.external.assert_not_called()


class PublicStatus(unittest.TestCase):
    def check(self, *results):
        output = io.StringIO()
        with patch('sys.stdout', output), patch.object(ci, '_get', side_effect=results):
            ci.check(HEAD)
        return output.getvalue()

    def test_fixed_anonymous_requests_and_release_assets(self):
        date = '2026-12-24T12:34:56Z'
        run = dict(name='Ubuntu packages', id=12, head_sha=HEAD, head_branch='main', updated_at=date,
                   status='completed', conclusion='success', html_url='https://secret.invalid')
        files = ('lumenstep-resolute-26.04.0-1-amd64.tar.gz', 'lumenstep-resolute-26.04.0-1-arm64.tar.gz',
                 'lumenstep-apt.tar.gz', 'SHA256SUMS')
        release = dict(tag_name='v26.04.0-1', published_at=date, assets=[dict(name=f, state='uploaded') for f in files])
        output = io.StringIO()
        with patch.object(ci, 'HTTPSConnection') as connect, patch('sys.stdout', output):
            response = connect.return_value.getresponse.return_value
            response.status = 200
            response.read.side_effect = [json.dumps(item).encode() for item in (dict(workflow_runs=[run]), release)]
            ci.check(HEAD)
            calls = connect.return_value.request.call_args_list
            self.assertEqual([call.args for call in calls],
                             [('GET', '/repos/' + ci.REPOSITORY + '/' + suffix)
                              for suffix in ('actions/runs?per_page=10', 'releases/latest')])
            for call in calls:
                self.assertEqual(set(call.kwargs['headers']), {'User-Agent', 'Accept'})
            self.assertEqual(connect.call_args.args, ('api.github.com',))
        for part in ('1 at local HEAD', 'success · Ubuntu packages', ci.WEB + '/actions/runs/12',
                     'amd64, arm64, APT and checksums uploaded', 'v26.04.0-1'):
            self.assertIn(part, output.getvalue())
        self.assertNotIn('secret', output.getvalue())
        release['assets'].pop()
        self.assertIn('Missing uploads · checksums', self.check({'workflow_runs': []}, release))

    def test_offline_rate_limit_and_malformed_responses(self):
        self.assertIn('Cannot reach', self.check(OSError('private')))
        self.assertIn('limited', self.check(PermissionError('private')))
        output = self.check({'workflow_runs': [{'name': '\x1bsecret'}]}, {'tag_name': 'secret'})
        self.assertNotIn('secret', output)
        self.assertEqual(output.count('Unexpected GitHub response'), 2)
        with patch.object(ci, 'HTTPSConnection') as connect:
            response = connect.return_value.getresponse.return_value
            response.status = 302
            self.assertRaises(ci.HTTPException, ci._get, 'releases/latest')
            response.read.assert_not_called()
            response.status = 200
            response.read.return_value = b'x' * (ci.LIMIT+1)
            self.assertRaises(ValueError, ci._get, 'releases/latest')
