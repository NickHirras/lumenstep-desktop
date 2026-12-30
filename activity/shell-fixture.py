# SPDX-License-Identifier: GPL-2.0-or-later
"""The desktop's end of the monitor's socket, for the tests: a made-up model, and the real compositor's windows.

Windows come from the compositor of the test session, put into words by the shell's own code. The model is there
until it is unloaded, or while /tmp/model-released exists.
"""
import json
import os
import socket
import sys
from pathlib import Path

sys.path.insert(0, '/desktop')
from capture_cli import endpoint
from console_server import window_apps

compositor = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
compositor.connect(os.environ['XDG_RUNTIME_DIR'] + '/lumen-switcher.sock')
lines = compositor.makefile('rb')


def windows():
    compositor.sendall(b'session_windows\n')
    while message := json.loads(lines.readline()):
        if message.get('type') == 'session':
            return window_apps(message['windows'])


def model():
    if Path('/tmp/model-released').exists():
        return {}
    result = dict(name='Qwen 3 · 4B', device='Vulkan · renderD128', remaining=212,
                  busy=Path('/tmp/model-busy').exists(), instance='test-worker')
    if not Path('/tmp/model-missing').exists():
        result.update(ram_mib=1536.5, vram_mib=768, tokens_per_second=12.5, requests=3, last_used=42,
                      fallback='GPU 1 unavailable')
    return result


listener = socket.socket(socket.AF_UNIX, socket.SOCK_SEQPACKET)
listener.bind(str(endpoint('console')))
listener.listen()
while True:
    client, _ = listener.accept()
    with client:
        command = json.loads(client.recv(4096))['argv']
        result = {}
        if command == ['_window_apps']:
            result = windows()
        elif command == ['_model_status']:
            result = model()
        elif command == ['_model_unload', 'test-worker']:
            assert not Path('/tmp/model-busy').exists()
            Path('/tmp/model-released').touch()
            result = dict(unloaded=True)
        try:
            client.send(json.dumps(dict(result=result)).encode())
        except OSError:
            pass    # A monitor that was closed meanwhile.
