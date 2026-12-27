# SPDX-License-Identifier: GPL-2.0-or-later
"""Turning Drive on with the real GNOME Web, Firefox and Chrome, against the stand-in for Google.

google/sign-in-browser-test runs this as a made-up person in a container with no network, inside a
Wayland compositor, with the session's own xdg-open first on the path. The browsers are their
publishers' own builds, with a new profile each, started the way the session starts them: xdg-open hands the
address to gio, and gio to the person's browser. Nothing drives them from inside. Where Google's
page needs a click, the pointer clicks it, and a page is reloaded with F5.

The stand-in for Google, the saved passwords as files and the hub are the ones of test_sign_in.py.
The hub writes down everything that reaches the address of a sign-in, whose program sent it and
what it was answered. Each test says what the browser did there, in build/sign-in-browsers/said.log
beside a picture of what the person saw. Never a real account.
"""
import json
import os
import shutil
import signal
import subprocess
import threading
import time
import unittest
import unittest.mock
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

import test_sign_in as T
from test_sign_in import EMAIL, GOOGLE, WORK

if not os.environ.get("WAYLAND_DISPLAY") or os.getuid() == 0:
    raise unittest.SkipTest("only as a person in a Wayland session of the test's own: run google/sign-in-browser-test")

OUT = Path(os.environ["TEST_OUT"])
KNOCKS = WORK / "knocks"
HOME = Path(os.environ["HOME"])
# The stand-in that test_sign_in.py puts where a browser would open gives way to the session's own.
(WORK / "bin/xdg-open").unlink()
SAID = open(OUT / "said.log", "a", buffering=1)
# A session has the person's saved passwords open, as signing in opens them. A browser that finds them
# closed asks for their password before it shows anything.
if shutil.which("gnome-keyring-daemon"):
    subprocess.run(["gnome-keyring-daemon", "--daemonize", "--unlock", "--components=secrets"], input=b"made-up\n",
                   stdout=subprocess.DEVNULL, check=True)


def say(text):
    print(text, file=SAID)


class Page(BaseHTTPRequestHandler):
    """Some page the person already has open."""
    def do_GET(self):
        body = b"<!doctype html><meta charset=utf-8><title>Sample page</title><h1>A page that was open before</h1>"
        self.send_response(200 if self.path == "/" else 404)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *_):
        pass


SAMPLE = ThreadingHTTPServer(("127.0.0.1", 0), Page)
threading.Thread(target=SAMPLE.serve_forever, daemon=True).start()
SAMPLE_PAGE = "http://127.0.0.1:%d/" % SAMPLE.server_address[1]


def windows():
    """Every window the compositor has, as "app: title"."""
    return subprocess.run(["wlrctl", "toplevel", "list"], capture_output=True, text=True).stdout.splitlines()


def shot(name, settle=1.5):
    time.sleep(settle)
    subprocess.run(["grim", str(OUT / f"{name}.png")], check=True)


def click_the_page():
    """A click in the middle of the screen, where the browser shows its page."""
    subprocess.run(["wlrctl", "pointer", "move", "-5000", "-5000"], check=True)
    subprocess.run(["wlrctl", "pointer", "move", "720", "560"], check=True)
    time.sleep(0.4)
    subprocess.run(["wlrctl", "pointer", "click", "left"], check=True)


def knocks():
    """What reached the address of a sign-in, in order: what was asked, whose program held it, what was answered."""
    return [json.loads(line)[1:] for line in KNOCKS.read_text().splitlines()] if KNOCKS.exists() else []


def until(test, what, seconds=60):
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        found = test()
        if found:
            return found
        time.sleep(0.2)
    raise AssertionError(f"timed out waiting for {what}; windows: {windows()}; at the address: {knocks()}")


