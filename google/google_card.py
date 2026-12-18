# SPDX-License-Identifier: GPL-2.0-or-later
"""Revalidate displayed Google cards and conditionally delete reviewed versions."""
import contextlib
import http.client
import re
import sqlite3
import threading
import time
from pathlib import Path
from urllib.parse import unquote, urlsplit

from eds import B, GLib, Conflict, contact_record, digest
from profiles import Notice
from gi.repository import Gio

HOST = "www.googleapis.com"
ATTRIBUTE = "X-EVOLUTION-WEBDAV-ETAG"
MAX_CARD = 512 * 1024


def revision(card):
    attr = card.get_attribute(ATTRIBUTE)
    return attr.get_value() if attr else None


def resource(source_uid, uid, local_tag, email):
    # Google can assign a different UID after creation. BookClient exposes the
    # ETag but not the href. Look up only the mapping, never update EDS storage.
    if not re.fullmatch(r"[A-Za-z0-9_-][A-Za-z0-9_.-]*", source_uid):
        return None
    db = Path(GLib.get_user_cache_dir()) / "evolution/addressbook" / source_uid / "cache.db"
    try:
        with contextlib.closing(sqlite3.connect(db.as_uri() + "?mode=ro", uri=True, timeout=.2)) as con:
            hit = con.execute("SELECT bdata FROM ECacheObjects WHERE ECacheUID=? "
                              "AND ECacheREV=? AND ECacheState=0", (uid, local_tag)).fetchone()
    except sqlite3.Error:
        return None  # Unavailable or different cache layout. Use normal EDS.
    if not hit or not isinstance(hit[0], str):
        return None
    url = urlsplit(hit[0])
    match = re.fullmatch(r"/carddav/v1/principals/([^/]+)/lists/default/([a-f0-9]{1,16})", url.path)
    if (url.scheme == "https" and url.netloc == HOST and not url.query and not url.fragment
            and match and unquote(match[1]) == email and re.fullmatch(r"[\w.+@%-]+", match[1], re.ASCII)):
        return url.path


class MissingCard(Exception):
    pass


def fetch(path, token, tag):
    # Pinned origin, no redirects, cookies, alternate schemes or proxy headers.
    with contextlib.closing(http.client.HTTPSConnection(HOST, timeout=7)) as connection:
        connection.request("GET", path, headers={"Authorization": "Bearer " + token(),
                                                 "If-None-Match": '"' + tag + '"'})
        response = connection.getresponse()
        if response.status == 304:
            return None
        if response.status in (404, 410):
            raise MissingCard()
        if response.status != 200:
            raise ValueError()
        etag = response.getheader("ETag", "")
        if not re.fullmatch(r'"[!#-~]{1,256}"', etag):
            raise ValueError()
        data = response.read(MAX_CARD + 1)
        if len(data) > MAX_CARD:
            raise ValueError()
        return etag[1:-1], data.decode("utf-8")


def parse(uid, path, tag, text):
    # Keep the EDS identity and the remote version together. Never trust
    # sender-provided Evolution attributes to supply the write precondition.
    if not re.fullmatch(r"[A-Za-z0-9_+/=.:~-]{1,256}", tag):
        raise ValueError()
    text = text.strip()
    if (not text.startswith("BEGIN:VCARD") or not text.endswith("END:VCARD")
            or text.upper().count("BEGIN:VCARD") != 1 or "\0" in text):
        raise ValueError()
    card = B.Contact.new_from_vcard(text)
    if card.props.id not in (uid, path.rsplit("/", 1)[1]) or revision(card) is not None:
        raise ValueError()
    text = text[:-len("END:VCARD")] + ATTRIBUTE + ":" + tag + "\r\nEND:VCARD\r\n"
    return B.Contact.new_from_vcard_with_uid(text, uid)


