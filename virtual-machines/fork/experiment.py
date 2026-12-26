#!/usr/bin/python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Two diskless KVM guests inside the disposable ISO test machine only."""
from contextlib import ExitStack
import json
import os
from pathlib import Path
import re
import shutil
import socket
import subprocess
import time

SHARE = Path('/run/lumentest')
TOP = Path('/run/fork-volume')
PARTS = {'root': Path('/'), 'home': Path('/home')}


def run(*args):
    subprocess.run(args, check=True)


def snapshot(stack, source, name, readonly=False):
    dest = TOP / name
    run('btrfs', 'subvolume', 'snapshot', *(['-r'] if readonly else []), source, dest)
    stack.callback(run, 'btrfs', 'subvolume', 'delete', dest)
    return dest


def stop(process):
    process.terminate()
    try:
        process.wait(timeout=5)
    except subprocess.TimeoutExpired:
        process.kill()
        process.wait()


def launch(stack, log, *args):
    process = subprocess.Popen(args, stdout=log, stderr=subprocess.STDOUT)
    stack.callback(stop, process)
    return process


def wait_for(process, condition, description, timeout=120):
    deadline = time.monotonic() + timeout
    while not condition():
        if process.poll() is not None or time.monotonic() > deadline:
            raise RuntimeError(f'Failed waiting for {description}')
        time.sleep(.1)


def configure(root, name):
    # Before either export starts, replace the source machine's mount table and identity.
    (root / 'etc/fstab').write_text('fork-home /home virtiofs defaults 0 0\n')
    (root / 'etc/machine-id').write_text('')
    (root / 'etc/hostname').write_text(name + '\n')
    (root / 'etc/hosts').write_text(f'127.0.0.1 localhost\n127.0.1.1 {name}\n')
    shutil.copyfile(SHARE / 'probe', root / 'opt/probe')
    unit = root / 'etc/systemd/system/experiment.service'
    (unit.parent / 'multi-user.target.wants' / unit.name).symlink_to('../' + unit.name)
    unit.write_text("""[Unit]
After=local-fs.target
[Service]
ExecStart=/bin/bash /opt/probe
StandardOutput=tty
StandardError=tty
TTYPath=/dev/ttyS0
""")


