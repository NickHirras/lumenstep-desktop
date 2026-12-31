# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit tests for the read-only Calendar & Agenda clock popover data model."""
from datetime import date, datetime, timedelta, timezone
from pathlib import Path
import plistlib
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate()

import clock_calendar


def _make_simpleagenda_archive(events):
    """Build a minimal NSKeyedArchiver plist matching SimpleAgenda LocalStore."""
    objects = ['$null']

    def add(obj):
        objects.append(obj)
        return plistlib.UID(len(objects) - 1)

    event_cls = add({'$classname': 'Event', '$classes': ['Event', 'Element', 'NSObject']})
    date_cls = add({'$classname': 'Date', '$classes': ['Date', 'NSObject']})
    arr_cls = add({'$classname': 'NSMutableArray', '$classes': ['NSMutableArray', 'NSArray', 'NSObject']})
    event_uids = []
    for ev in events:
        title_u = add(ev['title'])
        uid_u = add(ev.get('uid', 'evt-' + ev['title']))
        loc_u = add(ev.get('location', ''))
        ical_u = add(ev['icalTime'])
        sdate_u = add({'$class': date_cls, 'icalTime': ical_u})
        rrule_u = add(ev['rrule']) if 'rrule' in ev else plistlib.UID(0)
        event_uids.append(add({
            '$class': event_cls,
            'title': title_u,
            'uid': uid_u,
            'location': loc_u,
            'allDay': bool(ev.get('allDay', False)),
            'duration': int(ev.get('duration', 60)),
            'sdate': sdate_u,
            'rrule': rrule_u,
        }))
    root = add({'$class': arr_cls, 'NS.objects': event_uids})
    return plistlib.dumps(
        {'$version': 100000, '$archiver': 'NSKeyedArchiver', '$top': {'root': root}, '$objects': objects},
        fmt=plistlib.FMT_BINARY,
    )


