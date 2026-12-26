# SPDX-License-Identifier: GPL-2.0-or-later
"""One sign-in with Google in the person's browser, for a Desktop registration of LumenStep's own.

The browser is given an address on this computer that works once and sends it on to Google, so what
Google is asked, which has the account's address in it, is never on a command line. Google sends the
browser back to this computer, to an address that only this sign-in answers. What the person reads
there at the end is a page of ours. The code Google sends back is worth nothing without the verifier,
which never leaves this process, and is exchanged for the token over TLS with certificates checked.
Nothing here writes a token to a file, a command line, another process's environment or the log.

    with Browser(client_id, scope, pages, login_hint=address) as asked:
        code = asked.wait(limit)                    # Declined, Late or Stopped
        granted = exchange(asked, client_secret, code)   # Refused or Declined
        ...                                         # use it and save it
        asked.done()                                # the browser says it worked

Leaving the block any other way tells the browser that it did not. When no answer came, the address
goes on answering for a while with a page of ours, so a person who finishes Google's page late is
not shown the browser's own "unable to connect".

Anything on this computer can connect to the address and send what it likes. Whatever arrives is
read alongside everyone else's, has a few seconds to be a whole request and cannot end the wait:
only Google's answer to this sign-in, the limit or the person does.
"""
import base64
import collections
import contextlib
import hashlib
import html
import http.client
import json
import os
import re
import secrets
import selectors
import shutil
import signal
import socket
import ssl
import struct
import subprocess
import sys
import threading
import time
from urllib.parse import parse_qs, urlencode, urlsplit

AUTHORIZE = "https://accounts.google.com/o/oauth2/v2/auth"
TOKEN_HOST, TOKEN_PATH = "oauth2.googleapis.com", "/token"
# How long the address still answers after a wait that ended without an answer, in seconds.
AFTER = 1800
# One request: how long it may take from connecting to its last byte, in seconds, how long it may be,
# and how many are read at the same time. A browser sends its request at once and in one piece.
REQUEST, LONGEST, AT_ONCE = 5, 16384, 16
# The address the browser is opened with: one path that nobody can guess.
START = re.compile(r"/[A-Za-z0-9_-]{43}")

# What the browser shows, each as what happened and what to do: when it worked, when the person said no
# on Google's page, when something else went wrong, when the answer came after the wait was over, and
# when the address the browser was opened with is opened again.
Pages = collections.namedtuple("Pages", "done declined failed late again")


class Declined(Exception):
    """The person pressed Cancel on Google's page, or did not allow what was asked."""


class Late(Exception):
    """No answer came in time."""


class NoBrowser(Exception):
    """Nothing on this computer could be asked to open the page."""


class Refused(Exception):
    """Google answered, and not with what was asked for."""


class Stopped(BaseException):
    """The wait was stopped from outside. Not an Exception: nothing that tidies up after a failure may swallow it."""


def page(words):
    """A plain page in the browser's own light or dark, with nothing to load and nothing to run."""
    title, line = (html.escape(text) for text in words)
    return ("<!doctype html><html lang=en><meta charset=utf-8>"
            "<meta name=viewport content='width=device-width, initial-scale=1'>"
            "<meta name=color-scheme content='light dark'><title>LumenStep</title>"
            "<style>html{color-scheme:light dark}"
            "body{margin:0;min-height:100vh;display:grid;place-items:center;text-align:center;"
            "font:1.0625rem/1.5 system-ui,sans-serif;background:Canvas;color:CanvasText}"
            "main{padding:2rem;max-width:30rem}h1{font-size:1.5rem;font-weight:600;margin:0 0 .5rem}p{margin:0}"
            f"</style><main><h1>{title}</h1><p>{line}</p></main></html>").encode()


