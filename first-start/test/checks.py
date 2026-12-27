#!/usr/bin/python3 -IB
# SPDX-License-Identifier: GPL-2.0-or-later
"""The first-start helper against the real account tools and the real systemd.

first-start/package-test starts a throwaway container and runs this inside it,
as root. It makes and removes accounts for made-up people, so it refuses to
run anywhere else.
"""
import hashlib
import importlib.machinery
import importlib.util
import json
import os
import pwd
import shutil
import socket
import subprocess
import sys
import time
import traceback

if not os.path.exists('/run/.containerenv') or os.environ.get('container') != 'podman' or os.geteuid() != 0:
    sys.exit('Only inside the container that first-start/package-test starts.')

SRC = '/src'
HERE = '/usr/lib/lumenstep/first-start'
STATE = '/var/lib/lumenstep-first-start'
MARKER, JOURNAL = STATE + '/pending', STATE + '/journal'
MARK = 'lumenstep-first-start 1\n'
WHO = '_lumenstep-first-start'
FORMATS = '/usr/lib/lumenstep/region-formats'
SOCKET = 'lumenstep-first-start.socket'
HOOK = '/run/systemd/system/lumenstep-first-start@.service.d/test.conf'
# Made-up, and looked for afterwards in every log and file.
PASSWORD, WIFI = 'tide pool 42', 'harbor light 7'
SAM = {'name': 'Sam Example', 'login': 'sam', 'password': PASSWORD, 'timezone': 'America/Chicago'}
# Finish changes the time zone, and a listing must not change with it.
LISTED = 'TZ=UTC ls -lan --time-style=full-iso'


def as_left(folder):
    """A home folder and all it holds, to compare: owners, permissions, times and contents.
    Not the folder above it, which changes when a neighbour is made."""
    return sh(f'TZ=UTC stat -c "%u:%g %a %y %n" {folder}; TZ=UTC ls -lnAR --time-style=full-iso {folder}; '
              f'find {folder} -type f -exec sha256sum {{}} +')
checked = 0


def sh(script, check=True, send=None):
    done = subprocess.run(['bash', '-c', script], input=send, text=True, capture_output=True)
    if check and done.returncode:
        raise AssertionError(f'{script}\n{done.stdout}{done.stderr}')
    return done.stdout.strip()


def works(script, send=None):
    return subprocess.run(['bash', '-c', script], input=send, text=True, capture_output=True).returncode == 0


def ask(*action, request=None, who=WHO, environment=()):
    """What the flow's program reports, run as the first-start account."""
    done = subprocess.run(['runuser', '-u', who, '--', 'env', *environment, HERE + '/ask', *action],
                          input=None if request is None else json.dumps(request), text=True, capture_output=True)
    return [json.loads(line) for line in done.stdout.splitlines()]


def finish(**changes):
    request = dict(SAM, **changes)
    return ask('finish', request={key: value for key, value in request.items() if value is not None})[0]


def refused(report, code):
    assert report == {'event': 'failed', 'code': code}, f'expected {code}: {report}'


def passed(what):
    global checked
    checked += 1
    print(f'  {what}', flush=True)


def people():
    return sorted(entry.pw_name for entry in pwd.getpwall() if 1000 <= entry.pw_uid < 65534)


def armed():
    return works(f'{HERE}/helper armed')


def mark(contents=MARK):
    """The marker, as the installer writes it."""
    os.makedirs(STATE, mode=0o755, exist_ok=True)
    with open(MARKER, 'w') as file:
        file.write(contents)
    os.chmod(MARKER, 0o644)


def listen():
    sh(f'systemctl stop {SOCKET}; systemctl start {SOCKET}')
    return sh(f'systemctl is-active {SOCKET}', check=False) == 'active'


def remove(login, home=True):
    if works(f'id {login}'):
        sh(f'userdel {"-r" if home else ""} {login} 2>/dev/null')
    if home:
        shutil.rmtree(f'/home/{login}', ignore_errors=True)


COPIES = '/run/fake-copies'
FORGOT = f'forget {MARKER[1:]}\n'


def copies():
    """What each saved copy of the stand-in for Restore holds: who has an
    account in it, and whether the marker or a journal is in it."""
    found = []
    for name in os.listdir(COPIES) if os.path.isdir(COPIES) else []:
        with open(f'{COPIES}/{name}/etc/passwd') as table:
            who = [line.split(':')[0] for line in table if 1000 <= int(line.split(':')[2]) < 65534]
        found.append(','.join(who) + ''.join(f'+{kind}' for kind, path in (('marker', MARKER), ('journal', JOURNAL))
                                              if os.path.lexists(f'{COPIES}/{name}{path}')))
    return sorted(found)


