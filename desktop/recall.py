# SPDX-License-Identifier: GPL-2.0-or-later
"""On-device cross-app recall: a private SQLite FTS5 index of first-party content.

Security & privacy invariants:
- Personal sessions keep one owner-only cache (`$XDG_STATE_HOME/lumenstep/recall.sqlite3`,
  directory `0700`, files `0600`). Preview sessions stay in `:memory:`.
- `search` and `refresh` raise `PermissionError` while `$LUMEN_RUN/locked` exists.
- Credential paths, hidden files, binary files and encrypted PDFs never enter the index.
- App records drop URL query strings and userinfo, so feed and meeting tokens are not stored.
- No network, no background daemon and no model. Queries are never stored or logged.
- Only Actions asks Notes directly for explicitly shared canvases. Never index them.

Refresh on search or in explicitly enabled background passes. Each pass resumes
where the previous one ran out of its time budget.
"""
from __future__ import annotations

from contextlib import ExitStack, closing
import heapq
import json
import os
from pathlib import Path
import plistlib
import re
import sqlite3
import stat
import threading
import time
import unicodedata

import ambient
import lumen_mcp
import notes_mcp
import recall_concepts

KINDS = ('note', 'pdf', 'recording', 'article', 'event', 'contact', 'mail')
FILE_KINDS = frozenset({'note', 'pdf'})
APPS = {
    'note': 'Editor', 'pdf': 'Preview', 'recording': 'Recorder', 'article': 'Reader',
    'event': 'Calendar', 'contact': 'Contacts', 'mail': 'Mail',
}

REFRESH_INTERVAL = 10.0
SAVER_REFRESH_INTERVAL = 60.0
MAX_QUERY_TOKENS = 16
MAX_NOTES = 5000
MAX_WALK_DIRS = 5000
MAX_PDFS = 25
MAX_PDF_BYTES = 16 * 1024 * 1024
MAX_PDF_PAGES = 200
MAX_PDF_TEXT_BYTES = 512 * 1024
MAX_STORE_BYTES = 16 * 1024 * 1024
MAX_STORE_RECORDS = 1000
MAX_ARTICLES = 300
MAX_MAILBOX_TAIL = 4 * 1024 * 1024
MAX_MESSAGES = 400
MAIL_EXCERPT_CHARS = 2000
MAX_CANDIDATE_ROWS = 200

_SCHEMA_VERSION = 2
_NOTE_SUFFIXES = frozenset({'.md', '.markdown', '.txt', '.org', '.rst'})
_CREDENTIAL_PARTS = frozenset({
    '.ssh', '.gnupg', 'keyrings', 'password-store', '.password-store',
    '.aws', '.kube', '.docker', '.netrc',
})
_CREDENTIAL_STEMS = frozenset({'id_rsa', 'id_ed25519', 'id_ecdsa', 'id_dsa'})
_SECRET_NAME_RE = re.compile(r'token|secret|credential|password|oauth|cookie|\bauth\b', re.I)
_TOKEN_RE = re.compile(r'[^\W_]+')
_URL_RE = re.compile(r'https?://[^\s<>"\')\]]+', re.I)
_ENCRYPT_RE = re.compile(rb'/Encrypt\b')
# Actions and Desktop MCP hold separate connections in one process. SQLite's busy
# timeout does not cover the first switch to WAL, so opening and closing take turns.
_OPEN_LOCK = threading.Lock()


# --- Text helpers -----------------------------------------------------------

def _tokens(text: str) -> list[str]:
    clean = str(text or '').encode('utf-8', 'ignore').decode('utf-8')
    return _TOKEN_RE.findall(unicodedata.normalize('NFC', clean))


def _build_fts_query(raw_query: str) -> str:
    """Return an FTS5 expression of quoted prefix tokens, or '' when there are none.

    Only letters and digits survive, so no FTS5 operator, column filter or quote
    in the input can reach the FTS5 parser.
    """
    unique = dict.fromkeys(tok[:64] for tok in _tokens(str(raw_query or '')[:4096]))
    return ' '.join(f'"{tok}"*' for tok in list(unique)[:MAX_QUERY_TOKENS])


def _fold(text: str) -> str:
    decomposed = unicodedata.normalize('NFKD', text.casefold())
    return ''.join(ch for ch in decomposed if not unicodedata.combining(ch))


def _one_line(text: str, limit: int = 240) -> str:
    printable = ''.join(ch if ch.isprintable() else ' ' for ch in str(text or ''))
    line = ' '.join(printable.split())
    return line if len(line) <= limit else line[:limit - 1].rstrip() + '…'


def _strip_url_secrets(text: str) -> str:
    return _URL_RE.sub(
        lambda m: lumen_mcp.sanitize_public_http_url(m.group(0), strip_query=True), text)


def _doc(kind: str, title: str, body: str, *, detail: str = '', item_id: str = '',
         page: int = 0, segments: list | None = None) -> dict:
    return {'kind': kind, 'title': title, 'body': body, 'detail': detail,
            'item_id': item_id, 'page': page, 'segments': segments}


# --- Path rules -------------------------------------------------------------

def is_credential_path(path: Path, home: Path) -> bool:
    """Extend the Safe Mode shield with credential stores at any depth and `.env` files."""
    if lumen_mcp.is_protected_credential_path(path, home=home):
        return True
    parts = [part.casefold() for part in path.parts]
    if _CREDENTIAL_PARTS.intersection(parts) or any(part.startswith('.env') for part in parts):
        return True
    if any(pair == ('.config', 'gcloud') for pair in zip(parts, parts[1:])):
        return True
    return path.stem.casefold() in _CREDENTIAL_STEMS


def _is_within(path: Path, roots: list[Path]) -> bool:
    return any(path == root or root in path.parents for root in roots)


def _read_regular(path: Path, limit: int, *, tail: bool = False) -> bytes:
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC)
    with os.fdopen(fd, 'rb') as handle:
        info = os.fstat(handle.fileno())
        if not stat.S_ISREG(info.st_mode):
            raise OSError(f'Not a regular file: {path.name}')
        if tail and info.st_size > limit:
            handle.seek(info.st_size - limit)
        return handle.read(limit)


def _read_store(path: Path) -> bytes:
    raw = _read_regular(path, MAX_STORE_BYTES + 1)
    if len(raw) > MAX_STORE_BYTES:
        raise ValueError(f'{path.name} is too large to index.')
    return raw


