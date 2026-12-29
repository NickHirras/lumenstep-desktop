# SPDX-License-Identifier: GPL-2.0-or-later
"""Display-only tool reports and separately verified Assistant outcome actions."""
from collections import Counter
import hmac
import json
from pathlib import Path
import re
import secrets
import time


# Driver labels can contain an entire shell command. Only carry known names
# into the terminal. A matching name never confers permission to run a tool.
_AGENT_TOOLS = {'Bash', 'Edit', 'Glob', 'Grep', 'Inspect', 'Read', 'Search', 'Write',
                'MultiEdit', 'WebFetch', 'WebSearch', 'Task', 'fileChange', 'commandExecution',
                'Command', 'Delete', 'Move', 'Fetch', 'Plan'}
_STATES = {
    'pending': ('warning', '○', 'Pending'),
    'running': ('accent', '●', 'Running'),
    'done': ('good', '✓', 'Done'),
    'error': ('error', '×', 'Failed'),
    'cancelled': ('muted', '–', 'Stopped'),
    'unknown': ('muted', '?', 'Unknown'),
}
_ALIASES = {'queued': 'pending', 'in_progress': 'running', 'completed': 'done',
            'failure': 'error', 'failed': 'error', 'canceled': 'cancelled', 'stopped': 'cancelled'}
_LABELS = {'files_write_text': 'Write text file', 'files_read_text': 'Read text file',
           'windows_list': 'List windows', 'ask_question': 'Ask a question'}


def _name(label):
    from lumen_mcp import TOOL_BY_NAME

    if isinstance(label, str):
        if label in _AGENT_TOOLS:
            return label
        name = label.removeprefix('lumen-mcp · ').removeprefix('mcp__lumenstep__')
        if name in TOOL_BY_NAME:
            return name
    return 'Agent tool'


def _state(value):
    if isinstance(value, str):
        state = _ALIASES.get(value, value)
        if state in _STATES:
            return state
    return 'unknown'


def _detail(tool):
    # Driver inputs and results can contain drafts, paths, or truncated JSON.
    # Count known fields without forwarding payloads, even on parse failure.
    raw = tool.get('detail')
    if isinstance(raw, str) and 0 < len(raw) <= 480:
        try:
            data = json.loads(raw)
        except (ValueError, RecursionError):
            data = None
        if isinstance(data, dict):
            for key, unit in (('bytes', 'byte'), ('count', 'item'), ('matches', 'match'),
                              ('windows', 'window'), ('items', 'item')):
                n = data.get(key)
                if isinstance(n, list):
                    n = len(n)
                if type(n) is int and 0 <= n < 2**53:
                    plural = 'matches' if unit == 'match' else unit + 's'
                    return f"{n:,} {unit if n == 1 else plural}"
    if _state(tool.get('state')) == 'error':
        return 'Check the failure in Assistant · Ctrl+O'
    return 'Details in Assistant · Ctrl+O' if raw else ''


# A per-broker key avoids exposing even a guessable digest of a private path.
_KEY = secrets.token_bytes(32)
_FOCUS = {
    'Editor': ('Show in Editor',), 'Files': ('Show Files',), 'Mail': ('Show Mail Draft',),
    'Calendar': ('Show Event Draft', 'Open Calendar'), 'Contacts': ('Show Contact Draft', 'Open Contacts'),
    'Watch': ('Show Watch',), 'Listen': ('Show Listen',),
    'Preview': ('Show in Preview',), 'Reader': ('Open in Reader',), 'Recorder': ('Open in Recorder',),
}


