# SPDX-License-Identifier: GPL-2.0-or-later
"""Local conversation organization, reviewed team requests and follow-ups."""
import time
import uuid

import console_library


def _active(broker, tid):
    thread = broker._find_thread_locked(tid)
    if (broker._presentation_hidden or broker.lock_path.exists() or not thread
            or thread['id'] != tid or thread.get('archived')):
        raise ValueError('Open the conversation and try again.')
    return thread


def organize(broker, tid, msg):
    """The visual grouping never touches checkout, capability or comparison identity."""
    with broker._lock:
        thread = _active(broker, tid)
        op = msg['op']
        metadata = {}
        if op == 'organize':
            if msg.get('revision') != console_library._revision(thread) or msg.get('group') != thread.get('group_id', ''):
                raise ValueError('The conversation changed. Try again.')
            title = str(msg.get('title') or '').strip()
            if title != thread['title'] and (not title or title == 'New Thread' or len(title) > 64 or not title.isprintable()):
                raise ValueError('Choose a thread title of 1–64 characters.')
            metadata = dict(title=title, favorite=bool(msg.get('favorite')))
            op = msg.get('action')
        group = thread.get('group_id')
        members = [t for t in broker.threads if group and t.get('group_id') == group]
        changes = []
        if op == 'group_with':
            target = _active(broker, msg.get('target'))
            if target is thread or group and target.get('group_id') == group:
                return
            new_id = target.get('group_id') or uuid.uuid4().hex
            label = target.get('group_title', '')
            changes = [(t, dict(group_id=new_id, group_title=label)) for t in (target, thread)]
        elif op in ('label_group', 'new_group'):
            label = str(msg.get('label') or '').strip()
            if len(label) > 64 or not label.isprintable():
                raise ValueError('Use up to 64 characters on one line.')
            if op == 'new_group':
                changes = [(thread, dict(group_id=uuid.uuid4().hex, group_title=label))]
            elif members and msg.get('group') == group:
                changes = [(t, dict(group_title=label)) for t in members]
        elif op in ('leave_group', 'dissolve_group') and group and msg.get('group') == group:
            changes = [(t, dict(group_id='', group_title=''))
                       for t in (members if op == 'dissolve_group' else [thread])]
        elif op == 'mark_read' and thread.get('unread') == msg.get('message_id'):
            changes = [(thread, dict(unread=''))]
        elif op != 'keep':
            return
        if metadata:
            changes.append((thread, metadata))
        before = [(t, t.copy()) for t, _ in changes]
        for item, fields in changes:
            item.update(fields)
        if changes and broker._save_threads_locked() is False:
            for item, saved in before:
                item.clear()
                item.update(saved)
            raise ValueError('Could not save the conversation. Check available space.')
    broker._broadcast_state()


def team(broker, tid, msg, conn):
    """Use the console's single-use review tokens and its isolated Safe Mode fan-out."""
    import console_team
    import console_compare
    args = msg.get('args')
    reply = dict(op='team_result', request=msg.get('request'), thread_id=tid)
    try:
        with broker._lock:
            _active(broker, tid)
            if (not isinstance(args, list) or not 2 <= len(args) <= 12
                    or not all(isinstance(x, str) for x in args)
                    or args[0] not in ('team', 'compare')
                    or args[1] not in ('choices', 'review', 'send', 'synthesis-review', 'synthesize')):
                raise ValueError('Choose the models again.')
            handler = console_team if args[0] == 'team' else console_compare
            result = handler.request(broker, args)
            refs = result.get('refs', [])
            if refs:
                group_id = uuid.uuid4().hex
                for ref in refs:
                    member = broker._find_thread_locked(ref[0])
                    if len(refs) > 1:
                        member.update(group_id=group_id, group_title='Team' if args[0] == 'team' else 'Comparison')
                    if args[:2] == ['team', 'send']:
                        member['team_refs'] = refs
                    if args[1] == 'synthesize':
                        source = broker._find_thread_locked(args[3])
                        member.update(group_id=source.get('group_id', ''), group_title=source.get('group_title', ''))
                broker._save_threads_locked()
            reply.update(result)
    except (RuntimeError, ValueError, OSError) as exc:
        reply['error'] = str(exc)
    broker._reply(conn, reply)
    if reply.get('refs'):
        broker._broadcast_state()


