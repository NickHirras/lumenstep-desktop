# SPDX-License-Identifier: GPL-2.0-or-later
"""App Shortcuts launcher plugin for LumenStep Desktop Widgets."""
from __future__ import annotations

from datetime import datetime
import json
import os
from pathlib import Path
import re
import tempfile
from typing import Any

import clock_format


SOURCE_TYPES: tuple[str, ...] = ('launcher.shortcuts',)
ACTION_PREFIXES: tuple[str, ...] = ('shortcuts.',)
PRIVATE_SOURCE: bool = False

REFRESH_POLICY: dict[str, Any] = {
    'mode': 'event',
}

READS: dict[str, str] = {
    'launcher.shortcuts': 'Reads local launcher shortcut tiles configured in this widget with zero network access.',
}
WAKES: dict[str, str] = {
    'launcher.shortcuts': 'Event-driven only; zero idle wakeups.',
}

MAX_TILES = 12
VISIBLE_SLOTS = 8
MAX_LABEL_LEN = 20
MAX_TARGET_LEN = 80

SUPPORTED_ICONS: tuple[str, ...] = (
    'folder',
    'mail',
    'calendar',
    'music',
    'photo',
    'bookmark',
    'sparkle',
    'bolt',
)
VALID_KINDS: tuple[str, ...] = ('app', 'script', 'action')

FORBIDDEN_TARGET_PREFIXES: tuple[str, ...] = (
    'shell:',
    'exec:',
    'sh:',
    'bash:',
    'cmd:',
    'mail.send',
    'files.delete_permanent',
    'javascript:',
)

DEFAULT_TILES: tuple[dict[str, str], ...] = (
    {'id': 'files', 'label': 'Files', 'icon': 'folder', 'target': 'lumen-files', 'kind': 'app'},
    {'id': 'mail', 'label': 'Mail', 'icon': 'mail', 'target': 'lumen-mail', 'kind': 'app'},
    {'id': 'calendar', 'label': 'Calendar', 'icon': 'calendar', 'target': 'lumen-calendar', 'kind': 'app'},
    {'id': 'listen', 'label': 'Listen', 'icon': 'music', 'target': 'Listen', 'kind': 'app'},
    {'id': 'photos', 'label': 'Photos', 'icon': 'photo', 'target': 'lumen-photos', 'kind': 'app'},
    {'id': 'notes', 'label': 'Notes', 'icon': 'bookmark', 'target': 'lumen-editor', 'kind': 'app'},
    {'id': 'lumen', 'label': 'Lumen', 'icon': 'sparkle', 'target': 'lumen-assistant', 'kind': 'action'},
    {'id': 'terminal', 'label': 'Terminal', 'icon': 'bolt', 'target': 'lumen-terminal', 'kind': 'script'},
)

_SLUG_RE = re.compile(r'[^a-z0-9]+')
_CONTROL_CHAR_RE = re.compile(r'[\x00-\x1f\x7f]')
_PERSIST_REL = Path('.local') / 'state' / 'lumenstep' / 'widgets' / 'app-shortcuts.json'

_ICON_HINTS: tuple[tuple[tuple[str, ...], str], ...] = (
    (('mail', 'inbox', 'email', 'message'), 'mail'),
    (('cal', 'agenda', 'event', 'schedule', 'meet'), 'calendar'),
    (('music', 'listen', 'audio', 'song', 'radio', 'podcast'), 'music'),
    (('photo', 'pic', 'image', 'camera', 'gallery'), 'photo'),
    (('file', 'folder', 'doc', 'download', 'drive', 'archive'), 'folder'),
    (('note', 'book', 'read', 'journal', 'memo', 'wiki', 'mark'), 'bookmark'),
    (('term', 'build', 'run', 'script', 'sync', 'bolt', 'fast', 'dev'), 'bolt'),
)


def _time_mode(raw: Any) -> str | None:
    val = str(raw or 'auto').strip().lower()
    return val if val in ('12h', '24h') else None


def _default_icon(settings: dict[str, Any]) -> str:
    raw = str(settings.get('default_icon') or 'sparkle').strip().lower()
    return raw if raw in SUPPORTED_ICONS else 'sparkle'


def _show_last_launched(settings: dict[str, Any]) -> bool:
    return str(settings.get('show_last_launched') or 'on').strip().lower() != 'off'


def _slugify(text: str, fallback: str = 'shortcut') -> str:
    slug = _SLUG_RE.sub('-', str(text or '').strip().lower()).strip('-')
    return slug[:24] or fallback


