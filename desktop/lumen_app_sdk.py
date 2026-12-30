# SPDX-License-Identifier: GPL-2.0-or-later
"""Built-in zero-pip Python 3 SDK (`import lumen`) for LumenStep Personal Apps.

Provides VB-style desktop superpowers over the supervised host socketpair:
- `ctx.state`         Mutable state dict reconciled onto native LumenKit views
- `ctx.db`            Pre-opened WAL SQLite helper at `data/app.sqlite3`
- `ctx.open_file()`   Native LMOpenPanel Powerbox returning an open file stream (SCM_RIGHTS)
- `ctx.save_file()`   Native LMSavePanel Powerbox with atomic host-side commit
- `ctx.confirm()`     Native LMReview confirmation sheet
- `ctx.progress()`    Drives LMProgress + Live Activities & checks cancellation
- `ctx.ocr()` / `ctx.transcribe()` / `ctx.send_to_notes()` / `ctx.notify()`
- `ctx.http_json()` / `ctx.http_text()` (direct for local apps; host-brokered for imported)
- `ctx.serve_static_preview()` Ephemeral 127.0.0.1 preview server for Website Builders
- `ctx.format_date()` / `ctx.format_time()` / `ctx.format_number()`
"""
from __future__ import annotations

import base64
from dataclasses import dataclass
from datetime import date, datetime
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import io
import json
import mimetypes
import os
from pathlib import Path
import select
import socket
import sqlite3
import threading
import time
from typing import Any, Callable
from urllib.parse import urlparse
from urllib.request import Request, urlopen

try:
    import clock_format  # type: ignore
except ImportError:  # pragma: no cover
    clock_format = None


class AppCancelledError(BaseException):
    """Raised when the user presses Stop on an in-flight action."""


@dataclass
class ExecResult:
    lastrowid: int
    rowcount: int


class UploadedFile(io.BytesIO):
    """Binary stream returned by `ctx.open_file()` that preserves the chosen filename."""

    def __init__(self, data: bytes, name: str = 'file') -> None:
        super().__init__(data)
        self.name = os.path.basename(str(name or 'file')) or 'file'


class RowDict(dict):
    """JSON-serializable dict row that also supports positional indexing like sqlite3.Row."""

    def __getitem__(self, key: Any) -> Any:
        if isinstance(key, int) and key not in self:
            return list(self.values())[key]
        return super().__getitem__(key)


def _norm_sql_params(params: Any) -> tuple[Any, ...] | dict[str, Any]:
    if params is None:
        return ()
    if isinstance(params, dict):
        return params
    if isinstance(params, (tuple, list)):
        return tuple(params)
    return (params,)


class SQLiteHelper:
    """Thin WAL-mode SQLite helper returning dict rows compatible with positional indexing."""

    def __init__(self, db_path: Path) -> None:
        self.path = Path(db_path)
        self.path.parent.mkdir(parents=True, exist_ok=True)
        self._conn = sqlite3.connect(str(self.path), check_same_thread=False)
        self._conn.row_factory = sqlite3.Row
        try:
            self._conn.execute('PRAGMA journal_mode=WAL')
        except sqlite3.Error:
            pass

    def query(self, sql: str, params: Any = ()) -> list[RowDict]:
        cur = self._conn.execute(sql, _norm_sql_params(params))
        rows = cur.fetchall()
        return [RowDict(r) for r in rows]

    def exec(self, sql: str, params: Any = ()) -> ExecResult:
        bound = _norm_sql_params(params)
        if not bound and ';' in sql.strip().rstrip(';'):
            self._conn.executescript(sql)
            self._conn.commit()
            return ExecResult(lastrowid=0, rowcount=0)
        cur = self._conn.execute(sql, bound)
        self._conn.commit()
        return ExecResult(lastrowid=int(cur.lastrowid or 0), rowcount=int(cur.rowcount or 0))

    execute = exec

    def script(self, sql: str) -> None:
        self._conn.executescript(sql)
        self._conn.commit()

    def close(self) -> None:
        try:
            self._conn.close()
        except sqlite3.Error:
            pass


