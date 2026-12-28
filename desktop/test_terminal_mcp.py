# SPDX-License-Identifier: GPL-2.0-or-later
"""Tests for `terminal_mcp.py` and Terminal's `org.lumenstep.MCP` bridge.

`terminal/tests/run_wayland_test.sh` runs `python3 test_terminal_mcp.py wayland`,
the live probe, inside a headless session.
"""
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest.mock import Mock

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import testenv
testenv.isolate(integration=__name__ == '__main__' and sys.argv[1:2] == ['wayland'])

from terminal_mcp import (
    TERMINAL_MCP_TOOLS, TIER_DRAFT, TIER_READ, activate_terminal_outcome, dispatch_terminal_mcp_tool,
    outcomes_for_terminal_mcp_tool, redact_terminal_scrollback, validate_staged_command,
)

BAD_COMMANDS = ('ls\nrm -rf x', 'ls\rrm', '\nls', 'ls\x03', 'ls\x04', '\x1b[A', 'a\x00b', 'a\tb', 'a\x7f', 'a\x85b',
                'a\x9bb', 'a\u2028b', 'ls \u202e# txt', 'ls\u200b')


class RedactionTests(unittest.TestCase):
    def test_shared_cases(self):
        for source, expected in json.loads((HERE.parent / 'terminal/tests/redaction.json').read_text('utf-8')):
            with self.subTest(source=source):
                self.assertEqual(redact_terminal_scrollback(source), expected)
                self.assertEqual(redact_terminal_scrollback(expected), expected)

    def test_control_bytes_cannot_split_a_token(self):
        self.assertEqual(redact_terminal_scrollback('ghp_01234\x0056789abc'), '[redacted]')
        self.assertEqual(redact_terminal_scrollback(None), '')
        redact_terminal_scrollback('\ud800').encode('utf-8')

    def test_large_output_is_quick(self):
        for noise in ('a' * 32768, '-token ' * 4000, 'x.' * 16000, '://' * 9000, 'A' * 30 + '\n' + '"' * 32000):
            start = time.monotonic()
            redact_terminal_scrollback(noise)
            self.assertLess(time.monotonic() - start, 2)

    def test_command_line_filter(self):
        run = subprocess.run([sys.executable, '-B', str(HERE / 'terminal_mcp.py'), '--redact'],
                             input='TOKEN=abc\nok\n', stdout=subprocess.PIPE, text=True, check=True)
        self.assertEqual(run.stdout, 'TOKEN=[redacted]\nok\n')


class CommandTests(unittest.TestCase):
    def test_rejects_anything_that_could_submit_or_hide(self):
        for raw in BAD_COMMANDS:
            with self.subTest(raw=raw), self.assertRaisesRegex(ValueError, 'single printable line'):
                validate_staged_command(raw)

    def test_limits(self):
        for raw in ('', ' \n', None, 5, ['ls']):
            with self.subTest(raw=raw), self.assertRaises(ValueError):
                validate_staged_command(raw)
        self.assertEqual(validate_staged_command('git status \r\n'), 'git status')
        self.assertEqual(validate_staged_command("echo 'é ✓' | wc -c"), "echo 'é ✓' | wc -c")
        self.assertEqual(len(validate_staged_command('a' * 1024)), 1024)
        for raw in ('a' * 1025, 'é' * 513):
            with self.assertRaisesRegex(ValueError, '1024'):
                validate_staged_command(raw)


