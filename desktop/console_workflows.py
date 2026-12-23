# SPDX-License-Identifier: GPL-2.0-or-later
"""A workflow is a bounded list of reviewed desktop actions, never shell input."""
import json
import os
from pathlib import Path
import re
import shlex
import tempfile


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
    return False


def folder():
    return Path(os.getenv('XDG_CONFIG_HOME') or Path.home()/'.config')/'lumenstep'/'workflows'


def location(name):
    if not re.fullmatch(r'[\w-][\w -]{0,47}', name) or name != name.strip():
        raise ValueError('Use a name of up to 48 letters, numbers, spaces, underscores or dashes.')
    return folder()/(name + '.json')


def names():
    return sorted(f.stem for f in folder().glob('*.json') if f.is_file() and not f.is_symlink())


def save(name, steps):
    path = location(name)
    if not 1 <= len(steps) <= 32 or not all(map(recordable, steps)):
        raise ValueError('Record between 1 and 32 supported desktop actions.')
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(mode='w', dir=path.parent) as tmp:
        json.dump(steps, tmp, ensure_ascii=False)
        tmp.flush()
        try:
            os.link(tmp.name, path)
        except FileExistsError:
            raise ValueError('A workflow already has this name. Choose another.') from None


def load(name):
    path = location(name)
    if not path.is_file() or path.is_symlink() or path.stat().st_size > 262144:
        raise ValueError('Workflow unavailable. Use /run to list saved workflows.')
    try:
        steps = json.loads(path.read_bytes())
        if isinstance(steps, list) and 1 <= len(steps) <= 32 and all(map(recordable, steps)):
            return steps
    except (ValueError, RecursionError):
        pass
    raise ValueError('Unsupported workflow. No commands were run.')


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
