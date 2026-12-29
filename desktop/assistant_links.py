# SPDX-License-Identifier: GPL-2.0-or-later
"""Files, folders and pictures that a reply names: what they are, and opening them for the person.

`LinkActions` adds two commands of the window to `AssistantBroker`. `look_at_links` says what each
path is, so the window can turn a path into a link or draw a picture. `open_link` opens one.

A reply is text from a model, so:
- A path counts only when it is there. Where sign-ins and keys are kept, it is `private` even when it
  is not, by its own name and by where links in it lead, and nothing about it is told or opened. What
  Assistant keeps for itself is `own`, and a name with control characters in it is `hidden`.
- A file is only ever shown: text in Editor, a picture or a PDF in Preview, a folder in Files, and
  anything else selected in its folder. Nothing is run, and no app is given a file it would take in.
- The app applies the same rule once more to the file it finds (kit/LumenPrivate.h). Both look at the files
  as they stand. A program that changes them meanwhile runs as the person and can read them without a link.
- A drive may take its time. What was asked before the screen was locked or shared comes to nothing.
- The window asks on a thread of its own here, since a drive or an app may never answer.
"""
from __future__ import annotations

import os
from pathlib import Path
import stat
import threading

import lumen_mcp
from assistant_checkpoints import is_shielded
from protected_paths import is_assistant_record

MAX_LOOKS = 200
MAX_PATH = 4096


def picture_kind(head: bytes) -> bool:
    """A PNG, JPEG, GIF or WebP by its first bytes, as kit/LumenPhoto.h reads them."""
    return head.startswith((b'\x89PNG\r\n\x1a\n', b'\xff\xd8\xff', b'GIF87a', b'GIF89a')) or (
        head[:4] == b'RIFF' and head[8:12] == b'WEBP')


def _head(path: str, size: int, mark: str) -> bytes:
    """The start of the file that was looked at, and of no other that is there by now."""
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC)
    try:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or not mark.startswith(f'{info.st_dev}-{info.st_ino}-'):
            raise FileNotFoundError(path)
        return os.read(fd, size)
    finally:
        os.close(fd)


def look(path: str, home: Path) -> dict:
    """What a path is: file, folder, picture, missing, closed (no permission), private, own, hidden or other."""
    if not isinstance(path, str) or not path.startswith('/') or '\0' in path or len(path) > MAX_PATH:
        return {'kind': 'missing'}
    try:
        real = os.path.realpath(path)
        places = Path(os.path.normpath(path)), Path(real)
        if any(is_assistant_record(place, home) for place in places):
            return {'kind': 'own'}
        if any(is_shielded(place, home) for place in places):
            return {'kind': 'private'}
        if any(c < ' ' or c == '\x7f' for c in path + real):   # an app may read a line break as the end of a name
            return {'kind': 'hidden'}
        info = os.stat(real, follow_symlinks=False)
        # Which file it is and which state of it, as AssistantReading.inc makes it of the file it reads.
        mark = f'{info.st_dev}-{info.st_ino}-{info.st_mtime_ns}-{info.st_ctime_ns}-{info.st_size}'
        fact = {'path': real, 'mark': mark, 'changed': info.st_mtime}
        if stat.S_ISDIR(info.st_mode):
            return {'kind': 'folder', **fact}
        if not stat.S_ISREG(info.st_mode):
            return {'kind': 'other'}
        return {'kind': 'picture' if picture_kind(_head(real, 16, mark)) else 'file', **fact}
    except PermissionError:
        return {'kind': 'closed'}
    except (OSError, ValueError):
        return {'kind': 'missing'}


def refusal(kind: str, name: str) -> str:
    return {
        'missing': f'“{name}” is no longer here. It may have been moved, renamed or deleted.',
        'closed': f'You don’t have permission to open “{name}”.',
        'private': f'“{name}” is kept with sign-ins and keys, so it is not opened from here.',
        'own': 'Assistant keeps this file to itself.',
        'hidden': 'The name of this file has hidden characters in it, so it is not opened from here.',
    }.get(kind, f'“{name}” is not a file or folder that can be shown.')


