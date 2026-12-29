# SPDX-License-Identifier: GPL-2.0-or-later
"""Where an account keeps sign-ins and keys. Nothing that reads files for a person or an agent goes there."""
from __future__ import annotations

from functools import lru_cache
import os
from pathlib import Path
import time
from urllib.parse import unquote

_PROTECTED_REL_PREFIXES: tuple[str, ...] = (
    '.ssh',
    '.gnupg',
    '.aws',
    '.kube',
    '.docker',
    '.netrc',
    '.git-credentials',
    '.npmrc',
    '.pypirc',
    '.pgpass',
    '.password-store',
    '.pki',
    '.mozilla',
    '.thunderbird',
    '.config/BraveSoftware',
    '.config/chromium',
    '.config/evolution',
    '.config/gcloud',
    '.config/gh',
    '.config/git/credentials',
    '.config/goa-1.0',
    '.config/google-chrome',
    '.config/rclone',
    '.local/share/keyrings',
    '.local/share/gnupg',
    '.config/lumenstep-mcp.json',
    '.config/lumenstep-assistant.json',
    '.t3/userdata',
    '.claude/.credentials.json',
    '.codex/auth.json',
    '.grok/auth.json',
    '.grok/credentials.json',
    '.copilot/config.json',
)


def _base(variable: str, home: str | Path, usual: str) -> Path:
    value = os.environ.get(variable)
    return Path(value) if value else Path(home) / usual


def assistant_history(home: str | Path) -> Path:
    """The folder of Assistant's `threads.json`."""
    return _base('XDG_DATA_HOME', home, '.local/share') / 'lumenstep/assistant'


def assistant_steps(home: str | Path) -> Path:
    """What agents ran and got back."""
    return _base('XDG_STATE_HOME', home, '.local/state') / 'lumenstep/assistant-steps'


def preview_steps(runtime: str | Path) -> Path:
    return Path(runtime) / 'lumen-assistant-steps'


def assistant_usage(home: str | Path, runtime: str | Path, *, personal: bool) -> Path:
    """What was left of each agent's limits when it was last asked. It is in a folder of records, and so protected as one."""
    return (assistant_history(home) if personal else preview_steps(runtime)) / 'usage.json'


@lru_cache(maxsize=8)
def _records(home: str, _data, _state, runtime: str, _second: int) -> tuple[Path, ...]:
    # A program may have been started without the variables that the session has.
    usual = (Path(home) / '.local/share/lumenstep/assistant', Path(home) / '.local/state/lumenstep/assistant-steps')
    places = {*usual, assistant_history(home), assistant_steps(home), *([preview_steps(runtime)] if runtime else [])}
    return tuple(place.resolve() for place in places)


def assistant_records(home: str | Path) -> tuple[Path, ...]:
    """Where Assistant keeps conversations. They are its own records, and no agent's tool reads them in any mode."""
    env = os.environ
    return _records(str(home), env.get('XDG_DATA_HOME'), env.get('XDG_STATE_HOME'),
                    env.get('LUMEN_RUN') or env.get('XDG_RUNTIME_DIR') or '', int(time.monotonic()))


def is_assistant_record(target: str | Path, home: str | Path) -> bool:
    """`target` is resolved."""
    target = Path(target)
    return any(target == place or place in target.parents for place in assistant_records(home))


RECORDS_REFUSED = 'Assistant’s own conversations and their details are not for agents to read or change, in any mode.'


def named_record(value, home: str | Path) -> bool:
    """Whether some text in `value`, at any depth, is the path of one of Assistant's records."""
    if isinstance(value, dict):
        return any(named_record(item, home) for item in value.values())
    if isinstance(value, (list, tuple)):
        return any(named_record(item, home) for item in value)
    if not isinstance(value, str) or not 0 < len(value) <= 4096 or '\0' in value:
        return False
    text = value.strip()
    if text.startswith('file://'):
        text = unquote(text[7:])
    if '/' not in text:
        return False
    if text.startswith('~/'):
        text = text[2:]
    try:
        return is_assistant_record((Path(home) / text).resolve(), home)
    except (OSError, RuntimeError, ValueError):
        return False


def without_records(value, home: str | Path):
    """A tool's result without the entries of lists that are about one of Assistant's records."""
    if isinstance(value, dict):
        return {key: without_records(item, home) for key, item in value.items()}
    if isinstance(value, list):
        return [without_records(item, home) for item in value
                if not named_record([v for v in item.values() if isinstance(v, str)] if isinstance(item, dict) else item, home)]
    return value


def is_protected_credential_path(target: str | Path, home: Path | None = None) -> bool:
    """Return True when `target` points inside sensitive credential storage."""
    base_home = (home or Path.home()).resolve()
    try:
        resolved = Path(target).expanduser().resolve()
    except OSError:
        return True
    if resolved == Path('/etc/shadow') or resolved == Path('/etc/gshadow'):
        return True
    if is_assistant_record(resolved, base_home):
        return True
    try:
        rel = resolved.relative_to(base_home).as_posix()
    except ValueError:
        return False
    for prefix in _PROTECTED_REL_PREFIXES:
        if rel == prefix or rel.startswith(prefix + '/'):
            return True
    name = resolved.name.lower()
    if name in ('id_rsa', 'id_ed25519', 'id_ecdsa', 'antigravity-oauth-token'):
        return True
    return False
