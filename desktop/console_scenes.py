# SPDX-License-Identifier: GPL-2.0-or-later
"""Desktop console window commands and named layouts with opt-in restore actions.

Use the compositor's private session snapshot for placement, never the switcher
thumbnail or a saved window title. Only the live shell holds view identities.
"""
from collections import Counter
import hashlib
import json
import os
from pathlib import Path
import secrets
import stat

from gi.repository import GLib

from appearance import VALID_MODES
import console_scene_options as options
import console_widgets
import session_restore as restore
import tile_pairs as tiles
from workspace_names import current_name


# Give startup views time to settle, within the console request timeout.
LAUNCH_SETTLE_MS = 1000


def _name(raw):
    name = raw.strip()
    if not name or not name.isprintable() or len(name.encode()) > 32:
        raise ValueError('Use a printable name of up to 32 UTF-8 bytes.')
    return name


def _one(items, noun):
    if len(items) != 1:
        if not items:
            raise ValueError(f'No matching {noun}.')
        raise ValueError(f'Multiple matching {noun}s. Use a number from the list.')
    return items[0]


def _desk(desktop, target):
    desks = desktop.workspaces.workspaces
    key = target.removeprefix('@').casefold()
    if key.isdecimal():
        return _one([w for w in desks if w['number'] == int(key)], 'workspace')
    return _one([w for w in desks if w['name'].casefold() == key], 'workspace')


def _sent(ok):
    if not ok:
        raise ValueError('Lost the compositor connection. Check the current layout before retrying.')


def _count(n, noun):
    return f'{n} {noun}' if n == 1 else f'{n} {noun}s'


def _workspace(desktop, args):
    ws = desktop.workspaces
    desks = ws.workspaces
    match args:
        case [] | ['list']:
            lines = [f'{"●" if w["active"] else " "}  {w["number"]}  {w["name"]}  ·  {_count(w["windows"], "window")}'
                     for w in desks]
            return dict(lines=lines, workspaces=desks, active=ws.active + 1)
        case ['switch', key]:
            target = _desk(desktop, key)
            _sent(ws.switch(ws_id=target['id']))
            line = f'Switching to {target["name"]}'
        case ['create'] | ['create', _]:
            if ws.count >= ws.max_count:
                raise ValueError('Workspace limit reached.')
            name = _name(args[1]) if len(args) > 1 else None
            _sent(ws.create(name))
            line = f'Creating {name or "a new workspace"}'
        case ['rename', key, raw]:
            target, name = _desk(desktop, key), _name(raw)
            _sent(ws.rename(target['index'], name))
            line = f'Renaming {target["name"]} to {name}'
        case _:
            raise ValueError('Use workspace list, switch DESK, create [NAME] or rename DESK NAME.')
    return dict(lines=[line])


def _eligible(win, windows):
    if any(win.get(k) for k in ('transient', 'unresponsive', 'fullscreen', 'minimized',
                                'pip', 'omnipresent', 'return_placement')):
        return False
    return (restore.valid_placement(win.get('placement'))
            and not any(w.get('parent_id') == win['id'] and not w.get('minimized') for w in windows))


def _layout(win):
    return dict(app=win['app_id'], placement=list(win['placement']),
                maximized=bool(win.get('maximized')), tile=win.get('tile'))


def _same_layout(win, goal):
    # Labels are local to each restore. Only the geometry is comparable.
    return (win['app_id'] == goal['app'] and win.get('placement') == goal['placement']
            and bool(win.get('maximized')) == goal['maximized']
            and (win.get('tile') or [])[1:] == (goal.get('tile') or [])[1:])


def _describe(slot):
    if slot['maximized']:
        return 'maximized'
    if slot['tile']:
        _, layout, cell, *_ = slot['tile']
        return tiles.LAYOUTS[layout][1][cell][-1]
    return 'floating'


