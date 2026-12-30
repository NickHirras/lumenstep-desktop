# SPDX-License-Identifier: GPL-2.0-or-later
"""Keep one virtual pointer on the headless seat for the entire test."""
import os
import socket
import struct
import sys
import time

sock = socket.socket(socket.AF_UNIX)
sock.connect(os.path.join(os.environ['XDG_RUNTIME_DIR'], os.environ['WAYLAND_DISPLAY']))


def send(obj, opcode, *words):
    sock.sendall(struct.pack(f'={len(words)+2}I', obj, (8+4*len(words)) << 16 | opcode, *words))


send(1, 1, 2)  # wl_display.get_registry
send(1, 0, 3)  # sync
interface = b'zwlr_virtual_pointer_manager_v1\0'
while True:
    obj, header = struct.unpack('=II', sock.recv(8, socket.MSG_WAITALL))
    data = sock.recv((header >> 16)-8, socket.MSG_WAITALL)
    if obj == 3:
        break
    if obj == 2 and data[8:8+len(interface)] == interface:
        name, = struct.unpack_from('=I', data)
        padded = interface.ljust((len(interface)+3) & ~3, b'\0')
        send(2, 0, name, len(interface), *struct.unpack(f'={len(padded)//4}I', padded), 1, 4)
        send(4, 0, 0, 5)  # create_virtual_pointer, default seat

# A script that starts this in the background can wait here before its first
# event. Earlier ones are not lost, but they lose the pauses between them.
open(os.path.join(os.environ['XDG_RUNTIME_DIR'], 'pointer-ready'), 'w').close()

for line in sys.stdin:
    now = int(time.monotonic()*1000) & 0xffffffff
    if line.strip() in ('wheel-down', 'wheel-up', 'finger-down', 'finger-up'):
        # Identical motion, different axis_source. Only a wheel has detents.
        source = 0 if line.startswith('wheel-') else 1
        step = 1 if line.strip().endswith('-down') else -1
        delta = (256 * 15 * step) & 0xffffffff
        send(5, 5, source)
        if source == 0:
            send(5, 7, now, 0, delta, step & 0xffffffff)  # axis_discrete
        else:
            send(5, 3, now, 0, delta)  # axis
    elif line.strip() == 'finger-stop':
        send(5, 5, 1)
        send(5, 6, now, 0)  # axis_stop
    elif line.strip() in ('scroll-down', 'scroll-up'):
        send(5, 3, now, 0, (256 * (15 if line.strip() == 'scroll-down' else -15)) & 0xffffffff)
    elif line.strip() in ('down', 'up'):
        send(5, 2, now, 0x110, int(line.strip() == 'down'))
    elif line.strip() in ('rdown', 'rup'):
        send(5, 2, now, 0x111, int(line.strip() == 'rdown'))
    else:
        x, y = map(int, line.split())
        send(5, 1, now, x, y, 1600, 1000)
    send(5, 4)  # frame
