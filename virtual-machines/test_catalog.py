# SPDX-License-Identifier: GPL-2.0-or-later
"""Verify download and failure behavior without real network access."""

from email.message import Message
import errno
import hashlib
import io
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
from urllib.request import HTTPHandler, HTTPSHandler

import vm_catalog


_IMAGE = b"fixture installer image"


class Response(io.BytesIO):
    def __init__(self, data=b"", status=200, **headers):
        super().__init__(data)
        self.headers = Message()
        self.status = self.code = status
        self.msg = "Fixture response"
        for name, value in headers.items():
            self.headers[name.replace("_", "-")] = str(value)

    def info(self):
        return self.headers

    def read1(self, limit):
        return super().read1(min(limit, 8))


class Catalog(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.destination = Path(folder.name) / "installer.iso"
        self.progress = []
        self.entry = dict(url="https://publisher.invalid/installer.iso",
                          size=len(_IMAGE), sha256=hashlib.sha256(_IMAGE).hexdigest())
        self.enterContext(patch("urllib.request.getproxies", return_value={}))
        self.enterContext(patch.object(HTTPHandler, "http_open",
                                       side_effect=AssertionError("Plaintext request")))
        self.https = self.enterContext(patch.object(HTTPSHandler, "https_open", autospec=True))

    def download(self):
        vm_catalog.download(self.entry, self.destination, lambda *count: self.progress.append(count))

    def assert_failed(self, message):
        with self.assertRaisesRegex(ValueError, message):
            self.download()
        self.assertFalse(self.destination.exists())

    def test_catalog_is_pinned_and_architecture_specific(self):
        all_ids = set()
        for arch in ("amd64", "arm64"):
            with self.subTest(arch=arch):
                rows = vm_catalog.catalog(arch)
                self.assertTrue({"ubuntu", "debian", "alpine"} <= {row["os"] for row in rows})
                for row in rows:
                    self.assertEqual(row["arch"], arch)
                    self.assertTrue(row["url"].startswith("https://"))
                    self.assertTrue(row["url"].endswith(".iso"))
                    self.assertGreater(row["size"], 0)
                    self.assertNotIn(row["id"], all_ids)
                    all_ids.add(row["id"])
                    hash_name = "sha256" if "sha256" in row else "sha512"
                    digits = hashlib.new(hash_name).digest_size * 2
                    self.assertRegex(row[hash_name], rf"^[a-f0-9]{{{digits}}}$")
                original = rows[0]["name"]
                rows[0]["name"] = "Edited"
                self.assertEqual(vm_catalog.catalog(arch)[0]["name"], original)
        self.assertEqual(vm_catalog.catalog("unsupported"), [])
        self.assertEqual(vm_catalog.catalog("amd64")[0]["os"], "lumenstep")
        combined = vm_catalog.catalog()
        self.assertEqual({row["id"] for row in combined}, all_ids)
        self.assertEqual({row["arch"] for row in combined}, {"amd64", "arm64"})
        combined[0]["name"] = "Mutated"
        self.assertNotEqual(vm_catalog.catalog()[0]["name"], "Mutated")
        self.https.assert_not_called()

    def test_streams_and_verifies_both_digests_before_completion(self):
        for algorithm in ("sha256", "sha512"):
            with self.subTest(algorithm=algorithm):
                self.progress = []
                self.entry.pop("sha256", None)
                self.entry[algorithm] = hashlib.new(algorithm, _IMAGE).hexdigest()
                self.https.return_value = Response(_IMAGE, Content_Length=len(_IMAGE))
                with patch.object(vm_catalog.os, "fsync") as sync:
                    def progress(done, total):
                        if done == total:
                            sync.assert_called_once()
                        self.progress.append((done, total))

                    vm_catalog.download(self.entry, self.destination, progress)
                self.assertEqual(self.destination.read_bytes(), _IMAGE)
                self.assertEqual(self.destination.stat().st_mode & 0o077, 0)
                self.assertEqual(self.progress, [(0, len(_IMAGE)), (8, len(_IMAGE)),
                                                 (16, len(_IMAGE)), (len(_IMAGE), len(_IMAGE))])
                request = self.https.call_args.args[1]
                self.assertEqual(request.get_header("Accept-encoding"), "identity")
                self.assertGreater(request.timeout, 0)
                self.assertLessEqual(request.timeout, 30)
                self.destination.unlink()

    def test_invalid_responses_do_not_leave_an_installer(self):
        tests = (
            (Response(_IMAGE, status=206), "complete installer"),
            (Response(_IMAGE, Content_Encoding="gzip"), "complete installer"),
            (Response(_IMAGE, Content_Length=1), "size differs"),
            (Response(_IMAGE[:-1]), "ended early"),
            (Response(_IMAGE + b"extra"), "larger than"),
            (Response(_IMAGE[::-1]), "checksum differs"),
        )
        for response, message in tests:
            with self.subTest(message=message):
                self.https.return_value = response
                self.assert_failed(message)
                self.assertTrue(response.closed)

    def test_redirects_use_https_only(self):
        redirect = "https://mirror.invalid/installer.iso"
        self.https.side_effect = [Response(status=302, Location=redirect), Response(_IMAGE)]
        self.download()
        self.assertEqual(self.https.call_args.args[1].full_url, redirect)
        self.destination.unlink()

        self.https.reset_mock()
        insecure = Response(status=302, Location="http://mirror.invalid/installer.iso")
        self.https.side_effect = [insecure]
        self.assert_failed("secure HTTPS")
        self.https.assert_called_once()
        self.assertTrue(insecure.closed)

    def test_debian_archive_fallback_preserves_exact_filename(self):
        entry = next(row for row in vm_catalog.catalog("amd64") if row["os"] == "debian")
        self.entry["url"] = primary = entry["url"]
        self.assertIn("/cdimage/release/", primary)
        self.https.side_effect = [Response(status=404), Response(_IMAGE)]
        self.download()
        addresses = [call.args[1].full_url for call in self.https.call_args_list]
        self.assertEqual(addresses, [primary, primary.replace("/release/", "/archive/")])

        self.destination.unlink()
        self.https.reset_mock()
        self.https.side_effect = [Response(status=503)]
        self.assert_failed("download website")
        self.https.assert_called_once()

    def test_timeout_and_cancellation_remove_partial_file(self):
        response = Response(_IMAGE)
        with patch.object(response, "read1", side_effect=[_IMAGE[:3], TimeoutError()]):
            self.https.return_value = response
            self.assert_failed("stalled")
        self.assertTrue(response.closed)

        self.https.return_value = Response(_IMAGE)

        def cancel(done, total):
            if done:
                raise KeyboardInterrupt

        with self.assertRaises(KeyboardInterrupt):
            vm_catalog.download(self.entry, self.destination, cancel)
        self.assertFalse(self.destination.exists())
        self.assertTrue(self.https.return_value.closed)

    def test_storage_failure_removes_staged_installer(self):
        self.https.return_value = Response(_IMAGE)
        with patch.object(vm_catalog.os, "fsync", side_effect=OSError(errno.ENOSPC, "disk full")):
            self.assert_failed("Free some space")

    def test_destination_is_never_overwritten(self):
        original = self.destination.with_name("original.iso")
        original.write_bytes(b"keep this file")
        self.destination.symlink_to(original)
        with self.assertRaisesRegex(ValueError, "already exists"):
            self.download()
        self.assertTrue(self.destination.is_symlink())
        self.assertEqual(original.read_bytes(), b"keep this file")
        self.https.assert_not_called()


if __name__ == "__main__":
    unittest.main()
