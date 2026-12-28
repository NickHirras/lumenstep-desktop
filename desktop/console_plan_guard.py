# SPDX-License-Identifier: GPL-2.0-or-later
"""Allowlisted plan actions. Rebuild each review on the shell's main loop."""
from dataclasses import dataclass
from datetime import datetime
import hashlib
import json
import math
import re
import secrets
import time
from typing import Callable

from appearance import VALID_MODES
import console_scene_options as options
import console_scenes as scenes
import console_services as services
import console_widgets


@dataclass
class Step:
    line: str
    state: object
    apply: Callable | None = None
    undo: Callable | None = None
    undo_label: str = ''
    requested: bool = False  # Handed to a service without a synchronous result.
    before: str = ''  # A setting value only. Never a device, window or workspace name.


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
                lambda: services.handle(desktop, ['theme', mode]), restore, f'Restore appearance · {old}', before=old)


def _deadline(value):
    if not re.fullmatch(r'[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}', value):
        raise ValueError('Choose a local time such as 16:00.')
    end = datetime.fromisoformat(value)
    if abs((end.date() - datetime.now().date()).days) > 1:
        raise ValueError('Choose a quiet period of up to 24 hours.')
    stamp = end.timestamp()
    if end.replace(fold=1).timestamp() != stamp or datetime.fromtimestamp(stamp) != end:
        raise ValueError('That time is skipped or repeated. Choose a duration instead.')
    if not 0 < stamp - time.time() <= 86400:
        raise ValueError('Choose a future time within 24 hours.')
    return stamp


def _quiet(desktop, value, *, until=False):
    store = desktop.notifications
    old = store.dnd, store.dnd_until
    stamp = None
    if until:
        stamp = _deadline(value)
        value = 'until ' + value.replace('T', ' ') + ' local time'
    elif value in ('on', 'off'):
        if old == (value == 'on', 0):
            return Step(f'Do Not Disturb already {value}', old)
    else:
        duration = re.fullmatch(r'([1-9][0-9]{0,3})(m|h)', value)
        if not duration or int(duration[1]) * (60 if duration[2] == 'h' else 1) > 1440:
            raise ValueError('Choose a quiet period of up to 24 hours.')
    if value not in ('on', 'off') and old == (True, 0):
        raise ValueError('Turn off indefinite Do Not Disturb before setting a timer.')
    expected = None

    def apply():
        nonlocal expected
        result = None
        if until:
            store.quiet_for(math.ceil(stamp - time.time()))
        else:
            result = services.handle(desktop, ['quiet', value])
        expected = store.dnd, store.dnd_until
        return result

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
    return Step(f'Do Not Disturb → {value}{detail}', (old, stamp), apply, restore,
                f'Restore Do Not Disturb · {prior}', before=prior)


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
    before = {'target': '', 'volume': f'{old}%', 'mute': 'muted' if old else 'unmuted'}[field]
    return Step(label, state, lambda: services.handle(desktop, argv), restore,
                f'{prior} · {current["label"]}', requested=True, before=before)


def _power(desktop, argv):
    settings = desktop.settings
    # Validate against the live controls. Only the returned call has effects.
    services.power_request(settings, argv[1:])
    action, target = argv[1:]

    def send(value):
        services.power_request(settings, [action, value])()

    if action == 'awake':
        prior, deadline = services.awake_state(settings)
        value = ('off', None) if target == 'off' else ('awake', 'indefinite' if target == 'on' else target)
        label = 'Allow automatic suspend' if target == 'off' else 'Keep Awake · ' + {
            'on': 'until turned off', 'agents': 'until agents finish'}.get(target, target)
        if prior[0] == 'unlocked':
            label += ' · ends Keep Unlocked'
        # Choosing the same length again restarts a timer.
        if value == prior and target not in services.AWAKE_TIMES:
            return Step(label + ' · No change', prior)

        def restore():
            _unchanged(services.awake_state(settings)[0] == value)
            services.restore_awake(settings, prior, deadline)

        old = services.AWAKE_MODES.get(prior[0])
        return Step(label, prior, lambda: send(target), restore,
                    f'Restore {old} · {prior[1]}' if old else 'Turn off Keep Awake',
                    requested=True, before='Keep Unlocked' if prior[0] == 'unlocked' else prior[1] if old else 'off')

    field, label = {'profile': ('profile', 'Power mode'), 'brightness': ('brightness', 'Display brightness'),
                    'saver': ('saverActive', 'Battery Saver')}[action]
    state = settings.power_controls.state
    old = state.get(field)
    value = {'brightness': int, 'saver': 'on'.__eq__}.get(action, str)(target)

    def show(v):
        return f'{v}%' if action == 'brightness' else ('on' if v else 'off') if action == 'saver' else v

    # Battery Saver and the brightness keys also move the backlight. Bind the
    # device, not its level, so an earlier step cannot expire this review.
    bound = state['device'] if action == 'brightness' else old
    if old == value:
        return Step(f'{label} already {show(value)}', bound)

    def restore():
        current = settings.power_controls.state
        _unchanged(current.get(field) == value and (action != 'brightness' or current.get('device') == bound))
        send(str(old) if action != 'saver' else show(old))

    known = old not in (None, '')
    return Step(f'{label} → {show(value)}', bound, lambda: send(target), restore if known else None,
                f'Restore {label.lower() if action != "saver" else label} · {show(old)}' if known else '',
                requested=True, before=show(old) if known else '')


