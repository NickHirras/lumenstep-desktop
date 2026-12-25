# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise full prompt transitions with a disposable desktop and state directory."""
import curses
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import Mock, patch
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import console_composer as composer
import console_tui as tui
from console_server import assistant


class Composer(unittest.TestCase):
    def setUp(self):
        self.home = self.enterContext(tempfile.TemporaryDirectory())
        self.enterContext(patch.dict(os.environ, XDG_STATE_HOME=self.home, HOME=self.home, NO_COLOR='1'))
        self.screen = Mock()
        self.screen.getmaxyx.return_value = 24, 80
        self.fetch = self.enterContext(patch('console_tui.execute', return_value={
            'lines': ['Studio'], 'personal': True, 'dnd': False, 'window_count': 2}))
        self.view = tui.Console(self.screen)

    def submit(self, line):
        self.view.set_line(line)
        self.view.submit()
        self.view.draw()

    def test_prefix_fuzzy_and_quoted_completion_do_not_submit(self):
        v = self.view
        v.set_line('/wind')
        v.draw()
        self.assertEqual(v.ghost, 'ows ')
        v.key(curses.KEY_RIGHT)
        self.assertEqual(v.line, '/windows ')
        v.set_line('/wndws')
        v.draw()
        self.assertEqual(v.ghost, '')
        v.key('\t')
        self.assertEqual(v.line, '/windows ')
        with patch('console_tui.candidates', return_value=['Studio West']):
            v.set_line('/workspace switch "Studio W')
            v.draw()
            v.key('\t')
            self.assertEqual(tui.parse(v.line), ['workspace', 'switch', 'Studio West'])
        self.fetch.assert_called_once_with(['status'])

    def keys(self, *keys):
        for key in keys:
            self.view.key(key)
            self.view.draw()

    def test_exit_and_quit_share_completion_and_recording_guard(self):
        v = self.view
        for command in ('exit', 'quit'):
            with self.subTest(command=command):
                v.set_line('/' + command[:3])
                v.draw()
                # /qui also matches /quiet.
                index = [word for word, _ in v.options].index(command)
                self.keys(*([curses.KEY_DOWN] * index))
                self.keys('\t')
                self.assertEqual(v.line, '/' + command + ' ')
                self.assertTrue(v.key('\n'))
                for prefix in ('/', ''):
                    v.set_line(prefix + command)
                    v.draw()
                    self.assertTrue(v.key('\n'))
                v.record = 'Focus'
                v.set_line('/' + command)
                v.draw()
                with self.assertRaisesRegex(ValueError, 'Save or cancel'):
                    v.key('\n')
                self.assertEqual(v.record, 'Focus')
                v.record = ''

    def test_arrows_repeat_and_edit_the_last_command(self):
        v = self.view
        self.submit('/help')
        self.submit('/help windows')
        self.keys(curses.KEY_UP)
        self.assertEqual(v.line, '/help windows')
        self.assertFalse(v.options)
        self.fetch.reset_mock()
        self.keys('\n')
        self.fetch.assert_any_call(['help', 'windows'], interactive=True)
        self.assertEqual(v.history, ['/help', '/help windows'])
        self.keys(curses.KEY_UP, *([curses.KEY_BACKSPACE] * len('windows')), *'apps', '\n')
        self.fetch.assert_any_call(['help', 'apps'], interactive=True)
        self.keys(curses.KEY_UP, curses.KEY_UP)
        self.assertEqual(v.line, '/help windows')
        self.keys(curses.KEY_UP, curses.KEY_UP)
        self.assertEqual(v.line, '/help')
        self.keys(curses.KEY_DOWN, curses.KEY_DOWN)
        self.assertEqual(v.line, '/help apps')
        self.keys(curses.KEY_DOWN)
        self.assertEqual(v.line, '')

    def test_recall_restores_draft_and_caret_at_both_boundaries(self):
        v = self.view
        v.set_line('unfinished')
        v.pos = 3
        self.keys(curses.KEY_UP, curses.KEY_DOWN)
        self.assertEqual((v.line, v.pos), ('unfinished', 3))
        self.submit('/audio volume 35')
        v.set_line('unfinished')
        v.pos = 3
        for back in (curses.KEY_DOWN, '\x1b'):
            self.keys(curses.KEY_DOWN, curses.KEY_UP)
            self.assertEqual((v.line, v.pos), ('/audio volume 35', 16))
            self.keys(back)
            self.assertEqual((v.line, v.pos), ('unfinished', 3))
        self.keys(curses.KEY_UP, curses.KEY_BACKSPACE, '7', '\n')
        self.fetch.assert_any_call(['audio', 'volume', '37'], interactive=True)
        self.assertEqual(v.history, ['/audio volume 35', '/audio volume 37'])

    def test_guided_audio_command_can_be_recalled_and_edited(self):
        self.submit('/doctor audio')
        self.keys('\x1b', curses.KEY_UP)
        self.assertEqual(self.view.line, '/doctor audio')
        self.keys(curses.KEY_BACKSPACE)
        self.assertEqual(self.view.line, '/doctor audi')

    def test_local_recall_preserves_quotes_and_stays_out_of_saved_sessions(self):
        v = self.view
        self.submit('/session Focus')
        self.submit('/help')
        self.submit('/open "Text Editor"')
        self.submit('/windows focus @12')
        self.submit('/theme dark')
        self.keys('\x12', *'Editor', '\n')
        self.assertEqual(v.line, '/open "Text Editor"')
        self.keys('\n')
        self.fetch.assert_any_call(['open', 'Text Editor'], interactive=True)
        self.assertEqual(v.history[-3:], ['/windows focus @12', '/theme dark', '/open "Text Editor"'])
        self.submit('/history Editor')
        self.assertEqual(v.rows[-1][1], '/open "Text Editor"')
        saved = next(Path(self.home).rglob('Focus.json')).read_text()
        self.assertNotIn('Editor', saved)
        self.assertNotIn('@12', saved)
        self.submit('/session off')
        self.keys(curses.KEY_UP)
        self.assertFalse(v.line or v.history)
        self.submit('/session Focus')
        self.assertEqual(v.history, ['/help', '/theme dark'])
        self.keys(curses.KEY_UP)
        self.assertEqual(v.line, '/theme dark')

    def test_recall_does_not_confirm_a_review_or_take_over_suggestions(self):
        v = self.view
        self.submit('/jobs cancel task-1')
        self.keys('\x1b', '/', curses.KEY_DOWN)
        self.assertEqual(v.line, '/')
        self.assertEqual(v.selected, 1)
        self.keys('\x1b', curses.KEY_UP)
        self.assertEqual(v.line, '/jobs cancel task-1')
        self.fetch.reset_mock()
        self.keys('\n', '\n')
        self.assertEqual(v.pending[0], 'Cancel job')
        self.fetch.assert_called_once_with(['status'])
        self.keys('y')
        self.fetch.assert_any_call(['jobs', 'cancel', 'task-1'], interactive=True)

    def test_files_history_recalls_each_command_without_saving_paths(self):
        v = self.view
        self.submit('/session Studio')
        self.submit('/help')
        commands = ['/files', '/files browse ~/Work', '/files ~/Work', '/files "~/Work/Demo Project/README.md"']
        for line in commands:
            self.submit(line)
            if line == '/files' or line.startswith('/files browse '):
                self.keys('\x1b')
        self.fetch.reset_mock()
        for line in reversed(commands):
            self.keys(curses.KEY_UP)
            self.assertEqual(v.line, line)
        self.keys(curses.KEY_UP)
        self.assertEqual(v.line, '/help')
        for _ in commands:
            self.keys(curses.KEY_DOWN)
        self.assertEqual(v.line, commands[-1])
        self.fetch.assert_not_called()
        self.keys('\n')
        self.fetch.assert_any_call(['files', '~/Work/Demo Project/README.md'], interactive=True)
        self.keys('\x12', *'README', '\n')
        self.assertEqual(v.line, commands[-1])
        self.submit('/history Work')
        self.assertEqual([line for _, line in v.rows[-3:]], commands[1:])
        self.submit('/theme dark')
        saved = next(Path(self.home).rglob('Studio.json')).read_text()
        self.assertNotIn('/files', saved)
        self.assertNotIn('Work', saved)
        self.submit('/session off')
        self.assertFalse(v.history)
        self.submit('/session Studio')
        self.assertEqual(v.history, ['/help', '/theme dark'])

    def test_private_arguments_do_not_enter_prompt_recall(self):
        for line in ('/ask private', '/notify private', '/logs --find private', '/files /one /two',
                     '/apps /private', '/assistant search private', '/agents private',
                     '/network vpn connect private', '/bluetooth connect private',
                     '/scene edit Test document private', '/widgets create private',
                     '/workflow insert Test 1 private', '/audio volume 25 @private',
                     '/team private', '/compare private', '/chats private', '/custom private'):
            self.assertFalse(tui.local_recall(tui.parse(line)), line)

    def test_named_session_recall_and_switch(self):
        v = self.view
        self.submit('/session Focus')
        self.submit('/status')
        self.assertIsNotNone(v.deadline())
        v.key('\x1b')
        self.assertIsNone(v.deadline())
        self.submit('/bookmark')
        self.submit('/pin /jobs')
        self.submit('/ask private message')
        self.submit('/session off')
        self.assertFalse(v.history)
        self.assertIsNone(v.last)
        self.assertNotIn('private message', next(Path(self.home).rglob('Focus.json')).read_text())
        self.submit('/session Focus')
        self.assertEqual([item[0] for item in v.actions], ['/jobs', '/status'])
        self.assertIn('Windows 2', v.actions[-1][1])
        self.assertEqual(v.history, ['/status'])
        v.set_line('unfinished')
        v.key('\x12')
        v.key('s')
        v.draw()
        v.key('\x1b')
        self.assertEqual(v.line, 'unfinished')
        v.key('\x12')
        v.draw()
        v.key('\n')
        self.assertEqual(v.line, '/status')
        self.assertIsNone(v.dashboard)
        self.submit('/session forget Focus')
        v.key('\x1b')
        self.assertEqual(v.sessions.name, 'Focus')
        self.submit('/session forget Focus')
        v.key('y')
        self.assertFalse(v.sessions.name or v.history)

    def test_resume_new_process_does_not_replay(self):
        with self.assertRaisesRegex(ValueError, 'No saved sessions'):
            self.submit('/resume')
        self.assertEqual(list(Path(self.home).iterdir()), [])
        self.submit('/session First')
        self.submit('/pin /quiet off')
        self.submit('/session Second')
        self.submit('/pin /quiet on')
        first = next(Path(self.home).rglob('First.json'))
        os.utime(first, (1, 1))
        self.view = tui.Console(self.screen)
        self.assertFalse(self.view.sessions.name)
        self.submit('/resume')
        self.assertEqual(self.view.sessions.name, 'Second')
        self.assertEqual(self.view.actions, [('/quiet on', 'Pinned')])
        self.assertEqual([c.args[0] for c in self.fetch.call_args_list], [['status'], ['status']])

    def test_multiline_stays_editable_and_paste_is_data(self):
        v = self.view
        for seq in ('[13;2u', '[27;2;13~'):
            v.set_line('Switch to dark mode')
            self.screen.get_wch.side_effect = iter(seq)
            self.assertTrue(v.read_paste())
            for char in 'Mute audio':
                v.key(char)
            v.draw()
            self.assertEqual(v.line, 'Switch to dark mode\nMute audio')
            v.key(curses.KEY_UP)
            self.assertEqual(v.pos, 10)
            v.key(curses.KEY_DOWN)
            self.assertEqual(v.pos, len(v.line))
            with patch.object(v, 'propose') as propose:
                v.submit()
                propose.assert_called_once_with([['theme', 'dark'], ['audio', 'mute']])
        v.set_line('/quiet off\n/theme dark')
        with self.assertRaises(ValueError):
            v.submit()
        v.set_line('')
        self.screen.get_wch.side_effect = iter('[200~/quit\ny\x1b[201~')
        v.read_paste()
        self.assertEqual(v.line, '/quit y')
        self.fetch.assert_called_once()
        self.assertEqual(composer.layout('ab界\nx', 3, 3, 2), (['ab', '界'], 1, 2))

    def test_thread_search_only_reports_matched_titles(self):
        broker = Mock()
        broker.ui_state_payload.return_value = {'threads': [
            {'title': 'Work', 'id': 'a', 'messages': [{'role': 'assistant', 'text': 'Private reply'}]},
            {'title': 'Home', 'id': 'b', 'messages': [{'role': 'tool', 'text': 'Private tool result'}]}]}
        result = assistant(broker, ['assistant', 'search', 'PRIVATE'])
        self.assertEqual([t['id'] for t in result['threads']], ['a'])
        self.assertNotIn('Private', repr(result))
        self.assertEqual(next(tui.actions(result))[0], '/chat a')
        broker.show.assert_not_called()

    def test_diagnose_review_then_verify(self):
        v = self.view
        self.fetch.return_value = dict(outputs=[dict(label='Speakers', selected=True, available=True,
                                                     mute=True, volume=60, target='@sink-A')])
        self.submit("Why can't I hear any audio?")
        self.assertIsNotNone(v.diagnosis)
        self.assertFalse(v.history)
        self.assertNotIn("can't", repr(v.rows))
        with patch('console_tui.rpc', return_value=dict(lines=['Unmute'], revision='a')) as rpc:
            v.key('\n')
            v.key('\n')
            self.assertEqual(v.planner.phase, 'review')
            self.assertTrue(all(c.args[0][1] == 'preview' for c in rpc.call_args_list))
            self.fetch.return_value['outputs'][0]['mute'] = False
            v.key('y')
            while v.planner.running:
                v.planner.future.result(timeout=2)
                v.planner.tick(v)
            self.assertEqual(v.planner.outcomes[0][0], 'Verified')
            self.assertEqual(sum(c.args[0][1] == 'apply' for c in rpc.call_args_list), 1)
            v.draw()
