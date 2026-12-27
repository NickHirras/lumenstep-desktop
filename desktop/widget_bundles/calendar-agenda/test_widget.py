# SPDX-License-Identifier: GPL-2.0-or-later
"""Bundle tests for the Desktop-only Calendar Agenda widget."""
from __future__ import annotations

from copy import deepcopy
from datetime import date, datetime, timedelta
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

import clock_calendar  # noqa: E402
import widgets  # noqa: E402


def _write_sample_ics(home: Path, today: date) -> None:
    stores = home / 'GNUstep' / 'Library' / 'LumenCalendar' / 'Stores'
    stores.mkdir(parents=True, exist_ok=True)
    tmrw = today + timedelta(days=1)
    later = today + timedelta(days=3)
    ics = '\r\n'.join([
        'BEGIN:VCALENDAR',
        'VERSION:2.0',
        'PRODID:-//LumenStep//Test//EN',
        'BEGIN:VEVENT',
        'UID:ev-all-day-1',
        f'DTSTART;VALUE=DATE:{today.strftime("%Y%m%d")}',
        f'DTEND;VALUE=DATE:{tmrw.strftime("%Y%m%d")}',
        'SUMMARY:Company Offsite',
        'END:VEVENT',
        'BEGIN:VEVENT',
        'UID:ev-timed-1',
        f'DTSTART:{today.strftime("%Y%m%d")}T235000',
        'DURATION:PT30M',
        'SUMMARY:Late Sync',
        'LOCATION:Room 4A',
        'END:VEVENT',
        'BEGIN:VEVENT',
        'UID:ev-tmrw-1',
        f'DTSTART:{tmrw.strftime("%Y%m%d")}T100000',
        'DURATION:PT1H',
        'SUMMARY:Sprint Review',
        'END:VEVENT',
        'BEGIN:VEVENT',
        'UID:ev-later-1',
        f'DTSTART:{later.strftime("%Y%m%d")}T140000',
        'DURATION:PT45M',
        'SUMMARY:Architecture Chat',
        'END:VEVENT',
        'END:VCALENDAR',
        '',
    ])
    (stores / 'Studio.ics').write_text(ics, encoding='utf-8')


