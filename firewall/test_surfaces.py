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
