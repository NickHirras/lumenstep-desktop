# SPDX-License-Identifier: GPL-2.0-or-later
"""Turning Drive on with a registration of LumenStep's own, against a stand-in for Google.

google/sign-in-test runs this in a container with no network, in which Google's names lead to the
container itself. The registration is made up, the browser is a stand-in that does what a person
would, and the saved passwords are files in a folder. The hub, the Settings model, the sign-in and
rclone are the real ones. Never a real account: anywhere else every test here is skipped.
"""
import base64
import configparser
import contextlib
import hashlib
import http.client
import io
import json
import os
import secrets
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
            self.reply(302, location=said["redirect_uri"] + "?" + urlencode(answer))
        elif not self.account():
            self.reply(401, dict(error="no token"))
        elif url.path == "/drive/v3/about":
            self.reply(200, dict(user=dict(emailAddress=self.account()), storageQuota=dict(limit="100", usage="1")))
        elif url.path == "/drive/v3/files/root":
            self.reply(200, dict(id="root-of-" + self.account(), name="My Drive",
                                 mimeType="application/vnd.google-apps.folder"))
        elif url.path == "/drive/v3/files":
            self.reply(200, dict(files=[dict(id="one", name="Sample notes.txt", mimeType="text/plain", size="12",
                                             modifiedTime="2026-01-02T03:04:05.000Z", md5Checksum="0" * 32,
                                             parents=["root-of-" + self.account()], trashed=False)]))
        else:
            self.reply(404, dict(error="not here"))

    def do_POST(self):
        google = self.server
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
        self.settle()
        threading.Thread(target=self.serve_forever, daemon=True).start()

    def settle(self):
        """The person is signed in to Google as the account in Settings, and Google gives what is asked."""
        self.account, self.refuse, self.lasts, self.grants = EMAIL, False, 3599, None
        del self.seen[:]

    def handle_error(self, request, address):
        pass    # a caller that does not trust the certificate hangs up, which is one of the tests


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


def google_sends(address, person="approve"):
    """Where Google sends the browser after its page, for a person who approves or cancels."""
    status, headers, _ = fetch(address, {"X-Person": person})
    assert status == 302, status
    return headers["Location"]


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
    return fetch(google_sends(address))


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
        self.assertEqual(working_files(), [])
        self.assertEqual(self.logged(), [])
        # One answer was accepted. Nobody listens at that address any more.
        with self.assertRaises(ConnectionRefusedError):
            fetch(asked["redirect_uri"] + "?" + urlencode(dict(code="again", state=asked["state"])))
        self.assertIs(signal.getsignal(signal.SIGTERM), signal.SIG_DFL)

    def test_cancel_on_googles_page_is_said_at_once_and_plainly(self):
        person = Person(lambda address: fetch(google_sends(address, "cancel")))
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
            real = google_sends(address)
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
        person = Person(lambda address: address)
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
        self.assertNotIn(("POST", "/token"), GOOGLE.seen)
        self.nothing_left()

    def test_stopped_while_it_waits(self):
        def stops(address):
            time.sleep(0.5)
            os.kill(os.getpid(), signal.SIGTERM)
            return address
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
            given = Path(launch.call_args.args[0][2])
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

    def test_without_a_registration_rclone_signs_in_as_it_did(self):
        REGISTRATION.unlink()
        self.assertFalse(drive_mount.registered())

        def approves_rclone(address):
            self.assertRegex(address, r"^http://127\.0\.0\.1:53682/auth\?state=")
            status, headers, _ = fetch(address)
            return fetch(google_sends(headers["Location"]))
        person = Person(approves_rclone)
        self.authorize()
        status, _, page = person.seen()
        # rclone's own page and rclone's shared registration, as before.
        self.assertEqual(status, 200)
        self.assertIn("Success!", page)
        self.assertNotEqual(GOOGLE.asked["client_id"], CLIENT[0])
        self.assertNotIn("code_challenge", GOOGLE.asked)
        self.assertEqual(rclone(saved(), "lsf", "lumen:")[:2], (0, "Sample notes.txt\n"))
        self.assertEqual(working_files(), [])


class FromSettings(Fixture):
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
        self.assertTrue(self.model.registered)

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

    def test_cancel_is_said_under_the_switch_and_not_as_an_error(self):
        person = Person(lambda address: fetch(google_sends(address, "cancel")))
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
        address = opened(before + 1)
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

    def test_without_a_registration_the_switch_waits_as_it_did(self):
        REGISTRATION.unlink()
        self.model.refresh()
        self.settle()
        self.assertFalse(self.model.registered)
        before = openings()
        self.model.toggle(self.account, "files", 1)
        waiting = self.model.snapshot()
        self.assertEqual((waiting["busy"], waiting["signIn"]), (True, ""))
        address = opened(before + 1)
        # Off does nothing while rclone waits, as before.
        self.model.toggle(self.account, "files", 0)
        self.assertEqual(self.model.snapshot()["busy"], True)
        self.assertEqual(len(self.controls()), 1)
        status, headers, _ = fetch(address)
        self.assertIn("Success!", fetch(google_sends(headers["Location"]))[2])
        self.settle()
        self.assertTrue(self.drive())


if __name__ == "__main__":
    unittest.main()