# --- Parsers: each returns the documents held by one source file ------------

def _parse_note(path: Path, home: Path, max_bytes: int) -> list[dict]:
    raw = _read_regular(path, max_bytes)
    if b'\0' in raw:
        return []
    return [_doc('note', path.name, raw.decode('utf-8', 'replace'))]


def _parse_pdf(path: Path, home: Path, max_bytes: int) -> list[dict]:
    raw = _read_regular(path, MAX_PDF_BYTES + 1)
    # Poppler opens a PDF that has only an owner password, so check the file itself.
    if len(raw) > MAX_PDF_BYTES or _ENCRYPT_RE.search(raw):
        return []
    _count, pages = lumen_mcp.extract_pdf_pages_text(path, start_page=1, end_page=MAX_PDF_PAGES)
    docs, left = [], MAX_PDF_TEXT_BYTES
    for number, text in pages:
        if left <= 0:
            break
        body, _ = lumen_mcp._bound_utf8_text(text, left)
        left -= len(body.encode('utf-8', 'replace'))
        docs.append(_doc('pdf', path.name, body, page=number))
    return docs


def _parse_recordings(path: Path, home: Path, max_bytes: int) -> list[dict]:
    if path.stat().st_size > MAX_STORE_BYTES:
        return []
    docs = []
    for rec in lumen_mcp._load_offline_recorder_recordings(home)[:MAX_STORE_RECORDS]:
        segments, left = [], max_bytes
        for seg in rec['_segments']:
            left -= len(seg['text'].encode('utf-8', 'replace')) + 1
            if left < 0:
                break
            segments.append([seg['start_seconds'], seg['text']])
        docs.append(_doc(
            'recording', rec['title'], '\n'.join(text for _start, text in segments),
            detail=rec['created_iso'][:10], item_id=rec['recording_id'], segments=segments))
    return docs


def _parse_articles(path: Path, home: Path, max_bytes: int) -> list[dict]:
    root = plistlib.loads(_read_store(path))
    feeds = root.get('feeds') if isinstance(root, dict) else None
    entries = []
    for feed in feeds if isinstance(feeds, list) else ():
        if not isinstance(feed, dict):
            continue
        for art in feed.get('articles') or ():
            if isinstance(art, dict):
                published = lumen_mcp._format_reader_published(art.get('publishedAt') or art.get('Date'))
                entries.append((published, feed, art))
    entries.sort(key=lambda entry: entry[0][1], reverse=True)
    docs = []
    for (published, _stamp), feed, art in entries[:MAX_ARTICLES]:
        html = str(art.get('contentHTML') or art.get('Description') or art.get('summary') or '')
        feed_title = str(feed.get('title') or '')
        source = lumen_mcp.sanitize_public_http_url(str(feed.get('feedURL') or ''), strip_query=True)
        text = lumen_mcp.sanitize_reader_html_to_text(html[:max_bytes])
        docs.append(_doc(
            'article', str(art.get('title') or art.get('Headline') or 'Untitled Article'),
            '\n'.join(filter(None, (text, str(art.get('author') or ''), feed_title, source))),
            detail=feed_title or published[:10], item_id=str(art.get('articleId') or '')))
    return docs


def _components(raw: bytes, name: str) -> list[dict[str, list[str]]]:
    """Unfold iCalendar or vCard text and return the properties of each `name` component."""
    text = raw.decode('utf-8', 'replace').replace('\r\n', '\n').replace('\r', '\n')
    text = re.sub(r'\n[ \t]', '', text)
    found: list[dict[str, list[str]]] = []
    current, nested = None, 0
    for line in text.split('\n'):
        prop, sep, value = line.partition(':')
        key = prop.split(';', 1)[0].rsplit('.', 1)[-1].strip().upper()
        if not sep:
            continue
        marker = value.strip().upper()
        if current is None:
            if key == 'BEGIN' and marker == name:
                current, nested = {}, 0
        elif key == 'BEGIN':
            nested += 1
        elif key == 'END' and nested:
            nested -= 1
        elif key == 'END':
            found.append(current)
            current = None
            if len(found) >= MAX_STORE_RECORDS:
                break
        elif not nested:
            unescaped = re.sub(
                r'\\(.)', lambda m: '\n' if m.group(1) in 'nN' else m.group(1), value.strip())
            current.setdefault(key, []).append(unescaped)
    return found


def _first(props: dict[str, list[str]], key: str) -> str:
    return next((value for value in props.get(key, ()) if value), '')


def _parse_events(path: Path, home: Path, max_bytes: int) -> list[dict]:
    docs = []
    for props in _components(_read_store(path), 'VEVENT'):
        match = re.match(r'(\d{4})(\d\d)(\d\d)(?:T(\d\d)(\d\d))?', _first(props, 'DTSTART'))
        start = ''
        if match:
            start = '-'.join(match.group(1, 2, 3))
            if match.group(4):
                start += f'T{match.group(4)}:{match.group(5)}'
        body = '\n'.join(filter(None, (_first(props, 'LOCATION'), _first(props, 'DESCRIPTION'), start)))
        docs.append(_doc('event', _first(props, 'SUMMARY') or '(No title)', body,
                         detail=start.replace('T', ' '), item_id=_first(props, 'UID')))
    return docs


def _contact_doc(name: str, organization: str, role: str, emails: list[str],
                 phones: list[str], item_id: str) -> dict | None:
    title = name or organization or next(iter([*emails, *phones]), '')
    if not title:
        return None
    body = '\n'.join(filter(None, (organization, role, *emails, *phones)))
    return _doc('contact', title, body, detail=organization or role, item_id=item_id)


def _plist_values(value) -> list[str]:
    """Flatten a plist property that may hold one string or labelled `Value` entries."""
    if isinstance(value, dict):
        value = value.get('Value', value.get('value'))
    if isinstance(value, list):
        return [text for item in value for text in _plist_values(item)]
    return [value.strip()] if isinstance(value, str) and value.strip() else []


