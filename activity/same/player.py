"""Play a recording back as a tree that Activity Monitor reads in place of /proc.

The contract, which a sampler that keeps files open depends on:

- A file of a process that still exists is rewritten in place: the same inode, new bytes from offset 0,
  then cut to their length. A file that did not change is not touched.
- A process that ended has every file of it emptied first, then removed. An open file of it reads as
  nothing (0 bytes), which stands for the kernel's ESRCH.
- A number used again by another process (another start time) is that: the old one ends as above and the
  new one gets new files and a new folder.
- A link that points elsewhere is replaced. A file or folder that the account may not read has mode 000.
- Nothing changes while a reading is taken.
"""
import os
import shutil


def put(path, text):
    data = text.encode('latin-1')
    fd = os.open(path, os.O_WRONLY | os.O_CREAT, 0o644)
    try:
        os.write(fd, data)
        os.ftruncate(fd, len(data))
    finally:
        os.close(fd)


class Player:
    def __init__(self, root):
        self.root = root
        self.processes = {}
        self.system = {}
        os.makedirs(root)

    def apply(self, reading):
        for name, text in dict(reading['system'], reading=reading['facts']).items():
            if self.system.get(name) != text:
                put(f'{self.root}/{name}', text)
                self.system[name] = text
        now = reading['processes']
        for pid, old in list(self.processes.items()):
            if pid not in now or now[pid]['start'] != old['start']:
                self.end(pid)
        for pid, entry in now.items():
            self.change(pid, self.processes.get(pid), entry)
            self.processes[pid] = entry

    def end(self, pid):
        folder = f'{self.root}/{pid}'
        os.chmod(folder, 0o755)
        for at, folders, files in os.walk(folder):
            for name in folders + files:
                path = f'{at}/{name}'
                if not os.path.islink(path):
                    os.chmod(path, 0o755)
                    if os.path.isfile(path):
                        os.truncate(path, 0)
        shutil.rmtree(folder)
        del self.processes[pid]

    def change(self, pid, old, new):
        folder = f'{self.root}/{pid}'
        old = old or dict(files={}, links={})
        if old['files'] == new['files'] and old['links'] == new['links'] and os.path.isdir(folder):
            return
        os.makedirs(folder, exist_ok=True)
        for sub in ('fd', 'fdinfo'):
            if new['files'].get(sub, '') is not None:
                os.makedirs(f'{folder}/{sub}', exist_ok=True)
                os.chmod(f'{folder}/{sub}', 0o755)
        for name in old['links']:
            if old['links'][name] != new['links'].get(name):
                os.unlink(f'{folder}/{name}')
        for name, text in old['files'].items():
            if name not in new['files'] and text is not None:
                os.truncate(f'{folder}/{name}', 0)
                os.unlink(f'{folder}/{name}')
        for name, text in new['files'].items():
            path = f'{folder}/{name}'
            if name in old['files'] and old['files'][name] == text:
                continue
            if name in ('fd', 'fdinfo'):
                # The whole folder is closed to this account.
                os.makedirs(path, exist_ok=True)
                os.chmod(path, 0)
                continue
            if os.path.exists(path):
                os.chmod(path, 0o644)
            put(path, text or '')
            if text is None:
                os.chmod(path, 0)
        for name, target in new['links'].items():
            if old['links'].get(name) != target:
                os.symlink(os.fsdecode(target.encode('latin-1')), f'{folder}/{name}')
