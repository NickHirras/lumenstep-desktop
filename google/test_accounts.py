# SPDX-License-Identifier: GPL-2.0-or-later
"""All SDK methods use a recording HTTP transport. No real credentials or network."""
import base64
import json
import socket
import tempfile
import threading
import unittest
from email import message_from_bytes
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock, patch

import httplib2
import requests

import accounts
from provider import Google, SCOPES, Transport, contact, event, message, validate, Conflict

PERSON = {"resourceName": "people/c7", "metadata": {"sources": [{"type": "CONTACT", "etag": "v1"}]},
          "names": [{"displayName": "Jo Smith", "givenName": "Jo", "familyName": "Smith"}],
          "emailAddresses": [{"value": "one@example.invalid"}, {"value": "two@example.invalid"}]}
EVENT = {"id": "event1", "etag": '"old"', "summary": "Review", "organizer": {"self": True},
         "start": {"date": "2027-01-01"}, "end": {"date": "2027-01-02"}}
MAIL = {"id": "abc", "historyId": "123", "labelIds": ["INBOX", "UNREAD"],
        "payload": {"headers": [{"name": "Subject", "value": "Check in"}]}, "snippet": "Preview"}
PROFILE = dict(email="me@example.invalid", services=list(SCOPES), sub="fixture", client_id="example")
SEND = dict(service="mail", action="send", values=["you@example.invalid", "Hello", "Test text"])


class FakeHTTP:
    def __init__(self):
        self.calls = []
        self.responses = []

    def request(self, uri, method, body=None, headers=None, **kwargs):
        self.calls.append((method, uri, json.loads(body) if body else {}, headers))
        status, result = self.responses.pop(0)
        return httplib2.Response({"status": str(status)}), json.dumps(result).encode()


class TestGoogle(unittest.TestCase):
    def setUp(self):
        self.http = FakeHTTP()
        self.google = Google(self.http, PROFILE["email"], SCOPES)

    def test_contacts(self):
        self.http.responses = [(200, {"connections": [PERSON], "nextPageToken": "p+1"}),
                               (200, {}), (200, PERSON), (200, {}), (200, {}), (200, PERSON), (200, {})]
        old, = self.google.pull("contacts")
        self.assertIn("pageToken=p%2B1", self.http.calls[-1][1])
        values = ["Jo", "Smith", "new@example.invalid", ""]
        self.google.push("contacts", "edit", values, old)
        method, uri, data, _ = self.http.calls[-1]
        self.assertEqual(method, "PATCH")
        self.assertIn("updatePersonFields=emailAddresses", uri)
        self.assertEqual(data["metadata"], PERSON["metadata"])
        self.assertEqual(data["emailAddresses"][1], PERSON["emailAddresses"][1])
        self.assertNotIn("names", data)
        self.google.push("contacts", "create", values, None)
        self.assertIn("people:createContact", self.http.calls[-1][1])
        self.google.push("contacts", "delete", [], old)
        self.assertEqual(self.http.calls[-1][0], "DELETE")
        self.http.responses = [(200, PERSON)]
        with self.assertRaises(Conflict):
            self.google.push("contacts", "delete", [], dict(old, version="stale"))
        self.assertEqual(self.http.calls[-1][0], "GET")

    def test_calendar(self):
        self.http.responses = [(200, {"items": [EVENT, {"status": "cancelled"}]}),
                               (200, {}), (200, {}), (200, {})]
        old, = self.google.pull("calendar")
        values = ["Meeting", "2027-01-04T10:00:00-06:00", "2027-01-04T11:00:00-06:00", "Room"]
        self.google.push("calendar", "create", values, None)
        self.assertEqual(self.http.calls[-1][2]["start"], {"dateTime": values[1]})
        self.google.push("calendar", "edit", ["Other", *old["values"][1:]], old)
        self.assertEqual(self.http.calls[-1][2]["end"], EVENT["end"])
        self.google.push("calendar", "delete", [], old)
        for call in self.http.calls[-2:]:
            self.assertEqual(call[-1]["If-Match"], EVENT["etag"])
        with self.assertRaises(ValueError):
            validate("calendar", "create", ["Bad", "2027-01-05", "2027-01-02", ""], None)
        with self.assertRaises(Conflict):
            validate("calendar", "delete", [], event(dict(EVENT, attendees=[{}])))

    def test_mail(self):
        self.http.responses = [(200, {"messages": [{"id": "abc"}]}), (200, MAIL)] + [(200, {})] * 6
        old, = self.google.pull("mail")
        self.assertTrue(old["unread"])
        for action, key, label in [("read", "remove", "UNREAD"), ("unread", "add", "UNREAD"),
                                   ("star", "add", "STARRED"), ("unstar", "remove", "STARRED")]:
            self.google.push("mail", action, [], old)
            self.assertEqual(self.http.calls[-1][2], {key + "LabelIds": [label]})
        self.google.push(**SEND, old=None)
        mime = message_from_bytes(base64.urlsafe_b64decode(self.http.calls[-1][2]["raw"]))
        self.assertEqual(mime["From"], PROFILE["email"])
        self.assertEqual(mime["To"], SEND["values"][0])
        self.assertEqual(mime.get_payload().strip(), "Test text")
        with self.assertRaises(ValueError):
            self.google.push("mail", "send", ["a@example.invalid", "Hi\r\nBcc: x", "msg"], None)

    def test_sent_and_cached_mail(self):
        sent = dict(MAIL, labelIds=["SENT"])
        page = {"messages": [{"id": "abc"}]}
        self.http.responses = [(200, {}), (200, page), (200, sent),
                               (200, {}), (200, page), (200, {"historyId": "123"})]
        first = self.google.pull("mail")
        self.assertIn("[Sent]", first[0]["title"])
        self.assertEqual(self.google.pull("mail"), first)
        self.assertIn("format=minimal", self.http.calls[-1][1])

    def test_transport(self):
        with patch("provider.AuthorizedSession") as sdk:
            transport = Transport(Mock())
            response = sdk.return_value.request.return_value.__enter__.return_value
            response.status_code, response.headers = 200, {}
            response.iter_content.return_value = [b"{}"]
            info, data = transport.request("https://gmail.googleapis.com/test")
            self.assertEqual((info.status, data), (200, b"{}"))
            self.assertFalse(sdk.return_value.request.call_args.kwargs["allow_redirects"])
            response.status_code = 302
            with self.assertRaises(ValueError):
                transport.request("https://gmail.googleapis.com/test")
            with self.assertRaises(ValueError):
                transport.request("https://example.invalid/")


