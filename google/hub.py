# SPDX-License-Identifier: GPL-2.0-or-later
"""Per-login library. No GOA credentials, keyring handles or EDS objects cross the socket."""
import contextlib
import json
import os
import socket
import socketserver
import signal
import sqlite3
import struct
import subprocess
import sys
import threading
import time
import uuid
from dataclasses import dataclass
from pathlib import Path

from drive_thumbnails import DriveThumbnails
from eds import E, Conflict, digest, sources
from gi.repository import GLib
from google_card import CardDeletes
from library_eds import Book
from model import ACTIONS, FORMS
from profiles import ROOT, Aside, Notice, accounts, control, password, private, save, settings
from sign_in import Stopped

CONTACTS_EXECUTABLE = "/usr/lib/lumenstep/opt/LumenContacts.app/LumenContacts"
CALENDAR_EXECUTABLE = "/usr/lib/lumenstep/opt/LumenCalendar.app/LumenCalendar"
FLAGS = ("read", "unread", "star", "unstar")
CACHE_BYTES = 64 << 20        # stored pages and messages of one account
MAIL_EXECUTABLE = "/usr/lib/lumenstep/opt/LumenMail.app/LumenMail"


def installed_peer(connection, executable, bundle=None):
    """Check the socket peer, including the installed plug-in for shared hosts."""
    if connection is None:
        return False
    try:
        credentials = connection.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, struct.calcsize("iII"))
        pid, uid, _ = struct.unpack("iII", credentials)
        if uid != os.getuid() or not os.path.samefile(f"/proc/{pid}/exe", executable):
            return False
        if not bundle:
            return True
        # AddressManager can also run without the LumenStep Contacts UI.
        info = os.stat(bundle)
        device = f"{os.major(info.st_dev):02x}:{os.minor(info.st_dev):02x}"
        with open(f"/proc/{pid}/maps", "rb") as mappings:
            for line in mappings:
                _, perms, _, dev, inode, *_ = line.split(maxsplit=5)
                if b"x" in perms and dev == device.encode() and int(inode) == info.st_ino:
                    return True
        return False
    except (OSError, AttributeError, struct.error, ValueError):
        # An unavailable peer or a replaced binary still gets host review.
        return False


class Unconfirmed(Notice):
    """A change that may have reached the service. It is never sent again without asking."""


def notify(runtime):
    save(runtime / "library.changed", uuid.uuid4().hex)


def review(source, req):
    """Present verified target data and proposed values through a private pipe."""
    action = req["action"]
    if action not in ACTIONS[source.service]:
        raise Notice("That change is unavailable.")
    noun = {"mail": "message", "calendar": "event", "contacts": "contact"}[source.service]
    prompts = {"send": ("Send this message?", "Send"),
               "create": (f"Create this {noun}?", "Create"),
               "edit": (f"Save changes to this {noun}?", "Save"),
               "delete": (f"Delete this {noun}?", "Delete"),
               "read": ("Mark this message as read?", "Mark Read"),
               "unread": ("Mark this message as unread?", "Mark Unread"),
               "star": ("Star this message?", "Star"),
               "unstar": ("Remove this star?", "Remove Star")}
    heading, button = prompts[action]
    details = []
    if action not in ("create", "send"):
        existing = source.query(dict(op="get", id=req["id"], source=source.info["source"])).get("row")
        if not existing or existing.get("restricted") or existing["version"] != req["version"]:
            raise Notice("This item changed or is read-only. Refresh the list before editing.")
        details.append(existing["title"])
        if existing.get("subtitle"):
            details.append(existing["subtitle"])
        details.append("")
    if action in ("create", "edit", "send"):
        fields = FORMS[source.service]
        values = req["values"]
        if source.service == "contacts" and len(values) == 6:
            fields = fields + ["Company", "Job title"]
        if len(fields) != len(values) or not all(isinstance(value, str) for value in values):
            raise Notice("Check the fields before continuing.")
        if action == "send":
            # Everybody the message goes to, whoever asked for it to be sent.
            extra = [(label, req[key]) for label, key in (("Cc", "cc"), ("Bcc", "bcc")) if req.get(key)]
            if not all(isinstance(value, str) for _, value in extra):
                raise Notice("Check the fields before continuing.")
            fields = fields[:1] + [label for label, _ in extra] + fields[1:]
            values = values[:1] + [value for _, value in extra] + values[1:]
        for label, value in zip(fields, values):
            details.append(("" if label != "Message" else "\n") +
                           (f"{label}    {value or '—'}" if label != "Message" else value))
    data = dict(account=source.info["account"], source=source.info["name"], heading=heading,
                action=button, detail="\n".join(details))
    root = "/usr/lib/lumenstep"
    try:
        result = subprocess.run([root + "/LumenReview", "-GSTheme", root + "/work/build/Lumen.theme",
                                 "-GSBackend", "libgnustep-wayland", "-GSSuppressAppIcon", "YES",
                                 "-NSInterfaceStyleDefault", "NSWindows95InterfaceStyle"],
                                env=dict(os.environ, GNUSTEP_CONFIG_FILE=root + "/runtime.conf"),
                                input=json.dumps(data).encode(), stdout=subprocess.PIPE,
                                stderr=subprocess.DEVNULL, timeout=150, check=True)
    except (OSError, subprocess.SubprocessError):
        raise Notice("Could not complete confirmation. No changes were made.") from None
    return result.stdout.strip() == b"approved"