# The three that seed_copies leaves.
BEFORE = ['', '+marker', '+marker']


def seed_copies():
    """What has been saved before first start, with nobody in any of them:
    one from before the installer wrote the marker, the installer's own, and
    one from a start of the computer."""
    shutil.rmtree(COPIES, ignore_errors=True)
    for number, marker in ((1, False), (2, True), (3, True)):
        os.makedirs(f'{COPIES}/{number}/etc')
        shutil.copy('/etc/passwd', f'{COPIES}/{number}/etc/passwd')
        if marker:
            os.makedirs(f'{COPIES}/{number}{STATE}')
            shutil.copy(MARKER, f'{COPIES}/{number}{MARKER}')


def start_over():
    """A computer set up for someone else, before anyone has started it."""
    for login in ('sam', 'riley', 'alex', 'casey', 'maya'):
        remove(login)
    for path in (JOURNAL, JOURNAL + '.new', HOOK, '/run/fake-restore.log', '/run/fake-restore.fails',
                 '/run/fake-restore.keeps',
                 '/run/fake-network.json', '/run/fake-formats.log', '/run/fake-formats.fails'):
        if os.path.exists(path):
            os.unlink(path)
    sh('systemctl daemon-reload; ln -sfn /usr/share/zoneinfo/Etc/UTC /etc/localtime; echo Etc/UTC >/etc/timezone')
    mark()
    assert listen() and armed() and people() == []
    seed_copies()


def stop_after(step):
    os.makedirs(os.path.dirname(HOOK), exist_ok=True)
    with open(HOOK, 'w') as file:
        file.write(f'[Service]\nEnvironment=LUMEN_FIRST_START_STOP_AFTER={step}\n')
    sh('systemctl daemon-reload')


def signs_in(login, password):
    return works(f'pamtester greetd {login} authenticate', send=password + '\n')


def fingerprint(*paths):
    return {path: hashlib.sha256(open(path, 'rb').read()).hexdigest() for path in paths}


def zone():
    return os.readlink('/etc/localtime').removeprefix('/usr/share/zoneinfo/')


def install():
    """On a computer that has accounts and no marker, installing changes nothing."""
    sh('for group in netdev lpadmin scanner bluetooth; do getent group $group >/dev/null || groupadd -r $group; done')
    sh(f'useradd -m -s /bin/bash maya && echo "maya:{PASSWORD}" | chpasswd')
    tables = ('/etc/passwd', '/etc/shadow', '/etc/group', '/etc/gshadow')
    before = {path: open(path).read().splitlines() for path in tables}
    watched = ('/etc/localtime', '/etc/pam.d', '/etc/security', '/etc/systemd')
    kept = sh(f'ls -lR --time-style=+ {" ".join(watched)} | sha256sum')
    for round in ('installing', 'upgrading'):
        sh('dpkg --force-depends -i /tmp/first-start.deb 2>&1')
        for path in tables:
            after = open(path).read().splitlines()
            added = [line for line in after if line not in before[path]]
            assert [line for line in before[path] if line not in after] == [], f'{round} changed {path}'
            assert all(line.startswith(WHO + ':') for line in added) and len(added) <= 1, f'{round} added {added} to {path}'
        assert sh(f'ls -lR --time-style=+ {" ".join(watched)} | sha256sum') == kept, f'{round} changed the system'
        assert people() == ['maya'] and signs_in('maya', PASSWORD)
        assert not armed() and not os.path.exists(MARKER)
        # Nothing listens and nothing runs.
        assert not listen() and not os.path.exists('/run/lumenstep-first-start/helper.sock')
        assert sh(f'pgrep -u {WHO} -c || true') == '0'
        refused(ask('status')[0], 'unavailable')
        refused(finish(), 'unavailable')
    entry = pwd.getpwnam(WHO)
    assert entry.pw_uid < 1000 and entry.pw_shell == '/usr/sbin/nologin' and entry.pw_dir == '/nonexistent'
    assert sh(f'passwd -S {WHO}').split()[1] == 'L' and sh(f'id -nG {WHO}') == WHO
    assert sh(f'stat -c "%U:%G %a" {STATE}') == 'root:root 755'
    passed('installing and upgrading on a computer with accounts changes no account, rule or service')

    # The sign-in service: the sign-in screen's own settings, then this
    # package's chooser, then the USB drive's, each replacing the one before.
    units = '/usr/lib/systemd/system/greetd.service.d'
    shown = 'systemctl daemon-reload; systemctl show greetd.service -p ExecStart'
    assert f'path={HERE}/greetd ;' in sh(shown)
    shutil.copy(f'{SRC}/login/greeter/lumenstep.conf', f'{units}/lumenstep.conf')
    assert f'path={HERE}/greetd ;' in sh(shown), 'the sign-in screen\'s settings came after the chooser'
    shutil.copy(f'{SRC}/installer/live/greetd.conf', f'{units}/zz-lumenstep-live.conf')
    assert 'path=/usr/lib/lumenstep/installer/greetd ;' in sh(shown), 'the USB drive did not come last'
    os.unlink(f'{units}/zz-lumenstep-live.conf')
    assert SOCKET in sh('systemctl daemon-reload; systemctl show greetd.service -p Wants -p After')
    passed('greetd starts through the chooser, after the sign-in screen\'s settings and before the USB drive\'s')

    # The helper gives its account the groups the installer gives its own.
    listed, inside = [], False
    for line in open(f'{SRC}/installer/engine/calamares/modules/users.conf'):
        if line.startswith('defaultGroups:'):
            inside = True
        elif inside and line.strip().startswith('- '):
            listed.append(line.strip()[2:])
        elif inside:
            break
    loader = importlib.machinery.SourceFileLoader('first_start_helper', f'{HERE}/helper')
    helper = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
    loader.exec_module(helper)
    assert list(helper.GROUPS) == listed and len(listed) == 11, (helper.GROUPS, listed)
    assert all(works(f'getent group {group}') for group in listed)
    return listed


