# SPDX-License-Identifier: GPL-2.0-or-later
"""Desktop Widgets commands. Validation is local; everything else asks the live broker."""
import json
import os
from pathlib import Path
import shlex

ARCHIVE = '.lumenwidget'
SUBCOMMANDS = ('list', 'show', 'enable', 'disable', 'peek', 'browse', 'create', 'validate',
               'import', 'move', 'scene', 'visibility', 'remove', 'undo')
# On and off are accepted as aliases. Keep one spelling in completion and help.
VISIBILITY = {'enable': True, 'on': True, 'disable': False, 'off': False}
VISIBILITY_SCOPES = ('desktop', 'lock_screen', 'both')
USAGE = ('Use widgets list, show ID, enable, disable, peek, browse, create [PROMPT], validate PATH, '
         'import PATH, move ID DISPLAY, scene ID SCENE|all, visibility ID desktop|lock_screen|both, remove ID or undo.')
MOMENTS = {'always': 'always', 'external_display': 'with an external display',
           'continuity_paired': 'with a paired device'}
UNDO = ('/widgets undo', 'Restore the widget')


# Client side. These run in the caller's process and working directory.

def _resolve(raw):
    try:
        return Path(raw).expanduser().resolve(strict=True)
    except FileNotFoundError:
        raise ValueError(f'No such file or folder: {raw}') from None


def run(args, fetch):
    """Resolve local paths before the shell sees them. Validation needs no desktop."""
    match args:
        case ['validate', path]:
            return validate(path)
        case ['import', path]:
            return fetch(['widgets', 'import', str(_resolve(path))])
        case ['validate' | 'import', *_]:
            raise ValueError(f'Use widgets {args[0]} PATH.')
        case ['create', *words]:
            prompt = ' '.join(words).strip()
            return fetch(['widgets', 'create', *([prompt] if prompt else [])])
    return fetch(['widgets', *args])


class _Invalid(Exception):
    def __init__(self, path, error, fix):
        super().__init__(error)
        self.report = dict(path=path, error=error, fix=fix)


def _text(path):
    try:
        return path.read_text(encoding='utf-8')
    except UnicodeDecodeError:
        raise _Invalid(path.name, 'The file is not UTF-8 text.', 'Save it as UTF-8.') from None


def _json(path):
    try:
        return json.loads(_text(path))
    except json.JSONDecodeError as exc:
        raise _Invalid(path.name, f'Invalid JSON on line {exc.lineno}, column {exc.colno}: {exc.msg}',
                       'Correct the JSON syntax.') from None
    except (ValueError, RecursionError):
        raise _Invalid(path.name, 'Unsupported JSON.', 'Simplify the manifest.') from None


def _load(path, protected):
    """Return a manifest and its Python source from a folder, a manifest or an exported bundle."""
    manifest = path/'widget.json' if path.is_dir() else path
    # Like Studio, read the source next to a widget.json. Other manifests stand alone.
    source = manifest.with_name('source.py') if manifest.name == 'widget.json' else None
    if protected(manifest) or (source and protected(source)):
        raise ValueError('Protected credential path denied.')
    if not manifest.is_file():
        if path.is_dir():
            raise _Invalid('widget.json', 'The widget folder needs a widget.json file.', 'Add a widget.json manifest.')
        raise ValueError('Choose a widget folder, a JSON manifest or a .lumenwidget bundle.')
    data = _json(manifest)
    if manifest.suffix != ARCHIVE and not (isinstance(data, dict) and 'format' in data):
        return data, _text(source) if source and source.is_file() else None
    if not isinstance(data, dict) or data.get('format') != 'lumenwidget/1':
        raise _Invalid('format', 'Expected a lumenwidget/1 bundle.', 'Export the widget again from Widgets.')
    code = data.get('source_py')
    if code is not None and not isinstance(code, str):
        raise _Invalid('source_py', 'Python source must be text or null.', 'Export the widget again from Widgets.')
    return data.get('bundle'), code


