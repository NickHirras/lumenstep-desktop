# SPDX-License-Identifier: GPL-2.0-or-later
"""Offline checks for request routing, generation lifetime and the approval boundary."""
import curses
import os
import sys
import socket
import tempfile
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import console_inference as model
import console_tui as tui


class Routing(unittest.TestCase):
    def setUp(self):
        home = self.enterContext(tempfile.TemporaryDirectory())
        self.enterContext(patch.dict(os.environ, HOME=home, XDG_RUNTIME_DIR=home, NO_COLOR='1', clear=True))
        self.enterContext(patch('console_tui.execute', return_value=dict(lines=['Desk'], personal=True, dnd=False)))
        self.view = tui.Console(Mock())
        self.view.screen.getmaxyx.return_value = 24, 88
        self.private = self.enterContext(patch.object(self.view, 'private_desktop', return_value=True))
        self.rpc = self.enterContext(patch('console_tui.rpc', return_value=dict(
            revision='v1', lines=['Dark appearance'], reversible=True)))
        self.chat = self.enterContext(patch('console_chat.rpc', return_value=dict(
            revision='r1', name='Sample', mode='safe', id='t-example', messages=[], problem='', running=False)))
        self.generate = self.enterContext(patch('console_inference.Generation'))

    def submit(self, line):
        self.view.set_line(line)
        self.view.submit()

    def test_rules_first_and_only_unmatched_requests_opt_in(self):
        v = self.view
        v.prefs['local_model'] = True
        self.submit('Switch to dark mode')
        self.assertTrue(v.planner.plan.ready)
        v.key('\x1b')
        self.submit('Switch to dark mode and make some tea')
        self.assertFalse(v.planner.plan.ready)
        v.key('\x1b')
        for text in ('Cancel my alarm if it rains', 'Close all distractions', 'What is token=secret42?'):
            self.submit(text)
            v.key('\x1b')
        self.generate.assert_not_called()
        self.chat.assert_not_called()
        self.submit('Give this desktop a darker look')
        self.generate.assert_called_once_with('Give this desktop a darker look')
        v.key('\x1b')
        self.generate.return_value.close.assert_called_once()
        self.assertFalse(v.history or v.panel or v.pending)

    def test_no_implicit_send_and_two_separate_reviews(self):
        v = self.view
        raw = 'Give this desktop a darker look'
        self.submit(raw)
        self.generate.assert_not_called()
        self.chat.assert_not_called()
        v.screen.get_wch.side_effect = iter('[200~a\ry\r\x1b[201~')
        self.assertTrue(v.read_paste())
        self.chat.assert_not_called()
        v.key('a')
        self.assertEqual(v.chat.review[1][1], 'send')
        self.assertIn(raw, v.chat.review[1][-1])
        self.assertIn('Sample', v.chat.review[0])
        self.assertTrue(v.chat.handoff)
        self.assertIn('Ctrl+Y', ' '.join(text for _, text in v.chat._review_rows()))
        self.assertFalse(any(c.args[0][1] == 'send' for c in self.chat.call_args_list))
        self.private.return_value = False
        with self.assertRaisesRegex(ValueError, 'sharing'):
            v.key('y')
        self.assertIsNone(v.chat.review)
        self.assertEqual(v.line, raw)
        self.rpc.assert_not_called()

    def test_no_runtime_still_offers_examples_without_sending(self):
        v = self.view
        self.submit('Can I prepare my laptop for a demo?')
        self.assertIn('/help plan', v.panel.local_hint)
        self.generate.side_effect = ValueError('No local model')
        v.key('l')
        self.assertIn('No local model', v.panel.note)
        v.key('x')
        self.assertEqual(v.panel.browser.spec.title, 'Examples')
        self.chat.assert_not_called()

    def test_explicit_requests_require_safe_access(self):
        self.private.return_value = False
        with self.assertRaises(ValueError):
            self.submit('/plan assistant Give this desktop a darker look')
        self.chat.assert_not_called()
        self.private.return_value = True
        self.chat.return_value['mode'] = 'full'
        with self.assertRaisesRegex(ValueError, 'Safe Mode'):
            self.submit('/plan assistant Give this desktop a darker look')
        self.assertIsNone(self.view.chat.review)

    def test_local_proposal_stays_inert_until_approved(self):
        v = self.view
        self.submit('/plan local Give this desktop a darker look')
        self.generate.return_value.poll.return_value = [['theme', 'dark']]
        v.advance()
        self.generate.return_value.close.assert_called_once()
        self.assertFalse(v.planner or v.history or v.rows)
        self.rpc.assert_not_called()
        v.key('\n')
        self.assertEqual(v.planner.phase, 'draft')
        v.key('y')
        self.assertEqual(v.planner.phase, 'draft')
        v.key('\x1b')  # Leave the list filter started by typing y.
        v.key('\n')
        self.assertEqual(v.planner.phase, 'review')
        self.private.return_value = False
        v.key('y')
        self.assertIn('sharing', v.planner.note)
        self.assertFalse(v.planner.running)
        v.key('\x1b')
        v.key('\x1b')
        self.assertTrue(all(c.args[0][1] == 'preview' for c in self.rpc.call_args_list))
        self.chat.assert_not_called()

    def test_privacy_cancels_in_flight_inference(self):
        v = self.view
        self.submit('Give this desktop a darker look')
        v.key('l')
        self.private.return_value = False
        v.private_check = 0
        v.advance()
        self.assertIsNone(v.panel)
        self.generate.return_value.close.assert_called_once()
        self.generate.return_value.poll.assert_not_called()
        self.assertNotIn('darker look', str(v.rows))
        self.chat.assert_not_called()

    def test_compact_failure_recovery_and_pointer(self):
        v = self.view
        v.screen.getmaxyx.return_value = 12, 24
        raw = 'Give this desktop a darker look'
        self.submit(raw)
        v.draw()
        x, y = next(pos for pos, key in v.panel.buttons.items() if key == 'l')
        with patch('curses.getmouse', return_value=(0, x, y, 0, curses.BUTTON1_CLICKED)):
            v.key(curses.KEY_MOUSE)
        self.generate.return_value.poll.side_effect = ValueError('Model failed')
        v.advance()
        v.draw()
        self.assertIn('failed', v.panel.note)
        self.assertIsNone(v.deadline())
        self.generate.return_value.close.assert_called_once()
        self.chat.assert_not_called()
        v.key('e')
        self.assertEqual(v.line, raw)
        self.assertIsNone(v.panel)


