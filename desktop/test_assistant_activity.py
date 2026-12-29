# SPDX-License-Identifier: GPL-2.0-or-later
"""What a chat's row in Assistant counts from, and what the broker tells it a turn is doing."""
from __future__ import annotations

import json
import os
from pathlib import Path
import sys
import tempfile
import threading
import time
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate()
import assistant_streams
from assistant_broker import AssistantBroker
from assistant_drivers import BaseTurnHandle

# Every phrase the list once accepted from a chat's status. An agent can title a tool with any.
PHRASES = ('Starting…', 'Responding…', 'Working…', 'Resuming…', 'Reading text in the image on this device…',
           'Question skipped', 'Permission denied', 'Summarizing section 1 of 3', 'Using a tool')
KINDS = {'starting', 'resuming', 'summarizing', 'responding', 'working', 'tool', 'skipped', 'denied'}
SECRET = '/private/path'


def chat(**more):
    return dict(id='t', messages=[], running=False, updated_at=1000.0) | more


def turn(**more):
    """A chat saved in the middle of a turn that began a while ago."""
    return dict(id='thread', numeric_id=1, provider='claude', title='Maintenance', running=True, updated_at=900.0,
                activity_at=1000.0, activity_seen=['a', True, False],
                messages=[{'id': 'u', 'role': 'user', 'text': 'Go'},
                          {'id': 'a', 'role': 'assistant', 'text': 'So far'}]) | more


class ActivityTest(unittest.TestCase):
    def at(self, thread, now):
        with mock.patch.object(assistant_streams.time, 'time', return_value=now):
            return assistant_streams.row_facts(thread)

    def test_a_chat_from_before_keeps_its_own_age(self):
        thread = chat()
        self.assertEqual(self.at(thread, 5000), {'activity_at': 1000.0})

    def test_a_message_a_reply_and_a_question_move_it(self):
        thread = chat()
        self.at(thread, 1000)
        thread.update(running=True, updated_at=2000.0, messages=[{'id': 'u'}, {'id': 'a'}])
        self.assertEqual(self.at(thread, 2000), {'activity_at': 2000, 'turn_started': 2000.0,
                                                 'activity': {'kind': 'working'}})
        # Words arriving, a tool and a minute passing are not news.
        thread.update(status='Using a tool')
        thread['messages'][-1]['text'] = 'So far'
        self.assertEqual(self.at(thread, 2060)['activity_at'], 2000)
        thread['pending_question'] = {'id': 'q'}
        self.assertEqual(self.at(thread, 2100)['activity_at'], 2100)
        thread['pending_question'] = None
        self.assertEqual(self.at(thread, 2200)['activity_at'], 2200)
        thread['running'] = False
        self.assertEqual(self.at(thread, 2300), {'activity_at': 2300})

    def test_reading_and_renaming_do_not(self):
        thread = chat(unread='a')
        self.at(thread, 1000)
        thread.update(unread='', title='Another name', favorite=True)
        self.assertEqual(self.at(thread, 9000)['activity_at'], 1000.0)

    def test_quitting_that_withdraws_a_question_does_not(self):
        thread = chat(pending_question={'id': 'q'})
        thread['running'] = True
        self.at(thread, 1000)
        thread.update(pending_question=None, _pausing_turn=True)
        self.assertEqual(self.at(thread, 9000)['activity_at'], 1000.0)

    def test_what_a_turn_is_doing_is_a_word_and_whole_numbers(self):
        thread = chat(running=True, messages=[{'id': 'a', 'tools': []}])
        assistant_streams.doing(thread, 'summarizing', part=2, of=5)
        self.assertEqual(self.at(thread, 2000)['activity'], {'kind': 'summarizing', 'part': 2, 'of': 5})
        thread['messages'][-1]['tools'] = [{'state': 'running', 'label': SECRET}]
        self.assertEqual(self.at(thread, 2000)['activity'], {'kind': 'tool'})

    def test_finished_runs_are_passed_failed_or_did_not_finish(self):
        outcome = assistant_streams.ci_outcome
        self.assertEqual(outcome(['success', 'skipped', 'neutral']), 'passed')
        for bad in ('failure', 'timed_out', 'startup_failure', 'action_required'):
            self.assertEqual(outcome(['success', bad, 'cancelled']), 'failed', bad)
        for cut in ('cancelled', 'stale'):
            self.assertEqual(outcome(['success', cut]), 'unfinished', cut)


