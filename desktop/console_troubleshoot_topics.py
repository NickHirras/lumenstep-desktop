# SPDX-License-Identifier: GPL-2.0-or-later
"""Read-only evidence and next steps for the guided doctor.

Only facts go into chat. Build them from counts, measurements and known labels,
never from a service's display lines, device names or error text.
"""
from ipaddress import ip_address
import os
from pathlib import Path
import stat
import time

import console_diagnose as diagnose
import console_local
import console_monitor as monitor
import console_services as services
import console_storage


def _reading(lines, facts, details, draft):
    return dict(lines=lines, steps=[], draft=draft), facts, details


def _dns():
    # resolv.conf often links to a local stub. Count entries, never issue a
    # query or reveal resolver addresses, search domains or VPN configuration.
    try:
        data, _ = console_local._read(Path('/etc/resolv.conf').resolve(strict=True), 65536)
    except (OSError, RuntimeError, ValueError):
        return None
    count = 0
    for line in data.splitlines():
        parts = line.split()
        if len(parts) >= 2 and parts[0] == b'nameserver':
            try:
                ip_address(parts[1].decode('ascii'))
            except ValueError:
                continue
            count += 1
    return count


def network(fetch, personal):
    data = fetch(['network'])
    report = diagnose.network(data, include_vpn=True)
    profiles = data.get('vpn_profiles', [])
    changing = sum(bool(row.get('busy')) for row in profiles)
    radio = {True: 'On', False: 'Off'}.get(data.get('wireless'), 'Unknown')
    state = {'Full': 'Internet access', 'Portal': 'Sign-in required',
             'Limited': 'Limited connectivity', 'None': 'No internet access'}
    link = {'wifi': 'Wi-Fi', 'ethernet': 'Ethernet'}.get(data.get('deviceType'), 'Other')
    if not (data.get('connection') or data.get('device')):
        link = 'None reported'
    internet = state.get(data.get('internet'), 'Unknown') if data.get('manager') else 'Unknown'
    resolvers = _dns() if personal else None
    dns = 'DNS configuration unavailable'
    if resolvers is not None:
        dns = f'DNS · {resolvers} resolver ' + ('entry' if resolvers == 1 else 'entries') + ' in resolv.conf'
    active = sum(row.get('active') is True for row in profiles)
    facts = [f'Link · {link}   Wi-Fi · {radio}', f'Internet · {internet}', dns,
             f'Saved VPNs · {active} of {len(profiles)} active · {changing} changing']
    details = [*facts, 'IP address · ' + ('Reported' if data.get('ip') else 'Not reported'),
               'Gateway · ' + ('Reported' if data.get('gateway') else 'Not reported'),
               'Internet status comes from NetworkManager. A local address alone cannot establish access.',
               'A DNS entry may point to a local service. No lookup was sent.']
    report['lines'].append(dns + '.')
    if resolvers == 0:
        report['lines'].append('If sites fail by name, review DNS settings for the connection and any active VPN.')
    if changing:
        report['lines'].append('A VPN connection is changing. Wait for it to settle, then refresh.')
    if personal and data.get('manager') and data.get('wifi_editable') is True and data.get('wireless') is False:
        report['draft'] = '/network wifi on'
        report['lines'].append('Turning on Wi-Fi can reconnect saved networks. Check /watch network afterward.')
    else:
        report['draft'] = '/network' if changing or active else '/network open'
    return report, facts, details


