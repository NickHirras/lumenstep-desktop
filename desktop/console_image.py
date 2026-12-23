# SPDX-License-Identifier: GPL-2.0-or-later
"""Transfer a reviewed JPEG separately from the bounded console command."""
from array import array
import fcntl
import json
import os
import socket
import stat

from capture_cli import LIMIT

MAX_BYTES = 4 * 1024 * 1024
_SEALS = fcntl.F_SEAL_WRITE | fcntl.F_SEAL_SHRINK | fcntl.F_SEAL_GROW | fcntl.F_SEAL_SEAL
_INVALID = 'Invalid image transfer. Select the image again.'


def send(peer, command, pixels):
    if not 0 < len(pixels) <= MAX_BYTES:
        raise ValueError(_INVALID)
    fd = os.memfd_create('lumen-image', os.MFD_ALLOW_SEALING | os.MFD_CLOEXEC)
    try:
        if os.write(fd, pixels) != len(pixels):
            raise ValueError(_INVALID)
        fcntl.fcntl(fd, fcntl.F_ADD_SEALS, _SEALS)
        socket.send_fds(peer, [command], [fd])
    finally:
        os.close(fd)


def receive(peer):
    """Accept exactly one immutable, bounded file only on the image route."""
    # Some Python versions discard the flags argument to recv_fds. Set
    # close-on-exec atomically, since the shell also starts other processes.
    fds = array('i')
    data, ancillary, flags, _ = peer.recvmsg(LIMIT + 1, socket.CMSG_LEN(fds.itemsize),
                                             socket.MSG_CMSG_CLOEXEC)
    try:
        for level, kind, raw in ancillary:
            if level == socket.SOL_SOCKET and kind == socket.SCM_RIGHTS:
                fds.frombytes(raw[:len(raw) - len(raw) % fds.itemsize])
        if not data:
            raise EOFError
        if flags & (socket.MSG_CTRUNC | socket.MSG_TRUNC) or len(data) > LIMIT:
            raise ValueError('Invalid or oversized console request.')
        message = json.loads(data)
        if not isinstance(message, dict):
            raise ValueError('Invalid console request.')
        argv = message.get('argv')
        if not isinstance(argv, list) or argv[:2] != ['_chat', 'send-image']:
            if fds:
                raise ValueError(_INVALID)
            return argv, None
        if len(argv) != 5 or len(fds) != 1:
            raise ValueError(_INVALID)
        fd = fds[0]
        info = os.fstat(fd)
        if (not stat.S_ISREG(info.st_mode) or not 0 < info.st_size <= MAX_BYTES
                or fcntl.fcntl(fd, fcntl.F_GET_SEALS) & _SEALS != _SEALS):
            raise ValueError(_INVALID)
        pixels = os.pread(fd, info.st_size, 0)
        if len(pixels) != info.st_size or not pixels.startswith(b'\xff\xd8\xff') or not pixels.endswith(b'\xff\xd9'):
            raise ValueError(_INVALID)
        return argv, pixels
    finally:
        for fd in fds:
            os.close(fd)
