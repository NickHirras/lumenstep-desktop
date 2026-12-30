# SPDX-License-Identifier: GPL-2.0-or-later
"""Files, Activity Monitor and Store helpers for `lumen-mcp`.

These run inside the desktop shell, so every reader is bounded in time and memory:
- Archives are listed and read in memory. Nothing is ever extracted to disk.
- A batch rename stays in one folder, is planned in full before the first rename,
  never replaces a file and leaves a receipt that reverses it.
- Process command lines lose credentials before they leave this module.
- Package lookups read local APT metadata. There is no install path here.
"""
from __future__ import annotations

import bz2
import ctypes
import errno
import fnmatch
import gzip
import json
import lzma
import os
from pathlib import Path
import re
import secrets
import shutil
import stat
import struct
import subprocess
import sys
import tarfile
import tempfile
import threading
import time
import zipfile
import zlib


def _flag(args_value, name: str) -> bool:
    """Reject "false" and 0 rather than guess at a consequential switch."""
    if args_value is None:
        return False
    if not isinstance(args_value, bool):
        raise ValueError(f'{name} must be true or false.')
    return args_value


def _printable(text: str) -> str:
    """Undecodable bytes in a file name must not break the JSON reply."""
    return text.encode('utf-8', 'replace').decode('utf-8')


# ============================================================================
# Archive inspection
# ============================================================================

MAX_ARCHIVE_ENTRIES = 200
MAX_ENTRY_BYTES = 65536
_MAX_SCANNED_ENTRIES = 20_000
_MAX_UNPACKED_BYTES = 256 * 1024 * 1024
_MAX_SINGLE_READ = 1024 * 1024
_MAX_ZIP_DIRECTORY = 16 * 1024 * 1024
_MAX_TOOL_MEMORY = 1024 * 1024 * 1024
_ARCHIVE_SECONDS = 6.0

_ARCHIVE_SUFFIXES = (
    ('.tar.gz', 'tar.gz'), ('.tgz', 'tar.gz'),
    ('.tar.bz2', 'tar.bz2'), ('.tbz2', 'tar.bz2'),
    ('.tar.xz', 'tar.xz'), ('.txz', 'tar.xz'),
    ('.tar.zst', 'tar.zst'), ('.tzst', 'tar.zst'),
    ('.tar', 'tar'), ('.zip', 'zip'), ('.7z', '7z'),
)


class ArchiveLimitError(ValueError):
    """The archive needs more memory or time than an inspection may spend."""


class _XZReader:
    """LZMAFile has no memory limit, and an .xz header may ask for a 4 GiB dictionary."""

    def __init__(self, raw):
        self._raw = raw
        self._new()

    def _new(self):
        self._decoder = lzma.LZMADecompressor(format=lzma.FORMAT_XZ, memlimit=128 * 1024 * 1024)

    def read(self, size: int) -> bytes:
        while True:
            if self._decoder.eof:
                pending = self._decoder.unused_data.lstrip(b'\0') or self._raw.read(16384).lstrip(b'\0')
                if not pending:
                    return b''
                self._new()
            else:
                pending = self._raw.read(16384) if self._decoder.needs_input else b''
                if self._decoder.needs_input and not pending:
                    raise EOFError('Compressed data ended early.')
            data = self._decoder.decompress(pending, max_length=size)
            if data:
                return data


class _BoundedStream:
    """A forward reader that `tarfile` can use without trusting any size in the archive."""

    def __init__(self, raw, *, native_seek: bool, deadline: float):
        self._raw = raw
        self._native = native_seek
        self._deadline = deadline
        self._left = _MAX_UNPACKED_BYTES
        self._pos = 0
        self._last = self._back = b''

    def tell(self) -> int:
        return self._pos

    def seek(self, pos: int, whence: int = 0) -> int:
        if whence:
            raise OSError('Unsupported seek.')
        if self._native:
            self._raw.seek(pos)
            self._pos = pos
            return pos
        if pos == self._pos - 1 and self._last:
            # tarfile rereads the last byte of an entry to prove that it is complete.
            self._back, self._pos = self._last, pos
            return pos
        if pos < self._pos:
            raise OSError('Archive stream cannot rewind.')
        while self._pos < pos:
            if not self.read(min(65536, pos - self._pos)):
                break
        return self._pos

    def read(self, size: int = -1) -> bytes:
        # tarfile asks for a whole extended header at once, at whatever size it claims.
        if size < 0 or size > _MAX_SINGLE_READ:
            raise ArchiveLimitError('Archive header is too large to inspect safely.')
        parts = []
        if self._back and size:
            parts, self._back = [self._back], b''
            size -= 1
            self._pos += 1
        while size:
            if time.monotonic() > self._deadline:
                raise ArchiveLimitError('Archive took too long to inspect.')
            if self._left <= 0:
                raise ArchiveLimitError('Archive expands beyond the inspection limit.')
            data = self._raw.read(min(size, 65536))
            if not data:
                break
            parts.append(data)
            size -= len(data)
            self._left -= len(data)
            self._pos += len(data)
            self._last = data[-1:]
        return b''.join(parts)


def archive_format(path: str | Path) -> str:
    name = Path(path).name.casefold()
    for suffix, kind in _ARCHIVE_SUFFIXES:
        if name.endswith(suffix):
            return kind
    raise ValueError('Unsupported archive type. Use .zip, .tar, .tar.gz, .tar.bz2, .tar.xz, .tar.zst or .7z.')


