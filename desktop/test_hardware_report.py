# SPDX-License-Identifier: GPL-2.0-or-later
"""The hardware report in System Settings, against Welcome's own helper and sender.

The helper and the sender are the ones that ship. The computer is a made-up
folder, the home is a temporary one and the form is welcome/test/fake-form on
this computer alone, so nothing here reads a real account or posts anywhere.
"""
from __future__ import annotations

import datetime
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import hardware_report

WELCOME = Path(__file__).resolve().parent.parent / 'welcome'


class WithStandIns(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.work = Path(folder.name)
        (self.work / 'home').mkdir()
        self.model = self.work / 'computer/sys/class/dmi/id/product_name'
        self.model.parent.mkdir(parents=True)
        self.model.write_text('Aurora 14\n')
        form = subprocess.Popen([sys.executable, '-IB', str(WELCOME / 'test/fake-form'), str(self.work)],
                                stdout=subprocess.PIPE, text=True)
        self.addCleanup(self.stop, form)
        self.assertEqual(form.stdout.readline().strip(), 'ready')
        # The helper runs with this environment. No report can go to the real form.
        self.enterContext(patch.dict(os.environ, dict(
            HOME=str(self.work / 'home'), LUMEN_WELCOME_HELPER=str(WELCOME / 'helper'),
            LUMEN_WELCOME_SENDER=str(WELCOME / 'send-report'), LUMEN_WELCOME_FORM=str(self.work / 'form.json'),
            LUMEN_WELCOME_ROOT=str(self.work / 'computer'))))
        self.today = datetime.date.today().strftime('%B %-d, %Y')

    @staticmethod
    def stop(process):
        process.terminate()
        process.wait(5)
        process.stdout.close()

    def posts(self):
        try:
            return [json.loads(line)['answers'] for line in (self.work / 'posts').read_text().splitlines()]
        except OSError:
            return []


class ReportTest(WithStandIns):
    def test_the_report_is_sent_as_read_and_the_day_is_kept_until_the_computer_changes(self):
        report = hardware_report.read()
        self.assertEqual(report['sent'], '')
        self.assertTrue(report['text'].startswith('LumenStep hardware report '), report['text'])
        self.assertIn('Computer: Aurora 14\n', report['text'])
        self.assertTrue(hardware_report.send(report['text']))
        (post,) = self.posts()
        self.assertEqual(post['entry.303'], [report['text']])
        self.assertEqual(hardware_report.read(), dict(text=report['text'], sent=self.today))
        # Only the day and the two lines the form lists reports by are kept.
        record = json.loads((self.work / 'home/.config/lumenstep-hardware-report.json').read_text())
        self.assertEqual(sorted(record), ['computer', 'lumenstep', 'sent'])
        self.model.write_text('Aurora 16\n')
        self.assertEqual(hardware_report.read()['sent'], '')

    def test_a_report_that_does_not_go_is_not_remembered(self):
        (self.work / 'answer').write_text('refuse')
        text = hardware_report.read()['text']
        self.assertFalse(hardware_report.send(text))
        self.assertEqual(len(self.posts()), 1)
        self.assertEqual(hardware_report.read(), dict(text=text, sent=''))
        self.assertFalse((self.work / 'home/.config/lumenstep-hardware-report.json').exists())

    def test_without_the_helper_or_its_sender_there_is_nothing_to_offer(self):
        with patch.dict(os.environ, LUMEN_WELCOME_SENDER=str(self.work / 'no-sender')):
            self.assertEqual(hardware_report.read(), {})
        with patch.dict(os.environ, LUMEN_WELCOME_HELPER=str(self.work / 'no-helper')):
            self.assertEqual(hardware_report.read(), {})
            self.assertFalse(hardware_report.send('LumenStep hardware report 2\n'))
        self.assertEqual(self.posts(), [])

    def test_a_helper_that_answers_anything_else_offers_nothing(self):
        helper = self.work / 'helper'
        for answer in ('', 'nonsense', '[]', '{"event": "problem", "code": "send"}',
                       '{"event": "report", "text": "", "sender": true}',
                       '{"event": "report", "text": 7, "sender": true}',
                       '{"event": "report", "text": "LumenStep hardware report 2", "sender": false}'):
            helper.write_text(f"#!/bin/sh\ncat >/dev/null\necho '{answer}'\n")
            helper.chmod(0o755)
            with patch.dict(os.environ, LUMEN_WELCOME_HELPER=str(helper)):
                self.assertEqual(hardware_report.read(), {}, answer)
                self.assertFalse(hardware_report.send('LumenStep hardware report 2\n'), answer)

    def test_a_day_is_worded_and_anything_else_is_not(self):
        self.assertEqual(hardware_report.day_words('2026-12-05'), 'December 5, 2026')
        for other in ('', None, 7, 'yesterday', '2026-13-40'):
            self.assertEqual(hardware_report.day_words(other), '', other)


class BridgeTest(WithStandIns):
    """System Settings' private channel: what About asks for and what it is told."""

    def setUp(self):
        super().setUp()
        import gi
        gi.require_version('Gtk', '3.0')
        from gi.repository import GLib
        import settings
        self.settings, self.context = settings, GLib.MainContext.default()
        self.view = settings.Settings.__new__(settings.Settings)
        self.view.channel = object()
        self.view.note, self.view.note_page, self.view.last = '', 0, None
        self.view.undo, self.view.redo = [], []
        self.view.desktop, self.view.appearance, self.view.inputs = Mock(wall_pool=None), Mock(), None
        self.view.pool = None
        self.view.publish = Mock()

    def spin(self, until, seconds=20):
        deadline = time.monotonic() + seconds
        while not until() and time.monotonic() < deadline:
            self.context.iteration(False)
            time.sleep(0.01)
        return until()

    def state(self):
        return self.view.hardware_report_state().get('hardwareReport')

    def open_about(self):
        self.view.publish.reset_mock()
        self.view.dispatch(self.view.channel, ['about.refresh', ''])
        self.assertTrue(self.spin(lambda: self.view.publish.called))
        return self.state()

    def send(self, text):
        self.view.dispatch(self.view.channel, ['about.report.send', text])
        self.assertTrue(self.spin(lambda: not self.view.report_busy))
        return self.state()

    def test_about_offers_the_report_and_sending_it_shows_the_day(self):
        self.assertIsNone(self.state())
        offered = self.open_about()
        self.assertEqual((offered['sent'], offered['busy']), ('', False))
        self.view.publish.reset_mock()
        self.view.dispatch(self.view.channel, ['about.report.send', offered['text']])
        self.assertTrue(self.state()['busy'])              # the row waits
        self.view.publish.assert_called_once_with()
        self.view.dispatch(self.view.channel, ['about.report.send', offered['text']])   # a second click sends nothing more
        self.assertTrue(self.spin(lambda: not self.view.report_busy))
        self.assertEqual(self.state(), dict(text=offered['text'], sent=self.today, busy=False))
        self.assertEqual([post['entry.303'] for post in self.posts()], [[offered['text']]])
        self.assertEqual((self.view.note, self.view.note_page), ('', self.settings.PAGES['about']))
        # Sent is sent: nothing more goes while the report would say the same.
        self.assertEqual(self.send(offered['text'])['sent'], self.today)
        self.assertEqual(len(self.posts()), 1)
        # A different computer is asked about again.
        self.model.write_text('Aurora 16\n')
        self.assertEqual(self.open_about()['sent'], '')

    def test_what_is_sent_is_the_text_the_sheet_showed(self):
        shown = self.open_about()['text']
        # The computer changed while the sheet was open. The person agreed to what they read.
        self.model.write_text('Aurora 16\n')
        after = self.send(shown)
        self.assertEqual([post['entry.303'] for post in self.posts()], [[shown]])
        self.assertEqual([post['entry.101'] for post in self.posts()], [['Aurora 14']])
        self.assertIn('Computer: Aurora 16\n', after['text'])
        self.assertEqual(after['sent'], '')

    def test_a_report_that_does_not_go_changes_nothing_and_says_nothing(self):
        (self.work / 'answer').write_text('refuse')
        offered = self.open_about()
        self.assertEqual(self.send(offered['text']), offered)
        self.assertEqual(len(self.posts()), 1)
        self.assertEqual(self.view.note, '')
        # It can be tried again, and then it goes.
        (self.work / 'answer').write_text('ok')
        self.assertEqual(self.send(offered['text'])['sent'], self.today)

    def test_nothing_is_sent_that_was_not_offered(self):
        for value in ('', '   ', None, 7, ['LumenStep hardware report 2'], {'text': 'x'}):
            self.view.hardware_report = dict(text='LumenStep hardware report 2\n', sent='')
            self.view.dispatch(self.view.channel, ['about.report.send', value])
            self.assertFalse(getattr(self.view, 'report_busy', False), value)
        # Before About has read a report there is none to agree to.
        self.view.hardware_report = {}
        self.view.dispatch(self.view.channel, ['about.report.send', 'LumenStep hardware report 2\n'])
        self.assertFalse(getattr(self.view, 'report_busy', False))
        self.assertEqual(self.posts(), [])

    def test_only_an_installed_login_or_a_stand_in_offers_it(self):
        # Whether to ask is the question here, so no helper is run: an installed one is not a fixture.
        made_up = dict(text='LumenStep hardware report 2\n', sent='')
        for seated, environment, allowed in (
                (True, {}, False), (True, {'LUMEN_INSTALLED': '1'}, True),
                (False, {'LUMEN_INSTALLED': '1'}, False),       # a nested desktop on an installed computer
                (True, {'LUMEN_INSTALLED': '0'}, False),
                (False, {'LUMEN_WELCOME_HELPER': str(WELCOME / 'helper')}, True)):
            with patch.dict(os.environ, environment), patch.object(self.settings, 'PERSONAL', seated), \
                    patch.object(self.settings, 'SEAT', seated), \
                    patch.object(hardware_report, 'read', return_value=made_up) as read, \
                    patch.object(hardware_report, 'send') as send:
                for name in ('LUMEN_INSTALLED', 'LUMEN_WELCOME_HELPER'):
                    if name not in environment:
                        os.environ.pop(name, None)
                self.assertEqual(self.settings.may_send_hardware_report(), allowed, (seated, environment))
                self.view.hardware_report = {}
                self.view.dispatch(self.view.channel, ['about.refresh', ''])
                self.assertEqual(self.spin(self.state, seconds=5 if allowed else 0.3) is not None, allowed)
                self.assertEqual(read.called, allowed)
                # A report left on the page from before is not sent from a session that may not.
                self.view.hardware_report = made_up
                self.view.dispatch(self.view.channel, ['about.report.send', made_up['text']])
                self.spin(lambda: not getattr(self.view, 'report_busy', False), seconds=5)
                self.assertEqual(send.called, allowed)

if __name__ == '__main__':
    unittest.main()
