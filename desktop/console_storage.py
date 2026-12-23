# SPDX-License-Identifier: GPL-2.0-or-later
"""Private console libraries. Callers validate file names and decoded data."""
from contextlib import contextmanager
import fcntl
import os
import secrets
import stat


@contextmanager
def private_directory(path, kind, *, create=False, nonblocking=False):
    """Pin every path component, including the XDG root. No writes on list."""
    if not path.is_absolute() or '..' in path.parts:
        raise ValueError('Use an absolute XDG state directory.' if kind == 'session' else
                         'Use an absolute XDG configuration directory.')
    flags = os.O_DIRECTORY | os.O_NOFOLLOW
    fd = os.open('/', flags | os.O_PATH)
    try:
        for i, part in enumerate(path.parts[1:], 1):
            if create:
                try:
                    os.mkdir(part, 0o700, dir_fd=fd)
                except FileExistsError:
                    pass
            try:
                # Ancestors may allow traversal without directory listing.
                access = os.O_RDONLY if i == len(path.parts) - 1 else os.O_PATH
                child = os.open(part, flags | access, dir_fd=fd)
            except FileNotFoundError:
                if create:
                    raise
                yield None
                return
            os.close(fd)
            fd = child
        info = os.fstat(fd)
        if info.st_uid != os.getuid() or stat.S_IMODE(info.st_mode) != 0o700:
            raise ValueError(f'The console {kind} folder must be private (0700) and owned by you.')
        # A single short read-modify-write per operation. Release before any
        # confirmation, workflow lookup, command dispatch or user interaction.
        fcntl.flock(fd, fcntl.LOCK_EX | (fcntl.LOCK_NB if nonblocking else 0))
        yield fd
    except OSError:
        raise ValueError(f'Cannot access console {kind}s. Check free space and folder permissions.') from None
    finally:
        os.close(fd)


def names(fd, valid_name, limit, label):
    """List eligible filenames without following links or opening their contents."""
    saved = []
    if fd is not None:
        with os.scandir(fd) as entries:
            for entry in entries:
                if (entry.name.endswith('.json') and valid_name(entry.name[:-5])
                        and entry.is_file(follow_symlinks=False)):
                    saved.append(entry.name[:-5])
                    if len(saved) > limit:
                        raise ValueError(f'Too many files in the {label} folder.')
    return sorted(saved)


def read(fd, name, kind, limit):
    if fd is None:
        return None, None
    try:
        source = os.open(name + '.json', os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=fd)
    except FileNotFoundError:
        return None, None
    with os.fdopen(source, 'rb') as stream:
        info = os.fstat(source)
        if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid()
                or stat.S_IMODE(info.st_mode) != 0o600 or info.st_nlink != 1):
            raise ValueError(f'Use a private {kind} file (0600) owned by you.')
        raw = stream.read(limit + 1)
    return raw, info


def publish(fd, name, raw, *, replace=False):
    """Publish only a complete file. A new recipe cannot replace another writer's file."""
    tmp = '.' + secrets.token_hex(16)
    out = os.open(tmp, os.O_CREAT | os.O_WRONLY | os.O_EXCL, 0o600, dir_fd=fd)
    try:
        with os.fdopen(out, 'wb') as stream:
            stream.write(raw)
        if replace:
            os.replace(tmp, name + '.json', src_dir_fd=fd, dst_dir_fd=fd)
            tmp = None
        else:
            os.link(tmp, name + '.json', src_dir_fd=fd, dst_dir_fd=fd)
    finally:
        if tmp is not None:
            os.unlink(tmp, dir_fd=fd)
