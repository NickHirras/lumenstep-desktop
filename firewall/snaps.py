#!/usr/bin/python3 -IB
# SPDX-License-Identifier: GPL-2.0-or-later
"""Manage the standard network interfaces of strictly confined Snaps."""

from contextlib import contextmanager
from dataclasses import dataclass
import fcntl
import http.client
import json
import os
from pathlib import Path
import re
import socket
import stat
import subprocess
import sys
import tempfile
import time
from urllib.parse import quote

SOCKET = '/run/snapd.socket'
HELPER = '/usr/lib/lumenstep/firewall/snaps.py'
AS_ROOT = '/usr/lib/lumenstep/as-root'
STATE = Path('/var/lib/lumenstep-firewall-snap')
INSTANCE = re.compile(r'[a-z0-9]+(?:-[a-z0-9]+)*(?:_[a-z0-9]{1,10})?')
ENDPOINT = re.compile(r'[a-z][a-z0-9]*(?:-[a-z0-9]+)*')
NETWORK = {'network', 'network-bind'}
# These desktop interfaces do not grant direct Internet sockets. An app can
# still ask other programs to act on its behalf, as with Flatpak.
OTHER_DESKTOP = frozenset((
    'audio-playback', 'audio-record', 'browser-support', 'camera', 'content',
    'cups', 'desktop', 'desktop-legacy', 'gsettings', 'hardware-observe', 'home',
    'opengl', 'personal-files', 'removable-media', 'screen-inhibit-control',
    'system-files', 'unity7', 'upower-observe', 'wayland', 'x11',
))
UNREADABLE = 'Could not read Snap network permissions. Try again.'
FAILED = 'Could not finish changing Snap network access. Check the current permissions and try again.'
EXTERNAL = 'No standard network connections are active for this Snap.'
OTHER = 'This Snap has other connected permissions that Firewall cannot assess.'
CONFINEMENT = 'Firewall needs full Snap confinement to change this app’s permissions.'
STALE = 'This Snap or its permissions changed. Check its current settings.'
PARTIAL = 'Some Snap network connections are still active.'
LIMIT = 16


class SnapError(Exception):
    """A permission or service error to display in Firewall."""


def valid_id(value):
    if not isinstance(value, str) or len(value) > 51:
        return False
    name = value.partition('_')[0]
    return (2 <= len(name) <= 40 and any('a' <= char <= 'z' for char in name)
            and INSTANCE.fullmatch(value) is not None)


class UnixHTTP(http.client.HTTPConnection):
    def connect(self):
        self.sock = socket.socket(socket.AF_UNIX)
        self.sock.settimeout(self.timeout)
        self.sock.connect(SOCKET)


class Snapd:
    def call(self, path, body=None):
        connection = UnixHTTP('localhost', timeout=3)
        try:
            connection.request('GET' if body is None else 'POST', path,
                                 None if body is None else json.dumps(body),
                                 {'Content-Type': 'application/json'})
            reply = connection.getresponse()
            data = reply.read(8 * 1024 * 1024 + 1)
            if len(data) > 8 * 1024 * 1024 or reply.status not in (200, 202):
                raise SnapError(FAILED if body else UNREADABLE)
            result = json.loads(data)
            if not isinstance(result, dict) or result.get('type') != (
                    'sync' if body is None else 'async'):
                raise SnapError(UNREADABLE)
            return result.get('result') if body is None else result.get('change')
        except (OSError, ValueError, http.client.HTTPException):
            raise SnapError(FAILED if body else UNREADABLE) from None
        finally:
            connection.close()

    def modify(self, reference, action, deadline):
        _, plug_snap, plug, slot_snap, slot = reference
        change = self.call('/v2/interfaces', {
            'action': action, 'plugs': [{'snap': plug_snap, 'plug': plug}],
            'slots': [{'snap': slot_snap, 'slot': slot}],
        })
        if not isinstance(change, str) or not re.fullmatch(r'[0-9]{1,24}', change):
            raise SnapError(FAILED)
        while time.monotonic() < deadline:
            result = self.call('/v2/changes/' + change)
            if not isinstance(result, dict):
                raise SnapError(FAILED)
            if result.get('ready') is True:
                if result.get('status') == 'Done' and not result.get('err'):
                    return
                raise SnapError(FAILED)
            time.sleep(.15)
        raise SnapError('The Snap change is still running. Check its permissions again shortly.')


