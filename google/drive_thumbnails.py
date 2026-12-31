# SPDX-License-Identifier: GPL-2.0-or-later
"""Read-only Google Drive API v3 thumbnail fetcher for Lumen Files.

Uses only the Python standard library. Reads rclone.conf strictly read-only,
keeps OAuth tokens strictly in memory, batches folder metadata with LRU+TTL
and singleflight coalescing, enforces HTTPS host/redirect/size guardrails,
and applies per-account circuit-breaker backoff on transient failures.
"""
import base64
from collections import OrderedDict
import configparser
import contextlib
from dataclasses import dataclass
from datetime import datetime, timezone
import http.client
import json
import os
from pathlib import Path
import re
import socket
import stat
import struct
import sys
import threading
import time
from urllib.parse import urlencode, urljoin, urlsplit, urlunsplit

API_HOST = "www.googleapis.com"
OAUTH_HOST = "oauth2.googleapis.com"
CONNECT_TIMEOUT = 4
READ_TIMEOUT = 8
MAX_THUMBNAIL_BYTES = 2 * 1024 * 1024
MAX_API_BYTES = 8 * 1024 * 1024
MAX_TOKEN_BYTES = 65536
MAX_FOLDER_PAGES = 5
PAGE_SIZE = 1000
FOLDER_CACHE_MAX = 256
FOLDER_CACHE_TTL = 300.0
FOLDER_REFRESH_MIN_INTERVAL = 10.0
MAX_REDIRECTS = 2
MAX_CONCURRENCY = 4
CONCURRENCY_WAIT_SECONDS = 3.0
TOKEN_REFRESH_MARGIN = 90.0
BACKOFF_STEPS = (30, 120, 300)
MAX_RETRY_AFTER = 600
MIN_RETRY_AFTER = 5
MAX_REL_PATH_BYTES = 4096
MAX_PATH_DEPTH = 64
DEFAULT_EDGE = 256
MIN_EDGE = 64
MAX_EDGE = 512

FOLDER_MIME = "application/vnd.google-apps.folder"
SHORTCUT_MIME = "application/vnd.google-apps.shortcut"
GOOGLE_APPS_PREFIX = "application/vnd.google-apps."
ALLOWED_HOST_SUFFIXES = ("googleusercontent.com", "googleapis.com", "google.com")
AUTH_HOST_EXACT = ("docs.google.com", "drive.google.com")
DRIVE_ID_RE = re.compile(r"^[A-Za-z0-9_.-]{1,256}$")
HOST_RE = re.compile(r"^[a-z0-9-]+(?:\.[a-z0-9-]+)+$")
LABEL_PREFIX = "Google Drive · "
REDIRECT_STATUSES = (301, 302, 303, 307, 308)
ACCOUNT_BACKOFF_REASONS = frozenset(
    ("offline", "timeout", "auth", "rate_limited", "server_error")
)
FILE_FIELDS = "nextPageToken,files(id,name,mimeType,modifiedTime,size,hasThumbnail,thumbnailLink)"

_LOG_LOCK = threading.Lock()
_LAST_LOG = None


def _log(reason, error=None):
    """Log fixed diagnostic words only; never tokens, URLs, filenames or replies."""
    global _LAST_LOG
    line = " ".join(
        ["Online Accounts drive", reason, *([type(error).__name__] if error else [])]
    )
    with _LOG_LOCK:
        if line != _LAST_LOG:
            _LAST_LOG = line
            print(line, file=sys.stderr, flush=True)


def _reset_log_state():
    global _LAST_LOG
    with _LOG_LOCK:
        _LAST_LOG = None


def _denied_error():
    try:
        from profiles import Notice
    except Exception:
        Notice = PermissionError
    return Notice("That action is unavailable.")


def _check_peer(connection):
    if connection is None:
        return True
    try:
        creds = connection.getsockopt(
            socket.SOL_SOCKET, socket.SO_PEERCRED, struct.calcsize("iII")
        )
        _, uid, _ = struct.unpack("iII", creds)
        return uid == os.getuid()
    except (OSError, AttributeError, struct.error):
        return False


def _default_is_metered():
    try:
        from gi.repository import Gio
        return bool(Gio.NetworkMonitor.get_default().get_network_metered())
    except Exception:
        return False


def _default_connect(host, port, timeout):
    return http.client.HTTPSConnection(host, port=port, timeout=timeout)


def _host_matches(host, suffix):
    return host == suffix or host.endswith("." + suffix)


def _validate_thumbnail_url(url):
    """Validate an HTTPS thumbnail URL against the strict Google host allowlist."""
    if not isinstance(url, str) or not url or len(url) > 8192:
        return None
    if any(ch in url for ch in ("\r", "\n", "\0")):
        return None
    try:
        parts = urlsplit(url)
        port = parts.port
    except ValueError:
        return None
    if parts.scheme.lower() != "https":
        return None
    if parts.username is not None or parts.password is not None:
        return None
    if port not in (None, 443):
        return None
    host = (parts.hostname or "").lower()
    if not host or not HOST_RE.fullmatch(host):
        return None
    if not any(_host_matches(host, suffix) for suffix in ALLOWED_HOST_SUFFIXES):
        return None
    return parts


