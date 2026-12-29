# SPDX-License-Identifier: GPL-2.0-or-later
"""Copy one caller's files from a private, read-only @home snapshot."""
import fcntl
import os
import pwd
import re
import stat

# This reduces exposure, but app state can still contain credentials. Never
# present this as a sanitized copy or give a tool access automatically.
OMIT = frozenset("""
.cache .ssh .gnupg .pki .aws .azure .kube .docker .password-store
.netrc .authinfo .git-credentials .npmrc .pypirc .Xauthority .ICEauthority
.config/gcloud .config/gh .config/containers/auth.json .config/git/credentials
.local/share/keyrings .local/share/kwalletd .local/share/Trash
.local/share/containers .local/share/libvirt .local/share/lumenstep/virtual-machines
""".split())
BROWSER_SECRETS = frozenset(('cookies.sqlite', 'logins.json', 'key4.db', 'Cookies',
                             'Login Data', 'Login Data For Account', 'Web Data'))
BROWSER_ROOTS = ('.mozilla/', '.config/chromium/', '.config/google-chrome/', '.config/BraveSoftware/')


def caller(value):
    # pkexec constructs PKEXEC_UID, and sudo SUDO_UID. Never take a user or path from stdin.
    if not value or not value.isdecimal() or not 1000 <= int(value) < 65534:
        raise ValueError('Sign in with a local account to include personal files.')
    try:
        user = pwd.getpwuid(int(value))
    except KeyError:
        raise ValueError('Could not find the account requesting the clone.')
    if (not re.fullmatch('[a-z_][a-z0-9_-]{0,31}', user.pw_name)
            or user.pw_dir != '/home/' + user.pw_name):
        raise ValueError('Personal copies need a standard local home folder.')
    return user


def excluded(name):
    if name in OMIT or name.endswith('/lumenstep/virtual-machines'):
        return True
    if name.startswith(BROWSER_ROOTS):
        leaf = name.rsplit('/', 1)[-1]
        return any(leaf == item or leaf.startswith(item + '-') for item in BROWSER_SECRETS)
    return False


def copy_home(snapshot, root, user, budget, check_client):
    source = snapshot / user.pw_name
    info = source.lstat()
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != user.pw_uid or info.st_ino == 2:
        raise ValueError('The home folder must belong to you and be part of the home snapshot.')
    home = root / 'home' / user.pw_name
    home.mkdir(mode=0o700)
    used = 0

    def nofollow(path, flags):
        return os.open(path, flags | os.O_NOFOLLOW)

    def copy(folder, target, prefix):
        nonlocal used
        check_client()
        with os.scandir(folder) as entries:
            for entry in entries:
                rel = prefix + entry.name
                if excluded(rel):
                    continue
                info = entry.stat(follow_symlinks=False)
                if info.st_uid != user.pw_uid:
                    continue
                dest = target / entry.name
                mode = info.st_mode
                if stat.S_ISDIR(mode):
                    if info.st_ino == 2:  # Btrfs placeholder for a nested subvolume
                        continue
                    dest.mkdir(mode=0o700)
                    copy(entry.path, dest, rel + '/')
                elif stat.S_ISLNK(mode):
                    # No subsequent operation on the host may traverse a copied link.
                    dest.symlink_to(os.readlink(entry.path))
                elif stat.S_ISREG(mode):
                    used += info.st_size
                    if used > budget:
                        raise ValueError('Your files and apps need more than the largest clone can hold.')
                    with open(entry.path, 'rb', opener=nofollow) as src, dest.open('xb') as out:
                        if info.st_size:
                            fcntl.ioctl(out, 0x40049409, src.fileno())  # FICLONE
                else:
                    continue  # never copy sockets, FIFOs, devices or their contents
                os.chown(dest, 1000, 1000, follow_symlinks=False)
                if not stat.S_ISLNK(mode):
                    dest.chmod(mode & 0o777)
                os.utime(dest, ns=(info.st_atime_ns, info.st_mtime_ns), follow_symlinks=False)

    copy(source, home, '')
    os.chown(home, 1000, 1000)
    return used
