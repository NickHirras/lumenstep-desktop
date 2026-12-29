# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit tests for iso/upload_r2.py. No real network access."""

from __future__ import annotations

import datetime
from email.message import Message
import hashlib
import io
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
import upload_r2  # noqa: E402


class FakeResponse:
    def __init__(self, status: int, body: bytes = b"", headers: dict[str, str] | None = None):
        self.status = status
        self._body = body
        self._headers = headers or {}

    def read(self) -> bytes:
        return self._body

    def getheaders(self) -> list[tuple[str, str]]:
        return list(self._headers.items())


class FakeConnection:
    def __init__(self, handler):
        self._handler = handler
        self._response = None

    def request(self, method, target, body=None, headers=None):
        self._response = self._handler(method, target, body or b"", headers or {})

    def getresponse(self):
        return self._response

    def close(self):
        pass


class FakeHTTPStream(io.BytesIO):
    def __init__(self, status: int, body: bytes = b"", headers: dict[str, str] | None = None):
        super().__init__(body)
        self.status = status
        self.headers = Message()
        for k, v in (headers or {}).items():
            self.headers[k] = v


def write_fixture_release(root: Path, version: str, iso_bytes: bytes, arch: str = "amd64") -> tuple[str, Path, str]:
    name = f"lumenstep-{version}-{arch}.iso"
    digest = hashlib.sha256(iso_bytes).hexdigest()
    (root / name).write_bytes(iso_bytes)
    (root / f"{name}.buildinfo").write_text(f"name={name}\nsha256={digest}\n", encoding="utf-8")
    (root / f"{name}.sha256").write_text(f"{digest}  {name}\n", encoding="utf-8")
    return f"v{version}", root / name, digest


