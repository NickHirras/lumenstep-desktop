# SPDX-License-Identifier: GPL-2.0-or-later
"""Send one reviewed command to a private QEMU guest agent connection."""
import base64
import json
import secrets
import socket
import time


CONNECT_TIMEOUT = 1
SYNC_TIMEOUT = 2
EXEC_TIMEOUT = 15
POLL_INTERVAL = .1
MAX_REQUEST = 64 * 1024
MAX_OUTPUT = 64 * 1024
MAX_RESPONSE = 2 * 1024 * 1024
UNAVAILABLE = "The guest agent did not respond. Install and start qemu-guest-agent inside this guest, then try again."
UNKNOWN = "The command may still be running. Check inside the guest before trying again."


def request(command, **arguments):
    return json.dumps(dict(execute=command, arguments=arguments)).encode() + b"\n"


def exec_request(program):
    if not program[0].startswith("/") or any("\0" in arg for arg in program):
        raise ValueError("Use an absolute guest program path followed by its arguments.")
    # Reject undecodable host argv instead of sending Unicode surrogates to QGA.
    try:
        for arg in program:
            arg.encode("utf-8")
    except UnicodeError:
        raise ValueError("Use UTF-8 text for the guest program path and arguments.") from None
    data = request("guest-exec", path=program[0], arg=program[1:], **{"capture-output": True})
    if len(data) > MAX_REQUEST:
        raise ValueError("The guest program path and arguments are too large.")
    return data


class InvalidResponse(ValueError):
    pass


class LargeResponse(InvalidResponse):
    pass


class GuestAgent:
    def __init__(self, path, peer):
        self.sock = socket.socket(socket.AF_UNIX)
        self.pending = bytearray()
        self.sock.settimeout(CONNECT_TIMEOUT)
        try:
            self.sock.connect(str(path))
            self.peer = self.sock.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, 12)
            if self.peer != peer:
                raise ValueError("The guest agent socket does not belong to this launch. Refresh before continuing.")
        except OSError:
            self.close()
            raise ValueError(UNAVAILABLE) from None
        except BaseException:
            self.close()
            raise

    def close(self):
        self.sock.close()

    def set_deadline(self, deadline):
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise TimeoutError
        self.sock.settimeout(remaining)

    def read_line(self, deadline):
        offset = 0
        while True:
            end = self.pending.find(b"\n", offset)
            if end >= 0:
                line = bytes(self.pending[:end])
                del self.pending[:end + 1]
                return line
            offset = len(self.pending)
            if offset >= MAX_RESPONSE:
                raise LargeResponse
            self.set_deadline(deadline)
            chunk = self.sock.recv(min(32768, MAX_RESPONSE - offset))
            if not chunk:
                raise ConnectionError
            self.pending.extend(chunk)

    def synchronize(self):
        # A QEMU character device may have stale replies or a partial command
        # across connections. The sentinel clears framing and the nonce binds
        # the reply to this connection's request.
        nonce = secrets.randbits(63)
        deadline = time.monotonic() + SYNC_TIMEOUT
        try:
            self.set_deadline(deadline)
            self.sock.sendall(b"\xff" + request("guest-sync-delimited", id=nonce))
            while True:
                self.set_deadline(deadline)
                _, sentinel, reply = self.read_line(deadline).rpartition(b"\xff")
                if sentinel:
                    try:
                        number = json.loads(reply).get("return")
                    except (ValueError, AttributeError, RecursionError):
                        continue
                    if type(number) is int and number == nonce:
                        return
        except (OSError, InvalidResponse):
            raise ValueError(UNAVAILABLE) from None

    def start(self, data):
        # Only this short send is performed while the caller holds the VM lock.
        # Once sent, the same socket stays bound to that QEMU process.
        try:
            self.sock.settimeout(CONNECT_TIMEOUT)
            self.sock.sendall(data)
        except OSError:
            raise ValueError(f"Lost contact with the guest agent. {UNKNOWN}") from None

    def read_reply(self, deadline):
        self.set_deadline(deadline)
        line = self.read_line(deadline)
        try:
            reply = json.loads(line)
        except (ValueError, RecursionError, OverflowError):
            raise InvalidResponse from None
        if not isinstance(reply, dict):
            raise InvalidResponse
        return reply

    def result(self):
        deadline = time.monotonic() + EXEC_TIMEOUT
        try:
            reply = self.read_reply(deadline)
            if "error" in reply:
                raise ValueError("The guest agent rejected the command. Check the program path and whether "
                                 "qemu-guest-agent allows guest-exec.")
            pid = reply["return"]["pid"]
            if type(pid) is not int or pid <= 0:
                raise InvalidResponse
            while True:
                self.set_deadline(deadline)
                self.sock.sendall(request("guest-exec-status", pid=pid))
                status = self.read_reply(deadline)["return"]
                exited = status["exited"]
                if type(exited) is not bool:
                    raise InvalidResponse
                if exited:
                    return output(status)
                time.sleep(min(POLL_INTERVAL, max(0, deadline - time.monotonic())))
        except TimeoutError:
            raise ValueError(f"Timed out waiting for the guest command. {UNKNOWN}") from None
        except LargeResponse:
            raise ValueError(f"The guest reply exceeded the 2 MiB limit. {UNKNOWN}") from None
        except OSError:
            raise ValueError(f"Lost contact with the guest agent. {UNKNOWN}") from None
        except (KeyError, TypeError, InvalidResponse):
            raise ValueError(f"Could not verify the guest command result. {UNKNOWN}") from None


def output(status):
    code = status.get("exitcode")
    signal = status.get("signal")
    if code is None and type(signal) is int and signal > 0:
        code = -signal
    if type(code) is not int:
        raise InvalidResponse
    result = dict(exit_code=code, truncated=False)
    for prefix, stream in (("out", "stdout"), ("err", "stderr")):
        data = status.get(f"{prefix}-data", "")
        truncated = status.get(f"{prefix}-truncated", False)
        if not isinstance(data, str) or type(truncated) is not bool:
            raise InvalidResponse
        try:
            captured = base64.b64decode(data, validate=True)
        except ValueError:
            raise InvalidResponse from None
        result["truncated"] |= truncated or len(captured) > MAX_OUTPUT
        result[stream] = captured[:MAX_OUTPUT].decode("utf-8", errors="replace")
    return result
