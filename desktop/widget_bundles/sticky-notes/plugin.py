# SPDX-License-Identifier: GPL-2.0-or-later
"""Bundled plugin for LumenStep's Desktop-only Sticky Notes widget."""
from __future__ import annotations

from datetime import datetime
import json
import os
from pathlib import Path
import tempfile
from typing import Any
import uuid


SOURCE_TYPES: tuple[str, ...] = ('notes.sticky',)
ACTION_PREFIXES: tuple[str, ...] = ('sticky.',)
PRIVATE_SOURCE: bool = True

REFRESH_POLICY: dict[str, Any] = {
    'mode': 'event',
}

READS: dict[str, str] = {
    'notes.sticky': 'Reads and stores your personal sticky notes locally in widget state and ~/.local/state/lumenstep/widgets/sticky-notes.json.',
}
WAKES: dict[str, str] = {
    'notes.sticky': 'Event-driven only; never wakes in the background.',
}

COLORS: tuple[dict[str, str], ...] = (
    {'id': 'indigo', 'label': 'Indigo', 'tone': 'accent'},
    {'id': 'amber', 'label': 'Amber', 'tone': 'warning'},
    {'id': 'mint', 'label': 'Mint', 'tone': 'success'},
    {'id': 'rose', 'label': 'Rose', 'tone': 'danger'},
    {'id': 'slate', 'label': 'Slate', 'tone': 'ink'},
)
_COLOR_BY_ID: dict[str, dict[str, str]] = {c['id']: c for c in COLORS}
_COLOR_IDS: tuple[str, ...] = tuple(c['id'] for c in COLORS)

_MAX_NOTES = 24
_MAX_TEXT_LEN = 240
_STORE_VERSION = 1

DEFAULT_NOTES: tuple[dict[str, str], ...] = (
    {
        'id': 'note-1',
        'text': 'Pick up oat milk, coffee beans, and fresh sourdough after work.',
        'color': 'amber',
        'updated_at': '',
    },
    {
        'id': 'note-2',
        'text': 'Share release checklist with design team.',
        'color': 'indigo',
        'updated_at': '',
    },
    {
        'id': 'note-3',
        'text': 'Water monstera and basil on balcony.',
        'color': 'mint',
        'updated_at': '',
    },
)


def refresh_policy(settings: dict[str, Any], state: dict[str, Any]) -> dict[str, Any]:
    return {
        'mode': 'event',
        'effective_mode': 'event',
    }


def _norm_color(raw: Any, fallback: str = 'amber') -> str:
    val = str(raw or '').strip().lower()
    if val in _COLOR_BY_ID:
        return val
    return fallback if fallback in _COLOR_BY_ID else 'amber'


def _norm_font_size(raw: Any, fallback: str = 'compact') -> str:
    val = str(raw or '').strip().lower()
    if val in ('compact', 'large'):
        return val
    return fallback if fallback in ('compact', 'large') else 'compact'


def _now_iso() -> str:
    return datetime.now().astimezone().isoformat(timespec='seconds')


def _norm_note(raw: Any, default_color: str) -> dict[str, str] | None:
    if isinstance(raw, str):
        text = raw.strip()[:_MAX_TEXT_LEN]
        if not text:
            return None
        return {
            'id': f'note-{uuid.uuid4().hex[:8]}',
            'text': text,
            'color': _norm_color(default_color),
            'updated_at': '',
        }
    if not isinstance(raw, dict):
        return None
    text = str(raw.get('text') or '').strip()[:_MAX_TEXT_LEN]
    if not text:
        return None
    nid = str(raw.get('id') or '').strip()[:32] or f'note-{uuid.uuid4().hex[:8]}'
    return {
        'id': nid,
        'text': text,
        'color': _norm_color(raw.get('color'), default_color),
        'updated_at': str(raw.get('updated_at') or '').strip()[:40],
    }


def _default_notes_list(default_color: str) -> list[dict[str, str]]:
    out = [dict(n) for n in DEFAULT_NOTES]
    if out and default_color in _COLOR_BY_ID:
        out[0]['color'] = default_color
    return out