class CalendarAgendaBundleTest(unittest.TestCase):
    def setUp(self) -> None:
        self.manifest = json.loads((BUNDLE_DIR / 'widget.json').read_text(encoding='utf-8'))
        self.plugin = widgets.PLUGIN_REGISTRY.get('calendar-agenda')
        self.assertIsNotNone(self.plugin)
        self.assertIsNotNone(self.plugin.module)

    def test_registration_and_16_cell_validation(self) -> None:
        self.assertEqual(self.manifest['id'], 'calendar-agenda')
        self.assertEqual(self.manifest['source']['type'], 'calendar.agenda')
        self.assertEqual(self.manifest['category'], 'productivity')
        self.assertEqual(self.manifest['preferred_size'], 'large')
        self.assertEqual(self.manifest['sizes'], ['small', 'medium', 'large', 'wide'])
        self.assertIn('calendar.agenda', self.plugin.source_types)
        self.assertIn('agenda.', self.plugin.action_prefixes)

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

    def test_privacy_gate_and_lock_screen_rejection(self) -> None:
        mod = self.plugin.module
        self.assertTrue(mod.PRIVATE_SOURCE)
        self.assertTrue(self.plugin.private_source)
        self.assertIn('calendar.agenda', widgets.PLUGIN_REGISTRY.private_sources())
        self.assertEqual(self.manifest['visibility'], 'desktop')
        self.assertEqual(self.manifest['allowed_visibilities'], ['desktop'])
        self.assertTrue(widgets._widget_is_private(self.manifest))

        for bad_vis in ('lock_screen', 'both'):
            bad = deepcopy(self.manifest)
            bad['visibility'] = bad_vis
            res = widgets.validate_widget_bundle(bad)
            self.assertFalse(res['valid'])
            self.assertTrue(any('Lock Screen' in e['error'] for e in res['errors']), res['errors'])

            bad_allowed = deepcopy(self.manifest)
            bad_allowed['allowed_visibilities'] = ['desktop', bad_vis]
            res2 = widgets.validate_widget_bundle(bad_allowed)
            self.assertFalse(res2['valid'])
            self.assertTrue(any('Lock Screen' in e['error'] for e in res2['errors']), res2['errors'])

    def test_refresh_policy_and_metadata(self) -> None:
        mod = self.plugin.module
        self.assertEqual(mod.REFRESH_POLICY, {'mode': 'minute'})
        pol = mod.refresh_policy({}, {})
        self.assertEqual(pol['mode'], 'minute')
        self.assertEqual(pol['effective_mode'], 'minute')
        self.assertIn('calendar.agenda', mod.READS)
        self.assertIn('calendar.agenda', mod.WAKES)

    def test_empty_calendar_and_none_broker(self) -> None:
        mod = self.plugin.module
        with tempfile.TemporaryDirectory() as td:
            class _EmptyBroker:
                home_dir = Path(td)

            data = mod.resolve(_EmptyBroker(), {'time_format': '24h'}, {})
            self.assertEqual(data['day_events'], [])
            self.assertEqual(data['upcoming_events'], [])
            self.assertEqual(data['next_title'], 'No upcoming events')
            self.assertEqual(data['next_target_iso'], '')
            self.assertEqual(data['month_event_days_label'], '0 event days')
            self.assertEqual(len(data['cells']), 42)
            self.assertEqual(len(data['weekdays']), 7)
            for sz in ('small', 'medium', 'large', 'wide'):
                for page_idx in range(3):
                    solved = widgets.solve_widget_layout(
                        self.manifest, sz, data, state={'page': page_idx},
                    )
                    self.assertEqual(solved['errors'], [], f'empty {sz} p{page_idx}: {solved["errors"]}')

        data_none = mod.resolve(None, {}, {})
        self.assertEqual(data_none['day_events'], [])
        self.assertEqual(len(data_none['cells']), 42)

    def test_local_calendar_actions_and_month_grid(self) -> None:
        today = date.today()
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            home = root / 'home'
            _write_sample_ics(home, today)

            broker = widgets.WidgetBroker(
                widgets_dir=root / 'widgets', runtime_dir=root / 'run', personal=False,
            )
            broker.home_dir = home
            try:
                inst = broker.install_widget(self.manifest, size='large', visibility='desktop')
                self.assertTrue(inst['ok'], inst)
                wid = inst['widget_id']
                w = broker._placed[wid]

                data = self.plugin.module.resolve(broker, {}, w.state)
                titles = [r['title'] for r in data['day_events']]
                self.assertIn('Company Offsite', titles)
                self.assertIn('Late Sync', titles)
                self.assertEqual(len(data['cells']), 42)
                self.assertTrue(any(c['isToday'] and c['hasEvents'] for c in data['cells']))
                expected_grid = clock_calendar.build_month_grid(
                    today.year, today.month, today, today, {today.isoformat()},
                )
                self.assertEqual(data['monthTitle'], expected_grid['monthTitle'])
                self.assertEqual(data['weekdays'], expected_grid['weekdays'])

                # Filter toggle hides all-day events cleanly.
                res_tog = broker.perform_widget_action(wid, 'agenda.toggle_all_day', {})
                self.assertTrue(res_tog['ok'])
                self.assertFalse(res_tog['show_all_day'])
                filtered = self.plugin.module.resolve(broker, {}, w.state)
                ftitles = [r['title'] for r in filtered['day_events']]
                self.assertNotIn('Company Offsite', ftitles)
                self.assertIn('Late Sync', ftitles)

                # Day stepping: Next -> Tomorrow, Prev x2 -> Yesterday, Today -> reset.
                res_next = broker.perform_widget_action(wid, 'agenda.step_day', {'delta': 1})
                self.assertTrue(res_next['ok'])
                self.assertEqual(res_next['day_offset'], 1)
                tmrw_data = self.plugin.module.resolve(broker, {}, w.state)
                self.assertTrue(tmrw_data['selected_heading'].startswith('Tomorrow'))
                self.assertIn('Sprint Review', [r['title'] for r in tmrw_data['day_events']])

                res_prev = broker.perform_widget_action(wid, 'agenda.step_day', {'delta': -2})
                self.assertTrue(res_prev['ok'])
                self.assertEqual(res_prev['day_offset'], -1)
                yest_data = self.plugin.module.resolve(broker, {}, w.state)
                self.assertTrue(yest_data['selected_heading'].startswith('Yesterday'))

                res_today = broker.perform_widget_action(wid, 'agenda.go_today', {})
                self.assertTrue(res_today['ok'])
                self.assertEqual(res_today['day_offset'], 0)
                self.assertEqual(res_today['month_offset'], 0)

                # Month stepping moves calendarGrid cleanly.
                res_mo = broker.perform_widget_action(wid, 'agenda.step_month', {'delta': 1})
                self.assertTrue(res_mo['ok'])
                self.assertEqual(res_mo['month_offset'], 1)
                ny, nm = clock_calendar.step_month(today.year, today.month, 1)
                mo_data = self.plugin.module.resolve(broker, {}, w.state)
                self.assertEqual(mo_data['monthTitle'], date(ny, nm, 1).strftime('%B %Y'))

                # Inline reminder add, validation error, and clear.
                res_empty = broker.perform_widget_action(wid, 'agenda.add_reminder', {'text': '   '})
                self.assertFalse(res_empty['ok'])

                res_add = broker.perform_widget_action(wid, 'agenda.add_reminder', {'text': 'Book flights'})
                self.assertTrue(res_add['ok'])
                self.assertEqual(res_add['count'], 1)
                rem_data = self.plugin.module.resolve(broker, {}, w.state)
                self.assertTrue(rem_data['has_reminders'])
                self.assertEqual(rem_data['reminders_rows'][0]['title'], 'Book flights')
                self.assertEqual(rem_data['upcoming_combined'][0]['title'], 'Book flights')

                res_clr = broker.perform_widget_action(wid, 'agenda.clear_reminders', {})
                self.assertTrue(res_clr['ok'])
                self.assertEqual(res_clr['count'], 0)
                cleared_data = self.plugin.module.resolve(broker, {}, w.state)
                self.assertFalse(cleared_data['has_reminders'])
                self.assertEqual(cleared_data['reminders_rows'], [])

                # Private widget MUST stay off Lock Screen snapshot even if requested.
                lock_snap = broker.snapshot_for_lock_screen()
                self.assertEqual(lock_snap['widgets'], [])

                # Verify calendarGrid node is resolved in large Month view.
                solved_mo = widgets.solve_widget_layout(
                    self.manifest, 'large', mo_data, state={'page': 2},
                )
                self.assertEqual(solved_mo['errors'], [])
                cal_nodes = []
                def _walk(node):
                    if isinstance(node, dict):
                        if node.get('type') == 'calendarGrid':
                            cal_nodes.append(node)
                        for ch in node.get('children') or []:
                            _walk(ch)
                _walk(solved_mo['tree'])
                self.assertEqual(len(cal_nodes), 1)
                self.assertEqual(cal_nodes[0]['monthTitle'], mo_data['monthTitle'])
                self.assertEqual(len(cal_nodes[0]['cells']), 42)
            finally:
                broker.shutdown()

    def test_24h_vs_12h_formatting(self) -> None:
        today = date.today()
        with tempfile.TemporaryDirectory() as td:
            home = Path(td)
            _write_sample_ics(home, today)

            class _Broker:
                home_dir = home

            d12 = self.plugin.module.resolve(_Broker(), {'time_format': '12h'}, {})
            d24 = self.plugin.module.resolve(_Broker(), {'time_format': '24h'}, {})
            timed_12 = next(r['detail'] for r in d12['day_events'] if r['title'] == 'Late Sync')
            timed_24 = next(r['detail'] for r in d24['day_events'] if r['title'] == 'Late Sync')
            self.assertTrue(timed_12.endswith(('AM', 'PM')))
            self.assertNotIn('AM', timed_24)
            self.assertNotIn('PM', timed_24)
            self.assertEqual(timed_24, '23:50')

    def test_upcoming_combines_multiday_events(self) -> None:
        today = date.today()
        with tempfile.TemporaryDirectory() as td:
            home = Path(td)
            _write_sample_ics(home, today)

            class _Broker:
                home_dir = home

            data = self.plugin.module.resolve(_Broker(), {'time_format': '24h'}, {})
            up_titles = [r['title'] for r in data['upcoming_events']]
            self.assertIn('Sprint Review', up_titles)
            self.assertIn('Architecture Chat', up_titles)
            # Confirm now-aware future ISO countdown works when Late Sync is still ahead.
            now_local = datetime.now().astimezone()
            if now_local.hour < 23 or (now_local.hour == 23 and now_local.minute < 50):
                self.assertNotEqual(data['next_target_iso'], '')
                self.assertEqual(data['next_title'], 'Late Sync')


if __name__ == '__main__':
    unittest.main()
