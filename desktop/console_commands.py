# SPDX-License-Identifier: GPL-2.0-or-later
"""Local custom slash commands. Expansion always returns an editable draft."""
import json
import os
from pathlib import Path
import re
import shlex

import console_recipes as recipes
import console_storage as storage
import console_workflows as workflows
from console_sessions import safe_command


_NAME = re.compile(r'[a-z][a-z0-9-]{0,31}')
_FIELD = re.compile(r'\{([a-z][a-z0-9_]{0,31})\}')
_LIMIT = 64
_BYTES = 32768
_EXISTS = 'A command already has that name. Choose another.'
_CHANGED = 'The command changed. Review it again.'
_INVALID = 'Unsupported or damaged custom command.'
_USAGE = 'Use /commands list, save NAME TEMPLATE, show NAME or remove NAME.'


def _reserved(name):
    # Look up the current vocabulary on every load. An app upgrade may have
    # added a command since this template was saved.
    from console_cli import HELP, INTERACTIVE
    return name in HELP or name in INTERACTIVE or name in ('commands', 'complete', 'exit')


def _name(name):
    if not _NAME.fullmatch(name):
        raise ValueError('Start with a lowercase letter. Use up to 32 lowercase letters, digits or dashes.')
    if _reserved(name):
        raise ValueError('Choose a name other than a built-in command.')


def _directory(create=False):
    base = Path(os.getenv('XDG_CONFIG_HOME') or Path.home()/'.config')
    return storage.private_directory(base/'lumenstep'/'commands', 'command', create=create)


def _names(fd):
    return storage.names(fd, lambda n: _NAME.fullmatch(n) and not _reserved(n), _LIMIT, 'command')


def names():
    with _directory() as fd:
        return _names(fd)


def _desktop(argv):
    """Allow a read-only command, one recipe step or a recipe invocation."""
    if argv[0] == 'recipe':
        if len(argv) < 3 or argv[1] != 'run':
            raise ValueError('Use /recipe run NAME with optional key=value arguments.')
        workflows.location(argv[2])
        keys = set()
        for word in argv[3:]:
            key, _, value = word.partition('=')
            action = next((prefix for prefix, field in recipes._FIELDS.items() if field == key), None)
            if not action or key in keys or not value:
                raise ValueError('Give each recipe parameter once as key=value.')
            if not _FIELD.fullmatch(value):
                # Use the same typed validation as /recipe run, without
                # opening the recipe or resolving any desktop targets.
                recipes._bind([[*action, '{' + key + '}']], [key], [word])
            keys.add(key)
        return
    if argv[0] != 'dev' and safe_command(argv):
        return
    # Reuse the recipe action allowlist, including duration/volume validation.
    # Map a user-chosen parameter name to the corresponding recipe field.
    field = recipes._FIELDS.get(tuple(argv[:-1]))
    if field and _FIELD.fullmatch(argv[-1]):
        argv = [*argv[:-1], '{' + field + '}']
    recipes._validate([argv])


def _template(words):
    if (not isinstance(words, list) or not words or
            not all(isinstance(w, str) and w.isprintable() and w.strip() for w in words)
            or len(' '.join(words)) > 4096):
        raise ValueError('Enter a printable, single-line template of up to 4096 characters.')
    if words[0] != words[0].lstrip():
        raise ValueError('Remove leading spaces from the template.')
    chat = not words[0].startswith('/')
    if not chat:
        _desktop([words[0][1:], *words[1:]])
    text = ' '.join(words) if chat else shlex.join(words)
    fields = list(dict.fromkeys(_FIELD.findall(text)))
    if re.search('[{}]', _FIELD.sub('', text)) or len(fields) > 12:
        raise ValueError('Use up to 12 simple fields such as {topic} or {project_name}.')
    return chat, text, fields


def _load(fd, name):
    _name(name)
    raw, info = storage.read(fd, name, 'command', _BYTES)
    if raw is None:
        raise ValueError('No such command. Use /commands list.')
    if len(raw) <= _BYTES:
        try:
            words = json.loads(raw)
            return words, _template(words), (info.st_dev, info.st_ino, info.st_ctime_ns, raw)
        except (ValueError, RecursionError):
            pass
    raise ValueError(_INVALID)


