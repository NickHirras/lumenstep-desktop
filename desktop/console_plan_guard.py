# SPDX-License-Identifier: GPL-2.0-or-later
"""Allowlisted plan actions. Rebuild each review on the shell's main loop."""
from dataclasses import dataclass
import hashlib
import json
import re
import secrets
import time
from typing import Callable

from appearance import VALID_MODES
import console_scene_options as options
import console_scenes as scenes
import console_services as services


@dataclass
class Step:
    line: str
    state: object
    apply: Callable | None = None
    undo: Callable | None = None
    undo_label: str = ''
    requested: bool = False  # Handed to a service without a synchronous result.


def _unchanged(condition):
    if not condition:
        raise ValueError('Kept a later change or unavailable target.')


def _theme(desktop, mode):
    old = desktop.settings.appearance.state['mode']
    if old == mode:
        return Step(f'Appearance already {mode}', old)

    def restore():
        _unchanged(desktop.settings.appearance.state['mode'] == mode)
        services.handle(desktop, ['theme', old])

    return Step(f'Appearance · {old} → {mode}', old,
                lambda: services.handle(desktop, ['theme', mode]), restore, f'Restore appearance · {old}')


def _quiet(desktop, value):
    store = desktop.notifications
    old = store.dnd, store.dnd_until
    if value in ('on', 'off'):
        if old == (value == 'on', 0):
            return Step(f'Do Not Disturb already {value}', old)
    else:
        duration = re.fullmatch(r'([1-9][0-9]{0,3})(m|h)', value)
        if not duration or int(duration[1]) * (60 if duration[2] == 'h' else 1) > 1440:
            raise ValueError('Choose a quiet period of up to 24 hours.')
        if old == (True, 0):
            raise ValueError('Turn off indefinite Do Not Disturb before setting a timer.')
    expected = None

    def apply():
        nonlocal expected
        services.handle(desktop, ['quiet', value])
        expected = store.dnd, store.dnd_until

    def restore():
        _unchanged((store.dnd, store.dnd_until) == expected)
        enabled, deadline = old
        store.set_preference('dnd', enabled and not deadline)
        # Resume only time still owed. Never start the old duration over.
        remaining = int(deadline - time.monotonic())
        if remaining > 0:
            store.quiet_for(remaining)

    detail = ' · replaces the existing timer' if old[1] else ''
    prior = 'remaining timer' if old[1] else 'on' if old[0] else 'off'
    return Step(f'Do Not Disturb → {value}{detail}', old, apply, restore, f'Restore Do Not Disturb · {prior}')


def _workspace(desktop, name):
    ws = desktop.workspaces
    old = ws.active_id
    seq = ws.last_switch['seq']
    target = scenes._one([d['id'] for d in ws.workspaces if d['name'] == name], 'workspace')
    if old == target:
        return Step(f'Already on {name}', target)

    def restore():
        _unchanged(ws.active_id == target and ws.last_switch['seq'] == seq + 1
                   and any(d['id'] == old for d in ws.workspaces))
        scenes._sent(ws.switch(ws_id=old))

    prior = scenes._one([d['name'] for d in ws.workspaces if d['id'] == old], 'workspace')
    return Step(f'Switch workspace → {name}', (old, seq, target, prior),
                lambda: scenes._sent(ws.switch(ws_id=target)), restore, f'Return to {prior}', requested=True)


def _output(desktop, target=None):
    outputs = services.handle(desktop, ['audio'])['outputs']
    matches = [d for d in outputs if d['selected']] if target is None else [
        d for d in outputs if d['target'] == target]
    if len(matches) != 1 or not matches[0]['available']:
        raise ValueError('Choose one available output in /audio.')
    return matches[0]


