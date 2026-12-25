# SPDX-License-Identifier: GPL-2.0-or-later
"""Small local archives. Treat all member names, types and sizes as untrusted."""
from contextlib import contextmanager
from dataclasses import dataclass
import gzip
import io
import os
from pathlib import Path
import secrets
import shutil
import stat
import struct
import tarfile
import zipfile
import zlib

import console_explorer_ops as ops
from console_attachments import _pinned
from console_storage import file_parent
from terminal_mcp import is_credential_path

FORMATS = ('.zip', '.tar', '.tar.gz')
_LIMIT = 32 * 1024 * 1024
_COUNT = 512
_DEPTH = 16
_CHANGED = 'The selection changed. Refresh and review again.'
_UNSAFE = 'Choose visible, ordinary files and folders without links or private names.'
_INVALID = 'Damaged or unsupported archive. Choose ZIP, TAR or TAR.GZ without passwords or links.'
_LARGE = 'Use Files for archives over 32 MiB, 512 entries or 16 levels.'


@dataclass(frozen=True)
class Member:
    path: Path
    folder: bool
    size: int


@dataclass(frozen=True)
class Archive:
    source: ops.Entry
    members: tuple


@dataclass(frozen=True)
class Review:
    action: str
    destination: Path
    folder_id: tuple
    items: tuple
    members: tuple
    archive: Archive | None = None
    extension: str = ''


def _visible(path):
    if (not ops.visible(path) or is_credential_path(path, Path.home())
            or len(os.fsencode(path.name)) > 255 or '\\' in path.name or ':' in path.name):
        raise ValueError(_UNSAFE)


def _read(item):
    _visible(item.path)
    if item.size > _LIMIT:
        raise ValueError(_LARGE)
    with _pinned(item.path) as (fd, info):
        item.check_info(info)
        with open(f'/proc/self/fd/{fd}', 'rb') as stream:
            data = stream.read(item.size + 1)
        item.check_info(os.fstat(fd))
        if len(data) != item.size:
            raise ValueError(_CHANGED)
        return data


def _format(path):
    for ext in (*FORMATS, '.tgz'):
        if path.name.lower().endswith(ext):
            return ext
    raise ValueError(_INVALID)


def _zip_rows(reader):
    compressed = 0
    for info in reader.infolist():
        compressed += info.compress_size
        if compressed > _LIMIT:
            raise ValueError(_LARGE)
        folder = info.is_dir()
        mode = stat.S_IFMT(info.external_attr >> 16)
        if (info.orig_filename != info.filename or info.flag_bits & 0x61
                or mode not in (0, stat.S_IFDIR if folder else stat.S_IFREG)
                or info.compress_type not in (zipfile.ZIP_STORED, zipfile.ZIP_DEFLATED)):
            raise ValueError(_INVALID)
        yield info, info.filename, folder, info.file_size


class _TarInfo(tarfile.TarInfo):
    def _proc_member(self, reader):
        # tarfile consumes metadata and sparse maps before yielding a row.
        # Reject unbounded metadata, nested extensions and sparse maps here.
        stream = reader.fileobj
        pos = stream.tell()
        stream.seek(self.offset)
        field = stream.read(100)
        stream.seek(pos)
        if field.partition(b'\0')[2].strip(b'\0') or self.size < 0:
            raise ValueError(_INVALID)
        if self.type in (tarfile.XHDTYPE, tarfile.GNUTYPE_LONGNAME):
            if self.size > 8192 or getattr(reader, '_in_extension', False):
                raise ValueError(_INVALID)
            metadata = stream.read(self.size)
            stream.seek(pos)
            if b'GNU.sparse.' in metadata:
                raise ValueError(_INVALID)
            reader._in_extension = True
            try:
                return super()._proc_member(reader)
            finally:
                reader._in_extension = False
        if self.type not in (tarfile.DIRTYPE, tarfile.REGTYPE, tarfile.AREGTYPE):
            raise ValueError(_INVALID)
        return super()._proc_member(reader)


def _tar_rows(reader):
    for index, info in enumerate(reader):
        if index > _COUNT:
            raise ValueError(_LARGE)
        if info.sparse is not None or info.offset_data + info.size > _LIMIT:
            raise ValueError(_INVALID)
        name = info.name.removeprefix('./')
        if info.isdir() and name == '.':
            continue
        yield info, name, info.isdir(), info.size
    # tarfile can return an apparently valid prefix after a damaged header.
    reader.fileobj.seek(reader.offset)
    if reader.fileobj.read(512) != bytes(512):
        raise ValueError(_INVALID)


