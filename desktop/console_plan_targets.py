# SPDX-License-Identifier: GPL-2.0-or-later
"""Resolve plan targets using read-only catalogs. Never execute the proposal."""
from pathlib import Path
import re

import console_refs
import console_workflows as workflows


def _one(matches, kind, hint):
    if not matches:
        raise ValueError(f'No matching {kind}. {hint}')
    if len(matches) > 1:
        choices = ' · '.join(label for _, label in matches[:4])
        raise ValueError(f'Multiple matches for {kind}. Choose one · {choices}')
    return matches[0][0]


def _named(names, key):
    return [(name, name) for name in names if name.casefold() == key.casefold()]


def _document(target):
    path = Path(target)
    hint = 'Enter the path to a .txt or .md file.'
    if '/' in target:
        if path.suffix.casefold() not in ('.txt', '.md') or '..' in path.parts:
            raise ValueError(hint)
        if target.startswith('~/'):
            path = Path.home() / path.relative_to('~')
        # Keep the original path intact for the shell's regular-file and
        # symlink checks. Do not resolve links or open the document here.
        return str(path.absolute())
    key = target.casefold()
    matches = [(value, value) for value in console_refs.paths(documents=True)
               if key in (Path(value).name.casefold(), Path(value).stem.casefold())]
    return _one(matches, 'document', hint)


def _device(topic, target, fetch):
    bluetooth = topic == 'bluetooth'
    rows = fetch([topic])['devices' if bluetooth else 'outputs']
    key = target.casefold()
    exact, partial = [], []
    for row in rows:
        token = row['target']
        label = row['name' if bluetooth else 'label']
        if not token:
            continue
        choice = (token, f'{label} ({token})')
        if key == token.casefold():
            exact.append(choice)
        elif not key.startswith('@'):
            if key == label.casefold() or (not bluetooth and key == row.get('id', '').casefold()):
                exact.append(choice)
            elif bluetooth and key in label.casefold():
                partial.append(choice)
    return _one(exact or partial, 'Bluetooth device' if bluetooth else 'audio output',
                f'Choose an ID from /{topic}.')


def _validate(argv):
    if not isinstance(argv, list) or not 1 <= len(argv) <= 3 or not all(
            isinstance(v, str) and v.strip() and v.isprintable() and not v.startswith('-') for v in argv):
        raise ValueError('Unsupported step or arguments. Use one action without flags or control characters.')


def _single(argv, fetch):
    _validate(argv)
    match argv:
        case ['open', name]:
            key = name.removeprefix('@').casefold()
            matches = [('@' + a['id'], f"{a['name']} (@{a['id']})") for a in fetch(['apps'])['apps']
                       if key == a['id'].casefold() or (not name.startswith('@') and key == a['name'].casefold())]
            return ['open', _one(matches, 'app', 'Choose an app from /apps.')]
        case ['workspace', 'switch', target]:
            desks = fetch(['workspace'])['workspaces']
            matches = _named((d['name'] for d in desks), target)
            if not matches:
                matches = [(d['name'], d['name']) for d in desks if str(d['number']) == target]
            return ['workspace', 'switch', _one(matches, 'workspace', 'Choose a name from /workspace.')]
        case ['notes', target]:
            return ['notes', _document(target)]
        case ['audio', 'use', target] | ['bluetooth', 'connect' | 'disconnect', target]:
            return [argv[0], argv[1], _device(argv[0], target, fetch)]
        case ['theme', 'dark' | 'light' | 'auto'] | ['quiet', 'on' | 'off'] | ['audio', 'mute' | 'unmute']:
            return argv.copy()
        case ['widgets', 'enable' | 'on']:
            return ['widgets', 'enable']
        case ['widgets', 'disable' | 'off']:
            return ['widgets', 'disable']
        case ['widgets', 'peek']:
            return argv.copy()
        case ['quiet', duration]:
            if re.fullmatch(r'[1-9][0-9]{0,3}[mh]', duration) and int(duration[:-1]) <= (
                    24 if duration.endswith('h') else 1440):
                return argv.copy()
            raise ValueError('Choose on, off or a quiet period up to 24 hours, such as 30m or 2h.')
        case ['audio', 'volume', level]:
            if re.fullmatch(r'100|[1-9]?[0-9]', level):
                return argv.copy()
            raise ValueError('Choose a volume from 0 to 100.')
        case ['power', 'awake', value]:
            if value in ('off', 'on', '30m', '1h', '2h', 'agents'):
                return argv.copy()
            raise ValueError('Choose on, off, agents, 30m, 1h or 2h for Keep Awake.')
        case ['power', 'profile', 'power-saver' | 'balanced' | 'performance'] | ['power', 'saver', 'on' | 'off']:
            return argv.copy()
        case ['power', 'profile', _]:
            raise ValueError('Choose power-saver, balanced or performance.')
        case ['power', 'brightness', level]:
            if re.fullmatch(r'100|[1-9][0-9]?', level):
                return argv.copy()
            raise ValueError('Choose a brightness from 1 to 100.')
        case ['power', 'keep-unlocked', _]:
            # Never let a saved or generated plan weaken the screen lock.
            raise ValueError('Keep Unlocked needs its own review. Remove this step and use /power keep-unlocked.')
        case _:
            raise ValueError('Unsupported plan step. Edit it or remove it before running.')


def resolve(argv, fetch):
    """Expand one intent to concrete actions, including a frozen copy of a named workflow."""
    match argv:
        case ['scene', 'apply', name]:
            _validate(argv)
            matches = _named(fetch(['scene'])['scenes'], name)
            if matches:
                return [['scene', 'apply', _one(matches, 'scene', '')]]
            kind = 'scene or workflow'
        case ['run', name]:
            _validate(argv)
            kind = 'workflow'
        case _:
            return [_single(argv, fetch)]

    selected = _one(_named(workflows.names(), name), kind, 'Check /scene and /workflow list.')
    result = []
    for step in workflows.load(selected):
        # The recorder also accepts multi-app opens. Split them for separate
        # review and progress. Never recursively expand workflow invocations.
        if step[0] == 'open':
            result.extend(_single(['open', app], fetch) for app in step[1:])
        else:
            result.append(_single(step, fetch))
    return result
