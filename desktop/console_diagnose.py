# SPDX-License-Identifier: GPL-2.0-or-later
"""Local troubleshooting. Only the console's reviewed planner can make changes."""
import re

import console_services as services

_HEADPHONES = r'\b(?:headphones?|headsets?|earphones?|earbuds?|airpods?|buds)\b'
_SPEAKERS = r'\bspeakers?\b'
_MIC = r'\b(?:mic|microphones?)\b'
_DEVICE = r'(?:my |the |this )?(?:computer|laptop|desktop|pc|machine|system)'
_SLOW = (rf"\b(?:{_DEVICE}(?:['’]s| is| feels| runs| has been)|is {_DEVICE}|does {_DEVICE} (?:run|feel)) "
         r"(?:running )?(?:(?:so|really|very|too) )?(?:slow(?:ly)?|sluggish|laggy|like (?:crap|molasses))\b")
_RESOURCE_QUESTION = (
    r"(?:(?:can|could) you (?:tell|show) me |show me )?"
    r"(?:what|who|(?:what|which) (?:apps?|process(?:es)?|programs?))"
    r"(?:(?:'s| is| are) (?:using|taking|eating|consuming|hogging|draining)| (?:uses?|consumes?|drains?))"
    r"\b.*\b(?:memory|ram|cpu|battery)\b")
_TOPICS = (
    ('memory', r'\b(?:memory|ram)\b'),
    ('health', rf'\b(?:hot|heating up|overheat(?:s|ing|ed)?|thermal|temperatures?|cpu|running slowly)\b|{_SLOW}'),
    ('audio', rf'{_HEADPHONES}|{_MIC}|{_SPEAKERS}|\b(?:sound|audio|volume|hear|playback)\b'),
    ('bluetooth', r'\bbluetooth\b'),
    ('network', r'\b(?:network|internet|wi[- ‑]?fi|ethernet|offline|online|vpn|dns)\b'),
    ('printing', r'\b(?:print|printers?|printing|cups)\b'),
    ('accounts', r'\baccounts?\b'),
    ('power', r'\b(?:battery|brightness|power|sleep(?:s|ing)?|asleep|awake|drain(?:s|ed|ing)?|charg(?:e|es|ed|er|ing))\b'),
    ('displays', r'\b(?:displays?|monitors?|screens?)\b'),
    ('graphics', r'\b(?:gpu|graphics)\b'),
    ('storage', r'\b(?:storage|disk|space)\b'),
    ('packages', r'\b(?:packages?|updates?)\b'),
    ('session', r'\b(?:desktop|session|shell|login|lumenstep)\b'),
)
_ERRORS = (OSError, RuntimeError, ValueError)


def topic_for(text):
    return next((topic for topic, pattern in _TOPICS if re.search(pattern, text)), None)


def matches(text):
    """Leave commands and ordinary action requests to the command and plan parsers."""
    text = ' '.join(text.casefold().replace('’', "'").split())
    if text.startswith('/') or not topic_for(text):
        return False
    return bool(
        re.match(_RESOURCE_QUESTION, text)
        or re.match(r"where (?:did|has) (?:all )?(?:my |the )?(?:ram|memory) (?:go|gone)\b", text)
        or re.match(r"(?:my |the )?battery(?:'s| is) draining\b", text)
        or re.match(_SLOW, text)
        or re.match(r"(?:why|what's wrong|what is wrong|how (?:do|can) i fix|diagnose|troubleshoot)\b", text)
        or re.search(r"\b(?:is (?:running )?(?:too )?hot|is overheating|keeps overheating)\b", text)
        or re.match(r"(?:no (?:audio|sound|internet)|i can'?t hear)\b", text)
        or re.search(r"\b(?:isn't|aren't|doesn't|won't|can't|stopped) "
                     r"(?:work|working|connect|connecting|connected|playing|pair|pairing|sleep|sleeping|"
                     r"charge|charging|stay awake)\b", text)
        or re.search(r"\b(?:not (?:working|connecting|connected|playing|pairing|sleeping|charging)|don't work|"
                     r"(?:is|are) (?:silent|offline|muted|disconnected))\b", text))


def _report(lines, step=None, target=None, *, before=None, fix=None):
    # A route switch can change the default for a subsequent volume command.
    # Diagnose again after each reviewed change, never chain speculative fixes.
    if step:
        return dict(lines=lines, steps=[step], target=target, before=before, fix=fix)
    return dict(lines=lines, steps=[])


