# SPDX-License-Identifier: GPL-2.0-or-later
"""A workflow is a bounded list of reviewed desktop actions, never shell input."""
from contextlib import contextmanager
import ctypes
import errno
import fcntl
import hashlib
from itertools import islice
import json
import os
from pathlib import Path
import re
import secrets
import shlex
import stat

_MAX_BYTES = 262144
_NAME = re.compile(r'[\w-](?:[\w -]{0,46}[\w-])?')
_CHANGED = 'The workflow changed. Review it again.'


def recordable(step):
    if not isinstance(step, list) or not step or not all(
            isinstance(v, str) and v and v.isprintable() and len(v) <= 128 for v in step):
        return False
    match step:
        case ['open', _, *_] if len(step) <= 10 and not step[1].startswith('-'):
            return True
        case ['theme' | 'quiet', _] | ['settings', 'set', _, _] | ['settings', 'open', _]:
            return True
        case ['workspace', 'switch', name] if not name.removeprefix('@').isdecimal():
            return True
        case ['audio', 'volume' | 'use', _] | ['audio', 'mute' | 'unmute']:
            return True
        case ['widgets', 'enable' | 'on' | 'disable' | 'off' | 'peek']:
            return True
    return False


def folder():
    return Path(os.getenv('XDG_CONFIG_HOME') or Path.home()/'.config')/'lumenstep'/'workflows'


def location(name):
    if not _NAME.fullmatch(name):
        raise ValueError('Use a name of up to 48 letters, numbers, spaces, underscores or dashes.')
    return folder()/(name + '.json')


