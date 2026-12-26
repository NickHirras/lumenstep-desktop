# SPDX-License-Identifier: GPL-2.0-or-later
"""Shared opt-in network guardrails and live providers for bundled widgets.

All network activity is strictly opt-in (gated by configuration, explicit enable
flags, or environment variables) and fails closed when ``LUMEN_WIDGETS_OFFLINE``
is set. Uses stdlib only so every container and test runner can import it.
"""
from __future__ import annotations

from datetime import datetime
import email.utils
import hashlib
import html
import ipaddress
import json
import os
from pathlib import Path
import re
import socket
import tempfile
import threading
import time
from typing import Any, Callable, Protocol, runtime_checkable
from urllib.error import HTTPError, URLError
from urllib.parse import quote, urlsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener
import xml.etree.ElementTree as ET
from zoneinfo import ZoneInfo


DEFAULT_TIMEOUT_SEC = 4.0
MAX_RESPONSE_BYTES = 512 * 1024
BACKOFF_BASE_SEC = 30.0
BACKOFF_MAX_SEC = 3600.0
MAX_REDIRECTS = 4

RESERVED_EXAMPLE_SUFFIXES: tuple[str, ...] = (
    '.example',
    '.example.com',
    '.example.org',
    '.example.net',
    '.invalid',
    '.test',
)

_TRUTHY = frozenset({'1', 'true', 'yes', 'on'})
_TAG_RE = re.compile(r'<[^>]+>')
_DOCTYPE_OR_ENTITY_RE = re.compile(rb'<!\s*(?:DOCTYPE|ENTITY)\b', re.IGNORECASE)
_NY_TZ = ZoneInfo('America/New_York')
_SYMBOL_RE = re.compile(r'^[A-Z][A-Z0-9.-]{0,5}$')
_MAX_SERIES_POINTS = 12


def _env_truthy(name: str) -> bool:
    return (os.environ.get(name) or '').strip().lower() in _TRUTHY


def read_json_cache(path: Path | None) -> dict[str, Any] | None:
    if path is None or not path.is_file():
        return None
    try:
        data = json.loads(path.read_text(encoding='utf-8'))
    except (OSError, ValueError):
        return None
    return data if isinstance(data, dict) else None


def write_json_cache(path: Path | None, payload: dict[str, Any]) -> None:
    if path is None:
        return
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
        encoded = json.dumps(payload, indent=2, ensure_ascii=False).encode('utf-8')
        fd, tmp_name = tempfile.mkstemp(prefix=f'.{path.stem}-', suffix='.tmp', dir=str(path.parent))
        try:
            os.fchmod(fd, 0o600)
            os.write(fd, encoded)
            os.close(fd)
            fd = -1
            os.replace(tmp_name, path)
        finally:
            if fd >= 0:
                os.close(fd)
            if os.path.exists(tmp_name):
                try:
                    os.unlink(tmp_name)
                except OSError:
                    pass
    except OSError:
        return


def live_network_opted_in(*, extra_env: str = '', explicit_enabled: bool = False) -> bool:
    if _env_truthy('LUMEN_WIDGETS_OFFLINE'):
        return False
    if explicit_enabled or _env_truthy('LUMEN_WIDGETS_LIVE_NETWORK'):
        return True
    if extra_env and _env_truthy(extra_env):
        return True
    return False


def _ip_is_blocked(raw_ip: str) -> bool:
    addr = ipaddress.ip_address(raw_ip)
    return (
        addr.is_private
        or addr.is_loopback
        or addr.is_link_local
        or addr.is_reserved
        or addr.is_multicast
        or addr.is_unspecified
    )


