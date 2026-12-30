# SPDX-License-Identifier: GPL-2.0-or-later
"""Show in Terminal: from a process's terminal to its tab, in the real app with the real tmux.

    test_show_tty.py APP [exporter] [Terminal's own arguments...]

Runs in a disposable container on a private bus and display. run_tests.sh starts it under
Xvfb. run_wayland_test.sh starts it in a headless session, where it types as well, with
Terminal (`app`) or LumenMenus.bundle (`menus`) answering on the bus.
"""
import json
import os
from pathlib import Path
import pty
import signal
import subprocess
import sys
import time
import uuid

assert os.path.exists('/run/.containerenv'), 'This test starts and ends sessions. Run it in its container.'
assert os.environ.get('TMUX_TMPDIR') and os.environ.get('XDG_RUNTIME_DIR'), 'Use folders of its own'

BUS, PATH, INTERFACE = 'org.lumenstep.terminal', '/org/lumenstep/terminal', 'org.lumenstep.MCP'
app, exporter, app_args = sys.argv[1], (sys.argv[2:3] or ['app'])[0], sys.argv[3:]
types = bool(os.environ.get('WAYLAND_DISPLAY'))
env = dict(os.environ, SHELL='/bin/bash')
env.pop('LUMEN_APP_ID', None)
if exporter == 'menus':
    env['LUMEN_APP_ID'] = BUS
log = open(os.environ.get('SHOW_TTY_LOG', os.devnull), 'a')
work = Path(os.environ['XDG_RUNTIME_DIR'])
running = []

from gi.repository import Gio, GLib  # noqa: E402  (after the checks above)
bus = Gio.bus_get_sync(Gio.BusType.SESSION)


def call(method, args=None):
    try:
        reply = bus.call_sync(BUS, PATH, INTERFACE, method, args, GLib.VariantType('(s)'),
                              Gio.DBusCallFlags.NO_AUTO_START, 15000, None)
    except GLib.Error:
        return None
    return json.loads(reply.unpack()[0])


def show(tty, **extra):
    args = json.dumps(dict(tty=tty, **extra))
    return call('Perform', GLib.Variant('(ss)', ('show_tty', args)))


def sessions():
    return (call('GetContext') or {}).get('sessions') or []


def active():
    return next((pane['session_id'] for pane in sessions() if pane['active']), None)


def until(ready, what, seconds=20):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        if found := ready():
            return found
        time.sleep(0.1)
    raise AssertionError(f'{what}: {json.dumps(call("GetContext"))[:1500]}\n{tmux("list-sessions")}')


def start(*args):
    proc = subprocess.Popen([app, *app_args, *args], env=env, stdout=log, stderr=log)
    running.append(proc)
    return proc


def crash(proc):
    """End the app and keep its sessions, as a crash does. The next start restores its windows."""
    proc.kill()
    proc.wait()
    until(lambda: not call('GetContext') and not tmux('list-clients'), 'Terminal is still there')


def tmux(*args):
    return subprocess.run(['tmux', '-L', 'lumenstep-terminal', *args], capture_output=True, text=True).stdout.strip()


def tty_of(pid):
    """What Activity Monitor reads: the controlling terminal in field 7 of stat."""
    fields = Path(f'/proc/{pid}/stat').read_text().rpartition(')')[2].split()
    number = int(fields[4])
    return f'/dev/pts/{(number & 0xff) | ((number >> 12) & 0xfff00)}' if number else ''


def process_in(sid):
    """Start a program in the session's shell, and return its terminal."""
    mark = work / uuid.uuid4().hex
    tmux('send-keys', '-t', f'{sid}:', f'sleep 900 & echo $! >{mark}', 'Enter')
    pid = until(lambda: mark.exists() and mark.read_text().strip(), 'nothing ran')
    assert Path(f'/proc/{pid}/comm').read_text() == 'sleep\n'
    return tty_of(pid)


def detached():
    """A session no tab shows."""
    sid = str(uuid.uuid4()).upper()
    tmux('new-session', '-d', '-s', sid)
    assert sid in tmux('list-sessions', '-F', '#{session_name}'), 'no detached session'
    return sid


def clients():
    return tmux('list-clients', '-F', '#{client_pid} #{session_name}')


def in_front(sid, tty):
    until(lambda: active() == sid, f'{sid} is not in front')
    if types:
        mark = work / uuid.uuid4().hex
        time.sleep(0.4)
        subprocess.run(['wtype', '-s', '150', '-d', '15', f'tty >{mark}', '-k', 'Return'], check=True)
        until(lambda: mark.exists() and mark.read_text().strip() == tty, 'the pane does not have the keyboard')


def refused(reply, *words):
    assert reply and reply['ok'] is False and set(reply) == {'ok', 'error'}, reply
    said = reply['error']
    assert said.endswith('.') and all(word in said for word in words), said
    for private in ('tmux', 'tty', 'pts', 'D-Bus', 'pid', 'session_id'):
        assert private not in said, said


NO_TAB = 'Terminal has no tab for this process'
UNCLEAR = 'could not tell which tab'