def _normalize_thumbnail_url(url, max_edge=DEFAULT_EDGE):
    """Normalize trailing =sNNN sizing suffixes on googleusercontent.com links."""
    parts = _validate_thumbnail_url(url)
    if parts is None:
        return None
    edge = max(MIN_EDGE, min(MAX_EDGE, int(max_edge or DEFAULT_EDGE)))
    host = (parts.hostname or "").lower()
    path = parts.path or "/"
    if _host_matches(host, "googleusercontent.com"):
        path = re.sub(r"=s\d+$", f"=s{edge}", path)
    return urlunsplit(("https", host, path, parts.query, ""))


def _host_uses_auth_first(host):
    return _host_matches(host, "googleapis.com") or host in AUTH_HOST_EXACT


def _sniff_image_mime(data):
    """Return canonical image MIME type if bytes start with a supported image header."""
    if not data or len(data) < 16:
        return None
    if data.startswith(b"\x89PNG\r\n\x1a\n"):
        return "image/png"
    if data.startswith(b"\xff\xd8\xff"):
        return "image/jpeg"
    if data[:4] == b"RIFF" and data[8:12] == b"WEBP":
        return "image/webp"
    if data[:6] in (b"GIF87a", b"GIF89a"):
        return "image/gif"
    if data[:2] == b"BM":
        return "image/bmp"
    return None


def _kind_for_mime(mime_type):
    mime = (mime_type or "").lower()
    if mime.startswith("image/"):
        return "image"
    if mime.startswith("video/"):
        return "video"
    if mime.startswith("audio/"):
        return "audio"
    if (
        mime == "application/pdf"
        or mime.startswith(GOOGLE_APPS_PREFIX)
        or mime.startswith("text/")
    ):
        return "document"
    if any(
        token in mime
        for token in (
            "officedocument",
            "opendocument",
            "msword",
            "vnd.ms-excel",
            "vnd.ms-powerpoint",
            "epub+zip",
        )
    ):
        return "office"
    if mime.startswith("application/"):
        return "document"
    return "image"


def _parse_iso_epoch(raw):
    if not isinstance(raw, str) or not raw:
        return 0.0
    text = raw.strip()
    if text.endswith("Z"):
        text = text[:-1] + "+00:00"
    text = re.sub(r"(\.\d{6})\d+", r"\1", text)
    try:
        dt = datetime.fromisoformat(text)
    except ValueError:
        return 0.0
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=timezone.utc)
    return dt.timestamp()


def _parse_retry_after(header_value):
    if not header_value:
        return 0
    text = header_value.strip()
    if not text.isdigit():
        return 0
    return max(MIN_RETRY_AFTER, min(MAX_RETRY_AFTER, int(text)))


def _escape_drive_query(value):
    return value.replace("\\", "\\\\").replace("'", "\\'")


def _split_rel_path(rel_path, *, allow_empty=False):
    """Validate mount-relative POSIX path and return (folder_parts, filename)."""
    if not isinstance(rel_path, str):
        return None
    if any(ch in rel_path for ch in ("\0", "\r", "\n")):
        return None
    if len(rel_path.encode("utf-8", "surrogateescape")) > MAX_REL_PATH_BYTES:
        return None
    if rel_path == "":
        return ((), "") if allow_empty else None
    if rel_path.startswith("/") or rel_path.endswith("/"):
        return None
    parts = rel_path.split("/")
    if len(parts) > MAX_PATH_DEPTH:
        return None
    for part in parts:
        if not part or part in (".", ".."):
            return None
    if allow_empty:
        return tuple(parts), ""
    return tuple(parts[:-1]), parts[-1]


def _unavailable(reason, retry_after=30):
    return {
        "status": "unavailable",
        "reason": reason,
        "retryAfter": int(max(1, min(MAX_RETRY_AFTER, retry_after))),
    }


def _none(reason):
    return {"status": "none", "reason": reason}


def _read_bounded(response, max_bytes):
    """Read HTTP response in chunks, failing immediately if limit is exceeded."""
    cl_raw = response.getheader("Content-Length")
    if cl_raw is not None:
        try:
            cl = int(cl_raw.strip())
        except ValueError:
            cl = -1
        if cl > max_bytes:
            return None, "oversized"
    chunks = []
    total = 0
    while True:
        chunk = response.read(32768)
        if not chunk:
            break
        total += len(chunk)
        if total > max_bytes:
            return None, "oversized"
        chunks.append(chunk)
    return b"".join(chunks), None


def _is_timeout_error(error):
    return isinstance(error, (socket.timeout, TimeoutError))


@dataclass(frozen=True)
class _DriveItem:
    id: str
    name: str
    mime_type: str
    modified_time: str
    modified_ms: int
    size: int
    has_thumbnail: bool
    thumbnail_link: str