def bluetooth(fetch, personal):
    data = fetch(['bluetooth'])
    rows = data.get('devices', [])
    changing = sum(bool(d.get('busy')) for d in rows)
    connected = sum(d.get('connected') is True and not d.get('busy') for d in rows)
    state = 'On' if data.get('powered') else 'Off'
    if not data.get('present'):
        state = 'No adapter reported'
    facts = [f'Bluetooth · {state}', f'My Devices · {len(rows)} listed · {connected} connected · {changing} changing']
    details = facts.copy()
    for row in rows:
        status = 'Changing' if row.get('busy') else 'Connected' if row.get('connected') else 'Disconnected'
        battery = row.get('battery')
        level = f' · {battery}%' if type(battery) is int and 0 <= battery <= 100 else ''
        details.append(f"{row['name']} · {status}{level}")
    lines = facts.copy()
    draft = '/bluetooth open'
    if not data.get('present'):
        lines.append('Check the adapter or hardware radio switch, then refresh.')
    elif not data.get('powered'):
        lines.append('Turn on Bluetooth in System Settings and refresh.')
    elif changing:
        lines.append('Wait for the connection to settle, then refresh.')
        draft = '/watch bluetooth'
    elif not rows:
        lines.append('Put the device in pairing mode, then choose Search for Devices in Bluetooth settings.')
    else:
        candidates = [row for row in rows if row.get('action') == 'connect' and row.get('connected') is False
                      and row.get('target') and row['target'].startswith('@bt-')]
        if personal and len(candidates) == 1:
            device = candidates[0]
            lines.append(f"{device['name']} is paired but disconnected. Check that it is nearby and awake.")
            return diagnose.connect_device(lines, device), facts, details
        if candidates:
            lines.append('Choose a paired device in /bluetooth to review a connection.')
            draft = '/bluetooth'
        else:
            lines.append('Check the device in Bluetooth settings. For missing sound, try /doctor audio.')
    return _reading(lines, facts, details, draft)


def _folder(path, minimum):
    """Bound the work on large folders. Count only direct, regular files."""
    count = size = 0
    partial = False
    deadline = time.monotonic() + .08
    with console_storage.file_parent(path) as (parent, _):
        fd = os.open(path.name, os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=parent)
        try:
            with os.scandir(fd) as entries:
                for i, entry in enumerate(entries):
                    if i >= 4096 or time.monotonic() >= deadline:
                        partial = True
                        break
                    try:
                        info = entry.stat(follow_symlinks=False)
                    except OSError:
                        partial = True
                        continue
                    if stat.S_ISREG(info.st_mode) and info.st_size >= minimum:
                        count += 1
                        size += info.st_size
        finally:
            os.close(fd)
    return count, size, partial


def storage(fetch, personal):
    if personal:
        data = fetch(['doctor', 'storage'])['checks']['storage']
        if data.get('unavailable'):
            raise ValueError('Home storage unavailable.')
        total, free = data['total_bytes'], data['free_bytes']
    else:
        from console_dashboard import Samples
        sample = Samples()
        sample.preview()
        total, _, free = sample.disk
    facts = [f'Home · {monitor.size(free)} free of {monitor.size(total)}']
    lines = facts.copy()
    if free < 2**30:
        lines.append('! Less than 1 GiB free. Make room before installing updates.')
    details = [*facts, 'Free space is what this account can use on the home filesystem.']
    draft = '/files'
    if personal:
        home = Path.home()
        trash = Path(os.getenv('XDG_DATA_HOME') or home/'.local/share')/'Trash/files'
        for label, path, minimum in (('Downloads ≥ 100 MiB', home/'Downloads', 100 * 2**20), ('Trash', trash, 0)):
            try:
                count, size, partial = _folder(path, minimum)
            except (OSError, ValueError):
                lines.append(f'{label} · Folder unavailable')
                continue
            if count and minimum:
                draft = '/files ~/Downloads'
            files = '1 file' if count == 1 else f'{count} files'
            lines.append(f'{label} · {files} · {monitor.size(size)}' + (' · Partial' if partial else ''))
        details.extend(lines[1:])
        details.append('Only top-level regular files count. Links and subfolders are skipped. '
                       'File sizes can differ from the space recovered.')
    else:
        details.append('Sample from /status. No folders were scanned.')
        draft = '/status'
    lines.append('Review large downloads and check Trash in Files. Refresh here after making room.')
    return _reading(lines, facts, details, draft)


