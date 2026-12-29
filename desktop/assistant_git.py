# SPDX-License-Identifier: GPL-2.0-or-later
"""Local checkout summary for the Assistant window, using Lumen's Git panel rules."""
from collections import Counter
from pathlib import Path
import os
import re
import stat
import subprocess
import tempfile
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
                    'will be attached to this worktree only.')
_review_lock = threading.Lock()
_action_lock = threading.Lock()
_CLEANUP_MARKER = 'lumen-assistant-worktree'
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
        result = dict(ok=True, branch=branch, path=plan['path'], project_root=plan['project_root'])
        if new_branch:
            token = uuid.uuid4().hex
            try:
                with (linked.directory / _CLEANUP_MARKER).open('x', encoding='ascii') as marker:
                    marker.write(token)
                result['cleanup_identity'] = [linked_head, [list(pair) for pair in linked.identity], token]
            except OSError:
                pass  # The created worktree is usable without automatic cleanup.
        return result
    except (OSError, RuntimeError, ValueError):
        return dict(ok=False, error='Could not create the reviewed worktree. Refresh Git and review it again.')


class _WorktreeProblem(ValueError):
    """A local, actionable refusal safe to show beside the composer."""


def _worktree_action_snapshot(project_root, worktree_path, branch, action):
    """Validate the pair and return the exact refs a later approval will act on."""
    original = Repo(project_root)
    linked = Repo(worktree_path)
    if (original.identity[-1] != linked.identity[-1] or str(linked.root) != str(worktree_path)
            or linked.root == original.root):
        raise ValueError
    rows = {tree.path: tree for tree in original.worktrees()}
    row = rows.get(str(linked.root))
    source_branch, source_head = linked.revision()
    target_branch, target_head = original.revision()
    if (not row or row.locked or row.prunable or not branch or row.branch != branch
            or source_branch != branch or not source_head or not target_branch or not target_head):
        raise ValueError
    if (linked.git('rev-parse', '--verify', 'refs/heads/' + branch).strip() != source_head
            or original.git('rev-parse', '--verify', 'refs/heads/' + target_branch).strip() != target_head):
        raise ValueError
    for checkout in (original, linked):
        if any((checkout.directory / name).exists() for name in (
                'MERGE_HEAD', 'CHERRY_PICK_HEAD', 'REVERT_HEAD', 'rebase-merge', 'rebase-apply', 'sequencer')):
            raise ValueError
        if checkout.changes():
            raise _WorktreeProblem('Commit or move pending changes in both checkouts first.')
    if action in ('cleanup', 'auto_cleanup'):
        # Git can remove ignored files from a clean checkout. Refuse even those.
        if linked.git('ls-files', '--others', '-z'):
            raise _WorktreeProblem('Move ignored files out of the worktree before removing it.')
        if action == 'auto_cleanup':
            _check_automatic_removal(linked, rows)
        elif original.git('merge-base', target_head, source_head).strip() != source_head:
            raise _WorktreeProblem('Merge this branch into the original checkout before removing it.')
        return original, linked, dict(branch=branch, head=source_head, target_branch=target_branch,
                                      target_head=target_head, kind='cleanup')
    if action != 'merge':
        raise ValueError
    keys = original.git('config', '--no-includes', '--name-only', '--list', '-z').lower().split('\0')
    if any(k.startswith(('merge.', 'core.attributesfile', 'gpg.')) or k.endswith('.mergeoptions') for k in keys):
        raise ValueError
    preview = original.git('merge-tree', '--write-tree', target_head, source_head, optional=True)
    if not re.fullmatch(r'[0-9a-f]{40}(?:[0-9a-f]{24})?\n', preview):
        raise _WorktreeProblem('Git could not merge cleanly. Resolve conflicts in Terminal.')
    # Unrelated ignored build directories are common. Check incoming paths for
    # collisions as well as asking Git to prevent overwrites at application time.
    incoming = original.git('diff', '--no-ext-diff', '--no-textconv', '--no-renames',
                            '--diff-filter=A', '--name-only', '-z', target_head, preview.strip(), '--')
    if any(os.path.lexists(original.root / name) for name in incoming.split('\0') if name):
        raise ValueError
    base = original.git('merge-base', target_head, source_head).strip()
    kind = 'fast-forward' if base == target_head else 'merge-commit'
    if base == source_head:
        raise _WorktreeProblem('This branch is already merged. You can remove its worktree.')
    return original, linked, dict(branch=branch, head=source_head, target_branch=target_branch,
                                  target_head=target_head, kind=kind)