def not_due():
    """A marker beside an account, a marker nobody could trust, and askers other than the flow."""
    mark()
    assert listen(), 'the socket follows the marker'
    assert not armed()
    refused(ask('status')[0], 'refused')
    refused(finish(), 'refused')
    refused(ask('network', 'join', request={'ssid': 'Lumen Studio', 'password': WIFI})[0], 'refused')
    assert people() == ['maya'] and os.path.exists(MARKER)
    passed('a marker on a computer that has an account is refused, and stays inert')

    remove('maya')
    for what, forge in (('other contents', lambda: mark('lumenstep-first-start 2\n')),
                        ('a link', lambda: os.symlink('/etc/hostname', MARKER)),
                        ('a file others can write', lambda: (mark(), os.chmod(MARKER, 0o666))),
                        ('a folder others can write', lambda: (mark(), os.chmod(STATE, 0o777))),
                        ('another owner', lambda: (mark(), os.chown(MARKER, pwd.getpwnam(WHO).pw_uid, 0)))):
        if os.path.lexists(MARKER):
            os.unlink(MARKER)
        forge()
        assert not armed(), what
        refused(finish(), 'refused')
        os.chmod(STATE, 0o755)
        os.unlink(MARKER)
    assert people() == []
    passed('a marker with other contents, a link, another owner or loose permissions is not followed')

    start_over()
    sh(f'useradd -m maya')
    # The socket is the first-start account's alone.
    assert sh('stat -c "%U:%G %a" /run/lumenstep-first-start/helper.sock') == f'root:{WHO} 660'
    refused(ask('status', who='maya')[0], 'unavailable')
    remove('maya')
    # Root reaches the socket, and is still not the flow.
    with socket.socket(socket.AF_UNIX) as channel:
        channel.connect('/run/lumenstep-first-start/helper.sock')
        channel.sendall(json.dumps(dict(SAM, action='finish')).encode() + b'\n')
        refused(json.loads(channel.makefile().readline()), 'refused')
    assert people() == [] and armed()
    passed('only the first-start account can ask: another account cannot connect, and root is turned down')