class Browser(T.Settings):
    """One browser as the person's own. A subclass names its desktop entry, its program and what its
    processes are called where that is not the program's name."""
    entry = program = process = None

    @classmethod
    def setUpClass(cls):
        if not cls.entry:
            raise unittest.SkipTest("a browser is named by a subclass")
        if not shutil.which(cls.program):
            raise unittest.SkipTest(f"{cls.program} is not installed")
        # The person chose this browser, as Settings writes it.
        chosen = HOME / ".config/mimeapps.list"
        chosen.parent.mkdir(parents=True, exist_ok=True)
        chosen.write_text("[Default Applications]\n" + "".join(
            f"{kind}={cls.entry}\n" for kind in ("x-scheme-handler/http", "x-scheme-handler/https", "text/html")))
        cls.trusts(WORK / "ca.pem")
        say(f"\n== {cls.program}: " + subprocess.run([cls.program, "--version"], capture_output=True, text=True).stdout.strip())

    @classmethod
    def tearDownClass(cls):
        cls.quit()

    @classmethod
    def running(cls):
        return subprocess.run(["pgrep", "-u", str(os.getuid()), "-f", cls.process or cls.program],
                              capture_output=True).returncode == 0

    @classmethod
    def quit(cls, how=signal.SIGTERM):
        subprocess.run(["pkill", f"-{int(how)}", "-u", str(os.getuid()), "-f", cls.process or cls.program])
        for _ in range(100):
            if not cls.running():
                break
            time.sleep(0.2)

    def setUp(self):
        super().setUp()
        KNOCKS.unlink(missing_ok=True)
        patcher = unittest.mock.patch.dict(os.environ, TEST_KNOCKS=str(KNOCKS))
        patcher.start()
        self.addCleanup(patcher.stop)

    def tearDown(self):
        # A sign-in that a failed test left waiting is not the next test's to wait for.
        for control in self.controls():
            os.kill(int(control), signal.SIGKILL)

    def shot(self, name, settle=1.5):
        shot(f"{self.program}-{name}", settle)

    def reload(self, done, what):
        """Reload, as the keyboard asks for it, until done() says it happened.

        A key from a keyboard that has only just been plugged in may be lost, so it is pressed again."""
        for _ in range(8):
            subprocess.run(["wtype", "-s", "400", "-k", "F5", "-s", "200"], check=True)
            end = time.monotonic() + 3
            while time.monotonic() < end:
                if done():
                    return
                time.sleep(0.2)
        raise AssertionError(f"reloading did not bring {what}; windows: {windows()}; at the address: {knocks()}")

    def at_google(self):
        """How often Google's page was asked for."""
        return sum(1 for _, path in GOOGLE.seen if path.startswith("/o/oauth2"))

    def open(self, address):
        """As anything in the session opens an address."""
        subprocess.run(["xdg-open", address], check=True, timeout=60)

    def turn_on(self, name, google_page=False, first=None):
        """Turn Drive on in Settings and follow the browser to the end. What reached the address meanwhile.

        With a page of Google's, first is what happens there before Continue is pressed."""
        GOOGLE.page = google_page
        began = time.monotonic()
        self.model.toggle(self.account, "files", 1)
        if google_page:
            until(self.at_google, "the browser at Google's page", 120)
            self.shot(f"{name}-google")
            if first:
                first()
            click_the_page()
        try:
            self.settle(lambda: not self.model.pending, 90)
        except AssertionError:
            self.shot(f"{name}-stuck")
            say(f"-- {name}: no end after 90 s. Windows: {windows()}. At the address of the sign-in: {knocks()}")
            raise
        took = time.monotonic() - began
        self.shot(f"{name}-end")
        after = self.model.snapshot()
        self.assertEqual((after["error"], after["row"]), ("", {}), knocks())
        self.assertTrue(self.drive(), knocks())
        self.assertIsNotNone(T.saved(self.account))
        came = knocks()
        say(f"-- {name}: Drive is on after {took:.1f} s. At the address of the sign-in:")
        for line in came:
            say("   " + " | ".join(str(word) for word in line))
        return came

    def check(self, came):
        """The browser asked for the first address once and was sent on, came back once, and read our last page."""
        asked = [line[1] for line in came if line[0] == "asked"]
        answers = [tuple(line[1:]) for line in came if line[0] == "answered"]
        first = [request for request in asked if T.sign_in.START.fullmatch(request.split(" ")[1] if " " in request else "")]
        self.assertEqual(len(first), 1, came)
        self.assertEqual(answers.count(("302 Found", "sent on to " + T.sign_in.AUTHORIZE)), 1, came)
        self.assertEqual(answers.count(("200 OK", "Drive is on.")), 1, came)
        # The kernel said whose program it was each time, and it was the person's.
        held = [tuple(line[1:]) for line in came if line[0] == "held by"]
        self.assertEqual(held, [(os.getuid(), "of this account")] * len(held), came)
        self.assertGreaterEqual(len(held), 2, came)
        self.assertNotIn("This page only opens once.", [title for _, title in answers], came)
        # Everyone who said anything was heard to the end. A browser that is hung up on may ask again by
        # itself, as Firefox does, or show the person that the site cannot be reached, as Chrome does.
        # Chrome also connects ahead of what it asks and leaves some of those unused: they said nothing.
        left = [(line[1], came[at + 1][0] if at + 1 < len(came) else None)
                for at, line in enumerate(came) if line[0] == "left"]
        unheard = [said for said, then in left if then != "asked"]
        self.assertEqual(unheard, [0] * len(unheard), came)
        self.assertEqual(len(left) - len(unheard), len(asked), came)

    def test_1_started_by_the_sign_in(self):
        self.assertFalse(self.running())
        came = self.turn_on("1-not-running")
        self.check(came)

    def test_2_already_open_with_another_page(self):
        if not self.running():
            self.open(SAMPLE_PAGE)
        self.open(SAMPLE_PAGE)
        until(lambda: [1 for window in windows() if "Sample page" in window], "the page that was open before")
        self.check(self.turn_on("2-already-open"))

    def test_3_with_a_page_of_googles_to_read_and_press_continue_on(self):
        # Longer than a request has to arrive in, as anyone takes there.
        came = self.turn_on("3-continue", google_page=True, first=lambda: time.sleep(T.sign_in.REQUEST + 2))
        self.check(came)

    def test_4_the_first_address_opened_again(self):
        # What a browser does that brings its pages back, or a person who opens the address from its history.
        GOOGLE.page = True
        self.model.toggle(self.account, "files", 1)
        until(self.at_google, "the browser at Google's page", 120)
        first = next(line[1].split(" ")[1] for line in knocks() if line[0] == "asked")
        port = next(line[2][0] for line in knocks() if line[0] == "asked")
        self.open(f"http://{port}{first}")
        until(lambda: ["200 OK", "This page only opens once."] in [line[1:] for line in knocks() if line[0] == "answered"],
              "our page at the first address")
        self.shot("4-first-address-again", settle=4)
        came = knocks()
        self.model.toggle(self.account, "files", 0)
        self.settle(lambda: not self.model.pending, 60)
        say("-- 4-first-address-again:")
        for line in came:
            say("   " + " | ".join(str(word) for word in line))
        # It sent the browser on the first time only, and the browser asked for nothing else of ours.
        answers = [line[1:] for line in came if line[0] == "answered"]
        self.assertEqual(answers, [["302 Found", "sent on to " + T.sign_in.AUTHORIZE], ["200 OK", "This page only opens once."]])

    def test_5_reload_of_the_last_page(self):
        self.check(self.turn_on("5-on"))
        KNOCKS.unlink()
        before = windows()
        self.reload(lambda: windows() != before, "anything else than our last page")
        self.shot("5-reloaded", settle=3)
        say(f"-- 5-reloaded: windows {windows()}; at the address since: {knocks()}; Drive on: {self.drive()}")
        self.assertEqual(knocks(), [])
        self.assertTrue(self.drive())

    def test_6_googles_page_reloaded(self):
        def again():
            self.reload(lambda: self.at_google() > 1, "Google's page again")
            self.shot("6-google-reloaded")
        came = self.turn_on("6-reload-at-google", google_page=True, first=again)
        say(f"   Google's page was asked for {self.at_google()} times")
        self.check(came)


