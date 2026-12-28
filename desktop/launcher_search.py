# SPDX-License-Identifier: GPL-2.0-or-later
"""Universal Super Launcher search providers: Settings, local filenames, live web suggestions & Search in Apps."""
from __future__ import annotations

import json
import os
from pathlib import Path
import re
import threading
import time
from urllib.error import URLError
from urllib.parse import quote
from urllib.request import Request, urlopen

try:
    from gi.repository import GLib
except ImportError:  # pragma: no cover
    GLib = None

try:
    from lumen_mcp import is_protected_credential_path
except ImportError:  # pragma: no cover
    def is_protected_credential_path(_path: Path) -> bool:
        return False

try:
    import recent_history
except ImportError:  # pragma: no cover
    recent_history = None

WEB_SUGGEST_URL = 'https://ac.duckduckgo.com/ac/?q={query}&type=list'
WEB_SUGGEST_DEBOUNCE_S = 0.12
WEB_SUGGEST_TIMEOUT_S = 1.5
FILE_SEARCH_ROOTS = ('Documents', 'Downloads', 'Desktop', 'Pictures', 'LumenStep')
FILE_WAIT_S = 0.008
MAX_WALK_DEPTH = 4
MAX_WALK_ENTRIES = 2000

# Mirrors every page and key control in desktop/LumenSettings.m.
SETTINGS_DESTINATIONS: tuple[dict[str, str], ...] = (
    {'page': 'network', 'key': 'wireless', 'title': 'Wi-Fi & Network', 'keywords': 'wifi wireless ethernet vpn scan saved networks'},
    {'page': 'bluetooth', 'key': 'bluetooth.power', 'title': 'Bluetooth', 'keywords': 'bluetooth pair headphones earbuds mouse keyboard'},
    {'page': 'sound', 'key': 'sink', 'title': 'Sound & Audio', 'keywords': 'volume speaker microphone input output webcam'},
    {'page': 'displays', 'key': 'display', 'title': 'Displays', 'keywords': 'monitor resolution scale refresh rate night light'},
    {'page': 'appearance', 'key': 'mode', 'title': 'Appearance & Theme', 'keywords': 'dark light theme accent color reduced motion tint'},
    {'page': 'typography', 'key': 'family', 'title': 'Typography & Fonts', 'keywords': 'font text size monospace terminal font'},
    {'page': 'power', 'key': 'batterySaver', 'title': 'Power & Battery', 'keywords': 'battery saver charge limit suspend sleep brightness lid'},
    {'page': 'lock', 'key': 'idle', 'title': 'Lock Screen', 'keywords': 'lock idle timeout automatic security password'},
    {'page': 'desktop', 'key': 'wallpaper', 'title': 'Desktop & Dock', 'keywords': 'wallpaper background dock size dodge icons widgets clock 12h 24h time zone'},
    {'page': 'defaults', 'key': 'defaults', 'title': 'Default Apps', 'keywords': 'browser mail terminal pdf open with associations'},
    {'page': 'accounts', 'key': 'accounts', 'title': 'Online Accounts', 'keywords': 'google calendar mail contacts oauth sync'},
    {'page': 'input', 'key': 'input.layout', 'title': 'Keyboard, Mouse & Touchpad', 'keywords': 'keyboard mouse touchpad trackpoint dictation shortcuts'},
    {'page': 'users', 'key': 'users', 'title': 'Users & Profile', 'keywords': 'account avatar photo password user name'},
    {'page': 'notifications', 'key': 'notifications', 'title': 'Notifications', 'keywords': 'alerts do not disturb silent bell history'},
    {'page': 'clipboard', 'key': 'clipboard', 'title': 'Clipboard History', 'keywords': 'copy paste history images super v'},
    {'page': 'privacy', 'key': 'recent.enabled', 'title': 'Privacy', 'keywords': 'recent files excluded folders demo recording'},
    {'page': 'continuity', 'key': 'continuity', 'title': 'Continuity', 'keywords': 'phone tablet pair android kde connect send files battery'},
    {'page': 'printers', 'key': 'printers', 'title': 'Printers', 'keywords': 'print queue cups ipp scanner'},
    {'page': 'casting', 'key': 'casting', 'title': 'Wireless Casting', 'keywords': 'cast screen mirror tv miracast chromecast'},
    {'page': 'actions', 'key': 'ambient.enabled', 'title': 'Actions & AI', 'keywords': 'assistant ai recall mcp local models on-device'},
    {'page': 'actions', 'key': 'launcher.webSuggestions', 'title': 'Web search suggestions in All Apps', 'keywords': 'web search suggestions autocomplete launcher super online duckduckgo'},
    {'page': 'about', 'key': 'about', 'title': 'About This Computer', 'keywords': 'version system info hardware specs updates'},
)


