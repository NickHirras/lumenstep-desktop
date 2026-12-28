# SPDX-License-Identifier: GPL-2.0-or-later
"""One clipboard or file transaction on a private QEMU spice-vdagent port."""

from contextlib import contextmanager, nullcontext, suppress
import fcntl
import os
from pathlib import Path
import secrets
import select
import socket
import stat
import struct
import time

MAX_TEXT = 64 * 1024
MAX_FILE = 512 * 1024 * 1024
FILE_BLOCK = 64 * 1024
AGENT_TIMEOUT = 5
CLIPBOARD_TIMEOUT = 30
FILE_TIMEOUT = 15 * 60
FILE_IDLE_TIMEOUT = 15
CLEANUP_TIMEOUT = 0.25

# spice-protocol's spice/vd_agent.h defines these packed little-endian headers.
CHUNK = struct.Struct("<II")
MESSAGE = struct.Struct("<IIQI")
UINT = struct.Struct("<I")
STATUS = struct.Struct("<II")
FILE_DATA = struct.Struct("<IQ")
CLIENT_PORT = 1
PROTOCOL = 1
OUTGOING_CHUNK = 2048
# Linux spice-vdagent can write the whole clipboard in a single virtio chunk.
INCOMING_CHUNK = MESSAGE.size + 8 + MAX_TEXT

CLIPBOARD = 4
CAPABILITIES = 6
GRAB = 7
REQUEST = 8
RELEASE = 9
FILE_START = 10
FILE_STATUS = 11
FILE_CONTENTS = 12
DISCONNECTED = 13
MAX_CLIPBOARD = 14

UTF8 = 1
CAN_SEND = 0
CANCELLED = 1
SUCCESS = 3

BY_DEMAND = 1 << 5
SELECTION = 1 << 6
LINEEND_LF = 1 << 8
MAX_CLIPBOARD_CAP = 1 << 10
FILE_DISABLED = 1 << 13
DETAILED_ERRORS = 1 << 14

UNSUPPORTED = "This machine isn’t ready to share. Sign in to its desktop first. If that doesn’t help, install the “spice-vdagent” package there and restart it."
INVALID = "The machine sent something that couldn’t be read. Nothing was kept."


class ExchangeCancelled(ValueError):
    """The caller stopped a file transfer before it was complete."""


class _ProtocolError(ValueError):
    pass


