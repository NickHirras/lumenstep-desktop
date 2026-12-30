# SPDX-License-Identifier: GPL-2.0-or-later
"""A paused app keeps its window: run by hold-test inside a headless session of the real compositor.

A stand-in for the shell's window switcher speaks to the compositor's own socket, and the shell's real
paused_apps decides. The app is a window of another toolkit whose process is stopped as Pause stops one
that has no unit.
"""
import json
import os
import signal
import socket
import subprocess
import sys
import time

sys.path.insert(0, '/desktop')
import paused_apps

RUNTIME = os.environ['XDG_RUNTIME_DIR']
WINDOW = '''
import os, sys, time
# Its helpers, started before it has a connection of its own to share with them. Two of them never rest.
for helper in range(int(sys.argv[2]) if len(sys.argv) > 2 else 0):
    if not os.fork():
        while True:
            if helper > 1:
                time.sleep(600)
import gi
gi.require_version("Gtk", "3.0")
from gi.repository import Gtk, Gdk
w = Gtk.Window(title="Made-up app")
w.set_default_size(1200, 800)
w.add_events(Gdk.EventMask.POINTER_MOTION_MASK)
w.show_all()
Gtk.main()
'''


class Switcher:
    """What paused_apps asks of desktop/switcher.py, over the same socket."""

    def __init__(self):
        self.sock = socket.socket(socket.AF_UNIX)
        for _ in range(100):
            try:
                self.sock.connect(os.path.join(RUNTIME, 'lumen-switcher.sock'))
                break
            except OSError:
                time.sleep(0.1)
        else:
            raise SystemExit('The compositor has no socket for its windows.')
        self.buffer, self.listeners, self.snapshots, self._pid_by_id, self.live_windows = b'', [], [], {}, []

    def send(self, line):
        self.sock.sendall((line + '\n').encode())

    def snapshot_session(self, callback):
        self.snapshots.append(callback)
        self.send('session_windows')

    def minimize_view(self, view):
        self.send(f'minimize_view {view}')

    def add_windows_listener(self, callback):
        self.listeners.append(callback)

    def remove_windows_listener(self, callback):
        self.listeners.remove(callback)

    def pump(self, seconds, until=lambda: False):
        end = time.monotonic() + seconds
        while time.monotonic() < end and not until():
            self.sock.settimeout(max(0.01, min(0.2, end - time.monotonic())))
            try:
                data = self.sock.recv(65536)
            except socket.timeout:
                continue
            self.buffer += data
            while b'\n' in self.buffer:
                line, self.buffer = self.buffer.split(b'\n', 1)
                try:
                    message = json.loads(line)
                except ValueError:
                    continue
                windows = message.get('windows')
                if message.get('type') == 'session':
                    self._pid_by_id.update({w['id']: w['pid'] for w in windows if w.get('pid')})
                    for callback in self.snapshots:
                        callback(windows)
                    self.snapshots = []
                elif message.get('type') == 'windows':
                    self.live_windows = windows
                    for callback in list(self.listeners):
                        callback(list(windows))
        return until()


def state(pid):
    try:
        with open(f'/proc/{pid}/stat') as stat:
            return stat.read().rsplit(')', 1)[1].split()[0]
    except OSError:
        return None


def open_window(switcher):
    app = subprocess.Popen([sys.executable, '-c', WINDOW], env=dict(os.environ, GDK_BACKEND='wayland'),
                           stderr=subprocess.DEVNULL)
    found = []

    def look():
        switcher.snapshot_session(lambda windows: found.extend(w for w in windows if w.get('pid') == app.pid))
        switcher.pump(0.5)
        return bool(found)

    for _ in range(40):
        if look():
            return app, found[0]['id']
    raise SystemExit('The window never came up.')


def cross(pointer, times):
    """Move the pointer back and forth over where the window is."""
    for i in range(times):
        pointer.stdin.write(f'{300 + i % 600} {300 + i % 300}\n')
    pointer.stdin.flush()
    time.sleep(4)