def parsed(data):
    """What one request asks for, as (path, what it says, hosts), or nothing when it is not a plain GET of a path here.

    Whatever the bytes are, it is one or the other: nothing that is sent can make this raise.
    """
    try:
        head, whole, _ = data.partition(b"\r\n\r\n")
        lines = head.decode("latin-1").split("\r\n")
        request = lines[0].split(" ")
        if not whole or len(request) != 3 or request[0] != "GET" or not request[2].startswith("HTTP/1."):
            return None
        url = urlsplit(request[1])
        # A path on this computer and nothing else: no other site's address, with or without its scheme.
        if url.scheme or url.netloc or not request[1].startswith("/") or request[1].startswith("//"):
            return None
        said = parse_qs(url.query, keep_blank_values=True, max_num_fields=32)
        hosts = [line.partition(":")[2].strip() for line in lines[1:] if line.lower().startswith("host:")]
        return url.path, said, hosts
    except Exception:
        return None


def same(sent, secret):
    """Whether what was sent is the secret, in the same time whatever was sent."""
    return secrets.compare_digest(sent.encode("utf-8", "replace"), secret.encode())


def answer(connection, status, body=b"", location=None):
    """Answer once and hang up. Never cached, never passed on to another site, never read as anything but a page."""
    head = (f"HTTP/1.1 {status}\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: {len(body)}\r\n"
            "Cache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nX-Content-Type-Options: nosniff\r\n"
            "Content-Security-Policy: default-src 'none'; style-src 'unsafe-inline'\r\nConnection: close\r\n"
            + (f"Location: {location}\r\n" if location else "") + "\r\n")
    with contextlib.suppress(OSError):
        # An answer is smaller than what the system holds for a connection, so one that is not read keeps nobody.
        connection.settimeout(2)
        connection.sendall(head.encode() + body)
        connection.shutdown(socket.SHUT_WR)
    connection.close()


def holder(connection, far=True):
    """The account whose program holds the far end of a connection from this computer, or this end of it.

    Its number, as the kernel tells it for the one connection between these two addresses, or nothing
    when no program holds that end any more. OSError when the kernel does not tell.
    """
    ends = connection.getpeername(), connection.getsockname()
    (address, port), (other, to) = ends if far else ends[::-1]
    # sock_diag(7): one TCP connection exactly, whichever of IPv4 and IPv6 its program opened it with.
    ask = (struct.pack("=IHHII", 72, 20, 1, 0, 0)
           + struct.pack("=BBBxI", socket.AF_INET, socket.IPPROTO_TCP, 0, 0xFFFFFFFF)
           + struct.pack("!HH", port, to) + socket.inet_aton(address) + bytes(12)
           + socket.inet_aton(other) + bytes(12) + struct.pack("=I", 0) + b"\xff" * 8)
    with socket.socket(socket.AF_NETLINK, socket.SOCK_RAW, 4) as kernel:
        kernel.settimeout(1)
        kernel.sendto(ask, (0, 0))
        said = kernel.recv(4096)
    try:
        kind = struct.unpack_from("=H", said, 4)[0]
        if kind == 2 and struct.unpack_from("=i", said, 16)[0] == -2:
            return None     # no such connection
        if kind != 20:
            raise OSError()
        account, inode = struct.unpack_from("=II", said, 80)
    except struct.error:
        raise OSError() from None
    # What its program has closed stays for a moment, held by nobody.
    return account if inode else None


def stranger(connection):
    """Whether the far end is known not to be a program of this account that is still there to be answered.

    Another account's program is a stranger, and so is whoever hung up after asking. Where the kernel
    does not say who holds a connection, nobody is. Another account that reads the browser's command
    line can then be the first to ask for its address, and learn what Google is asked. It still cannot
    turn anything on: a code is worth something only for the account that was asked for.
    """
    try:
        who = holder(connection)
        if who is None:
            # Gone, if the kernel tells such things at all. It does when it knows this end, which we hold.
            return holder(connection, far=False) == os.getuid()
        return who != os.getuid()
    except OSError:
        return False


