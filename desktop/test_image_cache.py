#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit tests for desktop/image_cache.py."""

import os
from pathlib import Path
import subprocess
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
                "FROM docker.io/library/ubuntu:26.04\n"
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

    def test_component_keys_only_follow_their_own_sources_and_parent(self):
        root = Path(__file__).resolve().parents[1]
        parents = {"docker.io/library/ubuntu:26.04": "ubuntu",
                   "localhost/lumen-labwc-toolchain:latest": "toolchain"}

        def keys():
            with mock.patch.object(image_cache, "inspect_image_id", side_effect=parents.__getitem__):
                return {group: image_cache.compute_ci_key(root, group) for group in image_cache.GROUPS}

        before = keys()
        original = Path.read_bytes
        for name, group in (("lumen-screencast.c", "capture"),
                            ("lumen-whisper-stream.cpp", "whisper"),
                            ("build-openvino", "inference")):
            def changed(path):
                data = original(path)
                return data + b"change" if path == root / "desktop" / name else data

            with self.subTest(group=group), mock.patch.object(Path, "read_bytes", changed):
                after = keys()
                self.assertEqual({k for k in before if before[k] != after[k]}, {group})
        parents["localhost/lumen-labwc-toolchain:latest"] = "new toolchain"
        after = keys()
        self.assertEqual({k for k in before if before[k] != after[k]}, {"capture"})

    def test_ci_prepares_every_local_dependency_before_packaging(self):
        def prepared(group):
            with mock.patch.object(image_cache, "ensure_image", return_value=False) as build:
                self.assertEqual(image_cache.main(["prepare", group]), 0)
                return [call.args[0] for call in build.call_args_list]

        base = prepared("base")
        self.assertEqual(prepared("dev"), ["localhost/lumen-dev"])
        base.remove("localhost/lumen-goa-debs")
        for component in ("capture", "whisper", "inference"):
            base.extend(prepared(component))
        self.assertEqual(prepared("desktop"), base)

    def test_compiler_check(self):
        check = Path(__file__).resolve().parents[1] / ".github/check-compiler"
        for message, status in [
            ("WaylandServer.m:1534:7: warning: unknown method", 1),
            ("foo.inc:31: warning: unused value", 1),
            ("cc1: warning: Objective-C option passed to C", 1),
            ("dpkg: warning: directory not empty", 0),
            ("Built localhost/lumen-desktop", 0),
        ]:
            with self.subTest(message=message):
                result = subprocess.run(["bash", check, "printf", "%s\n", message],
                                        capture_output=True, text=True)
                self.assertEqual(result.returncode, status)
                self.assertIn(message, result.stdout)
        result = subprocess.run(["bash", check, "bash", "-c", "exit 19"])
        self.assertEqual(result.returncode, 19)

    def test_ci_checks_native_build_output(self):
        with mock.patch.dict(os.environ, LUMEN_CHECK_WARNINGS="1"), \
             mock.patch.object(image_cache, "inspect_image_label", return_value=None), \
             mock.patch.object(image_cache, "compute_containerfile_hash", return_value="hash"), \
             mock.patch("subprocess.run") as run:
            for recipe in ("desktop/Containerfile", "wayland/Containerfile",
                           "desktop/Containerfile.labwc", "desktop/Containerfile.capture"):
                image_cache.ensure_image("localhost/test", Path(recipe), Path("."))
                command = run.call_args.args[0]
                self.assertEqual(command[:4], ["bash", ".github/check-compiler", "podman", "build"])
                self.assertNotIn("-q", command)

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
