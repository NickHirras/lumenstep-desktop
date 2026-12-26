# SPDX-License-Identifier: GPL-2.0-or-later
"""Media Visualizer widget plugin for LumenStep Desktop Widgets.

Zero background threads, subprocesses, or network calls. Refresh timers are
owned exclusively by WidgetBroker via REFRESH_POLICY / refresh_policy().
"""
from __future__ import annotations

import math
import time
from typing import Any


SOURCE_TYPES: tuple[str, ...] = ('media.visualizer',)
ACTION_PREFIXES: tuple[str, ...] = ('mediaviz.',)
PRIVATE_SOURCE: bool = False

REFRESH_POLICY: dict[str, Any] = {
    'mode': 'adaptive',
    'base': 'event',
    'active': 'second',
}

READS: dict[str, str] = {
    'media.visualizer': 'Uses a local sample queue and optional cached playback metadata.',
}
WAKES: dict[str, str] = {
    'media.visualizer': 'Event-driven when paused or visualizer off; 1s only while visualizing playback.',
}

BAR_COUNTS: dict[str, int] = {
    'compact': 10,
    'balanced': 16,
    'dense': 24,
}

SPECTRUM_STYLES: tuple[str, ...] = ('wave', 'pulse', 'peak')

MOCK_TRACKS: tuple[dict[str, Any], ...] = (
    {
        'id': 'midnight-meridian',
        'title': 'Midnight Meridian',
        'artist': 'Kira Sato',
        'album': 'Night Signals',
        'duration_sec': 222,
        'bpm': 112,
        'seed': 1.1,
    },
    {
        'id': 'blue-hour-transit',
        'title': 'Blue Hour Transit',
        'artist': 'Tomasz Nowak',
        'album': 'Platform Nine',
        'duration_sec': 198,
        'bpm': 98,
        'seed': 2.3,
    },
    {
        'id': 'cedar-and-rain',
        'title': 'Cedar & Rain',
        'artist': 'Nadia Okafor',
        'album': 'Quiet Courtyard',
        'duration_sec': 245,
        'bpm': 86,
        'seed': 3.7,
    },
    {
        'id': 'glass-harbor',
        'title': 'Glass Harbor',
        'artist': 'Owen Mercer',
        'album': 'Low Tide',
        'duration_sec': 231,
        'bpm': 124,
        'seed': 5.1,
    },
    {
        'id': 'solar-drift',
        'title': 'Solar Drift',
        'artist': 'Mina Cho',
        'album': 'Open Horizon',
        'duration_sec': 178,
        'bpm': 118,
        'seed': 6.4,
    },
    {
        'id': 'paper-lanterns',
        'title': 'Paper Lanterns',
        'artist': 'Hector Ruiz',
        'album': 'Evening Walk',
        'duration_sec': 264,
        'bpm': 92,
        'seed': 7.9,
    },
)

_DEFAULT_POSITION_SEC = 84


def _is_preview(broker: Any, state: dict[str, Any]) -> bool:
    if broker is None or bool(state.get('_preview')):
        return True
    if bool(getattr(broker, 'is_preview', False)):
        return True
    preview_states = getattr(broker, '_catalog_preview_state', None)
    if isinstance(preview_states, dict) and any(v is state for v in preview_states.values()):
        return True
    return False


def _visualizer_enabled(settings: dict[str, Any], state: dict[str, Any]) -> bool:
    if 'visualizer_on' in state:
        return bool(state['visualizer_on'])
    return str(settings.get('visualizer_enabled') or 'on').strip().lower() != 'off'


def _is_playing(state: dict[str, Any]) -> bool:
    if 'playing' in state:
        return bool(state['playing'])
    return bool(state.get('_mpris_playing', False))


def _is_shuffled(state: dict[str, Any]) -> bool:
    return bool(state.get('shuffle_on', False))


