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


class SQLiteHelper:
    """Thin WAL-mode SQLite helper returning plain dicts for every row."""

    def __init__(self, db_path: Path) -> None:
        self.path = Path(db_path)
        self.path.parent.mkdir(parents=True, exist_ok=True)
        self._conn = sqlite3.connect(str(self.path), check_same_thread=False)
        self._conn.row_factory = sqlite3.Row
        try:
            self._conn.execute('PRAGMA journal_mode=WAL')
            self._conn.execute('PRAGMA foreign_keys=ON')
        except sqlite3.Error:
            pass

    def query(self, sql: str, params: tuple[Any, ...] | list[Any] = ()) -> list[dict[str, Any]]:
        cur = self._conn.execute(sql, tuple(params))
        rows = cur.fetchall()
        return [dict(r) for r in rows]

    def exec(self, sql: str, params: tuple[Any, ...] | list[Any] = ()) -> ExecResult:
        cur = self._conn.execute(sql, tuple(params))
        self._conn.commit()
        return ExecResult(lastrowid=int(cur.lastrowid or 0), rowcount=int(cur.rowcount or 0))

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
        self.focus_id: str | None = None
        self.toast_text: str | None = None
        self.remedies: dict[str, str] = {}

    @property
    def db(self) -> SQLiteHelper:
        if self._db is None:
            self._db = SQLiteHelper(self.storage / 'app.sqlite3')
        return self._db

    def _begin_request(self, req_id: int) -> None:
        self._req_id = req_id
        self._effects.clear()
        self.focus_id = None
        self.toast_text = None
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

    def focus(self, control_id: str) -> None:
        self.focus_id = str(control_id)

    def remedy(self, field_key: str, message: str) -> None:
        self.remedies[str(field_key)] = str(message)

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
            stream = os.fdopen(fd, 'rb', closefd=True)
            return stream  # type: ignore[return-value]
        return None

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

    def http_text(self, url: str, *, headers: dict[str, str] | None = None, timeout: float = 15.0) -> str:
        self._check_cancel()
        parsed = urlparse(str(url))
        if parsed.scheme not in ('http', 'https') or not parsed.hostname:
            raise ValueError(f'Invalid URL: {url!r}')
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

    def ocr(self, image_bytes_or_stream: bytes | io.IOBase) -> str:
        self._check_cancel()
        data = image_bytes_or_stream if isinstance(image_bytes_or_stream, (bytes, bytearray)) else image_bytes_or_stream.read()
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

    def transcribe(self, audio_stream_or_bytes: bytes | io.IOBase) -> str:
        self._check_cancel()
        data = audio_stream_or_bytes if isinstance(audio_stream_or_bytes, (bytes, bytearray)) else audio_stream_or_bytes.read()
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
