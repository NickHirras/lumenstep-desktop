# SPDX-License-Identifier: GPL-2.0-or-later
"""Notes' native command API, shared by Assistant, Desktop MCP and Lumen.

Keep the action and the audience outside model-controlled arguments. Only the
native owner knows which notes are shared or whether a revision is still current.
"""
import json
import os
from pathlib import Path
import re
import subprocess


CLI = '/usr/bin/lumen-notes'
_ID = dict(type='string', pattern=r'^[A-Za-z0-9._:-]{1,128}$', description='ID from notes_list or notes_search.')
_REVISION = {**_ID, 'description': 'Current revision from notes_read.'}
_COORD = dict(type='number', minimum=-100000, maximum=100000)
_ITEM = dict(type='object', additionalProperties=False,
             required=['type', 'x', 'y', 'w', 'h'],
             properties=dict(type=dict(type='string', enum=['text', 'check', 'rect', 'ellipse', 'arrow']),
                             x=_COORD, y=_COORD, w=_COORD, h=_COORD,
                             text=dict(type='string', maxLength=4096), checked=dict(type='boolean')))
_OBJECTS = dict(type='array', minItems=1, maxItems=64, items=_ITEM,
                description='type=text|check|rect|ellipse|arrow,x,y,w,h,text. Top left origin, y increases down. Label shapes with separate text objects.')


def _tool(name, tier, description, **fields):
    return dict(name=name, tier=tier, description=description,
                inputSchema=dict(type='object', additionalProperties=False,
                                 properties=fields, required=list(fields)))


TOOLS = [
    _tool('notes_list', 'read', 'List Notes shared with agents, including IDs, collections and revisions.'),
    _tool('notes_search', 'read', 'Search shared Notes by title or text.', query=dict(type='string', minLength=1, maxLength=256)),
    _tool('notes_read', 'read', 'Read a shared Notes canvas, its revision, text, checklists and geometry. '
          'Image bytes and pen samples are omitted.', id=_ID),
    _tool('notes_open', 'draft', 'Open a shared note in Notes.', id=_ID),
    _tool('notes_create_draft', 'draft', 'Show a new text note for review in Notes. Only the user can save it.',
          title=dict(type='string', minLength=1, maxLength=200), text=dict(type='string', minLength=1, maxLength=16384)),
    _tool('notes_propose_edits', 'draft', 'Preview additions to a shared canvas for review in Notes. '
          'Use the exact revision from notes_read. Only the user can accept, and original objects stay intact.',
          id=_ID, revision=_REVISION, objects=_OBJECTS),
]
_ACTIONS = {'notes_list': 'list', 'notes_search': 'search', 'notes_read': 'read',
            'notes_open': 'open', 'notes_create_draft': 'draft', 'notes_propose_edits': 'propose'}


def installed():
    return os.access(CLI, os.X_OK)


def _check_lock():
    runtime = os.environ.get('LUMEN_RUN') or os.environ.get('XDG_RUNTIME_DIR')
    if not runtime or (Path(runtime) / 'locked').exists():
        raise PermissionError('Unlock the desktop to use Notes.')


def _validate(value, spec):
    """Check the same limited set of constraints the tools advertise."""
    match spec['type']:
        case 'object':
            fields = spec['properties']
            return (isinstance(value, dict) and value.keys() <= fields.keys()
                    and value.keys() >= set(spec['required'])
                    and all(_validate(v, fields[k]) for k, v in value.items()))
        case 'string':
            return (isinstance(value, str) and '\0' not in value and len(value.strip()) >= spec.get('minLength', 0)
                    and len(value) <= spec.get('maxLength', 16384)
                    and ('pattern' not in spec or re.fullmatch(spec['pattern'], value))
                    and ('enum' not in spec or value in spec['enum']))
        case 'array':
            return (isinstance(value, list) and spec['minItems'] <= len(value) <= spec['maxItems']
                    and all(_validate(v, spec['items']) for v in value))
        case 'number':
            return type(value) in (int, float) and spec['minimum'] <= value <= spec['maximum']
        case 'boolean':
            return type(value) is bool
    return False


