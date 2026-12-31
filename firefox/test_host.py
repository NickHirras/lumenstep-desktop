# SPDX-License-Identifier: GPL-2.0-or-later
import json
import os
from pathlib import Path
import select
import struct
import subprocess
import tempfile
import unittest

from test_firefox import LIGHT, DARK, write_palette

HOST = Path(__file__).with_name("lumen-folio-host")


class NativeHostTest(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.runtime = Path(scratch.name)
        self.path = self.runtime / "lumen-folio"

    def start(self, runtime=None):
        self.host = subprocess.Popen(
            [HOST], env={"XDG_RUNTIME_DIR": str(runtime or self.runtime)},
            stdin=subprocess.PIPE, stdout=subprocess.PIPE,
        )
        self.addCleanup(self.stop)

    def stop(self):
        self.host.stdin.close()
        try:
            self.host.wait(timeout=3)
        except subprocess.TimeoutExpired:
            self.host.kill()
            self.host.wait()
            raise
        finally:
            self.host.stdout.close()

    def assert_palette(self, palette):
        self.assertTrue(select.select([self.host.stdout], [], [], 3)[0], "no native message")
        size, = struct.unpack("=I", self.host.stdout.read(4))
        self.assertLess(size, 512)
        self.assertEqual(json.loads(self.host.stdout.read(size)), {"browser": palette})

    def assert_quiet(self):
        self.assertFalse(select.select([self.host.stdout], [], [], 0.12)[0],
                         "unrelated or duplicate update")

    def test_initial_and_late_updates_only_include_browser_colors(self):
        extra = {**LIGHT, "unexpected": "local data"}
        write_palette(self.path, {"browser": extra, "terminal": {"private": "local data"}})
        self.start()
        self.assert_palette(LIGHT)
        write_palette(self.path, {"browser": LIGHT})
        (self.runtime / "unrelated").write_text("private")
        self.assert_quiet()

        write_palette(self.path, {"browser": DARK})
        self.assert_palette(DARK)
        write_palette(self.path, {"terminal": {}})
        self.assert_palette(None)
        write_palette(self.path, {"browser": LIGHT})
        self.assert_palette(LIGHT)
        self.path.unlink()
        self.assert_palette(None)

    def test_invalid_atomics_and_non_regular_files_reset(self):
        self.start()
        self.assert_palette(None)
        target = self.runtime / "other"
        write_palette(target, {"browser": DARK})
        staging = self.runtime / "staging"
        staging.symlink_to(target)
        staging.replace(self.path)
        self.assert_quiet()

        for value in (
            b"{" + b" " * 65536,
            b"invalid JSON",
            b"\xff",
            json.dumps({"browser": {**LIGHT, "accent": "#000000\n"}}).encode(),
            json.dumps({"browser": {**LIGHT, "scheme": "device"}}).encode(),
        ):
            write_palette(self.path, {"browser": DARK})
            self.assert_palette(DARK)
            staging.write_bytes(value)
            staging.replace(self.path)
            self.assert_palette(None)

        os.mkfifo(staging)
        staging.replace(self.path)
        self.assert_quiet()
        write_palette(self.path, {"browser": LIGHT})
        self.assert_palette(LIGHT)

    def test_session_end_clears_theme_and_exits(self):
        runtime = self.runtime / "session"
        runtime.mkdir(mode=0o700)
        write_palette(runtime / "lumen-folio", {"browser": DARK})
        self.start(runtime)
        self.assert_palette(DARK)
        runtime.rename(self.runtime / "old-session")
        self.assert_palette(None)
        self.assertEqual(self.host.wait(timeout=3), 0)


if __name__ == "__main__":
    unittest.main()