@dataclass
class Source:
    account: str
    service: str
    uid: str
    info: dict
    backend: object

    def query(self, req):
        if self.service == "mail":
            return self.backend.request(self.uid, req)
        return self.backend.request(req)


def make_source(key, account, service, uid, name, backend, kind="", readonly=False):
    ident = digest(json.dumps([key, service, uid]))
    info = dict(source=ident, account=account["email"], name=name, kind=kind,
                readonly=readonly, status="Sign in again" if account["attention"] else "")
    return Source(key, service, uid, info, backend)


def mail_client(key, account, obj, config):
    from mailbox_service import Mailbox
    if obj:
        email = obj.get_mail().props.email_address
        server = dict(email=email, username=email, protocol="imap", host="imap.gmail.com", port=993,
                      smtp_host="smtp.gmail.com", smtp_port=465,
                      oauth=lambda: obj.get_oauth2_based().call_get_access_token_sync(None)[0])
    else:
        server = dict(config["servers"][key], password=lambda: password(key))
    folder = ROOT / key / "mail"
    private(folder)
    return Mailbox(server, folder)


def discover(service, found, config, previous, schedule=None):
    registry = None
    rows, issues = {}, []
    for key, (account, obj) in found.items():
        if service not in account["enabled"]:
            continue
        def add(uid, name, backend, kind="", readonly=False):
            source = make_source(key, account, service, uid, name, backend, kind, readonly)
            ident = source.info["source"]
            if ident in previous and service in ("calendar", "contacts"):
                source.backend = previous[ident].backend
            rows[ident] = source
        try:
            if service == "mail":
                # Return a usable inbox immediately, even while another account
                # is timing out. Refresh the folder catalog independently.
                client = next((s.backend for s in previous.values() if s.account == key and s.info["account"] == account["email"]), None)
                if not client:
                    client = mail_client(key, account, obj, config)
                path = ROOT / key / "mail" / "folders.json"
                try:
                    folders = json.loads(path.read_bytes())
                except (FileNotFoundError, ValueError):
                    folders = [dict(id="INBOX", name="Inbox", kind="inbox")]
                if schedule:
                    schedule(key, client, path, folders)
                for folder in folders:
                    add(folder["id"], folder["name"], client, folder["kind"], folder.get("readonly", False))
            else:
                if registry is None:
                    registry = E.SourceRegistry.new_sync(None)
                extension = (E.SOURCE_EXTENSION_CALENDAR if service == "calendar"
                             else E.SOURCE_EXTENSION_ADDRESS_BOOK)
                books = list(sources(registry, obj.get_account().props.id, extension))
                if not books:
                    # Evolution has not listed this account's calendars or address books yet.
                    issues.append("Getting your calendars. This can take a few minutes." if service == "calendar"
                                  else "Getting your address books. This can take a few minutes.")
                for book in books:
                    add(book.get_uid(), book.get_display_name(), Book(service, book),
                        service)
        except Exception as error:
            report(service, error)
            issues.append("Check sign-in and your connection for " + account["email"] + ".")
            if service == "mail":
                for ident, source in previous.items():
                    if source.account == key:
                        rows[ident] = source
    return rows, issues


def report(service, error):
    # Never log server replies, request data, identities, tokens or exception text.
    print("Online Accounts", service, type(error).__name__, file=sys.stderr, flush=True)


