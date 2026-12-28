# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise the installed CLI contract against a private, offline VM library."""
import argparse
import concurrent.futures
import contextlib
import errno
import fcntl
import json
import os
from pathlib import Path
import platform
import runpy
import shutil
import signal
import socket
import struct
import subprocess
import tempfile
import time
import unittest
from urllib.parse import unquote

from test_guest import guest

CLI = Path(__file__).with_name("lumen-vm").resolve()
Monitor = runpy.run_path(str(CLI))["Monitor"]


class DirectoryLock:
    """Another lumen-vm at work on the same folder."""
    def __init__(self, path):
        self.fd = os.open(path, os.O_DIRECTORY)
        fcntl.flock(self.fd, fcntl.LOCK_EX)

    def close(self):
        os.close(self.fd)


class Machines(unittest.TestCase):
    def setUp(self):
        storage = tempfile.TemporaryDirectory(prefix="vm-test-", dir="/tmp")
        self.addCleanup(storage.cleanup)
        self.home = Path(storage.name)
        self.env = dict(HOME=str(self.home), XDG_RUNTIME_DIR=str(self.home / "run"),
                        XDG_DATA_HOME=str(self.home / "data"), PATH="/usr/bin:/bin")
        self.library = self.home / "data/lumenstep/virtual-machines"
        self.img = self.home / "Hello world.img"
        self.img.write_bytes(guest())
        self.addCleanup(self.stop_machines)

    def stop_machines(self):
        # Only ever clean up IDs in this test's private library.
        for row in self.vm("list"):
            if row["state"] != "stopped":
                self.vm("force-off", row["id"], "--yes")

    def run_cli(self, *args):
        return subprocess.run([CLI, "--json", *args], env=self.env, capture_output=True, timeout=25)

    def vm(self, *args, rejected=False):
        result = self.run_cli(*args)
        self.assertEqual(result.stderr, b"")
        self.assertEqual(len(result.stdout.splitlines()), 1, (args, result.stdout))
        doc = json.loads(result.stdout)
        self.assertEqual(result.returncode, int(rejected), (args, doc))
        if rejected:
            self.assertIsInstance(doc["error"], str)
        return doc

    def assert_same_machine(self, actual, expected):
        # Allocation and free space can change between samples, including
        # while the host or a running guest writes unrelated files.
        transient = {"free_bytes", "low_space", "disk_allocated_bytes", "storage_bytes"}
        self.assertEqual({k: v for k, v in actual.items() if k not in transient},
                         {k: v for k, v in expected.items() if k not in transient})

    def test_library_guards_and_recovery(self):
        self.assertEqual(self.vm("library"), dict(defaults=self.vm("defaults"), machines=[], trash=[], catalog=self.vm("catalog")))
        self.vm("show", "../../elsewhere", rejected=True)
        self.vm("create", self.img, "--name", "two\nlines", rejected=True)
        self.vm("create", self.img, "--memory", "8", rejected=True)
        self.vm("create", self.img, "--cpus", "0", rejected=True)
        self.vm("create", self.img, "--disk", "2049", rejected=True)
        self.vm("create", self.img, "--network", "bridge", rejected=True)
        row = self.vm("create", self.img)
        ident = row["id"]
        self.assertEqual(row["name"], "Hello world")
        self.assertEqual(row["disk_bytes"], len(guest()))
        self.assertEqual(row["network"], "off")
        self.assertRegex(ident, r"^[a-f0-9]{32}$")
        self.assert_same_machine(self.vm("show", ident), row)
        self.assertEqual(self.library.stat().st_mode & 0o077, 0)
        self.assertEqual((self.library / ident / "disk").read_bytes(), self.img.read_bytes())
        self.img.write_bytes(bytes(1024))
        self.assertEqual((self.library / ident / "disk").read_bytes(), guest())
        edited = self.vm("configure", ident, "--name", "Example", "--cpus", "1", "--network", "nat",
                         "--if-revision", row["revision"])
        self.assertEqual(edited["name"], "Example")
        self.assertNotEqual(edited["revision"], row["revision"])
        self.vm("trash", ident, "--if-revision", row["revision"], rejected=True)
        self.vm("purge", ident, "--yes", "--if-revision", edited["revision"], rejected=True)
        removed = self.vm("trash", ident)
        self.assertEqual(self.vm("list"), [])
        entry, = self.vm("list", "--trash")
        self.assert_same_machine(entry, removed)
        self.vm("start", ident, rejected=True)
        self.assertEqual(self.vm("restore", ident)["name"], "Example")
        again = self.vm("trash", ident)
        self.vm("purge", ident, "--yes", "--if-revision", removed["revision"], rejected=True)
        self.vm("purge", ident, "--yes", rejected=True)
        self.vm("purge", ident, "--if-revision", again["revision"], rejected=True)
        self.vm("purge", ident, "--yes", "--if-revision", again["revision"])
        self.assertFalse((self.library / ident).exists())
        self.assertEqual(self.img.read_bytes(), bytes(1024))

    def test_files_restore_and_duplicate_names(self):
        data = self.home / "data + 50%"
        self.env["XDG_DATA_HOME"] = str(data)
        files, info = data / "Trash/files", data / "Trash/info"
        ids = [self.vm("create", self.img, "--name", ".Try / Linux")["id"] for _ in range(2)]
        for ident in ids:
            self.vm("trash", ident)
        entries = sorted(files.iterdir())
        self.assertEqual([p.name for p in entries], ["Try ∕ Linux (Virtual Machine)", "Try ∕ Linux 2 (Virtual Machine)"])
        self.assertEqual({item["id"] for item in self.vm("list", "--trash")}, set(ids))
        for ident, entry in zip(ids, entries):
            original = data / "lumenstep/virtual-machines" / ident
            self.assertFalse(original.exists())
            metadata = info / (entry.name + ".trashinfo")
            header, path, date = metadata.read_text().splitlines()
            self.assertEqual(header, "[Trash Info]")
            self.assertTrue(date.startswith("DeletionDate="))
            self.assertIn("data%20%2B%2050%25", path)
            self.assertEqual(unquote(path[5:]), str(original))
            # Files only knows how to rename. No registry or VM process involved.
            inode = (entry / "disk").stat().st_ino
            entry.rename(original)
            metadata.unlink()
            row = self.vm("show", ident)
            self.assertEqual(row["trashed"], 0)
            self.assertEqual((original / "disk").stat().st_ino, inode)
            self.assertEqual((original / "disk").read_bytes(), guest())
        self.assertEqual(self.vm("list", "--trash"), [])
        self.assertEqual(len(self.vm("list")), 2)

    def test_trash_safety(self):
        ident = self.vm("create", self.img)["id"]
        original = self.library / ident
        trash = self.home / "data/Trash"
        trash.symlink_to(self.home)
        self.vm("trash", ident, rejected=True)
        self.assertTrue((original / "disk").is_file())
        self.assertFalse((self.home / "files").exists())
        trash.unlink()
        row = self.vm("trash", ident)
        entry, = (trash / "files").iterdir()
        metadata, = (trash / "info").iterdir()
        self.assert_same_machine(self.vm("show", ident), row)
        original.mkdir(mode=0o700)
        self.vm("restore", ident, rejected=True)
        original.rmdir()
        self.assertTrue(metadata.exists())
        text = metadata.read_text()
        metadata.write_text(text.replace(ident, "0" * 32))
        self.assertEqual(self.vm("list", "--trash"), [])
        self.vm("restore", "0" * 32, rejected=True)
        metadata.write_text(text)
        row = self.vm("show", ident)
        (entry / "disk").write_bytes(b"new disk")
        self.vm("purge", ident, "--yes", "--if-revision", row["revision"], rejected=True)
        row = self.vm("show", ident)
        (entry / "disc.iso").symlink_to(self.img)
        self.vm("purge", ident, "--yes", "--if-revision", row["revision"], rejected=True)
        self.assertEqual(self.img.read_bytes(), guest())
        (entry / "disc.iso").unlink()
        (entry / "unexpected").touch()
        self.assertEqual(self.vm("list", "--trash"), [])
        self.assertEqual((entry / "disk").read_bytes(), b"new disk")
        (entry / "unexpected").unlink()
        with (entry / "lease").open() as lease:
            fcntl.flock(lease, fcntl.LOCK_EX)
            self.vm("restore", ident, rejected=True)
        self.vm("restore", ident)
        self.assertFalse(metadata.exists())

    def test_move_previously_hidden_machine(self):
        ident = self.vm("create", self.img)["id"]
        config = self.library / ident / "machine.json"
        config.write_text(json.dumps(dict(json.loads(config.read_bytes()), trashed=1700000000)))
        row, = self.vm("list", "--trash")
        self.assertTrue(config.exists())
        self.vm("trash", ident, "--if-revision", row["revision"])
        self.assertFalse(config.exists())
        self.assertEqual(self.vm("show", ident)["trashed"], 1700000000)
        self.vm("restore", ident)
        self.assertEqual(json.loads(config.read_bytes())["trashed"], 0)

    def test_restore_point_and_automatic_recovery(self):
        row = self.vm("create", self.img, "--name", "Clean Linux", "--network", "nat", "--memory", "512")
        ident = row["id"]
        folder = self.library / ident
        self.assertEqual(row["points"], [])
        self.assertGreaterEqual(row["storage_bytes"], row["disk_allocated_bytes"])
        self.assertEqual(row["disk_allocated_bytes"], (folder / "disk").stat().st_blocks * 512)
        self.assertNotIn("active", row)
        self.vm("save-point", ident, "--name", "   ", rejected=True)
        (folder / "variables").write_bytes(b"UEFI original")
        self.vm("save-point", ident, "--name", "Old review", "--if-revision", row["revision"], rejected=True)
        row = self.vm("save-point", ident, "--name", "Fresh install")
        point, = self.vm("points", ident)
        self.assertFalse(point["automatic"])
        self.assertEqual(row["points"], [point])
        self.assertNotIn("slot", point)
        self.assertGreater(row["points_bytes"], 0)
        self.assertEqual(row["points_bytes"], point["storage_bytes"])
        self.assertEqual(row["storage_bytes"], sum(p.stat().st_blocks * 512 for p in folder.iterdir()))
        # Make a guest edit, change firmware state and explicitly revoke network access.
        (folder / "disk").write_bytes(b"X" * len(guest()))
        (folder / "variables").write_bytes(b"UEFI changed")
        changed = self.vm("configure", ident, "--name", "My Linux", "--network", "off", "--memory", "1024")
        restore = ("restore-point", ident, "--point", point["id"])
        self.vm(*restore, "--yes", "--if-revision", row["revision"], rejected=True)
        self.vm(*restore, "--if-revision", changed["revision"], rejected=True)
        self.vm(*restore, "--yes", rejected=True)
        restored = self.vm(*restore, "--yes", "--if-revision", changed["revision"])
        self.assertEqual((restored["network"], restored["name"], restored["memory"]), ("off", "My Linux", 512))
        previous, original = restored["points"]
        self.assertTrue(previous["automatic"])
        self.assertEqual(original, point)
        self.assertEqual(restored["id"], ident)
        self.assertEqual(restored["state"], "stopped")
        def active(name):
            return folder / (name + "-" + json.loads((folder / "machine.json").read_bytes())["active"])
        self.assertEqual(active("disk").read_bytes(), guest())
        self.assertEqual(active("variables").read_bytes(), b"UEFI original")
        # Going back to the pre-restore state can itself be undone.
        undo = self.vm("restore-point", ident, "--point", previous["id"], "--yes",
                       "--if-revision", restored["revision"])
        self.assertEqual(undo["memory"], 1024)
        self.assertEqual(active("disk").read_bytes(), b"X" * len(guest()))
        self.assertEqual(active("variables").read_bytes(), b"UEFI changed")
        self.assertEqual(len(undo["points"]), 3)
        delete = ("delete-point", ident, "--point", previous["id"])
        self.vm(*delete, "--yes", "--if-revision", restored["revision"], rejected=True)
        self.vm(*delete, "--if-revision", undo["revision"], rejected=True)
        updated = self.vm(*delete, "--yes", "--if-revision", undo["revision"])
        self.assertEqual(len(updated["points"]), 2)
        self.assertFalse((folder / "disk").exists())  # base belonged only to the removed point
        self.assertEqual(active("disk").read_bytes(), b"X" * len(guest()))
        self.assertFalse((folder / ".point-transaction").exists())
        self.vm("trash", ident)
        self.assertEqual(self.vm("restore", ident)["points"], updated["points"])
        removed = self.vm("trash", ident)
        self.vm("purge", ident, "--yes", "--if-revision", removed["revision"])
        self.assertEqual(self.vm("list", "--trash"), [])
        self.assertEqual(self.img.read_bytes(), guest())

    def test_duplicate_current_or_point(self):
        src = self.vm("create", self.img, "--network", "nat")
        ident = src["id"]
        folder = self.library / ident
        first = self.vm("save-point", ident, "--name", "Before update")
        point, = first["points"]
        (folder / "disk").write_bytes(b"Y" * len(guest()))
        stale = ("duplicate", ident, "--name", "Copy", "--if-revision", first["revision"])
        self.vm(*stale, rejected=True)
        current = self.vm("show", ident)
        copy = self.vm("duplicate", ident, "--name", "Copy", "--if-revision", current["revision"])
        old = self.vm("duplicate", ident, "--name", "Copy", "--point", point["id"])
        self.assertEqual(len({ident, copy["id"], old["id"]}), 3)
        self.assertEqual(self.vm("show", ident)["network"], "nat")
        for machine, expected in ((copy, b"Y" * len(guest())), (old, guest())):
            self.assertEqual((machine["state"], machine["network"], machine["points"]), ("stopped", "off", []))
            path = self.library / machine["id"] / "disk"
            self.assertEqual(path.read_bytes(), expected)
            self.assertEqual(path.stat().st_nlink, 1)
        (self.library / old["id"] / "disk").write_bytes(b"Z" * len(guest()))
        self.assertEqual((folder / "disk").read_bytes(), b"Y" * len(guest()))
        self.vm("duplicate", ident, "--name", "No", "--point", "../disk", rejected=True)
        self.vm("delete-point", ident, "--point", "0" * 32, "--yes",
                "--if-revision", current["revision"], rejected=True)
        self.assertEqual(self.vm("show", ident)["revision"], current["revision"])

    def test_sparse_restore_and_boot(self):
        iso = self.home / "Install.iso"
        iso.write_bytes(bytes(32769) + b"CD001" + bytes(2042))
        row = self.vm("create", iso, "--disk", "32", "--memory", "512")
        ident = row["id"]
        self.assertLess(row["storage_bytes"], 1024 * 1024)
        self.assertEqual(row["disk_bytes"], 32 << 30)
        saved = self.vm("save-point", ident, "--name", "Installer")
        self.assertLess(saved["points_bytes"], 1024 * 1024)
        point = saved["points"][0]["id"]
        changed = self.vm("eject", ident)
        restored = self.vm("restore-point", ident, "--point", point,
                           "--if-revision", changed["revision"], "--yes")
        self.assertEqual(restored["media"], iso.name)
        # Real QEMU must attach the new active disk and UEFI variables, never a saved point.
        self.vm("start", ident)
        for args in [("save-point", "--name", "Busy"), ("duplicate", "--name", "Busy"),
                     ("restore-point", "--point", point, "--yes")]:
            live = self.vm("show", ident)
            self.vm(args[0], ident, *args[1:], "--if-revision", live["revision"], rejected=True)
        self.vm("force-off", ident, "--yes")
        folder = self.library / ident
        active = json.loads((folder / "machine.json").read_bytes())["active"]
        self.assertTrue((folder / ("variables-" + active)).is_file())
        self.assertFalse((folder / "variables").exists())
        result = self.run_cli("duplicate", ident, "--name", "Test", "--point", point, "--progress")
        self.assertEqual(result.returncode, 0, result.stdout)
        reports = [json.loads(line) for line in result.stderr.splitlines()]
        self.assertEqual(len({r["total"] for r in reports}), 1)
        self.assertEqual(reports[-1]["done"], reports[-1]["total"])
        copy = json.loads(result.stdout)
        self.assertEqual(copy["disk_bytes"], 32 << 30)
        self.assertLess(copy["storage_bytes"], 1024 * 1024)
        self.assertEqual((self.library / copy["id"] / "disc.iso").read_bytes(), iso.read_bytes())

    def test_interrupted_point_transaction(self):
        from unittest.mock import patch
        from types import SimpleNamespace
        with patch.dict(os.environ, self.env):
            engine = runpy.run_path(str(CLI))
        ident = self.vm("create", self.img)["id"]
        folder = self.library / ident
        saved = self.vm("save-point", ident, "--name", "Fresh")
        raw = (folder / "machine.json").read_bytes()
        config = json.loads(raw)
        point = config["points"][0]
        args = SimpleNamespace(command="restore-point", point=point["id"], progress=False, yes=True,
                               if_revision=saved["revision"])
        before = set(folder.iterdir())
        with patch("shutil.disk_usage", return_value=SimpleNamespace(free=256 << 20)):
            with self.assertRaisesRegex(ValueError, "Free some space"):
                engine["point_action"](folder, config, args)
        # Simulate failure after publishing the copy, before switching the manifest.
        def interrupted(*_):
            raise OSError("Injected write error")
        with patch.dict(engine["commit_slot"].__globals__, {"save": interrupted}):
            with self.assertRaises(OSError):
                engine["point_action"](folder, config, args)
        self.assertEqual((folder / "machine.json").read_bytes(), raw)
        self.assertEqual(set(folder.iterdir()), before)
        # Fail after the atomic switch. Reopening finishes cleanup, keeping both generations.
        with patch.dict(engine["commit_slot"].__globals__, {"finish_slot": lambda *_: None}):
            engine["point_action"](folder, config, args)
        self.assertTrue((folder / ".point-transaction").exists())
        self.assertEqual(len(self.vm("show", ident)["points"]), 2)
        self.assertFalse((folder / ".point-transaction").exists())

    def full_library(self, before):
        """The library that before() makes, on a real, small file system filled to its last byte."""
        room = shutil.disk_usage("/dev/shm")
        if room.total > 256 << 20 or room.free < 16 << 20:
            self.skipTest("needs a small /dev/shm")
        before()
        small = tempfile.TemporaryDirectory(prefix="vm-full-", dir="/dev/shm")
        self.addCleanup(small.cleanup)
        shutil.copytree(self.home / "data", small.name, dirs_exist_ok=True)
        self.env["XDG_DATA_HOME"] = small.name
        self.library = Path(small.name) / "lumenstep/virtual-machines"
        with (Path(small.name) / "photos").open("wb", buffering=0) as out, contextlib.suppress(OSError):
            while out.write(b"X" * (1 << 20)):
                pass
        self.assertEqual(shutil.disk_usage(small.name).free, 0)
        return small.name

    def test_delete_point_on_a_full_disk(self):
        def machine():
            with self.img.open("ab") as image:
                image.write(b"X" * (4 << 20))
            self.vm("save-point", self.vm("create", self.img)["id"], "--name", "Before the update")
        small = self.full_library(before=machine)
        saved, = self.vm("list")
        ident = saved["id"]
        self.vm("configure", ident, "--name", "No room", rejected=True)
        point, = saved["points"]
        after = self.vm("delete-point", ident, "--point", point["id"], "--yes", "--if-revision", saved["revision"])
        self.assertEqual(after["points"], [])
        self.assertGreaterEqual(shutil.disk_usage(small).free, 3 << 20)
        self.assertEqual({path.name for path in (self.library / ident).iterdir()}, {"machine.json", "lease", "disk"})
        self.assertEqual(self.vm("configure", ident, "--name", "Room again")["name"], "Room again")

    def test_trash_on_a_full_disk(self):
        small = self.full_library(before=lambda: self.vm("create", self.img)["id"])
        ident, = (row["id"] for row in self.vm("list"))
        row = self.vm("show", ident)
        refused = self.vm("trash", ident, rejected=True)
        self.assertTrue(refused["full"])
        self.assertIn("still here", refused["error"])
        self.assertEqual(list((Path(small) / "Trash").glob("info/*")), [])
        self.assert_same_machine(self.vm("show", ident), row)
        # Deleting it needs no room, only an answer about this very machine.
        self.vm("purge", ident, "--yes", rejected=True)
        self.vm("purge", ident, "--yes", "--if-revision", "0" * 32, rejected=True)
        self.assertEqual(self.vm("purge", ident, "--yes", "--if-revision", row["revision"]), dict(id=ident, deleted=True))
        self.assertEqual(self.vm("list"), [])
        self.assertEqual([p.name for p in self.library.iterdir() if ident in p.name], [])
        self.assertGreater(shutil.disk_usage(small).free, 0)

    def test_interrupted_point_deletion(self):
        from unittest.mock import patch
        from types import SimpleNamespace
        with patch.dict(os.environ, self.env):
            engine = runpy.run_path(str(CLI))
        ident = self.vm("create", self.img)["id"]
        folder = self.library / ident
        (folder / "variables").write_bytes(b"UEFI")
        self.vm("save-point", ident, "--name", "Kept")

        def stopped(*_):
            raise KeyboardInterrupt
        def full(*_):
            raise OSError(errno.ENOSPC, "No space left on device")
        # Stopped right after it began, after the space was freed, and with the space taken again at once.
        for name, stand_in in (("finish_retired", stopped), ("save", stopped), ("save", full)):
            saved = self.vm("save-point", ident, "--name", "Unneeded")
            config = json.loads((folder / "machine.json").read_bytes())
            args = SimpleNamespace(command="delete-point", point=saved["points"][0]["id"], yes=True,
                                   if_revision=saved["revision"])
            with patch.dict(engine["point_action"].__globals__, {name: stand_in}):
                if stand_in is full:
                    self.assertEqual([p["name"] for p in engine["point_action"](folder, config, args)["points"]], ["Kept"])
                else:
                    with self.assertRaises(KeyboardInterrupt):
                        engine["point_action"](folder, config, args)
            self.assertEqual(len(list(folder.glob(".deleting-*"))), 1)
            self.assertEqual([p["name"] for p in self.vm("show", ident)["points"]], ["Kept"])
            self.assertEqual(list(folder.glob(".deleting-*")), [])
            self.assertEqual(len(list(folder.glob("disk*"))), 2)
            self.assertEqual(len(list(folder.glob("variables*"))), 2)
        self.assertEqual((folder / "disk").read_bytes(), guest())

    def test_point_cancel_and_tampering(self):
        with self.img.open("ab") as src:
            for _ in range(48):
                src.write(b"X" * (1024 * 1024))
        row = self.vm("create", self.img)
        ident = row["id"]
        with subprocess.Popen([CLI, "--json", "save-point", ident, "--name", "Large", "--progress"],
                              env=self.env, stdout=subprocess.PIPE, stderr=subprocess.PIPE) as transfer:
            first = json.loads(transfer.stderr.readline())
            transfer.terminate()
            out, _ = transfer.communicate(timeout=10)
        self.assertLess(first["done"], first["total"])
        self.assertIn("canceled", json.loads(out)["error"])
        self.assertEqual(self.vm("points", ident), [])
        self.assertEqual(list(self.library.iterdir()), [self.library / ident])
        saved = self.vm("save-point", ident, "--name", "Clean")
        point, = saved["points"]
        disk, = (self.library / ident).glob("disk-*")
        disk.unlink()
        disk.symlink_to(self.img)
        self.vm("delete-point", ident, "--point", point["id"], "--if-revision", saved["revision"],
                "--yes", rejected=True)
        self.vm("duplicate", ident, "--point", point["id"], "--name", "Unsafe", rejected=True)
        self.vm("trash", ident, rejected=True)
        self.assertTrue(self.img.exists())

    def test_unsafe_images_and_source_replacement(self):
        info = self.img.lstat()
        identity = f"{info.st_dev}:{info.st_ino}:{info.st_size}:{info.st_mtime_ns}:{info.st_ctime_ns}"
        os.rename(self.img, self.home / "old.img")
        self.img.write_bytes(guest())
        self.vm("create", self.img, "--if-source", identity, rejected=True)
        link = self.home / "link.img"
        link.symlink_to(self.img)
        self.vm("create", link, rejected=True)
        fifo = self.home / "pipe.raw"
        os.mkfifo(fifo)
        self.vm("create", fifo, rejected=True)
        bad = self.home / "bad.qcow2"
        for backing, encryption, flags in ((4096, 0, 0), (0, 1, 0), (0, 0, 4)):
            header = bytearray(512)
            struct.pack_into(">4sIQIIQI", header, 0, b"QFI\xfb", 3, backing, 0, 16, 1024, encryption)
            struct.pack_into(">Q", header, 72, flags)
            bad.write_bytes(header)
            self.vm("create", bad, rejected=True)
        self.assertEqual(self.vm("list"), [])

    def test_import_space_reserve(self):
        from unittest.mock import patch
        from types import SimpleNamespace
        engine = runpy.run_path(str(CLI))
        with patch("shutil.disk_usage", return_value=SimpleNamespace(free=256 << 20)):
            with self.assertRaisesRegex(ValueError, "Free some space"):
                engine["check_space"](self.home, 512)

    def test_cancel_copy(self):
        with self.img.open("ab") as src:
            block = b"X" * (1024 * 1024)
            for _ in range(48):
                src.write(block)
        with subprocess.Popen([CLI, "--json", "create", self.img, "--progress"], env=self.env,
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE) as transfer:
            first = json.loads(transfer.stderr.readline())
            transfer.terminate()
            out, _ = transfer.communicate(timeout=10)
        self.assertLess(first["done"], first["total"])
        self.assertNotEqual(transfer.returncode, 0)
        self.assertIn("canceled", json.loads(out)["error"])
        self.assertFalse(list(self.library.iterdir()))
        self.assertEqual(self.img.stat().st_size, first["total"])

    def test_broken_and_busy_machines(self):
        row = self.vm("create", self.img)
        other = self.vm("create", self.img)
        first = self.library / row["id"]
        (first / "machine.json").write_text("{")
        self.assert_same_machine(next(r for r in self.vm("list") if r["id"] == other["id"]), other)
        self.vm("start", row["id"], rejected=True)
        folder = self.library / other["id"]
        # A missing socket while the worker holds the lease never means stopped.
        with (folder / "lease").open("a") as lease:
            fcntl.flock(lease, fcntl.LOCK_EX)
            self.vm("trash", other["id"], rejected=True)
            self.vm("start", other["id"], rejected=True)
            self.assertEqual({r["state"] for r in self.vm("list")}, {"unavailable"})
        (folder / "disk").unlink()
        (folder / "disk").symlink_to(self.img)
        self.vm("start", other["id"], rejected=True)
        # Remove the deliberately broken test entry so the cleanup can verify no worker survives.
        (first / "machine.json").write_text((folder / "machine.json").read_text())

    def worker(self, row):
        with socket.socket(socket.AF_UNIX) as sock:
            sock.connect(row["vnc"])
            return struct.unpack("3i", sock.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, 12))[0]

    def test_machine_that_stops_answering(self):
        # The host was too busy, or QEMU hangs. The machine keeps its name,
        # nothing calls it stopped, and it can still be forced off.
        ident = self.vm("create", self.img, "--memory", "512", "--name", "Tax Forms")["id"]
        other = self.vm("start", self.vm("create", self.img, "--memory", "512")["id"])
        pid = self.worker(self.vm("start", ident))
        os.kill(pid, signal.SIGSTOP)
        row = next(r for r in self.vm("list") if r["id"] == ident)
        self.assertEqual((row["name"], row["state"]), ("Tax Forms", "unavailable"))
        self.assertTrue(row["revision"])
        self.assertIn("answering", self.vm("shutdown", ident, rejected=True)["error"])
        self.vm("trash", ident, rejected=True)
        self.vm("start", ident, rejected=True)
        self.vm("force-off", ident, rejected=True)
        self.assertEqual(self.vm("force-off", ident, "--yes", "--if-revision", row["revision"])["state"], "stopped")
        self.assertEqual(self.vm("show", other["id"])["state"], "running")
        self.assertEqual(self.vm("start", ident)["state"], "running")

    def test_guest_that_sleeps_is_running(self):
        engine = runpy.run_path(str(CLI))
        monitor = engine["Monitor"].__new__(engine["Monitor"])
        for status, state in (("suspended", "running"), ("io-error", "paused"), ("internal-error", "unavailable")):
            monitor.call = lambda _, status=status: {"status": status}
            self.assertEqual(monitor.state(), state)

    def test_what_a_power_cut_leaves(self):
        ident = self.vm("create", self.img)["id"]
        folder = self.library / ident
        for name in (".saving-ab12cd_9", "tmpab12cd_9"):
            (folder / name).write_text("{")
        (folder / "tmp notes").write_text("mine")
        self.vm("save-point", ident, "--name", "First", rejected=True)  # Never remove what we did not make.
        self.assertEqual({p.name for p in folder.iterdir()} & {".saving-ab12cd_9", "tmpab12cd_9", "tmp notes"}, {"tmp notes"})
        (folder / "tmp notes").unlink()
        self.vm("save-point", ident, "--name", "First")
        old, fresh, busy = (self.library / f".{kind}-ab12cd_9" for kind in ("import", "duplicate", "point"))
        for stage in (old, fresh, busy):
            stage.mkdir(mode=0o700)
            (stage / "disk").write_bytes(bytes(4096))
        for stage in (old, busy):
            os.utime(stage, (time.time() - 7200,) * 2)
        with contextlib.closing(DirectoryLock(busy)):
            self.vm("list")
            self.assertEqual([p.exists() for p in (old, fresh, busy)], [False, True, True])
        self.vm("trash", ident)

    def test_a_long_copy_does_not_hold_up_the_library(self):
        copying = self.vm("create", self.img, "--name", "Being copied")["id"]
        self.vm("create", self.img, "--name", "Ready")
        with contextlib.closing(DirectoryLock(self.library / copying)):
            began = time.monotonic()
            states = {row["name"]: row["state"] for row in self.vm("list")}
            self.assertLess(time.monotonic() - began, 5)
            self.assertEqual(states, {"Being copied": "busy", "Ready": "stopped"})
        self.assertEqual(self.vm("show", copying)["state"], "stopped")

    def test_full_disk_after_a_power_action(self):
        from unittest.mock import patch
        ident = self.vm("create", self.img, "--memory", "512")["id"]
        self.vm("start", ident)
        with patch.dict(os.environ, self.env):
            engine = runpy.run_path(str(CLI))

        def full(*_):
            raise OSError(errno.ENOSPC, "No space left on device")
        args = argparse.Namespace(command="pause", if_revision=None, yes=False)
        with patch.dict(engine["action"].__globals__, {"save": full}):
            self.assertEqual(engine["machine"](self.library / ident, args)["state"], "paused")
        shown = self.vm("show", ident)
        self.assertEqual(self.vm("resume", ident, "--if-revision", shown["revision"])["state"], "running")

    def test_uefi_and_disc(self):
        image = self.home / "Test, disc.iso"
        image.write_bytes(bytes(32769) + b"CD001" + bytes(2042))
        result = self.run_cli("create", image, "--memory", "512", "--disk", "8", "--progress")
        self.assertEqual(result.returncode, 0)
        last = json.loads(result.stderr.splitlines()[-1])
        self.assertEqual(last["done"], image.stat().st_size)
        self.assertEqual(last["done"], last["total"])
        row = json.loads(result.stdout)
        ident = row["id"]
        folder = self.library / ident
        self.assertEqual(row["firmware"], "uefi")
        self.assertEqual(row["disk_bytes"], 8 << 30)
        self.assertEqual((folder / "disk").stat().st_size, 8 << 30)
        self.assertEqual((folder / "disc.iso").stat().st_mode & 0o222, 0)
        image.unlink()
        self.assertEqual(self.vm("start", ident)["state"], "running")
        self.assertEqual(self.vm("eject", ident)["media"], "")
        self.vm("insert", ident, rejected=True)
        self.vm("force-off", ident, "--yes")
        self.assertEqual(self.vm("insert", ident)["media"], image.name)

    def test_inspection_and_reviewed_import(self):
        from test_identify import iso
        source = self.home / "renamed.iso"
        host = self.vm("defaults")["arch"]
        source.write_bytes(iso(b"LUMENSTEP", f"LumenStep 0.11.0 {host}".encode(), (host,)))
        report = self.vm("inspect", source)
        self.assertTrue(report["compatible"])
        self.assertEqual(report["os"], "lumenstep")
        self.assertEqual(report["name"], "LumenStep 0.11.0")
        self.assertEqual(report["image_arch"], host)
        self.assertFalse(self.library.exists())
        other = "amd64" if host == "arm64" else "arm64"
        source.write_bytes(iso(boots=(other,)))
        cross = self.vm("inspect", source)
        self.assertTrue(cross["compatible"])
        self.assertEqual(cross["arch"], other)
        self.assertEqual(cross["supported_arches"], [other])
        self.assertIn("slower", cross["warning"])
        self.vm("inspect", source, "--if-source", report["source_id"], rejected=True)
        self.vm("create", source, "--if-source", report["source_id"], rejected=True)
        wrong = self.vm("inspect", source, "--arch", host)
        self.assertFalse(wrong["compatible"])
        self.vm("create", source, "--arch", host, rejected=True)
        source.write_bytes(iso(boots=("i386",)))
        report = self.vm("inspect", source)
        self.assertFalse(report["compatible"])
        self.assertIn("Choose", report["warning"])
        error = self.vm("create", source, rejected=True)
        self.assertEqual(error["error"], report["warning"])
        self.assertEqual(self.vm("list"), [])
        source.write_bytes(iso(b"Debian 13.8", boots=(host,)))
        report = self.vm("inspect", source)
        row = self.vm("create", source, "--if-source", report["source_id"], "--cpus", "1")
        self.assertEqual((row["name"], row["os"], row["cpus"]), ("Debian 13.8", "debian", 1))
        self.assertEqual(row["memory"], report["memory"])
        self.assertTrue(row["installer_attached"])
        self.assertTrue(any("internet" in tip for tip in row["boot_tips"]))
        self.assertEqual(self.vm("duplicate", row["id"], "--name", "Copy")["os"], "debian")

    def test_live_installer_respects_guest_lock(self):
        from unittest.mock import Mock
        monitor = Mock()
        disc = {"device": "optical", "locked": True, "inserted": {"ro": True}}
        monitor.call.return_value = [disc]
        with self.assertRaisesRegex(ValueError, "still using"):
            Monitor.eject(monitor)
        monitor.call.assert_called_once_with("query-block")
        monitor.reset_mock()
        disc.pop("inserted")
        Monitor.eject(monitor)
        monitor.call.assert_called_once_with("query-block")

    def test_finish_install(self):
        from test_identify import iso
        source = self.home / "Installer.iso"
        source.write_bytes(iso())
        row = self.vm("create", source, "--memory", "512")
        ident = row["id"]
        folder = self.library / ident
        self.vm("finish-install", ident, "--yes", rejected=True)
        self.vm("finish-install", ident, "--if-revision", row["revision"], rejected=True)
        # A disk change during a review invalidates its consent.
        with (folder / "disk").open("r+b") as stream:
            stream.write(guest())
        self.vm("finish-install", ident, "--if-revision", row["revision"], "--yes", rejected=True)
        self.assertTrue(self.vm("show", ident)["installer_attached"])
        row = self.vm("show", ident)
        live = self.vm("finish-install", ident, "--if-revision", row["revision"], "--yes")
        self.assertEqual((live["state"], live["media"], live["network"]), ("running", "", "off"))
        self.assertFalse(live["installer_attached"])
        self.assertEqual(source.read_bytes(), (folder / "disc.iso").read_bytes())
        self.vm("finish-install", ident, "--if-revision", live["revision"], "--yes", rejected=True)
        self.vm("force-off", ident, "--yes")
        inserted = self.vm("insert", ident)
        self.assertTrue(inserted["installer_attached"])
        # If a launch fails, leave the installer attached for a retry.
        disk = folder / "disk"
        disk.rename(folder / "moved")
        revised = self.vm("show", ident)
        self.vm("finish-install", ident, "--if-revision", revised["revision"], "--yes", rejected=True)
        self.assertTrue(self.vm("show", ident)["installer_attached"])
        (folder / "moved").rename(disk)

    def test_catalog_download_to_private_disk(self):
        from unittest.mock import patch
        from types import SimpleNamespace
        import hashlib
        from test_catalog import Response
        from test_identify import iso
        catalog = self.vm("catalog")
        host = self.vm("defaults")["arch"]
        other = "amd64" if host == "arm64" else "arm64"
        self.assertFalse(self.library.exists())
        self.assertEqual({entry["arch"] for entry in catalog}, {"amd64", "arm64"})
        self.assertEqual(catalog[0]["arch"], host)
        self.assertTrue(all(entry["arch"] == other for entry in self.vm("catalog", "--arch", other)))
        self.vm("download", next(e["id"] for e in catalog if e["arch"] == other), "--arch", host, rejected=True)
        self.vm("download", "https://publisher.invalid/injected.iso", rejected=True)
        self.vm("download", catalog[0]["id"], "--if-digest", "0" * 64, rejected=True)
        self.assertEqual(self.vm("list"), [])
        data = iso(b"Installer")
        entry = dict(catalog[0], size=len(data), sha256=hashlib.sha256(data).hexdigest())
        entry.pop("sha512", None)
        with patch.dict(os.environ, self.env):
            engine = runpy.run_path(str(CLI))
        settings = dict(name="Trial", arch=None, network=None, memory=None, cpus=None, firmware=None, disk=None)
        args = SimpleNamespace(command="download", slug=entry["id"], if_digest=entry["sha256"],
                               progress=False, **settings)
        with patch.object(engine["vm_catalog"], "catalog", return_value=[entry]), \
                patch.object(engine["vm_catalog"], "_open_image", side_effect=[Response(bytes(len(data))), Response(data)]), \
                patch("signal.signal"):
            with self.assertRaisesRegex(ValueError, "checksum"):
                engine["create"](args)
            self.assertFalse(list(self.library.iterdir()))
            row = engine["create"](args)
        folder = self.library / row["id"]
        self.assertEqual({"disc.iso", "disk", "machine.json"}, {p.name for p in folder.iterdir()})
        self.assertEqual((folder / "disc.iso").read_bytes(), data)
        self.assertEqual((folder / "disc.iso").stat().st_mode & 0o777, 0o400)
        self.assertEqual((row["state"], row["network"], row["name"]), ("stopped", "off", "Trial"))
        self.assertEqual(row["disk"], entry["disk"])
        self.assertTrue(row["installer_attached"])

    def test_qcow2(self):
        image = self.home / "Test.qcow2"
        subprocess.run(["qemu-img", "create", "-q", "-f", "qcow2", image, "7G"], env=self.env, check=True)
        row = self.vm("create", image, "--memory", "512")
        self.assertEqual(row["disk"], 7)
        image.unlink()
        saved = self.vm("save-point", row["id"], "--name", "Blank disk")
        selected = saved["points"][0]["id"]
        restored = self.vm("restore-point", row["id"], "--point", selected,
                           "--if-revision", saved["revision"], "--yes")
        self.assertEqual(restored["disk_bytes"], 7 << 30)
        self.assertLess(restored["storage_bytes"], 5 << 20)
        self.assertEqual(self.vm("start", row["id"])["state"], "running")

    def test_runtime_fallback_and_nat(self):
        self.env["XDG_RUNTIME_DIR"] = str(self.home / ("x" * 100))
        row = self.vm("create", self.img, "--memory", "512", "--network", "nat")
        ident = row["id"]
        live = self.vm("start", ident)
        runtime = Path(live["vnc"]).parent
        self.assertLess(len(os.fsencode(live["vnc"])), 108)
        self.assertEqual(runtime.stat().st_mode & 0o077, 0)
        self.env["XDG_RUNTIME_DIR"] = str(self.home / "other-session")
        self.assert_same_machine(self.vm("show", ident), live)
        monitor = Monitor(runtime / "qmp", ident)
        try:
            network = monitor.call("human-monitor-command", **{"command-line": "info network"})
            self.assertIn("type=user", network)
        finally:
            monitor.close()
        self.vm("force-off", ident, "--yes")
        for name in ("vnc", "qmp"):
            (runtime / name).unlink(missing_ok=True)
        runtime.rmdir()

    def test_exchange_permissions_and_review(self):
        row = self.vm("create", self.img, "--memory", "512")
        ident = row["id"]
        self.assertEqual((row["clipboard"], row["files"]), (False, False))
        live = self.vm("start", ident)
        channel = Path(live["vnc"]).with_name("exchange")
        self.assertFalse(channel.exists())
        receive = ("receive-text", ident)
        disabled = self.vm(*receive, "--yes", "--if-revision", live["revision"], rejected=True)
        self.assertIn("turn on sharing", disabled["error"])
        self.vm("configure", ident, "--clipboard", "on", rejected=True)

        self.vm("force-off", ident, "--yes")
        row = self.vm("configure", ident, "--clipboard", "on")
        self.assertEqual((row["clipboard"], row["files"]), (True, False))
        live = self.vm("start", ident)
        channel = Path(live["vnc"]).with_name("exchange")
        self.assertTrue(channel.is_socket())
        self.assertEqual(channel.parent.stat().st_mode & 0o077, 0)
        monitor = Monitor(channel.with_name("qmp"), ident)
        try:
            self.assertIn("exchange", {device["label"] for device in monitor.call("query-chardev")})
        finally:
            monitor.close()
        for confirmation in (("--yes",), ("--if-revision", live["revision"])):
            unreviewed = self.vm(*receive, *confirmation, rejected=True)
            self.assertIn("Confirm this transfer", unreviewed["error"])
        file_disabled = self.vm("send-file", ident, "--path", self.img, "--if-source", "unused",
                                "--yes", "--if-revision", live["revision"], rejected=True)
        self.assertIn("turn on sharing", file_disabled["error"])
        absent = self.vm(*receive, "--yes", "--if-revision", live["revision"], rejected=True)
        self.assertIn("spice-vdagent", absent["error"])

        self.vm("force-off", ident, "--yes")
        restarted = self.vm("start", ident)
        self.assertNotEqual(restarted["revision"], live["revision"])
        stale = self.vm(*receive, "--yes", "--if-revision", live["revision"], rejected=True)
        self.assertIn("Review the transfer again", stale["error"])

    def test_exchange_releases_machine_lock(self):
        row = self.vm("create", self.img, "--memory", "512", "--clipboard", "on")
        ident = row["id"]
        live = self.vm("start", ident)
        runtime = Path(live["vnc"]).parent
        command = [CLI, "--json", "receive-text", ident, "--yes", "--if-revision", live["revision"]]
        with subprocess.Popen(command, env=self.env, stdout=subprocess.PIPE, stderr=subprocess.PIPE) as job:
            directory = os.open(runtime, os.O_RDONLY | os.O_DIRECTORY)
            try:
                deadline = time.monotonic() + 3
                while time.monotonic() < deadline:
                    self.assertIsNone(job.poll())
                    try:
                        fcntl.flock(directory, fcntl.LOCK_EX | fcntl.LOCK_NB)
                    except BlockingIOError:
                        break
                    fcntl.flock(directory, fcntl.LOCK_UN)
                    time.sleep(0.01)
                else:
                    self.fail("the approved exchange never connected")
            finally:
                os.close(directory)

            duplicate = self.vm("receive-text", ident, "--yes", "--if-revision", live["revision"], rejected=True)
            self.assertIn("already in progress", duplicate["error"])
            current = self.vm("show", ident)
            self.assertEqual(current["state"], "running")
            self.assertEqual(self.vm("force-off", ident, "--yes")["state"], "stopped")
            stdout, stderr = job.communicate(timeout=5)
            self.assertEqual(job.returncode, 1)
            self.assertEqual(stderr, b"")
            self.assertIn("spice-vdagent", json.loads(stdout)["error"])


    @unittest.skipUnless(platform.machine() == "x86_64", "The boot sector fixture uses BIOS")
    def test_boot_input_races_and_lifecycle(self):
        with self.img.open("ab") as image:
            image.truncate(1024 * 1024)
        row = self.vm("create", self.img, "--firmware", "bios", "--memory", "512")
        ident = row["id"]
        with concurrent.futures.ThreadPoolExecutor(2) as pool:
            starts = list(pool.map(lambda _: self.run_cli("start", ident), range(2)))
        self.assertEqual(sorted(p.returncode for p in starts), [0, 1])
        live = self.vm("show", ident)
        self.assertEqual(live["state"], "running")
        self.assertIn(live["acceleration"], ("kvm", "tcg"))
        with socket.socket(socket.AF_UNIX) as vnc:
            vnc.settimeout(3)
            vnc.connect(live["vnc"])
            self.assertTrue(vnc.recv(12).startswith(b"RFB "))
        # Only the test knows how to inspect the synthetic guest's video memory.
        runtime = Path(live["vnc"]).parent
        monitor = Monitor(runtime / "qmp", ident)
        try:
            self.assertTrue(any(mouse["absolute"] for mouse in monitor.call("query-mice")))
            self.assertNotIn("type=nic", monitor.call("human-monitor-command",
                                                      **{"command-line": "info network"}))
            for _ in range(50):
                monitor.call("pmemsave", val=0xB8000, size=4000, filename="/control/text")
                text = (runtime / "text").read_bytes()[::2]
                if b"> z" in text:
                    break
                if b"Hello from your virtual machine!" in text:
                    monitor.call("send-key", keys=[dict(type="qcode", data="z")])
                time.sleep(.1)
            self.assertIn(b"> z", text)
        finally:
            monitor.close()
        for cmd in ("configure", "trash", "force-off"):
            self.vm(cmd, ident, rejected=True)
        self.assertEqual(self.vm("pause", ident, "--if-revision", live["revision"])["state"], "paused")
        self.vm("shutdown", ident, rejected=True)
        self.assertEqual(self.vm("resume", ident)["state"], "running")
        self.vm("force-off", ident, "--yes", "--if-revision", live["revision"], rejected=True)
        self.vm("shutdown", ident)
        self.assertEqual(self.vm("force-off", ident, "--yes")["state"], "stopped")
        new = self.vm("start", ident)
        self.assertNotEqual(new["revision"], live["revision"])
        self.vm("force-off", ident, "--yes", "--if-revision", live["revision"], rejected=True)

    def test_cross_architecture_create_and_boot(self):
        from test_identify import iso
        host = self.vm("defaults")["arch"]
        other = "arm64" if host == "amd64" else "amd64"
        if other == "arm64":
            self.vm("create", self.img, "--arch", "arm64", "--firmware", "bios", rejected=True)
        raw_row = self.vm("create", self.img, "--arch", other, "--memory", "512", "--cpus", "1")
        self.assertEqual((raw_row["arch"], raw_row["firmware"]), (other, "uefi"))
        raw_removed = self.vm("trash", raw_row["id"])
        self.vm("purge", raw_row["id"], "--yes", "--if-revision", raw_removed["revision"])

        source = self.home / f"Cross-{other}.iso"
        source.write_bytes(iso(b"CROSS", f"Debian 13 {other}".encode(), (other,)))
        row = self.vm("create", source, "--memory", "512", "--cpus", "1", "--disk", "4")
        self.assertEqual((row["arch"], row["firmware"], row["os"]), (other, "uefi", "debian"))
        if other == "amd64":
            self.assertTrue(any("Start as" in tip for tip in row["boot_tips"]))
        else:
            self.assertFalse(any("BIOS" in tip for tip in row["boot_tips"]))
        ident = row["id"]
        live = self.vm("start", ident)
        self.assertEqual((live["state"], live["arch"], live["acceleration"]), ("running", other, "tcg"))
        with socket.socket(socket.AF_UNIX) as vnc:
            vnc.settimeout(3)
            vnc.connect(live["vnc"])
            self.assertTrue(vnc.recv(12).startswith(b"RFB "))
        monitor = Monitor(Path(live["vnc"]).parent / "qmp", ident)
        try:
            self.assertEqual(monitor.call("query-status")["status"], "running")
        finally:
            monitor.close()
        self.vm("force-off", ident, "--yes")
        folder = self.library / ident
        variables = folder / "variables"
        self.assertTrue(variables.is_file())
        if other == "arm64":
            self.assertEqual(variables.stat().st_size, 64 * 1024 * 1024)
            self.assertLess(variables.stat().st_blocks * 512, 1024 * 1024)
        saved = self.vm("save-point", ident, "--name", "Cross arch point")
        point_id = saved["points"][0]["id"]
        restored = self.vm("restore-point", ident, "--point", point_id, "--yes",
                           "--if-revision", saved["revision"])
        self.assertEqual(restored["arch"], other)
        removed = self.vm("trash", ident)
        self.vm("purge", ident, "--yes", "--if-revision", removed["revision"])


if __name__ == "__main__":
    unittest.main()