class _Agent:
    def __init__(self, conn, capabilities):
        self.conn = conn
        self.capabilities = capabilities
        self.selection = False
        self.max_clipboard = MAX_TEXT
        self.at_boundary = True

    def _timeout(self, deadline):
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise TimeoutError
        self.conn.settimeout(remaining)

    def _read(self, size, deadline):
        data = bytearray()
        while len(data) < size:
            self._timeout(deadline)
            part = self.conn.recv(size - len(data))
            if not part:
                raise ConnectionError
            data.extend(part)
        return data

    def read(self, deadline):
        data = bytearray()
        end = None
        while end is None or len(data) < end:
            port, length = CHUNK.unpack(self._read(CHUNK.size, deadline))
            if port != CLIENT_PORT or not 0 < length <= INCOMING_CHUNK:
                raise _ProtocolError(INVALID)
            if len(data) + length > INCOMING_CHUNK:
                raise _ProtocolError(INVALID)
            data.extend(self._read(length, deadline))
            if end is None and len(data) >= MESSAGE.size:
                protocol, kind, opaque, size = MESSAGE.unpack_from(data)
                if protocol != PROTOCOL or opaque or size > INCOMING_CHUNK - MESSAGE.size:
                    raise _ProtocolError(INVALID)
                end = MESSAGE.size + size
            if end is not None and len(data) > end:
                raise _ProtocolError(INVALID)
        return kind, bytes(data[MESSAGE.size:])

    def send(self, kind, data, deadline):
        message = MESSAGE.pack(PROTOCOL, kind, 0, len(data)) + data
        frames = bytearray()
        for offset in range(0, len(message), OUTGOING_CHUNK):
            chunk = message[offset:offset + OUTGOING_CHUNK]
            frames.extend(CHUNK.pack(CLIENT_PORT, len(chunk)))
            frames.extend(chunk)
        self._timeout(deadline)
        self.at_boundary = False
        self.conn.sendall(frames)
        self.at_boundary = True

    def cleanup(self, kind, data=b""):
        # Never append a new frame after an interrupted write.
        if self.at_boundary:
            with suppress(OSError):
                self.send(kind, data, time.monotonic() + CLEANUP_TIMEOUT)

    def negotiate(self, deadline):
        self.send(CAPABILITIES, STATUS.pack(1, self.capabilities), deadline)
        while True:
            kind, data = self.read(deadline)
            if kind != CAPABILITIES:
                continue
            if not 4 <= len(data) <= 64 or len(data) % 4:
                raise _ProtocolError(INVALID)
            request = UINT.unpack_from(data)[0]
            if request == 1:
                self.send(CAPABILITIES, STATUS.pack(0, self.capabilities), deadline)
            elif request == 0:
                return UINT.unpack_from(data, 4)[0] if len(data) >= 8 else 0
            else:
                raise _ProtocolError(INVALID)

    def next(self, deadline):
        kind, data = self.read(deadline)
        if kind == DISCONNECTED or kind == CAPABILITIES:
            # A new handshake can belong to a different login session.
            raise ConnectionError
        if kind == MAX_CLIPBOARD:
            if len(data) != UINT.size:
                raise _ProtocolError(INVALID)
            limit = struct.unpack("<i", data)[0]
            if limit < -1:
                raise _ProtocolError(INVALID)
            self.max_clipboard = MAX_TEXT if limit == -1 else min(MAX_TEXT, limit)
        return kind, data

    def clipboard_data(self, kind, data):
        if self.selection:
            if len(data) < 4 or data[0] > 2:
                raise _ProtocolError(INVALID)
            selection, data = data[0], data[4:]
        else:
            selection = 0
        if kind == RELEASE and data:
            raise _ProtocolError(INVALID)
        if kind == REQUEST and len(data) != 4:
            raise _ProtocolError(INVALID)
        if kind == GRAB and (len(data) % 4 or len(data) > 256):
            raise _ProtocolError(INVALID)
        if kind == CLIPBOARD and len(data) < 4:
            raise _ProtocolError(INVALID)
        return data if selection == 0 else None

    def send_clipboard(self, kind, data, deadline):
        self.send(kind, (b"\0" * 4 if self.selection else b"") + data, deadline)


class _Connection(socket.socket):
    """Keep the private control directory locked until the socket closes."""

    def __init__(self, directory):
        super().__init__(socket.AF_UNIX)
        self.directory = directory

    def close(self):
        try:
            super().close()
        finally:
            if self.directory is not None:
                os.close(self.directory)
                self.directory = None


