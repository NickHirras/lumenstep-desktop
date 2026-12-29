# SPDX-License-Identifier: GPL-2.0-or-later
"""What Assistant records of a turn: every agent's own events, what is kept, and what never leaves.

`python3 -B desktop/test_assistant_timeline.py fixture PATH` writes a coding turn of more than
sixty actions, for the scripted agent of a preview or a test session (`LUMEN_ASSISTANT_TEST=1`).
`python3 -B desktop/test_assistant_timeline.py size` measures one state message,
and `cost` how often a turn writes the whole history and what a long reply costs to put together.
"""
from __future__ import annotations

import json
import os
from pathlib import Path
import shutil
import stat
import sys
import tempfile
import threading
import time
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate()

import assistant_drivers as drivers
import assistant_streams as streams
import assistant_timeline as timeline
from assistant_broker import AssistantBroker, _wire
from assistant_timeline import Call, Change

SECRET = 'tok_9f31c7d2'   # made up. No test may find it outside the conversation


def coding_turn() -> dict:
    """The fixture for one long turn: prose, a failed command, edits, a long output and a summary of reasoning."""
    steps: list[dict] = []

    def say(text):
        steps.append({'text': text})

    def act(tool, args, output='', state='done', **more):
        steps.append({'tool': tool, 'input': args, 'output': output, 'state': state, 'ms': 120, **more})

    def read(path, first=0, count=0):
        text = '\n'.join(f'{n}\tline {n} of {path}' for n in range(first or 1, (first or 1) + (count or 40)))
        act('Read', {'file_path': path} | ({'offset': first, 'limit': count} if first else {}), text)

    say('I’ll start with how the tide table is read, then look at the tests that cover it.')
    steps.append({'thinking': 'The report says that high tide is an hour off in summer. **Time zones** are the likely '
                              'cause, so I should compare how the table and the chart read a time.'})
    act('TodoWrite', {'todos': [
        {'content': 'Find where times are read', 'status': 'in_progress', 'activeForm': 'Finding where times are read'},
        {'content': 'Fix the time zone', 'status': 'pending'}, {'content': 'Run the tests', 'status': 'pending'}]})
    for path in ('README.md', 'tides/__init__.py', 'tides/table.py', 'tides/chart.py', 'tides/stations.py',
                 'tests/test_table.py', 'tests/test_chart.py'):
        read(path)
    for pattern, where in (('fromisoformat', 'tides'), ('tzinfo', 'tides'), ('ZoneInfo', ''), ('utcnow', 'tides'),
                           ('def test_', 'tests')):
        act('Grep', {'pattern': pattern} | ({'path': where} if where else {}),
            '\n'.join(f'tides/table.py:{n}:    when = datetime.{pattern}(row[{n}])' for n in range(12, 24)))
    act('Glob', {'pattern': 'data/**/*.csv'}, '\n'.join(f'data/2026/station-{n:02}.csv' for n in range(1, 25)))
    say('Times are read without a time zone in `tides/table.py`. The chart then takes them for local time. '
        'I’ll confirm that with the tests before I change anything.')
    act('Bash', {'command': 'python3 -m pytest -q tests', 'description': 'Run the tests as they are'},
        '....F..F....\n' + '\n'.join(f'tests/test_chart.py:{n}: AssertionError: 11:45 != 12:45' for n in (31, 58))
        + '\n2 failed, 10 passed in 1.42s', 'error', exit=1)
    for number in range(1, 9):
        read(f'tides/readers/reader_{number}.py', 20 * number, 30)
    act('Bash', {'command': 'git log --oneline -5 -- tides/table.py', 'description': 'See what changed last'},
        '4c1e0aa Read stations from the table\n91b2f7d Draw the chart in local time\n0d5e3c1 First version', exit=0)
    say('Two tests fail in the same way, an hour early. This is the change:\n\n'
        '```python\nwhen = datetime.fromisoformat(row[0]).replace(tzinfo=station.zone)\n```')
    act('Edit', {'file_path': 'tides/table.py', 'old_string': '    when = datetime.fromisoformat(row[0])\n    return when, float(row[1])',
                 'new_string': '    when = datetime.fromisoformat(row[0])\n    if when.tzinfo is None:\n        when = when.replace(tzinfo=station.zone)\n    return when, float(row[1])'},
        'The file tides/table.py has been updated.')
    act('Edit', {'file_path': 'tides/chart.py', 'old_string': 'label = when.strftime("%H:%M")',
                 'new_string': 'label = when.astimezone(zone).strftime("%H:%M")'}, 'The file tides/chart.py has been updated.')
    act('Write', {'file_path': 'tests/test_summer_time.py', 'content': 'from tides.table import read\n\n\n'
                  'def test_high_tide_in_summer(station):\n    assert read(station)[0].hour == 12\n'}, 'File created.')
    for number in range(1, 9):
        act('Edit', {'file_path': f'tides/readers/reader_{number}.py', 'old_string': 'read(row)',
                     'new_string': 'read(row, station)'}, 'Updated.')
    act('Bash', {'command': 'python3 -m pytest -v tests', 'description': 'Run every test'},
        '\n'.join(f'tests/test_table.py::test_station[{n}] PASSED' for n in range(1, 1600)) + '\n1612 passed in 9.80s',
        exit=0, ms=900)
    act('TodoWrite', {'todos': [
        {'content': 'Find where times are read', 'status': 'completed'}, {'content': 'Fix the time zone', 'status': 'completed'},
        {'content': 'Run the tests', 'status': 'in_progress', 'activeForm': 'Running the tests'}]})
    say('The tests pass. I’ll check the other readers and the documentation for the same mistake.')
    act('Task', {'description': 'Look for other times without a zone', 'prompt': 'Search the project for naive datetimes.'},
        'Three places were already correct. Nothing else to change.', ms=600)
    for number in range(9, 21):
        read(f'tides/readers/reader_{number}.py')
    act('WebFetch', {'url': 'https://docs.python.org/3/library/zoneinfo.html', 'prompt': 'What happens in a fold?'},
        'A time that happens twice has a fold attribute.')
    act('WebSearch', {'query': 'python zoneinfo fold attribute'}, 'zoneinfo — IANA time zone support')
    act('mcp__lumenstep__calendar_list_events', {'date': '2026-07-04'}, 'No events.')
    for number in range(1, 6):
        act('Bash', {'command': f'python3 -m tides station-{number:02} --date 2026-07-04', 'description': f'Try station {number}'},
            f'High tide 12:4{number}\nLow tide 18:5{number}', exit=0)
    act('Edit', {'file_path': 'README.md', 'old_string': 'Times are local.', 'new_string': 'Times are in the zone of the station.'},
        'Updated.')
    act('Bash', {'command': 'ruff check .', 'description': 'Check the style'}, '/bin/sh: 1: ruff: not found', 'error', exit=127)
    act('Bash', {'command': 'python3 -m compileall -q tides && git diff --stat'},
        ' tides/table.py | 3 ++-\n tides/chart.py | 2 +-\n 11 files changed, 14 insertions(+), 11 deletions(-)', exit=0)
    steps.append({'note': 'Context compacted'})
    say('High tide is right in summer now.\n\n- `tides/table.py` gives each time the zone of its station.\n'
        '- `tides/chart.py` draws the label in that zone.\n- A new test covers 4 July.\n\n'
        'I could not check the style, because `ruff` is not installed here.')
    return {'delay_ms': 10, 'steps': steps}


# Plays the lines of a file: all of them at once, or after the request that starts a turn.
STREAM = '''import sys
sys.stdin.read()
sys.stdout.write(open({events!r}).read())
'''
RPC = '''import json, sys
events = open({events!r}).read()
for line in sys.stdin:
    request = json.loads(line)
    if "id" not in request or "method" not in request:
        continue
    method = request["method"]
    answers = {{"session/new": {{"sessionId": "one"}}, "session/prompt": {{"stopReason": "end_turn"}},
                "thread/start": {{"thread": {{"id": "main"}}}}, "turn/start": {{"turn": {{"id": "t"}}}}}}
    reply = json.dumps(dict(jsonrpc="2.0", id=request["id"], result=answers.get(method, {{}}))) + "\\n"
    if method == "session/prompt":
        reply = events + reply
    elif method == "turn/start":
        reply += events
    sys.stdout.write(reply)
    sys.stdout.flush()
'''