def _parse_contacts(path: Path, home: Path, max_bytes: int) -> list[dict]:
    raw, docs = _read_store(path), []
    if path.suffix.lower() == '.vcf':
        for props in _components(raw, 'VCARD'):
            docs.append(_contact_doc(
                _first(props, 'FN'), _first(props, 'ORG').replace(';', ' ').strip(),
                _first(props, 'TITLE') or _first(props, 'ROLE'),
                props.get('EMAIL', []), props.get('TEL', []), _first(props, 'UID')))
        return [doc for doc in docs if doc]
    root = plistlib.loads(raw)
    if isinstance(root, dict):
        root = next((root[key] for key in ('people', 'People', 'records')
                     if isinstance(root.get(key), list)), list(root.values()))
    for person in root[:MAX_STORE_RECORDS] if isinstance(root, list) else ():
        if not isinstance(person, dict):
            continue

        def values(*keys):
            return [text for key in keys for text in _plist_values(person.get(key))]

        name = ' '.join(values('FirstName', 'First')[:1] + values('LastName', 'Last')[:1])
        docs.append(_contact_doc(
            name or ''.join(values('Name')[:1]),
            ''.join(values('Organization', 'Company')[:1]), ''.join(values('JobTitle', 'Title')[:1]),
            values('Email'), values('Phone'), ''.join(values('UID', 'UniqueId')[:1])))
    return [doc for doc in docs if doc]


def _mail_doc(subject: str, sender: str, when: str, body: str, item_id: str) -> dict:
    return _doc('mail', subject or '(No subject)',
                '\n'.join(filter(None, (sender, when, body[:MAIL_EXCERPT_CHARS]))),
                detail=sender, item_id=item_id)


def _parse_mailbox(path: Path, home: Path, max_bytes: int) -> list[dict]:
    whole = path.stat().st_size <= MAX_MAILBOX_TAIL
    raw = _read_regular(path, MAX_MAILBOX_TAIL, tail=True)
    if not whole:
        # The tail starts inside a message.
        first = lumen_mcp._MBOX_SEPARATOR.search(raw)
        raw = raw[first.start():] if first else b''
    docs = []
    for index, start, end in lumen_mcp.split_mbox(raw)[-MAX_MESSAGES:]:
        msg = lumen_mcp.parse_mail_message(raw[start:min(end, start + max_bytes)])
        # Mail opens both forms. A partial read cannot know the index.
        docs.append(_mail_doc(msg['subject'], msg['from'], msg['date'], msg['body'],
                              f'mbox:{path.name}:{index}' if whole else msg['message_id']))
    return docs


def _parse_draft(path: Path, home: Path, max_bytes: int) -> list[dict]:
    draft = json.loads(_read_store(path))
    if not isinstance(draft, dict):
        return []
    to = str(draft.get('to') or '')
    return [_mail_doc(str(draft.get('subject') or ''), f'Draft to {to}' if to else 'Draft', '',
                      str(draft.get('body') or ''), str(draft.get('id') or ''))]


def _parse_library(path: Path, home: Path, max_bytes: int) -> list[dict]:
    """Read cached online Mail and Contacts pages. The account service keeps credentials elsewhere."""
    conn = sqlite3.connect(f'{path.as_uri()}?mode=ro', uri=True, timeout=0.25)
    try:
        pages = conn.execute('SELECT source, reply FROM pages LIMIT 80').fetchall()
    finally:
        conn.close()
    docs = []
    for source, reply in pages:
        source = str(source or '').lower()
        if 'calendar' in source or not isinstance(reply, (str, bytes)) or len(reply) > MAX_STORE_BYTES:
            continue
        try:
            data = json.loads(reply)
        except ValueError:
            continue
        rows = data.get('rows') if isinstance(data, dict) else None
        for row in rows if isinstance(rows, list) else ():
            if not isinstance(row, dict) or row.get('restricted') or len(docs) >= MAX_STORE_RECORDS:
                continue

            def text(*keys):
                return next((str(row[key]) for key in keys if row.get(key)), '')

            if 'contact' in source:
                docs.append(_contact_doc(
                    text('title'), text('company'), text('job_title'),
                    [value for value in (text('email', 'subtitle'),) if value],
                    [value for value in (text('phone'),) if value], text('id')))
            elif text('title', 'subtitle', 'address'):
                docs.append(_mail_doc(
                    text('title'), text('subtitle', 'address'), text('date'),
                    text('detail', 'preview'), f'hub:{path.parent.name}:{text("id")}'))
    return [doc for doc in docs if doc]


_PARSERS = {
    'note': _parse_note, 'pdf': _parse_pdf, 'recording': _parse_recordings,
    'article': _parse_articles, 'event': _parse_events, 'contact': _parse_contacts,
    'mailbox': _parse_mailbox, 'draft': _parse_draft, 'library': _parse_library,
}


def _signature(path: Path, reader: str) -> tuple[int, int] | None:
    """Return `(mtime_ns, size)` of a regular file, or None when it is gone."""
    try:
        info = os.lstat(path)
    except (OSError, ValueError):
        return None
    if not stat.S_ISREG(info.st_mode):
        return None
    mtime, size = info.st_mtime_ns, info.st_size
    if reader == 'library':
        # Recent pages can live only in SQLite's write-ahead log.
        try:
            wal = os.stat(f'{path}-wal')
            mtime, size = max(mtime, wal.st_mtime_ns), size + wal.st_size
        except OSError:
            pass
    return mtime, size


# --- Index ------------------------------------------------------------------

