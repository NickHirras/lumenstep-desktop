# SPDX-License-Identifier: GPL-2.0-or-later
"""Private recent-document state shared with kit/LumenRecents.h."""
from __future__ import annotations

import fcntl
import json
import math
import os
from pathlib import Path
import re
import stat
from tempfile import NamedTemporaryFile
import time

RECENT_LIMIT = 200
RECENT_RETAIN_DAYS = (1, 7, 30, 90, 0)
MAX_HISTORY_BYTES = 4 * 1024 * 1024
RECENT_APPS = ('Files', 'Editor', 'Preview')

_LOCAL_FILESYSTEMS = frozenset('ext2 ext3 ext4 xfs btrfs bcachefs f2fs zfs jfs '
                               'reiserfs nilfs2 overlay aufs tmpfs ntfs3 vfat exfat'.split())
_BLOCKED_ROOTS = ('/dev', '/proc', '/sys', '/run', '/media', '/mnt', '/net', '/afs')
_TEMP_ROOTS = ('/tmp', '/var/tmp')
_PRIVATE_PARTS = frozenset('trash credential credentials secret secrets password passwords keyrings '
                           'id_rsa id_dsa id_ecdsa id_ed25519 authorized_keys'.split())
_PRIVATE_SUFFIXES = ('.tmp', '.part', '.swp', '.swo', '.crdownload', '~',
                     '.key', '.pem', '.p12', '.pfx', '.kdbx', '.keyring')


def _xdg_path(name: str, default: str) -> Path:
    value = Path(os.getenv(name, ''))
    return value if value.is_absolute() else Path.home() / default


def recent_directory() -> Path:
    return _xdg_path('XDG_STATE_HOME', '.local/state') / 'lumenstep' / 'recents'


def recent_xbel_path() -> Path:
    return _xdg_path('XDG_DATA_HOME', '.local/share') / 'recently-used.xbel'


def recent_path(value: object) -> str:
    """Validate a lexical absolute path without resolving it or touching the disk."""
    if not isinstance(value, str) or not value.startswith('/'):
        return ''
    try:
        if len(value.encode()) >= 4096 or any(ord(c) < 32 or ord(c) == 127 for c in value):
            return ''
    except UnicodeError:
        return ''
    parts = [part for part in value.split('/') if part]
    if '.' in parts or '..' in parts:
        return ''
    return '/' + '/'.join(parts)


def under(path: str, root: str) -> bool:
    return bool(root) and (path == root or path.startswith(root.rstrip('/') + '/'))


def _removable(device: str) -> bool:
    directory = Path('/sys/dev/block') / device
    try:
        physical = directory.resolve(strict=True)
    except (OSError, RuntimeError):
        return False
    if any(re.fullmatch(r'usb[0-9]+', part) for part in physical.parts):
        return True
    for disk in (physical, physical.parent):
        try:
            if (disk / 'removable').read_text().strip() == '1':
                return True
        except OSError:
            continue
    return False


def blocked_mounts(home: str) -> tuple[str, ...]:
    """Use the kernel mount table before resolving or probing candidate paths."""
    blocked = set(_BLOCKED_ROOTS)
    runtime = recent_path(os.getenv('XDG_RUNTIME_DIR'))
    if runtime and not under(home, runtime):
        blocked.add(runtime)
    removable: dict[str, bool] = {}
    try:
        with open('/proc/self/mountinfo', encoding='utf-8', errors='surrogateescape') as table:
            for line in table:
                left, sep, right = line.partition(' - ')
                fields, fs = left.split(), right.split()
                if not sep or len(fields) < 5 or not fs:
                    continue
                mount = re.sub(r'\\([0-7]{3})', lambda m: chr(int(m[1], 8)), fields[4])
                filesystem, device = fs[0], fields[2]
                if filesystem not in _LOCAL_FILESYSTEMS or (filesystem == 'tmpfs' and not under(home, mount)):
                    blocked.add(mount)
                    continue
                # Filesystems with synthetic mount device numbers still report their block source.
                if filesystem == 'btrfs' and len(fs) > 1 and fs[1].startswith('/dev/'):
                    try:
                        block = os.stat(fs[1]).st_rdev
                        device = f'{os.major(block)}:{os.minor(block)}'
                    except OSError:
                        pass
                if device not in removable:
                    removable[device] = _removable(device)
                if removable[device]:
                    blocked.add(mount)
    except OSError:
        return ('/',)
    return tuple(blocked)


