# SPDX-License-Identifier: GPL-2.0-or-later
"""Local conversation organization, reviewed team requests and follow-ups."""
import json
import os
from pathlib import Path
import stat
import time
import uuid

import assistant_timeline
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
            elif (not members or msg.get('group') != group or
                  'expected_label' in msg and msg['expected_label'] != thread.get('group_title', '')):
                raise ValueError('The group changed. Try again.')
            else:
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
            if 'title' in fields and fields['title'] != item['title']:
                item.pop('title_pending', None)
            if 'group_id' in fields and fields['group_id'] != item.get('group_id'):
                item.pop('auto_group_title', None)
                item.pop('group_title_stamp', None)
            item.update(fields)
        if changes and broker._save_threads_locked() is False:
            for item, saved in before:
                item.clear()
                item.update(saved)
            raise ValueError('Could not save the conversation. Check available space.')
    broker._broadcast_state()
    if changes and op != 'mark_read':
        broker.titles.request()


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


RECOVERY_CREDENTIALS = {
    'claude': ('.claude.json', '.claude/.credentials.json'),
    'codex': ('.codex/auth.json',),
    'grok': ('.grok/auth.json',),
    'antigravity': (
        '.gemini/antigravity-cli/antigravity-oauth-token',
        '.config/antigravity-cli/antigravity-oauth-token',
        '.local/share/antigravity-cli/antigravity-oauth-token',
        '.antigravity-cli/antigravity-oauth-token',
        'antigravity-cli/antigravity-oauth-token',
    ),
    'copilot': ('.copilot/config.json',),
}

RECOVERY_ROUTE_OVERRIDES = {
    'claude': ('CLAUDE_CONFIG_DIR', 'ANTHROPIC_API_KEY', 'ANTHROPIC_AUTH_TOKEN', 'ANTHROPIC_BASE_URL',
               'CLAUDE_CODE_USE_BEDROCK', 'CLAUDE_CODE_USE_VERTEX', 'CLAUDE_CODE_USE_FOUNDRY'),
    'codex': ('CODEX_HOME', 'CODEX_API_KEY', 'OPENAI_API_KEY', 'OPENAI_BASE_URL'),
    'grok': ('GROK_HOME', 'XAI_API_KEY', 'XAI_BASE_URL'),
    'antigravity': ('ANTIGRAVITY_HOME', 'GOOGLE_APPLICATION_CREDENTIALS', 'GOOGLE_API_KEY', 'GEMINI_API_KEY'),
    'copilot': ('COPILOT_HOME', 'COPILOT_GITHUB_TOKEN', 'GH_TOKEN', 'GITHUB_TOKEN'),
}

RECOVERY_PROMPT = (
    'Assistant was interrupted. Review the existing conversation and verify what actually finished '
    'before continuing the last request. Continue only work you can verify is still needed. '
    'Never repeat an external action with an unknown outcome or rely on a prior approval. '
    'Ask the user before proceeding if you cannot verify the state or need a fresh decision.'
)


def recovery_account(home, provider):
    """Use the account identity where available. Otherwise pin the credential file revision."""
    if any(os.environ.get(name) for name in RECOVERY_ROUTE_OVERRIDES[provider]):
        return None  # The file identity cannot verify an alternate route.
    for relative in RECOVERY_CREDENTIALS[provider]:
        path = home / relative
        try:
            info = path.lstat()
            if not stat.S_ISREG(info.st_mode):
                continue
            if relative in ('.claude.json', '.codex/auth.json') and info.st_size <= 1024 * 1024:
                try:
                    with os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), 'rb') as stream:
                        data = json.loads(stream.read(1024 * 1024))
                    if provider == 'codex' and data.get('auth_mode') == 'chatgpt':
                        account = (data.get('tokens') or {}).get('account_id')
                        if account:
                            return [relative, account]
                    if relative == '.claude.json':
                        account = (data.get('oauthAccount') or {}).get('accountUuid')
                        if account:
                            return [relative, account]
                except (OSError, ValueError, AttributeError):
                    pass
            if relative != '.claude.json':
                return [relative, info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns, info.st_ctime_ns]
        except OSError:
            continue
    return None


def agent_identity(pid):
    """Bind a process to its boot and start time so PID reuse cannot block a later restart."""
    try:
        boot = Path('/proc/sys/kernel/random/boot_id').read_text().strip()
        status = Path(f'/proc/{pid}/stat').read_text().rsplit(')', 1)[1].split()
        if status[0] != 'Z':
            return [pid, boot, status[19]]
    except (OSError, IndexError):
        pass
    return None


def live_agent(identity):
    return bool(isinstance(identity, list) and len(identity) == 3 and type(identity[0]) is int
                and agent_identity(identity[0]) == identity)


def show_interrupted(thread):
    messages = thread['messages']
    if not messages or messages[-1].get('role') != 'assistant':
        return
    message = messages[-1]
    message['stopped'] = True
    message['error'] = 'The turn was interrupted. Review the conversation before asking to continue.'
    thread['status'] = message['error']
    thread['unread'] = message.get('id')


def recover_turn(thread, *, was_running, unfinished=False):
    """Convert an interrupted turn to a startup candidate or an actionable pause.

    `unfinished` says that an action was under way in the reply as it was saved, before anything ended it.
    """
    _recover_turn(thread, was_running=was_running, unfinished=unfinished)
    # Ending what a restart cut off is not news: the chat keeps the age it had.
    thread.pop('activity_seen', None)
    note_activity(thread)


