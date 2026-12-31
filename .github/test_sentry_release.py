# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit and loopback HTTP tests for .github/sentry_release.py."""

from __future__ import annotations

from contextlib import contextmanager, redirect_stderr, redirect_stdout
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import importlib.util
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import unittest
from unittest.mock import patch

_THIS_DIR = Path(__file__).resolve().parent
_REPO_ROOT = _THIS_DIR.parent

if str(_THIS_DIR) not in sys.path:
    sys.path.insert(0, str(_THIS_DIR))
import sentry_release  # noqa: E402


def _load_crash_reports():
    spec = importlib.util.spec_from_file_location(
        "lumen_crash_reports_for_test",
        _REPO_ROOT / "desktop" / "crash_reports.py",
    )
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def _git(repo_dir: Path, *args: str, env_extra: dict[str, str] | None = None) -> str:
    env = {
        "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
        "HOME": str(repo_dir),
        "GIT_CONFIG_NOSYSTEM": "1",
        "GIT_CONFIG_GLOBAL": os.devnull,
        "GIT_AUTHOR_NAME": "Ada Lovelace",
        "GIT_AUTHOR_EMAIL": "ada@lumenstep.org",
        "GIT_COMMITTER_NAME": "Ada Lovelace",
        "GIT_COMMITTER_EMAIL": "ada@lumenstep.org",
    }
    if env_extra:
        env.update(env_extra)
    res = subprocess.run(
        [
            "git",
            "-c",
            "user.name=Ada Lovelace",
            "-c",
            "user.email=ada@lumenstep.org",
            "-c",
            "commit.gpgsign=false",
            "-c",
            "tag.gpgsign=false",
            *args,
        ],
        cwd=repo_dir,
        env=env,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        encoding="utf-8",
        check=True,
    )
    return res.stdout.strip()


@contextmanager
def _loopback_server(responder):
    """Run a disposable 127.0.0.1 HTTP server recording every request."""
    recorded: list[dict] = []

    class Handler(BaseHTTPRequestHandler):
        def do_POST(self):
            self._handle("POST")

        def do_GET(self):
            self._handle("GET")

        def _handle(self, method: str):
            length = int(self.headers.get("Content-Length", "0") or "0")
            raw_body = self.rfile.read(length) if length > 0 else b""
            parsed_json = None
            if raw_body:
                try:
                    parsed_json = json.loads(raw_body.decode("utf-8"))
                except ValueError:
                    parsed_json = None
            entry = {
                "method": method,
                "path": self.path,
                "headers": {k.lower(): v for k, v in self.headers.items()},
                "raw_body": raw_body,
                "json": parsed_json,
            }
            recorded.append(entry)
            status, resp_headers, resp_body = responder(entry, len(recorded))
            self.send_response(status)
            for k, v in resp_headers.items():
                self.send_header(k, v)
            self.send_header("Content-Length", str(len(resp_body)))
            self.end_headers()
            if resp_body:
                self.wfile.write(resp_body)

        def log_message(self, fmt, *args):
            return

    server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    port = server.server_address[1]
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        yield f"http://127.0.0.1:{port}", recorded
    finally:
        server.shutdown()
        server.server_close()
        thread.join(timeout=5)


