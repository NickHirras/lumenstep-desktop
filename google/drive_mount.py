# SPDX-License-Identifier: GPL-2.0-or-later
"""Dedicated, opt-in Google Drive mounts managed by rclone."""
import contextlib
import fcntl
import http.client
import json
import os
import re
import signal
import stat
import subprocess
import sys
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
FINISHING = "Drive is still finishing from your last login. It opens here in a moment."
STOPPED = "Drive stopped and is trying again. If this stays, check that you're online, or turn Drive off, then on."
NOT_OPENED = "Drive couldn't open and is trying again. If this stays, turn Drive off, then on."
READY = "Drive is in Files · Changes upload on their own"
# The person pressed Cancel on Google's page. Nothing went wrong, so this is not said as an error.
CANCELLED = "Drive wasn't turned on."
# How long the browser sign-in may take, in seconds: time to sign in, read Google's page and decide.
# The page in Settings waits this long when the browser was closed or Google refused, which nobody
# on this computer is ever told. A person who presses Continue after that still gets a page of ours
# (sign_in.AFTER).
SIGN_IN_LIMIT = 300
SCOPE = "https://www.googleapis.com/auth/drive"
# What the browser shows at the end of the sign-in: what happened, then what to do.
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
    """Whether this computer has a registration of LumenStep's own with Google, usable or not.

    Drive is offered only where it has one (profiles.accounts): the sign-in is LumenStep's, never rclone's.
    """
    return any(os.path.lexists(candidate) for candidate in clients())


def registration():
    """LumenStep's own Desktop registration as (id, secret): the person's file, then the packaged one.

    Nothing when there is neither.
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


def ask(client, key, email):
    """The person's own consent to Drive, asked in their browser. Its last page is ours, and rclone only opens Drive."""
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


def authorize(key, email):
    """Turn Drive on for this account: a separate sign-in that the person starts, with LumenStep's registration."""
    try:
        client = registration()
    except (KeyError, ValueError, TypeError, OSError, RecursionError) as error:
        log("client registration file unusable: check google-client.json and its permissions", error)
        raise Notice(NOT_SET_UP) from None
    if not client:
        # Not offered without one (profiles.accounts), so it went away in this very moment.
        log("no client registration: Drive is not offered on this computer")
        raise Notice(NOT_SET_UP)
    ask(client, key, email)


def forget(key):
    for item in keyring().search_items(attributes(key)):
        item.delete()


# How long the Drives of a session have to finish when it ends, all together, in seconds. What was not
# uploaded by then is kept and goes up the next time.
FINISH = 10
# How long an ended session's own account service is left to do that before the next login does it.
LEFT_ALONE = 20
PREFIX = "lumen-drive-"


def mount_points():
    """Every folder something is mounted on, from the kernel. A folder whose rclone is gone cannot be asked:
    the question itself fails, which Path.is_mount() calls no mount."""
    with open("/proc/self/mountinfo", encoding="utf-8", errors="surrogateescape") as table:
        return {re.sub(r"\\([0-7]{3})", lambda code: chr(int(code[1], 8)), line.split(" ")[4]) for line in table}


def detach(folders):
    """Let go of folders whose rclone is gone, all at once and also while a program still looks into one."""
    points, asked = mount_points(), []
    for folder in folders:
        if os.path.realpath(folder.parent) + "/" + folder.name in points:
            with contextlib.suppress(OSError):
                asked.append(subprocess.Popen(["/usr/bin/fusermount3", "-u", "-z", str(folder)],
                                              stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                              stderr=subprocess.DEVNULL))
    until = time.monotonic() + 5
    for process in asked:
        try:
            process.wait(max(0, until - time.monotonic()))
        except subprocess.TimeoutExpired:
            process.kill()


def clear(directory):
    """Remove one Drive's private folder, by name and never recursively: a FUSE mount could be below it."""
    with contextlib.suppress(OSError):
        (directory / "rclone.conf").unlink(missing_ok=True)
    for folder in (directory / "files", directory):
        with contextlib.suppress(OSError):
            folder.rmdir()


def running(root):
    """This account's rclones with a folder below root: pid, that folder, and whether an account service has it."""
    for entry in Path("/proc").glob("[0-9]*"):
        try:
            if entry.stat().st_uid != os.getuid():
                continue
            words = (entry / "cmdline").read_bytes().split(b"\0")
            if os.path.basename(words[0]) != b"rclone" or b"mount" not in words:
                continue
            folder = Path(os.fsdecode(words[words.index(b"lumen:") + 1]))
            if not folder.is_relative_to(root):
                continue
            parent = re.search(r"^PPid:\s*(\d+)$", (entry / "status").read_text(), re.M)[1]
            tended = b"hub.py" in (Path("/proc") / parent / "cmdline").read_bytes()
        except (OSError, ValueError, IndexError, TypeError):
            continue
        yield int(entry.name), folder, tended


