# SPDX-License-Identifier: GPL-2.0-or-later
"""Bundle tests for Clock & World Clocks (reference widget)."""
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

import clock_format  # noqa: E402
import widgets  # noqa: E402


class ClockWorldBundleTest(unittest.TestCase):
    def setUp(self) -> None:
        self.manifest = json.loads((BUNDLE_DIR / 'widget.json').read_text(encoding='utf-8'))
        self.plugin = widgets.PLUGIN_REGISTRY.get('clock-world')
        self.assertIsNotNone(self.plugin)
        self.assertIsNotNone(self.plugin.module)

    def test_16_cell_validation_and_pages(self) -> None:
        res = widgets.validate_widget_bundle(self.manifest)
        self.assertTrue(res['valid'], res.get('errors'))
        self.assertEqual(res['cell_count'], 16)
        self.assertLess(res['elapsed_ms'], 100.0)
        for sz in ('small', 'medium', 'large', 'wide'):
            for page_idx in range(4):
                solved = widgets.solve_widget_layout(
                    self.manifest, sz, self.manifest['sample'], state={'page': page_idx},
                )
                self.assertEqual(solved['errors'], [], f'{sz} page {page_idx}: {solved["errors"]}')

    def test_adaptive_refresh_policy(self) -> None:
        mod = self.plugin.module
        pol_idle = mod.refresh_policy({'show_seconds': 'off'}, {})
        self.assertEqual(pol_idle['mode'], 'adaptive')
        self.assertEqual(pol_idle['effective_mode'], 'minute')

        pol_sec = mod.refresh_policy({'show_seconds': 'on'}, {})
        self.assertEqual(pol_sec['effective_mode'], 'second')

        pol_ring = mod.refresh_policy({'show_seconds': 'off'}, {'alarm_ringing': True})
        self.assertEqual(pol_ring['effective_mode'], 'second')

    def test_actions_and_lock_screen_eligibility(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            broker = widgets.WidgetBroker(
                widgets_dir=root / 'widgets', runtime_dir=root / 'run', personal=False,
            )
            try:
                inst = broker.install_widget(self.manifest, size='medium', visibility='both')
                self.assertTrue(inst['ok'], inst)
                wid = inst['widget_id']

                res = broker.perform_widget_action(wid, 'clock.toggle_seconds', {})
                self.assertTrue(res['ok'])
                self.assertTrue(res['show_seconds'])
                self.assertEqual(
                    broker.effective_refresh_policy(broker._placed[wid])['effective_mode'], 'second',
                )

                res_add = broker.perform_widget_action(wid, 'clock.add_alarm', {'text': '06:45 Run'})
                self.assertTrue(res_add['ok'])
                self.assertEqual(res_add['alarm']['time'], '06:45')

                res_bad = broker.perform_widget_action(wid, 'clock.add_alarm', {'text': '25:99 Nope'})
                self.assertFalse(res_bad['ok'])

                res_tog = broker.perform_widget_action(wid, 'clock.toggle_alarm', {'index': 0})
                self.assertTrue(res_tog['ok'])
                self.assertFalse(res_tog['enabled'])

                broker._placed[wid].state['alarm_ringing'] = True
                res_snz = broker.perform_widget_action(wid, 'clock.snooze_alarm', {})
                self.assertTrue(res_snz['ok'])
                self.assertFalse(broker._placed[wid].state['alarm_ringing'])

                broker._placed[wid].state['alarm_ringing'] = True
                res_dis = broker.perform_widget_action(wid, 'clock.dismiss_alarm', {})
                self.assertTrue(res_dis['ok'])
                self.assertFalse(broker._placed[wid].state['alarm_ringing'])

                # Eligible for Lock Screen ("At a Glance") because it is non-private.
                lock_snap = broker.snapshot_for_lock_screen()
                self.assertEqual([c['widget_id'] for c in lock_snap['widgets']], [wid])
            finally:
                broker.shutdown()

    def test_12h_24h_formatting(self) -> None:
        mod = self.plugin.module
        data_12 = mod.resolve(None, {'time_format': '12h'}, {})
        data_24 = mod.resolve(None, {'time_format': '24h'}, {})
        self.assertTrue(data_12['clock_time'].endswith(('AM', 'PM')))
        self.assertNotIn('AM', data_24['clock_time'])
        self.assertNotIn('PM', data_24['clock_time'])
        self.assertIsNotNone(clock_format.parse_time(data_24['clock_time']))


if __name__ == '__main__':
    unittest.main()