def _recover_turn(thread, *, was_running, unfinished):
    schedule = thread.get('schedule')
    automatic = isinstance(schedule, dict) and schedule.get('awaiting_result')
    turn_finished(thread, 'The previous session ended during an automatic prompt.')
    recover(thread)
    recovery = thread.get('turn_recovery')
    messages = thread['messages']
    message = messages[-1] if messages else {}
    if not was_running and not (isinstance(recovery, dict) and recovery.get('paused')):
        return
    if (not automatic and isinstance(recovery, dict) and recovery.get('sid')
            and not recovery.get('claimed') and not recovery.get('blocked')
            and not thread.get('archived') and recovery.get('message') == message.get('id')
            and not unfinished and not assistant_timeline.unfinished(message)):
        recovery['paused'] = True
        message['stopped'] = True
        thread['status'] = 'Paused. Assistant will check whether it can resume.'
    else:
        thread.pop('turn_recovery', None)
        if message.pop('stop_requested', False):
            message['stopped'] = True
            if not message.get('text'):
                message['text'] = 'Stopped.'
            thread['unread'] = message.get('id')  # as the worker would have, had it finished
        else:
            show_interrupted(thread)
    for tool in assistant_timeline.entries(message, 'tools'):
        if tool.get('state') == 'running':
            tool['state'] = 'cancelled'
    assistant_timeline.close(message, 'cancelled')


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
    if broker.titles.deferred:
        broker.titles.request()
    if getattr(broker, '_resume_deferred', False):
        broker._resume_deferred = False
        broker._pool.submit(broker._resume_interrupted_turns)
    poll_ci(broker)
    now = time.time()
    changed = False
    with broker._lock:
        for t in broker.threads:
            schedule = t.get('schedule')
            if (not isinstance(schedule, dict) or schedule.get('paused') or t.get('archived') or schedule.get('due', now + 1) > now
                    or t.get('draft_text') or t.get('attachments') or t.get('queued') or t.get('turn_recovery')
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
                    mark_activity(t)
                changed = True
            else:
                t.update(draft_text=schedule['text'], draft_revision=t.get('draft_revision', 0)+1,
                         status='Scheduled draft ready. Review before sending.', unread='schedule')
                mark_activity(t)
                schedule['due'] = now + schedule['interval']
                changed = True
        if changed:
            broker._save_threads_locked()
    if changed:
        broker._broadcast_state()
    return True


def note_activity(thread):
    """Date the last thing a person would care about: a message, a reply, a question.

    The list shows its age. What was seen is saved with it, so a restart or a
    rename does not make an old chat look new."""
    messages = thread.get('messages') or []
    asking = thread.get('pending_question') or thread.get('pending_approval')
    seen = [messages[-1].get('id') if messages else None, bool(thread.get('running')), bool(asking)]
    before = thread.get('activity_seen')
    if before == seen:
        return
    if before is None:
        if not thread.get('activity_at'):
            thread['activity_at'] = thread.get('updated_at')
    elif not thread.get('_pausing_turn'):  # quitting withdraws a question, which is not news
        thread['activity_at'] = time.time()
    thread['activity_seen'] = seen


def mark_activity(thread):
    """Date news that no message or turn carries: a check that ended, a prompt that is due."""
    thread['activity_at'] = time.time()


def doing(thread, kind, **numbers):
    """Say what a running turn is doing: one of a closed set, with whole numbers.

    The chat list words its rows from this and never from `status`, which can be
    a tool's title, written by the agent. Kinds: starting, resuming, summarizing
    (part, of), responding, working, skipped, denied. A running tool is 'tool'."""
    thread['_activity'] = dict(numbers, kind=kind)


def row_facts(thread):
    """What a chat's row counts from, and what its running turn is doing."""
    note_activity(thread)
    facts = {'activity_at': thread.get('activity_at')}
    if thread.get('running'):
        facts['turn_started'] = thread.get('updated_at')  # set when a turn starts or resumes
        messages = thread.get('messages') or []
        tools = messages[-1].get('tools') or () if messages else ()
        facts['activity'] = ({'kind': 'tool'} if any(tool.get('state') == 'running' for tool in tools)
                             else thread.get('_activity') or {'kind': 'working'})
    return facts


def ci_outcome(states):
    """One word for the conclusions of a commit's finished runs."""
    if any(s in ('failure', 'timed_out', 'startup_failure', 'action_required') for s in states):
        return 'failed'
    return 'unfinished' if any(s in ('cancelled', 'stale') for s in states) else 'passed'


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
        t.pop('ci_outcome', None)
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
    if getattr(broker, '_resume_deferred', False):
        broker._resume_deferred = False
        broker._pool.submit(broker._resume_interrupted_turns)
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
    from console_project import CI_RUNS, _ci

    path = watch['path']
    done = True
    outcome = ''  # stays empty when the watch ends without having read the runs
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
        whole = len(states) == len(rows) < CI_RUNS  # every run of the commit is here and legible
        done = bool(states) and all(s in ('success', 'skipped', 'failure', 'cancelled', 'timed_out',
                                          'neutral', 'action_required', 'startup_failure', 'stale') for s in states)
        done = done or len(states) != len(rows)  # what cannot be read is not waited for
        counts = ', '.join(f'{states.count(s)} {s}' for s in sorted(set(states)))
        status = ' · '.join(filter(None, (counts, '' if whole else 'Not every run was read'))) or 'No runs yet'
        if done:
            outcome = ci_outcome(states)
            if not whole and outcome != 'failed':  # a run that was not read may have failed
                outcome = ''
        else:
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
        t['ci_outcome'] = outcome
        if done:
            t.pop('_ci', None)
            t['unread'] = 'ci'
            mark_activity(t)
        broker._save_threads_locked()
    broker._broadcast_state()
