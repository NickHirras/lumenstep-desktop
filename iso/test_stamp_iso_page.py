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
<span data-iso="version-arm64">0.0.0</span>
<span data-iso-pending="arm64">Publishing</span>
<a data-iso-ready="arm64" data-iso-href="iso-arm64" href="https://old.invalid/old-arm64.iso" hidden>Download ARM64</a>
<span data-iso-ready="arm64" data-iso="tag-arm64" hidden>v0.0.0-1</span>
<code data-iso-ready="arm64" data-iso="filename-arm64" hidden>old-arm64.iso</code>
<code data-iso-ready="arm64" data-iso="sha256-arm64" hidden>0000</code>
<a data-iso-ready="arm64" data-iso-href="sha256-arm64" href="https://old.invalid/old-arm64.sha256" hidden>SHA</a>
<a data-iso-ready="arm64" data-iso-href="buildinfo-arm64" href="https://old.invalid/old-arm64.buildinfo" hidden>BI</a>
<a data-iso-href="release-arm64" href="https://github.com/NickHirras/lumenstep-desktop/releases/tag/v0.0.0-1">Notes</a>
<code data-iso-ready="arm64" id="verify-command-arm64" hidden>old</code>
<code data-iso-ready="arm64" id="verify-command-mac-arm64" hidden>old</code>
<code data-iso-ready="arm64" id="verify-command-win-arm64" hidden>old</code>
<code data-iso-ready="arm64" id="dd-command-arm64" hidden>old</code>
"""


class StampIsoPageTests(unittest.TestCase):
    def test_stamps_amd64_only_and_hides_arm64_ready_blocks(self):
        sha = "a" * 64
        once = stamp_iso_page.stamp_html(_FIXTURE, "v26.04.2-1", sha, "https://downloads.lumenstep.org/")
        self.assertIn("https://downloads.lumenstep.org/iso/v26.04.2-1/lumenstep-26.04.2-1-amd64.iso\"", once)
        self.assertIn("https://downloads.lumenstep.org/iso/v26.04.2-1/lumenstep-26.04.2-1-amd64.iso.sha256\"", once)
        self.assertIn("https://downloads.lumenstep.org/iso/v26.04.2-1/lumenstep-26.04.2-1-amd64.iso.buildinfo\"", once)
        self.assertIn("https://github.com/NickHirras/lumenstep-desktop/releases/tag/v26.04.2-1\"", once)
        self.assertIn('<span data-iso="version">26.04.2</span>', once)
        self.assertIn('<span data-iso="version-arm64">26.04.2</span>', once)
        self.assertIn('<span data-iso="tag">v26.04.2-1</span>', once)
        self.assertIn(f"echo '{sha}  lumenstep-26.04.2-1-amd64.iso' | sha256sum -c -", once)
        self.assertIn(f"echo '{sha}  lumenstep-26.04.2-1-amd64.iso' | shasum -a 256 -c -", once)
        self.assertIn("Get-FileHash .\\lumenstep-26.04.2-1-amd64.iso -Algorithm SHA256", once)
        self.assertIn("sudo dd if=lumenstep-26.04.2-1-amd64.iso of=/dev/sdX bs=4M status=progress oflag=sync", once)
        self.assertIn('<span data-iso-pending="arm64">Publishing</span>', once)
        self.assertIn('<a data-iso-ready="arm64" data-iso-href="iso-arm64" href="https://old.invalid/old-arm64.iso" hidden>', once)
        twice = stamp_iso_page.stamp_html(once, "v26.04.2-1", sha, "https://downloads.lumenstep.org")
        self.assertEqual(once, twice)

    def test_stamps_dual_arch_and_toggles_cleanly(self):
        sha = "a" * 64
        arm_sha = "e" * 64
        pending = stamp_iso_page.stamp_html(_FIXTURE, "v26.04.1-3", sha, "https://downloads.lumenstep.org")
        ready = stamp_iso_page.stamp_html(
            pending, "v26.04.1-3", sha, "https://downloads.lumenstep.org", arm64_sha256=arm_sha
        )
        self.assertIn("https://downloads.lumenstep.org/iso/v26.04.1-3/lumenstep-26.04.1-3-arm64.iso\"", ready)
        self.assertIn("https://downloads.lumenstep.org/iso/v26.04.1-3/lumenstep-26.04.1-3-arm64.iso.sha256\"", ready)
        self.assertIn("https://downloads.lumenstep.org/iso/v26.04.1-3/lumenstep-26.04.1-3-arm64.iso.buildinfo\"", ready)
        self.assertIn(f"echo '{arm_sha}  lumenstep-26.04.1-3-arm64.iso' | sha256sum -c -", ready)
        self.assertIn(f"echo '{arm_sha}  lumenstep-26.04.1-3-arm64.iso' | shasum -a 256 -c -", ready)
        self.assertIn("Get-FileHash .\\lumenstep-26.04.1-3-arm64.iso -Algorithm SHA256", ready)
        self.assertIn("sudo dd if=lumenstep-26.04.1-3-arm64.iso of=/dev/sdX bs=4M status=progress oflag=sync", ready)
        self.assertIn('<span data-iso-pending="arm64" hidden>Publishing</span>', ready)
        self.assertIn('data-iso-href="iso-arm64" href="https://downloads.lumenstep.org/iso/v26.04.1-3/lumenstep-26.04.1-3-arm64.iso">Download ARM64</a>', ready)
        self.assertEqual(
            ready,
            stamp_iso_page.stamp_html(
                ready, "v26.04.1-3", sha, "https://downloads.lumenstep.org", arm64_sha256=arm_sha
            ),
        )
        back_to_pending = stamp_iso_page.stamp_html(ready, "v26.04.1-3", sha, "https://downloads.lumenstep.org")
        self.assertIn('<span data-iso-pending="arm64">Publishing</span>', back_to_pending)
        self.assertIn('data-iso-ready="arm64" data-iso-href="iso-arm64"', back_to_pending)
        self.assertIn('hidden>Download ARM64</a>', back_to_pending)

    def test_rejects_bad_inputs(self):
        sha = "b" * 64
        with self.assertRaisesRegex(ValueError, "Invalid release tag"):
            stamp_iso_page.stamp_html(_FIXTURE, "26.04.2", sha, "https://downloads.lumenstep.org")
        with self.assertRaisesRegex(ValueError, "Invalid sha256"):
            stamp_iso_page.stamp_html(_FIXTURE, "v26.04.2-1", "NOTHEX", "https://downloads.lumenstep.org")
        with self.assertRaisesRegex(ValueError, "Invalid arm64 sha256"):
            stamp_iso_page.stamp_html(
                _FIXTURE, "v26.04.2-1", sha, "https://downloads.lumenstep.org", arm64_sha256="BAD"
            )
        with self.assertRaisesRegex(ValueError, "https://"):
            stamp_iso_page.stamp_html(_FIXTURE, "v26.04.2-1", sha, "http://downloads.lumenstep.org")

    def test_rejects_missing_marker(self):
        with self.assertRaisesRegex(ValueError, "Missing required"):
            stamp_iso_page.stamp_html("<html></html>", "v26.04.2-1", "c" * 64, "https://downloads.lumenstep.org")


if __name__ == "__main__":
    unittest.main()
