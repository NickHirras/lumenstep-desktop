# SPDX-License-Identifier: GPL-2.0-or-later
"""Persistent, reversible Assistant thread archiving and busy-setting guards."""
from __future__ import annotations

import json
import os
from pathlib import Path
import sys
import tempfile
import threading
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate()

import assistant_streams
import assistant_titles
from assistant_broker import AssistantBroker
from assistant_drivers import BaseTurnHandle


class AssistantArchiveTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.home = self.root / 'home'
        self.runtime = self.root / 'run'
        self.home.mkdir()
        self.runtime.mkdir(mode=0o700)
        self.threads_path = self.home / 'threads.json'
        self.enterContext(patch.dict(os.environ, {'HOME': str(self.home), 'LUMEN_ASSISTANT_TEST': '1'}))

    def broker(self, *, existing: dict | None = None) -> AssistantBroker:
        if existing is not None:
            self.threads_path.write_text(json.dumps(existing), encoding='utf-8')
        broker = AssistantBroker(
            runtime_dir=self.runtime, out_dir=self.runtime, home_dir=self.home, personal=True,
            pref_path=self.home / 'prefs.json', threads_path=self.threads_path,
        )
        self.addCleanup(broker.shutdown)
        return broker

    def capture_titles(self, broker):
        """Hold title workers until a test explicitly releases the queue."""
        pending = []
        submit = self.enterContext(patch.object(broker.titles._pool, 'submit',
                                                side_effect=lambda *args: pending.append(args)))

        def drain():
            broker.titles.request()
            while pending:
                worker, *args = pending.pop(0)
                worker(*args)

        return submit, drain

    def test_submission_names_chat_once_before_the_first_reply(self):
        b = self.broker()
        titles, drain = self.capture_titles(b)
        chat = b.threads[0]
        chat.update(provider='codex')
        original = 'Can you help me plan a three day trip to Kyoto with my parents?'
        assistant = Mock(side_effect=lambda spec, req, cb, handle, runtime: cb.on_text_delta('Here is a plan.'))
        with patch.object(b._pool, 'submit') as submit, patch('assistant_broker.execute_provider_turn', assistant):
            b.send_prompt(chat['id'], original)
            titles.assert_called_once()
            worker, *args = submit.call_args.args
            self.assertEqual(args[2].prompt, original)
            with patch('assistant_titles._name', return_value='Kyoto family trip') as name:
                drain()
                name.assert_called_once()
                self.assertEqual(name.call_args.args[:3], (b, [original], False))
                self.assertEqual(name.call_args.args[3][:2], ('codex', chat['title_origin']))
                self.assertNotIn('title_origin', b.ui_state_payload()['threads'][0])
            self.assertTrue(chat['running'])
            self.assertEqual(chat['title'], 'Kyoto family trip')
            self.assertEqual(chat['messages'][-1]['text'], '')
            worker(*args, **submit.call_args.kwargs)
            assistant.assert_called_once()
            titles.assert_called_once()
            self.assertEqual(len(chat['messages']), 2)
            self.assertEqual(chat['messages'][0]['text'], original)
            self.assertNotIn('title_pending', b.ui_state_payload()['threads'][0])
        b.shutdown()
        restarted = self.broker()
        self.assertEqual(restarted.threads[0]['title'], 'Kyoto family trip')
        with patch.object(restarted.titles._pool, 'submit') as submit:
            self.connect_assistant(restarted)
            submit.assert_not_called()

    def test_manual_rename_before_the_worker_starts_skips_the_request(self):
        b = self.broker()
        titles, drain = self.capture_titles(b)
        chat = b.threads[0]
        with patch.object(b._pool, 'submit'), patch('assistant_titles._name') as ask:
            b.send_prompt(chat['id'], 'Suggest some spring walks')
            titles.assert_called_once()
            before = b.ui_state_payload()['threads'][0]['library_revision']
            b._dispatch_ui_op(dict(op='organize', action='keep', thread_id=chat['id'],
                                   group='', revision=before, title='Weekend plans'))
            drain()
            ask.assert_not_called()
            self.assertEqual(chat['title'], 'Weekend plans')

    def test_group_and_chat_names_appear_during_two_long_running_turns(self):
        b = self.broker()
        a, c = [b._create_thread_locked(provider='claude') for _ in range(2)]
        release_titles = threading.Event()
        release_turns = threading.Event()
        started = threading.Barrier(3)
        naming = threading.Barrier(3)
        provisional = threading.Event()
        ready = threading.Event()

        def turn(spec, req, cb, handle, runtime):
            started.wait(5)
            release_turns.wait(10)
            cb.on_text_delta('Finished')

        def name(spec, req, cb, handle, runtime):
            if 'shared topic' in req.prompt:
                return 'Display settings'
            naming.wait(5)
            release_titles.wait(10)
            return 'Screensaver motion' if 'motion' in req.prompt else 'Screensaver timer'

        def published(*args, **kwargs):
            if all(t.get('auto_group_title') == 'Screensaver' for t in (a, c)):
                provisional.set()
            if all(t.get('auto_group_title') == 'Display settings' for t in (a, c)):
                ready.set()

        with patch.dict(os.environ, LUMEN_PERSONAL='1'), patch.object(b, '_broadcast_state', published), \
                patch('assistant_broker.execute_provider_turn', side_effect=turn), \
                patch('assistant_drivers.execute_provider_turn', side_effect=name) as ask:
            try:
                b.send_prompt(a['id'], 'Screensaver motion options')
                b.send_prompt(c['id'], 'Screensaver idle delay')
                started.wait(5)
                naming.wait(5)
                b._dispatch_ui_op(dict(op='group_with', thread_id=a['id'], target=c['id']))
                self.assertTrue(provisional.wait(5))
                self.assertEqual(ask.call_count, 2)
                release_titles.set()
                self.assertTrue(ready.wait(5))
                self.assertEqual((a['title'], c['title']), ('Screensaver motion', 'Screensaver timer'))
                self.assertTrue(all(t['running'] and not t['messages'][-1]['text'] for t in (a, c)))
                self.assertIn('Screensaver timer', ask.call_args.args[1].prompt)
                self.assertNotIn('idle delay', ask.call_args.args[1].prompt)
            finally:
                release_titles.set()
                release_turns.set()
                b._pool.shutdown(wait=True)
                b.titles._pool.shutdown(wait=True)
            self.assertEqual(ask.call_count, 3)
            self.assertTrue(all(t['messages'][-1]['text'] == 'Finished' for t in (a, c)))

    def test_title_model_uses_lightest_available_tier_and_supported_effort(self):
        for active, fast in [('claude-opus', 'claude-haiku'), ('gpt-astra', 'gpt-sol'),
                             ('gemini-pro', 'gemini-flash'), ('grok', 'grok-fast'),
                             ('large-12b', 'small-1.5b')]:
            with self.subTest(active=active):
                catalog = [dict(id='tiny', suggested=True), dict(id='nano', disabled=True),
                           dict(id=active, efforts=['high', 'low'])]
                self.assertEqual(assistant_titles._choice(catalog, active), (active, 'low'))
                catalog.append(dict(id=fast, efforts=['high', 'medium', 'minimal']))
                self.assertEqual(assistant_titles._choice(catalog, active), (fast, 'minimal'))
        self.assertEqual(assistant_titles._choice([dict(id='custom', suggested=True)], 'custom'), ('custom', ''))
        self.assertEqual(assistant_titles._choice([dict(id='nano', suggested=True)], 'other'), ('', ''))

    def test_agent_titles_with_a_private_one_shot_request_and_no_local_model(self):
        b = self.broker()
        _, drain = self.capture_titles(b)
        binary = self.root / 'claude'
        binary.write_text("""#!/usr/bin/python3
import json, os, sys
from pathlib import Path
args = sys.argv
assert args[args.index('--model')+1] == 'claude-haiku'
assert args[args.index('--effort')+1] == 'low'
assert '--no-session-persistence' in args and '--strict-mcp-config' in args
assert args[args.index('--tools')+1] == ''
assert not {'--resume', '--add-dir', '--dangerously-skip-permissions'}.intersection(args)
assert 'LUMEN_MCP_SESSION_TOKEN' not in os.environ and 'LUMEN_MCP_SOCKET' not in os.environ
data = json.dumps(json.load(sys.stdin))
assert 'Kyoto' in data and 'private' + '-data' not in data
Path.home().joinpath('cwd').write_text(os.getcwd())
print(json.dumps(dict(type='result', result='Kyoto family travel', session_id='ignored')))
""")
        binary.chmod(0o700)
        status = dict(id='claude', binaryPath=str(binary), installed=True, authState='signed_in',
                      models=[dict(id='claude-opus'), dict(id='claude-haiku', efforts=['high', 'low'])])
        b._provider_cache = [status]
        t = b.threads[0]
        t.update(provider='claude', model='claude-opus', effort='high', title='Plan', title_pending='Plan',
                 title_origin=b.titles.origin(b._provider_spec('claude'), status),
                 draft_text='private-data', remote_session_id='original', full_access=True,
                 messages=[dict(role='user', text='Plan a trip to Kyoto token=private-data'),
                           dict(role='assistant', model='claude-opus', provider='claude', text='private-data')])
        with patch.dict(os.environ, dict(LUMEN_PERSONAL='1', LUMEN_ASSISTANT_TEST='0',
                                         LUMEN_MCP_SESSION_TOKEN='secret', LUMEN_MCP_SOCKET='socket')), \
                patch('local_models.generate') as local:
            drain()
            local.assert_not_called()
        self.assertEqual(t['title'], 'Kyoto family travel')
        cwd = Path((self.home / 'cwd').read_text())
        self.assertEqual(cwd.parent, self.runtime)
        self.assertFalse(cwd.exists())
        self.assertEqual((t['model'], t['effort'], t['remote_session_id'], len(t['messages'])),
                         ('claude-opus', 'high', 'original', 2))

    def test_group_titles_are_bound_to_one_provider_and_account(self):
        b = self.broker()
        _, drain = self.capture_titles(b)
        status = b._provider_status_locked('codex')
        b._provider_cache = [status]
        origin = b.titles.origin(b._provider_spec('codex'), status)
        a, c = [b._create_thread_locked(title=name) for name in ('Kyoto trains', 'Kyoto gardens')]
        for t in (a, c):
            t.update(group_id='trip', provider='codex', title_origin=origin, messages=[
                dict(role='user', text='secret opener'),
                dict(role='assistant', provider='codex', model=status['defaultModel'], text='secret reply')])
        with patch.dict(os.environ, LUMEN_PERSONAL='1'), \
                patch('assistant_drivers.execute_provider_turn', return_value='Japan travel') as ask:
            drain()
            ask.assert_called_once()
            req = ask.call_args.args[1]
            self.assertIn('Kyoto gardens', req.prompt)
            self.assertNotIn('secret', req.prompt)
            self.assertFalse(req.history or req.full_access or req.external_mcp_servers)
            self.assertEqual(a['auto_group_title'], 'Japan travel')
            ask.reset_mock()
            c.update(title='Kyoto tours', title_origin='other account')
            drain()
            self.assertEqual(a['auto_group_title'], 'Kyoto')
            c.update(title='Kyoto buses', title_origin=origin, provider='claude')
            drain()
            c.update(title='Kyoto food', provider='codex')
            with patch('console_policy.local_only', return_value=True):
                drain()
            c['messages'][-1]['error'] = True
            c.update(title='Kyoto lodging')
            drain()
            c['messages'][-1].pop('error')
            status['authState'] = 'needs_login'
            c.update(title='Kyoto tea')
            drain()
            ask.assert_not_called()

    def test_title_deadline_cancels_the_provider_and_keeps_a_local_name(self):
        b = self.broker()
        status = b._provider_status_locked('codex')
        route = ('codex', b.titles.origin(b._provider_spec('codex'), status), status['defaultModel'])

        def slow(spec, request, callbacks, handle, runtime):
            self.assertFalse(callbacks.on_permission_request('read', 'files', 'tool'))
            self.assertTrue(handle._cancel_event.wait(2))
            return 'Too late'

        with patch.dict(os.environ, LUMEN_PERSONAL='1'), patch('assistant_titles._TIMEOUT', .05), \
                patch('assistant_drivers.execute_provider_turn', side_effect=slow) as ask:
            self.assertIn('Kyoto', assistant_titles._name(b, ['Plan a trip to Kyoto'], False, route))
            ask.assert_called_once()

    def test_connected_service_titles_use_only_that_services_models(self):
        b = self.broker()
        status = dict(id='ollama', installed=True, authState='signed_in',
                      models=[dict(id='model:8b'), dict(id='model:1.5b')])
        b._provider_cache = [status]
        route = ('ollama', b.titles.origin(b._provider_spec('ollama'), status), 'model:8b')
        with patch.dict(os.environ, LUMEN_PERSONAL='1'), \
                patch('local_models.generate', return_value='Spring in Kyoto') as generate:
            self.assertEqual(assistant_titles._name(b, ['Kyoto travel plans'], False, route), 'Spring in Kyoto')
            self.assertEqual(generate.call_args.args[:2], ('ollama', 'model:1.5b'))
            with patch('console_policy.local_only', return_value=True):
                self.assertEqual(assistant_titles._name(b, ['Kyoto travel plans'], False, route), 'Kyoto travel plans')
            generate.assert_called_once()

    def test_local_title_generation_is_bounded_and_never_uses_connected_services(self):
        b = self.broker()
        status = dict(id='local', installed=True, authState='signed_in',
                      models=[dict(id='qwen3-4b'), dict(id='qwen3-0.6b')])
        b._provider_cache = [status]
        route = ('local', b.titles.origin(b._provider_spec('local'), status), 'qwen3-4b')
        with patch.dict(os.environ, {'LUMEN_PERSONAL': '1'}), \
                patch('local_runtime.background_available', return_value=True) as available, \
                patch('local_models.performance', return_value='balanced'), \
                patch('local_models.generate', return_value='“Kyoto travel”') as generate:
            def name():
                return assistant_titles._name(b, ['Plan a trip to Kyoto token=abc123 https://example.org'], False, route)
            self.assertEqual(name(), 'Kyoto travel')
            provider, model, messages, *_ = generate.call_args.args
            self.assertEqual((provider, model), ('local', 'qwen3-0.6b'))
            self.assertNotIn('abc123', str(messages))
            self.assertNotIn('example.org', str(messages))
            generate.return_value = 'bad\nanswer'
            self.assertIn('Kyoto', name())
            generate.side_effect = RuntimeError('offline')
            self.assertIn('Kyoto', name())
            available.return_value = False
            generate.reset_mock()
            self.assertIn('Kyoto', name())
            generate.assert_not_called()

    def test_automatic_group_is_generated_once_in_background_and_survives_restart(self):
        b = self.broker()
        a = b._create_thread_locked(title='Screensaver timer')
        c = b._create_thread_locked(title='Screensaver animation')
        ready = threading.Event()
        broadcast = b._broadcast_state

        def check_state():
            broadcast()
            if a.get('auto_group_title') and c.get('auto_group_title'):
                ready.set()

        with patch.object(b, '_broadcast_state', side_effect=check_state):
            b._dispatch_ui_op(dict(op='group_with', thread_id=a['id'], target=c['id']))
            self.assertTrue(ready.wait(5))
        self.assertEqual(a['auto_group_title'], 'Screensaver')
        b.shutdown()
        restarted = self.broker()
        with patch.object(restarted.titles._pool, 'submit') as submit:
            self.connect_assistant(restarted)
            submit.assert_not_called()
        self.assertEqual(restarted._find_thread_locked(c['id'])['auto_group_title'], 'Screensaver')

    def test_automatic_group_names_follow_members_and_respect_manual_names(self):
        b = self.broker()
        a, c, d = [b._create_thread_locked(title=name) for name in
                   ('Screensaver animation', 'Screensaver battery tests', 'Idle timer')]
        a.update(draft_text='private draft', messages=[dict(role='user', text='private prompt')])
        submit, drain = self.capture_titles(b)
        b._dispatch_ui_op(dict(op='group_with', thread_id=a['id'], target=c['id']))
        submit.assert_called_once()
        drain()
        self.assertEqual([t['auto_group_title'] for t in (a, c)], ['Screensaver'] * 2)
        group = a['group_id']
        label = dict(op='label_group', thread_id=a['id'], group=group, label='Personal')
        b._dispatch_ui_op(dict(op='group_with', thread_id=d['id'], target=c['id']))

        def intervene(broker, names, is_group, route):
            self.assertTrue(is_group)
            self.assertCountEqual(names, [t['title'] for t in (a, c, d)])
            broker._dispatch_ui_op(label)
            return 'Stale suggestion'

        with patch('assistant_titles._name', side_effect=intervene):
            drain()
        self.assertTrue(all(t['group_title'] == 'Personal' for t in (a, c, d)))
        b._dispatch_ui_op(label | dict(label=''))
        drain()
        self.assertTrue(all(t['auto_group_title'] == 'Screensaver' for t in (a, c, d)))
        b._dispatch_ui_op(dict(op='leave_group', thread_id=d['id'], group=group))
        self.assertNotIn('auto_group_title', d)

    def test_stale_or_failed_title_never_overwrites_a_manual_edit(self):
        b = self.broker()
        _, drain = self.capture_titles(b)
        t = b.threads[0]
        t.update(title='Prompt', title_pending='Prompt', messages=[
            dict(role='user', text='Prompt'), dict(role='assistant', text='Reply')])
        with patch.object(b, '_save_threads_locked', return_value=False):
            drain()
        self.assertEqual(t['title_pending'], 'Prompt')
        before = b.ui_state_payload()['threads'][0]['library_revision']

        def rename(*args):
            b._dispatch_ui_op(dict(op='organize', action='keep', thread_id=t['id'],
                                   group='', revision=before, title='My choice'))
            return 'Too late'

        with patch('assistant_titles._name', side_effect=rename):
            drain()
        self.assertEqual(t['title'], 'My choice')
        self.assertNotIn('title_pending', t)

    def test_legacy_titles_only_migrate_unambiguous_openers_and_wait_for_privacy(self):
        text = 'How do I change the display scaling on my Chromebook when I connect an external monitor?'
        rows = [dict(id=str(i), title=title, messages=[dict(role='user', text=text),
                     dict(role='assistant', text='Reply')], provider='claude', archived=i == 2)
                for i, title in enumerate((text, 'Hand written', text))]
        b = self.broker(existing=dict(threads=rows))
        submit, drain = self.capture_titles(b)
        b.lock_path.touch()
        b.titles.request()
        b.lock_path.unlink()
        b.set_presentation_hidden(True)
        b.titles.request()
        submit.assert_not_called()
        b.set_presentation_hidden(False)
        submit.assert_called_once()
        drain()
        self.assertLessEqual(len(b.threads[0]['title']), 42)
        self.assertEqual([t['title'] for t in b.threads[1:]], ['Hand written', text])

    def test_new_chat_in_group_copies_only_the_visual_group(self):
        broker = self.broker()
        source = broker.threads[0]
        source.update(group_id='travel', group_title='Travel', attached_folders=['/holiday'],
                      remote_session_id='other', messages=[{'role': 'user', 'text': 'Private'}])
        broker._dispatch_ui_op(dict(op='new_thread', group='travel'))
        chat = broker.threads[0]
        self.assertEqual((chat['group_id'], chat['group_title']), ('travel', 'Travel'))
        self.assertEqual((chat['attached_folders'], chat['messages'], chat['remote_session_id']), ([], [], ''))
        broker._dispatch_ui_op(dict(op='new_thread', group='stale'))
        self.assertNotIn('group_id', broker.threads[0])

    def test_auto_removal_preference_is_persistent_and_rejects_invalid_input(self):
        broker = self.broker()
        self.assertTrue(broker.ui_state_payload()['auto_remove_worktrees'])
        broker._dispatch_ui_op(dict(op='set_auto_remove_worktrees', enabled=False))
        broker._dispatch_ui_op(dict(op='set_auto_remove_worktrees', enabled='yes'))
        self.assertFalse(broker._auto_remove_worktrees_enabled())
        restarted = self.broker()
        self.assertFalse(restarted.ui_state_payload()['auto_remove_worktrees'])
        with patch.object(restarted.config, 'save', return_value=False):
            restarted._dispatch_ui_op(dict(op='set_auto_remove_worktrees', enabled=True))
        self.assertFalse(restarted._auto_remove_worktrees_enabled())

    def test_attention_notices_are_private_and_withdrawn_on_answer_or_stop(self):
        try:
            from notifications import ASSISTANT, Store
        except ModuleNotFoundError as exc:
            if exc.name == 'gi':
                self.skipTest('The shell notification store requires PyGObject')
            raise
        import queue
        from types import SimpleNamespace
        broker = self.broker()
        chat = broker.threads[0]
        tid = chat['id']
        chat.update(title='Private trip plans', running=True)
        broker._create_thread_locked(title='Other conversation')
        store = Store()
        broker.desktop = SimpleNamespace(notifications=store)
        callbacks = queue.Queue()
        broker._run_on_desktop_main = callbacks.put
        broker._broadcast_state = Mock()
        broker.show = Mock()
        for decision in ('answer', 'deny', 'stop'):
            handle = broker._turn_handles[tid] = BaseTurnHandle()
            store.dnd = decision == 'stop'
            def ask():
                if decision == 'deny':
                    broker._request_thread_permission(tid, 'Private command', turn=handle)
                else:
                    broker._request_thread_question(tid, question='Private question', options=['A', 'B'], turn=handle)
            worker = threading.Thread(target=ask, daemon=True)
            worker.start()
            callbacks.get(timeout=3)()
            self.assertEqual(len(store.entries), 1)
            entry = next(iter(store.entries.values()))
            self.assertEqual(entry.source, ASSISTANT)
            self.assertTrue(entry.attention)
            self.assertNotIn('Private', entry.summary + entry.body)
            self.assertEqual(entry.actions, {'default': 'Open Chat'})
            broker.show.reset_mock()
            self.assertTrue(store.activate(entry, 'default'))
            broker.show.assert_called_once_with(thread_id=tid)
            if decision == 'deny':
                self.assertTrue(broker.resolve_approval(tid, chat['pending_approval']['id'], 'deny'))
            elif decision == 'stop':
                broker.stop_turn(tid)
            else:
                self.assertTrue(broker.resolve_question(tid, chat['pending_question']['id'], option_index=0))
            worker.join(3)
            self.assertFalse(worker.is_alive())
            entry.opens()
            broker.show.assert_called_once()
            callbacks.get(timeout=3)()
            self.assertFalse(store.entries)
        broker._turn_handles.clear()
        broker.desktop = None

    def schedule_review(self, broker, thread, **values):
        with patch.object(broker, '_reply') as reply:
            assistant_streams.review_schedule(broker, thread['id'], values, None)
        return reply.call_args.args[1]

    def connect_assistant(self, broker):
        conn = object()
        with patch.dict(broker._clients, {conn: Mock(keeps_messages=False)}):
            broker._dispatch_ui_op({'op': 'keeps_messages'}, conn)

    def interrupted_turn(self, broker, *, stop=False, pause=False, blocked=False, unfinished_tool=False):
        tid = broker.active_thread_id
        started = threading.Event()
        worker_done = threading.Event()

        def provider(spec, req, cb, handle, runtime):
            cb.on_remote_session('saved-provider-session')
            cb.on_text_delta('Partial reply')
            if blocked:
                broker._block_turn_recovery(tid, handle)
            if unfinished_tool:
                cb.on_tool_event('in-flight', 'Send message', 'running', '')
            started.set()
            handle._cancel_event.wait(5)

        original = broker._run_turn_worker

        def worker(*args, **kwargs):
            try:
                original(*args, **kwargs)
            finally:
                worker_done.set()

        thread = broker._find_thread_locked(tid)
        thread.update(mode='full_access', provider='codex')
        with patch('assistant_broker.execute_provider_turn', side_effect=provider), \
                patch.object(broker, '_run_turn_worker', side_effect=worker):
            broker.send_prompt(tid, 'Finish the report')
            self.assertTrue(started.wait(5))
            with broker._lock:
                thread['queued'] = 'Check the citations afterwards.'
                broker._save_threads_locked()
            snapshot = json.loads(self.threads_path.read_text())
            if pause:
                broker._dispatch_ui_op({'op': 'pause_all_and_quit'})
            elif stop:
                broker.stop_turn(tid)
                snapshot = json.loads(self.threads_path.read_text())
            else:
                broker.shutdown()
            self.assertTrue(worker_done.wait(5))
        return tid, snapshot

    def test_crashed_agent_resumes_once_only_when_assistant_opens(self):
        tid, snapshot = self.interrupted_turn(self.broker())
        self.assertEqual(snapshot['threads'][0]['turn_recovery']['sid'], 'saved-provider-session')
        restored = self.broker(existing=snapshot)
        thread = restored._find_thread_locked(tid)
        self.assertFalse(thread['running'])
        self.assertEqual(thread['messages'][-1]['text'], 'Partial reply')
        self.assertEqual(thread['draft_text'], 'Check the citations afterwards.')
        with patch.object(restored._pool, 'submit') as submit:
            self.connect_assistant(restored)
            self.connect_assistant(restored)
            submit.assert_called_once()
            request = submit.call_args.args[3]
            self.assertEqual(request.remote_session_id, 'saved-provider-session')
            self.assertTrue(request.full_access)
            self.assertTrue(request.recovering)
            self.assertEqual(request.prompt, assistant_streams.RECOVERY_PROMPT)
        claimed = json.loads(self.threads_path.read_text())
        self.assertTrue(claimed['threads'][0]['turn_recovery']['claimed'])
        restored.shutdown()
        restarted = self.broker(existing=claimed)
        with patch.object(restarted._pool, 'submit') as submit:
            self.connect_assistant(restarted)
            submit.assert_not_called()
        self.assertIn('interrupted', restarted._find_thread_locked(tid)['messages'][-1]['error'])

    def test_startup_during_screen_sharing_defers_recovery_until_private(self):
        tid, snapshot = self.interrupted_turn(self.broker())
        broker = self.broker(existing=snapshot)
        broker.set_presentation_hidden(True)
        with patch.object(broker._pool, 'submit') as submit:
            self.connect_assistant(broker)
            submit.assert_not_called()
            broker.set_presentation_hidden(False)
            assistant_streams.tick(broker)
            submit.assert_called_once_with(broker._resume_interrupted_turns)
            submit.reset_mock()
            with patch.dict(broker._clients, {object(): Mock(keeps_messages=True)}):
                broker._resume_interrupted_turns()
            self.assertEqual(submit.call_args.args[1], tid)

    def test_quit_pauses_the_turn_and_reopen_continues_in_the_same_broker(self):
        broker = self.broker()
        tid, _ = self.interrupted_turn(broker, pause=True)
        thread = broker._find_thread_locked(tid)
        self.assertTrue(thread['turn_recovery']['paused'])
        with patch.object(broker._pool, 'submit') as submit:
            self.connect_assistant(broker)
            submit.assert_called_once()

    def test_recovery_worker_finishes_without_resending_the_original_prompt(self):
        tid, snapshot = self.interrupted_turn(self.broker())
        broker = self.broker(existing=snapshot)
        done = threading.Event()
        original_worker = broker._run_turn_worker

        def worker(*args, **kwargs):
            try:
                original_worker(*args, **kwargs)
            finally:
                done.set()

        def continuation(spec, req, cb, handle, runtime):
            self.assertEqual(req.remote_session_id, 'saved-provider-session')
            self.assertEqual(req.prompt, assistant_streams.RECOVERY_PROMPT)
            cb.on_text_delta('Finished the remaining work.')

        with patch('assistant_broker.execute_provider_turn', side_effect=continuation) as provider, \
                patch.object(broker, '_run_turn_worker', side_effect=worker):
            self.connect_assistant(broker)
            self.assertTrue(done.wait(5))
            provider.assert_called_once()
        thread = broker._find_thread_locked(tid)
        self.assertFalse(thread['running'])
        self.assertNotIn('turn_recovery', thread)
        self.assertEqual([m['text'] for m in thread['messages']],
                         ['Finish the report', 'Partial reply', 'Finished the remaining work.'])

    def test_restart_holds_turns_with_stop_changed_scope_or_uncertain_actions(self):
        for scenario in ('stop', 'access', 'approval', 'tool'):
            with self.subTest(scenario=scenario):
                tid, snapshot = self.interrupted_turn(
                    self.broker(), stop=scenario == 'stop', blocked=scenario == 'approval',
                    unfinished_tool=scenario == 'tool',
                )
                if scenario == 'access':
                    snapshot['threads'][0]['mode'] = 'safe'
                broker = self.broker(existing=snapshot)
                with patch.object(broker._pool, 'submit') as submit:
                    self.connect_assistant(broker)
                    submit.assert_not_called()
                thread = broker._find_thread_locked(tid)
                self.assertFalse(thread['running'])
                self.assertTrue(thread['messages'][-1]['stopped'])
                self.assertNotIn('turn_recovery', thread)
                broker.shutdown()

    def test_archive_restore_persists_drafts_history_and_selection(self):
        broker = self.broker()
        first = broker._find_thread_locked(broker.active_thread_id)
        first.update(title='Saved work', draft_text='keep this draft', messages=[
            {'id': 'm1', 'role': 'user', 'text': 'keep this history'},
        ], remote_session_id='provider-session', attached_folders=[str(self.home)])
        broker._create_thread_locked(title='Next')
        next_id = broker.active_thread_id

        broker._dispatch_ui_op({'op': 'set_archived', 'thread_id': next_id, 'archived': True})
        self.assertEqual(broker.active_thread_id, first['id'])
        state = broker.ui_state_payload()
        self.assertEqual(len(state['threads']), 2)
        self.assertTrue(next(t for t in state['threads'] if t['id'] == next_id)['archived'])
        with self.assertRaisesRegex(ValueError, 'Restore this conversation'):
            broker.send_prompt(next_id, 'continue', console_revision='stale')
        self.assertEqual(json.loads(self.threads_path.read_text())['active_thread_id'], first['id'])

        broker._dispatch_ui_op({'op': 'set_archived', 'thread_id': first['id'], 'archived': True})
        replacement_id = broker.active_thread_id
        self.assertNotIn(replacement_id, (first['id'], next_id))
        self.assertEqual(broker.ui_state_payload()['active_thread_id'], replacement_id)
        self.assertEqual(len(broker.threads), 3)
        broker.shutdown()
        restarted = self.broker()
        self.assertEqual(restarted.active_thread_id, replacement_id)
        self.assertEqual(sum(bool(t['archived']) for t in restarted.threads), 2)
        restored = next(t for t in restarted.threads if t['id'] == first['id'])
        self.assertEqual((restored['draft_text'], restored['messages'][0]['text']),
                         ('keep this draft', 'keep this history'))
        self.assertEqual((restored['remote_session_id'], restored['attached_folders']),
                         ('provider-session', [str(self.home)]))

        restarted._dispatch_ui_op({'op': 'set_archived', 'thread_id': first['id'], 'archived': False})
        self.assertEqual(restarted.active_thread_id, first['id'])
        self.assertFalse(next(t for t in restarted.ui_state_payload()['threads'] if t['id'] == first['id'])['archived'])

    def test_startup_falls_back_to_first_unarchived_and_legacy_defaults_active(self):
        saved = {'active_thread_id': 'old', 'threads': [
            {'id': 'old', 'archived': True, 'messages': []},
            {'id': 'open', 'messages': []},
        ]}
        broker = self.broker(existing=saved)
        self.assertEqual(broker.active_thread_id, 'open')
        self.assertEqual([t['archived'] for t in broker.threads], [True, False])
        broker.shutdown()

        all_archived = self.broker(existing={'active_thread_id': 'old', 'threads': [
            {'id': 'old', 'archived': True, 'messages': []},
        ]})
        self.assertEqual(len(all_archived.threads), 2)
        self.assertFalse(all_archived._find_thread_locked(all_archived.active_thread_id)['archived'])

    def test_archive_and_select_reject_busy_threads(self):
        broker = self.broker()
        thread = broker._find_thread_locked(broker.active_thread_id)
        tid = thread['id']
        broker._turn_handles[tid] = BaseTurnHandle()  # pending before worker state changes
        broker._dispatch_ui_op({'op': 'set_archived', 'thread_id': tid, 'archived': True})
        self.assertFalse(thread['archived'])
        broker._turn_handles.clear()
        thread['running'] = False
        thread['_recognizing'] = True
        broker._dispatch_ui_op({'op': 'set_archived', 'thread_id': tid, 'archived': True})
        self.assertFalse(thread['archived'])
        thread.pop('_recognizing')
        thread['running'] = True
        broker._dispatch_ui_op({'op': 'close_thread', 'thread_id': tid, 'idle_only': True})
        self.assertIsNotNone(broker._find_thread_locked(tid))
        thread['running'] = False
        with patch.object(broker.voice, 'snapshot', return_value={'thread_id': tid, 'state': 'recording'}):
            broker._dispatch_ui_op({'op': 'set_archived', 'thread_id': tid, 'archived': True})
        self.assertFalse(thread['archived'])
        broker._turn_handles.clear()
        thread['running'] = True
        broker._dispatch_ui_op({'op': 'set_archived', 'thread_id': tid, 'archived': True})
        self.assertFalse(thread['archived'])
        broker._turn_handles.clear()
        thread['running'] = False
        broker._dispatch_ui_op({'op': 'close_thread', 'thread_id': tid, 'idle_only': True})
        self.assertIsNone(broker._find_thread_locked(tid))
        self.assertNotEqual(broker.active_thread_id, tid)
        saved = json.loads(self.threads_path.read_text())
        self.assertEqual(saved['active_thread_id'], broker.active_thread_id)

    def test_provider_model_and_effort_are_unchanged_while_handle_is_pending(self):
        broker = self.broker()
        thread = broker._find_thread_locked(broker.active_thread_id)
        tid = thread['id']
        initial = (thread['provider'], thread['model'], thread['effort'])
        broker._turn_handles[tid] = BaseTurnHandle()
        with patch.object(broker, '_choose_provider_locked') as choose, \
                patch.object(broker, '_resolve_model_and_effort_locked', side_effect=AssertionError('changed')):
            broker._dispatch_ui_op({'op': 'set_provider', 'thread_id': tid, 'provider': 'codex'})
            broker._dispatch_ui_op({'op': 'set_model', 'thread_id': tid, 'model': 'different'})
            broker._dispatch_ui_op({'op': 'set_effort', 'thread_id': tid, 'effort': 'high'})
        choose.assert_not_called()
        self.assertEqual((thread['provider'], thread['model'], thread['effort']), initial)

    def test_failed_save_rolls_back_archiving_and_personal_off_is_not_persisted(self):
        broker = self.broker()
        tid = broker.active_thread_id
        with patch.object(broker, '_save_threads_locked', return_value=False):
            broker._dispatch_ui_op({'op': 'set_archived', 'thread_id': tid, 'archived': True})
        self.assertFalse(broker._find_thread_locked(tid)['archived'])
        self.assertEqual(broker.active_thread_id, tid)

        preview = AssistantBroker(
            runtime_dir=self.runtime / 'preview', out_dir=self.runtime / 'preview', home_dir=self.home,
            personal=False, pref_path=self.home / 'preview-prefs.json',
            threads_path=self.home / 'preview-threads.json',
        )
        self.addCleanup(preview.shutdown)
        preview_id = preview.active_thread_id
        preview._dispatch_ui_op({'op': 'set_archived', 'thread_id': preview_id, 'archived': True})
        self.assertTrue(preview._find_thread_locked(preview_id)['archived'])
        self.assertFalse((self.home / 'preview-threads.json').exists())

    def test_git_scope_rechecked_on_reply_and_terminal_handoff(self):
        broker = self.broker()
        tid = broker.active_thread_id
        thread = broker._find_thread_locked(tid)
        first = self.home / 'first'
        second = self.home / 'Project $(sample)'
        first.mkdir()
        second.mkdir()
        for folder in (first, second):
            broker._dispatch_ui_op(dict(op='attach_folder', thread_id=tid, path=str(folder)))
        self.assertEqual(thread['cwd'], str(first))

        def revoke(path):
            broker._dispatch_ui_op(dict(op='remove_folder', thread_id=tid, path=path))
            return dict(ok=True, branch='private')

        with patch.object(broker, '_reply') as reply, patch('assistant_git.inspect_repository', side_effect=revoke):
            broker._git_slots.acquire()
            broker._inspect_git(None, tid, str(first), 1)
            self.assertFalse(reply.call_args.args[1]['ok'])
            self.assertNotIn('private', repr(reply.call_args))
        self.assertNotIn(str(first), broker._get_thread_allowed_folders(tid))
        self.assertEqual(thread['cwd'], str(second))
        with patch.object(broker, 'desktop', Mock()) as desktop:
            with self.assertRaises(ValueError):
                broker._open_worktrees(tid, str(first))
            desktop.open.assert_not_called()
            broker._open_worktrees(tid, str(second))
            desktop.open.assert_called_once_with('Terminal', args=[
                '-e', '/usr/bin/lumen', 'dev', 'git', 'worktrees', str(second)])
            broker.set_presentation_hidden(True)
            with self.assertRaises(ValueError):
                broker._open_worktrees(tid, str(second))

    def test_delete_is_separate_and_failed_save_preserves_checkpoint(self):
        broker = self.broker()
        tid = broker.active_thread_id
        with patch.object(broker.checkpoints, 'forget_thread') as forget:
            with patch.object(broker, '_save_threads_locked', return_value=False):
                broker._dispatch_ui_op(dict(op='close_thread', thread_id=tid, idle_only=True))
            self.assertEqual(tid, broker.active_thread_id)
            forget.assert_not_called()
            broker._dispatch_ui_op(dict(op='close_thread', thread_id=tid, idle_only=True))
            forget.assert_called_once_with(tid)
            self.assertNotEqual(tid, broker.active_thread_id)

    def test_reopen_keeps_all_saved_threads(self):
        saved_threads = [{'id': f't-{n}', 'archived': n < 40, 'messages': []} for n in range(41)]
        broker = self.broker(existing={'active_thread_id': 't-40', 'threads': saved_threads})
        self.assertEqual(len(broker.threads), 41)
        self.assertEqual(broker.open_thread_count(), 1)
        self.assertEqual(broker.active_thread_id, 't-40')


    def test_groups_are_independent_of_projects_and_restorable(self):
        b = self.broker()
        a, c, d = [b._create_thread_locked(title=name) for name in ('A', 'C', 'D')]
        c.update(attached_folders=['/project'], cwd='/project', running=True)
        b._dispatch_ui_op(dict(op='group_with', thread_id=a['id'], target=c['id']))
        group = a['group_id']
        self.assertEqual((group, ''), (c['group_id'], a['group_title']))
        self.assertNotEqual(a['cwd'], c['cwd'])
        self.assertFalse(a['attached_folders'])
        b._dispatch_ui_op(dict(op='group_with', thread_id=d['id'], target=c['id']))
        b._dispatch_ui_op(dict(op='set_archived', thread_id=d['id'], archived=True))
        info = next(t for t in b.ui_state_payload()['threads'] if t['id'] == a['id'])
        organize = dict(op='organize', thread_id=a['id'], revision=info['library_revision'], group=group,
                        action='label_group', label='Screensaver', title='Battery use', favorite=True)
        b._dispatch_ui_op(organize)
        self.assertEqual([t['group_title'] for t in (a, c, d)], ['Screensaver'] * 3)
        self.assertTrue(a['favorite'])
        b._dispatch_ui_op(organize | dict(title='Stale'))
        self.assertEqual(a['title'], 'Battery use')
        b.shutdown()
        b = self.broker()
        self.assertEqual(b._find_thread_locked(d['id'])['group_title'], 'Screensaver')
        b._dispatch_ui_op(dict(op='leave_group', thread_id=a['id'], group=group))
        self.assertFalse(b._find_thread_locked(a['id'])['group_id'])
        b._dispatch_ui_op(dict(op='dissolve_group', thread_id=c['id'], group=group))
        self.assertFalse(b._find_thread_locked(d['id'])['group_id'])

    def test_rename_inactive_chat_and_group_independently(self):
        b = self.broker()
        first = b._create_thread_locked(title='Reading list')
        other = b._create_thread_locked(title='May notes')
        first['favorite'] = True
        b._dispatch_ui_op(dict(op='group_with', thread_id=first['id'], target=other['id']))
        group = first['group_id']
        info = next(t for t in b.ui_state_payload()['threads'] if t['id'] == first['id'])
        rename = dict(op='organize', thread_id=first['id'], group=group, action='keep',
                      revision=info['library_revision'], favorite=True, title='Summer reading')
        label = dict(op='label_group', thread_id=first['id'], group=group, expected_label='', label='Book club')
        b._dispatch_ui_op(label)
        b._dispatch_ui_op(rename)
        b._dispatch_ui_op(label | dict(label='Stale label'))
        b._dispatch_ui_op(rename | dict(title='Stale name'))
        self.assertEqual(b.active_thread_id, other['id'])
        self.assertEqual((first['title'], other['title']), ('Summer reading', 'May notes'))
        self.assertTrue(first['favorite'])
        self.assertEqual([t['group_title'] for t in (first, other)], ['Book club'] * 2)
        b._dispatch_ui_op(label | dict(expected_label='Book club', label=''))
        self.assertEqual([t['group_title'] for t in (first, other)], ['', ''])
        b.shutdown()
        b = self.broker()
        self.assertEqual(b._find_thread_locked(first['id'])['title'], 'Summer reading')
        self.assertEqual(b._find_thread_locked(other['id'])['group_id'], group)

    def test_group_refuses_stale_hidden_and_failed_writes(self):
        b = self.broker()
        a, c = b.threads[0], b._create_thread_locked()
        msg = dict(op='group_with', thread_id=a['id'], target=c['id'])
        with patch.object(b, '_save_threads_locked', return_value=False):
            b._dispatch_ui_op(msg)
        self.assertNotIn('group_id', a)
        self.assertNotIn('group_id', c)
        b.set_presentation_hidden(True)
        b._dispatch_ui_op(msg)
        self.assertNotIn('group_id', c)
        b.set_presentation_hidden(False)
        c['archived'] = True
        b._dispatch_ui_op(msg)
        self.assertNotIn('group_id', a)

    def test_archived_search_returns_only_identifiers_and_respects_privacy(self):
        b = self.broker()
        t = b.threads[0]
        t['messages'] = [dict(role='assistant', text='An unusual timeout')]
        b._dispatch_ui_op(dict(op='set_archived', thread_id=t['id'], archived=True))
        with patch.object(b, '_reply') as reply:
            msg = dict(op='search_archive', request=4, query='UNUSUAL')
            b._dispatch_ui_op(msg)
            reply.assert_called_with(None, dict(op='archive_matches', request=4, ids=[t['id']]))
            b.set_presentation_hidden(True)
            b._dispatch_ui_op(msg)
            reply.assert_called_with(None, dict(op='archive_matches', request=4, ids=[]))

    def test_queue_rechecks_access_cancel_restart_and_stop(self):
        b = self.broker()
        t = b.threads[0]
        tid = t['id']
        t.update(running=True, draft_text='Check tests', messages=[dict(id='m', role='assistant', text='OK')])
        queue = dict(op='queue', thread_id=tid, text=t['draft_text'])
        with patch.object(b, 'send_prompt') as send:
            b._dispatch_ui_op(queue)
            self.assertEqual(t.get('queued'), 'Check tests', t['status'])
            b._dispatch_ui_op(queue | dict(text=''))
            self.assertEqual(t['draft_text'], 'Check tests')
            b._dispatch_ui_op(queue)
            t.update(running=False, cwd='/changed')
            assistant_streams.advance(b, tid, 'm')
            send.assert_not_called()
            self.assertEqual(t['draft_text'], 'Check tests')
            t['running'] = True
            b._dispatch_ui_op(queue)
            t['running'] = False
            assistant_streams.advance(b, tid, 'm')
            send.assert_called_once()
            t.update(running=True, draft_text='Check tests')
            b._dispatch_ui_op(queue)
            t['running'] = False
            t['messages'][-1]['stopped'] = True
            assistant_streams.advance(b, tid, 'm')
            send.assert_called_once()
            t['running'] = True
            b._dispatch_ui_op(queue)
        b.shutdown()
        saved = self.broker()._find_thread_locked(tid)
        self.assertNotIn('queued', saved)
        self.assertEqual(saved['draft_text'], 'Check tests')

    def test_ci_watch_requires_review_and_stops_on_completion_or_checkout_change(self):
        b = self.broker()
        t = b.threads[0]
        path = self.home / 'project'
        path.mkdir()
        t.update(attached_folders=[str(path)], cwd=str(path))
        plan = dict(path=str(path), repo='github.com/sample/project', commit='1'*40)
        command = ['/usr/bin/gh', 'run', 'list', '--repo', plan['repo'], '--commit', plan['commit']]
        msg = dict(op='watch_ci', thread_id=t['id'], **plan)
        with patch.object(b._pool, 'submit') as submit, patch('console_project._ci', return_value=command), \
                patch('subprocess.run', return_value=Mock(stdout=b'Linux\tsuccess\turl\n')) as run:
            b._dispatch_ui_op(msg)
            submit.assert_not_called()
            t['_ci_offer'] = plan
            b._dispatch_ui_op(msg)
            self.assertEqual(submit.call_count, 1)
            t['activity_at'] = 1.0
            assistant_streams._read_ci(b, t['id'], t['_ci'])
            self.assertIn('1 success', t['ci_status'])
            self.assertNotIn('_ci', t)
            # The result is news of its own, whatever the chat said last.
            self.assertEqual(t['ci_outcome'], 'passed')
            self.assertGreater(t['activity_at'], 1.0)
            # One run that failed among those that passed is a failure.
            t['_ci_offer'] = plan
            b._dispatch_ui_op(msg)
            run.return_value = Mock(stdout=b'Linux\tsuccess\turl\nmacOS\tfailure\turl\n')
            assistant_streams._read_ci(b, t['id'], t['_ci'])
            self.assertEqual(t['ci_outcome'], 'failed')
            t['_ci_offer'] = plan
            b._dispatch_ui_op(msg)
            command[-1] = '2'*40
            assistant_streams._read_ci(b, t['id'], t['_ci'])
            self.assertEqual(run.call_count, 2)
            self.assertNotIn('_ci', t)
            self.assertFalse(t['ci_outcome'])  # ended without reading the runs
            t['_ci_offer'] = plan
            b._dispatch_ui_op(msg)
            watch = t['_ci']
            b._dispatch_ui_op(dict(op='watch_ci', thread_id=t['id']))
            assistant_streams._read_ci(b, t['id'], watch)
            self.assertFalse(t['ci_status'])
            self.assertNotIn('ci_outcome', t)
            self.assertEqual(run.call_count, 2)

    def test_schedule_preserves_drafts_and_never_sends(self):
        b = self.broker()
        t = b.threads[0]
        b._dispatch_ui_op(dict(op='schedule', thread_id=t['id'], interval=3600, text='/review'))
        t['schedule']['due'] = 0
        with patch.object(b, 'send_prompt') as send:
            for field, value in [('running', True), ('archived', True), ('draft_text', 'keep')]:
                old = t[field]
                t[field] = value
                assistant_streams.tick(b)
                self.assertEqual(t['schedule']['due'], 0)
                t[field] = old
            t['activity_at'] = 1.0
            assistant_streams.tick(b)
            self.assertGreater(t['activity_at'], 1.0)
            self.assertEqual(t['draft_text'], '/review')
            self.assertGreater(t['schedule']['due'], 0)
            send.assert_not_called()
        b._dispatch_ui_op(dict(op='schedule', thread_id=t['id'], interval=0))
        self.assertNotIn('schedule', t)

    def test_reviewed_automatic_turn_uses_real_scope_and_pauses_on_worker_error(self):
        broker = self.broker()
        t = broker.threads[0]
        prompt = 'Report changes since the last run.'
        t.update(mode='safe', draft_text=prompt)
        values = dict(interval=3600, text=prompt, source_draft=prompt, provider=t['provider'], model=t['model'])
        review = self.schedule_review(broker, t, **values)
        self.assertIn('token', review, review)
        request = dict(op='schedule', thread_id=t['id'], mode='automatic', review_token=review['token'], **values)
        broker._dispatch_ui_op(request)
        self.assertEqual(t['draft_text'], '')
        schedule = t['schedule']
        for failure in (False, True):
            schedule['due'] = 0
            with patch.object(broker._pool, 'submit') as submit:
                assistant_streams.tick(broker)
                submit.assert_called_once()
                worker, *args = submit.call_args.args
                self.assertEqual(args[2].prompt, prompt)
                self.assertFalse(args[2].full_access)
                with patch('assistant_broker.execute_provider_turn', side_effect=RuntimeError('offline') if failure else None):
                    worker(*args, **submit.call_args.kwargs)
            self.assertNotIn('awaiting_result', schedule)
            self.assertEqual(bool(schedule.get('paused')), failure)
        self.assertTrue(t['messages'][-1]['error'])
        t['draft_text'] = prompt
        broker._dispatch_ui_op(request)
        self.assertIs(t['schedule'], schedule)
        self.assertEqual(t['draft_text'], prompt)

    def test_restart_pauses_an_unfinished_automatic_prompt(self):
        item = dict(id='thread', numeric_id=1, provider='claude', title='Maintenance', running=True,
                    schedule=dict(text='Check logs', mode='automatic', interval=3600, due=0, awaiting_result=True))
        broker = self.broker(existing=dict(threads=[item], active_thread_id='thread'))
        schedule = broker.threads[0]['schedule']
        self.assertTrue(schedule['paused'])
        self.assertNotIn('awaiting_result', schedule)
        with patch.object(broker, 'send_prompt') as send:
            assistant_streams.tick(broker)
            send.assert_not_called()

    def test_automatic_schedule_requires_review_safe_mode_and_pins_access(self):
        b = self.broker()
        t = b.threads[0]
        scope = dict(problem='', revision='review-1', provider=t['provider'], model='model-a',
                     effort='medium', folders=[], mcp=False, external_mcp_ids=[], name='Agent',
                     label='Model A', location='Online', external_mcp_names=[], access_revision='config-a')
        with patch.object(b, '_console_scope_locked', return_value=scope):
            review = self.schedule_review(b, t, interval=3600, text='Review the project',
                                          provider=t['provider'], model='model-a', source_draft='')
            request = dict(op='schedule', thread_id=t['id'], interval=3600, text='Review the project', mode='automatic',
                           provider=t['provider'], model='model-a', source_draft='', review_token=review['token'])
            b._dispatch_ui_op(request | dict(model='different'))
            self.assertNotIn('schedule', t)
            review = self.schedule_review(b, t, interval=3600, text='Review the project',
                                          provider=t['provider'], model='model-a', source_draft='')
            b._dispatch_ui_op(request | dict(review_token=review['token']))
        self.assertEqual(t['schedule']['mode'], 'automatic')
        self.assertEqual(t['schedule']['folders'], [])
        self.assertFalse(t['schedule']['mcp'])

    def test_automatic_schedule_claims_before_send_and_pauses_on_failure(self):
        b = self.broker()
        t = b.threads[0]
        scope = dict(problem='', revision='stable', provider=t['provider'], model='model-a',
                     effort='medium', folders=[], mcp=False, external_mcp_ids=[], name='Agent',
                     label='Model A', location='Online', external_mcp_names=[], access_revision='config-a')
        with patch.object(b, '_console_scope_locked', return_value=scope):
            review = self.schedule_review(b, t, interval=3600, text='Check build', provider=t['provider'],
                                          model='model-a', source_draft='')
            b._dispatch_ui_op(dict(op='schedule', thread_id=t['id'], interval=3600, text='Check build',
                                   mode='automatic', review_token=review['token'], source_draft='',
                                   provider=t['provider'], model='model-a'))
            t['schedule']['due'] = 0
            with patch.object(b, 'send_prompt', return_value={}) as send:
                assistant_streams.tick(b)
                send.assert_called_once_with(t['id'], 'Check build', console_revision='stable')
                saved = json.loads(self.threads_path.read_text())['threads'][0]['schedule']
                self.assertGreater(saved['due'], 0)
                self.assertIn('last_started', saved)
                self.assertTrue(saved['awaiting_result'])
                assistant_streams.turn_finished(t, 'provider unavailable')
                self.assertTrue(t['schedule']['paused'])
                self.assertEqual(t['schedule']['error'], 'provider unavailable')
                assistant_streams.tick(b)
                send.assert_called_once()
            t['schedule']['due'] = 0
            t['schedule'].pop('paused')
            with patch.object(b, 'send_prompt', side_effect=RuntimeError('provider unavailable')) as failed:
                assistant_streams.tick(b)
                failed.assert_called_once()
            self.assertTrue(t['schedule']['paused'])
            self.assertEqual(t['schedule']['error'], 'provider unavailable')
            t['schedule']['due'] = 0
            with patch.object(b, 'send_prompt') as send:
                assistant_streams.tick(b)
                send.assert_not_called()

    def test_automatic_schedule_pauses_when_access_changes_and_skips_private_states(self):
        b = self.broker()
        t = b.threads[0]
        scope = dict(problem='', revision='stable', provider=t['provider'], model='model-a',
                     effort='medium', folders=[], mcp=False, external_mcp_ids=[], name='Agent',
                     label='Model A', location='Online', external_mcp_names=[], access_revision='config-a')
        with patch.object(b, '_console_scope_locked', return_value=scope):
            review = self.schedule_review(b, t, interval=3600, text='Check build', provider=t['provider'],
                                          model='model-a', source_draft='')
            b._dispatch_ui_op(dict(op='schedule', thread_id=t['id'], interval=3600, text='Check build',
                                   mode='automatic', review_token=review['token'], source_draft='',
                                   provider=t['provider'], model='model-a'))
            t['schedule']['due'] = 0
            for hidden, locked in ((True, False), (False, True)):
                b._presentation_hidden = hidden
                if locked:
                    b.lock_path.touch()
                with patch.object(b, 'send_prompt') as send:
                    assistant_streams.tick(b)
                    send.assert_not_called()
                if locked:
                    b.lock_path.unlink()
            b._presentation_hidden = False
            changed = scope | dict(model='model-b')
            with patch.object(b, '_console_scope_locked', return_value=changed):
                assistant_streams.tick(b)
            self.assertTrue(t['schedule']['paused'])
            self.assertIn('model or access changed', t['schedule']['error'])

if __name__ == '__main__':
    unittest.main()
