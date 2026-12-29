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
    runtime = Path(os.environ['XDG_RUNTIME_DIR'])
    (runtime / 'lumen-appearance').write_text(f"{os.environ.get('LUMEN_TEST_APPEARANCE') or 'light'} 1766D8 0")
    server = socket.socket(socket.AF_UNIX)
    server.bind(str(runtime / 'lumen-assistant.sock'))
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

    def check_sidebar(name: str, width: int) -> None:
        # Below the two tabs, the sidebar is solid up to its one-point rule.
        time.sleep(0.45)
        frame = screen(name)
        bg = frame.getpixel((282, 588))
        actual = next(x - 280 + 1 for x in range(283, 620) if frame.getpixel((x, 588)) != bg)
        assert abs(actual - width) <= 2, (name, actual, width)
        if name in ('portrait', 'overlay', 'landscape'):
            geometry = '280,154 880x640' if name == 'landscape' else '280,154 520x640'
            subprocess.run(['grim', '-g', geometry, str(out / f'{name}-window.png')], check=True)

    def drag(start: int, end: int) -> None:
        move(start, 474, 0.35)  # wait past the hover delay, including on the folded grip
        point('down', 0.1)
        move(end, 474, 0.25)
        point('up', 0.1)
        move(740, 555)

    def toggle() -> None:
        subprocess.run(['wtype', '-M', 'ctrl', '-k', 'b', '-m', 'ctrl'], check=True)

    def resize_window(start: int, end: int) -> None:
        move(start, 500, 0.2)
        point('down', 0.1)
        for x in range(start, end, 8 if end > start else -8):
            move(x, 500, 0.01)
        move(end, 500, 0.2)
        point('up', 0.1)
        move(1200, 555)

    drag(500, 556)
    check_sidebar('wider', 280)
    drag(556, 370)
    check_sidebar('folded', 48)
    drag(324, 410)
    check_sidebar('reopened', 280)
    toggle()
    check_sidebar('shortcut-fold', 48)
    toggle()
    check_sidebar('shortcut-open', 280)
    resize_window(edge, 802)
    check_sidebar('portrait', 48)
    toggle()
    check_sidebar('overlay', 280)
    subprocess.run(['wtype', '-k', 'Escape'], check=True)
    check_sidebar('dismissed', 48)
    move(304, 770)
    point('down')
    point('up')
    check_sidebar('tap-open', 280)
    move(740, 555)
    point('down')
    point('up')
    check_sidebar('tap-closed', 48)
    resize_window(802, edge)
    check_sidebar('landscape', 280)
    print('The sidebar resizes and folds by pointer and keyboard, then recovers after portrait')


if __name__ == '__main__':
    main(Path(sys.argv[1]))