def _bar_count(settings: dict[str, Any]) -> int:
    key = str(settings.get('bar_density') or 'balanced').strip().lower()
    return BAR_COUNTS.get(key, 16)


def _spectrum_style(settings: dict[str, Any]) -> str:
    style = str(settings.get('spectrum_style') or 'wave').strip().lower()
    return style if style in SPECTRUM_STYLES else 'wave'


def refresh_policy(settings: dict[str, Any], state: dict[str, Any]) -> dict[str, Any]:
    active = _is_playing(state) and _visualizer_enabled(settings, state)
    return {
        'mode': 'adaptive',
        'base': 'event',
        'active': 'second',
        'effective_mode': 'second' if active else 'event',
    }


def _format_duration(seconds: int | float) -> str:
    sec = max(0, int(round(seconds)))
    mins, rem = divmod(sec, 60)
    return f'{mins}:{rem:02d}'


def _track_index(state: dict[str, Any]) -> int:
    raw = state.get('track_index')
    if isinstance(raw, int) and not isinstance(raw, bool):
        return raw % len(MOCK_TRACKS)
    return 0


def _build_shuffle_order(anchor_idx: int) -> list[int]:
    """Deterministic permutation of remaining tracks after anchor_idx."""
    n = len(MOCK_TRACKS)
    others = [i for i in range(n) if i != anchor_idx]
    step = 2 + (anchor_idx % 2)
    ordered: list[int] = []
    pos = anchor_idx % max(1, len(others))
    pool = list(others)
    while pool:
        pos = (pos + step) % len(pool)
        ordered.append(pool.pop(pos))
    return [anchor_idx, *ordered]


def _queue_indices(state: dict[str, Any], current_idx: int) -> list[int]:
    n = len(MOCK_TRACKS)
    if not _is_shuffled(state):
        return [(current_idx + off) % n for off in range(1, n)]
    raw_order = state.get('shuffle_order')
    if isinstance(raw_order, list):
        valid: list[int] = []
        seen: set[int] = {current_idx}
        for item in raw_order:
            if isinstance(item, int) and not isinstance(item, bool):
                idx = item % n
                if idx not in seen:
                    seen.add(idx)
                    valid.append(idx)
        for idx in range(n):
            if idx not in seen:
                valid.append(idx)
        if valid:
            return valid
    return _build_shuffle_order(current_idx)[1:]


def _read_cached_mpris(broker: Any, state: dict[str, Any]) -> dict[str, Any] | None:
    """Read already-cached MPRIS metadata without D-Bus calls, threads, or disk I/O."""
    if _is_preview(broker, state) or state.get('source_mode') == 'local':
        return None
    candidates: list[Any] = []
    for attr in ('_mpris_cache', 'mpris_metadata', '_cached_mpris'):
        val = getattr(broker, attr, None)
        if isinstance(val, dict) and val:
            candidates.append(val)
    placed = getattr(broker, '_placed', None)
    if isinstance(placed, dict):
        for widget in placed.values():
            bundle = getattr(widget, 'bundle', None)
            src = bundle.get('source') if isinstance(bundle, dict) else None
            if isinstance(src, dict) and src.get('type') == 'media.mpris':
                data = getattr(widget, 'last_good_data', None)
                if isinstance(data, dict) and data:
                    candidates.append(data)
    for data in candidates:
        title = str(data.get('title') or '').strip()
        if not title:
            continue
        artist = str(data.get('artist') or '').strip() or 'Unknown Artist'
        album = str(data.get('album') or '').strip()
        art_path = str(data.get('art_path') or '').strip()
        raw_prog = data.get('progress')
        try:
            progress = int(max(0, min(100, round(float(raw_prog or 0)))))
        except (TypeError, ValueError):
            progress = 0
        playing = bool(data.get('playing', False))
        return {
            'title': title,
            'artist': artist,
            'album': album,
            'art_path': art_path,
            'playing': playing,
            'progress': progress,
        }
    return None


