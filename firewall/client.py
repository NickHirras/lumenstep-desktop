# SPDX-License-Identifier: GPL-2.0-or-later
"""Local transport. Only writes go through the desktop's administrator prompt."""
import json
import os
import subprocess
import sys

ROOT = '/usr/lib/lumenstep'
SERVICE = ROOT + '/firewall/service.py'
UNAVAILABLE = 'Firewall settings are unavailable. Check that the firewall service is running.'


def request(message):
    op = message.get('op') if isinstance(message, dict) else None
    if op in ('app', 'apps'):
        import apps
        return apps.request(message)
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
