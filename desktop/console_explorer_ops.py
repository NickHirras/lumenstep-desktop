# SPDX-License-Identifier: GPL-2.0-or-later
"""Bounded local file operations for the console. Never replace or delete a user file."""
from contextlib import contextmanager
import ctypes
from dataclasses import dataclass
from datetime import datetime
import errno
from itertools import islice
import os
from pathlib import Path
import stat
import subprocess
from urllib.parse import quote

from console_attachments import file_identity, _pinned, safe_path
from console_storage import file_parent, private_directory

LIST_LIMIT = 4096
SIZE_LIMIT = 512
BATCH_LIMIT = 64
COPY_LIMIT = 64 * 1024 * 1024
_CHANGED = 'File changed. Refresh and review again.'
_COLLISION = 'Name already in use. Choose another name or folder.'


def _trash():
    return Path(os.getenv('XDG_DATA_HOME') or Path.home()/'.local/share')/'Trash'


def visible(path):
    if not safe_path(path) or len(str(path)) > 1024:
        return False
    home = Path.home()
    private = (home/'GNUstep/Library', home/'LumenStep/Mail', home/'Mailboxes', _trash())
    if os.getenv('LUMEN_MAIL_LOCAL_DIR'):
        private += (Path(os.environ['LUMEN_MAIL_LOCAL_DIR']),)
    return not any(path.is_relative_to(root) for root in private)


def location(text, base):
    path = Path(text).expanduser()
    if not path.is_absolute():
        path = base / path
    if not text or not visible(path):
        raise ValueError('Choose a visible local folder without parent traversal.')
    return path


@dataclass(frozen=True)
class Entry:
    path: Path
    identity: tuple
    mode: int
    size: int
    modified_ns: int

    @property
    def folder(self):
        return stat.S_ISDIR(self.mode)

    def check_info(self, info):
        # Coarse clocks can give consecutive writes the same ctime.
        if (self.identity != file_identity(info) or self.mode != info.st_mode or self.size != info.st_size
                or self.modified_ns != info.st_mtime_ns or (not self.folder and info.st_nlink != 1)):
            raise ValueError(_CHANGED)

    def check(self, fd):
        self.check_info(os.stat(self.path.name, dir_fd=fd, follow_symlinks=False))


def _entries(folder, fd, limit):
    # Count even filtered entries towards the work limit. The parent is O_PATH.
    with os.scandir(f'/proc/self/fd/{fd}') as entries:
        for raw in islice(entries, limit):
            path = folder / raw.name
            if not visible(path):
                yield None
                continue
            try:
                info = raw.stat(follow_symlinks=False)
            except OSError:
                yield None
                continue
            if stat.S_ISDIR(info.st_mode) or (stat.S_ISREG(info.st_mode) and info.st_nlink == 1):
                yield Entry(path, file_identity(info), info.st_mode, info.st_size, info.st_mtime_ns)
            else:
                yield None


def listing(folder):
    if not visible(folder):
        raise ValueError('Choose a visible local folder.')
    with file_parent(folder/'entry') as (fd, _):
        rows = list(_entries(folder, fd, LIST_LIMIT + 1))
    items = sorted(filter(None, rows[:LIST_LIMIT]), key=lambda e: (not e.folder, e.path.name.casefold()))
    return items, len(rows) > LIST_LIMIT


def measure(folder):
    """Sum visible file sizes without reading contents or descending into links or other volumes."""
    pending = [folder]
    count = total = visited = 0
    partial = False
    while pending:
        current = pending.pop()
        try:
            with file_parent(current.path/'entry') as (fd, _):
                if file_identity(os.fstat(fd)) != current.identity:
                    raise ValueError(_CHANGED)
                for item in _entries(current.path, fd, SIZE_LIMIT - visited + 1):
                    visited += 1
                    if visited > SIZE_LIMIT:
                        return total, count, True
                    if item is None or item.identity[0] != folder.identity[0]:
                        partial = True
                    elif item.folder:
                        pending.append(item)
                    else:
                        count += 1
                        total += item.size
        except ValueError:
            if current == folder:
                raise
            partial = True
    return total, count, partial


