# SPDX-License-Identifier: GPL-2.0-or-later
"""Investigate failed queue jobs locally. Only a reviewed test task can run."""
import curses
import os
from pathlib import Path
import re

from console_cli import CHOICES
import console_failures_data as data
import console_lists as lists
import console_queue as queue
from console_rich import clip, code_rows, width, wrap


def request(raw):
    if not raw or len(raw) > 128 or not raw.isprintable():
        return
    line = ' '.join(raw.casefold().split()).rstrip('.?').removeprefix('please ')
    if re.fullmatch(r'why did (?:that|the|my|this|the last) (?:build|tests?|test run) fail', line):
        return []
    if re.fullmatch(r'(?:show(?: me)?|open) the offending (?:code|line|source)', line):
        return ['source']
    if re.fullmatch(r'compare (?:it|this|that) (?:with|to) the last successful (?:version|build|run)', line):
        return ['compare']
    if re.fullmatch(r're-?run (?:the )?failed tests?', line):
        return ['rerun']


def route(view, raw):
    args = request(raw)
    if args is None:
        return False
    if view.record:
        raise ValueError('Finish recording before investigating a failure.')
    view.panel = Failures(view, args)
    view.matches = view.last = view.last_result = None
    view.actions = []
    view.set_line('')
    view.sweep.trigger()
    return True


def _root(view):
    return Path(view.project_root or os.getenv('LUMEN_SOURCE') or '.').expanduser().resolve()


def _failed_tests(runner, root):
    # Only the newest outcome per test suite is eligible. A queued replacement,
    # cancellation or newer success disqualifies an older failure.
    latest = {}
    for job in runner.finished + runner.pending:
        task = job.target.task
        if job.target.root == root and task in CHOICES['test']:
            if task not in latest or latest[task].number < job.number:
                latest[task] = job
    return tuple(j for j in latest.values() if j.state == 'Failed')