def validate(raw):
    """Run the broker's own validator without a session, socket or network."""
    import widgets  # Slow to load, and only this command needs it.
    path = _resolve(raw)
    name = path.name
    try:
        bundle, source = _load(path, widgets.is_protected_path)
        if isinstance(bundle, dict):
            if isinstance(bundle.get('name'), str) and bundle['name'].strip():
                name = bundle['name'].strip()
            # An approval belongs to its owner's desktop. Import drops it too, so
            # never report a bundle as valid that Studio would then refuse.
            if isinstance(bundle.get('grants'), dict):
                bundle['grants'].pop('cross_taint_owner_approved', None)
        try:
            result = widgets.validate_widget_bundle(bundle, source_code=source)
        except (ArithmeticError, AttributeError, LookupError, RecursionError, TypeError, ValueError) as exc:
            raise _Invalid('$', f'Cannot check this manifest ({type(exc).__name__}).',
                           'Check the type of each field against the widget schema.') from None
    except _Invalid as exc:
        result = dict(valid=False, elapsed_ms=0.0, errors=[exc.report], cells=[])
    report = dict(result, path=str(path), name=name, **_checks(result))
    report['lines'] = _validation_lines(name, report)
    importable = path if path.is_dir() or path.suffix == ARCHIVE else path.parent if path.name == 'widget.json' else None
    report['actions'] = ([('/widgets import ' + shlex.quote(str(importable)), 'Preview in Studio')]
                         if report['valid'] and importable else [])
    return report


def paths(archives=False):
    """Widget folders and bundles in the current folder for the console picker."""
    rows = {}
    try:
        with os.scandir() as entries:
            for item in sorted(entries, key=lambda e: e.name.casefold()):
                if item.name.startswith(('.', '-')) or not item.name.isprintable():
                    continue
                if (Path(item.name)/'widget.json').is_file():
                    rows[item.name] = ('', 'Widget folder')
                elif item.is_file() and item.name.endswith(ARCHIVE):
                    rows[item.name] = ('', 'Widget bundle')
                elif not archives and item.is_file() and item.name.endswith('.json'):
                    rows[item.name] = ('', 'JSON manifest')
    except OSError:
        pass
    return rows


# Shared presentation.

def _checks(result):
    cells = result.get('cells') or []
    return dict(cells_passed=sum(bool(c['passed']) for c in cells), cell_count=len(cells))


def _diagnostics(result):
    return [f'{e["path"]}: {e["error"]} — {e["fix"]}' for e in result.get('errors') or ()]


def _validation_lines(name, result):
    checks = _checks(result)
    cells = (f'{checks["cells_passed"]}/{checks["cell_count"]} cells' if checks['cell_count']
             else 'layout not checked')
    problems = _diagnostics(result)
    count = f'{len(problems)} problem' + ('' if len(problems) == 1 else 's')
    lines = [f'{"✓" if result["valid"] else "✗"} {name} · {"valid" if result["valid"] else count}'
             f' · {cells} · {result["elapsed_ms"]} ms', *problems]
    contrast = result.get('contrast') or {}
    for scheme in ('light', 'dark'):
        ratios = [f'{key.partition(".")[2]} {value}:1' for key, value in contrast.items()
                  if key.startswith(scheme + '.')]
        if ratios:
            lines.append(f'Contrast {scheme} · ' + ' · '.join(ratios))
    return lines


# Shell side. Call these on the main loop, after the server's lock checks.

def _broker(desktop):
    broker = getattr(desktop, 'widgets', None)
    if broker is None:
        raise RuntimeError('Desktop Widgets service is unavailable.')
    return broker


def _ok(result, fallback):
    """Turn a broker refusal into one message, with the first problems it found."""
    if not result.get('ok'):
        details = _diagnostics(result.get('validation') or {})[:3]
        raise ValueError(' '.join([str(result.get('error') or fallback), *details]))
    return result