def is_unsafe_entry_name(name: str) -> bool:
    """Return True when extracting `name` naively could write outside the destination."""
    unified = name.replace('\\', '/')
    return unified.startswith('/') or bool(re.match(r'[A-Za-z]:', unified)) or '..' in unified.split('/')


def _entry_row(name: str, size, compressed, is_dir: bool) -> dict:
    row = {
        'name': _printable(name)[:1024],
        'size': None if size is None else int(size),
        'compressed_size': None if compressed is None else int(compressed),
        'is_dir': bool(is_dir),
    }
    if is_unsafe_entry_name(name):
        row['unsafe'] = True
    return row


def _same_entry(name: str, wanted: str) -> bool:
    return wanted in (name, _printable(name))


def _entry_text(name: str, size, raw: bytes) -> dict:
    if b'\0' in raw:
        raise ValueError(f'{Path(_printable(name)).name} is a binary file. Only text entries can be read.')
    return {
        'name': _printable(name),
        'size': size,
        'content': raw[:MAX_ENTRY_BYTES].decode('utf-8', 'replace'),
        'truncated': len(raw) > MAX_ENTRY_BYTES,
    }


def _check_zip_directory(handle) -> None:
    """`zipfile` loads the whole central directory, so look at its size first."""
    handle.seek(0, os.SEEK_END)
    length = handle.tell()
    handle.seek(max(0, length - 65557))
    tail = handle.read()
    at = tail.rfind(b'PK\x05\x06')
    if at >= 0 and len(tail) >= at + 16 and struct.unpack_from('<L', tail, at + 12)[0] > _MAX_ZIP_DIRECTORY:
        raise ArchiveLimitError('Archive lists too many files to inspect safely.')
    handle.seek(0)


def _inspect_zip(handle, wanted: str) -> dict:
    _check_zip_directory(handle)
    with zipfile.ZipFile(handle) as archive:
        infos = archive.infolist()
        out = {
            'entries': [_entry_row(i.filename, i.file_size, i.compress_size, i.is_dir())
                        for i in infos[:MAX_ARCHIVE_ENTRIES]],
            'entry_count': len(infos),
            'unsafe_entries': sum(is_unsafe_entry_name(i.filename) for i in infos),
            'truncated': len(infos) > MAX_ARCHIVE_ENTRIES,
        }
        if not wanted:
            return out
        info = next((i for i in infos if _same_entry(i.filename, wanted)), None)
        if info is None:
            raise FileNotFoundError(f'No entry named {wanted} in this archive.')
        if info.is_dir() or stat.S_ISLNK(info.external_attr >> 16):
            raise ValueError('Only regular file entries can be read.')
        if info.flag_bits & 1:
            raise ValueError('This entry is encrypted.')
        if info.compress_type not in (zipfile.ZIP_STORED, zipfile.ZIP_DEFLATED, zipfile.ZIP_BZIP2):
            raise ValueError('This entry uses an unsupported compression method.')
        raw = b''
        # Small steps bound what one block can expand to. The declared size is never trusted.
        with archive.open(info) as entry:
            while len(raw) <= MAX_ENTRY_BYTES:
                step = entry.read(min(4096, MAX_ENTRY_BYTES + 1 - len(raw)))
                if not step:
                    break
                raw += step
        out['entry'] = _entry_text(info.filename, info.file_size, raw)
        return out


def _inspect_tar(stream: _BoundedStream, wanted: str) -> dict:
    entries: list[dict] = []
    unsafe = scanned = 0
    truncated = False
    found = None
    try:
        archive = tarfile.open(fileobj=stream, mode='r:')
        while (member := archive.next()) is not None:
            scanned += 1
            unsafe += is_unsafe_entry_name(member.name)
            if len(entries) < MAX_ARCHIVE_ENTRIES:
                entries.append(_entry_row(member.name, member.size, None, member.isdir()))
            else:
                truncated = True
            if wanted and found is None and _same_entry(member.name, wanted):
                if not member.isreg() or member.issparse():
                    raise ValueError('Only regular file entries can be read.')
                stream.seek(member.offset_data)
                raw = stream.read(min(member.size, MAX_ENTRY_BYTES + 1))
                found = _entry_text(member.name, member.size, raw)
            if truncated and (found is not None or not wanted):
                break
            if scanned >= _MAX_SCANNED_ENTRIES:
                raise ArchiveLimitError('Archive lists too many files to inspect safely.')
    except (tarfile.TarError, ArchiveLimitError, EOFError, OSError, zlib.error, lzma.LZMAError) as exc:
        # Keep what was verified before the damage or limit, and say the list is partial.
        if not entries or (wanted and found is None):
            if isinstance(exc, ArchiveLimitError):
                raise
            raise ValueError('This archive is damaged or cannot be read.') from None
        truncated = True
    if wanted and found is None:
        raise FileNotFoundError(f'No entry named {wanted} in this archive.')
    out = {
        'entries': entries,
        'entry_count': None if truncated else scanned,
        'unsafe_entries': unsafe,
        'truncated': truncated,
    }
    if found is not None:
        out['entry'] = found
    return out


