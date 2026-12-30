# SPDX-License-Identifier: GPL-2.0-or-later
"""Driven only by login/keyboard-test inside a disposable Wayland session."""
import json
import os
from pathlib import Path
import socket
import struct
import subprocess
import time

from PIL import Image, ImageChops


def tap(x, y, slide=False, size=(1280, 800)):
    finger.send(f'down 1 {x/size[0]} {y/size[1]}'.encode())
    time.sleep(.05)
    if slide:
        finger.send(b'move 1 0.1 0.1')
        time.sleep(.05)
    finger.send(b'up 1')
    time.sleep(.16)


def snap(name):
    time.sleep(.3)
    subprocess.run(['grim', name + '.png'], check=True)
    return Image.open(name + '.png').convert('RGB')


def type_sample(top):
    # Cancel one press, enter and remove a letter, Shift Q, symbols 1 !, submit.
    tap(290, top + 35, slide=True)
    for x, dy in [(290, 35), (960, 139), (310, 139), (290, 35),
                  (310, 191), (290, 35), (645, 139), (950, 191)]:
        tap(x, top + dy)


def lock():
    subprocess.run(['/usr/lib/lumenstep/lock'], check=True)
    before = snap('locked')
    tap(640, 440)
    opened = snap('lock-keys')
    assert ImageChops.difference(before, opened).crop((250, 576, 1030, 650)).getbbox()
    tap(810, 622)  # Hide
    assert not ImageChops.difference(before, snap('hidden')).getbbox()
    tap(775, 440)  # Keyboard icon
    type_sample(431)
    # The test PAM stack denies every attempt. The field should show
    # rejection above the keys and the private seat must still be locked.
    end = time.monotonic() + 10
    while True:
        field = snap('retry').crop((476, 303, 804, 387))
        if any(color == (196, 67, 86) for _, color in field.getcolors(field.width * field.height)):
            break
        assert time.monotonic() < end, 'no refusal on the lock screen'
    assert Path('locked').exists()
    subprocess.run(['pgrep', '-x', 'swaylock-lumen'], check=True, stdout=subprocess.DEVNULL)


def login():
    server = socket.socket(socket.AF_UNIX)
    server.bind('peer')
    server.listen()
    server.settimeout(10)
    env = dict(os.environ, GREETD_SOCK=os.getcwd() + '/peer', LUMEN_GREETER_DIR=os.getcwd())
    app = subprocess.Popen(['/usr/lib/lumenstep/opt/LumenGreeter.app/LumenGreeter',
                            '-GSBackend', 'libgnustep-wayland', '-GSTheme', '/usr/lib/lumenstep/work/build/Lumen.theme',
                            '-GSSuppressAppIcon', 'YES'], env=env)
    try:
        conn, _ = server.accept()
        conn.settimeout(6)
        stream = conn.makefile('rb')

        def receive():
            size, = struct.unpack('=I', stream.read(4))
            return json.loads(stream.read(size))

        assert receive()['type'] == 'create_session'
        prompt = dict(type='auth_message', auth_message_type='secret', auth_message='Password:')
        data = json.dumps(prompt).encode()
        conn.sendall(struct.pack('=I', len(data)) + data)
        time.sleep(.7)
        snap('greeter')
        tap(620, 400)
        opened = snap('greeter-keys')
        tap(810, 757)  # Hide, then use the button beside the account name.
        time.sleep(.35)
        tap(806, 306)
        again = snap('greeter-reopened')
        assert not ImageChops.difference(opened, again).crop((250, 580, 1030, 780)).getbbox()
        for mode in ('800x600', '1280x800'):
            subprocess.run(['wlr-randr', '--output', 'HEADLESS-1', '--custom-mode', mode], check=True)
            time.sleep(.4)
            size = tuple(map(int, mode.split('x')))
            assert snap('greeter-' + mode).size == size
            if mode == '800x600':
                tap(55, 420, size=size)  # A q must survive the resize.
        type_sample(566)
        assert receive() == dict(type='post_auth_message_response', response='qQ1!')
    finally:
        app.terminate()
        app.wait(timeout=5)
        server.close()


if __name__ == '__main__':
    assert Path('/run/.containerenv').is_file() and Path.cwd() == Path('/tmp/seat')
    finger = socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM)
    finger.connect('test-touch')
    login()
    lock()
    print('Verified sign-in and lock screen keys by touch, cancellation, deletion, symbols, hide and refusal')