class BrokerActivityTest(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        root = Path(temporary.name)
        self.home, self.runtime = root / 'home', root / 'run'
        self.home.mkdir()
        self.runtime.mkdir(mode=0o700)
        self.threads_path = self.home / 'threads.json'
        self.enterContext(mock.patch.dict(os.environ, {'HOME': str(self.home), 'LUMEN_ASSISTANT_TEST': '1'}))

    def broker(self, *threads):
        if threads:
            self.threads_path.write_text(json.dumps(dict(threads=list(threads), active_thread_id=threads[0]['id'])))
        broker = AssistantBroker(runtime_dir=self.runtime, out_dir=self.runtime, home_dir=self.home,
                                 personal=True, pref_path=self.home / 'prefs.json', threads_path=self.threads_path)
        self.addCleanup(broker.shutdown)
        return broker

    def saved(self):
        return json.loads(self.threads_path.read_text())['threads'][0]

    def test_no_tool_title_reaches_the_list(self):
        broker = self.broker()
        thread = broker.threads[0]
        thread.update(mode='full_access', provider='codex')
        told = []

        def look():
            told.append(broker.ui_state_payload()['threads'][0]['activity'])

        def provider(spec, request, callbacks, handle, runtime):
            look()
            for number, phrase in enumerate(PHRASES):
                callbacks.on_tool_event(f'tool-{number}', f'{phrase} · {SECRET}', 'running', SECRET)
                look()
                callbacks.on_tool_event(f'tool-{number}', f'{phrase} · {SECRET}', 'done', SECRET)
                look()
            callbacks.on_text_delta(f'Summarizing section 1 of 3 · {SECRET}')
            look()

        with mock.patch.object(broker._pool, 'submit') as submit, \
                mock.patch('assistant_broker.execute_provider_turn', side_effect=provider):
            broker.send_prompt(thread['id'], 'Go')
            worker, *args = submit.call_args.args
            worker(*args, **submit.call_args.kwargs)
        self.assertEqual(told[0], {'kind': 'starting'})
        self.assertEqual(told[1:-1], [{'kind': 'tool'}, {'kind': 'working'}] * len(PHRASES))
        self.assertEqual(told[-1], {'kind': 'responding'})
        self.assertTrue(all(activity['kind'] in KINDS for activity in told))

    def test_a_restart_keeps_the_age_of_a_chat_that_was_asking(self):
        broker = self.broker(turn(activity_seen=['a', True, True], pending_question={'id': 'q'}))
        thread = broker.threads[0]
        self.assertEqual(broker.ui_state_payload()['threads'][0]['activity_at'], 1000.0)
        self.assertEqual(thread['unread'], 'a')  # the turn it cut off has not been seen
        broker._save_threads_locked()
        self.assertEqual(self.saved()['activity_at'], 1000.0)

    def test_a_crash_after_stop_keeps_the_unseen_outcome(self):
        item = turn()
        item['messages'][-1]['stop_requested'] = True
        broker = self.broker(item)
        thread = broker.threads[0]
        self.assertTrue(thread['messages'][-1]['stopped'])
        self.assertEqual((thread['unread'], thread['activity_at']), ('a', 1000.0))

    def test_a_request_is_saved_with_its_date(self):
        broker = self.broker()
        thread = broker.threads[0]
        thread.update(running=True, messages=[{'id': 'a', 'role': 'assistant', 'text': ''}])
        turn_handle = broker._turn_handles[thread['id']] = BaseTurnHandle()
        broker._save_threads_locked()
        thread['activity_at'] = 1000.0
        broker._save_threads_locked()
        self.assertEqual(self.saved()['activity_at'], 1000.0)
        with mock.patch.object(broker, '_attention_notice'):
            asking = threading.Thread(target=broker._request_thread_permission,
                                      args=(thread['id'], 'Edit a file', SECRET, 'Edit'),
                                      kwargs=dict(turn=turn_handle), daemon=True)
            asking.start()
            deadline = time.monotonic() + 5
            while self.saved().get('activity_at') == 1000.0 and time.monotonic() < deadline:
                time.sleep(.01)
            asked = self.saved()['activity_at']
            self.assertGreater(asked, 1000.0)
            broker.resolve_approval(thread['id'], thread['pending_approval']['id'], 'allow_once')
            asking.join(5)
        self.assertGreaterEqual(self.saved()['activity_at'], asked)
        broker._turn_handles.clear()

    def test_choosing_a_chat_is_not_yet_seeing_it(self):
        broker = self.broker(turn(running=False, unread='a'))
        broker._dispatch_ui_op(dict(op='select_thread', thread_id='thread'))
        self.assertEqual(broker.threads[0]['unread'], 'a')
        broker._dispatch_ui_op(dict(op='mark_read', thread_id='thread', message_id='a'))
        self.assertFalse(broker.threads[0]['unread'])


if __name__ == '__main__':
    unittest.main()
