# SPDX-License-Identifier: GPL-2.0-or-later
"""Bundle tests for the Desktop-only Screen Time widget."""
from __future__ import annotations

import json
from pathlib import Path
import sys
import tempfile
import threading
from types import SimpleNamespace
import unittest

BUNDLE_DIR = Path(__file__).resolve().parent
DESKTOP_DIR = BUNDLE_DIR.parents[1]
if str(DESKTOP_DIR) not in sys.path:
    sys.path.insert(0, str(DESKTOP_DIR))

import testenv  # noqa: E402
testenv.isolate()

import widgets  # noqa: E402


class ScreenTimeBundleTest(unittest.TestCase):
    def setUp(self) -> None:
        self.manifest = json.loads((BUNDLE_DIR / 'widget.json').read_text(encoding='utf-8'))
        self.plugin = widgets.PLUGIN_REGISTRY.get('screen-time')
        self.assertIsNotNone(self.plugin)
        self.assertIsNotNone(self.plugin.module)
        self.mod = self.plugin.module

    def test_registration_privacy_and_layout(self) -> None:
        self.assertEqual(self.plugin.category, 'productivity')
        self.assertEqual(self.plugin.order, 15)
        self.assertEqual(self.plugin.source_types, ('usage.screen_time',))
        self.assertEqual(self.plugin.action_prefixes, ('screentime.',))
        self.assertTrue(self.mod.PRIVATE_SOURCE)
        self.assertTrue(self.plugin.private_source)
        self.assertIn('usage.screen_time', widgets.PLUGIN_REGISTRY.private_sources())
        self.assertEqual(self.manifest['visibility'], 'desktop')
        self.assertEqual(self.manifest['allowed_visibilities'], ['desktop'])

        pol = self.mod.refresh_policy({}, {})
        self.assertEqual(pol['mode'], 'adaptive')
        self.assertEqual(pol['base'], 'event')
        self.assertEqual(pol['active'], 'polled')
        self.assertEqual(pol['effective_mode'], 'event')
        self.assertEqual(pol['interval_seconds'], 300)
        self.assertEqual(pol['coalesce_seconds'], 120)
        self.assertGreaterEqual(pol['interval_seconds'], widgets.POLLED_SECONDS_MIN)
        pol_active = self.mod.refresh_policy({}, {'_live_app_focused': True})
        self.assertEqual(pol_active['effective_mode'], 'polled')
        self.assertEqual(pol_active['interval_seconds'], 300)
        self.assertEqual(pol_active['coalesce_seconds'], 120)

        res = widgets.validate_widget_bundle(self.manifest)
        self.assertTrue(res['valid'], res.get('errors'))
        self.assertEqual(res['cell_count'], 16)
        self.assertLess(res['elapsed_ms'], 100.0)
        for sz in ('small', 'medium', 'large'):
            for page_idx in range(3):
                solved = widgets.solve_widget_layout(
                    self.manifest, sz, self.manifest['sample'], state={'page': page_idx},
                )
                self.assertEqual(solved['errors'], [], f'{sz} page {page_idx}: {solved["errors"]}')

    def test_lock_screen_rejection(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            broker = widgets.WidgetBroker(
                widgets_dir=root / 'widgets', runtime_dir=root / 'run', personal=False,
            )
            try:
                bad_lock = broker.install_widget(self.manifest, size='medium', visibility='lock_screen')
                self.assertFalse(bad_lock['ok'])
                bad_both = broker.install_widget(self.manifest, size='medium', visibility='both')
                self.assertFalse(bad_both['ok'])

                ok_desktop = broker.install_widget(self.manifest, size='medium', visibility='desktop')
                self.assertTrue(ok_desktop['ok'], ok_desktop)
                lock_snap = broker.snapshot_for_lock_screen()
                self.assertEqual(lock_snap['widgets'], [])
            finally:
                broker.shutdown()

    def test_range_switching_focus_logging_goal_and_reset(self) -> None:
        state: dict[str, object] = {}
        data0 = self.mod.resolve(None, {}, state)
        self.assertEqual(data0['range_label'], 'Today')
        self.assertEqual(data0['active_time_text'], '4h 18m')
        self.assertEqual(data0['goal_hours'], 6)
        self.assertAlmostEqual(data0['goal_fraction'], 258 / 360, places=3)
        self.assertEqual(data0['streak_days'], 5)

        # Cycle range: Today -> Yesterday -> 7-Day -> Today
        r1 = self.mod.on_action(None, 'screentime.cycle_range', {}, {}, state)
        self.assertEqual(r1['range_label'], 'Yesterday')
        d_yday = self.mod.resolve(None, {}, state)
        self.assertEqual(d_yday['range_label'], 'Yesterday')
        self.assertEqual(d_yday['active_time_text'], '5h 12m')
        self.assertEqual(d_yday['top_apps_rows_compact'][0]['title'], 'Browser')

        r2 = self.mod.on_action(None, 'screentime.cycle_range', {}, {}, state)
        self.assertEqual(r2['range_label'], '7-Day')
        d_week = self.mod.resolve(None, {}, state)
        self.assertEqual(d_week['range_label'], '7-Day')
        self.assertEqual(d_week['active_time_text'], '5h 02m')

        r3 = self.mod.on_action(None, 'screentime.cycle_range', {}, {}, state)
        self.assertEqual(r3['range_label'], 'Today')

        # Log +15m focus twice: active time grows +30m, streak extends once (5 -> 6).
        f1 = self.mod.on_action(None, 'screentime.log_focus', {}, {}, state)
        self.assertTrue(f1['ok'])
        self.assertEqual(f1['today_minutes'], 273)
        self.assertEqual(f1['today_focus_minutes'], 105)
        self.assertEqual(f1['streak_days'], 6)
        self.assertEqual(f1['focus_sessions_today'], 3)

        f2 = self.mod.on_action(None, 'screentime.log_focus', {}, {}, state)
        self.assertEqual(f2['today_minutes'], 288)
        self.assertEqual(f2['today_focus_minutes'], 120)
        self.assertEqual(f2['streak_days'], 6)
        self.assertEqual(f2['focus_sessions_today'], 4)

        d_after = self.mod.resolve(None, {}, state)
        self.assertEqual(d_after['active_time_text'], '4h 48m')
        self.assertEqual(d_after['focus_time_text'], '2h')
        self.assertEqual(d_after['streak_text'], '6-day focus streak')
        self.assertAlmostEqual(d_after['goal_fraction'], 288 / 360, places=3)

        # Cycle goal: 6h -> 8h -> 4h -> 6h
        g1 = self.mod.on_action(None, 'screentime.cycle_goal', {}, {}, state)
        self.assertEqual(g1['goal_hours'], 8)
        self.assertAlmostEqual(self.mod.resolve(None, {}, state)['goal_fraction'], 288 / 480, places=3)

        g2 = self.mod.on_action(None, 'screentime.cycle_goal', {}, {}, state)
        self.assertEqual(g2['goal_hours'], 4)
        d_4h = self.mod.resolve(None, {}, state)
        self.assertTrue(d_4h['goal_met'])
        self.assertEqual(d_4h['goal_fraction'], 1.0)
        self.assertIn('Goal met', d_4h['goal_status_text'])

        g3 = self.mod.on_action(None, 'screentime.cycle_goal', {}, {}, state)
        self.assertEqual(g3['goal_hours'], 6)

        # Reset today clears today totals and rolls back today's streak extension only.
        rst = self.mod.on_action(None, 'screentime.reset_today', {}, {}, state)
        self.assertTrue(rst['ok'])
        self.assertEqual(rst['today_minutes'], 0)
        self.assertEqual(rst['streak_days'], 5)
        d_rst = self.mod.resolve(None, {}, state)
        self.assertEqual(d_rst['active_time_text'], '0m')
        self.assertEqual(d_rst['goal_fraction'], 0.0)
        self.assertEqual(d_rst['top_apps_rows'], [])
        self.assertEqual(d_rst['top_apps_values'], [])

    def test_top_apps_ordering_matches_sparkline_bars(self) -> None:
        state: dict[str, object] = {}
        for _ in range(3):
            data = self.mod.resolve(None, {}, state)
            vals = data['top_apps_values']
            self.assertGreater(len(vals), 1)
            self.assertEqual(vals, sorted(vals, reverse=True))
            self.assertEqual(len(vals), len(data['top_apps_rows']))
            self.mod.on_action(None, 'screentime.cycle_range', {}, {}, state)

        # Logging enough focus lifts "Focus" above smaller apps in both bars and list.
        for _ in range(2):
            self.mod.on_action(None, 'screentime.log_focus', {}, {}, state)
        data = self.mod.resolve(None, {}, state)
        vals = data['top_apps_values']
        self.assertEqual(vals, sorted(vals, reverse=True))
        titles = [row['title'] for row in data['top_apps_rows_compact']]
        self.assertIn('Focus', titles)
        self.assertLess(titles.index('Focus'), titles.index('Mail'))
        self.assertTrue(data['top_apps_rows'][0]['title'].startswith(f"{titles[0]} · "))

    def test_isolated_json_persistence_and_preview_safety(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            expected_path = root / '.local' / 'state' / 'lumenstep' / 'widgets' / 'screen-time.json'
            broker = SimpleNamespace(home_dir=root, personal=False, is_preview=False, _catalog_preview_state={})

            # Live write under isolated broker.home_dir
            live_state: dict[str, object] = {}
            self.mod.on_action(broker, 'screentime.log_focus', {}, {}, live_state)
            self.mod.on_action(broker, 'screentime.cycle_goal', {}, {}, live_state)
            self.assertTrue(expected_path.is_file())
            payload = json.loads(expected_path.read_text(encoding='utf-8'))
            self.assertEqual(payload['today_minutes'], 273)
            self.assertEqual(payload['goal_hours'], 8)
            self.assertEqual(payload['streak_days'], 6)

            # Fresh state reloads persisted values from disk.
            reloaded = self.mod.resolve(broker, {}, {})
            self.assertEqual(reloaded['active_minutes'], 273)
            self.assertEqual(reloaded['goal_hours'], 8)
            self.assertEqual(reloaded['streak_days'], 6)

            # Preview guards block disk writes under all preview flags.
            snap_bytes = expected_path.read_bytes()
            self.mod.on_action(broker, 'screentime.reset_today', {}, {}, {'_preview': True})
            self.assertEqual(expected_path.read_bytes(), snap_bytes)

            preview_broker = SimpleNamespace(home_dir=root, personal=False, is_preview=True, _catalog_preview_state={})
            self.mod.on_action(preview_broker, 'screentime.reset_today', {}, {}, {})
            self.assertEqual(expected_path.read_bytes(), snap_bytes)

            catalog_state: dict[str, object] = {}
            cat_broker = SimpleNamespace(
                home_dir=root, personal=False, is_preview=False, _catalog_preview_state={'screen-time': catalog_state},
            )
            self.mod.on_action(cat_broker, 'screentime.reset_today', {}, {}, catalog_state)
            self.assertEqual(expected_path.read_bytes(), snap_bytes)

            # Explicit _store_path works for isolated unit tests even with broker=None.
            explicit_path = root / 'explicit.json'
            self.mod.on_action(None, 'screentime.log_focus', {}, {}, {'_store_path': str(explicit_path)})
            self.assertTrue(explicit_path.is_file())
            explicit_data = json.loads(explicit_path.read_text(encoding='utf-8'))
            self.assertEqual(explicit_data['today_minutes'], 273)

    def test_no_background_threads_spawned(self) -> None:
        before = {t.ident for t in threading.enumerate()}
        state: dict[str, object] = {}
        self.mod.resolve(None, {}, state)
        self.mod.on_action(None, 'screentime.cycle_range', {}, {}, state)
        self.mod.on_action(None, 'screentime.log_focus', {}, {}, state)
        self.mod.on_action(None, 'screentime.cycle_goal', {}, {}, state)
        self.mod.on_action(None, 'screentime.reset_today', {}, {}, state)
        after = {t.ident for t in threading.enumerate()}
        self.assertEqual(before, after)

        source_text = (BUNDLE_DIR / 'plugin.py').read_text(encoding='utf-8')
        for forbidden in ('threading', 'timeout_add', 'time.sleep', 'Timer('):
            self.assertNotIn(forbidden, source_text)


if __name__ == '__main__':
    unittest.main()
