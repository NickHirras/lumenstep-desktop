# SPDX-License-Identifier: GPL-2.0-or-later
"""Managed models only. Opening the dashboard never starts a worker or probes an agent."""
from hashlib import sha256
import os
import secrets

from assistant_drivers import BUILTIN_PROVIDERS, INFERENCE_PROVIDERS
import console_policy
import local_models as models
import local_runtime as runtime

_PROVIDERS = {**INFERENCE_PROVIDERS, **{p['id']: p['name'] for p in BUILTIN_PROVIDERS}}
_SESSION = secrets.token_bytes(16)
_CHANGED = 'Changed or busy. Review again.'
_FIELDS = ('device', 'remaining', 'fallback', 'ram_mib', 'vram_mib', 'tokens_per_second',
           'chars_per_second', 'streaming', 'context', 'requests')


def _allowed(desktop):
    return (not os.getenv('LUMEN_MCP_SESSION_TOKEN') and desktop.capture.locked() is False
            and desktop.file_manager._session_modal_blocking() is False
            and desktop.notifications.private() is False)


def _snapshot(desktop):
    state = models.dashboard()
    if not state:
        return dict(preview=True), {}
    live = state['runtime']
    trial = state['trial']
    only = console_policy.local_only()
    config = getattr(getattr(desktop, 'assistant', None), 'config', None)
    default = getattr(config, 'default_provider', '')
    reply = dict(only=only, available=live['available'], busy=state['busy'], models=[],
                 assistant=_PROVIDERS.get(default, 'Custom' if default else 'Unavailable'),
                 context=live.get('window') or models.context('local', state['default']), performance=state['performance'],
                 worker={k: live[k] for k in _FIELDS if k in live},
                 status=trial.get('status', ''), running=bool(trial.get('running')), actions={})
    targets = {}

    def offer(key, action, *identity):
        # Keep raw file identities, worker IDs and job handles in the shell.
        revision = sha256(_SESSION + repr((key, action, identity)).encode()).hexdigest()
        reply['actions'].setdefault(key, {})[action] = revision
        targets[revision] = (key, action, identity)

    offer('policy', 'disable' if only else 'enable')
    if trial.get('running') and not trial.get('stopping'):
        offer('job', 'stop', trial['id'])
    for key, fingerprint in state['installed'].items():
        spec = models.get_model(key)
        if spec is None:
            continue
        primary = models._primary_file(key, spec)
        loaded = live['loaded'] == primary.name
        reply['models'].append(dict(id=key, name=spec.name, size=f'{spec.total_size / 1e9:.2f} GB',
                                    default=key == state['default'], loaded=loaded,
                                    vision=models.supports_vision(key), tools=spec.tools,
                                    context=models.context('local', key),
                                    processors=runtime.processors(primary)))
        if key != state['default']:
            offer(key, 'default', fingerprint, state['default'])
        if state['busy']:
            continue
        if loaded:
            offer(key, 'unload', live['instance'])
        if live['available'] and (loaded or not live['instance']):
            identity = (fingerprint, live['instance'], trial.get('id'))
            if not loaded:
                offer(key, 'load', *identity)
            offer(key, 'benchmark', *identity)
    if not reply['models'] and live['available']:
        # GPU and CPU discovery needs no weights. NPU eligibility is model-specific.
        reply['processors'] = runtime.processors()
    return reply, targets


def handle(desktop, args):
    if not _allowed(desktop):
        return dict(redacted=True)
    reply, targets = _snapshot(desktop)
    if not _allowed(desktop):
        return dict(redacted=True)
    if not args:
        return reply
    if len(args) != 2 or args[0] != 'apply' or args[1] not in targets:
        raise ValueError(_CHANGED)
    key, action, identity = targets[args[1]]
    if action in ('enable', 'disable'):
        console_policy.set_local_only(action == 'enable')
    elif action == 'default':
        models.action('default', key, desktop.settings._models_changed)
        if models.dashboard()['default'] != key:
            raise ValueError('Could not save the local default.')
    elif action == 'unload':
        models.monitor(identity[0])
        desktop.settings._models_changed()
    elif action == 'stop':
        models.stop_trial(identity[0])
        desktop.settings._models_changed()
    else:
        from gi.repository import GLib
        fingerprint, instance, _ = identity
        models.start_trial(action, key, fingerprint, instance,
                           lambda: GLib.idle_add(desktop.settings._models_changed))
    return dict(accepted=True)