def _state(row, snap):
    if row['parked']:
        return 'parked'
    if not row['visible']:
        shown = snap['desktop_enabled'] or snap['quick_peek']
        return 'parked' if shown else 'hidden'
    return 'covered' if row['occluded'] else 'visible'


def _row(row, snap):
    provenance = row['provenance']
    return dict(id=row['widget_id'], name=row['name'], size=row['size'], output=row['output'],
                display=row['display_label'], parked=row['parked'],
                x=row['x'], y=row['y'], scene=row['scene'] or 'all', moment=row['moment'],
                occluded=row['occluded'], state=_state(row, snap),
                provenance={key: provenance[key] for key in ('reads', 'network', 'wakes', 'updated')},
                error=provenance.get('error') or '')


def _display(row):
    """Name the bay's display. Identical monitors already carry the connector in their label."""
    name, label = row['output'], row['display']
    if row['parked']:
        return f'{name or "Display"} disconnected'
    if name and label and name not in label:
        return f'{label} [{name}]'
    return label or name


def _position(row):
    return f'{_display(row)} ({row["x"]}, {row["y"]})'.strip()


def _find(broker, wid):
    snap = broker.snapshot_for_ui()
    for row in snap['widgets']:
        if row['widget_id'] == wid:
            return row, snap
    raise ValueError('No widget with that ID. Use widgets list.')


def _list(broker):
    snap = broker.snapshot_for_ui()
    rows = [_row(row, snap) for row in snap['widgets']]
    enabled, peek, scene = snap['desktop_enabled'], snap['quick_peek'], snap['active_scene']
    lines = [f'Desktop widgets {"on" if enabled else "off"} · Quick Peek {"on" if peek else "off"}'
             + (f' · Scene {scene}' if scene else '')]
    for row in rows:
        lines.append(f'{row["id"]}   {row["name"]} · {row["size"]} · {_position(row)} · '
                     f'Scene {row["scene"]} · {MOMENTS.get(row["moment"], row["moment"])} · {row["state"]}')
        lines.append(f'    {row["provenance"]["reads"]} {row["provenance"]["network"]}')
        if row['error']:
            lines.append(f'    {row["error"]}')
    actions = [('/widgets show ' + shlex.quote(row['id']), 'Inspect ' + row['name']) for row in rows]
    if rows:
        actions += [('/widgets peek', 'Toggle Quick Peek'),
                    ('/widgets disable', 'Hide desktop widgets') if enabled else
                    ('/widgets enable', 'Show desktop widgets')]
    else:
        lines.append('No widgets placed on the desktop.')
    if snap.get('can_undo_remove'):
        actions.append(UNDO)
    actions.append(('/widgets browse', 'Browse widgets'))
    displays = [dict(output=out['name'], label=out['label']) for out in snap['outputs'] if out['name']]
    return dict(enabled=enabled, quick_peek=peek, active_scene=scene, widgets=rows, displays=displays,
                lines=lines, actions=actions)


def _show(broker, wid):
    raw, snap = _find(broker, wid)
    row = _row(raw, snap)
    settings = raw['settings_values']
    origin = row['provenance']
    lines = [f'{row["name"]} · {row["id"]}',
             f'Size · {row["size"]} · {raw["width"]} × {raw["height"]}',
             f'Display · {_display(row)}' + (' · returns when you reconnect it' if row['parked'] else ''),
             f'Position · {row["x"]}, {row["y"]}',
             f'Scene · {row["scene"]}',
             f'Moment · {MOMENTS.get(row["moment"], row["moment"])}',
             f'State · {row["state"]}',
             *(f'Setting · {key} = {value if isinstance(value, str) else json.dumps(value, ensure_ascii=False)}'
               for key, value in settings.items()),
             origin['reads'], origin['network'], origin['wakes'], origin['updated']]
    if row['error']:
        lines.append('Problem · ' + row['error'])
    target = shlex.quote(wid)
    actions = [('/widgets scene ' + target, 'Choose a scene')]
    if row['scene'] != 'all':
        actions.append((f'/widgets scene {target} all', 'Show in every scene'))
    if len(snap['outputs']) > 1:
        actions += [(f'/widgets move {target} {shlex.quote(out["name"])}', 'Move to ' + out['label'])
                    for out in snap['outputs'] if row['parked'] or out['name'] != row['output']]
    actions += [('/widgets peek', 'Toggle Quick Peek'), ('/widgets remove ' + target, 'Remove ' + row['name'])]
    return dict(widget=dict(row, settings=settings), lines=lines, actions=actions)


