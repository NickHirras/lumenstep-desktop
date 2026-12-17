# SPDX-License-Identifier: GPL-2.0-or-later
"""Fetch remote message pictures only after the reader has authorized loading.

Runs in the one-shot Mail layout helper. No account, browser or cookie state
is shared. The offline renderer must still decode and normalize these bytes.
"""
import http.client
import ipaddress
import re
import socket
import ssl
import threading
import time
from urllib.parse import urljoin, urlsplit

MAX_PICTURES = 32
MAX_IMAGE = 2 << 20
MAX_TOTAL = 8 << 20
MAX_REDIRECTS = 3
WORKERS = 4
TIME_LIMIT = 5.0
HOST = re.compile(r"(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z][a-z0-9-]{0,62}")
IPV6_UNICAST = ipaddress.ip_network("2000::/3")
TYPES = ("image/png", "image/jpeg", "image/gif", "image/webp")


def _clean(url):
    # Check before urlsplit / urljoin can strip controls or normalize input.
    return (isinstance(url, str) and 0 < len(url) <= 8192 and url.isascii()
            and not re.search(r'[\x00-\x20\x7f\\<>"\x60]', url))


def _target(url):
    if not _clean(url):
        raise ValueError
    parts = urlsplit(url)
    host = parts.hostname or ""
    # Only fully qualified DNS names. Exclude userinfo, alternate ports, IP
    # literals (including legacy numeric forms), zone IDs and local suffixes.
    if (parts.scheme != "https" or len(host) > 253 or not HOST.fullmatch(host)
            or parts.netloc.lower() not in (host, host + ":443")
            or host.endswith((".local", ".localhost", ".internal", ".home.arpa", ".onion"))):
        raise ValueError
    return host, (parts.path or "/") + ("?" + parts.query if parts.query else "")


def _addresses(host):
    # An absolute query avoids expanding a relative name in a local DNS
    # search domain. Reject mixed public/private answers before connecting.
    answers = socket.getaddrinfo(host + ".", 443, type=socket.SOCK_STREAM, proto=socket.IPPROTO_TCP)
    addresses = {}
    for family, _, _, _, endpoint in answers:
        ip = ipaddress.ip_address(endpoint[0])
        if not ip.is_global or ip.is_multicast or ip.is_reserved:
            raise ValueError
        if ip.version == 6 and (ip not in IPV6_UNICAST or ip.scope_id or ip.sixtofour or ip.teredo):
            raise ValueError
        # One route per family, to allow IPv4 fallback on broken IPv6.
        addresses.setdefault(family, str(ip))
    return addresses.items()


def _connect(host, context, deadline):
    for family, address in _addresses(host):
        left = deadline - time.monotonic()
        if left <= 0:
            break
        try:
            with socket.socket(family, socket.SOCK_STREAM) as raw:
                raw.settimeout(min(1.5, left))
                raw.connect((address, 443))
                return context.wrap_socket(raw, server_hostname=host)
        except ssl.SSLError:
            raise
        except OSError:
            continue
    raise OSError


def _raster(mime, data):
    if mime == "image/png":
        return data.startswith(b"\x89PNG\r\n\x1a\n\0\0\0\rIHDR") and data.endswith(b"IEND\xae\x42\x60\x82")
    if mime == "image/jpeg":
        return data.startswith(b"\xff\xd8\xff") and data.endswith(b"\xff\xd9")
    if mime == "image/gif":
        return data.startswith((b"GIF87a", b"GIF89a")) and data.endswith(b";")
    if mime == "image/webp":
        return (data.startswith(b"RIFF") and data[8:15] == b"WEBPVP8"
                and int.from_bytes(data[4:8], "little") == len(data) - 8)
    return False


class _TemporaryFailure(Exception):
    pass