def plan(broker, tid, msg):
    """A follow-up is committed once. Only an explicit review enables automatic prompts."""
    with broker._lock:
        t = _active(broker, tid)
        before = t.copy()
        if msg['op'] == 'queue':
            text = str(msg.get('text') or '').strip()
            if text:
                if not t.get('running') or t.get('pending_question') or t.get('pending_approval'):
                    raise ValueError('Check the current reply before sending.')
                if text != t.get('draft_text', '').strip() or len(text) > 8192 or text.startswith('/'):
                    raise ValueError('Queue the current text draft, up to 8192 characters. Expand playbooks first.')
                scope = broker._console_scope_locked(dict(t, draft_text=''))
                if scope['problem']:
                    raise ValueError(scope['problem'])
                t.update(queued=text, _queue_revision=scope['revision'], draft_text='',
                         draft_revision=t.get('draft_revision', 0)+1)
            else:
                recover(t)
        else:
            interval = msg.get('interval')
            if interval not in (0, 3600, 86400, 604800):
                raise ValueError('Choose an interval.')
            if interval:
                text = str(msg.get('text') or '').strip()
                if not text or len(text) > 8192:
                    raise ValueError('Enter a prompt of up to 8192 characters.')
                mode = msg.get('mode', 'draft')
                if mode not in ('draft', 'automatic'):
                    raise ValueError('Choose draft or automatic prompts.')
                schedule = dict(text=text, interval=interval, due=time.time()+interval, mode=mode)
                if mode == 'automatic':
                    source_draft = str(msg.get('source_draft') or '')
                    if t.get('attachments') or source_draft != str(t.get('draft_text') or '').strip():
                        raise ValueError('Finish the current draft or attachments before enabling automatic prompts.')
                    if source_draft and source_draft != text:
                        raise ValueError('Use the current draft as the prompt, or clear it before scheduling another prompt.')
                    scope = broker._console_scope_locked(dict(t, draft_text=''))
                    if scope['problem']:
                        raise ValueError(scope['problem'])
                    token = msg.get('review_token')
                    reviews = getattr(broker, '_schedule_reviews', {})
                    review = reviews.pop(token, None) if isinstance(token, str) else None
                    if (not review or review['expires'] < time.monotonic()
                            or review['thread_id'] != tid or review['text'] != text
                            or review['interval'] != interval or review['source_draft'] != source_draft
                            or msg.get('provider') != scope['provider']
                            or msg.get('model') != scope['model']
                            or review['access'] != _schedule_access(scope)):
                        raise ValueError('Review the exact prompt, destination, access, and recurrence before enabling it.')
                    schedule.update(review['access'])
                    t['draft_text'] = ''
                    t['draft_revision'] = t.get('draft_revision', 0) + 1
                t['schedule'] = schedule
            else:
                t.pop('schedule', None)
        if broker._save_threads_locked() is False:
            t.clear()
            t.update(before)
            raise ValueError('Could not save this change. Check available space.')
    broker._broadcast_state()


def _schedule_access(scope):
    return dict(provider=scope['provider'], model=scope['model'], effort=scope['effort'],
                folders=list(scope['folders']), mcp=bool(scope['mcp']),
                external_mcp=list(scope['external_mcp_ids']), access_revision=scope['access_revision'])


