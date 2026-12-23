# SPDX-License-Identifier: GPL-2.0-or-later
"""Local troubleshooting. Only the console's reviewed planner can make changes."""
import re

_HEADPHONES = r'\b(?:headphones?|headsets?|earphones?|earbuds?|airpods?|buds)\b'
_SPEAKERS = r'\bspeakers?\b'
_MIC = r'\b(?:mic|microphones?)\b'
_TOPICS = (
    ('audio', rf'{_HEADPHONES}|{_MIC}|{_SPEAKERS}|\b(?:sound|audio|volume|hear|playback)\b'),
    ('bluetooth', r'\bbluetooth\b'),
    ('network', r'\b(?:network|internet|wi[- ‑]?fi|ethernet|offline|online|vpn)\b'),
    ('printing', r'\b(?:print|printers?|printing|cups)\b'),
    ('accounts', r'\baccounts?\b'),
    ('displays', r'\b(?:displays?|monitors?|screens?)\b'),
    ('graphics', r'\b(?:gpu|graphics)\b'),
    ('power', r'\b(?:battery|brightness|power)\b'),
    ('storage', r'\b(?:storage|disk|space)\b'),
    ('packages', r'\b(?:packages?|updates?)\b'),
    ('session', r'\b(?:desktop|session|shell|login|lumenstep)\b'),
)
_ERRORS = (OSError, RuntimeError, ValueError)


def _topic(text):
    return next((topic for topic, pattern in _TOPICS if re.search(pattern, text)), None)


def matches(text):
    """Leave commands and ordinary action requests to the command and plan parsers."""
    text = text.strip().casefold().replace('’', "'")
    if text.startswith('/') or not _topic(text):
        return False
    return bool(
        re.match(r"(?:why|what's wrong|what is wrong|how (?:do|can) i fix|diagnose|troubleshoot)\b", text)
        or re.match(r"(?:no (?:audio|sound|internet)|i can'?t hear)\b", text)
        or re.search(r"\b(?:isn't|aren't|doesn't|won't|can't|stopped) "
                     r"(?:work|working|connect|connecting|connected|playing|pair|pairing)\b", text)
        or re.search(r"\b(?:not (?:working|connecting|connected|playing|pairing)|don't work|"
                     r"(?:is|are) (?:silent|offline|muted|disconnected))\b", text))


def _report(lines, step=None, target=None):
    # A route switch can change the default for a subsequent volume command.
    # Diagnose again after each reviewed change, never chain speculative fixes.
    if step:
        return dict(lines=lines, steps=[step], target=target)
    return dict(lines=lines, steps=[])


def _network(data, text):
    lines = []
    if not data.get('manager'):
        lines.append('NetworkManager is unavailable. Another service may manage this connection.')
    if data.get('wireless') is False:
        lines.append('Wi-Fi is off. Check the Wi-Fi switch in System Settings → Network.')
    if not (data.get('connection') or data.get('device')):
        lines.append('No active connection reported. Check the cable or choose a network in Settings.')
    elif data.get('deviceType') == 'wifi' and data.get('wireless') is not False:
        lines.append('The active connection uses Wi-Fi.')
    else:
        lines.append('A local connection is present.')
    if re.search(r'\bvpn\b', text):
        profiles = data.get('vpn_profiles', [])
        active = sum(bool(d['active']) for d in profiles)
        lines.append(f'{active} of {len(profiles)} saved VPNs active. Check /network for profile status.')
    if data.get('manager'):
        lines.append({
            'Full': 'NetworkManager reports internet access. Check whether other apps can connect.',
            'Portal': 'Network sign-in required. Open a browser to sign in.',
            'Limited': 'NetworkManager reports limited connectivity. Check the router or try another network.',
            'None': 'NetworkManager reports no internet access. Check the router or try another network.',
        }.get(data.get('internet'), 'Internet access is unknown. Check System Settings → Network.'))
    return _report(lines)


def _bluetooth(fetch, lines, pattern=None):
    try:
        data = fetch(['bluetooth'])
    except _ERRORS:
        lines.append('Bluetooth status unavailable. Check /doctor bluetooth.')
        return _report(lines)
    if not data.get('present'):
        lines.append('No Bluetooth adapter reported. Check the adapter or radio switch.')
    elif not data.get('powered'):
        lines.append('Bluetooth is off. Turn it on in System Settings → Bluetooth.')
    else:
        devices = data.get('devices', [])
        if not pattern:
            connected = sum(bool(d.get('connected')) for d in devices)
            lines.append(f'Bluetooth is on. {connected} of {len(devices)} listed devices connected.')
            lines.append('Check /bluetooth for device status or pair a device in System Settings → Bluetooth.')
            return _report(lines)
        matches = [d for d in devices if re.search(pattern, d['name'].casefold())]
        if not matches:
            lines.append('No matching Bluetooth device identified. Check pairing in System Settings → Bluetooth.')
        elif len(matches) > 1:
            lines.append('Several Bluetooth devices match. Choose one in /bluetooth.')
        else:
            device = matches[0]
            name, target = device['name'], device.get('target')
            if device.get('busy'):
                lines.append(f'{name} · Connection changing. Follow /watch bluetooth.')
            elif device.get('connected'):
                lines.append(f'{name} · Connected. Check the output in Sound & Media.')
            elif device.get('action') == 'connect' and target:
                lines.append(f'{name} · Paired but disconnected. Review the connection request, then check /audio.')
                return _report(lines, ['bluetooth', 'connect', target], target)
            else:
                lines.append(f'{name} · Connection unavailable. Check System Settings → Bluetooth.')
    return _report(lines)