def reference(value):
    interface, plug, slot = value['interface'], value['plug'], value['slot']
    ref = interface, plug['snap'], plug['plug'], slot['snap'], slot['slot']
    if (not isinstance(interface, str) or not valid_id(ref[1]) or not valid_id(ref[3])
            or not all(isinstance(ref[i], str) and len(ref[i]) <= 128
                       and ENDPOINT.fullmatch(ref[i]) for i in (2, 4))):
        raise SnapError(UNREADABLE)
    return ref


@dataclass
class Permissions:
    established: dict
    undesired: set

    @classmethod
    def read(cls, api, identifier=None):
        path = '/v2/connections?select=all'
        if identifier:
            path += '&snap=' + quote(identifier, safe='')
        result = api.call(path)
        if not isinstance(result, dict):
            raise SnapError(UNREADABLE)
        established, undesired = result.get('established'), result.get('undesired')
        if any(items is not None and not isinstance(items, list) for items in (established, undesired)):
            raise SnapError(UNREADABLE)
        try:
            return cls({reference(value): value.get('manual') is True for value in established or []},
                       {reference(value) for value in undesired or []})
        except (TypeError, KeyError, AttributeError):
            raise SnapError(UNREADABLE) from None

    def for_snap(self, identifier):
        return Permissions({ref: manual for ref, manual in self.established.items()
                            if identifier in (ref[1], ref[3])},
                           {ref for ref in self.undesired if ref[1] == identifier})

    def network(self, identifier):
        return {ref: manual for ref, manual in self.established.items()
                if ref[0] in NETWORK and ref[1] == identifier}

    def has_other(self, identifier):
        return any(ref[1] != identifier or ref[0] not in NETWORK | OTHER_DESKTOP
                   for ref in self.established)


def package_identity(snap):
    store_id = snap.get('id', '')
    revision, installed = snap.get('revision'), snap.get('install-date')
    if not isinstance(store_id, str) or len(store_id) > 100:
        return None
    if not all(isinstance(value, str) and 0 < len(value) <= 100
               for value in (revision, installed)):
        return None
    return [store_id, revision, installed]


def confined(snap, full):
    return (full and snap.get('status') == 'active' and snap.get('confinement') == 'strict'
            and snap.get('devmode') is False and not snap.get('trymode') and not snap.get('broken')
            and package_identity(snap) is not None)


def full_confinement(api):
    system = api.call('/v2/system-info')
    return isinstance(system, dict) and system.get('confinement') == 'strict'


def read_record(path, snap):
    try:
        descriptor = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    except FileNotFoundError:
        return {}
    except PermissionError:
        raise SnapError(UNREADABLE) from None
    with os.fdopen(descriptor, 'rb') as stream:
        info = os.fstat(stream.fileno())
        if not stat.S_ISREG(info.st_mode) or info.st_uid != 0 or info.st_mode & 0o022:
            raise SnapError(UNREADABLE)
        data = stream.read(16385)
    try:
        saved = json.loads(data)
        if len(data) > 16384 or saved['version'] != 1:
            raise ValueError()
        identity = package_identity(snap)
        previous = saved['identity']
        if not isinstance(previous, list) or len(previous) != 3:
            raise ValueError()
        same_install = previous == identity
        same_store_app = bool(identity and identity[0] and identity[0] == previous[0])
        if not same_install and not same_store_app:
            return {}
        records = {}
        for entry in saved['connections']:
            ref = reference(entry)
            if ref[0] not in NETWORK or ref[1] != snap['name'] or type(entry['manual']) is not bool:
                raise ValueError()
            # Snapd carries its explicit auto-connection disconnect markers
            # across refreshes. Manual disconnects leave no marker.
            if same_install or not entry['manual']:
                records[ref] = entry['manual']
        if len(records) > LIMIT:
            raise ValueError()
        return records
    except (KeyError, AttributeError, TypeError, ValueError):
        raise SnapError(UNREADABLE) from None


