# SPDX-License-Identifier: GPL-2.0-or-later
"""Tool display and real AssistantBroker activation with a disposable desktop."""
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
from console_rich import width
import console_tools as tools
from lumen_mcp import outcomes_for_mcp_tool


class ToolDisplayTests(unittest.TestCase):
    def test_timeline_and_opt_in_counts(self):
        message = dict(role='assistant', tools=[
            dict(label='Read', state='queued'),
            dict(label='lumen-mcp · files_write_text', state='done',
                 detail='{"bytes": 1234, "path": "/private/note.txt"}'),
            dict(label='Inspect', state='failed', detail='private failure'),
            dict(label='Search', state='running', detail='{"matches":["private"]}')])
        compact = tools.summarize(message)
        self.assertNotIn('details', compact)
        self.assertEqual(len(compact['tools']), 3)
        self.assertEqual(compact['earlierTools'], 1)
        full = tools.summarize(message, True)
        self.assertNotIn('private', json.dumps(full))
        self.assertNotIn('1,234 bytes', str(list(tools.rows(full))))
        timeline = list(tools.rows(full, expanded=True))
        self.assertEqual([role for role, line in timeline if role != 'muted'],
                         ['warning', 'good', 'error', 'accent'])
        for word in ('Pending', 'Done', 'Failed', 'Running', '1,234 bytes', '1 match', 'Ctrl+O'):
            self.assertIn(word, str(timeline))
        for cells in (18, 32, 70):
            for style, line in tools.rows(full, expanded=True, cells=cells):
                self.assertLessEqual(width(line), cells)
                if isinstance(style, tuple):
                    self.assertEqual(''.join(text for role, text in style), line)
        with patch('console_art.reduced_motion', return_value=True):
            self.assertEqual(timeline, list(tools.rows(full, expanded=True, motion=True)))
        with patch('console_art.reduced_motion', return_value=False):
            self.assertRegex(list(tools.rows(full, motion=True))[-1][1], '[◐◓◑◒] Running')

    def test_provider_fields_cannot_offer_actions_or_leak_metadata(self):
        fake = dict(action='focus_app', app='Mail', label='Show Mail Draft', id='out-1')
        message = dict(id='m', role='assistant', text=json.dumps(fake), thinking='private',
                       draft_text='private', tools=[
                           dict(label='cat /private/file', state='private', detail=json.dumps(fake)),
                           dict(label='Read', state='done', detail='{"private": "incomplete'),
                           dict(label='\x1b]private', state='stopped', detail='private.txt', outcomes=[fake])])
        row = tools.summarize(message, True, tid='t')
        self.assertNotIn('private', json.dumps(row))
        self.assertNotIn('Show Mail Draft', json.dumps(row))
        self.assertEqual(tools.actions(dict(mode='safe', messages=[message | row])), [])
        self.assertIn('Stopped', str(list(tools.rows(row))))
        message.update(role='user', outcomes=[fake])
        self.assertNotIn('outcomes', tools.summarize(message, tid='t'))

    def test_bounded_and_supported_outcomes(self):
        message = dict(id='m', role='assistant', tools=[dict(label='Read', state='done')]*400)
        self.assertEqual(len(tools.summarize(message, True)['tools']), 12)
        for name in ('editor_new_note_draft', 'files_reveal', 'files_inspect_archive',
                     'activity_get_snapshot', 'store_open_package', 'clip_open_trim_draft',
                     'mail_open_compose_draft', 'calendar_open_event_draft', 'calendar_save_event',
                     'contacts_open_draft', 'contacts_save_person', 'watch_play_channel',
                     'settings_open_page', 'screen_capture_image'):
            with self.subTest(name=name):
                outcomes = outcomes_for_mcp_tool(name, {}, dict(ok=True, page='sound', package='htop', path='/private/報告.png'))
                message['outcomes'] = [dict(o, id=f'out-{i}') for i, o in enumerate(outcomes, 1)]
                row = tools.summarize(message, tid='t')
                self.assertEqual([o['label'] for o in row['outcomes']], [o['label'] for o in outcomes])
                self.assertNotIn('private', json.dumps(row))
                self.assertTrue(all(width(line) <= 18 for _, line in tools.rows(row, cells=18)))
        for bad in [dict(action='run', label='Show Mail Draft'), dict(action='focus_app', app='Mail', label='Show Files'),
                    dict(action='open_editor', path='/private/doc', label='Open /private/doc in Editor'),
                    dict(action='open_editor', path='/private/doc\u202e', label='Open doc\u202e in Editor')]:
            message['outcomes'] = [dict(bad, id='out-1')]
            self.assertNotIn('outcomes', tools.summarize(message, tid='t'))


