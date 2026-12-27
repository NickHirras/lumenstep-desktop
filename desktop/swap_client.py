# SPDX-License-Identifier: GPL-2.0-or-later
"""A window that opens maximized and draws the way Chromium and Electron do:
with two buffers, and no new frame until the compositor hands the other back.
Each line on stdin is answered with the number of frames drawn so far, and the
line "outputs" with the number of screens the compositor says show the window."""
import os
import select
import socket
import struct
import sys

sock = socket.socket(socket.AF_UNIX)
sock.connect(os.path.join(os.environ['XDG_RUNTIME_DIR'], os.environ['WAYLAND_DISPLAY']))
incoming = bytearray()
last_id = 3


def new_id():
    global last_id
    last_id += 1
    return last_id


def send(obj, opcode, payload=b''):
    sock.sendall(struct.pack('=II', obj, (8 + len(payload)) << 16 | opcode) + payload)


def text(value):
    data = value.encode() + b'\0'
    return struct.pack('=I', len(data)) + data.ljust((len(data) + 3) & ~3, b'\0')


def messages():
    chunk = sock.recv(65536)
    if not chunk:
        raise SystemExit('lost compositor')
    incoming.extend(chunk)
    while len(incoming) >= 8:
        obj, header = struct.unpack_from('=II', incoming)
        size = header >> 16
        if len(incoming) < size:
            break
        data = bytes(incoming[8:size])
        del incoming[:size]
        yield obj, header & 0xffff, data


names = {}
screens = []
send(1, 1, struct.pack('=I', 2))  # wl_display.get_registry
send(1, 0, struct.pack('=I', 3))  # sync
listed = False
while not listed:
    for obj, opcode, data in messages():
        if obj == 2 and opcode == 0:
            name, length = struct.unpack_from('=II', data)
            names[data[8:8 + length - 1].decode()] = name
            if data[8:8 + length - 1] == b'wl_output':
                screens.append(name)
        listed |= obj == 3


def bind(interface, version):
    obj = new_id()
    send(2, 0, struct.pack('=I', names[interface]) + text(interface) + struct.pack('=II', version, obj))
    return obj


compositor, shm, wm_base = bind('wl_compositor', 4), bind('wl_shm', 1), bind('xdg_wm_base', 1)
# A surface is told only about the screens its client has asked for.
for name in screens:
    names['wl_output'] = name
    bind('wl_output', 1)
surface, xdg_surface, toplevel = new_id(), new_id(), new_id()
send(compositor, 0, struct.pack('=I', surface))
send(wm_base, 2, struct.pack('=II', xdg_surface, surface))
send(xdg_surface, 1, struct.pack('=I', toplevel))
send(toplevel, 2, text(sys.argv[1]))  # set_title
send(toplevel, 3, text('SwapClient'))  # set_app_id
send(toplevel, 9)  # set_maximized, before the window is shown
send(surface, 6)  # commit

asked = size = (480, 300)
buffers = {}  # The current pair: True while the compositor has one.
frames = 0
showing = set()
callback = None
waiting = False


def make_buffers():
    global buffers
    for buffer in buffers:
        send(buffer, 0)  # destroy
    width, height = size
    length = width * 4 * height
    fd = os.memfd_create('swap-client')
    os.ftruncate(fd, 2 * length)
    pool = new_id()
    sock.sendmsg([struct.pack('=IIII', shm, 16 << 16, pool, 2 * length)],
                 [(socket.SOL_SOCKET, socket.SCM_RIGHTS, struct.pack('=i', fd))])
    os.close(fd)
    buffers = {}
    for index in range(2):
        buffer = new_id()
        send(pool, 0, struct.pack('=Iiiiii', buffer, index * length, width, height, width * 4, 1))  # XRGB8888
        buffers[buffer] = False
    send(pool, 1)  # destroy


def draw():
    global frames, callback, waiting
    free = [buffer for buffer, held in buffers.items() if not held]
    waiting = not free
    if callback or waiting:
        return
    callback = new_id()
    send(surface, 3, struct.pack('=I', callback))  # frame
    send(surface, 1, struct.pack('=Iii', free[0], 0, 0))  # attach
    send(surface, 9, struct.pack('=iiii', 0, 0, *size))  # damage_buffer
    send(surface, 6)  # commit
    buffers[free[0]] = True
    frames += 1


while True:
    ready, _, _ = select.select([sock, 0], [], [])
    if 0 in ready:
        asked_for = os.read(0, 4096)
        if not asked_for:
            break
        for line in asked_for.splitlines():
            print(len(showing) if line.strip() == b'outputs' else frames, flush=True)
    if sock not in ready:
        continue
    for obj, opcode, data in messages():
        if obj == 1 and opcode == 0:
            raise SystemExit(f'protocol error {data!r}')
        if obj == wm_base and opcode == 0:
            send(wm_base, 3, data)  # pong
        elif obj == surface and opcode == 0:
            showing.add(data[:4])  # enter
        elif obj == surface and opcode == 1:
            showing.discard(data[:4])  # leave
        elif obj == toplevel and opcode == 0:
            width, height = struct.unpack_from('=ii', data)
            asked = (width, height) if width > 0 and height > 0 else size
        elif obj == toplevel and opcode == 1:
            raise SystemExit
        elif obj == xdg_surface and opcode == 0:
            send(xdg_surface, 4, data)  # ack_configure
            if asked != size or not buffers:
                size = asked
                make_buffers()
            draw()
        elif obj == callback and opcode == 0:
            callback = None
            draw()
        elif obj in buffers and opcode == 0:
            buffers[obj] = False
            if waiting:
                draw()