@contextmanager
def _reader(source):
    ext = _format(source.path)
    raw = _read(source)
    try:
        if ext == '.zip':
            stream = io.BytesIO(raw)
            # ZipFile eagerly constructs every ZipInfo. Bound the central directory
            # itself as well as the advertised count before letting it do that.
            end = zipfile._EndRecData(stream)
            if not end:
                raise ValueError(_INVALID)
            if end[zipfile._ECD_ENTRIES_TOTAL] > _COUNT or end[zipfile._ECD_SIZE] > 1024 * 1024:
                raise ValueError(_LARGE)
            reader = zipfile.ZipFile(stream)
            rows, read = _zip_rows(reader), reader.open
        else:
            if ext != '.tar':
                inflater = zlib.decompressobj(16 + zlib.MAX_WBITS)
                raw = inflater.decompress(raw, _LIMIT + 1)
                if len(raw) > _LIMIT:
                    raise ValueError(_LARGE)
                if not inflater.eof or inflater.unused_data:
                    raise ValueError(_INVALID)
            # Never allow tarfile's automatic compression detection to bypass
            # the expanded byte limit. No extract/extractall or metadata restore.
            reader = tarfile.open(fileobj=io.BytesIO(raw), mode='r:', tarinfo=_TarInfo)
            rows, read = _tar_rows(reader), reader.extractfile
        with reader:
            members, records = {}, {}
            total = 0
            for index, (record, name, folder, length) in enumerate(rows):
                if index >= _COUNT or len(name) > 1024 or length + total > _LIMIT:
                    raise ValueError(_LARGE)
                if folder:
                    name = name.removesuffix('/')
                parts = name.split('/')
                if (any(part in ('', '.', '..') for part in parts) or length < 0
                        or (folder and length) or not name.isprintable()):
                    raise ValueError(_INVALID)
                if len(parts) > _DEPTH:
                    raise ValueError(_LARGE)
                path = Path(name)
                member = Member(path, folder, length)
                if path in records or path in members and members[path] != member:
                    raise ValueError(_INVALID)
                for parent in reversed(path.parents[:-1]):
                    if not members.setdefault(parent, Member(parent, True, 0)).folder:
                        raise ValueError(_INVALID)
                members[path] = member
                records[path] = record
                total += length
                if len(members) > _COUNT:
                    raise ValueError(_LARGE)
            for path in members:
                _visible(source.path.parent/path)
            yield Archive(source, tuple(members.values())), records, read
    except (tarfile.TarError, zipfile.BadZipFile, zipfile.LargeZipFile, zlib.error, EOFError,
            struct.error, UnicodeError, RuntimeError, OverflowError, IndexError) as exc:
        raise ValueError(_INVALID) from exc


def browse(source):
    with _reader(source) as (archive, _, _):
        return archive


def _tree(items):
    if not items or len(items) > ops.BATCH_LIMIT:
        raise ValueError('Select up to 64 items in one folder.')
    base = items[0].path.parent
    if any(item.path.parent != base for item in items) or len(set(items)) != len(items):
        raise ValueError('Select items in one folder.')
    pending = list(items)
    total = 0
    members = []
    for item in pending:
        path = item.path
        relative = path.relative_to(base)
        _visible(path)
        if item.identity[0] != items[0].identity[0] or not (item.folder or stat.S_ISREG(item.mode)):
            raise ValueError(_UNSAFE)
        total += 0 if item.folder else item.size
        if len(relative.parts) > _DEPTH or total > _LIMIT:
            raise ValueError(_LARGE)
        members.append(Member(relative, item.folder, 0 if item.folder else item.size))
        if item.folder:
            with file_parent(path/'entry') as (fd, _):
                item.check_info(os.fstat(fd))
                # Never silently omit private files, special files or links.
                children = list(ops._entries(path, fd, _COUNT + 1 - len(pending)))
                if len(children) + len(pending) > _COUNT:
                    raise ValueError(_LARGE)
                if None in children:
                    raise ValueError(_UNSAFE)
                pending.extend(sorted(children, key=lambda child: child.path.name))
        else:
            with _pinned(path) as (_, info):
                item.check_info(info)
    return tuple(pending), tuple(members)


def _destination(base, stem, suffix=''):
    with file_parent(base/'entry') as (fd, identity):
        for i in range(1, 101):
            name = stem + (f' ({i})' if i > 1 else '') + suffix
            _visible(base/name)
            if ops._vacant(fd, name):
                return base/name, identity
    raise ValueError('Too many matching names. Choose another folder in Files.')


def compress(items, extension='.zip'):
    if extension not in FORMATS:
        raise ValueError(_INVALID)
    entries, members = _tree(items)
    first = items[0].path
    stem = first.name if len(items) == 1 else 'Archive'
    dest, identity = _destination(first.parent, stem, extension)
    return Review('Compress', dest, identity, entries, members, extension=extension)


