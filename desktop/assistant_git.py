# SPDX-License-Identifier: GPL-2.0-or-later
"""Local checkout summary for the Assistant window, using Lumen's Git panel rules."""
from collections import Counter
from pathlib import Path
import os
import re
import threading
import time
import uuid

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


_BRANCH_NAME = re.compile(r'^[A-Za-z0-9][A-Za-z0-9._/-]{0,119}$')
WORKTREE_WARNING = ('This creates a separate checkout beside the selected project. The original checkout '
                    'may be shared with other chats and keeps its uncommitted changes. The new chat '
                    'will be attached to this worktree only. Nothing is deleted.')
_review_lock = threading.Lock()
_reviews: dict[str, tuple] = {}


def worktree_choices(path: str | Path) -> dict:
    """Return local branch choices for a reviewed, isolated Assistant worktree."""
    try:
        repo = Repo(path)
        branch, head = repo.revision()
        branches = repo.branches()
        checked = {tree.branch for tree in repo.worktrees() if tree.branch}
        choices = [dict(name=name, current=name == branch, checked_out=name in checked,
                        available=bool(oid) and name not in checked)
                   for name, oid in branches]
        if repo.revision() != (branch, head):
            raise ValueError
        return dict(ok=True, current=branch or None, branches=choices,
                    project_root=str(repo.root))
    except (OSError, RuntimeError, ValueError):
        return dict(ok=False, error='Choose a Git checkout with a committed local branch.')


def _validated_plan(repo: Repo, branch: str, new_branch: bool, start_branch: str | None) -> dict:
    if not isinstance(branch, str) or not _BRANCH_NAME.fullmatch(branch):
        raise ValueError('Use a valid local branch name.')
    repo.git('check-ref-format', 'refs/heads/' + branch)
    rows = dict(repo.branches())
    trees = repo.worktrees()
    occupied = {tree.branch for tree in trees if tree.branch}
    if new_branch:
        if branch in rows:
            raise ValueError('That branch already exists. Choose an existing branch or another name.')
        start = start_branch or repo.revision()[0]
        if not start or start not in rows:
            raise ValueError('Choose a local branch with a commit to start from.')
        base_head = rows[start]
    else:
        if branch not in rows:
            raise ValueError('That local branch no longer exists. Refresh the branch list.')
        if branch in occupied:
            raise ValueError('That branch is already checked out. Choose another branch.')
        start = branch
        base_head = rows[branch]
    if not base_head or not re.fullmatch(r'[0-9a-f]{40}(?:[0-9a-f]{24})?', base_head):
        raise ValueError('Create a first commit before adding a worktree.')
    folder_name = re.sub(r'[^A-Za-z0-9._-]+', '-', branch).strip('.-')[:80]
    if not folder_name:
        raise ValueError('Choose a branch with a usable folder name.')
    destination = repo.root.with_name(repo.root.name + '-' + folder_name)
    if os.path.lexists(destination):
        raise ValueError('The worktree folder already exists. Choose another branch name.')
    return dict(branch=branch, new_branch=bool(new_branch), start_branch=start,
                head=base_head, path=str(destination), project_root=str(repo.root))


def review_worktree_creation(path: str | Path, branch: str, *, new_branch: bool = False,
                             start_branch: str | None = None) -> dict:
    """Build the exact consequence shown before creating a linked checkout."""
    try:
        repo = Repo(path)
        plan = _validated_plan(repo, branch, new_branch, start_branch)
        return dict(ok=True, **plan, warning=WORKTREE_WARNING)
    except (OSError, RuntimeError, ValueError):
        return dict(ok=False, error='The project or branch changed. Refresh and review the worktree again.')


def create_worktree(path: str | Path, branch: str, *, new_branch: bool = False,
                    start_branch: str | None = None, destination: str | None = None,
                    expected_head: str | None = None) -> dict:
    """Create only the reviewed linked checkout; never remove or alter the source checkout."""
    try:
        repo = Repo(path)
        plan = _validated_plan(repo, branch, new_branch, start_branch)
        if destination != plan['path'] or expected_head != plan['head']:
            raise ValueError
        if new_branch:
            repo.git('worktree', 'add', '-b', branch, '--', plan['path'], plan['head'])
        else:
            repo.git('worktree', 'add', '--', plan['path'], branch)
        linked = Repo(plan['path'])
        linked_branch, linked_head = linked.revision()
        if linked_branch != branch or linked_head != plan['head']:
            raise ValueError
        return dict(ok=True, branch=branch, path=plan['path'], project_root=plan['project_root'])
    except (OSError, RuntimeError, ValueError):
        return dict(ok=False, error='Could not create the reviewed worktree. Refresh Git and review it again.')