def bad_requests():
    start_over()
    assert ask('status') == [{'event': 'status', 'armed': True}]
    cases = (
        ('name', dict(name='')), ('name', dict(name=' ,:\t')),
        ('login', dict(login='Sam')), ('login', dict(login='1sam')), ('login', dict(login='sam example')),
        ('login', dict(login='-sam')), ('login', dict(login='sam:0')), ('login', dict(login='../sam')),
        ('login', dict(login='a' * 32)), ('login', dict(login='')),
        ('taken', dict(login='root')), ('taken', dict(login='sudo')), ('taken', dict(login='daemon')),
        ('password', dict(password='seven77')), ('password', dict(password='')),
        ('password', dict(password='tide pool 42\nroot:tide pool 42')), ('password', dict(password='tide\rpool 42')),
        ('timezone', dict(timezone='Mars/Olympus')), ('timezone', dict(timezone='../../etc/passwd')),
        ('timezone', dict(timezone='')), ('timezone', dict(timezone='zone.tab')),
        ('timezone', dict(timezone='posix/America/Chicago')), ('timezone', dict(timezone='America')),
        ('bad-request', dict(name=None)), ('bad-request', dict(password=7)), ('bad-request', dict(timezone=['x'])),
    )
    shadow = fingerprint('/etc/shadow', '/etc/passwd', '/etc/group')
    for code, change in cases:
        # What is not text is turned down by the flow's own program, before the helper sees it.
        refused(ask('finish', request=dict(SAM, **change))[0], code)
        assert people() == [] and armed() and not os.path.exists(JOURNAL), (code, change)
    assert fingerprint('/etc/shadow', '/etc/passwd', '/etc/group') == shadow and zone() == 'Etc/UTC'
    assert not os.path.exists('/home/sam')

    def raw(data):
        """Straight to the socket, as the first-start account, past the flow's own program."""
        script = ('import socket,sys; c=socket.socket(socket.AF_UNIX); c.settimeout(40); '
                  'c.connect("/run/lumenstep-first-start/helper.sock"); c.sendall(sys.stdin.buffer.read()); '
                  'print(c.makefile().readline())')
        done = subprocess.run(['runuser', '-u', WHO, '--', 'python3', '-IBc', script], input=data, capture_output=True)
        return json.loads(done.stdout) if done.stdout.strip() else None

    refused(raw(b'not json\n'), 'bad-request')
    refused(raw(b'["finish"]\n'), 'bad-request')
    refused(raw(b'{"action": "arm"}\n'), 'bad-request')
    refused(raw(json.dumps(dict(SAM, action='finish', password=7)).encode() + b'\n'), 'bad-request')
    refused(raw(json.dumps(dict(SAM, action='finish', name='x' * 20000)).encode() + b'\n'), 'bad-request')
    assert people() == [] and armed() and sh('passwd -S root').split()[1] == 'L'
    passed(f'{len(cases) + 5} requests with a bad name, sign-in name, password, time zone or shape change nothing')


def finishes(groups):
    start_over()
    root = sh('getent shadow root')
    os.makedirs('/usr/lib/lumenstep/restore', exist_ok=True)
    for path in ('restore', 'setup'):
        shutil.copy(f'{SRC}/first-start/test/fake-restore', f'/usr/lib/lumenstep/restore/{path}')
    # A stand-in for the shell's formats script, which says how it was asked.
    with open(FORMATS, 'w') as file:
        file.write('#!/bin/sh\necho "$(id -u) $*" >>/run/fake-formats.log\ntest ! -e /run/fake-formats.fails\n')
    os.chmod(FORMATS, 0o755)
    report = finish(name='  Sam:  Example, ')
    assert report == {'event': 'finished', 'login': 'sam', 'home': 'new', 'copy': 'saved'}, report
    assert open('/run/fake-formats.log').read() == '0 apply --zone America/Chicago\n'
    sam = pwd.getpwnam('sam')
    assert (sam.pw_gecos, sam.pw_shell, sam.pw_dir) == ('Sam Example', '/bin/bash', '/home/sam'), sam
    assert sam.pw_uid == 1000 and sh('id -ng sam') == 'sam'
    assert sorted(sh('id -nG sam').split()) == sorted(groups + ['sam']), sh('id -nG sam')
    # The folder has the mode this system gives a new home (HOME_MODE): 750 on Ubuntu, 700 on Debian.
    mode = sh("awk '$1 == \"HOME_MODE\" { print $2 + 0 }' /etc/login.defs")
    assert sh('stat -c "%U:%G %a" /home/sam') == f'sam:sam {mode}' and os.path.exists('/home/sam/.bashrc')
    assert signs_in('sam', PASSWORD) and not signs_in('sam', 'tide pool 43') and not signs_in('sam', '')
    assert works('runuser -u sam -- true') and 'sudo' in sh('id -nG sam').split()
    assert sh('getent shadow root') == root and sh('passwd -S root').split()[1] == 'L', 'root is no longer locked'
    assert zone() == 'America/Chicago' and open('/etc/timezone').read() == 'America/Chicago\n'
    assert os.listdir(STATE) == [], os.listdir(STATE)
    # The copies from before the account went once the marker had, all three. Then the copy was
    # saved, once, holding the account and neither the marker nor a journal. It is the only one.
    assert open('/run/fake-restore.log').read() == FORGOT + 'copy sam\n', open('/run/fake-restore.log').read()
    assert copies() == ['sam'], copies()
    passed('Finish makes one administrator with the installer\'s groups and a working password, sets the time '
           'zone and the formats of the place, leaves root locked, removes every copy saved before the account '
           'and saves one that holds the account and no marker')

    time.sleep(1)
    assert sh(f'systemctl is-active {SOCKET}', check=False) != 'active', 'still listening after Finish'
    refused(finish(login='alex'), 'unavailable')
    # Even with the socket up again and a marker put back, an account is there.
    assert not listen()
    mark()
    assert listen() and not armed()
    refused(finish(login='alex'), 'refused')
    refused(ask('status')[0], 'refused')
    assert people() == ['sam']
    os.unlink(MARKER)
    passed('a second Finish is refused, with and without a marker put back')

    # A copy that cannot be saved is said, and holds nothing up. Nor do formats that cannot be set.
    start_over()
    open('/run/fake-restore.fails', 'w').close()
    open('/run/fake-formats.fails', 'w').close()
    assert finish()['copy'] == 'failed' and people() == ['sam'] and os.listdir(STATE) == []
    assert open('/run/fake-formats.log').read() == '0 apply --zone America/Chicago\n'
    # The earlier copies go all the same: none at all is better than one that brings first start back.
    assert copies() == [] and open('/run/fake-restore.log').read() == FORGOT + 'copy sam\n'
    start_over()
    shutil.rmtree('/usr/lib/lumenstep/restore')
    os.unlink(FORMATS)
    assert finish()['copy'] == 'none' and signs_in('sam', PASSWORD)
    os.makedirs('/usr/lib/lumenstep/restore')
    for path in ('restore', 'setup'):
        shutil.copy(f'{SRC}/first-start/test/fake-restore', f'/usr/lib/lumenstep/restore/{path}')
    passed('without Restore or the formats script, or when either fails, the account is made all the same and '
           'the answer says so')


