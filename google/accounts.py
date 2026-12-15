#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Per-user Online Accounts service for the isolated LumenStep desktop."""
import argparse
import fcntl
import json
import logging
import os
import shutil
import signal
import socketserver
import sqlite3
import stat
import subprocess
import tempfile
import threading
import time
from pathlib import Path

import secretstorage
from google.auth.transport.requests import Request
from google.oauth2 import id_token
from google.oauth2.credentials import Credentials
from google_auth_oauthlib.flow import InstalledAppFlow
from googleapiclient.errors import HttpError

from provider import SCOPES, FORMS, Conflict, Google, Transport, validate

ROOT = Path.home() / ".local/share/lumenstep/online-accounts"
CONFIG = Path.home() / ".config/lumenstep/google-client.json"
PACKAGED = Path("/usr/lib/lumenstep/google/google-client.json")
TOKEN_URI = "https://oauth2.googleapis.com/token"
EMAIL = "https://www.googleapis.com/auth/userinfo.email"


def client():
    path = CONFIG if CONFIG.exists() else PACKAGED
    if not path.exists():
        raise SystemExit("No Google registration. See the Online Accounts setup guide.")
    info = path.lstat()
    if not stat.S_ISREG(info.st_mode):
        raise SystemExit("Expected a regular Google client file.")
    if path == PACKAGED:
        if info.st_uid != 0 or info.st_mode & 0o022:
            raise SystemExit("Insecure packaged client permissions.")
    elif info.st_uid != os.getuid() or info.st_mode & 0o077:
        raise SystemExit("Use an owner-only Google desktop client file.")
    config = json.loads(path.read_bytes())["installed"]
    return dict(client_id=config["client_id"], client_secret=config["client_secret"],
                token_uri=TOKEN_URI, auth_uri="https://accounts.google.com/o/oauth2/v2/auth")


def keyring():
    collection = secretstorage.get_default_collection(secretstorage.dbus_init())
    if collection.is_locked() and collection.unlock():
        raise SystemExit("Unlock the desktop keyring first.")
    return collection


def attributes(profile):
    return {"application": "org.lumenstep.OnlineAccounts", "provider": "google",
            "subject": profile["sub"], "client": profile["client_id"]}


def connect(services, current):
    config = client()
    vault = keyring()
    scopes = ["openid", EMAIL] + [SCOPES[s] for s in services]
    flow = InstalledAppFlow.from_client_config({"installed": config}, scopes=scopes,
                                                autogenerate_code_verifier=True)
    creds = flow.run_local_server(host="127.0.0.1", port=0, timeout_seconds=180,
                                  authorization_prompt_message=None, prompt="consent select_account",
                                  access_type="offline")
    raw = creds.granted_scopes or flow.oauth2session.token.get("scope", [])
    granted = set(raw.split() if isinstance(raw, str) else raw)
    if not creds.refresh_token or not set(scopes).issubset(granted):
        raise SystemExit("Incomplete consent. Select fewer services and try again.")
    claims = id_token.verify_oauth2_token(creds.id_token, Request(), config["client_id"])
    if not claims.get("email_verified"):
        raise SystemExit("An account with verified email is required.")
    profile = dict(email=claims["email"], sub=claims["sub"], services=services,
                   client_id=config["client_id"])
    if current and (attributes(profile) != attributes(current) or
                    set(services) != set(current["services"])):
        raise SystemExit("Disconnect the existing account before changing accounts or services.")
    vault.create_item("LumenStep Google account", attributes(profile),
                      creds.refresh_token.encode(), replace=True)
    atomic(ROOT / "profile.json", profile)


def provider(profile):
    config = client()
    if profile["client_id"] != config["client_id"]:
        raise SystemExit("Google client changed. Reconnect your account.")
    item = next(iter(keyring().search_items(attributes(profile))), None)
    if item is None:
        raise SystemExit("No saved credentials. Reconnect your account.")
    creds = Credentials(None, refresh_token=item.get_secret().decode(), token_uri=TOKEN_URI,
                        client_id=config["client_id"], client_secret=config["client_secret"])
    return Google(Transport(creds), profile["email"], profile["services"])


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
        except Exception:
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
                state = "unknown"
                if isinstance(exc, Conflict):
                    state = "conflict"
                if isinstance(exc, HttpError) and 400 <= exc.resp.status < 500:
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
                self.status[service] = "Applied to Google"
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


