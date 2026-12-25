#!/usr/bin/python3 -B
# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise the setup flows' network helper against a stand-in nmcli.

No network is touched: nmcli and sudo are scripts in a temporary folder that
answer from a state file and record how they were called. Run by
desktop/setup-network-test with the helper and the shell's desktop folder as
arguments, once as an ordinary user and once, with "root" as a third
argument, as root in a container it may change as it likes: there the stand-in
takes the place of /usr/bin/nmcli, because root looks nowhere else.
"""
import json
import os
import shutil
import subprocess
import sys
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path

HELPER, DESKTOP = sys.argv[1:3]
ROOT = sys.argv[3:] == ['root']
if ROOT != (os.geteuid() == 0) or ROOT and not os.path.exists('/run/.containerenv'):
    sys.exit('Run desktop/setup-network-test. The root checks replace /usr/bin/nmcli, so they need a container.')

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
elif joined.endswith('TYPE,STATE device'):
    print('ethernet:unavailable\nwifi:' + state.get('stage', 'disconnected'))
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
    if state.get('refuse'):
        sys.exit('Error: Failed to add/activate new connection: Not authorized to control networking.')
    if name not in known:
        sys.exit(f"Error: No network with SSID '{name}' found.")
    state['saved'][name] = str(uuid.uuid4())
    save()
    if known[name] != typed and state.get('says') == 'secrets':
        print('Error: Connection activation failed: (7) Secrets were required, but not provided.', file=sys.stderr)
        sys.exit(4)
    if known[name] != typed or state.get('address') == 'none':
        # As Debian 13's NetworkManager does: it goes on trying, and nmcli stops waiting.
        state['stage'] = 'connecting (configuring)' if known[name] != typed else 'connecting (getting IP configuration)'
        save()
        print('Error: Timeout 25 sec expired.', file=sys.stderr)
        sys.exit(3)
elif 'delete' in args:
    state['saved'] = {name: value for name, value in state['saved'].items() if value != args[-1]}
    state['stage'] = 'disconnected'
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
        return self.read('calls')

    def read(self, name):
        path = self.folder / name
        return path.read_text() if path.exists() else ''

    def sudo(self):
        """What was asked of sudo. The stand-in writes each call after its own text."""
        return self.read('sudo').removeprefix(SUDO)

    def run(self, action, request=None, way='usb', **more):
        env = {**os.environ, 'PATH': f'{self.folder}:{os.environ["PATH"]}', 'FAKE_NM': str(self.folder),
               'LUMEN_SETUP_DESKTOP': DESKTOP, **more}
        command = [HELPER, 'join', '--as', way] if action == 'join' else [HELPER, action]
        result = subprocess.run(command, input=None if request is None else json.dumps(request),
                                text=True, capture_output=True, timeout=60, env=env)
        reports = [json.loads(line) for line in result.stdout.splitlines() if line.strip()]
        return result, reports


def scenario(**changes):
    return Stand(tempfile.mkdtemp(prefix='li-network-'), **changes)


def user_checks():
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
          and secret not in stand.sudo(), 'the password appeared in a command line or a report')
    check('sudo' not in stand.calls() and 'nmcli' in stand.sudo(),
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

    # As the person signed in: no administrator, and the network is theirs alone.
    stand = scenario()
    secret = 'wrong battery staple'
    result, reports = stand.run('join', dict(ssid='Harbor House', password=secret), way='person')
    check(result.returncode == 1 and reports == [dict(event='failed', code='password')],
          f'wrong password as the person: {reports}')
    check(stand.state()['saved'] == {}, f'a network refused to the person was kept: {stand.state()["saved"]}')
    check(secret not in stand.calls() and secret not in result.stdout and secret not in result.stderr,
          'the person\'s password appeared in a command line or a report')
    result, reports = stand.run('join', dict(ssid='Harbor House', password='correct horse'), way='person')
    check(result.returncode == 0 and reports == [dict(event='joined')], f'the person joins: {reports} {result.stderr}')
    check(list(stand.state()['saved']) == ['Harbor House'], 'the network the person joined was not kept')
    connects = [json.loads(line) for line in stand.calls().splitlines() if 'connect' in json.loads(line)]
    check(connects and all(call[-4:] == ['connect', 'Harbor House', 'private', 'yes'] for call in connects),
          f'the person\'s network must be saved for that person alone: {connects}')
    check(not stand.sudo(), f'joining as the person must not ask for an administrator: {stand.sudo()}')
    result, reports = stand.run('join', dict(ssid='Tidewater Café Guest'), way='person')
    check(reports == [dict(event='joined')], f'open network as the person: {reports} {result.stderr}')

    # A NetworkManager that says the key was missing is believed too, as is one that
    # stopped waiting for something other than the key: a network that gives no address
    # is not a wrong password.
    stand = scenario(says='secrets')
    result, reports = stand.run('join', dict(ssid='Harbor House', password='wrong horse'), way='person')
    check(result.returncode == 1 and reports == [dict(event='failed', code='password')],
          f'a password NetworkManager asks for again: {reports}')
    stand = scenario(address='none')
    result, reports = stand.run('join', dict(ssid='Harbor House', password='correct horse'), way='person')
    check(result.returncode == 1 and reports == [dict(event='failed', code='failed')],
          f'a network that gives no address: {reports}')
    check(stand.state()['saved'] == {}, f'a network that gave no address was kept: {stand.state()["saved"]}')
    stand = scenario(address='none')
    result, reports = stand.run('join', dict(ssid='Tidewater Café Guest'), way='person')
    check(result.returncode == 1 and reports == [dict(event='failed', code='failed')],
          f'an open network that gives no address: {reports}')

    # An account NetworkManager's rules do not let join hears that, and not that
    # the network or the password was at fault.
    stand = scenario(refuse=True)
    result, reports = stand.run('join', dict(ssid='Harbor House', password='correct horse'), way='person')
    check(result.returncode == 1 and reports == [dict(event='failed', code='refused')],
          f'a join NetworkManager refuses to the person: {reports}')
    check(stand.state()['saved'] == {}, f'a refused join kept a network: {stand.state()["saved"]}')

    # The way a root helper joins is for root alone. Anyone else is refused before
    # the request is read, and nothing is asked of sudo or NetworkManager.
    stand = scenario()
    result, reports = stand.run('join', dict(ssid='Harbor House', password='correct horse'), way='system')
    check(result.returncode == 1 and reports == [dict(event='failed', code='not-allowed')],
          f'a join as the system from an ordinary user: {reports}')
    check(not stand.calls() and not stand.sudo(), 'a refused way to join reached NetworkManager or sudo')

    # The caller says which way. There is no way that is assumed.
    for arguments in (['join'], ['join', '--as'], ['join', '--as', 'anyone'], ['join', 'usb'], ['status', '--as', 'usb'],
                      []):
        result = subprocess.run([HELPER, *arguments], input='{"ssid":"Harbor House"}', text=True, capture_output=True,
                                timeout=60, env=dict(os.environ, PATH=f'{stand.folder}:{os.environ["PATH"]}',
                                                     FAKE_NM=str(stand.folder), LUMEN_SETUP_DESKTOP=DESKTOP))
        check(result.returncode != 0 and not result.stdout and 'usage' in result.stderr and not stand.calls(),
              f'{arguments} is not a question this helper answers: {result.returncode} {result.stdout} {result.stderr}')


# The time zone estimate, against a stand-in for the service on this computer.
class Service(BaseHTTPRequestHandler):
    answer = (200, b'{"time_zone":"America/Chicago"}', 0)
    seen = []

    def do_GET(self):
        status, body, wait = Service.answer
        Service.seen.append((self.path, dict(self.headers)))
        time.sleep(wait)
        self.send_response(status)
        if status in (301, 302):
            self.send_header('Location', f'http://127.0.0.1:{self.server.server_port}/elsewhere')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        try:
            self.wfile.write(body)
        except OSError:
            pass

    def log_message(self, *_):
        pass


server = HTTPServer(('127.0.0.1', 0), Service)
threading.Thread(target=server.serve_forever, daemon=True).start()
service = f'http://127.0.0.1:{server.server_port}/v1/zone'
stand = scenario()


def estimate(status=200, body=b'', wait=0, address=service):
    Service.answer = (status, body, wait)
    del Service.seen[:]
    started = time.monotonic()
    result, reports = stand.run('zone', LUMEN_INSTALLER_ZONE_SERVICE=address)
    return result, reports, time.monotonic() - started


def zone_checks():
    result, reports, _ = estimate(body=b'{"time_zone":"America/Chicago"}')
    check(result.returncode == 0 and reports == [dict(event='zone', zone='America/Chicago')],
          f'a zone the service names: {reports} {result.stderr}')
    path, headers = Service.seen[0] if Service.seen else ('', {})
    sent = {name.lower(): value for name, value in headers.items()}
    check(path == '/v1/zone' and set(sent) <= {'host', 'user-agent', 'accept', 'accept-encoding', 'connection'},
          f'the request must say nothing about this computer: {path} {sent}')
    check(sent.get('user-agent') == 'LumenStep installer', f'the request names only the installer: {sent}')
    for body in (b'{"time_zone":"Mars/Olympus_Mons"}', b'{"time_zone":"../../etc/passwd"}', b'{"time_zone":"/etc/passwd"}',
                 b'{"time_zone":""}', b'{"time_zone":7}', b'{"city":"Pensacola"}'):
        result, reports, _ = estimate(body=body)
        check(result.returncode == 1 and reports == [dict(event='failed', code='unknown')],
              f'{body} is not a zone of this system: {reports}')
    for body in (b'not an answer', b'[1, 2]', b'\xff\xfe'):
        result, reports, _ = estimate(body=body)
        check(result.returncode == 1 and reports == [dict(event='failed', code='unavailable')],
              f'{body} is no answer: {reports}')
    result, reports, _ = estimate(status=500, body=b'{"time_zone":"America/Chicago"}')
    check(reports == [dict(event='failed', code='unavailable')], f'a service in trouble: {reports}')
    result, reports, _ = estimate(status=302, body=b'')
    check(reports == [dict(event='failed', code='unavailable')] and len(Service.seen) == 1,
          f'the request must not follow the service elsewhere: {reports} {Service.seen}')
    result, reports, took = estimate(body=b'{"time_zone":"America/Chicago"}', wait=7)
    check(reports == [dict(event='failed', code='unavailable')] and took < 6,
          f'a slow service must not hold the installer up: {reports} after {took:.1f} s')
    for address in ('http://example.org/zone', 'ftp://127.0.0.1/zone', 'file:///etc/hostname'):
        result, reports, took = estimate(address=address)
        check(reports == [dict(event='failed', code='unavailable')] and took < 2,
              f'{address} must not be asked: {reports}')


def root_checks():
    """As root in a disposable container, with the stand-in as the system's nmcli."""
    os.makedirs('/usr/lib/lumenstep/desktop', exist_ok=True)
    shutil.copy(f'{DESKTOP}/wifi.py', '/usr/lib/lumenstep/desktop/wifi.py')
    Path('/usr/bin/nmcli').write_text(NMCLI)
    os.chmod('/usr/bin/nmcli', 0o755)

    # What an untrusted caller could leave in the environment: other commands
    # first in the path, and other code where the Wi-Fi module is looked for.
    def planted(stand):
        marker = stand.folder / 'planted'
        for name in ('nmcli', 'sudo'):
            (stand.folder / name).write_text(f'#!/bin/sh\necho {name} >>{marker}\nexit 1\n')
        modules = stand.folder / 'modules'
        modules.mkdir()
        (modules / 'wifi.py').write_text(f'open({str(marker)!r}, "a").write("wifi\\n")\nraise SystemExit(1)\n')
        (modules / 'gi.py').write_text(f'open({str(marker)!r}, "a").write("gi\\n")\nraise SystemExit(1)\n')
        return dict(LUMEN_SETUP_DESKTOP=str(modules), LUMEN_INSTALLER_DESKTOP=str(modules))

    stand = scenario()
    trap = planted(stand)
    result, reports = stand.run('status', **trap)
    check(result.returncode == 0 and reports == [dict(event='status', online=False, wifi=True, connection='', kind='')],
          f'status as root: {reports} {result.stderr}')
    result, reports = stand.run('scan', **trap)
    check(result.returncode == 0 and reports and len(reports[0].get('networks', [])) == 4,
          f'scan as root: {reports} {result.stderr}')

    secret = 'wrong battery staple'
    result, reports = stand.run('join', dict(ssid='Harbor House', password=secret), way='system', **trap)
    check(result.returncode == 1 and reports == [dict(event='failed', code='password')],
          f'wrong password through a root helper: {reports} {result.stderr}')
    check(stand.state()['saved'] == {}, f'a refused network was kept: {stand.state()["saved"]}')
    check(secret not in stand.calls() and secret not in result.stdout and secret not in result.stderr,
          'the password appeared in a command line or a report')
    result, reports = stand.run('join', dict(ssid='Harbor House', password='correct horse'), way='system', **trap)
    check(result.returncode == 0 and reports == [dict(event='joined')],
          f'right password through a root helper: {reports} {result.stderr}')
    check(list(stand.state()['saved']) == ['Harbor House'], 'the joined network was not kept')
    check('private' not in stand.calls(), 'a root helper saves the network for every account, not one')
    result, reports = stand.run('join', dict(ssid='Tidewater Café Guest'), way='system', **trap)
    check(reports == [dict(event='joined')], f'open network through a root helper: {reports} {result.stderr}')
    for request in (dict(), dict(ssid='-w'), dict(ssid='Harbor House', password='a\nb'), [], 'Harbor House'):
        before = stand.calls()
        result, reports = stand.run('join', request, way='system', **trap)
        check(result.returncode == 1 and reports == [dict(event='failed', code='bad-request')]
              and stand.calls() == before, f'a bad request {request} was not refused: {reports}')
    check(not stand.read('planted'),
          f'root used a command or code its caller named: {stand.read("planted").split()}')

    # Root on the USB drive needs no sudo. Root is nobody to save a private network for.
    stand = scenario()
    trap = planted(stand)
    result, reports = stand.run('join', dict(ssid='Harbor House', password='correct horse'), **trap)
    check(reports == [dict(event='joined')] and not stand.read('planted'),
          f'root joins from the USB drive: {reports} {result.stderr} {stand.read("planted")}')
    result, reports = stand.run('join', dict(ssid='Harbor House', password='correct horse'), way='person', **trap)
    check(result.returncode == 1 and reports == [dict(event='failed', code='not-allowed')],
          f'a join as the person from root: {reports}')

    # Nor does root ask a lookup service its caller named. With no network
    # here the real one cannot answer, so there is no estimate.
    result, reports, _ = estimate(body=b'{"time_zone":"America/Chicago"}')
    check(reports == [dict(event='failed', code='unavailable')] and not Service.seen,
          f'root asked a service its caller named: {reports} {Service.seen}')


if ROOT:
    root_checks()
else:
    user_checks()
    zone_checks()
server.shutdown()

if failures:
    sys.exit(f'{len(failures)} setup network checks failed')
print(f'Setup network helper passed as {"root" if ROOT else "an ordinary user"}')
