#!/usr/bin/python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""An installation that was cut off, and the helper that finishes it.

Run by store/auth-test as root in its disposable container, never on a real
system: it cuts installations off with SIGKILL, as a power cut would, and
leaves dpkg's database half-way on purpose.

The packages are those of `store/sample-updates unfinished`. Each case leaves
the package system in a state a person can really meet, and then asks the
helper to put it right the way Store does:

  packages finish            sets up what was left, adds and removes nothing
  packages repair DIGEST     the plan APT makes for what setting up cannot
                             finish, reviewed like any change

    unfinished-test.py HELPER QUICK ARCHIVE

HELPER is the helper as shipped and QUICK one that ends a setup step two
seconds after it was asked to stop, and waits two seconds for a requester
that takes nothing. ARCHIVE is the directory sample-updates made, for its
package files.
"""
import fcntl
import glob
import hashlib
import os
import resource
import select
import signal
import subprocess
import sys
import time

helper, quick, archive = sys.argv[1:4]
DPKG_LOG = '/var/log/dpkg.log'
FRONTEND = '/var/lib/dpkg/lock-frontend'
SAFETY = ['-o', 'APT::Get::AllowUnauthenticated=false', '-o', 'Acquire::AllowInsecureRepositories=false',
          '-o', 'Acquire::AllowDowngradeToInsecureRepositories=false']
SAMPLE = 'lumen-sample-'
FLAGS = [f'/etc/{SAMPLE}{name}' for name in ('hang', 'stubborn', 'prehang', 'brittle', 'leaving')]


def run(*command, check=True):
    result = subprocess.run(command, capture_output=True, text=True)
    assert not check or result.returncode == 0, f'{command}: {result.returncode}\n{result.stdout}{result.stderr}'
    return result


def state(name):
    """dpkg's three letters for a package, or '' if it has never heard of it."""
    return run('dpkg-query', '-W', '-f=${db:Status-Abbrev}', SAMPLE + name, check=False).stdout.strip()


def whole(*names):
    return all(state(name) == 'ii' for name in names)


def journal():
    return sorted(name for name in os.listdir('/var/lib/dpkg/updates') if name.isdigit())


def unfinished():
    """What Store looks at: dpkg's journal, and packages that are not as they were meant to be."""
    listed = run('dpkg-query', '-W', '-f=${db:Status-Abbrev}\t${binary:Package}\n').stdout.splitlines()
    return bool(journal()) or any(line[1] in 'HUFWt' or line[2] == 'R' for line in listed if line[0] != 'u')


def deb(name, version='1.0'):
    return f'{archive}/repo/pool/{SAMPLE}{name}_{version}_all.deb'


def log_size():
    return os.path.getsize(DPKG_LOG) if os.path.exists(DPKG_LOG) else 0


def digest_of(*command):
    """The digest of a simulation's records, as Store works it out."""
    out = run('apt-get', '-s', '--no-show-upgraded', *SAFETY, *command).stdout
    records = ''.join(line + '\n' for line in out.splitlines() if line.startswith(('Inst ', 'Remv ', 'Purg ', 'Conf ')))
    return hashlib.sha256(records.encode()).hexdigest(), records


def repair_plan():
    """The simulation of a repair, as Store asks for it: the packages that are partly there by name, those
    that were being removed with a minus, and the rest left to APT."""
    names = []
    for line in run('dpkg-query', '-W', '-f=${db:Status-Abbrev}\t${binary:Package}\n').stdout.splitlines():
        again = line[2] == 'R'
        leaving = not again and line[0] in 'rp' and line[1] in 'HUFWt'
        if again or leaving or line[1] == 'H':
            names.append(line.split('\t')[1] + ('-' if leaving else ''))
    return digest_of('--fix-broken', *(['--reinstall'] if names else []), 'install', *(['--'] + names if names else []))


def processes(*words):
    found = []
    for entry in os.listdir('/proc'):
        if not entry.isdigit():
            continue
        try:
            with open(f'/proc/{entry}/cmdline', 'rb') as line:
                command = line.read().replace(b'\0', b' ').decode(errors='replace')
        except OSError:
            continue
        if any(word in command for word in words):
            found.append(int(entry))
    return found