def interrupted():
    """The helper is killed after each step, as by a power cut. The next start
    (helper recover, which the chooser runs before greetd) completes or undoes."""
    for step, whole in (('begin', False), ('account', False), ('password', True), ('timezone', True),
                        ('formats', True), ('marker', True)):
        start_over()
        stop_after(step)
        refused(finish(), 'unavailable')
        journal = json.load(open(JOURNAL))
        assert journal['step'] == step and os.path.exists(MARKER), f'{step}: the marker went before the end'
        assert copies() == BEFORE and not os.path.exists('/run/fake-restore.log'), f'{step}: copies went early'
        assert PASSWORD not in open(JOURNAL).read() and sh(f'stat -c "%U %a" {JOURNAL}') == 'root 600'
        if step == 'account':
            # Half made: an account nobody can sign in to. Never one without a password.
            assert people() == ['sam'] and sh('passwd -S sam').split()[1] == 'L' and not signs_in('sam', '')
            assert not armed()
        os.unlink(HOOK)
        sh('systemctl daemon-reload')
        sh(f'{HERE}/helper recover')
        assert not os.path.exists(JOURNAL), step
        if whole:
            assert people() == ['sam'] and signs_in('sam', PASSWORD), step
            assert zone() == 'America/Chicago' and not os.path.exists(MARKER) and not armed(), step
            assert open('/run/fake-restore.log').read() == FORGOT + 'copy sam\n', step
            assert copies() == ['sam'], step
            # Nothing is left to ask for, so nothing listens until the next start either.
            time.sleep(1)
            assert sh(f'systemctl is-active {SOCKET}', check=False) != 'active', f'{step}: still listening'
        else:
            assert people() == [] and armed() and zone() == 'Etc/UTC', step
            # First start is still to come, so the copies from before it stay until it has.
            assert not os.path.exists('/run/fake-restore.log') and copies() == BEFORE, step
            # First start begins again, and this time it finishes.
            assert finish()['event'] == 'finished' and signs_in('sam', PASSWORD) and copies() == ['sam'], step
        # Doing it again changes nothing.
        before = fingerprint('/etc/passwd', '/etc/shadow')
        sh(f'{HERE}/helper recover')
        assert fingerprint('/etc/passwd', '/etc/shadow') == before
    passed('killed after each of six steps: before the password the account is undone and first start begins '
           'again, after it the next start completes it, and the marker stands until the end')

    # Cut off after the marker went and before the earlier copies did. Nothing but the journal
    # says they are owed, and the next start removes them.
    start_over()
    stop_after('marker')
    refused(finish(), 'unavailable')
    os.unlink(HOOK)
    sh('systemctl daemon-reload')
    os.unlink(MARKER)
    assert copies() == BEFORE and not armed()
    sh(f'{HERE}/helper recover')
    assert copies() == ['sam'] and os.listdir(STATE) == [] and people() == ['sam'] and signs_in('sam', PASSWORD)
    assert open('/run/fake-restore.log').read() == FORGOT + 'copy sam\n'

    # Copies that cannot be removed hold nothing up, and are asked for again at every start until
    # they are gone, whoever has an account by then. The copy as set up waits for that.
    start_over()
    open('/run/fake-restore.keeps', 'w').close()
    report = finish()
    assert report == {'event': 'finished', 'login': 'sam', 'home': 'new', 'copy': 'failed'}, report
    assert signs_in('sam', PASSWORD) and not armed() and not os.path.lexists(MARKER)
    assert json.load(open(JOURNAL))['step'] == 'marker' and copies() == BEFORE
    time.sleep(1)
    assert sh(f'systemctl is-active {SOCKET}', check=False) != 'active', 'still listening'
    sh(f'{HERE}/helper recover')
    assert copies() == BEFORE and os.path.exists(JOURNAL) and open('/run/fake-restore.log').read() == FORGOT * 2
    sh('useradd -m riley')
    before = fingerprint('/etc/passwd', '/etc/shadow')
    os.unlink('/run/fake-restore.keeps')
    sh(f'{HERE}/helper recover')
    assert copies() == ['sam,riley'] and os.listdir(STATE) == [] and fingerprint('/etc/passwd', '/etc/shadow') == before
    assert open('/run/fake-restore.log').read() == FORGOT * 3 + 'copy sam,riley\n'
    sh(f'{HERE}/helper recover')
    assert copies() == ['sam,riley'] and open('/run/fake-restore.log').read() == FORGOT * 3 + 'copy sam,riley\n'
    passed('cut off after the marker went, or with copies that cannot be removed yet: the copies from before the '
           'account go at a later start, and no account is touched for it')

    # Without a restart in between, the next request undoes the half-made account itself.
    start_over()
    stop_after('account')
    refused(finish(), 'unavailable')
    os.unlink(HOOK)
    sh('systemctl daemon-reload')
    assert people() == ['sam'] and not signs_in('sam', PASSWORD)
    report = finish(login='alex', name='Alex Example')
    assert report['event'] == 'finished' and people() == ['alex'] and signs_in('alex', PASSWORD), report
    # The folder the interrupted try made for sam is left where it is, and alex does not own it.
    assert os.path.isdir('/home/sam') and os.stat('/home/sam').st_uid != pwd.getpwnam('alex').pw_uid
    passed('killed and asked again without a restart: the half-made account is undone first, no folder is removed')

    # A tool that fails leaves nothing half made either.
    start_over()
    sh('mv /usr/sbin/chpasswd /usr/sbin/chpasswd.real && printf "#!/bin/sh\\nexit 1\\n" >/usr/sbin/chpasswd && '
       'chmod 755 /usr/sbin/chpasswd')
    try:
        refused(finish(), 'account')
    finally:
        sh('mv /usr/sbin/chpasswd.real /usr/sbin/chpasswd')
    assert people() == [] and armed() and not os.path.exists(JOURNAL)
    assert finish()['event'] == 'finished'
    passed('a password that cannot be set removes the account again')

    # A journal nobody can read, or about somebody else's account, removes nothing.
    start_over()
    sh('useradd -m riley')
    for contents in ('{', json.dumps({'login': 'riley', 'timezone': 'Etc/UTC', 'step': 'account', 'name': 'x'}),
                     json.dumps({'login': 'root', 'timezone': 'Etc/UTC', 'step': 'account'})):
        with open(JOURNAL, 'w') as file:
            file.write(contents)
        os.unlink(MARKER)
        sh(f'{HERE}/helper recover')
        assert not os.path.exists(JOURNAL) and people() == ['riley'] and works('id root')
        mark()
    # With the marker standing, an account that has no password is ours only when it is the one account.
    sh('useradd -m casey')
    with open(JOURNAL, 'w') as file:
        json.dump({'login': 'riley', 'timezone': 'Etc/UTC', 'step': 'account', 'name': 'x'}, file)
    sh(f'{HERE}/helper recover')
    assert people() == ['casey', 'riley'] and not os.path.exists(JOURNAL)
    passed('a journal that is broken or names an account that is not the flow\'s removes nobody')

    # A marker that is not as the installer writes it gates recovery like everything else.
    start_over()
    stop_after('account')
    refused(finish(), 'unavailable')
    os.unlink(HOOK)
    sh('systemctl daemon-reload')
    mark('')
    before = fingerprint('/etc/passwd', '/etc/shadow')
    sh(f'{HERE}/helper recover')
    assert fingerprint('/etc/passwd', '/etc/shadow') == before and people() == ['sam'] and not armed()
    assert not os.path.exists(JOURNAL) and not signs_in('sam', '') and not signs_in('sam', PASSWORD)
    passed('with a marker that is empty, an interrupted Finish is neither completed nor undone')


