#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit tests for desktop/image_cache.py."""

import os
from pathlib import Path
import tempfile
import unittest
from unittest import mock
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import image_cache


class ImageCacheTests(unittest.TestCase):
    def test_copy_content_and_permission_changes_invalidate_hash(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "src").mkdir()
            f = root / "src" / "hello.sh"
            f.write_text("#!/bin/sh\necho hi\n", encoding="utf-8")
            os.chmod(f, 0o644)
            cf = root / "Containerfile"
            cf.write_text(
                "FROM docker.io/library/debian:trixie-slim\n"
                "COPY src /app/src\n",
                encoding="utf-8",
            )

            h1 = image_cache.compute_containerfile_hash(cf, root, offline_recipe=True)
            # Identical call is deterministic
            self.assertEqual(h1, image_cache.compute_containerfile_hash(cf, root, offline_recipe=True))

            # Changing executable bit changes hash
            os.chmod(f, 0o755)
            h2 = image_cache.compute_containerfile_hash(cf, root, offline_recipe=True)
            self.assertNotEqual(h1, h2)

            # Changing file content changes hash
            f.write_text("#!/bin/sh\necho updated\n", encoding="utf-8")
            h3 = image_cache.compute_containerfile_hash(cf, root, offline_recipe=True)
            self.assertNotEqual(h2, h3)

    def test_containerignore_exclusions_do_not_invalidate_hash(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / ".containerignore").write_text("build\n**/secret.json\n", encoding="utf-8")
            (root / "app").mkdir()
            (root / "app" / "main.c").write_text("int main(void){return 0;}\n", encoding="utf-8")
            (root / "build").mkdir()
            (root / "build" / "out.o").write_bytes(b"123")
            cf = root / "Containerfile"
            cf.write_text(
                "FROM localhost/base:latest\n"
                "COPY . /work\n",
                encoding="utf-8",
            )
            h1 = image_cache.compute_containerfile_hash(cf, root, offline_recipe=True)
            (root / "build" / "out.o").write_bytes(b"changed-ignored")
            (root / "app" / "secret.json").write_text("{}", encoding="utf-8")
            h2 = image_cache.compute_containerfile_hash(cf, root, offline_recipe=True)
            self.assertEqual(h1, h2)

    def test_multistage_target_isolates_later_stage_edits(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "early.txt").write_text("v1", encoding="utf-8")
            (root / "late.txt").write_text("v1", encoding="utf-8")
            cf = root / "Containerfile"
            cf.write_text(
                "FROM localhost/base:latest AS early\n"
                "COPY early.txt /early.txt\n"
                "FROM early AS final\n"
                "COPY --from=localhost/ext:latest /bin/x /bin/x\n"
                "COPY late.txt /late.txt\n",
                encoding="utf-8",
            )

            early_h1 = image_cache.compute_containerfile_hash(
                cf, root, target="early", offline_recipe=True
            )
            final_h1 = image_cache.compute_containerfile_hash(cf, root, offline_recipe=True)

            # Mutating late.txt must NOT change early target hash, MUST change final hash
            (root / "late.txt").write_text("v2", encoding="utf-8")
            early_h2 = image_cache.compute_containerfile_hash(
                cf, root, target="early", offline_recipe=True
            )
            final_h2 = image_cache.compute_containerfile_hash(cf, root, offline_recipe=True)
            self.assertEqual(early_h1, early_h2)
            self.assertNotEqual(final_h1, final_h2)

    def test_parent_image_id_change_invalidates_downstream(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "a.txt").write_text("ok", encoding="utf-8")
            cf = root / "Containerfile"
            cf.write_text(
                "FROM localhost/parent:latest\n"
                "COPY --from=localhost/helper:latest /x /x\n"
                "COPY a.txt /a.txt\n",
                encoding="utf-8",
            )
            ids = {"localhost/parent:latest": "sha256:111", "localhost/helper:latest": "sha256:222"}
            with mock.patch.object(image_cache, "inspect_image_id", side_effect=lambda k: ids[k]):
                h1 = image_cache.compute_containerfile_hash(cf, root, offline_recipe=False)
                ids["localhost/helper:latest"] = "sha256:333"
                h2 = image_cache.compute_containerfile_hash(cf, root, offline_recipe=False)
            self.assertNotEqual(h1, h2)

    def test_ensure_skips_podman_build_when_label_matches(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "a.txt").write_text("ok", encoding="utf-8")
            cf = root / "Containerfile"
            cf.write_text("FROM localhost/parent:latest\nCOPY a.txt /a.txt\n", encoding="utf-8")
            with mock.patch.object(image_cache, "inspect_image_id", return_value="sha256:abc"):
                expected = image_cache.compute_containerfile_hash(cf, root, offline_recipe=False)
                with mock.patch.object(image_cache, "inspect_image_label", return_value=expected), \
                     mock.patch("subprocess.run") as run_mock:
                    rebuilt = image_cache.ensure_image("localhost/out:latest", cf, root)
                    self.assertFalse(rebuilt)
                    run_mock.assert_not_called()


if __name__ == "__main__":
    unittest.main()