def _widgets(desktop, action):
    broker = console_widgets._broker(desktop)
    snap = broker.snapshot_for_ui()
    if action == 'peek':
        if not snap['widgets']:
            raise ValueError('Place a widget before using Quick Peek.')
        field, label, old = 'quick_peek', 'Quick Peek', snap['quick_peek']
        value = not old

        def change(_):
            console_widgets.peek(broker)
    else:
        field, label, old = 'desktop_enabled', 'Desktop widgets', snap['desktop_enabled']
        value = action == 'enable'

        def change(enabled):
            console_widgets.visibility(broker, enabled)

    def show(v):
        return 'on' if v else 'off'

    if old == value:
        return Step(f'{label} already {show(value)}', old)

    def restore():
        _unchanged(broker.snapshot_for_ui()[field] == value)
        change(old)

    return Step(f'{label} → {show(value)}', old, lambda: change(value), restore,
                f'Restore {label} · {show(old)}', before=show(old))


def _review(desktop, programs, argv):
    match argv:
        case ['theme', mode] if mode in VALID_MODES:
            return _theme(desktop, mode)
        case ['quiet', value]:
            return _quiet(desktop, value)
        case ['quiet', 'until', value]:
            return _quiet(desktop, value, until=True)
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
        case ['power', 'awake', 'on' | 'off' | '30m' | '1h' | '2h' | 'agents'] | [
                'power', 'profile' | 'brightness' | 'saver', _]:
            return _power(desktop, argv)
        case ['widgets', 'enable' | 'disable' | 'peek' as action]:
            return _widgets(desktop, action)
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


def _receipt(receipts, epoch, step):
    if step.undo:
        token = secrets.token_hex(16)
        receipts[token] = (epoch, step.undo, step.requested)
        if len(receipts) > 128:
            del receipts[next(iter(receipts))]
        return token


def _command(desktop, argv, receipts, epoch):
    """Attach an inverse to a direct console command in the same main-loop turn.

    Preserve the normal command's validation, reply and no-op behavior. A
    supported command can have no safe inverse (e.g. no current audio output).
    """
    match argv:
        case ['theme' | 'quiet', _] | ['power', 'profile' | 'brightness' | 'saver' | 'awake', _]:
            review = argv
        case ['audio', 'mute' | 'unmute', *guard] if len(guard) <= 1:
            review = argv[:2]
        case ['audio', 'volume', _, *guard] if len(guard) <= 1:
            review = argv[:3]
        case ['audio', 'use', _, *_]:
            value = ' '.join(argv[2:])
            if not value.startswith(('@sink-', '@source-')):
                name = value.removeprefix('@').casefold()
                matches = [d['target'] for d in services.handle(desktop, ['audio'])['outputs']
                           if name and name in (d['id'].casefold(), d['label'].casefold())]
                if len(matches) != 1:
                    return services.handle(desktop, argv)
                value = matches[0]
            review = ['audio', 'use', value]
        case ['workspace', 'switch', key]:
            # Direct commands accept numbers. Resolve the exact same workspace
            # as the ordinary command, then bind its ID and switch sequence.
            review = ['workspace', 'switch', scenes._desk(desktop, key)['name']]
        case _:
            raise ValueError('Unsupported direct command.')
    try:
        step = _review(desktop, {}, review)
    except ValueError:
        step = None
    # The quiet inverse binds the deadline the store actually assigned.
    if argv[0] == 'workspace':
        result = scenes._workspace(desktop, argv[1:])
    elif step and argv[0] == 'quiet' and step.apply:
        result = step.apply()
    else:
        result = services.handle(desktop, argv)
    if not step:
        return result
    if not step.apply:
        return dict(result, changed=False)
    # A direct command must never offer to re-enable Keep Unlocked.
    if argv[:2] == ['power', 'awake'] and step.state[0] == 'unlocked':
        return result
    return dict(result, undo=_receipt(receipts, epoch, step), before=step.before)


def handle(desktop, programs, args):
    if desktop.capture.locked() or desktop.file_manager._session_modal_blocking():
        raise ValueError('Unlock the desktop or finish the session dialog first.')
    epoch = scenes._connection(desktop)
    if not hasattr(desktop, 'console_plan_undo'):
        desktop.console_plan_undo = {}
    receipts = desktop.console_plan_undo
    match args:
        case ['command', *argv]:
            return _command(desktop, argv, receipts, epoch)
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
        token = _receipt(receipts, epoch, step)
    return dict(lines=[step.line], undo=token, undo_label=step.undo_label, requested=step.requested,
                before=step.before, changed=step.apply is not None)