class Door:
    """The address, and everyone who is still saying what they came for.

    One thread reads them all as their bytes come, so nobody waits for anybody. A request has REQUEST
    seconds from connecting to its last byte, and at most AT_ONCE are read at a time.
    """
    def __init__(self, listener):
        self.listener, self.reading = listener, {}
        listener.setblocking(False)
        self.selector = selectors.DefaultSelector()
        self.selector.register(listener, selectors.EVENT_READ)

    def leave(self, connection):
        self.selector.unregister(connection)
        del self.reading[connection]

    def next(self, until):
        """The next request as (connection, what ``parsed`` makes of it), or nothing when ``until`` comes first."""
        while True:
            now = time.monotonic()
            for connection, (_, limit) in list(self.reading.items()):
                if limit <= now:
                    self.leave(connection)
                    connection.close()
            if now >= until:
                return None
            wake = min([until, *(limit for _, limit in self.reading.values())])
            ready = [key.fileobj for key, _ in self.selector.select(max(0.0, wake - now))]
            # Whoever has said something is read before anyone new is let in, so a crowd of newcomers
            # cannot push out a request that has already arrived.
            for connection in sorted(ready, key=lambda one: one is self.listener):
                if connection is self.listener:
                    self.admit()
                    continue
                try:
                    chunk = connection.recv(4096)
                except (BlockingIOError, InterruptedError):
                    continue
                except OSError:
                    chunk = b""
                entry = self.reading[connection]
                entry[0] += chunk
                if b"\r\n\r\n" in entry[0] or not chunk or len(entry[0]) > LONGEST:
                    self.leave(connection)
                    return connection, parsed(entry[0])

    def admit(self):
        try:
            connection, _ = self.listener.accept()
            connection.setblocking(False)
        except OSError:
            return
        if len(self.reading) >= AT_ONCE:
            # The one that has had the longest to say something gives way.
            oldest = next(iter(self.reading))
            self.leave(oldest)
            oldest.close()
        # Counted from now, not from when the wait for someone began: that may be minutes ago, and
        # whoever comes after a long quiet would be out of time before saying a word.
        self.reading[connection] = [b"", time.monotonic() + REQUEST]
        self.selector.register(connection, selectors.EVENT_READ)

    def close(self):
        """Hang up on everyone who has not finished asking. The address itself is the caller's to close or to keep."""
        for connection in list(self.reading):
            self.leave(connection)
            connection.close()
        self.selector.close()


def apart(command, **options):
    """Start something that goes on without this process: nothing of ours stays open in it, and nobody waits for it."""
    try:
        return subprocess.run(["/usr/bin/setsid", "--fork", *command], cwd="/", stdin=subprocess.DEVNULL,
                              stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, **options).returncode == 0
    except OSError:
        return False


