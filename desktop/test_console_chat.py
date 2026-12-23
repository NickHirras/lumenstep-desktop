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
