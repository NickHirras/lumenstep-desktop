# SPDX-License-Identifier: GPL-2.0-or-later
"""Console actions owned by the shell. Read panel snapshots on the main loop.
Keep graphical dependencies lazy so command discovery also works on a TTY.
"""
from __future__ import annotations

import hashlib
import json
import math
import os
from pathlib import Path
import re
import secrets
import time

import dock_place


COMMAND_HELP = {
    'status': ('', 'Summarize this desktop session'),
    'audio': ('[input] [volume N [@ID]|mute [@ID]|unmute [@ID]|use DEVICE]', 'Inspect or adjust sound devices'),
    'network': ('[wifi (on|off)|vpn (connect|disconnect) PROFILE|open] [--dry-run]', 'Control Wi-Fi and saved VPNs'),
    'power': ('[brightness N|kbd-brightness N|profile NAME|saver (on|off)|awake (on|off|TIME|agents)'
              '|keep-unlocked (off|TIME|agents|indefinite) [--dry-run]|open]',
              'Check power, brightness and Keep Awake'),
    'bluetooth': ('[connect DEVICE|disconnect DEVICE|open] [--dry-run]', 'Manage paired Bluetooth devices'),
    'displays': ('[open]', 'Show live display modes, placement and scale'),
    'privacy': ('', 'See which apps are using the microphone, camera or screen'),
    'settings': ('[get KEY|set KEY VALUE|open PAGE]', 'Inspect preferences or open System Settings'),
    'theme': ('[light|dark|auto]', 'Choose the desktop appearance'),
    'notifications': ('[open]', 'Check counts or open notification history'),
    'quiet': ('[on|off|30m|2h]', 'Check or change Do Not Disturb'),
    'jobs': ('[show ID|cancel ID]', 'Inspect and control Live Activities'),
    'notify': ('TITLE [BODY]', 'Post a silent notification to history'),
}

DEVICE_CHOICES = {
    'audio': ('volume', 'mute', 'unmute', 'use', 'input'),
    'network': ('wifi', 'vpn', 'open'),
    'bluetooth': ('connect', 'disconnect', 'open'),
    'power': ('brightness', 'kbd-brightness', 'profile', 'saver', 'awake', 'keep-unlocked', 'open'),
}
AWAKE_TIMES = {'30m': 1800, '1h': 3600, '2h': 7200}
AWAKE_DURATIONS = (*AWAKE_TIMES, 'agents', 'indefinite')
POWER_PROFILES = ('power-saver', 'balanced', 'performance')
POWER_CHOICES = {
    'brightness': tuple(str(n) for n in range(10, 101, 10)),
    'kbd-brightness': tuple(str(n) for n in range(0, 101, 10)),
    'saver': ('on', 'off'),
    'awake': ('on', 'off', *AWAKE_DURATIONS),
    'keep-unlocked': ('off', *AWAKE_DURATIONS),
}


def device_candidates(words, fetch):
    cmd, *args = words
    if not args:
        return DEVICE_CHOICES[cmd]
    if cmd == 'audio':
        if args == ['input']:
            return DEVICE_CHOICES['audio'][:-1]
        if args in (['use'], ['input', 'use']):
            field = 'inputs' if args[0] == 'input' else 'outputs'
            return {d['target']: ('', _audio_label(d)) for d in fetch(['audio'])[field] if d['available']}
        if args in (['volume'], ['input', 'volume']):
            return tuple(str(n) for n in range(0, 101, 10))
    elif cmd == 'power':
        if args == ['profile']:
            return tuple(fetch(['power']).get('profiles') or ())
        if len(args) == 1:
            return POWER_CHOICES.get(args[0], ())
        if len(args) == 2 and args[0] == 'keep-unlocked' and args[1] in AWAKE_DURATIONS:
            return ('--dry-run',)
    elif cmd == 'network' and args == ['wifi']:
        return ('on', 'off')
    elif cmd == 'network' and args == ['vpn']:
        return ('connect', 'disconnect')
    elif words[:2] == ['network', 'vpn'] or cmd == 'bluetooth':
        if cmd == 'network':
            args = args[1:]
        if args and args[0] in ('connect', 'disconnect'):
            if len(args) == 1:
                field = 'devices' if cmd == 'bluetooth' else 'vpn_profiles'
                return {d['target']: ('', d['name']) for d in fetch([cmd])[field] if d['action'] == args[0]}
            if len(args) == 2:
                return ('--dry-run',)
    elif cmd == 'network' and args in (['wifi', 'on'], ['wifi', 'off']):
        return ('--dry-run',)
    return ()


