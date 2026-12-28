# SPDX-License-Identifier: GPL-2.0-or-later
"""Local checkout summary for the Assistant window, using Lumen's Git panel rules."""
from collections import Counter
from pathlib import Path

from console_git_repo import Repo


def inspect_repository(path: str | Path) -> dict:
    """Keep filenames, other checkout paths and lock reasons out of the window protocol."""
    if not Path('/usr/bin/git').is_file():
        return dict(ok=False, error='Install Git to inspect this project.')
    try:
        if Path(path).is_symlink():
            raise ValueError
        repo = Repo(path)
        branch, head = repo.revision()
        changes = Counter(state for state, _ in repo.changes())
        upstream = None
        if branch and head:
            try:
                counts = repo.git('rev-list', '--left-right', '--count', 'HEAD...@{upstream}', '--').split()
                if len(counts) == 2 and all(part.isdigit() for part in counts):
                    upstream = dict(ahead=int(counts[0]), behind=int(counts[1]))
            except ValueError:
                pass  # No tracking branch, or its history is unavailable locally.
        rows = []
        for tree in repo.worktrees():
            name = ''.join(c if c.isprintable() else '?' for c in tree.branch)
            rows.append(dict(current=tree.path == str(repo.root), locked=tree.locked,
                             detached=not tree.branch, branch=name or None))
        if repo.revision() != (branch, head):
            return dict(ok=False, error='The branch changed. Check Git again.')
        return dict(ok=True, branch=branch or None, detached=not branch, head=head[:12] if not branch else None,
                    changed=dict(staged=changes['Staged'], modified=changes['Changed'],
                                 untracked=changes['New'], conflicts=changes['Conflict']),
                    upstream=upstream, worktrees=rows)
    except (OSError, RuntimeError, ValueError):
        return dict(ok=False, error='Choose a Git checkout root. Use Terminal for custom filters or configuration.')
