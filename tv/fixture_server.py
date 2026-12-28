#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Local loopback HTTP fixture & chaos stream server for Lumen Watch tests.

Serves static seeded fixtures from `<root_dir>` on `127.0.0.1:<port>` plus
deterministic chaos HLS endpoints (strictly local, zero outbound network):
  - `/chaos/valid/index.m3u8` + `/chaos/valid/seg<N>.ts`: live HLS playlist
    (no `#EXT-X-ENDLIST`) backed by real local MPEG-TS fixture segments.
  - `/chaos/midstall/index.m3u8` + `/chaos/midstall/stall.ts`: live HLS
    playlist whose `.ts` segment sends partial MPEG-TS bytes and stalls mid-body.
  - `/chaos/hang/...`: accepts the TCP connection/request and never responds.
  - `/chaos/notfound/...`: returns HTTP 404 Not Found immediately.
  - `/chaos/drop/live.ts`: a live stream that hangs up after a few seconds, every time.
  - `/chaos/once/<name>.ts`: the same, and gone (404) from the second request on.
  - `/chaos/freeze/live.ts`: a few seconds of a live stream, then silence with the line open.
  - `/chaos/forbidden/...` and `/chaos/page/...`: HTTP 403, and a web page where a stream should be.
  - `/chaos/list/...`: lists of channels that are empty, endless, or name what they should not.
  - `/chaos/count/...`: counts requests, and `/chaos/counted` says how many there were.
  - `/chaos/gaps/index.m3u8`: one real segment and two thousand that are missing.
