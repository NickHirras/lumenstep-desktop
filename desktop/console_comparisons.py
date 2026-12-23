# SPDX-License-Identifier: GPL-2.0-or-later
"""Private comparison bookmarks. Only the broker holds questions and replies."""
import json
import os
from pathlib import Path
import re

from console_compare import _check_question, _digest
import console_storage as storage


_NAME = re.compile(r'[\w-](?:[\w -]{0,46}[\w-])?')
_LIMIT = 32
_BYTES = 512
_EXISTS = 'A saved comparison already has that name. Choose another.'
_CHANGED = 'The saved comparison changed. Review it again.'
_INVALID = 'Choose a complete comparison with two or three original replies.'
_MISSING = 'The original Safe Mode conversations are no longer available together.'


def _directory(create=False):
    root = Path(os.getenv('XDG_STATE_HOME') or Path.home()/'.local/state')
    if not root.is_absolute() or '..' in root.parts:
        raise ValueError('Use an absolute XDG state directory.')
    return storage.private_directory(root/'lumenstep'/'comparisons', 'comparison', create=create)


def _name(name):
    if not isinstance(name, str) or not _NAME.fullmatch(name):
        raise ValueError('Use 1–48 letters, numbers, dashes or underscores with spaces between words.')


def _names(fd):
    return storage.names(fd, _NAME.fullmatch, _LIMIT, 'comparisons')


def names():
    with _directory() as fd:
        return _names(fd)


def _validate(kind, refs):
    if kind not in ('compare', 'team') or not isinstance(refs, list) or len(refs) not in (2, 3):
        raise ValueError(_INVALID)
    for pair in refs:
        if (not isinstance(pair, list) or len(pair) != 2 or not all(isinstance(v, str) for v in pair)
                or not re.fullmatch('t-[0-9a-f]{8}', pair[0]) or not re.fullmatch('m-[0-9a-f]{8}', pair[1])):
            raise ValueError(_INVALID)
    if len({tid for tid, _ in refs}) != len(refs):
        raise ValueError(_INVALID)


def prepare(name, kind, refs):
    """Freeze exactly the references reviewed by the user. Do not overwrite a racing save."""
    _name(name)
    _validate(kind, refs)
    if name in names():
        raise ValueError(_EXISTS)
    raw = json.dumps(dict(kind=kind, refs=refs)).encode()

    def save():
        with _directory(create=True) as fd:
            if len(_names(fd)) >= _LIMIT:
                raise ValueError(f'Keep up to {_LIMIT} saved comparisons.')
            try:
                storage.publish(fd, name, raw)
            except FileExistsError:
                raise ValueError(_EXISTS) from None

    return save


def _read(fd, name):
    raw, info = storage.read(fd, name, 'comparison', _BYTES)
    if raw is None:
        raise ValueError('No such comparison. Use /comparisons list.')
    return raw, (info.st_dev, info.st_ino, info.st_ctime_ns)


def load(name):
    _name(name)
    with _directory() as fd:
        raw, _ = _read(fd, name)
    if len(raw) <= _BYTES:
        try:
            data = json.loads(raw)
            if isinstance(data, dict) and set(data) == {'kind', 'refs'}:
                _validate(data['kind'], data['refs'])
                return data
        except (ValueError, RecursionError):
            pass
    raise ValueError('Damaged comparison bookmark. Remove it with /comparisons remove NAME.')


def remove(name):
    """Removing even a damaged bookmark leaves the original conversations intact."""
    _name(name)
    with _directory() as fd:
        before = _read(fd, name)

    def forget():
        with _directory() as fd:
            if _read(fd, name) != before:
                raise ValueError(_CHANGED)
            os.unlink(name + '.json', dir_fd=fd)

    return forget


def _identity(broker, provider):
    spec = broker._provider_spec(provider)
    status = broker._provider_status_locked(provider)
    return _digest([provider, spec, status.get('id'), status.get('binaryPath')])


def _origin(thread, marker, kind, index, count):
    # Only stable first-turn fields participate. Streams, follow-ups and renames
    # can update a thread without changing which response a bookmark identifies.
    user, reply = thread['messages'][:2]
    return _digest([marker, kind, index, count, thread['id'], user.get('id'), user.get('text'),
                    reply.get('id'), reply.get('provider'), reply.get('model'),
                    reply.get('model_label'), reply.get('effort')])


def mark(broker, thread, group, kind, index, count, question):
    """Called under the broker lock just after dispatch of the first turn."""
    provider = thread['provider']
    marker = dict(group=group, length=len(question), name=broker._provider_spec(provider)['name'],
                  destination=_identity(broker, provider))
    thread['comparison'] = dict(marker, origin=_origin(thread, marker, kind, index, count))


def destination(broker, thread):
    """A historical reply can be viewed even if that agent can no longer receive a synthesis."""
    marker = thread.get('comparison') or {}
    return marker.get('destination') == _identity(broker, thread['provider'])


def resolve(broker, kind, refs):
    """Resolve an entire ordered group. Hold the broker lock through any subsequent use."""
    if broker.lock_path.exists() or broker._stopped:
        raise RuntimeError('Session is locked or closed.')
    notifications = getattr(broker.desktop, 'notifications', None)
    if notifications and notifications.private():
        raise ValueError('Comparisons are hidden while sharing.')
    _validate(kind, refs)
    threads = []
    group = question = None
    for index, (tid, mid) in enumerate(refs):
        thread = broker._find_thread_locked(tid)
        if not thread or thread['id'] != tid or thread.get('mode') != 'safe':
            raise ValueError(_MISSING)
        messages = thread.get('messages')
        marker = thread.get('comparison')
        if (not isinstance(marker, dict) or not isinstance(messages, list) or len(messages) < 2
                or not all(isinstance(m, dict) for m in messages[:2])):
            raise ValueError(_MISSING)
        user, reply = messages[:2]
        prompt = user.get('text')
        length = marker.get('length')
        if (user.get('role') != 'user' or reply.get('role') != 'assistant' or reply.get('id') != mid
                or reply.get('copied') or not isinstance(prompt, str)
                or type(length) is not int or not 0 < length <= min(4096, len(prompt))):
            raise ValueError(_MISSING)
        original = marker.copy()
        origin = original.pop('origin', None)
        if origin != _origin(thread, original, kind, index, len(refs)):
            raise ValueError(_MISSING)
        if index == 0:
            group = marker.get('group')
            question = prompt[-length:]
            _check_question(question)
        candidate = prompt if kind == 'compare' else prompt[-length:]
        if not group or marker.get('group') != group or candidate != question:
            raise ValueError(_MISSING)
        threads.append(thread)
    return question, threads


def restore(broker, kind, refs):
    """Rebuild the results panel from history without resolving current defaults or starting work."""
    with broker._lock:
        question, threads = resolve(broker, kind, refs)
        options = []
        for thread in threads:
            reply = thread['messages'][1]
            options.append(dict(provider=reply['provider'], name=thread['comparison']['name'],
                                model=reply['model'], label=reply['model_label'], effort=reply['effort']))
        result = dict(kind=kind, refs=refs, question=question, options=options)
        if kind == 'team':
            from console_team import assignment
            result['roles'] = [assignment(t)[0] for t in threads]
        return result


def request(broker, args):
    if args[:2] != ['comparisons', 'restore'] or len(args) not in (7, 9):
        raise ValueError(_INVALID)
    return restore(broker, args[2], [list(pair) for pair in zip(args[3::2], args[4::2])])
