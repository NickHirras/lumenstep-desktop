# SPDX-License-Identifier: GPL-2.0-or-later
"""Pinned Dock folder stacks, Freedesktop Desktop Actions and recent files."""
from __future__ import annotations

import base64
from dataclasses import dataclass
from datetime import datetime
import errno
import math
import os
from pathlib import Path
import re
import shlex
import shutil
import stat
import subprocess
import sys
import threading
import time
from urllib.parse import unquote, urlparse
import uuid
import xml.etree.ElementTree as StdET

try:
    from defusedxml import ElementTree as SafeET
except ImportError:  # pragma: no cover - fallback guards against doctype/entity declarations
    SafeET = None

from gi.repository import Gio, GLib

from recent_history import (
    RECENT_APPS,
    blocked_mounts,
    clear_recent_app,
    eligible_path,
    read_bounded,
    readable_document,
    recent_path,
    recent_state,
    recent_xbel_path,
    under,
    xbel_since,
)

FOLDER_KEY_PREFIX = 'folder:'
FOLDER_URI_PREFIX = 'folder://'
MAX_STACK_ITEMS = 10  # as many as fit in the card, which does not scroll
MAX_RECENT_FILES = 5
MAX_DESKTOP_ACTIONS = 8
POPOVER_WIDTH = 320
MAX_XBEL_BYTES = 4 * 1024 * 1024
MAX_PREVIEW_BYTES = 8192
MAX_PDF_SCAN_BYTES = 256 * 1024
MAX_IMAGE_PIXELS = 100_000_000  # as for a wallpaper
UNFINISHED = '.lumenstep-copy-'
SORT_MODES = ('recent', 'name')

_FIELD_DROP_TOKENS = {'%f', '%F', '%u', '%U', '%d', '%D', '%n', '%N', '%v', '%m'}
_XBEL_NS = 'http://www.freedesktop.org/standards/desktop-bookmarks'
_MIME_NS = 'http://www.freedesktop.org/standards/shared-mime-info'
_BOOKMARK_APP_TAG = f'{{{_XBEL_NS}}}application'
_BOOKMARK_APPS_TAG = f'{{{_XBEL_NS}}}applications'
_BOOKMARK_PRIVATE_TAG = f'{{{_XBEL_NS}}}private'
_MIME_TYPE_TAG = f'{{{_MIME_NS}}}mime-type'

_KIND_EXTENSIONS = {
    'image': {'.png', '.jpg', '.jpeg', '.webp', '.gif', '.bmp', '.tif', '.tiff', '.svg', '.ico', '.heic'},
    'pdf': {'.pdf'},
    'markdown': {'.md', '.markdown', '.mdown', '.mkd'},
    'text': {
        '.txt', '.rtf', '.log', '.json', '.xml', '.yaml', '.yml', '.toml', '.ini', '.conf',
        '.py', '.m', '.h', '.c', '.cc', '.cpp', '.js', '.ts', '.css', '.html', '.sh', '.csv', '.rs', '.go',
    },
    'audio': {'.mp3', '.m4a', '.aac', '.wav', '.flac', '.ogg', '.opus', '.aiff', '.wma', '.mka', '.m4b'},
    'video': {'.mp4', '.m4v', '.mov', '.mkv', '.webm', '.avi', '.ogv', '.mpeg', '.mpg', '.ts', '.flv', '.wmv', '.3gp'},
    'archive': {'.zip', '.tar', '.gz', '.bz2', '.xz', '.zst', '.7z', '.rar', '.tgz'},
    'package': {'.deb', '.rpm', '.flatpak', '.flatpakref', '.flatpakrepo', '.appimage'},
}

_KIND_TINTS = {
    'image': (42, 132, 235),
    'pdf': (210, 62, 68),
    'markdown': (54, 128, 214),
    'text': (88, 108, 140),
    'audio': (204, 68, 126),
    'video': (108, 78, 218),
    'archive': (194, 128, 36),
    'package': (28, 146, 112),
    'folder': (66, 99, 235),
    'file': (112, 126, 152),
}


def normalize_folder_path(raw: str) -> str | None:
    """Accept absolute paths, folder:// URIs, or local file:// URIs and normalize them."""
    if not isinstance(raw, str):
        return None
    text = raw.strip()
    if not text or '\x00' in text:
        return None
    path: str | None = None
    if text.startswith('/'):
        path = text
    elif text.startswith('folder://') or text.startswith('file://'):
        parsed = urlparse(text)
        scheme = parsed.scheme.lower()
        if scheme not in ('folder', 'file'):
            return None
        if parsed.netloc and parsed.netloc.lower() != 'localhost':
            return None
        if scheme == 'file':
            try:
                local, host = GLib.filename_from_uri(text)
                if host and host.lower() != 'localhost':
                    return None
                path = local
            except GLib.Error:
                return None
        else:
            path = unquote(parsed.path)
    else:
        return None
    if not path or not path.startswith('/'):
        return None
    norm = os.path.normpath(path)
    if norm != '/':
        norm = norm.rstrip('/')
    return norm or '/'


def folder_key(path: str) -> str:
    norm = normalize_folder_path(path) or path
    return FOLDER_KEY_PREFIX + norm


def folder_path_from_key(key: str) -> str | None:
    if not isinstance(key, str) or not key.startswith(FOLDER_KEY_PREFIX):
        return None
    return normalize_folder_path(key[len(FOLDER_KEY_PREFIX):])


def is_folder_key(key: str) -> bool:
    return isinstance(key, str) and key.startswith(FOLDER_KEY_PREFIX)


def folder_display_name(path: str) -> str:
    norm = normalize_folder_path(path) or path
    if norm == '/':
        return 'File System'
    return os.path.basename(norm) or norm


def folder_uri(path: str) -> str:
    norm = normalize_folder_path(path) or path
    try:
        file_uri = GLib.filename_to_uri(norm, None)
        return FOLDER_URI_PREFIX + file_uri[len('file://'):]
    except GLib.Error:
        return FOLDER_URI_PREFIX + norm


def classify_file(path: str, is_dir: bool = False) -> str:
    if is_dir:
        return 'folder'
    ext = os.path.splitext(path)[1].lower()
    for kind, exts in _KIND_EXTENSIONS.items():
        if ext in exts:
            return kind
    return 'file'


