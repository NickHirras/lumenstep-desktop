# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise developers' read-only Git queries and explicitly reviewed, disposable jobs."""
import curses
import os
from pathlib import Path
import subprocess
import tempfile
import time
import unittest
from unittest.mock import Mock, patch
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import console_cli as cli
from console_project import Project


class ProjectTests(unittest.TestCase):
    def setUp(self):
        self.home = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.root = self.home/'Studio archive'
        self.enterContext(patch.dict(os.environ, HOME=str(self.home), PATH='/usr/bin:/bin',
                                     LUMEN_SOURCE=str(self.root), LANG='C.UTF-8', clear=True))
        self.view = Mock(project_root=None)
        for path in ('desktop/shell.py', 'login/local_install.py'):
            (self.root/path).parent.mkdir(parents=True)
            (self.root/path).touch()
        self.launcher = self.root/'lumen'
        self.script('echo "$1" >ran; echo "first line"; echo "test failed"; exit 2')

    def script(self, code):
        self.launcher.write_text('#!/bin/sh\n' + code + '\n')
        self.launcher.chmod(0o755)

    def panel(self, verb, *args):
        self.p = Project(self.view, verb, list(args))
        self.addCleanup(self.p.close)
        return self.p

    def draw(self, h=30, w=80):
        out = []
        self.p.draw(self.view, lambda y, x, text, style: out.append(text), h, w)
        return '\n'.join(out)

    def key(self, key):
        return self.p.key(self.view, key)

    def wait_job(self):
        end = time.monotonic()+3
        while self.p.proc and time.monotonic() < end:
            self.p.refresh()
            time.sleep(.01)
        self.assertIsNone(self.p.proc)

    def test_project_selection_and_readonly_shell(self):
        with patch('subprocess.Popen') as spawn:
            self.panel('project', str(self.root))
            self.assertEqual(self.view.project_root, self.root)
            self.assertIn('Build', self.draw())
            self.key('b')
            self.assertIn('Review build', self.draw())
            self.key('\x1b')
            for args in (['build', 'packages'], ['test', 'kit-test']):
                plan = cli.execute(args)
                self.assertEqual(plan['exec'], [str(self.launcher), args[1]])
            self.assertRaises(ValueError, cli.execute, ['build', 'upgrade-local'])
            self.assertRaises(ValueError, cli.execute, ['test', 'packages'])
            self.assertRaises(ValueError, self.panel, 'project', 'x', 'y')
            self.assertEqual(self.view.project_root, self.root)
            spawn.assert_not_called()

    def test_change_and_compact_review(self):
        panel = self.panel('test')
        self.draw(12, 24)
        self.key('y')
        self.assertIsNone(panel.proc)
        self.key(curses.KEY_END)
        self.draw(12, 24)
        self.assertTrue(panel.ready)
        self.launcher.unlink()
        self.script('touch ran')
        self.key('y')
        self.assertIn('changed', panel.note)
        self.assertFalse((self.root/'ran').exists())
        self.launcher.unlink()
        self.launcher.symlink_to('/bin/false')
        self.assertRaises(ValueError, self.panel, 'build')

    def test_failed_job_and_reviewed_arguments(self):
        panel = self.panel('test', 'kit-test')
        self.draw()
        self.key('y')
        self.assertIsNotNone(panel.next_tick)
        self.wait_job()
        self.assertIn('exit 2', self.draw())
        self.assertIn('test failed', self.draw())
        event, = self.view.activity
        self.assertEqual((event.status, event.draft), ('Failed', '/test kit-test'))
        self.assertNotIn('test failed', repr(event))
        self.assertNotIn(self.root.name, repr(event))
        self.assertEqual((self.root/'ran').read_text(), 'kit-test\n')
        self.key('n')
        self.assertEqual(panel.scroll, 1)

    def test_live_output_and_cancellation(self):
        self.script('echo "starting"; exec /bin/sleep 60')
        panel = self.panel('build')
        self.draw()
        self.key('y')
        proc = panel.proc
        end = time.monotonic()+3
        while not panel.lines and time.monotonic() < end:
            panel.refresh()
            time.sleep(.01)
        self.assertIn('starting', self.draw())
        self.key('\x1b')
        self.assertIsNotNone(proc.poll())
        self.assertIsNone(panel.next_tick)
        self.assertIn('Stopped', self.draw())
        self.assertEqual(self.key('\x1b'), 'back')
        event, = self.view.activity
        self.assertEqual(event.status, 'Stopped')

    def git(self, *args):
        subprocess.run(['/usr/bin/git', *args], cwd=self.root, check=True, capture_output=True)

    def checkout(self):
        if not Path('/usr/bin/git').exists():
            self.skipTest('Optional Git client unavailable')
        self.git('init', '-b', 'main')
        self.file = self.root/'-odd name*.py'
        self.file.write_text('previous\n')
        (self.root/'.env').write_text('hidden\n')
        self.git('add', '.')
        self.git('-c', 'user.name=Test', '-c', 'user.email=test@example.test', 'commit', '-m', 'first')
        self.file.write_text('current\n')

    def test_project_menu_and_direct_task(self):
        self.panel('project')
        self.draw()
        self.key(curses.KEY_DOWN)
        self.key('\n')
        self.assertIn('Review test', self.draw())
        self.assertFalse((self.root/'ran').exists())
        self.assertEqual(self.key('\x1b'), 'back')
        self.script('printf success')
        self.panel('test')
        self.draw()
        self.key('y')
        self.wait_job()
        self.assertIn('success', self.draw())
        self.assertIn('Completed', self.draw())

    def test_git_status_branches_diff(self):
        self.checkout()
        self.git('branch', 'topic')
        (self.root/'-odd name2.py').write_text('untracked\n')
        self.assertEqual(cli.execute(['git'])['branch'], 'main')
        panel = self.panel('git')
        self.assertIn(self.file.name, self.draw())
        self.key('b')
        self.assertIn('topic', self.draw())
        self.key('\x1b')
        self.key('\n')
        self.assertIn('current', self.draw())
        self.assertNotIn('untracked', self.draw())
        self.assertRaises(ValueError, cli.execute, ['git', 'diff', '../escape'])
        self.assertRaises(ValueError, cli.execute, ['git', 'diff', '-odd name2.py'])
        self.assertRaises(ValueError, cli.execute, ['git', 'push'])
        self.assertEqual(panel.mode, 'diff')

    def test_git_filters_and_external_commands(self):
        self.checkout()
        self.git('config', 'core.fsmonitor', './hook')
        self.git('config', 'diff.external', './hook')
        (self.root/'hook').write_text('#!/bin/sh\ntouch bad\n')
        (self.root/'hook').chmod(0o755)
        self.assertIn('+current', cli.execute(['review', self.file.name])['lines'])
        self.git('config', 'filter.demo.clean', './hook')
        (self.root/'.gitattributes').write_text('*.py filter=demo\n')
        self.assertRaisesRegex(ValueError, 'filters', cli.execute, ['git'])
        self.assertFalse((self.root/'bad').exists())

    def test_ci_opt_in_and_changed_destination(self):
        self.checkout()
        self.git('remote', 'add', 'origin', 'git@github.com:team/studio.git')
        self.assertEqual(cli.execute(['release'])['changes'], 1)
        panel = self.panel('release')
        self.key('c')
        self.assertIn('github.com/team/studio', self.draw())
        self.assertEqual(panel.command[4], 'github.com/team/studio')
        self.git('remote', 'set-url', 'origin', 'https://github.com/team/other.git')
        self.key('y')
        self.assertIsNone(panel.proc)
        self.assertIn('changed', panel.note)
        self.git('remote', 'set-url', 'origin', 'https://example.test/team/other.git')
        self.key('\x1b')
        self.key('c')
        self.assertIn('github.com origin', panel.note)

    def test_ci_success_uses_explicit_commit(self):
        self.checkout()
        self.git('remote', 'add', 'origin', 'https://github.com/team/test.git')
        self.panel('release')
        self.key('c')
        expected = self.p.command
        self.assertIn('github.com/team/test', self.draw())
        self.assertEqual(expected[6], cli.execute(['release'])['head'])
        popen = subprocess.Popen
        seen = []

        def local(argv, **options):
            if argv[0] == '/usr/bin/gh':
                seen.append(argv)
                return popen(['/bin/echo', 'Build  success'], **options)
            return popen(argv, **options)

        with patch('subprocess.Popen', local), patch.object(Path, 'is_file', return_value=True):
            self.key('y')
            self.wait_job()
        self.assertEqual(seen, [expected])
        self.assertIn('Build  success', self.draw())

    def test_review_draft_validation(self):
        self.checkout()
        for key, kind in [('r', 'chat'), ('m', 'team')]:
            self.panel('review', self.file.name)
            self.key(key)
            self.assertIn('> +current', self.draw())
            target, text = self.key('y')
            self.assertEqual(target, kind)
            self.assertIn('> +current', text)
        self.file.write_text('stale\n')
        self.assertIsNone(self.key('y'))
        self.assertIn('changed', self.p.note)
        (self.root/'.env').write_text('private\n')
        self.panel('review', '.env')
        self.key('m')
        self.assertEqual(self.p.mode, 'diff')
        self.assertIn('visible text', self.p.note)
        self.file.write_text('a'*5000)
        self.panel('review', self.file.name)
        self.key('r')
        self.assertIn('limit', self.p.note)