class GoogleCards:
    def __init__(self):
        self.lock = threading.Lock()
        self.pending = threading.Lock()
        self.updates = {}
        self.recent = {}
        self.next_check = 0
        self.failures = 0

    def current(self, card):
        with self.lock:
            entry = self.updates.get(card.props.id)
        if entry and revision(card) == entry[0]:
            return entry[1]
        return card

    def remember(self, uid, base, card):
        with self.lock:
            if revision(card) == base:
                self.updates.pop(uid, None)
            else:
                self.updates[uid] = (base, card)
                if len(self.updates) > 32:
                    del self.updates[next(iter(self.updates))]

    def check(self, book, uid, account):
        if not self.pending.acquire(blocking=False):
            return
        try:
            now = time.monotonic()
            if now < self.next_check or now < self.recent.get(uid, 0):
                return
            client = book.backend().client
            if not client.is_online() or Gio.NetworkMonitor.get_default().get_network_metered():
                return
            local = client.get_contact_sync(uid, None)[1]
            base = revision(local)
            if not base or not re.fullmatch(r"[A-Za-z0-9_+/=.:~-]{1,256}", base):
                return
            path = resource(book.source.get_uid(), uid, base, account.get_account().props.presentation_identity)
            if not path:
                return
            last = revision(self.current(local))
            remote = fetch(path, lambda: account.get_oauth2_based().call_get_access_token_sync(None)[0], last)
            if remote and remote[0] != last:
                card = parse(uid, path, *remote)
                # A concurrent EDS change always wins over this in-flight read.
                if revision(client.get_contact_sync(uid, None)[1]) == base:
                    self.remember(uid, base, card)
                    book.changed.set()
            self.recent = {key: until for key, until in self.recent.items() if until > now}
            self.recent[uid] = now + 30
            self.failures = 0
        except Exception:
            self.failures = min(5, self.failures + 1)
            self.next_check = time.monotonic() + min(900, 30 * 2 ** self.failures)
            raise
        finally:
            self.pending.release()