def visibility(broker, enabled):
    _ok(broker.set_desktop_enabled(enabled), 'Could not change desktop widgets.')
    return dict(enabled=enabled, lines=[
        'Desktop widgets on' if enabled else 'Desktop widgets off · layout and settings kept'],
        actions=[('/widgets disable', 'Hide desktop widgets') if enabled else
                 ('/widgets enable', 'Show desktop widgets')])


def peek(broker):
    broker.toggle_quick_peek()
    snap = broker.snapshot_for_ui()
    if not snap['widgets']:
        line = 'No widgets placed. Opening Browse Widgets'
    else:
        line = 'Quick Peek ' + ('on' if snap['quick_peek'] else 'off')
    return dict(quick_peek=snap['quick_peek'], lines=[line], actions=[('/widgets peek', 'Toggle Quick Peek')])


def _create(broker, prompt):
    if not prompt:
        broker.show_studio(mode='create')
        return dict(lines=['Opening Create My Widget'])
    broker.show_studio(mode='create')   # first, so a connected assistant is found
    result = _ok(broker.start_studio_draft(prompt, refine=False), 'Could not create a draft.')
    if result.get('working'):
        return dict(working=True, agent=result['agent'],
                    lines=[f"{result['agent']} is making it. Create My Widget shows the draft when it is ready."])
    bundle, validation = result['bundle'], result['validation']
    return dict(draft=bundle, summary=result['summary'], stamp=result['stamp'],
                validation=dict(valid=validation['valid'], elapsed_ms=validation['elapsed_ms'],
                                errors=validation['errors'], **_checks(validation)),
                lines=[result['summary'], *_validation_lines(bundle['name'], validation)[:1],
                       'Review the draft in Studio before adding it to the desktop.'])


def _import(broker, path):
    if not Path(path).is_absolute():
        raise ValueError('Expected an absolute path.')
    result = _ok(broker.import_widget_preview(path, raise_studio=True), 'Could not import this bundle.')
    draft = broker.snapshot_for_ui()['draft']
    origin = draft['provenance']
    validation = result['validation']
    return dict(path=path, name=draft['name'], reads=origin['reads'], network=origin['network'],
                validation=dict(valid=validation['valid'], elapsed_ms=validation['elapsed_ms'], **_checks(validation)),
                lines=[f'Previewing {draft["name"]} in Studio · nothing granted yet',
                       f'If you add it · {origin["reads"]} {origin["network"]}'])


def _match_display(displays, text):
    """Find a display by connector or label, or by any unambiguous part of either."""
    wanted = text.casefold()
    named = [(out, (out['name'].casefold(), out['label'].casefold())) for out in displays if out['name']]
    found = ([out for out, names in named if wanted in names]
             or [out for out, names in named if any(wanted in name for name in names)])
    if wanted and len(found) == 1:
        return found[0]
    choices = ', '.join(f'{out["name"]} ({out["label"]})' for out in found or (out for out, _ in named))
    problem = 'More than one display matches' if wanted and found else 'No connected display matches'
    raise ValueError(f'{problem} “{text}”. Choose one of: {choices or "none connected"}.')


