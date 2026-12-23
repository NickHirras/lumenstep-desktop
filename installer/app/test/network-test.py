#!/usr/bin/python3 -B
# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise the installer's network helper against a stand-in nmcli.

No network is touched: nmcli and sudo are scripts in a temporary folder that
answer from a state file and record how they were called. Run by
installer/app/unit-test with the helper and the shell's desktop folder as
arguments.
"""
import json
import os
import subprocess
import sys
import tempfile
from pathlib import Path

HELPER, DESKTOP = sys.argv[1:3]

NMCLI = r'''#!/usr/bin/python3 -IB
import json, os, sys, uuid
state_path = os.environ['FAKE_NM'] + '/state.json'
state = json.load(open(state_path))
args = sys.argv[1:]
with open(os.environ['FAKE_NM'] + '/calls', 'a') as log:
    log.write(json.dumps(args) + '\n')
if state.get('broken'):
    sys.exit('Error: NetworkManager is not running.')
def save():
    json.dump(state, open(state_path, 'w'))
joined = ' '.join(args)
if joined.endswith('DEVICE,TYPE,STATE,CONNECTION device'):
    print('\n'.join(state['devices']))
elif 'IP4.ADDRESS' in args:
    print('192.168.1.20/24')
elif joined.endswith('CONNECTIVITY,WIFI-HW,WIFI general'):
    print(state['general'])
elif 'permissions' in args:
    print('org.freedesktop.NetworkManager.enable-disable-wifi:yes')
elif 'list' in args:
    print('\n'.join(state['nearby']))
elif args[-2:] == ['connection', 'show']:
    for name, value in state['saved'].items():
        print(f'{value}:802-11-wireless:{name}')
elif 'connect' in args:
    name = args[args.index('connect') + 1]
    typed = sys.stdin.read().rstrip('\n')
    known = state['passwords']
    if name not in known:
        sys.exit(f"Error: No network with SSID '{name}' found.")
    state['saved'][name] = str(uuid.uuid4())
    save()
    if known[name] != typed:
        print('Error: Connection activation failed: (7) Secrets were required, but not provided.', file=sys.stderr)
        sys.exit(4)
elif 'delete' in args:
    state['saved'] = {name: value for name, value in state['saved'].items() if value != args[-1]}
    save()
'''

SUDO = '''#!/bin/sh
echo "$*" >>"$FAKE_NM/sudo"
[ "$1" = -n ] && shift
exec "$@"
'''

STATE = dict(
    broken=False,
    devices=['enp3s0:ethernet:unavailable:', 'wlan0:wifi:disconnected:', 'lo:loopback:connected (externally):lo'],
    general='none:enabled:enabled',
    nearby=[
        r' :AA\:BB\:CC\:00\:00\:01:86:WPA2:Harbor House',
        r' :AA\:BB\:CC\:00\:00\:02:40:WPA2:Harbor House',
        r' :AA\:BB\:CC\:00\:00\:03:61::Tidewater Café Guest',
        r' :AA\:BB\:CC\:00\:00\:04:58:WPA2 802.1X:Fieldwork-Staff',
        r' :AA\:BB\:CC\:00\:00\:05:22:WPA1 WPA2:Lighthouse\: 5G',
        r' :AA\:BB\:CC\:00\:00\:06:90:WPA2:',
    ],
    saved={},
    passwords={'Harbor House': 'correct horse', 'Tidewater Café Guest': ''},
)

failures = []


def check(condition, message):
    if not condition:
        failures.append(message)
        print(f'FAILED: {message}', file=sys.stderr)


class Stand:
    def __init__(self, folder, **changes):
        self.folder = Path(folder)
        for name, text in (('nmcli', NMCLI), ('sudo', SUDO)):
            (self.folder / name).write_text(text)
            (self.folder / name).chmod(0o755)
        (self.folder / 'state.json').write_text(json.dumps(dict(STATE, **changes)))

    def state(self):
        return json.loads((self.folder / 'state.json').read_text())

    def calls(self):
        path = self.folder / 'calls'
        return path.read_text() if path.exists() else ''

    def run(self, action, request=None):
        env = dict(os.environ, PATH=f'{self.folder}:{os.environ["PATH"]}', FAKE_NM=str(self.folder),
                   LUMEN_INSTALLER_DESKTOP=DESKTOP)
        result = subprocess.run([HELPER, action], input=None if request is None else json.dumps(request),
                                text=True, capture_output=True, timeout=60, env=env)
        reports = [json.loads(line) for line in result.stdout.splitlines() if line.strip()]
        return result, reports


def scenario(**changes):
    return Stand(tempfile.mkdtemp(prefix='li-network-'), **changes)


stand = scenario()
result, reports = stand.run('status')
check(result.returncode == 0 and reports == [dict(event='status', online=False, wifi=True, connection='', kind='')],
      f'status with Wi-Fi and no connection: {reports} {result.stderr}')

stand = scenario(devices=['enp3s0:ethernet:connected:Wired connection 1', 'lo:loopback:connected (externally):lo'],
                 general='full:missing:enabled')
result, reports = stand.run('status')
check(reports == [dict(event='status', online=True, wifi=False, connection='Wired connection 1', kind='ethernet')],
      f'status on a cable with no Wi-Fi: {reports}')

stand = scenario(broken=True)
result, reports = stand.run('status')
check(result.returncode == 0 and reports == [dict(event='status', online=False, wifi=False, connection='', kind='')],
      f'status without NetworkManager: {reports}')
result, reports = stand.run('scan')
check(result.returncode == 1 and reports == [dict(event='failed', code='unavailable')],
      f'scan without NetworkManager: {reports}')

stand = scenario()
result, reports = stand.run('scan')
networks = reports[0]['networks'] if reports else []
check([n['ssid'] for n in networks] == ['Harbor House', 'Tidewater Café Guest', 'Fieldwork-Staff', 'Lighthouse: 5G'],
      f'scan lists each name once, strongest first: {networks}')
check([n['mode'] for n in networks] == ['password', 'open', 'editor', 'password'], f'scan modes: {networks}')
check([n['bars'] for n in networks] == [4, 3, 3, 1], f'scan bars: {networks}')

# A wrong password: say so, and leave nothing behind.
secret = 'wrong battery staple'
result, reports = stand.run('join', dict(ssid='Harbor House', password=secret))
check(result.returncode == 1 and reports == [dict(event='failed', code='password')], f'wrong password: {reports}')
check(stand.state()['saved'] == {}, f'a refused network was kept: {stand.state()["saved"]}')
check(secret not in stand.calls() and secret not in result.stdout and secret not in result.stderr
      and secret not in (stand.folder / 'sudo').read_text(), 'the password appeared in a command line or a report')
check('sudo' not in stand.calls() and 'nmcli' in (stand.folder / 'sudo').read_text(),
      'a network for every account must be saved as an administrator')

result, reports = stand.run('join', dict(ssid='Harbor House', password='correct horse'))
check(result.returncode == 0 and reports == [dict(event='joined')], f'right password: {reports} {result.stderr}')
check(list(stand.state()['saved']) == ['Harbor House'], 'the joined network was not kept')
check('private' not in stand.calls(), 'the network must be saved for every account, not one')

result, reports = stand.run('join', dict(ssid='Tidewater Café Guest'))
check(reports == [dict(event='joined')], f'open network: {reports} {result.stderr}')

result, reports = stand.run('join', dict(ssid='Nowhere', password='correct horse'))
check(result.returncode == 1 and reports == [dict(event='failed', code='failed')], f'unknown network: {reports}')

for request in (dict(), dict(ssid=''), dict(ssid='-w'), dict(ssid=7), dict(ssid='Harbor House', password='a\nb'),
                dict(ssid='Harbor House', password=''), dict(ssid='Harbor House', password=5)):
    stand = scenario()
    result, reports = stand.run('join', request)
    check(result.returncode == 1 and reports == [dict(event='failed', code='bad-request')],
          f'a bad request {request} was not refused: {reports}')
    check('connect' not in stand.calls(), f'a bad request {request} reached NetworkManager')

if failures:
    sys.exit(f'{len(failures)} installer network checks failed')
print('Installer network helper passed')
