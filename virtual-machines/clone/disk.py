# SPDX-License-Identifier: GPL-2.0-or-later
"""Assemble a private amd64 Q35 disk without attaching or mounting a drive."""
from compression import zstd
import lzma
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import uuid

MIB = 1 << 20
GIB = 1024 * MIB
MAX_CONTENT = 420 * GIB
ESP = 64
ROOT_START = 1 + ESP


def capacity(used):
    # Leave room for filesystem overhead and new work, even on large homes.
    if used > MAX_CONTENT:
        raise ValueError('Your files and apps need more than the largest clone can hold.')
    return max(32, (used * 6 // 5 + GIB - 1) // GIB + 6) * GIB


def run(*args, **kwargs):
    # Only the caller's sparse image stream belongs on stdout.
    subprocess.run(args, stdout=subprocess.DEVNULL, check=True, **kwargs)


def plain_module(module, dest):
    """Busybox loads only plain modules. Ubuntu compresses its own with zstd."""
    unpack = {'.ko': open, '.xz': lzma.open, '.zst': zstd.open}.get(module.suffix)
    if not unpack:
        raise ValueError('Unsupported kernel module compression.')
    with unpack(module, 'rb') as source, dest.open('xb') as copy:
        shutil.copyfileobj(source, copy)


def initramfs(root, scratch, release):
    """No host initrd, crypttab, key files or local initramfs hooks."""
    tree = scratch / 'initramfs'
    tree.mkdir()
    for dest, source in (
        ('bin/busybox', 'usr/bin/busybox'),
        ('lib64/ld-linux-x86-64.so.2', 'usr/lib/x86_64-linux-gnu/ld-linux-x86-64.so.2'),
        ('lib/x86_64-linux-gnu/libc.so.6', 'usr/lib/x86_64-linux-gnu/libc.so.6'),
        ('lib/x86_64-linux-gnu/libresolv.so.2', 'usr/lib/x86_64-linux-gnu/libresolv.so.2'),
    ):
        (tree / dest).parent.mkdir(parents=True, exist_ok=True)
        shutil.copy(root / source, tree / dest)
    (tree / 'bin/sh').symlink_to('busybox')
    (tree / 'dev').mkdir()
    (tree / 'root').mkdir()

    # Keep the dependency order. Optional CPU-specific accelerators might
    # be unavailable in QEMU, so let the eventual mount determine success.
    modules = {}
    for driver in ('ahci', 'sd_mod', 'ext4'):
        lines = subprocess.check_output(['modprobe', '-C', '/dev/null', '--show-depends', driver],
                                        text=True)
        for line in lines.splitlines():
            if line.startswith('insmod '):
                module = Path(line.split()[1]).resolve(strict=True)
                if not module.is_relative_to(Path('/usr/lib/modules') / release):
                    raise ValueError('Unrecognized kernel module location.')
                modules[module] = None
    loads = []
    for index, module in enumerate(modules):
        name = f'module{index}.ko'
        plain_module(module, tree / name)
        loads.append(f'/bin/busybox insmod /{name} || true\n')

    # lumen-vm's amd64 guest has one hard disk on the first SATA port.
    (tree / 'init').write_text("""#!/bin/sh
set -e
/bin/busybox mount -t devtmpfs devtmpfs /dev
""" + ''.join(loads) + """
tries=0
while [ ! -b /dev/sda2 ] && [ "$tries" -lt 30 ]; do
    /bin/busybox sleep 1
    tries=$((tries+1))
done
/bin/busybox mount -t ext4 -o rw /dev/sda2 /root
/bin/busybox mount -o move /dev /root/dev
exec /bin/busybox switch_root -c /dev/console /root /sbin/init
""")
    (tree / 'init').chmod(0o755)
    paths = ''.join(str(path.relative_to(tree)) + '\n' for path in sorted(tree.rglob('*')))
    with (root / 'boot' / f'initrd.img-{release}').open('xb') as image:
        subprocess.run(['cpio', '--quiet', '-o', '-H', 'newc'], cwd=tree, input=paths.encode(),
                       stdout=image, check=True)


def firmware(scratch, fsid):
    # The fallback EFI path also boots after resetting the guest's NVRAM.
    # Debian updates the two symlinks when installing a new kernel.
    config = scratch / 'grub.cfg'
    config.write_text(f"""search --no-floppy --fs-uuid --set=root {fsid}
linux /vmlinuz root=UUID={fsid} rw noresume
initrd /initrd.img
boot
""")
    loader = scratch / 'BOOTX64.EFI'
    run('grub-mkstandalone', '-O', 'x86_64-efi', '--locales=', '--fonts=', '--themes=',
        '--modules=part_gpt fat ext2 search search_fs_uuid linux boot',
        '-o', loader, f'boot/grub/grub.cfg={config}')
    esp = scratch / 'esp'
    run('mformat', '-i', esp, '-C', '-F', '-T', str(ESP * 2048), '::')
    run('mmd', '-i', esp, '::/EFI', '::/EFI/BOOT')
    run('mcopy', '-i', esp, loader, '::/EFI/BOOT/BOOTX64.EFI')
    return esp


def build(root: Path, output: Path, size):
    """Both paths are created by the authorized helper in a private workspace."""
    root_mib = size // MIB - ROOT_START - 1  # leave room for the backup GPT
    release = os.uname().release
    if (not (root / 'boot' / f'vmlinuz-{release}').is_file()
            or output.resolve().is_relative_to(root.resolve())
            or any((root / part).is_symlink() for part in ('etc', 'boot', 'dev'))):
        raise ValueError('The clone needs a clean system tree and the running kernel.')
    fsid = uuid.uuid4()
    with (root / 'etc/fstab').open('x') as fstab:
        fstab.write(f'UUID={fsid} / ext4 defaults 0 1\n/dev/sda1 /boot/efi vfat umask=0077 0 2\n')
    (root / 'vmlinuz').symlink_to(f'boot/vmlinuz-{release}')
    (root / 'initrd.img').symlink_to(f'boot/initrd.img-{release}')
    with tempfile.TemporaryDirectory(dir=output.parent) as tmp:
        initramfs(root, Path(tmp), release)
        esp = firmware(Path(tmp), fsid)
        with output.open('xb') as disk:
            disk.truncate(size)
            disk.seek(MIB)
            with esp.open('rb') as source:
                shutil.copyfileobj(source, disk)
    layout = f"""label: gpt
start=2048,size={ESP * 2048},type=uefi
start={ROOT_START * 2048},size={root_mib * 2048},type=linux
"""
    run('sfdisk', '-q', '--wipe=never', '--wipe-partitions=never', output, input=layout.encode())
    run('mkfs.ext4', '-q', '-F', '-U', str(fsid), '-d', root,
        '-E', f'offset={ROOT_START * MIB},nodiscard,lazy_itable_init=1,lazy_journal_init=1',
        output, f'{root_mib}M')