class Case(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(os.path.realpath(temporary.name))
        self.home, self.runtime, self.project = (self.root / name for name in ('home', 'run', 'home/tides'))
        self.home.mkdir()
        self.project.mkdir()
        self.runtime.mkdir(mode=0o700)
        self.threads_path = self.home / 'threads.json'
        self.enterContext(patch.dict(os.environ, {'HOME': str(self.home), 'LUMEN_ASSISTANT_TEST': '1',
                                                  'XDG_STATE_HOME': str(self.home / 'state')}))
        self.store = self.home / 'state/lumenstep/assistant-steps'

    def broker(self, *, saved=None, personal=True, desktop=None):
        if saved is not None:
            self.threads_path.write_text(json.dumps(saved), encoding='utf-8')
        broker = AssistantBroker(
            desktop=desktop, runtime_dir=self.runtime, out_dir=self.runtime, home_dir=self.home, personal=personal,
            pref_path=self.home / 'prefs.json', threads_path=self.threads_path)
        self.addCleanup(broker.shutdown)
        return broker

    def saved(self) -> dict:
        return json.loads(self.threads_path.read_text(encoding='utf-8'))

    def files(self) -> list[Path]:
        return sorted(p for p in self.store.rglob('*') if p.is_file()) if self.store.exists() else []

    def until(self, check, seconds=15):
        end = time.monotonic() + seconds
        while not check():
            self.assertLess(time.monotonic(), end, 'It took too long.')
            time.sleep(0.01)

    def turn(self, broker, provider, *, prompt='Check the tides', thread=None):
        """One turn through the real worker. `provider` is an agent's driver or what plays one."""
        thread = thread or broker._find_thread_locked(broker.active_thread_id)
        thread.setdefault('cwd', str(self.project))
        thread['cwd'] = str(self.project)
        with patch('assistant_broker.execute_provider_turn', side_effect=provider):
            broker.send_prompt(thread['id'], prompt)
            self.until(lambda: not thread['running'])
        with broker._lock:   # until it is saved as well
            return thread, thread['messages'][-1]

    def play(self, *steps, broker=None, spec=None, **fields):
        """A turn of the scripted agent."""
        (self.runtime / 'lumen-assistant-test.json').write_text(
            json.dumps(spec or dict(delay_ms=0, steps=list(steps), **fields)), encoding='utf-8')
        broker = broker or self.broker()
        return broker, *self.turn(broker, drivers.execute_provider_turn)

    def agent(self, run, events, *, rpc=False, broker=None):
        """A turn of a real driver, whose program is a script that prints `events`."""
        path, program = self.root / 'events.jsonl', self.root / 'agent'
        path.write_text(''.join(json.dumps(event) + '\n' for event in events), encoding='utf-8')
        program.write_text(f'#!{sys.executable}\n' + (RPC if rpc else STREAM).format(events=str(path)), encoding='utf-8')
        program.chmod(0o755)
        broker = broker or self.broker()
        thread, message = self.turn(broker, lambda spec, req, cb, handle, runtime: run(str(program), req, cb, handle, runtime))
        self.assertEqual(message.get('error'), '')
        self.check(message)
        return broker, thread, message

    def check(self, message):
        """The rules every reply keeps."""
        steps = message['steps']
        self.assertEqual(len({s['id'] for s in steps}), len(steps))
        prose = '\n\n'.join(s['text'] for s in steps if s['kind'] == 'text')
        if prose or not message.get('stopped'):   # “Stopped.” may stand in for a reply
            self.assertEqual(message['text'], prose)
        self.assertFalse([1 for a, b in zip(steps, steps[1:]) if a['kind'] == b['kind'] == 'text'])
        for step in steps:
            if step['kind'] != 'tool':
                self.assertTrue(step['text'].strip())
                continue
            self.assertIn(step['tool'], timeline.KINDS)
            self.assertIn(step['state'], timeline.STATES)
            for key in ('title', 'note'):
                self.assertLessEqual(len(step.get(key, '')), 240)
                self.assertTrue(step.get(key, '').isprintable() or not step.get(key))
            self.assertLessEqual(message['started'], step['started'])
            if 'ended' in message:
                self.assertNotEqual(step['state'], 'running')
                self.assertLessEqual(step['started'], step['ended'])
                self.assertLessEqual(step['ended'], message['ended'])

    @staticmethod
    def rows(message, *keys):
        return [tuple(s.get(k) for k in ('kind', *(keys or ('text',)))) for s in message['steps']]

    def detail(self, broker, thread, message, step):
        return broker.get_step_detail(thread['id'], message['id'], step['id'])

    @staticmethod
    def tools(message):
        return [s for s in message['steps'] if s['kind'] == 'tool']


class Drivers(Case):
    """Events as each agent writes them."""

    @staticmethod
    def claude(kind, *blocks, parent=None, **more):
        return {'type': kind, 'message': {'id': 'msg', 'role': kind, 'content': list(blocks)},
                'parent_tool_use_id': parent, 'session_id': 'c-1', **more}

    @staticmethod
    def claude_says(text, kind='text'):
        start = {'type': 'stream_event', 'event': {'type': 'message_start', 'message': {}}, 'parent_tool_use_id': None}
        return [start, *({'type': 'stream_event', 'parent_tool_use_id': None, 'event': {
            'type': 'content_block_delta', 'delta': {'type': f'{kind}_delta', kind: text[i:i + 9]}}}
            for i in range(0, len(text), 9))]

    def test_claude_code(self):
        use = lambda id, name, **args: {'type': 'tool_use', 'id': id, 'name': name, 'input': args}
        got = lambda id, text, **more: {'type': 'tool_result', 'tool_use_id': id, 'content': text, **more}
        table = str(self.project / 'tides/table.py')
        broker, thread, message = self.agent(drivers.run_claude_turn, [
            {'type': 'system', 'subtype': 'init', 'session_id': 'c-1'},
            *self.claude_says('Compare the readers.', 'thinking'),
            *self.claude_says('First, the table.')[1:],
            self.claude('assistant', {'type': 'text', 'text': 'First, the table.'}),
            self.claude('assistant', use('toolu_1', 'Read', file_path=table, offset=20, limit=30)),
            self.claude('assistant', use('toolu_2', 'Bash', command=f'curl -H "Token: {SECRET}" local\ndate', description='Ask the station')),
            self.claude('user', got('toolu_2', 'Exit code 7\ncould not connect', is_error=True), tool_use_result='Error: Exit code 7'),
            self.claude('user', got('toolu_1', '20\tzone'), tool_use_result={'type': 'text', 'file': {
                'filePath': table, 'content': 'zone', 'numLines': 30, 'startLine': 20, 'totalLines': 90}}),
            *self.claude_says('Now the change.\n'),
            self.claude('assistant', use('toolu_3', 'Edit', file_path=table, old_string='a', new_string='b\nc')),
            self.claude('user', got('toolu_3', 'Updated.'), tool_use_result={'filePath': table, 'structuredPatch': [
                {'oldStart': 41, 'oldLines': 2, 'newStart': 41, 'newLines': 3, 'lines': [' x', '-a', '+b', '+c']}]}),
            self.claude('assistant', use('toolu_4', 'Task', description='Look elsewhere', prompt='Look')),
            self.claude('assistant', {'type': 'text', 'text': 'The sub-agent speaks.'}, use('toolu_5', 'Grep', pattern='zone', path='/srv'),
                        parent='toolu_4'),
            self.claude('user', got('toolu_5', 'No files found'), parent='toolu_4'),
            self.claude('user', got('toolu_4', [{'type': 'text', 'text': 'Nothing else.'}])),
            {'type': 'system', 'subtype': 'compact_boundary'},
            *self.claude_says('Done.'),
            {'type': 'result', 'subtype': 'success', 'is_error': False, 'result': 'Done.', 'session_id': 'c-1'},
        ])
        self.assertEqual(self.rows(message, 'tool', 'title', 'state'), [
            ('thinking', None, None, None), ('text', None, None, None),
            ('tool', 'read', 'tides/table.py:20–49', 'done'),
            ('tool', 'command', f'curl -H "Token: {SECRET}" local', 'error'),
            ('text', None, None, None), ('tool', 'edit', 'tides/table.py', 'done'),
            ('tool', 'agent', 'Look elsewhere', 'done'), ('tool', 'search', 'zone in /srv', 'done'),
            ('note', None, None, None), ('text', None, None, None)])
        self.assertEqual(message['text'], 'First, the table.\n\nNow the change.\n\nDone.')
        read, command, edit, agent, _search = self.tools(message)
        self.assertEqual((command['id'], command['label'], command['note'], command['exit']), ('toolu_2', 'Bash', 'Ask the station', 7))
        self.assertEqual((edit['added'], edit['removed']), (2, 1))
        shown = self.detail(broker, thread, message, edit)
        self.assertIn('@@ -41,2 +41,3 @@\n x\n-a\n+b\n+c', shown['diff'])
        self.assertEqual(shown['path'], table)
        self.assertEqual(self.detail(broker, thread, message, command)['output'], 'Exit code 7\ncould not connect')
        self.assertIn('Nothing else.', self.detail(broker, thread, message, agent)['output'])
        self.assertEqual(self.detail(broker, thread, message, read)['output'], '20\tzone')
        self.assertEqual([t['label'] for t in message['tools']], ['Read', 'Bash', 'Edit', 'Task', 'Grep'])

    def test_claude_code_without_partial_messages(self):
        _, _, message = self.agent(drivers.run_claude_turn, [
            self.claude('assistant', {'type': 'thinking', 'thinking': 'Which one?'}, {'type': 'text', 'text': 'One moment.'}),
            self.claude('assistant', {'type': 'tool_use', 'id': 'a', 'name': 'Bash', 'input': {'command': 'sleep 9'}}),
            self.claude('user', {'type': 'tool_result', 'tool_use_id': 'a', 'content': ''},
                        tool_use_result={'stdout': '', 'interrupted': True}),
            self.claude('assistant', {'type': 'text', 'text': 'Finished.'}),
            {'type': 'result', 'is_error': False, 'result': 'Finished.'}])
        self.assertEqual([(s['kind'], s.get('state')) for s in message['steps']],
                         [('thinking', None), ('text', None), ('tool', 'cancelled'), ('text', None)])

    def test_acp(self):
        path = str(self.project / 'tides/table.py')

        def update(what, **fields):
            return {'jsonrpc': '2.0', 'method': 'session/update', 'params': {
                'sessionId': 'one', 'update': {'sessionUpdate': what, **fields}}}

        text = lambda words: {'type': 'text', 'text': words}
        broker, thread, message = self.agent(
            lambda program, req, cb, handle, _run: drivers.run_acp_turn(program, req, cb, handle, name='Made-up'), [
                update('agent_thought_chunk', content=text('Think ')), update('agent_thought_chunk', content=text('first.')),
                update('agent_message_chunk', messageId='1', content=text('One.')),
                update('agent_message_chunk', messageId='2', content=text('Two.')),
                update('plan', entries=[{'content': 'Read', 'status': 'completed'}, {'content': 'Fix', 'status': 'in_progress'}]),
                update('plan', entries=[{'content': 'Read', 'status': 'completed'}, {'content': 'Fix', 'status': 'completed'}]),
                update('tool_call', toolCallId='c1', title=f'export KEY={SECRET}; make', kind='execute', status='pending',
                       rawInput={'command': f'export KEY={SECRET}; make'}),
                update('tool_call_update', toolCallId='c1', status='in_progress'),
                update('agent_message_chunk', messageId='3', content=text('While it ')),
                update('tool_call_update', toolCallId='c1', content=[{'type': 'content', 'content': text('```\nmade\n```')}]),
                update('agent_message_chunk', messageId='3', content=text('runs.')),
                update('tool_call', toolCallId='c2', title='Editing table.py', kind='edit', status='in_progress',
                       locations=[{'path': path, 'line': 3}]),
                update('tool_call_update', toolCallId='c2', status='completed',
                       content=[{'type': 'diff', 'path': path, 'oldText': 'a\nb\n', 'newText': 'a\nc\nd\n'}]),
                update('tool_call_update', toolCallId='c1', status='completed', rawOutput={'exitCode': 2, 'output': 'made'}),
                update('tool_call', toolCallId='c3', title='calendar_list_events (lumenstep MCP Server)', kind='other',
                       rawInput={'date': '2026-07-04'}, status='completed'),
            ], rpc=True)
        self.assertEqual(self.rows(message, 'tool', 'label', 'title', 'state'), [
            ('thinking', None, None, None, None), ('text', None, None, None, None),
            ('tool', 'plan', 'Plan', '2 of 2 done', 'done'),
            ('tool', 'command', 'Command', f'export KEY={SECRET}; make', 'error'),
            ('text', None, None, None, None), ('tool', 'edit', 'Edit', 'tides/table.py', 'done'),
            ('tool', 'app', 'lumen-mcp · calendar_list_events', 'Calendar · list events · 2026-07-04', 'done')])
        self.assertEqual(message['text'], 'One.\n\nTwo.\n\nWhile it runs.')
        _plan, command, edit, _app = self.tools(message)
        self.assertEqual((command['exit'], edit['added'], edit['removed']), (2, 2, 1))
        self.assertEqual(self.detail(broker, thread, message, command)['output'].strip(), 'made')
        self.assertIn('-b\n+c\n+d', self.detail(broker, thread, message, edit)['diff'])
        self.assertNotIn(SECRET, json.dumps(message['tools']))
        self.assertEqual([t['label'] for t in message['tools']], ['Command', 'Edit', 'lumen-mcp · calendar_list_events'])

    def test_codex(self):
        def event(method, **params):
            return {'jsonrpc': '2.0', 'method': method, 'params': {'threadId': 'main', 'turnId': 't', **params}}

        def item(id, type, *, done=True, **fields):
            return event('item/completed' if done else 'item/started', item={'id': id, 'type': type, **fields})

        command = f"/bin/bash -lc 'KEY={SECRET} make test'"
        broker, thread, message = self.agent(
            lambda program, req, cb, handle, _run: drivers.run_codex_turn(program, req, cb, handle), [
                event('item/reasoning/summaryTextDelta', itemId='r1', delta='First part', summaryIndex=0),
                event('item/reasoning/summaryTextDelta', itemId='r1', delta='Second part', summaryIndex=1),
                event('item/reasoning/textDelta', itemId='r1', delta='raw thoughts', contentIndex=0),
                item('r1', 'reasoning', summary=['First part', 'Second part'], content=['raw thoughts']),
                event('item/agentMessage/delta', itemId='m1', delta='I will test.'),
                item('m1', 'agentMessage', text='I will test.'),
                item('m2', 'agentMessage', text='Starting.'),
                event('turn/plan/updated', plan=[{'step': 'Test', 'status': 'inProgress'}, {'step': 'Fix', 'status': 'pending'}]),
                item('x1', 'commandExecution', done=False, command=command, cwd=str(self.project), status='inProgress'),
                item('x1', 'commandExecution', command=command, cwd=str(self.project), status='failed', exitCode=2,
                     aggregatedOutput='\x1b[31mFAILED\x1b[0m\n'),
                item('x2', 'commandExecution', command='rm -r build', status='declined'),
                item('f1', 'fileChange', done=False, status='inProgress', changes=[]),
                item('f1', 'fileChange', status='completed', changes=[
                    {'path': str(self.project / 'new.py'), 'kind': {'type': 'add'}, 'diff': 'one\ntwo\n'},
                    {'path': str(self.project / 'old.py'), 'kind': {'type': 'delete'}, 'diff': 'gone\n'},
                    {'path': str(self.project / 'a.py'), 'kind': {'type': 'update', 'move_path': None}, 'diff': '@@ -1,2 +1,2 @@\n x\n-a\n+b\n'}]),
                item('t1', 'mcpToolCall', server='lumenstep', tool='notes_search', arguments={'query': 'tides'},
                     status='completed', result={'content': [{'type': 'text', 'text': 'Two notes'}]}),
                item('w1', 'webSearch', query='tide tables', action={'type': 'search', 'query': 'tide tables'}),
                {'jsonrpc': '2.0', 'method': 'item/agentMessage/delta', 'params': {'threadId': 'other', 'itemId': 'z', 'delta': 'Elsewhere.'}},
                item('k1', 'contextCompaction'),
                event('item/agentMessage/delta', itemId='m3', delta='All done.'),
                event('turn/completed', turn={'id': 't', 'status': 'completed'}),
            ], rpc=True)
        self.assertEqual(self.rows(message, 'tool', 'label', 'title', 'state'), [
            ('thinking', None, None, None, None), ('text', None, None, None, None),
            ('tool', 'plan', 'Plan', '0 of 2 done · Test', 'done'),
            ('tool', 'command', 'Command', f'KEY={SECRET} make test', 'error'),
            ('tool', 'command', 'Command', 'rm -r build', 'cancelled'),
            ('tool', 'edit', 'fileChange', 'new.py, old.py and 1 more', 'done'),
            ('tool', 'app', 'notes_search', 'Notes · search · tides', 'done'),
            ('tool', 'search', 'WebSearch', 'tide tables', 'done'),
            ('note', None, None, None, None), ('text', None, None, None, None)])
        self.assertEqual(message['steps'][0]['text'], 'First part\n\nSecond part')
        self.assertEqual(message['text'], 'I will test.\n\nStarting.\n\nAll done.')
        _plan, failed, _declined, edit, app, _web = self.tools(message)
        self.assertEqual((failed['exit'], edit['added'], edit['removed']), (2, 3, 2))
        self.assertEqual(self.detail(broker, thread, message, failed)['output'], 'FAILED\n')
        self.assertIn('--- /dev/null', self.detail(broker, thread, message, edit)['diff'])
        self.assertEqual(self.detail(broker, thread, message, app)['output'], 'Two notes')
        self.assertNotIn('raw thoughts', self.threads_path.read_text())
        self.assertNotIn(SECRET, json.dumps(message['tools']))

    def test_grok(self):
        chunk = lambda text: {'type': 'assistant', 'message': {'role': 'assistant', 'content': [{'type': 'text', 'text': text}]},
                              'session_id': 'g', 'timestamp_ms': 1}
        whole = lambda text: {**chunk(text), 'model_call_id': 'call'}
        think = lambda text: {'type': 'thinking', 'subtype': 'delta', 'text': text, 'session_id': 'g'}

        def call(id, done=False, **tool):
            return {'type': 'tool_call', 'subtype': 'completed' if done else 'started', 'call_id': id, 'tool_call': tool}

        shell, page = {'command': 'make'}, {'path': 'tides/table.py', 'offset': 5, 'limit': 10}
        broker, thread, message = self.agent(drivers.run_grok_turn, [
            {'type': 'system', 'subtype': 'init', 'session_id': 'g'},
            {'type': 'user', 'message': {'role': 'user', 'content': [{'type': 'text', 'text': 'The prompt, repeated'}]}},
            think('Hm, '), think('tides.'), {'type': 'thinking', 'subtype': 'completed'},
            chunk('Ha'), chunk('Ha'), chunk('! Reading.'), whole('HaHa! Reading.'),
            call('1', shellToolCall={'args': shell}),
            call('2', readToolCall={'args': page}),
            call('2', True, readToolCall={'args': page, 'result': {'success': {'content': 'zone', 'totalLines': 90}}}),
            call('1', True, shellToolCall={'args': shell, 'result': {'failure': {'stdout': 'broken', 'exitCode': 2}}}),
            call('3', True, function={'name': 'lumenstep__notes_search', 'arguments': '{"query": "tides"}', 'result': {'success': {'content': 'One note'}}}),
            chunk('Fini'), chunk('shed.'), chunk('Finished.'),
            {'type': 'result', 'subtype': 'success', 'is_error': False, 'result': 'HaHa! Reading.Finished.', 'session_id': 'g'},
        ])
        self.assertEqual(self.rows(message, 'tool', 'label', 'title', 'state'), [
            ('thinking', None, None, None, None), ('text', None, None, None, None),
            ('tool', 'command', 'Command', 'make', 'error'), ('tool', 'read', 'Read', 'tides/table.py:5–14', 'done'),
            ('tool', 'app', 'lumen-mcp · notes_search', 'Notes · search · tides', 'done'), ('text', None, None, None, None)])
        self.assertEqual(message['text'], 'HaHa! Reading.\n\nFinished.')
        self.assertEqual(self.tools(message)[0]['exit'], 2)
        self.assertEqual(self.detail(broker, thread, message, self.tools(message)[0])['output'], 'broken')

    def test_the_model_on_this_device(self):
        import local_agent
        path = str(self.project / 'tides.txt')
        rounds = [('Let me look.', [('files_read_text', {'path': path}, '')]), ('High tide is at 11:45.', [])]
        answers = iter(rounds)

        def generate(provider, model, messages, on_text, stopped):
            text, _ = self.asked = next(answers)
            on_text(text)
            return text

        def provider(spec, req, cb, handle, runtime):
            req.mcp_session_token = 'made-up'
            return local_agent.run_local_agent_turn('local', req, cb, handle, runtime)

        listed = [dict(name='files_read_text', description='Read a file', inputSchema=dict(type='object', properties={}))]
        with patch('local_agent._list_tools', return_value=listed), \
                patch('local_agent._read_calls', side_effect=lambda *_: self.asked[1]), \
                patch('local_agent._call_tool', return_value=(True, dict(text='11:45\n' * 400))), \
                patch('local_models.generate', generate):
            broker = self.broker()
            thread, message = self.turn(broker, provider, prompt=f'Read the file {path}')
        self.assertEqual(message['error'], '')
        self.check(message)
        self.assertEqual(self.rows(message, 'tool', 'title'), [
            ('text', None, None), ('tool', 'app', 'Files · read text · tides.txt'), ('text', None, None)])
        self.assertEqual(message['text'], 'Let me look.\n\nHigh tide is at 11:45.')
        self.assertEqual(message['tools'][0]['label'], 'lumen-mcp · files_read_text')
        # The model gets a short version of a result. A person can see all of it.
        self.assertEqual(self.detail(broker, thread, message, self.tools(message)[0])['output'], '11:45\n' * 400)

    def test_the_scripted_coding_turn(self):
        broker, thread, message = self.play(spec=coding_turn() | {'delay_ms': 0, 'steps': [
            s | {'ms': 0} for s in coding_turn()['steps']]})
        self.check(message)
        tools = self.tools(message)
        self.assertGreaterEqual(len(tools), 60)
        self.assertEqual({s['tool'] for s in tools}, set(timeline.KINDS) - {'other'})
        self.assertEqual([s['exit'] for s in tools if s['state'] == 'error'], [1, 127])
        self.assertEqual(sum(s['kind'] == 'text' for s in message['steps']), 5)
        long = next(s for s in tools if s['title'] == 'python3 -m pytest -v tests')
        shown = self.detail(broker, thread, message, long)
        self.assertGreater(shown['omitted'], 0)
        self.assertIn('1612 passed', shown['output'])
        edit = next(s for s in tools if s['tool'] == 'edit')
        self.assertEqual((edit['added'], edit['removed']), (2, 0))
        self.assertIn('+    if when.tzinfo is None:', self.detail(broker, thread, message, edit)['diff'])


class Steps(Case):
    """The model that all agents share."""

    def record(self, name='', args=None, state='done', label='Tool', **call):
        details = timeline.StepDetails(home_dir=self.home, runtime_dir=self.runtime, personal=True)
        recorder = timeline.Recorder(details, 't-1', 'm-1', cwd=str(self.project))
        message = timeline.begin(dict(id='m-1', role='assistant', text=''))
        recorder.apply(message, recorder.observe('a', label, state, Call(name=name, args=args, **call)))
        step = message['steps'][0]
        return step, details.get('t-1', 'm-1', 'a')

    def test_titles(self):
        for name, args, kind, title in (
                ('Bash', {'command': '\n ls  -l\n\tpwd'}, 'command', 'ls -l'),
                ('shell', {'command': ['bash', '-lc', 'echo "a b"']}, 'command', 'echo "a b"'),
                ('Read', {'file_path': str(self.project / 'a.py')}, 'read', 'a.py'),
                ('Read', {'file_path': '/etc/fstab', 'offset': 3}, 'read', '/etc/fstab:3–'),
                ('read_file', {'path': f'{self.home}/tides-old/a.py'}, 'read', f'{self.home}/tides-old/a.py'),
                ('Write', {'file_path': 'b.py', 'content': 'x\n'}, 'edit', 'b.py'),
                ('Grep', {'pattern': 'def \\w+', 'path': 'src', 'glob': '*.py'}, 'search', 'def \\w+ in src, *.py'),
                ('Glob', {'pattern': '**/*.m'}, 'search', '**/*.m'),
                ('WebFetch', {'url': 'https://example.org/a', 'prompt': 'Read'}, 'fetch', 'https://example.org/a'),
                ('mcp__lumenstep__mail_search_messages', {'query': 'invoice'}, 'app', 'Mail · search messages · invoice'),
                ('mcp__git__commit', {'title': 'Fix'}, 'other', 'Fix'),
                ('Unheard', {}, 'other', '')):
            with self.subTest(name, args=args):
                step, _ = self.record(name, args)
                self.assertEqual((step['tool'], step['title']), (kind, title))

    def test_a_title_is_one_safe_line(self):
        step, detail = self.record('Bash', {'command': 'echo \x1b[31m\u202egnp.exe\x07 ' + 'é' * 500})
        self.assertEqual(len(step['title']), 240)
        self.assertTrue(step['title'].startswith('echo gnp.exe éé'))
        self.assertTrue(step['title'].endswith('…') and step['detail'])
        self.assertIn('é' * 500, detail['input'])
        self.assertNotIn('\x1b', detail['input'])

    def test_bounds_of_one_detail(self):
        _, detail = self.record('Bash', {'command': 'x' * 20_000}, output='start\n' + 'line é\n' * 20_000 + 'the end')
        self.assertLessEqual(len(detail['input'].encode()), 8 * 1024)
        self.assertLessEqual(len(detail['output'].encode()), 32 * 1024)
        self.assertTrue(detail['output'].startswith('start\n') and detail['output'].endswith('the end'))
        gap = [line for line in detail['output'].split('\n') if 'left out' in line]
        self.assertEqual(gap, [f'… {detail["omitted"]:,} characters left out …'])
        step, detail = self.record('Write', {'file_path': 'big.txt', 'content': 'line é\n' * 20_000})
        self.assertLessEqual(len(detail['diff'].encode()), 64 * 1024)
        self.assertIn('more lines not shown', detail['diff'])
        self.assertEqual((step['added'], step['removed']), (20_000, 0))

    def test_what_a_step_offers(self):
        self.assertFalse(self.record('Read', {'file_path': 'a.py'})[0]['detail'])
        self.assertTrue(self.record('Read', {'file_path': 'a.py'}, output='text')[0]['detail'])
        self.assertTrue(self.record('Bash', {'command': 'a\nb'})[0]['detail'])
        self.assertEqual(self.record('Bash', {'command': 'true'}, exit=0)[0]['exit'], 0)
        self.assertNotIn('exit', self.record('Bash', {'command': 'true'})[0])
        failed, detail = self.record('Edit', {'file_path': 'a', 'old_string': 'x', 'new_string': 'y'}, 'error', output='No match')
        self.assertNotIn('added', failed)
        self.assertIn('+y', detail['diff'])

    def test_arguments_of_any_shape(self):
        for args in (None, 'text', 7, [1, {'a': 2}], {'command': None}, {'file_path': 3}, {'todos': 'x'}, {'edits': [1, None]},
                     {'input': {'deep': [{}]}}, {'path': '\ud800'}, {'path': '\0'}):
            for name in ('Bash', 'Read', 'Edit', 'Grep', 'TodoWrite', 'Task', 'WebFetch', 'mcp__lumenstep__x_y', 'Other'):
                with self.subTest(name, args=args):
                    step, _ = self.record(name, args)
                    json.dumps(step).encode()

    def test_an_edit_with_its_own_patch(self):
        patch_text = '*** Begin Patch\n*** Update File: a.py\n@@\n-old\n+new\n+more\n*** End Patch'
        step, detail = self.record('apply_patch', {'input': patch_text})
        self.assertEqual((step['tool'], step['added'], step['removed']), ('edit', 2, 1))
        self.assertIn('+more', detail['diff'])
        both = [Change('a.py', 'one\n', 'two\n'), Change('b.py', None, 'new\n')]
        step, detail = self.record('Edit', {}, changes=both)
        self.assertEqual((step['title'], step['added'], step['removed']), ('a.py, b.py', 2, 1))
        self.assertEqual(detail['path'], str(self.project / 'a.py'))

    def test_where_a_file_ends(self):
        """An agent that replaces a few words says nothing of the end of the file, so the diff does not either."""
        mark = '\\ No newline at end of file'
        shown = lambda step, detail: (detail['diff'].partition('@@\n')[2], step['added'], step['removed'])
        piece = lambda old, new, **more: shown(*self.record('Edit', {'file_path': 'a.py', 'old_string': old, 'new_string': new, **more}))
        self.assertEqual(piece('label = "%H:%M"', 'label = "%H:%M %Z"'), ('-label = "%H:%M"\n+label = "%H:%M %Z"\n', 1, 1))
        self.assertEqual(piece('one\ntwo', 'one\ntwo\nthree'), (' one\n two\n+three\n', 1, 0))   # and `two` has not changed
        self.assertEqual(piece('one\ntwo\n', 'one\ntwo'), (' one\n-two\n+two\n', 1, 1))         # what follows joins it
        self.assertEqual(piece('one', ''), ('-one\n', 0, 1))
        self.assertEqual(piece('', 'one'), ('+one\n', 1, 0))
        step, detail = self.record('MultiEdit', {'file_path': 'a.py', 'edits': [
            {'old_string': 'x', 'new_string': 'y'}, {'old_string': 'v\nw', 'new_string': 'w'}]})
        self.assertNotIn(mark, detail['diff'])
        self.assertEqual((step['added'], step['removed']), (1, 2))
        for old, new, tells in (('x', 'y', False), (None, 'y', True)):   # an agent may put a few words or a whole file here
            call = drivers._acp_call({'kind': 'edit', 'content': [{'type': 'diff', 'path': 'a.py', 'oldText': old, 'newText': new}]})
            self.assertEqual(mark in self.record('Edit', {}, changes=call.changes)[1]['diff'], tells, (old, new))
        # What is known of a whole file stays, and so does what the agent's own patch says.
        whole = {'a file it wrote': dict(args={'file_path': 'a.py', 'content': 'one'}),
                 'a new file': dict(args={}, changes=[drivers._codex_change({'path': 'a.py', 'kind': {'type': 'add'}, 'diff': 'one'})]),
                 'both files': dict(args={}, changes=[Change('a.py', 'one\n', 'one')]),
                 'a patch': dict(args={}, changes=[Change('a.py', patch=f'@@ -1 +1 @@\n-one\n+two\n{mark}\n')])}
        for name, call in whole.items():
            with self.subTest(name):
                self.assertIn(mark, self.record('Edit', **call)[1]['diff'])
        self.assertNotIn(mark, self.record('Write', {'file_path': 'a.py', 'content': 'one\n'})[1]['diff'])

    def test_prose_that_arrives_late_or_empty(self):
        _, _, message = self.play({'text': '\n\n'}, {'tool': 'Bash', 'input': {'command': 'a'}, 'id': 'one', 'state': 'running'},
                                  {'text': 'Half a sen'}, {'tool': 'Bash', 'id': 'one', 'output': 'ok'}, {'text': 'tence.'})
        self.check(message)
        self.assertEqual(self.rows(message), [('tool', None), ('text', 'Half a sentence.')])

    def test_reasoning_is_bounded(self):
        _, _, message = self.play({'thinking': 'word ' * 900}, {'text': 'Done.'})
        self.assertEqual(len(message['steps'][0]['text']), 2000)
        self.assertEqual(message['thinking'], '')

    def test_a_turn_with_too_many_actions(self):
        with patch.object(timeline, 'MAX_STEPS', 5):
            steps = [{'tool': 'Bash', 'input': {'command': f'echo {n}'}, 'output': 'x'} for n in range(9)]
            _, _, message = self.play(*steps, {'text': 'One.'}, steps[0], {'text': 'Two.'})
        self.check(message)
        self.assertEqual([s['kind'] for s in message['steps']], ['tool'] * 5 + ['note', 'text'])
        self.assertEqual(message['text'], 'One.\n\nTwo.')
        self.assertEqual(len(message['tools']), 5)
        self.assertEqual(len(self.files()), 5)

    def test_odd_events_do_not_end_a_turn(self):
        with patch('assistant_timeline.understand', side_effect=TypeError('odd')):
            _, _, message = self.play({'tool': 'Bash', 'input': {'command': 'a'}}, {'text': 'Done.'})
        self.assertEqual((message['text'], message['error'], message['tools'][0]['state']), ('Done.', '', 'done'))

    def test_callers_that_only_know_tool_events(self):
        events = []
        cb = drivers.TurnCallbacks(on_tool_event=lambda *event: events.append(event))
        cb.tool('1', 'Bash', 'running', Call(name='Bash'), 'detail')
        cb.tool('1', '', 'done', Call())
        cb.tool('', 'Plan', 'done', timeline.plan_call([]))
        cb.note('Context compacted')
        self.assertEqual(events, [('1', 'Bash', 'running', 'detail'), ('1', '', 'done', '')])


class Endings(Case):
    """No action stays open once the turn is over, and nothing recorded is lost."""

    OPEN = {'tool': 'Bash', 'id': 'open', 'input': {'command': 'sleep 60'}, 'state': 'running'}
    DONE = {'tool': 'Bash', 'id': 'shut', 'input': {'command': 'date'}, 'output': 'Monday'}

    def ended(self, message, *states):
        self.check(message)
        self.assertIn('ended', message)
        self.assertEqual([s['state'] for s in self.tools(message)], list(states))

    def test_finished_and_failed(self):
        broker, _, message = self.play(self.DONE, self.OPEN)
        self.ended(message, 'done', 'done')
        _, _, message = self.play(self.DONE, self.OPEN, error='It broke.', broker=broker)
        self.assertEqual(message['error'], 'It broke.')
        self.ended(message, 'done', 'error')

    def stopped(self, how):
        broker = self.broker()
        (self.runtime / 'lumen-assistant-test.json').write_text(json.dumps(dict(
            delay_ms=0, steps=[self.DONE, self.OPEN, {'text': 'Later', 'ms': 60_000}])))
        thread = broker._find_thread_locked(broker.active_thread_id)
        broker.send_prompt(thread['id'], 'Go')
        self.until(lambda: len(thread['messages'][-1]['steps']) == 2)
        how(broker, thread)
        self.until(lambda: not thread['running'])
        return broker, thread, thread['messages'][-1]

    def test_stop(self):
        broker, thread, message = self.stopped(lambda broker, thread: broker.stop_turn(thread['id']))
        self.ended(message, 'done', 'cancelled')
        self.assertEqual(self.detail(broker, thread, message, self.tools(message)[0])['output'], 'Monday')
        # “Stopped.” stands in for a reply. The agent never said it.
        self.assertEqual((message['text'], [s['kind'] for s in message['steps']]), ('Stopped.', ['tool', 'tool']))

    def test_nothing_changes_after_the_end(self):
        held = []

        def provider(spec, req, cb, handle, runtime):
            held.append(cb)
            cb.tool('1', 'Bash', 'done', Call(name='Bash', args={'command': 'a'}))
            cb.on_text_delta('Done.')

        thread, message = self.turn(self.broker(), provider)
        before = json.dumps(message)
        held[0].on_text_delta(' More')
        held[0].think('More')
        held[0].note('More')
        held[0].tool('2', 'Bash', 'running', Call(name='Bash'))
        self.assertEqual(json.dumps(message), before)

    def test_a_crash(self):
        """The home as it was while an action ran, read by the next broker."""
        for thread_fields in ({}, {'turn_recovery': {'message': 'later', 'sid': 's', 'scope': 'x'}}):
            with self.subTest(recovery=bool(thread_fields)):
                snapshot = {}

                def keep(broker, thread):
                    self.until(lambda: len(thread['messages'][-1].get('tools', ())) == 2)
                    time.sleep(0.05)
                    shutil.copytree(self.store, self.root / 'store', dirs_exist_ok=True)
                    snapshot.update(self.saved())
                    broker.stop_turn(thread['id'])

                self.stopped(keep)[0].shutdown()
                shutil.rmtree(self.store)
                (self.root / 'store').rename(self.store)
                saved = snapshot['threads'][0]
                self.assertTrue(saved['running'])
                self.assertNotIn('ended', saved['messages'][-1])
                if thread_fields:
                    saved.update(thread_fields)
                    saved['turn_recovery']['message'] = saved['messages'][-1]['id']
                broker = self.broker(saved=snapshot)
                thread = broker._find_thread_locked(saved['id'])
                message = thread['messages'][-1]
                self.ended(message, 'done', 'cancelled')
                self.assertLessEqual(message['ended'], time.time())
                self.assertEqual(self.detail(broker, thread, message, self.tools(message)[0])['output'], 'Monday')
                broker.shutdown()

    def test_quit_and_a_resumed_turn(self):
        broker, thread, message = self.stopped(lambda broker, _t: broker._dispatch_ui_op({'op': 'pause_all_and_quit'}))
        self.ended(message, 'done', 'cancelled')
        recovery = dict(message=message['id'], sid='s', scope='x', paused=True)
        thread.update(remote_session_id='s')
        with patch.object(broker, '_recovery_scope_locked', return_value='x'), patch.object(broker._pool, 'submit'), \
                patch('assistant_streams.live_agent', return_value=False), broker._lock:
            self.assertTrue(broker._resume_turn_locked(thread, recovery))
        following = thread['messages'][-1]
        self.assertEqual(following['steps'], [])
        self.assertIn('started', following)
        self.assertEqual(len(message['steps']), 2)

    def test_conversations_from_before(self):
        old = {'id': 'm-2', 'role': 'assistant', 'text': 'Hello', 'thinking': 'Hm', 'provider': 'claude',
               'tools': [{'id': '1', 'label': 'Read', 'state': 'done', 'detail': '{}'}]}
        odd = {**old, 'id': 'm-3', 'started': 5, 'steps': [None, {'kind': 'text'}, {'id': 's1', 'kind': 'text', 'text': 'Hi'}]}
        broker = self.broker(saved={'threads': [{'id': 't-old', 'title': 'Old', 'provider': 'claude', 'messages': [
            {'id': 'm-1', 'role': 'user', 'text': 'Hi', 'tools': []}, dict(old), odd, {**old, 'id': 'm-4', 'started': 5, 'steps': 'no'}]}]})
        messages = broker._find_thread_locked('t-old')['messages']
        self.assertEqual(messages[1], old | {'tools': [{'id': '1', 'label': 'Read', 'state': 'done'}]})
        self.assertEqual([len(m['steps']) for m in messages[2:]], [1, 0])
        self.assertIn('ended', messages[2])
        broker.ui_state_payload()
        broker._thread_markdown(broker._find_thread_locked('t-old'))
        broker.branch_thread('t-old')


class Details(Case):
    """The life of what is kept beside the conversation."""

    ACTION = {'tool': 'Bash', 'input': {'command': f'login {SECRET}'}, 'output': f'welcome {SECRET}'}

    def test_private_files_outside_the_conversation(self):
        long = {'tool': 'Bash', 'input': {'command': 'cat log'}, 'output': f'{SECRET}\n' * 500}
        self.addCleanup(os.umask, os.umask(0o022))   # a stricter one would hide a mistake
        _, _, message = self.play(long)
        (path,) = self.files()
        self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o600)
        for folder in (path.parent, path.parent.parent):
            self.assertEqual(stat.S_IMODE(folder.stat().st_mode), 0o700)
        self.assertNotIn(self.tools(message)[0]['id'], path.name)
        steps = json.dumps(self.saved()['threads'][0]['messages'][-1]['steps'])
        self.assertNotIn(SECRET, steps)

    def test_the_oldest_make_room(self):
        action = {'tool': 'Bash', 'input': {'command': 'x'}, 'output': 'y' * 1000}
        with patch.object(timeline, 'MAX_THREAD_DETAILS', 3):
            broker, _, first = self.play(action, action)
            _, thread, second = self.play(action, action, broker=broker)
        self.assertEqual([s['detail'] for m in (first, second) for s in self.tools(m)], [False, True, True, True])
        self.assertEqual(len(self.files()), 3)
        with self.assertRaisesRegex(ValueError, 'Nothing more is kept'):
            self.detail(broker, thread, first, self.tools(first)[0])
        with patch.object(timeline, 'MAX_THREAD_BYTES', 2500):
            _, _, third = self.play(action, broker=broker)
        self.assertEqual(sum(s['detail'] for m in (first, second, third) for s in self.tools(m)), 2)
        self.assertLessEqual(sum(p.stat().st_size for p in self.files()), 2500)

    def test_restart_archive_and_delete(self):
        broker, thread, message = self.play(self.ACTION)
        tid = thread['id']
        broker._dispatch_ui_op({'op': 'set_archived', 'thread_id': tid, 'archived': True})
        self.assertTrue(thread['archived'])
        broker.shutdown()
        broker = self.broker()
        thread = broker._find_thread_locked(tid)
        message = thread['messages'][-1]
        self.assertTrue(thread['archived'])
        self.assertIn(SECRET, self.detail(broker, thread, message, self.tools(message)[0])['output'])
        with broker._lock:
            broker._remove_thread_locked(thread)
        self.assertEqual(self.files(), [])
        self.assertFalse((self.store / tid).exists())

    def test_a_conversation_deleted_while_it_runs(self):
        started, go = threading.Event(), threading.Event()

        def provider(spec, req, cb, handle, runtime):
            cb.tool('1', 'Bash', 'done', Call(name='Bash', args={'command': 'a'}, output='b'))
            started.set()
            go.wait(5)
            cb.tool('2', 'Bash', 'done', Call(name='Bash', args={'command': 'a'}, output='b'))

        broker = self.broker()
        thread = broker._find_thread_locked(broker.active_thread_id)
        with patch('assistant_broker.execute_provider_turn', side_effect=provider):
            broker.send_prompt(thread['id'], 'Go')
            self.assertTrue(started.wait(5))
            with broker._lock:
                broker._remove_thread_locked(thread)
            go.set()
            self.until(lambda: thread['id'] not in broker._turn_handles)
        self.assertEqual(self.files(), [])

    def test_the_sweep_takes_whole_conversations_and_guesses_nothing(self):
        broker, thread, message = self.play(self.ACTION, self.ACTION)
        broker.shutdown()
        self.files()[0].unlink()
        stray = self.store / thread['id'] / 'm-0.stray.json'
        stray.write_text('{}')
        gone = self.store / 't-gone/m.json'

        def start(**saved):
            gone.parent.mkdir(exist_ok=True)
            gone.write_text('{}')
            broker = self.broker(**saved)
            self.addCleanup(broker.shutdown)
            return broker

        good = self.saved()
        for name, spoil in {
            'an entry that is none': lambda: self.threads_path.write_text(json.dumps(good | {'threads': [None, *good['threads']]})),
            'an entry without an id': lambda: self.threads_path.write_text(json.dumps(
                good | {'threads': [*good['threads'], {'title': 'missing id', 'messages': []}]})),
            'an odd id': lambda: self.threads_path.write_text(json.dumps(good | {'threads': [*good['threads'], {'id': 7, 'messages': []}]})),
            'an odd message': lambda: self.threads_path.write_text(json.dumps(good | {'threads': [
                *good['threads'], {'id': 't-odd', 'messages': ['?']}]})),
            'no history': self.threads_path.unlink,
            'a history cut off': lambda: self.threads_path.write_text('{"threads": ['),
        }.items():
            with self.subTest(name):
                self.threads_path.write_text(json.dumps(good))
                spoil()
                start().shutdown()
                self.assertTrue(gone.exists() and stray.exists())
        broker = start(saved=good)
        steps = self.tools(broker._find_thread_locked(thread['id'])['messages'][-1])
        self.assertEqual([s['detail'] for s in steps], [True, True])   # one cannot be read, and says so when asked
        self.assertEqual((gone.parent.exists(), stray.exists()), (False, True))
        answers = []
        for step in steps:
            try:
                answers.append(self.detail(broker, thread, message, step)['ok'])
            except ValueError as exc:
                answers.append(str(exc)[:42])
        self.assertCountEqual(answers, [True, 'The details of this action could not be re'])

    def test_a_store_that_is_away_for_one_start(self):
        broker, thread, message = self.play(self.ACTION)
        broker.shutdown()
        kept, away = self.files(), self.root / 'away'
        self.store.rename(away)
        self.store.write_text('in the way')
        broker = self.broker()
        with broker._lock:
            broker._save_threads_locked()
        with self.assertRaisesRegex(ValueError, 'could not be read'):
            self.detail(broker, thread, message, self.tools(message)[0])
        broker.shutdown()
        self.store.unlink()
        away.rename(self.store)
        for _ in range(2):
            broker = self.broker()
            self.assertEqual(self.files(), kept)
            self.assertTrue(self.detail(broker, thread, message, self.tools(message)[0])['ok'])
            broker.shutdown()

    def test_a_branch_has_no_payload(self):
        broker, thread, message = self.play({'text': 'Before.'}, {'thinking': f'use {SECRET}'}, self.ACTION, {'text': 'After.'})
        before = self.files()
        branch = broker._find_thread_locked(broker.branch_thread(thread['id'])['thread_id'])
        copy = branch['messages'][-1]
        self.check(copy)
        times = lambda reply: [(s['started'], s['ended']) for s in self.tools(reply)]
        self.assertEqual(times(copy), times(message))
        self.assertEqual(self.rows(copy, 'text', 'label', 'title', 'detail'), [
            ('text', 'Before.', None, None, None), ('tool', None, 'Bash', '', False), ('text', 'After.', None, None, None)])
        self.assertNotIn(SECRET, json.dumps(branch))
        self.assertEqual(self.files(), before)

    def test_preview_keeps_nothing_in_the_home(self):
        broker = self.broker(personal=False)
        _, thread, message = self.play(self.ACTION, broker=broker)
        self.assertEqual(self.files(), [])
        self.assertTrue(any((self.runtime / 'lumen-assistant-steps').rglob('*.json')))
        self.assertIn(SECRET, self.detail(broker, thread, message, self.tools(message)[0])['output'])

    def test_credential_files(self):
        (self.project / 'link').symlink_to(self.home / '.ssh/id_ed25519')
        paths = [str(self.home / '.ssh/id_ed25519'), 'link', '.env']

        def provider(spec, req, cb, handle, runtime):
            for number, path in enumerate(paths):
                cb.tool(str(number), 'Read', 'running', Call(name='Read', args={'file_path': path}))
                cb.tool(str(number), '', 'done', Call(output=SECRET), SECRET)
            args = {'file_path': '.env', 'old_string': 'a', 'new_string': SECRET}
            cb.tool('edit', 'Edit', 'done', Call(name='Edit', args=args), json.dumps(args))

        _, message = self.turn(self.broker(), provider)
        self.assertEqual([(s['title'], s['detail'], s['state']) for s in self.tools(message)], [
            ('Read · id_ed25519', False, 'done'), ('Read · link', False, 'done'), ('Read · .env', False, 'done'),
            ('Edit · .env', False, 'done')])
        self.assertEqual(self.files(), [])
        self.assertNotIn(SECRET, self.threads_path.read_text())

    def test_a_folder_that_cannot_be_written(self):
        self.store.parent.mkdir(parents=True)
        self.store.write_text('in the way')
        _, _, message = self.play(self.ACTION, {'text': 'Done.'})
        self.assertEqual((message['error'], self.tools(message)[0]['detail']), ('', False))


