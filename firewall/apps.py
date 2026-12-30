# SPDX-License-Identifier: GPL-2.0-or-later
"""Apply per-account Flatpak network restrictions without elevating privileges."""

import fcntl
import os
from pathlib import Path
import re
import stat
import subprocess


FLATPAK = '/usr/bin/flatpak'
APP_ID = re.compile(r'(?:[A-Za-z_][A-Za-z0-9_]*\.){2,}[A-Za-z_-][A-Za-z0-9_-]*')
CONTEXT = 'Context'
SHARED = 'shared'
MARKER = 'LumenStep Firewall v1 restore '
RESTORE = ('absent-file', 'absent-context', 'absent-key', 'default', 'network')
MAX_OVERRIDE = 256 * 1024
OTHER_BLOCK = 'This app’s network access is blocked in its Flatpak permissions.'
OTHER_POLICY = 'This app has a custom Flatpak network setting.'
UNREADABLE = 'Could not read this app’s Flatpak permissions.'


class AppError(Exception):
    """An error that can be displayed in Settings."""


def valid_id(value):
    # Flatpak IDs have at least three segments and never contain path separators.
    return isinstance(value, str) and len(value) <= 255 and APP_ID.fullmatch(value) is not None


def installed_apps():
    try:
        result = subprocess.run([FLATPAK, 'list', '--app', '--columns=application,name'],
                                capture_output=True, check=True, timeout=5,
                                encoding='utf-8', errors='replace')
    except (OSError, subprocess.SubprocessError):
        raise AppError('Could not read which Flatpak apps are installed. Try again.') from None
    apps = {}
    for line in result.stdout.split('\n'):
        identifier, _, name = line.partition('\t')
        if valid_id(identifier):
            display = ''.join(char for char in name if char.isprintable()).strip()[:120]
            if display or identifier not in apps:
                apps[identifier] = display or identifier
    return apps


def override_directory(glib):
    location = os.environ.get('FLATPAK_USER_DIR')
    return (Path(location) if location else Path(glib.get_user_data_dir()) / 'flatpak') / 'overrides'


def read_override(path):
    try:
        descriptor = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    except FileNotFoundError:
        return None
    with os.fdopen(descriptor, 'rb') as stream:
        info = os.fstat(stream.fileno())
        if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid():
            raise AppError(UNREADABLE)
        data = stream.read(MAX_OVERRIDE + 1)
        if len(data) > MAX_OVERRIDE or b'\0' in data:
            raise AppError(UNREADABLE)
        return data.decode('utf-8')


