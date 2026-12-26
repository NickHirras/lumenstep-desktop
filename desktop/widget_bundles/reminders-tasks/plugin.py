# SPDX-License-Identifier: GPL-2.0-or-later
"""Bundled plugin for LumenStep's Desktop-only Reminders & Tasks widget."""
from __future__ import annotations

from datetime import date, timedelta
import json
import os
from pathlib import Path
import re
import tempfile
from typing import Any


SOURCE_TYPES: tuple[str, ...] = ('tasks.reminders',)
ACTION_PREFIXES: tuple[str, ...] = ('reminders.',)
PRIVATE_SOURCE: bool = True

REFRESH_POLICY: dict[str, Any] = {
    'mode': 'event',
}

READS: dict[str, str] = {
    'tasks.reminders': (
        'Reads and updates personal reminders in widget state and an isolated '
        'local JSON store under ~/.local/state/lumenstep/widgets/reminders-tasks.json.'
    ),
}
WAKES: dict[str, str] = {
    'tasks.reminders': 'Event-driven (zero idle timers); updates on task actions, unlock, and workspace refresh.',
}

_STORE_REL_PATH = Path('.local') / 'state' / 'lumenstep' / 'widgets' / 'reminders-tasks.json'
_STORE_VERSION = 1
_MAX_TASKS = 50
_MAX_TITLE_LEN = 80
_VISIBLE_SLOTS = 4

_PRIORITIES: tuple[str, ...] = ('high', 'medium', 'low')
_PRIORITY_ORDER: dict[str, int] = {'high': 0, 'medium': 1, 'low': 2}
_PRIORITY_SHORT: dict[str, str] = {'high': 'High', 'medium': 'Med', 'low': 'Low'}
_PRIORITY_ALIASES: dict[str, str] = {
    '!high': 'high',
    '!urgent': 'high',
    '!p1': 'high',
    '!med': 'medium',
    '!medium': 'medium',
    '!p2': 'medium',
    '!low': 'low',
    '!p3': 'low',
}
_ISO_DATE_RE = re.compile(r'^\d{4}-\d{2}-\d{2}$')


def refresh_policy(settings: dict[str, Any], state: dict[str, Any]) -> dict[str, Any]:
    return {
        'mode': 'event',
        'effective_mode': 'event',
    }


def _default_tasks(today: date) -> list[dict[str, Any]]:
    return [
        {
            'id': 't-1',
            'title': 'Finalize Q4 launch checklist',
            'priority': 'high',
            'due': (today - timedelta(days=1)).isoformat(),
            'done': False,
        },
        {
            'id': 't-2',
            'title': 'Send invoice to Northwind',
            'priority': 'medium',
            'due': today.isoformat(),
            'done': False,
        },
        {
            'id': 't-3',
            'title': 'Book dental checkup',
            'priority': 'low',
            'due': (today + timedelta(days=1)).isoformat(),
            'done': False,
        },
        {
            'id': 't-4',
            'title': 'Draft release notes',
            'priority': 'medium',
            'due': (today + timedelta(days=4)).isoformat(),
            'done': False,
        },
        {
            'id': 't-5',
            'title': 'Renew domain certificate',
            'priority': 'high',
            'due': today.isoformat(),
            'done': True,
        },
    ]


def _normalize_priority(raw: Any, fallback: str = 'medium') -> str:
    val = str(raw or '').strip().lower()
    if val in _PRIORITY_ORDER:
        return val
    if val == 'med':
        return 'medium'
    return fallback if fallback in _PRIORITY_ORDER else 'medium'


def _normalize_due(raw: Any) -> str:
    val = str(raw or '').strip()
    if not val or not _ISO_DATE_RE.match(val):
        return ''
    try:
        return date.fromisoformat(val).isoformat()
    except ValueError:
        return ''


def _normalize_tasks(raw: Any) -> list[dict[str, Any]]:
    if not isinstance(raw, list):
        return []
    out: list[dict[str, Any]] = []
    seen_ids: set[str] = set()
    for idx, item in enumerate(raw[:_MAX_TASKS], start=1):
        if not isinstance(item, dict):
            continue
        title = str(item.get('title') or '').strip()[:_MAX_TITLE_LEN]
        if not title:
            continue
        raw_id = str(item.get('id') or f't-{idx}').strip()[:32]
        tid = raw_id if raw_id and raw_id not in seen_ids else f't-{idx}'
        while tid in seen_ids:
            tid = f'{tid}-x'
        seen_ids.add(tid)
        out.append({
            'id': tid,
            'title': title,
            'priority': _normalize_priority(item.get('priority')),
            'due': _normalize_due(item.get('due')),
            'done': bool(item.get('done', False)),
        })
    return out


