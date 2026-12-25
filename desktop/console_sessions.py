# SPDX-License-Identifier: GPL-2.0-or-later
"""Opt-in console recall. Never persist raw input, output, or chat messages."""
from contextlib import contextmanager
import json
import os
from pathlib import Path
import re
import secrets
import shlex

import console_local
import console_services
import console_storage as storage
import console_workflows as workflows

_LIMIT = 32
_HISTORY = 100
_SAVED = 16
_BYTES = 65536
_LINE = 128
_NAME = re.compile(r'[\w-](?:[\w -]{0,46}[\w-])?')
_THREAD = re.compile(r't-[0-9a-f]{8}')
_WIDGET = re.compile(r'[A-Za-z0-9_][A-Za-z0-9_.-]{0,63}')
_CHANGED = 'The session changed. Open it again with /session NAME.'
_INVALID = 'This session is damaged or unsupported. No commands were loaded.'

# Enumerate entire commands. A permitted verb with just one extra argument
# (a device, filter, window ID, path, etc.) must never pass this boundary.
# _query lists the only exceptions, a widget ID and the path of a widget to validate.
_QUERIES = {
    (verb,) for verb in ('status', 'apps', 'windows', 'workspace', 'scene', 'audio',
                        'network', 'power', 'bluetooth', 'displays', 'privacy', 'settings',
                        'theme', 'notifications', 'quiet', 'jobs', 'doctor', 'packages',
                        'recover', 'dev', 'workflow', 'run', 'help', 'widgets')
} | {
    (verb, 'list') for verb in ('windows', 'workspace', 'scene', 'dev', 'workflow', 'widgets')
} | {
    (verb, topic) for verb in ('doctor', 'explain') for topic in console_local.TOPICS
} | {
    ('settings', 'get', key) for key in console_services.KEYS
} | {('audio', 'input'), ('capture', 'status'), ('capture', 'outputs')}

_COMMANDS = _QUERIES | {
    ('theme', mode) for mode in ('light', 'dark', 'auto')
} | {
    ('quiet', mode) for mode in ('on', 'off', '30m', '1h', '2h')
} | {
    ('watch', topic) for topic in ('status', 'jobs', 'windows', 'workspace', 'audio',
                                  'network', 'power', 'bluetooth', 'displays', 'privacy', 'notifications')
} | {('audio', 'mute'), ('audio', 'unmute')}


def _query(argv):
    """Whether these exact words only read. Two widget queries also keep their argument."""
    if tuple(argv) in _QUERIES:
        return True
    match argv:
        case ['widgets', 'show', wid]:
            return bool(_WIDGET.fullmatch(wid))
        case ['widgets', 'validate', path]:
            return bool(path.strip()) and path.isprintable() and not path.startswith('-')
    return False


def safe_command(argv):
    """Canonical prompt text for the in-memory and persisted recall lists."""
    if argv and all(isinstance(word, str) for word in argv) and (tuple(argv) in _COMMANDS or _query(argv)):
        line = '/' + shlex.join(argv)
        # A longer line would make the whole saved session unreadable.
        return line if len(line) <= _LINE else ''
    return ''


def _valid_item(line, field):
    if not isinstance(line, str) or not line.startswith('/') or len(line) > _LINE:
        return False
    argv = shlex.split(line[1:])
    if field == 'pins' and len(argv) == 2 and argv[0] == 'run':
        return bool(_NAME.fullmatch(argv[1])) and line == '/' + shlex.join(argv)
    return line == safe_command(argv) and (field != 'bookmarks' or _query(argv))


_COUNTS = {'status': ('windows', 'activities'), 'jobs': ('activities',), 'windows': ('windows',),
           'apps': ('apps',), 'workspace': ('workspaces',), 'packages': ('packages',), 'widgets': ('widgets',),
           'doctor': ('checks', 'unavailable'), 'explain': ('checks', 'unavailable')}


def snapshot(argv, result):
    """Reduce a successful query immediately, before holding it for /bookmark."""
    if not argv or not _query(argv) or not isinstance(result, dict):
        return {}
    counts = {}
    for field in _COUNTS.get(argv[0], ()):
        source = {'activities': 'job_count', 'windows': 'window_count'}.get(field, field)
        value = result.get(source, result.get(field))
        if isinstance(value, list):
            value = len(value)
        if field in ('checks', 'unavailable') and isinstance(checks := result.get('checks'), dict):
            value = len(checks) if field == 'checks' else sum(
                isinstance(check, dict) and check.get('unavailable') is True for check in checks.values())
        if type(value) is int and 0 <= value <= 999999:
            counts[field] = value
    return counts


def _summary(counts):
    return ' · '.join(f'{key.capitalize()} {value}' for key, value in counts.items()) or 'Run for current results'


