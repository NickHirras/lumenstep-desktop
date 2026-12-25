# SPDX-License-Identifier: GPL-2.0-or-later
"""Console AI destinations. Only the managed inference worker runs offline."""
import os
from pathlib import Path

import console_storage as storage


BLOCKED = 'Local Only is on. Start a new chat with On This Device or change Local Only in /models.'
UNAVAILABLE = 'Local Only is on. Install a model in System Settings → Actions & AI.'


def _directory(*, create=False):
    root = Path(os.getenv('XDG_CONFIG_HOME') or Path.home()/'.config')
    return storage.private_directory(root/'lumenstep/console', 'preference', create=create,
                                     nonblocking=True, shared=not create)


def local_only() -> bool:
    """A missing preference defaults to off. Only an exact false can turn it off."""
    try:
        with _directory() as fd:
            raw, _ = storage.read(fd, 'local-only', 'preference', 5)
            return raw not in (None, b'false')
    except (OSError, ValueError, RuntimeError):
        return True


def set_local_only(value: bool) -> None:
    if type(value) is not bool:
        raise ValueError('Choose on or off for Local Only.')
    with _directory(create=True) as fd:
        storage.publish(fd, 'local-only', b'true' if value else b'false', replace=True)


def managed(provider_id, protocol):
    # Match the actual route in assistant_drivers and local_models.generate.
    # An arbitrary agent name, test fixture or loopback service is insufficient.
    return protocol == 'inference' and provider_id == 'local'