def _supported(outcome):
    """Match only the label/target pairs produced by outcomes_for_mcp_tool."""
    label = outcome.get('label')
    if not isinstance(label, str) or len(label) > 280 or not label.isprintable() or '\\' in label:
        return False
    action = outcome.get('action')
    if action == 'focus_app':
        app = outcome.get('app')
        return isinstance(app, str) and label in _FOCUS.get(app, ())
    if action == 'show_focus':
        return label == 'Show Focus Session'
    if action == 'open_activity':
        return label == 'Open Activity Monitor'
    if action in ('open_reader', 'open_recorder'):
        return label == ('Open in Reader' if action == 'open_reader' else 'Open in Recorder')
    if action == 'open_terminal':
        return label == 'Open in Terminal'
    if action == 'open_calendar':
        return label.startswith('Open ') and label.endswith(' in Calendar')
    if action == 'open_contacts':
        return label.startswith('Open ') and label.endswith(' in Contacts')
    if action == 'open_mail':
        return label == 'Open in Mail' or (label.startswith('Open ') and label.endswith(' in Mail'))
    if action == 'open_dictionary':
        return label.startswith('Open “') and label.endswith('” in Dictionary')
    if action == 'open_fonts':
        return label.startswith('Open ') and label.endswith(' in Fonts')
    if action == 'open_store':
        pkg = outcome.get('package', '')
        return isinstance(pkg, str) and bool(re.fullmatch('[a-z0-9][a-z0-9+.-]{0,127}', pkg)) and label == f'View {pkg} in Store'
    if action == 'open_settings_page':
        page = outcome.get('page', '')
        return label == 'System Settings' and isinstance(page, str) and bool(re.fullmatch('[a-z_]{0,40}', page))
    if action == 'open_listen_timestamp':
        ts = outcome.get('timestamp', '')
        sec = outcome.get('seconds')
        raw_p = outcome.get('path', '')
        valid_ts = isinstance(ts, str) and bool(re.fullmatch(r'(?:\d+:)?\d{2}:\d{2}', ts))
        valid_sec = isinstance(sec, (int, float)) and not isinstance(sec, bool) and 0 <= sec <= 86400
        valid_path = (
            raw_p == ''
            or (isinstance(raw_p, str) and raw_p.startswith('/') and raw_p.isprintable() and raw_p == raw_p.strip() and Path(raw_p).name not in ('', '..'))
        )
        return bool(valid_ts and valid_sec and valid_path and label == f'Open at {ts} in Listen')
    raw = outcome.get('path')
    if not isinstance(raw, str) or not raw.startswith('/') or not raw.isprintable() or raw != raw.strip():
        return False
    name = Path(raw).name
    page = outcome.get('page')
    valid_page = type(page) is int and page > 0
    return bool(name and name != '..' and (
        (action == 'open_editor' and label == f'Open {name} in Editor') or
        (action == 'open_camera' and label == f'Open {name} in Camera') or
        (action == 'open_gorm' and name.endswith('.gorm') and label == f'Open {name} in Interface Builder') or
        (action == 'open_preview' and (
            label in ('Open Capture in Preview', 'Open Verification Sheet in Preview', f'Open {name} in Preview') or
            (valid_page and label == f'Open p. {page} in Preview'))) or
        (action == 'reveal_file' and label in ('Reveal in Files', f'Reveal {name} in Files')) or
        (action == 'open_files' and label == 'Open in Files') or
        (action == 'open_clip' and label == 'Open in Clip') or
        (action == 'open_projectcenter' and label == f'Open {name} in ProjectCenter') or
        (action == 'launch_project_app' and label == f'Launch {Path(raw).parent.name}')))


def _verified(tid, message):
    if not tid or message.get('role') != 'assistant' or not message.get('id'):
        return
    for outcome in (message.get('outcomes') or [])[:4]:
        if not isinstance(outcome, dict) or not outcome.get('id') or not _supported(outcome):
            continue
        context = json.dumps([tid, message['id'], outcome], sort_keys=True).encode()
        token = hmac.digest(_KEY, context, 'sha256').hex()
        yield dict(label=outcome['label'], token=token), outcome


def summarize(message, details=False, *, tid=None):
    """Build the broker's bounded wire view. Only pass tid for Safe Mode."""
    tools = message.get('tools') or []
    limit = 12 if details else 3
    recent = [t for t in tools[-limit:] if isinstance(t, dict)]
    row = dict(tools=[(_name(t.get('label')), _state(t.get('state'))) for t in recent])
    if len(tools) > len(recent):
        row['earlierTools'] = len(tools) - len(recent)
    if details:
        row['details'] = [_detail(t) for t in recent]
    if outcomes := [item for item, _ in _verified(tid, message)]:
        row['outcomes'] = outcomes
    return row