class Mounts:
    def __init__(self, runtime):
        # Session teardown recursively cleans LUMEN_RUN. A FUSE filesystem
        # must never be reachable below that tree, even during a crash.
        self.root = Path(os.environ["XDG_RUNTIME_DIR"]) / (PREFIX + runtime.name)
        private(self.root)
        self.manifest = runtime / "drive-mounts.json"
        self.active = {}
        self.published = None
        self.retry = {}
        self.errors = {}
        self.error_file = runtime / "drive-errors.json"
        self.last_errors = None
        self.opened = set()
        # Whether an earlier login may have left something, since when, and which rclones were asked to end.
        self.leftovers, self.since, self.asked = True, {}, set()

    def sweep(self):
        """Clear what logins that have ended left behind, so their Drives can open here.

        A session's account service ends its own Drives. This is for one that was killed, or that comes from
        a version that could leave them running. A login that is still open keeps its runtime folder, and
        nothing of it is touched.
        """
        if not self.leftovers:
            return
        self.leftovers = False
        for root in self.root.parent.glob(PREFIX + "lumenstep.*"):
            if (root == self.root or root.is_symlink()
                    or os.path.lexists(self.root.parent / root.name.removeprefix(PREFIX))):
                continue
            waited = time.monotonic() - self.since.setdefault(root.name, time.monotonic())
            left = list(running(root))
            points = mount_points() if left else ()
            for pid, folder, tended in left:
                with contextlib.suppress(OSError):
                    if waited > LEFT_ALONE:
                        os.kill(pid, signal.SIGKILL)
                    # One that has left its folder is finishing already. A second signal would cut it short.
                    elif not tended and pid not in self.asked and str(folder) in points:
                        self.asked.add(pid)
                        os.kill(pid, signal.SIGTERM)
            if left:
                self.leftovers = True
                continue
            with contextlib.suppress(OSError):
                drives = [entry for entry in root.iterdir() if not entry.is_symlink()]
                detach([drive / "files" for drive in drives])
                for drive in drives:
                    clear(drive)
                root.rmdir()
                log("cleared what an ended session left")

    def start(self, key):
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
            if self.leftovers:
                # An ended session still has it. Look again the next time round.
                self.retry[key] = 0
                raise Notice(FINISHING) from None
            log("transfer cache locked by another login")
            # The person was told to log out there. Notice soon that they did.
            self.leftovers, self.retry[key] = True, time.monotonic() + 12
            raise Notice(ELSEWHERE) from None
        config = directory / "rclone.conf"
        try:
            secret = next(iter(keyring().search_items(attributes(key))), None)
            if not secret:
                log("no rclone configuration in the keyring")
                raise Notice(SIGN_IN_AGAIN)
            # Owner-only from the moment it exists, whatever the umask and whatever was left there.
            with os.fdopen(os.open(config, os.O_WRONLY | os.O_CREAT | os.O_TRUNC | os.O_NOFOLLOW, 0o600), "wb") as out:
                os.fchmod(out.fileno(), 0o600)
                out.write(secret.get_secret())
            process = subprocess.Popen(
                # The kernel ends rclone when this account service is gone, however it went. rclone itself
                # lives through the hangup that ends a session's programs.
                ["/usr/bin/setpriv", "--pdeathsig", "TERM", "--",
                 "/usr/bin/rclone", "--config", str(config), "mount", "lumen:", str(mount),
                 "--cache-dir", str(cache), "--vfs-cache-mode", "writes", "--vfs-write-back", "3s",
                 # Listings are kept for an hour, and Drive is asked every half minute what changed. The
                 # hour is how long what that question misses can stay on show: see "What shows when" in
                 # README.md before making it longer.
                 "--dir-cache-time", "1h", "--poll-interval", "30s", "--umask", "077",
                 "--drive-use-trash", "--drive-export-formats", "url",
                 "--timeout", "30s", "--contimeout", "10s"],
                pass_fds=(lock.fileno(),),
                env=environment(), stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        except Exception:
            config.unlink(missing_ok=True)
            lock.close()
            raise
        self.active[key] = (process, mount, config, lock)

    def close(self, keys):
        """End these Drives together, so that several take no longer than the slowest of them."""
        ending = {key: self.active.pop(key) for key in keys}
        points = mount_points()
        for key, (process, mount, _, _) in ending.items():
            # At shutdown rclone hears it from the system too. See sweep().
            finishing = key in self.opened and str(mount) not in points
            if process.poll() is None and not finishing:
                process.terminate()
        until = time.monotonic() + FINISH
        for process, *_ in ending.values():
            try:
                process.wait(timeout=max(0, until - time.monotonic()))
            except subprocess.TimeoutExpired:
                process.kill()
        for process, *_ in ending.values():
            with contextlib.suppress(subprocess.TimeoutExpired):
                process.wait(timeout=2)
        detach([mount for _, mount, _, _ in ending.values()])
        for key, (_, mount, _, lock) in ending.items():
            clear(mount.parent)
            lock.close()
            self.opened.discard(key)

    def finish(self):
        """The session is over: nothing of its Drives stays running, mounted or in the runtime folder."""
        self.update({})
        with contextlib.suppress(OSError):
            self.root.rmdir()

    def update(self, desired):
        ending = []
        for key, (process, *_) in self.active.items():
            if process.poll() is not None and key in desired:
                log("rclone mount exited with status %s" % process.returncode)
                self.errors[key] = STOPPED
            elif key in desired:
                continue
            ending.append(key)
        if ending:
            self.close(ending)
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
                self.opened.add(key)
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