def main():
    subprocess.run(['wlr-randr', '--output', 'HEADLESS-1', '--custom-mode', '1600x1000'], check=False)
    pointer = subprocess.Popen([sys.executable, '/desktop/pointer.py'], stdin=subprocess.PIPE, text=True)
    while not os.path.exists(os.path.join(RUNTIME, 'pointer-ready')):
        time.sleep(0.1)
    switcher = Switcher()

    # What went wrong before: a stopped window on the screen is dropped, and the app ends with it.
    app, view = open_window(switcher)
    os.kill(app.pid, signal.SIGSTOP)
    cross(pointer, 60000)
    os.kill(app.pid, signal.SIGCONT)
    try:
        app.wait(5)
    except subprocess.TimeoutExpired:
        raise SystemExit('A stopped window survived the pointer, so this test would notice nothing.')
    print('left on the screen: the compositor dropped the app')

    # Put away first, it is kept however long the pointer crosses the place.
    app, view = open_window(switcher)
    resumed, done = [], []
    paused = paused_apps.PausedApps(switcher, wake=resumed.append,
                                    resume=lambda pid, number: (resumed.append(pid), os.kill(pid, number)))
    paused.pause('', [app.pid], lambda: done.append(True))
    assert switcher.pump(3, lambda: done), 'The desktop never answered.'
    os.kill(app.pid, signal.SIGSTOP)
    minimized = lambda: any(w['id'] == view and w.get('minimized') for w in switcher.live_windows)
    assert switcher.pump(3, minimized), 'The window stayed on the screen.'
    cross(pointer, 200000)
    switcher.pump(0.5)
    assert app.poll() is None and state(app.pid) == 'T', 'The paused app did not survive.'
    assert not resumed, 'It was woken though nobody opened it.'
    print('put away: paused through 200,000 pointer moves, and still there')

    # Opening its window, as the Dock does, wakes it before anything is sent to it.
    switcher.send(f'focus_view {view}')
    assert switcher.pump(3, lambda: resumed), 'Opening the window did not wake the app.'
    assert resumed == [app.pid] and not paused.held and not switcher.listeners
    cross(pointer, 20000)
    assert app.poll() is None and state(app.pid) in ('S', 'R'), 'The app did not come back.'
    shown = lambda: any(w['id'] == view and not w.get('minimized') for w in switcher.live_windows)
    assert switcher.pump(2, shown)
    print('opened: awake again, with its window')
    app.kill()
    open('/tmp/passed', 'w').close()


def serve():
    """The desktop's end of the monitor's socket: who has a window, and the shell's own care of paused apps."""
    import select
    from capture_cli import endpoint
    from console_server import paused_unit, window_apps
    switcher = Switcher()
    paused = paused_apps.PausedApps(switcher)       # It wakes a unit through the real systemd of the account.
    listener = socket.socket(socket.AF_UNIX, socket.SOCK_SEQPACKET)
    listener.bind(str(endpoint('console')))
    listener.listen()
    while True:
        if not select.select([listener, switcher.sock], [], [], 1)[0]:
            continue
        switcher.pump(0.05)
        if not select.select([listener], [], [], 0)[0]:
            continue
        client, _ = listener.accept()
        argv, answer = json.loads(client.recv(65536))['argv'], []

        def reply(result):
            answer.append(True)
            try:
                client.send(json.dumps(dict(result=result)).encode())
            except OSError:
                pass

        if argv == ['_window_apps']:
            switcher.snapshot_session(lambda windows: reply(window_apps(windows)))
        elif argv[0] == '_app_paused':
            paused.pause(paused_unit(argv[1]), [int(pid) for pid in argv[2:]], lambda: reply({}))
        elif argv[0] == '_app_resumed':
            reply(paused.resumed(paused_unit(argv[1])) or {})
        elif argv[0] == 'open':
            # The compositor tells its windows to one listener, so a click in the Dock comes through here too.
            switcher.send(f"focus_view {next(view for view, pid in switcher._pid_by_id.items() if pid == int(argv[1]))}")
            reply({})
        else:
            reply({})
        switcher.pump(2, lambda: answer)
        client.close()


def open_view(pid):
    """Bring the window of a process back, as a click in the Dock does."""
    from capture_cli import endpoint
    shell = socket.socket(socket.AF_UNIX, socket.SOCK_SEQPACKET)
    shell.connect(str(endpoint('console')))
    shell.send(json.dumps(dict(argv=['open', str(pid)])).encode())
    shell.recv(4096)


if sys.argv[1:2] == ['serve']:
    serve()
elif sys.argv[1:2] == ['open']:
    open_view(int(sys.argv[2]))
    raise SystemExit
elif sys.argv[1:2] == ['window']:
    exec(WINDOW)
    raise SystemExit

try:
    main()
except BaseException:
    import traceback
    traceback.print_exc()       # Before the session ends and takes this process with it.
finally:
    subprocess.run(['/opt/lumen/labwc-native', '--exit'], check=False)
