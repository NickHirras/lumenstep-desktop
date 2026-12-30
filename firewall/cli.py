#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Command-line views and operations for the LumenStep firewall."""

import argparse
from datetime import datetime, timezone
import ipaddress
import json
import re
import sys
import time

from client import request


SERVICES = {
    'ssh': (22, 'tcp'),
    'sftp': (22, 'tcp'),
    'dns': (53, 'udp'),
    'http': (80, 'tcp'),
    'https': (443, 'tcp'),
    'smb': (445, 'tcp'),
    'website-preview': (3000, 'tcp'),
    'mdns': (5353, 'udp'),
}

PROFILES = ('public', 'home', 'work')
SCOPES = ('network', 'home', 'work', 'all')


class FirewallError(ValueError):
    pass


class Parser(argparse.ArgumentParser):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, allow_abbrev=False, **kwargs)


def checked(send, message):
    state = send(message)
    if state.get('error'):
        raise FirewallError(state['error'])
    return state


def terminal_text(value):
    """Keep labels, network names and service output from controlling the terminal."""
    return ''.join(char if char.isprintable() else ascii(char)[1:-1] for char in str(value))


def port_and_protocol(value, protocol=None):
    name, separator, suffix = str(value).lower().partition('/')
    if separator and suffix not in ('tcp', 'udp'):
        raise FirewallError('Choose TCP or UDP after the slash.')
    if suffix and protocol and suffix != protocol:
        raise FirewallError('The port and --protocol specify different protocols.')
    service = SERVICES.get(name)
    if service:
        return service[0], protocol or suffix or service[1]
    if not re.fullmatch(r'[0-9]{1,5}', name) or not 1 <= int(name) <= 65535:
        raise FirewallError('Choose a port from 1 to 65535 or a service such as ssh or https.')
    return int(name), protocol or suffix or 'tcp'


def peer_address(value):
    value = value.strip()
    if value == 'any':
        return value
    try:
        if '%' not in value:
            if '/' in value:
                return str(ipaddress.ip_network(value, strict=False))
            return str(ipaddress.ip_address(value))
    except ValueError:
        pass
    raise FirewallError('Enter an IP address, a CIDR range, or any.')


def duration_minutes(value):
    match = re.fullmatch(r'([0-9]{1,4})([mhd]?)', value.lower())
    if match:
        minutes = int(match[1]) * {'': 1, 'm': 1, 'h': 60, 'd': 1440}[match[2]]
        if 1 <= minutes <= 1440:
            return minutes
    raise FirewallError('Choose a duration from 1m to 24h, such as 15m or 2h.')


def rule_request(action, port, *, protocol=None, direction='in', peer='any',
                 scope='network', uuid='', minutes=0, label=''):
    number, protocol = port_and_protocol(port, protocol)
    if len(label) > 80 or (label and not label.isprintable()):
        raise FirewallError('Use up to 80 printable characters for the rule name.')
    return {'op': 'add', 'action': action, 'direction': direction, 'proto': protocol,
            'port': number, 'peer': peer_address(peer), 'scope': scope,
            'uuid': uuid, 'minutes': minutes, 'label': label}


def on_network(payload, status):
    """Bind a change to the connection it was prepared for."""
    current = status.get('uuid')
    if not current:
        raise FirewallError('Connect to a network before changing its firewall settings.')
    if payload.get('uuid') and payload['uuid'] != current:
        raise FirewallError('The selected network is no longer connected as the current network.')
    return {**payload, 'uuid': current}


def pending_request(op, status, expected=None):
    current = status.get('pendingId')
    if not status.get('pending') or not current:
        raise FirewallError('There is no firewall change awaiting confirmation.')
    if expected is not None and expected != current:
        raise FirewallError('The change awaiting confirmation has changed. Check firewall status.')
    return {'op': op, 'id': current}


def local_time(seconds):
    timestamp = datetime.fromtimestamp(seconds, timezone.utc).astimezone()
    format_string = '%H:%M %Z' if timestamp.date() == datetime.now().date() else '%Y-%m-%d %H:%M %Z'
    return timestamp.strftime(format_string)


def firewall_state(status):
    if status.get('mode') == 'external':
        return 'Managed by another firewall'
    if not status.get('enabled'):
        return 'Off'
    if status.get('pending'):
        return 'On · Confirmation pending'
    if status.get('mode') == 'conflict':
        return 'On · Another firewall is also active'
    return 'On'