def network(data, *, include_vpn):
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
    if include_vpn:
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


def connect_device(lines, device):
    name, target = device['name'], device['target']
    return _report(lines, ['bluetooth', 'connect', target], target,
                   before=f'{name} · Disconnected', fix=f'Connect {name}')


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
                return connect_device(lines, device)
            else:
                lines.append(f'{name} · Connection unavailable. Check System Settings → Bluetooth.')
    return _report(lines)


def device_level(device):
    state = 'muted' if device.get('mute') else 'unmuted'
    return f"{device['label']} · {state} · {device['volume']}%"


def default_device(rows):
    selected = [d for d in rows if d.get('selected')]
    if len(selected) == 1 and selected[0].get('available'):
        return selected[0]


def audio(text, data, fetch, *, doctor=False):
    mic = bool(re.search(_MIC, text))
    field, kind = ('inputs', 'input') if mic else ('outputs', 'output')
    rows = data.get(field, [])
    current = default_device(rows)
    if data.get(field + '_error'):
        lines = [f'Audio {kind} status is unreliable. Check Sound & Media and try again.']
        if doctor and not rows:
            return _bluetooth(fetch, lines, _HEADPHONES)
        return _report(lines)
    lines = [f'Default {kind} · {device_level(current)}' if current else
             f'No available default {kind} reported. Check Sound & Media.']
    if mic:
        lines.append('Check input volume and use Test microphone in Sound & Media.')
        return _report(lines)

    pattern = next((p for p in (_HEADPHONES, _SPEAKERS) if re.search(p, text)), None)
    if doctor:
        # A headset that has a usable sink can be offered as an alternative.
        # Bluetooth connectivity alone doesn't prove a playback route exists.
        if not any(d.get('available') for d in rows):
            return _bluetooth(fetch, lines, _HEADPHONES)
        if (current and re.search(_SPEAKERS, current['label'].casefold())
                and any(d.get('available') and re.search(_HEADPHONES, d['label'].casefold()) for d in rows)):
            pattern = _HEADPHONES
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
            lines.append(f'Available output · {device_level(output)}')
            lines.append('Review switching the default output, then check playback in the app.')
            return _report(lines, ['audio', 'use', output['target']], output['target'],
                           before=device_level(current), fix=f"Switch output to {output['label']}")

    if not current:
        return _report(lines)
    if current['mute']:
        lines.append('Muted output blocks playback. Review unmuting the default output.')
        return _report(lines, ['audio', 'unmute'], current['target'],
                       before=device_level(current), fix=f"Unmute {current['label']}")
    if current['volume'] == 0:
        lines.append('Volume is zero. Review raising it to 30%.')
        return _report(lines, ['audio', 'volume', '30'], current['target'],
                       before=device_level(current), fix=f"Raise {current['label']} to 30%")
    lines.append('Use Test speakers in Sound & Media. If you hear it, check the app’s output and volume.')
    return _report(lines)


# These questions want less sleep, so turning off Keep Awake would not help.
_TOO_SLEEPY = (r"\b(?:won't|doesn't|didn't|isn't|can't|not)\b.*\b(?:stay|staying|remain|keep) awake\b|"
               r"^why (?:did|does|is)\b(?!.*\b(?:not|never)\b).*\b(?:sleep(?:ing)?|asleep)\b|"
               r"\b(?:goes|going|went|falls|falling|fell|keeps) (?:to sleep|asleep|sleeping)\b")


def balance(lines):
    return _report(lines, ['power', 'profile', 'balanced'], 'power',
                   before='Performance power mode', fix='Switch power mode to Balanced')


