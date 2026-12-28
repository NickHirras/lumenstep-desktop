# SPDX-License-Identifier: GPL-2.0-or-later
"""Offline library invariants. All stores, credentials and transports are synthetic."""
import contextlib
import io
import json
import os
import socket
import subprocess
import sys
import tempfile
import threading
import unittest
from pathlib import Path
from unittest.mock import Mock, patch

import drive_mount
import hub
import profiles
from library_eds import Book
from profiles import Notice


class LibraryTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        for module in (profiles, hub, drive_mount):
            patcher = patch.object(module, "ROOT", self.root)
            patcher.start()
            self.addCleanup(patcher.stop)
        drive_mount.log.last = None
        self.library = hub.Library(self.root)
        self.backend = Mock()
        self.item = dict(email="one@example.invalid", attention=False, enabled=["mail"])
        self.source = hub.make_source("a", self.item, "mail", "inbox", "Inbox", self.backend)
        self.ident = self.source.info["source"]
        self.library.catalog["mail"][self.ident] = self.source
        self.accounts = patch.object(hub, "accounts", return_value={"a": (self.item, None)})
        self.accounts.start()
        self.addCleanup(self.accounts.stop)

    def command(self, op, **kw):
        return self.library.request(dict(service="mail", source=self.ident, op=op, **kw))

    def test_cache_is_scoped_and_access_revocable(self):
        self.backend.request.return_value = dict(rows=[dict(id="one")])
        self.assertTrue(self.command("list", limit=100000)["rows"])
        self.assertEqual(self.backend.request.call_args.args[1]["limit"], 200)
        self.command("list", limit=200)
        self.backend.request.assert_called_once()
        self.item["enabled"] = []
        with self.assertRaises(Notice):
            self.command("list", limit=200)
        other = hub.make_source("b", self.item, "mail", "inbox", "Inbox", self.backend)
        self.assertNotEqual(self.ident, other.info["source"])

    @patch.object(hub.E.SourceRegistry, "new_sync")
    @patch.object(hub, "sources")
    def test_card_check_needs_matching_enabled_google_source(self, sources, registry):
        account = Mock()
        hub.accounts.return_value = {"a": (self.item, account)}
        src = hub.make_source("a", self.item, "contacts", "book", "Personal", self.backend)
        self.library.catalog["contacts"][src.info["source"]] = src
        req = dict(service="contacts", source=src.info["source"], op="checkCard", id="card")
        with self.assertRaises(Notice):
            self.library.request(req)
        self.item.update(enabled=["contacts"], provider="WebDAV")
        sources.return_value = [Mock()]
        with self.assertRaises(Notice):
            self.library.request(req)
        sources.return_value[0].get_uid.return_value = "book"
        self.library.request(req)
        self.backend.cards.check.assert_not_called()
        self.item["provider"] = "Google"
        self.library.request(req)
        self.backend.cards.check.assert_called_once_with(self.backend, "card", account)
        self.backend.sync_source.assert_not_called()

    def test_contact_sync_on_demand_with_cooldown(self):
        book = Book("contacts", None)
        book.connection = Mock()
        client = book.connection.client
        src = hub.make_source("a", self.item, "contacts", "book", "Personal", book)
        self.library.catalog["contacts"][src.info["source"]] = src
        req = dict(service="contacts", source=src.info["source"], op="sync")
        # Access is checked even when another request already scheduled a sync.
        with self.assertRaises(Notice):
            self.library.request(req)
        client.refresh_sync.assert_not_called()
        with patch.object(self.library, "verify"), patch("library_eds.time.monotonic", return_value=10) as clock:
            self.library.request(req)
            self.library.request(req)
            client.refresh_sync.assert_called_once_with(None)
            clock.return_value = 90
            client.refresh_sync.return_value = False
            with self.assertRaises(Notice):
                self.library.request(req)
            clock.return_value = 180
            self.library.request(req)
            self.assertEqual(client.refresh_sync.call_count, 2)
            clock.return_value = 250
            client.refresh_sync.return_value = True
            self.library.request(req)
            self.assertEqual(client.refresh_sync.call_count, 3)
            clock.return_value = 330
            client.check_refresh_supported.return_value = False
            self.library.request(req)
            self.assertEqual(client.refresh_sync.call_count, 3)

    def test_calendar_sync_and_revision(self):
        book = Book("calendar", None)
        book.connection = Mock()
        book.connection.client.is_readonly.return_value = False
        src = hub.make_source("a", self.item, "calendar", "schedule", "Personal", book)
        self.library.catalog["calendar"][src.info["source"]] = src
        req = dict(service="calendar", source=src.info["source"])
        book.request = Mock(side_effect=[dict(rows=[dict(title="First")]), dict(rows=[dict(title="Renamed")])])
        with patch.object(self.library, "verify"):
            self.assertEqual(self.library.request(dict(req, op="list"))["rows"][0]["title"], "First")
            for _ in range(2):
                self.library.request(dict(req, op="sync"))
            book.connection.client.refresh_sync.assert_called_once_with(None)
            book.changed.set()
            self.library.source_changes("calendar")
            self.assertTrue((self.root / "library.calendar.changed").is_file())
            self.assertFalse((self.root / "library.contacts.changed").exists())
            self.assertEqual(self.library.request(dict(req, op="list"))["rows"][0]["title"], "Renamed")

    def test_contact_change_expires_only_that_book(self):
        # Warm the list and selected detail and retain an unrelated Mail page.
        self.backend.request.return_value = dict(rows=[dict(id="mail")])
        self.command("list")
        book = Book("contacts", None)
        book.connection = Mock(supports_work=True)
        book.connection.client.is_readonly.return_value = False
        book.request = Mock(side_effect=[dict(rows=[]), dict(row=dict(id="1", job="Junior")),
                                         dict(rows=[dict(id="1")]), dict(row=dict(id="1", job="Senior"))])
        src = hub.make_source("a", self.item, "contacts", "book", "Personal", book)
        self.library.catalog["contacts"][src.info["source"]] = src
        def read(op, **kw):
            return self.library.request(dict(service="contacts", source=src.info["source"], op=op, **kw))
        with patch.object(self.library, "verify"):
            self.assertFalse(read("list", q="Senior")["rows"])
            self.assertEqual(read("get", id="1")["row"]["job"], "Junior")
            book.loaded = 12
            book.changed.set()
            self.library.source_changes("contacts")
            self.assertEqual(book.loaded, 0)
            self.assertTrue((self.root / "library.contacts.changed").exists())
            self.assertFalse((self.root / "library.changed").exists())
            self.assertTrue(read("list", q="Senior")["rows"])
            self.assertEqual(read("get", id="1")["row"]["job"], "Senior")
            book.connection.client.refresh_sync.assert_not_called()
            self.command("list")
            self.backend.request.assert_called_once()

    def test_authenticated_inbox_through_library(self):
        from test_mailbox_service import ImapServer, Folder, Msg, ME, TOKEN, build, ms
        message = build("Studio notes", body="Bring prints.", html="<strong>Bring prints.</strong>")
        server = ImapServer({"INBOX": Folder(9, [Msg(8, message)])})
        self.addCleanup(server.stop)
        config = dict(email=ME, username=ME, protocol="imap", host="127.0.0.1", port=server.port,
                      smtp_host="127.0.0.1", smtp_port=1, security="none", smtp_security="none",
                      oauth=lambda: TOKEN, timeout=5)
        self.source.uid = "INBOX"
        self.source.backend = ms.Mailbox(config, self.root / "inbox")
        self.addCleanup(self.source.backend.close)
        row, = self.command("list")["rows"]
        self.assertEqual(row["source"], self.ident)
        self.assertEqual(row["title"], "Studio notes")
        opened = self.command("get", id=row["id"])["row"]
        self.assertIn("Bring prints.", opened["detail"])
        self.assertTrue(opened["hasHTML"])
        self.assertNotIn("markup", opened)
        rich = self.command("get", id=row["id"], format="html")["row"]
        self.assertEqual(rich["markup"].strip(), "<strong>Bring prints.</strong>")
        self.assertEqual(rich["inlineImages"], {})
        self.assertEqual(self.command("get", id=row["id"])["row"], opened)
        self.assertEqual(server.stores, 0)
        with patch.object(hub, "review", return_value=True):
            reply = self.command("write", action="star", id=row["id"], version=opened["version"])
        self.assertNotIn("error", reply)
        self.assertTrue(self.command("list")["rows"][0]["star"])
        self.assertEqual(server.stores, 1)

    def test_manual_refresh_bypasses_cache(self):
        self.backend.request.side_effect = [{"rows": [{"id": "a"}]}, {"rows": [{"id": "b"}]}]
        self.assertEqual(self.command("list")["rows"][0]["id"], "a")
        self.assertEqual(self.command("list", refresh=True)["rows"][0]["id"], "b")
        self.assertEqual(self.command("list")["rows"][0]["id"], "b")
        self.assertEqual(self.backend.request.call_count, 2)

    @patch.object(hub, "review", return_value=True)
    def test_uncertain_delivery_not_replayed(self, review):
        self.backend.request.side_effect = TimeoutError()
        for attempt in range(2):
            with self.assertRaises(Notice):
                self.command("write", action="send", attempt=attempt, values=["to@example.invalid", "Hi", "Body"])
        self.backend.request.assert_called_once()

    @patch.object(hub, "review", return_value=False)
    def test_cancelled_write(self, review):
        with self.assertRaises(Notice):
            self.command("write", action="read", id="1", version="2")
        self.backend.request.assert_not_called()

    @patch.object(hub, "review", return_value=True)
    def test_confirmed_failure_is_retryable(self, review):
        self.backend.request.side_effect = [{"error": "Nothing was sent."}, {"status": "Sent"}]
        req = dict(action="send", values=["to@example.invalid", "Hi", "Body"])
        self.assertIn("error", self.command("write", **req))
        self.assertEqual(self.command("write", **req), {"status": "Sent"})

    def test_a_message_that_never_left_says_nothing_was_sent(self):
        send = dict(op="write", action="send", composerSend=True, values=["to@example.invalid", "Hi", "Body"])
        with patch.object(hub, "MAIL_EXECUTABLE", sys.executable):
            def refused(reply):
                self.assertTrue(reply["error"].endswith("Nothing was sent."), reply)
                self.assertNotIn("uncertain", reply)
            # The service started again and has not listed its sources yet.
            self.library.catalog["mail"] = {}
            refused(self.socket_request(**send))
            self.library.catalog["mail"][self.ident] = self.source
            self.item["enabled"] = []
            refused(self.socket_request(**send))
            self.item["enabled"] = ["mail"]
            # The accounts service did not answer.
            with patch.object(hub, "accounts", side_effect=RuntimeError("private detail")), \
                    contextlib.redirect_stderr(io.StringIO()) as log:
                reply = self.socket_request(**send)
                refused(reply)
                self.assertNotIn("private", reply["error"] + log.getvalue())
            self.backend.request.assert_not_called()
            self.backend.request.return_value = {"error": "That mail folder no longer exists."}
            refused(self.socket_request(**send))
            # Mail keeps the message and sends it when the server answers.
            self.backend.request.return_value = {"error": "Could not connect. Nothing was sent.", "offline": True}
            for _ in range(2):
                reply = self.socket_request(**send)
                refused(reply)
                self.assertTrue(reply["offline"])
            # Only a message that may have left stays unknown, and stays unsent.
            self.backend.request.side_effect = TimeoutError()
            with contextlib.redirect_stderr(io.StringIO()):
                self.assertTrue(self.socket_request(**send)["uncertain"])
            self.assertTrue(self.socket_request(**send)["uncertain"])
            self.assertEqual(self.backend.request.call_count, 4)

    @patch.object(hub, "review", return_value=True)
    def test_a_sent_message_stays_sent_when_the_cache_cannot_be_written(self, review):
        self.backend.request.return_value = {"status": "Message sent to to@example.invalid"}
        def query(req):
            with contextlib.closing(hub.sqlite3.connect(self.root / "a" / "library.sqlite")) as db, db:
                db.execute("DROP TABLE pages")
            return self.backend.request(req)
        with patch.object(hub.Source, "query", side_effect=query), contextlib.redirect_stderr(io.StringIO()):
            reply = self.command("write", action="send", values=["to@example.invalid", "Hi", "Body"])
        self.assertIn("Message sent", reply["status"])

    @patch.object(hub, "review", return_value=True)
    def test_an_unconfirmed_star_can_be_tried_again(self, review):
        flag = dict(action="star", id="1", version="2")
        self.backend.request.side_effect = [{"error": "Dropped", "uncertain": True}, {"status": "Starred"}]
        self.assertTrue(self.command("write", **flag)["uncertain"])
        self.assertEqual(self.command("write", **flag), {"status": "Starred"})

    def test_stored_pages_are_bounded_by_size(self):
        self.backend.request.side_effect = lambda folder, req: dict(rows=[dict(title="x" * 1000)], page=req["offset"])
        with patch.object(hub, "CACHE_BYTES", 5000):
            for offset in range(12):
                self.command("list", offset=offset)
        with self.library.database("a") as db:
            sizes = [len(reply) for reply, in db.execute("SELECT reply FROM pages ORDER BY stamp")]
        self.assertTrue(1 < len(sizes) < 12)
        self.assertLessEqual(sum(sizes), 5000)
        calls = self.backend.request.call_count
        self.command("list", offset=11)
        self.assertEqual(self.backend.request.call_count, calls)

    @patch.object(hub, "mail_client")
    def test_folder_timeout_does_not_block_another_account(self, client):
        gate = threading.Event()
        other = threading.Event()
        self.addCleanup(gate.set)
        a, b = Mock(), Mock()
        def folders():
            other.set()
            return []
        a.folders.side_effect = lambda: gate.wait(3) and []
        b.folders.side_effect = folders
        client.side_effect = [a, b]
        with patch.object(hub, "accounts", return_value={
                "one": (self.item, None), "two": (dict(self.item, email="two@example.invalid"), None)}):
            sources = self.library.list_sources("mail")["sources"]
        self.assertTrue(other.wait(1))
        self.assertEqual([s["account"] for s in sources], ["one@example.invalid", "two@example.invalid"])
        gate.set()

    @patch.object(drive_mount, "keyring")
    @patch.object(drive_mount.subprocess, "Popen")
    def test_two_drive_mounts(self, launch, keyring):
        with patch.dict(os.environ, XDG_RUNTIME_DIR=str(self.root)):
            mounts = drive_mount.Mounts(self.root / "login")
        mounts.manifest.parent.mkdir()
        secrets = {"a": Mock(), "b": Mock()}
        for key, item in secrets.items():
            item.get_secret.return_value = ("config " + key).encode()
        keyring.return_value.search_items.side_effect = lambda a: [secrets[a["account"]]]
        launch.side_effect = lambda *a, **kw: Mock(poll=lambda: None)
        with patch.object(Path, "is_mount", return_value=True):
            mounts.update(dict(a="alex@work.example", b="alex@home.example"))
        self.assertEqual(len(json.loads(mounts.manifest.read_bytes())), 2)
        self.assertEqual(len(launch.call_args_list), 2)
        self.assertNotEqual(mounts.active["a"][1], mounts.active["b"][1])
        for key, (_, path, config, _) in mounts.active.items():
            self.assertFalse(path.is_relative_to(mounts.manifest.parent))
            self.assertEqual(config.read_text(), "config " + key)
            self.assertEqual(config.stat().st_mode & 0o777, 0o600)
        a, b = mounts.active["a"], mounts.active["b"]
        with patch.object(drive_mount, "mount_points", return_value={str(a[1]), str(b[1])}):
            mounts.update(dict(b="alex@home.example"))
        a[0].terminate.assert_called_once()
        b[0].terminate.assert_not_called()
        self.assertFalse(a[2].exists())
        mounts.update({})
        self.assertFalse(b[2].exists())

    @patch.object(drive_mount, "keyring")
    @patch.object(drive_mount.subprocess, "Popen")
    def test_drives_are_asked_to_end_before_any_is_waited_for(self, launch, keyring):
        with patch.dict(os.environ, XDG_RUNTIME_DIR=str(self.root)):
            mounts = drive_mount.Mounts(self.root / "login")
        mounts.manifest.parent.mkdir()
        keyring.return_value.search_items.return_value = [Mock(get_secret=lambda: b"config")]
        steps, limits = [], []

        def rclone(*_, **__):
            process = Mock(poll=lambda: None)
            process.terminate.side_effect = lambda: steps.append("asked")

            def wait(timeout):
                steps.append("waited")
                limits.append(timeout)
                if len(limits) <= 3:
                    raise subprocess.TimeoutExpired("rclone", timeout)
            process.wait.side_effect = wait
            process.kill.side_effect = lambda: steps.append("stopped")
            return process
        launch.side_effect = rclone
        mounts.update(dict(a="a@example.invalid", b="b@example.invalid", c="c@example.invalid"))
        # Ended by the kernel, too, should this process go without a word.
        self.assertEqual(launch.call_args.args[0][:5], ["/usr/bin/setpriv", "--pdeathsig", "TERM", "--", "/usr/bin/rclone"])
        with patch.object(drive_mount.time, "monotonic", side_effect=[0, 0, 9, 11, 11]):
            mounts.close(list(mounts.active))
        self.assertEqual(steps[:9], ["asked"] * 3 + ["waited", "stopped"] * 3)
        self.assertEqual(limits[:3], [10, 1, 0])
        self.assertEqual(mounts.active, {})
        mounts.finish()
        self.assertFalse(mounts.root.exists())

    def test_only_what_an_ended_login_left_is_cleared(self):
        for name in ("lumen-drive-lumenstep.ended", "lumen-drive-lumenstep.open", "lumen-drive-other"):
            (self.root / name / "key/files").mkdir(parents=True)
            (self.root / name / "key/rclone.conf").write_text("made up")
        kept = self.root / "lumen-drive-lumenstep.ended2/key/files/A file.txt"
        kept.parent.mkdir(parents=True)
        kept.write_text("never removed")
        (self.root / "lumenstep.open").mkdir()
        with patch.dict(os.environ, XDG_RUNTIME_DIR=str(self.root)):
            mounts = drive_mount.Mounts(self.root / "lumenstep.login")
        with contextlib.redirect_stderr(io.StringIO()):
            mounts.sweep()
        self.assertFalse((self.root / "lumen-drive-lumenstep.ended").exists())
        self.assertTrue((self.root / "lumen-drive-lumenstep.open/key/rclone.conf").exists())
        self.assertTrue((self.root / "lumen-drive-other/key/rclone.conf").exists())
        self.assertTrue(mounts.root.exists() and kept.exists())
        self.assertFalse((self.root / "lumen-drive-lumenstep.ended2/key/rclone.conf").exists())

    @patch.object(hub.subprocess, "run")
    def test_explicit_review(self, run):
        request = dict(action="send", values=["to@example.invalid", "Notes", "Private message"])
        run.return_value.stdout = b""
        self.assertFalse(hub.review(self.source, request))
        run.return_value.stdout = b"approved\n"
        self.assertTrue(hub.review(self.source, request))
        self.assertNotIn("Private message", str(run.call_args.args))
        self.assertIn(b"Private message", run.call_args.kwargs["input"])
        hub.review(self.source, dict(request, cc="cy@example.invalid", bcc="hidden@example.invalid"))
        shown = json.loads(run.call_args.kwargs["input"])["detail"]
        self.assertIn("Cc    cy@example.invalid\nBcc    hidden@example.invalid\nSubject", shown)
        self.backend.request.return_value = dict(row=dict(version="new"))
        with self.assertRaises(Notice):
            hub.review(self.source, dict(action="read", id="1", version="old"))
        self.assertEqual(run.call_count, 3)

    def test_deep_search(self):
        book = Book("contacts", None)
        import time
        book.loaded = time.monotonic()
        book.people_index = [({"title": str(i)}, "contact " + str(i)) for i in range(10000)]
        result = book.request(dict(op="list", offset=9900, limit=100))
        self.assertFalse(result["more"])
        self.assertEqual(result["rows"][-1]["title"], "9999")
        self.assertEqual(book.request(dict(op="list", offset=0, limit=25, q="9999"))["total"], 1)

    def socket_request(self, **fields):
        path = str(self.root / "test.sock")
        Path(path).unlink(missing_ok=True)
        with hub.Server(path, hub.Handler) as server:
            server.library = self.library
            worker = threading.Thread(target=server.handle_request)
            worker.start()
            with socket.socket(socket.AF_UNIX) as connection:
                connection.settimeout(5)
                connection.connect(path)
                request = dict(service="mail", source=self.ident)
                request.update(fields)
                connection.sendall(json.dumps(request).encode() + b"\n")
                with connection.makefile() as stream:
                    reply = json.loads(stream.readline())
            worker.join(5)
        return reply

    def test_replaced_mail_identity_stops_pending_delivery(self):
        original = self.item["email"]
        self.item["email"] = "replacement@example.invalid"
        with patch.object(hub, "MAIL_EXECUTABLE", sys.executable):
            for request in [dict(op="smtpReady"), dict(op="write", action="send", composerSend=True,
                                                       values=["to@example.invalid", "Hi", "Body"])]:
                self.assertIn("original mail account", self.socket_request(**request, account=original)["error"])
        self.backend.request.assert_not_called()

    def test_attachment_scope_and_probe(self):
        send = dict(op="write", action="send", values=["to@example.invalid", "Hi", "Body"],
                    composerSend=True, files=[{"name":"file", "data":"YQ=="}])
        self.assertIn("Review attachments", self.socket_request(**send)["error"])
        self.assertIn("unavailable", self.socket_request(op="smtpReady", account=self.item["email"])["error"])
        with patch.object(hub, "MAIL_EXECUTABLE", sys.executable):
            self.assertIn("Nothing was sent", self.socket_request(**send, account="changed")["error"])
            self.backend.request.assert_not_called()
            self.backend.request.return_value = {"ready":True}
            self.assertTrue(self.socket_request(op="smtpReady", account=self.item["email"])["ready"])
            self.backend.request.return_value = {"error":"Unknown", "uncertain":True}
            send["files"][0]["data"] *= 40000
            self.assertTrue(self.socket_request(**send)["uncertain"])
            self.assertIn("unconfirmed", self.socket_request(**send)["error"])
            send["files"][0]["data"] = "Yg=="
            self.assertTrue(self.socket_request(**send)["uncertain"])

    def test_socket_framing(self):
        self.backend.request.return_value = {"rows": [dict(title="x"*131072)]}
        reply = self.socket_request(op="list")
        self.assertEqual(len(reply["rows"][0]["title"]), 131072)

    @patch.object(hub, "review", return_value=False)
    def test_only_explicit_composer_send_skips_review(self, review):
        send = dict(op="write", action="send", values=["to@example.invalid", "Hi", "Body"])
        # A socket client cannot opt itself into direct sending.
        self.assertIn("cancelled", self.socket_request(**send, composerSend=True)["error"])
        with patch.object(hub, "MAIL_EXECUTABLE", sys.executable):
            self.assertIn("cancelled", self.socket_request(**send)["error"])
            flag = self.socket_request(op="write", action="star", composerSend=True)
            self.assertIn("cancelled", flag["error"])
            self.backend.request.assert_not_called()
            self.backend.request.return_value = {"status": "Sent"}
            self.assertEqual(self.socket_request(**send, composerSend=True), {"status": "Sent"})
            self.source.info["readonly"] = True
            self.assertIn("read-only", self.socket_request(**send, composerSend=True)["error"])
            self.item["enabled"] = []
            self.assertIn("disconnected", self.socket_request(**send, composerSend=True)["error"])
        self.backend.request.assert_called_once()
        self.assertEqual(review.call_count, 3)

    @patch.object(hub.Library, "verify")
    @patch.object(hub, "review", return_value=False)
    def test_only_installed_contact_editor_can_commit_directly(self, review, verify):
        book = hub.make_source("a", self.item, "contacts", "book", "Personal", self.backend)
        self.library.catalog["contacts"][book.info["source"]] = book
        self.backend.request.return_value = {"status": "Saved"}
        req = dict(service="contacts", source=book.info["source"], op="write", action="create",
                   values=["Maya", "Reed", "", "", "Studio", "Designer"])
        self.assertIn("cancelled", self.socket_request(**req, contactSave=True)["error"])
        with patch.object(hub, "CONTACTS_EXECUTABLE", sys.executable):
            self.assertIn("cancelled", self.socket_request(**req)["error"])
            self.assertEqual(self.socket_request(**req, contactSave=True)["status"], "Saved")
            req.update(id="1", version="revision", action="edit", contactSave=True)
            self.assertEqual(self.socket_request(**req)["status"], "Saved")
            req.update(action="delete")
            del req["values"]
            self.assertIn("cancelled", self.socket_request(**req)["error"])
        self.assertEqual(review.call_count, 3)
        self.assertEqual(self.backend.request.call_count, 2)
        self.assertEqual(verify.call_count, 7)

    @patch.object(hub.Library, "verify")
    @patch.object(hub, "review", return_value=False)
    def test_only_installed_calendar_editor_can_commit_directly(self, review, verify):
        book = hub.make_source("a", self.item, "calendar", "schedule", "Personal", self.backend)
        self.library.catalog["calendar"][book.info["source"]] = book
        self.backend.request.return_value = {"status": "Saved"}
        req = dict(service="calendar", source=book.info["source"], op="write", action="create",
                   values=["Design", "2026-12-10", "2026-12-11", "Studio"])
        self.assertIn("cancelled", self.socket_request(**req, calendarSave=True)["error"])
        with patch.object(hub, "CALENDAR_EXECUTABLE", sys.executable):
            self.assertIn("cancelled", self.socket_request(**req)["error"])
            self.assertEqual(self.socket_request(**req, calendarSave=True)["status"], "Saved")
            req.update(id="1", version="revision", action="edit", calendarSave=True)
            self.assertEqual(self.socket_request(**req)["status"], "Saved")
            req.update(action="delete")
            del req["values"]
            self.assertIn("cancelled", self.socket_request(**req)["error"])
        self.assertEqual(review.call_count, 3)
        self.assertEqual(self.backend.request.call_count, 2)
        self.assertEqual(verify.call_count, 7)

    @patch.object(hub, "MAIL_EXECUTABLE", sys.executable)
    @patch.object(hub, "review", return_value=False)
    def test_composer_send_uncertain_delivery(self, review):
        send = dict(op="write", action="send", composerSend=True,
                    values=["to@example.invalid", "Hi", "Body"])
        self.backend.request.return_value = {"error": "Check Sent", "uncertain": True}
        self.assertTrue(self.socket_request(**send)["uncertain"])
        self.assertIn("unconfirmed", self.socket_request(**send)["error"])
        review.assert_not_called()
        self.backend.request.assert_called_once()

    @patch.object(profiles, "accounts", return_value={})
    @patch.object(profiles, "keyring")
    @patch("mailbox_service.Mailbox")
    def test_no_password_in_preferences(self, mailbox, keyring, accounts):
        request = dict(op="add", host="in.example.invalid", port=993, username="me",
                       protocol="imap", email="me@example.invalid", password="private-only",
                       smtp_host="out.example.invalid", smtp_port=465)
        with patch.dict(os.environ, LUMEN_RUN=str(self.root)):
            profiles.control(request)
        self.assertNotIn("private-only", (self.root / "accounts.json").read_text())
        keyring.return_value.create_item.assert_called_once()
        with self.assertRaises(Notice):
            profiles.control(dict(request, host="https://wrong/"))

    @patch.object(drive_mount, "keyring")
    def test_off_and_disconnect_forget_a_token_whether_or_not_the_drive_was_on_record(self, ring):
        def account():
            return dict(a=(dict(id="a", email="alex@work.example", provider="Google", attention=False,
                                available=["mail", "files"]), Mock()))
        def accounts(config):
            found = account()
            found["a"][0]["enabled"] = ["mail"] + ["files"] * ("a" in config.get("drives", {}))
            return found
        left = Mock()
        ring.return_value.search_items.return_value = [left]
        off, config = dict(op="toggle", id="a", service="files", enabled=False), self.root / "accounts.json"
        with patch.dict(os.environ, LUMEN_RUN=str(self.root)), patch.object(profiles, "accounts", accounts), \
                contextlib.redirect_stderr(io.StringIO()) as said:
            # A sign-in that was cut off after its last step left a token and no record of the Drive.
            for request in (off, dict(op="remove", id="a")):
                left.reset_mock()
                profiles.control(request)
                ring.return_value.search_items.assert_called_with(drive_mount.attributes("a"))
                left.delete.assert_called_once_with()
            # Saved passwords that cannot be asked do not keep such an account from being turned off or
            # disconnected: nothing is known to be there.
            ring.return_value.search_items.side_effect = RuntimeError("locked")
            for request in (off, dict(op="remove", id="a")):
                self.assertIn("accounts", profiles.control(request))
            self.assertIn("Online Accounts drive could not look for a token", said.getvalue())
            # A Drive that is on has one, and stays on until it could be forgotten.
            config.write_text(json.dumps(dict(json.loads(config.read_text()), disabled={}, drives=dict(a="alex@work.example"))))
            for request in (off, dict(op="remove", id="a")):
                with self.assertRaises(RuntimeError):
                    profiles.control(request)
                self.assertIn("a", json.loads(config.read_text())["drives"])
            ring.return_value.search_items.side_effect = None
            profiles.control(off)
            self.assertEqual(json.loads(config.read_text())["drives"], {})

    def test_drive_speaks_for_itself_and_the_account_keeps_its_own_line(self):
        def listed():
            found = dict(a=(dict(id="a", email="alex@work.example", provider="Google", attention=False,
                                 enabled=["mail", "files"], available=["mail", "files"], status="Connected"), None),
                         b=(dict(id="b", email="sam@work.example", provider="Google", attention=False,
                                 enabled=["mail"], available=["mail", "files"], status="Connected"), None),
                         c=(dict(id="c", email="kim@work.example", provider="Google", attention=True,
                                 enabled=["mail", "files"], available=["mail", "files"], status="Sign in again"), None))
            with patch.object(profiles, "accounts", return_value=found), patch.dict(os.environ, LUMEN_RUN=str(self.root)):
                return {item["id"]: item for item in profiles.control(dict(op="list"))["accounts"]}
        rows = listed()
        self.assertEqual(rows["a"]["drive"], dict(status="Getting Drive ready…", attention=False))
        # Drive is off, or the account itself has to sign in again: Drive has nothing of its own to say.
        self.assertNotIn("drive", rows["b"])
        self.assertNotIn("drive", rows["c"])
        (self.root / "drive-mounts.json").write_text(json.dumps(
            {"Google Drive · alex@work.example": dict(path="/run/drive", status=drive_mount.READY)}))
        self.assertEqual(listed()["a"]["drive"], dict(status=drive_mount.READY, attention=False))
        (self.root / "drive-errors.json").write_text(json.dumps(dict(a=drive_mount.STOPPED)))
        row = listed()["a"]
        self.assertEqual(row["drive"], dict(status=drive_mount.STOPPED, attention=True))
        # A Drive that stopped is not an account that needs attention: mail, calendar and contacts still work.
        self.assertEqual((row["status"], row["attention"]), ("Connected", False))

    @patch.object(profiles, "Goa")
    def test_drive_is_offered_with_a_registration_or_when_it_is_already_on(self, goa):
        def account(kind, ident):
            props = Mock(provider_type=kind, id=ident, identity=ident + "@work.example",
                         presentation_identity=ident + "@work.example", attention_needed=False,
                         mail_disabled=False, calendar_disabled=False, contacts_disabled=False)
            return Mock(**{"get_account.return_value.props": props})
        goa.Client.new_sync.return_value.get_accounts.return_value = [
            account("google", "alex"), account("google", "sam"), account("nextcloud", "kim")]
        local = self.root / ".config/lumenstep/google-client.json"
        packaged = self.root / "packaged.json"
        empty = dict(servers={}, disabled={})

        def offered(config=empty):
            return {item["email"].split("@")[0]: "files" in item["available"]
                    for item, _ in profiles.accounts(config).values()}

        with patch.dict(os.environ, HOME=str(self.root), LUMEN_RUN=str(self.root)), \
                patch.object(drive_mount, "PACKAGED_CLIENT", packaged):
            # A build without a registration does not offer Drive: there is nothing to sign in with.
            self.assertEqual(offered(), dict(alex=False, sam=False, kim=False))
            (alex, _), = (found for found in profiles.accounts(empty).values() if found[0]["email"].startswith("alex"))
            (self.root / "accounts.json").write_text(json.dumps(empty))
            with self.assertRaises(Notice) as refused:
                profiles.control(dict(op="toggle", id=alex["id"], service="files", enabled=True))
            self.assertEqual(str(refused.exception), "This service is unavailable.")
            # A Drive that is already on stays: it is shown, it works and it can be turned off.
            on = dict(empty, drives={alex["id"]: alex["email"]})
            self.assertEqual(offered(on), dict(alex=True, sam=False, kim=False))
            listed = profiles.accounts(on)[alex["id"]][0]
            self.assertIn("files", listed["enabled"])
            (self.root / "accounts.json").write_text(json.dumps(on))
            with patch.object(drive_mount, "keyring") as ring:
                left = Mock()
                ring.return_value.search_items.return_value = [left]
                reply = profiles.control(dict(op="toggle", id=alex["id"], service="files", enabled=False))
                left.delete.assert_called_once_with()
            # Once off it is gone, and what a list says is all the page goes by.
            self.assertEqual(set(reply), {"accounts"})
            self.assertEqual({item["email"]: "files" in item["available"] for item in reply["accounts"]},
                             {"alex@work.example": False, "sam@work.example": False, "kim@work.example": False})
            self.assertEqual(json.loads((self.root / "accounts.json").read_text())["drives"], {})
            # With a registration, the packaged one or the person's own, every Google account is offered it.
            for path in (packaged, local):
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text("{}")
                self.assertEqual(offered(), dict(alex=True, sam=True, kim=False))
                path.unlink()

    @patch.object(drive_mount, "ask")
    def test_drive_registration(self, ask):
        local = self.root / ".config/lumenstep/google-client.json"
        local.parent.mkdir(parents=True)
        packaged = self.root / "packaged.json"
        secret = "synthetic-client-secret"

        def register(path, name):
            path.write_text(json.dumps({"installed": {"client_id": name + ".apps.googleusercontent.com",
                                                       "client_secret": secret}}))
            path.chmod(0o600)

        def refused():
            said = io.StringIO()
            drive_mount.log.last = None
            with self.assertRaises(Notice) as notice, contextlib.redirect_stderr(said):
                drive_mount.authorize("sample", "user@example.test")
            self.assertEqual(str(notice.exception), drive_mount.NOT_SET_UP)
            return said.getvalue()

        with patch.dict(os.environ, HOME=str(self.root), LUMEN_RUN=str(self.root)), \
                patch.object(drive_mount, "PACKAGED_CLIENT", packaged), \
                patch.object(drive_mount.subprocess, "run") as run:
            # Without a registration there is no sign-in at all. The page does not offer Drive then, and
            # nothing else signs in in its place.
            self.assertFalse(drive_mount.registered())
            self.assertEqual(refused(), "Online Accounts drive no client registration: Drive is not offered on "
                                        "this computer\n")
            # With one: the packaged registration, and the person's own before it.
            for expected in ("package", "local"):
                register(packaged if expected == "package" else local, expected)
                self.assertTrue(drive_mount.registered())
                drive_mount.authorize("sample", "user@example.test")
                ask.assert_called_with((expected + ".apps.googleusercontent.com", secret), "sample", "user@example.test")
            # A registration that cannot be trusted is not used, and is still one: Drive says it isn't set up.
            local.chmod(0o644)
            self.assertIn("client registration file unusable", refused())
            register(local, "unsafe\nscope = drive")
            refused()
            local.unlink()
            local.symlink_to(packaged)
            refused()
            self.assertTrue(drive_mount.registered())
            self.assertEqual(ask.call_count, 2)
            run.assert_not_called()

    @patch.object(drive_mount.http.client, "HTTPSConnection")
    def test_drive_must_match(self, connection):
        path = "fixture"
        response = connection.return_value.getresponse.return_value
        response.status = 200
        response.read.return_value = b'{"user":{"emailAddress":"one@example.invalid"}}'
        drive_mount.check_identity(path, "one@example.invalid")
        said = io.StringIO()
        with self.assertRaises(Notice) as refused, contextlib.redirect_stderr(said):
            drive_mount.check_identity(path, "two@example.invalid")
        # The person is told which account to choose. The log is told why, and names nobody.
        self.assertEqual(str(refused.exception), drive_mount.DIFFERENT.format(email="two@example.invalid"))
        self.assertEqual(said.getvalue(), "Online Accounts drive signed in as another account\n")
        response.status = 403
        with self.assertRaises(Notice) as refused, contextlib.redirect_stderr(said):
            drive_mount.check_identity(path, "one@example.invalid")
        self.assertEqual(str(refused.exception), drive_mount.UNCONFIRMED)

    @patch.object(drive_mount, "keyring")
    @patch.object(drive_mount, "check_identity")
    @patch.object(drive_mount.sign_in, "exchange")
    @patch.object(drive_mount.sign_in, "Browser")
    def test_a_drive_sign_in_that_fails_says_what_to_do_and_logs_why(self, browser, exchange, check, ring):
        asked = browser.return_value.__enter__.return_value
        asked.strangers = 0
        browser.return_value.__exit__.return_value = False
        exchange.return_value = dict(access_token="fixture", refresh_token="fixture", expires_in=3600)

        def attempt():
            said = io.StringIO()
            drive_mount.log.last = None
            with self.assertRaises(Notice) as refused, contextlib.redirect_stderr(said):
                drive_mount.ask(("fixture.apps.googleusercontent.com", "synthetic-client-secret"),
                                "sample", "user@example.test")
            return refused.exception, said.getvalue()

        # The page in the browser was closed, refused or left too long.
        asked.wait.side_effect = drive_mount.sign_in.Late()
        notice, logged = attempt()
        self.assertEqual((str(notice), logged), (drive_mount.UNFINISHED, "Online Accounts drive no answer came from "
                                                 "the browser sign-in in time\n"))
        # Five minutes to sign in and read Google's page, and the shell waits longer than that for the answer.
        asked.wait.assert_called_with(drive_mount.SIGN_IN_LIMIT)
        self.assertGreaterEqual(drive_mount.SIGN_IN_LIMIT, 300)
        sys.path.append(str(Path(__file__).resolve().parent.parent / "desktop"))
        import online_accounts
        self.assertGreaterEqual(online_accounts.DRIVE_TIMEOUT, drive_mount.SIGN_IN_LIMIT + 30)
        # The person pressed Cancel on Google's page: said plainly, not as something that went wrong.
        asked.wait.side_effect = drive_mount.sign_in.Declined()
        notice, logged = attempt()
        self.assertIsInstance(notice, profiles.Aside)
        self.assertEqual(str(notice), drive_mount.CANCELLED)
        # No page was ever shown.
        browser.return_value.__enter__.side_effect = drive_mount.sign_in.NoBrowser()
        self.assertEqual(str(attempt()[0]), drive_mount.NOT_SET_UP)
        browser.return_value.__enter__.side_effect = None
        # The page was finished, and what came of it could not be checked or kept.
        asked.wait.side_effect = None
        check.side_effect = OSError("unreachable user@example.test")
        notice, logged = attempt()
        self.assertEqual(str(notice), drive_mount.UNSAVED)
        self.assertEqual(logged, "Online Accounts drive token exchange, identity check or keyring item failed after "
                                 "the browser sign-in OSError\n")
        check.side_effect = None
        ring.return_value.create_item.side_effect = RuntimeError()
        self.assertEqual(str(attempt()[0]), drive_mount.UNSAVED)
        ring.side_effect = Notice("Your saved passwords are locked.")
        self.assertEqual(str(attempt()[0]), "Your saved passwords are locked.")

    @patch.object(drive_mount, "keyring")
    @patch.object(drive_mount.subprocess, "Popen")
    def test_a_drive_that_cannot_open_says_what_to_do_and_logs_why(self, launch, keyring):
        with patch.dict(os.environ, XDG_RUNTIME_DIR=str(self.root)):
            mounts = drive_mount.Mounts(self.root / "login")
        mounts.manifest.parent.mkdir()
        said = io.StringIO()
        with contextlib.redirect_stderr(said):
            # Nothing saved for this account to sign in with.
            keyring.return_value.search_items.return_value = []
            mounts.update(dict(a="alex@work.example"))
            self.assertEqual(mounts.errors, dict(a=drive_mount.SIGN_IN_AGAIN))
            # Tried again, it says the same to the person and nothing more to the log.
            mounts.retry.clear()
            mounts.update(dict(a="alex@work.example"))
            self.assertEqual(mounts.errors, dict(a=drive_mount.SIGN_IN_AGAIN))
            # The part that shows Drive could not be started.
            mounts.retry.clear()
            keyring.return_value.search_items.return_value = [Mock(get_secret=lambda: b"config")]
            launch.side_effect = FileNotFoundError("/usr/bin/rclone")
            mounts.update(dict(a="alex@work.example"))
            self.assertEqual(mounts.errors, dict(a=drive_mount.NOT_OPENED))
            # It started, then stopped.
            mounts.retry.clear()
            launch.side_effect = lambda *a, **kw: Mock(poll=Mock(return_value=None), returncode=None)
            with patch.object(Path, "is_mount", return_value=True):
                mounts.update(dict(a="alex@work.example"))
                self.assertEqual(mounts.errors, {})
                entry = json.loads(mounts.manifest.read_bytes())["Google Drive · alex@work.example"]
                self.assertEqual(entry["status"], drive_mount.READY)
                process = mounts.active["a"][0]
                process.poll.return_value, process.returncode = 1, 1
                with patch.object(drive_mount.subprocess, "run"):
                    mounts.update(dict(a="alex@work.example"))
            self.assertEqual(mounts.errors, dict(a=drive_mount.STOPPED))
            self.assertEqual(json.loads(mounts.error_file.read_bytes()), dict(a=drive_mount.STOPPED))
        self.assertEqual(said.getvalue().splitlines(), [
            "Online Accounts drive no rclone configuration in the keyring",
            "Online Accounts drive could not start rclone mount: check the keyring, rclone and FUSE FileNotFoundError",
            "Online Accounts drive rclone mount exited with status 1"])
        self.assertNotIn("alex@work.example", said.getvalue())

    def test_what_a_person_reads_about_drive_names_no_machinery(self):
        said = [getattr(drive_mount, name) for name in (
            "DIFFERENT", "UNCONFIRMED", "UNFINISHED", "UNSAVED", "NOT_SET_UP", "SIGN_IN_AGAIN", "ELSEWHERE", "FINISHING",
            "STOPPED", "NOT_OPENED", "READY")]
        for sentence in said:
            for word in ("rclone", "mount", "remote", "oauth", "token", "consent", "daemon", "config", "fuse",
                         "keyring", "/", "error"):
                self.assertNotIn(word, sentence.casefold(), sentence)
            # The account's row has room for 160 characters.
            self.assertLessEqual(len(sentence.format(email="a" * 40)), 160, sentence)


if __name__ == "__main__":
    unittest.main()