def _is_preview(broker: Any, state: dict[str, Any]) -> bool:
    if broker is None:
        return True
    if state.get('_preview') or getattr(broker, 'preview', False):
        return True
    preview_map = getattr(broker, '_catalog_preview_state', None)
    if isinstance(preview_map, dict) and any(s is state for s in preview_map.values()):
        return True
    return False


def _store_path(broker: Any, state: dict[str, Any]) -> Path | None:
    if _is_preview(broker, state):
        return None
    explicit = state.get('_store_path')
    if explicit:
        return Path(str(explicit))
    home_raw = getattr(broker, 'home_dir', None)
    if home_raw is None:
        return None
    home_path = Path(home_raw)
    try:
        is_real_home = home_path.resolve() == Path.home().resolve()
    except OSError:
        return None
    if is_real_home and not getattr(broker, 'personal', True):
        return None
    return home_path / _STORE_REL_PATH


def _read_store(path: Path) -> dict[str, Any] | None:
    try:
        payload = json.loads(path.read_text(encoding='utf-8'))
    except (OSError, ValueError):
        return None
    return payload if isinstance(payload, dict) else None


def _write_store(path: Path, tasks: list[dict[str, Any]], hide_done: bool) -> None:
    payload = {
        'version': _STORE_VERSION,
        'hide_done': bool(hide_done),
        'tasks': tasks,
    }
    encoded = json.dumps(payload, indent=2).encode('utf-8')
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
        fd, tmp_name = tempfile.mkstemp(prefix='.reminders-', suffix='.tmp', dir=str(path.parent))
        try:
            os.fchmod(fd, 0o600)
            os.write(fd, encoded)
            os.close(fd)
            fd = -1
            os.replace(tmp_name, path)
        finally:
            if fd >= 0:
                os.close(fd)
            if os.path.exists(tmp_name):
                try:
                    os.unlink(tmp_name)
                except OSError:
                    pass
    except OSError:
        return


def _load_data(
    broker: Any,
    settings: dict[str, Any],
    state: dict[str, Any],
    today: date,
) -> tuple[list[dict[str, Any]], bool, Path | None]:
    path = _store_path(broker, state)
    disk = _read_store(path) if path is not None and path.is_file() else None

    if 'tasks' in state and isinstance(state.get('tasks'), list):
        tasks = _normalize_tasks(state['tasks'])
    elif disk is not None and isinstance(disk.get('tasks'), list):
        tasks = _normalize_tasks(disk['tasks'])
    else:
        tasks = _default_tasks(today)

    if 'hide_done' in state:
        hide_done = bool(state['hide_done'])
    elif disk is not None and 'hide_done' in disk:
        hide_done = bool(disk['hide_done'])
    else:
        hide_done = str(settings.get('hide_done') or 'off').strip().lower() == 'on'

    return tasks, hide_done, path


def _save_data(
    path: Path | None,
    state: dict[str, Any],
    tasks: list[dict[str, Any]],
    hide_done: bool,
) -> None:
    state['tasks'] = tasks
    state['hide_done'] = bool(hide_done)
    if path is not None:
        _write_store(path, tasks, hide_done)


def _due_label(due_iso: str, today: date, *, done: bool) -> tuple[str, bool]:
    if not due_iso:
        return ('No due date', False)
    try:
        due_d = date.fromisoformat(due_iso)
    except ValueError:
        return ('No due date', False)
    delta = (due_d - today).days
    if delta < 0:
        return (f'Overdue · {due_d.isoformat()}', not done)
    if delta == 0:
        return ('Today', False)
    if delta == 1:
        return ('Tomorrow', False)
    return (due_d.isoformat(), False)


def _short_due_label(due_iso: str, today: date, *, done: bool) -> str:
    if not due_iso:
        return 'No date'
    try:
        due_d = date.fromisoformat(due_iso)
    except ValueError:
        return 'No date'
    delta = (due_d - today).days
    if delta < 0 and not done:
        return 'Overdue'
    if delta == 0:
        return 'Today'
    if delta == 1:
        return 'Tomorrow'
    return due_d.isoformat()


def _sort_key(task: dict[str, Any], today_iso: str) -> tuple[int, int, str, int, str]:
    done = 1 if task.get('done') else 0
    due = str(task.get('due') or '')
    if not due:
        due_bucket = 2
        due_sort = '9999-99-99'
    elif due < today_iso and not done:
        due_bucket = 0
        due_sort = due
    else:
        due_bucket = 1
        due_sort = due
    pri = _PRIORITY_ORDER.get(str(task.get('priority') or 'medium'), 1)
    return (done, due_bucket, due_sort, pri, str(task.get('id') or ''))