def _place(desktop, plan, dest, labels=None):
    """Send moves and placements on one ordered socket. Free swapped cells first."""
    commands = []
    if labels is None:
        labels = {}
    if dest != desktop.workspaces.active:
        commands.append(f'switch_workspace {dest}')
    for win, goal in plan:
        if win.get('tile'):
            args = [win['id'], *win['placement'], 0, 0]
            commands.append('restore_view ' + ' '.join(map(str, args)))
        if win['workspace'] != dest:
            commands.append(f'move_view_workspace {win["id"]} {dest}')
    for win, goal in plan:
        args = [win['id'], *goal['placement'], int(goal['maximized']), 0]
        if goal['tile']:
            group, *geometry = goal['tile']
            if group not in labels:
                labels[group] = desktop.tile_pairs._next_restore_label()
            args.extend([labels[group], *geometry])
        commands.append('restore_view ' + ' '.join(map(str, args)))
    for cmd in commands:
        _sent(desktop.switcher.send_command(cmd))


def _tile(desktop, windows, win, position):
    if win['workspace'] != desktop.workspaces.active:
        raise ValueError('Switch to the window’s workspace before tiling.')
    target = dict(_layout(win), maximized=position == 'maximize', tile=None)
    if position in ('restore', 'maximize'):
        return [(win, target)]
    cells = {'left': (tiles.LAYOUT_PAIR, 0), 'right': (tiles.LAYOUT_PAIR, 1),
             'top': (tiles.LAYOUT_STACK, 0), 'bottom': (tiles.LAYOUT_STACK, 1)}
    if position not in cells:
        raise ValueError('Choose left, right, top, bottom, maximize or restore.')
    layout, cell = cells[position]
    target['tile'] = [1, layout, cell, *tiles.default_cuts(layout)]
    plan = [(win, target)]
    for other in windows:
        if (other is win or other['workspace'] != win['workspace']
                or other.get('output') != win.get('output') or not other.get('tile')):
            continue
        tile = other['tile']
        if tile[1] != layout or tile[2] == cell or not _eligible(other, windows):
            raise ValueError('That cell is occupied. Restore the other window first.')
        # Join the existing divider at its current ratio using one fresh label.
        target['tile'] = [*tile[:2], cell, *tile[3:]]
        plan.append((other, _layout(other)))
    return plan


def _windows(desktop, args, windows):
    def app(w):
        return desktop.switcher.resolver.display_name(w['app_id'], '', w.get('instance', ''))

    match args:
        case [] | ['list']:
            rows = [dict(id=w['id'], title=w.get('title', ''), app_id=w['app_id'], app=app(w),
                         workspace=w['workspace'] + 1, focused=w['focused'], minimized=w['minimized'],
                         placement='minimized' if w['minimized'] else _describe(_layout(w)) if 'placement' in w else 'floating')
                    for w in windows]
            lines = [f'@{w["id"]}  {w["app"]}  ·  {w["title"]}  ·  {w["workspace"]}  ·  {w["placement"]}'
                     for w in rows]
            return dict(lines=lines or ['No open windows.'], windows=rows)
        case ['focus', _] | ['move' | 'tile', _, _]:
            key = args[1].removeprefix('@').casefold()
        case _:
            raise ValueError('Use windows list, focus TARGET, move TARGET DESK or tile TARGET POSITION.')
    if key.isdecimal():
        matches = [w for w in windows if w['id'] == int(key)]
    else:
        matches = [w for w in windows if key and key in (w['app_id'].casefold(), app(w).casefold())]
    win = _one(matches, 'window')
    wid = win['id']
    if args[0] == 'focus':
        if not win['omnipresent'] and win['workspace'] != desktop.workspaces.active:
            _sent(desktop.switcher.send_command(f'switch_workspace {win["workspace"]}'))
        _sent(desktop.switcher.focus_view(wid))
        return dict(lines=[f'Focusing {app(win)}'], id=wid)
    if not _eligible(win, windows):
        raise ValueError('This window cannot be moved in its current state.')
    if args[0] == 'move':
        dest = _desk(desktop, args[2])
        if win['workspace'] != dest['index']:
            _sent(desktop.workspaces.move_window(wid, index=dest['index'], follow=False))
        return dict(lines=[f'{app(win)} → {dest["name"]}'], id=wid)
    plan = _tile(desktop, windows, win, args[2])
    _place(desktop, plan, win['workspace'])
    return dict(lines=[f'{app(win)} → {args[2]}'], id=wid, _verify=plan)