class Fork:
    def __init__(self, stack, name, base):
        self.name = name
        self.work = Path('/run') / name
        self.work.mkdir(mode=0o700)
        stack.callback(shutil.rmtree, self.work)
        shutil.chown(self.work, user='tester')
        self.serial = self.work / 'serial'
        self.serial.touch()
        shutil.chown(self.serial, user='tester')
        stack.callback(shutil.copyfile, self.serial, SHARE / f'{name}.serial')
        copies = {part: snapshot(stack, path, f'{name}-{part}') for part, path in base.items()}
        configure(copies['root'], name)
        log = stack.enter_context((SHARE / f'{name}.log').open('w'))
        devices = []
        for part, path in copies.items():
            sock = self.work / part
            daemon = launch(stack, log, '/usr/libexec/virtiofsd', '--shared-dir', path,
                            '--socket-path', sock, '--socket-group', 'kvm', '--posix-acl')
            wait_for(daemon, sock.exists, sock, 10)
            devices += ['-chardev', f'socket,id={part},path={sock}',
                        '-device', f'vhost-user-fs-pci,chardev={part},tag=fork-{part}']
        self.process = launch(
            stack, log, 'setpriv', '--reuid=tester', '--regid=tester', '--init-groups',
            'env', 'HOME=/home/tester', 'XDG_RUNTIME_DIR=/run/user/1000', 'WAYLAND_DISPLAY=wayland-0',
            'GDK_BACKEND=wayland', 'qemu-system-x86_64', '-name', name, '-nodefaults', '-no-user-config',
            '-machine', 'q35,accel=kvm,memory-backend=ram', '-cpu', 'host', '-smp', '2',
            '-object', 'memory-backend-memfd,id=ram,size=2048M,share=on', '-m', '2048',
            '-nic', 'none', '-display', 'gtk,show-menubar=off', '-device', 'virtio-vga,xres=1280,yres=800',
            '-device', 'virtio-rng-pci', '-device', 'qemu-xhci', '-device', 'usb-kbd',
            '-device', 'usb-tablet', '-kernel', f'/boot/vmlinuz-{os.uname().release}',
            '-initrd', '/run/fork-initrd', '-append',
            'quiet boot=fork root=fork-root rw noresume console=tty0 console=ttyS0 '
            'systemd.mask=serial-getty@ttyS0.service',
            '-serial', f'file:{self.serial}', '-serial', f'unix:{self.work}/go,server=on,wait=off',
            '-qmp', f'unix:{self.work}/control,server=on,wait=off', *devices)

    def expect(self, marker):
        def found():
            text = self.serial.read_text(errors='replace')
            if 'FAIL at' in text or 'Kernel panic' in text:
                raise RuntimeError(f'{self.name} failed inside guest')
            return re.search(rf'^{marker} {self.name}(?: ([0-9a-f]{{32}}))?$', text, re.MULTILINE)
        wait_for(self.process, found, f'{self.name} {marker}')
        print(marker, self.name, flush=True)
        return found().group(1)

    def go(self):
        with socket.socket(socket.AF_UNIX) as channel:
            channel.connect(str(self.work / 'go'))
            channel.sendall(b'go\n')

    def capture(self):
        with socket.socket(socket.AF_UNIX) as channel:
            channel.settimeout(10)
            channel.connect(str(self.work / 'control'))
            with channel.makefile('rb') as stream:
                json.loads(stream.readline())
                for request in [{'execute': 'qmp_capabilities'}, {'execute': 'screendump',
                                 'arguments': {'filename': str(self.work / 'screen.png'), 'format': 'png'}}]:
                    channel.sendall(json.dumps(request).encode() + b'\n')
                    reply = json.loads(stream.readline())
                    while 'event' in reply:
                        reply = json.loads(stream.readline())
                    if 'return' not in reply:
                        raise RuntimeError(reply)
        shutil.copyfile(self.work / 'screen.png', SHARE / (self.name + '.png'))


def main():
    if 'lumen.fork-test=1' not in Path('/proc/cmdline').read_text().split() or socket.gethostname() != 'fork-source':
        raise SystemExit('Run only inside the fork test VM')
    shell = subprocess.check_output(['pgrep', '-xu', 'tester', 'LumenShell'])
    TOP.mkdir(mode=0o700)
    with ExitStack() as stack:
        run('mount', '-t', 'btrfs', '-o', 'subvolid=5', '/dev/vda', TOP)
        stack.callback(run, 'umount', TOP)
        start = time.monotonic()
        base = {part: snapshot(stack, path, f'base-{part}', True) for part, path in PARTS.items()}
        print(f'Baseline captured in {time.monotonic()-start:.2f}s', flush=True)
        forks = [Fork(stack, name, base) for name in ('fork-a', 'fork-b')]
        identities = {Path('/etc/machine-id').read_text().strip()}
        for fork in forks:
            identities.add(fork.expect('READY'))
        if None in identities or len(identities) != 3:
            raise RuntimeError('missing or duplicate machine identity')
        print(f'Both shells running after {time.monotonic()-start:.2f}s', flush=True)
        for fork in forks:
            fork.go()
        for fork in forks:
            fork.expect('PASS')
        time.sleep(4)
        for fork in forks:
            fork.capture()
        (SHARE / 'ready-for-review').touch()
        while not (SHARE / 'discard').exists():
            time.sleep(.2)
    listing = subprocess.check_output(['btrfs', 'subvolume', 'list', '/'], text=True)
    if {line.split(' path ')[-1] for line in listing.splitlines()} != {'@rootfs', '@home'}:
        raise RuntimeError(f'unexpected subvolumes after discard: {listing}')
    if subprocess.check_output(['pgrep', '-xu', 'tester', 'LumenShell']) != shell:
        raise RuntimeError('the source shell restarted')
    run('nano', '--version')
    for path in ('/etc/experiment', '/home/tester/Documents/experiment'):
        if Path(path).read_text() != 'original\n':
            raise RuntimeError(f'source changed: {path}')
    if Path('/opt/installed').exists():
        raise RuntimeError('source acquired guest package')


if __name__ == '__main__':
    main()