class DispatchTests(unittest.TestCase):
    def setUp(self):
        self.base = Path(self.enterContext(tempfile.TemporaryDirectory(prefix='lumen-terminal-mcp-'))).resolve()
        self.home, self.lock = self.base / 'home', self.base / 'locked'
        self.project = self.home / 'project'
        for folder in (self.project / 'src', self.home / '.ssh', self.home / 'other'):
            folder.mkdir(parents=True)
        self.panes = [self.pane('one', self.project, active=True), self.pane('two', self.home / 'other')]
        self.context = Mock(side_effect=lambda app: dict(ok=True, window_count=1, sessions=self.panes))
        self.reply = dict(ok=True, session_id='one', text='$ make\nTOKEN=abc')
        self.perform = Mock(side_effect=lambda app, op, args: self.reply)

    def pane(self, ident, cwd, **more):
        return dict(dict(session_id=ident, title='bash', cwd=str(cwd), shell_cwd=str(cwd), active=False, running=True,
                         password_prompt_active=False, at_prompt=True), **more)

    def call(self, name, args=None, **options):
        return dispatch_terminal_mcp_tool(name, args or {}, **dict(dict(
            dbus_get_context=self.context, dbus_perform=self.perform, lock_path=self.lock, home_dir=self.home,
            allowed_roots=[self.project]), **options))

    def refused(self, pattern, name='terminal_read_scrollback', args=None, error=PermissionError, **options):
        with self.assertRaisesRegex(error, pattern):
            self.call(name, args, **options)

    def test_schemas(self):
        self.assertEqual({t['name']: t['tier'] for t in TERMINAL_MCP_TOOLS}, {
            'terminal_get_active_window': TIER_READ, 'terminal_list_sessions': TIER_READ,
            'terminal_read_scrollback': TIER_READ, 'terminal_stage_command': TIER_DRAFT})
        for tool in TERMINAL_MCP_TOOLS:
            self.assertEqual(tool['inputSchema']['type'], 'object')
            self.assertLessEqual(set(tool['inputSchema']['required']), set(tool['inputSchema']['properties']))
        json.dumps(TERMINAL_MCP_TOOLS)

    def test_lists_panes_without_secrets_in_titles(self):
        self.panes[0]['title'] = 'deploy TOKEN=abc'
        self.assertEqual(self.call('terminal_list_sessions')['sessions'][0]['title'], 'deploy TOKEN=[redacted]')
        self.assertEqual(self.call('terminal_get_active_window')['session']['session_id'], 'one')
        self.perform.assert_not_called()

    def test_read(self):
        result = self.call('terminal_read_scrollback', dict(max_lines=9000))
        self.assertEqual(result['text'], '$ make\nTOKEN=[redacted]')
        self.perform.assert_called_once_with('org.lumenstep.terminal', 'read_scrollback',
                                             dict(session_id='one', max_lines=400))
        self.refused('whole number', args=dict(max_lines='all'), error=ValueError)
        self.refused('session_id', args=dict(session_id='gone'), error=ValueError)
        self.refused('session_id', args=dict(session_id=7), error=ValueError)

    def test_stage_never_sends_a_newline(self):
        result = self.call('terminal_stage_command', dict(command='make test \n'))
        self.assertEqual((result['staged'], result['executed'], result['session_id']), ('make test', False, 'one'))
        self.perform.assert_called_once_with('org.lumenstep.terminal', 'stage_command',
                                             dict(session_id='one', command='make test'))
        self.perform.reset_mock()
        for raw in BAD_COMMANDS:
            for full_access in (False, True):
                self.refused('printable', 'terminal_stage_command', dict(command=raw), ValueError, full_access=full_access)
        self.context.reset_mock()
        self.refused('required', 'terminal_stage_command', error=ValueError, args=dict(command=''))
        self.perform.assert_not_called()

    def test_lock(self):
        self.lock.touch()
        for tool in TERMINAL_MCP_TOOLS:
            self.refused('locked', tool['name'], dict(command='ls'), full_access=True)
        self.context.assert_not_called()
        self.lock.unlink()

        def lock_during(*_args):
            self.lock.touch()
            return self.reply
        self.perform.side_effect = lock_during
        self.refused('locked')

    def test_secret_input(self):
        self.panes[0]['password_prompt_active'] = True
        for name in ('terminal_read_scrollback', 'terminal_stage_command'):
            self.refused('awaiting secret input', name, dict(command='ls'), full_access=True)
        self.perform.assert_not_called()
        # The prompt can appear between the listing and the request.
        self.panes[0]['password_prompt_active'] = False
        self.reply = dict(ok=False, password_prompt_active=True, error='x')
        self.refused('awaiting secret input')

    def test_credential_folders(self):
        for folder in (self.home / '.ssh', self.home / '.ssh/keys', self.home / '.gnupg', self.home / 'x/.aws'):
            for key in ('cwd', 'shell_cwd'):
                self.panes[0] = self.pane('one', self.project, active=True) | {key: str(folder)}
                for name in ('terminal_read_scrollback', 'terminal_stage_command'):
                    self.refused('credential folder', name, dict(command='ls'), full_access=True)
        self.perform.assert_not_called()

    def test_folder_scope(self):
        self.panes[0]['cwd'] = str(self.project / 'src')
        self.call('terminal_read_scrollback')
        for args in (dict(session_id='two'), dict(session_id='two', command='ls')):
            self.refused('attached folders', 'terminal_stage_command' if 'command' in args else 'terminal_read_scrollback', args)
        self.assertTrue(self.call('terminal_read_scrollback', dict(session_id='two'), full_access=True)['ok'])
        self.assertTrue(self.call('terminal_read_scrollback', dict(session_id='two'), allowed_roots=None)['ok'])
        self.refused('attached folders', allowed_roots=[])
        # A link inside the project does not widen the scope.
        (self.project / 'link').symlink_to(self.home / 'other')
        self.panes[0]['cwd'] = str(self.project / 'link')
        self.refused('attached folders')
        self.panes[0]['cwd'] = ''
        self.refused('unknown', allowed_roots=None)
        self.assertTrue(self.call('terminal_read_scrollback', full_access=True)['ok'])

    def test_folder_is_checked_again_after_the_read(self):
        self.reply['cwd'] = str(self.home / '.ssh')
        self.refused('credential folder')

    def test_terminal_problems(self):
        self.reply = dict(ok=False, error='Terminal pane is running a program.')
        self.refused('running a program', 'terminal_stage_command', dict(command='ls'), RuntimeError)
        self.reply = None
        self.refused('not open', error=RuntimeError)
        self.context.side_effect = lambda app: None
        self.refused('not open', 'terminal_list_sessions', error=RuntimeError)
        self.refused('Unhandled', 'terminal_run_command', error=ValueError)

    def test_outcome_chip(self):
        result = self.call('terminal_stage_command', dict(command='ls'))
        chip, = outcomes_for_terminal_mcp_tool('terminal_stage_command', {}, result)
        self.assertEqual(chip, dict(label='Open in Terminal', action='open_terminal', app='Terminal', session_id='one'))
        self.assertEqual(outcomes_for_terminal_mcp_tool('terminal_stage_command', {}, dict(ok=False)), [])
        self.assertEqual(outcomes_for_terminal_mcp_tool('terminal_read_scrollback', {}, dict(ok=True)), [])

        desktop, mcp = Mock(), Mock()
        mcp._dbus_app_mcp_perform.return_value = dict(ok=True)
        self.assertTrue(activate_terminal_outcome(chip, desktop=desktop, mcp=mcp)['ok'])
        mcp._dbus_app_mcp_perform.assert_called_once_with('org.lumenstep.terminal', 'focus_session', dict(session_id='one'))
        desktop.open.assert_not_called()
        mcp._dbus_app_mcp_perform.return_value = dict(ok=False, error='gone')
        self.assertEqual(activate_terminal_outcome(chip, desktop=desktop, mcp=mcp)['error'], 'gone')
        mcp._dbus_app_mcp_perform.return_value = None
        self.assertTrue(activate_terminal_outcome(chip, desktop=desktop, mcp=mcp)['ok'])
        desktop.open.assert_called_once_with('Terminal')
        self.assertFalse(activate_terminal_outcome(chip)['ok'])


