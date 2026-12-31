# SPDX-License-Identifier: GPL-2.0-or-later
"""One set of window controls, however soon a shell names its tab. See live.py.

The compositor reads its window rules once, when a window first appears. Terminal's window can
have its shell's title by then, so a rule for the first title alone leaves the compositor's title
bar above Terminal's own header.
"""
import os
import socket
import subprocess
import threading
import time

from PIL import Image

from live import crash, env, run, sessions, start, tmux, until, work

FIRST_TITLE, SHELL_TITLE = b'Lumen Terminal\0', ' — Lumen Terminal\0'.encode()


class SlowCompositor:
    """Pass one app's messages on, and keep the answer to its new window until the shell has named it."""

    def __init__(self, name):
        self.titled_first = False
        self.go = threading.Event()
        self.go.set()
        self.listener = socket.socket(socket.AF_UNIX)
        self.listener.bind(str(work / name))
        self.listener.listen(1)
        threading.Thread(target=self.serve, daemon=True).start()

    def serve(self):
        app, _ = self.listener.accept()
        compositor = socket.socket(socket.AF_UNIX)
        compositor.connect(str(work / os.environ['WAYLAND_DISPLAY']))
        threading.Thread(target=self.relay, args=(app, compositor, self.watch), daemon=True).start()
        self.relay(compositor, app, lambda data: self.go.wait(10))

    def watch(self, data):
        if SHELL_TITLE in data:
            self.titled_first = self.titled_first or not self.go.is_set()
            self.go.set()
        elif FIRST_TITLE in data:
            self.go.clear()

    @staticmethod
    def relay(source, target, before):
        try:
            while True:
                data, fds, _, _ = socket.recv_fds(source, 65536, 28)
                if not data:
                    break
                before(data)
                sent = socket.send_fds(target, [data], fds)
                target.sendall(data[sent:])
                for fd in fds:
                    os.close(fd)
        except OSError:
            pass
        for end in (source, target):
            try:
                end.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass


def opened(name):
    """The size of a new window, from its bounds on an empty screen."""
    proc = start()
    until(sessions, 'Terminal did not open')
    time.sleep(3)
    path = f'/out/{name}.png'
    subprocess.run(['grim', path], check=True, timeout=20)
    box = Image.open(path).convert('L').point(lambda v: 255 if v > 12 else 0).getbbox()
    assert box, 'No window on the screen'
    crash(proc)
    tmux('kill-server')
    return box[2] - box[0], box[3] - box[1]


def test():
    usual = opened('titlebar-usual')
    slow = SlowCompositor('slow-wayland')
    env['WAYLAND_DISPLAY'] = 'slow-wayland'
    early = opened('titlebar-early')
    assert slow.titled_first, 'The shell did not name the window before it appeared'
    assert early == usual, f'A second title bar: the window is {early} when its title came first and {usual} otherwise'


run(test, 'Title bar')