class ToolActionTests(unittest.TestCase):
    def setUp(self):
        self.home = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.dict(os.environ, HOME=str(self.home), LUMEN_ASSISTANT_TEST='1',
                                     XDG_RUNTIME_DIR=str(self.home)))
        self.desktop = Mock()
        self.desktop.mcp.config.enabled = False
        self.broker = b = AssistantBroker(self.desktop, runtime_dir=self.home, out_dir=self.home,
                                          home_dir=self.home, pref_path=self.home/'settings',
                                          threads_path=self.home/'threads', personal=True)
        self.addCleanup(b.shutdown)
        self.thread = b.threads[0]
        self.tid = self.thread['id']
        self.path = self.home/'report.txt'
        self.path.touch()
        self.message = dict(id='m1', role='assistant', text='', tools=[])
        self.thread.update(messages=[self.message])
        for item in outcomes_for_mcp_tool('files_write_text', {}, dict(ok=True, path=str(self.path))):
            b._record_turn_outcome(self.tid, 'm1', item)
        self.view = b.console_chat(self.tid)
        self.revision = self.view['revision']
        self.offer = tools.actions(self.view)[1]

    def test_open_existing_then_missing_file(self):
        self.assertEqual(set(self.offer), {'token', 'label'})
        self.assertEqual(self.offer['label'], 'Open report.txt in Editor')
        self.assertNotIn(str(self.path), json.dumps(self.view['messages']))
        request = ['outcome', self.tid, self.revision, self.offer['token']]
        self.assertEqual(self.broker.console_request(request), dict(ok=True))
        self.desktop.open.assert_called_once_with('Editor', args=[str(self.path)])
        self.path.unlink()
        with self.assertRaisesRegex(ValueError, 'File no longer available'):
            self.broker.console_request(request)
        self.assertEqual(self.desktop.open.call_count, 1)

    def test_same_basename_in_different_replies(self):
        other = self.home/'new'/self.path.name
        other.parent.mkdir()
        other.touch()
        self.thread['messages'].append(dict(id='m2', role='assistant', text='', tools=[]))
        self.broker._record_turn_outcome(self.tid, 'm2', dict(
            action='open_editor', label=self.offer['label'], path=str(other)))
        view = self.broker.console_chat(self.tid)
        choices = tools.actions(view)
        self.assertIn('Latest reply', choices[0]['label'])
        self.assertIn('1 reply ago', choices[2]['label'])
        for index, path in ((0, other), (2, self.path)):
            tools.activate(self.broker, self.tid, view['revision'], choices[index]['token'])
            self.desktop.open.assert_called_with('Editor', args=[str(path)])

    def test_retargeted_file_cannot_open_credentials(self):
        self.path.unlink()
        self.path.symlink_to(self.home/'.ssh'/'id_rsa')
        with patch.object(self.broker, 'activate_outcome') as dispatch, self.assertRaisesRegex(ValueError, 'Safe Mode'):
            tools.activate(self.broker, self.tid, self.revision, self.offer['token'])
        dispatch.assert_not_called()

    def test_lock_revision_and_safe_mode(self):
        token = self.offer['token']
        with self.assertRaises(ValueError):
            tools.activate(self.broker, self.tid, 'stale', token)
        with patch.dict(self.thread, mode='full_access'):
            current = self.broker.console_chat(self.tid)
            self.assertEqual(tools.actions(current), [])
            self.assertNotIn('outcomes', current['messages'][0])
            with self.assertRaises(ValueError):
                tools.activate(self.broker, self.tid, current['revision'], token)
        self.broker.lock_path.touch()
        with self.assertRaises(RuntimeError):
            tools.activate(self.broker, self.tid, self.revision, token)
        self.desktop.open.assert_not_called()

    def test_exact_outcome_thread_and_message(self):
        token = self.offer['token']
        self.assertEqual(token, tools.actions(self.broker.console_chat(self.tid, details=True))[1]['token'])
        with patch.object(self.broker, 'activate_outcome') as dispatch:
            for field, value in [('id', 'out-3'), ('path', '/elsewhere/report.txt'), ('action', 'open_preview')]:
                with patch.dict(self.message['outcomes'][1], {field: value}), self.assertRaises(ValueError):
                    tools.activate(self.broker, self.tid, self.revision, token)
            with patch.dict(self.message, outcomes=[]), self.assertRaises(ValueError):
                tools.activate(self.broker, self.tid, self.revision, token)
            with patch.dict(self.message, id='other'), self.assertRaises(ValueError):
                tools.activate(self.broker, self.tid, self.broker.console_chat(self.tid)['revision'], token)
            other = self.broker.console_chat('new')['id']
            self.broker.threads[0]['messages'] = [self.message]
            with self.assertRaises(ValueError):
                tools.activate(self.broker, other, self.broker.console_chat(other)['revision'], token)
            dispatch.assert_not_called()