class _Batch:
    def __init__(self):
        self.deadline = time.monotonic() + TIME_LIMIT
        self.remaining = MAX_TOTAL
        self.lock = threading.Lock()
        self.results = {}
        # No SSLKEYLOGFILE, custom proxy, cookie jar or user certificate store.
        self.context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
        self.context.load_verify_locations("/etc/ssl/certs/ca-certificates.crt")
        self.context.set_alpn_protocols(["http/1.1"])

    def body(self, response):
        mime = response.headers.get_content_type()
        if (mime not in TYPES or response.getheader("Content-Encoding", "identity").lower() != "identity"
                or response.getheader("Transfer-Encoding", "chunked").lower() != "chunked"):
            return None
        length = response.getheader("Content-Length")
        if length is not None:
            if response.chunked or not length.isdecimal() or not 0 < int(length) <= MAX_IMAGE:
                return None
            length = int(length)

        # Charge before reading, even for malformed or interrupted downloads.
        # Without Content-Length, reserve one extra byte to detect overflow.
        with self.lock:
            if length and length > self.remaining:
                return None
            limit = min(length or MAX_IMAGE + 1, self.remaining)
            if not limit:
                return None
            self.remaining -= limit
        data = response.read(limit)
        with self.lock:
            self.remaining += limit - len(data)
        if length and length != len(data):
            raise _TemporaryFailure
        if (length is None and len(data) == limit) or not _raster(mime, data):
            return None
        return data

    def fetch(self, url, idle):
        for hop in range(MAX_REDIRECTS + 1):
            if time.monotonic() >= self.deadline:
                return None
            host, target = _target(url)
            # A worker keeps just one verified connection for this message.
            # Redirects and retries always start with fresh DNS and TLS checks.
            conn = idle.pop(host, None) if not hop else None
            while idle:
                idle.popitem()[1].close()
            if conn is None:
                conn = http.client.HTTPSConnection(host, context=self.context)
                conn.auto_open = False
                conn.sock = _connect(host, self.context, self.deadline)
            try:
                left = self.deadline - time.monotonic()
                if left <= 0:
                    return None
                conn.sock.settimeout(min(1.5, left))
                conn.request("GET", target, headers={"Accept": ", ".join(TYPES)})
                with conn.getresponse() as response:
                    if time.monotonic() >= self.deadline:
                        return None
                    if response.status == 200:
                        data = self.body(response)
                        if data and response.isclosed() and conn.sock is not None:
                            idle[host] = conn
                        return data
                    if response.status in (408, 502, 503, 504) and response.getheader("Retry-After") is None:
                        raise _TemporaryFailure
                    location = response.getheader("Location")
                    if (response.status not in (301, 302, 303, 307, 308)
                            or hop == MAX_REDIRECTS or not _clean(location)):
                        return None
                    url = urljoin(url, location)
            finally:
                if not idle:
                    conn.close()

    def run(self, jobs):
        idle = {}
        try:
            while time.monotonic() < self.deadline:
                with self.lock:
                    if not jobs or not self.remaining:
                        return
                    url, retry_at = jobs.pop()
                if retry_at:
                    while idle:
                        idle.popitem()[1].close()
                    time.sleep(max(0, retry_at - time.monotonic()))
                try:
                    data = self.fetch(url, idle)
                except ssl.SSLError:
                    continue
                except (OSError, http.client.IncompleteRead, _TemporaryFailure) as exc:
                    if isinstance(exc, socket.gaierror) and exc.errno != socket.EAI_AGAIN:
                        continue
                    # Give new pictures priority over a single delayed retry.
                    # The original deadline and byte budget cover both attempts.
                    when = time.monotonic() + 0.12
                    if not retry_at and when < self.deadline:
                        with self.lock:
                            jobs.insert(0, (url, when))
                    continue
                except Exception:
                    # Never expose user URLs to threading.excepthook.
                    continue
                if data:
                    with self.lock:
                        self.results[url] = data
        finally:
            for conn in idle.values():
                conn.close()


def fetch_pictures(urls: list[str]) -> dict[str, bytes]:
    """Return successful downloads by original URL, dropping individual failures."""
    unique = {}
    for url in urls:
        if _clean(url):
            unique[url] = None
            if len(unique) == MAX_PICTURES:
                break
    if not unique:
        return {}
    try:
        batch = _Batch()
    except OSError:
        return {}
    jobs = [(url, None) for url in reversed(unique)]
    # DNS has no portable per-call timeout. Daemon workers let the one-shot
    # helper exit even if a resolver or a slow HTTP header is still pending.
    threads = [threading.Thread(target=batch.run, args=(jobs,), daemon=True)
               for _ in range(min(WORKERS, len(jobs)))]
    for thread in threads:
        thread.start()
    for thread in threads:
        thread.join(max(0, batch.deadline - time.monotonic()))
    with batch.lock:
        return batch.results.copy()
