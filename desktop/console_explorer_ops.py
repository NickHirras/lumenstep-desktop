# SPDX-License-Identifier: GPL-2.0-or-later
"""Bounded local file operations for the console. Never replace or delete a user file."""
from contextlib import contextmanager
import ctypes
from dataclasses import dataclass, replace
from datetime import datetime
import errno
from itertools import islice
import os
from pathlib import Path
import secrets
import stat
import subprocess
from urllib.parse import quote, unquote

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


def listing(folder, *, expected=None, with_identity=False):
    if not visible(folder):
        raise ValueError('Choose a visible local folder.')
    with file_parent(folder/'entry') as (fd, identity):
        if expected and identity != expected:
            raise ValueError('Folder changed. Refresh and open it again.')
        rows = list(_entries(folder, fd, LIST_LIMIT + 1))
    items = sorted(filter(None, rows[:LIST_LIMIT]), key=lambda e: (not e.folder, e.path.name.casefold()))
    result = items, len(rows) > LIST_LIMIT
    return (*result, identity) if with_identity else result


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
    create: bool = False
    conflicts: tuple = ()
    skipped: tuple = ()
    source_id: tuple = ()


@dataclass(frozen=True)
class Trashed(Entry):
    original: Path
    deleted: str
    record_id: tuple


@dataclass(frozen=True)
class Conflict:
    index: int
    existing: Entry
    alternative: str


class Collision(ValueError):
    def __init__(self, proposal):
        super().__init__(_COLLISION)
        self.proposal = proposal


def resolve(proposal, skip):
    """Keep the frozen numbered names, omitting only explicitly skipped conflicts."""
    alternatives = {c.index: c.alternative for c in proposal.conflicts}
    if not set(skip) <= alternatives.keys():
        raise ValueError('Choose a name conflict.')
    keep = [i for i in range(len(proposal.items)) if i not in skip]
    if not keep:
        return None
    return replace(proposal, items=tuple(proposal.items[i] for i in keep),
                   names=tuple(alternatives.get(i, proposal.names[i]) for i in keep),
                   skipped=tuple(proposal.items[i] for i in sorted(skip)))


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


def _entry(fd, path):
    info = os.stat(path.name, dir_fd=fd, follow_symlinks=False)
    return Entry(path, file_identity(info), info.st_mode, info.st_size, info.st_mtime_ns)


def _trashed(files, info, name):
    """Treat .trashinfo as untrusted. Never open a linked file, FIFO or device for data."""
    path = _trash()/'files'/name
    if not safe_path(Path('/Trash')/name):
        raise ValueError('Unavailable name in Trash.')
    item = _entry(files, path)
    if not stat.S_ISREG(item.mode):
        raise ValueError('Use Files for folders.')
    item.check(files)
    record = name + '.trashinfo'
    fd = os.open(record, os.O_PATH | os.O_NOFOLLOW, dir_fd=info)
    try:
        metadata = os.fstat(fd)
        if (not stat.S_ISREG(metadata.st_mode) or metadata.st_uid != os.getuid()
                or metadata.st_nlink != 1 or metadata.st_size > 16384):
            raise ValueError('Invalid Trash record.')
        with open(f'/proc/self/fd/{fd}', 'rb') as stream:
            data = stream.read(16385)
        record_id = file_identity(metadata)
        if len(data) != metadata.st_size or record_id != file_identity(os.fstat(fd)):
            raise ValueError(_CHANGED)
    finally:
        os.close(fd)
    lines = data.decode().splitlines()
    if not lines or lines[0] != '[Trash Info]':
        raise ValueError('Invalid Trash record.')
    fields = {}
    for line in lines[1:]:
        key, _, value = line.partition('=')
        if key in fields:
            raise ValueError('Ambiguous Trash record.')
        fields[key] = value
    original = Path(unquote(fields.get('Path', ''), errors='strict'))
    deleted = datetime.strptime(fields.get('DeletionDate', ''), '%Y-%m-%dT%H:%M:%S')
    if not original.name or not visible(original):
        raise ValueError('Unavailable original location.')
    return Trashed(path, item.identity, item.mode, item.size, item.modified_ns,
                   original, deleted.isoformat(' '), record_id)


