# SPDX-License-Identifier: GPL-2.0-or-later
"""Dedicated, opt-in Google Drive mounts managed by rclone."""
import configparser
import contextlib
import fcntl
import http.client
import json
import os
import subprocess
import tempfile
import time
from pathlib import Path

from profiles import ROOT, Notice, keyring, private, save


def attributes(key):
    return {"application": "org.lumenstep.Drive", "account": key}


def environment():
    # Never use a personal rclone config, remote, option or debugging environment.
    return {k: v for k, v in os.environ.items() if not k.startswith("RCLONE_")}


def check_identity(path, email):
    config = configparser.ConfigParser(interpolation=None)
    config.read(path)
    token = json.loads(config["lumen"]["token"])["access_token"]
    connection = http.client.HTTPSConnection("www.googleapis.com", timeout=12)
    try:
        connection.request("GET", "/drive/v3/about?fields=user(emailAddress)",
                           headers={"Authorization": "Bearer " + token})
        response = connection.getresponse()
        if response.status != 200:
            raise Notice("Drive could not confirm the signed-in account.")
        identity = json.loads(response.read(16384))["user"]["emailAddress"]
        if identity.casefold() != email.casefold():
            raise Notice("Sign in to Drive with the same Google account you selected in Settings.")
    finally:
        connection.close()


def authorize(key, email):
    # This is a separate, user-initiated Drive consent. rclone owns the transfer session.
    with tempfile.TemporaryDirectory(dir=os.environ["LUMEN_RUN"]) as work:
        path = Path(work) / "rclone.conf"
        try:
            subprocess.run(["/usr/bin/rclone", "--config", str(path), "config", "create",
                            "lumen", "drive", "scope", "drive", "config_is_local", "true"],
                           env=environment(), stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                           stderr=subprocess.DEVNULL, timeout=165, check=True)
            check_identity(path, email)
            keyring().create_item("LumenStep Drive", attributes(key), path.read_bytes(), replace=True)
        except Notice:
            raise
        except Exception:
            raise Notice("Drive sign-in was not completed. Check the browser and keyring.") from None


def forget(key):
    for item in keyring().search_items(attributes(key)):
        item.delete()


class Mounts:
    def __init__(self, runtime):
        # Session teardown recursively cleans LUMEN_RUN. A FUSE filesystem
        # must never be reachable below that tree, even during a crash.
        self.root = Path(os.environ["XDG_RUNTIME_DIR"]) / ("lumen-drive-" + runtime.name)
        private(self.root)
        self.manifest = runtime / "drive-mounts.json"
        self.active = {}
        self.published = None
        self.retry = {}
        self.errors = {}
        self.error_file = runtime / "drive-errors.json"
        self.last_errors = None

    def start(self, key):
        secret = next(iter(keyring().search_items(attributes(key))), None)
        if not secret:
            raise Notice("Reconnect Drive in Online Accounts.")
        directory = self.root / key
        private(directory)
        mount = directory / "files"
        private(mount)
        # rclone can recover dirty files on restart only with the same cache
        # and remote name. Never share one writable cache between logins.
        cache = ROOT / key / "transfers"
        private(cache)
        lock = (cache / "owner.lock").open("a")
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            lock.close()
            raise Notice("Drive is in use by another login.") from None
        config = directory / "rclone.conf"
        try:
            config.write_bytes(secret.get_secret())
            config.chmod(0o600)
            process = subprocess.Popen(
                ["/usr/bin/rclone", "--config", str(config), "mount", "lumen:", str(mount),
                 "--cache-dir", str(cache), "--vfs-cache-mode", "writes", "--vfs-write-back", "3s",
                 "--dir-cache-time", "1m", "--poll-interval", "30s", "--umask", "077",
                 "--drive-use-trash", "--drive-export-formats", "url",
                 "--timeout", "30s", "--contimeout", "10s"],
                pass_fds=(lock.fileno(),),
                env=environment(), stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        except Exception:
            config.unlink(missing_ok=True)
            lock.close()
            raise
        self.active[key] = (process, mount, config, lock)

    def update(self, desired):
        for key, (process, mount, config, lock) in list(self.active.items()):
            if key in desired and process.poll() is None:
                continue
            if process.poll() is None:
                process.terminate()
                try:
                    process.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait()
            elif key in desired:
                self.errors[key] = "Drive stopped. Check sign-in and the connection."
            if mount.is_mount():
                with contextlib.suppress(OSError, subprocess.TimeoutExpired):
                    subprocess.run(["/usr/bin/fusermount3", "-u", str(mount)], timeout=5,
                                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            with contextlib.suppress(OSError):
                mount.rmdir()
            config.unlink(missing_ok=True)
            lock.close()
            del self.active[key]
        for key in self.retry.keys() - desired.keys():
            del self.retry[key]
            self.errors.pop(key, None)
        for key in desired.keys() - self.active.keys():
            if time.monotonic() >= self.retry.get(key, 0):
                self.retry[key] = time.monotonic() + 90
                try:
                    self.start(key)
                    self.errors.pop(key, None)
                except Notice as exc:
                    self.errors[key] = str(exc)
                except Exception:
                    self.errors[key] = "Could not mount Drive. Check the keyring and FUSE."
        entries = {}
        for key, (_, mount, _, _) in self.active.items():
            if mount.is_mount():
                label = "Google Drive · " + desired[key]
                entries[label] = dict(path=str(mount), uri=mount.as_uri(), provider="rclone",
                                      status="Drive mounted · Saves upload in the background")
        if not self.manifest.parent.exists():
            return
        if self.errors != self.last_errors:
            save(self.error_file, self.errors)
            self.last_errors = dict(self.errors)
        if entries != self.published:
            save(self.manifest, entries)
            self.published = entries
