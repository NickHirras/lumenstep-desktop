# SPDX-License-Identifier: GPL-2.0-or-later
"""Local diagnostics from the bounded build queue. Logs never choose a command."""
from dataclasses import dataclass
from difflib import unified_diff
import os
from pathlib import Path
import re
import stat

import console_attachments as attachments
from console_git_repo import _oid
from console_handoff import Outcome
import console_project as project
from console_storage import file_parent
from terminal_mcp import is_credential_path


_LOCATION = re.compile(r'^([^:]+):([1-9][0-9]{0,6})(?::([0-9]{1,7}))?:\s*(.*)$')
_FRAME = re.compile(r'^File "([^"]+)", line ([1-9][0-9]{0,6})\b')
_EXCEPTION = re.compile(r'^(?:[\w.]+(?:Error|Exception)|KeyboardInterrupt)(?:$|:)')
_TEST = re.compile(r'^(?:FAIL(?:ED)?|ERROR)(?: |:)|^not ok\b')
_HINTS = (
    (r'no space left|disk quota exceeded', 'Storage full', 'Check free space and quotas on the build volume.'),
    (r'permission denied|operation not permitted', 'Permission denied', 'Check access to the named file or service.'),
    (r'timed? ?out|timeout', 'Timeout', 'Check the last operation and the service it was waiting for.'),
    (r'undefined (?:reference|symbol)|duplicate symbol|ld returned', 'Link failed',
     'Check which library or object should provide the symbol and how it is linked.'),
    (r'no module named|not found|no such file|cannot find|missing dependency', 'Missing input',
     'Check the named dependency, search paths and generated files in the build environment.'),
    (r'assertion|assert |^FAIL[: ]|^FAILED |^not ok', 'Test failed',
     'Compare the expected and actual values and check the fixture used by this test.'),
    (r'undeclared|not declared|name .* is not defined', 'Source error',
     'The name is unavailable here. Check its spelling, declaration and scope.'),
    (r'\b(?:syntax|parse) error|syntaxerror|expected|incompatible|unknown type', 'Source error',
     'Check the highlighted expression, nearby declarations and the preceding line.'),
)
_RULES = [(re.compile(pattern, re.I), title, tip) for pattern, title, tip in _HINTS]


@dataclass(frozen=True)
class Issue:
    job: object
    index: int
    title: str
    tip: str
    location: tuple = ()

    @property
    def key(self):
        return self.job.number, self.index

    @property
    def text(self):
        return self.job.lines[self.index] if self.job.lines else self.job.reason


def diagnose(job):
    """Prefer a concrete exception or compiler diagnostic over wrapper failures."""
    frame = ()
    primary, wrappers = [], []
    for i, raw in enumerate(job.lines):
        line = raw.strip()
        if line.startswith(('Traceback ', 'FAIL:', 'ERROR:')):
            frame = ()
        if match := _FRAME.match(line):
            frame = (match[1], int(match[2]), '')
            continue
        loc = ()
        if match := _LOCATION.match(line):
            loc = match[1], int(match[2]), match[3] or ''
            line = match[4]
            if line.lower().startswith(('warning:', 'note:')):
                continue
        elif _EXCEPTION.match(line):
            loc, frame = frame, ()
        title, tip = next(((t, h) for pattern, t, h in _RULES if pattern.search(line)),
                          ('Diagnostic', 'Read the nearby output for the first reported cause.'))
        if not (loc or _TEST.match(line) or project._FAILURE.search(line) or _EXCEPTION.match(line)
                or line.startswith('E ') or title not in ('Source error', 'Test failed', 'Diagnostic')):
            continue
        issue = Issue(job, i, title, tip, loc)
        if not loc and (line.startswith(('make:', 'make[', 'FAILED (', 'Traceback ')) or title == 'Diagnostic'):
            wrappers.append(issue)
        else:
            primary.append(issue)
    return primary + wrappers or [Issue(job, len(job.lines)-1, 'Unclassified failure',
                                       'No diagnostic recognized. Check the end of the log and exit status.')]


