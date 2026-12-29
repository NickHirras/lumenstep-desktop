# SPDX-License-Identifier: GPL-2.0-or-later
"""The times a chat's row in Assistant counts from."""
from __future__ import annotations

import copy
from pathlib import Path
import sys
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate()
import assistant_streams


def chat(**more):
    return dict(id='t', messages=[], running=False, updated_at=1000.0, **more)


class ActivityTest(unittest.TestCase):
    def at(self, thread, now):
        with mock.patch.object(assistant_streams.time, 'time', return_value=now):
            return assistant_streams.row_times(thread)

    def test_a_chat_from_before_keeps_its_own_age(self):
        thread = chat()
        self.assertEqual(self.at(thread, 5000), {'activity_at': 1000.0})

    def test_a_message_a_reply_and_a_question_move_it(self):
        thread = chat()
        self.at(thread, 1000)
        thread.update(running=True, updated_at=2000.0, messages=[{'id': 'u'}, {'id': 'a'}])
        self.assertEqual(self.at(thread, 2000), {'activity_at': 2000, 'turn_started': 2000.0})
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

    def test_a_restart_keeps_the_age_and_shows_what_it_cut_off(self):
        thread = chat()
        self.at(thread, 1000)
        thread.update(running=True, messages=[{'id': 'u', 'role': 'user', 'text': 'Go'},
                                              {'id': 'a', 'role': 'assistant', 'text': ''}])
        self.at(thread, 2000)
        saved = copy.deepcopy(thread)
        saved['running'] = False  # as the broker loads it
        assistant_streams.recover_turn(saved, was_running=True)
        self.assertEqual(self.at(saved, 90000), {'activity_at': 2000})
        self.assertEqual(saved['unread'], 'a')
        self.assertTrue(saved['messages'][-1]['stopped'])


if __name__ == '__main__':
    unittest.main()