def _limited(command: list[str]) -> list[str]:
    limiter = shutil.which('prlimit')
    return [limiter, f'--as={_MAX_TOOL_MEMORY}', *command] if limiter else command


def _tool_output(command: list[str], limit: int) -> bytes:
    """Read at most `limit` bytes of a tool's output, then stop the tool."""
    proc = subprocess.Popen(_limited(command), stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                            stderr=subprocess.DEVNULL, env=dict(os.environ, LC_ALL='C.UTF-8'))
    timer = threading.Timer(_ARCHIVE_SECONDS, proc.kill)
    timer.start()
    try:
        return proc.stdout.read(limit)
    finally:
        timer.cancel()
        proc.kill()
        proc.stdout.close()
        proc.wait()


def _inspect_converted(command: list[str], wanted: str, deadline: float) -> dict:
    """Let a tool stream the archive as an uncompressed tar on a pipe."""
    proc = subprocess.Popen(_limited(command), stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                            stderr=subprocess.DEVNULL)
    timer = threading.Timer(_ARCHIVE_SECONDS, proc.kill)
    timer.start()
    try:
        return _inspect_tar(_BoundedStream(proc.stdout, native_seek=False, deadline=deadline), wanted)
    finally:
        timer.cancel()
        proc.kill()
        proc.stdout.close()
        proc.wait()


def _inspect_7z(tool: str, path: str, wanted: str) -> dict:
    listing = _tool_output([tool, 'l', '-slt', '-ba', '-p', '--', path], 8 * 1024 * 1024).decode('utf-8', 'replace')
    rows, names = [], []
    for block in re.split(r'\n\s*\n', listing.replace('\r', '')):
        fields = dict(line.split(' = ', 1) for line in block.splitlines() if ' = ' in line)
        if name := fields.get('Path'):
            size, packed = fields.get('Size', ''), fields.get('Packed Size', '')
            is_dir = fields.get('Folder') == '+' or fields.get('Attributes', '').startswith('D')
            names.append((name, int(size) if size.isdigit() else None, is_dir))
            rows.append(_entry_row(name, names[-1][1], int(packed) if packed.isdigit() else None, is_dir))
    if not rows:
        raise ValueError('This archive is damaged or cannot be read.')
    out = {
        'entries': rows[:MAX_ARCHIVE_ENTRIES],
        'entry_count': len(rows),
        'unsafe_entries': sum(is_unsafe_entry_name(name) for name, _, _ in names),
        'truncated': len(rows) > MAX_ARCHIVE_ENTRIES,
    }
    if wanted:
        match = next((item for item in names if item[0] == wanted), None)
        if match is None:
            raise FileNotFoundError(f'No entry named {wanted} in this archive.')
        if match[2]:
            raise ValueError('Only regular file entries can be read.')
        raw = _tool_output([tool, 'e', '-so', '-spd', '-p', '--', path, wanted], MAX_ENTRY_BYTES + 1)
        out['entry'] = _entry_text(wanted, match[1], raw)
    return out


def inspect_archive(path: str | Path, *, entry_path: str | None = None) -> dict:
    """List an archive and optionally read one text entry, purely in memory."""
    target = Path(path)
    kind = archive_format(target)
    wanted = str(entry_path or '')
    deadline = time.monotonic() + _ARCHIVE_SECONDS
    try:
        fd = os.open(target, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC)
    except OSError as exc:
        if exc.errno == errno.ELOOP:
            raise ValueError('Symbolic links cannot be inspected as archives.') from None
        raise
    with os.fdopen(fd, 'rb') as handle:
        info = os.fstat(handle.fileno())
        if not stat.S_ISREG(info.st_mode):
            raise ValueError(f'Not an archive file: {target.name}')
        full = os.path.abspath(target)
        if kind == 'zip':
            try:
                out = _inspect_zip(handle, wanted)
            except (zipfile.BadZipFile, zlib.error, EOFError, NotImplementedError, struct.error):
                raise ValueError('This archive is damaged or cannot be read.') from None
        elif kind in ('tar.zst', '7z'):
            if tool := shutil.which('bsdtar'):
                out = _inspect_converted([tool, '-cf', '-', '--format', 'pax', '--', '@' + full], wanted, deadline)
            elif kind == 'tar.zst' and (tool := shutil.which('zstd')):
                out = _inspect_converted([tool, '-dcq', '--', full], wanted, deadline)
            elif kind == '7z' and (tool := next(filter(None, map(shutil.which, ('7z', '7zz', '7za', '7zr'))), None)):
                out = _inspect_7z(tool, full, wanted)
            else:
                raise RuntimeError(f'Inspecting .{kind} archives needs bsdtar from the libarchive-tools package.')
        else:
            raw = {'tar': lambda: handle, 'tar.gz': lambda: gzip.GzipFile(fileobj=handle),
                   'tar.bz2': lambda: bz2.BZ2File(handle), 'tar.xz': lambda: _XZReader(handle)}[kind]()
            out = _inspect_tar(_BoundedStream(raw, native_seek=kind == 'tar', deadline=deadline), wanted)
    return {'ok': True, 'path': str(target), 'format': kind, 'archive_size': info.st_size, **out}


# ============================================================================
# Batch rename
# ============================================================================

