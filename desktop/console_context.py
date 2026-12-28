# SPDX-License-Identifier: GPL-2.0-or-later
"""Opt-in desktop context. Resolve a picker item only when the user selects it."""

CHOICES = {
    '@context:status': ('', 'Appearance, quiet mode and counts'),
    '@context:workspace': ('', 'Current desk and open apps'),
    '@context:audio': ('', 'Default output level and mute state'),
    '@context:jobs': ('', 'Activity counts and progress'),
    '@context:network': ('', 'Link type and connectivity'),
    '@context:power': ('', 'Battery, power profile and Keep Awake'),
}

# Window titles, app labels and arbitrary app IDs can all contain private text.
# Name only known built-in apps. No GUI dependencies in the terminal client.
_APPS = {'Lumen' + name: name for name in (
    'Editor', 'Terminal', 'Files', 'Mail', 'Calendar', 'Contacts', 'Assistant', 'Store',
    'Preview', 'Reader', 'Listen', 'Watch', 'Camera', 'Fonts', 'Calculator', 'Dictionary', 'Chess')}
_APPS.update(LumenSettings='System Settings', LumenActivity='Activity Monitor')
_UNAVAILABLE = 'Desktop context unavailable. Check the session and try again.'


def starters(state):
    """Offer the broker's local prompts only on an idle, empty, writable thread."""
    if (state.get('mode') != 'safe' or state.get('problem') or state.get('running')
            or state.get('messages') or state.get('older') or state.get('sharing')):
        return []
    prompts = state.get('starters')
    if not isinstance(prompts, list):
        return []
    return [(p, 'Starter') for p in prompts[:3]
            if isinstance(p, str) and p.strip() and p.isprintable() and len(p) <= 512]


def _count(n, name, plural=None):
    if type(n) is not int or not 0 <= n <= 999999:
        raise ValueError(_UNAVAILABLE)
    return f"{n} {name if n == 1 else plural or name + 's'}"


def _percent(n, maximum=100):
    return f'{n}%' if type(n) is int and 0 <= n <= maximum else None


def _status(data):
    yield _count(data['window_count'], 'window')
    yield _count(data['job_count'], 'activity', 'activities')
    if data.get('appearance') in ('light', 'dark'):
        yield data['appearance'] + ' appearance'
    if type(data.get('dnd')) is bool:
        yield 'Do Not Disturb ' + ('on' if data['dnd'] else 'off')


def _workspace(data, windows):
    desk = data['active']
    if type(desk) is not int or not 1 <= desk <= 9999:
        raise ValueError(_UNAVAILABLE)
    yield f'Workspace {desk}'
    here = [w for w in windows['windows'] if w['workspace'] == desk]
    yield _count(len(here), 'window')
    apps = [_APPS.get(w.get('app_id')) for w in here]
    names = sorted(set(apps) - {None})
    if names:
        yield ', '.join(names)
    if None in apps:
        yield _count(apps.count(None), 'other window') if names else 'app names omitted'


def _audio(data):
    outputs = [d for d in data['outputs'] if d.get('selected') and d.get('available')]
    if len(outputs) == 1 and not data.get('outputs_error'):
        device = outputs[0]
        if level := _percent(device.get('volume')):
            yield 'default output ' + level
        if type(device.get('mute')) is bool:
            yield 'muted' if device['mute'] else 'unmuted'


def _jobs(data):
    jobs = data['jobs']
    yield _count(len(jobs), 'activity', 'activities')
    stopping = sum(job.get('stopping') is True for job in jobs)
    if stopping:
        yield f'{stopping} canceling'
    progress = [level for job in jobs if (level := _percent(job.get('percent')))]
    if progress:
        yield 'reported progress ' + ', '.join(progress[:5]) + ('…' if len(progress) > 5 else '')


def _network(data):
    yield {'wifi': 'Wi-Fi link', 'ethernet': 'Ethernet link'}.get(data.get('deviceType'))
    if type(data.get('wireless')) is bool and data.get('deviceType') != 'wifi':
        yield 'Wi-Fi ' + ('on' if data['wireless'] else 'off')
    if data.get('manager'):
        yield {'Full': 'internet access', 'Portal': 'sign-in required',
               'Limited': 'limited connectivity', 'None': 'no internet access'}.get(data.get('internet'))
        if data.get('vpns'):
            yield _count(len(data['vpns']), 'active VPN')


def _power(data):
    if data.get('available'):
        battery = data.get('hasBattery', data.get('present'))
        if battery and (level := _percent(data.get('capacity'))):
            yield 'battery ' + level
        elif battery is False:
            yield 'no battery detected'
        if data.get('acOnline') is True:
            yield 'plugged in'
        elif data.get('acOnline') is False:
            yield 'on battery'
        watts = data.get('powerWatts')
        if type(watts) in (int, float) and .5 <= watts < 1000:
            yield f'{round(watts)} W'
        if data.get('saverActive') is True:
            yield 'battery saver on'
        if data.get('profile') in ('balanced', 'power-saver', 'performance'):
            yield data['profile'] + ' profile'
        if data.get('stayAwakeMode') == 'unlocked' or data.get('effectiveKeepUnlocked') is True:
            yield 'keep unlocked on'
        elif data.get('stayAwakeMode') == 'awake' or data.get('effectiveKeepAwake') is True:
            yield 'keep awake on'


def summary(word, fetch):
    """Return one editable line of text. Never copy lines, names or error details."""
    if word not in CHOICES:
        raise ValueError('Choose a category from @context:.')

    def read(topic):
        try:
            data = fetch([topic])
        except (ValueError, RuntimeError, OSError):
            raise ValueError(_UNAVAILABLE) from None
        if not isinstance(data, dict):
            raise ValueError(_UNAVAILABLE)
        if data.get('redacted') or (topic == 'status' and data.get('sharing') is not False):
            raise ValueError('Desktop context hidden. Check screen sharing and try again.')
        return data

    topic = word.split(':')[1]
    status = read('status')
    try:
        if topic == 'status':
            fields = _status(status)
        elif topic == 'workspace':
            fields = _workspace(read('workspace'), read('windows'))
        else:
            formatter = {'audio': _audio, 'network': _network, 'power': _power, 'jobs': _jobs}[topic]
            fields = formatter(read(topic))
        body = ' · '.join(filter(None, fields))
    except (KeyError, TypeError, AttributeError):
        raise ValueError(_UNAVAILABLE) from None
    if not body:
        raise ValueError(f'No {topic} details available. Check /{topic}.')
    if topic != 'status':
        read('status')  # Sharing can start while a service is replying.
    return f'[{topic.capitalize()} · {body}]'