def _note(row, *, objects=False):
    if (not isinstance(row, dict) or not _validate(row.get('id'), _ID)
            or not _validate(row.get('revision'), _REVISION) or not isinstance(row.get('title'), str)
            or not isinstance(row.get('collections'), list) or not all(isinstance(c, str) for c in row['collections'])):
        raise ValueError('Cannot read this note. Open it in Notes and try again.')
    result = {key: row[key] for key in ('id', 'title', 'revision', 'collections')}
    if objects:
        items = row.get('objects')
        if not isinstance(items, list) or not all(isinstance(item, dict) for item in items):
            raise ValueError('Cannot read this canvas. Open it in Notes and try again.')
        # Keep attachments and raw input private even when the local format grows.
        fields = ('id', 'type', 'x', 'y', 'w', 'h', 'text', 'checked', 'color', 'width')
        result['objects'] = [{k: o[k] for k in fields if type(o.get(k)) in (str, int, float, bool)} for o in items]
    return result


def dispatch(name, args, *, agent=True, timeout=10):
    spec = next((tool for tool in TOOLS if tool['name'] == name), None)
    if not spec or not _validate(args, spec['inputSchema']):
        raise ValueError('Check the Notes request, including the ID and any canvas coordinates.')
    if name == 'notes_propose_edits':
        for obj in args['objects']:
            if obj.get('text') and obj['type'] not in ('text', 'check'):
                raise ValueError('Use a separate text object to label a shape.')
            if 'checked' in obj and obj['type'] != 'check':
                raise ValueError('Only checklist items can have a checked state.')
    if not installed():
        raise ValueError('Install Notes to use this command.')
    _check_lock()
    action = _ACTIONS[name]
    payload = json.dumps(dict(args, action=action, agent=agent), ensure_ascii=False, allow_nan=False).encode()
    try:
        process = subprocess.run([CLI, '--json'], input=payload, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                                 timeout=timeout, check=False)
    except subprocess.TimeoutExpired as exc:
        raise RuntimeError('Notes did not respond. Check the app before trying again.') from exc
    _check_lock()
    if len(process.stdout) > 8 * 1024 * 1024:
        raise ValueError('This result is too large. Open Notes to see it.')
    try:
        data = json.loads(process.stdout)
    except (ValueError, RecursionError) as exc:
        raise ValueError('Could not read the reply from Notes.') from exc
    if process.returncode or not isinstance(data, dict) or data.get('ok') is not True:
        message = data.get('error') if isinstance(data, dict) else None
        raise ValueError(message[:256] if isinstance(message, str) and message else 'Check the request in Notes.')
    if action in ('list', 'search'):
        if not isinstance(data.get('notes'), list):
            raise ValueError('Cannot list notes. Open Notes and try again.')
        return dict(ok=True, notes=[_note(row) for row in data['notes']])
    if action == 'read':
        note = _note(data.get('note'), objects=True)
        if note['id'] != args['id']:
            raise ValueError('The selected note changed. Select it again.')
        return dict(ok=True, note=note)
    return dict(ok=True, status='Opened in Notes.' if action == 'open' else 'Review in Notes. No changes saved.')


def lines(note):
    """A text representation for @ mentions and terminal readers."""
    yield note['title']
    for item in note['objects']:
        kind = item.get('type')
        text = item.get('text')
        if kind == 'check':
            yield ('[x] ' if item.get('checked') else '[ ] ') + str(text or '')
        elif text:
            yield str(text)
        elif kind in ('rect', 'ellipse', 'arrow', 'image'):
            yield '[' + ('rectangle' if kind == 'rect' else kind) + ']'
    strokes = sum(item.get('type') == 'ink' for item in note['objects'])
    if strokes:
        yield f'[Ink · {strokes} strokes]'
