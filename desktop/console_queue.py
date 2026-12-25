# SPDX-License-Identifier: GPL-2.0-or-later
"""Reviewed LumenStep jobs. One serial queue per console, independent of its panels."""
from collections import deque
import curses
from dataclasses import dataclass, field
import os
from pathlib import Path
import signal
import subprocess
import time

import console_activity
from console_art import ACTIVITY_DELAY, outcome
from console_cli import CHOICES, clean
import console_lists as lists
import console_local
import console_project
from console_rich import clip, width, wrap


TASKS = CHOICES['build'] + CHOICES['test']
_CHANGED = 'Checkout or launcher changed. Review again.'
_ERRORS = (ValueError, OSError, RuntimeError)
_LIMIT = 16


@dataclass(frozen=True)
class Target:
    task: str
    root: Path
    identity: tuple


def _target(task, root):
    if task not in TASKS:
        raise ValueError('Use /dev queue to choose a build or test.')
    if os.getenv('LUMEN_MCP_SESSION_TOKEN'):
        raise ValueError('Developer jobs are unavailable to agent sessions.')
    folder = Path(root or os.getenv('LUMEN_SOURCE') or '.').expanduser().resolve()
    return Target(task, folder, console_project._identity(folder, task))


@dataclass(eq=False)
class Job:
    number: int
    target: Target
    state: str = 'Queued'
    reason: str = ''
    start: float = 0
    elapsed: int = 0
    received: int = 0
    lines: deque = field(default_factory=lambda: deque(maxlen=500))
    partial: bytes = b''
    dropped: int = 0
    revision: str = ''

    @property
    def name(self):
        return f'#{self.number}  {self.target.task}'

    @property
    def progress(self):
        if not self.start:
            return self.state
        secs = self.elapsed if self.state not in ('Running', 'Canceling') else int(time.monotonic()-self.start)
        return f'{self.state}  {secs//60}:{secs%60:02}  {self.received:,} B'

    def output(self):
        yield from self.lines
        if self.partial:
            yield clean(self.partial.decode('utf8', 'replace'))[:1024]

    def feed(self, data):
        self.received += len(data)
        parts = (self.partial + data.replace(b'\r', b'\n')).split(b'\n')
        self.partial = parts.pop()
        if not data or len(self.partial) > 4096:
            parts.append(self.partial)
            self.partial = b''
        for line in parts:
            if line:
                if len(self.lines) == self.lines.maxlen:
                    self.dropped += 1
                self.lines.append(clean(line[:4096].decode('utf-8', 'replace'))[:1024])


