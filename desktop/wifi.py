# SPDX-License-Identifier: GPL-2.0-or-later
"""Wi-Fi through NetworkManager's command, for the panel, System Settings and the setup flows."""
import os
import re
import subprocess


def nm(*args, password=None):
    # Never include a passphrase in argv, environment, diagnostics or logs.
    if password is not None and any(c in password for c in '\r\n\0'):
        raise ValueError('Invalid password')
    result = subprocess.run(['nmcli', '-c', 'no', '-t', '-w', '25', *args],
                            input='' if password is None else password + '\n',
                            text=True, capture_output=True, timeout=32, check=True,
                            env=dict(os.environ, LC_ALL='C.UTF-8'))
    return result.stdout


def fields(line):
    # nmcli terse mode escapes literal colons and backslashes.
    parts = ['']
    for token in re.findall(r'\\.|[^\\]', line):
        if token == ':':
            parts.append('')
        else:
            parts[-1] += token[-1]
    return parts


def read_status(data, command):
    """Read effective availability separately from the existence of nmcli."""
    def query(*args):
        return command('nmcli', '-c', 'no', '-t', *args)

    try:
        rows = query('-f', 'DEVICE,TYPE,STATE,CONNECTION', 'device')
        data['manager'] = True
        wireless = False
        for line in rows.splitlines():
            values = fields(line)
            if len(values) != 4:
                continue
            dev, kind, state, name = values
            if kind == 'wifi':
                wireless = True
            if kind == 'loopback' or not state.startswith('connected'):
                continue
            # A local connection can have an address without a default route.
            if not data['device'] or data['device'] == dev:
                data.update(device=dev, connection=name, deviceType=kind)
        if data['device'] and not data['ip']:
            address = query('-g', 'IP4.ADDRESS', 'device', 'show', data['device'])
            data['ip'] = address.split('/')[0]
        connectivity, hardware, radio = fields(query('-f', 'CONNECTIVITY,WIFI-HW,WIFI', 'general'))
        data['internet'] = connectivity.capitalize()
        if wireless and radio in ('enabled', 'disabled'):
            data.update(wireless=radio == 'enabled', wifiHardware=hardware == 'enabled')
            permissions = query('-f', 'PERMISSION,VALUE', 'general', 'permissions')
            data['wifiAllowed'] = ('org.freedesktop.NetworkManager.enable-disable-wifi:yes'
                                   in permissions.splitlines())
    except (OSError, subprocess.SubprocessError, ValueError):
        pass


def can_scan(data):
    return bool(data.get('manager') and data.get('wireless') and data.get('wifiHardware'))


def join_mode(security, active):
    if active:
        return 'connected'
    if security in ('', '--'):
        return 'open'
    if any(tag in security for tag in ('802.1X', 'WEP', 'OWE', 'Suite-B')):
        return 'editor'
    return 'password' if 'WPA' in security else 'editor'


def nearby():
    rows = nm('-f', 'IN-USE,BSSID,SIGNAL,SECURITY,SSID', 'device', 'wifi', 'list', '--rescan', 'yes')
    aps = {}
    for line in rows.splitlines():
        values = fields(line)
        if len(values) != 5:
            continue
        mark, address, strength, security, name = values
        if not name or not strength.isdigit() or not re.fullmatch(r'(?:[\da-fA-F]{2}:){5}[\da-fA-F]{2}', address):
            continue
        key = name, security
        candidate = (mark == '*', int(strength), address)
        if key not in aps or candidate > aps[key]:
            aps[key] = candidate
    return sorted(aps.items(), key=lambda row: row[1], reverse=True)


def nearby_entries(rescan=True):
    """Every network in reach for System Settings: the one in use, those saved, then the strongest."""
    return quick_wifi_networks(rescan=rescan, limit=None)


def network_row(entry):
    """What System Settings shows for one of nearby_entries(). It is named by its profile or its address."""
    return dict(id=entry['uuid'] or entry['bssid'], name=entry['ssid'], bars=entry['bars'],
                state='connected' if entry['connected'] else 'saved' if entry['saved'] else entry['joinMode'])


def saved():
    output = nm('-f', 'UUID,TYPE,NAME', 'connection', 'show')
    profiles = []
    for line in output.splitlines():
        values = fields(line)
        if len(values) == 3 and values[1] in ('802-11-wireless', 'wifi'):
            profiles.append((values[2], values[0]))
    return profiles


def join(address, password):
    return nm('--ask', 'device', 'wifi', 'connect', address, 'private', 'yes', password=password)


def signal_bars(strength):
    """Map a 0..100 Wi-Fi signal percentage to 0..4 discrete bars."""
    try:
        value = int(strength)
    except (TypeError, ValueError):
        return 0
    if value <= 0:
        return 0
    if value <= 25:
        return 1
    if value <= 50:
        return 2
    if value <= 75:
        return 3
    return 4


