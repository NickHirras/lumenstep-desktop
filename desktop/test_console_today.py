# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise Today against private fixtures and an isolated native Focus controller."""
import curses
from datetime import datetime, timedelta
import json
import os
from pathlib import Path
import plistlib
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate()

from console_art import Palette
import console_board
from console_rich import width
import console_today as today
import console_today_service as service
import console_today_sources as sources
import focus_session


class TodayTests(unittest.TestCase):
    def setUp(self):
        root = self.enterContext(tempfile.TemporaryDirectory())
        self.root = Path(root)
        self.mail = self.root/'Mailboxes'
        self.stores = self.root/'GNUstep/Library/LumenCalendar/Stores'
        self.items = self.root/'lumenstep/today/items.json'
        self.enterContext(patch.dict(os.environ, HOME=root, XDG_STATE_HOME=root, XDG_RUNTIME_DIR=root,
                                     XDG_CONFIG_HOME=root, LUMEN_MAIL_LOCAL_DIR=str(self.mail),
                                     LUMEN_MCP_SESSION_TOKEN='', NO_COLOR='1'))
        self.enterContext(patch.object(focus_session, 'GLib', None))
        self.focus = focus_session.FocusSessionController(enable_socket_client=False)
        self.addCleanup(self.focus.shutdown)
        self.state = dict(sharing=False, personal=True, personal_login=True, new=3)
        self.desktop = SimpleNamespace(focus_session=self.focus,
            capture=SimpleNamespace(locked=lambda: self.state.get('locked', False)),
            notifications=SimpleNamespace(private=lambda: self.state['sharing'], notify=Mock()))
        self.view = SimpleNamespace(record=False, screen=Mock(), sweep=Mock(), set_line=Mock(),
                                    palette=Palette('mono'), browser=None)
        self.fetch = self.enterContext(patch.object(today, '_fetch', return_value=self.state))
        self.rpc = self.enterContext(patch('console_cli.rpc', side_effect=self.serve))

    def serve(self, args):
        self.assertEqual(args[0], '_today')
        return service.handle(self.desktop, args[1:])

    def draw(self, panel, h=24, w=80):
        cells = [[' ']*w for _ in range(h)]
        def put(y, x, value, style):
            self.assertIn(y, range(h))
            self.assertGreaterEqual(x, 0)
            self.assertLess(x+width(value), w, (y, x, value))
            self.assertTrue(value.isprintable(), repr(value))
            if isinstance(style, str):
                self.assertIn(style, self.view.palette.styles)
            for c in value:
                cells[y][x] = c
                x += width(c)
        panel.draw(self.view, put, h, w)
        return '\n'.join(''.join(row).rstrip() for row in cells)

    def seed(self):
        self.mail.mkdir()
        self.stores.mkdir(parents=True)
        day = (datetime.now()+timedelta(days=1)).strftime('%Y%m%d')
        (self.stores/'Studio.ics').write_text(
            f'BEGIN:VCALENDAR\nBEGIN:VEVENT\nUID:s1\nDTSTART:{day}T143000\nDURATION:PT1H\n'
            'SUMMARY:Project kickoff\nLOCATION:Studio A\nATTENDEE:mailto:sarah@example.test\n'
            'DESCRIPTION:Bring the spe\n cification\nBEGIN:VALARM\nDESCRIPTION:Alarm only\n'
            'END:VALARM\nEND:VEVENT\nEND:VCALENDAR\n')
        (self.mail/'Inbox').write_bytes(
            b'From x Tue Mar 10 08:00:00 2026\nFrom: Sarah <sarah@example.test>\n'
            b'Subject: Project brief\nMessage-ID: <one>\nStatus: RO\n\n'
            b'Please bring the demo\nFrom the desk of Sarah\npassword=secretvalue\n'
            b'From x Tue Mar 10 09:00:00 2026\nFrom: Bob\nSubject: Project for Sarah\n\nRead this\n')
        (self.mail/'.lumen-flags.plist').write_bytes(plistlib.dumps({
            'Inbox': {'<one>': {'unread': True}, 'idx:1': {'unread': False}}}))

    def test_routes(self):
        self.seed()
        for raw, mode in (("what's on my schedule tomorrow?", 'tomorrow'),
                          ('Show my calendar today', 'today'),
                          ('prepare me for my next meeting', 'prep'),
                          ('what are my outstanding tasks?', 'tasks'),
                          ('find the email from Sarah about the project', 'mail'),
                          ('show unread mail', 'unread'),
                          ('remind me to review the release at 4pm', 'reminders'),
                          ('start a focus timer for 15 minutes', 'focus')):
            self.assertTrue(today.route(self.view, raw), raw)
            self.assertEqual(self.view.panel.mode, mode)
            self.assertIsNone(self.view.last)
            self.view.set_line.assert_called_with('')
            self.view.panel.close()
        for raw in ('find my files', 'find downloaded PDFs today', '/today', '/mail', 'hello', 'open Mail',
                    'remind me to do this\n/theme dark', 'start focus for 20 minutes and quit'):
            self.assertIsNone(today.request(raw), raw)
        self.assertFalse(self.items.exists())
        self.assertFalse(self.focus.status()['active'])

    def test_event_prep_and_visibility(self):
        self.seed()
        panel = today.Today(self.view, ['prep'])
        self.assertIn('Project kickoff', self.draw(panel))
        panel.key(self.view, '\n')
        preview = self.draw(panel)
        for phrase in ('Bring the specification', 'Studio A', 'sarah@example.test', 'Mail · Project brief'):
            self.assertIn(phrase, preview)
        self.assertNotIn('Alarm only', preview)
        defaults = self.root/'GNUstep/Defaults'
        defaults.mkdir()
        (defaults/'LumenCalendar.plist').write_bytes(plistlib.dumps({'LumenCalendarHidden': ['local:Studio']}))
        panel.key(self.view, '\x1b')
        self.assertFalse(panel.rows)
        self.assertNotIn('Project kickoff', self.draw(panel))
        (defaults/'LumenCalendar.plist').write_bytes(b'damaged')
        panel.refresh()
        self.assertIn('unavailable', self.draw(panel))
        self.assertFalse(panel.rows)

    def test_recurrence_overnight_and_all_day(self):
        self.stores.mkdir(parents=True)
        (self.stores/'Local.ics').write_text(
            'BEGIN:VEVENT\nDTSTART:20260101T230000\nDTEND:20260102T010000\n'
            'SUMMARY:Shift\nRRULE:FREQ=DAILY;COUNT=4\nEXDATE:20260103T230000\nEND:VEVENT\n'
            'BEGIN:VEVENT\nDTSTART;VALUE=DATE:20260104\nSUMMARY:Birthday\nEND:VEVENT\n'
            'BEGIN:VEVENT\nDTSTART:20260103T140000\nSTATUS:CANCELLED\nSUMMARY:No\nEND:VEVENT\n')
        day = datetime(2026, 1, 3).date()
        events, partial = sources.agenda(day)
        self.assertFalse(partial)
        self.assertEqual([e.title for e in events if e.on(day)], ['Shift'])
        self.assertEqual([e.title for e in events if e.on(day+timedelta(days=1))], ['Birthday', 'Shift'])

    def test_mail_flags_sender_and_preview(self):
        self.seed()
        before = {p: p.read_bytes() for p in self.mail.iterdir()}
        for mode in (['unread'], ['mail', 'from Sarah about the project']):
            panel = today.Today(self.view, mode)
            screen = self.draw(panel)
            self.assertIn('● Project brief', screen)
            self.assertNotIn('Project for Sarah', screen)
            panel.key(self.view, '\n')
            text = self.draw(panel)
            self.assertIn('Please bring the demo', text)
            self.assertNotIn('secretvalue', text)
            self.assertNotIn('<one>', text)
            panel.close()
        self.assertIn('Project for Sarah', self.draw(today.Today(self.view, ['mail', 'read this'])))
        self.assertEqual(before, {p: p.read_bytes() for p in self.mail.iterdir()})

    def test_bad_sources_no_links(self):
        self.seed()
        self.mail.rename(self.root/'real')
        self.mail.symlink_to(self.root/'real')
        (self.stores/'Studio.ics').rename(self.root/'data')
        (self.stores/'Studio.ics').symlink_to(self.root/'data')
        panel = today.Today(self.view, [])
        screen = self.draw(panel)
        self.assertNotIn('Project', screen)
        self.assertIn('Partial calendar', screen)
        self.assertIn('No accessible local mailbox', screen)
        self.assertFalse(self.items.exists())

    def test_review_cancel_save_complete_and_stale(self):
        args = ['remind', 'Review release in 20 minutes']
        panel = today.Today(self.view, args)
        panel.key(self.view, 'y')  # no review drawn
        self.assertFalse(self.items.exists())
        self.assertIn('Review release', self.draw(panel))
        panel.key(self.view, '\n')
        panel.key(self.view, '\x1b')
        self.assertFalse(self.items.exists())
        panel = today.Today(self.view, args)
        self.draw(panel)
        panel.key(self.view, 'y')
        self.assertIn('Saved locally', self.draw(panel))
        self.assertEqual(self.items.stat().st_mode & 0o777, 0o600)
        self.assertEqual(self.items.parent.stat().st_mode & 0o777, 0o700)
        panel.key(self.view, '\n')
        self.draw(panel)
        other = today.Today(self.view, ['task', 'Call Alex'])
        self.draw(other)
        other.key(self.view, 'y')
        panel.key(self.view, 'y')
        self.assertIn('Unconfirmed', panel.note)
        self.assertEqual(len(service.handle(self.desktop, ['items'])['items']), 2)
        panel.key(self.view, '\n')
        self.draw(panel)
        panel.key(self.view, 'y')
        self.assertIn('Marked done', panel.note)
        self.assertNotIn('Review release', self.items.read_text())
        self.assertIn('Call Alex', self.items.read_text())

    def test_tick_claim_and_unlock(self):
        self.assertTrue(service.tick(self.desktop))
        self.assertFalse(self.items.parent.exists())
        service.handle(self.desktop, ['add', 'empty', str(int(datetime.now().timestamp())+120), 'Private task'])
        notify = self.desktop.notifications.notify
        service.tick(self.desktop)
        notify.assert_not_called()
        with patch.object(service.time, 'time', return_value=datetime.now().timestamp()+180):
            self.state['sharing'] = True
            service.tick(self.desktop)
            notify.assert_not_called()
            self.state['sharing'] = False
            service.tick(self.desktop)
            service.tick(self.desktop)
        notify.assert_called_once()
        self.assertNotIn('Private task', repr(notify.call_args))
        self.assertTrue(service.handle(self.desktop, ['items'])['items'][0]['claimed'])
        self.items.chmod(0o644)
        self.assertTrue(service.tick(self.desktop))
        with self.assertRaises(ValueError):
            service.handle(self.desktop, ['items'])

    def test_full_list_survives_and_board_drafts_are_read_only(self):
        board = console_board._blank()
        board['tasks'] = [dict(text='Call supplier', refs=None, after=None),
                          dict(text='Already submitted', refs=[], after=None)]
        console_board._save('Launch', None, board)
        panel = today.Today(self.view, ['tasks'])
        self.assertIn('Call supplier', self.draw(panel))
        self.assertNotIn('Already submitted', self.draw(panel))
        panel.key(self.view, '\n')
        self.assertFalse(panel.review)
        self.assertFalse(self.items.exists())
        for i in range(128):
            data = service.handle(self.desktop, ['items'])
            try:
                service.handle(self.desktop, ['add', data['revision'], '0', '📋'*240])
            except ValueError:
                break
        self.assertGreater(i, 1)
        self.assertLess(i, 127)
        result = service.handle(self.desktop, ['items'])
        self.assertEqual(len(result['items']), i)
        self.assertLess(len(json.dumps(dict(result=result))), service.REPLY_LIMIT)

    def test_constrained_review_and_invalid_data(self):
        panel = today.Today(self.view, ['task', '文'*120])
        self.assertIn('More', self.draw(panel, 7, 24))
        panel.key(self.view, 'y')
        self.assertFalse(self.items.exists())
        panel.key(self.view, curses.KEY_END)
        self.assertIn('y Confirm', self.draw(panel, 7, 24))
        panel.key(self.view, 'y')
        self.assertEqual(service.handle(self.desktop, ['items'])['items'][0]['text'], '文'*120)
        for text in ('token=12345678', 'password=oops', 'hide\u202ethis', 'first\nsecond'):
            with self.assertRaises(ValueError):
                service.validate(text)
        self.items.write_text('not json')
        self.assertTrue(service.tick(self.desktop))
        self.assertIn('unavailable', self.draw(today.Today(self.view, ['tasks'])))
        self.assertEqual(self.items.read_text(), 'not json')

    def test_foreground_refresh_and_hidden_detail(self):
        self.seed()
        panel = today.Today(self.view, ['mail'])
        self.view.workspace = SimpleNamespace(visible=lambda view: False)
        self.fetch.reset_mock()
        panel.refresh()
        self.fetch.assert_not_called()
        self.view.workspace = None
        panel.key(self.view, '\n')
        self.assertIn('Project', self.draw(panel))
        self.state['locked'] = True
        panel.refresh()
        self.assertFalse(panel.detail or panel.rows)
        self.assertNotIn('Project', self.draw(panel))

    def test_focus_and_changed_target(self):
        panel = today.Today(self.view, ['focus', '17'])
        self.assertIn('17 minutes', self.draw(panel))
        self.assertFalse(self.focus.status()['active'])
        panel.key(self.view, 'y')
        self.assertEqual(self.focus.status()['duration_minutes'], 17)
        panel.key(self.view, '\n')
        self.draw(panel)
        self.focus.start(duration_minutes=12)
        panel.key(self.view, 'y')
        self.assertEqual(self.focus.status()['duration_minutes'], 12)
        self.assertIn('Unconfirmed', panel.note)
        panel.key(self.view, curses.KEY_DOWN)
        panel.key(self.view, '\n')
        self.draw(panel)
        panel.key(self.view, 'y')
        self.assertFalse(self.focus.status()['active'])

    def test_privacy_before_after_and_during_review(self):
        self.seed()
        with patch.dict(os.environ, LUMEN_MCP_SESSION_TOKEN='agent'):
            with self.assertRaises(ValueError):
                today.Today(self.view, ['mail'])
            with self.assertRaises(ValueError):
                service.handle(self.desktop, ['items'])
            self.fetch.assert_not_called()
        panel = today.Today(self.view, ['task', 'Do not save'])
        self.draw(panel)
        self.state['sharing'] = True
        panel.key(self.view, 'y')
        self.assertFalse(self.items.exists())
        self.assertFalse(panel.rows or panel.review or panel.detail)
        self.state['sharing'] = False
        self.fetch.side_effect = [self.state, dict(self.state, sharing=True)]
        panel = today.Today(self.view, ['mail', 'Sarah'])
        self.assertIn('Hidden', self.draw(panel))
        self.assertFalse(panel.rows or panel.query or panel.collection())

    def test_time_validation(self):
        now = datetime(2026, 1, 1, 18, 30)
        for text in ('review at 4pm', 'review tomorrow at 16:00', 'review at 4:00 pm tomorrow'):
            task, due = today.reminder(text, now)
            self.assertEqual(task, 'review')
            self.assertEqual(datetime.fromtimestamp(due), datetime(2026, 1, 2, 16))
        for text in ('review at 4', 'review at 4pm today', 'review at 13pm', 'review at 24:00', 'review in 0 minutes'):
            with self.assertRaises(ValueError, msg=text):
                today.reminder(text, now)

    def test_compact_pointer_stable_selection_and_inbox(self):
        self.seed()
        panel = today.Today(self.view, [])
        self.fetch.reset_mock()
        for w, h in ((24, 7), (32, 12), (48, 16), (75, 25), (108, 30)):
            for key in (curses.KEY_END, curses.KEY_HOME, curses.KEY_DOWN):
                panel.key(self.view, key)
                self.assertIn('›', self.draw(panel, h, w))
                self.assertIn(panel.selected, panel.cells.values())
        self.fetch.assert_not_called()
        y = next(y for y, key in panel.cells.items() if key == 'inbox')
        with patch('curses.getmouse', return_value=(0, 4, y, 0, curses.BUTTON3_CLICKED)):
            self.assertEqual(panel.key(self.view, curses.KEY_MOUSE), 'actions')
        self.assertEqual(panel.key(self.view, '\n')[1].line, '/inbox')
        panel = today.Today(self.view, ['mail'])
        (self.mail/'Inbox').unlink()
        panel.refresh()
        self.assertEqual(panel.index, -1)
        self.assertIsNone(panel.key(self.view, '\n'))
        self.assertFalse(panel.detail)
