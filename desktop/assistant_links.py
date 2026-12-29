# SPDX-License-Identifier: GPL-2.0-or-later
"""Files, folders and pictures that a reply names: what they are, and opening them for the person.

`LinkActions` adds two commands of the window to `AssistantBroker`. `look_at_links` says what each
path is, so the window can turn a path into a link or draw a picture. `open_link` opens one.

A reply is text from a model, so:
- A path counts only when it is there. Where sign-ins and keys are kept, it is `private` even when it
  is not, by its own name and by where links in it lead, and nothing about it is told or opened.
- A file is only ever shown: text in Editor, a picture or a PDF in Preview, a folder in Files, and
  anything else selected in its folder. Nothing is run, and no app is given a file it would take in.
- The window asks on a thread of its own here, since a drive or an app may never answer.
"""
from __future__ import annotations

import os
from pathlib import Path
import stat
import threading

import lumen_mcp
from assistant_checkpoints import is_shielded

MAX_LOOKS = 200
MAX_PATH = 4096


def picture_kind(head: bytes) -> bool:
    """A PNG, JPEG, GIF or WebP by its first bytes, as kit/LumenPhoto.h reads them."""
    return head.startswith((b'\x89PNG\r\n\x1a\n', b'\xff\xd8\xff', b'GIF87a', b'GIF89a')) or (
        head[:4] == b'RIFF' and head[8:12] == b'WEBP')


def _head(path: str, size: int) -> bytes:
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC)
    try:
        return os.read(fd, size) if stat.S_ISREG(os.fstat(fd).st_mode) else b''
    finally:
        os.close(fd)


def look(path: str, home: Path) -> dict:
    """What a path is: file, folder, picture, missing, closed (no permission), private or other."""
    if not isinstance(path, str) or not path.startswith('/') or '\0' in path or len(path) > MAX_PATH:
        return {'kind': 'missing'}
    try:
        real = os.path.realpath(path)
        if is_shielded(Path(os.path.normpath(path)), home) or is_shielded(Path(real), home):
            return {'kind': 'private'}
        info = os.stat(real, follow_symlinks=False)
        fact = {'path': real, 'mark': f'{info.st_mtime_ns}-{info.st_size}', 'changed': info.st_mtime}
        if stat.S_ISDIR(info.st_mode):
            return {'kind': 'folder', **fact}
        if not stat.S_ISREG(info.st_mode):
            return {'kind': 'other'}
        return {'kind': 'picture' if picture_kind(_head(real, 16)) else 'file', **fact}
    except PermissionError:
        return {'kind': 'closed'}
    except (OSError, ValueError):
        return {'kind': 'missing'}


def refusal(kind: str, name: str) -> str:
    return {
        'missing': f'“{name}” is no longer here. It may have been moved, renamed or deleted.',
        'closed': f'You don’t have permission to open “{name}”.',
        'private': f'“{name}” is kept with sign-ins and keys, so it is not opened from here.',
    }.get(kind, f'“{name}” is not a file or folder that can be shown.')


class LinkActions:
    """Commands of the window about what a reply names, for AssistantBroker."""

    LINK_OPS = frozenset({'look_at_links', 'open_link'})

    def _links_ready(self, thread_id: str) -> None:
        with self._lock:
            if self.lock_path.exists():
                raise RuntimeError('The screen is locked.')
            if self._presentation_hidden:
                raise RuntimeError('Conversations are hidden while your screen is shared or recorded.')
            if self._find_thread_locked(thread_id) is None:
                raise ValueError('This conversation is no longer open.')

    def look_at_links(self, thread_id: str, paths) -> dict:
        self._links_ready(thread_id)
        names = [p for p in paths if isinstance(p, str)][:MAX_LOOKS] if isinstance(paths, list) else []
        return {'ok': True, 'found': {path: look(path, self.checkpoints.home) for path in names}}

    def open_link(self, thread_id: str, path: str, line: int = 0) -> dict:
        self._links_ready(thread_id)
        fact = look(path, self.checkpoints.home)
        kind = fact['kind']
        if kind not in ('file', 'folder', 'picture'):
            raise ValueError(refusal(kind, os.path.basename(str(path).rstrip('/')) or '/'))
        real = fact['path']
        _context, perform = lumen_mcp.asks(getattr(self.desktop, 'mcp', None))

        def show(app: str, bus: str, operation: str, values: dict, args: list[str]) -> dict:
            done = perform(bus, operation, values)
            if not (isinstance(done, dict) and done.get('ok')):
                self._run_on_desktop_main(lambda: self.desktop.open(app, args=args))
            return {'ok': True, 'app': app, 'path': real}

        if kind == 'folder':
            return show('Files', 'org.lumenstep.files', 'open_folder', {'path': real}, [real])
        head = _head(real, 8192)
        if kind == 'picture' or head.startswith(b'%PDF-'):
            self._run_on_desktop_main(lambda: self.desktop.open('Preview', args=[real]))
            return {'ok': True, 'app': 'Preview', 'path': real}
        if b'\0' in head:
            return show('Files', 'org.lumenstep.files', 'reveal', {'path': real}, ['--select', real])
        at = max(1, line)
        return show('Editor', 'org.lumenstep.editor', 'open_file', {'path': real, 'line': at},
                    ['-LumenLine', str(at), real])

    def _dispatch_link_op(self, op: str, thread_id: str, msg: dict, conn) -> None:
        def run() -> None:
            try:
                if op == 'open_link':
                    line = msg.get('line')
                    result = self.open_link(thread_id, str(msg.get('path') or ''), line if type(line) is int else 0)
                else:
                    result = self.look_at_links(thread_id, msg.get('paths'))
            except Exception as problem:
                result = {'ok': False, 'error': str(problem)}
            self._reply(conn, {'op': op, 'thread_id': thread_id, 'request': msg.get('request'), **result})
        threading.Thread(target=run, name=f'assistant-{op}', daemon=True).start()
