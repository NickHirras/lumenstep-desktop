# SPDX-License-Identifier: GPL-2.0-or-later
import base64
import hashlib
import http.client
import json
import tempfile
import threading
import unittest
from pathlib import Path
from unittest.mock import patch
from urllib.parse import parse_qs, urlencode, urlsplit

import launch
import sign_in


def fetch(address):
    """One request, without following anything: status, where it sends the browser, body."""
    url = urlsplit(address)
    connection = http.client.HTTPConnection(url.netloc, timeout=10)
    try:
        connection.request("GET", url.path + ("?" + url.query if url.query else ""))
        response = connection.getresponse()
        return response.status, response.getheader("Location"), response.read().decode()
    finally:
        connection.close()


class Person:
    """In place of the browser: opens the address it is given, and ``does`` what a person would with what Google is asked."""
    def __init__(self, does):
        self.does, self.thread, self.opened, self.asked, self.saw = does, None, None, None, None

    def __call__(self, command, **options):
        # The sign-in starts two things apart from itself. Only the browser is stood in for.
        if command[0] == "xdg-open":
            self.opened = command[1]
            self.thread = threading.Thread(target=self.run, daemon=True)
            self.thread.start()
        return True

    def run(self):
        status, google, _ = fetch(self.opened)
        assert status == 302 and google.startswith("https://accounts.google.com/o/oauth2/v2/auth?"), (status, google)
        self.asked = {key: values[0] for key, values in parse_qs(urlsplit(google).query).items()}
        self.saw = self.does(self.asked)

    def seen(self):
        self.thread.join(10)
        return self.saw


def sends(**answer):
    """Google sends the browser back with this."""
    return lambda asked: fetch(asked["redirect_uri"] + "?" + urlencode(dict(answer, state=asked["state"])))


