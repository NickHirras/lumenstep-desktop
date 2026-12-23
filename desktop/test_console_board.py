# SPDX-License-Identifier: GPL-2.0-or-later
"""Use an isolated broker with a held submit queue. No accounts or network."""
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

from assistant_broker import AssistantBroker
from console_art import Palette
import console_board as board
from console_rich import clip


class BoardTests(unittest.TestCase):
    def setUp(self):
        home = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.dict(os.environ, HOME=str(home), XDG_RUNTIME_DIR=str(home), XDG_STATE_HOME=str(home),
                                     LUMEN_ASSISTANT_TEST='1', NO_COLOR='1'))
        self.path = home/'lumenstep'/'boards'/'Trails.json'
        desk = Mock()
        desk.mcp.config.enabled = False
        desk.notifications.private.return_value = False
        self.broker = b = AssistantBroker(desk, runtime_dir=home, out_dir=home, home_dir=home,
                                         pref_path=home/'settings', threads_path=home/'threads', personal=True)
        self.addCleanup(b.shutdown)
        self.submit = self.enterContext(patch.object(b._pool, 'submit'))
        self.enterContext(patch('console_cli.rpc', side_effect=lambda argv: b.console_request(argv[1:])))
        self.view = Mock(palette=Palette(), project_root=home/'Alpine')
        self.open()

    def open(self):
        self.b = board.Board(self.view, ['Trails'])

    def press(self, *keys):
        for k in keys:
            result = self.b.key(self.view, k)
        return result

    def render(self, w=120, h=32):
        rows = []

        def put(y, x, value, style):
            self.assertTrue(0 <= x < w-1 and 0 <= y < h, (x, y, value))
            rows.append(clip(value, w-x-1))

        self.b.draw(self.view, put, h, w)
        y, x = self.view.screen.move.call_args.args
        self.assertTrue(0 <= x < w-1 and 0 <= y < h)
        return '\n'.join(rows)

    def team(self):
        self.press('t', ' ', curses.KEY_DOWN, ' ', '\n')
        self.assertIn('Save team', self.render())
        self.press('y')
        self.assertIn('Designer', self.render())

    def start(self):
        self.press('a', *'Choose a trail', '\n')
        self.assertIn('Save task', self.render())
        self.b.paste('y\n')
        self.assertFalse(self.path.exists())
        self.press('y')
        self.team()
        self.press('p', *'Avoid cliffs.', '\n', 'y', '\n')
        self.assertIn('Review team', self.render())
        self.assertIn('Project Alpine.', self.render())
        self.assertNotIn(str(self.path.parent.parent.parent), self.render())
        self.b.paste('y\r')
        self.submit.assert_not_called()
        self.press('y')
        self.assertEqual(self.submit.call_count, 2)
        self.assertIn('Team replies', self.render())
        self.threads = [self.broker._find_thread_locked(tid) for tid, _ in self.b.task['refs']]
        self.press('\x1b')

    def finish(self):
        for i, t in enumerate(self.threads):
            t['running'] = False
            t['messages'][1].update(text=f'Choice {i}\n```python\nprint({i})\n```', thinking='private',
                                     tools=[{'name': 'private'}], usage={'input_tokens': 8, 'cost_usd': 0.05})

    def test_resume_and_review_handoff(self):
        self.start()
        self.open()
        self.assertIsNotNone(self.b.next_tick)
        self.assertIn('Running', self.render())
        self.press('h', *'List supplies', '\n', 'y', '\n')
        self.assertIn('Wait for a completed reply', self.render())
        self.finish()
        self.press('\n')
        review = self.render(h=100)
        self.assertIn('Share all answers', review)
        self.assertEqual(review.count('> Choice 0'), 2)
        self.assertEqual(review.count('> Choice 1'), 2)
        self.assertNotIn('private', review)
        self.press('\x1b')
        self.assertEqual(self.submit.call_count, 2)
        self.press('\n', 'y')
        self.assertEqual(self.submit.call_count, 4)
        self.assertIn('List supplies', self.render())
        self.open()
        self.assertEqual(board.handle(['show', 'Trails'])['linked'], 2)
        self.assertNotIn('Choice 0', self.path.read_text())
        self.assertNotIn('List supplies', str(board.handle(['Trails'])))
        self.press('\n')
        self.assertEqual(self.press('\n'), ('open_chat', self.threads[0]['id']))
        self.assertEqual(self.submit.call_count, 4)

    def test_changed_reply_revokes_handoff_and_blocks_replay(self):
        self.start()
        self.finish()
        self.press('h', 'x', '\n', 'y', '\n')
        self.threads[0]['messages'][1]['text'] = 'replacement'
        self.press('y', 'y')
        self.assertIn('Check /agents', self.render())
        self.open()
        self.press(curses.KEY_DOWN, '\n', 'y')
        self.assertEqual(self.submit.call_count, 2)

    def test_read_only_artifacts_and_sharing(self):
        self.start()
        self.finish()
        self.press('v')
        lines = self.render()
        for key in ('print(0)', 'print(1)', 'USD 0.050000', '8 input tokens'):
            self.assertIn(key, lines)
        self.assertNotIn('private', lines)
        self.assertNotIn('USD', board._metrics(dict(text='None')))
        self.press('\x1b')
        self.broker.desktop.notifications.private.return_value = True
        self.press('v')
        self.assertNotIn('print(0)', self.render())
        self.assertIn('sharing', self.render())

    def test_copy_reusable_team_only_and_remove_with_review(self):
        self.team()
        self.press('a', 'x', '\n', 'y', 'i', 'y', '\n', 'y', 'c', *'New', '\n', 'y')
        self.assertEqual(board.handle(['New'])['models'], 2)
        self.assertFalse(self.b.data['instructions'] or self.b.data['tasks'])
        self.press('d', '\x1b')
        self.assertIn('New', board.names())
        self.press('d', 'y')
        self.assertEqual(board.names(), ['Trails'])
        self.submit.assert_not_called()

    def test_conflicting_dispatch_and_damaged_storage(self):
        self.team()
        self.press('a', 'x', '\n', 'y', '\n')
        race = board.Board(self.view, ['Trails'])
        for k in ('i', 'x', '\n', 'y'):
            race.key(self.view, k)
        self.press('y')
        self.assertIn('Board changed', self.render())
        self.submit.assert_not_called()
        self.assertEqual(self.path.stat().st_mode & 0o777, 0o600)
        self.path.chmod(0o644)
        self.assertRaises(ValueError, board.handle, ['Trails'])
        self.path.chmod(0o600)
        self.path.write_text('{"team":[]}')
        self.assertRaises(ValueError, self.open)
        self.assertRaises(ValueError, board.handle, ['../foo'])

    def test_resize_preserves_selection_and_detail_is_not_a_list_target(self):
        self.press('a', *'walk', '\n', 'y', 'h', *'pack', '\n', 'y')
        self.render()
        before = self.b.edge
        self.press('\x06')
        self.render()
        self.assertEqual(self.b.edge, before+4)
        with patch('curses.getmouse', return_value=(0, 95, 5, 0, curses.BUTTON1_CLICKED)):
            self.press(curses.KEY_MOUSE)
        self.assertEqual(self.b.index, 1)
        self.render(24, 12)
        self.assertEqual(self.b.index, 1)
        self.press('\x02')
        self.render()
        self.assertEqual(self.b.edge, before)

    def test_small_screen_selection_and_cycle_rejection(self):
        self.render(24, 12)
        self.press('a', *'walk', '\n')
        self.render(24, 12)
        self.press('y', 'h', 'x', '\n', 'y')
        self.render(24, 12)
        with patch('curses.getmouse', return_value=(0, 4, 4, 0, curses.BUTTON1_CLICKED)):
            self.press(curses.KEY_MOUSE)
        self.assertEqual(self.b.index, 0)
        self.b.task['after'] = 1
        self.assertRaises(ValueError, board._validate, self.b.data)

    def test_provider_usage_through_worker_and_saved_reply(self):
        import assistant_drivers as drivers

        self.start()
        fake = Path.home()/'agent'
        fake.write_text('''#!/usr/bin/python3
import json, sys
def send(**kwargs):
    print(json.dumps(kwargs), flush=True)
if 'app-server' in sys.argv:
    for line in sys.stdin:
        obj = json.loads(line)
        if 'id' not in obj:
            continue
        send(id=obj['id'], result=dict(id='new'))
        if obj['method'] == 'turn/start':
            send(method='item/agentMessage/delta', params=dict(delta='Codex result'))
            for thread, count in [('new', 11), ('new', 24), ('other', 111)]:
                send(method='thread/tokenUsage/updated', params=dict(threadId=thread, turnId='one',
                     tokenUsage=dict(total=dict(inputTokens=count, outputTokens=6), last=dict(inputTokens=4))))
            send(method='turn/completed', params=dict(turn=dict(id='one', status='completed')))
            break
else:
    sys.stdin.readline()
    send(type='result', result='Claude result', usage=dict(input_tokens=32, output_tokens=13, private='secret'),
         total_cost_usd=0.031)
''')
        fake.chmod(0o700)

        def run(spec, req, cb, handle, path):
            if spec['id'] == 'codex':
                return drivers.run_codex_turn(str(fake), req, cb, handle)
            return drivers.run_claude_turn(str(fake), req, cb, handle, path)

        with patch('assistant_broker.execute_provider_turn', side_effect=run):
            for call in self.submit.call_args_list:
                worker, *args = call.args
                worker(*args)
        self.broker._load_threads()
        self.open()
        self.press('v')
        report = self.render()
        for text in ('32 input tokens', '13 output tokens', 'USD 0.031000', '24 input tokens', '6 output tokens'):
            self.assertIn(text, report)
        self.assertNotIn('111 input', report)
        self.assertNotIn('secret', self.broker.threads_path.read_text())
        cb = drivers.TurnCallbacks(on_usage=Mock())
        drivers._report_usage(cb, dict(input_tokens=True, output_tokens=-1), float('nan'))
        cb.on_usage.assert_not_called()
        req = drivers.TurnRequest(prompt='Hello', cwd=str(Path.home()), remote_session_id='new')
        run(dict(id='codex'), req, cb, drivers.BaseTurnHandle(), Path.home())
        cb.on_usage.assert_not_called()

    def test_confirm_before_create_and_no_switch_on_missing_folder(self):
        self.b = board.Board(self.view, [])
        self.press('n', *'Trails', '\n')
        self.b.paste('y')
        self.assertFalse(self.path.exists())
        self.press('y', 'a', *'First task', '\n', 'y')
        self.assertIn('First task', self.render())
        self.press('e', '\x15', *'Revised task', '\n', '\x1b')
        self.assertIn('Revised task', self.render())
        self.press('\x1b', '\x1b')
        self.path.unlink()
        self.press('\n')
        self.assertIn('No such board', self.render())
        self.assertIsNone(self.b.name)
        self.submit.assert_not_called()

    def test_first_reply_identity_survives_an_independent_follow_up(self):
        self.start()
        self.finish()
        for t in self.threads:
            t['messages'].extend([dict(id='next', role='user', text='extra prompt'),
                                  dict(id='later', role='assistant', text='different answer', error='failed')])
        self.open()
        self.assertIn('Completed', self.render())
        self.press('h', 'x', '\n', 'y', '\n')
        prompt = self.render(h=100)
        self.assertIn('Choice 0', prompt)
        self.assertNotIn('different answer', prompt)
        self.press('\x1b')
        self.threads[0]['messages'][0]['text'] = 'changed'
        self.press('\n')
        self.assertNotIn('Review team', self.render())
        self.assertEqual(self.submit.call_count, 2)

    def test_unknown_result_after_socket_disconnect_never_repeats(self):
        self.team()
        self.press('a', 'x', '\n', 'y', '\n')
        real = self.b.rpc
        def interrupted(argv):
            result = real(argv)
            if argv[2] == 'tasks-send':
                raise RuntimeError('Connection lost.')
            return result
        self.b.rpc = interrupted
        self.press('y')
        self.assertEqual(board.handle(['Trails'])['unknown'], 1)
        self.open()
        self.press('\n', 'y')
        self.assertEqual(self.submit.call_count, 2)
