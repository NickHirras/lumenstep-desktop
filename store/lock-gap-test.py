#!/usr/bin/python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Other package managers between the helper's last comparison and its run.

Run by store/auth-test as root in its disposable container, never on a real
system: it installs and removes made-up packages and takes the package
system's locks.

The helper waits until no package manager is at work, then takes the locks
itself, compares the reviewed plan with them held and becomes APT without
letting go. These helpers are built to pause before they take the locks and
again before they begin, so that another program can be put exactly there:

  a lock taken in the first pause    the helper goes back to waiting, changes
                                     nothing meanwhile, and runs whole after
  a change made in the first pause   status 42, and the helper changes nothing
  anything tried in the second       refused: the locks are held from before
                                     the comparison until dpkg has finished
  a lock free whenever it asks and   status 43 once the helper's limit is over
  taken whenever it reaches for it
  a cancel line that reports errors  status 44 at once, and no spinning

    lock-gap-test.py HELPER PAUSING SHORT PACKAGE DIGEST OTHER

HELPER is the helper as shipped, PAUSING one that pauses 1.5 s at both places
and SHORT one that also gives up after 6 s. PACKAGE is not installed and
DIGEST names the plan that installs it. OTHER is another package that is not
installed.
"""
import fcntl
import os
import select
import struct
import subprocess
import sys
import threading
import time

helper, pausing, short, package, digest, other = sys.argv[1:7]
DPKG_LOG = '/var/log/dpkg.log'
FRONTEND, INNER, LISTS = '/var/lib/dpkg/lock-frontend', '/var/lib/dpkg/lock', '/var/lib/apt/lists/lock'
PAUSE = 1.5


def installed(name=package):
    result = subprocess.run(['dpkg-query', '-W', '-f=${Status}', name], capture_output=True, text=True)
    return result.stdout == 'install ok installed'


def purge(name=package):
    subprocess.run(['dpkg', '--purge', name], check=True, capture_output=True)


def log_size():
    return os.path.getsize(DPKG_LOG) if os.path.exists(DPKG_LOG) else 0


def holder(path):
    """The process that holds the lock on `path`, or 0."""
    with open(path, 'rb') as lock:
        asked = struct.pack('hhqqi4x', fcntl.F_WRLCK, os.SEEK_SET, 0, 0, 0)
        kind, _, _, _, pid = struct.unpack('hhqqi4x', fcntl.fcntl(lock, fcntl.F_GETLK, asked))
    return 0 if kind == fcntl.F_UNLCK else pid


def name_of(pid):
    try:
        with open('/proc/%d/comm' % pid) as comm:
            return comm.read().strip()
    except OSError:
        return ''


class Run:
    """A helper at work on the plan, and what it has said so far."""

    def __init__(self, program, cancel=None):
        self.started = time.monotonic()
        self.process = subprocess.Popen([program, 'packages', 'install-pkg', package, digest],
                                        stdin=subprocess.DEVNULL if cancel is None else cancel,
                                        stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
        self.text = ''

    def read(self, limit):
        if select.select([self.process.stderr], [], [], limit)[0]:
            chunk = os.read(self.process.stderr.fileno(), 65536)
            self.text += chunk.decode(errors='replace')
            return bool(chunk)
        return True

    def wait_for(self, marker, limit=40):
        end = time.monotonic() + limit
        while marker not in self.text:
            assert time.monotonic() < end and self.read(0.05), 'the helper never said %s:\n%s' % (marker, self.text)

    def said_within(self, marker, seconds):
        """Listens for that long. True if the marker was said."""
        end = time.monotonic() + seconds
        while time.monotonic() < end and marker not in self.text:
            self.read(0.05)
        return marker in self.text

    def end(self, limit=120):
        end = time.monotonic() + limit
        while self.read(0.2):
            assert time.monotonic() < end, 'the helper did not end:\n' + self.text
        self.status = self.process.wait()
        self.took = time.monotonic() - self.started
        return self.status


def taken_in_the_gap(path, what):
    """Another program takes a lock after the helper found them free and before it takes them itself."""
    assert not installed()
    before = log_size()
    run = Run(pausing)
    time.sleep(PAUSE / 3)
    assert holder(FRONTEND) == 0, 'the helper took the lock before its pause'
    lock = open(path, 'w')
    fcntl.lockf(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    # It finds the lock taken, says who has it and waits. Nothing is begun.
    run.wait_for('@@LUMEN_STORE:LOCK:%d:' % os.getpid())
    assert not run.said_within('STAGE:committing', 3), 'the helper began under %s:\n%s' % (what, run.text)
    assert log_size() == before and not installed(), 'the helper reached dpkg under ' + what
    lock.close()
    assert run.end() == 0, 'after %s was let go the helper ended with %d:\n%s' % (what, run.status, run.text)
    assert run.text.count('STAGE:committing') == 1, run.text
    assert run.text.index('STAGE:verifying') < run.text.index('STAGE:committing'), run.text
    assert installed(), 'the run that began did not finish'
    purge()
    print('lock gap: %s taken in the gap: the helper waited again and then ran whole' % what)


def changed_in_the_gap():
    """Another package manager starts and finishes in the gap, and the plan is no longer the reviewed one."""
    assert not installed()
    run = Run(pausing)
    time.sleep(PAUSE / 5)
    subprocess.run(['apt-get', '-qq', '-y', 'install', package], check=True, capture_output=True)
    theirs = log_size()
    assert run.end() == 42, 'a system changed in the gap ended with %d:\n%s' % (run.status, run.text)
    assert 'STAGE:committing' not in run.text, run.text
    assert log_size() == theirs, 'the helper reached dpkg with a plan nobody reviewed'
    purge()
    print('lock gap: a change made in the gap: status 42 and nothing changed by the helper')


def shut_out():
    """With the helper's locks held, nobody gets in, and the lock is never let go on the way to dpkg."""
    assert not installed() and not installed(other)
    before = log_size()
    run = Run(pausing)
    end = time.monotonic() + 30
    while not holder(FRONTEND):
        assert time.monotonic() < end, 'the helper never took the lock:\n' + run.text
        time.sleep(0.01)
    owner = holder(FRONTEND)
    time.sleep(0.05)
    assert owner != run.process.pid and holder(LISTS) == owner, 'the locks are not held by one process of the helper'
    assert 'STAGE:committing' not in run.text and log_size() == before

    # Watch both locks from here until dpkg is at work: one owner throughout.
    breaks, watching = [], True

    def watch():
        while watching:
            for path in (FRONTEND, LISTS):
                now = holder(path)
                if now != owner:
                    breaks.append((time.monotonic(), path, now))
            time.sleep(0.002)
    watcher = threading.Thread(target=watch)
    watcher.start()
    try:
        # What other package managers do, each refused with nothing changed.
        for path in (FRONTEND, LISTS):
            with open(path, 'w') as lock:
                try:
                    fcntl.lockf(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                    raise AssertionError('%s could be taken under the helper' % path)
                except OSError:
                    pass
        install = subprocess.run(['apt-get', '-y', '-o', 'DPkg::Lock::Timeout=0', 'install', other],
                                 capture_output=True, text=True)
        assert install.returncode == 100 and 'lock-frontend' in install.stderr, install.stderr
        refresh = subprocess.run(['apt-get', 'update'], capture_output=True, text=True)
        assert refresh.returncode == 100 and 'lists' in refresh.stderr, refresh.stderr
        assert not installed(other)
        # A simulation as root needs no lock, so the helper's own comparison is not in its own way.
        look = subprocess.run(['apt-get', '-s', 'install', other], capture_output=True, text=True)
        assert look.returncode == 0, look.stdout + look.stderr
        run.wait_for('STAGE:committing')
        while log_size() == before and run.process.poll() is None:
            time.sleep(0.005)
        reached, became = time.monotonic(), name_of(owner)
    finally:
        watching = False
        watcher.join()
    breaks = [(path, now) for at, path, now in breaks if at < reached]
    assert not breaks, 'a lock changed hands or was let go before dpkg was at work: %r' % breaks
    assert became == 'apt-get', 'the process that held the locks became %r, not APT' % became
    assert run.end() == 0, run.text
    assert installed() and not installed(other)
    assert holder(FRONTEND) == 0 and holder(LISTS) == 0, 'a lock was left behind'
    purge()
    print('lock gap: during the comparison and the run: other package managers refused, '
          'one owner of both locks from before the comparison into dpkg')


def attempting(pid):
    """True while the helper started as `pid` has a process for an attempt. The process that was started only
    passes on what the work says. The work is its child, and each attempt is a child of that."""
    parents = {}
    for entry in os.listdir('/proc'):
        if entry.isdigit():
            try:
                with open('/proc/%s/stat' % entry) as stat:
                    parents[int(entry)] = int(stat.read().rsplit(')', 1)[1].split()[1])
            except (OSError, IndexError, ValueError):
                continue
    return any(parents.get(parent) == pid for parent in parents.values())


def keeps_coming_back():
    """A lock that is free whenever the helper asks and taken whenever it reaches for it."""
    assert not installed()
    before = log_size()
    run = Run(short)
    going, reaches = True, []

    def flap():
        # The helper's other process is there from the moment the lock was seen
        # free. Take the lock while it pauses, and let go once it has left.
        while going:
            if attempting(run.process.pid):
                with open(FRONTEND, 'w') as lock:
                    fcntl.lockf(lock, fcntl.LOCK_EX)
                    reaches.append(time.monotonic())
                    while going and attempting(run.process.pid):
                        time.sleep(0.02)
            time.sleep(0.02)
    flapper = threading.Thread(target=flap)
    flapper.start()
    try:
        status = run.end(60)
    finally:
        going = False
        flapper.join()
    assert status == 43, 'a lock that kept coming back ended with %d:\n%s' % (status, run.text)
    assert 'STAGE:committing' not in run.text and 'Nothing was changed.' in run.text, run.text
    assert len(reaches) >= 2, 'the helper reached for the lock %d times, so this showed nothing' % len(reaches)
    assert run.took < 6 + 2 + PAUSE + 2, 'the helper stayed %.1f s with a limit of 6' % run.took
    assert log_size() == before and not installed()
    print('lock gap: a lock free when asked about and taken when reached for, %d times: status 43 after %.1f s '
          'with a limit of 6' % (len(reaches), run.took))


def broken_cancel_line(held):
    """The writing end of a pipe nobody reads says "error" for ever. That is a cancel, not something to wait on."""
    assert not installed()
    before = log_size()
    lock = None
    if held:
        lock = open(FRONTEND, 'w')
        fcntl.lockf(lock, fcntl.LOCK_EX)
    reading, writing = os.pipe()
    os.close(reading)
    run = Run(helper, cancel=writing)
    os.close(writing)
    status = run.end(20)
    if lock:
        lock.close()
    assert status == 44, 'a cancel line that reports an error ended with %d:\n%s' % (status, run.text)
    assert 'Stopped before anything was changed' in run.text and 'STAGE:committing' not in run.text, run.text
    assert run.took < 2, 'the helper took %.1f s to notice' % run.took
    assert log_size() == before and not installed()


taken_in_the_gap(FRONTEND, "the lock every package manager takes")
taken_in_the_gap(LISTS, "the lock of the software lists")
taken_in_the_gap(INNER, "dpkg's own lock")
changed_in_the_gap()
shut_out()
keeps_coming_back()
broken_cancel_line(True)
broken_cancel_line(False)
print('lock gap: a cancel line that reports an error: status 44 at once, with and without a wait')
