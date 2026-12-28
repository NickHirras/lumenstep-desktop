# SPDX-License-Identifier: GPL-2.0-or-later
"""No provider subprocesses or network. Exercise the real broker with disposable threads."""
import curses
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import Mock, patch
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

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

    def test_send_does_not_probe_microphone_availability(self):
        with patch.object(self.broker.voice, '_refresh') as probe:
            scope = self.broker.console_chat(self.id)
            self.broker.send_prompt(self.id, 'Hello', console_revision=scope['revision'])
            probe.assert_not_called()
            self.assertFalse(self.broker.voice._checking)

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

    def conversation(self):
        self.enterContext(patch('console_tui.execute', return_value=dict(lines=['Desk'], dnd=False, personal=True)))
        self.enterContext(patch('console_tui.rpc', side_effect=lambda argv: self.broker.console_request(argv[1:])))
        screen = Mock()
        screen.getmaxyx.return_value = (21, 70)
        view = Console(screen)
        view.chat = self.chat()
        view.draw()
        return view

    def test_image_mode_is_explicit_and_resets_on_cancel(self):
        from PIL import Image
        view = self.conversation()
        path = self.home/'Landscape.png'
        Image.new('RGB', (240, 160), 'green').save(path)
        view.set_line('Where was this taken?')
        view.file_prompt(str(path))
        self.assertFalse(view.chat.image_mode)
        view.key('\t')
        view.key('\n')
        view.key('\n')
        self.assertIn('Send image to', view.chat.review_prompt())
        with patch.dict(view.chat.state, provider='local'):
            self.assertIn('On this device only', str(list(view.chat._review_rows())))
        view.screen.getmaxyx.return_value = (12, 24)
        view.draw()
        view.screen.get_wch.side_effect = iter('[200~y\n\x1b[201~')
        view.read_paste()
        self.submit.assert_not_called()
        view.key('\x1b')
        view.key('\x16')
        self.assertIsNone(view.chat.attachment)
        self.assertEqual(view.line, 'Where was this taken?')
        view.file_prompt(str(path))
        self.assertFalse(view.chat.image_mode)
        with patch.dict(view.chat.state, vision=False), self.assertRaisesRegex(ValueError, 'text only'):
            view.key('\t')
        view.key('\x1b')
        self.assertEqual(view.line, 'Where was this taken?')
        self.submit.assert_not_called()

    def test_live_reply_keeps_polling_after_premature_browse(self):
        view = self.conversation()
        self.thread['running'] = True
        view.chat.refresh()
        view.screen.get_wch.side_effect = ['\x17', '\x04']
        self.assertEqual(view.loop(), 0)
        self.assertIsNotNone(view.deadline())
        self.assertIsNone(view.results)
        with patch('console_chat.rpc', side_effect=RuntimeError), self.assertRaises(RuntimeError):
            view.chat.refresh()
        self.assertIsNone(view.deadline())

    def test_drop_preserves_draft_and_rechecks_before_dispatch(self):
        view = self.conversation()
        view.set_line('Explain this document')
        view.pos = 3
        file = self.home/'Field report.md'
        file.write_text('Trail update')

        def drop():
            view.screen.get_wch.side_effect = iter(f"[200~'{file}'\x1b[201~")
            self.assertTrue(view.read_paste())

        with patch('console_attachments.review') as read:
            drop()
            self.assertEqual(view.line, str(file))
            view.key('\x1b')
            self.assertEqual((view.line, view.pos), ('Explain this document', 3))
            read.assert_not_called()
        drop()
        view.key('\n')
        self.assertEqual(view.chat.attachment['text'], 'Trail update')
        with self.assertRaises(ValueError):
            drop()
        view.key('\n')
        view.draw()
        self.assertIn(('text', '│ Trail update'), list(view.chat.rows()))
        file.write_text('Changed')
        with self.assertRaises(ValueError):
            view.key('y')
        self.assertEqual(view.line, 'Explain this document')
        self.submit.assert_not_called()
        view.key('\x16')
        self.assertIsNone(view.chat.attachment)
        view.key('\x16')
        view.set_line(str(file))
        view.key('\n')
        view.key('\n')
        view.key('y')
        self.assertIn('Changed', self.submit.call_args.args[3].prompt)
        self.assertIsNone(view.chat.attachment)
        self.assertFalse(view.line or view.history)

    def question(self, custom=True):
        import threading
        b = self.broker
        b.console_request(['send', self.id, b.console_chat(self.id)['revision'], 'Notes'])
        ready = threading.Event()
        result = []
        with patch.object(b, '_broadcast_state', side_effect=ready.set):
            worker = threading.Thread(target=lambda: result.append(b._request_thread_question(
                self.id, question='Choose a format', options=['Markdown', 'Text'], allow_custom=custom,
                turn=b._turn_handles[self.id])), daemon=True)
            worker.start()
            self.addCleanup(worker.join, 2)
            self.addCleanup(b.stop_turn, self.id)
            self.assertTrue(ready.wait(2))
        return worker, result

    def test_question_click_and_paste_cannot_answer(self):
        worker, result = self.question()
        view = self.conversation()
        view.set_line('An unrelated draft')
        view.key('\x10')
        view.draw()
        row = next(y for y, item in view.picks.items() if item == ('menu', 1))
        with patch('curses.getmouse', return_value=(0, 8, row, 0, curses.BUTTON1_CLICKED)):
            view.key(curses.KEY_MOUSE)
        view.key('\n')
        view.screen.get_wch.side_effect = iter('[200~y\r\x1b[201~')
        self.assertTrue(view.read_paste())
        self.assertTrue(worker.is_alive())
        self.assertEqual(view.chat.review[0], 'Send answer')
        view.key('y')
        worker.join(2)
        self.assertEqual(result, [dict(answered=True, answer='Text', selected_index=1, custom=False)])
        self.assertEqual(view.line, 'An unrelated draft')

    def test_question_escape_skip_and_fixed_choices(self):
        worker, result = self.question(custom=False)
        view = self.conversation()
        q = view.chat.state['question']
        for kind, value in [('custom', 'Other'), ('option', '2'), ('skip', 'yes')]:
            with self.assertRaises(ValueError):
                self.broker.console_request(['respond', self.id, q['revision'], kind, value])
        for key in ('\n', curses.KEY_UP, '\n', '\x1b'):
            view.key(key)
        self.assertTrue(worker.is_alive())
        for key in ('\n', curses.KEY_UP, '\n', 'y'):
            view.key(key)
        worker.join(2)
        self.assertEqual(result, [dict(answered=False, cancelled=True)])

    def test_compact_actions_follow_selection_and_preserve_draft(self):
        view = self.conversation()
        view.screen.getmaxyx.return_value = (10, 26)
        view.set_line('Before')
        for key in ('\x0b', '\n', curses.KEY_UP, curses.KEY_DOWN):
            view.key(key)
            view.draw()
            self.assertIn(('menu', view.chat.menu.index), view.picks.values())
        view.key('\x1b')
        self.assertEqual(view.line, 'Before')
        self.submit.assert_not_called()

    def test_question_custom_text_review(self):
        worker, result = self.question()
        view = self.conversation()
        view.set_line('/theme light')
        view.key('\n')
        self.assertEqual(view.chat.review[0], 'Send answer')
        self.assertTrue(worker.is_alive())
        view.key('y')
        worker.join(2)
        self.assertEqual(result, [dict(answered=True, custom=True, answer='/theme light')])
        self.assertEqual(view.line, '')

    def test_question_scope_expiry_and_answer_from_assistant(self):
        worker, result = self.question()
        view = self.conversation()
        view.set_line('Custom')
        view.key('\n')
        request = view.chat.review[1][2:]
        b = self.broker
        qid = self.thread['pending_question']['id']
        for change in [dict(attached_folders=['/extra']), dict(mode='full_access'), dict(provider='other')]:
            with patch.dict(self.thread, change), self.assertRaises(ValueError):
                b.console_request(request)
        with patch.dict(b._question_waiters[qid][1], expires=0), self.assertRaises(ValueError):
            b.console_request(request)
        b.lock_path.touch()
        with self.assertRaises(RuntimeError):
            b.console_request(request)
        b.lock_path.unlink()
        self.assertTrue(b.resolve_question(self.id, qid, option_index=0))
        with self.assertRaises(ValueError):
            view.key('y')
        self.assertEqual(view.line, 'Custom')
        self.assertIsNone(view.chat.review)
        worker.join(2)
        self.assertEqual(result[0]['answer'], 'Markdown')
        self.assertNotIn('question', b.console_chat(self.id))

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

    def test_permission_shows_each_line_and_sends_a_cut_one_to_assistant(self):
        import assistant_approvals
        self.request_permission('Command: ls -la\nDescription: List the folder')
        chat = self.chat()
        chat.control('\x10')
        rows = list(chat.rows())
        self.assertIn(('text', '│ Command: ls -la │'), rows)
        self.assertIn(('text', '│ Description: List the folder │'), rows)
        cut = assistant_approvals.describe({'path': 'a.txt', 'content': 'x' * 9000})
        for detail in (cut, 'Command: ls\n\u202eexe', 'one\r\ntwo'):
            with patch.dict(self.thread['pending_approval'], detail=detail), \
                    self.assertRaisesRegex(ValueError, 'Review this request in Assistant'):
                self.broker._console_permission_locked(self.thread, self.thread['pending_approval']['id'])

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
                 thinking='private', tools=[dict(label='Read', state='done', detail='{"path":"report.txt","count":3}')])])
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
        self.assertIn(('muted', '    │ 3 items'), list(chat.rows()))
        self.assertNotIn('report.txt', json.dumps(chat.state))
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

    def test_rich_text_wraps_and_keeps_links_visible(self):
        sample = ('Use **two** paths, *one* per `file`. [Read](https://example.org/help)\n'
                  '1. [x] Save **this**\n   - [ ] 你好 world\n---\n> A long *quote* about a path\n'
                  '**First** then **second**')
        rows = list(markdown(sample, 90))
        self.assertIn(('title', 'two'), rows[0][0])
        self.assertIn(('emphasis', 'one'), rows[0][0])
        self.assertIn(('accent', 'file'), rows[0][0])
        self.assertIn('https://example.org/help', rows[0][1])
        self.assertEqual(rows[1][1], '  ✓ Save this')
        self.assertEqual(rows[2][1], '     □ 你好 world')
        self.assertEqual(rows[3], ('rule', '─'*90))
        self.assertEqual(rows[5][1], 'First then second')
        for spans, line in markdown(sample, 18):
            self.assertLessEqual(width(line), 18)
            if isinstance(spans, tuple):
                self.assertEqual(''.join(part for _, part in spans), line)
        for fragment in ('**partial', 'Use `foo', '[this](https://examp', 'a * b * c'):
            self.assertEqual(list(markdown(fragment, 35)), [('text', fragment)])

    def test_language_tags_do_not_execute_or_change_code(self):
        samples = [('python', 'n = 7 // 2  # pairs', ('muted', '# pairs')),
                   ('javascript', 'return x; // a note', ('muted', '// a note')),
                   ('json', '{"path": "https://example.org"}', ('accent', '"path"')),
                   ('sql', 'SELECT id FROM entries -- row', ('title', 'SELECT')),
                   ('bash', 'echo "${HOME}" # note', ('good', '"${HOME}"'))]
        for lang, source, highlight in samples:
            with self.subTest(lang=lang):
                rows = list(markdown(f'~~~{lang}\n{source}\n~~~', 60))
                self.assertEqual(rows[1][1], '  │ ' + source)
                self.assertIn(highlight, rows[1][0])
        reply = '~~~sh\x1b[2J\n/quiet on\n~~~'
        self.assertNotIn('\x1b', ''.join(line for _, line in markdown(reply, 18)))
        self.submit.assert_not_called()
