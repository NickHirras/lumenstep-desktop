# SPDX-License-Identifier: GPL-2.0-or-later
"""Read-only stdio tools and command proposals for the LumenStep firewall."""

import json
import shlex
import sys

from cli import (FirewallError, PROFILES, SCOPES, app_scope, checked, explain,
                 on_network, pending_request, port_and_protocol, rule_request)


LIMIT = 64 * 1024
PROTOCOLS = ('2025-06-18', '2025-03-26', '2024-11-05')


def string(description, choices=None):
    field = {'type': 'string', 'description': description}
    if choices:
        field['enum'] = choices
    return field


def tool(name, description, fields=None, required=()):
    return {'name': 'firewall_' + name, 'description': description,
            'inputSchema': {'type': 'object', 'properties': fields or {}, 'required': required,
                            'additionalProperties': False},
            'annotations': {'readOnlyHint': True, 'openWorldHint': False}}


CONNECTION = {
    'port': string('Port or service, such as 3000, 53/udp or ssh.'),
    'protocol': string('Transport protocol.', ('tcp', 'udp')),
    'direction': string('Incoming (default), outgoing, or forwarded to a guest after translation.', ('in', 'out', 'forward')),
    'peer': string('Remote IP address or any (default).'),
}


TOOLS = {
    entry['name']: entry for entry in (
        tool('apps', 'Read Flatpak permissions, system-wide Snap connections and native offline launch preferences.'),
        tool('propose_app', 'Prepare an app permission change for the next launch.',
             {'id': string('Exact ID returned by firewall_apps, including any prefix.'), 'access': string('Access.', ('allow', 'block'))},
             ('id', 'access')),
        tool('status', 'Show the firewall state and current network profile.'),
        tool('rules', 'List firewall rules, including IDs, scope and expiration.'),
        tool('events', 'Read recent LumenStep firewall activity.'),
        tool('connections', 'Read current IP sockets on this computer.'),
        tool('explain', 'Explain the current firewall policy for a new connection.', CONNECTION, ('port',)),
        tool('propose_rule', 'Prepare an exact command for the person to review and run to add a firewall rule.',
             {**CONNECTION, 'action': string('Traffic action.', ('allow', 'block')),
              'scope': string('Where the rule applies. The current network is the default.', SCOPES),
              'minutes': {'type': 'integer', 'minimum': 0, 'maximum': 1440,
                          'description': 'Minutes until expiration. Use 0 for a permanent rule.'},
              'label': string('Optional rule name.'),
              'peer': string('Remote IP address, CIDR range or any (default).')}, ('action', 'port')),
        tool('propose_change', 'Prepare an exact command for the person to review and run to change the firewall.',
             {'action': string('Change to prepare.', ('enable', 'disable', 'remove', 'profile', 'confirm', 'undo')),
              'id': string('Rule ID for remove.'),
              'profile': string('Profile for the current network.', PROFILES)}, ('action',))
    )
}


def arguments_for(name, raw):
    if name not in TOOLS:
        raise FirewallError('Unknown firewall tool.')
    schema = TOOLS[name]['inputSchema']
    fields = schema['properties']
    if not isinstance(raw, dict) or raw.keys() - fields.keys() or set(schema['required']) - raw.keys():
        raise FirewallError('The arguments do not match the firewall tool schema.')
    for key, value in raw.items():
        spec = fields[key]
        if spec['type'] == 'integer':
            valid = type(value) is int and spec['minimum'] <= value <= spec['maximum']
        else:
            valid = isinstance(value, str) and ('enum' not in spec or value in spec['enum'])
        if not valid:
            raise FirewallError(f'Check the value for {key}.')
    return raw


def proposal(argv, change):
    argv = ['lumen-firewall', *argv]
    return {'applied': False, 'change': change, 'argv': argv, 'command': shlex.join(argv),
            'review': 'Review this change and run the command yourself to apply it.'}


def propose_rule(data, state):
    action = data['action']
    minutes = data.get('minutes', 0)
    scope = data.get('scope', 'network')
    payload = rule_request(action, data['port'], protocol=data.get('protocol'),
                           direction=data.get('direction', 'in'), peer=data.get('peer', 'any'),
                           scope=scope, minutes=minutes, label=data.get('label', ''))
    argv = [action, f"{payload['port']}/{payload['proto']}", '--direction', payload['direction'],
            '--peer', payload['peer']]
    if scope == 'network':
        payload = on_network(payload, state)
        argv.append(f"--network={payload['uuid']}")
    else:
        argv.append(f'--{scope}')
    if minutes:
        argv += ['--for', f'{minutes}m']
    if payload['label']:
        argv.append(f"--label={payload['label']}")
    return proposal(argv, payload)