def _is_preview_context(broker: Any, state: dict[str, Any]) -> bool:
    if bool(state.get('_preview')):
        return True
    if broker is None:
        return False
    if bool(getattr(broker, 'preview', False)) or bool(getattr(broker, '_preview', False)):
        return True
    preview_map = getattr(broker, '_catalog_preview_state', None)
    if isinstance(preview_map, dict) and any(ps is state for ps in preview_map.values()):
        return True
    return False


def _store_path(broker: Any, state: dict[str, Any]) -> Path | None:
    """Resolve isolated JSON store path, skipping disk I/O for preview/None/real-$HOME tests."""
    if _is_preview_context(broker, state):
        return None
    override = state.get('_store_path')
    if isinstance(override, (str, Path)) and str(override).strip():
        return Path(str(override).strip()).expanduser()
    if broker is None:
        return None
    home_raw = getattr(broker, 'home_dir', None)
    if home_raw is None:
        return None
    home_path = Path(home_raw)
    if not getattr(broker, 'personal', True):
        try:
            if home_path.resolve() == Path.home().resolve():
                return None
        except OSError:
            return None
    return home_path / '.local' / 'state' / 'lumenstep' / 'widgets' / 'sticky-notes.json'


def _read_store(path: Path | None, default_color: str) -> dict[str, Any] | None:
    if path is None or not path.is_file():
        return None
    try:
        payload = json.loads(path.read_text(encoding='utf-8'))
    except (OSError, ValueError, TypeError):
        return None
    if not isinstance(payload, dict):
        return None
    raw_notes = payload.get('notes')
    if not isinstance(raw_notes, list):
        return None
    notes: list[dict[str, str]] = []
    for item in raw_notes[:_MAX_NOTES]:
        norm = _norm_note(item, default_color)
        if norm is not None:
            notes.append(norm)
    try:
        idx = int(payload.get('active_index', 0) or 0)
    except (TypeError, ValueError):
        idx = 0
    if notes:
        idx = max(0, min(len(notes) - 1, idx))
    else:
        idx = 0
    out: dict[str, Any] = {'notes': notes, 'active_index': idx}
    if 'font_size' in payload:
        out['font_size'] = _norm_font_size(payload.get('font_size'))
    return out


def _write_store(path: Path | None, notes: list[dict[str, str]], active_index: int, font_size: str) -> None:
    if path is None:
        return
    payload = {
        'version': _STORE_VERSION,
        'active_index': active_index,
        'font_size': font_size,
        'notes': notes,
    }
    encoded = json.dumps(payload, indent=2, ensure_ascii=False) + '\n'
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
        fd, tmp_name = tempfile.mkstemp(prefix='.sticky-notes-', suffix='.tmp', dir=path.parent)
        try:
            with os.fdopen(fd, 'w', encoding='utf-8') as fh:
                fh.write(encoded)
            os.chmod(tmp_name, 0o600)
            os.replace(tmp_name, path)
        except Exception:
            try:
                os.unlink(tmp_name)
            except OSError:
                pass
            raise
    except OSError:
        return


def _load_bundle_state(
    broker: Any,
    settings: dict[str, Any],
    state: dict[str, Any],
) -> tuple[list[dict[str, str]], int, str, Path | None]:
    default_color = _norm_color(settings.get('default_color'), 'amber')
    default_font = _norm_font_size(settings.get('default_font_size'), 'compact')
    store_path = _store_path(broker, state)

    notes: list[dict[str, str]]
    active_index = 0
    font_size = _norm_font_size(state.get('font_size'), default_font)

    if isinstance(state.get('notes'), list):
        notes = []
        for item in state['notes'][:_MAX_NOTES]:
            norm = _norm_note(item, default_color)
            if norm is not None:
                notes.append(norm)
        try:
            active_index = int(state.get('active_index', 0) or 0)
        except (TypeError, ValueError):
            active_index = 0
    else:
        stored = _read_store(store_path, default_color)
        if stored is not None:
            notes = stored['notes']
            active_index = stored['active_index']
            if 'font_size' not in state and 'font_size' in stored:
                font_size = stored['font_size']
        else:
            notes = _default_notes_list(default_color)
            active_index = 0

    if notes:
        active_index = max(0, min(len(notes) - 1, active_index))
    else:
        active_index = 0
    return notes, active_index, font_size, store_path