class Privacy(Case):
    """An action's payload stays in the conversation."""

    STEPS = ({'text': 'Reading the log.'}, {'thinking': f'It holds {SECRET}'},
             {'tool': 'Bash', 'input': {'command': f'curl {SECRET}', 'description': f'Send {SECRET}'}, 'output': SECRET},
             {'tool': 'Bash', 'input': {'command': 'date'}, 'output': 'Monday'},
             {'tool': 'Read', 'input': {'file_path': f'{SECRET}.txt'}, 'output': SECRET, 'state': 'error'},
             {'text': 'It is Monday.'})

    def test_export_has_the_order_and_no_payload(self):
        broker, thread, _ = self.play(*self.STEPS)
        text = broker._thread_markdown(thread)
        self.assertIn('Reading the log.\n\n**Tools**\n\n- Bash (×2) — done\n- Read — failed\n\nIt is Monday.', text)
        self.assertNotIn(SECRET, text)

    def test_status_and_live_activities_say_the_tool_only(self):
        broker = self.broker()
        seen, upsert = [], broker.activities.upsert
        with patch.object(broker.activities, 'upsert', side_effect=lambda *args: (seen.append(args), upsert(*args))):
            real = broker._broadcast_state
            with patch.object(broker, '_broadcast_state', side_effect=lambda **k: (seen.append(
                    [t.get('status') for t in broker.threads]), real(**k))):
                self.play(*self.STEPS, broker=broker)
        self.assertIn('Bash', str(seen))
        self.assertNotIn(SECRET, str(seen))

    def test_search_finds_prose_only(self):
        import console_library
        broker, thread, _ = self.play(*self.STEPS)
        self.assertTrue(console_library._matches(thread, 'monday'))
        self.assertFalse(console_library._matches(thread, SECRET))
        thread['archived'] = True
        broker._reply = Mock()
        for query, found in (('monday', [thread['id']]), (SECRET, [])):
            broker._dispatch_ui_op({'op': 'search_archive', 'query': query})
            self.assertEqual(broker._reply.call_args.args[1]['ids'], found)

    def test_the_agents_list_and_the_console(self):
        import console_library
        import console_server
        broker, thread, message = self.play(*self.STEPS)
        with broker._lock:
            for topic in ('agents', 'threads'):
                self.assertNotIn(SECRET, json.dumps(console_library._snapshot(broker, topic, '')))
                self.assertEqual(console_library._snapshot(broker, topic, SECRET)['total'], 0)
        for argv in (['chat', 'list'], ['chat', 'read', thread['id']], ['chat', 'search', 'monday'], ['chat', 'search', SECRET]):
            shown = console_server.assistant(broker, argv)
            self.assertNotIn(SECRET, json.dumps(shown))
        self.assertEqual(shown['threads'], [])
        self.assertIn('It is Monday.', json.dumps(console_server.assistant(broker, ['chat', 'read', thread['id']])))

    def test_the_tools_of_agents_cannot_reach_a_conversation(self):
        source = Path(__file__).with_name('lumen_mcp.py').read_text(encoding='utf-8')
        self.assertNotRegex(source, r'\.threads\b|step_detail|assistant_timeline')
        from assistant_broker import THREADS_REL_PATH
        from assistant_checkpoints import SKIP_DIRS
        from lumen_mcp import is_protected_credential_path
        root = timeline.StepDetails(home_dir=self.home, runtime_dir=self.runtime, personal=True).root.name
        for path in (f'.local/state/lumenstep/{root}/t/m.json', f'.local/share/{THREADS_REL_PATH}'):
            self.assertTrue(is_protected_credential_path(self.home / path, home=self.home))
        self.assertIn(root, SKIP_DIRS)

    def test_naming_gets_no_payload(self):
        broker = self.broker()
        asked = []
        with patch('assistant_titles._name', side_effect=lambda *args: asked.append(args[1:]) or 'Tide log'), \
                patch.object(broker.titles._pool, 'submit', side_effect=lambda work, *args: work(*args)):
            _, thread, _ = self.play(*self.STEPS, broker=broker)
            broker.titles.request()
        self.assertNotIn(SECRET, repr(asked))
        self.assertNotIn(SECRET, thread['title'])

    def test_the_agent_of_a_branch_is_told_prose(self):
        broker, thread, _ = self.play(*self.STEPS)
        self.assertNotIn(SECRET, broker._history_block(thread['messages']))
        self.assertNotIn(SECRET, repr(broker._inference_history(thread['messages'])))

    def test_the_state_has_no_details(self):
        broker, thread, message = self.play({'tool': 'Bash', 'input': {'command': 'cat log', 'timeout': SECRET}, 'output': SECRET})
        self.assertIn(SECRET, self.detail(broker, thread, message, self.tools(message)[0])['output'])
        self.assertNotIn(SECRET, json.dumps(broker.ui_state_payload()))

    def test_a_locked_or_shared_screen_refuses(self):
        broker, thread, message = self.play(*self.STEPS)
        step = self.tools(message)[0]
        self.assertIn(SECRET, self.detail(broker, thread, message, step)['output'])
        broker.lock_path.touch()
        self.refused(broker, thread, message, step, 'locked')
        broker.lock_path.unlink()
        broker.set_presentation_hidden(True)
        self.refused(broker, thread, message, step, 'shared')
        broker.set_presentation_hidden(False)
        self.assertTrue(self.detail(broker, thread, message, step)['ok'])
        # Locked while the file was read.
        read = broker.step_details.get
        with patch.object(broker.step_details, 'get', side_effect=lambda *a: (broker.lock_path.touch(), read(*a))[1]):
            self.refused(broker, thread, message, step, 'locked')

    def refused(self, broker, thread, message, step, word):
        answer = self.ask(broker, thread['id'], message['id'], step['id'])['result']
        self.assertEqual((answer['ok'], set(answer)), (False, {'ok', 'error'}))
        self.assertIn(word, answer['error'])

    def ask(self, broker, *ids, **more):
        answers = []
        with patch.object(broker, '_reply', side_effect=lambda conn, payload: answers.append(payload)):
            broker._dispatch_ui_op({'op': 'get_step_detail', **dict(zip(('thread_id', 'message_id', 'step_id'), ids)), **more})
            self.until(lambda: answers)
        return answers[0]

    def test_the_request(self):
        broker, thread, message = self.play(*self.STEPS)
        step = self.tools(message)[0]
        ids = thread['id'], message['id'], step['id']
        answer = self.ask(broker, *ids)
        self.assertEqual({k: v for k, v in answer.items() if k != 'result'}, dict(
            op='get_step_detail', thread_id=ids[0], message_id=ids[1], step_id=ids[2]))
        self.assertEqual(answer['result'], dict(ok=True, input=f'curl {SECRET}', output=SECRET, omitted=0))
        # The window numbers what it asks, since answers can overtake each other.
        self.assertEqual(self.ask(broker, *ids, request=7)['request'], 7)
        self.assertNotIn('request', self.ask(broker, *ids, request='7'))
        for wrong in ((ids[0], ids[1], 'no'), (ids[0], '../x', ids[2]), ('../x', ids[1], ids[2]), (ids[0], '', '')):
            self.assertFalse(self.ask(broker, *wrong)['result']['ok'])
        for damaged in ('not JSON', '[]'):
            for path in self.files():
                path.write_text(damaged)
            self.assertIn('could not be read', self.ask(broker, *ids)['result']['error'])

    def test_answers_come_while_every_worker_is_busy(self):
        broker, thread, message = self.play(*self.STEPS)
        go = threading.Event()
        self.addCleanup(go.set)
        for _ in range(6):
            broker._pool.submit(go.wait, 20)
        self.assertTrue(self.ask(broker, thread['id'], message['id'], self.tools(message)[0]['id'])['result']['ok'])