def _empty():
    return dict(history=[], pins=[], bookmarks={}, thread='', identity=secrets.token_hex(16))


def _valid(data):
    if not isinstance(data, dict) or set(data) != {'history', 'pins', 'bookmarks', 'thread', 'identity'}:
        return False
    if not isinstance(data['identity'], str) or not re.fullmatch('[a-f0-9]{32}', data['identity']):
        return False
    if data['thread'] != '' and not (isinstance(data['thread'], str) and _THREAD.fullmatch(data['thread'])):
        return False
    for field, limit in (('history', _HISTORY), ('pins', _SAVED), ('bookmarks', _SAVED)):
        items = data[field]
        if not isinstance(items, dict if field == 'bookmarks' else list) or len(items) > limit:
            return False
        for line in items:
            if not _valid_item(line, field):
                return False
            if field == 'bookmarks':
                counts = items[line]
                if (not isinstance(counts, dict) or any(type(v) is not int for v in counts.values())
                        or snapshot(shlex.split(line[1:]), counts) != counts):
                    return False
    return True


def _directory(create=False):
    base = Path(os.environ.get('XDG_STATE_HOME') or Path.home()/'.local/state')
    return storage.private_directory(base/'lumenstep'/'console-sessions', 'session', create=create)


def _name(name):
    return _NAME.fullmatch(name) and name not in ('off', 'list', 'forget')


def _names(fd):
    return storage.names(fd, _name, _LIMIT, 'console sessions')


def _load(fd, name):
    raw, info = storage.read(fd, name, 'session', _BYTES)
    if raw is None:
        return None, None
    if len(raw) <= _BYTES:
        try:
            data = json.loads(raw)
            if _valid(data):
                return data, info
        except (ValueError, RecursionError):
            pass
    raise ValueError(_INVALID)


def _save(fd, name, data):
    if not _valid(data):
        raise ValueError(_INVALID)
    raw = json.dumps(data, ensure_ascii=False).encode()
    if len(raw) > _BYTES:
        raise ValueError('Session full.')
    storage.publish(fd, name, raw, replace=True)


def _append(history, line):
    if not history or history[-1] != line:
        history.append(line)
        del history[:-_HISTORY]


