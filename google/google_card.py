# SPDX-License-Identifier: GPL-2.0-or-later
"""Revalidate one displayed Google card when EDS missed a server change."""
import contextlib
import http.client
import re
import sqlite3
import threading
import time
from pathlib import Path
from urllib.parse import unquote, urlsplit

from eds import B, GLib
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


def fetch(path, token, tag):
    # Pinned origin, no redirects, cookies, alternate schemes or proxy headers.
    with contextlib.closing(http.client.HTTPSConnection(HOST, timeout=7)) as connection:
        connection.request("GET", path, headers={"Authorization": "Bearer " + token(),
                                                 "If-None-Match": '"' + tag + '"'})
        response = connection.getresponse()
        if response.status == 304:
            return None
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
                    with self.lock:
                        if remote[0] == base:
                            self.updates.pop(uid, None)
                        else:
                            self.updates[uid] = (base, card)
                            if len(self.updates) > 32:
                                del self.updates[next(iter(self.updates))]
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
