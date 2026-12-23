# SPDX-License-Identifier: GPL-2.0-or-later
"""Pinned Dock folder stacks, Freedesktop Desktop Actions, recent files, and GTK stack popover."""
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
from tempfile import NamedTemporaryFile
import time
from urllib.parse import unquote, urlparse
import xml.etree.ElementTree as StdET

try:
    from defusedxml import ElementTree as SafeET
except ImportError:  # pragma: no cover - fallback guards against doctype/entity declarations
    SafeET = None

from gi.repository import Gio, GLib

FOLDER_KEY_PREFIX = 'folder:'
FOLDER_URI_PREFIX = 'folder://'
MAX_STACK_ITEMS = 12
MAX_RECENT_FILES = 5
MAX_DESKTOP_ACTIONS = 8
POPOVER_WIDTH = 320
MAX_XBEL_BYTES = 4 * 1024 * 1024
MAX_PREVIEW_BYTES = 8192
MAX_PDF_SCAN_BYTES = 256 * 1024
SORT_MODES = ('recent', 'name')

_FIELD_DROP_TOKENS = {'%f', '%F', '%u', '%U', '%d', '%D', '%n', '%N', '%v', '%m'}
_TEMP_SUFFIXES = ('.tmp', '.part', '.swp', '.swo', '.crdownload', '~')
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
    'package': {'.deb', '.rpm', '.flatpak', '.appimage'},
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

    @property
    def key(self) -> str:
        return folder_key(self.path)


def folder_accessible_label(snapshot: FolderSnapshot) -> str:
    if not snapshot.exists:
        return f'{snapshot.title} folder stack, unavailable'
    if snapshot.total_count == 0:
        return f'{snapshot.title} folder stack, empty'
    word = 'item' if snapshot.total_count == 1 else 'items'
    return f'{snapshot.title} folder stack, {snapshot.total_count} {word}'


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
        raw.sort(key=lambda item: (item[1].casefold(), -item[4]))
    else:
        raw.sort(key=lambda item: (-item[4], item[1].casefold()))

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
# Per-app Recent Files store (~/.local/share/recently-used.xbel)
# ---------------------------------------------------------------------------

def _parse_iso_timestamp(value: str | None) -> float:
    if not value:
        return 0.0
    text = value.strip()
    if text.endswith('Z'):
        text = text[:-1] + '+00:00'
    try:
        return datetime.fromisoformat(text).timestamp()
    except ValueError:
        return 0.0


def _is_under(path: str, prefix: str) -> bool:
    norm_prefix = os.path.normpath(prefix)
    if norm_prefix == '/':
        return path.startswith('/')
    return path == norm_prefix or path.startswith(norm_prefix + os.sep)


def _is_excluded_recent_path(path: str, *, home_dir: str, runtime_dir: str) -> bool:
    if not path or not path.startswith('/'):
        return True
    if '/.local/share/Trash/' in path or path.endswith('/.local/share/Trash'):
        return True
    base = os.path.basename(path)
    if not base or base.startswith('.') or base.startswith('.#'):
        return True
    lower_base = base.lower()
    if any(lower_base.endswith(suffix) for suffix in _TEMP_SUFFIXES):
        return True
    # Check hidden dot-segments relative to HOME when inside HOME so test
    # profiles under /tmp/.something or /home/.cache stay predictable.
    if home_dir and _is_under(path, home_dir):
        rel = os.path.relpath(path, home_dir)
        parts = rel.split(os.sep)
        if any(part.startswith('.') for part in parts if part and part != '.'):
            return True
    else:
        parts = path.split(os.sep)
        if any(part.startswith('.') for part in parts if part):
            return True
        for temp_root in ('/tmp', '/var/tmp', '/dev/shm'):
            if _is_under(path, temp_root):
                return True
    if runtime_dir and _is_under(path, runtime_dir):
        return True
    return False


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
                stripped = re.sub(r'\s*\(LumenStep\)\s*$', '', dname, flags=re.IGNORECASE).strip()
                if stripped:
                    tokens.add(stripped.casefold())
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
    if len(raw) > MAX_XBEL_BYTES:
        raise ValueError('recently-used.xbel exceeds size limit')
    if SafeET is not None:
        return SafeET.fromstring(raw)
    upper = raw.upper()
    if b'<!ENTITY' in upper or b'<!DOCTYPE' in upper:
        raise ValueError('Disallowed XML declaration in recently-used.xbel')
    return StdET.fromstring(raw)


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
    app_names: frozenset[str]
    app_execs: frozenset[str]
    private: bool


