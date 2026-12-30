# SPDX-License-Identifier: GPL-2.0-or-later
"""The same app identity and forwarding direction reach each client."""
import unittest
from unittest.mock import Mock, patch

import cli
import mcp
import tui


class Surfaces(unittest.TestCase):
    def setUp(self):
        self.app = dict(name='Example', id='org.example.App', allowed=True)
        self.send = Mock(side_effect=lambda msg: {'apps': [self.app]} if msg['op'] in ('apps', 'app')
                         else {'enabled': True, 'rules': [], 'events': []})

    def test_reviewed_app_change_and_proposal(self):
        data = {'access': 'block', 'id': self.app['id']}
        proposal = mcp.call_tool('firewall_propose_app', data, self.send)
        self.send.assert_called_once_with({'op': 'apps'})
        cli.dispatch(cli.parser().parse_args(proposal['argv'][1:]), self.send)
        self.send.assert_called_with({'op': 'app', 'id': self.app['id'], 'allowed': False})
        self.app['editable'] = False
        with self.assertRaises(cli.FirewallError):
            mcp.call_tool('firewall_propose_app', data, self.send)

    def test_tui_review_uses_id(self):
        view = tui.FirewallScreen(Mock(), self.send)
        view.switch_tab(3)
        with patch.object(view, 'change') as review:
            view.open_selection()
            self.assertEqual(review.call_args.args[-1], dict(op='app', id=self.app['id'], allowed=False))
            self.send.assert_called_with({'op': 'apps'})

    def test_forwarding_rule_round_trip(self):
        data = dict(port='3000', direction='forward', action='block', scope='all', peer='192.0.2.3')
        proposal = mcp.call_tool('firewall_propose_rule', data, self.send)
        cli.dispatch(cli.parser().parse_args(proposal['argv'][1:]), self.send)
        message = self.send.call_args.args[0]
        self.assertEqual(message, proposal['change'])
        self.assertIn('Forwarded', cli.rule_line(message))
        status = {'enabled': True, 'rules': [dict(message, id='guest')]}
        self.assertEqual(cli.explain(status, 3000, 'tcp', 'forward', data['peer'])['decision'], 'block')
        self.assertEqual(cli.explain(status, 3000, 'tcp', 'out', data['peer'])['decision'], 'allow')


class ScopedApps(unittest.TestCase):
    def test_machine_wide_review_and_explicit_cli_scope(self):
        item = dict(id='snap:paint', kind='snap', name='Paint', allowed=True)
        send = Mock(return_value={'apps': [item]})
        with self.assertRaises(cli.FirewallError):
            cli.dispatch(cli.parser().parse_args(['app', item['id'], 'block']), send)
        send.assert_not_called()
        result = mcp.call_tool('firewall_propose_app', dict(id=item['id'], access='block'), send)
        self.assertIn('everyone', result['review'])
        self.assertIn('--all-users', result['argv'])
        send.assert_called_once_with({'op': 'apps'})
        cli.dispatch(cli.parser().parse_args(result['argv'][1:]), send)
        send.assert_called_with(result['change'])

    def test_native_preference_is_distinct_from_one_launch(self):
        item = dict(id='native:paint.desktop', kind='native', name='Paint', allowed=True)
        send = Mock(return_value={'apps': [item]})
        result = mcp.call_tool('firewall_propose_app', dict(id=item['id'], access='block'), send)
        self.assertIn('Terminal', result['review'])
        self.assertNotIn('--all-users', result['argv'])
        self.assertEqual(result['change']['op'], 'app')
        cli.dispatch(cli.parser().parse_args(['run-offline', item['id']]), send)
        send.assert_called_with({'op': 'run-offline', 'id': item['id']})
        self.assertNotIn('firewall_run_offline', mcp.TOOLS)