class _Runner:
    def __init__(self):
        self.pending = []
        self.finished = []
        self.counter = 0
        self.proc = None
        self.due = 0

    def submit(self, view, target):
        return self.submit_many(view, [target])[0]

    def submit_many(self, view, targets):
        # Validate the whole review before admitting even its first job.
        if len(self.pending) + len(targets) > _LIMIT:
            raise ValueError('Queue full. Finish or cancel a job first.')
        if any(_target(t.task, view.project_root) != t for t in targets):
            raise ValueError(_CHANGED)
        jobs = [Job(self.counter+i, t) for i, t in enumerate(targets, 1)]
        self.counter += len(jobs)
        self.pending.extend(jobs)
        if not self.proc:
            self.advance(view)
        return jobs

    def _finish(self, view, job, state, reason='', code=None):
        self.pending.remove(job)
        self.finished.insert(0, job)
        del self.finished[_LIMIT:]
        job.state, job.reason = state, reason
        if job.start:
            job.elapsed = int(time.monotonic()-job.start)
            job.feed(b'')
            self.proc.stdout.close()
            self.proc = None
        # Activity is per pane. Publish only safe labels to the open panes,
        # even if the pane that approved the job has since been closed.
        workspace = getattr(view, 'workspace', None)
        for pane in workspace.views() if workspace else [view]:
            if code is not None:
                console_activity.build(pane, job.target.task, code)
            else:
                console_activity._add(pane, console_activity.Entry('Queue · ' + job.target.task, state, (reason,)))

    def _launch(self, view, job):
        target = job.target
        try:
            # Record HEAD at launch, never at enqueue time. A source archive or
            # unsupported Git configuration can still run without a baseline.
            if (target.root/'.git').exists():
                if _target(target.task, target.root) != target:
                    raise ValueError(_CHANGED)
                try:
                    console_project._check(target.root)
                    job.revision = console_project._head(target.root)
                except _ERRORS:
                    pass
            if _target(target.task, target.root) != target:
                raise ValueError(_CHANGED)
        except _ERRORS:
            self._finish(view, job, 'Blocked', _CHANGED)
            return
        env = dict(os.environ, LUMEN_SOURCE=str(target.root), NO_COLOR='1', TERM='dumb')
        try:
            self.proc = subprocess.Popen([str(target.root/'lumen'), target.task],
                                         cwd=target.root, env=env, stdin=subprocess.DEVNULL,
                                         stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                         start_new_session=True)
        except OSError:
            self._finish(view, job, 'Failed', 'Could not start lumen. Check executable permissions.')
            return
        job.start = self.due = time.monotonic()
        job.state = 'Running'
        os.set_blocking(self.proc.stdout.fileno(), False)

    def _signal(self, sig):
        try:
            os.killpg(self.proc.pid, sig)
        except ProcessLookupError:
            pass

    def cancel(self, view, job):
        if job.state == 'Queued':
            self._finish(view, job, 'Canceled', 'Canceled before starting.')
        elif job.state == 'Running':
            self._signal(signal.SIGTERM)
            job.state = 'Canceling'
            self.stop_at = time.monotonic()+.25
            self.due = 0

    def advance(self, view):
        if not self.pending or time.monotonic() < self.due:
            return
        job = self.pending[0]
        if not self.proc:
            self._launch(view, job)
            return
        stopping = job.state == 'Canceling'
        # Keep the leader unreaped until its process group has been stopped.
        # A worker may ignore TERM even if the launcher exits immediately.
        ready = not stopping or time.monotonic() >= self.stop_at
        if stopping and ready:
            self._signal(signal.SIGKILL)
        data = self.proc.stdout.read(65536)
        if data:
            job.feed(data)
        elif ready and (data == b'' or stopping) and self.proc.poll() is not None:
            code = self.proc.returncode
            if stopping:
                self._finish(view, job, 'Canceled', 'Check for partial output.')
            else:
                self._finish(view, job, 'Failed' if code else 'Completed', f'Exit status {code}', code)
            self.due = 0
            return
        self.due = time.monotonic() + (.01 if data else .12)

    def stop(self, view):
        for job in self.pending[:]:
            self.cancel(view, job)
        if self.proc:
            self._signal(signal.SIGKILL)
            self.proc.wait()
            self._finish(view, self.pending[0], 'Canceled', 'Console closed. Check for partial output.')


def _runner(view):
    owner = getattr(view, 'workspace', None) or view
    if 'build_queue' not in vars(owner):
        owner.build_queue = _Runner()
    return owner.build_queue


def busy(view):
    return bool(_runner(view).pending)


def delay(view):
    runner = _runner(view)
    return max(1, round((runner.due-time.monotonic())*1000)) if runner.pending else -1


def advance(view):
    _runner(view).advance(view)


def stop(view):
    _runner(view).stop(view)


def status(view):
    jobs = _runner(view).pending
    if jobs:
        return f'{jobs[0].target.task} · {jobs[0].state}' + (f' +{len(jobs)-1}' if len(jobs) > 1 else '')
    return ''


def summary(view):
    runner = _runner(view)
    return [job.name + ' · ' + job.progress for job in runner.pending + runner.finished[:3]]


def _progress(view, put, job, y, right, cells, selected=None):
    """Only elapsed time and bytes are known. Never infer completion from a log."""
    mark, tone = outcome(job.state)
    label = job.progress
    if width(label)+2 > cells:
        label = job.state
    rail = 0
    if job.state in ('Running', 'Canceling'):
        elapsed = time.monotonic()-job.start
        if elapsed < ACTIVITY_DELAY:
            mark = ' '
        elif elapsed >= 5 and cells-width(label) >= 10:
            rail = min(16, cells-width(label)-2)
        else:
            mark = view.palette.activity(elapsed, view.sweep.enabled)
    x = right-width(label)
    put(y, x, label, selected if selected is not None else tone)
    if rail:
        x -= rail+2
        view.palette.progress(put, y, x, rail, None, tick=elapsed, moving=view.sweep.enabled)
    else:
        x -= 2
        put(y, x, mark, selected if selected is not None else tone)
    return x