def format_size(size: int) -> str:
    value = max(0, int(size))
    if value < 1024:
        return f'{value} B'
    for unit in ('KB', 'MB', 'GB', 'TB'):
        value /= 1024.0
        if value < 10.0:
            return f'{value:.1f} {unit}'
        if value < 1024.0 or unit == 'TB':
            return f'{value:.0f} {unit}'
    return f'{int(size)} B'


def format_relative_time(mtime: float, now: float | None = None) -> str:
    cur = time.time() if now is None else now
    delta = max(0.0, cur - mtime)
    if delta < 60:
        return 'Just now'
    if delta < 3600:
        mins = int(delta // 60)
        return f'{mins}m ago'
    if delta < 86400:
        hrs = int(delta // 3600)
        return f'{hrs}h ago'
    days = int(delta // 86400)
    if days == 1:
        return 'Yesterday'
    if days < 7:
        return f'{days}d ago'
    return datetime.fromtimestamp(mtime).strftime('%b %-d')


@dataclass(frozen=True)
class StackEntry:
    path: str
    name: str
    kind: str
    is_dir: bool
    size: int
    mtime: float
    meta: str

    @property
    def accessible(self) -> str:
        kind_label = 'folder' if self.is_dir else self.kind
        return f'{self.name}, {kind_label}, {self.meta}'


@dataclass(frozen=True)
class FolderSnapshot:
    path: str
    title: str
    sort_mode: str
    entries: tuple[StackEntry, ...]
    total_count: int
    exists: bool
    top_kind: str
    signature: tuple
    unread: bool = False  # still waiting for the first look

    @property
    def key(self) -> str:
        return folder_key(self.path)


def unread_folder(path: str, sort_mode: str) -> FolderSnapshot:
    """Stands in until a folder has been read for the first time."""
    return FolderSnapshot(path=path, title=folder_display_name(path), sort_mode=sort_mode, entries=(), total_count=0,
                          exists=True, top_kind='file', signature=(path, sort_mode, None), unread=True)


def folder_accessible_label(snapshot: FolderSnapshot) -> str:
    if snapshot.unread:
        return f'{snapshot.title} folder stack, reading'
    if not snapshot.exists:
        return f'{snapshot.title} folder stack, unavailable'
    if snapshot.total_count == 0:
        return f'{snapshot.title} folder stack, empty'
    word = 'item' if snapshot.total_count == 1 else 'items'
    return f'{snapshot.title} folder stack, {snapshot.total_count} {word}'


def natural_key(name: str) -> tuple:
    """Order names as a person counts: 1, 2, 10."""
    return [(int(part), '') if part.isdecimal() else (0, part)
            for part in re.split(r'(\d+)', name.casefold())], name


def scan_folder_stack(
    folder_path: str,
    sort_mode: str = 'recent',
    limit: int = MAX_STACK_ITEMS,
    now: float | None = None,
) -> FolderSnapshot:
    norm = normalize_folder_path(folder_path) or folder_path
    title = folder_display_name(norm)
    mode = sort_mode if sort_mode in SORT_MODES else 'recent'
    cur_time = time.time() if now is None else now
    if not os.path.isdir(norm):
        return FolderSnapshot(
            path=norm, title=title, sort_mode=mode, entries=(),
            total_count=0, exists=False, top_kind='file',
            signature=(norm, mode, False, 0, ()),
        )
    raw: list[tuple[str, str, bool, int, float]] = []
    try:
        with os.scandir(norm) as it:
            for dirent in it:
                if dirent.name.startswith('.'):
                    continue
                try:
                    st = dirent.stat(follow_symlinks=True)
                except OSError:
                    continue
                is_dir = stat.S_ISDIR(st.st_mode)
                raw.append((dirent.path, dirent.name, is_dir, int(st.st_size), float(st.st_mtime)))
    except OSError:
        return FolderSnapshot(
            path=norm, title=title, sort_mode=mode, entries=(),
            total_count=0, exists=False, top_kind='file',
            signature=(norm, mode, False, 0, ()),
        )

    if mode == 'name':
        raw.sort(key=lambda item: (natural_key(item[1]), -item[4]))
    else:
        raw.sort(key=lambda item: (-item[4], natural_key(item[1])))

    total = len(raw)
    entries: list[StackEntry] = []
    for path, name, is_dir, size, mtime in raw[:max(0, limit)]:
        kind = classify_file(path, is_dir=is_dir)
        rel = format_relative_time(mtime, cur_time)
        meta = rel if is_dir else f'{format_size(size)} · {rel}'
        entries.append(StackEntry(
            path=path, name=name, kind=kind, is_dir=is_dir,
            size=size, mtime=mtime, meta=meta,
        ))
    top_kind = entries[0].kind if entries else 'file'
    sig = (
        norm, mode, True, total,
        tuple((e.path, e.size, int(e.mtime), e.kind) for e in entries),
    )
    return FolderSnapshot(
        path=norm, title=title, sort_mode=mode, entries=tuple(entries),
        total_count=total, exists=True, top_kind=top_kind, signature=sig,
    )


# ---------------------------------------------------------------------------
# Freedesktop [Desktop Action ...] parser
# ---------------------------------------------------------------------------

@dataclass(frozen=True)
class DesktopAction:
    id: str
    name: str
    icon: str
    argv: tuple[str, ...]
    exec_raw: str


def _current_desktops(override: str | tuple[str, ...] | list[str] | None = None) -> tuple[str, ...]:
    if override is None:
        raw = os.getenv('XDG_CURRENT_DESKTOP', 'LumenStep')
        tokens = [t.strip().casefold() for t in raw.split(':') if t.strip()]
    elif isinstance(override, str):
        tokens = [t.strip().casefold() for t in override.split(':') if t.strip()]
    else:
        tokens = [str(t).strip().casefold() for t in override if str(t).strip()]
    return tuple(tokens) if tokens else ('lumenstep',)


def desktop_env_matches(
    only_show_in: list[str] | tuple[str, ...] | None,
    not_show_in: list[str] | tuple[str, ...] | None,
    current_desktops: str | tuple[str, ...] | list[str] | None = None,
) -> bool:
    current = set(_current_desktops(current_desktops))
    only = {v.strip().casefold() for v in (only_show_in or ()) if v and v.strip()}
    blocked = {v.strip().casefold() for v in (not_show_in or ()) if v and v.strip()}
    if only and current.isdisjoint(only):
        return False
    if blocked and not current.isdisjoint(blocked):
        return False
    return True


def _strip_field_codes_from_token(token: str, *, app_name: str, desktop_file: str) -> str:
    out: list[str] = []
    i = 0
    n = len(token)
    while i < n:
        ch = token[i]
        if ch == '%' and i + 1 < n:
            code = token[i + 1]
            if code == '%':
                out.append('%')
            elif code == 'c':
                out.append(app_name)
            elif code == 'k':
                out.append(desktop_file)
            elif code in ('f', 'F', 'u', 'U', 'd', 'D', 'n', 'N', 'v', 'm', 'i'):
                pass
            else:
                out.append('%' + code)
            i += 2
            continue
        out.append(ch)
        i += 1
    return ''.join(out)


def sanitize_exec(exec_line: str, *, app_name: str = '', icon: str = '', desktop_file: str = '') -> list[str]:
    """Parse a Freedesktop Exec= line and strip file/URL field codes safely."""
    if not isinstance(exec_line, str) or not exec_line.strip():
        return []
    try:
        ok, raw_argv = GLib.shell_parse_argv(exec_line)
        tokens = list(raw_argv) if ok and raw_argv else []
    except GLib.Error:
        try:
            tokens = shlex.split(exec_line)
        except ValueError:
            return []
    result: list[str] = []
    for tok in tokens:
        if tok in _FIELD_DROP_TOKENS:
            continue
        if tok == '%i':
            if icon:
                result.extend(['--icon', icon])
            continue
        if tok == '%c':
            if app_name:
                result.append(app_name)
            continue
        if tok == '%k':
            if desktop_file:
                result.append(desktop_file)
            continue
        if '%' in tok:
            cleaned = _strip_field_codes_from_token(tok, app_name=app_name, desktop_file=desktop_file)
            if cleaned:
                result.append(cleaned)
        else:
            result.append(tok)
    return result


def _keyfile_get_bool(kf: GLib.KeyFile, group: str, key: str) -> bool:
    try:
        return bool(kf.get_boolean(group, key))
    except GLib.Error:
        return False


def _keyfile_get_string(kf: GLib.KeyFile, group: str, key: str, *, localized: bool = False) -> str:
    try:
        if localized:
            val = kf.get_locale_string(group, key, None)
        else:
            val = kf.get_string(group, key)
        return val.strip() if val else ''
    except GLib.Error:
        return ''


def _keyfile_get_list(kf: GLib.KeyFile, group: str, key: str) -> list[str]:
    try:
        vals = kf.get_string_list(group, key)
        return [v.strip() for v in (vals or ()) if v and v.strip()]
    except GLib.Error:
        return []


def parse_desktop_actions(
    app_info,
    *,
    desktop_env: str | tuple[str, ...] | list[str] | None = None,
    limit: int = MAX_DESKTOP_ACTIONS,
) -> list[DesktopAction]:
    """Parse localized [Desktop Action <id>] quick actions from a GIO DesktopAppInfo."""
    if app_info is None:
        return []
    filename = app_info.get_filename() if hasattr(app_info, 'get_filename') else None
    app_name = app_info.get_display_name() if hasattr(app_info, 'get_display_name') else ''
    if filename and os.path.isfile(filename):
        kf = GLib.KeyFile()
        try:
            kf.load_from_file(filename, GLib.KeyFileFlags.NONE)
        except GLib.Error:
            return []
        if _keyfile_get_bool(kf, 'Desktop Entry', 'Hidden'):
            return []
        action_ids = _keyfile_get_list(kf, 'Desktop Entry', 'Actions')
        dbus_activatable = _keyfile_get_bool(kf, 'Desktop Entry', 'DBusActivatable')
        entry_icon = _keyfile_get_string(kf, 'Desktop Entry', 'Icon')
        actions: list[DesktopAction] = []
        seen_ids: set[str] = set()
        for aid in action_ids:
            if aid in seen_ids:
                continue
            group = f'Desktop Action {aid}'
            if not kf.has_group(group):
                continue
            if _keyfile_get_bool(kf, group, 'Hidden') or _keyfile_get_bool(kf, group, 'NoDisplay'):
                continue
            only_in = _keyfile_get_list(kf, group, 'OnlyShowIn')
            not_in = _keyfile_get_list(kf, group, 'NotShowIn')
            if not desktop_env_matches(only_in, not_in, current_desktops=desktop_env):
                continue
            try_exec = _keyfile_get_string(kf, group, 'TryExec')
            if try_exec:
                found = os.access(try_exec, os.X_OK) if os.path.isabs(try_exec) else bool(shutil.which(try_exec))
                if not found:
                    continue
            name = _keyfile_get_string(kf, group, 'Name', localized=True)
            if not name:
                continue
            icon = _keyfile_get_string(kf, group, 'Icon') or entry_icon
            exec_raw = _keyfile_get_string(kf, group, 'Exec')
            argv = sanitize_exec(exec_raw, app_name=app_name, icon=icon, desktop_file=filename)
            if not argv and not dbus_activatable:
                continue
            seen_ids.add(aid)
            actions.append(DesktopAction(
                id=aid, name=name, icon=icon, argv=tuple(argv), exec_raw=exec_raw,
            ))
            if len(actions) >= limit:
                break
        return actions

    # Fallback for in-memory keyfile entries or unit-test stubs.
    if not hasattr(app_info, 'list_actions'):
        return []
    actions = []
    seen_ids = set()
    for aid in (app_info.list_actions() or ()):
        if aid in seen_ids:
            continue
        name = ''
        if hasattr(app_info, 'get_action_name'):
            try:
                name = (app_info.get_action_name(aid) or '').strip()
            except Exception:
                name = ''
        if not name:
            name = aid.replace('-', ' ').replace('_', ' ').title()
        seen_ids.add(aid)
        actions.append(DesktopAction(id=aid, name=name, icon='', argv=(), exec_raw=''))
        if len(actions) >= limit:
            break
    return actions


# ---------------------------------------------------------------------------
# Recent Files from shared native history and the freedesktop bookmark list
# ---------------------------------------------------------------------------

def _parse_iso_timestamp(value: str | None) -> float:
    if not value or len(value) > 40 or not re.fullmatch(r'[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}'
                                     r'(\.[0-9]+)?(?:Z|[+-][0-9]{2}:[0-9]{2})', value):
        return 0.0
    text = value
    if text.endswith('Z'):
        text = text[:-1] + '+00:00'
    try:
        return datetime.fromisoformat(text).timestamp()
    except ValueError:
        return 0.0


def _app_match_tokens(desktop_key: str, app_info) -> set[str]:
    tokens: set[str] = set()
    if desktop_key:
        stem = desktop_key.removesuffix('.desktop').strip()
        if stem:
            tokens.add(stem.casefold())
            short_pkg = stem.rsplit('.', 1)[-1]
            if short_pkg:
                tokens.add(short_pkg.casefold())
                tokens.add(f'lumen-{short_pkg}'.casefold())
                tokens.add(f'lumen{short_pkg}'.casefold())
    if app_info is not None:
        if hasattr(app_info, 'get_display_name'):
            dname = (app_info.get_display_name() or '').strip()
            if dname:
                tokens.add(dname.casefold())
        if hasattr(app_info, 'get_executable'):
            exe = (app_info.get_executable() or '').strip()
            if exe:
                exe_base = os.path.basename(exe).casefold()
                if exe_base:
                    tokens.add(exe_base)
                    if exe_base.startswith('lumen-'):
                        tokens.add(exe_base[len('lumen-'):])
        if hasattr(app_info, 'get_string'):
            try:
                wm = (app_info.get_string('StartupWMClass') or '').strip()
                if wm:
                    tokens.add(wm.casefold())
            except Exception:
                pass
    return {t for t in tokens if len(t) >= 2}


def _safe_parse_xbel_bytes(raw: bytes):
    if len(raw) > MAX_XBEL_BYTES or b'\x00' in raw:
        raise ValueError('Invalid recently-used.xbel size or encoding')
    upper = raw.decode('utf-8').upper()
    if '<!ENTITY' in upper or '<!DOCTYPE' in upper:
        raise ValueError('Disallowed XML declaration in recently-used.xbel')
    return (SafeET or StdET).fromstring(raw)


def _local_bookmark_path(href: str) -> str:
    if not href.startswith('file://') or len(href) >= 3 * 4096 or '?' in href or '#' in href:
        return ''
    try:
        local_path, host = GLib.filename_from_uri(href)
    except GLib.Error:
        return ''
    return recent_path(local_path) if not host or host.lower() == 'localhost' else ''


def _recent_native_app(desktop_key: str) -> str:
    for app in RECENT_APPS:
        stem = desktop_key.removesuffix('.desktop').casefold()
        if stem in (f'org.lumenstep.{app.lower()}', f'lumen-{app.lower()}', f'lumen{app.lower()}'):
            return app
    return ''


@dataclass(frozen=True)
class RecentFile:
    path: str
    name: str
    kind: str
    timestamp: float
    label: str = ''


@dataclass(frozen=True)
class _ParsedBookmark:
    path: str
    mime: str
    timestamp: float
    app_times: dict[str, float]
    private: bool


class RecentFilesStore:
    """Safely read and filter per-application recent local files from recently-used.xbel."""

    def __init__(self, path: str | Path | None = None):
        self._explicit_path = Path(path) if path is not None else None
        self._cache_sig: tuple | None = None
        self._bookmarks: tuple[_ParsedBookmark, ...] = ()

    @property
    def path(self) -> Path:
        if self._explicit_path is not None:
            return self._explicit_path
        return recent_xbel_path()

    def _load(self, mounts: tuple[str, ...]) -> tuple[_ParsedBookmark, ...]:
        xbel = self.path
        if any(under(str(xbel), mount) for mount in mounts):
            return ()
        try:
            st = xbel.lstat()
        except OSError:
            self._cache_sig = None
            self._bookmarks = ()
            return ()
        if st.st_size > MAX_XBEL_BYTES or not stat.S_ISREG(st.st_mode):
            return ()
        sig = (str(xbel), st.st_ino, st.st_mtime_ns, st.st_size)
        if sig == self._cache_sig:
            return self._bookmarks
        try:
            raw = read_bounded(xbel, MAX_XBEL_BYTES)
            root = _safe_parse_xbel_bytes(raw)
        except (OSError, ValueError, StdET.ParseError):
            self._cache_sig = sig
            self._bookmarks = ()
            return ()
        except Exception:
            self._cache_sig = sig
            self._bookmarks = ()
            return ()

        parsed: list[_ParsedBookmark] = []
        for bm in root.findall('bookmark') if root.tag == 'xbel' else ():
            norm = _local_bookmark_path(bm.attrib.get('href', ''))
            if not norm:
                continue
            ts = max(
                _parse_iso_timestamp(bm.attrib.get('visited')),
                _parse_iso_timestamp(bm.attrib.get('modified')),
                _parse_iso_timestamp(bm.attrib.get('added')),
            )
            infos = bm.findall('info')
            private = False
            mime = ''
            app_times: dict[str, float] = {}
            for info in infos:
                for meta in info.findall('metadata'):
                    if meta.find(_BOOKMARK_PRIVATE_TAG) is not None:
                        private = True
                    mime_el = meta.find(_MIME_TYPE_TAG)
                    if mime_el is not None and mime_el.attrib.get('type'):
                        mime = mime_el.attrib['type'].strip().casefold()
                    apps_el = meta.find(_BOOKMARK_APPS_TAG)
                    if apps_el is not None:
                        for app_el in apps_el.findall(_BOOKMARK_APP_TAG):
                            name = (app_el.get('name') or '').strip().casefold()
                            exec_attr = (app_el.get('exec') or '').strip()
                            mod_ts = _parse_iso_timestamp(app_el.get('modified'))
                            # Include command tokens for wrappers such as "lumen-gnustep editor".
                            app_tokens = {os.path.basename(tok.strip("'\"")).casefold()
                                          for tok in exec_attr.split() if not tok.startswith(('%', '-'))}
                            if name:
                                app_tokens.add(name)
                            for token in app_tokens:
                                if token:
                                    app_times[token] = max(app_times.get(token, 0), mod_ts)
                            ts = max(ts, mod_ts)
            parsed.append(_ParsedBookmark(
                path=norm,
                mime=mime,
                timestamp=ts,
                app_times=app_times,
                private=private,
            ))
        self._cache_sig = sig
        self._bookmarks = tuple(parsed)
        return self._bookmarks

    def recent_for_app(
        self,
        desktop_key: str,
        app_info=None,
        *,
        limit: int = MAX_RECENT_FILES,
    ) -> list[RecentFile]:
        state = recent_state()
        if not state or not state['enabled'] or limit <= 0:
            return []
        home = recent_path(str(Path.home()))
        mounts = blocked_mounts(home)
        bookmarks = self._load(mounts)
        private = {bookmark.path for bookmark in bookmarks if bookmark.private}
        now = time.time()
        since = now - state['days'] * 86400 if state['days'] else 0
        tokens = _app_match_tokens(desktop_key, app_info)
        native_app = _recent_native_app(desktop_key)
        supported_mimes: set[str] = set()
        if app_info is not None and hasattr(app_info, 'get_supported_types'):
            try:
                supported_mimes = {t.strip().casefold() for t in (app_info.get_supported_types() or ()) if t}
            except Exception:
                pass

        ranked: dict[str, tuple[int, float, str]] = {}

        def consider(path, timestamp, direct):
            if path in private or not eligible_path(path, state, home, mounts):
                return
            candidate = (0 if direct else 1, -timestamp, path)
            if path not in ranked or candidate < ranked[path]:
                ranked[path] = candidate

        if native_app:
            for item in state['items']:
                timestamp = item['apps'].get(native_app, 0)
                if since < timestamp <= now:
                    consider(item['path'], timestamp, True)
        app_cutoff = max(state['appCutoffs'].get(desktop_key, 0), state['appCutoffs'].get('app:' + native_app, 0))
        for bm in bookmarks:
            matched = tokens.intersection(bm.app_times)
            # A different app may update this bookmark without reopening it here.
            app_timestamp = max((bm.app_times[token] for token in matched), default=0)
            timestamp = app_timestamp or (0 if matched and app_cutoff else bm.timestamp)
            if not xbel_since(state, bm.path, since, desktop_key, native_app) < timestamp <= now:
                continue
            if matched or (bm.mime and bm.mime in supported_mimes):
                consider(bm.path, timestamp, bool(matched))

        selected = []
        for entry in sorted(ranked.values()):
            if readable_document(entry[2]):
                selected.append(entry)
                if len(selected) == limit:
                    break
        names = [os.path.basename(path) for _, _, path in selected]
        dup_counts: dict[str, int] = {}
        for name in names:
            dup_counts[name] = dup_counts.get(name, 0) + 1
        result: list[RecentFile] = []
        for _, neg_ts, path in selected:
            name = os.path.basename(path)
            label = name
            if dup_counts.get(name, 0) > 1:
                parent = os.path.basename(os.path.dirname(path))
                if parent:
                    label = f'{name}  ·  {parent}'
            result.append(RecentFile(
                path=path, name=name, kind=classify_file(path),
                timestamp=-neg_ts, label=label,
            ))
        return result

    def clear_for_app(self, desktop_key: str, app_info=None) -> bool:
        """Clear this app's recents from LumenStep's view."""
        return clear_recent_app(desktop_key, _recent_native_app(desktop_key))


# ---------------------------------------------------------------------------
# Safe Keep Both file transfers (zero silent overwrite)
# ---------------------------------------------------------------------------

def _split_keep_both_name(name: str, is_dir: bool) -> tuple[str, str]:
    if is_dir:
        return name, ''
    # Keep double extensions like .tar.gz intact.
    for ext in ('.tar.gz', '.tar.bz2', '.tar.xz', '.tar.zst'):
        if name.lower().endswith(ext) and len(name) > len(ext):
            return name[:-len(ext)], name[-len(ext):]
    stem, ext = os.path.splitext(name)
    if not stem:
        return name, ''
    return stem, ext


def unique_keep_both_path(dest_dir: str, name: str, *, is_dir: bool = False) -> str:
    """Return an unused path inside dest_dir using '<stem> (N)<ext>' numbering."""
    candidate = os.path.join(dest_dir, name)
    if not os.path.lexists(candidate):
        return candidate
    stem, ext = _split_keep_both_name(name, is_dir)
    n = 2
    while True:
        alt = os.path.join(dest_dir, f'{stem} ({n}){ext}')
        if not os.path.lexists(alt):
            return alt
        n += 1


class Stopped(Exception):
    """The person is signing out."""


def _reserve(dest_dir: str, name: str, is_dir: bool) -> str:
    """Take an unused name, as an empty file or folder that a finished one then replaces."""
    while True:
        path = unique_keep_both_path(dest_dir, name, is_dir=is_dir)
        try:
            if is_dir:
                os.mkdir(path)
            else:
                os.close(os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600))
            return path
        except FileExistsError:
            continue


def _discard(path: str) -> None:
    if os.path.isdir(path) and not os.path.islink(path):
        shutil.rmtree(path, ignore_errors=True)
    else:
        Path(path).unlink(missing_ok=True)


def _put_in_place(path: str, dest_dir: str, name: str) -> str:
    """Rename to an unused name. Nothing that is there is replaced."""
    is_dir = os.path.isdir(path) and not os.path.islink(path)
    final = _reserve(dest_dir, name, is_dir)
    try:
        os.rename(path, final)
    except BaseException:
        # Still the empty one that was just made.
        os.rmdir(final) if is_dir else os.unlink(final)
        raise
    return final


def _copy_whole(src: str, dest_dir: str, name: str, move: bool, stop: threading.Event | None) -> str:
    """Copy under a hidden name first, so a copy that is cut off never looks like the real thing."""
    def copy(source: str, target: str) -> None:
        if stop is not None and stop.is_set():
            raise Stopped
        if os.path.islink(source):
            try:
                os.symlink(os.readlink(source), target)
            except OSError:
                if move:
                    raise  # The original would be gone. A drive that keeps no links just goes without in a copy.
            return
        if os.path.isdir(source):
            os.mkdir(target)
            for entry in os.scandir(source):
                copy(entry.path, os.path.join(target, entry.name))
        elif os.path.isfile(source):
            with open(source, 'rb') as in_f, open(target, 'xb') as out_f:
                while chunk := in_f.read(1024 * 1024):
                    if stop is not None and stop.is_set():
                        raise Stopped
                    out_f.write(chunk)
                out_f.flush()
                os.fsync(out_f.fileno())
        else:
            return  # A socket or a pipe has no contents, and reading one would wait forever.
        try:
            shutil.copystat(source, target)
        except OSError:
            pass  # Some drives keep no permissions.

    part = os.path.join(dest_dir, f'{UNFINISHED}{os.getpid()}-{uuid.uuid4().hex[:8]}')
    try:
        copy(src, part)
        return _put_in_place(part, dest_dir, name)
    except BaseException:
        _discard(part)
        raise


def _discard_unfinished(folder: str) -> None:
    """Remove what a copy left when its session ended in the middle."""
    try:
        names = [n for n in os.listdir(folder) if re.fullmatch(re.escape(UNFINISHED) + r'\d+-[0-9a-f]{8}', n)]
    except OSError:
        return
    for name in names:
        if not os.path.exists(f'/proc/{name[len(UNFINISHED):].split("-")[0]}'):
            _discard(os.path.join(folder, name))


def _why(error: OSError) -> str:
    return {errno.ENOSPC: 'There is not enough space.', errno.EDQUOT: 'There is not enough space.',
            errno.EACCES: 'You do not have permission.', errno.EPERM: 'You do not have permission.',
            errno.EROFS: 'That folder cannot be changed.',
            errno.EFBIG: 'It is too large for that drive.'}.get(error.errno, 'It could not be read or written.')


def transfer_files_to_folder(
    sources: list[str] | tuple[str, ...],
    dest_folder: str,
    *,
    move: bool = False,
    stop: threading.Event | None = None,
) -> tuple[list[str], list[str]]:
    """Copy or move local paths into dest_folder using safe Keep Both numbering.

    Returns (created_paths, error_messages). Never overwrites existing files, and
    never shows an unfinished one, also when the session ends in the middle.
    """
    dest = normalize_folder_path(dest_folder)
    if not dest or not os.path.isdir(dest) or not os.access(dest, os.W_OK | os.X_OK):
        return [], [f'Destination folder is not writable: {dest_folder}']
    dest_real = os.path.realpath(dest)
    _discard_unfinished(dest_real)
    created: list[str] = []
    errors: list[str] = []
    for raw in sources:
        src = normalize_folder_path(raw)
        if not src or not os.path.exists(src):
            errors.append(f'Missing source: {raw}')
            continue
        src_real = os.path.realpath(src)
        is_dir = os.path.isdir(src_real)
        if is_dir and (dest_real == src_real or dest_real.startswith(src_real + os.sep)):
            errors.append(f'Cannot place folder inside itself: {os.path.basename(src)}')
            continue
        name = os.path.basename(src)
        try:
            if move and os.path.dirname(src_real) == dest_real:
                continue
            try:
                if not move:
                    raise OSError(errno.EXDEV, 'a copy')
                created.append(_put_in_place(src_real, dest_real, name))
            except OSError as err:
                if err.errno != errno.EXDEV:
                    raise
                created.append(_copy_whole(src_real, dest_real, name, move, stop))
                if move:
                    shutil.rmtree(src_real) if is_dir else os.unlink(src_real)
        except Stopped:
            break
        except OSError as err:
            print(f'Not {"moved" if move else "copied"}:', err, file=sys.stderr, flush=True)
            errors.append(f'“{name}” was not {"moved" if move else "copied"}. {_why(err)}')
    return created, errors


# ---------------------------------------------------------------------------
# Quick Look preview payload & open dispatch helpers
# ---------------------------------------------------------------------------

def build_quick_look_payload(path: str) -> dict:
    """Build a bounded Quick Look preview payload for the stack popover."""
    norm = normalize_folder_path(path) or path
    name = os.path.basename(norm) or norm
    if not os.path.exists(norm):
        return dict(
            path=norm, name=name, kind='file', subtitle='Item is no longer available',
            lines=[], image_png_b64='', image_width=0, image_height=0,
        )
    is_dir = os.path.isdir(norm)
    kind = classify_file(norm, is_dir=is_dir)
    try:
        st = os.stat(norm)
        meta = format_relative_time(st.st_mtime) if is_dir else f'{format_size(st.st_size)} · {format_relative_time(st.st_mtime)}'
    except OSError:
        meta = ''

    if is_dir:
        snap = scan_folder_stack(norm, sort_mode='name', limit=8)
        count_word = 'item' if snap.total_count == 1 else 'items'
        subtitle = f'Folder · {snap.total_count} {count_word}'
        lines = [f'• {e.name}' for e in snap.entries] or ['Empty folder']
        return dict(
            path=norm, name=name, kind='folder', subtitle=subtitle,
            lines=lines, image_png_b64='', image_width=0, image_height=0,
        )

    if kind == 'image':
        try:
            import gi
            gi.require_version('GdkPixbuf', '2.0')
            from gi.repository import GdkPixbuf
            fmt, orig_w, orig_h = GdkPixbuf.Pixbuf.get_file_info(norm)
            if not fmt or orig_w * orig_h > MAX_IMAGE_PIXELS:  # Decoding takes four bytes for each.
                raise ValueError('no picture, or too large')
            pb = GdkPixbuf.Pixbuf.new_from_file_at_scale(norm, 288, 196, True)
            ok, png_bytes = pb.save_to_bufferv('png', [], [])
            if ok and png_bytes:
                dims = f'{orig_w} × {orig_h}' if orig_w and orig_h else 'Image'
                return dict(
                    path=norm, name=name, kind='image',
                    subtitle=f'{dims} · {meta}' if meta else dims,
                    lines=[], image_png_b64=base64.b64encode(png_bytes).decode('ascii'),
                    image_width=int(pb.get_width()), image_height=int(pb.get_height()),
                )
        except Exception:
            pass
        return dict(
            path=norm, name=name, kind='image', subtitle=f'Image · {meta}' if meta else 'Image',
            lines=['Preview unavailable for this image format'], image_png_b64='', image_width=0, image_height=0,
        )

    if kind == 'pdf':
        try:
            with open(norm, 'rb') as fp:
                sample = fp.read(MAX_PDF_SCAN_BYTES)
            lines_raw = sample[:16].decode('ascii', errors='ignore').splitlines()
            header = lines_raw[0].strip() if lines_raw else ''
            ver = header[5:] if header.startswith('%PDF-') else ''
            pages = len(re.findall(rb'/Type\s*/Page\b', sample))
            lines = [f'PDF Document' + (f' {ver}' if ver else '')]
            if pages:
                lines.append(f'{pages} page{"s" if pages != 1 else ""} detected')
            lines.append(f'Location: {os.path.dirname(norm)}')
            lines.append('Press Return to open in Preview')
            return dict(
                path=norm, name=name, kind='pdf',
                subtitle=f'PDF · {meta}' if meta else 'PDF document',
                lines=lines, image_png_b64='', image_width=0, image_height=0,
            )
        except OSError:
            pass

    if kind in ('markdown', 'text'):
        try:
            with open(norm, 'rb') as fp:
                raw = fp.read(MAX_PREVIEW_BYTES)
            decoded = raw.decode('utf-8', errors='replace').replace('\r\n', '\n').replace('\r', '\n')
            lines = [line[:120] for line in decoded.split('\n')][:14]
            if not any(l.strip() for l in lines):
                lines = ['(Empty file)']
            label = 'Markdown' if kind == 'markdown' else 'Text'
            return dict(
                path=norm, name=name, kind=kind,
                subtitle=f'{label} · {meta}' if meta else label,
                lines=lines, image_png_b64='', image_width=0, image_height=0,
            )
        except OSError:
            pass

    label = kind.capitalize()
    return dict(
        path=norm, name=name, kind=kind,
        subtitle=f'{label} · {meta}' if meta else label,
        lines=[f'Location: {os.path.dirname(norm)}', 'Press Return to open'],
        image_png_b64='', image_width=0, image_height=0,
    )


def open_folder_in_files(desktop, folder_path: str) -> bool:
    norm = normalize_folder_path(folder_path)
    if not norm:
        return False
    fm = getattr(desktop, 'file_manager', None)
    if fm is not None and hasattr(fm, 'dispatch_files'):
        fm.dispatch_files([norm])
        return True
    try:
        uri = GLib.filename_to_uri(norm, None)
        Gio.AppInfo.launch_default_for_uri(uri, None)
        return True
    except GLib.Error:
        return False


def open_item_default(desktop, item_path: str) -> bool:
    norm = normalize_folder_path(item_path)
    if not norm or not os.path.exists(norm):
        return False
    if os.path.isdir(norm):
        return open_folder_in_files(desktop, norm)
    # The shared opener starts the file's app, or says that no app on this
    # computer opens that kind of file and leads to one that does.
    opener = os.environ.get('LUMEN_OPEN') or '/usr/lib/lumenstep/bin/lumen-open'
    if os.access(opener, os.X_OK):
        try:
            subprocess.Popen([opener, '--', norm], stdin=subprocess.DEVNULL, start_new_session=True)
            return True
        except OSError:
            pass
    gfile = Gio.File.new_for_path(norm)
    try:
        content_type, _ = Gio.content_type_guess(norm, None)
        app = Gio.AppInfo.get_default_for_type(content_type, False) if content_type else None
        if app is not None:
            ctx = None
            try:
                from gi.repository import Gdk
                display = Gdk.Display.get_default()
                if display is not None:
                    ctx = display.get_app_launch_context()
            except Exception:
                ctx = None
            app.launch([gfile], ctx)
            return True
    except GLib.Error:
        pass
    kind = classify_file(norm)
    launcher = getattr(desktop, 'launcher', None)
    programs = getattr(launcher, 'programs', None) or {}
    fallback_map = {
        'image': 'Preview',
        'pdf': 'Preview',
        'markdown': 'Editor',
        'text': 'Editor',
        'audio': 'Listen',
    }
    prog = fallback_map.get(kind)
    if prog and prog in programs and hasattr(desktop, 'open'):
        desktop.open(prog, args=[norm])
        return True
    fm = getattr(desktop, 'file_manager', None)
    if fm is not None and hasattr(fm, 'reveal_path'):
        return bool(fm.reveal_path(norm))
    return False


# ---------------------------------------------------------------------------
# Cairo artwork: Layered folder stack dock icon + file-type vector glyphs
# ---------------------------------------------------------------------------

def _rounded_rect(ctx, x: float, y: float, w: float, h: float, r: float):
    r = max(0.0, min(r, w * 0.5, h * 0.5))
    ctx.new_sub_path()
    ctx.arc(x + w - r, y + r, r, -math.pi * 0.5, 0.0)
    ctx.arc(x + w - r, y + h - r, r, 0.0, math.pi * 0.5)
    ctx.arc(x + r, y + h - r, r, math.pi * 0.5, math.pi)
    ctx.arc(x + r, y + r, r, math.pi, 1.5 * math.pi)
    ctx.close_path()


def draw_kind_glyph(ctx, kind: str, x: float, y: float, size: float, rgb: tuple[float, float, float]):
    """Draw a crisp 20-unit vector file-type glyph matching kit/LumenIcons.h."""
    s = size / 20.0
    ctx.save()
    ctx.translate(x, y)
    ctx.scale(s, s)
    ctx.set_source_rgb(*rgb)
    ctx.set_line_width(1.75)
    ctx.set_line_cap(1)   # ROUND
    ctx.set_line_join(1)  # ROUND
    if kind == 'folder':
        ctx.new_path()
        ctx.move_to(2, 8); ctx.line_to(2, 5); ctx.line_to(3, 4); ctx.line_to(8, 4)
        ctx.line_to(10, 6); ctx.line_to(17, 6); ctx.line_to(18, 7); ctx.line_to(18, 15)
        ctx.line_to(17, 16); ctx.line_to(3, 16); ctx.line_to(2, 15); ctx.close_path()
        ctx.move_to(13, 6); ctx.line_to(10, 9); ctx.line_to(2, 9)
        ctx.stroke()
    elif kind == 'image':
        _rounded_rect(ctx, 2, 3, 16, 14, 2.5); ctx.stroke()
        ctx.new_path(); ctx.arc(12.5, 7, 1.2, 0, math.tau); ctx.stroke()
        ctx.new_path()
        ctx.move_to(2, 14); ctx.line_to(7, 9); ctx.line_to(11, 13)
        ctx.line_to(14, 11); ctx.line_to(18, 15); ctx.stroke()
    elif kind == 'audio':
        ctx.new_path(); ctx.arc(4.8, 14.5, 2.1, 0, math.tau); ctx.stroke()
        ctx.new_path(); ctx.arc(14.3, 12.7, 2.1, 0, math.tau); ctx.stroke()
        ctx.new_path()
        ctx.move_to(6.9, 14.5); ctx.line_to(6.9, 5); ctx.line_to(16.4, 3); ctx.line_to(16.4, 12.7)
        ctx.stroke()
    elif kind == 'video':
        _rounded_rect(ctx, 2, 4, 16, 12, 2); ctx.stroke()
        ctx.new_path(); ctx.move_to(8, 7); ctx.line_to(13, 10); ctx.line_to(8, 13); ctx.close_path()
        ctx.stroke()
    elif kind == 'archive':
        _rounded_rect(ctx, 2, 3, 16, 4, 1); ctx.stroke()
        ctx.new_path()
        ctx.move_to(3.5, 7); ctx.line_to(3.5, 17); ctx.line_to(16.5, 17); ctx.line_to(16.5, 7)
        ctx.move_to(8, 11); ctx.line_to(12, 11); ctx.stroke()
    elif kind == 'package':
        ctx.new_path()
        ctx.move_to(10, 2); ctx.line_to(17, 6); ctx.line_to(17, 14); ctx.line_to(10, 18)
        ctx.line_to(3, 14); ctx.line_to(3, 6); ctx.close_path()
        ctx.move_to(3, 6); ctx.line_to(10, 10); ctx.line_to(17, 6)
        ctx.move_to(10, 10); ctx.line_to(10, 18); ctx.stroke()
    else:
        ctx.new_path()
        ctx.move_to(4, 2); ctx.line_to(11, 2); ctx.line_to(16, 7); ctx.line_to(16, 18)
        ctx.line_to(4, 18); ctx.close_path()
        ctx.move_to(11, 2); ctx.line_to(11, 7); ctx.line_to(16, 7)
        ctx.move_to(7, 11); ctx.line_to(13, 11); ctx.move_to(7, 14); ctx.line_to(11, 14)
        ctx.stroke()
        if kind == 'pdf':
            ctx.new_path()
            ctx.rectangle(6.5, 10.2, 7.0, 2.2)
            ctx.fill()
    ctx.restore()


def render_folder_stack_icon(snapshot: FolderSnapshot, size: int, scale: int, palette: dict):
    """Render a layered folder-stack dock icon with subtle top-item preview sheets."""
    import cairo
    px = max(1, int(size * scale))
    surface = cairo.ImageSurface(cairo.FORMAT_ARGB32, px, px)
    surface.set_device_scale(scale, scale)
    ctx = cairo.Context(surface)
    s = size / 40.0
    ctx.scale(s, s)

    dark = palette.get('scheme') == 'dark'
    accent = palette.get('accent_outline', (66, 99, 235))
    ar, ag, ab = (c / 255.0 for c in accent)
    tint = _KIND_TINTS.get(snapshot.top_kind, accent)
    tr, tg, tb = (c / 255.0 for c in tint)

    # Back folder body + tab.
    ctx.new_path()
    ctx.move_to(4.0, 11.5)
    ctx.arc(7.5, 11.5, 3.5, math.pi, 1.5 * math.pi)
    ctx.line_to(15.2, 8.0)
    ctx.curve_to(16.6, 8.0, 17.5, 10.8, 19.2, 10.8)
    ctx.line_to(32.5, 10.8)
    ctx.arc(32.5, 14.3, 3.5, -math.pi * 0.5, 0.0)
    ctx.line_to(36.0, 31.5)
    ctx.arc(32.5, 31.5, 3.5, 0.0, math.pi * 0.5)
    ctx.line_to(7.5, 35.0)
    ctx.arc(7.5, 31.5, 3.5, math.pi * 0.5, math.pi)
    ctx.close_path()
    back_grad = cairo.LinearGradient(0, 8, 0, 35)
    back_grad.add_color_stop_rgb(0, min(1.0, ar * 0.90), min(1.0, ag * 0.92), min(1.0, ab * 0.95))
    back_grad.add_color_stop_rgb(1, ar * 0.62, ag * 0.66, ab * 0.78)
    ctx.set_source(back_grad)
    ctx.fill()

    # Stacked preview sheets peeking above the front pocket.
    if snapshot.total_count >= 2:
        ctx.save()
        ctx.translate(20.0, 16.0)
        ctx.rotate(-0.08)
        _rounded_rect(ctx, -11.5, -9.5, 23.0, 16.0, 2.2)
        ctx.set_source_rgba(0.92, 0.95, 1.0, 0.85 if dark else 0.94)
        ctx.fill_preserve()
        ctx.set_source_rgba(0.20, 0.28, 0.45, 0.22)
        ctx.set_line_width(0.8)
        ctx.stroke()
        ctx.restore()

    if snapshot.total_count >= 1:
        ctx.save()
        ctx.translate(20.5, 14.8)
        ctx.rotate(0.05)
        _rounded_rect(ctx, -11.0, -9.0, 22.0, 15.5, 2.2)
        ctx.set_source_rgb(0.98, 0.99, 1.0)
        ctx.fill_preserve()
        ctx.set_source_rgba(tr, tg, tb, 0.34)
        ctx.set_line_width(0.9)
        ctx.stroke()
        # Subtle colored stripe/glyph hinting at the top item's file type.
        _rounded_rect(ctx, -8.2, -6.2, 16.4, 3.6, 1.0)
        ctx.set_source_rgba(tr, tg, tb, 0.78)
        ctx.fill()
        ctx.set_source_rgba(0.22, 0.28, 0.40, 0.28)
        ctx.rectangle(-8.2, -0.8, 12.0, 1.3)
        ctx.fill()
        ctx.restore()

    # Front rounded folder pocket with calm top highlight.
    front_y = 14.8 if snapshot.total_count > 0 else 13.0
    _rounded_rect(ctx, 4.0, front_y, 32.0, 35.0 - front_y, 3.6)
    front_grad = cairo.LinearGradient(0, front_y, 0, 35.0)
    if dark:
        front_grad.add_color_stop_rgb(0, min(1.0, ar * 0.98 + 0.16), min(1.0, ag * 0.98 + 0.16), min(1.0, ab * 0.98 + 0.18))
        front_grad.add_color_stop_rgb(1, ar * 0.76, ag * 0.78, ab * 0.88)
    else:
        front_grad.add_color_stop_rgb(0, min(1.0, ar * 0.88 + 0.24), min(1.0, ag * 0.88 + 0.24), min(1.0, ab * 0.88 + 0.24))
        front_grad.add_color_stop_rgb(1, ar * 0.86, ag * 0.88, ab * 0.96)
    ctx.set_source(front_grad)
    ctx.fill_preserve()
    ctx.set_source_rgba(1.0, 1.0, 1.0, 0.42 if not dark else 0.24)
    ctx.set_line_width(0.9)
    ctx.stroke()

    # Subtle layered front mark hinting at stack depth.
    cx, cy = 20.0, front_y + (35.0 - front_y) * 0.52
    draw_kind_glyph(ctx, snapshot.top_kind if snapshot.total_count else 'folder', cx - 6.0, cy - 6.0, 12.0, (1.0, 1.0, 1.0))
    return surface
