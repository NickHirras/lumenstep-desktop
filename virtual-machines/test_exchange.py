# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise the exchange against a separate implementation of the agent wire format."""

from contextlib import closing, contextmanager
import io
import os
from pathlib import Path
import socket
import struct
import tempfile
import threading
import unittest
from unittest.mock import patch

import vm_exchange


WORD = struct.Struct("<I")
CLIPBOARD_SELECTION = b"\0" * 4


def read_exact(sock, count):
    data = bytearray()
    while len(data) < count:
        part = sock.recv(count - len(data))
        if not part:
            raise EOFError("client closed before sending a complete message")
        data.extend(part)
    return data


def read(sock):
    data = bytearray()
    while True:
        port, length = struct.unpack("<II", read_exact(sock, 8))
        assert port == 1 and 0 < length <= 2048
        data.extend(read_exact(sock, length))
        if len(data) >= 20:
            protocol, kind, opaque, length = struct.unpack_from("<IIQI", data)
            assert protocol == 1 and opaque == 0
            if len(data) >= 20 + length:
                assert len(data) == 20 + length
                return kind, bytes(data[20:])


def write(sock, kind, data=b"", *, fragment=None):
    message = struct.pack("<IIQI", 1, kind, 0, len(data)) + data
    fragment = fragment or len(message)
    for offset in range(0, len(message), fragment):
        chunk = message[offset:offset + fragment]
        frame = struct.pack("<II", 1, len(chunk)) + chunk
        sock.sendall(frame[:3])
        sock.sendall(frame[3:])