def _library():
    directory = Path(os.getenv('XDG_CONFIG_HOME') or Path.home() / '.config') / 'lumenstep'
    path = directory / 'scenes.json'
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        with os.fdopen(fd, 'rb') as stream:
            info = os.fstat(fd)
            if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid():
                raise ValueError('Expected a regular scene library owned by this user.')
            raw = stream.read(restore.MAX_BYTES + 1)
    except FileNotFoundError:
        return path, {}
    try:
        data = json.loads(raw)
        if len(raw) <= restore.MAX_BYTES and data['version'] == 1 and isinstance(data['scenes'], dict):
            return path, data['scenes']
    except (KeyError, TypeError, ValueError, RecursionError):
        pass
    raise ValueError('Cannot read the scene library. The original file is unchanged.')


def _valid_tile(tile):
    return tile is None or (restore.valid_tile(tile) and tile[1] < tiles.LAYOUT_FULL
                            and tile[2] < tiles.cell_count(tile[1])
                            and tiles.valid_cuts(tile[1], tile[3:]))


def _validate(scene):
    # Stored data is untrusted. Never interpolate names or unchecked fields into IPC.
    try:
        if not (isinstance(scene['desk'], str) and scene['mode'] in VALID_MODES
                and type(scene['dnd']) in (bool, type(None)) and isinstance(scene['windows'], list)):
            raise ValueError
        if type(scene.get('session_count', 0)) is not int or scene.get('session_count', 0) < 0:
            raise ValueError
        seen = set()
        for slot in scene['windows']:
            if (not isinstance(slot['app'], str) or slot['app'] in seen
                    or not restore.valid_placement(slot['placement']) or type(slot['maximized']) is not bool):
                raise ValueError
            seen.add(slot['app'])
            if not _valid_tile(slot['tile']):
                raise ValueError
        options.validate(scene, seen)
    except (TypeError, KeyError, ValueError):
        raise ValueError('Invalid scene data. No changes made.') from None


def _prefs(desktop):
    return dict(mode=desktop.settings.appearance.state['mode'],
                dnd=None if getattr(desktop.notifications, 'dnd_until', 0) else desktop.notifications.dnd)


def _connection(desktop):
    # labwc assigns increasing 64-bit view IDs. Never compare them across
    # switcher reconnects, including a confirmation held over a shell restart.
    sock = desktop.switcher.sock
    previous, epoch = getattr(desktop, 'console_connection', (None, None))
    if previous is not sock or not epoch:
        epoch = secrets.token_hex(16)
        desktop.console_connection = sock, epoch
    return epoch


def _save(desktop, windows, *, reviewed=False):
    if reviewed:
        from console_layout_backend import _visible
    desks = desktop.workspaces
    desk = desks.workspaces[desks.active]['name']
    if sum(w['name'] == desk for w in desks.workspaces) != 1:
        raise ValueError('Give this workspace a unique name before saving a scene.')
    slots, skipped, groups, targets = [], [], {}, []
    counts = Counter(w['app_id'] for w in windows)
    ids = Counter(w['id'] for w in windows)
    for w in windows:
        if w['workspace'] != desks.active:
            continue
        if reviewed and not _visible(w):
            skipped.append('Private or temporary window')
            continue
        app = w['app_id']
        if (not app or app.casefold() in restore.EXCLUDED or not _eligible(w, windows)
                or not w['id'] or ids[w['id']] != 1 or not _valid_tile(w.get('tile'))):
            skipped.append(f'@{w["id"]} {app or "Window"} · unavailable')
            continue
        slot = _layout(w)
        if slot['tile']:
            group, *geometry = slot['tile']
            slot['tile'] = [groups.setdefault(group, len(groups) + 1), *geometry]
        targets.append((w['id'], slot))
        if counts[app] == 1:
            slots.append(slot)
    scene = dict(desk=desk, windows=slots, **_prefs(desktop))
    if len(targets) > len(slots):
        # The v1 file keeps only unambiguous app layouts. Never persist live
        # IDs, even if several eligible windows share a single app ID.
        scene['session_count'] = len(targets) - len(slots)
    return scene, targets, skipped


