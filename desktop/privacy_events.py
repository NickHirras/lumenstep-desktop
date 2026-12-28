# SPDX-License-Identifier: GPL-2.0-or-later
"""Tell the privacy indicator when a camera or a PipeWire stream starts or stops, so it need not ask each second."""
import ctypes
import json
import os
import struct
import subprocess
import threading
import time

IN_ATTRIB, IN_CLOSE, IN_OPEN, IN_CREATE, IN_DELETE = 0x4, 0x18, 0x20, 0x100, 0x200
MAX_BATCH = 32 * 1024 * 1024


class PipeWireWatch:
    """Keep what `pw-dump` would print, from one that stays open and prints each change."""

    def __init__(self, changed, *, argv=('pw-dump', '--monitor')):
        self._changed = changed
        self._argv = argv
        self._lock = threading.Lock()
        self._objects = None
        self._proc = None
        self._stopped = False
        threading.Thread(target=self._run, name='pipewire-watch', daemon=True).start()

    def objects(self):
        """Every node, or None while there is no connection."""
        with self._lock:
            return None if self._objects is None else list(self._objects.values())

    def stop(self):
        self._stopped = True
        proc = self._proc
        if proc is not None:
            try:
                proc.terminate()
            except OSError:
                pass

    def _take(self, batch):
        """One printed array holds the objects that changed. One without a type is gone."""
        rows = [row for row in batch if isinstance(row, dict) and isinstance(row.get('id'), int)]
        with self._lock:
            first = self._objects is None
            nodes = {} if first else self._objects
            before = {key: _state(value) for key, value in nodes.items()}
            for row in rows:
                if row.get('type') == 'PipeWire:Interface:Node':
                    nodes[row['id']] = row
                else:  # Gone, or its number now belongs to something else.
                    nodes.pop(row['id'], None)
            self._objects = nodes
            return first or before != {key: _state(value) for key, value in nodes.items()}

    def _read(self, stream):
        lines, size = [], 0
        for line in stream:
            size += len(line)
            if size > MAX_BATCH:
                return
            lines.append(line)
            if line.rstrip() != ']':  # What is nested is indented.
                continue
            batch = json.loads(''.join(lines))
            lines, size = [], 0
            if isinstance(batch, list) and self._take(batch):
                self._changed()

    def _run(self):
        while not self._stopped:
            try:
                with subprocess.Popen(self._argv, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                      stderr=subprocess.DEVNULL, text=True, errors='replace',
                                      env=dict(os.environ, LC_ALL='C.UTF-8', NO_COLOR='1')) as proc:
                    self._proc = proc
                    if not self._stopped:
                        try:
                            self._read(proc.stdout)
                        except ValueError:
                            pass
                    proc.terminate()
            except OSError:
                return
            finally:
                self._proc = None
                with self._lock:
                    was, self._objects = self._objects, None
            if was is not None and not self._stopped:
                self._changed()
            if not self._stopped:
                time.sleep(2)


def _state(node):
    info = node.get('info') or {}
    return info.get('state') if isinstance(info, dict) else None


class CameraWatch:
    """Say when a camera is opened or closed, or one is plugged in."""

    def __init__(self, changed, *, dev_root='/dev'):
        self._changed = changed
        self._root = os.fsencode(dev_root)
        self._names = {}
        self._libc = ctypes.CDLL(None, use_errno=True)
        self.fd = self._libc.inotify_init1(os.O_NONBLOCK | os.O_CLOEXEC)
        self.live = self.fd >= 0 and self._watch(self._root, IN_CREATE | IN_DELETE | IN_ATTRIB) is not None
        if self.live:
            self._watch_cameras()

    def _watch(self, path, mask):
        number = self._libc.inotify_add_watch(self.fd, path, ctypes.c_uint32(mask))
        if number < 0:
            return None
        self._names[number] = path
        return number

    def _watch_cameras(self):
        """A camera this account may not open yet gets its permission a moment after it is plugged in."""
        self.live = True
        for name in os.listdir(self._root):
            if name.startswith(b'video') and self._watch(os.path.join(self._root, name), IN_OPEN | IN_CLOSE) is None:
                self.live = False  # Someone else could be using it, unseen.

    def read(self, *_):
        """Call when `fd` can be read."""
        try:
            data = os.read(self.fd, 65536)
        except OSError:
            return True
        at, cameras, used = 0, False, False
        while at + 16 <= len(data):
            number, _mask, _cookie, length = struct.unpack_from('iIII', data, at)
            name = data[at + 16:at + 16 + length].rstrip(b'\0')
            at += 16 + length
            if self._names.get(number) != self._root:
                used = True
            elif name.startswith(b'video'):
                cameras = True
        if cameras:
            self._watch_cameras()
        if cameras or used:
            self._changed()
        return True

    def stop(self):
        if self.fd >= 0:
            os.close(self.fd)
            self.fd = -1
        self.live = False