def validate_https_url(url: str, *, allow_example: bool = False, resolve_dns: bool = True) -> str:
    if not isinstance(url, str):
        raise ValueError('URL must be a string.')
    cleaned = url.strip()
    if not cleaned or len(cleaned) > 512:
        raise ValueError('URL is empty or exceeds 512 characters.')
    if any(ch.isspace() or ord(ch) < 0x20 or ord(ch) == 0x7F for ch in cleaned):
        raise ValueError('URL contains invalid whitespace or control characters.')
    parts = urlsplit(cleaned)
    if parts.scheme.lower() != 'https':
        raise ValueError('Only https:// URLs are permitted.')
    host = (parts.hostname or '').strip().lower()
    if not host or ('.' not in host and host != 'localhost'):
        raise ValueError('URL must include a valid hostname.')
    if host == 'localhost' or host.endswith('.localhost'):
        if not allow_example:
            raise ValueError('Localhost URLs are blocked.')
        return cleaned
    if any(host == sfx.lstrip('.') or host.endswith(sfx) for sfx in RESERVED_EXAMPLE_SUFFIXES):
        if not allow_example:
            raise ValueError(f'Reserved example host blocked: {host}')
        return cleaned
    try:
        if _ip_is_blocked(host):
            raise ValueError(f'Private or reserved IP blocked: {host}')
    except ValueError as exc:
        if 'blocked' in str(exc):
            raise
        if resolve_dns:
            try:
                infos = socket.getaddrinfo(host, parts.port or 443, type=socket.SOCK_STREAM)
            except OSError as dns_exc:
                raise URLError(f'DNS lookup failed for {host}: {dns_exc}') from dns_exc
            for info in infos:
                sockaddr = info[4]
                if sockaddr and _ip_is_blocked(str(sockaddr[0])):
                    raise ValueError(f'Hostname {host} resolves to blocked IP.')
    return cleaned


class _SafeRedirectHandler(HTTPRedirectHandler):
    def __init__(self, *, allow_example: bool, resolve_dns: bool) -> None:
        self._allow_example = allow_example
        self._resolve_dns = resolve_dns
        self._hops = 0

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        self._hops += 1
        if self._hops > MAX_REDIRECTS:
            raise ValueError('Too many HTTP redirects.')
        validate_https_url(newurl, allow_example=self._allow_example, resolve_dns=self._resolve_dns)
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def _parse_retry_after(headers: dict[str, str] | None, now_ts: float) -> float | None:
    if not headers:
        return None
    raw = ''
    for k, v in headers.items():
        if str(k).lower() == 'retry-after':
            raw = str(v).strip()
            break
    if not raw:
        return None
    try:
        secs = float(raw)
        return max(1.0, secs) if secs > 0 else None
    except ValueError:
        pass
    try:
        dt = email.utils.parsedate_to_datetime(raw)
        delta = dt.timestamp() - now_ts
        return max(1.0, delta) if delta > 0 else None
    except (ValueError, TypeError, OverflowError, OSError):
        return None


TransportFn = Callable[[str, dict[str, str], float], tuple[int, dict[str, str], bytes]]


