# SPDX-License-Identifier: GPL-2.0-or-later
"""One-time import of known user data from a pre-0.4 LumenStep login."""
from pathlib import Path
import os
import shutil
import stat
import tempfile


def import_tree(src, dst):
    if src.is_symlink() or dst.is_symlink():
        return
    if src.is_dir():
        if dst.exists() and not dst.is_dir():
            return
        dst.mkdir(mode=0o700, exist_ok=True)
        for child in src.iterdir():
            import_tree(child, dst / child.name)
    elif src.is_file() and not dst.exists():
        # Link the finished copy into place atomically. Never replace an existing file.
        with tempfile.NamedTemporaryFile(dir=dst.parent) as temp:
            with src.open('rb') as data:
                shutil.copyfileobj(data, temp)
            temp.flush()
            os.fchmod(temp.fileno(), src.stat().st_mode & 0o700)
            try:
                os.link(temp.name, dst)
            except FileExistsError:
                pass


def migrate(home):
    old = home / 'LumenStep'
    marker = old / '.lumenstep-profile'
    done = home / '.lumenstep-imported-v1'
    if done.exists() or old.is_symlink() or not old.is_dir():
        return
    info = old.stat()
    if info.st_uid != os.getuid() or stat.S_IMODE(info.st_mode) != 0o700:
        return
    if marker.is_symlink() or not marker.is_file() or marker.read_bytes() != b'1\n':
        return
    for name in ('Documents', 'Downloads', 'Music', 'Pictures', 'Videos', 'Desktop', 'Mailboxes'):
        import_tree(old / name, home / name)
    # Never import shell startup files, GTK settings, D-Bus services or plug-ins.
    for relative, pattern in [('.config', 'lumenstep-*'), ('.local/share', 'lumen*'),
                              ('GNUstep', 'Defaults'), ('GNUstep/Library', '*')]:
        src, dst = old, home
        for part in Path(relative).parts:
            src, dst = src / part, dst / part
            if src.is_symlink() or dst.is_symlink() or not src.is_dir():
                break
            dst.mkdir(mode=0o700, exist_ok=True)
        else:
            for child in src.glob(pattern):
                if child.name not in ('Services', 'Bundles', 'Frameworks', 'Libraries', 'Tools', 'Applications'):
                    import_tree(child, dst / child.name)
    done.touch(mode=0o600, exist_ok=False)


if __name__ == '__main__':
    migrate(Path.home())
