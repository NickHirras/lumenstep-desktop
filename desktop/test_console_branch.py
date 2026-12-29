# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise branch isolation against the real broker with disposable conversations."""
import copy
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
from capture_cli import LIMIT, REPLY_LIMIT
import console_branch as branch


def pair(i, question=None, answer=None, **flags):
    return [
        dict(id=f'u{i}', role='user', text=question or f'Question {i}', attached_count=1),
        dict(id=f'a{i}', role='assistant', text=answer or f'Answer {i}', thinking='SECRET',
             tools=[dict(label='SECRET', detail='SECRET')], outcomes=[dict(label='SECRET')], **flags),
    ]


class BranchTests(unittest.TestCase):
    def setUp(self):
        home = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.dict(os.environ, HOME=str(home), LUMEN_ASSISTANT_TEST='1',
                                     XDG_RUNTIME_DIR=str(home)))
        desktop = Mock()
        desktop.mcp.config.enabled = False
        self.broker = b = AssistantBroker(desktop, runtime_dir=home, out_dir=home, home_dir=home,
                                         pref_path=home/'settings', threads_path=home/'threads',
                                         personal=True)
        self.addCleanup(b.shutdown)
        self.submit = self.enterContext(patch.object(b._pool, 'submit'))
        self.parent = b.threads[0]
        self.parent.update(messages=pair(1) + pair(2) + pair(3),
                           remote_session_id='SECRET', attached_folders=['/SECRET'],
                           branch_parent='t-ancestor', _thread_allowed_tools={'SECRET'})
        self.tid = self.parent['id']
        self.revision = b.console_chat(self.tid)['revision']
        self.args = b, self.tid, self.revision

    def test_earlier_point_only_copies_reviewed_history(self):
        b = self.broker
        parent = copy.deepcopy(self.parent)
        b.config.full_access_default = True
        b.config.default_folder_mode = 'home'
        choices = b.console_request(['branches', self.tid, self.revision])
        self.assertEqual([p['id'] for p in choices['points']], ['a3', 'a2', 'a1'])
        self.assertNotIn('SECRET', json.dumps(choices))
        preview = b.console_request(['branch-preview', self.tid, self.revision, 'a2'])
        self.assertEqual(preview['count'], 2)
        self.assertNotIn('SECRET', json.dumps(preview))
        self.assertNotIn('Answer 3', preview['draft'])
        self.assertEqual(b.threads, [parent])
        created = b.console_request(['branch', self.tid, self.revision, 'a2', preview['token']])
        self.assertEqual(created['draft'], preview['draft'])
        child = b._find_thread_locked(created['id'])
        self.assertNotIn('SECRET', json.dumps(child))
        self.assertEqual(child['branch_parent'], self.tid)
        self.assertEqual(child['mode'], 'safe')
        self.assertEqual(child['title'], preview['title'])
        for field in ('provider', 'model', 'effort'):
            self.assertEqual(child[field], parent[field])
        for field in ('draft_text', 'remote_session_id', 'attachments', 'attached_folders', 'running'):
            self.assertFalse(child[field])
        self.assertEqual(b.active_thread_id, self.tid)
        scratch = b.home_dir/'LumenStep/Assistant'/child['id']
        self.assertTrue(scratch.is_dir())
        self.assertEqual(b.console_chat(child['id'])['folders'], [str(scratch)])
        self.assertEqual([m['text'] for m in child['messages']], [m['text'] for m in parent['messages'][:4]])
        for row in child['messages']:
            self.assertIn('> ' + row['text'], created['draft'])
            self.assertNotIn(row['id'], [m['id'] for m in parent['messages']])
        saved = json.loads(b.threads_path.read_text())['threads'][0]
        self.assertEqual(saved['messages'], child['messages'])
        self.assertEqual(saved['branch_parent'], self.tid)
        self.assertTrue(all(m.get('copied') for m in saved['messages'] if m['role'] == 'assistant'))
        self.submit.assert_not_called()
        b.desktop.mcp.set_enabled.assert_not_called()
        b.desktop.mcp.register_session.assert_not_called()
        # An edited or entirely replaced draft must be the only text transmitted.
        b.send_prompt(child['id'], 'A different question', console_revision=b.console_chat(child['id'])['revision'])
        request = self.submit.call_args.args[3]
        self.assertEqual(request.prompt, 'A different question')
        self.assertFalse(request.remote_session_id or request.full_access or request.attached_folders)
        # Every save dates the chats for Assistant's list, the untouched parent too.
        dated = ('activity_at', 'activity_seen')
        self.assertEqual({k: v for k, v in self.parent.items() if k not in dated},
                         {k: v for k, v in parent.items() if k not in dated})

    def test_interrupted_and_failed_turns_are_never_offered_or_quoted(self):
        self.parent['messages'] = (pair(0, error='failure') + pair(1, stopped=True)
                                   + pair(2, answer='Stopped.') + pair(3))
        self.assertEqual([p['id'] for p in branch.choices(*self.args)['points']], ['a3'])
        self.assertEqual(branch.preview(*self.args, 'a3')['count'], 1)
        for point in ('a0', 'a1', 'a2', 'u3', 'missing'):
            with self.assertRaises(ValueError):
                branch.preview(*self.args, point)
        self.parent['messages'][-1]['error'] = 'failure'
        with self.assertRaisesRegex(ValueError, 'completed reply'):
            branch.choices(*self.args)

    def test_change_during_review_never_creates_a_thread(self):
        b = self.broker
        token = branch.preview(*self.args, 'a2')['token']
        for updates in [dict(mode='full_access'), dict(running=True), dict(draft_text='Unsent'),
                        dict(attachments=[dict(text='private')]), dict(attached_folders=['/other']),
                        dict(remote_session_id='different'), dict(pending_question={'id': 'q'}),
                        dict(messages=pair(3)), dict(messages=pair(2, answer='edited') + pair(3))]:
            with self.subTest(fields=list(updates)), patch.dict(self.parent, updates), self.assertRaises(ValueError):
                branch.create(*self.args, 'a2', token)
        with self.assertRaises(ValueError):
            branch.create(*self.args, 'a1', token)
        with self.assertRaises(ValueError):
            branch.create(*self.args, 'a2', 'wrong')
        with self.assertRaises(ValueError):
            branch.choices(b, str(self.parent['numeric_id']), self.revision)
        b.lock_path.touch()
        with self.assertRaises(RuntimeError):
            branch.create(*self.args, 'a2', token)
        self.assertEqual(len(b.threads), 1)
        self.submit.assert_not_called()

    def test_limits_control_characters_and_wide_drafts(self):
        self.parent['messages'] = [m for i in range(42, 2, -1) for m in pair(i)]
        choices = branch.choices(*self.args)
        self.assertEqual(len(choices['points']), 32)
        self.assertEqual(branch.preview(*self.args, 'a3')['count'], 6)
        self.parent['messages'] = pair(3, 'Text\x1b\n' + '🌍'*5000, '\n'.join(['🌍']*5000))
        preview = branch.preview(*self.args, 'a3')
        self.assertLessEqual(len(preview['draft']), 3200)
        self.assertNotIn('\x1b', preview['draft'])
        self.assertIn('[excerpt]', preview['draft'])
        self.assertLess(len(json.dumps(preview)), REPLY_LIMIT)
        self.assertLess(len(json.dumps(preview['draft'], ensure_ascii=False).encode()), LIMIT)

    def test_short_question_leaves_space_for_the_selected_answer(self):
        self.parent['messages'] = pair(3, 'Explain', 'x' * 7000)
        draft = branch.preview(*self.args, 'a3')['draft']
        self.assertLessEqual(len(draft), 3200)
        self.assertIn('x' * 2900, draft)
        self.assertIn('[excerpt]', draft)

    def test_reopened_branch_has_independent_text_history(self):
        b = self.broker
        self.parent['messages'][1]['text'] = 'line one\nline two'
        token = branch.preview(*self.args, 'a1')['token']
        result = branch.create(*self.args, 'a1', token)
        self.assertIn('> line one\n> line two', result['draft'])
        b._load_threads()
        state = b.console_chat(result['id'])
        self.assertEqual(state['parent'], self.tid)
        self.assertEqual(b.active_thread_id, self.tid)
        self.assertEqual(state['messages'][-1]['text'], 'line one\nline two')
        self.assertNotIn('SECRET', json.dumps(state))
        self.submit.assert_not_called()

    def test_does_not_evict_an_existing_thread(self):
        self.broker.threads.extend(dict(id=f'older-{i}') for i in range(39))
        with self.assertRaisesRegex(ValueError, 'Archive an unused'):
            branch.choices(*self.args)