def _current_playback(state: dict[str, Any], now_ts: float) -> tuple[int, int, bool]:
    """Return (track_index, elapsed_sec, playing) with clock-driven advancement."""
    playing = _is_playing(state)
    base_idx = _track_index(state)
    raw_pos = state.get('position_sec')
    if isinstance(raw_pos, (int, float)) and not isinstance(raw_pos, bool) and math.isfinite(float(raw_pos)):
        base_pos = max(0.0, float(raw_pos))
    else:
        base_pos = float(_DEFAULT_POSITION_SEC)

    if not playing:
        dur = int(MOCK_TRACKS[base_idx]['duration_sec'])
        return base_idx, max(0, min(dur, int(round(base_pos)))), False

    raw_ts = state.get('position_ts')
    if isinstance(raw_ts, (int, float)) and not isinstance(raw_ts, bool) and math.isfinite(float(raw_ts)):
        elapsed = base_pos + max(0.0, now_ts - float(raw_ts))
    else:
        elapsed = base_pos

    order = [base_idx, *_queue_indices(state, base_idx)]
    for idx in order:
        dur = int(MOCK_TRACKS[idx]['duration_sec'])
        if elapsed < dur:
            return idx, int(round(elapsed)), True
        elapsed -= dur
    total_dur = sum(int(MOCK_TRACKS[i]['duration_sec']) for i in order)
    rem = elapsed % max(1, total_dur)
    for idx in order:
        dur = int(MOCK_TRACKS[idx]['duration_sec'])
        if rem < dur:
            return idx, int(round(rem)), True
        rem -= dur
    return base_idx, 0, True


def generate_bars(
    *,
    bar_count: int,
    tick: int,
    playing: bool,
    style: str = 'wave',
    bpm: int = 112,
    seed: float = 1.1,
) -> list[int]:
    """Compute bounded procedural audio spectrum bars in [4, 100] (or [4, 18] paused)."""
    count = max(4, min(32, int(bar_count)))
    t = float(tick)
    tempo_factor = max(0.6, min(1.8, float(bpm) / 110.0))
    phase = t * tempo_factor
    bars: list[int] = []
    for i in range(count):
        norm = i / max(1, count - 1)
        envelope = 0.55 + 0.45 * math.sin(norm * math.pi)
        if not playing:
            rest = 8.0 + 6.0 * (0.5 + 0.5 * math.sin(norm * math.pi * 2.5 + seed))
            bars.append(max(4, min(18, int(round(rest)))))
            continue
        if style == 'pulse':
            beat = 0.5 + 0.5 * math.sin(phase * 1.45 + seed)
            band = 0.5 + 0.5 * math.cos(i * 0.92 - phase * 0.75 + seed * 1.3)
            raw = 18.0 + 82.0 * envelope * (0.58 * beat + 0.42 * band)
        elif style == 'peak':
            a = abs(math.sin(i * 1.15 + phase * 1.35 + seed))
            b = abs(math.cos(i * 0.63 - phase * 1.9 + seed * 0.7))
            raw = 12.0 + 88.0 * envelope * max(a * 0.92, b * 0.85)
        else:
            w1 = 0.5 + 0.5 * math.sin(i * 0.72 + phase * 1.2 + seed)
            w2 = 0.5 + 0.5 * math.cos(i * 1.35 - phase * 0.85 + seed * 1.7)
            raw = 16.0 + 84.0 * envelope * (0.62 * w1 + 0.38 * w2)
        bars.append(max(4, min(100, int(round(raw)))))
    return bars


def _tick_value(state: dict[str, Any], now_ts: float) -> int:
    raw = state.get('viz_tick')
    if isinstance(raw, int) and not isinstance(raw, bool):
        return raw
    return int(now_ts)


