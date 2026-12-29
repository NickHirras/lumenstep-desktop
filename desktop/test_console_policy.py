# SPDX-License-Identifier: GPL-2.0-or-later
"""Offline console dispatch with a private broker and no provider processes."""
import os
from pathlib import Path
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch

import testenv
testenv.isolate()

from assistant_broker import AssistantBroker
import assistant_drivers as drivers
from console_chat import Chat
from console_compare import Compare
import console_inference
from console_plans import prompt
import console_policy as policy


class PreferenceTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.dict(os.environ, HOME=str(self.root), XDG_CONFIG_HOME=str(self.root)))
        self.path = self.root/'lumenstep/console/local-only.json'

    def test_private_atomic_setting_survives_bad_data_and_failed_save(self):
        self.assertFalse(policy.local_only())
        self.assertFalse(self.path.parent.exists())
        policy.set_local_only(True)
        self.assertTrue(policy.local_only())
        self.assertEqual(self.path.parent.stat().st_mode & 0o777, 0o700)
        self.assertEqual(self.path.stat().st_mode & 0o777, 0o600)
        with patch('os.replace', side_effect=OSError), self.assertRaises(ValueError):
            policy.set_local_only(False)
        self.assertTrue(policy.local_only())
        for raw in (b'0', b'null', b'', b'false '*1000, b'\xff'):
            self.path.write_bytes(raw)
            self.assertTrue(policy.local_only())
        policy.set_local_only(False)
        self.assertFalse(policy.local_only())
        for invalid in (0, None, 'false'):
            with self.assertRaises(ValueError):
                policy.set_local_only(invalid)

    def test_unreadable_locked_and_linked_are_restricted(self):
        policy.set_local_only(False)
        with policy._directory(create=True):
            self.assertTrue(policy.local_only())
        with policy._directory():
            self.assertFalse(policy.local_only())  # concurrent team readers
        self.path.chmod(0o644)
        self.assertTrue(policy.local_only())
        other = self.root/'other'
        self.path.rename(other)
        other.chmod(0o600)
        self.path.symlink_to(other)
        self.assertTrue(policy.local_only())
        policy.set_local_only(True)
        self.assertEqual(other.read_bytes(), b'false')
        self.assertFalse(self.path.is_symlink())
        self.path.parent.chmod(0o755)
        self.assertTrue(policy.local_only())
        with self.assertRaises(ValueError):
            policy.set_local_only(False)


