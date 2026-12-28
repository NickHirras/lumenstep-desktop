# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise the shell boundary, command parser and real terminal input."""
from contextlib import chdir
import curses
import fcntl
import json
import os
from pathlib import Path
import pty
import select
import socket
import struct
import subprocess
import tempfile
import termios
import time
import unittest
from unittest.mock import Mock, patch
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import console_art as art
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

    def test_open_worktrees_uses_one_explicit_path(self):
        root = Path(self.home) / 'Project with spaces'
        with patch.object(sys.stdin, 'isatty', return_value=True), patch.object(sys.stdout, 'isatty', return_value=True), \
                patch.object(tui, 'run', return_value=0) as run:
            self.assertEqual(cli.main(['dev', 'git', 'worktrees', str(root)]), 0)
            run.assert_called_once_with(worktrees=root)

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
        review = 'Save   旅行予定.md'
        self.assertEqual(''.join(tui.wrap(review, 6, preserve=True)), review)

    def test_bash_completes_power_commands(self):
        script = ('PATH="$1:$PATH"; . "$1/lumen.bash"; COMP_WORDS=(lumen power "${@:2}"); '
                  'COMP_CWORD=$((${#COMP_WORDS[@]}-1)); _lumen_complete; echo "${COMPREPLY[*]}"')
        for words, expected in ((['k'], 'kbd-brightness keep-unlocked'), (['awake', 'a'], 'agents'),
                                (['saver', ''], 'on off'), (['keep-unlocked', '1h', '--'], '--dry-run')):
            result = subprocess.run(['bash', '-c', script, '-', CLIENT.parent, *words],
                                    capture_output=True, text=True, timeout=5)
            self.assertEqual(result.stdout.strip(), expected)

    def test_ssh_login_finds_only_an_unambiguous_desktop(self):
        runtime = Path(self.home)
        servers = []
        for name in ('a', 'b', 'stale'):
            server = socket.socket(socket.AF_UNIX, socket.SOCK_SEQPACKET)
            self.addCleanup(server.close)
            server.bind(str(runtime/f'lumen-console-{name}.sock'))
            if name != 'stale':
                server.listen()
            servers.append(server)
        servers[2].close()
        with patch.dict(os.environ, SSH_CONNECTION='192.0.2.1 1 192.0.2.2 22'):
            self.assertEqual(cli._address(), cli.endpoint('console'))
            del os.environ['WAYLAND_DISPLAY']
            with self.assertRaisesRegex(RuntimeError, 'Several'):
                cli._address()
            servers[1].close()
            self.assertEqual(cli._address(), runtime/'lumen-console-a.sock')
            servers[0].close()
            with self.assertRaisesRegex(RuntimeError, 'No LumenStep desktop'):
                cli._address()
        os.environ.pop('WAYLAND_DISPLAY', None)
        with patch.dict(os.environ):
            os.environ.pop('SSH_CONNECTION', None)
            with self.assertRaisesRegex(ValueError, 'Wayland'):
                cli._address()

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
        execute.return_value = dict(lines=['Workspace 1'], personal=True, dnd=False, changes=['move'], revision='abc')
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

    def test_light_settles_and_respects_motion_changes(self):
        with patch.dict(os.environ, LUMEN_REDUCED_MOTION='NO'):
            light = art.Light(True)
            light.trigger()
            start = light.start
            age = light.sample(start + 1 / art.OMEGA)
            self.assertEqual(art.glow(age, 0), 3)
            self.assertEqual(art.glow(age, 1), 0)
            self.assertIsNone(light.sample(start + 1))
            self.assertIsNone(light.start)
            light.trigger()
            (Path(self.home)/'lumen-reduced-motion').touch()
            self.assertIsNone(light.sample(time.monotonic()))
            self.assertIsNone(light.start)
            (Path(self.home)/'lumen-reduced-motion').unlink()
            os.environ['LUMEN_REDUCED_MOTION'] = 'YES'
            light.trigger()
            self.assertIsNone(light.start)

    @patch('console_tui.execute')
    def test_shortcut_columns_and_idle_wait(self, execute):
        execute.return_value = dict(lines=['Workspace 1'], dnd=False, personal=True)
        screen = Mock()
        screen.getmaxyx.return_value = (30, 118)
        with patch.dict(os.environ, NO_COLOR='1'):
            view = tui.Console(screen)
            view.draw()
            self.assertFalse(view.palette.rich)
            self.assertIsNone(view.sweep.start)
            for x, expected in ((5, '/windows '), (65, '/doctor ')):
                event = (0, x, min(view.picks), 0, curses.BUTTON1_CLICKED)
                with patch('console_tui.curses.getmouse', return_value=event):
                    view.mouse()
                self.assertEqual(view.line, expected)
            view.set_line('')
            screen.get_wch.return_value = '\x04'
            self.assertEqual(view.loop(), 0)
            screen.timeout.assert_called_once_with(-1)
            execute.assert_called_once_with(['status'])

    @patch('console_tui.execute')
    def test_animation_paints_never_requery_or_move_targets(self, execute):
        execute.return_value = dict(lines=['Workspace 1'], dnd=False, personal=True)
        screen = Mock()
        screen.getmaxyx.return_value = (30, 118)
        with patch.dict(os.environ, LUMEN_REDUCED_MOTION='NO'), \
                patch.multiple(curses, COLORS=256, COLOR_PAIRS=256, create=True), \
                patch('curses.has_colors', return_value=True), patch('curses.use_default_colors'), \
                patch('curses.init_pair'), patch('curses.color_pair', side_effect=lambda i: i):
            os.environ.pop('NO_COLOR', None)
            view = tui.Console(screen)
            view.set_line('/open ')
            with patch('console_tui.candidates', return_value=['First', 'Second']) as fetch:
                view.draw()
                view.key(curses.KEY_DOWN)
                view.draw()
                targets = view.picks.copy()
                self.assertIsNotNone(view.focus.start)
                with patch('time.monotonic', return_value=view.focus.start+1):
                    view.draw()
                self.assertEqual(targets, view.picks)
                self.assertIsNone(view.focus.start)
                self.assertIsNone(view.sweep.start)
                fetch.assert_called_once()
                view.key('\t')
                self.assertEqual(view.line, '/open Second ')
                execute.assert_called_once()
                self.assertLess(len(view.palette.pairs), 256)
                execute.return_value['reduced_motion'] = True
                view.status()
                view.append(['Recorded'])
                view.set_line('/')
                view.draw()
                self.assertIsNone(view.sweep.start)
                self.assertIsNone(view.focus.start)

    @patch('console_tui.curses.has_colors', return_value=False)
    def test_composer_targets_and_text_only_mentions(self, _):
        screen = Mock()
        screen.getmaxyx.return_value = (16, 54)
        view = tui.Console(screen)
        # The checkout has a music folder too. Search only the disposable home.
        self.enterContext(chdir(self.home))
        folder = Path(self.home)/"Nora's Music"
        folder.mkdir()
        (Path(self.home)/'.hidden').mkdir()
        view.set_line('@fold')
        view.draw()
        view.key('\t')
        self.assertEqual(view.line, '/files @')
        self.assertNotIn('.hidden', repr(view.suggest()))
        view.set_line('/files @music')
        view.draw()
        view.key('\t')
        self.assertEqual(tui.parse(view.line), ['files', str(folder)])
        options = cli.candidates(['open'], lambda _: dict(apps=[dict(id='desk.text', name='Text Editor')]),
                                 reference=True)
        self.assertEqual(tui.matches(options, 'editor'), [('@desk.text', 'Text Editor')])
        view.set_line('/ask How about @window:Notes')
        with patch('console_tui.rpc', return_value={'windows': [
                dict(app='Editor', id=12, title='My Notes.md')]}) as fetch:
            view.draw()
            view.draw()
            fetch.assert_called_once_with(['windows'])
            view.key('\t')
        self.assertEqual(view.line, '/ask How about Editor (window @12) ')
        self.assertNotIn('My Notes', view.line)
        self.assertFalse(view.history or view.pending)
        view.set_line('/ask someone@example.org')
        self.assertFalse(view.suggest())
        view.set_line('/scene edit Test document "private note.txt"')
        with patch('console_tui.execute', return_value=dict(lines=['Change'], personal=True, dnd=False)):
            view.submit()
        self.assertNotIn('private note', repr(view.history + view.rows))
        with patch('console_cli.rpc') as rpc:
            cli.execute(['scene', 'edit', 'Test', 'document', 'note.md'])
            rpc.assert_called_once_with(['scene', 'edit', 'Test', 'document', str(Path.cwd()/'note.md')])

    @patch('console_tui.curses.has_colors', return_value=False)
    def test_trigger_requires_review_and_runs_the_reviewed_steps(self, _):
        workflows.save('Writing', [['theme', 'light']])
        view = tui.Console(Mock())
        with patch('console_tui.subscribe') as subscribe, patch('console_tui.receive') as receive:
            view.set_line('/trigger windows Writing')
            view.submit()
            view.key('\n')
            subscribe.assert_not_called()
            workflows.handle(['insert', 'Writing', '2', 'open', 'Editor'])
            receive.side_effect = [dict(windows=[]), dict(windows=[dict(id=1)])]
            view.key('y')
            subscribe.assert_called_once_with('windows')
            with patch('console_tui.execute', return_value=dict(lines=['Light'])) as run:
                view.refresh()
                run.assert_called_once_with(['theme', 'light'])
            view.key('\x1b')
            subscribe.return_value.close.assert_called_once()
            self.assertIsNone(view.live)
        with patch.dict(os.environ, LUMEN_MCP_SESSION_TOKEN='fixture'):
            with self.assertRaisesRegex(RuntimeError, 'MCP'):
                cli.subscribe('jobs')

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
            end = time.monotonic()+20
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