def _unique_id(base: str, existing: set[str]) -> str:
    if base not in existing:
        return base
    n = 2
    while f'{base}-{n}' in existing:
        n += 1
    return f'{base}-{n}'


def _normalize_icon(raw: Any, fallback: str = 'sparkle') -> str:
    cand = str(raw or '').strip().lower()
    if cand in SUPPORTED_ICONS:
        return cand
    return fallback if fallback in SUPPORTED_ICONS else 'sparkle'


def _infer_icon(label: str, target: str, fallback: str = 'sparkle') -> str:
    hay = f'{label} {target}'.lower()
    for words, icon in _ICON_HINTS:
        if any(w in hay for w in words):
            return icon
    return _normalize_icon(fallback, 'sparkle')


def _normalize_kind(raw: Any, target: str = '') -> str:
    cand = str(raw or '').strip().lower()
    if cand in VALID_KINDS:
        return cand
    tlow = target.lower()
    if tlow.endswith('.sh') or 'script' in tlow:
        return 'script'
    if ':' in tlow or 'assistant' in tlow:
        return 'action'
    return 'app'


def _validate_target(raw: Any) -> tuple[str | None, str]:
    target = str(raw or '').strip()
    if not target:
        return (None, 'Shortcut target cannot be empty.')
    if len(target) > MAX_TARGET_LEN:
        target = target[:MAX_TARGET_LEN]
    if _CONTROL_CHAR_RE.search(target):
        return (None, 'Shortcut target contains invalid control characters.')
    tlow = target.lower()
    if any(tlow.startswith(prefix) for prefix in FORBIDDEN_TARGET_PREFIXES):
        return (None, f'Target prefix is not allowed in widgets: {target}')
    return (target, '')


def _clean_tile(raw: Any, seen_ids: set[str], fallback_icon: str = 'sparkle') -> dict[str, str] | None:
    if not isinstance(raw, dict):
        return None
    label = str(raw.get('label') or '').strip()
    if not label:
        return None
    label = _CONTROL_CHAR_RE.sub('', label)[:MAX_LABEL_LEN].strip()
    if not label:
        return None
    target, err = _validate_target(raw.get('target') or f'lumen-{_slugify(label)}')
    if err or target is None:
        return None
    raw_id = _slugify(str(raw.get('id') or label))
    tid = _unique_id(raw_id, seen_ids)
    seen_ids.add(tid)
    icon = _normalize_icon(raw.get('icon'), fallback_icon)
    kind = _normalize_kind(raw.get('kind'), target)
    return {
        'id': tid,
        'label': label,
        'icon': icon,
        'target': target,
        'kind': kind,
    }


def _clean_tiles_list(raw: Any) -> list[dict[str, str]] | None:
    if not isinstance(raw, list):
        return None
    seen: set[str] = set()
    out: list[dict[str, str]] = []
    for item in raw[:MAX_TILES]:
        cleaned = _clean_tile(item, seen)
        if cleaned is not None:
            out.append(cleaned)
    return out


def _slots_metadata(tiles: list[dict[str, str]]) -> list[dict[str, Any]]:
    return [
        {
            'id': t['id'],
            'label': t['label'],
            'icon': t['icon'],
            'target': t['target'],
            'kind': t['kind'],
            'slot_index': idx,
        }
        for idx, t in enumerate(tiles)
    ]


def _is_preview_or_draft(broker: Any, state: dict[str, Any]) -> bool:
    if broker is None:
        return True
    if bool(getattr(broker, 'preview', False)):
        return True
    preview_states = getattr(broker, '_catalog_preview_state', None)
    if isinstance(preview_states, dict) and any(s is state for s in preview_states.values()):
        return True
    placed = getattr(broker, '_placed', None)
    if isinstance(placed, dict):
        return not any(getattr(w, 'state', None) is state for w in placed.values())
    return False


def _state_file_path(broker: Any, state: dict[str, Any]) -> Path | None:
    """Return isolated local JSON path for placed widgets; never touch real $HOME in tests/preview."""
    if _is_preview_or_draft(broker, state):
        return None
    home_raw = getattr(broker, 'home_dir', None)
    if not home_raw:
        return None
    try:
        home = Path(home_raw).expanduser().resolve()
        real_home = Path.home().resolve()
    except (OSError, RuntimeError, ValueError):
        return None
    if not bool(getattr(broker, 'personal', False)) and home == real_home:
        return None
    return home / _PERSIST_REL


