# SPDX-License-Identifier: GPL-2.0-or-later
"""A stale EDS collection can contain an older copy of a single Google card."""
import sqlite3
import tempfile
import unittest
from pathlib import Path
from unittest.mock import Mock, patch

import google_card as gc
from eds import B, AddressBook, Conflict
from library_eds import Book


EMAIL = "studio@example.invalid"
PATH = "/carddav/v1/principals/" + EMAIL + "/lists/default/cafe"
OLD = "2026-10-10T10:05:01.000-04:00"
NEW = "2026-10-10T10:10:01.000-04:00"
BODY = ("BEGIN:VCARD\r\nVERSION:3.0\r\nUID:cafe\r\nFN:Sam River\r\nN:River;Sam;;;\r\n"
        "TITLE:Senior Agent\r\nEMAIL:sam@example.invalid\r\nEMAIL:work@example.invalid\r\nEND:VCARD\r\n")


class CardTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        db = Path(temp.name) / "evolution/addressbook/source/cache.db"
        db.parent.mkdir(parents=True)
        self.db = sqlite3.connect(db)
        self.addCleanup(self.db.close)
        self.db.execute("CREATE TABLE ECacheObjects (ECacheUID, ECacheREV, ECacheState, bdata)")
        self.db.execute("INSERT INTO ECacheObjects VALUES ('local', ?, 0, ?)", (OLD, "https://" + gc.HOST + PATH))
        self.db.commit()
        self.patch(gc.GLib, "get_user_cache_dir", return_value=temp.name)
        self.monitor = self.patch(gc.Gio.NetworkMonitor, "get_default").return_value
        self.monitor.get_network_metered.return_value = False
        self.clock = self.patch(gc.time, "monotonic", return_value=100)
        self.https = self.patch(gc.http.client, "HTTPSConnection")
        self.connection = self.https.return_value
        self.response = self.connection.getresponse.return_value
        self.response.status = 200
        self.response.getheader.return_value = '"' + NEW + '"'
        self.response.read.return_value = BODY.encode()
        self.book = Book("contacts", Mock())
        self.book.source.get_uid.return_value = "source"
        self.book.connection = AddressBook.__new__(AddressBook)
        self.client = self.book.connection.client = Mock()
        self.client.is_readonly.return_value = False
        self.account = Mock()
        self.account.get_account.return_value.props.presentation_identity = EMAIL
        self.account.get_oauth2_based.return_value.call_get_access_token_sync.return_value = ("fixture", 60)
        local = gc.parse("local", PATH, OLD, BODY.replace("Senior Agent", "Agent").replace("EMAIL:work@example.invalid\r\n", ""))
        self.client.get_contact_sync.return_value = (True, local)
        self.client.get_contacts_sync.return_value = (True, [local])

    def patch(self, obj, field, **kw):
        p = patch.object(obj, field, **kw)
        self.addCleanup(p.stop)
        return p.start()

    def check(self):
        self.book.cards.check(self.book, "local", self.account)

    def test_stale_collection_selected_card_and_guarded_save(self):
        query = dict(op="list", offset=0, limit=100, q="senior")
        self.assertEqual(self.book.people(query)["total"], 0)
        old = self.book.get("local")
        self.assertEqual(old["job"], "Agent")
        self.https.assert_not_called()
        self.check()
        self.assertTrue(self.book.changed.is_set())
        self.assertEqual(self.connection.request.call_args.args, ("GET", PATH))
        self.assertEqual(self.connection.request.call_args.kwargs["headers"]["If-None-Match"], '"' + OLD + '"')
        self.book.loaded = 0  # hub.contact_changes
        row, = self.book.people(query)["rows"]
        self.assertEqual(row, self.book.get("local"))
        self.assertEqual(row["id"], "local")
        self.assertEqual(len(row["emails"]), 2)
        self.check()
        self.https.assert_called_once()
        request = dict(op="write", action="edit", id="local", values=["Samuel", "River", row["emails"][0], ""])
        with self.assertRaises(Conflict):
            self.book.request(dict(request, version=old["version"]))
        with self.assertRaises(Conflict):
            self.book.request(dict(op="write", action="delete", id="local", version=row["version"]))
        self.client.remove_contact_sync.assert_not_called()
        self.book.request(dict(request, version=row["version"]))
        card, flags, _ = self.client.modify_contact_sync.call_args.args
        self.assertEqual(flags, B.BookOperationFlags.CONFLICT_FAIL)
        self.assertEqual((card.props.id, gc.revision(card)), ("local", NEW))
        self.assertEqual(card.props.email_2, "work@example.invalid")
        self.assertEqual(self.book.get("local"), row)  # editor modified a copy
        self.assertTrue(self.book.awaiting_sync("local"))
        self.client.get_contact_sync.return_value = (True, gc.parse("local", PATH, "newest",
                                                                  BODY.replace("Senior Agent", "Director")))
        self.assertFalse(self.book.awaiting_sync("local"))
        self.assertEqual(self.book.get("local")["job"], "Director")

    def test_scope_and_offline(self):
        self.account.get_account.return_value.props.presentation_identity = "other@example.invalid"
        self.check()
        self.account.get_account.return_value.props.presentation_identity = EMAIL
        self.monitor.get_network_metered.return_value = True
        self.check()
        self.monitor.get_network_metered.return_value = False
        for url in ("https://other.invalid" + PATH, "http://" + gc.HOST + PATH,
                    "https://" + gc.HOST + PATH + "?other", "https://" + gc.HOST + PATH + "/../other"):
            self.db.execute("UPDATE ECacheObjects SET bdata=?", (url,))
            self.db.commit()
            self.check()
        self.db.execute("UPDATE ECacheObjects SET bdata=?, ECacheState=2", ("https://" + gc.HOST + PATH,))
        self.db.commit()
        self.check()
        self.account.get_oauth2_based.assert_not_called()
        self.https.assert_not_called()

    def test_racing_revision(self):
        latest = gc.parse("local", PATH, "newest", BODY.replace("Senior Agent", "Director"))
        self.client.get_contact_sync.side_effect = [self.client.get_contact_sync.return_value, (True, latest)]
        self.check()
        self.assertFalse(self.book.changed.is_set())
        self.assertFalse(self.book.cards.updates)

    def test_conditional_failure_and_recovery(self):
        self.response.status = 429
        with self.assertRaises(ValueError):
            self.check()
        self.response.status = 304
        self.clock.return_value += 45
        self.check()
        self.https.assert_called_once()
        self.clock.return_value += 20
        self.check()
        self.assertEqual(self.https.call_count, 2)
        self.assertFalse(self.book.changed.is_set())
        self.response.read.assert_not_called()
        self.assertEqual(self.book.get("local")["job"], "Agent")

    def test_malformed_card(self):
        for text in ("", BODY + BODY, BODY.replace("UID:cafe", "UID:other"),
                     BODY.replace("TITLE:", gc.ATTRIBUTE + ":forged\r\nTITLE:")):
            with self.assertRaises(ValueError):
                gc.parse("local", PATH, NEW, text)

if __name__ == "__main__":
    unittest.main()