def extract(archive, selected=None):
    source = archive.source
    _visible(source.path)
    with _pinned(source.path) as (_, info):
        source.check_info(info)
    members = archive.members
    if selected is not None:
        members = tuple(m for m in members if m.path.is_relative_to(selected))
        if not members or members[0].path != selected:
            raise ValueError(_CHANGED)
    roots = {m.path.parts[0] for m in members}
    if selected is None and len(roots) > 1 and '__MACOSX' in roots:
        roots.remove('__MACOSX')
        members = tuple(m for m in members if m.path.parts[0] != '__MACOSX')
    root = selected or (Path(next(iter(roots))) if len(roots) == 1 else None)
    stem = root.name if root else source.path.name[:-len(_format(source.path))]
    suffix = root.suffix if root and not members[0].folder else ''
    dest, identity = _destination(source.path.parent, stem.removesuffix(suffix), suffix)
    for member in members:
        _visible(dest/member.path.relative_to(root) if root else dest/member.path)
    return Review('Extract', dest, identity, (source,), members, archive)


def _pack(review):
    result = io.BytesIO()
    use_zip = review.extension == '.zip'
    writer = (zipfile.ZipFile(result, 'w', zipfile.ZIP_DEFLATED, compresslevel=1) if use_zip else
              tarfile.open(fileobj=result, mode='w'))
    with writer:
        for item, member in zip(review.items, review.members):
            data = b'' if item.folder else _read(item)
            if use_zip:
                writer.writestr(str(member.path) + ('/' if item.folder else ''), data)
            else:
                info = tarfile.TarInfo(str(member.path))
                info.type = tarfile.DIRTYPE if item.folder else tarfile.REGTYPE
                info.mode = 0o700 if item.folder else 0o600
                info.size = len(data)
                writer.addfile(info, io.BytesIO(data))
    raw = result.getvalue()
    if review.extension == '.tar.gz' and len(raw) <= _LIMIT:
        raw = gzip.compress(raw, compresslevel=1)
    if len(raw) > _LIMIT:
        raise ValueError(_LARGE)
    return raw


@contextmanager
def _stage(parent):
    name = '.lumen-' + secrets.token_hex(16)
    os.mkdir(name, 0o700, dir_fd=parent)
    fd = os.open(name, os.O_PATH | os.O_NOFOLLOW | os.O_DIRECTORY, dir_fd=parent)
    info = os.fstat(fd)
    try:
        if info.st_uid != os.getuid() or info.st_mode & 0o777 != 0o700:
            raise ValueError('Choose a folder that supports private staging.')
        yield fd
    finally:
        try:
            if info.st_uid == os.getuid() and os.path.samestat(
                    info, os.stat(name, dir_fd=parent, follow_symlinks=False)):
                shutil.rmtree(name, dir_fd=parent)
        finally:
            os.close(fd)


def _unpack(review, stage):
    with _reader(review.archive.source) as (archive, records, read):
        if archive != review.archive:
            raise ValueError(_CHANGED)
        members = review.members
        root = members[0].path if members and all(
            m.path.is_relative_to(members[0].path) for m in members) else None
        if not root:
            os.mkdir('result', 0o700, dir_fd=stage)
        for member in members:
            path = Path('result')/(member.path.relative_to(root) if root else member.path)
            _visible(review.destination/path.relative_to('result'))
            fd = os.dup(stage)
            try:
                for part in path.parts[:-1]:
                    child = os.open(part, os.O_DIRECTORY | os.O_NOFOLLOW | os.O_PATH, dir_fd=fd)
                    os.close(fd)
                    fd = child
                if member.folder:
                    os.mkdir(path.name, 0o700, dir_fd=fd)
                    continue
                with read(records[member.path]) as stream:
                    data = stream.read(member.size + 1)
                if len(data) != member.size:
                    raise ValueError(_INVALID)
                out = os.open(path.name, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600, dir_fd=fd)
                with os.fdopen(out, 'wb') as target:
                    target.write(data)
            finally:
                os.close(fd)


def apply(review, check):
    """Stage the entire result and recheck before publishing the reviewed name once."""
    dest = review.destination
    _visible(dest)
    with file_parent(dest) as (parent, identity):
        if identity != review.folder_id or not ops._vacant(parent, dest.name):
            raise ValueError('Destination changed. Review again.')
        space = os.fstatvfs(parent)
        if space.f_bavail * space.f_frsize < sum(m.size + space.f_frsize for m in review.members):
            raise ValueError('Free up space in the destination folder first.')
        roots = tuple(i for i in review.items if i.path.parent == dest.parent)
        if not review.archive and _tree(roots) != (review.items, review.members):
            raise ValueError(_CHANGED)
        with _stage(parent) as stage:
            if review.archive:
                _unpack(review, stage)
            else:
                data = _pack(review)
                with os.fdopen(os.open('result', os.O_WRONLY | os.O_CREAT | os.O_EXCL,
                                       0o600, dir_fd=stage), 'wb') as stream:
                    stream.write(data)
            # The privacy probe may wait on the shell. Check identities again
            # after it returns, immediately before the no-replace publication.
            check()
            if _tree(roots)[0] != review.items:
                raise ValueError(_CHANGED)
            with file_parent(dest) as (_, current):
                if current != identity:
                    raise ValueError(_CHANGED)
                ops._rename(stage, 'result', parent, dest.name)
