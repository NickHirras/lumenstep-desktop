# SPDX-License-Identifier: GPL-2.0-or-later
"""Publish GVfs and rclone mount points to the native Files sidebar, without credentials."""
import json
import os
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


class Drives:
    def __init__(self):
        self.monitor = Gio.VolumeMonitor.get()
        self.path = Path(os.environ["LUMEN_RUN"]) / "drives.json"
        self.fuse = Path(os.environ["XDG_RUNTIME_DIR"]) / "gvfs"
        self.last = None
        for name in ("mount-added", "mount-changed", "mount-removed"):
            self.monitor.connect(name, self.update)
        self.update()
        # The FUSE path may become available after mount-added.
        GLib.timeout_add_seconds(5, self.update)

    def update(self, *_):
        current = locations(self.monitor.get_mounts(), self.fuse)
        try:
            mounts = json.loads((self.path.parent / "drive-mounts.json").read_text())
            if isinstance(mounts, dict):
                current.update(mounts)
        except (OSError, ValueError):
            pass
        if current != self.last:
            temp = self.path.with_suffix(".tmp")
            temp.write_text(json.dumps(current))
            temp.replace(self.path)
            self.last = current
        return True
