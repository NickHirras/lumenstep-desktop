# SPDX-License-Identifier: GPL-2.0-or-later
"""Private cache, approval queue and Unix socket shared by both backends."""
import json
import os
import signal
import socketserver
import sqlite3
import subprocess
import sys
import tempfile
import threading
import time
import traceback
from pathlib import Path

from model import FORMS, Conflict, validate


def log_error(service, op, exc):
    stamp = time.strftime("%Y-%m-%d %H:%M:%S UTC", time.gmtime())
    tb = traceback.extract_tb(getattr(exc, "__traceback__", None))
    where = f"{Path(tb[-1].filename).name}:{tb[-1].lineno}" if tb else "unknown"
    # Exceptions may include message bodies, file names or credentials.
    print(f"[{stamp}] {service} {op} failed ({type(exc).__name__} at {where})",
          file=sys.stderr, flush=True)


def atomic(path, data):
    tmp = path.with_suffix(".tmp")
    tmp.write_text(json.dumps(data))
    tmp.replace(path)


def database(path):
    db = sqlite3.connect(path)
    db.row_factory = sqlite3.Row
    db.executescript("""
        CREATE TABLE IF NOT EXISTS snapshots(service TEXT PRIMARY KEY, fetched TEXT, data TEXT);
        CREATE TABLE IF NOT EXISTS outbox(id INTEGER PRIMARY KEY AUTOINCREMENT,
            service TEXT, action TEXT, payload TEXT, state TEXT);
    """)
    return db


def submit(db, services, cmd):
    service, action = cmd["service"], cmd["action"]
    if service not in services:
        raise ValueError()
    if action == "sync":
        return
    old = None
    if action not in ("create", "send"):
        result = db.execute("SELECT data FROM snapshots WHERE service=?", (service,)).fetchone()
        if result:
            old = next((r for r in json.loads(result[0]) if r["id"] == cmd["id"]
                        and r["version"] == cmd["version"]), None)
    values = cmd.get("values", [])
    validate(service, action, values, old)
    payload = json.dumps(dict(old=old, values=values))
    with db:
        if db.execute("SELECT count(*) FROM outbox").fetchone()[0] >= 50:
            raise ValueError()
        if db.execute("SELECT 1 FROM outbox WHERE service=? AND action=? AND payload=?",
                      (service, action, payload)).fetchone():
            raise ValueError()
        db.execute("INSERT INTO outbox(service,action,payload,state) VALUES(?,?,?,'pending')",
                   (service, action, payload))


def confirm(email, service, action, values, old):
    # Only host code builds this prompt. No shell, markup or personal data in argv.
    review = {"Google account": email, "Service": service, "Action": action}
    if old:
        review["Selected"] = [old["title"], old["subtitle"], old["id"]]
        if "values" in old:
            review["Before"] = dict(zip(FORMS[service], old["values"]))
    if values:
        review["Submit"] = dict(zip(FORMS[service], values))
    prompt = json.dumps(review, ensure_ascii=True, indent=2)
    result = subprocess.run(["zenity", "--text-info", "--title=LumenStep Online Accounts",
                           "--width=620", "--height=470", "--ok-label=Apply to Google",
                           "--cancel-label=Discard", "--checkbox=I approve this Google change"],
                          input=prompt, text=True)
    if result.returncode not in (0, 1):
        raise SystemExit("Host confirmation unavailable. The request is still queued.")
    return result.returncode == 0


