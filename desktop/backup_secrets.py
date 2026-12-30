# SPDX-License-Identifier: GPL-2.0-or-later
"""Saved backup drive passwords in the desktop keyring.

Passwords live in the Login keyring and nowhere else: not in history.json,
not in argv, not in environment variables, and never in logs. Background
reads never trigger an unlock prompt or create a keyring.
"""
from __future__ import annotations

from contextlib import closing
import json
import os
from pathlib import Path
import threading
import uuid

APPLICATION = 'org.lumenstep.Backups'
MAX_SECRET_CHARS = 512
TEST_ENV = 'LUMEN_BACKUP_SECRETS_TEST'

UNAVAILABLE = 'Your saved passwords are not available right now.'
LOCKED = 'Your saved passwords are locked.'


class SecretError(Exception):
    """A plain-language problem with saving or reading a backup drive password."""


def clean(value: object) -> str:
    """Validate a backup drive password without stripping intentional spaces."""
    if not isinstance(value, str) or not value:
        raise SecretError('Enter a password to save.')
    if len(value) > MAX_SECRET_CHARS or any(ch in ('\x00', '\r', '\n') for ch in value):
        raise SecretError(f'A password is one line of at most {MAX_SECRET_CHARS} characters.')
    return value


class MemoryStore:
    """In-memory store used in Preview and test sessions."""

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._items: dict[str, str] = {}

    def get(self, drive_uuid: str) -> str:
        key = str(drive_uuid or '').strip()
        if not key:
            return ''
        with self._lock:
            return self._items.get(key, '')

    def known(self, drive_uuid: str) -> bool:
        return bool(self.get(drive_uuid))

    def put(self, drive_uuid: str, password: str, label: str = '') -> bool:
        del label
        key = str(drive_uuid or '').strip()
        if not key:
            return False
        pw = clean(password)
        with self._lock:
            self._items[key] = pw
            self._saved()
        return True

    def drop(self, drive_uuid: str) -> None:
        key = str(drive_uuid or '').strip()
        if not key:
            return
        with self._lock:
            if self._items.pop(key, None) is not None:
                self._saved()

    def _saved(self) -> None:
        pass


class FileStore(MemoryStore):
    """Private 0600 JSON stand-in keyring for headless tests."""

    def __init__(self, path: Path) -> None:
        super().__init__()
        self.path = Path(path)
        try:
            raw = json.loads(self.path.read_text(encoding='utf-8'))
        except (OSError, ValueError):
            raw = {}
        if isinstance(raw, dict):
            self._items = {str(k): str(v) for k, v in raw.items() if isinstance(k, str) and isinstance(v, str)}

    def _saved(self) -> None:
        self.path.parent.mkdir(parents=True, exist_ok=True)
        tmp = self.path.parent / f'.{self.path.name}.{os.getpid()}.{uuid.uuid4().hex[:8]}.tmp'
        flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, 'O_NOFOLLOW', 0)
        fd = os.open(tmp, flags, 0o600)
        try:
            with os.fdopen(fd, 'w', encoding='utf-8') as handle:
                fd = -1
                json.dump(self._items, handle)
                handle.write('\n')
                handle.flush()
                os.fchmod(handle.fileno(), 0o600)
                os.fsync(handle.fileno())
            os.replace(tmp, self.path)
        except BaseException:
            if fd >= 0:
                try:
                    os.close(fd)
                except OSError:
                    pass
            try:
                os.unlink(tmp)
            except OSError:
                pass
            raise


class KeyringStore:
    """Secret Service Login keyring store. Reads never prompt or create a keyring."""

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._keyring_lock = threading.Lock()
        self._known: dict[str, str] = {}

    @staticmethod
    def _attributes(drive_uuid: str) -> dict[str, str]:
        return {'application': APPLICATION, 'drive_uuid': str(drive_uuid)}

    def _with_collection(self, work, *, may_prompt: bool):
        try:
            import secretstorage
        except ImportError as exc:
            raise SecretError(UNAVAILABLE) from exc
        try:
            with closing(secretstorage.dbus_init()) as bus:
                if may_prompt:
                    collection = secretstorage.get_default_collection(bus)
                else:
                    try:
                        collection = secretstorage.Collection(bus)
                    except secretstorage.exceptions.ItemNotFoundException:
                        return None
                if collection.is_locked() and (not may_prompt or collection.unlock()):
                    raise SecretError(LOCKED)
                return work(collection)
        except SecretError:
            raise
        except Exception as exc:
            raise SecretError(UNAVAILABLE) from exc

    def get(self, drive_uuid: str) -> str:
        key = str(drive_uuid or '').strip()
        if not key:
            return ''
        with self._lock:
            if key in self._known:
                return self._known[key]
        with self._keyring_lock:
            with self._lock:
                if key in self._known:
                    return self._known[key]
            try:
                def read(collection) -> str:
                    item = next(iter(collection.search_items(self._attributes(key))), None)
                    return item.get_secret().decode('utf-8', errors='replace') if item is not None else ''

                result = self._with_collection(read, may_prompt=False)
            except SecretError:
                # Do not cache temporary locked/unavailable states so unlock retries succeed.
                return ''
            if result is None:
                return ''
            with self._lock:
                self._known[key] = result
            return result

    def known(self, drive_uuid: str) -> bool:
        key = str(drive_uuid or '').strip()
        if not key:
            return False
        with self._lock:
            return bool(self._known.get(key))

    def put(self, drive_uuid: str, password: str, label: str = '') -> bool:
        key = str(drive_uuid or '').strip()
        if not key:
            return False
        pw = clean(password)
        item_label = (label or 'LumenStep Backup Drive').strip() or 'LumenStep Backup Drive'

        def save(collection) -> None:
            for item in list(collection.search_items(self._attributes(key))):
                item.delete()
            collection.create_item(
                item_label,
                self._attributes(key),
                pw.encode('utf-8'),
                replace=True,
            )

        with self._keyring_lock:
            try:
                self._with_collection(save, may_prompt=True)
            except SecretError:
                return False
            with self._lock:
                self._known[key] = pw
            return True

    def drop(self, drive_uuid: str) -> None:
        key = str(drive_uuid or '').strip()
        if not key:
            return

        def remove(collection) -> None:
            for item in list(collection.search_items(self._attributes(key))):
                item.delete()

        with self._keyring_lock:
            with self._lock:
                self._known.pop(key, None)
            try:
                self._with_collection(remove, may_prompt=False)
            except SecretError:
                pass


def open_store(personal: bool) -> MemoryStore | KeyringStore:
    """Return a file stand-in in tests, Login keyring on personal installs, else memory."""
    fixture = (os.environ.get(TEST_ENV) or '').strip()
    if fixture:
        return FileStore(Path(fixture))
    return KeyringStore() if personal else MemoryStore()