def _move(broker, wid, target):
    row, snap = _find(broker, wid)
    out = _match_display(snap['outputs'], target)
    already = not row['parked'] and row['output'] == out['name']
    result = _ok(broker.set_widget_output(wid, out['name']), 'Could not move the widget.')
    place = _position(_row(_find(broker, wid)[0], snap))
    actions = [('/widgets show ' + shlex.quote(wid), 'Inspect ' + row['name'])]
    if not already and not row['parked']:
        actions.insert(0, (f'/widgets move {shlex.quote(wid)} {shlex.quote(row["output"])}', 'Move it back'))
    return dict(id=wid, output=result['output'], display=out['label'], x=result['x'], y=result['y'],
                lines=[f'{row["name"]} {"is already on" if already else "→"} {place}'], actions=actions)


def _bind_scene(broker, wid, target):
    row, _ = _find(broker, wid)
    everywhere = target in ('all', 'none')
    if not everywhere:
        import console_scenes
        if target not in console_scenes._library()[1]:
            raise ValueError('No such scene. Use scene list to see saved names.')
    broker._handle_client_op({'op': 'widget_scope', 'widget_id': wid, 'scene': '' if everywhere else target})
    scene = _find(broker, wid)[0]['scene'] or 'all'
    line = f'{row["name"]} → every scene' if everywhere else f'{row["name"]} → only while {target} is active'
    return dict(id=wid, scene=scene, lines=[line],
                actions=[('/widgets show ' + shlex.quote(wid), 'Inspect ' + row['name'])])


def _set_visibility_scope(broker, wid, scope):
    row, _ = _find(broker, wid)
    if scope not in VISIBILITY_SCOPES:
        raise ValueError('Choose desktop, lock_screen, or both.')
    result = broker._handle_client_op({'op': 'widget_scope', 'widget_id': wid, 'visibility': scope})
    if isinstance(result, dict) and not result.get('ok', True):
        raise ValueError(str(result.get('error') or 'Could not update visibility.'))
    updated = _find(broker, wid)[0]
    label = updated.get('visibility_label') or scope
    return dict(id=wid, visibility=updated.get('visibility', scope),
                lines=[f'{row["name"]} → {label}'],
                actions=[('/widgets show ' + shlex.quote(wid), 'Inspect ' + row['name'])])


def _remove(broker, wid):
    row, _ = _find(broker, wid)
    _ok(broker.remove_widget(wid), 'Could not remove the widget.')
    return dict(removed=wid, name=row['name'], lines=[f'Removed {row["name"]} · {wid}'], actions=[UNDO])


def _undo(broker):
    wid = _ok(broker.undo_remove_widget(), 'Nothing to undo.')['widget_id']
    name = _find(broker, wid)[0]['name']
    return dict(restored=wid, name=name, lines=[f'Restored {name} · {wid}'],
                actions=[('/widgets show ' + shlex.quote(wid), 'Inspect ' + name)])


def pinned(desktop, scene):
    """Live widgets limited to a scene. The broker compares scene names without case."""
    broker = getattr(desktop, 'widgets', None)
    if broker is None:
        return []
    return [dict(id=row['widget_id'], name=row['name']) for row in broker.snapshot_for_ui()['widgets']
            if row['scene'].casefold() == scene.casefold()]


def handle(desktop, args):
    broker = _broker(desktop)
    match args:
        case [] | ['list']:
            return _list(broker)
        case ['show', wid]:
            return _show(broker, wid)
        case [word] if word in VISIBILITY:
            return visibility(broker, VISIBILITY[word])
        case ['peek']:
            return peek(broker)
        case ['browse']:
            broker.show_studio(mode='browse')
            return dict(lines=['Opening Browse Widgets'])
        case ['create', *words]:
            return _create(broker, ' '.join(words).strip())
        case ['import', path]:
            return _import(broker, path)
        case ['move', wid, *words] if words:
            return _move(broker, wid, ' '.join(words).strip())
        case ['scene', wid, target]:
            return _bind_scene(broker, wid, target)
        case ['visibility', wid, scope]:
            return _set_visibility_scope(broker, wid, scope)
        case ['remove', wid]:
            return _remove(broker, wid)
        case ['undo']:
            return _undo(broker)
    raise ValueError(USAGE)
