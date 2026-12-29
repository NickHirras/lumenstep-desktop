# SPDX-License-Identifier: GPL-2.0-or-later
"""Native Notes protocol, Assistant, local model and terminal boundaries."""
import base64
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


PNG = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII='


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
        elif action not in ('draft', 'compose', 'wireframe', 'table') and (action != 'diagram' or 'id' in args):
            key = 'page-1' if action == 'selection' else args['id']
            row = next((r for r in rows if r['id'] == key), None)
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
            elif action in ('selection', 'inspect', 'render', 'compare'):
                nodes = [dict(id='a', type='rect', text='Start', source='secret', anchor='secret', locked=True),
                         dict(id='b', type='ellipse', attribution='Assistant', anchor='a')]
                edges = [{'type': 'arrow', 'from': 'a', 'to': 'b', 'text': 'Go', 'raw': 'secret'}]
                data.update(id=key, revision=row['revision'], uri='secret')
                if action == 'selection':
                    data.update(objects=[*nodes, *edges, dict(type='ink', points='secret', text='secret'),
                                         dict(type='image', png='secret')])
                elif action == 'inspect':
                    data.update(nodes=nodes, edges=edges)
                elif action == 'render':
                    data.update(png=PNG)
                else:
                    data.update(matches=args['source_revision'] == 'a'*40)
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

    def test_inspection_is_scoped_and_only_render_returns_an_image(self):
        self.controller.config.tier_draft = False
        target = dict(id='page-1', revision='v1')
        selection = self.call('notes_get_selection')
        self.assertEqual(self.calls[-1], dict(action='selection', agent=True))
        self.assertNotIn('secret', str(selection))
        self.assertNotIn('png', str(selection))
        self.assertEqual(selection['objects'][0]['text'], 'Start')
        self.assertTrue(selection['objects'][0]['locked'])
        self.assertEqual(selection['objects'][1]['anchor'], 'a')
        self.assertEqual(selection['objects'][1]['attribution'], 'Assistant')
        graph = self.call('notes_inspect_diagram', id='page-1')
        self.assertNotIn('secret', str(graph))
        self.assertEqual(graph['edges'][0]['from'], graph['nodes'][0]['id'])
        for commit, matches in [('a'*40, True), ('b'*64, False)]:
            self.assertEqual(self.call('notes_compare_source', id='page-1', source_revision=commit),
                             dict(ok=True, matches=matches, **target))
        image = self.call('notes_render_region', **target)
        self.assertEqual(image, dict(ok=True, png=PNG, **target))
        self.assertEqual(self.outcomes[-1]['note_id'], 'page-1')
        with patch.object(lumen_mcp, '_broker_exchange', return_value=dict(ok=True, result=image)):
            reply = lumen_mcp.handle_mcp_jsonrpc_message(dict(id=1, method='tools/call',
                         params=dict(name='notes_render_region', arguments=target)))
        text, picture = reply['result']['content']
        self.assertEqual(json.loads(text['text']), dict(ok=True, **target))
        self.assertEqual(picture, dict(type='image', mimeType='image/png', data=PNG))
        self.rows.clear()
        with self.assertRaisesRegex(ValueError, 'unavailable'):
            self.call('notes_get_selection')

    def test_render_fails_closed_on_malformed_or_mismatched_reply(self):
        png = base64.b64decode(PNG)
        too_wide = base64.b64encode(png[:16] + (1537).to_bytes(4, 'big') + png[20:]).decode()
        target = dict(id='page-1', revision='v1')
        self.run.side_effect = None
        for invalid in [dict(png=''), dict(png='!'), dict(png=too_wide), dict(id='page-2'), dict(revision='v2')]:
            reply = dict(ok=True, png=PNG, **target) | invalid
            self.run.return_value = subprocess.CompletedProcess([], 0, stdout=json.dumps(reply).encode())
            with self.assertRaises(ValueError):
                self.call('notes_render_region', **target)
        self.assertFalse(self.outcomes)

    def test_new_commands_through_console_and_mcp(self):
        target = dict(id='page-1', revision='v1')
        patch_args = dict(updates=[dict(id='a', text='Ready')],
                          objects=[{'type': 'arrow', 'x': 10, 'y': 20, 'w': 100, 'h': 0, 'from': 'a', 'to': 'b'}])
        annotation = dict(target='a', text='Is this step mandatory?')
        self.assertEqual(cli.execute(['notes', 'selection'])['id'], 'page-1')
        self.assertEqual(cli.execute(['notes', 'inspect', 'page-1'])['edges'][0]['to'], 'b')
        self.assertTrue(cli.execute(['notes', 'compare', 'page-1', 'a'*40])['matches'])
        self.assertEqual(cli.execute(['notes', 'render', 'page-1', 'v1'])['png'], PNG)
        self.controller.config.tier_write = 'off'
        for tool, command, args, payload in (
                ('notes_propose_patch', 'patch', target, patch_args),
                ('notes_create_wireframe', 'wireframe', dict(title='Plan'), dict(controls=[dict(kind='button', label='Go')])),
                ('notes_create_table', 'table', dict(title='Plan'), dict(columns=['When', 'Where'], rows=[['Dawn', 'Pier']])),
                ('notes_annotate', 'annotate', target, dict(annotations=[annotation])),
                ('notes_create_review', 'review', target, dict(findings=[dict(annotation, action='Check tides')]))):
            with self.subTest(command=command):
                fields = args | payload
                self.assertIn('Review', self.call(tool, **fields)['status'])
                self.assertEqual(self.calls[-1], dict(agent=True, action=command, **fields))
                self.assertEqual(self.outcomes[-1]['label'], 'Review in Notes')
                self.controller.config.tier_draft = False
                with self.assertRaises(PermissionError):
                    self.call(tool, **fields)
                self.controller.config.tier_draft = True
                if args is target:
                    with self.assertRaisesRegex(ValueError, 'changed'):
                        self.call(tool, **dict(fields, revision='v0'))
                self.assertIn(command, cli.candidates(['notes']))
                argv = ['notes', command, *args.values(), '--stdin']
                body = payload if command in ('patch', 'table') else next(iter(payload.values()))
                with patch.object(sys, 'stdin', io.StringIO(json.dumps(body))):
                    with self.assertRaises(ValueError):
                        cli.execute(argv, interactive=True)
                    self.assertIn('Review', cli.execute(argv)['status'])
                self.assertEqual(self.calls[-1], dict(agent=False, action=command, **fields))

    def test_no_raw_data_or_arbitrary_targets_in_selection_and_patch(self):
        target = dict(id='page-1', revision='v1')
        update = dict(id='a', text='Start')
        for tool, args in (
                ('notes_get_selection', target), ('notes_render_region', dict(target, ids=['other'])),
                ('notes_compare_source', dict(id='page-1', source_revision='HEAD')),
                ('notes_inspect_diagram', dict(id='page-1', agent=False)),
                ('notes_propose_patch', target), ('notes_propose_patch', dict(target, updates=[dict(id='a')])),
                ('notes_propose_patch', dict(target, updates=[update, update])),
                ('notes_propose_patch', dict(target, updates=[dict(update, png='fake')])),
                ('notes_propose_patch', dict(target, updates=[update], accept=True)),
                ('notes_create_table', dict(title='Plan', columns=['A', 'B'], rows=[['1']])),
                ('notes_create_table', dict(title='Plan', columns=['A']*8, rows=[['1']*8]*8)),
                ('notes_create_wireframe', dict(title='Plan', controls=[dict(kind='script', label='Go')])),
                ('notes_annotate', dict(target, annotations=[dict(target='a', text=' ')])),
                ('notes_create_review', dict(target, findings=[dict(target='a', text='Check')])),
        ):
            with self.subTest(tool=tool), self.assertRaises(ValueError):
                self.call(tool, **args)
        with patch.object(sys, 'stdin', io.StringIO(json.dumps(dict(target, updates=[update])))), self.assertRaises(ValueError):
            cli.execute(['notes', 'patch', 'page-2', 'v2', '--stdin'])
        self.assertFalse(self.calls)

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
