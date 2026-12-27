# SPDX-License-Identifier: GPL-2.0-or-later
"""Bundle tests for the Batteries desktop widget."""
from __future__ import annotations

import ast
import json
from pathlib import Path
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


def _write_supply(
    root: Path,
    name: str,
    *,
    supply_type: str = 'Battery',
    capacity: int | None = None,
    energy_now: int | None = None,
    energy_full: int | None = None,
    status: str = 'Discharging',
    scope: str | None = None,
    model_name: str | None = None,
    present: str | None = None,
) -> Path:
    d = root / name
    d.mkdir(parents=True, exist_ok=True)
    (d / 'type').write_text(f'{supply_type}\n', encoding='utf-8')
    (d / 'status').write_text(f'{status}\n', encoding='utf-8')
    if capacity is not None:
        (d / 'capacity').write_text(f'{capacity}\n', encoding='utf-8')
    if energy_now is not None:
        (d / 'energy_now').write_text(f'{energy_now}\n', encoding='utf-8')
    if energy_full is not None:
        (d / 'energy_full').write_text(f'{energy_full}\n', encoding='utf-8')
    if scope is not None:
        (d / 'scope').write_text(f'{scope}\n', encoding='utf-8')
    if model_name is not None:
        (d / 'model_name').write_text(f'{model_name}\n', encoding='utf-8')
    if present is not None:
        (d / 'present').write_text(f'{present}\n', encoding='utf-8')
    return d