@dataclass
class _FolderListing:
    folder_id: str
    by_name: dict
    fetched_at: float
    truncated: bool


class _AccountState:
    def __init__(self):
        self.token_lock = threading.Lock()
        self.access_token = ""
        self.token_expires_at = 0.0
        self.failures = 0
        self.backoff_until = 0.0


class _TransientError(Exception):
    def __init__(self, reason, retry_after=0):
        super().__init__(reason)
        self.reason = reason
        self.retry_after = retry_after


class _LinkExpiredError(Exception):
    pass


class DriveThumbnails:
    """Thread-safe, read-only Drive thumbnail resolver and downloader."""

    def __init__(
        self,
        runtime,
        *,
        connect=None,
        clock=time.monotonic,
        wall_clock=time.time,
        is_metered=None,
        token_loader=None,
    ):
        self.runtime = Path(runtime)
        self._connect = connect or _default_connect
        self._clock = clock
        self._wall_clock = wall_clock
        self._is_metered = is_metered or _default_is_metered
        self._token_loader = token_loader

        self._lock = threading.Lock()
        self._manifest_sig = None
        self._mounts = {}  # account_key -> {"label": str, "account": str, "conf": Path}
        self._accounts = {}  # account_key -> _AccountState
        self._folder_cache = OrderedDict()  # (account_key, folder_parts) -> _FolderListing
        self._folder_inflight = {}  # (account_key, folder_parts) -> threading.Event
        self._sem = threading.BoundedSemaphore(MAX_CONCURRENCY)

    def invalidate_accounts(self):
        """Force re-reading drive-mounts.json and drop unmounted account state."""
        with self._lock:
            self._manifest_sig = None
        self._load_mounts()

    def _purge_account_locked(self, account_key):
        self._accounts.pop(account_key, None)
        stale_keys = [k for k in self._folder_cache if k[0] == account_key]
        for key in stale_keys:
            self._folder_cache.pop(key, None)

    def _load_mounts(self):
        manifest = self.runtime / "drive-mounts.json"
        try:
            info = manifest.lstat()
            if not stat.S_ISREG(info.st_mode):
                sig = None
            else:
                sig = (info.st_mtime_ns, info.st_size)
        except OSError:
            sig = None

        with self._lock:
            if sig == self._manifest_sig:
                return dict(self._mounts)

        parsed = {}
        if sig is not None:
            try:
                raw = manifest.read_bytes()
                data = json.loads(raw)
                if isinstance(data, dict):
                    for label, entry in data.items():
                        if not isinstance(label, str) or not isinstance(entry, dict):
                            continue
                        if entry.get("provider") != "rclone":
                            continue
                        mount_path = entry.get("path")
                        if not isinstance(mount_path, str) or not mount_path.startswith("/"):
                            continue
                        account = entry.get("account")
                        if not isinstance(account, str) or not account:
                            account = (
                                label[len(LABEL_PREFIX):]
                                if label.startswith(LABEL_PREFIX)
                                else label
                            )
                        account_key = account.strip().casefold()
                        if not account_key:
                            continue
                        parsed[account_key] = {
                            "label": label,
                            "account": account.strip(),
                            "conf": Path(mount_path).parent / "rclone.conf",
                        }
            except (OSError, ValueError):
                parsed = {}

        with self._lock:
            removed = set(self._mounts.keys()) - set(parsed.keys())
            for account_key in removed:
                self._purge_account_locked(account_key)
            self._manifest_sig = sig
            self._mounts = parsed
            return dict(self._mounts)

    def _resolve_mount(self, req):
        mounts = self._load_mounts()
        label = req.get("label")
        account = req.get("account")
        if isinstance(label, str) and label:
            for key, info in mounts.items():
                if info["label"] == label:
                    return key, info
        if isinstance(account, str) and account:
            key = account.strip().casefold()
            if key in mounts:
                return key, mounts[key]
        # Clean up any previously cached state matching the requested account.
        if isinstance(account, str) and account.strip():
            with self._lock:
                self._purge_account_locked(account.strip().casefold())
        return None, None

    def _account_state(self, account_key):
        with self._lock:
            state = self._accounts.get(account_key)
            if state is None:
                state = _AccountState()
                self._accounts[account_key] = state
            return state

    def _check_backoff(self, state):
        with self._lock:
            remaining = state.backoff_until - self._clock()
        if remaining > 0:
            return int(max(1, min(MAX_RETRY_AFTER, round(remaining + 0.499))))
        return 0

    def _record_failure(self, state, reason, retry_after=0):
        if reason not in ACCOUNT_BACKOFF_REASONS:
            return max(5, retry_after) if retry_after else 30
        with self._lock:
            state.failures = min(len(BACKOFF_STEPS), state.failures + 1)
            delay = BACKOFF_STEPS[state.failures - 1]
            if retry_after > delay:
                delay = min(MAX_RETRY_AFTER, retry_after)
            state.backoff_until = self._clock() + delay
            return int(delay)

    def _record_success(self, state):
        with self._lock:
            state.failures = 0
            state.backoff_until = 0.0

    def _read_rclone_conf(self, conf_path):
        """Read rclone.conf strictly read-only with symlink and permission checks."""
        if self._token_loader is not None:
            return self._token_loader(conf_path)
        try:
            fd = os.open(
                conf_path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK
            )
        except OSError as error:
            _log("thumbnail credentials file unavailable", error)
            return None
        try:
            info = os.fstat(fd)
            if (
                not stat.S_ISREG(info.st_mode)
                or info.st_uid != os.getuid()
                or (info.st_mode & 0o077)
                or info.st_size > MAX_TOKEN_BYTES
            ):
                _log("thumbnail credentials file rejected")
                return None
            with os.fdopen(fd, "rb") as stream:
                fd = -1
                raw = stream.read(MAX_TOKEN_BYTES + 1)
            if len(raw) > MAX_TOKEN_BYTES:
                return None
            parser = configparser.ConfigParser(interpolation=None)
            parser.read_string(raw.decode("utf-8"))
            if not parser.has_section("lumen"):
                return None
            section = parser["lumen"]
            token_blob = section.get("token", "")
            token_data = json.loads(token_blob) if token_blob else {}
            if not isinstance(token_data, dict):
                return None
            return {
                "access_token": str(token_data.get("access_token") or ""),
                "refresh_token": str(token_data.get("refresh_token") or ""),
                "expires_at": _parse_iso_epoch(token_data.get("expiry", "")),
                "client_id": str(section.get("client_id") or "").strip(),
                "client_secret": str(section.get("client_secret") or "").strip(),
            }
        except Exception as error:
            _log("thumbnail credentials unreadable", error)
            return None
        finally:
            if fd >= 0:
                with contextlib.suppress(OSError):
                    os.close(fd)

    def _open_https(self, host, port=443):
        conn = self._connect(host, port, CONNECT_TIMEOUT)
        try:
            conn.connect()
            sock = getattr(conn, "sock", None)
            if sock is not None:
                sock.settimeout(READ_TIMEOUT)
            return conn
        except Exception:
            with contextlib.suppress(Exception):
                conn.close()
            raise

    def _refresh_oauth_token(self, conf):
        client_id = conf.get("client_id") or ""
        refresh_token = conf.get("refresh_token") or ""
        if not client_id or not refresh_token:
            raise _TransientError("auth")
        form_fields = {
            "grant_type": "refresh_token",
            "refresh_token": refresh_token,
            "client_id": client_id,
        }
        client_secret = conf.get("client_secret") or ""
        if client_secret:
            form_fields["client_secret"] = client_secret
        body = urlencode(form_fields).encode("ascii")
        conn = None
        try:
            conn = self._open_https(OAUTH_HOST, 443)
            conn.request(
                "POST",
                "/token",
                body=body,
                headers={
                    "Host": OAUTH_HOST,
                    "Content-Type": "application/x-www-form-urlencoded",
                    "Content-Length": str(len(body)),
                },
            )
            response = conn.getresponse()
            if response.status == 429:
                retry_after = _parse_retry_after(response.getheader("Retry-After"))
                _log("thumbnail token refresh rate limited")
                raise _TransientError("rate_limited", retry_after)
            if response.status >= 500:
                retry_after = _parse_retry_after(response.getheader("Retry-After"))
                _log("thumbnail token refresh server error")
                raise _TransientError("server_error", retry_after)
            if response.status != 200:
                _log("thumbnail token refresh refused")
                raise _TransientError("auth")
            raw, err = _read_bounded(response, MAX_TOKEN_BYTES)
            if err or not raw:
                raise _TransientError("server_error")
            payload = json.loads(raw)
            access_token = payload.get("access_token")
            expires_in = payload.get("expires_in", 3600)
            if not isinstance(access_token, str) or not access_token:
                raise _TransientError("auth")
            try:
                expires_sec = max(60.0, float(expires_in))
            except (TypeError, ValueError):
                expires_sec = 3600.0
            return access_token, self._wall_clock() + expires_sec
        except _TransientError:
            raise
        except Exception as error:
            if _is_timeout_error(error):
                _log("thumbnail token refresh timed out", error)
                raise _TransientError("timeout") from None
            _log("thumbnail token refresh offline", error)
            raise _TransientError("offline") from None
        finally:
            if conn is not None:
                with contextlib.suppress(Exception):
                    conn.close()

    def _get_token(self, state, conf_path, *, force_refresh=False, rejected_token=None):
        with state.token_lock:
            now = self._wall_clock()
            if (
                not force_refresh
                and state.access_token
                and state.token_expires_at - now > TOKEN_REFRESH_MARGIN
            ):
                return state.access_token

            conf = self._read_rclone_conf(conf_path)
            if not conf:
                raise _TransientError("auth")

            disk_token = conf.get("access_token") or ""
            disk_expiry = float(conf.get("expires_at") or 0.0)
            if (
                disk_token
                and disk_expiry - now > TOKEN_REFRESH_MARGIN
                and (not force_refresh or disk_token != (rejected_token or state.access_token))
            ):
                state.access_token = disk_token
                state.token_expires_at = disk_expiry
                return disk_token

            access_token, expires_at = self._refresh_oauth_token(conf)
            state.access_token = access_token
            state.token_expires_at = expires_at
            return access_token

    def _api_list(self, state, conf_path, query, *, page_size=PAGE_SIZE, max_pages=MAX_FOLDER_PAGES):
        """Run a bounded Drive API v3 files.list call with single 401 refresh retry."""
        items = []
        page_token = None
        truncated = False
        refreshed = False

        for _ in range(max_pages):
            params = {
                "q": query,
                "fields": FILE_FIELDS,
                "pageSize": str(page_size),
                "spaces": "drive",
            }
            if page_token:
                params["pageToken"] = page_token
            path = "/drive/v3/files?" + urlencode(params)

            while True:
                token = self._get_token(state, conf_path, force_refresh=False)
                conn = None
                try:
                    conn = self._open_https(API_HOST, 443)
                    conn.request(
                        "GET",
                        path,
                        headers={
                            "Host": API_HOST,
                            "Authorization": "Bearer " + token,
                            "Accept": "application/json",
                        },
                    )
                    response = conn.getresponse()
                    if response.status == 401:
                        if not refreshed:
                            refreshed = True
                            self._get_token(
                                state,
                                conf_path,
                                force_refresh=True,
                                rejected_token=token,
                            )
                            continue
                        _log("thumbnail metadata unauthorized")
                        raise _TransientError("auth")
                    if response.status == 429:
                        retry_after = _parse_retry_after(response.getheader("Retry-After"))
                        _log("thumbnail metadata rate limited")
                        raise _TransientError("rate_limited", retry_after)
                    if response.status >= 500:
                        retry_after = _parse_retry_after(response.getheader("Retry-After"))
                        _log("thumbnail metadata server error")
                        raise _TransientError("server_error", retry_after)
                    if response.status != 200:
                        _log("thumbnail metadata unexpected status")
                        raise _TransientError("server_error")
                    raw, err = _read_bounded(response, MAX_API_BYTES)
                    if err:
                        _log("thumbnail metadata response oversized")
                        raise _TransientError("server_error")
                    data = json.loads(raw) if raw else {}
                    break
                except _TransientError:
                    raise
                except Exception as error:
                    if _is_timeout_error(error):
                        _log("thumbnail metadata timed out", error)
                        raise _TransientError("timeout") from None
                    _log("thumbnail metadata offline", error)
                    raise _TransientError("offline") from None
                finally:
                    if conn is not None:
                        with contextlib.suppress(Exception):
                            conn.close()

            files = data.get("files") if isinstance(data, dict) else None
            if isinstance(files, list):
                for entry in files:
                    item = self._parse_item(entry)
                    if item is not None:
                        items.append(item)

            next_token = data.get("nextPageToken") if isinstance(data, dict) else None
            if isinstance(next_token, str) and next_token:
                page_token = next_token
            else:
                page_token = None
                break

        if page_token:
            truncated = True
        return items, truncated

    @staticmethod
    def _parse_item(entry):
        if not isinstance(entry, dict):
            return None
        item_id = entry.get("id")
        name = entry.get("name")
        mime_type = entry.get("mimeType")
        if (
            not isinstance(item_id, str)
            or not DRIVE_ID_RE.fullmatch(item_id)
            or not isinstance(name, str)
            or not name
            or not isinstance(mime_type, str)
        ):
            return None
        modified_time = entry.get("modifiedTime")
        if not isinstance(modified_time, str):
            modified_time = ""
        modified_ms = int(round(_parse_iso_epoch(modified_time) * 1000.0)) if modified_time else 0
        try:
            size = max(0, int(entry.get("size") or 0))
        except (TypeError, ValueError):
            size = 0
        has_thumb = bool(entry.get("hasThumbnail"))
        link = entry.get("thumbnailLink")
        if not isinstance(link, str):
            link = ""
        return _DriveItem(
            id=item_id,
            name=name,
            mime_type=mime_type,
            modified_time=modified_time,
            modified_ms=modified_ms,
            size=size,
            has_thumbnail=has_thumb,
            thumbnail_link=link,
        )

    @staticmethod
    def _index_items(items):
        by_name = {}
        for item in items:
            by_name.setdefault(item.name, []).append(item)
        return by_name

    def _get_cached_folder(self, cache_key):
        with self._lock:
            listing = self._folder_cache.get(cache_key)
            if listing is None:
                return None
            if self._clock() - listing.fetched_at >= FOLDER_CACHE_TTL:
                self._folder_cache.pop(cache_key, None)
                return None
            self._folder_cache.move_to_end(cache_key)
            return listing

    def _store_cached_folder(self, cache_key, listing):
        with self._lock:
            self._folder_cache[cache_key] = listing
            self._folder_cache.move_to_end(cache_key)
            while len(self._folder_cache) > FOLDER_CACHE_MAX:
                self._folder_cache.popitem(last=False)

    def _invalidate_folder(self, cache_key):
        with self._lock:
            self._folder_cache.pop(cache_key, None)

    def _get_folder_listing(self, account_key, state, conf_path, folder_parts, folder_id, *, force=False):
        """Return (listing, from_cache) with LRU+TTL and singleflight coalescing."""
        cache_key = (account_key, folder_parts)
        while True:
            if not force:
                cached = self._get_cached_folder(cache_key)
                if cached is not None:
                    return cached, True

            with self._lock:
                event = self._folder_inflight.get(cache_key)
                if event is None:
                    event = threading.Event()
                    self._folder_inflight[cache_key] = event
                    leader = True
                else:
                    leader = False

            if not leader:
                event.wait(CONNECT_TIMEOUT + READ_TIMEOUT + 4)
                cached = self._get_cached_folder(cache_key)
                if cached is not None:
                    return cached, True
                force = False
                continue

            try:
                if not self._sem.acquire(timeout=CONCURRENCY_WAIT_SECONDS):
                    raise _TransientError("busy", 5)
                try:
                    query = f"'{_escape_drive_query(folder_id)}' in parents and trashed = false"
                    items, truncated = self._api_list(state, conf_path, query)
                finally:
                    self._sem.release()
                listing = _FolderListing(
                    folder_id=folder_id,
                    by_name=self._index_items(items),
                    fetched_at=self._clock(),
                    truncated=truncated,
                )
                self._store_cached_folder(cache_key, listing)
                return listing, False
            finally:
                with self._lock:
                    self._folder_inflight.pop(cache_key, None)
                    event.set()

    def _targeted_lookup(self, state, conf_path, folder_id, names, *, folders_only=False):
        if not self._sem.acquire(timeout=CONCURRENCY_WAIT_SECONDS):
            raise _TransientError("busy", 5)
        try:
            escaped = [_escape_drive_query(n) for n in names]
            if len(escaped) == 1:
                name_clause = f"name = '{escaped[0]}'"
            else:
                name_clause = "(" + " or ".join(f"name = '{n}'" for n in escaped) + ")"
            query = f"'{_escape_drive_query(folder_id)}' in parents and trashed = false and {name_clause}"
            if folders_only:
                query += f" and mimeType = '{FOLDER_MIME}'"
            items, _ = self._api_list(
                state,
                conf_path,
                query,
                page_size=2 if folders_only else 10,
                max_pages=1,
            )
            return items
        finally:
            self._sem.release()

    def _resolve_folder_id(self, account_key, state, conf_path, folder_parts):
        """Resolve folder_parts tuple to a Drive folder ID (or None + reason)."""
        if not folder_parts:
            return "root", None
        exact = self._get_cached_folder((account_key, folder_parts))
        if exact is not None:
            return exact.folder_id, None
        # Walk backwards from the deepest cached ancestor to avoid redundant API calls.
        parent_id = "root"
        start_idx = 0
        for idx in range(len(folder_parts) - 1, 0, -1):
            cached = self._get_cached_folder((account_key, folder_parts[:idx]))
            if cached is not None:
                parent_id = cached.folder_id
                start_idx = idx
                break

        for idx in range(start_idx, len(folder_parts)):
            segment = folder_parts[idx]
            prefix = folder_parts[:idx]
            listing, _ = self._get_folder_listing(account_key, state, conf_path, prefix, parent_id)
            matches = [
                item for item in listing.by_name.get(segment, ()) if item.mime_type == FOLDER_MIME
            ]
            if not matches and listing.truncated:
                found = self._targeted_lookup(
                    state, conf_path, parent_id, (segment,), folders_only=True
                )
                matches = [item for item in found if item.mime_type == FOLDER_MIME and item.name == segment]
            if not matches:
                return None, "not_found"
            if len(matches) > 1:
                return None, "duplicate"
            parent_id = matches[0].id
        return parent_id, None

    @staticmethod
    def _match_file_items(items_by_name, filename):
        exact = [
            item
            for item in items_by_name.get(filename, ())
            if item.mime_type != FOLDER_MIME
        ]
        native = []
        if filename.endswith(".url") and len(filename) > 4:
            stem = filename[:-4]
            native = [
                item
                for item in items_by_name.get(stem, ())
                if item.mime_type != FOLDER_MIME
                and item.mime_type != SHORTCUT_MIME
                and item.mime_type.startswith(GOOGLE_APPS_PREFIX)
            ]
        dedup = {}
        for item in exact + native:
            dedup[item.id] = item
        return list(dedup.values())

    def _resolve_file(self, account_key, state, conf_path, folder_parts, filename, mtime_ms=0):
        """Return (item, from_cache, error_reason, folder_id)."""
        folder_id, err = self._resolve_folder_id(account_key, state, conf_path, folder_parts)
        if err:
            return None, False, err, None

        listing, from_cache = self._get_folder_listing(
            account_key, state, conf_path, folder_parts, folder_id
        )
        candidates = self._match_file_items(listing.by_name, filename)

        if not candidates and listing.truncated:
            lookup_names = [filename]
            if filename.endswith(".url") and len(filename) > 4:
                lookup_names.append(filename[:-4])
            found = self._targeted_lookup(state, conf_path, folder_id, lookup_names)
            candidates = self._match_file_items(self._index_items(found), filename)

        cache_age = self._clock() - listing.fetched_at
        if not candidates and from_cache and cache_age >= FOLDER_REFRESH_MIN_INTERVAL:
            listing, from_cache = self._get_folder_listing(
                account_key, state, conf_path, folder_parts, folder_id, force=True
            )
            candidates = self._match_file_items(listing.by_name, filename)

        if not candidates:
            return None, from_cache, "not_found", folder_id
        if len(candidates) > 1:
            return None, from_cache, "duplicate", folder_id

        item = candidates[0]
        if (
            from_cache
            and mtime_ms > 0
            and item.modified_ms > 0
            and mtime_ms > item.modified_ms + 2000
            and cache_age >= FOLDER_REFRESH_MIN_INTERVAL
        ):
            listing, from_cache = self._get_folder_listing(
                account_key, state, conf_path, folder_parts, folder_id, force=True
            )
            candidates = self._match_file_items(listing.by_name, filename)
            if not candidates:
                return None, from_cache, "not_found", folder_id
            if len(candidates) > 1:
                return None, from_cache, "duplicate", folder_id
            item = candidates[0]

        if item.mime_type in (FOLDER_MIME, SHORTCUT_MIME):
            return None, from_cache, "unsupported", folder_id
        if not item.has_thumbnail or not item.thumbnail_link:
            return None, from_cache, "no_thumbnail", folder_id
        return item, from_cache, None, folder_id

    def _download_thumbnail(self, state, conf_path, raw_url, max_edge):
        """Safely fetch thumbnail bytes enforcing HTTPS allowlist, redirects and size cap."""
        current = _normalize_thumbnail_url(raw_url, max_edge)
        if current is None:
            _log("thumbnail link rejected")
            raise _TransientError("redirect_refused")

        if not self._sem.acquire(timeout=CONCURRENCY_WAIT_SECONDS):
            raise _TransientError("busy", 5)
        try:
            redirects = 0
            auth_tried_hosts = set()
            refreshed = False

            while True:
                parts = _validate_thumbnail_url(current)
                if parts is None:
                    _log("thumbnail redirect rejected")
                    raise _TransientError("redirect_refused")
                host = (parts.hostname or "").lower()
                target = parts.path or "/"
                if parts.query:
                    target += "?" + parts.query

                use_auth = _host_uses_auth_first(host) or (host in auth_tried_hosts)
                headers = {"Host": host}
                if use_auth:
                    token = self._get_token(state, conf_path, force_refresh=False)
                    headers["Authorization"] = "Bearer " + token

                conn = None
                try:
                    conn = self._open_https(host, 443)
                    conn.request("GET", target, headers=headers)
                    response = conn.getresponse()
                    status = response.status
                    location = response.getheader("Location")
                    retry_after = _parse_retry_after(response.getheader("Retry-After"))

                    if status in REDIRECT_STATUSES:
                        if redirects >= MAX_REDIRECTS or not location:
                            _log("thumbnail redirect rejected")
                            raise _TransientError("redirect_refused")
                        next_url = urljoin(current, location)
                        if _validate_thumbnail_url(next_url) is None:
                            _log("thumbnail redirect rejected")
                            raise _TransientError("redirect_refused")
                        redirects += 1
                        current = next_url
                        continue

                    if status in (401, 403):
                        if (
                            not use_auth
                            and _host_matches(host, "googleusercontent.com")
                            and host not in auth_tried_hosts
                        ):
                            auth_tried_hosts.add(host)
                            continue
                        if status == 401 and use_auth and not refreshed:
                            refreshed = True
                            self._get_token(
                                state,
                                conf_path,
                                force_refresh=True,
                                rejected_token=headers.get("Authorization", "")[7:],
                            )
                            continue
                        raise _LinkExpiredError()

                    if status in (404, 410):
                        raise _LinkExpiredError()

                    if status == 429:
                        _log("thumbnail download rate limited")
                        raise _TransientError("rate_limited", retry_after)

                    if status >= 500:
                        _log("thumbnail download server error")
                        raise _TransientError("server_error", retry_after)

                    if status != 200:
                        raise _TransientError("server_error")

                    data, err = _read_bounded(response, MAX_THUMBNAIL_BYTES)
                    if err == "oversized":
                        _log("thumbnail payload exceeded limit")
                        raise _TransientError("oversized")
                    mime = _sniff_image_mime(data)
                    if mime is None:
                        _log("thumbnail payload not an image")
                        raise _TransientError("invalid_image")
                    return data, mime
                except (_TransientError, _LinkExpiredError):
                    raise
                except Exception as error:
                    if _is_timeout_error(error):
                        _log("thumbnail download timed out", error)
                        raise _TransientError("timeout") from None
                    _log("thumbnail download offline", error)
                    raise _TransientError("offline") from None
                finally:
                    if conn is not None:
                        with contextlib.suppress(Exception):
                            conn.close()
        finally:
            self._sem.release()

    def _handle_thumbnail(self, account_key, info, state, req):
        split = _split_rel_path(req.get("relPath"))
        if split is None:
            return _none("invalid_path")
        folder_parts, filename = split
        try:
            max_edge = int(req.get("maxEdge") or DEFAULT_EDGE)
        except (TypeError, ValueError):
            max_edge = DEFAULT_EDGE
        try:
            mtime_ms = int(req.get("mtimeMs") or 0)
        except (TypeError, ValueError):
            mtime_ms = 0

        try:
            item, from_cache, err, folder_id = self._resolve_file(
                account_key, state, info["conf"], folder_parts, filename, mtime_ms=mtime_ms
            )
            if err:
                self._record_success(state)
                return _none(err)
            try:
                raw, mime = self._download_thumbnail(
                    state, info["conf"], item.thumbnail_link, max_edge
                )
            except _LinkExpiredError:
                if not from_cache:
                    return _unavailable("server_error", 30)
                self._invalidate_folder((account_key, folder_parts))
                listing, _ = self._get_folder_listing(
                    account_key, state, info["conf"], folder_parts, folder_id, force=True
                )
                candidates = self._match_file_items(listing.by_name, filename)
                if not candidates:
                    self._record_success(state)
                    return _none("not_found")
                if len(candidates) > 1:
                    self._record_success(state)
                    return _none("duplicate")
                item = candidates[0]
                if not item.has_thumbnail or not item.thumbnail_link:
                    self._record_success(state)
                    return _none("no_thumbnail")
                try:
                    raw, mime = self._download_thumbnail(
                        state, info["conf"], item.thumbnail_link, max_edge
                    )
                except _LinkExpiredError:
                    return _unavailable("server_error", 30)

            self._record_success(state)
            return {
                "status": "ok",
                "data": base64.b64encode(raw).decode("ascii"),
                "mimeType": mime,
                "kind": _kind_for_mime(item.mime_type),
                "modifiedTime": item.modified_time,
            }
        except _TransientError as error:
            delay = self._record_failure(state, error.reason, error.retry_after)
            return _unavailable(error.reason, delay)

    def _handle_folder_thumbnails(self, account_key, info, state, req):
        split = _split_rel_path(req.get("relPath", ""), allow_empty=True)
        if split is None:
            return _none("invalid_path")
        folder_parts, _ = split
        try:
            folder_id, err = self._resolve_folder_id(
                account_key, state, info["conf"], folder_parts
            )
            if err:
                self._record_success(state)
                return _none(err)
            listing, _ = self._get_folder_listing(
                account_key, state, info["conf"], folder_parts, folder_id
            )
            self._record_success(state)
            grouped = {}
            for name, group in listing.by_name.items():
                for item in group:
                    if item.mime_type == FOLDER_MIME:
                        continue
                    grouped.setdefault(name, []).append(item)
                    if (
                        item.mime_type != SHORTCUT_MIME
                        and item.mime_type.startswith(GOOGLE_APPS_PREFIX)
                    ):
                        grouped.setdefault(name + ".url", []).append(item)

            summary = {}
            for name, group in grouped.items():
                unique = {item.id: item for item in group}
                if len(unique) > 1:
                    summary[name] = {
                        "hasThumbnail": False,
                        "kind": "document",
                        "duplicate": True,
                    }
                    continue
                only = next(iter(unique.values()))
                summary[name] = {
                    "hasThumbnail": bool(
                        only.mime_type != SHORTCUT_MIME
                        and only.has_thumbnail
                        and only.thumbnail_link
                    ),
                    "kind": _kind_for_mime(only.mime_type),
                    "duplicate": False,
                }
            return {"status": "ok", "items": summary}
        except _TransientError as error:
            delay = self._record_failure(state, error.reason, error.retry_after)
            return _unavailable(error.reason, delay)

    def request(self, req, *, connection=None):
        """Handle a read-only drive service socket request."""
        if not _check_peer(connection):
            raise _denied_error()
        if not isinstance(req, dict):
            return _none("invalid_path")
        op = req.get("op")
        if op not in ("thumbnail", "folderThumbnails"):
            return _none("unsupported")

        account_key, info = self._resolve_mount(req)
        if not info:
            return _unavailable("not_mounted", 30)

        state = self._account_state(account_key)
        remaining = self._check_backoff(state)
        if remaining > 0:
            return _unavailable("circuit_open", remaining)

        if self._is_metered():
            return _unavailable("metered", 30)

        if op == "folderThumbnails":
            return self._handle_folder_thumbnails(account_key, info, state, req)
        return self._handle_thumbnail(account_key, info, state, req)
