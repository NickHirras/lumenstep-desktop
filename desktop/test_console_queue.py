# SPDX-License-Identifier: GPL-2.0-or-later
"""Disposable launcher fixtures only. No desktop, repository builds or services."""
import curses
import os
from pathlib import Path
import tempfile
import time
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch

import testenv
testenv.isolate()

from console_art import Palette
import console_queue as queue
from console_rich import width


class QueueTests(unittest.TestCase):
    def setUp(self):
        home = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.root = home/'Studio project'
        self.enterContext(patch.dict(os.environ, HOME=str(home), LUMEN_SOURCE=str(self.root),
                                     PATH='/usr/bin:/bin', NO_COLOR='1', LUMEN_REDUCED_MOTION='1', clear=True))
        for path in ('desktop/shell.py', 'login/local_install.py'):
            (self.root/path).parent.mkdir(parents=True)
            (self.root/path).touch()
        self.launcher = self.root/'lumen'
        self.script('echo "$1" >>ran')
        ws = SimpleNamespace(views=lambda: self.panes)
        self.panes = [SimpleNamespace(project_root=None, workspace=ws, screen=Mock(), palette=Palette('mono'),
                                      sweep=SimpleNamespace(enabled=False), activity=[]) for _ in range(2)]
        self.view, self.other = self.panes
        self.addCleanup(queue.stop, self.other)

    def script(self, code):
        self.launcher.write_text('#!/bin/sh\nset -eu\n' + code + '\n')
        self.launcher.chmod(0o755)

    def draw(self, panel, h=25, w=80):
        lines = {}

        def put(y, x, text, style):
            self.assertTrue(0 <= y < h and 0 <= x < w-1 and x+width(text) < w, (y, x, text))
            if text.strip():
                lines.setdefault(y, []).append(text)

        panel.draw(self.view, put, h, w)
        return '\n'.join(' '.join(lines[i]) for i in sorted(lines))

    def approve(self, task, view=None):
        view = view or self.view
        panel = queue.Queue(view, [task])
        self.assertIn('./lumen '+task, self.draw(panel))
        panel.key(view, 'y')
        self.assertEqual(panel.mode, 'jobs', panel.note)
        return panel

    def wait(self, predicate):
        end = time.monotonic()+4
        while time.monotonic() < end:
            queue.advance(self.other)
            if predicate():
                return
            time.sleep(.01)
        self.fail(queue.summary(self.other))

    def test_indicator_uses_job_clock_and_stops_on_outcome(self):
        panel = queue.Queue(self.view, [])
        job = queue.Job(1, queue._target('build', self.root), state='Running', start=10)
        job.feed(b'50% complete\n')
        waiting = queue.Job(2, queue._target('test', self.root))
        panel.runner.pending.extend([job, waiting])
        self.addCleanup(panel.runner.pending.clear)
        panel.selected = job
        with patch('console_queue.time.monotonic', return_value=10.1) as now, \
                patch.object(self.view.palette, 'progress', wraps=self.view.palette.progress) as progress, \
                patch.object(self.view.palette, 'activity', wraps=self.view.palette.activity) as activity:
            compact = self.draw(panel, 12, 24)
            self.assertIn('Running', compact)
            self.assertIn('Queued', compact)
            activity.assert_not_called()
            progress.assert_not_called()
            now.return_value = 10.4
            self.assertIn('13 B', self.draw(panel))
            activity.assert_called_once()
            progress.assert_not_called()
            now.return_value = 16
            text = self.draw(panel)
            self.assertIn('┄', text)
            self.assertIn('0:06', text)
            self.assertEqual(progress.call_count, 1)
            self.assertIsNone(progress.call_args.args[4])
            self.assertFalse(progress.call_args.kwargs['moving'])
            panel.key(self.view, '\n')
            self.assertIn('┄', self.draw(panel))
            self.assertEqual(progress.call_count, 2)
            job.state, job.elapsed = 'Failed', 6
            panel.runner.pending.remove(job)
            panel.runner.finished.append(job)
            text = self.draw(panel)
            self.assertIn('Failed', text)
            self.assertIn('f Investigate', text)
            self.assertNotIn('x Stop', text)
            self.assertNotIn('┄', text)
            self.assertEqual(progress.call_count, 2)

    def test_only_explicit_review_of_known_tasks(self):
        with patch('subprocess.Popen') as spawn:
            for args in (['build', '--clean'], ['upgrade-local'], ['local-install'], ['desktop'],
                         ['sh'], ['test; touch bad'], ['../lumen']):
                self.assertRaises(ValueError, queue.Queue, self.view, args)
            panel = queue.Queue(self.view, [])
            self.assertIn('No jobs yet', self.draw(panel, 12, 24))
            panel.key(self.view, 'a')
            panel.key(self.view, curses.KEY_DOWN)
            self.draw(panel)
            with patch('curses.getmouse', return_value=(0, 4, 4, 0, curses.BUTTON1_DOUBLE_CLICKED)):
                panel.key(self.view, curses.KEY_MOUSE)
            self.assertEqual(panel.mode, 'review')
            panel.key(self.view, 'y')  # Not drawn yet
            self.assertIn('PgDn', self.draw(panel, 12, 24))
            panel.key(self.view, 'y')
            panel.key(self.view, curses.KEY_END)
            self.assertIn('y Queue', self.draw(panel, 12, 24))
            panel.key(self.view, '\n')
            panel.key(self.view, '\x1b')
            self.assertEqual(panel.mode, 'tasks')
            with patch.dict(os.environ, LUMEN_MCP_SESSION_TOKEN='sample'):
                self.assertRaises(ValueError, queue.Queue, self.view, ['test'])
            spawn.assert_not_called()
        self.assertEqual(queue.delay(self.view), -1)
        self.assertEqual(queue.summary(self.view), [])

    def test_changed_review_and_symlink(self):
        panel = queue.Queue(self.view, ['test'])
        self.draw(panel)
        self.launcher.unlink()
        self.script('touch ran')
        panel.key(self.view, 'y')
        self.assertIn('changed', panel.note)
        self.assertFalse((self.root/'ran').exists())
        self.launcher.unlink()
        self.launcher.symlink_to('/bin/true')
        self.assertRaises(ValueError, queue.Queue, self.view, ['build'])

    def test_sequential_across_tabs_and_safe_results(self):
        self.script('''test "$PWD" = "$LUMEN_SOURCE"
test "$#" = 1
echo "$1 start" >>ran
printf 'private log\\rready\\n' >&2
if [ "$1" = build ]; then
  while [ ! -e gate ]; do sleep .02; done
  echo "$1 end" >>ran
  exit 9
fi
printf 'last fragment' ''')
        self.view.project_root = self.root
        first = self.approve('build')
        second = self.approve('kit-test', self.other)
        self.wait(lambda: first.selected.lines)
        self.assertEqual(second.selected.state, 'Queued')
        self.assertIn('+1', queue.status(self.other))
        self.assertGreaterEqual(queue.delay(self.other), 1)
        self.assertIn('Running', self.draw(first))
        self.assertEqual((self.root/'ran').read_text(), 'build start\n')
        first.close()
        self.panes.remove(self.view)
        (self.root/'gate').touch()
        self.wait(lambda: not queue.busy(self.other))
        self.assertEqual((self.root/'ran').read_text(), 'build start\nbuild end\nkit-test start\n')
        self.assertEqual(queue.delay(self.other), -1)
        self.assertEqual(queue.status(self.other), '')
        self.assertEqual(first.selected.reason, 'Exit status 9')
        reopened = queue.Queue(self.other, [])
        self.assertIs(reopened.selected, second.selected)
        reopened.key(self.other, '\n')
        self.assertIn('last fragment', self.draw(reopened))
        self.assertEqual([e.status for e in self.other.activity], ['Completed', 'Failed'])
        for report in (repr(self.other.activity), str(queue.summary(self.other))):
            self.assertNotIn('private log', report)
            self.assertNotIn(str(self.root), report)

    def test_job_rechecked_at_dispatch(self):
        self.script('echo ready; exec sleep 60')
        first = self.approve('test')
        waiting = self.approve('packages')
        self.wait(lambda: first.selected.lines)
        self.launcher.unlink()
        self.script('touch ran')
        first.key(self.view, 'x')
        self.draw(first)
        first.key(self.view, 'y')
        self.wait(lambda: not queue.busy(self.other))
        self.assertEqual(waiting.selected.state, 'Blocked')
        self.assertFalse((self.root/'ran').exists())
        self.assertEqual(self.other.activity[0].status, 'Blocked')

    def test_waiting_job_keeps_its_project_and_cancel_checks_state(self):
        self.script('''echo "$PWD" >"$1.cwd"
echo ready
while [ ! -e "$1.gate" ]; do sleep .02; done''')
        self.view.project_root = self.root
        first = self.approve('build')
        waiting = self.approve('test')
        self.wait(lambda: first.selected.lines)
        waiting.key(self.view, 'x')
        self.draw(waiting)
        self.view.project_root = self.root.parent
        os.environ['LUMEN_SOURCE'] = str(self.root.parent)
        (self.root/'build.gate').touch()
        self.wait(lambda: waiting.selected.lines)
        self.assertEqual((self.root/'test.cwd').read_text().strip(), str(self.root))
        waiting.key(self.view, 'y')
        self.assertIn('changed', waiting.note)
        self.assertEqual(waiting.selected.state, 'Running')
        self.assertIs(first.collection().rows[first.collection().index].id, first.selected)
        (self.root/'test.gate').touch()
        self.wait(lambda: not queue.busy(self.view))

    def test_review_rechecks_selected_project_and_agent_session(self):
        self.view.project_root = self.root
        with patch('subprocess.Popen') as spawn:
            panel = queue.Queue(self.view, ['build'])
            self.draw(panel)
            self.view.project_root = self.root.parent
            panel.key(self.view, 'y')
            self.assertTrue(panel.note)
            self.view.project_root = self.root
            panel = queue.Queue(self.view, ['build'])
            self.draw(panel)
            with patch.dict(os.environ, LUMEN_MCP_SESSION_TOKEN='sample'):
                panel.key(self.view, 'y')
            self.assertIn('agent sessions', panel.note)
            spawn.assert_not_called()

    def test_cancel_retains_output_and_selection(self):
        self.script('trap "" TERM; echo started; exec sleep 60')
        first = self.approve('build')
        waiting = self.approve('test')
        self.wait(lambda: first.selected.lines)
        proc = first.runner.proc
        waiting.key(self.other, 'x')
        self.draw(waiting)
        waiting.key(self.other, 'y')
        self.assertEqual(waiting.selected.state, 'Canceled')
        self.assertEqual(first.selected.state, 'Running')
        first.key(self.view, '\n')
        self.assertIn('started', self.draw(first, 12, 24))
        first.key(self.view, 'x')
        self.draw(first)
        first.key(self.view, '\x1b')
        self.assertEqual(first.mode, 'log')
        first.key(self.view, 'x')
        self.draw(first)
        first.key(self.view, 'y')
        self.assertEqual(first.selected.state, 'Canceling')
        self.wait(lambda: not queue.busy(self.view))
        self.assertIsNotNone(proc.poll())
        self.assertTrue(proc.stdout.closed)
        self.assertIn('started', self.draw(first))
        self.assertEqual(first.selected.state, 'Canceled')
        self.assertEqual(len(self.view.activity), 2)

    def test_exit_does_not_dispatch_waiters(self):
        self.script('echo "$1" >>ran; echo ready; exec sleep 60')
        first = self.approve('test')
        proc = first.runner.proc
        self.approve('build')
        self.wait(lambda: first.selected.lines)
        queue.stop(self.other)
        self.assertIsNotNone(proc.poll())
        self.assertTrue(proc.stdout.closed)
        self.assertFalse(queue.busy(self.view))
        self.assertEqual((self.root/'ran').read_text(), 'test\n')

    def test_bounded_log_and_recoverable_launch_failure(self):
        with patch('subprocess.Popen', side_effect=OSError('private')):
            failed = self.approve('kit-test')
        self.assertEqual(failed.selected.state, 'Failed')
        self.assertNotIn('private', repr(self.view.activity))
        self.script(r'''i=0
while [ "$i" -lt 600 ]; do echo "line $i"; i=$((i+1)); done
printf '\033[31mlast' ''')
        panel = self.approve('test')
        self.wait(lambda: not queue.busy(self.view))
        self.assertEqual(len(panel.selected.lines), 500)
        self.assertGreater(panel.selected.dropped, 0)
        panel.key(self.view, '\n')
        text = self.draw(panel, 12, 24)
        self.assertNotIn('\x1b', text)
        self.assertIn('last', text)
        panel.key(self.view, curses.KEY_HOME)
        self.assertNotIn('last', self.draw(panel, 12, 24))
        panel.key(self.view, curses.KEY_END)
        self.assertIn('last', self.draw(panel))
