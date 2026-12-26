# SPDX-License-Identifier: GPL-2.0-or-later
"""Bundled plugin for LumenStep's Desktop-only Photo Frame slideshow widget.

Scans ~/Pictures locally (read-only, skipping hidden and credential paths) with
a curated offline fallback deck, coalesced polled rotation owned by WidgetBroker,
manual Prev/Next navigation, cadence cycling, and crossfade transition state.
"""
from __future__ import annotations

from datetime import datetime
import math
from pathlib import Path
import stat
import time
from typing import Any

try:
    from lumen_mcp import is_protected_credential_path as _is_protected_credential_path
except Exception:  # pragma: no cover - fallback when imported outside desktop/
    _is_protected_credential_path = None


SOURCE_TYPES: tuple[str, ...] = ('photos.slideshow',)
ACTION_PREFIXES: tuple[str, ...] = ('photoframe.',)
PRIVATE_SOURCE: bool = True

POLLED_SECONDS_MIN = 15
INTERVAL_CHOICES: tuple[int, ...] = (30, 60, 300)
_COALESCE_BY_INTERVAL: dict[int, int] = {
    30: 15,
    60: 30,
    300: 60,
}
_INTERVAL_LABELS: dict[int, str] = {
    30: '30s',
    60: '1m',
    300: '5m',
}
_SUPPORTED_EXTS = frozenset({'.png', '.jpg', '.jpeg', '.webp'})
_MAX_SCAN_FILES = 120
_MAX_SCAN_DEPTH = 2
_FALLBACK_PROTECTED_NAMES = frozenset({
    '.ssh', '.gnupg', '.aws', '.azure', '.kube', '.pki', '.netrc', '.npmrc', '.pypirc',
})

REFRESH_POLICY: dict[str, Any] = {
    'mode': 'polled',
    'interval_seconds': 60,
    'coalesce_seconds': 30,
}

READS: dict[str, str] = {
    'photos.slideshow': (
        'Scans image files (.png, .jpg, .jpeg, .webp) in ~/Pictures locally '
        '(read-only), skipping hidden and credential paths. Falls back to a '
        'curated offline slide deck when empty or in preview.'
    ),
}
WAKES: dict[str, str] = {
    'photos.slideshow': (
        'Coalesced polled timer (30s, 1m, or 5m) owned by WidgetBroker while '
        'auto-rotate is enabled; switches to event-only when paused.'
    ),
}

CURATED_SLIDES: tuple[dict[str, Any], ...] = (
    {
        'path': '',
        'fallbackIcon': 'photo',
        'title': 'Morning Fog over Marin',
        'caption': 'Coastal ridge light at sunrise',
        'date': 'Oct 12, 2026',
        'location': 'Marin Headlands',
        'source': 'curated',
    },
    {
        'path': '',
        'fallbackIcon': 'photo',
        'title': 'Cedar Cabin Dusk',
        'caption': 'Warm lantern glow after rain',
        'date': 'Nov 03, 2026',
        'location': 'Cascade Foothills',
        'source': 'curated',
    },
    {
        'path': '',
        'fallbackIcon': 'photo',
        'title': 'Harbor Reflection',
        'caption': 'Low tide mirror along the pier',
        'date': 'Nov 19, 2026',
        'location': 'Puget Sound',
        'source': 'curated',
    },
    {
        'path': '',
        'fallbackIcon': 'photo',
        'title': 'Alpine Meadow Trail',
        'caption': 'Late autumn gold above timberline',
        'date': 'Dec 04, 2026',
        'location': 'North Cascades',
        'source': 'curated',
    },
)


def _normalize_interval(raw: Any) -> int:
    try:
        value = int(raw)
    except (TypeError, ValueError):
        return 60
    if value in INTERVAL_CHOICES:
        return value
    best = min(INTERVAL_CHOICES, key=lambda choice: abs(choice - max(POLLED_SECONDS_MIN, value)))
    return max(POLLED_SECONDS_MIN, best)


def _interval_seconds(settings: dict[str, Any], state: dict[str, Any]) -> int:
    if 'interval_seconds' in state:
        return _normalize_interval(state.get('interval_seconds'))
    return _normalize_interval(settings.get('interval_seconds', 60))


def _interval_label(seconds: int) -> str:
    return _INTERVAL_LABELS.get(seconds, f'{seconds}s')