def _scene(desktop, args, windows, overrides=()):
    path, library = _library()
    if args in ([], ['list']):
        scenes = sorted(library, key=str.casefold)
        return dict(lines=scenes or ['No scenes. Use scene save NAME to save this desk.'], scenes=scenes)
    preview = args[2:] == ['--dry-run']
    revision = args[3] if len(args) == 4 and args[2] == '--revision' else None
    if not ((len(args) == 2 and args[0] in ('show', 'remove'))
            or (len(args) == 4 and args[0] == 'edit')
            or (args[0] in ('apply', 'save') and (len(args) == 2 or preview or revision is not None))):
        raise ValueError('Use scene list, save NAME, show NAME, edit NAME FIELD VALUE, '
                         'apply NAME [--dry-run] or remove NAME.')
    action, name = args[0], _name(args[1])
    if not hasattr(desktop, 'console_scene_bindings'):
        desktop.console_scene_bindings = {}
    bindings = desktop.console_scene_bindings
    if action == 'save':
        reviewed = preview or revision is not None
        if reviewed and desktop.notifications.private():
            raise ValueError('Stop screen sharing before saving this arrangement.')
        if name in library:
            raise ValueError('Scene already exists. Choose another name or remove the old scene first.')
        scene, targets, skipped = _save(desktop, windows, reviewed=reviewed)
        _validate(scene)
        if reviewed:
            review = [_connection(desktop), desktop.workspaces.active_id, name, scene, targets, skipped]
            fingerprint = hashlib.sha256(json.dumps(review, sort_keys=True).encode()).hexdigest()
            if preview:
                lines = [f'{current_name(scene["desk"])} · {scene["mode"]} appearance']
                if scene['dnd'] is not None:
                    lines.append(f'Do Not Disturb · {"on" if scene["dnd"] else "off"}')
                portable = {s['app'] for s in scene['windows']}
                for wid, slot in targets:
                    suffix = '' if slot['app'] in portable else ' · this session only'
                    lines.append(f'@{wid} {slot["app"]} · {_describe(slot)}{suffix}')
                lines.extend('Skipped · ' + item for item in skipped)
                return dict(lines=lines, preview=True, revision=fingerprint)
            if revision != fingerprint:
                raise ValueError('Arrangement changed. Review the scene again.')
        library[name] = scene
        restore.save(dict(version=1, scenes=library), path)
        bindings[name] = (_connection(desktop), scene, targets)
        lines = [f'Saved {name} · {_count(len(targets), "window")}']
        if count := scene.get('session_count'):
            lines.append(f'{_count(count, "window")} · this session only (shared app IDs)')
        return dict(lines=[*lines, *skipped], scene=scene, skipped=skipped)
    if name not in library:
        raise ValueError('No such scene. Use scene list to see saved names.')
    if action == 'remove':
        del library[name]
        restore.save(dict(version=1, scenes=library), path)
        bindings.pop(name, None)
        return dict(lines=[f'Removed {name}'])
    scene = library[name]
    _validate(scene)
    skipped = []
    if name in bindings:
        epoch, original, targets = bindings[name]
        if epoch != _connection(desktop) or scene != original:
            targets = []
            skipped.append('Cannot identify the original windows · save a new scene to include them')
    else:
        targets = [(None, s) for s in scene['windows']]
    if action == 'edit':
        field, value = args[2:]
        updated = scene.copy()
        if field == 'workspace':
            desk = _desk(desktop, value)
            _one([w for w in desktop.workspaces.workspaces if w['name'] == desk['name']], 'workspace')
            updated['desk'] = desk['name']
        else:
            options.edit(updated, field, value, desktop.settings)
        _validate(updated)
        library[name] = updated
        restore.save(dict(version=1, scenes=library), path)
        if name in bindings and not skipped:
            bindings[name] = (_connection(desktop), updated, targets)
        scene = updated
    # A later login can bind newly launched views, but cannot recover layouts
    # that were deliberately kept out of the scene file.
    if not skipped and len(targets) == len(scene['windows']) and (count := scene.get('session_count')):
        skipped.append(f'{_count(count, "window")} · only available in the original session')
    if action in ('show', 'edit'):
        lines = [f'{name} · {current_name(scene["desk"])} · {scene["mode"]}']
        if action == 'edit':
            lines.insert(0, f'Updated {name} · {field}')
        lines.extend(options.describe(scene))
        if scene['dnd'] is not None:
            lines.append(f'Do Not Disturb · {"on" if scene["dnd"] else "off"}')
        lines.extend(f'{s["app"]} · {_describe(s)}' for s in scene['windows'])
        portable = {s['app'] for s in scene['windows']}
        for wid, slot in targets:
            if slot['app'] not in portable:
                lines.append(f'@{wid} {slot["app"]} · {_describe(slot)} · this session only')
        result = dict(lines=lines, scene=scene, skipped=skipped)
        if action == 'show' and (widgets := console_widgets.pinned(desktop, name)):
            lines.append(f'{_count(len(widgets), "widget")} · ' + ', '.join(w['name'] for w in widgets))
            result['widgets'] = widgets
        lines.extend(skipped)
        return result
    return _apply(desktop, windows, scene, name, preview, revision, targets, skipped, overrides)