def review_schedule(broker, tid, msg, conn):
    """Issue a short-lived, single-use token for the exact automatic prompt review."""
    try:
        text = str(msg.get('text') or '').strip()
        interval = msg.get('interval')
        source_draft = str(msg.get('source_draft') or '')
        if interval not in (3600, 86400, 604800) or not text or len(text) > 8192:
            raise ValueError('Choose a prompt and repeat interval.')
        if text.startswith('/'):
            raise ValueError('Expand playbooks before scheduling automatic prompts.')
        with broker._lock:
            thread = _active(broker, tid)
            if thread.get('attachments') or source_draft != str(thread.get('draft_text') or '').strip():
                raise ValueError('The draft changed. Review the prompt again.')
            if source_draft and source_draft != text:
                raise ValueError('Use the current draft as the prompt, or clear it before scheduling another prompt.')
            scope = broker._console_scope_locked(dict(thread, draft_text=''))
            if scope['problem']:
                raise ValueError(scope['problem'])
            if (msg.get('provider') != scope['provider'] or msg.get('model') != scope['model']):
                raise ValueError('The provider or model changed. Review the prompt again.')
            import secrets
            token = secrets.token_urlsafe(24)
            reviews = getattr(broker, '_schedule_reviews', None)
            if reviews is None:
                reviews = broker._schedule_reviews = {}
            now = time.monotonic()
            for key, row in list(reviews.items()):
                if row['expires'] < now or row['thread_id'] == tid:
                    reviews.pop(key)
            while len(reviews) >= 32:
                reviews.pop(next(iter(reviews)))
            reviews[token] = dict(thread_id=tid, text=text, interval=interval,
                                  source_draft=source_draft, access=_schedule_access(scope),
                                  expires=now + 120)
            reply = dict(op='schedule_review', request=msg.get('request'), thread_id=tid,
                         token=token, text=text, interval=interval,
                         provider=scope['provider'], provider_name=scope['name'],
                         model=scope['model'], model_label=scope['label'], effort=scope['effort'],
                         location=scope['location'], folders=scope['folders'],
                         mcp=scope['mcp'], external_mcp=scope['external_mcp_names'])
    except (RuntimeError, ValueError, OSError) as exc:
        reply = dict(op='schedule_review', request=msg.get('request'), thread_id=tid, error=str(exc))
    broker._reply(conn, reply)


def recover(thread):
    """Recover rather than replay after Stop, a crash, changed access, or a second draft."""
    thread.pop('_queue_revision', None)
    queued = thread.pop('queued', '')
    if queued:
        thread['draft_text'] = '\n\n'.join(filter(None, (queued, thread.get('draft_text'))))
        thread['draft_revision'] = thread.get('draft_revision', 0)+1
        thread['status'] = 'Follow-up returned to the draft. Review before sending.'


def advance(broker, tid, message_id):
    with broker._lock:
        t = broker._find_thread_locked(tid)
        if not t or not t.get('queued'):
            return
        last = t['messages'][-1]
        if (broker._stopped or broker._presentation_hidden or broker.lock_path.exists()
                or last.get('id') != message_id or last.get('error') or last.get('stopped')
                or broker._thread_busy_locked(t) or t.get('draft_text') or t.get('attachments')):
            recover(t)
        else:
            text = t.pop('queued')
            revision = t.pop('_queue_revision', None)
            try:
                if not revision or broker._console_scope_locked(t)['revision'] != revision:
                    raise ValueError
                broker.send_prompt(tid, text, console_revision=revision)
                return
            except (RuntimeError, ValueError, OSError):
                t['queued'] = text
                recover(t)
        broker._save_threads_locked()


def tick(broker):
    if broker._stopped:
        return False
    if broker._presentation_hidden or broker.lock_path.exists():
        return True
    poll_ci(broker)
    now = time.time()
    changed = False
    with broker._lock:
        for t in broker.threads:
            schedule = t.get('schedule')
            if (not isinstance(schedule, dict) or schedule.get('paused') or t.get('archived') or schedule.get('due', now + 1) > now
                    or t.get('draft_text') or t.get('attachments') or t.get('queued')
                    or broker._thread_busy_locked(t)):
                continue
            if schedule.get('mode', 'draft') == 'automatic':
                try:
                    scope = broker._console_scope_locked(t)
                    if scope['problem'] or any(schedule.get(k) != v for k, v in _schedule_access(scope).items()):
                        raise ValueError(scope['problem'] or 'Provider, model or access changed. Review the schedule again.')
                    # Persist the occurrence claim before starting work. A crash after this
                    # point can skip one occurrence, but can never replay it on restart.
                    schedule['due'] = now + schedule['interval']
                    schedule['last_started'] = now
                    schedule['awaiting_result'] = True
                    schedule.pop('error', None)
                    if broker._save_threads_locked() is False:
                        raise OSError('Could not save the schedule before sending.')
                    broker.send_prompt(t['id'], schedule['text'], console_revision=scope['revision'])
                except (RuntimeError, ValueError, OSError) as exc:
                    schedule.pop('awaiting_result', None)
                    schedule.update(paused=True, error=str(exc)[:240])
                    t.update(status='Automatic prompts paused. Review the schedule.', unread='schedule')
                changed = True
            else:
                t.update(draft_text=schedule['text'], draft_revision=t.get('draft_revision', 0)+1,
                         status='Scheduled draft ready. Review before sending.', unread='schedule')
                schedule['due'] = now + schedule['interval']
                changed = True
        if changed:
            broker._save_threads_locked()
    if changed:
        broker._broadcast_state()
    return True