def dispatch_worktree(broker, msg: dict, conn=None) -> None:
    """Handle one reviewed worktree UI request on the broker's worker thread."""
    op = str(msg.get('op') or '')
    tid = str(msg.get('thread_id') or '')
    path = str(msg.get('path') or '')
    request = msg.get('request')
    base = dict(op='worktree_created' if op == 'create_worktree' else op,
                thread_id=tid, path=path)
    if isinstance(request, int) and not isinstance(request, bool):
        base['request'] = request
    try:
        from lumen_mcp import is_protected_credential_path
        if op not in ('worktree_choices', 'worktree_review', 'create_worktree') or not broker._git_folder_allowed(tid, path):
            raise ValueError
        if is_protected_credential_path(path, broker.home_dir):
            raise ValueError
        if op == 'worktree_choices':
            result = worktree_choices(path)
        elif op == 'worktree_review':
            result = review_worktree_creation(path, msg.get('branch'),
                new_branch=msg.get('new_branch') is True,
                start_branch=str(msg.get('start_branch') or '') or None)
            if result.get('ok'):
                with _review_lock:
                    now = time.monotonic()
                    for token, row in tuple(_reviews.items()):
                        if row[-1] < now:
                            _reviews.pop(token, None)
                    token = uuid.uuid4().hex
                    identity = Repo(path).identity
                    _reviews[token] = (id(broker), tid, path, result['branch'], result['new_branch'],
                                       result['start_branch'], result['path'], result['head'], identity, now + 300)
                    while len(_reviews) > 256:
                        _reviews.pop(next(iter(_reviews)))
                result = {**result, 'review_id': token}
        else:
            token = str(msg.get('review_id') or '')
            with _review_lock:
                approved = _reviews.pop(token, None)
            if not approved or approved[:8] != (id(broker), tid, path, str(msg.get('branch') or ''),
                    msg.get('new_branch') is True, str(msg.get('start_branch') or '') or
                    str(msg.get('branch') or ''), str(msg.get('destination') or ''),
                    str(msg.get('expected_head') or '')):
                raise ValueError
            if approved[-1] < time.monotonic():
                raise ValueError
            if Repo(path).identity != approved[8]:
                raise ValueError
            result = create_worktree(path, msg.get('branch'),
                new_branch=msg.get('new_branch') is True,
                start_branch=str(msg.get('start_branch') or '') or None,
                destination=str(msg.get('destination') or ''),
                expected_head=str(msg.get('expected_head') or ''))
        if not result.get('ok'):
            broker._reply(conn, {**base, **result})
            return
        if not broker._git_folder_allowed(tid, path):
            error = ('The attached project changed. The worktree was created but not attached.'
                     if op == 'create_worktree' else
                     'The attached project changed. Nothing was attached to a new thread.')
            broker._reply(conn, {**base, 'ok': False, 'error': error})
            return
        if op == 'create_worktree' and Repo(path).identity != approved[8]:
            broker._reply(conn, {**base, 'ok': False,
                                 'error': 'The source checkout changed. The worktree was created but not attached.'})
            return
        if op != 'create_worktree':
            reply = {**result, **base}
            if op == 'worktree_review':
                reply['worktree_path'] = result['path']
            broker._reply(conn, reply)
            return
        destination = str(result['path'])
        if is_protected_credential_path(destination, broker.home_dir):
            broker._reply(conn, {**base, 'ok': False,
                                 'error': 'This worktree location is protected and cannot be attached.'})
            return
        with broker._lock:
            source = broker._find_thread_locked(tid)
            if (not source or source.get('archived') or path not in source.get('attached_folders', ())
                    or broker._presentation_hidden or broker.lock_path.exists()):
                broker._reply(conn, {**base, 'ok': False,
                                     'error': 'The original project is no longer attached. The worktree was created but not attached.'})
                return
            previous_active = broker.active_thread_id
            thread = broker._create_thread_locked(provider=str(source.get('provider') or '') or None,
                                                  scratch=True, tools=True, persist=False)
            thread.update(title='Worktree · ' + str(result['branch']), mode='safe', cwd=destination,
                          attached_folders=[destination], project_root=source.get('project_root') or path,
                          worktree_branch=str(result['branch']))
            broker.active_thread_id = thread['id']
            if broker._save_threads_locked() is False:
                broker.threads.remove(thread)
                broker.active_thread_id = previous_active
                broker._reply(conn, {**base, 'ok': False,
                                     'error': 'The worktree was created, but the new thread could not be saved.'})
                return
        broker._reply(conn, {**base, 'op': 'worktree_created', 'ok': True,
                             'branch': result['branch'], 'worktree_path': destination,
                             'project_root': path, 'new_thread_id': thread['id']})
        broker._broadcast_state(raise_window=True)
    except (OSError, RuntimeError, ValueError, ImportError):
        broker._reply(conn, {**base, 'ok': False,
                             'error': 'The project or branch changed. Refresh Git and review the worktree again.'})
