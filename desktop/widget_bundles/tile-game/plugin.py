# SPDX-License-Identifier: GPL-2.0-or-later
"""Classic 15-piece sliding tile puzzle plugin for LumenStep Desktop Widgets."""
from __future__ import annotations

import math
import random
import time
from typing import Any


SOURCE_TYPES: tuple[str, ...] = ('game.tile15',)
ACTION_PREFIXES: tuple[str, ...] = ('tilegame.',)
PRIVATE_SOURCE: bool = False

REFRESH_POLICY: dict[str, Any] = {
    'mode': 'adaptive',
    'base': 'event',
    'active': 'second',
}

READS: dict[str, str] = {
    'game.tile15': 'Runs a classic 4×4 15-piece sliding tile puzzle locally with zero network access.',
}
WAKES: dict[str, str] = {
    'game.tile15': 'Event-driven at rest; 1s only while actively playing or during the brief win celebration.',
}

BOARD_SIZE = 4
CELL_COUNT = BOARD_SIZE * BOARD_SIZE
SOLVED_BOARD: tuple[int, ...] = tuple(range(1, CELL_COUNT)) + (0,)
DEFAULT_INITIAL_BOARD: tuple[int, ...] = (
    1, 2, 3, 4,
    5, 0, 10, 8,
    6, 7, 11, 12,
    9, 13, 14, 15,
)
WIN_CELEBRATION_SECONDS = 8.0
MAX_ELAPSED_SECONDS = 99 * 60 + 59
BLANK_LABEL = '·'


def _is_valid_board(raw: Any) -> bool:
    if not isinstance(raw, (list, tuple)) or len(raw) != CELL_COUNT:
        return False
    if any(isinstance(v, bool) or not isinstance(v, int) for v in raw):
        return False
    return set(raw) == set(range(CELL_COUNT))


def inversion_count(board: list[int] | tuple[int, ...]) -> int:
    """Count out-of-order non-zero tile pairs."""
    tiles = [v for v in board if v != 0]
    count = 0
    for i in range(len(tiles)):
        ti = tiles[i]
        for j in range(i + 1, len(tiles)):
            if ti > tiles[j]:
                count += 1
    return count