def _check_automatic_removal(linked, worktrees):
    if any(Path(path).is_relative_to(linked.root) for path in worktrees if path != str(linked.root)):
        raise ValueError
    if any(os.path.lexists(linked.directory / name) for name in (
            'index.lock', 'HEAD.lock', 'MERGE_HEAD', 'CHERRY_PICK_HEAD', 'REVERT_HEAD',
            'AUTO_MERGE', 'BISECT_START', 'rebase-merge', 'rebase-apply', 'sequencer')):
        raise ValueError
    if linked.git('for-each-ref', 'refs/bisect', 'refs/rewritten', 'refs/worktree'):
        raise ValueError
    # Assume-unchanged and sparse entries can hide changes from both status
    # and worktree remove. Gitlinks can contain another checkout's data.
    entries = linked.git('ls-files', '-v', '--stage', '-z').split('\0')
    if any(entry and not entry.startswith(('H 100644 ', 'H 100755 ', 'H 120000 ')) for entry in entries):
        raise ValueError


def _upstream(linked, branch):
    branch_ref = 'refs/heads/' + branch
    row = linked.git('for-each-ref', '--count=1',
                     '--format=%(refname)%00%(upstream:remotename)%00%(upstream:remoteref)', branch_ref)
    ref, remote, remote_ref = row.removesuffix('\n').split('\0')
    if (ref != branch_ref or not _BRANCH_NAME.fullmatch(remote)
            or not remote_ref.startswith('refs/heads/')):
        raise ValueError
    linked.git('check-ref-format', remote_ref)
    url = linked.git('config', '--get-all', 'remote.' + remote + '.url').removesuffix('\n')
    push_url = linked.git('config', '--get-all', 'remote.' + remote + '.pushurl',
                          optional=True).removesuffix('\n')
    # Use a credential-free HTTPS endpoint. For GitHub's canonical SSH URL,
    # the public HTTPS endpoint verifies the same repo without SSH config.
    keys = linked.git('config', '--no-includes', '--name-only', '--list', '-z').lower().split('\0')
    if (push_url and push_url != url) or any(key.startswith('url.') for key in keys):
        raise ValueError
    github = re.fullmatch(r'(?:git@github\.com:|ssh://git@github\.com/)'
                          r'([a-zA-Z0-9-]+/[a-zA-Z0-9_-][a-zA-Z0-9._-]*)', url)
    if github:
        url = 'https://github.com/' + github[1]
    if not re.fullmatch(r'https://[a-zA-Z0-9.-]+/[a-zA-Z0-9._/-]+', url):
        raise ValueError
    return url, remote_ref


def _published_head(url, ref):
    # Never call a transport from within the repository. Its credential
    # helpers, URL rewrites, includes and HTTP settings are untrusted.
    with tempfile.TemporaryDirectory(prefix='lumen-git-remote-') as directory:
        result = subprocess.run(
            ['/usr/bin/git', '-c', 'http.followRedirects=false', 'ls-remote',
             '--exit-code', '--refs', '--', url, ref],
            cwd=directory, timeout=5, stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
            env=dict(LC_ALL='C.UTF-8', PATH='/usr/bin:/bin', HOME=directory,
                     GIT_CONFIG_NOSYSTEM='1', GIT_CONFIG_GLOBAL='/dev/null',
                     GIT_CEILING_DIRECTORIES=str(Path(directory).parent),
                     GIT_ALLOW_PROTOCOL='https', GIT_TERMINAL_PROMPT='0'),
        )
    match = re.fullmatch(rb'([0-9a-f]{40}(?:[0-9a-f]{24})?)\t' + re.escape(ref.encode()) + rb'\n',
                         result.stdout)
    return match[1].decode() if result.returncode == 0 and match else ''


def _cleanup_chat(broker, tid, msg_id):
    """Return the unchanged, idle thread's removal inputs under the broker lock."""
    thread = broker._find_thread_locked(tid)
    if (not thread or getattr(broker, '_stopped', False) or thread.get('archived') or broker._presentation_hidden
            or broker.lock_path.exists() or not broker._auto_remove_worktrees_enabled()
            or getattr(broker, '_updating_checkouts', ()) or broker._thread_busy_locked(thread)
            or any(thread.get(key) for key in ('pinned', 'favorite', 'draft_text', 'attachments',
                                                '_retry_draft', 'queued', 'schedule', '_ci', '_ci_offer'))):
        raise ValueError
    messages = thread.get('messages') or ()
    if (not messages or messages[-1].get('id') != msg_id or messages[-1].get('role') != 'assistant'
            or messages[-1].get('error') or messages[-1].get('stopped')
            or any(tool.get('state') in ('error', 'cancelled', 'running') for tool in messages[-1].get('tools', ()))):
        raise ValueError
    path = thread.get('cwd')
    project = thread.get('project_root')
    origin = thread.get('worktree_origin_thread_id')
    branch = thread.get('worktree_branch')
    ownership = thread.get('worktree_cleanup_identity')
    if (not all(isinstance(value, str) and value for value in (path, project, origin, branch))
            or not isinstance(ownership, list) or len(ownership) != 3
            or list(thread.get('attached_folders') or ()) != [path]
            or not broker._git_folder_allowed(tid, path) or not broker._git_folder_allowed(origin, project)):
        raise ValueError
    root = Path(path)
    for other in broker.threads:
        if other is thread:
            continue
        for folder in (other.get('cwd'), *other.get('attached_folders', ())):
            if not folder:
                continue
            candidate = Path(folder).resolve()
            # An idle chat granted Home does not use every checkout below it.
            # A live turn with access to an ancestor could still be editing here.
            if candidate.is_relative_to(root):
                raise ValueError
            if (candidate == Path(project) or root.is_relative_to(candidate)) and broker._thread_busy_locked(other):
                raise ValueError
    return project, path, branch, ownership


