# SPDX-License-Identifier: GPL-2.0-or-later
"""Loopback Responses and Messages fixtures for the networkless console-provider-check."""
import base64
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import secrets
import threading
from unittest.mock import patch

import assistant_drivers as drivers


class Endpoint(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def event(self, name, **fields):
        data = json.dumps(dict(type=name, **fields))
        self.wfile.write(f'event: {name}\ndata: {data}\n\n'.encode())

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        authenticated = self.headers.get('Authorization') == 'Bearer ' + self.server.token
        self.server.requests.append((self.path.split('?')[0], authenticated, body))
        if not authenticated:
            self.send_response(401)
            self.send_header('Content-Type', 'application/json')
            self.send_header('x-should-retry', 'false')
            self.end_headers()
            error = dict(type='authentication_error', message='Invalid credential')
            self.wfile.write(json.dumps(dict(type='error', error=error)).encode())
            return

        self.send_response(200)
        self.send_header('Content-Type', 'text/event-stream')
        self.end_headers()
        answer = self.server.answer
        if self.path.startswith('/v1/messages'):
            message = dict(type='message', id='msg_1', model=body['model'], role='assistant',
                           content=[], usage=dict(input_tokens=10, output_tokens=1))
            self.event('message_start', message=message)
            self.event('content_block_start', index=0, content_block=dict(type='text', text=''))
            self.event('content_block_delta', index=0, delta=dict(type='text_delta', text=answer))
            self.event('content_block_stop', index=0)
            self.event('message_delta', delta=dict(stop_reason='end_turn', stop_sequence=None),
                       usage=dict(output_tokens=1))
            self.event('message_stop')
        else:
            item = dict(id='msg_1', type='message', role='assistant', content=[])
            self.event('response.created', response=dict(id='resp_1', status='in_progress'))
            self.event('response.output_item.added', output_index=0, item=item)
            self.event('response.output_text.delta', item_id='msg_1', output_index=0, content_index=0, delta=answer)
            item['content'] = [dict(type='output_text', text=answer)]
            self.event('response.output_item.done', output_index=0, item=item)
            self.event('response.completed', response=dict(id='resp_1', status='completed', output=[item]))


def _turn(server, spec, work, model, prompt, answer, image=b'', session=''):
    server.requests = []
    server.answer = answer
    req = drivers.TurnRequest(prompt=prompt, image=image, model=model, remote_session_id=session,
                              cwd=str(work), mcp_command='/bin/false')
    sessions, deltas = [], []
    callbacks = drivers.TurnCallbacks(on_text_delta=deltas.append, on_remote_session=sessions.append)
    try:
        reply = drivers.execute_provider_turn(spec, req, callbacks, drivers.BaseTurnHandle(), work)
    except RuntimeError:
        if answer:
            raise
    else:
        assert answer and reply == ''.join(deltas) == answer, 'Unexpected turn result'
        assert sessions and len(set(sessions)) == 1 and sessions[0], 'Missing session'
        assert not session or sessions[0] == session, 'Session changed on resume'
    assert len(server.requests) == 1, 'Unexpected request count'
    path, authenticated, body = server.requests[0]
    assert authenticated == bool(answer), 'Unexpected authentication result'
    assert body['model'] == model and body['stream'] is True, 'Model or streaming mode changed'
    assert path == ('/v1/messages' if spec['binary'] == 'claude' else '/v1/responses')
    messages = body.get('messages') or body['input']
    assert messages[-1]['role'] == 'user' and prompt in json.dumps(messages[-1]['content'])
    if image:
        assert base64.b64encode(image).decode() in json.dumps(messages[-1]['content']), 'Image changed'
    if session:
        assert any(m.get('role') == 'assistant' and 'Blue.' in json.dumps(m) for m in messages), 'Lost reply'
    return sessions[0] if sessions else ''


def check(tool, work, jpeg):
    """Exercise the real Safe Mode driver, an authenticated resume and a refused turn."""
    assert Path('/run/.containerenv').exists() and os.listdir('/sys/class/net') == ['lo']
    with ThreadingHTTPServer(('127.0.0.1', 0), Endpoint) as server:
        server.token = secrets.token_hex(16)
        url = f'http://127.0.0.1:{server.server_port}'
        if tool == 'codex':
            model, protocol = 'gpt-5.4', 'codex_app_server'
            config = work/'settings'
            config.mkdir()
            (config/'config.toml').write_text(f'''model_provider = "sample"
[model_providers.sample]
name = "Sample"
base_url = "{url}/v1"
env_key = "LUMEN_SAMPLE_TOKEN"
wire_api = "responses"
request_max_retries = 0
stream_max_retries = 0
''')
            env = dict(CODEX_HOME=str(config), LUMEN_SAMPLE_TOKEN=server.token)
        elif tool == 'copilot':
            model, protocol = 'gpt-5.3-codex', 'acp'
            config = work/'copilot'
            config.mkdir()
            env = dict(
                COPILOT_HOME=str(config),
                COPILOT_PROVIDER_BASE_URL=f'{url}/v1',
                COPILOT_PROVIDER_TYPE='openai',
                COPILOT_PROVIDER_WIRE_API='responses',
                COPILOT_PROVIDER_API_KEY=server.token,
                COPILOT_PROVIDER_VISION='true',
                COPILOT_MODEL=model,
                COPILOT_OFFLINE='true',
                COPILOT_AUTO_UPDATE='false',
            )
        else:
            model, protocol = 'claude-sonnet-4-6', 'claude_stream'
            env = dict(ANTHROPIC_BASE_URL=url, ANTHROPIC_AUTH_TOKEN=server.token)
        spec = dict(id=tool, binary=tool, protocol=protocol)
        worker = threading.Thread(target=server.serve_forever, daemon=True)
        worker.start()
        try:
            with patch.dict(os.environ, env):
                session = _turn(server, spec, work, model, 'Name this color.', 'Blue.', jpeg)
                _turn(server, spec, work, model, 'Confirm this.', 'Confirmed.', session=session)
                server.token = secrets.token_hex(16)
                _turn(server, spec, work, model, 'This should be rejected.', None)
        finally:
            server.shutdown()
            worker.join()
