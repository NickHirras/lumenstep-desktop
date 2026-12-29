#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Upload a verified LumenStep Live ISO release to Cloudflare R2 (S3 SigV4).

Uses Python's standard library only so it runs identically on macOS and in
GitHub Actions without third-party dependencies.

Required environment variables (or --*-file overrides for local runs):
  R2_ACCOUNT_ID         Cloudflare 32-char hex Account ID
  R2_BUCKET             R2 bucket name (e.g. lumenstep-iso)
  R2_PUBLIC_URL         Public HTTPS custom domain base (e.g. https://downloads.lumenstep.org)
  R2_ACCESS_KEY_ID      R2 S3 API Access Key ID (Object Read & Write)
  R2_SECRET_ACCESS_KEY  R2 S3 API Secret Access Key
"""

from __future__ import annotations

import argparse
import datetime
import hashlib
import hmac
import http.client
import os
from pathlib import Path
import re
import ssl
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ET

_RELEASE_RE = re.compile(r"^v([0-9]+\.[0-9]+\.[0-9]+-[0-9]+)$")
_SHA256_RE = re.compile(r"^([0-9a-f]{64})  (?:\*|\./)?([^\s/]+)$")
_MULTIPART_THRESHOLD = 32 * 1024 * 1024
_PART_SIZE = 64 * 1024 * 1024
_MAX_RETRIES = 3
_REQUEST_TIMEOUT = 120
_VERIFY_TIMEOUT_SECONDS = 30


class UploadError(RuntimeError):
    """Raised when validation, upload, or verification fails."""


def _rfc3986_quote(value: str, safe: str = "-_.~") -> str:
    return urllib.parse.quote(value, safe=safe)


def _canonical_query(query: dict[str, str]) -> str:
    if not query:
        return ""
    pairs = sorted((_rfc3986_quote(k), _rfc3986_quote(v)) for k, v in query.items())
    return "&".join(f"{k}={v}" for k, v in pairs)


def _hmac_sha256(key: bytes, message: str) -> bytes:
    return hmac.new(key, message.encode("utf-8"), hashlib.sha256).digest()


def _signing_key(secret_key: str, date_stamp: str, region: str = "auto", service: str = "s3") -> bytes:
    k_date = _hmac_sha256(("AWS4" + secret_key).encode("utf-8"), date_stamp)
    k_region = _hmac_sha256(k_date, region)
    k_service = _hmac_sha256(k_region, service)
    return _hmac_sha256(k_service, "aws4_request")


def sign_v4_headers(
    *,
    method: str,
    host: str,
    canonical_uri: str,
    query: dict[str, str],
    headers: dict[str, str],
    payload_sha256: str,
    access_key_id: str,
    secret_access_key: str,
    now: datetime.datetime | None = None,
    region: str = "auto",
    service: str = "s3",
) -> dict[str, str]:
    """Compute AWS Signature Version 4 headers for an S3/R2 request."""
    stamp = now or datetime.datetime.now(datetime.timezone.utc)
    if stamp.tzinfo is None:
        stamp = stamp.replace(tzinfo=datetime.timezone.utc)
    amz_date = stamp.strftime("%Y%m%dT%H%M%SZ")
    date_stamp = stamp.strftime("%Y%m%d")

    norm_headers = {k.lower().strip(): re.sub(r"\s+", " ", v.strip()) for k, v in headers.items()}
    norm_headers["host"] = host
    norm_headers["x-amz-content-sha256"] = payload_sha256
    norm_headers["x-amz-date"] = amz_date

    signed_keys = sorted(norm_headers)
    canonical_headers = "".join(f"{k}:{norm_headers[k]}\n" for k in signed_keys)
    signed_headers = ";".join(signed_keys)

    encoded_uri = _rfc3986_quote(canonical_uri, safe="/-_.~")
    canonical_request = "\n".join([
        method.upper(),
        encoded_uri,
        _canonical_query(query),
        canonical_headers,
        signed_headers,
        payload_sha256,
    ])
    scope = f"{date_stamp}/{region}/{service}/aws4_request"
    string_to_sign = "\n".join([
        "AWS4-HMAC-SHA256",
        amz_date,
        scope,
        hashlib.sha256(canonical_request.encode("utf-8")).hexdigest(),
    ])
    signature = hmac.new(
        _signing_key(secret_access_key, date_stamp, region, service),
        string_to_sign.encode("utf-8"),
        hashlib.sha256,
    ).hexdigest()

    out = dict(norm_headers)
    out.pop("host", None)
    out["authorization"] = (
        f"AWS4-HMAC-SHA256 Credential={access_key_id}/{scope}, "
        f"SignedHeaders={signed_headers}, Signature={signature}"
    )
    return out


def _strip_xml_ns(tag: str) -> str:
    return tag.rsplit("}", 1)[-1] if "}" in tag else tag


def _parse_xml_root(body: bytes, context: str) -> ET.Element:
    try:
        root = ET.fromstring(body)
    except ET.ParseError as exc:
        raise UploadError(f"{context}: invalid XML response") from exc
    if _strip_xml_ns(root.tag) == "Error":
        code = ""
        message = ""
        for child in root:
            name = _strip_xml_ns(child.tag)
            if name == "Code" and child.text:
                code = child.text.strip()
            elif name == "Message" and child.text:
                message = child.text.strip()
        raise UploadError(f"{context}: R2 error {code}: {message}".strip())
    return root


def _sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as fh:
        while True:
            chunk = fh.read(1 << 20)
            if not chunk:
                break
            digest.update(chunk)
    return digest.hexdigest()


_SUPPORTED_ARCHES = ("amd64", "arm64")


def verify_local_release(release: str, directory: Path, arch: str = "amd64") -> tuple[Path, Path, Path, str]:
    """Validate release tag format, architecture, presence of all three artifacts, and local SHA-256."""
    match = _RELEASE_RE.match(release)
    if not match:
        raise UploadError(f"Invalid release tag: {release!r} (expected vX.Y.Z-R)")
    if arch not in _SUPPORTED_ARCHES:
        raise UploadError(f"Unsupported architecture: {arch!r} (expected one of {', '.join(_SUPPORTED_ARCHES)})")
    version = match.group(1)
    name = f"lumenstep-{version}-{arch}.iso"
    iso_path = directory / name
    buildinfo_path = directory / f"{name}.buildinfo"
    sha256_path = directory / f"{name}.sha256"
    for path in (iso_path, buildinfo_path, sha256_path):
        if not path.is_file():
            raise UploadError(f"Missing required release file: {path}")

    lines = [line.strip() for line in sha256_path.read_text(encoding="utf-8").splitlines() if line.strip()]
    if len(lines) != 1:
        raise UploadError(f"Expected exactly one line in {sha256_path}")
    parsed = _SHA256_RE.match(lines[0])
    if not parsed or parsed.group(2) != name:
        raise UploadError(f"Malformed checksum line in {sha256_path}: {lines[0]!r}")
    expected = parsed.group(1)
    actual = _sha256_file(iso_path)
    if actual != expected:
        raise UploadError(f"SHA-256 mismatch for {name}: expected {expected}, got {actual}")
    return iso_path, buildinfo_path, sha256_path, expected


def validate_public_url(public_url: str) -> str:
    cleaned = public_url.strip().rstrip("/")
    parts = urllib.parse.urlsplit(cleaned)
    if parts.scheme != "https" or not parts.hostname or parts.username is not None or parts.query or parts.fragment:
        raise UploadError(f"R2_PUBLIC_URL must be a clean https:// URL, got {public_url!r}")
    return cleaned


class R2Client:
    """Minimal S3-compatible R2 client supporting HEAD, PUT, and Multipart Upload."""

    def __init__(
        self,
        *,
        account_id: str,
        bucket: str,
        access_key_id: str,
        secret_access_key: str,
        endpoint_host: str | None = None,
        part_size: int = _PART_SIZE,
        multipart_threshold: int = _MULTIPART_THRESHOLD,
        timeout: int = _REQUEST_TIMEOUT,
        retries: int = _MAX_RETRIES,
        retry_sleep: float = 1.5,
        connection_factory=None,
    ) -> None:
        if not account_id or not bucket or not access_key_id or not secret_access_key:
            raise UploadError("Missing required R2 credentials or bucket configuration")
        self.bucket = bucket
        self.access_key_id = access_key_id
        self.secret_access_key = secret_access_key
        self.host = endpoint_host or f"{account_id}.r2.cloudflarestorage.com"
        self.part_size = part_size
        self.multipart_threshold = multipart_threshold
        self.timeout = timeout
        self.retries = retries
        self.retry_sleep = retry_sleep
        self._connection_factory = connection_factory or self._default_connection

    def _default_connection(self) -> http.client.HTTPSConnection:
        return http.client.HTTPSConnection(self.host, timeout=self.timeout, context=ssl.create_default_context())

    def _object_uri(self, key: str) -> str:
        key_clean = key.lstrip("/")
        return f"/{self.bucket}/{key_clean}"

    def _request(
        self,
        method: str,
        key: str,
        *,
        query: dict[str, str] | None = None,
        headers: dict[str, str] | None = None,
        body: bytes = b"",
    ) -> tuple[int, dict[str, str], bytes]:
        query_map = query or {}
        payload_hash = hashlib.sha256(body).hexdigest()
        req_headers = dict(headers or {})
        if body:
            req_headers["content-length"] = str(len(body))
        signed = sign_v4_headers(
            method=method,
            host=self.host,
            canonical_uri=self._object_uri(key),
            query=query_map,
            headers=req_headers,
            payload_sha256=payload_hash,
            access_key_id=self.access_key_id,
            secret_access_key=self.secret_access_key,
        )
        encoded_path = _rfc3986_quote(self._object_uri(key), safe="/-_.~")
        qs = _canonical_query(query_map)
        target = f"{encoded_path}?{qs}" if qs else encoded_path

        conn = self._connection_factory()
        try:
            conn.request(method.upper(), target, body=body if body else None, headers=signed)
            resp = conn.getresponse()
            data = resp.read()
            resp_headers = {k.lower(): v for k, v in resp.getheaders()}
            return resp.status, resp_headers, data
        finally:
            conn.close()

    def _retry_request(
        self,
        method: str,
        key: str,
        *,
        query: dict[str, str] | None = None,
        headers: dict[str, str] | None = None,
        body: bytes = b"",
    ) -> tuple[int, dict[str, str], bytes]:
        last_exc: Exception | None = None
        for attempt in range(1, self.retries + 1):
            try:
                status, resp_headers, data = self._request(method, key, query=query, headers=headers, body=body)
                if status >= 500 and attempt < self.retries:
                    time.sleep(self.retry_sleep * attempt)
                    continue
                return status, resp_headers, data
            except (http.client.HTTPException, OSError, TimeoutError) as exc:
                last_exc = exc
                if attempt >= self.retries:
                    raise UploadError(f"{method} {key} failed after {attempt} attempts: {exc}") from exc
                time.sleep(self.retry_sleep * attempt)
        raise UploadError(f"{method} {key} failed: {last_exc}")

    def head_object(self, key: str) -> int | None:
        """Return object Content-Length if present (200), None if missing (404), else raise."""
        status, headers, _ = self._retry_request("HEAD", key)
        if status == 404:
            return None
        if status == 200:
            raw = headers.get("content-length", "")
            if raw.isdigit():
                return int(raw)
            raise UploadError(f"HEAD {key} returned 200 without numeric Content-Length: {raw!r}")
        raise UploadError(f"HEAD {key} returned unexpected HTTP {status}")

    def put_object(self, key: str, data: bytes, *, headers: dict[str, str]) -> None:
        status, _, body = self._retry_request("PUT", key, headers=headers, body=data)
        if status not in (200, 201, 204):
            detail = ""
            if body:
                try:
                    _parse_xml_root(body, f"PUT {key}")
                except UploadError as exc:
                    detail = f" ({exc})"
            raise UploadError(f"PUT {key} failed with HTTP {status}{detail}")

    def upload_file(self, key: str, path: Path, *, headers: dict[str, str], progress=None) -> None:
        size = path.stat().st_size
        if size < self.multipart_threshold:
            data = path.read_bytes()
            self.put_object(key, data, headers=headers)
            if progress:
                progress(size, size)
            return

        status, _, body = self._retry_request("POST", key, query={"uploads": ""}, headers=headers)
        if status != 200:
            raise UploadError(f"InitiateMultipartUpload {key} failed with HTTP {status}")
        root = _parse_xml_root(body, f"InitiateMultipartUpload {key}")
        upload_id = ""
        for child in root:
            if _strip_xml_ns(child.tag) == "UploadId" and child.text:
                upload_id = child.text.strip()
                break
        if not upload_id:
            raise UploadError(f"InitiateMultipartUpload {key}: missing UploadId")

        parts: list[tuple[int, str]] = []
        uploaded = 0
        try:
            with path.open("rb") as fh:
                part_num = 1
                while True:
                    chunk = fh.read(self.part_size)
                    if not chunk:
                        break
                    p_status, p_headers, p_body = self._retry_request(
                        "PUT",
                        key,
                        query={"partNumber": str(part_num), "uploadId": upload_id},
                        body=chunk,
                    )
                    if p_status != 200:
                        detail = ""
                        if p_body:
                            try:
                                _parse_xml_root(p_body, f"UploadPart {key} #{part_num}")
                            except UploadError as exc:
                                detail = f" ({exc})"
                        raise UploadError(f"UploadPart {key} #{part_num} failed with HTTP {p_status}{detail}")
                    etag = p_headers.get("etag", "").strip()
                    if not etag:
                        raise UploadError(f"UploadPart {key} #{part_num} returned no ETag")
                    parts.append((part_num, etag))
                    uploaded += len(chunk)
                    if progress:
                        progress(uploaded, size)
                    part_num += 1

            complete_xml = "".join(
                ["<CompleteMultipartUpload>"]
                + [f"<Part><PartNumber>{num}</PartNumber><ETag>{etag}</ETag></Part>" for num, etag in parts]
                + ["</CompleteMultipartUpload>"]
            ).encode("utf-8")
            c_status, _, c_body = self._retry_request(
                "POST",
                key,
                query={"uploadId": upload_id},
                headers={"content-type": "application/xml"},
                body=complete_xml,
            )
            if c_status != 200:
                raise UploadError(f"CompleteMultipartUpload {key} failed with HTTP {c_status}")
            # S3/R2 can return HTTP 200 with an <Error> body during CompleteMultipartUpload.
            _parse_xml_root(c_body, f"CompleteMultipartUpload {key}")
        except Exception:
            try:
                self._request("DELETE", key, query={"uploadId": upload_id})
            except Exception:
                pass
            raise


def verify_public_cdn(
    public_url: str,
    release: str,
    iso_name: str,
    expected_size: int,
    expected_sha256_bytes: bytes,
    *,
    timeout_seconds: int = _VERIFY_TIMEOUT_SECONDS,
    sleep_seconds: float = 2.0,
    opener=None,
) -> None:
    """Verify public HTTPS access to the uploaded ISO and checksum receipt."""
    base = f"{public_url.rstrip('/')}/iso/{release}"
    iso_url = f"{base}/{iso_name}"
    sha_url = f"{base}/{iso_name}.sha256"
    open_fn = opener or urllib.request.urlopen

    deadline = time.monotonic() + timeout_seconds
    last_error = ""
    while True:
        try:
            common_headers = {"Accept-Encoding": "identity", "User-Agent": "LumenStep-R2-Verify/1.0"}
            head_req = urllib.request.Request(iso_url, method="HEAD", headers=common_headers)
            with open_fn(head_req, timeout=20) as resp:
                if resp.status != 200:
                    raise UploadError(f"Public HEAD {iso_url} returned HTTP {resp.status}")
                raw_len = resp.headers.get("Content-Length", "")
                if raw_len != str(expected_size):
                    raise UploadError(
                        f"Public HEAD {iso_url} Content-Length {raw_len!r} != expected {expected_size}"
                    )
            get_req = urllib.request.Request(sha_url, method="GET", headers=common_headers)
            with open_fn(get_req, timeout=20) as resp:
                if resp.status != 200:
                    raise UploadError(f"Public GET {sha_url} returned HTTP {resp.status}")
                actual_sha = resp.read()
                if actual_sha != expected_sha256_bytes:
                    raise UploadError(f"Public GET {sha_url} content differs from local checksum file")
            return
        except (urllib.error.URLError, http.client.HTTPException, OSError, TimeoutError, UploadError) as exc:
            last_error = str(exc)
            if time.monotonic() >= deadline:
                raise UploadError(f"Public CDN verification failed: {last_error}") from exc
            time.sleep(sleep_seconds)


def publish_release(
    client: R2Client,
    *,
    public_url: str,
    release: str,
    directory: Path,
    arch: str = "amd64",
    skip_if_identical: bool = False,
    verify_timeout: int = _VERIFY_TIMEOUT_SECONDS,
    opener=None,
    log=print,
) -> dict[str, str]:
    """Upload the ISO, .buildinfo, and .sha256 (last) to R2 and verify via public URL."""
    public_base = validate_public_url(public_url)
    iso_path, buildinfo_path, sha256_path, digest = verify_local_release(release, directory, arch=arch)
    prefix = f"iso/{release}"
    items = [
        (
            f"{prefix}/{iso_path.name}",
            iso_path,
            {
                "content-type": "application/x-iso9660-image",
                "content-disposition": f'attachment; filename="{iso_path.name}"',
                "cache-control": "public, max-age=31536000, immutable",
            },
        ),
        (
            f"{prefix}/{buildinfo_path.name}",
            buildinfo_path,
            {
                "content-type": "text/plain; charset=utf-8",
                "cache-control": "public, max-age=31536000, immutable",
            },
        ),
        (
            f"{prefix}/{sha256_path.name}",
            sha256_path,
            {
                "content-type": "text/plain; charset=utf-8",
                "cache-control": "public, max-age=31536000, immutable",
            },
        ),
    ]

    remote_sizes = {key: client.head_object(key) for key, _, _ in items}
    sha_key = items[-1][0]
    if remote_sizes[sha_key] is not None and not skip_if_identical:
        raise UploadError(f"Refusing to replace an already-published ISO on R2: {sha_key}")
    if not skip_if_identical:
        for key, remote_size in remote_sizes.items():
            if remote_size is not None:
                raise UploadError(f"Refusing to overwrite existing R2 object: {key}")

    sha_bytes = sha256_path.read_bytes()
    for key, path, headers in items:
        local_size = path.stat().st_size
        remote_size = remote_sizes[key]
        if remote_size is not None:
            if remote_size != local_size:
                raise UploadError(f"Existing R2 object {key} has size {remote_size} != local {local_size}")
            log(f"Skipping identical {key} ({local_size} bytes)")
            continue
        log(f"Uploading {key} ({local_size} bytes)...")

        def _progress(done: int, total: int, _key: str = key) -> None:
            pct = (done * 100 // total) if total else 100
            log(f"  {_key}: {done}/{total} bytes ({pct}%)", flush=True)

        client.upload_file(key, path, headers=headers, progress=_progress)

    log(f"Verifying public CDN at {public_base}/{prefix}/{iso_path.name}...")
    verify_public_cdn(
        public_base,
        release,
        iso_path.name,
        iso_path.stat().st_size,
        sha_bytes,
        timeout_seconds=verify_timeout,
        opener=opener,
    )
    log(f"Verified {public_base}/{prefix}/{iso_path.name} (sha256 {digest})")
    return {
        "iso_url": f"{public_base}/{prefix}/{iso_path.name}",
        "buildinfo_url": f"{public_base}/{prefix}/{buildinfo_path.name}",
        "sha256_url": f"{public_base}/{prefix}/{sha256_path.name}",
        "sha256": digest,
    }


def _read_value(env_name: str, file_path: str | None) -> str:
    if file_path:
        return Path(file_path).read_text(encoding="utf-8").strip()
    return os.environ.get(env_name, "").strip()


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Upload a LumenStep Live ISO release to Cloudflare R2.")
    parser.add_argument("--release", required=True, help="Release tag, e.g. v26.04.1-2")
    parser.add_argument("--arch", choices=_SUPPORTED_ARCHES, default="amd64", help="ISO architecture (amd64 or arm64)")
    parser.add_argument("--dir", required=True, type=Path, help="Directory holding .iso, .buildinfo, .sha256")
    parser.add_argument("--account-id-file", help="Read R2_ACCOUNT_ID from file")
    parser.add_argument("--access-key-file", help="Read R2_ACCESS_KEY_ID from file")
    parser.add_argument("--secret-key-file", help="Read R2_SECRET_ACCESS_KEY from file")
    parser.add_argument("--bucket", help="Override R2_BUCKET")
    parser.add_argument("--public-url", help="Override R2_PUBLIC_URL")
    parser.add_argument(
        "--skip-if-identical",
        action="store_true",
        help="For idempotent migration retries, skip objects whose remote size matches local.",
    )
    args = parser.parse_args(argv)

    try:
        account_id = _read_value("R2_ACCOUNT_ID", args.account_id_file)
        access_key_id = _read_value("R2_ACCESS_KEY_ID", args.access_key_file)
        secret_access_key = _read_value("R2_SECRET_ACCESS_KEY", args.secret_key_file)
        bucket = (args.bucket or os.environ.get("R2_BUCKET", "")).strip()
        public_url = (args.public_url or os.environ.get("R2_PUBLIC_URL", "")).strip()
        client = R2Client(
            account_id=account_id,
            bucket=bucket,
            access_key_id=access_key_id,
            secret_access_key=secret_access_key,
        )
        publish_release(
            client,
            public_url=public_url,
            release=args.release,
            directory=args.dir,
            arch=args.arch,
            skip_if_identical=args.skip_if_identical,
        )
    except UploadError as exc:
        print(f"upload_r2: error: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
