#!/usr/bin/python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""A cancel that arrives just as the helper stops waiting.

Run by store/auth-test as root in its disposable container, never on a real
system: it installs and removes a made-up package many times over.

Another package manager holds the lock, the helper waits, the lock is let go
and the cancel line is closed a chosen moment later. Whatever the moment, the
helper must end in one of two ways and say which:

  status 44, no "committing", the package not installed, dpkg's log untouched
  status 0, "committing" said once, the package installed whole

The moment is moved towards the boundary after every round, later after a
cancel that was taken and earlier after one that came too late, so the rounds
close in on the instant the helper begins.

    cancel-race-test.py HELPER PACKAGE DIGEST ROUNDS
"""
import fcntl
import os
import select
import subprocess
import sys
import time

helper, package, digest, rounds = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4])
DPKG_LOG = '/var/log/dpkg.log'


def installed():
    result = subprocess.run(['dpkg-query', '-W', '-f=${Status}', package], capture_output=True, text=True)
    return result.stdout == 'install ok installed'


def log_size():
    return os.path.getsize(DPKG_LOG) if os.path.exists(DPKG_LOG) else 0


class Words:
    """What the helper has said so far, read as it comes."""

    def __init__(self, stream):
        self.stream, self.text = stream, ''

    def wait_for(self, marker, start=0, limit=30):
        """Reads until a line beginning with the marker appears after `start`. Returns where it ends."""
        end = time.monotonic() + limit
        while time.monotonic() < end:
            at = self.text.find('\n' + marker, start)
            if at >= 0:
                return at + 1 + len(marker)
            if select.select([self.stream], [], [], 0.05)[0]:
                chunk = os.read(self.stream.fileno(), 4096)
                if not chunk:
                    break
                self.text += chunk.decode(errors='replace')
        raise AssertionError('the helper never said %s:\n%s' % (marker, self.text))


def one_round(delay):
    """Returns the helper's status and, if it ran, how long that took from the free lock."""
    assert not installed()
    before = log_size()
    lock = open('/var/lib/dpkg/lock-frontend', 'w')
    fcntl.lockf(lock, fcntl.LOCK_EX)
    cancel_read, cancel_write = os.pipe()
    run = subprocess.Popen([helper, 'packages', 'install-pkg', package, digest],
                           stdin=cancel_read, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
    os.close(cancel_read)
    words = Words(run.stderr)
    waiting = words.wait_for('@@LUMEN_STORE:LOCK:')
    assert '@@LUMEN_STORE:CANCEL:listening' in words.text, words.text
    lock.close()
    # The helper says it is checking again the moment it finds the lock free.
    words.wait_for('@@LUMEN_STORE:STAGE:verifying', waiting)
    freed = time.monotonic()
    if delay is not None:
        time.sleep(delay)
        os.close(cancel_write)
    said = words.text + run.stderr.read().decode(errors='replace')
    status = run.wait()
    if delay is None:
        os.close(cancel_write)
    took = None
    if status == 44:
        assert 'STAGE:committing' not in said, said
        assert 'Stopped before anything was changed' in said, said
        assert not installed(), 'a cancelled run installed the package'
        assert log_size() == before, 'a cancelled run reached dpkg'
    elif status == 0:
        assert said.count('STAGE:committing') == 1, said
        assert installed(), 'a run that began did not finish'
        took = time.monotonic() - freed
        subprocess.run(['dpkg', '--purge', package], check=True, capture_output=True)
    else:
        raise AssertionError('the helper ended with %d:\n%s' % (status, said))
    return status, took


# How long the helper takes from the free lock to its last word, with no cancel.
status, whole = one_round(None)
assert status == 0
low, high = 0.0, whole
taken = late = 0
closest = [None, None]
for number in range(rounds):
    delay = (low + high) / 2
    status, _ = one_round(delay)
    if status == 44:
        taken += 1
        low = delay
        closest[0] = delay
    else:
        late += 1
        high = delay
        closest[1] = delay
    # Start over once the two sides have met, so that every round is a near miss.
    if high - low < 0.0005:
        low, high = max(0.0, low - 0.004), high + 0.004
assert taken and late, 'the race was never run on both sides: %d taken, %d too late' % (taken, late)
print('cancel race: %d rounds, %d cancelled with nothing changed, %d too late and installed whole; '
      'the boundary lies between %.1f ms and %.1f ms after the lock came free'
      % (rounds, taken, late, closest[0] * 1000, closest[1] * 1000))