"""
from __future__ import annotations

from http import HTTPStatus
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
import os
from pathlib import Path
import signal
import socket
import sys
import threading
import time


STOP_EVENT = threading.Event()
SEEN_ONCE: set[str] = set()
COUNTED: list[str] = []


class WatchFixtureServer(ThreadingHTTPServer):
    allow_reuse_address = True
    daemon_threads = True


class WatchFixtureHandler(SimpleHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt: str, *args) -> None:
        sys.stderr.write(f"[fixture-http] {self.address_string()} - {fmt % args}\n")
        sys.stderr.flush()

    def _clean_path(self) -> str:
        raw = self.path.split("?", 1)[0].split("#", 1)[0]
        return raw

    def _load_demo_ts_bytes(self) -> bytes:
        root = Path(self.directory)
        candidates = [
            root / "streams/public/seg0.ts",
            root / "streams/public/seg1.ts",
            root / "streams/news.ts",
        ]
        for cand in candidates:
            if cand.is_file():
                data = cand.read_bytes()
                if data:
                    return data
        # Minimal 188-byte MPEG-TS null packet fallback if fixtures missing
        return (b"\x47\x1f\xff\x10" + b"\xff" * 184) * 32

    def _load_demo_seg_bytes(self, index: int) -> bytes:
        root = Path(self.directory)
        seg = root / f"streams/public/seg{index % 3}.ts"
        if seg.is_file():
            return seg.read_bytes()
        return self._load_demo_ts_bytes()

    def _send_bytes(self, status: int, content_type: str, body: bytes) -> None:
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("Connection", "close")
        self.end_headers()
        if self.command != "HEAD" and body:
            self.wfile.write(body)
            self.wfile.flush()
        self.close_connection = True

    def _handle_chaos(self, path: str) -> bool:
        if not path.startswith("/chaos/"):
            return False

        # 1. Accept TCP + request and never send any HTTP response bytes.
        if path.startswith("/chaos/hang/"):
            self.close_connection = True
            deadline = time.monotonic() + 25.0
            while not STOP_EVENT.is_set() and time.monotonic() < deadline:
                time.sleep(0.1)
            return True

        # 2. Immediate 404 Not Found.
        if path.startswith("/chaos/notfound/"):
            self._send_bytes(HTTPStatus.NOT_FOUND, "text/plain; charset=utf-8", b"Not Found")
            return True

        if path.startswith("/chaos/forbidden/"):
            self._send_bytes(HTTPStatus.FORBIDDEN, "text/plain; charset=utf-8", b"Forbidden")
            return True

        if path.startswith("/chaos/page/"):
            self._send_bytes(HTTPStatus.OK, "text/html; charset=utf-8",
                             b"<!DOCTYPE html><html><head><title>Gone</title></head><body><p>This channel moved.</p></body></html>")
            return True

        if path.startswith("/chaos/count/"):
            COUNTED.append(path)
            self._send_bytes(HTTPStatus.NOT_FOUND, "text/plain; charset=utf-8", b"Not Found")
            return True
        if path == "/chaos/counted":
            self._send_bytes(HTTPStatus.OK, "text/plain; charset=utf-8", str(len(COUNTED)).encode())
            return True

        lists = {
            "empty": "#EXTM3U\n",
            "hostile": '#EXTM3U url-tvg="file:///etc/hostname"\n'
                       '#EXTINF:-1 tvg-logo="file:///etc/passwd",Local file\nfile:///etc/passwd\n'
                       '#EXTINF:-1,Share\nsmb://10.0.0.1/secret\n'
                       '#EXTINF:-1 tvg-logo="file:///etc/passwd",Real\n'
                       'http://127.0.0.1:18923/chaos/valid/index.m3u8|user-agent=Set%0d%0aTop-Box:%201\n',
            "ranges": '#EXTM3U url-tvg="http://127.0.0.1:18923/chaos/count/[1-200].xml"\n'
                      '#EXTINF:-1,Real\nhttp://127.0.0.1:18923/chaos/valid/index.m3u8\n',
        }
        name = path.removeprefix("/chaos/list/").removesuffix(".m3u")
        if name in lists:
            self._send_bytes(HTTPStatus.OK, "audio/x-mpegurl", lists[name].encode())
            return True
        if name in ("endless", "redirect"):
            self.send_response(HTTPStatus.OK if name == "endless" else HTTPStatus.FOUND)
            if name == "redirect":
                self.send_header("Location", "file:///etc/passwd")
            self.send_header("Connection", "close")
            self.end_headers()
            self.close_connection = True
            while name == "endless" and self.command != "HEAD" and not STOP_EVENT.is_set():
                self.wfile.write(b"#EXTINF:-1,Another\nhttp://127.0.0.1/more\n" * 20000)
            return True

        if path == "/chaos/gaps/index.m3u8":
            playlist = "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-PLAYLIST-TYPE:VOD\n#EXT-X-TARGETDURATION:2\n#EXTINF:1.5,\n/chaos/valid/seg0.ts\n"
            playlist += "".join(f"#EXTINF:1.5,\n/chaos/notfound/a-segment-that-never-arrived-{i}.ts\n" for i in range(2000))
            self._send_bytes(HTTPStatus.OK, "application/vnd.apple.mpegurl", (playlist + "#EXT-X-ENDLIST\n").encode())
            return True

        if path in ("/chaos/drop/live.ts", "/chaos/freeze/live.ts") or path.startswith("/chaos/once/"):
            if path.startswith("/chaos/once/"):
                if path in SEEN_ONCE:
                    self._send_bytes(HTTPStatus.NOT_FOUND, "text/plain; charset=utf-8", b"Not Found")
                    return True
                if self.command != "HEAD":
                    SEEN_ONCE.add(path)
            self.send_response(HTTPStatus.OK)
            self.send_header("Content-Type", "video/mp2t")
            self.send_header("Connection", "close")
            self.end_headers()
            self.close_connection = True
            if self.command != "HEAD":
                self.wfile.write(self._load_demo_seg_bytes(0))
                self.wfile.flush()
                deadline = time.monotonic() + (25.0 if "freeze" in path else 0.0)
                while not STOP_EVENT.is_set() and time.monotonic() < deadline:
                    time.sleep(0.1)
            return True

        # 3. Live HLS playlist whose media segment stalls mid-transfer.
        if path == "/chaos/midstall/index.m3u8":
            playlist = (
                "#EXTM3U\n"
                "#EXT-X-VERSION:3\n"
                "#EXT-X-TARGETDURATION:2\n"
                "#EXT-X-MEDIA-SEQUENCE:100\n"
                "#EXTINF:2.0,\n"
                "stall.ts\n"
            ).encode("utf-8")
            self._send_bytes(HTTPStatus.OK, "application/vnd.apple.mpegurl", playlist)
            return True

        if path == "/chaos/midstall/stall.ts":
            chunk = self._load_demo_ts_bytes()[:4096]
            self.send_response(HTTPStatus.OK)
            self.send_header("Content-Type", "video/mp2t")
            self.send_header("Content-Length", str(len(chunk) + 1048576))
            self.send_header("Cache-Control", "no-store")
            self.send_header("Connection", "close")
            self.end_headers()
            self.close_connection = True
            if self.command != "HEAD":
                try:
                    self.wfile.write(chunk)
                    self.wfile.flush()
                    deadline = time.monotonic() + 25.0
                    while not STOP_EVENT.is_set() and time.monotonic() < deadline:
                        time.sleep(0.1)
                except (BrokenPipeError, ConnectionResetError, OSError):
                    pass
            return True

        # 4. Valid live HLS stream (sliding sequence, no #EXT-X-ENDLIST).
        if path == "/chaos/valid/index.m3u8":
            seq = int(time.monotonic() * 2.0) % 10000
            playlist = (
                "#EXTM3U\n"
                "#EXT-X-VERSION:3\n"
                "#EXT-X-TARGETDURATION:2\n"
                f"#EXT-X-MEDIA-SEQUENCE:{seq}\n"
                "#EXTINF:1.5,\n"
                "seg0.ts\n"
                "#EXTINF:1.5,\n"
                "seg1.ts\n"
                "#EXTINF:1.5,\n"
                "seg2.ts\n"
            ).encode("utf-8")
            self._send_bytes(HTTPStatus.OK, "application/vnd.apple.mpegurl", playlist)
            return True

        if path.startswith("/chaos/valid/seg") and path.endswith(".ts"):
            stem = Path(path).stem  # seg0, seg1, seg2
            digits = "".join(ch for ch in stem if ch.isdigit())
            idx = int(digits) if digits else 0
            body = self._load_demo_seg_bytes(idx)
            self._send_bytes(HTTPStatus.OK, "video/mp2t", body)
            return True

        self._send_bytes(HTTPStatus.NOT_FOUND, "text/plain; charset=utf-8", b"Not Found")
        return True

    def do_GET(self) -> None:
        try:
            if self._handle_chaos(self._clean_path()):
                return
            super().do_GET()
        except (BrokenPipeError, ConnectionResetError, socket.timeout, OSError):
            self.close_connection = True

    def do_HEAD(self) -> None:
        try:
            if self._handle_chaos(self._clean_path()):
                return
            super().do_HEAD()
        except (BrokenPipeError, ConnectionResetError, socket.timeout, OSError):
            self.close_connection = True


def main() -> int:
    if len(sys.argv) < 3:
        sys.stderr.write("Usage: fixture_server.py <directory> <port> [bind_host]\n")
        return 2
    root_dir = os.path.abspath(sys.argv[1])
    port = int(sys.argv[2])
    host = sys.argv[3] if len(sys.argv) >= 4 else "127.0.0.1"

    def _handler(*args, **kwargs):
        return WatchFixtureHandler(*args, directory=root_dir, **kwargs)

    httpd = WatchFixtureServer((host, port), _handler)

    def _stop(_signum, _frame):
        STOP_EVENT.set()
        threading.Thread(target=httpd.shutdown, daemon=True).start()

    signal.signal(signal.SIGTERM, _stop)
    signal.signal(signal.SIGINT, _stop)

    try:
        httpd.serve_forever(poll_interval=0.1)
    finally:
        STOP_EVENT.set()
        httpd.server_close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
