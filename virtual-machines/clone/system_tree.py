# SPDX-License-Identifier: GPL-2.0-or-later
"""Assemble a guest from package files. Never walk a home or follow a source link."""
import fcntl
import json
import os
from pathlib import Path
import stat
import sys
import shutil

# /etc is deliberately opt-in. In particular, no APT sources, machine keys,
# NetworkManager connections, authentication databases or local startup hooks.
ETC = frozenset("""
alternatives dbus-1 debian_version default/locale default/keyboard fonts gnome-vfs-2.0
gtk-3.0 host.conf inputrc issue ld.so.cache ld.so.conf ld.so.conf.d locale.alias locale.conf
locale.gen localtime login.defs mime.types mtab nsswitch.conf os-release pam.d profile
protocols python3 security/limits.conf security/pam_env.conf security/lumenstep-sign-in.conf
services shells terminfo timezone xdg/menus xdg/user-dirs.defaults xdg/user-dirs.conf
""".split() + [f'python3.{sys.version_info.minor}'])
GENERATED = ('usr/share/glib-2.0/schemas/gschemas.compiled', 'usr/share/mime/',
             'usr/lib/locale/', 'usr/lib/modules/', 'usr/lib/x86_64-linux-gnu/gdk-pixbuf-2.0/',
             'usr/lib/x86_64-linux-gnu/gio/modules/giomodule.cache', 'usr/share/icons/hicolor/icon-theme.cache')
GIB = 1 << 30


def package_paths(source):
    paths = set()
    for manifest in (source / 'var/lib/dpkg/info').glob('*.list'):
        if manifest.is_symlink() or not manifest.is_file():
            continue
        for entry in manifest.read_text(errors='surrogateescape').splitlines():
            name = entry.lstrip('/')
            if name.startswith(('bin/', 'lib/', 'lib64/', 'sbin/')):
                name = 'usr/' + name
            if name.startswith(('usr/', 'etc/')):
                paths.add(name)
    return paths


def public_tree(source, root):
    packages = package_paths(source)
    total = 0

    def copy(folder, rel):
        nonlocal total
        for entry in os.scandir(folder):
            name = rel + '/' + entry.name
            info = entry.stat(follow_symlinks=False)
            if info.st_uid != 0 or name == 'usr/local':
                continue
            dest = root / name
            if stat.S_ISDIR(info.st_mode):
                if info.st_mode & 5 != 5:
                    continue
                dest.mkdir(exist_ok=True)
                copy(entry.path, name)
                continue
            if rel.startswith('etc/') and name not in packages:
                if not ((rel == 'etc/alternatives' and entry.is_symlink()) or name in (
                        'etc/pam.d/common-auth', 'etc/pam.d/common-account', 'etc/pam.d/common-password',
                        'etc/pam.d/common-session', 'etc/pam.d/common-session-noninteractive')):
                    continue
            if rel.startswith('usr') and name not in packages and not name.startswith(GENERATED):
                # update-alternatives installs links outside package manifests.
                if not entry.is_symlink() or not os.readlink(entry.path).startswith('/etc/alternatives/'):
                    continue
            if entry.is_symlink():
                dest.symlink_to(os.readlink(entry.path))
            elif stat.S_ISREG(info.st_mode) and info.st_mode & 4:
                total += info.st_size
                if total > 26 * GIB:
                    raise ValueError('The installed apps are too large for a 32 GiB clone.')
                with open(entry.path, 'rb') as src, dest.open('xb') as out:
                    if info.st_size:
                        fcntl.ioctl(out, 0x40049409, src.fileno())  # FICLONE
                dest.chmod(stat.S_IMODE(info.st_mode))
                os.utime(dest, ns=(info.st_atime_ns, info.st_mtime_ns))

    for name in ('usr', 'var/lib/dpkg'):
        directory = source / name
        if directory.resolve(strict=True) != directory:
            raise ValueError('Cloning needs the standard system directory layout.')
        (root / name).mkdir(parents=True)
        copy(directory, name)
    for name in ETC:
        src, dest = source / 'etc' / name, root / 'etc' / name
        if not src.parent.exists() or src.parent.resolve() != src.parent or not os.path.lexists(src):
            continue
        info = src.lstat()
        if info.st_uid or not info.st_mode & 4:
            continue
        dest.parent.mkdir(exist_ok=True, parents=True)
        if src.is_symlink():
            dest.symlink_to(os.readlink(src))
        elif src.is_dir():
            dest.mkdir()
            copy(src, 'etc/' + name)
        elif src.is_file():
            shutil.copyfile(src, dest)
    return total


