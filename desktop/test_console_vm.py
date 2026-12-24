# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise the optional CLI boundary and the real Lumen input and Desktop MCP paths."""
import curses
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate()

import console_cli as cli
import console_tui as tui
import lumen_mcp
import vm_mcp as vm


def machine(key, **kwargs):
    return dict(id=key * 32, name='Studio', state='stopped', revision='1' * 32,
                cpus=2, memory=2048, disk=64, firmware='uefi', network='off',
                vnc='/private/vnc', media='private.iso', diagnostic='/private/log') | kwargs


class VMFixture(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.dict(os.environ, HOME=str(self.root), XDG_RUNTIME_DIR=str(self.root),
                                     XDG_CONFIG_HOME=str(self.root), XDG_STATE_HOME=str(self.root),
                                     XDG_DATA_HOME=str(self.root), NO_COLOR='1', LUMEN_REDUCED_MOTION='1'))
        for key in ('LUMEN_MCP_SESSION_TOKEN', 'LUMEN_DESKTOP', 'LUMEN_INSTALLED'):
            os.environ.pop(key, None)
        self.enterContext(patch.dict(cli.HELP))
        self.client = self.root/'lumen-vm'
        self.client.touch(mode=0o700)
        self.enterContext(patch.object(vm, 'CLI', str(self.client)))
        self.rows = [machine('a'), machine('b', state='running', network='nat')]
        self.changes = []
        self.run = self.enterContext(patch.object(subprocess, 'run', side_effect=self.request))
        self.assertIn('vm', cli.candidates([]))

    def request(self, argv, **kwargs):
        self.assertEqual(argv[:2], [str(self.client), '--json'])
        self.assertEqual(kwargs['stdin'], subprocess.DEVNULL)
        self.assertGreater(kwargs['timeout'], 0)
        if argv[2] == 'list':
            return Mock(returncode=0, stdout=json.dumps(self.rows))
        row = next(r for r in self.rows if r['id'] == argv[3])
        if argv[2] != 'show':
            self.assertEqual(argv[4], '--if-revision')
            if argv[5] != row['revision']:
                return Mock(returncode=1, stdout=b'{"error":"secret path"}')
            self.changes.append(argv[2:])
            row.update(state={'start': 'running', 'pause': 'paused', 'resume': 'running',
                              'shutdown': 'running'}[argv[2]], revision='2' * 32)
        return Mock(returncode=0, stdout=json.dumps(row))


class Commands(VMFixture):
    def test_install_and_remove(self):
        self.assertIn('vm', cli.candidates([], interactive=True))
        self.assertIn('show', cli.candidates(['vm']))
        self.assertIn('vm', cli.candidates(['help']))
        self.assertIn('vm_control', {d['name'] for d in lumen_mcp.public_mcp_tools()})
        self.client.unlink()
        self.assertNotIn('vm', cli.candidates([], interactive=True))
        self.assertNotIn('vm', cli.candidates(['help']))
        self.assertFalse(cli.candidates(['vm']))
        self.assertFalse(any(t['name'].startswith('vm_') for t in lumen_mcp.public_mcp_tools(full_access=True)))
        with self.assertRaisesRegex(ValueError, 'Install'):
            cli.execute(['vm'])
        self.run.assert_not_called()

    def test_cli_is_read_only_and_omits_private_fields(self):
        self.rows.append(machine('c', state='unavailable', revision=''))
        data = cli.execute(['vm', 'list'])
        self.assertEqual(len(data['machines']), 3)
        self.assertEqual(set(data['machines'][2]), {'id', 'name', 'state'})
        self.assertNotIn('private', repr(data))
        one = cli.execute(['vm', 'show', self.rows[0]['id']])
        self.assertEqual(one['machine'], data['machines'][0])
        with self.assertRaises(ValueError):
            cli.execute(['vm', 'start', self.rows[0]['id']])
        with patch.dict(os.environ, LUMEN_MCP_SESSION_TOKEN='test'):
            with self.assertRaises(PermissionError):
                cli.execute(['vm'])
        self.assertFalse(self.changes)