class RecentFilesStore:
    """Safely read and filter per-application recent local files from recently-used.xbel."""

    def __init__(self, path: str | Path | None = None):
        self._explicit_path = Path(path) if path is not None else None
        self._cache_sig: tuple | None = None
        self._bookmarks: tuple[_ParsedBookmark, ...] = ()
        self._cleared_by_app: dict[str, tuple[float, set[str]]] = {}

    @property
    def path(self) -> Path:
        if self._explicit_path is not None:
            return self._explicit_path
        return Path(GLib.get_user_data_dir()) / 'recently-used.xbel'

    def _load(self) -> tuple[_ParsedBookmark, ...]:
        xbel = self.path
        try:
            st = xbel.stat()
        except OSError:
            self._cache_sig = None
            self._bookmarks = ()
            return ()
        if st.st_size > MAX_XBEL_BYTES or not stat.S_ISREG(st.st_mode):
            return ()
        sig = (str(xbel), st.st_mtime_ns, st.st_size)
        if sig == self._cache_sig:
            return self._bookmarks
        try:
            raw = xbel.read_bytes()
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
        for bm in root.findall('bookmark'):
            href = (bm.attrib.get('href') or '').strip()
            if not href.startswith('file://'):
                continue
            try:
                local_path, host = GLib.filename_from_uri(href)
                if host and host.lower() != 'localhost':
                    continue
            except GLib.Error:
                continue
            if not local_path or not local_path.startswith('/'):
                continue
            norm = os.path.normpath(local_path)
            ts = max(
                _parse_iso_timestamp(bm.attrib.get('visited')),
                _parse_iso_timestamp(bm.attrib.get('modified')),
                _parse_iso_timestamp(bm.attrib.get('added')),
            )
            info = bm.find('info')
            private = False
            mime = ''
            app_names: set[str] = set()
            app_execs: set[str] = set()
            if info is not None:
                for meta in info.findall('metadata'):
                    if meta.find(_BOOKMARK_PRIVATE_TAG) is not None:
                        private = True
                    mime_el = meta.find(_MIME_TYPE_TAG)
                    if mime_el is not None and mime_el.attrib.get('type'):
                        mime = mime_el.attrib['type'].strip().casefold()
                    apps_el = meta.find(_BOOKMARK_APPS_TAG)
                    if apps_el is not None:
                        for app_el in apps_el.findall(_BOOKMARK_APP_TAG):
                            name = (app_el.attrib.get('name') or '').strip().casefold()
                            if name:
                                app_names.add(name)
                            exec_attr = (app_el.attrib.get('exec') or '').strip()
                            if exec_attr:
                                first = exec_attr.split()[0].strip('\'"')
                                if first:
                                    app_execs.add(os.path.basename(first).casefold())
                                # Also check command tokens for wrappers like `lumen-gnustep editor`.
                                for tok in exec_attr.split():
                                    tok_clean = os.path.basename(tok.strip('\'"')).casefold()
                                    if tok_clean and not tok_clean.startswith('%') and not tok_clean.startswith('-'):
                                        app_execs.add(tok_clean)
                            mod_ts = _parse_iso_timestamp(app_el.attrib.get('modified'))
                            if mod_ts > ts:
                                ts = mod_ts
            parsed.append(_ParsedBookmark(
                path=norm,
                mime=mime,
                timestamp=ts,
                app_names=frozenset(app_names),
                app_execs=frozenset(app_execs),
                private=private,
            ))
        self._cache_sig = sig
        self._bookmarks = tuple(parsed)
        return self._bookmarks

    def _matches_app(self, bm: _ParsedBookmark, tokens: set[str]) -> bool:
        if not tokens:
            return False
        return not tokens.isdisjoint(bm.app_names) or not tokens.isdisjoint(bm.app_execs)

    def recent_for_app(
        self,
        desktop_key: str,
        app_info=None,
        *,
        limit: int = MAX_RECENT_FILES,
    ) -> list[RecentFile]:
        bookmarks = self._load()
        if not bookmarks or limit <= 0:
            return []
        home_dir = os.path.normpath(str(Path.home()))
        runtime_dir = os.path.normpath(os.getenv('XDG_RUNTIME_DIR', '')) if os.getenv('XDG_RUNTIME_DIR') else ''
        tokens = _app_match_tokens(desktop_key, app_info)
        supported_mimes: set[str] = set()
        if app_info is not None and hasattr(app_info, 'get_supported_types'):
            try:
                supported_mimes = {t.strip().casefold() for t in (app_info.get_supported_types() or ()) if t}
            except Exception:
                supported_mimes = set()
        cleared_at, cleared_paths = self._cleared_by_app.get(desktop_key, (0.0, set()))

        ranked: list[tuple[int, float, str]] = []
        seen: set[str] = set()
        for bm in bookmarks:
            if bm.private or bm.path in seen:
                continue
            if _is_excluded_recent_path(bm.path, home_dir=home_dir, runtime_dir=runtime_dir):
                continue
            if bm.path in cleared_paths and bm.timestamp <= cleared_at:
                continue
            direct = self._matches_app(bm, tokens)
            mime_hit = bool(bm.mime and bm.mime in supported_mimes)
            if not direct and not mime_hit:
                continue
            if not (os.path.isfile(bm.path) and os.access(bm.path, os.R_OK)):
                continue
            seen.add(bm.path)
            ranked.append((0 if direct else 1, -bm.timestamp, bm.path))

        ranked.sort()
        selected = ranked[:limit]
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
        """Clear matching app entries from recently-used.xbel atomically."""
        current = self.recent_for_app(desktop_key, app_info, limit=50)
        cleared_paths = {item.path for item in current}
        max_ts = max((item.timestamp for item in current), default=time.time())
        prev_ts, prev_paths = self._cleared_by_app.get(desktop_key, (0.0, set()))
        self._cleared_by_app[desktop_key] = (max(prev_ts, max_ts), prev_paths | cleared_paths)

        xbel = self.path
        if not xbel.is_file():
            return bool(cleared_paths)
        try:
            st = xbel.stat()
            if st.st_size > MAX_XBEL_BYTES:
                return False
            raw = xbel.read_bytes()
            root = _safe_parse_xbel_bytes(raw)
        except Exception:
            return False

        tokens = _app_match_tokens(desktop_key, app_info)
        changed = False
        for bm in list(root.findall('bookmark')):
            info = bm.find('info')
            if info is None:
                continue
            for meta in info.findall('metadata'):
                apps_el = meta.find(_BOOKMARK_APPS_TAG)
                if apps_el is None:
                    continue
                for app_el in list(apps_el.findall(_BOOKMARK_APP_TAG)):
                    name = (app_el.attrib.get('name') or '').strip().casefold()
                    exec_attr = (app_el.attrib.get('exec') or '').strip()
                    exec_tokens = {
                        os.path.basename(t.strip('\'"')).casefold()
                        for t in exec_attr.split()
                        if t and not t.startswith('%') and not t.startswith('-')
                    }
                    if (name and name in tokens) or not tokens.isdisjoint(exec_tokens):
                        apps_el.remove(app_el)
                        changed = True
                if len(apps_el.findall(_BOOKMARK_APP_TAG)) == 0:
                    root.remove(bm)
                    changed = True
                    break

        if not changed:
            return bool(cleared_paths)
        try:
            StdET.register_namespace('bookmark', _XBEL_NS)
            StdET.register_namespace('mime', _MIME_NS)
            data = StdET.tostring(root, encoding='utf-8', xml_declaration=True)
            with NamedTemporaryFile('wb', dir=xbel.parent, delete=False) as tmp:
                try:
                    tmp.write(data)
                    tmp.flush()
                    os.fsync(tmp.fileno())
                    os.replace(tmp.name, xbel)
                finally:
                    Path(tmp.name).unlink(missing_ok=True)
            self._cache_sig = None
        except OSError:
            return False
        return True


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