def not_sent(reason):
    reason = str(reason)
    return reason if reason.endswith("Nothing was sent.") else reason + " Nothing was sent."


class Library:
    def __init__(self, runtime):
        self.runtime = runtime
        self.guard = threading.Lock()
        self.locks = {s: threading.Lock() for s in ("mail", "contacts", "calendar")}
        self.catalog = {s: {} for s in self.locks}
        self.updated = {}
        self.issues = {}
        self.busy = set()
        self.generation = {}
        self.discovering = set()
        self.drive_thumbnails = DriveThumbnails(runtime)

    def schedule_folders(self, key, client, path, previous):
        # Called with the mail catalog lock held.
        if key in self.discovering:
            return
        self.discovering.add(key)

        def worker():
            try:
                folders = client.folders()
                if folders and folders != previous:
                    save(path, folders)
                    with self.locks["mail"]:
                        self.updated.pop("mail", None)
                    notify(self.runtime)
            except Exception as error:
                report("folders", error)
            finally:
                with self.locks["mail"]:
                    self.discovering.discard(key)
        threading.Thread(target=worker, daemon=True).start()

    def list_sources(self, service):
        with self.locks[service]:
            if time.monotonic() - self.updated.get(service, -1000) >= 30:
                config = settings()
                items, issues = discover(service, accounts(config), config, self.catalog[service], self.schedule_folders)
                self.catalog[service] = items
                self.updated[service] = time.monotonic()
                self.issues[service] = issues
            items = self.catalog[service]
            result = {"sources": [s.info for s in items.values()]}
            if self.issues[service]:
                result["status" if items else "error"] = self.issues[service][0]
            return result

    def verify(self, source):
        item, obj = accounts(settings()).get(source.account, ({}, None))
        if source.service not in item.get("enabled", []):
            raise Notice("This account has been disconnected.")
        if source.service == "mail" and item.get("email") != source.info["account"]:
            raise Notice("Reconnect the original mail account.")
        if source.service in ("contacts", "calendar"):
            extension = (E.SOURCE_EXTENSION_CALENDAR if source.service == "calendar"
                         else E.SOURCE_EXTENSION_ADDRESS_BOOK)
            registry = E.SourceRegistry.new_sync(None)
            if source.uid not in {s.get_uid() for s in sources(registry, obj.get_account().props.id, extension)}:
                raise Notice("This source is no longer available.")
        if source.service == "contacts" and item.get("provider") == "Google":
            return obj

    @contextlib.contextmanager
    def database(self, key):
        private(ROOT / key)
        with contextlib.closing(sqlite3.connect(ROOT / key / "library.sqlite", timeout=5)) as db:
            with db:
                db.execute("CREATE TABLE IF NOT EXISTS pages (id TEXT PRIMARY KEY, source TEXT, stamp REAL, reply BLOB)")
                db.execute("CREATE TABLE IF NOT EXISTS writes (id TEXT PRIMARY KEY, state TEXT, request TEXT)")
            yield db

    def write(self, source, req, *, connection=None):
        if source.info["readonly"]:
            raise Notice("This source is read-only.")
        # Older clients promise a separate review. Only recognize explicit
        # commits from the corresponding installed editor. Always review deletes.
        confirmed = False
        if source.service == "mail" and req["action"] == "send":
            if req.get("account", source.info["account"]) != source.info["account"]:
                raise Notice("Sender changed. Nothing was sent.")
            confirmed = req.pop("composerSend", False) is True and installed_peer(connection, MAIL_EXECUTABLE)
        elif source.service == "contacts" and req["action"] in ("create", "edit"):
            confirmed = req.pop("contactSave", False) is True and installed_peer(
                connection, CONTACTS_EXECUTABLE)
        elif source.service == "calendar" and req["action"] in ("create", "edit"):
            confirmed = req.pop("calendarSave", False) is True and installed_peer(
                connection, CALENDAR_EXECUTABLE)
        if "extraEmails" in req and (source.service != "contacts" or req["action"] != "edit" or not confirmed):
            raise Notice("Edit additional email addresses in Contacts.")
        if "files" in req and not (confirmed and source.service == "mail" and req["action"] == "send"):
            raise Notice("Review attachments in Mail. Nothing was sent.")
        if not confirmed and not review(source, req):
            raise Notice("Change cancelled.")
        google = self.verify(source)
        # Client metadata and page offsets must not change the identity of
        # a previously attempted mutation. Never retain a second plaintext
        # copy of a message body in the uncertainty ledger.
        mutation = {k: req.get(k) for k in ("service", "source", "action", "id", "version", "values")}
        if "extraEmails" in req:
            mutation["extraEmails"] = req["extraEmails"]
        for extra in ("files", "cc", "bcc"):
            if req.get(extra):
                mutation[extra] = req[extra]
        key = digest(json.dumps(mutation, sort_keys=True))
        if google and source.service == "contacts" and req["action"] == "delete" and isinstance(source.backend, Book):
            book = source.backend
            with book.lock, self.guard, self.database(source.account) as db, db:
                if db.execute("SELECT 1 FROM writes WHERE id=?", (key,)).fetchone():
                    raise Unconfirmed("A previous attempt is unconfirmed. Check Google Contacts.")
                try:
                    staged = book.deletes.stage(db, req, google)
                except Conflict:
                    raise Notice("Contact changed. Reopen it before deleting.") from None
                if staged:
                    db.execute("DELETE FROM pages WHERE source=?", (source.info["source"],))
                    self.generation[source.account] = self.generation.get(source.account, 0) + 1
                    book.loaded = 0
            if staged:
                book.changed.set()
                book.deletes.schedule()
                return {"status": "Deletion pending sync"}
        # Marking a message is checked against its version and does the same thing
        # twice as once, so an attempt nobody confirmed must not stand in the way.
        repeatable = source.service == "mail" and req["action"] in FLAGS
        with self.database(source.account) as db:
            try:
                if not repeatable:
                    with db:
                        db.execute("INSERT INTO writes VALUES (?, 'attempted', ?)", (key, req["action"]))
            except sqlite3.IntegrityError:
                raise Unconfirmed("A previous attempt is unconfirmed. Check the service before trying again.") from None
            try:
                result = source.query(req)
                if result.get("error"):
                    if not result.get("uncertain"):
                        with db:
                            db.execute("DELETE FROM writes WHERE id=?", (key,))
                    return result
            except (Conflict, ValueError):
                with db:
                    db.execute("DELETE FROM writes WHERE id=?", (key,))
                raise Notice("The item changed or the fields are invalid. Reopen it before saving.") from None
            except Exception as error:
                report(source.service, error)
                raise Unconfirmed("Could not confirm the change. Check the service before trying again.") from None
            try:
                with self.guard, db:
                    self.generation[source.account] = self.generation.get(source.account, 0) + 1
                    db.execute("DELETE FROM writes WHERE id=?", (key,))
                    # A flag can appear in several labels. Sending also changes Sent.
                    db.execute("DELETE FROM pages")
            except sqlite3.Error as error:
                # The service has the change. A full disk here must not say otherwise.
                report(source.service, error)
        notify(self.runtime)
        return result

    def read(self, source, req):
        result = source.query(req)
        if source.service in ("contacts", "calendar") and "rows" in result:
            readonly = source.backend.backend().client.is_readonly()
            source.info["readonly"] = result["readonly"] = readonly
            if source.service == "contacts":
                result["workFields"] = source.info["workFields"] = source.backend.backend().supports_work
        for row in result.get("rows", []):
            row["source"] = source.info["source"]
        if "row" in result:
            result["row"]["source"] = source.info["source"]
        return result

    def source_changes(self, service):
        # Coalesce revision bursts. Keep the socket loop responsive while a
        # list is being built, and invalidate only the affected source.
        for ident, source in list(self.catalog[service].items()):
            book = source.backend
            if not book.changed.is_set() or not book.lock.acquire(blocking=False):
                continue
            try:
                book.changed.clear()
                book.loaded = 0
                with self.guard, self.database(source.account) as db, db:
                    self.generation[source.account] = self.generation.get(source.account, 0) + 1
                    db.execute("DELETE FROM pages WHERE source=?", (ident,))
                save(self.runtime / f"library.{service}.changed", uuid.uuid4().hex)
            except (OSError, sqlite3.Error) as error:
                book.changed.set()
                report(service, error)
            finally:
                book.lock.release()

    def cached(self, source, req):
        force = req.pop("refresh", False) is True
        key = digest(json.dumps(req, sort_keys=True))
        with self.database(source.account) as db:
            old = db.execute("SELECT stamp,reply FROM pages WHERE id=?", (key,)).fetchone()
        if old and not force and time.time() - old[0] < 45:
            return json.loads(old[1])
        def refresh():
            with self.guard:
                generation = self.generation.get(source.account, 0)
            result = self.read(source, req)
            if "error" not in result:
                raw = json.dumps(result, ensure_ascii=False).encode()
                if len(raw) < 4 * 1024 * 1024:
                    with self.guard, self.database(source.account) as db, db:
                        if generation != self.generation.get(source.account, 0):
                            return result
                        db.execute("INSERT OR REPLACE INTO pages VALUES(?,?,?,?)",
                                   (key, source.info["source"], time.time(), raw))
                        db.execute("DELETE FROM pages WHERE id IN (SELECT id FROM (SELECT id, "
                                   "ROW_NUMBER() OVER newest AS place, SUM(LENGTH(reply)) OVER newest AS size "
                                   "FROM pages WINDOW newest AS (ORDER BY stamp DESC, id)) "
                                   "WHERE place > 200 OR size > ?)", (CACHE_BYTES,))
                    if old and raw != old[1]:
                        notify(self.runtime)
            return result
        if not old or force:
            return refresh()
        def background():
            try:
                refresh()
            except Exception as error:
                report(source.service, error)
            finally:
                with self.guard:
                    self.busy.discard(key)
        with self.guard:
            if key not in self.busy and len(self.busy) < 4:
                self.busy.add(key)
                threading.Thread(target=background, daemon=True).start()
        result = json.loads(old[1])
        if source.service != "contacts":
            result["status"] = "Cached · " + time.strftime("%H:%M", time.localtime(old[0]))
        return result

    def request(self, req, *, connection=None):
        """Answer one request. A message that was not handed to the server says so,
        because Mail keeps the draft open only when it knows nothing was sent."""
        if (req.get("service"), req.get("op"), req.get("action")) != ("mail", "write", "send"):
            return self.perform(req, connection=connection)
        try:
            result = self.perform(req, connection=connection)
        except Unconfirmed:
            raise
        except Exception as error:
            if not isinstance(error, Notice):
                report("send", error)
                error = "Check your connection and account settings."
            raise Notice(not_sent(error)) from None
        if result.get("error") and not result.get("uncertain"):
            result["error"] = not_sent(result["error"])
        return result

    def perform(self, req, *, connection=None):
        service, op = req["service"], req["op"]
        if service == "drive":
            return self.drive_thumbnails.request(req, connection=connection)
        if op == "sources":
            return self.list_sources(service)
        source = self.catalog[service].get(req["source"])
        if source is None:
            raise Notice("Source unavailable. Select the account again.")
        google = self.verify(source)
        deletes = None
        if google and service == "contacts" and isinstance(source.backend, Book):
            with source.backend.lock:
                if source.backend.deletes is None:
                    source.backend.deletes = CardDeletes(source.backend, source.info["source"],
                                                        lambda: self.database(source.account),
                                                        lambda: self.verify(source))
                deletes = source.backend.deletes
        if op == "checkCard" and service == "contacts":
            uid = req.get("id")
            if google and isinstance(uid, str) and uid:
                source.backend.cards.check(source.backend, uid, google)
            return {}
        if op == "smtpReady" and service == "mail" and installed_peer(connection, MAIL_EXECUTABLE):
            if req.get("account") != source.info["account"] or source.info["readonly"]:
                raise Notice("Reconnect the original sending account.")
            return source.query({"op": op})
        if op == "write":
            return self.write(source, req, connection=connection)
        if op == "sync" and service in ("contacts", "calendar"):
            source.backend.sync_source()
            return {}
        if op == "list":
            req["limit"] = min(2000 if service == "calendar" else 200, max(1, int(req.get("limit", 100))))
            req["offset"] = max(0, int(req.get("offset", 0)))
        if op not in ("list", "get", "attachment"):
            raise Notice("That action is unavailable.")
        if op == "attachment":
            return self.read(source, req)
        result = self.cached(source, req)
        if deletes and op == "list":
            result.update(deletes.status())
        return result