def blank_row_from_bottom(board: list[int] | tuple[int, ...]) -> int:
    """Return 1-indexed row number of the blank slot counted from the bottom."""
    blank_idx = list(board).index(0)
    return BOARD_SIZE - (blank_idx // BOARD_SIZE)


def is_solvable(board: list[int] | tuple[int, ...]) -> bool:
    """Return True iff the 4×4 board permutation is solvable."""
    if not _is_valid_board(board):
        return False
    return (inversion_count(board) + blank_row_from_bottom(board)) % 2 == 1


def is_solved(board: list[int] | tuple[int, ...]) -> bool:
    """Return True iff tiles are arranged in solved order [1..15, 0]."""
    return tuple(board) == SOLVED_BOARD


def is_adjacent(idx_a: int, idx_b: int) -> bool:
    """Return True iff two cell indices share an edge on the 4×4 grid."""
    if not (0 <= idx_a < CELL_COUNT and 0 <= idx_b < CELL_COUNT):
        return False
    ra, ca = divmod(idx_a, BOARD_SIZE)
    rb, cb = divmod(idx_b, BOARD_SIZE)
    return abs(ra - rb) + abs(ca - cb) == 1


def count_in_place(board: list[int] | tuple[int, ...]) -> int:
    """Count numbered tiles currently resting in their solved slot (0..15)."""
    return sum(1 for idx in range(CELL_COUNT - 1) if board[idx] == idx + 1)


def shuffle_board(
    rng: random.Random | None = None,
    *,
    avoid: list[int] | tuple[int, ...] | None = None,
) -> list[int]:
    """Generate a uniformly random, guaranteed-solvable, non-solved 4×4 board."""
    gen = rng if rng is not None else random.SystemRandom()
    avoid_t = tuple(avoid) if avoid is not None and _is_valid_board(avoid) else None
    for _ in range(16):
        candidate = list(range(CELL_COUNT))
        gen.shuffle(candidate)
        if not is_solvable(candidate):
            # Swapping any two non-zero tiles flips inversion parity without moving the blank.
            non_zero = [i for i, v in enumerate(candidate) if v != 0]
            a, b = non_zero[0], non_zero[1]
            candidate[a], candidate[b] = candidate[b], candidate[a]
        cand_t = tuple(candidate)
        if cand_t != SOLVED_BOARD and cand_t != avoid_t:
            return candidate
    # Fallback guaranteed-solvable shuffle distinct from SOLVED_BOARD.
    return list(DEFAULT_INITIAL_BOARD)


def _finite_timestamp(raw: Any) -> float | None:
    if isinstance(raw, (int, float)) and not isinstance(raw, bool):
        val = float(raw)
        if math.isfinite(val):
            return val
    return None


def _non_neg_int(raw: Any, default: int = 0) -> int:
    if isinstance(raw, bool) or not isinstance(raw, (int, float)):
        return default
    if not math.isfinite(float(raw)):
        return default
    return max(0, int(raw))


def _read_board(state: dict[str, Any]) -> list[int]:
    raw = state.get('board')
    if _is_valid_board(raw) and is_solvable(raw):
        return [int(v) for v in raw]
    return list(DEFAULT_INITIAL_BOARD)


def _read_initial_board(state: dict[str, Any], current: list[int]) -> list[int]:
    raw = state.get('initial_board')
    if _is_valid_board(raw) and is_solvable(raw):
        return [int(v) for v in raw]
    return list(DEFAULT_INITIAL_BOARD) if not current else list(current)


def _status_and_times(state: dict[str, Any], board: list[int], now_ts: float) -> tuple[str, float | None, int, float | None]:
    raw_status = str(state.get('status') or '').strip().lower()
    started_at = _finite_timestamp(state.get('started_at'))
    won_at = _finite_timestamp(state.get('won_at'))
    stored_elapsed = min(MAX_ELAPSED_SECONDS, _non_neg_int(state.get('elapsed_sec'), 0))

    if raw_status == 'won' or is_solved(board):
        return ('won', started_at, stored_elapsed, won_at)
    if raw_status == 'playing' and started_at is not None:
        live_elapsed = min(MAX_ELAPSED_SECONDS, max(0, int(now_ts - started_at)))
        return ('playing', started_at, live_elapsed, None)
    return ('ready', None, 0, None)


def _celebration_active(status: str, won_at: float | None, now_ts: float) -> tuple[bool, float]:
    if status != 'won' or won_at is None:
        return (False, 1.0 if status == 'won' else 0.0)
    age = now_ts - won_at
    if 0.0 <= age < WIN_CELEBRATION_SECONDS:
        return (True, round(age / WIN_CELEBRATION_SECONDS, 4))
    return (False, 1.0)


def _format_timer(seconds: int) -> str:
    sec = max(0, min(MAX_ELAPSED_SECONDS, int(seconds)))
    mins, rem = divmod(sec, 60)
    return f'{mins:02d}:{rem:02d}'


def _highlight_enabled(settings: dict[str, Any]) -> bool:
    return str(settings.get('highlight_correct') or 'on').strip().lower() != 'off'


def refresh_policy(settings: dict[str, Any], state: dict[str, Any]) -> dict[str, Any]:
    now_ts = time.time()
    board = _read_board(state)
    status, _started_at, _elapsed, won_at = _status_and_times(state, board, now_ts)
    celebrating, _win_progress = _celebration_active(status, won_at, now_ts)
    active = (status == 'playing') or celebrating
    return {
        'mode': 'adaptive',
        'base': 'event',
        'active': 'second',
        'effective_mode': 'second' if active else 'event',
    }


def resolve(broker: Any, settings: dict[str, Any], state: dict[str, Any]) -> dict[str, Any]:
    now_ts = time.time()
    board = _read_board(state)
    moves = _non_neg_int(state.get('moves'), 0)
    status, _started_at, elapsed_sec, won_at = _status_and_times(state, board, now_ts)
    won = status == 'won'
    win_celebrating, win_progress = _celebration_active(status, won_at, now_ts)
    win_settled = won and not win_celebrating

    age = (now_ts - won_at) if (won and won_at is not None and now_ts >= won_at) else 0.0
    win_phase = int(age) % 4 if win_celebrating else 0
    win_pulse_on = bool(win_celebrating and (int(age) % 2 == 0))

    timer_text = _format_timer(elapsed_sec)
    in_place = count_in_place(board)
    blank_idx = board.index(0)
    highlight = _highlight_enabled(settings)

    move_word = 'move' if moves == 1 else 'moves'
    win_banner = f'Solved in {moves} {move_word} · {timer_text}!'
    status_label = 'Solved' if won else ('Playing' if status == 'playing' else 'Ready')
    moves_text = f'Moves: {moves}'
    in_place_text = f'{in_place}/15 in place'

    best_raw = state.get('best_moves')
    best_moves = int(best_raw) if (isinstance(best_raw, int) and not isinstance(best_raw, bool) and best_raw >= 0) else None
    best_word = 'move' if best_moves == 1 else 'moves'
    if won:
        hint_text = f'Best: {best_moves} {best_word}' if best_moves is not None else 'Puzzle complete!'
    elif best_moves is not None:
        hint_text = f'Best: {best_moves} {best_word}'
    else:
        hint_text = 'Tap a tile next to ·'

    data: dict[str, Any] = {
        'board': list(board),
        'blank_index': blank_idx,
        'moves': moves,
        'moves_text': moves_text,
        'timer_text': timer_text,
        'elapsed_sec': elapsed_sec,
        'in_place': in_place,
        'in_place_text': in_place_text,
        'progress_fraction': round(in_place / float(CELL_COUNT - 1), 4),
        'status': status,
        'status_label': status_label,
        'hint_text': hint_text,
        'best_moves': best_moves,
        'won': won,
        'not_won': not won,
        'win_celebrating': win_celebrating,
        'win_settled': win_settled,
        'win_progress': win_progress,
        'win_phase': win_phase,
        'win_pulse_on': win_pulse_on,
        'win_banner': win_banner,
    }

    for idx, val in enumerate(board):
        is_blank = val == 0
        if is_blank:
            is_placed = False
            is_normal = False
        elif won:
            if win_celebrating:
                r, c = divmod(idx, BOARD_SIZE)
                is_placed = ((r + c + win_phase) % 2) == 0
                is_normal = not is_placed
            else:
                is_placed = True
                is_normal = False
        else:
            is_placed = highlight and (val == idx + 1)
            is_normal = not is_placed

        data[f'tile_{idx}_label'] = BLANK_LABEL if is_blank else str(val)
        data[f'tile_{idx}_is_blank'] = is_blank
        data[f'tile_{idx}_is_placed'] = is_placed
        data[f'tile_{idx}_is_normal'] = is_normal

    return data


def _reset_run_fields(state: dict[str, Any], board: list[int], initial: list[int]) -> None:
    state['board'] = list(board)
    state['initial_board'] = list(initial)
    state['moves'] = 0
    state['status'] = 'ready'
    state['started_at'] = None
    state['elapsed_sec'] = 0
    state['won_at'] = None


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

    if action == 'tilegame.tap':
        raw_idx = args.get('index')
        if isinstance(raw_idx, bool) or not isinstance(raw_idx, (int, str)):
            return {'ok': False, 'error': 'Tile index must be an integer 0..15.'}
        try:
            idx = int(raw_idx)
        except (TypeError, ValueError):
            return {'ok': False, 'error': 'Tile index must be an integer 0..15.'}
        if not (0 <= idx < CELL_COUNT):
            return {'ok': False, 'error': 'Tile index out of range.'}

        board = _read_board(state)
        status, started_at, _elapsed, _won_at = _status_and_times(state, board, now_ts)
        if status == 'won':
            return {
                'ok': False,
                'moved': False,
                'won': True,
                'moves': _non_neg_int(state.get('moves'), 0),
                'error': 'Puzzle already solved. Shuffle or Reset to play again.',
            }

        blank_idx = board.index(0)
        if not is_adjacent(idx, blank_idx):
            return {
                'ok': True,
                'moved': False,
                'won': False,
                'moves': _non_neg_int(state.get('moves'), 0),
                'board': list(board),
            }

        if not _is_valid_board(state.get('initial_board')):
            state['initial_board'] = list(board)

        board[blank_idx], board[idx] = board[idx], board[blank_idx]
        moves = _non_neg_int(state.get('moves'), 0) + 1
        if started_at is None:
            started_at = now_ts

        state['board'] = board
        state['moves'] = moves
        state['started_at'] = started_at

        won = is_solved(board)
        if won:
            elapsed_sec = min(MAX_ELAPSED_SECONDS, max(0, int(now_ts - started_at)))
            state['status'] = 'won'
            state['elapsed_sec'] = elapsed_sec
            state['won_at'] = now_ts
            best_raw = state.get('best_moves')
            if not (isinstance(best_raw, int) and not isinstance(best_raw, bool)) or moves < best_raw:
                state['best_moves'] = moves
        else:
            state['status'] = 'playing'
            state['elapsed_sec'] = min(MAX_ELAPSED_SECONDS, max(0, int(now_ts - started_at)))
            state['won_at'] = None

        return {
            'ok': True,
            'moved': True,
            'index': idx,
            'blank_index': idx,
            'moves': moves,
            'won': won,
            'in_place': count_in_place(board),
            'elapsed_sec': state['elapsed_sec'],
            'board': list(board),
        }

    if action == 'tilegame.shuffle':
        current = _read_board(state)
        new_board = shuffle_board(avoid=current)
        _reset_run_fields(state, new_board, new_board)
        return {
            'ok': True,
            'board': list(new_board),
            'moves': 0,
            'status': 'ready',
            'in_place': count_in_place(new_board),
        }

    if action == 'tilegame.reset':
        current = _read_board(state)
        initial = _read_initial_board(state, current)
        _reset_run_fields(state, initial, initial)
        return {
            'ok': True,
            'board': list(initial),
            'moves': 0,
            'status': 'ready',
            'in_place': count_in_place(initial),
        }

    return None
