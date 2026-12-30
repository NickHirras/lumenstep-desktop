# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise the clients with recorded requests and fictional network state."""

from contextlib import redirect_stdout
import curses
import io
import json
import shlex
import unittest
from unittest.mock import Mock, patch

import cli
import mcp
import tui


NETWORK = '45bc09e8-f57f-4402-97c9-e4dfb2ae9944'
OTHER = '4af4f28f-f4df-4bb1-8d5d-9984d59db61e'


def state(**changes):
    return {'enabled': True, 'mode': 'active', 'network': 'Sample Guest', 'uuid': NETWORK,
            'interface': 'fake0', 'profile': 'home', 'rules': [], 'events': [], 'error': '', **changes}


def rule(identifier, **changes):
    return {'id': identifier, 'action': 'allow', 'direction': 'in', 'proto': 'tcp', 'port': 3000,
            'scope': 'all', 'uuid': '', 'minutes': 0, 'peer': 'any', 'expires': 0, 'label': '', **changes}


def call(argv, send):
    with redirect_stdout(io.StringIO()) as output:
        result = cli.main(argv, send=send)
    return result, json.loads(output.getvalue())


class CommandTests(unittest.TestCase):
    def test_make_a_timed_home_rule(self):
        send = Mock(return_value=state())
        result, output = call(['allow', 'website-preview', '--home', '--for', '15m',
                               '--peer', '192.0.2.19/24', '--label', 'Phone', '--json'], send)
        self.assertEqual(result, 0)
        self.assertEqual(output['profile'], 'home')
        send.assert_called_once_with({'op': 'add', 'action': 'allow', 'port': 3000, 'proto': 'tcp',
                                      'scope': 'home', 'direction': 'in', 'peer': '192.0.2.0/24',
                                      'minutes': 15, 'uuid': '', 'label': 'Phone'})

    def test_bind_rule_and_profile_to_current_connection(self):
        send = Mock(return_value=state())
        result, _ = call(['--json', 'allow', 'dns'], send)
        self.assertEqual(result, 0)
        self.assertEqual(send.call_args_list[0].args[0], {'op': 'status'})
        self.assertEqual(send.call_args.args[0]['uuid'], NETWORK)
        self.assertEqual(send.call_args.args[0]['proto'], 'udp')

        send.reset_mock()
        result, output = call(['profile', 'work', '--network', OTHER, '--json'], send)
        self.assertEqual(result, 1)
        self.assertIn('no longer connected', output['error'])
        send.assert_called_once_with({'op': 'status'})

    def test_reject_invalid_rule_fields_before_request(self):
        for arguments in (['allow', '70000'], ['allow', '80/udp', '--protocol', 'tcp'],
                          ['allow', '22', '--for', ''], ['allow', '22', '--for', '25h'],
                          ['allow', '22', '--peer', 'fe80::1%fake0'],
                          ['allow', '22', '--label', '\u202eDeny']):
            with self.subTest(arguments=arguments):
                send = Mock()
                result, output = call([*arguments, '--json'], send)
                self.assertEqual(result, 1)
                self.assertIn('error', output)
                send.assert_not_called()

    def test_keep_change_is_bound_to_pending_id(self):
        send = Mock(return_value=state(pending=True, pendingId='next'))
        result, _ = call(['confirm', '--pending=old', '--json'], send)
        self.assertEqual(result, 1)
        send.assert_called_once_with({'op': 'status'})
        result, _ = call(['confirm', '--pending=next', '--json'], send)
        self.assertEqual(result, 0)
        send.assert_called_with({'op': 'confirm', 'id': 'next'})

    def test_explain_priorities_scope_and_expiry(self):
        rules = [
            rule('allow', peer='192.0.2.8', scope='home'),
            rule('block', action='block', peer='192.0.2.0/24', scope='network', uuid=NETWORK),
            rule('other', action='block', scope='network', uuid=OTHER),
            rule('expired', action='block', expires=10),
            rule('external-block', action='block', direction='out', peer='192.0.2.0/24'),
            rule('exception', direction='out', peer='192.0.2.8')]
        snapshot = state(rules=rules)
        incoming = cli.explain(snapshot, 3000, 'tcp', 'in', '192.0.2.8', now=11)
        self.assertEqual(incoming['decision'], 'block')
        self.assertEqual([item['id'] for item in incoming['rules']], ['block', 'allow'])

        outgoing = cli.explain(snapshot, 3000, 'tcp', 'out', '192.0.2.8')
        self.assertEqual(outgoing['decision'], 'allow')
        self.assertEqual(outgoing['rules'][0]['id'], 'exception')
        self.assertEqual(cli.explain(snapshot, 3000, 'tcp', 'out')['decision'], 'conditional')
        self.assertEqual(cli.explain(snapshot, 3000, 'tcp', 'in', '::1')['decision'], 'allow')
        self.assertEqual(cli.explain(state(enabled=False, mode='external'), 3000, 'tcp', 'in')['decision'],
                         'unknown')

    def test_monitor_reads_state_and_connections(self):
        send = Mock(side_effect=[state(events=['Blocked an incoming test packet.']),
                                 {'connections': ['tcp LISTEN 192.0.2.2:3000']}])
        result, output = call(['monitor', '--once', '--json'], send)
        self.assertEqual(result, 0)
        self.assertEqual(output['events'], ['Blocked an incoming test packet.'])
        self.assertEqual(output['connections'], ['tcp LISTEN 192.0.2.2:3000'])
        self.assertEqual([item.args[0]['op'] for item in send.call_args_list], ['status', 'connections'])