class Sync:
    def __init__(self, db, profile, directory, google, approve=confirm):
        self.db, self.profile, self.directory = db, profile, directory
        self.google, self.approve = google, approve
        self.status = {}
        self.wake = threading.Event()
        self.stop = threading.Event()
        with db:
            db.execute("UPDATE outbox SET state='unknown' WHERE state='sending'")

    def publish(self, service):
        data = self.db.execute("SELECT * FROM snapshots WHERE service=?", (service,)).fetchone()
        pending = [r[0] for r in self.db.execute("SELECT state FROM outbox WHERE service=?", (service,))]
        status = self.status.get(service, "Starting")
        if pending:
            status += " · " + ", ".join(sorted(set(pending))) + f" ({len(pending)})"
        atomic(self.directory / (service + ".json"), dict(
            rows=json.loads(data["data"]) if data else [], fetched=data["fetched"] if data else "Never",
            account=self.profile["email"], status=status, fields=FORMS[service]))

    def pull(self, service):
        try:
            rows = self.google.pull(service)
            stamp = time.strftime("%Y-%m-%d %H:%M UTC", time.gmtime())
            with self.db:
                self.db.execute("INSERT OR REPLACE INTO snapshots VALUES(?,?,?)",
                                (service, stamp, json.dumps(rows)))
            self.status[service] = "Synced"
        except Exception as exc:
            log_error(service, "pull", exc)
            self.status[service] = "Refresh failed · cached data"
        self.publish(service)

    def process(self, job):
        service, action, key = job["service"], job["action"], job["id"]
        payload = json.loads(job["payload"])
        self.status[service] = "Review on host"
        self.publish(service)
        if not self.approve(self.profile["email"], service, action, **payload):
            self.status[service] = "Discarded"
        else:
            if self.stop.is_set():
                return
            # Commit before the HTTP call. A crash must never replay a send or creation.
            with self.db:
                self.db.execute("UPDATE outbox SET state='sending' WHERE id=?", (key,))
            try:
                self.google.push(service, action, **payload)
            except Exception as exc:
                log_error(service, f"push:{action}", exc)
                state = "unknown"
                if isinstance(exc, Conflict):
                    state = "conflict"
                if 400 <= getattr(getattr(exc, "resp", None), "status", 0) < 500:
                    state = "conflict" if exc.resp.status in (404, 409, 412) else "rejected"
                with self.db:
                    self.db.execute("UPDATE outbox SET state=? WHERE id=?", (state, key))
                self.pull(service)
                return
            self.status[service] = "Applied"
        with self.db:
            self.db.execute("DELETE FROM outbox WHERE id=?", (key,))
        if self.status[service] == "Applied":
            self.pull(service)
            if self.status[service] == "Synced":
                self.status[service] = ("Accepted by Evolution" if getattr(self.google, "local_cache", False) is True
                                        and service != "mail" else "Applied to Google")
            else:
                self.status[service] = "Applied · refresh failed"
        self.publish(service)

    def run(self):
        services = self.profile["services"]
        while not self.stop.is_set():
            self.wake.clear()
            if not self.google:
                for service in services:
                    self.status[service] = "Offline"
                    self.publish(service)
            else:
                refreshed = set()
                for job in self.db.execute("SELECT * FROM outbox WHERE state='pending' ORDER BY id").fetchall():
                    if self.stop.is_set():
                        return
                    self.process(job)
                    refreshed.add(job["service"])
                for service in services:
                    if service in refreshed:
                        continue
                    if self.stop.is_set():
                        return
                    self.pull(service)
            self.wake.wait(300)


class Handler(socketserver.StreamRequestHandler):
    def handle(self):
        self.connection.settimeout(2)
        try:
            line = self.rfile.readline(65537)
            if len(line) > 65536 or not line.endswith(b"\n"):
                raise ValueError()
            submit(self.server.db, self.server.sync.profile["services"], json.loads(line))
            self.server.sync.wake.set()
            self.wfile.write(b"OK\n")
        except Exception:
            self.wfile.write(b"ERROR\n")


class Server(socketserver.UnixStreamServer):
    def handle_error(self, request, client_address):
        pass


def serve_account(profile, google, root, alive=None):
    installed = os.getenv("LUMEN_INSTALLED") == "1"
    runtime = Path(os.environ["LUMEN_RUN"]) if installed else Path("/tmp")
    with tempfile.TemporaryDirectory(prefix="ga-" if installed else "lumen-accounts-", dir=runtime) as tmp:
        directory = Path(tmp)
        path = root / "cache.sqlite"
        db = database(path)
        sync = Sync(db, profile, directory, google)
        for service in profile["services"]:
            sync.publish(service)
        with Server(str(directory / "accounts.sock"), Handler) as server:
            server.sync = sync
            def serve():
                server.db = database(path)
                try:
                    server.serve_forever()
                finally:
                    server.db.close()
            threading.Thread(target=serve, daemon=True).start()
            if installed:
                # The shell resolves a fresh path at app launch. Old windows cannot
                # accidentally submit a queued edit to another account.
                link = runtime / "online-accounts"
                link.unlink(missing_ok=True)
                if alive:
                    atomic(directory / "account.json", {"id": profile["id"]})
                link.symlink_to(directory)
                def stop(*args):
                    sync.stop.set()
                    sync.wake.set()
                signal.signal(signal.SIGTERM, stop)
                def monitor():
                    while not sync.stop.wait(2):
                        if not runtime.is_dir() or (not alive and os.getppid() != parent) or (alive and not alive()):
                            stop()
                parent = os.getppid()
                threading.Thread(target=monitor, daemon=True).start()
                try:
                    if not alive:
                        subprocess.Popen(["zenity", "--info", "--title=Online Accounts",
                                      "--text=Google views are ready. Open or restart Mail, Calendar or Contacts, then choose Google from its menu."])
                    sync.run()
                finally:
                    link.unlink(missing_ok=True)
                    server.shutdown()
                    db.close()
                return 0
            desktop = subprocess.Popen(["bash", "desktop/run", "native", "--google-snapshot", tmp],
                                       cwd=Path(__file__).resolve().parents[1], umask=0o022)
            def watch():
                desktop.wait()
                sync.stop.set()
                sync.wake.set()
            threading.Thread(target=watch, daemon=True).start()
            try:
                sync.run()
            finally:
                server.shutdown()
                if desktop.poll() is None:
                    desktop.terminate()
                db.close()
            return desktop.wait()
