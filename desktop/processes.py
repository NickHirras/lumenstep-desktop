# SPDX-License-Identifier: GPL-2.0-or-later
"""Find the few processes that may matter, without reading about every one in Python.

A rule stays in one place: the caller checks each process found here itself. Without the helper every process is
a candidate, so the answer is the same and only slower.
"""
import ctypes
import os

HELPER = os.getenv('LUMEN_PROCESSES', '/usr/lib/lumenstep/processes.so')

try:
    _find = ctypes.CDLL(HELPER).lumen_processes
    _find.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_char_p, ctypes.c_int,
                      ctypes.POINTER(ctypes.c_int), ctypes.c_int]
except (OSError, AttributeError):
    _find = None


def _words(words):
    return None if words is None else b''.join(word.encode() + b'\0' for word in sorted(words))


def _ask(root, programs, titles, owner):
    if _find is None:
        return None
    room = 256
    found = (ctypes.c_int * room)()
    count = _find(os.fsencode(str(root)), _words(programs), _words(titles), owner, found, room)
    return [str(pid) for pid in found[:count]] if 0 <= count <= room else None


def running(programs, root='/proc'):
    """Processes that may run one of `programs`, by file name. None when every process has to be looked at."""
    return _ask(root, programs, None, -1)


def titled(titles, owner, root='/proc'):
    """The account's processes whose title may start like one of `titles`. None when every one has to be looked at."""
    return _ask(root, None, titles, owner)