def connect(path: Path, expected_peer: bytes | None = None) -> socket.socket:
    """Connect while the caller still holds any lock that verifies its target."""
    try:
        directory = os.open(path.parent, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    except OSError:
        raise ValueError("Sharing isn’t available for this machine. Turn it on in the machine’s Settings while it is shut down.") from None
    try:
        conn = _Connection(directory)
    except BaseException:
        os.close(directory)
        raise
    try:
        info = os.fstat(directory)
        if info.st_uid != os.getuid() or info.st_mode & 0o077:
            raise ValueError("This machine’s connection isn’t private, so nothing was shared. Shut the machine down and start it again.")
        try:
            fcntl.flock(directory, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise ValueError("Another transfer is already in progress. Wait for it to finish.") from None

        conn.settimeout(AGENT_TIMEOUT)
        info = path.lstat()
        if not stat.S_ISSOCK(info.st_mode) or info.st_uid != os.getuid():
            raise ValueError("This machine’s connection isn’t private, so nothing was shared. Shut the machine down and start it again.")
        conn.connect(os.fspath(path))
        peer = conn.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, 12)
        _, uid, _ = struct.unpack("3i", peer)
        if uid != os.getuid() or (expected_peer is not None and peer != expected_peer):
            raise ValueError("This machine’s connection couldn’t be checked, so nothing was shared.")
        return conn
    except BaseException as error:
        conn.close()
        if isinstance(error, OSError):
            raise ValueError("Sharing isn’t available for this machine. Turn it on in the machine’s Settings while it is shut down.") from None
        raise


@contextmanager
def _session(endpoint, clipboard):
    connection = nullcontext(endpoint) if isinstance(endpoint, socket.socket) else connect(endpoint)
    with connection as conn:
        capabilities = DETAILED_ERRORS
        if clipboard:
            capabilities |= BY_DEMAND | SELECTION | LINEEND_LF | MAX_CLIPBOARD_CAP
        agent = _Agent(conn, capabilities)
        try:
            try:
                peer = agent.negotiate(time.monotonic() + AGENT_TIMEOUT)
            except OSError:
                raise ValueError(UNSUPPORTED) from None
            if clipboard and not peer & BY_DEMAND:
                raise ValueError(UNSUPPORTED)
            if not clipboard and peer & FILE_DISABLED:
                raise ValueError("The guest has disabled file transfers.")
            agent.selection = bool(clipboard and peer & SELECTION)
            yield agent
        finally:
            agent.cleanup(DISCONNECTED)


def send_text(path: Path | socket.socket, text: str) -> None:
    """Offer one approved string and fulfill the guest’s first text request."""
    if not isinstance(text, str) or "\0" in text:
        raise ValueError("This text has characters that can’t be sent. Copy plain text, then try again.")
    if len(text) > MAX_TEXT:
        raise ValueError("Choose up to 64 KB of text.")
    try:
        encoded = text.encode("utf-8")
    except UnicodeEncodeError:
        raise ValueError("This text has characters that can’t be sent. Copy plain text, then try again.") from None
    if len(encoded) > MAX_TEXT:
        raise ValueError("Choose up to 64 KB of text.")
    with _session(path, clipboard=True) as agent:
        deadline = time.monotonic() + CLIPBOARD_TIMEOUT
        try:
            agent.send_clipboard(GRAB, UINT.pack(UTF8), deadline)
            while True:
                kind, data = agent.next(deadline)
                if kind not in (REQUEST, GRAB, RELEASE):
                    continue
                data = agent.clipboard_data(kind, data)
                if data is None:
                    continue
                if kind == GRAB:
                    raise ValueError("The guest clipboard changed. Start a new exchange to send text.")
                if kind == REQUEST and UINT.unpack(data)[0] == UTF8:
                    if len(encoded) > agent.max_clipboard:
                        raise ValueError("The text is too large for the guest clipboard.")
                    agent.send_clipboard(CLIPBOARD, UINT.pack(UTF8) + encoded, deadline)
                    return
        except TimeoutError:
            raise ValueError("The guest did not request the text. Start again and paste in the guest.") from None
        except OSError:
            raise ValueError("The guest disconnected before the clipboard exchange finished.") from None


def receive_text(path: Path | socket.socket) -> str:
    """Request text once after the guest advertises a new clipboard selection."""
    with _session(path, clipboard=True) as agent:
        deadline = time.monotonic() + CLIPBOARD_TIMEOUT
        requested = False
        try:
            while True:
                kind, data = agent.next(deadline)
                if kind not in (CLIPBOARD, GRAB, RELEASE):
                    continue
                data = agent.clipboard_data(kind, data)
                if data is None:
                    continue
                if kind == GRAB:
                    if requested:
                        raise ValueError("The guest clipboard changed before it could be copied.")
                    if any(value == UTF8 for (value,) in UINT.iter_unpack(data)):
                        agent.send_clipboard(REQUEST, UINT.pack(UTF8), deadline)
                        requested = True
                elif kind == RELEASE and requested:
                    raise ValueError("The guest clipboard changed before it could be copied.")
                elif kind == CLIPBOARD and requested:
                    content = data[4:]
                    if UINT.unpack_from(data)[0] != UTF8:
                        raise ValueError("The guest clipboard does not contain plain text.")
                    if len(content) > MAX_TEXT:
                        raise ValueError("Choose up to 64 KB of text.")
                    if b"\0" in content:
                        raise ValueError("The text in the machine can’t be read. Copy plain text there, then try again.")
                    try:
                        return content.decode("utf-8")
                    except UnicodeDecodeError:
                        raise ValueError("The text in the machine can’t be read. Copy plain text there, then try again.") from None
        except TimeoutError:
            raise ValueError("No guest text arrived. Start again and copy the text in the guest.") from None
        except OSError:
            raise ValueError("The guest disconnected before the clipboard exchange finished.") from None


def _file_status(agent, identifier, deadline, wait=True):
    while wait or select.select([agent.conn], [], [], 0)[0]:
        kind, data = agent.next(deadline)
        if kind != FILE_STATUS:
            continue
        if len(data) < STATUS.size:
            raise _ProtocolError(INVALID)
        transfer, result = STATUS.unpack_from(data)
        lengths = {2: (8, 13), 4: (8, 16)}
        if len(data) not in lengths.get(result, (STATUS.size,)):
            raise _ProtocolError(INVALID)
        if transfer == identifier:
            return result
    return None


def _accepted(status, expected):
    if status != expected:
        failures = {
            1: "The guest canceled the file transfer.",
            2: "The guest could not save the file.",
            4: "The guest does not have enough space for the file.",
            5: "Unlock the guest before sending a file.",
            6: UNSUPPORTED,
            7: "The guest has disabled file transfers.",
        }
        if status not in failures:
            raise _ProtocolError(INVALID)
        raise ValueError(failures[status])


def _file_metadata(name, size):
    if type(size) is not int or not 0 <= size <= MAX_FILE:
        raise ValueError("Choose a file up to 512 MB.")
    if (not isinstance(name, str) or not name.strip() or name in (".", "..")
            or not name.isprintable() or "/" in name or "\\" in name
            or len(name.encode("utf-8")) > 255):
        raise ValueError("Choose a file with a valid filename.")
    # GKeyFile ignores leading spaces in an unescaped value.
    stripped = name.lstrip(" ")
    escaped = "\\s" * (len(name) - len(stripped)) + stripped
    return f"[vdagent-file-xfer]\nname={escaped}\nsize={size}\n\0".encode("utf-8")


def send_file(path: Path | socket.socket, stream, name: str, size: int, progress) -> None:
    """Send an approved stream. Returning False from progress cancels the transfer."""
    metadata = _file_metadata(name, size)
    identifier = secrets.randbelow(2**32 - 1) + 1
    with _session(path, clipboard=False) as agent:
        deadline = time.monotonic() + FILE_TIMEOUT
        started = False
        last_block = False
        finished = False
        try:
            agent.send(FILE_START, UINT.pack(identifier) + metadata, min(deadline, time.monotonic() + FILE_IDLE_TIMEOUT))
            started = True
            status = _file_status(agent, identifier, min(deadline, time.monotonic() + FILE_IDLE_TIMEOUT))
            _accepted(status, CAN_SEND)
            sent = 0
            if progress(sent, size) is False:
                raise ExchangeCancelled("File transfer canceled.")
            while sent < size or size == 0:
                idle = min(deadline, time.monotonic() + FILE_IDLE_TIMEOUT)
                status = _file_status(agent, identifier, idle, wait=False)
                if status is not None:
                    _accepted(status, None)
                remaining = min(FILE_BLOCK, size - sent)
                data = stream.read(remaining) if remaining else b""
                if not isinstance(data, bytes) or len(data) > remaining or (remaining and not data):
                    raise ValueError("The selected file changed before it could be sent.")
                last_block = sent + len(data) == size
                agent.send(FILE_CONTENTS, FILE_DATA.pack(identifier, len(data)) + data, idle)
                sent += len(data)
                if last_block:
                    break
                if progress(sent, size) is False:
                    raise ExchangeCancelled("File transfer canceled.")
            status = _file_status(agent, identifier, min(deadline, time.monotonic() + FILE_IDLE_TIMEOUT))
            _accepted(status, SUCCESS)
            finished = True
        except (OSError, _ProtocolError, ExchangeCancelled, KeyboardInterrupt) as error:
            if last_block:
                raise ValueError("The guest did not confirm whether the file was saved.") from None
            if isinstance(error, OSError):
                raise ValueError("The file transfer stopped before all bytes reached the guest.") from None
            raise
        finally:
            if started and not finished:
                agent.cleanup(FILE_STATUS, STATUS.pack(identifier, CANCELLED))
        progress(size, size)
