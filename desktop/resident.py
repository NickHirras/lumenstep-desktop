# SPDX-License-Identifier: GPL-2.0-or-later
"""Keep a process that runs all day from holding memory it no longer uses. See docs/shell-performance.md."""
import ctypes

M_TRIM_THRESHOLD, M_MMAP_THRESHOLD, M_ARENA_MAX = -1, -3, -8

try:
    _libc = ctypes.CDLL(None)
    _libc.mallopt, _libc.malloc_trim
except (OSError, AttributeError):
    _libc = None    # another C library


def configure():
    """Call once, before the first thread starts.

    glibc gives each thread that allocates a heap of its own, and what is freed there stays. It also raises the
    size from which a block goes straight back to the system each time one of them is freed. Two heaps are
    plenty for Python, whose threads take turns, and a fixed size returns every picture and index at once.
    """
    if _libc is not None:
        _libc.mallopt(M_ARENA_MAX, 2)
        _libc.mallopt(M_MMAP_THRESHOLD, 128 * 1024)
        _libc.mallopt(M_TRIM_THRESHOLD, 128 * 1024)


def give_back():
    """Return what was just freed to the system. It takes a few milliseconds, so call it after letting go of a lot."""
    if _libc is not None:
        _libc.malloc_trim(0)