def adopts():
    """Going back to a copy from before first start leaves home folders behind."""
    start_over()
    sh('install -d -m700 -o 1004 -g 1004 /home/riley && echo "the tide tables" >/home/riley/notes.txt && '
       'chown 1004:1004 /home/riley/notes.txt && touch -d "2026-01-02 03:04:05" /home/riley/notes.txt /home/riley')
    before = as_left('/home/riley')
    report = finish(login='riley', name='Riley Example')
    assert report == {'event': 'finished', 'login': 'riley', 'home': 'kept', 'copy': 'saved'}, report
    assert pwd.getpwnam('riley').pw_uid == 1004 and pwd.getpwnam('riley').pw_dir == '/home/riley'
    assert as_left('/home/riley') == before
    assert sh('runuser -u riley -- cat /home/riley/notes.txt') == 'the tide tables' and signs_in('riley', PASSWORD)
    passed('a home folder already there for the sign-in name is adopted as it is, under the number that owns it')

    # Another name never comes to own a folder that is already there.
    remove('riley', home=False)
    mark()
    assert listen() and armed()
    assert finish(login='alex', name='Alex Example')['home'] == 'new'
    assert pwd.getpwnam('alex').pw_uid not in (1004, os.stat('/home/riley').st_uid)
    assert not works('runuser -u alex -- cat /home/riley/notes.txt')
    assert as_left('/home/riley') == before
    passed('a different sign-in name gets a number that owns no folder in /home')

    # What stands where the home folder would be, and is not one, is left alone.
    for what, place in (('a link', 'ln -s /root /home/casey'), ('a file', 'echo x >/home/casey'),
                        ('root\'s folder', 'mkdir /home/casey'),
                        ('a system account\'s folder', 'install -d -o daemon /home/casey')):
        start_over()
        sh(place)
        before = sh(f'{LISTED} /home')
        refused(finish(login='casey'), 'home')
        assert people() == [] and armed() and sh(f'{LISTED} /home') == before, what
        sh('rm -rf /home/casey')
    passed('a link, a file or a folder of root\'s in that place is refused and left alone')