def power(text, data):
    if not data.get('available'):
        return _report(data['lines'])
    if re.search(r'\b(?:sleep(?:s|ing)?|asleep|awake)\b', text):
        return _sleep(text, data)

    lines = [data['lines'][0]]
    if not data.get('hasBattery'):
        return _report([*data['lines'], 'No battery reported. Check System Settings → Power.'])
    if services.charge_limited(data):
        lines.append(f"Limited to {data['chargeLimit']}%. Charging stops there to protect the battery.")
        lines.append('Change the charge limit in System Settings → Power.')
        return _report(lines)
    if re.search(r'\bcharg', text) and data.get('chargeLimit') and data['chargeLimit'] < 100:
        lines.append(f"Charging is limited to {data['chargeLimit']}%.")
    if data.get('discharging'):
        if data.get('brightness') is not None:
            lines.append(f"Display brightness · {data['brightness']}%. A dimmer display uses less power.")
        if data.get('effectiveKeepAwake'):
            lines.append('Keep Awake is preventing automatic suspend. Check /power for details.')
        if not services.power_watts(data):
            lines.append('The battery is discharging. No power draw was reported.')
        lines.append('One reading cannot identify a particular app. Compare /health readings under similar loads.')
    if services.draining(data) and not re.search(r'\bbrightness\b', text):
        lines.append('Performance mode can increase power use.')
        if data.get('profileEditable') and 'balanced' in (data.get('profiles') or ()):
            lines.append('Review switching to Balanced.')
            return balance(lines)
        lines.append('Change the power mode in System Settings → Power.')
    elif data.get('discharging'):
        if data.get('saverActive'):
            lines.append('Battery Saver is on. Check busy apps in Activity Monitor.')
        else:
            lines.append('Check busy apps in Activity Monitor or review Battery Saver in /power.')
    elif re.search(r'\bdrain', text):
        lines.append('No discharge reported now. Check /power again while running on battery.')
    elif data.get('acOnline') is False or not data.get('charging'):
        lines.append('Check the power cable and charger, then the charge limit in System Settings → Power.')
    return _report(lines)


def _sleep(text, data):
    rule = services.power_rule(data)
    lines = [rule] if rule else []
    if re.search(_TOO_SLEEPY, text):
        lines.append('Keep Awake · ' + (services.power_awake(data) or 'Unavailable'))
        lines.append('Use /power awake 1h, or change the idle times in System Settings → Power.')
        return _report(lines)
    manual = services.AWAKE_MODES.get(data.get('stayAwakeMode'))
    reasons = data.get('autoAwakeReasons') or []
    if manual:
        lines.append(f'{manual} is preventing automatic suspend · {services.power_awake(data)}')
    if reasons:
        lines.append('Automatically kept awake by ' + ', '.join(reasons) + '.')
        lines.append('Automatic suspend resumes when this ends. Review automatic Keep Awake in System Settings → Power.')
    if manual:
        lines.append(f'Review turning off {manual}.')
        return _report(lines, ['power', 'awake', 'off'], 'power', before=manual, fix=f'Turn off {manual}')
    if data.get('effectiveKeepAwake') and not reasons:
        lines.append('Automatic Keep Awake is preventing suspend. Review it in System Settings → Power.')
    elif not reasons:
        if data.get('sleepDelaySeconds') == 0:
            lines.append('Automatic suspend is off for this power source.')
        elif 'stayAwakeMode' in data and data['stayAwakeMode'] == 'off':
            lines.append('Keep Awake is off. Another app or a connected device may be blocking suspend.')
        lines.append('Check suspend and lid settings in System Settings → Power.')
    return _report(lines)


def personal_login(fetch):
    state = fetch(['status'])
    if (state.get('sharing') is not False or type(state.get('personal_login')) is not bool
            or any(state.get(k) for k in ('locked', 'redacted', 'offline', 'unavailable', 'error'))):
        raise ValueError('Private desktop unavailable.')
    return state['personal_login']


def memory(personal):
    """Return aggregates separately so CLI reports and chat never contain process names."""
    import console_monitor as monitor
    from console_dashboard import Samples

    readings = Samples()
    if personal:
        readings.system(None)
        try:
            rows, _, note = monitor.process_rows({})
        except _ERRORS:
            rows, note = [], 'Process list unavailable'
    else:
        readings.preview()
        rows, note = monitor.sample_processes(), ''
    used = readings.series['Memory'][-1]
    ranked = sorted(rows, key=lambda p: (-p.memory, p.identity))[:5]
    lines = ['Memory use unavailable' if used is None else f'{used}% of system memory in use']
    if not personal:
        lines[0] = 'Sample · ' + lines[0]
    if ranked:
        lines.append(f'Largest process · {monitor.size(ranked[0].memory)} resident · {len(rows)} processes visible')
    if note or not rows:
        lines.append(note or 'No processes visible')
    lines.append('Use /status → Processes and press s to sort by memory.')
    return dict(lines=lines, steps=[]), ranked


