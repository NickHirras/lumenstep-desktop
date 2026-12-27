# SPDX-License-Identifier: GPL-2.0-or-later
"""Bundle tests for At a Glance (Desktop & Lock Screen widget)."""
from __future__ import annotations

import json
from pathlib import Path
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import MagicMock, patch

BUNDLE_DIR = Path(__file__).resolve().parent
DESKTOP_DIR = BUNDLE_DIR.parents[1]
if str(DESKTOP_DIR) not in sys.path:
    sys.path.insert(0, str(DESKTOP_DIR))

import testenv  # noqa: E402
testenv.isolate()

import clock_format  # noqa: E402
import widgets  # noqa: E402


class AtAGlanceBundleTest(unittest.TestCase):
    def setUp(self) -> None:
        self.manifest = json.loads((BUNDLE_DIR / 'widget.json').read_text(encoding='utf-8'))
        self.plugin = widgets.PLUGIN_REGISTRY.get('at-a-glance')
        self.assertIsNotNone(self.plugin)
        self.assertIsNotNone(self.plugin.module)

    def test_registration_metadata_and_privacy_contract(self) -> None:
        mod = self.plugin.module
        self.assertEqual(self.manifest['widget'], 1)
        self.assertEqual(self.manifest['id'], 'at-a-glance')
        self.assertEqual(self.manifest['name'], 'At a Glance')
        self.assertEqual(self.manifest['category'], 'productivity')
        self.assertEqual(self.manifest['order'], 3)
        self.assertEqual(self.manifest['sizes'], ['small', 'medium', 'large', 'wide'])
        self.assertEqual(self.manifest['preferred_size'], 'wide')
        self.assertEqual(self.manifest['visibility'], 'both')
        self.assertEqual(self.manifest['allowed_visibilities'], ['desktop', 'lock_screen', 'both'])
        self.assertEqual(self.manifest['refresh'], {'mode': 'minute'})
        self.assertEqual(self.manifest['source'], {'type': 'glance.summary'})
        self.assertEqual(self.manifest['grants'], {})

        self.assertEqual(mod.SOURCE_TYPES, ('glance.summary',))
        self.assertEqual(mod.ACTION_PREFIXES, ('glance.',))
        self.assertIs(mod.PRIVATE_SOURCE, False)
        self.assertFalse(self.plugin.private_source)
        self.assertNotIn('glance.summary', widgets.PLUGIN_REGISTRY.private_sources())
        self.assertIn('glance.summary', mod.READS)
        self.assertIn('glance.summary', mod.WAKES)
        self.assertEqual(mod.refresh_policy({}, {}), {'mode': 'minute', 'effective_mode': 'minute'})
        self.assertEqual(widgets.secret_settings(self.manifest), {})

    def test_16_cell_validation_and_pages(self) -> None:
        res = widgets.validate_widget_bundle(self.manifest)
        self.assertTrue(res['valid'], res.get('errors'))
        self.assertEqual(res['cell_count'], 16)
        self.assertLess(res['elapsed_ms'], 100.0)
        for sz in ('small', 'medium', 'large', 'wide'):
            for page_idx in range(2):
                solved = widgets.solve_widget_layout(
                    self.manifest, sz, self.manifest['sample'], state={'page': page_idx},
                )
                self.assertEqual(solved['errors'], [], f'{sz} page {page_idx}: {solved["errors"]}')

    def test_scope_actions_sync_real_broker_and_lock_screen(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            broker = widgets.WidgetBroker(
                widgets_dir=root / 'widgets', runtime_dir=root / 'run', personal=False,
            )
            try:
                inst = broker.install_widget(self.manifest, size='wide', visibility='both')
                self.assertTrue(inst['ok'], inst)
                wid = inst['widget_id']
                placed = broker._placed[wid]
                self.assertEqual(placed.visibility, 'both')

                # Default 'both' appears on Lock Screen.
                snap = broker.snapshot_for_lock_screen()
                self.assertEqual([c['widget_id'] for c in snap['widgets']], [wid])

                # Invalid scope rejected cleanly.
                bad = broker.perform_widget_action(wid, 'glance.set_scope', {'scope': 'invalid'})
                self.assertFalse(bad['ok'])
                self.assertEqual(placed.visibility, 'both')

                # Switch to desktop -> synced & excluded from Lock Screen.
                r_desk = broker.perform_widget_action(wid, 'glance.set_scope', {'scope': 'desktop'})
                self.assertTrue(r_desk['ok'])
                self.assertTrue(r_desk['synced_placed'])
                self.assertEqual(placed.state['visibility_scope'], 'desktop')
                self.assertEqual(placed.visibility, 'desktop')
                self.assertEqual(broker.snapshot_for_lock_screen()['widgets'], [])

                # Switch to lock_screen -> synced & included on Lock Screen.
                r_lock = broker.perform_widget_action(wid, 'glance.set_scope', {'scope': 'lock_screen'})
                self.assertTrue(r_lock['ok'])
                self.assertEqual(placed.visibility, 'lock_screen')
                self.assertEqual(r_lock['scope_label'], 'Lock Screen')
                self.assertEqual([c['widget_id'] for c in broker.snapshot_for_lock_screen()['widgets']], [wid])

                # Cycle: lock_screen -> desktop -> both.
                c1 = broker.perform_widget_action(wid, 'glance.cycle_scope', {})
                self.assertEqual(c1['visibility_scope'], 'desktop')
                self.assertEqual(placed.visibility, 'desktop')
                c2 = broker.perform_widget_action(wid, 'glance.cycle_scope', {})
                self.assertEqual(c2['visibility_scope'], 'both')
                self.assertEqual(placed.visibility, 'both')
                self.assertEqual(c2['scope_label'], 'Desktop & Lock')
            finally:
                broker.shutdown()

    def test_scope_actions_sync_mock_broker_persists_when_personal(self) -> None:
        mod = self.plugin.module
        state: dict[str, object] = {}
        placed = SimpleNamespace(state=state, visibility='both')
        save_mock = MagicMock()
        write_lock_mock = MagicMock()
        broker = SimpleNamespace(
            _placed={'w-1': placed},
            personal=True,
            _save_persisted=save_mock,
            is_locked=lambda: True,
            _write_lock_screen_snapshot=write_lock_mock,
        )

        res = mod.on_action(broker, 'glance.set_scope', {'scope': 'lock_screen'}, {}, state)
        self.assertTrue(res['ok'])
        self.assertTrue(res['synced_placed'])
        self.assertEqual(state['visibility_scope'], 'lock_screen')
        self.assertEqual(placed.visibility, 'lock_screen')
        save_mock.assert_called_once()
        write_lock_mock.assert_called_once()

    def test_preview_scope_and_privacy_without_placed_widget(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            broker = widgets.WidgetBroker(
                widgets_dir=root / 'widgets', runtime_dir=root / 'run', personal=False,
            )
            try:
                res = broker.perform_widget_action('__preview__:at-a-glance', 'glance.set_scope', {'scope': 'lock_screen'})
                self.assertTrue(res['ok'])
                self.assertFalse(res['synced_placed'])
                preview_state = broker._catalog_preview_state['at-a-glance']
                self.assertEqual(preview_state['visibility_scope'], 'lock_screen')

                tog = broker.perform_widget_action('__preview__:at-a-glance', 'glance.toggle_lock_privacy', {})
                self.assertTrue(tog['ok'])
                self.assertTrue(tog['lock_privacy'])
                self.assertTrue(preview_state['lock_privacy'])
            finally:
                broker.shutdown()

    def test_lock_screen_privacy_compaction(self) -> None:
        mod = self.plugin.module
        # Default 'both' + privacy off shows full details.
        full = mod.resolve(None, {'lock_privacy': 'off', 'time_format': '24h'}, {'visibility_scope': 'both'})
        self.assertTrue(full['show_details'])
        self.assertFalse(full['privacy_redacted'])
        self.assertEqual(len(full['glance_rows']), 3)
        self.assertEqual(full['scope_badge'], 'Desktop & Lock')

        # Privacy on with Lock Screen / Both redacts extra context lines.
        compact_state = {'visibility_scope': 'lock_screen', 'lock_privacy': True}
        compact = mod.resolve(None, {'time_format': '24h'}, compact_state)
        self.assertFalse(compact['show_details'])
        self.assertTrue(compact['privacy_redacted'])
        self.assertEqual(compact['glance_rows'], [])
        self.assertEqual(compact['schedule_line'], 'Hidden on Lock Screen')
        self.assertEqual(compact['focus_cue'], 'Compact privacy active')
        self.assertEqual(compact['scope_badge'], 'Lock Screen')

        solved_large = widgets.solve_widget_layout(self.manifest, 'large', compact, state=compact_state)
        self.assertEqual(solved_large['errors'], [])

        # Desktop Only keeps desktop lines visible while noting Lock compaction.
        desktop_compact = mod.resolve(None, {}, {'visibility_scope': 'desktop', 'lock_privacy': True})
        self.assertTrue(desktop_compact['show_details'])
        self.assertFalse(desktop_compact['privacy_redacted'])
        self.assertEqual(desktop_compact['privacy_status'], 'Compact when locked')
        self.assertEqual(desktop_compact['scope_badge'], 'Desktop Only')

    def test_offline_power_supply_and_fallbacks(self) -> None:
        mod = self.plugin.module
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            # Missing directory -> deterministic offline fallback.
            fallback = mod._read_power_status(root / 'missing')
            self.assertEqual(fallback['battery_pct'], 84)
            self.assertTrue(fallback['has_battery'])
            self.assertEqual(fallback['battery_line'], '84% · Power nominal')

            # Discharging battery.
            bat = root / 'BAT0'
            bat.mkdir()
            (bat / 'capacity').write_text('67\n', encoding='ascii')
            (bat / 'status').write_text('Discharging\n', encoding='ascii')
            discharging = mod._read_power_status(root)
            self.assertEqual(discharging['battery_pct'], 67)
            self.assertEqual(discharging['battery_fraction'], 0.67)
            self.assertEqual(discharging['battery_line'], '67% · On battery')

            # Full battery.
            (bat / 'capacity').write_text('100\n', encoding='ascii')
            (bat / 'status').write_text('Full\n', encoding='ascii')
            full = mod._read_power_status(root)
            self.assertEqual(full['battery_line'], '100% · Fully charged')

            # AC-only system (no BAT*).
            ac_root = root / 'ac_only'
            ac = ac_root / 'AC'
            ac.mkdir(parents=True)
            (ac / 'online').write_text('1\n', encoding='ascii')
            ac_only = mod._read_power_status(ac_root)
            self.assertFalse(ac_only['has_battery'])
            self.assertIsNone(ac_only['battery_pct'])
            self.assertEqual(ac_only['battery_line'], 'AC power · Connected')

        with patch.object(mod, 'POWER_SUPPLY_DIR', Path('/nonexistent-power-supply-test')):
            data_c = mod.resolve(None, {'city': 'London', 'temp_units': 'celsius', 'time_format': '24h'}, {})
            data_f = mod.resolve(None, {'city': 'Customville', 'temp_units': 'fahrenheit', 'time_format': '12h'}, {})
        self.assertTrue(data_c['temp_label'].endswith('°C'))
        self.assertEqual(data_c['city'], 'London')
        self.assertEqual(data_c['battery_line'], '84% · Power nominal')
        self.assertNotIn('AM', data_c['clock_time'])
        self.assertNotIn('PM', data_c['clock_time'])
        self.assertIsNotNone(clock_format.parse_time(data_c['clock_time']))

        self.assertTrue(data_f['temp_label'].endswith('°F'))
        self.assertEqual(data_f['city'], 'Customville')
        self.assertTrue(data_f['clock_time'].endswith(('AM', 'PM')))

        for payload in (data_c, data_f):
            flags = [
                payload['weather_is_sun'],
                payload['weather_is_moon'],
                payload['weather_is_cloud'],
                payload['weather_is_drop'],
            ]
            self.assertEqual(sum(bool(x) for x in flags), 1)
            self.assertTrue(payload[f'weather_is_{payload["weather_icon"]}'])


if __name__ == '__main__':
    unittest.main()
