# SPDX-License-Identifier: GPL-2.0-or-later
"""Parameterized desktop plans. Only a reviewed Planner may run their steps."""
from contextlib import contextmanager
import json
import os
from pathlib import Path
import re
import secrets
import shlex
import stat

import console_plans as plans
import console_storage as storage
import console_widgets
import console_workflows as workflows

_LIMIT = 64
_BYTES = 65536
_EXISTS = 'A recipe already has this name. Choose another.'
_CHANGED = 'The recipe changed. Review it again.'
_FIELDS = {
    ('open',): 'app', ('workspace', 'switch'): 'workspace', ('scene', 'apply'): 'scene',
    ('theme',): 'theme', ('quiet',): 'duration', ('audio', 'volume'): 'volume',
    ('audio', 'use'): 'output', ('bluetooth', 'connect'): 'device',
    ('bluetooth', 'disconnect'): 'device', ('power', 'awake'): 'duration',
    ('power', 'profile'): 'profile', ('power', 'brightness'): 'brightness',
}
_LITERAL = (('audio', 'mute'), ('audio', 'unmute'), ('power', 'saver', 'on'), ('power', 'saver', 'off'),
            *(('widgets', word) for word in (*console_widgets.VISIBILITY, 'peek')))
# The English parser needs concrete values for these settings. Compare two
# parses so a literal "30m" elsewhere in the request cannot become a variable.
_PROBES = {'{duration}': ('30m', '1h'), '{volume}': ('20', '40'), '{theme}': ('light', 'dark'),
           '{brightness}': ('20', '40'), '{profile}': ('balanced', 'performance')}


def _english(text):
    if not any(key in text for key in _PROBES):
        return plans.parse(text)

    def parse(index):
        request = text
        for key, pair in _PROBES.items():
            request = request.replace(key, pair[index])
        return plans.parse(request)

    steps, alternate = parse(0), parse(1)
    error = 'Use {duration}, {volume}, {theme}, {brightness} or {profile} as a complete setting value.'
    if len(steps) != len(alternate):
        raise ValueError(error)
    for step, other in zip(steps, alternate):
        if step == other:
            continue
        field = '{' + _FIELDS.get(tuple(step[:-1]), '') + '}'
        if step[:-1] != other[:-1] or _PROBES.get(field) != (step[-1], other[-1]):
            raise ValueError(error)
        step[-1] = field
    for key in _PROBES:
        if text.count(key) != sum(step[-1] == key for step in steps):
            raise ValueError(error)
    return steps


def _parse(parts):
    if not parts or sum(map(len, parts)) + len(parts) - 1 > 4096:
        raise ValueError('Describe the recipe in up to 4096 characters.')
    if len(parts) > 1 and parts[0].startswith('/') and ' ' not in parts[0]:
        return [[parts[0][1:], *parts[1:]]]
    text = ' '.join(parts)
    if not all(ch.isprintable() or ch == '\n' for ch in text):
        raise ValueError('Use printable recipe steps, one per line.')
    lines = [line.strip() for line in text.split('\n') if line.strip()]
    if any(line.startswith('/') for line in lines):
        if not all(line.startswith('/') for line in lines):
            raise ValueError('Use English or one slash command per line.')
        return [plans.edit(line)[0] for line in lines]
    return _english('; '.join(lines))


def _validate(steps):
    """Recognize the same restricted shapes on save, load and after binding."""
    if not isinstance(steps, list) or not 1 <= len(steps) <= plans.MAX_STEPS:
        raise ValueError(f'Use between 1 and {plans.MAX_STEPS} recipe steps.')
    params = []
    for i, step in enumerate(steps, 1):
        if (not isinstance(step, (list, tuple)) or len(step) not in (2, 3)
                or not all(isinstance(v, str) and v.isprintable() and v == v.strip()
                           and 1 <= len(v) <= 128 and not v.startswith('-') for v in step)):
            raise ValueError(f'Step {i} needs a desktop command with short printable arguments.')
        if tuple(step) in _LITERAL:
            continue
        field = _FIELDS.get(tuple(step[:-1]))
        if not field:
            raise ValueError(f'Step {i} cannot be saved. Use apps, workspaces, scenes, theme, quiet, audio, power, widgets or Bluetooth.')
        value = step[-1]
        if value == '{' + field + '}':
            if field not in params:
                params.append(field)
        elif '{' in value or '}' in value:
            raise ValueError(f'Step {i} needs a literal value or {{{field}}}.')
        elif field in ('theme', 'volume', 'duration', 'brightness', 'profile'):
            # These validators are pure and never look up live targets.
            plans.resolve(list(step), None)
        elif field in ('device', 'output') and value.startswith('@'):
            raise ValueError(f'Step {i} uses a device ID. Use a device name or {{{field}}}.')
        elif re.search(r'[/\\|;$<>\x60]', value):
            raise ValueError(f'Step {i} needs a name without paths or command separators.')
    return params