class Queue:
    """A pane owns only its selection, review and log viewport."""
    tab_title = 'Build queue'
    next_tick = None

    def __init__(self, view, args):
        if args and (len(args) != 1 or args[0] not in TASKS):
            raise ValueError('Use /dev queue [TASK] with a build or test.')
        self.runner = _runner(view)
        self.mode = 'jobs'
        self.selected = next(iter(self.jobs), None)
        self.task = TASKS[0]
        self.points = {}
        self.page = 1
        self.note = ''
        if args:
            self._review(view, args[0])

    def close(self):
        pass

    @property
    def jobs(self):
        return self.runner.pending + self.runner.finished

    def collection(self):
        if self.mode == 'tasks':
            rows = [lists.Item(t, t, console_local.DEV_TASKS[t]) for t in TASKS]
            return lists.Collection('Add a job', rows, TASKS.index(self.task),
                                    lambda i: [('Review', '\n')],
                                    select=lambda i: setattr(self, 'task', TASKS[i]))
        if self.mode == 'jobs' and self.jobs:
            jobs = self.jobs
            rows = [lists.Item(j, j.name, j.state) for j in jobs]

            def actions(i):
                choices = [('Log', '\n'), ('Add job', 'a')]
                if jobs[i].state == 'Failed':
                    choices.insert(1, ('Investigate failure', 'f'))
                if jobs[i].state in ('Queued', 'Running'):
                    choices.append(('Cancel job', 'x'))
                return choices

            return lists.Collection('Build queue', rows, jobs.index(self.selected) if self.selected in jobs else -1,
                                    actions, 'axf', select=lambda i: setattr(self, 'selected', jobs[i]))

    def _review(self, view, task):
        self.target = _target(task, view.project_root)
        self.task = task
        self.previous = self.mode
        self.mode = 'review'
        self.scroll = self.last = 0
        self.ready = False

    def key(self, view, key):
        self.note = ''
        if key in lists.BACK:
            if self.mode == 'jobs':
                return 'back'
            self.mode = self.previous if self.mode in ('review', 'cancel') else 'jobs'
            return
        spec = self.collection()
        if key == curses.KEY_MOUSE:
            _, x, y, _, event = curses.getmouse()
            if event & (curses.BUTTON4_PRESSED | curses.BUTTON5_PRESSED):
                key = curses.KEY_UP if event & curses.BUTTON4_PRESSED else curses.KEY_DOWN
            elif spec and y in self.points:
                item = self.points[y]
                ids = [row.id for row in spec.rows]
                if item not in ids:
                    return
                if event & (curses.BUTTON1_CLICKED | curses.BUTTON1_DOUBLE_CLICKED | curses.BUTTON3_CLICKED):
                    spec.focus(self, ids.index(item))
                    if event & curses.BUTTON3_CLICKED:
                        return 'actions'
                    if event & curses.BUTTON1_DOUBLE_CLICKED:
                        key = '\n'
        if (key == 'f' and self.mode in ('jobs', 'log') and self.selected in self.runner.finished
                and self.selected.state == 'Failed'):
            return 'run', lists.Command(('dev', 'failures', str(self.selected.number)))
        if self.mode in ('tasks', 'jobs'):
            if spec:
                i = spec.index
                moves = {curses.KEY_UP: i-1, curses.KEY_DOWN: i+1, curses.KEY_NPAGE: i+self.page,
                         curses.KEY_PPAGE: i-self.page, curses.KEY_HOME: 0, curses.KEY_END: len(spec.rows)-1}
                if key in moves:
                    spec.focus(self, max(0, min(len(spec.rows)-1, moves[key])))
                    return
            if self.mode == 'tasks':
                if key in lists.ENTER:
                    try:
                        self._review(view, self.task)
                    except _ERRORS as exc:
                        self.note = str(exc)
            elif key == 'a' or not spec and key in lists.ENTER:
                self.mode = 'tasks'
            elif self.selected in self.jobs and key in lists.ENTER:
                self.mode = 'log'
                self.follow = True
                self.scroll = self.last = 0
                self.cache = None
            elif key == 'x':
                self._cancel()
            return
        if self.mode == 'log' and key == 'x':
            self._cancel()
        elif self.mode == 'review' and key == 'y' and self.ready:
            self.ready = False
            try:
                self.selected = self.runner.submit(view, self.target)
                self.mode = 'jobs'
            except _ERRORS as exc:
                self.mode, self.note = 'tasks', str(exc)
        elif self.mode == 'cancel' and key == 'y' and self.ready:
            self.mode = self.previous
            if self.selected.state != self.cancel_state:
                self.note = 'Job changed. Check its status.'
            else:
                self.runner.cancel(view, self.selected)
        else:
            moves = {curses.KEY_UP: -1, curses.KEY_DOWN: 1, curses.KEY_PPAGE: -self.page,
                     curses.KEY_NPAGE: self.page, curses.KEY_HOME: -self.last, curses.KEY_END: self.last}
            if key in moves:
                self.follow = key == curses.KEY_END
                self.scroll = min(self.last, max(0, self.scroll + moves[key]))
                self.ready = False

    def _cancel(self):
        if self.selected in self.runner.pending and self.selected.state in ('Running', 'Queued'):
            self.cancel_state = self.selected.state
            self.previous = self.mode
            self.mode = 'cancel'
            self.scroll = self.last = 0
            self.ready = False

    def _rows(self, view, put, w):
        spec = self.collection()
        if self.mode == 'tasks':
            title = 'Builds and tests'
            hint = console_local.DEV_TASKS[self.task]
            controls = '↑↓ Move   Enter Review   / Filter   Esc Back' if w >= 49 else 'Enter Review  Esc'
        elif not spec:
            put(3, 2, 'No jobs yet', 'title')
            for y, line in enumerate(wrap('Review each task before it runs. Jobs run one at a time across tabs.', w-4), 4):
                put(y, 2, line, 'muted')
            return 'Builds and tests', '/dev queue TASK', 'a Add job   Esc Back'
        else:
            count = len(self.runner.pending)
            title = f'{count} pending  ·  {len(self.runner.finished)} done'
            if count and w >= 50:
                lead = self.runner.pending[0]
                title = f'{lead.state}   ·   {count-1} waiting   ·   {len(self.runner.finished)} finished'
            job = self.selected
            hint = 'Select a job'
            extra = ''
            if job in self.jobs:
                hint = job.progress if not job.reason else job.state + ' · ' + job.reason
                if w >= 40:
                    hint = job.reason or str(job.target.root)
                elif w < 32:
                    hint = f'#{job.number}  ' + hint
                if job.state in ('Queued', 'Running'):
                    extra = '   x Cancel'
                elif job.state == 'Failed':
                    extra = '   f Investigate'
            controls = 'a Add   Enter Log' + extra + '   → Actions   / Filter   Esc Back'
            if width(controls) > w-4:
                controls = 'a Add  Enter Log  Esc' if not extra else 'a Add ↵ Log x Stop Esc'
                if job in self.jobs and job.state == 'Failed':
                    controls = '↵ Log  f Why  Esc'
        i = spec.index
        start = max(0, i-self.page+1)
        for pos, row in enumerate(spec.rows[start:start+self.page], start):
            y = pos-start+3
            self.points[y] = row.id
            selected = pos == i
            style = view.palette.selection(0) if selected else 'text'
            if selected:
                put(y, 1, ' '*(w-2), style)
                put(y, 1, '›', style)
            left, right = (2 if w < 32 else 3), w-2
            if self.mode == 'jobs':
                right = _progress(view, put, row.id, y, right, max(11, w//2),
                                  style if selected else None)-1
            elif w >= 40:
                detail = clip(row.detail, w//2)
                right -= width(detail)
                put(y, right, detail, style if selected else 'muted')
                right -= 2
            name = row.id.target.task if w < 32 and self.mode == 'jobs' else row.label
            put(y, left, clip(name, right-left), style)
        # Use spare space for a live tail. The list keeps its full viewport and
        # keeps selection as jobs arrive, finish or move to the front.
        room = self.page-len(spec.rows)-2
        if self.mode == 'jobs' and i >= 0 and room >= 3:
            y = len(spec.rows)+4
            put(y, 2, clip('Recent output  ·  ' + job.name, w-4), 'title')
            tail = deque(job.output(), maxlen=room)
            if not tail:
                tail.append(job.reason or ('Waiting for output…' if job.start else 'Waiting to start'))
            for n, line in enumerate(tail, y+1):
                put(n, 2, clip(line, w-4), 'error' if console_project._FAILURE.search(line) else 'muted')
        return title, hint, controls

    def _details(self, put, w):
        job = self.selected
        cells = w-4
        if self.mode == 'log':
            # Rewrap only on output or resize. Keep a paused reader anchored
            # when the oldest lines roll out of the bounded buffer.
            key = (job.received, job.state, cells)
            if key != self.cache:
                if self.cache and self.cache[-1] == cells and job.dropped > self.dropped:
                    self.scroll -= sum(self.heights[:job.dropped-self.dropped])
                self.cache, self.dropped = key, job.dropped
                self.rows, self.heights = [], []
                for line in job.output():
                    parts = list(wrap(line, cells, True))
                    self.heights.append(len(parts))
                    self.rows.extend(parts)
            header = [part for line in (str(job.target.root), './lumen ' + job.target.task, job.reason)
                      for part in wrap(line, cells, True)]
            if job.dropped:
                header.append('Older lines omitted')
            rows = header + (self.rows or ['Waiting for output…' if job in self.runner.pending else 'No output'])
            title = None
            hint = job.reason or ('Following output' if self.follow else 'End to follow output')
            cancel = 'x Stop   ' if job.state in ('Running', 'Queued') else ''
            controls = cancel + '↑↓ Scroll   End Follow   Esc Back'
            if width(controls) > cells:
                controls = cancel + 'End ↧  Esc'
            if job.state == 'Failed':
                controls = 'f Investigate   ↑↓ Scroll   Esc Back' if cells >= 36 else 'f Why  ↑↓ Scroll Esc'
        else:
            if self.mode == 'review':
                title = 'Run ./lumen ' + self.task if w >= 36 else self.task
                lines = [console_local.DEV_TASKS[self.task], '', 'Working directory', str(self.target.root), '',
                         './lumen ' + self.task, '',
                         'Use a trusted checkout. Scripts run as you and may change files or download software.',
                         'Jobs run one at a time and continue across tabs.']
                controls = 'y Queue   Esc Back'
            else:
                title = job.name if w >= 32 else job.target.task
                lines = [self.cancel_state, str(job.target.root), '',
                         'Stop this job? It may leave partial output.' if self.cancel_state == 'Running'
                         else 'Remove this waiting job before it starts?', 'Other jobs will continue.']
                controls = 'y Stop   Esc Back'
            rows = [part for line in lines for part in wrap(line, cells, True)]
            self.ready = self.scroll+self.page >= len(rows)
            hint = 'Review before starting' if self.mode == 'review' else 'Confirm cancellation'
            if not self.ready:
                hint, controls = 'More to review', 'PgDn More   Esc Back'
        self.last = max(0, len(rows)-self.page)
        self.scroll = self.last if self.mode == 'log' and self.follow else max(0, min(self.scroll, self.last))
        for y, line in enumerate(rows[self.scroll:self.scroll+self.page], 3):
            style = 'error' if self.mode == 'log' and console_project._FAILURE.search(line) else 'text'
            put(y, 2, line, style)
        return title, hint, controls

    def draw(self, view, put, h, w, age=None):
        self.points.clear()
        self.page = h-6
        reviewing = self.mode in ('review', 'cancel')
        heading = {'jobs': 'Build queue', 'tasks': 'Add a job', 'review': 'Review job', 'cancel': 'Cancel job',
                   'log': self.selected.name if self.selected else ''}[self.mode]
        if w >= 42:
            heading = 'lumen  /  ' + heading
        elif w < 32 and self.mode == 'log':
            heading = self.selected.target.task
        put(0, 2, clip(heading, w-4), 'title')
        view.palette.rail(put, 1, w, age, reviewing)
        if self.mode in ('jobs', 'tasks'):
            title, hint, controls = self._rows(view, put, w)
        else:
            title, hint, controls = self._details(put, w)
        if self.mode == 'log':
            _progress(view, put, self.selected, 2, w-2, w-4)
        else:
            put(2, 2, clip(title, w-4), 'accent')
        put(h-3, 2, clip(self.note or hint, w-4), 'warning' if self.note else 'muted')
        view.palette.rail(put, h-2, w, age, reviewing)
        put(h-1, 1, clip(controls, w-2), 'accent')
        view.screen.move(h-1, 0)
        view.screen.refresh()