def write_record(path, snap, saved):
    records = [dict(interface=iface, plug=dict(snap=plug_snap, plug=plug),
                    slot=dict(snap=slot_snap, slot=slot), manual=manual)
               for (iface, plug_snap, plug, slot_snap, slot), manual in sorted(saved.items())]
    fd, temporary = tempfile.mkstemp(dir=path.parent, prefix='.snap-network-')
    try:
        with os.fdopen(fd, 'w') as stream:
            os.fchmod(stream.fileno(), 0o644)
            json.dump(dict(version=1, identity=package_identity(snap), connections=records), stream)
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(temporary, path)
        directory = os.open(path.parent, os.O_RDONLY | os.O_DIRECTORY)
        try:
            os.fsync(directory)
        finally:
            os.close(directory)
    finally:
        Path(temporary).unlink(missing_ok=True)


def restorable(saved, permissions):
    return {ref: manual for ref, manual in saved.items() if ref not in permissions.established
            and (manual or ref in permissions.undesired)}


def row(snap, permissions, full, state):
    identifier = snap['name']
    name = snap.get('title')
    name = ''.join(char for char in name if char.isprintable()).strip()[:120] if isinstance(name, str) else ''
    active = permissions.network(identifier)
    if not confined(snap, full):
        reason, status, allowed = CONFINEMENT, 'unavailable', True
    elif permissions.has_other(identifier) or len(active) > LIMIT:
        reason, status, allowed = OTHER, 'unavailable', True
    else:
        allowed = bool(active)
        try:
            saved = restorable(read_record(state / identifier, snap), permissions)
            if allowed:
                reason, status = (PARTIAL, 'partial') if saved else ('', 'default')
            else:
                reason, status = ('', 'blocked') if saved else (EXTERNAL, 'external')
        except (OSError, SnapError):
            reason, status = UNREADABLE, 'unavailable'
    return dict(id=identifier, name=name or identifier, kind='snap', allowed=allowed,
                editable=status in ('default', 'blocked', 'partial'), default=status == 'default',
                status=status, reason=reason)


def inventory(api, state):
    snaps = api.call('/v2/snaps')
    if not isinstance(snaps, list):
        raise SnapError(UNREADABLE)
    apps = [snap for snap in snaps if isinstance(snap, dict) and snap.get('type') == 'app'
            and valid_id(snap.get('name')) and snap.get('apps')]
    if not apps:
        return []
    permissions = Permissions.read(api)
    full = full_confinement(api)
    rows = [row(snap, permissions.for_snap(snap['name']), full, state) for snap in apps]
    return sorted(rows, key=lambda entry: (entry['name'].casefold(), entry['id']))