def trash_listing():
    items = []
    limited = False
    with _trash_dirs(False) as (files, info, _):
        if files is None or info is None:
            return [], False
        with os.scandir(info) as records:
            for i, record in enumerate(islice(records, LIST_LIMIT+1)):
                if i == LIST_LIMIT:
                    limited = True
                    break
                name = record.name.removesuffix('.trashinfo')
                if not name or name == record.name:
                    continue
                try:
                    items.append(_trashed(files, info, name))
                except (OSError, ValueError):
                    continue
    return sorted(items, key=lambda item: item.deleted, reverse=True), limited


def _valid_name(folder, name):
    if (not isinstance(name, str) or not name.strip() or '/' in name or len(os.fsencode(name)) > 255
            or name in ('.', '..') or not visible(folder/name)):
        raise ValueError('Choose a visible filename without slashes, up to 255 bytes.')


def _batch_names(items, pattern):
    if not pattern.strip() or not any(token in pattern for token in ('{n}', '{name}')):
        raise ValueError('Include {n} for the number or {name} for the original stem.')
    return tuple(pattern.replace('{n}', str(i).zfill(2)).replace('{ext}', item.path.suffix)
                 .replace('{name}', item.path.stem) for i, item in enumerate(items, 1))


def _conflicts(fd, review):
    taken = set(review.names)
    for index, name in enumerate(review.names):
        if _vacant(fd, name):
            continue
        path = review.destination/name
        existing = _entry(fd, path)
        for n in range(2, 1002):
            candidate = f'{path.stem} ({n}){path.suffix}'
            if candidate not in taken and _vacant(fd, candidate):
                _valid_name(review.destination, candidate)
                taken.add(candidate)
                yield Conflict(index, existing, candidate)
                break
        else:
            raise ValueError('Too many files with this name. Choose another name.')


def prepare_move(items, subfolder):
    """Review a move into one new direct child. Cause no writes before apply."""
    return prepare('Move', items, subfolder, create=True)


def prepare(action, items, text='', *, names=None, create=False, expected_parent=None):
    items = tuple(items)
    if (not items or len(items) > BATCH_LIMIT or any(item.folder for item in items)
            or len({item.path for item in items}) != len(items)):
        raise ValueError(f'Choose 1–{BATCH_LIMIT} files. Manage folders in Files.')
    base = items[0].path.parent
    if any(item.path.parent != base for item in items):
        raise ValueError('Choose files in one folder.')
    if action == 'Restore':
        with _trash_dirs(False) as (files, info, ids):
            _check_trash(items, files, info)
        source_id = ids
        if not text and any(i.original.parent != items[0].original.parent for i in items):
            raise ValueError('Restore files from one original folder or choose Restore To.')
        destination = location(text, items[0].original.parent) if text else items[0].original.parent
        names = tuple(item.original.name for item in items)
    else:
        with file_parent(items[0].path) as (_, source_id):
            for item in items:
                if not visible(item.path):
                    raise ValueError('Choose visible files.')
                with _pinned(item.path) as (_, info):
                    item.check_info(info)
        if names is None:
            if action == 'Rename':
                names = (text,) if len(items) == 1 else _batch_names(items, text)
            else:
                names = tuple(item.path.name for item in items)
        if action == 'Trash':
            with _trash_dirs(False) as (_, _, ids):
                return Review(action, items, _trash(), names, ids, source_id=source_id)
        if action == 'Rename':
            destination = base
        elif action in ('Copy', 'Move'):
            if action == 'Copy' and sum(i.size for i in items) > COPY_LIMIT:
                raise ValueError('Copy up to 64 MiB at once or use Files.')
            if create:
                _valid_name(base, text)
                destination = base/text
            else:
                destination = location(text, base)
        else:
            raise ValueError('Unknown file action.')
    if len(names) != len(items) or len(set(names)) != len(names):
        raise ValueError('Choose unique names. Include {n} to number the files.')
    with file_parent((base if create else destination)/'entry') as (fd, identity):
        if expected_parent and identity != expected_parent:
            raise ValueError('Destination folder changed. Refresh and review again.')
        if create and (action != 'Move' or not _vacant(fd, text)):
            raise ValueError(_COLLISION)
        for item, name in zip(items, names):
            _valid_name(destination, name)
            if action != 'Copy' and identity[0] != item.identity[0]:
                raise ValueError('Use Files to move between drives.')
            if action != 'Copy' and destination/name == item.path:
                raise ValueError('Choose a different name or folder.')
        review = Review(action, items, destination, tuple(names), identity, create, source_id=source_id)
        conflicts = () if create else tuple(_conflicts(fd, review))
        if conflicts:
            raise Collision(replace(review, conflicts=conflicts))
        return review