def _bind(steps, params, args):
    values = {}
    for arg in args:
        key, sep, value = arg.partition('=')
        if not sep or key not in params or key in values or not value or '{' in value or '}' in value:
            raise ValueError('Give each recipe parameter once as name=value.')
        if key == 'duration' and value in ('on', 'off', 'agents'):
            raise ValueError('Use a duration such as 30m or 1h.')
        values[key] = value
    missing = [key + '=' for key in params if key not in values]
    if missing:
        raise ValueError('Supply values for ' + ' '.join(missing))
    # Never parse bound text. A name containing spaces remains one argument.
    result = [row.copy() for row in steps]
    for row in result:
        if row[-1].startswith('{'):
            row[-1] = values[row[-1][1:-1]]
    _validate(result)
    return result


def _directory(create=False):
    base = Path(os.getenv('XDG_CONFIG_HOME') or Path.home()/'.config')
    return storage.private_directory(base/'lumenstep'/'recipes', 'recipe', create=create)


def _names(fd):
    return storage.names(fd, workflows._NAME.fullmatch, _LIMIT, 'recipe')


def names():
    with _directory() as fd:
        return _names(fd)


def _load(fd, name):
    workflows.location(name)  # Same filename rules as recorded workflows.
    raw, info = storage.read(fd, name, 'recipe', _BYTES)
    if raw is None:
        raise ValueError('No such recipe. Use /recipe list.')
    try:
        if len(raw) <= _BYTES:
            steps = json.loads(raw)
            params = _validate(steps)
            return steps, params, (info.st_dev, info.st_ino, info.st_ctime_ns, raw)
    except (ValueError, RecursionError):
        pass
    raise ValueError('Unsupported or damaged recipe. No commands were loaded.')


def parameters(name):
    with _directory() as fd:
        return _load(fd, name)[1]


def _preview(name, steps, params):
    lines = [f'Recipe · {name}', *workflows.preview(steps)]
    if params:
        lines.append('Parameters · ' + '  '.join(key + '=' for key in params))
    return dict(name=name, lines=lines, parameters=params, actions=[])


def _run_action(name):
    return [('/recipe run ' + shlex.quote(name), 'Prepare a plan')]


def save_draft(name, commands):
    """Freeze the reviewed draft independently of further edits to the plan."""
    workflows.location(name)
    params = _validate(commands)
    raw = json.dumps(commands, ensure_ascii=False).encode()
    if len(raw) > _BYTES:
        raise ValueError('Recipe too large.')
    if name in names():
        raise ValueError(_EXISTS)

    def save():
        with _directory(create=True) as fd:
            if len(_names(fd)) >= _LIMIT:
                raise ValueError(f'Up to {_LIMIT} recipes. Remove one first.')
            try:
                storage.publish(fd, name, raw)
            except FileExistsError:
                raise ValueError(_EXISTS) from None
        return dict(name=name, lines=[f'Saved recipe {name}.'], actions=_run_action(name))

    data = _preview(name, commands, params)
    data['lines'].append('Save these steps locally. No desktop actions will run.')
    return dict(data, confirm='Save recipe', apply=save)


def handle(args):
    """Prepare an edit or a plan without writing anything or dispatching any action."""
    match args:
        case [] | ['list']:
            saved = names()
            return dict(recipes=saved, lines=saved or ['No recipes. Use /recipe save NAME REQUEST.'],
                        actions=[('/recipe show ' + shlex.quote(n), 'Inspect recipe') for n in saved])
        case ['import', path] | ['import', path, _]:
            return _import(path, args[2] if len(args) == 3 else None)
        case ['export', name, path]:
            return _export(name, path)
        case ['save', name, *parts]:
            return save_draft(name, _parse(parts))
        case ['run', name, *_] | ['show' | 'remove', name]:
            with _directory() as fd:
                steps, params, identity = _load(fd, name)
        case _:
            raise ValueError('Use /recipe list, save NAME REQUEST, show NAME, run NAME [key=value…], import FILE [NAME], export NAME FILE or remove NAME.')

    if args[0] == 'run':
        commands = _bind(steps, params, args[2:])
        return dict(name=name, commands=commands, parameters=params, actions=[],
                    lines=[f'Recipe · {name} · Preview only', *workflows.preview(commands)])
    data = _preview(name, steps, params)
    if args[0] == 'show':
        return dict(data, actions=_run_action(name))

    def remove():
        with _directory() as fd:
            if _load(fd, name)[2] != identity:
                raise ValueError(_CHANGED)
            os.unlink(name + '.json', dir_fd=fd)
        return dict(removed=name, lines=[f'Removed recipe {name}.'], actions=[])

    data['lines'].append('Permanently remove this saved recipe. Completed actions stay in effect.')
    return dict(data, confirm='Remove recipe', apply=remove)