@contextmanager
def _library(*, writing=False):
    # Pin the directory for the whole operation. Serialize competing Lumen
    # writers only during dispatch, never while a review is open.
    try:
        directory = os.open(folder(), os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    except NotADirectoryError:
        raise ValueError('Use a regular directory for saved workflows.') from None
    try:
        info = os.fstat(directory)
        if info.st_uid != os.getuid() or info.st_mode & 0o022:
            raise ValueError('Use a workflow directory writable only by its owner.')
        if writing:
            try:
                fcntl.flock(directory, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                raise ValueError('Another workflow change is in progress. Try again.') from None
        yield directory
    finally:
        os.close(directory)


def names(*, limit=None):
    try:
        with _library() as directory, os.scandir(directory) as entries:
            return sorted(entry.name[:-5] for entry in islice(entries, limit)
                          if entry.name.endswith('.json') and _NAME.fullmatch(entry.name[:-5])
                          and entry.is_file(follow_symlinks=False))
    except FileNotFoundError:
        return []


def _rename(directory, source, target):
    # Linux renameat2(RENAME_NOREPLACE) publishes a complete file atomically,
    # even if another application has just claimed the destination.
    rename = ctypes.CDLL(None, use_errno=True).renameat2
    if rename(directory, os.fsencode(source), directory, os.fsencode(target), 1):
        error = ctypes.get_errno()
        if error == errno.EEXIST:
            raise ValueError('A workflow already has this name. Choose another.')
        raise OSError(error, os.strerror(error), target)


def _valid(steps):
    return isinstance(steps, list) and 1 <= len(steps) <= 32 and all(map(recordable, steps))


def save(name, steps):
    path = location(name)
    if not _valid(steps):
        raise ValueError('Record between 1 and 32 supported desktop actions.')
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with _library(writing=True) as directory:
        _publish(directory, path.name, steps)


def _publish(directory, filename, steps, original=None):
    temp = '.' + secrets.token_hex(16)
    fd = os.open(temp, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600, dir_fd=directory)
    try:
        with os.fdopen(fd, 'w', encoding='utf-8') as stream:
            json.dump(steps, stream, ensure_ascii=False)
        if original is None:
            _rename(directory, temp, filename)
        else:
            _check_original(directory, filename, original)
            os.replace(temp, filename, src_dir_fd=directory, dst_dir_fd=directory)
    except BaseException:
        os.unlink(temp, dir_fd=directory)
        raise


def _read(directory, filename):
    try:
        fd = os.open(filename, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=directory)
        with os.fdopen(fd, 'rb') as stream:
            info = os.fstat(fd)
            if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_size > _MAX_BYTES:
                raise ValueError('Expected a workflow file owned by this user, up to 256 KiB.')
            raw = stream.read(_MAX_BYTES + 1)
    except OSError:
        raise ValueError('Workflow unavailable. Use /workflow list to see saved workflows.') from None
    try:
        steps = json.loads(raw)
        if len(raw) <= _MAX_BYTES and _valid(steps):
            return steps, raw, info
    except (ValueError, RecursionError):
        pass
    raise ValueError('Unsupported workflow. No commands were run.')


def snapshot(name):
    """Keep the file identity and exact bytes for review, without holding its lock."""
    filename = location(name).name
    try:
        with _library() as directory:
            steps, raw, info = _read(directory, filename)
            return steps, (_identity(info), raw)
    except FileNotFoundError:
        raise ValueError('No saved workflows. Use /record NAME to create one.') from None


def load(name):
    return snapshot(name)[0]


def save_edits(name, steps, original):
    """Publish visual edits only over the exact recording the editor opened."""
    if original is None:
        return save(name, steps)
    filename = location(name).name
    if not _valid(steps):
        raise ValueError('Keep between 1 and 32 supported desktop actions.')
    with _library(writing=True) as directory:
        _, raw, info = _read(directory, filename)
        if (_identity(info), raw) != original:
            raise ValueError(_CHANGED)
        _publish(directory, filename, steps, info)


def _identity(info):
    return info.st_dev, info.st_ino, info.st_ctime_ns, info.st_mtime_ns, info.st_size


def _check_original(directory, filename, info):
    current = os.stat(filename, dir_fd=directory, follow_symlinks=False)
    if _identity(current) != _identity(info):
        raise ValueError(_CHANGED)


def _index(value, limit):
    if not re.fullmatch(r'[1-9][0-9]?', value) or int(value) > limit:
        raise ValueError(f'Choose a step number from 1 to {limit}.')
    return int(value) - 1


def _edit(command, steps):
    """Edit the in-memory copy. The destination is the final one-based position."""
    match command:
        case ['insert', _, index, verb, *args]:
            if len(steps) >= 32:
                raise ValueError('A workflow can have up to 32 steps. Delete a step first.')
            step = [verb, *args]
            if not recordable(step):
                raise ValueError('Insert a supported desktop action with its arguments.')
            steps.insert(_index(index, len(steps) + 1), step)
            return f'Insert step {index}'
        case ['delete', _, index]:
            source = _index(index, len(steps))
            if len(steps) == 1:
                raise ValueError('Keep at least one step or use workflow remove NAME.')
            return f'Delete step {index} · /{shlex.join(steps.pop(source))}'
        case ['move', _, source, target]:
            start = _index(source, len(steps))
            end = _index(target, len(steps))
            if start == end:
                raise ValueError('Choose a different destination step.')
            steps.insert(end, steps.pop(start))
            return f'Move step {source} to {target}'
        case _:
            raise ValueError('Use workflow insert NAME INDEX VERB ARG…, delete NAME INDEX or move NAME FROM TO.')


def handle(args):
    """Inspect or change saved workflows without dispatching their actions."""
    dry_run = False
    expected = None
    match args:
        case [] | ['list']:
            saved = names()
            return dict(lines=saved or ['No saved workflows. Use /record NAME to create one.'], workflows=saved)
        case ['show', name]:
            steps = load(name)
            return dict(name=name, steps=steps, lines=[f'Workflow · {name}', *preview(steps)])
        case ['rename', name, new]:
            target = location(new).name
        case ['remove' | 'insert' | 'delete' | 'move', name, *rest]:
            if rest[-1:] == ['--dry-run']:
                dry_run = True
                args = args[:-1]
            elif rest[-2:-1] == ['--revision']:
                expected = args[-1]
                args = args[:-2]
            if '--revision' in args[2:] or '--dry-run' in args[2:] or (args[0] == 'remove' and len(args) != 2):
                raise ValueError('End the workflow command with --dry-run or --revision REV.')
        case _:
            raise ValueError('Use workflow list, show, rename, insert, delete, move or remove.')

    filename = location(name).name
    try:
        with _library(writing=not dry_run) as directory:
            steps, raw, info = _read(directory, filename)
            if dry_run or expected is not None:
                # Bind the exact edit as well as the file. Even an identical
                # replacement is a different workflow.
                key = json.dumps([args, _identity(info)]).encode()
                revision = hashlib.sha256(key + raw).hexdigest()
                if expected is not None and expected != revision:
                    raise ValueError(_CHANGED)
            if args[0] == 'rename':
                _check_original(directory, filename, info)
                _rename(directory, filename, target)
                return dict(name=new, previous_name=name, lines=[f'Renamed {name} to {new}.'])
            if args[0] == 'remove':
                if dry_run:
                    return dict(name=name, steps=steps, revision=revision,
                                lines=[f'Remove saved workflow · {name}', *preview(steps),
                                       'This removes the recording. Completed actions remain in effect.'])
                _check_original(directory, filename, info)
                os.unlink(filename, dir_fd=directory)
                return dict(removed=name, lines=[f'Removed workflow {name}.'])
            change = _edit(args, steps)
            if dry_run:
                return dict(name=name, steps=steps, revision=revision,
                            lines=[f'{change} · {name}', 'Resulting workflow', *preview(steps)])
            _publish(directory, filename, steps, info)
            return dict(name=name, steps=steps, lines=[f'Updated workflow {name}.', *preview(steps)])
    except FileNotFoundError:
        raise ValueError('Workflow unavailable. Use /workflow list to see saved workflows.') from None


def preview(steps):
    return [f'{i:2}   /{shlex.join(step)}' for i, step in enumerate(steps, 1)]


def apply(steps, execute):
    completed = []
    for i, step in enumerate(steps):
        try:
            if not recordable(step):
                raise ValueError('Unsupported action.')
            completed.extend(execute(step)['lines'])
        except (OSError, RuntimeError, ValueError) as exc:
            raise RuntimeError(f'Completed {i} of {len(steps)} actions. Stopped at {shlex.join(step)} · {exc}') from exc
    return {'lines': completed, 'completed': len(steps)}