MAX_RENAME_FILES = 1000
_RENAME_LOCK = threading.Lock()
_REGEX_WORKER = '''
import json, re, sys
job = json.load(sys.stdin)
try:
    find = re.compile(job["find"])
    out = [find.sub(job["replace"], n)[:1024] if find.search(n) else None for n in job["names"]]
except (re.error, IndexError) as exc:
    out = {"error": str(exc)}
json.dump(out, sys.stdout)
'''


class RenameUndoStore:
    """Holds the last batch. A path keeps it on disk at 0600; None keeps it in memory."""

    def __init__(self, path: Path | None = None):
        self.path = Path(path) if path is not None else None
        self._memory: dict | None = None

    def load(self) -> dict | None:
        if self.path is None:
            return self._memory
        try:
            fd = os.open(self.path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC)
        except OSError:
            return None
        with os.fdopen(fd, 'rb') as handle:
            info = os.fstat(handle.fileno())
            if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
                return None
            try:
                record = json.loads(handle.read(4 * 1024 * 1024))
            except ValueError:
                return None
        return record if isinstance(record, dict) else None

    def save(self, record: dict | None) -> None:
        if self.path is None:
            self._memory = record
            return
        if record is None:
            self.path.unlink(missing_ok=True)
            return
        self.path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
        fd, temporary = tempfile.mkstemp(prefix=f'.{self.path.name}.', dir=self.path.parent)
        try:
            with os.fdopen(fd, 'w', encoding='utf-8') as handle:
                json.dump(record, handle, ensure_ascii=False)
                handle.flush()
                os.fsync(handle.fileno())
            os.replace(temporary, self.path)
        except BaseException:
            Path(temporary).unlink(missing_ok=True)
            raise


def rename_undo_path(home_dir: Path | None = None) -> Path:
    state = os.environ.get('XDG_STATE_HOME') or ''
    base = Path(state) if state.startswith('/') else (home_dir or Path.home()) / '.local/state'
    return base / 'lumenstep/batch-rename-undo.json'


def _rename_noreplace(folder: int, old: str, new: str) -> None:
    """Rename inside one open folder. An existing file always wins, even one created just now."""
    libc = ctypes.CDLL(None, use_errno=True)
    if hasattr(libc, 'renameat2'):
        if not libc.renameat2(folder, os.fsencode(old), folder, os.fsencode(new), 1):
            return
        code = ctypes.get_errno()
        if code not in (errno.EINVAL, errno.ENOSYS):
            raise OSError(code, os.strerror(code), new)
    try:
        os.stat(new, dir_fd=folder, follow_symlinks=False)
    except FileNotFoundError:
        os.rename(old, new, src_dir_fd=folder, dst_dir_fd=folder)
    else:
        raise FileExistsError(errno.EEXIST, os.strerror(errno.EEXIST), new)


def _check_new_name(name: str) -> None:
    shown = _printable(name)[:80]
    if not name.strip():
        raise ValueError('The new name for a file would be empty.')
    if '/' in name or '\\' in name or '..' in name or any(ord(c) < 32 or ord(c) == 127 for c in name):
        raise ValueError(f'“{shown}” is not a safe file name.')
    if name.startswith('.'):
        raise ValueError(f'“{shown}” would hide the file.')
    if len(os.fsencode(name)) > 255:
        raise ValueError(f'“{shown}…” is too long for a file name.')


def _new_names(names: list[str], *, find: str, replace: str, use_regex: bool, prefix: str, suffix: str,
               number_start: int | None) -> list[tuple[str, str]]:
    """Pair each affected name with its new one. `find` sees the full name, the rest keep the extension."""
    if find and use_regex:
        # `re` holds the interpreter lock, so a runaway pattern would freeze the whole desktop.
        try:
            done = subprocess.run([sys.executable or '/usr/bin/python3', '-I', '-c', _REGEX_WORKER],
                                  input=json.dumps({'find': find, 'replace': replace, 'names': names}),
                                  capture_output=True, text=True, timeout=3, check=True)
        except subprocess.TimeoutExpired:
            raise ValueError('The regular expression took too long. Use a simpler pattern.') from None
        changed = json.loads(done.stdout)
        if isinstance(changed, dict):
            raise ValueError(f"Invalid regular expression: {changed['error']}")
    elif find:
        changed = [n.replace(find, replace) if find in n else None for n in names]
    else:
        changed = names
    affected = [(old, new) for old, new in zip(names, changed) if new is not None]
    if number_start is not None:
        width = len(str(number_start + max(0, len(affected) - 1)))
    pairs = []
    for index, (old, new) in enumerate(affected):
        if prefix or suffix or number_start is not None:
            stem, extension = os.path.splitext(new)
            number = '' if number_start is None else f'-{number_start + index:0{width}d}'
            new = f'{prefix}{stem}{suffix}{number}{extension}'
        if new != old:
            pairs.append((old, new))
    return pairs


def _check_collisions(pairs: list[tuple[str, str]], present: set[str]) -> None:
    sources = {old for old, _ in pairs}
    seen: set[str] = set()
    for _, new in pairs:
        if new in seen:
            raise ValueError(f'Two files would both be named “{_printable(new)}”. Nothing was renamed.')
        seen.add(new)
        if new in present and new not in sources:
            raise FileExistsError(f'“{_printable(new)}” already exists. Nothing was renamed.')