def search_settings(query: str, *, limit: int = 4) -> list[dict[str, str]]:
    tokens = [t for t in query.casefold().split() if t]
    if not tokens or limit < 1:
        return []
    scored: list[tuple[int, dict[str, str]]] = []
    for entry in SETTINGS_DESTINATIONS:
        title_l = entry['title'].casefold()
        hay = f"{title_l} {entry['page']} {entry['keywords']}"
        # A name is typed from the start of a word: “cal” is not in the middle of “scale”.
        words = hay.split() + re.findall(r'[^\W_]+', hay)
        if not all(any(word.startswith(t) for word in words) for t in tokens):
            continue
        score = 0
        if title_l.startswith(tokens[0]):
            score += 4
        for t in tokens:
            if t in title_l:
                score += 2
            elif t == entry['page']:
                score += 2
            else:
                score += 1
        scored.append((-score, entry))
    scored.sort(key=lambda pair: (pair[0], pair[1]['title']))
    return [dict(item) for _, item in scored[:limit]]


def _excluded_dirs() -> list[Path]:
    if recent_history is None:
        return []
    try:
        st = recent_history.recent_state()
        raw = st.get('excluded') or ()
        return [Path(os.path.expanduser(str(p))).resolve(strict=False) for p in raw if p]
    except Exception:
        return []


def _is_under(path: Path, roots: list[Path]) -> bool:
    for root in roots:
        if path == root or root in path.parents:
            return True
    return False


def scan_filenames(query: str, *, home_dir: Path | None = None, limit: int = 4,
                   excluded: list[Path] | None = None) -> list[dict]:
    tokens = [t for t in query.casefold().split() if t]
    if not tokens or len(''.join(tokens)) < 2 or limit < 1:
        return []
    home = (home_dir or Path.home()).expanduser().resolve(strict=False)
    blocked = excluded if excluded is not None else _excluded_dirs()
    matches: list[tuple[int, float, dict]] = []
    visited = 0

    for rel in FILE_SEARCH_ROOTS:
        root = home / rel
        if not root.is_dir():
            continue
        if _is_under(root.resolve(strict=False), blocked):
            continue
        stack: list[tuple[Path, int]] = [(root, 0)]
        while stack and visited < MAX_WALK_ENTRIES:
            cur, depth = stack.pop()
            try:
                with os.scandir(cur) as it:
                    for entry in it:
                        visited += 1
                        if visited > MAX_WALK_ENTRIES:
                            break
                        name = entry.name
                        if name.startswith('.'):
                            continue
                        p = Path(entry.path)
                        resolved = p.resolve(strict=False)
                        if _is_under(resolved, blocked) or is_protected_credential_path(resolved):
                            continue
                        is_dir = False
                        try:
                            is_dir = entry.is_dir(follow_symlinks=False)
                        except OSError:
                            continue
                        name_l = name.casefold()
                        if all(t in name_l for t in tokens):
                            try:
                                mtime = entry.stat(follow_symlinks=False).st_mtime
                            except OSError:
                                mtime = 0.0
                            prefix_bonus = 0 if name_l.startswith(tokens[0]) else 1
                            matches.append((
                                prefix_bonus,
                                -mtime,
                                {
                                    'path': str(p),
                                    'name': name,
                                    'parent': str(cur).replace(str(home), '~', 1),
                                    'is_dir': is_dir,
                                },
                            ))
                        if is_dir and depth + 1 < MAX_WALK_DEPTH:
                            stack.append((p, depth + 1))
            except OSError:
                continue

    matches.sort(key=lambda row: (row[0], row[1], row[2]['name'].casefold()))
    return [row[2] for row in matches[:limit]]


class FileNameSearch:
    """Async local filename search kept off the shell main loop."""

    def __init__(self, deliver, *, home_dir: Path | None = None):
        self.deliver = deliver
        self.home_dir = home_dir
        self._lock = threading.Condition()
        self._epoch = 0
        self._wanted: str | None = None
        self._answer: str | None = None
        self._late: str | None = None
        self._hits: list[dict] = []
        self._running = False

    def forget(self) -> None:
        with self._lock:
            self._epoch += 1
            self._wanted = self._answer = self._late = None
            self._hits = []

    def find(self, query: str) -> list[dict]:
        with self._lock:
            if self._answer != query:
                self._wanted, self._late = query, None
                if not self._running:
                    self._running = True
                    threading.Thread(target=self._worker, name='lumen-launcher-files', daemon=True).start()
                if not self._lock.wait_for(lambda: self._answer == query, FILE_WAIT_S):
                    self._late = query
                    return []
            return list(self._hits)

    def _worker(self) -> None:
        while True:
            with self._lock:
                q, self._wanted, epoch = self._wanted, None, self._epoch
                if q is None:
                    self._running = False
                    return
            hits = scan_filenames(q, home_dir=self.home_dir)
            with self._lock:
                if self._wanted is not None or epoch != self._epoch:
                    continue
                late = self._late == q and hits != (self._hits if self._answer == q else [])
                self._answer, self._hits = q, hits
                self._lock.notify_all()
            if late and GLib is not None:
                GLib.idle_add(self.deliver, q)