def _path(value):
    if (not value.isprintable() or '://' in value or value.startswith(('file:', '//'))
            or value.startswith('~') and not value.startswith('~/')):
        raise ValueError('Choose one local recipe file.')
    path = Path(value).expanduser().absolute()
    if '..' in path.parts or not path.name.endswith(('.lumenrecipe', '.lumenrecipe.json')):
        raise ValueError('Choose a local .lumenrecipe file without parent traversal.')
    return path


@contextmanager
def _parent(path):
    fd = os.open('/', os.O_DIRECTORY | os.O_PATH)
    try:
        for part in path.parts[1:-1]:
            child = os.open(part, os.O_DIRECTORY | os.O_PATH | os.O_NOFOLLOW, dir_fd=fd)
            os.close(fd)
            fd = child
        info = os.fstat(fd)
        yield fd, (info.st_dev, info.st_ino)
    except OSError:
        raise ValueError('Check the local recipe path and permissions. Links are unsupported.') from None
    finally:
        os.close(fd)


def _read_file(path):
    with _parent(path) as (fd, _):
        source = os.open(path.name, os.O_PATH | os.O_NOFOLLOW, dir_fd=fd)
        try:
            info = os.fstat(source)
            if (not stat.S_ISREG(info.st_mode) or info.st_nlink != 1
                    or not 0 < info.st_size <= _BYTES):
                raise ValueError('Choose a regular recipe file up to 64 KiB without links.')
            with open(f'/proc/self/fd/{source}', 'rb') as stream:
                raw = stream.read(_BYTES + 1)
            if len(raw) != info.st_size or info.st_ctime_ns != os.fstat(source).st_ctime_ns:
                raise ValueError(_CHANGED)
            return raw, info.st_dev, info.st_ino, info.st_ctime_ns
        finally:
            os.close(source)


def _unique_fields(pairs):
    obj = dict(pairs)
    if len(obj) != len(pairs):
        raise ValueError('Duplicate recipe fields.')
    return obj


def _import(value, name):
    path = _path(value)
    original = _read_file(path)
    try:
        data = json.loads(original[0].decode('utf-8'), object_pairs_hook=_unique_fields)
        if (not isinstance(data, dict) or set(data) != {'format', 'name', 'steps'}
                or data['format'] != 'lumen-recipe-1' or not isinstance(data['name'], str)):
            raise ValueError
        workflows.location(data['name'])
        _validate(data['steps'])
    except (ValueError, RecursionError):
        raise ValueError('Invalid recipe file. Check the format, name and supported steps.') from None

    review = save_draft(data['name'] if name is None else name, data['steps'])
    save = review['apply']

    def accept():
        if _read_file(path) != original:
            raise ValueError(_CHANGED)
        return save()

    review['lines'].insert(0, f'Import from {path}')
    return dict(review, confirm='Import recipe', apply=accept)


def _export(name, value):
    path = _path(value)
    with _directory() as fd:
        steps, params, original = _load(fd, name)
    raw = json.dumps(dict(format='lumen-recipe-1', name=name, steps=steps),
                     ensure_ascii=False, indent=2).encode() + b'\n'
    if len(raw) > _BYTES:
        raise ValueError('Recipe file exceeds 64 KiB.')
    with _parent(path) as (fd, parent):
        try:
            os.stat(path.name, dir_fd=fd, follow_symlinks=False)
        except FileNotFoundError:
            pass
        else:
            raise ValueError('File already exists. Choose a new filename.')

    def write():
        with _directory() as fd:
            if _load(fd, name)[2] != original:
                raise ValueError(_CHANGED)
        with _parent(path) as (fd, current):
            if current != parent:
                raise ValueError('The destination folder changed. Review it again.')
            temp = '.' + secrets.token_hex(16)
            out = os.open(temp, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600, dir_fd=fd)
            try:
                with os.fdopen(out, 'wb') as stream:
                    stream.write(raw)
                os.link(temp, path.name, src_dir_fd=fd, dst_dir_fd=fd)
            except FileExistsError:
                raise ValueError('File already exists. Choose a new filename.') from None
            finally:
                os.unlink(temp, dir_fd=fd)
        return dict(lines=[f'Exported recipe to {path}.'], actions=[])

    review = _preview(name, steps, params)
    review['lines'].extend([f'Export to {path}', 'The file includes these names and values. Nothing will run.'])
    return dict(review, confirm='Export recipe', apply=write)
