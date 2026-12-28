# SPDX-License-Identifier: GPL-2.0-or-later
"""Drive the real Assistant for desktop/assistant-resize-test. The broker here is a stand-in."""
import io
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import threading
import time

import testenv

testenv.isolate(integration=True)

PROMPT = ('Build updated packages, install them on this computer, and then make a disc image '
          'from the same packages for the other computer on my desk')


def message(n: int, role: str, text: str, **extra) -> dict:
    return {'id': f'm{n}', 'role': role, 'provider': 'claude', 'text': text, **extra}


def thread(n: int, title: str, messages: list) -> dict:
    return {'id': f't-{n}', 'numeric_id': n, 'title': title, 'provider': 'claude', 'messages': messages}


def main(out: Path) -> None:
    from PIL import Image

    # Enough replies that laying them out takes longer than the pointer needs for its next step.
    talk = thread(1, PROMPT, [m for n in range(0, 24, 2) for m in (
        message(n, 'user', PROMPT), message(n + 1, 'assistant', f'{PROMPT}. ' * 6))])
    empty = thread(2, 'New Thread', [])
    server = socket.socket(socket.AF_UNIX)
    server.bind(os.path.join(os.environ['XDG_RUNTIME_DIR'], 'lumen-assistant.sock'))
    server.listen()
    app = subprocess.Popen(['/out/LumenAssistant.app/LumenAssistant', '-GSBackend', 'libgnustep-wayland',
                            '-GSTheme', '/work/build/Lumen.theme', '-GSSuppressAppIcon', 'YES'],
                           stderr=(out / 'app.log').open('w'))
    server.settimeout(15)
    broker, _ = server.accept()
    threading.Thread(target=lambda: [None for _ in iter(lambda: broker.recv(4096), b'')], daemon=True).start()

    def show(active: dict) -> None:
        state = {'op': 'state', 'threads': [talk, empty], 'active_thread_id': active['id'], 'raise_window': True,
                 'providers': [{'id': 'claude', 'name': 'Claude Code', 'installed': True, 'authState': 'signed_in'}]}
        broker.sendall(json.dumps(state).encode() + b'\n')

    def screen(name: str) -> Image.Image:
        png = subprocess.check_output(['grim', '-'])
        (out / f'{name}.png').write_bytes(png)
        return Image.open(io.BytesIO(png)).convert('RGB')

    pointer = subprocess.Popen([sys.executable, '-B', str(Path(__file__).with_name('pointer.py'))],
                               stdin=subprocess.PIPE, text=True)

    def point(command: str, pause: float = 0.02) -> None:
        print(command, file=pointer.stdin, flush=True)
        time.sleep(pause)

    def move(x: int, y: int, pause: float = 0.02) -> None:
        point(f'{round(x * 1600 / 1440)} {round(y * 1000 / 900)}', pause)

    time.sleep(1)
    show(talk)
    time.sleep(1)
    screen('start')  # the window opens in the middle, 880 by 640, at 280,154
    for x in (340, 350, 360, 370):
        move(x, 268, 0.1)  # a tab, until its tooltip has been shown
    time.sleep(1)
    edge = 1162
    move(edge, 500, 0.2)
    point('down', 0.1)
    for _ in range(4):
        for x in [*range(edge, edge - 280, -4), *range(edge - 280, edge + 1, 4)]:
            move(x, 500, 0.005)
    point('up')
    # Wait for the last resize to be drawn.
    before = None
    for _ in range(40):
        now = screen('resized').tobytes()
        if now == before:
            break
        before = now
        time.sleep(0.4)
    show(empty)
    time.sleep(1)
    page = screen('new-thread')
    # An empty conversation has nothing to the right of its three suggestions or below them.
    left = page.crop((940, 345, 1130, 610)).getcolors(maxcolors=1 << 16)
    assert app.poll() is None, 'Assistant quit'
    assert page.getpixel((1100, 178)) != (0, 0, 0), 'The window did not return to its size'
    assert left and len(left) == 1, 'The conversation left something behind in the empty one'
    print('Resizing leaves nothing behind')


if __name__ == '__main__':
    main(Path(sys.argv[1]))