def _apply_renames(folder: int, pairs: list[tuple[str, str]], identities: dict[str, tuple[int, int]]) -> None:
    """Rename every pair or none of them."""
    # Chains, swaps and case-only changes wait under a temporary name until their target is free.
    sources = {old.casefold() for old, _ in pairs}
    token = secrets.token_hex(6)
    steps, last = [], []
    for index, (old, new) in enumerate(pairs):
        if new.casefold() in sources:
            waiting = f'.lumen-rename-{token}-{index}'
            steps.append((old, waiting))
            last.append((waiting, new))
    staged = {old for old, _ in steps}
    steps += [pair for pair in pairs if pair[0] not in staged] + last
    done: list[tuple[str, str]] = []
    try:
        for old, new in steps:
            if old in identities:
                info = os.stat(old, dir_fd=folder, follow_symlinks=False)
                if not stat.S_ISREG(info.st_mode) or (info.st_dev, info.st_ino) != identities[old]:
                    raise OSError(errno.ESTALE, 'The file changed during the rename', old)
            _rename_noreplace(folder, old, new)
            done.append((old, new))
    except OSError as exc:
        stuck = []
        for old, new in reversed(done):
            try:
                _rename_noreplace(folder, new, old)
            except OSError:
                stuck.append(f'{_printable(new)} (was {_printable(old)})')
        if stuck:
            raise RuntimeError('The rename failed and these files could not be restored: '
                               + ', '.join(stuck)) from exc
        raise RuntimeError(f'Could not rename “{_printable(str(exc.filename or ""))}”: {exc.strerror}. '
                           'Nothing was renamed.') from exc


def _text(value, name: str, limit: int = 255) -> str:
    if value is None:
        return ''
    if not isinstance(value, str) or len(value) > limit:
        raise ValueError(f'{name} must be text of at most {limit} characters.')
    return value


def batch_rename_files(
    directory: str | Path | None = None,
    *,
    find: str | None = None,
    replace: str | None = None,
    use_regex: bool = False,
    prefix: str | None = None,
    suffix: str | None = None,
    number_start: int | None = None,
    include_glob: str | None = None,
    dry_run: bool = False,
    undo_last: bool = False,
    home_dir: Path | None = None,
    check_path=None,
    undo_store: RenameUndoStore | None = None,
) -> dict:
    """Plan, apply or undo a rename of the regular files in one folder.

    `check_path` applies the caller's folder scope and returns the resolved path. It also
    guards an undo, whose folder comes from the receipt and not from the caller.
    """
    from lumen_mcp import is_protected_credential_path

    home = Path(home_dir) if home_dir is not None else Path.home()
    store = undo_store if undo_store is not None else RenameUndoStore(rename_undo_path(home))
    dry_run, undo_last = _flag(dry_run, 'dry_run'), _flag(undo_last, 'undo_last')
    use_regex = _flag(use_regex, 'use_regex')
    find, replace = _text(find, 'find'), _text(replace, 'replace')
    prefix, suffix = _text(prefix, 'prefix'), _text(suffix, 'suffix')
    include_glob = _text(include_glob, 'include_glob')
    if number_start is not None and (type(number_start) is not int or not 0 <= number_start <= 999_999):
        raise ValueError('number_start must be a whole number from 0 to 999999.')
    if replace and not find:
        raise ValueError('replace needs find.')

    def _folder(raw) -> Path:
        chosen = Path(str(raw).rstrip('/') or '/').expanduser()
        if not chosen.is_absolute():
            chosen = home / chosen
        if chosen.is_symlink():
            raise PermissionError('Batch rename does not follow a linked folder. Choose the folder itself.')
        resolved = check_path(chosen) if check_path is not None else chosen.resolve()
        # Full Access does not waive this. Renaming a key can lock someone out.
        if is_protected_credential_path(resolved, home=home):
            raise PermissionError('Files in credential and key folders cannot be renamed.')
        return resolved

    with _RENAME_LOCK:
        record = store.load() if undo_last else None
        if undo_last:
            rows = record.get('pairs') if record else None
            if not isinstance(rows, list) or not rows:
                raise ValueError('There is no batch rename to undo.')
            if len(rows) > MAX_RENAME_FILES or not isinstance(record.get('directory'), str):
                raise ValueError('The saved undo information is damaged.')
            target = _folder(record['directory'])
            if directory and _folder(directory) != target:
                raise ValueError(f'The last batch rename was in {target}, not in this folder.')
        else:
            if not directory:
                raise ValueError('directory is required.')
            if not (find or prefix or suffix or number_start is not None):
                raise ValueError('Give at least one of find, prefix, suffix or number_start.')
            target = _folder(directory)

        try:
            folder = os.open(target, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC)
        except (FileNotFoundError, NotADirectoryError):
            raise FileNotFoundError(f'Not a folder: {target}') from None
        try:
            present: set[str] = set()
            files: dict[str, os.stat_result] = {}
            skipped = 0
            with os.scandir(folder) as listing:
                for item in listing:
                    present.add(item.name)
                    if not item.is_file(follow_symlinks=False):
                        skipped += item.is_symlink()
                        continue
                    files[item.name] = item.stat(follow_symlinks=False)

            modified: list[str] = []
            if undo_last:
                pairs = []
                for row in rows:
                    before, after = (Path(str(row.get(key) if isinstance(row, dict) else '')) for key in
                                     ('from_path', 'to_path'))
                    if (str(before.parent) != record['directory'] or str(after.parent) != record['directory']
                            or not before.name or not after.name or '..' in (before.name, after.name)):
                        raise ValueError('The saved undo information is damaged.')
                    if after.name not in files:
                        if after.name in present:
                            raise PermissionError(f'“{after.name}” is no longer a regular file. Nothing was renamed.')
                        raise FileNotFoundError(f'“{after.name}” is no longer in this folder. Nothing was renamed.')
                    if files[after.name].st_mtime_ns != row.get('mtime_ns'):
                        modified.append(after.name)
                    pairs.append((after.name, before.name))
            else:
                names = []
                for name in sorted(files, key=lambda n: (n.casefold(), n)):
                    if include_glob and not fnmatch.fnmatchcase(name.casefold(), include_glob.casefold()):
                        continue
                    if (name.startswith('.') or _printable(name) != name
                            or is_protected_credential_path(target / name, home=home)):
                        skipped += 1
                        continue
                    names.append(name)
                pairs = _new_names(names, find=find, replace=replace, use_regex=use_regex, prefix=prefix,
                                   suffix=suffix, number_start=number_start)
                for _, new in pairs:
                    _check_new_name(new)
            if len(pairs) > MAX_RENAME_FILES:
                raise ValueError(f'This would rename {len(pairs)} files. Narrow it to {MAX_RENAME_FILES} or fewer.')
            _check_collisions(pairs, present)

            plan = [{'old_name': old, 'new_name': new} for old, new in pairs]
            out = {'ok': True, 'dry_run': dry_run, 'directory': str(target), 'count': len(plan), 'plan': plan,
                   'skipped': skipped}
            if undo_last:
                out['undo_last'] = True
                out['modified_since'] = modified
            if dry_run or not pairs:
                return out

            identities = {old: (files[old].st_dev, files[old].st_ino) for old, _ in pairs}
            if undo_last:
                _apply_renames(folder, pairs, identities)
                store.save(None)
                return out
            # Save the way back first. If it cannot be saved, nothing is renamed.
            previous = store.load()
            store.save({
                'directory': str(target),
                'timestamp': time.time(),
                'pairs': [{'from_path': str(target / old), 'to_path': str(target / new),
                           'mtime_ns': files[old].st_mtime_ns} for old, new in pairs],
            })
            try:
                _apply_renames(folder, pairs, identities)
            except BaseException:
                store.save(previous)
                raise
            out['undo_available'] = True
            return out
        finally:
            os.close(folder)