def _persist(
    state: dict[str, Any],
    store_path: Path | None,
    notes: list[dict[str, str]],
    active_index: int,
    font_size: str,
) -> None:
    clamped = max(0, min(len(notes) - 1, active_index)) if notes else 0
    state['notes'] = notes
    state['active_index'] = clamped
    state['font_size'] = font_size
    _write_store(store_path, notes, clamped, font_size)


def _snippet(text: str, limit: int = 44) -> str:
    flat = ' '.join(text.split())
    if len(flat) <= limit:
        return flat
    return flat[:limit - 1].rstrip() + '…'


def _plural_notes(count: int) -> str:
    return '1 note' if count == 1 else f'{count} notes'


def resolve(broker: Any, settings: dict[str, Any], state: dict[str, Any]) -> dict[str, Any]:
    notes, active_index, font_size, _ = _load_bundle_state(broker, settings, state)
    default_color = _norm_color(settings.get('default_color'), 'amber')
    has_notes = bool(notes)
    count = len(notes)

    if has_notes:
        active = notes[active_index]
        color_id = _norm_color(active.get('color'), default_color)
        note_body = active['text']
    else:
        color_id = default_color
        note_body = 'No sticky notes yet — open Edit or tap + New.'

    color_meta = _COLOR_BY_ID[color_id]
    color_label = color_meta['label']
    is_large = font_size == 'large'
    font_label = 'Large text' if is_large else 'Compact text'

    if has_notes:
        note_header = f'{color_label} · {active_index + 1}/{count}'
        note_header_full = f'{color_label} · Note {active_index + 1} of {count} · Desktop only'
        edit_header = f'Editing {color_label} · {active_index + 1}/{count}'
        note_meta = f'{font_label} · {_plural_notes(count)} saved locally'
    else:
        note_header = f'Empty · {color_label}'
        note_header_full = f'No notes · {color_label} · Desktop only'
        edit_header = f'New {color_label} note'
        note_meta = f'{font_label} · Add a note to begin'

    notes_rows = [
        {
            'title': _snippet(n['text']),
            'detail': _COLOR_BY_ID[_norm_color(n.get('color'), default_color)]['label'],
            'icon': 'bookmark',
        }
        for n in notes[:6]
    ]
    notes_rows_compact = [
        {
            'title': _snippet(n['text'], 28),
            'detail': '',
            'icon': 'bookmark',
        }
        for n in notes[:6]
    ]

    err = str(state.get('action_error') or '').strip()
    return {
        'has_notes': has_notes,
        'notes_count': count,
        'active_index': active_index,
        'color_id': color_id,
        'color_label': color_label,
        'is_indigo': color_id == 'indigo',
        'is_amber': color_id == 'amber',
        'is_mint': color_id == 'mint',
        'is_rose': color_id == 'rose',
        'is_slate': color_id == 'slate',
        'font_size': font_size,
        'is_compact_font': not is_large,
        'is_large_font': is_large,
        'note_header': note_header,
        'note_header_full': note_header_full,
        'note_body': note_body,
        'note_meta': note_meta,
        'edit_header': edit_header,
        'all_heading': f'{_plural_notes(count).upper()} · DESKTOP ONLY',
        'notes_count_label': _plural_notes(count),
        'action_error': err,
        'has_error': bool(err),
        'no_error': not err,
        'notes_rows': notes_rows,
        'notes_rows_compact': notes_rows_compact,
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
    if not action.startswith('sticky.'):
        return None

    notes, active_index, font_size, store_path = _load_bundle_state(broker, settings, state)
    default_color = _norm_color(settings.get('default_color'), 'amber')

    if action == 'sticky.prev_note':
        if not notes:
            return {'ok': False, 'error': 'No sticky notes yet.'}
        new_idx = (active_index - 1) % len(notes)
        state['action_error'] = ''
        _persist(state, store_path, notes, new_idx, font_size)
        return {'ok': True, 'active_index': new_idx, 'count': len(notes)}

    if action == 'sticky.next_note':
        if not notes:
            return {'ok': False, 'error': 'No sticky notes yet.'}
        new_idx = (active_index + 1) % len(notes)
        state['action_error'] = ''
        _persist(state, store_path, notes, new_idx, font_size)
        return {'ok': True, 'active_index': new_idx, 'count': len(notes)}

    if action == 'sticky.cycle_color':
        if notes:
            cur_color = _norm_color(notes[active_index].get('color'), default_color)
            nxt_color = _COLOR_IDS[(_COLOR_IDS.index(cur_color) + 1) % len(_COLOR_IDS)]
            notes[active_index]['color'] = nxt_color
            notes[active_index]['updated_at'] = _now_iso()
        else:
            cur_color = default_color
            nxt_color = _COLOR_IDS[(_COLOR_IDS.index(cur_color) + 1) % len(_COLOR_IDS)]
        state['action_error'] = ''
        _persist(state, store_path, notes, active_index, font_size)
        meta = _COLOR_BY_ID[nxt_color]
        return {'ok': True, 'color': meta['id'], 'label': meta['label'], 'tone': meta['tone']}

    if action == 'sticky.set_color':
        req = str(args.get('color') or '').strip().lower()
        if req not in _COLOR_BY_ID:
            return {'ok': False, 'error': f'Unknown color {req!r}.'}
        if notes:
            notes[active_index]['color'] = req
            notes[active_index]['updated_at'] = _now_iso()
        state['action_error'] = ''
        _persist(state, store_path, notes, active_index, font_size)
        meta = _COLOR_BY_ID[req]
        return {'ok': True, 'color': meta['id'], 'label': meta['label'], 'tone': meta['tone']}

    if action == 'sticky.toggle_font_size':
        new_font = 'compact' if font_size == 'large' else 'large'
        state['action_error'] = ''
        _persist(state, store_path, notes, active_index, new_font)
        return {'ok': True, 'font_size': new_font, 'large_font': new_font == 'large'}

    if action == 'sticky.save_text':
        raw = args.get('text') if 'text' in args else dropped_text
        text = str(raw or '').strip()[:_MAX_TEXT_LEN]
        if not text:
            err = 'Enter note text to save.'
            state['action_error'] = err
            return {'ok': False, 'error': err}
        if notes:
            notes[active_index]['text'] = text
            notes[active_index]['updated_at'] = _now_iso()
            target_idx = active_index
        else:
            notes.append({
                'id': f'note-{uuid.uuid4().hex[:8]}',
                'text': text,
                'color': default_color,
                'updated_at': _now_iso(),
            })
            target_idx = 0
        state['action_error'] = ''
        _persist(state, store_path, notes, target_idx, font_size)
        return {'ok': True, 'note': dict(notes[target_idx]), 'active_index': target_idx, 'count': len(notes)}

    if action == 'sticky.add_note':
        if 'text' in args or dropped_text is not None:
            raw = args.get('text') if 'text' in args else dropped_text
            text = str(raw or '').strip()[:_MAX_TEXT_LEN]
            if not text:
                err = 'Enter note text first.'
                state['action_error'] = err
                return {'ok': False, 'error': err}
        else:
            text = 'New note — open Edit to write.'
        if len(notes) >= _MAX_NOTES:
            err = f'Limit of {_MAX_NOTES} notes reached. Delete one first.'
            state['action_error'] = err
            return {'ok': False, 'error': err}
        req_color = str(args.get('color') or '').strip().lower()
        if req_color in _COLOR_BY_ID:
            new_color = req_color
        elif notes:
            prev_color = _norm_color(notes[active_index].get('color'), default_color)
            new_color = _COLOR_IDS[(_COLOR_IDS.index(prev_color) + 1) % len(_COLOR_IDS)]
        else:
            new_color = default_color
        entry = {
            'id': f'note-{uuid.uuid4().hex[:8]}',
            'text': text,
            'color': new_color,
            'updated_at': _now_iso(),
        }
        notes.insert(0, entry)
        state['action_error'] = ''
        _persist(state, store_path, notes, 0, font_size)
        return {'ok': True, 'note': dict(entry), 'active_index': 0, 'count': len(notes)}

    if action == 'sticky.delete_note':
        if not notes:
            return {'ok': False, 'error': 'No sticky notes to delete.'}
        removed = notes.pop(active_index)
        new_idx = min(active_index, max(0, len(notes) - 1))
        state['action_error'] = ''
        _persist(state, store_path, notes, new_idx, font_size)
        return {'ok': True, 'deleted_id': removed['id'], 'active_index': new_idx, 'count': len(notes)}

    return None
