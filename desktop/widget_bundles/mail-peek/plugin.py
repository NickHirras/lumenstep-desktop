# SPDX-License-Identifier: GPL-2.0-or-later
"""Bundled plugin for LumenStep's Desktop-only Mail Peek widget.

Provides a deterministic, read-only sample inbox with zero network access,
zero send/delete actions, unread filtering, message stepping, and safe
open-in-Mail hooks.
"""
from __future__ import annotations

import re
from typing import Any

import clock_format


SOURCE_TYPES: tuple[str, ...] = ('mail.peek',)
ACTION_PREFIXES: tuple[str, ...] = ('mail_peek.',)
PRIVATE_SOURCE: bool = True

REFRESH_POLICY: dict[str, Any] = {
    'mode': 'event',
}

READS: dict[str, str] = {
    'mail.peek': 'Reads a read-only local Mail store summary (mbox/SQLite); no network access, no sending or deletion.',
}
WAKES: dict[str, str] = {
    'mail.peek': 'Event-driven on local Mail store updates (0 idle timers at rest).',
}

_CLOCK_RE = re.compile(r'^\d{1,2}:\d{2}$')

DEFAULT_MESSAGES: tuple[dict[str, Any], ...] = (
    {
        'id': 'msg-1',
        'sender': 'Maya Lin',
        'subject': 'Q4 launch plan',
        'snippet': "Draft timeline is ready for final review before Friday's demo. Please flag any blockers on the mobile checklist.",
        'time': '09:42',
        'unread': True,
    },
    {
        'id': 'msg-2',
        'sender': 'Devon Patel',
        'subject': 'Design review notes',
        'snippet': 'Updated spacing tokens and dark-mode contrast checks for the inbox summary card. Ready for another pass.',
        'time': '08:15',
        'unread': True,
    },
    {
        'id': 'msg-3',
        'sender': 'Build Bot',
        'subject': 'Release check passed',
        'snippet': 'All unit checks and layout verification gates finished green in 1m 42s with zero warnings.',
        'time': '07:04',
        'unread': True,
    },
    {
        'id': 'msg-4',
        'sender': 'Hannah Brooks',
        'subject': 'Studio booking',
        'snippet': 'Reserved Studio B for Thursday afternoon walkthrough from 14:00 to 15:00. AV cart is included.',
        'time': 'Yday',
        'unread': False,
    },
    {
        'id': 'msg-5',
        'sender': 'Owen Alvarez',
        'subject': 'Weekly digest',
        'snippet': 'Three accessibility improvements landed this week, including keyboard focus polish across utility windows.',
        'time': 'Dec 23',
        'unread': False,
    },
)


def refresh_policy(settings: dict[str, Any], state: dict[str, Any]) -> dict[str, Any]:
    return {
        'mode': 'event',
        'effective_mode': 'event',
    }


def _is_preview(broker: Any, state: dict[str, Any]) -> bool:
    if broker is None:
        return True
    if bool(state.get('_preview')) or bool(getattr(broker, 'is_preview', False)):
        return True
    preview_map = getattr(broker, '_catalog_preview_state', None)
    if isinstance(preview_map, dict) and any(v is state for v in preview_map.values()):
        return True
    return False


def _time_mode(raw: Any) -> str | None:
    val = str(raw or 'auto').strip().lower()
    return val if val in ('12h', '24h') else None


def _format_msg_time(raw: Any, mode: str | None) -> str:
    text = str(raw or '').strip()
    if _CLOCK_RE.match(text):
        return clock_format.format_value(text, mode=mode)
    return text


def _unread_only(settings: dict[str, Any], state: dict[str, Any]) -> bool:
    if 'unread_only' in state:
        return bool(state['unread_only'])
    return str(settings.get('unread_only') or 'off').strip().lower() == 'on'


def _preview_count(settings: dict[str, Any]) -> int:
    raw = settings.get('preview_count', 3)
    try:
        val = int(raw)
    except (TypeError, ValueError):
        return 3
    return max(2, min(4, val))


def _normalize_messages(raw: list[Any]) -> list[dict[str, Any]]:
    out: list[dict[str, Any]] = []
    for idx, item in enumerate(raw):
        if not isinstance(item, dict):
            continue
        mid = str(item.get('id') or f'msg-{idx + 1}').strip()
        sender = str(item.get('sender') or 'Unknown').strip()
        subject = str(item.get('subject') or '(No subject)').strip()
        snippet = str(item.get('snippet') or '').strip()
        when = str(item.get('time') or '').strip()
        unread = bool(item.get('unread', False))
        out.append({
            'id': mid,
            'sender': sender,
            'subject': subject,
            'snippet': snippet,
            'time': when,
            'unread': unread,
        })
    return out


