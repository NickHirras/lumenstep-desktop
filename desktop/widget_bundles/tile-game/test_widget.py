# SPDX-License-Identifier: GPL-2.0-or-later
"""Bundle tests for the Tile Game (15-puzzle) widget."""
from __future__ import annotations

import json
from pathlib import Path
import random
import sys
import tempfile
import threading
import unittest
from unittest import mock

BUNDLE_DIR = Path(__file__).resolve().parent
DESKTOP_DIR = BUNDLE_DIR.parents[1]
if str(DESKTOP_DIR) not in sys.path:
    sys.path.insert(0, str(DESKTOP_DIR))

import testenv  # noqa: E402
testenv.isolate()

import widgets  # noqa: E402


class TileGameBundleTest(unittest.TestCase):
    def setUp(self) -> None:
        self.manifest = json.loads((BUNDLE_DIR / 'widget.json').read_text(encoding='utf-8'))
        self.plugin = widgets.PLUGIN_REGISTRY.get('tile-game')
        self.assertIsNotNone(self.plugin)
        self.assertIsNotNone(self.plugin.module)

    def test_registration_and_metadata(self) -> None:
        mod = self.plugin.module
        self.assertEqual(self.manifest['widget'], 1)
        self.assertEqual(self.manifest['id'], 'tile-game')
        self.assertEqual(self.manifest['name'], 'Tile Game')
        self.assertEqual(self.manifest['category'], 'utilities_ai')
        self.assertEqual(self.manifest['order'], 20)
        self.assertEqual(self.manifest['sizes'], ['small', 'large'])
        self.assertEqual(self.manifest['preferred_size'], 'large')
        self.assertEqual(self.manifest['visibility'], 'desktop')
        self.assertEqual(self.manifest['allowed_visibilities'], ['desktop', 'lock_screen', 'both'])
        self.assertEqual(self.manifest['refresh'], {'mode': 'adaptive', 'base': 'event', 'active': 'second'})
        self.assertEqual(self.manifest['source'], {'type': 'game.tile15'})
        self.assertEqual(mod.SOURCE_TYPES, ('game.tile15',))
        self.assertEqual(mod.ACTION_PREFIXES, ('tilegame.',))
        self.assertFalse(mod.PRIVATE_SOURCE)
        self.assertEqual(mod.REFRESH_POLICY, {'mode': 'adaptive', 'base': 'event', 'active': 'second'})
        self.assertIn('game.tile15', mod.READS)
        self.assertIn('game.tile15', mod.WAKES)

    def test_16_cell_validation_and_won_state_layouts(self) -> None:
        res = widgets.validate_widget_bundle(self.manifest)
        self.assertTrue(res['valid'], res.get('errors'))
        self.assertEqual(res['cell_count'], 16)
        self.assertLess(res['elapsed_ms'], 100.0)

        mod = self.plugin.module
        with mock.patch.object(mod.time, 'time', return_value=1003.0):
            won_celebrating = mod.resolve(None, {}, {
                'board': list(mod.SOLVED_BOARD),
                'moves': 12,
                'status': 'won',
                'started_at': 960.0,
                'elapsed_sec': 42,
                'won_at': 1002.0,
                'best_moves': 12,
            })
        with mock.patch.object(mod.time, 'time', return_value=1020.0):
            won_settled = mod.resolve(None, {}, {
                'board': list(mod.SOLVED_BOARD),
                'moves': 12,
                'status': 'won',
                'started_at': 960.0,
                'elapsed_sec': 42,
                'won_at': 1002.0,
                'best_moves': 12,
            })
        for label, data in (
            ('sample', self.manifest['sample']),
            ('won_celebrating', won_celebrating),
            ('won_settled', won_settled),
            ('empty', None),
        ):
            for sz in ('small', 'large'):
                solved = widgets.solve_widget_layout(self.manifest, sz, data)
                self.assertEqual(solved['errors'], [], f'{label} {sz}: {solved["errors"]}')

    def test_solvability_across_20_random_shuffles(self) -> None:
        mod = self.plugin.module
        self.assertTrue(mod.is_solvable(mod.SOLVED_BOARD))
        self.assertTrue(mod.is_solvable(mod.DEFAULT_INITIAL_BOARD))
        # Classic unsolvable configuration (14 and 15 swapped).
        unsolvable = list(range(1, 14)) + [15, 14, 0]
        self.assertFalse(mod.is_solvable(unsolvable))

        for seed in range(20):
            board = mod.shuffle_board(random.Random(seed))
            self.assertEqual(sorted(board), list(range(16)))
            self.assertTrue(mod.is_solvable(board), f'seed {seed} produced unsolvable board {board}')
            self.assertNotEqual(tuple(board), mod.SOLVED_BOARD)

    def test_slide_moves_non_adjacent_noop_and_shuffle_reset(self) -> None:
        mod = self.plugin.module
        state: dict[str, object] = {}
        start = list(mod.DEFAULT_INITIAL_BOARD)
        blank = start.index(0)  # index 5 (row 1, col 1)

        with mock.patch.object(mod.time, 'time', return_value=100.0):
            # Non-adjacent tile (index 15) and blank itself (index 5) are no-ops.
            noop_far = mod.on_action(None, 'tilegame.tap', {'index': 15}, {}, state)
            self.assertTrue(noop_far['ok'])
            self.assertFalse(noop_far['moved'])
            self.assertEqual(noop_far['moves'], 0)
            self.assertNotIn('started_at', state)

            noop_blank = mod.on_action(None, 'tilegame.tap', {'index': blank}, {}, state)
            self.assertTrue(noop_blank['ok'])
            self.assertFalse(noop_blank['moved'])
            self.assertEqual(noop_blank['moves'], 0)

            bad_idx = mod.on_action(None, 'tilegame.tap', {'index': 99}, {}, state)
            self.assertFalse(bad_idx['ok'])
            bad_bool = mod.on_action(None, 'tilegame.tap', {'index': True}, {}, state)
            self.assertFalse(bad_bool['ok'])

            # Adjacent tile (index 6 -> value 10) slides into blank slot 5.
            moved = mod.on_action(None, 'tilegame.tap', {'index': 6}, {}, state)
            self.assertTrue(moved['ok'])
            self.assertTrue(moved['moved'])
            self.assertEqual(moved['moves'], 1)
            self.assertFalse(moved['won'])
            self.assertEqual(state['board'][5], 10)
            self.assertEqual(state['board'][6], 0)
            self.assertEqual(state['status'], 'playing')
            self.assertEqual(state['started_at'], 100.0)

        # Timer ticks forward while playing.
        with mock.patch.object(mod.time, 'time', return_value=165.0):
            live = mod.resolve(None, {}, state)
            self.assertEqual(live['elapsed_sec'], 65)
            self.assertEqual(live['timer_text'], '01:05')
            self.assertEqual(live['moves_text'], 'Moves: 1')

        # Reset restores initial board, moves=0, status='ready'.
        reset_res = mod.on_action(None, 'tilegame.reset', {}, {}, state)
        self.assertTrue(reset_res['ok'])
        self.assertEqual(state['board'], start)
        self.assertEqual(state['moves'], 0)
        self.assertEqual(state['status'], 'ready')
        self.assertIsNone(state['started_at'])

        # Shuffle produces a fresh solvable non-solved board and clears progress.
        shuf = mod.on_action(None, 'tilegame.shuffle', {}, {}, state)
        self.assertTrue(shuf['ok'])
        self.assertTrue(mod.is_solvable(state['board']))
        self.assertNotEqual(tuple(state['board']), mod.SOLVED_BOARD)
        self.assertNotEqual(state['board'], start)
        self.assertEqual(state['initial_board'], state['board'])
        self.assertEqual(state['moves'], 0)
        self.assertEqual(state['status'], 'ready')

        # Unknown action returns None.
        self.assertIsNone(mod.on_action(None, 'tilegame.unknown', {}, {}, state))

    def test_win_timer_freeze_celebration_and_adaptive_refresh(self) -> None:
        mod = self.plugin.module
        one_move_away = list(range(1, 15)) + [0, 15]
        state: dict[str, object] = {
            'board': one_move_away,
            'initial_board': list(one_move_away),
            'moves': 0,
            'status': 'ready',
            'started_at': None,
            'elapsed_sec': 0,
            'won_at': None,
        }

        # At rest before first move -> event mode.
        pol_ready = mod.refresh_policy({}, state)
        self.assertEqual(pol_ready['mode'], 'adaptive')
        self.assertEqual(pol_ready['base'], 'event')
        self.assertEqual(pol_ready['active'], 'second')
        self.assertEqual(pol_ready['effective_mode'], 'event')

        # First non-winning move starts the clock -> second mode.
        with mock.patch.object(mod.time, 'time', return_value=200.0):
            m1 = mod.on_action(None, 'tilegame.tap', {'index': 13}, {}, state)
            self.assertTrue(m1['moved'])
            self.assertFalse(m1['won'])
            self.assertEqual(mod.refresh_policy({}, state)['effective_mode'], 'second')

        # Undo move back to one-move-away at t=212s.
        with mock.patch.object(mod.time, 'time', return_value=212.0):
            m2 = mod.on_action(None, 'tilegame.tap', {'index': 14}, {}, state)
            self.assertTrue(m2['moved'])
            self.assertFalse(m2['won'])

        # Winning move at t=225s freezes elapsed at 25s and starts celebration window.
        with mock.patch.object(mod.time, 'time', return_value=225.0):
            win = mod.on_action(None, 'tilegame.tap', {'index': 15}, {}, state)
            self.assertTrue(win['ok'])
            self.assertTrue(win['moved'])
            self.assertTrue(win['won'])
            self.assertEqual(win['moves'], 3)
            self.assertEqual(win['elapsed_sec'], 25)
            self.assertEqual(state['status'], 'won')
            self.assertEqual(state['best_moves'], 3)

            # Tapping after win is rejected cleanly.
            post_win = mod.on_action(None, 'tilegame.tap', {'index': 14}, {}, state)
            self.assertFalse(post_win['ok'])
            self.assertFalse(post_win['moved'])

        # During brief celebration window (t=227s, 2s after win): second mode + pulsing fields.
        with mock.patch.object(mod.time, 'time', return_value=227.0):
            self.assertEqual(mod.refresh_policy({}, state)['effective_mode'], 'second')
            data_t2 = mod.resolve(None, {}, state)
            self.assertTrue(data_t2['won'])
            self.assertTrue(data_t2['win_celebrating'])
            self.assertFalse(data_t2['win_settled'])
            self.assertEqual(data_t2['timer_text'], '00:25')
            self.assertEqual(data_t2['win_banner'], 'Solved in 3 moves · 00:25!')
            self.assertAlmostEqual(data_t2['win_progress'], 2.0 / mod.WIN_CELEBRATION_SECONDS, places=3)
            self.assertEqual(data_t2['win_phase'], 2)

        with mock.patch.object(mod.time, 'time', return_value=228.0):
            data_t3 = mod.resolve(None, {}, state)
            self.assertEqual(data_t3['win_phase'], 3)
            self.assertNotEqual(data_t2['tile_0_is_placed'], data_t3['tile_0_is_placed'])

        # Once celebration window settles (t=260s): timer remains frozen & refresh drops back to event.
        with mock.patch.object(mod.time, 'time', return_value=260.0):
            self.assertEqual(mod.refresh_policy({}, state)['effective_mode'], 'event')
            settled = mod.resolve(None, {}, state)
            self.assertTrue(settled['won'])
            self.assertFalse(settled['win_celebrating'])
            self.assertTrue(settled['win_settled'])
            self.assertEqual(settled['win_progress'], 1.0)
            self.assertEqual(settled['timer_text'], '00:25')
            self.assertTrue(all(settled[f'tile_{i}_is_placed'] for i in range(15)))
            self.assertTrue(settled['tile_15_is_blank'])

    def test_highlight_setting_and_broker_integration(self) -> None:
        mod = self.plugin.module
        data_off = mod.resolve(None, {'highlight_correct': 'off'}, {})
        self.assertTrue(all(not data_off[f'tile_{i}_is_placed'] for i in range(16)))
        self.assertTrue(data_off['tile_5_is_blank'])

        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            broker = widgets.WidgetBroker(
                widgets_dir=root / 'widgets', runtime_dir=root / 'run', personal=False,
            )
            try:
                inst = broker.install_widget(self.manifest, size='large', visibility='both')
                self.assertTrue(inst['ok'], inst)
                wid = inst['widget_id']
                self.assertEqual(
                    broker.effective_refresh_policy(broker._placed[wid])['effective_mode'], 'event',
                )
                r_tap = broker.perform_widget_action(wid, 'tilegame.tap', {'index': 6})
                self.assertTrue(r_tap['ok'])
                self.assertTrue(r_tap['moved'])
                self.assertEqual(
                    broker.effective_refresh_policy(broker._placed[wid])['effective_mode'], 'second',
                )
                r_reset = broker.perform_widget_action(wid, 'tilegame.reset', {})
                self.assertTrue(r_reset['ok'])
                self.assertEqual(
                    broker.effective_refresh_policy(broker._placed[wid])['effective_mode'], 'event',
                )
                lock_snap = broker.snapshot_for_lock_screen()
                self.assertEqual([c['widget_id'] for c in lock_snap['widgets']], [wid])
            finally:
                broker.shutdown()

    def test_no_background_threads_spawned(self) -> None:
        mod = self.plugin.module
        before = set(threading.enumerate())
        state: dict[str, object] = {}
        mod.resolve(None, {}, state)
        mod.on_action(None, 'tilegame.shuffle', {}, {}, state)
        mod.on_action(None, 'tilegame.tap', {'index': 0}, {}, state)
        mod.on_action(None, 'tilegame.reset', {}, {}, state)
        mod.refresh_policy({}, state)
        after = set(threading.enumerate())
        self.assertEqual(before, after)

        src = (BUNDLE_DIR / 'plugin.py').read_text(encoding='utf-8')
        for forbidden in ('threading', 'Timer', 'timeout_add', 'time.sleep', 'while True'):
            self.assertNotIn(forbidden, src)


if __name__ == '__main__':
    unittest.main()