# ============================================================================
# Activity snapshot
# ============================================================================

_REDACTED = '[redacted]'
_SECRET = (r'[\w.-]{0,64}(?:token|api[-_]?key|access[-_]?key|private[-_]?key|secret|passw(?:or)?d|passphrase|'
           r'credential|auth(?!or(?!i[sz]))|cookie|bearer)[\w.-]{0,64}')
_SECRET_FLAG = re.compile(rf'--?{_SECRET}', re.I)
_SECRET_VALUE = re.compile(rf'(-{{0,2}}{_SECRET}=)(.+)', re.I | re.S)
_REDACTIONS = (
    # Headers, scheme and all: Authorization: Basic ..., X-Api-Key: ...
    (re.compile(rf'({_SECRET}["\']?\s*:\s*["\']?)(?:(?:basic|bearer|token|digest)\s+)?[^\s"\',;}}]+', re.I), r'\1' + _REDACTED),
    (re.compile(r'\b(bearer|basic)\s+[\w.~+/=-]{6,}', re.I), r'\1 ' + _REDACTED),
    (re.compile(rf'({_SECRET}["\']?=["\']?)[^\s&"\',;}}]+', re.I), r'\1' + _REDACTED),
    (re.compile(rf'(--?{_SECRET}\s+["\']?)(?!-|\[redacted)[^\s"\']+', re.I), r'\1' + _REDACTED),
    (re.compile(r'([?&](?:key|sig|signature|code|sid|session)=)[^\s&"\']+', re.I), r'\1' + _REDACTED),
    (re.compile(r'([a-z][a-z0-9+.-]{0,20}://)[^\s/]+@', re.I), r'\1' + _REDACTED + '@'),
    (re.compile(r'\b(?:sk-[\w-]{8,}|gh[pousr]_\w{10,}|github_pat_\w+|glpat-[\w-]+|xox[abprs]-[\w-]+|'
                r'A(?:KIA|SIA)[0-9A-Z]{12,}|AIza[\w-]{20,}|eyJ[\w-]+\.[\w-]+\.[\w-]*)'), _REDACTED),
)


def redact_command(command: str | list[str]) -> str:
    """Remove credentials from a command line, given as text or as its argument list."""
    argv = [command] if isinstance(command, str) else list(command)
    program = os.path.basename(argv[0]) if argv else ''
    glued = program in ('mysql', 'mysqldump', 'mysqladmin', 'mariadb', 'mariadb-dump', 'sshpass', '7z', '7za', '7zz')
    logins = {'curl': ('-u', '--user', '-U', '--proxy-user'), 'sshpass': ('-p',)}.get(program, ())
    out, hide = [], False
    for index, item in enumerate(argv):
        if hide and not item.startswith('--'):
            out.append(_REDACTED)
            hide = False
            continue
        hide = index > 0 and (bool(_SECRET_FLAG.fullmatch(item)) or item in logins)
        if value := _SECRET_VALUE.fullmatch(item):
            item = value[1] + _REDACTED
        elif glued and index and item.startswith('-p') and len(item) > 2:
            item = '-p' + _REDACTED
        out.append(item)
    text = ' '.join(out)
    for pattern, replacement in _REDACTIONS:
        text = pattern.sub(replacement, text)
    return ''.join(c if c.isprintable() else ' ' for c in _printable(text)).strip()