def _copy_file_exclusive(src: str, dest_dir: str, name: str) -> str:
    """Atomically reserve a new file via O_CREAT|O_EXCL and copy bytes without overwriting."""
    stem, ext = _split_keep_both_name(name, False)
    n = 1
    while True:
        target_name = name if n == 1 else f'{stem} ({n}){ext}'
        dst = os.path.join(dest_dir, target_name)
        try:
            fd = os.open(dst, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o644)
        except FileExistsError:
            n += 1
            continue
        try:
            with os.fdopen(fd, 'wb') as out_f, open(src, 'rb') as in_f:
                shutil.copyfileobj(in_f, out_f, length=65536)
                out_f.flush()
                os.fsync(out_f.fileno())
            try:
                shutil.copystat(src, dst)
            except OSError:
                pass
            return dst
        except Exception:
            Path(dst).unlink(missing_ok=True)
            raise


def _mkdir_exclusive(dest_dir: str, name: str) -> str:
    stem, ext = _split_keep_both_name(name, True)
    n = 1
    while True:
        target_name = name if n == 1 else f'{stem} ({n}){ext}'
        dst = os.path.join(dest_dir, target_name)
        try:
            os.mkdir(dst)
            return dst
        except FileExistsError:
            n += 1


def _copy_dir_exclusive(src: str, dest_dir: str, name: str) -> str:
    dst_root = _mkdir_exclusive(dest_dir, name)
    try:
        for entry in os.scandir(src):
            if entry.is_dir(follow_symlinks=False):
                _copy_dir_exclusive(entry.path, dst_root, entry.name)
            elif entry.is_file(follow_symlinks=False):
                _copy_file_exclusive(entry.path, dst_root, entry.name)
        return dst_root
    except Exception:
        shutil.rmtree(dst_root, ignore_errors=True)
        raise


def _move_file_exclusive(src: str, dest_dir: str, name: str) -> str:
    stem, ext = _split_keep_both_name(name, False)
    n = 1
    while True:
        target_name = name if n == 1 else f'{stem} ({n}){ext}'
        dst = os.path.join(dest_dir, target_name)
        try:
            os.link(src, dst)
        except FileExistsError:
            n += 1
            continue
        except OSError as err:
            if err.errno in (errno.EXDEV, errno.EPERM, errno.ENOSYS, errno.EOPNOTSUPP):
                created = _copy_file_exclusive(src, dest_dir, name)
                os.unlink(src)
                return created
            raise
        os.unlink(src)
        return dst


