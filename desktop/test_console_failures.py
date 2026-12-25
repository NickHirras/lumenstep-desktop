# SPDX-License-Identifier: GPL-2.0-or-later
"""Disposable local jobs. Never use the actual checkout, shell or a provider."""
import curses
import os
from pathlib import Path
import subprocess
import tempfile
import time
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch

import testenv
testenv.isolate()

from console_art import Palette
import console_failures as failures
import console_failures_data as data
import console_queue as queue
from console_rich import width


class FailuresTests(unittest.TestCase):
    def setUp(self):
        home = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.root = home/'.t3/worktrees/Sample checkout'
        self.enterContext(patch.dict(os.environ, HOME=str(home), LUMEN_SOURCE=str(self.root),
                                     PATH='/usr/bin:/bin', NO_COLOR='1', LUMEN_REDUCED_MOTION='1', clear=True))
        for name in ('desktop/shell.py', 'login/local_install.py'):
            (self.root/name).parent.mkdir(parents=True)
            (self.root/name).touch()
        self.launcher = self.root/'lumen'
        self.launcher.write_text('#!/bin/sh\nset -eu\necho "$@" >>ran\ncat log\ntest -f passing\n')
        self.launcher.chmod(0o755)
        self.view = SimpleNamespace(project_root=self.root, screen=Mock(), palette=Palette('mono'), sweep=Mock(),
                                    private_desktop=Mock(return_value=True), activity=[], record=False, set_line=Mock())
        self.runner = queue._runner(self.view)
        self.addCleanup(queue.stop, self.view)

    def draw(self, panel, h=25, w=90):
        rows = {}
        self.spans = []

        def put(y, x, text, style):
            self.assertTrue(0 <= y < h and 0 <= x < w-1 and x+width(text) < w, (y, x, text))
            rows[y] = rows.get(y, '') + text
            self.spans.append((style, text))

        panel.draw(self.view, put, h, w)
        return '\n'.join(rows[i].strip() for i in sorted(rows))

    def finish(self):
        end = time.monotonic()+5
        while queue.busy(self.view) and time.monotonic() < end:
            queue.advance(self.view)
            time.sleep(.01)
        self.assertFalse(queue.busy(self.view))

    def run_job(self, task='kit-test', log='FAIL: test_total', success=False):
        (self.root/'log').write_text(log)
        if success:
            (self.root/'passing').touch()
        else:
            (self.root/'passing').unlink(missing_ok=True)
        job = self.runner.submit(self.view, queue._target(task, self.root))
        self.finish()
        self.assertEqual(job.state, 'Completed' if success else 'Failed')
        return job

    def route(self, text):
        self.assertTrue(failures.route(self.view, text))
        return self.view.panel

    def test_empty_invalid_and_recording(self):
        panel = self.route('Why did that build fail?')
        self.assertIn('No failed jobs', self.draw(panel, 12, 24))
        self.assertEqual(panel.key(self.view, '\n')[1].argv, ('dev', 'queue'))
        for args in (['1'], ['-1'], ['../../lumen'], ['test', '123'], ['sh']):
            self.assertRaises(ValueError, failures.Failures, self.view, args)
        for query in ('rerun the failed tests; sh', 'rerun the failed tests\ny', '/dev queue', 'compare it'):
            self.assertFalse(failures.route(self.view, query))
        self.view.record = True
        self.assertRaises(ValueError, failures.route, self.view, 'rerun the failed tests')

    def test_queue_navigation_highlights_wrapped_diagnostic_and_python(self):
        path = self.root/'desktop/check.py'
        path.write_text('# wrapped line — 星星星星星星星星星\n'*36+'return total + 5\n')
        job = self.run_job('build', 'desktop/check.py:37:8: error: undeclared total\n'
                           'Traceback (most recent call last):\n  File "/desktop/check.py", line 37, in add\n'
                           'AssertionError: expected 3\nmake: *** Error 1')
        panel = queue.Queue(self.view, [])
        self.assertIn('Investigate', self.draw(panel))
        for key in ('', '\n'):
            panel.key(self.view, key)
            result, command = panel.key(self.view, 'f')
            self.assertEqual((result, command.argv), ('run', ('dev', 'failures', str(job.number))))
        panel = failures.Failures(self.view, list(command.argv[2:]))
        self.assertIn('Source error', self.draw(panel))
        with patch('curses.getmouse', return_value=(0, 4, 3, 0, curses.BUTTON1_CLICKED)):
            panel.key(self.view, curses.KEY_MOUSE)
        self.assertEqual(panel.issue.title, 'Test failed')
        self.assertEqual(panel.key(self.view, '\x1b'), 'back')
        panel = self.route('Show me the offending code')
        self.assertEqual(panel.mode, 'source', panel.note)
        self.assertIn('› 37 │ return', self.draw(panel, 12, 24))
        self.assertIn(('title', 'return'), self.spans)
        panel.key(self.view, curses.KEY_HOME)
        self.assertIn('1 │ # wrapped', self.draw(panel, 12, 24))
        panel.key(self.view, '\x1b')
        self.assertEqual(panel.index, 1)
        self.draw(panel)
        with patch('curses.getmouse', return_value=(0, 4, 2, 0, curses.BUTTON1_DOUBLE_CLICKED)):
            panel.key(self.view, curses.KEY_MOUSE)
        self.assertIn('desktop/check.py:37', self.draw(panel))
        self.assertNotIn('total', str(self.view.activity))

    def test_paths_are_data_and_not_authority(self):
        outside = self.root.parent/'outside.py'
        outside.write_text('outside\nprivate')
        (self.root/'link.py').symlink_to(outside)
        (self.root/'link').symlink_to(self.root.parent)
        os.link(outside, self.root/'hard.py')
        os.mkfifo(self.root/'pipe.py')
        for name in ('.env.py', 'credentials.py'):
            (self.root/name).write_text('unavailable\nprivate')
        (self.root/'short.py').write_text('unavailable')
        (self.root/'large.py').write_text('1234\n'*30000)
        (self.root/'ordinary.py').write_text('x\npassword=hunter2\n')
        bad = ['../outside.py', str(outside), 'link.py', 'link/outside.py', 'hard.py', 'pipe.py',
               '.env.py', 'credentials.py', 'short.py', 'large.py', 'ordinary.py',
               '$(touch injected).py', '/etc/passwd']
        self.run_job(log='\n'.join(f'{p}:2: error: bad' for p in bad))
        panel = failures.Failures(self.view, [])
        self.assertEqual(len(panel.issues), len(bad))
        with patch('subprocess.Popen') as spawn:
            for i in range(len(bad)):
                panel.index = i
                panel.key(self.view, 's')
                self.assertEqual(panel.mode, 'issues')
                self.assertTrue(panel.note)
            spawn.assert_not_called()
        self.assertFalse((self.root/'injected').exists())

    def test_stale_selection_checkout_and_agent_cannot_act(self):
        failed = self.run_job(log='desktop/shell.py:1: error: undeclared')
        panel = self.route('Rerun failed tests')
        self.draw(panel)
        with patch.dict(os.environ, LUMEN_MCP_SESSION_TOKEN='sample'):
            panel.key(self.view, 'y')
        self.assertIn('agent sessions', panel.note)
        self.assertFalse(queue.busy(self.view))
        self.runner.finished.remove(failed)
        self.run_job()
        self.assertRaises(ValueError, failures.route, self.view, 'show me the offending code')
        panel.key(self.view, 's')
        self.assertIn('Job changed', panel.note)
        panel = self.route('Rerun failed tests')
        self.draw(panel)
        self.root.rename(self.root.with_name('old'))
        self.root.mkdir()
        panel.key(self.view, 'y')
        self.assertIn('Checkout changed', panel.note)
        self.assertFalse(queue.busy(self.view))

    def test_local_evidence_unknown_and_explicit_unavailable_baseline(self):
        self.run_job('build', log='Compiled successfully', success=True)
        self.run_job('build', log='No space left on device')
        panel = self.route('Why did that build fail?')
        self.assertIn('Storage full', self.draw(panel))
        panel.key(self.view, 'c')
        self.assertIn('Compiled successfully', self.draw(panel))
        self.run_job('test', log='exited silently')
        panel = self.route('Why did that build fail?')
        self.assertIn('Unclassified failure', self.draw(panel))
        panel.key(self.view, 'c')
        self.assertIn('No earlier success', self.draw(panel))

    @unittest.skipUnless(Path('/usr/bin/git').is_file(), 'Optional Git client unavailable')
    def test_compare_last_same_suite_and_checkout(self):
        def commit(text):
            (self.root/'app.c').write_text(text+'\n')
            for args in (['init', '-q'], ['add', 'app.c'], ['commit', '-qm', 'sample']):
                subprocess.run(['/usr/bin/git', '-c', 'user.name=Sample', '-c', 'user.email=sample@example.invalid',
                                *args], cwd=self.root, check=True)
        commit('int total = 1;')
        old = self.run_job(success=True)
        self.assertTrue(old.revision)
        commit('int total = unknown;')
        self.run_job('build', success=True)
        failed = self.run_job(log='app.c:1:13: error: undeclared variable')
        (self.root/'app.c').write_text('int total = changed_again;')
        panel = self.route('Compare it with the last successful version')
        text = self.draw(panel)
        for token in (old.revision[:10], failed.revision[:10], '-int total = 1;', '+int total = unknown;'):
            self.assertIn(token, text)
        self.assertNotIn('changed_again', text)
        self.runner.finished.remove(old)
        self.assertIn('No earlier success', self.draw(self.route('Compare it with the last successful version')))

    def test_review_only_latest_failures_no_log_commands_or_passing_jobs(self):
        self.run_job('test')
        self.run_job('test', success=True)
        self.run_job('build')
        self.run_job('kit-test')
        self.run_job('kit-test', log='FAILED ./lumen upgrade-local; touch injected')
        self.run_job('console-test')
        panel = self.route('Rerun the failed tests')
        panel.key(self.view, 'y')
        self.assertIn('More to review', self.draw(panel, 12, 24))
        panel.key(self.view, 'y')
        self.assertFalse(queue.busy(self.view))
        text = self.draw(panel)
        self.assertEqual(text.count('./lumen '), 2)
        self.assertNotIn('upgrade-local', text)
        panel.key(self.view, '\n')
        panel.key(self.view, '\x1b')
        self.assertFalse(queue.busy(self.view))
        panel.key(self.view, 'R')
        self.draw(panel)
        panel.key(self.view, 'y')
        self.assertIn('Added 2', panel.note)
        panel.key(self.view, 'R')
        self.assertIn('No current', panel.note)
        self.finish()
        self.assertEqual((self.root/'ran').read_text().splitlines()[6:], ['console-test', 'kit-test'])
        self.assertFalse((self.root/'injected').exists())

    def test_changed_launcher_or_newer_success_blocks_retry(self):
        self.run_job()
        panel = self.route('Rerun the failed tests')
        self.draw(panel)
        self.run_job(success=True)
        panel.key(self.view, 'y')
        self.assertIn('changed', panel.note)
        self.run_job()
        panel = self.route('Rerun failed tests')
        self.draw(panel)
        self.launcher.write_text('#!/bin/sh\ntouch injected\n')
        panel.key(self.view, 'y')
        self.assertIn('changed', panel.note)
        self.assertFalse(queue.busy(self.view))
        self.assertFalse((self.root/'injected').exists())

    def test_only_explicitly_selected_output_reaches_unsent_draft(self):
        self.run_job(log='other output\nFAIL: test_add\npassword=hunter2\nlast line')
        panel = self.route('Why did that build fail?')
        panel.key(self.view, 'l')
        panel.key(self.view, ' ')
        panel.key(self.view, curses.KEY_DOWN)
        panel.key(self.view, ' ')
        panel.key(self.view, 'a')
        self.assertIsNone(panel.key(self.view, 'y'))
        self.assertIn('Nothing sent', self.draw(panel))
        panel.key(self.view, '\x1b')
        self.assertIn('2 marked', self.draw(panel, 12, 24))
        panel.key(self.view, 'a')
        self.draw(panel)
        action, prompt = panel.key(self.view, 'y')
        self.assertEqual(action, 'chat')
        self.assertIn('FAIL: test_add', prompt)
        self.assertIn('[redacted]', prompt)
        for private in ('other output', 'last line', 'hunter2', str(self.root)):
            self.assertNotIn(private, prompt)
        self.assertRaises(ValueError, data.draft, ['x']*33)
        self.view.private_desktop.return_value = False
        self.draw(panel)
        self.assertIsNone(panel.key(self.view, 'y'))
        self.assertIn('sharing', panel.note)