def cut_off(*command, during):
    """Starts an installation and ends everything at once while a script of it runs, as a power cut would."""
    job = subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    end = time.monotonic() + 30
    while not processes(during):
        assert time.monotonic() < end and job.poll() is None, f'{command} never reached {during}'
        time.sleep(0.05)
    for pid in [job.pid] + processes('/usr/bin/dpkg ', 'dpkg --', during):
        try:
            os.kill(pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
    job.wait()
    time.sleep(1.2)  # the script's last "sleep 1" has no parent left and goes by itself


class Run:
    """A helper at work, and what it has said so far."""

    def __init__(self, program, *command, line=False, wrapped=False, group='packages', before=None, keep=()):
        self.reading = self.writing = None
        if line:
            self.reading, self.writing = os.pipe()
        words = [program, group, *command]
        if wrapped:  # with a terminal of its own, as from a shell
            words = ['script', '-qec', ' '.join(words), '/dev/null']
        self.process = subprocess.Popen(words, stdin=self.reading if line else subprocess.DEVNULL,
                                        stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                        preexec_fn=before, pass_fds=keep)
        if line:
            os.close(self.reading)
        self.text = ''
        self.started = time.monotonic()

    def read(self, limit):
        if select.select([self.process.stdout], [], [], limit)[0]:
            chunk = os.read(self.process.stdout.fileno(), 65536)
            self.text += chunk.decode(errors='replace')
            return bool(chunk)
        return True

    def wait_for(self, marker, limit=60):
        end = time.monotonic() + limit
        while marker not in self.text:
            assert time.monotonic() < end and self.read(0.05), f'the helper never said {marker}:\n{self.text}'

    def quiet_for(self, seconds):
        """True if the helper is still at work after that long."""
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            if not self.read(0.05):
                return False
        return self.process.poll() is None

    def end(self, limit=180):
        end = time.monotonic() + limit
        while self.read(0.2):
            assert time.monotonic() < end, 'the helper did not end:\n' + self.text
        if self.writing is not None:
            os.close(self.writing)
            self.writing = None
        self.status = self.process.wait()
        return self.status


def finish(expected=0, program=None, **how):
    job = Run(program or helper, 'finish', **how)
    assert job.end() == expected, f'finishing ended with {job.status}, expected {expected}:\n{job.text}'
    return job


def clean(*names):
    for flag in FLAGS:
        if os.path.exists(flag):
            os.unlink(flag)
    run('dpkg', '--configure', '--pending', check=False)
    run('dpkg', '--purge', '--force-remove-reinstreq', *[SAMPLE + name for name in names], check=False)
    assert not unfinished(), run('dpkg', '--audit').stdout


def said(text):
    print('unfinished: ' + text)


def unpacked_and_not_set_up():
    run('dpkg', '--unpack', deb('spare'))
    assert state('spare') == 'iU' and unfinished()
    job = finish()
    assert whole('spare') and not unfinished()
    assert job.text.count('STAGE:committing') == 1 and 'APT_STATUS:processing: configure: lumen-sample-spare' in job.text
    # With nothing left to finish the same action does nothing and says so by its status.
    job = finish()
    assert 'processing:' not in job.text, 'finishing a whole system set something up:\n' + job.text
    clean('spare')
    said('cut off between unpacking and setting up: finished, and a second time changes nothing')


def cut_off_in_a_setup_script():
    open(FLAGS[0], 'w').close()
    cut_off('apt-get', '-y', 'install', SAMPLE + 'onslow', during='lumen-sample-slow.postinst')
    assert state('slow') == 'iF' and state('onslow') == 'iU' and journal(), (state('slow'), state('onslow'), journal())
    os.unlink(FLAGS[0])
    # Any other change is refused with a status of its own, where APT would name a command to type.
    digest, records = digest_of('install', '--', SAMPLE + 'spare')
    assert 'Inst lumen-sample-spare' in records
    before = log_size()
    job = Run(helper, 'install-pkg', SAMPLE + 'spare', digest)
    assert job.end() == 45, f'a change on a system left half-way ended with {job.status}:\n{job.text}'
    assert 'STAGE:committing' not in job.text and 'dpkg --configure' not in job.text and log_size() == before
    assert state('spare') == '' or state('spare')[1] == 'n'
    job = finish(wrapped=True)
    assert whole('slow', 'onslow') and not unfinished(), job.text
    assert job.text.index('configure: lumen-sample-slow') < job.text.index('configure: lumen-sample-onslow')
    # Started from a terminal, the helper still gives a setup script none to ask on.
    with open('/run/lumen-sample-asked') as asked:
        assert asked.read().strip() == 'none', 'a setup script could reach a terminal'
    # The plan reviewed before had the leftovers in it, so it is not the plan any more.
    job = Run(helper, 'install-pkg', SAMPLE + 'spare', digest)
    assert job.end() == 42, job.text
    job = Run(helper, 'install-pkg', SAMPLE + 'spare', digest_of('install', '--', SAMPLE + 'spare')[0])
    assert job.end() == 0 and whole('spare'), job.text
    clean('onslow', 'slow', 'spare')
    said('cut off during a setup script, with a package that needs it: other changes refused with 45, '
         'then finished in order, and no terminal for a script to ask on')


def cancel_while_waiting():
    run('dpkg', '--unpack', deb('spare'))
    before = log_size()
    lock = open(FRONTEND, 'w')
    fcntl.lockf(lock, fcntl.LOCK_EX)
    job = Run(helper, 'finish', line=True)
    job.wait_for('@@LUMEN_STORE:LOCK:%d:' % os.getpid())
    assert '@@LUMEN_STORE:CANCEL:listening' in job.text
    assert job.quiet_for(2.5), 'the helper stopped waiting by itself'
    os.close(job.writing)
    job.writing = None
    assert job.end() == 44 and 'STAGE:committing' not in job.text, job.text
    assert state('spare') == 'iU' and log_size() == before
    lock.close()
    finish(line=True)
    assert whole('spare')
    clean('spare')
    said('another package manager at work: waited, canceled with 44 and nothing changed, then finished')


def a_script_that_fails():
    open(FLAGS[3], 'w').close()
    assert run('apt-get', '-y', 'install', SAMPLE + 'onbrittle', check=False).returncode == 100
    assert state('brittle') == 'iF' and state('onbrittle') == 'iU'
    job = finish(expected=1)
    assert state('brittle') == 'iF' and state('onbrittle') == 'iU', 'a failing setup changed more than it should'
    assert 'lumen-sample-brittle' in job.text
    # What is left would only be set up again. That is no repair, whatever digest is handed over.
    digest, records = repair_plan()
    assert records and 'Inst ' not in records and 'Remv ' not in records, records
    job = Run(helper, 'repair', digest)
    assert job.end() == 42 and 'STAGE:committing' not in job.text, job.text
    os.unlink(FLAGS[3])
    finish()
    assert whole('brittle', 'onbrittle') and not unfinished()
    clean('onbrittle', 'brittle')
    said('a setup script that fails: status 1, the two packages left as they were, no repair offered for it, '
         'and finished once the cause was gone')


def a_step_that_does_not_end():
    open(FLAGS[0], 'w').close()
    run('dpkg', '--unpack', deb('slow'), deb('spare'))
    job = Run(helper, 'finish', line=True)
    job.wait_for('lumen-sample-slow: half-configured')
    assert job.quiet_for(2.5), 'the helper gave up on a slow step by itself'
    dpkg = processes('dpkg --status-fd')
    assert len(dpkg) == 1, dpkg
    os.write(job.writing, b'S')
    job.wait_for('was asked to stop')
    assert job.end() == 1, job.text
    assert 'killed by signal' in job.text or 'Terminated' in job.text, job.text
    # dpkg was not touched: it recorded the failure and set the other package up.
    assert state('slow') == 'iF' and whole('spare') and not journal(), (state('slow'), state('spare'), journal())
    # A line that is closed once the run has begun stops nothing: Store may simply have been closed.
    job = Run(helper, 'finish', line=True)
    job.wait_for('lumen-sample-slow: half-configured')
    os.close(job.writing)
    job.writing = None
    assert job.quiet_for(3), 'closing the line ended a run that had begun'
    os.unlink(FLAGS[0])
    assert job.end() == 0 and whole('slow'), job.text
    clean('slow', 'spare')

    # A step that will not be told is ended after a while, and only it.
    open(FLAGS[1], 'w').close()
    run('dpkg', '--unpack', deb('stubborn'))
    job = Run(quick, 'finish', line=True)
    job.wait_for('lumen-sample-stubborn: half-configured')
    time.sleep(0.5)
    asked = time.monotonic()
    os.write(job.writing, b'S')
    assert job.end() == 1 and 'Killed' in job.text, job.text
    took = time.monotonic() - asked
    assert 1.5 < took < 8, 'a step that ignored the request ended after %.1f s' % took
    assert state('stubborn') == 'iF' and not journal()
    assert not processes('lumen-sample-stubborn.postinst'), 'a stopped step is still running'
    os.unlink(FLAGS[1])
    finish()
    assert whole('stubborn')
    clean('stubborn')
    said('a setup step that does not end: stopped when asked, dpkg left alone and the other package set up; '
         'a closed line stops nothing; a step that ignores the request ended after %.1f s' % took)


def what_a_caller_hands_over():
    """Signals it blocks or ignores and a file it left open are the caller's to choose, and go no further."""
    def odd():
        for ignored in (signal.SIGCHLD, signal.SIGTERM, signal.SIGALRM):
            signal.signal(ignored, signal.SIG_IGN)
        signal.pthread_sigmask(signal.SIG_BLOCK, {signal.SIGALRM, signal.SIGTERM, signal.SIGCHLD})

    def signals(pid, row):
        for line in open(f'/proc/{pid}/status'):
            if line.startswith(row + ':'):
                return int(line.split()[1], 16)

    open(FLAGS[0], 'w').close()
    run('dpkg', '--unpack', deb('slow'))
    left_open = os.open('/etc/hostname', os.O_RDONLY)
    job = Run(helper, 'finish', line=True, before=odd, keep=(left_open,))
    os.close(left_open)
    job.wait_for('lumen-sample-slow: half-configured')
    while not processes('lumen-sample-slow.postinst'):
        time.sleep(0.05)
    chosen = sum(1 << (number - 1) for number in (signal.SIGCHLD, signal.SIGTERM, signal.SIGALRM))
    for pid in processes('dpkg --status-fd', 'lumen-sample-slow.postinst'):
        assert not signals(pid, 'SigBlk') & chosen and not signals(pid, 'SigIgn') & chosen, \
            'process %d inherited the caller\'s signals' % pid
        held = [os.readlink(f'/proc/{pid}/fd/{fd}') for fd in os.listdir(f'/proc/{pid}/fd')]
        assert '/etc/hostname' not in held, 'process %d has the caller\'s file open: %s' % (pid, held)
    os.write(job.writing, b'S')
    job.wait_for('was asked to stop')
    assert job.end(limit=8) == 1 and 'Terminated' in job.text, job.text
    assert state('slow') == 'iF' and not journal()
    os.unlink(FLAGS[0])
    finish()
    assert whole('slow')
    clean('slow')
    said('signals the caller blocked or ignored and a file it left open: not passed on to dpkg or to a script, '
         'statuses still read, and a step still ended when asked')


# Store as it starts the helper: it reads both of the helper's files, and
# here it closes them and is ended once the helper has said the word.
REQUESTER = '''
import os, signal, subprocess, sys
job = subprocess.Popen(sys.argv[2:], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
heard = b''
while sys.argv[1].encode() not in heard:
    more = os.read(job.stderr.fileno(), 4096)
    if not more:
        sys.exit('the helper ended before it said ' + sys.argv[1])
    heard += more
job.stdout.close()
job.stderr.close()
os.kill(os.getpid(), signal.SIGKILL)
'''


def the_requester_goes_away():
    """Store is closed, or ended, in the middle of a run. The run goes on to its end."""
    open(FLAGS[0], 'w').close()
    run('dpkg', '--unpack', deb('slow'), deb('onslow'))
    command = [helper, 'packages', 'finish']
    requester = subprocess.Popen([sys.executable, '-c', REQUESTER, 'lumen-sample-slow: half-configured', *command])
    assert requester.wait(60) == -signal.SIGKILL, requester.returncode
    time.sleep(0.5)
    at_work = len(processes(' '.join(command)))
    assert at_work, 'the helper ended with its requester'
    # What follows is said to nobody: the end of this step, and the whole of the next package.
    os.unlink(FLAGS[0])
    end = time.monotonic() + 60
    while processes(' '.join(command)):
        assert time.monotonic() < end, 'the helper did not end once its run had'
        time.sleep(0.1)
    assert whole('slow', 'onslow') and not unfinished(), \
        'the run ended with its requester: %s %s\n%s' % (state('slow'), state('onslow'), run('dpkg', '--audit').stdout)
    clean('onslow', 'slow')
    said('the requester closed both of the helper\'s files and was ended in the middle of a run: '
         'the run went on, both packages were set up and the helper ended by itself')


def a_requester_that_does_not_read():
    """A refresh of the lists needs no password and holds the lists' lock while APT speaks. A caller hands
    over a pipe that is full and that nobody reads."""
    reading, writing = os.pipe()
    os.set_blocking(writing, False)
    try:
        while True:
            os.write(writing, b'.' * 4096)
    except BlockingIOError:
        pass
    os.set_blocking(writing, True)  # as Store's would be: whoever writes to it now waits
    started = time.monotonic()
    job = subprocess.Popen([quick, 'catalog', 'refresh'], stdin=subprocess.DEVNULL, stdout=writing, stderr=writing)
    try:
        status = job.wait(40)
    except subprocess.TimeoutExpired:
        raise AssertionError('a refresh waits for a requester that does not read, with the lock of the lists')
    took = time.monotonic() - started
    assert 0 <= status < 126, 'the refresh ended with %d' % status
    assert took > 1.5, 'the helper did not wait for its requester at all (%.1f s)' % took
    with open('/var/lib/apt/lists/lock', 'w') as lock:
        fcntl.lockf(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    assert os.get_blocking(writing), 'the helper changed how the requester\'s file behaves'
    os.close(writing)
    os.close(reading)
    said('a refresh of the lists for a requester whose pipe is full and never read: waited for it once, '
         'then went on unheard and ended after %.1f s with the lock of the lists free' % took)


def timers_running():
    for timer in (signal.ITIMER_REAL, signal.ITIMER_VIRTUAL, signal.ITIMER_PROF):
        signal.setitimer(timer, 1)


def small_limits():
    for which, value in ((resource.RLIMIT_FSIZE, 0), (resource.RLIMIT_CPU, 1), (resource.RLIMIT_NOFILE, 16)):
        resource.setrlimit(which, (value, resource.getrlimit(which)[1]))


def a_whole_run_for(before):
    """A run from a caller that did `before` to itself first. What it did must stop at the helper."""
    def limit(pid, name):
        for line in open(f'/proc/{pid}/limits'):
            if line.startswith(name):
                return line[len(name):].split()[0]

    open(FLAGS[0], 'w').close()
    run('dpkg', '--unpack', deb('slow'), deb('onslow'))
    job = Run(helper, 'finish', before=before)
    job.wait_for('lumen-sample-slow: half-configured')
    while not processes('lumen-sample-slow.postinst'):
        assert job.read(0.05), 'the run ended before its setup step:\n' + job.text
    for pid in processes('dpkg --status-fd', 'lumen-sample-slow.postinst'):
        found = [limit(pid, name) for name in ('Max file size', 'Max cpu time', 'Max open files')]
        assert found[:2] == ['unlimited', 'unlimited'] and int(found[2]) >= 1024, \
            'process %d inherited the caller\'s limits: %s' % (pid, found)
    assert job.quiet_for(2.5), 'a timer the caller had running ended the helper:\n' + job.text
    os.unlink(FLAGS[0])
    assert job.end() == 0 and whole('slow', 'onslow') and not unfinished(), \
        'status %s, %s %s\n%s' % (job.status, state('slow'), state('onslow'), job.text)
    clean('onslow', 'slow')


def what_a_caller_limits():
    def both():
        small_limits()
        timers_running()

    for before in (timers_running, small_limits, both):
        a_whole_run_for(before)
    said('a caller with no file size to write, a second of processor time, sixteen open files and three timers '
         'running: none of it reached dpkg or a script, and the run was whole')


def cut_off_while_finishing():
    open(FLAGS[0], 'w').close()
    run('dpkg', '--unpack', deb('slow'), deb('onslow'))
    job = Run(helper, 'finish')
    job.wait_for('lumen-sample-slow: half-configured')
    while not processes('lumen-sample-slow.postinst'):
        time.sleep(0.05)
    for pid in processes('dpkg --status-fd', 'lumen-sample-slow.postinst'):
        os.kill(pid, signal.SIGKILL)
    job.end()
    time.sleep(1.2)
    os.unlink(FLAGS[0])
    assert state('slow') == 'iF' and unfinished(), 'cutting the repair off left nothing to offer again'
    finish()
    assert whole('slow', 'onslow') and not unfinished()
    clean('onslow', 'slow')
    said('the finishing itself cut off: offered again, and finished')


def cut_off_while_unpacking(update):
    if update:
        run('apt-get', '-y', 'install', SAMPLE + 'pre=1.0')
    open(FLAGS[2], 'w').close()
    cut_off('apt-get', '-y', 'install', SAMPLE + 'pre', during='preinst')
    os.unlink(FLAGS[2])
    assert state('pre') == 'iHR' and unfinished(), state('pre')
    # Setting up cannot finish a package whose files are only partly there. It clears the journal and says so.
    finish()
    assert state('pre') == 'iHR' and not journal()
    digest, records = repair_plan()
    assert records.startswith('Inst lumen-sample-pre '), records
    before = log_size()
    for why, wrong in (('nothing reviewed', '0' * 64), ('another plan', digest_of('install', '--', SAMPLE + 'spare')[0]),
                       ('a repair that names nothing', digest_of('--fix-broken', 'install')[0])):
        job = Run(helper, 'repair', wrong)
        assert job.end() == 42 and 'STAGE:committing' not in job.text, f'a repair with {why} ended with {job.status}:\n{job.text}'
    assert state('pre') == 'iHR' and log_size() == before
    job = Run(helper, 'repair', digest)
    assert job.end() == 0 and whole('pre') and not unfinished(), job.text
    clean('pre')
    said('cut off while %s was unpacked: setting up leaves it, the reviewed repair installs it again, '
         'and three other digests are refused' % ('an update' if update else 'a new package'))


def no_source_has_it():
    open(FLAGS[2], 'w').close()
    cut_off('dpkg', '-i', deb('pre', '2.0'), during='preinst')
    os.unlink(FLAGS[2])
    sources = glob.glob('/etc/apt/sources.list.d/*')
    for path in sources:
        os.rename(path, path + '.away')
    try:
        run('apt-get', 'update')
        finish()
        assert state('pre') == 'iHR'
        # APT refuses everything now, and there is no plan to review.
        plan = run('apt-get', '-s', '--fix-broken', '--reinstall', 'install', '--', SAMPLE + 'pre', check=False)
        assert plan.returncode == 100 and "can't find an archive" in plan.stderr, plan.stderr
        # The way out that needs no terminal: the file it came from, opened in Store. APT takes it for
        # installed already, so Store and the helper both ask for it to be installed again.
        assert not digest_of('install', '--', deb('pre', '2.0'))[1]
        digest, records = digest_of('--reinstall', 'install', '--', deb('pre', '2.0'))
        assert records.startswith('Inst lumen-sample-pre [2.0] (2.0 '), records
        with open(deb('pre', '2.0'), 'rb') as package:
            file_digest = hashlib.sha256(package.read()).hexdigest()
        job = Run(helper, 'install-deb', deb('pre', '2.0'), file_digest, digest, group='sources')
        assert job.end() == 0 and whole('pre') and not unfinished(), job.text
    finally:
        for path in sources:
            os.rename(path + '.away', path)
        run('apt-get', 'update')
    clean('pre')
    said('partly installed and no source has it: no repair to review, and its package file installs it again')


def a_missing_dependency():
    assert run('dpkg', '-i', deb('needs'), check=False).returncode == 1
    assert state('needs') == 'iU' and state('spare') in ('', 'un')
    finish(expected=1)
    assert state('needs') == 'iU'
    digest, records = repair_plan()
    assert 'Inst lumen-sample-spare' in records and 'Remv ' not in records, records
    job = Run(helper, 'repair', digest)
    assert job.end() == 0 and whole('needs', 'spare') and not unfinished(), job.text
    clean('needs', 'spare')
    said('a package that needs one that is not there: setting up fails, the reviewed repair installs what it needs')


def a_removal_cut_off():
    run('apt-get', '-y', 'install', SAMPLE + 'leaving')
    open(FLAGS[4], 'w').close()
    cut_off('apt-get', '-y', 'remove', SAMPLE + 'leaving', during='lumen-sample-leaving.prerm')
    os.unlink(FLAGS[4])
    assert state('leaving') == 'rF' and unfinished(), state('leaving')
    # Setting up does not touch a package that was on its way out.
    finish()
    assert state('leaving') == 'rF' and not journal() and unfinished()
    digest, records = repair_plan()
    assert records.startswith('Remv lumen-sample-leaving ') and 'Inst ' not in records, records
    job = Run(helper, 'repair', digest_of('--fix-broken', 'install')[0])
    assert job.end() == 42 and state('leaving') == 'rF', job.text
    job = Run(helper, 'repair', digest)
    assert job.end() == 0 and state('leaving') in ('', 'un', 'rc') and not unfinished(), job.text
    clean('leaving')
    said('a removal cut off: setting up leaves it, and the reviewed repair finishes the removal')


def a_configuration_file_question():
    run('apt-get', '-y', 'install', SAMPLE + 'conf=1.0')
    path = '/etc/lumen-sample-conf.conf'
    with open(path, 'w') as conf:
        conf.write('setting=mine\n')
    run('dpkg', '--unpack', deb('conf', '2.0'))
    job = finish()
    assert whole('conf') and open(path).read() == 'setting=mine\n', job.text
    assert open(path + '.dpkg-dist').read() == 'setting=2.0\n'
    # The same answer when APT runs dpkg for an ordinary change.
    clean('conf')
    run('apt-get', '-y', 'install', SAMPLE + 'conf=1.0')
    with open(path, 'w') as conf:
        conf.write('setting=mine\n')
    digest, records = digest_of('--only-upgrade', 'install', '--', SAMPLE + 'conf')
    assert 'Inst lumen-sample-conf [1.0] (2.0' in records, records
    job = Run(helper, 'upgrade-pkg', SAMPLE + 'conf', digest)
    assert job.end() == 0 and whole('conf') and open(path).read() == 'setting=mine\n', job.text
    clean('conf')
    said('a question about a changed configuration file: not asked, the file kept and the new one left beside it, '
         'when finishing and in an ordinary update')


assert not unfinished(), 'the container did not start whole:\n' + run('dpkg', '--audit').stdout
# The check that no script finds a terminal is only worth something where there is one to find.
assert run('script', '-qec', "sh -c '(: </dev/tty) && echo has-terminal'", '/dev/null').stdout.strip() == 'has-terminal'
unpacked_and_not_set_up()
cut_off_in_a_setup_script()
cancel_while_waiting()
a_script_that_fails()
a_step_that_does_not_end()
what_a_caller_hands_over()
what_a_caller_limits()
the_requester_goes_away()
a_requester_that_does_not_read()
cut_off_while_finishing()
cut_off_while_unpacking(update=False)
cut_off_while_unpacking(update=True)
no_source_has_it()
a_missing_dependency()
a_removal_cut_off()
a_configuration_file_question()
assert not unfinished()
