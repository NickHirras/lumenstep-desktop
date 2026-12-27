# SPDX-License-Identifier: GPL-2.0-or-later
"""A made-up pointer for the headless compositor of a test session."""
import os
import socket
import struct
import time


def virtual_pointer(width: int, height: int):
    """A pointer that can hold its button down. Returns its socket, move(x, y) and button(down)."""
    sock = socket.socket(socket.AF_UNIX)
    sock.connect(os.path.join(os.environ['XDG_RUNTIME_DIR'], os.environ['WAYLAND_DISPLAY']))

    def send(obj, opcode, *words):
        sock.sendall(struct.pack(f'={len(words)+2}I', obj, (8 + 4 * len(words)) << 16 | opcode, *words))

    send(1, 1, 2)
    send(1, 0, 3)
    iface = b'zwlr_virtual_pointer_manager_v1\0'
    found = False
    while True:
        obj, hdr = struct.unpack('=II', sock.recv(8, socket.MSG_WAITALL))
        data = sock.recv((hdr >> 16) - 8, socket.MSG_WAITALL)
        if obj == 3:
            break
        if obj == 2 and data[8:8 + len(iface)] == iface:
            name, = struct.unpack_from('=I', data)
            padded = iface.ljust((len(iface) + 3) & ~3, b'\0')
            send(2, 0, name, len(iface), *struct.unpack(f'={len(padded)//4}I', padded), 1, 4)
            send(4, 0, 0, 5)
            found = True
    assert found, 'zwlr_virtual_pointer_manager_v1 missing'

    def move(x, y):
        now = int(time.monotonic() * 1000) & 0xffffffff
        send(5, 1, now, int(x), int(y), int(width), int(height))
        send(5, 4)

    def button(down):
        now = int(time.monotonic() * 1000) & 0xffffffff
        send(5, 2, now, 0x110, 1 if down else 0)
        send(5, 4)

    return sock, move, button
