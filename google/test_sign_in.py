# SPDX-License-Identifier: GPL-2.0-or-later
"""Turning Drive on with a registration of LumenStep's own, against a stand-in for Google.

google/sign-in-test runs this in a container with no network, in which Google's names lead to the
container itself. The registration is made up, the browser is a stand-in that does what a person
would, and the saved passwords are files in a folder. The hub, the Settings model, the sign-in and
rclone are the real ones, and so is the mount of the stand-in's Drive. Never a real account: anywhere
else every test here is skipped.
"""
import base64
import configparser
import contextlib
import fcntl
import hashlib
import html
import http.client
import io
import json
import os
import re
import secrets
import shutil
import signal
import socket
import ssl
import subprocess
import sys
import tempfile
import threading
import time
import traceback
import unittest
from datetime import datetime
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from unittest.mock import patch
from urllib.parse import parse_qs, urlencode, urlsplit

NAMES = ("accounts.google.com", "oauth2.googleapis.com", "www.googleapis.com")
if os.environ.get("LUMEN_SIGN_IN_TEST") != "1" or any(socket.gethostbyname(name) != "127.0.0.1" for name in NAMES):
    raise unittest.SkipTest("only where Google's names lead to this computer: run google/sign-in-test")

HERE = Path(__file__).resolve().parent
sys.path[:0] = [str(HERE), str(HERE.parent / "desktop")]
WORK = Path(tempfile.mkdtemp())
os.environ.update(HOME=str(WORK / "home"), LUMEN_RUN=str(WORK / "run"), TEST_RING=str(WORK / "ring"),
                  TEST_OPENED=str(WORK / "opened"), PATH=f"{WORK / 'bin'}:{os.environ['PATH']}")
for name in ("home/.config/lumenstep", "run", "ring", "bin"):
    (WORK / name).mkdir(parents=True, mode=0o700)

import drive_mount
import online_accounts
import profiles
import sign_in
from profiles import Aside, Notice

EMAIL, OTHER = "robin@example.invalid", "sam@example.invalid"
FOLDER = "application/vnd.google-apps.folder"
CLIENT = ("0123456789-madeup.apps.googleusercontent.com", "made-up-secret-0123456789")
REGISTRATION = WORK / "home/.config/lumenstep/google-client.json"

# The saved passwords, as files: what the hub's own process saves, this process can read.
RING = '''
import hashlib, json, os
from pathlib import Path
class Item:
    def __init__(self, path): self.path = path
    def get_secret(self): return self.path.read_bytes()
    def delete(self): self.path.unlink()
class Ring:
    root = Path(os.environ["TEST_RING"])
    def name(self, attributes): return self.root / hashlib.sha256(json.dumps(attributes, sort_keys=True).encode()).hexdigest()
    def create_item(self, label, attributes, secret, replace=False): self.name(attributes).write_bytes(secret)
    def search_items(self, attributes): return [Item(p) for p in [self.name(attributes)] if p.exists()]
'''
(WORK / "ring.py").write_text(RING)
sys.path.insert(0, str(WORK))
from ring import Ring

# The hub as Settings runs it, with one made-up Google account where GNOME Online Accounts would be.
HUB = f'''
import json, os, sys
sys.path[:0] = [{str(HERE)!r}, {str(WORK)!r}]
import hub, profiles, drive_mount
from ring import Ring
class Listed:
    class props:
        provider_type, id, identity, presentation_identity, attention_needed = "google", "account_1", "1001", {EMAIL!r}, False
    def get_account(self): return self
    get_mail = get_calendar = get_contacts = lambda self: True
class Client:
    @staticmethod
    def new_sync(_): return Client()
    def get_accounts(self): return [Listed()]
profiles.Goa = type("Goa", (), dict(Client=Client))
drive_mount.keyring = profiles.keyring = Ring
os.umask(0o077)
# For a test: the hub is ended from outside when the sign-in has saved its token and before anything
# else is written, at once or as soon as it is told to stop.
after, signed_in = os.environ.get("TEST_AFTER_SIGN_IN"), drive_mount.authorize
def cut_off(key, email):
    signed_in(key, email)
    if after == "waits":
        import time
        time.sleep(60)
    os.kill(os.getpid(), 9)
if after:
    drive_mount.authorize = cut_off
# For a test with a real browser: write down everything that arrives at the address of a sign-in, whose
# program sent it as far as the kernel tells, and what it was answered.
knocks = os.environ.get("TEST_KNOCKS")
if knocks:
    import re, sign_in, time
    def note(*words):
        with open(knocks, "a") as out:
            out.write(json.dumps([round(time.time(), 2), *words]) + "\\n")
    read, whose, answered = sign_in.parsed, sign_in.stranger, sign_in.answer
    def parsed(data):
        request = read(data)
        note("asked", data.split(b"\\r\\n")[0][:300].decode("latin-1") if request else "not a request: " + data[:12].hex(),
             request[2] if request else [])
        return request
    def stranger(connection):
        try:
            held = sign_in.holder(connection)
        except OSError as error:
            held = type(error).__name__
        refused = whose(connection)
        note("held by", held, "refused" if refused else "of this account")
        return refused
    def answer(connection, status, body=b"", location=None):
        title = re.search(rb"<h1>(.*?)</h1>", body)
        note("answered", status, "sent on to " + location.split("?")[0] if location else title.group(1).decode() if title else "")
        return answered(connection, status, body, location)
    def admit(door, let_in=sign_in.Door.admit):
        before = set(door.reading)
        let_in(door)
        if set(door.reading) - before:
            note("connected")
    def leave(door, connection, go=sign_in.Door.leave):
        # Whoever is no longer read, and how much they had said: all of a request, which is asked about
        # next, or what they were hung up on in the middle of. A browser may connect and say nothing.
        said = len(door.reading[connection][0])
        go(door, connection)
        note("left", said)
    sign_in.parsed, sign_in.stranger, sign_in.answer = parsed, stranger, answer
    sign_in.Door.admit, sign_in.Door.leave = admit, leave
print(json.dumps(hub.respond(json.load(sys.stdin))))
'''
(WORK / "hub.py").write_text(HUB)
# Where a browser would open, the address is written down for the person in the test.
(WORK / "bin/xdg-open").write_text('#!/bin/sh\nprintf "%s\\n" "$1" >> "$TEST_OPENED"\n')
(WORK / "bin/xdg-open").chmod(0o755)


