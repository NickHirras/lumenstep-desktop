# SPDX-License-Identifier: GPL-2.0-or-later
"""Bundle tests for Stocks & Finance."""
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


class StocksFinanceBundleTest(unittest.TestCase):
    def setUp(self) -> None:
        self.manifest = json.loads((BUNDLE_DIR / 'widget.json').read_text(encoding='utf-8'))
        self.plugin = widgets.PLUGIN_REGISTRY.get('stocks-finance')
        self.assertIsNotNone(self.plugin)
        self.assertIsNotNone(self.plugin.module)

    def test_registration_and_metadata(self) -> None:
        self.assertEqual(self.manifest['id'], 'stocks-finance')
        self.assertEqual(self.manifest['name'], 'Stocks & Finance')
        self.assertEqual(self.manifest['category'], 'utilities_ai')
        self.assertEqual(self.manifest['order'], 17)
        self.assertEqual(self.manifest['sizes'], ['small', 'medium', 'large'])
        self.assertEqual(self.manifest['preferred_size'], 'large')
        self.assertEqual(self.manifest['source']['type'], 'finance.stocks')
        self.assertFalse(self.plugin.private_source)
        self.assertEqual(self.plugin.source_types, ('finance.stocks',))
        self.assertEqual(self.plugin.action_prefixes, ('stocks.',))
        self.assertIn('finance.stocks', widgets.PLUGIN_REGISTRY.source_types())
        self.assertNotIn('finance.stocks', widgets.PLUGIN_REGISTRY.private_sources())

    def test_16_cell_validation_and_pages(self) -> None:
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

    def test_polled_refresh_policy_and_zero_threads(self) -> None:
        mod = self.plugin.module
        self.assertEqual(mod.REFRESH_POLICY, {
            'mode': 'polled',
            'interval_seconds': 300,
            'coalesce_seconds': 120,
        })
        pol = mod.refresh_policy({}, {})
        self.assertEqual(pol['mode'], 'polled')
        self.assertEqual(pol['interval_seconds'], 300)
        self.assertEqual(pol['coalesce_seconds'], 120)
        self.assertEqual(pol['effective_mode'], 'polled')

        before_threads = {t.ident for t in threading.enumerate()}
        state: dict[str, object] = {}
        data = mod.resolve(None, {}, state)
        self.assertEqual(data['focus_symbol'], 'AAPL')
        mod.on_action(None, 'stocks.next_ticker', {}, {}, state)
        mod.on_action(None, 'stocks.cycle_range', {}, {}, state)
        after_threads = {t.ident for t in threading.enumerate()}
        self.assertEqual(before_threads, after_threads)

        source_text = (BUNDLE_DIR / 'plugin.py').read_text(encoding='utf-8')
        for forbidden in ('threading.Timer', 'threading.Thread', 'GLib.timeout_add', 'time.sleep'):
            self.assertNotIn(forbidden, source_text)

    def test_sample_matches_resolved_default(self) -> None:
        mod = self.plugin.module
        resolved = mod.resolve(None, {}, {})
        sample = self.manifest['sample']
        for key in (
            'active_range', 'range_short_label', 'focus_symbol', 'focus_price', 'focus_price_compact',
            'focus_delta', 'focus_delta_short', 'focus_hl_line', 'edit_feedback',
            'focus_series', 'watchlist_rows', 'watchlist_rows_compact',
            'focus_is_up', 'focus_is_down', 'focus_area_up', 'focus_area_down',
        ):
            self.assertEqual(sample[key], resolved[key], f'sample mismatch on {key}')

    def test_actions_range_stepping_editing_and_lock_screen(self) -> None:
        mod = self.plugin.module
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            broker = widgets.WidgetBroker(
                widgets_dir=root / 'widgets', runtime_dir=root / 'run', personal=False,
            )
            try:
                inst = broker.install_widget(self.manifest, size='large', visibility='both')
                self.assertTrue(inst['ok'], inst)
                wid = inst['widget_id']

                pol = broker.effective_refresh_policy(broker._placed[wid])
                self.assertEqual(pol['mode'], 'polled')
                self.assertEqual(pol['interval_seconds'], 300)
                self.assertEqual(pol['coalesce_seconds'], 120)

                # Initial focus is AAPL (positive 1D).
                d_1d = mod.resolve(broker, {}, broker._placed[wid].state)
                self.assertEqual(d_1d['focus_symbol'], 'AAPL')
                self.assertEqual(d_1d['active_range'], '1D')
                self.assertTrue(d_1d['focus_is_up'])
                self.assertEqual(d_1d['focus_delta_tone'], 'success')

                # Switching 1D -> 1W -> 1M updates sparkline series and delta tone.
                res_1w = broker.perform_widget_action(wid, 'stocks.cycle_range', {})
                self.assertEqual(res_1w, {'ok': True, 'range': '1W'})
                d_1w = mod.resolve(broker, {}, broker._placed[wid].state)
                self.assertNotEqual(d_1w['focus_series'], d_1d['focus_series'])
                self.assertNotEqual(d_1w['focus_delta'], d_1d['focus_delta'])

                res_1m = broker.perform_widget_action(wid, 'stocks.cycle_range', {})
                self.assertEqual(res_1m, {'ok': True, 'range': '1M'})
                d_1m = mod.resolve(broker, {}, broker._placed[wid].state)
                self.assertNotEqual(d_1m['focus_series'], d_1w['focus_series'])
                self.assertTrue(d_1m['focus_is_down'])
                self.assertEqual(d_1m['focus_delta_tone'], 'danger')

                res_back = broker.perform_widget_action(wid, 'stocks.cycle_range', {})
                self.assertEqual(res_back, {'ok': True, 'range': '1D'})

                # Ticker stepping wraps forward and backward.
                res_nxt = broker.perform_widget_action(wid, 'stocks.next_ticker', {})
                self.assertTrue(res_nxt['ok'])
                self.assertEqual(res_nxt['symbol'], 'GOOGL')
                d_googl = mod.resolve(broker, {}, broker._placed[wid].state)
                self.assertTrue(d_googl['focus_is_down'])
                self.assertEqual(d_googl['focus_delta_tone'], 'danger')

                res_prv = broker.perform_widget_action(wid, 'stocks.prev_ticker', {})
                self.assertEqual(res_prv['symbol'], 'AAPL')
                res_wrap = broker.perform_widget_action(wid, 'stocks.prev_ticker', {})
                self.assertEqual(res_wrap['symbol'], 'BTC')

                # Invalid symbol validation (format, unknown, duplicate).
                self.assertFalse(broker.perform_widget_action(wid, 'stocks.add_ticker', {'text': ''})['ok'])
                self.assertFalse(broker.perform_widget_action(wid, 'stocks.add_ticker', {'text': 'BAD!@#'})['ok'])
                self.assertFalse(broker.perform_widget_action(wid, 'stocks.add_ticker', {'text': 'TOOLONG'})['ok'])
                self.assertFalse(broker.perform_widget_action(wid, 'stocks.add_ticker', {'text': 'ZZZZ'})['ok'])
                self.assertFalse(broker.perform_widget_action(wid, 'stocks.add_ticker', {'text': 'aapl'})['ok'])

                # Adding valid symbol focuses it and persists in watchlist.
                res_add = broker.perform_widget_action(wid, 'stocks.add_ticker', {'text': '$tsla'})
                self.assertTrue(res_add['ok'], res_add)
                self.assertEqual(res_add['symbol'], 'TSLA')
                d_tsla = mod.resolve(broker, {}, broker._placed[wid].state)
                self.assertEqual(d_tsla['focus_symbol'], 'TSLA')
                self.assertIn('TSLA', d_tsla['watchlist'])

                # Removing by symbol and removing focused ticker.
                res_rm = broker.perform_widget_action(wid, 'stocks.remove_ticker', {'symbol': 'googl'})
                self.assertTrue(res_rm['ok'])
                self.assertNotIn('GOOGL', res_rm['watchlist'])
                res_rm_missing = broker.perform_widget_action(wid, 'stocks.remove_ticker', {'symbol': 'GOOGL'})
                self.assertFalse(res_rm_missing['ok'])

                # Removing all tickers cleanly reaches empty fallback state.
                while mod.resolve(broker, {}, broker._placed[wid].state)['watchlist']:
                    self.assertTrue(broker.perform_widget_action(wid, 'stocks.remove_ticker', {})['ok'])
                d_empty = mod.resolve(broker, {}, broker._placed[wid].state)
                self.assertTrue(d_empty['no_focus'])
                self.assertFalse(broker.perform_widget_action(wid, 'stocks.next_ticker', {})['ok'])
                self.assertFalse(broker.perform_widget_action(wid, 'stocks.prev_ticker', {})['ok'])

                # Reset restores defaults and initial range.
                res_rst = broker.perform_widget_action(wid, 'stocks.reset_watchlist', {})
                self.assertTrue(res_rst['ok'])
                self.assertEqual(res_rst['watchlist'], ['AAPL', 'GOOGL', 'MSFT', 'NVDA', 'BTC'])
                self.assertEqual(res_rst['range'], '1D')

                # Eligible for Lock Screen because PRIVATE_SOURCE is False.
                lock_snap = broker.snapshot_for_lock_screen()
                self.assertEqual([c['widget_id'] for c in lock_snap['widgets']], [wid])
            finally:
                broker.shutdown()


if __name__ == '__main__':
    unittest.main()