class Override:
    def __init__(self, path, glib):
        self.path = path
        self.glib = glib
        self.initial = read_override(path)
        self.keyfile = glib.KeyFile.new()
        if self.initial:
            flags = glib.KeyFileFlags.KEEP_COMMENTS | glib.KeyFileFlags.KEEP_TRANSLATIONS
            self.keyfile.load_from_data(self.initial, len(self.initial.encode('utf-8')), flags)
        self.has_context = self.keyfile.has_group(CONTEXT)
        keys = self.keyfile.get_keys(CONTEXT)[0] if self.has_context else []
        self.has_shared = SHARED in keys
        self.shares = self.keyfile.get_string_list(CONTEXT, SHARED) if self.has_shared else []
        comment = self.keyfile.get_comment(CONTEXT, SHARED) if self.has_shared else None
        self.comments = comment.split('\n') if comment is not None else []
        self.network = [share for share in self.shares if share in ('network', '!network')]
        self.managed = None
        if self.network == ['!network'] and self.comments:
            marker = self.comments[-1].removeprefix(MARKER)
            if self.comments[-1].startswith(MARKER) and marker in RESTORE:
                self.managed = marker
        self.reason = ''
        if len(self.network) > 1 or keys.count(SHARED) > 1 or any(
                share.startswith(('if:network:', 'if:!network:')) for share in self.shares):
            self.reason = OTHER_POLICY
        elif self.network == ['!network'] and self.managed is None:
            self.reason = OTHER_BLOCK

    @property
    def allowed(self):
        return '!network' not in self.network

    def set_allowed(self, allowed):
        if self.reason:
            if allowed != self.allowed:
                raise AppError(self.reason)
            return
        if allowed == self.allowed:
            return
        shares = self.shares.copy()
        if allowed:
            index = shares.index('!network')
            if self.managed == 'network':
                shares[index] = 'network'
            else:
                del shares[index]
            comments = self.comments[:-1]
        else:
            if self.network:
                restore = 'network'
                shares[shares.index('network')] = '!network'
            else:
                restore = 'absent-file' if self.initial is None else 'absent-context'
                if self.has_shared:
                    restore = 'default'
                elif self.has_context:
                    restore = 'absent-key'
                shares.append('!network')
            comments = [*self.comments, MARKER + restore]
        if self.has_shared:
            self.keyfile.remove_comment(CONTEXT, SHARED)
        if shares or self.managed in ('network', 'default'):
            self.keyfile.set_string_list(CONTEXT, SHARED, shares)
            if comments:
                self.keyfile.set_comment(CONTEXT, SHARED, '\n'.join(comments))
        else:
            self.keyfile.remove_key(CONTEXT, SHARED)
            if self.managed in ('absent-file', 'absent-context') and not self.keyfile.get_keys(CONTEXT)[0]:
                self.keyfile.remove_group(CONTEXT)
        data, _ = self.keyfile.to_data()
        if read_override(self.path) != self.initial:
            raise AppError('This app’s permissions changed. Try again.')
        if not data and self.managed == 'absent-file':
            self.path.unlink()
            return
        flags = self.glib.FileSetContentsFlags.CONSISTENT | self.glib.FileSetContentsFlags.DURABLE
        self.glib.file_set_contents_full(str(self.path), data.encode('utf-8'), flags, 0o600)


def app_rows(directory, names, glib):
    rows = []
    for identifier, name in sorted(names.items(), key=lambda item: (item[1].casefold(), item[0])):
        status = 'unavailable'
        try:
            override = Override(directory / identifier, glib)
            allowed, reason = override.allowed, override.reason
            status = 'external' if reason else 'default' if allowed else 'blocked'
        except (OSError, ValueError, AppError, glib.Error):
            allowed, reason = False, UNREADABLE
        rows.append(dict(id=identifier, name=name, allowed=allowed, editable=not reason,
                         default=status == 'default', status=status, reason=reason))
    return rows


def change(directory, identifier, allowed, glib):
    directory.mkdir(mode=0o700, parents=True, exist_ok=True)
    descriptor = os.open(directory, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        # Serialize Settings and CLI writes. Flatpak's own tool publishes by atomic replace.
        fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
        Override(directory / identifier, glib).set_allowed(allowed)
    except BlockingIOError:
        raise AppError('Another app permission is changing. Try again.') from None
    finally:
        os.close(descriptor)


def request(message):
    op = message.get('op') if isinstance(message, dict) else None
    if op not in ('apps', 'app'):
        return dict(apps=[], error='Unknown app network action.')
    identifier = message.get('id')
    allowed = message.get('allowed')
    if op == 'app' and (not valid_id(identifier) or type(allowed) is not bool):
        return dict(apps=[], error='Choose an installed Flatpak app and try again.')
    if not os.getuid() or os.getuid() != os.geteuid():
        return dict(apps=[], error='Open app network settings as the account that uses these apps.')
    if not os.access(FLATPAK, os.X_OK):
        note = 'Set up Flatpak in Store to use app network controls.'
        return dict(apps=[], appsNote=note, error=note if op == 'app' else '')
    try:
        from gi.repository import GLib
    except (ImportError, ValueError):
        return dict(apps=[], error='Could not read Flatpak permissions. Try again.')
    try:
        names = installed_apps()
    except AppError as error:
        return dict(apps=[], error=str(error))
    directory = override_directory(GLib)
    error = ''
    if op == 'app':
        if identifier not in names:
            error = 'This Flatpak app is no longer installed.'
        else:
            try:
                change(directory, identifier, allowed, GLib)
            except AppError as failure:
                error = str(failure)
            except (OSError, ValueError, GLib.Error):
                error = 'Could not change this app’s Flatpak permissions. Try again.'
    return dict(apps=app_rows(directory, names, GLib), error=error)
