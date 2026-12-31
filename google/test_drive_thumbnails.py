#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Offline verification for google/drive_thumbnails.py.

Uses only stdlib and a local loopback TLS stand-in (with a disposable CA)
simulating Google Drive API v3, OAuth2 token refresh, googleusercontent.com
thumbnail downloads, redirects, oversized payloads, and failure states.
Never contacts real Google services or reads personal accounts.
"""
import base64
import contextlib
import io
import json
import os
import re
import shutil
import socket
import ssl
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from unittest.mock import patch
from urllib.parse import parse_qs, urlsplit

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

import drive_thumbnails as dt

FOLDER_MIME = dt.FOLDER_MIME
DOC_MIME = "application/vnd.google-apps.document"
SLIDES_MIME = "application/vnd.google-apps.presentation"
SHEETS_MIME = "application/vnd.google-apps.spreadsheet"

# Valid 1x1 PNG (67 bytes) so magic-byte sniffing passes.
TINY_PNG = base64.b64decode(
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="
)
assert len(TINY_PNG) >= 16 and TINY_PNG.startswith(b"\x89PNG\r\n\x1a\n")

EMAIL = "alex@example.invalid"
LABEL = "Google Drive · " + EMAIL
INITIAL_TOKEN = "secret-initial-access-token-XYZ"
REFRESH_TOKEN = "secret-refresh-token-XYZ"
REFRESHED_TOKEN = "secret-refreshed-access-token-XYZ"
CLIENT_ID = "0123456789-synth.apps.googleusercontent.com"
CLIENT_SECRET = "secret-client-value-0123456789"


def _make_tls_cert(work_dir):
    """Create a disposable CA + multi-SAN server cert for loopback TLS tests."""
    names = (
        "www.googleapis.com",
        "oauth2.googleapis.com",
        "lh3.googleusercontent.com",
        "docs.google.com",
        "drive.google.com",
        "evil.example.invalid",
    )

    def run(*args):
        subprocess.run(
            args,
            check=True,
            cwd=work_dir,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )

    run(
        "openssl",
        "req",
        "-x509",
        "-newkey",
        "rsa:2048",
        "-nodes",
        "-keyout",
        "ca.key",
        "-out",
        "ca.pem",
        "-subj",
        "/CN=LumenStep thumb test CA",
        "-days",
        "2",
        "-addext",
        "basicConstraints=critical,CA:TRUE",
        "-addext",
        "keyUsage=critical,keyCertSign,cRLSign",
    )
    run(
        "openssl",
        "req",
        "-newkey",
        "rsa:2048",
        "-nodes",
        "-keyout",
        "key.pem",
        "-out",
        "req.pem",
        "-subj",
        "/CN=www.googleapis.com",
    )
    (work_dir / "san.ext").write_text(
        "subjectAltName="
        + ",".join("DNS:" + n for n in names)
        + "\nbasicConstraints=CA:FALSE\n"
        "keyUsage=digitalSignature,keyEncipherment\n"
        "extendedKeyUsage=serverAuth\n"
    )
    run(
        "openssl",
        "x509",
        "-req",
        "-in",
        "req.pem",
        "-CA",
        "ca.pem",
        "-CAkey",
        "ca.key",
        "-CAcreateserial",
        "-out",
        "cert.pem",
        "-days",
        "2",
        "-extfile",
        "san.ext",
    )


class _LoopbackHandler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def _send(self, status, body=b"", content_type="application/octet-stream", headers=None):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        if headers:
            for k, v in headers.items():
                self.send_header(k, v)
        self.end_headers()
        if body:
            self.wfile.write(body)

    def _send_json(self, status, obj, headers=None):
        self._send(
            status,
            json.dumps(obj).encode("utf-8"),
            content_type="application/json",
            headers=headers,
        )

    def do_POST(self):
        srv = self.server
        url = urlsplit(self.path)
        host = (self.headers.get("Host") or "").split(":")[0].lower()
        body = self.rfile.read(int(self.headers.get("Content-Length") or 0)).decode("utf-8")
        with srv.lock:
            srv.requests.append(("POST", host, url.path, self.headers.get("Authorization")))
            srv.token_calls += 1
            form = {k: v[0] for k, v in parse_qs(body).items()}
            if url.path != "/token" or form.get("grant_type") != "refresh_token":
                return self._send_json(400, {"error": "invalid_request"})
            if srv.oauth_status != 200:
                headers = {"Retry-After": srv.oauth_retry_after} if srv.oauth_retry_after else None
                return self._send_json(srv.oauth_status, {"error": "oauth_error"}, headers=headers)
            if (
                form.get("refresh_token") != REFRESH_TOKEN
                or form.get("client_id") != CLIENT_ID
                or form.get("client_secret") != CLIENT_SECRET
            ):
                return self._send_json(400, {"error": "invalid_grant"})
            srv.valid_tokens.add(REFRESHED_TOKEN)
            return self._send_json(
                200,
                {
                    "access_token": REFRESHED_TOKEN,
                    "expires_in": 3600,
                    "token_type": "Bearer",
                },
            )

    def do_GET(self):
        srv = self.server
        url = urlsplit(self.path)
        host = (self.headers.get("Host") or "").split(":")[0].lower()
        auth = self.headers.get("Authorization")
        with srv.lock:
            srv.requests.append((
                "GET",
                host,
                self.path,
                auth,
            ))

            if srv.force_api_delay and host == "www.googleapis.com":
                delay = srv.force_api_delay
            else:
                delay = 0.0

        if delay:
            time.sleep(delay)

        with srv.lock:
            if host == "www.googleapis.com" and url.path == "/drive/v3/files":
                srv.list_calls += 1
                if srv.api_status_queue:
                    status, extra_headers = srv.api_status_queue.pop(0)
                    return self._send_json(
                        status,
                        {"error": {"message": "synthetic-secret-body-XYZ"}},
                        headers=extra_headers,
                    )
                if not auth or not auth.startswith("Bearer ") or auth[7:] not in srv.valid_tokens:
                    return self._send_json(401, {"error": {"message": "unauthorized-XYZ"}})
                params = {k: v[0] for k, v in parse_qs(url.query).items()}
                query = params.get("q", "")
                parent_match = re.search(r"'([^']+)' in parents", query)
                parent_id = parent_match.group(1) if parent_match else "root"
                items = [
                    item
                    for item in srv.folders.get(parent_id, [])
                    if not item.get("trashed")
                ]
                return self._send_json(200, {"files": items})

            route_target = url.path + (f"?{url.query}" if url.query else "")
            route = srv.thumb_routes.get((host, route_target)) or srv.thumb_routes.get((host, url.path))
            if route is None:
                return self._send(404, b"not found", "text/plain")
            srv.thumb_calls.append((host, url.path, auth))
            kind = route["kind"]
            if kind == "ok":
                if route.get("require_auth") and (
                    not auth or not auth.startswith("Bearer ") or auth[7:] not in srv.valid_tokens
                ):
                    return self._send(403, b"forbidden", "text/plain")
                return self._send(
                    200,
                    route.get("body", TINY_PNG),
                    route.get("content_type", "image/png"),
                    headers=route.get("headers"),
                )
            if kind == "redirect":
                return self._send(
                    route.get("status", 302),
                    b"",
                    "text/plain",
                    headers={"Location": route["location"]},
                )
            if kind == "error":
                return self._send(
                    route["status"],
                    route.get("body", b"error-body-XYZ"),
                    route.get("content_type", "text/plain"),
                    headers=route.get("headers"),
                )
            if kind == "oversized_cl":
                self.send_response(200)
                self.send_header("Content-Type", "image/png")
                self.send_header("Content-Length", str(dt.MAX_THUMBNAIL_BYTES + 1024))
                self.end_headers()
                return
            if kind == "oversized_stream":
                self.send_response(200)
                self.send_header("Content-Type", "image/png")
                self.end_headers()
                payload = TINY_PNG + b"\x00" * (dt.MAX_THUMBNAIL_BYTES + 4096)
                with contextlib.suppress(OSError):
                    self.wfile.write(payload)
                return
            return self._send(500, b"unknown route")


class _LoopbackTLSServer(ThreadingHTTPServer):
    daemon_threads = True

    def __init__(self, work_dir):
        super().__init__(("127.0.0.1", 0), _LoopbackHandler)
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        ctx.load_cert_chain(work_dir / "cert.pem", work_dir / "key.pem")
        self.socket = ctx.wrap_socket(self.socket, server_side=True)
        self.lock = threading.Lock()
        self.client_ctx = ssl.create_default_context(cafile=str(work_dir / "ca.pem"))
        self.reset()
        self.thread = threading.Thread(target=self.serve_forever, daemon=True)
        self.thread.start()

    def reset(self):
        self.requests = []
        self.thumb_calls = []
        self.list_calls = 0
        self.token_calls = 0
        self.valid_tokens = {INITIAL_TOKEN}
        self.oauth_status = 200
        self.oauth_retry_after = ""
        self.api_status_queue = []
        self.force_api_delay = 0.0
        self.folders = {"root": []}
        self.thumb_routes = {}

    def stop(self):
        self.shutdown()
        self.server_close()
        self.thread.join(timeout=2)


class DriveThumbnailsTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tls_dir = Path(tempfile.mkdtemp(prefix="lumen-gthumb-tls-"))
        _make_tls_cert(cls.tls_dir)
        cls.server = _LoopbackTLSServer(cls.tls_dir)

    @classmethod
    def tearDownClass(cls):
        cls.server.stop()
        shutil.rmtree(cls.tls_dir, ignore_errors=True)

    def setUp(self):
        self.server.reset()
        dt._reset_log_state()
        self.tmp = Path(tempfile.mkdtemp(prefix="lumen-gthumb-"))
        self.addCleanup(shutil.rmtree, self.tmp, ignore_errors=True)
        self.runtime = self.tmp / "run"
        self.runtime.mkdir(mode=0o700)
        self.mount_dir = self.tmp / "drive" / "acct1"
        self.mount_files = self.mount_dir / "files"
        self.mount_files.mkdir(parents=True, mode=0o700)
        self.conf_path = self.mount_dir / "rclone.conf"
        self.mono = 1000.0
        self.wall = 1700000000.0
        self.offline = False
        self.metered = False
        self._write_conf(INITIAL_TOKEN, self.wall + 3600)
        self._write_manifest()
        self.stderr = io.StringIO()
        self.fetcher = dt.DriveThumbnails(
            self.runtime,
            connect=self._connect,
            clock=lambda: self.mono,
            wall_clock=lambda: self.wall,
            is_metered=lambda: self.metered,
        )

    def _connect(self, host, port, timeout):
        if self.offline:
            raise OSError("network unreachable " + host)
        import http.client

        server_port = self.server.server_address[1]
        client_ctx = self.server.client_ctx

        class _LoopbackHTTPS(http.client.HTTPSConnection):
            def connect(self):
                raw = socket.create_connection(("127.0.0.1", server_port), self.timeout)
                self.sock = client_ctx.wrap_socket(raw, server_hostname=host)

        return _LoopbackHTTPS(host, port=port, timeout=timeout)

    def _write_conf(self, access_token, expires_epoch):
        from datetime import datetime, timezone
        expiry = datetime.fromtimestamp(expires_epoch, tz=timezone.utc).isoformat()
        token_json = json.dumps({
            "access_token": access_token,
            "token_type": "Bearer",
            "refresh_token": REFRESH_TOKEN,
            "expiry": expiry,
        })
        text = (
            "[lumen]\n"
            "type = drive\n"
            f"client_id = {CLIENT_ID}\n"
            f"client_secret = {CLIENT_SECRET}\n"
            "scope = drive\n"
            f"token = {token_json}\n"
        )
        self.conf_path.write_text(text, encoding="utf-8")
        self.conf_path.chmod(0o600)
        return self.conf_path.read_bytes()

    def _write_manifest(self, entries=None):
        if entries is None:
            entries = {
                LABEL: {
                    "path": str(self.mount_files),
                    "uri": self.mount_files.as_uri(),
                    "provider": "rclone",
                    "status": "ready",
                }
            }
        (self.runtime / "drive-mounts.json").write_text(
            json.dumps(entries), encoding="utf-8"
        )

    def _call(self, rel_path, **extra):
        req = {
            "service": "drive",
            "op": "thumbnail",
            "account": EMAIL,
            "label": LABEL,
            "relPath": rel_path,
        }
        req.update(extra)
        with contextlib.redirect_stderr(self.stderr):
            return self.fetcher.request(req)

    def _assert_no_secrets_logged(self, *extra_needles):
        log = self.stderr.getvalue()
        for needle in (
            INITIAL_TOKEN,
            REFRESH_TOKEN,
            REFRESHED_TOKEN,
            CLIENT_SECRET,
            EMAIL,
            "googleusercontent.com",
            "synthetic-secret-body-XYZ",
            "unauthorized-XYZ",
            "error-body-XYZ",
            *extra_needles,
        ):
            self.assertNotIn(needle, log, f"Secret/detail leaked in stderr: {needle!r}")

    def test_folder_batching_singleflight_and_size_normalization(self):
        self.server.folders["root"] = [
            {"id": "fld_photos", "name": "Photos", "mimeType": FOLDER_MIME},
        ]
        self.server.folders["fld_photos"] = [
            {
                "id": f"img_{i}",
                "name": f"shot-{i}.jpg",
                "mimeType": "image/jpeg",
                "modifiedTime": "2026-12-30T10:00:00.000Z",
                "size": "123456",
                "hasThumbnail": True,
                "thumbnailLink": f"https://lh3.googleusercontent.com/t/shot-{i}=s220?sz=1",
            }
            for i in range(10)
        ]
        for i in range(10):
            self.server.thumb_routes[
                ("lh3.googleusercontent.com", f"/t/shot-{i}=s256?sz=1")
            ] = {"kind": "ok", "body": TINY_PNG}

        self.server.force_api_delay = 0.08
        results = {}
        errors = []

        def worker(idx):
            try:
                results[idx] = self._call(f"Photos/shot-{idx}.jpg", maxEdge=256)
            except Exception as exc:
                errors.append(exc)

        threads = [threading.Thread(target=worker, args=(i,)) for i in range(10)]
        for t in threads:
            t.start()
        for t in threads:
            t.join(timeout=10)

        self.assertEqual(errors, [])
        self.assertEqual(len(results), 10)
        for i in range(10):
            r = results[i]
            self.assertEqual(r["status"], "ok")
            self.assertEqual(r["kind"], "image")
            self.assertEqual(r["mimeType"], "image/png")
            self.assertEqual(base64.b64decode(r["data"]), TINY_PNG)
        # Exactly 2 metadata calls: root (to resolve Photos) + Photos (singleflight batched!)
        self.assertEqual(self.server.list_calls, 2)
        # Re-requesting hits folder listing cache with ZERO extra metadata calls.
        self.server.force_api_delay = 0.0
        again = self._call("Photos/shot-0.jpg")
        self.assertEqual(again["status"], "ok")
        self.assertEqual(self.server.list_calls, 2)

        # folderThumbnails returns metadata summary without URLs or tokens.
        with contextlib.redirect_stderr(self.stderr):
            folder_reply = self.fetcher.request({
                "service": "drive",
                "op": "folderThumbnails",
                "account": EMAIL,
                "label": LABEL,
                "relPath": "Photos",
            })
        self.assertEqual(folder_reply["status"], "ok")
        self.assertEqual(len(folder_reply["items"]), 10)
        self.assertTrue(folder_reply["items"]["shot-0.jpg"]["hasThumbnail"])
        raw_reply = json.dumps(folder_reply)
        self.assertNotIn("googleusercontent", raw_reply)
        self.assertNotIn("thumbnailLink", raw_reply)
        self.assertNotIn(INITIAL_TOKEN, raw_reply)
        self.assertEqual(self.server.list_calls, 2)
        self._assert_no_secrets_logged("Photos", "shot-0.jpg")

    def test_native_google_docs_url_mapping_and_duplicate_refusal(self):
        self.server.folders["root"] = [
            {
                "id": "doc_1",
                "name": "Q4 Roadmap",
                "mimeType": DOC_MIME,
                "hasThumbnail": True,
                "thumbnailLink": "https://lh3.googleusercontent.com/t/roadmap=s220",
            },
            {
                "id": "dup_1",
                "name": "Notes.txt",
                "mimeType": "text/plain",
                "hasThumbnail": True,
                "thumbnailLink": "https://lh3.googleusercontent.com/t/dup1=s220",
            },
            {
                "id": "dup_2",
                "name": "Notes.txt",
                "mimeType": "text/plain",
                "hasThumbnail": True,
                "thumbnailLink": "https://lh3.googleusercontent.com/t/dup2=s220",
            },
            {
                "id": "slides_dup_1",
                "name": "Pitch",
                "mimeType": SLIDES_MIME,
                "hasThumbnail": True,
                "thumbnailLink": "https://lh3.googleusercontent.com/t/s1=s220",
            },
            {
                "id": "slides_dup_2",
                "name": "Pitch",
                "mimeType": SLIDES_MIME,
                "hasThumbnail": True,
                "thumbnailLink": "https://lh3.googleusercontent.com/t/s2=s220",
            },
            {"id": "dup_fld_1", "name": "Shared", "mimeType": FOLDER_MIME},
            {"id": "dup_fld_2", "name": "Shared", "mimeType": FOLDER_MIME},
            {
                "id": "no_thumb",
                "name": "archive.bin",
                "mimeType": "application/octet-stream",
                "hasThumbnail": False,
            },
        ]
        self.server.thumb_routes[("lh3.googleusercontent.com", "/t/roadmap=s256")] = {
            "kind": "ok",
            "body": TINY_PNG,
        }
        doc = self._call("Q4 Roadmap.url")
        self.assertEqual(doc["status"], "ok")
        self.assertEqual(doc["kind"], "document")
        self.assertEqual(base64.b64decode(doc["data"]), TINY_PNG)

        # Duplicate regular file, duplicate native Doc, duplicate folder -> refuse to guess!
        for path in ("Notes.txt", "Pitch.url", "Shared/file.png"):
            reply = self._call(path)
            self.assertEqual(reply, {"status": "none", "reason": "duplicate"}, path)

        # Only the unambiguous Google Doc thumbnail was downloaded.
        self.assertEqual(len(self.server.thumb_calls), 1)

        # Confirmed hasThumbnail: false -> status "none" (safe to negative-cache)
        absent = self._call("archive.bin")
        self.assertEqual(absent, {"status": "none", "reason": "no_thumbnail"})
        self._assert_no_secrets_logged("Q4 Roadmap", "Notes.txt", "Pitch")

    def test_oauth_refresh_is_read_only_and_handles_401(self):
        original_bytes = self._write_conf(INITIAL_TOKEN, self.wall - 10)
        self.server.valid_tokens = set()  # expired initial token rejected
        self.server.folders["root"] = [
            {
                "id": "f1",
                "name": "photo.png",
                "mimeType": "image/png",
                "hasThumbnail": True,
                "thumbnailLink": "https://lh3.googleusercontent.com/t/p1=s220",
            }
        ]
        self.server.thumb_routes[("lh3.googleusercontent.com", "/t/p1=s256")] = {
            "kind": "ok",
            "body": TINY_PNG,
        }
        reply = self._call("photo.png")
        self.assertEqual(reply["status"], "ok")
        self.assertEqual(self.server.token_calls, 1)
        # rclone.conf MUST never be modified!
        self.assertEqual(self.conf_path.read_bytes(), original_bytes)

        # Simulate server revoking the cached token -> 401 triggers exactly one refresh retry.
        self.server.valid_tokens = set()
        self.server.api_status_queue = [(401, None)]
        self.fetcher.invalidate_accounts()
        # Force a fresh metadata fetch by advancing TTL
        self.mono += dt.FOLDER_CACHE_TTL + 1
        reply2 = self._call("photo.png")
        self.assertEqual(reply2["status"], "ok")
        self.assertEqual(self.server.token_calls, 2)
        self.assertEqual(self.conf_path.read_bytes(), original_bytes)
        self._assert_no_secrets_logged("photo.png")

    def test_rclone_conf_updated_externally_is_picked_up_read_only(self):
        self._write_conf(INITIAL_TOKEN, self.wall - 60)
        # rclone wrote a newer valid token externally before we ask.
        newer = "external-rclone-token-NEW"
        saved = self._write_conf(newer, self.wall + 3600)
        self.server.valid_tokens = {newer}
        self.server.folders["root"] = [
            {
                "id": "f1",
                "name": "pic.jpg",
                "mimeType": "image/jpeg",
                "hasThumbnail": True,
                "thumbnailLink": "https://lh3.googleusercontent.com/t/ext=s220",
            }
        ]
        self.server.thumb_routes[("lh3.googleusercontent.com", "/t/ext=s256")] = {
            "kind": "ok",
            "body": TINY_PNG,
        }
        reply = self._call("pic.jpg")
        self.assertEqual(reply["status"], "ok")
        self.assertEqual(self.server.token_calls, 0)
        self.assertEqual(self.conf_path.read_bytes(), saved)

    def test_circuit_breaker_backoff_429_503_offline_and_recovery(self):
        # 1st failure: 429 with Retry-After: 45 -> backoff >= 45s
        self.server.api_status_queue = [(429, {"Retry-After": "45"})]
        r1 = self._call("a.jpg")
        self.assertEqual(r1["status"], "unavailable")
        self.assertEqual(r1["reason"], "rate_limited")
        self.assertGreaterEqual(r1["retryAfter"], 45)
        calls_after_1 = self.server.list_calls

        # During backoff: fails fast with circuit_open and ZERO network calls!
        r_open = self._call("a.jpg")
        self.assertEqual(r_open["status"], "unavailable")
        self.assertEqual(r_open["reason"], "circuit_open")
        self.assertEqual(self.server.list_calls, calls_after_1)

        # Advance past first backoff, fail with 503 -> 2nd step (120s)
        self.mono += 46
        self.server.api_status_queue = [(503, None)]
        r2 = self._call("a.jpg")
        self.assertEqual(r2["reason"], "server_error")
        self.assertEqual(r2["retryAfter"], 120)

        # Advance past 120s, fail offline -> 3rd step (300s)
        self.mono += 121
        self.offline = True
        r3 = self._call("a.jpg")
        self.assertEqual(r3["reason"], "offline")
        self.assertEqual(r3["retryAfter"], 300)

        # Recover once online and backoff expires
        self.mono += 301
        self.offline = False
        self.server.folders["root"] = [
            {
                "id": "ok1",
                "name": "a.jpg",
                "mimeType": "image/jpeg",
                "hasThumbnail": True,
                "thumbnailLink": "https://lh3.googleusercontent.com/t/a=s220",
            }
        ]
        self.server.thumb_routes[("lh3.googleusercontent.com", "/t/a=s256")] = {
            "kind": "ok",
            "body": TINY_PNG,
        }
        ok = self._call("a.jpg")
        self.assertEqual(ok["status"], "ok")
        self._assert_no_secrets_logged("a.jpg")

    def test_security_allowlist_redirects_auth_oversized_and_html(self):
        self.server.folders["root"] = [
            {
                "id": "http_bad",
                "name": "http.jpg",
                "mimeType": "image/jpeg",
                "hasThumbnail": True,
                "thumbnailLink": "http://lh3.googleusercontent.com/t/http=s220",
            },
            {
                "id": "evil_host",
                "name": "evil.jpg",
                "mimeType": "image/jpeg",
                "hasThumbnail": True,
                "thumbnailLink": "https://evil.example.invalid/t/evil.jpg",
            },
            {
                "id": "evil_redir",
                "name": "redir_evil.jpg",
                "mimeType": "image/jpeg",
                "hasThumbnail": True,
                "thumbnailLink": "https://docs.google.com/thumb/redir_evil",
            },
            {
                "id": "good_redir",
                "name": "redir_ok.jpg",
                "mimeType": "image/jpeg",
                "hasThumbnail": True,
                "thumbnailLink": "https://docs.google.com/thumb/redir_ok",
            },
            {
                "id": "loop_redir",
                "name": "loop.jpg",
                "mimeType": "image/jpeg",
                "hasThumbnail": True,
                "thumbnailLink": "https://docs.google.com/thumb/l1",
            },
            {
                "id": "big_cl",
                "name": "big_cl.jpg",
                "mimeType": "image/jpeg",
                "hasThumbnail": True,
                "thumbnailLink": "https://lh3.googleusercontent.com/t/big_cl=s220",
            },
            {
                "id": "big_stream",
                "name": "big_stream.jpg",
                "mimeType": "image/jpeg",
                "hasThumbnail": True,
                "thumbnailLink": "https://lh3.googleusercontent.com/t/big_stream=s220",
            },
            {
                "id": "html_bad",
                "name": "html.jpg",
                "mimeType": "image/jpeg",
                "hasThumbnail": True,
                "thumbnailLink": "https://lh3.googleusercontent.com/t/html=s220",
            },
        ]
        self.server.thumb_routes[("docs.google.com", "/thumb/redir_evil")] = {
            "kind": "redirect",
            "location": "https://evil.example.invalid/steal",
        }
        self.server.thumb_routes[("docs.google.com", "/thumb/redir_ok")] = {
            "kind": "redirect",
            "location": "https://lh3.googleusercontent.com/t/final=s256",
        }
        self.server.thumb_routes[("lh3.googleusercontent.com", "/t/final=s256")] = {
            "kind": "ok",
            "body": TINY_PNG,
        }
        self.server.thumb_routes[("docs.google.com", "/thumb/l1")] = {
            "kind": "redirect",
            "location": "https://docs.google.com/thumb/l2",
        }
        self.server.thumb_routes[("docs.google.com", "/thumb/l2")] = {
            "kind": "redirect",
            "location": "https://docs.google.com/thumb/l3",
        }
        self.server.thumb_routes[("docs.google.com", "/thumb/l3")] = {
            "kind": "redirect",
            "location": "https://lh3.googleusercontent.com/t/final=s256",
        }
        self.server.thumb_routes[("lh3.googleusercontent.com", "/t/big_cl=s256")] = {
            "kind": "oversized_cl"
        }
        self.server.thumb_routes[("lh3.googleusercontent.com", "/t/big_stream=s256")] = {
            "kind": "oversized_stream"
        }
        self.server.thumb_routes[("lh3.googleusercontent.com", "/t/html=s256")] = {
            "kind": "ok",
            "body": b"<!doctype html><html><body>Sign in</body></html>",
            "content_type": "text/html",
        }

        self.assertEqual(self._call("http.jpg")["reason"], "redirect_refused")
        self.assertEqual(self._call("evil.jpg")["reason"], "redirect_refused")
        self.assertEqual(self._call("redir_evil.jpg")["reason"], "redirect_refused")
        self.assertEqual(self._call("loop.jpg")["reason"], "redirect_refused")
        self.assertEqual(self._call("big_cl.jpg")["reason"], "oversized")
        self.assertEqual(self._call("big_stream.jpg")["reason"], "oversized")
        self.assertEqual(self._call("html.jpg")["reason"], "invalid_image")

        # None of those per-item rejections should trip the account circuit breaker!
        good = self._call("redir_ok.jpg")
        self.assertEqual(good["status"], "ok")

        # Verify Authorization was NEVER sent to evil.example.invalid or googleusercontent.com.
        for host, path, auth in self.server.thumb_calls:
            self.assertNotEqual(host, "evil.example.invalid")
            if host.endswith("googleusercontent.com"):
                self.assertIsNone(auth, f"Authorization leaked to {host}{path}")

        # Path traversal & unmounted account
        for bad in ("../secret", "/etc/passwd", "a//b", "a/./b", ""):
            self.assertEqual(self._call(bad), {"status": "none", "reason": "invalid_path"})

        self._write_manifest({})
        unmounted = self._call("redir_ok.jpg")
        self.assertEqual(unmounted["status"], "unavailable")
        self.assertEqual(unmounted["reason"], "not_mounted")

        # Metered network skips remote fetch cleanly.
        self._write_manifest()
        self.metered = True
        self.assertEqual(self._call("redir_ok.jpg")["reason"], "metered")
        self._assert_no_secrets_logged("evil.jpg", "redir_evil.jpg", "big_cl.jpg")

    def test_expired_cached_link_refreshes_once(self):
        self.server.folders["root"] = [
            {
                "id": "e1",
                "name": "doc.pdf",
                "mimeType": "application/pdf",
                "hasThumbnail": True,
                "thumbnailLink": "https://lh3.googleusercontent.com/t/old=s220",
            }
        ]
        self.server.thumb_routes[("lh3.googleusercontent.com", "/t/old=s256")] = {
            "kind": "error",
            "status": 404,
        }
        self.server.thumb_routes[("lh3.googleusercontent.com", "/t/new=s256")] = {
            "kind": "ok",
            "body": TINY_PNG,
        }
        # Populate folder cache first via folderThumbnails
        with contextlib.redirect_stderr(self.stderr):
            self.fetcher.request({
                "service": "drive",
                "op": "folderThumbnails",
                "account": EMAIL,
                "label": LABEL,
                "relPath": "",
            })
        # Update Drive backend to return fresh link on re-list
        self.server.folders["root"][0]["thumbnailLink"] = "https://lh3.googleusercontent.com/t/new=s220"
        res = self._call("doc.pdf")
        self.assertEqual(res["status"], "ok")
        self.assertEqual(res["kind"], "document")
        self.assertEqual(self.server.list_calls, 2)

    def test_af_unix_socket_roundtrip_and_peer_check(self):
        self.server.folders["root"] = [
            {
                "id": "s1",
                "name": "deck.pptx",
                "mimeType": "application/vnd.openxmlformats-officedocument.presentationml.presentation",
                "hasThumbnail": True,
                "thumbnailLink": "https://lh3.googleusercontent.com/t/deck=s220",
            }
        ]
        self.server.thumb_routes[("lh3.googleusercontent.com", "/t/deck=s256")] = {
            "kind": "ok",
            "body": TINY_PNG,
        }
        import socketserver

        fetcher = self.fetcher

        class MiniHandler(socketserver.StreamRequestHandler):
            def handle(self):
                line = self.rfile.readline(131072)
                reply = fetcher.request(json.loads(line), connection=self.connection)
                self.wfile.write(json.dumps(reply).encode("utf-8") + b"\n")

        sock_path = self.runtime / "library.sock"
        with socketserver.UnixStreamServer(str(sock_path), MiniHandler) as srv:
            thread = threading.Thread(target=srv.handle_request, daemon=True)
            thread.start()
            with socket.socket(socket.AF_UNIX) as cli:
                cli.settimeout(5)
                cli.connect(str(sock_path))
                cli.sendall(
                    json.dumps({
                        "service": "drive",
                        "op": "thumbnail",
                        "account": EMAIL,
                        "label": LABEL,
                        "relPath": "deck.pptx",
                    }).encode("utf-8")
                    + b"\n"
                )
                with cli.makefile() as f:
                    reply = json.loads(f.readline())
            thread.join(timeout=5)
        self.assertEqual(reply["status"], "ok")
        self.assertEqual(reply["kind"], "office")
        self.assertEqual(base64.b64decode(reply["data"]), TINY_PNG)

    def test_packaged_and_stdlib_only(self):
        pkg_text = (ROOT / "login/package").read_text(encoding="utf-8")
        self.assertIn("drive_thumbnails", pkg_text)
        source = (HERE / "drive_thumbnails.py").read_text(encoding="utf-8")
        self.assertNotIn("googleapiclient", source)
        self.assertNotIn("google.oauth2", source)
        # Ensure module imports cleanly with zero third-party deps (gi not required at import time).
        self.assertNotIn("import gi\n", source)
        self.assertNotIn("from gi.", source.split("def _default_is_metered")[0])

    def test_nested_subfolder_with_warm_ancestor_cache(self):
        self.server.folders["root"] = [
            {"id": "fld_photos", "name": "Photos", "mimeType": FOLDER_MIME},
        ]
        self.server.folders["fld_photos"] = [
            {"id": "fld_hol", "name": "Holiday 2026", "mimeType": FOLDER_MIME},
        ]
        self.server.folders["fld_hol"] = [
            {"id": "fld_day1", "name": "Day 1", "mimeType": FOLDER_MIME},
            {
                "id": "b1",
                "name": "beach.jpg",
                "mimeType": "image/jpeg",
                "hasThumbnail": True,
                "thumbnailLink": "https://lh3.googleusercontent.com/t/beach=s220",
            },
        ]
        self.server.folders["fld_day1"] = [
            {
                "id": "s1",
                "name": "sunset.jpg",
                "mimeType": "image/jpeg",
                "hasThumbnail": True,
                "thumbnailLink": "https://lh3.googleusercontent.com/t/sunset=s220",
            },
        ]
        self.server.thumb_routes[("lh3.googleusercontent.com", "/t/beach=s256")] = {
            "kind": "ok",
            "body": TINY_PNG,
        }
        self.server.thumb_routes[("lh3.googleusercontent.com", "/t/sunset=s256")] = {
            "kind": "ok",
            "body": TINY_PNG,
        }
        # Warm ancestor cache for "Photos" first (lists root + Photos = 2 calls).
        with contextlib.redirect_stderr(self.stderr):
            warm = self.fetcher.request({
                "service": "drive",
                "op": "folderThumbnails",
                "account": EMAIL,
                "label": LABEL,
                "relPath": "Photos",
            })
        self.assertEqual(warm["status"], "ok")
        self.assertEqual(self.server.list_calls, 2)

        # Fetch child folder file: MUST list ONLY Holiday 2026 (1 extra call = 3 total).
        beach = self._call("Photos/Holiday 2026/beach.jpg")
        self.assertEqual(beach["status"], "ok")
        self.assertEqual(base64.b64decode(beach["data"]), TINY_PNG)
        self.assertEqual(self.server.list_calls, 3)

        # Fetch grandchild folder file: MUST list ONLY Day 1 (1 extra call = 4 total).
        sunset = self._call("Photos/Holiday 2026/Day 1/sunset.jpg")
        self.assertEqual(sunset["status"], "ok")
        self.assertEqual(base64.b64decode(sunset["data"]), TINY_PNG)
        self.assertEqual(self.server.list_calls, 4)

    def test_log_lines_match_online_accounts_filter(self):
        log_re = re.compile(r"Online Accounts [a-z]+ [\w .,:'-]{1,160}")
        source = (HERE / "drive_thumbnails.py").read_text(encoding="utf-8")
        reasons = re.findall(r'_log\("([^"]+)"', source)
        self.assertGreaterEqual(len(reasons), 8)
        for reason in reasons:
            line = f"Online Accounts drive {reason} TimeoutError"
            self.assertTrue(log_re.fullmatch(line), line)


if __name__ == "__main__":
    unittest.main()
