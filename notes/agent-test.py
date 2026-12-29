# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise the installed Notes app through Lumen's private agent socket, in notes/integration-test."""
import base64
from io import BytesIO
import json
import os
from pathlib import Path
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'desktop'))
import testenv
testenv.isolate(integration=True)

if os.environ.get('LUMEN_NOTES_TEST') != '1' or not Path('/run/.containerenv').exists():
    raise SystemExit('Use only in the disposable Notes test container.')

import local_agent
import lumen_mcp
import notes_mcp
from PIL import Image


def check(service, shared_id, *, mode=''):
    service.config.enabled = True
    outcomes = []
    token = service.register_session(thread_id='notes', mode_getter=lambda: 'safe',
                                     outcome_recorder=outcomes.append)

    def call(name, *, allowed=True, **args):
        ok, result = local_agent._call_tool(service.socket_path, token, name, args, lambda: False)
        assert ok == allowed, (name, ok, result)
        return result

    tools = local_agent._list_tools(service.socket_path, token, lambda: False)
    if mode == 'selection':
        selected = call('notes_get_selection')
        assert selected['id'] == shared_id and selected['objects'][0]['text'] == 'Check stylus input', selected
        # Follow a vision client's call through the JSON-RPC handler and the real broker.
        target = dict(id=shared_id, revision=selected['revision'])
        request = dict(id=1, method='tools/call', params=dict(name='notes_render_region', arguments=target))
        result = lumen_mcp.handle_mcp_jsonrpc_message(
            request, socket_path=service.socket_path, session_token=token)['result']
        assert not result['isError'], result
        metadata, picture = result['content']
        assert json.loads(metadata['text']) == dict(ok=True, **target)
        assert picture['type'] == 'image' and picture['mimeType'] == 'image/png'
        with Image.open(BytesIO(base64.b64decode(picture['data'], validate=True))) as png:
            png.load()
            assert png.format == 'PNG' and 0 < max(png.size) <= 1536
        print('Live selection and PNG through Desktop MCP and Notes passed.')
        return
    if mode == 'diagram':
        offered = local_agent.select_tools_for_turn(
            tools, prompt='Make me a flowchart for the Deposit Funds function in this project')
        assert 'notes_create_diagram' in {tool['function']['name'] for tool in offered}
        call('notes_read', id=shared_id, allowed=False)
        call('notes_inspect_diagram', id=shared_id, allowed=False)
        call('notes_get_selection', allowed=False)
        draft = call('notes_create_diagram', title='Deposit Funds', nodes=[
            dict(key='start', kind='start', label='Deposit Funds'),
            dict(key='valid', kind='decision', label='Amount valid?'),
            dict(key='credit', kind='process', label='Credit account'),
            dict(key='decline', kind='end', label='Decline deposit'),
            dict(key='receipt', kind='end', label='Show receipt'),
        ], edges=[
            {'from': 'start', 'to': 'valid'},
            {'from': 'valid', 'to': 'credit', 'label': 'Yes'},
            {'from': 'valid', 'to': 'decline', 'label': 'No'},
            {'from': 'credit', 'to': 'receipt'},
        ])
        assert draft['status'] == 'Review in Notes. No changes saved.'
        assert outcomes[-1]['label'] == 'Review in Notes'
        print('Access revoked. New private diagram awaiting review in Notes.')
        return
    offered = local_agent.select_tools_for_turn(tools, prompt='Draw a diagram in Notes')
    assert 'notes_propose_edits' in {tool['function']['name'] for tool in offered}
    library = notes_mcp.dispatch('notes_list', {}, agent=False)['notes']
    private_id = next(row['id'] for row in library if row['id'] != shared_id)
    rows = call('notes_list')['notes']
    assert [row['id'] for row in rows] == [shared_id], rows
    assert outcomes[0]['note_id'] == shared_id
    call('notes_read', id=private_id, allowed=False)
    assert call('notes_search', query=rows[0]['title'])['notes'] == rows
    page = call('notes_read', id=shared_id)['note']
    assert all('png' not in obj and 'points' not in obj for obj in page['objects'])
    target = dict(id=shared_id, revision=page['revision'])
    assert call('notes_inspect_diagram', id=shared_id) == dict(ok=True, nodes=[], edges=[], **target)
    call('notes_inspect_diagram', id=private_id, allowed=False)
    call('notes_get_selection', allowed=False)
    call('notes_render_region', **target, allowed=False)
    call('notes_compare_source', id=shared_id, source_revision='a' * 40, allowed=False)
    call('notes_create_review', **target, findings=[dict(target='missing', text='Missing', action='Find it')],
         allowed=False)
    call('notes_annotate', **target, annotations=[dict(target='missing', text='Not here')], allowed=False)
    objects = [dict(type='text', x=90, y=140, w=240, h=36, text='Check stylus input')]
    call('notes_propose_patch', id=shared_id, revision='stale', objects=objects, allowed=False)
    call('notes_propose_edits', id=shared_id, revision='stale', objects=objects, allowed=False)
    call('notes_propose_edits', id=shared_id, revision=page['revision'], objects=objects)
    assert outcomes[-1]['label'] == 'Review in Notes'
    print('Notes agent scope, diagram, selection, source, target, stale revision and draft review passed.')


with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp)
    server = lumen_mcp.MCPController(runtime_dir=root, pref_path=root/'mcp.json', home_dir=Path.home())
    try:
        check(server, sys.argv[1], mode=sys.argv[2] if len(sys.argv) > 2 else '')
    finally:
        server.shutdown()