def eligible_path(path: str, prefs: dict, home: str, mounts: tuple[str, ...]) -> bool:
    if not path or path == '/' or any(under(path, root) for root in mounts):
        return False
    if any(under(path, root) for root in prefs['excluded']):
        return False
    in_home = home != '/' and under(path, home)
    if any(under(path, root) and not (in_home and home != root and under(home, root))
           for root in _TEMP_ROOTS):
        return False
    parts = (path[len(home):] if in_home else path).lower().split('/')
    return not any(part.startswith('.') or part.split('.', 1)[0] in _PRIVATE_PARTS or part.endswith(_PRIVATE_SUFFIXES)
                   for part in parts)


def readable_document(path: str) -> bool:
    """Walk directories without following symlinks and inspect only file metadata."""
    parts = path.lstrip('/').split('/')
    flags = os.O_PATH | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC
    try:
        fd = os.open('/', flags)
        try:
            for part in parts[:-1]:
                next_fd = os.open(part, flags, dir_fd=fd)
                os.close(fd)
                fd = next_fd
            item = os.stat(parts[-1], dir_fd=fd, follow_symlinks=False)
            return stat.S_ISREG(item.st_mode) and os.access(parts[-1], os.R_OK, dir_fd=fd,
                                                           effective_ids=True, follow_symlinks=False)
        finally:
            os.close(fd)
    except OSError:
        return False