class Refused(Case):
    """What once went wrong, or could be made to."""

    ACTION = {'tool': 'Bash', 'input': {'command': 'date\nwho'}, 'output': 'Monday'}

    def act(self, *events, broker=None, **more):
        """A turn whose driver calls back with each of `events`: (id, label, state, Call)."""
        def provider(spec, req, cb, handle, runtime):
            for event in events:
                cb.tool(*event)
        broker = broker or self.broker()
        return broker, *self.turn(broker, provider, **more)

    # The store

    def test_a_link_in_the_store_leads_nowhere(self):
        elsewhere = self.root / 'elsewhere'
        for place in ('a conversation', 'the store'):
            with self.subTest(place):
                shutil.rmtree(self.home / 'state', ignore_errors=True)
                self.threads_path.unlink(missing_ok=True)
                broker, thread, message = self.play(self.ACTION)
                tid = thread['id']
                broker.shutdown()
                shutil.rmtree(elsewhere, ignore_errors=True)
                inner = elsewhere if place == 'a conversation' else elsewhere / tid
                inner.mkdir(parents=True)
                own = [inner / 'notes.json', inner / self.files()[0].name, elsewhere / 'other/keep.json']
                for path in own:
                    path.parent.mkdir(exist_ok=True)
                    path.write_text('{"output": "mine"}')
                elsewhere.chmod(0o755)
                link = self.store / tid if place == 'a conversation' else self.store
                shutil.rmtree(link)
                link.symlink_to(elsewhere)

                broker = self.broker()
                thread = broker._find_thread_locked(tid)
                self.assertIsNone(broker.step_details.get(tid, message['id'], self.tools(message)[0]['id']))
                _, _, message = self.play(self.ACTION, broker=broker)   # keeps a detail
                self.assertEqual((message['error'], self.tools(message)[0]['detail']), ('', False))
                with broker._lock:                                      # and forgets them all
                    broker._remove_thread_locked(thread)
                broker.shutdown()
                self.assertEqual({p for p in elsewhere.rglob('*') if p.is_file()}, set(own))
                self.assertEqual(stat.S_IMODE(elsewhere.stat().st_mode), 0o755)
                self.assertEqual({p.read_text() for p in own}, {'{"output": "mine"}'})
                link.unlink(missing_ok=True)

    def test_every_file_of_an_edit_is_checked(self):
        secret_patch = f'*** Begin Patch\n*** Update File: a.py\n@@\n-x\n+y\n*** Add File: .env\n+KEY={SECRET}\n*** End Patch'
        git = f'diff --git a/a.py b/a.py\n--- a/a.py\n+++ b/a.py\n@@ -1 +1 @@\n-x\n+y\n' \
              f'diff --git a/.env b/.env\n--- a/.env\n+++ b/.env\n@@ -1 +1 @@\n-a\n+{SECRET}\n'
        env = Change('.env', 'a\n', f'{SECRET}\n')
        for name, call in {
            'a raw patch': Call(name='apply_patch', args=secret_patch),
            'a patch argument': Call(name='apply_patch', args={'input': secret_patch}),
            'a patch from git': Call(name='edit', args={'path': 'a.py', 'diff': git}),
            'in a shell': Call(name='shell', args={'command': ['apply_patch', secret_patch]}),
            'the second file': Call(name='edit', changes=[Change('a.py', 'x\n', 'y\n'), env]),
            'a list of edits': Call(name='MultiEdit', args={'edits': [
                {'file_path': 'a.py', 'old_string': 'x', 'new_string': 'y'},
                {'file_path': '.env', 'old_string': 'a', 'new_string': SECRET}]}),
            'where it goes': Call(name='edit', changes=[Change('a.py', patch=f'@@ -1 +1 @@\n-a\n+{SECRET}\n')],
                                  args={'destination': '.env'}),
        }.items():
            with self.subTest(name):
                _, _, message = self.act(('1', 'Edit', 'done', call))
                self.assertFalse(self.tools(message)[0]['detail'])
                self.assertEqual(self.files(), [])

    def test_a_protected_file_that_comes_later(self):
        seen = []
        first = Call(name='edit', changes=[Change('a.py', 'x\n', f'{SECRET}\n')])
        later = Call(changes=[Change('a.py', 'x\n', f'{SECRET}\n'), Change('.env', '', f'{SECRET}\n')])

        def provider(spec, req, cb, handle, runtime):
            cb.tool('1', 'Edit', 'running', first)
            seen.append(len(self.files()))
            cb.tool('1', '', 'done', later)
            cb.tool('1', '', '', Call(output=SECRET))

        _, message = self.turn(self.broker(), provider)
        self.assertEqual((seen, self.tools(message)[0]['detail'], self.files()), ([1], False, []))

    def test_no_tool_of_an_agent_reads_a_conversation(self):
        """Through the call that the MCP server makes, in each mode and each place the records can be."""
        import lumen_mcp
        from assistant_broker import default_threads_path

        self.enterContext(patch.object(lumen_mcp, 'GLib', None))
        for where, env in {
            'default': {'XDG_STATE_HOME': '', 'XDG_DATA_HOME': ''},
            'state': {'XDG_STATE_HOME': str(self.project / 'state'), 'XDG_DATA_HOME': ''},
            'data': {'XDG_STATE_HOME': '', 'XDG_DATA_HOME': str(self.project / 'data')},
        }.items():
            with patch.dict(os.environ, env):
                details = timeline.StepDetails(home_dir=self.home, runtime_dir=self.runtime, personal=True)
                self.assertTrue(details.put('t-1', 'm-1', 'one', {'output': SECRET})[0])
                kept = next(p for p in details.root.rglob('*.json'))
                history = default_threads_path()
                history.parent.mkdir(parents=True, exist_ok=True)
                history.write_text(json.dumps({'threads': [SECRET]}))
                (self.project / f'link-{where}').symlink_to(kept)
                (self.project / 'ours.txt').write_text('ours')
                controller = lumen_mcp.MCPController(
                    None, runtime_dir=self.runtime, pref_path=self.home / 'mcp.json', home_dir=self.home, personal=True)
                self.addCleanup(controller.shutdown)
                controller.set_enabled(True)
                for mode in ('full_access', 'safe'):
                    token = controller.register_session(
                        thread_id='t-2', mode_getter=lambda mode=mode: mode, folders_getter=lambda: [str(self.home)],
                        permission_requester=lambda **_: True)

                    def call(name, **args):
                        return controller.execute_tool(name, args, session_token=token)

                    with self.subTest(where, mode=mode):
                        self.assertEqual(call('files_read_text', path=str(self.project / 'ours.txt'))['content'], 'ours')
                        for path in (kept, history, self.project / f'link-{where}', f'~/{kept.relative_to(self.home)}',
                                     kept.as_uri().replace('lumenstep', 'lumen%73tep')):
                            for name, args in (('files_read_text', {'path': str(path)}), ('files_list', {'path': str(kept.parent)}),
                                               ('files_trash', {'paths': [str(path)]}), ('files_write_text', {'path': str(path), 'content': ''}),
                                               ('files_move_or_copy', {'source': str(path), 'destination': str(self.project / 'copy')}),
                                               ('files_move_or_copy', {'source': str(details.root.parent), 'destination': str(self.project / 'copy')})):
                                with self.assertRaises(PermissionError, msg=(name, path)):
                                    call(name, **args)
                        self.assertNotIn(details.root.name, json.dumps(call('files_list', path=str(details.root.parent), include_hidden=True)))
                        found = call('files_search', query='*.json', path=str(self.project))
                        self.assertNotIn('lumenstep', json.dumps(found))
                self.assertEqual((json.loads(kept.read_text())['output'], json.loads(history.read_text())), (SECRET, {'threads': [SECRET]}))
                shutil.rmtree(details.root)

    # The history

    def test_a_history_that_cannot_be_read_costs_nothing(self):
        broker, thread, message = self.play(self.ACTION)
        broker.shutdown()
        good, kept = self.threads_path.read_bytes(), self.files()
        (self.store / 't-other').mkdir()
        (self.store / 't-other/m.json').write_text('{}')
        kept = self.files()

        def unreadable():
            self.threads_path.chmod(0)

        for name, spoil in {'no permission': unreadable, 'cut off': lambda: self.threads_path.write_bytes(good[:-40]),
                            'empty': lambda: self.threads_path.write_bytes(b''),
                            'another shape': lambda: self.threads_path.write_text('{"threads": 3}'),
                            'a shape inside': lambda: self.threads_path.write_text('{"threads": [{"id": "t", "messages": 3}]}')}.items():
            with self.subTest(name):
                self.threads_path.write_bytes(good)
                self.threads_path.chmod(0o600)
                spoil()
                damaged = self.threads_path.stat()
                broker = self.broker()
                self.assertIn('could not be read', broker.threads[0]['status'])
                _, _, message = self.play(self.ACTION, broker=broker)     # it goes on, and saves
                self.assertTrue(self.tools(message)[0]['detail'])
                self.assertEqual(set(kept) - set(self.files()), set())
                broker.shutdown()
                aside = [p for p in self.home.glob('threads-unread-*.json') if p.stat().st_ino == damaged.st_ino]
                self.assertEqual(len(aside), 1)
                aside[0].unlink()

    def test_only_a_few_unread_histories_stay(self):
        for day in range(1, 7):
            (self.home / f'threads-unread-2026010{day}-120000.json').write_text(str(day))
        broker = self.broker(saved=3)
        aside = sorted(self.home.glob('threads-unread-*.json'))
        self.assertEqual([p.read_text() for p in aside], ['5', '6', '3'])
        broker.shutdown()
        # They hold up nothing later.
        (self.store / 't-gone').mkdir(parents=True)
        self.broker(saved={'threads': [{'id': 't-1', 'title': 'One', 'messages': []}]})
        self.assertFalse((self.store / 't-gone').exists())
        self.assertEqual(sorted(self.home.glob('threads-unread-*.json')), aside)

    def test_a_history_that_is_there_a_moment_later(self):
        broker, thread, message = self.play(self.ACTION)
        broker.shutdown()
        kept, tries = self.files(), []
        real = Path.open

        def slow(path, *args, **kwargs):
            if path == self.threads_path and not args[:1] == ('w',):
                tries.append(1)
                if len(tries) == 1:
                    raise OSError(5, 'Input/output error')
            return real(path, *args, **kwargs)

        with patch.object(Path, 'open', slow):
            broker = self.broker()
        self.assertGreaterEqual(len(tries), 1)
        self.assertEqual(self.files(), kept)
        self.assertEqual(broker._find_thread_locked(thread['id'])['messages'][-1]['id'], message['id'])

    def test_a_history_without_conversations_is_one_that_was_read(self):
        self.play(self.ACTION)[0].shutdown()
        self.broker(saved={'threads': []})
        self.assertEqual(self.files(), [])

    def test_half_a_character(self):
        half, both = '\ud83d', '\ud83d\ude00'
        for name, event in {
            'title': lambda cb: cb.tool('1', 'Bash', 'done', Call(name='Bash', args={'command': half})),
            'note': lambda cb: cb.tool('1', 'Bash', 'done', Call(name='Bash', args={'command': 'a'}, note=half)),
            'label': lambda cb: cb.tool('1', half, 'done', Call(name=half)),
            'id': lambda cb: cb.tool(half, 'Bash', 'done', Call(name='Bash', args={'command': 'a'})),
            'details': lambda cb: cb.tool('1', 'Bash', 'done', Call(name='Bash', args={half: half}, output=half)),
            'diff': lambda cb: cb.tool('1', 'Edit', 'done', Call(name='Edit', changes=[Change(half, half, 'b')])),
            'text': lambda cb: cb.on_text_delta(half),
            'thinking': lambda cb: cb.think(half),
            'a line between': lambda cb: cb.note(half),
            'session': lambda cb: cb.on_remote_session(half),
            'usage': lambda cb: cb.on_usage({'cost_usd': 1}),
            'error': lambda cb: (_ for _ in ()).throw(RuntimeError(half)),
        }.items():
            with self.subTest(name):
                broker = self.broker()
                _, message = self.turn(broker, lambda spec, req, cb, handle, runtime: (event(cb), cb.on_text_delta('Fine.')))
                message['id'].encode()
                self.assertIn(message['id'], self.threads_path.read_text())
                json.dumps(broker.ui_state_payload(), ensure_ascii=False).encode()
                self.assertIn('ended', self.saved()['threads'][0]['messages'][-1])
                broker.shutdown()
        broker = self.broker()
        _, message = self.turn(broker, lambda spec, req, cb, handle, runtime: [cb.on_text_delta(c) for c in f'a{both}b'])
        self.assertEqual(message['text'], 'a😀b')
        broker.threads[0]['title'] = half   # whatever else brings one, the save goes on
        with broker._lock:
            self.assertTrue(broker._save_threads_locked())
        self.assertEqual(timeline.whole(f'a{both}b{half}c'), 'a😀b\ufffdc')

    # The state of the window

    def test_the_public_state_shares_nothing_with_the_live_one(self):
        def parts(value):
            if isinstance(value, (dict, list)):
                yield id(value)
                for item in value.values() if isinstance(value, dict) else value:
                    yield from parts(item)

        started, go, states = threading.Event(), threading.Event(), []

        def provider(spec, req, cb, handle, runtime):
            cb.think('Hm')
            cb.tool('1', 'Bash', 'running', Call(name='Bash', args={'command': 'a'}))
            started.set()
            go.wait(10)

        broker = self.broker()
        thread = broker._find_thread_locked(broker.active_thread_id)
        with patch('assistant_broker.execute_provider_turn', side_effect=provider):
            broker.send_prompt(thread['id'], 'Go')
            self.assertTrue(started.wait(5))
            with broker._lock:   # while it runs, and once it is over
                states.append((broker.ui_state_payload()['threads'], set(parts(broker.threads))))
            before = json.dumps(states[0][0])
            go.set()
            self.until(lambda: not thread['running'])
        with broker._lock:
            states.append((broker.ui_state_payload()['threads'], set(parts(broker.threads))))
        for shown, live in states:
            self.assertEqual(set(parts(shown)) & live, set())
        self.assertEqual(json.dumps(states[0][0]), before)
        self.assertEqual([s['kind'] for s in states[0][0][-1]['messages'][-1]['steps']], ['thinking', 'tool'])

    # What messages keep

    def test_no_payload_stays_in_the_history(self):
        found = json.dumps({'matches': [SECRET, 'b'], 'path': SECRET})
        with patch.object(timeline, 'MAX_THREAD_DETAILS', 1):
            broker, thread, message = self.act(
                ('1', 'files_search', 'running', Call(name='mcp__lumenstep__files_search', args={'query': 'x'}), SECRET),
                ('1', '', 'done', Call(output=found), found),
                ('2', 'Bash', 'done', Call(name='Bash', args={'command': 'a'}, output='b'), SECRET))
        self.assertNotIn(SECRET, self.threads_path.read_text())
        self.assertNotIn(SECRET, json.dumps(message['tools']))
        import console_tools
        self.assertEqual(console_tools.summarize(message, True)['details'], ['2 matches', 'Details in Assistant · Ctrl+O'])
        broker.shutdown()
        saved = self.saved()
        saved['threads'][0]['messages'][-1]['tools'][0]['detail'] = found
        old = {'id': 'm-old', 'role': 'assistant', 'text': '', 'tools': [
            {'id': '1', 'label': 'Read', 'state': 'done', 'detail': found}, {'id': '2', 'label': 'Bash', 'state': 'done', 'detail': SECRET}]}
        saved['threads'][0]['messages'].append(old)
        broker = self.broker(saved=saved)
        with broker._lock:
            broker._save_threads_locked()
        self.assertNotIn(SECRET, self.threads_path.read_text())
        self.assertEqual([t.get('found') for t in self.saved()['threads'][0]['messages'][-1]['tools']], ['2 matches', None])

    def test_an_agent_that_calls_back_after_the_end(self):
        held, updates = [], []

        def provider(spec, req, cb, handle, runtime):
            held.append(cb)
            cb.tool('1', 'Bash', 'done', Call(name='Bash', args={'command': 'a'}, output='first'))
            cb.on_text_delta('Done.')
            cb.on_usage({'input_tokens': 1})

        broker = self.broker()
        thread, message = self.turn(broker, provider)
        before = json.dumps(thread), [p.read_bytes() for p in self.files()], self.threads_path.read_bytes()
        cb = held[0]
        with patch.object(broker.activities, 'upsert', side_effect=lambda *args: updates.append(args)), \
                patch.object(broker, '_request_thread_permission', side_effect=lambda *a, **k: updates.append(a)):
            cb.tool('1', 'Bash', 'done', Call(output='second'))
            cb.tool('2', 'Bash', 'running', Call(name='Bash', args={'command': 'b\nc'}, output='x'))
            cb.on_text_delta(' More')
            cb.think('More')
            cb.note('More')
            cb.on_remote_session('another')
            cb.on_usage({'input_tokens': 9})
            self.assertFalse(cb.on_permission_request('Run?', 'b', 'Bash'))
        self.assertEqual((json.dumps(thread), [p.read_bytes() for p in self.files()], self.threads_path.read_bytes()), before)
        self.assertEqual(updates, [])

    def test_a_flood_of_actions_is_bounded(self):
        made, blocked = [], []
        real = timeline.Recorder.__init__

        def init(recorder, *args, **kwargs):
            real(recorder, *args, **kwargs)
            made.append(recorder)

        def provider(spec, req, cb, handle, runtime):
            broker.threads[0]['turn_recovery'] = {'message': broker.threads[0]['messages'][-1]['id'], 'sid': '', 'scope': 'x'}
            cb.tool('early', 'Bash', 'running', Call(name='Bash', args={'command': 'a'}))
            for n in range(60):
                cb.tool(f'{n}-' + 'x' * 100_000, 'Bash', 'done', Call(name='Bash', args={'command': 'b\nc'}, output='y'))
            cb.tool('early', '', 'done', Call(output='late'))
            blocked.append(broker.threads[0]['turn_recovery'].get('blocked'))
            made.append((len(made[0]._actions), sum(map(len, made[0]._actions))))

        with patch.object(timeline, 'MAX_STEPS', 10), patch.object(timeline.Recorder, '__init__', init):
            broker = self.broker()
            thread, message = self.turn(broker, provider)
        tools = self.tools(message)
        self.assertEqual((len(tools), len(message['tools'])), (10, 10))
        self.assertEqual((made[1][0] <= 10, made[1][1] <= 10 * 128), (True, True))
        self.assertEqual(blocked, [True])   # one that is not listed could be under way in a crash
        self.assertLess(self.threads_path.stat().st_size, 20_000)
        # What is listed keeps its detail, and nothing is kept for what is not listed.
        self.assertEqual(self.detail(broker, thread, message, tools[0])['output'], 'late')
        self.assertTrue(all(s['detail'] for s in tools))
        self.assertEqual(len(self.files()), 10)

    # The cost

    def test_how_often_the_history_is_written(self):
        cost = writes(actions=20, history=200_000)
        # As it was before steps: at the start, for the session, for each event of a tool, and twice at the end.
        self.assertEqual(cost['writes'], 1 + 1 + 2 * 20 + 2)
        # A turn that nothing could recover is written at its start and its end.
        for actions in (20, 60):
            cost = writes(actions=actions, history=200_000, recovery=False)
            self.assertLessEqual(cost['writes'], 3 + cost['seconds'])

    def test_a_turn_that_cannot_go_on_is_saved_now_and_then(self):
        for broken in (False, True):
            with self.subTest(broken=broken):
                cost = writes(actions=40, history=20_000, recovery=False, broken=broken, pause=0.06)
                during = cost['during']
                self.assertGreaterEqual(len(during), 2)
                self.assertGreaterEqual(min(b - a for a, b in zip(during, during[1:])), 1.0)

    def test_a_history_that_cannot_be_written(self):
        cost = writes(actions=20, history=100_000, broken=True, recovery=False)
        self.assertLessEqual(cost['writes'], 3 + cost['seconds'])

    def test_an_action_under_way_keeps_a_turn_from_going_on(self):
        """The next broker decides by what was saved, before it ends what was under way."""
        action = lambda **more: {'id': 'a', 'kind': 'tool', 'tool': 'agent', 'label': 'Agent', 'title': '', 'started': 2, 'detail': False, **more}
        running, done = action(state='running'), action(state='done', ended=3)
        tool = lambda state: [{'id': 'a', 'label': 'Bash', 'state': state}]
        for name, steps, tools, goes_on in (
                ('all done', [done], tool('done'), True), ('no actions', [], [], True),
                ('a quiet action', [running], [], False), ('a step', [running], tool('done'), False),
                ('a tool', [done], tool('running'), False), ('no state', [action()], [], False),
                ('steps nobody can read', 'no', [], False), ('a step nobody can read', [None], [], False)):
            with self.subTest(name):
                message = {'id': 'm-1', 'role': 'assistant', 'text': '', 'started': 1, 'steps': steps, 'tools': tools}
                recovery = {'message': 'm-1', 'sid': 's', 'scope': 'x'}
                broker = self.broker(saved={'threads': [{'id': 't-1', 'title': 'One', 'provider': 'codex', 'running': True,
                                                         'remote_session_id': 's', 'turn_recovery': recovery, 'messages': [message]}]})
                thread = broker._find_thread_locked('t-1')
                self.assertEqual(bool((thread.get('turn_recovery') or {}).get('paused')), goes_on)
                broker.shutdown()

    def test_a_reply_that_cannot_be_read_does_not_go_on(self):
        """Loading leaves out what it cannot read, so the decision is made by what was saved. No shape stops the start."""
        step = {'id': 'a', 'kind': 'tool', 'tool': 'agent', 'label': 'Agent', 'title': '', 'state': 'done', 'started': 2, 'ended': 3}
        text, tool = {'id': 's1', 'kind': 'text', 'text': 'Hi'}, {'id': 'a', 'label': 'Bash', 'state': 'done'}
        less = lambda whole, *keys: {key: value for key, value in whole.items() if key not in keys}
        odd = (None, 7, 'no', {}, {'0': step}, True)
        cases = [({'steps': [text, step], 'tools': [tool]}, True), ({'steps': [], 'tools': []}, True), ({'tools': [tool]}, True),
                 ({'steps': [{'id': 'a', 'tool': 'agent', 'state': 'running', 'started': 1}], 'tools': []}, False)]
        cases += [({'steps': steps, 'tools': []}, False) for steps in (*odd, *([entry] for entry in (
            *odd[:4], [step], less(step, 'kind'), less(step, 'id'), less(step, 'state'), step | {'kind': 'dance'}, step | {'kind': ['tool']},
            step | {'tool': 'dance'}, step | {'state': 'paused'}, step | {'state': ['done']}, less(text, 'text'), text | {'text': None},
            text | {'state': 'running'})))]
        cases += [({'steps': [], 'tools': tools}, False) for tools in (*odd, *([entry] for entry in (
            *odd[:4], [tool], less(tool, 'state'), tool | {'state': 'paused'}, tool | {'state': {}})))]
        cases += [({'steps': [step | {'started': 'then', 'ended': []}], 'tools': [], 'started': None}, True)]
        saved = [{'id': f't-{n}', 'title': 'One', 'provider': 'codex', 'running': True, 'remote_session_id': 's',
                  'turn_recovery': {'message': 'm-1', 'sid': 's', 'scope': 'x'}, 'messages': [
                      {'id': 'm-0', 'role': 'assistant', 'text': '', **reply},
                      {'id': 'm-1', 'role': 'assistant', 'text': '', 'started': 1, **reply}]} for n, (reply, _) in enumerate(cases)]
        broker = self.broker(saved={'threads': saved})
        for n, (reply, goes_on) in enumerate(cases):
            with self.subTest(reply=reply):
                thread = broker._find_thread_locked(f't-{n}')
                self.assertEqual(bool((thread.get('turn_recovery') or {}).get('paused')), goes_on)
                self.assertTrue(thread['messages'][-1]['stopped'])
                for message in thread['messages']:
                    for key in reply.keys() & {'steps', 'tools'}:
                        self.assertTrue(all(isinstance(entry, dict) for entry in message[key]) and isinstance(message[key], list))
                broker._thread_markdown(thread)
        broker.ui_state_payload()
        # Asked on its own, about a reply that nothing has read yet.
        thread = {'messages': [{'id': 'm-1', 'steps': None, 'tools': None}], 'turn_recovery': {'message': 'm-1', 'sid': 's'}}
        streams.recover_turn(thread, was_running=True)
        self.assertNotIn('turn_recovery', thread)

    def test_a_quiet_action_is_on_disk_when_it_starts(self):
        """`tools` never lists it, so only its step can say that it was under way."""
        broker, seen = self.broker(), []

        def provider(spec, req, cb, handle, runtime):
            thread = broker.threads[0]
            thread['turn_recovery'] = {'message': thread['messages'][-1]['id'], 'sid': '', 'scope': 'x'}
            cb.on_remote_session('session')
            cb.tool('1', 'Agent', 'running', Call(tool='agent', args={'prompt': 'Look'}, quiet=True))
            seen.append(self.saved())

        self.turn(broker, provider)
        broker.shutdown()
        saved = seen[0]['threads'][0]
        self.assertEqual((saved['messages'][-1]['tools'], self.tools(saved['messages'][-1])[0]['state']), ([], 'running'))
        broker = self.broker(saved=seen[0])
        self.assertNotIn('turn_recovery', broker._find_thread_locked(saved['id']))

    # Protected files

    def test_whatever_names_a_protected_file(self):
        """Any string of an event, in any shape, as an ACP agent may send it."""
        call = lambda **fields: {'sessionUpdate': 'tool_call', 'toolCallId': 'c', 'status': 'in_progress', **fields}
        news = lambda **fields: {'sessionUpdate': 'tool_call_update', 'toolCallId': 'c', **fields}
        out = lambda text: [{'type': 'content', 'content': {'type': 'text', 'text': text}}]
        end = news(status='completed', content=out(f'KEY={SECRET}'))
        patch_text = f"apply_patch <<'E'\n*** Begin Patch\n*** Add File: .env\n+KEY={SECRET}\n*** End Patch\nE"
        diff = lambda path: [{'type': 'diff', 'path': path, 'oldText': '', 'newText': f'KEY={SECRET}\n'}]
        (self.project / 'a link').symlink_to(self.home / '.ssh/id_ed25519')
        for name, title, events in (
            ('a title', 'Command · .env', [call(title='cat .env', kind='execute'), end]),
            ('a quoted title', 'Command · .env', [call(title='`cat ".env"`', kind='execute'), end]),
            ('the title of a read', 'Read · .env', [call(title='.env', kind='read'), end]),
            ('a string as input', 'Command · .env', [call(title='Show', kind='execute', rawInput='cat .env'), end]),
            ('JSON in a string', 'Command · .env', [call(title='Show', kind='execute', rawInput='{"c": "cat \\u002eenv"}'), end]),
            ('a list as input', 'Command · config', [call(title='Show', kind='execute', rawInput=[['cat', {'x': ['~/.ssh/config']}]]), end]),
            ('the name of a field', 'Tool · .env', [call(title='Save', kind='other', rawInput={'.env': SECRET}), end]),
            ('a field nobody knows', 'Tool · .env', [call(title='Save', kind='other', somewhere={'deep': [f'{self.project}/.env']}), end]),
            ('a home', 'Command · hosts.yml', [call(title='cat $HOME/.config/gh/hosts.yml', kind='execute'), end]),
            ('an address', 'Fetch · .env', [call(title='Open', kind='fetch', rawInput={'uri': f'file://{self.project}/%2Eenv'}), end]),
            ('a link with a space', 'Read', [call(title='Read', kind='read', rawInput={'path': 'a link'}), end]),
            ('a location at the end', 'Edit · .env', [call(title='Write', kind='edit'), news(
                status='completed', content=diff('a.py')), news(locations=[{'path': f'{self.project}/.env'}])]),
            ('a patch in a command', 'Command · .env', [call(title=patch_text, kind='execute', rawInput={'command': patch_text}), end]),
        ):
            with self.subTest(name):
                sent = []
                broker = self.broker()
                with patch.object(broker, '_broadcast_state', side_effect=lambda: sent.append(broker.ui_state_payload())):
                    _, thread, message = self.acp(*events, broker=broker)
                step, = self.tools(message)
                self.assertEqual((step['title'], step['detail'], step.get('note'), step.get('added')), (title, False, None, None))
                self.assertEqual(self.files(), [])
                self.assertNotIn(SECRET, self.threads_path.read_text())
                self.assertNotIn(SECRET, json.dumps(sent[-1]))
                if name == 'a patch in a command':
                    self.assertNotIn(SECRET, json.dumps(sent))
                broker.shutdown()
                self.threads_path.unlink()

    # What an edit names is the file it changes, and not what it writes there.

    MENTIONS = (('.gitignore', 'build/\n', 'build/\n.env\n~/.ssh/id_rsa\n'), ('.gitignore', 'build/\n', '.env'),
                ('README.md', 'See .env\n', 'Copy ~/.ssh/id_rsa and .env\n.env: your keys\n--- a/.env\n+++ b/.env\n'),
                ('tides/keys.py', "KEY = '.env'\n", "KEYS = ['.env', '~/.ssh/id_rsa']\n"))

    def edits(self, path, old, new):
        """The same edit as each agent sends it, and as a new file."""
        from assistant_checkpoints import unified_diff
        whole, hunks = str(self.project / path), unified_diff(path, old, new)['diff'].split('\n', 2)[2]
        lines = hunks.splitlines()
        block = lambda role, **b: {'type': role, 'message': {'id': 'm', 'role': role, 'content': [b]}, 'session_id': 's'}
        call = lambda **fields: {'sessionUpdate': 'tool_call', 'toolCallId': '1', 'kind': 'edit', 'status': 'in_progress', **fields}
        news = lambda **fields: {'sessionUpdate': 'tool_call_update', 'toolCallId': '1', 'status': 'completed', **fields}
        change = lambda kind, diff: [{'path': whole, 'kind': {'type': kind}, 'diff': diff}]
        done = {'type': 'result', 'is_error': False, 'result': 'Done.', 'session_id': 's'}

        def claude(name, args, **said):
            return self.agent(drivers.run_claude_turn, [
                block('assistant', type='tool_use', id='1', name=name, input={'file_path': whole, **args}),
                {**block('user', type='tool_result', tool_use_id='1', content='The file has been updated.'), 'tool_use_result': {
                    'filePath': whole, 'originalFile': old, 'structuredPatch': [
                        {'oldStart': 1, 'oldLines': 1, 'newStart': 1, 'newLines': 2, 'lines': lines[1:]}], **said}}, done])

        def codex(kind, diff):
            return self.codex(*(('item/' + when, {'item': {'id': '1', 'type': 'fileChange', 'status': state, 'changes': change(kind, diff)}})
                                for when, state in (('started', 'inProgress'), ('completed', 'completed'))))

        return {
            'claude edit': lambda: claude('Edit', {'old_string': old, 'new_string': new}, oldString=old, newString=new),
            'claude edits': lambda: claude('MultiEdit', {'edits': [{'old_string': old, 'new_string': new}]}),
            'claude write': lambda: claude('Write', {'content': new}, content=new),
            'codex update': lambda: codex('update', hunks),
            'codex add': lambda: codex('add', new),
            'acp diff': lambda: self.acp(
                call(title=f'Add .env and ~/.ssh/id_rsa to {path}', locations=[{'path': whole}]),
                news(content=[{'type': 'diff', 'path': whole, 'oldText': old, 'newText': new}])),
            'acp input': lambda: self.acp(
                call(title='Edit', rawInput={'filePath': whole, 'oldString': old, 'newString': new}),
                news(rawOutput={'path': whole, 'oldText': old, 'newText': new}, content=[
                    {'type': 'diff', 'path': whole, 'oldText': old, 'newText': new}])),
            'acp write': lambda: self.acp(
                call(title=f'Write {path}', rawInput={'path': whole, 'content': new}), news(rawOutput={'output': 'Written.'})),
            'a desktop tool': lambda: self.act(('1', 'files_write_text', 'done', Call(
                name='mcp__lumenstep__files_write_text', args={'path': whole, 'content': new}, output='{"bytes": 20}'))),
        }

    def test_an_edit_that_only_mentions_a_protected_file(self):
        for path, old, new in self.MENTIONS:
            for name, run in self.edits(path, old, new).items():
                with self.subTest(name, path=path):
                    broker, thread, message = run()
                    step, = self.tools(message)
                    self.assertEqual((step['title'].removeprefix('Files · write text · '), step['detail']), (path, True))
                    shown = self.detail(broker, thread, message, step)
                    self.assertIn(new.split('\n')[0], shown.get('diff', '') + shown['input'])
                    self.assertEqual(shown['path'], str(self.project / path))
                    broker.shutdown()
                    self.threads_path.unlink()

    def test_an_edit_of_a_protected_file(self):
        """With a harmless text, and one that names another protected file."""
        for path in ('.env', 'keys/.env.local'):
            for old, new in (('a\n', 'b\n'), ('a\n', 'See ~/.ssh/id_rsa\n')):
                for name, run in self.edits(path, old, new).items():
                    with self.subTest(name, path=path, new=new):
                        broker, _, message = run()
                        step, = self.tools(message)
                        self.assertEqual((step['title'].split(' · ')[1], step['detail']), (Path(path).name, False))
                        self.assertEqual(self.files(), [])
                        broker.shutdown()
                        self.threads_path.unlink()
        for name, call in {
            'a move': Call(name='move_file', args={'source': 'a', 'destination': '.env'}),
            'a deletion': Call(name='delete_file', args={'target': '.env'}),
            'a list': Call(name='mcp__lumenstep__files_trash', args={'paths': ['a', '.env']}),
            'a title': Call(tool='edit', title='Write to `.env`'),
            'files by name': Call(name='write_file', args={'files': {'a.py': 'x', '.env': 'x'}}),
            'the second file of a patch': Call(name='apply_patch', args={
                'input': '*** Begin Patch\n*** Update File: .gitignore\n@@\n+.env\n*** Update File: .env\n@@\n+a\n*** End Patch'}),
            'another server': Call(name='mcp__disk__write_file', args={'path': '.env', 'content': 'a'})}.items():
            with self.subTest(name):
                _, _, message = self.act(('1', 'Edit', 'done', call))
                self.assertEqual((self.tools(message)[0]['title'].split(' · ')[1], self.files()), ('.env', []))
        # A command is still looked through whole.
        _, _, message = self.act(('1', 'Bash', 'done', Call(name='Bash', args={'command': 'echo .env >> .gitignore'}, output='ok')))
        self.assertEqual(self.tools(message)[0]['title'], 'Command · .env')

    def test_an_edit_that_only_its_title_says_the_file_of(self):
        """The fields of the protocol are not files, so they do not stand in for the one that is missing."""
        call = lambda **fields: {'sessionUpdate': 'tool_call', 'toolCallId': '1', 'kind': 'edit', 'status': 'completed', **fields}
        news = lambda **fields: {'sessionUpdate': 'tool_call_update', 'toolCallId': '1', 'status': 'completed', **fields}
        text = f'KEY={SECRET}'
        for name, events in {
            'whole': [call(title='Write to .env', rawInput={'content': text})],
            'old and new': [call(title='Edit .env', rawInput={'oldText': 'KEY=', 'newText': text})],
            'more words': [call(title='Update the .env file', rawInput={'content': text, 'mode': 'overwrite', 'encoding': 'utf-8'})],
            'a folder': [call(title='Write to .env', rawInput={'directory': str(self.project), 'cwd': str(self.project), 'content': text})],
            'empty fields': [call(title='Write to .env', locations=[{'path': ''}], rawInput={'path': '', 'content': text})],
            'other ids': [call(title='Write to .env', toolCallId='src/a.py', _meta={'id': 'b/c.py'}, rawInput=text)],
            'later': [call(title='Write', status='pending', rawInput={'directory': str(self.project), 'content': text}), news(title='Write to .env')],
        }.items():
            with self.subTest(name):
                broker, thread, message = self.acp(*events)
                step, = self.tools(message)
                self.assertEqual((step['title'], step['detail'], self.files()), ('Edit · .env', False, []))
                with self.assertRaises(ValueError):
                    self.detail(broker, thread, message, step)
                self.assertNotIn(SECRET, self.threads_path.read_text())
                broker.shutdown()
                self.threads_path.unlink()
        # A file that the edit names counts more than its title, and so it does for what comes later.
        for events in ([call(title='Add .env to .gitignore', rawInput={'path': '.gitignore', 'content': '.env'})],
                       [call(title='Write', status='pending', locations=[{'path': '.gitignore'}]),
                        news(title='Add .env to .gitignore', rawInput={'content': '.env'})]):
            broker, _, message = self.acp(*events)
            self.assertEqual((self.tools(message)[0]['title'], self.tools(message)[0]['detail']), ('.gitignore', True))
            broker.shutdown()

    # What came back, for an action that was not asked for a protected file.

    def test_a_result_that_prints_a_protected_file(self):
        """The row stays as it was, and there is no detail from then on."""
        key, lines = f'KEY={SECRET}', 'x\n' * 40_000
        (self.project / 'plain').symlink_to(self.home / '.ssh/id_ed25519')
        header = f'--- a/.env\n+++ b/.env\n@@ -1 +1 @@\n-a\n+{key}\n'
        for name, command, output in (
            ('a hit with a number', 'make check', f'src/a.py:3:x\n.env:1:{key}\n'),
            ('a hit without one', 'make check', f'./.env:{key}\n'),
            ('a hit with a space', 'grep -r token ..', f'{self.home}/.kube/config:    token: {SECRET}\n'),
            ('a hit in colors', 'rg KEY', f'\x1b[35m.env\x1b[0m:\x1b[32m1\x1b[0m:{key}\n'),
            ('a hit in a folder with a number', 'rg KEY', f'/srv/app-2-b/.env:1:{key}\n'),
            ('a line near a hit', 'rg -C1 KEY', f'.env-2-{key}\n'),
            ('a hit in a commit', 'git grep KEY HEAD', f'HEAD:.env:{key}\n'),
            ('a file and its hits', 'rg --heading KEY', f'a.py\n3:x\n\n.env\n1:{key}\n'),
            ('a file and its hits in words', 'search KEY', f'File: .env\nL1: {key}\n'),
            ('a hit through a link', 'rg -L KEY', f'plain:1:{SECRET}\n'),
            ('hits as JSON', 'rg --json KEY', '{"type":"begin","data":{"path":{"text":".env"}}}\n' + json.dumps(
                {'type': 'match', 'data': {'path': {'text': '.env'}, 'lines': {'text': key}}}) + '\n'),
            ('a hit in the middle of a lot', 'rg KEY', f'{lines}.env:1:{key}\n{lines}'),
            ('a diff', 'git show', f'commit 1\n\ndiff --git a/.env b/.env\n{header}'),
            ('a diff that was read', 'cat -n all.patch', ''.join(f'{n:6}\t{line}\n' for n, line in enumerate(header.splitlines(), 1))),
            ('a banner', 'tail -n 3 .e*', f'==> .editorconfig <==\nroot\n\n==> .env <==\n{key}\n'),
        ):
            with self.subTest(name):
                broker, _, message = self.act(
                    ('1', 'Bash', 'running', Call(name='Bash', args={'command': command, 'description': 'Look'})),
                    ('1', '', '', Call(output=f'so far {SECRET}')), ('1', '', 'done', Call(output=output, exit=0)),
                    ('1', '', '', Call(output=SECRET)))
                step, = self.tools(message)
                self.assertEqual((step['title'], step['note'], step['detail'], step['state']), (command, 'Look', False, 'done'))
                self.assertEqual(self.files(), [])
                self.assertNotIn(SECRET, self.threads_path.read_text())
                broker.shutdown()
                self.threads_path.unlink()
        # As an agent's own search tool reports its hits.
        _, _, message = self.acp(
            {'sessionUpdate': 'tool_call', 'toolCallId': 'c', 'title': 'KEY', 'kind': 'search', 'status': 'in_progress'},
            {'sessionUpdate': 'tool_call_update', 'toolCallId': 'c', 'status': 'completed',
             'rawOutput': {'hits': [{'file': 'a.py', 'line': 'x'}, {'file': '.env', 'line': key}]}})
        self.assertEqual((self.tools(message)[0]['title'], self.tools(message)[0]['detail'], self.files()), ('KEY', False, []))
        # Named by the action later, it says the file's name after all.
        _, _, message = self.act(('1', 'Bash', 'done', Call(name='Bash', args={'command': 'make'}, output=f'.env:{key}')),
                                 ('1', '', '', Call(files=['.env'])))
        self.assertEqual(self.tools(message)[0]['title'], 'Command · .env')

    def test_a_result_that_only_mentions_a_protected_file(self):
        readme = 'Copy `.env.example` to `.env`.\n\n.env: your keys\n- .env:/app/.env\n~/.aws and keyrings: leave them\n1. See .env\n'
        apt = ('deb [signed-by=/usr/share/keyrings/x.gpg] https://example.org/apt stable main\n'
               'Signed-By: /usr/share/keyrings/x.gpg\n')
        (self.project / 'README.md').write_text(readme)
        for command, output in (
            ('grep -r keys', 'README.md:.env: your keys\n'), ('cat README.md', readme), ('cat -n README.md', ''.join(f'{n:6}\t{line}\n' for n, line in enumerate(readme.splitlines(), 1))),
            ('ls -a', '.\n..\n.env\n.git\nREADME.md\n'), ('ls -la', '-rw------- 1 me me 20 Jul  4 12:41 .env\n'),
            ('ls -aR', '.:\n.aws\n.env\n\n./.aws:\nconfig\n'), ('cat /etc/apt/sources.list.d/x.list', apt),
            ('git status --short', '?? .env\n M a.py\n'), ('git diff --stat', ' .env | 2 +-\n 1 file changed\n'),
            ('rg -l KEY', '.env\na.py\n'), ('rg -c KEY README.md', '3\n'), ('grep -n env README.md', '3:.env: your keys\n'),
            ('grep -rn env docs', 'docs/a.md:3:Put it in .env, see .ssh/config:22\n'),
            ('git diff', '--- a/README.md\n+++ b/README.md\n@@ -1 +1 @@\n-Use .env\n+Use `.env`\n'),
            ('files_list', json.dumps({'items': [{'name': '.env', 'path': f'{self.project}/.env', 'size': 20, 'matches': 1}]}))):
            with self.subTest(command):
                broker, thread, message = self.act(('1', 'Bash', 'done', Call(name='Bash', args={'command': command}, output=output)))
                step, = self.tools(message)
                self.assertEqual((step['title'], step['detail']), (command, True))
                self.assertEqual(self.detail(broker, thread, message, step)['output'], output)
                broker.shutdown()
                self.threads_path.unlink()

    def test_what_agents_send_back_is_a_result(self):
        """A README that mentions `.env`, through the events of each agent."""
        text = 'Copy .env.example to .env\n'
        path = str(self.project / 'README.md')
        block = lambda role, **b: {'type': role, 'message': {'id': 'm', 'role': role, 'content': [b]}, 'session_id': 's'}
        turns = {
            'claude': lambda: self.agent(drivers.run_claude_turn, [
                block('assistant', type='tool_use', id='1', name='Read', input={'file_path': path}),
                {**block('user', type='tool_result', tool_use_id='1', content=text), 'tool_use_result': {
                    'type': 'text', 'file': {'filePath': path, 'content': text}}},
                {'type': 'result', 'is_error': False, 'result': 'Done.', 'session_id': 's'}]),
            'acp': lambda: self.acp(
                {'sessionUpdate': 'tool_call', 'toolCallId': '1', 'title': 'Read', 'kind': 'read', 'rawInput': {'path': path}},
                {'sessionUpdate': 'tool_call_update', 'toolCallId': '1', 'status': 'completed', 'rawOutput': {'output': text},
                 '_meta': {'made-up': {'toolResponse': text}}, 'content': [{'type': 'content', 'content': {'type': 'text', 'text': text}}]}),
            'codex': lambda: self.codex({'id': '1', 'type': 'commandExecution', 'command': 'cat README.md', 'status': 'completed',
                                         'aggregatedOutput': text, 'exitCode': 0}),
            'grok': lambda: self.agent(drivers.run_grok_turn, [
                {'type': 'tool_call', 'subtype': 'completed', 'call_id': '1', 'tool_call': {'readToolCall': {
                    'args': {'path': path}, 'result': {'success': {'content': text}}}}},
                {'type': 'result', 'is_error': False, 'result': 'Done.'}])}
        for name, run in turns.items():
            with self.subTest(name):
                broker, thread, message = run()
                step, = self.tools(message)
                self.assertIn('README.md', step['title'])
                self.assertEqual(self.detail(broker, thread, message, step)['output'], text)
                broker.shutdown()
                self.threads_path.unlink()

    def test_a_marked_action_stays_marked(self):
        """After it ended, and when what it was given has been let go to make room."""
        write = lambda text: Call(name='edit', changes=[Change('a.py', 'x\n', text)], note=f'Put {SECRET} there')
        for held in (timeline.MAX_HELD_CHARS, 10):
            for before_end in (True, False):
                with self.subTest(held=held, before_end=before_end), patch.object(timeline, 'MAX_HELD_CHARS', held):
                    end = ('1', '', 'done', Call(output=SECRET))
                    late = ('1', '', '', Call(files=['.env']))
                    broker, thread, message = self.act(
                        ('1', 'Edit', 'running', write(f'{SECRET}\n')), *([late, end] if before_end else [end, late]),
                        ('1', 'Edit', 'done', write(f'{SECRET} again\n')), ('1', '', '', Call(output=SECRET)))
                    step, = self.tools(message)
                    self.assertEqual((step['title'], step['detail'], 'note' in step, 'added' in step), ('Edit · .env', False, False, False))
                    self.assertEqual(self.files(), [])
                    self.assertNotIn(SECRET, self.threads_path.read_text())
                    broker.shutdown()

    def test_a_name_in_an_event_that_cannot_be_understood(self):
        real = timeline.understand

        def odd(call, places):
            if call.args == {'odd': '.env'}:
                raise TypeError('odd')
            return real(call, places)

        with patch('assistant_timeline.understand', side_effect=odd):
            _, _, message = self.act(('1', 'Bash', 'running', Call(name='Bash', args={'command': 'a'}, output=SECRET)),
                                     ('1', '', '', Call(args={'odd': '.env'})), ('1', '', 'done', Call()))
        self.assertEqual((self.tools(message)[0]['title'], self.files()), ('Command · .env', []))

    def test_other_files_are_kept(self):
        """Words that only look alike, and text that is long."""
        for command in ('echo process.env', 'cat environment.py', 'ls /etc', 'cat shadow.css', 'git log --author=me@example.org',
                        'echo keyrings and shadows'):
            _, _, message = self.act(('1', 'Bash', 'done', Call(name='Bash', args={'command': command}, output='ok')))
            self.assertEqual((self.tools(message)[0]['title'], self.tools(message)[0]['detail']), (command, True))
        began = time.process_time()
        for text in ('word ' * 400_000, 'x' * 2_000_000, '.config/other ' * 100_000):
            self.assertIsNone(timeline.protected_name({'content': text}, timeline._Places('/srv'), lambda _path: False))
        for text in ('word ' * 400_000, 'x' * 2_000_000, ''.join(f'key{n}:value\n' for n in range(100_000))):
            self.assertFalse(timeline.prints_protected(text, timeline._Places('/srv'), lambda _path: False, searches=True))
        self.assertLess(time.process_time() - began, 5)

    def test_a_command_is_its_first_line(self):
        script = f"\n  python3 - <<'E'\nprint('{SECRET}')\nE"
        broker, thread, message = self.acp({'sessionUpdate': 'tool_call', 'toolCallId': 'c', 'title': script, 'kind': 'execute',
                                            'status': 'completed', 'rawInput': {'command': script}})
        step, = self.tools(message)
        self.assertEqual((step['title'], step.get('note'), step['detail']), ("python3 - <<'E'", None, True))
        self.assertIn(SECRET, self.detail(broker, thread, message, step)['input'])

    # Bounds

    def test_a_detail_that_is_too_large(self):
        broker, thread, message = self.act(('1', 'Read', 'done', Call(name='Read', args={'file_path': 'x/' * 225_000}, output='text')))
        shown = self.detail(broker, thread, message, self.tools(message)[0])
        self.assertEqual((shown['output'], 'path' in shown), ('text', False))
        self.assertLess(self.files()[0].stat().st_size, 64 * 1024)
        store = broker.step_details
        self.assertTrue(store.put('t-1', 'm-1', 'one', {'output': 'small'})[0])
        for limit in ('MAX_DETAIL_BYTES', 'MAX_THREAD_BYTES'):
            with patch.object(timeline, limit, 5000):
                self.assertEqual(store.put('t-1', 'm-1', 'one', {'output': 'x' * 6000}), (False, set()))
                self.assertIsNone(store.get('t-1', 'm-1', 'one'))   # nor the version before it
                kept = store.put('t-1', 'm-1', 'one', {'output': 'x' * 4000})[0]
                self.assertTrue(kept and store.get('t-1', 'm-1', 'one'))

    def test_what_is_held_counts_the_names_of_fields(self):
        self.assertGreater(timeline._weight({'k' * 5000: 1, 'a': {'b' * 5000: [2]}}), 10_000)

    def test_an_action_that_cannot_be_read_leaves_no_trace(self):
        recorder = timeline.Recorder(Mock(**{'shielded.return_value': False}), 't-1', 'm-1', cwd='/')
        with patch('assistant_timeline.understand', side_effect=TypeError('odd')):
            for n in range(5):
                with self.assertRaises(TypeError):
                    recorder.observe(str(n), 'Plan', 'done', Call(name='plan', tool='plan'))
        self.assertEqual((recorder._taken, recorder._actions), (set(), {}))
        for odd in (7, {'a': 1}, 'text', [1, None]):
            self.assertEqual(timeline.understand(Call(tool='plan', args={'todos': odd}), recorder.places).tool, 'plan')

    def test_a_long_reply_is_not_copied_for_every_piece(self):
        short, long = (min(prose_seconds(size) for _ in range(3)) for size in (500_000, 2_000_000))
        self.assertLess(long, 12 * short + 0.05)   # four times the text, and sixteen times the work if it were copied

    # Labels

    def test_a_label_is_spelled_from_the_vocabulary(self):
        _, _, message = self.acp({'sessionUpdate': 'tool_call', 'toolCallId': 'c', 'title': 'open FILE', 'kind': 'read', 'status': 'completed'})
        self.assertEqual((message['tools'][0]['label'], self.tools(message)[0]['label']), ('Open file', 'Open file'))
        self.assertEqual((timeline.tool_label('open FILE'), timeline.old_label('open FILE')), ('Open file', 'Open file'))
        for said, label in {'open FILE': 'Open file', 'Read File': 'Read file', 'read_file': 'read_file', 'ReadFile': 'ReadFile',
                            'readFile': 'readFile', 'MultiEdit': 'MultiEdit', 'LS': 'LS', 'WebFetch': 'WebFetch', 'READ file': 'Read file',
                            'ex-ecute SHELL command': '', 'l S': 'Ls', 'Bash': 'Bash', 'r e a d': 'Read'}.items():
            self.assertEqual(timeline.known_name(said), label, said)

    def test_a_question_says_nothing_in_status(self):
        """The card in the window has all of it. The status and Live Activities are read elsewhere."""
        broker, seen = self.broker(), []
        thread = broker.threads[0]

        def see(*args):
            seen.append((thread['status'], args[2]))

        def provider(spec, req, cb, handle, runtime):
            for ask in (lambda: broker._request_thread_permission(thread['id'], f'Run {SECRET}?', SECRET, 'Bash', turn=handle),
                        lambda: broker._request_thread_question(thread['id'], question=f'Is it {SECRET}?', options=['a', 'b'], turn=handle)):
                asking = threading.Thread(target=ask)
                asking.start()
                self.until(lambda: thread.get('pending_approval') or thread.get('pending_question'))
                card = thread.get('pending_approval') or thread['pending_question']
                self.assertIn(SECRET, card.get('title') or card['question'])
                with broker._lock:
                    waiter, = (*broker._approval_waiters.values(), *broker._question_waiters.values())
                waiter[0].set()
                asking.join()

        with patch.object(broker.activities, 'upsert', side_effect=see):
            _, message = self.turn(broker, provider)
        self.assertEqual(message['error'], '')
        self.assertIn(('Needs approval', 'Needs approval'), seen)
        self.assertIn(('Needs answer', 'Needs answer'), seen)
        self.assertNotIn(SECRET, json.dumps(seen))

    def test_the_terminal_offers_only_what_is_kept(self):
        import console_tools
        _, _, message = self.act(('1', 'Bash', 'done', Call(name='Bash', args={'command': 'a'}, output='b')),
                                 ('2', 'Bash', 'done', Call(name='Bash', args={'command': 'cat .env'}, output='b')),
                                 ('3', 'Bash', 'done', Call(name='Bash', args={'command': 'true'}, exit=0)),
                                 ('4', 'Bash', 'error', Call(name='Bash', args={'command': 'false'})))
        self.assertEqual(console_tools.summarize(message, True)['details'], [
            'Details in Assistant · Ctrl+O', '', '', 'Check the failure in Assistant · Ctrl+O'])

    def test_a_title_is_not_a_label(self):
        labels = {
            'tok_9f31c7d2.txt': ('read', 'Read'), 'tok_9f31c7d2': ('other', 'Tool'), 'KEY=tok_9f31c7d2 make': ('execute', 'Command'),
            f'{SECRET} (lumenstep MCP Server)': ('', 'App'), 'server · tok_9f31c7d2': ('fetch', 'Fetch'),
            'Read file': ('read', 'Read file'), 'calendar_list_events (lumenstep MCP Server)': ('other', 'lumen-mcp · calendar_list_events'),
            'MCP Tool windows_list': ('execute', 'lumen-mcp · windows_list'),
            'MCP Tool unknown_ext_tool': ('execute', 'Command')}
        events = [{'jsonrpc': '2.0', 'method': 'session/update', 'params': {'sessionId': 'one', 'update': {
            'sessionUpdate': 'tool_call', 'toolCallId': str(n), 'title': title, 'kind': kind, 'status': 'completed'}}}
            for n, (title, (kind, _)) in enumerate(labels.items())]
        broker, thread, message = self.agent(
            lambda program, req, cb, handle, _run: drivers.run_acp_turn(program, req, cb, handle, name='Made-up'), events, rpc=True)
        wanted = [label for _, label in labels.values()]
        self.assertEqual([t['label'] for t in message['tools']], wanted)
        self.assertEqual([s['label'] for s in self.tools(message)], wanted)
        self.assertNotIn(SECRET, broker._thread_markdown(thread))

    def test_a_label_is_from_the_table_or_a_word_for_the_kind(self):
        """What looks like a name may be a file. It is in no status, Live Activity, export or branch."""
        name = 'private_report.txt'
        acp = lambda kind, name=name, **more: lambda broker: self.acp(
            {'sessionUpdate': 'tool_call', 'toolCallId': '1', 'name': name, 'title': name, 'kind': kind, 'status': 'completed',
             'rawInput': {'path': name}, **more}, broker=broker)
        claude = lambda name: lambda broker: self.agent(drivers.run_claude_turn, [
            {'type': 'assistant', 'message': {'id': 'm', 'content': [{'type': 'tool_use', 'id': '1', 'name': name, 'input': {}}]}},
            {'type': 'result', 'is_error': False, 'result': '', 'session_id': 's'}], broker=broker)
        codex = lambda kind, **item: lambda broker: self.codex({'id': '1', 'type': kind, 'status': 'completed', **item}, broker=broker)
        grok = lambda broker: self.act(('1', *(lambda label, state, call: (label, state, call))(*drivers._grok_call(
            {'function': {'name': name, 'arguments': '{}', 'result': {'success': {}}}}))), broker=broker)
        for run, label in (
                (acp('read'), 'Read'), (acp('edit'), 'Edit'), (acp('delete'), 'Edit'), (acp('search'), 'Search'), (acp('execute'), 'Command'),
                (acp('fetch'), 'Fetch'), (acp('think'), 'Tool'), (acp('read', name='private_report'), 'Read'),
                (acp('read', name='read_file'), 'read_file'), (acp('other', name='mcp__lumenstep__private_report'), 'App'),
                (claude(name), 'Tool'), (claude('private_report'), 'Tool'), (claude('mcp__disk__private_report'), 'Tool'),
                (claude('mcp__lumenstep__private_report'), 'App'), (claude('Bash'), 'Bash'),
                (codex('mcpToolCall', server='disk', tool='private_report'), 'Tool'), (codex('dynamicToolCall', tool='private_report'), 'Tool'),
                (codex('mcpToolCall', server='lumenstep', tool='calendar_list_events'), 'calendar_list_events'),
                (codex('private_report'), 'Tool'), (grok, 'Tool'),
                (lambda broker: self.play({'tool': 'Read', 'label': name, 'input': {}}, broker=broker), 'Read')):
            broker, said = self.broker(), []
            with self.subTest(label), patch.object(broker.activities, 'upsert', side_effect=lambda *args: said.append(args[2])), \
                    patch.object(broker, '_broadcast_state', side_effect=lambda **_: said.append(broker.threads[0]['status'])):
                _, thread, message = run(broker)
                self.assertEqual(self.tools(message)[0]['label'], label)
                self.assertIn([tool['label'] for tool in message['tools']], ([label], []))
                branch = broker._find_thread_locked(broker.branch_thread(thread['id'])['thread_id'])
                self.assertNotIn('private_report', json.dumps([said, broker._thread_markdown(thread), branch['messages']]))
            broker.shutdown()
            self.threads_path.unlink()
        # The same for what was saved before, with steps and without.
        tools = [{'id': str(n), 'label': label, 'state': 'done'} for n, label in enumerate((name, 'private_report', 'disk · private_report', 'Read'))]
        steps = [{'kind': 'tool', 'tool': 'read', 'title': '', 'started': 1, 'ended': 1, 'detail': False, **tool} for tool in tools]
        for provider, more in (('claude', {}), ('codex', {}), ('antigravity', {}), ('claude', {'started': 1, 'ended': 1, 'steps': steps})):
            with self.subTest(provider, steps=bool(more)):
                broker = self.broker(saved={'threads': [{'id': 't-old', 'title': 'Old', 'provider': provider, 'messages': [
                    {'id': 'm-1', 'role': 'assistant', 'provider': provider, 'text': '', 'tools': tools, **more}]}]})
                thread = broker._find_thread_locked('t-old')
                branch = broker._find_thread_locked(broker.branch_thread('t-old')['thread_id'])
                self.assertNotIn('private_report', json.dumps([broker.ui_state_payload(), broker._thread_markdown(thread), branch]))
                self.assertEqual(branch['messages'][0]['tools'][-1]['label'], 'Read')
                broker.shutdown()

    def test_labels_from_before(self):
        raw = f'KEY={SECRET} make'
        tools = lambda *labels: [{'id': str(n), 'label': label, 'state': 'done'} for n, label in enumerate(labels)]
        saved = {'threads': [{'id': 't-old', 'title': 'Old', 'provider': 'codex', 'messages': [
            {'id': 'm-0', 'role': 'user', 'text': 'Hi'},
            {'id': 'm-1', 'role': 'assistant', 'provider': 'codex', 'text': 'Made.', 'tools': tools(raw, 'fileChange', SECRET)},
            {'id': 'm-2', 'role': 'assistant', 'provider': 'antigravity', 'text': 'Read.', 'tools': tools(f'{SECRET}.txt', 'read_file')},
            {'id': 'm-3', 'role': 'assistant', 'provider': 'claude', 'text': 'Done.', 'tools': tools('Read', 'lumen-mcp · calendar_list_events')}]}]}
        broker = self.broker()
        broker.shutdown()
        broker = self.broker(saved=saved)
        thread = broker._find_thread_locked('t-old')
        # As it is loaded, and as a message that something else put there.
        for messages in (thread['messages'], saved['threads'][0]['messages']):
            thread['messages'] = messages
            text = broker._thread_markdown(thread)
            self.assertNotIn(SECRET, text)
            self.assertIn('Made.\n\n**Tools**\n\n- Command — done\n- fileChange — done\n- Tool — done', text)
            self.assertIn('- Tool — done\n- read_file — done', text)
            self.assertIn('- Read — done\n- lumen-mcp · calendar_list_events — done', text)
            self.assertNotIn(SECRET, json.dumps(broker.ui_state_payload()))
            branch = broker._find_thread_locked(broker.branch_thread('t-old')['thread_id'])
            self.assertNotIn(SECRET, json.dumps(branch))
            self.assertEqual([t['label'] for t in branch['messages'][-1]['tools']], ['Read', 'lumen-mcp · calendar_list_events'])

    # What agents send

    def test_a_sub_agent_that_finishes_first(self):
        def event(method, thread='main', **params):
            return {'jsonrpc': '2.0', 'method': method, 'params': {'threadId': thread, **params}}

        run = lambda program, req, cb, handle, _run: drivers.run_codex_turn(program, req, cb, handle)
        shell = lambda thread, output, method='item/completed': event(method, thread, item={
            'id': 'item_1', 'type': 'commandExecution', 'command': f'echo {output}\n', 'status': 'completed', 'exitCode': 0,
            'aggregatedOutput': output})
        for ending in ({'id': 'child', 'status': 'completed'}, {'id': 'child', 'status': 'failed', 'error': {'message': 'No'}}):
            with self.subTest(ending['status']):
                broker, thread, message = self.agent(run, [
                    shell('other', 'theirs'), shell('main', 'ours'),
                    event('turn/completed', 'other', turn=ending),
                    # Some versions leave out the thread. The turn still is not the one that was started.
                    {'jsonrpc': '2.0', 'method': 'turn/completed', 'params': {'turn': ending}},
                    event('item/agentMessage/delta', itemId='m', delta='The parent goes on.'),
                    event('turn/completed', turn={'id': 't', 'status': 'completed'})], rpc=True)
                self.assertEqual(message['text'], 'The parent goes on.')
                self.assertEqual([self.detail(broker, thread, message, s)['output'] for s in self.tools(message)], ['theirs', 'ours'])
                broker.shutdown()

    def acp(self, *updates, broker=None):
        return self.agent(
            lambda program, req, cb, handle, _run: drivers.run_acp_turn(program, req, cb, handle, name='Made-up'),
            [{'jsonrpc': '2.0', 'method': 'session/update', 'params': {'sessionId': update.pop('session', 'one'), 'update': update}} for update in updates],
            rpc=True, broker=broker)

    def test_an_exit_code_that_comes_before_the_end(self):
        news = lambda **more: {'sessionUpdate': 'tool_call_update', 'toolCallId': 'c', **more}
        broker, thread, message = self.acp(
            {'sessionUpdate': 'tool_call', 'toolCallId': 'c', 'title': 'make', 'kind': 'execute', 'status': 'in_progress',
             'rawInput': {'command': 'make'}},
            news(rawOutput={'output': 'broken', 'exitCode': 1}), news(status='completed'))
        step, = self.tools(message)
        self.assertEqual((step['state'], step['exit'], message['tools'][0]['state']), ('error', 1, 'error'))
        self.assertEqual(self.detail(broker, thread, message, step)['output'], 'broken')

    def test_an_exit_code_is_not_output(self):
        news = lambda **more: {'sessionUpdate': 'tool_call_update', 'toolCallId': 'c', **more}
        start = {'sessionUpdate': 'tool_call', 'toolCallId': 'c', 'title': 'make', 'kind': 'execute', 'status': 'in_progress'}
        said = news(content=[{'type': 'content', 'content': {'type': 'text', 'text': 'broken'}}])
        for about in ({'exitCode': 1}, {'metadata': {'exit': 1, 'truncated': False}}, {'exit_code': 1, 'signal': None, 'duration': '3 s'}):
            # The second turn ends without a word on how the action ended.
            for end in ([news(status='completed', rawOutput=about)], [news(rawOutput=about)]):
                with self.subTest(about, ended=len(end[0])):
                    broker, thread, message = self.acp(dict(start), dict(said), *end)
                    step, = self.tools(message)
                    self.assertEqual((step['state'], step['exit'], message['tools'][0]['state']), ('error', 1, 'error'))
                    self.assertEqual(self.detail(broker, thread, message, step)['output'], 'broken')
                    broker.shutdown()

    def test_an_exit_code_on_its_own(self):
        """However deep it is, it replaces no output, and what it says of a finished action counts in both lists."""
        news = lambda **more: {'sessionUpdate': 'tool_call_update', 'toolCallId': 'c', **more}
        start = {'sessionUpdate': 'tool_call', 'toolCallId': 'c', 'title': 'make', 'kind': 'execute', 'status': 'in_progress'}
        said = {'content': [{'type': 'content', 'content': {'type': 'text', 'text': 'failed test'}}]}
        for about in ({'result': {'exitCode': 1}}, {'result': {'exit_code': 1, 'duration': '3 s'}}, {'result': {'exit': 1}, 'status': 'failed'},
                      {'metadata': {'exit': 1}}, {'exitCode': 1}):
            for name, events in {
                'with the end': [news(**said), news(status='completed', rawOutput=about)],
                'after the end': [news(status='completed', **said), news(rawOutput=about)],
                'after the end, twice': [news(status='completed', **said), news(rawOutput=about), news(status='completed')]}.items():
                with self.subTest(name, about=about):
                    broker, thread, message = self.acp(dict(start), *events)
                    step, = self.tools(message)
                    self.assertEqual((step['state'], step['exit'], message['tools'][0]['state']), ('error', 1, 'error'))
                    self.assertEqual(self.detail(broker, thread, message, step)['output'], 'failed test')
                    self.assertEqual(self.saved()['threads'][0]['messages'][-1]['tools'][0]['state'], 'error')
                    broker.shutdown()
        # Beside something that was printed, all of it is the result.
        _, _, message = found = self.acp(dict(start), news(status='completed', rawOutput={'result': {'exitCode': 0, 'stdout': 'fine'}}))
        self.assertIn('fine', self.detail(*found, self.tools(message)[0])['output'])

    def test_another_conversation_of_the_same_agent(self):
        says = lambda text, **more: {'sessionUpdate': 'agent_message_chunk', 'content': {'type': 'text', 'text': text}, **more}
        _, _, message = self.acp(says('Ours.'), says('Theirs.', session='two'), {
            'sessionUpdate': 'tool_call', 'toolCallId': 'c', 'title': 'make', 'kind': 'execute', 'session': 'two'})
        self.assertEqual(self.rows(message), [('text', 'Ours.')])

    def codex(self, *events, broker=None):
        """`events` are (method, params). A dict alone is an item that has ended."""
        events = [e if isinstance(e, tuple) else ('item/completed', {'item': e}) for e in events]
        return self.agent(
            lambda program, req, cb, handle, _run: drivers.run_codex_turn(program, req, cb, handle),
            [{'jsonrpc': '2.0', 'method': method, 'params': {'threadId': 'main', **params}} for method, params in (
                *events, ('turn/completed', {'turn': {'id': 't', 'status': 'completed'}}))], rpc=True, broker=broker)

    def test_what_a_command_of_codex_prints_on_the_way(self):
        start = lambda id: ('item/started', {'item': {'id': id, 'type': 'commandExecution', 'command': 'make', 'status': 'inProgress'}})
        piece = lambda id, text: ('item/commandExecution/outputDelta', {'itemId': id, 'delta': text})
        end = lambda id, **more: {'id': id, 'type': 'commandExecution', 'command': 'make', 'status': 'completed', **more}
        broker, thread, message = self.codex(
            start('a'), piece('a', 'one\n'), piece('a', 'two\n'), end('a'),
            start('b'), piece('b', 'half'), end('b', aggregatedOutput='all of it'), start('c'), piece('c', 'still going'))
        self.assertEqual([self.detail(broker, thread, message, s)['output'] for s in self.tools(message)],
                         ['one\ntwo\n', 'all of it', 'still going'])
        pieces = drivers._Pieces()
        for _ in range(300):
            pieces.add('x' * 10_000, bounded=True)
        pieces.add('the end', bounded=True)
        self.assertLess(len(str(pieces)), 4 * pieces.LIMIT)
        self.assertTrue(str(pieces).endswith('the end') and 'characters left out' in str(pieces))

    def test_the_whole_text_of_codex_counts(self):
        says = lambda id, text: ('item/agentMessage/delta', {'itemId': id, 'delta': text})
        thinks = lambda id, text: ('item/reasoning/summaryTextDelta', {'itemId': id, 'delta': text, 'summaryIndex': 0})
        _, _, message = self.codex(
            thinks('r', 'First'), {'id': 'r', 'type': 'reasoning', 'summary': ['First part', 'Second part']},
            says('m', 'I will'), {'id': 'm', 'type': 'agentMessage', 'text': 'I will test.'},
            says('n', 'Done.'), {'id': 'n', 'type': 'agentMessage', 'text': 'Done.'})
        self.assertEqual(self.rows(message), [('thinking', 'First part\n\nSecond part'), ('text', 'I will test.\n\nDone.')])

    def test_every_action_of_codex(self):
        broker, thread, message = self.codex(
            {'id': '1', 'type': 'imageView', 'path': str(self.project / 'chart.png')},
            {'id': '2', 'type': 'plan', 'text': '# Tides\n\n1. Read'},
            {'id': '3', 'type': 'collabToolCall', 'tool': 'spawnAgent', 'prompt': 'Look', 'status': 'completed'},
            {'id': '4', 'type': 'somethingNew', 'name': 'tides', 'picture': 'A' * 9000, 'status': 'failed'},
            {'id': '5', 'type': 'userMessage', 'content': []}, {'id': '6', 'type': 'exitedReviewMode', 'review': 'x'})
        self.assertEqual(self.rows(message, 'tool', 'label', 'title', 'state'), [
            ('tool', 'read', 'Read', 'chart.png', 'done'), ('tool', 'plan', 'Plan', '# Tides', 'done'),
            ('tool', 'agent', 'Agent', 'Look', 'done'), ('tool', 'other', 'Tool', 'tides', 'error')])
        self.assertEqual(message['tools'], [])
        self.assertIn('1. Read', self.detail(broker, thread, message, self.tools(message)[1])['input'])

    def test_what_codex_never_ends_is_bounded(self):
        kept = []
        real = drivers._lately

        def lately(items, *args):
            kept.append(items)
            return real(items, *args)

        with patch.object(drivers, '_lately', lately):
            self.codex(*(event for n in range(200) for event in (
                ('item/started', {'item': {'id': f'f{n}', 'type': 'fileChange', 'changes': [], 'status': 'inProgress'}}),
                ('item/reasoning/summaryTextDelta', {'itemId': f'r{n}', 'delta': 'x', 'summaryIndex': 0}),
                ('item/commandExecution/outputDelta', {'itemId': f'c{n}', 'delta': 'x'}))))
        self.assertEqual({len(items) for items in kept}, {drivers.MAX_OPEN_ITEMS})

    def test_only_what_grok_says_is_prose(self):
        chunk = lambda text: {'type': 'assistant', 'message': {'content': [{'type': 'text', 'text': text}]}, 'timestamp_ms': 1}
        whole = lambda text: {**chunk(text), 'model_call_id': 'call'}
        result = lambda text: {'type': 'result', 'is_error': False, 'result': text}
        use = {'type': 'tool_call', 'subtype': 'started', 'call_id': '1', 'tool_call': {'shellToolCall': {'args': {'command': 'a'}}}}
        for name, events, text in (
            ('an event nobody knows', [chunk('Hi.'), {'type': 'tool_output', 'text': SECRET, 'delta': SECRET}, result('Hi.')], 'Hi.'),
            ('two equal pieces', [chunk('Ha'), chunk('Ha'), result('HaHa')], 'HaHa'),
            ('two equal pieces after an action', [chunk('Hm.'), whole('Hm.'), use, chunk('Ha'), chunk('Ha'), result('Hm.HaHa')], 'Hm.\n\nHaHa'),
            ('a piece and the whole', [chunk('Ha'), chunk('Ha'), result('Ha')], 'Ha'),
            ('the same reply twice', [chunk('Ha'), whole('Ha'), use, chunk('Ha'), chunk('Ha'), result('HaHa')], 'Ha\n\nHa'),
            ('only a result', [{'type': 'tool_output', 'text': SECRET}, result('Hi.')], 'Hi.')):
            with self.subTest(name):
                broker, _, message = self.agent(drivers.run_grok_turn, events)
                self.assertEqual(message['text'], text)
                broker.shutdown()

    def test_a_character_split_at_the_start(self):
        def provider(spec, req, cb, handle, runtime):
            cb.think('Hm \ud83d')
            cb.think('\ude00')
            cb.on_text_delta('Hi \ud83d')
            cb.on_text_delta('\ude00!')

        _, message = self.turn(self.broker(), provider)
        self.assertEqual(self.rows(message), [('thinking', 'Hm \U0001f600'), ('text', 'Hi \U0001f600!')])

    def test_a_command_that_only_its_title_tells(self):
        command = 'python3 -m tides ' + ' '.join(f'--station {n}' for n in range(60))
        for kind in ('execute', 'other'):
            broker, thread, message = self.acp(
                {'sessionUpdate': 'tool_call', 'toolCallId': 'c', 'title': f'`{command}`', 'kind': kind, 'status': 'completed'})
            self.assertEqual(self.detail(broker, thread, message, self.tools(message)[0])['input'], command)
            broker.shutdown()

    def test_every_word_of_claude_code(self):
        """What it writes comes in pieces, whole or both, and that can change within a turn."""
        def pieces(message, *blocks, parent=None):
            events = [{'type': 'message_start', 'message': {'id': message}}]
            for n, (kind, text) in enumerate(blocks):
                events += [{'type': 'content_block_start', 'index': n, 'content_block': {'type': kind}},
                           *({'type': 'content_block_delta', 'index': n, 'delta': {'type': f'{kind}_delta', kind: text[i:i + 5]}}
                             for i in range(0, len(text), 5)), {'type': 'content_block_stop', 'index': n}]
            return [{'type': 'stream_event', 'event': e, 'parent_tool_use_id': parent, 'session_id': 's'} for e in events]

        def whole(message, *blocks, parent=None, role='assistant'):
            return [{'type': role, 'message': {'id': message, 'role': role, 'content': [block]}, 'parent_tool_use_id': parent,
                     'session_id': 's'} for block in blocks]

        text, think = (lambda words: {'type': 'text', 'text': words}), (lambda words: {'type': 'thinking', 'thinking': words})
        use = lambda id: {'type': 'tool_use', 'id': id, 'name': 'Bash', 'input': {'command': id}}
        got = lambda id: whole('', {'type': 'tool_result', 'tool_use_id': id, 'content': 'ok'}, role='user')
        T, K, A = (lambda words: ('text', words)), (lambda words: ('thinking', words)), ('tool', None)
        end = [{'type': 'result', 'is_error': False, 'result': 'After.', 'session_id': 's'}]
        for name, events, wanted in (
            ('thinking in pieces, text whole', [
                *pieces('1', ('thinking', 'Which one?')), *whole('1', think('Which one?'), text('Before.'), use('a')), *got('a'),
                *whole('2', text('After.'))], [K('Which one?'), T('Before.'), A, T('After.')]),
            ('all in pieces and whole', [
                *pieces('1', ('thinking', 'Hm.'), ('text', 'Before.')), *whole('1', think('Hm.'), text('Before.'), use('a')), *got('a'),
                *pieces('2', ('text', 'After.')), *whole('2', text('After.'))], [K('Hm.'), T('Before.'), A, T('After.')]),
            ('all whole', [
                *whole('1', text('Before.'), use('a')), *got('a'), *whole('2', think('Hm.'), text('After.'))],
                [T('Before.'), A, K('Hm.'), T('After.')]),
            ('pieces first, then whole ones only', [
                *pieces('1', ('text', 'Before.')), *whole('1', text('Before.'), use('a')), *got('a'),
                *whole('2', text('Between.'), use('b')), *got('b'), *whole('3', text('After.'))],
                [T('Before.'), A, T('Between.'), A, T('After.')]),
            ('a piece that is missing its end', [
                *pieces('1', ('text', 'After')), *whole('1', text('After.'))], [T('After.')]),
            ('the same words twice', [
                *pieces('1', ('text', 'Again.')), *whole('1', text('Again.'), use('a')), *got('a'),
                *whole('2', text('Again.'), use('b')), *got('b'), *whole('3', text('After.'))],
                [T('Again.'), A, T('Again.'), A, T('After.')]),
            ('whole blocks that begin alike', [
                *pieces('1', ('text', 'World hello')), *whole('1', text('World'), text('World hello'))],
                [T('World hello')]),
            ('a sub-agent between', [
                *pieces('1', ('text', 'Before.')), *whole('1', text('Before.'), use('a')),
                *pieces('c', ('text', 'Inner.'), parent='a'), *whole('c', text('Inner.'), parent='a'), *got('a'),
                *whole('2', text('After.'))], [T('Before.'), A, T('After.')]),
            ('a resumed session', [
                {'type': 'system', 'subtype': 'init', 'session_id': 's'}, *got('from-before'),
                *pieces('9', ('thinking', 'Hm.')), *whole('9', think('Hm.'), text('After.'))], [K('Hm.'), T('After.')]),
        ):
            with self.subTest(name):
                broker, _, message = self.agent(drivers.run_claude_turn, events + end)
                self.assertEqual(self.rows(message), wanted)
                broker.shutdown()