class UploadR2Tests(unittest.TestCase):
    def test_sigv4_signing_deterministic_and_sorted(self):
        now = datetime.datetime(2026, 12, 29, 12, 0, 0, tzinfo=datetime.timezone.utc)
        headers = upload_r2.sign_v4_headers(
            method="PUT",
            host="acct.r2.cloudflarestorage.com",
            canonical_uri="/lumenstep-iso/iso/v26.04.1-2/file.iso",
            query={"uploadId": "abc", "partNumber": "1"},
            headers={"Content-Type": "application/x-iso9660-image"},
            payload_sha256=hashlib.sha256(b"data").hexdigest(),
            access_key_id="AKIAEXAMPLE",
            secret_access_key="SECRETEXAMPLE",
            now=now,
        )
        self.assertEqual(headers["x-amz-date"], "20261229T120000Z")
        self.assertIn("Credential=AKIAEXAMPLE/20261229/auto/s3/aws4_request", headers["authorization"])
        self.assertIn(
            "SignedHeaders=content-type;host;x-amz-content-sha256;x-amz-date",
            headers["authorization"],
        )

    def test_single_put_upload_order_and_cdn_verification(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            release, iso_path, digest = write_fixture_release(root, "26.04.1-2", b"small-iso-fixture")
            calls = []
            objects = {}

            def handler(method, target, body, headers):
                calls.append((method, target, headers))
                if method == "HEAD":
                    if target in objects:
                        return FakeResponse(200, headers={"Content-Length": str(len(objects[target]))})
                    return FakeResponse(404)
                if method == "PUT":
                    self.assertTrue(headers["authorization"].startswith("AWS4-HMAC-SHA256 "))
                    objects[target] = body
                    return FakeResponse(200, headers={"ETag": '"etag-1"'})
                raise AssertionError(f"Unexpected {method} {target}")

            client = upload_r2.R2Client(
                account_id="a" * 32,
                bucket="lumenstep-iso",
                access_key_id="ak",
                secret_access_key="sk",
                connection_factory=lambda: FakeConnection(handler),
            )

            def opener(req, timeout=20):
                if req.method == "HEAD":
                    return FakeHTTPStream(200, headers={"Content-Length": str(iso_path.stat().st_size)})
                return FakeHTTPStream(200, f"{digest}  {iso_path.name}\n".encode("utf-8"))

            result = upload_r2.publish_release(
                client,
                public_url="https://downloads.lumenstep.org",
                release=release,
                directory=root,
                opener=opener,
                log=lambda *a, **kw: None,
            )
            puts = [target for method, target, _ in calls if method == "PUT"]
            self.assertEqual(
                puts,
                [
                    f"/lumenstep-iso/iso/{release}/{iso_path.name}",
                    f"/lumenstep-iso/iso/{release}/{iso_path.name}.buildinfo",
                    f"/lumenstep-iso/iso/{release}/{iso_path.name}.sha256",
                ],
            )
            self.assertEqual(result["sha256"], digest)
            self.assertEqual(
                result["iso_url"],
                f"https://downloads.lumenstep.org/iso/{release}/{iso_path.name}",
            )

    def test_refuses_to_overwrite_published_iso(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            release, iso_path, _ = write_fixture_release(root, "26.04.1-2", b"iso-data")
            sha_target = f"/lumenstep-iso/iso/{release}/{iso_path.name}.sha256"

            def handler(method, target, body, headers):
                if method == "HEAD" and target == sha_target:
                    return FakeResponse(200, headers={"Content-Length": "96"})
                if method == "HEAD":
                    return FakeResponse(404)
                raise AssertionError(f"Should not upload when .sha256 exists: {method} {target}")

            client = upload_r2.R2Client(
                account_id="a" * 32,
                bucket="lumenstep-iso",
                access_key_id="ak",
                secret_access_key="sk",
                connection_factory=lambda: FakeConnection(handler),
            )
            with self.assertRaisesRegex(upload_r2.UploadError, "already-published"):
                upload_r2.publish_release(
                    client,
                    public_url="https://downloads.lumenstep.org",
                    release=release,
                    directory=root,
                    log=lambda *a, **kw: None,
                )

    def test_multipart_upload_chunks_and_completion(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            data = b"0123456789" * 5
            release, iso_path, _ = write_fixture_release(root, "26.04.2-1", data)
            events = []

            def handler(method, target, body, headers):
                events.append((method, target, body))
                if method == "POST" and "uploads=" in target:
                    return FakeResponse(
                        200,
                        b'<InitiateMultipartUploadResult><UploadId>up-123</UploadId></InitiateMultipartUploadResult>',
                    )
                if method == "PUT" and "partNumber=" in target:
                    part = target.split("partNumber=")[1].split("&")[0]
                    return FakeResponse(200, headers={"ETag": f'"etag-{part}"'})
                if method == "POST" and "uploadId=up-123" in target:
                    self.assertIn(b"<PartNumber>1</PartNumber>", body)
                    self.assertIn(b"<PartNumber>3</PartNumber>", body)
                    return FakeResponse(200, b"<CompleteMultipartUploadResult><ETag>done</ETag></CompleteMultipartUploadResult>")
                raise AssertionError(f"Unexpected {method} {target}")

            client = upload_r2.R2Client(
                account_id="a" * 32,
                bucket="lumenstep-iso",
                access_key_id="ak",
                secret_access_key="sk",
                part_size=20,
                multipart_threshold=10,
                connection_factory=lambda: FakeConnection(handler),
            )
            client.upload_file(f"iso/{release}/{iso_path.name}", iso_path, headers={"content-type": "application/octet-stream"})
            parts = [body for method, target, body in events if method == "PUT" and "partNumber=" in target]
            self.assertEqual([len(p) for p in parts], [20, 20, 10])
            self.assertEqual(b"".join(parts), data)

    def test_complete_multipart_http_200_error_aborts(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            data = b"abcdefghij" * 2
            release, iso_path, _ = write_fixture_release(root, "26.04.2-1", data)
            aborted = []

            def handler(method, target, body, headers):
                if method == "POST" and "uploads=" in target:
                    return FakeResponse(
                        200,
                        b'<InitiateMultipartUploadResult><UploadId>up-err</UploadId></InitiateMultipartUploadResult>',
                    )
                if method == "PUT" and "partNumber=" in target:
                    return FakeResponse(200, headers={"ETag": '"etag-p"'})
                if method == "POST" and "uploadId=up-err" in target:
                    return FakeResponse(
                        200,
                        b'<Error><Code>InternalError</Code><Message>boom</Message></Error>',
                    )
                if method == "DELETE" and "uploadId=up-err" in target:
                    aborted.append(target)
                    return FakeResponse(204)
                raise AssertionError(f"Unexpected {method} {target}")

            client = upload_r2.R2Client(
                account_id="a" * 32,
                bucket="lumenstep-iso",
                access_key_id="ak",
                secret_access_key="sk",
                part_size=12,
                multipart_threshold=5,
                connection_factory=lambda: FakeConnection(handler),
            )
            with self.assertRaisesRegex(upload_r2.UploadError, "InternalError"):
                client.upload_file(f"iso/{release}/{iso_path.name}", iso_path, headers={"content-type": "application/octet-stream"})
            self.assertEqual(len(aborted), 1)

    def test_local_sha256_mismatch_fails_before_network(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            release, iso_path, _ = write_fixture_release(root, "26.04.1-2", b"real")
            iso_path.write_bytes(b"tampered")
            with self.assertRaisesRegex(upload_r2.UploadError, "SHA-256 mismatch"):
                upload_r2.verify_local_release(release, root)

    def test_skip_if_identical_verifies_cdn_without_reuploading(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            release, iso_path, digest = write_fixture_release(root, "26.04.1-2", b"same-iso")
            binfo_size = (root / f"{iso_path.name}.buildinfo").stat().st_size
            sha_size = (root / f"{iso_path.name}.sha256").stat().st_size
            sizes = {
                f"/lumenstep-iso/iso/{release}/{iso_path.name}": iso_path.stat().st_size,
                f"/lumenstep-iso/iso/{release}/{iso_path.name}.buildinfo": binfo_size,
                f"/lumenstep-iso/iso/{release}/{iso_path.name}.sha256": sha_size,
            }

            def handler(method, target, body, headers):
                if method == "HEAD":
                    return FakeResponse(200, headers={"Content-Length": str(sizes[target])})
                raise AssertionError(f"Unexpected {method} {target}")

            client = upload_r2.R2Client(
                account_id="a" * 32,
                bucket="lumenstep-iso",
                access_key_id="ak",
                secret_access_key="sk",
                connection_factory=lambda: FakeConnection(handler),
            )

            def opener(req, timeout=20):
                if req.method == "HEAD":
                    return FakeHTTPStream(200, headers={"Content-Length": str(iso_path.stat().st_size)})
                return FakeHTTPStream(200, f"{digest}  {iso_path.name}\n".encode("utf-8"))

            upload_r2.publish_release(
                client,
                public_url="https://downloads.lumenstep.org",
                release=release,
                directory=root,
                skip_if_identical=True,
                opener=opener,
                log=lambda *a, **kw: None,
            )

    def test_arm64_upload_and_unsupported_arch_rejection(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            release, iso_path, digest = write_fixture_release(root, "26.04.1-3", b"arm64-iso-fixture", arch="arm64")
            self.assertEqual(iso_path.name, "lumenstep-26.04.1-3-arm64.iso")
            calls = []
            objects = {}

            def handler(method, target, body, headers):
                calls.append((method, target))
                if method == "HEAD":
                    if target in objects:
                        return FakeResponse(200, headers={"Content-Length": str(len(objects[target]))})
                    return FakeResponse(404)
                if method == "PUT":
                    objects[target] = body
                    return FakeResponse(200, headers={"ETag": '"etag-arm64"'})
                raise AssertionError(f"Unexpected {method} {target}")

            client = upload_r2.R2Client(
                account_id="a" * 32,
                bucket="lumenstep-iso",
                access_key_id="ak",
                secret_access_key="sk",
                connection_factory=lambda: FakeConnection(handler),
            )

            def opener(req, timeout=20):
                if req.method == "HEAD":
                    return FakeHTTPStream(200, headers={"Content-Length": str(iso_path.stat().st_size)})
                return FakeHTTPStream(200, f"{digest}  {iso_path.name}\n".encode("utf-8"))

            result = upload_r2.publish_release(
                client,
                public_url="https://downloads.lumenstep.org",
                release=release,
                directory=root,
                arch="arm64",
                opener=opener,
                log=lambda *a, **kw: None,
            )
            puts = [target for method, target in calls if method == "PUT"]
            self.assertEqual(
                puts,
                [
                    f"/lumenstep-iso/iso/{release}/lumenstep-26.04.1-3-arm64.iso",
                    f"/lumenstep-iso/iso/{release}/lumenstep-26.04.1-3-arm64.iso.buildinfo",
                    f"/lumenstep-iso/iso/{release}/lumenstep-26.04.1-3-arm64.iso.sha256",
                ],
            )
            self.assertEqual(
                result["iso_url"],
                f"https://downloads.lumenstep.org/iso/{release}/lumenstep-26.04.1-3-arm64.iso",
            )
            with self.assertRaisesRegex(upload_r2.UploadError, "Unsupported architecture"):
                upload_r2.verify_local_release(release, root, arch="riscv64")


if __name__ == "__main__":
    unittest.main()