class CardDeletes:
    """One durable intent per verified Google book and local card.

    Never persist a bearer token, URL or vCard. Reconstruct the destination from
    the connected source before dispatch and require the exact approved ETag.
    """
    def __init__(self, book, source, database, verify):
        self.book, self.source = book, source
        self.database, self.verify = database, verify
        self.worker = threading.Lock()
        self.running = self.again = False
        self.sending = None
        with database() as db, db:
            db.execute("""CREATE TABLE IF NOT EXISTS contact_deletes (
                source TEXT, uid TEXT, base TEXT, tag TEXT, target TEXT, state TEXT,
                PRIMARY KEY(source, uid))""")

    def stage(self, db, req, account):
        uid = req["id"]
        client = self.book.backend().client
        local = client.get_contact_sync(uid, None)[1]
        current = self.book.cards.current(local)
        if (client.is_readonly() or req.get("values", []) != [] or local.props.id != uid
                or contact_record(current)["version"] != req["version"]):
            raise Conflict()
        base, tag = revision(local), revision(current)
        previous = db.execute("SELECT state,tag FROM contact_deletes WHERE source=? AND uid=?",
                              (self.source, uid)).fetchone()
        if previous and previous[0] in ("uncertain", "attempted") and previous[1] == tag:
            raise Notice("Deletion unconfirmed. Check Google Contacts.")
        path = resource(self.book.source.get_uid(), uid, base, account.get_account().props.presentation_identity)
        if not path or not re.fullmatch(r"[A-Za-z0-9_+/=.:~-]{1,256}", tag or ""):
            if current is not local:
                raise Conflict()
            return False  # No verified CardDAV mapping. Use the normal EDS writer.
        result = db.execute("""INSERT INTO contact_deletes VALUES(?,?,?,?,?,'queued')
            ON CONFLICT(source,uid) DO UPDATE SET base=excluded.base, tag=excluded.tag,
            target=excluded.target, state='queued'
            WHERE state='conflict' OR (state IN ('uncertain','done') AND tag<>excluded.tag)""",
                            (self.source, uid, base, tag, digest(path)))
        if not result.rowcount:
            raise Conflict()
        return True

    def visible(self, cards, *, full=True):
        # Filter before search and pagination. A replacement with a different
        # revision must never be suppressed by an old deletion receipt.
        with self.database() as db, db:
            entries = {uid: (base, tag, state) for uid, base, tag, state in db.execute(
                "SELECT uid,base,tag,state FROM contact_deletes WHERE source=?", (self.source,))}
            if not entries:
                return cards
            remaining = []
            for card in cards:
                uid = card.props.id
                if uid in entries:
                    base, tag, state = entries[uid]
                    if revision(card) in (base, tag):
                        entries.pop(uid)
                        if state in ("queued", "done") or (state == "attempted" and uid == self.sending):
                            continue
                remaining.append(card)
            if full:
                # Retire terminal receipts once EDS removes or replaces a card.
                db.executemany("DELETE FROM contact_deletes WHERE source=? AND uid=? AND tag=? "
                               "AND state IN ('done','conflict','uncertain')",
                               [(self.source, uid, tag) for uid, (_, tag, _) in entries.items()])
            return remaining

    def status(self):
        with self.database() as db:
            states = {"queued" if state == "attempted" and uid == self.sending else state
                      for uid, state in db.execute("SELECT uid,state FROM contact_deletes WHERE source=?", (self.source,))}
        if states.intersection(("attempted", "uncertain")):
            return dict(deleteStatus="Deletion unconfirmed. Check Google Contacts.", deleteError=True)
        if "conflict" in states:
            return dict(deleteStatus="Contact changed. Review it before deleting.", deleteError=True)
        if "queued" in states:
            return dict(deleteStatus="Deletion pending sync")
        return {}

    def schedule(self):
        with self.database() as db:
            if not db.execute("SELECT 1 FROM contact_deletes WHERE source=? AND state='queued'",
                              (self.source,)).fetchone():
                return
        with self.worker:
            if self.running:
                self.again = True
                return
            self.running = True
        threading.Thread(target=self.run, daemon=True).start()

    def run(self):
        while True:
            try:
                self.dispatch_all()
            except (OSError, sqlite3.Error):
                pass  # Account storage may disappear during disconnect.
            with self.worker:
                if not self.again:
                    self.running = False
                    return
                self.again = False

    def dispatch_all(self):
        with self.database() as db:
            tasks = db.execute("SELECT uid,base,tag,target FROM contact_deletes "
                               "WHERE source=? AND state='queued'", (self.source,)).fetchall()
        for task in tasks:
            try:
                self.dispatch(*task)
            except Exception:
                # Preflight failures remain queued. Once claimed, an
                # interrupted operation is never automatically retried.
                continue

    def transition(self, uid, tag, old, new):
        with self.database() as db, db:
            changed = db.execute("UPDATE contact_deletes SET state=? WHERE source=? AND uid=? AND tag=? AND state=?",
                                 (new, self.source, uid, tag, old)).rowcount
            if changed and new != "attempted":
                db.execute("DELETE FROM pages WHERE source=?", (self.source,))
        if changed and new != "attempted":
            with self.book.lock:
                self.book.loaded = 0
            self.book.changed.set()
        return changed

    def dispatch(self, uid, base, tag, target):
        account = self.verify()
        client = self.book.backend().client
        if not account or not client.is_online():
            return
        try:
            local = client.get_contact_sync(uid, None)[1]
        except GLib.Error as error:
            if not error.matches(B.book_client_error_quark(), B.BookClientError.CONTACT_NOT_FOUND):
                raise
            self.transition(uid, tag, "queued", "done")
            return
        current = revision(local)
        path = resource(self.book.source.get_uid(), uid, current, account.get_account().props.presentation_identity)
        if (client.is_readonly() or local.props.id != uid or current not in (base, tag)
                or not path or digest(path) != target or not re.fullmatch(r"[A-Za-z0-9_+/=.:~-]{1,256}", tag)):
            self.transition(uid, tag, "queued", "conflict")
            return
        token = account.get_oauth2_based().call_get_access_token_sync(None)[0]
        try:
            remote = fetch(path, lambda: token, tag)
        except MissingCard:
            self.transition(uid, tag, "queued", "done")
            return
        if remote and remote[0] != tag:
            try:
                self.book.cards.remember(uid, current, parse(uid, path, *remote))
            finally:
                self.transition(uid, tag, "queued", "conflict")
            return
        # Commit the claim BEFORE sending. A crash or lost HTTP response must
        # never turn a potentially successful delete into another request.
        with contextlib.closing(http.client.HTTPSConnection(HOST, timeout=7)) as connection:
            connection.connect()  # No request has been sent if connection setup fails.
            if not self.transition(uid, tag, "queued", "attempted"):
                return
            self.sending = uid
            outcome = "uncertain"
            try:
                connection.request("DELETE", path, headers={"Authorization": "Bearer " + token,
                                                            "If-Match": '"' + tag + '"'})
                status = connection.getresponse().status
                if status in (200, 204, 404, 410):
                    outcome = "done"
                elif status == 412:
                    outcome = "conflict"
            finally:
                try:
                    self.transition(uid, tag, "attempted", outcome)
                finally:
                    self.sending = None