class LinkActions:
    """Commands of the window about what a reply names, for AssistantBroker."""

    LINK_OPS = frozenset({'look_at_links', 'open_link'})
    _links_era = 0   # A request belongs to the era it was made in.

    def drop_links(self) -> None:
        """The screen was locked, or what is private changed: whatever is still on its way comes to nothing."""
        with self._lock:
            self._links_era += 1

    def _links_ready(self, thread_id: str, era: int | None = None) -> int:
        """Whether a request may go on, and its era. Ask again after anything that took time."""
        with self._lock:
            if self.lock_path.exists():
                raise RuntimeError('The screen is locked.')
            if self._presentation_hidden:
                raise RuntimeError('Conversations are hidden while your screen is shared or recorded.')
            if era not in (None, self._links_era):
                raise RuntimeError('This was not opened, because the screen was locked or shared meanwhile. Try again.')
            if self._find_thread_locked(thread_id) is None:
                raise ValueError('This conversation is no longer open.')
            return self._links_era

    def look_at_links(self, thread_id: str, paths, era: int | None = None) -> dict:
        era = self._links_ready(thread_id, era)
        found = {}
        for path in [p for p in paths if isinstance(p, str)][:MAX_LOOKS] if isinstance(paths, list) else []:
            found[path] = look(path, self.checkpoints.home)
            self._links_ready(thread_id, era)
        return {'ok': True, 'found': found}

    def open_link(self, thread_id: str, path: str, line: int = 0, era: int | None = None) -> dict:
        era = self._links_ready(thread_id, era)
        fact = look(path, self.checkpoints.home)
        kind, name = fact['kind'], os.path.basename(str(path).rstrip('/')) or '/'
        if kind not in ('file', 'folder', 'picture'):
            raise ValueError(refusal(kind, name))
        real = fact['path']
        try:
            head = b'' if kind == 'folder' else _head(real, 8192, fact['mark'])
        except OSError as problem:
            raise ValueError(refusal('closed' if isinstance(problem, PermissionError) else 'missing', name)) from None
        if kind == 'folder':
            app, bus, ask, args = 'Files', 'org.lumenstep.files', ('open_folder', {'path': real}), [real]
        elif kind == 'picture' or head.startswith(b'%PDF-'):
            app, bus, ask, args = 'Preview', '', None, [real]
        elif b'\0' in head:
            app, bus, ask, args = 'Files', 'org.lumenstep.files', ('reveal', {'path': real}), ['--select', real]
        else:
            at = max(1, line)
            app, bus, ask, args = ('Editor', 'org.lumenstep.editor', ('open_file', {'path': real, 'line': at}),
                                   ['-LumenLine', str(at), real])
        if ask:
            _context, perform = lumen_mcp.asks(getattr(self.desktop, 'mcp', None))
            self._links_ready(thread_id, era)
            done = perform(bus, *ask)
            if isinstance(done, dict):
                if not done.get('ok'):
                    raise ValueError(str(done.get('error') or f'{app} could not open this.'))
                return {'ok': True, 'app': app, 'path': real}
        self._links_ready(thread_id, era)

        def launch() -> None:
            # The desktop comes to this later, and the screen may be locked or shared by then.
            try:
                self._links_ready(thread_id, era)
            except (RuntimeError, ValueError):
                return
            # The app finds the file again and keeps out of where keys are, whatever has taken its place.
            self.desktop.open(app, args=['-LumenGuarded', 'YES', *args])

        self._run_on_desktop_main(launch)
        return {'ok': True, 'app': app, 'path': real}

    def _dispatch_link_op(self, op: str, thread_id: str, msg: dict, conn) -> None:
        era = self._links_era

        def run() -> None:
            try:
                if op == 'open_link':
                    line = msg.get('line')
                    result = self.open_link(thread_id, str(msg.get('path') or ''), line if type(line) is int else 0, era)
                else:
                    result = self.look_at_links(thread_id, msg.get('paths'), era)
            except Exception as problem:
                result = {'ok': False, 'error': str(problem)}
            self._reply(conn, {'op': op, 'thread_id': thread_id, 'request': msg.get('request'), **result})
        threading.Thread(target=run, name=f'assistant-{op}', daemon=True).start()