class NetworkGuard:
    """Thread-safe opt-in fetch guard with timeouts, rate limits, and backoff."""

    def __init__(
        self,
        *,
        clock: Callable[[], float] | None = None,
        transport: TransportFn | None = None,
    ) -> None:
        self._lock = threading.Lock()
        self._clock = clock or time.time
        self._transport = transport
        self._states: dict[str, dict[str, Any]] = {}

    @property
    def has_custom_transport(self) -> bool:
        return self._transport is not None

    def set_transport(self, transport: TransportFn | None) -> None:
        with self._lock:
            self._transport = transport

    def set_clock(self, clock: Callable[[], float] | None) -> None:
        with self._lock:
            self._clock = clock or time.time

    def now(self) -> float:
        with self._lock:
            return float(self._clock())

    def live_network_opted_in(self, *, extra_env: str = '', explicit_enabled: bool = False) -> bool:
        return live_network_opted_in(extra_env=extra_env, explicit_enabled=explicit_enabled)

    def _entry_locked(self, key: str) -> dict[str, Any]:
        return self._states.setdefault(key, {
            'failures': 0,
            'next_allowed_ts': 0.0,
            'last_success_ts': 0.0,
            'last_error': '',
            'last_status': 0,
            'in_flight': False,
        })

    def can_fetch(self, key: str) -> bool:
        with self._lock:
            now = float(self._clock())
            entry = self._entry_locked(key)
            return (not entry['in_flight']) and now >= float(entry['next_allowed_ts'])

    def begin_fetch(self, key: str) -> bool:
        with self._lock:
            now = float(self._clock())
            entry = self._entry_locked(key)
            if entry['in_flight'] or now < float(entry['next_allowed_ts']):
                return False
            entry['in_flight'] = True
            return True

    def record_success(self, key: str, *, min_interval: float = 0.0) -> None:
        with self._lock:
            now = float(self._clock())
            entry = self._entry_locked(key)
            entry['failures'] = 0
            entry['last_success_ts'] = now
            entry['last_error'] = ''
            entry['last_status'] = 200
            entry['next_allowed_ts'] = now + max(0.0, float(min_interval))
            entry['in_flight'] = False

    def record_failure(
        self,
        key: str,
        error: str,
        *,
        status_code: int = 0,
        retry_after: float | None = None,
    ) -> float:
        with self._lock:
            now = float(self._clock())
            entry = self._entry_locked(key)
            failures = int(entry['failures']) + 1
            entry['failures'] = failures
            entry['last_error'] = str(error or 'Fetch failed')[:200]
            entry['last_status'] = int(status_code or 0)
            exp_delay = min(BACKOFF_MAX_SEC, BACKOFF_BASE_SEC * (2 ** (failures - 1)))
            delay = max(exp_delay, float(retry_after)) if retry_after is not None else exp_delay
            entry['next_allowed_ts'] = now + delay
            entry['in_flight'] = False
            return delay

    def status_for(self, key: str) -> dict[str, Any]:
        with self._lock:
            return dict(self._entry_locked(key))

    def reset_key(self, key: str) -> None:
        with self._lock:
            self._states.pop(key, None)

    def fetch_bytes(
        self,
        key: str,
        url: str,
        *,
        headers: dict[str, str] | None = None,
        timeout: float | None = None,
        min_interval: float = 0.0,
    ) -> bytes:
        with self._lock:
            transport = self._transport
            clock = self._clock
        allow_example = transport is not None
        safe_url = validate_https_url(url, allow_example=allow_example, resolve_dns=(transport is None))
        if not self.begin_fetch(key):
            raise RuntimeError('Fetch skipped due to cooldown or in-flight request.')
        eff_timeout = DEFAULT_TIMEOUT_SEC if timeout is None else max(0.5, min(10.0, float(timeout)))
        req_headers = {'User-Agent': 'LumenStep-Widgets/1.0', **(headers or {})}
        try:
            if transport is not None:
                status, resp_headers, raw_body = transport(safe_url, req_headers, eff_timeout)
                body = raw_body if isinstance(raw_body, bytes) else str(raw_body).encode('utf-8')
                hdr_map = {str(k): str(v) for k, v in (resp_headers or {}).items()}
            else:
                req = Request(safe_url, method='GET', headers=req_headers)
                opener = build_opener(_SafeRedirectHandler(allow_example=False, resolve_dns=True))
                try:
                    with opener.open(req, timeout=eff_timeout) as resp:
                        status = int(getattr(resp, 'status', 200) or 200)
                        hdr_map = {str(k): str(v) for k, v in resp.headers.items()}
                        body = resp.read(MAX_RESPONSE_BYTES + 1)
                except HTTPError as exc:
                    with exc:
                        status = int(exc.code)
                        hdr_map = {str(k): str(v) for k, v in (exc.headers or {}).items()}
                        body = b''
            if len(body) > MAX_RESPONSE_BYTES:
                raise ValueError(f'Response exceeded {MAX_RESPONSE_BYTES} byte limit.')
            if status >= 400:
                retry_after = _parse_retry_after(hdr_map, float(clock()))
                self.record_failure(key, f'HTTP {status}', status_code=status, retry_after=retry_after)
                raise HTTPError(safe_url, status, f'HTTP {status}', hdr_map, None)
            self.record_success(key, min_interval=min_interval)
            return body
        except HTTPError:
            raise
        except Exception as exc:
            self.record_failure(key, str(exc), status_code=0)
            raise