class BatteriesBundleTest(unittest.TestCase):
    def setUp(self) -> None:
        self.manifest = json.loads((BUNDLE_DIR / 'widget.json').read_text(encoding='utf-8'))
        self.plugin = widgets.PLUGIN_REGISTRY.get('batteries')
        self.assertIsNotNone(self.plugin)
        self.assertIsNotNone(self.plugin.module)

    def test_registration_metadata_and_pages(self) -> None:
        self.assertEqual(self.manifest['id'], 'batteries')
        self.assertEqual(self.manifest['category'], 'system_media')
        self.assertEqual(self.manifest['order'], 12)
        self.assertEqual(self.manifest['preferred_size'], 'medium')
        self.assertEqual(self.manifest['sizes'], ['small', 'medium', 'large'])
        self.assertEqual(self.manifest['visibility'], 'both')
        self.assertEqual(self.manifest['allowed_visibilities'], ['desktop', 'lock_screen', 'both'])
        self.assertEqual(self.manifest['source']['type'], 'power.batteries')
        self.assertFalse(self.plugin.private_source)
        self.assertEqual(self.plugin.source_types, ('power.batteries',))
        self.assertEqual(self.plugin.action_prefixes, ('batteries.',))

        res = widgets.validate_widget_bundle(self.manifest)
        self.assertTrue(res['valid'], res.get('errors'))
        self.assertEqual(res['cell_count'], 16)
        self.assertLess(res['elapsed_ms'], 100.0)
        for sz in ('small', 'medium', 'large'):
            for page_idx in range(2):
                solved = widgets.solve_widget_layout(
                    self.manifest, sz, self.manifest['sample'], state={'page': page_idx},
                )
                self.assertEqual(solved['errors'], [], f'{sz} page {page_idx}: {solved["errors"]}')

    def test_lock_screen_eligibility_and_actions(self) -> None:
        mod = self.plugin.module
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            sup = root / 'power_supply'
            sup.mkdir()  # Empty sysfs triggers deterministic fallback.
            broker = widgets.WidgetBroker(
                widgets_dir=root / 'widgets', runtime_dir=root / 'run', personal=False,
            )
            try:
                with mock.patch.object(mod, 'POWER_SUPPLY_DIR', sup):
                    inst = broker.install_widget(self.manifest, size='medium', visibility='both')
                    self.assertTrue(inst['ok'], inst)
                    wid = inst['widget_id']

                    # Eligible for Lock Screen because PRIVATE_SOURCE is False.
                    lock_snap = broker.snapshot_for_lock_screen()
                    self.assertEqual([c['widget_id'] for c in lock_snap['widgets']], [wid])

                    # Fallback mock has Headphones at 18% discharging -> alert active at 20%.
                    pol_alert = broker.effective_refresh_policy(broker._placed[wid])
                    self.assertEqual(pol_alert['mode'], 'adaptive')
                    self.assertEqual(pol_alert['effective_mode'], 'polled')
                    self.assertEqual(pol_alert['interval_seconds'], 30)
                    self.assertEqual(pol_alert['coalesce_seconds'], 15)

                    # Cycle threshold 20 -> 25 (still alert), then 25 -> 15 (clears alert -> event).
                    res_25 = broker.perform_widget_action(wid, 'batteries.cycle_threshold', {})
                    self.assertTrue(res_25['ok'])
                    self.assertEqual(res_25['low_threshold'], 25)
                    self.assertTrue(res_25['low_power_alert_active'])

                    res_15 = broker.perform_widget_action(wid, 'batteries.cycle_threshold', {})
                    self.assertTrue(res_15['ok'])
                    self.assertEqual(res_15['low_threshold'], 15)
                    self.assertFalse(res_15['low_power_alert_active'])
                    pol_rest = broker.effective_refresh_policy(broker._placed[wid])
                    self.assertEqual(pol_rest['effective_mode'], 'event')

                    # Cycle 15 -> 20 (re-activates alert), then toggle alerts off.
                    res_20 = broker.perform_widget_action(wid, 'batteries.cycle_threshold', {})
                    self.assertEqual(res_20['low_threshold'], 20)
                    self.assertTrue(res_20['low_power_alert_active'])

                    res_off = broker.perform_widget_action(wid, 'batteries.toggle_alerts', {})
                    self.assertTrue(res_off['ok'])
                    self.assertFalse(res_off['alerts_enabled'])
                    self.assertFalse(res_off['low_power_alert_active'])
                    self.assertEqual(broker.effective_refresh_policy(broker._placed[wid])['effective_mode'], 'event')

                    # Toggle hide-full peripherals hides Trackpad (100%), keeping Laptop visible.
                    res_hide = broker.perform_widget_action(wid, 'batteries.toggle_hide_full', {})
                    self.assertTrue(res_hide['ok'])
                    self.assertTrue(res_hide['hide_full'])
                    data_hidden = mod.resolve(broker, {}, broker._placed[wid].state)
                    visible_names = [
                        data_hidden[f'dev{i}_name'] for i in range(1, 5) if data_hidden[f'dev{i}_visible']
                    ]
                    self.assertIn('Laptop', visible_names)
                    self.assertNotIn('Trackpad', visible_names)

                    # Explicit refresh action reports fallback device count.
                    res_ref = broker.perform_widget_action(wid, 'batteries.refresh', {})
                    self.assertTrue(res_ref['ok'])
                    self.assertEqual(res_ref['source'], 'fallback')
                    self.assertEqual(res_ref['device_count'], 4)
            finally:
                broker.shutdown()

    def test_sysfs_parsing_charging_and_alerts(self) -> None:
        mod = self.plugin.module
        with tempfile.TemporaryDirectory() as td:
            sup = Path(td)
            _write_supply(sup, 'AC', supply_type='Mains', status='Unknown')
            _write_supply(sup, 'BAT0', capacity=76, status='Charging', scope='System')
            _write_supply(
                sup, 'hidpp_battery_0', energy_now=17, energy_full=100,
                status='Discharging', scope='Device', model_name='MX Vertical',
            )
            _write_supply(
                sup, 'hid-aa:bb:cc:dd:ee:ff-battery', capacity=100,
                status='Full', scope='Device', model_name='Magic Trackpad',
            )
            _write_supply(sup, 'BAT_ABSENT', capacity=10, status='Discharging', present='0')

            devices = mod.read_power_supply_devices(sup)
            self.assertEqual([d['name'] for d in devices], ['Laptop', 'MX Vertical', 'Magic Trackpad'])
            self.assertTrue(devices[0]['charging'])
            self.assertEqual(devices[1]['capacity'], 17)
            self.assertTrue(devices[2]['full'])

            class _LiveBroker:
                is_preview = False
                _catalog_preview_state: dict[str, object] = {}

            state: dict[str, object] = {}
            with mock.patch.object(mod, 'POWER_SUPPLY_DIR', sup):
                data = mod.resolve(_LiveBroker(), {}, state)

            self.assertEqual(data['source_summary'], 'Live /sys/class/power_supply')
            self.assertTrue(data['dev1_charging'])
            self.assertTrue(data['dev1_show_charging'])
            self.assertTrue(data['alert_active'])
            self.assertTrue(data['dev2_show_low'])
            self.assertIn('MX Vertical 17%', data['alert_banner'])
            self.assertTrue(state['low_power_alert_active'])

            # Raising to 15% clears alert since 17 > 15; charging host never triggers alert.
            with mock.patch.object(mod, 'POWER_SUPPLY_DIR', sup):
                data_15 = mod.resolve(_LiveBroker(), {'low_threshold': '15'}, state)
            self.assertFalse(data_15['alert_active'])
            self.assertFalse(state['low_power_alert_active'])

            # Preview mode must never touch POWER_SUPPLY_DIR.
            with mock.patch.object(mod, 'read_power_supply_devices', side_effect=AssertionError('disk touched')):
                prev_data = mod.resolve(None, {}, {})
                self.assertEqual(prev_data['dev1_name'], 'Laptop')
                self.assertEqual(prev_data['source_summary'], 'Sample peripherals · Offline')

    def test_preview_state_map_and_flag_bypass_disk(self) -> None:
        mod = self.plugin.module
        shared_state: dict[str, object] = {}

        class _PreviewBroker:
            is_preview = False
            _catalog_preview_state = {'batteries': shared_state}

        with mock.patch.object(mod, 'read_power_supply_devices', side_effect=AssertionError('disk touched')):
            res_map = mod.resolve(_PreviewBroker(), {}, shared_state)
            self.assertEqual(res_map['source_summary'], 'Sample peripherals · Offline')
            res_flag = mod.resolve(object(), {}, {'_preview': True})
            self.assertEqual(res_flag['source_summary'], 'Sample peripherals · Offline')

    def test_adaptive_polling_bounds_and_zero_threads(self) -> None:
        mod = self.plugin.module
        pol_rest = mod.refresh_policy({}, {'low_power_alert_active': False})
        pol_alert = mod.refresh_policy({}, {'low_power_alert_active': True})
        pol_muted = mod.refresh_policy({'alerts_enabled': 'off'}, {'low_power_alert_active': True})

        for pol in (pol_rest, pol_alert, pol_muted):
            self.assertEqual(pol['mode'], 'adaptive')
            self.assertEqual(pol['base'], 'event')
            self.assertEqual(pol['active'], 'polled')

        self.assertEqual(pol_rest['effective_mode'], 'event')
        self.assertEqual(pol_muted['effective_mode'], 'event')
        self.assertEqual(pol_alert['effective_mode'], 'polled')
        self.assertGreaterEqual(pol_alert['interval_seconds'], widgets.POLLED_SECONDS_MIN)
        self.assertGreaterEqual(pol_alert['coalesce_seconds'], 1)
        self.assertLessEqual(pol_alert['coalesce_seconds'], pol_alert['interval_seconds'])
        self.assertEqual(pol_alert['interval_seconds'], 30)
        self.assertEqual(pol_alert['coalesce_seconds'], 15)

        # Static hygiene check: no background threads, timers, GLib timeouts, or sleep loops.
        src = (BUNDLE_DIR / 'plugin.py').read_text(encoding='utf-8')
        tree = ast.parse(src)
        forbidden_names = {'threading', 'Timer', 'Thread', 'GLib', 'timeout_add', 'sleep'}
        for node in ast.walk(tree):
            if isinstance(node, ast.Import):
                for alias in node.names:
                    self.assertNotIn(alias.name.split('.')[0], {'threading', 'gi'})
            elif isinstance(node, ast.ImportFrom) and node.module:
                self.assertNotIn(node.module.split('.')[0], {'threading', 'gi'})
            elif isinstance(node, ast.Attribute):
                self.assertNotIn(node.attr, forbidden_names)
            elif isinstance(node, ast.Name):
                self.assertNotIn(node.id, {'threading', 'Thread', 'Timer', 'GLib'})

        before = threading.active_count()
        mod.resolve(None, {}, {})
        self.assertEqual(threading.active_count(), before)


if __name__ == '__main__':
    unittest.main()
