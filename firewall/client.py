# SPDX-License-Identifier: GPL-2.0-or-later
"""Local transport. Only writes go through the desktop's administrator prompt."""
import json
import os
import subprocess
import sys

ROOT = '/usr/lib/lumenstep'
SERVICE = ROOT + '/firewall/service.py'
UNAVAILABLE = 'Firewall settings are unavailable. Check that the firewall service is running.'


def app_request(message):
    """Keep the original Flatpak IDs. Other inventories have distinct namespaces."""
    import apps
    import native
    import snaps

    op = message['op']
    identifier = message.get('id', '')
    if not isinstance(identifier, str) or (op != 'apps' and not identifier):
        return {'error': 'Choose an installed app.'}
    kind, sep, key = identifier.partition(':')
    if not sep:
        kind, key = 'flatpak', identifier
    providers = {'flatpak': apps, 'snap': snaps, 'native': native}
    if op == 'run-offline':
        if kind != 'native' or not key:
            return {'error': 'Choose a native app from the app list.'}
        return native.request(dict(op=op, id=key))
    if op == 'app' and (not key or kind not in providers or type(message.get('allowed')) is not bool):
        return {'error': 'Choose an installed app and a network setting.'}

    rows, notes, error = [], [], ''
    # Change only the reviewed provider. Refresh the other inventories so Settings
    # can replace its entire list even if one source became unavailable.
    for source, provider in providers.items():
        changing = op == 'app' and source == kind
        query = dict(op='app', id=key, allowed=message['allowed']) if changing else {'op': 'apps'}
        try:
            result = provider.request(query)
        except (OSError, ValueError, subprocess.SubprocessError):
            result = {'error': f'Could not read {source} app settings. Refresh and try again.'}
        if changing:
            error = result.get('error', '')
        note = result.get('appsNote') or result.get('error')
        # Optional app formats need no setup prompt in a mixed inventory.
        if note and note != error and (source != 'flatpak' or result.get('error')):
            notes.append(note)
        for row in result.get('apps', []):
            raw = row['id']
            public = raw if source == 'flatpak' else source + ':' + raw
            rows.append(dict(row, id=public, identifier=raw, kind=source))
    rows.sort(key=lambda item: (item['name'].casefold(), item['id']))
    return dict(apps=rows, appsNote=' '.join(notes), error=error)


def request(message):
    op = message.get('op') if isinstance(message, dict) else None
    if op in ('app', 'apps', 'run-offline'):
        return app_request(message)
    if op not in ('status', 'connections', 'enable', 'disable', 'add', 'remove',
                  'profile', 'confirm', 'undo'):
        return {'error': 'Unknown firewall action.'}
    try:
        if op == 'connections':
            # ss only reports process information visible to the calling account.
            result = subprocess.run(['/usr/bin/ss', '-Hantup'], capture_output=True,
                                    timeout=5, text=True, errors='replace', check=True)
            return {'connections': [' '.join(line.split())[:400]
                                    for line in result.stdout.splitlines()[:100]]}
        command = [SERVICE, json.dumps(message, separators=(',', ':'), allow_nan=False)]
        if op != 'status' and os.geteuid() != 0:
            command = [ROOT + '/as-root'] + (['--terminal'] if sys.stdin.isatty() else []) + command
        result = subprocess.run(command, stdout=subprocess.PIPE, timeout=120, text=True)
        if result.returncode in (126, 127):
            return {'error': 'The firewall change was not authorized.'}
        state = json.loads(result.stdout)
        if isinstance(state, dict) and (not result.returncode or state.get('error')):
            return state
    except (ValueError, OSError, subprocess.SubprocessError):
        pass
    return {'error': UNAVAILABLE}


if __name__ == '__main__':
    sys.path.insert(0, ROOT + '/firewall')
    print(json.dumps(request(json.load(sys.stdin))))