def _check_trash(items, files, info):
    if files is None or info is None or any(
            not isinstance(item, Trashed) or _trashed(files, info, item.path.name) != item
            for item in items):
        raise ValueError('Trash changed. Refresh and review again.')


def inverse(review, completed):
    """Prepare only confirmed results, using their post-operation identities."""
    if review.action in ('Copy', 'Restore'):
        return prepare('Trash', completed)
    if review.action == 'Trash':
        return prepare('Restore', completed, expected_parent=review.source_id)
    original = review.items[:len(completed)]
    return prepare(review.action, completed, str(original[0].path.parent),
                   names=tuple(item.path.name for item in original), expected_parent=review.source_id)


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
            return file_identity(os.fstat(out.fileno()))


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
        return name
    raise ValueError('Trash has too many entries of that name. Use Files.')


@contextmanager
def _source(review):
    if review.action == 'Restore':
        with _trash_dirs(False) as (source, info, ids):
            if ids != review.source_id:
                raise ValueError('Trash changed. Review again.')
            _check_trash(review.items, source, info)
            yield source, info
    else:
        with file_parent(review.items[0].path) as (source, identity):
            if identity != review.source_id:
                raise ValueError('Source folder changed. Review again.')
            for item in review.items:
                item.check(source)
            yield source, None


@contextmanager
def _destination(review):
    if review.action == 'Trash':
        if review.destination != _trash():
            raise ValueError('Trash changed. Review again.')
        with _trash_dirs(False) as (_, _, ids):
            if ids != review.folder_id:
                raise ValueError('Trash changed. Review again.')
        with _trash_dirs(True) as (dest, info, ids):
            if any(old and old != new for old, new in zip(review.folder_id, ids)):
                raise ValueError('Trash changed. Review again.')
            yield dest, info
        return
    if review.create:
        with file_parent(review.destination) as (parent, identity):
            if identity != review.folder_id:
                raise ValueError('Destination changed. Review again.')
            # Pin the new directory before publishing its predictable name.
            # A racing name or symlink must never become our destination.
            stage = '.' + secrets.token_hex(16)
            os.mkdir(stage, 0o700, dir_fd=parent)
            try:
                dest = os.open(stage, os.O_PATH | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=parent)
                try:
                    _rename(parent, stage, parent, review.destination.name)
                    stage = None
                    yield dest, None
                finally:
                    os.close(dest)
            finally:
                if stage:
                    os.rmdir(stage, dir_fd=parent)
        return
    with file_parent(review.destination/'entry') as (dest, identity):
        if identity != review.folder_id:
            raise ValueError('Destination changed. Review again.')
        for conflict in review.conflicts:
            if _entry(dest, conflict.existing.path) != conflict.existing:
                raise ValueError('Name conflict changed. Review again.')
        if any(not _vacant(dest, name) for name in review.names):
            raise ValueError(_COLLISION)
        yield dest, None


def apply(review, completed=None):
    """Preflight the entire set. Pass a list to retain verified results even on partial failure."""
    done = 0
    try:
        with _source(review) as (source, records), _destination(review) as (dest, info):
            for item, name in zip(review.items, review.names):
                item.check(source)
                expected = item.identity
                if review.action == 'Copy':
                    expected = _copy(item, dest, name)
                elif review.action == 'Trash':
                    name = _to_trash(item, source, dest, info)
                else:
                    if records is not None:
                        _check_trash([item], source, records)
                    _rename(source, item.path.name, dest, name)
                done += 1
                if completed is not None:
                    result = (_trashed(dest, info, name) if info is not None else
                              _entry(dest, review.destination/name))
                    # A rename updates ctime. Compare all the other identity fields.
                    if result.identity[:2]+result.identity[3:] != expected[:2]+expected[3:]:
                        raise ValueError('Result changed. Cannot undo this file.')
                    completed.append(result)
                if records is not None:
                    record = item.path.name + '.trashinfo'
                    if file_identity(os.stat(record, dir_fd=records, follow_symlinks=False)) != item.record_id:
                        raise ValueError('Restored file. Trash record changed and was kept.')
                    os.unlink(record, dir_fd=records)
    except (OSError, ValueError) as exc:
        raise ValueError(f'{done}/{len(review.items)} complete · {exc}') from None
    return done