class MCPTests(unittest.TestCase):
    def test_stdio_ignores_notifications_and_recovers_after_oversize_frame(self):
        initialize = {'jsonrpc': '2.0', 'method': 'initialize', 'id': 7}
        initialized = {'jsonrpc': '2.0', 'method': 'notifications/initialized'}
        list_tools = {'jsonrpc': '2.0', 'method': 'tools/list', 'id': 8}
        lines = [json.dumps(initialize).encode(), json.dumps(initialized).encode(),
                 b'x' * (2 * mcp.LIMIT), json.dumps(list_tools).encode()]
        output = io.BytesIO()
        send = Mock()
        self.assertEqual(mcp.run(send, io.BytesIO(b'\n'.join(lines) + b'\n'), output), 0)
        replies = [json.loads(line) for line in output.getvalue().splitlines()]
        self.assertEqual([reply['id'] for reply in replies], [7, None, 8])
        self.assertEqual(replies[1]['error']['code'], -32700)
        tools = replies[2]['result']['tools']
        self.assertTrue(all(tool['annotations']['readOnlyHint'] for tool in tools))
        self.assertIn('firewall_propose_rule', {tool['name'] for tool in tools})
        send.assert_not_called()

    def test_proposal_preserves_flags_and_shell_metacharacters_as_data(self):
        label = "--out 'quoted' $(unexpected)"
        send = Mock(return_value=state())
        proposed = mcp.call_tool('firewall_propose_rule',
                                 {'action': 'allow', 'port': 'ssh', 'minutes': 15, 'label': label}, send)
        self.assertFalse(proposed['applied'])
        self.assertEqual(shlex.split(proposed['command']), proposed['argv'])
        self.assertIn('--label=' + label, proposed['argv'])
        self.assertIn('--network=' + NETWORK, proposed['argv'])
        self.assertEqual(cli.parser().parse_args(proposed['argv'][1:]).label, label)
        send.assert_called_once_with({'op': 'status'})

    def test_no_mcp_tool_dispatches_writes(self):
        send = Mock(return_value=state(rules=[rule('--pending=wrong')], pending=True, pendingId='right'))
        for values in ({'action': 'enable'}, {'action': 'disable'},
                       {'action': 'remove', 'id': '--pending=wrong'}, {'action': 'profile', 'profile': 'work'},
                       {'action': 'confirm'}, {'action': 'undo'}):
            with self.subTest(values=values):
                result = mcp.call_tool('firewall_propose_change', values, send)
                self.assertFalse(result['applied'])
                parsed = cli.parser().parse_args(result['argv'][1:])
                if values['action'] == 'remove':
                    self.assertEqual(parsed.id, '--pending=wrong')
        self.assertEqual({item.args[0]['op'] for item in send.call_args_list}, {'status'})
        with self.assertRaises(cli.FirewallError):
            mcp.call_tool('firewall_propose_rule', {'action': 'allow', 'port': 'ssh', 'minutes': True}, send)


class TerminalTests(unittest.TestCase):
    def test_refresh_clears_stale_selection(self):
        screen = Mock()
        send = Mock(side_effect=[state(rules=[rule('one'), rule('two')]), state(rules=[rule('two')])])
        view = tui.FirewallScreen(screen, send)
        self.assertEqual(view.selection, 'one')
        view.refresh()
        self.assertIsNone(view.selection)
        with patch.object(view, 'change') as change:
            view.perform('d')
        change.assert_not_called()
        view.move(curses.KEY_DOWN)
        self.assertEqual(view.selection, 'two')

    def test_paste_and_return_do_not_approve_a_review(self):
        screen = Mock()
        screen.getmaxyx.return_value = (7, 24)
        screen.get_wch.side_effect = ['\x1b', *'[200~', 'y', '\n', *'\x1b[201~', '\n', 'q']
        self.assertFalse(tui.read_panel(screen, 'Remove firewall rule?', ['Selected rule'], review=True))

    def test_narrow_review_requires_reading_to_bottom(self):
        screen = Mock()
        screen.getmaxyx.return_value = (7, 24)
        screen.get_wch.side_effect = ['y', curses.KEY_END, 'y']
        self.assertTrue(tui.read_panel(screen, 'Add allow rule?', ['範囲' * 25, 'Selected network'],
                                       review=True))
        self.assertEqual(screen.get_wch.call_count, 3)


if __name__ == '__main__':
    unittest.main()