def _read_persisted_payload(broker: Any, state: dict[str, Any]) -> dict[str, Any] | None:
    path = _state_file_path(broker, state)
    if path is None or not path.is_file():
        return None
    try:
        raw = json.loads(path.read_text(encoding='utf-8'))
    except (OSError, ValueError):
        return None
    return raw if isinstance(raw, dict) else None


def _write_persisted_payload(
    broker: Any,
    state: dict[str, Any],
    tiles: list[dict[str, str]],
    selected_id: str,
    last_launched: dict[str, Any] | None,
) -> None:
    path = _state_file_path(broker, state)
    if path is None:
        return
    payload = {
        'version': 1,
        'tiles': tiles,
        'tile_order': [t['id'] for t in tiles],
        'selected_id': selected_id,
        'last_launched': last_launched,
    }
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
        fd, tmp_name = tempfile.mkstemp(prefix='.app-shortcuts-', suffix='.tmp', dir=str(path.parent))
        try:
            with os.fdopen(fd, 'w', encoding='utf-8') as fh:
                json.dump(payload, fh, indent=2, sort_keys=False)
                fh.write('\n')
            os.replace(tmp_name, path)
        except Exception:
            try:
                os.unlink(tmp_name)
            except OSError:
                pass
            raise
    except OSError:
        return


def _load_snapshot(broker: Any, state: dict[str, Any]) -> tuple[list[dict[str, str]], str, dict[str, Any] | None]:
    persisted: dict[str, Any] | None = None
    if 'tiles' in state:
        cleaned = _clean_tiles_list(state.get('tiles'))
        tiles = cleaned if cleaned is not None else [dict(t) for t in DEFAULT_TILES]
    else:
        persisted = _read_persisted_payload(broker, state)
        cleaned = _clean_tiles_list(persisted.get('tiles')) if persisted is not None else None
        tiles = cleaned if cleaned is not None else [dict(t) for t in DEFAULT_TILES]

    raw_sel = state.get('selected_id')
    if raw_sel is None and persisted is not None:
        raw_sel = persisted.get('selected_id')
    selected_id = str(raw_sel or '').strip()
    if tiles and not any(t['id'] == selected_id for t in tiles):
        selected_id = tiles[0]['id']
    elif not tiles:
        selected_id = ''

    if 'last_launched' in state:
        raw_last = state.get('last_launched')
    elif persisted is not None:
        raw_last = persisted.get('last_launched')
    else:
        raw_last = None
    last_launched = dict(raw_last) if isinstance(raw_last, dict) and raw_last.get('label') else None
    return tiles, selected_id, last_launched


def _persist_state(
    broker: Any,
    state: dict[str, Any],
    tiles: list[dict[str, str]],
    selected_id: str,
    last_launched: dict[str, Any] | None,
) -> None:
    state['tiles'] = [dict(t) for t in tiles]
    state['tile_order'] = [t['id'] for t in tiles]
    state['selected_id'] = selected_id
    state['last_launched'] = dict(last_launched) if isinstance(last_launched, dict) else None
    _write_persisted_payload(broker, state, state['tiles'], selected_id, state['last_launched'])


def _find_index(tiles: list[dict[str, str]], args: dict[str, Any], fallback_id: str) -> int | None:
    if not tiles:
        return None
    if 'id' in args and args.get('id') is not None:
        want_id = str(args.get('id')).strip()
        for idx, tile in enumerate(tiles):
            if tile['id'] == want_id:
                return idx
        return None
    if 'index' in args and args.get('index') is not None:
        raw_idx = args.get('index')
        if isinstance(raw_idx, bool):
            return None
        try:
            idx = int(raw_idx)
        except (TypeError, ValueError):
            return None
        return idx if 0 <= idx < len(tiles) else None
    if fallback_id:
        for idx, tile in enumerate(tiles):
            if tile['id'] == fallback_id:
                return idx
    return 0


def _strict_int(raw: Any) -> int | None:
    if isinstance(raw, bool) or raw is None:
        return None
    try:
        return int(raw)
    except (TypeError, ValueError):
        return None


