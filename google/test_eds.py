# SPDX-License-Identifier: GPL-2.0-or-later
"""Only run against a disposable container's private D-Bus and temporary HOME."""
import os
import tempfile
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path
from types import SimpleNamespace

from eds import AddressBook, Calendar, E, Camel, Mail, Conflict, compose, mail_record


class EvolutionTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        assert os.environ.get("LUMEN_DISPOSABLE_EDS") == "1" and Path.home().is_relative_to("/tmp")
        cls.registry = E.SourceRegistry.new_sync(None)

    def exercise(self, backend, values):
        self.assertEqual(backend.pull(), [])
        backend.push("create", values, None)
        record, = backend.pull()
        self.assertEqual(record["values"][0], values[0])
        backend.push("edit", ["Edited", *values[1:]], record)
        updated, = backend.pull()
        self.assertEqual(updated["values"][0], "Edited")
        with self.assertRaises(Conflict):
            backend.push("delete", [], record)
        backend.push("delete", [], updated)
        self.assertEqual(backend.pull(), [])

    def test_address_book(self):
        self.exercise(AddressBook(self.registry.ref_default_address_book()),
                      ["Ada", "Lee", "test@example.invalid", "+1234"])

    def test_calendar(self):
        now = datetime.now(timezone.utc) + timedelta(days=1)
        cal = Calendar(self.registry.ref_default_calendar())
        for fmt, delta in [("%Y-%m-%d", timedelta(days=1)), ("%Y-%m-%dT%H:%M:%SZ", timedelta(hours=1))]:
            self.exercise(cal, ["Event", now.strftime(fmt), (now + delta).strftime(fmt), "Room"])

    def test_camel(self):
        sender = "test@example.invalid"
        obj = SimpleNamespace(get_mail=lambda: SimpleNamespace(props=SimpleNamespace(email_address=sender)),
            get_oauth2_based=lambda: SimpleNamespace(call_get_access_token_sync=lambda c: ("fixture", 3600)))
        with tempfile.TemporaryDirectory() as path:
            mail = Mail(obj, Path(path))
            for name, svc in [("imap", mail.store), ("smtp", mail.smtp)]:
                sasl = Camel.Sasl.new(name, "XOAUTH2", svc)
                self.assertIn(b"Bearer fixture", bytes(sasl.challenge_sync(None, None)))
            msg = compose(sender, ["recipient@example.invalid", "Hello", "Body"])
            self.assertIn("Body", mail_record(msg, "inbox", "3", 0)["detail"])
            self.assertIsNotNone(msg.get_recipients(Camel.RECIPIENT_TYPE_TO))


if __name__ == "__main__":
    unittest.main()