class Handler(socketserver.StreamRequestHandler):
    def handle(self):
        self.connection.settimeout(30)
        try:
            limit = (8 << 20) if installed_peer(self.connection, MAIL_EXECUTABLE) else 131072
            line = self.rfile.readline(limit + 1)
            if len(line) > limit or not line.endswith(b"\n"):
                return
            reply = self.server.library.request(json.loads(line), connection=self.connection)
        except Unconfirmed as error:
            reply = {"error": str(error), "uncertain": True}
        except Notice as error:
            reply = {"error": str(error)}
        except Exception as error:
            report("request", error)
            reply = {"error": "Could not load this item. Check your connection and account settings."}
        with contextlib.suppress(OSError):
            self.wfile.write(json.dumps(reply, ensure_ascii=False).encode() + b"\n")


class Server(socketserver.ThreadingMixIn, socketserver.UnixStreamServer):
    daemon_threads = True
    request_queue_size = 32


def mount_loop(runtime, stop):
    from drive_mount import Mounts
    mounts = Mounts(runtime)
    try:
        while not stop.is_set() and runtime.is_dir():
            try:
                mounts.sweep()
                config = settings()
                desired = config.get("drives", {})
                if desired:
                    found = accounts(config)
                    desired = {k: v for k, v in desired.items() if k in found and found[k][0]["email"] == v and "files" in found[k][0]["enabled"]}
                mounts.update(desired)
            except Exception as error:
                report("mount", error)
            # The session's folder goes when it ends. See that within a second, whatever the main loop is doing.
            for _ in range(4):
                if stop.wait(1) or not runtime.is_dir():
                    break
    finally:
        mounts.finish()


