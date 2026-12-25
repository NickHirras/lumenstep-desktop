# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise disposable environments with an isolated library and guest channels."""
import base64
import concurrent.futures
import contextlib
import fcntl
import json
import os
from pathlib import Path
import platform
import socketserver
import struct
import subprocess
import tempfile
import threading
import time
import unittest
from unittest.mock import patch

from test_guest import guest
import vm_guest


CLI = Path(__file__).with_name("lumen-vm").resolve()


def reply(stream, value, prefix=b""):
    stream.write(prefix + json.dumps(value).encode() + b"\n")


@contextlib.contextmanager
def channel(path, run):
    class Handler(socketserver.StreamRequestHandler):
        def handle(self):
            run(self.rfile, self.wfile)

    class Server(socketserver.ThreadingMixIn, socketserver.UnixStreamServer):
        daemon_threads = True

    with Server(str(path), Handler) as server:
        thread = threading.Thread(target=server.serve_forever, kwargs={"poll_interval": .02})
        thread.start()
        try:
            yield
        finally:
            server.shutdown()
            thread.join()


class DisposableEnvironments(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory(prefix="vm-sandbox-", dir="/tmp")
        self.addCleanup(directory.cleanup)
        self.home = Path(directory.name)
        self.library = self.home / "data/lumenstep/virtual-machines"
        self.env = dict(HOME=str(self.home), XDG_DATA_HOME=str(self.home / "data"),
                        XDG_RUNTIME_DIR=str(self.home / "run"), PATH="/usr/bin:/bin")
        self.image = self.home / "Sample disk.img"
        self.image.write_bytes(guest())

    def run_cli(self, *args, timeout=24):
        return subprocess.run([CLI, "--json", *args], env=self.env, capture_output=True, timeout=timeout)

    def vm(self, *args, rejected=False, timeout=24):
        result = self.run_cli(*args, timeout=timeout)
        self.assertEqual(result.stderr, b"")
        self.assertEqual(len(result.stdout.splitlines()), 1, (args, result.stdout))
        payload = json.loads(result.stdout)
        self.assertEqual(result.returncode, int(rejected), (args, payload))
        return payload

    def create(self, *args):
        firmware = "bios" if platform.machine() == "x86_64" else "uefi"
        return self.vm("create", self.image, "--memory", "512", "--cpus", "1", "--firmware", firmware, *args)

    def sandbox(self, source, *args):
        return self.vm("sandbox", source["id"], "--if-revision", source["revision"], "--name", "Work copy", *args)

    def enable(self, sandbox):
        return self.vm("configure", sandbox["id"], "--guest-commands", "on", "--if-revision", sandbox["revision"])

    def exec_args(self, row, *program):
        return ("exec", row["id"], "--if-revision", row["revision"], "--yes", "--", *program)

    def turn_off(self, ident):
        state = self.vm("show", ident)
        if state["state"] != "stopped":
            self.vm("force-off", ident, "--yes", "--if-revision", state["revision"])

    def test_stopped_copy_keep_and_trash(self):
        source = self.create("--network", "nat", "--clipboard", "on", "--files", "on")
        source_id = source["id"]
        self.assertIs(source["sandbox"], False)
        self.assertIs(source["guest_commands"], False)
        self.vm("configure", source_id, "--guest-commands", "on", rejected=True)
        self.vm("sandbox", source_id, "--name", "Unreviewed", rejected=True)
        saved = self.vm("save-point", source_id, "--name", "Clean disk")
        point, = saved["points"]
        saved_path = self.library / source_id / "disk"
        saved_path.write_bytes(b"x" * len(guest()))
        self.vm("sandbox", source_id, "--name", "Stale", "--if-revision", saved["revision"], rejected=True)
        current = self.vm("show", source_id)
        sandbox = self.sandbox(current, "--point", point["id"])
        ident = sandbox["id"]
        disk = self.library / ident / "disk"
        self.assertEqual(disk.read_bytes(), guest())
        self.assertEqual((sandbox["state"], sandbox["network"], sandbox["points"]), ("stopped", "off", []))
        self.assertIs(sandbox["sandbox"], True)
        for feature in ("clipboard", "files", "guest_commands"):
            self.assertIs(sandbox[feature], False)
        disk.write_bytes(b"y" * len(guest()))
        self.assertEqual(saved_path.read_bytes(), b"x" * len(guest()))
        sandbox = self.vm("show", ident)
        self.vm("configure", ident, "--network", "nat", rejected=True)
        for feature in ("clipboard", "files"):
            self.vm("configure", ident, "--" + feature, "on", rejected=True)
        enabled = self.enable(sandbox)
        self.vm(*self.exec_args(enabled, "/bin/true"), rejected=True)
        for verb in ("sandbox", "duplicate"):
            copy = self.vm(verb, ident, "--name", "Another copy", "--if-revision", enabled["revision"])
            self.assertEqual((copy["sandbox"], copy["guest_commands"]), (verb == "sandbox", False))
        self.vm("keep", ident, "--yes", "--if-revision", sandbox["revision"], rejected=True)
        self.vm("keep", ident, "--if-revision", enabled["revision"], rejected=True)
        kept = self.vm("keep", ident, "--yes", "--if-revision", enabled["revision"])
        self.assertEqual((kept["id"], kept["sandbox"], kept["guest_commands"], kept["network"]),
                         (ident, False, False, "off"))
        self.assertEqual(disk.read_bytes(), b"y" * len(guest()))
        discard = self.sandbox(current)
        removed = self.vm("trash", discard["id"], "--if-revision", discard["revision"])
        self.assertTrue(removed["sandbox"])
        self.assertEqual([row["id"] for row in self.vm("list", "--trash")], [discard["id"]])
        self.assertFalse((self.library / discard["id"]).exists())
        self.assertTrue(next((self.home / "data/Trash/files").iterdir()).is_dir())

    def test_real_qemu_port_and_power_guards(self):
        source = self.create()
        row = self.sandbox(source)
        ident = row["id"]

        self.addCleanup(self.turn_off, ident)
        running = self.vm("start", ident)
        control = Path(running["vnc"]).parent
        self.assertFalse((control / "qga").exists())
        self.vm(*self.exec_args(running, "/bin/true"), rejected=True)
        self.vm("configure", ident, "--guest-commands", "on", rejected=True)
        self.vm("sandbox", ident, "--name", "Running copy", "--if-revision", running["revision"], rejected=True)
        self.turn_off(ident)
        enabled = self.enable(self.vm("show", ident))
        running = self.vm("start", ident)
        self.assertTrue((control / "qga").is_socket())
        self.assertTrue(running["guest_commands"])
        self.vm("keep", ident, "--if-revision", running["revision"], "--yes", rejected=True)
        self.vm(*self.exec_args(enabled, "/bin/true"), rejected=True)
        self.vm(*self.exec_args(running, "relative"), rejected=True)
        self.vm("exec", ident, "--if-revision", running["revision"], "--yes", rejected=True)
        self.vm("exec", ident, "--if-revision", running["revision"], "--", "/bin/true", rejected=True)
        error = self.vm(*self.exec_args(running, "/bin/true"), rejected=True)["error"]
        self.assertIn("Install and start qemu-guest-agent inside this guest", error)
        self.turn_off(ident)
        stopped = self.vm("show", ident)
        self.vm("configure", ident, "--guest-commands", "off", "--if-revision", stopped["revision"])
        self.vm("start", ident)
        self.assertFalse((control / "qga").exists())

    @unittest.skipUnless(os.environ.get("LUMEN_TEST_QGA_IMAGE"), "Set LUMEN_TEST_QGA_IMAGE to a Linux QGA boot ISO")
    def test_live_guest_exec_and_keep(self):
        image = Path(os.environ["LUMEN_TEST_QGA_IMAGE"])
        firmware = os.environ.get("LUMEN_TEST_QGA_FIRMWARE", "bios" if platform.machine() == "x86_64" else "uefi")
        source = self.vm("create", image, "--firmware", firmware, "--memory", "512", "--cpus", "1", "--disk", "1")
        sandbox = self.enable(self.sandbox(source))
        ident = sandbox["id"]
        self.addCleanup(self.turn_off, ident)
        running = self.vm("start", ident)
        self.assertEqual((running["sandbox"], running["network"], running["guest_commands"]), (True, "off", True))
        literal = "literal; --network nat $(false)"
        deadline = time.monotonic() + 30
        while True:
            completed = self.run_cli(*self.exec_args(running, "/bin/printf", "%s\\n", literal))
            result = json.loads(completed.stdout)
            if completed.returncode == 0:
                break
            self.assertEqual(result, {"error": vm_guest.UNAVAILABLE})
            if time.monotonic() >= deadline:
                self.fail("The test guest did not start qemu-guest-agent within 30 seconds.")
            time.sleep(.2)
        self.assertEqual(result, dict(id=ident, exit_code=0, stdout=literal + "\n", stderr="", truncated=False))
        self.turn_off(ident)
        stopped = self.vm("show", ident)
        kept = self.vm("keep", ident, "--yes", "--if-revision", stopped["revision"])
        self.assertEqual((kept["id"], kept["sandbox"], kept["guest_commands"], kept["network"]),
                         (ident, False, False, "off"))

    @contextlib.contextmanager
    def mocked_worker(self, row, run_agent):
        ident = row["id"]
        folder = self.library / ident
        runtime = Path(self.env["XDG_RUNTIME_DIR"]) / "lumen-vm" / ident
        runtime.mkdir(mode=0o700, parents=True)
        path = folder / "machine.json"
        config = json.loads(path.read_bytes())
        path.write_text(json.dumps(dict(config, runtime=str(runtime.parent))))
        state = "running"

        def qmp(reader, writer):
            nonlocal state
            reply(writer, {"QMP": {}})
            for line in reader:
                command = json.loads(line)["execute"]
                if command == "stop":
                    state = "paused"
                elif command == "cont":
                    state = "running"
                result = {"query-uuid": {"UUID": ident}, "query-status": {"status": state}}
                reply(writer, {"return": result.get(command, {})})

        with (folder / "lease").open("a") as lease, channel(runtime / "qmp", qmp), channel(runtime / "qga", run_agent):
            fcntl.flock(lease, fcntl.LOCK_EX)
            yield self.vm("show", ident)

    def test_review_rechecked_after_agent_sync(self):
        row = self.enable(self.sandbox(self.create()))
        synced, resume = threading.Event(), threading.Event()
        commands = []

        def agent(reader, writer):
            sync = json.loads(reader.readline().removeprefix(b"\xff"))
            synced.set()
            resume.wait(4)
            reply(writer, {"return": sync["arguments"]["id"]}, b"\xff")
            commands.extend(reader)

        with self.mocked_worker(row, agent) as running, concurrent.futures.ThreadPoolExecutor(max_workers=1) as pool:
            pending = pool.submit(self.vm, *self.exec_args(running, "/bin/true"), rejected=True)
            try:
                self.assertTrue(synced.wait(4))
                paused = self.vm("pause", running["id"], "--if-revision", running["revision"], timeout=2)
                self.vm("resume", running["id"], "--if-revision", paused["revision"], timeout=2)
            finally:
                resume.set()
            self.assertIn("changed", pending.result(timeout=4)["error"])
            self.assertEqual(commands, [])

    def test_guest_argv_output_and_library_during_poll(self):
        row = self.enable(self.sandbox(self.create()))
        polling, resume = threading.Event(), threading.Event()
        received = []
        stdout = b"a" * (vm_guest.MAX_OUTPUT + 1)
        stderr = b"\xff\x1bguest text\n"

        def agent(reader, writer):
            sync = json.loads(reader.readline().removeprefix(b"\xff"))
            writer.write(b'{"return":1}\r\nunfinished response')
            reply(writer, {"return": sync["arguments"]["id"]}, b"\xff")
            received.append(json.loads(reader.readline()))
            reply(writer, {"return": {"pid": 42}})
            received.append(json.loads(reader.readline()))
            reply(writer, {"return": {"exited": False}})
            received.append(json.loads(reader.readline()))
            polling.set()
            resume.wait(4)
            reply(writer, {"return": {"exited": True, "exitcode": 7, "err-truncated": True,
                                      "out-data": base64.b64encode(stdout).decode(),
                                      "err-data": base64.b64encode(stderr).decode()}})

        args = ("--yes", "--if-revision", "not a host revision", "", "; echo host", "--")
        with self.mocked_worker(row, agent) as running, concurrent.futures.ThreadPoolExecutor(max_workers=1) as pool:
            pending = pool.submit(self.vm, *self.exec_args(running, "/bin/example", *args))
            try:
                self.assertTrue(polling.wait(4))
                visible = next(entry for entry in self.vm("list", timeout=2) if entry["id"] == row["id"])
                self.assertEqual(visible["revision"], running["revision"])
            finally:
                resume.set()
            result = pending.result(timeout=4)
        launch = dict(execute="guest-exec", arguments={"path": "/bin/example", "arg": list(args), "capture-output": True})
        status = dict(execute="guest-exec-status", arguments={"pid": 42})
        self.assertEqual(received, [launch, status, status])
        self.assertEqual(result, dict(id=row["id"], exit_code=7, stdout="a" * vm_guest.MAX_OUTPUT,
                                      stderr="\ufffd\x1bguest text\n", truncated=True))

    def test_guest_status_timeout_preserves_uncertain_outcome(self):
        path = self.home / "mock-qga"

        def agent(reader, writer):
            sync = json.loads(reader.readline().removeprefix(b"\xff"))
            reply(writer, {"return": sync["arguments"]["id"]}, b"\xff")
            reader.readline()
            reply(writer, {"return": {"pid": 42}})
            for line in reader:
                reply(writer, {"return": {"exited": False}})

        peer = struct.pack("3i", os.getpid(), os.getuid(), os.getgid())
        with channel(path, agent), patch.object(vm_guest, "EXEC_TIMEOUT", .15):
            with contextlib.closing(vm_guest.GuestAgent(path, peer)) as connection:
                connection.synchronize()
                connection.start(vm_guest.exec_request(["/bin/example"]))
                with self.assertRaisesRegex(ValueError, "Timed out.*may still be running"):
                    connection.result()


if __name__ == "__main__":
    unittest.main()