class SentryReleaseTests(unittest.TestCase):
    def test_tag_normalization_matches_crash_reports_release_version(self):
        self.assertEqual(sentry_release.normalize_version("v26.04.1-3"), "26.04.1-3")
        self.assertEqual(sentry_release.normalize_version("26.04.1-3"), "26.04.1-3")
        self.assertEqual(sentry_release.normalize_version("refs/tags/v26.04.1-3"), "26.04.1-3")

        crash_reports = _load_crash_reports()
        repo_version = (_REPO_ROOT / "login" / "version").read_text(encoding="utf-8").strip()
        clean_env = {
            k: v
            for k, v in os.environ.items()
            if k not in ("LUMEN_SESSION_VERSION", "SENTRY_RELEASE")
        }
        with patch.dict(os.environ, clean_env, clear=True):
            with patch.object(crash_reports, "INSTALLED_VERSION_FILE", Path("/nonexistent/version")):
                with patch.object(crash_reports, "CONTAINER_VERSION_FILE", Path("/nonexistent/work-version")):
                    expected_release = crash_reports.release_version()

        self.assertEqual(expected_release, repo_version)
        self.assertEqual(sentry_release.normalize_version(f"v{repo_version}"), expected_release)
        self.assertEqual(
            sentry_release.resolve_release_version(f"v{repo_version}", repo_dir=_REPO_ROOT),
            expected_release,
        )

        with self.assertRaisesRegex(sentry_release.SentryReleaseError, "does not match"):
            sentry_release.resolve_release_version("v99.99.0-1", repo_dir=_REPO_ROOT)

        self.assertEqual(
            sentry_release.resolve_release_version(
                "v99.99.0-1", repo_dir=_REPO_ROOT, allow_version_mismatch=True
            ),
            "99.99.0-1",
        )

        for invalid in ("", "v", "not-a-version", "../26.04.1-3", "v26.04.1-3/extra", "v26.04 1"):
            with self.assertRaises(sentry_release.SentryReleaseError):
                sentry_release.normalize_version(invalid)

    def test_missing_or_empty_sentry_auth_token_exits_zero(self):
        for env_override in ({}, {"SENTRY_AUTH_TOKEN": ""}, {"SENTRY_AUTH_TOKEN": "   "}):
            clean_env = {k: v for k, v in os.environ.items() if k != "SENTRY_AUTH_TOKEN"}
            clean_env.update(env_override)
            out = io.StringIO()
            err = io.StringIO()
            with patch.dict(os.environ, clean_env, clear=True):
                with redirect_stdout(out), redirect_stderr(err):
                    rc = sentry_release.main(["--tag", "v26.04.1-3"])
            self.assertEqual(rc, 0)
            self.assertEqual(
                out.getvalue().strip(),
                "Skipping Sentry release registration: SENTRY_AUTH_TOKEN is not set.",
            )
            self.assertEqual(err.getvalue(), "")

    def test_non_https_remote_url_rejected_and_loopback_allowed(self):
        self.assertEqual(sentry_release.validate_api_url("https://sentry.io/"), "https://sentry.io")
        self.assertEqual(
            sentry_release.validate_api_url("https://us.sentry.io"),
            "https://us.sentry.io",
        )
        self.assertEqual(
            sentry_release.validate_api_url("http://127.0.0.1:8123/"),
            "http://127.0.0.1:8123",
        )
        self.assertEqual(
            sentry_release.validate_api_url("http://localhost:9000"),
            "http://localhost:9000",
        )
        self.assertEqual(
            sentry_release.validate_api_url("http://[::1]:9000"),
            "http://[::1]:9000",
        )

        for bad_url in (
            "http://sentry.io",
            "http://ingest.us.sentry.io:8080",
            "http://127.0.0.1.evil.invalid",
            "http://192.168.1.50:8000",
            "ftp://sentry.io",
            "file:///etc/passwd",
            "https://token@sentry.io",
            "https://sentry.io?leak=1",
            "https://sentry.io#frag",
            "",
        ):
            with self.assertRaises(sentry_release.SentryReleaseError, msg=bad_url):
                sentry_release.validate_api_url(bad_url)

        out = io.StringIO()
        err = io.StringIO()
        with patch.dict(
            os.environ,
            {"SENTRY_AUTH_TOKEN": "sntrys_test_token", "SENTRY_API_URL": "http://sentry.io"},
            clear=False,
        ):
            with redirect_stdout(out), redirect_stderr(err):
                rc = sentry_release.main(["--tag", "v26.04.1-3", "--allow-version-mismatch"])
        self.assertEqual(rc, 1)
        self.assertIn("https://", err.getvalue())
        self.assertNotIn("sntrys_test_token", err.getvalue())

    def test_redirect_refused_without_following_location(self):
        for status_code in (301, 302, 307, 308):
            target_holder: dict[str, str] = {}

            def responder(req, _idx):
                if req["path"] == "/redirected":
                    return 200, {"Content-Type": "application/json"}, b"{}"
                return (
                    status_code,
                    {"Location": f"{target_holder['base']}/redirected"},
                    b"",
                )

            with _loopback_server(responder) as (base_url, recorded):
                target_holder["base"] = base_url
                with self.assertRaisesRegex(sentry_release.SentryReleaseError, "redirect"):
                    sentry_release.publish_sentry_release(
                        api_url=base_url,
                        token="secret-bearer-token",
                        org="lumenstep",
                        projects=["lumenstep-shell", "lumenstep-native"],
                        version="26.04.1-3",
                        git_metadata={"commits": [], "refs": []},
                        log=lambda *_a, **_kw: None,
                    )
                self.assertEqual(len(recorded), 1)
                self.assertEqual(recorded[0]["path"], "/api/0/organizations/lumenstep/releases/")

    def test_disposable_git_repo_two_tags_commits_refs_and_deploy(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp)
            _git(repo, "init")
            (repo / "login").mkdir()

            (repo / "login" / "version").write_text("26.04.1-2\n", encoding="utf-8")
            _git(repo, "add", "login/version")
            _git(
                repo,
                "commit",
                "-m",
                "Release LumenStep 26.04.1-2",
                env_extra={
                    "GIT_AUTHOR_DATE": "2026-12-20T10:00:00Z",
                    "GIT_COMMITTER_DATE": "2026-12-20T10:00:00Z",
                },
            )
            c1_sha = _git(repo, "rev-parse", "HEAD")
            _git(repo, "tag", "-a", "v26.04.1-2", "-m", "LumenStep v26.04.1-2")

            (repo / "notes.txt").write_text("first change\n", encoding="utf-8")
            _git(repo, "add", "notes.txt")
            _git(
                repo,
                "commit",
                "-m",
                "Scrub crash reports before queuing\n\nDetailed body line that should not appear in subject.",
                env_extra={
                    "GIT_AUTHOR_NAME": "Grace Hopper",
                    "GIT_AUTHOR_EMAIL": "grace@lumenstep.org",
                    "GIT_AUTHOR_DATE": "2026-12-25T10:30:00-05:00",
                    "GIT_COMMITTER_DATE": "2026-12-25T10:30:00-05:00",
                },
            )
            c2_sha = _git(repo, "rev-parse", "HEAD")

            (repo / "login" / "version").write_text("26.04.1-3\n", encoding="utf-8")
            _git(repo, "add", "login/version")
            _git(
                repo,
                "commit",
                "-m",
                "Bump version to 26.04.1-3",
                env_extra={
                    "GIT_AUTHOR_DATE": "2026-12-30T18:45:10+00:00",
                    "GIT_COMMITTER_DATE": "2026-12-30T18:45:10+00:00",
                },
            )
            c3_sha = _git(repo, "rev-parse", "HEAD")
            _git(repo, "tag", "-a", "v26.04.1-3", "-m", "LumenStep v26.04.1-3")

            def responder(req, _idx):
                return 201, {"Content-Type": "application/json"}, b'{"status":"ok"}'

            with _loopback_server(responder) as (base_url, recorded):
                out = io.StringIO()
                err = io.StringIO()
                env = {
                    "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
                    "SENTRY_AUTH_TOKEN": "sntrys_loopback_secret",
                    "SENTRY_API_URL": base_url,
                    "SENTRY_ORG": "lumenstep",
                    "SENTRY_PROJECTS": "lumenstep-shell,lumenstep-native",
                    "GITHUB_REPOSITORY": "NickHirras/lumenstep-desktop",
                }
                with patch.dict(os.environ, env, clear=True):
                    with redirect_stdout(out), redirect_stderr(err):
                        rc = sentry_release.main(
                            ["--tag", "v26.04.1-3", "--repo-dir", str(repo)]
                        )

                self.assertEqual(rc, 0, err.getvalue())
                self.assertEqual(err.getvalue(), "")
                self.assertNotIn("sntrys_loopback_secret", out.getvalue())
                self.assertEqual(len(recorded), 2)

                rel_req = recorded[0]
                self.assertEqual(rel_req["method"], "POST")
                self.assertEqual(rel_req["path"], "/api/0/organizations/lumenstep/releases/")
                self.assertEqual(
                    rel_req["headers"]["authorization"],
                    "Bearer sntrys_loopback_secret",
                )
                rel_body = rel_req["json"]
                self.assertEqual(rel_body["version"], "26.04.1-3")
                self.assertEqual(
                    rel_body["projects"],
                    ["lumenstep-shell", "lumenstep-native"],
                )
                self.assertRegex(
                    rel_body["dateReleased"],
                    r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$",
                )
                self.assertEqual(
                    rel_body["refs"],
                    [
                        {
                            "repository": "NickHirras/lumenstep-desktop",
                            "commit": c3_sha,
                            "previousCommit": c1_sha,
                        }
                    ],
                )
                self.assertEqual(
                    rel_body["commits"],
                    [
                        {
                            "id": c3_sha,
                            "message": "Bump version to 26.04.1-3",
                            "author_name": "Ada Lovelace",
                            "author_email": "ada@lumenstep.org",
                            "timestamp": "2026-12-30T18:45:10Z",
                        },
                        {
                            "id": c2_sha,
                            "message": "Scrub crash reports before queuing",
                            "author_name": "Grace Hopper",
                            "author_email": "grace@lumenstep.org",
                            "timestamp": "2026-12-25T10:30:00-05:00",
                        },
                    ],
                )

                dep_req = recorded[1]
                self.assertEqual(dep_req["method"], "POST")
                self.assertEqual(
                    dep_req["path"],
                    "/api/0/organizations/lumenstep/releases/26.04.1-3/deploys/",
                )
                self.assertEqual(
                    dep_req["headers"]["authorization"],
                    "Bearer sntrys_loopback_secret",
                )
                self.assertEqual(
                    dep_req["json"],
                    {
                        "environment": "installed",
                        "name": "LumenStep 26.04.1-3",
                    },
                )

    def test_automatic_fallback_retry_without_refs_on_400_missing_repository(self):
        commits = [
            {
                "id": "a" * 40,
                "message": "Fix crash report scrubbing",
                "author_name": "Ada Lovelace",
                "author_email": "ada@lumenstep.org",
                "timestamp": "2026-12-31T00:00:00+00:00",
            }
        ]
        git_meta = {
            "head_sha": "a" * 40,
            "previous_tag": "v26.04.1-2",
            "previous_sha": "b" * 40,
            "commits": commits,
            "refs": [
                {
                    "repository": "NickHirras/lumenstep-desktop",
                    "commit": "a" * 40,
                    "previousCommit": "b" * 40,
                }
            ],
        }

        def responder(req, _idx):
            if req["path"].endswith("/releases/"):
                if "refs" in (req["json"] or {}):
                    err_payload = {
                        "refs": [
                            {
                                "repository": [
                                    "Invalid repository names: NickHirras/lumenstep-desktop"
                                ]
                            }
                        ]
                    }
                    return (
                        400,
                        {"Content-Type": "application/json"},
                        json.dumps(err_payload).encode("utf-8"),
                    )
                return 208, {"Content-Type": "application/json"}, b'{"version":"26.04.1-3"}'
            if req["path"].endswith("/deploys/"):
                return 201, {"Content-Type": "application/json"}, b'{"environment":"installed"}'
            return 404, {"Content-Type": "text/plain"}, b"not found"

        logs: list[str] = []
        with _loopback_server(responder) as (base_url, recorded):
            result = sentry_release.publish_sentry_release(
                api_url=base_url,
                token="tok-123",
                org="lumenstep",
                projects=["lumenstep-shell", "lumenstep-native"],
                version="26.04.1-3",
                git_metadata=git_meta,
                date_released="2026-12-31T06:00:00Z",
                log=logs.append,
            )

        self.assertFalse(result["used_refs"])
        self.assertEqual(len(recorded), 3)
        self.assertIn("refs", recorded[0]["json"])
        self.assertNotIn("refs", recorded[1]["json"])
        self.assertEqual(recorded[1]["json"]["commits"], commits)
        self.assertEqual(recorded[1]["json"]["version"], "26.04.1-3")
        self.assertEqual(recorded[2]["json"], {"environment": "installed", "name": "LumenStep 26.04.1-3"})

    def test_unrelated_400_does_not_retry(self):
        git_meta = {
            "commits": [],
            "refs": [{"repository": "NickHirras/lumenstep-desktop", "commit": "a" * 40, "previousCommit": None}],
        }

        def responder(_req, _idx):
            return (
                400,
                {"Content-Type": "application/json"},
                b'{"projects":["Invalid project slug"]}',
            )

        with _loopback_server(responder) as (base_url, recorded):
            with self.assertRaisesRegex(sentry_release.SentryReleaseError, "HTTP 400"):
                sentry_release.publish_sentry_release(
                    api_url=base_url,
                    token="tok-123",
                    org="lumenstep",
                    projects=["bad-project"],
                    version="26.04.1-3",
                    git_metadata=git_meta,
                    log=lambda *_a, **_kw: None,
                )
        self.assertEqual(len(recorded), 1)

    def test_no_prior_tag_bounds_history_to_50_commits(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp)
            _git(repo, "init")
            for idx in range(1, 4):
                (repo / "f.txt").write_text(f"{idx}\n", encoding="utf-8")
                _git(repo, "add", "f.txt")
                _git(
                    repo,
                    "commit",
                    "-m",
                    f"Commit {idx}",
                    env_extra={
                        "GIT_AUTHOR_DATE": f"2026-12-0{idx}T12:00:00Z",
                        "GIT_COMMITTER_DATE": f"2026-12-0{idx}T12:00:00Z",
                    },
                )
            _git(repo, "tag", "v26.04.0-1")

            short_meta = sentry_release.collect_git_metadata(repo, "26.04.0-1")
            self.assertIsNone(short_meta["previous_tag"])
            self.assertIsNone(short_meta["previous_sha"])
            self.assertIsNone(short_meta["refs"][0]["previousCommit"])
            self.assertEqual(len(short_meta["commits"]), 3)

            for idx in range(4, 56):
                (repo / "f.txt").write_text(f"{idx}\n", encoding="utf-8")
                _git(repo, "add", "f.txt")
                _git(
                    repo,
                    "commit",
                    "-m",
                    f"Commit {idx}",
                    env_extra={
                        "GIT_AUTHOR_DATE": "2026-12-28T12:00:00Z",
                        "GIT_COMMITTER_DATE": "2026-12-28T12:00:00Z",
                    },
                )
            _git(repo, "tag", "-f", "v26.04.0-1")

            bounded_meta = sentry_release.collect_git_metadata(repo, "26.04.0-1")
            self.assertIsNone(bounded_meta["previous_tag"])
            self.assertIsNone(bounded_meta["refs"][0]["previousCommit"])
            self.assertEqual(len(bounded_meta["commits"]), 50)
            self.assertEqual(bounded_meta["commits"][0]["message"], "Commit 55")
            self.assertEqual(bounded_meta["commits"][-1]["message"], "Commit 6")


if __name__ == "__main__":
    unittest.main()
