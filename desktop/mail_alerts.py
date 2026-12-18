# SPDX-License-Identifier: GPL-2.0-or-later
"""Translate new inbox headers into private actions in the shared session store."""
import json
import os
from pathlib import Path
import socket
import tempfile
import threading
import time

from gi.repository import GLib


def inboxes(runtime):
    """Runs off the shell thread. Request only the newest page of enabled inboxes."""
    def read(**command):
        with socket.socket(socket.AF_UNIX) as client:
            client.settimeout(45)
            client.connect(str(runtime / "library.sock"))
            client.sendall(json.dumps(dict(service="mail", **command)).encode() + b"\n")
            with client.makefile("rb") as stream:
                return json.loads(stream.readline(4 << 20))
    result = {}
    for item in read(op="sources")["sources"]:
        if not isinstance(item, dict):
            raise ValueError("Invalid mailbox")
        if item.get("kind") == "inbox":
            key = item["source"]
            if not isinstance(key, str) or not isinstance(item["account"], str):
                raise ValueError("Invalid mailbox identity")
            try:
                rows = read(op="list", source=key, limit=50, offset=0, q="", refresh=True)["rows"]
            except (OSError, ValueError, KeyError, TypeError):
                rows = None  # Keep the previous cursor on a transient failure.
            result[key] = (item["account"], rows)
    return result


class MailAlerts:
    def __init__(self, store):
        self.store = store
        self.accounts = {}
        self.cursors = {}
        self.pending = False
        self.revision = None
        self.next_check = 0

    def poll(self):
        if self.pending or not self.store.owned:
            return True
        runtime = self.store.runtime
        try:
            revision = (runtime / 'library.changed').stat().st_mtime_ns
        except OSError:
            revision = None
        now = time.monotonic()
        if now < self.next_check and (revision == self.revision or now < self.next_check - 55):
            return True
        self.next_check, self.revision, self.pending = now + 60, revision, True

        def fetch():
            try:
                pages = inboxes(runtime)
            except (OSError, KeyError, ValueError, TypeError):
                pages = None
            GLib.idle_add(self.update, pages)

        # A disconnected provider must never delay ending a session.
        threading.Thread(target=fetch, name='mail-alerts', daemon=True).start()
        return True

    def update(self, pages):
        self.pending = False
        if pages is None:
            return
        accounts = {source: page[0] for source, page in pages.items()}
        removed = {s for s, account in self.accounts.items() if accounts.get(s) != account}
        if removed:
            # A frozen history snapshot may still contain text from this account.
            self.store.hide()
            for e in list(self.store.entries.values()):
                if e.mail_target and e.mail_target[0] in removed:
                    self.store.close(e)
            for source in removed:
                self.cursors.pop(source, None)
        self.accounts = accounts
        for source, (account, rows) in pages.items():
            # A partial provider reply must not reset the cursor or produce
            # actions for unidentifiable messages.
            if not isinstance(rows, list) or not all(
                isinstance(row, dict) and isinstance(row.get('id'), str) and row['id']
                and isinstance(row.get('title'), str)
                and isinstance(row.get('thread') or '', str)
                and isinstance(row.get('subtitle') or '', str) for row in rows
            ):
                continue
            ids = [row['id'] for row in rows]
            previous = self.cursors.get(source)
            self.cursors[source] = set(ids)
            if previous is None:
                continue
            # Stop at the first known header. Deletes can expose older unread
            # messages. A reset or an entire page of new IDs needs a baseline.
            end = next((i for i, mid in enumerate(ids) if mid in previous), None)
            if previous and end is None:
                continue
            for row in reversed(rows[:end]):
                if row.get('unread'):
                    self.store.mail_arrival(source, account, row)


def open_message(runtime, target):
    with tempfile.NamedTemporaryFile(dir=runtime, delete=False) as tmp:
        path = Path(tmp.name)
        try:
            tmp.write(json.dumps(target).encode())
            tmp.flush()
            os.replace(path, runtime / 'mail.open')
        finally:
            path.unlink(missing_ok=True)