def status_lines(status):
    network = terminal_text(status.get('network') or 'No current network')
    profile = status.get('profile', 'public').title()
    interface = terminal_text(status.get('interface') or '')
    if interface:
        network += f' ({interface})'
    lines = [f'Firewall  {firewall_state(status)}', f'Network   {network} · {profile}']
    rules = status.get('rules', [])
    lines.append(f'Rules     {len(rules)}')
    if status.get('pending'):
        deadline = status.get('pendingUntil')
        when = f' at {local_time(deadline)}' if deadline else ' soon'
        lines.append(f'The firewall will undo the pending change{when}.')
    return lines


def app_scope(identifier):
    if identifier.startswith('snap:'):
        return 'Affects everyone on this computer, including services in this Snap. Restart the app.'
    if identifier.startswith('native:'):
        return ('Applies to new launches from LumenStep for this account. Quit the app first. '
                'Existing processes, services and independent Terminal launches are unaffected.')
    return 'Applies to this account after quitting and reopening the Flatpak app.'


def app_line(item):
    access = 'Use app default' if item['allowed'] else 'Blocked'
    if item.get('kind') == 'native':
        access = 'Launch normally' if item['allowed'] else 'Run offline'
    elif item.get('kind') == 'snap':
        access = 'Connected' if item['allowed'] else 'Disconnected'
    if item.get('status') == 'partial':
        access = 'Partially connected. Retry block or restore with allow.'
    if item.get('status') in ('unavailable', 'external'):
        access = 'Unavailable' if item['status'] == 'unavailable' else 'Managed elsewhere'
    kind = {'snap': 'Snap · all users', 'native': 'Native · launcher'}.get(item.get('kind'), 'Flatpak')
    return f"{item['name']} · {kind} · {item['id']} · {access}" + (
        '' if item.get('editable', True) else ' · ' + (item.get('reason') or 'Read only'))


def rule_line(rule):
    action = rule['action'].title()
    direction = {'in': 'Incoming', 'out': 'Outgoing', 'forward': 'Forwarded'}[rule['direction']]
    port = f"{rule['port']}/{rule['proto'].upper()}"
    scope = {'network': 'One network', 'home': 'Home networks',
             'work': 'Work networks', 'all': 'All networks'}[rule['scope']]
    label = terminal_text(rule.get('label', ''))
    parts = [f'{action} · {direction} {port} · {scope}', f"Peer {rule['peer']}"]
    if label:
        parts.insert(0, label)
    if rule.get('expires'):
        parts.append(f"Until {local_time(rule['expires'])}")
    if rule.get('active') is False:
        parts.append('Inactive')
    return ' · '.join(parts)


def explain(status, port, protocol, direction, peer='any', *, now=None):
    """Describe policy for a new connection on the current network."""
    address = peer_address(peer)
    if '/' in address:
        raise FirewallError('Explain one IP address at a time, or use any to include all peers.')
    if not status.get('enabled'):
        if status.get('mode') == 'external':
            return {'decision': 'unknown', 'message': 'Another firewall controls this traffic.', 'rules': []}
        return {'decision': 'unfiltered', 'message': 'The LumenStep firewall is off.', 'rules': []}
    if direction != 'forward' and address != 'any' and ipaddress.ip_address(address).is_loopback:
        return {'decision': 'allow', 'message': 'The firewall allows loopback traffic.', 'rules': []}

    now = time.time() if now is None else now
    profile = status.get('profile', 'public')
    uuid = status.get('uuid')
    scopes = {'all', profile} if uuid and profile in ('home', 'work') else {'all'}
    matches = []
    for rule in status.get('rules', []):
        if (rule['port'], rule['proto'], rule['direction']) != (port, protocol, direction):
            continue
        if rule.get('expires') and rule['expires'] <= now:
            continue
        if rule['scope'] not in scopes and not (rule['scope'] == 'network' and uuid and rule.get('uuid') == uuid):
            continue
        if (address != 'any' and rule['peer'] != 'any'
                and ipaddress.ip_address(address) not in ipaddress.ip_network(rule['peer'])):
            continue
        matches.append(rule)
    priority = 'block' if direction == 'in' else 'allow'
    matches.sort(key=lambda rule: rule['action'] != priority)

    default = 'block' if direction == 'in' else 'allow'
    if address != 'any':
        winner = matches[0] if matches else None
        conditional = False
    else:
        winner = next((rule for rule in matches if rule['peer'] == 'any'), None)
        decision = winner['action'] if winner else default
        preceding = matches[:matches.index(winner)] if winner else matches
        conditional = any(rule['action'] != decision for rule in preceding)
    if conditional:
        decision = 'conditional'
        message = 'The outcome depends on the peer address. Use --peer with an IP address to check it.'
    elif winner:
        decision = winner['action']
        message = f"The matching rule {winner['id']} says to {decision} this connection."
    else:
        decision = default
        message = f'The default policy is to {decision} this connection.'
    note = 'The firewall separately allows essential network traffic and loopback.'
    if direction == 'in':
        note += ' Incoming replies to outgoing traffic are allowed unless an incoming block matches.'
    if direction == 'forward':
        note = 'Forwarded traffic uses the translated destination and incoming network. Other routing policies still apply.'
    if status.get('mode') == 'conflict':
        note += ' Another firewall is also filtering traffic.'
    return {'decision': decision, 'message': message, 'rules': matches, 'note': note}