class RegistrationTest(unittest.TestCase):
    def test_only_the_developers_own_registration_is_used(self):
        with tempfile.TemporaryDirectory() as folder:
            own, packaged = Path(folder) / "own.json", Path(folder) / "packaged.json"
            packaged.write_text(json.dumps({"installed": {"client_id": "release", "client_secret": "release"}}))
            packaged.chmod(0o644)
            # What a release carries is LumenStep's, for Drive and nothing else. It is never borrowed.
            with patch.object(accounts, "CONFIG", own), patch.object(accounts, "PACKAGED", packaged, create=True):
                with self.assertRaisesRegex(SystemExit, "No Google registration"):
                    accounts.client()
                own.write_text(json.dumps({"installed": {"client_id": "mine", "client_secret": "secret"}}))
                own.chmod(0o600)
                self.assertEqual(accounts.client()["client_id"], "mine")
                own.chmod(0o644)
                with self.assertRaisesRegex(SystemExit, "owner-only"):
                    accounts.client()


class ServiceTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.db = accounts.database(self.root / "store")
        self.addCleanup(self.db.close)
        self.api = Mock()
        self.api.pull.return_value = [message(MAIL)]
        self.approve = Mock(return_value=True)
        self.sync = accounts.Sync(self.db, PROFILE, self.root, self.api, self.approve)

    def job(self):
        return self.db.execute("SELECT * FROM outbox").fetchone()

    def test_durable_queue(self):
        accounts.submit(self.db, SCOPES, SEND)
        with self.assertRaises(ValueError):
            accounts.submit(self.db, SCOPES, SEND)
        self.assertFalse(self.api.push.called)
        self.sync.process(self.job())
        self.assertTrue(self.approve.called)
        self.api.push.assert_called_once()
        self.assertIsNone(self.job())
        self.assertEqual(json.loads((self.root / "mail.json").read_text())["rows"], [message(MAIL)])
        self.api.pull.side_effect = TimeoutError
        self.sync.pull("mail")
        self.assertEqual(json.loads((self.root / "mail.json").read_text())["rows"], [message(MAIL)])

    def test_uncertain_writes_never_replayed(self):
        accounts.submit(self.db, SCOPES, SEND)
        self.api.push.side_effect = TimeoutError
        self.sync.process(self.job())
        self.assertEqual(self.job()["state"], "unknown")
        self.db.execute("UPDATE outbox SET state='sending'")
        accounts.Sync(self.db, PROFILE, self.root, self.api)
        self.assertEqual(self.job()["state"], "unknown")
        self.assertEqual(self.api.push.call_count, 1)

    def test_conflict(self):
        http = FakeHTTP()
        http.responses = [(200, {"items": [EVENT]}), (412, {}), (200, {"items": []})]
        self.sync.google = Google(http, PROFILE["email"], ["calendar"])
        self.sync.pull("calendar")
        cmd = dict(service="calendar", id="event1", action="delete", version="missing")
        with self.assertRaises(Conflict):
            accounts.submit(self.db, SCOPES, cmd)
        accounts.submit(self.db, SCOPES, dict(cmd, version=EVENT["etag"]))
        self.sync.process(self.job())
        self.assertEqual(self.job()["state"], "conflict")
        self.assertEqual(json.loads((self.root / "calendar.json").read_text())["rows"], [])

    def test_host_denial(self):
        self.approve.return_value = False
        accounts.submit(self.db, SCOPES, SEND)
        self.sync.process(self.job())
        self.assertFalse(self.api.push.called)
        self.assertIsNone(self.job())
        with self.assertRaises(ValueError):
            accounts.submit(self.db, ["contacts"], SEND)

    def test_socket(self):
        path = str(self.root / "accounts.sock")
        with accounts.Server(path, accounts.Handler) as server:
            server.sync = self.sync
            def serve():
                server.db = accounts.database(self.root / "store")
                server.handle_request()
                server.db.close()
            worker = threading.Thread(target=serve)
            worker.start()
            with socket.socket(socket.AF_UNIX) as conn:
                conn.settimeout(2)
                conn.connect(path)
                conn.sendall(json.dumps(SEND).encode() + b"\n")
                self.assertEqual(conn.recv(32), b"OK\n")
            worker.join()
            self.assertTrue(self.sync.wake.is_set())
            self.assertEqual(self.job()["state"], "pending")

    def test_refresh_from_keyring(self):
        seen = []
        def fake_http(session, req, **kwargs):
            seen.append(req.url)
            result = requests.Response()
            result.status_code = 200
            result.url, result.request = req.url, req
            if req.url == accounts.TOKEN_URI:
                self.assertIn(b"refresh_token=fixture", req.body)
                result._content = b'{"access_token":"temporary","expires_in":3600,"token_type":"Bearer"}'
            else:
                self.assertTrue(req.url.startswith("https://people.googleapis.com/"))
                self.assertEqual(req.headers["Authorization"], "Bearer temporary")
                result._content = b'{}'
            result._content_consumed = True
            return result

        with patch.object(accounts, "client", return_value=dict(client_id="example", client_secret="fake")), \
                patch.object(accounts, "keyring") as vault, patch.object(requests.Session, "send", fake_http):
            item = Mock()
            item.get_secret.return_value = b"fixture"
            vault.return_value.search_items.return_value = [item]
            api = accounts.provider(dict(PROFILE, services=["contacts"]))
            self.assertEqual(api.pull("contacts"), [])
            self.assertEqual(api.pull("contacts"), [])
            self.assertEqual(seen.count(accounts.TOKEN_URI), 1)
            self.assertEqual(seen[0], accounts.TOKEN_URI)

    def test_offline_queue_survives_reopen(self):
        accounts.submit(self.db, SCOPES, SEND)
        offline = accounts.Sync(self.db, PROFILE, self.root, None)
        offline.wake.wait = lambda timeout: offline.stop.set()
        offline.run()
        snapshot = json.loads((self.root / "mail.json").read_text())
        self.assertIn("Offline", snapshot["status"])
        self.assertIn("pending", snapshot["status"])
        with accounts.database(self.root / "store") as db:
            online = accounts.Sync(db, PROFILE, self.root, self.api, self.approve)
            online.wake.wait = lambda timeout: online.stop.set()
            online.run()
        db.close()
        self.approve.assert_called_once()
        self.api.push.assert_called_once()
        self.assertIsNone(self.job())

    def test_keyring(self):
        config = dict(client_id="example", client_secret="fake")
        with patch.object(accounts, "ROOT", self.root), patch.object(accounts, "client", return_value=config), \
                patch.object(accounts, "keyring") as vault, patch.object(accounts, "InstalledAppFlow") as oauth, \
                patch.object(accounts.id_token, "verify_oauth2_token") as verify:
            flow = oauth.from_client_config.return_value
            creds = SimpleNamespace(refresh_token="fixture-refresh", id_token="fake",
                                    granted_scopes=["openid", accounts.EMAIL, SCOPES["mail"]])
            flow.run_local_server.return_value = creds
            verify.return_value = dict(email_verified=True, sub=PROFILE["sub"], email=PROFILE["email"])
            accounts.connect(["mail"], None)
            self.assertTrue(oauth.from_client_config.call_args.kwargs["autogenerate_code_verifier"])
            self.assertNotIn("fixture-refresh", (self.root / "profile.json").read_text())
            self.assertEqual(vault.return_value.create_item.call_args.args[2], b"fixture-refresh")
            with self.assertRaises(SystemExit):
                accounts.connect(["mail"], dict(PROFILE, sub="other"))
            with self.assertRaises(SystemExit):
                accounts.connect(["mail", "contacts"], None)
            vault.return_value.create_item.assert_called_once()


if __name__ == "__main__":
    unittest.main()