class Firefox(Browser):
    entry, program = "firefox-esr.desktop", "firefox-esr"

    @classmethod
    def trusts(cls, authority):
        # Firefox keeps its own list of authorities. Its policies add the stand-in's. They also make the
        # person someone who has opened Firefox before: Mozilla's build covers a new person's first page
        # with its terms of use until they press Continue.
        Path("/usr/lib/firefox-esr/distribution/policies.json").write_text(json.dumps(
            dict(policies=dict(Certificates=dict(Install=[str(authority)]), SkipTermsOfUse=True))))


class Chrome(Browser):
    entry, program, process = "google-chrome.desktop", "google-chrome", "/opt/google/chrome/chrome"

    @classmethod
    def trusts(cls, authority):
        # Someone who has opened Chrome before: it asks nothing about itself before it shows a page.
        (HOME / ".config/google-chrome").mkdir(parents=True, exist_ok=True)
        (HOME / ".config/google-chrome/First Run").touch()
        store = HOME / ".pki/nssdb"
        store.mkdir(parents=True, exist_ok=True)
        subprocess.run(["certutil", "-d", f"sql:{store}", "-N", "--empty-password"], check=True, capture_output=True)
        subprocess.run(["certutil", "-d", f"sql:{store}", "-A", "-t", "C,,", "-n", "sign-in test", "-i", str(authority)],
                       check=True, capture_output=True)


class Web(Browser):
    """GNOME Web, the browser a LumenStep installed from the ISO comes with."""
    entry, program = "org.gnome.Epiphany.desktop", "epiphany"

    @classmethod
    def trusts(cls, authority):
        # GNOME Web trusts whom the computer trusts. The test's launcher made that list the person's to add to.
        with open("/etc/ssl/certs/ca-certificates.crt", "a") as trusted:
            trusted.write(Path(authority).read_text())


del Browser     # only the browsers themselves are tests

if __name__ == "__main__":
    subprocess.run(["wlr-randr", "--output", "HEADLESS-1", "--custom-mode", "1440x900"], check=False)
    unittest.main()
