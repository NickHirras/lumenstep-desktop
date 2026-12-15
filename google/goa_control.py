# SPDX-License-Identifier: GPL-2.0-or-later
"""Short-lived native panel commands and a per-login EDS worker."""
import fcntl
import json
import os
from pathlib import Path
import shutil
import socket
import subprocess
import sys
import time

from eds import AddressBook, Calendar, Conflict, E, Goa, Mail, digest, sources, validate
from gi.repository import Gio, GLib
from sync_service import serve_account

ROOT = Path.home() / ".local/share/lumenstep/online-accounts"
SERVICES = ("mail", "calendar", "contacts", "files")
EXTENSIONS = {"contacts": E.SOURCE_EXTENSION_ADDRESS_BOOK, "calendar": E.SOURCE_EXTENSION_CALENDAR}


class Notice(Exception):
    pass


def profiles():
    client = Goa.Client.new_sync(None)
    return {obj.get_account().props.id: obj for obj in client.get_accounts()
            if obj.get_account().props.provider_type == "google"}


def enabled(obj):
    return [s for s in SERVICES if not getattr(obj.get_account().props, s + "_disabled")
            and getattr(obj, "get_" + s)()]


def inventory(objects):
    registry = E.SourceRegistry.new_sync(None) if objects else None
    result = []
    for key, obj in objects.items():
        p = obj.get_account().props
        item = dict(id=key, email=p.presentation_identity, locked=p.is_locked,
                    attention=p.attention_needed, enabled=enabled(obj),
                    drive_backend=Path("/usr/share/gvfs/mounts/google.mount").is_file(),
                    disabled=[s for s in SERVICES if getattr(p, s + "_disabled")])
        for service, extension in EXTENSIONS.items():
            item[service] = [dict(id=src.get_uid(), name=src.get_display_name())
                             for src in sources(registry, key, extension)]
        result.append(item)
    return result


def set_enabled(obj, service, state):
    if service not in SERVICES or obj.get_account().props.is_locked:
        raise Notice("This setting is managed by your system.")
    proxy = obj.get_account()
    args = GLib.Variant("(ssv)", ("org.gnome.OnlineAccounts.Account",
                                  service.capitalize() + "Disabled", GLib.Variant("b", not state)))
    proxy.call_sync("org.freedesktop.DBus.Properties.Set", args, Gio.DBusCallFlags.NONE, 5000, None)


def mount_drive(obj):
    files = obj.get_files()
    if "files" not in enabled(obj) or not files.props.uri.startswith("google-drive://"):
        raise Notice("Google Drive is unavailable in this version of Online Accounts or GVfs.")
    root = Gio.File.new_for_uri(files.props.uri)
    loop = GLib.MainLoop()
    errors = []
    def done(file, result):
        try:
            file.mount_enclosing_volume_finish(result)
        except GLib.Error as exc:
            if not exc.matches(Gio.io_error_quark(), Gio.IOErrorEnum.ALREADY_MOUNTED):
                errors.append(exc)
        loop.quit()
    root.mount_enclosing_volume(Gio.MountMountFlags.NONE, None, None, done)
    GLib.timeout_add_seconds(30, loop.quit)
    loop.run()
    path = root.get_path()
    if errors or not path or not Path(path).is_dir():
        raise Notice("Drive could not mount. Check sign-in, gvfs-backends and gvfs-fuse.")
    return "Drive mounted. Select Google Drive in Files."


class Evolution:
    local_cache = True
    def __init__(self, obj, chosen, root):
        self.key = obj.get_account().props.id
        self.identity = obj.get_account().props.identity
        self.clients = {}
        self.root = root
        self.chosen = chosen

    def client(self, service):
        obj = profiles().get(self.key)
        if not obj or obj.get_account().props.identity != self.identity or service not in enabled(obj):
            raise Conflict()
        if service in EXTENSIONS:
            registry = E.SourceRegistry.new_sync(None)
            source = next((s for s in sources(registry, self.key, EXTENSIONS[service])
                           if s.get_uid() == self.chosen[service]), None)
            if not source:
                raise Conflict()
        if service not in self.clients:
            if service == "mail":
                self.clients[service] = Mail(obj, self.root / "camel")
            else:
                self.clients[service] = (Calendar if service == "calendar" else AddressBook)(source)
        return self.clients[service]

    def pull(self, service):
        return self.client(service).pull()

    def push(self, service, action, values, old):
        validate(service, action, values, old)
        return self.client(service).push(action, values, old)