def _preferences(desktop, changes, skipped):
    for key, (_, value) in list(changes.items()):
        try:
            if key == 'mode':
                desktop.settings.appearance.set_mode(value)
            else:
                desktop.notifications.set_preference('dnd', value)
        except (OSError, ValueError):
            del changes[key]
            skipped.append(f'Could not save {key}')
    if changes and desktop.settings.channel:
        desktop.settings.publish()


def _apply(desktop, windows, scene, name, preview, revision, targets, skipped, overrides):
    ws = desktop.workspaces
    desk = _one([w for w in ws.workspaces if w['name'] == current_name(scene['desk'])], 'workspace')
    current = _prefs(desktop)
    # A separate reviewed plan step owns these settings. Avoid binding this
    # preview to a value that an earlier step is explicitly going to change.
    if 'quiet' in overrides:
        current.pop('dnd')
    if 'theme' in overrides:
        current.pop('mode')
    prefs = {k: (v, scene[k]) for k, v in current.items()
             if v is not None and scene[k] is not None and v != scene[k]}
    plan, matched, launches = [], {}, []
    if 'dnd' in current and current['dnd'] is None:
        skipped.append('Keeping timed Do Not Disturb')
    for wid, slot in targets:
        app = slot['app']
        label = f'@{wid} {app}' if wid is not None else app
        matches = [w for w in windows if w['app_id'] == app and (wid is None or w['id'] == wid)]
        for win in matches:
            matched[win['id']] = {key: win.get(key) for key in (
                'app_id', 'workspace', 'placement', 'maximized', 'tile', 'minimized', 'fullscreen')}
        if not matches:
            try:
                request = options.plan_launch(desktop, scene, slot, windows)
            except ValueError as exc:
                skipped.append(str(exc))
                continue
            if request:
                launches.append(request)
            else:
                skipped.append(f'{label} · original window closed' if wid is not None else f'{app} · not open')
            continue
        if len(matches) > 1:
            skipped.append(f'{label} · multiple matching windows')
            continue
        if not _eligible(matches[0], windows) or not _valid_tile(matches[0].get('tile')):
            skipped.append(f'{label} · unavailable')
            continue
        win = matches[0]
        if win['workspace'] != desk['index']:
            if win.get('tile'):
                skipped.append(f'{label} · tiled on another workspace')
                continue
        elif _same_layout(win, slot):
            continue
        plan.append((win, slot))
    switch = ws.active_id != desk['id']
    details = [f'Switch to {desk["name"]}'] if switch else []
    details.extend(f'@{w["id"]} {w["app_id"].removeprefix("Lumen")} → {desk["name"]} · {_describe(s)}'
                   for w, s in plan)
    audio = scene.get('audio', {}).copy()
    if 'audio' in overrides:
        audio.pop('sink', None)
    routes, route_details = options.plan_routes(desktop.settings, audio, skipped)
    awake = None if 'awake' in overrides else options.plan_awake(desktop.settings, scene, skipped)
    # A terminal may hold a preview open while windows close or settings change.
    # Bind the review to the exact participants without retaining window titles.
    epoch = _connection(desktop)
    review = [epoch, name, scene, targets, current, desk['id'], ws.active_id, ws.last_switch['seq'],
              [w['id'] for w in ws.workspaces], matched, skipped, prefs, details, launches, routes, route_details, awake,
              overrides]
    fingerprint = hashlib.sha256(json.dumps(review, sort_keys=True).encode()).hexdigest()
    if revision is not None and revision != fingerprint:
        raise ValueError('Scene or desktop changed. Preview the scene again.')
    changed = bool(switch or prefs or plan or routes or awake or launches)
    started = []
    if not preview:
        if getattr(desktop, 'widgets', None) is not None:
            desktop.widgets.set_active_scene(name)
    if not preview and changed:
        before = {w['id']: (ws.workspaces[w['workspace']]['id'], _layout(w), slot) for w, slot in plan}
        previous = getattr(desktop, 'console_undo', None)
        desktop.console_undo = dict(name=name, epoch=epoch, prefs=prefs, routes=routes, before=before, awake=None,
                                    active=ws.active_id, desk=desk['id'], opened=[],
                                    switch_seq=ws.last_switch['seq'] + int(switch))
        labels = {}
        _place(desktop, plan, desk['index'], labels)
        _preferences(desktop, prefs, skipped)
        options.apply_routes(desktop.settings, routes, skipped)
        if awake:
            awake = desktop.console_undo['awake'] = options.apply_awake(desktop.settings, awake, skipped)
        started = options.launch(desktop, launches, skipped)
        desktop.console_undo['opened'] = [slot['app'] for _, slot in started]
        changed = bool(switch or prefs or plan or routes or awake or started)
        if not changed:
            desktop.console_undo = previous
    details.extend(route_details[kind] for kind in routes)
    for title, slot, document, _ in launches:
        if preview or any(s == slot for _, s in started):
            source = f'{title} · {document}' if document else title
            details.append(f'Open {source} → {desk["name"]} · {_describe(slot)} (stays open on undo)')
    if awake:
        details.append('Keep Awake → ' + ('on' if scene['awake'] else 'off'))
    if 'mode' in prefs:
        details.append(f'Appearance → {scene["mode"]}')
    if 'dnd' in prefs:
        details.append(f'Do Not Disturb → {"on" if scene["dnd"] else "off"}')
    header = 'Preview' if preview else 'Applying' if changed else 'No changes'
    result = dict(lines=[f'{header} · {name}', *details, *skipped], preview=preview,
                  changes=details, skipped=skipped)
    if preview:
        result['revision'] = fingerprint
    else:
        result['_verify'] = plan
        if started:
            result['_opened'] = (desktop.console_undo, started, labels, scene, targets)
    return result