def accounts(source, root, login):
    # Keep numeric service identities, stripping passwords, account details
    # and local group membership. All human logins are new inside the guest.
    passwd, groups, shadow = [], [], []
    for row in (source / 'etc/passwd').read_text().splitlines():
        name, _, uid, gid, _, home, shell = row.split(':')
        if int(uid) < 1000 or uid == '65534':
            if name == login:
                raise ValueError('A system account already uses the guest name.')
            passwd.append(f'{name}:x:{uid}:{gid}::{home}:{shell}\n')
            shadow.append(f'{name}:!:19000:0:99999:7:::\n')
    for row in (source / 'etc/group').read_text().splitlines():
        name, _, gid, _ = row.split(':')
        if int(gid) < 1000 or gid == '65534':
            if name == login:
                raise ValueError('A system group already uses the guest name.')
            groups.append(f'{name}:x:{gid}:\n')
    (root / 'etc/passwd').write_text(''.join(passwd) + f'{login}:x:1000:1000:Clone:/home/{login}:/bin/bash\n')
    (root / 'etc/group').write_text(''.join(groups) + f'{login}:x:1000:\n')
    (root / 'etc/shadow').write_text(''.join(shadow) + f'{login}:!:19000:0:99999:7:::\n')
    (root / 'etc/shadow').chmod(0o600)
    (root / 'etc/sudoers').write_text(f'root ALL=(ALL:ALL) ALL\n{login} ALL=(ALL:ALL) NOPASSWD: ALL\n')
    (root / 'etc/sudoers').chmod(0o440)


def assemble(source, root, options, login='clone'):
    for path in ('etc/passwd', 'etc/group', 'var/lib/dpkg/info', 'boot'):
        if (source / path).resolve(strict=True) != source / path:
            raise ValueError('Cloning needs the standard system directory layout.')
    total = public_tree(source, root)
    for path in ('dev proc sys run tmp root mnt media opt home boot/efi '
                 'var/log var/cache/apt/archives/partial var/lib/apt/lists/partial var/lib/dbus '
                 'var/lib/greetd var/tmp etc/greetd etc/systemd/system/greetd.service.d').split():
        (root / path).mkdir(parents=True, exist_ok=True)
    for name in ('bin', 'lib', 'lib64', 'sbin'):
        (root / name).symlink_to('usr/' + name)
    kernel = 'vmlinuz-' + os.uname().release
    if (source / 'boot' / kernel).is_symlink():
        raise ValueError('The installed kernel needs repair.')
    shutil.copyfile(source / 'boot' / kernel, root / 'boot' / kernel)
    accounts(source, root, login)
    (root / 'etc/hostname').write_text('lumen-clone\n')
    (root / 'etc/hosts').write_text('127.0.0.1 localhost\n127.0.1.1 lumen-clone\n')
    (root / 'etc/machine-id').touch()
    (root / 'var/lib/dbus/machine-id').symlink_to('/etc/machine-id')
    (root / 'var/run').symlink_to('/run')
    for path in ('tmp', 'var/tmp'):
        (root / path).chmod(0o1777)
    (root / 'root').chmod(0o700)
    (root / 'etc/systemd/system/display-manager.service').symlink_to('/usr/lib/systemd/system/greetd.service')
    (root / 'etc/systemd/system/greetd.service.d/lumenstep.conf').symlink_to('/dev/null')
    (root / 'etc/greetd/config.toml').write_text(f"""[terminal]
vt = 7
[default_session]
command = "/usr/sbin/agreety --cmd /bin/bash"
user = "_greetd"
[initial_session]
command = "/usr/bin/lumenstep-session"
user = "{login}"
""")
    if options is None:
        return total
    profile = root / 'home/clone/.config'
    profile.mkdir(parents=True)
    (profile / 'lumenstep-desktop.json').write_text(json.dumps(options))
    (profile / 'lumenstep-welcome.json').write_text('{"version":1,"state":"seen"}')
    for path in [profile.parent, profile, *profile.iterdir()]:
        os.chown(path, 1000, 1000)
    profile.parent.chmod(0o700)
    return total