def _messages(
    broker: Any,
    state: dict[str, Any],
) -> tuple[list[dict[str, Any]], int | None, int | None, bool]:
    """Return (messages, unread_override, total_override, is_live)."""
    raw = state.get('messages')
    if isinstance(raw, list):
        return (_normalize_messages(raw), None, None, False)
    if not _is_preview(broker, state):
        reader = getattr(broker, 'read_local_mail_peek', None)
        if callable(reader):
            try:
                live = reader()
            except Exception:
                live = None
            if isinstance(live, dict) and isinstance(live.get('messages'), list):
                msgs = _normalize_messages(live['messages'])
                try:
                    unread_ov = int(live['unread_count']) if live.get('unread_count') is not None else None
                except (TypeError, ValueError):
                    unread_ov = None
                try:
                    total_ov = int(live['total_count']) if live.get('total_count') is not None else None
                except (TypeError, ValueError):
                    total_ov = None
                return (msgs, unread_ov, total_ov, True)
    return ([dict(m) for m in DEFAULT_MESSAGES], None, None, False)


def _filtered_messages(
    broker: Any,
    settings: dict[str, Any],
    state: dict[str, Any],
) -> tuple[list[dict[str, Any]], list[dict[str, Any]], bool, int | None, int | None, bool]:
    all_msgs, unread_ov, total_ov, is_live = _messages(broker, state)
    only_unread = _unread_only(settings, state)
    visible = [m for m in all_msgs if m['unread']] if only_unread else all_msgs
    return all_msgs, visible, only_unread, unread_ov, total_ov, is_live


def _selected_index(state: dict[str, Any], total: int) -> int:
    if total <= 0:
        return 0
    raw = state.get('selected_index', 0)
    try:
        idx = int(raw)
    except (TypeError, ValueError):
        return 0
    return idx % total


def _maybe_launch_mail(broker: Any, state: dict[str, Any], launch_args: list[str]) -> bool:
    """Launch Mail only on a live non-preview broker that exposes the hook."""
    if broker is None:
        return False
    if not bool(getattr(broker, 'personal', False)):
        return False
    if bool(state.get('_preview')) or bool(getattr(broker, 'is_preview', False)):
        return False
    preview_map = getattr(broker, '_catalog_preview_state', None)
    if isinstance(preview_map, dict) and any(v is state for v in preview_map.values()):
        return False
    launcher = getattr(broker, '_launch_desktop_target', None)
    if not callable(launcher):
        return False
    launcher('Mail', list(launch_args))
    return True