class Inference(unittest.TestCase):
    def run_model(self, request, text):
        proc = Mock(returncode=0)
        proc.poll.return_value = 0
        proc.stdout.read.side_effect = [text, b'']
        with patch.object(model, '_start', return_value=proc), patch('os.set_blocking'):
            job = model.Generation(request)
            self.addCleanup(job.close)
            self.assertIsNone(job.poll())
            return job.poll()

    def test_complete_matching_steps_only(self):
        result = self.run_model('Dim the panel to 35% and mute the speakers',
                                b'/power brightness 35\n/audio mute\n``` [end of text]\n')
        self.assertEqual(result, [['power', 'brightness', '35'], ['audio', 'mute']])
        for answer in (b'/quiet 47m', b'/power brightness 25', b'/open Mail', b'/dev build',
                       b'/power brightness 47\n/open Mail', b'/theme dark', b'/quiet on', b'?'):
            with self.subTest(answer=answer), self.assertRaises(ValueError):
                self.run_model('Could we have the brightness at 47 percent?', answer+b'\n```')
        for output in (b'/quiet 45m', b'/quiet 45m\n```\nmore', b'\xff'):
            with self.assertRaises(ValueError):
                self.run_model('I need 45 minutes without alerts', output)

    def test_request_must_support_the_action(self):
        for request, reply in (('Make the desktop darker', b'/theme light'),
                               ('Bring up Editor', b'/run Editor'),
                               ('I need 40 minutes free of alerts', b'/quiet on'),
                               ('Connect my earbuds', b'/bluetooth disconnect earbuds'),
                               ('Keep my screen awake', b'/power awake agents')):
            with self.subTest(reply=reply), self.assertRaises(ValueError):
                self.run_model(request, reply+b'\n```')
        self.assertEqual(self.run_model('Make the desktop darker', b'/theme dark\n```'), [['theme', 'dark']])

    def test_managed_worker_plan_is_constrained_and_reviewed(self):
        import local_models
        with patch.object(model, 'managed_id', return_value='local-qwen'), \
                patch.object(local_models, 'generate', return_value='answer') as generate:
            self.assertEqual(model.propose('local-qwen', 'Make the desktop darker', lambda: False), 'answer')
            self.assertEqual(generate.call_args.args[:2], ('local', 'local-qwen'))
            self.assertIn('theme', generate.call_args.kwargs['grammar'])
            with self.assertRaises(ValueError):
                model.propose('other', 'Make the desktop darker', lambda: False)
            generate.assert_called_once()
        for command in ('/theme dark', '/theme light'):
            client, server = socket.socketpair(socket.AF_UNIX, socket.SOCK_SEQPACKET)
            with client, server, patch.object(model, '_start', return_value=client):
                job = model.Generation('Make the desktop darker')
                self.assertIsNone(job.poll())
                server.send(b'{"result":"```lumen\\n' + command.encode() + b'\\n```"}')
                if command.endswith('dark'):
                    self.assertEqual(job.poll(), [['theme', 'dark']])
                else:
                    with self.assertRaises(ValueError):
                        job.poll()
                job.close()
                self.assertEqual(server.recv(1), b'')

    def test_sandbox_and_cancellation(self):
        with patch.object(model, 'paths', return_value=('/test/runtime', '/test/model')), \
                patch('subprocess.Popen') as spawn, patch('os.set_blocking'), patch('os.killpg') as kill:
            job = model.Generation('Private request')
            args = spawn.call_args.args[0]
            self.assertNotIn('Private request', str(spawn.call_args))
            self.assertIn('--unshare-all', args)
            self.assertIn('--offline', args)
            self.assertEqual(spawn.call_args.kwargs['env'], {'PATH': '/usr/bin:/bin'})
            job.proc.poll.return_value = None
            job.proc.stdout.read.return_value = None
            job.end = 0
            with self.assertRaisesRegex(ValueError, 'limit'):
                job.poll()
            job.close()
            kill.assert_called_once()
            job.proc.wait.assert_called_once()
            job.proc.stdout.close.assert_called_once()