def test():
    terminal = start()
    first = until(active, 'no first tab')
    first_tty = until(lambda: len(clients().splitlines()) == 1 and process_in(first), 'no shell')

    # Nobody shows this session yet, so it opens in a tab of its own.
    second = detached()
    second_tty = process_in(second)
    assert second_tty != first_tty
    assert show(second_tty) == dict(ok=True, session_id=second, shown='reopened')
    in_front(second, second_tty)
    assert {p['session_id'] for p in sessions()} == {first, second}
    until(lambda: len(clients().splitlines()) == 2, 'the session is not attached')

    # Now both are open, and going there and back changes no more than the tab.
    before = clients()
    for sid, tty in ((first, first_tty), (second, second_tty), (second, second_tty), (first, first_tty)):
        assert show(tty) == dict(ok=True, session_id=sid, shown='open')
        in_front(sid, tty)
    # The program that connects the tab to its session has a terminal too.
    client = next(line.split()[0] for line in before.splitlines() if line.endswith(second))
    assert show(tty_of(client)) == dict(ok=True, session_id=second, shown='open')
    in_front(second, second_tty)
    assert clients() == before and len(sessions()) == 2

    # A pane beside another in the same tab. Only a keyboard can split one.
    if types:
        subprocess.run(['wtype', '-M', 'ctrl', '-M', 'shift', '-k', 'd', '-m', 'shift', '-m', 'ctrl'], check=True)
        pane = until(lambda: (now := active()) not in (None, second) and now, 'no split')
        pane_tty = until(lambda: pane in clients() and process_in(pane), 'no shell in the split')
        for sid, tty in ((second, second_tty), (pane, pane_tty), (first, first_tty), (pane, pane_tty)):
            assert show(tty) == dict(ok=True, session_id=sid, shown='open')
            in_front(sid, tty)
        tmux('kill-session', '-t', f'={pane}')
        until(lambda: pane not in clients(), 'the pane is still attached')
        assert show(pane_tty)['ok'] is False
        assert show(second_tty)['ok']
        in_front(second, second_tty)

    # A terminal of another app, and one that does not exist.
    pid, master = pty.fork()
    if not pid:
        os.execvp('sleep', ['sleep', '900'])
    time.sleep(0.2)
    other_tty = tty_of(pid)
    assert other_tty.startswith('/dev/pts/')
    for tty in (other_tty, '/dev/pts/999999'):
        refused(show(tty), NO_TAB)
    os.kill(pid, signal.SIGKILL)
    os.waitpid(pid, 0)
    os.close(master)

    # Only the plain path of a terminal is looked up.
    for bad in ('', '/dev/pts/', '/dev/pts', '/dev/tty1', 'pts/3', '/dev/pts/-1', '/dev/pts/3 ', ' ' + first_tty, first_tty + '\n',
                first_tty + '/', '/dev/pts/../pts/3', '/dev/pts/3;id', '/dev/pts/#{session_name}', '/dev/pts/\u0663',
                '/dev/pts/' + '1' * 40, 3, None, [first_tty], dict(tty=first_tty)):
        refused(show(bad), UNCLEAR)
    refused(call('Perform', GLib.Variant('(ss)', ('show_tty', '{}'))), UNCLEAR)
    refused(call('Perform', GLib.Variant('(ss)', ('show_tty', 'not json'))), UNCLEAR)

    # A session another Terminal shows is not taken away from it.
    third = detached()
    third_tty = process_in(third)
    pid, master = pty.fork()
    if not pid:
        os.execvpe('tmux', ['tmux', '-L', 'lumenstep-terminal', 'attach-session', '-t', f'={third}'],
                   dict(os.environ, TERM='xterm'))
    until(lambda: third in clients(), 'the other window did not attach')
    held = clients()
    refused(show(third_tty), 'open in a Terminal window')
    assert clients() == held and active() == second
    os.kill(pid, signal.SIGKILL)
    os.waitpid(pid, 0)
    os.close(master)
    until(lambda: third not in clients(), 'the other window is still attached')

    # A locked screen shows nothing.
    lock = work / 'locked'
    lock.touch()
    assert show(first_tty) == dict(ok=False, error='Session is locked.')
    lock.unlink()
    assert active() == second

    # At launch, the windows come back first. The tab in front was the second.
    crash(terminal)
    terminal = start('--show-tty', first_tty)
    in_front(first, first_tty)
    assert {p['session_id'] for p in sessions()} == {first, second}
    crash(terminal)
    # The third is in no window.
    terminal = start(f'--show-tty={third_tty}')
    in_front(third, third_tty)
    assert {p['session_id'] for p in sessions()} == {first, second, third}
    # Nothing to show, nonsense or nothing at all: the same as without the argument.
    for args in (['--show-tty', '/dev/pts/999999'], ['--show-tty=/etc/passwd'], ['--show-tty']):
        crash(terminal)
        terminal = start(*args)
        in_front(third, third_tty)
        assert {p['session_id'] for p in sessions()} == {first, second, third}, args

    # A command window has no session, but knows its own terminal. The argument does not
    # make a command of itself, and after -e it belongs to the command.
    crash(terminal)
    mark = work / 'command'
    terminal = start('-e', 'sh', '-c', 'echo $$ "$@" >"$0"; exec sleep 900', str(mark), '--show-tty', first_tty)
    pid, *rest = until(lambda: mark.exists() and mark.read_text().split(), 'the command did not run')
    assert rest == ['--show-tty', first_tty]
    only, = until(sessions, 'no command window')
    assert show(tty_of(pid)) == dict(ok=True, session_id=only['session_id'], shown='open')
    assert len(sessions()) == 1


try:
    test()
    print(f'Show in Terminal tests passed ({exporter})')
finally:
    for proc in running:
        if proc.poll() is None:
            proc.kill()
    tmux('kill-server')