def performance(fetch, personal):
    data = fetch(['health'])['snapshot']
    if type(data.get('sample')) is not bool or data['sample'] == personal:
        raise ValueError('Session changed.')
    facts = []
    for key, label, unit in (('cpu', 'CPU use', '%'), ('memory', 'Memory use', '%'),
                             ('busy', 'Busiest process', '% of one core'), ('heat', 'CPU temperature', ' °C'),
                             ('jobs', 'Live activities', '')):
        value = data.get(key)
        facts.append(f'{label} · ' + (f'{value}{unit}' if type(value) in (float, int) else 'Unavailable'))
    if data.get('profile') in services.POWER_PROFILES:
        facts.append('Power mode · ' + data['profile'].capitalize())
    details = [*facts, 'Process CPU use can exceed 100% when several cores are busy.',
               'Compare an idle reading with one taken during the slowdown in /health.']
    lines = facts.copy()
    if (data.get('memory') or 0) >= 90:
        lines.append('! Memory use is high. In /status → Processes, press s to sort by memory.')
    if (data.get('cpu') or 0) >= 70 or (data.get('busy') or 0) >= 90:
        lines.append('Check /status → Processes and compare after busy tasks finish.')
    else:
        lines.append('A short sample can miss a slowdown. Refresh during the problem.')
    if personal and data.get('profile') == 'performance':
        power = fetch(['power'])
        if (power.get('profile') == 'performance' and power.get('profileEditable') is True
                and power.get('present') is True
                and 'balanced' in (power.get('profiles') or ())):
            lines.append('Performance mode can increase heat and power use. Balanced may reduce peak speed.')
            return diagnose.balance(lines), facts, details
    return _reading(lines, facts, details, '/status')


def displays(fetch, personal):
    outputs = fetch(['displays'])['outputs']
    enabled = [row for row in outputs if row.get('enabled')]
    facts = [f'Displays · {len(outputs)} detected · {len(enabled)} enabled']
    details = facts.copy()
    lines = facts.copy()
    for row in outputs:
        name = row['name']
        if not row.get('enabled'):
            lines.append(f'! {name} · Off')
            details.append(f'{name} · Off')
            continue
        mode = row.get('mode')
        if not mode:
            mode = (f"{row['width']} × {row['height']} logical" if 'width' in row and 'height' in row
                    else 'Mode unavailable')
        if 'Hz' not in mode:
            mode += ' · Refresh rate unavailable'
        scale = f"{row['scale']:g}×" if row.get('scale') else 'Scale unavailable'
        lines.append(f'{name} · {mode} · {scale}')
        details.append(lines[-1] + f" · Position ({row.get('x', '—')}, {row.get('y', '—')})")
    if not outputs:
        lines.append('Check the cable and monitor input, then reconnect the display and refresh.')
    elif len(enabled) < len(outputs):
        lines.append('Review disabled displays in System Settings → Displays.')
    else:
        lines.append('Check scale and refresh rate in Displays. For a missing screen, check its cable and input.')
    details.append('Logical dimensions describe desktop space. Only a physical mode can report the refresh rate.')
    return _reading(lines, facts, details, '/displays open')


def updates(fetch, personal):
    if not personal:
        facts = ['Checking installed packages requires a personal login.']
        return _reading([*facts, 'Explore Store → Updates to review software changes.'], facts,
                        ['No package database was read in Preview.'], '/open Store')
    data = fetch(['doctor', 'updates'])['checks']['updates']
    installed, incomplete, count = data['installed'], data['incomplete'], data['cached_upgrades']
    facts = ['LumenStep package status unavailable' if installed is None else
             f'LumenStep packages · {installed} installed · {incomplete} incomplete',
             'Cached update count unavailable' if count is None else f'Cached APT updates · {count}']
    details = [*facts, 'Installation status covers LumenStep packages in the Debian package database.',
               'APT counts possible updates across all packages using local indexes. No repositories were contacted.']
    lines = facts.copy()
    if incomplete:
        lines.append('! Check incomplete installations with /packages before updating.')
    elif count is None:
        lines.append('Check repositories in Store and review the local package indexes.')
    else:
        lines.append('Review proposed versions in Store → Updates. Local indexes may be out of date.')
    return _reading(lines, facts, details, '/packages' if incomplete else '/open Store')