def device_actions(data):
    """Generate prompt text from stable tokens. Device names are display text only."""
    kind = data.get('device_list')
    if kind == 'audio':
        for field, cmd in [('outputs', '/audio'), ('inputs', '/audio input')]:
            for d in data.get(field, ()):
                if not d['available']:
                    continue
                target, label = d['target'], _audio_label(d)
                if not d['selected']:
                    yield f'{cmd} use {target}', label
                    continue
                toggle = 'unmute' if d['mute'] else 'mute'
                yield f'{cmd} {toggle} {target}', label
                for step in (-5, 5):
                    level = max(0, min(d['max_volume'], d['volume'] + step))
                    if level != d['volume']:
                        yield f'{cmd} volume {level} {target}', label
        yield '/settings open sound', 'Sound settings'
    elif kind == 'network':
        if data['wifi_editable']:
            yield ('/network wifi off' if data['wireless'] else '/network wifi on'), 'Wi-Fi'
        for d in data['vpn_profiles']:
            if d['action']:
                yield f"/network vpn {d['action']} {d['target']}", d['name']
        yield '/network open', 'Join a network in System Settings'
    elif kind == 'bluetooth':
        for d in data['devices']:
            if d['action']:
                yield f"/bluetooth {d['action']} {d['target']}", d['name']
        yield '/bluetooth open', 'Pair a device in System Settings'
    elif kind == 'power':
        mode = data.get('stayAwakeMode')
        if mode == 'off':
            yield '/power awake 1h', 'Keep Awake for an hour'
            yield '/power awake agents', 'Keep Awake until agents finish'
            yield '/power keep-unlocked 1h', 'Review pausing the idle lock'
        elif mode:
            yield '/power awake off', f'Turn off {AWAKE_MODES.get(mode, "Keep Awake")}'
        if data['hasBattery'] and data.get('saverActive') is not None:
            yield '/power saver ' + ('off' if data['saverActive'] else 'on'), 'Battery Saver'
        if data.get('profileEditable'):
            for profile in data.get('profiles') or ():
                if profile != data.get('profile'):
                    yield f'/power profile {profile}', 'Power mode'
        for field, cmd, low, label in (('brightness', 'brightness', 1, 'Display brightness'),
                                       ('kbdBrightness', 'kbd-brightness', 0, 'Keyboard brightness')):
            level = data.get(field)
            if level is not None and data.get('editable' if field == 'brightness' else 'kbdEditable'):
                for step in (-5, 5):
                    if (value := max(low, min(100, level + step))) != level:
                        yield f'/power {cmd} {value}', label
        yield '/power open', 'Power settings'


def device_review(argv):
    if argv[:2] == ['power', 'keep-unlocked']:
        return argv[2:] != ['off'] and argv[-1] != '--dry-run'
    return (len(argv) > 1 and argv[0] in ('network', 'bluetooth') and
            argv[1] != 'open' and argv[-1] != '--dry-run')


# Only these uncomplicated, reversible preferences are available to the console.
KEYS = {
    'appearance.mode': 'mode',
    'appearance.tint': 'tint',
    'appearance.accent': 'accent',
    'dock.size': 'size',
    'dock.position': 'position',
    'dock.dodge': 'dodge',
    'clock.format': 'clock.format',
}


def _usage(command):
    raise ValueError(f'Try lumen {command} {COMMAND_HELP[command][0]}'.rstrip())


def _fields(data, *keys):
    return {key: data.get(key) for key in keys}


def _number(text, low, high):
    if not re.fullmatch(r'[0-9]{1,3}', text) or not low <= int(text) <= high:
        raise ValueError(f'Enter a whole number from {low} to {high}.')
    return int(text)


def preferences(desktop):
    from clock_format import read_clock_format_pref
    from preferences import SIZES
    settings = desktop.settings
    state = settings.appearance.state
    prefs = desktop.preferences
    return {
        'appearance.mode': state['mode'],
        'appearance.tint': state['tinted'],
        'appearance.accent': '#' + state['accent'],
        'dock.size': next(name.lower() for name, size in SIZES.items() if size == prefs.size),
        'dock.position': dock_place.position(desktop),
        'dock.dodge': prefs.dodge,
        'clock.format': read_clock_format_pref(),
    }


def set_preference(desktop, key, value):
    from appearance import VALID_MODES, normalize_hex
    from clock_format import VALID_CLOCK_FORMATS
    from preferences import SIZES
    settings = desktop.settings
    if key not in KEYS:
        raise ValueError('Choose a setting from ' + ', '.join(KEYS))
    field = KEYS[key]
    value = str(value).lower()
    enums = {'mode': VALID_MODES, 'size': [name.lower() for name in SIZES], 'position': dock_place.POSITIONS,
             'clock.format': VALID_CLOCK_FORMATS}
    if field in enums:
        choices = enums[field]
        if value not in choices:
            raise ValueError('Choose ' + ', '.join(choices))
        value = choices.index(value)
    elif field in ('tint', 'dodge'):
        switches = {'on': True, 'off': False, 'true': True, 'false': False}
        if value not in switches:
            raise ValueError('Choose on or off.')
        value = switches[value]
    elif field == 'accent':
        value = normalize_hex(value, fallback=None)
    settings.apply_preference(field, value)
    settings.publish()