def add_connection_options(parser):
    parser.add_argument('port', help='Port, service name, or port/protocol')
    parser.add_argument('--protocol', '--proto', choices=('tcp', 'udp'))
    direction = parser.add_mutually_exclusive_group()
    direction.add_argument('--direction', choices=('in', 'out', 'forward'), default='in')
    direction.add_argument('--in', dest='direction', action='store_const', const='in', help='Incoming traffic')
    direction.add_argument('--forward', dest='direction', action='store_const', const='forward',
                           help='Routed traffic to a VM or container destination after address translation')
    direction.add_argument('--out', dest='direction', action='store_const', const='out', help='Outgoing traffic')
    parser.add_argument('--peer', default='any', help='Peer IP address or CIDR range')


def add_rule_options(parser):
    add_connection_options(parser)
    scope = parser.add_mutually_exclusive_group()
    scope.add_argument('--current', dest='scope', action='store_const', const='network', default='network',
                       help='This network only (default)')
    scope.add_argument('--home', dest='scope', action='store_const', const='home', help='All Home networks')
    scope.add_argument('--work', dest='scope', action='store_const', const='work', help='All Work networks')
    scope.add_argument('--all', '--all-networks', dest='scope', action='store_const', const='all',
                       help='All networks')
    scope.add_argument('--network', metavar='UUID', help='Only this currently connected network')
    parser.add_argument('--for', dest='duration', metavar='DURATION', help='Expire after a duration such as 15m')
    parser.add_argument('--label', default='', help='Give the rule a name')


def parser():
    result = Parser(prog='lumen-firewall', description='Inspect and manage the LumenStep firewall.')
    result.add_argument('--json', action='store_true', help='Write structured JSON')
    commands = result.add_subparsers(dest='command')

    def command(name, help_text):
        sub = commands.add_parser(name, help=help_text, description=help_text)
        sub.add_argument('--json', action='store_true', default=argparse.SUPPRESS, help='Write structured JSON')
        return sub

    for name, help_text in (
            ('status', 'Show the current firewall and network.'),
            ('rules', 'List firewall rules.'),
            ('enable', 'Turn the firewall on.'),
            ('disable', 'Turn the firewall off.'),
            ('events', 'Show recent firewall activity.'),
            ('connections', 'Show current IP sockets.'),
            ('tui', 'Open the interactive firewall.'),
            ('mcp', 'Serve firewall tools over stdio.')):
        command(name, help_text)
    command('apps', 'Show Flatpak, Snap and native app network settings.')
    once = command('run-offline', 'Launch a native app offline once without changing its default.')
    once.add_argument('id', help='Native ID from apps, including native:')
    app = command('app', 'Change an app setting. Use the exact ID shown by apps.')
    app.add_argument('--all-users', action='store_true', help='Required for system-wide Snap permissions.')
    app.add_argument('id')
    app.add_argument('access', choices=('allow', 'block'))
    for action in ('allow', 'block'):
        add_rule_options(command(action, f'{action.title()} traffic on a port.'))
    add_connection_options(command('explain', 'Explain policy for a new connection on a port.'))
    command('remove', 'Remove a rule identified by its ID.').add_argument('id')
    profile = command('profile', 'Set the current network profile.')
    profile.add_argument('profile', choices=PROFILES)
    profile.add_argument('--network', metavar='UUID', help='Require this network to still be current')
    for name, help_text in (('confirm', 'Keep a change awaiting confirmation.'),
                            ('undo', 'Revert a change awaiting confirmation.')):
        command(name, help_text).add_argument('--pending', metavar='ID', help='Require this specific pending change')
    monitor = command('monitor', 'Follow changes in activity and IP sockets.')
    monitor.add_argument('--once', action='store_true', help='Read one snapshot and exit')
    return result


