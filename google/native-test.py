# SPDX-License-Identifier: GPL-2.0-or-later
"""Activate each app's actual exported menu on a private Wayland seat."""
import os
import subprocess
import time
from pathlib import Path
from gi.repository import Gio, GLib

bus = Gio.bus_get_sync(Gio.BusType.SESSION)
active = Path(os.environ["XDG_RUNTIME_DIR"]) / "lumen-active"


def find_item(node, label):
    number, properties, children = node
    if properties.get("label") == label:
        return number
    for child in children:
        match = find_item(child, label)
        if match is not None:
            return match


def activate(app, label):
    for _ in range(100):
        time.sleep(0.1)
        if not active.exists():
            continue
        parts = active.read_bytes().decode().split("\0")
        if len(parts) < 5 or parts[1:3] != [app, "DBusMenu"]:
            continue
        dest, path = parts[3:5]
        def call(method, args):
            return bus.call_sync(dest, path, "com.canonical.dbusmenu", method, args,
                                 None, Gio.DBusCallFlags.NONE, 3000, None)
        tree = call("GetLayout", GLib.Variant("(iias)", (0, -1, []))).unpack()[1]
        item = find_item(tree, label)
        if item is not None:
            call("Event", GLib.Variant("(isvu)", (item, "clicked", GLib.Variant("i", 0), 0)))
            return
    raise AssertionError((label, active.read_bytes() if active.exists() else None))


for folder, app, title in [("calendar", "SimpleAgenda", "Google Calendar"),
                           ("contacts", "AddressManager", "Google Contacts"),
                           ("gnumail", "GNUMail", "Gmail Inbox and Sent")]:
    process = subprocess.Popen(["bash", folder + "/start"])
    activate(app, title)
    for _ in range(50):
        time.sleep(.1)
        windows = subprocess.check_output(["wlrctl", "toplevel", "list"], text=True)
        if title + " — test@example.invalid" in windows:
            print("Verified", title, flush=True)
            break
    else:
        raise AssertionError(windows)
    process.terminate()
    process.wait(timeout=5)

panel = subprocess.Popen(["build/online/LumenAccounts.app/LumenAccounts",
                          "-GSBackend", "libgnustep-wayland", "-GSTheme", "/work/build/Lumen.theme",
                          "-GSSuppressAppIcon", "YES"],
                         env=dict(os.environ, LUMEN_INSTALLED="1", LUMEN_RUN=os.environ["XDG_RUNTIME_DIR"]))
try:
    for _ in range(60):
        time.sleep(.1)
        windows = subprocess.check_output(["wlrctl", "toplevel", "list"], text=True)
        if "System Settings — Online Accounts" in windows:
            time.sleep(1)
            assert panel.poll() is None
            print("Verified Online Accounts", flush=True)
            break
    else:
        raise AssertionError(windows)
finally:
    panel.terminate()
    panel.wait(timeout=5)
