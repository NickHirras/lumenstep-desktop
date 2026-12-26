#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Per-user Online Accounts service for the isolated LumenStep desktop."""
import argparse
import fcntl
import json
import logging
import os
import shutil
import stat
import subprocess
from pathlib import Path

import secretstorage
from google.auth.transport.requests import Request
from google.oauth2 import id_token
from google.oauth2.credentials import Credentials
from google_auth_oauthlib.flow import InstalledAppFlow
from sync_service import Handler, Server, Sync, atomic, database, serve_account, submit

from provider import SCOPES, FORMS, Conflict, Google, Transport, validate

ROOT = Path.home() / ".local/share/lumenstep/online-accounts"
CONFIG = Path.home() / ".config/lumenstep/google-client.json"
TOKEN_URI = "https://oauth2.googleapis.com/token"
EMAIL = "https://www.googleapis.com/auth/userinfo.email"


def client():
    """The developer's own registration, with the scopes they chose for it.

    Never the one a release carries: that is LumenStep's, for Drive and nothing else (RELEASE.md), and
    asking Google for mail, calendar or contacts under it would be refused and counted against it.
    """
    path = CONFIG
    if not path.exists():
        raise SystemExit("No Google registration. See the Online Accounts setup guide.")
    info = path.lstat()
    if not stat.S_ISREG(info.st_mode):
        raise SystemExit("Expected a regular Google client file.")
    if info.st_uid != os.getuid() or info.st_mode & 0o077:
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


def run(profile, offline):
    if not os.environ.get("WAYLAND_DISPLAY"):
        raise SystemExit("Start from a Wayland session.")
    if not offline and not shutil.which("zenity"):
        raise SystemExit("Zenity is required on the host to confirm Google changes.")
    google = None if offline else provider(profile)
    return serve_account(profile, google, ROOT)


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
