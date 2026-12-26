# SPDX-License-Identifier: GPL-2.0-or-later
"""One sign-in with Google in the person's browser, for a Desktop registration of LumenStep's own.

The browser goes to Google and comes back to an address on this computer that only this sign-in
answers. What the person reads there at the end is a page of ours. The code Google sends back is
worth nothing without the verifier, which never leaves this process, and is exchanged for the token
over TLS with certificates checked. Nothing here writes a token to a file, a command line, another
process's environment or the log.

    with Browser(client_id, scope, hint) as asked:
        code = asked.wait(limit)                    # Declined, Late or Stopped
        granted = exchange(asked, client_secret, code)   # Refused or Declined
        ...                                         # use it and save it
        asked.done()                                # the browser says it worked

Leaving the block any other way tells the browser that it did not. When no answer came, the address
goes on answering for a while with a page of ours, so a person who finishes Google's page late is
not shown the browser's own "unable to connect".
"""
import base64
import contextlib
import hashlib
import html
import http.client
import json
import secrets
import shutil
import signal
import socket
import ssl
import subprocess
import sys
import threading
import time
from urllib.parse import parse_qs, urlencode, urlsplit

AUTHORIZE = "https://accounts.google.com/o/oauth2/v2/auth"
TOKEN_HOST, TOKEN_PATH = "oauth2.googleapis.com", "/token"
# How long the address still answers after a wait that ended without an answer, in seconds, and how often.
AFTER, AFTER_ANSWERS = 1800, 40

# What the browser shows at the end: what happened, then what to do.
DONE = ("Drive is on.", "You can close this page.")
DECLINED = ("Drive wasn't turned on.", "You can close this page.")
FAILED = ("Drive wasn't turned on.", "Go back to Settings to see what to do.")
LATE = ("Drive wasn't turned on.", "Turn on Drive in Settings to try again.")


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


def asked(connection):
    """What one request asks for and of which host, or nothing when it is not a plain GET."""
    data = b""
    try:
        connection.settimeout(2)
        while b"\r\n\r\n" not in data and len(data) < 16384:
            chunk = connection.recv(4096)
            if not chunk:
                break
            data += chunk
    except OSError:
        return None
    lines = data.partition(b"\r\n\r\n")[0].decode("latin-1").split("\r\n")
    request = lines[0].split(" ")
    if b"\r\n\r\n" not in data or len(request) != 3 or request[0] != "GET" or not request[2].startswith("HTTP/1."):
        return None
    hosts = [line.partition(":")[2].strip() for line in lines[1:] if line.lower().startswith("host:")]
    return request[1], hosts


def answer(connection, status, body=b""):
    """Answer once and hang up. Never cached, never passed on to another site, never read as anything but a page."""
    head = (f"HTTP/1.1 {status}\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: {len(body)}\r\n"
            "Cache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nX-Content-Type-Options: nosniff\r\n"
            "Content-Security-Policy: default-src 'none'; style-src 'unsafe-inline'\r\nConnection: close\r\n\r\n")
    with contextlib.suppress(OSError):
        connection.sendall(head.encode() + body)
        connection.shutdown(socket.SHUT_WR)
    connection.close()


def apart(command, **options):
    """Start something that goes on without this process: nothing of ours stays open in it, and nobody waits for it."""
    try:
        return subprocess.run(["/usr/bin/setsid", "--fork", *command], cwd="/", stdin=subprocess.DEVNULL,
                              stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, **options).returncode == 0
    except OSError:
        return False


class Browser:
    def __init__(self, client_id, scope, hint):
        self.client_id, self.scope, self.hint = client_id, scope, hint
        self.listener = self.caller = self.handler = None

    def __enter__(self):
        # This computer only, on a port nobody else has. Google sends Desktop registrations back to any port here.
        self.listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self.listener.bind(("127.0.0.1", 0))
        self.listener.listen(8)
        self.authority = "127.0.0.1:%d" % self.listener.getsockname()[1]
        self.redirect = f"http://{self.authority}/"
        self.state, self.verifier = secrets.token_urlsafe(32), secrets.token_urlsafe(64)
        if threading.current_thread() is threading.main_thread():
            self.handler = signal.signal(signal.SIGTERM, self.stop)
        return self

    def stop(self, *_):
        raise Stopped()

    def address(self):
        challenge = base64.urlsafe_b64encode(hashlib.sha256(self.verifier.encode()).digest()).decode().rstrip("=")
        return AUTHORIZE + "?" + urlencode(dict(
            client_id=self.client_id, redirect_uri=self.redirect, response_type="code", scope=self.scope,
            state=self.state, code_challenge=challenge, code_challenge_method="S256",
            # A token that lasts, asked for plainly, on the account the person already chose.
            access_type="offline", prompt="consent", login_hint=self.hint))

    def wait(self, limit):
        """Open Google's page and wait for its one answer. Give back the code that came with it."""
        # Not webbrowser.open: what it starts would inherit this process's output and keep its reader waiting.
        if not shutil.which("xdg-open") or not apart(["xdg-open", self.address()]):
            raise NoBrowser()
        deadline = time.monotonic() + limit
        while True:
            left = deadline - time.monotonic()
            if left <= 0:
                raise Late()
            self.listener.settimeout(left)
            try:
                connection, _ = self.listener.accept()
            except TimeoutError:
                raise Late() from None
            request = asked(connection)
            url = urlsplit(request[0]) if request else None
            said = parse_qs(url.query, keep_blank_values=True) if url else {}
            states = said.get("state", [])
            # Only Google's answer to this sign-in counts: this address, this path, this state.
            if (not url or request[1] != [self.authority] or url.path != "/" or len(states) != 1
                    or not secrets.compare_digest(states[0].encode(), self.state.encode())):
                answer(connection, "400 Bad Request")
                continue
            # One answer. Nothing listens any more, and the browser waits to hear how it ended.
            self.caller = connection
            self.listener.close()
            self.listener = None
            if said.get("error") == ["access_denied"]:
                raise Declined()
            codes = said.get("code", [])
            if "error" in said or len(codes) != 1 or not codes[0]:
                raise Refused()
            return codes[0]

    def done(self):
        self.tell(DONE)

    def tell(self, words):
        if self.caller:
            answer(self.caller, "200 OK", page(words))
            self.caller = None

    def __exit__(self, kind, error, trace):
        if self.handler is not None:
            signal.signal(signal.SIGTERM, self.handler)
        self.tell(DECLINED if kind is Declined else FAILED)
        if self.listener:
            # Nobody answered. Someone may still finish Google's page: keep the address for a page of ours.
            apart(["/usr/bin/python3", "-B", "-I", __file__, str(self.listener.fileno()), self.authority],
                  pass_fds=(self.listener.fileno(),), env={})
            self.listener.close()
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


def afterwards(listener, authority, seconds=AFTER, answers=AFTER_ANSWERS):
    """Say that it is over to whoever still comes. Nothing that is asked is read beyond its first line and its host."""
    deadline = time.monotonic() + seconds
    while answers > 0 and time.monotonic() < deadline:
        listener.settimeout(deadline - time.monotonic())
        try:
            connection, _ = listener.accept()
        except OSError:
            break
        request = asked(connection)
        ours = bool(request) and request[1] == [authority] and urlsplit(request[0]).path == "/"
        answer(connection, "200 OK" if ours else "400 Bad Request", page(LATE) if ours else b"")
        answers -= 1
    listener.close()


if __name__ == "__main__":
    afterwards(socket.socket(fileno=int(sys.argv[1])), sys.argv[2])