def run_live_bridge_test(exporter: str) -> None:
    """Drive the real Terminal over D-Bus. `exporter` picks who answers: the app itself or LumenMenus.bundle."""
    from dictation import _NativeDictationTarget
    from lumen_mcp import MCPController

    run_dir, home = Path(os.environ['LUMEN_RUN']), Path.home()
    project = home / 'project'
    (home / '.ssh').mkdir(mode=0o700)
    project.mkdir()
    (home / '.bashrc').write_text("PS1='\\w $ '\n")
    handoffs: list[dict] = []
    server = socket.socket(socket.AF_UNIX)
    server.bind(str(run_dir / 'lumen-assistant.sock'))
    server.listen()

    def assistant() -> None:
        while True:
            conn, _ = server.accept()
            with conn, conn.makefile('rb') as lines:
                # Like the broker, greet first, with more than a socket buffer holds.
                conn.sendall(json.dumps(dict(op='state', pad='x' * 600_000)).encode() + b'\n')
                handoffs.extend(json.loads(line) for line in lines)
    threading.Thread(target=assistant, daemon=True).start()

    # Dictation's questions are answered to the shell alone, and to a test that asks for it.
    env = dict(os.environ, SHELL='/bin/bash', LUMEN_DICTATION_TEST='1')
    env.pop('LUMEN_APP_ID', None)
    if exporter == 'menus':
        env['LUMEN_APP_ID'] = 'org.lumenstep.terminal'
    procs = [subprocess.Popen(['/opt/lumen/gpbs', '--no-fork'], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)]
    with open('/out/terminal.log', 'w') as log:
        procs.append(subprocess.Popen([
            '/opt/LumenTerminal.app/LumenTerminal', '-GSBackend', 'libgnustep-wayland',
            '-GSTheme', '/work/build/Lumen.theme', '-GSSuppressAppIcon', 'YES', '-NSInterfaceStyleDefault',
            'NSWindows95InterfaceStyle', '-NSMenuInterfaceStyle', 'NSWindows95InterfaceStyle',
            f'--working-directory={project}'], env=env, stdout=log, stderr=log))
    ctrl = MCPController(None, runtime_dir=run_dir, personal=False)
    context, perform = ctrl._dbus_app_mcp_get_context, ctrl._dbus_app_mcp_perform
    app = 'org.lumenstep.terminal'

    def tool(name, **args):
        return dispatch_terminal_mcp_tool(name, args, dbus_get_context=context, dbus_perform=perform,
                                          lock_path=run_dir / 'locked', home_dir=home, allowed_roots=[project])

    def active():
        return next((p for p in (context(app) or {}).get('sessions') or [] if p['active']), {})

    def until(ready, what, seconds=12):
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            if found := ready():
                return found
            time.sleep(0.1)
        subprocess.run(['grim', '/out/failure.png'])
        raise AssertionError(f'{what}: {json.dumps(context(app))[:1500]}')

    def key(*args):
        subprocess.run(['wtype', *args], check=True)

    def refused(pattern, name, **args):
        try:
            tool(name, **args)
        except (PermissionError, RuntimeError, ValueError) as exc:
            assert pattern in str(exc), exc
        else:
            raise AssertionError(f'{name} was not refused')

    try:
        until(lambda: active().get('at_prompt'), 'no prompt')
        seen = context(app)
        assert seen['ok'] and seen['app_id'] == app and seen['active_session_id'] == active()['session_id'], seen
        assert active()['cwd'] == str(project) and active()['cols'] > 20 and active()['last_exit_code'] is None, active()
        with open(f"/proc/{procs[1].pid}/maps") as maps:
            assert ('LumenMenus.bundle' in maps.read()), 'LumenMenus.bundle is not loaded'

        # --- Read ---
        # The token crosses the right edge, so a split at the wrap would leak its end.
        key('-k', 'Shift_L')
        pad = active()['cols'] - 12
        (project / 'out.txt').write_text('x' * pad + ' ghp_' + 'Z9' * 18 + '\nTOKEN=abc123\nplain result\n')
        key('-d', '15', 'cat out.txt', '-k', 'Return')
        text = until(lambda: (t := tool('terminal_read_scrollback')['text']).count('plain result') and t, 'no output')
        raw = perform(app, 'read_scrollback', {})['text']
        for output in (text, raw):
            assert 'Z9' not in output and 'abc123' not in output and '[redacted]' in output, output
        assert not text.endswith('\n') and tool('terminal_read_scrollback', max_lines=2)['line_count'] == 2, text
        assert perform(app, 'read_scrollback', dict(max_lines=99999))['ok']
        assert not perform(app, 'read_scrollback', dict(session_id='nope'))['ok']
        assert not perform(app, 'run_command', dict(command='id'))['ok']

        # --- Stage ---
        marker = project / 'staged-command-ran'
        for bad in ('touch ran\nid', 'touch ran\r', 'touch ran\x03', '\x1b[A', 'a\x7f', '', 'x' * 1025):
            if bad.rstrip() != 'touch ran':
                assert not perform(app, 'stage_command', dict(command=bad))['ok'], bad
        staged = tool('terminal_stage_command', command=f'touch {marker.name}')
        assert staged['ok'] and staged['executed'] is False, staged
        # A Return that was meant for another window arrives with the focus change.
        key('-k', 'Return')
        until(lambda: tool('terminal_read_scrollback')['text'].endswith(f'$ touch {marker.name}'), 'not on the prompt')
        time.sleep(1.2)
        assert not marker.exists(), 'A staged command ran'
        subprocess.run(['grim', '/out/staged-command.png'], check=True)
        key('-k', 'Return')
        until(marker.exists, 'Return did not run the command')
        until(lambda: active().get('at_prompt'), 'no prompt')

        # --- Panes ---
        first = active()['session_id']
        key('-M', 'ctrl', '-M', 'shift', '-k', 'd', '-m', 'shift', '-m', 'ctrl')
        until(lambda: active().get('session_id') not in (None, first) and active().get('at_prompt'), 'no split')
        chip, = outcomes_for_terminal_mcp_tool('terminal_stage_command', {}, staged)
        assert activate_terminal_outcome(chip, mcp=ctrl)['ok'] and active()['session_id'] == first
        assert len(tool('terminal_list_sessions')['sessions']) == 2

        # --- Hidden input ---
        # Voice Dictation asks the pane that has the keyboard. The other pane stays at its prompt.
        hides_text = lambda: _NativeDictationTarget.hides_text(procs[1].pid)
        assert not hides_text(), 'Dictation is refused at a prompt'
        key('-d', '15', "stty -echo; read -r -p 'Password: ' secret; stty echo", '-k', 'Return')
        until(lambda: active().get('password_prompt_active') is True, 'echo off went unnoticed')
        assert hides_text() is True, 'Dictation would type into a password'
        for name, args in (('read_scrollback', {}), ('stage_command', dict(command='ls'))):
            reply = perform(app, name, args)
            assert not reply['ok'] and 'secret input' in reply['error'] and 'text' not in reply, reply
        refused('secret input', 'terminal_read_scrollback')
        refused('secret input', 'terminal_stage_command', command='ls')
        key('-M', 'ctrl', '-M', 'shift', '-k', 'a', '-m', 'shift', '-m', 'ctrl')
        time.sleep(0.6)
        assert not handoffs, 'Shared output during a password prompt'
        key('-d', '15', 'hunter2', '-k', 'Return')
        until(lambda: active().get('at_prompt'), 'no prompt')
        assert 'hunter2' not in tool('terminal_read_scrollback')['text']
        assert not hides_text(), 'Dictation is refused after the password'

        # --- Folder scope ---
        key('-d', '15', 'cd ~/.ssh', '-k', 'Return')
        until(lambda: active()['cwd'].endswith('.ssh'), 'no folder change')
        refused('credential folder', 'terminal_read_scrollback')
        key('-d', '15', 'cd /tmp', '-k', 'Return')
        until(lambda: active()['cwd'] == '/tmp', 'no folder change')
        refused('attached folders', 'terminal_stage_command', command='ls')
        key('-d', '15', 'cd ~/project; clear; cat out.txt', '-k', 'Return')
        until(lambda: active()['cwd'] == str(project), 'no folder change')

        # --- Ask Assistant ---
        time.sleep(0.4)
        key('-M', 'ctrl', '-M', 'shift', '-k', 'a', '-m', 'shift', '-m', 'ctrl')
        handoff = until(lambda: handoffs and handoffs[0], 'nothing was handed over')
        assert handoff['op'] == 'stage_attachment' and handoff['auto_send'] is False, handoff
        assert 'plain result' in handoff['prompt'] and 'abc123' not in handoff['prompt'], handoff
        assert 'Z9' not in handoff['prompt'] and len(handoffs) == 1, handoffs
        Path('/out/handoff.json').write_text(json.dumps(handoff, indent=1))

        # --- Lock ---
        for lock in (run_dir / 'locked', run_dir / 'lumen/locked'):
            lock.parent.mkdir(exist_ok=True)
            lock.touch()
            for reply in (context(app), perform(app, 'list_sessions'), perform(app, 'stage_command', dict(command='ls'))):
                assert reply['ok'] is False and reply['error'] == 'Session is locked.', reply
                assert not reply.get('window_title') and 'sessions' not in reply, reply
            lock.unlink()
        assert context(app)['ok']
        Path(f'/out/passed-{exporter}').touch()
    finally:
        for proc in procs:
            proc.terminate()
        subprocess.run(['/opt/lumen/labwc-native', '--exit'], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


if __name__ == '__main__':
    if sys.argv[1:2] == ['wayland']:
        run_live_bridge_test(sys.argv[2])
    else:
        unittest.main()
