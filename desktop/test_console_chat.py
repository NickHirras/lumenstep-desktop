# SPDX-License-Identifier: GPL-2.0-or-later
"""No provider subprocesses or network. Exercise the real broker with disposable threads."""
import curses
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import Mock, patch

from assistant_broker import AssistantBroker
from console_tui import Console
from console_cli import execute
from console_rich import markdown, width


class ConsoleChatTests(unittest.TestCase):
    def setUp(self):
        self.home = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.dict(os.environ, HOME=str(self.home), LUMEN_ASSISTANT_TEST='1',
                                     XDG_RUNTIME_DIR=str(self.home), NO_COLOR='1'))
        desktop = Mock()
        desktop.mcp.config.enabled = False
        self.desktop = desktop
        self.broker = b = AssistantBroker(desktop, runtime_dir=self.home, out_dir=self.home,
                                        pref_path=self.home/'settings', threads_path=self.home/'threads',
                                        home_dir=self.home, personal=True)
        self.addCleanup(b.shutdown)
        self.submit = self.enterContext(patch.object(b._pool, 'submit'))
        self.thread = b.threads[0]
        self.id = self.thread['id']

    def test_safe_new_thread_and_no_auto_enable(self):
        b = self.broker
        b.config.full_access_default = True
        b.config.default_folder_mode = 'home'
        view = b.console_chat('new')
        self.assertEqual(view['mode'], 'safe')
        self.assertEqual(b.active_thread_id, self.id)
        tid = view['id']
        self.assertEqual(view['folders'], [str(self.home/'LumenStep/Assistant'/tid)])
        b.send_prompt(tid, 'Hello', console_revision=view['revision'])
        self.desktop.mcp.set_enabled.assert_not_called()
        self.desktop.mcp.register_session.assert_not_called()
        self.assertEqual(self.submit.call_args.args[3].prompt, 'Hello')
        self.assertFalse(self.submit.call_args.args[3].full_access)
        self.assertFalse(self.thread['messages'])
        self.assertFalse(b.stop_turn(tid, expected_message='obsolete'))
        self.assertTrue(b.stop_turn(tid, expected_message=b.console_chat(tid)['last']))

    def test_review_rejects_retargeting_and_keeps_drafts(self):
        b = self.broker
        revision = b.console_chat(self.id)['revision']
        for key, value in [('mode', 'full_access'), ('draft_text', 'Unsent'), ('attachments', [{'text': 'private'}]),
                           ('attached_folders', ['/extra']), ('remote_session_id', 'other'),
                           ('provider', 'deleted'), ('messages', [{'id': 'm-later'}])]:
            with self.subTest(key=key), patch.dict(self.thread, {key: value}):
                with self.assertRaises(ValueError):
                    b.send_prompt(self.id, 'Hello', console_revision=revision)
                self.assertEqual(self.thread[key], value)
        self.desktop.mcp.config.enabled = True
        with self.assertRaises(ValueError):
            b.send_prompt(self.id, 'Hello', console_revision=revision)
        with self.assertRaises(ValueError):
            b.send_prompt('gone', 'Hello', console_revision=revision)
        b.lock_path.touch()
        with self.assertRaises(RuntimeError):
            b.send_prompt(self.id, 'Hello', console_revision=revision)
        self.submit.assert_not_called()
        self.assertFalse(self.thread['messages'])

    def test_view_is_bounded_and_excludes_nonpublic_fields(self):
        self.thread.update(draft_text='secret', remote_session_id='secret', messages=[dict(
            id='m-last', role='assistant', text='星'*45000, thinking='secret', error='secret',
            tools=[dict(label='Inspect', state='done', detail='secret')])])
        payload = json.dumps(self.broker.console_chat(self.id))
        self.assertNotIn('secret', payload)
        self.assertLess(len(payload), 65536)
        self.assertIn('Inspect', payload)

    @patch('console_tui.execute', return_value=dict(lines=['Desk'], dnd=False, personal=True))
    def test_chat_input_and_paste_are_never_commands_or_confirmation(self, command):
        screen = Mock()
        screen.getmaxyx.return_value = (20, 65)
        view = Console(screen)
        state = self.broker.console_chat(self.id)
        with patch('console_chat.rpc', return_value=state) as rpc:
            view.set_line('/chat')
            view.submit()
            view.set_line('/dev upgrade-local')
            view.key('\n')
            view.draw()
            self.assertIsNotNone(view.chat.review)
            screen.get_wch.side_effect = iter('[200~y\r\x1b[201~')
            self.assertTrue(view.read_paste())
            self.assertIsNotNone(view.chat.review)
            view.key('\x1b')
            self.assertEqual(view.line, '/dev upgrade-local')
            self.assertFalse(view.history)
            self.assertFalse(view.rows)
            view.key('\n')
            view.key('y')
            rpc.assert_any_call(['_chat', 'send', self.id, state['revision'], '/dev upgrade-local'])
            self.assertFalse(view.line)
            view.key('\x1b')
            self.assertIsNone(view.chat)
            command.assert_called_once_with(['status'])
        with self.assertRaises(ValueError):
            execute(['_chat', 'send', self.id, 'invalid', 'secret'])

    def chat(self):
        from console_chat import Chat
        self.enterContext(patch('console_chat.rpc', side_effect=lambda argv: self.broker.console_request(argv[1:])))
        return Chat(self.id)

    def test_picker_uses_exact_catalog_and_preserves_local_history(self):
        self.thread.update(remote_session_id='old', messages=[dict(id='m', role='user', text='Hi')])
        chat = self.chat()
        old = chat.state['provider']
        chat.control('\x07')
        chat.control(curses.KEY_DOWN)
        chat.control('\n')
        chat.control('\n')
        chat.control(curses.KEY_UP)
        chat.control('\n')
        self.assertIn('Apply', chat.review_prompt())
        self.assertTrue(any('new provider session' in line for _, line in chat.rows()))
        who, model, effort = chat.review[1][-3:]
        self.assertNotEqual(old, who)
        self.assertEqual(self.thread['provider'], old)
        self.assertFalse(chat.confirm())
        self.assertEqual([self.thread[k] for k in ('provider', 'model', 'effort')], [who, model, effort])
        self.assertEqual(self.thread['remote_session_id'], '')
        self.assertEqual(self.thread['messages'][0]['text'], 'Hi')
        self.assertFalse(self.submit.called)
        chat.control('\x07')
        chat.control('\n')
        chat.control('\n')
        chat.control('\n')
        with patch.dict(self.broker._provider_status_locked(who), authState='signed_out'):
            with self.assertRaises(ValueError):
                chat.confirm()
        self.assertEqual(self.thread['provider'], who)

    def test_picker_refuses_stale_and_invalid_choices(self):
        b = self.broker
        revision = b.console_request(['choices', self.id])['revision']
        s = b.console_chat(self.id)
        choose = ['choose', self.id, revision, s['provider'], s['model'], s['effort']]
        for index in range(3, 6):
            invalid = choose.copy()
            invalid[index] = 'missing'
            with self.assertRaises(ValueError):
                b.console_request(invalid)
        for values in [dict(mode='full_access'), dict(running=True), dict(draft_text='Unsent'),
                       dict(attached_folders=['/other']), dict(remote_session_id='other')]:
            with patch.dict(self.thread, values), self.assertRaises(ValueError):
                b.console_request(choose)
        with patch.dict(b._provider_status_locked(s['provider']), models=[
                dict(id='custom', label='Custom', efforts=[])]):
            chat = self.chat()
            chat.control('\x07')
            chat.control('\n')
            chat.control('\n')
            self.assertEqual(chat.review[1][-1], '')
            chat.confirm()
            self.assertEqual(self.thread['model'], 'custom')

    def request_permission(self, detail='ls -la'):
        import threading
        b = self.broker
        if not self.thread['running']:
            b.console_request(['send', self.id, b.console_chat(self.id)['revision'], 'Hello'])
        ready = threading.Event()
        result = []
        with patch.object(b, '_broadcast_state', side_effect=ready.set):
            worker = threading.Thread(target=lambda: result.append(
                b._request_thread_permission(self.id, 'Allow command?', detail, 'Bash',
                                             turn=b._turn_handles[self.id])), daemon=True)
            worker.start()
            self.addCleanup(worker.join, 2)
            self.addCleanup(b.stop_turn, self.id)
            self.assertTrue(ready.wait(2))
        return worker, result

    def test_permission_review_once_and_deny(self):
        for choice in ('y', 'n'):
            with self.subTest(choice=choice):
                worker, result = self.request_permission()
                chat = self.chat()
                self.assertNotIn('ls -la', json.dumps(chat.state))
                self.assertTrue(chat.control('\x10'))
                self.assertIn('Allow once', chat.review_prompt())
                self.assertIn(('text', '│ ls -la │'), list(chat.rows()))
                req = chat.review[1][1:]
                with self.assertRaises(ValueError):
                    self.broker.console_request(req[:-1] + ['allow_thread'])
                self.assertTrue(worker.is_alive())
                if choice == 'y':
                    self.assertFalse(chat.confirm())
                else:
                    self.assertTrue(chat.control('n'))
                worker.join(2)
                self.assertEqual(result, [choice == 'y'])
                self.assertFalse(self.thread.get('_thread_allowed_tools'))
                with self.assertRaises(ValueError):
                    self.broker.console_request(req)

    def test_permission_cannot_fall_back_or_replace_an_answer(self):
        b = self.broker
        worker, result = self.request_permission()
        chat = self.chat()
        chat.control('\x10')
        old = chat.state['approval']
        with patch.dict(b._turn_handles, {self.id: Mock()}):
            self.assertFalse(b.resolve_approval(self.id, old, 'allow_once'))
        with patch.dict(b._approval_waiters[old][1], expires=0):
            self.assertFalse(b.resolve_approval(self.id, old, 'allow_once'))
        self.assertFalse(b.resolve_approval('other', old, 'allow_once'))
        self.assertFalse(b.resolve_approval(self.id, 'stale', 'allow_once'))
        self.assertTrue(b.resolve_approval(self.id, old, 'deny'))
        self.assertFalse(b.resolve_approval(self.id, old, 'allow_once'))
        worker.join(2)
        self.assertEqual(result, [False])
        worker, result = self.request_permission()
        self.assertFalse(b.resolve_approval(self.id, old, 'allow_once'))
        with self.assertRaises(ValueError):
            chat.confirm()
        self.assertTrue(worker.is_alive())
        chat.refresh()
        chat.control('\x10')
        req = chat.review[1][1:]
        for values in [dict(mode='full_access'), dict(running=False), dict(attached_folders=['/other']),
                       dict(messages=[dict(id='new-turn')])]:
            with patch.dict(self.thread, values), self.assertRaises(ValueError):
                b.console_request(req)
        for detail in ['other', 'ls\u202eexe', '{"incomplete": ', 'x'*1025]:
            with patch.dict(self.thread['pending_approval'], detail=detail), self.assertRaises(ValueError):
                b.console_request(req)
        b.lock_path.touch()
        with self.assertRaises(RuntimeError):
            b.console_request(req)
        self.assertTrue(worker.is_alive())
        b.stop_turn(self.id)
        worker.join(2)
        self.assertEqual(result, [False])

    def test_tools_are_opt_in_and_markdown_is_only_for_agent_text(self):
        self.thread.update(running=True, messages=[
            dict(id='m1', role='user', text='# unchanged'),
            dict(id='m2', role='assistant', text='# Heading\n- item\n> note\n```sh\n/chat\n```',
                 thinking='private', tools=[dict(label='Read', state='done', detail='report.txt')])])
        chat = self.chat()
        rows = list(chat.rows())
        self.assertIn(('text', '# unchanged'), rows)
        self.assertIn(('title', 'Heading'), rows)
        self.assertIn(('text', '  • item'), rows)
        self.assertIn(('accent', '  │ /chat'), rows)
        self.assertIn('characters', rows[-1][1])
        with patch('console_chat.reduced_motion', return_value=False):
            self.assertIn(list(chat.rows(motion=True))[-1][1][0], '◐◓◑◒')
        with patch('console_chat.reduced_motion', return_value=True):
            self.assertEqual(rows, list(chat.rows(motion=True)))
        self.assertNotIn('report.txt', json.dumps(chat.state))
        self.assertTrue(chat.control('\x14'))
        self.assertIn(('muted', '    │ report.txt'), list(chat.rows()))
        self.assertNotIn('private', json.dumps(chat.state))
        chat.control('\x14')
        self.assertNotIn('report.txt', json.dumps(chat.state))

    @patch('console_tui.execute', return_value=dict(lines=['Desk'], dnd=False, personal=True))
    def test_tui_picker_permission_and_paste_keep_draft(self, command):
        screen = Mock()
        screen.getmaxyx.return_value = (20, 65)
        view = Console(screen)
        view.chat = self.chat()
        draft = 'Keep this draft'
        view.set_line(draft)
        original = self.thread['provider']
        for key in ('\x07', 'y', curses.KEY_DOWN, '\n', '\n', '\n'):
            view.key(key)
            view.draw()
        self.assertEqual(self.thread['provider'], original)
        view.key('y')
        self.assertNotEqual(self.thread['provider'], original)
        view.key('\x07')
        view.key('\x1b')
        self.assertIsNone(view.chat.review)
        for decision in ('n', 'y'):
            worker, result = self.request_permission()
            view.key('\x12')
            view.key('\x10')
            view.draw()
            self.assertIsNone(view.deadline())
            self.assertTrue(any('Allow once' in c.args[2] for c in screen.addstr.call_args_list))
            screen.get_wch.side_effect = iter('[200~yn\r\x1b[201~')
            self.assertTrue(view.read_paste())
            view.key('\n')
            view.key('\x1b')
            self.assertTrue(worker.is_alive())
            self.assertIsNotNone(view.deadline())
            view.key('\x10')
            view.key(decision)
            worker.join(2)
            self.assertEqual(result, [decision == 'y'])
        self.assertEqual(view.line, draft)
        self.assertFalse(view.history)
        command.assert_called_once_with(['status'])

    def test_multiline_review_is_literal_and_keeps_empty_lines(self):
        chat = self.chat()
        draft = '# Header\n\n  /chat new\n```sh\n  echo "text"\n```'
        chat.preview(draft)
        rows = list(chat.rows(cells=18))
        start = rows.index(('warning', 'Send to this conversation')) + 1
        lines = draft.split('\n')
        self.assertEqual(rows[start:start+len(lines)], [('text', line) for line in lines])
        self.assertEqual(chat.review[1][-1], draft)
        self.submit.assert_not_called()

    def test_code_wrap_keeps_tokens_and_indent_on_streamed_replies(self):
        source = '    if print("你好e\u0301 hello"): return 42  # done'
        for cells in (18, 40, 90):
            rows = list(markdown('~~~python\n' + source, cells))
            self.assertEqual(rows[0], ('muted', '  ╭─ python'))
            rendered = ''
            roles = set()
            for spans, line in rows[1:]:
                self.assertLessEqual(width(line), cells)
                self.assertEqual(''.join(s for _, s in spans), line)
                roles.update(style for style, _ in spans)
                rendered += line[4:]
            self.assertEqual(rendered, source)
            self.assertEqual(roles, {'title', 'text', 'accent', 'good', 'warning', 'muted'})
        rows = list(markdown('```sh\n/notify\x1b]0;test\a\n```', 30))
        self.assertNotIn("\x1b", rows[1][1])
        self.assertEqual(rows[-1], ('muted', '  ╰─'))

    def test_tables_adapt_to_terminal_cells(self):
        reply = ('| Device | Charge | Status |\n|:---|---:|:---:|\n'
                 '| Deck | 85% | Online |\n| 会议室 | 100% | A\\|B |\n\nDone')
        for cells in (18, 28, 70):
            rows = list(markdown(reply, cells))
            self.assertTrue(all(width(line) <= cells for _, line in rows))
            self.assertEqual(rows[-1], ('text', 'Done'))
            self.assertTrue(any('A|B' in line for _, line in rows))
            if cells == 18:
                self.assertIn(('text', 'Charge  100%'), rows)
            else:
                self.assertIn(('text', '会议室 │   100% │  A|B'), rows)
                self.assertIn(('rule', '───────┼────────┼───────'), rows)
        fragment = '| Device | Charge |\n|:---|'
        self.assertEqual(list(markdown(fragment, 30)), [('text', line) for line in fragment.splitlines()])

    @patch('console_tui.execute', return_value=dict(lines=['Desk'], dnd=False, personal=True))
    def test_render_code_and_table_at_different_sizes(self, command):
        self.thread.update(messages=[dict(id='m', role='assistant', text=(
            'Desk | Power | State\n---|---:|:---:\nStudy | 70% | Online\n'
            '```python\nprint("星星星星星星星星星星")\n```'))])
        screen = Mock()
        view = Console(screen)
        view.chat = self.chat()
        for h, w in ((20, 24), (22, 54), (25, 80), (30, 120)):
            screen.reset_mock()
            screen.getmaxyx.return_value = (h, w)
            view.draw()
            parts = []
            for call in screen.addstr.call_args_list:
                y, x, part, style = call.args
                self.assertTrue(0 <= y < h and 0 <= x < w-1)
                self.assertLess(x+width(part), w)
                parts.append(part)
            self.assertEqual(''.join(parts).count('星'), 10)
            self.assertIn('print', parts)
            self.assertIn('70%', ''.join(parts))
            self.assertEqual(any('┊' in s for s in parts), w == 24)
            self.assertIsNone(view.deadline())
            self.assertEqual(screen.move.call_args.args, (h-3, 4))
        command.assert_called_once_with(['status'])