class Sessions:
    def __init__(self):
        self._activate('', _empty())

    def _activate(self, name, data):
        self.name, self._data = name, data
        # Live recall can include parameters that never belong in the saved file.
        self.recent = data['history'].copy()

    def remember_local(self, line):
        if line.isprintable() and len(line) <= 4096:
            _append(self.recent, line)

    @property
    def history(self):
        return self._data['history'].copy()

    @property
    def thread(self):
        return self._data['thread']

    @property
    def pins(self):
        return self._data['pins'].copy()

    @property
    def bookmarks(self):
        return list(self._data['bookmarks'])

    @staticmethod
    def names():
        with _directory() as fd:
            return _names(fd)

    @property
    def identity(self):
        return self._data['identity']

    @classmethod
    def existing(cls, name):
        """Load a named session for a desk without creating or switching anything."""
        if not _name(name):
            raise ValueError('Choose a saved session.')
        with _directory() as fd:
            data, info = _load(fd, name)
            if not data:
                raise ValueError('Session missing. Check /session list.')
            session = cls()
            session._activate(name, data)
            return session, (info.st_dev, info.st_ino, info.st_ctime_ns)

    @contextmanager
    def _edit(self):
        if not self.name:
            yield self._data
            return
        with _directory() as fd:
            data, _ = _load(fd, self.name)
            if not data or data['identity'] != self._data['identity']:
                self._activate('', _empty())
                raise ValueError(_CHANGED)
            yield data
            _save(fd, self.name, data)
            self._data = data

    def remember(self, argv):
        line = safe_command(argv)
        if line:
            with self._edit() as data:
                _append(data['history'], line)
            self.remember_local(line)
        return line

    def remember_thread(self, thread):
        if self.name and isinstance(thread, str) and _THREAD.fullmatch(thread):
            with self._edit() as data:
                data['thread'] = thread

    def _open(self, name=None):
        with _directory(create=name is not None) as fd:
            if name is None:
                names = _names(fd)
                if not names:
                    raise ValueError('No saved sessions. Use /session NAME to start one.')
                name = max(names, key=lambda n: os.stat(n + '.json', dir_fd=fd, follow_symlinks=False).st_mtime_ns)
            data, _ = _load(fd, name)
            if not data:
                if len(_names(fd)) >= _LIMIT:
                    raise ValueError('Up to 32 sessions. Use /session forget NAME to make space.')
                data = _empty()
                _save(fd, name, data)
            self._activate(name, data)
        actions = [(line, 'Pinned') for line in self.pins]
        actions.extend((line, 'Bookmark · ' + _summary(counts)) for line, counts in data['bookmarks'].items())
        if self.thread:
            actions.insert(0, ('/chat ' + self.thread, 'Resume conversation'))
        return dict(lines=[f'Session · {name} · {len(self.history)} commands',
                           'Saving safe commands and the last chat ID locally. Use /session off to pause.',
                           *[label + ' · ' + line for line, label in actions]], actions=actions)

    def _review(self, name, field=None, position=None):
        with _directory() as fd:
            data, info = _load(fd, name)
            if not data:
                raise ValueError('No such session. Use /session list.')
        if field:
            items = list(data[field])
            if (data['identity'] != self._data['identity'] or not re.fullmatch('[1-9][0-9]?', position)
                    or int(position) > len(items)):
                raise ValueError(f'Choose a number from /{field[:-1]} list.')
            index = int(position) - 1
            label = 'Remove ' + field[:-1]
            lines = [f'{label} from {name} · {items[index]}']
        else:
            label = 'Forget session'
            lines = [f'Permanently forget {name} · {len(data["history"])} commands, '
                     f'{len(data["pins"])} pins and {len(data["bookmarks"])} bookmarks.',
                     'Assistant conversations and saved workflows stay available.']

        def apply():
            with _directory() as fd:
                current, latest = _load(fd, name)
                if current != data or latest.st_ino != info.st_ino or latest.st_ctime_ns != info.st_ctime_ns:
                    raise ValueError(_CHANGED)
                if field:
                    if self.name != name or self._data['identity'] != current['identity']:
                        raise ValueError(_CHANGED)
                    current[field].pop(index if field == 'pins' else items[index])
                    _save(fd, name, current)
                    self._data = current
                    return self._list(field)
                os.unlink(name + '.json', dir_fd=fd)
                if self.name == name:
                    self._activate('', _empty())
                return dict(lines=[f'Forgot session {name}.'], actions=[])

        return dict(lines=lines, actions=[], confirm=label, apply=apply)

    def _list(self, field):
        items = self._data[field]
        label = 'Pinned' if field == 'pins' else 'Bookmark'
        lines = [f'{i}   {line}' + (' · ' + _summary(items[line]) if field == 'bookmarks' else '')
                 for i, line in enumerate(items, 1)]
        return dict(lines=lines or [f'No {field} in {self.name}.'],
                    actions=[(line, label) for line in items])

    def handle(self, argv, *, last=None, result=None):
        """Return display lines, completion actions and optional confirmed edit."""
        match argv:
            case ['resume']:
                return self._open()
            case ['session'] | ['session', 'list']:
                names = self.names()
                title = f'Saving · {self.name}' if self.name else 'Private · commands stay in memory'
                return dict(lines=[title, *names, 'Use /session NAME to open or create a session.'],
                            actions=[('/session ' + shlex.quote(name), 'Resume session') for name in names])
            case ['session', 'off']:
                self._activate('', _empty())
                return dict(lines=['Private · commands stay in memory.'], actions=[])
            case ['session', 'forget', name] if _name(name):
                return self._review(name)
            case ['session', name] if _name(name):
                return self._open(name)
            case ['pin' | 'bookmark' as kind, *args]:
                if not self.name:
                    raise ValueError('Private mode. Use /session NAME to start saving locally.')
                field = kind + 's'
                if args == ['list'] or (kind == 'pin' and not args):
                    return self._list(field)
                if len(args) == 2 and args[0] == 'remove':
                    return self._review(self.name, field, args[1])
                if kind == 'bookmark':
                    if args or not last or not _query(last):
                        raise ValueError('Run a read-only command such as /status, then use /bookmark.')
                    line = safe_command(last)
                else:
                    command = [args[0].removeprefix('/'), *args[1:]]
                    line = safe_command(command)
                    if len(command) == 2 and command[0] == 'run':
                        workflows.load(command[1])
                        line = '/' + shlex.join(command)
                    if not line:
                        raise ValueError('Pin a safe command or a saved workflow. Try /pin /status or /pin /run NAME.')
                with self._edit() as data:
                    if line not in data[field] and len(data[field]) >= _SAVED:
                        raise ValueError(f'Up to {_SAVED} {field}. Use /{kind} remove N to make space.')
                    if kind == 'bookmark':
                        data[field][line] = snapshot(last, result)
                    elif line not in data[field]:
                        data[field].append(line)
                return self._list(field)
            case _:
                raise ValueError('Use /session NAME (up to 48 letters, numbers, spaces, underscores or dashes), '
                                 'list, off or forget NAME.')
