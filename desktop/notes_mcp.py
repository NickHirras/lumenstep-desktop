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
_TITLE = dict(type='string', minLength=1, maxLength=200)
_KEY = dict(type='string', pattern=r'^[A-Za-z0-9._:-]{1,64}$', description='Local key within this request.')
_LABEL = dict(type='string', minLength=1, maxLength=80, pattern=r'^[^\u0000-\u001f\u007f-\u009f\u2028\u2029]+$')
_COORD = dict(type='number', minimum=-100000, maximum=100000)
_SHAPES = ('rect', 'ellipse', 'diamond')
_LINES = ('line', 'arrow')
_ITEM = dict(type='object', additionalProperties=False,
             required=['type', 'x', 'y', 'w', 'h'],
             properties={
                 'type': dict(type='string', enum=['text', 'check', *_SHAPES, *_LINES]),
                 'x': _COORD, 'y': _COORD, 'w': _COORD, 'h': _COORD, 'key': _KEY,
                 'text': dict(type='string', maxLength=4096,
                              description='Text or checklist. Single-line labels up to 80 characters on shapes or 32 on connectors.'),
                 'checked': dict(type='boolean', description='Checklist only.'),
                 'color': dict(type='string', pattern='^#[0-9a-fA-F]{6}$'),
                 'width': dict(type='number', minimum=1, maximum=16, description='Stroke width for shapes and lines.'),
                 'from': _KEY, 'to': _KEY, 'route': dict(type='string', enum=['elbow'], description='Arrow only.'),
             })
_OBJECTS = dict(type='array', minItems=1, maxItems=64, items=_ITEM,
                description='type,x,y,w,h for rect,text,check,diamond,arrow. '
                'Origin top left. For connectors w,h are signed offsets. Attach from/to to shape keys in this request.')
_NODE = dict(type='object', additionalProperties=False, required=['key', 'label', 'kind'],
             properties=dict(key=_KEY, label=_LABEL, kind=dict(type='string', enum=['start', 'process', 'decision', 'end'])))
_EDGE = dict(type='object', additionalProperties=False, required=['from', 'to'],
             properties={'from': _KEY, 'to': _KEY, 'label': {**_LABEL, 'maxLength': 32}})


def _tool(name, tier, description, *, optional=(), **fields):
    return dict(name=name, tier=tier, description=description,
                inputSchema=dict(type='object', additionalProperties=False,
                                 properties=fields, required=[key for key in fields if key not in optional]))


TOOLS = [
    _tool('notes_list', 'read', 'List Notes shared with agents, including IDs, collections and revisions.'),
    _tool('notes_search', 'read', 'Search shared Notes by title or text.', query=dict(type='string', minLength=1, maxLength=256)),
    _tool('notes_read', 'read', 'Read a shared Notes canvas, its revision, text, checklists and geometry. '
          'Image bytes and pen samples are omitted.', id=_ID),
    _tool('notes_open', 'draft', 'Open a shared note in Notes.', id=_ID),
    _tool('notes_create_draft', 'draft', 'Show a new text note for review in Notes. Only the user can save it.',
          title=_TITLE, text=dict(type='string', minLength=1, maxLength=16384)),
    _tool('notes_create_diagram', 'draft', 'Preview a flowchart from verified steps. For project code, read the source '
          'first. Notes lays out the graph. Omit id and revision for a new private '
          'note or supply both from notes_read to add to a shared note. Only the user can accept.',
          title=_TITLE,
          nodes=dict(type='array', minItems=1, maxItems=24, items=_NODE,
                     description='key,label,kind=start|process|decision|end. Use short labels.'),
          edges=dict(type='array', minItems=0, maxItems=40, items=_EDGE,
                     description='from,to node keys and optional label. No self or duplicate edges.'),
          optional=('id', 'revision'), id=_ID, revision=_REVISION),
    _tool('notes_create_canvas', 'draft', 'Preview a new private canvas in Notes. Use for editable wireframes, checklists '
          'and layouts with precise positions. Only the user can accept.', title=_TITLE, objects=_OBJECTS),
    _tool('notes_propose_edits', 'draft', 'Preview additions to a shared canvas for review in Notes. '
          'Use the exact revision from notes_read. Only the user can accept, and original objects stay intact.',
          id=_ID, revision=_REVISION, objects=_OBJECTS),
]
_ACTIONS = {'notes_list': 'list', 'notes_search': 'search', 'notes_read': 'read',
            'notes_open': 'open', 'notes_create_draft': 'draft', 'notes_propose_edits': 'propose',
            'notes_create_canvas': 'compose', 'notes_create_diagram': 'diagram'}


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
                    and not re.search(r'[\ud800-\udfff]', value)
                    and len(value.encode('utf-16-le')) // 2 <= spec.get('maxLength', 16384)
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


