# SPDX-License-Identifier: GPL-2.0-or-later
"""Rename the container this runs in through the real systemd-hostnamed. Run by desktop/computer-name-test.

Each mode is one caller. `policy` reads what Ubuntu's rule asks of whoever
renames a computer. `asked` is a person: with nothing to ask them for a
password, then dismissing the prompt, then giving the administrator's
password. `unasked` is an administrator whom sudo lets act without one.
`serial` reveals the serial number, `asked` for a password or not. `root` is
asked nothing, and `unanswered` is a computer whose hostnamed is gone.
"""
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
if not Path('/run/.containerenv').exists() or os.environ.get('LUMEN_HOSTNAME'):
    raise SystemExit('Only in the container of desktop/computer-name-test: this renames the computer it runs on.')

import computer_name
import system_info

HOSTNAME = Path('/etc/hostname')
ACTION = 'org.freedesktop.hostname1.set-static-hostname'
# What the password dialog says is being asked for. login/README.md quotes it.
PROMPT = 'Authentication is required to set the statically configured local hostname, as well as the pretty hostname.'
service = computer_name.ComputerNameService(enabled=True)


def refused(name):
    try:
        service.set(name)
    except computer_name.ComputerNameError as refusal:
        return refusal.kind
    raise AssertionError(f'{name!r} was accepted')


def named(name):
    """The running system, the file a restart reads and the service all agree."""
    assert socket.gethostname() == name, socket.gethostname()
    assert HOSTNAME.read_text() == name + '\n', HOSTNAME.read_text()
    assert service.name() == name, service.name()


class Dialog:
    """polkit's password prompt for this process, answered as a person would."""

    def __init__(self, *answer):
        self.record = Path(tempfile.mkstemp()[1])
        self.agent = subprocess.Popen(['python3', '-I', '/store/test-agent.py', '--process', str(os.getpid()),
                                       '--identity', 'ada', '--record', str(self.record), *answer])
        time.sleep(1.5)

    def asked(self):
        """What polkit asked for and whom it let answer, once for each prompt."""
        self.agent.terminate()
        self.agent.wait()
        subprocess.run(['pkill', '-x', 'pkttyagent'])
        return self.record.read_text().splitlines()


mode = sys.argv[1]
if mode == 'policy':
    # The sheet says changing the name needs an administrator's password. That is Ubuntu's rule, not ours.
    rule = subprocess.run(['pkaction', '--verbose', '--action-id', ACTION], check=True, capture_output=True,
                          text=True).stdout
    implicit = {key.strip(): value.strip() for key, value in
                (line.split(':', 1) for line in rule.splitlines() if line.strip().startswith('implicit'))}
    assert implicit == {'implicit any': 'auth_admin_keep', 'implicit inactive': 'auth_admin_keep',
                        'implicit active': 'auth_admin_keep'}, rule
    print('Ubuntu asks an administrator to authenticate before a computer is renamed')
elif mode == 'asked':
    before, after = sys.argv[2:4]
    assert os.getuid() != 0
    named(before)
    # Nothing can ask this person for a password, as in a session without an authentication agent.
    assert refused(after) == computer_name.NO_AGENT
    named(before)
    # The prompt comes, names what is asked, and is dismissed.
    dialog = Dialog('--dismiss')
    assert refused(after) == computer_name.DENIED
    asked = dialog.asked()
    assert asked == [f'{ACTION} | {PROMPT} | ada'], asked
    named(before)
    # The wrong password is not let through either.
    dialog = Dialog('--password', 'not-the-password')
    assert refused(after) == computer_name.DENIED
    assert len(dialog.asked()) >= 1
    named(before)
    # The administrator's password: asked once, and the computer has its new name at once.
    dialog = Dialog('--password', 'ada-pass')
    assert service.set(after) == after
    asked = dialog.asked()
    assert len(asked) == 1 and asked[0].endswith(' | ada'), asked
    named(after)
    print(f'{os.environ.get("HOME", "").rsplit("/", 1)[-1]}: no way to ask, a dismissed prompt and a wrong password '
          f'change nothing, and the administrator’s password renames the computer {after}')
elif mode == 'unasked':
    before, after = sys.argv[2:4]
    assert os.getuid() != 0
    named(before)
    dialog = Dialog('--dismiss')
    assert service.set(after) == after
    assert dialog.asked() == []
    named(after)
    print(f'an administrator whom sudo asks for no password renames the computer {after} without one')
elif mode == 'root':
    before = sys.argv[2]
    assert os.getuid() == 0
    named(before)
    for name in ('', 'Z16', 'my laptop', '-z16', 'z16-', 'z16.local', 'localhost', 'a' * 64, 'z16\n'):
        assert refused(name) == computer_name.INVALID, name
    named(before)
    assert service.set('z16') == 'z16'
    named('z16')
    # /etc/hosts still has the name the installer wrote, and the computer answers to its new one all the same.
    hosts = Path('/etc/hosts').read_text()
    assert 'maya-laptop' in hosts and 'z16' not in hosts, hosts
    assert socket.getaddrinfo('z16', None), 'the computer does not know itself by its new name'
    assert subprocess.run(['getent', 'hosts', 'z16'], capture_output=True).returncode == 0
    # The longest name a computer can have, and back.
    assert service.set('a' * 63) == 'a' * 63
    named('a' * 63)
    assert service.set('maya-laptop') == 'maya-laptop'
    named('maya-laptop')
    print('root is asked nothing: the computer is renamed at once and for the next start, and knows its new name')
elif mode == 'serial':
    assert os.getuid() != 0
    dialog = Dialog('--password', 'ada-pass')
    assert system_info.reveal_hardware_serial() == 'SAMPLE0001'
    asked = dialog.asked()
    assert len(asked) == (sys.argv[2] == 'asked'), asked
    print(f'the serial number is revealed, and a password was {sys.argv[2]}')
elif mode == 'unanswered':
    assert refused('z16') == computer_name.UNAVAILABLE
    named('maya-laptop')
    print('a computer whose hostname service is gone says the system did not answer')
else:
    raise SystemExit(f'unknown mode {mode}')