def _undo(desktop, windows):
    saved = getattr(desktop, 'console_undo', None)
    if not saved or saved['epoch'] != _connection(desktop):
        raise ValueError('No scene to undo in this session.')
    ws = desktop.workspaces
    indexes = {w['id']: w['index'] for w in ws.workspaces}
    current = _prefs(desktop)
    plan, moves, skipped, prefs = [], [], [], {}
    for key, (old, expected) in saved['prefs'].items():
        if current[key] == expected:
            prefs[key] = expected, old
        else:
            skipped.append(f'Kept later change to {key}')
    by_id = {w['id']: w for w in windows}
    for wid, (source, old, expected) in saved['before'].items():
        win = by_id.get(wid)
        if (source not in indexes or win is None or not _eligible(win, windows)
                or win['workspace'] != indexes.get(saved['desk']) or not _same_layout(win, expected)
                or ws.active_id != saved['desk']):
            skipped.append(f'@{wid} {old["app"]} · changed or unavailable')
            continue
        plan.append((win, old))
        if source != saved['desk']:
            moves.append(f'move_view_workspace {wid} {indexes[source]}')
    if (saved['active'] != saved['desk'] and ws.active_id == saved['desk']
            and saved['active'] in indexes and ws.last_switch['seq'] == saved['switch_seq']):
        moves.append(f'switch_workspace {indexes[saved["active"]]}')
    _place(desktop, plan, ws.active)
    for cmd in moves:
        _sent(desktop.switcher.send_command(cmd))
    _preferences(desktop, prefs, skipped)
    options.apply_routes(desktop.settings, saved['routes'], skipped, undo=True)
    awake = bool(saved['awake']) and options.undo_awake(desktop.settings, saved['awake'], skipped)
    desktop.console_undo = None
    count = len(prefs) + len(saved['routes']) + int(awake)
    lines = [f'Undo {saved["name"]} · {_count(len(plan), "window")} · {_count(count, "setting")}']
    if saved['opened']:
        lines.append('Left open · ' + ', '.join(saved['opened']))
    return dict(lines=[*lines, *skipped],
                skipped=skipped, _verify=plan)