class _PreviewServer:
    """In-memory localhost static server for local Website Builder previews."""

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._files: dict[str, bytes] = {}
        self._server: ThreadingHTTPServer | None = None
        self._port = 0

    def update(self, files: dict[str, str | bytes]) -> str:
        clean: dict[str, bytes] = {}
        for rel, body in files.items():
            key = '/' + str(rel or '').lstrip('/')
            if '..' in Path(key).parts:
                continue
            clean[key] = body.encode('utf-8') if isinstance(body, str) else bytes(body)
        if '/index.html' not in clean and clean:
            first_key = next(iter(clean))
            clean['/index.html'] = clean[first_key]
        with self._lock:
            self._files = clean
            if self._server is None:
                parent = self

                class Handler(BaseHTTPRequestHandler):
                    def do_GET(self) -> None:
                        req_path = urlparse(self.path).path
                        if req_path == '/':
                            req_path = '/index.html'
                        with parent._lock:
                            payload = parent._files.get(req_path)
                        if payload is None:
                            self.send_response(404)
                            self.end_headers()
                            return
                        ctype, _ = mimetypes.guess_type(req_path)
                        self.send_response(200)
                        self.send_header('Content-Type', ctype or 'text/html; charset=utf-8')
                        self.send_header('Content-Length', str(len(payload)))
                        self.send_header('Cache-Control', 'no-store')
                        self.end_headers()
                        self.wfile.write(payload)

                    def log_message(self, _fmt: str, *_args: Any) -> None:
                        return

                self._server = ThreadingHTTPServer(('127.0.0.1', 0), Handler)
                self._port = int(self._server.server_address[1])
                thread = threading.Thread(target=self._server.serve_forever, daemon=True)
                thread.start()
        return f'http://127.0.0.1:{self._port}/index.html'

    def close(self) -> None:
        with self._lock:
            srv = self._server
            self._server = None
        if srv is not None:
            srv.shutdown()
            srv.server_close()