def network():
    start_over()
    refused(ask('network', 'status')[0], 'unavailable')
    refused(ask('zone')[0], 'unavailable')
    shutil.copy(f'{SRC}/first-start/test/fake-network', '/usr/lib/lumenstep/setup-network')
    os.chmod('/usr/lib/lumenstep/setup-network', 0o755)
    assert ask('network', 'status')[0] == {'event': 'status', 'online': False, 'wifi': True, 'connection': '',
                                           'kind': ''}
    assert ask('network', 'scan')[0]['networks'][0]['ssid'] == 'Lumen Studio'
    assert ask('network', 'join', request={'ssid': 'Lumen Studio', 'password': WIFI}) == [{'event': 'joined'}]
    call = json.load(open('/run/fake-network.json'))
    assert call['argv'] == ['join', '--as', 'system'] and call['uid'] == 0
    assert json.loads(call['input']) == {'ssid': 'Lumen Studio', 'password': WIFI}
    assert WIFI not in json.dumps([call['argv'], call['environment']]), 'a Wi-Fi password left standard input'
    assert sorted(call['environment']) == ['LC_ALL', 'PATH'], call['environment']
    refused(ask('network', 'join', request={'ssid': 'Lumen Studio', 'password': 'not it'})[0], 'password')
    refused(ask('network', 'join', request={'ssid': 7})[0], 'bad-request')
    # The estimate of the time zone needs no rights, and is asked without any.
    assert ask('zone') == [{'event': 'zone', 'zone': 'America/Chicago', 'uid': pwd.getpwnam(WHO).pw_uid}]
    assert people() == [] and armed()
    passed('status, scan and join go through the shared network program as root, a password only on its input, '
           'and the time zone estimate is asked as the first-start account')