def open_document(path, identity=None):
    """Launch the associated app only after an explicit Open on a checked document."""
    path = Path(path)
    if not visible(path) or os.getenv('LUMEN_MCP_SESSION_TOKEN'):
        raise ValueError('Choose a visible document in your desktop session.')
    with _pinned(path) as (_, info):
        if identity is not None and identity != file_identity(info):
            raise ValueError(_CHANGED)
        if info.st_mode & 0o111 or path.suffix.casefold() in ('.desktop', '.appimage'):
            raise ValueError('Choose a document. Use Files to inspect launchers or programs.')
        try:
            subprocess.run(['/usr/bin/gio', 'open', '--', str(path)], check=True, timeout=5,
                           stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        except (OSError, subprocess.SubprocessError):
            raise ValueError('Could not open the document. Check the default app in Files.') from None


@dataclass(frozen=True)
class Review:
    action: str
    items: tuple
    destination: Path
    names: tuple
    folder_id: tuple


def _vacant(fd, name):
    try:
        os.stat(name, dir_fd=fd, follow_symlinks=False)
    except FileNotFoundError:
        return True
    return False


@contextmanager
def _trash_dirs(create):
    # Use the same home Trash and .trashinfo format as Files. A plain gio trash
    # can overwrite an orphaned entry if its matching .trashinfo disappeared.
    with private_directory(_trash(), 'Trash', create=create, nonblocking=True) as root, \
            private_directory(_trash()/'files', 'Trash', create=create, nonblocking=True) as files, \
            private_directory(_trash()/'info', 'Trash', create=create, nonblocking=True) as info:
        ids = tuple(file_identity(os.fstat(fd))[:2] if fd is not None else None for fd in (root, files, info))
        yield files, info, ids


def prepare(action, items, text=''):
    items = tuple(items)
    if not items or len(items) > BATCH_LIMIT or any(item.folder for item in items):
        raise ValueError(f'Choose 1–{BATCH_LIMIT} files. Manage folders in Files.')
    base = items[0].path.parent
    names = tuple(item.path.name for item in items)
    if any(item.path.parent != base or not visible(item.path) for item in items):
        raise ValueError('Choose visible files in one folder.')
    for item in items:
        with _pinned(item.path) as (_, info):
            item.check_info(info)
    if action == 'Trash':
        with _trash_dirs(False) as (_, _, ids):
            return Review(action, items, _trash(), names, ids)
    if action == 'Rename':
        if len(items) != 1 or not text.strip() or '/' in text or text in ('.', '..'):
            raise ValueError('Enter one new filename without slashes.')
        destination, names = base, (text,)
    elif action in ('Copy', 'Move'):
        if action == 'Copy' and sum(i.size for i in items) > COPY_LIMIT:
            raise ValueError('Copy up to 64 MiB at once or use Files.')
        destination = location(text, base)
    else:
        raise ValueError('Unknown file action.')
    with file_parent(destination/'entry') as (fd, identity):
        for item, name in zip(items, names):
            if not visible(destination/name) or len(os.fsencode(name)) > 255:
                raise ValueError('Choose a shorter, visible name outside private folders.')
            if action != 'Copy' and identity[0] != item.identity[0]:
                raise ValueError('Use Files to move between drives.')
            if not _vacant(fd, name):
                raise ValueError(_COLLISION)
        return Review(action, items, destination, names, identity)


def _rename(source, old, dest, new):
    rename = ctypes.CDLL(None, use_errno=True).renameat2
    if rename(source, os.fsencode(old), dest, os.fsencode(new), 1):  # RENAME_NOREPLACE
        error = ctypes.get_errno()
        if error == errno.EEXIST:
            raise ValueError(_COLLISION)
        raise ValueError('Could not move the file. Check permissions and the destination drive.')


def _copy(item, dest, name):
    # Never expose a partial file or need to unlink a user-visible name on failure.
    with _pinned(item.path) as (fd, info):
        item.check_info(info)
        with open(f'/proc/self/fd/{fd}', 'rb') as source, \
                os.fdopen(os.open('.', os.O_TMPFILE | os.O_WRONLY, 0o600, dir_fd=dest), 'wb') as out:
            remaining = info.st_size
            while remaining:
                block = source.read(min(remaining, 1024 * 1024))
                if not block:
                    raise ValueError(_CHANGED)
                out.write(block)
                remaining -= len(block)
            out.flush()
            os.fsync(out.fileno())
            item.check_info(os.fstat(fd))
            os.link(f'/proc/self/fd/{out.fileno()}', name, dst_dir_fd=dest, follow_symlinks=True)


def _to_trash(item, source, files, info):
    path = quote(str(item.path))
    data = f'[Trash Info]\nPath={path}\nDeletionDate={datetime.now():%Y-%m-%dT%H:%M:%S}\n'
    for i in range(1000):
        name = item.path.name if not i else f'{i}.{item.path.name}'
        record = name + '.trashinfo'
        if not _vacant(files, name):
            continue
        try:
            fd = os.open(record, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600, dir_fd=info)
        except FileExistsError:
            continue
        try:
            with os.fdopen(fd, 'w') as stream:
                stream.write(data)
                stream.flush()
                os.fsync(stream.fileno())
            item.check(source)
            _rename(source, item.path.name, files, name)
        except (OSError, ValueError):
            os.unlink(record, dir_fd=info)
            raise
        return
    raise ValueError('Trash has too many entries of that name. Use Files.')


@contextmanager
def _destination(review):
    if review.action == 'Trash':
        if review.destination != _trash():
            raise ValueError('Trash changed. Review again.')
        # Check the old directories before creating any missing children.
        with _trash_dirs(False) as (_, _, ids):
            if ids != review.folder_id:
                raise ValueError('Trash changed. Review again.')
        with _trash_dirs(True) as (dest, info, ids):
            if any(old and old != new for old, new in zip(review.folder_id, ids)):
                raise ValueError('Trash changed. Review again.')
            yield dest, info
    else:
        with file_parent(review.destination/'entry') as (dest, identity):
            if identity != review.folder_id:
                raise ValueError('Destination changed. Review again.')
            if any(not _vacant(dest, name) for name in review.names):
                raise ValueError(_COLLISION)
            yield dest, None


def apply(review):
    """Preflight the entire set, then stop at the first failure, preserving completed work."""
    done = 0
    try:
        with file_parent(review.items[0].path) as (source, _):
            for item in review.items:
                item.check(source)
            with _destination(review) as (dest, info):
                for item, name in zip(review.items, review.names):
                    item.check(source)
                    if review.action == 'Copy':
                        _copy(item, dest, name)
                    elif review.action == 'Trash':
                        _to_trash(item, source, dest, info)
                    else:
                        _rename(source, item.path.name, dest, name)
                    done += 1
    except (OSError, ValueError) as exc:
        raise ValueError(f'{done}/{len(review.items)} complete · {exc}') from None
    return done