def _keys(items):
    keys = [item['key'] for item in items if 'key' in item]
    if len(keys) != len(set(keys)):
        raise ValueError('Give each item a different key.')
    return set(keys)


def _graph(args):
    if ('id' in args) != ('revision' in args):
        raise ValueError('Provide both the note ID and its current revision, or neither for a new note.')
    nodes = _keys(args['nodes'])
    seen = set()
    for edge in args['edges']:
        link = edge['from'], edge['to']
        if link[0] not in nodes or link[1] not in nodes or link[0] == link[1] or link in seen:
            raise ValueError('Connect two different node keys in this diagram only once in each direction.')
        seen.add(link)


def _canvas(items):
    _keys(items)
    shapes = {o['key'] for o in items if 'key' in o and o['type'] in _SHAPES}
    for item in items:
        kind = item['type']
        if 'checked' in item and kind != 'check':
            raise ValueError('Only checklist items can have a checked state.')
        if 'width' in item and kind in ('text', 'check'):
            raise ValueError('Set stroke width on shapes and lines only.')
        if item.get('text') and kind in _SHAPES and not _validate(item['text'], _LABEL):
            raise ValueError('Use a single line of up to 80 characters for a shape label.')
        if item.get('text') and kind in _LINES and not _validate(item['text'], _EDGE['properties']['label']):
            raise ValueError('Use a single line of up to 32 characters for a connector label.')
        if 'route' in item and kind != 'arrow':
            raise ValueError('Only an arrow can have an elbow route.')
        ends = [item[end] for end in ('from', 'to') if end in item]
        if ends and (kind not in _LINES or not set(ends) <= shapes or len(set(ends)) != len(ends)):
            raise ValueError('Attach connector ends to distinct shape keys in this request.')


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
        fields = ('id', 'type', 'x', 'y', 'w', 'h', 'color', 'width')
        shapes = {o['id'] for o in items if o.get('type') in _SHAPES and _validate(o.get('id'), _ID)}
        result['objects'] = []
        for o in items:
            item = {k: o[k] for k in fields if type(o.get(k)) in (str, int, float, bool)}
            kind = item.get('type')
            if kind in ('text', 'check', *_SHAPES, *_LINES) and isinstance(o.get('text'), str):
                item['text'] = o['text']
            if kind == 'check' and type(o.get('checked')) is bool:
                item['checked'] = o['checked']
            if kind in _LINES:
                for end in ('from', 'to'):
                    if isinstance(o.get(end), str) and o[end] in shapes:
                        item[end] = o[end]
                if kind == 'arrow' and o.get('route') == 'elbow':
                    item['route'] = 'elbow'
            result['objects'].append(item)
    return result


def dispatch(name, args, *, agent=True, timeout=10):
    spec = next((tool for tool in TOOLS if tool['name'] == name), None)
    if not spec or not _validate(args, spec['inputSchema']):
        raise ValueError('Check the Notes request, including the ID and any canvas coordinates.')
    if name == 'notes_create_diagram':
        _graph(args)
    elif name in ('notes_create_canvas', 'notes_propose_edits'):
        _canvas(args['objects'])
    if not installed():
        raise ValueError('Install Notes to use this command.')
    _check_lock()
    action = _ACTIONS[name]
    request = dict(args, action=action, agent=agent)
    if action == 'draft' and agent is False:
        request['inbox'] = True
    payload = json.dumps(request, ensure_ascii=False, allow_nan=False).encode()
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
    labels = {o['id']: o['text'] for o in note['objects'] if o.get('id') and o.get('text') and o.get('type') in _SHAPES}
    for item in note['objects']:
        kind = item.get('type')
        text = item.get('text')
        if kind == 'check':
            yield ('[x] ' if item.get('checked') else '[ ] ') + str(text or '')
        elif kind in _LINES and item.get('from') in labels and item.get('to') in labels:
            link = ' → ' if kind == 'arrow' else ' — '
            yield labels[item['from']] + (f' [{text}]' if text else '') + link + labels[item['to']]
        elif text:
            yield str(text)
        elif kind in (*_SHAPES, *_LINES, 'image'):
            yield '[' + ('rectangle' if kind == 'rect' else kind) + ']'
    strokes = sum(item.get('type') == 'ink' for item in note['objects'])
    if strokes:
        yield f'[Ink · {strokes} strokes]'
