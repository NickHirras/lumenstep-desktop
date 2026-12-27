# SPDX-License-Identifier: GPL-2.0-or-later
"""Bundle tests for Weather & Forecast."""
from __future__ import annotations

import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

BUNDLE_DIR = Path(__file__).resolve().parent
DESKTOP_DIR = BUNDLE_DIR.parents[1]
if str(DESKTOP_DIR) not in sys.path:
    sys.path.insert(0, str(DESKTOP_DIR))

import testenv  # noqa: E402
testenv.isolate()

import widgets  # noqa: E402


class WeatherForecastBundleTest(unittest.TestCase):
    def setUp(self) -> None:
        self.manifest = json.loads((BUNDLE_DIR / 'widget.json').read_text(encoding='utf-8'))
        self.plugin = widgets.PLUGIN_REGISTRY.get('weather-forecast')
        self.assertIsNotNone(self.plugin)
        self.assertIsNotNone(self.plugin.module)

    def test_registration_and_metadata(self) -> None:
        self.assertEqual(self.manifest['id'], 'weather-forecast')
        self.assertEqual(self.manifest['category'], 'time_weather')
        self.assertEqual(self.manifest['source']['type'], 'weather.suite')
        self.assertEqual(self.manifest['sizes'], ['small', 'medium', 'large', 'wide'])
        self.assertEqual(self.manifest['preferred_size'], 'medium')
        self.assertEqual(self.manifest['visibility'], 'desktop')
        self.assertEqual(
            self.manifest['allowed_visibilities'], ['desktop', 'lock_screen', 'both'],
        )
        self.assertEqual(self.plugin.source_types, ('weather.suite',))
        self.assertEqual(self.plugin.action_prefixes, ('weather_suite.',))
        self.assertFalse(self.plugin.private_source)

    def test_16_cell_validation_and_pages(self) -> None:
        res = widgets.validate_widget_bundle(self.manifest)
        self.assertTrue(res['valid'], res.get('errors'))
        self.assertEqual(res['cell_count'], 16)
        self.assertLess(res['elapsed_ms'], 100.0)
        for sz in ('small', 'medium', 'large', 'wide'):
            for page_idx in range(3):
                solved = widgets.solve_widget_layout(
                    self.manifest, sz, self.manifest['sample'], state={'page': page_idx},
                )
                self.assertEqual(solved['errors'], [], f'{sz} page {page_idx}: {solved["errors"]}')

    def test_polled_refresh_policy(self) -> None:
        mod = self.plugin.module
        expected = {
            'mode': 'polled',
            'interval_seconds': 900,
            'coalesce_seconds': 300,
        }
        self.assertEqual(self.manifest['refresh'], expected)
        self.assertEqual(mod.REFRESH_POLICY, expected)
        pol = mod.refresh_policy({}, {})
        self.assertEqual(pol['mode'], 'polled')
        self.assertEqual(pol['interval_seconds'], 900)
        self.assertEqual(pol['coalesce_seconds'], 300)
        self.assertEqual(pol['effective_mode'], 'polled')

    def test_unit_conversion_across_now_hourly_and_5day(self) -> None:
        mod = self.plugin.module
        with mock.patch.object(mod.my_place, 'read_place', return_value=None):
            data_c = mod.resolve(None, {'units': 'celsius'}, {'active_city': 'San Francisco'})
            data_f = mod.resolve(None, {'units': 'fahrenheit'}, {'active_city': 'San Francisco'})

        self.assertEqual(data_c['unit'], '°C')
        self.assertFalse(data_c['is_fahrenheit'])
        self.assertEqual(data_f['unit'], '°F')
        self.assertTrue(data_f['is_fahrenheit'])

        # Now page values: 16°C -> 61°F, feels 15°C -> 59°F, H 18°C -> 64°F, L 11°C -> 52°F.
        self.assertEqual(data_c['temp_value'], 16)
        self.assertEqual(data_f['temp_value'], 61)
        self.assertEqual(data_c['feels_text'], 'Feels 15°')
        self.assertEqual(data_f['feels_text'], 'Feels 59°')
        self.assertEqual(data_c['high_low'], 'H 18°  L 11°')
        self.assertEqual(data_f['high_low'], 'H 64°  L 52°')
        self.assertIn('km/h', data_c['wind_text'])
        self.assertIn('mph', data_f['wind_text'])

        # Hourly sparkline values must convert point-by-point.
        expected_hourly_f = [round(v * 9.0 / 5.0 + 32.0) for v in data_c['hourly_temps']]
        self.assertEqual(data_f['hourly_temps'], expected_hourly_f)
        self.assertEqual(data_f['hourly_min'], min(expected_hourly_f) - 2)
        self.assertEqual(data_f['hourly_max'], max(expected_hourly_f) + 2)

        # 5-Day highs and lows must convert day-by-day.
        self.assertEqual(len(data_c['days_5']), 5)
        self.assertEqual(len(data_f['days_5']), 5)
        for day_c, day_f in zip(data_c['days_5'], data_f['days_5']):
            self.assertEqual(day_f['high'], round(day_c['high'] * 9.0 / 5.0 + 32.0))
            self.assertEqual(day_f['low'], round(day_c['low'] * 9.0 / 5.0 + 32.0))
            self.assertEqual(day_f['detail'], f"{day_f['high']}° {day_f['low']}°")

        # Sample manifest stays aligned with San Francisco °F resolved output.
        sample = self.manifest['sample']
        self.assertEqual(sample['temp_value'], data_f['temp_value'])
        self.assertEqual(sample['hourly_temps'], data_f['hourly_temps'])
        self.assertEqual(sample['hourly_delta'], data_f['hourly_delta'])
        self.assertEqual(
            [(d['high'], d['low']) for d in sample['days_5']],
            [(d['high'], d['low']) for d in data_f['days_5']],
        )

    def test_city_cycling_inline_switch_and_my_place(self) -> None:
        mod = self.plugin.module
        with mock.patch.object(mod.my_place, 'read_place', side_effect=OSError('unavailable')):
            fallback = mod.resolve(None, {'units': 'celsius'}, {})
            self.assertEqual(fallback['location'], 'San Francisco')

        with mock.patch.object(mod.my_place, 'read_place', return_value={'name': 'Lisbon'}):
            default_data = mod.resolve(None, {'units': 'celsius'}, {})
            self.assertEqual(default_data['location'], 'Lisbon')
            state: dict[str, object] = {}
            res_next = mod.on_action(None, 'weather_suite.next_city', {}, {}, state)
            self.assertTrue(res_next['ok'])
            self.assertEqual(res_next['city'], 'San Francisco')

            res_sel = mod.on_action(None, 'weather_suite.select_city', {'index': 2}, {}, state)
            self.assertTrue(res_sel['ok'])
            self.assertEqual(res_sel['city'], 'New York')

            res_bad = mod.on_action(None, 'weather_suite.set_city', {'text': '!!!'}, {}, state)
            self.assertFalse(res_bad['ok'])

            res_custom = mod.on_action(None, 'weather_suite.set_city', {'text': 'chicago'}, {}, state)
            self.assertTrue(res_custom['ok'])
            self.assertEqual(res_custom['city'], 'Chicago')
            self.assertTrue(res_custom['added'])
            # Deterministic offline profile across repeated resolves.
            p1 = mod.resolve(None, {'units': 'fahrenheit'}, state)
            p2 = mod.resolve(None, {'units': 'fahrenheit'}, state)
            self.assertEqual(p1['temp_value'], p2['temp_value'])
            self.assertEqual(p1['hourly_temps'], p2['hourly_temps'])

    def test_broker_actions_and_lock_screen_eligibility(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            broker = widgets.WidgetBroker(
                widgets_dir=root / 'widgets', runtime_dir=root / 'run', personal=False,
            )
            try:
                with mock.patch.object(self.plugin.module.my_place, 'read_place', return_value=None):
                    inst = broker.install_widget(
                        self.manifest,
                        size='medium',
                        visibility='both',
                        settings={'units': 'fahrenheit'},
                    )
                    self.assertTrue(inst['ok'], inst)
                    wid = inst['widget_id']
                    placed = broker._placed[wid]
                    self.assertEqual(
                        broker.effective_refresh_policy(placed)['effective_mode'], 'polled',
                    )
                    self.assertEqual(
                        broker.effective_refresh_policy(placed)['interval_seconds'], 900,
                    )

                    res_tog = broker.perform_widget_action(wid, 'weather_suite.toggle_units', {})
                    self.assertTrue(res_tog['ok'])
                    self.assertEqual(res_tog['units'], 'celsius')
                    self.assertFalse(res_tog['is_fahrenheit'])

                    res_tog2 = broker.perform_widget_action(wid, 'weather_suite.toggle_units', {})
                    self.assertTrue(res_tog2['ok'])
                    self.assertEqual(res_tog2['units'], 'fahrenheit')

                    res_nxt = broker.perform_widget_action(wid, 'weather_suite.next_city', {})
                    self.assertTrue(res_nxt['ok'])
                    self.assertEqual(res_nxt['city'], 'New York')

                    res_set = broker.perform_widget_action(wid, 'weather_suite.set_city', {'text': 'Tokyo'})
                    self.assertTrue(res_set['ok'])
                    self.assertEqual(res_set['city'], 'Tokyo')

                    # Eligible for Lock Screen because PRIVATE_SOURCE is False.
                    lock_snap = broker.snapshot_for_lock_screen()
                    self.assertEqual([c['widget_id'] for c in lock_snap['widgets']], [wid])
            finally:
                broker.shutdown()


if __name__ == '__main__':
    unittest.main()
