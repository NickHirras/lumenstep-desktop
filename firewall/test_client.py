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


class AppInventory(unittest.TestCase):
    def setUp(self):
        from unittest.mock import Mock
        providers = {key: Mock() for key in ('apps', 'native', 'snaps')}
        self.flat, self.native, self.snap = (providers[key] for key in ('apps', 'native', 'snaps'))
        self.modules = patch.dict('sys.modules', providers)
        self.modules.start()
        self.addCleanup(self.modules.stop)
        for key, provider in providers.items():
            provider.request.return_value = {'apps': [
                dict(id={'apps': 'org.example.App', 'native': 'same.desktop', 'snaps': 'same'}[key],
                     name='Example', allowed=True)]}

    def test_stable_ids_and_only_one_mutation(self):
        result = client.request({'op': 'app', 'id': 'snap:same', 'allowed': False})
        self.assertEqual([row['id'] for row in result['apps']],
                         ['native:same.desktop', 'org.example.App', 'snap:same'])
        self.assertEqual([row['identifier'] for row in result['apps']],
                         ['same.desktop', 'org.example.App', 'same'])
        self.snap.request.assert_called_once_with({'op': 'app', 'id': 'same', 'allowed': False})
        for provider in (self.native, self.flat):
            provider.request.assert_called_once_with({'op': 'apps'})

    def test_partial_inventory_preserves_other_controls(self):
        self.snap.request.side_effect = TimeoutError()
        result = client.request({'op': 'apps'})
        self.assertFalse(result['error'])
        self.assertIn('snap', result['appsNote'].lower())
        self.assertEqual(len(result['apps']), 2)
        self.assertTrue(client.request({'op': 'app', 'id': 'snap:same', 'allowed': True})['error'])

    def test_original_flatpak_ids_and_typed_native_changes(self):
        for key, provider, identifier in (('org.example.App', self.flat, 'org.example.App'),
                                           ('native:same.desktop', self.native, 'same.desktop')):
            client.request({'op': 'app', 'id': key, 'allowed': True})
            provider.request.assert_called_with({'op': 'app', 'id': identifier, 'allowed': True})

    def test_one_shot_launch_can_only_target_native(self):
        for value in ('snap:same', 'org.example.App', None, 'native:', 'other:example'):
            self.assertTrue(client.request({'op': 'run-offline', 'id': value})['error'])
        client.request({'op': 'run-offline', 'id': 'native:same.desktop', 'argv': ['ignored']})
        self.native.request.assert_called_once_with({'op': 'run-offline', 'id': 'same.desktop'})
        self.snap.request.assert_not_called()
        self.flat.request.assert_not_called()