def transfer_files_to_folder(
    sources: list[str] | tuple[str, ...],
    dest_folder: str,
    *,
    move: bool = False,
) -> tuple[list[str], list[str]]:
    """Copy or move local paths into dest_folder using safe Keep Both numbering.

    Returns (created_paths, error_messages). Never overwrites existing files.
    """
    dest = normalize_folder_path(dest_folder)
    if not dest or not os.path.isdir(dest) or not os.access(dest, os.W_OK | os.X_OK):
        return [], [f'Destination folder is not writable: {dest_folder}']
    dest_real = os.path.realpath(dest)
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
            if is_dir:
                dst = _copy_dir_exclusive(src_real, dest_real, name)
                if move:
                    shutil.rmtree(src_real)
            elif move:
                dst = _move_file_exclusive(src_real, dest_real, name)
            else:
                dst = _copy_file_exclusive(src_real, dest_real, name)
            created.append(dst)
        except OSError as err:
            errors.append(f'{name}: {err.strerror or err}')
    return created, errors


# ---------------------------------------------------------------------------
# Quick Look preview payload & open dispatch helpers
# ---------------------------------------------------------------------------

def build_quick_look_payload(path: str) -> dict:
    """Build a bounded Quick Look preview payload shared by GTK and AppKit popovers."""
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


# ---------------------------------------------------------------------------
# GTK Temporary-plane Folder Stack Popover (with Quick Look preview)
# ---------------------------------------------------------------------------

def _hex_from_rgb(rgb: tuple[int, int, int]) -> str:
    return '#{:02x}{:02x}{:02x}'.format(*(max(0, min(255, int(c))) for c in rgb))


def popup_contains_press(background, card, event):
    """Translate a bubbled press from its GDK child window into the overlay."""
    window = event.window
    x, y = event.x, event.y
    while window != background.get_window():
        if window is None:
            return False
        x, y = window.coords_to_parent(x, y)
        window = window.get_parent()
    origin = card.translate_coordinates(background, 0, 0)
    if origin is None:
        return False
    left, top = origin
    return left <= x < left + card.get_allocated_width() and top <= y < top + card.get_allocated_height()


def _stack_css_for_palette(palette: dict) -> bytes:
    menu_bg = _hex_from_rgb(palette.get('menu_bg', (250, 251, 255)))
    border = _hex_from_rgb(palette.get('menu_border', (199, 203, 216)))
    fg = _hex_from_rgb(palette.get('menu_fg', (25, 34, 55)))
    muted = _hex_from_rgb(palette.get('fg_secondary', (89, 103, 130)))
    accent = _hex_from_rgb(palette.get('accent_outline', (66, 99, 235)))
    accent_fg = _hex_from_rgb(palette.get('accent_fg', (255, 255, 255)))
    card_bg = _hex_from_rgb(palette.get('card_bg', (255, 255, 255)))
    dark = palette.get('scheme') == 'dark'
    hover_bg = 'rgba(255,255,255,0.10)' if dark else 'rgba(20,40,70,0.06)'
    sel_bg = 'rgba(130,165,255,0.22)' if dark else 'rgba(66,99,235,0.14)'
    shadow = '0 12px 32px rgba(0,0,0,0.44)' if dark else '0 12px 32px rgba(15,23,42,0.18)'
    return f"""
#dock-menu .dock-menu-hdr {{
    margin: 0 10px;
}}
#dock-menu .dock-menu-hdr separator {{
    min-height: 1px;
    margin: 0;
    padding: 0;
    border: none;
    background: {border};
}}
#dock-menu .dock-menu-hdr label {{
    min-height: 22px;
    font-size: 11px;
    font-weight: 600;
    color: {muted};
}}
#dock-menu row.dock-menu-item {{
    min-height: 34px;
    padding: 0 10px;
}}
#dock-stack-card, #dock-stack-quicklook {{
    background: {menu_bg};
    border: 1px solid {border};
    border-radius: 12px;
    box-shadow: {shadow};
    color: {fg};
    padding: 10px;
}}
#dock-stack-card label, #dock-stack-quicklook label {{
    color: {fg};
    font-family: Inter, sans-serif;
}}
#dock-stack-card .stack-muted, #dock-stack-quicklook .stack-muted {{
    color: {muted};
    font-size: 12px;
}}
#dock-stack-card .stack-title, #dock-stack-quicklook .stack-title {{
    font-size: 14px;
    font-weight: 600;
}}
#dock-stack-card .stack-sep, #dock-stack-quicklook .stack-sep {{
    background: {border};
    min-height: 1px;
}}
#dock-stack-card .stack-seg button {{
    min-height: 26px;
    padding: 0 9px;
    border-radius: 7px;
    border: 1px solid transparent;
    background: transparent;
    color: {muted};
    font-size: 12px;
    box-shadow: none;
}}
#dock-stack-card .stack-seg button.active {{
    background: {sel_bg};
    color: {fg};
    font-weight: 600;
    border-color: alpha({accent}, 0.35);
}}
#dock-stack-card list, #dock-stack-card viewport, #dock-stack-card scrolledwindow {{
    background: transparent;
}}
#dock-stack-card row {{
    border-radius: 8px;
    padding: 4px 8px;
    min-height: 36px;
}}
#dock-stack-card row:hover {{
    background: {hover_bg};
}}
#dock-stack-card row:selected {{
    background: {sel_bg};
    box-shadow: inset 2px 0 0 {accent};
}}
#dock-stack-card row:selected label {{
    color: {fg};
}}
#dock-stack-card .stack-open-btn, #dock-stack-quicklook .stack-open-btn {{
    background: {card_bg};
    border: 1px solid {border};
    border-radius: 8px;
    min-height: 30px;
    padding: 0 12px;
    color: {fg};
    font-size: 13px;
    font-weight: 600;
    box-shadow: none;
}}
#dock-stack-card .stack-open-btn:hover, #dock-stack-quicklook .stack-open-btn:hover {{
    border-color: {accent};
    background: {sel_bg};
}}
#dock-stack-quicklook .stack-ql-body {{
    background: {card_bg};
    border: 1px solid {border};
    border-radius: 8px;
    padding: 8px;
}}
#dock-stack-quicklook .stack-ql-text {{
    font-family: "DejaVu Sans Mono", monospace;
    font-size: 11px;
    color: {fg};
}}
#dock-stack-quicklook .stack-primary-btn {{
    background: {accent};
    color: {accent_fg};
    border: none;
    border-radius: 8px;
    min-height: 30px;
    padding: 0 12px;
    font-size: 13px;
    font-weight: 600;
    box-shadow: none;
}}
""".encode()