def propose_change(data, state):
    action = data['action']
    expected = {'remove': {'id'}, 'profile': {'profile'}}.get(action, set())
    if data.keys() != expected | {'action'}:
        raise FirewallError('Provide the rule ID for remove or the profile name for profile.')
    argv = [action]
    change = {'op': action}
    if action == 'remove':
        rule = next((rule for rule in state.get('rules', []) if rule['id'] == data['id']), None)
        if rule is None:
            raise FirewallError('That firewall rule is no longer in the list.')
        argv += ['--', rule['id']]
        change['rule'] = rule
    elif action == 'profile':
        change = on_network({**change, 'profile': data['profile']}, state)
        argv += [data['profile'], f"--network={change['uuid']}"]
    elif action in ('undo', 'confirm'):
        change = pending_request(action, state)
        argv.append(f"--pending={change['id']}")
    return proposal(argv, change)


def call_tool(name, raw, send):
    data = arguments_for(name, raw)
    if name in ('firewall_apps', 'firewall_propose_app'):
        inventory = checked(send, {'op': 'apps'})
        apps = inventory['apps']
        if name == 'firewall_apps':
            return inventory
        app = next((item for item in apps if item['id'] == data['id']), None)
        if not app or not app.get('editable', True):
            raise FirewallError('Choose an installed app with editable network access.')
        scope = ['--all-users'] if app['id'].startswith('snap:') else []
        result = proposal(['app', *scope, '--', app['id'], data['access']],
                          {'op': 'app', 'id': app['id'], 'allowed': data['access'] == 'allow'})
        result['review'] += ' ' + app_scope(app['id'])
        return result
    if name == 'firewall_connections':
        state = checked(send, {'op': 'connections'})
        return {'connections': state.get('connections', [])}

    state = checked(send, {'op': 'status'})
    if name == 'firewall_status':
        return {key: value for key, value in state.items() if key not in ('rules', 'events')}
    if name in ('firewall_rules', 'firewall_events'):
        key = name.removeprefix('firewall_')
        return {key: state.get(key, [])}
    if name == 'firewall_explain':
        port, protocol = port_and_protocol(data['port'], data.get('protocol'))
        return explain(state, port, protocol, data.get('direction', 'in'), data.get('peer', 'any'))
    if name == 'firewall_propose_rule':
        return propose_rule(data, state)
    return propose_change(data, state)


def error(message_id, code, message):
    return {'jsonrpc': '2.0', 'id': message_id, 'error': {'code': code, 'message': message}}


def respond(message, send):
    if not isinstance(message, dict) or message.get('jsonrpc') != '2.0' or not isinstance(message.get('method'), str):
        return error(None, -32600, 'Invalid request.')
    if 'id' not in message:
        return None
    message_id = message['id']
    if message_id is not None and type(message_id) not in (int, str):
        return error(None, -32600, 'Invalid request ID.')

    method = message['method']
    params = message.get('params', {})
    if not isinstance(params, dict):
        return error(message_id, -32602, 'Parameters must be an object.')
    if method == 'initialize':
        version = params.get('protocolVersion')
        result = {'protocolVersion': version if version in PROTOCOLS else PROTOCOLS[0],
                  'serverInfo': {'name': 'lumenstep-firewall', 'version': '1.0.0'},
                  'capabilities': {'tools': {}}}
    elif method == 'ping':
        result = {}
    elif method == 'tools/list':
        result = {'tools': list(TOOLS.values())}
    elif method == 'tools/call':
        name = params.get('name')
        if not isinstance(name, str) or name not in TOOLS:
            return error(message_id, -32602, 'Unknown firewall tool.')
        try:
            value = call_tool(name, params.get('arguments', {}), send)
        except (FirewallError, OSError) as exc:
            result = {'content': [{'type': 'text', 'text': str(exc)}], 'isError': True}
        else:
            result = {'content': [{'type': 'text', 'text': json.dumps(value, ensure_ascii=True)}],
                      'isError': False}
    else:
        return error(message_id, -32601, 'Method not found.')
    return {'jsonrpc': '2.0', 'id': message_id, 'result': result}


def run(send, in_stream=None, out_stream=None):
    stdin = in_stream if in_stream is not None else sys.stdin.buffer
    stdout = out_stream if out_stream is not None else sys.stdout.buffer
    for line in iter(lambda: stdin.readline(LIMIT + 1), b''):
        if len(line) > LIMIT:
            # Drain the entire frame so a suffix cannot be interpreted as a new request.
            while line and not line.endswith(b'\n'):
                line = stdin.readline(LIMIT + 1)
            reply = error(None, -32700, 'Request exceeds 64 KiB.')
        elif not line.strip():
            continue
        else:
            try:
                message = json.loads(line.decode('utf-8'))
            except (ValueError, RecursionError):
                reply = error(None, -32700, 'Invalid JSON.')
            else:
                reply = respond(message, send)
        if reply is not None:
            try:
                stdout.write(json.dumps(reply, allow_nan=False).encode('utf-8') + b'\n')
                stdout.flush()
            except BrokenPipeError:
                break
    return 0