class ExchangeTest(unittest.TestCase):
    @contextmanager
    def peer(self, scenario):
        with tempfile.TemporaryDirectory() as directory, socket.socket(socket.AF_UNIX) as server:
            path = Path(directory) / "exchange"
            server.bind(str(path))
            server.listen()
            server.settimeout(3)
            errors = []

            def run():
                try:
                    with server.accept()[0] as agent:
                        agent.settimeout(3)
                        scenario(agent)
                except BaseException as error:
                    errors.append(error)

            thread = threading.Thread(target=run, daemon=True)
            thread.start()
            try:
                yield path
            finally:
                thread.join(4)
                self.assertFalse(thread.is_alive(), "the fake agent did not finish")
                if errors:
                    raise errors[0]

    def capabilities(self, sock, capabilities=0x60):
        kind, data = read(sock)
        self.assertEqual(kind, 6)
        self.assertEqual(WORD.unpack_from(data)[0], 1)
        write(sock, 6, struct.pack("<II", 0, capabilities))

    def clipboard_grab(self, sock, prefix=CLIPBOARD_SELECTION):
        self.assertEqual(read(sock), (7, prefix + WORD.pack(1)))

    def closed(self, sock):
        self.assertEqual(read(sock), (13, b""))
        self.assertEqual(sock.recv(1), b"")

    def file_start(self, sock, metadata):
        kind, data = read(sock)
        self.assertEqual(kind, 10)
        self.assertEqual(data[4:], metadata)
        return WORD.unpack_from(data)[0]

    def test_connect_checks_expected_qemu_peer(self):
        def idle_peer(sock):
            self.assertEqual(sock.recv(1), b"")

        match = struct.pack("3i", os.getpid(), os.getuid(), os.getgid())
        with self.peer(idle_peer) as path, closing(vm_exchange.connect(path, match)):
            pass
        mismatch = struct.pack("3i", os.getpid() + 1, os.getuid(), os.getgid())
        with self.peer(idle_peer) as path:
            with self.assertRaisesRegex(ValueError, "couldn’t be checked"):
                vm_exchange.connect(path, mismatch)

    def test_send_text_only_on_matching_request(self):
        text = "stär ☀" * 400
        payload = CLIPBOARD_SELECTION + WORD.pack(1)

        def scenario(sock):
            # The guest can ask for capabilities at the same time as the host.
            write(sock, 6, struct.pack("<II", 1, 0x20060))
            kind, caps = read(sock)
            self.assertEqual(kind, 6)
            self.assertEqual(WORD.unpack_from(caps)[0], 1)
            kind, caps = read(sock)
            self.assertEqual(kind, 6)
            self.assertEqual(WORD.unpack_from(caps)[0], 0)
            self.assertFalse(WORD.unpack_from(caps, 4)[0] & 0x20000)
            write(sock, 6, struct.pack("<II", 0, 0x20060))
            self.clipboard_grab(sock)
            write(sock, 8, b"\x01\0\0\0" + WORD.pack(1))
            write(sock, 8, CLIPBOARD_SELECTION + WORD.pack(2))
            write(sock, 8, payload, fragment=7)
            self.assertEqual(read(sock), (4, payload + text.encode()))
            self.closed(sock)

        with self.peer(scenario) as path, closing(vm_exchange.connect(path)) as conn:
            with self.assertRaisesRegex(ValueError, "already in progress"):
                vm_exchange.connect(path)
            vm_exchange.send_text(conn, text)

    def test_receive_requires_a_new_text_offer(self):
        text = "é" * 32768
        prefix = CLIPBOARD_SELECTION + WORD.pack(1)

        def scenario(sock):
            self.capabilities(sock)
            write(sock, 4, prefix + b"unsolicited")
            write(sock, 7, CLIPBOARD_SELECTION + WORD.pack(2))
            write(sock, 7, b"\x01\0\0\0" + WORD.pack(1))
            write(sock, 7, prefix + WORD.pack(2))
            self.assertEqual(read(sock), (8, prefix))
            write(sock, 4, prefix + text.encode())
            self.closed(sock)

        with self.peer(scenario) as path:
            self.assertEqual(vm_exchange.receive_text(path), text)

    def test_receive_legacy_selection_and_fragmented_reply(self):
        payload = "à bientôt".encode()

        def scenario(sock):
            self.capabilities(sock, 0x20)
            write(sock, 7, WORD.pack(1))
            self.assertEqual(read(sock), (8, WORD.pack(1)))
            write(sock, 4, WORD.pack(1) + payload, fragment=3)
            self.closed(sock)

        with self.peer(scenario) as path:
            self.assertEqual(vm_exchange.receive_text(path), payload.decode())

    def test_cannot_read_clipboard_if_guest_replaces_offer(self):
        prefix = CLIPBOARD_SELECTION + WORD.pack(1)

        def scenario(sock):
            self.capabilities(sock)
            write(sock, 7, prefix)
            self.assertEqual(read(sock), (8, prefix))
            write(sock, 9, CLIPBOARD_SELECTION)
            self.closed(sock)

        with self.peer(scenario) as path:
            with self.assertRaisesRegex(ValueError, "Something else was copied"):
                vm_exchange.receive_text(path)

    def test_rejects_oversize_and_invalid_guest_text(self):
        prefix = CLIPBOARD_SELECTION + WORD.pack(1)
        for payload, reason in ((b"X" * 65537, "couldn’t be read"),
                                (b"\xff", "machine can’t be read"), (b"\0", "machine can’t be read")):
            with self.subTest(reason=reason):
                def scenario(sock):
                    self.capabilities(sock)
                    write(sock, 7, prefix)
                    self.assertEqual(read(sock), (8, prefix))
                    if len(payload) > 65536:
                        sock.sendall(struct.pack("<II", 1, 20 + len(prefix) + len(payload)))
                    else:
                        write(sock, 4, prefix + payload)
                    self.closed(sock)

                with self.peer(scenario) as path:
                    with self.assertRaisesRegex(ValueError, reason):
                        vm_exchange.receive_text(path)

    def test_rejects_bad_frame(self):
        for frame in (struct.pack("<II", 1, 0), struct.pack("<II", 99, 20),
                      struct.pack("<II", 1, 20) + struct.pack("<IIQI", 2, 6, 0, 0),
                      struct.pack("<II", 1, 20) + struct.pack("<IIQI", 1, 6, 0, 2**32 - 1),
                      struct.pack("<II", 1, 21) + struct.pack("<IIQI", 1, 6, 0, 0) + b"A"):
            with self.subTest(frame=frame):
                def scenario(sock):
                    self.assertEqual(read(sock)[0], 6)
                    sock.sendall(frame)
                    self.closed(sock)

                with self.peer(scenario) as path:
                    with self.assertRaisesRegex(ValueError, "couldn’t be read"):
                        vm_exchange.receive_text(path)

    def test_friendly_errors_for_no_clipboard_or_no_guest_agent(self):
        def no_clipboard(sock):
            self.capabilities(sock, 0)
            self.closed(sock)

        def disconnected(sock):
            self.assertEqual(read(sock)[0], 6)

        for scenario in (no_clipboard, disconnected):
            with self.peer(scenario) as path:
                with self.assertRaisesRegex(ValueError, "spice-vdagent"):
                    vm_exchange.send_text(path, "test")

    def test_clipboard_deadline_and_input_validation(self):
        def scenario(sock):
            self.capabilities(sock)
            self.clipboard_grab(sock)
            self.closed(sock)

        with patch.object(vm_exchange, "CLIPBOARD_TIMEOUT", 0.1), self.peer(scenario) as path:
            with self.assertRaisesRegex(ValueError, "paste in the machine"):
                vm_exchange.send_text(path, "expires")
        nonexistent = Path("/invalid/exchange")
        for text, reason in (("é" * 32769, "64 KB"), ("a\0b", "can’t be sent"), ("\ud800", "can’t be sent")):
            with self.assertRaisesRegex(ValueError, reason):
                vm_exchange.send_text(nonexistent, text)

    def test_send_file_and_empty_file(self):
        for payload in (b"A" * 65536 + b"XYZ", b""):
            with self.subTest(size=len(payload)):
                def scenario(sock):
                    self.capabilities(sock, 0)
                    identifier = self.file_start(sock, (
                        f"[vdagent-file-xfer]\nname=\\snotes #1=é.txt\nsize={len(payload)}\n\0".encode()
                    ))
                    write(sock, 11, struct.pack("<II", identifier ^ 1, 3))
                    write(sock, 11, struct.pack("<II", identifier, 0))
                    received = bytearray()
                    while True:
                        kind, data = read(sock)
                        self.assertEqual(kind, 12)
                        self.assertEqual(struct.unpack_from("<IQ", data), (identifier, len(data) - 12))
                        received.extend(data[12:])
                        if len(received) >= len(payload):
                            break
                    self.assertEqual(received, payload)
                    write(sock, 11, struct.pack("<II", identifier, 3))
                    self.closed(sock)

                updates = []
                with self.peer(scenario) as path:
                    vm_exchange.send_file(path, io.BytesIO(payload), " notes #1=é.txt", len(payload),
                                          lambda done, total: updates.append((done, total)))
                self.assertEqual(updates[0], (0, len(payload)))
                self.assertEqual(updates[-1], (len(payload), len(payload)))
                if payload:
                    self.assertEqual(updates[1], (65536, len(payload)))

    def test_file_cancellation_and_changed_input(self):
        for canceled in (True, False):
            with self.subTest(canceled=canceled):
                def scenario(sock):
                    self.capabilities(sock, 0)
                    identifier = self.file_start(sock, b"[vdagent-file-xfer]\nname=x\nsize=1\n\0")
                    write(sock, 11, struct.pack("<II", identifier, 0))
                    self.assertEqual(read(sock), (11, struct.pack("<II", identifier, 1)))
                    self.closed(sock)

                with self.peer(scenario) as path:
                    with self.assertRaisesRegex(ValueError, "canceled" if canceled else "file changed"):
                        vm_exchange.send_file(path, io.BytesIO(), "x", 1,
                                              lambda *_: False if canceled else None)

    def test_file_rejection_and_unconfirmed_delivery(self):
        def scenario(sock):
            self.capabilities(sock, 0)
            identifier = self.file_start(sock, b"[vdagent-file-xfer]\nname=x\nsize=1\n\0")
            write(sock, 11, struct.pack("<IIQ", identifier, 4, 0))
            self.assertEqual(read(sock), (11, struct.pack("<II", identifier, 1)))
            self.closed(sock)

        with self.peer(scenario) as path:
            with self.assertRaisesRegex(ValueError, "enough space"):
                vm_exchange.send_file(path, io.BytesIO(b"X"), "x", 1, lambda *_: None)

        def disconnected(sock):
            self.capabilities(sock, 0)
            identifier = self.file_start(sock, b"[vdagent-file-xfer]\nname=x\nsize=1\n\0")
            write(sock, 11, struct.pack("<II", identifier, 0))
            self.assertEqual(read(sock), (12, struct.pack("<IQ", identifier, 1) + b"X"))

        with self.peer(disconnected) as path:
            with self.assertRaisesRegex(ValueError, "didn’t say whether"):
                vm_exchange.send_file(path, io.BytesIO(b"X"), "x", 1, lambda *_: None)

    def test_malformed_final_status_leaves_file_outcome_unconfirmed(self):
        def scenario(sock):
            self.capabilities(sock, 0)
            identifier = self.file_start(sock, b"[vdagent-file-xfer]\nname=x\nsize=1\n\0")
            write(sock, 11, struct.pack("<II", identifier, 0))
            self.assertEqual(read(sock), (12, struct.pack("<IQ", identifier, 1) + b"X"))
            write(sock, 11, WORD.pack(identifier))
            self.assertEqual(read(sock), (11, struct.pack("<II", identifier, 1)))
            self.closed(sock)

        with self.peer(scenario) as path:
            with self.assertRaisesRegex(ValueError, "didn’t say whether"):
                vm_exchange.send_file(path, io.BytesIO(b"X"), "x", 1, lambda *_: None)

    def test_invalid_filename_and_size_fail_before_reading(self):
        path = Path("/invalid/exchange")
        for name in ("", " ", ".", "..", "../secret", "a\\b", "a\nsize=9", "a\0b", "a" * 256):
            with self.subTest(name=name), self.assertRaisesRegex(ValueError, "filename"):
                vm_exchange.send_file(path, None, name, 0, lambda *_: None)
        for size in (-1, 512 * 1024 * 1024 + 1, True):
            with self.subTest(size=size), self.assertRaisesRegex(ValueError, "512 MB"):
                vm_exchange.send_file(path, None, "x", size, lambda *_: None)


if __name__ == "__main__":
    unittest.main()
