# SPDX-License-Identifier: GPL-2.0-or-later
"""Owner-only inbox with a disposable notification store and terminal."""
import curses
import json
import os
import sys
from types import SimpleNamespace as NS
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import console_inbox as inbox
import console_inbox_service as service
from console_art import Palette
from console_rich import width
from notifications import Store


class InboxTests(unittest.TestCase):
    def setUp(self):
        self.store = Store()
        self.store.private = Mock(return_value=False)
        self.store.signal = Mock()
        self.desktop = NS(notifications=self.store, capture=NS(locked=Mock(return_value=False)),
                          file_manager=NS(_session_modal_blocking=Mock(return_value=False)))
        self.view = NS(palette=Palette('mono'), screen=Mock(), record='', set_line=Mock(), sweep=Mock())
        self.rpc = self.enterContext(patch.object(inbox.console_cli, 'rpc', side_effect=self.call))

    def tearDown(self):
        for entry in list(self.store.entries.values()):
            self.store.close(entry)

    def call(self, argv):
        self.assertEqual(argv[0], '_inbox')
        result = service.handle(self.desktop, argv[1:])
        self.assertLessEqual(len(json.dumps(dict(result=result))), service.REPLY_LIMIT)
        return result

    def send(self, summary='Proof', body='North Shore', app='Mail', replace=0, **hints):
        ident = self.store.notify(':1.96', app, replace, '', summary, body, ['do-private', 'Hidden action'],
                                  hints, -1)
        return self.store.entries[ident]

    def draw(self, panel, w=84, h=20):
        lines = [[' '] * w for _ in range(h)]

        def put(y, x, text, style='text'):
            self.assertTrue(0 <= y < h and 0 <= x < w-1 and x+width(text) <= w-1, (x, y, text))
            if isinstance(style, str):
                self.assertIn(style, self.view.palette.styles)
            lines[y][x:x+len(text)] = text

        panel.draw(self.view, put, h, w)
        return '\n'.join(''.join(line).rstrip() for line in lines)

    def test_route_and_query_stay_local(self):
        self.send('Invitation', 'Planning', app='Calendar')
        alert = self.send()
        for raw in ('/notifications open', 'silence notifications for 30 minutes', 'quiet off',
                    'dismiss my notifications', 'find a file about notifications'):
            self.assertFalse(inbox.route(self.view, raw))
        self.assertTrue(inbox.route(self.view, 'Please find my notifications about north shore?'))
        panel = self.view.panel
        self.assertEqual(len(panel.browser.visible), 1)
        self.assertNotIn('north', str(self.rpc.call_args_list))
        self.rpc.reset_mock()
        panel.key(self.view, '\x1b')
        panel.paste('calendar')
        self.assertIn('Invitation', self.draw(panel))
        panel.key(self.view, '\x15')
        panel.key(self.view, '\n')
        self.assertIn('North Shore', self.draw(panel, 24, 12))
        self.assertFalse(alert.seen)
        self.rpc.assert_not_called()
        self.store.signal.assert_not_called()
        panel.key(self.view, curses.KEY_LEFT)
        self.assertEqual(panel.key(self.view, '\x1b'), 'back')
        panel.close()
        self.assertFalse(panel.browser or panel.rows or panel.next_tick)

    def test_current_and_last_quiet_period_are_not_quiet_section(self):
        self.send('Before')
        self.store.dnd = True
        self.send('Low priority', urgency=0)
        self.send('Brief', transient=True)
        self.send('Already seen').seen = True
        self.store.snooze(self.send('Later'), 15)
        events = [self.send(f'Alert {i}') for i in range(5)]
        self.assertTrue(inbox.route(self.view, 'What did I miss while notifications were silenced?'))
        panel = self.view.panel
        self.assertEqual(len(panel.browser.visible), 5)
        self.assertIn('While quiet', self.draw(panel))
        self.store.dnd = False
        self.send('After')
        self.store.close(events[0])
        self.send('Replacement', replace=events[1].id)
        events[2].seen = True
        self.store.snooze(events[3], 60)
        panel.refresh(admit=True)
        self.assertEqual([item.label for item in panel.browser.visible], ['Mail · Alert 4'])
        self.assertIn('Last quiet period', self.draw(panel))
        panel.key(self.view, curses.KEY_BTAB)
        self.assertIn('Before', self.draw(panel))
        self.store.dnd = True
        single = self.send('Only one')
        self.store.dnd = False
        self.assertEqual(self.store.quiet_entries(), [single])
        self.store.clear_all()
        self.assertFalse(self.store.quiet_entries())

    def test_redaction_and_omission_before_transport(self):
        self.send('Keep this out', app='KeePassXC')
        self.send('Private browsing')
        self.send('Verification code', '628104')
        self.send('Your code is 934657')
        self.send('password:', 'field-secret')
        self.send('New\x1b\u202e alert', 'token=sample-secret\nBearer abcdefghijk')
        self.send('Offer', 'https://me:my-password@example.test/', 'password=app-secret')
        self.send('Temporary', transient=True)
        panel = inbox.Inbox(self.view, [])
        self.assertEqual(len(panel.rows), 5)
        output = json.dumps(panel.rows, ensure_ascii=False)
        self.assertIn('[redacted]', output)
        for hidden in ('Keep this out', 'Private browsing', '628104', '934657', 'field-secret',
                       '\x1b', '\u202e', 'sample-secret',
                       'abcdefghijk', 'my-password', 'app-secret', 'do-private', 'Hidden action',
                       'Temporary', ':1.96', 'owner', 'stable', 'opens', 'mail_target'):
            self.assertNotIn(hidden, output)

    def test_search_input_and_recording(self):
        self.view.record = 'Example'
        with self.assertRaises(ValueError):
            inbox.route(self.view, 'show notifications')
        self.view.record = ''
        for query in ('token=abc123', 'x'*129, '\x1b[2J'):
            with self.assertRaises(ValueError):
                inbox.Inbox(self.view, [query])
        self.rpc.assert_not_called()
        panel = inbox.Inbox(self.view, [])
        panel.paste('password=abc123')
        self.assertEqual(panel.browser.query, '')

    def test_filter_cycle_and_detail_scroll(self):
        self.send('Report', 'Notes '*100 + 'Last line', urgency=0)
        self.send('High priority', urgency=2)
        panel = inbox.Inbox(self.view, [])
        for scope in ('Missed', 'Needs attention', 'New', 'Later', 'Quiet'):
            panel.key(self.view, '\t')
            self.assertEqual(panel.scope, scope)
            self.draw(panel, 24, 12)
        self.assertEqual(len(panel.browser.visible), 1)
        with patch.object(curses, 'getmouse', return_value=(0, 4, 4, 0, curses.BUTTON1_DOUBLE_CLICKED)):
            panel.key(self.view, curses.KEY_MOUSE)
        self.assertNotIn('Last line', self.draw(panel, 24, 12))
        panel.key(self.view, curses.KEY_END)
        self.assertIn('Last line', self.draw(panel, 24, 12))
        panel.key(self.view, curses.KEY_HOME)
        self.assertIn('Report', self.draw(panel, 24, 12))

    def test_packet_budget_with_large_wide_messages(self):
        for i in range(4):
            self.send('🌙'*512, '🌙'*8192)
        panel = inbox.Inbox(self.view, [])
        self.assertEqual(len(panel.rows), 4)
        self.assertTrue(all(row['body'].endswith('…') for row in panel.rows.values()))
        self.assertGreaterEqual(self.rpc.call_count, 5)
        self.rpc.reset_mock()
        panel.refresh()
        self.rpc.assert_called_once_with(['_inbox'])

    def test_review_is_explicit_and_targets_one_row(self):
        first, target = self.send('First'), self.send('Second')
        panel = inbox.Inbox(self.view, [])
        self.draw(panel)
        with patch.object(curses, 'getmouse', return_value=(0, 4, 4, 0, curses.BUTTON3_CLICKED)):
            panel.key(self.view, curses.KEY_MOUSE)
        self.assertIn('Dismiss…', self.draw(panel, 24, 12))
        panel.key(self.view, curses.KEY_DOWN)
        panel.key(self.view, '\n')
        self.assertIn('Dismiss this alert?', self.draw(panel, 24, 12))
        panel.paste('y\n')
        panel.key(self.view, '\n')
        panel.key(self.view, '\x1b')
        panel.key(self.view, 'y')
        self.assertTrue(self.store.live(target))
        panel.key(self.view, '\x15')
        panel.key(self.view, curses.KEY_DC)
        new = self.send('New arrival')
        panel.refresh()
        self.assertEqual(panel.pending, 1)
        panel.key(self.view, 'y')
        self.assertTrue(self.store.live(first) and self.store.live(new))
        self.assertFalse(self.store.live(target))
        self.store.signal.assert_called_once_with(':1.96', 'NotificationClosed', '(uu)', target.id, 2)
        panel.key(self.view, '\x12')
        self.assertIn('New arrival', self.draw(panel))

    def test_stale_review_and_replaced_menu(self):
        old = self.send()
        panel = inbox.Inbox(self.view, [])
        panel.key(self.view, curses.KEY_DC)
        new = self.send(replace=old.id)
        new.when = old.when
        panel.key(self.view, 'y')
        self.assertTrue(self.store.live(new))
        self.assertFalse(panel.review or panel.browser.selected)
        panel.key(self.view, '\x12')
        panel.key(self.view, curses.KEY_RIGHT)
        self.assertTrue(panel.browser.stack)
        new.seen = True
        panel.refresh()
        self.assertFalse(panel.browser.stack or panel.browser.selected)
        panel.key(self.view, curses.KEY_RIGHT)
        panel.key(self.view, '\n')
        self.assertIsNone(panel.detail)
        self.store.signal.assert_not_called()

    def test_protected_and_forged_actions(self):
        alert = self.send('Warning', urgency=2)
        panel = inbox.Inbox(self.view, [])
        panel.key(self.view, curses.KEY_DC)
        self.assertIsNone(panel.review)
        for key in (panel.browser.selected, str(alert.id), 'forged'):
            self.assertFalse(self.call(['_inbox', 'dismiss', key])['dismissed'])
        for args in (['dismiss'], ['dismiss', 'a', 'b'], ['open', 'a'], ['clear'], ['read']):
            with self.assertRaises(ValueError):
                service.handle(self.desktop, args)
        self.assertTrue(self.store.live(alert))

    def test_privacy_change_clears_review_and_query(self):
        entry = self.send()
        for gate in (self.store.private, self.desktop.capture.locked, self.desktop.file_manager._session_modal_blocking):
            panel = inbox.Inbox(self.view, ['North'])
            panel.key(self.view, curses.KEY_DC)
            key = panel.review
            gate.return_value = True
            self.assertEqual(self.call(['_inbox', 'read', key]), {'redacted': True})
            panel.key(self.view, 'y')
            self.assertIsNone(panel.browser)
            self.assertFalse(panel.rows or panel.review)
            self.assertNotIn('North', self.draw(panel, 24, 12))
            gate.return_value = False
            panel.key(self.view, '\x12')
            self.assertEqual(panel.browser.query, '')
            self.assertTrue(self.store.live(entry))
        self.store.private.side_effect = [False, True]
        self.assertEqual(self.call(['_inbox', 'dismiss', key]), {'redacted': True})
        self.assertTrue(self.store.live(entry))
        self.store.private.side_effect = [False, True]
        self.assertEqual(self.call(['_inbox', 'read', key]), {'redacted': True})

    def test_no_mcp_or_fallback_on_disconnect(self):
        self.send()
        with patch.dict(os.environ, LUMEN_MCP_SESSION_TOKEN='sample'):
            self.assertEqual(service.handle(self.desktop, []), {'redacted': True})
            self.assertIsNone(inbox.Inbox(self.view, []).browser)
            self.rpc.assert_not_called()
        panel = inbox.Inbox(self.view, [])
        panel.key(self.view, '\n')
        self.rpc.side_effect = RuntimeError('sensitive connection detail')
        panel.refresh()
        self.assertIsNone(panel.detail)
        self.assertNotIn('sensitive', self.draw(panel))
        self.assertFalse(panel.rows)