def _next_task_id(tasks: list[dict[str, Any]]) -> str:
    used = {str(t.get('id') or '') for t in tasks}
    max_num = 0
    for tid in used:
        if tid.startswith('t-') and tid[2:].isdigit():
            max_num = max(max_num, int(tid[2:]))
    cand = f't-{max_num + 1}'
    while cand in used:
        max_num += 1
        cand = f't-{max_num + 1}'
    return cand


def _parse_quick_add(
    raw: str,
    today: date,
    *,
    default_priority: str = 'medium',
) -> tuple[str, str, str]:
    priority = _normalize_priority(default_priority, fallback='medium')
    due = today.isoformat()
    words: list[str] = []
    for token in raw.split():
        low = token.lower()
        if low in _PRIORITY_ALIASES:
            priority = _PRIORITY_ALIASES[low]
            continue
        if low == '@today':
            due = today.isoformat()
            continue
        if low in ('@tomorrow', '@tmrw'):
            due = (today + timedelta(days=1)).isoformat()
            continue
        if low.startswith('@') and _ISO_DATE_RE.match(low[1:]):
            parsed = _normalize_due(low[1:])
            if parsed:
                due = parsed
                continue
        words.append(token)
    title = ' '.join(words).strip()[:_MAX_TITLE_LEN]
    return title, priority, due


def _find_task_index(tasks: list[dict[str, Any]], args: dict[str, Any]) -> int:
    tid = args.get('id')
    if tid is not None and str(tid).strip():
        want = str(tid).strip()
        for idx, task in enumerate(tasks):
            if task['id'] == want:
                return idx
        return -1
    raw_idx = args.get('index')
    if raw_idx is not None:
        try:
            idx = int(raw_idx)
        except (TypeError, ValueError):
            return -1
        return idx if 0 <= idx < len(tasks) else -1
    return -1


def resolve(broker: Any, settings: dict[str, Any], state: dict[str, Any]) -> dict[str, Any]:
    today = date.today()
    today_iso = today.isoformat()
    tasks, hide_done, _ = _load_data(broker, settings, state, today)

    ordered = sorted(tasks, key=lambda t: _sort_key(t, today_iso))
    open_tasks = [t for t in ordered if not t['done']]
    done_tasks = [t for t in ordered if t['done']]
    overdue_count = sum(1 for t in open_tasks if t['due'] and t['due'] < today_iso)
    visible = open_tasks if hide_done else ordered

    total_count = len(ordered)
    open_count = len(open_tasks)
    done_count = len(done_tasks)

    if total_count == 0:
        summary_line = 'No reminders yet'
        overdue_footer = 'Add a task in the Add tab'
        stats_line = '0 open · 0 done'
        empty_filter_msg = 'No reminders yet — add one in Add.'
    elif open_count == 0:
        summary_line = 'All caught up!'
        overdue_footer = f'0 open · {done_count} completed'
        stats_line = f'0 open · {done_count} done'
        empty_filter_msg = 'All tasks completed!' if hide_done else 'All caught up!'
    elif overdue_count:
        summary_line = f'{open_count} open · {overdue_count} overdue'
        overdue_footer = f'{overdue_count} overdue · {open_count} open'
        stats_line = f'{open_count} open · {overdue_count} overdue · {done_count} done'
        empty_filter_msg = ''
    else:
        summary_line = f'{open_count} open'
        overdue_footer = f'No overdue · {open_count} open'
        stats_line = f'{open_count} open · {done_count} done'
        empty_filter_msg = ''

    feedback_line = str(state.get('feedback') or '').strip()
    next_open_line = f'Next: {open_tasks[0]["title"]}' if open_tasks else 'All tasks completed!'

    out: dict[str, Any] = {
        'summary_line': summary_line,
        'has_overdue': overdue_count > 0,
        'no_overdue': overdue_count == 0,
        'total_count': total_count,
        'open_count': open_count,
        'done_count': done_count,
        'overdue_count': overdue_count,
        'progress_max': max(1, total_count),
        'has_done': done_count > 0,
        'hide_done': hide_done,
        'done_summary': f'{done_count} of {total_count} completed' if total_count else 'No tasks yet',
        'overdue_footer': overdue_footer,
        'visible_empty': len(visible) == 0,
        'empty_filter_msg': empty_filter_msg or 'No tasks to show',
        'has_feedback': bool(feedback_line),
        'no_feedback': not bool(feedback_line),
        'feedback_line': feedback_line,
        'next_open_line': next_open_line,
        'stats_line': stats_line,
    }

    for slot in range(_VISIBLE_SLOTS):
        prefix = f'task_{slot + 1}'
        if slot < len(visible):
            t = visible[slot]
            pri = t['priority']
            pri_short = _PRIORITY_SHORT[pri]
            due_lbl, is_overdue = _due_label(t['due'], today, done=t['done'])
            detail = f'{pri_short} · {due_lbl}' if due_lbl else pri_short
            out.update({
                f'{prefix}_visible': True,
                f'{prefix}_id': t['id'],
                f'{prefix}_title': t['title'],
                f'{prefix}_done': t['done'],
                f'{prefix}_priority': pri,
                f'{prefix}_priority_label': pri_short,
                f'{prefix}_is_high': pri == 'high',
                f'{prefix}_is_med': pri == 'medium',
                f'{prefix}_is_low': pri == 'low',
                f'{prefix}_due_label': due_lbl,
                f'{prefix}_is_overdue': is_overdue,
                f'{prefix}_not_overdue': not is_overdue,
                f'{prefix}_detail': detail,
            })
        else:
            out.update({
                f'{prefix}_visible': False,
                f'{prefix}_id': '',
                f'{prefix}_title': '',
                f'{prefix}_done': False,
                f'{prefix}_priority': 'low',
                f'{prefix}_priority_label': 'Low',
                f'{prefix}_is_high': False,
                f'{prefix}_is_med': False,
                f'{prefix}_is_low': True,
                f'{prefix}_due_label': '',
                f'{prefix}_is_overdue': False,
                f'{prefix}_not_overdue': True,
                f'{prefix}_detail': '',
            })

    out['open_preview_rows'] = [
        {
            'title': t['title'],
            'detail': _short_due_label(t['due'], today, done=False),
            'icon': 'clock',
        }
        for t in open_tasks[:4]
    ]
    out['done_rows'] = [
        {
            'title': t['title'],
            'detail': _PRIORITY_SHORT[t['priority']],
            'icon': 'check',
        }
        for t in done_tasks[:6]
    ]
    return out


