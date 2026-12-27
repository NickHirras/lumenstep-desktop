# SPDX-License-Identifier: GPL-2.0-or-later
"""Bundle tests for Countdown & Timers."""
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

import clock_format  # noqa: E402
import widgets  # noqa: E402


class CountdownTimersBundleTest(unittest.TestCase):
    def setUp(self) -> None:
        self.manifest = json.loads((BUNDLE_DIR / 'widget.json').read_text(encoding='utf-8'))
        self.plugin = widgets.PLUGIN_REGISTRY.get('countdown-timers')
        self.assertIsNotNone(self.plugin)
        self.assertIsNotNone(self.plugin.module)

    def test_registration_and_metadata(self) -> None:
        mod = self.plugin.module
        self.assertEqual(self.manifest['widget'], 1)
        self.assertEqual(self.manifest['id'], 'countdown-timers')
        self.assertEqual(self.manifest['category'], 'time_weather')
        self.assertEqual(self.manifest['order'], 2)
        self.assertEqual(self.manifest['sizes'], ['small', 'medium', 'large', 'wide'])
        self.assertEqual(self.manifest['preferred_size'], 'medium')
        self.assertEqual(self.manifest['visibility'], 'desktop')
        self.assertEqual(self.manifest['allowed_visibilities'], ['desktop', 'lock_screen', 'both'])
        self.assertEqual(self.manifest['refresh'], {'mode': 'adaptive', 'base': 'minute', 'active': 'second'})
        self.assertEqual(self.manifest['source'], {'type': 'timers.countdown'})
        self.assertEqual(mod.SOURCE_TYPES, ('timers.countdown',))
        self.assertEqual(mod.ACTION_PREFIXES, ('timers.',))
        self.assertFalse(mod.PRIVATE_SOURCE)
        self.assertIn('timers.countdown', mod.READS)
        self.assertIn('timers.countdown', mod.WAKES)

    def test_16_cell_validation_all_pages_and_states(self) -> None:
        res = widgets.validate_widget_bundle(self.manifest)
        self.assertTrue(res['valid'], res.get('errors'))
        self.assertEqual(res['cell_count'], 16)
        self.assertLess(res['elapsed_ms'], 100.0)

        sample = dict(self.manifest['sample'])
        ringing_sample = {
            **sample,
            'active_remaining': '00:00',
            'active_status': "Time's up",
            'active_meta': 'Break finished',
            'active_headline': "Break · Time's up",
            'progress_fraction': 0.0,
            'timer_running': False,
            'timer_ringing': True,
            'timer_not_ringing': False,
            'primary_btn_label': 'Restart',
            'ringing_message': 'Break is done!',
            'alarm_ringing': True,
            'alarm_ringing_label': '07:30 Stretch',
            'alarm_summary': '07:30 Stretch ringing!',
        }
        error_sample = {
            **sample,
            'timer_error': 'Use 10m Pasta, 90s Tea, or MM:SS label.',
            'timer_no_error': False,
            'alarm_error': 'Time must be between 00:00 and 23:59.',
            'alarm_no_error': False,
        }
        for label, data in (('sample', sample), ('ringing', ringing_sample), ('error', error_sample), ('empty', None)):
            for sz in ('small', 'medium', 'large', 'wide'):
                for page_idx in range(3):
                    solved = widgets.solve_widget_layout(
                        self.manifest, sz, data, state={'page': page_idx},
                    )
                    self.assertEqual(
                        solved['errors'], [],
                        f'{label} {sz} page {page_idx}: {solved["errors"]}',
                    )

    def test_adaptive_refresh_policy(self) -> None:
        mod = self.plugin.module
        # Idle at rest -> minute
        pol_idle = mod.refresh_policy({}, {})
        self.assertEqual(pol_idle['mode'], 'adaptive')
        self.assertEqual(pol_idle['base'], 'minute')
        self.assertEqual(pol_idle['active'], 'second')
        self.assertEqual(pol_idle['effective_mode'], 'minute')

        # Paused with future alarm enabled -> still minute
        pol_paused = mod.refresh_policy({}, {
            'active_timer': {'duration_sec': 300, 'remaining_sec': 180, 'status': 'paused', 'end_ts': None},
            'alarms': [{'time': '23:59', 'label': 'Night', 'enabled': True}],
        })
        self.assertEqual(pol_paused['effective_mode'], 'minute')

        # Running -> second
        pol_running = mod.refresh_policy({}, {
            'active_timer': {'duration_sec': 300, 'remaining_sec': 180, 'status': 'running', 'end_ts': 9999999999.0},
        })
        self.assertEqual(pol_running['effective_mode'], 'second')

        # Ringing (timer or alarm) -> second
        pol_ring_timer = mod.refresh_policy({}, {'timer_ringing': True})
        self.assertEqual(pol_ring_timer['effective_mode'], 'second')
        pol_ring_alarm = mod.refresh_policy({}, {'alarm_ringing': True})
        self.assertEqual(pol_ring_alarm['effective_mode'], 'second')

    def test_custom_duration_parsing_and_validation(self) -> None:
        mod = self.plugin.module
        self.assertEqual(mod.parse_duration_spec('10m Pasta'), (600, 'Pasta'))
        self.assertEqual(mod.parse_duration_spec('90s Steep'), (90, 'Steep'))
        self.assertEqual(mod.parse_duration_spec('1h 15m Bake'), (4500, 'Bake'))
        self.assertEqual(mod.parse_duration_spec('04:30 Egg'), (270, 'Egg'))
        self.assertEqual(mod.parse_duration_spec('1:02:03 Roast'), (3723, 'Roast'))
        self.assertEqual(mod.parse_duration_spec('05:00'), (300, 'Timer'))

        for bad in ('', 'soon', '0m Nothing', '04:99 Oops', '1:65:00 Bad', '30h TooLong'):
            dur, err = mod.parse_duration_spec(bad)
            self.assertIsNone(dur, f'expected error for {bad!r}')
            self.assertTrue(err)

    def test_actions_lifecycle_and_lock_screen(self) -> None:
        mod = self.plugin.module
        fake_now = 1_766_660_400.0  # deterministic timestamp
        with tempfile.TemporaryDirectory() as td, mock.patch.object(mod.time, 'time', return_value=fake_now):
            root = Path(td)
            broker = widgets.WidgetBroker(
                widgets_dir=root / 'widgets', runtime_dir=root / 'run', personal=False,
            )
            try:
                inst = broker.install_widget(self.manifest, size='medium', visibility='both')
                self.assertTrue(inst['ok'], inst)
                wid = inst['widget_id']
                placed = broker._placed[wid]

                # Starts at rest -> minute
                self.assertEqual(broker.effective_refresh_policy(placed)['effective_mode'], 'minute')

                # Start preset (3m Tea) -> running, switches to page 0, second refresh
                r_pre = broker.perform_widget_action(wid, 'timers.start_preset', {'preset': 'tea'})
                self.assertTrue(r_pre['ok'])
                self.assertEqual(r_pre['timer']['duration_sec'], 180)
                self.assertEqual(placed.state['page'], 0)
                self.assertEqual(broker.effective_refresh_policy(placed)['effective_mode'], 'second')

                # +1m while running
                r_plus = broker.perform_widget_action(wid, 'timers.add_minute', {})
                self.assertTrue(r_plus['ok'])
                self.assertEqual(r_plus['remaining_sec'], 240)

                # Pause -> minute refresh
                r_pause = broker.perform_widget_action(wid, 'timers.toggle', {})
                self.assertTrue(r_pause['ok'])
                self.assertEqual(r_pause['status'], 'paused')
                self.assertEqual(broker.effective_refresh_policy(placed)['effective_mode'], 'minute')

                # Reset -> idle, full preset duration, minute refresh
                r_reset = broker.perform_widget_action(wid, 'timers.reset', {})
                self.assertTrue(r_reset['ok'])
                self.assertEqual(r_reset['status'], 'idle')
                self.assertEqual(r_reset['remaining_sec'], 240)

                # Custom inline timer & invalid input error
                r_bad = broker.perform_widget_action(wid, 'timers.add_custom', {'text': 'not a duration'})
                self.assertFalse(r_bad['ok'])
                self.assertTrue(placed.state['timer_error'])

                r_cust = broker.perform_widget_action(wid, 'timers.add_custom', {'text': '10m Pasta'})
                self.assertTrue(r_cust['ok'])
                self.assertEqual(r_cust['timer']['label'], 'Pasta')
                self.assertEqual(r_cust['timer']['duration_sec'], 600)
                self.assertEqual(placed.state['timer_error'], '')

                # Simulate reaching zero naturally
                with mock.patch.object(mod.time, 'time', return_value=fake_now + 605):
                    resolved_ring = mod.resolve(broker, {}, placed.state)
                    self.assertTrue(resolved_ring['timer_ringing'])
                    self.assertEqual(resolved_ring['active_remaining'], '00:00')
                    self.assertEqual(resolved_ring['progress_fraction'], 0.0)
                    self.assertEqual(broker.effective_refresh_policy(placed)['effective_mode'], 'second')

                    # Restart from ringing
                    r_restart = broker.perform_widget_action(wid, 'timers.restart', {})
                    self.assertTrue(r_restart['ok'])
                    self.assertEqual(r_restart['timer']['status'], 'running')

                # Explicit ringing dismiss returns to idle + minute refresh
                placed.state['timer_ringing'] = True
                placed.state['alarm_ringing'] = True
                r_dis = broker.perform_widget_action(wid, 'timers.dismiss', {})
                self.assertTrue(r_dis['ok'])
                self.assertFalse(placed.state['timer_ringing'])
                self.assertFalse(placed.state['alarm_ringing'])
                self.assertEqual(broker.effective_refresh_policy(placed)['effective_mode'], 'minute')

                # Quick alarm toggle & inline add + validation error
                r_abad = broker.perform_widget_action(wid, 'timers.add_alarm', {'text': '29:99 Nope'})
                self.assertFalse(r_abad['ok'])
                self.assertTrue(placed.state['alarm_error'])

                r_aadd = broker.perform_widget_action(wid, 'timers.add_alarm', {'text': '06:45 Run'})
                self.assertTrue(r_aadd['ok'])
                self.assertEqual(r_aadd['alarm']['time'], '06:45')
                self.assertEqual(placed.state['alarm_error'], '')

                r_atog = broker.perform_widget_action(wid, 'timers.toggle_alarm', {'index': 0})
                self.assertTrue(r_atog['ok'])
                self.assertFalse(r_atog['enabled'])

                # Eligible for Lock Screen because PRIVATE_SOURCE is False.
                lock_snap = broker.snapshot_for_lock_screen()
                self.assertEqual([c['widget_id'] for c in lock_snap['widgets']], [wid])
            finally:
                broker.shutdown()

    def test_preview_empty_sample_and_time_formats(self) -> None:
        mod = self.plugin.module
        fake_now = 1_766_660_400.0
        state = {
            'active_timer': {
                'id': 'tea', 'label': 'Tea', 'icon': 'drop',
                'duration_sec': 180, 'remaining_sec': 120,
                'status': 'running', 'end_ts': fake_now + 120,
            },
        }
        with mock.patch.object(mod.time, 'time', return_value=fake_now):
            data_12 = mod.resolve(None, {'time_format': '12h', 'show_eta': 'on'}, state)
            data_24 = mod.resolve(None, {'time_format': '24h', 'show_eta': 'on'}, state)
        self.assertTrue(data_12['active_eta'].endswith(('AM', 'PM')))
        self.assertNotIn('AM', data_24['active_eta'])
        self.assertNotIn('PM', data_24['active_eta'])
        self.assertIsNotNone(clock_format.parse_time(data_24['active_eta']))
        self.assertTrue(data_12['alarm_1_label'].split()[1] in ('AM', 'PM'))

        # Empty state resolves cleanly to idle default timer.
        empty_data = mod.resolve(None, {'default_minutes': '15'}, {})
        self.assertEqual(empty_data['active_remaining'], '15:00')
        self.assertFalse(empty_data['timer_running'])
        self.assertFalse(empty_data['timer_ringing'])
        self.assertTrue(empty_data['timer_not_ringing'])
        self.assertEqual(empty_data['progress_fraction'], 1.0)
        self.assertEqual(len(empty_data['recent_rows']), 3)


if __name__ == '__main__':
    unittest.main()