def _parse_add_spec(
    raw_text: str,
    args: dict[str, Any],
    settings: dict[str, Any],
    existing_ids: set[str],
) -> tuple[dict[str, str] | None, str]:
    fallback_icon = _default_icon(settings)
    if args.get('label'):
        label_raw = str(args.get('label') or '').strip()
        target_raw = str(args.get('target') or f'lumen-{_slugify(label_raw)}').strip()
        icon_raw = args.get('icon') or _infer_icon(label_raw, target_raw, fallback_icon)
        kind_raw = args.get('kind') or ''
    else:
        text = str(raw_text or '').strip()
        if not text:
            return (None, 'Enter a label or "Label | target".')
        parts = [p.strip() for p in text.split('|')]
        if len(parts) > 3:
            return (None, 'Use "Label | target" or "Label | target | icon".')
        label_raw = parts[0]
        target_raw = parts[1] if len(parts) >= 2 and parts[1] else f'lumen-{_slugify(label_raw)}'
        icon_raw = parts[2] if len(parts) == 3 and parts[2] else _infer_icon(label_raw, target_raw, fallback_icon)
        kind_raw = args.get('kind') or ''

    label = _CONTROL_CHAR_RE.sub('', label_raw)[:MAX_LABEL_LEN].strip()
    if not label:
        return (None, 'Shortcut label cannot be empty.')
    target, err = _validate_target(target_raw)
    if err or target is None:
        return (None, err)
    tid = _unique_id(_slugify(str(args.get('id') or label)), existing_ids)
    icon = _normalize_icon(icon_raw, fallback_icon)
    kind = _normalize_kind(kind_raw, target)
    return ({
        'id': tid,
        'label': label,
        'icon': icon,
        'target': target,
        'kind': kind,
    }, '')


def _format_last_launched(last_launched: dict[str, Any] | None, tiles_count: int, settings: dict[str, Any]) -> str:
    count_label = 'No shortcuts' if tiles_count == 0 else ('1 shortcut' if tiles_count == 1 else f'{tiles_count} shortcuts')
    if not _show_last_launched(settings) or not isinstance(last_launched, dict):
        return f'Ready · {count_label}'
    label = str(last_launched.get('label') or '').strip()
    if not label:
        return f'Ready · {count_label}'
    raw_at = str(last_launched.get('at') or '').strip()
    mode = _time_mode(settings.get('time_format'))
    shown_time = clock_format.format_value(raw_at, mode=mode) if raw_at else ''
    return f'Launched {label} · {shown_time}' if shown_time else f'Launched {label}'


def _build_order_summary(tiles: list[dict[str, str]]) -> str:
    if not tiles:
        return 'Order: empty'
    head = [t['label'] for t in tiles[:4]]
    suffix = f' +{len(tiles) - 4}' if len(tiles) > 4 else ''
    return 'Order: ' + ' › '.join(head) + suffix


def refresh_policy(settings: dict[str, Any], state: dict[str, Any]) -> dict[str, Any]:
    return {'mode': 'event'}


