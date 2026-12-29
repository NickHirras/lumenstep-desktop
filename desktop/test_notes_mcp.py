# SPDX-License-Identifier: GPL-2.0-or-later
"""Native Notes protocol, Assistant, local model and terminal boundaries."""
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate()

import assistant_broker
from assistant_mentions import MentionCatalog
import console_cli as cli
import console_tui as tui
import local_agent
import lumen_mcp
import notes_mcp


class Notes(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.dict(os.environ, HOME=str(self.root), XDG_RUNTIME_DIR=str(self.root),
                                     LUMEN_RUN=str(self.root), XDG_CONFIG_HOME=str(self.root),
                                     XDG_STATE_HOME=str(self.root), NO_COLOR='1', LUMEN_REDUCED_MOTION='1'))
        os.environ.pop('LUMEN_MCP_SESSION_TOKEN', None)
        self.enterContext(patch.dict(cli.HELP))
        self.client = self.root / 'lumen-notes'
        self.client.touch(mode=0o700)
        self.enterContext(patch.object(notes_mcp, 'CLI', str(self.client)))
        self.rows = [dict(id='page-1', title='Harbor review', collections=['Expeditions'], revision='v1'),
                     dict(id='page-2', title='Ferry', collections=[], revision='v2')]
        self.calls = []
        self.status = dict(lines=['Desktop'], sharing=False, personal=True, dnd=False)
        self.enterContext(patch.object(cli, 'rpc', return_value=self.status))
        self.run = self.enterContext(patch.object(subprocess, 'run', side_effect=self.request))
        self.enterContext(patch.object(lumen_mcp.MCPController, '_start_socket'))
        self.controller = lumen_mcp.MCPController(runtime_dir=self.root, pref_path=self.root/'mcp.json', home_dir=self.root)
        self.addCleanup(self.controller.shutdown)
        self.controller.config.enabled = True
        self.outcomes = []
        self.token = self.controller.register_session(thread_id='t', mode_getter=lambda: 'safe',
                                                      outcome_recorder=self.outcomes.append)
        self.assertIn('notes', cli.candidates([]))

    def request(self, argv, **kwargs):
        self.assertEqual(argv, [str(self.client), '--json'])
        args = json.loads(kwargs['input'])
        self.calls.append(args)
        rows = self.rows[:1] if args['agent'] else self.rows
        data = dict(ok=True)
        action = args['action']
        if action in ('list', 'search'):
            data['notes'] = [r for r in rows if args.get('query', '') in r['title']]
        elif action not in ('draft', 'compose') and (action != 'diagram' or 'id' in args):
            row = next((r for r in rows if r['id'] == args['id']), None)
            if not row or args.get('revision', row['revision']) != row['revision']:
                data = dict(ok=False, error='Note changed or unavailable.')
            elif action == 'read':
                data['note'] = dict(row, objects=[dict(type='check', text='Check tides', checked=True),
                                                  dict(type='ink', points=[[0, 0, 1]], text='secret'),
                                                  dict(type='image', png='secret', source='secret'),
                                                  dict(type='rect', id='a', text='Check'),
                                                  dict(type='diamond', id='b', text='Ready?'),
                                                  {'type': 'arrow', 'from': 'a', 'to': 'b', 'route': 'elbow', 'text': 'Yes'},
                                                  {'type': 'line', 'from': 'secret'}])
        return subprocess.CompletedProcess(argv, int(not data['ok']), stdout=json.dumps(data).encode())

    def call(self, tool, **args):
        return self.controller.execute_tool(tool, args, session_token=self.token)

    def test_only_shared_notes_and_chip_rechecks_access(self):
        self.assertEqual(self.call('notes_list')['notes'], self.rows[:1])
        self.assertEqual(self.call('notes_search', query='Harbor')['notes'], self.rows[:1])
        read = self.call('notes_read', id='page-1')
        self.assertNotIn('secret', str(read))
        self.assertNotIn('points', str(read))
        self.assertIn('Check tides', str(read))
        self.assertEqual(read['note']['objects'][-2], {'type': 'arrow', 'from': 'a', 'to': 'b',
                                                       'route': 'elbow', 'text': 'Yes'})
        self.assertIn('Check [Yes] → Ready?', list(notes_mcp.lines(read['note'])))
        with self.assertRaisesRegex(ValueError, 'unavailable'):
            self.call('notes_open', id='page-2')
        chip = self.outcomes[0]
        self.assertEqual(chip['note_id'], 'page-1')
        broker = Mock(lock_path=self.controller.lock_path, desktop=None)
        self.assertTrue(assistant_broker.AssistantBroker.activate_outcome(broker, 't', chip)['ok'])
        self.rows = []
        self.assertFalse(assistant_broker.AssistantBroker.activate_outcome(broker, 't', chip)['ok'])
        self.assertTrue(all(r['agent'] for r in self.calls))

    def test_no_agent_override_or_stale_edits(self):
        with self.assertRaises(ValueError):
            self.call('notes_list', agent=False)
        shape = dict(type='rect', x=1, y=2, w=100, h=25)
        for bad in ([], [shape]*65, [dict(shape, checked=1)], [dict(shape, checked=False)],
                    [dict(shape, text='two\nlines')], [dict(shape, x=float('nan'))],
                    [dict(shape, png='private')], [dict(shape, type='script')]):
            with self.assertRaises(ValueError):
                self.call('notes_propose_edits', id='page-1', revision='v1', objects=bad)
        self.assertFalse(self.calls)
        self.controller.config.tier_write = 'off'
        with self.assertRaisesRegex(ValueError, 'changed'):
            self.call('notes_propose_edits', id='page-1', revision='v0', objects=[shape])
        result = self.call('notes_propose_edits', id='page-1', revision='v1', objects=[shape])
        self.assertIn('Review', result['status'])
        self.assertEqual(self.calls[-1], dict(action='propose', agent=True, id='page-1', revision='v1', objects=[shape]))
        self.assertEqual(self.outcomes[-1]['app'], 'Notes')
        self.controller.config.tier_draft = False
        with self.assertRaises(PermissionError):
            self.call('notes_create_draft', title='Draft', text='test')
        self.controller.config.tier_read = False
        with self.assertRaises(PermissionError):
            self.call('notes_list')
        self.assertEqual(len(self.calls), 2)

    def test_new_canvas_and_diagram_require_review(self):
        self.controller.config.tier_write = 'off'
        shape = dict(type='diamond', key='check', text='Ready?', x=20, y=10, w=150, h=90, width=3, color='#abcDEF')
        arrow = {'type': 'arrow', 'from': 'check', 'to': 'start', 'route': 'elbow', 'text': 'Yes', 'x': 60, 'y': 55, 'w': -45, 'h': 90}
        objects = [arrow, shape, dict(shape, type='ellipse', key='start', text='Start', y=145)]
        diagram = dict(title='Tides', nodes=[dict(key='a', kind='start', label='Start'),
                                             dict(key='b', kind='decision', label='High tide?')],
                       edges=[{'from': 'a', 'to': 'b'}, {'from': 'b', 'to': 'a', 'label': 'No'}])
        for name, action, args in (
                ('notes_create_draft', 'draft', dict(title='Tides', text='High tide.')),
                ('notes_create_canvas', 'compose', dict(title='Tides', objects=objects)),
                ('notes_propose_edits', 'propose', dict(id='page-1', revision='v1', objects=objects)),
                ('notes_create_diagram', 'diagram', diagram),
                ('notes_create_diagram', 'diagram', dict(diagram, id='page-1', revision='v1'))):
            with self.subTest(name=name):
                self.assertIn('Review', self.call(name, **args)['status'])
                self.assertEqual(self.calls[-1], dict(args, action=action, agent=True))
                self.assertEqual(self.outcomes[-1]['app'], 'Notes')
                self.controller.config.tier_draft = False
                with self.assertRaises(PermissionError):
                    self.call(name, **args)
                self.controller.config.tier_draft = True
        self.assertEqual(len(self.calls), 5)
        for key, revision in [('page-1', 'v0'), ('page-2', 'v2')]:
            with self.assertRaisesRegex(ValueError, 'unavailable'):
                self.call('notes_create_diagram', **diagram, id=key, revision=revision)

    def test_invalid_graph_and_canvas_never_reach_notes(self):
        node = dict(key='a', kind='start', label='Start')
        edge = {'from': 'a', 'to': 'b'}
        diagram = dict(title='Tides', nodes=[node, dict(node, key='b')], edges=[edge])
        for change in (dict(id='page-1'), dict(revision='v1'), dict(agent=False), dict(inbox=True),
                       dict(nodes=[node, node]), dict(nodes=[node]), dict(nodes=[]), dict(nodes=[node]*25),
                       dict(edges=[edge, edge]), dict(edges=[dict(edge, to='a')]), dict(edges=[dict(edge, label=' ')]),
                       dict(edges=[dict(edge, label='z'*33)]), dict(edges=[dict(edge, url='file:///')]),
                       dict(nodes=[dict(node, label='💡'*41)], edges=[]), dict(nodes=[dict(node, kind='file')], edges=[])):
            with self.subTest(change=change), self.assertRaises(ValueError):
                self.call('notes_create_diagram', **dict(diagram, **change))
        shape = dict(type='rect', x=1, y=2, w=100, h=25, key='shape')
        for item in (shape, dict(shape, key='bad key'), dict(shape, key='x', color='#BBA'),
                     dict(shape, key='x', width=17), dict(shape, key='x', route='elbow'),
                     dict(shape, key='x', type='text', width=1), dict(shape, key='x', type='line', text='x' * 33),
                     dict(shape, key='x', type='arrow', to='missing'),
                     dict(shape, key='x', type='arrow', to='shape', **{'from': 'shape'})):
            with self.subTest(item=item), self.assertRaises(ValueError):
                self.call('notes_create_canvas', title='Canvas', objects=[shape, item])
        with self.assertRaises(ValueError):
            self.call('notes_create_draft', title='Plan', text='test', inbox=True)
        self.assertFalse(self.calls)

    def test_lock_during_read_discards_reply_and_chip(self):
        def lock(*args, **kwargs):
            result = self.request(*args, **kwargs)
            self.controller.lock_path.touch()
            return result
        self.run.side_effect = lock
        with self.assertRaises(PermissionError):
            self.call('notes_read', id='page-1')
        self.assertFalse(self.outcomes)

    def test_off_lock_and_missing_app(self):
        self.controller.config.enabled = False
        with self.assertRaises(PermissionError):
            self.call('notes_list')
        self.controller.config.enabled = True
        self.controller.lock_path.touch()
        with self.assertRaises(PermissionError):
            self.call('notes_list')
        self.controller.lock_path.unlink()
        self.client.unlink()
        self.assertNotIn('notes', cli.candidates([]))
        self.assertFalse(any(t['name'].startswith('notes_') for t in lumen_mcp.public_mcp_tools()))
        self.assertFalse(self.calls)

    def test_local_model_and_mentions(self):
        tools = local_agent.select_tools_for_turn(lumen_mcp.public_mcp_tools(), prompt='Draw a diagram in Notes')
        self.assertLessEqual(local_agent.estimate_tokens(tools), 650)
        found = {t['function']['name']: t['function'] for t in tools}
        self.assertIn('notes_read', found)
        self.assertIn('rect', found['notes_propose_edits']['parameters']['properties']['objects']['description'])
        catalog = MentionCatalog(home_dir=self.root, runtime_dir=self.root, personal=True)
        item = catalog.search('harbor')[0]
        self.assertEqual(item['kind'], 'note')
        self.assertEqual([r['action'] for r in self.calls], ['list'])
        staged = catalog.snapshot(item['id'])
        self.assertIn('[x] Check tides', staged['text'])
        self.assertNotIn('secret', staged['text'])
        self.assertEqual(staged['file_kind'], 'note')
        self.rows = []
        with self.assertRaises(ValueError):
            catalog.snapshot(item['id'])
        self.assertTrue(all(r['agent'] for r in self.calls))

    def test_terminal_and_piped_drafts(self):
        self.assertEqual(cli.execute(['notes', 'list'])['notes'], self.rows)
        self.assertEqual(cli.execute(['notes', 'collection', 'Expeditions'])['notes'], self.rows[:1])
        self.assertIn('draft', cli.candidates(['notes']))
        self.assertEqual(cli.execute(['notes', 'collections'])['collections'], ['Expeditions'])
        with patch.object(sys, 'stdin', io.StringIO('Private content')):
            self.assertIn('Review', cli.execute(['notes', 'draft', 'Plan', '--stdin'])['status'])
        self.assertEqual(self.calls[-1], dict(action='draft', agent=False, inbox=True, title='Plan', text='Private content'))
        with patch.dict(os.environ, LUMEN_MCP_SESSION_TOKEN='abc'), self.assertRaises(PermissionError):
            cli.execute(['notes'])
        self.status['sharing'] = True
        with self.assertRaises(PermissionError):
            cli.execute(['notes'])
        self.assertEqual(len(self.calls), 4)

    def test_piped_canvas_objects_need_explicit_input(self):
        data = [dict(type='check', x=10, y=20, w=200, h=32, text='Dawn', checked=False)]
        args = ['notes', 'propose', 'page-1', 'v1', '--stdin']
        with patch.object(sys, 'stdin', io.StringIO(json.dumps(data))):
            with self.assertRaises(ValueError):
                cli.execute(args, interactive=True)
            self.assertFalse(self.calls)
            self.assertIn('Review', cli.execute(args)['status'])
        self.assertEqual(self.calls[-1], dict(action='propose', id='page-1', revision='v1', agent=False, objects=data))
        with patch.object(sys, 'stdin', io.StringIO(json.dumps(data))):
            cli.execute(['notes', 'canvas', 'Plan', '--stdin'])
        self.assertEqual(self.calls[-1], dict(action='compose', title='Plan', agent=False, objects=data))

    def test_diagram_from_terminal_and_tui(self):
        self.assertIn('diagram', cli.candidates(['notes'], interactive=True))
        self.assertIn('canvas', cli.candidates(['notes']))
        self.assertNotIn('canvas', cli.candidates(['notes'], interactive=True))
        args = ['notes', 'diagram', 'Field work']
        cli.execute([*args, 'Check tides', 'Launch', 'Return'], interactive=True)
        payload = self.calls[-1]
        self.assertEqual([n['kind'] for n in payload['nodes']], ['start', 'process', 'end'])
        self.assertEqual(payload['edges'], [{'from': '1', 'to': '2'}, {'from': '2', 'to': '3'}])
        graph = dict(nodes=payload['nodes'], edges=payload['edges'])
        with patch.object(sys, 'stdin', io.StringIO(json.dumps(graph))):
            with self.assertRaises(ValueError):
                cli.execute([*args, '--stdin'], interactive=True)
            cli.execute([*args, 'page-2', 'v2', '--stdin'])
        self.assertEqual(self.calls[-1], dict(graph, action='diagram', agent=False, title='Field work',
                                              id='page-2', revision='v2'))
        with patch.object(sys, 'stdin', io.StringIO(json.dumps(dict(graph, id='page-1', revision='v1')))):
            with self.assertRaises(ValueError):
                cli.execute([*args, '--stdin'])
        with patch.dict(os.environ, LUMEN_MCP_SESSION_TOKEN='abc'), self.assertRaises(PermissionError):
            cli.execute([*args, 'Launch', 'Return'])
        self.assertEqual(len(self.calls), 2)

    def test_private_tui_search_read_open_and_forget(self):
        self.enterContext(patch('console_tui.execute', return_value=self.status))
        screen = Mock()
        view = tui.Console(screen)
        self.addCleanup(view.stop)
        view.set_line('/notes search Harbor')
        view.submit()
        panel = view.panel

        def draw():
            panel.job.exception(timeout=3)
            panel.refresh()
            screen.getmaxyx.return_value = 12, 36
            screen.reset_mock()
            view.draw()
            screen.refresh.assert_called()
            return ' '.join(c.args[2] for c in screen.addstr.call_args_list)

        self.assertIn('Harbor', draw())
        view.key('\n')
        self.assertIn('Check tides', draw())
        view.key('\n')
        self.assertIn('Opened', draw())
        self.assertEqual(self.calls[-1]['action'], 'open')
        self.status['sharing'] = True
        view.private_check = 0
        view.advance()
        self.assertIsNone(view.panel)
        self.assertIsNone(panel.detail)
        self.assertNotIn('Harbor', str(view.history))