def resolve(broker: Any, settings: dict[str, Any], state: dict[str, Any]) -> dict[str, Any]:
    mode = _time_mode(settings.get('time_format')) or clock_format.effective_clock_format()
    all_msgs, visible, only_unread, unread_ov, total_ov, is_live = _filtered_messages(broker, settings, state)
    limit = _preview_count(settings)

    unread_count = unread_ov if unread_ov is not None else sum(1 for m in all_msgs if m['unread'])
    total_count = total_ov if total_ov is not None else len(all_msgs)

    if total_count == 0:
        unread_label = 'Inbox empty'
        inbox_meta = 'No messages in inbox'
    elif unread_count == 0:
        unread_label = 'All caught up'
        inbox_meta = f'0 unread · {total_count} total'
    elif unread_count == 1:
        unread_label = '1 unread'
        inbox_meta = f'1 unread · {total_count} total'
    else:
        unread_label = f'{unread_count} unread'
        inbox_meta = f'{unread_count} unread · {total_count} total'

    if only_unread and total_count > 0:
        inbox_meta = f'Unread only · {len(visible)} shown'

    rows: list[dict[str, Any]] = []
    for msg in visible[:limit]:
        rows.append({
            'title': f"{msg['sender']} · {msg['subject']}",
            'detail': _format_msg_time(msg['time'], mode),
            'icon': 'mail' if msg['unread'] else 'check',
            'action': 'mail_peek.open_message',
            'target': msg['id'],
        })

    if visible:
        idx = _selected_index(state, len(visible))
        sel = visible[idx]
        sel_time = _format_msg_time(sel['time'], mode)
        selected_pos = f'{idx + 1} / {len(visible)}'
        selected_sender = sel['sender']
        selected_sender_line = f"{sel['sender']} · {sel_time}" if sel_time else sel['sender']
        selected_subject = sel['subject']
        selected_snippet = sel['snippet'] or 'No preview text available.'
        selected_is_unread = bool(sel['unread'])
        selected_is_read = not selected_is_unread
        selected_state_label = 'Unread' if selected_is_unread else 'Read'
        selected_id = sel['id']
    else:
        selected_pos = '0 / 0'
        selected_sender = 'No messages'
        selected_sender_line = 'Inbox empty' if total_count == 0 else 'No unread messages'
        selected_subject = 'All quiet here' if total_count == 0 else 'All caught up'
        selected_snippet = (
            'No messages in your inbox right now.'
            if total_count == 0
            else 'Turn off Unread only to peek at read messages.'
        )
        selected_is_unread = False
        selected_is_read = False
        selected_state_label = 'Empty'
        selected_id = ''

    last_opened = state.get('last_opened')
    if isinstance(last_opened, dict) and last_opened.get('target'):
        if last_opened['target'] == 'inbox':
            last_opened_label = 'Opened: Inbox'
        else:
            subject_hint = str(last_opened.get('subject') or last_opened.get('message_id') or 'Message')
            last_opened_label = f'Opened: {subject_hint}'
    else:
        last_opened_label = 'Opened: None yet'

    return {
        'unread_count': unread_count,
        'unread_label': unread_label,
        'inbox_meta': inbox_meta,
        'filter_badge': 'Unread only' if only_unread else 'All mail',
        'has_messages': bool(visible),
        'no_visible_messages': not bool(visible),
        'has_unread': unread_count > 0,
        'all_caught_up': unread_count == 0,
        'unread_only': only_unread,
        'messages_rows': rows,
        'selected_pos': selected_pos,
        'selected_sender': selected_sender,
        'selected_sender_line': selected_sender_line,
        'selected_subject': selected_subject,
        'selected_snippet': selected_snippet,
        'selected_state_label': selected_state_label,
        'selected_is_unread': selected_is_unread,
        'selected_is_read': selected_is_read,
        'selected_id': selected_id,
        'last_opened_label': last_opened_label,
        'preview_count_label': f'Showing up to {limit} rows',
        'refresh_label': 'Event-driven · Local Mail' if is_live else 'Event-driven · Desktop only',
        'read_only_note': 'Read-only preview · No send or delete',
    }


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
    if action == 'mail_peek.toggle_unread_only':
        new_val = not _unread_only(settings, state)
        state['unread_only'] = new_val
        state['selected_index'] = 0
        return {'ok': True, 'unread_only': new_val}

    if action == 'mail_peek.reset_filters':
        state['unread_only'] = False
        state['selected_index'] = 0
        return {'ok': True, 'unread_only': False, 'selected_index': 0}

    if action in ('mail_peek.next_message', 'mail_peek.prev_message'):
        _, visible, _, _, _, _ = _filtered_messages(broker, settings, state)
        if not visible:
            state['selected_index'] = 0
            return {'ok': True, 'selected_index': 0, 'message_id': None}
        step = 1 if action == 'mail_peek.next_message' else -1
        new_idx = (_selected_index(state, len(visible)) + step) % len(visible)
        state['selected_index'] = new_idx
        return {'ok': True, 'selected_index': new_idx, 'message_id': visible[new_idx]['id']}

    if action == 'mail_peek.open_inbox':
        record: dict[str, Any] = {'target': 'inbox', 'app': 'Mail', 'message_id': None}
        state['last_opened'] = record
        launched = _maybe_launch_mail(broker, state, [])
        return {'ok': True, 'opened': 'inbox', 'last_opened': record, 'launched': launched}

    if action == 'mail_peek.open_message':
        all_msgs, visible, _, _, _, _ = _filtered_messages(broker, settings, state)
        req_id = str(args.get('message_id') or args.get('target') or '').strip()
        target_msg: dict[str, Any] | None = None
        if req_id:
            target_msg = next((m for m in all_msgs if m['id'] == req_id), None)
        elif visible:
            target_msg = visible[_selected_index(state, len(visible))]
        if target_msg is None:
            return {'ok': False, 'error': 'No message available to open.'}
        record = {
            'target': 'message',
            'app': 'Mail',
            'message_id': target_msg['id'],
            'subject': target_msg['subject'],
        }
        state['last_opened'] = record
        launched = _maybe_launch_mail(broker, state, ['--message', target_msg['id']])
        return {
            'ok': True,
            'opened': 'message',
            'message_id': target_msg['id'],
            'last_opened': record,
            'launched': launched,
        }

    return None
