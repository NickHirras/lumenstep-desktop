# SPDX-License-Identifier: GPL-2.0-or-later
import json
import subprocess
import unittest
from unittest.mock import patch

import client


class Transport(unittest.TestCase):
    @patch('client.os.geteuid', return_value=1000)
    @patch('client.subprocess.run')
    def test_authorize_only_changes(self, run, uid):
        run.return_value = subprocess.CompletedProcess([], 0, '{"enabled":true}')
        self.assertTrue(client.request({'op': 'status'})['enabled'])
        self.assertEqual(run.call_args.args[0][0], client.SERVICE)
        message = {'op': 'add', 'label': 'Web "preview"'}
        client.request(message)
        command = run.call_args.args[0]
        self.assertEqual(command[0], '/usr/lib/lumenstep/as-root')
        self.assertEqual(command[-2], client.SERVICE)
        self.assertEqual(json.loads(command[-1]), message)
        run.return_value = subprocess.CompletedProcess([], 126, '')
        self.assertIn('not authorized', client.request({'op': 'disable'})['error'])
        run.reset_mock()
        self.assertIn('error', client.request({'op': '--remove-owned'}))
        run.assert_not_called()

    @patch('client.subprocess.run')
    def test_malformed_reply_and_missing_install(self, run):
        run.return_value = subprocess.CompletedProcess([], 0, '[]')
        self.assertIn('error', client.request({'op': 'status'}))
        run.side_effect = FileNotFoundError()
        self.assertIn('error', client.request({'op': 'status'}))
