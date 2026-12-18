# SPDX-License-Identifier: GPL-2.0-or-later
"""A stale EDS collection can contain an older copy of a single Google card."""
import sqlite3
import tempfile
import unittest
from pathlib import Path
from unittest.mock import Mock, patch

import google_card as gc
import hub
from profiles import Notice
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
        self.book.loaded = 0  # hub.source_changes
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
        self.client.get_contact_sync.return_value = (True, gc.parse("local", PATH, "newest",
                                                                  BODY.replace("Senior Agent", "Director")))
        self.assertEqual(self.book.get("local")["job"], "Director")

    def queue_delete(self):
        self.check()
        self.book.connection.supports_work = True
        root = Path(gc.GLib.get_user_cache_dir())
        self.patch(hub, "ROOT", new=root)
        self.library = hub.Library(root)
        self.patch(self.library, "verify", return_value=self.account)
        self.review = self.patch(hub, "review", return_value=False)
        source = hub.make_source("account", dict(email=EMAIL, attention=False),
                                 "contacts", "source", "Personal", self.book)
        ident = source.info["source"]
        self.library.catalog["contacts"][ident] = source
        self.query = dict(service="contacts", source=ident, op="list", q="senior")
        row, = self.library.request(self.query)["rows"]
        req = dict(service="contacts", source=ident, op="write", action="delete",
                   id="local", version=row["version"])
        with self.assertRaisesRegex(Notice, "cancelled"):
            self.library.request(req)
        self.assertEqual(self.book.deletes.status(), {})
        self.review.return_value = True
        with self.assertRaises(Notice):
            self.library.request(dict(req, version="wrong"))
        with patch.object(gc.CardDeletes, "schedule") as schedule:
            self.library.request(req)
            schedule.assert_called_once()
        self.assertEqual(self.library.request(self.query)["total"], 0)
        with self.assertRaises(Notice):
            self.book.get("local")
        self.client.remove_contact_sync.assert_not_called()
        self.connection.request.reset_mock()
        return self.book.deletes

    def test_offline_restart_and_receipt(self):
        queue = self.queue_delete()
        self.client.is_online.return_value = False
        queue.dispatch_all()
        self.connection.request.assert_not_called()
        self.book.deletes = None
        self.book.loaded = 0
        self.assertEqual(self.library.request(dict(self.query, refresh=True))["rows"], [])
        self.assertIsNot(self.book.deletes, queue)
        self.client.is_online.return_value = True
        self.connection.getresponse.side_effect = [Mock(status=304), Mock(status=204)]
        # Drive the real foreground sync path with a deterministic worker.
        with patch.object(gc.threading.Thread, "start", lambda thread: thread.run()):
            self.library.request(dict(self.query, op="sync"))
        self.assertEqual(self.connection.request.call_args.args, ("DELETE", PATH))
        self.assertEqual(self.connection.request.call_args.kwargs["headers"]["If-Match"], '"' + NEW + '"')
        self.assertEqual(self.book.deletes.status(), {})
        self.book.deletes.dispatch_all()
        self.assertEqual(self.connection.request.call_count, 2)
        self.assertEqual(self.library.request(dict(self.query, refresh=True))["bookTotal"], 0)
        replacement = gc.parse("local", PATH, "another", BODY)
        self.client.get_contacts_sync.return_value = (True, [replacement])
        self.book.loaded = 0
        self.assertEqual(self.library.request(dict(self.query, refresh=True))["bookTotal"], 1)

    def test_claim_survives_crash(self):
        queue = self.queue_delete()
        self.assertTrue(queue.transition("local", NEW, "queued", "attempted"))
        self.book.deletes = gc.CardDeletes(self.book, queue.source, queue.database, queue.verify)
        self.book.deletes.dispatch_all()
        self.connection.request.assert_not_called()
        self.assertIn("unconfirmed", self.book.deletes.status()["deleteStatus"])

    def test_remote_already_gone(self):
        queue = self.queue_delete()
        self.response.status = 404
        queue.dispatch_all()
        self.assertEqual(queue.status(), {})
        self.assertEqual(self.connection.request.call_args.args, ("GET", PATH))
        with self.assertRaises(Notice):
            self.book.get("local")

    def test_offline_before_claim(self):
        queue = self.queue_delete()
        self.response.status = 304
        self.connection.connect.side_effect = OSError()
        queue.dispatch_all()
        self.assertIn("pending", queue.status()["deleteStatus"])
        self.assertEqual(self.connection.request.call_args.args, ("GET", PATH))

    def test_later_change_restores_card(self):
        queue = self.queue_delete()
        self.response.getheader.return_value = '"newest"'
        self.response.read.return_value = BODY.replace("Senior Agent", "Director").encode()
        queue.dispatch_all()
        self.assertTrue(queue.status()["deleteError"])
        self.assertEqual(self.book.get("local")["job"], "Director")
        self.assertEqual(self.connection.request.call_args.args, ("GET", PATH))

    def test_wrong_account_never_dispatches(self):
        queue = self.queue_delete()
        self.account.get_account.return_value.props.presentation_identity = "other@example.invalid"
        queue.dispatch_all()
        self.assertTrue(queue.status()["deleteError"])
        self.connection.request.assert_not_called()

    def test_ambiguous_delete_never_replayed(self):
        queue = self.queue_delete()
        self.connection.getresponse.side_effect = [Mock(status=304), TimeoutError()]
        queue.dispatch_all()
        queue.dispatch_all()
        self.assertIn("unconfirmed", queue.status()["deleteStatus"])
        self.assertEqual(self.connection.request.call_count, 2)
        self.assertEqual(self.book.get("local")["job"], "Senior Agent")

    def test_racing_server_write(self):
        queue = self.queue_delete()
        self.connection.getresponse.side_effect = [Mock(status=304), Mock(status=412)]
        queue.dispatch_all()
        queue.dispatch_all()
        self.assertIn("changed", queue.status()["deleteStatus"])
        self.assertEqual(self.connection.request.call_count, 2)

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

    def test_remove_middle_and_edit_last_address(self):
        body = BODY.replace("END:VCARD", "EMAIL:third@example.invalid\r\nEMAIL:fourth@example.invalid\r\nEND:VCARD")
        self.response.read.return_value = body.encode()
        self.check()
        row = self.book.get("local")
        self.book.request(dict(op="write", action="edit", id="local", version=row["version"],
                               values=row["values"], extraEmails=["", row["emails"][2], "last@example.invalid"]))
        card, flags, _ = self.client.modify_contact_sync.call_args.args
        self.assertEqual([card.props.email_1, card.props.email_2, card.props.email_3, card.props.email_4],
                         [row["emails"][0], row["emails"][2], "last@example.invalid", None])
        self.assertEqual(gc.revision(card), NEW)

    def test_malformed_card(self):
        for text in ("", BODY + BODY, BODY.replace("UID:cafe", "UID:other"),
                     BODY.replace("TITLE:", gc.ATTRIBUTE + ":forged\r\nTITLE:")):
            with self.assertRaises(ValueError):
                gc.parse("local", PATH, NEW, text)

if __name__ == "__main__":
    unittest.main()