def handle(desktop, argv, windows=None):
    if desktop.capture.locked() or desktop.file_manager._session_modal_blocking():
        raise ValueError('Unlock the desktop or finish the session dialog first.')
    match argv:
        case ['workspace', *args]:
            return _workspace(desktop, args)
        case ['windows', 'layout', *args]:
            import console_layout_backend
            return console_layout_backend.handle(desktop, args, windows)
        case ['windows', *args]:
            return _windows(desktop, args, windows)
        case ['scene', *args]:
            return _scene(desktop, args, windows)
        case ['_plan_scene', name, mask, *flags]:
            overrides = mask.split(',') if mask else []
            if (overrides != sorted(set(overrides) & {'theme', 'quiet', 'audio', 'awake'})
                    or not (flags == ['--dry-run'] or (len(flags) == 2 and flags[0] == '--revision'))):
                raise ValueError('Review the scene and its plan overrides first.')
            result = _scene(desktop, ['apply', name, *flags], windows, overrides)
            if not result['preview'] and result['changes']:
                result['undo_label'] = f'Restore layout and settings from before {name}'
                result['undo'] = desktop.console_undo['receipt'] = 'scene-' + secrets.token_hex(16)
            return result
        case ['_plan', 'undo', token]:
            # Verify after the asynchronous snapshot, not just when it was requested.
            if (getattr(desktop, 'console_undo', None) or {}).get('receipt') != token:
                raise ValueError('This scene was replaced or already undone.')
            # Consume before dispatch, including a partial failure.
            desktop.console_undo.pop('receipt')
            return _undo(desktop, windows)
        case ['undo']:
            return _undo(desktop, windows)
    raise ValueError('Use undo without arguments.')