def _read(path: Path, limit: int = 65536) -> str:
    try:
        with open(path, 'rb') as handle:
            return handle.read(limit).decode('utf-8', 'replace').strip()
    except OSError:
        return ''


def _number(path: Path) -> int | None:
    try:
        return int(_read(path, 64))
    except ValueError:
        return None


def _cpu_ticks(proc: Path) -> tuple[int, int]:
    fields = [int(v) for v in _read(proc / 'stat').split('\n', 1)[0].split()[1:9] if v.isdigit()]
    return (sum(fields), sum(fields[3:5])) if len(fields) >= 5 else (0, 0)


def _cores(proc: Path) -> int:
    """The processors whose ticks make up the first line of stat."""
    return len(re.findall(r'^cpu\d', _read(proc / 'stat'), re.M)) or 1


def _process_ticks(proc: Path) -> dict[tuple[int, str], tuple[str, int, int]]:
    """Map (pid, start time) to name, CPU ticks and resident pages. A reused PID gets a new key."""
    out = {}
    try:
        pids = [p for p in os.listdir(proc) if p.isdigit()]
    except OSError:
        return out
    for pid in pids:
        head, _, tail = _read(proc / pid / 'stat', 4096).rpartition(')')
        fields = tail.split()
        try:
            out[int(pid), fields[19]] = (head.partition('(')[2], int(fields[11]) + int(fields[12]), int(fields[21]))
        except (IndexError, ValueError):
            continue
    return out


def _gpu_rows(sys_root: Path) -> list[dict]:
    rows = []
    for card in sorted((sys_root / 'class/drm').glob('card*')):
        device = card / 'device'
        if not re.fullmatch(r'card\d+', card.name) or not device.is_dir():
            continue
        # Reading the counters would wake a sleeping GPU.
        if _read(device / 'power/runtime_status', 64) == 'suspended':
            rows.append({'card': card.name, 'suspended': True})
            continue
        row = {'busy_percent': _number(device / 'gpu_busy_percent'),
               'vram_used_bytes': _number(device / 'mem_info_vram_used'),
               'vram_total_bytes': _number(device / 'mem_info_vram_total')}
        if any(value is not None for value in row.values()):
            rows.append({'card': card.name, 'suspended': False, **row})
    return rows


def get_activity_snapshot(limit: int = 10, *, query: str = '', proc_root: Path = Path('/proc'),
                          sys_root: Path = Path('/sys'), interval: float = 0.25) -> dict:
    """Measure load, memory, heat, GPUs and the busiest processes. Reads only."""
    if type(limit) is not int or not 1 <= limit <= 25:
        raise ValueError('limit must be a whole number from 1 to 25.')
    needle = _text(query, 'query').strip().casefold()
    proc, sysfs = Path(proc_root), Path(sys_root)

    total, idle = _cpu_ticks(proc)
    earlier = _process_ticks(proc)
    time.sleep(max(0.0, interval))
    later_total, later_idle = _cpu_ticks(proc)
    elapsed = max(0, later_total - total)
    processes = _process_ticks(proc)

    memory = {}
    for line in _read(proc / 'meminfo').splitlines():
        key, _, value = line.partition(':')
        if value.split()[:1] and value.split()[0].isdigit():
            memory[key] = int(value.split()[0]) * 1024
    mem_total, available = memory.get('MemTotal', 0), memory.get('MemAvailable', 0)

    thermal = []
    for zone in sorted((sysfs / 'class/thermal').glob('thermal_zone*')):
        reading = _number(zone / 'temp')
        if reading is not None and -50_000 < reading < 250_000:
            thermal.append({'zone': _read(zone / 'type', 64) or zone.name, 'celsius': round(reading / 1000, 1)})

    page = os.sysconf('SC_PAGE_SIZE')
    cores = _cores(proc)
    rows = []
    for key, (name, ticks, pages) in processes.items():
        spent = max(0, ticks - earlier[key][1]) if key in earlier else 0
        rows.append((min(100.0, 100.0 * spent / elapsed) if elapsed else 0.0, pages * page, key[0], name))
    rows.sort(key=lambda row: (-row[0], -row[1], row[2]))

    top = []
    for cpu, rss, pid, name in rows:
        if len(top) >= limit:
            break
        row = {'pid': pid, 'name': redact_command(name), 'cpu_percent': round(cpu, 1),
               'cpu_core_percent': round(cpu * cores, 1), 'rss_bytes': rss, 'mine': False}
        try:
            row['mine'] = os.stat(proc / str(pid)).st_uid == os.getuid()
        except OSError:
            continue
        # Other people's arguments are not this user's to share.
        if row['mine']:
            argv = [a for a in _read(proc / str(pid) / 'cmdline', 4096).split('\0') if a]
            row['command'] = redact_command(argv)[:200]
        # Match the redacted text, so a filter cannot be used to guess a secret.
        if needle and needle not in f"{row['name']} {row.get('command', '')}".casefold():
            continue
        top.append(row)

    try:
        load = [float(v) for v in _read(proc / 'loadavg', 128).split()[:3]]
    except ValueError:
        load = []
    return {
        'ok': True,
        'load_average': load,
        'cpu_percent': round(100.0 * (1 - max(0, later_idle - idle) / elapsed), 1) if elapsed else 0.0,
        'cpu_threads': os.cpu_count() or 1,
        'units': 'cpu_percent is a share of all cores. In top_processes, cpu_core_percent counts one core in '
                 'full use as 100 and can go above 100.',
        'memory': {
            'total_bytes': mem_total,
            'available_bytes': available,
            'used_bytes': max(0, mem_total - available),
            'swap_total_bytes': memory.get('SwapTotal', 0),
            'swap_used_bytes': max(0, memory.get('SwapTotal', 0) - memory.get('SwapFree', 0)),
        },
        'thermal': thermal,
        'gpus': _gpu_rows(sysfs),
        'process_count': len(processes),
        'top_processes': top,
    }