def _removal_candidate(project, path, branch, ownership):
    original, linked, snapshot = _worktree_action_snapshot(project, path, branch, 'auto_cleanup')
    start, identity, token = ownership
    marker = linked.directory / _CLEANUP_MARKER
    if not isinstance(token, str) or not re.fullmatch(r'[0-9a-f]{32}', token):
        raise ValueError
    fd = os.open(marker, os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW)
    try:
        if not stat.S_ISREG(os.fstat(fd).st_mode) or os.read(fd, 33) != token.encode('ascii'):
            raise ValueError
    finally:
        os.close(fd)
    head = snapshot['head']
    if (identity != [list(pair) for pair in linked.identity]
            or not isinstance(start, str) or not re.fullmatch(r'[0-9a-f]{40}(?:[0-9a-f]{24})?', start)
            or start == head or linked.git('merge-base', start, head).strip() != start):
        raise ValueError
    return original, linked, head, _upstream(linked, branch)


def auto_cleanup(broker, tid, msg_id):
    """Retire an owned checkout after a completed turn if its work is published."""
    if os.getenv('LUMEN_MCP_SESSION_TOKEN'):
        return False
    try:
        with broker._lock:
            inputs = _cleanup_chat(broker, tid, msg_id)
        original, linked, head, upstream = _removal_candidate(*inputs)
        if _published_head(*upstream) != head:
            return False
        # Team members may finish together. Only serialize the final local checks and write.
        with _action_lock:
            current, checkout, current_head, current_upstream = _removal_candidate(*inputs)
            if ((original.identity, linked.identity, head, upstream)
                    != (current.identity, checkout.identity, current_head, current_upstream)):
                return False
            with broker._lock:
                if _cleanup_chat(broker, tid, msg_id) != inputs:
                    return False
                broker._updating_checkouts = (str(checkout.root), str(current.root))
                try:
                    current.check()
                    checkout.check()
                    if checkout.revision() != (inputs[2], head) or checkout.git('ls-files', '--others', '-z'):
                        return False
                    current.git('worktree', 'remove', '--', str(checkout.root))
                    broker._worktree_removed(tid, str(checkout.root))
                finally:
                    broker._updating_checkouts = ()
        broker._broadcast_state()
        return True
    except (OSError, RuntimeError, ValueError, subprocess.TimeoutExpired):
        return False


def review_worktree_action(project_root, worktree_path, branch, action):
    try:
        original, linked, snapshot = _worktree_action_snapshot(project_root, worktree_path, branch, action)
        return dict(ok=True, action=action, project_root=str(original.root), path=str(linked.root),
                    **snapshot)
    except _WorktreeProblem as exc:
        return dict(ok=False, error=str(exc))
    except (OSError, RuntimeError, ValueError):
        return dict(ok=False, error='The checkout changed or is not safe for this action. Refresh Git and review again.')


def apply_worktree_action(project_root, worktree_path, branch, action, *, expected_head,
                          target_branch, target_head, expected_kind, before_write=None):
    try:
        original, linked, current = _worktree_action_snapshot(project_root, worktree_path, branch, action)
        if (current['head'], current['target_branch'], current['target_head'], current['kind']) != (
                expected_head, target_branch, target_head, expected_kind):
            raise ValueError
        if os.getenv('LUMEN_MCP_SESSION_TOKEN'):
            raise ValueError
        if action == 'merge':
            config = ()
            strategy = '--ff-only'
            if current['kind'] == 'merge-commit':
                name, email = original.author()
                config = ('-c', 'user.name='+name, '-c', 'user.email='+email)
                strategy = '--no-ff'
            if before_write:
                before_write()
            original.git(*config, 'merge', '--no-edit', '--no-gpg-sign', '--no-overwrite-ignore',
                         strategy, expected_head)
            new_head = original.revision()[1]
            if not new_head:
                raise ValueError
            return dict(ok=True, action=action, new_head=new_head)
        if before_write:
            before_write()
        original.git('worktree', 'remove', '--', str(linked.root))
        return dict(ok=True, action=action, removed_path=str(linked.root))
    except (OSError, RuntimeError, ValueError):
        return dict(ok=False, error='Git did not apply the reviewed action. Refresh Git and check both worktrees.')


