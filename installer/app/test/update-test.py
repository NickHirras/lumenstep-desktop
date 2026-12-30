#!/usr/bin/python3 -B
# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise the installer's update helper against a disposable archive.

Everything is made here and thrown away with the container: two signing keys,
a certificate for localhost, small stand-in packages named lumenstep-installer
and an HTTPS server on the loopback address (disposable_archive.py). The real
APT and dpkg do the work, so what is checked is what a USB drive would do.
Run as root in a container with no network by installer/app/unit-test, with
the helper as the argument. It replaces the archive source and key of the
system it runs in: never run it anywhere else.
"""
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time

sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
import disposable_archive as disposable  # noqa: E402
from disposable_archive import KEYRING, PACKAGE, follow, key, run, serve, silent  # noqa: E402

HELPER = sys.argv[1]
WORK = tempfile.mkdtemp(prefix='update-test-')
REPO = f'{WORK}/repo'
MARK = '/usr/lib/lumenstep/installer/version'
failures = []


def check(condition, what):
    if not condition:
        failures.append(what)
        print(f'FAILED: {what}', file=sys.stderr)


def package(version, depends='', name=PACKAGE):
    """A stand-in package that holds one file with its version in it."""
    root = f'{WORK}/build-{name}-{version}'
    os.makedirs(f'{root}/DEBIAN')
    os.makedirs(root + os.path.dirname(MARK))
    with open(f'{root}{MARK}.{name}' if name != PACKAGE else root + MARK, 'w') as file:
        file.write(version + '\n')
    with open(f'{root}/DEBIAN/control', 'w') as file:
        file.write(f'Package: {name}\nVersion: {version}\nArchitecture: all\nMaintainer: Test <test@localhost>\n'
                   + (f'Depends: {depends}\n' if depends else '') + 'Description: A stand-in for a test\n')
    os.makedirs(f'{WORK}/debs', exist_ok=True)
    deb = f'{WORK}/debs/{name}_{version}_all.deb'
    run('dpkg-deb', '--root-owner-group', '--build', root, deb)
    return deb


def archive(debs, signer=None, tamper=False):
    disposable.archive(REPO, debs, signer, tamper)


def helper(action, request=None, live=True, user=None):
    """Run the helper the way the app does. Returns (status, reports, seconds)."""
    with open(f'{WORK}/cmdline', 'w') as file:
        file.write('BOOT_IMAGE=/live/vmlinuz boot=live quiet\n' if live else 'BOOT_IMAGE=/vmlinuz quiet\n')
    command = [sys.executable, '-IB', f'{WORK}/as-helper.py', f'{WORK}/update', f'{WORK}/cmdline', action]
    if user:
        command = ['setpriv', '--reuid', user, '--regid', user, '--clear-groups', *command]
    started = time.monotonic()
    done = subprocess.run(command, input=json.dumps(request) if request else '', capture_output=True, text=True,
                          env={'PATH': os.environ['PATH'], 'HOME': '/nonexistent'}, umask=0o077)
    reports = [json.loads(line) for line in done.stdout.splitlines() if line.strip()]
    if done.stderr.strip():
        print(done.stderr, file=sys.stderr)
    return done.returncode, reports, time.monotonic() - started


def have():
    return run('dpkg-query', '-W', '-f', '${Version} ${db:Status-Abbrev}', PACKAGE).stdout.strip()


def marked():
    with open(MARK) as file:
        return file.read().strip()


# The helper itself, told where the test keeps the startup words that say
# whether the system runs from a USB drive.
AS_HELPER = '''import importlib.machinery, importlib.util, sys
loader = importlib.machinery.SourceFileLoader('update', sys.argv[1])
module = importlib.util.module_from_spec(importlib.util.spec_from_loader('update', loader))
loader.exec_module(module)
module.CMDLINE = sys.argv[2]
module.main(sys.argv[3:])
'''


def main():
    assert os.geteuid() == 0 and os.path.exists('/run/.containerenv'), 'Only for a disposable container'
    # Where an account with no privileges can read them.
    os.chmod(WORK, 0o755)
    shutil.copyfile(HELPER, f'{WORK}/update')
    with open(f'{WORK}/as-helper.py', 'w') as file:
        file.write(AS_HELPER)
    ours, stranger = key(WORK, 'archive'), key(WORK, 'stranger')
    disposable.trust_key(ours)
    disposable.certificate(WORK)

    old, new, newest = package('1.0-1'), package('1.1-1'), package('1.2-1')
    older = package('0.9-1')
    needy = package('1.3-1', depends='lumenstep-extra')
    extra = package('1.0', name='lumenstep-extra')
    unmet = package('1.4-1', depends='lumenstep-session (>= 99)')
    run('dpkg', '-i', old)
    assert have() == '1.0-1 ii', have()

    archive([new], ours)
    port = serve(REPO, WORK)
    address = f'https://localhost:{port}/'
    follow(address)

    # A valid signature does not extend the life of expired APT metadata.
    disposable.archive(REPO, [new], ours, expired=True)
    status, reports, _ = helper('check')
    check(status == 1 and reports[-1]['event'] == 'failed', f'an expired archive is refused: {reports}')
    status, reports, _ = helper('apply', dict(version='1.1-1'))
    check(status == 1 and reports[-1].get('installer') == 'intact',
          f'an expired archive installs nothing: {reports}')
    check(have() == '1.0-1 ii' and marked() == '1.0-1', 'an expired archive changes nothing')

    # A newer installer, signed by the archive key: offered, to an account
    # with no privileges, and nothing is changed by asking.
    archive([new], ours)
    status, reports, seconds = helper('check', user='65534')
    check(status == 0 and reports == [dict(event='available', version='1.1-1', installed='1.0-1')],
          f'a signed newer installer is offered: {status} {reports}')
    check(have() == '1.0-1 ii' and marked() == '1.0-1', 'checking changes nothing')
    print(f'  a newer installer was found in {seconds:.1f} s')

    # The same installer, or an older one, is nothing to offer.
    for debs, what in (([old], 'the same installer'), ([older], 'an older installer'), ([extra], 'no installer')):
        archive(debs, ours)
        status, reports, _ = helper('check')
        check(status == 0 and [report['event'] for report in reports] == ['current'], f'{what} is not offered: {reports}')

    # One that needs anything else changed or added is not offered either.
    for debs, what in (([needy, extra], 'one that needs another package'), ([unmet], 'one that needs a newer system')):
        archive(debs, ours)
        status, reports, _ = helper('check')
        check(status == 1 and reports == [dict(event='failed', code='unsuitable')], f'{what} is refused: {reports}')
        status, reports, _ = helper('apply', dict(version='1.3-1' if debs[0] == needy else '1.4-1'))
        check(status == 1 and reports[-1] == dict(event='failed', code='unsuitable', installer='intact'),
              f'{what} is not installed: {reports}')
    check(have() == '1.0-1 ii' and marked() == '1.0-1', 'a refused installer changes nothing')
    check(not os.path.exists(MARK + '.lumenstep-extra'), 'no other package was installed')

    # Not signed, or signed by someone else: refused, whatever the source says.
    for signer, extra_line, what in ((None, '', 'an unsigned archive'), (stranger, '', "a stranger's signature"),
                                     (None, 'Trusted: yes\nAllow-Insecure: yes\n', 'an archive that asks to be trusted')):
        archive([new], signer)
        follow(address, extra_line)
        status, reports, _ = helper('check')
        check(status == 1 and reports == [dict(event='failed', code='unsigned')], f'{what} is refused: {reports}')
        status, reports, _ = helper('apply', dict(version='1.1-1'))
        check(status == 1 and reports[-1] == dict(event='failed', code='unsigned', installer='intact'),
              f'{what} installs nothing: {reports}')
        check(have() == '1.0-1 ii' and marked() == '1.0-1', f'{what} changes nothing')
    follow(address)

    # A package that is not the one the signed index describes is never unpacked.
    archive([new], ours, tamper=True)
    status, reports, _ = helper('check')
    check(status == 0 and reports[-1]['event'] == 'available', f'the signed index still offers it: {reports}')
    status, reports, _ = helper('apply', dict(version='1.1-1'))
    check(status == 1 and reports[-1] == dict(event='failed', code='download', installer='intact'),
          f'a changed package is refused: {reports}')
    check(have() == '1.0-1 ii' and marked() == '1.0-1', 'a changed package changes nothing')

    # Only HTTPS, and only with a certificate the system trusts.
    archive([new], ours)
    plain = serve(REPO, WORK, secure=False)
    before = len(disposable.Requests.seen)
    follow(f'http://localhost:{plain}/')
    status, reports, _ = helper('check')
    check(status == 1 and reports == [dict(event='failed', code='not-https')], f'plain HTTP is refused: {reports}')
    check(len(disposable.Requests.seen) == before, 'plain HTTP is never asked')
    follow(f'https://127.0.0.2:{port}/')
    status, reports, _ = helper('check')
    check(status == 1 and reports == [dict(event='failed', code='unreachable')],
          f'a certificate for another name is refused: {reports}')

    # Nobody there, or somebody who never answers: a report within seconds.
    follow('https://localhost:9/')
    status, reports, seconds = helper('check')
    check(status == 1 and reports == [dict(event='failed', code='unreachable')] and seconds < 4,
          f'an archive that is not there fails at once: {reports} in {seconds:.1f} s')
    follow(f'https://localhost:{silent()}/')
    status, reports, seconds = helper('check')
    check(status == 1 and reports[-1]['event'] == 'failed' and seconds < 8,
          f'an archive that never answers is given up on: {reports} in {seconds:.1f} s')
    print(f'  a silent archive was given up on after {seconds:.1f} s')
    follow(address)

    # Updating is for the USB drive, for root, and for the version that was offered.
    status, reports, _ = helper('apply', dict(version='1.1-1'), live=False)
    check(status == 1 and reports == [dict(event='failed', code='not-live', installer='intact')], f'not live: {reports}')
    status, reports, _ = helper('apply', dict(version='1.1-1'), user='65534')
    check(status == 1 and reports == [dict(event='failed', code='not-root', installer='intact')], f'not root: {reports}')
    status, reports, _ = helper('apply', dict(version='1.2-1; rm -rf /'))
    check(status == 1 and reports == [dict(event='failed', code='bad-request', installer='intact')], f'bad: {reports}')
    archive([newest], ours)
    status, reports, _ = helper('apply', dict(version='1.1-1'))
    check(status == 1 and reports == [dict(event='failed', code='changed', installer='intact')],
          f'another version than the one offered is not installed: {reports}')
    check(have() == '1.0-1 ii' and marked() == '1.0-1', 'refusals change nothing')

    # And the update itself: that one package, replaced, and nothing to offer after.
    archive([new, extra], ours)
    status, reports, seconds = helper('apply', dict(version='1.1-1'))
    check(status == 0 and reports == [dict(event='progress', stage='download'), dict(event='progress', stage='install'),
                                      dict(event='updated', version='1.1-1', installed='1.0-1')],
          f'the update is installed: {status} {reports}')
    check(have() == '1.1-1 ii' and marked() == '1.1-1', f'the newer installer is in place: {have()}')
    check(not os.path.exists(MARK + '.lumenstep-extra'), 'only the installer was installed')
    with open('/run/lumenstep-installer/update.log') as log:
        said = log.read()
    # APT fetched it as its own unprivileged account, not as root, even when
    # the helper is started with a mask that would have shut that account out.
    check('lumenstep-installer' in said and 'unsandboxed' not in said, f'the download was sandboxed: {said}')
    print(f'  updated in {seconds:.1f} s')
    status, reports, _ = helper('check')
    check(status == 0 and reports == [dict(event='current', installed='1.1-1')], f'nothing more to offer: {reports}')

    shutil.rmtree(WORK, ignore_errors=True)
    if failures:
        sys.exit(f'{len(failures)} update helper checks failed')
    print('Installer update helper passed')


if __name__ == '__main__':
    main()
