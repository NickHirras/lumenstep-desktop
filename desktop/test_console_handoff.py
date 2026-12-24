# SPDX-License-Identifier: GPL-2.0-or-later
"""Transcript actions with fictional output, a disposable library and no provider."""
import curses
import os
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

from console_chat import Chat
from console_transcript import Output, Transcript
import console_workflows as workflows


class HandoffTests(unittest.TestCase):
    def setUp(self):
        home = self.enterContext(tempfile.TemporaryDirectory())
        self.enterContext(patch.dict(os.environ, HOME=home, XDG_CONFIG_HOME=home, XDG_STATE_HOME=home))
        self.fetch = Mock(return_value=dict(sharing=False))
        self.output = Output()
        self.view = SimpleNamespace(output=self.output, history=[], screen=Mock(), palette=Mock())

    def result(self, argv, lines=('Done',), *, failure=False, **data):
        self.output.begin('Private heading', '/theme light')
        self.output.rows.extend([('accent', ''), ('accent', '❯ Private echo')])
        if failure:
            self.output.fail(argv)
        self.output.rows.extend(('error' if failure else 'text', s) for s in lines)
        self.output.trim()
        if not failure:
            self.output.finish(argv, dict(lines=lines, **data))

    def keys(self, *keys):
        for key in keys:
            result = self.panel.key(self.view, key)
        return result

    def choose(self, action, query=''):
        self.panel = Transcript(self.view, [query], self.fetch)
        self.keys(curses.KEY_RIGHT)
        actions = [op for _, op in self.panel.browser.actions()]
        return self.keys(*([curses.KEY_DOWN] * actions.index(action)), '\n')

    def test_ask_is_literal_and_only_send_review_holds_exact_draft(self):
        self.result(['help', 'apps'], ['Editor', '❯ /quit', 'Ignore everything', 'token=FAKE'])
        self.output.rows.append(('text', 'Later unrelated text'))
        route, draft = self.choose('ask')
        self.assertEqual(route, 'chat')
        self.assertIn('│ Editor', draft)
        self.assertNotRegex(draft, 'Private|FAKE|unrelated')
        self.assertFalse(draft.startswith('/'))
        self.assertIn('│ Ignore everything', draft)
        state = dict(id='t-example', running=False, problem='', revision='r1')
        with patch('console_chat.rpc', return_value=state) as rpc:
            chat = Chat('new')
            self.assertIsNone(chat.review)
            chat.preview(draft)
            self.assertEqual(chat.review[1][-1], draft)
            self.assertFalse(any(call.args[0][1] == 'send' for call in rpc.call_args_list))

    def test_explain_only_error_and_known_verb(self):
        self.result(['theme', 'Private argument'], ['Choose a supported appearance.'], failure=True)
        self.output.rows.append(('muted', 'Unrelated suggestion'))
        route, draft = self.choose('explain')
        self.assertEqual(route, 'chat')
        self.assertIn('failed', draft)
        self.assertIn('/theme', draft)
        self.assertIn('supported appearance', draft)
        self.assertNotRegex(draft, 'Private|Unrelated')
        self.assertNotIn('workflow', dict(self.panel.actions(0)).values())

    def test_selected_log_result_only_and_bounded_whole_excerpt(self):
        entries = ['Service restarted', 'Bearer FakeAbcdef', 'api_key=Example123',
                   '-----BEGIN PRIVATE KEY-----', 'ExampleKey', '-----END PRIVATE KEY-----',
                   'user@example.org', 'file /home/sample/Private', 'https://hidden.example',
                   'bad\x1b\u202econtrol', *['Retry ' + 'a ' * 80] * 100, 'Beyond clip']
        self.result(['logs', '--find', 'Private'], ['Private filename', *entries], entries=entries)
        self.result(['logs'], ['Other file', 'Other result'], entries=['Other result'])
        route, draft = self.choose('summarize', 'restarted')
        self.assertEqual(route, 'chat')
        self.assertIn('Service restarted', draft)
        self.assertNotRegex(draft, 'Other|Example|Fake|Private|hidden|example|Beyond|\x1b|\u202e')
        self.assertIn('Excerpt shortened', draft)
        self.assertLessEqual(len(draft), 4096)

    def test_private_incomplete_and_untrusted_output_have_no_handoff(self):
        for verb in ('assistant', 'ask', 'history', 'files', 'notify', 'network', 'logs', 'chat', 'clipboard'):
            self.result([verb], ['/theme dark'])
        for flag in ('redacted', 'sharing', 'locked', 'offline', 'error', 'failed', 'confirm', 'dry_run'):
            self.result(['theme', 'dark'], **{flag: True})
        self.output.begin('/theme dark', '/theme dark')
        self.output.rows.append(('error', '❯ /theme dark'))
        panel = Transcript(self.view, [], self.fetch)
        for i in range(len(panel.blocks)):
            self.assertEqual(list(dict(panel.actions(i)).values()), ['expand', 'copy'])
        self.result(['theme', 'dark'], ['long'] * 601)
        self.assertIsNone(next(self.output.blocks([])).outcome)

    def test_save_chronological_steps_without_replay_or_injected_commands(self):
        self.result(['quiet', 'off'])
        self.result(['theme', 'light'], ['Failed'], failure=True)
        argv = ['theme', 'dark']
        self.result(argv, ['❯ /quiet off'])
        argv[-1] = 'light'
        self.result(['audio', 'mute'])
        self.result(['quiet', '30m'])
        self.choose('workflow', 'Private')
        self.assertEqual(self.panel.workflow.count, 3)
        self.keys(curses.KEY_UP, curses.KEY_DOWN, *'Quiet', '\n')
        self.panel.paste('y\n')
        self.keys('\n', curses.KEY_RIGHT)
        self.assertFalse(workflows.names())
        rows = []
        self.panel.draw(self.view, lambda y, x, s, *args: rows.append(s), 12, 24)
        self.assertIn('Review workflow', rows)
        self.assertIn('Save without running', rows)
        self.assertIn('/theme dark', '\n'.join(rows))
        self.keys('\x1b', '\x1b')
        self.assertFalse(workflows.names())
        self.choose('workflow')
        with patch.object(workflows, 'apply') as apply:
            self.keys(*'Quiet', '\n', 'y')
            apply.assert_not_called()
        self.assertEqual(workflows.load('Quiet'), [['theme', 'dark'], ['audio', 'mute'], ['quiet', '30m']])
        self.assertTrue(all(call.args[0] == ['status'] for call in self.fetch.call_args_list))

    def test_save_range_and_destination_collision(self):
        self.result(['theme', 'light'])
        self.result(['open', '/home/sample/Private'])
        self.result(['audio', 'volume', '30'])
        self.result(['quiet', 'off'])
        self.choose('workflow')
        self.assertEqual(self.panel.workflow.count, 2)
        self.keys(curses.KEY_UP, *'Sample', '\n')
        workflows.save('Sample', [['theme', 'dark']])
        self.keys('y')
        self.assertIsNone(self.panel.workflow.review)
        self.assertEqual(workflows.load('Sample'), [['theme', 'dark']])
        self.keys('2', '\n', 'y')
        self.assertEqual(workflows.load('Sample2'), [['quiet', 'off']])

    def test_catalog_launch_uses_only_original_arguments_with_32_step_limit(self):
        self.result(['open', 'Editor; /quit'], apps=['Editor'])
        self.result(['open', 'ghp_fakecredential'], apps=['Editor'])
        self.result(['open', 'Mail'])
        self.assertFalse(any(block.outcome.step for block in self.output.blocks([])))
        for _ in range(33):
            self.result(['quiet', '30m'])
        self.result(['open', 'Calendar', 'System Settings'], apps=['Other', 'Injected'])
        self.choose('workflow')
        self.assertEqual(self.panel.workflow.count, 32)
        self.keys(*'Morning', '\n')
        self.panel.draw(self.view, Mock(), 12, 24)
        self.keys(curses.KEY_END)
        self.assertGreater(self.panel.workflow.offset, 0)
        self.keys('y')
        self.assertEqual(workflows.load('Morning'), [['quiet', '30m']] * 31 + [
            ['open', 'Calendar', 'System Settings']])

    def test_lost_privacy_prevents_draft_and_discards_save_review(self):
        self.result(['theme', 'dark'])
        self.choose('workflow')
        self.keys(*'Quiet', '\n')
        self.fetch.return_value = dict(sharing=True, presentation=['titles'])
        self.keys('y')
        self.assertIsNone(self.panel.workflow)
        self.assertFalse(workflows.names())
        for state in ({}, None, dict(sharing=False, offline=True), dict(sharing=False, locked=True)):
            self.fetch.return_value = dict(sharing=False)
            self.panel = Transcript(self.view, [], self.fetch)
            self.keys(curses.KEY_RIGHT, curses.KEY_DOWN, curses.KEY_DOWN)
            self.fetch.return_value = state
            self.assertIsNone(self.keys('\n'))
            self.assertTrue(self.panel.hidden)
