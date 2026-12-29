# SPDX-License-Identifier: GPL-2.0-or-later
"""Turn file checkpoints for LumenStep Assistant: snapshots, unified diffs and revert.

`TurnCheckpoints` copies the files a turn could change, compares them when the turn
ends and puts them back on request. `CheckpointActions` adds the user commands to
`AssistantBroker`.

Safety & privacy invariants:
- Copies are owner-only (`0700` folders, `0600` files). Personal sessions keep them in
  `$XDG_STATE_HOME/lumenstep/assistant-checkpoints/<thread>/<turn>/`, Preview sessions
  under the runtime folder. Closing a thread deletes its copies.
- Links are never followed, in a file or in any folder above it. Every read and write
  walks the path one component at a time with `O_NOFOLLOW`.
- Credential files are never copied, compared or restored, even in Full Access.
- A revert replaces only files that still hold what the turn left there, unless the
  user agreed to lose later edits. It never removes a folder.
- Git is only asked to list files. `git status` can run filters and hooks named in the
  repository's own configuration, which an agent may have written, so it is not used.
"""
from __future__ import annotations

from collections import Counter
import base64
import difflib
import fcntl
import hashlib
import io
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import threading
import time
import uuid

import lumen_mcp
import recall

MAX_SNAPSHOT_FILES = 400
MAX_FILE_BYTES = 512 * 1024
MAX_TOTAL_BYTES = 16 * 1024 * 1024
MAX_TURNS = 20
MAX_TRACKED_FILES = 20_000   # size and times only, so that every change is at least named
MAX_HASH_BYTES = 64 * 1024 * 1024
SCAN_SECONDS = 4.0
DIFF_SECONDS = 4.0
GIT_SECONDS = 3.0
MAX_NESTED_REPOS = 16

MAX_LISTED_FILES = 100
MAX_DIFF_LINES = 160
MAX_DIFF_BYTES = 12 * 1024
MAX_DIFF_TOTAL_BYTES = 64 * 1024
MAX_PATCH_BYTES = 128 * 1024
COARSE_DIFF_CELLS = 40_000_000
FICLONE = 0x40049409

DELETED = 'DELETED'
SKIP_DIRS = frozenset({
    '.git', 'node_modules', '__pycache__', '.venv', 'venv', 'target', 'dist', '.cache',
    'assistant-checkpoints', 'lumen-assistant-checkpoints', 'assistant-steps', 'lumen-assistant-steps',
})
# Beyond the shared credential shield: agent sign-ins, and files that hold a token.
_AUTH_DIRS = ('.claude', '.codex', '.grok', '.copilot', '.gemini', '.config/gh', '.config/gcloud')
_SECRET_NAMES = frozenset({
    '.git-credentials', '.npmrc', '.pypirc', '.pgpass', '.xauthority', '.iceauthority',
    'antigravity-oauth-token',
})
_HOME_NOISE = re.compile(r'history$|^\.(lesshst|viminfo|wget-hsts|xsession)', re.I)
_STAGED_NAME = re.compile(r'^(attach|inspect)-')
_ID = re.compile(r'^[A-Za-z0-9_-]{1,64}$')
_GIT_ENTRY = re.compile(
    rb'(\d{6}) ([0-9a-f]{40,64}) (\d)\t([^\0]+)\0'
    rb'(?:  ctime: \d+:\d+\n  mtime: (\d+):(\d+)\n  dev: \d+\tino: \d+\n  uid: \d+\tgid: \d+\n  size: (\d+)\tflags: \w+\n)?')
_DIR_FLAGS = getattr(os, 'O_PATH', os.O_RDONLY) | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC


# --- Path rules and link-safe file access ------------------------------------

def is_shielded(path: Path, home: Path) -> bool:
    """True for anything a checkpoint must never read, compare or restore."""
    if path.name.casefold() in _SECRET_NAMES or recall.is_credential_path(path, home):
        return True
    return any(path == home / rel or home / rel in path.parents for rel in _AUTH_DIRS)


def _open_folder(path: Path, *, create: bool = False) -> int:
    """Open a folder without following a link in any component."""
    fd = os.open('/', _DIR_FLAGS)
    try:
        for part in path.parts[1:]:
            try:
                child = os.open(part, _DIR_FLAGS, dir_fd=fd)
            except FileNotFoundError:
                if not create:
                    raise
                os.mkdir(part, dir_fd=fd)
                child = os.open(part, _DIR_FLAGS, dir_fd=fd)
            os.close(fd)
            fd = child
        return fd
    except BaseException:
        os.close(fd)
        raise


def _read(path: Path, limit: int = MAX_FILE_BYTES) -> tuple[str, str, bytes | None]:
    """Return (state, sha256, content). State is `file`, `missing` or `unsafe`.

    Content is None above `limit`, and the digest is empty above `MAX_HASH_BYTES`.
    """
    try:
        folder = _open_folder(path.parent)
    except FileNotFoundError:
        return 'missing', '', None
    except OSError:
        return 'unsafe', '', None
    try:
        fd = os.open(path.name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC, dir_fd=folder)
    except FileNotFoundError:
        return 'missing', '', None
    except OSError:
        return 'unsafe', '', None
    finally:
        os.close(folder)
    with os.fdopen(fd, 'rb') as handle:
        info = os.fstat(handle.fileno())
        if not stat.S_ISREG(info.st_mode):
            return 'unsafe', '', None
        if info.st_size > MAX_HASH_BYTES:
            return 'file', '', None
        digest, kept, size = hashlib.sha256(), [], 0
        while chunk := handle.read(1 << 20):
            digest.update(chunk)
            size += len(chunk)
            if size > MAX_HASH_BYTES:
                return 'file', '', None
            if size <= limit:
                kept.append(chunk)
        return 'file', digest.hexdigest(), b''.join(kept) if size <= limit else None


