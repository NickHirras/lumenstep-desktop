# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise the shell boundary, command parser and real terminal input."""
import curses
import fcntl
import json
import os
from pathlib import Path
import pty
import select
import struct
import subprocess
import tempfile
import termios
import time
import unittest
from unittest.mock import Mock, patch

import console_cli as cli
import console_tui as tui
import console_workflows as workflows
from console_server import assistant

CLIENT = Path(__file__).resolve().with_name('lumen')


class CommandTests(unittest.TestCase):
    def setUp(self):
        self.home = self.enterContext(tempfile.TemporaryDirectory())
        self.enterContext(patch.dict(os.environ, HOME=self.home, XDG_RUNTIME_DIR=self.home,
                                     WAYLAND_DISPLAY='fixture', XDG_CONFIG_HOME=self.home, TERM='xterm-256color'))

    def test_help_offline_and_json_errors(self):
        for cmd in cli.HELP:
            self.assertTrue(cli.usage([cmd])['lines'])
        for argv, code in ((['status'], 1), (['wat'], 2), (['help'], 0), (['doctor', 'session'], 0)):
            result = subprocess.run([CLIENT, *argv, '--json'], capture_output=True, timeout=5)
            self.assertEqual(result.returncode, code)
            self.assertEqual('error' in json.loads(result.stdout), bool(code))
        self.assertNotIn('\x1b', cli.clean('term\x1b[?1h'))

    def test_only_live_desktop_candidates(self):
        fetch = Mock(return_value={'windows': [{'id': 19, 'title': 'Notes', 'app_id': 'LumenEditor'}]})
        options = cli.candidates(['windows', 'tile'], fetch)
        self.assertEqual(tui.matches(options, 'notes'), [('@19', 'Notes')])
        self.assertIn('right', cli.candidates(['windows', 'tile', '@19'], fetch))
        fetch.assert_called_once_with(['windows'])
        self.assertEqual(tui.parse('/ask Why isn’t this "quoted"?'), ['ask', 'Why isn’t this "quoted"?'])
        self.assertEqual(tui.parse('/workspace switch "My Desk"'), ['workspace', 'switch', 'My Desk'])
        self.assertEqual(tui.clip('abc星def', 5), 'abc星')

    def test_agent_draft_does_not_submit(self):
        broker = Mock()
        assistant(broker, ['ask', 'Explain', 'this'])
        broker.show.assert_called_once_with(prompt='Explain this', new_thread=True)
        broker.send_prompt.assert_not_called()
        with patch.dict(os.environ, LUMEN_MCP_SESSION_TOKEN='test'):
            with self.assertRaisesRegex(RuntimeError, 'MCP'):
                cli.rpc(['windows'])

    def test_workflow_immutable_and_bounded(self):
        steps = [['open', 'Editor'], ['quiet', '30m']]
        workflows.save('Writing', steps)
        self.assertEqual(workflows.location('Writing').stat().st_mode & 0o777, 0o600)
        self.assertEqual(workflows.names(), ['Writing'])
        with self.assertRaises(ValueError):
            workflows.save('Writing', [['theme', 'dark']])
        with patch.object(cli, 'rpc') as rpc:
            self.assertEqual(cli.execute(['run', 'Writing', '--dry-run'])['steps'], steps)
            rpc.assert_not_called()
        action = Mock(side_effect=[dict(lines=['Opened']), ValueError('Unavailable')])
        with self.assertRaisesRegex(RuntimeError, 'Completed 1 of 2'):
            workflows.apply(steps, action)
        for step in (['dev', 'build'], ['ask', 'private'], ['open', '--stdin'], ['run', 'Writing'],
                     ['windows', 'move', '12', '1'], ['capture', 'record'], ['theme', 'a\nb']):
            self.assertFalse(workflows.recordable(step))
        with self.assertRaises(ValueError):
            workflows.location('../name')
        workflows.location('Writing').write_text('[["dev", "upgrade-local"]]')
        with self.assertRaises(ValueError):
            workflows.load('Writing')

    @patch('console_tui.curses.has_colors', return_value=False)
    @patch('console_tui.execute')
    def test_review_cancel_and_revalidate(self, execute, _):
        execute.return_value = dict(lines=['Desk 1'], personal=True, dnd=False, changes=['move'], revision='abc')
        screen = Mock()
        screen.getmaxyx.return_value = (20, 65)
        view = tui.Console(screen)
        view.set_line('/scene Demo')
        view.submit()
        self.assertIsNotNone(view.pending)
        view.draw()
        view.key('\x1b')
        self.assertIsNone(view.pending)
        view.set_line('/scene apply Demo')
        view.submit()
        view.key('y')
        self.assertEqual([c.args[0] for c in execute.call_args_list if c.args[0][0] == 'scene'],
                         [['scene', 'apply', 'Demo', '--dry-run']]*2 +
                         [['scene', 'apply', 'Demo', '--revision', 'abc']])
        view.set_line('/ask secret')
        view.submit()
        self.assertNotIn('secret', repr(view.history + view.rows))
        view.set_line('/')
        view.draw()
        with patch('console_tui.curses.getmouse', return_value=(0, 4, min(view.picks), 0, curses.BUTTON1_CLICKED)):
            view.mouse()
        self.assertEqual(view.line, '/status ')
        view.set_line('')
        view.actions = list(tui.actions({'tasks': {'build': 'Build the theme'}}))
        view.key('\t')
        view.draw()
        view.key('\n')
        self.assertEqual(view.line, '/dev build ')
        self.assertIsNone(view.pending)
        view.set_line('/open ')
        view.options = [('Activity Monitor', '')]
        view.complete(0)
        self.assertEqual(tui.parse(view.line), ['open', 'Activity Monitor'])

    def test_compact_terminal_paste_and_exit(self):
        master, slave = pty.openpty()
        self.addCleanup(os.close, master)
        self.addCleanup(os.close, slave)
        fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack('HHHH', 16, 44, 0, 0))
        before = termios.tcgetattr(slave)
        proc = subprocess.Popen([CLIENT], stdin=slave, stdout=slave, stderr=slave)
        self.addCleanup(proc.wait, timeout=5)
        self.addCleanup(proc.kill)

        def read_until(marker):
            data = b''
            end = time.monotonic()+4
            while marker not in data and time.monotonic() < end:
                if select.select([master], [], [], .2)[0]:
                    data += os.read(master, 8192)
            self.assertIn(marker, data[-12000:])

        read_until(b'Local tools')
        os.write(master, b'\x1b[200~/record Surprise\r/record stop\r\x1b[201~')
        read_until(b'Surprise')
        os.write(master, b'\x15/recover\r')
        read_until(b'Session recovery')
        os.write(master, b'\x04')
        self.assertEqual(proc.wait(timeout=4), 0)
        self.assertEqual(before, termios.tcgetattr(slave))
        self.assertEqual(workflows.names(), [])
