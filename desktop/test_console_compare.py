# SPDX-License-Identifier: GPL-2.0-or-later
"""One-use comparison reviews and independent safe Assistant turns."""
import curses
import json
import os
from pathlib import Path
import tempfile
import threading
import unittest
from unittest.mock import Mock, patch
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

from assistant_broker import AssistantBroker
from capture_cli import REPLY_LIMIT
from console_art import Palette
from console_compare import Compare, request
from console_rich import clip
from console_tui import Console


class CompareTests(unittest.TestCase):
    def setUp(self):
        home = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.dict(os.environ, HOME=str(home), XDG_RUNTIME_DIR=str(home),
                                     LUMEN_ASSISTANT_TEST='1', NO_COLOR='1'))
        desk = Mock()
        desk.mcp.config.enabled = False
        desk.notifications.private.return_value = False
        self.broker = b = AssistantBroker(desk, runtime_dir=home, out_dir=home, home_dir=home,
                                         pref_path=home/'settings', threads_path=home/'threads', personal=True)
        self.addCleanup(b.shutdown)
        self.real_submit = b._pool.submit
        self.submit = self.enterContext(patch.object(b._pool, 'submit'))
        b.config.full_access_default = True
        b.config.default_folder_mode = 'home'
        self.prompt = 'Which trail?\n\n  A  or  B?'
        self.p = Compare(self.prompt, self.rpc)

    def rpc(self, argv):
        self.assertEqual(argv[:2], ['_chat', 'compare'])
        return self.broker.console_request(argv[1:])

    def draw(self, w=92, h=26):
        screen = []

        def put(y, x, value, style):
            self.assertTrue(0 <= y < h and 0 <= x < w-1, (x, y, value))
            screen.append(clip(value, w-x-1))

        self.p.draw(Mock(palette=Palette()), put, h, w)
        return '\n'.join(screen)

    def review(self, count=2):
        p = self.p
        for i in range(count):
            if i:
                p.key(curses.KEY_DOWN)
            p.key(' ')
        p.key('\n')
        self.assertEqual(p.phase, 'review', p.note)
        self.submit.assert_not_called()

    def test_separate_chats_exact_question_and_one_use(self):
        b, p = self.broker, self.p
        previous = b.threads[0]
        previous.update(draft_text='private', attachments=[dict(text='private')], remote_session_id='private')
        self.review(3)
        review = self.draw(98)
        self.assertIn(self.prompt, review)
        self.assertIn('Safe Mode', review)
        self.assertIn('Desktop MCP off', review)
        for option in p.catalog['options'][:3]:
            self.assertIn(option['provider']+' / '+option['model'], review)
        p.key('y')
        self.assertEqual(p.phase, 'results')
        self.assertIsNotNone(p.next_tick)
        p.key('y')
        p.key('\x12')
        with self.assertRaises(ValueError):
            request(b, ['compare', 'send', p.token, *p.frozen])
        self.assertEqual(self.submit.call_count, 3)
        self.assertEqual(len({call.args[3].cwd for call in self.submit.call_args_list}), 3)
        for call, option in zip(self.submit.call_args_list, p.catalog['options']):
            _, tid, spec, req, handle, mid = call.args
            self.assertEqual([spec['id'], req.model, req.effort],
                             [option['provider'], option['model'], option['effort']])
            self.assertIn([tid, mid], p.refs)
            self.assertEqual(req.prompt, self.prompt)
            self.assertEqual(Path(req.cwd), b._scratch_root()/tid)
            self.assertFalse(req.full_access or req.attached_folders or req.remote_session_id)
        b.desktop.mcp.set_enabled.assert_not_called()
        b.desktop.mcp.register_session.assert_not_called()
        self.assertEqual(previous['id'], b.active_thread_id)
        self.assertEqual(previous['draft_text'], 'private')
        self.assertEqual(previous['attachments'], [dict(text='private')])
        self.assertEqual(p.key('\x1b'), 'back')

    def test_mixed_destinations_grant_mcp_only_to_agent(self):
        b = self.broker
        b.desktop.mcp.config.enabled = True
        b.desktop.mcp.register_session.return_value = 'token'
        row = dict(id='local', name='On This Device', protocol='inference', installed=True,
                   authState='signed_in', models=[dict(id='qwen', label='Qwen', efforts=[])],
                   defaultModel='qwen', defaultModelLabel='Qwen')
        with patch('local_models.providers', return_value=[row]):
            b.refresh_inference()
        self.p = p = Compare(self.prompt, self.rpc)
        local = next(i for i, o in enumerate(p.catalog['options']) if o['provider'] == 'local')
        p.picks = [0, local]
        p.key('\n')
        self.assertEqual(p.phase, 'review', p.note)
        self.assertIn('No tools or folders', self.draw(100))
        p.key('y')
        self.assertEqual(len(p.refs), 2, p.note)
        b.desktop.mcp.register_session.assert_called_once()
        req = self.submit.call_args_list[-1].args[3]
        self.assertFalse(req.mcp_command or req.mcp_session_token or req.attached_folders)

    def test_selection_review_cancel_and_invalid_parameters(self):
        b, p = self.broker, self.p
        rev = p.catalog['revision']
        for question in ('', '  ', 'x'*4097, 'x\x1b', 'x\ry', 'y '):
            with self.assertRaises(ValueError):
                request(b, ['compare', 'review', rev, question, '0', '1'])
        for indexes in ([], ['0'], ['0', '0'], ['0', '1', '2', '3'], ['0', '-1'], ['0', '900']):
            with self.assertRaises(ValueError):
                request(b, ['compare', 'review', rev, self.prompt, *indexes])
        p.key('\n')
        self.assertEqual(p.phase, 'choose')
        self.review()
        p.key('\x1b')
        self.assertEqual(p.phase, 'choose')
        p.key('y')
        self.assertEqual(p.key('\x1b'), 'back')
        self.submit.assert_not_called()
        self.assertEqual(len(b.threads), 1)

    def test_stale_review_cannot_retarget(self):
        b, p = self.broker, self.p
        rev = p.catalog['revision']
        pid = p.catalog['options'][0]['provider']
        status = b._provider_status_locked(pid)
        for changed in (dict(binaryPath='/changed'), dict(authState='signed_out')):
            with patch.dict(status, **changed), self.assertRaises(ValueError):
                request(b, ['compare', 'review', rev, self.prompt, '0', '1'])
        for change in (['new text', '0', '1'], [self.prompt, '1', '0']):
            token = request(b, ['compare', 'review', rev, self.prompt, '0', '1'])['token']
            with self.assertRaises(ValueError):
                request(b, ['compare', 'send', token, *change])
            with self.assertRaises(ValueError):
                request(b, ['compare', 'send', token, self.prompt, '0', '1'])
        self.review()
        b.desktop.mcp.config.enabled = True
        p.key('y')
        self.assertIn('changed', p.note)
        self.submit.assert_not_called()
        self.assertEqual(len(b.threads), 1)

    def test_refresh_choices_and_existing_mcp_sessions_remain_separate(self):
        b, p = self.broker, self.p
        p.key(' ')
        p.key(curses.KEY_DOWN)
        p.key(' ')
        mcp = b.desktop.mcp
        mcp.config.enabled = True
        mcp.register_session.side_effect = ['first', 'second']
        p.key('\n')
        self.assertEqual(p.phase, 'choose')
        self.assertIn('changed', p.note)
        p.key('\x12')
        self.assertEqual(p.picks, [])
        self.review()
        self.assertIn('Desktop MCP on', self.draw(100))
        p.key('y')
        self.assertEqual(mcp.register_session.call_count, 2)
        mcp.set_enabled.assert_not_called()
        for call, ref, token in zip(mcp.register_session.call_args_list, p.refs, ('first', 'second')):
            tid = ref[0]
            self.assertEqual(call.kwargs['thread_id'], tid)
            self.assertEqual(call.kwargs['mode_getter'](), 'safe')
            self.assertEqual(call.kwargs['folders_getter'](), [str(b._scratch_root()/tid)])
            thread = b._find_thread_locked(tid)
            self.assertFalse(thread.get('_thread_allowed_tools'))
            self.assertEqual(b._mcp_tokens[tid], token)

    def test_expiry_lock_privacy_and_capacity(self):
        b, p = self.broker, self.p
        self.review()
        with patch('console_compare.time.monotonic', return_value=10**12), self.assertRaises(ValueError):
            request(b, ['compare', 'send', p.token, *p.frozen])
        b.lock_path.touch()
        with self.assertRaises(RuntimeError):
            request(b, ['compare', 'choices'])
        b.lock_path.unlink()
        b.desktop.notifications.private.return_value = True
        with self.assertRaises(ValueError):
            request(b, ['compare', 'results', 't', 'm'])
        b.desktop.notifications.private.return_value = False
        with patch.object(b, 'threads', b.threads*39), self.assertRaises(ValueError):
            request(b, ['compare', 'review', p.catalog['revision'], *p.frozen])
        self.submit.assert_not_called()

    def test_partial_send_and_lost_ack_are_never_retried(self):
        b, p = self.broker, self.p
        self.review(3)
        send = b.send_prompt

        def fail_second(*args, **kwargs):
            if self.submit.call_count:
                raise RuntimeError
            return send(*args, **kwargs)

        with patch.object(b, 'send_prompt', side_effect=fail_second) as sends:
            p.key('y')
            p.key('y')
            self.assertEqual(sends.call_count, 2)
        self.assertIn('interrupted', p.note)
        self.assertEqual(len(p.refs), 1)
        self.assertEqual(p.key('\n'), p.refs[0][0])
        p.key(curses.KEY_DOWN)
        self.assertIsNone(p.key('\n'))
        self.assertEqual(len(b.threads), 2)
        self.submit.reset_mock()
        self.p = p = Compare(self.prompt, self.rpc)
        self.review()
        p.rpc = Mock(side_effect=TimeoutError('Lost acknowledgement.'))
        p.key('y')
        p.key('y')
        p.key('\x12')
        p.rpc.assert_called_once()
        self.assertIn('/agents', p.note)

    def test_reply_bounds_compact_paging_and_original_answer_after_followup(self):
        b, p = self.broker, self.p
        self.assertIn('Choose models', self.draw(24, 12))
        self.review()
        self.assertIn('Review comparison', self.draw(24, 12))
        for _ in range(5):
            p.key(curses.KEY_NPAGE)
        self.assertIn('A  or  B?', self.draw(24, 12))
        p.key('y')
        a, c = [b._find_thread_locked(tid) for tid, mid in p.refs]
        a.update(pending_question=dict(question='private'))
        c.update(pending_approval=dict(prompt='private'))
        c['messages'][1].update(text='🌊'*5000, thinking='private', tools=[dict(label='private')])
        p.refresh()
        self.assertEqual([r['state'] for r in p.replies], ['Needs answer', 'Permission'])
        self.assertLess(len(json.dumps(p.replies*3)), REPLY_LIMIT)
        self.assertNotIn('private', json.dumps(p.replies))
        self.assertIn('Needs answer', self.draw(120))
        self.assertIn('Permission', self.draw(120))
        self.assertIn('Compare replies', self.draw(24, 12))
        p.key(curses.KEY_DOWN)
        self.assertEqual(p.key('\n'), c['id'])
        for _ in range(100):
            p.key(curses.KEY_NPAGE)
        self.assertIn('Open for more', self.draw(24, 12))
        a['messages'][1]['text'] = 'Answer one'
        a['messages'].append(dict(id='new', role='assistant', text='private'))
        c.update(running=False)
        c['messages'][1].update(error='private')
        p.refresh()
        self.assertIsNone(p.next_tick)
        self.assertEqual([r['state'] for r in p.replies], ['Completed', 'Failed'])
        self.assertEqual(p.replies[0]['text'], 'Answer one')
        self.assertNotIn('private', json.dumps(p.replies))
        self.draw(120)
        with patch('curses.getmouse', return_value=(0, 4, 4, 0, curses.BUTTON1_CLICKED)):
            p.key(curses.KEY_MOUSE)
        self.assertEqual(p.key('\n'), a['id'])
        b.threads.remove(a)
        p.refresh()
        self.assertEqual(p.replies[0]['state'], 'Unavailable')
        self.assertIsNone(p.key('\n'))

    @patch('console_tui.execute', return_value=dict(lines=['Desk'], dnd=False, personal=True))
    def test_console_history_paste_and_return_to_comparison(self, execute):
        self.enterContext(patch('console_tui.rpc', side_effect=self.rpc))
        self.enterContext(patch('console_chat.rpc', side_effect=lambda argv: self.broker.console_request(argv[1:])))
        screen = Mock()
        screen.getmaxyx.return_value = (21, 80)
        view = Console(screen)
        draft = '/compare ' + self.prompt + " What's @window?"
        view.set_line(draft)
        view.submit()
        view.draw()
        view.key('\x1b')
        self.assertEqual(view.line, draft)
        view.submit()
        for key in (' ', curses.KEY_DOWN, ' ', '\n'):
            view.key(key)
        view.draw()
        screen.get_wch.side_effect = iter('[200~y\r\x1b[201~')
        self.assertTrue(view.read_paste())
        self.assertEqual(view.compare.phase, 'review')
        self.submit.assert_not_called()
        view.key('y')
        self.assertEqual(self.submit.call_args.args[3].prompt, draft[9:])
        view.draw()
        view.key(curses.KEY_DOWN)
        view.key('\n')
        self.assertEqual(view.chat.id, view.compare.refs[1][0])
        view.key('\x1b')
        self.assertIsNone(view.chat)
        self.assertEqual(view.compare.index, 1)
        view.key('\x1b')
        self.assertIsNone(view.compare)
        self.assertFalse(view.history or view.line or view.rows)
        execute.assert_called_once_with(['status'])

    def test_workers_overlap_and_stopping_one_turn_keeps_the_other(self):
        b, p = self.broker, self.p
        self.review()
        ready, release = threading.Barrier(3), threading.Event()
        jobs = []

        def submit(*args):
            jobs.append(self.real_submit(*args))
            return jobs[-1]

        def run(spec, req, cb, handle, runtime):
            cb.on_text_delta('Partial')
            ready.wait(timeout=5)
            release.wait(timeout=5)
            if not handle._cancel_event.is_set():
                cb.on_text_delta(' answer')

        self.submit.side_effect = submit
        with patch('assistant_broker.execute_provider_turn', side_effect=run):
            try:
                p.key('y')
                ready.wait(timeout=5)
                p.refresh()
                self.assertEqual([r['text'] for r in p.replies], ['Partial', 'Partial'])
                self.assertTrue(b.stop_turn(p.refs[0][0], expected_message=p.refs[0][1]))
            finally:
                release.set()
                for job in jobs:
                    job.result(timeout=5)
        p.refresh()
        self.assertEqual([r['state'] for r in p.replies], ['Stopped', 'Completed'])
        self.assertEqual(p.replies[1]['text'], 'Partial answer')
        self.assertIsNone(p.next_tick)
