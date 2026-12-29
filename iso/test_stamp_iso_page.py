# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit tests for .github/stamp-iso-page."""

from __future__ import annotations

import importlib.machinery
import importlib.util
from pathlib import Path
import unittest

_ROOT = Path(__file__).resolve().parent.parent
_SCRIPT = _ROOT / ".github" / "stamp-iso-page"


def _load_module():
    loader = importlib.machinery.SourceFileLoader("stamp_iso_page", str(_SCRIPT))
    spec = importlib.util.spec_from_loader(loader.name, loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod


stamp_iso_page = _load_module()

_FIXTURE = """<!doctype html>
<a data-iso-href="iso" href="https://old.invalid/old.iso">Download <span data-iso="version">0.0.0</span></a>
<a data-iso-href="sha256" href="https://old.invalid/old.sha256">SHA-256</a>
<a data-iso-href="buildinfo" href="https://old.invalid/old.buildinfo">Buildinfo</a>
<a data-iso-href="release" href="https://github.com/NickHirras/lumenstep-desktop/releases/tag/v0.0.0-1">Notes</a>
<span data-iso="tag">v0.0.0-1</span>
<code data-iso="filename">old.iso</code>
<code data-iso="sha256">0000</code>
<code id="verify-command">old</code>
<code id="verify-command-mac">old</code>
<code id="verify-command-win">old</code>
<code id="dd-command">old</code>
"""


class StampIsoPageTests(unittest.TestCase):
    def test_stamps_all_slots_and_is_idempotent(self):
        sha = "a" * 64
        once = stamp_iso_page.stamp_html(_FIXTURE, "v26.04.2-1", sha, "https://downloads.lumenstep.org/")
        self.assertIn("https://downloads.lumenstep.org/iso/v26.04.2-1/lumenstep-26.04.2-1-amd64.iso\"", once)
        self.assertIn("https://downloads.lumenstep.org/iso/v26.04.2-1/lumenstep-26.04.2-1-amd64.iso.sha256\"", once)
        self.assertIn("https://downloads.lumenstep.org/iso/v26.04.2-1/lumenstep-26.04.2-1-amd64.iso.buildinfo\"", once)
        self.assertIn("https://github.com/NickHirras/lumenstep-desktop/releases/tag/v26.04.2-1\"", once)
        self.assertIn('<span data-iso="version">26.04.2</span>', once)
        self.assertIn('<span data-iso="tag">v26.04.2-1</span>', once)
        self.assertIn(f"echo '{sha}  lumenstep-26.04.2-1-amd64.iso' | sha256sum -c -", once)
        self.assertIn(f"echo '{sha}  lumenstep-26.04.2-1-amd64.iso' | shasum -a 256 -c -", once)
        self.assertIn("Get-FileHash .\\lumenstep-26.04.2-1-amd64.iso -Algorithm SHA256", once)
        self.assertIn("sudo dd if=lumenstep-26.04.2-1-amd64.iso of=/dev/sdX bs=4M status=progress oflag=sync", once)
        twice = stamp_iso_page.stamp_html(once, "v26.04.2-1", sha, "https://downloads.lumenstep.org")
        self.assertEqual(once, twice)

    def test_rejects_bad_inputs(self):
        sha = "b" * 64
        with self.assertRaisesRegex(ValueError, "Invalid release tag"):
            stamp_iso_page.stamp_html(_FIXTURE, "26.04.2", sha, "https://downloads.lumenstep.org")
        with self.assertRaisesRegex(ValueError, "Invalid sha256"):
            stamp_iso_page.stamp_html(_FIXTURE, "v26.04.2-1", "NOTHEX", "https://downloads.lumenstep.org")
        with self.assertRaisesRegex(ValueError, "https://"):
            stamp_iso_page.stamp_html(_FIXTURE, "v26.04.2-1", sha, "http://downloads.lumenstep.org")

    def test_rejects_missing_marker(self):
        with self.assertRaisesRegex(ValueError, "Missing required"):
            stamp_iso_page.stamp_html("<html></html>", "v26.04.2-1", "c" * 64, "https://downloads.lumenstep.org")


if __name__ == "__main__":
    unittest.main()