def _audio(desktop, argv):
    current = _output(desktop)
    target = current['target']
    action = argv[1]
    if action == 'use':
        destination = _output(desktop, argv[2])
        value, old = destination['target'], target
        label = f'Output · {current["label"]} → {destination["label"]}'
        inverse = ['audio', 'use', target]
        field = 'target'
    elif action == 'volume':
        field = 'volume'
        value, old = services._number(argv[2], 0, 100), current[field]
        label = f'{current["label"]} · Volume {old}% → {value}%'
        inverse = ['audio', 'volume', str(old), target]
    else:
        field = 'mute'
        value, old = action == 'mute', current[field]
        label = f'{action.capitalize()} · {current["label"]}'
        inverse = ['audio', 'unmute' if value else 'mute', target]
    state = (target, old)
    if value == old:
        return Step(label + ' · No change', state)

    def restore():
        output = _output(desktop)
        _unchanged(output[field] == value and (field == 'target' or output['target'] == target))
        services.handle(desktop, inverse)

    prior = {'target': 'Output', 'volume': f'Volume {old}%', 'mute': 'Mute' if old else 'Unmute'}[field]
    return Step(label, state, lambda: services.handle(desktop, argv), restore,
                f'{prior} · {current["label"]}', requested=True)


def _review(desktop, programs, argv):
    match argv:
        case ['theme', mode] if mode in VALID_MODES:
            return _theme(desktop, mode)
        case ['quiet', value]:
            return _quiet(desktop, value)
        case ['workspace', 'switch', name]:
            return _workspace(desktop, name)
        case ['open', target] if target.startswith('@'):
            launcher = desktop.launcher
            key = target[1:]
            app = launcher.catalog.apps.get(key)
            if not app:
                raise ValueError('Choose an installed app from /apps.')
            state = app.get_filename(), app.get_commandline(), launcher.catalog.native.get(key)
            return Step(f'Open {app.get_display_name()} · {key}', state,
                        lambda: launcher.activate_app(key), requested=True)
        case ['notes', path] if 'Editor' in programs:
            state = options._document_revision(path)
            return Step(f'Open in Editor · {path}', state,
                        lambda: desktop.open('Editor', args=['--', path]), requested=True)
        case ['audio', 'use', target] if target.startswith('@sink-'):
            return _audio(desktop, argv)
        case ['audio', 'volume', _] | ['audio', 'mute' | 'unmute']:
            return _audio(desktop, argv)
        case ['bluetooth', 'connect' | 'disconnect', target] if target.startswith('@bt-'):
            data = services.handle(desktop, ['bluetooth'])
            matches = [d for d in data['devices'] if d['target'] == target]
            if len(matches) == 1 and data['powered'] and data['present'] and not matches[0]['busy']:
                device = matches[0]
                if device['connected'] == (argv[1] == 'connect'):
                    status = 'connected' if device['connected'] else 'disconnected'
                    return Step(f'{device["name"]} already {status} · {target}', status)
            preview = services.handle(desktop, [*argv, '--dry-run'])
            revision = preview['revision']
            return Step(preview['lines'][0], revision,
                        lambda: services.handle(desktop, [*argv, '--revision', revision]), requested=True)
    raise ValueError('Unsupported plan action. Choose an available desktop target.')


def handle(desktop, programs, args):
    if desktop.capture.locked() or desktop.file_manager._session_modal_blocking():
        raise ValueError('Unlock the desktop or finish the session dialog first.')
    epoch = scenes._connection(desktop)
    if not hasattr(desktop, 'console_plan_undo'):
        desktop.console_plan_undo = {}
    receipts = desktop.console_plan_undo
    match args:
        case ['undo', token]:
            entry = receipts.pop(token, None)
            if not entry or entry[0] != epoch:
                raise ValueError('This undo has expired or was already used.')
            _, restore, requested = entry
            restore()
            return dict(lines=['Undo requested.' if requested else 'Undone.'], requested=requested)
        case ['preview', *argv]:
            expected = None
        case ['apply', expected, *argv]:
            pass
        case _:
            raise ValueError('Review the plan action before applying it.')

    step = _review(desktop, programs, argv)
    review = [epoch, argv, step.line, step.state]
    revision = hashlib.sha256(json.dumps(review).encode()).hexdigest()
    if expected is None:
        return dict(lines=[step.line], revision=revision, reversible=step.undo is not None)
    if revision != expected:
        raise ValueError('The desktop target changed. Review the plan again.')
    token = None
    if step.apply:
        step.apply()
        if step.undo:
            token = secrets.token_hex(16)
            receipts[token] = (epoch, step.undo, step.requested)
            if len(receipts) > 128:
                del receipts[next(iter(receipts))]
    return dict(lines=[step.line], undo=token, undo_label=step.undo_label, requested=step.requested)
