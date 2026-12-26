# SPDX-License-Identifier: GPL-2.0-or-later
"""Dedicated, opt-in Google Drive mounts managed by rclone."""
import configparser
import contextlib
import fcntl
import http.client
import json
import os
import re
import stat
import subprocess
import sys
import tempfile
import time
from pathlib import Path

from profiles import ROOT, Notice, keyring, private, save


# What the person reads says what it means for them and what to do next. Why it
# happened, in the words of the parts that do the work, goes to the log. The
# first five are shown under the page, which has two lines for them.
DIFFERENT = "That was a different Google account. Turn on Drive again and choose {email}."
UNCONFIRMED = "Google didn't say which account that was. Turn on Drive to try again."
UNFINISHED = "The Google page wasn't finished. Turn on Drive to try again."
UNSAVED = "Drive couldn't be turned on. Check that you're online, then turn on Drive again."
NOT_SET_UP = "Drive isn't set up correctly on this computer. Mail, calendar and contacts still work."
SIGN_IN_AGAIN = "Drive needs you to sign in again. Turn Drive off, then on."
ELSEWHERE = "Drive is open in another session of this account on this computer. Log out there to use it here."
STOPPED = "Drive stopped and is trying again. If this stays, check that you're online, or turn Drive off, then on."
NOT_OPENED = "Drive couldn't open and is trying again. If this stays, turn Drive off, then on."
READY = "Drive is in Files · Changes upload on their own"
# How long the browser sign-in may take, in seconds: time to sign in, read Google's page and decide.
# When it is up nothing listens for Google's answer any more, and the browser of a person who then
# presses Continue is sent to an address that cannot be reached. The page in Settings waits this
# long when the browser was closed or Google refused, which rclone is never told.
SIGN_IN_LIMIT = 300


def log(reason, error=None):
    # Never log server replies, request data, identities, tokens or exception text.
    line = " ".join(["Online Accounts drive", reason, *([type(error).__name__] if error else [])])
    # A Drive that cannot open is tried again every minute and a half. Say why once, not each time.
    if line != log.last:
        log.last = line
        print(line, file=sys.stderr, flush=True)


log.last = None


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
            log("identity check answered %s" % response.status)
            raise Notice(UNCONFIRMED)
        identity = json.loads(response.read(16384))["user"]["emailAddress"]
        if identity.casefold() != email.casefold():
            log("signed in as another account")
            raise Notice(DIFFERENT.format(email=email))
    finally:
        connection.close()


PACKAGED_CLIENT = Path("/usr/lib/lumenstep/google/google-client.json")


def configure_client(path):
    # Only use a Desktop registration. rclone supplies the authorization
    # endpoints and owns the loopback callback. Never pass credentials in argv.
    local = Path.home() / ".config/lumenstep/google-client.json"
    for candidate in (local, PACKAGED_CLIENT):
        try:
            fd = os.open(candidate, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        except FileNotFoundError:
            continue
        with os.fdopen(fd, "rb") as stream:
            info = os.fstat(stream.fileno())
            if (not stat.S_ISREG(info.st_mode) or info.st_size > 16384
                    or (candidate == local and (info.st_uid != os.getuid() or info.st_mode & 0o077))):
                raise ValueError()
            client = json.loads(stream.read(16385))["installed"]
        ident, secret = client["client_id"], client["client_secret"]
        if (not re.fullmatch(r"[A-Za-z0-9_-]{1,256}\.apps\.googleusercontent\.com", ident)
                or not re.fullmatch(r"[A-Za-z0-9_-]{16,256}", secret)):
            raise ValueError()
        with os.fdopen(os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "w") as config:
            config.write(f"[lumen]\ntype = drive\nclient_id = {ident}\nclient_secret = {secret}\n")
        return True
    return False


def authorize(key, email):
    # This is a separate, user-initiated Drive consent. rclone owns the transfer session.
    with tempfile.TemporaryDirectory(dir=os.environ["LUMEN_RUN"]) as work:
        path = Path(work) / "rclone.conf"
        try:
            registered = configure_client(path)
        except (KeyError, ValueError, TypeError, OSError, RecursionError) as error:
            log("client registration file unusable: check google-client.json and its permissions", error)
            raise Notice(NOT_SET_UP) from None
        action = ["update", "lumen"] if registered else ["create", "lumen", "drive"]
        try:
            subprocess.run(["/usr/bin/rclone", "--config", str(path), "config", *action,
                            "scope", "drive", "config_is_local", "true"],
                           env=environment(), stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                           stderr=subprocess.DEVNULL, timeout=SIGN_IN_LIMIT, check=True)
        except OSError as error:
            log("could not run rclone", error)
            raise Notice(NOT_SET_UP) from None
        except Exception as error:
            # Closed, refused, left too long, or no browser to show it in: the page was not finished.
            log("rclone config did not finish the browser sign-in", error)
            raise Notice(UNFINISHED) from None
        try:
            check_identity(path, email)
            keyring().create_item("LumenStep Drive", attributes(key), path.read_bytes(), replace=True)
        except Notice:
            raise
        except Exception as error:
            log("identity check or keyring item failed after the browser sign-in", error)
            raise Notice(UNSAVED) from None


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
            log("no rclone configuration in the keyring")
            raise Notice(SIGN_IN_AGAIN)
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
            log("transfer cache locked by another login")
            raise Notice(ELSEWHERE) from None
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
                log("rclone mount exited with status %s" % process.returncode)
                self.errors[key] = STOPPED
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
                except Exception as error:
                    log("could not start rclone mount: check the keyring, rclone and FUSE", error)
                    self.errors[key] = NOT_OPENED
        entries = {}
        for key, (_, mount, _, _) in self.active.items():
            if mount.is_mount():
                label = "Google Drive · " + desired[key]
                entries[label] = dict(path=str(mount), uri=mount.as_uri(), provider="rclone",
                                      status=READY)
        if not self.manifest.parent.exists():
            return
        if self.errors != self.last_errors:
            save(self.error_file, self.errors)
            self.last_errors = dict(self.errors)
        if entries != self.published:
            save(self.manifest, entries)
            self.published = entries