# ---------------------------------------------------------------------------
# News & RSS Provider
# ---------------------------------------------------------------------------

def _local_tag(tag: str) -> str:
    return tag.rsplit('}', 1)[-1].lower() if '}' in tag else tag.lower()


def _strip_html(raw: str, limit: int) -> str:
    unescaped = html.unescape(raw or '')
    plain = _TAG_RE.sub(' ', unescaped)
    return ' '.join(plain.split())[:limit].strip()


def _parse_timestamp(raw: str) -> float:
    text = (raw or '').strip()
    if not text:
        return 0.0
    try:
        return email.utils.parsedate_to_datetime(text).timestamp()
    except (ValueError, TypeError, OverflowError, OSError):
        pass
    iso = text[:-1] + '+00:00' if text.endswith('Z') else text
    try:
        return datetime.fromisoformat(iso).timestamp()
    except (ValueError, TypeError, OverflowError, OSError):
        return 0.0


def _relative_age(stamp: float, now_ts: float) -> str:
    if stamp <= 0:
        return ''
    delta = max(0.0, now_ts - stamp)
    if delta < 3600:
        return f'{max(1, int(delta // 60))}m'
    if delta < 86400:
        return f'{int(delta // 3600)}h'
    return f'{int(delta // 86400)}d'


def _category_icon(category: str) -> str:
    return {
        'Tech': 'bolt',
        'Science': 'sparkle',
        'Design': 'star',
    }.get(category, 'bookmark')


def parse_feed_xml(
    raw: bytes,
    *,
    feed_id: str,
    feed_name: str,
    category: str,
    now_ts: float | None = None,
) -> list[dict[str, Any]]:
    """Parse RSS 2.0 or Atom 1.0 bytes safely (no DTD/ENTITY expansion)."""
    if not raw or _DOCTYPE_OR_ENTITY_RE.search(raw[:8192]):
        raise ValueError('Unsafe or empty XML feed.')
    root = ET.fromstring(raw)
    root_tag = _local_tag(root.tag)
    now = time.time() if now_ts is None else float(now_ts)
    icon = _category_icon(category)
    stories: list[dict[str, Any]] = []

    if root_tag == 'rss' or root_tag == 'rdf':
        items = [el for el in root.iter() if _local_tag(el.tag) == 'item']
        for item in items:
            fields: dict[str, str] = {}
            for child in item:
                ctag = _local_tag(child.tag)
                if ctag not in fields and child.text:
                    fields[ctag] = child.text
            link_raw = fields.get('link') or ''
            try:
                url = validate_https_url(link_raw, allow_example=True, resolve_dns=False)
            except ValueError:
                continue
            title = _strip_html(fields.get('title') or '', 140)
            if not title:
                continue
            summary = _strip_html(fields.get('description') or fields.get('encoded') or '', 220)
            stamp = _parse_timestamp(fields.get('pubdate') or fields.get('date') or '')
            sid = 'rss-' + hashlib.sha256(f'{feed_id}|{url}'.encode('utf-8')).hexdigest()[:10]
            stories.append({
                'id': sid,
                'feed_id': feed_id,
                'category': category,
                'source': feed_name,
                'age': _relative_age(stamp, now),
                'icon': icon,
                'title': title,
                'summary': summary,
                'url': url,
                'stamp': stamp,
            })
    elif root_tag == 'feed':
        entries = [el for el in root if _local_tag(el.tag) == 'entry']
        for entry in entries:
            title_raw = ''
            summary_raw = ''
            date_raw = ''
            link_raw = ''
            for child in entry:
                ctag = _local_tag(child.tag)
                if ctag == 'title' and not title_raw and child.text:
                    title_raw = child.text
                elif ctag in ('summary', 'content') and not summary_raw and child.text:
                    summary_raw = child.text
                elif ctag in ('updated', 'published') and not date_raw and child.text:
                    date_raw = child.text
                elif ctag == 'link':
                    rel = (child.attrib.get('rel') or 'alternate').lower()
                    href = child.attrib.get('href') or (child.text or '')
                    if rel == 'alternate' and href and not link_raw:
                        link_raw = href
                    elif not link_raw and href:
                        link_raw = href
            try:
                url = validate_https_url(link_raw, allow_example=True, resolve_dns=False)
            except ValueError:
                continue
            title = _strip_html(title_raw, 140)
            if not title:
                continue
            summary = _strip_html(summary_raw, 220)
            stamp = _parse_timestamp(date_raw)
            sid = 'rss-' + hashlib.sha256(f'{feed_id}|{url}'.encode('utf-8')).hexdigest()[:10]
            stories.append({
                'id': sid,
                'feed_id': feed_id,
                'category': category,
                'source': feed_name,
                'age': _relative_age(stamp, now),
                'icon': icon,
                'title': title,
                'summary': summary,
                'url': url,
                'stamp': stamp,
            })
    else:
        raise ValueError(f'Unsupported feed root element: {root_tag}')
    return stories