def read_bounded(path: Path, maximum: int, *, private: bool = False) -> bytes:
    fd = os.open(path, os.O_RDONLY | os.O_CLOEXEC | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(fd, 'rb') as source:
        info = os.fstat(fd)
        if (not stat.S_ISREG(info.st_mode) or info.st_size > maximum
            or (private and (info.st_uid != os.getuid() or info.st_mode & 0o077))):
            raise ValueError('Invalid recent history file')
        raw = source.read(maximum + 1)
        if len(raw) > maximum:
            raise ValueError('Recent history file exceeds size limit')
        return raw


def recent_timestamp(value: object) -> float:
    if type(value) in (int, float) and 0 < value < 1e12 and math.isfinite(value):
        return float(value)
    return 0.0


def _preferences(state: dict) -> dict:
    enabled = state.get('enabled')
    days = state.get('days')
    excluded = state.get('excluded')
    return {
        'enabled': enabled if isinstance(enabled, bool) else True,
        'days': days if type(days) is int and days in RECENT_RETAIN_DAYS else 30,
        'excluded': list(dict.fromkeys(filter(None, map(recent_path, excluded[:RECENT_LIMIT]))))
                    if isinstance(excluded, list) else [],
    }


def _items(state: dict) -> list[dict]:
    items = state.get('items')
    if not isinstance(items, list):
        return []
    result = []
    for item in items[:RECENT_LIMIT]:
        if not isinstance(item, dict):
            continue
        path = recent_path(item.get('path'))
        if not path:
            continue
        usages = item.get('apps')
        if not isinstance(usages, dict):
            usages = {item['app']: item.get('timestamp')} if isinstance(item.get('app'), str) else {}
        apps = {app: recent_timestamp(usages.get(app)) for app in RECENT_APPS}
        apps = {app: ts for app, ts in apps.items() if ts}
        if apps:
            app = max(apps, key=apps.get)
            result.append(dict(path=path, timestamp=apps[app], app=app, apps=apps))
    return result


def _cutoffs(state: dict, key: str) -> dict[str, float]:
    raw = state.get(key)
    if not isinstance(raw, dict):
        return {}
    return {k: recent_timestamp(ts) for k, ts in raw.items() if isinstance(k, str) and recent_timestamp(ts)}


def _state() -> dict | None:
    try:
        directory = recent_directory()
        info = directory.lstat()
        if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
            return None
        state = json.loads(read_bounded(directory / 'history.json', MAX_HISTORY_BYTES, private=True))
        if not isinstance(state, dict):
            return None
        return dict(_preferences(state), items=_items(state), cutoff=recent_timestamp(state.get('cutoff')),
                    forgotten=_cutoffs(state, 'forgotten'), folderCutoffs=_cutoffs(state, 'folderCutoffs'),
                    appCutoffs=_cutoffs(state, 'appCutoffs'))
    except FileNotFoundError:
        return dict(_preferences({}), items=[], cutoff=0, forgotten={}, folderCutoffs={}, appCutoffs={})
    except (OSError, ValueError, RecursionError):
        return None


def recent_state() -> dict | None:
    state = _state()
    if not state or not state['enabled'] or not state['days']:
        return state
    now = time.time()

    def expired(current):
        since = now - current['days'] * 86400
        return current['days'] and any(
            timestamp <= since for item in current['items'] for timestamp in item['apps'].values())

    if expired(state):
        def prune(current):
            if not expired(current):
                return False
            _keep_items(current, now - current['days'] * 86400)
        if _mutate(prune):
            return _state()
    return state


def recent_preferences() -> dict:
    return _preferences(_state() or {})


def _mutate(change) -> bool:
    directory = recent_directory()
    try:
        directory.mkdir(parents=True, exist_ok=True, mode=0o700)
        info = directory.lstat()
        if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
            return False
        flags = os.O_WRONLY | os.O_CREAT | os.O_NOFOLLOW | os.O_CLOEXEC | os.O_NONBLOCK
        fd = os.open(directory / 'lock', flags, 0o600)
        with os.fdopen(fd, 'wb') as lock:
            info = os.fstat(fd)
            if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
                return False
            fcntl.flock(lock, fcntl.LOCK_EX)
            state = _state()
            if state is None:
                return False
            if change(state) is False:
                return True
            bounded = {key: sorted(state[key].items(), key=lambda pair: -pair[1])
                       for key in ('forgotten', 'folderCutoffs', 'appCutoffs')}
            for latest in bounded.values():
                if len(latest) > RECENT_LIMIT:
                    state['cutoff'] = max(state['cutoff'], latest[RECENT_LIMIT][1])
            for key, latest in bounded.items():
                state[key] = {path: ts for path, ts in latest[:RECENT_LIMIT] if ts > state['cutoff']}
            payload = json.dumps(state, ensure_ascii=False, separators=(',', ':')).encode()
            if len(payload) > MAX_HISTORY_BYTES:
                return False
            with NamedTemporaryFile('wb', dir=directory, delete=False) as tmp:
                try:
                    tmp.write(payload)
                    tmp.flush()
                    os.fsync(tmp.fileno())
                    os.replace(tmp.name, directory / 'history.json')
                finally:
                    Path(tmp.name).unlink(missing_ok=True)
            dir_fd = os.open(directory, os.O_DIRECTORY | os.O_RDONLY | os.O_CLOEXEC)
            try:
                os.fsync(dir_fd)
            finally:
                os.close(dir_fd)
        return True
    except OSError:
        return False


def _reset(state: dict, now: float) -> None:
    state.update(items=[], cutoff=max(now, state['cutoff']), forgotten={}, folderCutoffs={}, appCutoffs={})


def _keep_items(state: dict, since: float, *, app: str = '') -> None:
    items = []
    for item in state['items']:
        if any(under(item['path'], root) for root in state['excluded']):
            continue
        usages = {name: ts for name, ts in item['apps'].items() if name != app and ts > since}
        if usages:
            latest = max(usages, key=usages.get)
            items.append(dict(item, apps=usages, app=latest, timestamp=usages[latest]))
    state['items'] = sorted(items, key=lambda item: -item['timestamp'])


def set_recent_preferences(prefs: dict) -> bool:
    if not isinstance(prefs, dict) or _preferences(prefs) != prefs:
        return False

    def change(state):
        now = time.time()
        for folder in set(state['excluded']) - set(prefs['excluded']):
            state['folderCutoffs'][folder] = now
        previous_days = state['days']
        was_enabled = state['enabled']
        state.update(prefs)
        if not was_enabled or not state['enabled']:
            _reset(state, now)
        else:
            effective_days = min((days for days in (previous_days, state['days']) if days), default=0)
            if effective_days:
                state['cutoff'] = max(state['cutoff'], now - effective_days * 86400)
            _keep_items(state, state['cutoff'])

    return _mutate(change)


def clear_recent_history() -> bool:
    return _mutate(lambda state: _reset(state, time.time()))


def clear_recent_app(desktop_key: str, app: str) -> bool:
    def change(state):
        now = time.time()
        state['appCutoffs'][desktop_key] = now
        if app:
            state['appCutoffs']['app:' + app] = now
            _keep_items(state, now - state['days'] * 86400 if state['days'] else 0, app=app)
    return _mutate(change)


def xbel_since(state: dict, path: str, since: float, desktop_key: str = '', app: str = '') -> float:
    return max(since, state['cutoff'], state['forgotten'].get(path, 0),
               state['appCutoffs'].get(desktop_key, 0), state['appCutoffs'].get('app:' + app, 0),
               max((ts for folder, ts in state['folderCutoffs'].items() if under(path, folder)), default=0))
