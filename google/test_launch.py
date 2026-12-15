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


class GoogleTest(unittest.TestCase):
    def test_oauth(self):
        results = []
        params = {}

        def callback():
            uri = urlsplit(params["redirect_uri"][0])
            for state in ["wrong", params["state"][0]]:
                conn = http.client.HTTPConnection(uri.hostname, uri.port, timeout=3)
                conn.request("GET", "/?" + urlencode(dict(state=state, code="fixture")))
                results.append(conn.getresponse().status)
                conn.close()

        thread = threading.Thread(target=callback)

        def browser(url):
            self.assertTrue(url.startswith("https://accounts.google.com/o/oauth2/v2/auth?"))
            params.update(parse_qs(urlsplit(url).query))
            self.assertEqual(params["scope"], [launch.SCOPES["contacts"]])
            self.assertEqual(params["code_challenge_method"], ["S256"])
            thread.start()
            return True

        with patch.object(launch.webbrowser, "open", browser), patch.object(launch, "request") as mock:
            mock.return_value = {"access_token": "fake", "scope": launch.SCOPES["contacts"]}
            self.assertEqual(launch.authorize({"client_id": "example"}, ["contacts"]), "fake")
            thread.join()
            self.assertEqual(results, [400, 200])
            self.assertEqual(mock.call_args.args, ("oauth2.googleapis.com", "/token"))
            form = mock.call_args.kwargs["form"]
            digest = hashlib.sha256(form["code_verifier"].encode()).digest()
            self.assertEqual(params["code_challenge"], [base64.urlsafe_b64encode(digest).decode().rstrip("=")])
            self.assertEqual(form["code"], "fixture")

    def test_denied_and_partial(self):
        def respond(server):
            server.result = code
        with patch.object(launch.webbrowser, "open", return_value=True), \
                patch.object(launch.Listener, "handle_request", respond), patch.object(launch, "request") as mock:
            code = ""
            with self.assertRaisesRegex(launch.Failure, "denied"):
                launch.authorize({"client_id": "example"}, ["mail"])
            mock.assert_not_called()
            code = "sample"
            mock.return_value = {"scope": launch.SCOPES["mail"], "access_token": "fake"}
            with self.assertRaisesRegex(launch.Failure, "declined"):
                launch.authorize({"client_id": "example"}, ["mail", "calendar"])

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
