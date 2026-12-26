# SPDX-License-Identifier: GPL-2.0-or-later
"""Publish GVfs, rclone and attached-volume mount points to the native Files sidebar, without credentials."""
import json
import os
import re
from pathlib import Path
from gi.repository import Gio, GLib


def locations(mounts, fuse):
    result = {}
    for mount in mounts:
        root = mount.get_root()
        if not root.has_uri_scheme("google-drive"):
            continue
        path = root.get_path()
        if not path or Path(path).parent != fuse or not Path(path).name.startswith("google-drive:"):
            continue
        name = "Google Drive · " + mount.get_name()
        label = name
        index = 1
        while label in result:
            index += 1
            label = f"{name} ({index})"
        result[label] = dict(path=path, uri=root.get_uri())
    return result


# Names the Files sidebar already gives its own rows.
BUILT_IN = ("Home", "Documents", "Pictures", "Downloads", "File System", "Devices", "Mounts", "Network", "Connect to Server…", "Trash")


def image_file(device, sysfs=Path("/sys/block")):
    """The disk image behind a loop device or one of its partitions."""
    loop = re.fullmatch(r"/dev/(loop\d+)(?:p\d+)?", device or "")
    if not loop:
        return None
    try:
        return (sysfs / loop[1] / "loop/backing_file").read_text().rstrip("\n") or None
    except (OSError, UnicodeDecodeError):
        return None


NETWORK = ("smb", "sftp", "ftp", "ftps", "ftpis", "dav", "davs", "afp", "nfs")


def volumes(mounts, taken=(), fuse=None):
    """Attached volumes and network shares with a usable session FUSE path."""
    result = {}
    for mount in mounts:
        root = mount.get_root()
        path = root.get_path()
        if not path or path == "/" or mount.is_shadowed():
            continue
        network = next((s for s in NETWORK if root.has_uri_scheme(s)), None) if fuse else None
        if network:
            if Path(path).parent != fuse or not mount.can_unmount():
                continue
        elif not root.has_uri_scheme("file"):
            continue
        drive = None if network else mount.get_drive()
        device = drive.get_identifier("unix-device") if drive else None
        if network:
            action = "unmount"
        elif mount.can_eject():
            action = "eject"
        elif device and drive.can_stop():
            # A USB stick has no tray to open. Stopping it powers the port down.
            action = "stop"
        elif mount.can_unmount():
            action = "unmount"
        else:
            continue
        volume = None if network else mount.get_volume()
        image = image_file(volume.get_identifier("unix-device")) if volume else None
        name = mount.get_name() or Path(path).name
        label = name
        index = 1
        while label in result or label in taken or label in BUILT_IN:
            index += 1
            label = f"{name} ({index})"
        result[label] = dict(path=path, action=action, **({"device": device} if action == "stop" else {}),
                             **({"image": image} if image else {}),
                             **({"network": network} if network else {}))
    return result


class Drives:
    def __init__(self):
        self.monitor = Gio.VolumeMonitor.get()
        self.run = Path(os.environ["LUMEN_RUN"])
        self.fuse = Path(os.environ["XDG_RUNTIME_DIR"]) / "gvfs"
        self.last = {}
        for name in ("mount-added", "mount-changed", "mount-removed"):
            self.monitor.connect(name, self.update)
        self.update()
        # The FUSE path may become available after mount-added.
        GLib.timeout_add_seconds(5, self.update)

    def update(self, *_):
        mounts = self.monitor.get_mounts()
        current = locations(mounts, self.fuse)
        try:
            rclone = json.loads((self.run / "drive-mounts.json").read_text())
            if isinstance(rclone, dict):
                current.update(rclone)
        except (OSError, ValueError):
            pass
        self.publish("drives.json", current)
        self.publish("volumes.json", volumes(mounts, current, self.fuse))
        return True

    def publish(self, name, current):
        if current == self.last.get(name):
            return
        path = self.run / name
        temp = path.with_suffix(".tmp")
        temp.write_text(json.dumps(current))
        temp.replace(path)
        self.last[name] = current