def turn_finished(thread, error=''):
    """Clear the claim in the same save as the turn outcome, including restart recovery."""
    schedule = thread.get('schedule')
    if isinstance(schedule, dict) and schedule.pop('awaiting_result', False) and error:
        schedule.update(paused=True, error=str(error)[:240])
        thread['status'] = 'Automatic prompts paused. Review the schedule.'


def watch_ci(broker, tid, msg):
    """Watch one approved GitHub commit for up to one hour, only during this session."""
    with broker._lock:
        t = _active(broker, tid)
        if not msg.get('path'):
            t.pop('_ci', None)
            t['ci_status'] = ''
        else:
            path = msg['path']
            plan = t.pop('_ci_offer', None)
            if (not plan or plan['path'] != path or path not in t['attached_folders']
                    or plan['repo'] != msg.get('repo') or plan['commit'] != msg.get('commit')):
                raise ValueError('Refresh Git and review this commit again.')
            t['_ci'] = plan | dict(due=0, expires=time.monotonic()+3600)
            t['ci_status'] = 'Waiting for GitHub Actions…'
        broker._save_threads_locked()
    broker._broadcast_state()
    poll_ci(broker)


def poll_ci(broker):
    now = time.monotonic()
    with broker._lock:
        if broker._stopped or broker._presentation_hidden or broker.lock_path.exists():
            return
        for t in broker.threads:
            watch = t.get('_ci')
            if not watch or watch['due'] > now or t.get('archived'):
                continue
            watch['due'] = now + 120
            broker._pool.submit(_read_ci, broker, t['id'], watch)


def _read_ci(broker, tid, watch):
    import os
    from pathlib import Path
    import subprocess
    from console_project import _ci

    path = watch['path']
    done = True
    try:
        if watch['expires'] <= time.monotonic():
            raise ValueError
        if not broker._git_folder_allowed(tid, path):
            return
        command = _ci(Path(path))
        if (command[command.index('--repo')+1] != watch['repo']
                or command[command.index('--commit')+1] != watch['commit']):
            raise ValueError
        with broker._lock:
            t = broker._find_thread_locked(tid)
            if not t or t.get('_ci') is not watch or broker._stopped or not broker._git_folder_allowed(tid, path):
                return
        result = subprocess.run(command, cwd='/', stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                stderr=subprocess.DEVNULL, timeout=20, check=True,
                                env=dict(os.environ, GH_HOST='github.com', GH_PROMPT_DISABLED='1',
                                         GH_NO_UPDATE_NOTIFIER='1', NO_COLOR='1', TERM='dumb'))
        rows = [line.split('\t') for line in result.stdout.decode().splitlines()]
        states = [row[1] for row in rows if len(row) == 3]
        if len(states) != len(rows):
            raise ValueError
        done = bool(states) and all(s in ('success', 'skipped', 'failure', 'cancelled', 'timed_out',
                                          'neutral', 'action_required', 'startup_failure', 'stale') for s in states)
        status = ', '.join(f'{states.count(s)} {s}' for s in sorted(set(states))) or 'No runs yet'
        if not done:
            status += ' · Watching'
    except (OSError, subprocess.SubprocessError):
        status = 'Check the GitHub CLI sign-in and try again.'
    except (ValueError, RuntimeError):
        status = 'Watch ended. Review the checkout and commit again.'
    with broker._lock:
        t = broker._find_thread_locked(tid)
        if not t or t.get('_ci') is not watch or broker._stopped or t.get('archived'):
            return
        t['ci_status'] = f"CI · {watch['commit'][:12]} · {status}"
        if done:
            t.pop('_ci', None)
            t['unread'] = 'ci'
        broker._save_threads_locked()
    broker._broadcast_state()
