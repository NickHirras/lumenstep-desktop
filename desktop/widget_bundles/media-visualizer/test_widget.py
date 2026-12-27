# SPDX-License-Identifier: GPL-2.0-or-later
"""Bundle tests for Media Visualizer."""
from __future__ import annotations

import json
from pathlib import Path
import sys
import tempfile
import threading
import unittest

BUNDLE_DIR = Path(__file__).resolve().parent
DESKTOP_DIR = BUNDLE_DIR.parents[1]
if str(DESKTOP_DIR) not in sys.path:
    sys.path.insert(0, str(DESKTOP_DIR))

import testenv  # noqa: E402
testenv.isolate()

import widgets  # noqa: E402


class MediaVisualizerBundleTest(unittest.TestCase):
    def setUp(self) -> None:
        self.manifest = json.loads((BUNDLE_DIR / 'widget.json').read_text(encoding='utf-8'))
        self.plugin = widgets.PLUGIN_REGISTRY.get('media-visualizer')
        self.assertIsNotNone(self.plugin)
        self.assertIsNotNone(self.plugin.module)

    def test_registration_and_metadata(self) -> None:
        self.assertEqual(self.manifest['id'], 'media-visualizer')
        self.assertEqual(self.manifest['category'], 'system_media')
        self.assertEqual(self.manifest['order'], 13)
        self.assertEqual(self.manifest['sizes'], ['medium', 'wide', 'large'])
        self.assertEqual(self.manifest['preferred_size'], 'wide')
        self.assertEqual(self.manifest['visibility'], 'both')
        self.assertEqual(self.manifest['allowed_visibilities'], ['desktop', 'lock_screen', 'both'])
        self.assertEqual(self.manifest['source']['type'], 'media.visualizer')
        self.assertFalse(self.plugin.private_source)
        self.assertEqual(self.plugin.source_types, ('media.visualizer',))
        self.assertEqual(self.plugin.action_prefixes, ('mediaviz.',))

    def test_layout_validation_and_pages(self) -> None:
        res = widgets.validate_widget_bundle(self.manifest)
        self.assertTrue(res['valid'], res.get('errors'))
        self.assertEqual(res['cell_count'], 16)
        self.assertLess(res['elapsed_ms'], 100.0)
        for sz in ('medium', 'wide', 'large'):
            for page_idx in range(2):
                solved = widgets.solve_widget_layout(
                    self.manifest, sz, self.manifest['sample'], state={'page': page_idx},
                )
                self.assertEqual(solved['errors'], [], f'{sz} page {page_idx}: {solved["errors"]}')
                paused_sample = dict(self.manifest['sample'], playing=False, is_playing=False, is_paused=True,
                                     play_label='Play', visualizer_on=False)
                solved_off = widgets.solve_widget_layout(
                    self.manifest, sz, paused_sample, state={'page': page_idx},
                )
                self.assertEqual(solved_off['errors'], [], f'{sz} page {page_idx} viz off: {solved_off["errors"]}')

    def test_adaptive_refresh_policy(self) -> None:
        mod = self.plugin.module
        # Playing + visualizer on -> second
        p_active = mod.refresh_policy({'visualizer_enabled': 'on'}, {'playing': True})
        self.assertEqual(p_active['mode'], 'adaptive')
        self.assertEqual(p_active['base'], 'event')
        self.assertEqual(p_active['active'], 'second')
        self.assertEqual(p_active['effective_mode'], 'second')

        # Default state (at rest with no active playback) -> event (0 idle timers)
        p_default = mod.refresh_policy({'visualizer_enabled': 'on'}, {})
        self.assertEqual(p_default['effective_mode'], 'event')

        # External cached MPRIS playback + visualizer on -> second
        p_mpris = mod.refresh_policy({'visualizer_enabled': 'on'}, {'_mpris_playing': True})
        self.assertEqual(p_mpris['effective_mode'], 'second')

        # Visualizer setting off -> event
        p_viz_setting_off = mod.refresh_policy({'visualizer_enabled': 'off'}, {'playing': True})
        self.assertEqual(p_viz_setting_off['effective_mode'], 'event')

        # Playing + visualizer explicitly toggled off -> event
        p_viz_off = mod.refresh_policy({'visualizer_enabled': 'on'}, {'playing': True, 'visualizer_on': False})
        self.assertEqual(p_viz_off['effective_mode'], 'event')

        # Paused + visualizer on -> event
        p_paused = mod.refresh_policy({'visualizer_enabled': 'on'}, {'playing': False, 'visualizer_on': True})
        self.assertEqual(p_paused['effective_mode'], 'event')

        # Paused + visualizer off -> event
        p_idle = mod.refresh_policy({'visualizer_enabled': 'on'}, {'playing': False, 'visualizer_on': False})
        self.assertEqual(p_idle['effective_mode'], 'event')

    def test_actions_transitions_and_lock_screen(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            broker = widgets.WidgetBroker(
                widgets_dir=root / 'widgets', runtime_dir=root / 'run', personal=False,
            )
            try:
                inst = broker.install_widget(self.manifest, size='wide', visibility='both')
                self.assertTrue(inst['ok'], inst)
                wid = inst['widget_id']

                # Starts at rest (paused) with 0 idle timers -> event
                self.assertEqual(
                    broker.effective_refresh_policy(broker._placed[wid])['effective_mode'], 'event',
                )

                # Start playing with visualizer on -> second
                res_start = broker.perform_widget_action(wid, 'mediaviz.play_pause', {})
                self.assertTrue(res_start['ok'])
                self.assertTrue(res_start['playing'])
                self.assertEqual(
                    broker.effective_refresh_policy(broker._placed[wid])['effective_mode'], 'second',
                )

                # Pause -> event
                res_pause = broker.perform_widget_action(wid, 'mediaviz.play_pause', {})
                self.assertTrue(res_pause['ok'])
                self.assertFalse(res_pause['playing'])
                self.assertEqual(
                    broker.effective_refresh_policy(broker._placed[wid])['effective_mode'], 'event',
                )

                # Resume -> second
                res_play = broker.perform_widget_action(wid, 'mediaviz.play_pause', {})
                self.assertTrue(res_play['ok'])
                self.assertTrue(res_play['playing'])
                self.assertEqual(
                    broker.effective_refresh_policy(broker._placed[wid])['effective_mode'], 'second',
                )

                # Visualizer off while playing -> event
                res_viz_off = broker.perform_widget_action(wid, 'mediaviz.toggle_visualizer', {})
                self.assertTrue(res_viz_off['ok'])
                self.assertFalse(res_viz_off['visualizer_on'])
                self.assertEqual(
                    broker.effective_refresh_policy(broker._placed[wid])['effective_mode'], 'event',
                )

                # Visualizer back on -> second
                res_viz_on = broker.perform_widget_action(wid, 'mediaviz.toggle_visualizer', {})
                self.assertTrue(res_viz_on['ok'])
                self.assertTrue(res_viz_on['visualizer_on'])
                self.assertEqual(
                    broker.effective_refresh_policy(broker._placed[wid])['effective_mode'], 'second',
                )

                # Next / Prev wrap cleanly
                res_next = broker.perform_widget_action(wid, 'mediaviz.next', {})
                self.assertTrue(res_next['ok'])
                self.assertEqual(res_next['track_index'], 1)

                res_prev = broker.perform_widget_action(wid, 'mediaviz.prev', {})
                self.assertTrue(res_prev['ok'])
                self.assertEqual(res_prev['track_index'], 0)

                # Shuffle toggle reorders queue deterministically
                res_shuf = broker.perform_widget_action(wid, 'mediaviz.toggle_shuffle', {})
                self.assertTrue(res_shuf['ok'])
                self.assertTrue(res_shuf['shuffle_on'])
                shuffled_first_up = broker._placed[wid].last_good_data['queue_rows'][0]['title']

                # Select track offset=1 plays the exact first up-next row
                res_sel = broker.perform_widget_action(wid, 'mediaviz.select_track', {'offset': 1})
                self.assertTrue(res_sel['ok'])
                self.assertEqual(broker._placed[wid].last_good_data['title'], shuffled_first_up)

                # Invalid track id fails cleanly
                res_bad = broker.perform_widget_action(wid, 'mediaviz.select_track', {'track_id': 'no-such-track'})
                self.assertFalse(res_bad['ok'])

                # Eligible for Lock Screen because PRIVATE_SOURCE is False and visibility == "both".
                lock_snap = broker.snapshot_for_lock_screen()
                self.assertEqual([c['widget_id'] for c in lock_snap['widgets']], [wid])
            finally:
                broker.shutdown()

    def test_procedural_bars_bounds_and_advancement(self) -> None:
        mod = self.plugin.module
        for density, expected_len in (('compact', 10), ('balanced', 16), ('dense', 24)):
            for style in ('wave', 'pulse', 'peak'):
                d0 = mod.resolve(None, {'bar_density': density, 'spectrum_style': style},
                                 {'playing': True, 'viz_tick': 10})
                d1 = mod.resolve(None, {'bar_density': density, 'spectrum_style': style},
                                 {'playing': True, 'viz_tick': 11})
                self.assertEqual(len(d0['bars']), expected_len)
                self.assertEqual(len(d1['bars']), expected_len)
                self.assertTrue(all(isinstance(b, int) and 4 <= b <= 100 for b in d0['bars']))
                self.assertTrue(all(isinstance(b, int) and 4 <= b <= 100 for b in d1['bars']))
                self.assertNotEqual(d0['bars'], d1['bars'], f'{density}/{style} should advance per tick')

                dp = mod.resolve(None, {'bar_density': density, 'spectrum_style': style},
                                 {'playing': False, 'viz_tick': 10})
                self.assertTrue(all(isinstance(b, int) and 4 <= b <= 18 for b in dp['bars']))

    def test_preview_safety_and_cached_mpris_hook(self) -> None:
        mod = self.plugin.module

        class _FakeBroker:
            is_preview = False
            _catalog_preview_state: dict[str, dict] = {}
            _mpris_cache = {
                'title': 'Cached Song',
                'artist': 'Cached Artist',
                'album': 'Cached Album',
                'playing': True,
                'progress': 55,
                'art_path': '',
            }

        live_state: dict = {}
        live_data = mod.resolve(_FakeBroker(), {}, live_state)
        self.assertEqual(live_data['source_mode'], 'mpris')
        self.assertEqual(live_data['title'], 'Cached Song')
        self.assertEqual(live_data['progress'], 55)
        self.assertEqual(mod.refresh_policy({}, live_state)['effective_mode'], 'second')

        preview_state = {'_preview': True}
        prev_data = mod.resolve(_FakeBroker(), {}, preview_state)
        self.assertEqual(prev_data['source_mode'], 'local')
        self.assertNotEqual(prev_data['title'], 'Cached Song')

        class _PreviewBroker(_FakeBroker):
            is_preview = True

        self.assertEqual(mod.resolve(_PreviewBroker(), {}, {})['source_mode'], 'local')

    def test_zero_background_threads(self) -> None:
        mod = self.plugin.module
        before = set(threading.enumerate())
        state: dict = {}
        for tick in range(5):
            state['viz_tick'] = tick
            mod.resolve(None, {'bar_density': 'dense', 'spectrum_style': 'peak'}, state)
        mod.on_action(None, 'mediaviz.play_pause', {}, {}, state)
        mod.on_action(None, 'mediaviz.next', {}, {}, state)
        mod.on_action(None, 'mediaviz.toggle_shuffle', {}, {}, state)
        mod.on_action(None, 'mediaviz.toggle_visualizer', {}, {}, state)
        after = set(threading.enumerate())
        self.assertEqual(before, after, 'Plugin must never spawn background threads')


if __name__ == '__main__':
    unittest.main()