class Browser:
    """One sign-in. ``pages`` is what the browser shows at each end of it, and ``asks`` is anything more to ask Google."""
    def __init__(self, client_id, scope, pages, **asks):
        self.client_id, self.scope, self.pages, self.asks = client_id, scope, pages, asks
        self.listener = self.door = self.caller = self.handler = None
        # How many requests were refused for coming from another account's program, for whoever says why
        # a sign-in did not work.
        self.strangers = 0

    def __enter__(self):
        # This computer only, on a port nobody else has. Google sends Desktop registrations back to any port here.
        self.listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self.listener.bind(("127.0.0.1", 0))
        self.listener.listen(16)
        self.door = Door(self.listener)
        self.authority = "127.0.0.1:%d" % self.listener.getsockname()[1]
        self.redirect = f"http://{self.authority}/"
        self.start, self.state, self.verifier = (secrets.token_urlsafe(size) for size in (32, 32, 64))
        if threading.current_thread() is threading.main_thread():
            self.handler = signal.signal(signal.SIGTERM, self.stop)
        return self

    def stop(self, *_):
        raise Stopped()

    def address(self):
        """What Google is asked. Only the browser is told, and only once."""
        challenge = base64.urlsafe_b64encode(hashlib.sha256(self.verifier.encode()).digest()).decode().rstrip("=")
        return AUTHORIZE + "?" + urlencode(dict(
            client_id=self.client_id, redirect_uri=self.redirect, response_type="code", scope=self.scope,
            state=self.state, code_challenge=challenge, code_challenge_method="S256", **self.asks))

    def wait(self, limit):
        """Open Google's page and wait for its one answer. Give back the code that came with it."""
        # Not webbrowser.open: what it starts would inherit this process's output and keep its reader waiting.
        # Every account on this computer can read a command line, so it gets an address that says nothing.
        if not shutil.which("xdg-open") or not apart(["xdg-open", self.redirect + self.start]):
            raise NoBrowser()
        deadline = time.monotonic() + limit
        while True:
            came = self.door.next(deadline)
            if not came:
                raise Late()
            connection, request = came
            path, said, hosts = request or ("", {}, [])
            if hosts != [self.authority]:
                answer(connection, "400 Bad Request")
            elif stranger(connection):
                self.strangers += 1
                answer(connection, "400 Bad Request")
            elif START.fullmatch(path) and not said:
                # The browser is sent on to Google, once. Asked again, by the person going back or by anyone
                # who learned the address since, it is a page that says nothing of the sign-in.
                if self.start and same(path[1:], self.start):
                    self.start = None
                    answer(connection, "302 Found", location=self.address())
                else:
                    answer(connection, "200 OK", page(self.pages.again))
            elif path == "/" and [same(state, self.state) for state in said.get("state", [])] == [True]:
                break
            else:
                answer(connection, "400 Bad Request")
        # One answer: Google's, to this sign-in. Nothing listens any more, and the browser waits to hear how it ended.
        self.caller = connection
        self.shut()
        if said.get("error") == ["access_denied"]:
            raise Declined()
        codes = said.get("code", [])
        if "error" in said or len(codes) != 1 or not codes[0]:
            raise Refused()
        return codes[0]

    def shut(self):
        self.door.close()
        self.listener.close()
        self.listener = None

    def done(self):
        self.tell(self.pages.done)

    def tell(self, words):
        if self.caller:
            answer(self.caller, "200 OK", page(words))
            self.caller = None

    def __exit__(self, kind, error, trace):
        if self.handler is not None:
            signal.signal(signal.SIGTERM, self.handler)
        self.tell(self.pages.declined if kind is Declined else self.pages.failed)
        if self.listener:
            # Nobody answered. Someone may still finish Google's page: keep the address for a page of ours.
            apart(["/usr/bin/python3", "-B", "-I", __file__, str(self.listener.fileno()), self.authority,
                   *self.pages.late], pass_fds=(self.listener.fileno(),), env={})
            self.shut()
        return False


def exchange(browser, client_secret, code):
    """Trade the code for the token. Give back Google's reply, which has the token in it."""
    form = dict(client_id=browser.client_id, client_secret=client_secret, code=code, code_verifier=browser.verifier,
                grant_type="authorization_code", redirect_uri=browser.redirect)
    # No redirects, no proxy from the environment, and a certificate the system trusts for this name.
    connection = http.client.HTTPSConnection(TOKEN_HOST, timeout=20, context=ssl.create_default_context())
    try:
        connection.request("POST", TOKEN_PATH, urlencode(form), {"Content-Type": "application/x-www-form-urlencoded"})
        response = connection.getresponse()
        if response.status != 200:
            raise Refused()
        granted = json.loads(response.read(65536))
    finally:
        connection.close()
    if (not isinstance(granted, dict) or not all(isinstance(granted.get(name), str) and granted[name]
                                                 for name in ("access_token", "refresh_token"))
            or not isinstance(granted.get("expires_in"), int)):
        raise Refused()
    if not set(browser.scope.split()) <= set(str(granted.get("scope", "")).split()):
        raise Declined()
    return granted


def afterwards(listener, authority, words, seconds=AFTER):
    """Say that it is over to whoever still comes, until the time is up and for nothing else.

    Whoever holds this address decides what the person's browser shows at it, so it is held whatever
    arrives and however much. Nothing that is asked is read beyond its first line and its host.
    """
    door, until = Door(listener), time.monotonic() + seconds
    while came := door.next(until):
        connection, request = came
        path, said, hosts = request or ("", {}, [])
        # Google's late answer, or the address the browser was opened with.
        ours = hosts == [authority] and (path == "/" or bool(START.fullmatch(path)) and not said)
        answer(connection, "200 OK" if ours else "400 Bad Request", page(words) if ours else b"")
    door.close()
    listener.close()


if __name__ == "__main__":
    title, line = sys.argv[3:5]
    # It has little to do, and whoever gives it more gets it done slowly.
    with contextlib.suppress(OSError):
        os.nice(19)
    afterwards(socket.socket(fileno=int(sys.argv[1])), sys.argv[2], (title, line))