def _level(device):
    state = 'muted' if device.get('mute') else 'unmuted'
    return f"{device['label']} · {state} · {device['volume']}%"


def _default(rows):
    selected = [d for d in rows if d.get('selected')]
    if len(selected) == 1 and selected[0].get('available'):
        return selected[0]


def _audio(text, fetch):
    mic = bool(re.search(_MIC, text))
    field, kind = ('inputs', 'input') if mic else ('outputs', 'output')
    data = fetch(['audio'])
    rows = data.get(field, [])
    current = _default(rows)
    if data.get(field + '_error'):
        return _report([f'Audio {kind} status is unreliable. Check Sound & Media and try again.'])
    lines = [f'Default {kind} · {_level(current)}' if current else
             f'No available default {kind} reported. Check Sound & Media.']
    if mic:
        lines.append('Check input volume and use Test microphone in Sound & Media.')
        return _report(lines)

    pattern = next((p for p in (_HEADPHONES, _SPEAKERS) if re.search(p, text)), None)
    # A local speaker can have the same generic label as a wireless one.
    if 'bluetooth' in text:
        return _bluetooth(fetch, lines, pattern)
    if pattern:
        outputs = [d for d in rows if d.get('available') and re.search(pattern, d['label'].casefold())]
        if not outputs:
            lines.append('No matching audio output identified. Check the connection in Sound & Media.')
            if pattern == _HEADPHONES and not re.search(r'\b(?:wired|usb)\b', text):
                return _bluetooth(fetch, lines, pattern)
            return _report(lines)
        if len(outputs) > 1:
            lines.append('Several outputs match. Choose one in Sound & Media.')
            return _report(lines)
        if current and outputs[0] != current:
            output = outputs[0]
            lines.append(f'Available output · {_level(output)}')
            lines.append('Review switching the default output, then check playback in the app.')
            return _report(lines, ['audio', 'use', output['target']], output['target'])

    if not current:
        return _report(lines)
    if current['mute']:
        lines.append('Muted output blocks playback. Review unmuting the default output.')
        return _report(lines, ['audio', 'unmute'], current['target'])
    if current['volume'] == 0:
        lines.append('Volume is zero. Review raising it to 30%.')
        return _report(lines, ['audio', 'volume', '30'], current['target'])
    lines.append('Use Test speakers in Sound & Media. If you hear it, check the app’s output and volume.')
    return _report(lines)


def diagnose(text, fetch):
    """Read only relevant catalogs, keeping raw snapshots out of the report."""
    text = text.strip().casefold()
    topic = _topic(text)
    if not topic:
        return _report(['Try asking about headphones, Bluetooth, Wi-Fi or a topic from /help doctor.'])
    try:
        if topic == 'audio':
            return _audio(text, fetch)
        if topic == 'bluetooth':
            return _bluetooth(fetch, [])
        if topic == 'network':
            return _network(fetch(['network']), text)
        return _report(fetch(['doctor', topic])['lines'])
    except _ERRORS:
        return _report([f'{topic.capitalize()} status unavailable. Check /doctor {topic} in an unlocked session.'])


def verify(report, fetch):
    """Read once. A queued device request can still be pending after approval."""
    target = report.get('target')
    steps = report.get('steps', [])
    if not target or len(steps) != 1:
        return dict(verified=False, lines=['No matching diagnostic step to verify.'])
    step = steps[0]
    try:
        if step == ['bluetooth', 'connect', target]:
            data = fetch(['bluetooth'])
            rows = [d for d in data['devices'] if d['target'] == target]
            if (data.get('present') and data.get('powered') and len(rows) == 1
                    and rows[0].get('connected') and not rows[0].get('busy')):
                return dict(verified=True, lines=[f"Verified · {rows[0]['name']} · Connected",
                                                 'Check /audio for the new output.'])
            watch = 'bluetooth'
        elif step in (['audio', 'use', target], ['audio', 'unmute'], ['audio', 'volume', '30']):
            data = fetch(['audio'])
            row = _default(data['outputs'])
            if row and row['target'] == target and not data.get('outputs_error'):
                if (step[1] == 'use' or (step[1] == 'unmute' and row.get('mute') is False)
                        or (step[1] == 'volume' and row.get('volume') == 30)):
                    hint = ('Check mute and volume in /audio.' if row['mute'] or row['volume'] == 0
                            else 'Check playback with Test speakers in Sound & Media.')
                    return dict(verified=True, lines=[f'Verified default output · {_level(row)}', hint])
            watch = 'audio'
        else:
            return dict(verified=False, lines=['No matching diagnostic step to verify.'])
    except _ERRORS:
        return dict(verified=False, lines=['Could not verify the change. Check the device in System Settings.'])
    return dict(verified=False, lines=[f'Change not confirmed yet. Follow /watch {watch} before trying again.'])
