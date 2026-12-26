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
from datetime import datetime, timedelta, timezone
from pathlib import Path

import sign_in
from profiles import ROOT, Aside, Notice, keyring, private, save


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
# The person pressed Cancel on Google's page. Nothing went wrong, so this is not said as an error.
CANCELLED = "Drive wasn't turned on."
# How long the browser sign-in may take, in seconds: time to sign in, read Google's page and decide.
# The page in Settings waits this long when the browser was closed or Google refused, which nobody
# on this computer is ever told. With a registration of LumenStep's own, a person who presses
# Continue after that still gets a page of ours (sign_in.AFTER). Without one, rclone listens and
# their browser is then sent to an address that cannot be reached.
SIGN_IN_LIMIT = 300
SCOPE = "https://www.googleapis.com/auth/drive"
# What the browser shows when the sign-in is LumenStep's own: what happened, then what to do.
PAGES = sign_in.Pages(
    done=("Drive is on.", "You can close this page."),
    declined=("Drive wasn't turned on.", "You can close this page."),
    failed=("Drive wasn't turned on.", "Go back to Settings to see what to do."),
    late=("Drive wasn't turned on.", "Turn on Drive in Settings to try again."),
    again=("This page only opens once.", "To start again, go to Settings and turn Drive off, then on."))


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


def check_identity(token, email):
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


def clients():
    return Path.home() / ".config/lumenstep/google-client.json", PACKAGED_CLIENT


def registered():
    """Whether this computer has a registration of LumenStep's own with Google, usable or not."""
    return any(os.path.lexists(candidate) for candidate in clients())


def registration():
    """LumenStep's own Desktop registration as (id, secret): the person's file, then the packaged one.

    Nothing when there is neither. Then rclone signs in, with the registration it shares with everyone.
    """
    local = clients()[0]
    for candidate in clients():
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
        return ident, secret
    return None


def remote(client, granted):
    """What rclone needs to open this Drive, in the form it writes itself. It goes to the keyring and nowhere else."""
    expiry = datetime.now(timezone.utc) + timedelta(seconds=granted["expires_in"])
    token = json.dumps(dict(access_token=granted["access_token"], token_type="Bearer",
                            refresh_token=granted["refresh_token"], expiry=expiry.isoformat()))
    return (f"[lumen]\ntype = drive\nclient_id = {client[0]}\nclient_secret = {client[1]}\n"
            f"scope = drive\ntoken = {token}\n").encode()


def ours(client, key, email):
    """Sign in with LumenStep's own registration. The browser's last page is ours, and rclone only opens Drive."""
    saving = False
    try:
        # A token that lasts, asked for plainly, on the account the person already chose.
        with sign_in.Browser(client[0], SCOPE, PAGES, access_type="offline", prompt="consent", login_hint=email) as asked:
            granted = sign_in.exchange(asked, client[1], asked.wait(SIGN_IN_LIMIT))
            # Before anything is saved: a code for any other account turns nothing on, whoever sent it.
            check_identity(granted["access_token"], email)
            saving = True
            keyring().create_item("LumenStep Drive", attributes(key), remote(client, granted), replace=True)
            asked.done()
    except sign_in.Stopped:
        # Turned off again in the moment it was being saved: nothing of it stays.
        if saving:
            forget(key)
        raise
    except Notice:
        raise
    except sign_in.Declined:
        log("the person did not allow Drive on Google's page")
        raise Aside(CANCELLED) from None
    except sign_in.Late:
        # Said apart, because a browser that runs as another account can never answer.
        log("no answer came from the browser sign-in in time, and what another account's programs sent was refused"
            if asked.strangers else "no answer came from the browser sign-in in time")
        raise Notice(UNFINISHED) from None
    except sign_in.NoBrowser as error:
        log("could not open a browser: check xdg-open", error)
        raise Notice(NOT_SET_UP) from None
    except Exception as error:
        log("token exchange, identity check or keyring item failed after the browser sign-in", error)
        raise Notice(UNSAVED) from None


def shared(key, email):
    """Sign in through rclone with its shared registration. rclone owns the browser part and its last page."""
    with tempfile.TemporaryDirectory(dir=os.environ["LUMEN_RUN"]) as work:
        path = Path(work) / "rclone.conf"
        try:
            subprocess.run(["/usr/bin/rclone", "--config", str(path), "config", "create", "lumen", "drive",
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
            config = configparser.ConfigParser(interpolation=None)
            config.read(path)
            check_identity(json.loads(config["lumen"]["token"])["access_token"], email)
            keyring().create_item("LumenStep Drive", attributes(key), path.read_bytes(), replace=True)
        except Notice:
            raise
        except Exception as error:
            log("identity check or keyring item failed after the browser sign-in", error)
            raise Notice(UNSAVED) from None


def authorize(key, email):
    # This is a separate, user-initiated Drive consent. rclone owns the transfer session either way.
    try:
        client = registration()
    except (KeyError, ValueError, TypeError, OSError, RecursionError) as error:
        log("client registration file unusable: check google-client.json and its permissions", error)
        raise Notice(NOT_SET_UP) from None
    if client:
        ours(client, key, email)
    else:
        shared(key, email)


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
            # Owner-only from the moment it exists, whatever the umask and whatever was left there.
            with os.fdopen(os.open(config, os.O_WRONLY | os.O_CREAT | os.O_TRUNC | os.O_NOFOLLOW, 0o600), "wb") as out:
                os.fchmod(out.fileno(), 0o600)
                out.write(secret.get_secret())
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
