# SPDX-License-Identifier: GPL-2.0-or-later
"""What desktop/change-password-test runs as root in its disposable container."""
from __future__ import annotations

import concurrent.futures
import json
import os
from pathlib import Path
import pwd
import secrets
import shutil
import signal
import subprocess
import time

HELPER = '/usr/local/bin/change-password'
PASSWD = Path('/usr/bin/passwd')


def account(name, password=None):
    subprocess.run(['useradd', '-m', name], check=True)
    if password is None:
        subprocess.run(['passwd', '-qd', name], check=True)
    else:
        give(name, password)
    return name


def give(name, password):
    subprocess.run(['chpasswd'], input=f'{name}:{password}\n', text=True, check=True)


def shadow(name):
    return next(line.split(':')[1] for line in Path('/etc/shadow').read_text().splitlines() if line.startswith(name + ':'))


def right(name, password):
    """Whether this password is the account's, asked of the C library that PAM asks."""
    held = shadow(name)
    script = 'use strict; my ($p, $h) = map { chomp; $_ } <STDIN>; exit(crypt($p, $h) eq $h ? 0 : 1);'
    return subprocess.run(['perl', '-e', script], input=f'{password}\n{held}\n', text=True).returncode == 0


def start(name, **env):
    who = pwd.getpwnam(name)
    return subprocess.Popen([HELPER], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                            user=who.pw_uid, group=who.pw_gid, extra_groups=[], cwd=who.pw_dir,
                            env=dict(PATH='/usr/bin:/bin', HOME=who.pw_dir, USER=name, **env))


def change(name, current, new, **env):
    """Every report, and nothing on the way that holds a password."""
    out, err = start(name, **env).communicate(f'{current}\0{new}\0'.encode(), timeout=60)
    for secret in filter(None, (current, new)):
        assert secret.encode() not in out + err, (name, 'a password was repeated')
    assert not err, err
    return [json.loads(line) for line in out.splitlines()]


def check_real():
    """Ubuntu's passwd, its PAM modules and its rules."""
    old, new = secrets.token_hex(6), secrets.token_hex(6)
    alex = account('alex', old)
    assert change(alex, old, new) == [{'stage': 'final'}, {'result': 'changed'}]
    assert right(alex, new) and not right(alex, old)
    # The words of the session's language never decide what is understood.
    assert change(alex, new, old, LANG='de_DE.UTF-8', LANGUAGE='de', LC_ALL='de_DE.UTF-8')[-1] == {'result': 'changed'}
    assert right(alex, old)
    kept = shadow(alex)
    assert change(alex, 'not-' + old, new) == [{'result': 'refused', 'field': 'current'}]
    assert change(alex, '', new) == [{'result': 'refused', 'field': 'current'}]
    # All that Ubuntu's own rules turn down. Stricter ones are below.
    for given, why in ((old, 'same'), ('a1b2', 'short')):
        told = change(alex, old, given)[-1]
        assert told['result'] == 'refused' and told['field'] == 'new' and told['why'] == why, (why, told)
    assert shadow(alex) == kept, 'a refused change left the account changed'
    # Letters beyond ASCII, spaces and signs a shell would act on.
    odd = 'Zoë’s  $(id) `x` "pass" 日本語'
    assert change(alex, old, odd)[-1] == {'result': 'changed'} and right(alex, odd)
    sam = account('sam')
    assert change(sam, '', new)[-1] == {'result': 'changed'} and right(sam, new)
    # An account that may not change it yet is told so, not that its password was wrong.
    kim = account('kim', old)
    subprocess.run(['chage', '-m', '9', 'kim'], check=True)
    assert change(kim, old, new)[-1] == {'result': 'failed', 'why': 'wait'}, change(kim, old, new)
    print('Changed, refused and kept through the real passwd and PAM')


def check_input():
    lee = account('lee', 'made-up-pass')
    for given in (b'', b'\0', b'made-up-pass\0', b'made-up-pass\0new\npassword\0', b'made-up-pass\0\0', b'a\0b\0c\0',
                  b'made-up-pass\0' + b'x' * 512 + b'\0', b'x' * 5000, b'made-up-pass\0unended'):
        out, _ = start(lee).communicate(given, timeout=20)
        assert json.loads(out) == {'result': 'failed', 'why': 'input'}, (given[:20], out)
    print('Refused what is not two passwords')


def check_hidden():
    """While it runs, no list of programs, variables, open files or memory shows a password."""
    old, new = 'made-up-' + secrets.token_hex(4), 'fresh-' + secrets.token_hex(4)
    max_ = account('max', old)
    task = start(max_)
    task.stdin.write(f'{"wrong-" + new}\0{new}\0'.encode())
    task.stdin.close()
    time.sleep(1)       # passwd answers a wrong password late, on purpose
    seen = 0
    for entry in Path('/proc').iterdir():
        if entry.name.isdigit():
            try:
                shown = (entry / 'cmdline').read_bytes() + (entry / 'environ').read_bytes()
            except OSError:
                continue
            assert new.encode() not in shown and old.encode() not in shown, shown
            seen += b'passwd' in shown or b'change-password' in shown
    assert seen >= 2, 'neither program was running'
    # Not dumpable: another program of the same account cannot read its memory, and no crash report holds it.
    who = pwd.getpwnam(max_)
    spy = subprocess.run(['python3', '-Ic', f'open("/proc/{task.pid}/mem", "rb")'], user=who.pw_uid, group=who.pw_gid,
                         extra_groups=[], capture_output=True, text=True)
    assert 'PermissionError' in spy.stderr, spy.stderr
    assert json.loads(task.stdout.read())['field'] == 'current'
    task.wait(10)
    print('Nothing of a password in arguments, variables or readable memory')