class ConsolePolicyTests(unittest.TestCase):
    def setUp(self):
        self.home = home = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.dict(os.environ, HOME=str(home), XDG_RUNTIME_DIR=str(home),
                                     XDG_DATA_HOME=str(home), XDG_CONFIG_HOME=str(home),
                                     LUMEN_PERSONAL='1', LUMEN_ASSISTANT_TEST='1'))
        self.enterContext(patch('local_runtime.status', return_value=dict(available=True)))
        self.enterContext(patch('local_models._installed', return_value=True))
        self.enterContext(patch('local_models._verify', return_value=True))
        self.enterContext(patch('local_models._services', return_value={'ollama': ['qwen']}))
        self.generate = self.enterContext(patch('local_runtime.generate', return_value='Offline'))
        self.external = self.enterContext(patch('local_models._external'))
        self.fixture = self.enterContext(patch('assistant_drivers.run_fixture_turn'))
        desktop = Mock()
        desktop.mcp.config = SimpleNamespace(enabled=False)
        desktop.notifications.private.return_value = False
        self.broker = b = AssistantBroker(desktop, runtime_dir=home, out_dir=home, home_dir=home,
                                         pref_path=home/'settings', threads_path=home/'threads', personal=True)
        self.addCleanup(b.shutdown)
        self.submit = self.enterContext(patch.object(b._pool, 'submit'))
        self.rpc = b.console_request

    def run_queued(self):
        for call in self.submit.call_args_list:
            worker, *args = call.args
            worker(*args)
        self.submit.reset_mock()

    def test_stale_review_blocks_chat_planning_image_and_pinned_agent(self):
        b = self.broker
        cloud = self.rpc(['new'])
        service = self.rpc(['new', 'ollama', 'qwen', ''])
        policy.set_local_only(True)
        for view in (cloud, service):
            with self.assertRaisesRegex(ValueError, 'Local Only'):
                self.rpc(['send', view['id'], view['revision'], prompt('Mute audio')])
            with self.assertRaisesRegex(ValueError, 'Local Only'):
                b.send_prompt(view['id'], 'Screenshot', console_revision=view['revision'], console_image=b'image')
            self.assertFalse(b.console_chat(view['id'])['messages'])
            with self.assertRaises(ValueError):
                self.rpc(['new', view['provider'], view['model'], view['effort']])
        self.submit.assert_not_called()
        b.desktop.mcp.register_session.assert_not_called()
        self.assertEqual([a['id'] for a in self.rpc(['catalog'])['agents']], ['local'])
        self.assertEqual(self.rpc(['new'])['provider'], 'local')
        self.assertEqual(b.config.default_provider, cloud['provider'])

    def test_queued_console_turns_recheck_policy_but_native_turns_still_run(self):
        cloud = self.rpc(['new'])
        service = self.rpc(['new', 'ollama', 'qwen', ''])
        for view in (cloud, service):
            self.rpc(['send', view['id'], view['revision'], 'Reviewed'])
        policy.set_local_only(True)
        self.run_queued()
        self.external.assert_not_called()
        self.fixture.assert_not_called()
        for view in (cloud, service):
            thread = self.broker._find_thread_locked(view['id'])
            self.assertFalse(thread['running'])
            self.assertIn('Local Only', thread['messages'][-1]['error'])
            self.broker.send_prompt(view['id'], 'New request from Assistant')
        self.run_queued()
        self.external.assert_called_once()
        self.fixture.assert_called_once()

    def test_local_only_restricts_desktop_tools_and_queued_preprocessing(self):
        b = self.broker
        b.desktop.mcp.config.enabled = True
        b.desktop.mcp.socket_path = str(self.home/'mcp.sock')
        service = self.rpc(['new', 'ollama', 'qwen', ''])
        self.rpc(['send', service['id'], service['revision'], 'Reviewed'])
        policy.set_local_only(True)
        with patch.object(b, '_fit_inference_turn') as fit:
            self.run_queued()
            fit.assert_not_called()
        chat = self.rpc(['new'])
        self.assertFalse(chat['mcp'])
        self.rpc(['send', chat['id'], chat['revision'], 'Use only the text'])
        b.desktop.mcp.register_session.assert_not_called()
        self.run_queued()
        self.generate.assert_called_once()
        req = drivers.TurnRequest('private', str(self.home), from_console=True, mcp_session_token='stale')
        with self.assertRaisesRegex(ValueError, 'Local Only'):
            drivers.check_console_route(dict(id='local', protocol='inference'), req)

    def test_console_plan_review_rechecks_on_confirmation_and_reopens_locally(self):
        with patch('console_chat.rpc', side_effect=lambda argv: self.rpc(argv[1:])):
            chat = Chat('new')
            chat.preview(prompt('Mute audio'), plan=True)
            policy.set_local_only(True)
            with self.assertRaisesRegex(ValueError, 'Local Only'):
                chat.confirm()
            self.submit.assert_not_called()
            chat = Chat('new')
            chat.preview(prompt('Mute audio'), plan=True)
            self.assertTrue(chat.confirm())
        self.run_queued()
        self.generate.assert_called_once()
        self.fixture.assert_not_called()
        self.external.assert_not_called()

    def test_dispatch_checks_actual_route_even_for_misleading_names(self):
        policy.set_local_only(True)
        req = drivers.TurnRequest('private', str(self.home), model='qwen', from_console=True)
        for pid, protocol in [('local', 'acp'), ('custom:local', 'acp'), ('local', 'claude_stream'),
                              ('ollama', 'inference'), ('snap-qwen3', 'inference'), ('unknown', '')]:
            spec = dict(id=pid, name='On This Device', protocol=protocol)
            with self.subTest(spec=spec), self.assertRaisesRegex(ValueError, 'Local Only'):
                drivers.execute_provider_turn(spec, req, drivers.TurnCallbacks(), drivers.BaseTurnHandle(), self.home)
        self.external.assert_not_called()
        self.fixture.assert_not_called()
        self.generate.assert_not_called()

    def test_managed_plans_and_failed_local_turn_never_try_another_route(self):
        policy.set_local_only(True)
        view = self.rpc(['new'])
        console_inference.propose(view['model'], 'Mute audio', lambda: False)
        self.generate.assert_called_once()
        self.generate.side_effect = ValueError('Worker unavailable')
        self.rpc(['send', view['id'], view['revision'], prompt('Mute audio')])
        self.run_queued()
        self.assertTrue(self.rpc([view['id']])['messages'][-1]['failed'])
        self.assertEqual(self.generate.call_count, 2)
        with patch('local_models.providers', return_value=[]):
            self.broker.refresh_inference()
        self.assertIn('Local Only', self.rpc(['new'])['problem'])
        with self.assertRaisesRegex(ValueError, 'Local Only'):
            self.rpc(['catalog'])
        self.external.assert_not_called()
        self.fixture.assert_not_called()

    def test_mixed_reviews_invalidated_before_first_submission(self):
        for kind in ('compare', 'team'):
            policy.set_local_only(False)
            catalog = self.rpc([kind, 'choices'])
            local = next(i for i, opt in enumerate(catalog['options']) if opt['provider'] == 'local')
            selection = ['Question', str(local), '0']
            review = self.rpc([kind, 'review', catalog['revision'], *selection])
            policy.set_local_only(True)
            with self.assertRaises(ValueError):
                self.rpc([kind, 'send', review['token'], *selection])
            self.submit.assert_not_called()

    def test_managed_team_followup_and_synthesis_have_no_external_access(self):
        def answer(path, messages, on_text, cancelled, **kwargs):
            on_text('Reply')
            return 'Reply'

        self.generate.side_effect = answer
        self.broker.desktop.mcp.config.enabled = True
        policy.set_local_only(True)
        panel = Compare('Question', lambda argv: self.rpc(argv[1:]), kind='team')
        self.assertEqual({o['provider'] for o in panel.catalog['options']}, {'local'})
        panel.picks = [0, 1]
        panel.key('\n')
        self.assertEqual(panel.phase, 'review')
        self.assertFalse(any('quota' in line for _, line in panel._review()))
        panel.key('y')
        self.assertEqual(len(panel.refs), 2)
        self.run_queued()
        flat = [item for pair in panel.refs for item in pair]
        followup = self.rpc(['team', 'followup-review', 'Why?', *flat])
        self.rpc(['team', 'followup-send', followup['token'], 'Why?', *flat])
        synthesis = self.rpc(['team', 'synthesis-review', *flat])
        self.rpc(['team', 'synthesize', synthesis['token'], *flat])
        self.assertEqual(self.submit.call_count, 3)
        for call in self.submit.call_args_list:
            spec, req = call.args[2:4]
            self.assertTrue(req.from_console)
            self.assertTrue(policy.managed(spec['id'], spec['protocol']))
            self.assertFalse(req.attached_folders or req.mcp_command or req.external_mcp_servers)
        self.run_queued()
        self.assertEqual(self.generate.call_count, 5)
        self.external.assert_not_called()
        self.fixture.assert_not_called()
        self.broker.desktop.mcp.register_session.assert_not_called()