def signs_owner_in():
    """The flow's program signs the owner in as a client of the sign-in service."""
    start_over()
    for password, said in ((PASSWORD, 'signed-in'), (None, 'sign-in')):
        for path in ('/run/fake-greetd.sock', '/run/fake-greetd.json'):
            if os.path.exists(path):
                os.unlink(path)
        greetd = subprocess.Popen([f'{SRC}/first-start/test/fake-greetd', '/run/fake-greetd.sock',
                                   '/run/fake-greetd.json'])
        while not os.path.exists('/run/fake-greetd.sock'):
            time.sleep(0.1)
        if password is None:
            # The password stops working between Finish and the sign-in.
            sh('mv /usr/sbin/chpasswd /usr/sbin/chpasswd.real && printf "#!/bin/sh\\ncat >/dev/null; '
               'echo \\"alex:not what was typed\\" | /usr/sbin/chpasswd.real\\n" >/usr/sbin/chpasswd && '
               'chmod 755 /usr/sbin/chpasswd')
            remove('sam')
            mark()
            assert listen() and armed()
        try:
            reports = ask('finish', request=dict(SAM, login='sam' if password else 'alex'),
                          environment=['GREETD_SOCK=/run/fake-greetd.sock'])
        finally:
            if password is None:
                sh('mv /usr/sbin/chpasswd.real /usr/sbin/chpasswd')
        greetd.wait(20)
        asked = json.load(open('/run/fake-greetd.json'))
        assert reports[0]['event'] == 'finished', reports
        if password:
            assert reports[1:] == [{'event': 'signed-in'}], reports
            assert asked == {'user': 'sam', 'cmd': ['/usr/bin/lumenstep-session'],
                             'env': ['XDG_SESSION_TYPE=wayland', 'XDG_CURRENT_DESKTOP=LumenStep'],
                             'said': ['create_session', 'post_auth_message_response', 'start_session']}, asked
        else:
            assert reports[1:] == [{'event': 'failed', 'code': 'sign-in'}], reports
            assert asked['said'][-1] == 'cancel_session' and 'cmd' not in asked, asked
    passed('the owner is signed in with the password just typed through the sign-in rules, and a refusal is said')


def nothing_kept():
    """Neither password is in any log, journal, file or process."""
    logs = sh('journalctl --no-pager -o cat -b; journalctl --no-pager -b -o json')
    assert 'lumenstep-first-start' in logs and 'first start is over' in logs
    for secret in (PASSWORD, WIFI):
        assert secret not in logs, 'a password reached the log'
        found = sh(f'grep -rlF -- "{secret}" /var /run /etc /tmp /home /root /usr/lib/lumenstep 2>/dev/null || true')
        assert found == '', f'a password was written to {found}'
        for process in filter(str.isdigit, os.listdir('/proc')):
            for part in ('cmdline', 'environ'):
                try:
                    held = open(f'/proc/{process}/{part}', 'rb').read()
                except OSError:
                    continue
                assert secret.encode() not in held, f'a password is in the {part} of process {process}'
    # What the log does say: steps and refusals, never an answer.
    said = sh('journalctl --no-pager -o cat -b -t lumenstep-first-start | sort -u')
    for word in ('Sam', 'sam', 'riley', 'alex', 'Chicago', 'Lumen Studio'):
        assert word not in said, f'the log names {word}:\n{said}'
    passed('neither password, nor a name, is in the journal, a file, a command line or an environment')


def removal():
    sh('useradd -m maya 2>/dev/null || true')
    before = fingerprint('/etc/passwd', '/etc/shadow', '/etc/group')
    sh('dpkg --purge lumenstep-first-start 2>&1; systemctl daemon-reload')
    assert not os.path.exists(STATE) and not os.path.exists(HERE + '/helper')
    assert 'first-start' not in sh('systemctl show greetd.service -p ExecStart')
    assert fingerprint('/etc/passwd', '/etc/shadow', '/etc/group') == before
    passed('removing the package takes the chooser, the helper and the units away and changes no account')


groups, failed = [], []
for part in (install, not_due, bad_requests, finishes, interrupted, adopts, network, signs_owner_in, nothing_kept,
             removal):
    # Each part starts over, so one that fails does not hide what the next would find.
    try:
        if part is install:
            groups = install()
        elif part is finishes:
            finishes(groups)
        else:
            part()
    except Exception:
        failed.append(part.__name__)
        traceback.print_exc()
if failed:
    sys.exit('FAILED: ' + ', '.join(failed))
os_name = next((l.split('=', 1)[1].strip('"') for l in open('/etc/os-release').read().splitlines()
                 if l.startswith('PRETTY_NAME=')), open('/etc/debian_version').read().strip())
print(f'Verified first start on {os_name}: {checked} groups of checks')
