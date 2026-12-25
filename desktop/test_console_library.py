# SPDX-License-Identifier: GPL-2.0-or-later
"""Shared broker metadata and live keyboard navigation with disposable threads."""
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
from console_library import Library
from console_rich import clip, width, wrap


class LibraryTests(unittest.TestCase):
    def setUp(self):
        home = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.dict(os.environ, HOME=str(home), LUMEN_ASSISTANT_TEST='1',
                                     XDG_RUNTIME_DIR=str(home), NO_COLOR='1'))
        desk = Mock()
        desk.notifications.private.return_value = False
        desk.mcp.config.enabled = False
        self.broker = b = AssistantBroker(desk, runtime_dir=home, out_dir=home, home_dir=home,
                                         pref_path=home/'settings', threads_path=home/'threads', personal=True)
        self.addCleanup(b.shutdown)
        self.submit = self.enterContext(patch.object(b._pool, 'submit'))
        self.first = b.threads[0]
        self.first.update(title='Writing', updated_at=100, messages=[dict(
            id='m-t1', role='assistant', text='München trip', thinking='private',
            tools=[dict(label='private')], error='')])
        self.second = b._create_thread_locked(title='Research', scratch=True)
        self.second.update(updated_at=200, draft_text='private', attachments=[dict(text='private')])

    def rpc(self, argv):
        self.assertEqual(argv[:2], ['_chat', 'library'])
        return self.broker.console_request(argv[1:])

    def panel(self, topic='chats', query=''):
        return Library(topic, self.rpc, query)

    def draw(self, panel, w=92, h=26):
        view = Mock(palette=Palette())
        screen = []

        def put(y, x, text, style):
            self.assertTrue(0 <= x < w-1 and 0 <= y < h, (y, x, text))
            screen.append(clip(text, w-x-1))

        panel.draw(view, put, h, w, wrap, clip, width)
        return '\n'.join(screen)

    def test_search_matches_visible_text_only_and_escape_restores_location(self):
        p = self.panel()
        self.assertEqual(p.selected, self.second['id'])
        self.assertIsNone(p.next_tick)
        p.key('\x06')
        p.paste('MÜNCHEN')
        p.key('\n')
        self.assertEqual(p.key('\n'), self.first['id'])
        self.assertNotIn('trip', json.dumps(p.data))
        p.key('\x1b')
        self.assertEqual(p.selected, self.second['id'])
        self.assertEqual(p.key('\x1b'), 'back')
        self.assertFalse(self.panel(query='private').rows)
        self.assertNotIn('private', json.dumps(p.data))
        self.assertEqual(p.key('n'), 'new')
        self.submit.assert_not_called()

    def test_favorite_and_rename_survive_reload_without_affecting_active_or_draft(self):
        b = self.broker
        active = b.active_thread_id
        p = self.panel()
        p.key('r')
        p.key('\x15')
        p.paste('Review')
        p.key('\x01')
        p.paste('Notes · ')
        self.assertEqual(self.second['title'], 'Research')
        p.key('\n')
        self.assertEqual(self.second['title'], 'Notes · Review')
        p.key(curses.KEY_DOWN)
        p.key('f')
        self.assertEqual(p.index, 0)
        self.assertIn('[Favorite] Writing', self.draw(p))
        b._load_threads()
        self.assertEqual(b.active_thread_id, active)
        thread = b._find_thread_locked(self.second['id'])
        self.assertEqual(thread['draft_text'], 'private')
        self.assertEqual(thread['attachments'], [dict(text='private')])
        self.assertEqual(thread['title'], 'Notes · Review')
        p = self.panel()
        self.assertEqual(p.selected, self.first['id'])
        p.key('f')
        self.assertEqual(p.index, 1)
        self.assertFalse(p.rows[1]['favorite'])
        self.submit.assert_not_called()

    def test_stale_edits_invalid_titles_and_storage_failure(self):
        p = self.panel()
        selected = self.second
        row = p.rows[0]
        req = ['library', 'rename', row['id'], row['revision']]
        for name in ('', '\t', 'a\nb', 'New Thread', 'x'*65, 'x\x1by'):
            with self.assertRaises(ValueError):
                self.broker.console_request([*req, name])
        with patch.object(self.broker, '_save_threads_locked', return_value=False):
            p.key('f')
            self.assertIn('Could not save', p.note)
            self.assertNotIn('favorite', selected)
        p.key('r')
        p.key('\x15')
        p.paste('Do not apply')
        selected['title'] = 'Changed elsewhere'
        p.key('\n')
        self.assertIn('changed', p.note)
        self.assertEqual(selected['title'], 'Changed elsewhere')
        with self.assertRaises(ValueError):
            self.broker.console_request(['library', 'favorite', str(selected['numeric_id']),
                                         p.rows[0]['revision'], 'on'])
        self.broker.threads.remove(selected)
        p.key('f')
        self.assertIsNone(p.selected)
        self.assertIsNone(p.key('\n'))
        p.key('f')
        self.assertNotIn('favorite', self.first)

    def test_live_waits_failures_and_selection_during_reorder(self):
        self.first.update(running=True, pending_question=dict(id='q1', question='private'))
        self.second.update(running=True, status='private')
        p = self.panel('agents')
        self.assertIsNotNone(p.next_tick)
        self.assertEqual([r['state'] for r in p.rows], ['Needs answer', 'Running'])
        self.assertNotIn('private', json.dumps(p.data))
        self.second.update(pending_approval=dict(id='q2', detail='private'))
        p.refresh()
        self.assertEqual(p.rows[0]['state'], 'Permission')
        self.assertEqual(p.selected, self.first['id'])
        self.assertEqual(p.index, 1)
        p.key('r')
        self.assertIsNone(p.next_tick)
        p.key('\x1b')
        self.assertIsNotNone(p.next_tick)
        self.first.update(running=False, pending_question=None)
        self.first['messages'][-1]['error'] = 'private'
        p.refresh()
        self.assertEqual(p.data['counts'], {'Permission': 1, 'Failed': 1})
        self.assertNotIn('private', json.dumps(p.data))
        self.first['messages'][-1].update(error='', stopped=True)
        p.refresh()
        self.assertEqual(p.rows[1]['state'], 'Stopped')
        self.broker.threads.remove(self.first)
        p.refresh()
        self.assertEqual(p.index, -1)
        self.assertIsNone(p.key('\n'))
        p.key(curses.KEY_DOWN)
        self.assertEqual(p.key('\n'), self.second['id'])

    def test_roster_seats_each_connected_agent(self):
        b = self.broker
        self.first.update(running=True, pending_question=dict(id='q1', question='private'), provider='codex')
        self.second.update(running=True, provider='custom:gone')
        b._create_thread_locked(title='More', scratch=True).update(running=True, provider='codex')
        data = self.rpc(['_chat', 'library', 'agents', ''])
        roster = {seat['id']: seat for seat in data['roster']}
        self.assertEqual(list(roster), ['claude', 'codex', 'antigravity', 'grok', 'copilot', 'custom:gone'])
        self.assertEqual(roster['codex'], dict(id='codex', name='OpenAI Codex', working=1, waiting=1))
        self.assertEqual(roster['copilot'], dict(id='copilot', name='GitHub Copilot', working=0, waiting=0))
        # A running task keeps its seat even after its agent was removed.
        self.assertEqual(roster['custom:gone'], dict(id='custom:gone', name='custom:gone', working=1, waiting=0))
        self.assertNotIn('private', json.dumps(data))
        signed_out = [dict(status, authState='signed_out') if status['id'] == 'grok' else status
                      for status in b.providers_snapshot()]
        with patch.object(b, 'providers_snapshot', return_value=signed_out):
            self.assertNotIn('grok', [seat['id'] for seat in self.rpc(['_chat', 'library', 'agents', ''])['roster']])
        # Only the unfiltered agent view carries it.
        self.assertNotIn('roster', self.rpc(['_chat', 'library', 'agents', 'More']))
        self.assertNotIn('roster', self.rpc(['_chat', 'library', 'chats', '']))
        b.desktop.notifications.private.return_value = True
        self.assertNotIn('roster', self.rpc(['_chat', 'library', 'agents', '']))

    def test_parallel_turns_and_stop_only_the_reviewed_one(self):
        b = self.broker
        self.second.update(attachments=[], draft_text='')
        for thread in (self.first, self.second):
            b.console_request(['send', thread['id'], b.console_chat(thread['id'])['revision'], 'Ask'])
        p = self.panel('agents')
        self.assertEqual(p.data['counts'], {'Running': 2})
        self.assertEqual(self.submit.call_count, 2)
        self.assertEqual(p.key('\x1b'), 'back')
        self.assertEqual(b.active_turn_count(), 2)
        state = b.console_chat(p.selected)
        b.console_request(['stop', p.selected, state['last']])
        p.refresh()
        self.assertEqual(p.data['counts'], {'Running': 1, 'Stopping': 1})
        self.assertEqual(p.rows[p.index]['state'], 'Stopping')

    def test_shared_and_locked_views_hide_titles_and_refuse_mutations(self):
        p = self.panel()
        row = p.rows[0]
        req = ['library', 'favorite', row['id'], row['revision'], 'on']
        self.broker.desktop.notifications.private.return_value = True
        p.refresh()
        self.assertNotIn('Research', self.draw(p))
        self.assertIsNone(p.key('\n'))
        with self.assertRaises(ValueError):
            self.broker.console_request(req)
        self.broker.desktop.notifications.private.return_value = False
        self.broker.lock_path.touch()
        p.refresh()
        self.assertFalse(p.rows)
        self.assertIn('locked', self.draw(p))
        with self.assertRaises(RuntimeError):
            self.broker.console_request(req)
        self.broker.lock_path.unlink()
        p.key('\x12')
        self.assertEqual(p.selected, row['id'])

    def test_pointer_compact_layout_and_paste_never_dispatch(self):
        p = self.panel()
        self.draw(p, 24, 12)
        event = (0, 5, max(p.cells), 0, curses.BUTTON1_CLICKED)
        with patch('curses.getmouse', return_value=event):
            self.assertIsNone(p.key(curses.KEY_MOUSE))
        self.assertEqual(p.selected, self.first['id'])
        p.paste('f\rr\n')
        self.assertNotIn('favorite', self.first)
        p.key('r')
        p.paste('\nHidden')
        self.assertIn('one line', self.draw(p, 24, 12))
        p.key('\x1b')
        self.assertEqual(self.first['title'], 'Writing')
        p.key('\t')
        self.assertIn('Background agents', self.draw(p))
        self.assertEqual(len(p.rows), 1)
        self.assertEqual(p.selected, self.first['id'])

    def test_wire_bound_for_many_wide_titles(self):
        b = self.broker
        for i in range(40):
            t = b._create_thread_locked(title='🔔'*64, scratch=True)
            t['provider'] = '🔔'*24
        p = self.panel()
        self.assertEqual(len(p.rows), 40)
        self.assertLessEqual(len(json.dumps(dict(result=p.data))), REPLY_LIMIT)
        for _ in range(8):
            self.draw(p, 24, 12)
            p.key(curses.KEY_NPAGE)
        self.draw(p, 24, 12)
        self.assertIn(p.selected, p.cells.values())

    def test_console_search_open_return_and_hidden_polling(self):
        from console_cli import execute
        from console_tui import Console
        self.enterContext(patch('console_tui.execute', return_value=dict(lines=['Desk'], dnd=False, personal=True)))
        self.enterContext(patch('console_tui.rpc', side_effect=self.rpc))
        self.enterContext(patch('console_chat.rpc', side_effect=lambda a: self.broker.console_request(a[1:])))
        screen = Mock()
        screen.getmaxyx.return_value = (22, 78)
        view = Console(screen)
        view.set_line('/agents München')
        view.key('\n')
        view.draw()
        self.assertIsNotNone(view.deadline())
        initial = view.library.selected
        view.key('\n')
        self.assertEqual(view.chat.id, initial)
        self.assertIsNone(view.deadline())
        view.key('\x1b')
        self.assertEqual(view.library.query, 'München')
        self.assertEqual(view.library.selected, initial)
        self.assertIsNotNone(view.deadline())
        view.key('\x1b')
        view.key('\x1b')
        self.assertIsNone(view.library)
        self.assertIsNone(view.deadline())
        self.assertFalse(view.history)
        with patch('console_cli.rpc', side_effect=self.rpc):
            self.assertEqual(execute(['agents', 'München'])['threads'][0]['id'], initial)
            self.assertFalse(execute(['chats', 'private'])['threads'])
        self.submit.assert_not_called()
