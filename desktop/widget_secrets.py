# SPDX-License-Identifier: GPL-2.0-or-later
"""Keys a widget's data source asks for, such as an API key the owner got from that service.

A key lives in the desktop keyring and nowhere else: not in widget.json, not in the widget
registry, not in an exported bundle and never inside the sandbox that runs source.py. The broker
reads it only to fill the one address or header that the widget declared for the key's host.
"""
from __future__ import annotations

import json
import os
import threading
from contextlib import closing
from pathlib import Path

APPLICATION = 'org.lumenstep.Widgets'
MAX_SECRET_CHARS = 512
TEST_ENV = 'LUMEN_WIDGET_SECRETS_TEST'   # a test session names a JSON file that stands in for the keyring
# To the person the keyring is their saved passwords. No sentence they read says "keyring".
UNAVAILABLE = ('Your saved passwords are not available, so the key was not saved. '
               'Unlock them or sign in again, then try again.')
LOCKED = 'Your saved passwords are locked. Unlock them to use this key.'


class SecretError(Exception):
    """A problem the owner can act on, written for the back of the card."""


def clean(value: object) -> str:
    """The key as it will be sent. Raises `SecretError` for one no service would accept."""
    text = str(value or '').strip()
    if not text:
        raise SecretError('Paste the key first.')
    if len(text) > MAX_SECRET_CHARS or any(ord(ch) < 32 or ord(ch) == 127 for ch in text):
        raise SecretError(f'A key is one line of at most {MAX_SECRET_CHARS} characters.')
    return text


class MemoryStore:
    """Keys kept for this session only. Preview and demo sessions never touch the owner's keyring.

    Every key is kept with the host it was entered for and is given out for that host alone, so a
    widget whose files change cannot redirect a key the owner typed for somewhere else.
    """

    may_wait = False    # for a person, or for another program

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._items: dict[str, dict[str, list[str]]] = {}     # widget id -> setting id -> [key, host]

    def get(self, widget_id: str, key: str, host: str) -> str:
        with self._lock:
            value, kept_for = self._items.get(widget_id, {}).get(key, ('', ''))
            return value if host and kept_for == host else ''

    def known(self, widget_id: str, key: str, host: str) -> bool:
        """Whether a key is saved, answered from memory: safe to call while drawing."""
        return bool(self.get(widget_id, key, host))

    def put(self, widget_id: str, key: str, value: str, host: str, label: str = '') -> None:
        del label
        value = clean(value)
        if not host:
            raise SecretError('This widget does not say where the key goes, so it was not saved.')
        with self._lock:
            self._items.setdefault(widget_id, {})[key] = [value, host]
            self._saved()

    def drop(self, widget_id: str) -> None:
        with self._lock:
            if self._items.pop(widget_id, None) is not None:
                self._saved()

    def _saved(self) -> None:
        pass


class FileStore(MemoryStore):
    """A test session's stand-in keyring: one private JSON file."""

    def __init__(self, path: Path) -> None:
        super().__init__()
        self.path = path
        try:
            saved = json.loads(path.read_text(encoding='utf-8'))
        except (OSError, ValueError):
            saved = {}
        if isinstance(saved, dict):
            self._items = {str(wid): {str(key): [str(part) for part in pair] for key, pair in keys.items()
                                      if isinstance(pair, list) and len(pair) == 2}
                           for wid, keys in saved.items() if isinstance(keys, dict)}

    def _saved(self) -> None:
        self.path.parent.mkdir(parents=True, exist_ok=True)
        self.path.touch(mode=0o600, exist_ok=True)
        self.path.write_text(json.dumps(self._items) + '\n', encoding='utf-8')


class KeyringStore:
    """The owner's Secret Service keyring. A read never raises a prompt; saving a key may ask to unlock."""

    may_wait = True

    def __init__(self) -> None:
        self._lock = threading.Lock()           # for `_known`, never held while the keyring is asked
        self._keyring_lock = threading.Lock()   # one request to the keyring at a time
        self._known: dict[tuple[str, str, str], str] = {}

    @staticmethod
    def _attributes(widget_id: str, key: str = '', host: str = '') -> dict[str, str]:
        attributes = {'application': APPLICATION, 'widget': widget_id}
        if key:
            attributes['setting'] = key
        if host:
            attributes['host'] = host
        return attributes

    def _with_collection(self, work, *, may_prompt: bool):
        try:
            import secretstorage
        except ImportError as exc:
            raise SecretError(UNAVAILABLE) from exc
        try:
            with closing(secretstorage.dbus_init()) as bus:
                # Only saving a key may create the keyring, which asks for a password. A read uses the
                # one that is there or reports that there is none.
                if may_prompt:
                    collection = secretstorage.get_default_collection(bus)
                else:
                    try:
                        collection = secretstorage.Collection(bus)
                    except secretstorage.exceptions.ItemNotFoundException:
                        return None     # no keyring has been made yet, so nothing is kept in one
                if collection.is_locked() and (not may_prompt or collection.unlock()):
                    raise SecretError(LOCKED)
                return work(collection)
        except SecretError:
            raise
        except Exception as exc:        # no keyring service, a lost bus, or an answer that makes no sense
            raise SecretError(UNAVAILABLE) from exc

    def get(self, widget_id: str, key: str, host: str) -> str:
        if not host:
            return ''
        entry = (widget_id, key, host)

        def read(collection) -> str:
            item = next(iter(collection.search_items(self._attributes(*entry))), None)
            return item.get_secret().decode('utf-8', errors='replace') if item is not None else ''

        with self._lock:
            if entry in self._known:
                return self._known[entry]
        with self._keyring_lock:
            with self._lock:
                if entry in self._known:
                    return self._known[entry]
            value = self._with_collection(read, may_prompt=False) or ''
            with self._lock:
                self._known[entry] = value
            return value

    def known(self, widget_id: str, key: str, host: str) -> bool:
        with self._lock:
            return bool(self._known.get((widget_id, key, host)))

    def put(self, widget_id: str, key: str, value: str, host: str, label: str = '') -> None:
        value = clean(value)
        if not host:
            raise SecretError('This widget does not say where the key goes, so it was not saved.')

        def save(collection) -> None:
            for item in list(collection.search_items(self._attributes(widget_id, key))):
                item.delete()       # a key kept for another host does not outlive its replacement
            collection.create_item(label or 'LumenStep widget key', self._attributes(widget_id, key, host),
                                   value.encode('utf-8'), replace=True)

        with self._keyring_lock:
            self._with_collection(save, may_prompt=True)
            with self._lock:
                for known in [entry for entry in self._known if entry[:2] == (widget_id, key)]:
                    del self._known[known]
                self._known[(widget_id, key, host)] = value

    def drop(self, widget_id: str) -> None:
        def remove(collection) -> None:
            for item in list(collection.search_items(self._attributes(widget_id))):
                item.delete()

        with self._keyring_lock:
            with self._lock:
                for known in [entry for entry in self._known if entry[0] == widget_id]:
                    del self._known[known]
            self._with_collection(remove, may_prompt=False)


def open_store(personal: bool) -> MemoryStore | KeyringStore:
    """The keyring for an installed session, a file for a test session, memory for Preview."""
    fixture = os.environ.get(TEST_ENV)
    if fixture:
        return FileStore(Path(fixture))
    return KeyringStore() if personal else MemoryStore()