def _path(issue):
    if not issue.location:
        raise ValueError('No source location. Choose a diagnostic with a line number.')
    root = issue.job.target.root
    path = Path(issue.location[0])
    if path.is_absolute():
        if path.is_relative_to(root):
            path = path.relative_to(root)
        elif path.is_relative_to('/desktop'):
            # console-test mounts the checkout’s desktop/ at /desktop.
            path = path.relative_to('/')
        else:
            raise ValueError('Source outside this checkout.')
    # A reviewed checkout can itself live under ~/.t3. Hidden entries within
    # that checkout remain ineligible, as do credential stores at any depth.
    if ('..' in path.parts or path.suffix.lower() not in attachments.SOURCE_SUFFIXES
            or not attachments.safe_path(Path('/project')/path)
            or is_credential_path(root/path, Path.home())):
        raise ValueError('Choose visible source inside this checkout.')
    return path


def _read(target, path):
    # Pin the approved root, walk down without following links, and inspect
    # the last inode before opening it for data (it might be a pipe or device).
    with file_parent(target.root/'lumen') as (root, identity):
        if identity != target.identity[:2]:
            raise ValueError('Checkout changed. Open the queue again.')
        fd = os.dup(root)
        try:
            for part in path.parts:
                child = os.open(part, os.O_PATH | os.O_NOFOLLOW, dir_fd=fd)
                os.close(fd)
                fd = child
            info = os.fstat(fd)
            if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1:
                raise ValueError('Choose regular source without links.')
            if not 0 < info.st_size <= attachments._PREVIEW_LIMIT:
                raise ValueError('Choose nonempty source up to 128 KiB.')
            with open(f'/proc/self/fd/{fd}', 'rb') as stream:
                raw = stream.read(info.st_size+1)
            if len(raw) != info.st_size or attachments.file_identity(info) != attachments.file_identity(os.fstat(fd)):
                raise ValueError('Source changed. Open it again.')
            return attachments._document(raw).splitlines()
        finally:
            os.close(fd)


def source(issue):
    path = _path(issue)
    lines = _read(issue.job.target, path)
    if issue.location[1] > len(lines):
        raise ValueError('Line missing in the working copy. Check the revision.')
    return path, lines


def _patch(previous, issue):
    root = issue.job.target.root
    path, current = source(issue)
    project._check(root)
    # Read a blob, never checkout a revision or run a repository diff driver.
    def committed(job):
        text = project._git(root, '--no-replace-objects', 'cat-file', 'blob', f'{_oid(job.revision)}:{path}')
        return attachments._document(text.encode()).splitlines()

    before = committed(previous)
    if issue.job.revision and issue.job.revision != previous.revision:
        current = committed(issue.job)
        label = issue.job.revision[:10]
    else:
        label = 'working copy now'
    return list(unified_diff(before, current, f'{previous.revision[:10]} / {path}',
                             f'{label} / {path}', lineterm='')) or [f'No source changes in {path} ({label}).']


def compare(finished, issue):
    job = issue.job
    old = next((j for j in finished if j.number < job.number and j.state == 'Completed'
                and j.target.task == job.target.task and j.target.root == job.target.root
                and j.target.identity[:2] == job.target.identity[:2]), None)
    if not old:
        return ['No earlier success for this task and checkout in the retained queue.'], []
    lines = [f'Last success   {old.name}  ·  {old.elapsed}s  ·  {old.received:,} B',
             f'Failure        {job.name}  ·  {job.elapsed}s  ·  {job.received:,} B',
             'Same line in both logs.' if issue.text in old.lines else 'New in the retained output.',
             issue.text, '', 'Git HEAD at launch. Uncommitted edits were not recorded.',
             f'{old.revision[:10] or "unknown"} → {job.revision[:10] or "unknown"}']
    if old.revision and issue.location:
        try:
            return lines, _patch(old, issue)
        except (OSError, RuntimeError, ValueError):
            lines.append('Source comparison unavailable. Check the path and local Git history.')
    if old.lines:
        lines.extend(['', 'End of the successful log', *list(old.lines)[-3:]])
    return lines, []


def draft(lines):
    if not lines or sum(map(len, lines)) > 3500 or len(lines) > 32:
        raise ValueError('Choose up to 32 lines and 3,500 characters.')
    # Reuse transcript redaction, quotation and untrusted-data instructions.
    result = Outcome('dev', len(lines)).draft('explain', [('text', line) for line in lines])
    if '[Excerpt shortened]' in result:
        raise ValueError('Choose a shorter excerpt.')
    return result
