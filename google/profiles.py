# SPDX-License-Identifier: GPL-2.0-or-later
"""Installed account preferences. Credentials live only in GOA or Secret Service."""
import fcntl
import json
import os
import re
import sys
import tempfile
import uuid
from contextlib import contextmanager
from pathlib import Path

from eds import Goa, digest

ROOT = Path.home() / ".local/share/lumenstep/library"
SERVICES = ("mail", "contacts", "calendar", "files")


class Notice(Exception):
    """Safe to display to the user."""


class Aside(Notice):
    """What the person chose not to do. Said plainly, not as something that went wrong."""


def private(path):
    path.mkdir(mode=0o700, parents=True, exist_ok=True)
    info = path.lstat()
    if path.is_symlink() or info.st_uid != os.getuid() or info.st_mode & 0o077:
        raise Notice("Online Accounts needs a private directory.")


def save(path, data):
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as tmp:
        tmp.write(json.dumps(data).encode())
        tmp.flush()
        os.fsync(tmp.fileno())
    os.replace(tmp.name, path)


def settings():
    try:
        return json.loads((ROOT / "accounts.json").read_bytes())
    except FileNotFoundError:
        return {"servers": {}, "disabled": {}}


@contextmanager
def locked():
    with (ROOT / "control.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        yield


def accounts(config):
    from drive_mount import registered
    result = {}
    try:
        objects = Goa.Client.new_sync(None).get_accounts()
    except Exception as error:
        if not config["servers"]:
            # Why, for the session log. Never the exception's text.
            print("Online Accounts list could not reach GNOME Online Accounts", type(error).__name__,
                  file=sys.stderr, flush=True)
            raise Notice("Your accounts couldn't be read. Try again in a moment.") from error
        objects = []
    for obj in objects:
        p = obj.get_account().props
        if p.provider_type not in ("google", "webdav", "owncloud", "nextcloud"):
            continue
        google = p.provider_type == "google"
        key = digest(json.dumps([p.provider_type, p.id, p.identity]))
        supported = []
        for name in SERVICES:
            if not google and name not in ("calendar", "contacts"):
                continue
            if google and name == "files":
                # Drive is offered where LumenStep has a registration of its own with Google to sign in
                # with. Without one, only a Drive that is already on is: it works, and can be turned off.
                if registered() or key in config.get("drives", {}):
                    supported.append(name)
                continue
            if getattr(p, name + "_disabled", False):
                continue
            if getattr(obj, "get_" + name)():
                supported.append(name)
        result[key] = (dict(id=key, email=p.presentation_identity, provider="Google" if google else "WebDAV",
                            available=supported, attention=p.attention_needed), obj)
    for key, server in config["servers"].items():
        result[key] = (dict(id=key, email=server["email"], provider=server["protocol"].upper(),
                            available=["mail"], attention=False), None)
    for key, (item, obj) in result.items():
        disabled = config["disabled"].get(key, [])
        item["enabled"] = [s for s in item["available"] if s not in disabled]
        if "files" in item["enabled"] and key not in config.get("drives", {}):
            item["enabled"].remove("files")
        item["status"] = ("Sign in again" if item["attention"] else
                          "Connected" if item["enabled"] else "Off in LumenStep")
    return result


def keyring():
    import secretstorage
    collection = secretstorage.get_default_collection(secretstorage.dbus_init())
    if collection.is_locked() and collection.unlock():
        raise Notice("Your saved passwords are locked. Unlock them with your password to continue.")
    return collection


def attributes(key):
    return {"application": "org.lumenstep.Mail", "account": key}


def password(key):
    item = next(iter(keyring().search_items(attributes(key))), None)
    if not item:
        raise Notice("The password is not among your saved passwords.")
    return item.get_secret().decode()


def server_preferences(req):
    data = {k: req[k].strip() for k in ("email", "username", "protocol", "host", "smtp_host")}
    if not data["username"]:
        data["username"] = data["email"]
    if (data["protocol"] not in ("imap", "pop") or not req["password"] or
            not re.fullmatch(r"[^@\s<>]+@[^@\s<>]+", data["email"]) or
            any(re.search(r"[\x00-\x1f]", v) for v in [*data.values(), req["password"]])):
        raise Notice("Check your email address, user name and password.")
    for prefix in ("", "smtp_"):
        if not re.fullmatch(r"[a-zA-Z0-9.-]{1,253}", data[prefix + "host"]):
            raise Notice("Enter a server name without a URL or port.")
        number = int(req[prefix + "port"])
        if not 1 <= number <= 65535:
            raise Notice("Check both server ports.")
        data[prefix + "port"] = number
    return data


def control(req):
    private(ROOT)
    with locked():
        config = settings()
        found = accounts(config)
        op = req["op"]
        if op == "add":
            server = server_preferences(req)
            if server in config["servers"].values():
                raise Notice("This server is already configured.")
            # Authenticate the incoming server before persisting credentials.
            from mailbox_service import Mailbox
            with tempfile.TemporaryDirectory(dir=ROOT) as work:
                try:
                    mailbox = Mailbox(dict(server, password=lambda: req["password"]), work)
                    folders = mailbox.folders()
                    if server["protocol"] == "pop":
                        response = mailbox.request(folders[0]["id"], dict(op="list", offset=0, limit=1))
                        if "error" in response:
                            raise ValueError()
                    mailbox.close()
                except Exception as error:
                    raise Notice("Check the incoming server, port, user name and password.") from error
            key = uuid.uuid4().hex
            keyring().create_item("LumenStep Mail", attributes(key), req["password"].encode(), replace=False)
            config["servers"][key] = server
        elif op in ("toggle", "remove"):
            key = req["id"]
            item, obj = found[key]
            if op == "remove":
                if obj:
                    # Only disconnect in this desktop. Never remove another app's GOA credentials.
                    config["disabled"][key] = list(SERVICES)
                else:
                    for secret in keyring().search_items(attributes(key)):
                        secret.delete()
                    del config["servers"][key]
                    config["disabled"].pop(key, None)
            else:
                name = req["service"]
                if name not in item["available"] or not isinstance(req["enabled"], bool):
                    raise Notice("This service is unavailable.")
                disabled = set(config["disabled"].get(key, []))
                (disabled.discard if req["enabled"] else disabled.add)(name)
                config["disabled"][key] = sorted(disabled)
            if op == "remove" or req.get("service") == "files":
                from drive_mount import authorize, forget, log
                if op == "toggle" and req["enabled"]:
                    authorize(key, item["email"])
                    config.setdefault("drives", {})[key] = item["email"]
                elif item["provider"] == "Google":
                    # Whether or not this Drive is on record, or offered: a sign-in that was cut short after
                    # its last step can have saved a token for a Drive that was never recorded.
                    on_record = config.get("drives", {}).pop(key, None) is not None
                    try:
                        forget(key)
                    except Exception as error:
                        # Only a Drive that was on is known to have a token. An account without one is
                        # still turned off or disconnected when the saved passwords cannot be asked.
                        if on_record:
                            raise
                        log("could not look for a token that an unfinished sign-in may have left", error)
        elif op != "list":
            raise Notice("Unknown account command.")
        if op != "list":
            save(ROOT / "accounts.json", config)
            found = accounts(config)
        manifest = Path(os.environ["LUMEN_RUN"]) / "drive-mounts.json"
        mounted = json.loads(manifest.read_bytes()) if manifest.exists() else {}
        errors = manifest.with_name("drive-errors.json")
        failures = json.loads(errors.read_bytes()) if errors.exists() else {}
        # Drive speaks for itself, under its own switch: the account's line stays about the account.
        for key, (item, _) in found.items():
            if "files" in item["enabled"] and not item["attention"]:
                mount = mounted.get("Google Drive · " + item["email"])
                item["drive"] = (dict(status=failures[key], attention=True) if key in failures else
                                 dict(status=mount.get("status", "Drive is in Files") if mount else "Getting Drive ready…",
                                      attention=False))
        return {"accounts": [item for item, _ in found.values()]}