def on_action(
    broker: Any,
    action: str,
    args: dict[str, Any],
    settings: dict[str, Any],
    state: dict[str, Any],
    *,
    dropped_paths: list[str] | None = None,
    dropped_text: str | None = None,
) -> dict[str, Any] | None:
    today = date.today()
    tasks, hide_done, path = _load_data(broker, settings, state, today)

    if action == 'reminders.toggle_task':
        idx = _find_task_index(tasks, args)
        if idx < 0:
            return {'ok': False, 'error': 'Task not found.'}
        tasks[idx]['done'] = not bool(tasks[idx]['done'])
        t = tasks[idx]
        state['feedback'] = f'{"Completed" if t["done"] else "Reopened"}: {t["title"]}'
        _save_data(path, state, tasks, hide_done)
        return {'ok': True, 'id': t['id'], 'done': t['done']}

    if action == 'reminders.cycle_priority':
        idx = _find_task_index(tasks, args)
        if idx < 0:
            return {'ok': False, 'error': 'Task not found.'}
        cur = _normalize_priority(tasks[idx].get('priority'))
        nxt = _PRIORITIES[(_PRIORITIES.index(cur) + 1) % len(_PRIORITIES)]
        tasks[idx]['priority'] = nxt
        state['feedback'] = f'{tasks[idx]["title"]} → {_PRIORITY_SHORT[nxt]} priority'
        _save_data(path, state, tasks, hide_done)
        return {'ok': True, 'id': tasks[idx]['id'], 'priority': nxt}

    if action == 'reminders.toggle_hide_done':
        new_val = not hide_done
        state['feedback'] = 'Hiding completed tasks' if new_val else 'Showing all tasks'
        _save_data(path, state, tasks, new_val)
        return {'ok': True, 'hide_done': new_val}

    if action == 'reminders.clear_done':
        kept = [t for t in tasks if not t['done']]
        removed = len(tasks) - len(kept)
        if removed == 0:
            state['feedback'] = 'No completed tasks to clear.'
        else:
            noun = 'task' if removed == 1 else 'tasks'
            state['feedback'] = f'Cleared {removed} completed {noun}.'
        _save_data(path, state, kept, hide_done)
        return {'ok': True, 'removed': removed, 'remaining': len(kept)}

    if action == 'reminders.add_task':
        raw = str(args.get('text') if args.get('text') is not None else (dropped_text or '')).strip()
        default_pri = _normalize_priority(settings.get('default_priority'), fallback='medium')
        title, priority, due = _parse_quick_add(raw, today, default_priority=default_pri)
        if not title:
            state['feedback'] = 'Enter a task title first.'
            return {'ok': False, 'error': 'Enter a task title first.'}
        new_task = {
            'id': _next_task_id(tasks),
            'title': title,
            'priority': priority,
            'due': due,
            'done': False,
        }
        tasks.insert(0, new_task)
        tasks = tasks[:_MAX_TASKS]
        due_short = _short_due_label(due, today, done=False)
        state['feedback'] = f'Added: {title} ({_PRIORITY_SHORT[priority]} · {due_short})'
        _save_data(path, state, tasks, hide_done)
        return {'ok': True, 'task': new_task, 'count': len(tasks)}

    return None