def run(profile, offline):
    if not os.environ.get("WAYLAND_DISPLAY"):
        raise SystemExit("Start from a Wayland session.")
    if not offline and not shutil.which("zenity"):
        raise SystemExit("Zenity is required on the host to confirm Google changes.")
    google = None if offline else provider(profile)
    installed = os.getenv("LUMEN_INSTALLED") == "1"
    runtime = Path(os.environ["LUMEN_RUN"]) if installed else Path("/tmp")
    with tempfile.TemporaryDirectory(prefix="ga-" if installed else "lumen-accounts-", dir=runtime) as tmp:
        directory = Path(tmp)
        path = ROOT / "cache.sqlite"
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
                link.symlink_to(directory)
                def stop(*args):
                    sync.stop.set()
                    sync.wake.set()
                signal.signal(signal.SIGTERM, stop)
                def monitor():
                    while not sync.stop.wait(2):
                        if not runtime.is_dir() or os.getppid() != parent:
                            stop()
                parent = os.getppid()
                threading.Thread(target=monitor, daemon=True).start()
                try:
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


def choose(profile):
    """Keep setup and confirmation outside the desktop's trust boundary."""
    common = ["zenity", "--list", "--title=LumenStep Online Accounts", "--width=450", "--height=330"]
    if not profile:
        result = subprocess.run(common + ["--checklist", "--column=Use", "--column=Service",
            "--text=Choose services. LumenStep reads and caches data locally and submits approved edits to Google. Review https://lumenstep.org/privacy/ before signing in.",
            "--separator=,", "FALSE", "mail",
            "FALSE", "calendar", "FALSE", "contacts"], text=True, stdout=subprocess.PIPE)
        if result.returncode or not result.stdout.strip():
            return None
        connect(sorted(result.stdout.strip().split(",")), None)
        profile = json.loads((ROOT / "profile.json").read_text())
    options = {"Start Google sync": "run", "Use cached data offline": "offline",
               "Renew Google consent": "connect", "Disconnect and erase local data": "disconnect"}
    result = subprocess.run(common + ["--column=Google", *options], text=True, stdout=subprocess.PIPE)
    if result.returncode or result.stdout.strip() not in options:
        return None
    action = options[result.stdout.strip()]
    if action == "disconnect":
        answer = subprocess.run(["zenity", "--question", "--title=Disconnect Google",
            "--text=Remove the saved login, cached data and all queued changes from this computer?",
            "--ok-label=Erase local data", "--default-cancel"])
        if answer.returncode:
            return None
    return argparse.Namespace(cmd="run" if action == "offline" else action,
                              offline=action == "offline", services=profile["services"])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="cmd")
    commands.add_parser("connect").add_argument("services", choices=list(SCOPES), nargs="+")
    commands.add_parser("run").add_argument("--offline", action="store_true")
    commands.add_parser("status")
    commands.add_parser("inspect").add_argument("id", type=int)
    commands.add_parser("discard").add_argument("id", type=int)
    commands.add_parser("disconnect").add_argument("--erase-local-data", action="store_true", required=True)
    args = parser.parse_args()
    os.umask(0o077)
    ROOT.mkdir(parents=True, exist_ok=True, mode=0o700)
    info = ROOT.lstat()
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
        raise SystemExit("Account directory must be private.")
    lock = (ROOT / "lock").open("a")
    if args.cmd not in ("status", "inspect"):
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise SystemExit("Close the existing Online Accounts session first.")
    path = ROOT / "profile.json"
    profile = json.loads(path.read_text()) if path.exists() else None
    if args.cmd is None:
        args = choose(profile)
        if not args:
            return
        profile = json.loads(path.read_text())
    if args.cmd == "connect":
        connect(sorted(set(args.services)), profile)
        return
    if not profile:
        raise SystemExit("Connect a Google account first.")
    if args.cmd == "run":
        return run(profile, args.offline)
    if args.cmd == "disconnect":
        for item in keyring().search_items(attributes(profile)):
            item.delete()
        for name in ("cache.sqlite", "cache.sqlite-journal", "profile.json", "profile.tmp"):
            (ROOT / name).unlink(missing_ok=True)
        return
    db = database(ROOT / "cache.sqlite")
    if args.cmd == "inspect":
        job = db.execute("SELECT * FROM outbox WHERE id=?", (args.id,)).fetchone()
        if not job:
            raise SystemExit("No such outbox entry.")
        print(job["service"], job["action"], job["state"])
        print(json.dumps(json.loads(job["payload"]), indent=2))
    elif args.cmd == "discard":
        with db:
            db.execute("DELETE FROM outbox WHERE id=?", (args.id,))
    else:
        print(profile["email"], *profile["services"])
        for entry in db.execute("SELECT service,fetched FROM snapshots"):
            print(*entry)
        for entry in db.execute("SELECT id,service,action,state FROM outbox"):
            print(*entry)


if __name__ == "__main__":
    logging.disable(logging.CRITICAL)
    try:
        raise SystemExit(main())
    except Exception:
        raise SystemExit("Online Accounts failed. Check the client file, consent, keyring and network.") from None