def _write_private(folder: Path, name: str, data: bytes) -> None:
    fd = os.open(folder / name, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_CLOEXEC, 0o600)
    with os.fdopen(fd, 'wb') as handle:
        handle.write(data)


def _clone_or_write_fd(dst_fd: int, data: bytes, expected_sha: str, src_fd: int | None = None) -> bool:
    """Clone src_fd into dst_fd via FICLONE when supported, verifying size and digest."""
    if src_fd is not None:
        try:
            fcntl.ioctl(dst_fd, FICLONE, src_fd)
            if os.fstat(dst_fd).st_size == len(data):
                os.lseek(dst_fd, 0, os.SEEK_SET)
                digest = hashlib.sha256()
                while True:
                    chunk = os.read(dst_fd, 1 << 20)
                    if not chunk:
                        break
                    digest.update(chunk)
                if digest.hexdigest() == expected_sha:
                    return True
        except (OSError, ValueError):
            pass
    os.ftruncate(dst_fd, 0)
    os.lseek(dst_fd, 0, os.SEEK_SET)
    view = memoryview(data)
    while view:
        written = os.write(dst_fd, view)
        view = view[written:]
    return False


def _open_regular_nofollow(path: Path) -> int | None:
    try:
        folder = _open_folder(path.parent)
    except OSError:
        return None
    try:
        fd = os.open(path.name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC, dir_fd=folder)
    except OSError:
        return None
    finally:
        os.close(folder)
    try:
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            os.close(fd)
            return None
        return fd
    except OSError:
        os.close(fd)
        return None


def _image_pair(old: bytes, new: bytes) -> list[str]:
    """Small metadata-free copies from the two snapshots, never from a later live file."""
    from PIL import Image, ImageOps
    pair = []
    for data in (old, new):
        with Image.open(io.BytesIO(data), formats=('PNG', 'JPEG')) as image:
            if image.width * image.height > 8_000_000 or getattr(image, 'is_animated', False):
                return []
            image.thumbnail((320, 200))
            pixels = ImageOps.exif_transpose(image).convert('RGBA')
            pixels.info.clear()
            buf = io.BytesIO()
            pixels.save(buf, 'PNG')
            pair.append(base64.b64encode(buf.getvalue()).decode('ascii'))
    return pair


def _text(data: bytes | None) -> str | None:
    if data is None or b'\0' in data:
        return None
    try:
        return data.decode('utf-8')
    except UnicodeDecodeError:
        return None


# --- Unified diffs -----------------------------------------------------------

def _lines(text: str) -> list[str]:
    """Split on newlines alone. `str.splitlines` also breaks at form feeds and U+2028."""
    parts = text.split('\n')
    return [part + '\n' for part in parts[:-1]] + ([parts[-1]] if parts[-1] else [])


def _hunks(old: list[str], new: list[str], coarse: bool) -> list[str]:
    head = 0
    while head < min(len(old), len(new)) and old[head] == new[head]:
        head += 1
    tail = 0
    while tail < min(len(old), len(new)) - head and old[-1 - tail] == new[-1 - tail]:
        tail += 1
    cut, add = old[head:len(old) - tail], new[head:len(new) - tail]
    if not cut and not add:
        return []
    if not coarse and len(cut) * len(add) <= COARSE_DIFF_CELLS:
        return list(difflib.unified_diff(old, new, n=3))[2:]
    # Too large to align line by line in time: one block, with the same exact context.
    before, after = old[max(0, head - 3):head], old[len(old) - tail:][:3]
    count_old, count_new = (len(before) + len(x) + len(after) for x in (cut, add))
    start = head - len(before)
    spans = [f'{start + bool(n)}' if n == 1 else f'{start + bool(n)},{n}' for n in (count_old, count_new)]
    return [f'@@ -{spans[0]} +{spans[1]} @@\n', *(' ' + x for x in before), *('-' + x for x in cut),
            *('+' + x for x in add), *(' ' + x for x in after)]


def _patch_name(prefix: str, rel: str) -> str:
    name = f'{prefix}/{rel}'
    if any(ch in '"\\' or ord(ch) < 32 or ord(ch) == 127 for ch in name):
        return '"' + ''.join('\\' + ch if ch in '"\\' else f'\\{ord(ch):03o}' if ord(ch) < 32 or ord(ch) == 127
                             else ch for ch in name) + '"'
    return name


def unified_diff(rel: str, old: str | None, new: str | None, *, mode: int = 0o644, coarse: bool = False) -> dict:
    """Compare two texts. None means that the file did not exist.

    `diff` applies with `git apply` and `patch -p1`, whatever the file name or final newline.
    """
    body = _hunks(_lines(old or ''), _lines(new or ''), coarse)
    a, b = _patch_name('a', rel), _patch_name('b', rel)
    kind = '100755' if mode & 0o111 else '100644'
    head = [f'diff --git {a} {b}\n']
    if old is None:
        head.append(f'new file mode {kind}\n')
    elif new is None:
        head.append(f'deleted file mode {kind}\n')
    if body:
        tab = '\t' if ' ' in rel else ''
        head += [f'--- {"/dev/null" if old is None else a + tab}\n', f'+++ {"/dev/null" if new is None else b + tab}\n']
    added = sum(line[0] == '+' for line in body)
    removed = sum(line[0] == '-' for line in body)
    first = 1
    if body and new:
        match = re.match(r'@@ -\d+(?:,\d+)? \+(\d+)', body[0])
        first = int(match[1]) if match else 1
        for line in body[1:]:
            if line[0] != ' ':
                break
            first += 1
        first = min(max(1, first), len(_lines(new)))
    text = ''.join(head) + ''.join(
        line if line.endswith('\n') else line + '\n\\ No newline at end of file\n' for line in body)
    return {'diff': text, 'added_lines': added, 'removed_lines': removed, 'first_changed_line': first}