def _place_opened(desktop, job, windows, plan, skipped):
    # A login-style app launch can briefly map a splash or forward to another
    # process. Only place a unique view owned by the process we just started.
    saved, started, labels, scene, targets = job
    ws = desktop.workspaces
    bindings = desktop.console_scene_bindings
    binding = bindings.get(saved['name'])
    if (desktop.console_undo is not saved or saved['epoch'] != _connection(desktop)
            or (binding is not None and binding[2] is not targets)
            or desktop.file_manager._session_modal_blocking() or ws.active_id != saved['desk']
            or ws.last_switch['seq'] != saved['switch_seq'] or _library()[1].get(saved['name']) != scene):
        skipped.append('Desktop or scene changed · kept new windows in place')
        return
    opened = []
    for proc, slot in started:
        app = slot['app']
        matches = [w for w in windows if w['app_id'].casefold() == app.casefold()]
        if (len(matches) != 1 or proc.poll() is not None or matches[0].get('pid') != proc.pid
                or matches[0]['app_id'] != app or matches[0]['workspace'] != ws.active
                or not _eligible(matches[0], windows) or matches[0].get('tile')):
            skipped.append(f'{app} · new window unavailable or ambiguous')
            continue
        opened.append((matches[0], slot))
    if opened:
        _place(desktop, opened, ws.active, labels)
        plan.extend(opened)
        # Keep using this exact view for subsequent restores in the same session.
        replacements = {s['app']: w['id'] for w, s in opened}
        rebound = [(replacements.get(s['app'], wid), s) for wid, s in targets]
        bindings[saved['name']] = (saved['epoch'], scene, rebound)


def dispatch(desktop, argv, done):
    """Capture and verify through the GLib loop without blocking the shell."""
    switcher = desktop.switcher

    def run(windows):
        if windows is None:
            done(None, 'Cannot read the compositor window list.')
            return
        try:
            result = handle(desktop, argv, windows)
        except (OSError, ValueError, RuntimeError) as exc:
            done(None, str(exc))
            return
        except Exception as exc:
            done(None, f'Window command failed ({type(exc).__name__}).')
            return
        plan = result.pop('_verify', None)
        job = result.pop('_opened', None)
        if not plan and not job:
            done(result, None)
            return

        def verify(updated):
            if updated is None or desktop.capture.locked():
                done(None, 'Could not verify placement. Check the current layout.')
                return
            if argv[:2] == ['windows', 'layout'] and desktop.notifications.private():
                done(dict(lines=['Hidden while sharing'], redacted=True), None)
                return
            by_id = {w['id']: w for w in updated}
            failed = [w['app_id'] for w, slot in plan
                      if w['id'] not in by_id or not _same_layout(by_id[w['id']], slot)]
            if failed:
                if argv[:2] == ['windows', 'layout']:
                    done(None, 'Placement constrained. Check the map.')
                    return
                message = 'Placement constrained or unavailable for ' + ', '.join(failed)
                if argv[0] == 'windows':
                    done(None, message)
                    return
                result['lines'].append(message)
                result['skipped'].extend(failed)
            done(result, None)

        def schedule(delay, callback):
            def snapshot():
                switcher.snapshot_session(callback)
                return False

            GLib.timeout_add(delay, snapshot)

        def after_launch(updated):
            if updated is None or desktop.capture.locked():
                done(None, 'Could not check newly opened windows.')
                return
            skipped = []
            try:
                _place_opened(desktop, job, updated, plan, skipped)
            except (ValueError, OSError, RuntimeError) as exc:
                skipped.append(str(exc))
            result['lines'].extend(skipped)
            result['skipped'].extend(skipped)
            if plan:
                schedule(tiles.VERIFY_DELAY_MS, verify)
            else:
                done(result, None)

        if job:
            schedule(LAUNCH_SETTLE_MS, after_launch)
        else:
            schedule(tiles.VERIFY_DELAY_MS, verify)

    if argv[0] == 'workspace' or (argv[0] == 'scene' and argv[1:2] not in (['save'], ['apply'])):
        run([])
    else:
        switcher.snapshot_session(run)