def parse_web_suggest_payload(raw_bytes: bytes, *, limit: int = 4) -> list[str]:
    try:
        data = json.loads(raw_bytes.decode('utf-8', errors='replace'))
    except (ValueError, UnicodeDecodeError):
        return []
    candidates = []
    if isinstance(data, list):
        if len(data) >= 2 and isinstance(data[1], list):
            candidates = data[1]
        else:
            candidates = data
    out: list[str] = []
    for item in candidates:
        text = item if isinstance(item, str) else (item.get('phrase') if isinstance(item, dict) else '')
        clean = ' '.join(str(text or '').split())
        if clean and clean not in out:
            out.append(clean)
        if len(out) >= limit:
            break
    return out


def fetch_web_suggestions(query: str, *, limit: int = 4, timeout_s: float = WEB_SUGGEST_TIMEOUT_S) -> list[str]:
    q = ' '.join((query or '').split())
    if len(q) < 2:
        return []
    fixture = os.getenv('LUMEN_WEB_SUGGEST_FIXTURE')
    if fixture:
        p = Path(fixture)
        try:
            raw = p.read_bytes() if p.is_file() else fixture.encode('utf-8')
        except OSError:
            return []
        return parse_web_suggest_payload(raw, limit=limit)

    url = WEB_SUGGEST_URL.format(query=quote(q, safe=''))
    req = Request(url, headers={'User-Agent': 'LumenStep-Launcher/1.0', 'Accept': 'application/json'})
    try:
        with urlopen(req, timeout=timeout_s) as resp:
            raw = resp.read(65536)
        return parse_web_suggest_payload(raw, limit=limit)
    except (URLError, OSError, ValueError):
        return []


class WebSuggestSearch:
    """Debounced async HTTPS search-suggestion client with instant cancellation."""

    def __init__(self, deliver, *, debounce_s: float = WEB_SUGGEST_DEBOUNCE_S):
        self.deliver = deliver
        self.debounce_s = debounce_s
        self._lock = threading.Lock()
        self._epoch = 0
        self._timer: threading.Timer | None = None
        self._answer: str | None = None
        self._hits: list[str] = []

    def forget(self) -> None:
        with self._lock:
            self._epoch += 1
            if self._timer is not None:
                self._timer.cancel()
                self._timer = None
            self._answer = None
            self._hits = []

    def find(self, query: str) -> list[str]:
        q = ' '.join((query or '').split())
        if len(q) < 2:
            self.forget()
            return []
        # Synchronous shortcut when fixture is set so hermetic tests don't flake on timing.
        if os.getenv('LUMEN_WEB_SUGGEST_FIXTURE'):
            hits = fetch_web_suggestions(q)
            with self._lock:
                self._answer, self._hits = q, hits
            return list(hits)
        with self._lock:
            if self._answer == q:
                return list(self._hits)
            self._epoch += 1
            epoch = self._epoch
            if self._timer is not None:
                self._timer.cancel()
            t = threading.Timer(self.debounce_s, self._run_fetch, args=(q, epoch))
            t.daemon = True
            self._timer = t
            t.start()
            return []

    def _run_fetch(self, query: str, epoch: int) -> None:
        hits = fetch_web_suggestions(query)
        with self._lock:
            if epoch != self._epoch:
                return
            self._timer = None
            self._answer, self._hits = query, hits
        if GLib is not None and hits:
            GLib.idle_add(self.deliver, query)


def search_in_apps_rows(query: str, apps: dict | None = None) -> list[dict[str, str]]:
    """Return targeted 'Search in…' deep-link rows for the current launcher query."""
    q = (query or '').strip()
    if not q:
        return []
    shown = q if len(q) <= 44 else q[:43].rstrip() + '…'
    known = set(apps or ())
    rows = [
        {'id': 'web', 'title': f'Search “{shown}” on the Web', 'detail': 'Opens your browser', 'icon': 'globe'},
        {'id': 'settings', 'title': f'Search “{shown}” in Settings', 'detail': '', 'icon': 'sliders'},
    ]
    optional = [
        ('files', 'org.lumenstep.files.desktop', f'Search “{shown}” in Files', 'folder'),
        ('contacts', 'org.lumenstep.contacts.desktop', f'Search “{shown}” in Contacts', 'person'),
        ('mail', 'org.lumenstep.mail.desktop', f'Search “{shown}” in Mail', 'document'),
        ('store', 'org.lumenstep.store.desktop', f'Search “{shown}” in Store', 'list'),
        ('dictionary', 'org.lumenstep.dictionary.desktop', f'Look up “{shown}” in Dictionary', 'document'),
    ]
    for rid, did, title, icon in optional:
        if not known or did in known:
            rows.append({'id': rid, 'title': title, 'detail': '', 'icon': icon})
    return rows
