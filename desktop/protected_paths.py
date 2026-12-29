# SPDX-License-Identifier: GPL-2.0-or-later
"""Where an account keeps sign-ins and keys. Nothing that reads files for a person or an agent goes there."""
from __future__ import annotations

from pathlib import Path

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
    # Conversations, and what agents ran and got back. A command line can hold a token.
    '.local/share/lumenstep/assistant',
    '.local/state/lumenstep/assistant-steps',
    '.t3/userdata',
    '.claude/.credentials.json',
    '.codex/auth.json',
    '.grok/auth.json',
    '.grok/credentials.json',
    '.copilot/config.json',
)


def is_protected_credential_path(target: str | Path, home: Path | None = None) -> bool:
    """Return True when `target` points inside sensitive credential storage."""
    base_home = (home or Path.home()).resolve()
    try:
        resolved = Path(target).expanduser().resolve()
    except OSError:
        return True
    if resolved == Path('/etc/shadow') or resolved == Path('/etc/gshadow'):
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