def state(link):
    try:
        key = json.loads((link / "account.json").read_text())["id"]
    except (OSError, KeyError, ValueError):
        return "", ""
    status = []
    for name in SERVICES[:3]:
        path = link / (name + ".json")
        if path.exists():
            data = json.loads(path.read_text())
            status.append(f'{name.capitalize()} · {data["status"]} · {data["fetched"]}')
    return key, "\n".join(status)


def worker(obj, chosen, link):
    p = obj.get_account().props
    ROOT.mkdir(parents=True, exist_ok=True, mode=0o700)
    info = ROOT.lstat()
    if ROOT.is_symlink() or info.st_uid != os.getuid() or info.st_mode & 0o077:
        raise Notice("Account directory must be private.")
    mask = enabled(obj)
    services = [s for s in mask if s == "mail" or chosen.get(s)]
    if not services:
        raise Notice("Enable Mail or select a calendar or address book first.")
    account = ROOT / "goa" / digest(p.id + "\0" + p.identity)
    # Never apply a queued edit to a different selected calendar/address book.
    cache = account / digest(json.dumps([sorted(services), chosen], sort_keys=True))
    cache.mkdir(parents=True, exist_ok=True, mode=0o700)
    profile = dict(id=p.id, email=p.presentation_identity, services=services)
    def alive():
        try:
            if not link.is_symlink():
                return False
            current = profiles().get(p.id)
            return bool(current and current.get_account().props.identity == p.identity and enabled(current) == mask)
        except Exception:
            return False
    with (ROOT / "lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        return serve_account(profile, Evolution(obj, chosen, cache), cache, alive)


def command(args):
    link = Path(os.environ["LUMEN_RUN"]) / "online-accounts"
    objects = profiles()
    action = args[0]
    key, status = state(link)
    note = ""
    if action == "stop":
        if key:
            link.unlink(missing_ok=True)
            note = "Stopping sync. Close the apps to clear their views."
    elif action == "refresh":
        with socket.socket(socket.AF_UNIX) as connection:
            connection.settimeout(3)
            connection.connect(str(link / "accounts.sock"))
            service = next(s for s in SERVICES[:3] if (link / (s + ".json")).exists())
            connection.sendall((json.dumps(dict(service=service, action="sync")) + "\n").encode())
            if connection.recv(3) != b"OK\n":
                raise Notice("Refresh failed.")
        note = "Refresh requested."
    elif action != "list":
        obj = objects[args[1]]
        if action == "mount":
            note = mount_drive(obj)
        elif action == "toggle":
            set_enabled(obj, args[2], args[3] == "on")
            objects = profiles()
        elif action == "remove":
            if key:
                raise Notice("Stop synchronization before removing an account.")
            p = obj.get_account().props
            cache = ROOT / "goa" / digest(p.id + "\0" + p.identity)
            ROOT.mkdir(mode=0o700, parents=True, exist_ok=True)
            with (ROOT / "lock").open("a") as lock:
                try:
                    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                except BlockingIOError:
                    raise Notice("Wait for synchronization to finish stopping.")
                obj.get_account().call_remove_sync(None)
                if cache.exists():
                    shutil.rmtree(cache)
            objects = profiles()
        elif action == "run":
            return worker(obj, dict(calendar=args[2], contacts=args[3]), link)
        elif action == "start":
            if key:
                raise Notice("Stop the active account first.")
            child = subprocess.Popen([sys.executable, "-B", "-E", "-s", __file__, "run", *args[1:]],
                                     stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                     stderr=subprocess.DEVNULL, start_new_session=True)
            for _ in range(80):
                if state(link)[0] == args[1]:
                    break
                if child.poll() is not None:
                    raise Notice("Select an enabled service and stop any other account session.")
                time.sleep(.1)
            else:
                child.terminate()
                raise Notice("The service did not start.")
            note = "Open or restart Mail, Contacts and Calendar to use this account."
        else:
            raise ValueError()
    key, status = state(link)
    return dict(accounts=inventory(objects), active=key, status=status, note=note)


if __name__ == "__main__":
    os.umask(0o077)
    if os.getenv("LUMEN_INSTALLED") != "1":
        raise SystemExit("Online Accounts requires an installed session.")
    try:
        result = command(sys.argv[1:])
        if result:
            print(json.dumps(result))
    except Notice as exc:
        print(json.dumps({"error": str(exc)}))
    except Exception:
        print(json.dumps({"error": "Check Online Accounts, Evolution services and your connection."}))
        sys.exit(1)
