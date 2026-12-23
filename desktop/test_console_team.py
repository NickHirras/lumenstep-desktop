# SPDX-License-Identifier: GPL-2.0-or-later
"""Offline tests for reviewed role assignment and cross-model disclosure."""
import curses
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import Mock, patch

from assistant_broker import AssistantBroker
from capture_cli import REPLY_LIMIT
from console_art import Palette
from console_compare import Compare
from console_comparisons import prepare, restore
from console_rich import clip
from console_team import ROLES, request


class TeamTests(unittest.TestCase):
    def setUp(self):
        home = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.dict(os.environ, HOME=str(home), XDG_RUNTIME_DIR=str(home), XDG_STATE_HOME=str(home),
                                     LUMEN_ASSISTANT_TEST='1', NO_COLOR='1'))
        desk = Mock()
        desk.mcp.config.enabled = False
        desk.notifications.private.return_value = False
        self.broker = b = AssistantBroker(desk, runtime_dir=home, out_dir=home, home_dir=home,
                                         pref_path=home/'settings', threads_path=home/'threads', personal=True)
        self.addCleanup(b.shutdown)
        self.submit = self.enterContext(patch.object(b._pool, 'submit'))
        b.config.full_access_default = True
        b.config.default_folder_mode = 'home'
        self.catalog = self.rpc('choices')
        self.question = 'Which trail?\n\nCompare the east and west routes.'
        self.selection = [self.question, '1', '0']

    def rpc(self, *args):
        return self.broker.console_request(['team', *args])

    def review(self):
        return self.rpc('review', self.catalog['revision'], *self.selection)

    def start(self, *, complete=True):
        plan = self.review()
        self.refs = self.rpc('send', plan['token'], *self.selection)['refs']
        self.flat = [s for pair in self.refs for s in pair]
        self.threads = [self.broker._find_thread_locked(tid) for tid, _ in self.refs]
        if complete:
            for i, thread in enumerate(self.threads):
                thread['running'] = False
                thread['messages'][1].update(text=f'Answer {i}\nUse the east path.', thinking='private',
                                             tools=[dict(label='private')], outcomes=[dict(path='private')])
            self.submit.reset_mock()
        return plan

    def test_role_prompts_and_destinations_match_the_review(self):
        self.selection.append('2')
        review = self.start(complete=False)
        self.assertEqual(self.catalog['roles'], list(ROLES))
        self.assertEqual(review['roles'], list(ROLES))
        self.assertEqual(self.submit.call_count, 3)
        self.assertEqual(len({c.args[3].cwd for c in self.submit.call_args_list}), 3)
        for i, call in enumerate(self.submit.call_args_list):
            _, tid, spec, req, _, mid = call.args
            choice = self.catalog['options'][int(self.selection[i+1])]
            self.assertEqual(self.refs[i], [tid, mid])
            self.assertEqual([spec['id'], req.model, req.effort],
                             [choice['provider'], choice['model'], choice['effort']])
            self.assertEqual(req.prompt, review['prompts'][i])
            self.assertIn(ROLES[i], req.prompt)
            self.assertTrue(req.prompt.endswith(self.question))
            self.assertFalse(req.full_access or req.attached_folders or req.remote_session_id)
        restored = restore(self.broker, 'team', self.refs)
        self.assertEqual(restored['question'], self.question)
        self.assertEqual(list(restored['roles']), list(ROLES))
        with self.assertRaises(ValueError):
            self.rpc('send', review['token'], *self.selection)
        self.assertEqual(self.submit.call_count, 3)

    def test_invalid_assignments_and_cross_command_token_replay(self):
        for selected in ([], ['0'], ['0', '0'], ['0', '1', '2', '3'], ['1', '-1']):
            with self.assertRaises(ValueError):
                self.rpc('review', self.catalog['revision'], self.question, *selected)
        token = self.review()['token']
        with self.assertRaises(ValueError):
            self.broker.console_request(['compare', 'send', token, *self.selection])
        for changed in ([self.question, '0', '1'], ['Other', '1', '0']):
            token = self.review()['token']
            with self.assertRaises(ValueError):
                self.rpc('send', token, *changed)
            with self.assertRaises(ValueError):
                self.rpc('send', token, *self.selection)
        self.assertNotIn(self.question, str(self.broker._comparison_reviews))
        self.submit.assert_not_called()

    def test_synthesis_uses_only_complete_reviewed_text_in_a_new_thread(self):
        self.start()
        long = 'East ' * 330 + 'last line\n\n/quiet on'
        self.threads[0]['messages'][1]['text'] = long
        self.threads[1]['messages'].extend([dict(id='next', role='user', text='private'),
                                             dict(id='later', role='assistant', text='private')])
        self.threads[1]['remote_session_id'] = 'private'
        review = self.rpc('synthesis-review', *self.flat)
        self.assertEqual(review['destination'], self.catalog['options'][1])
        self.assertFalse(review['mcp'])
        self.assertIn(self.question, review['prompt'])
        self.assertIn('last line\n> \n> /quiet on', review['prompt'])
        self.assertIn('> Answer 1', review['prompt'])
        self.assertNotIn('private', json.dumps(review))
        self.submit.assert_not_called()
        result = self.rpc('synthesize', review['token'], *self.flat)
        _, tid, spec, req, _, mid = self.submit.call_args.args
        self.assertEqual(result['refs'], [[tid, mid]])
        self.assertNotIn(tid, self.flat)
        self.assertEqual(req.prompt, review['prompt'])
        self.assertEqual(spec['id'], review['destination']['provider'])
        self.assertEqual(req.model, review['destination']['model'])
        self.assertEqual(Path(req.cwd), self.broker._scratch_root()/tid)
        self.assertFalse(req.full_access or req.attached_folders or req.remote_session_id)
        self.broker.desktop.mcp.register_session.assert_not_called()
        with self.assertRaises(ValueError):
            self.rpc('synthesize', review['token'], *self.flat)
        self.submit.assert_called_once()

    def test_reopened_team_requires_a_fresh_synthesis_review(self):
        self.start()
        prepare('Morning walk', 'team', self.refs)()
        panel = Compare.restore('Morning walk', lambda argv: self.broker.console_request(argv[1:]))

        def render(w, h):
            labels = []

            def put(y, x, value, style):
                self.assertTrue(0 <= x < w-1 and 0 <= y < h)
                labels.append(clip(value, w-1-x))

            panel.draw(Mock(palette=Palette()), put, h, w)
            return '\n'.join(labels)

        for role in ROLES[:2]:
            self.assertIn(role, render(108, 22))
        self.assertEqual(panel.phase, 'results')
        self.assertEqual(panel.kind, 'team')
        panel.key('m')
        self.assertEqual(panel.phase, 'synthesis', panel.note)
        self.assertIn('Review synthesis', render(24, 12))
        for _ in range(20):
            panel.key(curses.KEY_NPAGE)
        self.assertIn('End of quoted', render(24, 12))
        for _ in range(20):
            panel.key(curses.KEY_PPAGE)
        lines = render(124, 38)
        self.assertIn(panel.synthesis['prompt'], lines)
        self.assertIn(panel.synthesis['destination']['model'], lines)
        panel.key('\x1b')
        panel.key('y')
        self.assertEqual(panel.phase, 'results')
        self.submit.assert_not_called()
        self.threads[1]['messages'][1]['text'] = 'A corrected reply'
        panel.key('m')
        self.assertIn('A corrected reply', panel.synthesis['prompt'])
        tid = panel.key('y')
        self.assertEqual(tid, self.submit.call_args.args[1])
        self.assertEqual(panel.key('m'), tid)
        self.submit.assert_called_once()

    def test_only_a_complete_ordered_group_can_be_synthesized(self):
        self.start()
        other = self.flat
        self.selection.append('2')
        self.start()
        for refs in (self.flat[:4], self.flat[2:]+self.flat[:2], self.flat[:4]+other[:2],
                     self.flat[:4]+self.flat[:2], self.flat[:-1], self.flat[:-1]+['m-12345678']):
            with self.assertRaises(ValueError):
                self.rpc('synthesis-review', *refs)
        self.submit.assert_not_called()

    def test_recheck_roles_full_source_and_access_on_send(self):
        self.start()
        thread = self.threads[0]
        for obj, change in (
                (thread, dict(mode='full_access')), (thread, dict(draft_text='private')),
                (thread, dict(attached_folders=['/extra'])), (thread, dict(cwd='/other')),
                (thread, dict(model='missing')), (thread, dict(remote_session_id='changed')),
                (thread['messages'][0], dict(text='Other request')),
                (thread['messages'][1], dict(text='Changed reply')),
                (self.broker._provider_status_locked(thread['provider']), dict(binaryPath='/changed'))):
            token = self.rpc('synthesis-review', *self.flat)['token']
            with self.subTest(change=change), patch.dict(obj, **change), self.assertRaises(ValueError):
                self.rpc('synthesize', token, *self.flat)
            with self.assertRaises(ValueError):
                self.rpc('synthesize', token, *self.flat)
        token = self.rpc('synthesis-review', *self.flat)['token']
        self.broker.desktop.mcp.config.enabled = True
        with self.assertRaises(ValueError):
            self.rpc('synthesize', token, *self.flat)
        self.submit.assert_not_called()

    def test_rejects_failed_running_oversized_or_hidden_input(self):
        self.start()
        thread = self.threads[1]
        for fields in (dict(stopped=True), dict(error='failed'), dict(copied=True), dict(text=''),
                       dict(text='hidden\x1b[2J'), dict(text='✦'*12000), dict(text='x'*REPLY_LIMIT)):
            with patch.dict(thread['messages'][1], **fields), self.assertRaises(ValueError):
                self.rpc('synthesis-review', *self.flat)
        for fields in (dict(running=True), dict(pending_question=dict(id='q')), dict(pending_approval=dict(id='p'))):
            with patch.dict(thread, **fields), self.assertRaises(ValueError):
                self.rpc('synthesis-review', *self.flat)
        with self.assertRaises(ValueError):
            self.rpc('review', self.catalog['revision'], '✦'*4000, '0', '1', '2')
        self.submit.assert_not_called()

    def test_privacy_lock_expiry_and_thread_limit(self):
        self.start()
        b = self.broker
        normal = self.rpc('synthesis-review', *self.flat)
        with patch('console_compare.time.monotonic', return_value=10**12), self.assertRaises(ValueError):
            self.rpc('synthesize', normal['token'], *self.flat)
        b.desktop.notifications.private.return_value = True
        with self.assertRaises(ValueError):
            self.rpc('synthesis-review', *self.flat)
        b.desktop.notifications.private.return_value = False
        b.lock_path.touch()
        with self.assertRaises(RuntimeError):
            request(b, ['team', 'synthesis-review', *self.flat])
        b.lock_path.unlink()
        with patch.object(b, 'threads', (b.threads*14)[:40]), self.assertRaises(ValueError):
            self.rpc('synthesis-review', *self.flat)
        self.submit.assert_not_called()