def resolve(broker: Any, settings: dict[str, Any], state: dict[str, Any]) -> dict[str, Any]:
    tiles, selected_id, last_launched = _load_snapshot(broker, state)
    slots = _slots_metadata(tiles)
    count = len(tiles)
    count_text = 'No shortcuts' if count == 0 else ('1 shortcut' if count == 1 else f'{count} shortcuts')

    selected_idx = next((idx for idx, t in enumerate(tiles) if t['id'] == selected_id), 0 if tiles else -1)
    selected_tile = tiles[selected_idx] if 0 <= selected_idx < count else None
    swap_target_idx = ((selected_idx + 1) % count) if count > 1 and selected_idx >= 0 else 0

    selected_slot_text = (
        f'Slot {selected_idx + 1}/{count} · {selected_tile["label"]}'
        if selected_tile is not None
        else 'No shortcut selected'
    )
    error_text = str(state.get('error_text') or '').strip()
    status_text = str(state.get('status_text') or '').strip() or 'Enter Label or Label | target'
    add_hint = error_text if error_text else (status_text if state.get('status_text') else 'Label | target')

    shortcut_rows = [
        {'title': t['label'], 'detail': f'#{idx + 1}', 'icon': t['icon']}
        for idx, t in enumerate(tiles)
    ]

    data: dict[str, Any] = {
        'tiles_count': count,
        'tiles_count_text': count_text,
        'tiles_empty': count == 0,
        'tile_order': [t['id'] for t in tiles],
        'slots': slots,
        'shortcut_rows': shortcut_rows,
        'selected_id': selected_id,
        'selected_index': max(0, selected_idx),
        'swap_target_index': swap_target_idx,
        'selected_label': selected_tile['label'] if selected_tile else '',
        'selected_icon': selected_tile['icon'] if selected_tile else 'sparkle',
        'selected_target': selected_tile['target'] if selected_tile else '',
        'selected_slot_text': selected_slot_text,
        'order_summary': _build_order_summary(tiles),
        'can_move_prev': count > 1 and selected_idx > 0,
        'can_move_next': count > 1 and 0 <= selected_idx < count - 1,
        'last_launched': last_launched,
        'last_launched_summary': _format_last_launched(last_launched, count, settings),
        'status_text': status_text,
        'error_text': error_text,
        'has_error': bool(error_text),
        'no_error': not error_text,
        'add_hint': add_hint,
    }

    for idx in range(VISIBLE_SLOTS):
        tile = tiles[idx] if idx < count else None
        present = tile is not None
        icon = tile['icon'] if tile is not None else 'sparkle'
        is_sel = bool(present and tile['id'] == selected_id)
        data[f'tile_{idx}_present'] = present
        data[f'tile_{idx}_id'] = tile['id'] if tile is not None else ''
        data[f'tile_{idx}_label'] = tile['label'] if tile is not None else ''
        data[f'tile_{idx}_short'] = str(idx + 1)
        data[f'tile_{idx}_icon'] = icon
        data[f'tile_{idx}_target'] = tile['target'] if tile is not None else ''
        data[f'tile_{idx}_kind'] = tile['kind'] if tile is not None else 'app'
        data[f'tile_{idx}_selected'] = is_sel
        data[f'tile_{idx}_not_selected'] = bool(present and not is_sel)
        for sym in SUPPORTED_ICONS:
            data[f'tile_{idx}_is_{sym}'] = bool(present and icon == sym)

    return data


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
    tiles, selected_id, last_launched = _load_snapshot(broker, state)
    preview_mode = _is_preview_or_draft(broker, state)

    if action == 'shortcuts.launch':
        idx = _find_index(tiles, args, selected_id)
        if idx is None:
            err = 'Shortcut not found.'
            state['error_text'] = err
            return {'ok': False, 'error': err}
        tile = tiles[idx]
        target, err = _validate_target(tile['target'])
        if err or target is None:
            state['error_text'] = err
            return {'ok': False, 'error': err}

        launched_live = False
        if not preview_mode:
            launcher = getattr(broker, '_launch_desktop_target', None)
            if callable(launcher):
                try:
                    launcher(target, [])
                    launched_live = True
                except OSError as exc:
                    state['error_text'] = f'Could not launch {tile["label"]}: {exc}'
                    return {'ok': False, 'error': state['error_text']}

        record = {
            'id': tile['id'],
            'label': tile['label'],
            'icon': tile['icon'],
            'target': target,
            'kind': tile['kind'],
            'at': datetime.now().astimezone().isoformat(timespec='seconds'),
            'launched_live': launched_live,
        }
        state['error_text'] = ''
        state['status_text'] = f'Launched {tile["label"]}'
        _persist_state(broker, state, tiles, tile['id'], record)
        return {
            'ok': True,
            'id': tile['id'],
            'label': tile['label'],
            'target': target,
            'last_launched': record,
            'launched_live': launched_live,
            'preview': preview_mode,
        }

    if action == 'shortcuts.select':
        if not tiles:
            return {'ok': False, 'error': 'No shortcuts available.'}
        if 'delta' in args and args.get('delta') is not None:
            delta = _strict_int(args.get('delta'))
            if delta is None:
                return {'ok': False, 'error': 'Invalid selection delta.'}
            cur_idx = next((i for i, t in enumerate(tiles) if t['id'] == selected_id), 0)
            idx = (cur_idx + delta) % len(tiles)
        else:
            found = _find_index(tiles, args, selected_id)
            if found is None:
                return {'ok': False, 'error': 'Shortcut not found.'}
            idx = found
        selected_id = tiles[idx]['id']
        state['error_text'] = ''
        _persist_state(broker, state, tiles, selected_id, last_launched)
        return {
            'ok': True,
            'selected_id': selected_id,
            'selected_index': idx,
            'tile_order': [t['id'] for t in tiles],
        }

    if action in ('shortcuts.move_prev', 'shortcuts.move_next'):
        if not tiles:
            return {'ok': False, 'error': 'No shortcuts to reorder.'}
        idx = _find_index(tiles, args, selected_id)
        if idx is None:
            return {'ok': False, 'error': 'Shortcut not found.'}
        step = -1 if action == 'shortcuts.move_prev' else 1
        dest = idx + step
        selected_id = tiles[idx]['id']
        if not (0 <= dest < len(tiles)):
            state['error_text'] = ''
            _persist_state(broker, state, tiles, selected_id, last_launched)
            return {
                'ok': True,
                'moved': False,
                'from_index': idx,
                'to_index': idx,
                'selected_id': selected_id,
                'tile_order': [t['id'] for t in tiles],
                'slots': _slots_metadata(tiles),
            }
        tiles[idx], tiles[dest] = tiles[dest], tiles[idx]
        state['error_text'] = ''
        state['status_text'] = f'Moved {tiles[dest]["label"]} to slot {dest + 1}'
        _persist_state(broker, state, tiles, selected_id, last_launched)
        return {
            'ok': True,
            'moved': True,
            'from_index': idx,
            'to_index': dest,
            'selected_id': selected_id,
            'tile_order': [t['id'] for t in tiles],
            'slots': _slots_metadata(tiles),
        }

    if action == 'shortcuts.swap':
        from_idx = _strict_int(args.get('from_index'))
        to_idx = _strict_int(args.get('to_index'))
        if from_idx is None or to_idx is None:
            err = 'Swap requires integer from_index and to_index.'
            state['error_text'] = err
            return {'ok': False, 'error': err}
        if not (0 <= from_idx < len(tiles) and 0 <= to_idx < len(tiles)):
            err = 'Swap indices out of range.'
            state['error_text'] = err
            return {'ok': False, 'error': err}
        moved = from_idx != to_idx
        if moved:
            tiles[from_idx], tiles[to_idx] = tiles[to_idx], tiles[from_idx]
        selected_id = tiles[to_idx]['id']
        state['error_text'] = ''
        if moved:
            state['status_text'] = f'Swapped slots {from_idx + 1} and {to_idx + 1}'
        _persist_state(broker, state, tiles, selected_id, last_launched)
        return {
            'ok': True,
            'moved': moved,
            'from_index': from_idx,
            'to_index': to_idx,
            'selected_id': selected_id,
            'tile_order': [t['id'] for t in tiles],
            'slots': _slots_metadata(tiles),
        }

    if action == 'shortcuts.add':
        if len(tiles) >= MAX_TILES:
            err = f'Maximum of {MAX_TILES} shortcuts reached.'
            state['error_text'] = err
            return {'ok': False, 'error': err}
        raw_text = str(args.get('text') or dropped_text or '').strip()
        existing_ids = {t['id'] for t in tiles}
        tile, err = _parse_add_spec(raw_text, args, settings, existing_ids)
        if tile is None:
            state['error_text'] = err
            return {'ok': False, 'error': err}
        tiles.append(tile)
        selected_id = tile['id']
        state['error_text'] = ''
        state['status_text'] = f'Added {tile["label"]} at slot {len(tiles)}'
        _persist_state(broker, state, tiles, selected_id, last_launched)
        slots = _slots_metadata(tiles)
        return {
            'ok': True,
            'tile': slots[-1],
            'tile_order': [t['id'] for t in tiles],
            'slots': slots,
        }

    if action == 'shortcuts.remove_selected':
        if not tiles:
            err = 'No shortcuts to remove.'
            state['error_text'] = err
            return {'ok': False, 'error': err}
        idx = _find_index(tiles, args, selected_id)
        if idx is None:
            err = 'Shortcut not found.'
            state['error_text'] = err
            return {'ok': False, 'error': err}
        removed = tiles.pop(idx)
        if tiles:
            selected_id = tiles[min(idx, len(tiles) - 1)]['id']
        else:
            selected_id = ''
        state['error_text'] = ''
        state['status_text'] = f'Removed {removed["label"]}'
        _persist_state(broker, state, tiles, selected_id, last_launched)
        return {
            'ok': True,
            'removed': removed,
            'selected_id': selected_id,
            'tile_order': [t['id'] for t in tiles],
            'slots': _slots_metadata(tiles),
        }

    if action == 'shortcuts.reset':
        tiles = [dict(t) for t in DEFAULT_TILES]
        selected_id = tiles[0]['id']
        last_launched = None
        state['error_text'] = ''
        state['status_text'] = 'Defaults restored'
        _persist_state(broker, state, tiles, selected_id, last_launched)
        return {
            'ok': True,
            'selected_id': selected_id,
            'tile_order': [t['id'] for t in tiles],
            'slots': _slots_metadata(tiles),
        }

    return None