def signal_icon_name(strength):
    names = ('none', 'weak', 'ok', 'good', 'excellent')
    return 'network-wireless-signal-' + names[signal_bars(strength)]


def vpn_profiles(query=None):
    """Return configured VPN and WireGuard profiles sorted active-first."""
    try:
        output = (query or nm)('-f', 'UUID,TYPE,NAME,STATE,DEVICE', 'connection', 'show')
    except (OSError, subprocess.SubprocessError, ValueError):
        return []
    profiles = []
    for line in output.splitlines():
        values = fields(line)
        if len(values) < 4:
            continue
        uuid, kind, name, state = values[:4]
        if kind not in ('vpn', 'wireguard') or not uuid or not name:
            continue
        state_lc = state.strip().lower()
        profiles.append(dict(
            uuid=uuid,
            name=name,
            type='WireGuard' if kind == 'wireguard' else 'VPN',
            active=state_lc == 'activated',
            activating=state_lc in ('activating', 'deactivating'),
        ))
    profiles.sort(key=lambda item: (not item['active'], item['name'].casefold()))
    return profiles


def toggle_vpn(uuid, active):
    """Bring a VPN/WireGuard profile up or down by validated UUID."""
    if not isinstance(uuid, str) or not re.fullmatch(r'[A-Za-z0-9._-]+', uuid):
        raise ValueError('Invalid VPN profile identifier')
    return nm('connection', 'up' if active else 'down', 'uuid', uuid)


def quick_wifi_networks(*, rescan=False, nearby_rows=None, saved_rows=None, limit=10):
    """Return a deduplicated, ranked list of Wi-Fi networks for the popovers and System Settings."""
    if nearby_rows is None:
        args = ('-f', 'IN-USE,BSSID,SIGNAL,SECURITY,SSID', 'device', 'wifi', 'list')
        if rescan:
            args = (*args, '--rescan', 'yes')
        else:
            args = (*args, '--rescan', 'no')
        nearby_rows = nm(*args)
    if saved_rows is None:
        saved_rows = nm('-f', 'UUID,TYPE,NAME', 'connection', 'show')

    saved_by_name = {}
    for line in saved_rows.splitlines():
        values = fields(line)
        if len(values) == 3 and values[1] in ('802-11-wireless', 'wifi') and values[2]:
            saved_by_name.setdefault(values[2], values[0])

    aps = {}
    for line in nearby_rows.splitlines():
        values = fields(line)
        if len(values) != 5:
            continue
        mark, address, strength, security, name = values
        if not name or not strength.isdigit() or not re.fullmatch(r'(?:[\da-fA-F]{2}:){5}[\da-fA-F]{2}', address):
            continue
        sec_clean = '' if security in ('', '--') else security
        key = (name, sec_clean)
        candidate = (mark == '*', int(strength), address)
        if key not in aps or candidate > aps[key]:
            aps[key] = candidate

    items = []
    for (name, sec_clean), (connected, strength, address) in aps.items():
        uuid = saved_by_name.get(name, '')
        items.append(dict(
            ssid=name,
            bssid=address,
            signal=strength,
            bars=signal_bars(strength),
            security=sec_clean or 'Open',
            secured=bool(sec_clean),
            connected=connected,
            saved=bool(uuid),
            uuid=uuid,
            joinMode=join_mode(sec_clean, connected),
        ))
    items.sort(key=lambda item: (not item['connected'], not item['saved'], -item['signal'], item['ssid'].casefold()))
    return items[:limit]


def connect_quick(entry, password=None):
    """Connect to a saved, open, or WPA-personal Wi-Fi entry without logging secrets."""
    if not isinstance(entry, dict):
        raise ValueError('Invalid Wi-Fi entry')
    uuid = entry.get('uuid') or ''
    mode = entry.get('joinMode') or join_mode(entry.get('security', ''), bool(entry.get('connected')))
    if uuid and password is None:
        if not re.fullmatch(r'[A-Za-z0-9._-]+', uuid):
            raise ValueError('Invalid saved network identifier')
        return nm('connection', 'up', 'uuid', uuid)
    bssid = entry.get('bssid') or ''
    if not re.fullmatch(r'(?:[\da-fA-F]{2}:){5}[\da-fA-F]{2}', bssid):
        raise ValueError('Invalid network address')
    if mode == 'open':
        return join(bssid, None)
    if mode == 'password':
        if not isinstance(password, str) or not password or any(c in password for c in '\r\n\0'):
            raise ValueError('Enter a valid Wi-Fi password')
        return join(bssid, password)
    raise ValueError('Use Network Settings for this security type')


def redact_error(error, secret=None):
    """Return a safe user-facing error string that never leaks passphrases or raw stderr."""
    if isinstance(error, ValueError):
        text = str(error) or 'Invalid network request.'
        if secret and secret in text:
            return 'Invalid credentials.'
        return text
    return "That didn't work. Check that Wi-Fi is on and the password is right, then try again."