def diagnose(text, fetch):
    """Read only relevant catalogs, keeping raw snapshots out of the report."""
    text = text.strip().casefold().replace('’', "'")
    topic = topic_for(text)
    if not topic:
        return _report(['Try asking about headphones, Bluetooth, Wi-Fi or a topic from /help doctor.'])
    try:
        if topic == 'memory':
            personal = personal_login(fetch)
            report, _ = memory(personal)
            if personal_login(fetch) != personal:
                raise ValueError('Session changed.')
            return report
        if topic == 'health':
            import console_health
            return console_health.diagnose(fetch)
        if topic == 'audio':
            return audio(text, fetch(['audio']), fetch)
        if topic == 'bluetooth':
            return _bluetooth(fetch, [])
        if topic == 'network':
            return network(fetch(['network']), include_vpn=bool(re.search(r'\bvpn\b', text)))
        if topic == 'power':
            return power(text, fetch(['power']))
        return _report(fetch(['doctor', topic])['lines'])
    except _ERRORS:
        if topic == 'memory':
            return _report(['Memory status needs an unlocked desktop with screen sharing off.'])
        return _report([f'{topic.capitalize()} status unavailable. Check /doctor {topic} in an unlocked session.'])


def verify(report, fetch):
    """Check the original target once and compare with the diagnosed state."""
    def comparison(after, *hints, watch=None):
        lines = []
        if watch:
            lines.append(f'Change not confirmed yet. Follow /watch {watch} before trying again.')
        if before := report.get('before'):
            lines.extend([f'Before · {before}', f'After  · {after}' + ('' if watch else ' · Verified')])
        else:
            lines.append(('Observed' if watch else 'Verified') + ' · ' + after)
        return dict(verified=not watch, lines=[*lines, *hints])

    target = report.get('target')
    steps = report.get('steps', [])
    if not target or len(steps) != 1:
        return dict(verified=False, lines=['No matching diagnostic step to verify.'])
    step = steps[0]
    try:
        if step == ['bluetooth', 'connect', target]:
            data = fetch(['bluetooth'])
            rows = [d for d in data.get('devices', ()) if d.get('target') == target]
            if (data.get('present') and data.get('powered') and len(rows) == 1
                    and rows[0].get('connected') and not rows[0].get('busy')):
                hint = ('Check the device in /bluetooth.' if report.get('topic') == 'bluetooth'
                        else 'Check /audio for the new output.')
                return comparison(f"{rows[0]['name']} · Connected", hint)
            observed = 'Connection pending' if rows and rows[0].get('busy') else 'Connection not reported'
            watch = 'bluetooth'
        elif step in (['audio', 'use', target], ['audio', 'unmute'], ['audio', 'volume', '30']):
            data = fetch(['audio'])
            row = default_device(data.get('outputs', ()))
            if row and row.get('target') == target and not data.get('outputs_error'):
                if (step[1] == 'use' or (step[1] == 'unmute' and row.get('mute') is False)
                        or (step[1] == 'volume' and row.get('volume') == 30)):
                    hint = ('Check mute and volume in /audio.' if row['mute'] or row['volume'] == 0
                            else 'Check playback with Test speakers in Sound & Media.')
                    return comparison(device_level(row), hint)
            observed = device_level(row) if row and not data.get('outputs_error') else 'Default output unavailable'
            watch = 'audio'
        elif target == 'power' and step in (['power', 'awake', 'off'], ['power', 'profile', 'balanced']):
            data = fetch(['power'])
            if step[1] == 'profile' and data.get('profile') == 'balanced':
                hint = ('Compare CPU use and temperature in /health under the same load.'
                        if report.get('topic') == 'performance' else 'Check /power for the new power draw.')
                return comparison('Balanced power mode', hint)
            if step[1] == 'awake' and data.get('stayAwakeMode') == 'off':
                lines = []
                if data.get('effectiveKeepAwake') or data.get('autoAwakeReasons'):
                    lines.append('Still kept awake · ' + services.power_awake(data))
                return comparison('Keep Awake is off', *lines)
            observed = services.power_profile(data) if step[1] == 'profile' else services.power_awake(data)
            watch = 'power'
        else:
            return dict(verified=False, lines=['No matching diagnostic step to verify.'])
    except _ERRORS:
        return dict(verified=False, lines=['Could not verify the change. Check the device in System Settings.'])
    return comparison(observed or 'Status unavailable', watch=watch)