class ClockCalendarTests(unittest.TestCase):
    def setUp(self):
        self.enterContext(patch.object(clock_calendar.clock_format, '_session_mode', '12h'))

    def test_pull_previews_today_without_reading_events_or_changing_selection(self):
        now = datetime(2026, 12, 31, 15, tzinfo=timezone.utc)
        popover = clock_calendar.CalendarPopover(None, now_fn=lambda: now)
        popover._apply_action('selectDay', '2027-01-14')
        previous = (popover.year, popover.month, popover.selected_day)
        with patch.object(popover, '_events_for_month', side_effect=AssertionError):
            model = popover.pull_state()
        self.assertEqual((popover.year, popover.month, popover.selected_day), previous)
        self.assertFalse(popover.is_open())
        self.assertEqual([c['date'] for c in model['cells'] if c['isSelected']], ['2026-12-31'])
        self.assertFalse(any(c['hasEvents'] for c in model['cells']))
        self.assertNotIn('events', model)

    def test_agenda_times_follow_the_clock_format(self):
        day = date(2026, 12, 23)

        def shown(hour, minutes):
            return clock_calendar._format_event_time(
                {'start': datetime(2026, 12, 23, hour, 30), 'durationMinutes': minutes}, day)

        self.assertEqual([shown(9, 30), shown(11, 90), shown(17, 0), shown(23, 60)],
                         ['9:30 \u2013 10:00 AM', '11:30 AM \u2013 1:00 PM', '5:30 PM', '11:30 PM'])
        clock_calendar.clock_format.write_clock_format_pref('24h', personal=False)
        self.assertEqual([shown(9, 30), shown(11, 90), shown(17, 0), shown(23, 60)],
                         ['09:30 \u2013 10:00', '11:30 \u2013 13:00', '17:30', '23:30'])

    def test_format_header_offsets_and_real_minus(self):
        cst = timezone(timedelta(hours=-6), name='CST')
        with patch.object(clock_calendar.clock_format, 'date_order', return_value='MDY'):
            full_date, tz_label = clock_calendar.format_header(datetime(2026, 12, 19, 9, 15, tzinfo=cst))
        self.assertEqual(full_date, 'Saturday, December 19, 2026')
        with patch.object(clock_calendar.clock_format, 'date_order', return_value='DMY'):
            self.assertEqual(clock_calendar.format_header(datetime(2026, 12, 19, 9, 15, tzinfo=cst))[0],
                             'Saturday, 19 December 2026')
            self.assertEqual(clock_calendar._format_day_heading(date(2026, 12, 19), date(2026, 12, 19)),
                             'Today \u00b7 Sat 19 Dec')
        self.assertEqual(tz_label, 'CST \u00b7 UTC\u221206:00')

        cet = timezone(timedelta(hours=1), name='CET')
        _, tz_plus = clock_calendar.format_header(datetime(2026, 12, 19, 9, 15, tzinfo=cet))
        self.assertEqual(tz_plus, 'CET \u00b7 UTC+01:00')

        _, tz_utc = clock_calendar.format_header(datetime(2026, 12, 19, 9, 15, tzinfo=timezone.utc))
        self.assertEqual(tz_utc, 'UTC')

    def test_month_grid_starts_on_the_first_weekday_of_the_place(self):
        with patch.object(clock_calendar.clock_format, 'first_weekday', return_value=1):       # Britain, Germany
            grid = clock_calendar.build_month_grid(2026, 12, date(2026, 12, 19), date(2026, 12, 21))
            bounds = clock_calendar.month_bounds(2026, 12)
        self.assertEqual(grid['weekdays'], ['Mo', 'Tu', 'We', 'Th', 'Fr', 'Sa', 'Su'])
        # Dec 1, 2026 is a Tuesday, so Monday Nov 30 is cell 0
        self.assertEqual([grid['cells'][index]['date'] for index in (0, 1, 41)], ['2026-11-30', '2026-12-01', '2027-01-10'])
        self.assertEqual(bounds, (date(2026, 11, 30), date(2027, 1, 10)))
        with patch.object(clock_calendar.clock_format, 'first_weekday', return_value=6):       # Egypt
            grid = clock_calendar.build_month_grid(2026, 12, date(2026, 12, 19), date(2026, 12, 21))
        self.assertEqual((grid['weekdays'][0], grid['cells'][0]['date']), ('Sa', '2026-11-28'))

    @patch.object(clock_calendar.clock_format, 'first_weekday', return_value=0)
    def test_month_grid_steady_42_cells_and_stepping(self, _sunday):
        grid = clock_calendar.build_month_grid(
            2026, 12, date(2026, 12, 19), date(2026, 12, 21), {'2026-12-21', '2026-12-25'}
        )
        self.assertEqual(grid['monthTitle'], 'December 2026')
        self.assertEqual(len(grid['cells']), 42)
        self.assertEqual(grid['weekdays'], ['Su', 'Mo', 'Tu', 'We', 'Th', 'Fr', 'Sa'])
        # Dec 1, 2026 is Tuesday -> Sunday Nov 29 is cell 0
        self.assertEqual(grid['cells'][0]['date'], '2026-11-29')
        self.assertFalse(grid['cells'][0]['inMonth'])
        self.assertEqual(grid['cells'][2]['date'], '2026-12-01')
        self.assertTrue(grid['cells'][2]['inMonth'])
        today_cell = next(c for c in grid['cells'] if c['date'] == '2026-12-19')
        self.assertTrue(today_cell['isToday'])
        self.assertFalse(today_cell['isSelected'])
        sel_cell = next(c for c in grid['cells'] if c['date'] == '2026-12-21')
        self.assertTrue(sel_cell['isSelected'])
        self.assertTrue(sel_cell['hasEvents'])
        self.assertEqual(clock_calendar.step_month(2026, 12, 1), (2027, 1))
        self.assertEqual(clock_calendar.step_month(2027, 1, -1), (2026, 12))

    def test_reads_simpleagenda_read_only_and_respects_hidden_and_corruption(self):
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp)
            store_dir = home / 'GNUstep' / 'Library' / 'SimpleAgenda'
            defaults_dir = home / 'GNUstep' / 'Defaults'
            store_dir.mkdir(parents=True)
            defaults_dir.mkdir(parents=True)

            studio = store_dir / 'Studio'
            studio.write_bytes(_make_simpleagenda_archive([
                {'title': 'Morning standup', 'uid': 's1', 'icalTime': '20261219T093000', 'duration': 30, 'location': 'Room A'},
                {'title': 'Studio holiday', 'uid': 's2', 'icalTime': '20261219', 'duration': 1440, 'allDay': True},
                {'title': 'Design critique', 'uid': 's3', 'icalTime': '20261219T113000', 'duration': 90},
                {'title': 'Client call', 'uid': 's4', 'icalTime': '20261219T140000', 'duration': 60},
                {'title': 'Late review', 'uid': 's5', 'icalTime': '20261219T160000', 'duration': 30},
                {'title': 'Weekly sync', 'uid': 'rec1', 'icalTime': '20261205T100000', 'duration': 60, 'rrule': 'FREQ=WEEKLY;COUNT=4'},
                {'title': 'Moved sync', 'uid': 'LumenOccurrence-2026-12-19-rec1', 'icalTime': '20261219T150000', 'duration': 45},
            ]))
            before = studio.read_bytes()
            hidden_store = store_dir / 'Private'
            hidden_store.write_bytes(_make_simpleagenda_archive([
                {'title': 'Hidden item', 'icalTime': '20261219T080000', 'duration': 30},
            ]))
            (store_dir / 'Corrupt').write_bytes(b'not a plist at all')
            (defaults_dir / 'SimpleAgenda.plist').write_bytes(
                plistlib.dumps({'LumenCalendarHidden': ['local:Private']})
            )

            events = clock_calendar.read_local_events_in_range(date(2026, 12, 1), date(2026, 12, 31), home=home)
            titles = {e['title'] for e in events}
            self.assertIn('Morning standup', titles)
            self.assertIn('Moved sync', titles)
            self.assertNotIn('Hidden item', titles)
            # Shadowed occurrence for 2026-12-19 replaced Weekly sync with Moved sync
            dec19_weekly = [e for e in events if e['title'] == 'Weekly sync' and e['firstDate'] == date(2026, 12, 19)]
            self.assertEqual(dec19_weekly, [])
            self.assertEqual(studio.read_bytes(), before)

            st = clock_calendar.build_state(
                today=date(2026, 12, 19),
                selected_day=date(2026, 12, 19),
                year=2026,
                month=12,
                events=events,
                now=datetime(2026, 12, 19, 9, 0, tzinfo=timezone(timedelta(hours=-6), 'CST')),
            )
            self.assertEqual(st['events'][0]['title'], 'Studio holiday')
            self.assertEqual(st['events'][0]['time'], 'All day')
            self.assertEqual(st['events'][1]['title'], 'Morning standup')
            self.assertEqual(st['events'][1]['time'], '9:30 \u2013 10:00 AM')
            self.assertEqual(st['events'][2]['title'], 'Design critique')
            self.assertEqual(st['events'][2]['time'], '11:30 AM \u2013 1:00 PM')
            self.assertEqual(len(st['events']), 4)
            self.assertEqual(st['moreCount'], 2)

            empty = clock_calendar.build_state(
                today=date(2026, 12, 19),
                selected_day=date(2026, 12, 22),
                year=2026,
                month=12,
                events=events,
            )
            self.assertEqual(empty['events'], [])
            self.assertEqual(empty['emptyText'], 'No events scheduled')

    def test_reads_lumencalendar_ics_stores_and_hidden_defaults(self):
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp)
            ics_dir = home / 'GNUstep' / 'Library' / 'LumenCalendar' / 'Stores'
            defaults_dir = home / 'GNUstep' / 'Defaults'
            ics_dir.mkdir(parents=True)
            defaults_dir.mkdir(parents=True)

            (ics_dir / 'Studio.ics').write_text(
                'BEGIN:VCALENDAR\r\n'
                'VERSION:2.0\r\n'
                'BEGIN:VEVENT\r\n'
                'UID:ics-1\r\n'
                'SUMMARY:Creative review\r\n'
                'DTSTART:20261214T093000\r\n'
                'DURATION:PT45M\r\n'
                'BEGIN:VALARM\r\n'
                'ACTION:DISPLAY\r\n'
                'TRIGGER:-PT30M\r\n'
                'END:VALARM\r\n'
                'END:VEVENT\r\n'
                'BEGIN:VEVENT\r\n'
                'UID:ics-allday\r\n'
                'SUMMARY:Exhibition opening\r\n'
                'DTSTART;VALUE=DATE:20261214\r\n'
                'END:VEVENT\r\n'
                'END:VCALENDAR\r\n',
                encoding='utf-8',
            )
            (ics_dir / 'Hidden.ics').write_text(
                'BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\nUID:h1\r\nSUMMARY:Secret\r\nDTSTART:20261214T120000\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n',
                encoding='utf-8',
            )
            (defaults_dir / 'LumenCalendar.plist').write_bytes(
                plistlib.dumps({'LumenCalendarHidden': ['local:Hidden']})
            )

            events = clock_calendar.read_local_events_in_range(date(2026, 12, 1), date(2026, 12, 31), home=home)
            self.assertEqual([e['title'] for e in events], ['Creative review', 'Exhibition opening'])
            st = clock_calendar.build_state(
                today=date(2026, 12, 14),
                selected_day=date(2026, 12, 14),
                year=2026,
                month=12,
                events=events,
            )
            self.assertEqual(st['events'][0]['title'], 'Exhibition opening')
            self.assertEqual(st['events'][0]['time'], 'All day')
            self.assertEqual(st['events'][1]['title'], 'Creative review')
            self.assertEqual(st['events'][1]['time'], '9:30 \u2013 10:15 AM')
            self.assertEqual(st['focus'], {'active': False, 'label': 'Focus', 'presets': [25, 45]})

    def test_popover_focus_session_quick_actions(self):
        from types import SimpleNamespace
        from unittest.mock import patch
        import focus_session
        from focus_session import FocusSessionController

        with tempfile.TemporaryDirectory() as tmp, patch.object(focus_session, 'GLib', None):
            base = Path(tmp)
            now_dt = datetime(2026, 12, 23, 9, 0, tzinfo=timezone.utc)
            desktop = SimpleNamespace(layers=None, notifications=SimpleNamespace(dnd=False))
            focus_ctrl = FocusSessionController(
                desktop,
                notifications=desktop.notifications,
                runtime_dir=base / 'run',
                config_home=base / 'cfg',
                home_dir=base,
                enable_socket_client=False,
            )
            desktop.focus_session = focus_ctrl
            popover = clock_calendar.CalendarPopover(desktop, now_fn=lambda: now_dt, home=base)

            idle_state = popover.state()
            self.assertFalse(idle_state['focus']['active'])
            self.assertEqual(idle_state['focus']['presets'], [25, 45])

            popover._apply_action('focusStart25')
            active_25 = popover.state()['focus']
            self.assertTrue(active_25['active'])
            self.assertEqual(active_25['remainingMinutes'], 25)
            self.assertEqual(active_25['label'], 'Focus \u00b7 25m left')
            self.assertTrue(desktop.notifications.dnd)

            popover._apply_action('focusExtend')
            extended = popover.state()['focus']
            self.assertEqual(extended['remainingMinutes'], 40)
            self.assertEqual(extended['label'], 'Focus \u00b7 40m left')

            popover._apply_action('focusStop')
            stopped = popover.state()['focus']
            self.assertFalse(stopped['active'])
            self.assertFalse(desktop.notifications.dnd)

            popover._apply_action('focusStart45')
            self.assertEqual(popover.state()['focus']['remainingMinutes'], 45)
            focus_ctrl.shutdown()


if __name__ == '__main__':
    unittest.main()