def _clip_diff(diff: str, budget: int) -> str:
    """Keep whole lines for display and say how many are missing."""
    lines = diff.split('\n')[:-1]
    kept, size = [], 0
    for line in lines:
        line = line if len(line) <= 1000 else line[:1000] + '…'
        size += len(line.encode('utf-8')) + 1
        if len(kept) >= MAX_DIFF_LINES or size > min(MAX_DIFF_BYTES, budget):
            break
        kept.append(line)
    if len(kept) < len(lines):
        rest = len(lines) - len(kept)
        kept.append(f'… {rest} more {"line" if rest == 1 else "lines"} not shown')
    return '\n'.join(kept) + '\n'


# --- Finding candidate files -------------------------------------------------

def _git(folder: Path, *args: str, data: bytes | None = None) -> bytes | None:
    """Run one listing command that cannot prompt, lock, use the network or start a hook."""
    env = {k: v for k, v in os.environ.items() if not k.startswith('GIT_')}
    env |= {'GIT_OPTIONAL_LOCKS': '0', 'GIT_TERMINAL_PROMPT': '0', 'GIT_NO_LAZY_FETCH': '1', 'LC_ALL': 'C'}
    try:
        result = subprocess.run(
            ['git', '-C', str(folder), '-c', 'core.fsmonitor=false', '-c', 'core.hooksPath=/dev/null', *args],
            input=data if data is not None else b'', stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
            env=env, timeout=GIT_SECONDS)
    except (OSError, subprocess.SubprocessError):
        return None
    return result.stdout if result.returncode == 0 else None


class _Entry:
    """One path as a scan saw it. `oid` names the Git object with the same content, if any."""
    __slots__ = ('root', 'info', 'regular', 'oid', 'repo', 'blob', 'sha', 'text')

    def __init__(self, root: Path, info: os.stat_result, oid: str = '', repo: Path | None = None):
        self.root, self.info, self.oid, self.repo = root, info, oid, repo
        self.regular = stat.S_ISREG(info.st_mode)
        self.blob, self.sha, self.text = '', '', False

    def same_as(self, info: os.stat_result) -> bool:
        return all(getattr(self.info, key) == getattr(info, key)
                   for key in ('st_ino', 'st_size', 'st_mtime_ns', 'st_ctime_ns', 'st_mode'))


class _Scan:
    """List regular files below the attached folders, leaving out what Git ignores."""

    def __init__(self, folders: list[Path], home: Path, excluded: set[Path]):
        self.home, self.excluded = home, excluded
        self.files: dict[str, _Entry] = {}
        self.ignored: set[str] = set()  # paths Git ignores. They exist, so they are never "added"
        self.complete = True
        self.git_detected = False
        self._repos = 0
        self._folder_rules: dict[Path, bool] = {}
        self._deadline = time.monotonic() + SCAN_SECONDS
        self.started = time.time_ns()
        # The most specific folder first, so a project counts before the Home folder around it.
        self._roots = sorted(folders, key=lambda path: -len(path.parts))
        for folder in self._roots:
            self._folder(folder, folder)

    def _full(self) -> bool:
        if len(self.files) >= MAX_TRACKED_FILES or time.monotonic() > self._deadline:
            self.complete = False
        return not self.complete

    def _skips(self, path: Path, name: str, is_dir: bool) -> bool:
        if path in self.excluded or (is_dir and name in SKIP_DIRS):
            return True
        if path.parent == self.home and name.startswith('.') and (is_dir or _HOME_NOISE.search(name)):
            return True  # other apps write here all the time
        if path.parent.parent in self.excluded and _STAGED_NAME.match(name):
            return True  # attachments the user staged for a later message
        return is_dir and is_shielded(path, self.home)

    def _add(self, path: Path, root: Path, oid: str = '', repo: Path | None = None, times=None) -> None:
        key = str(path)
        try:
            key.encode('utf-8')
            info = os.lstat(path)
        except (OSError, UnicodeEncodeError):
            return
        if times is not None and (info.st_mtime_ns, info.st_size & 0xffffffff) != times:
            oid = ''
        if key not in self.files:
            self.files[key] = _Entry(root, info, oid, repo)

    def _folder(self, folder: Path, root: Path) -> None:
        if self._full() or self._from_git(folder, root):
            return
        pending = [folder]
        while pending:
            here = pending.pop(0)
            try:
                entries = sorted(os.scandir(here), key=lambda item: item.name)
            except OSError:
                continue
            for item in entries:
                if self._full():
                    return
                path = here / item.name
                is_dir = item.is_dir(follow_symlinks=False)
                if path in self._roots or self._skips(path, item.name, is_dir):
                    continue
                if not is_dir:
                    self._add(path, root)
                elif os.path.lexists(path / '.git'):
                    self._folder(path, root)
                else:
                    pending.append(path)

    def _from_git(self, folder: Path, root: Path) -> bool:
        if self._repos >= MAX_NESTED_REPOS:
            return False
        found = _git(folder, 'rev-parse', '--is-inside-work-tree', '--git-path', 'index')
        if found is None or not found.startswith(b'true\n'):
            return False
        self._repos += 1
        tracked = _git(folder, 'ls-files', '-z', '--stage', '--debug')
        others = _git(folder, 'ls-files', '-z', '--others', '--exclude-standard')
        ignored = _git(folder, 'ls-files', '-z', '--others', '--ignored', '--exclude-standard', '--directory')
        if tracked is None or others is None or ignored is None or not (tracked or others):
            return False  # nothing listed: a folder that Git ignores altogether
        try:
            index_time = os.stat(folder / os.fsdecode(found.split(b'\n')[1])).st_mtime_ns
        except OSError:
            index_time = 0
        self.git_detected = True
        self.ignored.update(str(folder / os.fsdecode(name).rstrip('/')) for name in ignored.split(b'\0') if name)
        nested = []
        for mode, oid, stage, name, seconds, nanos, size in _GIT_ENTRY.findall(tracked):
            path = folder / os.fsdecode(name)
            if mode == b'160000':
                nested.append(path)
                continue
            if self._full():
                return True
            if self._skips_below(path, folder):
                continue
            # Git's own test for an unchanged file. A file as new as the index may differ.
            times = (int(seconds) * 10 ** 9 + int(nanos), int(size)) if seconds else (-1, -1)
            clean = stage == b'0' and times[0] < index_time
            self._add(path, root, oid.decode() if clean else '', folder, times)
        for name in others.split(b'\0'):
            if not name:
                continue
            path = folder / os.fsdecode(name)
            if name.endswith(b'/'):
                nested.append(path)
            elif self._full():
                return True
            elif not self._skips_below(path, folder):
                self._add(path, root)
        for path in nested:
            if path.is_dir() and not path.is_symlink() and not self._skips_below(path, folder, is_dir=True):
                self._folder(path, root)
        return True

    def _skips_below(self, path: Path, folder: Path, *, is_dir: bool = False) -> bool:
        if self._skips(path, path.name, is_dir):
            return True
        parent = path.parent
        if parent == folder:
            return False
        if parent not in self._folder_rules:
            self._folder_rules[parent] = self._skips_below(parent, folder, is_dir=True)
        return self._folder_rules[parent]

    def was_ignored(self, path: Path) -> bool:
        return bool(self.ignored) and (str(path) in self.ignored or any(str(p) in self.ignored for p in path.parents))