def check_cancel():
    old = 'made-up-' + secrets.token_hex(4)
    ana = account('ana', old)
    kept = shadow(ana)
    task = start(ana)
    task.stdin.write(f'wrong-{old}\0another-{old}\0'.encode())
    task.stdin.close()
    time.sleep(0.7)
    task.send_signal(signal.SIGTERM)
    assert json.loads(task.stdout.read()) == {'result': 'canceled'}
    task.wait(5)
    time.sleep(0.5)
    left = subprocess.run(['pgrep', '-u', 'ana', '-x', 'passwd'], capture_output=True, text=True).stdout
    assert not left and shadow(ana) == kept, left
    print('Canceled, with passwd gone and the account as it was')


FAKE = '''#!/usr/bin/python3 -IB
import getpass, os, signal, sys, time
from pathlib import Path
kind = os.environ.get('KIND')
def ask(words):
    return getpass.getpass(words)
def say(words):
    print(words, flush=True)
if kind == 'mute':
    signal.signal(signal.SIGHUP, signal.SIG_IGN); signal.signal(signal.SIGTERM, signal.SIG_IGN); time.sleep(300)
if kind == 'other':
    ask('One-time code: '); sys.exit(1)
if kind == 'busy':
    ask('Current password: '); ask('New password: '); ask('Retype new password: ')
    say('passwd: Authentication token lock busy'); say('passwd: password unchanged'); sys.exit(5)
if kind == 'strict':
    ask('Current password: ')
    ask('New password: ')
    say('BAD PASSWORD: ' + os.environ['SAYS'])
    ask('New password: ')
if kind == 'repeats':
    ask('Current password: ')
    new = ask('New password: ')
    say('BAD PASSWORD: ' + new + ' is a poor choice')
    ask('New password: ')
if kind == 'late':
    ask('Current password: '); ask('New password: '); ask('Retype new password: ')
    signal.signal(signal.SIGTERM, lambda *_: Path(os.environ['HOME'], 'stopped').touch())
    time.sleep(29)
    Path(os.environ['HOME'], 'finished').touch()
if kind == 'dies':
    ask('Current password: '); ask('New password: '); ask('Retype new password: ')
    os.kill(os.getpid(), signal.SIGKILL)
'''


def check_stand_ins():
    """passwd as it could be: silent, gone, stricter, or asking for something else."""
    real = PASSWD.with_name('passwd.real')
    shutil.move(PASSWD, real)
    try:
        ivy = account('ivy', 'made-up')
        assert change(ivy, 'made-up', 'another-one') == [{'result': 'failed', 'why': 'missing'}]
        PASSWD.write_text(FAKE)
        PASSWD.chmod(0o755)

        def late():
            task = start(ivy, KIND='late')
            task.stdin.write(b'made-up\0another-one\0')
            task.stdin.close()
            assert json.loads(task.stdout.readline()) == {'stage': 'final'}
            task.send_signal(signal.SIGTERM)    # too late: what may be writing is left alone
            assert json.loads(task.stdout.readline()) == {'result': 'failed', 'why': 'unsure'}
            task.wait(20)
            home = Path(pwd.getpwnam(ivy).pw_dir)
            assert (home / 'finished').exists() and not (home / 'stopped').exists()

        def told(kind, *expected, **env):
            reports = change(ivy, 'made-up', 'another-one', KIND=kind, **env)
            assert reports == list(expected), (kind, reports)

        refused = dict(result='refused', field='new')
        rules = {
            'The password is shorter than 8 characters': 'short',
            'The password fails the dictionary check - it is based on a dictionary word': 'simple',
            'The password contains less than 1 digits': 'simple',
            'The password contains the user name in some form': 'simple',
            'The password is the same as the old one': 'same',
            'The password is too similar to the old one': 'similar',
            'The password differs with case changes only': 'similar',
            'The password offends the house rules': 'other',
        }
        with concurrent.futures.ThreadPoolExecutor(16) as pool:
            jobs = [pool.submit(late), pool.submit(told, 'mute', dict(result='failed', why='silent')),
                    pool.submit(told, 'other', dict(result='failed', why='other', said='One-time code: ')),
                    pool.submit(told, 'busy', dict(stage='final'), dict(result='failed', why='busy')),
                    pool.submit(told, 'dies', dict(stage='final'), dict(result='failed', why='unsure')),
                    pool.submit(told, 'repeats', dict(refused, why='other', said=''))]
            jobs += [pool.submit(told, 'strict', dict(refused, why=why, said=says), SAYS=says) for says, why in rules.items()]
            for job in jobs:
                job.result()
    finally:
        PASSWD.unlink(missing_ok=True)
        shutil.move(real, PASSWD)
    print('Silent, missing, stricter, busy and unfinished: each is told apart, and none waits for good')


if __name__ == '__main__':
    assert os.getuid() == 0 and Path('/run/.containerenv').exists()
    check_real()
    check_input()
    check_hidden()
    check_cancel()
    check_stand_ins()