def dedupe_stories(stories: list[dict[str, Any]], *, max_items: int = 30) -> list[dict[str, Any]]:
    by_url: dict[str, dict[str, Any]] = {}
    for story in stories:
        url_key = str(story.get('url') or '').strip().rstrip('/').lower()
        if not url_key:
            continue
        prev = by_url.get(url_key)
        if prev is None or float(story.get('stamp') or 0.0) > float(prev.get('stamp') or 0.0):
            by_url[url_key] = story
    by_title: dict[tuple[str, str], dict[str, Any]] = {}
    for story in by_url.values():
        tkey = (str(story.get('title') or '').strip().lower(), str(story.get('feed_id') or '').strip())
        prev = by_title.get(tkey)
        if prev is None or float(story.get('stamp') or 0.0) > float(prev.get('stamp') or 0.0):
            by_title[tkey] = story
    ordered = sorted(by_title.values(), key=lambda s: float(s.get('stamp') or 0.0), reverse=True)
    return ordered[:max(1, int(max_items))]


class RssFeedProvider:
    """Opt-in RSS/Atom fetcher with deduplication, backoff, and disk cache."""

    def __init__(
        self,
        guard: NetworkGuard,
        cache_path: Path | None,
        *,
        enabled: bool = False,
    ) -> None:
        self._guard = guard
        self._cache_path = cache_path
        self._enabled = enabled
        self._lock = threading.Lock()
        self._memory_cache: dict[str, Any] | None = None

    def configure(self, *, enabled: bool | None = None) -> None:
        if enabled is not None:
            with self._lock:
                self._enabled = bool(enabled)

    def _eligible_feeds(self, feeds: list[dict[str, Any]]) -> list[dict[str, Any]]:
        allow_example = self._guard.has_custom_transport
        out: list[dict[str, Any]] = []
        for feed in feeds:
            if not isinstance(feed, dict) or not feed.get('enabled', True):
                continue
            raw_url = str(feed.get('url') or '').strip()
            try:
                safe_url = validate_https_url(raw_url, allow_example=allow_example, resolve_dns=False)
            except ValueError:
                continue
            out.append({**feed, 'url': safe_url})
        return out

    def is_configured(self, feeds: list[dict[str, Any]]) -> bool:
        with self._lock:
            enabled = self._enabled
        if not self._guard.live_network_opted_in(extra_env='LUMEN_WIDGET_NEWS_LIVE', explicit_enabled=enabled):
            return False
        return bool(self._eligible_feeds(feeds))

    def cached_payload(self) -> dict[str, Any] | None:
        with self._lock:
            if self._memory_cache is not None:
                return dict(self._memory_cache)
        disk = read_json_cache(self._cache_path)
        if disk is not None and isinstance(disk.get('stories'), list):
            stale = {**disk, 'live': False, 'stale': True}
            with self._lock:
                self._memory_cache = dict(stale)
            return dict(stale)
        return None

    def fetch_feeds(self, feeds: list[dict[str, Any]], *, min_interval: float = 900.0) -> dict[str, Any] | None:
        if not self.is_configured(feeds):
            return self.cached_payload()
        eligible = self._eligible_feeds(feeds)
        now = self._guard.now()
        collected: list[dict[str, Any]] = []
        any_ok = False
        last_err = ''
        for feed in eligible:
            url = feed['url']
            try:
                body = self._guard.fetch_bytes(f'rss:{url}', url, min_interval=min_interval)
                parsed = parse_feed_xml(
                    body,
                    feed_id=str(feed.get('id') or 'feed'),
                    feed_name=str(feed.get('name') or 'RSS Feed'),
                    category=str(feed.get('category') or 'Tech'),
                    now_ts=now,
                )
                collected.extend(parsed)
                any_ok = True
            except Exception as exc:
                last_err = str(exc)[:160]
        if any_ok:
            stories = dedupe_stories(collected, max_items=30)
            payload = {
                'stories': stories,
                'live': True,
                'stale': False,
                'fetched_ts': now,
                'error': last_err,
            }
            with self._lock:
                self._memory_cache = dict(payload)
            write_json_cache(self._cache_path, payload)
            return payload
        cached = self.cached_payload()
        if cached is not None:
            stale = {**cached, 'live': False, 'stale': True, 'error': last_err or str(cached.get('error') or '')}
            with self._lock:
                self._memory_cache = dict(stale)
            return stale
        return None