@contextmanager
def state_lock(state):
    try:
        state.mkdir(mode=0o755)
    except FileExistsError:
        pass
    info = state.lstat()
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != 0 or info.st_mode & 0o022:
        raise SnapError(UNREADABLE)
    if stat.S_IMODE(info.st_mode) != 0o755:
        state.chmod(0o755)
    descriptor = os.open(state / '.lock', os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
    try:
        fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
        yield
    except BlockingIOError:
        raise SnapError('Another Snap permission is changing. Try again.') from None
    finally:
        os.close(descriptor)


def apply(api, state, identifier, allowed):
    if not valid_id(identifier) or type(allowed) is not bool:
        raise SnapError(STALE)
    path = state / identifier
    endpoint = '/v2/snaps/' + quote(identifier, safe='')
    deadline = time.monotonic() + 45
    with state_lock(state):
        snap = api.call(endpoint)
        if not isinstance(snap, dict) or snap.get('name') != identifier or snap.get('type') != 'app':
            raise SnapError(STALE)
        if not confined(snap, full_confinement(api)):
            raise SnapError(CONFINEMENT)
        permissions = Permissions.read(api, identifier).for_snap(identifier)
        if permissions.has_other(identifier):
            raise SnapError(OTHER)
        active = permissions.network(identifier)
        saved = restorable(read_record(path, snap), permissions)
        to_change = saved.copy() if allowed else active
        if len(active.keys() | saved.keys()) > LIMIT:
            raise SnapError(OTHER)
        if not to_change and not active and not saved:
            raise SnapError(EXTERNAL)
        for ref, manual in sorted(to_change.items()):
            if time.monotonic() >= deadline:
                raise SnapError(FAILED)
            current = api.call(endpoint)
            if (not isinstance(current, dict) or not confined(current, True)
                    or package_identity(current) != package_identity(snap)):
                raise SnapError(STALE)
            latest = Permissions.read(api, identifier).for_snap(identifier)
            if latest != permissions:
                raise SnapError(STALE)
            api.modify(ref, 'connect' if allowed else 'disconnect', deadline)
            permissions = Permissions.read(api, identifier).for_snap(identifier)
            if (ref in permissions.established) != allowed:
                raise SnapError(FAILED)
            current = api.call(endpoint)
            if (not isinstance(current, dict) or not confined(current, True)
                    or package_identity(current) != package_identity(snap)):
                raise SnapError(STALE)
            if not allowed and not manual and ref not in permissions.undesired:
                raise SnapError(FAILED)
            if allowed:
                saved.pop(ref)
            else:
                saved[ref] = manual
            write_record(path, snap, saved)
        if not allowed and (permissions.network(identifier) or permissions.has_other(identifier)):
            raise SnapError(STALE)


def request(message):
    op = message.get('op') if isinstance(message, dict) else None
    if op not in ('apps', 'app'):
        return dict(apps=[], error='Unknown app network action.')
    identifier, allowed = message.get('id'), message.get('allowed')
    if op == 'app' and (not valid_id(identifier) or type(allowed) is not bool):
        return dict(apps=[], error='Choose an installed Snap app and try again.')
    if not os.path.exists(SOCKET):
        return dict(apps=[], error='Snap app settings are unavailable.' if op == 'app' else '')
    error = ''
    if op == 'app':
        command = [HELPER, identifier, 'allow' if allowed else 'block']
        if os.geteuid() != 0:
            command = [AS_ROOT] + (['--terminal'] if sys.stdin.isatty() else []) + command
        try:
            result = subprocess.run(command, stdout=subprocess.PIPE, timeout=105, text=True)
            if result.returncode in (126, 127):
                error = 'An administrator must approve Snap network changes.'
            elif result.returncode == 0:
                error = json.loads(result.stdout)['error']
            else:
                error = FAILED
        except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError):
            error = FAILED
    try:
        return dict(apps=inventory(Snapd(), STATE), error=error)
    except (OSError, SnapError):
        return dict(apps=[], error=error or UNREADABLE)


if __name__ == '__main__':
    if (os.getuid() != 0 or os.geteuid() != 0 or len(sys.argv) != 3
            or not valid_id(sys.argv[1]) or sys.argv[2] not in ('allow', 'block')):
        sys.exit(2)
    error = ''
    try:
        apply(Snapd(), STATE, sys.argv[1], sys.argv[2] == 'allow')
    except SnapError as failure:
        error = str(failure)
    except OSError:
        error = FAILED
    print(json.dumps(dict(error=error)))