def serve(runtime):
    stop = threading.Event()
    # A session that ends hangs up on its programs. Without an answer to that this one would be gone at
    # once, and leave its Drives open for the next login to run into.
    for ending in (signal.SIGTERM, signal.SIGHUP, signal.SIGINT):
        signal.signal(ending, lambda *_: stop.set())
    mounts = threading.Thread(target=mount_loop, args=(runtime, stop), daemon=True)
    mounts.start()
    try:
        path = runtime / "library.sock"
        path.unlink(missing_ok=True)
        with Server(str(path), Handler) as server:
            library = server.library = Library(runtime)
            server.timeout = 1
            changed = None
            context = GLib.MainContext.default()
            next_refresh = time.monotonic() + 120
            notify(runtime)
            while not stop.is_set() and runtime.is_dir():
                server.handle_request()
                # EDS queues backend-property-changed on the default context.
                for _ in range(64):
                    if not context.iteration(False):
                        break
                library.source_changes("contacts")
                library.source_changes("calendar")
                config = ROOT / "accounts.json"
                control_revision = runtime / "accounts.updated"
                stamp = tuple(f.stat().st_mtime_ns if f.exists() else 0 for f in (config, control_revision))
                if any(library.issues.get(s) and time.monotonic() - when > 30
                       for s, when in list(library.updated.items())):
                    next_refresh = 0
                if stamp != changed or time.monotonic() >= next_refresh:
                    if stamp != changed and hasattr(library, "drive_thumbnails"):
                        library.drive_thumbnails.invalidate_accounts()
                    changed = stamp
                    library.updated.clear()
                    next_refresh = time.monotonic() + 120
                    notify(runtime)
    finally:
        # Also when the session's folder went in the middle of something above. Longer than Mounts.close() takes.
        stop.set()
        mounts.join(30)


def respond(req):
    """What Settings is told about one request: the accounts, or words that are safe to show."""
    try:
        result = control(req)
        revision = Path(os.environ["LUMEN_RUN"]) / "accounts.updated"
        signature = digest(json.dumps(result, sort_keys=True))
        if not revision.exists() or json.loads(revision.read_bytes()) != signature:
            save(revision, signature)
        return result
    except Aside as exc:
        return {"note": str(exc)}
    except Notice as exc:
        return {"error": str(exc)}
    except Stopped:
        # The person turned the switch off again while the browser had the sign-in.
        return {"stopped": True}
    except Exception as exc:
        report("settings", exc)
        return {"error": "That didn't work. Unlock your saved passwords if asked, then try again."}


if __name__ == "__main__":
    os.umask(0o077)
    if os.getenv("LUMEN_INSTALLED") != "1" or os.getenv("LUMEN_PERSONAL") != "1":
        raise SystemExit("Only available in an installed personal session.")
    if sys.argv[1:] == ["control"]:
        print(json.dumps(respond(json.load(sys.stdin))))
    else:
        private(ROOT)
        serve(Path(os.environ["LUMEN_RUN"]))
