# SPDX-License-Identifier: GPL-2.0-or-later
"""Reviewed parallel edits in independent worktrees, using the shared agent catalog."""
import secrets
import time

import assistant_git
import console_compare
from assistant_streams import _active
from console_git_repo import Repo

_CHANGED = 'The team, project or access changed. Review the assignments again.'


def _choices(broker, tid):
    with broker._lock:
        source = _active(broker, tid)
        if broker._stopped or not source['attached_folders']:
            raise ValueError('Attach a Git project to start a coding team.')
        catalog = console_compare._catalog(broker, minimum=1)
        options = [o for o in catalog['options'] if not o['inference']]
        if not options:
            raise ValueError('Connect a coding agent in Actions & AI first.')
        return dict(catalog, options=options, projects=list(source['attached_folders']))


def _project(broker, tid, path, revision, count):
    catalog = _choices(broker, tid)
    if (revision != catalog['revision'] or not broker._git_folder_allowed(tid, path)
            or broker.personal and broker.open_thread_count() + count > 40):
        raise ValueError(_CHANGED)
    return catalog


def _review(broker, tid, args):
    if len(args) not in (9, 11):
        raise ValueError('Assign two or three tasks.')
    revision, path, goal = args[2:5]
    console_compare._check_question(goal)
    tasks = args[6::2]
    if len(set(t.casefold() for t in tasks)) != len(tasks):
        raise ValueError('Give each agent a different assignment.')
    catalog = _project(broker, tid, path, revision, len(tasks))
    options = {str(i): row for i, row in enumerate(catalog['options'])}
    repo = Repo(path)
    start, head = repo.revision()
    if not start or not head:
        raise ValueError('Choose a local branch with a commit first.')
    group = secrets.token_hex(8)
    members = []
    for n, (index, task) in enumerate(zip(args[5::2], tasks), 1):
        console_compare._check_question(task)
        if index not in options:
            raise ValueError(_CHANGED)
        branch = f'assistant/{group[:8]}-{n}'
        plan = assistant_git._validated_plan(repo, branch, True, start)
        if plan['head'] != head:
            raise ValueError(_CHANGED)
        prompt = (f'Shared goal\n{goal}\n\nYour assignment\n{task}\n\n'
                  'Work only on your assignment in your own checkout. Other agents are working in parallel. '
                  'Test your edits and commit only your own changes on the assigned branch. '
                  'Do not merge, push, publish or change other worktrees. Report the commit, tests and any remaining issues.')
        members.append(dict(option=options[index], task=task, prompt=prompt, branch=branch, path=plan['path']))
    repo.check()
    with broker._lock:
        _active(broker, tid)
        plans = vars(broker).setdefault('_coding_reviews', {})
        while len(plans) >= 16:
            plans.pop(next(iter(plans)))
        token = secrets.token_hex(16)
        plans[token] = dict(tid=tid, revision=revision, path=path, start=start, head=head,
                            identity=repo.identity, members=members, goal=goal, group=group, expires=time.monotonic()+300)
    return dict(token=token, project=path, start=start, head=head, members=members)


def _start(broker, tid, token):
    with broker._lock:
        plan = vars(broker).get('_coding_reviews', {}).pop(token, None)
    if not plan or plan['tid'] != tid or plan['expires'] < time.monotonic():
        raise ValueError(_CHANGED)
    path, members = plan['path'], plan['members']
    def recheck(count):
        catalog = _project(broker, tid, path, plan['revision'], count)
        repo = Repo(path)
        if repo.identity != plan['identity'] or repo.revision() != (plan['start'], plan['head']):
            raise ValueError(_CHANGED)
        return repo, catalog

    repo, catalog = recheck(len(members))
    for member in members:
        check = assistant_git._validated_plan(repo, member['branch'], True, plan['start'])
        if (check['path'], check['head']) != (member['path'], plan['head']):
            raise ValueError(_CHANGED)

    created, threads, refs = [], [], []
    ownership = {}
    try:
        # All checkouts are prepared before any provider gets a request. If preparation
        # stops, preserve the paths and branches so the user can inspect them.
        for member in members:
            recheck(len(members))
            made = assistant_git.create_worktree(path, member['branch'], new_branch=True,
                start_branch=plan['start'], destination=member['path'], expected_head=plan['head'])
            if not made['ok']:
                raise ValueError(made['error'])
            created.append(made['path'])
            if made.get('cleanup_identity'):
                ownership[made['path']] = made['cleanup_identity']
        _, catalog = recheck(len(members))
        for member in members:
            linked = Repo(member['path'])
            if (linked.identity[-1] != repo.identity[-1] or linked.revision() != (member['branch'], plan['head'])
                    or linked.changes()):
                raise ValueError(_CHANGED)
        with broker._lock:
            current = _choices(broker, tid)
            if current['revision'] != plan['revision'] or path not in current['projects']:
                raise ValueError(_CHANGED)
            for member in members:
                option = member['option']
                t = broker._create_thread_locked(title=member['task'][:64], provider=option['provider'],
                    initial=dict(model=option['model'], model_label=option['label'], effort=option['effort']),
                    scratch=True, tools=True, persist=False)
                threads.append(t)
                if member['path'] in ownership:
                    t['worktree_cleanup_identity'] = ownership[member['path']]
                t.update(cwd=member['path'], attached_folders=[member['path']], worktree_origin_thread_id=tid,
                         project_root=path, worktree_branch=member['branch'], group_id=plan['group'],
                         group_title=plan['goal'].splitlines()[0][:64], draft_text=member['prompt'])
            if broker._save_threads_locked() is False:
                for t in threads:
                    broker.threads.remove(t)
                raise ValueError('Could not save the team.')
            for t, member in zip(threads, members):
                option = member['option']
                if broker._stopped or broker._presentation_hidden or broker.lock_path.exists():
                    raise ValueError(_CHANGED)
                scope = broker._console_scope_locked(dict(t, draft_text=''))
                if (scope['problem'] or scope['folders'] != [member['path']] or scope['mcp'] != catalog['mcp']
                        or any(scope[k] != option[k] for k in ('provider', 'model', 'effort'))):
                    raise ValueError(_CHANGED)
                t['draft_text'] = ''
                try:
                    broker.send_prompt(t['id'], member['prompt'], console_revision=scope['revision'])
                except (OSError, RuntimeError, ValueError):
                    if not t['messages']:
                        t['draft_text'] = member['prompt']
                    raise
                refs.append([t['id'], t['messages'][-1]['id']])
        return dict(refs=refs)
    except (OSError, RuntimeError, ValueError):
        with broker._lock:
            broker._save_threads_locked()
        if not created:
            raise
        return dict(refs=refs, error=f'Started {len(refs)} of {len(members)} assignments. '
                    'Review the retained worktrees before retrying.', paths=created)
    finally:
        broker._broadcast_state()


def dispatch(broker, tid, msg, conn):
    args = msg.get('args')
    reply = dict(op='team_result', request=msg.get('request'), thread_id=tid)
    try:
        if not isinstance(args, list) or not all(isinstance(x, str) for x in args):
            raise ValueError(_CHANGED)
        if args == ['coding', 'choices']:
            result = _choices(broker, tid)
        elif args[:2] == ['coding', 'review']:
            result = _review(broker, tid, args)
        elif args[:2] == ['coding', 'send'] and len(args) == 3:
            result = _start(broker, tid, args[2])
        else:
            raise ValueError(_CHANGED)
        reply.update(result)
    except (RuntimeError, OSError, ValueError) as exc:
        reply['error'] = str(exc)
    broker._reply(conn, reply)