def _settings(desktop, args):
    from settings import ACTIONS_TABS, PAGES
    pages = sorted([*PAGES, *ACTIONS_TABS, 'dictation'])    # a page, or a tab of Input Devices or Actions & AI
    if not args:
        values = preferences(desktop)
        return dict(lines=[f'{k}  {v}' for k, v in values.items()], settings=values, pages=pages)
    if len(args) == 2 and args[0] == 'open':
        page = args[1].lower()
        if page not in pages:
            raise ValueError('Choose a page from ' + ', '.join(pages))
        desktop.settings.show(page)
        return dict(lines=[f'Opening System Settings · {page}'], page=page)
    if not ((len(args) == 2 and args[0] == 'get') or (len(args) == 3 and args[0] == 'set')):
        _usage('settings')
    key = args[1]
    if key not in KEYS:
        raise ValueError('Choose a setting from ' + ', '.join(KEYS))
    if args[0] == 'set':
        set_preference(desktop, key, args[2])
    value = preferences(desktop)[key]
    return dict(lines=[f'{key}  {value}'], key=key, value=value)


def _token(kind, key):
    # BlueZ paths contain hardware addresses. Keep them and profile UUIDs off
    # the wire, including completion, command history and review text.
    return f'@{kind}-' + hashlib.sha256(key.encode()).hexdigest()[:12]


def _devices(group, kind):
    from media import max_volume_for_kind
    selected = (group.get('selected') or {}).get('id')
    return [dict(_fields(d, 'id', 'label', 'volume', 'mute'), available=d.get('available', True),
                 selected=d['id'] == selected, target=_token(kind, d['id']), max_volume=max_volume_for_kind(kind))
            for d in group.get('devices', ())]