def _queue_rows(current_idx: int, state: dict[str, Any]) -> list[dict[str, str]]:
    upcoming = _queue_indices(state, current_idx)
    rows: list[dict[str, str]] = []
    for idx in upcoming:
        tr = MOCK_TRACKS[idx]
        rows.append({
            'title': str(tr['title']),
            'detail': _format_duration(int(tr['duration_sec'])),
            'icon': 'music',
        })
    return rows


def resolve(broker: Any, settings: dict[str, Any], state: dict[str, Any]) -> dict[str, Any]:
    now_ts = time.time()
    viz_on = _visualizer_enabled(settings, state)
    shuffled = _is_shuffled(state)
    bar_count = _bar_count(settings)
    style = _spectrum_style(settings)
    tick = _tick_value(state, now_ts)

    mpris = _read_cached_mpris(broker, state)
    if mpris is not None:
        playing = bool(mpris['playing'])
        if not _is_preview(broker, state):
            state['_mpris_playing'] = playing
        title = mpris['title']
        artist = mpris['artist']
        album = mpris['album']
        art_path = mpris['art_path']
        progress = int(mpris['progress'])
        elapsed_txt = f'{progress}%'
        time_pair = f'{progress}%'
        progress_label = 'Live playback' if playing else 'Paused'
        bpm_label = 'Live' if playing else 'Resting'
        source_mode = 'mpris'
        q_idx = _track_index(state)
        queue_rows = _queue_rows(q_idx, state)
        bars = generate_bars(
            bar_count=bar_count,
            tick=tick,
            playing=playing,
            style=style,
            bpm=112,
            seed=sum(ord(c) for c in title) % 17 + 1.0,
        )
    else:
        if '_mpris_playing' in state:
            state.pop('_mpris_playing', None)
        cur_idx, elapsed_sec, playing = _current_playback(state, now_ts)
        track = MOCK_TRACKS[cur_idx]
        dur = int(track['duration_sec'])
        title = str(track['title'])
        artist = str(track['artist'])
        album = str(track['album'])
        art_path = ''
        progress = max(0, min(100, int(round(100.0 * elapsed_sec / max(1, dur)))))
        elapsed_txt = _format_duration(elapsed_sec)
        time_pair = f'{elapsed_txt} / {_format_duration(dur)}'
        progress_label = time_pair
        bpm_label = f"{int(track['bpm'])} BPM" if playing else 'Resting'
        source_mode = 'local'
        queue_rows = _queue_rows(cur_idx, state)
        bars = generate_bars(
            bar_count=bar_count,
            tick=tick,
            playing=playing,
            style=style,
            bpm=int(track['bpm']),
            seed=float(track['seed']),
        )

    artist_album = f'{artist} · {album}' if album else artist
    play_label = 'Pause' if playing else 'Play'
    status_label = 'Playing' if playing else 'Paused'
    shuffle_label = 'Shuffle On' if shuffled else 'Shuffle Off'
    source_status = f'{status_label} · {shuffle_label}'
    viz_label = 'Spectrum' if playing else 'Paused'
    queue_summary = f'Up next · {len(queue_rows)} track' + ('' if len(queue_rows) == 1 else 's')

    return {
        'title': title,
        'artist': artist,
        'album': album,
        'artist_album': artist_album,
        'art_path': art_path,
        'playing': playing,
        'is_playing': playing,
        'is_paused': not playing,
        'play_label': play_label,
        'status_label': status_label,
        'source_status': source_status,
        'progress': progress,
        'progress_label': progress_label,
        'time_elapsed': elapsed_txt,
        'time_pair': time_pair,
        'bpm_label': bpm_label,
        'viz_label': viz_label,
        'visualizer_on': viz_on,
        'shuffle_on': shuffled,
        'bars': bars,
        'queue_rows': queue_rows,
        'queue_summary': queue_summary,
        'source_mode': source_mode,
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
    now_ts = time.time()

    if action == 'mediaviz.play_pause':
        cur_idx, elapsed_sec, was_playing = _current_playback(state, now_ts)
        state['source_mode'] = 'local'
        state['track_index'] = cur_idx
        state['position_sec'] = elapsed_sec
        if was_playing:
            state['playing'] = False
            state.pop('position_ts', None)
        else:
            state['playing'] = True
            state['position_ts'] = now_ts
        return {'ok': True, 'playing': bool(state['playing']), 'track_index': cur_idx, 'position_sec': elapsed_sec}

    if action == 'mediaviz.next':
        cur_idx, _, playing = _current_playback(state, now_ts)
        upcoming = _queue_indices(state, cur_idx)
        next_idx = upcoming[0] if upcoming else ((cur_idx + 1) % len(MOCK_TRACKS))
        state['source_mode'] = 'local'
        state['track_index'] = next_idx
        state['position_sec'] = 0
        if playing:
            state['position_ts'] = now_ts
        else:
            state.pop('position_ts', None)
        if _is_shuffled(state):
            state['shuffle_order'] = _build_shuffle_order(next_idx)
        return {'ok': True, 'track_index': next_idx, 'track_id': MOCK_TRACKS[next_idx]['id']}

    if action == 'mediaviz.prev':
        cur_idx, _, playing = _current_playback(state, now_ts)
        prev_idx = (cur_idx - 1) % len(MOCK_TRACKS)
        state['source_mode'] = 'local'
        state['track_index'] = prev_idx
        state['position_sec'] = 0
        if playing:
            state['position_ts'] = now_ts
        else:
            state.pop('position_ts', None)
        if _is_shuffled(state):
            state['shuffle_order'] = _build_shuffle_order(prev_idx)
        return {'ok': True, 'track_index': prev_idx, 'track_id': MOCK_TRACKS[prev_idx]['id']}

    if action == 'mediaviz.select_track':
        cur_idx, _, _ = _current_playback(state, now_ts)
        target_idx: int | None = None
        if 'index' in args and not isinstance(args['index'], bool):
            try:
                target_idx = int(args['index']) % len(MOCK_TRACKS)
            except (TypeError, ValueError):
                return {'ok': False, 'error': 'Invalid track index.'}
        elif 'track_id' in args:
            tid = str(args.get('track_id') or '').strip()
            for idx, tr in enumerate(MOCK_TRACKS):
                if tr['id'] == tid:
                    target_idx = idx
                    break
            if target_idx is None:
                return {'ok': False, 'error': f'Unknown track id {tid!r}.'}
        else:
            try:
                offset = int(args.get('offset', 1))
            except (TypeError, ValueError):
                return {'ok': False, 'error': 'Invalid queue offset.'}
            upcoming = _queue_indices(state, cur_idx)
            if not upcoming:
                return {'ok': False, 'error': 'Queue is empty.'}
            target_idx = upcoming[(max(1, offset) - 1) % len(upcoming)]

        state['source_mode'] = 'local'
        state['track_index'] = target_idx
        state['position_sec'] = 0
        state['playing'] = True
        state['position_ts'] = now_ts
        if _is_shuffled(state):
            state['shuffle_order'] = _build_shuffle_order(target_idx)
        return {'ok': True, 'track_index': target_idx, 'track_id': MOCK_TRACKS[target_idx]['id'], 'playing': True}

    if action == 'mediaviz.toggle_visualizer':
        new_val = not _visualizer_enabled(settings, state)
        state['visualizer_on'] = new_val
        return {'ok': True, 'visualizer_on': new_val}

    if action == 'mediaviz.toggle_shuffle':
        cur_idx, _, _ = _current_playback(state, now_ts)
        new_val = not _is_shuffled(state)
        state['shuffle_on'] = new_val
        if new_val:
            state['shuffle_order'] = _build_shuffle_order(cur_idx)
        else:
            state.pop('shuffle_order', None)
        return {'ok': True, 'shuffle_on': new_val}

    return None
