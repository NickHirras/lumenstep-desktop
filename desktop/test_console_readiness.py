# SPDX-License-Identifier: GPL-2.0-or-later
"""Offline release dashboard. Use synthetic debs, installed records, jobs and GitHub replies."""
import curses
import os
from pathlib import Path
import subprocess
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate()

import console_readiness as release
from console_delivery import ci, debs
from console_queue import Job, Target
from console_rich import width

HEAD = 'a' * 40


class ReadinessTests(unittest.TestCase):
    def setUp(self):
        home = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.root = home / 'Source folder'
        self.folder = self.root / 'build/packages'
        self.folder.mkdir(parents=True)
        self.enterContext(patch.dict(os.environ, HOME=str(home), LUMEN_SOURCE=str(self.root),
                                     PATH='/usr/bin:/bin', clear=True))
        for name in ('desktop/shell.py', 'login/local_install.py', 'lumen'):
            path = self.root / name
            path.parent.mkdir(exist_ok=True)
            path.write_text('raise AssertionError("Do not run checkout code")')
        (self.root / 'lumen').chmod(0o755)
        self.version = self.root / 'login/version'
        self.version.write_text('1.10-1\n')
        self.view = SimpleNamespace(project_root=None, palette=Mock(), screen=Mock())
        self.status = self.enterContext(patch.object(release.console_project, '_status',
                                                    return_value=dict(branch='main', files=[])))
        self.head = self.enterContext(patch.object(release.console_project, '_head', return_value=HEAD))
        self.enterContext(patch.object(release.console_project, '_check'))
        self.origin = self.enterContext(patch.object(release.console_project, '_git', return_value=ci.WEB + '.git'))
        self.enterContext(patch.object(ci, 'HTTPSConnection', side_effect=AssertionError('Network')))
        self.read_records = release.packages._installed
        self.installed = self.enterContext(patch.object(release.packages, '_installed', return_value={
            'lumenstep-shell': ('1.9-1', 'lumenstep-runtime (= 1.9-1), oldlib, python3'),
            'lumenstep-runtime': ('1.11-1', '')}))

    def package(self, name, version='1.10-1', arch='amd64', deps=''):
        folder = self.root / 'fake/DEBIAN'
        folder.mkdir(parents=True, exist_ok=True)
        folder.chmod(0o755)
        fields = [f'Package: lumenstep-{name}', f'Version: {version}', f'Architecture: {arch}',
                  'Description: Test', 'Maintainer: Example <x@example.org>']
        if deps:
            fields.append('Depends: ' + deps)
        (folder / 'control').write_text('\n'.join(fields) + '\n')
        path = self.folder / f'lumenstep-{name}_{version}_{arch}.deb'
        subprocess.run(['/usr/bin/dpkg-deb', '-Znone', '--root-owner-group', '--build', folder.parent, path],
                       stdout=subprocess.DEVNULL, check=True)
        return path

    def panel(self):
        self.p = release.Readiness(self.view, [])
        self.addCleanup(self.p.close)
        self.assertIsNone(self.p.collection())

    def key(self, key):
        return self.p.key(self.view, key)

    def draw(self, h=26, w=104):
        cells = []

        def put(y, x, line, style):
            self.assertTrue(0 <= y < h and 0 <= x and x + width(line) <= w, (x, y, line))
            cells.append(line)
        self.p.draw(self.view, put, h, w)
        return '\n'.join(cells)

    def test_empty_offline_and_no_checkout_execution(self):
        with patch('subprocess.Popen') as spawn:
            data = release.handle([])
            self.assertEqual(data['version'], '1.10-1')
            self.assertEqual(data['head'], HEAD)
            self.assertEqual(data['packages'], [])
            self.assertNotIn('exec', data)
            self.assertRaises(ValueError, release.handle, ['publish'])
            self.assertRaises(ValueError, release.Readiness, self.view, ['sign'])
            self.panel()
            self.assertIn('No builds', self.draw())
            self.assertIn('Not checked', self.draw())
            self.key('\x12')
            self.p.paste('packages')
            self.key('\n')
            self.assertIn('/dev queue packages', self.draw())
            self.key('\x1b')
            self.key(curses.KEY_RIGHT)
            self.key(curses.KEY_END)
            self.key(curses.KEY_UP)
            result, command = self.key('\n')
            self.assertEqual((result, command.line), ('run', '/dev queue packages'))
            spawn.assert_not_called()

    def test_dpkg_query_restricted_to_local_records(self):
        output = ('install ok installed\tlumenstep-shell\t1.0-1\tpython3, bash\n'
                  'deinstall ok config-files\tlumenstep-old\t1.2-2\t\n')
        with patch('subprocess.run', return_value=subprocess.CompletedProcess([], 0, output)) as run:
            self.assertEqual(self.read_records(), {'lumenstep-shell': ('1.0-1', 'python3, bash')})
            self.assertEqual(run.call_args.args[0][0], '/usr/bin/dpkg-query')
            self.assertEqual(run.call_args.args[0][-1], 'lumenstep-*')
            self.assertEqual(run.call_args.kwargs['cwd'], '/')
            self.assertEqual(run.call_args.kwargs['env']['PATH'], '/usr/bin:/bin')

    def test_versions_debian_order_dependencies_and_missing_builds(self):
        self.package('shell', deps='lumenstep-runtime (= 1.10-1), newlib, python3, lumenstep-theme')
        self.package('runtime')
        self.package('desktop', arch='all', deps='lumenstep-shell (>= 1.9-1)')
        data = release.handle([])
        desktop, runtime, shell = data['packages']
        self.assertEqual([row['state'] for row in (desktop, runtime, shell)], ['New', 'Downgrade', 'Upgrade'])
        self.assertEqual(desktop['problems'], [])
        self.assertEqual(shell['problems'], ['Missing build · lumenstep-theme'])
        self.assertIn('oldlib', shell['removed'])
        self.assertIn('newlib', shell['added'])
        self.assertEqual(shell['unchanged'], ['python3'])
        self.assertIn('Version matches', data['checks']['packages']['status'])
        self.assertEqual('Review · 1', data['checks']['dependencies']['status'])
        self.package('theme', '1.10-1+local.demo', arch='arm64')
        report = release.handle([])
        self.assertIn('Mixed versions', report['checks']['packages']['status'])
        self.assertIn('Architecture mismatch', ' '.join(report['lines']))

    def test_inconsistent_pin_duplicate_or_replaced_files(self):
        self.package('shell', deps='lumenstep-runtime (= 1.9-1)')
        path = self.package('runtime')
        self.assertIn('found 1.10-1', ' '.join(release.handle([])['lines']))
        path.rename(self.folder / 'lumenstep-runtime_1.9-1_amd64.deb')
        self.assertIn('Cannot verify', ' '.join(release.handle([])['lines']))
        self.package('runtime')
        self.assertIn('Multiple builds', ' '.join(release.handle([])['lines']))
        (self.folder / 'lumenstep-runtime_1.9-1_amd64.deb').unlink()
        original = debs.control

        def replace(*args, **kwargs):
            deps = original(*args, **kwargs)
            if args[1]['name'] == 'lumenstep-shell':
                path.write_bytes(b'changed')
            return deps
        with patch.object(debs, 'control', side_effect=replace):
            self.assertIn(debs.CHANGED, release.handle([])['lines'])

    def test_local_build_and_unchanged_dependency(self):
        self.package('runtime', '1.10-1+local.demo', deps='python3 | python3-minimal')
        self.installed.return_value = {'lumenstep-runtime': ('1.10-1+local.demo', 'python3 | python3-minimal')}
        self.panel()
        self.assertIn('Local suffix', self.draw())
        self.p.paste('dependencies')
        self.key('\n')
        self.assertIn('+0 −0', self.draw())
        self.key('\n')
        self.assertIn('Unchanged dependencies', self.draw())
        self.assertIn('Same', self.draw())

    def test_symlink_conflicts_and_partial_recovery(self):
        self.version.unlink()
        self.version.symlink_to('../lumen')
        (self.folder / 'lumenstep-runtime_1.0-1_all.deb').symlink_to(self.root / 'lumen')
        self.status.return_value['files'] = [dict(state='UU')]
        with patch('subprocess.Popen') as spawn:
            self.panel()
            self.assertIn('Conflicts', self.draw())
            self.assertIn('Check stopped', self.draw())
            self.assertIsNone(self.p.data['version'])
            spawn.assert_not_called()
        self.version.unlink()
        self.version.write_text('1.10-1\n')
        self.key('\x12')
        self.assertEqual(self.p.data['version'], '1.10-1')

    def test_queue_scope_latest_and_menu(self):
        self.panel()
        runner = self.p.runner
        runner.finished = [Job(3, Target('test', self.root, ()), 'Completed'),
                           Job(2, Target('test', self.root, ()), 'Failed'),
                           Job(1, Target('packages', self.root.parent, ()), 'Failed')]
        self.p.paste('builds')
        self.assertIn('1 completed', self.draw())
        self.assertNotIn('Failed', self.draw())
        runner.pending = [Job(4, Target('test', self.root, ()), 'Running')]
        self.assertIn('1 running', self.draw())
        self.key(curses.KEY_RIGHT)
        self.key(curses.KEY_DOWN)
        self.assertEqual(self.key('\n')[1].line, '/dev queue')

    def test_compact_pointer_filter_and_refresh(self):
        self.package('shell', deps='libabc, python3')
        self.panel()
        self.draw(12, 24)
        with patch('curses.getmouse', return_value=(0, 3, 7, 0, curses.BUTTON1_DOUBLE_CLICKED)):
            self.key(curses.KEY_MOUSE)
        self.assertEqual(self.p.parent.selected, 'packages')
        self.p.paste('libabc')
        self.assertIn('shell', self.draw(12, 24))
        self.key('\n')
        self.assertIn('libabc', self.draw())
        self.key(curses.KEY_END)
        self.draw(7, 24)
        self.key('\x1b')
        self.key('\x1b')
        self.assertFalse(self.p.browser.query)
        self.key('\x12')
        self.assertIsNone(self.p.parent)
        self.assertEqual(self.p.browser.selected, 'packages')

    def test_ci_review_paste_and_target_change(self):
        self.panel()
        with patch('subprocess.Popen') as spawn:
            self.key(curses.KEY_END)
            self.key('\n')
            self.assertIn('api.github.com', self.draw())
            self.p.paste('y\n')
            self.assertFalse(self.p.running)
            self.head.return_value = 'b' * 40
            self.key('y')
            self.assertIn('changed', self.draw())
            self.key('\x1b')
            self.key('\n')
            self.assertIn('HEAD changed', self.draw())
            spawn.assert_not_called()

    def test_main_ci_result_kept_until_local_refresh(self):
        run = dict(name='Debian packages', id=1, head_sha=HEAD, head_branch='main', event='push',
                   updated_at='2026-12-24T12:34:56Z', path='.github/workflows/packages.yml', conclusion='failure')
        with patch.object(ci, '_get', return_value={'workflow_runs': [dict(run, event='pull_request',
                                                                            conclusion='success'), run]}):
            lines = ci._actions(HEAD)
        self.panel()
        self.key(curses.KEY_END)
        self.key('\n')
        self.draw()
        proc = Mock()
        proc.stdout.read.side_effect = [('Recent Actions\n' + '\n'.join(lines)).encode(), b'']
        proc.poll.return_value = proc.returncode = 0
        with patch('subprocess.Popen', return_value=proc) as spawn, patch('os.set_blocking'):
            self.key('y')
            self.assertTrue(self.p.running)
            self.assertIsNotNone(self.p.next_tick)
            self.p.refresh()
            self.p.refresh()
            self.assertFalse(self.p.running)
            self.key('\x1b')
            self.assertEqual(self.p.checks['ci']['status'], 'failure')
            self.key('\n')
            self.assertIn('Main packages at HEAD · failure', self.draw())
            self.key('\x1b')
            self.key('\x12')
            self.assertEqual(self.p.checks['ci']['status'], 'Not checked')
            spawn.assert_called_once()