def _audio_label(device):
    if not device['available']:
        return device['label'] + ' · Unavailable'
    level = device['volume']
    filled = min(10, (level + 5) // 10)
    bar = '█' * filled + '░' * (10 - filled)
    muted = ' · Muted' if device['mute'] else ''
    selected = ' · Default' if device['selected'] else ''
    return f"{device['label']} · {bar} {level}%{muted}{selected}"


def _audio(settings, args):
    data = settings.data
    is_input = args[:1] == ['input']
    if is_input:
        args = args[1:]
    kind = 'source' if is_input else 'sink'
    if args:
        from media import audio_request, max_volume_for_kind
        devices = _devices(data.get(kind) or {}, kind)
        if args[0] == 'use' and len(args) > 1:
            target = ' '.join(args[1:])
            if target.startswith(('@sink-', '@source-')):
                matches = [d for d in devices if d['target'] == target]
            else:
                name = target.removeprefix('@').casefold()
                matches = [d for d in devices if name and name in (d['id'].casefold(), d['label'].casefold())]
            if len(matches) != 1:
                raise ValueError('Choose one device by its full label or ID from lumen audio.')
            action, value = 'device', matches[0]['id']
        else:
            if args[0] in ('mute', 'unmute') and len(args) <= 2:
                action, value, guard = 'mute', args[0] == 'mute', args[1:]
            elif args[0] == 'volume' and len(args) in (2, 3):
                action, value, guard = 'volume', _number(args[1], 0, max_volume_for_kind(kind)), args[2:]
            else:
                _usage('audio')
            if guard and not any(d['selected'] and d['target'] == guard[0] for d in devices):
                raise ValueError('The default device changed. Choose it again with lumen audio.')
        # The normal Settings path silently ignores stale routes. Validate here
        # too, so the CLI can distinguish a rejected request from a queued one.
        audio_request(data, f'{kind}.{action}', value)
        if action == 'device':
            settings.set_media_device(kind, value)
        elif action == 'mute':
            settings.set_media_mute(kind, value)
        else:
            settings.set_media_volume(kind, value)
    lines = ['Audio change requested.'] if args else []
    result = dict(lines=lines, requested=bool(args), device_list='audio')
    for field, title, key in [('outputs', 'Output', 'sink'), ('inputs', 'Input', 'source')]:
        if is_input and key != 'source':
            continue
        group = data.get(key) or {}
        devices = result[field] = _devices(group, key)
        if not devices:
            lines.append(f'{title}  Unavailable in this session')
        for d in devices:
            lines.append(f"{title}  {_audio_label(d)}  {d['target']}")
        if group.get('error'):
            lines.append(group['error'])
            result[field + '_error'] = group['error']
    return result


def _wifi_editable(data):
    return bool(data.get('manager') and data.get('wifiHardware') and data.get('wifiAllowed')
                and data.get('wireless') is not None)


def _vpn_profiles(data):
    for profile in data.get('vpns', ()):
        uuid = profile.get('uuid')
        if not uuid or not profile.get('name'):
            continue
        active = bool(profile.get('active'))
        busy = bool(profile.get('activating'))
        action = None
        if data.get('manager') and not busy:
            action = 'disconnect' if active else 'connect'
        yield uuid, dict(target=_token('vpn', uuid), name=profile['name'], active=active,
                         busy=busy, action=action)


def _network(data):
    from status_controls import connection_detail
    result = _fields(data, 'device', 'deviceType', 'connection', 'ip', 'gateway', 'internet', 'manager', 'wireless')
    title = result['connection'] or result['device'] or ('No connection' if data else 'Checking connection')
    lines = [' · '.join(filter(None, (title, connection_detail(data))))]
    for label, key in [('Interface', 'device'), ('Gateway', 'gateway')]:
        if result[key] and title != result[key]:
            lines.append(f'{label}  {result[key]}')
    if result['wireless'] is not None:
        lines.append('Wi-Fi  ' + ('On' if result['wireless'] else 'Off'))
    profiles = [row for _, row in _vpn_profiles(data)]
    for row in profiles:
        detail = 'Changing' if row['busy'] else 'Connected' if row['active'] else 'Disconnected'
        lines.append(f"VPN  {row['name']} · {detail}  {row['target']}")
    vpns = [v['name'] for v in data.get('vpns', ()) if v.get('active')]
    return dict(result, device_list='network', lines=lines, vpns=vpns, vpn_profiles=profiles,
                wifi_editable=_wifi_editable(data))


def _paired_devices(state):
    # Allowlist BlueZ fields. A snapshot can also hold PINs and pairing codes.
    from bluetooth import is_mac_alias
    for device in state.get('myDevices', ()):
        path = device.get('path')
        row = _fields(device, 'name', 'connected', 'battery')
        if not row['name'] or is_mac_alias(row['name']):
            row['name'] = device.get('categoryLabel') or 'Bluetooth device'
        else:
            row['name'] = ' '.join(row['name'].splitlines())
        busy = bool(device.get('connecting'))
        action = None
        if state.get('present') and state.get('powered') and path and not busy:
            if row['connected']:
                action = 'disconnect'
            elif device.get('paired') and not device.get('blocked'):
                action = 'connect'
        yield path, dict(row, target=_token('bt', path) if path else None, busy=busy, action=action)


def _bluetooth(state):
    devices = [row for _, row in _paired_devices(state)]
    status = 'On' if state.get('powered') else 'Off'
    lines = ['Bluetooth  ' + (status if state.get('present') else 'Unavailable')]
    for device in devices:
        detail = 'Changing' if device['busy'] else 'Connected' if device['connected'] else 'Paired'
        if device['battery'] is not None:
            detail += f" · {device['battery']}%"
        target = f"  {device['target']}" if device['target'] else ''
        lines.append(f"{device['name']}  {detail}{target}")
    return dict(_fields(state, 'present', 'powered'), device_list='bluetooth', devices=devices, lines=lines)


def _connectivity(settings, command, args):
    preview = args[-1:] == ['--dry-run']
    revision = None
    if preview:
        args = args[:-1]
    elif len(args) >= 2 and args[-2] == '--revision':
        revision = args[-1]
        args = args[:-2]

    if command == 'network' and args in (['wifi', 'on'], ['wifi', 'off']):
        data = settings.data
        enabled = args[1] == 'on'
        if not _wifi_editable(data) or enabled == data['wireless']:
            raise ValueError('Wi-Fi switching is unavailable or already set. Check lumen network.')
        confirm = 'Turn Wi-Fi ' + args[1]
        lines = [confirm]
        if not enabled:
            lines.append('This disconnects Wi-Fi and may interrupt active sessions.')
            if data.get('deviceType') == 'wifi' and data.get('connection'):
                lines.append('Current network · ' + data['connection'])
        dispatch = settings.network_controls.set_wifi_powered
        params = (enabled,)
    else:
        bluetooth = command == 'bluetooth'
        if not bluetooth:
            if args[:1] != ['vpn']:
                _usage(command)
            args = args[1:]
        if len(args) != 2 or args[0] not in ('connect', 'disconnect'):
            _usage(command)
        action, target = args
        rows = _paired_devices(settings.bluetooth_service.state) if bluetooth else _vpn_profiles(settings.data)
        if target.startswith('@'):
            matches = [(key, row) for key, row in rows if row['target'] == target]
        else:
            matches = [(key, row) for key, row in rows if row['name'].casefold() == target.casefold()]
        if len(matches) != 1 or matches[0][1]['action'] != action:
            raise ValueError(f'Choose one available target for {action} from lumen {command}.')
        key, row = matches[0]
        confirm = action.capitalize() + (' Bluetooth device' if bluetooth else ' VPN')
        lines = [f"{confirm} · {row['name']}  {row['target']}"]
        if bluetooth:
            service = settings.bluetooth_service
            dispatch = service.connect_device if action == 'connect' else service.disconnect_device
            params = (key,)
        else:
            if action == 'disconnect':
                lines.append('Network traffic may continue outside the VPN.')
            dispatch = settings.network_controls.toggle_vpn
            params = (key, action == 'connect')

    # Rebuild from the main-loop snapshot at confirmation. Bind only identity
    # and effects, so a battery update cannot invalidate an unchanged review.
    fingerprint = hashlib.sha256(json.dumps([lines, params]).encode()).hexdigest()
    if revision is not None and revision != fingerprint:
        raise ValueError('The connection changed. Review the request again.')
    if preview:
        return dict(lines=lines, preview=True, confirm=confirm, revision=fingerprint)
    dispatch(*params)
    return dict(lines=[lines[0] + ' · Requested', f'Check lumen {command} for the current state.'],
                requested=True)


AWAKE_MODES = {'awake': 'Keep Awake', 'unlocked': 'Keep Unlocked'}


def has_battery(state):
    """Desktops also have power controls. Older snapshots describe batteries only."""
    if 'hasBattery' in state:
        return bool(state['hasBattery'])
    return bool(state.get('present'))


def _minutes(seconds):
    if seconds <= 0:
        return 'Never'
    if seconds < 60:
        return f'{math.ceil(seconds)} sec'
    minutes = math.ceil(seconds / 60)
    hours, rest = divmod(minutes, 60)
    return ' '.join(filter(None, (f'{hours} hr' if hours else '', f'{rest} min' if rest else '')))


def power_source(data):
    """One line for the battery, or for a desktop without one."""
    if data['hasBattery']:
        return ' · '.join(filter(None, (data.get('summary'), data.get('source'), power_watts(data))))
    return ' · '.join(filter(None, ('AC Power · Desktop', power_watts(data))))


def power_watts(data):
    watts = data.get('powerWatts')
    return f'{watts:.1f} W' if watts else ''


def power_health(data):
    if not data['hasBattery']:
        return ''
    health, cycles, limit = (data.get(k) for k in ('healthPercent', 'cycleCount', 'chargeLimit'))
    return ' · '.join(filter(None, (
        f'{health}% health' if health is not None else '',
        f"{cycles} {'cycle' if cycles == 1 else 'cycles'}" if cycles is not None else '',
        f'{limit}% limit' if limit and limit < 100 else '')))


def power_rule(data):
    rule = {'battery': 'On Battery', 'ac': 'Plugged In'}.get(data.get('activeRuleSource'))
    if not rule:
        return ''
    return ' · '.join([rule, *(f'{label} {_minutes(data[key])}' for label, key in (
        ('Display off', 'displayOffSeconds'), ('Lock', 'lockDelaySeconds'), ('Suspend', 'sleepDelaySeconds'))
        if data.get(key) is not None)])


def power_profile(data):
    return data.get('profile') or ('TLP' if data.get('tlpActive') else '')


def power_awake(data):
    """Describe the manual choice and anything else that is holding off sleep."""
    if not data.get('stayAwakeMode') and not data.get('effectiveKeepAwake'):
        return ''
    mode = AWAKE_MODES.get(data.get('stayAwakeMode'))
    parts = [mode or 'Off']
    if mode:
        remaining, duration = data.get('stayAwakeRemaining'), data.get('stayAwakeDuration')
        if duration == 'agents':
            parts.append('Until agents finish')
        elif remaining is not None and duration != 'indefinite':
            parts.append(_minutes(max(1, remaining)) + ' left')
    if reasons := data.get('autoAwakeReasons'):
        auto = 'Auto: ' + ', '.join(reasons)
        parts = [*parts, auto] if mode else [auto]
    elif not mode and data.get('effectiveKeepAwake'):
        parts = ['Keep Awake · Automatic']
    return ' · '.join(parts)


def charge_limited(data):
    """The battery is plugged in and holding at its configured limit."""
    limit, level = data.get('chargeLimit'), data.get('capacity')
    return bool(data.get('hasBattery') and limit and limit < 100 and level is not None and level >= limit - 1
                and data.get('acOnline') is not False and not data.get('discharging'))


def draining(data):
    """Performance mode is a likely cause only while the battery supplies the power."""
    return bool(data.get('discharging') and data.get('profile') == 'performance')


def _power_controls(settings):
    from settings import PERSONAL, SEAT
    if not (PERSONAL and SEAT):
        raise ValueError('Power information requires a personal login.')
    return settings.power_controls


def awake_state(settings):
    """Return the manual mode, its duration and a local deadline for a timer."""
    state = _power_controls(settings).state
    mode, duration = state.get('stayAwakeMode'), state.get('stayAwakeDuration')
    if mode not in ('off', *AWAKE_MODES):
        raise ValueError('Keep Awake is unavailable in this session.')
    remaining = state.get('stayAwakeRemaining')
    timed = mode != 'off' and duration in AWAKE_TIMES and remaining is not None
    return (mode, None if mode == 'off' else duration), time.monotonic() + remaining if timed else None


def restore_awake(settings, prior, deadline):
    """Resume a prior choice. An expired timer stays off, and undo never extends an unlocked period."""
    mode, duration = prior
    left = None if deadline is None else deadline - time.monotonic()
    if left is not None:
        if mode == 'unlocked':
            # Only fixed durations exist. Allow a minute of slack to undo at once.
            duration = next((d for d, seconds in reversed(AWAKE_TIMES.items()) if seconds <= left + 60), None)
        if left <= 0 or duration is None:
            mode, duration = 'off', None
    _set_awake(settings.power_controls, mode, duration)


def _set_awake(controls, mode, duration=None):
    if mode == 'off':
        controls.set_stay_awake('off')
    else:
        controls.set_stay_awake(mode, duration)


def power_request(settings, args):
    """Validate one change against the live snapshot. Return the call that applies it."""
    controls = _power_controls(settings)
    state = controls.state
    match args:
        case ['brightness', value]:
            value = _number(value, 1, 100)
            if not state.get('editable') or not state.get('present'):
                raise ValueError('Display brightness control is unavailable in this session.')
            return lambda: controls.change(state['device'], value)
        case ['kbd-brightness', value]:
            value = _number(value, 0, 100)
            if not state.get('kbdDevice') or not state.get('kbdEditable', True):
                raise ValueError('Keyboard brightness control is unavailable in this session.')
            return lambda: controls.change_kbd_brightness(value)
        case ['profile', profile]:
            if not state.get('profileEditable') or not state.get('present'):
                raise ValueError('TLP manages power on this computer. Power profiles are unavailable.'
                                 if state.get('tlpActive') else
                                 'Power profiles are unavailable in this session.')
            if profile not in state['profiles']:
                raise ValueError('Choose ' + ', '.join(state['profiles']))
            return lambda: controls.change_profile(profile)
        case ['saver', 'on' | 'off' as value]:
            if not has_battery(state) or state.get('saverActive') is None:
                raise ValueError('Battery Saver requires a battery.')
            return lambda: controls.set_battery_saver(value == 'on')
        case ['awake', value] if value in POWER_CHOICES['awake']:
            awake_state(settings)
            mode = 'off' if value == 'off' else 'awake'
            return lambda: _set_awake(controls, mode, 'indefinite' if value == 'on' else value)
        case ['keep-unlocked', value] if value in POWER_CHOICES['keep-unlocked']:
            awake_state(settings)
            if value == 'off':
                return lambda: _set_awake(controls, 'off')
            return lambda: _set_awake(controls, 'unlocked', value)
    _usage('power')


def _keep_unlocked(settings, args):
    """Pausing the idle lock gets the same bound review as a network interruption."""
    preview = args[-1:] == ['--dry-run']
    revision = None
    if preview:
        args = args[:-1]
    elif len(args) >= 2 and args[-2] == '--revision':
        revision, args = args[-1], args[:-2]
    dispatch = power_request(settings, args)
    current, _ = awake_state(settings)
    if args[1] == 'off':
        # Restoring the lock needs no review. Never cancel an unrelated Keep Awake.
        if preview or revision is not None:
            _usage('power')
        if current[0] != 'unlocked':
            return dict(lines=['Keep Unlocked is already off.'], requested=False)
        dispatch()
        return dict(lines=['Keep Unlocked off · Requested'], requested=True)
    period = {'agents': 'until agents finish', 'indefinite': 'until turned off'}.get(
        args[1], 'for ' + _minutes(AWAKE_TIMES.get(args[1], 0)))
    confirm = 'Turn on Keep Unlocked'
    lines = [f'{confirm} · {period}',
             'The screen will not lock automatically while idle. Anyone nearby can use this session.',
             'Super+L and locking before suspend stay active.']
    if current[0] != 'off':
        lines.append(f'Replaces {AWAKE_MODES[current[0]]}.')
    fingerprint = hashlib.sha256(json.dumps([lines, args, current]).encode()).hexdigest()
    if revision is not None and revision != fingerprint:
        raise ValueError('Keep Awake changed. Review the request again.')
    if preview:
        return dict(lines=lines, preview=True, confirm=confirm, revision=fingerprint)
    dispatch()
    return dict(lines=[lines[0] + ' · Requested', *lines[1:3]], requested=True)


def _power(settings, args):
    if args[:1] == ['keep-unlocked']:
        return _keep_unlocked(settings, args)
    if args:
        power_request(settings, args)()
        return dict(lines=['Power change requested.'], requested=True)
    try:
        state = _power_controls(settings).state
    except ValueError as exc:
        return dict(lines=[str(exc)], available=False)
    result = _fields(state, 'present', 'capacity', 'charging', 'source', 'summary', 'acOnline', 'powerWatts',
                     'healthPercent', 'cycleCount', 'chargeLimitSupported', 'chargeLimit', 'profile', 'profiles',
                     'profileEditable', 'tlpActive', 'saverActive', 'manualSaver', 'autoSaver', 'autoSaverPercent',
                     'editable', 'kbdEditable', 'stayAwakeMode', 'stayAwakeDuration', 'stayAwakeRemaining',
                     'effectiveKeepAwake', 'effectiveKeepUnlocked', 'autoAwakeReasons', 'agentKeepAwake',
                     'sshKeepAwakeAc', 'activeRuleSource', 'displayOffSeconds', 'lockDelaySeconds',
                     'sleepDelaySeconds', 'lidAction')
    result['hasBattery'] = has_battery(state)
    result['discharging'] = bool(result['hasBattery'] and not state.get('charging') and (
        state.get('acOnline') is False or str(state.get('source')).startswith('On battery')))
    result['brightness'] = state.get('brightness') if state.get('device') else None
    result['kbdBrightness'] = state.get('kbdBrightness') if state.get('kbdDevice') else None
    if not state.get('present'):
        lines = ['No battery detected' if state else 'Power status unavailable']
    else:
        lines = [power_source(result)]
    if health := power_health(result):
        lines.append('Battery  ' + health)
    if rule := power_rule(result):
        lines.append(rule)
    if profile := power_profile(result):
        lines.append('Power profile  ' + profile)
    for label, key in (('Brightness', 'brightness'), ('Keyboard brightness', 'kbdBrightness')):
        if result[key] is not None:
            lines.append(f'{label}  {result[key]}%')
    if result['hasBattery'] and result['saverActive'] is not None:
        auto = f" · Automatic at {result['autoSaverPercent']}%" if (
            result['autoSaver'] and result['autoSaverPercent']) else ''
        lines.append('Battery Saver  ' + ('On' if result['saverActive'] else 'Off') + auto)
    if awake := power_awake(result):
        lines.append('Stay awake  ' + awake)
    return dict(result, lines=lines, available=bool(state), device_list='power' if state else None)


def _displays(desktop):
    outputs = []
    for output in desktop.settings.displays.live_outputs:
        mode = output.active_mode() if output.enabled else None
        outputs.append(dict(name=output.name, enabled=output.enabled, mode=mode.label() if mode else None,
                            x=output.x, y=output.y, scale=output.scale))
    if not outputs:
        # The display backend can be disabled in a nested session. GDK
        # provides logical geometry there, without a physical mode.
        for monitor in desktop.views:
            rect = monitor.get_geometry()
            outputs.append(dict(name=monitor.get_model() or 'Display', enabled=True, mode=None,
                                x=rect.x, y=rect.y, width=rect.width, height=rect.height, scale=None))
    lines = []
    for output in outputs:
        if not output['enabled']:
            lines.append(f"{output['name']}  Off")
            continue
        mode = output['mode'] or 'Unknown mode'
        if 'width' in output:
            mode = f"{output['width']} × {output['height']} logical"
        scale = f" · {output['scale']:g}×" if output['scale'] else ''
        lines.append(f"{output['name']}  {mode}{scale} · ({output['x']}, {output['y']})")
    return dict(lines=lines or ['No display detected'], outputs=outputs)


def _privacy(snapshot):
    from privacy import build_popover_state
    state = build_popover_state(snapshot)
    lines = []
    for field, title in [('activeApps', 'Active now'), ('recentApps', 'Recently used')]:
        for app in state[field]:
            lines.append(f"{title}  {app['appName']} · {', '.join(app['capLabels'])}")
    return dict(lines=lines or ['No active or recent capture detected'],
                active=state['activeApps'], recent=state['recentApps'],
                sharing=state['screenSharing'], mic_muted=state['micMuted'])


def _quiet(store, args):
    if args in (['on'], ['off']):
        store.set_preference('dnd', args[0] == 'on')
    elif args:
        duration = re.fullmatch(r'([1-9][0-9]{0,3})(m|h)', args[0])
        if len(args) != 1 or not duration:
            _usage('quiet')
        store.quiet_for(int(duration[1]) * (60 if duration[2] == 'm' else 3600))
    label = 'On' if store.dnd else 'Off'
    seconds = None
    if store.dnd_until:
        seconds = max(0, math.ceil(store.dnd_until - time.monotonic()))
        label += f' · {math.ceil(seconds / 60)} min left'
    return dict(lines=[f'Do Not Disturb  {label}'], dnd=store.dnd, remaining_seconds=seconds)


def _notification_counts(attention, new):
    return f"Needs attention  {attention} · New groups  {new}"


def _notifications(store, args):
    if args == ['open']:
        if not store.history:
            store.toggle()
        if not store.history:
            raise ValueError('Notification history is unavailable.')
    elif args:
        _usage('notifications')
    attention, new = store.counts()
    result = _quiet(store, [])
    result['lines'].insert(0, _notification_counts(attention, new))
    return dict(result, attention=attention, new=new)


def _notify(store, args):
    if len(args) not in (1, 2) or not args[0].strip():
        _usage('notify')
    if len(args[0]) > 512 or (len(args) == 2 and len(args[1]) > 8192):
        raise ValueError('Use up to 512 characters for the title and 8192 for the message.')
    try:
        ident = store.notify(None, 'Lumen', 0, '', args[0], args[1] if len(args) == 2 else '',
                             [], {'urgency': 0}, -1)
    except OverflowError:
        raise ValueError('Notification history is full.') from None
    if ident not in store.entries:
        raise ValueError('Notifications are disabled for other applications.')
    return dict(lines=['Added to notification history.'], id=ident)


# Keep peer-provided operation IDs off the command line. started_seq is unique
# within this shell and remains stable through reordering and progress updates.
_SESSION = secrets.token_hex(3)


def _jobs(desktop, args):
    controller = desktop.activities
    items = {f'{_SESSION}-{item.started_seq}': item for item in controller.items()}
    if desktop.notifications.private():
        if args:
            raise ValueError('Open Activities to control jobs while sharing.')
        return dict(lines=[f'Activities  {len(items)} · Details hidden while sharing'], redacted=True,
                    job_count=len(items), jobs=[])
    if args:
        if len(args) != 2 or args[0] not in ('show', 'cancel'):
            _usage('jobs')
        ident = args[1].removeprefix('@')
        item = items.get(ident)
        if item is None:
            raise ValueError('Unknown activity. Run lumen jobs to check the current list.')
        if args[0] == 'cancel':
            if not item.can_stop or item.stopping or not controller.stop(item.id):
                raise ValueError('This activity cannot be canceled right now.')
            message = 'Cancellation requested'
        else:
            if not item.can_show or not controller.show(item.id):
                raise ValueError('This activity cannot be opened right now.')
            message = 'Open requested'
        return dict(lines=[f'{message} · {item.label}'], id=ident, requested=True)
    lines, jobs = [], []
    for ident, item in items.items():
        cancel = item.can_stop and not item.stopping
        jobs.append(dict(id=ident, app=item.app_name, label=item.label, status=item.status,
                         percent=item.percent, stopping=item.stopping, can_cancel=cancel, can_show=item.can_show))
        details = [item.app_name, item.label, 'Canceling' if item.stopping else item.status]
        if item.percent is not None:
            details.append(f'{item.percent}%')
        lines.append(ident + '  ' + ' · '.join(filter(None, details)))
    return dict(lines=lines or ['No live activities'], jobs=jobs, job_count=len(items))


def _status(desktop):
    panel = desktop.workspaces.panel_model()
    workspace = panel['name']
    windows = len(desktop.switcher.live_windows)
    scheme = desktop.settings.appearance.effective_scheme()
    jobs = len(desktop.activities.items())
    attention, new = desktop.notifications.counts()
    windows_label = 'window' if windows == 1 else 'windows'
    lines = [f'{workspace} · {windows} {windows_label} · {scheme.capitalize()}',
             f'Activities  {jobs} · {_notification_counts(attention, new)}']
    if desktop.notifications.dnd:
        lines.extend(_quiet(desktop.notifications, [])['lines'])
    installed = bool(os.getenv('LUMEN_INSTALLED'))
    runtime = os.getenv('LUMEN_RUN')
    personal = 'LUMEN_PERSONAL' in os.environ
    # Only a personal login may sample this machine. A nested desktop can
    # see the host's procfs even when its HOME and session bus are private.
    personal_login = personal and 'LUMEN_LOGIN' in os.environ
    sharing = desktop.notifications.private()
    demo = getattr(getattr(desktop, 'capture', None), 'demo', None)
    presentation = sorted(demo.visible() & {'dashboards', 'titles'}) if sharing and demo else []
    metrics = {}
    if personal_login and not sharing:
        power = desktop.settings.power_controls.state
        metrics = dict(device=desktop.settings.data.get('device'),
                       battery=power.get('capacity') if has_battery(power) else None)
    account_socket = bool(installed and personal and runtime and (Path(runtime) / 'library.sock').is_socket())
    actions = getattr(getattr(desktop, 'clipboard', None), 'actions', None)
    meta = getattr(actions, 'selection_meta', None)
    protected = isinstance(meta, dict) and bool(meta.get('protected'))
    return dict(lines=lines, workspace=workspace, window_count=windows, appearance=scheme, protected=protected,
                accent=desktop.settings.appearance.state.get('accent'),
                reduced_motion=panel['reducedMotion'], installed=installed, personal=personal,
                account_socket=account_socket, personal_login=personal_login, sharing=sharing, presentation=presentation, **metrics,
                job_count=jobs, attention=attention, new=new, dnd=desktop.notifications.dnd)


def handle(desktop, argv: list[str]) -> dict:
    command, *args = argv
    settings = desktop.settings
    if command not in COMMAND_HELP:
        raise ValueError('Unknown desktop command.')
    if command in ('network', 'bluetooth', 'displays', 'power') and args == ['open']:
        return _settings(desktop, ['open', command])
    if args and COMMAND_HELP[command][0] in ('', '[open]') and command != 'notifications':
        _usage(command)
    if command == 'status':
        return _status(desktop)
    if command == 'settings':
        return _settings(desktop, args)
    if command == 'theme':
        if len(args) > 1:
            _usage(command)
        return _settings(desktop, ['set' if args else 'get', 'appearance.mode', *args])
    if command == 'audio':
        return _audio(settings, args)
    if command == 'power':
        return _power(settings, args)
    if command in ('network', 'bluetooth') and args:
        return _connectivity(settings, command, args)
    if command == 'network':
        return _network(settings.data)
    if command == 'bluetooth':
        return _bluetooth(settings.bluetooth_service.state)
    if command == 'displays':
        return _displays(desktop)
    if command == 'privacy':
        return _privacy(desktop.privacy.snapshot())
    if command == 'notifications':
        return _notifications(desktop.notifications, args)
    if command == 'quiet':
        return _quiet(desktop.notifications, args)
    if command == 'notify':
        return _notify(desktop.notifications, args)
    if command == 'jobs':
        return _jobs(desktop, args)
    _usage(command)