# --- The store ---------------------------------------------------------------

class TurnCheckpoints:
    """Private copies of the files each turn started from."""

    def __init__(self, *, home_dir: Path, runtime_dir: Path, personal: bool, exclude=()):
        self.home = Path(os.path.realpath(home_dir))
        if personal:
            state = os.environ.get('XDG_STATE_HOME')
            self.root = (Path(state) if state else Path(home_dir) / '.local/state') / 'lumenstep/assistant-checkpoints'
        else:
            self.root = Path(runtime_dir) / 'lumen-assistant-checkpoints'
        self.excluded = {Path(os.path.realpath(p)) for p in (self.root, runtime_dir, *exclude)}
        # Taken before the broker's lock, never while holding it. A turn takes it before
        # the agent starts, so no turn can begin halfway through a revert.
        self._lock = threading.RLock()
        self._open: dict[tuple[str, str], tuple[_Scan, list[Path]]] = {}

    def _turn_dir(self, thread_id: str, turn_id: str = '') -> Path:
        if not _ID.match(thread_id) or (turn_id and not _ID.match(turn_id)):
            raise ValueError('Invalid checkpoint.')
        return self.root / thread_id / turn_id if turn_id else self.root / thread_id

    # Before a turn

    def begin(self, thread_id: str, turn_id: str, folders) -> dict:
        """Copy the files in `folders` before the agent starts."""
        target = self._turn_dir(thread_id, turn_id)
        roots: list[Path] = []
        for folder in folders:
            path = Path(os.path.realpath(os.path.expanduser(str(folder))))
            if path.is_dir() and path not in roots and path != Path('/') and not is_shielded(path, self.home):
                roots.append(path)
        with self._lock:
            shutil.rmtree(target, ignore_errors=True)
            for folder in (self.root, target.parent, target):
                folder.mkdir(mode=0o700, parents=True, exist_ok=True)
                os.chmod(folder, 0o700)
        scan = _Scan(roots, self.home, self.excluded)
        # Work that is in no commit comes first, then whatever was touched last.
        order = sorted((item for item in scan.files.items() if item[1].regular),
                       key=lambda item: (bool(item[1].oid), -item[1].info.st_mtime_ns))
        count = total = 0
        for key, entry in order:
            size = entry.info.st_size
            if count >= MAX_SNAPSHOT_FILES:
                break
            if size > MAX_FILE_BYTES or total + size > MAX_TOTAL_BYTES or is_shielded(Path(key), self.home):
                continue
            state, sha, data = _read(Path(key))
            if state != 'file' or data is None or total + len(data) > MAX_TOTAL_BYTES:
                continue
            self._keep(target, entry, sha, data, source=Path(key))
            count, total = count + 1, total + len(data)
        with self._lock:
            self._open[thread_id, turn_id] = (scan, roots)
        return {'files': count, 'bytes': total, 'complete': scan.complete, 'git_detected': scan.git_detected}

    @staticmethod
    def _keep(target: Path, entry: _Entry, sha: str, data: bytes, source: Path | None = None) -> None:
        src_fd = _open_regular_nofollow(source) if source is not None else None
        dst_dir_fd = -1
        dst_fd = -1
        try:
            dst_dir_fd = _open_folder(Path(os.path.realpath(target)))
            dst_fd = os.open(sha, os.O_RDWR | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_CLOEXEC, 0o600,
                             dir_fd=dst_dir_fd)
            _clone_or_write_fd(dst_fd, data, sha, src_fd)
            os.fchmod(dst_fd, 0o600)
        except FileExistsError:
            pass  # another file with the same content
        finally:
            if dst_fd >= 0:
                os.close(dst_fd)
            if dst_dir_fd >= 0:
                os.close(dst_dir_fd)
            if src_fd is not None:
                os.close(src_fd)
        entry.blob, entry.sha, entry.text = sha, sha, _text(data) is not None

    # After a turn

    def _recover_from_git(self, target: Path, entries: list[tuple[Path, _Entry]]) -> None:
        """Fetch what clean, committed files held when they were past the copy limits."""
        repos: dict[Path, list[tuple[Path, _Entry]]] = {}
        budget = MAX_TOTAL_BYTES
        for path, entry in entries[:MAX_SNAPSHOT_FILES]:
            size = entry.info.st_size
            if entry.oid and not entry.blob and size <= min(MAX_FILE_BYTES, budget) and not is_shielded(path, self.home):
                repos.setdefault(entry.repo, []).append((path, entry))
                budget -= size
        for repo, items in repos.items():
            names = b''.join(os.fsencode(path.relative_to(repo)) + b'\0' for path, _entry in items)
            attributes = _git(repo, 'check-attr', '-z', '--stdin', 'filter', 'working-tree-encoding', data=names)
            output = _git(repo, 'cat-file', '--batch', data=''.join(e.oid + '\n' for _p, e in items).encode())
            if attributes is None or output is None:
                continue
            fields = attributes.split(b'\0')
            converted = {fields[i] for i in range(0, len(fields) - 2, 3) if fields[i + 2] not in (b'unspecified', b'unset')}
            at = 0
            for path, entry in items:
                head, _, _ = output[at:at + 200].partition(b'\n')
                at += len(head) + 1
                parts = head.split()
                if len(parts) != 3:
                    continue  # "<oid> missing"
                data = output[at:at + int(parts[2])]
                at += int(parts[2]) + 1
                # A converted file (line endings, LFS) differs from its object.
                if len(data) == entry.info.st_size and os.fsencode(path.relative_to(repo)) not in converted:
                    self._keep(target, entry, hashlib.sha256(data).hexdigest(), data)

    def _changes(self, before: _Scan, roots: list[Path]) -> list[tuple[str, Path, _Entry]]:
        found = []
        for key, entry in before.files.items():
            path = Path(key)
            try:
                info = os.lstat(path)
            except (FileNotFoundError, NotADirectoryError):
                if entry.regular:
                    found.append(('deleted', path, entry))
                continue
            except OSError:
                continue
            # Two writes within one kernel tick share a time, so a file that was new at the
            # first scan is read again. `finish` drops it if the content is the same.
            settled = info.st_mtime_ns < before.started - 10 ** 8
            if entry.same_as(info) and (settled or not entry.sha) or not (entry.regular or stat.S_ISREG(info.st_mode)):
                continue
            found.append(('modified', path, entry))
        after = _Scan(roots, self.home, self.excluded)
        before.git_detected |= after.git_detected
        if before.complete:  # otherwise an unlisted file may have been there all along
            for key, entry in after.files.items():
                if entry.regular and key not in before.files and not before.was_ignored(Path(key)):
                    found.append(('added', Path(key), entry))
        return sorted(found, key=lambda item: str(item[1]))

    def finish(self, thread_id: str, turn_id: str) -> dict | None:
        """Compare with the copies. Return the message's `checkpoint`, or None if nothing changed."""
        with self._lock:
            before, roots = self._open.pop((thread_id, turn_id), (None, []))
        target = self._turn_dir(thread_id, turn_id)
        if before is None:
            return None
        changes = [c for c in self._changes(before, roots) if not is_shielded(c[1], self.home)]
        self._recover_from_git(target, [(path, entry) for status, path, entry in changes if status != 'added'])

        names = Counter(str(path.relative_to(entry.root)) for _status, path, entry in changes)
        deadline = time.monotonic() + DIFF_SECONDS
        diff_budget, files, patches, patch_size = MAX_DIFF_TOTAL_BYTES, [], [], 0
        previews = {}
        attempts = 0
        for status, path, entry in changes:
            rel = str(path.relative_to(entry.root))
            if names[rel] > 1:
                rel = f'{entry.root.name}/{rel}'
            state, sha, data = _read(path)
            if status == 'deleted' and state != 'missing' or status != 'deleted' and state == 'missing':
                continue  # still changing
            if state == 'file' and entry.sha and status != 'added' and sha == entry.sha:
                continue  # touched, same content
            old = None if status == 'added' else self._stored(target, entry.blob)
            old_text, new_text = _text(old), _text(data)
            readable = (status == 'added' or old_text is not None) and (status == 'deleted' or new_text is not None)
            known = (status == 'added' or old is not None) and (status == 'deleted' or data is not None)
            item = {
                'path': str(path), 'rel_path': rel, 'status': status,
                'added_lines': 0, 'removed_lines': 0, 'first_changed_line': 1,
                'diff': '', 'binary': known and not readable, 'too_large': not known,
                'can_revert': (status == 'added' or old is not None) and (state == 'missing' or bool(sha)),
                'post_turn_sha256': DELETED if state == 'missing' else sha,
            }
            if readable:
                made = unified_diff(rel, old_text, new_text, mode=entry.info.st_mode,
                                    coarse=time.monotonic() > deadline)
                whole = made['diff']
                item.update(made, diff=_clip_diff(whole, diff_budget) if diff_budget > 0 else '')
                diff_budget -= len(item['diff'].encode('utf-8'))
            elif item['binary']:
                if (attempts < 2 and len(files) < 50 and old and data and status == 'modified'
                        and path.suffix.casefold() in ('.jpg', '.jpeg', '.png')):
                    attempts += 1
                    try:
                        pair = _image_pair(old, data)
                        if pair and sum(map(len, pair)) <= 192 * 1024:
                            previews[str(len(files))] = pair
                    except Exception:
                        # A damaged image or unsupported decoder must never cost the turn its revert.
                        pass
                whole = (f'diff --git {_patch_name("a", rel)} {_patch_name("b", rel)}\n'
                         f'Binary files {_patch_name("a", rel)} and {_patch_name("b", rel)} differ\n')
            else:
                whole = ''
            size = len(whole.encode('utf-8'))
            if not whole or patch_size + size > MAX_PATCH_BYTES:
                # Leave a whole file out rather than cut a hunk, so the rest still applies.
                whole = f'# {_patch_name("b", rel)}: {status}, too large to include\n'
                size = len(whole.encode('utf-8'))
                if patch_size + size > MAX_PATCH_BYTES + 16 * 1024:
                    whole, size = '', 0
            patches.append(whole)
            patch_size += size
            files.append(item | {'pre_blob': entry.blob if status != 'added' else '',
                                 'mode': stat.S_IMODE(entry.info.st_mode) & 0o777})
        if not files:
            shutil.rmtree(target, ignore_errors=True)
            return None

        wanted = {item['pre_blob'] for item in files}
        for blob in target.iterdir():
            if blob.name not in wanted:
                blob.unlink()
        manifest = [{k: item[k] for k in ('path', 'rel_path', 'status', 'can_revert', 'post_turn_sha256', 'pre_blob', 'mode')}
                    for item in files]
        _write_private(target, 'manifest.json', json.dumps({'created': time.time(), 'files': manifest}).encode('utf-8'))
        extra = {}
        if previews:
            raw = json.dumps(previews).encode()
            digest = hashlib.sha256(raw).hexdigest()
            try:
                _write_private(target, digest, raw)
                extra['preview_blob'] = digest
            except OSError:
                pass
        return {
            **extra,
            'checkpoint_id': turn_id, 'turn_id': turn_id,
            'files_changed': len(files),
            'added_lines': sum(item['added_lines'] for item in files),
            'removed_lines': sum(item['removed_lines'] for item in files),
            'git_detected': before.git_detected,
            'can_revert': any(item['can_revert'] for item in files),
            'reverted': False,
            'patch': ''.join(patches),
            'files': [{k: v for k, v in item.items() if k not in ('pre_blob', 'mode')} for item in files[:MAX_LISTED_FILES]],
        }

    @staticmethod
    def _stored(target: Path, blob: str) -> bytes | None:
        if not re.fullmatch(r'[0-9a-f]{64}', blob or ''):
            return None
        state, sha, data = _read(Path(os.path.realpath(target)) / blob)
        return data if state == 'file' and sha == blob else None

    # Retention

    def forget_thread(self, thread_id: str) -> None:
        for key in list(self._open):
            if key[0] == thread_id:
                self._open.pop(key, None)
        shutil.rmtree(self._turn_dir(thread_id), ignore_errors=True)

    def retain_threads(self, thread_ids) -> None:
        """Delete copies whose thread is gone, such as after a crash."""
        keep = set(thread_ids)
        try:
            names = [p.name for p in self.root.iterdir()]
        except OSError:
            return
        for name in names:
            if name not in keep and _ID.match(name):
                shutil.rmtree(self.root / name, ignore_errors=True)

    def prune(self, thread_id: str) -> set[str]:
        """Keep the newest turns and return their IDs. Turns that never finished have no manifest."""
        with self._lock:
            finished = []
            try:
                turns = list(self._turn_dir(thread_id).iterdir())
            except OSError:
                return set()
            for turn in turns:
                try:
                    finished.append((os.stat(turn / 'manifest.json').st_mtime_ns, turn.name))
                except OSError:
                    if (thread_id, turn.name) not in self._open:
                        shutil.rmtree(turn, ignore_errors=True)
            finished.sort(reverse=True)
            for _when, name in finished[MAX_TURNS:]:
                shutil.rmtree(self._turn_dir(thread_id, name), ignore_errors=True)
            return {name for _when, name in finished[:MAX_TURNS]}

    # Revert

    def _review(self, thread_id: str, turn_id: str) -> tuple[Path, dict[str, list[dict]]]:
        """Sort the turn's files by what can be done with them now."""
        target = self._turn_dir(thread_id, turn_id)
        state, _sha, raw = _read(Path(os.path.realpath(target)) / 'manifest.json', 32 * 1024 * 1024)
        if state != 'file' or raw is None:
            raise ValueError('The saved copies for this turn are no longer available.')
        groups: dict[str, list[dict]] = {'ready': [], 'done': [], 'external': [], 'blocked': []}
        for item in json.loads(raw)['files']:
            path, added = Path(item['path']), item['status'] == 'added'
            state, sha, _data = _read(path, 0)
            if (not item['can_revert'] or state == 'unsafe' or is_shielded(path, self.home)
                    or not added and self._stored(target, item['pre_blob']) is None):
                group = 'blocked'
            elif (state == 'missing') if added else (state == 'file' and sha == item['pre_blob']):
                group = 'done'  # already as it was before the turn
            elif (DELETED if state == 'missing' else sha) == item['post_turn_sha256']:
                group = 'ready'
            else:
                group = 'external'
            groups[group].append(item | {'now': DELETED if state == 'missing' else sha})
        return target, groups

    def check(self, thread_id: str, turn_id: str) -> dict:
        """Say what a revert would do. Changes nothing."""
        with self._lock:
            _target, groups = self._review(thread_id, turn_id)
        external, blocked = ([item['rel_path'] for item in groups[name]] for name in ('external', 'blocked'))
        possible = len(groups['ready']) + len(groups['done']) + len(external)
        notes = [f'{_count(possible)} can be restored.' if possible else 'These files can no longer be restored.']
        if external:
            notes.append(f'Changed since this turn: {name_list(external)}.')
        if blocked:
            notes.append(f'Cannot be restored: {name_list(blocked)}.')
        return {'ok': True, 'files_changed': sum(map(len, groups.values())), 'can_revert': possible > 0,
                'external_edits': external, 'unrevertable': blocked, 'summary': ' '.join(notes)}

    def revert(self, thread_id: str, turn_id: str, *, allow_overwrite_external: bool = False, guard=None) -> dict:
        """Put every file back, or change nothing if one was edited since and that was not allowed.

        `guard` may raise to refuse, once no new turn can start.
        """
        with self._lock:
            if guard is not None:
                guard()
            target, groups = self._review(thread_id, turn_id)
            external = [item['rel_path'] for item in groups['external']]
            blocked = [item['rel_path'] for item in groups['blocked']]
            result = {'ok': False, 'files_restored': 0, 'external_edits': external, 'unrevertable': blocked}
            if external and not allow_overwrite_external:
                return result | {'error': f'Changed since this turn: {name_list(external)}. Nothing was restored.'}
            work = groups['ready'] + groups['external']
            if not work and not groups['done']:
                return result | {'error': 'These files can no longer be restored.'}
            staged: list[tuple[dict, int, str]] = []
            failed: list[str] = []
            restored = len(groups['done'])
            try:
                # Write every copy beside its target first, so a full disk changes nothing.
                for item in work:
                    path = Path(item['path'])
                    if item['status'] == 'added':
                        staged.append((item, _open_folder(path.parent), ''))
                        continue
                    blob_name = item['pre_blob']
                    if not re.fullmatch(r'[0-9a-f]{64}', blob_name or ''):
                        raise OSError('The saved copy could not be read.')
                    src_dir_fd = _open_folder(Path(os.path.realpath(target)))
                    src_fd = -1
                    dst_fd = -1
                    try:
                        src_fd = os.open(blob_name, os.O_RDONLY | os.O_NOFOLLOW | os.O_CLOEXEC, dir_fd=src_dir_fd)
                        src_info = os.fstat(src_fd)
                        if not stat.S_ISREG(src_info.st_mode) or src_info.st_size > MAX_HASH_BYTES:
                            raise OSError('The saved copy could not be read.')
                        chunks = []
                        digest = hashlib.sha256()
                        while True:
                            chunk = os.read(src_fd, 1 << 20)
                            if not chunk:
                                break
                            digest.update(chunk)
                            chunks.append(chunk)
                        if digest.hexdigest() != blob_name:
                            raise OSError('The saved copy could not be read.')
                        data = b''.join(chunks)
                        folder, temp = _open_folder(path.parent, create=True), f'.lumen-revert-{uuid.uuid4().hex}'
                        staged.append((item, folder, temp))
                        dst_fd = os.open(temp, os.O_RDWR | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_CLOEXEC, 0o600,
                                         dir_fd=folder)
                        _clone_or_write_fd(dst_fd, data, blob_name, src_fd)
                        os.fchmod(dst_fd, item['mode'])
                        os.fsync(dst_fd)
                    finally:
                        if dst_fd >= 0:
                            os.close(dst_fd)
                        if src_fd >= 0:
                            os.close(src_fd)
                        os.close(src_dir_fd)
                for index, (item, folder, temp) in enumerate(staged):
                    path = Path(item['path'])
                    state, sha, _data = _read(path, 0)
                    try:
                        if state == 'unsafe' or (DELETED if state == 'missing' else sha) != item['now']:
                            raise OSError('changed during the revert')
                        if temp:
                            os.replace(temp, path.name, src_dir_fd=folder, dst_dir_fd=folder)
                            staged[index] = (item, folder, '')
                        elif state == 'file':
                            os.unlink(path.name, dir_fd=folder)
                        restored += 1
                    except OSError:
                        failed.append(item['rel_path'])
            except OSError as exc:
                reason = exc.strerror or str(exc)
                return result | {'error': f'Nothing was restored. {reason}.'.replace('..', '.')}
            finally:
                for _item, folder, temp in staged:
                    if temp:
                        try:
                            os.unlink(temp, dir_fd=folder)
                        except OSError:
                            pass
                    os.close(folder)
            result['files_restored'] = restored
            if failed:
                return result | {'error': f'{_count(restored)} restored. Could not restore {name_list(failed)}.'}
            return result | {'ok': True, 'external_edits': []}