def dispatch(args, send):
    cmd = args.command or 'status'
    if cmd == 'run-offline':
        state = checked(send, {'op': cmd, 'id': args.id})
        return state, ['Requested one offline launch. The default is unchanged.']
    if cmd in ('apps', 'app'):
        payload = {'op': cmd}
        if cmd == 'app':
            if args.id.startswith('snap:') != args.all_users:
                raise FirewallError('Use --all-users only for a Snap. Snap changes affect everyone on this computer.')
            payload.update(id=args.id, allowed=args.access == 'allow')
        state = checked(send, payload)
        lines = [app_line(item) for item in state['apps'] if cmd == 'apps' or item['id'] == args.id]
        if cmd == 'app':
            lines.append(app_scope(args.id))
        if state.get('appsNote'):
            lines.append(state['appsNote'])
        if not lines:
            lines.append('No apps found.')
        return state, lines
    if cmd == 'connections':
        state = checked(send, {'op': cmd})
        return state, state.get('connections') or ['No IP sockets.']

    if cmd in ('enable', 'disable', 'remove'):
        payload = {'op': cmd}
        if cmd == 'remove':
            payload['id'] = args.id
        state = checked(send, payload)
    elif cmd in ('allow', 'block'):
        payload = rule_request(cmd, args.port, protocol=args.protocol, direction=args.direction,
                               peer=args.peer, scope=args.scope, uuid=args.network or '',
                               minutes=duration_minutes(args.duration) if args.duration is not None else 0,
                               label=args.label)
        if payload['scope'] == 'network':
            payload = on_network(payload, checked(send, {'op': 'status'}))
        state = checked(send, payload)
    elif cmd in ('profile', 'confirm', 'undo'):
        state = checked(send, {'op': 'status'})
        if cmd == 'profile':
            payload = on_network({'op': cmd, 'profile': args.profile, 'uuid': args.network}, state)
        else:
            payload = pending_request(cmd, state, args.pending)
        state = checked(send, payload)
    else:
        state = checked(send, {'op': 'status'})

    if cmd == 'events':
        return {'events': state.get('events', [])}, state.get('events') or ['No recent activity.']
    if cmd == 'explain':
        port, protocol = port_and_protocol(args.port, args.protocol)
        result = explain(state, port, protocol, args.direction, args.peer)
        lines = [result['message'], *[rule_line(rule) for rule in result['rules']]]
        if result.get('note'):
            lines.append(result['note'])
        return result, lines
    if cmd == 'rules':
        rules = state.get('rules', [])
        return {'rules': rules}, [f"{rule['id']}  {rule_line(rule)}" for rule in rules] or ['No firewall rules.']
    lines = status_lines(state)
    if state.get('pending'):
        lines.append('Run lumen firewall confirm to keep it or lumen firewall undo to revert it now.')
    return state, lines


def monitor(args, send):
    previous = None
    while True:
        state = checked(send, {'op': 'status'})
        sockets = checked(send, {'op': 'connections'})
        state = {**state, 'connections': sockets.get('connections', [])}
        if state != previous:
            if args.json:
                print(json.dumps(state), flush=True)
            else:
                lines = [f'[{local_time(time.time())}]', *status_lines(state)]
                lines.extend(state.get('events') or ['No recent activity.'])
                lines.extend(state['connections'] or ['No IP sockets.'])
                print('\n'.join(terminal_text(line) for line in lines), flush=True)
            previous = state
        if args.once:
            return 0
        time.sleep(2)


def main(argv=None, *, send=request):
    args = parser().parse_args(argv)
    try:
        if args.command == 'tui':
            from tui import run
            return run(send)
        if args.command == 'mcp':
            from mcp import run
            return run(send)
        if args.command == 'monitor':
            return monitor(args, send)
        result, lines = dispatch(args, send)
        if args.json:
            print(json.dumps(result))
        else:
            print('\n'.join(terminal_text(line) for line in lines))
        return 0
    except (FirewallError, OSError) as error:
        if args.json:
            print(json.dumps({'error': str(error)}))
        else:
            print(f'Firewall: {terminal_text(error)}', file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        return 130


if __name__ == '__main__':
    raise SystemExit(main())
