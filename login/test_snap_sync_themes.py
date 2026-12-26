# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit tests for login/snap-sync-themes."""
from __future__ import annotations

from http.server import BaseHTTPRequestHandler
import importlib.machinery
import importlib.util
import json
import os
from pathlib import Path
import socketserver
import stat
import tempfile
import threading
import unittest

SCRIPT_PATH = Path(__file__).resolve().parent / "snap-sync-themes"


def _load_module():
    loader = importlib.machinery.SourceFileLoader("snap_sync_themes", str(SCRIPT_PATH))
    spec = importlib.util.spec_from_loader("snap_sync_themes", loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod


class _MockSnapd:
    def __init__(self, socket_path: Path, state: dict):
        self.state = state
        self.requests: list[str] = []
        outer = self

        class Handler(BaseHTTPRequestHandler):
            def do_GET(self):  # noqa: N802
                outer.requests.append(self.path)
                if self.path == "/v2/changes?select=in-progress":
                    changes = outer.state["changes_seq"].pop(0) if outer.state["changes_seq"] else []
                    body = {"type": "sync", "status-code": 200, "result": changes}
                elif self.path == "/v2/snaps":
                    body = {"type": "sync", "status-code": 200, "result": outer.state["snaps"]}
                elif self.path == "/v2/connections?select=all":
                    body = {"type": "sync", "status-code": 200, "result": outer.state["connections"]}
                else:
                    self.send_response(404)
                    self.end_headers()
                    return
                raw = json.dumps(body).encode("utf-8")
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(raw)))
                self.end_headers()
                self.wfile.write(raw)

            def log_message(self, format, *args):  # noqa: A002
                return

        self.server = socketserver.UnixStreamServer(str(socket_path), Handler)
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)

    def __enter__(self):
        self.thread.start()
        return self

    def __exit__(self, *args):
        self.server.shutdown()
        self.server.server_close()


class SnapSyncThemesTests(unittest.TestCase):
    def setUp(self):
        self.mod = _load_module()
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.sock = self.root / "snapd.socket"
        self.snap_file = self.root / "lumenstep-themes.snap"
        self.snap_file.write_bytes(b"fake-snap")
        self.src_hash = self.root / "src.sha256"
        self.src_hash.write_text("abc123\n", encoding="utf-8")
        self.state_hash = self.root / "state.sha256"
        self.lock = self.root / "sync.lock"
        self.log = self.root / "calls.log"
        self.fake_snap = self.root / "snap"
        self.fake_snap.write_text(
            f"#!/bin/sh\necho \"$*\" >> {self.log}\n",
            encoding="utf-8",
        )
        self.fake_snap.chmod(stat.S_IRWXU)

    def _calls(self) -> list[str]:
        if not self.log.exists():
            return []
        return self.log.read_text(encoding="utf-8").splitlines()

    def test_missing_socket_is_noop(self):
        rc = self.mod.sync(
            socket_path=self.sock,
            snap_bin=str(self.fake_snap),
            snap_file=self.snap_file,
            source_hash_file=self.src_hash,
            state_hash_file=self.state_hash,
            lock_path=self.lock,
        )
        self.assertEqual(rc, 0)
        self.assertEqual(self._calls(), [])

    def test_missing_bare_is_noop(self):
        state = {
            "changes_seq": [],
            "snaps": [{"name": "chromium"}],
            "connections": {"plugs": [], "undesired": []},
        }
        with _MockSnapd(self.sock, state):
            rc = self.mod.sync(
                socket_path=self.sock,
                snap_bin=str(self.fake_snap),
                snap_file=self.snap_file,
                source_hash_file=self.src_hash,
                state_hash_file=self.state_hash,
                lock_path=self.lock,
                poll=0.01,
            )
        self.assertEqual(rc, 0)
        self.assertEqual(self._calls(), [])

    def test_waits_for_idle_installs_and_connects_chromium(self):
        state = {
            "changes_seq": [[{"id": "1", "status": "Doing"}], []],
            "snaps": [{"name": "bare"}, {"name": "chromium"}],
            "connections": {
                "plugs": [
                    {
                        "snap": "chromium",
                        "plug": "gtk-3-themes",
                        "interface": "content",
                        "attrs": {"content": "gtk-3-themes"},
                        "connections": [{"snap": "gtk-common-themes", "slot": "gtk-3-themes"}],
                    },
                    {
                        "snap": "chromium",
                        "plug": "icon-themes",
                        "interface": "content",
                        "attrs": {"content": "icon-themes"},
                        "connections": [{"snap": "gtk-common-themes", "slot": "icon-themes"}],
                    },
                    {
                        "snap": "chromium",
                        "plug": "sound-themes",
                        "interface": "content",
                        "attrs": {"content": "sound-themes"},
                        "connections": [{"snap": "gtk-common-themes", "slot": "sound-themes"}],
                    },
                ],
                "undesired": [],
            },
        }
        with _MockSnapd(self.sock, state) as snapd:
            rc = self.mod.sync(
                socket_path=self.sock,
                snap_bin=str(self.fake_snap),
                snap_file=self.snap_file,
                source_hash_file=self.src_hash,
                state_hash_file=self.state_hash,
                lock_path=self.lock,
                poll=0.01,
            )
        self.assertEqual(rc, 0)
        self.assertGreaterEqual(snapd.requests.count("/v2/changes?select=in-progress"), 2)
        self.assertEqual(
            self._calls(),
            [
                f"install --dangerous {self.snap_file}",
                "connect chromium:gtk-3-themes lumenstep-themes:gtk-3-themes",
                "connect chromium:icon-themes lumenstep-themes:icon-themes",
            ],
        )
        self.assertEqual(self.state_hash.read_text(encoding="utf-8").strip(), "abc123")

    def test_idempotent_and_respects_undesired_disconnects(self):
        self.state_hash.write_text("abc123\n", encoding="utf-8")
        state = {
            "changes_seq": [],
            "snaps": [{"name": "bare"}, {"name": "lumenstep-themes"}, {"name": "chromium"}, {"name": "firefox"}],
            "connections": {
                "plugs": [
                    {
                        "snap": "chromium",
                        "plug": "gtk-3-themes",
                        "interface": "content",
                        "connections": [{"snap": "lumenstep-themes", "slot": "gtk-3-themes"}],
                    },
                    {
                        "snap": "chromium",
                        "plug": "icon-themes",
                        "interface": "content",
                        "connections": [{"snap": "lumenstep-themes", "slot": "icon-themes"}],
                    },
                    {
                        "snap": "firefox",
                        "plug": "gtk-3-themes",
                        "interface": "content",
                        "connections": [],
                    },
                    {
                        "snap": "firefox",
                        "plug": "custom-icons",
                        "interface": "content",
                        "attrs": {"content": "icon-themes"},
                        "connections": [],
                    },
                ],
                "undesired": [
                    {
                        "plug": {"snap": "firefox", "plug": "gtk-3-themes"},
                        "slot": {"snap": "lumenstep-themes", "slot": "gtk-3-themes"},
                    }
                ],
            },
        }
        with _MockSnapd(self.sock, state):
            rc = self.mod.sync(
                socket_path=self.sock,
                snap_bin=str(self.fake_snap),
                snap_file=self.snap_file,
                source_hash_file=self.src_hash,
                state_hash_file=self.state_hash,
                lock_path=self.lock,
                poll=0.01,
            )
        self.assertEqual(rc, 0)
        self.assertEqual(
            self._calls(),
            ["connect firefox:custom-icons lumenstep-themes:icon-themes"],
        )


if __name__ == "__main__":
    unittest.main()