def _autoplay_enabled(settings: dict[str, Any], state: dict[str, Any]) -> bool:
    if 'autoplay' in state:
        raw = state['autoplay']
        return bool(raw) if not isinstance(raw, str) else raw.strip().lower() in ('1', 'true', 'yes', 'on')
    return str(settings.get('autoplay') or 'on').strip().lower() != 'off'


def _crossfade_enabled(settings: dict[str, Any], state: dict[str, Any]) -> bool:
    if 'crossfade' in state:
        raw = state['crossfade']
        return bool(raw) if not isinstance(raw, str) else raw.strip().lower() in ('1', 'true', 'yes', 'on')
    return str(settings.get('crossfade') or 'on').strip().lower() != 'off'


def _transition_meta(crossfade_on: bool, prev_title: str = '') -> tuple[str, str, str]:
    if crossfade_on:
        label = (
            f'Soft dissolve from {prev_title}'
            if prev_title
            else 'Soft dissolve on slide change'
        )
        return ('crossfade', 'Crossfade', label)
    return ('cut', 'Instant cut', 'Instant cut on slide change')


def _finite_timestamp(raw: Any) -> float | None:
    if isinstance(raw, bool) or not isinstance(raw, (int, float)):
        return None
    val = float(raw)
    return val if math.isfinite(val) else None


def _is_preview_state(broker: Any, state: dict[str, Any]) -> bool:
    if bool(state.get('_preview')):
        return True
    if bool(getattr(broker, 'is_preview', False)):
        return True
    preview_map = getattr(broker, '_catalog_preview_state', None)
    if isinstance(preview_map, dict) and any(v is state for v in preview_map.values()):
        return True
    return False


def _should_skip_scan(broker: Any, state: dict[str, Any]) -> bool:
    if state.get('_photos_dir'):
        return False
    return broker is None or _is_preview_state(broker, state)


def _is_protected(path: Path, home: Path | None = None) -> bool:
    if _is_protected_credential_path is not None:
        try:
            if _is_protected_credential_path(path):
                return True
            if home is not None and _is_protected_credential_path(path, home):
                return True
        except Exception:
            return True
    parts = set(path.parts)
    if parts & _FALLBACK_PROTECTED_NAMES:
        return True
    if '.local' in parts and 'keyrings' in parts:
        return True
    return False


def _has_hidden_segment(rel_path: Path) -> bool:
    return any(part.startswith('.') for part in rel_path.parts)


def _humanize_stem(stem: str) -> str:
    cleaned = ' '.join(stem.replace('_', ' ').replace('-', ' ').split())
    if not cleaned:
        return 'Untitled Photo'
    return cleaned[:48].title() if cleaned.islower() else cleaned[:48]


def _scan_photos_dir(root_dir: Path, home: Path | None = None) -> list[dict[str, Any]]:
    try:
        resolved_root = root_dir.resolve()
    except (OSError, RuntimeError, ValueError):
        return []
    if not resolved_root.is_dir() or _is_protected(root_dir, home) or _is_protected(resolved_root, home):
        return []

    discovered: list[tuple[str, dict[str, Any]]] = []
    stack: list[tuple[Path, int]] = [(resolved_root, 0)]
    while stack and len(discovered) < _MAX_SCAN_FILES:
        current, depth = stack.pop()
        try:
            entries = sorted(current.iterdir(), key=lambda p: p.name.lower())
        except OSError:
            continue
        for entry in entries:
            if len(discovered) >= _MAX_SCAN_FILES:
                break
            if entry.name.startswith('.'):
                continue
            try:
                rel = entry.relative_to(resolved_root)
            except ValueError:
                continue
            if _has_hidden_segment(rel) or _is_protected(entry, home):
                continue
            try:
                resolved_entry = entry.resolve()
                resolved_entry.relative_to(resolved_root)
            except (OSError, RuntimeError, ValueError):
                continue
            if _is_protected(resolved_entry, home):
                continue
            try:
                st = resolved_entry.stat()
            except OSError:
                continue
            if stat.S_ISDIR(st.st_mode):
                if not entry.is_symlink() and depth < _MAX_SCAN_DEPTH:
                    stack.append((resolved_entry, depth + 1))
                continue
            if not stat.S_ISREG(st.st_mode) or resolved_entry.suffix.lower() not in _SUPPORTED_EXTS:
                continue
            date_str = datetime.fromtimestamp(st.st_mtime).strftime('%b %d, %Y')
            folder = rel.parent.name if rel.parent != Path('.') else 'Pictures'
            discovered.append((
                str(rel).lower(),
                {
                    'path': str(resolved_entry),
                    'fallbackIcon': 'photo',
                    'title': _humanize_stem(entry.stem),
                    'caption': f'Local photo · {folder}',
                    'date': date_str,
                    'location': folder,
                    'source': 'local',
                },
            ))

    discovered.sort(key=lambda pair: pair[0])
    return [item for _, item in discovered]