class MCP(VMFixture):
    def setUp(self):
        super().setUp()
        self.enterContext(patch.object(lumen_mcp.MCPController, '_start_socket'))
        self.ctrl = lumen_mcp.MCPController(runtime_dir=self.root, pref_path=self.root/'mcp.json', home_dir=self.root)
        self.addCleanup(self.ctrl.shutdown)
        self.ctrl.config.enabled = True
        self.approve = Mock(return_value=True)
        self.mode = 'safe'
        self.token = self.ctrl.register_session(thread_id='t', mode_getter=lambda: self.mode,
                                                permission_requester=self.approve)
        self.args = dict(action='start', id='a' * 32, revision='1' * 32)

    def call(self, name='vm_control', **kwargs):
        return self.ctrl.execute_tool(name, kwargs or self.args, session_token=self.token)

    def test_reads_and_reviewed_action(self):
        records = self.ctrl.execute_tool('vm_list', {}, session_token=self.token)['machines']
        self.assertEqual(self.call('vm_show', id=self.args['id']), records[0])
        self.assertNotIn('private', repr(records))
        self.approve.assert_not_called()
        self.assertEqual(self.call()['state'], 'running')
        request = self.approve.call_args.kwargs
        self.assertIn('Studio', request['title'])
        self.assertIn('offline', request['detail'])
        self.assertIn(self.args['id'], request['detail'])
        self.assertEqual(self.changes, [['start', self.args['id'], '--if-revision', self.args['revision']]])

    def test_decline_lock_and_revocation(self):
        self.approve.return_value = False
        with self.assertRaises(PermissionError):
            self.call()
        self.approve.side_effect = lambda **kw: self.ctrl.lock_path.touch() or True
        with self.assertRaises(PermissionError):
            self.call()
        self.ctrl.lock_path.unlink()
        self.approve.side_effect = lambda **kw: self.ctrl.unregister_session(self.token) or True
        with self.assertRaises(PermissionError):
            self.call()
        self.assertFalse(self.changes)

    def test_tiers_and_external_cli(self):
        self.ctrl.config.tier_write = 'off'
        with self.assertRaises(PermissionError):
            self.call()
        self.ctrl.config.tier_write = 'ask'
        self.ctrl.config.tier_read = False
        for name in ('vm_show', 'vm_control'):
            with self.assertRaises(PermissionError):
                self.call(name)
        self.ctrl.config.tier_read = self.ctrl.config.allow_external_clis = True
        with self.assertRaises(PermissionError):
            self.ctrl.execute_tool('vm_control', self.args)
        self.approve.assert_not_called()
        self.run.assert_not_called()

    def test_stale_before_and_during_approval(self):
        self.rows[0]['revision'] = '3' * 32
        with self.assertRaisesRegex(ValueError, 'changed'):
            self.call()
        self.approve.assert_not_called()
        self.rows[0]['revision'] = self.args['revision']
        self.approve.side_effect = lambda **kw: self.rows[0].update(revision='4' * 32) or True
        with self.assertRaisesRegex(ValueError, 'Could not confirm'):
            self.call()
        self.assertFalse(self.changes)

    def test_full_access_still_has_no_arbitrary_commands_or_identifiers(self):
        self.mode = 'full_access'
        for changes in (dict(action='force-off'), dict(action='trash'), dict(action='--help'),
                        dict(id='../../file'), dict(path='/dev/sda'), dict(revision='--yes')):
            with self.assertRaises(ValueError):
                self.call(**(self.args | changes))
        self.run.assert_not_called()
        self.assertEqual(self.call()['state'], 'running')
        self.approve.assert_not_called()


class Console(VMFixture):
    def setUp(self):
        super().setUp()
        self.status = dict(lines=['Desktop'], dnd=False, personal=True, sharing=False)
        self.enterContext(patch('console_tui.execute', return_value=self.status))
        self.screen = Mock()
        self.view = tui.Console(self.screen)
        self.addCleanup(self.view.stop)
        self.view.set_line('/vm')
        self.view.submit()
        self.panel = self.view.panel
        self.refresh()

    def refresh(self):
        if self.panel.job is None:
            self.panel.refresh()
        self.panel.job.exception(timeout=3)
        self.panel.refresh()

    def draw(self, h=20, w=78):
        self.screen.getmaxyx.return_value = h, w
        self.screen.reset_mock()
        self.view.draw()
        for call in self.screen.addstr.call_args_list:
            y, x, text, _ = call.args
            self.assertTrue(0 <= y < h and 0 <= x and x+tui.width(text) < w)
        return ' '.join(c.args[2] for c in self.screen.addstr.call_args_list)

    def keys(self, *keys):
        for key in keys:
            self.view.key(key)
            self.draw()

    def test_keyboard_actions_filter_and_reorder(self):
        self.assertIn('Virtual Machines', self.draw())
        self.keys(*'bbbb', curses.KEY_RIGHT)
        self.assertIn('Pause', self.draw(12, 24))
        self.rows.reverse()
        self.refresh()
        self.keys(curses.KEY_DOWN, '\n')
        self.assertIn('Pause', self.draw())
        self.keys('y')
        self.refresh()
        self.assertEqual(self.changes, [['pause', 'b' * 32, '--if-revision', '1' * 32]])
        self.assertIn('Paused', self.draw())

    def test_review_paste_cancel_and_stale_target(self):
        self.keys(curses.KEY_RIGHT, curses.KEY_DOWN, '\n')
        self.assertIn('Start', self.draw())
        self.screen.get_wch.side_effect = list('[200~y\n\x1b[201~')
        self.assertTrue(self.view.read_paste())
        self.keys('\x1b', curses.KEY_RIGHT, curses.KEY_DOWN, '\n')
        self.rows[0]['revision'] = 'f' * 32
        self.refresh()
        self.keys('y')
        self.assertIn('changed', self.draw())
        self.assertFalse(self.changes)

    def test_review_requires_visible_current_information(self):
        self.rows[0].update(name='Very long ' * 8)
        self.refresh()
        self.keys(curses.KEY_RIGHT, curses.KEY_DOWN, '\n')
        self.assertIn('Enlarge', self.draw(12, 24))
        self.view.key('y')
        self.assertFalse(self.panel.working)
        self.status['sharing'] = True
        self.refresh()
        self.assertNotIn('Very long', self.draw())
        self.assertFalse(self.changes)

    def test_click_details_and_open_without_starting(self):
        self.draw()
        with patch('curses.getmouse', return_value=(0, 4, 5, 0, curses.BUTTON1_DOUBLE_CLICKED)):
            self.keys(curses.KEY_MOUSE)
        self.assertIn('Network on', self.draw())
        with patch.object(subprocess, 'Popen') as start:
            self.keys('\n')
            self.refresh()
        self.assertEqual(start.call_args.args[0], [vm.GUI, '--show', 'b' * 32])
        self.assertFalse(self.changes)
