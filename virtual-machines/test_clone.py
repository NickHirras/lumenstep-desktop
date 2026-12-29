# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise sparse imports and temporary lifetime with disposable files only."""
import argparse
from compression import zstd
import fcntl
import io
import json
import lzma
import os
from pathlib import Path
import runpy
import struct
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

CLI = Path(__file__).with_name("lumen-vm").resolve()
VM = runpy.run_path(str(CLI))["clone"].__globals__
SIZE = 32 << 30
PERSONAL = runpy.run_path(str(CLI.parent / "clone/personal.py"))
DISK = runpy.run_path(str(CLI.parent / "clone/disk.py"))
TREE = runpy.run_path(str(CLI.parent / "clone/system_tree.py"))


def extent(offset, data=b""):
    return struct.pack(">QQ", offset, len(data)) + data


class Clone(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory(prefix="vm-clone-")
        self.addCleanup(directory.cleanup)
        self.home = Path(directory.name)
        self.library = self.home / "lumenstep/virtual-machines"
        self.library.mkdir(mode=0o700, parents=True)
        self.env = dict(HOME=str(self.home), XDG_DATA_HOME=str(self.home),
                        XDG_RUNTIME_DIR=str(self.home / "run"), PATH="/usr/bin:/bin")
        self.enterContext(patch.dict(os.environ, self.env, clear=True))
        self.enterContext(patch.dict(VM, LIBRARY=self.library, ARCH="amd64"))
        self.payload = extent(SIZE) + extent(0, b"hello") + extent(SIZE - 3, b"bye") + extent(SIZE)

    def command(self, *args):
        result = subprocess.run([CLI, "--json", *args], env=self.env, capture_output=True, timeout=10)
        self.assertEqual(result.stderr, b"")
        return json.loads(result.stdout)

    def clone(self, temporary=True, payload=None, personal=False):
        args = argparse.Namespace(yes=True, temporary=temporary, name="Experiment", progress=False, personal=personal)

        def prepare(path, progress, include):
            self.assertEqual(include, personal)
            return VM["receive_clone"](io.BytesIO(payload or self.payload), path, progress)

        with patch.dict(VM, prepare_clone=prepare, check_space=lambda *_: None), \
                patch("os.path.isfile", return_value=True), patch("os.access", return_value=True), \
                patch("signal.signal"):
            return VM["clone"](args)

    def test_system_only_uses_three_desktop_choices(self):
        profile = self.home / ".config/lumenstep-desktop.json"
        profile.parent.mkdir()
        profile.write_text('{"size":52,"dodge":true,"position":"left","token":"private","startup":"Trace"}')
        self.assertEqual(VM["desktop_preferences"](), dict(size=52, dodge=True, position="left"))
        defaults = dict(size=40, dodge=False, position="bottom")
        for bad in ('{"size":"52","dodge":1,"position":["left"]}', '[]', '{', ' ' * 65536 + '{"size":52}'):
            profile.write_text(bad)
            self.assertEqual(VM["desktop_preferences"](), defaults)
        profile.write_text('{"size":32,"dodge":true}')
        profile.rename(self.home / "link")
        profile.symlink_to(self.home / "link")
        self.assertEqual(VM["desktop_preferences"](), defaults)

    def test_authorization_and_helper_protocol(self):
        destination = self.home / "copy"
        popen = subprocess.Popen
        def stand_in(command, **kwargs):
            self.assertEqual(command, ["/usr/lib/lumenstep/as-root",
                                       "/usr/lib/lumenstep/clone/prepare"] + flags)
            return popen(["/usr/bin/python3", "-I", "-c", script], **kwargs)

        flags = []
        with patch("subprocess.Popen", side_effect=stand_in):
            script = "import sys; sys.exit(126)"
            with self.assertRaisesRegex(ValueError, "Authorization canceled"):
                VM["prepare_clone"](destination, False)
            destination.unlink()
            script = "import sys; print('Clone: Not supported.', file=sys.stderr); sys.exit(1)"
            with self.assertRaisesRegex(ValueError, "Not supported"):
                VM["prepare_clone"](destination, False)
            destination.unlink()
            script = ("import json, sys; "
                      "assert json.load(sys.stdin) == dict(size=40, dodge=False, position='bottom'); "
                      f"sys.stdout.buffer.write({self.payload!r})")
            VM["prepare_clone"](destination, False)
            destination.unlink()
            flags = ["--personal"]
            VM["prepare_clone"](destination, False, True)
        self.assertEqual(destination.stat().st_size, SIZE)

    def test_personal_capacity(self):
        size = DISK["capacity"](48 << 30)
        self.assertGreater(size, 48 << 30)
        row = self.clone(personal=True, payload=extent(size) + extent(0, b"disk") + extent(size))
        self.assertTrue(row["personal"] and row["temporary"])
        self.assertEqual(row["disk_bytes"], size)
        self.assertEqual(DISK["capacity"](1 << 30), SIZE)
        with self.assertRaises(ValueError):
            DISK["capacity"](DISK["MAX_CONTENT"] + 1)

    def test_modules_are_unpacked_as_the_kernel_package_ships_them(self):
        for suffix, pack in ((".zst", zstd.compress), (".xz", lzma.compress), ("", bytes)):
            module = self.home / f"ahci.ko{suffix}"
            module.write_bytes(pack(b"a driver"))
            DISK["plain_module"](module, self.home / f"plain{suffix}")
            self.assertEqual((self.home / f"plain{suffix}").read_bytes(), b"a driver")
        with self.assertRaises(ValueError):
            DISK["plain_module"](self.home / "ahci.ko.lz4", self.home / "plain.lz4")

    def test_settings_of_the_installed_python_are_copied(self):
        # Ubuntu's sitecustomize.py is a link into this folder.
        self.assertIn(f"python3.{sys.version_info.minor}", TREE["ETC"])

    def test_caller_identity(self):
        for uid in (None, "", "0", "999", "65534", "../alice"):
            with self.assertRaises(ValueError):
                PERSONAL["caller"](uid)
        user = argparse.Namespace(pw_name="alice", pw_dir="/home/alice", pw_uid=1001)
        with patch("pwd.getpwuid", return_value=user):
            self.assertIs(PERSONAL["caller"]("1001"), user)
            user.pw_dir = "/home/bob"
            with self.assertRaises(ValueError):
                PERSONAL["caller"]("1001")
            user.pw_name = "../bob"
            user.pw_dir = "/home/../bob"
            with self.assertRaises(ValueError):
                PERSONAL["caller"]("1001")

    def test_home_boundary(self):
        user = argparse.Namespace(pw_uid=os.getuid(), pw_name="alice")
        source = self.home / "alice"
        source.symlink_to(self.home)
        with self.assertRaises(ValueError):
            PERSONAL["copy_home"](self.home, self.home, user, 512, lambda: None)
        source.unlink()
        source.mkdir()
        (source / "large").write_bytes(bytes(513))
        (self.home / "home").mkdir()
        with self.assertRaisesRegex(ValueError, "largest clone"):
            PERSONAL["copy_home"](self.home, self.home, user, 512, lambda: None)
        for name in (".ssh", ".local/share/keyrings", "custom/lumenstep/virtual-machines",
                     ".mozilla/firefox/user/cookies.sqlite-wal", ".config/chromium/Default/Login Data"):
            self.assertTrue(PERSONAL["excluded"](name))
        for name in ("Documents", ".config/editor", "GNUstep/Defaults", "Work/secret"):
            self.assertFalse(PERSONAL["excluded"](name))

    def test_no_partial_import(self):
        self.assertIn("--yes", self.command("clone")["error"])
        for bad in (extent(SIZE), extent(0, b"abc"), self.payload[:-1], self.payload + b"x",
                    extent(513 << 30) + self.payload[16:], extent(SIZE + 1) + self.payload[16:],
                    extent(SIZE) + extent(SIZE, b"x"), extent(SIZE) + extent(0, b"xx") + extent(1, b"x") + extent(SIZE)):
            with self.assertRaises(ValueError):
                self.clone(payload=bad)
            self.assertEqual(list(self.library.iterdir()), [])

    @unittest.skipUnless(VM["ARCH"] == "amd64", "Clone This Computer requires amd64")
    def test_persistent_sandbox(self):
        row = self.clone(temporary=False)
        self.assertTrue(row["sandbox"] and row["clone"] and not row["temporary"])
        self.assertEqual(row["network"], "off")
        self.assertFalse(row["files"] or row["clipboard"] or row["guest_commands"])
        with (self.library / row["id"] / "disk").open("rb") as disk:
            self.assertEqual(disk.read(6), b"hello\0")
            disk.seek(-3, os.SEEK_END)
            self.assertEqual(disk.read(), b"bye")
        kept = self.command("keep", row["id"], "--yes", "--if-revision", row["revision"])
        self.assertFalse(kept["sandbox"])
        self.assertEqual(self.command("list")[0]["id"], row["id"])

    @unittest.skipUnless(VM["ARCH"] == "amd64", "Clone This Computer requires amd64")
    def test_pending_and_failed_start(self):
        row = self.clone()
        for args in (("trash",), ("keep", "--yes"), ("duplicate", "--name", "copy"),
                     ("save-point", "--name", "point"), ("configure", "--guest-commands", "on")):
            self.assertIn("Temporary", self.command(args[0], row["id"], "--if-revision",
                                                   row["revision"], *args[1:])["error"])
        with patch.dict(VM, resources=lambda: (100, 0)), self.assertRaisesRegex(ValueError, "memory"):
            VM["machine"](self.library / row["id"], argparse.Namespace(command="start", if_revision=row["revision"]))
        self.assertEqual(self.command("list"), [])

    @unittest.skipUnless(VM["ARCH"] == "amd64", "Clone This Computer requires amd64")
    @unittest.skipUnless(os.access("/dev/kvm", os.R_OK | os.W_OK), "Requires KVM")
    def test_actual_worker_cleanup(self):
        row = self.clone()
        folder = self.library / row["id"]
        config = VM["read_config"](folder)
        config["memory"] = 512
        VM["save"](folder, config)
        self.assertEqual(self.command("start", row["id"])["state"], "running")
        self.assertEqual(self.command("force-off", row["id"], "--yes")["state"], "stopped")
        for _ in range(100):
            if not folder.exists():
                break
            time.sleep(.05)
        self.assertFalse(folder.exists())

    @unittest.skipUnless(VM["ARCH"] == "amd64", "Clone This Computer requires amd64")
    def test_waiter_outlives_app_and_obeys_worker_lease(self):
        row = self.clone()
        folder = self.library / row["id"]
        config = VM["read_config"](folder)
        config["boot_id"] = "a" * 32
        VM["save"](folder, config)
        with (folder / "lease").open("a") as lease:
            fcntl.flock(lease, fcntl.LOCK_EX)
            watcher = subprocess.Popen([CLI, "--wait-temporary", row["id"], config["boot_id"]], env=self.env)
            try:
                time.sleep(.3)
                self.assertIsNone(watcher.poll())
                self.assertTrue(folder.exists())
            finally:
                fcntl.flock(lease, fcntl.LOCK_UN)
                watcher.wait(timeout=5)
        self.assertEqual(watcher.returncode, 0)
        self.assertFalse(folder.exists())

    @unittest.skipUnless(VM["ARCH"] == "amd64", "Clone This Computer requires amd64")
    def test_cleanup_after_interruption_refuses_unknown_files(self):
        row = self.clone()
        folder = self.library / row["id"]
        config = VM["read_config"](folder)
        config["created"] = 0
        VM["save"](folder, config)
        target = self.home / "untouched"
        target.write_text("private")
        (folder / "variables").symlink_to(target)
        self.assertEqual(self.command("list")[0]["state"], "unavailable")
        self.assertEqual(target.read_text(), "private")
        (folder / "variables").unlink()
        self.assertEqual(self.command("list"), [])
        self.assertFalse(folder.exists())


if __name__ == "__main__":
    unittest.main()