def _load_slides(broker: Any, state: dict[str, Any]) -> tuple[list[dict[str, Any]], str]:
    explicit = state.get('_photos_dir')
    home = getattr(broker, 'home_dir', None) if broker is not None else None
    home_path = Path(home) if home is not None else None

    if explicit:
        local = _scan_photos_dir(Path(explicit), home_path)
        if local:
            return (local, 'local')
        return ([dict(s) for s in CURATED_SLIDES], 'curated')

    if _should_skip_scan(broker, state) or home_path is None:
        return ([dict(s) for s in CURATED_SLIDES], 'curated')

    local = _scan_photos_dir(home_path / 'Pictures', home_path)
    if local:
        return (local, 'local')
    return ([dict(s) for s in CURATED_SLIDES], 'curated')


def _safe_index(raw: Any, count: int) -> int:
    if count <= 0:
        return 0
    try:
        return int(raw or 0) % count
    except (TypeError, ValueError):
        return 0


def refresh_policy(settings: dict[str, Any], state: dict[str, Any]) -> dict[str, Any]:
    if not _autoplay_enabled(settings, state):
        return {
            'mode': 'event',
            'effective_mode': 'event',
        }
    iv = _interval_seconds(settings, state)
    coalesce = _COALESCE_BY_INTERVAL.get(iv, min(30, max(5, iv // 2)))
    return {
        'mode': 'polled',
        'interval_seconds': iv,
        'coalesce_seconds': coalesce,
        'effective_mode': 'polled',
    }


def _short_date(raw: str) -> str:
    text = raw.strip()
    if ',' in text:
        return text.split(',', 1)[0].strip()
    return text


def _album_rows(slides: list[dict[str, Any]], active_idx: int) -> list[dict[str, str]]:
    ordered = [slides[(active_idx + offset) % len(slides)] for offset in range(min(4, len(slides)))]
    rows: list[dict[str, str]] = []
    for pos, slide in enumerate(ordered):
        detail = 'Showing' if pos == 0 else _short_date(str(slide.get('date') or slide.get('location') or ''))
        rows.append({
            'title': str(slide.get('title') or 'Untitled Photo'),
            'detail': detail,
            'icon': 'photo',
        })
    return rows


def resolve(broker: Any, settings: dict[str, Any], state: dict[str, Any]) -> dict[str, Any]:
    eff_settings = settings if isinstance(settings, dict) else {}
    eff_state = state if isinstance(state, dict) else {}
    now = time.time()
    is_preview = _is_preview_state(broker, eff_state)
    can_mutate = not is_preview and (broker is not None or bool(eff_state.get('_photos_dir')))

    slides, deck_source = _load_slides(broker, eff_state)
    count = len(slides)
    idx = _safe_index(eff_state.get('slide_index'), count)

    autoplay_on = _autoplay_enabled(eff_settings, eff_state)
    crossfade_on = _crossfade_enabled(eff_settings, eff_state)
    iv = _interval_seconds(eff_settings, eff_state)
    iv_label = _interval_label(iv)

    last_ts = _finite_timestamp(eff_state.get('last_advance_ts'))
    if last_ts is None:
        last_ts = now
        if can_mutate:
            eff_state['last_advance_ts'] = now

    if autoplay_on and count > 1 and now - last_ts >= iv:
        prev_title = str(slides[idx].get('title') or '')
        idx = (idx + 1) % count
        if can_mutate:
            eff_state['slide_index'] = idx
            eff_state['last_advance_ts'] = now
            eff_state['prev_slide_title'] = prev_title
            eff_state['transition_seq'] = int(eff_state.get('transition_seq') or 0) + 1

    slide = slides[idx]
    prev_title = str(eff_state.get('prev_slide_title') or '') if can_mutate or eff_state.get('prev_slide_title') else ''
    trans_state, trans_short, trans_label = _transition_meta(crossfade_on, prev_title if crossfade_on else '')
    caption = str(slide.get('caption') or '').strip()
    location = str(slide.get('location') or '').strip()
    date_str = str(slide.get('date') or '').strip()
    caption_line = f'{caption} · {location}' if caption and location and location not in caption else (caption or location)
    meta_parts = [f'{idx + 1} of {count}']
    if date_str:
        meta_parts.append(date_str)
    meta_parts.append(f'Auto {iv_label}' if autoplay_on else 'Paused')
    meta_parts.append(trans_short)

    is_local = deck_source == 'local'
    heading = (
        f'~/PICTURES · {count} {"PHOTO" if count == 1 else "PHOTOS"}'
        if is_local
        else f'CURATED DECK · {count} {"SLIDE" if count == 1 else "SLIDES"}'
    )
    autoplay_detail = (
        f'Advances every {iv_label} while Desktop is visible'
        if autoplay_on
        else 'Paused · manual Prev/Next only'
    )

    return {
        'photo_path': str(slide.get('path') or ''),
        'fallback_icon': 'photo',
        'slide_index': idx,
        'slide_count': count,
        'slide_counter': f'{idx + 1} / {count}',
        'slide_title': str(slide.get('title') or 'Untitled Photo'),
        'slide_caption': caption,
        'slide_date': date_str,
        'slide_location': location,
        'slide_caption_line': caption_line,
        'slide_meta_line': ' · '.join(meta_parts),
        'autoplay_on': autoplay_on,
        'autoplay_paused': not autoplay_on,
        'autoplay_detail': autoplay_detail,
        'crossfade_on': crossfade_on,
        'transition_state': trans_state,
        'transition_short': trans_short,
        'transition_label': trans_label,
        'transition_seq': int(eff_state.get('transition_seq') or 0),
        'prev_slide_title': prev_title,
        'interval_seconds': iv,
        'interval_label': iv_label,
        'interval_button_label': f'Every {iv_label}',
        'deck_source': deck_source,
        'is_local_deck': is_local,
        'is_curated_deck': not is_local,
        'album_heading': heading,
        'album_rows': _album_rows(slides, idx),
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
    eff_settings = settings if isinstance(settings, dict) else {}
    now = time.time()

    if action in ('photoframe.next', 'photoframe.prev'):
        slides, deck_source = _load_slides(broker, state)
        count = len(slides)
        cur_idx = _safe_index(state.get('slide_index'), count)
        delta = 1 if action == 'photoframe.next' else -1
        new_idx = (cur_idx + delta) % count
        prev_title = str(slides[cur_idx].get('title') or '')
        crossfade_on = _crossfade_enabled(eff_settings, state)
        trans_state, _, trans_label = _transition_meta(crossfade_on, prev_title if crossfade_on else '')
        state['slide_index'] = new_idx
        state['last_advance_ts'] = now
        state['prev_slide_title'] = prev_title
        state['transition_seq'] = int(state.get('transition_seq') or 0) + 1
        return {
            'ok': True,
            'slide_index': new_idx,
            'slide_count': count,
            'deck_source': deck_source,
            'transition_state': trans_state,
            'transition_label': trans_label,
            'transition_seq': state['transition_seq'],
        }

    if action == 'photoframe.toggle_autoplay':
        new_val = not _autoplay_enabled(eff_settings, state)
        state['autoplay'] = new_val
        if new_val:
            state['last_advance_ts'] = now
        return {
            'ok': True,
            'autoplay_on': new_val,
            'refresh_mode': 'polled' if new_val else 'event',
        }

    if action == 'photoframe.cycle_interval':
        cur_iv = _interval_seconds(eff_settings, state)
        try:
            pos = INTERVAL_CHOICES.index(cur_iv)
        except ValueError:
            pos = 1
        new_iv = INTERVAL_CHOICES[(pos + 1) % len(INTERVAL_CHOICES)]
        state['interval_seconds'] = new_iv
        state['last_advance_ts'] = now
        return {
            'ok': True,
            'interval_seconds': new_iv,
            'interval_label': _interval_label(new_iv),
        }

    if action == 'photoframe.toggle_crossfade':
        new_val = not _crossfade_enabled(eff_settings, state)
        state['crossfade'] = new_val
        prev_title = str(state.get('prev_slide_title') or '')
        trans_state, _, trans_label = _transition_meta(new_val, prev_title if new_val else '')
        return {
            'ok': True,
            'crossfade_on': new_val,
            'transition_state': trans_state,
            'transition_label': trans_label,
        }

    return None
