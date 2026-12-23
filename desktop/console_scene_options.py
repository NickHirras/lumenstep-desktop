# SPDX-License-Identifier: GPL-2.0-or-later
"""Opt-in scene actions. Never infer documents from window titles or process arguments."""
import os
from pathlib import Path
import stat

from gi.repository import GLib

from appearance import VALID_MODES
import console_services as services
from media import audio_request
import session_restore as restore


ROUTES = {'sink': 'Output', 'source': 'Input'}
EDITOR = 'LumenEditor'


def _document_path(value):
    return (isinstance(value, str) and value.isprintable() and Path(value).is_absolute()
            and Path(value).suffix.casefold() in ('.md', '.txt'))


def _document_revision(value):
    # Do not open the document in the shell. Reject links, special files and
    # executable files. The reviewed identity expires on changes or replacement.
    if _document_path(value):
        path = Path(value)
        try:
            info = path.lstat()
            if (stat.S_ISREG(info.st_mode) and not info.st_mode & 0o111
                    and path.resolve(strict=True) == path and os.access(path, os.R_OK)):
                return info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns, info.st_ctime_ns
        except (OSError, RuntimeError):
            pass
    raise ValueError('Choose a readable, non-executable .txt or .md file without symbolic links.')


def validate(scene, apps):
    if type(scene.get('launch', False)) is not bool or type(scene.get('awake', False)) is not bool:
        raise ValueError
    if 'document' in scene and (EDITOR not in apps or not _document_path(scene['document'])):
        raise ValueError
    routes = scene.get('audio', {})
    if not isinstance(routes, dict) or any(
            kind not in ROUTES or not isinstance(value, str) or not value or not value.isprintable()
            for kind, value in routes.items()):
        raise ValueError


def _device(settings, kind, target=None):
    group = settings.data.get(kind) or {}
    if target is None:
        target = (group.get('selected') or {}).get('id')
    devices = [d for d in (group.get('devices') or ()) if d['id'] == target]
    if len(devices) != 1 or not target:
        raise ValueError('Unavailable device.')
    audio_request(settings.data, f'{kind}.device', target)
    return devices[0]


def edit(scene, field, value, settings):
    match field, value:
        case 'launch', 'on' | 'off':
            scene['launch'] = value == 'on'
        case 'document' | 'audio', 'off':
            scene.pop(field, None)
        case 'document', _:
            if not any(s['app'] == EDITOR for s in scene['windows']):
                raise ValueError('Save a scene with a single Editor window first.')
            _document_revision(value)
            scene['document'] = value
        case 'audio', 'current':
            routes = {}
            for kind in ROUTES:
                try:
                    routes[kind] = _device(settings, kind)['id']
                except ValueError:
                    continue
            if not routes:
                raise ValueError('No available default audio devices. Check lumen audio.')
            scene['audio'] = routes
        case 'theme', _ if value in VALID_MODES:
            scene['mode'] = value
        case 'quiet', 'on' | 'off' | 'keep':
            scene['dnd'] = {'on': True, 'off': False, 'keep': None}[value]
        case 'awake', 'on' | 'off':
            scene['awake'] = value == 'on'
        case 'awake', 'keep':
            scene.pop('awake', None)
        case _:
            raise ValueError('Use scene edit NAME with launch on|off, document PATH|off, audio current|off, '
                             'theme light|dark|auto, quiet on|off|keep, awake on|off|keep or workspace DESK.')


def describe(scene):
    if scene.get('launch'):
        yield 'Open missing built-in apps'
    if 'document' in scene:
        yield f'Open in Editor when absent · {scene["document"]}'
    if 'awake' in scene:
        yield 'Keep Awake · ' + ('on' if scene['awake'] else 'off')
    for kind, value in scene.get('audio', {}).items():
        yield f'{ROUTES[kind]} · {value}'


def plan_awake(settings, scene, skipped):
    """Return prior and target choices. A running timer already keeps the computer awake."""
    if 'awake' not in scene:
        return None
    try:
        prior, _ = services.awake_state(settings)
    except (AttributeError, ValueError):
        skipped.append('Keep Awake · unavailable')
        return None
    if prior[0] == ('awake' if scene['awake'] else 'off'):
        return None
    return prior, ('awake', 'indefinite') if scene['awake'] else ('off', None)


def apply_awake(settings, change, skipped):
    """Return an undo record with the deadline of any timer this replaced."""
    prior, target = change
    try:
        current, deadline = services.awake_state(settings)
        if current != prior:
            raise ValueError
        services.power_request(settings, ['awake', 'on' if target[0] == 'awake' else 'off'])()
        return prior, target, deadline
    except (AttributeError, OSError, ValueError, GLib.Error):
        skipped.append('Keep Awake · could not request the change')
        return None


def undo_awake(settings, saved, skipped):
    prior, target, deadline = saved
    try:
        if services.awake_state(settings)[0] == target:
            services.restore_awake(settings, prior, deadline)
            return True
        skipped.append('Kept later change to Keep Awake')
    except (AttributeError, OSError, ValueError, GLib.Error):
        skipped.append('Keep Awake · could not request the change')
    return False


def plan_routes(settings, saved, skipped):
    details = {}
    changes = {}
    for kind, target in saved.items():
        try:
            current = _device(settings, kind)
            device = _device(settings, kind, target)
        except ValueError:
            skipped.append(f'{ROUTES[kind]} · audio device unavailable')
            continue
        if current['id'] != target:
            changes[kind] = (current['id'], target)
            details[kind] = f'{ROUTES[kind]} → {device["label"]} ({target})'
    return changes, details


def apply_routes(settings, changes, skipped, *, undo=False):
    for kind, (old, target) in list(changes.items()):
        if undo:
            old, target = target, old
        try:
            if _device(settings, kind)['id'] != old:
                skipped.append(f'Kept later change to {ROUTES[kind].lower()}')
            else:
                _device(settings, kind, target)
                settings.set_media_device(kind, target)
                continue
        except (OSError, ValueError, GLib.Error):
            skipped.append(f'{ROUTES[kind]} · could not request audio device')
        del changes[kind]


def plan_launch(desktop, scene, slot, windows):
    app = slot['app']
    document = scene.get('document') if app == EDITOR else None
    if not (scene.get('launch') or document) or slot not in scene['windows']:
        return None
    # Never convert a closed session-bound view to an existing replacement.
    if any(w['app_id'].casefold() == app.casefold() for w in windows):
        return None
    key = app.casefold()
    name = desktop.workspace.builtins.get(key)
    if (key in restore.EXCLUDED or not name or desktop.workspace.app_ids.get(name) != app
            or name in ('System Settings', 'Assistant')):
        raise ValueError(f'{app} · not a supported built-in app')
    proc = desktop.apps.get(name)
    if proc is not None and proc.poll() is None:
        raise ValueError(f'{app} · already running')
    try:
        revision = _document_revision(document) if document else None
    except ValueError:
        raise ValueError(f'{app} · document unavailable') from None
    return name, slot, document, revision


def launch(desktop, requests, skipped):
    started = []
    for name, slot, document, revision in requests:
        try:
            if document and _document_revision(document) != revision:
                raise ValueError
            desktop.open(name, restore_env={}, args=['--', document] if document else None)
            proc = desktop.apps.get(name)
            if proc is None or proc.poll() is not None:
                raise ValueError
            started.append((proc, slot))
        except (OSError, ValueError, GLib.Error):
            skipped.append(f'{name} · could not start')
    return started