class AppContext:
    """Runtime context handed to `@app.init` and `@app.action(...)` handlers."""

    def __init__(
        self,
        *,
        state: dict[str, Any],
        storage: Path,
        transport: Any,
        origin: str = 'local',
        time_format: str = '24h',
        req_id: int = 0,
    ) -> None:
        self.state = state
        self.storage = Path(storage)
        self.storage.mkdir(parents=True, exist_ok=True)
        self._transport = transport
        self.origin = origin
        self.time_format = time_format if time_format in ('12h', '24h') else '24h'
        self._req_id = req_id
        self._db: SQLiteHelper | None = None
        self._preview = _PreviewServer()
        self._effects: list[dict[str, Any]] = []
        self._timer_ops: list[dict[str, Any]] = []
        self.focus_id: str | None = None
        self.toast_text: str | None = None
        self.celebrate_style: str | None = None
        self.remedies: dict[str, str] = {}

    @property
    def db(self) -> SQLiteHelper:
        if self._db is None:
            self._db = SQLiteHelper(self.storage / 'app.sqlite3')
        return self._db

    def _begin_request(self, req_id: int) -> None:
        self._req_id = req_id
        self._effects.clear()
        self._timer_ops.clear()
        self.focus_id = None
        self.toast_text = None
        self.celebrate_style = None
        self.remedies.clear()

    def _check_cancel(self) -> None:
        if self._transport is not None and self._transport.poll_cancel(self._req_id):
            raise AppCancelledError('Stopped by user.')

    def progress(self, label: str, done: float | None = None, total: float | None = None) -> None:
        self._check_cancel()
        if self._transport is not None:
            msg: dict[str, Any] = {'op': 'progress', 'req': self._req_id, 'label': str(label)}
            if done is not None:
                msg['done'] = float(done)
            if total is not None:
                msg['total'] = float(total)
            self._transport.send_json(msg)

    def toast(self, message: str) -> None:
        self.toast_text = str(message)

    def celebrate(self, style: str = 'confetti') -> None:
        clean = str(style or 'confetti').strip().lower()
        if clean not in ('confetti', 'stars', 'sparkles'):
            clean = 'confetti'
        self.celebrate_style = clean

    def print_html(self, html: str, title: str = '') -> bool:
        self._check_cancel()
        if self._transport is None:
            return False
        reply = self._transport.rpc({
            'op': 'service',
            'req': self._req_id,
            'service': 'print_html',
            'html': str(html or ''),
            'title': str(title or '')[:120],
        })
        return bool(reply and reply.get('ok'))

    def focus(self, control_id: str) -> None:
        self.focus_id = str(control_id)

    def remedy(self, field_key: str, message: str) -> None:
        self.remedies[str(field_key)] = str(message)

    def start_timer(self, action: str, interval_ms: int = 1000, repeat: bool = True) -> None:
        act = str(action or '').strip()
        if not act:
            raise ValueError('Timer requires an action name.')
        ms = max(250, min(3_600_000, int(interval_ms)))
        self._timer_ops.append({'op': 'start', 'action': act, 'interval_ms': ms, 'repeat': bool(repeat)})

    def stop_timer(self, action: str | None = None) -> None:
        if action:
            self._timer_ops.append({'op': 'stop', 'action': str(action).strip()})
        else:
            self._timer_ops.append({'op': 'stop_all'})

    def copy_text(self, text: str) -> bool:
        self._check_cancel()
        if self._transport is None:
            return False
        reply = self._transport.rpc({
            'op': 'service',
            'req': self._req_id,
            'service': 'copy_text',
            'text': str(text or ''),
        })
        return bool(reply and reply.get('ok'))

    def play_sound(self, kind: str = 'chime') -> bool:
        self._check_cancel()
        if self._transport is None:
            return False
        clean = str(kind or 'chime').strip().lower()
        if clean not in ('chime', 'bell', 'cheer', 'buzzer', 'tick'):
            clean = 'chime'
        reply = self._transport.rpc({
            'op': 'service',
            'req': self._req_id,
            'service': 'play_sound',
            'kind': clean,
        })
        return bool(reply and reply.get('ok'))

    def speak(self, text: str) -> bool:
        self._check_cancel()
        if self._transport is None:
            return False
        clean = str(text or '').strip()[:400]
        if not clean:
            return False
        reply = self._transport.rpc({
            'op': 'service',
            'req': self._req_id,
            'service': 'speak',
            'text': clean,
        })
        return bool(reply and reply.get('ok'))

    def record_audio(
        self,
        title: str = 'Record Audio',
        *,
        max_seconds: int = 60,
        subdir: str = 'audio',
    ) -> dict[str, Any] | None:
        self._check_cancel()
        if self._transport is None:
            return None
        safe_sub = ''.join(ch for ch in str(subdir or 'audio') if ch.isalnum() or ch in ('-', '_')) or 'audio'
        limit = max(5, min(300, int(max_seconds or 60)))
        reply = self._transport.rpc({
            'op': 'panel',
            'req': self._req_id,
            'kind': 'record_audio',
            'title': str(title or 'Record Audio')[:80],
            'max_seconds': limit,
            'subdir': safe_sub,
        })
        if not reply or reply.get('cancelled') or not reply.get('rel_path'):
            return None
        rel = str(reply.get('rel_path'))
        return {
            'path': rel,
            'rel_path': rel,
            'name': os.path.basename(str(reply.get('name') or rel)),
            'duration': round(float(reply.get('duration') or 0.0), 2),
            'size': int(reply.get('size') or 0),
        }

    def play_audio(self, rel_path: str) -> bool:
        self._check_cancel()
        if not rel_path or self._transport is None:
            return False
        self._safe_storage_file(rel_path)
        reply = self._transport.rpc({
            'op': 'service',
            'req': self._req_id,
            'service': 'play_audio',
            'rel_path': str(rel_path),
        })
        return bool(reply and reply.get('ok'))

    def stop_audio(self) -> bool:
        self._check_cancel()
        if self._transport is None:
            return False
        reply = self._transport.rpc({
            'op': 'service',
            'req': self._req_id,
            'service': 'stop_audio',
        })
        return bool(reply and reply.get('ok'))

    def open_file(self, types: list[str] | None = None, title: str = 'Open') -> io.BufferedReader | None:
        self._check_cancel()
        if self._transport is None:
            return None
        reply, fds = self._transport.rpc_with_fds({
            'op': 'panel',
            'req': self._req_id,
            'kind': 'open',
            'title': str(title),
            'types': [str(t).lstrip('.').lower() for t in (types or [])],
        })
        if not reply or reply.get('cancelled'):
            for fd in fds:
                os.close(fd)
            return None
        if fds:
            fd = fds[0]
            for extra in fds[1:]:
                os.close(extra)
            orig_name = os.path.basename(str(reply.get('name') or 'file')) or 'file'
            with os.fdopen(fd, 'rb', closefd=True) as stream:
                data = stream.read(32 * 1024 * 1024)
            return UploadedFile(data, name=orig_name)
        return None

    def _safe_storage_file(self, rel_path: str) -> Path:
        raw = str(rel_path or '').strip()
        rel = Path(raw)
        if not raw or rel.is_absolute() or '..' in rel.parts:
            raise ValueError(f'Invalid attachment path: {rel_path!r}')
        storage_root = self.storage.resolve()
        cand = (storage_root / rel).resolve()
        try:
            cand.relative_to(storage_root)
            return cand
        except ValueError:
            app_root = Path(os.environ.get('LUMEN_APP_DIR') or self.storage.parent).resolve()
            asset_cand = (app_root / rel).resolve()
            try:
                asset_cand.relative_to(app_root)
                return asset_cand
            except ValueError as exc:
                raise ValueError(f'Attachment escapes app folder: {rel_path!r}') from exc

    def save_attachment(self, filename: str, data: bytes | str, subdir: str = 'attachments') -> str:
        safe_sub = ''.join(ch for ch in str(subdir or 'attachments') if ch.isalnum() or ch in ('-', '_')) or 'attachments'
        base = os.path.basename(str(filename or 'file.bin')) or 'file.bin'
        safe_name = ''.join(ch if (ch.isalnum() or ch in ('.', '-', '_')) else '_' for ch in base).strip('._') or 'file.bin'
        target_dir = (self.storage / safe_sub).resolve()
        target_dir.relative_to(self.storage.resolve())
        target_dir.mkdir(parents=True, exist_ok=True)
        stamp = int(time.time() * 1000)
        dest = target_dir / f'{stamp}-{safe_name}'
        raw = data.encode('utf-8') if isinstance(data, str) else bytes(data)
        if len(raw) > 32 * 1024 * 1024:
            raise ValueError('Attachment exceeds 32 MiB limit.')
        dest.write_bytes(raw)
        return dest.relative_to(self.storage.resolve()).as_posix()

    def pick_attachment(
        self,
        subdir: str = 'attachments',
        types: list[str] | None = None,
        title: str = 'Attach File',
    ) -> dict[str, Any] | None:
        uploaded = self.open_file(types=types, title=title)
        if uploaded is None:
            return None
        raw = uploaded.read()
        orig_name = getattr(uploaded, 'name', 'file.bin')
        rel_path = self.save_attachment(orig_name, raw, subdir=subdir)
        return {
            'path': rel_path,
            'rel_path': rel_path,
            'name': orig_name,
            'size': len(raw),
        }

    def open_attachment(self, rel_path: str) -> bool:
        self._check_cancel()
        if not rel_path or self._transport is None:
            return False
        self._safe_storage_file(rel_path)
        reply = self._transport.rpc({
            'op': 'service',
            'req': self._req_id,
            'service': 'open_attachment',
            'rel_path': str(rel_path),
        })
        return bool(reply and reply.get('ok'))

    def save_file(self, suggested_name: str, content: str | bytes, title: str = 'Save As') -> bool:
        self._check_cancel()
        if self._transport is None:
            return False
        raw = content.encode('utf-8') if isinstance(content, str) else bytes(content)
        reply, fds = self._transport.rpc_with_fds({
            'op': 'panel',
            'req': self._req_id,
            'kind': 'save',
            'title': str(title),
            'suggested_name': os.path.basename(str(suggested_name or 'export.txt')),
        })
        if not reply or reply.get('cancelled'):
            for fd in fds:
                os.close(fd)
            return False
        if fds:
            fd = fds[0]
            for extra in fds[1:]:
                os.close(extra)
            with os.fdopen(fd, 'wb', closefd=True) as stream:
                stream.write(raw)
                stream.flush()
            commit = self._transport.rpc({
                'op': 'panel_commit',
                'req': self._req_id,
                'call_id': reply.get('call_id', ''),
            })
            return bool(commit and commit.get('ok'))
        return bool(reply.get('ok'))

    def open_folder(self, title: str = 'Choose Folder') -> str | None:
        self._check_cancel()
        if self._transport is None:
            return None
        reply = self._transport.rpc({
            'op': 'panel',
            'req': self._req_id,
            'kind': 'folder',
            'title': str(title),
        })
        if not reply or reply.get('cancelled'):
            return None
        path = reply.get('path')
        return str(path) if path else None

    def confirm(self, title: str, explanation: str = '', verb: str = 'Confirm', *, destructive: bool = True) -> bool:
        self._check_cancel()
        if self._transport is None:
            return False
        reply = self._transport.rpc({
            'op': 'panel',
            'req': self._req_id,
            'kind': 'confirm',
            'title': str(title),
            'explanation': str(explanation),
            'verb': str(verb),
            'destructive': bool(destructive),
        })
        return bool(reply and reply.get('confirmed'))

    def print(
        self,
        content: str,
        title: str = '',
        subtitle: str = '',
        *,
        format: str = 'auto',
        landscape: bool = False,
        pdf_only: bool = False,
    ) -> dict[str, Any]:
        self._check_cancel()
        raw = str(content or '')
        if len(raw.encode('utf-8')) > 8 * 1024 * 1024:
            raise ValueError('Printable content exceeds 8 MiB limit.')
        fmt = str(format or 'auto').strip().lower()
        if fmt not in ('auto', 'markdown', 'html', 'text', 'image'):
            fmt = 'auto'
        if fmt == 'image' and raw:
            self._safe_storage_file(raw)
        if self._transport is None:
            return {'ok': False, 'outcome': 'cancelled', 'destination': '', 'pages': 0}
        reply = self._transport.rpc({
            'op': 'panel',
            'req': self._req_id,
            'kind': 'print',
            'content': raw,
            'title': str(title or '')[:120],
            'subtitle': str(subtitle or '')[:160],
            'format': fmt,
            'landscape': bool(landscape),
            'pdf_only': bool(pdf_only),
        })
        if not reply:
            return {'ok': False, 'outcome': 'failed', 'destination': '', 'pages': 0}
        return {
            'ok': bool(reply.get('ok')),
            'outcome': str(reply.get('outcome') or 'cancelled'),
            'destination': str(reply.get('destination') or ''),
            'pages': int(reply.get('pages') or 0),
        }

    def http_text(self, url: str, *, headers: dict[str, str] | None = None, timeout: float = 15.0) -> str:
        self._check_cancel()
        parsed = urlparse(str(url))
        if parsed.scheme not in ('http', 'https') or not parsed.hostname:
            raise ValueError(f'Invalid URL: {url!r}')
        if os.environ.get('LUMEN_APP_DRYRUN') == '1':
            raise PermissionError('Network requests are skipped during dry-run verification.')
        allow_direct = self.origin == 'local' and os.environ.get('LUMEN_APP_ALLOW_NETWORK', '1') != '0'
        if allow_direct:
            req = Request(str(url), headers=dict(headers or {'User-Agent': 'LumenStep-App/1.0'}))
            with urlopen(req, timeout=timeout) as resp:
                return resp.read(8 * 1024 * 1024).decode('utf-8', errors='replace')
        if self._transport is None:
            raise PermissionError('Network access is off for this app.')
        reply = self._transport.rpc({
            'op': 'service',
            'req': self._req_id,
            'service': 'http',
            'url': str(url),
            'headers': dict(headers or {}),
        })
        if not reply or not reply.get('ok'):
            raise PermissionError(str((reply or {}).get('error') or 'Network request blocked.'))
        return str(reply.get('body') or '')

    def http_json(self, url: str, *, headers: dict[str, str] | None = None, timeout: float = 15.0) -> Any:
        return json.loads(self.http_text(url, headers=headers, timeout=timeout))

    def ocr(self, image_source: bytes | bytearray | io.IOBase | str | Path) -> str:
        self._check_cancel()
        if isinstance(image_source, (bytes, bytearray)):
            data = bytes(image_source)
        elif isinstance(image_source, (str, Path)):
            path = self._safe_storage_file(str(image_source))
            if not path.is_file():
                raise FileNotFoundError(f'Image not found: {image_source}')
            data = path.read_bytes()
        else:
            data = image_source.read()
        if self._transport is None:
            return ''
        reply = self._transport.rpc({
            'op': 'service',
            'req': self._req_id,
            'service': 'ocr',
            'data_b64': base64.b64encode(bytes(data)).decode('ascii'),
        })
        if not reply or not reply.get('ok'):
            raise RuntimeError(str((reply or {}).get('error') or 'Offline OCR unavailable.'))
        return str(reply.get('text') or '')

    def transcribe(self, audio_stream_or_bytes: bytes | bytearray | io.IOBase | str | Path) -> str:
        self._check_cancel()
        if isinstance(audio_stream_or_bytes, (bytes, bytearray)):
            data = bytes(audio_stream_or_bytes)
        elif isinstance(audio_stream_or_bytes, (str, Path)):
            path = self._safe_storage_file(str(audio_stream_or_bytes))
            if not path.is_file():
                raise FileNotFoundError(f'Audio file not found: {audio_stream_or_bytes}')
            data = path.read_bytes()
        else:
            data = audio_stream_or_bytes.read()
        if self._transport is None:
            return ''
        reply = self._transport.rpc({
            'op': 'service',
            'req': self._req_id,
            'service': 'transcribe',
            'data_b64': base64.b64encode(bytes(data)).decode('ascii'),
        })
        if not reply or not reply.get('ok'):
            raise RuntimeError(str((reply or {}).get('error') or 'Offline transcription unavailable.'))
        return str(reply.get('text') or '')

    def ask_ai(self, prompt: str) -> str:
        self._check_cancel()
        if self._transport is None:
            return ''
        reply = self._transport.rpc({
            'op': 'service',
            'req': self._req_id,
            'service': 'ask_ai',
            'prompt': str(prompt),
        })
        if not reply or not reply.get('ok'):
            raise RuntimeError(str((reply or {}).get('error') or 'AI assistant unavailable.'))
        return str(reply.get('text') or '')

    def send_to_notes(self, title: str, body: str) -> bool:
        self._check_cancel()
        if self._transport is None:
            return False
        reply = self._transport.rpc({
            'op': 'service',
            'req': self._req_id,
            'service': 'send_to_notes',
            'title': str(title),
            'body': str(body),
        })
        return bool(reply and reply.get('ok'))

    def add_calendar_event(
        self,
        title: str,
        event_date: str,
        *,
        time: str = '',
        duration_minutes: int = 60,
        location: str = '',
        notes: str = '',
        all_day: bool = False,
    ) -> bool:
        self._check_cancel()
        if self._transport is None:
            return False
        reply = self._transport.rpc({
            'op': 'service',
            'req': self._req_id,
            'service': 'add_calendar_event',
            'title': str(title or '').strip()[:160],
            'date': str(event_date or '').strip()[:32],
            'time': str(time or '').strip()[:16],
            'duration_minutes': max(5, min(1440, int(duration_minutes or 60))),
            'location': str(location or '').strip()[:160],
            'notes': str(notes or '').strip()[:2000],
            'all_day': bool(all_day),
        })
        return bool(reply and reply.get('ok'))

    def pick_contact(self, query: str = '') -> dict[str, Any] | None:
        self._check_cancel()
        if self._transport is None:
            return None
        reply = self._transport.rpc({
            'op': 'panel',
            'req': self._req_id,
            'kind': 'pick_contact',
            'query': str(query or '').strip()[:120],
        })
        if not reply or reply.get('cancelled'):
            return None
        contact = reply.get('contact')
        return dict(contact) if isinstance(contact, dict) else None

    def compose_mail(self, to: str = '', subject: str = '', body: str = '') -> bool:
        self._check_cancel()
        if self._transport is None:
            return False
        reply = self._transport.rpc({
            'op': 'service',
            'req': self._req_id,
            'service': 'compose_mail',
            'to': str(to or '').strip()[:240],
            'subject': str(subject or '').strip()[:200],
            'body': str(body or '')[:8000],
        })
        return bool(reply and reply.get('ok'))

    def notify(self, title: str, body: str = '') -> bool:
        if self._transport is None:
            return False
        reply = self._transport.rpc({
            'op': 'service',
            'req': self._req_id,
            'service': 'notify',
            'title': str(title),
            'body': str(body),
        })
        return bool(reply and reply.get('ok'))

    def schedule_reminder(
        self,
        id: str,
        title: str,
        body: str = '',
        at: str = '',
        repeat: str | dict[str, int] | None = None,
    ) -> dict[str, Any]:
        self._check_cancel()
        if self._transport is None:
            return {'id': str(id), 'title': str(title), 'body': str(body), 'next_at': str(at), 'repeat': repeat}
        reply = self._transport.rpc({
            'op': 'service',
            'req': self._req_id,
            'service': 'schedule_reminder',
            'id': str(id),
            'title': str(title),
            'body': str(body),
            'at': str(at),
            'repeat': repeat,
        })
        if not reply or not reply.get('ok'):
            err = str((reply or {}).get('error') or 'Could not schedule reminder.')
            if (reply or {}).get('denied'):
                raise PermissionError(err)
            raise ValueError(err)
        rem = reply.get('reminder')
        return dict(rem) if isinstance(rem, dict) else {'id': str(id), 'next_at': str(at), 'repeat': repeat}

    def cancel_reminder(self, id: str | None = None) -> int:
        self._check_cancel()
        if self._transport is None:
            return 0
        reply = self._transport.rpc({
            'op': 'service',
            'req': self._req_id,
            'service': 'cancel_reminder',
            'id': None if id is None else str(id),
        })
        return int((reply or {}).get('removed') or 0)

    def list_reminders(self) -> list[dict[str, Any]]:
        self._check_cancel()
        if self._transport is None:
            return []
        reply = self._transport.rpc({
            'op': 'service',
            'req': self._req_id,
            'service': 'list_reminders',
        })
        items = (reply or {}).get('reminders')
        return list(items) if isinstance(items, list) else []

    def open_url(self, url: str) -> bool:
        parsed = urlparse(str(url))
        if parsed.scheme not in ('http', 'https'):
            raise ValueError('Only http:// and https:// links can be opened.')
        if self._transport is None:
            return False
        reply = self._transport.rpc({
            'op': 'service',
            'req': self._req_id,
            'service': 'open_url',
            'url': str(url),
        })
        return bool(reply and reply.get('ok'))

    def serve_static_preview(self, files: dict[str, str | bytes]) -> str:
        if self.origin != 'local':
            raise PermissionError('Only local apps can start a local preview server.')
        return self._preview.update(files)

    def format_date(self, value: Any) -> str:
        if isinstance(value, (datetime, date)):
            return value.strftime('%b %-d, %Y')
        text = str(value or '').strip()
        if not text:
            return ''
        try:
            return date.fromisoformat(text[:10]).strftime('%b %-d, %Y')
        except ValueError:
            return text

    def format_time(self, value: Any) -> str:
        if clock_format is not None:
            shown = clock_format.format_value(value, mode=self.time_format)
            if shown is not None:
                return shown
        if isinstance(value, datetime):
            return value.strftime('%H:%M' if self.time_format == '24h' else '%-I:%M %p')
        return str(value or '')

    def format_number(self, value: Any, decimals: int = 0) -> str:
        if value is None:
            return '—'
        try:
            num = float(value)
        except (TypeError, ValueError):
            return str(value)
        if decimals <= 0:
            return f'{num:,.0f}'
        return f'{num:,.{decimals}f}'

    def close(self) -> None:
        self._preview.close()
        if self._db is not None:
            self._db.close()
            self._db = None


class App:
    """Declarative event-handler registry imported by `app.py`."""

    def __init__(self) -> None:
        self._init_fn: Callable[[AppContext], Any] | None = None
        self._actions: dict[str, Callable[[AppContext, dict[str, Any]], Any]] = {}

    def init(self, fn: Callable[[AppContext], Any]) -> Callable[[AppContext], Any]:
        self._init_fn = fn
        return fn

    def action(self, name: str) -> Callable[[Callable[[AppContext, dict[str, Any]], Any]], Callable[[AppContext, dict[str, Any]], Any]]:
        def _register(fn: Callable[[AppContext, dict[str, Any]], Any]) -> Callable[[AppContext, dict[str, Any]], Any]:
            self._actions[str(name)] = fn
            return fn
        return _register