# ---------------------------------------------------------------------------
# Stocks & Finance Provider
# ---------------------------------------------------------------------------

def is_us_market_open(now_ts: float | None = None) -> bool:
    ts = time.time() if now_ts is None else float(now_ts)
    dt = datetime.fromtimestamp(ts, tz=_NY_TZ)
    if dt.weekday() >= 5:
        return False
    mins = dt.hour * 60 + dt.minute
    return (9 * 60 + 30) <= mins < (16 * 60)


@runtime_checkable
class QuoteProvider(Protocol):
    def fetch_quotes(self, symbols: list[str]) -> dict[str, dict[str, Any]]:
        """Return {symbol: {'price': float, 'name'?: str, 'series'?: dict[str, list[float]]}}."""
        ...


class HttpQuoteProvider:
    """Configurable HTTPS JSON quote provider backed by NetworkGuard."""

    def __init__(self, guard: NetworkGuard, endpoint: str, *, api_key: str = '') -> None:
        self._guard = guard
        self._endpoint = endpoint.strip()
        self._api_key = api_key.strip()

    def fetch_quotes(self, symbols: list[str]) -> dict[str, dict[str, Any]]:
        clean_syms = [s.strip().upper() for s in symbols if _SYMBOL_RE.match(s.strip().upper())]
        if not clean_syms or not self._endpoint:
            return {}
        sym_csv = ','.join(clean_syms)
        url = self._endpoint.replace('{symbols}', quote(sym_csv, safe=','))
        if '{api_key}' in url:
            if not self._api_key:
                raise ValueError('API key required for quote endpoint.')
            url = url.replace('{api_key}', quote(self._api_key, safe=''))
            headers: dict[str, str] = {}
        else:
            headers = {'Authorization': f'Bearer {self._api_key}'} if self._api_key else {}
        if '{symbols}' not in self._endpoint:
            sep = '&' if '?' in url else '?'
            url = f'{url}{sep}symbols={quote(sym_csv, safe=",")}'
        raw = self._guard.fetch_bytes('stocks:http', url, headers=headers)
        data = json.loads(raw.decode('utf-8', errors='replace'))
        return _normalize_quote_response(data)