# ============================================================================
# Store lookups
# ============================================================================

_PACKAGE_NAME = re.compile(r'[a-z0-9][a-z0-9+.-]{0,127}')
_SEARCH_TEXT = re.compile(r'[A-Za-z0-9][A-Za-z0-9 +._-]{0,127}')


def check_package_name(name) -> str:
    """Accept a plain Debian package name only: no option, architecture, version or shell syntax."""
    if not isinstance(name, str) or not _PACKAGE_NAME.fullmatch(name):
        raise ValueError('Give a plain Debian package name, such as gimp.')
    return name


def _apt(command: list[str]) -> str:
    try:
        done = subprocess.run(command, stdin=subprocess.DEVNULL, capture_output=True, timeout=5, check=False,
                              env={'LC_ALL': 'C', 'PATH': '/usr/bin:/bin'})
    except FileNotFoundError:
        raise RuntimeError('APT package metadata is not available on this system.') from None
    except subprocess.TimeoutExpired:
        raise RuntimeError('The package lookup took too long.') from None
    return done.stdout.decode('utf-8', 'replace')


def _package_records(names: list[str]) -> dict[str, dict]:
    """Merge the candidate version from APT with the installed version from dpkg."""
    if not names:
        return {}
    installed = {}
    listing = _apt(['dpkg-query', '-W', '-f=${db:Status-Abbrev}\t${Package}\t${Version}\n', '--', *names])
    for line in listing.splitlines():
        state, _, rest = line.partition('\t')
        name, _, version = rest.partition('\t')
        if state[1:2] == 'i':
            installed[name] = version
    records = {}
    for stanza in _apt(['apt-cache', 'show', '--no-all-versions', '--', *names]).split('\n\n'):
        fields, key = {}, ''
        for line in stanza.splitlines():
            if line.startswith((' ', '\t')):
                fields[key] = fields.get(key, '') + '\n' + ('' if line.strip() == '.' else line[1:])
            else:
                key, _, value = line.partition(':')
                fields[key] = value.strip()
        name = fields.get('Package', '')
        if name not in names or name in records:
            continue
        summary, _, detail = (fields.get('Description-en') or fields.get('Description') or '').partition('\n')
        size, unpacked = fields.get('Size', ''), fields.get('Installed-Size', '')
        records[name] = {
            'package': name,
            'version': fields.get('Version', ''),
            'installed': name in installed,
            'installed_version': installed.get(name, ''),
            'summary': summary,
            'description': detail.strip()[:4000],
            'section': fields.get('Section', ''),
            'size': int(size) if size.isdigit() else None,
            'installed_size': int(unpacked) * 1024 if unpacked.isdigit() else None,
        }
    return records


def search_apt_packages(query: str, limit: int = 20) -> dict:
    """Search names and descriptions in the local APT cache. Best name matches come first."""
    text = query.strip() if isinstance(query, str) else ''
    if not _SEARCH_TEXT.fullmatch(text):
        raise ValueError('Search with plain words, such as image editor.')
    if type(limit) is not int or not 1 <= limit <= 50:
        raise ValueError('limit must be a whole number from 1 to 50.')
    # apt-cache reads each word as a regular expression.
    words = [re.sub(r'([+.])', r'\\\1', word) for word in text.split()]
    names = []
    for line in _apt(['apt-cache', 'search', '--', *words]).splitlines():
        name = line.partition(' - ')[0].strip()
        if _PACKAGE_NAME.fullmatch(name):
            names.append(name)
    wanted = text.casefold().replace(' ', '-')
    names.sort(key=lambda n: (n != wanted, not n.startswith(wanted), wanted not in n, n))
    records = _package_records(names[:limit])
    return {
        'ok': True,
        'query': text,
        'total': len(names),
        'packages': [{k: v for k, v in records[n].items() if k != 'description'} for n in names[:limit] if n in records],
    }


def inspect_apt_package(package: str) -> dict:
    """Read one package's local metadata."""
    name = check_package_name(package)
    record = _package_records([name]).get(name)
    if record is None:
        raise LookupError(f'No package named {name} in the local APT catalog.')
    return {'ok': True, **record}