def actions(state):
    """Review current broker offers, newest reply first. Ignore message text."""
    if state.get('mode') != 'safe':
        return []
    replies = [m for m in reversed(state['messages']) if m.get('role') == 'assistant']
    offers = [(age, i, item) for age, m in enumerate(replies)
              for i, item in enumerate(m.get('outcomes', []), 1) if item.get('token')]
    counts = Counter(item['label'] for _, _, item in offers)
    choices = []
    for age, index, item in offers:
        label = item['label']
        if counts[label] > 1:
            when = 'Latest reply' if not age else '1 reply ago' if age == 1 else f'{age} replies ago'
            label = f'{label}  ·  {when}, result {index}'
        choices.append(dict(label=label, token=item['token']))
    return choices


def activate(broker, tid, revision, token):
    """Resolve the reviewed offer against the live thread, never client arguments."""
    with broker._lock:
        if broker.lock_path.exists():
            raise RuntimeError('Session is locked.')
        thread = broker._find_thread_locked(tid)
        if (not thread or thread['id'] != tid or thread.get('mode') != 'safe'
                or broker._console_scope_locked(thread)['revision'] != revision):
            raise ValueError('Conversation changed. Review the action again in Safe Mode.')
        selected = next((outcome.copy() for m in reversed(thread['messages'][-12:])
                         for item, outcome in _verified(tid, m) if item['token'] == token), None)
        if selected is None:
            raise ValueError('This action is no longer available. Refresh the conversation.')
    # Do not hold the thread lock over D-Bus or window activation. The native
    # dispatcher checks the lock screen and file existence again at handoff.
    try:
        if isinstance(selected.get('path'), str) and selected['path']:
            from lumen_mcp import is_protected_credential_path

            if is_protected_credential_path(selected['path'], home=broker.home_dir):
                raise PermissionError
        result = broker.activate_outcome(tid, selected)
    except PermissionError:
        raise ValueError('This file is unavailable in Safe Mode.') from None
    except (OSError, RuntimeError, ValueError):
        raise ValueError('Could not open this result. Check Assistant with Ctrl+O.') from None
    if not result.get('ok'):
        if selected.get('path'):
            raise ValueError('File no longer available. Check Assistant with Ctrl+O.')
        raise ValueError('Could not open this result. Check Assistant with Ctrl+O.')
    return dict(ok=True)


def rows(message, expanded=False, cells=None, motion=False):
    """Draw a chronological timeline with a fixed state column in monochrome too."""
    from console_art import reduced_motion
    from console_rich import width, wrap

    tools = message.get('tools', [])
    earlier = message.get('earlierTools', 0)
    if earlier:
        note = f'  … {earlier} earlier tool' + ('s' if earlier != 1 else '')
        for part in wrap(note, cells) if cells else [note]:
            yield 'muted', part
    details = message.get('details', [])
    for i, (name, state) in enumerate(tools):
        role, icon, status = _STATES[_state(state)]
        if state == 'running' and motion and not reduced_motion():
            icon = '◐◓◑◒'[int(time.monotonic() * 4) % 4]
        branch = '╰' if i == len(tools)-1 else '╭' if i == 0 else '├'
        prefix = f'  {branch} {icon} {status:<7}  '
        label = _LABELS.get(name, name.replace('_', ' ').capitalize() if '_' in name else name)
        if cells is None:
            yield role, prefix + label
        elif width(prefix + label) <= cells:
            yield (('muted', prefix[:4]), (role, prefix[4:]), ('text', label)), prefix + label
        else:
            yield role, prefix.rstrip()
            for part in wrap(label, cells-6):
                yield 'text', '      ' + part
        if expanded and i < len(details) and details[i]:
            for part in wrap(details[i], cells-6) if cells else [details[i]]:
                yield 'muted', '    │ ' + part
    for item in message.get('outcomes', []):
        for i, part in enumerate(wrap(item['label'], cells-4) if cells else [item['label']]):
            yield 'accent', ('    ' if i else '  ↗ ') + part