def _normalize_quote_response(data: Any) -> dict[str, dict[str, Any]]:
    out: dict[str, dict[str, Any]] = {}
    if isinstance(data, dict) and 'quotes' in data:
        payload = data['quotes']
    else:
        payload = data
    if isinstance(payload, list):
        for item in payload:
            if not isinstance(item, dict):
                continue
            sym = str(item.get('symbol') or '').strip().upper()
            if not _SYMBOL_RE.match(sym):
                continue
            try:
                price = float(item['price'])
            except (KeyError, TypeError, ValueError):
                continue
            if price > 0:
                out[sym] = {
                    'price': price,
                    'name': str(item.get('name') or sym)[:32],
                    'series': item.get('series') if isinstance(item.get('series'), dict) else None,
                }
    elif isinstance(payload, dict):
        for raw_sym, item in payload.items():
            sym = str(raw_sym or '').strip().upper()
            if not _SYMBOL_RE.match(sym):
                continue
            if isinstance(item, (int, float)) and not isinstance(item, bool) and float(item) > 0:
                out[sym] = {'price': float(item), 'name': sym, 'series': None}
            elif isinstance(item, dict):
                try:
                    price = float(item['price'])
                except (KeyError, TypeError, ValueError):
                    continue
                if price > 0:
                    out[sym] = {
                        'price': price,
                        'name': str(item.get('name') or sym)[:32],
                        'series': item.get('series') if isinstance(item.get('series'), dict) else None,
                    }
    return out