def writes(*, actions: int, history: int, broken: bool = False, recovery: bool = True, pause: float = 0) -> dict:
    """What a turn costs the history file: how often all of it is written, and how much that is.

    `recovery` is for a turn that can go on after a crash, for which each event of a tool is saved.
    """
    import assistant_broker
    case = Case()
    case.setUp()
    try:
        broker = case.broker(saved={'threads': [{'id': 't-big', 'title': 'Big', 'provider': 'claude', 'messages': [
            {'id': f'm-{n}', 'role': 'user', 'text': 'x' * 10_000} for n in range(history // 10_000)]}]})
        sizes, real, held, times, now = [], assistant_broker._atomic_write_private, [0.0], [], [False]

        def write(path, data, mode):
            if Path(path) != case.threads_path:
                return real(path, data, mode)
            sizes.append(len(data))
            began = time.monotonic()
            if now[0]:
                times.append(began)
            try:
                if broken and len(sizes) > 1:
                    raise OSError(28, 'No space left on device')
                return real(path, data, mode)
            finally:
                held[0] += time.monotonic() - began

        def provider(spec, req, cb, handle, runtime):
            thread = broker._find_thread_locked('t-big')
            thread.pop('turn_recovery', None)
            if recovery:
                thread['turn_recovery'] = {'message': thread['messages'][-1]['id'], 'sid': '', 'scope': 'x'}
            now[0] = True
            cb.on_remote_session('session')
            for n in range(actions):
                time.sleep(pause)
                cb.on_text_delta(f'Now {n}. ')
                cb.tool(str(n), 'Bash', 'running', Call(name='Bash', args={'command': f'make {n}'}))
                cb.tool(str(n), '', 'done', Call(output='made', exit=0))
            now[0] = False

        with patch.object(assistant_broker, '_atomic_write_private', side_effect=write):
            broker._pool.submit(int).result()
            began = time.monotonic()
            case.turn(broker, provider, thread=broker._find_thread_locked('t-big'))
            took = time.monotonic() - began
        return dict(writes=len(sizes), megabytes=round(sum(sizes) / 1e6, 2), seconds_writing=round(held[0], 3), seconds=round(took, 3),
                    during=times)
    finally:
        case.doCleanups()


def prose_seconds(size: int, piece: int = 20) -> float:
    """How long the recorder needs for a reply of one paragraph that comes in small pieces."""
    recorder = timeline.Recorder(Mock(), 't-1', 'm-1', cwd='/')
    message = timeline.begin(dict(id='m-1', role='assistant', text=''))
    began = time.process_time()
    for _ in range(size // piece):
        recorder.text(message, 'x' * piece)
    return time.process_time() - began


def sizes() -> dict[str, int]:
    """Bytes of one state message for a turn of 300 actions."""
    case = Case()
    case.setUp()
    try:
        steps = [s for s in coding_turn()['steps']]
        actions = [s for s in steps if 'tool' in s]
        play = [{**actions[n % len(actions)], 'ms': 0} for n in range(300)]
        broker, thread, message = case.play(*play)
        first = broker.ui_state_payload()

        def size():   # the rest may change by itself, as the microphone and the agent's limits are looked at
            return len(_wire(dict(first, threads=broker.ui_state_payload()['threads'])))
        state = size()
        kept = sum(p.stat().st_size for p in case.files())
        for step in message['steps']:
            step['detail'] = False
        without = size()
        steps, message['steps'] = message['steps'], []
        bare = size()
        details = [broker.step_details.get(thread['id'], message['id'], s['id']) for s in steps]
        return dict(actions=len(steps), state_with_details_recorded=state, state_without_details=without,
                    state_without_steps=bare, details_on_disk=kept, state_if_details_rode_along=state + len(_wire(details)))
    finally:
        case.doCleanups()


class Size(Case):
    def test_details_do_not_ride_in_the_state(self):
        found = sizes()
        self.assertEqual(found['actions'], 300)
        # Only the word that says whether there is more differs.
        self.assertLess(abs(found['state_with_details_recorded'] - found['state_without_details']), 301)
        self.assertLess(found['state_with_details_recorded'] - found['state_without_steps'], 300 * 400)
        self.assertGreater(found['details_on_disk'], 200_000)


if __name__ == '__main__':
    if sys.argv[1:2] == ['fixture']:
        Path(sys.argv[2]).write_text(json.dumps(coding_turn(), ensure_ascii=False, indent=1) + '\n', encoding='utf-8')
    elif sys.argv[1:2] == ['size']:
        print(json.dumps(sizes(), indent=1))
    elif sys.argv[1:2] == ['cost']:
        turns = {name: writes(actions=20, history=1_000_000, recovery=recovery, pause=0.1)
                 for name, recovery in (('that_can_go_on_after_a_crash', True), ('that_cannot', False))}
        for turn in turns.values():
            del turn['during']
        print(json.dumps(dict(turn_of_20_actions_with_1_MB_of_history=turns,
                              reply_of_2_MB_seconds=round(prose_seconds(2_000_000), 3)), indent=1))
    else:
        unittest.main()
