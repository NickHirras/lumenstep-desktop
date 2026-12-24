# SPDX-License-Identifier: GPL-2.0-or-later
"""Other systems for the installer tests to share a drive with.

    media.py windows    Install Windows 11 on a virtual drive, with nobody at
                        the keyboard. Takes about half an hour, once.
    media.py ubuntu     Set up Ubuntu 24.04 on a virtual drive from its cloud
                        image. Takes a few minutes, once.

Each drive is built once and kept below build/iso/media, together with the
firmware settings that start it. Scenarios work on throwaway copies, so a
kept drive never changes. Downloads are checked against a known digest and
kept in ~/.cache/lumenstep/test-media, where `rm -r build` does not reach.

Windows comes from Microsoft's evaluation media, which runs for 90 days from
the day it is installed. Build the drive again when it expires. Ubuntu
publishes each cloud image for some months: when the address below stops
answering, name a newer release and its digest from that release's SHA256SUMS.
"""
import hashlib
import os
import shutil
import subprocess
import sys
import tempfile
import time

sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
import vm  # noqa: E402

MEDIA = os.path.join(vm.BUILD, 'iso', 'media')
HERE = os.path.dirname(os.path.realpath(__file__))
WINDOWS_DRIVE = 'WDC PC SN740 SDDPNQD'
WINDOWS_ACCOUNT = 'Tester'
UBUNTU_DRIVE = 'WD Blue SA510 2.5'
# The Ubuntu drive's computer name shows on its sign-in prompt, and the file
# shows that what was on the drive is still there after it was shared.
UBUNTU_NAME, UBUNTU_ACCOUNT, UBUNTU_PASSWORD = 'otherlinux', 'tester', 'lumentest'
UBUNTU_FILE = ('/var/lumentest-kept', 'LUMENTEST UBUNTU FILE')
# name: (address, SHA-256)
DOWNLOADS = {
    'windows11-enterprise-eval-25h2-x64.iso': (
        'https://software-static.download.prss.microsoft.com/dbazure/888969d5-f34g-4e03-ac9d-1f9786c66749/'
        '26200.6584.250915-1905.25h2_ge_release_svc_refresh_CLIENTENTERPRISEEVAL_OEMRET_x64FRE_en-us.iso',
        'a61adeab895ef5a4db436e0a7011c92a2ff17bb0357f58b13bbc4062e535e7b9'),
    'ubuntu-24.04-server-cloudimg-amd64.img': (
        'https://cloud-images.ubuntu.com/releases/noble/release-20261213/ubuntu-24.04-server-cloudimg-amd64.img',
        'ce8aacfc51dca2628edf87901336f21d0443bb9961d8523e727f33d76c2c77e2'),
}
# First start of the Ubuntu drive: an account that exists only in the test
# machine, the file to look for later, and a complete shutdown. The system
# grows to fill its drive on its own, as it would on a real computer.
UBUNTU_SEED = f'''#cloud-config
hostname: {UBUNTU_NAME}
users:
  - name: {UBUNTU_ACCOUNT}
    lock_passwd: false
    plain_text_passwd: {UBUNTU_PASSWORD}
    sudo: ALL=(ALL) NOPASSWD:ALL
    shell: /bin/bash
ssh_pwauth: false
package_update: false
package_upgrade: false
write_files:
  - path: {UBUNTU_FILE[0]}
    content: |
      {UBUNTU_FILE[1]}
runcmd:
  - [touch, /etc/cloud/cloud-init.disabled]
power_state:
  mode: poweroff
  timeout: 300
'''


def note(text):
    print(f'  {text}', flush=True)


def digest(path):
    total = hashlib.sha256()
    with open(path, 'rb') as file:
        for block in iter(lambda: file.read(1 << 20), b''):
            total.update(block)
    return total.hexdigest()


def fetch(name):
    """A downloaded file below build/, fetched and checked on first use."""
    address, expected = DOWNLOADS[name]
    target = os.path.join(MEDIA, name)
    if os.path.exists(target):
        return target
    cache = os.path.join(os.environ.get('XDG_CACHE_HOME') or os.path.expanduser('~/.cache'),
                         'lumenstep', 'test-media')
    kept = os.path.join(cache, name)
    if not os.path.exists(kept):
        os.makedirs(cache, exist_ok=True)
        note(f'downloading {name}')
        subprocess.run(['curl', '-fsSL', '--retry', '5', '-C', '-', '-o', kept + '.part', address], check=True)
        if digest(kept + '.part') != expected:
            raise vm.Failure(f'{kept}.part is not the file this test was written for')
        os.rename(kept + '.part', kept)
    os.makedirs(MEDIA, exist_ok=True)
    # The same data on a copy-on-write filesystem, a plain copy elsewhere.
    subprocess.run(['cp', '--reflink=auto', kept, target + '.tmp'], check=True)
    os.rename(target + '.tmp', target)
    return target