class StocksQuoteService:
    """Rate-limited, market-hours-aware market quote service with disk cache."""

    def __init__(
        self,
        guard: NetworkGuard,
        cache_path: Path | None,
        *,
        provider: QuoteProvider | None = None,
        endpoint: str = '',
        api_key: str = '',
        enabled: bool = False,
    ) -> None:
        self._guard = guard
        self._cache_path = cache_path
        self._provider = provider
        self._endpoint = endpoint.strip()
        self._api_key = api_key.strip()
        self._enabled = enabled
        self._lock = threading.Lock()
        self._memory_cache: dict[str, Any] | None = None

    def configure(
        self,
        *,
        provider: QuoteProvider | None = None,
        endpoint: str | None = None,
        api_key: str | None = None,
        enabled: bool | None = None,
    ) -> None:
        with self._lock:
            if provider is not None:
                self._provider = provider
            if endpoint is not None:
                self._endpoint = endpoint.strip()
            if api_key is not None:
                self._api_key = api_key.strip()
            if enabled is not None:
                self._enabled = bool(enabled)

    def _effective_endpoint(self) -> str:
        with self._lock:
            ep = self._endpoint
        return ep or (os.environ.get('LUMEN_WIDGET_STOCKS_ENDPOINT') or '').strip()

    def _effective_api_key(self) -> str:
        with self._lock:
            key = self._api_key
        return key or (os.environ.get('LUMEN_WIDGET_STOCKS_API_KEY') or '').strip()

    def is_configured(self) -> bool:
        with self._lock:
            if self._provider is not None:
                return True
            enabled = self._enabled
        if not self._guard.live_network_opted_in(extra_env='LUMEN_WIDGET_STOCKS_LIVE', explicit_enabled=enabled):
            return False
        ep = self._effective_endpoint()
        if not ep:
            return False
        try:
            validate_https_url(ep, allow_example=self._guard.has_custom_transport, resolve_dns=False)
        except ValueError:
            return False
        return True

    def poll_policy(self, now_ts: float | None = None) -> dict[str, Any]:
        ts = self._guard.now() if now_ts is None else float(now_ts)
        if not self.is_configured() or is_us_market_open(ts):
            return {
                'mode': 'polled',
                'interval_seconds': 300,
                'coalesce_seconds': 120,
                'effective_mode': 'polled',
            }
        return {
            'mode': 'polled',
            'interval_seconds': 900,
            'coalesce_seconds': 300,
            'effective_mode': 'polled',
        }

    def cached_payload(self) -> dict[str, Any] | None:
        with self._lock:
            if self._memory_cache is not None:
                return dict(self._memory_cache)
        disk = read_json_cache(self._cache_path)
        if disk is not None and isinstance(disk.get('quotes'), dict):
            stale = {**disk, 'live': False, 'stale': True}
            with self._lock:
                self._memory_cache = dict(stale)
            return dict(stale)
        return None

    def fetch(self, symbols: list[str]) -> dict[str, Any] | None:
        if not self.is_configured():
            return self.cached_payload()
        clean_syms = [s.strip().upper() for s in symbols if _SYMBOL_RE.match(s.strip().upper())]
        if not clean_syms:
            return self.cached_payload()
        now = self._guard.now()
        min_interval = 300.0 if is_us_market_open(now) else 900.0
        if not self._guard.begin_fetch('stocks:quotes'):
            cached = self.cached_payload()
            if cached is not None:
                return {**cached, 'live': False, 'stale': True}
            return None

        with self._lock:
            custom = self._provider
        try:
            if custom is not None:
                raw_quotes = custom.fetch_quotes(clean_syms)
            else:
                http_prov = HttpQuoteProvider(
                    self._guard,
                    self._effective_endpoint(),
                    api_key=self._effective_api_key(),
                )
                raw_quotes = http_prov.fetch_quotes(clean_syms)
            normalized = _normalize_quote_response(raw_quotes)
            if not normalized:
                raise ValueError('No quotes returned by provider.')
        except HTTPError as exc:
            hdrs = dict(exc.headers.items()) if getattr(exc, 'headers', None) else None
            retry_after = _parse_retry_after(hdrs, now)
            self._guard.record_failure('stocks:quotes', f'HTTP {exc.code}', status_code=exc.code, retry_after=retry_after)
            cached = self.cached_payload()
            if cached is not None:
                stale = {**cached, 'live': False, 'stale': True, 'error': f'HTTP {exc.code}'}
                with self._lock:
                    self._memory_cache = dict(stale)
                return stale
            return None
        except Exception as exc:
            self._guard.record_failure('stocks:quotes', str(exc), status_code=0)
            cached = self.cached_payload()
            if cached is not None:
                stale = {**cached, 'live': False, 'stale': True, 'error': str(exc)[:160]}
                with self._lock:
                    self._memory_cache = dict(stale)
                return stale
            return None

        prev = self.cached_payload() or {}
        merged_quotes: dict[str, dict[str, Any]] = dict(prev.get('quotes') or {})
        for sym, q in normalized.items():
            price = round(float(q['price']), 2)
            prev_entry = merged_quotes.get(sym) if isinstance(merged_quotes.get(sym), dict) else {}
            prev_series = prev_entry.get('series') if isinstance(prev_entry.get('series'), dict) else {}
            incoming_series = q.get('series') if isinstance(q.get('series'), dict) else {}
            series_out: dict[str, list[float]] = {}
            for rk in ('1D', '1W', '1M'):
                inc = incoming_series.get(rk)
                if isinstance(inc, list) and len(inc) >= 2:
                    series_out[rk] = [float(v) for v in inc[-_MAX_SERIES_POINTS:]]
                else:
                    hist = prev_series.get(rk)
                    if isinstance(hist, list) and hist:
                        pts = [float(v) for v in hist]
                        pts.append(price)
                        series_out[rk] = pts[-_MAX_SERIES_POINTS:]
                    else:
                        series_out[rk] = [price, price]
            merged_quotes[sym] = {
                'name': str(q.get('name') or prev_entry.get('name') or sym)[:32],
                'price': price,
                'series': series_out,
            }

        self._guard.record_success('stocks:quotes', min_interval=min_interval)
        payload = {
            'quotes': merged_quotes,
            'live': True,
            'stale': False,
            'fetched_ts': now,
            'error': '',
        }
        with self._lock:
            self._memory_cache = dict(payload)
        write_json_cache(self._cache_path, payload)
        return payload