def _count(number: int) -> str:
    return f'{number} file' if number == 1 else f'{number} files'


def name_list(names: list[str], limit: int = 4) -> str:
    clean = [''.join(ch if ch.isprintable() else '?' for ch in name) for name in names[:limit]]
    if len(names) > limit:
        clean.append(f'{len(names) - limit} more')
    return clean[0] if len(clean) == 1 else f'{", ".join(clean[:-1])} and {clean[-1]}'


# --- Broker commands ---------------------------------------------------------

def public_message(message: dict) -> dict:
    """Leave diffs out of the state sent on every token. The card asks for them when it opens."""
    saved = message.get('checkpoint') if isinstance(message, dict) else None
    if not isinstance(saved, dict):
        return message
    light = {k: v for k, v in saved.items() if k not in ('patch', 'preview_blob')}
    light['files'] = [{k: v for k, v in item.items() if k not in ('diff', 'post_turn_sha256')}
                      for item in saved.get('files') or ()]
    return message | {'checkpoint': light}


class CheckpointActions:
    """`AssistantBroker` commands for turn checkpoints. Every one is refused while the screen is locked."""

    CHECKPOINT_OPS = frozenset({'get_checkpoint', 'open_checkpoint_file', 'check_revert_turn', 'revert_turn_changes'})

    def _begin_checkpoint(self, thread_id: str, msg_id: str) -> None:
        """Copy the thread's folders. A turn still runs when its files cannot be copied."""
        try:
            folders = [self._scratch_root() / thread_id, *self._get_thread_allowed_folders(thread_id)]
            if self._get_thread_mode(thread_id) == 'full_access':
                folders.append(self.home_dir)
            self.checkpoints.begin(thread_id, msg_id, folders)
        except Exception as exc:
            print(f'Assistant checkpoint skipped: {type(exc).__name__}', flush=True)

    def _finish_checkpoint(self, thread_id: str, msg_id: str) -> None:
        try:
            made = self.checkpoints.finish(thread_id, msg_id)
            kept = self.checkpoints.prune(thread_id)
            with self._lock:
                thread = self._find_thread_locked(thread_id)
                if thread is None:
                    self.checkpoints.forget_thread(thread_id)
                    return
                for message in thread['messages']:
                    saved = message.get('checkpoint')
                    if message['id'] == msg_id and made:
                        message['checkpoint'] = made
                    elif isinstance(saved, dict) and saved.get('checkpoint_id') not in kept and not saved.get('expired'):
                        # Keep the counts, drop the bulk with the copies.
                        saved.update(expired=True, can_revert=False, patch='')
                        saved.pop('preview_blob', None)
                        for item in saved.get('files') or ():
                            item.update(diff='', can_revert=False)
        except Exception as exc:
            print(f'Assistant checkpoint not compared: {type(exc).__name__}', flush=True)

    def _checkpoint_locked(self, thread_id: str, msg_id: str) -> tuple[dict, dict]:
        if self.lock_path.exists():
            raise RuntimeError('Session is locked.')
        thread = self._find_thread_locked(thread_id)
        message = next((m for m in thread['messages'] if m['id'] == msg_id), None) if thread else None
        saved = message.get('checkpoint') if message else None
        if not isinstance(saved, dict):
            raise ValueError('The file changes for this turn are no longer available.')
        return thread, saved

    def get_checkpoint(self, thread_id: str, msg_id: str) -> dict:
        """Return the diffs and the patch for one turn."""
        with self._lock:
            _thread, saved = self._checkpoint_locked(thread_id, msg_id)
            result = {'ok': True, 'patch': saved.get('patch') or '',
                      'diffs': [str(item.get('diff') or '') for item in saved.get('files') or ()]}
            blob = saved.get('preview_blob')
        if blob:
            target = self.checkpoints._turn_dir(thread_id, msg_id)
            raw = self.checkpoints._stored(target, blob)
            with self._lock:
                _, current = self._checkpoint_locked(thread_id, msg_id)
                if raw and current.get('preview_blob') == blob and not self._presentation_hidden:
                    result['previews'] = json.loads(raw)
        return result

    def open_checkpoint_file(self, thread_id: str, msg_id: str, path: str = '') -> dict:
        """Open a changed file, or the turn's first one, at its first changed line."""
        with self._lock:
            _thread, saved = self._checkpoint_locked(thread_id, msg_id)
            files = [f for f in saved.get('files') or () if (f['path'] == path if path else f['status'] != 'deleted')]
        if not files:
            raise ValueError('This turn has no file left to open.')
        item = next((f for f in files if not f.get('binary')), files[0])
        target = Path(item['path'])
        state, _sha, _data = _read(target, 0)
        if state != 'file' or is_shielded(target, self.checkpoints.home):
            raise ValueError(f'{name_list([target.name])} is no longer in {name_list([target.parent.name or "/"])}.')
        if item.get('binary') and target.suffix.casefold() in ('.png', '.jpeg', '.jpg'):
            self._run_on_desktop_main(lambda: self.desktop.open('Preview', args=[str(target)]))
            return {'ok': True, 'path': str(target)}
        line = max(1, int(item.get('first_changed_line') or 1))
        _context, perform = lumen_mcp.asks(getattr(self.desktop, 'mcp', None))
        done = perform('org.lumenstep.editor', 'open_file', {'path': str(target), 'line': line})
        if isinstance(done, dict) and done.get('ok'):
            return {'ok': True, 'path': str(target), 'line': line}
        self._run_on_desktop_main(lambda: self.desktop.open('Editor', args=['-LumenGuarded', 'YES', '-LumenLine', str(line), str(target)]))
        return {'ok': True, 'path': str(target), 'line': line}

    def _revertable(self, thread_id: str, msg_id: str) -> dict:
        with self._lock:
            thread, saved = self._checkpoint_locked(thread_id, msg_id)
            if thread.get('running'):
                raise ValueError('Wait for the current reply before reverting files.')
            if saved.get('reverted'):
                raise ValueError('This turn is already reverted.')
            return saved

    def check_revert_turn(self, thread_id: str, msg_id: str) -> dict:
        self._revertable(thread_id, msg_id)
        return self.checkpoints.check(thread_id, msg_id)

    def revert_turn_changes(self, thread_id: str, msg_id: str, allow_overwrite_external: bool = False) -> dict:
        saved = self._revertable(thread_id, msg_id)
        result = self.checkpoints.revert(thread_id, msg_id, allow_overwrite_external=allow_overwrite_external,
                                         guard=lambda: self._revertable(thread_id, msg_id))
        if result['ok']:
            with self._lock:
                saved.update(reverted=True, reverted_at=time.time(), can_revert=False,
                             files_restored=result['files_restored'])
                self._save_threads_locked()
            self._broadcast_state()
        return result

    def _dispatch_checkpoint_op(self, op: str, thread_id: str, msg: dict, conn) -> None:
        msg_id = str(msg.get('message_id') or '')

        def run() -> None:
            try:
                if op == 'open_checkpoint_file':
                    result = self.open_checkpoint_file(thread_id, msg_id, str(msg.get('path') or ''))
                elif op == 'revert_turn_changes':
                    result = self.revert_turn_changes(thread_id, msg_id, msg.get('allow_overwrite_external') is True)
                else:
                    result = getattr(self, op)(thread_id, msg_id)
            except Exception as exc:
                result = {'ok': False, 'error': str(exc)}
            self._reply(conn, {'op': op, 'thread_id': thread_id, 'message_id': msg_id, 'result': result})
            if not result['ok']:
                self._show_status(thread_id, result['error'])
            elif op != 'get_checkpoint':   # sent by a card as it opens, not a user command
                self._show_status(thread_id, '')   # an earlier refusal no longer applies

        if op == 'get_checkpoint':
            self._pool.submit(run)
        elif op == 'open_checkpoint_file':    # asks Editor, which may hang, and Stop must still be heard
            threading.Thread(target=run, name='assistant-open', daemon=True).start()
        else:
            run()