def disc(path, files, label='LUMENTEST'):
    """Write a disc image holding the given files. files maps a path on the
    disc to its text; Windows gets the line endings its command files need."""
    path = vm.image(path)
    with tempfile.TemporaryDirectory(dir=os.path.dirname(path)) as tree:
        for name, text in files.items():
            target = os.path.join(tree, name)
            os.makedirs(os.path.dirname(target), exist_ok=True)
            if name.endswith('.cmd'):
                text = text.replace('\r\n', '\n').replace('\n', '\r\n')
            with open(target, 'w', newline='') as file:
                file.write(text)
        subprocess.run(['xorriso', '-as', 'mkisofs', '-quiet', '-J', '-r', '-V', label, '-o', path, tree],
                       check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    return path


COMMANDS_RAN = 'LUMENTEST COMMANDS RAN'


def commands(path, script):
    """A disc whose commands the test Windows runs at its next sign-in. It
    says so when it has, below whatever the commands printed."""
    return disc(path, {'lumentest/run.cmd': f'@echo off\n{script.strip()}\necho.\necho   {COMMANDS_RAN}\n'})


def read(name):
    with open(os.path.join(HERE, name)) as file:
        return file.read()


def run_until_off(machine, shots, minutes):
    """Let the machine work until it switches itself off, keeping a recent
    picture of its screen for whoever has to find out why it did not."""
    deadline = time.monotonic() + minutes * 60
    count = 0
    while machine.process.poll() is None:
        if time.monotonic() > deadline:
            raise vm.Failure(f'still running after {minutes} minutes; see {shots}')
        try:
            machine.screenshot(os.path.join(shots, f'{count % 12:02d}.png'))
        except vm.Failure:
            break
        count += 1
        for _ in range(60):
            if machine.process.poll() is not None:
                break
            time.sleep(1)


def windows(rebuild=False):
    """The Windows drive and its firmware settings, installed on first use."""
    drive, state = os.path.join(MEDIA, 'windows.qcow2'), os.path.join(MEDIA, 'windows.fd')
    if os.path.exists(drive) and os.path.exists(state) and not rebuild:
        return drive, state
    for tool in ('xorriso', 'curl'):
        if not shutil.which(tool):
            raise vm.Failure(f'building the Windows drive needs {tool}')
    setup = fetch('windows11-enterprise-eval-25h2-x64.iso')
    work = os.path.join(MEDIA, 'windows-build')
    shutil.rmtree(work, ignore_errors=True)
    os.makedirs(os.path.join(work, 'shots'))
    answers = disc(os.path.join(work, 'answers.iso'), {
        'autounattend.xml': read('windows/autounattend.xml'),
        'lumentest/setup.cmd': read('windows/setup.cmd'),
        'lumentest/agent.cmd': read('windows/agent.cmd'),
    })
    new = vm.create_disk(os.path.join(work, 'drive.qcow2'), '96G')
    note('installing Windows; this takes about half an hour')
    machine = vm.Machine(work, disks=[(new, WINDOWS_DRIVE)], discs=[setup, answers], memory=6144,
                         network='none')
    machine.start()
    try:
        # The setup disc starts only if a key is pressed while it asks. A key
        # pressed after that reaches Setup, where Return means Cancel.
        asking = os.path.join(work, 'shots', 'asking.png')
        machine.wait_text('Press any key', asking, 90)
        for _ in range(4):
            machine.key('ret')
            time.sleep(1.5)
            machine.screenshot(asking)
            if 'press any key' not in ' '.join(vm.ocr(asking).split()).lower():
                break
        # Setup restarts several times. The first sign-in ends by shutting down.
        run_until_off(machine, os.path.join(work, 'shots'), 100)
    finally:
        machine.stop()
    os.rename(new, drive)
    os.rename(machine.vars, state)
    note(f'Windows is installed on {drive}')
    return drive, state


def ubuntu(rebuild=False):
    """The Ubuntu drive and its firmware settings, set up on first use."""
    drive, state = os.path.join(MEDIA, 'ubuntu.qcow2'), os.path.join(MEDIA, 'ubuntu.fd')
    if os.path.exists(drive) and os.path.exists(state) and not rebuild:
        return drive, state
    for tool in ('xorriso', 'curl', 'qemu-img'):
        if not shutil.which(tool):
            raise vm.Failure(f'building the Ubuntu drive needs {tool}')
    published = fetch('ubuntu-24.04-server-cloudimg-amd64.img')
    work = os.path.join(MEDIA, 'ubuntu-build')
    shutil.rmtree(work, ignore_errors=True)
    os.makedirs(os.path.join(work, 'shots'))
    new = vm.image(os.path.join(work, 'drive.qcow2'))
    subprocess.run(['qemu-img', 'convert', '-O', 'qcow2', published, new], check=True)
    subprocess.run(['qemu-img', 'resize', '-q', new, '72G'], check=True)
    seed = disc(os.path.join(work, 'seed.iso'),
                {'user-data': UBUNTU_SEED, 'meta-data': f'instance-id: lumentest\nlocal-hostname: {UBUNTU_NAME}\n'},
                label='cidata')
    note('setting up Ubuntu; this takes a few minutes')
    machine = vm.Machine(work, disks=[(new, UBUNTU_DRIVE)], discs=[seed], memory=2048, network='none')
    machine.start()
    try:
        run_until_off(machine, os.path.join(work, 'shots'), 20)
    finally:
        machine.stop()
    os.rename(new, drive)
    os.rename(machine.vars, state)
    note(f'Ubuntu is set up on {drive}')
    return drive, state


def main(arguments):
    builders = {'windows': windows, 'ubuntu': ubuntu}
    if not arguments or any(name not in builders for name in arguments):
        raise SystemExit(__doc__)
    for name in arguments:
        builders[name](rebuild=True)


if __name__ == '__main__':
    try:
        main(sys.argv[1:])
    except vm.Failure as failure:
        raise SystemExit(f'media: {failure}')