def run(*command):
    subprocess.run(command, check=True, cwd=WORK, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


class Answers(BaseHTTPRequestHandler):
    """Google, as far as a sign-in and a look into a Drive go."""
    def log_message(self, *args):
        pass

    def reply(self, status, data=None, location=None):
        body = json.dumps(data).encode() if data is not None else b""
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        if location:
            self.send_header("Location", location)
        self.end_headers()
        self.wfile.write(body)

    def account(self):
        return self.server.tokens.get(self.headers.get("Authorization", "")[len("Bearer "):])

    def do_GET(self):
        google, url = self.server, urlsplit(self.path)
        said = {key: values[0] for key, values in parse_qs(url.query).items()}
        google.seen.append(("GET", url.path))
        if url.path in ("/o/oauth2/v2/auth", "/o/oauth2/auth"):
            google.asked = said
            if self.headers.get("X-Person") == "cancel":
                answer = dict(error="access_denied", state=said["state"])
            else:
                code = secrets.token_urlsafe(24)
                google.codes[code] = said
                answer = dict(code=code, state=said["state"], scope=said["scope"])
            back = said["redirect_uri"] + "?" + urlencode(answer)
            if google.page:
                # For a real browser with a person at it: a page whose whole area is its Continue.
                body = ("<!doctype html><meta charset=utf-8><title>Stand-in for Google</title>"
                        f"<a href='{html.escape(back)}' style='position:fixed;inset:0;display:grid;place-items:center;"
                        "font:32px sans-serif'>Continue</a>").encode()
                self.send_response(200)
                self.send_header("Content-Type", "text/html; charset=utf-8")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
            else:
                self.reply(302, location=back)
        elif not self.account():
            self.reply(401, dict(error="no token"))
        elif url.path == "/drive/v3/about":
            self.reply(200, dict(user=dict(emailAddress=self.account()), storageQuota=dict(limit="100", usage="1")))
        elif url.path == "/drive/v3/files/root":
            self.reply(200, dict(id=ROOT, name="My Drive", mimeType=FOLDER))
        elif url.path == "/drive/v3/files":
            # What a listing asks for, as far as rclone asks: the folders it is in, a name, folders or not.
            asked = said.get("q", "")
            within, named = re.findall(r"'([^']+)' in parents", asked), re.search(r"name='((?:[^'\\]|\\.)*)'", asked)
            with google.lock:
                self.reply(200, dict(files=[google.shown(ident) for ident, file in google.drive.items()
                                            if not file["trashed"] and (not within or file["parent"] in within)
                                            and (not named or file["name"] == re.sub(r"\\(.)", r"\1", named.group(1)))
                                            and ("mimeType='" not in asked or file["type"] == FOLDER)
                                            and ("mimeType!='" not in asked or file["type"] != FOLDER)]))
        elif url.path == "/drive/v3/changes/startPageToken":
            self.reply(200, dict(startPageToken=str(len(google.changes))))
        elif url.path == "/drive/v3/changes":
            # Everything since the page asked for, as Google tells it: what a file is now, never what it was.
            with google.lock:
                since = google.changes[int(said["pageToken"]):]
                self.reply(200, dict(newStartPageToken=str(len(google.changes)), changes=[
                    dict(fileId=ident, removed=ident not in google.drive,
                         **(dict(file=google.shown(ident)) if ident in google.drive else {})) for ident in since]))
        elif url.path.startswith("/drive/v3/files/") and url.path.split("/")[-1] in google.drive:
            ident = url.path.split("/")[-1]
            if said.get("alt") != "media":
                return self.reply(200, google.shown(ident))
            data = google.drive[ident]["data"]
            self.send_response(200)
            self.send_header("Content-Type", google.drive[ident]["type"])
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
        else:
            self.reply(404, dict(error="not here"))

    def sent(self):
        """What came with the request: its form, or for an upload what the file is to be and what is in it."""
        if self.headers.get("Transfer-Encoding", "").lower() == "chunked":
            body = b""
            while size := int(self.rfile.readline().split(b";")[0], 16):
                body += self.rfile.read(size)
                self.rfile.readline()
            self.rfile.readline()
        else:
            body = self.rfile.read(int(self.headers.get("Content-Length", 0)))
        kind = self.headers.get("Content-Type", "")
        if kind.startswith("multipart/related"):
            edge = b"--" + re.search(r'boundary="?([^";]+)', kind).group(1).encode()
            about, data = (part.split(b"\r\n\r\n", 1)[1] for part in body.split(edge)[1:3])
            return json.loads(about), data[:-2]
        return (json.loads(body) if body else {}), None

    def changed(self):
        """A folder made, a file sent, or either renamed, moved, put in the trash or written over, by rclone."""
        google, url = self.server, urlsplit(self.path)
        said = {key: values[0] for key, values in parse_qs(url.query).items()}
        google.seen.append((self.command, url.path))
        if not self.account():
            return self.reply(401, dict(error="no token"))
        about, data = self.sent()
        ident = url.path.split("/")[-1]
        with google.lock:
            if self.command == "POST":
                ident = google.put(about["name"], about["parents"][0], data, about.get("mimeType"))
            elif ident not in google.drive:
                return self.reply(404, dict(error="not here"))
            elif self.command == "DELETE":
                google.erase(ident)
                return self.reply(204)
            else:
                file = google.drive[ident]
                file.update({key: about[theirs] for key, theirs in (("name", "name"), ("trashed", "trashed"),
                                                                    ("modified", "modifiedTime")) if theirs in about})
                file["parent"] = said.get("addParents", file["parent"])
                if data is not None:
                    file["data"] = data
                google.changes.append(ident)
            self.reply(200, google.shown(ident))

    do_PATCH = do_DELETE = changed

    def do_POST(self):
        google = self.server
        if "/drive/v3/files" in self.path:
            return self.changed()
        form = {key: values[0] for key, values in
                parse_qs(self.rfile.read(int(self.headers["Content-Length"])).decode()).items()}
        google.seen.append(("POST", self.path))
        if self.path != "/token" or google.refuse:
            return self.reply(400, dict(error="invalid_grant"))
        if form.get("grant_type") == "refresh_token":
            who = google.refreshes.get(form.get("refresh_token"))
        else:
            asked = google.codes.pop(form.get("code"), None)    # a code works once
            challenge = base64.urlsafe_b64encode(hashlib.sha256(form.get("code_verifier", "").encode()).digest())
            who = asked and form.get("redirect_uri") == asked["redirect_uri"] and (
                # rclone's own sign-in sends no challenge. Ours must, and the verifier must fit it.
                "code_challenge" not in asked or asked["code_challenge_method"] == "S256"
                and asked["code_challenge"] == challenge.decode().rstrip("=")) and form.get(
                    "client_id") == asked["client_id"] and google.account
            if who and asked["client_id"] == CLIENT[0] and form.get("client_secret") != CLIENT[1]:
                who = None
        if not who:
            return self.reply(400, dict(error="invalid_grant"))
        access, refresh = "access-" + secrets.token_urlsafe(16), "refresh-" + secrets.token_urlsafe(16)
        google.tokens[access] = google.refreshes[refresh] = who
        self.reply(200, dict(access_token=access, expires_in=google.lasts, token_type="Bearer",
                             scope=sign_in_scope(form, google), **({} if form.get("grant_type") == "refresh_token"
                                                                   else dict(refresh_token=refresh))))


def sign_in_scope(form, google):
    return google.grants if google.grants is not None else google.asked.get("scope", "")


class Google(ThreadingHTTPServer):
    daemon_threads = True

    def __init__(self):
        # A certificate for Google's names from an authority made for this run. Only this run trusts it.
        run("openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", "ca.key", "-out", "ca.pem",
            "-subj", "/CN=LumenStep sign-in test", "-days", "2", "-addext", "basicConstraints=critical,CA:TRUE",
            "-addext", "keyUsage=critical,keyCertSign,cRLSign")
        run("openssl", "req", "-newkey", "rsa:2048", "-nodes", "-keyout", "key.pem", "-out", "req.pem",
            "-subj", "/CN=" + NAMES[0])
        (WORK / "names").write_text(
            "subjectAltName=" + ",".join("DNS:" + name for name in NAMES) + "\nbasicConstraints=CA:FALSE\n"
            "keyUsage=digitalSignature,keyEncipherment\nextendedKeyUsage=serverAuth\n"
            "subjectKeyIdentifier=hash\nauthorityKeyIdentifier=keyid\n")
        run("openssl", "x509", "-req", "-in", "req.pem", "-CA", "ca.pem", "-CAkey", "ca.key", "-CAcreateserial",
            "-out", "cert.pem", "-days", "2", "-extfile", "names")
        super().__init__(("127.0.0.1", 443), Answers)
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(WORK / "cert.pem", WORK / "key.pem")
        self.socket = context.wrap_socket(self.socket, server_side=True)
        self.codes, self.tokens, self.refreshes, self.seen, self.asked = {}, {}, {}, [], {}
        self.lock = threading.Lock()
        self.settle()
        threading.Thread(target=self.serve_forever, daemon=True).start()

    def settle(self):
        """The person is signed in to Google as the account in Settings, and Google gives what is asked."""
        self.account, self.refuse, self.lasts, self.grants, self.page = EMAIL, False, 3599, None, False
        del self.seen[:]
        # The Drive: its files and folders, and everything that happened to them, in order.
        self.drive, self.changes = {}, []
        self.put("Sample notes.txt", ROOT, b"Sample notes")

    def put(self, name, parent=None, data=b"", kind=None):
        """A new file, or a folder when it has nothing in it to send. Its id."""
        ident = "file-%d" % (len(self.drive) + len(self.changes))
        self.drive[ident] = dict(name=name, parent=parent or ROOT, trashed=False, modified="2026-01-02T03:04:05.000Z",
                                 data=data, type=kind or ("text/plain" if data is not None else FOLDER))
        self.changes.append(ident)
        return ident

    def change(self, ident, **what):
        """Something done to a file on the Drive's side: in Google's own pages, or on a phone."""
        with self.lock:
            self.drive[ident].update(what)
            self.changes.append(ident)

    def erase(self, ident):
        """Gone for good, not to the trash."""
        del self.drive[ident]
        self.changes.append(ident)

    def shown(self, ident):
        file = self.drive[ident]
        return dict(id=ident, name=file["name"], mimeType=file["type"], parents=[file["parent"]], trashed=file["trashed"],
                    modifiedTime=file["modified"], createdTime="2026-01-02T03:04:05.000Z",
                    **({} if file["type"] == FOLDER else
                       dict(size=str(len(file["data"])), md5Checksum=hashlib.md5(file["data"]).hexdigest())))

    def lists(self):
        """How often a folder's listing was asked for."""
        return self.seen.count(("GET", "/drive/v3/files"))

    def handle_error(self, request, address):
        pass    # a caller that does not trust the certificate hangs up, which is one of the tests


ROOT = "root-of-the-drive"
GOOGLE = Google()
TRUSTED = str(WORK / "ca.pem")
os.environ["SSL_CERT_FILE"] = TRUSTED


def opened(count):
    """The address the browser was given the count-th time, once it has been."""
    for _ in range(200):
        lines = Path(os.environ["TEST_OPENED"]).read_text().splitlines() if os.path.exists(os.environ["TEST_OPENED"]) else []
        if len(lines) >= count:
            return lines[count - 1]
        time.sleep(0.05)
    raise AssertionError(f"the browser was not opened {count} times")


def openings():
    return len(Path(os.environ["TEST_OPENED"]).read_text().splitlines()) if os.path.exists(os.environ["TEST_OPENED"]) else 0


def fetch(address, headers=None, method="GET"):
    """One request, as a browser makes it and without following anything: status, headers, body."""
    url = urlsplit(address)
    secure = url.scheme == "https"
    connection = (http.client.HTTPSConnection(url.netloc, timeout=30, context=ssl.create_default_context(cafile=TRUSTED))
                  if secure else http.client.HTTPConnection(url.netloc, timeout=30))
    try:
        connection.request(method, url.path + ("?" + url.query if url.query else ""), headers=headers or {})
        response = connection.getresponse()
        return response.status, dict(response.getheaders()), response.read().decode()
    finally:
        connection.close()


def sent_on(address):
    """Google's page: where the address the browser was opened with sends it, the first time."""
    status, headers, _ = fetch(address)
    assert status == 302, status
    return headers["Location"]


def google_sends(address, person="approve"):
    """Where Google sends the browser after its page, for a person who approves or cancels."""
    status, headers, _ = fetch(address, {"X-Person": person})
    assert status == 302, status
    return headers["Location"]


def raw(authority, data, pause=0.0):
    """Send bytes as they are and hang up. The status line that came back, or nothing when none did."""
    host, port = authority.split(":")
    with socket.create_connection((host, int(port)), timeout=10) as connection:
        try:
            connection.sendall(data)
            time.sleep(pause)
            connection.shutdown(socket.SHUT_WR)
            return connection.makefile("rb").readline().decode("latin-1").strip()
        except OSError:
            return ""      # hung up on while it was still talking


def junk(authority, state="no-state"):
    """What nobody should send, each with and without the right host."""
    host = f"\r\nHost: {authority}".encode()
    lines = [b"GET //[ HTTP/1.0", b"GET //[/?state=" + state.encode() + b" HTTP/1.1", b"GET http://[::1/ HTTP/1.1",
             b"GET //" + authority.encode() + b"/?state=" + state.encode() + b"&code=x HTTP/1.1",
             b"GET http://" + authority.encode() + b"/?state=" + state.encode() + b"&code=x HTTP/1.1",
             bytes(range(256)) * 8, b"\x00\xff\xfe\x80" * 64, b"GET /" + b"A" * 40000 + b" HTTP/1.1",
             b"GET /?state=%ZZ%&code=%E0%A4%A&%=% HTTP/1.1", b"GET /?state=\xff\xfe&code=\xc3\x28 HTTP/1.1",
             b"GET /?state=" + "\u00e9t\u00e9".encode("latin-1") + b"&state=\xed\xa0\x80 HTTP/1.1",
             b"GET /?" + b"&".join(b"a%d=1" % n for n in range(400)) + b" HTTP/1.1", b"GET /?state HTTP/1.1",
             b"GET /\x00?state=\x00 HTTP/1.1", b"GET / HTTP/1.1\r\nHost: " + authority.encode(), b"GET", b"", b"\r\n",
             b"POST /?state=" + state.encode() + b" HTTP/1.1", b"GET /?state=" + state.encode() + b" HTTP/2",
             b"GET  /?state=" + state.encode() + b"  HTTP/1.1", b"get /?state=" + state.encode() + b" HTTP/1.1"]
    sent = [line + ending for line in lines for ending in (b"\r\n\r\n", host + b"\r\n\r\n", host, b"")]
    return sent + [b"GET / HTTP/1.1" + host * 2 + b"\r\n\r\n", b"GET / HTTP/1.1" + host + b"x\r\n\r\n"]


def thrown(authority, state="no-state", over=False):
    """Throw all of it at the address. Every one is refused or hung up on.

    When the sign-in is ``over``, what is left at the address says so to anything that asks for the
    address itself, whatever else it says.
    """
    answers = {raw(authority, data) for data in junk(authority, state)}
    assert answers <= {"HTTP/1.1 400 Bad Request", "", *(["HTTP/1.1 200 OK"] if over else [])}, answers


class Slow(threading.Thread):
    """A connection that says a little, now and then, and never finishes. ``ended`` is when it was hung up on."""
    def __init__(self, authority, every=0.2, seconds=30):
        super().__init__(daemon=True)
        host, port = authority.split(":")
        self.connection = socket.create_connection((host, int(port)), timeout=10)
        self.every, self.until, self.began, self.ended = every, time.monotonic() + seconds, time.monotonic(), None
        self.start()

    def run(self):
        try:
            self.connection.sendall(b"GET /?state=")
            while time.monotonic() < self.until:
                self.connection.settimeout(self.every)
                try:
                    if not self.connection.recv(1):
                        break
                except TimeoutError:
                    self.connection.sendall(b"a")
        except OSError:
            pass
        self.ended = time.monotonic() - self.began
        self.connection.close()

    def lasted(self):
        self.join(40)
        return self.ended


class Person(threading.Thread):
    """Someone at the browser. ``does`` gets the address the browser was opened with and returns what they saw."""
    def __init__(self, does, count=None):
        super().__init__(daemon=True)
        self.does, self.count, self.saw, self.error = does, count or openings() + 1, None, None
        self.start()

    def run(self):
        try:
            self.saw = self.does(opened(self.count))
        except BaseException as error:
            self.error = error
            traceback.print_exc()    # the sign-in it was part of goes on waiting, so say it now

    def seen(self):
        self.join(60)
        if self.error:
            raise self.error
        assert not self.is_alive(), "the person is still waiting"
        return self.saw


def approves(address):
    return fetch(google_sends(sent_on(address)))


def saved(key="key"):
    items = Ring().search_items(drive_mount.attributes(key))
    return items[0].get_secret() if items else None


def working_files():
    """What a sign-in left in the session's folder. The hub's own note of what it last told Settings does not count."""
    return [path.name for path in Path(os.environ["LUMEN_RUN"]).iterdir() if path.name != "accounts.updated"]


def rclone(config, *command):
    """The real rclone with a configuration from the saved passwords, the way a mount is given it."""
    with tempfile.TemporaryDirectory(dir=WORK) as folder:
        path = Path(folder) / "rclone.conf"
        path.write_bytes(config)
        done = subprocess.run(["/usr/bin/rclone", "--config", str(path), "--contimeout", "5s", "--timeout", "10s",
                               "--retries", "1", "--low-level-retries", "1", *command],
                              env=drive_mount.environment(), capture_output=True, text=True, timeout=60)
        return done.returncode, done.stdout, done.stderr, path.read_bytes()


class Fixture(unittest.TestCase):
    def setUp(self):
        GOOGLE.settle()
        REGISTRATION.write_text(json.dumps(dict(installed=dict(client_id=CLIENT[0], client_secret=CLIENT[1]))))
        REGISTRATION.chmod(0o600)
        for item in Path(os.environ["TEST_RING"]).iterdir():
            item.unlink()
        for module in (profiles, drive_mount):
            patcher = patch.object(module, "keyring", Ring)
            patcher.start()
            self.addCleanup(patcher.stop)
        drive_mount.log.last = None
        self.said = io.StringIO()
        profiles.private(profiles.ROOT)
        # Long enough for every step here, short enough that a mistake in a test shows soon.
        patcher = patch.object(drive_mount, "SIGN_IN_LIMIT", 20)
        patcher.start()
        self.addCleanup(patcher.stop)

    def authorize(self, key="key"):
        with contextlib.redirect_stderr(self.said):
            drive_mount.authorize(key, EMAIL)

    def logged(self):
        """What the hub wrote for the session log."""
        return [line for line in self.said.getvalue().splitlines() if line.startswith("Online Accounts")]

    def nothing_left(self):
        """Nothing of a sign-in that did not turn Drive on stays: no saved item and no file."""
        self.assertIsNone(saved())
        self.assertEqual(working_files(), [])


class OurSignIn(Fixture):
    def test_drive_turns_on_and_the_last_page_is_ours(self):
        person = Person(approves)
        self.authorize()
        status, headers, body = person.seen()
        self.assertEqual(status, 200)
        self.assertIn("<h1>Drive is on.</h1><p>You can close this page.</p>", body)
        # Plain, in the browser's own light or dark, with nothing to load, nothing to run and nothing to keep.
        self.assertIn("color-scheme:light dark", body)
        self.assertNotRegex(body, r"https?:|<script|<link|<img|url\(")
        self.assertEqual(headers["Cache-Control"], "no-store")
        self.assertEqual(headers["Content-Security-Policy"], "default-src 'none'; style-src 'unsafe-inline'")
        self.assertEqual(headers["Referrer-Policy"], "no-referrer")
        # What Google was asked: this computer only, a challenge, a state, all of Drive, a token that lasts,
        # and the account the person already chose.
        asked = GOOGLE.asked
        self.assertRegex(asked["redirect_uri"], r"^http://127\.0\.0\.1:\d+/$")
        self.assertEqual((asked["client_id"], asked["response_type"], asked["scope"], asked["code_challenge_method"],
                          asked["access_type"], asked["login_hint"]),
                         (CLIENT[0], "code", "https://www.googleapis.com/auth/drive", "S256", "offline", EMAIL))
        self.assertGreaterEqual(len(asked["state"]), 32)
        self.assertGreaterEqual(len(asked["code_challenge"]), 43)
        # What was saved is what rclone writes itself, and holds the token. Nothing else does.
        config = configparser.ConfigParser(interpolation=None)
        config.read_string(saved().decode())
        remote = dict(config["lumen"])
        token = json.loads(remote.pop("token"))
        self.assertEqual(remote, dict(type="drive", client_id=CLIENT[0], client_secret=CLIENT[1], scope="drive"))
        self.assertEqual(set(token), {"access_token", "token_type", "refresh_token", "expiry"})
        self.assertEqual(GOOGLE.tokens[token["access_token"]], EMAIL)
        self.assertGreater(datetime.fromisoformat(token["expiry"]).timestamp(), time.time() + 3000)
        for secret in (token["access_token"], token["refresh_token"], CLIENT[1]):
            self.assertNotIn(secret, body + self.said.getvalue() + opened(openings()))
        # The browser was started with an address that says nothing: not the account, not what Google is asked.
        self.assertRegex(opened(openings()), r"^http://127\.0\.0\.1:\d+/[A-Za-z0-9_-]{43}$")
        for told in (EMAIL, asked["state"], asked["code_challenge"], CLIENT[0]):
            self.assertNotIn(told, opened(openings()))
        self.assertEqual(working_files(), [])
        self.assertEqual(self.logged(), [])
        # One answer was accepted. Nobody listens at that address any more.
        with self.assertRaises(ConnectionRefusedError):
            fetch(asked["redirect_uri"] + "?" + urlencode(dict(code="again", state=asked["state"])))
        self.assertIs(signal.getsignal(signal.SIGTERM), signal.SIG_DFL)

    def test_cancel_on_googles_page_is_said_at_once_and_plainly(self):
        person = Person(lambda address: fetch(google_sends(sent_on(address), "cancel")))
        began = time.monotonic()
        with self.assertRaises(Aside) as told:
            self.authorize()
        self.assertLess(time.monotonic() - began, 10)
        self.assertEqual(str(told.exception), "Drive wasn't turned on.")
        status, _, body = person.seen()
        self.assertEqual(status, 200)
        self.assertIn("<h1>Drive wasn&#x27;t turned on.</h1><p>You can close this page.</p>", body)
        self.assertNotIn(("POST", "/token"), GOOGLE.seen)
        self.nothing_left()
        self.assertEqual(self.logged(), ["Online Accounts drive the person did not allow Drive on Google's page"])

    def test_only_googles_answer_to_this_sign_in_counts(self):
        def tries(address):
            real = google_sends(sent_on(address))
            here = urlsplit(real)
            base, code = f"http://{here.netloc}", parse_qs(here.query)["code"][0]
            saw = [fetch(f"{base}/?" + urlencode(dict(code=code, state="not-the-state")))[::2],
                   fetch(f"{base}/?" + urlencode(dict(code=code)))[::2],
                   fetch(f"{base}/?" + urlencode(dict(error="access_denied")))[::2],
                   fetch(f"{base}/other?" + here.query)[::2],
                   fetch(real, {"Host": "localhost:" + str(here.port)})[::2],
                   fetch(real, {"Host": "attacker.example"})[::2],
                   fetch(real, method="POST")[::2],
                   fetch(f"{base}/favicon.ico")[::2]]
            return saw, fetch(real)
        person = Person(tries)
        self.authorize()
        others, (status, _, body) = person.seen()
        # Each of them got nothing useful, and none of them ended the wait.
        self.assertEqual(others, [(400, "")] * 8)
        self.assertEqual(status, 200)
        self.assertIn("Drive is on.", body)
        self.assertIsNotNone(saved())

    def test_a_different_account_is_refused_with_the_sentence_it_always_had(self):
        GOOGLE.account = OTHER
        person = Person(approves)
        with self.assertRaises(Notice) as told:
            self.authorize()
        self.assertNotIsInstance(told.exception, Aside)
        self.assertEqual(str(told.exception), drive_mount.DIFFERENT.format(email=EMAIL))
        self.assertIn("<h1>Drive wasn&#x27;t turned on.</h1><p>Go back to Settings to see what to do.</p>", person.seen()[2])
        self.nothing_left()

    def test_the_account_is_checked_before_anything_is_saved(self):
        # Whoever sent the code, and whatever account they approved it with: it is exchanged, the token is
        # asked whose it is, and only one for the account in Settings is ever written anywhere.
        steps, check, save = [], drive_mount.check_identity, Ring.create_item
        def checked(*told):
            steps.append("asked whose")
            return check(*told)
        def kept(ring, *told, **how):
            steps.append("saved")
            return save(ring, *told, **how)
        with patch.object(drive_mount, "check_identity", checked), patch.object(Ring, "create_item", kept):
            person = Person(approves)
            self.authorize()
            person.seen()
            self.assertEqual(steps, ["asked whose", "saved"])
            del steps[:]
            for item in Path(os.environ["TEST_RING"]).iterdir():
                item.unlink()
            GOOGLE.account = OTHER
            person = Person(approves)
            with self.assertRaises(Notice):
                self.authorize()
            person.seen()
            self.assertEqual(steps, ["asked whose"])
        self.nothing_left()

    def test_an_exchange_google_refuses(self):
        GOOGLE.refuse = True
        person = Person(approves)
        with self.assertRaises(Notice) as told:
            self.authorize()
        self.assertEqual(str(told.exception), drive_mount.UNSAVED)
        self.assertIn("Go back to Settings to see what to do.", person.seen()[2])
        self.nothing_left()
        self.assertEqual(self.logged(), ["Online Accounts drive token exchange, identity check or keyring item "
                                         "failed after the browser sign-in Refused"])

    def test_a_token_that_does_not_last_or_is_not_for_drive_is_not_saved(self):
        GOOGLE.grants = "openid"
        person = Person(approves)
        with self.assertRaises(Aside):
            self.authorize()
        self.assertIn("You can close this page.", person.seen()[2])
        self.nothing_left()

    def test_the_token_is_asked_for_only_from_a_certificate_the_system_trusts(self):
        person = Person(approves)
        with patch.dict(os.environ), self.assertRaises(Notice) as told:
            del os.environ["SSL_CERT_FILE"]     # the system's own authorities do not know this run's
            self.authorize()
        self.assertEqual(str(told.exception), drive_mount.UNSAVED)
        self.assertIn("Go back to Settings to see what to do.", person.seen()[2])
        # The code and the verifier were never sent.
        self.assertNotIn(("POST", "/token"), GOOGLE.seen)
        self.nothing_left()
        self.assertIn("SSLCertVerificationError", self.said.getvalue())

    def test_after_the_limit_the_address_still_answers_with_a_page_of_ours(self):
        person = Person(sent_on)
        with patch.object(drive_mount, "SIGN_IN_LIMIT", 1), self.assertRaises(Notice) as told:
            self.authorize()
        self.assertEqual(str(told.exception), drive_mount.UNFINISHED)
        self.nothing_left()
        # The person presses Continue on Google's page now. Twice, to see that it is not taken as an answer.
        late = google_sends(person.seen())
        for _ in range(2):
            status, headers, body = fetch(late)
            self.assertEqual(status, 200)
            self.assertIn("<h1>Drive wasn&#x27;t turned on.</h1><p>Turn on Drive in Settings to try again.</p>", body)
            self.assertEqual(headers["Cache-Control"], "no-store")
        self.assertEqual(fetch(late.replace("/?", "/other?"))[::2], (400, ""))
        # A browser that opens its first address again, as one does that restores its pages, reads the same.
        status, headers, body = fetch(opened(openings()))
        self.assertEqual((status, headers.get("Location")), (200, None))
        self.assertIn("Turn on Drive in Settings to try again.", body)
        self.assertNotIn(("POST", "/token"), GOOGLE.seen)
        self.nothing_left()

    def test_stopped_while_it_waits(self):
        def stops(address):
            google = sent_on(address)
            time.sleep(0.5)
            os.kill(os.getpid(), signal.SIGTERM)
            return google
        person = Person(stops)
        began = time.monotonic()
        with self.assertRaises(sign_in.Stopped):
            self.authorize()
        self.assertLess(time.monotonic() - began, 5)
        self.assertIs(signal.getsignal(signal.SIGTERM), signal.SIG_DFL)
        self.nothing_left()
        self.assertIn("Turn on Drive in Settings to try again.", fetch(google_sends(person.seen()))[2])
        self.assertNotIn(("POST", "/token"), GOOGLE.seen)
        self.nothing_left()

    def test_no_browser_to_open(self):
        with patch.dict(os.environ, PATH="/nonexistent"), self.assertRaises(Notice) as told:
            self.authorize()
        self.assertEqual(str(told.exception), drive_mount.NOT_SET_UP)
        self.nothing_left()

    def test_a_registration_file_others_could_read_is_not_used(self):
        REGISTRATION.chmod(0o644)
        before = openings()
        with self.assertRaises(Notice) as told:
            self.authorize()
        self.assertEqual(str(told.exception), drive_mount.NOT_SET_UP)
        self.assertEqual(openings(), before)


OTHER_ACCOUNT = 1234
ASKS = """
import http.client, sys, urllib.parse
url = urllib.parse.urlsplit(sys.argv[1])
connection = http.client.HTTPConnection(url.netloc, timeout=10)
connection.request("GET", url.path + ("?" + url.query if url.query else ""))
response = connection.getresponse()
print(response.status, response.getheader("Location"), len(response.read()))
"""


def someone_else(*command, **how):
    """A program of another account on this computer."""
    return subprocess.Popen([sys.executable, "-I", "-c", *command], cwd="/", user=OTHER_ACCOUNT, group=OTHER_ACCOUNT,
                            extra_groups=[], stdout=subprocess.PIPE, text=True, **how)


class Address(Fixture):
    """What anything on this computer can do at the address of a sign-in, and what it cannot."""
    def listening(self):
        listener = socket.socket()
        self.addCleanup(listener.close)
        listener.bind(("127.0.0.1", 0))
        listener.listen(16)
        return listener, "127.0.0.1:%d" % listener.getsockname()[1]

    def test_the_browser_is_started_with_an_address_that_works_once(self):
        def looks(address):
            port = urlsplit(address).port
            # None of these is the address, and none of them uses it up.
            not_it = [fetch(address[:-1] + ("B" if address.endswith("A") else "A")), fetch(address + "?x=1"),
                      fetch(address + "/"), fetch(address, {"Host": f"localhost:{port}"}),
                      fetch(address, {"Host": "attacker.example"}), fetch(address, method="POST")]
            first, again = fetch(address), fetch(address)
            return not_it, first, again, fetch(google_sends(first[1]["Location"]))
        person = Person(looks)
        self.authorize()
        not_it, (status, headers, body), again, last = person.seen()
        self.assertEqual([status for status, _, _ in not_it], [200, 400, 400, 400, 400, 400])
        # The first time, the browser is sent on to Google, and nothing of that is kept or passed on.
        self.assertEqual((status, body), (302, ""))
        self.assertTrue(headers["Location"].startswith(sign_in.AUTHORIZE + "?"))
        self.assertEqual((headers["Cache-Control"], headers["Referrer-Policy"]), ("no-store", "no-referrer"))
        self.assertNotIn("Access-Control-Allow-Origin", headers)
        # After that, and for an address that only looks like it, a page of ours that says nothing of the sign-in.
        for status, headers, body in (again, not_it[0]):
            self.assertEqual((status, headers.get("Location")), (200, None))
            self.assertIn("<h1>This page only opens once.</h1>"
                          "<p>To start again, go to Settings and turn Drive off, then on.</p>", body)
        for status, headers, body in (again, *not_it):
            for told in (EMAIL, GOOGLE.asked["state"], GOOGLE.asked["code_challenge"], "google", CLIENT[0]):
                self.assertNotIn(told, body + json.dumps(headers))
        self.assertIn("Drive is on.", last[2])

    def test_nothing_that_is_sent_ends_the_wait(self):
        def throws(address):
            google = sent_on(address)
            thrown(urlsplit(address).netloc, parse_qs(urlsplit(google).query)["state"][0])
            return fetch(google_sends(google))
        person = Person(throws)
        self.authorize()
        self.assertIn("Drive is on.", person.seen()[2])
        self.assertEqual(self.logged(), [])

    def test_slow_and_silent_connections_keep_nobody_waiting(self):
        crowd = []
        def approves_past_them(address):
            authority = urlsplit(address).netloc
            crowd.extend(Slow(authority) for _ in range(3))
            crowd.extend(socket.create_connection(("127.0.0.1", urlsplit(address).port)) for _ in range(sign_in.AT_ONCE + 8))
            began = time.monotonic()
            return approves(address), time.monotonic() - began
        person = Person(approves_past_them)
        self.authorize()
        (_, _, body), took = person.seen()
        self.assertIn("Drive is on.", body)
        self.assertLess(took, 3)
        # With the one answer taken, everyone else was hung up on.
        for slow in crowd[:3]:
            self.assertLess(slow.lasted(), 10)
        for silent in crowd[3:]:
            silent.close()

    def test_someone_who_takes_their_time_is_answered_the_first_time(self):
        # Longer before each step than a request has to arrive in: a browser that is slow to start,
        # a person who reads Google's page. A browser asks once, and a refusal is all it shows.
        def unhurried(address):
            time.sleep(2.5)
            google = sent_on(address)
            time.sleep(2.5)
            return fetch(google_sends(google))
        person = Person(unhurried)
        with patch.object(sign_in, "REQUEST", 1):
            self.authorize()
            self.assertIn("Drive is on.", person.seen()[2])
            # The page for an answer that comes too late, the same.
            listener, authority = self.listening()
            serving = threading.Thread(target=sign_in.afterwards, args=(listener, authority, drive_mount.PAGES.late, 6),
                                       daemon=True)
            serving.start()
            time.sleep(2.5)
            self.assertIn("Turn on Drive in Settings to try again.", fetch(f"http://{authority}/?code=late&state=gone")[2])
            serving.join(10)

    def test_the_limit_holds_whoever_connects_and_a_request_has_its_seconds(self):
        crowd = []
        def crowds(address):
            for _ in range(14):
                crowd.append(Slow(urlsplit(address).netloc, every=0.1, seconds=8))
                time.sleep(0.25)
        person = Person(crowds)
        began = time.monotonic()
        with patch.object(sign_in, "REQUEST", 1), patch.object(drive_mount, "SIGN_IN_LIMIT", 3), \
                self.assertRaises(Notice) as told:
            self.authorize()
        self.assertEqual(str(told.exception), drive_mount.UNFINISHED)
        self.assertAlmostEqual(time.monotonic() - began, 3, delta=0.8)
        person.seen()
        # Each had a second to finish what it was saying, however steadily it went on saying it.
        for slow in crowd[:6]:
            self.assertGreater(slow.lasted(), 0.8)
            self.assertLess(slow.lasted(), 2.5)
        self.nothing_left()

    def test_nothing_that_is_sent_takes_the_late_page_away(self):
        person = Person(sent_on)
        with patch.object(drive_mount, "SIGN_IN_LIMIT", 1), self.assertRaises(Notice):
            self.authorize()
        google = person.seen()
        late = google_sends(google)
        authority, port = urlsplit(late).netloc, urlsplit(late).port
        thrown(authority, parse_qs(urlsplit(google).query)["state"][0], over=True)
        # More than it used to count, of what it refuses and of what it answers.
        for _ in range(60):
            self.assertEqual(raw(authority, b"\x00\r\n\r\n"), "HTTP/1.1 400 Bad Request")
            self.assertEqual(fetch(late)[0], 200)
        # A crowd that says nothing, and one that never finishes, keep nobody waiting.
        silent = [socket.create_connection(("127.0.0.1", port)) for _ in range(40)]
        slow = Slow(authority)
        began = time.monotonic()
        self.assertIn("Turn on Drive in Settings to try again.", fetch(late)[2])
        self.assertLess(time.monotonic() - began, 1)
        self.assertGreater(slow.lasted(), sign_in.REQUEST - 1)
        self.assertLess(slow.lasted(), sign_in.REQUEST + 3)
        for connection in silent:
            connection.close()
        # The address is still held. Nobody else can take it and show the person's browser a page of theirs.
        with socket.socket() as taker, self.assertRaises(OSError):
            taker.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            taker.bind(("127.0.0.1", port))
        self.assertIn("Turn on Drive in Settings to try again.", fetch(late)[2])
        self.assertNotIn(("POST", "/token"), GOOGLE.seen)
        self.nothing_left()

    def test_the_late_page_goes_when_its_time_is_up_and_for_nothing_else(self):
        listener, authority = self.listening()
        began = time.monotonic()
        serving = threading.Thread(target=sign_in.afterwards, args=(listener, authority, drive_mount.PAGES.late, 8),
                                   daemon=True)
        serving.start()
        thrown(authority, over=True)
        Slow(authority, seconds=12)
        self.assertEqual(fetch(f"http://{authority}/?code=late&state=gone")[0], 200)
        self.assertLess(time.monotonic() - began, 7)
        serving.join(12)
        self.assertFalse(serving.is_alive())
        self.assertAlmostEqual(time.monotonic() - began, 8, delta=1)
        with self.assertRaises(ConnectionRefusedError):
            fetch(f"http://{authority}/")

    def test_whose_program_is_at_the_far_end(self):
        listener, authority = self.listening()
        def connected(family=socket.AF_INET, address="127.0.0.1"):
            near = socket.socket(family)
            self.addCleanup(near.close)
            near.connect((address, listener.getsockname()[1]))
            far = listener.accept()[0]
            self.addCleanup(far.close)
            return near, far
        near, far = connected()
        self.assertEqual(sign_in.holder(far), os.getuid())
        self.assertFalse(sign_in.stranger(far))
        # Where the kernel does not tell, nobody is a stranger.
        with patch.object(sign_in, "holder", side_effect=OSError):
            self.assertFalse(sign_in.stranger(far))
        # One that has said its piece and waits for the answer is still there. One that hung up is not.
        near.shutdown(socket.SHUT_WR)
        self.assertFalse(sign_in.stranger(far))
        near.close()
        self.assertIsNone(sign_in.holder(far))
        self.assertTrue(sign_in.stranger(far))
        # A program that reaches this address the other way round, as some do, is known all the same.
        try:
            _, far = connected(socket.AF_INET6, "::ffff:127.0.0.1")
        except OSError:
            pass    # no IPv6 here
        else:
            self.assertFalse(sign_in.stranger(far))
        if os.getuid():
            self.skipTest("another account's program needs a container to make one in: run google/sign-in-test")
        other = someone_else("import socket, sys\nheld = socket.create_connection(('127.0.0.1', int(sys.argv[1])))\n"
                             "sys.stdin.read()", authority.split(":")[1], stdin=subprocess.PIPE)
        far = listener.accept()[0]
        self.addCleanup(far.close)
        self.assertEqual(sign_in.holder(far), OTHER_ACCOUNT)
        self.assertTrue(sign_in.stranger(far))
        other.communicate("")

    def test_another_account_on_this_computer_gets_nothing(self):
        if os.getuid():
            self.skipTest("another account's program needs a container to make one in: run google/sign-in-test")
        def asks(address):
            return someone_else(ASKS, address).communicate(timeout=30)[0].strip()
        def raced(address):
            # Another account read the browser's command line and got there first. It learns nothing, and
            # the person's own browser is still sent on to Google.
            first = asks(address)
            google = sent_on(address)
            asked = {key: values[0] for key, values in parse_qs(urlsplit(google).query).items()}
            # Had it learned the state as well, it still could not answer in Google's place, not even with a no.
            no = asks(asked["redirect_uri"] + "?" + urlencode(dict(state=asked["state"], error="access_denied")))
            yes = asks(asked["redirect_uri"] + "?" + urlencode(dict(state=asked["state"], code="theirs")))
            return first, no, yes, fetch(google_sends(google))
        person = Person(raced)
        self.authorize()
        first, no, yes, (_, _, body) = person.seen()
        self.assertEqual((first, no, yes), ("400 None 0",) * 3)
        self.assertIn("Drive is on.", body)
        self.assertIsNotNone(saved())
        # A browser that runs as another account can never answer. The log says so when the time is up.
        person = Person(asks)
        with patch.object(drive_mount, "SIGN_IN_LIMIT", 2), self.assertRaises(Notice):
            self.authorize("other")
        self.assertEqual(person.seen(), "400 None 0")
        self.assertEqual(self.logged(), ["Online Accounts drive no answer came from the browser sign-in in time, "
                                         "and what another account's programs sent was refused"])


class Rclone(Fixture):
    def test_rclone_opens_the_drive_with_what_was_saved_and_renews_it(self):
        GOOGLE.lasts = 1     # the token is stale by the time rclone reads it
        person = Person(approves)
        self.authorize()
        person.seen()
        time.sleep(1.2)
        del GOOGLE.seen[:]
        status, listed, problems, after = rclone(saved(), "lsf", "lumen:")
        self.assertEqual((status, listed), (0, "Sample notes.txt\n"), problems)
        # rclone asked Google for a new token with what we saved, and kept it in its own file.
        self.assertIn(("POST", "/token"), GOOGLE.seen)
        self.assertNotEqual(after, saved())
        self.assertIn(b"refresh_token", after)

    def by_rclone(self, *words, body=None):
        """A sign-in that rclone does itself, the way LumenStep ran it before: its page, its listener."""
        def approves_rclone(address):
            # rclone opens its own address, which sends the browser on to Google.
            status, headers, _ = fetch(address)
            assert status in (302, 307), status
            return fetch(google_sends(headers["Location"]))
        person = Person(approves_rclone)
        with tempfile.TemporaryDirectory(dir=WORK) as folder:
            path = Path(folder) / "rclone.conf"
            if body:
                path.write_text(body)
            subprocess.run(["/usr/bin/rclone", "--config", str(path), "config", *words, "scope", "drive",
                            "config_is_local", "true"], env=drive_mount.environment(), stdin=subprocess.DEVNULL,
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=60, check=True)
            return person.seen(), path.read_bytes()

    def test_a_drive_that_was_on_before_stays_on(self):
        # The state a developer's computer is in today: rclone signed in itself, with a registration.
        (status, _, page), config = self.by_rclone(
            "update", "lumen", body=f"[lumen]\ntype = drive\nclient_id = {CLIENT[0]}\nclient_secret = {CLIENT[1]}\n")
        self.assertEqual(status, 200)
        self.assertIn("Success!", page)
        Ring().create_item("LumenStep Drive", drive_mount.attributes("key"), config)
        before = openings()
        # After the upgrade the mount is given exactly what was saved, owner-only from the start, and rclone
        # opens the Drive with it. Nobody is asked to sign in again.
        session = Path(tempfile.mkdtemp(dir=WORK))
        with patch.dict(os.environ, XDG_RUNTIME_DIR=str(session)), \
                patch.object(drive_mount.subprocess, "Popen") as launch, patch.object(Path, "is_mount", return_value=True):
            old = os.umask(0o022)
            try:
                mounts = drive_mount.Mounts(session / "login")
                mounts.update(dict(key=EMAIL))
            finally:
                os.umask(old)
            words = launch.call_args.args[0]
            given = Path(words[words.index("--config") + 1])
            self.assertEqual(given.read_bytes(), config)
            self.assertEqual(given.stat().st_mode & 0o777, 0o600)
            self.assertEqual(mounts.errors, {})
        self.assertEqual(rclone(config, "lsf", "lumen:")[:2], (0, "Sample notes.txt\n"))
        self.assertEqual(openings(), before)
        # And what we save now reads the same to rclone as what it wrote itself then.
        person = Person(approves)
        self.authorize("other")
        person.seen()
        def shape(config):
            status, out, problems, _ = rclone(config, "config", "dump")
            self.assertEqual(status, 0, problems)
            remote = json.loads(out)["lumen"]
            return {key: sorted(json.loads(value)) if key == "token" else key != "team_drive" and value
                    for key, value in remote.items() if key != "team_drive"}
        self.assertEqual(shape(saved("other")), shape(config))


    def test_a_drive_from_before_still_opens_where_there_is_no_registration(self):
        # Turned on when rclone still signed in by itself, with the registration it shares with everyone.
        (status, _, _), config = self.by_rclone("create", "lumen", "drive")
        self.assertEqual(status, 200)
        self.assertNotEqual(GOOGLE.asked["client_id"], CLIENT[0])
        REGISTRATION.unlink()
        self.assertFalse(drive_mount.registered())
        before = openings()
        # Nothing of LumenStep's is needed to open it: what was saved then is all a mount is given.
        self.assertEqual(rclone(config, "lsf", "lumen:")[:2], (0, "Sample notes.txt\n"))
        self.assertEqual(openings(), before)


class Mounted(Fixture):
    """The Drive in Files: the real rclone, mounted as a session mounts it, on the stand-in for Drive."""
    def setUp(self):
        super().setUp()
        person = Person(approves)
        self.authorize()
        person.seen()
        self.letters = GOOGLE.put("Letters", ROOT, None)
        self.archive = GOOGLE.put("Archive", ROOT, None)
        self.draft = GOOGLE.put("Draft.txt", self.letters, b"Dear Sam")
        self.old = GOOGLE.put("Old.txt", self.letters, b"Long ago")
        session = Path(tempfile.mkdtemp(dir=WORK))
        patcher = patch.dict(os.environ, XDG_RUNTIME_DIR=str(session))
        patcher.start()
        self.addCleanup(patcher.stop)
        (session / "login").mkdir()
        self.mounts = drive_mount.Mounts(session / "login")
        self.addCleanup(self.mounts.update, {})
        self.until(lambda: self.mounts.update(dict(key=EMAIL)) or self.mounts.published, 30)
        self.assertEqual(self.mounts.errors, {})
        self.files = Path(self.mounts.published["Google Drive · " + EMAIL]["path"])

    def until(self, true, seconds):
        """How long it took to become true, looking four times a second."""
        began = time.monotonic()
        while not true():
            self.assertLess(time.monotonic() - began, seconds, "it never showed")
            time.sleep(0.25)
        return time.monotonic() - began

    def names(self, folder=""):
        return sorted(os.listdir(self.files / folder))

    def test_folder_listings_are_kept_and_what_changes_on_drive_still_shows_within_the_poll(self):
        command = self.mounts.active["key"][0].args
        self.assertEqual([command[command.index(option) + 1] for option in ("--dir-cache-time", "--poll-interval")],
                         ["1h", "30s"])
        self.assertEqual(self.names(), ["Archive", "Letters", "Sample notes.txt"])
        self.assertEqual(self.names("Letters"), ["Draft.txt", "Old.txt"])
        self.assertEqual(self.names("Archive"), [])
        # Looking again asks Drive nothing: the listings are kept.
        asked = GOOGLE.lists()
        for folder in ("", "Letters", "Archive", "", "Letters"):
            self.names(folder)
        self.assertEqual(GOOGLE.lists(), asked)
        # On the Drive's side, as from a phone or Google's own pages: a new file, a new folder, a file
        # written over, one renamed and one put in the trash.
        sample = next(ident for ident, file in GOOGLE.drive.items() if file["name"] == "Sample notes.txt")
        with GOOGLE.lock:
            GOOGLE.put("From the phone.txt", ROOT, b"Bread, milk")
            GOOGLE.put("Photos", ROOT, None)
            GOOGLE.put("Reply.txt", self.letters, b"Dear Robin")
        GOOGLE.change(sample, name="Notes.txt", data=b"Sample notes, and more of them")
        GOOGLE.change(self.old, trashed=True)
        took = self.until(lambda: (self.names(), self.names("Letters")) == (
            ["Archive", "From the phone.txt", "Letters", "Notes.txt", "Photos"], ["Draft.txt", "Reply.txt"]), 45)
        self.assertEqual((self.files / "Notes.txt").read_bytes(), b"Sample notes, and more of them")
        print(f"what changed on the Drive's side showed after {took:.0f} s", file=sys.stderr)

    def test_what_changes_through_files_shows_at_once(self):
        self.assertEqual(self.names("Letters"), ["Draft.txt", "Old.txt"])
        (self.files / "Letters/New.txt").write_bytes(b"Written here")
        (self.files / "Plans").mkdir()
        (self.files / "Letters/Draft.txt").rename(self.files / "Letters/Sent.txt")
        (self.files / "Letters/Old.txt").unlink()
        self.assertEqual(self.names("Letters"), ["New.txt", "Sent.txt"])
        self.assertEqual(self.names(), ["Archive", "Letters", "Plans", "Sample notes.txt"])
        # And it reaches the Drive on its own, a few seconds later. What was removed is in its trash.
        def there():
            with GOOGLE.lock:
                return sorted((file["name"], file["data"]) for file in GOOGLE.drive.values()
                              if file["parent"] == self.letters and not file["trashed"])
        self.until(lambda: there() == [("New.txt", b"Written here"), ("Sent.txt", b"Dear Sam")], 20)
        self.assertTrue(GOOGLE.drive[self.old]["trashed"])
        self.assertIn("Plans", [file["name"] for file in GOOGLE.drive.values() if file["type"] == FOLDER])
        # What rclone was told about its own changes afterwards takes nothing away again.
        time.sleep(35)
        self.assertEqual(self.names("Letters"), ["New.txt", "Sent.txt"])
        self.assertEqual((self.files / "Letters/New.txt").read_bytes(), b"Written here")


# The account service of a session, with two Drives on. Everything about them is real: the service's own loop
# and signals, rclone, FUSE and the lock. Only the list of accounts and the mail library are stand-ins.
SERVICE = f'''
import os, sys
from pathlib import Path
sys.path[:0] = [{str(HERE)!r}, {str(WORK)!r}]
import hub, drive_mount
from ring import Ring
drive_mount.keyring = Ring
os.umask(0o077)
drives = dict(home={EMAIL!r}, work={OTHER!r})
hub.settings = lambda: dict(servers=dict(), disabled=dict(), drives=drives)
hub.accounts = lambda config: dict((key, (dict(email=email, enabled=["files"]), None)) for key, email in drives.items())
class Library:
    def __init__(self, runtime): self.issues, self.updated = dict(), dict()
    def source_changes(self, service): pass
hub.Library = Library
if os.environ.get("TEST_OLD_SERVICE"):   # As it was: nothing ends rclone when the service is gone.
    start = drive_mount.subprocess.Popen
    drive_mount.subprocess.Popen = lambda words, **more: start(
        words[words.index("/usr/bin/rclone"):] if "/usr/bin/rclone" in words else words, **more)
hub.serve(Path(os.environ["LUMEN_RUN"]))
'''


class Login:
    """One login of the account on this computer: its folder, and its account service in a session of its own."""
    def __init__(self, base, old=False):
        self.runtime = Path(tempfile.mkdtemp(prefix="lumenstep.", dir=base))
        self.drives = base / ("lumen-drive-" + self.runtime.name)
        self.service = subprocess.Popen(
            [sys.executable, "-B", str(WORK / "service" / "hub.py")], start_new_session=True,
            env=dict(os.environ, XDG_RUNTIME_DIR=str(base), LUMEN_RUN=str(self.runtime),
                     **(dict(TEST_OLD_SERVICE="1") if old else {})))

    def published(self):
        try:
            return json.loads((self.runtime / "drive-mounts.json").read_bytes())
        except FileNotFoundError:
            return {}

    def errors(self):
        try:
            return set(json.loads((self.runtime / "drive-errors.json").read_bytes()).values())
        except FileNotFoundError:
            return set()

    def rclones(self):
        return [pid for pid, _, _ in drive_mount.running(self.drives)]

    def mounted(self):
        return [point for point in drive_mount.mount_points() if point.startswith(str(self.drives))]

    def gone(self):
        return not (self.rclones() or self.mounted() or self.drives.exists())


class Logout(Fixture):
    """What becomes of a session's Drives when it ends, and what the next login finds."""
    def setUp(self):
        super().setUp()
        person = Person(approves)
        self.authorize("home")
        person.seen()
        Ring().create_item("LumenStep Drive", drive_mount.attributes("work"), saved("home"))
        (WORK / "service").mkdir(exist_ok=True)
        (WORK / "service/hub.py").write_text(SERVICE)
        self.base = Path(tempfile.mkdtemp(dir=WORK))
        self.logins = []
        self.addCleanup(self.end)

    def end(self):
        for login in self.logins:
            for pid in [*login.rclones(), *([login.service.pid] if login.service.poll() is None else [])]:
                with contextlib.suppress(OSError):
                    os.kill(pid, signal.SIGKILL)
            login.service.wait(10)
            for point in login.mounted():
                subprocess.run(["fusermount3", "-u", "-z", point], check=False)

    def until(self, true, seconds, what):
        began = time.monotonic()
        while not true():
            self.assertLess(time.monotonic() - began, seconds, what)
            time.sleep(0.1)
        return time.monotonic() - began

    def login(self, old=False, opens=True):
        login = Login(self.base, old)
        self.logins.append(login)
        if opens:
            self.until(lambda: len(login.published()) == 2, 40, "both Drives never opened")
            self.assertEqual(login.errors(), set())
        return login

    def files(self, login, email=EMAIL):
        return Path(login.published()["Google Drive · " + email]["path"])

    def there(self, name):
        with GOOGLE.lock:
            return any(file["name"] == name and not file["trashed"] for file in GOOGLE.drive.values())

    def free(self):
        """Whether the next login can have both Drives."""
        for key in ("home", "work"):
            with (drive_mount.ROOT / key / "transfers/owner.lock").open("a") as lock:
                try:
                    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                except BlockingIOError:
                    return False
        return True

    def test_every_way_a_session_ends_closes_its_drives(self):
        for ending in ("hangup", "folder removed", signal.SIGTERM, signal.SIGINT):
            with self.subTest(ending):
                login = self.login()
                self.assertFalse(self.free())
                # Someone looks into a Drive, and something saved a moment ago has not gone up yet.
                looking = subprocess.Popen(["sleep", "60"], cwd=self.files(login))
                self.addCleanup(looking.wait)
                self.addCleanup(looking.kill)
                name = f"Saved before {ending}.txt"
                (self.files(login) / name).write_bytes(b"Not lost")
                if ending == "hangup":
                    os.killpg(login.service.pid, signal.SIGHUP)   # The whole session hears it, rclone too.
                elif ending == "folder removed":
                    shutil.rmtree(login.runtime)
                else:
                    login.service.send_signal(ending)
                took = self.until(lambda: login.service.poll() is not None and login.gone(), 16, "the Drives stayed")
                self.assertEqual(login.service.returncode, 0)
                self.assertTrue(self.free())
                print(f"{ending}: both Drives closed after {took:.1f} s", file=sys.stderr)
                shutil.rmtree(login.runtime, ignore_errors=True)
        # What had not gone up is kept, and goes up at the next login.
        self.login()
        self.until(lambda: all(self.there(f"Saved before {ending}.txt")
                               for ending in ("hangup", "folder removed", signal.SIGTERM, signal.SIGINT)),
                   60, "something saved was lost")

    def test_drives_that_do_not_end_are_ended_together(self):
        login = self.login()
        for pid in login.rclones():
            os.kill(pid, signal.SIGSTOP)
        login.service.send_signal(signal.SIGHUP)
        took = self.until(lambda: login.service.poll() is not None, 22, "the service never ended")
        # One after the other would take twice as long.
        self.assertGreaterEqual(took, drive_mount.FINISH - 1)
        self.assertLess(took, 2 * drive_mount.FINISH - 1)
        self.assertTrue(login.gone())
        self.assertTrue(self.free())

    def test_a_service_that_is_killed_takes_its_drives_with_it(self):
        login = self.login()
        login.service.kill()
        login.service.wait()
        self.until(lambda: not login.rclones() and self.free(), 10, "rclone outlived its service")
        # Its folders stay, with what signs in to the Drives in them, until the next login clears them.
        self.assertTrue(login.drives.exists())
        shutil.rmtree(login.runtime)
        self.login()
        self.until(login.gone, 10, "what the ended login left was not cleared")

    def test_drives_an_earlier_version_left_running_do_not_keep_the_next_login_out(self):
        old = self.login(old=True)
        old.service.kill()
        old.service.wait()
        shutil.rmtree(old.runtime)
        time.sleep(1)
        self.assertEqual((len(old.rclones()), len(old.mounted()), self.free()), (2, 2, False))
        # And one from before that, already empty.
        (self.base / "lumen-drive-lumenstep.earlier0/home").mkdir(parents=True)
        began = time.monotonic()
        self.login()
        print(f"the next login had both Drives after {time.monotonic() - began:.1f} s", file=sys.stderr)
        self.until(old.gone, 10, "what the ended login left was not cleared")
        self.assertEqual(len(list(self.base.glob("lumen-drive-*"))), 1)

    def test_a_login_that_is_still_open_keeps_its_drives(self):
        first = self.login()
        second = self.login(opens=False)
        self.until(lambda: second.errors() == {drive_mount.ELSEWHERE}, 15, "it did not say who has the Drives")
        time.sleep(9)
        self.assertEqual((len(first.rclones()), len(first.mounted()), second.published()), (2, 2, {}))
        self.assertIsNone(first.service.poll())
        # Logged out there, the Drives open here without anybody asking again.
        shutil.rmtree(first.runtime)
        self.until(lambda: len(second.published()) == 2, 45, "the Drives never came over")
        self.assertEqual(second.errors(), set())


class Settings(Fixture):
    """The switch in Settings, through the model the shell keeps and the hub it runs."""
    def setUp(self):
        super().setUp()
        self.turns, self.published = [], 0
        self.model = online_accounts.OnlineAccounts(True, lambda *call: self.turns.append(call), self.publish,
                                                    hub=str(WORK / "hub.py"))
        self.addCleanup(self.model.close)
        config = WORK / "home/.local/share/lumenstep/library/accounts.json"
        config.unlink(missing_ok=True)
        self.model.refresh()
        self.settle()
        self.assertEqual(self.model.snapshot()["error"], "")
        self.account = self.model.snapshot()["accounts"][0]["id"]

    def publish(self):
        self.published += 1

    def settle(self, until=None, seconds=30):
        """Let the shell's main loop take what its worker hands it, until nothing is waiting."""
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            while self.turns:
                call = self.turns.pop(0)
                call[0](*call[1:])
            if until() if until else not (self.model.pending or self.model.reading or self.turns):
                return
            time.sleep(0.02)
        raise AssertionError(("did not settle", self.model.snapshot()))

    def drive(self):
        return "files" in self.model.snapshot()["accounts"][0]["enabled"]

    def controls(self):
        """The hub's control processes that are still running."""
        listed = subprocess.run(["pgrep", "-f", f"{WORK / 'hub.py'} control"], capture_output=True, text=True).stdout
        return listed.split()


class FromSettings(Settings):
    def test_on(self):
        person = Person(approves)
        self.model.toggle(self.account, "files", 1)
        waiting = self.model.snapshot()
        # Everything waits but this Drive switch, which can turn it off again. The row says what is happening.
        self.assertEqual((waiting["busy"], waiting["signIn"]), (True, self.account))
        self.assertEqual(waiting["row"], dict(id=self.account, service="files", error=False,
                                              text=online_accounts.DRIVE_SIGN_IN))
        self.assertIn("Drive is on.", person.seen()[2])
        self.settle()
        after = self.model.snapshot()
        self.assertEqual((after["busy"], after["signIn"], after["row"], after["error"]), (False, "", {}, ""))
        self.assertTrue(self.drive())
        self.assertEqual(after["accounts"][0]["drive"], dict(status="Getting Drive ready…", attention=False))
        self.assertIsNotNone(saved(self.account))

    def test_with_only_the_registration_a_release_carries(self):
        """As installed from a registered release: the file is the package's, and nobody has one of their own.

        With LUMEN_SIGN_IN_PACKAGES, google/sign-in-test installs the built packages first, and the file
        and the direct client are the ones they carry.
        """
        packaged, client, direct = drive_mount.PACKAGED_CLIENT, CLIENT[0], [sys.executable, "-B", str(HERE / "accounts.py")]
        if os.environ.get("LUMEN_SIGN_IN_PACKAGES"):
            self.assertEqual((packaged.stat().st_uid, packaged.stat().st_mode & 0o777), (0, 0o644))
            carried = json.loads(packaged.read_text())["installed"]
            self.assertEqual(set(carried), {"project_id", "client_id", "client_secret"})
            client, direct = carried["client_id"], ["/usr/bin/lumenstep-accounts"]
        else:
            self.assertFalse(packaged.exists())
            packaged.parent.mkdir(parents=True, exist_ok=True)
            packaged.write_text(REGISTRATION.read_text())
            packaged.chmod(0o644)
            self.addCleanup(packaged.unlink)
        REGISTRATION.unlink()
        self.model.refresh()
        self.settle()
        self.assertIn("files", self.model.snapshot()["accounts"][0]["available"])
        person = Person(approves)
        self.model.toggle(self.account, "files", 1)
        self.assertIn("Drive is on.", person.seen()[2])
        self.settle()
        self.assertTrue(self.drive())
        # Google was asked as LumenStep, for Drive and for nothing else.
        asked = dict(GOOGLE.asked)
        self.assertEqual((asked["client_id"], asked["scope"]), (client, "https://www.googleapis.com/auth/drive"))
        # The direct client is a developer's tool with a registration of its own. It does not borrow this one
        # to ask Google for mail, calendar and contacts: it stops before a browser opens.
        before = openings()
        tried = subprocess.run([*direct, "connect", "mail", "contacts", "calendar"], capture_output=True, text=True, timeout=60)
        self.assertEqual((tried.returncode, tried.stderr.strip().splitlines()[-1:]),
                         (1, ["No Google registration. See the Online Accounts setup guide."]))
        self.assertEqual((openings(), GOOGLE.asked), (before, asked))

    def test_cancel_is_said_under_the_switch_and_not_as_an_error(self):
        person = Person(lambda address: fetch(google_sends(sent_on(address), "cancel")))
        self.model.toggle(self.account, "files", 1)
        person.seen()
        self.settle()
        after = self.model.snapshot()
        self.assertEqual(after["row"], dict(id=self.account, service="files", error=False, text="Drive wasn't turned on."))
        self.assertEqual((after["busy"], after["error"], self.drive()), (False, "", False))
        self.assertIsNone(saved(self.account))

    def test_off_during_the_wait_stops_it(self):
        before = openings()
        self.model.toggle(self.account, "files", 1)
        address = sent_on(opened(before + 1))
        began = time.monotonic()
        self.model.toggle(self.account, "files", 0)
        stopped = self.model.snapshot()
        # At once the switch is off and says what it says when Drive is off.
        self.assertEqual((stopped["signIn"], stopped["row"], self.drive()), ("", {}, False))
        self.settle()
        self.assertLess(time.monotonic() - began, 5)
        self.assertEqual(self.controls(), [])
        after = self.model.snapshot()
        self.assertEqual((after["busy"], after["row"], after["error"], self.drive()), (False, {}, "", False))
        self.assertIsNone(saved(self.account))
        # Google's page is still open in the browser. Finishing it now turns nothing on.
        self.assertIn("Turn on Drive in Settings to try again.", fetch(google_sends(address))[2])
        self.settle()
        self.assertFalse(self.drive())
        self.assertIsNone(saved(self.account))

    def test_flipped_quickly_several_times(self):
        before = openings()
        for on in (1, 0, 1, 0, 1, 0, 1):
            self.model.toggle(self.account, "files", on)
        # The last word was on. One sign-in is waiting, and the ones turned off before their turn never
        # opened a browser.
        self.settle(lambda: self.model.pending == 1 and openings() > before and len(self.controls()) == 1)
        self.assertEqual(self.model.snapshot()["signIn"], self.account)
        self.assertLessEqual(openings() - before, 2)
        person = Person(approves, openings())
        self.assertIn("Drive is on.", person.seen()[2])
        self.settle()
        self.assertTrue(self.drive())
        self.assertEqual(self.controls(), [])
        # And off, the last word the other way.
        for on in (0, 1, 0):
            self.model.toggle(self.account, "files", on)
        self.settle()
        self.assertFalse(self.drive())
        self.assertIsNone(saved(self.account))
        self.assertEqual(self.controls(), [])

    def test_off_in_the_moment_it_finished(self):
        person = Person(approves)
        self.model.toggle(self.account, "files", 1)
        person.seen()
        # The sign-in is done in the hub, and the shell has not heard yet.
        for _ in range(200):
            if not self.controls():
                break
            time.sleep(0.05)
        self.model.toggle(self.account, "files", 0)
        self.settle()
        self.assertFalse(self.drive())
        self.assertIsNone(saved(self.account))

    def test_settings_closed_during_the_wait(self):
        # The shell keeps the model when the window closes: nobody is told, and nothing is stopped.
        person = Person(approves)
        self.model.toggle(self.account, "files", 1)
        told = self.published
        self.model.publish = lambda: None
        self.assertIn("Drive is on.", person.seen()[2])
        self.settle()
        self.assertEqual(self.published, told)
        # Opened again, the page shows the Drive that was turned on meanwhile.
        self.assertTrue(self.drive())
        self.assertEqual(self.model.snapshot()["row"], {})

    def cut_off(self, how):
        patcher = patch.dict(os.environ, TEST_AFTER_SIGN_IN=how)
        patcher.start()
        self.addCleanup(patcher.stop)

    def test_cut_off_when_the_token_was_saved_nothing_of_it_stays(self):
        # The hub is ended from outside, as it is when it takes too long, in the moment after the sign-in
        # saved its token and before Drive was recorded as on.
        self.cut_off("at once")
        person = Person(approves)
        self.model.toggle(self.account, "files", 1)
        person.seen()
        self.settle()
        after = self.model.snapshot()
        self.assertEqual(after["row"], dict(id=self.account, service="files", error=True, text=online_accounts.FAILED))
        self.assertEqual((after["busy"], self.drive()), (False, False))
        self.assertIsNone(saved(self.account))
        self.assertEqual(self.controls(), [])

    def test_turned_off_when_the_token_was_saved_nothing_of_it_stays(self):
        # Off arrives in that same moment: the sign-in no longer hears it, and the hub just ends.
        self.cut_off("waits")
        person = Person(approves)
        self.model.toggle(self.account, "files", 1)
        person.seen()
        for _ in range(200):
            if saved(self.account):
                break
            time.sleep(0.05)
        self.assertIsNotNone(saved(self.account))
        self.model.toggle(self.account, "files", 0)
        self.settle()
        after = self.model.snapshot()
        self.assertEqual((after["busy"], after["row"], after["error"], self.drive()), (False, {}, "", False))
        self.assertIsNone(saved(self.account))
        self.assertEqual(self.controls(), [])

    def test_off_forgets_a_token_whether_or_not_drive_was_on_record(self):
        # What an earlier version could leave behind: a token for a Drive that is shown as off.
        Ring().create_item("LumenStep Drive", drive_mount.attributes(self.account), b"left behind")
        self.assertFalse(self.drive())
        self.model.toggle(self.account, "files", 0)
        self.settle()
        self.assertIsNone(saved(self.account))
        Ring().create_item("LumenStep Drive", drive_mount.attributes(self.account), b"left behind")
        self.model.remove(self.account)
        self.settle()
        self.assertIsNone(saved(self.account))

    def offered(self):
        return "files" in self.model.snapshot()["accounts"][0]["available"]

    def test_without_a_registration_drive_is_not_offered(self):
        self.assertTrue(self.offered())
        REGISTRATION.unlink()
        self.model.refresh()
        self.settle()
        self.assertFalse(self.offered())
        self.assertNotIn("registered", online_accounts.hub_call(dict(op="list"), 30, str(WORK / "hub.py")))
        before = openings()
        with self.assertRaises(ValueError):
            self.model.toggle(self.account, "files", 1)
        # Asked all the same, the account service refuses. No browser is opened and nothing signs in instead.
        asked = dict(op="toggle", id=self.account, service="files", enabled=True)
        self.assertEqual(online_accounts.hub_call(asked, 30, str(WORK / "hub.py")), dict(error="This service is unavailable."))
        self.assertEqual(openings(), before)
        self.assertEqual((self.drive(), saved(self.account), working_files()), (False, None, []))

    def test_a_drive_that_is_on_stays_without_a_registration_and_is_gone_once_off(self):
        person = Person(approves)
        self.model.toggle(self.account, "files", 1)
        person.seen()
        self.settle()
        self.assertTrue(self.drive())
        REGISTRATION.unlink()
        before = openings()
        self.model.refresh()
        self.settle()
        # Still offered to this account, and still on: the row is there to say how Drive is and to turn it off.
        self.assertTrue(self.offered() and self.drive())
        self.assertEqual(self.model.snapshot()["accounts"][0]["drive"], dict(status="Getting Drive ready…", attention=False))
        self.assertEqual(rclone(saved(self.account), "lsf", "lumen:")[:2], (0, "Sample notes.txt\n"))
        self.model.toggle(self.account, "files", 0)
        self.settle()
        after = self.model.snapshot()
        self.assertEqual((after["busy"], after["row"], after["error"]), (False, {}, ""))
        self.assertFalse(self.offered() or self.drive())
        self.assertIsNone(saved(self.account))
        with self.assertRaises(ValueError):
            self.model.toggle(self.account, "files", 1)
        self.assertEqual(openings(), before)


if __name__ == "__main__":
    unittest.main()