class RecallIndex:
    """Incremental FTS5 index over local notes, PDFs and first-party app stores."""

    def __init__(self, *, home_dir: Path | None = None, runtime_dir: Path | None = None,
                 state_dir: Path | None = None, personal: bool = False, private=None):
        self.private = private      # says whether the screen is shared; other programs only see the markers
        self.home_dir = Path(home_dir if home_dir is not None else Path.home()).resolve()
        self.runtime_dir = Path(runtime_dir) if runtime_dir is not None else lumen_mcp.default_runtime_dir()
        self.lock_path = self.runtime_dir / 'locked'
        self.personal = bool(personal)
        base = state_dir or os.environ.get('XDG_STATE_HOME') or self.home_dir / '.local/state'
        self.state_dir = Path(base) / 'lumenstep'
        self.db_path = self.state_dir / 'recall.sqlite3' if self.personal else None
        self.complete = False
        self._lock = threading.RLock()
        self._conn: sqlite3.Connection | None = None
        self._refreshed_at: float | None = None
        self._pending = None
        self.permitted = None
        self.excluded = ()
        self._scope = None

    def _policy(self):
        if not self.personal:
            return None, (), None
        # A clear followed by resume can restore identical grants between queries.
        # Invalidate any pending walk on each atomic preference replacement.
        revision = _signature(self.state_dir / 'ambient.json', 'policy')
        return ambient.kinds(ambient.preferences(self.state_dir)), ambient.exclusions(self.state_dir), revision

    def _prepare(self):
        self._check_unlocked()
        policy = self._policy()
        if self._scope != policy:
            self._scope = policy
            self.permitted, self.excluded = policy[:2]
            self._pending = self._refreshed_at = None
        return self.permitted is None or bool(self.permitted)

    def erase(self):
        """Empty and compact the shared database without unlinking live WAL files."""
        with self._lock:
            self.close()
            if self.db_path is None or not self.db_path.exists():
                return
            conn = self._connect()
            try:
                conn.execute('BEGIN IMMEDIATE')
                for table in ('fts', 'docs', 'sources'):
                    conn.execute(f'DELETE FROM {table}')
                conn.execute('COMMIT')
                conn.execute('VACUUM')
                if conn.execute('PRAGMA wal_checkpoint(TRUNCATE)').fetchone()[0]:
                    raise sqlite3.OperationalError('Recall cache still busy')
            finally:
                self.close()

    # Storage

    def _connect(self) -> sqlite3.Connection:
        if self._conn is not None:
            return self._conn
        if self.db_path is None:
            self._conn = self._open(':memory:')
            return self._conn
        self.state_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
        os.chmod(self.state_dir, 0o700)
        with _OPEN_LOCK:
            try:
                self._conn = self._open(self._private_file())
            except sqlite3.OperationalError:
                raise
            except sqlite3.DatabaseError:
                # The index is a cache. Rebuild a damaged one from the sources.
                for suffix in ('', '-wal', '-shm'):
                    Path(f'{self.db_path}{suffix}').unlink(missing_ok=True)
                self._conn = self._open(self._private_file())
            self._restrict_files()
        return self._conn

    def _private_file(self) -> str:
        """Create the database as `0600` before SQLite opens it. Its WAL files copy that mode."""
        fd = os.open(self.db_path, os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW | os.O_CLOEXEC, 0o600)
        try:
            os.fchmod(fd, 0o600)
        finally:
            os.close(fd)
        return str(self.db_path)

    def _restrict_files(self) -> None:
        for suffix in ('', '-wal', '-shm'):
            try:
                os.chmod(f'{self.db_path}{suffix}', 0o600)
            except FileNotFoundError:
                pass

    @staticmethod
    def _open(target: str) -> sqlite3.Connection:
        conn = sqlite3.connect(target, timeout=1.0, check_same_thread=False, isolation_level=None)
        try:
            conn.execute('PRAGMA journal_mode=WAL')
            conn.execute('PRAGMA synchronous=NORMAL')
            conn.execute('PRAGMA secure_delete=ON')
            if conn.execute('PRAGMA user_version').fetchone()[0] != _SCHEMA_VERSION:
                conn.execute('BEGIN IMMEDIATE')
                for table in ('sources', 'docs', 'fts'):
                    conn.execute(f'DROP TABLE IF EXISTS {table}')
                conn.execute('CREATE TABLE sources(source_key TEXT PRIMARY KEY, reader TEXT, path TEXT, '
                             'mtime_ns INTEGER, size INTEGER)')
                conn.execute('CREATE TABLE docs(id INTEGER PRIMARY KEY, source_key TEXT, kind TEXT, '
                             'title TEXT, detail TEXT, path TEXT, item_id TEXT, page INTEGER, segments TEXT, category TEXT)')
                conn.execute('CREATE INDEX docs_source ON docs(source_key)')
                conn.execute("CREATE VIRTUAL TABLE fts USING fts5(title, body, concepts, prefix='3', "
                             "tokenize='unicode61 remove_diacritics 2')")
                # Remove deleted text from the index pages instead of leaving tombstones.
                try:
                    conn.execute("INSERT INTO fts(fts, rank) VALUES('secure-delete', 1)")
                except sqlite3.OperationalError:  # SQLite before 3.42
                    pass
                conn.execute(f'PRAGMA user_version={_SCHEMA_VERSION}')
                conn.execute('COMMIT')
        except BaseException:
            conn.close()
            raise
        return conn

    def close(self) -> None:
        with self._lock:
            if self._conn is not None:
                with _OPEN_LOCK:
                    self._conn.close()
                self._conn = None
            self._pending = None
            self._refreshed_at = None

    def _check_unlocked(self) -> None:
        if self.lock_path.exists():
            raise PermissionError('Desktop session is locked')
        if ((self.runtime_dir / 'sharing').exists() or (self.runtime_dir / 'presenting').exists()
                or (self.private is not None and self.private())):
            raise PermissionError('Desktop content is private')

    # Sources

    def _indexable_file(self, path: Path) -> Path | None:
        """Resolve a document and reject anything hidden, credential-like or outside home."""
        try:
            resolved = path.resolve(strict=True)
            rel = resolved.relative_to(self.home_dir)
            str(resolved).encode('utf-8')
        except (OSError, ValueError, RuntimeError):
            return None
        if (resolved != path or _is_within(resolved, self.excluded)
                or any(part.startswith('.') or _SECRET_NAME_RE.search(part) for part in rel.parts)
                or is_credential_path(resolved, self.home_dir)):
            return None
        return resolved

    def _walk_documents(self):
        """Yield notes as they are found, then the most recent PDFs. None marks a safe pause."""
        pdfs: list[tuple[int, str]] = []
        notes = 0
        visited: set[Path] = set()

        def walk():
            top = self.home_dir / 'LumenStep'
            try:
                if self.permitted is None and self._indexable_file(top):
                    yield top, sorted(entry.name for entry in os.scandir(top) if entry.is_file(follow_symlinks=False))
            except OSError:
                pass
            for root in (top / 'Documents', self.home_dir / 'Documents'):
                if self._indexable_file(root) is None:
                    continue
                for folder, dirs, files in os.walk(root):
                    dirs[:] = sorted(name for name in dirs
                                     if not name.startswith('.') and name not in ('node_modules', '__pycache__')
                                     and self._indexable_file(Path(folder) / name))
                    yield Path(folder), sorted(files)

        for count, (folder, names) in enumerate(walk()):
            if count >= MAX_WALK_DIRS:
                break
            yield None
            for name in names:
                suffix = os.path.splitext(name)[1].lower()
                if name.startswith('.') or (suffix != '.pdf' and suffix not in _NOTE_SUFFIXES):
                    continue
                path = self._indexable_file(folder / name)
                if path is None or path in visited:
                    continue
                visited.add(path)
                if suffix != '.pdf':
                    if notes < MAX_NOTES:
                        notes += 1
                        yield 'note', path
                elif folder.name != 'LumenStep' or folder.parent != self.home_dir:
                    signature = _signature(path, 'pdf')
                    if signature and signature[1] <= MAX_PDF_BYTES:
                        heapq.heappush(pdfs, (signature[0], str(path)))
                        if len(pdfs) > MAX_PDFS:
                            heapq.heappop(pdfs)
        recent = [Path(path) for _mtime, path in sorted(pdfs, reverse=True)]
        yield 'retain-pdfs', recent
        for path in recent:
            yield 'pdf', path

    def _walk_stores(self):
        home, library = self.home_dir, self.home_dir / 'GNUstep/Library'

        def files(folder: Path, pattern: str) -> list[Path]:
            try:
                return sorted(folder.glob(pattern))[:MAX_STORE_RECORDS]
            except OSError:
                return []

        selected = self.permitted if self.permitted is not None else KINDS
        if 'recording' in selected:
            recorder = lumen_mcp._recorder_data_dir(home)
            index = recorder / 'index.json'
            yield 'recording', index if index.is_file() else recorder / 'Library.plist'
        if 'event' in selected:
            for folder in (library / 'LumenCalendar', home / '.local/share/evolution/calendar'):
                for path in files(folder, '**/*.ics'):
                    yield 'event', path
        if 'contact' in selected:
            yield 'contact', library / 'LumenContacts/AddressBook.plist'
            for folder in (library / 'LumenContacts', library / 'Addresses'):
                for path in files(folder, '*.vcf'):
                    yield 'contact', path
        if 'mail' in selected:
            for folder in (*lumen_mcp._local_mail_dirs(home), home / 'LumenStep/Mail'):
                for path in files(folder, '*'):
                    if path.suffix.lower() != '.json' and not path.name.startswith('.'):
                        yield 'mailbox', path
            for path in files(self.state_dir / 'mail/drafts', 'draft-*.json'):
                yield 'draft', path
        # The accounts hub uses opaque source IDs. Offline we cannot verify a
        # page's service or account access, so never use it for scoped indexing.
        if self.permitted is None:
            for path in files(home / '.local/share/lumenstep/library', '*/library.sqlite'):
                yield 'library', path
        if 'article' in selected:
            yield 'article', lumen_mcp._reader_library_plist_path(home)

    def _candidates(self):
        """Yield every source once. Small app stores come before the document walk."""
        for reader, path in self._walk_stores():
            try:
                resolved = path.resolve(strict=True)
            except (OSError, RuntimeError):
                continue
            if (resolved == path and not _is_within(path, self.excluded)
                    and _is_within(path, [self.home_dir, self.state_dir])
                    and not _SECRET_NAME_RE.search(path.name) and not is_credential_path(path, self.home_dir)):
                yield reader, path
        if self.permitted is None or self.permitted.intersection(FILE_KINDS):
            yield from self._walk_documents()

    # Refresh

    def _battery_saver(self) -> bool:
        try:
            state = json.loads((self.runtime_dir / 'power-session.json').read_text(encoding='utf-8'))
        except (OSError, ValueError):
            return False
        return isinstance(state, dict) and state.get('saver_active') is True

    def refresh_if_stale(self, **limits) -> dict | None:
        """Refresh unless a complete pass ran recently. An unfinished pass resumes sooner."""
        self._check_unlocked()
        with self._lock:
            if not self._prepare():
                return None
            if self._refreshed_at is not None:
                interval = SAVER_REFRESH_INTERVAL if self._battery_saver() else REFRESH_INTERVAL
                if not self.complete:
                    interval /= 10
                if time.monotonic() - self._refreshed_at < interval:
                    return None
            return self.refresh(**limits)

    def refresh(self, *, max_files: int = 400, max_bytes_per_file: int = 131072,
                time_budget_ms: float = 120, cancelled=lambda: False) -> dict:
        """Prune deleted sources, then read changed ones until a cap is reached.

        The budget is checked between files, so one large file can exceed it.
        """
        self._check_unlocked()
        with self._lock:
            if not self._prepare() or cancelled():
                raise PermissionError('Recall indexing paused')
            deadline = time.monotonic() + time_budget_ms / 1000
            conn = self._connect()
            read = scanned = 0
            conn.execute('BEGIN IMMEDIATE')
            try:
                pruned = self._prune(conn)
                if self._pending is None:
                    self._pending = self._candidates()
                self.complete = False
                while read < max_files:
                    if self.lock_path.exists() or cancelled():
                        raise PermissionError('Recall indexing stopped')
                    candidate = next(self._pending, False)
                    if candidate is False:
                        self._pending = None
                        self.complete = True
                        break
                    if candidate is not None:
                        reader, value = candidate
                        if reader == 'retain-pdfs':
                            pruned += self._prune_pdfs(conn, value)
                        else:
                            scanned += 1
                            read += self._index(conn, reader, value, max_bytes_per_file, cancelled)
                    if time.monotonic() >= deadline:
                        break
                self._check_unlocked()
                if cancelled() or self._policy() != self._scope:
                    raise PermissionError('Recall permissions changed')
                conn.execute('COMMIT')
            except BaseException:
                if conn.in_transaction:
                    conn.execute('ROLLBACK')
                self._pending = None
                raise
            if self.db_path is not None:
                self._restrict_files()
            self._refreshed_at = time.monotonic()
            return {'read': read, 'scanned': scanned, 'pruned': pruned, 'complete': self.complete}

    def _forget(self, conn: sqlite3.Connection, key: str) -> None:
        conn.execute('DELETE FROM fts WHERE rowid IN (SELECT id FROM docs WHERE source_key=?)', (key,))
        conn.execute('DELETE FROM docs WHERE source_key=?', (key,))
        conn.execute('DELETE FROM sources WHERE source_key=?', (key,))

    def _prune(self, conn: sqlite3.Connection) -> int:
        gone = [key for key, reader, path in conn.execute('SELECT source_key, reader, path FROM sources')
                if _is_within(Path(path), self.excluded) or _signature(Path(path), reader) is None]
        for key in gone:
            self._forget(conn, key)
        return len(gone)

    def _prune_pdfs(self, conn: sqlite3.Connection, keep: list[Path]) -> int:
        wanted = {str(path) for path in keep}
        stale = [key for key, path in conn.execute("SELECT source_key, path FROM sources WHERE reader='pdf'")
                 if path not in wanted]
        for key in stale:
            self._forget(conn, key)
        return len(stale)

    def _index(self, conn: sqlite3.Connection, reader: str, path: Path, max_bytes: int, cancelled) -> int:
        """Index one source and return 1 when it had to be read."""
        signature = _signature(path, reader)
        if signature is None:
            return 0
        key = f'{reader}:{path}'
        known = conn.execute('SELECT mtime_ns, size FROM sources WHERE source_key=?', (key,)).fetchone()
        if known == signature:
            return 0
        try:
            docs = _PARSERS[reader](path, self.home_dir, max_bytes)
        except Exception:  # A damaged or locked document must not stop the others.
            docs = []
        self._forget(conn, key)
        # An unreadable source keeps its signature, so it is not parsed again until it changes.
        conn.execute('INSERT INTO sources VALUES(?,?,?,?,?)', (key, reader, str(path), *signature))
        for doc in docs:
            if self.lock_path.exists() or cancelled():
                raise PermissionError('Recall indexing stopped')
            if self.permitted is not None and doc['kind'] not in self.permitted:
                continue
            title, body, detail = doc['title'], doc['body'], doc['detail']
            segments = doc['segments']
            if doc['kind'] not in FILE_KINDS:
                title, body, detail = map(_strip_url_secrets, (title, body, detail))
                segments = [[start, _strip_url_secrets(text)] for start, text in segments or ()]
            title, body, detail, item_id = (
                text.encode('utf-8', 'replace').decode('utf-8').replace('\0', ' ')
                for text in (_one_line(title), body, _one_line(detail, 120), doc['item_id']))
            concepts, category = '', ''
            if self.permitted is not None:
                concepts, category = recall_concepts.describe(title, body)
            row = conn.execute(
                'INSERT INTO docs(source_key, kind, title, detail, path, item_id, page, segments, category) '
                'VALUES(?,?,?,?,?,?,?,?,?)',
                (key, doc['kind'], title, detail, str(path), item_id, doc['page'],
                 json.dumps(segments) if segments else '', category))
            conn.execute('INSERT INTO fts(rowid, title, body, concepts) VALUES(?,?,?,?)',
                         (row.lastrowid, title, body, concepts))
        return 1

    # Search

    def _notes_grant(self):
        """Bind a live Actions result to this session's current source permission."""
        self._check_unlocked()
        if not self.personal:
            return None
        revision = _signature(self.state_dir / 'ambient.json', 'policy')
        if not revision:
            return None
        prefs = ambient.preferences(self.state_dir)
        if not (prefs and prefs['notes'] and prefs['enabled']
                and not prefs['paused'] and not prefs['cleanup']):
            return None
        # The native command operates on the current profile, never an alternate index.
        state = Path(os.environ.get('XDG_STATE_HOME') or self.home_dir / '.local/state')
        if (self.home_dir != Path.home().resolve() or self.runtime_dir != lumen_mcp.default_runtime_dir()
                or self.state_dir != state / 'lumenstep'):
            return None
        data = Path(os.environ.get('XDG_DATA_HOME') or self.home_dir / '.local/share')
        store = data / 'lumenstep/notes'
        excluded = ambient.exclusions(self.state_dir)
        if _is_within(store, excluded) or any(store in path.parents for path in excluded):
            return None
        try:
            if not store.is_absolute() or store.resolve() != store:
                return None
        except (OSError, RuntimeError):
            return None
        return revision

    def search_actions(self, query: str, *, limit: int) -> list[dict]:
        """On the Actions worker only. Keep cached readers and desktop_search index-only."""
        hits = self.search(query, limit=limit)
        if limit < 1 or len(''.join(query.split())) < 3 or not _build_fts_query(query):
            return hits
        grant = self._notes_grant()
        if not grant:
            return hits
        groups, kinds = recall_concepts.interpret(query)
        if kinds and 'note' not in kinds:
            return hits
        text = ' '.join(group[0] for group in groups) if kinds else query.strip()
        try:
            notes = notes_mcp.dispatch('notes_search', {'query': text}, agent=True, timeout=0.1)['notes']
        except (OSError, RuntimeError, ValueError):
            notes = []
        if self._notes_grant() != grant:
            return []
        # Leave the leading indexed match in place and make room for a live match.
        live = []
        for note in notes[:limit]:
            title = _one_line(_strip_url_secrets(note['title'])) or 'Untitled'
            live.append(dict(kind='shared_note', item_id=note['id'], path='', page=None,
                             title=title, subtitle='Notes', snippet='', grant=grant))
        return (hits[:1] + live[:1] + hits[1:] + live[1:])[:limit]

    def open_shared_note(self, hit: dict) -> dict:
        """Recheck Recall consent here. Notes itself rechecks sharing by ID at open."""
        if not hit.get('grant') or self._notes_grant() != hit['grant']:
            return {'ok': False, 'error': 'This result is no longer available. Search again in Actions.'}
        return notes_mcp.dispatch('notes_open', {'id': hit['item_id']}, agent=True)

    def _cached_reader(self):
        """Use only an existing, private cache. Never initialize or repair a database."""
        if self.db_path is None:
            return None
        # A read-only WAL connection can still create sidecars. For a closed,
        # checkpointed cache, open an immutable snapshot instead.
        wal, shm = (Path(f'{self.db_path}{suffix}') for suffix in ('-wal', '-shm'))
        options = 'mode=ro'
        paths = [self.state_dir, self.db_path]
        if wal.exists():
            paths.extend((wal, shm))
        else:
            options += '&immutable=1'
        for path in paths:
            check = stat.S_ISDIR if path == self.state_dir else stat.S_ISREG
            try:
                info = path.lstat()
            except FileNotFoundError:
                return None
            if not check(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
                return None
        conn = sqlite3.connect(f'{self.db_path.as_uri()}?{options}', uri=True, timeout=0.05)
        deadline = time.monotonic() + 0.08
        conn.set_progress_handler(lambda: time.monotonic() >= deadline, 1000)
        return conn

    def search(self, query: str, *, kinds=None, limit: int = 8,
               per_kind_limit: int | None = None,
               allowed_roots: list[Path] | None = None, allow_app_stores: bool = True,
               safe_mode: bool = True, refresh: bool = True, cached_only: bool = False,
               semantic: bool = True) -> list[dict]:
        """Return ranked hits. `allowed_roots` limits notes and PDFs to those folders."""
        self._check_unlocked()
        policy = self._policy()
        permitted, excluded = policy[:2]
        natural_kinds = set()
        expression = _build_fts_query(query)
        if permitted and semantic:
            groups, natural_kinds = recall_concepts.interpret(query)
            if groups:
                expression = ' AND '.join('(' + ' OR '.join(_build_fts_query(word) for word in group) + ')'
                                          for group in groups)
        if expression and not (permitted and semantic):
            expression = '{title body} : (' + expression + ')'
        wanted = [kind for kind in KINDS if (not kinds or kind in kinds)
                  and (permitted is None or kind in permitted)
                  and (not natural_kinds or kind in natural_kinds)
                  and (allow_app_stores or kind in FILE_KINDS)]
        if not expression or not wanted or limit < 1:
            return []
        where = [f"d.kind IN ({','.join('?' * len(wanted))})"]
        params: list = [expression, *wanted]
        roots = None
        if allowed_roots is not None:
            roots = [Path(root).expanduser().resolve() for root in allowed_roots]
            clauses = ["d.kind NOT IN ('note','pdf')"]
            for root in roots:
                # '0' follows '/', so this range holds exactly the paths below the root.
                prefix = str(root).rstrip('/')
                clauses.append('(d.path >= ? AND d.path < ?)')
                params += [prefix + '/', prefix + '0']
            where.append(f"({' OR '.join(clauses)})")
        with self._lock, ExitStack() as stack:
            if cached_only:
                conn = self._cached_reader()
                if conn is None:
                    return []
                stack.enter_context(closing(conn))
                if conn.execute('PRAGMA user_version').fetchone()[0] != _SCHEMA_VERSION:
                    return []
            else:
                if refresh:
                    try:
                        self.refresh_if_stale()
                    except sqlite3.OperationalError:
                        pass  # Another index is writing. Search what is already there.
                conn = self._connect()
            # Keep row IDs, signatures and excerpts on one snapshot while the background
            # writer replaces documents or processes a deletion.
            conn.execute('BEGIN')
            stack.callback(conn.rollback)
            rows = conn.execute(
                'SELECT d.id, d.kind, d.title, d.detail, d.path, d.item_id, d.page, d.category, '
                f"bm25(fts, 8.0, 1.0, 0.25) AS weight FROM fts JOIN docs d ON d.id = fts.rowid "
                f"WHERE fts MATCH ? AND {' AND '.join(where)} ORDER BY weight, d.id LIMIT {MAX_CANDIDATE_ROWS}",
                params).fetchall()
            hits, seen = [], set()
            kind_counts: dict[str, int] = {}
            for row_id, kind, title, detail, path, item_id, page, category, weight in rows:
                if per_kind_limit is not None and kind_counts.get(kind, 0) >= per_kind_limit:
                    continue
                source = Path(path)
                identity = (kind, path if kind in FILE_KINDS else (item_id or (title, detail)))
                if identity in seen or _is_within(source, excluded) or not source.is_file():
                    continue
                if cached_only or permitted is not None:
                    # We cannot repair stale rows here. Suppress old excerpts and
                    # positional IDs (e.g. mbox offsets) until Recall refreshes.
                    signature = conn.execute(
                        'SELECT reader, mtime_ns, size FROM sources JOIN docs USING(source_key) '
                        'WHERE docs.id=?', (row_id,)).fetchone()
                    if (not signature or source.resolve() != source
                            or _signature(source, signature[0]) != signature[1:]
                            or (kind in FILE_KINDS and self._indexable_file(source) != source)):
                        continue
                if kind in FILE_KINDS:
                    # The file may have been replaced since it was indexed.
                    resolved = source.resolve()
                    if roots is not None and not _is_within(resolved, roots):
                        continue
                    if safe_mode and is_credential_path(resolved, self.home_dir):
                        continue
                seen.add(identity)
                snippet, segments = conn.execute(
                    "SELECT snippet(fts, 1, '', '', '…', 18), d.segments FROM fts "
                    'JOIN docs d ON d.id = fts.rowid WHERE fts MATCH ? AND fts.rowid = ?',
                    (expression, row_id)).fetchone()
                hits.append(self._hit(
                    kind, title, detail, path, item_id, page, json.loads(segments or '[]'),
                    weight, snippet or '', _tokens(query)))
                if category and semantic and permitted and kind in FILE_KINDS:
                    hits[-1]['category'] = category
                    if source.parent.name != category:
                        hits[-1]['suggestion'] = recall_concepts.suggestion(category)
                kind_counts[kind] = kind_counts.get(kind, 0) + 1
                if len(hits) >= limit:
                    break
        self._check_unlocked()
        return hits if policy == self._policy() else []

    @staticmethod
    def _hit(kind, title, detail, path, item_id, page, segments, weight, snippet, tokens) -> dict:
        seek = None
        if segments:
            # Seek to the earliest passage that matches the most query words.
            needles = [_fold(token) for token in tokens]
            best = 0
            for start, text in segments:
                words = _tokens(_fold(text))
                score = sum(any(word.startswith(needle) for word in words) for needle in needles)
                if score > best:
                    best, seek, snippet = score, float(start), text
        app = APPS[kind]
        if kind == 'pdf':
            place, snippet = f'Page {page}', f'[Page {page}] {snippet}'
        elif kind == 'recording' and seek is not None:
            place = lumen_mcp._format_recorder_mmss(seek)
        else:
            place = detail
        return {
            'kind': kind,
            'title': title,
            'subtitle': f'{app} · {place}' if place else app,
            'snippet': _one_line(snippet),
            # App stores are private implementation files. Only documents expose a path.
            'path': path if kind in FILE_KINDS else '',
            'item_id': item_id,
            'page': page or None,
            'seek_seconds': seek,
            'score': round(-weight, 6),
            'app': app,
        }


def search_desktop_recall(query: str, *, home_dir: Path | None = None, runtime_dir: Path | None = None,
                          state_dir: Path | None = None, personal: bool = False, **options) -> list[dict]:
    """Search once with a short-lived index."""
    index = RecallIndex(home_dir=home_dir, runtime_dir=runtime_dir, state_dir=state_dir, personal=personal)
    try:
        return index.search(query, **options)
    finally:
        index.close()


def outcome_for_hit(hit: dict) -> dict:
    """Describe how to open a hit, in the form `AssistantBroker.activate_outcome` accepts."""
    kind, title = hit['kind'], hit['title']
    if kind == 'note':
        return {'label': f'Open {title} in Editor', 'action': 'open_editor',
                'path': hit['path'], 'icon': 'document'}
    if kind == 'pdf':
        return {'label': f"Open p. {hit['page']} in Preview", 'action': 'open_preview',
                'path': hit['path'], 'page': hit['page'], 'icon': 'document'}
    if kind == 'recording':
        chip = {'label': 'Open in Recorder', 'action': 'open_recorder', 'app': 'Recorder',
                'recording_id': hit['item_id'], 'query': title, 'icon': 'list'}
        if hit['seek_seconds'] is not None:
            chip['seek_seconds'] = hit['seek_seconds']
        return chip
    if kind == 'article':
        return {'label': 'Open in Reader', 'action': 'open_reader', 'app': 'Reader',
                'article_id': hit['item_id'], 'query': title, 'icon': 'list'}
    if kind == 'event':
        return event_outcome(hit.get('item_id'), title, hit.get('subtitle'))
    if kind == 'contact':
        return contact_outcome(hit.get('item_id'), title)
    return mail_outcome(hit.get('item_id'), title)


def event_outcome(event_id, title, when='') -> dict:
    """Describe one calendar event. `when` may be any text that holds its ISO date."""
    title, day = str(title or ''), re.search(r'\d{4}-\d\d-\d\d', str(when or ''))
    return {'label': f"Open {title or 'event'} in Calendar", 'action': 'open_calendar', 'app': 'Calendar',
            'event_id': str(event_id or ''), 'date': day.group() if day else '', 'query': title, 'icon': 'list'}


def contact_outcome(contact_id, name) -> dict:
    name = str(name or '')
    return {'label': f"Open {name or 'contact'} in Contacts", 'action': 'open_contacts', 'app': 'Contacts',
            'contact_id': str(contact_id or ''), 'query': name, 'icon': 'list'}


def mail_outcome(message_id, subject, folder='') -> dict:
    chip = {'label': 'Open in Mail', 'action': 'open_mail', 'app': 'Mail',
            'message_id': str(message_id or ''), 'query': str(subject or ''), 'icon': 'document'}
    if folder:
        chip['folder'] = str(folder)
    return chip


# action: application, bus name, operation, record key, launch flag and start script.
DEEP_LINKS = {
    'open_calendar': ('Calendar', 'org.lumenstep.calendar', 'open_event', 'event_id', '-SelectEvent', 'calendar/start'),
    'open_contacts': ('Contacts', 'org.lumenstep.contacts', 'open_contact', 'contact_id', '-SelectContact', 'contacts/start'),
    'open_mail': ('Mail', 'org.lumenstep.mail', 'open_message', 'message_id', '-SelectMessage', 'mail/start'),
}


def activate_deep_link_outcome(outcome: dict, *, desktop=None, mcp=None, lock_path: Path | None = None) -> dict:
    """Show the exact event, contact or message a chip or search row names.

    A running application selects the record over D-Bus. Otherwise it starts with a
    `-Select…` flag. The reply holds `ok`, and `error` when nothing could be shown.
    """
    action = str(outcome.get('action') or '')
    if action not in DEEP_LINKS:
        return {'ok': False, 'action': action, 'error': f'Unsupported deep link: {action}'}
    app, bus_name, operation, key, flag, script = DEEP_LINKS[action]
    mcp = mcp if mcp is not None else getattr(desktop, 'mcp', None)
    lock_path = lock_path or getattr(mcp, 'lock_path', None)
    if not isinstance(lock_path, Path):
        lock_path = lumen_mcp.default_runtime_dir() / 'locked'
    if lock_path.exists():
        return {'ok': False, 'action': action, 'error': 'LumenStep session is locked.'}

    values = {name: str(outcome.get(name) or '').strip() for name in (key, 'query', 'date', 'folder')}
    target = {name: value for name, value in values.items() if value}
    if not values[key] and not values['query']:
        return {'ok': False, 'action': action, 'error': f'Nothing to open in {app}.'}
    controller = mcp if isinstance(mcp, lumen_mcp.MCPController) else None
    if action == 'open_mail' and controller is not None and values[key].startswith('hub:') and not values['folder']:
        # The index does not keep an online message's folder. Mail finds it faster with one.
        cached = lumen_mcp.read_mail_message_by_id(controller.home_dir, values[key])
        if cached:
            target['folder'] = cached['folder']

    def start(args):
        if controller is not None:
            return controller._launch_native_app(app, args, fallback_script=script)
        if not callable(getattr(desktop, 'open', None)):
            return False
        desktop.open(app, args=args)
        return True

    _context, perform = lumen_mcp.asks(mcp)
    reply = perform(bus_name, operation, target)
    if isinstance(reply, dict):
        if not reply.get('ok'):
            # The application says what is wrong in its own window, so bring that forward.
            start([])
            return {'ok': False, 'action': action, 'app': app,
                    'error': str(reply.get('error') or f'{app} could not open this item.')}
        return {**target, **reply, 'action': action, 'app': app}

    args = [flag, values[key] or values['query']]
    if action == 'open_calendar' and values['date']:
        args += ['-SelectDate', values['date']]
    if not start(args):
        return {'ok': False, 'action': action, 'app': app, 'error': f'{app} is not available in this session.'}
    return {**target, 'ok': True, 'action': action, 'app': app}