def stack_css_for_palette(palette: dict) -> bytes:
    return _stack_css_for_palette(palette)


class DockStackPopover:
    """GTK Temporary-plane popover for a pinned Dock folder stack."""

    def __init__(self, launcher, view, folder_path: str):
        import gi
        gi.require_version('Gtk', '3.0')
        gi.require_version('Gdk', '3.0')
        gi.require_version('GtkLayerShell', '0.1')
        from gi.repository import Gtk, Gdk, GtkLayerShell as Layer, Pango
        from notification_ui import SPATIAL_DEFAULT, Spring, reduced_motion

        self._Gtk = Gtk
        self._Gdk = Gdk
        self._Layer = Layer
        self._Pango = Pango
        self._reduced_motion = reduced_motion
        self.launcher = launcher
        self.desktop = launcher.desktop
        self.view = view
        self.folder_path = normalize_folder_path(folder_path) or folder_path
        self.quick_look_open = False
        self.quick_look_payload: dict | None = None
        self.entries: list[StackEntry] = []
        self._anim_timer = 0
        self._closed = False
        self._spring = Spring(0.0, SPATIAL_DEFAULT, quantum=0.01)
        self._css_provider = Gtk.CssProvider()
        screen = Gdk.Screen.get_default()
        if screen is not None:
            Gtk.StyleContext.add_provider_for_screen(screen, self._css_provider, 825)
        self.sync_appearance()

        self.window = launcher.surface('dock-menu', Layer.Layer.OVERLAY, [
            Layer.Edge.TOP, Layer.Edge.BOTTOM, Layer.Edge.LEFT, Layer.Edge.RIGHT,
        ])
        Layer.set_monitor(self.window, view.monitor)
        Layer.set_exclusive_zone(self.window, -1)
        Layer.set_keyboard_mode(self.window, Layer.KeyboardMode.EXCLUSIVE)

        bounds = view.monitor.get_geometry()
        self.card_width = min(POPOVER_WIDTH, max(200, bounds.width - 24))
        self.bottom = max(56, view.dock.get_allocated_height() + 16)
        anchor = view.buttons.get(folder_key(self.folder_path)) or view.buttons.get(':apps')
        dock_w = view.dock.get_allocated_width()
        anchor_cx = bounds.width // 2
        if anchor is not None:
            coords = anchor.translate_coordinates(view.dock, anchor.get_allocated_width() // 2, 0)
            if coords is not None:
                anchor_cx = (bounds.width - dock_w) // 2 + coords[0]
        self.left_margin = max(12, min(anchor_cx - self.card_width // 2, bounds.width - self.card_width - 12))

        bg = Gtk.EventBox()
        bg.connect('button-press-event', self._on_outside)
        self.window.add(bg)

        self.overlay_fixed = Gtk.Fixed()
        bg.add(self.overlay_fixed)

        # Primary 320-unit stack card.
        self.card = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=8)
        self.card.set_name('dock-stack-card')
        self.card.set_size_request(self.card_width, -1)
        self.card.get_accessible().set_name('Folder stack popover')

        header = Gtk.Box(spacing=8)
        title_box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=1)
        self.title_label = Gtk.Label(xalign=0, ellipsize=Pango.EllipsizeMode.END)
        self.title_label.get_style_context().add_class('stack-title')
        self.count_label = Gtk.Label(xalign=0)
        self.count_label.get_style_context().add_class('stack-muted')
        title_box.add(self.title_label)
        title_box.add(self.count_label)
        header.pack_start(title_box, True, True, 0)

        seg = Gtk.Box(spacing=2)
        seg.get_style_context().add_class('stack-seg')
        self.sort_recent_btn = Gtk.Button(label='Recent')
        self.sort_recent_btn.get_accessible().set_name('Sort by recent')
        self.sort_recent_btn.connect('clicked', lambda *_: self._set_sort('recent'))
        self.sort_name_btn = Gtk.Button(label='Name')
        self.sort_name_btn.get_accessible().set_name('Sort by name')
        self.sort_name_btn.connect('clicked', lambda *_: self._set_sort('name'))
        seg.add(self.sort_recent_btn)
        seg.add(self.sort_name_btn)
        header.pack_end(seg, False, False, 0)
        self.card.add(header)

        sep1 = Gtk.Box()
        sep1.get_style_context().add_class('stack-sep')
        self.card.add(sep1)

        self.scroll = Gtk.ScrolledWindow()
        self.scroll.set_policy(Gtk.PolicyType.NEVER, Gtk.PolicyType.AUTOMATIC)
        self.scroll.set_no_show_all(True)
        self.rows = Gtk.ListBox()
        self.rows.set_selection_mode(Gtk.SelectionMode.SINGLE)
        self.rows.set_activate_on_single_click(True)
        self.rows.connect('row-activated', self._on_row_activated)
        self.rows.connect('row-selected', self._on_row_selected)
        self.scroll.add(self.rows)
        self.card.add(self.scroll)

        self.empty_label = Gtk.Label(label='This folder is empty')
        self.empty_label.get_style_context().add_class('stack-muted')
        self.empty_label.set_margin_top(18)
        self.empty_label.set_margin_bottom(18)
        self.empty_label.set_no_show_all(True)
        self.card.add(self.empty_label)

        sep2 = Gtk.Box()
        sep2.get_style_context().add_class('stack-sep')
        self.card.add(sep2)

        footer = Gtk.Box(spacing=8)
        hint = Gtk.Label(label='Space · Quick Look', xalign=0)
        hint.get_style_context().add_class('stack-muted')
        footer.pack_start(hint, True, True, 0)
        self.open_files_btn = Gtk.Button(label='Open in Files')
        self.open_files_btn.get_style_context().add_class('stack-open-btn')
        self.open_files_btn.get_accessible().set_name('Open in Files')
        self.open_files_btn.connect('clicked', lambda *_: self.open_in_files())
        footer.pack_end(self.open_files_btn, False, False, 0)
        self.card.add(footer)

        # Sibling Quick Look card toggled with Space.
        self.ql_card = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=8)
        self.ql_card.set_name('dock-stack-quicklook')
        self.ql_card.set_size_request(self.card_width, -1)
        self.ql_card.set_no_show_all(True)
        self.ql_card.get_accessible().set_name('Quick Look preview')

        ql_header = Gtk.Box(spacing=8)
        ql_titles = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=1)
        self.ql_title = Gtk.Label(xalign=0, ellipsize=Pango.EllipsizeMode.MIDDLE)
        self.ql_title.get_style_context().add_class('stack-title')
        self.ql_subtitle = Gtk.Label(xalign=0, ellipsize=Pango.EllipsizeMode.END)
        self.ql_subtitle.get_style_context().add_class('stack-muted')
        ql_titles.add(self.ql_title)
        ql_titles.add(self.ql_subtitle)
        ql_header.pack_start(ql_titles, True, True, 0)
        self.ql_card.add(ql_header)

        ql_body = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=4)
        ql_body.get_style_context().add_class('stack-ql-body')
        self.ql_body = ql_body
        self.ql_header = ql_header
        self.ql_image = Gtk.Image()
        self.ql_image.set_no_show_all(True)
        ql_body.add(self.ql_image)
        self.ql_text = Gtk.Label(xalign=0, yalign=0)
        self.ql_text.set_line_wrap(True)
        self.ql_text.set_max_width_chars(38)
        self.ql_text.get_style_context().add_class('stack-ql-text')
        self.ql_text.set_no_show_all(True)
        ql_body.add(self.ql_text)
        self.ql_card.add(ql_body)

        ql_footer = Gtk.Box(spacing=8)
        self.ql_footer = ql_footer
        self.ql_close_btn = Gtk.Button(label='Close')
        self.ql_close_btn.get_style_context().add_class('stack-open-btn')
        self.ql_close_btn.connect('clicked', lambda *_: self.toggle_quick_look(False))
        self.ql_open_btn = Gtk.Button(label='Open')
        self.ql_open_btn.get_style_context().add_class('stack-primary-btn')
        self.ql_open_btn.connect('clicked', lambda *_: self.open_selected())
        ql_footer.pack_start(self.ql_close_btn, False, False, 0)
        ql_footer.pack_end(self.ql_open_btn, False, False, 0)
        self.ql_card.add(ql_footer)

        self.overlay_fixed.put(self.card, self.left_margin, 0)
        self.overlay_fixed.put(self.ql_card, self.left_margin, 0)

        self.window.connect('key-press-event', self._on_key)
        self.window.connect('delete-event', lambda *_: self.close())
        self.refresh()
        self.window.show_all()
        self._place_cards()
        if reduced_motion():
            self._spring.target(1.0, spec=SPATIAL_DEFAULT, reduced=True)
            self._place_cards()
        else:
            self._spring.value = 0.0
            self._spring.velocity = 0.0
            self._spring.target(1.0, spec=SPATIAL_DEFAULT, reduced=False)
            self._anim_timer = GLib.timeout_add(16, self._tick_anim)

    @property
    def entrance_active(self) -> bool:
        return self._spring.active

    def sync_appearance(self):
        palette = self.desktop.settings.appearance.effective_palette()
        self._css_provider.load_from_data(_stack_css_for_palette(palette))

    def _tick_anim(self):
        if self._closed:
            self._anim_timer = 0
            return False
        moving = self._spring.advance()
        self._place_cards()
        if not moving:
            self._anim_timer = 0
            return False
        return True

    def _place_cards(self):
        bounds = self.view.monitor.get_geometry()
        _, card_nat = self.card.get_preferred_height()
        card_h = max(140, min(card_nat, bounds.height - self.bottom - 32))
        slide = (1.0 - self._spring.value) * 14.0 if not self._reduced_motion() else 0.0
        card_y = max(16, int(round(bounds.height - self.bottom - card_h + slide)))
        self.overlay_fixed.move(self.card, self.left_margin, card_y)
        self.card.set_opacity(max(0.0, min(1.0, self._spring.value)))
        if self.quick_look_open:
            self.ql_card.show()
            _, ql_nat = self.ql_card.get_preferred_height()
            ql_h = max(180, min(ql_nat, bounds.height - self.bottom - 32))
            ql_y = max(16, int(round(bounds.height - self.bottom - ql_h + slide)))
            right_x = self.left_margin + self.card_width + 10
            left_x = self.left_margin - self.card_width - 10
            if right_x + self.card_width <= bounds.width - 12:
                ql_x = right_x
            elif left_x >= 12:
                ql_x = left_x
            else:
                ql_x = max(12, bounds.width - self.card_width - 12)
            self.overlay_fixed.move(self.ql_card, ql_x, ql_y)
            self.ql_card.set_opacity(max(0.0, min(1.0, self._spring.value)))

    def refresh(self):
        if self._closed:
            return
        Gtk = self._Gtk
        Gdk = self._Gdk
        Pango = self._Pango
        sort_mode = self.launcher.pins.folder_sort(self.folder_path)
        snap = scan_folder_stack(self.folder_path, sort_mode=sort_mode, limit=MAX_STACK_ITEMS)
        prev_selected = self.selected_path()
        self.entries = list(snap.entries)

        self.title_label.set_text(snap.title)
        if not snap.exists:
            self.count_label.set_text('Unavailable')
        elif snap.total_count == 0:
            self.count_label.set_text('Empty')
        else:
            word = 'item' if snap.total_count == 1 else 'items'
            suffix = f' (showing {len(snap.entries)})' if snap.total_count > len(snap.entries) else ''
            self.count_label.set_text(f'{snap.total_count} {word}{suffix}')
        self.card.get_accessible().set_name(folder_accessible_label(snap))

        for btn, active in ((self.sort_recent_btn, sort_mode == 'recent'), (self.sort_name_btn, sort_mode == 'name')):
            ctx = btn.get_style_context()
            if active:
                ctx.add_class('active')
            else:
                ctx.remove_class('active')

        for child in self.rows.get_children():
            child.destroy()

        palette = self.desktop.settings.appearance.effective_palette()
        ink = tuple(c / 255.0 for c in palette.get('fg_primary', (25, 34, 55)))
        for entry in self.entries:
            row = Gtk.ListBoxRow()
            row.entry_path = entry.path
            row.get_accessible().set_name(entry.accessible)
            hbox = Gtk.Box(spacing=10)
            glyph = Gtk.DrawingArea()
            glyph.set_size_request(20, 20)
            tint = tuple(c / 255.0 for c in _KIND_TINTS.get(entry.kind, palette.get('fg_primary', (25, 34, 55))))
            glyph.connect('draw', lambda _w, ctx, k=entry.kind, col=tint: (draw_kind_glyph(ctx, k, 0, 0, 20, col), False)[1])
            hbox.pack_start(glyph, False, False, 0)

            labels = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=0)
            name_lbl = Gtk.Label(label=entry.name, xalign=0, ellipsize=Pango.EllipsizeMode.MIDDLE)
            meta_lbl = Gtk.Label(label=entry.meta, xalign=0, ellipsize=Pango.EllipsizeMode.END)
            meta_lbl.get_style_context().add_class('stack-muted')
            labels.add(name_lbl)
            labels.add(meta_lbl)
            hbox.pack_start(labels, True, True, 0)

            row.add(hbox)
            # Support drag-out to open applications via text/uri-list.
            targets = [Gtk.TargetEntry.new('text/uri-list', Gtk.TargetFlags(0), 0)]
            row.drag_source_set(Gdk.ModifierType.BUTTON1_MASK, targets, Gdk.DragAction.COPY)
            row.connect('drag-data-get', lambda _w, _c, data, _i, _t, p=entry.path: data.set_uris([GLib.filename_to_uri(p, None)]))
            self.rows.add(row)
        _ = ink

        has_entries = bool(self.entries)
        self.rows.show_all()
        self.scroll.set_visible(has_entries)
        self.empty_label.set_visible(not has_entries)
        if not snap.exists:
            self.empty_label.set_text('Folder is unavailable')
        else:
            self.empty_label.set_text('This folder is empty')
        row_h = 44
        max_h = max(48, min(len(self.entries) * row_h, 420))
        self.scroll.set_size_request(self.card_width - 22, max_h if has_entries else 0)

        if has_entries:
            target_idx = 0
            if prev_selected:
                for i, e in enumerate(self.entries):
                    if e.path == prev_selected:
                        target_idx = i
                        break
            target_row = self.rows.get_row_at_index(target_idx)
            if target_row is not None:
                self.rows.select_row(target_row)
                target_row.grab_focus()
        if self.quick_look_open:
            self._update_quick_look()
        self._place_cards()

    def selected_path(self) -> str | None:
        row = self.rows.get_selected_row()
        return getattr(row, 'entry_path', None) if row is not None else None

    def _set_sort(self, mode: str):
        self.launcher.set_folder_sort(self.folder_path, mode)
        self.refresh()

    def _on_row_selected(self, _listbox, _row):
        if self.quick_look_open:
            self._update_quick_look()

    def _on_row_activated(self, _listbox, row):
        path = getattr(row, 'entry_path', None)
        if path:
            self.close()
            open_item_default(self.desktop, path)

    def open_selected(self):
        path = self.selected_path()
        if path:
            self.close()
            open_item_default(self.desktop, path)

    def open_in_files(self):
        self.close()
        open_folder_in_files(self.desktop, self.folder_path)

    def toggle_quick_look(self, open_state: bool | None = None):
        target = (not self.quick_look_open) if open_state is None else bool(open_state)
        if target and not self.selected_path():
            target = False
        self.quick_look_open = target
        if target:
            self._update_quick_look()
            self.ql_header.show_all()
            self.ql_body.show()
            self.ql_footer.show_all()
            if self.quick_look_payload and self.quick_look_payload.get('image_png_b64'):
                self.ql_image.show()
                self.ql_text.hide()
            else:
                self.ql_image.hide()
                self.ql_text.show()
            self.ql_card.show()
        else:
            self.quick_look_payload = None
            self.ql_card.hide()
        self._place_cards()

    def _update_quick_look(self):
        path = self.selected_path()
        if not path:
            self.toggle_quick_look(False)
            return
        payload = build_quick_look_payload(path)
        self.quick_look_payload = payload
        self.ql_title.set_text(payload['name'])
        self.ql_subtitle.set_text(payload['subtitle'])
        self.ql_card.get_accessible().set_name(f"Quick Look preview: {payload['name']}")
        b64 = payload.get('image_png_b64') or ''
        if b64:
            try:
                import gi
                gi.require_version('GdkPixbuf', '2.0')
                from gi.repository import GdkPixbuf
                loader = GdkPixbuf.PixbufLoader.new_with_type('png')
                loader.write(base64.b64decode(b64))
                loader.close()
                self.ql_image.set_from_pixbuf(loader.get_pixbuf())
                self.ql_image.show()
                self.ql_text.hide()
                return
            except Exception:
                pass
        self.ql_image.hide()
        self.ql_text.set_text('\n'.join(payload.get('lines') or ()))
        self.ql_text.show()

    def _move_selection(self, delta: int, absolute: int | None = None):
        if not self.entries:
            return
        cur = self.rows.get_selected_row()
        idx = cur.get_index() if cur is not None else 0
        if absolute is not None:
            nxt = max(0, min(len(self.entries) - 1, absolute))
        else:
            nxt = max(0, min(len(self.entries) - 1, idx + delta))
        row = self.rows.get_row_at_index(nxt)
        if row is not None:
            self.rows.select_row(row)
            row.grab_focus()
            adj = self.scroll.get_vadjustment()
            rect = row.get_allocation()
            if rect.height > 0:
                adj.clamp_page(rect.y, rect.y + rect.height)

    def _on_outside(self, background, event):
        for widget in (self.card, self.ql_card):
            if not widget.get_visible():
                continue
            if popup_contains_press(background, widget, event):
                return False
        self.close()
        return True

    def _on_key(self, _win, event):
        Gdk = self._Gdk
        key = event.keyval
        if key == Gdk.KEY_Escape:
            if self.quick_look_open:
                self.toggle_quick_look(False)
            else:
                self.close()
            return True
        if key == Gdk.KEY_space:
            self.toggle_quick_look()
            return True
        if key in (Gdk.KEY_Return, Gdk.KEY_KP_Enter):
            focus = self.window.get_focus()
            if focus in (self.sort_recent_btn, self.sort_name_btn, self.open_files_btn, self.ql_close_btn):
                return False
            self.open_selected()
            return True
        if key == Gdk.KEY_Down:
            self._move_selection(1)
            return True
        if key == Gdk.KEY_Up:
            self._move_selection(-1)
            return True
        if key == Gdk.KEY_Home:
            self._move_selection(0, absolute=0)
            return True
        if key == Gdk.KEY_End:
            self._move_selection(0, absolute=len(self.entries) - 1)
            return True
        return False

    def close(self):
        if self._closed:
            return True
        self._closed = True
        if self._anim_timer:
            GLib.source_remove(self._anim_timer)
            self._anim_timer = 0
        if self.launcher.stack_popover is self:
            self.launcher.stack_popover = None
        if self._css_provider is not None:
            screen = self._Gdk.Screen.get_default()
            if screen is not None:
                self._Gtk.StyleContext.remove_provider_for_screen(screen, self._css_provider)
            self._css_provider = None
        self.window.destroy()
        return True
