# SPDX-License-Identifier: GPL-2.0-or-later
"""Offline tests for reviewed role assignment and cross-model disclosure."""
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

    def panel(self):
        return Compare(self.question, lambda argv: self.broker.console_request(argv[1:]), kind='team')

    def render(self, panel, w=120, h=36):
        labels = []

        def put(y, x, value, style):
            self.assertTrue(0 <= x < w-1 and 0 <= y < h, (x, y, value))
            labels.append(clip(value, w-1-x))

        view = Mock(palette=Palette())
        panel.draw(view, put, h, w)
        y, x = view.screen.move.call_args.args
        self.assertTrue(0 <= x < w-1 and 0 <= y < h)
        return '\n'.join(labels)

    def coding(self, *args):
        import console_coding
        with patch.object(self.broker, '_reply') as reply:
            console_coding.dispatch(self.broker, self.source['id'], dict(args=['coding', *args], request=1), None)
        return reply.call_args.args[1]

    def coding_project(self):
        import subprocess
        if not Path('/usr/bin/git').is_file():
            self.skipTest('Needs Git')
        self.source = self.broker.threads[0]
        self.project = self.broker.home_dir / 'Fieldnotes'
        self.project.mkdir()
        self.source.update(cwd=str(self.project), attached_folders=[str(self.project)])
        def git(*args):
            return subprocess.check_output(['/usr/bin/git', '-C', str(self.project), '-c', 'user.name=Test',
                '-c', 'user.email=test@example.invalid', *args], text=True).strip()
        git('init', '-q', '-b', 'main')
        git('commit', '--allow-empty', '-qm', 'Start')
        choices = self.coding('choices')
        self.args = ['review', choices['revision'], str(self.project), 'Screensaver',
                     '0', 'Add idle timer', '0', 'Cover battery use']
        return git

    def test_parallel_coding_agents_work_in_separate_reviewed_branches(self):
        git = self.coding_project()
        (self.project / 'uncommitted').write_text('keep')
        plan = self.coding(*self.args)
        self.assertEqual(len(plan['members']), 2, plan)
        self.assertFalse(any(Path(m['path']).exists() for m in plan['members']))
        self.submit.assert_not_called()
        sent = self.coding('send', plan['token'])
        self.assertNotIn('error', sent, sent)
        self.assertEqual(len(sent['refs']), 2)
        self.assertEqual(self.submit.call_count, 2)
        for (tid, _), call, member in zip(sent['refs'], self.submit.call_args_list, plan['members']):
            thread = self.broker._find_thread_locked(tid)
            req = call.args[3]
            self.assertEqual(req.cwd, member['path'])
            self.assertEqual(req.prompt, member['prompt'])
            self.assertEqual(thread['attached_folders'], [member['path']])
            self.assertEqual(thread['worktree_origin_thread_id'], self.source['id'])
            self.assertEqual(len(thread['worktree_cleanup_identity']), 3)
            self.assertEqual(thread['group_title'], 'Screensaver')
            self.assertFalse(req.full_access)
            self.assertFalse((Path(req.cwd) / 'uncommitted').exists())
        self.assertEqual(git('branch', '--show-current'), 'main')
        self.assertEqual((self.project / 'uncommitted').read_text(), 'keep')
        self.assertIn('error', self.coding('send', plan['token']))
        self.assertEqual(self.submit.call_count, 2)

    def test_successful_agent_completion_retires_only_its_verified_checkout(self):
        git = self.coding_project()
        git('remote', 'add', 'origin', 'https://git.example.invalid/team/project.git')
        plan = self.coding(*self.args)
        sent = self.coding('send', plan['token'])
        tid, _ = sent['refs'][0]
        thread = self.broker._find_thread_locked(tid)
        path, branch = thread['cwd'], thread['worktree_branch']
        sibling = self.broker._find_thread_locked(sent['refs'][1][0])
        git('-C', path, 'commit', '--allow-empty', '-qm', 'Work')
        head = git('-C', path, 'rev-parse', 'HEAD')
        git('update-ref', 'refs/remotes/origin/' + branch, head)
        git('-C', path, 'branch', '--set-upstream-to=origin/' + branch)
        self.broker._create_thread_locked(title='Unrelated Home chat')
        self.assertEqual(self.broker.threads[0]['cwd'], str(self.broker.home_dir))
        call = self.submit.call_args_list[0]
        with patch('assistant_broker.execute_provider_turn') as provider, \
                patch('assistant_git._published_head', return_value=head) as remote:
            provider.side_effect = lambda spec, req, cb, handle, runtime: cb.on_text_delta('Ready.')
            call.args[0](*call.args[1:], **call.kwargs)
            remote.assert_called_once_with('https://git.example.invalid/team/project.git', 'refs/heads/' + branch)
        self.assertFalse(Path(path).exists())
        self.assertTrue(Path(sibling['cwd']).is_dir())
        self.assertTrue(self.project.is_dir())
        self.assertEqual(git('rev-parse', branch), head)
        self.assertNotIn('worktree_cleanup_identity', thread)
        self.assertEqual(thread['messages'][-1]['text'], 'Ready.')
        self.assertEqual(thread['attached_folders'], [])
        self.assertEqual(thread['mode'], 'safe')

    def test_review_merge_then_retire_a_coding_team_checkout(self):
        import assistant_git
        b = self.broker
        git = self.coding_project()
        plan = self.coding(*self.args)
        tid = self.coding('send', plan['token'])['refs'][0][0]
        thread = b._find_thread_locked(tid)
        path = thread['cwd']
        history = list(thread['messages'])
        def action(verb, **extra):
            request = dict(op='worktree_action_review', thread_id=tid, path=path, action=verb)
            request.update(extra)
            with patch.object(b, '_reply') as reply:
                assistant_git.dispatch_worktree(b, request)
            return reply.call_args.args[1]

        self.assertFalse(action('merge')['ok'])
        thread['running'] = False
        b._turn_handles.pop(tid, None)
        (Path(path) / 'timer.py').write_text('idle = True')
        git('-C', path, 'add', 'timer.py')
        git('-C', path, 'commit', '-qm', 'Timer')
        self.assertFalse(action('cleanup')['ok'])
        for verb in ['merge', 'cleanup']:
            review = action(verb)
            self.assertTrue(review['ok'], review)
            approved = dict(op='worktree_action_apply', review_id=review['review_id'],
                            expected_head=review['head'], target_branch=review['target_branch'],
                            target_head=review['target_head'], kind=review['kind'])
            result = action(verb, **approved)
            self.assertTrue(result['ok'], result)
            self.assertFalse(action(verb, **approved)['ok'])
        self.assertEqual((self.project / 'timer.py').read_text(), 'idle = True')
        self.assertFalse(Path(path).exists())
        self.assertEqual(git('rev-parse', plan['members'][0]['branch']), git('rev-parse', 'HEAD'))
        self.assertEqual(thread['messages'], history)
        self.assertEqual(thread['attached_folders'], [])
        self.assertNotIn('worktree_branch', thread)
        self.assertTrue(Path(thread['cwd']).is_dir())

    def test_coding_team_preserves_prepared_worktrees_on_partial_setup_failure(self):
        import assistant_git
        self.coding_project()
        review = self.coding(*self.args)
        create = assistant_git.create_worktree
        def interrupted(path, branch, **kwargs):
            if branch == review['members'][1]['branch']:
                return dict(ok=False, error='No more space')
            return create(path, branch, **kwargs)
        with patch.object(assistant_git, 'create_worktree', side_effect=interrupted):
            result = self.coding('send', review['token'])
        self.assertEqual(result['refs'], [])
        self.assertEqual(result['paths'], [review['members'][0]['path']])
        self.assertTrue(Path(result['paths'][0]).is_dir())
        self.submit.assert_not_called()

    def test_coding_approval_rejects_changes_before_creating_any_worktree(self):
        git = self.coding_project()
        self.assertIn('error', self.coding(*self.args[:-1], self.args[-3]))
        review = self.coding(*self.args)
        git('commit', '--allow-empty', '-qm', 'New base')
        self.assertIn('error', self.coding('send', review['token']))
        review = self.coding(*self.args)
        self.source['attached_folders'].clear()
        self.assertIn('error', self.coding('send', review['token']))
        self.assertEqual(git('worktree', 'list', '--porcelain').count('worktree '), 1)
        self.submit.assert_not_called()

    def test_native_team_requires_review_and_links_replies_for_synthesis(self):
        b = self.broker
        tid = b.active_thread_id
        def native(*args):
            with patch.object(b, '_reply') as respond:
                b._dispatch_ui_op(dict(op='team', thread_id=tid, args=['team', *args], request=5))
                return respond.call_args.args[1]
        catalog = native('choices')
        review = native('review', catalog['revision'], *self.selection)
        self.submit.assert_not_called()
        sent = native('send', review['token'], *self.selection)
        refs = sent['refs']
        self.assertEqual(len(refs), 2)
        members = [b._find_thread_locked(key) for key, mid in refs]
        self.assertEqual(members[0]['group_id'], members[1]['group_id'])
        self.assertEqual(members[0]['team_refs'], refs)
        self.assertIn('error', native('send', review['token'], *self.selection))
        for t in members:
            t['running'] = False
            t['messages'][1]['text'] = 'Reviewed.'
        flat = [key for pair in refs for key in pair]
        merge = native('synthesis-review', *flat)
        self.assertIn('Reviewed.', merge['prompt'])
        result = native('synthesize', merge['token'], *flat)
        self.assertEqual(b._find_thread_locked(result['refs'][0][0])['group_id'], members[0]['group_id'])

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

        for role in ROLES[:2]:
            self.assertIn(role, self.render(panel, 108, 22))
        self.assertEqual(panel.phase, 'results')
        self.assertEqual(panel.kind, 'team')
        panel.key('m')
        self.assertEqual(panel.phase, 'synthesis', panel.note)
        self.assertIn('Review synthesis', self.render(panel, 24, 12))
        for _ in range(20):
            panel.key(curses.KEY_NPAGE)
        self.assertIn('End of quoted', self.render(panel, 24, 12))
        for _ in range(20):
            panel.key(curses.KEY_PPAGE)
        lines = self.render(panel, 124, 38)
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

    def test_assignments_bound_to_model_independent_review_and_restore(self):
        p = self.panel()
        p.key('e')
        self.assertEqual(p.phase, 'choose')
        p.key(' ')
        p.key(curses.KEY_DOWN)
        p.key(' ')
        p.key('e')
        self.assertIn('Assign task', self.render(p, 24, 12))
        p.key('\x15')
        p.paste('Check supply and\npricing.')
        p.key('\t')
        p.key('\x15')
        p.paste('Market analyst')
        p.key('\n')
        p.key(curses.KEY_UP)
        p.key(' ')
        p.key(curses.KEY_DOWN)
        p.key(curses.KEY_DOWN)
        p.key(' ')
        p.key('\n')
        self.assertEqual(p.phase, 'review', p.note)
        self.assertIn('Market analyst · Check supply and pricing.', self.render(p))
        self.assertIn(self.question, self.render(p))
        p.paste('y\n')
        self.submit.assert_not_called()
        p.key('y')
        self.assertEqual(self.submit.call_count, 2)
        first, second = self.submit.call_args_list
        self.assertEqual(first.args[3].model, self.catalog['options'][1]['model'])
        self.assertIn('Market analyst · Check supply and pricing.', first.args[3].prompt)
        self.assertNotIn('Market analyst', second.args[3].prompt)
        team = restore(self.broker, 'team', p.refs)
        self.assertEqual(team['roles'], ['Market analyst', 'Critic'])
        self.assertEqual(team['question'], self.question)
        self.assertIn('Market analyst', self.render(p))
        agents = self.broker.console_request(['library', 'agents', 'Market analyst'])
        self.assertEqual(agents['threads'][0]['id'], p.refs[0][0])

    def test_edit_cancel_unicode_and_compact_caret(self):
        p = self.panel()
        p.key(' ')
        p.key('e')
        p.key('\x15')
        p.paste('界' * 510)
        for key in (curses.KEY_HOME, curses.KEY_RIGHT, curses.KEY_DC, curses.KEY_END, curses.KEY_BACKSPACE):
            p.key(key)
            self.render(p, 24, 12)
        p.paste('More than four characters')
        self.assertIn('512', p.note)
        p.key('\x1b')
        self.assertEqual(p.tasks, {})
        p.key('e')
        p.key('\x15')
        p.key('\n')
        self.assertEqual(p.phase, 'task')
        self.assertIn('task', p.note)
        self.submit.assert_not_called()

    def test_reject_invalid_or_changed_task_and_external_servers(self):
        values = [self.question, '0', 'Power', 'Inspect power.', '1', 'CPU', 'Inspect CPU.']
        for field, value in [(2, 'x'*25), (2, 'A · B'), (3, ''), (3, 'a\nb'), (3, 'x'*513), (5, 'power')]:
            bad = values.copy()
            bad[field] = value
            with self.subTest(value=value), self.assertRaises(ValueError):
                self.rpc('tasks-review', self.catalog['revision'], *bad)
        for index in (2, 3):
            changed = values.copy()
            changed[index] = 'Other'
            token = self.rpc('tasks-review', self.catalog['revision'], *values)['token']
            with self.assertRaises(ValueError):
                self.rpc('tasks-send', token, *changed)
            with self.assertRaises(ValueError):
                self.rpc('tasks-send', token, *values)
        token = self.rpc('tasks-review', self.catalog['revision'], *values)['token']
        self.broker.config.external_mcp_servers = [dict(id='tools', name='Tools', command='private')]
        self.assertNotIn('private', json.dumps(self.rpc('choices')))
        with self.assertRaises(ValueError):
            self.rpc('tasks-send', token, *values)
        self.submit.assert_not_called()

    def test_live_metrics_never_expose_tool_data_and_followup_waits(self):
        p = self.panel()
        for key in (' ', curses.KEY_DOWN, ' ', '\n', 'y'):
            p.key(key)
        t = self.broker._find_thread_locked(p.refs[0][0])
        t['messages'][1].update(text='partial', tools=[dict(label='private')], thinking='private')
        with patch('console_compare.time.time', return_value=t['updated_at']+24):
            p.refresh()
        self.assertEqual(p.replies[0]['chars'], 7)
        self.assertEqual(p.replies[0]['tools'], 1)
        self.assertNotIn('private', str(p.replies))
        self.assertIn('24s · 7 chars', self.render(p))
        p.key('f')
        self.assertEqual(p.phase, 'results')
        self.assertEqual(self.submit.call_count, 2)

    def test_followup_review_cancel_send_switch_rounds_and_synthesize(self):
        self.start()
        prepare('First', 'team', self.refs)()
        panel = Compare.restore('First', lambda argv: self.broker.console_request(argv[1:]))
        question = 'Which route is drier?'
        panel.key('f')
        panel.paste(question)
        self.assertIn('Team follow-up', self.render(panel, 24, 12))
        panel.key('\n')
        self.assertIn('Review follow-up', self.render(panel))
        panel.key('\x1b')
        self.assertIn(question, self.render(panel))
        panel.key('\n')
        review = panel.followup
        self.assertEqual(len(review['prompts']), 2)
        for i, prompt in enumerate(review['prompts']):
            self.assertIn('> Which trail?', prompt)
            self.assertIn(f'> Answer {i}', prompt)
            self.assertNotIn(f'> Answer {1-i}', prompt)
            self.assertNotIn('private', prompt)
            self.assertTrue(prompt.endswith(question))
        panel.paste('y')
        self.submit.assert_not_called()
        panel.key('y')
        panel.key('y')
        self.assertEqual(self.submit.call_count, 2)
        second = panel.refs
        self.assertNotEqual(second, self.refs)
        self.assertEqual(panel.bookmark, '')
        for i, call in enumerate(self.submit.call_args_list):
            self.assertEqual(call.args[3].prompt, review['prompts'][i])
            self.assertEqual(call.args[3].model, self.threads[i]['model'])
            self.assertNotIn(call.args[1], self.flat)
            self.assertFalse(call.args[3].full_access or call.args[3].attached_folders)
            t = self.broker._find_thread_locked(second[i][0])
            t['running'] = False
            t['messages'][1]['text'] = f'Dry route {i}'
        self.assertEqual(restore(self.broker, 'team', second)['question'], question)
        panel.key('[')
        self.assertIn('Round 1/2', self.render(panel, 24, 12))
        self.assertEqual(panel.bookmark, 'First')
        self.assertEqual(panel.refs, self.refs)
        self.assertIsNone(panel.next_tick)
        panel.key('f')
        self.assertEqual(panel.phase, 'results')
        panel.key(']')
        self.assertEqual(panel.refs, second)
        panel.key('m')
        self.assertIn('> Dry route 0', panel.synthesis['prompt'])
        self.assertNotIn('> Answer', panel.synthesis['prompt'])
        self.assertEqual(self.submit.call_count, 2)

    def test_followup_revalidates_sources_and_rejects_replay(self):
        self.start()
        args = ['Another question?', *self.flat]
        t = self.threads[0]
        for obj, delta in [(t, dict(running=True)), (t, dict(mode='full_access')),
                           (t['messages'][1], dict(text='Changed')),
                           (t['messages'][1], dict(stopped=True)),
                           (t, dict(draft_text='private'))]:
            token = self.rpc('followup-review', *args)['token']
            with self.subTest(delta=delta), patch.dict(obj, **delta), self.assertRaises(ValueError):
                self.rpc('followup-send', token, *args)
            with self.assertRaises(ValueError):
                self.rpc('followup-send', token, *args)
        token = self.rpc('followup-review', *args)['token']
        with self.assertRaises(ValueError):
            self.rpc('followup-send', token, 'New question?', *self.flat)
        with self.assertRaises(ValueError):
            self.rpc('followup-review', 'Different team?', *self.flat[2:], *self.flat[:2])
        with patch.object(self.broker, 'threads', (self.broker.threads*14)[:39]), self.assertRaises(ValueError):
            self.rpc('followup-review', *args)
        self.submit.assert_not_called()

    def test_local_summary_requires_selection_and_reaches_only_one_member(self):
        queries = []
        sharing = False

        def rpc(args):
            if args[0] == '_chat':
                return self.broker.console_request(args[1:])
            queries.append(args)
            if args == ['status']:
                return dict(sharing=sharing)
            self.assertEqual(args, ['power'])
            return dict(available=True, hasBattery=True, capacity=38, acOnline=False, serial='private')

        p = Compare('Why is battery life short?', rpc, kind='team')
        for key in (' ', 'e', '\x0b', curses.KEY_UP):
            p.key(key)
        self.assertIn('Power', self.render(p, 24, 12))
        self.assertEqual(queries, [])
        p.key('\n')
        self.assertEqual(queries, [['status'], ['power'], ['status']])
        self.assertIn('battery 38%', p.draft.fields[1])
        p.key('\n')
        for key in ('\t', ' ', 'e', '\x0b', curses.KEY_UP):
            p.key(key)
        sharing = True
        p.key('\n')
        self.assertIn('sharing', p.note)
        self.assertNotIn('battery 38%', p.draft.fields[1])
        sharing = False
        p.key('\x1b')
        p.key('\n')
        self.assertIn('battery 38%', p.prompts[0])
        self.assertNotIn('battery 38%', p.prompts[1])
        self.assertNotIn('private', str(p.prompts))
        self.submit.assert_not_called()