def dispatch_worktree(broker, msg: dict, conn=None) -> None:
    if msg.get('op') == 'worktree_action_apply':
        # Two windows can confirm different reviews of the same original commit.
        with _action_lock:
            return _dispatch_worktree(broker, msg, conn)
    return _dispatch_worktree(broker, msg, conn)


def _dispatch_worktree(broker, msg, conn):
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
        if op in ('worktree_action_review', 'worktree_action_apply'):
            action = str(msg.get('action') or '')
            with broker._lock:
                thread = dict(broker._find_thread_locked(tid) or {})
            project = str(thread.get('project_root') or '')
            origin = str(thread.get('worktree_origin_thread_id') or '')
            branch = str(thread.get('worktree_branch') or '')
            if (action not in ('merge', 'cleanup') or not thread or thread.get('archived')
                    or broker._presentation_hidden or broker.lock_path.exists()
                    or not project or not branch or path != str(thread.get('cwd') or '')
                    or path not in thread.get('attached_folders', ())
                    or not broker._git_folder_allowed(tid, path)
                    or not origin or not broker._git_folder_allowed(origin, project)
                    or is_protected_credential_path(path, broker.home_dir)
                    or is_protected_credential_path(project, broker.home_dir)):
                raise ValueError
            def check_chats(reserve=False):
                with broker._lock:
                    if not broker._git_folder_allowed(tid, path) or not broker._git_folder_allowed(origin, project):
                        raise ValueError
                    for other in broker.threads:
                        refs = set(other.get('attached_folders', ())) | {str(other.get('cwd') or '')}
                        uses_link = any(ref == path or ref.startswith(path + '/') for ref in refs)
                        if action == 'cleanup' and other.get('id') != tid and uses_link:
                            raise ValueError
                        if (project in refs or uses_link) and broker._thread_busy_locked(other):
                            raise ValueError
                    if reserve:
                        broker._updating_checkouts = (path, project)

            check_chats()
            if op == 'worktree_action_review':
                result = review_worktree_action(project, path, branch, action)
                if result.get('ok'):
                    identities = (Repo(project).identity, Repo(path).identity)
                    with _review_lock:
                        now = time.monotonic()
                        for key, row in tuple(_reviews.items()):
                            if row[-1] < now:
                                _reviews.pop(key, None)
                        token = uuid.uuid4().hex
                        result['review_id'] = token
                        _reviews[token] = ('action', id(broker), tid, path, project, action, branch,
                                           result['head'], result['target_branch'], result['target_head'],
                                           result['kind'], identities, now + 300)
                        while len(_reviews) > 256:
                            _reviews.pop(next(iter(_reviews)))
                broker._reply(conn, {**base, **result, 'op': 'worktree_action_review', 'action': action})
                return
            token = str(msg.get('review_id') or '')
            with _review_lock:
                approved = _reviews.pop(token, None)
            expected = ('action', id(broker), tid, path, project, action, branch,
                        str(msg.get('expected_head') or ''), str(msg.get('target_branch') or ''),
                        str(msg.get('target_head') or ''), str(msg.get('kind') or ''))
            if (not approved or approved[:-2] != expected or approved[-1] < time.monotonic()
                    or (Repo(project).identity, Repo(path).identity) != approved[-2]):
                raise ValueError
            try:
                result = apply_worktree_action(project, path, branch, action,
                    expected_head=approved[7], target_branch=approved[8], target_head=approved[9],
                    expected_kind=approved[10], before_write=lambda: check_chats(reserve=True))
                if result.get('ok') and action == 'cleanup':
                    broker._worktree_removed(tid, path)
            finally:
                with broker._lock:
                    broker._updating_checkouts = ()
                broker._broadcast_state()
            broker._reply(conn, {**base, **result, 'op': 'worktree_action_applied', 'action': action})
            return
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
                          worktree_branch=str(result['branch']),
                          worktree_origin_thread_id=str(source.get('worktree_origin_thread_id') or tid))
            if result.get('cleanup_identity'):
                thread['worktree_cleanup_identity'] = result['cleanup_identity']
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
                             'op': 'worktree_action_applied' if op == 'worktree_action_apply' else base['op'],
                             'error': 'The project or branch changed. Refresh Git and review the worktree again.'})
