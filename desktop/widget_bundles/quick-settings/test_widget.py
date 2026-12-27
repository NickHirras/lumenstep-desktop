# SPDX-License-Identifier: GPL-2.0-or-later
"""Bundle tests for Quick Settings desktop widget."""
from __future__ import annotations

import json
from pathlib import Path
import sys
import tempfile
import unittest

BUNDLE_DIR = Path(__file__).resolve().parent
DESKTOP_DIR = BUNDLE_DIR.parents[1]
if str(DESKTOP_DIR) not in sys.path:
    sys.path.insert(0, str(DESKTOP_DIR))

import testenv  # noqa: E402
testenv.isolate()

import widgets  # noqa: E402


class _FakeLiveBroker:
    """Minimal live broker stub verifying _launch_desktop_target invocation."""

    def __init__(self, *, personal: bool = True, desktop: object | None = True) -> None:
        self.personal = personal
        self.desktop = desktop
        self.launched: list[tuple[str, list[str]]] = []

    def _launch_desktop_target(self, cmd_name: str, args: list[str]) -> None:
        self.launched.append((cmd_name, list(args)))


class QuickSettingsBundleTest(unittest.TestCase):
    def setUp(self) -> None:
        self.manifest = json.loads((BUNDLE_DIR / 'widget.json').read_text(encoding='utf-8'))
        self.plugin = widgets.PLUGIN_REGISTRY.get('quick-settings')
        self.assertIsNotNone(self.plugin)
        self.assertIsNotNone(self.plugin.module)

    def test_registration_and_metadata(self) -> None:
        self.assertEqual(self.manifest['id'], 'quick-settings')
        self.assertEqual(self.manifest['name'], 'Quick Settings')
        self.assertEqual(self.manifest['category'], 'system_media')
        self.assertEqual(self.manifest['order'], 9)
        self.assertEqual(self.manifest['sizes'], ['medium', 'wide', 'large'])
        self.assertEqual(self.manifest['preferred_size'], 'wide')
        self.assertEqual(self.manifest['visibility'], 'desktop')
        self.assertEqual(self.manifest['allowed_visibilities'], ['desktop', 'lock_screen', 'both'])
        self.assertEqual(self.manifest['source']['type'], 'system.quick_settings')
        self.assertEqual(self.plugin.source_types, ('system.quick_settings',))
        self.assertEqual(self.plugin.action_prefixes, ('quick_settings.',))
        self.assertFalse(self.plugin.private_source)

    def test_validation_and_carousel_pages(self) -> None:
        res = widgets.validate_widget_bundle(self.manifest)
        self.assertTrue(res['valid'], res.get('errors'))
        self.assertLess(res['elapsed_ms'], 100.0)
        self.assertEqual(res['cell_count'], 16)
        self.assertEqual(len(res['cells']), 16)
        for sz in ('medium', 'wide', 'large'):
            for page_idx in range(3):
                solved = widgets.solve_widget_layout(
                    self.manifest, sz, self.manifest['sample'], state={'page': page_idx},
                )
                self.assertEqual(solved['errors'], [], f'{sz} page {page_idx}: {solved["errors"]}')

    def test_event_driven_refresh_policy(self) -> None:
        mod = self.plugin.module
        self.assertEqual(self.manifest['refresh'], {'mode': 'event'})
        self.assertEqual(mod.REFRESH_POLICY, {'mode': 'event'})
        self.assertEqual(mod.refresh_policy({}, {}), {'mode': 'event', 'effective_mode': 'event'})
        self.assertEqual(
            mod.refresh_policy({'data_limit_gb': '50'}, {'toggles': {'hotspot': True}}),
            {'mode': 'event', 'effective_mode': 'event'},
        )

    def test_all_five_toggles_and_summary_counts(self) -> None:
        mod = self.plugin.module
        state: dict[str, object] = {}
        # Defaults: internet=True, hotspot=False, vpn=True, data_saver=False, notifications=True -> 3 of 5 active.
        initial = mod.resolve(None, {'data_limit_gb': '20'}, state)
        self.assertEqual(initial['active_summary'], '3 of 5 active')
        self.assertTrue(initial['internet_on'])
        self.assertFalse(initial['hotspot_on'])
        self.assertTrue(initial['vpn_on'])
        self.assertFalse(initial['data_saver_on'])
        self.assertTrue(initial['notifications_on'])

        expected_after = {
            'internet': (False, 2),
            'hotspot': (True, 3),
            'vpn': (False, 2),
            'data_saver': (True, 3),
            'notifications': (False, 2),
        }
        for key, (expected_val, expected_count) in expected_after.items():
            res = mod.on_action(None, 'quick_settings.toggle', {'key': key}, {}, state)
            self.assertTrue(res['ok'], res)
            self.assertEqual(res['key'], key)
            self.assertIs(res['enabled'], expected_val)
            self.assertEqual(res['active_count'], expected_count)
            snap = mod.resolve(None, {'data_limit_gb': '20'}, state)
            self.assertIs(snap[f'{key}_on'], expected_val)
            self.assertEqual(snap['active_summary'], f'{expected_count} of 5 active')

        # Data Saver updates usage readout text while preserving numeric bounds.
        saver_snap = mod.resolve(None, {'data_limit_gb': '50'}, state)
        self.assertIn('Saver', saver_snap['data_usage_short'])
        self.assertEqual(saver_snap['data_limit_gb'], 50.0)
        self.assertEqual(saver_snap['data_used_gb'], 12.4)

        # Invalid toggle key rejected cleanly.
        bad = mod.on_action(None, 'quick_settings.toggle', {'key': 'bluetooth'}, {}, state)
        self.assertFalse(bad['ok'])

        # Reset restores defaults.
        reset_res = mod.on_action(None, 'quick_settings.reset', {}, {}, state)
        self.assertTrue(reset_res['ok'])
        self.assertEqual(reset_res['active_count'], 3)
        self.assertEqual(mod.resolve(None, {}, state)['active_summary'], '3 of 5 active')

    def test_panel_shortcuts_and_live_vs_preview_launch(self) -> None:
        mod = self.plugin.module
        live = _FakeLiveBroker(personal=True, desktop=object())
        state: dict[str, object] = {}

        for panel, label in (
            ('data_usage', 'Data Usage'),
            ('display', 'Display & Touch'),
            ('apps', 'App Info'),
        ):
            res = mod.on_action(live, 'quick_settings.open_panel', {'panel': panel}, {}, state)
            self.assertTrue(res['ok'], res)
            self.assertEqual(res['panel'], panel)
            self.assertEqual(res['panel_label'], label)
            self.assertTrue(res['launched'])
            self.assertEqual(state['last_opened_panel'], panel)
            snap = mod.resolve(live, {}, state)
            self.assertEqual(snap['shortcut_status'], f'Last opened: {label}')

        self.assertEqual(
            live.launched,
            [('Settings', ['data_usage']), ('Settings', ['display']), ('Settings', ['apps'])],
        )

        # Non-personal or headless broker must never spawn Settings.
        non_personal = _FakeLiveBroker(personal=False, desktop=object())
        res_np = mod.on_action(non_personal, 'quick_settings.open_panel', {'panel': 'display'}, {}, state)
        self.assertTrue(res_np['ok'])
        self.assertFalse(res_np['launched'])
        self.assertEqual(non_personal.launched, [])

        # Unknown panel rejected cleanly.
        bad = mod.on_action(live, 'quick_settings.open_panel', {'panel': 'kernel'}, {}, state)
        self.assertFalse(bad['ok'])

        # Unrelated action returns None.
        self.assertIsNone(mod.on_action(live, 'other.action', {}, {}, state))

    def test_broker_integration_preview_and_lock_screen(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            broker = widgets.WidgetBroker(
                widgets_dir=root / 'widgets', runtime_dir=root / 'run', personal=False,
            )
            try:
                inst = broker.install_widget(self.manifest, size='wide', visibility='both')
                self.assertTrue(inst['ok'], inst)
                wid = inst['widget_id']

                pol = broker.effective_refresh_policy(broker._placed[wid])
                self.assertEqual(pol['mode'], 'event')
                self.assertEqual(pol['effective_mode'], 'event')

                res_tog = broker.perform_widget_action(wid, 'quick_settings.toggle', {'key': 'hotspot'})
                self.assertTrue(res_tog['ok'])
                self.assertTrue(res_tog['enabled'])
                self.assertEqual(res_tog['active_count'], 4)

                res_pan = broker.perform_widget_action(wid, 'quick_settings.open_panel', {'panel': 'display'})
                self.assertTrue(res_pan['ok'])
                self.assertFalse(res_pan['launched'])
                self.assertEqual(broker._placed[wid].state['last_opened_panel'], 'display')

                # Preview state must never launch Settings even if a live broker is simulated.
                prev_res = broker.perform_widget_action(
                    '__preview__:quick-settings', 'quick_settings.open_panel', {'panel': 'apps'},
                )
                self.assertTrue(prev_res['ok'])
                self.assertFalse(prev_res['launched'])
                self.assertEqual(broker._catalog_preview_state['quick-settings']['last_opened_panel'], 'apps')

                # Eligible for Lock Screen because PRIVATE_SOURCE is False.
                lock_snap = broker.snapshot_for_lock_screen()
                self.assertEqual([c['widget_id'] for c in lock_snap['widgets']], [wid])
            finally:
                broker.shutdown()


if __name__ == '__main__':
    unittest.main()
