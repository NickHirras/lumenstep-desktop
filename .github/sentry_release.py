#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Register a LumenStep release, git commit history, and deploy with Sentry.

Uses Python's standard library only so CI can link releases and commits
without third-party GitHub Actions or unpinned external binaries.

Environment variables (overridable via CLI flags where noted):
  SENTRY_AUTH_TOKEN   Sentry auth token with project:releases scope.
                      When unset or empty, prints a notice and exits 0.
  SENTRY_ORG          Sentry organization slug (default: lumenstep)
  SENTRY_PROJECTS     Comma-separated project slugs
                      (default: lumenstep-shell,lumenstep-native)
  SENTRY_API_URL      Sentry base URL (default: https://sentry.io; non-loopback
                      hosts must use https://)
  GITHUB_REPOSITORY   GitHub owner/repo for commit refs
                      (default: NickHirras/lumenstep-desktop)
"""

from __future__ import annotations

import argparse
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import re
import ssl
import subprocess
import sys
import urllib.error
import urllib.parse
import urllib.request

DEFAULT_SENTRY_ORG = "lumenstep"
DEFAULT_SENTRY_PROJECTS = "lumenstep-shell,lumenstep-native"
DEFAULT_SENTRY_API_URL = "https://sentry.io"
DEFAULT_GITHUB_REPOSITORY = "NickHirras/lumenstep-desktop"
DEFAULT_DEPLOY_ENVIRONMENT = "installed"
DEFAULT_MAX_COMMITS = 200
DEFAULT_FALLBACK_COMMITS = 50
DEFAULT_TIMEOUT = 30

LOOPBACK_HOSTS = ("127.0.0.1", "localhost", "::1")
USER_AGENT = "lumenstep-sentry-release/1.0"
SKIP_TOKEN_NOTICE = "Skipping Sentry release registration: SENTRY_AUTH_TOKEN is not set."

_REPO_ROOT = Path(__file__).resolve().parent.parent
_VERSION_RE = re.compile(r"^[0-9]+\.[0-9]+(?:\.[0-9]+)?(?:-[0-9A-Za-z._+~-]+)?$")


class SentryReleaseError(RuntimeError):
    """Raised when configuration, git inspection, or Sentry API calls fail."""


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    """Refuse all HTTP redirects so bearer tokens never leave the configured endpoint."""

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def normalize_version(tag_or_version: str) -> str:
    """Normalize a git release tag (v26.04.1-3) or version string to match crash_reports.py."""
    raw = (tag_or_version or "").strip()
    if raw.startswith("refs/tags/"):
        raw = raw[len("refs/tags/") :]
    if len(raw) > 1 and raw[0] == "v" and raw[1].isdigit():
        version = raw[1:]
    else:
        version = raw
    if not version or len(version) > 200 or not _VERSION_RE.match(version):
        raise SentryReleaseError(f"Invalid release tag or version: {tag_or_version!r}")
    return version


def resolve_release_version(
    tag_or_version: str | None,
    *,
    repo_dir: Path,
    version_file: Path | None = None,
    allow_version_mismatch: bool = False,
) -> str:
    """Resolve and validate the normalized Sentry release version against login/version."""
    vfile = version_file if version_file is not None else (repo_dir / "login" / "version")
    raw = (tag_or_version or "").strip()
    if not raw:
        if not vfile.is_file():
            raise SentryReleaseError(f"Missing version file: {vfile}")
        raw = vfile.read_text(encoding="utf-8").strip()
    version = normalize_version(raw)
    if not allow_version_mismatch:
        if not vfile.is_file():
            raise SentryReleaseError(f"Missing version file: {vfile}")
        expected = normalize_version(vfile.read_text(encoding="utf-8").strip())
        if version != expected:
            raise SentryReleaseError(
                f"Release version {version!r} does not match {vfile} ({expected!r})"
            )
    return version


def parse_projects(raw_projects: str) -> list[str]:
    """Parse a comma-separated list of Sentry project slugs."""
    projects = [item.strip() for item in (raw_projects or "").split(",") if item.strip()]
    if not projects:
        raise SentryReleaseError("At least one Sentry project must be specified")
    return projects


def validate_api_url(api_url: str) -> str:
    """Require https:// for all remote hosts; allow http:// only on loopback for tests."""
    cleaned = (api_url or "").strip().rstrip("/")
    if not cleaned:
        raise SentryReleaseError("SENTRY_API_URL must not be empty")
    parsed = urllib.parse.urlsplit(cleaned)
    host = (parsed.hostname or "").lower()
    if (
        not host
        or parsed.username is not None
        or parsed.password is not None
        or parsed.query
        or parsed.fragment
    ):
        raise SentryReleaseError(f"Invalid SENTRY_API_URL: {api_url!r}")
    if parsed.scheme == "https":
        return cleaned
    if parsed.scheme == "http" and host in LOOPBACK_HOSTS:
        return cleaned
    raise SentryReleaseError(
        f"SENTRY_API_URL must use https:// for non-loopback hosts, got {api_url!r}"
    )


def _is_loopback_url(url: str) -> bool:
    host = (urllib.parse.urlsplit(url).hostname or "").lower()
    return host in LOOPBACK_HOSTS


def _run_git(repo_dir: Path, args: list[str]) -> str:
    try:
        res = subprocess.run(
            ["git", *args],
            cwd=repo_dir,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            encoding="utf-8",
            errors="replace",
            check=False,
        )
    except OSError as exc:
        raise SentryReleaseError(f"Failed to execute git: {exc}") from exc
    if res.returncode != 0:
        detail = res.stderr.strip() or f"exit status {res.returncode}"
        raise SentryReleaseError(f"git {' '.join(args)} failed: {detail}")
    return res.stdout


def collect_git_metadata(
    repo_dir: Path,
    version: str,
    *,
    repository: str = DEFAULT_GITHUB_REPOSITORY,
    tag: str | None = None,
    max_commits: int = DEFAULT_MAX_COMMITS,
    fallback_commits: int = DEFAULT_FALLBACK_COMMITS,
) -> dict:
    """Collect commit metadata and repository refs from local git history."""
    if max_commits < 1:
        raise SentryReleaseError("max_commits must be at least 1")
    if fallback_commits < 1:
        raise SentryReleaseError("fallback_commits must be at least 1")
    repo_name = (repository or "").strip()
    if not repo_name:
        raise SentryReleaseError("GITHUB_REPOSITORY must not be empty")

    head_sha = _run_git(repo_dir, ["rev-parse", "--verify", "HEAD^{commit}"]).strip()
    if not head_sha:
        raise SentryReleaseError("Could not resolve git HEAD commit")

    skip_tags = {f"v{version}"}
    if tag:
        cleaned_tag = tag.strip()
        skip_tags.add(cleaned_tag)
        if cleaned_tag.startswith("refs/tags/"):
            skip_tags.add(cleaned_tag[len("refs/tags/") :])

    tags_out = _run_git(repo_dir, ["tag", "--list", "v*", "--sort=-version:refname"])
    prev_tag: str | None = None
    prev_sha: str | None = None
    for line in tags_out.splitlines():
        cand = line.strip()
        if not cand or cand in skip_tags:
            continue
        try:
            cand_version = normalize_version(cand)
        except SentryReleaseError:
            continue
        if cand_version == version:
            continue
        rev_res = subprocess.run(
            ["git", "rev-parse", "--verify", "--quiet", f"{cand}^{{commit}}"],
            cwd=repo_dir,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            encoding="utf-8",
            errors="replace",
            check=False,
        )
        if rev_res.returncode != 0:
            continue
        cand_sha = rev_res.stdout.strip()
        if not cand_sha or cand_sha == head_sha:
            continue
        anc_res = subprocess.run(
            ["git", "merge-base", "--is-ancestor", cand_sha, head_sha],
            cwd=repo_dir,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            check=False,
        )
        if anc_res.returncode == 0:
            prev_tag = cand
            prev_sha = cand_sha
            break

    if prev_sha is not None:
        rev_spec = f"{prev_sha}..{head_sha}"
        limit = max_commits
    else:
        bound_res = subprocess.run(
            ["git", "rev-parse", "--verify", "--quiet", f"{head_sha}~{fallback_commits}^{{commit}}"],
            cwd=repo_dir,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            check=False,
        )
        if bound_res.returncode == 0:
            rev_spec = f"{head_sha}~{fallback_commits}..{head_sha}"
        else:
            rev_spec = head_sha
        limit = min(max_commits, fallback_commits)

    log_out = _run_git(
        repo_dir,
        [
            "log",
            "-z",
            f"--max-count={limit}",
            "--format=%H%x00%s%x00%an%x00%ae%x00%aI",
            rev_spec,
        ],
    )

    commits: list[dict[str, str]] = []
    if log_out:
        fields = log_out.split("\x00")
        if fields and fields[-1] == "":
            fields.pop()
        if len(fields) % 5 != 0:
            raise SentryReleaseError("Unexpected git log output structure")
        for idx in range(0, len(fields), 5):
            sha, subject, author_name, author_email, timestamp = fields[idx : idx + 5]
            ts = timestamp.strip()
            if ts.endswith(("+00:00", "-00:00")):
                ts = ts[:-6] + "Z"
            commits.append(
                {
                    "id": sha.strip(),
                    "message": subject,
                    "author_name": author_name,
                    "author_email": author_email,
                    "timestamp": ts,
                }
            )

    refs = [
        {
            "repository": repo_name,
            "commit": head_sha,
            "previousCommit": prev_sha,
        }
    ]
    return {
        "head_sha": head_sha,
        "previous_tag": prev_tag,
        "previous_sha": prev_sha,
        "commits": commits,
        "refs": refs,
    }


def _is_missing_repository_error(status: int, raw_body: bytes) -> bool:
    """True when Sentry returns 400 because the GitHub repository in refs is not connected."""
    if status != 400:
        return False
    text = raw_body.decode("utf-8", errors="replace")
    try:
        parsed = json.loads(text)
    except ValueError:
        parsed = None
    if isinstance(parsed, dict):
        if any(key in parsed for key in ("refs", "repository", "repositories")):
            return True
    lower = text.lower()
    return "repositor" in lower or "refs" in lower


def _redact_error(text: str, token: str) -> str:
    cleaned = text.strip()
    if token and token in cleaned:
        cleaned = cleaned.replace(token, "<redacted>")
    if len(cleaned) > 400:
        cleaned = cleaned[:400] + "..."
    return cleaned


def _build_opener(base_url: str) -> urllib.request.OpenerDirector:
    if _is_loopback_url(base_url):
        return urllib.request.build_opener(urllib.request.ProxyHandler({}), _NoRedirect)
    tls_handler = urllib.request.HTTPSHandler(context=ssl.create_default_context())
    return urllib.request.build_opener(tls_handler, _NoRedirect)


def _post_json(
    opener: urllib.request.OpenerDirector,
    url: str,
    payload: dict,
    *,
    token: str,
    timeout: float = DEFAULT_TIMEOUT,
) -> tuple[int, bytes]:
    body = json.dumps(payload).encode("utf-8")
    req = urllib.request.Request(
        url,
        data=body,
        headers={
            "Authorization": f"Bearer {token}",
            "Content-Type": "application/json",
            "Accept": "application/json",
            "User-Agent": USER_AGENT,
        },
        method="POST",
    )
    try:
        with opener.open(req, timeout=timeout) as resp:
            return resp.status, resp.read()
    except urllib.error.HTTPError as err:
        try:
            err_body = err.read()
        finally:
            err.close()
        if 300 <= err.code < 400:
            raise SentryReleaseError(
                f"Refused HTTP {err.code} redirect from {url}"
            ) from None
        return err.code, err_body
    except (urllib.error.URLError, OSError, TimeoutError) as exc:
        reason = _redact_error(str(exc), token)
        raise SentryReleaseError(f"POST {url} failed: {reason}") from exc


def publish_sentry_release(
    *,
    api_url: str,
    token: str,
    org: str,
    projects: list[str],
    version: str,
    git_metadata: dict,
    environment: str = DEFAULT_DEPLOY_ENVIRONMENT,
    date_released: str | None = None,
    timeout: float = DEFAULT_TIMEOUT,
    log=print,
) -> dict:
    """Create/update the Sentry release (retrying without refs if unconnected) and deploy."""
    clean_token = (token or "").strip()
    if not clean_token:
        raise SentryReleaseError("SENTRY_AUTH_TOKEN is required to publish a release")
    base_url = validate_api_url(api_url)
    clean_org = (org or "").strip()
    if not clean_org:
        raise SentryReleaseError("SENTRY_ORG must not be empty")
    if not projects:
        raise SentryReleaseError("SENTRY_PROJECTS must not be empty")
    clean_env = (environment or "").strip()
    if not clean_env:
        raise SentryReleaseError("Deploy environment must not be empty")

    now_iso = date_released or datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    org_quoted = urllib.parse.quote(clean_org, safe="")
    ver_quoted = urllib.parse.quote(version, safe="")
    releases_url = f"{base_url}/api/0/organizations/{org_quoted}/releases/"
    deploys_url = f"{base_url}/api/0/organizations/{org_quoted}/releases/{ver_quoted}/deploys/"

    opener = _build_opener(base_url)
    commits = list(git_metadata.get("commits") or [])
    refs = list(git_metadata.get("refs") or [])

    release_payload: dict = {
        "version": version,
        "projects": list(projects),
        "dateReleased": now_iso,
        "commits": commits,
        "refs": refs,
    }

    status, resp_body = _post_json(
        opener, releases_url, release_payload, token=clean_token, timeout=timeout
    )
    used_refs = True
    if _is_missing_repository_error(status, resp_body):
        repo_label = refs[0].get("repository", "") if refs else ""
        log(
            f"Sentry repository {repo_label!r} is not connected for refs; "
            f"retrying release {version} with inline commits only."
        )
        fallback_payload = {k: v for k, v in release_payload.items() if k != "refs"}
        status, resp_body = _post_json(
            opener, releases_url, fallback_payload, token=clean_token, timeout=timeout
        )
        used_refs = False

    if not (200 <= status < 300):
        detail = _redact_error(resp_body.decode("utf-8", errors="replace"), clean_token)
        raise SentryReleaseError(
            f"Sentry release registration failed with HTTP {status}: {detail}"
        )

    deploy_payload = {
        "environment": clean_env,
        "name": f"LumenStep {version}",
    }
    deploy_status, deploy_body = _post_json(
        opener, deploys_url, deploy_payload, token=clean_token, timeout=timeout
    )
    if not (200 <= deploy_status < 300):
        detail = _redact_error(deploy_body.decode("utf-8", errors="replace"), clean_token)
        raise SentryReleaseError(
            f"Sentry deploy registration failed with HTTP {deploy_status}: {detail}"
        )

    prev_tag = git_metadata.get("previous_tag")
    range_note = f"since {prev_tag}" if prev_tag else "initial bounded history"
    log(
        f"Registered Sentry release {version} for {', '.join(projects)} "
        f"({len(commits)} commits {range_note}, environment={clean_env})."
    )
    return {
        "version": version,
        "projects": list(projects),
        "commits_count": len(commits),
        "previous_tag": prev_tag,
        "used_refs": used_refs,
        "environment": clean_env,
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Register a LumenStep release, git commits, and deploy with Sentry."
    )
    parser.add_argument(
        "--tag",
        help="Git release tag or version (e.g. v26.04.1-3); defaults to GITHUB_REF_NAME or login/version",
    )
    parser.add_argument(
        "--repo-dir",
        type=Path,
        help="Git checkout directory (defaults to repository root)",
    )
    parser.add_argument(
        "--version-file",
        type=Path,
        help="Override path to login/version",
    )
    parser.add_argument(
        "--allow-version-mismatch",
        action="store_true",
        help="Allow --tag to differ from login/version (intended for tests)",
    )
    parser.add_argument(
        "--org",
        help=f"Sentry organization slug (default: SENTRY_ORG or {DEFAULT_SENTRY_ORG!r})",
    )
    parser.add_argument(
        "--projects",
        help=f"Comma-separated Sentry project slugs (default: SENTRY_PROJECTS or {DEFAULT_SENTRY_PROJECTS!r})",
    )
    parser.add_argument(
        "--api-url",
        help=f"Sentry API base URL (default: SENTRY_API_URL or {DEFAULT_SENTRY_API_URL!r})",
    )
    parser.add_argument(
        "--repository",
        help=f"GitHub owner/repo for refs (default: GITHUB_REPOSITORY or {DEFAULT_GITHUB_REPOSITORY!r})",
    )
    parser.add_argument(
        "--environment",
        default=DEFAULT_DEPLOY_ENVIRONMENT,
        help=f"Sentry deploy environment (default: {DEFAULT_DEPLOY_ENVIRONMENT!r})",
    )
    parser.add_argument(
        "--max-commits",
        type=int,
        default=DEFAULT_MAX_COMMITS,
        help=f"Maximum commits to attach (default: {DEFAULT_MAX_COMMITS})",
    )
    args = parser.parse_args(argv)

    token = os.environ.get("SENTRY_AUTH_TOKEN", "").strip()
    if not token:
        print(SKIP_TOKEN_NOTICE)
        return 0

    repo_dir = (args.repo_dir or _REPO_ROOT).resolve()
    raw_tag = args.tag if args.tag is not None else os.environ.get("GITHUB_REF_NAME", "").strip()
    org = (args.org or os.environ.get("SENTRY_ORG") or DEFAULT_SENTRY_ORG).strip()
    raw_projects = (
        args.projects or os.environ.get("SENTRY_PROJECTS") or DEFAULT_SENTRY_PROJECTS
    ).strip()
    api_url = (args.api_url or os.environ.get("SENTRY_API_URL") or DEFAULT_SENTRY_API_URL).strip()
    repository = (
        args.repository or os.environ.get("GITHUB_REPOSITORY") or DEFAULT_GITHUB_REPOSITORY
    ).strip()

    try:
        validate_api_url(api_url)
        projects = parse_projects(raw_projects)
        version = resolve_release_version(
            raw_tag,
            repo_dir=repo_dir,
            version_file=args.version_file,
            allow_version_mismatch=args.allow_version_mismatch,
        )
        git_metadata = collect_git_metadata(
            repo_dir,
            version,
            repository=repository,
            tag=raw_tag or None,
            max_commits=args.max_commits,
        )
        publish_sentry_release(
            api_url=api_url,
            token=token,
            org=org,
            projects=projects,
            version=version,
            git_metadata=git_metadata,
            environment=args.environment,
        )
    except SentryReleaseError as exc:
        print(f"sentry_release: error: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
