# SPDX-License-Identifier: GPL-2.0-or-later
"""Private references to existing console resources. A desk contains no command language."""
import json
import os
from pathlib import Path
import re

import console_sessions as sessions
import console_storage as storage
import console_tabs as tabs
import console_workflows as workflows
from console_recall import public_path

LIMIT = 32
BYTES = 8192
TIMERS = ('2h', '30m', '1h', '4h')
CHANGED = 'This desk changed. Open it again with /desk list.'
_NAME = re.compile(r'[\w][\w -]{0,46}[\w-]|\w')


def valid_name(name):
    return name not in ('list', 'save', 'remove') and _NAME.fullmatch(name)


def check_name(name):
    if not valid_name(name):
        raise ValueError('Choose a desk name of up to 48 letters, numbers, spaces, underscores or dashes.')


def _directory(create=False):
    base = Path(os.getenv('XDG_STATE_HOME') or Path.home()/'.local/state')
    return storage.private_directory(base/'lumenstep'/'console-desks', 'desk', create=create)


def names():
    with _directory() as fd:
        return storage.names(fd, valid_name, LIMIT, 'desks')


def _valid(data):
    if not isinstance(data, dict) or type(data.get('version')) is not int or data['version'] != 1:
        return False
    parts = data.get('parts')
    if not isinstance(parts, dict) or not parts:
        return False
    fields = {'version', 'parts'}
    for key, value in parts.items():
        if not isinstance(value, str) or not value.strip() or not value.isprintable():
            return False
        match key:
            case 'session' if sessions._name(value):
                fields.add('session_id')
                if not isinstance(data.get('session_id'), str) or not re.fullmatch('[0-9a-f]{32}', data['session_id']):
                    return False
            case 'project' if public_path(Path(value), Path.home()) and str(Path(value)) == value:
                fields.add('project_id')
                ident = data.get('project_id')
                if not isinstance(ident, list) or len(ident) != 2 or not all(type(i) is int and i >= 0 for i in ident):
                    return False
            case 'tabs' if tabs._NAME.fullmatch(value):
                pass
            case 'scene' if value == value.strip() and not value.startswith('-') and len(value.encode()) <= 32:
                pass
            case 'chat' if sessions._THREAD.fullmatch(value):
                pass
            case 'workflow' if workflows._NAME.fullmatch(value) and not value.startswith('-'):
                pass
            case 'quiet' if value in TIMERS:
                pass
            case _:
                return False
    return set(data) == fields


def save(name, data):
    check_name(name)
    if not _valid(data):
        raise ValueError('Check the selected desk items.')
    raw = json.dumps(data, ensure_ascii=False).encode()
    if len(raw) > BYTES:
        raise ValueError('Desk too large.')
    with _directory(True) as fd:
        if storage.read(fd, name, 'desk', BYTES)[0] is not None:
            raise ValueError('Desk already exists. Choose a new name.')
        if len(storage.names(fd, valid_name, LIMIT, 'desks')) >= LIMIT:
            raise ValueError('Remove a desk first. You can save up to 32.')
        storage.publish(fd, name, raw)


def _read(fd, name):
    raw, info = storage.read(fd, name, 'desk', BYTES)
    if raw is None:
        raise ValueError('No such desk. Check /desk list.')
    return raw, (info.st_dev, info.st_ino, info.st_ctime_ns)


def load(name):
    check_name(name)
    with _directory() as fd:
        raw, identity = _read(fd, name)
    try:
        if len(raw) <= BYTES and _valid(data := json.loads(raw)):
            return data, identity
    except (ValueError, RecursionError):
        pass
    raise ValueError('This desk is damaged or unsupported. Use /desk remove NAME to forget it.')


def removal(name):
    """Allow removal of a damaged desk without interpreting its contents."""
    check_name(name)
    with _directory() as fd:
        original = _read(fd, name)

    def remove():
        with _directory() as fd:
            if _read(fd, name) != original:
                raise ValueError(CHANGED)
            os.unlink(name + '.json', dir_fd=fd)

    return remove