def candidates(words, interactive=False):
    """Never expose template text in completion, or disable built-ins on a storage error."""
    try:
        if not words:
            return {n: ('', 'Custom command') for n in names()} if interactive else {}
        cmd, *args = words
        if cmd == 'commands':
            if not args:
                return ('list', 'show', 'save', 'remove') if interactive else ('list', 'show')
            if len(args) == 1 and args[0] in ('show', 'remove'):
                return names()
            return ()
        if interactive and _NAME.fullmatch(cmd) and not _reserved(cmd):
            with _directory() as fd:
                _, (_, _, fields), _ = _load(fd, cmd)
            given = {arg.partition('=')[0] for arg in args}
            return [field + '=' for field in fields if field not in given]
    except (ValueError, OSError):
        return () if words else {}


def expand(name, args):
    """Bind named values once as data. The caller must never submit the draft."""
    with _directory() as fd:
        words, (chat, text, fields), _ = _load(fd, name)
    values = {}
    for arg in args:
        key, _, value = arg.partition('=')
        if (key not in fields or key in values or not value.strip() or
                not value.isprintable() or len(value) > 4096):
            raise ValueError('Supply each field once as name=value. Quote values containing spaces.')
        if not chat and re.search('[{}]', value):
            raise ValueError('Use a literal desktop value without braces.')
        values[key] = value
    missing = [field+'=' for field in fields if field not in values]
    if missing:
        raise ValueError('Supply values for ' + ' '.join(missing))

    def bind(word):
        return _FIELD.sub(lambda m: values[m[1]], word)

    if chat:
        draft = bind(text)
    else:
        bound = [bind(word) for word in words]
        _desktop([bound[0][1:], *bound[1:]])
        # A target with spaces, quotes or punctuation stays a single argument.
        draft = shlex.join(bound)
    if len(draft) > 4096:
        raise ValueError('Shorten the draft to 4096 characters.')
    return dict(chat=chat, draft=draft)


def _preview(name, template):
    chat, text, fields = template
    kind = 'New chat draft' if chat else 'Desktop command draft'
    lines = [f'/{name}   ·   {kind}', text]
    if fields:
        lines.append('Parameters   ·   ' + '  '.join(k + '=' for k in fields))
    return dict(name=name, template=text, parameters=fields, chat=chat, lines=lines, actions=[])


def _action(name):
    return [('/' + name, 'Prepare an editable draft')]


def handle(args):
    """Prepare a local review. Only the callback writes the approved change."""
    match args:
        case [] | ['list']:
            saved = names()
            return dict(commands=saved, lines=['/'+n for n in saved] or [
                'No custom commands. Try /commands save recap Summarize {topic} in three points.'],
                actions=[('/commands show ' + n, 'Inspect command') for n in saved])
        case ['save', name, *words]:
            _name(name)
            if len(words) == 1 and words[0].isprintable() and words[0].startswith('/') and ' ' in words[0]:
                words = shlex.split(words[0])
            data = _preview(name, _template(words))
            raw = json.dumps(words, ensure_ascii=False).encode()
            if name in names():
                raise ValueError(_EXISTS)

            def save():
                _name(name)
                with _directory(create=True) as fd:
                    if len(_names(fd)) >= _LIMIT:
                        raise ValueError(f'Up to {_LIMIT} custom commands. Remove one first.')
                    try:
                        storage.publish(fd, name, raw)
                    except FileExistsError:
                        raise ValueError(_EXISTS) from None
                return dict(name=name, lines=[f'Saved /{name}.'], actions=_action(name))

            data['lines'].append('Save this template locally. Nothing will run or be sent.')
            return dict(data, confirm='Save command', apply=save)
        case ['show' | 'remove', name]:
            with _directory() as fd:
                _, template, identity = _load(fd, name)
        case _:
            raise ValueError(_USAGE)
    data = _preview(name, template)
    if args[0] == 'show':
        return dict(data, actions=_action(name))

    def remove():
        with _directory() as fd:
            if _load(fd, name)[2] != identity:
                raise ValueError(_CHANGED)
            os.unlink(name + '.json', dir_fd=fd)
        return dict(removed=name, lines=[f'Removed /{name}.'], actions=[])

    data['lines'].append('Permanently remove this local command.')
    return dict(data, confirm='Remove command', apply=remove)