class Failures:
    tab_title = 'Failures'
    next_tick = None

    def __init__(self, view, args):
        self.runner = queue._runner(view)
        self.root = _root(view)
        self.mode = 'issues'
        self.index = self.scroll = self.last = 0
        self.page = 1
        self.note = ''
        self.points = {}
        self.marked = set()
        action = args[0] if len(args) == 1 else ''
        jobs = [j for j in self.runner.finished if j.state == 'Failed' and j.target.root == self.root]
        if args and action not in ('source', 'compare', 'rerun'):
            if not re.fullmatch('[1-9][0-9]{0,15}', action):
                raise ValueError('Use /dev failures [JOB NUMBER].')
            jobs = [j for j in jobs if str(j.number) == action]
            if not jobs:
                raise ValueError('Choose a recent failed job from this project in /dev queue.')
        self.issues = [issue for job in jobs for issue in data.diagnose(job)]
        if not self.issues:
            return
        if action in ('source', 'compare'):
            selected = getattr(view, 'failure_selection', None)
            if selected:
                self.index = next((i for i, item in enumerate(self.issues) if item.key == selected), -1)
                if self.index < 0:
                    raise ValueError('The selected failure is unavailable. Choose one in /dev failures.')
        if action == 'source' and not self.issue.location:
            self.index = next((i for i, item in enumerate(self.issues)
                               if item.job is self.issue.job and item.location), self.index)
        self.rows = [lists.Item(item.key, item.text, item.job.name, item.title) for item in self.issues]
        self._select(view, self.index)
        if action in ('source', 'compare', 'rerun'):
            self.key(view, {'source': 's', 'compare': 'c', 'rerun': 'R'}[action])

    @property
    def issue(self):
        return self.issues[self.index]

    def _select(self, view, index):
        self.index = index
        view.failure_selection = self.issue.key

    def close(self):
        pass

    def refresh(self):
        pass

    def collection(self):
        if not self.issues or self.mode not in ('issues', 'output'):
            return
        if self.mode == 'output':
            rows = [lists.Item(i, text, 'Marked' if i in self.marked else '') for i, text in enumerate(self.issue.job.lines)]
            return lists.Collection('Build output', rows, self.line,
                                    lambda i: [('Unmark' if i in self.marked else 'Mark', ' '),
                                               ('Review Assistant draft', 'a')], ' a',
                                    select=lambda i: setattr(self, 'line', i))

        def actions(i):
            item = self.issues[i]
            choices = [('View output', 'l'), ('Compare with last success', 'c')]
            if item.location:
                choices.insert(0, ('Show source', 's'))
            if item.job.target.task in CHOICES['test']:
                choices.append(('Review rerun of this suite', 'r'))
            choices.append(('Review all failed tests', 'R'))
            return choices

        return lists.Collection('Failures', self.rows, self.index, actions, 'slcrR')

    def _check(self, view):
        job = self.issue.job
        if job not in self.runner.finished or job.state != 'Failed' or _root(view) != self.root:
            raise ValueError('Job changed. Reopen /dev failures.')
        info = self.root.stat()
        if (info.st_dev, info.st_ino) != job.target.identity[:2]:
            raise ValueError('Checkout changed. Reopen /dev queue.')

    def _open(self, mode, title, lines, patch=()):
        self.mode, self.title, self.lines, self.patch = mode, title, lines, patch
        self.scroll = self.last = self.cells = 0
        self.ready = False

    def _retry(self, view, all_tests):
        jobs = _failed_tests(self.runner, self.root)
        if not all_tests:
            jobs = (self.issue.job,) if self.issue.job in jobs else ()
        if not jobs:
            raise ValueError('No current failed test suite to rerun.')
        for job in jobs:
            if queue._target(job.target.task, view.project_root) != job.target:
                raise ValueError(queue._CHANGED)
        self.retry = tuple((job, job.target) for job in jobs)
        self._open('rerun', 'Rerun failed tests', [
            'Run each listed suite in full, including passing cases.', str(self.root), '',
            *(f'#{j.number}  ./lumen {j.target.task}' for j in jobs), '',
            'The queue runs one job at a time. Use a trusted checkout. Scripts run as you and may change files '
            'or download software. The current working copy will be used.'])

    def _confirm(self, view):
        self.ready = False
        if self.mode == 'draft':
            if not view.private_desktop():
                raise ValueError('Check screen sharing before drafting.')
            return 'chat', self.prompt
        current = _failed_tests(self.runner, self.root)
        if any(job not in current or job.target != target for job, target in self.retry):
            raise ValueError('A test changed. Review the latest failures.')
        jobs = self.runner.submit_many(view, [target for _, target in self.retry])
        self.mode = 'issues'
        self.note = f'Added {len(jobs)} to /dev queue.'

    def key(self, view, key):
        self.note = ''
        if key in lists.BACK:
            if self.mode == 'issues':
                if self.issues:
                    view.failure_selection = self.issue.key
                return 'back'
            self.mode = 'output' if self.mode == 'draft' else 'issues'
            return
        if not self.issues:
            if key in lists.ENTER:
                return 'run', lists.Command(('dev', 'queue'))
            return
        try:
            return self._key(view, key)
        except (OSError, RuntimeError, ValueError) as exc:
            if self.mode in ('draft', 'rerun'):
                self.mode = 'issues'
            self.note = str(exc) if isinstance(exc, ValueError) else 'Could not read this checkout.'

    def _key(self, view, key):
        spec = self.collection()
        if key == curses.KEY_MOUSE:
            _, _, y, _, event = curses.getmouse()
            if event & (curses.BUTTON4_PRESSED | curses.BUTTON5_PRESSED):
                key = curses.KEY_UP if event & curses.BUTTON4_PRESSED else curses.KEY_DOWN
            elif (spec and y in self.points and event &
                  (curses.BUTTON1_CLICKED | curses.BUTTON1_DOUBLE_CLICKED | curses.BUTTON3_CLICKED)):
                spec.focus(self, self.points[y])
                if self.mode == 'issues':
                    self._select(view, self.index)
                if event & curses.BUTTON3_CLICKED:
                    return 'actions'
                if event & curses.BUTTON1_DOUBLE_CLICKED:
                    key = '\n'
        pos = spec.index if spec else self.scroll
        last = len(spec.rows)-1 if spec else self.last
        moves = {curses.KEY_UP: pos-1, curses.KEY_DOWN: pos+1, curses.KEY_HOME: 0,
                 curses.KEY_END: last, curses.KEY_PPAGE: pos-self.page, curses.KEY_NPAGE: pos+self.page}
        if key in moves:
            value = max(0, min(last, moves[key]))
            if spec:
                spec.focus(self, value)
                if self.mode == 'issues':
                    self._select(view, value)
            else:
                self.scroll = value
                self.ready = False
            return
        if self.mode == 'issues':
            self._select(view, self.index)
            self._check(view)
            if key in lists.ENTER:
                key = 's' if self.issue.location else 'l'
            if key == 's':
                path, lines = data.source(self.issue)
                self.language = path.suffix[1:]
                _, line, column = self.issue.location
                self._open('source', f'{path}:{line}' + (f':{column}' if column else ''), lines)
            elif key == 'l':
                if not self.issue.job.lines:
                    raise ValueError('No output recorded.')
                self.mode, self.line = 'output', self.issue.index
                self.marked.clear()
            elif key == 'c':
                self._open('compare', 'Compare with last success', *data.compare(self.runner.finished, self.issue))
            elif key in ('r', 'R'):
                self._retry(view, key == 'R')
        elif self.mode == 'output':
            if key == ' ' or key in lists.ENTER:
                self.marked.symmetric_difference_update({self.line})
            elif key == 'a':
                self._check(view)
                lines = self.issue.job.lines
                self.prompt = data.draft([lines[i] for i in sorted(self.marked or {self.line})])
                self._open('draft', 'Review Assistant draft',
                           ['New chat · Nothing sent', '', *self.prompt.splitlines()])
        elif self.mode in ('draft', 'rerun') and key == 'y' and self.ready:
            self._check(view)
            return self._confirm(view)

    def _draw_list(self, view, put, w):
        spec = self.collection()
        cells = w-4
        issue = self.issue
        job = issue.job
        if self.mode == 'issues':
            details = [(issue.title + '  ·  ' + job.reason, 'warning'), (issue.tip, 'muted')]
            if width(issue.text)+len(str(job.number))+4 > cells:
                details.append((issue.text, 'text'))
            title = f'Failures   {self.index+1} / {len(self.issues)}'
            primary = 'Source' if issue.location else 'Output'
            retry = 'r Rerun' if job.target.task in CHOICES['test'] else 'R Failed tests'
            controls = f'Enter {primary}   l Log   c Compare   {retry}   → Actions   / Filter   Esc Back'
            if width(controls) > cells:
                controls = f'↵ {primary}  l Log  c Compare  → Actions  Esc'
            if width(controls) > cells:
                controls = '↵ See  l Log  → More'
            hint = job.name + ('  ·  Older lines omitted' if job.dropped else '')
        else:
            details = [(job.lines[self.line], 'text')]
            title = job.name + '  /  Output'
            controls = 'Space Mark   a Assistant draft   / Filter   Esc Back'
            if width(controls) > cells:
                controls = 'Space Mark  a Draft'
            hint = f'{len(self.marked)} marked' if self.marked else 'Draft uses selected line'
        detail = [(part, style) for line, style in details for part in wrap(line, cells, True)]
        # Reserve the same detail area as the cursor moves between rows.
        # Long diagnostics must not change which item sits under the pointer.
        available = self.page
        self.page = min(len(spec.rows), max(1, available//2))
        room = available-self.page-1
        start = max(0, min(spec.index-self.page//2, len(spec.rows)-self.page))
        for y, row in enumerate(spec.rows[start:start+self.page], 2):
            i = self.points[y] = start+y-2
            selected = i == spec.index
            prefix = f'#{row.id[0]}  ' if self.mode == 'issues' else ('[x] ' if i in self.marked else '[ ] ')
            style = view.palette.selection(0) if selected else 'text'
            if selected:
                put(y, 1, ' '*(w-2), style)
                put(y, 1, '›', style)
            put(y, 3, clip(prefix + row.label, cells-1), style)
        if self.mode == 'issues' and room-len(detail) >= 5 and job.lines:
            detail.extend([('', 'text'), ('Nearby output', 'accent')])
            for i in range(max(0, issue.index-1), min(len(job.lines), issue.index+4)):
                prefix = '› ' if i == issue.index else '  '
                detail.append((prefix+clip(job.lines[i], cells-2), 'warning' if i == issue.index else 'text'))
        for y, (part, style) in enumerate(detail[:room], self.page+3):
            put(y, 2, part, style)
        return title, hint, controls

    def _draw_text(self, put, cells):
        if self.cells != cells:
            self.cells = cells
            self.ready = False
            self.rendered = []
            if self.mode == 'source':
                target = self.issue.location[1]
                for spans, _ in code_rows(self.lines, cells-2, self.language, numbered=True):
                    if spans[0][1].split('│')[0].strip() == str(target):
                        self.scroll = max(0, len(self.rendered)-self.page//3)
                        spans = (('warning', '› '), *spans)
                    else:
                        spans = (('muted', '  '), *spans)
                    self.rendered.append(spans)
            else:
                self.rendered = [(('text', text),) for line in self.lines for text in wrap(line, cells, True)]
                self.rendered.extend(spans for spans, _ in code_rows(self.patch, cells, 'diff'))
        self.last = max(0, len(self.rendered)-self.page)
        self.scroll = min(self.scroll, self.last)
        for y, spans in enumerate(self.rendered[self.scroll:self.scroll+self.page], 2):
            x = 2
            for role, text in spans:
                put(y, x, text, role)
                x += width(text)
        controls = '↑↓ Scroll   Esc Back'
        hint = self.issue.job.name
        if self.mode == 'source':
            hint = f'Line {self.issue.location[1]} · Working copy'
        if self.mode in ('draft', 'rerun'):
            self.ready = self.scroll == self.last
            controls = 'y Draft   Esc Back' if self.mode == 'draft' else 'y Queue   Esc Back'
            if not self.ready:
                hint, controls = 'More to review', 'PgDn More   Esc Back'
        return self.title, hint, controls

    def draw(self, view, put, h, w, age=None):
        self.points.clear()
        self.page = max(1, h-5)
        if not self.issues:
            title, hint, controls = 'Failures', '/dev queue', 'Enter Queue  Esc Back'
            text = 'No failed jobs for this project in the recent queue. Queue a build or test to investigate its output.'
            for y, line in enumerate(wrap(text, w-4), 3):
                if y < h-3:
                    put(y, 2, line, 'muted')
        elif self.mode in ('issues', 'output'):
            title, hint, controls = self._draw_list(view, put, w)
        else:
            title, hint, controls = self._draw_text(put, w-4)
        reviewing = self.mode in ('draft', 'rerun')
        put(0, 2, clip(title, w-4), 'title')
        view.palette.rail(put, 1, w, age, reviewing)
        put(h-3, 2, clip(self.note or hint, w-4), 'warning' if self.note else 'muted')
        view.palette.rail(put, h-2, w, age, reviewing)
        put(h-1, 1, clip(controls, w-2), 'accent')
        view.screen.move(h-1, 0)
        view.screen.refresh()
