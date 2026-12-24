# SPDX-License-Identifier: GPL-2.0-or-later
"""Widget keys in a real Secret Service keyring.

Run by desktop/widgets-test in a throwaway container, on a private session bus with a keyring made for
the run. It writes to the default keyring, so it refuses to start anywhere else.
"""
from __future__ import annotations

import os
import sys
from contextlib import closing
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate(integration=True)

import widget_secrets

HOST, OTHER = 'api.acme.example', 'other.example'


def main() -> None:
    if os.environ.get('LUMEN_WIDGET_KEYRING_TEST') != '1':
        raise SystemExit('Run this through desktop/widgets-test. It writes to the default keyring.')
    import secretstorage

    store = widget_secrets.KeyringStore()
    assert store.get('w1', 'api_key', HOST) == '' and not store.known('w1', 'api_key', HOST)
    store.put('w1', 'api_key', 'k3y-fixture-91', HOST, 'Acme Reading · API key')

    # Another process starts with nothing remembered and reads the keyring.
    fresh = widget_secrets.KeyringStore()
    assert not fresh.known('w1', 'api_key', HOST), 'a snapshot must not wait on the keyring'
    assert fresh.get('w1', 'api_key', HOST) == 'k3y-fixture-91'
    assert fresh.known('w1', 'api_key', HOST)
    assert fresh.get('w1', 'api_key', OTHER) == '', 'a key is released only for the host it was entered for'
    assert fresh.get('w2', 'api_key', HOST) == '', 'a key belongs to one widget'

    # A replacement for another host leaves nothing behind for the first.
    store.put('w1', 'api_key', 'second-key', OTHER)
    again = widget_secrets.KeyringStore()
    assert again.get('w1', 'api_key', HOST) == '' and again.get('w1', 'api_key', OTHER) == 'second-key'
    with closing(secretstorage.dbus_init()) as bus:
        items = list(secretstorage.get_default_collection(bus).search_items({'application': widget_secrets.APPLICATION}))
        assert [item.get_attributes() for item in items] == [
            {'application': widget_secrets.APPLICATION, 'widget': 'w1', 'setting': 'api_key', 'host': OTHER}], items

    for bad in ('two\nlines', ' ', 'x' * (widget_secrets.MAX_SECRET_CHARS + 1)):
        try:
            store.put('w1', 'api_key', bad, OTHER)
        except widget_secrets.SecretError:
            continue
        raise AssertionError(f'{bad[:12]!r} was accepted as a key')
    assert widget_secrets.KeyringStore().get('w1', 'api_key', OTHER) == 'second-key', 'a refused key replaced a good one'

    again.drop('w1')
    assert widget_secrets.KeyringStore().get('w1', 'api_key', OTHER) == ''
    with closing(secretstorage.dbus_init()) as bus:
        assert not list(secretstorage.get_default_collection(bus).search_items({'application': widget_secrets.APPLICATION}))
    print('Widget keys: saved, read back by a new process, kept to one host and one widget, replaced and removed.')


if __name__ == '__main__':
    main()