class GoogleTest(unittest.TestCase):
    def sign_in(self, person, services, **client):
        with patch.object(sign_in, "apart", person), patch.object(sign_in.shutil, "which", return_value="/usr/bin/xdg-open"):
            return launch.authorize(dict(client, client_id="example"), services)

    def test_oauth(self):
        def approves(asked):
            wrong = fetch(asked["redirect_uri"] + "?" + urlencode(dict(state="wrong", code="fixture")))
            return wrong, sends(code="fixture")(asked)
        person = Person(approves)
        with patch.object(launch, "request") as mock:
            mock.return_value = {"access_token": "fake", "scope": launch.SCOPES["contacts"]}
            self.assertEqual(self.sign_in(person, ["contacts"]), "fake")
        wrong, (status, _, page) = person.seen()
        self.assertEqual((wrong[0], status), (400, 200))
        self.assertIn("<h1>Signed in.</h1><p>Return to the LumenStep terminal.</p>", page)
        # The browser was started with an address that says nothing, and learned there what to ask Google.
        self.assertRegex(person.opened, r"^http://127\.0\.0\.1:\d+/[A-Za-z0-9_-]{43}$")
        asked = person.asked
        self.assertEqual((asked["scope"], asked["code_challenge_method"], asked["prompt"], asked["response_type"]),
                         (launch.SCOPES["contacts"], "S256", "select_account", "code"))
        self.assertFalse({"login_hint", "access_type"} & set(asked))
        self.assertEqual(mock.call_args.args, ("oauth2.googleapis.com", "/token"))
        form = mock.call_args.kwargs["form"]
        digest = hashlib.sha256(form["code_verifier"].encode()).digest()
        self.assertEqual(asked["code_challenge"], base64.urlsafe_b64encode(digest).decode().rstrip("="))
        self.assertEqual((form["code"], form["redirect_uri"], form["client_id"]), ("fixture", asked["redirect_uri"], "example"))
        self.assertNotIn("client_secret", form)

    def test_denied_and_partial(self):
        with patch.object(launch, "request") as mock:
            person = Person(sends(error="access_denied"))
            with self.assertRaisesRegex(launch.Failure, "denied"):
                self.sign_in(person, ["mail"])
            self.assertIn("Sign-in was cancelled.", person.seen()[2])
            mock.assert_not_called()
            person = Person(sends(code="sample"))
            mock.return_value = {"scope": launch.SCOPES["mail"], "access_token": "fake"}
            with self.assertRaisesRegex(launch.Failure, "declined"):
                self.sign_in(person, ["mail", "calendar"], client_secret="made-up")
            self.assertIn("Sign-in did not finish.", person.seen()[2])
            self.assertEqual(mock.call_args.kwargs["form"]["client_secret"], "made-up")

    def test_nobody_answers(self):
        person = Person(lambda asked: None)
        with patch.object(launch, "SIGN_IN_LIMIT", 0.5), patch.object(launch, "request") as mock:
            with self.assertRaisesRegex(launch.Failure, "timed out"):
                self.sign_in(person, ["mail"])
            mock.assert_not_called()
        with patch.object(sign_in, "apart", return_value=True), patch.object(sign_in.shutil, "which", return_value=None), \
                self.assertRaisesRegex(launch.Failure, "browser"):
            launch.authorize({"client_id": "example"}, ["mail"])

    def test_snapshot(self):
        def api(host, path, *, token):
            self.assertEqual(token, "fake")
            uri = urlsplit(path)
            params = parse_qs(uri.query)
            if host == "people.googleapis.com":
                self.assertEqual(uri.path, "/v1/people/me/connections")
                if "pageToken" in params:
                    self.assertEqual(params["pageToken"], ["a+b"])
                    return {"connections": [{"phoneNumbers": [{"value": "555"}]}]}
                return {"connections": [{"names": [{"displayName": "Renée"}]}], "nextPageToken": "a+b"}
            if host == "www.googleapis.com":
                self.assertEqual(uri.path, "/calendar/v3/calendars/primary/events")
                self.assertEqual(params["singleEvents"], ["true"])
                return {"items": [{"status": "cancelled"}, {"start": {"date": "2026-12-15"},
                                  "end": {"date": "2026-12-16"}, "summary": "Holiday"},
                                  {"start": {"dateTime": "2026-12-17T10:00:00-06:00"},
                                   "end": {"dateTime": "2026-12-17T11:00:00-06:00"}}]}
            self.assertEqual(host, "gmail.googleapis.com")
            if uri.path == launch.GMAIL:
                self.assertEqual(params["labelIds"], ["INBOX"])
                return {"messages": [{"id": "a"}, {"id": "b"}]}
            self.assertEqual(params["format"], ["full"])
            if uri.path == launch.GMAIL + "/b":
                return {"payload": {"mimeType": "text/html"}, "snippet": "A &amp; B"}
            self.assertEqual(uri.path, launch.GMAIL + "/a")
            return {"payload": {"headers": [{"name": "Subject", "value": "Hello"}],
                                "parts": [{"mimeType": "text/plain", "filename": "private.txt"},
                                          {"mimeType": "text/plain", "body": {"data": "Q2Fmw6k"}}]}}

        with tempfile.TemporaryDirectory() as temp, patch.object(launch, "request", api):
            directory = Path(temp)
            launch.fetch(directory, launch.SCOPES, "fake")
            def rows(name):
                data = (directory / (name + ".json")).read_text()
                self.assertNotIn("fake", data)
                return json.loads(data)["rows"]
            self.assertEqual([x["title"] for x in rows("contacts")], ["Renée", "555"])
            calendar = rows("calendar")
            self.assertEqual(len(calendar), 2)
            self.assertIn("end exclusive", calendar[0]["detail"])
            self.assertIn("-06:00", calendar[1]["detail"])
            self.assertIn("Café", rows("mail")[0]["detail"])
            self.assertIn("[Preview only] A & B", rows("mail")[1]["detail"])

    def test_private_session(self):
        with tempfile.TemporaryDirectory() as home, patch.object(Path, "home", return_value=Path(home)), \
                patch.dict(launch.os.environ, WAYLAND_DISPLAY="fixture"), \
                patch("sys.argv", ["launch.py", "calendar"]), \
                patch.object(launch, "authorize", return_value="fixture-token") as auth, \
                patch.object(launch, "request", return_value={}), \
                patch.object(launch.subprocess, "call") as run:
            config = Path(home) / ".config/lumenstep/google-client.json"
            config.parent.mkdir(parents=True)
            config.write_text('{"installed":{"client_id":"test.apps.googleusercontent.com"}}')
            config.chmod(0o644)
            with self.assertRaises(launch.Failure):
                launch.main()
            auth.assert_not_called()
            config.chmod(0o600)
            def desktop(args, cwd):
                self.assertEqual(args[:-1], ["bash", "desktop/run", "native", "--google-snapshot"])
                directory = Path(args[-1])
                self.assertEqual(directory.stat().st_mode & 0o777, 0o700)
                self.assertEqual(list(directory.iterdir()), [directory / "calendar.json"])
                self.assertEqual((directory / "calendar.json").stat().st_mode & 0o777, 0o600)
                raise RuntimeError("simulated failure")
            run.side_effect = desktop
            with self.assertRaisesRegex(RuntimeError, "simulated failure"):
                launch.main()
            self.assertFalse(Path(run.call_args.args[0][-1]).exists())

    def test_no_redirect(self):
        with patch.object(launch.http.client, "HTTPSConnection") as connection:
            conn = connection.return_value
            conn.getresponse.return_value.status = 302
            with self.assertRaisesRegex(launch.Failure, "302"):
                launch.request("gmail.googleapis.com", "/example", token="fake")
            conn.request.assert_called_once_with("GET", "/example", headers={"Authorization": "Bearer fake"})
            conn.close.assert_called_once()


if __name__ == "__main__":
    unittest.main()
