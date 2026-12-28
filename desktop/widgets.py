# SPDX-License-Identifier: GPL-2.0-or-later
"""LumenStep Desktop Widgets Broker, 16-Cell Validator, Sandbox & Studio Synthesizer.

Core architecture invariants:
- Documents, not mini-apps: widgets emit validated declarative primitive trees
  rendered natively by one standalone Objective-C/LumenKit host (`LumenWidgets`).
  Zero WebViews, zero JS engines, zero compile step.
- Standardized size classes on the 24-unit grid: Small (1x1, 168x168),
  Medium (2x1, 360x168), Large (2x2, 360x360), and Wide (3x1, 552x168).
- Drop-in plugin/bundle registration via `desktop/widget_bundles/<slug>/`
  (`widget_registry.py`) so new widgets ship without touching core engine files.
- Adaptive refresh policies: event-driven first, shared minute/second ticks
  armed only when needed, and coalesced polled timers; 0.0 wakeups when occluded.
- Visibility scopes: Desktop Only, Lock Screen Only ("At a Glance"), or Both,
  enforcing strict private-data exclusion on the Lock Screen.
- Hermetic one-shot Python 3 sandbox: optional `source.py` scripts execute inside
  ephemeral Bubblewrap (`bwrap --unshare-all`) workers with no `$HOME`, no raw
  network, no Wayland socket, no session bus, no `lumen-mcp.sock`, bounded CPU &
  RAM limits, and exit immediately after returning JSON.
- Purposeful Lifetime: when 0 widgets are placed and the Studio window is closed,
  `LumenWidgets` exits cleanly (0 processes in RAM).
"""
from __future__ import annotations

from concurrent.futures import ThreadPoolExecutor
from copy import deepcopy
from dataclasses import dataclass, field
from datetime import date, datetime, timedelta, timezone
import email.utils
from http.client import HTTPException
import ipaddress
import json
import math
import os
from pathlib import Path
import plistlib
import re
import resource
import shutil
import socket
import sqlite3
import stat
import struct
import subprocess
import sys
import tempfile
import threading
import time
from typing import Any, Callable
from urllib.error import HTTPError, URLError
from urllib.parse import quote, unquote, urlparse
from urllib.request import HTTPRedirectHandler, Request, build_opener
import uuid
from zoneinfo import ZoneInfo

try:
    import cairo
except ImportError:  # pragma: no cover
    cairo = None

try:
    from gi.repository import Gio, GLib
except ImportError:  # pragma: no cover
    Gio = None
    GLib = None

try:
    import appearance
    DEFAULT_ACCENT = appearance.DEFAULT_ACCENT
    DEFAULT_FONT_FAMILY = appearance.DEFAULT_FONT_FAMILY
    optical_family = appearance.optical_family
except ImportError:  # pragma: no cover - pure-Python fallback without PyGObject
    appearance = None
    DEFAULT_ACCENT = '#4263EB'
    DEFAULT_FONT_FAMILY = 'Google Sans Flex'

    def optical_family(size):
        return 'Google Sans Flex Display' if size >= 20 else DEFAULT_FONT_FAMILY

try:
    import clock_calendar
except ImportError:  # pragma: no cover
    clock_calendar = None

from lumen_mcp import (
    _MBOX_SEPARATOR,
    _PROTECTED_REL_PREFIXES,
    is_protected_credential_path as is_protected_path,
    parse_mail_message,
    search_contacts_stores,
    split_mbox,
)
import clock_format
import my_place
import widget_author
import widget_network
import widget_producers
import widget_registry
import widget_secrets
import widget_weather


WIDGET_SCHEMA_VERSION = 1
SOCKET_FILENAME = 'lumen-widgets.sock'
LOCK_WIDGETS_FILENAME = 'lumen-lock-widgets.json'
WIDGETS_REL_DIR = 'lumenstep/widgets'

SIZE_ORDER: tuple[str, ...] = ('small', 'medium', 'large', 'wide')
SIZE_DIMENSIONS: dict[str, tuple[int, int]] = {
    'small': (168, 168),   # 1x1
    'medium': (360, 168),  # 2x1
    'large': (360, 360),   # 2x2
    'wide': (552, 168),    # 3x1
}
SIZE_GRID_SPANS: dict[str, tuple[int, int]] = {
    'small': (1, 1),
    'medium': (2, 1),
    'large': (2, 2),
    'wide': (3, 1),
}
SIZE_LABELS: dict[str, str] = {
    'small': 'Small (1×1)',
    'medium': 'Medium (2×1)',
    'large': 'Large (2×2)',
    'wide': 'Wide (3×1)',
}
ITEM_SIZE_DIMENSIONS: dict[str, tuple[int, int]] = {
    'icon': (72, 72),
    **SIZE_DIMENSIONS,
}

VISIBILITY_SCOPES = frozenset({'desktop', 'lock_screen', 'both'})
VISIBILITY_LABELS: dict[str, str] = {
    'desktop': 'Desktop Only',
    'lock_screen': 'Lock Screen Only',
    'both': 'Desktop & Lock Screen',
}

REFRESH_MODES = frozenset({'event', 'minute', 'second', 'adaptive', 'polled'})
POLLED_SECONDS_MIN = 15
CAROUSEL_CONTROLS = frozenset({'auto', 'tabs', 'arrows', 'dots'})
TOGGLE_STYLES = frozenset({'switch', 'pill'})
PLUGIN_REGISTRY = widget_registry.default_registry()
GRID_GAP = 24
CELL_STRIDE = 96
MERGE_RADIUS = 26
PANEL_RESERVATION = 36
DOCK_RESERVATION = 72
CARD_PADDING = 14
DEFAULT_OUTPUT_SIZE = (1440, 900)
ITEM_KINDS = frozenset({'widget', 'app', 'group'})
CLOCK_FACE_STYLES = frozenset({'scallop', 'chronograph', 'stacked'})
# Display ids without EDID identity. `primary` follows the first display and
# `connector:NAME` follows a port. Any other id names one physical monitor.
PRIMARY_DISPLAY_ID = 'primary'
CONNECTOR_ID_PREFIX = 'connector:'
OUTPUT_SETTLE_MS = 300
ONLINE_CALENDAR_REVISIONS = ('library.changed', 'accounts.updated')
MIN_TARGET = 32
# `LMBarButton` metrics (LMTypeActionSize, 2 x LMSpace3, LMSizeIcon + LMSpace2).
BUTTON_FONT_SIZE = 14
BUTTON_WEIGHT = 1.08  # semibold runs wider than the regular estimate
BUTTON_PADDING = 24
BUTTON_ICON_SLOT = 28
GAUGE_DIAL_HEIGHT = 84.0      # resting dial height; a column may stretch or squeeze it
GAUGE_DIAL_MIN = 44.0
GAUGE_DIAL_MAX = 200.0
GAUGE_UNIT_MIN = 64.0         # smaller dials move the unit line below the value to the caption row
GAUGE_ROW = 16.0
MERIDIEM_SIZE = 12            # AM or PM beside clock digits too wide to share their size
MERIDIEM_GAP = 4.0
SPARKLINE_ROW = 18.0
LIST_ICON_SLOT = 22.0          # a row's leading symbol and the gap after it
MPRIS_PREFIX = 'org.mpris.MediaPlayer2.'
MPRIS_PATH = '/org/mpris/MediaPlayer2'
MPRIS_PLAYER = 'org.mpris.MediaPlayer2.Player'
DBUS_PROPERTIES = 'org.freedesktop.DBus.Properties'
UPOWER_BUS_NAME = 'org.freedesktop.UPower'
UPOWER_PATH = '/org/freedesktop/UPower'
UPOWER_IFACE = 'org.freedesktop.UPower'
UPOWER_DEVICE_IFACE = 'org.freedesktop.UPower.Device'
UPOWER_DEVICES_PREFIX = '/org/freedesktop/UPower/devices/'
UPOWER_SOURCE_TYPES = frozenset({'power.batteries', 'power.devices'})
UPOWER_WATCHED_PROPERTIES = frozenset({
    'Percentage', 'State', 'IsPresent', 'Online',
    'WarningLevel', 'BatteryLevel', 'PowerSupply', 'Model', 'IconName',
})
SCREEN_TIME_STORE_REL = Path('.local') / 'state' / 'lumenstep' / 'widgets' / 'screen-time.json'
SCREEN_TIME_MAX_SPAN_SEC = 4 * 3600
SCREEN_TIME_MAX_DAYS = 14
SCREEN_TIME_ROLLUP_SEC = 60.0
SCREEN_TIME_IGNORED_APP_IDS = frozenset({'LumenWidgets', 'LumenShell', 'LumenMenus', 'LumenPanel'})
MAIL_PEEK_MAX_FILE_BYTES = 2 * 1024 * 1024
MAIL_PEEK_SKIP_FOLDERS = frozenset({'drafts', 'trash', 'sent', 'junk', 'spam'})
MPRIS_ACTIONS = {
    'media.play_pause': 'PlayPause',
    'media.previous': 'Previous',
    'media.next': 'Next',
}
MEDIA_FIXTURE = 'lumen-mpris-test.json'
CONTINUITY_FIXTURE = 'lumen-continuity-widget-test.json'
WALLPAPER_DRAG_FILE = 'lumen-widget-drag.json'

PRIMITIVE_TYPES = frozenset({
    'column', 'row', 'grid', 'stack', 'spacer',
    'text', 'number', 'countdown', 'symbol', 'image',
    'progress', 'gauge', 'sparkline', 'list',
    'clockFace', 'calendarGrid',
    'button', 'switch', 'toggle', 'textInput', 'carousel', 'dropTarget',
})

TEXT_ROLES: dict[str, tuple[int, int, int]] = {
    'caption': (12, 16, 400),
    'label': (14, 20, 400),
    'medium': (14, 20, 500),
    'action': (14, 20, 600),
    'body': (16, 22, 400),
    'heading': (18, 24, 600),
    'title': (24, 30, 600),
    'display': (40, 46, 600),
}

TONE_ROLES = frozenset({'ink', 'secondary', 'accent', 'success', 'warning', 'danger'})
BUTTON_STYLES = frozenset({'tonal', 'primary', 'outlined', 'subtle'})
PROGRESS_STYLES = frozenset({'linear', 'circular'})
GAUGE_STYLES = frozenset({'ring', 'arc'})
SPARKLINE_STYLES = frozenset({'area', 'line', 'bars'})
DROP_ACCEPTS = frozenset({'files', 'text', 'any'})
COUNTDOWN_FORMATS = frozenset({'auto', 'days', 'hours', 'clock'})

# Shared with the Desktop MCP catalog, so every authoring agent gets the same instruction.
TIME_FORMAT_HINT = (
    'Wall times follow the desktop 12h/24h preference: on text and number nodes set "format": "time" and bind an '
    'ISO-8601 datetime or "HH:MM" (optional "timeFormat": auto|12h|24h). In source.py call ctx.format_time(value) '
    'or read ctx.time_format and ctx.use_24h. Never hard-code strftime("%H:%M") or "%I:%M %p".'
)

ALLOWED_SYMBOLS = frozenset({
    'star', 'clock', 'calendar', 'folder', 'person', 'check', 'plus', 'minus',
    'refresh', 'sun', 'moon', 'cloud', 'bolt', 'heart', 'trophy', 'chart',
    'disk', 'phone', 'bookmark', 'play', 'pause', 'mail', 'drop', 'sparkle',
    'music', 'photo',
}) | widget_weather.SYMBOLS
FALLBACK_SYMBOL = 'sparkle'  # a bound symbol name that the data did not supply

BUILTIN_SOURCES = frozenset({
    'none',
    'clock',
    'world_clock',
    'calendar.next',
    'calendar.month',
    'files.folder',
    'files.photos',
    'contact.card',
    'sky.daylight',
    'activities.live',
    'bookmark.work',
    'habit.checkin',
    'focus.timer',
    'time.progress',
    'power.devices',
    'system.disk',
    'system.telemetry',
    'media.mpris',
    'continuity.peer',
    widget_weather.SOURCE,
    'python',
}) | widget_producers.SOURCES | PLUGIN_REGISTRY.source_types()

# Sources that reach the network through the broker. They refresh off the main loop, on an interval.
NETWORK_SOURCES = frozenset({widget_weather.SOURCE})
REFRESH_SECONDS_MIN = 60
REFRESH_SECONDS_MAX = 86400
REFRESH_RETRY_SECONDS = 300   # after a failed fetch, while the card is visible

PRIVATE_LOCAL_SOURCES = frozenset({
    'calendar.next',
    'calendar.month',
    'files.folder',
    'files.photos',
    'contact.card',
    'bookmark.work',
    'continuity.peer',
}) | widget_producers.SOURCES | PLUGIN_REGISTRY.private_sources()


def _all_sources() -> frozenset[str]:
    return BUILTIN_SOURCES | PLUGIN_REGISTRY.source_types()


def _all_private_sources() -> frozenset[str]:
    return PRIVATE_LOCAL_SOURCES | PLUGIN_REGISTRY.private_sources()


def _widget_is_private(bundle: dict[str, Any]) -> bool:
    grants = bundle.get('grants') if isinstance(bundle.get('grants'), dict) else {}
    loc = set(grants.get('local_sources') or [])
    src_t = str((bundle.get('source') or {}).get('type') or 'none')
    all_priv = _all_private_sources()
    if src_t in all_priv or (loc & all_priv):
        return True
    if bool(bundle.get('private', False)):
        return True
    return bool(secret_settings(bundle))

MOMENT_CONDITIONS = frozenset({
    'always',
    'external_display',
    'continuity_paired',
})

FORBIDDEN_NODE_KEYS = frozenset({
    'html', 'webview', 'css', 'script', 'onclick', 'onload', 'iframe',
    'x', 'y', 'left', 'top', 'fontSize', 'fontFamily', 'color', 'backgroundColor',
    'command', 'shell', 'exec',
})

FORBIDDEN_ACTION_PREFIXES = (
    'shell:', 'exec:', 'sh:', 'bash:', 'cmd:', 'mail.send', 'files.delete_permanent',
)

# Offline world city coordinates & timezones for zero-network "Someone's Sky" & World Clock.
WORLD_CITIES: dict[str, tuple[str, float, float, str]] = {
    'chicago': ('Chicago', 41.8781, -87.6298, 'America/Chicago'),
    'new york': ('New York', 40.7128, -74.0060, 'America/New_York'),
    'san francisco': ('San Francisco', 37.7749, -122.4194, 'America/Los_Angeles'),
    'seattle': ('Seattle', 47.6062, -122.3321, 'America/Los_Angeles'),
    'toronto': ('Toronto', 43.6532, -79.3832, 'America/Toronto'),
    'london': ('London', 51.5072, -0.1276, 'Europe/London'),
    'dublin': ('Dublin', 53.3498, -6.2603, 'Europe/Dublin'),
    'paris': ('Paris', 48.8566, 2.3522, 'Europe/Paris'),
    'berlin': ('Berlin', 52.5200, 13.4050, 'Europe/Berlin'),
    'zurich': ('Zurich', 47.3769, 8.5417, 'Europe/Zurich'),
    'tokyo': ('Tokyo', 35.6762, 139.6503, 'Asia/Tokyo'),
    'seoul': ('Seoul', 37.5665, 126.9780, 'Asia/Seoul'),
    'singapore': ('Singapore', 1.3521, 103.8198, 'Asia/Singapore'),
    'sydney': ('Sydney', -33.8688, 151.2093, 'Australia/Sydney'),
    'auckland': ('Auckland', -36.8509, 174.7645, 'Pacific/Auckland'),
    'mumbai': ('Mumbai', 19.0760, 72.8777, 'Asia/Kolkata'),
    'sao paulo': ('Sao Paulo', -23.5505, -46.6333, 'America/Sao_Paulo'),
    'honolulu': ('Honolulu', 21.3069, -157.8583, 'Pacific/Honolulu'),
    'reykjavik': ('Reykjavik', 64.1466, -21.9426, 'Atlantic/Reykjavik'),
}

CATEGORIES: tuple[tuple[str, str], ...] = (
    ('all', 'All'),
    ('time_weather', 'Time & Weather'),
    ('productivity', 'Productivity'),
    ('system_media', 'System & Media'),
    ('utilities_ai', 'Utilities & AI'),
)
CATEGORY_ALIASES: dict[str, str] = {
    'all': 'all',
    'time_weather': 'time_weather',
    'clock': 'time_weather',
    'weather': 'time_weather',
    'dates': 'time_weather',
    'productivity': 'productivity',
    'habits': 'productivity',
    'system_media': 'system_media',
    'media': 'system_media',
    'system': 'system_media',
    'tools': 'system_media',
    'utilities_ai': 'utilities_ai',
    'utilities': 'utilities_ai',
    'ai': 'utilities_ai',
    'sports': 'utilities_ai',
    'finance': 'utilities_ai',
}
CATEGORY_LABELS: dict[str, str] = dict(CATEGORIES)


def normalize_category(raw: Any) -> str:
    key = str(raw or 'utilities_ai').strip().lower().replace(' ', '_').replace('&', '').replace('__', '_')
    return CATEGORY_ALIASES.get(key, 'utilities_ai')


def category_label(raw: Any) -> str:
    cid = normalize_category(raw)
    return CATEGORY_LABELS.get(cid, 'Utilities & AI')


def refresh_policy_summary(policy: dict[str, Any]) -> str:
    mode = str(policy.get('mode') or 'event')
    if mode == 'event':
        return 'Event-driven'
    if mode == 'minute':
        return 'Minute sync'
    if mode == 'second':
        return 'Live 1s'
    if mode == 'adaptive':
        base = str(policy.get('base') or 'minute')
        active = str(policy.get('active') or 'second')
        return f'Adaptive ({base}/{active})'
    if mode == 'polled':
        every = int(policy.get('interval_seconds') or 60)
        if every >= 3600 and every % 3600 == 0:
            return f'Polled {every // 3600}h'
        if every >= 60:
            return f'Polled {every // 60}m'
        return f'Polled {every}s'
    return 'Event-driven'


def default_runtime_dir() -> Path:
    run = os.environ.get('LUMEN_RUN') or os.environ.get('XDG_RUNTIME_DIR')
    if run:
        return Path(run)
    return Path(f'/tmp/lumen-runtime-{os.getuid()}')


def default_widgets_dir() -> Path:
    override = os.environ.get('LUMEN_WIDGETS_DIR')
    if override:
        return Path(override)
    data = os.environ.get('XDG_DATA_HOME')
    base = Path(data) if data else (Path.home() / '.local/share')
    return base / WIDGETS_REL_DIR


def _atomic_write_private(path: Path, payload: bytes, mode: int = 0o600) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(prefix=f'.{path.name}.', dir=str(path.parent))
    tmp_path = Path(tmp_name)
    try:
        os.fchmod(fd, mode)
        with os.fdopen(fd, 'wb') as handle:
            handle.write(payload)
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(tmp_path, path)
    except Exception:
        try:
            tmp_path.unlink(missing_ok=True)
        except OSError:
            pass
        raise


def _local_path(raw: Any, home: Path | None = None) -> Path | None:
    if not isinstance(raw, str) or not raw.strip():
        return None
    if raw.lstrip().startswith('//') or re.match(r'\s*[a-zA-Z][a-zA-Z0-9+.-]*:', raw):
        return None
    try:
        path = (home / raw[2:] if home is not None and raw.startswith('~/') else Path(raw).expanduser())
        if is_protected_path(path) or (home is not None and is_protected_path(path, home)):
            return None
        return path.absolute()
    except (OSError, ValueError, RuntimeError):
        return None


def _local_image(raw: Any, home: Path | None = None) -> str:
    path = _local_path(raw, home)
    if path is None or path.suffix.lower() not in {'.png', '.jpg', '.jpeg', '.webp', '.gif', '.bmp', '.tiff', '.tif', '.avif', '.heic'}:
        return ''
    return str(path) if path.is_file() and os.access(path, os.R_OK) else ''


def _percent(value: Any) -> float:
    try:
        number = float(value)
    except (TypeError, ValueError, OverflowError):
        return 0.0
    return max(0.0, min(100.0, number)) if math.isfinite(number) else 0.0


def _finite_number(value: Any) -> float | None:
    """A finite float from a number or numeric string; None for anything else."""
    if isinstance(value, bool) or not isinstance(value, (int, float, str)):
        return None
    try:
        number = float(value)
    except (ValueError, OverflowError):
        return None
    return number if math.isfinite(number) else None


def _hex_to_rgb(hex_color: str) -> tuple[float, float, float]:
    s = (hex_color or '#000000').strip().lstrip('#')
    if len(s) == 3:
        s = ''.join(ch * 2 for ch in s)
    if len(s) != 6:
        return (0.0, 0.0, 0.0)
    try:
        r = int(s[0:2], 16) / 255.0
        g = int(s[2:4], 16) / 255.0
        b = int(s[4:6], 16) / 255.0
        return (r, g, b)
    except ValueError:
        return (0.0, 0.0, 0.0)


def _rel_luminance(rgb: tuple[float, float, float]) -> float:
    def _chan(c: float) -> float:
        return c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4

    r, g, b = rgb
    return 0.2126 * _chan(r) + 0.7152 * _chan(g) + 0.0722 * _chan(b)


def wcag_contrast_ratio(hex_a: str, hex_b: str) -> float:
    la = _rel_luminance(_hex_to_rgb(hex_a))
    lb = _rel_luminance(_hex_to_rgb(hex_b))
    hi, lo = (la, lb) if la >= lb else (lb, la)
    return (hi + 0.05) / (lo + 0.05)


def _time_mode(raw: Any) -> str | None:
    """A widget's own 12h or 24h choice. `auto` and anything else follow the desktop."""
    return raw if raw in ('12h', '24h') else None


def compute_solar_sky(city_query: str, now_utc: datetime | None = None, *,
                      time_format: str | None = None) -> dict[str, Any]:
    """Offline solar elevation & daylight status for 'Someone's Sky' (zero network)."""
    now = now_utc or datetime.now(timezone.utc)
    key = (city_query or 'Tokyo').strip().lower()
    city_name, lat, lon, tz_name = WORLD_CITIES.get(key, ('Tokyo', 35.6762, 139.6503, 'Asia/Tokyo'))
    if key not in WORLD_CITIES:
        for k, entry in WORLD_CITIES.items():
            if key in k or k in key:
                city_name, lat, lon, tz_name = entry
                break
        else:
            if '/' in (city_query or ''):
                try:
                    ZoneInfo(city_query.strip())
                    tz_name = city_query.strip()
                    city_name = tz_name.split('/')[-1].replace('_', ' ')
                except Exception:
                    pass
            elif city_query and city_query.strip():
                city_name = city_query.strip()[:32]

    try:
        tz = ZoneInfo(tz_name)
    except Exception:
        tz = timezone.utc
    local_dt = now.astimezone(tz)
    day_of_year = local_dt.timetuple().tm_yday
    hour_float = local_dt.hour + local_dt.minute / 60.0

    # Approximate solar declination & elevation angle (degrees).
    decl = math.radians(-23.44 * math.cos(math.radians((360.0 / 365.0) * (day_of_year + 10))))
    lat_r = math.radians(lat)
    solar_hour = hour_float
    hour_angle = math.radians(15.0 * (solar_hour - 12.0))
    sin_el = math.sin(lat_r) * math.sin(decl) + math.cos(lat_r) * math.cos(decl) * math.cos(hour_angle)
    elevation = math.degrees(math.asin(max(-1.0, min(1.0, sin_el))))

    if elevation >= 12.0:
        phase, symbol, tone = 'Daylight', 'sun', 'accent'
    elif elevation >= 0.0:
        phase = 'Golden morning' if local_dt.hour < 12 else 'Golden dusk'
        symbol, tone = 'sun', 'warning'
    elif elevation >= -10.0:
        phase = 'Civil dawn' if local_dt.hour < 12 else 'Twilight'
        symbol, tone = 'moon', 'secondary'
    else:
        phase, symbol, tone = 'Night sky', 'moon', 'secondary'

    daylight_pct = int(round(max(0.0, min(100.0, (elevation + 18.0) / 78.0 * 100.0))))
    offset = local_dt.utcoffset() or timedelta(0)
    local_offset = datetime.now().astimezone().utcoffset() or timedelta(0)
    diff_hours = (offset - local_offset).total_seconds() / 3600.0
    if abs(diff_hours) < 0.05:
        diff_str = 'Same time'
    elif diff_hours > 0:
        diff_str = f'+{diff_hours:g}h ahead'
    else:
        diff_str = f'{diff_hours:g}h behind'

    return {
        'city': city_name,
        'clock': clock_format.format_time(local_dt, mode=_time_mode(time_format)),
        'day_date': clock_format.format_date(local_dt, weekday=True),
        'phase': phase,
        'symbol': symbol,
        'tone': tone,
        'elevation': f'{elevation:+.0f}°',
        'daylight_pct': daylight_pct,
        'offset_note': f'{phase} · {diff_str}',
    }


class SystemTelemetry:
    """CPU, memory and battery levels read straight from the kernel, without starting a process."""

    SHARED_FOR = 1.0     # widgets refreshed together share one reading instead of a near-zero CPU delta
    STALE_AFTER = 150.0  # an older CPU sample would average over the time the widget was covered

    def __init__(self, proc: Path = Path('/proc'), power: Path = Path('/sys/class/power_supply'),
                 clock: Callable[[], float] = time.monotonic) -> None:
        self.proc, self.power, self._clock = proc, power, clock
        self._ticks: tuple[float, int, int] | None = None
        self._reading: tuple[float, dict[str, Any]] | None = None

    def read(self) -> dict[str, Any] | None:
        now = self._clock()
        if self._reading is None or now - self._reading[0] >= self.SHARED_FOR:
            self._reading = now, {**self._read_cpu(now), **self._read_memory(), **self._read_battery()}
        data = dict(self._reading[1])
        return data if any(data[key] is not None for key in ('cpu_pct', 'memory_pct', 'battery_pct')) else None

    def _read_cpu(self, now: float) -> dict[str, Any]:
        try:
            lines = (self.proc / 'stat').read_text(encoding='ascii').splitlines()
            # user nice system idle iowait irq softirq steal. Guest time is already part of user time.
            ticks = [int(part) for part in lines[0].split()[1:9]]
            total, busy = sum(ticks), sum(ticks) - sum(ticks[3:5])
            if total <= 0:
                raise ValueError
        except (OSError, ValueError, IndexError):
            return {'cpu_pct': None, 'cpu_detail': 'CPU unavailable'}
        threads = sum(re.match(r'cpu\d', line) is not None for line in lines) or 1
        previous, self._ticks = self._ticks, (now, busy, total)
        if previous and now - previous[0] <= self.STALE_AFTER and total > previous[2]:
            share = (busy - previous[1]) / (total - previous[2])
        else:
            # The first reading has nothing to compare with. One-minute load covers the same
            # span as later readings, while time since boot can hide a busy machine.
            try:
                share = float((self.proc / 'loadavg').read_text(encoding='ascii').split()[0]) / threads
            except (OSError, ValueError, IndexError):
                share = busy / total
        return {'cpu_pct': int(round(_percent(share * 100))),
                'cpu_detail': f'{threads} thread' + ('' if threads == 1 else 's')}

    def _read_memory(self) -> dict[str, Any]:
        try:
            fields = dict(line.split(':', 1) for line in
                          (self.proc / 'meminfo').read_text(encoding='ascii').splitlines() if ':' in line)
            total, free = (int(fields[key].split()[0]) for key in ('MemTotal', 'MemAvailable'))
            used = max(0, total - free)
            return {'memory_pct': int(round(_percent(used / total * 100))),
                    'memory_used': f'{used / 1024 ** 2:.1f} GiB',
                    'memory_detail': f'{used / 1024 ** 2:.1f} of {total / 1024 ** 2:.1f} GiB'}
        except (OSError, ValueError, IndexError, KeyError, ZeroDivisionError):
            return {'memory_pct': None, 'memory_used': '', 'memory_detail': 'Memory unavailable'}

    def _read_battery(self) -> dict[str, Any]:
        levels, states = [], set()
        for pack in sorted(self.power.glob('BAT*')):
            try:
                levels.append(_percent(int((pack / 'capacity').read_text(encoding='ascii'))))
                states.add((pack / 'status').read_text(encoding='ascii').strip())
            except (OSError, ValueError):
                continue
        if not levels:
            return {'battery_pct': None, 'battery_detail': 'No battery', 'battery_line': 'AC power'}
        level = int(round(sum(levels) / len(levels)))
        detail = ('Charging' if 'Charging' in states else 'On battery' if 'Discharging' in states
                  else 'Fully charged' if 'Full' in states else 'Plugged in')
        return {'battery_pct': level, 'battery_detail': detail, 'battery_line': f'{level}% · {detail}'}


def _resolve_path_value(expr: Any, context: dict[str, Any]) -> Any:
    """Safely resolve `$path.to.field` placeholders with zero expression eval."""
    if not isinstance(expr, str):
        return expr
    if not expr.startswith('$'):
        # Also support simple inline `{$field}` token interpolation inside strings.
        if '{$' not in expr:
            return expr

        def _repl(match: re.Match[str]) -> str:
            val = _lookup_dotted(match.group(1), context)
            return '' if val is None else str(val)

        return re.sub(r'\{\$([A-Za-z0-9_.-]+)\}', _repl, expr)
    path = expr[1:].strip()
    if not path:
        return ''
    return _lookup_dotted(path, context)


def _lookup_dotted(path: str, context: dict[str, Any]) -> Any:
    cur: Any = context
    for part in path.split('.'):
        if isinstance(cur, dict) and part in cur:
            cur = cur[part]
        elif isinstance(cur, (list, tuple)) and part.isdigit():
            idx = int(part)
            if 0 <= idx < len(cur):
                cur = cur[idx]
            else:
                return None
        else:
            return None
    return cur


def _readout_value(node: dict[str, Any], key: str, context: dict[str, Any], default: Any = '') -> Any:
    """Resolve a `text` or `number` reading, applying `"format": "time"`. Other text passes through."""
    raw = _resolve_path_value(node.get(key, default), context)
    if node.get('format') != 'time':
        return raw
    shown = clock_format.format_value(raw, mode=_time_mode(_resolve_path_value(node.get('timeFormat'), context)))
    return raw if shown is None else shown


def format_countdown_value(target_raw: Any, fmt: str = 'auto', now_ts: float | None = None) -> tuple[str, bool]:
    """Return `(tabular_string, finished)` for an ISO-8601 date/datetime or epoch target."""
    now = now_ts if now_ts is not None else time.time()
    target_ts: float | None = None
    if isinstance(target_raw, (int, float)):
        target_ts = float(target_raw)
    elif isinstance(target_raw, str) and target_raw.strip():
        s = target_raw.strip()
        try:
            if len(s) == 10 and s[4] == '-' and s[7] == '-':
                dt = datetime.fromisoformat(s + 'T09:00:00').astimezone()
            else:
                if s.endswith('Z'):
                    s = s[:-1] + '+00:00'
                dt = datetime.fromisoformat(s)
                if dt.tzinfo is None:
                    dt = dt.astimezone()
            target_ts = dt.timestamp()
        except ValueError:
            return ('--', False)
    if target_ts is None:
        return ('--', False)

    remaining = target_ts - now
    if remaining <= 0:
        return ('Done', True)
    secs = int(math.ceil(remaining))
    days = secs // 86400
    hours = (secs % 86400) // 3600
    mins = (secs % 3600) // 60
    rem_s = secs % 60

    if fmt == 'days':
        total_days = max(0, int(math.ceil(remaining / 86400.0)))
        return (f'{total_days}d', False)
    if fmt == 'hours':
        total_hours = max(0, int(round(remaining / 3600.0)))
        return (f'{total_hours}h {mins:02d}m', False)
    if fmt == 'clock':
        if days > 0:
            return (f'{days}d {hours:02d}:{mins:02d}', False)
        if hours > 0:
            return (f'{hours:02d}:{mins:02d}', False)
        return (f'{mins:02d}:{rem_s:02d}', False)

    # 'auto': calm precision—show seconds only in the final minute!
    if days >= 2:
        return (f'{days}d {hours}h', False)
    if days == 1:
        return (f'1d {hours}h', False)
    if hours >= 1:
        return (f'{hours}h {mins:02d}m', False)
    if mins >= 1:
        return (f'{mins} min', False)
    return (f'{rem_s}s', False)


def _estimate_text_width(text: str, font_size: int, tabular: bool = False) -> float:
    s = str(text or '')
    if not s:
        return 0.0
    digit_adv = math.ceil(font_size * 0.62)
    avg_adv = font_size * 0.54
    total = 0.0
    for ch in s:
        if tabular and ch.isdigit():
            total += digit_adv
        elif ch in ' il.,:;|!':
            total += font_size * 0.28
        elif ch in 'MWmw@%':
            total += font_size * 0.82
        elif ord(ch) > 0x2000:
            total += font_size * 0.90
        else:
            total += avg_adv
    return math.ceil(total)


def _truncate_text_to_width(text: str, max_w: float, font_size: int, tabular: bool = False) -> str:
    s = str(text or '').replace('\n', ' ').strip()
    if not s or max_w <= 0:
        return ''
    if _estimate_text_width(s, font_size, tabular=tabular) <= max_w:
        return s
    ell = '…'
    ell_w = _estimate_text_width(ell, font_size)
    if max_w <= ell_w:
        return ell
    lo, hi = 0, len(s)
    best = ell
    while lo <= hi:
        mid = (lo + hi) // 2
        cand = s[:mid].rstrip() + ell
        if _estimate_text_width(cand, font_size, tabular=tabular) <= max_w:
            best = cand
            lo = mid + 1
        else:
            hi = mid - 1
    return best


def _rgb_to_hex(rgb: tuple[int, int, int]) -> str:
    return f'#{rgb[0]:02X}{rgb[1]:02X}{rgb[2]:02X}'


def _mix_srgb_hex(base_hex: str, src_hex: str, fraction: float) -> str:
    br, bg, bb = _hex_to_rgb(base_hex)
    sr, sg, sb = _hex_to_rgb(src_hex)
    r = int(math.floor((br * (1.0 - fraction) + sr * fraction) * 255.0 + 0.5))
    g = int(math.floor((bg * (1.0 - fraction) + sg * fraction) * 255.0 + 0.5))
    b = int(math.floor((bb * (1.0 - fraction) + sb * fraction) * 255.0 + 0.5))
    return _rgb_to_hex((max(0, min(255, r)), max(0, min(255, g)), max(0, min(255, b))))


def _ensure_contrast_hex(fg_hex: str, bg_hex: str, required: float, dark: bool) -> str:
    if wcag_contrast_ratio(fg_hex, bg_hex) >= required:
        return fg_hex
    target = '#FFFFFF' if dark else '#000000'
    for step in range(1, 101):
        cand = _mix_srgb_hex(fg_hex, target, step * 0.01)
        if wcag_contrast_ratio(cand, bg_hex) >= required:
            return cand
    opp = '#000000' if dark else '#FFFFFF'
    return target if wcag_contrast_ratio(target, bg_hex) >= wcag_contrast_ratio(opp, bg_hex) else opp


def _palette_colors(scheme: str, accent_seed: str = '#4263EB', tint: bool = False) -> dict[str, str]:
    """Exact HIG tokens.json + §1 sRGB contrast solver matching LumenKit.h `LMPaletteCurrent()`."""
    dark = scheme == 'dark'
    seed = '#' + (accent_seed or '#4263EB').strip().lstrip('#')
    if len(seed) != 7:
        seed = '#4263EB'
    if dark:
        base = {
            'surface': '#161C29', 'window': '#171A21', 'rule': '#373F52', 'outline': '#94A3BD',
            'ink': '#E8EDF6', 'secondary': '#B8C5DB', 'accent': '#B5C5FF',
            'success': '#73DEAD', 'warning': '#FFCB80', 'danger': '#FF9BA9',
        }
    else:
        base = {
            'surface': '#EAEEF6', 'window': '#F6F8FC', 'rule': '#CBD2E0', 'outline': '#64738B',
            'ink': '#202B43', 'secondary': '#45526A', 'accent': '#2847C7',
            'success': '#126944', 'warning': '#854600', 'danger': '#AC2039',
        }
    if tint:
        base['window'] = _mix_srgb_hex(base['window'], seed, 0.10 if dark else 0.06)
    surf = base['surface']
    accent_text = base['accent'] if seed.upper() == '#4263EB' else seed
    accent_fill = seed
    for step in range(0, 101):
        cand_fill = _mix_srgb_hex(seed, '#000000', step * 0.01)
        if wcag_contrast_ratio('#FFFFFF', cand_fill) >= 4.5:
            accent_fill = cand_fill
            break
    return {
        'surface': surf,
        'window': base['window'],
        'rule': base['rule'],
        # Empty gauge and progress grooves. wTrackColor in LumenWidgets.m uses the same blend.
        'track': base['rule'] if dark else _mix_srgb_hex(surf, base['outline'], 0.40),
        'outline': _ensure_contrast_hex(base['outline'], surf, 3.0, dark),
        'ink': _ensure_contrast_hex(base['ink'], surf, 4.5, dark),
        'secondary': _ensure_contrast_hex(base['secondary'], surf, 4.5, dark),
        'accent': _ensure_contrast_hex(accent_text, surf, 4.5, dark),
        'accentFill': accent_fill,
        'onFill': '#FFFFFF',
        'success': _ensure_contrast_hex(base['success'], surf, 4.5, dark),
        'warning': _ensure_contrast_hex(base['warning'], surf, 4.5, dark),
        'danger': _ensure_contrast_hex(base['danger'], surf, 4.5, dark),
    }


def _is_binding(value: Any) -> bool:
    return isinstance(value, str) and re.fullmatch(r'\$[A-Za-z0-9_.-]+', value) is not None


def _check_numeric_keys(node: dict[str, Any], keys: tuple[str, ...], path: str, errors: list[dict[str, str]],
                        *, unit_interval: bool = False) -> None:
    """Each present key must be a `$binding` or a finite number (0..1 when `unit_interval`)."""
    for key in keys:
        value = node.get(key)
        if value is None or _is_binding(value):
            continue
        number = None if isinstance(value, str) else _finite_number(value)
        if number is None or (unit_interval and not 0.0 <= number <= 1.0):
            wanted = 'a number from 0.0 to 1.0' if unit_interval else 'a finite number'
            errors.append({'path': f'{path}.{key}', 'error': f'Invalid {node["type"]} {key} {value!r}.',
                           'fix': f'Use {wanted} or a $binding.'})


def _check_numeric_range(node: dict[str, Any], path: str, errors: list[dict[str, str]],
                         low: Any, high: Any) -> None:
    if any(isinstance(v, bool) or not isinstance(v, (int, float)) for v in (low, high)):
        return
    if low >= high:
        errors.append({'path': f'{path}.max', 'error': f'{node["type"]} max {high!r} must exceed min {low!r}.',
                       'fix': 'Set "max" above "min".'})


def _check_schema_node(node: Any, path: str, errors: list[dict[str, str]], depth: int = 0) -> None:
    if depth > 8:
        errors.append({'path': path, 'error': 'Nesting exceeds maximum depth of 8.', 'fix': 'Flatten nested containers.'})
        return
    if not isinstance(node, dict):
        errors.append({'path': path, 'error': 'View node must be a JSON object.', 'fix': 'Use {"type": "text", "text": "..."}.'})
        return

    bad_keys = sorted(set(node.keys()) & FORBIDDEN_NODE_KEYS)
    if bad_keys:
        errors.append({
            'path': path,
            'error': f'Forbidden raw style/script keys: {bad_keys}.',
            'fix': 'Remove CSS/HTML/pixel keys and use semantic roles (role, tone, keep).',
        })

    ntype = node.get('type')
    if ntype not in PRIMITIVE_TYPES:
        errors.append({
            'path': f'{path}.type',
            'error': f'Unknown primitive type {ntype!r}.',
            'fix': f'Allowed types: {sorted(PRIMITIVE_TYPES)}',
        })
        return

    for k, v in node.items():
        if isinstance(v, str) and ('<script' in v.lower() or 'javascript:' in v.lower()):
            errors.append({'path': f'{path}.{k}', 'error': 'Executable markup/script strings are forbidden.', 'fix': 'Use plain text only.'})
        if k in ('tone',) and v not in TONE_ROLES:
            errors.append({'path': f'{path}.{k}', 'error': f'Invalid tone {v!r}.', 'fix': f'Allowed tones: {sorted(TONE_ROLES)}'})

    keep = node.get('keep', 1)
    if not isinstance(keep, int) or not (1 <= keep <= 5):
        errors.append({'path': f'{path}.keep', 'error': f'Invalid keep priority {keep!r}.', 'fix': 'Use an integer 1..5 (1 survives longest).'})
    only = node.get('sizes')
    if only is not None and (not isinstance(only, list) or not only or any(sz not in SIZE_DIMENSIONS for sz in only)):
        errors.append({'path': f'{path}.sizes', 'error': f'Invalid sizes {only!r}.',
                       'fix': 'List the card sizes that show this node, such as ["medium", "large", "wide"].'})

    if ntype in ('column', 'row', 'grid', 'stack'):
        children = node.get('children')
        if not isinstance(children, list) or not children:
            errors.append({'path': f'{path}.children', 'error': f'{ntype} requires a non-empty children array.', 'fix': 'Provide 1..12 child nodes.'})
            return
        if len(children) > 12:
            errors.append({'path': f'{path}.children', 'error': 'Container exceeds 12 direct children.', 'fix': 'Use a list primitive or summarize items.'})
        if ntype == 'grid':
            cols = node.get('columns', 2)
            if not isinstance(cols, int) or not (1 <= cols <= 4):
                errors.append({'path': f'{path}.columns', 'error': 'grid.columns must be 1..4.', 'fix': 'Set "columns": 2.'})
        for idx, child in enumerate(children[:12]):
            _check_schema_node(child, f'{path}.children[{idx}]', errors, depth + 1)
    elif ntype == 'text':
        role = node.get('role', 'label')
        if role not in TEXT_ROLES:
            errors.append({'path': f'{path}.role', 'error': f'Invalid text role {role!r}.', 'fix': f'Allowed roles: {sorted(TEXT_ROLES)}'})
        icon = node.get('icon')
        if icon is not None and icon not in ALLOWED_SYMBOLS:
            errors.append({'path': f'{path}.icon', 'error': f'Unknown symbol {icon!r}.', 'fix': f'Allowed symbols: {sorted(ALLOWED_SYMBOLS)}'})
    elif ntype == 'number':
        role = node.get('role', 'title')
        if role not in TEXT_ROLES:
            errors.append({'path': f'{path}.role', 'error': f'Invalid number role {role!r}.', 'fix': 'Use "title", "display", "heading", or "label".'})
    if ntype in ('text', 'number'):
        # Other `format` values stay harmless: a stored widget that fails validation would not load.
        tfmt = node.get('timeFormat', 'auto')
        if not _is_binding(tfmt) and tfmt not in clock_format.VALID_CLOCK_FORMATS:
            errors.append({'path': f'{path}.timeFormat', 'error': f'Invalid timeFormat {tfmt!r}.',
                           'fix': 'Use "auto", "12h", "24h" or a $binding.'})
    elif ntype == 'countdown':
        fmt = node.get('format', 'auto')
        if fmt not in COUNTDOWN_FORMATS:
            errors.append({'path': f'{path}.format', 'error': f'Invalid countdown format {fmt!r}.', 'fix': f'Allowed: {sorted(COUNTDOWN_FORMATS)}'})
    elif ntype == 'symbol':
        sym = node.get('name', 'star')
        if not _is_binding(sym) and sym not in ALLOWED_SYMBOLS:
            errors.append({'path': f'{path}.name', 'error': f'Unknown symbol {sym!r}.', 'fix': f'Allowed symbols: {sorted(ALLOWED_SYMBOLS)}'})
    elif ntype == 'image':
        allowed = {'type', 'path', 'size', 'width', 'height', 'radius', 'fallbackIcon', 'alt', 'keep', 'showIf', 'sizes'}
        for key in sorted(node.keys() - allowed):
            errors.append({'path': f'{path}.{key}', 'error': 'Unknown image property.', 'fix': 'Remove the property.'})
        raw = node.get('path', '')
        binding = isinstance(raw, str) and re.fullmatch(r'\$[A-Za-z0-9_.-]+', raw)
        if raw != '' and not binding and _local_path(raw) is None:
            errors.append({'path': f'{path}.path', 'error': 'Image path must be local and outside shielded credential storage.',
                           'fix': 'Use a local filesystem path or a $binding.'})
        for key in ('size', 'width', 'height', 'radius'):
            if key in node and (type(node[key]) is not int or node[key] < (0 if key == 'radius' else 1)):
                errors.append({'path': f'{path}.{key}', 'error': 'Invalid image dimension.', 'fix': 'Use a positive integer (radius may be zero).'})
        icon = node.get('fallbackIcon', 'photo')
        if not isinstance(icon, str) or icon not in ALLOWED_SYMBOLS:
            errors.append({'path': f'{path}.fallbackIcon', 'error': 'Unknown image fallback symbol.', 'fix': 'Use a supported symbol such as "photo".'})
    elif ntype == 'progress':
        pstyle = node.get('style', 'linear')
        if pstyle not in PROGRESS_STYLES:
            errors.append({'path': f'{path}.style', 'error': f'Invalid progress style {pstyle!r}.', 'fix': 'Use "linear" or "circular".'})
    elif ntype == 'gauge':
        gstyle = node.get('style', 'ring')
        if not isinstance(gstyle, str) or gstyle not in GAUGE_STYLES:
            errors.append({'path': f'{path}.style', 'error': f'Invalid gauge style {gstyle!r}.', 'fix': 'Use "ring" or "arc".'})
        if all(node.get(key) is None for key in ('fraction', 'current', 'valueNumeric')):
            errors.append({'path': f'{path}.fraction', 'error': 'gauge requires a reading.',
                           'fix': 'Set "fraction" (0.0..1.0), or "current" with optional "min" and "max".'})
        _check_numeric_keys(node, ('fraction', 'target'), path, errors, unit_interval=True)
        _check_numeric_keys(node, ('current', 'valueNumeric', 'min', 'max'), path, errors)
        _check_numeric_range(node, path, errors, node.get('min', 0), node.get('max', 100))
        limits = node.get('thresholds')
        if limits is not None:
            good = isinstance(limits, dict) and bool(limits) and limits.keys() <= {'warning', 'danger'} and all(
                not isinstance(v, (bool, str)) and _finite_number(v) is not None and 0.0 <= v <= 1.0
                for v in limits.values())
            if not good or limits.get('warning', 0.0) > limits.get('danger', 1.0):
                errors.append({'path': f'{path}.thresholds', 'error': f'Invalid gauge thresholds {limits!r}.',
                               'fix': 'Use {"warning": 0.75, "danger": 0.90} with values in 0..1 and warning at or below danger.'})
    elif ntype == 'sparkline':
        sstyle = node.get('style', 'area')
        if not isinstance(sstyle, str) or sstyle not in SPARKLINE_STYLES:
            errors.append({'path': f'{path}.style', 'error': f'Invalid sparkline style {sstyle!r}.', 'fix': 'Use "area", "line", or "bars".'})
        dtone = node.get('deltaTone', 'secondary')
        if not isinstance(dtone, str) or dtone not in TONE_ROLES:
            errors.append({'path': f'{path}.deltaTone', 'error': f'Invalid deltaTone {dtone!r}.', 'fix': f'Allowed tones: {sorted(TONE_ROLES)}'})
        _check_numeric_keys(node, ('min', 'max'), path, errors)
        _check_numeric_range(node, path, errors, node.get('min'), node.get('max'))
    elif ntype == 'clockFace':
        cstyle = node.get('style', 'scallop')
        if not isinstance(cstyle, str) or (not _is_binding(cstyle) and cstyle not in CLOCK_FACE_STYLES):
            errors.append({'path': f'{path}.style', 'error': f'Invalid clockFace style {cstyle!r}.',
                           'fix': 'Use "scallop", "chronograph", or "stacked".'})
        tfmt = node.get('timeFormat', 'auto')
        if not _is_binding(tfmt) and tfmt not in clock_format.VALID_CLOCK_FORMATS:
            errors.append({'path': f'{path}.timeFormat', 'error': f'Invalid timeFormat {tfmt!r}.',
                           'fix': 'Use "auto", "12h", "24h" or a $binding.'})
        sec = node.get('second')
        if sec is not None and not _is_binding(sec) and (type(sec) is not int or not (0 <= sec <= 59)):
            errors.append({'path': f'{path}.second', 'error': f'Invalid clockFace second {sec!r}.',
                           'fix': 'Use an integer 0..59 or a $binding.'})
    elif ntype == 'calendarGrid':
        pass
    elif ntype == 'button':
        bstyle = node.get('style', 'tonal')
        if bstyle not in BUTTON_STYLES:
            errors.append({'path': f'{path}.style', 'error': f'Invalid button style {bstyle!r}.', 'fix': f'Allowed: {sorted(BUTTON_STYLES)}'})
        _check_action_string(node.get('action'), f'{path}.action', errors)
    elif ntype in ('switch', 'toggle'):
        if ntype == 'toggle':
            tstyle = node.get('style', 'switch')
            if tstyle not in TOGGLE_STYLES:
                errors.append({'path': f'{path}.style', 'error': f'Invalid toggle style {tstyle!r}.', 'fix': 'Use "switch" or "pill".'})
        _check_action_string(node.get('action'), f'{path}.action', errors)
    elif ntype == 'textInput':
        max_len = node.get('maxLength', 120)
        if type(max_len) is not int or not (1 <= max_len <= 1024):
            errors.append({'path': f'{path}.maxLength', 'error': f'Invalid textInput maxLength {max_len!r}.', 'fix': 'Use an integer 1..1024.'})
        _check_action_string(node.get('action'), f'{path}.action', errors)
    elif ntype == 'carousel':
        ctrl_mode = node.get('controls', 'auto')
        if ctrl_mode not in CAROUSEL_CONTROLS:
            errors.append({'path': f'{path}.controls', 'error': f'Invalid carousel controls {ctrl_mode!r}.',
                           'fix': f'Allowed: {sorted(CAROUSEL_CONTROLS)}'})
        skey = node.get('stateKey', 'page')
        if not isinstance(skey, str) or not re.fullmatch(r'[A-Za-z0-9_-]{1,40}', skey):
            errors.append({'path': f'{path}.stateKey', 'error': f'Invalid carousel stateKey {skey!r}.',
                           'fix': 'Use an identifier such as "page".'})
        pages = node.get('pages')
        if not isinstance(pages, list) or not pages:
            errors.append({'path': f'{path}.pages', 'error': 'carousel requires a non-empty pages array.',
                           'fix': 'Provide 1..8 {"title": "...", "view": {...}} entries.'})
            return
        if len(pages) > 8:
            errors.append({'path': f'{path}.pages', 'error': 'carousel exceeds maximum of 8 pages.',
                           'fix': 'Use 1..8 pages.'})
        for p_idx, page in enumerate(pages[:8]):
            if not isinstance(page, dict):
                errors.append({'path': f'{path}.pages[{p_idx}]', 'error': 'Carousel page must be an object.',
                               'fix': 'Use {"title": "Page", "view": {...}}.'})
                continue
            ptitle = page.get('title')
            if not isinstance(ptitle, str) or not ptitle.strip():
                errors.append({'path': f'{path}.pages[{p_idx}].title', 'error': 'Carousel page requires a non-empty title.',
                               'fix': 'Add "title": "Tab".'})
            _check_schema_node(page.get('view'), f'{path}.pages[{p_idx}].view', errors, depth + 1)
    elif ntype == 'dropTarget':
        acc = node.get('accept', 'any')
        if acc not in DROP_ACCEPTS:
            errors.append({'path': f'{path}.accept', 'error': f'Invalid dropTarget accept {acc!r}.', 'fix': 'Use "files", "text", or "any".'})
        _check_action_string(node.get('action'), f'{path}.action', errors)


def _check_action_string(action: Any, path: str, errors: list[dict[str, str]]) -> None:
    if action is None:
        return
    if not isinstance(action, str) or not action.strip():
        errors.append({'path': path, 'error': 'Action must be a non-empty string.', 'fix': 'Use a typed action such as "state.increment" or "app.open".'})
        return
    act_l = action.strip().lower()
    if any(act_l.startswith(p) for p in FORBIDDEN_ACTION_PREFIXES):
        errors.append({
            'path': path,
            'error': f'Unsafe or irreversible action {action!r} is forbidden in widgets.',
            'fix': 'Use reversible state/app/draft actions (e.g., "mail.compose_draft", "files.open", "state.increment").',
        })


def _button_label_width(label: str) -> float:
    """Width of a label as `LMBarButton` paints it: the action size, semibold when primary."""
    return math.ceil(_estimate_text_width(label, BUTTON_FONT_SIZE) * BUTTON_WEIGHT)


def _row_child_widths(children: list[dict[str, Any]], gap: float, w: float,
                      context: dict[str, Any]) -> list[float]:
    n = max(1, len(children))
    total_gaps = gap * max(0, n - 1)
    avail = max(0.0, w - total_gaps)
    # Allocate natural widths for fixed controls/symbols, share remainder across text/flex items.
    widths: list[float] = []
    flex_slots: list[int] = []
    # A row of only buttons can use the whole width; beside other content each keeps to its share.
    only_buttons = all(c.get('type') == 'button' for c in children)
    button_labels = [str(_resolve_path_value(c.get('label', ''), context) or '') if c.get('type') == 'button' else ''
                     for c in children]
    icon_slots = [BUTTON_ICON_SLOT if lbl and c.get('icon') and not lbl.startswith('+') else 0
                  for c, lbl in zip(children, button_labels)]
    if only_buttons and sum(_button_label_width(lbl) + BUTTON_PADDING + slot
                            for lbl, slot in zip(button_labels, icon_slots)) > avail:
        icon_slots = [0] * len(children)  # words outrank decorative symbols
    for idx, c in enumerate(children):
        ct = c.get('type')
        if ct == 'symbol':
            widths.append(float(max(16, min(36, int(c.get('size', 20))))))
        elif ct == 'image':
            widths.append(float(min(c.get('width', c.get('size', 48)), avail)))
        elif ct == 'button':
            bw = max(float(MIN_TARGET), _button_label_width(button_labels[idx]) + BUTTON_PADDING + icon_slots[idx])
            widths.append(min(bw, avail if only_buttons else max(float(MIN_TARGET), avail / n + 24)))
        elif ct in ('switch', 'toggle'):
            lbl = str(_resolve_path_value(c.get('label', ''), context) or '')
            sw = 42.0 + (_estimate_text_width(lbl, 13) + 8 if lbl else 0.0)
            widths.append(min(sw, avail))
        elif ct == 'textInput':
            widths.append(0.0)
            flex_slots.append(idx)
        elif ct == 'progress' and c.get('style') == 'circular':
            widths.append(36.0)
        elif ct == 'gauge' and any(sib.get('type') != 'gauge' for sib in children):
            # Beside other content a gauge hugs its dial; a row of gauges shares the width evenly.
            widths.append(min(96.0, avail / n))
        elif ct == 'spacer' and not c.get('flex', True):
            widths.append(float(max(4, min(32, int(c.get('size', 8))))))
        else:
            widths.append(0.0)
            flex_slots.append(idx)
    fixed_sum = sum(widths)
    if fixed_sum > avail:
        floors = [float(MIN_TARGET) if child.get('type') in ('button', 'switch', 'toggle', 'textInput') else min(12.0, width)
                  for child, width in zip(children, widths)]
        floor_sum = sum(floors)
        if floor_sum >= avail:
            widths = floors
        else:
            scale = (avail - floor_sum) / (fixed_sum - floor_sum)
            widths = [floor + (width - floor) * scale for floor, width in zip(floors, widths)]
    rem = max(0.0, avail - sum(widths))
    if flex_slots:
        per = rem / len(flex_slots)
        for idx in flex_slots:
            widths[idx] = per
    return widths


def _gauge_text(node: dict[str, Any], context: dict[str, Any]) -> tuple[str, str, str]:
    label, unit, sublabel = (_resolve_path_value(node.get(key), context) for key in ('label', 'unit', 'sublabel'))
    return tuple('' if v is None else str(v).strip() for v in (label, unit, sublabel))


def _gauge_aspect(node: dict[str, Any]) -> float:
    """Height over width of the painted dial. The arc's open bottom needs no space of its own."""
    return 0.87 if node.get('style') == 'arc' else 1.0


def _gauge_height(node: dict[str, Any], w: float, context: dict[str, Any], dial_h: float) -> float:
    label, unit, sublabel = _gauge_text(node, context)
    aspect = _gauge_aspect(node)
    dial = min(w, dial_h / aspect)
    below = bool(sublabel) or bool(unit and dial < GAUGE_UNIT_MIN)
    return dial * aspect + GAUGE_ROW * (bool(label) + below)


def _resolve_gauge(node: dict[str, Any], frame: dict[str, float], context: dict[str, Any]) -> dict[str, Any]:
    """Resolve a gauge's reading and all of its geometry, so that Cairo and AppKit only paint."""
    fraction = _finite_number(_resolve_path_value(node.get('fraction'), context))
    if fraction is None:
        current = _finite_number(_resolve_path_value(node.get('current'), context))
        if current is None:
            current = _finite_number(_resolve_path_value(node.get('valueNumeric'), context))
        low = _finite_number(_resolve_path_value(node.get('min', 0), context))
        high = _finite_number(_resolve_path_value(node.get('max', 100), context))
        if None not in (current, low, high) and high > low:
            fraction = (current - low) / (high - low)
    has_data = fraction is not None
    fraction = max(0.0, min(1.0, fraction)) if has_data else 0.0

    tone = node.get('tone', 'accent')
    limits = node.get('thresholds') or {}
    for level in ('warning', 'danger'):
        if has_data and level in limits and fraction >= limits[level]:
            tone = level

    raw_value = _resolve_path_value(node.get('value'), context)
    if isinstance(raw_value, float):
        raw_value = f'{raw_value:g}' if math.isfinite(raw_value) else None
    value = '' if raw_value is None else str(raw_value).strip()
    if not value:
        value = f'{int(round(fraction * 100))}%' if has_data else '—'

    x, y, w, h = (frame[key] for key in 'xywh')
    aspect = _gauge_aspect(node)
    full_label, full_unit, full_sublabel = _gauge_text(node, context)
    label, unit, sublabel = full_label, full_unit, full_sublabel

    def fit_dial() -> float:
        rows = GAUGE_ROW * (bool(label) + bool(sublabel))
        return max(0.0, min(w, GAUGE_DIAL_MAX / aspect, (h - rows) / aspect))

    dial = fit_dial()
    if unit and dial < GAUGE_UNIT_MIN:
        sublabel = ' · '.join(filter(None, (unit, sublabel)))
        unit = ''
        dial = fit_dial()

    top = y + max(0.0, h - dial * aspect - GAUGE_ROW * (bool(label) + bool(sublabel))) / 2
    label_y = top
    if label:
        top += GAUGE_ROW
    cx, cy = x + w / 2, top + dial / 2
    stroke = max(4.0, min(12.0, dial * 0.09))
    radius = max(1.0, (dial - stroke) / 2 - 2.0)    # 2 px keeps the target tick inside the frame
    arc = node.get('style') == 'arc'
    start, sweep = (135.0, 270.0) if arc else (-90.0, 360.0)
    active = fraction * sweep if fraction > 0.005 else 0.0
    if not arc and 0.0 < fraction < 1.0:
        # Round caps must not close the ring before the reading is actually full.
        active = min(active, 360.0 - math.degrees((stroke + 2.0) / radius))

    # Largest value size whose cap height fits the dial's inner chord, with the unit line under it.
    inner = max(1.0, radius - stroke / 2 - max(1.5, dial * 0.035))
    smallest = 11 if dial >= 52 else 9
    size = max(smallest, min(40, int(round(dial * 0.27))))
    while True:
        block = 0.72 * size + (13.0 if unit else 0.0)
        chord = 2 * math.sqrt(max(0.0, inner ** 2 - (block / 2) ** 2))
        # Bold type can run up to 15% wider than the shared estimate.
        if size <= smallest or 1.2 * _estimate_text_width(value, size, tabular=True) <= chord:
            break
        size -= 1
    block_top = cy - block / 2
    shown = _truncate_text_to_width(value, chord, size, tabular=True)
    if dial < GAUGE_DIAL_MIN and shown != value:
        shown = ''      # a shortened number on a tiny dial misleads; assistive technology still gets it

    dial_out = {'cx': cx, 'cy': cy, 'radius': radius, 'stroke': stroke, 'start': start, 'sweep': sweep, 'active': active}
    target = _finite_number(_resolve_path_value(node.get('target'), context))
    if target is not None:
        target = max(0.0, min(1.0, target))
        dial_out['targetAngle'] = start + target * sweep
    return {
        'type': 'gauge',
        'frame': frame,
        'style': 'arc' if arc else 'ring',
        'fraction': round(fraction, 4),
        'hasData': has_data,
        'target': target,
        'tone': tone,
        'value': shown,
        'fullValue': value,
        'label': _truncate_text_to_width(label, w, 12),
        'fullLabel': full_label,
        'unit': _truncate_text_to_width(unit, chord, 11),
        'fullUnit': full_unit,
        'sublabel': _truncate_text_to_width(sublabel, w, 12),
        'fullSublabel': full_sublabel,
        'dial': {key: round(v, 2) for key, v in dial_out.items()},
        'valueFontSize': size,
        'valueW': round(chord, 2),
        'valueY': round(block_top + 0.36 * size, 2),
        'unitY': round(block_top + 0.72 * size + 9.0, 2),
        'labelY': round(label_y + GAUGE_ROW / 2, 2),
        'sublabelY': round(top + dial * aspect + GAUGE_ROW / 2, 2),
    }


def _resolve_sparkline(node: dict[str, Any], frame: dict[str, float], context: dict[str, Any]) -> dict[str, Any]:
    raw_vals = _resolve_path_value(node.get('values', []), context)
    pts = [_finite_number(v) for v in raw_vals[-32:]] if isinstance(raw_vals, list) else []
    valid = [p for p in pts if p is not None]
    lbl = str(_resolve_path_value(node.get('label', ''), context) or '')
    unit = str(_resolve_path_value(node.get('unit', ''), context) or '')
    cur = _resolve_path_value(node.get('current', ''), context)
    if cur is None or cur == '':
        cur = f'{valid[-1]:g}{unit}' if valid else ''
    elif unit and not str(cur).endswith(unit):
        cur = f'{cur}{unit}'
    cur = str(cur or '')
    delta = _resolve_path_value(node.get('delta'), context)
    if isinstance(delta, (int, float)) and not isinstance(delta, bool):
        delta = f'{delta:+g}' if math.isfinite(delta) else ''
    delta = str(delta or '').strip()

    # Header boxes, right to left: current, delta, then whatever width is left for the label.
    # The slack covers glyphs such as "+" and "%" that run wider than the shared estimate.
    x, y, w, h = (frame[key] for key in 'xywh')
    right = x + w
    boxes: dict[str, dict[str, float]] = {}
    fitted: dict[str, str] = {}
    for key, text, share, slack in (('current', cur, 0.40, 1.1), ('delta', delta, 0.38, 1.2)):
        fitted[key] = _truncate_text_to_width(text, w * share / slack, 12, tabular=True)
        box_w = min(w * share, _estimate_text_width(fitted[key], 12, tabular=True) * slack)
        boxes[f'{key}Box'] = {'x': round(right - box_w, 2), 'w': round(box_w, 2)}
        right -= box_w + (6.0 if box_w else 0.0)
    label_w = max(0.0, right - x)
    boxes['labelBox'] = {'x': x, 'w': round(label_w, 2)}

    # Zero anchors the automatic scale, with 8% headroom. Explicit bounds are exact.
    low = _finite_number(_resolve_path_value(node.get('min'), context))
    high = _finite_number(_resolve_path_value(node.get('max'), context))
    if low is None:
        low = min([0.0, *valid])
    if high is None:
        high = low + (max([1.0, *valid]) - low) * 1.08
    if high <= low:
        high = low + 1.0

    plot = {'x': x + 2, 'y': y + SPARKLINE_ROW, 'w': max(12.0, w - 4), 'h': max(14.0, h - SPARKLINE_ROW - 2)}
    style = node.get('style', 'area')
    bars: list[dict[str, Any]] = []
    if style == 'bars' and pts:
        slot = plot['w'] / len(pts)
        bar_w = min(24.0, slot - max(1.0, min(4.0, slot * 0.25)))

        def at(v: float) -> float:
            return plot['y'] + plot['h'] * (1.0 - max(0.0, min(1.0, (v - low) / (high - low))))

        base = at(0.0)
        for idx, value in enumerate(pts):
            if value is None:
                continue
            # An observed value at the baseline stays visible; only a missing one leaves its slot empty.
            top, bottom = sorted((at(value), base))
            if bottom - top < 2.0:
                top = max(plot['y'], bottom - 2.0)
                bottom = top + 2.0
            bars.append({'x': round(plot['x'] + slot * idx + (slot - bar_w) / 2, 2), 'y': round(top, 2),
                         'w': round(bar_w, 2), 'h': round(bottom - top, 2), 'latest': False})
        if bars:
            bars[-1]['latest'] = True

    return {
        'type': 'sparkline',
        'frame': frame,
        'style': style,
        'values': pts,
        'low': low,
        'high': high,
        'plot': {key: round(v, 2) for key, v in plot.items()},
        'bars': bars,
        'label': _truncate_text_to_width(lbl, label_w, 12) if label_w >= 20 else '',
        'fullLabel': lbl,
        'current': fitted['current'],
        'fullCurrent': cur,
        'delta': fitted['delta'],
        'fullDelta': delta,
        'deltaTone': node.get('deltaTone', 'secondary'),
        **boxes,
        'tone': node.get('tone', 'accent'),
    }


def _measure_intrinsic_height(node: dict[str, Any], avail_w: float, context: dict[str, Any], now_ts: float) -> float:
    ntype = node['type']
    if ntype == 'spacer':
        return float(max(4, min(48, int(node.get('size', 8)))))
    if ntype == 'text':
        role = node.get('role', 'label')
        fsize, line_h, _ = TEXT_ROLES.get(role, (14, 20, 400))
        txt = str(_readout_value(node, 'text', context) or '')
        max_lines = max(1, min(4, int(node.get('maxLines', 1))))
        if max_lines == 1 or not txt:
            return float(line_h)
        if '\n' in txt:
            return float(min(max_lines, txt.count('\n') + 1) * line_h)
        est_w = _estimate_text_width(txt, fsize) + (24 if node.get('icon') else 0)
        lines = max(1, min(max_lines, int(math.ceil(est_w / max(40.0, avail_w)))))
        return float(lines * line_h)
    if ntype in ('number', 'countdown'):
        role = node.get('role', 'title' if ntype == 'number' else 'heading')
        _, line_h, _ = TEXT_ROLES.get(role, (24, 30, 600))
        lbl = _resolve_path_value(node.get('label', ''), context)
        return float(line_h + (16 if lbl else 0))
    if ntype == 'symbol':
        sz = max(16, min(36, int(node.get('size', 20))))
        return float(sz)
    if ntype == 'image':
        return float(min(node.get('height', node.get('size', 48)), SIZE_DIMENSIONS['large'][1]))
    if ntype == 'progress':
        style = node.get('style', 'linear')
        if style == 'circular':
            return 36.0
        lbl = _resolve_path_value(node.get('label', ''), context)
        return 30.0 if lbl else 14.0
    if ntype == 'gauge':
        return _gauge_height(node, avail_w, context, GAUGE_DIAL_HEIGHT)
    if ntype == 'sparkline':
        return 54.0
    if ntype == 'clockFace':
        return min(140.0, max(88.0, avail_w * 0.85))
    if ntype == 'calendarGrid':
        return 140.0
    if ntype == 'list':
        raw_items = _resolve_path_value(node.get('items', []), context)
        items = raw_items if isinstance(raw_items, list) else []
        max_rows = max(1, min(6, int(node.get('max', 3))))
        count = min(max_rows, max(1, len(items)))
        return float(count * 26 + (count - 1) * 4)
    if ntype in ('button', 'switch', 'textInput'):
        return float(MIN_TARGET)
    if ntype == 'toggle':
        detail = _resolve_path_value(node.get('detail', ''), context)
        return 40.0 if detail else float(MIN_TARGET)
    if ntype == 'carousel':
        pages = node.get('pages') or []
        if not pages:
            return float(MIN_TARGET)
        skey = str(node.get('stateKey') or 'page')
        eff_state = context.get('state') if isinstance(context.get('state'), dict) else {}
        try:
            pidx = int(eff_state.get(skey, 0) or 0) % len(pages)
        except (TypeError, ValueError):
            pidx = 0
        page_view = pages[pidx].get('view') if isinstance(pages[pidx], dict) else None
        body_h = _measure_intrinsic_height(page_view, avail_w, context, now_ts) if isinstance(page_view, dict) else 0.0
        return float(MIN_TARGET) + 6.0 + body_h
    if ntype == 'dropTarget':
        return 40.0
    if ntype == 'row':
        children = node.get('children', [])
        if not children:
            return 0.0
        gap = float(max(4, min(16, int(node.get('gap', 8)))))
        widths = _row_child_widths(children, gap, avail_w, context)
        return max(_measure_intrinsic_height(c, max(20.0, w), context, now_ts) for c, w in zip(children, widths))
    if ntype == 'grid':
        children = node.get('children', [])
        cols = max(1, min(4, int(node.get('columns', 2))))
        gap = float(max(4, min(16, int(node.get('gap', 8)))))
        cell_w = max(24.0, (avail_w - gap * (cols - 1)) / cols)
        rows = int(math.ceil(len(children) / cols))
        total = 0.0
        for r in range(rows):
            row_slice = children[r * cols:(r + 1) * cols]
            total += max(_measure_intrinsic_height(c, cell_w, context, now_ts) for c in row_slice)
        return total + max(0, rows - 1) * gap
    if ntype == 'stack':
        children = node.get('children', [])
        return max((_measure_intrinsic_height(c, avail_w, context, now_ts) for c in children), default=0.0)
    if ntype == 'column':
        children = node.get('children', [])
        gap = float(max(2, min(16, int(node.get('gap', 6)))))
        heights = [_measure_intrinsic_height(c, avail_w, context, now_ts) for c in children]
        return sum(heights) + max(0, len(heights) - 1) * gap
    return 20.0


def _prune_by_keep(node: dict[str, Any], max_keep: int, context: dict[str, Any]) -> dict[str, Any] | None:
    keep = int(node.get('keep', 1))
    if keep > max_keep:
        return None
    only = node.get('sizes')
    if isinstance(only, list) and context.get('layout', {}).get('size') not in only:
        return None
    ntype = node['type']
    if 'showIf' in node and not _resolve_path_value(node.get('showIf'), context):
        return None
    if ntype == 'carousel':
        pages = node.get('pages') or []
        if not pages:
            return None
        skey = str(node.get('stateKey') or 'page')
        eff_state = context.get('state') if isinstance(context.get('state'), dict) else {}
        try:
            pidx = int(eff_state.get(skey, 0) or 0) % len(pages)
        except (TypeError, ValueError):
            pidx = 0
        pruned_pages = []
        for idx, page in enumerate(pages):
            if not isinstance(page, dict):
                continue
            pv = page.get('view')
            ppv = _prune_by_keep(pv, max_keep, context) if isinstance(pv, dict) else None
            if ppv is None and idx == pidx:
                ppv = {'type': 'spacer', 'size': 4}
            if ppv is not None:
                pruned_pages.append({**page, 'view': ppv})
            else:
                pruned_pages.append({**page, 'view': {'type': 'spacer', 'size': 4}})
        if not pruned_pages:
            return None
        out = dict(node)
        out['pages'] = pruned_pages
        return out
    if ntype in ('column', 'row', 'grid', 'stack'):
        pruned_children = []
        for c in node.get('children', []):
            pc = _prune_by_keep(c, max_keep, context)
            if pc is not None:
                pruned_children.append(pc)
        if not pruned_children:
            return None
        out = dict(node)
        out['children'] = pruned_children
        return out
    if ntype == 'list' and max_keep < 3:
        out = dict(node)
        out['max'] = max(1, min(int(node.get('max', 3)), max_keep))
        return out
    return dict(node)


def solve_widget_layout(
    bundle: dict[str, Any],
    size_name: str,
    data: dict[str, Any] | None,
    *,
    settings: dict[str, Any] | None = None,
    state: dict[str, Any] | None = None,
    now_ts: float | None = None,
    notice: str = '',
) -> dict[str, Any]:
    """Deterministically resolve bindings, collapse low-priority `keep` items to fit
    `size_name`, compute exact pixel rectangles, and guarantee zero overlap/clipping.
    With no data the card shows `notice`, or else its own `empty` message.
    """
    now = now_ts if now_ts is not None else time.time()
    card_w, card_h = SIZE_DIMENSIONS.get(size_name, SIZE_DIMENSIONS['small'])
    pad = CARD_PADDING
    inner_x, inner_y = float(pad), float(pad)
    inner_w, inner_h = float(card_w - 2 * pad), float(card_h - 2 * pad)

    eff_settings = _effective_settings(bundle, settings)
    eff_state = dict(state or {})
    is_empty = data is None

    context: dict[str, Any] = {
        **(data if isinstance(data, dict) else {}),
        'settings': eff_settings,
        'state': eff_state,
        'layout': {
            'size': size_name,
            'small': size_name == 'small',
            'medium': size_name == 'medium',
            'large': size_name == 'large',
            'wide': size_name == 'wide',
            'compact': size_name != 'large',
            'multiColumn': size_name != 'small',
            'span': list(SIZE_GRID_SPANS.get(size_name, (1, 1))),
        },
    }

    if is_empty and (notice or bundle.get('empty')):
        root_view: dict[str, Any] = {
            'type': 'column',
            'gap': 6,
            'children': [
                {'type': 'text', 'text': str(bundle.get('name') or 'Widget'), 'role': 'caption', 'tone': 'secondary', 'keep': 1},
                {'type': 'text', 'text': str(notice or bundle.get('empty')), 'role': 'medium', 'tone': 'secondary',
                 'maxLines': 4 if notice else 3, 'keep': 1},
            ],
        }
        if (bundle.get('source') or {}).get('type') == 'media.mpris':
            root_view['children'].append({'type': 'button', 'label': 'Open Listen', 'action': 'media.open_listen'})
    else:
        root_view = bundle.get('view') or {'type': 'column', 'children': [{'type': 'text', 'text': 'Empty'}]}

    chosen = {'type': 'spacer'}
    for max_keep in (5, 4, 3, 2, 1):
        cand = _prune_by_keep(root_view, max_keep, context)
        if cand is None:
            continue
        chosen = cand
        needed_h = _measure_intrinsic_height(cand, inner_w, context, now)
        if needed_h <= inner_h + 0.5:
            break

    boxes: list[dict[str, Any]] = []
    overflow_errors: list[dict[str, str]] = []
    placed_tree = _layout_node(
        chosen,
        inner_x,
        inner_y,
        inner_w,
        inner_h,
        context,
        now,
        'view',
        boxes,
        overflow_errors,
    )

    # Check exact bounding-box containment and sibling non-overlap.
    clip_px = 0.0
    for b in boxes:
        bx, by, bw, bh = b['x'], b['y'], b['w'], b['h']
        over_r = max(0.0, (bx + bw) - (card_w - pad + 0.5))
        over_b = max(0.0, (by + bh) - (card_h - pad + 0.5))
        over_l = max(0.0, (pad - 0.5) - bx)
        over_t = max(0.0, (pad - 0.5) - by)
        over = max(over_r, over_b, over_l, over_t)
        if over > clip_px:
            clip_px = over
        if over > 0.5:
            overflow_errors.append({
                'path': b['path'],
                'error': f'Node overflows {size_name} ({card_w}x{card_h}) card bounds by {over:.1f} px.',
                'fix': 'Mark secondary items with "keep": 2 or "keep": 3, reduce children, or remove "small" from sizes.',
            })

    overlap_px = 0.0
    leaf_boxes = [b for b in boxes if b.get('leaf')]
    for i in range(len(leaf_boxes)):
        a = leaf_boxes[i]
        for j in range(i + 1, len(leaf_boxes)):
            b = leaf_boxes[j]
            ix = min(a['x'] + a['w'], b['x'] + b['w']) - max(a['x'], b['x'])
            iy = min(a['y'] + a['h'], b['y'] + b['h']) - max(a['y'], b['y'])
            if ix > 0.5 and iy > 0.5:
                area_edge = min(ix, iy)
                overlap_px = max(overlap_px, area_edge)
                overflow_errors.append({
                    'path': b['path'],
                    'error': f'Overlaps sibling {a["path"]} by {area_edge:.1f} px in {size_name}.',
                    'fix': 'Reduce fixed controls or assign "keep": 2 to secondary elements.',
                })

    return {
        'size': size_name,
        'width': card_w,
        'height': card_h,
        'tree': placed_tree,
        'boxes': boxes,
        'clip_px': round(clip_px, 2),
        'overlap_px': round(overlap_px, 2),
        'errors': overflow_errors,
    }


def _layout_node(
    node: dict[str, Any],
    x: float,
    y: float,
    w: float,
    h: float,
    context: dict[str, Any],
    now_ts: float,
    path: str,
    boxes: list[dict[str, Any]],
    errors: list[dict[str, str]],
) -> dict[str, Any]:
    ntype = node['type']
    frame = {'x': round(x, 1), 'y': round(y, 1), 'w': round(max(0.0, w), 1), 'h': round(max(0.0, h), 1)}

    if ntype == 'column':
        children = node.get('children', [])
        gap = float(max(2, min(16, int(node.get('gap', 6)))))
        intrinsic = [_measure_intrinsic_height(c, w, context, now_ts) for c in children]
        flex_indices = [i for i, c in enumerate(children) if c.get('type') == 'spacer' and c.get('flex', True)]
        used = sum(intrinsic) + gap * max(0, len(children) - 1)
        extra = max(0.0, h - used)
        if flex_indices and extra > 0:
            per_flex = extra / len(flex_indices)
            for idx in flex_indices:
                intrinsic[idx] += per_flex
        elif extra > 0:
            # With no flexible spacer, dials grow into the free height of a larger card.
            gauges = [i for i, c in enumerate(children) if c.get('type') == 'gauge']
            for idx in gauges:
                ceiling = _gauge_height(children[idx], w, context, GAUGE_DIAL_MAX)
                intrinsic[idx] = max(intrinsic[idx], min(ceiling, intrinsic[idx] + extra / len(gauges)))
        # If tight by a few pixels on flexible lists/spacers, shrink spacer/list before overflowing.
        if used > h:
            deficit = used - h
            for idx in reversed(range(len(children))):
                ctype = children[idx].get('type')
                if ctype == 'spacer' and intrinsic[idx] > 2:
                    cut = min(deficit, intrinsic[idx] - 2)
                    intrinsic[idx] -= cut
                    deficit -= cut
                elif ctype in ('sparkline', 'gauge', 'clockFace') and deficit > 0:
                    floor = (36.0 if ctype == 'sparkline'
                             else (48.0 if ctype == 'clockFace'
                                   else _gauge_height(children[idx], w, context, GAUGE_DIAL_MIN)))
                    cut = min(deficit, max(0.0, intrinsic[idx] - floor))
                    intrinsic[idx] -= cut
                    deficit -= cut
                elif ctype == 'row' and deficit > 0 and any(
                    rc.get('type') == 'clockFace' for rc in (children[idx].get('children') or [])
                ):
                    cut = min(deficit, max(0.0, intrinsic[idx] - 64.0))
                    intrinsic[idx] -= cut
                    deficit -= cut
        cur_y = y
        out_children = []
        for idx, child in enumerate(children):
            ch = intrinsic[idx]
            out_children.append(_layout_node(child, x, cur_y, w, ch, context, now_ts, f'{path}.children[{idx}]', boxes, errors))
            cur_y += ch + gap
        boxes.append({**frame, 'path': path, 'type': ntype, 'leaf': False})
        return {'type': 'column', 'frame': frame, 'children': out_children}

    if ntype == 'row':
        children = node.get('children', [])
        gap = float(max(4, min(16, int(node.get('gap', 8)))))
        widths = _row_child_widths(children, gap, w, context)
        cur_x = x
        out_children = []
        for idx, child in enumerate(children):
            cw = widths[idx]
            ch = min(h, _measure_intrinsic_height(child, max(20.0, cw), context, now_ts))
            cy = y + max(0.0, (h - ch) * 0.5) if node.get('align', 'center') == 'center' else y
            out_children.append(_layout_node(child, cur_x, cy, cw, ch, context, now_ts, f'{path}.children[{idx}]', boxes, errors))
            cur_x += cw + gap
        boxes.append({**frame, 'path': path, 'type': ntype, 'leaf': False})
        return {'type': 'row', 'frame': frame, 'children': out_children}

    if ntype == 'grid':
        children = node.get('children', [])
        cols = max(1, min(4, int(node.get('columns', 2))))
        gap = float(max(4, min(16, int(node.get('gap', 8)))))
        cell_w = max(20.0, (w - gap * (cols - 1)) / cols)
        rows = max(1, int(math.ceil(len(children) / cols)))
        cur_y = y
        out_children = []
        for r in range(rows):
            row_slice = children[r * cols:(r + 1) * cols]
            rh = max(_measure_intrinsic_height(c, cell_w, context, now_ts) for c in row_slice)
            for c_idx, child in enumerate(row_slice):
                idx = r * cols + c_idx
                cx = x + c_idx * (cell_w + gap)
                out_children.append(_layout_node(child, cx, cur_y, cell_w, rh, context, now_ts, f'{path}.children[{idx}]', boxes, errors))
            cur_y += rh + gap
        boxes.append({**frame, 'path': path, 'type': ntype, 'leaf': False})
        return {'type': 'grid', 'frame': frame, 'columns': cols, 'children': out_children}

    if ntype == 'stack':
        children = node.get('children', [])
        out_children = [
            _layout_node(child, x, y, w, h, context, now_ts, f'{path}.children[{idx}]', boxes, errors)
            for idx, child in enumerate(children)
        ]
        boxes.append({**frame, 'path': path, 'type': ntype, 'leaf': False})
        return {'type': 'stack', 'frame': frame, 'children': out_children}

    if ntype == 'carousel':
        pages = node.get('pages') or []
        if not pages:
            return {'type': 'carousel', 'frame': frame, 'children': []}
        skey = str(node.get('stateKey') or 'page')
        eff_state = context.get('state') if isinstance(context.get('state'), dict) else {}
        try:
            pidx = int(eff_state.get(skey, 0) or 0) % len(pages)
        except (TypeError, ValueError):
            pidx = 0
        active_page = pages[pidx] if isinstance(pages[pidx], dict) else {}
        page_titles = [str(p.get('title') or f'Page {i + 1}') if isinstance(p, dict) else f'Page {i + 1}'
                       for i, p in enumerate(pages)]
        n_pages = len(pages)
        req_ctrl = str(node.get('controls') or 'auto')
        gap_hdr = 4.0
        # Decide whether tab buttons fit side-by-side; otherwise step down cleanly to ‹ Title · i/N ›.
        tab_widths = [max(float(MIN_TARGET), _button_label_width(t) + 16.0) for t in page_titles]
        tabs_fit = n_pages > 1 and (sum(tab_widths) + gap_hdr * (n_pages - 1) <= w + 0.5)
        if req_ctrl == 'tabs' and tabs_fit:
            mode_used = 'tabs'
        elif req_ctrl == 'auto' and tabs_fit:
            mode_used = 'tabs'
        elif req_ctrl == 'dots':
            mode_used = 'dots'
        else:
            mode_used = 'arrows'

        header_nodes: list[dict[str, Any]] = []
        hdr_h = float(MIN_TARGET)
        if mode_used == 'tabs':
            total_tw = sum(tab_widths) + gap_hdr * (n_pages - 1)
            extra_each = max(0.0, (w - total_tw) / n_pages)
            tx = x
            for i, ptitle in enumerate(page_titles):
                tw = tab_widths[i] + extra_each
                tframe = {'x': round(tx, 1), 'y': round(y, 1), 'w': round(tw, 1), 'h': round(hdr_h, 1)}
                header_nodes.append({
                    'type': 'button',
                    'frame': tframe,
                    'id': f'{node.get("id", "carousel")}_tab_{i}',
                    'label': ptitle,
                    'fullLabel': ptitle,
                    'icon': None,
                    'style': 'primary' if i == pidx else 'tonal',
                    'action': 'state.page',
                    'args': {'key': skey, 'index': i, 'count': n_pages},
                    'selected': i == pidx,
                })
                boxes.append({**tframe, 'path': f'{path}.tabs[{i}]', 'type': 'button', 'leaf': True})
                tx += tw + gap_hdr
        else:
            btn_w = float(MIN_TARGET)
            prev_f = {'x': round(x, 1), 'y': round(y, 1), 'w': round(btn_w, 1), 'h': round(hdr_h, 1)}
            next_f = {'x': round(x + w - btn_w, 1), 'y': round(y, 1), 'w': round(btn_w, 1), 'h': round(hdr_h, 1)}
            mid_x = x + btn_w + 4.0
            mid_w = max(20.0, w - 2.0 * btn_w - 8.0)
            mid_f = {'x': round(mid_x, 1), 'y': round(y + 6.0, 1), 'w': round(mid_w, 1), 'h': 20.0}
            header_nodes.append({
                'type': 'button',
                'frame': prev_f,
                'id': f'{node.get("id", "carousel")}_prev',
                'label': '‹',
                'fullLabel': '‹',
                'accessibilityLabel': 'Previous page',
                'icon': None,
                'style': 'tonal',
                'action': 'state.page',
                'args': {'key': skey, 'delta': -1, 'count': n_pages},
            })
            header_nodes.append({
                'type': 'text',
                'frame': mid_f,
                'text': _truncate_text_to_width(f'{page_titles[pidx]} {pidx + 1}/{n_pages}' if mode_used == 'arrows'
                                                else page_titles[pidx], mid_w, 12),
                'fullText': f'{page_titles[pidx]} ({pidx + 1} of {n_pages})',
                'role': 'caption',
                'fontSize': 12,
                'lineHeight': 16,
                'weight': 600,
                'tone': 'secondary',
                'align': 'center',
                'maxLines': 1,
            })
            header_nodes.append({
                'type': 'button',
                'frame': next_f,
                'id': f'{node.get("id", "carousel")}_next',
                'label': '›',
                'fullLabel': '›',
                'accessibilityLabel': 'Next page',
                'icon': None,
                'style': 'tonal',
                'action': 'state.page',
                'args': {'key': skey, 'delta': 1, 'count': n_pages},
            })
            boxes.append({**prev_f, 'path': f'{path}.prev', 'type': 'button', 'leaf': True})
            boxes.append({**mid_f, 'path': f'{path}.title', 'type': 'text', 'leaf': True})
            boxes.append({**next_f, 'path': f'{path}.next', 'type': 'button', 'leaf': True})

        body_y = y + hdr_h + 6.0
        body_h = max(0.0, h - hdr_h - 6.0)
        page_view = active_page.get('view') if isinstance(active_page.get('view'), dict) else {'type': 'spacer', 'size': 4}
        body_node = _layout_node(page_view, x, body_y, w, body_h, context, now_ts,
                                 f'{path}.pages[{pidx}].view', boxes, errors)
        boxes.append({**frame, 'path': path, 'type': ntype, 'leaf': False})
        return {
            'type': 'carousel',
            'frame': frame,
            'id': str(node.get('id') or 'carousel'),
            'stateKey': skey,
            'controls': mode_used,
            'pageIndex': pidx,
            'pageCount': n_pages,
            'pageTitle': page_titles[pidx],
            'bodyFrame': {'x': round(x, 1), 'y': round(body_y, 1), 'w': round(w, 1), 'h': round(body_h, 1)},
            'children': [*header_nodes, body_node],
        }

    # Leaf primitives
    if ntype in ('button', 'switch', 'toggle', 'textInput', 'dropTarget'):
        if w < MIN_TARGET - 0.5 or h < MIN_TARGET - 0.5:
            errors.append({
                'path': path,
                'error': f'Interactive {ntype} target ({w:.0f}x{h:.0f}) is smaller than minimum 32x32 units.',
                'fix': 'Place fewer buttons per row or show extra buttons only in medium/large/wide.',
            })

    if ntype == 'image':
        frame['w'] = min(frame['w'], node.get('width', node.get('size', 48)))
        frame['h'] = min(frame['h'], _measure_intrinsic_height(node, w, context, now_ts))
    boxes.append({**frame, 'path': path, 'type': ntype, 'leaf': ntype != 'spacer'})

    if ntype == 'image':
        return {
            'type': 'image',
            'frame': frame,
            'path': _local_image(_resolve_path_value(node.get('path'), context)),
            'radius': min(node.get('radius', 8), frame['w'] / 2, frame['h'] / 2),
            'fallbackIcon': node.get('fallbackIcon', 'photo'),
            'alt': str(_resolve_path_value(node.get('alt', ''), context) or ''),
        }

    if ntype == 'spacer':
        return {'type': 'spacer', 'frame': frame}

    if ntype == 'text':
        role = node.get('role', 'label')
        fsize, line_h, weight = TEXT_ROLES.get(role, (14, 20, 400))
        raw_txt = _readout_value(node, 'text', context)
        txt = '' if raw_txt is None else str(raw_txt)
        icon = node.get('icon')
        icon_reserve = 22.0 if icon else 0.0
        max_lines = max(1, min(4, int(node.get('maxLines', 1))))
        if max_lines == 1:
            fitted = _truncate_text_to_width(txt, max(12.0, w - icon_reserve), fsize)
        elif '\n' in txt:
            fitted = '\n'.join(
                _truncate_text_to_width(line, max(12.0, w - icon_reserve), fsize)
                for line in txt.split('\n', max_lines)[:max_lines]
            )
        else:
            fitted = _truncate_text_to_width(txt, max(12.0, (w - icon_reserve) * max_lines * 0.92), fsize)
        return {
            'type': 'text',
            'frame': frame,
            'text': fitted,
            'fullText': txt,
            'role': role,
            'fontSize': fsize,
            'lineHeight': line_h,
            'weight': weight,
            'tone': node.get('tone', 'ink'),
            'icon': icon,
            'maxLines': max_lines,
        }

    if ntype == 'number':
        role = node.get('role', 'title')
        fsize, line_h, weight = TEXT_ROLES.get(role, (24, 30, 600))
        raw_val = _readout_value(node, 'value', context, '0')
        prefix = str(_resolve_path_value(node.get('prefix', ''), context) or '')
        unit = str(_resolve_path_value(node.get('unit', ''), context) or '')
        val_s = '--' if raw_val is None else str(raw_val)
        combined = f'{prefix}{val_s}{(" " + unit) if unit and not unit.startswith(("%", "°")) else unit}'
        fitted, meridiem = _truncate_text_to_width(combined, w, fsize, tabular=True), ''
        if fitted != combined and re.fullmatch(r'\d{1,2}:\d{2}(?::\d{2})? [AP]M', combined):
            # A big clock keeps its digits whole and sets AM or PM small on the same baseline.
            hands, _, half = combined.partition(' ')
            if (_estimate_text_width(hands, fsize, tabular=True) + MERIDIEM_GAP
                    + _estimate_text_width(half, MERIDIEM_SIZE) <= w):
                fitted, meridiem = hands, half
        return {
            'type': 'number',
            'frame': frame,
            'text': fitted,
            'meridiem': meridiem,
            'meridiemSize': MERIDIEM_SIZE,
            'meridiemGap': MERIDIEM_GAP,
            'fullText': combined,
            'role': role,
            'fontSize': fsize,
            'lineHeight': line_h,
            'weight': weight,
            'tone': node.get('tone', 'ink'),
            'tabular': True,
        }

    if ntype == 'countdown':
        role = node.get('role', 'title')
        fsize, line_h, weight = TEXT_ROLES.get(role, (24, 30, 600))
        target_val = _resolve_path_value(node.get('target', ''), context)
        fmt = node.get('format', 'auto')
        val_s, finished = format_countdown_value(target_val, fmt=fmt, now_ts=now_ts)
        lbl = str(_resolve_path_value(node.get('label', ''), context) or '')
        if lbl and target_val == '':
            # Nothing to count down to, such as "Today · All day": the label's lead is the reading.
            val_s, _, lbl = lbl.partition(' · ')
        return {
            'type': 'countdown',
            'frame': frame,
            'text': _truncate_text_to_width(val_s, w, fsize, tabular=True),
            'label': _truncate_text_to_width(lbl, w, 12) if lbl else '',
            'target': str(target_val or ''),
            'format': fmt,
            'finished': finished,
            'role': role,
            'fontSize': fsize,
            'lineHeight': line_h,
            'weight': weight,
            'tone': 'success' if finished else node.get('tone', 'ink'),
            'tabular': True,
        }

    if ntype == 'symbol':
        name = _resolve_path_value(node.get('name', 'star'), context)
        return {
            'type': 'symbol',
            'frame': frame,
            'name': name if name in ALLOWED_SYMBOLS else FALLBACK_SYMBOL,
            'glyph': widget_weather.GLYPHS.get(name),
            'size': max(16, min(36, int(node.get('size', 20)))),
            'tone': node.get('tone', 'accent'),
        }

    if ntype == 'progress':
        raw_v = _resolve_path_value(node.get('value', 0), context)
        raw_m = _resolve_path_value(node.get('max', 100), context)
        try:
            val_f = float(raw_v or 0.0)
        except (TypeError, ValueError):
            val_f = 0.0
        try:
            max_f = max(0.001, float(raw_m or 100.0))
        except (TypeError, ValueError):
            max_f = 100.0
        frac = max(0.0, min(1.0, val_f / max_f))
        lbl = str(_resolve_path_value(node.get('label', ''), context) or '')
        return {
            'type': 'progress',
            'frame': frame,
            'fraction': round(frac, 4),
            'value': val_f,
            'max': max_f,
            'label': _truncate_text_to_width(lbl, max(20.0, w - 44.0), 12) if lbl else '',
            'percentText': f'{int(round(frac * 100))}%',
            'style': node.get('style', 'linear'),
            'tone': node.get('tone', 'accent'),
        }

    if ntype == 'gauge':
        return _resolve_gauge(node, frame, context)

    if ntype == 'sparkline':
        return _resolve_sparkline(node, frame, context)

    if ntype == 'clockFace':
        now_local = datetime.now().astimezone()
        raw_hour = _resolve_path_value(node.get('hour'), context)
        raw_min = _resolve_path_value(node.get('minute'), context)
        hour_i = int(raw_hour) if isinstance(raw_hour, (int, float)) else now_local.hour
        min_i = int(raw_min) if isinstance(raw_min, (int, float)) else now_local.minute
        style = _resolve_path_value(node.get('style', 'scallop'), context)
        if style not in CLOCK_FACE_STYLES:
            style = 'chronograph' if node.get('style') != 'scallop' and isinstance(node.get('style'), str) and node['style'].startswith('$') else 'scallop'
        tfmt = _time_mode(_resolve_path_value(node.get('timeFormat', 'auto'), context))
        use_24h = (tfmt == '24h') if tfmt in ('12h', '24h') else (clock_format.effective_clock_format() == '24h')
        disp_h = hour_i if use_24h else (hour_i % 12 or 12)
        day_lbl = str(_resolve_path_value(node.get('dateLabel', ''), context) or now_local.strftime('%a %d'))
        city_lbl = str(_resolve_path_value(node.get('label', ''), context) or '')
        raw_sec = _resolve_path_value(node.get('second'), context) if node.get('second') is not None else None
        sec_val = int(raw_sec) % 60 if isinstance(raw_sec, (int, float)) and not isinstance(raw_sec, bool) else None
        return {
            'type': 'clockFace',
            'frame': frame,
            'style': style,
            'hour': hour_i % 24,
            'minute': min_i % 60,
            'second': sec_val,
            'hourText': f'{disp_h:02d}',
            'minuteText': f'{min_i % 60:02d}',
            'meridiem': '' if use_24h else ('AM' if hour_i < 12 else 'PM'),
            'dateLabel': _truncate_text_to_width(day_lbl, max(24.0, w), 11),
            'label': _truncate_text_to_width(city_lbl, max(24.0, w), 12),
            'tone': node.get('tone', 'accent'),
        }

    if ntype == 'calendarGrid':
        now_d = date.today()
        month_title = str(_resolve_path_value(node.get('monthTitle', ''), context) or now_d.strftime('%B %Y'))
        raw_wk = _resolve_path_value(node.get('weekdays', []), context)
        if isinstance(raw_wk, list) and len(raw_wk) == 7:
            weekdays = [str(d)[:2] for d in raw_wk]
        else:
            short = ('Su', 'Mo', 'Tu', 'We', 'Th', 'Fr', 'Sa')
            fw = clock_format.first_weekday()
            weekdays = [short[(fw + i) % 7] for i in range(7)]
        raw_cells = _resolve_path_value(node.get('cells', []), context)
        if isinstance(raw_cells, list) and len(raw_cells) >= 28:
            cells = raw_cells[:42]
        elif clock_calendar is not None:
            grid = clock_calendar.build_month_grid(now_d.year, now_d.month, now_d, now_d, ())
            month_title = grid['monthTitle']
            weekdays = grid['weekdays']
            cells = grid['cells']
        else:
            cells = []
        return {
            'type': 'calendarGrid',
            'frame': frame,
            'monthTitle': _truncate_text_to_width(month_title, max(24.0, w), 12),
            'weekdays': weekdays,
            'cells': cells[:42],
            'tone': node.get('tone', 'accent'),
        }

    if ntype == 'list':
        raw_items = _resolve_path_value(node.get('items', []), context)
        max_rows = max(1, min(6, min(int(node.get('max', 3)), max(1, int((h + 4) // 30)))))
        rows_out = []
        if isinstance(raw_items, list):
            for entry in raw_items[:max_rows]:
                if isinstance(entry, dict):
                    title = str(entry.get('title') or entry.get('name') or '')
                    detail = str(entry.get('detail') or entry.get('time') or '')
                    icon = entry.get('icon') if entry.get('icon') in ALLOWED_SYMBOLS else ''
                    title_w = w - (68.0 if detail else 8.0) - (LIST_ICON_SLOT if icon else 0.0)
                    rows_out.append({
                        'title': _truncate_text_to_width(title, max(24.0, title_w), 13),
                        'fullTitle': title,
                        'icon': icon,
                        'glyph': widget_weather.GLYPHS.get(icon),
                        'detail': _truncate_text_to_width(detail, 64.0, 12, tabular=True) if detail else '',
                        'action': entry.get('action'),
                        'target': entry.get('target'),
                    })
                else:
                    s = str(entry)
                    rows_out.append({
                        'title': _truncate_text_to_width(s, max(24.0, w - 8.0), 13),
                        'fullTitle': s,
                        'detail': '',
                    })
        empty_txt = str(_resolve_path_value(node.get('emptyText', 'Nothing yet'), context) or 'Nothing yet')
        return {
            'type': 'list',
            'frame': frame,
            'rows': rows_out,
            'emptyText': _truncate_text_to_width(empty_txt, w, 13),
        }

    if ntype == 'button':
        lbl = str(_resolve_path_value(node.get('label', 'Action'), context) or 'Action')
        icon = node.get('icon')
        label_w = w - 4.0  # the host keeps this much clear of the label
        if icon and not lbl.startswith('+'):
            if _button_label_width(lbl) <= label_w - BUTTON_ICON_SLOT:
                label_w -= BUTTON_ICON_SLOT
            else:
                icon = None  # words outrank a decorative symbol
        raw_args = node.get('args')
        resolved_args = {}
        if isinstance(raw_args, dict):
            resolved_args = {k: _resolve_path_value(v, context) for k, v in raw_args.items()}
        return {
            'type': 'button',
            'frame': frame,
            'id': str(node.get('id') or lbl.lower().replace(' ', '_')),
            'label': _truncate_text_to_width(lbl, max(16.0, label_w / BUTTON_WEIGHT), BUTTON_FONT_SIZE),
            'fullLabel': lbl,
            'icon': icon,
            'style': node.get('style', 'tonal'),
            'action': str(node.get('action') or 'state.noop'),
            'args': resolved_args,
        }

    if ntype in ('switch', 'toggle'):
        lbl = str(_resolve_path_value(node.get('label', ''), context) or '')
        detail = str(_resolve_path_value(node.get('detail', ''), context) or '') if ntype == 'toggle' else ''
        chk_raw = _resolve_path_value(node.get('checked', False), context)
        checked = bool(chk_raw) if not isinstance(chk_raw, str) else chk_raw.lower() in ('1', 'true', 'yes', 'on')
        raw_args = node.get('args')
        resolved_args = {k: _resolve_path_value(v, context) for k, v in raw_args.items()} if isinstance(raw_args, dict) else {}
        return {
            'type': ntype,
            'frame': frame,
            'id': str(node.get('id') or lbl.lower().replace(' ', '_') or ntype),
            'label': _truncate_text_to_width(lbl, max(16.0, w - 48.0), 13),
            'fullLabel': lbl,
            'detail': _truncate_text_to_width(detail, max(16.0, w - 48.0), 11) if detail else '',
            'style': str(node.get('style') or 'switch'),
            'checked': checked,
            'action': str(node.get('action') or 'state.toggle'),
            'args': resolved_args,
        }

    if ntype == 'textInput':
        val = str(_resolve_path_value(node.get('value', ''), context) or '')
        placeholder = str(_resolve_path_value(node.get('placeholder', 'Type here…'), context) or '')
        submit_lbl = str(_resolve_path_value(node.get('submitLabel', ''), context) or '')
        submit_w = min(max(52.0, _button_label_width(submit_lbl) + 20.0), w * 0.4) if submit_lbl else 0.0
        field_w = max(40.0, w - (submit_w + 6.0 if submit_w else 0.0))
        raw_args = node.get('args')
        resolved_args = {k: _resolve_path_value(v, context) for k, v in raw_args.items()} if isinstance(raw_args, dict) else {}
        return {
            'type': 'textInput',
            'frame': frame,
            'id': str(node.get('id') or 'text_input'),
            'stateKey': str(node.get('stateKey') or 'text'),
            'value': val,
            'placeholder': _truncate_text_to_width(placeholder, max(24.0, field_w - 16.0), 12.5),
            'fullPlaceholder': placeholder,
            'submitLabel': submit_lbl,
            'submitW': round(submit_w, 1),
            'fieldW': round(field_w, 1),
            'clearOnSubmit': bool(node.get('clearOnSubmit', False)),
            'maxLength': int(node.get('maxLength', 120)),
            'action': str(node.get('action') or 'state.set_text'),
            'args': resolved_args,
        }

    if ntype == 'dropTarget':
        lbl = str(_resolve_path_value(node.get('label', 'Drop files here'), context) or 'Drop files here')
        raw_args = node.get('args')
        resolved_args = {k: _resolve_path_value(v, context) for k, v in raw_args.items()} if isinstance(raw_args, dict) else {}
        return {
            'type': 'dropTarget',
            'frame': frame,
            'id': str(node.get('id') or 'drop'),
            'label': _truncate_text_to_width(lbl, max(20.0, w - 34.0), 12),
            'accept': node.get('accept', 'any'),
            'action': str(node.get('action') or 'drop.handle'),
            'args': resolved_args,
        }

    return {'type': ntype, 'frame': frame}


def secret_settings(bundle: dict[str, Any]) -> dict[str, dict[str, Any]]:
    """The keys a widget asks its owner for: setting id to its spec. Their values live in the keyring."""
    schema = bundle.get('settings')
    return {key: spec for key, spec in schema.items()
            if isinstance(spec, dict) and spec.get('type') == 'secret'} if isinstance(schema, dict) else {}


def _secret_host(bundle: dict[str, Any], key: str) -> str:
    """The one host a key may be sent to: the one its setting names, or the widget's only host."""
    hosts = WidgetBroker._declared_hosts(bundle)
    named = str(secret_settings(bundle).get(key, {}).get('host') or '').strip().lower()
    return named if named in hosts else hosts[0] if len(hosts) == 1 and not named else ''


def uses_place(bundle: dict[str, Any]) -> bool:
    grants = bundle.get('grants')
    return isinstance(grants, dict) and grants.get('place') is True


def _effective_settings(bundle: dict[str, Any], overrides: dict[str, Any] | None = None) -> dict[str, Any]:
    """Defaults with the owner's choices over them. A key is never a setting value: it stays in the keyring."""
    out: dict[str, Any] = {}
    schema = bundle.get('settings')
    secret = secret_settings(bundle)
    if isinstance(schema, dict):
        for key, spec in schema.items():
            if isinstance(spec, dict) and 'default' in spec and key not in secret:
                out[key] = spec['default']
    if isinstance(overrides, dict):
        for key, val in overrides.items():
            if key not in secret:
                out[key] = val
    return out


def _stress_value(val: Any) -> Any:
    if isinstance(val, str):
        if len(val) >= 10 and val[:4].isdigit() and val[4] == '-':
            return val
        if re.fullmatch(r'\d{1,2}:\d{2}(?: [AP]M)?', val):
            return '10:48 PM' if val.endswith('M') else '22:48'  # a clock reading grows no longer than this
        base = val.strip() or 'Sample'
        return f'{base} — Extended Long Label Stress Check 888'
    if isinstance(val, (int, float)) and not isinstance(val, bool):
        return 88888 if isinstance(val, int) else 8888.88
    if isinstance(val, list):
        if not val:
            return ['Stress Item One — Long Description', 'Stress Item Two — Long Description']
        return [_stress_value(x) for x in val[:6]]
    if isinstance(val, dict):
        return {k: _stress_value(v) for k, v in val.items()}
    return val


def validate_widget_bundle(
    bundle: Any,
    *,
    source_code: str | None = None,
    accent_seed: str = DEFAULT_ACCENT,
    contact_sheet_path: Path | None = None,
    now_ts: float | None = None,
) -> dict[str, Any]:
    """Run exhaustive schema, taint-isolation, WCAG contrast, and 16-cell layout
    verification in < 100 ms. Optionally render a 16-cell Cairo PNG contact sheet.
    """
    t0 = time.monotonic()
    errors: list[dict[str, str]] = []

    if not isinstance(bundle, dict):
        return {
            'valid': False,
            'elapsed_ms': round((time.monotonic() - t0) * 1000.0, 2),
            'errors': [{'path': '$', 'error': 'Widget manifest must be a JSON object.', 'fix': 'Provide a valid widget.json object.'}],
            'cells': [],
        }

    version = bundle.get('widget', bundle.get('schema', 1))
    if version != WIDGET_SCHEMA_VERSION:
        errors.append({'path': 'widget', 'error': f'Unsupported widget schema version {version!r}.', 'fix': 'Set "widget": 1.'})

    name = bundle.get('name')
    if not isinstance(name, str) or not name.strip() or len(name.strip()) > 64:
        errors.append({'path': 'name', 'error': 'Widget requires a printable "name" (1..64 chars).', 'fix': 'Set "name": "My Widget".'})

    sizes = bundle.get('sizes', ['small', 'medium'])
    if not isinstance(sizes, list) or not sizes or any(s not in SIZE_DIMENSIONS for s in sizes):
        errors.append({'path': 'sizes', 'error': f'Invalid sizes {sizes!r}.',
                       'fix': 'Use a non-empty subset of ["small", "medium", "large", "wide"].'})
        sizes = ['small', 'medium']

    if 'sample' not in bundle or not isinstance(bundle.get('sample'), dict):
        errors.append({'path': 'sample', 'error': 'Widget must declare a "sample" data object for offline & matrix verification.', 'fix': 'Add "sample": {...}.'})

    empty_msg = bundle.get('empty')
    if not isinstance(empty_msg, str) or not empty_msg.strip():
        errors.append({'path': 'empty', 'error': 'Widget must declare a plain-text "empty" fallback message.', 'fix': 'Add "empty": "Nothing scheduled".'})

    # Source & Taint-Separation Security Validation
    source_cfg = bundle.get('source') or {'type': 'none'}
    if not isinstance(source_cfg, dict):
        errors.append({'path': 'source', 'error': '"source" must be an object.', 'fix': 'Use {"type": "none"} or {"type": "python", "file": "source.py"}.'})
        source_cfg = {'type': 'none'}

    all_sources = _all_sources()
    all_private = _all_private_sources()
    src_type = str(source_cfg.get('type') or ('python' if source_cfg.get('file') else 'none'))
    if src_type not in all_sources:
        errors.append({'path': 'source.type', 'error': f'Unknown source type {src_type!r}.', 'fix': f'Allowed: {sorted(all_sources)}'})

    grants = bundle.get('grants') if isinstance(bundle.get('grants'), dict) else {}
    local_sources = set(grants.get('local_sources') or [])
    if src_type in widget_producers.SOURCES and src_type not in local_sources:
        errors.append({'path': 'grants.local_sources', 'error': f'{src_type} needs an explicit local source grant.',
                       'fix': f'Add {src_type!r} to grants.local_sources for the owner to review.'})
    if src_type in all_private:
        local_sources.add(src_type)
    hosts_raw = grants.get('hosts') or source_cfg.get('hosts') or []
    hosts: list[str] = []
    if not isinstance(hosts_raw, list):
        errors.append({'path': 'grants.hosts', 'error': 'hosts must be a list of hostnames.', 'fix': 'Use ["api.example.org"].'})
    else:
        for idx, h in enumerate(hosts_raw):
            hs = str(h or '').strip().lower()
            if not hs or '/' in hs or ':' in hs or ' ' in hs:
                errors.append({'path': f'grants.hosts[{idx}]', 'error': f'Invalid hostname {h!r}.', 'fix': 'Supply bare HTTPS domain names only.'})
            else:
                hosts.append(hs)

    # Taint Rule: Private local data XOR Network hosts by default!
    private_used = sorted(local_sources & all_private)
    cross_approved = bool(grants.get('cross_taint_owner_approved'))
    if private_used and hosts and not cross_approved:
        errors.append({
            'path': 'grants',
            'error': f'Taint-isolation violation: cannot combine private local sources {private_used} with network hosts {hosts} by default.',
            'fix': 'Remove network hosts or remove private local data bindings to prevent exfiltration.',
        })

    # Visibility Scope & Privacy Gate (Desktop, Lock Screen, Both)
    vis = str(bundle.get('visibility') or 'desktop')
    if vis not in VISIBILITY_SCOPES:
        errors.append({'path': 'visibility', 'error': f'Invalid visibility scope {vis!r}.',
                       'fix': 'Use "desktop", "lock_screen", or "both".'})
    allowed_vis = bundle.get('allowed_visibilities')
    if allowed_vis is not None:
        if not isinstance(allowed_vis, list) or not allowed_vis or any(v not in VISIBILITY_SCOPES for v in allowed_vis):
            errors.append({'path': 'allowed_visibilities', 'error': f'Invalid allowed_visibilities {allowed_vis!r}.',
                           'fix': 'Use a non-empty subset of ["desktop", "lock_screen", "both"].'})
            allowed_vis = None
    is_private_bundle = bool(private_used or bundle.get('private', False) or secret_settings(bundle))
    if is_private_bundle and (vis in ('lock_screen', 'both') or
                              any(v in ('lock_screen', 'both') for v in (allowed_vis or []))):
        errors.append({
            'path': 'visibility',
            'error': 'Privacy violation: widgets with private local data or secrets cannot be shown on the Lock Screen.',
            'fix': 'Set "visibility": "desktop" (and remove lock_screen/both from allowed_visibilities).',
        })

    # Adaptive Refresh Policy Validation
    refresh_cfg = bundle.get('refresh')
    if refresh_cfg is not None:
        if not isinstance(refresh_cfg, dict):
            errors.append({'path': 'refresh', 'error': '"refresh" must be an object.',
                           'fix': 'Use {"mode": "event"|"minute"|"second"|"adaptive"|"polled"}.'})
        else:
            rmode = str(refresh_cfg.get('mode') or '')
            if rmode not in REFRESH_MODES:
                errors.append({'path': 'refresh.mode', 'error': f'Invalid refresh mode {rmode!r}.',
                               'fix': f'Allowed: {sorted(REFRESH_MODES)}'})
            iv = refresh_cfg.get('interval_seconds')
            if iv is not None:
                floor = REFRESH_SECONDS_MIN if (src_type == 'python' or src_type in NETWORK_SOURCES) else POLLED_SECONDS_MIN
                if type(iv) is not int or not floor <= iv <= REFRESH_SECONDS_MAX:
                    errors.append({'path': 'refresh.interval_seconds', 'error': f'Invalid interval_seconds {iv!r}.',
                                   'fix': f'Use whole seconds from {floor} to {REFRESH_SECONDS_MAX}.'})
            coal = refresh_cfg.get('coalesce_seconds')
            if coal is not None and (type(coal) is not int or not 1 <= coal <= 3600):
                errors.append({'path': 'refresh.coalesce_seconds', 'error': f'Invalid coalesce_seconds {coal!r}.',
                               'fix': 'Use whole seconds from 1 to 3600.'})
            if rmode == 'adaptive':
                for rk in ('base', 'active'):
                    rv = refresh_cfg.get(rk)
                    if rv is not None and rv not in ('event', 'minute', 'second', 'polled'):
                        errors.append({'path': f'refresh.{rk}', 'error': f'Invalid adaptive {rk} mode {rv!r}.',
                                       'fix': 'Use "event", "minute", "second", or "polled".'})

    if src_type == widget_weather.SOURCE and not set(widget_weather.HOSTS) <= set(hosts):
        errors.append({'path': 'grants.hosts', 'error': f'{src_type} reads {list(widget_weather.HOSTS)}.',
                       'fix': f'Set grants.hosts to {list(widget_weather.HOSTS)} for the owner to review.'})
    every = source_cfg.get('refresh_seconds')
    if every is not None and (type(every) is not int or not REFRESH_SECONDS_MIN <= every <= REFRESH_SECONDS_MAX):
        errors.append({'path': 'source.refresh_seconds', 'error': f'Invalid refresh interval {every!r}.',
                       'fix': f'Use whole seconds from {REFRESH_SECONDS_MIN} to {REFRESH_SECONDS_MAX}, or leave it out.'})

    urls = source_cfg.get('urls', [])
    if not isinstance(urls, list):
        errors.append({'path': 'source.urls', 'error': 'urls must be a list.',
                       'fix': 'Declare the HTTPS URLs this widget needs to read.'})
    else:
        for idx, url in enumerate(urls):
            try:
                _check_widget_url(url, hosts)
            except ValueError as exc:
                errors.append({'path': f'source.urls[{idx}]', 'error': str(exc),
                               'fix': 'Use an HTTPS URL with a hostname listed in grants.hosts.'})
            else:
                _check_template_fields(bundle, url, urlparse(url).hostname or '', f'source.urls[{idx}]', errors)
    if 'place' in grants and not isinstance(grants['place'], bool):
        errors.append({'path': 'grants.place', 'error': 'grants.place must be true or false.',
                       'fix': 'Set "place": true to use the owner\'s place, or leave it out.'})
    _check_request_headers(bundle, source_cfg.get('headers'), hosts, errors)

    # Protected credential path shield on settings & grants.paths
    for p_idx, raw_p in enumerate(grants.get('paths') or []):
        if isinstance(raw_p, str) and raw_p.strip():
            cand_p = Path(os.path.expanduser(raw_p.strip()))
            if is_protected_path(cand_p):
                errors.append({
                    'path': f'grants.paths[{p_idx}]',
                    'error': f'Credential path {raw_p!r} is shielded in LumenStep.',
                    'fix': 'Bind only normal user folders outside ~/.ssh, ~/.gnupg, ~/.local/share/keyrings and CLI auth.',
                })

    settings_schema = bundle.get('settings')
    if settings_schema is not None:
        if not isinstance(settings_schema, dict):
            errors.append({'path': 'settings', 'error': '"settings" must be an object mapping field IDs to form specs.', 'fix': 'Use {"city": {"type": "text", "label": "City", "default": "Tokyo"}}.'})
        else:
            for skey, sspec in settings_schema.items():
                if not isinstance(sspec, dict):
                    errors.append({'path': f'settings.{skey}', 'error': 'Setting spec must be an object.', 'fix': 'Include "type", "label", and "default".'})
                    continue
                if sspec.get('type') == 'secret':
                    _check_secret_setting(bundle, str(skey), sspec, hosts, errors)
                    continue
                def_v = sspec.get('default')
                if isinstance(def_v, str) and (def_v.startswith('/') or def_v.startswith('~')):
                    if is_protected_path(Path(os.path.expanduser(def_v))):
                        errors.append({
                            'path': f'settings.{skey}.default',
                            'error': f'Default path {def_v!r} targets a shielded credential path.',
                            'fix': 'Use ~/Documents or ~/Downloads.',
                        })

    if source_code is not None:
        try:
            compile(source_code, 'source.py', 'exec')
        except SyntaxError as exc:
            errors.append({
                'path': 'source.py',
                'error': f'Python syntax error on line {exc.lineno}: {exc.msg}',
                'fix': 'Fix the Python syntax in source.py.',
            })

    view = bundle.get('view')
    _check_schema_node(view, 'view', errors)
    if errors:
        return {
            'valid': False,
            'elapsed_ms': round((time.monotonic() - t0) * 1000.0, 2),
            'errors': errors,
            'cells': [],
        }

    # WCAG Contrast Verification across Light and Dark palettes
    contrast_checks: dict[str, float] = {}
    for scheme in ('light', 'dark'):
        pal = _palette_colors(scheme, accent_seed=accent_seed)
        surf = pal['surface']
        for role_name in ('ink', 'secondary', 'accent', 'success', 'warning', 'danger'):
            ratio = wcag_contrast_ratio(pal[role_name], surf)
            contrast_checks[f'{scheme}.{role_name}'] = round(ratio, 2)
            if ratio < 4.5 - 1e-3:
                errors.append({
                    'path': f'palette.{scheme}.{role_name}',
                    'error': f'{scheme} {role_name} contrast {ratio:.2f}:1 is below 4.5:1.',
                    'fix': 'Use standard semantic token roles.',
                })
        out_ratio = wcag_contrast_ratio(pal['outline'], surf)
        contrast_checks[f'{scheme}.outline'] = round(out_ratio, 2)
        if out_ratio < 3.0 - 1e-3:
            errors.append({
                'path': f'palette.{scheme}.outline',
                'error': f'{scheme} outline contrast {out_ratio:.2f}:1 is below 3.0:1.',
                'fix': 'Use standard outline role.',
            })
        btn_ratio = wcag_contrast_ratio(pal['onFill'], pal['accentFill'])
        contrast_checks[f'{scheme}.primaryButton'] = round(btn_ratio, 2)

    # 16-Cell Matrix Verification:
    # 4 variants ((light, 1x, sample), (dark, 1x, sample), (light, 2x, stress), (dark, 2x, empty))
    # × 4 size classes (small 1x1, medium 2x1, large 2x2, wide 3x1).
    # Geometry assertions enforce 0.0 px overlap/clipping on every size the widget
    # actually declares in `sizes` (and still render all 16 cells on the contact sheet!).
    now = now_ts if now_ts is not None else time.time()
    sample_data = bundle.get('sample') or {}
    stress_data = _stress_value(sample_data)
    declared_sizes = set(sizes)

    variants = (
        ('light_1x_sample', 'light', 1, sample_data),
        ('dark_1x_sample', 'dark', 1, sample_data),
        ('light_2x_stress', 'light', 2, stress_data),
        ('dark_2x_empty', 'dark', 2, None),
    )

    cells: list[dict[str, Any]] = []
    for var_id, scheme, scale, cell_data in variants:
        for sz in SIZE_ORDER:
            solved = solve_widget_layout(bundle, sz, cell_data, now_ts=now)
            enforced = sz in declared_sizes
            if enforced and solved['errors']:
                for err in solved['errors']:
                    errors.append({
                        'path': err['path'],
                        'error': f'[{var_id} · {sz}] {err["error"]}',
                        'fix': err['fix'],
                    })
            cells.append({
                'cell': f'{var_id}:{sz}',
                'scheme': scheme,
                'scale': scale,
                'size': sz,
                'enforced': enforced,
                'width': solved['width'],
                'height': solved['height'],
                'clip_px': solved['clip_px'],
                'overlap_px': solved['overlap_px'],
                'passed': (len(solved['errors']) == 0) if enforced else True,
                'tree': solved['tree'],
            })

    # Verify every additional page of any carousel across declared sizes (sample + stress).
    carousels: list[tuple[str, int]] = []
    def _find_carousels(nd: Any) -> None:
        if not isinstance(nd, dict):
            return
        if nd.get('type') == 'carousel' and isinstance(nd.get('pages'), list) and len(nd['pages']) > 1:
            carousels.append((str(nd.get('stateKey') or 'page'), len(nd['pages'])))
            for pg in nd['pages']:
                if isinstance(pg, dict):
                    _find_carousels(pg.get('view'))
        for ch in nd.get('children') or []:
            _find_carousels(ch)
    _find_carousels(view)
    for skey, pcount in carousels:
        for pidx in range(1, pcount):
            for var_id, cell_data in (('sample', sample_data), ('stress', stress_data)):
                for sz in sizes:
                    solved_p = solve_widget_layout(bundle, sz, cell_data, state={skey: pidx}, now_ts=now)
                    for err in solved_p['errors']:
                        errors.append({
                            'path': err['path'],
                            'error': f'[{var_id} · {sz} · page {pidx}] {err["error"]}',
                            'fix': err['fix'],
                        })

    elapsed_ms = round((time.monotonic() - t0) * 1000.0, 2)
    sheet_written: str | None = None
    if contact_sheet_path is not None and cairo is not None:
        render_contact_sheet(bundle, cells, contact_sheet_path, accent_seed=accent_seed)
        sheet_written = str(contact_sheet_path)

    # Deduplicate identical errors across variants while keeping deterministic order.
    dedup_errors: list[dict[str, str]] = []
    seen_err: set[tuple[str, str]] = set()
    for e in errors:
        sig = (e['path'], e['error'])
        if sig not in seen_err:
            seen_err.add(sig)
            dedup_errors.append(e)

    return {
        'valid': len(dedup_errors) == 0,
        'elapsed_ms': elapsed_ms,
        'cell_count': len(cells),
        'contrast': contrast_checks,
        'errors': dedup_errors,
        'contact_sheet': sheet_written,
        'cells': [
            {k: v for k, v in c.items() if k != 'tree'}
            for c in cells
        ],
    }


def _cairo_rounded_rect(ctx: Any, x: float, y: float, w: float, h: float, r: float) -> None:
    r = max(0.0, min(r, w * 0.5, h * 0.5))
    ctx.new_sub_path()
    ctx.arc(x + w - r, y + r, r, -math.pi / 2, 0)
    ctx.arc(x + w - r, y + h - r, r, 0, math.pi / 2)
    ctx.arc(x + r, y + h - r, r, math.pi / 2, math.pi)
    ctx.arc(x + r, y + r, r, math.pi, 3 * math.pi / 2)
    ctx.close_path()


def _cairo_text(ctx: Any, text: str, x: float, mid_y: float, size: float, color: str,
                max_w: float, *, bold: bool = False, align: float = 0.0) -> None:
    """Draw tabular text with its cap height centered on `mid_y`; `align` is 0 left, 0.5 center, 1 right.
    Like LMFitTabular, shorten it when the real font is wider than the solver's estimate."""
    if not text:
        return
    ctx.select_font_face(optical_family(size), cairo.FONT_SLANT_NORMAL, cairo.FONT_WEIGHT_BOLD if bold else cairo.FONT_WEIGHT_NORMAL)
    ctx.set_font_size(size)
    ctx.set_source_rgb(*_hex_to_rgb(color))
    digit = max(ctx.text_extents(d).x_advance for d in '0123456789')

    def measure(value: str) -> list[tuple[str, float]]:
        return [(run, digit if run in '0123456789' else ctx.text_extents(run).x_advance)
                for run in re.findall(r'[0-9]|[^0-9]+', value)]

    runs = measure(text)
    stem = text
    while stem and sum(advance for _, advance in runs) > max_w:
        stem = stem[:-1].rstrip('… ')
        runs = measure(stem + '…')
    x -= align * sum(advance for _, advance in runs)
    for run, advance in runs:
        ctx.move_to(x + (advance - ctx.text_extents(run).x_advance) / 2, mid_y + 0.36 * size)
        ctx.show_text(run)
        x += advance


def _paint_glyph_cairo(ctx: Any, glyph: list[list[Any]], x: float, y: float, size: float) -> None:
    """Stroke a unit-square glyph in the current color. The AppKit host paints the same description."""
    def arc(cx: float, cy: float, radius: float, start: float, end: float) -> None:
        draw = ctx.arc if end >= start else ctx.arc_negative
        draw(x + cx * size, y + cy * size, radius * size, math.radians(start), math.radians(end))

    ctx.set_line_width(max(1.5, size * 0.075))
    ctx.set_line_cap(cairo.LINE_CAP_ROUND)
    ctx.set_line_join(cairo.LINE_JOIN_ROUND)
    for op in glyph:
        kind = op[0]
        ctx.new_path()
        if kind in ('c', 'd'):
            arc(op[1], op[2], op[3], 0, 360)
            ctx.fill() if kind == 'd' else ctx.stroke()
        elif kind == 'l':
            ctx.move_to(x + op[1] * size, y + op[2] * size)
            ctx.line_to(x + op[3] * size, y + op[4] * size)
            ctx.stroke()
        elif kind == 'p':
            for seg in op[2]:
                if seg[0] == 'a':
                    arc(*seg[1:6])
                else:
                    (ctx.move_to if seg[0] == 'm' else ctx.line_to)(x + seg[1] * size, y + seg[2] * size)
            if op[1]:
                ctx.close_path()
            ctx.stroke()


def _paint_gauge_cairo(ctx: Any, node: dict[str, Any], ox: float, oy: float, pal: dict[str, str]) -> None:
    dial = node['dial']
    cx, cy, radius, stroke = ox + dial['cx'], oy + dial['cy'], dial['radius'], dial['stroke']

    def band(color: str, sweep: float) -> None:
        ctx.new_path()
        ctx.arc(cx, cy, radius, math.radians(dial['start']), math.radians(dial['start'] + sweep))
        ctx.set_source_rgb(*_hex_to_rgb(color))
        ctx.set_line_width(stroke)
        ctx.stroke()

    ctx.save()
    ctx.set_line_cap(cairo.LINE_CAP_ROUND)
    band(pal['track'], dial['sweep'])
    if dial['active'] > 0:
        band(pal.get(node['tone'], pal['accent']), dial['active'])
    if 'targetAngle' in dial:
        # A card-colored gap keeps the ink tick crisp over both the track and the active band.
        angle = math.radians(dial['targetAngle'])
        ctx.set_line_cap(cairo.LINE_CAP_BUTT)
        for color, width in ((pal['surface'], 6.0), (pal['ink'], 2.0)):
            ctx.new_path()
            for reach in (-1, 1):
                r = radius + reach * (stroke / 2 + 1.5)
                ctx.line_to(cx + r * math.cos(angle), cy + r * math.sin(angle))
            ctx.set_source_rgb(*_hex_to_rgb(color))
            ctx.set_line_width(width)
            ctx.stroke()
    _cairo_text(ctx, node['value'], cx, oy + node['valueY'], node['valueFontSize'],
                pal['ink'] if node['hasData'] else pal['secondary'], node['valueW'], bold=True, align=0.5)
    for key, size, max_w in (('unit', 11, node['valueW']), ('label', 11.5, node['frame']['w']),
                             ('sublabel', 11.5, node['frame']['w'])):
        _cairo_text(ctx, node[key], cx, oy + node[f'{key}Y'], size, pal['secondary'], max_w, align=0.5)
    ctx.restore()


def _paint_clock_face_cairo(ctx: Any, node: dict[str, Any], ox: float, oy: float, pal: dict[str, str]) -> None:
    fr = node['frame']
    x, y, w, h = ox + fr['x'], oy + fr['y'], fr['w'], fr['h']
    style = node.get('style', 'scallop')
    accent = _hex_to_rgb(pal.get(node.get('tone', 'accent'), pal['accent']))
    ink = _hex_to_rgb(pal['ink'])
    muted = _hex_to_rgb(pal['secondary'])
    ctx.save()
    if style == 'stacked':
        cx = x + w * 0.5
        mid = y + h * 0.5
        ht = str(node.get('hourText') or '12')
        mt = str(node.get('minuteText') or '00')
        dsize = max(24.0, min(52.0, h * 0.38))
        _cairo_text(ctx, ht, cx, mid - dsize * 0.44, dsize, pal['ink'], w, bold=True, align=0.5)
        _cairo_text(ctx, mt, cx, mid + dsize * 0.44, dsize, pal.get(node.get('tone', 'accent'), pal['accent']), w, bold=True, align=0.5)
        if node.get('dateLabel'):
            _cairo_text(ctx, str(node['dateLabel']), x + w - 2.0, y + 8.0, 11, pal['secondary'], w * 0.6, align=1.0)
        ctx.restore()
        return

    cx = x + w * 0.5
    cy = y + h * 0.5
    rad = max(20.0, min(w, h) * 0.46)
    if style == 'scallop':
        ctx.new_path()
        steps = 96
        for i in range(steps + 1):
            ang = (i / steps) * math.tau
            r = rad * (0.93 + 0.07 * math.cos(12.0 * ang))
            px, py = cx + r * math.cos(ang), cy + r * math.sin(ang)
            if i == 0:
                ctx.move_to(px, py)
            else:
                ctx.line_to(px, py)
        ctx.close_path()
        ctx.set_source_rgba(*accent, 0.16)
        ctx.fill_preserve()
        ctx.set_source_rgba(*accent, 0.45)
        ctx.set_line_width(1.2)
        ctx.stroke()
    else:
        ctx.new_path()
        ctx.arc(cx, cy, rad, 0.0, math.tau)
        ctx.set_source_rgb(*_hex_to_rgb(pal['surface']))
        ctx.fill_preserve()
        ctx.set_source_rgb(*_hex_to_rgb(pal['outline']))
        ctx.set_line_width(1.4)
        ctx.stroke()
        for idx in range(12):
            ang = idx * (math.tau / 12.0) - math.pi * 0.5
            r_in = rad * (0.76 if idx % 3 == 0 else 0.84)
            ctx.set_source_rgb(*(ink if idx % 3 == 0 else muted))
            ctx.set_line_width(2.0 if idx % 3 == 0 else 1.2)
            ctx.move_to(cx + r_in * math.cos(ang), cy + r_in * math.sin(ang))
            ctx.line_to(cx + rad * 0.92 * math.cos(ang), cy + rad * 0.92 * math.sin(ang))
            ctx.stroke()

    hour_val = (float(node.get('hour', 10)) % 12.0) + float(node.get('minute', 10)) / 60.0
    min_val = float(node.get('minute', 10))
    h_ang = hour_val * (math.tau / 12.0) - math.pi * 0.5
    m_ang = min_val * (math.tau / 60.0) - math.pi * 0.5
    ctx.set_line_cap(cairo.LINE_CAP_ROUND)
    ctx.set_source_rgb(*ink)
    ctx.set_line_width(max(3.0, rad * 0.11) if style == 'scallop' else max(2.2, rad * 0.07))
    ctx.move_to(cx, cy)
    ctx.line_to(cx + rad * 0.50 * math.cos(h_ang), cy + rad * 0.50 * math.sin(h_ang))
    ctx.stroke()
    ctx.set_source_rgb(*accent)
    ctx.set_line_width(max(2.4, rad * 0.08) if style == 'scallop' else max(1.8, rad * 0.05))
    ctx.move_to(cx, cy)
    ctx.line_to(cx + rad * 0.72 * math.cos(m_ang), cy + rad * 0.72 * math.sin(m_ang))
    ctx.stroke()
    sec_val = node.get('second')
    if isinstance(sec_val, (int, float)) and not isinstance(sec_val, bool):
        s_ang = float(sec_val) * (math.tau / 60.0) - math.pi * 0.5
        ctx.set_source_rgb(*accent)
        ctx.set_line_width(1.2)
        ctx.move_to(cx - rad * 0.16 * math.cos(s_ang), cy - rad * 0.16 * math.sin(s_ang))
        ctx.line_to(cx + rad * 0.80 * math.cos(s_ang), cy + rad * 0.80 * math.sin(s_ang))
        ctx.stroke()
    ctx.new_path()
    ctx.arc(cx, cy, max(3.0, rad * 0.08), 0.0, math.tau)
    ctx.set_source_rgb(*ink)
    ctx.fill()
    ctx.restore()


def _paint_calendar_grid_cairo(ctx: Any, node: dict[str, Any], ox: float, oy: float, pal: dict[str, str]) -> None:
    fr = node['frame']
    x, y, w, h = ox + fr['x'], oy + fr['y'], fr['w'], fr['h']
    ctx.save()
    _cairo_text(ctx, str(node.get('monthTitle') or ''), x, y + 8.0, 12, pal['ink'], w, bold=True)
    weekdays = node.get('weekdays') or ['Su', 'Mo', 'Tu', 'We', 'Th', 'Fr', 'Sa']
    col_w = w / 7.0
    wy = y + 24.0
    for c_idx, wd in enumerate(weekdays[:7]):
        _cairo_text(ctx, str(wd), x + (c_idx + 0.5) * col_w, wy, 10, pal['secondary'], col_w, align=0.5)
    cells = node.get('cells') or []
    row_top = y + 34.0
    row_h = max(14.0, (h - 34.0) / 6.0)
    for idx, cell in enumerate(cells[:42]):
        if not isinstance(cell, dict):
            continue
        r_idx, c_idx = divmod(idx, 7)
        cx = x + (c_idx + 0.5) * col_w
        cy = row_top + (r_idx + 0.5) * row_h
        is_today = bool(cell.get('isToday'))
        in_month = bool(cell.get('inMonth', True))
        if is_today:
            ctx.new_path()
            ctx.arc(cx, cy, min(col_w, row_h) * 0.44, 0.0, math.tau)
            ctx.set_source_rgb(*_hex_to_rgb(pal['accentFill']))
            ctx.fill()
        day_col = pal['onFill'] if is_today else (pal['ink'] if in_month else pal['secondary'])
        _cairo_text(ctx, str(cell.get('day', '')), cx, cy, 10.5, day_col, col_w, bold=is_today, align=0.5)
        if cell.get('hasEvents') and not is_today:
            ctx.new_path()
            ctx.arc(cx, cy + row_h * 0.36, 1.8, 0.0, math.tau)
            ctx.set_source_rgb(*_hex_to_rgb(pal['accent']))
            ctx.fill()
    ctx.restore()


def _paint_sparkline_cairo(ctx: Any, node: dict[str, Any], ox: float, oy: float, pal: dict[str, str]) -> None:
    fg = _hex_to_rgb(pal.get(node['tone'], pal['accent']))
    mid = oy + node['frame']['y'] + 7.5
    ctx.save()
    for key, size, color, bold, align in (
            ('label', 11.5, pal['secondary'], False, 0.0),
            ('delta', 11.5, pal.get(node['deltaTone'], pal['secondary']), False, 1.0),
            ('current', 12, pal['ink'], True, 1.0)):
        box = node[f'{key}Box']
        _cairo_text(ctx, node[key], ox + box['x'] + align * box['w'], mid, size, color, box['w'], bold=bold, align=align)

    for bar in node['bars']:
        _cairo_rounded_rect(ctx, ox + bar['x'], oy + bar['y'], bar['w'], bar['h'], 2.5)
        ctx.set_source_rgba(*fg, 1.0 if bar['latest'] else 0.48)
        ctx.fill()
    if node['style'] != 'bars':
        # Mirrors LMChartDraw: no path crosses a gap, and isolated and latest samples get a dot.
        plot, values = node['plot'], node['values']
        left, bottom = ox + plot['x'], oy + plot['y'] + plot['h']
        span = node['high'] - node['low']

        def point(idx: int) -> tuple[float, float]:
            level = max(0.0, min(1.0, (values[idx] - node['low']) / span))
            across = idx / (len(values) - 1) if len(values) > 1 else 1.0
            return left + across * plot['w'], bottom - level * plot['h']

        ctx.set_line_width(1.75)
        ctx.set_line_join(cairo.LINE_JOIN_ROUND)
        segment: list[tuple[float, float]] = []
        for idx in range(len(values) + 1):
            if idx < len(values) and values[idx] is not None:
                segment.append(point(idx))
                continue
            if not segment:
                continue
            (first_x, _), (last_x, last_y) = segment[0], segment[-1]
            ctx.new_path()
            for px, py in segment:
                ctx.line_to(px, py)
            if node['style'] == 'area' and len(segment) > 1:
                outline = ctx.copy_path()
                ctx.line_to(last_x, bottom)
                ctx.line_to(first_x, bottom)
                ctx.close_path()
                ctx.set_source_rgba(*fg, 0.14)
                ctx.fill()
                ctx.append_path(outline)
            ctx.set_source_rgb(*fg)
            ctx.stroke()
            if len(segment) == 1 or idx == len(values):
                ctx.arc(last_x, last_y, 2.0, 0, 2 * math.pi)
                ctx.fill()
            segment = []
    ctx.restore()


def _paint_resolved_tree_cairo(ctx: Any, node: dict[str, Any], ox: float, oy: float, pal: dict[str, str]) -> None:
    ntype = node.get('type')
    fr = node.get('frame') or {'x': 0, 'y': 0, 'w': 0, 'h': 0}
    x = ox + float(fr['x'])
    y = oy + float(fr['y'])
    w = float(fr['w'])
    h = float(fr['h'])

    if ntype in ('column', 'row', 'grid', 'stack', 'carousel'):
        for c in node.get('children', []):
            _paint_resolved_tree_cairo(ctx, c, ox, oy, pal)
        return
    if ntype == 'spacer':
        return

    if ntype == 'image':
        if w <= 0 or h <= 0:
            return
        ctx.save()
        _cairo_rounded_rect(ctx, x, y, w, h, node['radius'])
        ctx.clip()
        ctx.set_source_rgb(*_hex_to_rgb(pal['surface']))
        ctx.paint()
        path = _local_image(node.get('path'))
        art = None
        if path and Path(path).suffix.lower() == '.png':
            try:
                with open(path, 'rb') as image_file:
                    header = image_file.read(24)
                    if len(header) == 24 and header.startswith(b'\x89PNG\r\n\x1a\n'):
                        sw, sh = struct.unpack('>II', header[16:24])
                        if 0 < sw <= 4096 and 0 < sh <= 4096:
                            image_file.seek(0)
                            art = cairo.ImageSurface.create_from_png(image_file)
            except (OSError, cairo.Error):
                pass
        if art is not None:
            scale = max(w / art.get_width(), h / art.get_height())
            ctx.translate(x + (w - art.get_width() * scale) / 2, y + (h - art.get_height() * scale) / 2)
            ctx.scale(scale, scale)
            ctx.set_source_surface(art)
            ctx.paint()
        else:
            tile = _mix_srgb_hex(pal['surface'], pal['accent'], 0.09)
            accent = _ensure_contrast_hex(pal['accent'], tile, 4.5, _rel_luminance(_hex_to_rgb(tile)) < 0.5)
            ctx.set_source_rgb(*_hex_to_rgb(tile))
            ctx.paint()
            ctx.set_source_rgb(*_hex_to_rgb(accent))
            ctx.translate(x + w / 2, y + h / 2)
            scale = min(w, h) / 48
            ctx.scale(scale, scale)
            ctx.set_line_width(1.6)
            ctx.set_line_join(cairo.LINE_JOIN_ROUND)
            ctx.set_line_cap(cairo.LINE_CAP_ROUND)
            icon = node.get('fallbackIcon')
            if icon == 'music':
                ctx.move_to(-4, 6)
                ctx.line_to(-4, -7)
                ctx.line_to(8, -10)
                ctx.line_to(8, 3)
                ctx.stroke()
                for cx, cy in ((-7, 7), (5, 4)):
                    ctx.new_sub_path()
                    ctx.arc(cx, cy, 3.3, 0, 2 * math.pi)
                ctx.fill()
            else:
                _cairo_rounded_rect(ctx, -10, -8, 20, 16, 2.5)
                ctx.stroke()
                ctx.arc(4, -3, 1.5, 0, 2 * math.pi)
                ctx.fill()
                ctx.move_to(-9, 6)
                ctx.line_to(-3, 0)
                ctx.line_to(2, 5)
                ctx.line_to(6, 2)
                ctx.line_to(9, 6)
                ctx.stroke()
        ctx.restore()
        return

    tone = node.get('tone', 'ink')
    fg = _hex_to_rgb(pal.get(tone, pal['ink']))

    if ntype in ('text', 'number', 'countdown'):
        ctx.save()
        bold = int(node.get('weight', 400)) >= 600
        fsize = float(node.get('fontSize', 14))
        ctx.select_font_face(optical_family(fsize), cairo.FONT_SLANT_NORMAL, cairo.FONT_WEIGHT_BOLD if bold else cairo.FONT_WEIGHT_NORMAL)
        ctx.set_font_size(fsize)
        ctx.set_source_rgb(*fg)
        txt = str(node.get('text') or '')
        tx = x + 18 if node.get('icon') else x
        tw = max(16.0, w - (18.0 if node.get('icon') else 0.0))
        if node.get('icon'):
            ctx.arc(x + 7, y + min(h * 0.5, 10), 4.5, 0, 2 * math.pi)
            ctx.set_source_rgb(*_hex_to_rgb(pal['accent']))
            ctx.fill()
            ctx.set_source_rgb(*fg)
        max_lines = max(1, int(node.get('maxLines', 1)))
        if max_lines > 1 and '\n' in txt:
            lh = float(node.get('lineHeight', fsize + 5))
            for li, line in enumerate(txt.split('\n')[:max_lines]):
                ctx.move_to(tx, y + fsize + li * lh)
                ctx.show_text(line)
        elif max_lines > 1 and ctx.text_extents(txt).width > tw:
            words = txt.split()
            lines_out: list[str] = []
            cur = ''
            for wd in words:
                cand = f'{cur} {wd}'.strip()
                if cur and ctx.text_extents(cand).width > tw and len(lines_out) + 1 < max_lines:
                    lines_out.append(cur)
                    cur = wd
                else:
                    cur = cand
            if cur:
                lines_out.append(cur)
            lh = float(node.get('lineHeight', fsize + 5))
            for li, ln in enumerate(lines_out[:max_lines]):
                ctx.move_to(tx, y + fsize + li * lh)
                ctx.show_text(ln)
        else:
            ctx.move_to(tx, y + fsize)
            ctx.show_text(txt)
            if node.get('meridiem'):
                ctx.set_font_size(node['meridiemSize'])
                ctx.rel_move_to(node['meridiemGap'], 0)
                ctx.show_text(node['meridiem'])
        if ntype == 'countdown' and node.get('label'):
            ctx.set_font_size(11)
            ctx.set_source_rgb(*_hex_to_rgb(pal['secondary']))
            ctx.move_to(x, y + fsize + 14)
            ctx.show_text(str(node['label']))
        ctx.restore()
    elif ntype == 'symbol':
        ctx.save()
        ctx.set_source_rgb(*fg)
        size = min(w, h, float(node.get('size', 20)))
        if node.get('glyph'):
            _paint_glyph_cairo(ctx, node['glyph'], x, y, size)
        else:
            ctx.new_path()
            ctx.arc(x + w * 0.5, y + h * 0.5, max(4.0, min(w, h) * 0.35), 0, 2 * math.pi)
            ctx.set_line_width(1.75)
            ctx.stroke()
        ctx.restore()
    elif ntype == 'progress':
        ctx.save()
        frac = float(node.get('fraction', 0.0))
        if node.get('style') == 'circular':
            cx, cy = x + w * 0.5, y + h * 0.5
            rad = min(w, h) * 0.38
            ctx.set_line_width(3.5)
            ctx.set_source_rgb(*_hex_to_rgb(pal['track']))
            ctx.arc(cx, cy, rad, 0, 2 * math.pi)
            ctx.stroke()
            ctx.set_source_rgb(*fg)
            ctx.arc(cx, cy, rad, -math.pi / 2, -math.pi / 2 + 2 * math.pi * frac)
            ctx.stroke()
        else:
            ty = y + (16 if node.get('label') else 4)
            if node.get('label'):
                ctx.select_font_face(DEFAULT_FONT_FAMILY, cairo.FONT_SLANT_NORMAL, cairo.FONT_WEIGHT_NORMAL)
                ctx.set_font_size(11)
                ctx.set_source_rgb(*_hex_to_rgb(pal['secondary']))
                ctx.move_to(x, y + 11)
                ctx.show_text(f"{node['label']} · {node.get('percentText', '')}")
            _cairo_rounded_rect(ctx, x, ty, w, 6, 3)
            ctx.set_source_rgb(*_hex_to_rgb(pal['track']))
            ctx.fill()
            if frac > 0:
                _cairo_rounded_rect(ctx, x, ty, max(6.0, w * frac), 6, 3)
                ctx.set_source_rgb(*fg)
                ctx.fill()
        ctx.restore()
    elif ntype == 'gauge':
        _paint_gauge_cairo(ctx, node, ox, oy, pal)
    elif ntype == 'sparkline':
        _paint_sparkline_cairo(ctx, node, ox, oy, pal)
    elif ntype == 'clockFace':
        _paint_clock_face_cairo(ctx, node, ox, oy, pal)
    elif ntype == 'calendarGrid':
        _paint_calendar_grid_cairo(ctx, node, ox, oy, pal)
    elif ntype == 'list':
        ctx.save()
        rows = node.get('rows') or []
        ctx.select_font_face(DEFAULT_FONT_FAMILY, cairo.FONT_SLANT_NORMAL, cairo.FONT_WEIGHT_NORMAL)
        ctx.set_font_size(12.5)
        if not rows:
            ctx.set_source_rgb(*_hex_to_rgb(pal['secondary']))
            ctx.move_to(x, y + 15)
            ctx.show_text(str(node.get('emptyText') or 'Nothing yet'))
        else:
            ry = y
            for row in rows:
                tx = x
                if row.get('glyph'):
                    ctx.set_source_rgb(*_hex_to_rgb(pal['accent']))
                    _paint_glyph_cairo(ctx, row['glyph'], x, ry + 3, 16.0)
                    tx += LIST_ICON_SLOT
                ctx.set_source_rgb(*_hex_to_rgb(pal['ink']))
                ctx.move_to(tx, ry + 16)
                ctx.show_text(str(row.get('title') or ''))
                if row.get('detail'):
                    ctx.set_source_rgb(*_hex_to_rgb(pal['secondary']))
                    ctx.move_to(x + max(40.0, w - 58.0), ry + 16)
                    ctx.show_text(str(row['detail']))
                ry += 30
        ctx.restore()
    elif ntype == 'button':
        ctx.save()
        _cairo_rounded_rect(ctx, x, y, w, h, 8)
        bstyle = node.get('style', 'tonal')
        if bstyle == 'primary':
            ctx.set_source_rgb(*_hex_to_rgb(pal['accentFill']))
            ctx.fill()
            txt_rgb = _hex_to_rgb(pal['onFill'])
        else:
            ctx.set_source_rgba(*_hex_to_rgb(pal['accent']), 0.14 if bstyle == 'tonal' else 0.0)
            ctx.fill_preserve()
            ctx.set_source_rgb(*_hex_to_rgb(pal['outline'] if bstyle == 'outlined' else pal['rule']))
            ctx.set_line_width(1.0)
            ctx.stroke()
            txt_rgb = _hex_to_rgb(pal['ink'])
        ctx.select_font_face(DEFAULT_FONT_FAMILY, cairo.FONT_SLANT_NORMAL,
                             cairo.FONT_WEIGHT_BOLD if bstyle == 'primary' else cairo.FONT_WEIGHT_NORMAL)
        ctx.set_font_size(BUTTON_FONT_SIZE)
        ctx.set_source_rgb(*txt_rgb)
        label = str(node.get('label') or '')
        ext = ctx.text_extents(label)
        ctx.move_to(x + (w - ext.width) / 2 - ext.x_bearing, y + h * 0.5 + 4)
        ctx.show_text(label)
        ctx.restore()
    elif ntype in ('switch', 'toggle'):
        ctx.save()
        ctx.select_font_face(DEFAULT_FONT_FAMILY, cairo.FONT_SLANT_NORMAL, cairo.FONT_WEIGHT_NORMAL)
        ctx.set_font_size(12.5)
        ctx.set_source_rgb(*_hex_to_rgb(pal['ink']))
        checked = bool(node.get('checked'))
        if ntype == 'toggle' and node.get('style') == 'pill':
            _cairo_rounded_rect(ctx, x, y, w, h, h * 0.5)
            ctx.set_source_rgba(*_hex_to_rgb(pal['accent']), 0.16 if checked else 0.04)
            ctx.fill_preserve()
            ctx.set_source_rgb(*_hex_to_rgb(pal['accent'] if checked else pal['outline']))
            ctx.set_line_width(1.0)
            ctx.stroke()
            ctx.set_source_rgb(*_hex_to_rgb(pal['accent'] if checked else pal['ink']))
            ctx.move_to(x + 12, y + h * 0.5 + 4)
            ctx.show_text(str(node.get('label') or ''))
        else:
            label_y = y + (15 if node.get('detail') else h * 0.5 + 4)
            ctx.move_to(x, label_y)
            ctx.show_text(str(node.get('label') or ''))
            if node.get('detail'):
                ctx.set_font_size(10.5)
                ctx.set_source_rgb(*_hex_to_rgb(pal['secondary']))
                ctx.move_to(x, label_y + 13)
                ctx.show_text(str(node['detail']))
            tx = x + w - 38
            ty = y + (h - 22) * 0.5
            _cairo_rounded_rect(ctx, tx, ty, 38, 22, 11)
            ctx.set_source_rgb(*_hex_to_rgb(pal['accentFill'] if checked else pal['outline']))
            ctx.fill()
            ctx.arc(tx + (27 if checked else 11), ty + 11, 8 if checked else 6, 0, 2 * math.pi)
            ctx.set_source_rgb(1, 1, 1)
            ctx.fill()
        ctx.restore()
    elif ntype == 'textInput':
        ctx.save()
        fw = float(node.get('fieldW') or w)
        _cairo_rounded_rect(ctx, x, y, fw, h, 8)
        ctx.set_source_rgb(*_hex_to_rgb(pal['window']))
        ctx.fill_preserve()
        ctx.set_source_rgb(*_hex_to_rgb(pal['outline']))
        ctx.set_line_width(1.0)
        ctx.stroke()
        val = str(node.get('value') or '')
        shown = val if val else str(node.get('placeholder') or '')
        ctx.select_font_face(DEFAULT_FONT_FAMILY, cairo.FONT_SLANT_NORMAL, cairo.FONT_WEIGHT_NORMAL)
        ctx.set_font_size(12.5)
        ctx.set_source_rgb(*_hex_to_rgb(pal['ink'] if val else pal['secondary']))
        ctx.move_to(x + 10, y + h * 0.5 + 4)
        ctx.show_text(shown)
        sub_lbl = str(node.get('submitLabel') or '')
        sub_w = float(node.get('submitW') or 0.0)
        if sub_lbl and sub_w > 0:
            sx = x + fw + 6.0
            _cairo_rounded_rect(ctx, sx, y, sub_w, h, 8)
            ctx.set_source_rgb(*_hex_to_rgb(pal['accentFill']))
            ctx.fill()
            ctx.set_source_rgb(*_hex_to_rgb(pal['onFill']))
            ext = ctx.text_extents(sub_lbl)
            ctx.move_to(sx + (sub_w - ext.width) / 2 - ext.x_bearing, y + h * 0.5 + 4)
            ctx.show_text(sub_lbl)
        ctx.restore()
    elif ntype == 'dropTarget':
        ctx.save()
        _cairo_rounded_rect(ctx, x, y, w, h, 8)
        ctx.set_source_rgba(*_hex_to_rgb(pal['accent']), 0.08)
        ctx.fill_preserve()
        ctx.set_dash([4.0, 3.0])
        ctx.set_source_rgb(*_hex_to_rgb(pal['outline']))
        ctx.set_line_width(1.0)
        ctx.stroke()
        ctx.set_dash([])
        ctx.select_font_face(DEFAULT_FONT_FAMILY, cairo.FONT_SLANT_NORMAL, cairo.FONT_WEIGHT_NORMAL)
        ctx.set_font_size(12)
        ctx.set_source_rgb(*_hex_to_rgb(pal['secondary']))
        ctx.move_to(x + 12, y + h * 0.5 + 4)
        ctx.show_text(str(node.get('label') or ''))
        ctx.restore()


def _paint_aperture_rim_cairo(
    ctx: Any,
    cx: float,
    cy: float,
    w: float,
    h: float,
    *,
    dark: bool,
) -> None:
    """Paint Variant B Milled Wallpaper Aperture overlay inset shadow + 1px bottom-lip catchlight."""
    ctx.save()
    _cairo_rounded_rect(ctx, cx, cy, w, h, 12.0)
    ctx.clip()
    sr, sg, sb = (0.004, 0.012, 0.039) if dark else (0.020, 0.043, 0.110)
    base_alpha = 0.082 if dark else 0.046
    ctx.set_fill_rule(cairo.FILL_RULE_EVEN_ODD)
    for k in range(10):
        t = (k + 1.0) / 10.0
        r_top = 0.9 + 13.6 * (t * t)
        r_side = 0.4 + 4.4 * (t * t)
        r_bot = 0.35 + 1.45 * (t * t)
        ctx.new_path()
        ctx.rectangle(cx - 28.0, cy - 28.0, w + 56.0, h + 56.0)
        _cairo_rounded_rect(
            ctx,
            cx + r_side,
            cy + r_top,
            max(4.0, w - 2.0 * r_side),
            max(4.0, h - r_top - r_bot),
            max(3.0, 12.0 - r_side * 0.55),
        )
        wgt = 1.45 if k < 2 else (1.15 - 0.55 * t)
        ctx.set_source_rgba(sr, sg, sb, base_alpha * wgt)
        ctx.fill()
    ctx.restore()

    # Upper cut-edge dark bevel
    ctx.save()
    ctx.rectangle(cx - 2.0, cy - 2.0, w + 4.0, h * 0.5 + 2.0)
    ctx.clip()
    _cairo_rounded_rect(ctx, cx, cy, w, h, 12.0)
    ctx.set_source_rgba(sr, sg, sb, 0.72 if dark else 0.36)
    ctx.set_line_width(1.0)
    ctx.stroke()
    ctx.restore()

    # Lower 1px bottom-lip grazing catchlight
    ctx.save()
    ctx.rectangle(cx - 2.0, cy + h * 0.5, w + 4.0, h * 0.5 + 4.0)
    ctx.clip()
    _cairo_rounded_rect(ctx, cx, cy + 0.9, w, h, 12.0)
    if dark:
        ctx.set_source_rgba(0.86, 0.92, 1.0, 0.30)
    else:
        ctx.set_source_rgba(1.0, 1.0, 1.0, 0.52)
    ctx.set_line_width(1.0)
    ctx.stroke()
    ctx.restore()


def render_contact_sheet(
    bundle: dict[str, Any],
    cells: list[dict[str, Any]],
    dest_path: Path,
    *,
    accent_seed: str = DEFAULT_ACCENT,
) -> None:
    """Render all 16 matrix cells (4 rows × 4 columns: small, medium, large, wide) to PNG."""
    if cairo is None:
        return
    sheet_w = 1560
    row_h = 410
    sheet_h = 56 + 4 * row_h
    surface = cairo.ImageSurface(cairo.FORMAT_RGB24, sheet_w, sheet_h)
    ctx = cairo.Context(surface)
    ctx.set_source_rgb(0.94, 0.95, 0.98)
    ctx.paint()

    ctx.select_font_face(DEFAULT_FONT_FAMILY, cairo.FONT_SLANT_NORMAL, cairo.FONT_WEIGHT_BOLD)
    ctx.set_font_size(15)
    ctx.set_source_rgb(0.12, 0.17, 0.26)
    ctx.move_to(24, 34)
    ctx.show_text(f"LumenStep 16-Cell Widget Verification — {bundle.get('name', 'Widget')}")

    col_x = {'small': 24, 'medium': 216, 'large': 600, 'wide': 984}
    for idx, cell in enumerate(cells):
        row = idx // 4
        sz = cell['size']
        cx = col_x.get(sz, 24)
        cy = 56 + row * row_h + 22
        pal = _palette_colors(cell['scheme'], accent_seed=accent_seed)

        ctx.select_font_face(DEFAULT_FONT_FAMILY, cairo.FONT_SLANT_NORMAL, cairo.FONT_WEIGHT_NORMAL)
        ctx.set_font_size(11)
        status = 'PASS' if cell['passed'] else 'FAIL'
        ctx.set_source_rgb(0.08, 0.42, 0.26) if cell['passed'] else ctx.set_source_rgb(0.68, 0.12, 0.22)
        ctx.move_to(cx, cy - 6)
        ctx.show_text(f"{cell['cell']} ({cell['scale']}x) · {status}")

        w, h = float(cell['width']), float(cell['height'])
        dark_cell = cell['scheme'] == 'dark'
        _cairo_rounded_rect(ctx, cx, cy, w, h, 12)
        ctx.set_source_rgb(*_hex_to_rgb(pal['surface']))
        ctx.fill()

        _paint_resolved_tree_cairo(ctx, cell['tree'], cx, cy, pal)
        _paint_aperture_rim_cairo(ctx, cx, cy, w, h, dark=dark_cell)

    dest_path.parent.mkdir(parents=True, exist_ok=True)
    surface.write_to_png(str(dest_path))


# ============================================================================
# Hermetic One-Shot Bubblewrap (`bwrap`) Python 3 Runner
# ============================================================================

def _check_widget_url(url: Any, allowed_hosts: list[str]) -> None:
    if not isinstance(url, str) or any(ch.isspace() or ord(ch) < 32 for ch in url):
        raise ValueError('Expected an HTTPS URL without whitespace or control characters.')
    try:
        parsed = urlparse(url)
        host = parsed.hostname or ''
        parsed.port  # Validate a supplied port even during manifest validation.
    except ValueError as exc:
        raise ValueError('Invalid widget URL.') from exc
    if parsed.username is not None or parsed.password is not None:
        raise ValueError('Credentials in widget URLs are blocked.')
    loopback = host in ('127.0.0.1', 'localhost')
    test_loopback = loopback and os.environ.get('LUMEN_WIDGETS_ALLOW_LOOPBACK_HTTP') == '1'
    if parsed.scheme != 'https' and not (parsed.scheme == 'http' and test_loopback):
        raise ValueError('Only https:// URLs are permitted.')
    if not host or '{' in parsed.netloc or '}' in parsed.netloc:
        raise ValueError('Widget URLs must declare a fixed hostname and port.')
    if host not in {h.strip().lower() for h in allowed_hosts}:
        raise ValueError(f'Host {host!r} is not in declared grants.hosts.')
    if test_loopback:
        return
    if loopback or host == 'localhost.localdomain' or host.endswith('.local'):
        raise ValueError(f'Loopback/local host {host!r} is blocked.')
    try:
        ip = ipaddress.ip_address(host)
    except ValueError:
        return
    if not ip.is_global:
        raise ValueError(f'Private IP {host!r} is blocked.')


_TEMPLATE_FIELD = re.compile(r'\{\$?((?:settings|state|place|secret)\.[A-Za-z0-9_.-]+)\}')
SOURCE_PASSES = 3   # a script may save a value that a later address needs, such as a station it looked up
SECRET_SETTINGS_MAX = 4
_SETTING_ID = re.compile(r'[A-Za-z][A-Za-z0-9_-]{0,39}')
_HEADER_NAME = re.compile(r'[A-Za-z][A-Za-z0-9-]{0,39}')
HEADER_VALUE_MAX = 600
# Headers the desktop sets itself, or that would change where a request goes or what it carries.
FORBIDDEN_HEADERS = frozenset({
    'host', 'cookie', 'content-length', 'content-type', 'transfer-encoding', 'connection', 'upgrade', 'user-agent',
    'referer', 'origin', 'proxy-authorization', 'if-none-match', 'if-modified-since', 'accept-encoding', 'te',
})


@dataclass
class SourceInputs:
    """What the broker may put into a widget's requests besides its settings and saved state."""
    place: dict[str, Any] | None = None                       # My place, only for a widget granted it
    secrets: dict[str, str] = field(default_factory=dict)     # setting id to key; never handed to the script
    problem: str = ''                                         # why a key could not be read, for the card


def _check_secret_setting(bundle: dict[str, Any], key: str, spec: dict[str, Any], hosts: list[str],
                          errors: list[dict[str, str]]) -> None:
    path = f'settings.{key}'
    if not _SETTING_ID.fullmatch(key):
        errors.append({'path': path, 'error': 'A key setting needs a simple id.',
                       'fix': 'Use letters, digits, "_" or "-", starting with a letter, such as "api_key".'})
    if not isinstance(spec.get('label'), str) or not spec['label'].strip():
        errors.append({'path': f'{path}.label', 'error': 'A key setting needs a label the owner will recognize.',
                       'fix': 'Add "label": "API key".'})
    if 'default' in spec:
        errors.append({'path': f'{path}.default', 'error': 'A key is never written into a widget.',
                       'fix': 'Remove "default". The owner types the key on the back of the card.'})
    if len(secret_settings(bundle)) > SECRET_SETTINGS_MAX:
        errors.append({'path': 'settings', 'error': f'A widget may ask for at most {SECRET_SETTINGS_MAX} keys.',
                       'fix': 'Ask only for the keys its data source needs.'})
    if not _secret_host(bundle, key):
        errors.append({'path': f'{path}.host', 'error': 'A key is sent to exactly one host, named here.',
                       'fix': f'Set "host" to one of grants.hosts {hosts}.'})


def _check_template_fields(bundle: dict[str, Any], template: str, host: str, path: str,
                           errors: list[dict[str, str]], *, header: bool = False) -> None:
    """Refuse an address or header that would carry the owner's place or a key somewhere they did not approve."""
    for name in _TEMPLATE_FIELD.findall(template):
        kind, _, key = name.partition('.')
        if kind == 'place':
            if header or key not in my_place.FIELDS:
                errors.append({'path': path, 'error': f'{{{name}}} is not a place field an address may use.',
                               'fix': f'Use one of {", ".join("{place." + f + "}" for f in my_place.FIELDS)}.'})
            elif not uses_place(bundle):
                errors.append({'path': path, 'error': 'This address uses the owner\'s place without asking for it.',
                               'fix': 'Add "place": true to grants for the owner to review.'})
        elif kind == 'secret':
            if key not in secret_settings(bundle):
                errors.append({'path': path, 'error': f'{{{name}}} names no key setting.',
                               'fix': f'Declare "{key}" in settings with "type": "secret".'})
            elif _secret_host(bundle, key) != host:
                errors.append({'path': path, 'error': f'The key "{key}" may only be sent to its own host.',
                               'fix': f'Use it only in requests to {_secret_host(bundle, key) or "its host"}.'})
        elif kind == 'state' and header:
            errors.append({'path': path, 'error': 'A header cannot use saved state.',
                           'fix': 'Use {settings.key} or {secret.key}.'})


def _check_request_headers(bundle: dict[str, Any], headers: Any, hosts: list[str],
                           errors: list[dict[str, str]]) -> None:
    if headers is None:
        return
    if not isinstance(headers, dict) or not all(isinstance(fields, dict) for fields in headers.values()):
        errors.append({'path': 'source.headers', 'error': 'headers maps a host to its request headers.',
                       'fix': 'Use {"api.example.org": {"Authorization": "Bearer {secret.api_key}"}}.'})
        return
    for host, fields in headers.items():
        path = f'source.headers.{host}'
        if str(host).strip().lower() not in hosts:
            errors.append({'path': path, 'error': f'Host {host!r} is not in declared grants.hosts.',
                           'fix': f'Use one of {hosts}.'})
            continue
        for name, value in fields.items():
            if not isinstance(name, str) or not _HEADER_NAME.fullmatch(name) or name.lower() in FORBIDDEN_HEADERS:
                errors.append({'path': f'{path}.{name}', 'error': f'A widget may not set the {name!r} header.',
                               'fix': 'Use a header such as Authorization, Accept or X-Api-Key.'})
            elif (not isinstance(value, str) or len(value) > HEADER_VALUE_MAX
                  or any(ord(ch) < 32 or ord(ch) == 127 for ch in value)):
                errors.append({'path': f'{path}.{name}', 'error': 'A header value is one short line of text.',
                               'fix': f'Keep it under {HEADER_VALUE_MAX} characters, without line breaks.'})
            else:
                _check_template_fields(bundle, value, str(host).strip().lower(), f'{path}.{name}', errors,
                                       header=True)


class _WidgetRedirectHandler(HTTPRedirectHandler):
    def __init__(self, allowed_hosts: list[str], add_validators: Callable[[Request], None]) -> None:
        self.allowed_hosts = allowed_hosts
        self.add_validators = add_validators

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        try:
            _check_widget_url(newurl, self.allowed_hosts)
        except ValueError as exc:
            fp.close()
            raise ValueError(f'Widget redirect blocked: {exc}') from exc
        redirected = super().redirect_request(req, fp, code, msg, headers, newurl)
        if redirected is not None:
            self.add_validators(redirected)
        return redirected


HTTP_FIXTURE_ENV = 'LUMEN_WIDGET_HTTP_TEST'   # a test session names a JSON file of {host: answer}


def _canned_answer(url: str) -> str | None:
    """A test session answers approved hosts from a file. Nothing is fetched and other hosts are unreachable."""
    path = os.environ.get(HTTP_FIXTURE_ENV)
    if not path:
        return None
    try:
        answers = json.loads(Path(path).read_text(encoding='utf-8'))
    except (OSError, ValueError):
        answers = {}
    answer = answers.get(urlparse(url).hostname) if isinstance(answers, dict) else None
    if answer is None:
        raise URLError('This test session has no answer for the host.')
    return answer if isinstance(answer, str) else json.dumps(answer)


class WidgetHttpFetcher:
    """Read declared widget URLs outside the provider sandbox."""

    def __init__(self) -> None:
        self._cache: dict[str, tuple[bytes, str | None, str | None]] = {}

    def _add_validators(self, request: Request) -> None:
        cached = self._cache.get(request.full_url)
        if cached:
            _, etag, modified = cached
            # A redirect gets its own validators for the approved destination URL.
            if etag:
                request.add_unredirected_header('If-None-Match', etag)
            if modified:
                request.add_unredirected_header('If-Modified-Since', modified)

    def fetch(self, url: str, allowed_hosts: list[str], *, headers: dict[str, str] | None = None,
              pinned: bool = False) -> str:
        """GET one approved address. `pinned` keeps a request that carries a key on the host it was sent to."""
        _check_widget_url(url, allowed_hosts)
        canned = _canned_answer(url)
        if canned is not None:
            return canned
        request = Request(url, method='GET', headers={**(headers or {}), 'User-Agent': 'LumenStep-Widgets/1.0'})
        self._add_validators(request)
        follow = [urlparse(url).hostname or ''] if pinned else allowed_hosts
        opener = build_opener(_WidgetRedirectHandler(follow, self._add_validators))
        try:
            with opener.open(request, timeout=4.0) as response:
                # The timeout is for each read. A server that sends a byte at a time
                # must not hold up every other widget.
                body, deadline = b'', time.monotonic() + 10
                while len(body) <= 262144 and (part := response.read1(65536)):
                    body += part
                    if time.monotonic() > deadline:
                        raise TimeoutError('The server took too long to answer.')
                if len(body) > 262144:
                    raise ValueError('Response exceeded 256 KiB cap.')
                final_url = response.geturl()
                etag = response.headers.get('ETag')
                modified = response.headers.get('Last-Modified')
        except HTTPError as exc:
            with exc:
                cached = self._cache.get(exc.geturl())
                if exc.code == 304 and cached is not None:
                    return cached[0].decode('utf-8', errors='replace')
                raise
        if len(self._cache) >= 16 and final_url not in self._cache:
            self._cache.pop(next(iter(self._cache)), None)
        self._cache[final_url] = (body, etag, modified)
        return body.decode('utf-8', errors='replace')


def _fill_template(template: str, settings: dict[str, Any], state: dict[str, Any] | None,
                   inputs: SourceInputs | None, *, encode: bool) -> str | None:
    """Fill `{settings.key}`, `{state.key}`, `{place.field}` and `{secret.key}`.

    None while something it needs is missing: a value not saved yet, no place set, or a key not entered.
    """
    place = inputs.place if inputs else None
    context = {'settings': settings, 'state': state or {}, 'place': place or {},
               'secret': inputs.secrets if inputs else {}}
    missing = False

    def replace(match: re.Match[str]) -> str:
        nonlocal missing
        kind = match.group(1).partition('.')[0]
        value = _lookup_dotted(match.group(1), context)
        if (kind in ('state', 'secret') and value in (None, '')) or (kind == 'place' and place is None):
            missing = True
        text = '' if value is None else str(value)
        return quote(text, safe='') if encode else text

    filled = _TEMPLATE_FIELD.sub(replace, template)
    return None if missing else filled


def _resolve_widget_url(template: str, settings: dict[str, Any], state: dict[str, Any] | None = None,
                        inputs: SourceInputs | None = None) -> str | None:
    """The address to read, with every value percent-encoded. None while a value it needs is missing."""
    return _fill_template(template, settings, state, inputs, encode=True)


def _request_headers(bundle: dict[str, Any], host: str, settings: dict[str, Any],
                     inputs: SourceInputs | None) -> tuple[dict[str, str] | None, bool]:
    """The declared headers for one host and whether any carries a key. None while a key is missing."""
    source = bundle.get('source') if isinstance(bundle.get('source'), dict) else {}
    declared = source.get('headers') if isinstance(source.get('headers'), dict) else {}
    fields = next((value for name, value in declared.items()
                   if str(name).strip().lower() == host and isinstance(value, dict)), {})
    headers: dict[str, str] = {}
    for name, template in fields.items():
        value = _fill_template(str(template), settings, None, inputs, encode=False)
        if value is None:
            return None, True
        headers[str(name)] = value
    return headers, any('{secret.' in str(template) for template in fields.values())


def missing_inputs(bundle: dict[str, Any], inputs: SourceInputs | None) -> str:
    """What the owner must supply before this widget can read its data, as one sentence for the card. '' if nothing."""
    inputs = inputs or SourceInputs()
    if inputs.problem:
        return inputs.problem
    for key, spec in secret_settings(bundle).items():
        if not inputs.secrets.get(key):
            return f"Flip this card and add your {str(spec.get('label') or 'key').strip()}."
    if uses_place(bundle) and inputs.place is None:
        return f'Set My place in {my_place.SETTINGS_PATH} to use this widget.'
    return ''


class WidgetFetchError(Exception):
    """A declared address could not be read. `offline` means the network, not the widget, is at fault."""

    def __init__(self, message: str, *, offline: bool) -> None:
        super().__init__(message)
        self.offline = offline


def _fetch_declared(bundle: dict[str, Any], settings: dict[str, Any], state: dict[str, Any],
                    fetcher: WidgetHttpFetcher, inputs: SourceInputs | None = None) -> tuple[dict[str, str], list[str]]:
    """Read every declared address that can be formed now. Returns the script's cache and the resolved URLs.

    The script finds each answer under the address as written in `source.urls`. An address that carries a
    key is never passed on in its filled form, so the key cannot reach the sandbox, its state or the card.
    """
    hosts = WidgetBroker._declared_hosts(bundle)
    source = bundle.get('source') if isinstance(bundle.get('source'), dict) else {}
    cache: dict[str, str] = {}
    fetched: dict[str, str] = {}
    resolved: list[str] = []
    for template in (source.get('urls') or []) if hosts else ():
        url = _resolve_widget_url(template, settings, state, inputs)
        if url is None:
            continue
        host = urlparse(url).hostname or ''
        headers, keyed = _request_headers(bundle, host, settings, inputs)
        if headers is None:
            continue
        keyed = keyed or '{secret.' in template
        try:
            if url not in fetched:
                fetched[url] = (fetcher.fetch(url, hosts, headers=headers, pinned=True) if keyed
                                else fetcher.fetch(url, hosts) if not headers
                                else fetcher.fetch(url, hosts, headers=headers))
        except (URLError, OSError, ValueError, HTTPException) as exc:
            offline = not isinstance(exc, (HTTPError, ValueError))
            host = host or 'the data source'
            if keyed and isinstance(exc, HTTPError) and exc.code in (401, 403):
                detail = f'did not accept the key (HTTP {exc.code}). Check it on the back of the card.'
                raise WidgetFetchError(f'{host} {detail}', offline=False) from exc
            # An error from a request that carries a key is described, never quoted: it may repeat the address.
            detail = str(exc) if not keyed else f'HTTP {exc.code}' if isinstance(exc, HTTPError) else 'no answer'
            raise WidgetFetchError(f'{host}: {detail}'[:220], offline=offline) from exc
        cache[template] = fetched[url]
        if '{secret.' not in template:
            cache[url] = fetched[url]
        resolved.append(url)
    return cache, resolved


def run_scripted_source(
    bundle: dict[str, Any],
    script_path: Path,
    settings: dict[str, Any],
    state: dict[str, Any],
    fetcher: WidgetHttpFetcher,
    *,
    payload: dict[str, Any] | None = None,
    inputs: SourceInputs | None = None,
) -> tuple[dict[str, Any] | None, dict[str, Any]]:
    """Fetch a scripted widget's addresses and run it in the sandbox. Returns its data and saved state.

    The script runs again, at most `SOURCE_PASSES` times, when what it saved changes the addresses to read.
    It is given My place when `inputs` carries one, and never a key.
    Raises `WidgetFetchError` when an address fails and whatever `run_python_provider` raises for the script.
    """
    hosts = WidgetBroker._declared_hosts(bundle)
    payload = {'settings': settings, 'hosts': hosts, 'now_iso': datetime.now().astimezone().isoformat(),
               'time_format': clock_format.effective_clock_format(),
               'place': dict(inputs.place) if inputs and inputs.place else None, **(payload or {})}
    data: dict[str, Any] | None = None
    for _ in range(SOURCE_PASSES):
        cache, resolved = _fetch_declared(bundle, settings, state, fetcher, inputs)
        result = run_python_provider(script_path, {**payload, 'state': state}, http_cache=cache if hosts else None)
        state = dict(result.get('state') or state)
        data = result.get('data')
        payload = {**payload, 'action': None, 'args': {}}   # an action is delivered once
        source = bundle.get('source') if isinstance(bundle.get('source'), dict) else {}
        again = [url for template in (source.get('urls') or []) if hosts
                 if (url := _resolve_widget_url(template, settings, state, inputs)) is not None]
        if again == resolved:
            break
    return data, state


# Names a folder in the widgets folder, so it can never be `..`, hidden or a path.
WIDGET_ID = re.compile(r'[A-Za-z0-9_-][A-Za-z0-9_-]{0,63}')


def _sandbox_preexec() -> None:
    try:
        resource.setrlimit(resource.RLIMIT_CPU, (2, 2))
    except (ValueError, OSError):
        pass
    try:
        resource.setrlimit(resource.RLIMIT_AS, (256 * 1024 * 1024, 256 * 1024 * 1024))
    except (ValueError, OSError):
        pass
    try:
        resource.setrlimit(resource.RLIMIT_FSIZE, (1024 * 1024, 1024 * 1024))
    except (ValueError, OSError):
        pass


def run_python_provider(
    script_path: Path,
    payload: dict[str, Any],
    *,
    timeout_s: float = 2.0,
    http_cache: dict[str, str] | None = None,
) -> dict[str, Any]:
    """Execute a widget's `source.py` as a one-shot hermetic worker inside `bwrap`.

    Guarantees:
    - `--unshare-all` (no raw network, PID, IPC, UTS namespaces)
    - Empty `/home/sandbox` (zero access to user's `$HOME`, `~/.ssh`, keyrings)
    - No `$XDG_RUNTIME_DIR`, no Wayland socket, no D-Bus bus, no `lumen-mcp.sock`
    - Exits immediately after printing one JSON line (`0` resident processes)
    """
    helper_path = Path(__file__).resolve().parent / 'lumen_widget.py'
    bwrap = shutil.which('bwrap') or '/usr/bin/bwrap'
    if not os.path.isfile(bwrap):
        raise RuntimeError('Bubblewrap (/usr/bin/bwrap) is required for scripted widgets.')
    if not script_path.is_file():
        raise FileNotFoundError(f'Missing widget source: {script_path}')

    args: list[str] = [
        bwrap,
        '--unshare-all',
        '--die-with-parent',
        '--new-session',
        '--ro-bind', '/usr', '/usr',
        '--symlink', 'usr/bin', '/bin',
        '--symlink', 'usr/lib', '/lib',
    ]
    if os.path.exists('/usr/lib64') or os.path.exists('/lib64'):
        args.extend(['--symlink', 'usr/lib64', '/lib64'])
    if os.path.isdir('/etc/localtime') or os.path.exists('/etc/localtime'):
        args.extend(['--ro-bind-try', '/etc/localtime', '/etc/localtime'])
    if os.path.isdir('/usr/share/zoneinfo'):
        args.extend(['--ro-bind-try', '/usr/share/zoneinfo', '/usr/share/zoneinfo'])

    args.extend([
        '--ro-bind', str(helper_path), '/opt/lumen_widget.py',
        '--ro-bind', str(helper_path.with_name('clock_format.py')), '/opt/clock_format.py',
        '--ro-bind-try', str(helper_path.with_name('formats-locales.tsv')), '/opt/formats-locales.tsv',
        '--ro-bind', str(script_path.resolve()), '/widget/source.py',
        '--dev', '/dev',
        '--tmpfs', '/tmp',
        '--dir', '/home/sandbox',
        '--chdir', '/widget',
        '--clearenv',
        '--setenv', 'PATH', '/usr/bin:/bin',
        '--setenv', 'HOME', '/home/sandbox',
        '--setenv', 'PYTHONPATH', '/opt',
        '--setenv', 'PYTHONDONTWRITEBYTECODE', '1',
        '--setenv', 'LANG', 'C.UTF-8',
        '--',
        '/usr/bin/python3', '-IB', '/opt/lumen_widget.py', '--run', '/widget/source.py',
    ])

    if http_cache is not None:
        payload = {**payload, 'http_cache': http_cache}
    stdin_bytes = json.dumps(payload, ensure_ascii=False).encode('utf-8')
    # Into files, where the sandbox's limit on file size holds. A pipe would take a
    # script that prints without end into this process's memory.
    with tempfile.TemporaryFile() as out, tempfile.TemporaryFile() as err:
        try:
            proc = subprocess.run(args, input=stdin_bytes, stdout=out, stderr=err, timeout=timeout_s,
                                  preexec_fn=_sandbox_preexec, check=False)
        except subprocess.TimeoutExpired as exc:
            raise TimeoutError(f'Widget provider timed out after {timeout_s:.1f}s.') from exc
        out.seek(0)
        err.seek(max(0, err.seek(0, os.SEEK_END) - 4096))
        out_bytes, stderr_txt = out.read(131073), err.read().decode('utf-8', errors='replace').strip()

    if proc.returncode != 0:
        short_err = (stderr_txt.splitlines()[-1] if stderr_txt else f'Exit code {proc.returncode}')[:220]
        raise RuntimeError(f'Provider error: {short_err}')

    if len(out_bytes) > 131072:
        raise ValueError('Provider output exceeded 128 KiB limit.')
    parsed = json.loads(out_bytes.decode('utf-8'))
    if not isinstance(parsed, dict):
        raise ValueError('Provider must output a JSON object.')
    data_val = parsed.get('data')
    if data_val is not None and not isinstance(data_val, dict):
        raise ValueError('Provider "data" must be a dict or null.')
    state_val = parsed.get('state') if isinstance(parsed.get('state'), dict) else {}
    return {'data': data_val, 'state': state_val}


# ============================================================================
# Curated Templates & "Create My Widget" Prompt Cards (8 Categories)
# ============================================================================

TELEMETRY_SAMPLE = {
    'cpu_pct': 23, 'cpu_detail': '16 threads', 'memory_pct': 47, 'memory_used': '7.3 GiB',
    'memory_detail': '7.3 of 15.5 GiB', 'battery_pct': 84, 'battery_detail': 'On battery', 'battery_line': '84% · On battery',
}
TELEMETRY_THRESHOLDS = {'warning': 0.75, 'danger': 0.90}


_BUILTIN_CATALOG_CACHE_LOCK = threading.Lock()
_BUILTIN_CATALOG_CACHE_KEY: tuple[Any, ...] | None = None
_BUILTIN_CATALOG_CACHE_VALUE: list[dict[str, Any]] | None = None


def invalidate_builtin_catalog_cache() -> None:
    global _BUILTIN_CATALOG_CACHE_KEY, _BUILTIN_CATALOG_CACHE_VALUE
    with _BUILTIN_CATALOG_CACHE_LOCK:
        _BUILTIN_CATALOG_CACHE_KEY = None
        _BUILTIN_CATALOG_CACHE_VALUE = None


def builtin_catalog() -> list[dict[str, Any]]:
    """Curated zero-code templates & Create My Widget prompt starters."""
    global _BUILTIN_CATALOG_CACHE_KEY, _BUILTIN_CATALOG_CACHE_VALUE
    now_local = datetime.now().astimezone()
    home_str = str(Path.home())
    fmt_mode = clock_format.effective_clock_format()
    reg_rev = PLUGIN_REGISTRY.revision
    cache_key = (
        id(PLUGIN_REGISTRY),
        reg_rev,
        now_local.year, now_local.month, now_local.day,
        str(now_local.tzinfo), now_local.utcoffset(),
        home_str,
        fmt_mode,
    )
    with _BUILTIN_CATALOG_CACHE_LOCK:
        if _BUILTIN_CATALOG_CACHE_KEY == cache_key and _BUILTIN_CATALOG_CACHE_VALUE is not None:
            return list(_BUILTIN_CATALOG_CACHE_VALUE)

    tomorrow_10 = (now_local.replace(hour=10, minute=0, second=0, microsecond=0) + timedelta(days=1)).isoformat()
    in_14_days = (now_local.replace(hour=9, minute=0, second=0, microsecond=0) + timedelta(days=14)).isoformat()
    match_kickoff = (now_local.replace(hour=19, minute=30, second=0, microsecond=0) + timedelta(days=2)).isoformat()
    docs_dir = str(Path(home_str) / 'Documents')
    ten, half_two = (clock_format.format_value(t) for t in ('10:00', '14:30'))

    builtins: list[dict[str, Any]] = [
        {
            'template_id': 'up-next-calendar',
            'category': 'productivity',
            'prompt_card': 'Show my next Calendar event with a live countdown and drop zone for meeting notes',
            'bundle': {
                'widget': 1,
                'name': 'Up Next',
                'description': 'Your next Calendar appointment with countdown and file drop.',
                'sizes': ['small', 'medium', 'large', 'wide'],
                'source': {'type': 'calendar.next'},
                'grants': {'local_sources': ['calendar.next']},
                'settings': {
                    'calendar_filter': {'type': 'text', 'label': 'Filter keyword (optional)', 'default': ''},
                },
                'sample': {
                    'title': 'Design Review',
                    'start_iso': tomorrow_10,
                    'when_label': f'Tomorrow · {ten}',
                    'location': 'Studio B',
                    'upcoming': [
                        {'title': 'Design Review', 'detail': ten},
                        {'title': 'Release Triage', 'detail': half_two},
                    ],
                },
                'empty': 'No upcoming appointments',
                'view': {
                    'type': 'column',
                    'gap': 6,
                    'children': [
                        {'type': 'text', 'text': 'UP NEXT', 'role': 'caption', 'tone': 'accent', 'icon': 'calendar', 'keep': 1},
                        {'type': 'text', 'text': '$title', 'role': 'heading', 'tone': 'ink', 'keep': 1},
                        {'type': 'countdown', 'target': '$start_iso', 'label': '$when_label', 'role': 'title', 'tone': 'accent', 'keep': 1},
                        {'type': 'list', 'items': '$upcoming', 'max': 2, 'emptyText': 'Clear schedule', 'keep': 3},
                        {'type': 'dropTarget', 'label': 'Drop file to draft meeting email', 'accept': 'files', 'action': 'mail.compose_draft', 'keep': 4},
                    ],
                },
            },
        },
        {
            'template_id': 'folder-watch',
            'category': 'productivity',
            'prompt_card': 'Watch a folder with live file count, recent items, and drag-and-drop Keep Both filing',
            'bundle': {
                'widget': 1,
                'name': 'Folder Watch',
                'description': 'Live folder projection that keeps updating after Files closes.',
                'sizes': ['small', 'medium', 'large', 'wide'],
                'source': {'type': 'files.folder'},
                'grants': {'local_sources': ['files.folder'], 'paths': [docs_dir]},
                'settings': {
                    'folder': {'type': 'text', 'label': 'Folder path', 'default': docs_dir},
                },
                'sample': {
                    'folder_name': 'Documents',
                    'count': '12',
                    'size_human': '4.8 MB',
                    'recent': [
                        {'title': 'FieldNotes.md', 'detail': '2m'},
                        {'title': 'Welcome.md', 'detail': '1h'},
                        {'title': 'Roadmap.pdf', 'detail': 'Yesterday'},
                    ],
                },
                'empty': 'Folder is empty',
                'view': {
                    'type': 'column',
                    'gap': 6,
                    'children': [
                        {'type': 'row', 'gap': 8, 'keep': 1, 'children': [
                            {'type': 'text', 'text': '$folder_name', 'role': 'action', 'tone': 'ink', 'icon': 'folder', 'keep': 1},
                            {'type': 'number', 'value': '$count', 'unit': 'items', 'role': 'label', 'tone': 'secondary', 'keep': 2},
                        ]},
                        {'type': 'list', 'items': '$recent', 'max': 2, 'emptyText': 'No files yet', 'keep': 1},
                        {'type': 'row', 'gap': 8, 'keep': 2, 'children': [
                            {'type': 'button', 'label': 'Open Folder', 'icon': 'folder', 'style': 'tonal', 'action': 'files.open', 'args': {'path': '$settings.folder'}, 'keep': 2},
                        ]},
                        {'type': 'dropTarget', 'label': 'Drop files here (Keep Both)', 'accept': 'files', 'action': 'files.drop_copy', 'args': {'path': '$settings.folder'}, 'keep': 3},
                    ],
                },
            },
        },
        {
            'template_id': 'work-bookmark',
            'category': 'productivity',
            'prompt_card': 'Save a Work Bookmark capturing what I was doing and my open window layout',
            'bundle': {
                'widget': 1,
                'name': 'Work Bookmark',
                'description': 'One-line mental context plus your saved window arrangement.',
                'sizes': ['small', 'medium', 'wide'],
                'source': {'type': 'bookmark.work'},
                'grants': {'local_sources': ['bookmark.work']},
                'settings': {
                    'note': {'type': 'text', 'label': 'What I was doing', 'default': 'Checking March totals & release notes'},
                    'scene_name': {'type': 'text', 'label': 'Linked Scene (optional)', 'default': ''},
                },
                'sample': {
                    'note': 'Checking March totals & release notes',
                    'summary': '2 windows · Desk 1',
                    'saved_at': 'Saved today',
                },
                'empty': 'No saved workspace snapshot yet',
                'view': {
                    'type': 'column',
                    'gap': 6,
                    'children': [
                        {'type': 'text', 'text': 'WORK BOOKMARK', 'role': 'caption', 'tone': 'accent', 'icon': 'bookmark', 'keep': 1},
                        {'type': 'text', 'text': '$note', 'role': 'medium', 'tone': 'ink', 'maxLines': 2, 'keep': 1},
                        {'type': 'text', 'text': '$summary', 'role': 'caption', 'tone': 'secondary', 'keep': 2},
                        {'type': 'spacer', 'flex': True, 'keep': 2},
                        {'type': 'row', 'gap': 6, 'keep': 1, 'children': [
                            {'type': 'button', 'label': 'Resume', 'icon': 'play', 'style': 'primary', 'action': 'bookmark.restore', 'keep': 1},
                            {'type': 'button', 'label': 'Capture', 'style': 'tonal', 'action': 'bookmark.capture', 'keep': 2},
                        ]},
                    ],
                },
            },
        },
        {
            'template_id': 'daily-question',
            'category': 'habits',
            'prompt_card': 'Ask me one daily habit question with a 1-tap check-in and 7-day trend sparkline',
            'bundle': {
                'widget': 1,
                'name': 'Daily Check-In',
                'description': 'One tap a day builds a private local trend chart.',
                'sizes': ['small', 'medium', 'large', 'wide'],
                'source': {'type': 'habit.checkin'},
                'grants': {},
                'settings': {
                    'question': {'type': 'text', 'label': 'Daily question', 'default': 'Focused deep work today?'},
                    'goal': {'type': 'number', 'label': 'Daily target', 'default': 4},
                    'unit': {'type': 'text', 'label': 'Unit', 'default': 'blocks'},
                },
                'sample': {
                    'question': 'Focused deep work today?',
                    'count': 3,
                    'goal': 4,
                    'unit': 'blocks',
                    'streak': '5-day streak',
                    'history': [2, 4, 3, 4, 4, 3, 3],
                },
                'empty': 'Tap +1 to log today',
                'view': {
                    'type': 'column',
                    'gap': 6,
                    'children': [
                        {'type': 'text', 'text': '$question', 'role': 'medium', 'tone': 'ink', 'icon': 'heart', 'keep': 1},
                        {'type': 'row', 'gap': 8, 'keep': 1, 'children': [
                            {'type': 'number', 'value': '$count', 'unit': '$unit', 'role': 'title', 'tone': 'accent', 'keep': 1},
                            {'type': 'button', 'label': '+1', 'icon': 'plus', 'style': 'primary', 'action': 'state.increment', 'keep': 1},
                            {'type': 'button', 'label': 'Reset', 'style': 'subtle', 'action': 'state.reset', 'keep': 3},
                        ]},
                        {'type': 'progress', 'value': '$count', 'max': '$goal', 'label': '$streak', 'style': 'linear', 'tone': 'success', 'keep': 2},
                        {'type': 'sparkline', 'values': '$history', 'label': 'Last 7 days', 'current': '$count', 'unit': '', 'tone': 'accent', 'keep': 3},
                    ],
                },
            },
        },
        {
            'template_id': 'milestone-countdown',
            'category': 'dates',
            'prompt_card': 'Create a countdown to an important date or trip that retires automatically when it arrives',
            'bundle': {
                'widget': 1,
                'name': 'Milestone Countdown',
                'description': 'Counts down to your date and retires cleanly on arrival.',
                'sizes': ['small', 'medium', 'wide'],
                'source': {'type': 'clock'},
                'grants': {},
                'until': {'type': 'countdown_reached', 'target_setting': 'target_date', 'auto_retire': False},
                'settings': {
                    'event_title': {'type': 'text', 'label': 'Event name', 'default': 'Kyoto Trip'},
                    'target_date': {'type': 'text', 'label': 'Date (YYYY-MM-DD or ISO)', 'default': in_14_days[:10]},
                    'format': {'type': 'choice', 'label': 'Units', 'choices': ['auto', 'days', 'hours', 'clock'], 'default': 'auto'},
                },
                'sample': {
                    'event_title': 'Kyoto Trip',
                    'target_iso': in_14_days,
                    'date_subtitle': in_14_days[:10] + ' · Retires when done',
                },
                'empty': 'Set a target date on the back',
                'view': {
                    'type': 'column',
                    'gap': 6,
                    'children': [
                        {'type': 'text', 'text': 'COUNTDOWN', 'role': 'caption', 'tone': 'accent', 'icon': 'sparkle', 'keep': 2},
                        {'type': 'text', 'text': '$settings.event_title', 'role': 'heading', 'tone': 'ink', 'keep': 1},
                        {'type': 'countdown', 'target': '$target_iso', 'format': 'auto', 'label': '$date_subtitle', 'role': 'title', 'tone': 'accent', 'keep': 1},
                    ],
                },
            },
        },
        {
            'template_id': 'someones-sky',
            'category': 'clock',
            'prompt_card': "Show someone's local time and daylight sky in another city with zero network tracking",
            'bundle': {
                'widget': 1,
                'name': "Someone's Sky",
                'description': 'Offline local clock and solar daylight phase for a city you care about.',
                'sizes': ['small', 'medium', 'wide'],
                'source': {'type': 'world_clock'},
                'grants': {},
                'settings': {
                    'city': {'type': 'text', 'label': 'City', 'default': 'Tokyo'},
                    'person': {'type': 'text', 'label': 'Label (optional)', 'default': 'Tokyo'},
                    'time_format': {'type': 'choice', 'label': 'Time format', 'choices': ['auto', '12h', '24h'], 'default': 'auto'},
                },
                'sample': {
                    'city': 'Tokyo',
                    'clock': '15:30',
                    'day_date': 'Wed, Dec 23',
                    'phase': 'Daylight',
                    'symbol': 'sun',
                    'daylight_pct': 74,
                    'offset_note': 'Daylight · +15h ahead',
                },
                'empty': 'Choose a city on the back',
                'view': {
                    'type': 'column',
                    'gap': 6,
                    'children': [
                        {'type': 'text', 'text': '$city', 'role': 'action', 'tone': 'ink', 'icon': 'sun', 'keep': 1},
                        {'type': 'number', 'value': '$clock', 'format': 'time', 'timeFormat': '$settings.time_format',
                         'role': 'display', 'tone': 'ink', 'keep': 1},
                        {'type': 'text', 'text': '$offset_note', 'role': 'caption', 'tone': 'secondary', 'keep': 1},
                        {'type': 'progress', 'value': '$daylight_pct', 'max': 100, 'label': '$day_date', 'style': 'linear', 'tone': 'warning', 'keep': 2},
                    ],
                },
            },
        },
        {
            'template_id': 'weather',
            'category': 'weather',
            'prompt_card': 'Show the current weather and a five-day forecast for my city',
            'bundle': widget_weather.bundle(),
        },
        {
            'template_id': 'match-day',
            'category': 'sports',
            'prompt_card': 'Show me the next soccer game countdown with teams and venue',
            'bundle': {
                'widget': 1,
                'name': 'Next Match',
                'description': 'Kickoff countdown and fixture card.',
                'sizes': ['small', 'medium', 'wide'],
                'source': {'type': 'clock'},
                'grants': {},
                'settings': {
                    'match': {'type': 'text', 'label': 'Fixture', 'default': 'Arsenal vs Brighton'},
                    'kickoff': {'type': 'text', 'label': 'Kickoff (ISO date/time)', 'default': match_kickoff},
                    'venue': {'type': 'text', 'label': 'Competition / Venue', 'default': 'Premier League · Emirates'},
                },
                'sample': {
                    'target_iso': match_kickoff,
                },
                'empty': 'No fixture scheduled',
                'view': {
                    'type': 'column',
                    'gap': 6,
                    'children': [
                        {'type': 'text', 'text': 'MATCHDAY', 'role': 'caption', 'tone': 'success', 'icon': 'trophy', 'keep': 2},
                        {'type': 'text', 'text': '$settings.match', 'role': 'heading', 'tone': 'ink', 'keep': 1},
                        {'type': 'countdown', 'target': '$settings.kickoff', 'label': '$settings.venue', 'role': 'title', 'tone': 'accent', 'keep': 1},
                    ],
                },
            },
        },
        {
            'template_id': 'watchlist-sparkline',
            'category': 'finance',
            'prompt_card': 'Track a portfolio or budget metric with tabular value, delta, and sparkline',
            'bundle': {
                'widget': 1,
                'name': 'Metric Watch',
                'description': 'Clean tabular readout and trend trace.',
                'sizes': ['small', 'medium', 'wide'],
                'source': {'type': 'none'},
                'grants': {},
                'settings': {
                    'symbol_name': {'type': 'text', 'label': 'Label', 'default': 'Monthly Savings'},
                    'current_val': {'type': 'text', 'label': 'Current value', 'default': '$2,450'},
                    'delta_note': {'type': 'text', 'label': 'Change', 'default': '+12.4%'},
                },
                'sample': {
                    'series': [1820, 1950, 2100, 2040, 2280, 2390, 2450],
                },
                'empty': 'No samples recorded',
                'view': {
                    'type': 'column',
                    'gap': 6,
                    'children': [
                        {'type': 'text', 'text': '$settings.symbol_name', 'role': 'caption', 'tone': 'secondary', 'icon': 'chart', 'keep': 1},
                        {'type': 'number', 'value': '$settings.current_val', 'role': 'title', 'tone': 'ink', 'keep': 1},
                        {'type': 'sparkline', 'values': '$series', 'label': 'Trend', 'current': '', 'delta': '$settings.delta_note',
                         'deltaTone': 'success', 'style': 'area', 'tone': 'success', 'keep': 1},
                    ],
                },
            },
        },
        {
            'template_id': 'disk-instrument',
            'category': 'tools',
            'prompt_card': 'Monitor free disk space and home storage as a clean local gauge instrument',
            'bundle': {
                'widget': 1,
                'name': 'Storage Gauge',
                'description': 'Deterministic local disk space instrument with zero background polling.',
                'sizes': ['small', 'medium', 'large', 'wide'],
                'source': {'type': 'system.disk'},
                'grants': {},
                'settings': {
                    'mount_label': {'type': 'text', 'label': 'Volume label', 'default': 'Workstation Storage'},
                },
                'sample': {
                    'free_gb': '142.6',
                    'used_pct': 64,
                    'detail': '254 GB of 396 GB used',
                    'free_detail': '142 GB free of 396 GB',
                },
                'empty': 'Volume unavailable',
                'view': {
                    'type': 'column',
                    'gap': 4,
                    'children': [
                        {'type': 'text', 'text': '$settings.mount_label', 'role': 'caption', 'tone': 'secondary', 'icon': 'disk', 'keep': 1},
                        {'type': 'gauge', 'style': 'arc', 'current': '$used_pct', 'unit': 'used', 'sublabel': '$free_detail',
                         'thresholds': {'warning': 0.80, 'danger': 0.92}, 'keep': 1},
                    ],
                },
            },
        },
        {
            'template_id': 'system-telemetry',
            'category': 'tools',
            'prompt_card': 'Watch CPU load, memory in use and battery charge',
            'bundle': {
                'widget': 1,
                'name': 'System Telemetry',
                'description': 'Live CPU, memory and battery levels, read once a minute while visible.',
                'sizes': ['small', 'medium', 'wide'],
                'source': {'type': 'system.telemetry'},
                'grants': {},
                'sample': dict(TELEMETRY_SAMPLE),
                'empty': 'System readings unavailable',
                'view': {
                    'type': 'column',
                    'gap': 4,
                    'children': [
                        {'type': 'text', 'text': '$battery_line', 'role': 'caption', 'tone': 'secondary', 'icon': 'bolt', 'keep': 1},
                        {'type': 'row', 'gap': 8, 'keep': 1, 'children': [
                            {'type': 'gauge', 'style': 'ring', 'label': 'CPU', 'current': '$cpu_pct',
                             'sublabel': '$cpu_detail', 'thresholds': dict(TELEMETRY_THRESHOLDS), 'keep': 1},
                            {'type': 'gauge', 'style': 'ring', 'label': 'Memory', 'current': '$memory_pct',
                             'sublabel': '$memory_used', 'thresholds': dict(TELEMETRY_THRESHOLDS), 'keep': 1},
                        ]},
                    ],
                },
            },
        },
        {
            'template_id': 'now-playing',
            'category': 'tools',
            'prompt_card': 'Show what is playing and control playback from the desktop',
            'bundle': {
                'widget': 1,
                'name': 'Now Playing',
                'description': 'Track artwork and playback controls for your active media player.',
                'sizes': ['small', 'medium', 'large', 'wide'],
                'source': {'type': 'media.mpris'},
                'sample': {
                    'title': 'Blue in Green', 'artist': 'Miles Davis', 'album': 'Kind of Blue',
                    'status': 'Playing', 'playing': True, 'progress': 42,
                    'play_label': 'Pause', 'play_icon': 'pause', 'art_path': '',
                },
                'empty': 'Nothing playing — open Listen',
                'view': {
                    'type': 'column',
                    'gap': 6,
                    'children': [
                        {'type': 'text', 'text': 'Now Playing', 'role': 'caption', 'tone': 'secondary'},
                        {'type': 'row', 'children': [
                            {'type': 'image', 'path': '$art_path', 'fallbackIcon': 'music', 'alt': 'Album artwork',
                             'showIf': '$layout.compact'},
                            {'type': 'image', 'path': '$art_path', 'size': 128, 'fallbackIcon': 'music',
                             'alt': 'Album artwork', 'showIf': '$layout.large'},
                            {'type': 'column', 'gap': 2, 'children': [
                                {'type': 'text', 'text': '$title', 'role': 'medium'},
                                {'type': 'text', 'text': '$artist', 'role': 'caption', 'tone': 'secondary'},
                            ]},
                        ]},
                        {'type': 'progress', 'value': '$progress', 'max': 100},
                        {'type': 'row', 'gap': 4, 'children': [
                            {'type': 'button', 'label': 'Prev', 'action': 'media.previous'},
                            {'type': 'button', 'label': '$play_label', 'action': 'media.play_pause', 'style': 'primary'},
                            {'type': 'button', 'label': 'Next', 'action': 'media.next'},
                        ]},
                        {'type': 'text', 'text': '$album', 'role': 'label', 'tone': 'secondary', 'keep': 3},
                    ],
                },
            },
        },
        {
            'template_id': 'continuity-phone',
            'category': 'tools',
            'prompt_card': 'See your paired phone battery, control its hotspot, and send files',
            'bundle': {
                'widget': 1,
                'name': 'Paired Phone',
                'description': 'Battery, hotspot and file transfers for your paired phone.',
                'sizes': ['small', 'medium', 'large', 'wide'],
                'source': {'type': 'continuity.peer'},
                'grants': {'local_sources': ['continuity.peer']},
                'sample': {
                    'device_id': 'sample-phone', 'device': 'Pixel 9', 'battery': 84,
                    'status': 'Connected · 5G', 'hotspot_active': False, 'hotspot_label': 'Hotspot',
                    'recent_photo': '', 'recent_file': 'Ready for drops',
                },
                'empty': 'Pair a phone in System Settings → Continuity',
                'view': {
                    'type': 'column',
                    'gap': 6,
                    'children': [
                        {'type': 'text', 'text': '$device', 'role': 'heading', 'icon': 'phone'},
                        {'type': 'text', 'text': '$status', 'role': 'caption', 'tone': 'secondary'},
                        {'type': 'progress', 'value': '$battery', 'max': 100, 'label': 'Battery'},
                        {'type': 'button', 'label': '$hotspot_label', 'action': 'continuity.toggle_hotspot',
                         'args': {'device_id': '$device_id'}},
                        {'type': 'dropTarget', 'label': 'Drop file or photo to send to phone', 'accept': 'files',
                         'action': 'continuity.send_files', 'args': {'device_id': '$device_id'}, 'keep': 3},
                        {'type': 'row', 'keep': 3, 'children': [
                            {'type': 'image', 'path': '$recent_photo', 'showIf': '$recent_photo', 'fallbackIcon': 'photo',
                             'alt': 'Recently received photo'},
                            {'type': 'text', 'text': '$recent_file', 'role': 'caption', 'tone': 'secondary'},
                        ]},
                    ],
                },
            },
        },
        {
            'template_id': 'live-job-watcher',
            'category': 'tools',
            'prompt_card': 'Pin active desktop Live Activities or builds until they finish',
            'bundle': {
                'widget': 1,
                'name': 'Live Jobs',
                'description': 'Shows active builds, transfers, or playback and can retire on completion.',
                'sizes': ['small', 'medium', 'wide'],
                'source': {'type': 'activities.live'},
                'grants': {},
                'until': {'type': 'activities_idle', 'auto_retire': False},
                'settings': {
                    'filter_app': {'type': 'text', 'label': 'Filter by app (optional)', 'default': ''},
                },
                'sample': {
                    'headline': 'Building packages…',
                    'count_label': '1 active job',
                    'progress_pct': 68,
                    'jobs': [
                        {'title': 'Building packages…', 'detail': '68%'},
                    ],
                },
                'empty': 'All background jobs complete',
                'view': {
                    'type': 'column',
                    'gap': 6,
                    'children': [
                        {'type': 'text', 'text': 'LIVE ACTIVITIES', 'role': 'caption', 'tone': 'accent', 'icon': 'bolt', 'keep': 1},
                        {'type': 'text', 'text': '$headline', 'role': 'medium', 'tone': 'ink', 'keep': 1},
                        {'type': 'progress', 'value': '$progress_pct', 'max': 100, 'label': '$count_label', 'style': 'linear', 'tone': 'accent', 'keep': 1},
                        {'type': 'list', 'items': '$jobs', 'max': 2, 'emptyText': 'Idle', 'keep': 3},
                    ],
                },
            },
        },
        {
            'template_id': 'scallop-clock',
            'category': 'clock',
            'prompt_card': 'Place a scalloped analog clock with rounded hands and date on my desktop',
            'bundle': {
                'widget': 1,
                'name': 'Scallop Clock',
                'description': 'Expressive scalloped analog dial synced to the shared minute tick.',
                'sizes': ['small', 'medium', 'large', 'wide'],
                'source': {'type': 'clock'},
                'grants': {},
                'settings': {
                    'time_format': {'type': 'choice', 'label': 'Time format', 'choices': ['auto', '12h', '24h'], 'default': 'auto'},
                },
                'sample': {'hour': 10, 'minute': 10, 'day_date': 'Fri, Dec 25'},
                'empty': 'Clock unavailable',
                'view': {
                    'type': 'column',
                    'gap': 4,
                    'children': [
                        {'type': 'clockFace', 'style': 'scallop', 'hour': '$hour', 'minute': '$minute',
                         'dateLabel': '$day_date', 'timeFormat': '$settings.time_format', 'tone': 'accent', 'keep': 1},
                    ],
                },
            },
        },
        {
            'template_id': 'studio-analog-clock',
            'category': 'clock',
            'prompt_card': 'Show a minimal analog chronograph clock with crisp baton hour markers',
            'bundle': {
                'widget': 1,
                'name': 'Studio Chronograph',
                'description': 'Precision baton analog clock with clean tabular date caption.',
                'sizes': ['small', 'medium', 'large', 'wide'],
                'source': {'type': 'clock'},
                'grants': {},
                'settings': {
                    'time_format': {'type': 'choice', 'label': 'Time format', 'choices': ['auto', '12h', '24h'], 'default': 'auto'},
                },
                'sample': {'hour': 10, 'minute': 10, 'day_date': 'Fri, Dec 25'},
                'empty': 'Clock unavailable',
                'view': {
                    'type': 'column',
                    'gap': 4,
                    'children': [
                        {'type': 'clockFace', 'style': 'chronograph', 'hour': '$hour', 'minute': '$minute',
                         'dateLabel': '$day_date', 'timeFormat': '$settings.time_format', 'tone': 'accent', 'keep': 1},
                    ],
                },
            },
        },
        {
            'template_id': 'stacked-digital-clock',
            'category': 'clock',
            'prompt_card': 'Add an oversized stacked digital clock showing hours above minutes',
            'bundle': {
                'widget': 1,
                'name': 'Stacked Clock',
                'description': 'Two-story typographic clock in Google Sans Flex Display with local date.',
                'sizes': ['small', 'medium', 'wide'],
                'source': {'type': 'clock'},
                'grants': {},
                'settings': {
                    'time_format': {'type': 'choice', 'label': 'Time format', 'choices': ['auto', '12h', '24h'], 'default': 'auto'},
                },
                'sample': {'hour': 10, 'minute': 10, 'day_date': 'Fri, Dec 25'},
                'empty': 'Clock unavailable',
                'view': {
                    'type': 'column',
                    'gap': 4,
                    'children': [
                        {'type': 'clockFace', 'style': 'stacked', 'hour': '$hour', 'minute': '$minute',
                         'dateLabel': '$day_date', 'timeFormat': '$settings.time_format', 'tone': 'accent', 'keep': 1},
                    ],
                },
            },
        },
        {
            'template_id': 'world-clocks-multi',
            'category': 'clock',
            'prompt_card': 'Show live times for London, Tokyo, and New York side by side',
            'bundle': {
                'widget': 1,
                'name': 'World Clocks',
                'description': 'Offline times and day/night indicators across multiple cities.',
                'sizes': ['small', 'medium', 'large', 'wide'],
                'source': {'type': 'world_clock'},
                'grants': {},
                'settings': {
                    'cities': {'type': 'text', 'label': 'Cities (comma-separated)', 'default': 'New York, London, Tokyo, Sydney'},
                    'time_format': {'type': 'choice', 'label': 'Time format', 'choices': ['auto', '12h', '24h'], 'default': 'auto'},
                },
                'sample': {
                    'cities_rows': [
                        {'title': 'New York', 'detail': '09:10', 'icon': 'sun'},
                        {'title': 'London', 'detail': '14:10', 'icon': 'sun'},
                        {'title': 'Tokyo', 'detail': '23:10', 'icon': 'moon'},
                        {'title': 'Sydney', 'detail': '01:10', 'icon': 'moon'},
                    ],
                },
                'empty': 'Add cities on the back',
                'view': {
                    'type': 'column',
                    'gap': 4,
                    'children': [
                        {'type': 'text', 'text': 'WORLD CLOCKS', 'role': 'caption', 'tone': 'accent', 'icon': 'clock', 'keep': 1},
                        {'type': 'list', 'items': '$cities_rows', 'max': 4, 'emptyText': 'No cities set', 'keep': 1},
                    ],
                },
            },
        },
        {
            'template_id': 'month-calendar',
            'category': 'dates',
            'prompt_card': 'Show a clean month calendar highlighting today and days with events',
            'bundle': {
                'widget': 1,
                'name': 'Month Calendar',
                'description': 'Locale-aware month grid with Calendar event dots.',
                'sizes': ['small', 'medium', 'large', 'wide'],
                'source': {'type': 'calendar.month'},
                'grants': {'local_sources': ['calendar.month']},
                'sample': {
                    'monthTitle': 'December 2026',
                    'weekdays': ['Su', 'Mo', 'Tu', 'We', 'Th', 'Fr', 'Sa'],
                    'cells': [
                        {'day': d, 'inMonth': True, 'isToday': d == 25, 'hasEvents': d in (3, 12, 18, 25)}
                        for d in range(1, 32)
                    ],
                },
                'empty': 'Calendar unavailable',
                'view': {
                    'type': 'column',
                    'gap': 2,
                    'children': [
                        {'type': 'calendarGrid', 'monthTitle': '$monthTitle', 'weekdays': '$weekdays',
                         'cells': '$cells', 'tone': 'accent', 'keep': 1},
                    ],
                },
            },
        },
        {
            'template_id': 'quick-note',
            'category': 'productivity',
            'prompt_card': 'Pin a sticky quick note card where I can jot reminders or drop snippets',
            'bundle': {
                'widget': 1,
                'name': 'Quick Note',
                'description': 'Lightweight desktop scratchpad that accepts dropped text.',
                'sizes': ['small', 'medium', 'large', 'wide'],
                'source': {'type': 'none'},
                'grants': {},
                'settings': {
                    'title': {'type': 'text', 'label': 'Note heading', 'default': 'Scratchpad'},
                    'body': {'type': 'text', 'label': 'Note text', 'default': 'Capture ideas, reminders, or drop text here.'},
                },
                'sample': {
                    'title': 'Scratchpad',
                    'body': 'Capture ideas, reminders, or drop text here.',
                },
                'empty': 'Flip to write a note',
                'view': {
                    'type': 'column',
                    'gap': 6,
                    'children': [
                        {'type': 'text', 'text': '$settings.title', 'role': 'caption', 'tone': 'accent', 'icon': 'bookmark', 'keep': 1},
                        {'type': 'text', 'text': '$settings.body', 'role': 'label', 'tone': 'ink', 'maxLines': 3, 'keep': 1},
                        {'type': 'dropTarget', 'label': 'Drop text snippet to append', 'accept': 'text', 'action': 'note.append_text', 'keep': 3},
                    ],
                },
            },
        },
        {
            'template_id': 'photo-frame',
            'category': 'habits',
            'prompt_card': 'Display a favorite local photo from my Pictures folder in a rounded frame',
            'bundle': {
                'widget': 1,
                'name': 'Photo Frame',
                'description': 'Shows a local image from ~/Pictures with zero network access.',
                'sizes': ['small', 'medium', 'large', 'wide'],
                'source': {'type': 'files.photos'},
                'grants': {'local_sources': ['files.photos']},
                'settings': {
                    'caption': {'type': 'text', 'label': 'Caption', 'default': 'Recent Photo'},
                    'image_path': {'type': 'text', 'label': 'Image path (optional)', 'default': ''},
                },
                'sample': {'photo_path': '', 'caption': 'Recent Photo'},
                'empty': 'Add a photo in ~/Pictures or flip to pick one',
                'view': {
                    'type': 'column',
                    'gap': 6,
                    'children': [
                        {'type': 'image', 'path': '$photo_path', 'width': 140, 'height': 104, 'radius': 10,
                         'fallbackIcon': 'photo', 'alt': '$caption', 'showIf': '$layout.compact', 'keep': 1},
                        {'type': 'image', 'path': '$photo_path', 'width': 332, 'height': 280, 'radius': 12,
                         'fallbackIcon': 'photo', 'alt': '$caption', 'showIf': '$layout.large', 'keep': 1},
                        {'type': 'text', 'text': '$caption', 'role': 'caption', 'tone': 'secondary', 'keep': 2},
                    ],
                },
            },
        },
        {
            'template_id': 'focus-timer',
            'category': 'productivity',
            'prompt_card': 'Add a 25-minute Pomodoro focus timer ring with start and reset controls',
            'bundle': {
                'widget': 1,
                'name': 'Focus Timer',
                'description': 'Quick 25-minute or 45-minute focus sprint ring.',
                'sizes': ['small', 'medium', 'wide'],
                'source': {'type': 'focus.timer'},
                'grants': {},
                'settings': {
                    'minutes': {'type': 'number', 'label': 'Minutes', 'default': 25},
                },
                'sample': {'remaining': '25:00', 'pct': 100, 'status': 'Ready'},
                'empty': 'Timer ready',
                'view': {
                    'type': 'column',
                    'gap': 6,
                    'children': [
                        {'type': 'gauge', 'style': 'ring', 'current': '$pct', 'value': '$remaining',
                         'sublabel': '$status', 'tone': 'accent', 'keep': 1},
                        {'type': 'row', 'gap': 6, 'keep': 2, 'children': [
                            {'type': 'button', 'label': 'Start', 'style': 'primary', 'action': 'focus.toggle', 'keep': 2},
                            {'type': 'button', 'label': 'Reset', 'style': 'tonal', 'action': 'focus.reset', 'keep': 3},
                        ]},
                    ],
                },
            },
        },
        {
            'template_id': 'battery-devices',
            'category': 'tools',
            'prompt_card': 'Show battery percentages for my computer, paired phone, and Bluetooth devices',
            'bundle': {
                'widget': 1,
                'name': 'Battery & Devices',
                'description': 'Consolidated battery readout for local hardware and paired devices.',
                'sizes': ['small', 'medium', 'wide'],
                'source': {'type': 'power.devices'},
                'grants': {},
                'sample': {
                    'headline': '2 devices',
                    'devices': [
                        {'title': 'This computer', 'detail': '84%'},
                        {'title': 'Paired phone', 'detail': '72%'},
                    ],
                },
                'empty': 'AC power · No battery devices',
                'view': {
                    'type': 'column',
                    'gap': 6,
                    'children': [
                        {'type': 'text', 'text': 'BATTERIES', 'role': 'caption', 'tone': 'accent', 'icon': 'bolt', 'keep': 1},
                        {'type': 'list', 'items': '$devices', 'max': 4, 'emptyText': 'AC power', 'keep': 1},
                    ],
                },
            },
        },
        {
            'template_id': 'day-year-progress',
            'category': 'dates',
            'prompt_card': 'Track how much of the day, month, and year has passed with progress bars',
            'bundle': {
                'widget': 1,
                'name': 'Time Progress',
                'description': 'Calm daylight, month, and year progress bars synced to the minute.',
                'sizes': ['small', 'medium', 'wide'],
                'source': {'type': 'time.progress'},
                'grants': {},
                'sample': {
                    'day_pct': 58, 'day_label': 'Day',
                    'month_pct': 81, 'month_label': 'Month',
                    'year_pct': 98, 'year_label': 'Year',
                },
                'empty': 'Progress unavailable',
                'view': {
                    'type': 'column',
                    'gap': 8,
                    'children': [
                        {'type': 'progress', 'value': '$day_pct', 'max': 100, 'label': '$day_label', 'style': 'linear', 'tone': 'accent', 'keep': 1},
                        {'type': 'progress', 'value': '$month_pct', 'max': 100, 'label': '$month_label', 'style': 'linear', 'tone': 'success', 'keep': 1},
                        {'type': 'progress', 'value': '$year_pct', 'max': 100, 'label': '$year_label', 'style': 'linear', 'tone': 'warning', 'keep': 1},
                    ],
                },
            },
        },
    ]

    plugin_entries = PLUGIN_REGISTRY.entries()
    plugin_items = [entry.to_catalog_item() for entry in plugin_entries]
    plugin_ids = {item['template_id'] for item in plugin_items}
    lead_plugins = [item for item in plugin_items if int(item.get('order', 100)) < 100]
    tail_plugins = [item for item in plugin_items if int(item.get('order', 100)) >= 100]
    merged = lead_plugins + [item for item in builtins if item['template_id'] not in plugin_ids] + tail_plugins

    out: list[dict[str, Any]] = []
    for item in merged:
        bundle = item['bundle']
        cid = normalize_category(item.get('category'))
        is_priv = _widget_is_private(bundle)
        raw_allowed = bundle.get('allowed_visibilities')
        if is_priv:
            allowed_vis = ['desktop']
        elif isinstance(raw_allowed, list) and raw_allowed:
            allowed_vis = [str(v) for v in raw_allowed if v in VISIBILITY_SCOPES] or ['desktop', 'lock_screen', 'both']
        else:
            allowed_vis = ['desktop', 'lock_screen', 'both']
        vis = str(bundle.get('visibility') or 'desktop')
        if vis not in allowed_vis:
            vis = allowed_vis[0]
        bundle.setdefault('visibility', vis)
        raw_kw = item.get('keywords')
        kw_list = [str(k).strip().lower() for k in raw_kw if str(k).strip()] if isinstance(raw_kw, list) else []
        if not kw_list:
            kw_list = [str(bundle.get('name') or '').lower(), str(item.get('category') or '').lower(), cid]
        out.append({
            **item,
            'category': cid,
            'category_label': category_label(cid),
            'keywords': kw_list,
            'visibility': vis,
            'allowed_visibilities': allowed_vis,
            'refresh': bundle.get('refresh') if isinstance(bundle.get('refresh'), dict) else {'mode': 'event'},
        })
    with _BUILTIN_CATALOG_CACHE_LOCK:
        _BUILTIN_CATALOG_CACHE_KEY = cache_key
        _BUILTIN_CATALOG_CACHE_VALUE = out
    return list(out)


# ============================================================================
# "Create My Widget" Local & Agent Prompt Synthesizer + Conversational Refiner
# ============================================================================

_GAUGE_WORDS = re.compile(
    r'\b(?:gauges?|rings?|dials?|meters?|speedometer|quotas?|battery|cpu|processor|ram|memory (?:usage|use|pressure))\b')
_TELEMETRY_TOPICS = (  # prompt words, title, symbol, `system.telemetry` key
    (re.compile(r'\b(?:cpu|processor)\b'), 'CPU', 'bolt', 'cpu'),
    (re.compile(r'\b(?:ram|memory)\b'), 'Memory', 'chart', 'memory'),
    (re.compile(r'\bbattery\b'), 'Battery', 'bolt', 'battery'),
)
_SYSTEM_WORDS = re.compile(r'\bsystem (?:telemetry|monitor|stats|load|usage|health)\b')
_OTHER_DEVICE = re.compile(
    r'\b(?:headphones?|headsets?|earbuds?|airpods|mouse|keyboard|controller|watch|tablet|ipad|car|bike|server|nas|router)\b')
_STORAGE_WORDS = re.compile(r'\b(?:disks?|storage|space|podman|worktrees?|drives?|ssd|volume)\b')
_TREND_WORDS = re.compile(
    r'\b(?:bar (?:chart|graph)s?|bars|histogram|(?:line|area) (?:chart|graph)s?|charts?|graphs?|sparklines?|trends?|trending|'
    r'finances?|portfolio|stocks?|budget|savings|spending|expenses|revenue)\b')
_WEATHER_WORDS = re.compile(r'\b(?:weather|forecasts?|temperatures?|rain(?:fall)?|snow(?:fall)?|humidity)\b')
_HABIT_WORDS = re.compile(
    r'\b(?:water|hydrat\w*|coffee|espresso|habits?|sleep|workouts?|exercise|pomodoro|check-in|counter)\b')
_SPORTS_WORDS = re.compile(r'\b(?:soccer|football|match(?:es)?|games?|kickoff|arsenal|lakers|f1|teams?|scores?)\b')
_COUNTDOWN_WORDS = re.compile(
    r'\b(?:countdown|count down|days until|how long until|trips?|vacation|flights?|launch|deadline|birthday|exams?|parcel)\b')
_SKY_WORDS = re.compile(r'\b(?:world clocks?|time ?zones?|time in|daylight|sky|sunrise|sunset)\b')
_ANALOG_CLOCK_WORDS = re.compile(r'\b(?:analog|scallop(?:ed)?|chronograph|round|dial)\s+clock\b|\bclock\s+(?:widget|face)\b|\bstacked\s+clock\b')
_MONTH_CAL_WORDS = re.compile(r'\b(?:month|monthly)\s+calendar\b|\bcalendar\s+grid\b')
_NOTE_WORDS = re.compile(r'\b(?:sticky\s+note|quick\s+note|scratchpad|notepad)\b')
_PHOTO_WORDS = re.compile(r'\b(?:photo\s+frame|picture\s+frame|favorite\s+photo)\b')
_FOCUS_TIMER_WORDS = re.compile(r'\b(?:focus\s+timer|pomodoro\s+timer|sprint\s+timer)\b')
_TIME_PROGRESS_WORDS = re.compile(r'\b(?:year\s+progress|day\s+progress|month\s+progress|time\s+progress)\b')
_BATTERY_DEVICES_WORDS = re.compile(r'\b(?:device\s+batter(?:y|ies)|battery\s+(?:and|&)\s+devices|bluetooth\s+battery)\b')
_CALENDAR_WORDS = re.compile(r'\b(?:calendar|meetings?|appointments?|agenda|schedule|next event)\b')
_FOLDER_WORDS = re.compile(r'\b(?:folders?|downloads|documents|dropbox|drop zone|recent files)\b')
_BOOKMARK_WORDS = re.compile(r'\b(?:bookmark|where i left off|resume work|scene)\b')
_JOB_WORDS = re.compile(r'\b(?:builds?|jobs?|ci|activity|activities|exports?)\b')
# Topics whose widget shows what the owner types in, where the request may have meant something looked up.
STAND_IN_TOPICS = frozenset({'sports', 'trend'})


def _requested_chart_style(low: str) -> str | None:
    for style, words in (('bars', r'bar (?:chart|graph)s?|bars|histogram'),
                         ('line', r'line (?:chart|graph)s?|unfilled|plain line'),
                         ('area', r'area (?:chart|graph)s?|filled')):
        if re.search(rf'\b(?:{words})\b', low):
            return style
    return None


def _requested_gauge_style(low: str) -> str | None:
    if re.search(r'\b(?:dial|arc|speedometer)\b', low):
        return 'arc'
    return 'ring' if re.search(r'\brings?\b', low) else None


def _style_views(node: dict[str, Any], low: str) -> list[str]:
    """Apply chart and gauge shapes named in a prompt to every matching primitive."""
    styles = {'sparkline': _requested_chart_style(low), 'gauge': _requested_gauge_style(low)}
    style = styles.get(node.get('type', ''))
    changed = []
    if style and node.get('style') != style:
        node['style'] = style
        changed.append(f"Switched {node['type']} style to {style}")
    children = node.get('children')
    for child in children if isinstance(children, list) else []:
        if isinstance(child, dict):
            changed += _style_views(child, low)
    return changed


def _synthesize_gauge(text: str, low: str) -> tuple[dict[str, Any], str]:
    """A live gauge for this computer or a paired phone, or a gauge for a reading that the user enters."""
    if 'battery' in low and re.search(r'\b(?:phone|android|pixel|iphone|mobile)\b', low):
        return {
            'widget': 1,
            'name': 'Phone Battery',
            'description': 'Charge of your paired phone.',
            'sizes': ['small', 'wide', 'large'],
            'source': {'type': 'continuity.peer'},
            'grants': {'local_sources': ['continuity.peer']},
            'sample': {'device': 'Pixel 9', 'battery': 84, 'status': 'Connected · 5G'},
            'empty': 'Pair a phone in System Settings → Continuity',
            'view': {'type': 'column', 'gap': 6, 'children': [
                {'type': 'text', 'text': '$device', 'role': 'caption', 'tone': 'secondary', 'icon': 'phone', 'keep': 1},
                {'type': 'gauge', 'style': 'ring', 'current': '$battery', 'sublabel': '$status', 'tone': 'success', 'keep': 1},
            ]},
        }, 'Here is a battery gauge for your paired phone.'

    topics = [(name, symbol, key) for words, name, symbol, key in _TELEMETRY_TOPICS if words.search(low)]
    if not _OTHER_DEVICE.search(low):
        if len(topics) > 1 or _SYSTEM_WORDS.search(low):
            bundle = deepcopy(next(item['bundle'] for item in builtin_catalog() if item['template_id'] == 'system-telemetry'))
            return bundle, 'Here are live CPU and memory gauges for this computer, with its battery level.'
        if topics:
            name, symbol, key = topics[0]
            # A high charge is good, so a battery never escalates.
            look = {'tone': 'success'} if key == 'battery' else {'thresholds': dict(TELEMETRY_THRESHOLDS)}
            return {
                'widget': 1,
                'name': name,
                'description': text[:120],
                'sizes': ['small', 'wide', 'large'],
                'source': {'type': 'system.telemetry'},
                'grants': {},
                'sample': dict(TELEMETRY_SAMPLE),
                'empty': 'System readings unavailable',
                'view': {'type': 'column', 'gap': 6, 'children': [
                    {'type': 'text', 'text': name, 'role': 'caption', 'tone': 'secondary', 'icon': symbol, 'keep': 1},
                    {'type': 'gauge', 'style': 'ring', 'current': f'${key}_pct', 'sublabel': f'${key}_detail',
                     'keep': 1, **look},
                ]},
            }, f'Here is a live {name} gauge for this computer. It updates once a minute while visible.'

    title, icon = topics[0][:2] if topics else ('Quota' if re.search(r'\bquotas?\b', low) else 'Usage Gauge', 'chart')
    # "42 of 100", "42/100" or "68%" in the prompt becomes the first reading.
    number = r'(\d+(?:\.\d+)?)'
    pair = re.search(rf'{number}\s*(?:[kmgt]b)?\s*(?:/|of|out of)\s*{number}\s*([kmgt]b)?', low)
    percent = re.search(rf'{number}\s*(?:%|percent)', low)
    reading, limit, unit = pair.groups() if pair else (percent.group(1) if percent else '', '100', '')
    if float(limit) <= 0:
        reading, limit = '', '100'
    gauge = {'type': 'gauge', 'style': 'ring', 'current': '$settings.reading', 'max': '$settings.limit',
             'keep': 1}
    settings = {
        'reading': {'type': 'number', 'label': 'Reading', 'default': reading},
        'limit': {'type': 'number', 'label': 'Maximum', 'default': limit},
    }
    if pair or title in ('Quota', 'Usage Gauge'):
        # A counted amount reads as "42 of 100 GB"; the others read as a percentage.
        settings['unit'] = {'type': 'text', 'label': 'Unit', 'default': (unit or '').upper()}
        gauge.update({'value': '$settings.reading', 'sublabel': 'of {$settings.limit} {$settings.unit}'})
    if title == 'Battery':
        gauge['tone'] = 'success'       # a high charge is good, so it never escalates
    else:
        gauge['thresholds'] = {'warning': 0.75, 'danger': 0.90}
    return {
        'widget': 1,
        'name': title,
        'description': text[:120],
        'sizes': ['small', 'wide', 'large'],
        'source': {'type': 'none'},
        'grants': {},
        'settings': settings,
        'sample': {},
        'empty': 'No reading yet',
        'view': {'type': 'column', 'gap': 6, 'children': [
            {'type': 'text', 'text': title, 'role': 'caption', 'tone': 'secondary', 'icon': icon, 'keep': 1},
            gauge,
        ]},
    }, f'Here is a {title} gauge. It shows the reading you enter on its back; it does not look anything up.'


def _synthesize_trend(low: str, bundle: dict[str, Any]) -> tuple[dict[str, Any], str]:
    chart = bundle['view']['children'][-1]
    chart['style'] = _requested_chart_style(low) or 'area'
    settings, sample = bundle['settings'], bundle['sample']
    if re.search(r'\b(?:finances?|portfolio|stocks?|savings|revenue)\b', low):
        name, current, delta, series = 'Portfolio', '$2,450', '+12.4%', sample['series']
    elif re.search(r'\b(?:spending|expenses|budget)\b', low):
        name, current, delta, series = 'Spending', '$340', '-8%', [410, 380, 395, 360, 372, 370, 340]
    else:
        name, current, delta, series = 'Trend', '18', '+4', [9, 12, 11, 15, 13, 14, 18]
    bundle['name'] = name if name == 'Trend' else f'{name} Trend'
    settings['symbol_name']['default'] = name
    settings['current_val']['default'] = current
    settings['delta_note']['default'] = delta
    sample['series'] = series
    chart.update({'label': 'Sample', 'deltaTone': 'secondary', 'tone': 'accent'})
    return bundle, (f'Here is a {name.lower()} chart with example values. It shows what you enter on its back; '
                    'it does not look anything up.')


def _world_city(low: str) -> str:
    return next((label for key, (label, _, _, _) in WORLD_CITIES.items() if re.search(rf'\b{re.escape(key)}\b', low)), '')


def local_topics(prompt: str) -> list[str]:
    """The ready-made widgets a request matches, best first. Empty when none does."""
    low = (prompt or '').strip().lower()
    wants_python = re.search(r'\b(?:python|script)\b', low) is not None
    habit = _HABIT_WORDS.search(low) is not None
    storage = _STORAGE_WORDS.search(low) is not None
    gauge = (_GAUGE_WORDS.search(low) or _SYSTEM_WORDS.search(low)) is not None and 'countdown' not in low
    found = [
        ('gauge', gauge and not (wants_python or habit or storage)),
        ('analog_clock', _ANALOG_CLOCK_WORDS.search(low) is not None),
        ('month_calendar', _MONTH_CAL_WORDS.search(low) is not None),
        ('quick_note', _NOTE_WORDS.search(low) is not None),
        ('photo_frame', _PHOTO_WORDS.search(low) is not None),
        ('focus_timer', _FOCUS_TIMER_WORDS.search(low) is not None),
        ('time_progress', _TIME_PROGRESS_WORDS.search(low) is not None),
        ('battery_devices', _BATTERY_DEVICES_WORDS.search(low) is not None),
        ('weather', _WEATHER_WORDS.search(low) is not None and not wants_python),
        ('sports', _SPORTS_WORDS.search(low) is not None and not wants_python),
        ('countdown', _COUNTDOWN_WORDS.search(low) is not None and not wants_python),
        ('sky', bool(_world_city(low)) or _SKY_WORDS.search(low) is not None),
        ('calendar', _CALENDAR_WORDS.search(low) is not None),
        ('folder', _FOLDER_WORDS.search(low) is not None),
        ('bookmark', _BOOKMARK_WORDS.search(low) is not None),
        ('storage', storage),
        ('trend', _TREND_WORDS.search(low) is not None and not (wants_python or habit)),
        ('jobs', _JOB_WORDS.search(low) is not None),
        ('habit', habit and not wants_python),
    ]
    topics = [name for name, hit in found if hit]
    # A place name alone does not make a weather or countdown request a world clock.
    if 'sky' in topics and topics[0] != 'sky' and not _SKY_WORDS.search(low):
        topics.remove('sky')
    return topics


def synthesize_widget_locally(
    prompt: str,
    *,
    base_bundle: dict[str, Any] | None = None,
    base_source_py: str | None = None,
    home: dict[str, Any] | None = None,
) -> tuple[dict[str, Any], str | None, str] | None:
    """Build or change a widget from the ready-made set, without an assistant, in under 30 ms.

    `home` is My place, when the owner has set one. Returns None when the request matches nothing here.
    It never invents a widget to fill the gap.
    """
    text = (prompt or '').strip()
    low = text.lower()

    if base_bundle is not None:
        return _refine_existing_bundle_locally(text, json.loads(json.dumps(base_bundle)), base_source_py, home)

    topics = local_topics(text)
    if not topics:
        return None
    topic = topics[0]
    catalog = {item['template_id']: item for item in builtin_catalog()}
    wants_gauge = (_GAUGE_WORDS.search(low) or _SYSTEM_WORDS.search(low)) is not None and 'countdown' not in low

    if topic == 'gauge':
        bnd, summary = _synthesize_gauge(text, low)
        _style_views(bnd['view'], low)
        return bnd, None, summary

    if topic == 'analog_clock':
        if 'stacked' in low:
            tid = 'stacked-digital-clock'
        elif 'chronograph' in low:
            tid = 'studio-analog-clock'
        else:
            tid = 'scallop-clock'
        bnd = json.loads(json.dumps(catalog[tid]['bundle']))
        return bnd, None, f"Here is a {bnd['name']} widget synced to the minute."

    if topic == 'month_calendar':
        bnd = json.loads(json.dumps(catalog['month-calendar']['bundle']))
        return bnd, None, 'Here is a Month Calendar widget with event dots.'

    if topic == 'quick_note':
        bnd = json.loads(json.dumps(catalog['quick-note']['bundle']))
        return bnd, None, 'Here is a Quick Note scratchpad widget. Flip it to edit the note.'

    if topic == 'photo_frame':
        bnd = json.loads(json.dumps(catalog['photo-frame']['bundle']))
        return bnd, None, 'Here is a local Photo Frame widget.'

    if topic == 'focus_timer':
        bnd = json.loads(json.dumps(catalog['focus-timer']['bundle']))
        return bnd, None, 'Here is a Focus Timer ring widget.'

    if topic == 'time_progress':
        bnd = json.loads(json.dumps(catalog['day-year-progress']['bundle']))
        return bnd, None, 'Here is a Time Progress widget tracking day, month, and year.'

    if topic == 'battery_devices':
        bnd = json.loads(json.dumps(catalog['battery-devices']['bundle']))
        return bnd, None, 'Here is a Battery & Devices readout widget.'

    if topic == 'weather':
        place = widget_weather.place_from_prompt(text)
        units = widget_weather.units_from_prompt(text) or 'auto'
        bnd = widget_weather.bundle(place, units)
        if place:
            return bnd, None, f'Here is the weather for {place}, with a five-day forecast.'
        if home:
            return bnd, None, (f"Here is the weather for {home['name']}, your place in System Settings, with a "
                               'five-day forecast. Reply with a town to show somewhere else.')
        ask = 'Here is a weather widget. Which place should it show? Reply with a town or city, such as “Lisbon”.'
        if widget_weather.means_here(text):
            ask += f' To skip this question next time, set My place in {my_place.SETTINGS_PATH}.'
        return bnd, None, ask

    # 1. Sports / Soccer / Game / Match requests
    if topic == 'sports':
        bnd = json.loads(json.dumps(catalog['match-day']['bundle']))
        m_for = re.search(r'(?:for|between|of)\s+([A-Za-z0-9 &vs.-]{2,36})', text, re.IGNORECASE)
        team = m_for.group(1).strip().title() if m_for else 'Home vs Away'
        bnd['name'] = f'{team} Match'[:48]
        bnd['settings']['match']['default'] = team
        return bnd, None, (f'Here is a kickoff countdown for {team}. Set the kickoff time on its back; '
                           'it does not look up fixtures.')

    # 2. Countdown / Trip / Launch / Deadline / Birthday / Parcel
    if topic == 'countdown':
        bnd = json.loads(json.dumps(catalog['milestone-countdown']['bundle']))
        m_date = re.search(r'(\d{4}-\d{2}-\d{2})', text)
        m_days = re.search(r'in\s+(\d{1,3})\s+days?', low)
        if m_date:
            target_d = m_date.group(1)
        elif m_days:
            target_d = (date.today() + timedelta(days=int(m_days.group(1)))).isoformat()
        else:
            target_d = (date.today() + timedelta(days=14)).isoformat()
        title = 'Milestone'
        m_to = re.search(r'(?:to|until|for)\s+([A-Za-z0-9 \'&-]{2,36})', text, re.IGNORECASE)
        if m_to:
            cleaned = re.sub(r'\b(on|in)\s+\d+.*$', '', m_to.group(1), flags=re.IGNORECASE).strip()
            if cleaned:
                title = cleaned[:36].title()
        bnd['name'] = title
        bnd['settings']['event_title']['default'] = title
        bnd['settings']['target_date']['default'] = target_d
        bnd['sample']['event_title'] = title
        bnd['sample']['target_iso'] = target_d + 'T09:00:00'
        if 'day' in low and 'hour' not in low:
            bnd['view']['children'][2]['format'] = 'days'
            bnd['settings']['format']['default'] = 'days'
        if any(w in low for w in ('retire', 'disappear', 'finish', 'until it arrives')):
            bnd['until'] = {'type': 'countdown_reached', 'target_setting': 'target_date', 'auto_retire': True}
        return bnd, None, f'Here is a countdown to {title} on {target_d}.'

    # 3. World clock / Daylight / Sky / Timezone
    if topic == 'sky':
        bnd = json.loads(json.dumps(catalog['someones-sky']['bundle']))
        city_label = _world_city(low)
        if not city_label:
            return bnd, None, 'Here is a world clock with daylight. Set its city on the back.'
        bnd['name'] = f'{city_label} Sky'
        bnd['settings']['city']['default'] = city_label
        bnd['sample'].update(compute_solar_sky(city_label))
        return bnd, None, f'Here is a clock and daylight card for {city_label}. It works offline.'

    # 4. Calendar / Meeting / Schedule / Agenda
    if topic == 'calendar':
        bnd = json.loads(json.dumps(catalog['up-next-calendar']['bundle']))
        return bnd, None, 'Here is your next calendar event, with the ones after it.'

    # 5. Folder / Files / Downloads / Drop zone
    if topic == 'folder':
        bnd = json.loads(json.dumps(catalog['folder-watch']['bundle']))
        if 'download' in low:
            dl = str(Path.home() / 'Downloads')
            bnd['name'] = 'Downloads Watch'
            bnd['settings']['folder']['default'] = dl
            bnd['grants']['paths'] = [dl]
            bnd['sample']['folder_name'] = 'Downloads'
        return bnd, None, f'Here is {bnd["name"]}. It lists the newest files, and you can drop files on it.'

    # 6. Work Bookmark / Scene
    if topic == 'bookmark':
        bnd = json.loads(json.dumps(catalog['work-bookmark']['bundle']))
        return bnd, None, 'Here is a work bookmark. It saves your open windows and brings them back.'

    # 7. Disk / Storage / Build / System / Python custom calculator
    if topic == 'storage':
        bnd = json.loads(json.dumps(catalog['disk-instrument']['bundle']))
        _style_views(bnd['view'], low)
        return bnd, None, 'Here is a gauge of the free space on this computer.'

    if topic == 'trend':
        bnd, summary = _synthesize_trend(low, json.loads(json.dumps(catalog['watchlist-sparkline']['bundle'])))
        return bnd, None, summary

    if topic == 'jobs':
        bnd = json.loads(json.dumps(catalog['live-job-watcher']['bundle']))
        return bnd, None, 'Here are the jobs running on this desktop, such as exports and builds.'

    if topic == 'habit':
        bnd = json.loads(json.dumps(catalog['daily-question']['bundle']))
        subject = 'Daily Habit'
        unit = 'times'
        goal = 5
        if 'water' in low or 'glass' in low:
            subject, unit, goal = 'Water Intake', 'glasses', 8
        elif 'coffee' in low or 'espresso' in low:
            subject, unit, goal = 'Espresso Counter', 'cups', 3
        elif 'sleep' in low:
            subject, unit, goal = 'Slept 7+ hours?', 'nights', 7
        elif 'workout' in low or 'exercise' in low or 'fitness' in low:
            subject, unit, goal = 'Daily Movement', 'sessions', 5
        elif 'pomodoro' in low or 'focus' in low:
            subject, unit, goal = 'Focus Sprints', 'sprints', 4
        bnd['name'] = subject
        bnd['settings']['question']['default'] = subject
        bnd['settings']['unit']['default'] = unit
        bnd['settings']['goal']['default'] = goal
        bnd['sample']['question'] = subject
        bnd['sample']['unit'] = unit
        bnd['sample']['goal'] = goal
        if wants_gauge:
            # The dial replaces both the number and the linear bar, and stays in every size.
            title_row, controls, _progress, trend = bnd['view']['children']
            gauge = {'type': 'gauge', 'style': 'ring', 'current': '$count', 'max': '$goal', 'value': '$count',
                     'sublabel': 'of {$goal} {$unit}', 'tone': 'success', 'keep': 1}
            controls['children'] = controls['children'][1:]
            bnd['view']['children'] = [title_row, gauge, controls, trend]
        elif _TREND_WORDS.search(low):
            bnd['view']['children'][-1]['keep'] = 1     # the requested chart outlasts the goal bar
        _style_views(bnd['view'], low)
        return bnd, None, f'Here is a {subject} tracker with a +1 button and a seven-day trend.'
    return None


def _refine_existing_bundle_locally(
    prompt: str,
    bundle: dict[str, Any],
    source_py: str | None,
    home: dict[str, Any] | None = None,
) -> tuple[dict[str, Any], str | None, str] | None:
    """Apply the few changes that need no assistant. None when the request asks for something else."""
    low = prompt.lower()
    notes: list[str] = []

    if WidgetBroker._source_type(bundle) == widget_weather.SOURCE and isinstance(bundle.get('settings'), dict):
        fields = bundle['settings']
        place = widget_weather.place_from_prompt(prompt) or widget_weather.bare_place(prompt)
        units = widget_weather.units_from_prompt(prompt)
        if place and isinstance(fields.get('location'), dict):
            fields['location']['default'] = place
            bundle['sample'] = widget_weather.sample(place)
            notes.append(f'Now showing {place}')
        elif home and widget_weather.means_here(prompt) and isinstance(fields.get('location'), dict):
            fields['location']['default'] = ''
            bundle['sample'] = widget_weather.sample()
            notes.append(f"Now showing {home['name']}, your place in System Settings")
        if units and isinstance(fields.get('units'), dict):
            fields['units']['default'] = units
            notes.append(f'Switched to {units.title()}')
        if notes:
            return bundle, source_py, ' · '.join(notes) + '.'

    # Title rename
    m_title = re.search(r'(?:rename|title|call it|name it)\s+(?:to\s+)?["\']?([A-Za-z0-9 &:\'-]{2,40})["\']?', prompt, re.IGNORECASE)
    if m_title:
        new_name = m_title.group(1).strip()
        bundle['name'] = new_name
        for k in ('event_title', 'headline', 'question', 'symbol_name', 'mount_label'):
            if isinstance(bundle.get('settings', {}).get(k), dict):
                bundle['settings'][k]['default'] = new_name
            if isinstance(bundle.get('sample'), dict) and k in bundle['sample']:
                bundle['sample'][k] = new_name
        notes.append(f'Renamed to "{new_name}"')

    # Countdown unit switches ("make this days, not hours" / "show hours" / "show clock")
    def _walk(node: dict[str, Any]) -> None:
        if node.get('type') == 'countdown':
            if 'day' in low and ('not hour' in low or 'instead' in low or 'in day' in low or 'show day' in low):
                node['format'] = 'days'
                notes.append('Switched countdown format to days')
            elif 'hour' in low:
                node['format'] = 'hours'
                notes.append('Switched countdown format to hours')
            elif 'clock' in low or 'minute' in low:
                node['format'] = 'clock'
                notes.append('Switched countdown format to clock')
        for c in node.get('children', []) if isinstance(node.get('children'), list) else []:
            if isinstance(c, dict):
                _walk(c)

    if isinstance(bundle.get('view'), dict):
        _walk(bundle['view'])

        notes.extend(_style_views(bundle['view'], low))

    # Size tweaks
    if 'large' in low:
        if 'large' not in bundle.get('sizes', []):
            bundle.setdefault('sizes', []).append('large')
        bundle['preferred_size'] = 'large'
        notes.append('Set preferred size to Large (360×360)')
    elif 'wide' in low:
        if 'wide' not in bundle.get('sizes', []):
            bundle.setdefault('sizes', []).append('wide')
        bundle['preferred_size'] = 'wide'
        notes.append('Set preferred size to Wide (360×168)')
    elif 'small' in low or 'compact' in low:
        if 'small' not in bundle.get('sizes', []):
            bundle.setdefault('sizes', []).insert(0, 'small')
        bundle['preferred_size'] = 'small'
        notes.append('Set preferred size to Small (168×168)')

    # Add Reset button if requested
    if 'reset' in low and isinstance(bundle.get('view'), dict):
        children = bundle['view'].get('children')
        if isinstance(children, list):
            action_name = 'provider:reset' if source_py else 'state.reset'
            already = json.dumps(children).find('reset') >= 0
            if not already:
                children.append({
                    'type': 'button',
                    'label': 'Reset',
                    'style': 'outlined',
                    'action': action_name,
                    'keep': 2,
                })
                notes.append('Added Reset button')

    # Scene / Moment scoping
    m_scene = re.search(r'(?:only\s+in|bind\s+to|for)\s+(?:my\s+|the\s+)?([A-Za-z0-9_-]{2,24})\s+scene', prompt, re.IGNORECASE)
    if m_scene:
        sc = m_scene.group(1).strip()
        bundle['scene'] = sc
        notes.append(f'Scoped to "{sc}" scene')
    if 'external monitor' in low or 'big monitor' in low or 'external display' in low:
        bundle['moment'] = 'external_display'
        notes.append('Set moment trigger to external display')
    elif 'phone' in low and ('connect' in low or 'near' in low or 'paired' in low):
        bundle['moment'] = 'continuity_paired'
        notes.append('Set moment trigger to paired phone')

    # City update for world clock
    for city_key, (city_label, _, _, _) in WORLD_CITIES.items():
        if city_key in low and isinstance(bundle.get('settings', {}).get('city'), dict):
            bundle['settings']['city']['default'] = city_label
            bundle['name'] = f'{city_label} Sky'
            if isinstance(bundle.get('sample'), dict):
                bundle['sample'].update(compute_solar_sky(city_label))
            notes.append(f'Updated city to {city_label}')
            break

    if not notes:
        # Generic subtitle/tone refinement
        if any(t in low for t in ('green', 'success')):
            if isinstance(bundle.get('view', {}).get('children'), list):
                for c in bundle['view']['children']:
                    if isinstance(c, dict) and c.get('type') in ('number', 'countdown', 'progress', 'gauge', 'sparkline'):
                        c['tone'] = 'success'
            notes.append('Updated accent tone to success')
        elif any(t in low for t in ('warn', 'amber', 'gold')):
            if isinstance(bundle.get('view', {}).get('children'), list):
                for c in bundle['view']['children']:
                    if isinstance(c, dict) and c.get('type') in ('number', 'countdown', 'progress', 'gauge', 'sparkline'):
                        c['tone'] = 'warning'
            notes.append('Updated accent tone to warning')
        else:
            return None

    return bundle, source_py, ' · '.join(notes)


DRAFT_TIMEOUT_SECONDS = 240      # an assistant that has not answered by then is stopped
DRAFT_MESSAGE_LIMIT = 60
NO_ASSISTANT = ('I can make weather, clock, countdown, calendar, folder, habit and system widgets on my own. '
                'For anything else, connect an assistant in System Settings → Actions & AI, then ask again.')
NO_ASSISTANT_CHANGE = ('On my own I can rename a widget, change its size, countdown units, chart shape or city. '
                       'For other changes, connect an assistant in System Settings → Actions & AI.')


def draft_ideas(with_assistant: bool) -> list[dict[str, str]]:
    """Starting points shown before anything is drafted. Choosing one fills the request; it sends nothing."""
    trip = (date.today() + timedelta(days=60)).isoformat()
    ideas = [
        ('Weather', 'Weather and a five-day forecast for Lisbon'),
        ('Countdown', f'Count down the days to my trip on {trip}'),
        ('Water tracker', 'Track the glasses of water I drink each day'),
        ('This computer', 'CPU and memory gauges for this computer'),
    ]
    if with_assistant:
        ideas += [
            ('Exchange rate', 'What one US dollar is worth in euros today'),
            ('Earthquakes', 'The three strongest earthquakes in the world today'),
        ]
    return [{'label': label, 'prompt': prompt} for label, prompt in ideas]


def try_out_widget(bundle: dict[str, Any], source_py: str | None, fetcher: WidgetHttpFetcher,
                   state: dict[str, Any] | None = None, size: str = 'wide',
                   settings: dict[str, Any] | None = None, inputs: SourceInputs | None = None,
                   home: dict[str, Any] | None = None) -> dict[str, Any]:
    """Run a draft's live source once, with its default settings, the way a placed widget would.

    `inputs` is what the owner has agreed to supply (My place, keys) and `home` is My place for the
    ready-made weather. Returns `live` (whether it has a live source at all), then `data` and `state`, or a
    `notice` for the owner to act on, or a `problem` with `offline` telling the network's fault from the widget's.
    """
    settings = _effective_settings(bundle, settings or {})
    kind = WidgetBroker._source_type(bundle)
    state = dict(state or {})
    try:
        if kind == widget_weather.SOURCE:
            data, state = widget_weather.resolve(
                settings, state, lambda url: fetcher.fetch(url, list(widget_weather.HOSTS)), home)
        elif kind == 'python' and source_py:
            with tempfile.TemporaryDirectory(prefix='lumen-wdraft-') as folder:
                script = Path(folder) / 'source.py'
                script.write_text(source_py, encoding='utf-8')
                data, state = run_scripted_source(bundle, script, settings, state, fetcher,
                                                  payload={'widget_id': 'draft', 'size': size}, inputs=inputs)
        else:
            return {'live': False}
    except widget_weather.WeatherError as exc:
        return {'live': True, 'notice': str(exc)}
    except WidgetFetchError as exc:
        return {'live': True, 'problem': str(exc), 'offline': exc.offline}
    except (URLError, HTTPException, OSError) as exc:
        return {'live': True, 'problem': str(exc)[:220], 'offline': not isinstance(exc, HTTPError)}
    except Exception as exc:     # whatever the script raised, reported to its author
        return {'live': True, 'problem': str(exc)[:220], 'offline': False}
    return {'live': True, 'data': data, 'state': state}


@dataclass
class DraftJob:
    """One request the connected assistant is working on."""
    agent: str
    handle: Any
    phase: str = ''
    started: float = field(default_factory=time.time)


# ============================================================================
# Placed Widget Instance & Session Broker (`WidgetBroker`)
# ============================================================================

def _is_monitor_id(display_id: str) -> bool:
    return bool(display_id) and display_id != PRIMARY_DISPLAY_ID and not display_id.startswith(CONNECTOR_ID_PREFIX)


def _connector_order(name: str) -> list[tuple[int, int, str]]:
    # Natural order, so DP-2 sorts before DP-10.
    return [(0, int(part), '') if part.isdigit() else (1, 0, part) for part in re.findall(r'\d+|\D+', name)]


@dataclass
class PlacedWidget:
    widget_id: str
    bundle: dict[str, Any]
    size: str = 'small'
    output: str = ''      # last known connector, such as `HDMI-A-1`
    display_id: str = ''  # monitor identity that follows the display between ports
    x: int = 24
    y: int = 60
    workspace: int = 0  # -1 = all workspaces, 0..7 = specific desktop
    scene: str = ''      # '' = all scenes
    moment: str = 'always'
    visibility: str = 'desktop'  # 'desktop' | 'lock_screen' | 'both'
    flipped: bool = False
    settings: dict[str, Any] = field(default_factory=dict)
    state: dict[str, Any] = field(default_factory=dict)
    source_py: str | None = None
    last_good_data: dict[str, Any] | None = None
    last_updated_ts: float = 0.0
    last_error: str = ''
    last_fetch_offline: bool = False
    last_attempt_ts: float = 0.0  # a live source last tried to refresh, whether or not it answered
    notice: str = ''              # shown on the face in place of `empty` when the owner can fix the problem
    http_fetcher: WidgetHttpFetcher = field(default_factory=WidgetHttpFetcher)
    crash_count: int = 0
    saved_files: tuple[str, str | None] | None = field(default=None, repr=False)  # widget.json and source.py as last on disk
    refresh_queued: bool = False
    queued_read: Any = field(default=None, repr=False)
    refresh_again: bool = False     # it changed once more while it was being read
    occluded: bool = False
    completed: bool = False
    retired: bool = False
    wakeup_count: int = 0
    parked_display: bool = False  # its display is disconnected; derived, never stored
    # Home Screen item kind: 'widget' | 'app' | 'group'
    kind: str = 'widget'
    desktop_id: str = ''
    group_name: str = ''
    group_apps: list[str] = field(default_factory=list)
    # A removed widget's keys with the host each goes to, until Undo or the end of the session.
    held_secrets: dict[str, tuple[str, str]] = field(default_factory=dict)

    @classmethod
    def from_record(cls, entry: dict[str, Any], bundle: dict[str, Any], source_py: str | None = None) -> PlacedWidget:
        raw_kind = str(entry.get('kind') or 'widget')
        kind = raw_kind if raw_kind in ITEM_KINDS else 'widget'
        default_size = 'icon' if kind in ('app', 'group') else (bundle.get('sizes') or ['small'])[0]
        raw_apps = entry.get('group_apps')
        group_apps = [str(a) for a in raw_apps if isinstance(a, str) and a.strip()] if isinstance(raw_apps, list) else []
        raw_vis = str(entry.get('visibility') or bundle.get('visibility') or 'desktop')
        vis = raw_vis if raw_vis in VISIBILITY_SCOPES else 'desktop'
        if _widget_is_private(bundle):
            vis = 'desktop'
        return cls(
            widget_id=str(entry.get('widget_id') or '').strip(),
            bundle=bundle,
            size=entry.get('size') if entry.get('size') in ITEM_SIZE_DIMENSIONS else default_size,
            output=str(entry.get('output') or ''),
            display_id=str(entry.get('display_id') or ''),
            x=int(entry.get('x', 24)),
            y=int(entry.get('y', 60)),
            workspace=int(entry.get('workspace', -1)),
            scene=str(entry.get('scene') or ''),
            moment=str(entry.get('moment') or bundle.get('moment') or 'always'),
            visibility=vis,
            settings=dict(entry.get('settings') or {}),
            state=dict(entry.get('state') or {}),
            source_py=source_py,
            completed=bool(entry.get('completed', False)),
            retired=bool(entry.get('retired', False)),
            kind=kind,
            desktop_id=str(entry.get('desktop_id') or ''),
            group_name=str(entry.get('group_name') or ''),
            group_apps=group_apps,
        )

    def to_record(self) -> dict[str, Any]:
        rec: dict[str, Any] = {
            'widget_id': self.widget_id,
            'size': self.size,
            'output': self.output,
            'display_id': self.display_id,
            'x': self.x,
            'y': self.y,
            'workspace': self.workspace,
            'scene': self.scene,
            'moment': self.moment,
            # Whatever a caller or an older bundle left under a key's name, it is never written to disk.
            'settings': {key: value for key, value in self.settings.items() if key not in secret_settings(self.bundle)},
            'state': self.state,
            'completed': self.completed,
            'retired': self.retired,
        }
        if self.kind != 'widget':
            rec['kind'] = self.kind
        if self.visibility != 'desktop':
            rec['visibility'] = self.visibility
        if self.desktop_id:
            rec['desktop_id'] = self.desktop_id
        if self.kind == 'group':
            rec['group_name'] = self.group_name
            rec['group_apps'] = list(self.group_apps)
        return rec


class ActiveWindowTracker:
    """Tracks foreground app durations from compositor window focus events."""

    def __init__(
        self,
        store_path: Path | None,
        *,
        resolver: Any = None,
        clock: Callable[[], float] | None = None,
    ) -> None:
        self._store_path = store_path
        self._resolver = resolver
        self._clock = clock or time.time
        self._days: dict[str, dict[str, Any]] = {}
        self._active_app: str | None = None
        self._active_since: float | None = None
        self._last_flush_ts: float = 0.0
        self._saved_at: float = 0.0
        self._has_live_events: bool = False
        self._load()

    @property
    def active_app(self) -> str | None:
        return self._active_app

    @property
    def has_live_data(self) -> bool:
        return self._has_live_events or bool(self._days)

    @staticmethod
    def _valid_day_key(raw: Any) -> str | None:
        key = str(raw or '').strip()
        if not re.fullmatch(r'\d{4}-\d{2}-\d{2}', key):
            return None
        try:
            date.fromisoformat(key)
        except ValueError:
            return None
        return key

    def _load(self) -> None:
        if self._store_path is None or not self._store_path.is_file():
            return
        try:
            payload = json.loads(self._store_path.read_text(encoding='utf-8'))
        except (OSError, ValueError):
            return
        if not isinstance(payload, dict) or not isinstance(payload.get('days'), dict):
            return
        days: dict[str, dict[str, Any]] = {}
        for raw_key, raw_day in payload['days'].items():
            dkey = self._valid_day_key(raw_key)
            if dkey is None or not isinstance(raw_day, dict):
                continue
            raw_apps = raw_day.get('apps_seconds')
            if not isinstance(raw_apps, dict):
                continue
            cleaned: dict[str, float] = {}
            for app_name, raw_sec in raw_apps.items():
                name = str(app_name or '').strip()[:24]
                if not name or isinstance(raw_sec, bool):
                    continue
                try:
                    sec = float(raw_sec)
                except (TypeError, ValueError):
                    continue
                if math.isfinite(sec) and sec > 0:
                    cleaned[name] = sec
            if cleaned:
                days[dkey] = {'apps_seconds': cleaned}
        self._days = self._prune_days(days)

    @staticmethod
    def _prune_days(days: dict[str, dict[str, Any]]) -> dict[str, dict[str, Any]]:
        keys = sorted(days.keys())
        if len(keys) <= SCREEN_TIME_MAX_DAYS:
            return days
        keep = set(keys[-SCREEN_TIME_MAX_DAYS:])
        return {k: v for k, v in days.items() if k in keep}

    @staticmethod
    def _apps_from_seconds(sec_map: dict[str, float]) -> tuple[int, list[dict[str, Any]]]:
        total_min = int(round(sum(sec_map.values()) / 60.0)) if sec_map else 0
        apps: list[dict[str, Any]] = []
        for name, secs in sec_map.items():
            mins = int(round(secs / 60.0))
            if mins > 0:
                apps.append({'name': name[:24], 'minutes': mins})
        apps.sort(key=lambda entry: (-entry['minutes'], entry['name'].lower()))
        return max(0, total_min), apps[:8]

    def _save(self, now_ts: float) -> None:
        self._saved_at = now_ts
        if self._store_path is None:
            return
        self._days = self._prune_days(self._days)
        today_key = datetime.fromtimestamp(now_ts).astimezone().date().isoformat()
        existing: dict[str, Any] = {}
        if self._store_path.is_file():
            try:
                loaded = json.loads(self._store_path.read_text(encoding='utf-8'))
                if isinstance(loaded, dict):
                    existing = loaded
            except (OSError, ValueError):
                existing = {}
        preserved_keys = (
            'goal_hours', 'active_range', 'streak_days',
            'today_focus_minutes', 'focus_sessions_today', 'streak_extended_today',
        )
        payload: dict[str, Any] = {k: existing[k] for k in preserved_keys if k in existing}
        today_secs = (self._days.get(today_key) or {}).get('apps_seconds') or {}
        today_minutes, today_apps = self._apps_from_seconds(today_secs)
        payload.update({
            'version': 2,
            'date': today_key,
            'today_minutes': today_minutes,
            'today_apps': today_apps,
            'days': self._days,
        })
        try:
            self._store_path.parent.mkdir(parents=True, exist_ok=True)
            _atomic_write_private(self._store_path, json.dumps(payload, indent=2).encode('utf-8'))
        except OSError:
            pass

    def _extract_app_name(self, win: dict[str, Any]) -> str | None:
        if win.get('minimized'):
            return None
        app_id = str(win.get('app_id') or '').strip()
        if app_id in SCREEN_TIME_IGNORED_APP_IDS:
            return None
        title = str(win.get('title') or '').strip()
        instance = str(win.get('instance') or '').strip()
        if self._resolver is not None and callable(getattr(self._resolver, 'display_name', None)):
            try:
                resolved = str(self._resolver.display_name(app_id, title, instance) or '').strip()
                if resolved:
                    return resolved[:24]
            except Exception:
                pass
        raw = app_id or instance or title
        if not raw:
            return None
        if raw.endswith('.desktop'):
            raw = raw[:-8]
        if '.' in raw:
            raw = raw.rsplit('.', 1)[-1]
        if raw.startswith('Lumen') and len(raw) > 5 and raw[5].isupper():
            raw = raw[5:]
        if raw and raw == raw.lower():
            raw = raw.capitalize()
        raw = raw.strip()
        return raw[:24] if raw else None

    @staticmethod
    def _add_span_into(
        days: dict[str, dict[str, Any]], app_name: str, start_ts: float, end_ts: float,
    ) -> float:
        delta = end_ts - start_ts
        if delta <= 0:
            return 0.0
        delta = min(delta, float(SCREEN_TIME_MAX_SPAN_SEC))
        cursor = end_ts - delta
        while cursor < end_ts:
            dt = datetime.fromtimestamp(cursor).astimezone()
            next_day = (dt + timedelta(days=1)).replace(hour=0, minute=0, second=0, microsecond=0)
            seg_end = min(end_ts, next_day.timestamp())
            if seg_end <= cursor:
                break
            dkey = dt.date().isoformat()
            apps_map = days.setdefault(dkey, {'apps_seconds': {}})['apps_seconds']
            apps_map[app_name] = float(apps_map.get(app_name, 0.0)) + (seg_end - cursor)
            cursor = seg_end
        return delta

    def _credit_span(self, app_name: str, start_ts: float, end_ts: float) -> float:
        credited = self._add_span_into(self._days, app_name, start_ts, end_ts)
        if credited > 0:
            self._days = self._prune_days(self._days)
        return credited

    def on_windows_changed(self, windows: list[dict[str, Any]], *, now_ts: float | None = None) -> bool:
        now = float(self._clock() if now_ts is None else now_ts)
        focused = next(
            (w for w in (windows or ()) if isinstance(w, dict) and w.get('focused') and not w.get('minimized')),
            None,
        )
        new_app = self._extract_app_name(focused) if focused is not None else None
        self._has_live_events = True
        if new_app != self._active_app:
            credited = 0.0
            if self._active_app is not None and self._active_since is not None:
                credited = self._credit_span(self._active_app, self._active_since, now)
            self._active_app = new_app
            self._active_since = now if new_app is not None else None
            self._last_flush_ts = now
            # Going back and forth between windows is counted at once and written now and then.
            if credited > 0 and (not self._saved_at or now - self._saved_at >= SCREEN_TIME_ROLLUP_SEC / 4):
                self._save(now)
            return True
        if (
            self._active_app is not None
            and self._active_since is not None
            and (now - self._last_flush_ts) >= SCREEN_TIME_ROLLUP_SEC
        ):
            credited = self._credit_span(self._active_app, self._active_since, now)
            self._active_since = now
            self._last_flush_ts = now
            if credited > 0:
                self._save(now)
            return True
        return False

    def flush(self, *, now_ts: float | None = None) -> bool:
        if self._active_app is None or self._active_since is None:
            return False
        now = float(self._clock() if now_ts is None else now_ts)
        credited = self._credit_span(self._active_app, self._active_since, now)
        self._active_since = now
        self._last_flush_ts = now
        if credited > 0:
            self._save(now)
            return True
        return False

    def pause(self, *, now_ts: float | None = None) -> bool:
        now = float(self._clock() if now_ts is None else now_ts)
        credited = 0.0
        if self._active_app is not None and self._active_since is not None:
            credited = self._credit_span(self._active_app, self._active_since, now)
        self._active_app = None
        self._active_since = None
        self._last_flush_ts = now
        if credited > 0:
            self._save(now)
            return True
        return False

    def reset_today(self, *, now_ts: float | None = None) -> None:
        now = float(self._clock() if now_ts is None else now_ts)
        today_key = datetime.fromtimestamp(now).astimezone().date().isoformat()
        self._days[today_key] = {'apps_seconds': {}}
        if self._active_app is not None:
            self._active_since = now
            self._last_flush_ts = now
        self._save(now)

    def snapshot(self, *, now_ts: float | None = None) -> dict[str, Any]:
        now = float(self._clock() if now_ts is None else now_ts)
        days_copy: dict[str, dict[str, Any]] = {
            k: {'apps_seconds': dict(v.get('apps_seconds') or {})}
            for k, v in self._days.items()
        }
        if self._active_app is not None and self._active_since is not None and now > self._active_since:
            self._add_span_into(days_copy, self._active_app, self._active_since, now)
        today_date = datetime.fromtimestamp(now).astimezone().date()
        today_key = today_date.isoformat()
        yday_key = (today_date - timedelta(days=1)).isoformat()

        def _bucket(sec_map: dict[str, float]) -> dict[str, Any]:
            mins, apps = self._apps_from_seconds(sec_map)
            return {'minutes': mins, 'apps': apps}

        today_obj = _bucket((days_copy.get(today_key) or {}).get('apps_seconds') or {})
        yday_entry = days_copy.get(yday_key)
        yday_obj = _bucket(yday_entry['apps_seconds']) if yday_entry and yday_entry.get('apps_seconds') else None

        week_keys = [(today_date - timedelta(days=offset)).isoformat() for offset in range(7)]
        present_days = [
            k for k in week_keys
            if k in days_copy and (days_copy[k].get('apps_seconds') or {})
        ]
        if present_days:
            day_count = len(present_days)
            totals: dict[str, float] = {}
            for dkey in present_days:
                for name, secs in days_copy[dkey]['apps_seconds'].items():
                    totals[name] = totals.get(name, 0.0) + float(secs)
            avg_map = {name: secs / day_count for name, secs in totals.items()}
            week_obj: dict[str, Any] | None = _bucket(avg_map)
        else:
            week_obj = None

        return {
            'has_live_data': self.has_live_data,
            'active_app': self._active_app,
            'date': today_key,
            'today': today_obj,
            'yesterday': yday_obj,
            'week': week_obj,
        }


class WidgetBroker:
    """Session-wide Desktop Widgets broker, event scheduler & native UI socket bridge."""

    def __init__(
        self,
        desktop: Any = None,
        *,
        root: Path | None = None,
        out_dir: Path | None = None,
        theme: str = '',
        personal: bool = True,
        widgets_dir: Path | None = None,
        runtime_dir: Path | None = None,
        home_dir: Path | None = None,
        secrets: Any = None,
    ) -> None:
        self.desktop = desktop
        self.root = root or Path('/')
        self.out_dir = out_dir or Path('/out')
        self.theme = theme
        self.personal = personal
        self.secrets = secrets if secrets is not None else widget_secrets.open_store(personal)
        self.home_dir = Path(home_dir) if home_dir is not None else Path.home()
        self.telemetry = SystemTelemetry()
        self.widgets_dir = widgets_dir or default_widgets_dir()
        self.runtime_dir = runtime_dir or default_runtime_dir()
        xdg_runtime = os.environ.get('XDG_RUNTIME_DIR')
        self._pending_dirs = {self.runtime_dir}
        if runtime_dir is None and xdg_runtime:
            self._pending_dirs.add(Path(xdg_runtime))
        self.socket_path = self.runtime_dir / SOCKET_FILENAME

        self._lock = threading.RLock()
        self._placed: dict[str, PlacedWidget] = {}
        self._removed_undo: list[PlacedWidget] = []
        self._active_scene: str = ''
        self._quick_peek: bool = False
        self._desktop_enabled: bool = True
        self._studio_open: bool = False
        self._studio_mode: str = 'browse'  # 'browse' | 'create' | 'installed'
        self._wallpaper_drop_active: bool = False
        self._wallpaper_drop_paths: list[str] = []
        self._wallpaper_drop_until: float = 0.0
        self._wallpaper_drop_timer: int | threading.Timer | None = None
        self._wallpaper_drag_monitor: Any = None
        self._mpris_bus: Any = None
        self._mpris_subscriptions: list[int] = []
        self._upower_bus: Any = None
        self._upower_subscriptions: list[int] = []
        self._upower_unavailable: bool = False
        self._mail_monitors: dict[str, Any] = {}
        self._screen_time_tracker = ActiveWindowTracker(
            self._screen_time_store_path(),
            resolver=getattr(getattr(self.desktop, 'switcher', None), 'resolver', None),
        )
        self._net_guard = widget_network.NetworkGuard()
        self._rss_provider = widget_network.RssFeedProvider(
            self._net_guard, self._widget_cache_path('news-rss-cache.json'),
        )
        self._stocks_service = widget_network.StocksQuoteService(
            self._net_guard, self._widget_cache_path('stocks-finance-cache.json'),
        )
        self._gemini_provider: Any = None
        self._gemini_live_enabled: bool = False
        self._gemini_api_key: str = ''
        self._gemini_endpoint: str = ''
        self._network_futures: dict[str, Any] = {}
        self._continuity_hook: tuple[Any, Any, Any] | None = None
        self._continuity_attach_id = 0
        self._continuity_refresh_id = 0

        # Create My Widget. Nothing is drafted until the owner asks for something.
        self._draft_bundle: dict[str, Any] | None = None
        self._draft_source_py: str | None = None
        self._draft_size: str = 'wide'
        self._draft_flipped: bool = False
        self._draft_editing_id: str = ''
        self._draft_messages: list[dict[str, str]] = []
        self._draft_validation: dict[str, Any] = {}
        self._draft_provider_stamp: str = ''
        self._draft_trusted = False          # the owner asked for it here, so its preview may read live data
        self._draft_settings: dict[str, Any] = {}   # what the owner set on the placed widget being edited
        # Keys typed for the draft, each with the host it was typed for. They reach the keyring when it is added.
        self._draft_secrets: dict[str, tuple[str, str]] = {}
        self._draft_data: dict[str, Any] | None = None
        self._draft_state: dict[str, Any] = {}
        self._draft_notice = ''
        self._draft_loading = False
        self._draft_serial = 0               # moves with every change to the draft; stale results are dropped
        self._draft_job: DraftJob | None = None
        self._draft_adding = False      # its keys are on their way to the keyring
        self._draft_fetcher = WidgetHttpFetcher()
        self._draft_undo: list[tuple[dict[str, Any], str | None, str, str, bool]] = []
        self._draft_redo: list[tuple[dict[str, Any], str | None, str, str, bool]] = []

        self._executor = ThreadPoolExecutor(max_workers=4, thread_name_prefix='lumen-widget')
        self._keys_executor = ThreadPoolExecutor(max_workers=1, thread_name_prefix='lumen-widget-keys')
        self._online_events: list[dict[str, Any]] = []
        self._online_reading = False
        self._online_read_again = False
        self._server_sock: socket.socket | None = None
        self._clients: list[socket.socket] = []
        self._presentation_hidden = False
        self._send_lock = threading.Lock()
        self._host_proc: subprocess.Popen[bytes] | None = None
        self._host_crashes: list[float] = []
        self._stopping = False
        self._stop_event = threading.Event()
        self._accept_thread: threading.Thread | None = None
        self._minute_timer_id: int = 0
        self._second_timer_id: int = 0
        self._polled_timer_id: int = 0
        self._polled_next_due: dict[str, float] = {}
        self._catalog_preview_state: dict[str, dict[str, Any]] = {}
        self._catalog_preview_cache: dict[str, tuple[tuple[Any, ...], dict[str, Any]]] = {}
        self._catalog_registry_sig: tuple[int, int] | None = None
        self._plugin_registry = PLUGIN_REGISTRY
        self._trigger_timer_id: int = 0
        self._file_monitors: dict[str, Any] = {}
        self._out_monitor: Any = None
        self._session_geometry: dict[int, list[int]] = {}
        self._debounce_timers: dict[str, float] = {}
        self._surface_commit_serial: int = 0
        self._expanded_group_id: str = ''
        self._drag_item_id: str = ''
        self._drag_external_key: str = ''
        self._drag_base_positions: dict[str, tuple[int, int, str, int]] = {}
        self._drag_preview_positions: dict[str, tuple[int, int]] = {}
        self._drag_merge_target_id: str = ''
        self._drag_output: str = ''
        self._drag_dock_target: dict[str, Any] | None = None
        self._ws_listener: Callable[[dict[str, Any]], None] | None = None
        self._last_ws_count: int = 1
        self._focus_timer_running: bool = False
        self._focus_timer_end: float = 0.0
        self._focus_timer_total: int = 25 * 60

        # Output inventory, refreshed only at startup and on display changes.
        self.output_provider: Callable[[], list[dict[str, Any]]] | None = None
        self._outputs: list[dict[str, Any]] = []
        self._outputs_known = False  # False: headless placeholder, never park or move against it
        self._outputs_sized = False  # False: connector names only, sizes are guesses
        self._outputs_serial = 0
        self._outputs_timer_id = 0
        self._host_outputs: list[str] = []
        self._shown_placement = ''  # placement display in the last published state
        self._display_signals: list[tuple[Any, int]] = []

        self._load_persisted()
        self._apply_outputs(self._outputs_serial, self._query_display_heads())
        self._start_socket_server()
        self._arm_triggers()
        if self.desktop is not None and not self._attach_continuity_updates() and GLib is not None:
            # The shell constructs Continuity just after WidgetBroker.
            self._continuity_attach_id = GLib.idle_add(self._attach_continuity_after_startup)
        if self._placed:
            self._refresh_all_visible(reason='startup')
            self._ensure_host_process()
        self._drain_trigger_files()

    # ------------------------------------------------------------------
    # Lifecycle, Purposeful Lifetime & Lock Checks
    # ------------------------------------------------------------------

    def is_locked(self) -> bool:
        return (self.runtime_dir / 'locked').exists()

    def _active_visible_widgets(self) -> list[PlacedWidget]:
        with self._lock:
            if not self._widgets_shown():
                return []
            if self.is_locked():
                return [
                    w for w in self._placed.values()
                    if not w.retired and not self._is_private_widget(w) and self._matches_context(w)
                ]
            return [w for w in self._placed.values() if not w.retired and self._matches_context(w)]

    def _widgets_shown(self) -> bool:
        return self._desktop_enabled or self._quick_peek

    def _is_private_widget(self, w: PlacedWidget) -> bool:
        return _widget_is_private(w.bundle)

    def _matches_context(self, w: PlacedWidget) -> bool:
        if w.parked_display:
            return False
        # Workspace check
        if w.workspace >= 0 and self.desktop is not None and getattr(self.desktop, 'workspaces', None):
            if int(self.desktop.workspaces.active) != w.workspace:
                return False
        # Scene check
        eff_scene = (w.scene or str(w.bundle.get('scene') or '')).strip()
        if eff_scene and eff_scene.lower() != self._active_scene.lower():
            return False
        # Moment check
        eff_moment = (w.moment or str(w.bundle.get('moment') or 'always')).strip()
        if eff_moment == 'external_display':
            if self._output_count() < 2:
                return False
        elif eff_moment == 'continuity_paired':
            if not self._has_paired_continuity_peer():
                return False
        return True

    def _output_count(self) -> int:
        return max(len(self._outputs), len(getattr(self.desktop, 'views', None) or ()))

    # ------------------------------------------------------------------
    # Display Inventory & Per-Display Widget Bays
    # ------------------------------------------------------------------

    def list_active_outputs(self) -> list[dict[str, Any]]:
        """Connected displays in order, primary first. Served from cache."""
        with self._lock:
            return [dict(out) for out in self._outputs]

    def set_mock_outputs(self, outputs: list[dict[str, Any]] | None) -> None:
        """Replace the live display query for tests. `None` restores it."""
        self.output_provider = None if outputs is None else (lambda: outputs)
        self._outputs_known = False
        self.refresh_outputs()

    def _query_display_heads(self) -> list[Any] | None:
        """Ask the compositor for its displays. Touches no shell state, so it may run on a worker."""
        if self.output_provider is not None or getattr(self.desktop, 'views', None) is None:
            return None  # Mocked or headless: never reach for a live compositor.
        try:
            import displays
            return [head for head in displays.WlrRandrBackend(timeout=2.0).query() if head.enabled]
        except Exception:  # no wlr-randr, no compositor or unreadable output
            return None

    def refresh_outputs(self) -> None:
        with self._lock:
            self._outputs_serial += 1
            serial = self._outputs_serial
        if self.output_provider is not None or getattr(self.desktop, 'views', None) is None or GLib is None:
            if self._apply_outputs(serial, self._query_display_heads()):
                self.publish_state()
            return

        def finish(heads: list[Any] | None) -> bool:
            if self._apply_outputs(serial, heads):
                self.publish_state()
            return False

        threading.Thread(target=lambda: GLib.idle_add(finish, self._query_display_heads()),
                         name='lumen-widgets-outputs', daemon=True).start()

    def _on_display_topology_changed(self, *_args: Any) -> None:
        # One dock or mode change arrives as a burst of signals.
        if self._outputs_timer_id:
            GLib.source_remove(self._outputs_timer_id)
        self._outputs_timer_id = GLib.timeout_add(OUTPUT_SETTLE_MS, self._on_display_topology_settled)

    def _on_display_topology_settled(self) -> bool:
        self._outputs_timer_id = 0
        self.refresh_outputs()
        return False

    def _watch_display_topology(self) -> None:
        if getattr(self.desktop, 'views', None) is None:
            return
        try:
            import gi
            gi.require_version('Gdk', '3.0')
            from gi.repository import Gdk
        except (ImportError, ValueError):
            return
        for source, signals in (
            (Gdk.Display.get_default(), ('monitor-added', 'monitor-removed')),
            (Gdk.Screen.get_default(), ('monitors-changed', 'size-changed')),
        ):
            if source is not None:
                for name in signals:
                    self._display_signals.append((source, source.connect(name, self._on_display_topology_changed)))

    def _build_outputs(self, heads: list[Any] | None) -> tuple[list[dict[str, Any]], bool, bool]:
        """Return `(outputs, known, sized)` from the best source available."""
        raw: list[dict[str, Any]] = []
        sized = True
        if self.output_provider is not None:
            raw = [dict(out) for out in self.output_provider()]
        elif heads:
            import displays
            for head in heads:
                width, height = head.logical_size()
                internal = displays.is_internal_connector(head.name)
                raw.append({
                    'name': head.name,
                    'display_id': (displays.device_key(head) if head.device_identity()[0] != 'connector' else ''),
                    'label': 'Built-in Display' if internal else head.short_label(),
                    'width': width, 'height': height, 'x': head.x, 'y': head.y, 'internal': internal,
                })
            raw.sort(key=lambda out: (not out['internal'], out['x'], out['y'], _connector_order(out['name'])))
        elif self._host_outputs:
            locate = getattr(self.desktop, 'monitor_for_output', None)
            for name in self._host_outputs:
                monitor = locate(name) if locate is not None else None
                if monitor is None:
                    sized = False
                    raw.append({'name': name})
                else:
                    geom = monitor.get_geometry()
                    raw.append({'name': name, 'width': geom.width, 'height': geom.height, 'x': geom.x, 'y': geom.y})

        outputs: dict[str, dict[str, Any]] = {}
        labels = [str(out.get('label') or '') for out in raw]
        for out in sorted(raw, key=lambda item: not item.get('primary')):
            name = str(out.get('name') or '')
            if not name or name in outputs:
                continue
            label = str(out.get('label') or name)
            outputs[name] = {
                'name': name,
                'display_id': str(out.get('display_id') or CONNECTOR_ID_PREFIX + name),
                'label': f'{label} ({name})' if labels.count(label) > 1 else label,
                'width': int(out.get('width') or DEFAULT_OUTPUT_SIZE[0]),
                'height': int(out.get('height') or DEFAULT_OUTPUT_SIZE[1]),
                'x': int(out.get('x') or 0),
                'y': int(out.get('y') or 0),
                'primary': not outputs,
            }
        if outputs:
            return list(outputs.values()), True, sized

        width, height = DEFAULT_OUTPUT_SIZE
        for monitor in getattr(self.desktop, 'views', None) or ():
            geom = monitor.get_geometry()
            width, height = geom.width, geom.height
            break
        return [{'name': '', 'display_id': PRIMARY_DISPLAY_ID, 'label': 'Desktop', 'width': width, 'height': height,
                 'x': 0, 'y': 0, 'primary': True}], False, False

    def _apply_outputs(self, serial: int, heads: list[Any] | None) -> bool:
        """Adopt a display inventory and rebind widget bays. Returns True if anything changed."""
        with self._lock:
            if self._stopping or serial != self._outputs_serial:
                return False
            outputs, known, sized = self._build_outputs(heads)
            if self._outputs_known and not known:
                return False  # Every display is asleep or the query failed. Keep the last answer.
            changed = outputs != self._outputs
            self._outputs, self._outputs_known, self._outputs_sized = outputs, known, sized
            parked_before = {w.widget_id for w in self._placed.values() if w.parked_display}
            if self._bind_widget_bays():
                self._save_registry()
                changed = True
            parked = {w.widget_id for w in self._placed.values() if w.parked_display}
        if changed or parked != parked_before:
            self.compute_occlusion()
            if self._quick_peek:  # Peek clears occlusion without a refresh.
                for wid in parked_before - parked:
                    self._refresh_widget(self._placed[wid], reason='revealed')
            self._schedule_next_minute_tick()
        if parked != parked_before:
            if self._server_sock is not None:  # Startup spawns the host once its socket is listening.
                self._ensure_host_process()
            changed = True
        return changed

    def _live_output(self, name: str, display_id: str = '') -> dict[str, Any] | None:
        """The connected display for a saved bay, or None while it is disconnected."""
        if _is_monitor_id(display_id):
            same = [out for out in self._outputs if out['display_id'] == display_id]
            if same:
                return next((out for out in same if out['name'] == name), same[0])
        elif not name and display_id.startswith(CONNECTOR_ID_PREFIX):
            name = display_id[len(CONNECTOR_ID_PREFIX):]
        if not name:
            return None if _is_monitor_id(display_id) else self._outputs[0]
        out = next((out for out in self._outputs if out['name'] == name), None)
        # A different known monitor in the same port is not this bay's display.
        if out is not None and _is_monitor_id(display_id) and _is_monitor_id(out['display_id']):
            return None
        return out

    def _assign_output(self, w: PlacedWidget, out: dict[str, Any]) -> None:
        w.parked_display = False
        if not self._outputs_known:
            return
        w.output = out['name']
        # Keep a monitor identity while the port cannot report one.
        if _is_monitor_id(out['display_id']) or not _is_monitor_id(w.display_id):
            w.display_id = out['display_id']

    def _bind_widget_bays(self) -> bool:
        """Bind each widget to its connected display and park the rest. Returns True if records changed."""
        if not self._outputs_known:
            return False
        placed = [w for w in self._placed.values() if not w.retired]
        before = [(w.output, w.display_id, w.x, w.y) for w in placed]

        # Identical monitors can share one identity. Keep every bay whose connector
        # is still live, then pair moved bays with free connectors in port order.
        twins: dict[tuple[str, str], dict[str, Any] | None] = {}
        for did in {w.display_id for w in placed if _is_monitor_id(w.display_id)}:
            free = {out['name']: out for out in self._outputs if out['display_id'] == did}
            if not free:
                continue
            bays = {w.output for w in placed if w.display_id == did and w.output}
            for name in bays & free.keys():
                twins[did, name] = free.pop(name)
            moved = sorted((name for name in bays if (did, name) not in twins), key=_connector_order)
            targets = sorted(free.values(), key=lambda out: _connector_order(out['name']))
            for i, name in enumerate(moved):
                twins[did, name] = targets[i] if i < len(targets) else None

        for w in placed:
            key = (w.display_id, w.output)
            out = twins[key] if key in twins else self._live_output(w.output, w.display_id)
            if out is None:
                w.parked_display = True
            else:
                self._assign_output(w, out)
        if self._outputs_sized:
            self._fit_widgets(placed)
        return before != [(w.output, w.display_id, w.x, w.y) for w in placed]

    def _fit_widgets(self, placed: list[PlacedWidget]) -> None:
        """Pull widgets inside a display that is now smaller, without stacking them."""
        for w in placed:
            if w.parked_display:
                continue
            min_x, min_y, max_x, max_y = self._grid_bounds(w.size, w.output)
            if min_x <= w.x <= max_x and min_y <= w.y <= max_y:
                continue
            w.x, w.y = self.snap_position(w.x, w.y, w.size, output=w.output)
            others = self._occupied_rects(w.output, exclude=w)
            if self._collides(w.x, w.y, w.size, others):
                w.x, w.y = self._free_grid_position(w.size, w.output, others) or (w.x, w.y)

    def _note_host_outputs(self, names: Any) -> None:
        """Take the live connector list reported by LumenWidgets."""
        if isinstance(names, list):
            names = [name for name in names[:32] if isinstance(name, str) and name]
            if names:
                self._host_outputs = list(dict.fromkeys(names))
        if set(self._host_outputs) != {out['name'] for out in self._outputs}:
            self.refresh_outputs()

    def _window_output(self, matches: Callable[[dict[str, Any]], Any]) -> str:
        """The connected display showing the first matching window, or an empty string."""
        names = {out['name'] for out in self._outputs}
        switcher = getattr(self.desktop, 'switcher', None)
        return next((str(win['output']) for win in getattr(switcher, 'live_windows', ()) or ()
                     if win.get('output') in names and matches(win)), '')

    def _studio_output(self) -> str:
        """The connector showing the Widgets studio, or the primary display."""
        return self._window_output(lambda win: win.get('app_id') == 'LumenWidgets') or self._outputs[0]['name']

    def _preferred_placement_output(self, explicit_output: str = '') -> str:
        """Where a new widget goes: the requested display, the focused window's, the studio's, then the primary."""
        if any(out['name'] == explicit_output for out in self._outputs):
            return explicit_output
        return self._window_output(lambda win: win.get('focused')) or self._studio_output()

    def set_widget_output(self, widget_id: str, output: str = '') -> dict[str, Any]:
        """Move a widget to the next free cell on another display, or bring a parked one back."""
        if self.is_locked():
            return {'ok': False, 'error': 'Session is locked.'}
        with self._lock:
            w = self._placed.get(widget_id)
            if w is None or w.retired:
                return {'ok': False, 'error': f'Widget {widget_id!r} not found.'}
            target = output or self._studio_output()
            out = next((out for out in self._outputs if out['name'] == target), None)
            if out is None:
                return {'ok': False, 'error': f'Display {target!r} is not connected.'}
            if w.parked_display or w.output != out['name']:
                w.x, w.y = self._next_grid_position(w.size, out['name'])
                w.display_id = ''  # An explicit move adopts the new display's identity.
                self._assign_output(w, out)
                self._save_registry()
        self.compute_occlusion()
        self._schedule_next_minute_tick()
        self._ensure_host_process()
        self.publish_state()
        return {'ok': True, 'widget_id': widget_id, 'output': w.output, 'display_id': w.display_id, 'x': w.x, 'y': w.y}

    def _has_paired_continuity_peer(self) -> bool:
        if os.environ.get('LUMEN_WIDGET_TEST_CONTINUITY_PAIRED') == '1':
            return True
        return self._resolve_continuity_peer() is not None

    def compute_occlusion(self) -> bool:
        """Update per-widget `occluded` flags from live compositor window state.
        Returns True if any widget's occlusion flag changed.
        """
        changed = False
        with self._lock:
            if not self._widgets_shown():
                return False
            if self._quick_peek:
                for w in self._placed.values():
                    if w.occluded != w.parked_display:
                        w.occluded = w.parked_display
                        changed = True
                return changed

            windows = []
            active_ws = 0
            if self.desktop is not None and getattr(self.desktop, 'switcher', None) is not None:
                windows = list(getattr(self.desktop.switcher, 'live_windows', ()) or ())
                if getattr(self.desktop, 'workspaces', None) is not None:
                    active_ws = int(self.desktop.workspaces.active)

            for w in self._placed.values():
                if w.retired or not self._matches_context(w):
                    new_occ = True
                else:
                    cw, ch = ITEM_SIZE_DIMENSIONS.get(w.size, SIZE_DIMENSIONS['small'])
                    wx1, wy1, wx2, wy2 = w.x, w.y, w.x + cw, w.y + ch
                    new_occ = False
                    for win in windows:
                        if win.get('minimized') or win.get('workspace', active_ws) != active_ws:
                            continue
                        if (win.get('app_id') or '') == 'LumenWidgets':
                            continue
                        win_output = str(win.get('output') or '')
                        if win_output != w.output and (len(self._outputs) > 1 or (win_output and w.output)):
                            continue
                        if win.get('maximized') or win.get('fullscreen'):
                            new_occ = True
                            break
                        pl = win.get('placement') or self._session_geometry.get(int(win.get('id') or 0))
                        if isinstance(pl, (list, tuple)):
                            if len(pl) >= 7:
                                px = int(pl[3])
                                py = PANEL_RESERVATION + int(pl[4])
                                pw, ph = int(pl[5]), int(pl[6])
                            elif len(pl) >= 4:
                                px, py, pw, ph = int(pl[0]), int(pl[1]), int(pl[2]), int(pl[3])
                            else:
                                continue
                            if px <= wx1 and py <= wy1 and (px + pw) >= wx2 and (py + ph) >= wy2:
                                new_occ = True
                                break
                if w.occluded != new_occ:
                    was_occ = w.occluded
                    w.occluded = new_occ
                    changed = True
                    if was_occ and not new_occ and not self.is_locked():
                        self._refresh_widget(w, reason='revealed')
        return changed

    def _should_keep_host_alive(self) -> bool:
        with self._lock:
            has_active = any(not w.retired and not w.parked_display for w in self._placed.values())
            return bool(self._studio_open or self._quick_peek or has_active or self._wallpaper_drop_active)

    def _ensure_host_process(self) -> None:
        if os.environ.get('LUMEN_WIDGETS_NO_SPAWN') == '1':
            return
        if not self._should_keep_host_alive():
            self._retire_host_if_idle()
            return
        if self._host_proc is not None and self._host_proc.poll() is None:
            return
        candidates = [
            self.root / 'opt/LumenWidgets.app/LumenWidgets',
            Path('/opt/LumenWidgets.app/LumenWidgets'),
        ]
        exe = next((p for p in candidates if p.is_file() and os.access(p, os.X_OK)), None)
        if exe is None:
            return
        env = os.environ.copy()
        env['LUMEN_WIDGETS_SOCKET'] = str(self.socket_path)
        if (self.root / 'runtime.conf').is_file():
            env['GNUSTEP_CONFIG_FILE'] = str(self.root / 'runtime.conf')
        cmd = [
            str(exe),
            '-GSBackend', 'libgnustep-wayland',
            '-GSFontHinting', '17',
            '-GSSuppressAppIcon', 'YES',
            '-NSInterfaceStyleDefault', 'NSWindows95InterfaceStyle',
            '-NSMenuInterfaceStyle', 'NSWindows95InterfaceStyle',
        ]
        if self.theme and Path(self.theme).exists():
            cmd.extend(['-GSTheme', self.theme])
        try:
            self._host_proc = subprocess.Popen(cmd, stdin=subprocess.DEVNULL, env=env)
        except OSError:
            self._host_proc = None
            return
        if self.desktop is not None and GLib is not None:
            proc = self._host_proc
            threading.Thread(target=lambda: (proc.wait(), GLib.idle_add(self._host_exited, proc)),
                             name='lumen-widgets-host', daemon=True).start()

    def _host_exited(self, proc: subprocess.Popen[bytes]) -> bool:
        """Bring the cards back after a crash, more slowly each time it happens again."""
        if self._host_proc is not proc or self._stopping:
            return False    # it was told to quit
        self._host_proc = None
        now = time.monotonic()
        self._host_crashes = [t for t in self._host_crashes if now - t < 300] + [now]
        delay = min(60, 2 ** (len(self._host_crashes) - 1))
        print(f'LumenWidgets stopped ({proc.returncode}); starting it again in {delay} s', file=sys.stderr, flush=True)
        GLib.timeout_add_seconds(delay, lambda: (None if self._stopping else self._ensure_host_process(), False)[1])
        return False

    def _retire_host_if_idle(self) -> None:
        """Purposeful Lifetime: exit LumenWidgets completely when 0 widgets & Studio closed."""
        if self._should_keep_host_alive():
            return
        self._broadcast({'op': 'quit_idle'})
        if self._host_proc is not None:
            proc = self._host_proc
            self._host_proc = None
            if proc.poll() is None:
                try:
                    proc.terminate()
                except OSError:
                    pass

    # ------------------------------------------------------------------
    # Persistence & Hot-Reload (`inotify` / `Gio.FileMonitor`, < 100 ms)
    # ------------------------------------------------------------------

    def _registry_path(self) -> Path:
        return self.widgets_dir / 'registry.json'

    def _bundle_dir(self, widget_id: str) -> Path:
        if not WIDGET_ID.fullmatch(widget_id):
            raise ValueError(f'Not a widget ID: {widget_id!r}')
        return self.widgets_dir / widget_id

    def _adopt_old_name(self, widget_id: str) -> str:
        """Names were freer once. Keep such a widget, in a folder whose name follows the rule."""
        old = self.widgets_dir / re.sub(r'[^A-Za-z0-9_.-]', '_', widget_id)[:64]
        if old.name.startswith('.'):
            return ''
        name = old.name.replace('.', '_')
        if name != old.name and old.is_dir():
            if self._bundle_dir(name).exists():
                name = f'w-{uuid.uuid4().hex[:8]}'
            try:
                old.rename(self._bundle_dir(name))
            except OSError:
                return ''
        return name

    def _load_persisted(self) -> None:
        if self.personal:
            try:
                state = json.loads((self.widgets_dir / 'widgets-state.json').read_text(encoding='utf-8'))
                if isinstance(state, dict) and isinstance(state.get('desktop_enabled'), bool):
                    self._desktop_enabled = state['desktop_enabled']
            except (OSError, ValueError):
                pass
        reg = self._registry_path()
        if not self.personal or not reg.is_file():
            return
        try:
            raw = json.loads(reg.read_text(encoding='utf-8'))
        except (OSError, ValueError):
            return
        if not isinstance(raw, dict):
            return
        for entry in raw.get('widgets') or []:
            if not isinstance(entry, dict):
                continue
            wid = str(entry.get('widget_id') or '').strip()
            if not wid:
                continue
            raw_kind = str(entry.get('kind') or 'widget')
            if raw_kind in ('app', 'group'):
                pw = PlacedWidget.from_record(entry, self._launcher_item_bundle(raw_kind, entry.get('desktop_id', ''), entry.get('group_name', '')))
                self._placed[wid] = pw
                continue
            if not WIDGET_ID.fullmatch(wid):
                wid = self._adopt_old_name(wid)
                if not wid:
                    continue
                entry = {**entry, 'widget_id': wid}
            bdir = self._bundle_dir(wid)
            mpath = bdir / 'widget.json'
            if not mpath.is_file():
                continue
            try:
                bundle = json.loads(mpath.read_text(encoding='utf-8'))
            except (OSError, ValueError):
                continue
            spath = bdir / 'source.py'
            src_code = spath.read_text(encoding='utf-8') if spath.is_file() else None
            val = validate_widget_bundle(bundle, source_code=src_code)
            if not val['valid']:
                continue
            pw = PlacedWidget.from_record(entry, bundle, src_code)
            pw.saved_files = (json.dumps(bundle, indent=2, ensure_ascii=False), src_code)
            self._placed[wid] = pw
            self._watch_bundle_dir(wid, bdir)

    def _save_persisted(self) -> None:
        if not self.personal:
            return
        with self._lock:
            for w in self._placed.values():
                if w.retired or w.kind != 'widget':
                    continue
                bdir = self._bundle_dir(w.widget_id)
                bdir.mkdir(parents=True, exist_ok=True)
                try:
                    os.chmod(bdir, 0o700)
                except OSError:
                    pass
                # Only what changed here. Writing the same files again would wake their own
                # monitor, and would undo an edit that somebody is halfway through.
                manifest = json.dumps(w.bundle, indent=2, ensure_ascii=False)
                if w.saved_files == (manifest, w.source_py) and (bdir / 'widget.json').is_file():
                    continue
                _atomic_write_private(bdir / 'widget.json', manifest.encode('utf-8'))
                if w.source_py is not None:
                    _atomic_write_private(bdir / 'source.py', w.source_py.encode('utf-8'))
                w.saved_files = (manifest, w.source_py)
            self._save_registry()

    def _save_registry(self) -> None:
        """Write placements only, so a move or dock event does not wake the bundle monitors."""
        if not self.personal:
            return
        with self._lock:
            records = [w.to_record() for w in self._placed.values() if not w.retired]
            _atomic_write_private(
                self._registry_path(),
                json.dumps({'version': 1, 'widgets': records}, indent=2, ensure_ascii=False).encode('utf-8'),
            )

    def _watch_bundle_dir(self, widget_id: str, bdir: Path) -> None:
        if Gio is None or not bdir.is_dir():
            return
        with self._lock:
            if widget_id in self._file_monitors:
                return
            try:
                mon = Gio.File.new_for_path(str(bdir)).monitor_directory(Gio.FileMonitorFlags.NONE, None)
                mon.connect('changed', lambda _m, _f, _o, _ev, wid=widget_id: self._on_bundle_fs_event(wid))
                self._file_monitors[widget_id] = mon
            except Exception:
                pass
            # Also watch folder source if `files.folder` is bound!
            w = self._placed.get(widget_id)
            if w and str((w.bundle.get('source') or {}).get('type') or '') == 'calendar.next':
                cdir = self.home_dir / 'GNUstep' / 'Library' / 'LumenCalendar' / 'Stores'
                ckey = f'cal:{widget_id}'
                if cdir.is_dir() and ckey not in self._file_monitors:
                    try:
                        cmon = Gio.File.new_for_path(str(cdir)).monitor_directory(Gio.FileMonitorFlags.NONE, None)
                        cmon.connect('changed', lambda *_a, wid=widget_id: self._on_source_data_event(wid))
                        self._file_monitors[ckey] = cmon
                    except Exception:
                        pass
                # Online Accounts replaces these files when a sync or an account change lands.
                for name in ONLINE_CALENDAR_REVISIONS:
                    rkey = f'{name}:{widget_id}'
                    if rkey in self._file_monitors:
                        continue
                    try:
                        rmon = Gio.File.new_for_path(str(self.runtime_dir / name)).monitor_file(
                            Gio.FileMonitorFlags.WATCH_MOVES, None)
                        rmon.connect('changed', lambda *_a, wid=widget_id: self._on_source_data_event(wid))
                        self._file_monitors[rkey] = rmon
                    except GLib.Error:
                        pass
            if w and str((w.bundle.get('source') or {}).get('type') or '') == 'files.folder':
                eff_s = _effective_settings(w.bundle, w.settings)
                fpath = Path(os.path.expanduser(str(eff_s.get('folder') or '')))
                fkey = f'folder:{widget_id}'
                if eff_s.get('folder') and fpath.is_dir() and not is_protected_path(fpath) and fkey not in self._file_monitors:
                    try:
                        fmon = Gio.File.new_for_path(str(fpath)).monitor_directory(Gio.FileMonitorFlags.NONE, None)
                        fmon.connect('changed', lambda *_a, wid=widget_id: self._on_source_data_event(wid))
                        self._file_monitors[fkey] = fmon
                    except Exception:
                        pass
            if w and (w.bundle.get('source') or {}).get('type') in widget_producers.SOURCES:
                store = widget_producers.store_path(
                    w.bundle['source']['type'], _effective_settings(w.bundle, w.settings), self.home_dir)
                skey = f'store:{widget_id}'
                if store is not None and store.parent.is_dir() and skey not in self._file_monitors:
                    try:
                        smon = Gio.File.new_for_path(str(store)).monitor_file(Gio.FileMonitorFlags.WATCH_MOVES, None)
                        smon.connect('changed', lambda *_a, wid=widget_id: self._on_source_data_event(wid))
                        self._file_monitors[skey] = smon
                    except GLib.Error:
                        pass

    def _on_bundle_fs_event(self, widget_id: str) -> None:
        now = time.monotonic()
        last = self._debounce_timers.get(widget_id, 0.0)
        if now - last < 0.04:
            return
        self._debounce_timers[widget_id] = now
        if self.desktop is not None and GLib is not None:
            GLib.timeout_add(45, lambda: (self.reload_widget_from_disk(widget_id), False)[1])
        else:
            self.reload_widget_from_disk(widget_id)

    def _on_source_data_event(self, widget_id: str) -> None:
        with self._lock:
            w = self._placed.get(widget_id)
            if not w or w.retired or w.occluded or self.is_locked() or not self._widgets_shown():
                return
            self._refresh_widget(w, reason='fs_event')
        self.publish_state()

    def reload_widget_from_disk(self, widget_id: str) -> dict[str, Any]:
        """Hot-reload `widget.json` + `source.py` in < 100 ms; keep last-good view on error."""
        t0 = time.monotonic()
        with self._lock:
            w = self._placed.get(widget_id)
            if w is None:
                return {'ok': False, 'error': f'Unknown widget {widget_id!r}'}
            bdir = self._bundle_dir(widget_id)
            mpath = bdir / 'widget.json'
            if not mpath.is_file():
                return {'ok': False, 'error': 'Missing widget.json'}
            try:
                cand_bundle = json.loads(mpath.read_text(encoding='utf-8'))
            except (OSError, ValueError) as exc:
                w.last_error = f'Hot-reload JSON syntax error: {exc}'
                self.publish_state()
                return {'ok': False, 'error': w.last_error, 'kept_last_good': True}

            spath = bdir / 'source.py'
            cand_src = spath.read_text(encoding='utf-8') if spath.is_file() else None
            val = validate_widget_bundle(cand_bundle, source_code=cand_src)
            if not val['valid']:
                first_err = val['errors'][0]
                w.last_error = f"Validation failed at {first_err['path']}: {first_err['error']}"
                self.publish_state()
                return {'ok': False, 'error': w.last_error, 'validation': val, 'kept_last_good': True}

            w.saved_files = (json.dumps(cand_bundle, indent=2, ensure_ascii=False), cand_src)
            if cand_bundle == w.bundle and cand_src == w.source_py and not w.last_error and not w.crash_count:
                return {'ok': True, 'elapsed_ms': round((time.monotonic() - t0) * 1000.0, 2)}
            src_unchanged = (cand_src == w.source_py and cand_bundle.get('source') == w.bundle.get('source'))
            is_python = (cand_bundle.get('source') or {}).get('type') == 'python'
            w.bundle = cand_bundle
            w.source_py = cand_src
            w.crash_count = 0
            w.last_error = ''
            if w.size not in (cand_bundle.get('sizes') or ['small']):
                w.size = (cand_bundle.get('sizes') or ['small'])[0]
            if is_python and src_unchanged and w.last_good_data is not None:
                w.last_updated_ts = time.time()
            else:
                self._refresh_widget(w, reason='hot_reload', sync_python=True)

        self.publish_state()
        return {
            'ok': True,
            'elapsed_ms': round((time.monotonic() - t0) * 1000.0, 2),
        }

    # ------------------------------------------------------------------
    # Event-Driven Data Resolution & Zero-Idle Scheduling
    # ------------------------------------------------------------------

    def _arm_triggers(self) -> None:
        if self.desktop is None:
            return
        # Event-driven compositor window listener (zero idle polling!)
        switcher = getattr(self.desktop, 'switcher', None)
        if switcher is not None and hasattr(switcher, 'add_windows_listener'):
            switcher.add_windows_listener(self._on_compositor_windows_changed)
        if GLib is None:
            return
        self._schedule_next_minute_tick()
        self._watch_display_topology()
        ws_ctrl = getattr(self.desktop, 'workspaces', None)
        if ws_ctrl is not None and hasattr(ws_ctrl, 'add_listener'):
            self._last_ws_count = max(1, int(getattr(ws_ctrl, 'count', 1) or 1))
            self._ws_listener = self._on_workspaces_changed
            ws_ctrl.add_listener(self._ws_listener)
        # Event-driven trigger directory monitor (`Gio.FileMonitor`)
        if Gio is not None:
            try:
                self.out_dir.mkdir(parents=True, exist_ok=True)
                self._out_monitor = Gio.File.new_for_path(str(self.out_dir)).monitor_directory(
                    Gio.FileMonitorFlags.NONE, None
                )
                self._out_monitor.connect('changed', lambda *_a: self._drain_trigger_files())
                self._wallpaper_drag_monitor = Gio.File.new_for_path(
                    str(self.runtime_dir / WALLPAPER_DRAG_FILE)
                ).monitor_file(Gio.FileMonitorFlags.WATCH_MOVES, None)
                self._wallpaper_drag_monitor.connect('changed', lambda *_a: self._drain_wallpaper_drag())
            except Exception:
                self._trigger_timer_id = GLib.timeout_add(300, self._poll_triggers)
        else:
            self._trigger_timer_id = GLib.timeout_add(300, self._poll_triggers)

    def _isolated_home_allowed(self) -> bool:
        if self.personal:
            return True
        try:
            return self.home_dir.resolve() != Path.home().resolve()
        except OSError:
            return False

    def _screen_time_store_path(self) -> Path | None:
        if not self._isolated_home_allowed():
            return None
        return self.home_dir / SCREEN_TIME_STORE_REL

    def _widget_cache_path(self, filename: str) -> Path | None:
        if not self._isolated_home_allowed():
            return None
        return self.home_dir / '.local' / 'state' / 'lumenstep' / 'widgets' / filename

    def configure_news_rss(
        self,
        *,
        enabled: bool | None = None,
        transport: Any = None,
        clock: Any = None,
    ) -> None:
        if transport is not None:
            self._net_guard.set_transport(transport)
        if clock is not None:
            self._net_guard.set_clock(clock)
        self._rss_provider.configure(enabled=enabled)

    def configure_stocks_feed(
        self,
        *,
        provider: Any = None,
        endpoint: str | None = None,
        api_key: str | None = None,
        enabled: bool | None = None,
        transport: Any = None,
        clock: Any = None,
    ) -> None:
        if transport is not None:
            self._net_guard.set_transport(transport)
        if clock is not None:
            self._net_guard.set_clock(clock)
        self._stocks_service.configure(
            provider=provider, endpoint=endpoint, api_key=api_key, enabled=enabled,
        )

    def set_gemini_provider(
        self,
        provider: Any = None,
        *,
        enabled: bool | None = None,
        api_key: str | None = None,
        endpoint: str | None = None,
        transport: Any = None,
    ) -> None:
        with self._lock:
            self._gemini_provider = provider
            if enabled is not None:
                self._gemini_live_enabled = bool(enabled)
            if api_key is not None:
                self._gemini_api_key = api_key.strip()
            if endpoint is not None:
                self._gemini_endpoint = endpoint.strip()
        if transport is not None:
            self._net_guard.set_transport(transport)

    def get_news_rss_cached(self) -> dict[str, Any] | None:
        return self._rss_provider.cached_payload()

    def get_stocks_cached(self) -> dict[str, Any] | None:
        return self._stocks_service.cached_payload()

    def stocks_live_configured(self) -> bool:
        return self._stocks_service.is_configured()

    def has_live_gemini_provider(self) -> bool:
        with self._lock:
            if self._gemini_provider is not None:
                return True
            explicit_enabled = self._gemini_live_enabled
            api_key = self._gemini_api_key
        if self._author() is not None:
            return True
        return (
            self._net_guard.live_network_opted_in(
                extra_env='LUMEN_WIDGET_GEMINI_LIVE',
                explicit_enabled=explicit_enabled,
            )
            and bool(api_key or (os.environ.get('LUMEN_GEMINI_API_KEY') or '').strip())
        )

    def _schedule_network_plugin_fetch(
        self,
        w: PlacedWidget,
        eff_settings: dict[str, Any],
        reason: str,
    ) -> Any:
        if self._stopping or self.is_locked() or w.retired:
            return None
        if w.occluded and reason not in ('install', 'action', 'retry'):
            return None
        src_type = self._source_type(w.bundle)
        if src_type == 'news.rss_digest':
            entry = self._plugin_registry.get('news-rss')
            feeds_fn = getattr(entry.module, '_feeds', None) if entry is not None and entry.module is not None else None
            feeds = feeds_fn(w.state) if callable(feeds_fn) else list(w.state.get('feeds') or [])
            if not self._rss_provider.is_configured(feeds):
                return None
            fut = self._executor.submit(self._fetch_news_rss_async, w.widget_id, [dict(f) for f in feeds])
            self._network_futures[w.widget_id] = fut
            return fut
        if src_type == 'finance.stocks':
            if not self._stocks_service.is_configured():
                return None
            entry = self._plugin_registry.get('stocks-finance')
            wl_fn = getattr(entry.module, '_watchlist', None) if entry is not None and entry.module is not None else None
            if callable(wl_fn):
                symbols = list(wl_fn(eff_settings, w.state))
            else:
                raw_wl = w.state.get('watchlist')
                symbols = [str(s) for s in raw_wl] if isinstance(raw_wl, list) else ['AAPL', 'GOOGL', 'MSFT', 'NVDA', 'BTC']
            fut = self._executor.submit(self._fetch_stocks_async, w.widget_id, symbols)
            self._network_futures[w.widget_id] = fut
            return fut
        return None

    def _fetch_news_rss_async(self, widget_id: str, feeds: list[dict[str, Any]]) -> None:
        self._rss_provider.fetch_feeds(feeds, min_interval=900.0)
        with self._lock:
            w = self._placed.get(widget_id)
            if w is None or w.retired or self._stopping or self.is_locked():
                return
            eff_settings = _effective_settings(w.bundle, w.settings)
            handled, res = self._plugin_registry.resolve_source(
                self._source_type(w.bundle), self, eff_settings, w.state,
            )
            if handled:
                w.last_good_data = res
                w.last_updated_ts = time.time()
                w.last_error = ''
                self._save_persisted()
        self._publish_soon()

    def _fetch_stocks_async(self, widget_id: str, symbols: list[str]) -> None:
        self._stocks_service.fetch(symbols)
        with self._lock:
            w = self._placed.get(widget_id)
            if w is None or w.retired or self._stopping or self.is_locked():
                return
            eff_settings = _effective_settings(w.bundle, w.settings)
            handled, res = self._plugin_registry.resolve_source(
                self._source_type(w.bundle), self, eff_settings, w.state,
            )
            if handled:
                w.last_good_data = res
                w.last_updated_ts = time.time()
                w.last_error = ''
                self._save_persisted()
        self._publish_soon()

    def dispatch_gemini_async(
        self,
        state: dict[str, Any],
        settings: dict[str, Any],
        prompt: str,
        *,
        mode: str = 'ask',
    ) -> dict[str, Any] | None:
        if self._stopping or self.is_locked() or not self.has_live_gemini_provider():
            return None
        with self._lock:
            w = next((item for item in self._placed.values() if item.state is state and not item.retired), None)
            if w is None:
                return None
            serial = int(w.state.get('_req_serial') or 0) + 1
            w.state['_req_serial'] = serial
            w.state['pending'] = True
            w.state['last_prompt'] = prompt
            w.state['last_mode'] = mode
            w.state['provider_status'] = 'Thinking…'
            w.state['last_response'] = 'Thinking…'
            w.state['error_text'] = ''
            wid = w.widget_id
            fut = self._executor.submit(
                self._run_gemini_async, wid, serial, prompt, mode, dict(settings),
            )
            self._network_futures[wid] = fut
        return {'ok': True, 'pending': True, 'serial': serial, 'prompt': prompt, 'mode': mode}

    def _query_gemini_https(self, prompt: str, mode: str, api_key: str, endpoint: str) -> dict[str, Any]:
        url = endpoint or 'https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent'
        safe_url = widget_network.validate_https_url(
            url, allow_example=self._net_guard.has_custom_transport, resolve_dns=(not self._net_guard.has_custom_transport),
        )
        body_bytes = json.dumps({
            'contents': [{'parts': [{'text': f'[{mode}] {prompt}' if mode != 'ask' else prompt}]}],
        }).encode('utf-8')
        req = Request(
            safe_url,
            data=body_bytes,
            method='POST',
            headers={
                'Content-Type': 'application/json',
                'x-goog-api-key': api_key,
                'User-Agent': 'LumenStep-Widgets/1.0',
            },
        )
        with build_opener().open(req, timeout=widget_network.DEFAULT_TIMEOUT_SEC) as resp:
            raw = resp.read(widget_network.MAX_RESPONSE_BYTES + 1)
        payload = json.loads(raw.decode('utf-8', errors='replace'))
        candidates = payload.get('candidates') if isinstance(payload, dict) else None
        text = ''
        if isinstance(candidates, list) and candidates:
            parts = ((candidates[0].get('content') or {}).get('parts') or [])
            if isinstance(parts, list) and parts and isinstance(parts[0], dict):
                text = str(parts[0].get('text') or '').strip()
        if not text:
            raise ValueError('Empty response from Gemini API.')
        return {'text': text, 'model': 'Gemini API', 'status': 'Online', 'mode': mode}

    def _run_gemini_async(
        self,
        widget_id: str,
        serial: int,
        prompt: str,
        mode: str,
        settings: dict[str, Any],
    ) -> None:
        entry = self._plugin_registry.get('ask-gemini')
        mod = entry.module if entry is not None else None
        clean_fn = getattr(mod, '_clean_text', lambda s, lim: ' '.join(str(s or '').split())[:lim])
        hist_lim_fn = getattr(mod, '_history_limit', lambda _s: 8)
        norm_hist_fn = getattr(mod, '_normalize_history', lambda raw, lim: list(raw or [])[:lim] if isinstance(raw, list) else [])
        mode_labels = getattr(mod, '_MODE_LABELS', {'ask': 'Ask', 'summarize': 'Summarize', 'draft': 'Draft', 'explain': 'Explain', 'code': 'Code'})
        stub_cls = getattr(mod, 'DefaultStubProvider', None)

        error_text = ''
        try:
            with self._lock:
                provider = self._gemini_provider
                api_key = self._gemini_api_key or (os.environ.get('LUMEN_GEMINI_API_KEY') or '').strip()
                endpoint = self._gemini_endpoint
            if provider is not None:
                raw_resp = provider.query(
                    prompt,
                    mode=mode,
                    context={'response_style': str(settings.get('response_style') or 'concise')},
                )
                model_fallback = str(getattr(provider, 'model_name', 'Gemini') or 'Gemini')
                if isinstance(raw_resp, dict):
                    resp = {
                        'text': clean_fn(raw_resp.get('text') or '', 240) or 'Empty response.',
                        'model': clean_fn(raw_resp.get('model') or model_fallback, 32) or model_fallback,
                        'status': clean_fn(raw_resp.get('status') or 'Online', 24) or 'Online',
                        'mode': str(raw_resp.get('mode') or mode).strip().lower(),
                    }
                else:
                    resp = {
                        'text': clean_fn(raw_resp, 240) or 'Empty response.',
                        'model': clean_fn(model_fallback, 32) or 'Gemini',
                        'status': 'Online',
                        'mode': mode,
                    }
            elif (author := self._author()) is not None:
                import assistant_drivers

                handle = assistant_drivers.BaseTurnHandle()
                turn = assistant_drivers.TurnRequest(
                    prompt=f'[{mode}] {prompt}' if mode != 'ask' else prompt,
                    cwd=str(self.home_dir),
                    full_access=False,
                    mcp_command='',
                    model=str(author.get('model') or ''),
                    effort=str(author.get('effort') or ''),
                )
                callbacks = assistant_drivers.TurnCallbacks(on_permission_request=lambda *_: False)
                turn_res = assistant_drivers.execute_provider_turn(
                    author['spec'], turn, callbacks, handle, self.runtime_dir,
                )
                raw_text = (
                    turn_res.get('text') or turn_res.get('response') or ''
                    if isinstance(turn_res, dict)
                    else getattr(turn_res, 'text', turn_res)
                )
                resp = {
                    'text': clean_fn(raw_text, 240) or 'Empty response.',
                    'model': clean_fn(self._author_label(author), 32) or 'Assistant',
                    'status': 'Assistant',
                    'mode': mode,
                }
            elif api_key:
                resp = self._query_gemini_https(prompt, mode, api_key, endpoint)
            else:
                raise RuntimeError('No live Gemini provider configured.')
        except Exception:
            if stub_cls is not None:
                stub_resp = stub_cls().query(
                    prompt,
                    mode=mode,
                    context={'response_style': str(settings.get('response_style') or 'concise')},
                )
                resp = {
                    'text': clean_fn(stub_resp.get('text') or '', 240),
                    'model': clean_fn(stub_resp.get('model') or 'Gemini Stub', 32) or 'Gemini Stub',
                    'status': 'Offline',
                    'mode': mode,
                }
            else:
                resp = {
                    'text': 'Provider offline — stub preview unavailable.',
                    'model': 'Gemini Stub',
                    'status': 'Offline',
                    'mode': mode,
                }
            error_text = 'Provider offline — showing stub preview'

        resp_mode = resp['mode'] if resp['mode'] in mode_labels else 'ask'
        with self._lock:
            w = self._placed.get(widget_id)
            if w is None or w.retired or self._stopping or w.state.get('_req_serial') != serial:
                return
            lim = hist_lim_fn(settings)
            history = norm_hist_fn(w.state.get('history'), lim)
            item = {
                'id': f'q-{uuid.uuid4().hex[:8]}',
                'prompt': prompt,
                'response': resp['text'],
                'mode': resp_mode,
                'mode_label': mode_labels[resp_mode],
                'model': resp['model'],
                'status': resp['status'],
                'at': datetime.now().astimezone().isoformat(timespec='seconds'),
            }
            w.state['history'] = [item, *history][:lim]
            w.state['last_prompt'] = prompt
            w.state['last_response'] = resp['text']
            w.state['last_mode'] = resp_mode
            w.state['model_name'] = resp['model']
            w.state['provider_status'] = resp['status']
            w.state['pending'] = False
            w.state['error_text'] = error_text
            eff_settings = _effective_settings(w.bundle, w.settings)
            handled, resolved = self._plugin_registry.resolve_source(
                self._source_type(w.bundle), self, eff_settings, w.state,
            )
            if handled:
                w.last_good_data = resolved
                w.last_updated_ts = time.time()
            self._save_persisted()
        self._publish_soon()

    def get_screen_time_snapshot(self, *, now_ts: float | None = None) -> dict[str, Any]:
        with self._lock:
            return self._screen_time_tracker.snapshot(now_ts=now_ts)

    def reset_screen_time_today(self, *, now_ts: float | None = None) -> None:
        with self._lock:
            self._screen_time_tracker.reset_today(now_ts=now_ts)

    def _on_compositor_windows_changed(self, windows: list[dict[str, Any]]) -> None:
        st_changed = False
        if not self.is_locked():
            with self._lock:
                st_changed = self._screen_time_tracker.on_windows_changed(windows)
        if st_changed:
            self._refresh_all_visible(reason='screen_time')
            self._schedule_refresh_timers()
        switcher = getattr(self.desktop, 'switcher', None) if self.desktop is not None else None
        if switcher is not None and hasattr(switcher, 'snapshot_session'):
            switcher.snapshot_session(self._on_session_geometry_snapshot)
        occ_changed = self.compute_occlusion()
        if occ_changed:
            self._schedule_next_minute_tick()
        # The studio shows where a new widget will go, so it follows the window to another display.
        with self._lock:
            moved = self._studio_open and self._preferred_placement_output() != self._shown_placement
        if occ_changed or moved:
            self.publish_state()

    def _on_session_geometry_snapshot(self, session_wins: list[dict[str, Any]] | None) -> None:
        if isinstance(session_wins, list):
            with self._lock:
                self._session_geometry = {
                    int(w['id']): list(w['placement'])
                    for w in session_wins
                    if isinstance(w, dict) and w.get('id') and isinstance(w.get('placement'), list)
                }
        occ_changed = self.compute_occlusion()
        if occ_changed:
            self._schedule_next_minute_tick()
            self.publish_state()

    def _allowed_visibilities_for(self, bundle: dict[str, Any]) -> list[str]:
        if _widget_is_private(bundle):
            return ['desktop']
        raw = bundle.get('allowed_visibilities')
        if isinstance(raw, list) and raw:
            valid = [str(v) for v in raw if v in VISIBILITY_SCOPES]
            if valid:
                return valid
        return ['desktop', 'lock_screen', 'both']

    def effective_refresh_policy(self, w: PlacedWidget) -> dict[str, Any]:
        """Resolve the adaptive refresh policy for a placed widget."""
        src_t = self._source_type(w.bundle)
        eff_settings = _effective_settings(w.bundle, w.settings)
        if src_t == 'finance.stocks' and self._stocks_service.is_configured():
            return self._stocks_service.poll_policy()
        policy_state = (
            {**w.state, '_live_app_focused': self._screen_time_tracker.active_app is not None}
            if src_t == 'usage.screen_time'
            else w.state
        )
        plugin_pol = self._plugin_registry.refresh_policy(src_t, eff_settings, policy_state)
        if isinstance(plugin_pol, dict) and plugin_pol.get('mode') in REFRESH_MODES:
            pol = dict(plugin_pol)
        elif isinstance(w.bundle.get('refresh'), dict) and w.bundle['refresh'].get('mode') in REFRESH_MODES:
            pol = dict(w.bundle['refresh'])
        elif self._widget_uses_clock(w) and not self._refresh_interval(w.bundle):
            pol = {'mode': 'minute'}
        elif (iv := self._refresh_interval(w.bundle)):
            pol = {'mode': 'polled', 'interval_seconds': iv, 'coalesce_seconds': min(30, max(5, iv // 10))}
        else:
            pol = {'mode': 'event'}
        mode = str(pol.get('mode') or 'event')
        if mode == 'adaptive':
            pol.setdefault('effective_mode', str(pol.get('base') or 'minute'))
        else:
            pol.setdefault('effective_mode', mode)
        return pol

    def _cancel_refresh_timers(self) -> None:
        if GLib is None:
            return
        for attr in ('_minute_timer_id', '_second_timer_id', '_polled_timer_id'):
            tid = int(getattr(self, attr, 0) or 0)
            if tid:
                GLib.source_remove(tid)
                setattr(self, attr, 0)

    def _schedule_next_minute_tick(self) -> None:
        self._schedule_refresh_timers()

    def _schedule_refresh_timers(self) -> None:
        if self.desktop is None or GLib is None or self._stopping:
            return
        self._cancel_refresh_timers()
        # Zero-wakeup optimization: arm timers ONLY while at least one
        # un-occluded, unlocked desktop widget needs periodic updates!
        now_m = time.monotonic()
        needs_minute = False
        needs_second = False
        polled_candidates: list[tuple[float, float]] = []
        with self._lock:
            if self.is_locked() or not self._widgets_shown():
                return
            for w in self._placed.values():
                if w.retired or w.occluded or w.kind != 'widget' or w.visibility == 'lock_screen':
                    continue
                if not self._matches_context(w):
                    continue
                pol = self.effective_refresh_policy(w)
                eff_mode = str(pol.get('effective_mode') or pol.get('mode') or 'event')
                if eff_mode == 'adaptive':
                    eff_mode = str(pol.get('base') or 'minute')
                if eff_mode == 'second':
                    needs_second = True
                elif eff_mode == 'minute':
                    needs_minute = True
                elif eff_mode == 'polled':
                    iv = max(POLLED_SECONDS_MIN, int(pol.get('interval_seconds') or 60))
                    coalesce = max(1, int(pol.get('coalesce_seconds') or min(30, max(5, iv // 10))))
                    due = self._polled_next_due.get(w.widget_id)
                    if due is None or due < now_m - iv:
                        due = now_m + iv
                        self._polled_next_due[w.widget_id] = due
                    polled_candidates.append((due, float(coalesce)))
        if needs_minute:
            now = datetime.now()
            delay_s = max(1, 60 - now.second)
            self._minute_timer_id = GLib.timeout_add_seconds(delay_s, self._on_minute_tick)
        if needs_second:
            self._second_timer_id = GLib.timeout_add_seconds(1, self._on_second_tick)
        if polled_candidates:
            polled_candidates.sort(key=lambda pair: pair[0])
            earliest_due, earliest_window = polled_candidates[0]
            # Coalesce polled wakeups falling within [earliest_due, earliest_due + window].
            cluster_end = earliest_due
            for due, window in polled_candidates:
                if due <= earliest_due + max(earliest_window, window):
                    cluster_end = max(cluster_end, due)
            delay_p = max(1, int(math.ceil(cluster_end - now_m)))
            self._polled_timer_id = GLib.timeout_add_seconds(delay_p, self._on_polled_tick)

    def _on_second_tick(self) -> bool:
        self._second_timer_id = 0
        if self._stopping or self.is_locked() or not self._widgets_shown():
            return False
        self.compute_occlusion()
        any_changed = False
        with self._lock:
            for w in self._placed.values():
                if w.retired or w.occluded or w.kind != 'widget' or w.visibility == 'lock_screen':
                    continue
                if not self._matches_context(w):
                    continue
                pol = self.effective_refresh_policy(w)
                if str(pol.get('effective_mode') or pol.get('mode') or '') == 'second':
                    self._refresh_widget(w, reason='second_tick')
                    any_changed = True
        if any_changed:
            self.publish_state()
        self._schedule_refresh_timers()
        return False

    def _on_polled_tick(self) -> bool:
        self._polled_timer_id = 0
        if self._stopping or self.is_locked() or not self._widgets_shown():
            return False
        self.compute_occlusion()
        now_m = time.monotonic()
        any_changed = False
        with self._lock:
            for w in self._placed.values():
                if w.retired or w.occluded or w.kind != 'widget' or w.visibility == 'lock_screen':
                    continue
                if not self._matches_context(w):
                    continue
                pol = self.effective_refresh_policy(w)
                if str(pol.get('effective_mode') or pol.get('mode') or '') != 'polled':
                    continue
                iv = max(POLLED_SECONDS_MIN, int(pol.get('interval_seconds') or 60))
                coalesce = max(1.0, float(pol.get('coalesce_seconds') or min(30, max(5, iv // 10))))
                due = self._polled_next_due.get(w.widget_id, now_m)
                if due <= now_m + coalesce:
                    self._polled_next_due[w.widget_id] = now_m + iv
                    if self._source_type(w.bundle) == 'usage.screen_time':
                        self._screen_time_tracker.flush()
                    self._refresh_widget(w, reason='polled_tick')
                    any_changed = True
        if any_changed:
            self.publish_state()
        self._schedule_refresh_timers()
        return False

    def _widget_uses_clock(self, w: PlacedWidget) -> bool:
        """Whether the shared minute tick has work for this widget: a clock reading or a source on an interval."""
        if w.kind != 'widget':
            return False
        src_t = str((w.bundle.get('source') or {}).get('type') or 'none')
        if src_t in ('clock', 'world_clock', 'calendar.next', 'calendar.month', 'sky.daylight',
                     'system.telemetry', 'focus.timer', 'time.progress', 'power.devices'):
            return True
        if self._refresh_interval(w.bundle):
            return True
        view_dump = json.dumps(w.bundle.get('view') or {})
        return '"countdown"' in view_dump or '"clockFace"' in view_dump

    def _on_minute_tick(self) -> bool:
        self._minute_timer_id = 0
        if self._stopping or self.is_locked() or not self._widgets_shown():
            return False
        self.compute_occlusion()
        any_changed = False
        with self._lock:
            for w in self._placed.values():
                if not w.retired and not w.occluded and w.visibility != 'lock_screen' and self._matches_context(w):
                    pol = self.effective_refresh_policy(w)
                    eff_mode = str(pol.get('effective_mode') or pol.get('mode') or 'event')
                    if eff_mode in ('minute', 'second') or self._widget_uses_clock(w):
                        self._refresh_widget(w, reason='minute_tick')
                        any_changed = True
        if any_changed:
            self.publish_state()
        self._schedule_next_minute_tick()
        return False

    def _drain_trigger_files(self) -> None:
        if self._stopping or self.is_locked():
            return
        self._drain_wallpaper_drag()
        for name, mode in (
            ('show-widgets', 'browse'),
            ('show-widgets-create', 'create'),
            ('toggle-widgets-peek', 'peek'),
        ):
            trig = self.out_dir / name
            if trig.exists():
                try:
                    trig.unlink(missing_ok=True)
                except OSError:
                    pass
                if mode == 'peek':
                    self.toggle_quick_peek()
                else:
                    self.show_studio(mode=mode)
        import_path = self.out_dir / 'import-widget-path'
        try:
            with self._lock:
                raw_path = import_path.read_text(encoding='utf-8').rstrip('\n')
                import_path.unlink()
        except (OSError, ValueError):
            pass
        else:
            if raw_path:
                self.import_widget_preview(raw_path)
        try:
            (self.out_dir / 'drain-widget-requests').unlink(missing_ok=True)
        except OSError:
            pass

        for directory in self._pending_dirs:
            pending = directory / 'lumen-widgets-pending.jsonl'
            if not pending.is_file():
                continue
            # Claim the current batch without unlinking a new queue created by a writer.
            try:
                with tempfile.TemporaryDirectory(prefix='.widgets-pending-', dir=pending.parent) as claim:
                    batch = Path(claim) / pending.name
                    pending.replace(batch)
                    lines = batch.read_bytes().splitlines()
            except OSError:
                continue
            for line in lines:
                try:
                    msg = json.loads(line)
                except ValueError:
                    continue
                if isinstance(msg, dict) and msg.get('op') in ('pin_object', 'drop_bind'):
                    self._handle_client_op(msg)

    def _poll_triggers(self) -> bool:
        if self._stopping:
            return False
        self._drain_trigger_files()
        return True

    def _drain_wallpaper_drag(self) -> None:
        path = self.runtime_dir / WALLPAPER_DRAG_FILE
        if self._stopping or not path.is_file():
            return
        try:
            with tempfile.TemporaryDirectory(prefix='.widget-drag-', dir=self.runtime_dir) as claim:
                batch = Path(claim) / WALLPAPER_DRAG_FILE
                path.replace(batch)
                msg = json.loads(batch.read_text(encoding='utf-8'))
        except (OSError, ValueError):
            return
        if isinstance(msg, dict):
            self._handle_client_op({**msg, 'op': 'wallpaper_drop_wake'})

    def _cancel_wallpaper_drop_timer(self) -> None:
        timer = self._wallpaper_drop_timer
        self._wallpaper_drop_timer = None
        if isinstance(timer, int):
            GLib.source_remove(timer)
        elif timer is not None:
            timer.cancel()

    def _expire_wallpaper_drop(self, until: float) -> bool:
        with self._lock:
            if not self._stopping and self._wallpaper_drop_until == until:
                self._wallpaper_drop_timer = None
                self._set_wallpaper_drop(False)
        return False

    def _set_wallpaper_drop(self, active: bool, paths: Any = None) -> None:
        safe_paths = []
        if active and isinstance(paths, list):
            safe_paths = [str(path) for raw in paths if (path := _local_path(raw, self.home_dir)) is not None]
        with self._lock:
            changed = (active, safe_paths) != (self._wallpaper_drop_active, self._wallpaper_drop_paths)
            self._cancel_wallpaper_drop_timer()
            self._wallpaper_drop_active = active
            self._wallpaper_drop_paths = safe_paths
            self._wallpaper_drop_until = time.monotonic() + 12 if active else 0.0
            if active:
                if self.desktop is not None and GLib is not None:
                    self._wallpaper_drop_timer = GLib.timeout_add(12000, self._expire_wallpaper_drop, self._wallpaper_drop_until)
                else:
                    timer = threading.Timer(12, self._expire_wallpaper_drop, args=(self._wallpaper_drop_until,))
                    timer.daemon = True
                    self._wallpaper_drop_timer = timer
                    timer.start()
                self._ensure_host_process()
            if changed:
                self.publish_state()
                if not active:
                    self._retire_host_if_idle()

    def _refresh_all_visible(self, *, reason: str) -> None:
        if self.is_locked() or not self._widgets_shown():
            return
        changed = self.compute_occlusion()
        event_sources = {
            'mpris': ('media.mpris',),
            'continuity': ('continuity.peer',),
            'upower': tuple(UPOWER_SOURCE_TYPES),
            'screen_time': ('usage.screen_time',),
            'mail_store': ('mail.peek',),
        }.get(reason)
        with self._lock:
            for w in self._placed.values():
                if event_sources and self._source_type(w.bundle) not in event_sources:
                    if reason != 'continuity' or w.moment != 'continuity_paired':
                        continue
                if not w.retired and not w.occluded and self._matches_context(w):
                    self._refresh_widget(w, reason=reason)
                    changed = True
        if event_sources and changed:
            self.publish_state()

    def _refresh_widget(
        self,
        w: PlacedWidget,
        *,
        reason: str,
        sync_python: bool = False,
        action: str | None = None,
        action_args: dict[str, Any] | None = None,
    ) -> None:
        if self.is_locked() or w.retired:
            return
        if not self._widgets_shown() and reason not in ('install', 'action', 'retry'):
            return
        if w.occluded and reason not in ('install', 'action', 'hot_reload', 'revealed'):
            return
        if w.parked_display and reason not in ('install', 'action'):
            return
        w.wakeup_count += 1
        src_cfg = w.bundle.get('source') or {'type': 'none'}
        src_type = str(src_cfg.get('type') or ('python' if src_cfg.get('file') else 'none'))
        if src_type in UPOWER_SOURCE_TYPES:
            self._upower_connection()
        elif src_type == 'mail.peek':
            self._ensure_mail_store_watchers()
        eff_settings = _effective_settings(w.bundle, w.settings)

        try:
            if src_type == 'none':
                w.last_good_data = dict(w.bundle.get('sample') or {})
                w.last_updated_ts = time.time()
                w.last_error = ''
            elif src_type == 'clock':
                now_local = datetime.now().astimezone()
                sample = dict(w.bundle.get('sample') or {})
                t_raw = eff_settings.get('target_date') or eff_settings.get('kickoff') or sample.get('target_iso') or ''
                sample.update({
                    'clock': clock_format.format_time(now_local, mode=_time_mode(eff_settings.get('time_format'))),
                    'day_date': clock_format.format_date(now_local, weekday=True),
                    'hour': now_local.hour,
                    'minute': now_local.minute,
                    'target_iso': str(t_raw),
                    'date_subtitle': f"{str(t_raw)[:10]} · Local",
                })
                w.last_good_data = sample
                w.last_updated_ts = time.time()
                w.last_error = ''
            elif src_type in ('world_clock', 'sky.daylight'):
                raw_cities = str(eff_settings.get('cities') or '').strip()
                if raw_cities:
                    city_list = [c.strip() for c in raw_cities.split(',') if c.strip()][:4]
                    rows = []
                    for c_name in city_list:
                        sky = compute_solar_sky(c_name, time_format=eff_settings.get('time_format'))
                        rows.append({
                            'title': sky['city'],
                            'detail': sky['clock'],
                            'icon': sky['symbol'],
                        })
                    w.last_good_data = {'cities_rows': rows}
                else:
                    city = str(eff_settings.get('city') or 'Tokyo')
                    if src_type == 'sky.daylight' and city.strip().lower() not in WORLD_CITIES:
                        w.last_good_data = {'phase': 'Daylight unavailable'}
                    else:
                        w.last_good_data = compute_solar_sky(city, time_format=eff_settings.get('time_format'))
                w.last_updated_ts = time.time()
                w.last_error = ''
            elif reader := self._store_reader(src_type, eff_settings, w.bundle, w.state):
                if self._off_loop():
                    self._read_in_background(w, reader)
                    return
                w.last_good_data = reader()
                w.last_updated_ts = time.time()
                w.last_error = ''
            elif src_type == 'power.devices':
                w.last_good_data = self._resolve_power_devices()
                w.last_updated_ts = time.time()
                w.last_error = ''
            elif src_type == 'focus.timer':
                w.last_good_data = self._resolve_focus_timer(w, eff_settings)
                w.last_updated_ts = time.time()
                w.last_error = ''
            elif src_type == 'time.progress':
                w.last_good_data = self._resolve_time_progress()
                w.last_updated_ts = time.time()
                w.last_error = ''
            elif src_type == 'calendar.next':
                background = self.desktop is not None and GLib is not None
                if background:
                    self._request_online_calendar()
                if self._off_loop():
                    self._read_next_event(w)
                    return
                w.last_good_data = self._resolve_calendar_next(
                    eff_settings, online=self._online_events if background else None)
                w.last_updated_ts = time.time()
                w.last_error = ''
            elif src_type == 'contact.card':
                w.last_good_data = dict(w.bundle['sample'])     # pinned
                w.last_updated_ts = time.time()
                w.last_error = ''
            elif src_type == 'activities.live':
                w.last_good_data = self._resolve_activities_live(eff_settings)
                w.last_updated_ts = time.time()
                w.last_error = ''
            elif src_type == 'bookmark.work':
                w.last_good_data = self._resolve_work_bookmark(w, eff_settings)
                w.last_updated_ts = time.time()
                w.last_error = ''
            elif src_type == 'habit.checkin':
                w.last_good_data = self._resolve_habit_checkin(w, eff_settings)
                w.last_updated_ts = time.time()
                w.last_error = ''
            elif src_type == 'system.disk':
                w.last_good_data = self._resolve_system_disk()
                w.last_updated_ts = time.time()
                w.last_error = ''
            elif src_type == 'system.telemetry':
                w.last_good_data = self.telemetry.read()
                w.last_updated_ts = time.time()
                w.last_error = ''
            elif src_type == 'continuity.peer':
                w.last_good_data = self._resolve_continuity_peer()
                w.last_updated_ts = time.time()
                w.last_error = ''
            elif (plugin_res := self._plugin_registry.resolve_source(src_type, self, eff_settings, w.state))[0]:
                w.last_good_data = plugin_res[1]
                w.last_updated_ts = time.time()
                w.last_error = ''
                if src_type in ('news.rss_digest', 'finance.stocks'):
                    self._schedule_network_plugin_fetch(w, eff_settings, reason)
            elif src_type == 'python' or src_type in NETWORK_SOURCES:
                if src_type == 'python' and w.crash_count >= 3 and reason not in ('hot_reload', 'retry', 'install'):
                    return
                if reason in ('minute_tick', 'revealed', 'startup', 'quick_peek', 'scene_switch', 'unlocked',
                              'desktop_enabled') and not self._refresh_due(w):
                    return
                # A fetch or a script can take seconds, so under the shell it never runs on the main loop.
                threaded = self.desktop is not None and GLib is not None
                if os.environ.get('LUMEN_WIDGETS_SYNC_PROVIDERS') == '1' or (sync_python and not threaded):
                    self._run_live_source_sync(w, eff_settings, action=action, action_args=action_args)
                elif action is not None or not w.refresh_queued:
                    # While slow servers keep the workers busy, one refresh waits per widget, not one per tick.
                    w.refresh_queued = True
                    self._executor.submit(self._run_live_source_async, w, eff_settings, reason, action, action_args)
                    return
                else:
                    return
        except Exception as exc:
            w.last_error = str(exc)[:200]

        self._evaluate_until_predicate(w)

    def _store_reader(self, src_type: str, settings: dict[str, Any], bundle: dict[str, Any],
                      state: dict[str, Any]) -> Callable[[], dict[str, Any] | None] | None:
        """How to read a source that is somebody's folder, an app's files or another program."""
        if src_type == 'files.folder':
            return lambda: self._resolve_files_folder(settings, bundle)
        if src_type == 'files.photos':
            return lambda: self._resolve_files_photos(settings)
        if src_type == 'contact.card' and not (bundle.get('source') or {}).get('pinned'):
            return lambda: self._resolve_contact_card(settings)
        if src_type == 'calendar.month':
            return self._resolve_calendar_month
        if src_type == 'media.mpris':
            return lambda: self._resolve_media_mpris(settings)
        if src_type == 'mail.peek' and self._plugin_registry.plugin_for_source(src_type) is not None:
            return lambda: self._plugin_registry.resolve_source(src_type, self, settings, state)[1]
        if src_type in widget_producers.SOURCES:
            return lambda: widget_producers.resolve(src_type, settings, self.home_dir)
        return None

    def _off_loop(self) -> bool:
        """Under the shell, reading a file, a player or the keyring never happens on its main loop."""
        return (self.desktop is not None and GLib is not None
                and os.environ.get('LUMEN_WIDGETS_SYNC_PROVIDERS') != '1')

    def _read_next_event(self, w: PlacedWidget) -> None:
        self._read_in_background(w, lambda: self._resolve_calendar_next(
            _effective_settings(w.bundle, w.settings), online=self._online_events))

    def _read_in_background(self, w: PlacedWidget, read: Callable[[], dict[str, Any] | None]) -> None:
        """A folder on a share that is gone, or a player that hangs, never holds up the shell."""
        w.queued_read = read
        if w.refresh_queued:
            w.refresh_again = True
            return
        w.refresh_queued = True

        def run() -> None:
            while True:
                w.refresh_again = False
                data, error = None, ''
                try:
                    data = w.queued_read()
                except Exception as exc:
                    error = str(exc)[:200]
                with self._lock:
                    if w.refresh_again and not self._stopping:
                        continue
                    w.refresh_queued = False
                    if self._placed.get(w.widget_id) is not w or w.retired:
                        return
                    changed = error != w.last_error or (not error and data != w.last_good_data)
                    if not error:
                        w.last_good_data, w.last_updated_ts = data, time.time()
                    w.last_error = error
                    self._evaluate_until_predicate(w)
                if changed:
                    self._publish_soon()
                return

        try:
            self._executor.submit(run)
        except RuntimeError:    # shutting down
            w.refresh_queued = False

    @staticmethod
    def _source_type(bundle: dict[str, Any]) -> str:
        src_cfg = bundle.get('source') if isinstance(bundle.get('source'), dict) else {}
        return str(src_cfg.get('type') or ('python' if src_cfg.get('file') else 'none'))

    @staticmethod
    def _declared_hosts(bundle: dict[str, Any]) -> list[str]:
        grants = bundle.get('grants') if isinstance(bundle.get('grants'), dict) else {}
        src_cfg = bundle.get('source') if isinstance(bundle.get('source'), dict) else {}
        return [str(h).strip().lower() for h in (grants.get('hosts') or src_cfg.get('hosts') or []) if str(h).strip()]

    def _reaches_network(self, bundle: dict[str, Any]) -> bool:
        return self._source_type(bundle) in NETWORK_SOURCES or bool(self._declared_hosts(bundle))

    def _refresh_interval(self, bundle: dict[str, Any]) -> int:
        """Seconds between refreshes of a scripted or network source while its card is visible. 0 means never."""
        src_cfg = bundle.get('source') if isinstance(bundle.get('source'), dict) else {}
        src_type = self._source_type(bundle)
        if src_type != 'python' and src_type not in NETWORK_SOURCES:
            return 0
        every = src_cfg.get('refresh_seconds')
        if type(every) is not int:
            every = widget_weather.REFRESH_SECONDS if self._reaches_network(bundle) else 0
        return max(REFRESH_SECONDS_MIN, min(REFRESH_SECONDS_MAX, every)) if every else 0

    def _refresh_due(self, w: PlacedWidget) -> bool:
        """Whether a scripted or network source is stale enough to read again without being asked."""
        if not w.last_attempt_ts:
            return True
        every = self._refresh_interval(w.bundle)
        if not every:
            return False
        if w.last_fetch_offline:
            every = min(every, REFRESH_RETRY_SECONDS)
        return time.time() - w.last_attempt_ts >= every

    def _run_live_source_sync(
        self,
        w: PlacedWidget,
        eff_settings: dict[str, Any],
        *,
        action: str | None = None,
        action_args: dict[str, Any] | None = None,
    ) -> None:
        w.last_attempt_ts = time.time()
        if self._source_type(w.bundle) == widget_weather.SOURCE:
            self._run_weather_sync(w, eff_settings)
        else:
            self._run_widget_python_sync(w, eff_settings, action=action, action_args=action_args)

    def _source_inputs(self, bundle: dict[str, Any], widget_id: str,
                       typed: dict[str, tuple[str, str]] | None = None) -> SourceInputs:
        """My place and the keys this widget was granted. `typed` holds keys entered for a draft.

        A key is released only for the host it was entered for, whatever the widget's files say now.
        """
        inputs = SourceInputs(place=my_place.read_place() if uses_place(bundle) else None)
        for key in secret_settings(bundle):
            host = _secret_host(bundle, key)
            value, typed_for = (typed or {}).get(key, ('', ''))
            try:
                inputs.secrets[key] = value if value and typed_for == host else (
                    self.secrets.get(widget_id, key, host) if widget_id else '')
            except widget_secrets.SecretError as exc:
                inputs.problem = str(exc)
        return inputs

    def _secret_flags(self, bundle: dict[str, Any], widget_id: str,
                      typed: dict[str, tuple[str, str]] | None = None) -> dict[str, bool]:
        """Which keys are saved, for the form on the back. Answered from memory: it never waits on the keyring."""
        flags = {}
        for key in secret_settings(bundle):
            host = _secret_host(bundle, key)
            flags[key] = (typed or {}).get(key, ('', ''))[1] == host and bool(host) or (
                bool(widget_id) and self.secrets.known(widget_id, key, host))
        return flags

    def _store_secret(self, widget_id: str, bundle: dict[str, Any], key: str, value: str, host: str = '') -> None:
        spec = secret_settings(bundle).get(key, {})
        name = f"LumenStep widget · {bundle.get('name') or 'Widget'} · {spec.get('label') or key}"
        self.secrets.put(widget_id, key, value, host or _secret_host(bundle, key), name)

    def _with_keyring(self, work: Callable[[], None], then: Callable[[str], dict[str, Any]]) -> dict[str, Any]:
        """Do `work` on the keyring, then go on with what went wrong, or ''.

        The keyring can wait for the person to unlock it, so under the shell the main loop never waits
        with it: the answer then only says that the work has begun. Requests keep their order.
        """
        def run() -> str:
            try:
                work()
            except widget_secrets.SecretError as exc:
                return str(exc)
            return ''

        if not self.secrets.may_wait or not self._off_loop():
            return then(run())

        def finish(future: Any) -> bool:
            if not self._stopping:
                then(future.result())
            return False

        self._keys_executor.submit(run).add_done_callback(lambda future: GLib.idle_add(finish, future))
        return {'ok': True}

    def _drop_secrets(self, w: PlacedWidget) -> None:
        """Take a widget's keys out of the keyring, and keep them in memory so Undo can put them back."""
        keys = list(secret_settings(w.bundle))
        if not keys:
            return

        def work() -> None:
            w.held_secrets = {
                key: (value, host) for key in keys
                if (host := _secret_host(w.bundle, key)) and (value := self.secrets.get(w.widget_id, key, host))}
            self.secrets.drop(w.widget_id)

        def then(error: str) -> dict[str, Any]:
            if error:
                print('Could not remove a widget key from the keyring:', error, file=sys.stderr, flush=True)
            return {'ok': not error}

        self._with_keyring(work, then)

    def _run_weather_sync(self, w: PlacedWidget, eff_settings: dict[str, Any]) -> None:
        hosts = [h for h in self._declared_hosts(w.bundle) if h in widget_weather.HOSTS]
        try:
            data, state = widget_weather.resolve(eff_settings, w.state, lambda url: w.http_fetcher.fetch(url, hosts),
                                                 my_place.read_place())
        except widget_weather.WeatherError as exc:
            w.last_good_data, w.notice, w.last_error = None, str(exc), ''
            w.last_updated_ts, w.last_fetch_offline = time.time(), False
            return
        except (URLError, OSError, ValueError, HTTPException) as exc:
            w.last_fetch_offline = not isinstance(exc, (HTTPError, ValueError))
            w.last_error = '' if w.last_fetch_offline else str(exc)[:220]
            if w.last_good_data is None:
                w.notice = 'Waiting for a connection.' if w.last_fetch_offline else 'The forecast is unavailable right now.'
            return
        w.state, w.last_good_data = state, data
        w.notice, w.last_error, w.last_fetch_offline = '', '', False
        w.last_updated_ts = time.time()

    def _run_widget_python_sync(
        self,
        w: PlacedWidget,
        eff_settings: dict[str, Any],
        *,
        action: str | None = None,
        action_args: dict[str, Any] | None = None,
    ) -> None:
        if not w.source_py:
            raise RuntimeError('Missing source.py in Python widget')
        bdir = self._bundle_dir(w.widget_id)
        spath = bdir / 'source.py'
        temp_dir: tempfile.TemporaryDirectory[str] | None = None
        if not spath.is_file():
            temp_dir = tempfile.TemporaryDirectory(prefix='lumen-wsrc-')
            spath = Path(temp_dir.name) / 'source.py'
            spath.write_text(w.source_py, encoding='utf-8')
        try:
            scheme = 'light'
            if self.desktop is not None and getattr(self.desktop, 'settings', None) is not None:
                scheme = self.desktop.settings.appearance.effective_scheme()
            inputs = self._source_inputs(w.bundle, w.widget_id)
            data, w.state = run_scripted_source(
                w.bundle, spath, eff_settings, w.state, w.http_fetcher,
                payload={'widget_id': w.widget_id, 'size': w.size, 'appearance': scheme,
                         'action': action, 'args': action_args or {}}, inputs=inputs)
            w.last_good_data = data
            w.last_updated_ts = time.time()
            w.last_error = ''
            # With nothing to show, say what the owner still has to supply rather than the plain empty message.
            w.notice = missing_inputs(w.bundle, inputs) if data is None else ''
            w.last_fetch_offline = False
            w.crash_count = 0
        except WidgetFetchError as exc:
            w.last_fetch_offline = exc.offline
            w.last_error = '' if exc.offline else str(exc)
            if w.last_good_data is None:
                w.notice = ('Waiting for a connection.' if exc.offline
                            else 'Its data source did not answer. Flip the card for details.')
        except Exception as exc:
            w.crash_count += 1
            w.last_error = str(exc)[:220]
            w.last_fetch_offline = False
            if w.last_good_data is None:
                w.notice = 'This widget ran into a problem. Flip the card for details.'
        finally:
            if temp_dir is not None:
                temp_dir.cleanup()

    def _run_live_source_async(
        self,
        w: PlacedWidget,
        eff_settings: dict[str, Any],
        reason: str,
        action: str | None,
        action_args: dict[str, Any] | None,
    ) -> None:
        with self._lock:
            w.refresh_queued = False
            if self._placed.get(w.widget_id) is not w or w.retired or self.is_locked():
                return
            if not self._widgets_shown() and reason != 'action':
                return
        self._run_live_source_sync(w, eff_settings, action=action, action_args=action_args)
        with self._lock:
            if self._placed.get(w.widget_id) is w:
                self._evaluate_until_predicate(w)
                self._save_persisted()
        self._publish_soon()

    def _evaluate_until_predicate(self, w: PlacedWidget) -> None:
        until = w.bundle.get('until')
        if not isinstance(until, dict):
            return
        utype = str(until.get('type') or '')
        done = False
        eff_s = _effective_settings(w.bundle, w.settings)
        if utype == 'countdown_reached':
            tkey = str(until.get('target_setting') or 'target_date')
            tval = eff_s.get(tkey) or (w.last_good_data or {}).get('target_iso')
            _, done = format_countdown_value(tval)
        elif utype == 'activities_idle':
            # Only a job that ran can finish, and new work reopens the card.
            if w.last_good_data is not None:
                w.state['saw_activity'] = True
                w.completed = False
            done = w.last_good_data is None and bool(w.state.get('saw_activity'))
        elif utype == 'field_equals':
            fld = str(until.get('field') or '')
            expected = until.get('value')
            if isinstance(w.last_good_data, dict) and w.last_good_data.get(fld) == expected:
                done = True
            elif w.state.get(fld) == expected:
                done = True
        if done:
            w.completed = True
            if bool(until.get('auto_retire')):
                w.retired = True

    # ------------------------------------------------------------------
    # Built-in Zero-Process Desktop Object Resolvers
    # ------------------------------------------------------------------

    def _resolve_calendar_next(
        self, settings: dict[str, Any], *, online: list[dict[str, Any]] | None = None,
    ) -> dict[str, Any] | None:
        """The next event from local and online calendars. `online` avoids a read that can block."""
        if clock_calendar is None:
            return None
        today_d = date.today()
        events = clock_calendar.read_local_events_in_range(today_d, today_d + timedelta(days=30), home=self.home_dir)
        events += self._read_online_calendar() if online is None else online
        filt = str(settings.get('calendar_filter') or '').strip().lower()
        now_dt = datetime.now().astimezone()
        upcoming: list[tuple[date, bool, datetime, str, str]] = []
        for ev in events:
            title = str(ev.get('title') or '').strip()
            occ = ev.get('start')
            if not title or not isinstance(occ, datetime):
                continue
            if filt and filt not in title.lower():
                continue
            occ_aware = occ if occ.tzinfo is not None else occ.astimezone()
            all_day = bool(ev.get('allDay'))
            if all_day:
                last = ev.get('lastDate')
                if (last if isinstance(last, date) else occ_aware.date()) < today_d:
                    continue
            elif occ_aware < now_dt - timedelta(minutes=15):
                continue
            # An event already under way counts for today.
            upcoming.append((max(occ_aware.date(), today_d), all_day, occ_aware, title, str(ev.get('location') or '')))
        if not upcoming:
            return None
        # Within a day, an appointment with a time leads an all-day banner, whose midnight start sorts first.
        upcoming.sort(key=lambda t: t[:3])
        day, all_day, first_dt, title, location = upcoming[0]
        day_name = {0: 'Today', 1: 'Tomorrow'}.get((day - today_d).days) or clock_format.format_date(day)
        start_iso = first_dt.isoformat()
        mode = clock_format.effective_clock_format()
        if all_day:
            when = f'{day_name} · All day'
            if day == today_d:
                start_iso = ''  # its midnight has passed, so there is nothing to count down to
        elif first_dt <= now_dt:
            when = f'Now · {clock_format.format_time(first_dt, mode=mode)}'
            start_iso = ''
        else:
            when = f'{day_name} · {clock_format.format_time(first_dt, mode=mode)}'
        return {
            'title': title,
            'start_iso': start_iso,
            'when_label': f'{when} · {location}' if location else when,
            'location': location,
            'upcoming': [
                {'title': t, 'detail': 'All day' if ad else clock_format.format_time(dt, mode=mode)}
                for _, ad, dt, t, _ in upcoming[:3]
            ],
        }

    def _read_online_calendar(self) -> list[dict[str, Any]]:
        """Online Accounts events from `library.sock`. Can block, so the shell reads them off its main thread.

        A calendar that does not answer keeps the events it last returned.
        """
        today_d = date.today()
        failed: list[str] = []
        events = clock_calendar.fetch_online_events_in_range(
            today_d, today_d + timedelta(days=30), runtime_dir=self.runtime_dir, home=self.home_dir, failed=failed)
        with self._lock:
            events += [ev for ev in self._online_events if '*' in failed or ev.get('source') in failed]
            self._online_events = events
            return list(events)

    def _request_online_calendar(self) -> None:
        """Start one background read. Requests made meanwhile share a single follow-up."""
        with self._lock:
            if self._online_reading:
                self._online_read_again = True
                return
            self._online_reading = True
        try:
            self._executor.submit(self._run_online_calendar)
        except RuntimeError:  # shutting down
            self._online_reading = False

    def _run_online_calendar(self) -> None:
        while True:
            try:
                self._read_online_calendar()
            except Exception as exc:
                print(f'Desktop widgets could not read online calendars: {exc}', file=sys.stderr)
            with self._lock:
                again = self._online_read_again and not self._stopping
                self._online_read_again = False
                if not again:
                    self._online_reading = False
                    break
        if not self._stopping:
            GLib.idle_add(self._apply_online_calendar)

    def _apply_online_calendar(self) -> bool:
        with self._lock:
            if self._stopping or self.is_locked():
                return False
            for w in self._placed.values():
                if self._source_type(w.bundle) == 'calendar.next' and not w.retired and not w.occluded:
                    self._read_next_event(w)
        return False

    def _resolve_files_folder(self, settings: dict[str, Any], bundle: dict[str, Any]) -> dict[str, Any] | None:
        raw_p = str(settings.get('folder') or '').strip()
        if not raw_p:
            return None
        folder = Path(os.path.expanduser(raw_p))
        if is_protected_path(folder):
            raise PermissionError(f'Protected path denied: {raw_p}')
        if not folder.is_dir():
            return None
        entries = []
        total_bytes = 0
        for child in folder.iterdir():
            if child.name.startswith('.'):
                continue
            try:
                st = child.stat()
            except OSError:
                continue
            total_bytes += st.st_size if stat.S_ISREG(st.st_mode) else 0
            entries.append((st.st_mtime, child.name, str(child)))
        entries.sort(key=lambda t: t[0], reverse=True)
        if not entries:
            return None
        return {
            'folder_name': folder.name or str(folder),
            'count': str(len(entries)),
            'size_human': _human_bytes(total_bytes),
            'recent': [
                {
                    'title': name,
                    'detail': _relative_age(mtime),
                    'action': 'files.reveal',
                    'target': full_p,
                }
                for mtime, name, full_p in entries[:4]
            ],
        }

    def _resolve_contact_card(self, settings: dict[str, Any]) -> dict[str, Any] | None:
        query = str(settings.get('query') or settings.get('email') or settings.get('name') or '').strip()
        contacts = search_contacts_stores(Path.home(), query=query, max_results=5)
        if not contacts:
            return None
        chosen = contacts[0]
        emails = chosen.get('emails') if isinstance(chosen.get('emails'), list) else []
        email_addr = str(chosen.get('email') or (emails[0] if emails else '') or '')
        return {
            'name': str(chosen.get('name') or chosen.get('fullName') or 'Contact'),
            'email': email_addr,
            'organization': str(chosen.get('organization') or 'Contact card'),
        }

    def _resolve_activities_live(self, settings: dict[str, Any]) -> dict[str, Any] | None:
        filt = str(settings.get('filter_app') or '').strip().lower()
        rows = []
        if self.desktop is not None and getattr(self.desktop, 'activities', None) is not None:
            act = self.desktop.activities
            raw_list = getattr(act, 'snapshot_rows', None)
            items = raw_list() if callable(raw_list) else list(getattr(act, 'jobs', {}).values() if isinstance(getattr(act, 'jobs', None), dict) else [])
            for item in items:
                if not isinstance(item, dict):
                    continue
                app_lbl = str(item.get('app') or item.get('source') or '')
                if filt and filt not in app_lbl.lower():
                    continue
                title = str(item.get('title') or item.get('label') or app_lbl or 'Job')
                comp = item.get('completed')
                tot = item.get('total')
                pct = int(round((float(comp) / float(tot)) * 100)) if isinstance(comp, (int, float)) and isinstance(tot, (int, float)) and tot > 0 else 50
                rows.append((title, pct))
        if not rows:
            return None
        first_title, first_pct = rows[0]
        return {
            'headline': first_title,
            'count_label': f'{len(rows)} active {"job" if len(rows) == 1 else "jobs"}',
            'progress_pct': first_pct,
            'jobs': [{'title': t, 'detail': f'{p}%'} for t, p in rows[:3]],
        }

    def _resolve_work_bookmark(self, w: PlacedWidget, settings: dict[str, Any]) -> dict[str, Any]:
        snap = w.state.get('snapshot') if isinstance(w.state.get('snapshot'), dict) else {}
        wins = snap.get('windows') if isinstance(snap.get('windows'), list) else []
        files = snap.get('files') if isinstance(snap.get('files'), list) else []
        ws_name = str(snap.get('workspace_name') or 'Desk 1')
        parts = [f'{len(wins)} {"window" if len(wins) == 1 else "windows"}']
        if files:
            parts.append(f'{len(files)} {"file" if len(files) == 1 else "files"}')
        parts.append(ws_name)
        saved = clock_format.format_value(snap.get('saved_iso'))
        return {
            'note': str(settings.get('note') or 'Saved working state'),
            'summary': ' · '.join(parts),
            'saved_at': f'Saved {saved}' if saved else str(snap.get('saved_label') or 'Ready to capture'),
        }

    def _resolve_habit_checkin(self, w: PlacedWidget, settings: dict[str, Any]) -> dict[str, Any]:
        today = date.today().isoformat()
        by_day = dict(w.state.get('by_day') or {}) if isinstance(w.state.get('by_day'), dict) else {}
        today_count = int(by_day.get(today, w.state.get('count', 0)) or 0)
        hist = []
        streak = 0
        for offset in range(6, -1, -1):
            d = (date.today() - timedelta(days=offset)).isoformat()
            val = int(by_day.get(d, today_count if offset == 0 else 0) or 0)
            hist.append(val)
        for offset in range(0, 30):
            d = (date.today() - timedelta(days=offset)).isoformat()
            val = int(by_day.get(d, today_count if offset == 0 else 0) or 0)
            if val > 0:
                streak += 1
            elif offset > 0:
                break
        goal = max(1, int(settings.get('goal') or 4))
        return {
            'question': str(settings.get('question') or 'Daily Check-In'),
            'count': today_count,
            'goal': goal,
            'unit': str(settings.get('unit') or ''),
            'streak': f'{streak}-day streak' if streak else 'Start today',
            'history': hist,
        }

    def _resolve_system_disk(self) -> dict[str, Any]:
        st = os.statvfs(str(Path.home()) if Path.home().exists() else '/')
        total = st.f_blocks * st.f_frsize
        free = st.f_bavail * st.f_frsize
        used = max(0, total - free)
        pct = int(round((used / total) * 100)) if total > 0 else 0
        return {
            'free_gb': f'{free / (1024 ** 3):.1f}',
            'used_pct': pct,
            'detail': f'{used / (1024 ** 3):.0f} GB of {total / (1024 ** 3):.0f} GB used',
            'free_detail': f'{free / (1024 ** 3):.0f} GB free of {total / (1024 ** 3):.0f} GB',
        }

    def _read_widget_fixture(self, name: str) -> dict[str, Any] | None:
        try:
            data = json.loads((self.runtime_dir / name).read_text(encoding='utf-8'))
        except (OSError, ValueError):
            return None
        return data if isinstance(data, dict) else None

    def _mpris_connection(self) -> Any:
        if self._mpris_bus is not None and not self._mpris_bus.is_closed():
            return self._mpris_bus
        if Gio is None:
            return None
        try:
            bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
        except GLib.Error:
            return None
        self._mpris_bus = bus
        self._mpris_subscriptions = [
            bus.signal_subscribe(None, DBUS_PROPERTIES, 'PropertiesChanged', MPRIS_PATH, MPRIS_PLAYER,
                                 Gio.DBusSignalFlags.NONE, self._on_mpris_changed),
            bus.signal_subscribe(None, MPRIS_PLAYER, 'Seeked', MPRIS_PATH, None,
                                 Gio.DBusSignalFlags.NONE, self._on_mpris_changed),
            bus.signal_subscribe('org.freedesktop.DBus', 'org.freedesktop.DBus', 'NameOwnerChanged',
                                 '/org/freedesktop/DBus', MPRIS_PREFIX.rstrip('.'),
                                 Gio.DBusSignalFlags.MATCH_ARG0_NAMESPACE, self._on_mpris_changed),
        ]
        return bus

    def _on_mpris_changed(self, _bus: Any, _sender: str, _path: str, _interface: str, signal: str,
                          params: Any) -> None:
        if self._stopping:
            return
        if signal == 'PropertiesChanged':
            _, changed, invalidated = params.unpack()
            if not {'Metadata', 'PlaybackStatus'}.intersection(changed.keys() | set(invalidated)):
                return
        self._refresh_all_visible(reason='mpris')

    def _upower_connection(self) -> Any:
        if self._upower_bus is not None and not self._upower_bus.is_closed():
            return self._upower_bus
        if self._stopping or self._upower_unavailable or Gio is None:
            return None
        try:
            bus = Gio.bus_get_sync(Gio.BusType.SYSTEM, None)
        except Exception:
            self._upower_unavailable = True
            return None
        if bus is None:
            self._upower_unavailable = True
            return None
        subs: list[int] = []
        try:
            subs.append(bus.signal_subscribe(
                UPOWER_BUS_NAME, UPOWER_IFACE, 'DeviceAdded', UPOWER_PATH, None,
                Gio.DBusSignalFlags.NONE, self._on_upower_changed,
            ))
            subs.append(bus.signal_subscribe(
                UPOWER_BUS_NAME, UPOWER_IFACE, 'DeviceRemoved', UPOWER_PATH, None,
                Gio.DBusSignalFlags.NONE, self._on_upower_changed,
            ))
            subs.append(bus.signal_subscribe(
                UPOWER_BUS_NAME, DBUS_PROPERTIES, 'PropertiesChanged', None, UPOWER_DEVICE_IFACE,
                Gio.DBusSignalFlags.NONE, self._on_upower_changed,
            ))
        except Exception:
            for subscription in subs:
                try:
                    bus.signal_unsubscribe(subscription)
                except Exception:
                    pass
            self._upower_unavailable = True
            return None
        self._upower_bus = bus
        self._upower_subscriptions = subs
        return bus

    def _detach_upower(self) -> None:
        bus = self._upower_bus
        subs = list(self._upower_subscriptions)
        self._upower_subscriptions.clear()
        self._upower_bus = None
        if bus is not None:
            for subscription in subs:
                try:
                    bus.signal_unsubscribe(subscription)
                except Exception:
                    pass

    def _on_upower_changed(self, _bus: Any, _sender: str, path: str, _interface: str, signal: str,
                           params: Any) -> None:
        if self._stopping or self.is_locked():
            return
        if signal == 'PropertiesChanged':
            if path and not path.startswith(UPOWER_DEVICES_PREFIX):
                return
            unpacked = params.unpack() if hasattr(params, 'unpack') else params
            if not isinstance(unpacked, (tuple, list)) or len(unpacked) < 3:
                return
            iface_name, changed, invalidated = unpacked[0], unpacked[1], unpacked[2]
            if iface_name and iface_name != UPOWER_DEVICE_IFACE:
                return
            changed_keys = set(changed.keys()) if isinstance(changed, dict) else set()
            invalidated_keys = set(invalidated) if isinstance(invalidated, (list, tuple, set)) else set()
            if not UPOWER_WATCHED_PROPERTIES.intersection(changed_keys | invalidated_keys):
                return
        elif signal not in ('DeviceAdded', 'DeviceRemoved'):
            return
        self._refresh_all_visible(reason='upower')
        self._schedule_refresh_timers()

    def _local_mail_dirs(self) -> list[Path]:
        candidates: list[Path] = []
        override = (os.environ.get('LUMEN_MAIL_LOCAL_DIR') or '').strip()
        if override:
            candidates.append(Path(override))
        if self._isolated_home_allowed():
            candidates.append(self.home_dir / 'Mailboxes')
            candidates.append(self.home_dir / 'GNUstep' / 'Library' / 'LumenMail' / 'Mailboxes')
        seen: set[Path] = set()
        out: list[Path] = []
        uid = os.getuid()
        for raw_dir in candidates:
            if '..' in raw_dir.parts:
                continue
            try:
                if raw_dir.is_symlink():
                    continue
                resolved = raw_dir.resolve()
                if is_protected_path(resolved) or is_protected_path(resolved, self.home_dir):
                    continue
                st = resolved.stat()
            except OSError:
                continue
            if not stat.S_ISDIR(st.st_mode) or st.st_uid != uid or resolved in seen:
                continue
            seen.add(resolved)
            out.append(resolved)
        return out

    def _local_mail_sqlite_paths(self) -> list[Path]:
        if not self._isolated_home_allowed():
            return []
        lib_root = self.home_dir / '.local' / 'share' / 'lumenstep' / 'library'
        if not lib_root.is_dir():
            return []
        uid = os.getuid()
        out: list[Path] = []
        try:
            db_paths = sorted(lib_root.glob('*/library.sqlite'))
        except OSError:
            return []
        for db_path in db_paths:
            try:
                if db_path.is_symlink():
                    continue
                resolved = db_path.resolve()
                if is_protected_path(resolved) or is_protected_path(resolved, self.home_dir):
                    continue
                st = resolved.stat()
            except OSError:
                continue
            if stat.S_ISREG(st.st_mode) and st.st_uid == uid:
                out.append(resolved)
        return out

    @staticmethod
    def _format_mail_time(stamp: float, raw_date: str) -> str:
        if stamp > 0:
            try:
                dt = datetime.fromtimestamp(stamp).astimezone()
                today = datetime.now().astimezone().date()
                if dt.date() == today:
                    return dt.strftime('%H:%M')
                if dt.date() == today - timedelta(days=1):
                    return 'Yday'
                return dt.strftime('%b %-d')
            except (OverflowError, OSError, ValueError):
                pass
        return ' '.join(str(raw_date or '').split())[:12]

    def read_local_mail_peek(self, *, max_messages: int = 25) -> dict[str, Any] | None:
        """Read-only summary of local LumenStep Mail mbox and SQLite stores."""
        items: list[tuple[float, int, dict[str, Any]]] = []
        store_found = False
        order_idx = 0
        uid = os.getuid()

        for mdir in self._local_mail_dirs():
            flags: dict[str, Any] = {}
            flags_path = mdir / '.lumen-flags.plist'
            if flags_path.is_file() and not flags_path.is_symlink():
                try:
                    loaded_flags = plistlib.loads(flags_path.read_bytes())
                    if isinstance(loaded_flags, dict):
                        flags = loaded_flags
                except Exception:
                    flags = {}
            try:
                entries = sorted(mdir.iterdir(), key=lambda p: (p.name.casefold() != 'inbox', p.name.lower()))
            except OSError:
                continue
            for mbox_file in entries[:64]:
                name = mbox_file.name
                if (
                    name.startswith('.')
                    or name.lower() in MAIL_PEEK_SKIP_FOLDERS
                    or name.endswith(('.msf', '.lock', '.json', '.plist'))
                ):
                    continue
                try:
                    if mbox_file.is_symlink():
                        continue
                    resolved = mbox_file.resolve()
                    if is_protected_path(resolved) or is_protected_path(resolved, self.home_dir):
                        continue
                    fd = os.open(resolved, os.O_RDONLY | os.O_CLOEXEC | os.O_NONBLOCK)
                except OSError:
                    continue
                try:
                    with os.fdopen(fd, 'rb') as handle:
                        st = os.fstat(handle.fileno())
                        if not stat.S_ISREG(st.st_mode) or st.st_uid != uid:
                            continue
                        store_found = True
                        tail = False
                        if st.st_size > MAIL_PEEK_MAX_FILE_BYTES:
                            handle.seek(st.st_size - MAIL_PEEK_MAX_FILE_BYTES)
                            tail = True
                        raw = handle.read(MAIL_PEEK_MAX_FILE_BYTES)
                except OSError:
                    continue
                if tail:
                    sep = _MBOX_SEPARATOR.search(raw, 1)
                    raw = raw[sep.start():] if sep else b''
                box_flags = flags.get(name) if isinstance(flags.get(name), dict) else {}
                for idx, start, end in split_mbox(raw):
                    msg_raw = raw[start:end]
                    headers = re.split(rb'\r?\n\r?\n', msg_raw, maxsplit=1)[0]
                    if not re.search(rb'(?im)^(?:From|Subject|Message-ID):', headers):
                        continue
                    try:
                        parsed = parse_mail_message(msg_raw)
                    except Exception:
                        continue
                    status = re.search(rb'(?im)^Status:[ \t]*([a-z]+)', headers)
                    unread = not (status and re.search(rb'[RO]', status[1], re.I))
                    flag_key = parsed.get('message_id') or f'idx:{idx}'
                    override = box_flags.get(flag_key)
                    if isinstance(override, dict) and type(override.get('unread')) is bool:
                        unread = override['unread']
                    disp_name, addr = email.utils.parseaddr(parsed.get('from') or '')
                    sender = ' '.join((disp_name or addr or 'Unknown').split())[:80]
                    subject = ' '.join((parsed.get('subject') or '(No subject)').split())[:140]
                    snippet = ' '.join((parsed.get('body') or '').split())[:180]
                    raw_date = parsed.get('date') or ''
                    try:
                        stamp = email.utils.parsedate_to_datetime(raw_date).timestamp() if raw_date else 0.0
                    except (ValueError, TypeError, OverflowError, OSError):
                        stamp = 0.0
                    items.append((stamp, order_idx, {
                        'id': f'mbox:{name}:{idx}',
                        'sender': sender,
                        'subject': subject,
                        'snippet': snippet,
                        'time': self._format_mail_time(stamp, raw_date),
                        'unread': unread,
                    }))
                    order_idx += 1

        for db_path in self._local_mail_sqlite_paths():
            try:
                conn = sqlite3.connect(f'file:{quote(str(db_path))}?mode=ro', uri=True, timeout=0.5)
                try:
                    cur = conn.execute('SELECT source, reply FROM pages LIMIT 80')
                    rows_db = cur.fetchall()
                    store_found = True
                finally:
                    conn.close()
            except Exception:
                continue
            for src, reply_blob in rows_db:
                src_low = str(src or '').lower()
                if 'contact' in src_low or 'calendar' in src_low:
                    continue
                try:
                    data = json.loads(reply_blob) if isinstance(reply_blob, (str, bytes)) else None
                except ValueError:
                    continue
                if not isinstance(data, dict):
                    continue
                for row in data.get('rows') or ():
                    if not isinstance(row, dict) or row.get('restricted'):
                        continue
                    subject = ' '.join(str(row.get('title') or '').split())[:140]
                    sender = ' '.join(str(row.get('subtitle') or row.get('address') or '').split())[:80]
                    snippet = ' '.join(str(row.get('detail') or row.get('preview') or '').split())[:180]
                    if not (subject or sender):
                        continue
                    raw_date = str(row.get('date') or '').strip()
                    try:
                        stamp = email.utils.parsedate_to_datetime(raw_date).timestamp() if raw_date else 0.0
                    except (ValueError, TypeError, OverflowError, OSError):
                        stamp = 0.0
                    row_id = str(row.get('id') or order_idx).strip()
                    items.append((stamp, order_idx, {
                        'id': f'hub:{db_path.parent.name}:{row_id}',
                        'sender': sender or 'Unknown',
                        'subject': subject or '(No subject)',
                        'snippet': snippet,
                        'time': self._format_mail_time(stamp, raw_date),
                        'unread': bool(row.get('unread', False)),
                    }))
                    order_idx += 1

        if not store_found:
            return None

        items.sort(key=lambda pair: (-pair[0], -pair[1]))
        all_msgs = [entry for _stamp, _idx, entry in items]
        unread_count = sum(1 for m in all_msgs if m['unread'])
        return {
            'messages': all_msgs[:max(1, int(max_messages))],
            'unread_count': unread_count,
            'total_count': len(all_msgs),
            'source': 'local_mail',
        }

    def _ensure_mail_store_watchers(self) -> None:
        if self._stopping or Gio is None:
            return
        with self._lock:
            for mdir in self._local_mail_dirs():
                key = f'dir:{mdir}'
                if key in self._mail_monitors:
                    continue
                try:
                    mon = Gio.File.new_for_path(str(mdir)).monitor_directory(Gio.FileMonitorFlags.NONE, None)
                    mon.connect('changed', self._on_mail_store_changed)
                    self._mail_monitors[key] = mon
                except Exception:
                    pass
            changed_marker = self.runtime_dir / 'library.changed'
            marker_key = f'file:{changed_marker}'
            if marker_key not in self._mail_monitors:
                try:
                    mmon = Gio.File.new_for_path(str(changed_marker)).monitor_file(
                        Gio.FileMonitorFlags.WATCH_MOVES, None,
                    )
                    mmon.connect('changed', self._on_mail_store_changed)
                    self._mail_monitors[marker_key] = mmon
                except Exception:
                    pass
            for db_path in self._local_mail_sqlite_paths():
                key = f'db:{db_path}'
                if key in self._mail_monitors:
                    continue
                try:
                    dmon = Gio.File.new_for_path(str(db_path)).monitor_file(
                        Gio.FileMonitorFlags.WATCH_MOVES, None,
                    )
                    dmon.connect('changed', self._on_mail_store_changed)
                    self._mail_monitors[key] = dmon
                except Exception:
                    pass

    def _detach_mail_store_watchers(self) -> None:
        with self._lock:
            mons = list(self._mail_monitors.values())
            self._mail_monitors.clear()
        for mon in mons:
            if hasattr(mon, 'cancel'):
                try:
                    mon.cancel()
                except Exception:
                    pass

    def _on_mail_store_changed(self, *_args: Any) -> None:
        if self._stopping or self.is_locked():
            return
        self._refresh_all_visible(reason='mail_store')

    def _active_mpris_player(self, bus: Any) -> tuple[str, dict[str, Any]] | None:
        flags = Gio.DBusCallFlags.NO_AUTO_START
        try:
            (names,) = bus.call_sync('org.freedesktop.DBus', '/org/freedesktop/DBus',
                                     'org.freedesktop.DBus', 'ListNames', None, None, flags, 100, None).unpack()
        except GLib.Error:
            return None
        paused = None
        deadline = time.monotonic() + 0.2
        args = GLib.Variant('(s)', (MPRIS_PLAYER,))
        for name in sorted(n for n in names if n.startswith(MPRIS_PREFIX)):
            remaining = int((deadline - time.monotonic()) * 1000)
            if remaining <= 0:
                break
            try:
                (props,) = bus.call_sync(name, MPRIS_PATH, DBUS_PROPERTIES, 'GetAll', args, None,
                                         flags, min(remaining, 100), None).unpack()
            except GLib.Error:
                continue
            status = props.get('PlaybackStatus')
            if status == 'Playing':
                return name, props
            if status == 'Paused' and paused is None:
                paused = (name, props)
        return paused

    def _resolve_media_mpris(self, settings: dict[str, Any]) -> dict[str, Any] | None:
        data = self._read_widget_fixture(MEDIA_FIXTURE)
        if data is None:
            bus = self._mpris_connection()
            player = self._active_mpris_player(bus) if bus is not None else None
            if player is None:
                return None
            _, props = player
            metadata = props.get('Metadata')
            if not isinstance(metadata, dict):
                metadata = {}
            art_url = metadata.get('mpris:artUrl')
            art_path = ''
            if isinstance(art_url, str) and art_url.startswith('file:///'):
                uri = urlparse(art_url)
                if not uri.netloc and not uri.query and not uri.fragment:
                    art_path = unquote(uri.path)
            length = metadata.get('mpris:length')
            position = props.get('Position')
            data = {
                'title': metadata.get('xesam:title'),
                'artist': metadata.get('xesam:artist'),
                'album': metadata.get('xesam:album'),
                'playing': props['PlaybackStatus'] == 'Playing',
                'progress': 100 * position / length if isinstance(position, int) and isinstance(length, int) and length > 0 else 0,
                'art_path': art_path,
            }
        if data.get('empty'):
            return None

        def display_text(value: Any) -> str:
            if isinstance(value, (list, tuple)):
                value = ', '.join(item for item in value if isinstance(item, str))
            if not isinstance(value, str):
                return ''
            text = re.sub(r'(?i)(?:\b(?:[a-z][a-z0-9+.-]*://|data:|javascript:)|(?<!\w)//)\S+', '', value)
            return ' '.join(text.partition('?')[0].replace('\x00', '').split())[:256]

        playing = bool(data.get('playing'))
        raw_art = data.get('art_path')
        return {
            'title': display_text(data.get('title')) or 'Unknown Track',
            'artist': display_text(data.get('artist')),
            'album': display_text(data.get('album')),
            'status': 'Playing' if playing else 'Paused',
            'playing': playing,
            'play_label': 'Pause' if playing else 'Play',
            'play_icon': 'pause' if playing else 'play',
            'progress': _percent(data.get('progress')),
            'art_path': _local_image(raw_art, self.home_dir) if isinstance(raw_art, str) and '?' not in raw_art else '',
        }

    def _attach_continuity_updates(self) -> bool:
        svc = getattr(self.desktop, 'continuity', None)
        if svc is None or not hasattr(svc, 'on_change'):
            return False
        prior = svc.on_change

        def on_change() -> None:
            try:
                if callable(prior):
                    prior()
            finally:
                if GLib is None:
                    self._refresh_continuity_widgets()
                elif not self._continuity_refresh_id:
                    self._continuity_refresh_id = GLib.idle_add(self._refresh_continuity_widgets)

        self._continuity_hook = (svc, prior, on_change)
        svc.on_change = on_change
        return True

    def _attach_continuity_after_startup(self) -> bool:
        self._continuity_attach_id = 0
        if not self._stopping and self._attach_continuity_updates():
            self._refresh_continuity_widgets()
        return False

    def _refresh_continuity_widgets(self) -> bool:
        self._continuity_refresh_id = 0
        if not self._stopping:
            self._refresh_all_visible(reason='continuity')
        return False

    def _resolve_continuity_peer(self) -> dict[str, Any] | None:
        svc = getattr(self.desktop, 'continuity', None)
        downloads = Path(getattr(svc, 'downloads_dir', self.home_dir / 'Downloads'))
        fixture_override = self._read_widget_fixture(CONTINUITY_FIXTURE)
        if fixture_override is not None:
            data = fixture_override
            hotspot = {}
            drops = data.get('completedDrops') or []
            svc = None
        elif svc is not None:
            data = svc.snapshot()
            hotspot = svc.phone_hotspot() or {}
            # Older Continuity snapshots do not expose completed transfers.
            drops = data.get('completedDrops', getattr(svc, '_completed_drops', []))
            if getattr(svc, 'sharing_privacy', False):
                drops = []
        else:
            from continuity import load_continuity_fixture

            data = load_continuity_fixture()
            if data is None:
                return None
            hotspot = {}
            drops = data.get('completedDrops') or []
        if data.get('empty') or data.get('locked') or data.get('enabled') is False:
            return None

        peers = [p for p in (data.get('pairedDevices') or []) if isinstance(p, dict)
                 and p.get('id') and p.get('category', 'phone') == 'phone']
        if peers:
            peer = next((p for p in peers if p['id'] == hotspot.get('deviceId')), None)
            peer = peer or next((p for p in peers if p.get('online', True)), peers[0])
        elif svc is None and (data.get('device_id') or data.get('device')):
            peer = data
        else:
            return None
        device_id = str(peer.get('id') or peer.get('device_id') or 'phone')
        device = str(peer.get('name') or peer.get('device') or 'Paired Phone')
        active = bool(peer.get('hotspot_active') or peer.get('hotspotConnected')
                      or (hotspot.get('deviceId') == device_id and hotspot.get('connected'))
                      or data.get('hotspotConnectedDevice') == device_id)
        online = bool(peer.get('online', True))
        network = peer.get('networkType') or peer.get('network') or hotspot.get('networkType')
        status = 'Hotspot Active' if active else ('Connected' if online else 'Offline')
        if isinstance(peer.get('status'), str) and ' · ' in peer['status'] and not network:
            network = peer['status'].split(' · ', 1)[1]
        if network and online:
            status = f'{status} · {network}'

        recent_file = str(peer.get('recent_file') or 'Ready for drops')
        photo_paths = [peer.get('recent_photo')]
        for drop in reversed(drops or []):
            if not isinstance(drop, dict) or drop.get('source_name', device) != device:
                continue
            if recent_file == 'Ready for drops' and isinstance(drop.get('filename'), str):
                recent_file = Path(drop['filename']).name
            photo_paths.append(drop.get('path'))
        recent_photo = ''
        for path in photo_paths:
            image = _local_image(path, self.home_dir)
            if image and Path(image).resolve().is_relative_to(downloads.resolve()):
                recent_photo = image
                break

        return {
            'device_id': device_id,
            'device': device,
            'device_name': device,
            'battery': _percent(peer.get('battery')),
            'network': str(network or status),
            'status': status,
            'hotspot_active': active,
            'hotspot_label': 'Disconnect' if active else 'Hotspot',
            'recent_photo': recent_photo,
            'recent_file': recent_file,
        }

    # ------------------------------------------------------------------
    # CRUD, Placement, Drop-to-Bind, Bi-Directional Drops & Actions
    # ------------------------------------------------------------------

    def _active_workspace_index(self) -> int:
        if self.desktop is not None and getattr(self.desktop, 'workspaces', None) is not None:
            return max(0, int(getattr(self.desktop.workspaces, 'active', 0) or 0))
        return 0

    def _workspace_list(self) -> list[dict[str, Any]]:
        ws_ctrl = getattr(self.desktop, 'workspaces', None) if self.desktop is not None else None
        if ws_ctrl is not None and getattr(ws_ctrl, 'workspaces', None):
            return [
                {'index': i, 'name': str(d.get('name') or f'Desk {i + 1}')}
                for i, d in enumerate(ws_ctrl.workspaces)
            ]
        return [{'index': 0, 'name': 'Desk 1'}]

    def _workspaces_overlap(self, ws_a: int, ws_b: int) -> bool:
        return ws_a == ws_b or ws_a == -1 or ws_b == -1

    def _on_workspaces_changed(self, state: dict[str, Any]) -> None:
        count = max(1, int(state.get('count', 1) or 1))
        migrated = False
        with self._lock:
            if count < self._last_ws_count:
                target_ws = max(0, count - 1)
                for w in self._placed.values():
                    if not w.retired and w.workspace >= count:
                        w.workspace = target_ws
                        if not w.parked_display:
                            others = self._occupied_rects(w.output, exclude=w, workspace=target_ws)
                            if self._collides(w.x, w.y, w.size, others):
                                w.x, w.y = self._free_grid_position(w.size, w.output, others) or (w.x, w.y)
                        migrated = True
                if migrated:
                    self._save_registry()
            self._last_ws_count = count
            self._expanded_group_id = ''
        self.compute_occlusion()
        self._refresh_all_visible(reason='workspace_switch')
        self._schedule_next_minute_tick()
        self.publish_state()

    def _resolve_calendar_month(self) -> dict[str, Any]:
        today_d = date.today()
        event_days: set[str] = set()
        if clock_calendar is not None:
            g_start, g_end = clock_calendar.month_bounds(today_d.year, today_d.month)
            evs = clock_calendar.read_local_events_in_range(g_start, g_end, home=self.home_dir)
            for ev in evs:
                occ = ev.get('start')
                if isinstance(occ, datetime):
                    event_days.add(occ.date().isoformat())
            grid = clock_calendar.build_month_grid(today_d.year, today_d.month, today_d, today_d, event_days)
            return {
                'monthTitle': grid['monthTitle'],
                'weekdays': grid['weekdays'],
                'cells': grid['cells'],
            }
        return {'monthTitle': today_d.strftime('%B %Y'), 'weekdays': ['Su', 'Mo', 'Tu', 'We', 'Th', 'Fr', 'Sa'], 'cells': []}

    def _resolve_files_photos(self, settings: dict[str, Any]) -> dict[str, Any] | None:
        raw_path = str(settings.get('image_path') or '').strip()
        caption = str(settings.get('caption') or 'Recent Photo').strip()
        if raw_path:
            safe = _local_image(raw_path, self.home_dir)
            if safe:
                return {'photo_path': safe, 'caption': caption or Path(safe).stem}
        pics_dir = self.home_dir / 'Pictures'
        if pics_dir.is_dir() and not is_protected_path(pics_dir):
            exts = {'.png', '.jpg', '.jpeg', '.webp'}
            best: tuple[float, Path] | None = None
            try:
                for child in pics_dir.iterdir():
                    if child.name.startswith('.') or child.suffix.lower() not in exts:
                        continue
                    try:
                        st = child.stat()
                    except OSError:
                        continue
                    if stat.S_ISREG(st.st_mode) and (best is None or st.st_mtime > best[0]):
                        best = (st.st_mtime, child)
            except OSError:
                pass
            if best is not None:
                return {'photo_path': str(best[1]), 'caption': caption or best[1].stem}
        return None

    def _resolve_power_devices(self) -> dict[str, Any] | None:
        devices: list[dict[str, str]] = []
        tel = self.telemetry.read()
        if isinstance(tel, dict) and tel.get('battery_pct') is not None:
            devices.append({'title': 'This computer', 'detail': f"{int(round(float(tel['battery_pct'])))}%"})
        peer = self._resolve_continuity_peer()
        if isinstance(peer, dict) and peer.get('device'):
            devices.append({'title': str(peer['device']), 'detail': f"{int(round(float(peer.get('battery', 0))))}%"})
        bt = getattr(getattr(self.desktop, 'settings', None), 'bluetooth_controls', None) if self.desktop is not None else None
        if bt is not None and isinstance(getattr(bt, 'state', None), dict):
            for dev in bt.state.get('connected') or ():
                if isinstance(dev, dict) and dev.get('battery') is not None:
                    devices.append({'title': str(dev.get('name') or 'Device'), 'detail': f"{int(dev['battery'])}%"})
        if not devices:
            return None
        return {'headline': f"{len(devices)} {'device' if len(devices) == 1 else 'devices'}", 'devices': devices[:4]}

    def _resolve_focus_timer(self, w: PlacedWidget, settings: dict[str, Any]) -> dict[str, Any]:
        total = max(60, int(settings.get('minutes') or 25) * 60)
        end_ts = float(w.state.get('focus_end') or 0.0)
        running = bool(w.state.get('focus_running')) and end_ts > time.time()
        if running:
            rem = max(0, int(round(end_ts - time.time())))
            mins, secs = divmod(rem, 60)
            return {
                'remaining': f'{mins:02d}:{secs:02d}',
                'pct': int(round((rem / max(1, total)) * 100)),
                'status': 'Focusing',
            }
        w.state['focus_running'] = False
        mins = total // 60
        return {'remaining': f'{mins:02d}:00', 'pct': 100, 'status': 'Ready'}

    def _resolve_time_progress(self) -> dict[str, Any]:
        now = datetime.now().astimezone()
        day_frac = (now.hour * 3600 + now.minute * 60 + now.second) / 86400.0
        next_month = (now.replace(day=28) + timedelta(days=4)).replace(day=1)
        days_in_month = (next_month - now.replace(day=1)).days
        month_frac = ((now.day - 1) + day_frac) / max(1, days_in_month)
        y_start = now.replace(month=1, day=1, hour=0, minute=0, second=0, microsecond=0)
        y_end = y_start.replace(year=now.year + 1)
        year_frac = (now - y_start).total_seconds() / max(1.0, (y_end - y_start).total_seconds())
        return {
            'day_pct': int(round(day_frac * 100)), 'day_label': 'Day',
            'month_pct': int(round(month_frac * 100)), 'month_label': 'Month',
            'year_pct': int(round(year_frac * 100)), 'year_label': 'Year',
        }

    def _launcher_item_bundle(self, kind: str, desktop_id: str = '', group_name: str = '') -> dict[str, Any]:
        name = group_name if kind == 'group' else self._app_display_title(desktop_id)
        return {
            'widget': 1,
            'name': (name or ('Group' if kind == 'group' else 'App'))[:32],
            'sizes': ['icon'],
            'source': {'type': 'none'},
            'grants': {},
            'sample': {},
            'empty': '',
            'view': {'type': 'spacer'},
        }

    def _app_display_title(self, desktop_id: str) -> str:
        launcher = getattr(self.desktop, 'launcher', None) if self.desktop is not None else None
        if launcher is not None and desktop_id in getattr(getattr(launcher, 'catalog', None), 'apps', {}):
            return str(launcher.title(desktop_id))
        stem = str(desktop_id or 'App').removesuffix('.desktop').split('.')[-1]
        return stem.replace('-', ' ').replace('_', ' ').title() or 'App'

    def _app_icon_b64(self, desktop_id: str) -> str:
        layers = getattr(self.desktop, 'layers', None) if self.desktop is not None else None
        if layers is not None and getattr(layers, 'launcher', None) is not None:
            try:
                tile = layers.launcher.tile(desktop_id)
                img = tile.get('image')
                if isinstance(img, str):
                    return img
            except Exception:
                pass
        return ''

    def _grid_bounds(self, size_name: str, output: str = '') -> tuple[int, int, int, int]:
        """First and last grid cells for a card on one display, in that display's own coordinates."""
        out = next((out for out in self._outputs if out['name'] == output), self._outputs[0])
        cw, ch = ITEM_SIZE_DIMENSIONS.get(size_name, SIZE_DIMENSIONS['small'])
        min_x, min_y = GRID_GAP, PANEL_RESERVATION + GRID_GAP
        cols = max(0, out['width'] - cw - GRID_GAP - min_x) // GRID_GAP
        rows = max(0, out['height'] - DOCK_RESERVATION - ch - GRID_GAP - min_y) // GRID_GAP
        return min_x, min_y, min_x + cols * GRID_GAP, min_y + rows * GRID_GAP

    def _occupied_rects(
        self,
        output: str = '',
        exclude: PlacedWidget | None = None,
        *,
        workspace: int | None = None,
    ) -> list[tuple[int, int, int, int]]:
        name = output or self._outputs[0]['name']
        ws = self._active_workspace_index() if workspace is None else workspace
        return [
            (w.x, w.y, *ITEM_SIZE_DIMENSIONS.get(w.size, SIZE_DIMENSIONS['small']))
            for w in self._placed.values()
            if w is not exclude and not w.retired and not w.parked_display
            and (w.output == name or not self._outputs_known)
            and self._workspaces_overlap(w.workspace, ws)
        ]

    @staticmethod
    def _rects_overlap(ax: int, ay: int, aw: int, ah: int,
                       bx: int, by: int, bw: int, bh: int,
                       pad: int = 0) -> bool:
        return (ax < bx + bw + pad and bx < ax + aw + pad
                and ay < by + bh + pad and by < ay + ah + pad)

    @staticmethod
    def _collides(x: int, y: int, size_name: str, occupied: list[tuple[int, int, int, int]],
                  *, pad: int = 0) -> bool:
        cw, ch = ITEM_SIZE_DIMENSIONS.get(size_name, SIZE_DIMENSIONS['small'])
        return any(
            WidgetBroker._rects_overlap(x, y, cw, ch, ox, oy, ow, oh, pad=pad)
            for ox, oy, ow, oh in occupied
        )

    def _free_grid_position(self, size_name: str, output: str,
                            occupied: list[tuple[int, int, int, int]]) -> tuple[int, int] | None:
        min_x, min_y, max_x, max_y = self._grid_bounds(size_name, output)
        stride = CELL_STRIDE if size_name == 'icon' else (SIZE_DIMENSIONS['small'][0] + GRID_GAP)
        # Prefer leading column for single app icons, trailing column for widgets.
        xs = list(range(min_x, max_x + 1, stride))
        if size_name != 'icon':
            xs.reverse()
        for pad in (GRID_GAP, 0):
            for gx in xs:
                for gy in range(min_y, max_y + 1, stride):
                    if not self._collides(gx, gy, size_name, occupied, pad=pad):
                        return (gx, gy)
            # Fall back to fine 24-unit grid scan if coarse stride is packed.
            for gx in (range(min_x, max_x + 1, GRID_GAP) if size_name == 'icon' else reversed(range(min_x, max_x + 1, GRID_GAP))):
                for gy in range(min_y, max_y + 1, GRID_GAP):
                    if not self._collides(gx, gy, size_name, occupied, pad=pad):
                        return (gx, gy)
        return None

    def _next_grid_position(self, size_name: str, output: str = '', workspace: int | None = None) -> tuple[int, int]:
        return (self._free_grid_position(size_name, output, self._occupied_rects(output, workspace=workspace))
                or self._grid_bounds(size_name, output)[:2])

    def _merge_target_at(
        self,
        target_x: int,
        target_y: int,
        size_name: str,
        output: str,
        workspace: int,
        *,
        exclude_id: str = '',
        base_positions: dict[str, tuple[int, int, str, int]] | None = None,
    ) -> str:
        cw, ch = ITEM_SIZE_DIMENSIONS.get(size_name, SIZE_DIMENSIONS['small'])
        cx, cy = target_x + cw * 0.5, target_y + ch * 0.5
        best_id, best_dist = '', float(MERGE_RADIUS) + 0.01
        for wid, w in self._placed.items():
            if w.retired or w.parked_display or wid == exclude_id or w.kind not in ('app', 'group'):
                continue
            if w.output != output and self._outputs_known:
                continue
            if not self._workspaces_overlap(w.workspace, workspace):
                continue
            bx, by, _, _ = base_positions[wid] if (base_positions and wid in base_positions) else (w.x, w.y, w.size, w.workspace)
            bw, bh = ITEM_SIZE_DIMENSIONS.get(w.size, ITEM_SIZE_DIMENSIONS['icon'])
            d = math.hypot(cx - (bx + bw * 0.5), cy - (by + bh * 0.5))
            if d <= best_dist:
                best_dist = d
                best_id = wid
        return best_id

    def solve_reflow(
        self,
        moving_id: str,
        moving_size: str,
        target_x: int,
        target_y: int,
        output: str,
        workspace: int,
        *,
        base_positions: dict[str, tuple[int, int, str, int]] | None = None,
        pad: int = GRID_GAP,
    ) -> tuple[tuple[int, int], dict[str, tuple[int, int]]] | None:
        """Compute non-overlapping positions for `moving_id` at `(target_x, target_y)`
        by smartly pushing colliding neighbours along grid steps.
        Returns `((placed_x, placed_y), {displaced_id: (nx, ny)})`, or None if full.
        """
        sx, sy = self.snap_position(target_x, target_y, moving_size, output)
        mw, mh = ITEM_SIZE_DIMENSIONS.get(moving_size, SIZE_DIMENSIONS['small'])
        items: dict[str, tuple[int, int, int, int, str]] = {}
        for wid, w in self._placed.items():
            if w.retired or w.parked_display or wid == moving_id:
                continue
            if w.output != output and self._outputs_known:
                continue
            if base_positions and wid in base_positions:
                bx, by, bsz, bws = base_positions[wid]
            else:
                bx, by, bsz, bws = w.x, w.y, w.size, w.workspace
            if not self._workspaces_overlap(bws, workspace):
                continue
            bw, bh = ITEM_SIZE_DIMENSIONS.get(bsz, SIZE_DIMENSIONS['small'])
            items[wid] = (bx, by, bw, bh, bsz)

        # Fast path: zero collisions with the resting layout.
        if not any(self._rects_overlap(sx, sy, mw, mh, bx, by, bw, bh, pad=pad) for bx, by, bw, bh, _ in items.values()):
            return (sx, sy), {}

        # Cascade colliding items outward via BFS over valid grid cells.
        placed: dict[str, tuple[int, int, int, int]] = {'__moving__': (sx, sy, mw, mh)}
        displaced: dict[str, tuple[int, int]] = {}
        pending = [wid for wid, (bx, by, bw, bh, _) in items.items()
                   if self._rects_overlap(sx, sy, mw, mh, bx, by, bw, bh, pad=pad)]
        # Stable items first.
        pending_set = set(pending)
        for wid, (bx, by, bw, bh, _) in items.items():
            if wid not in pending_set:
                placed[wid] = (bx, by, bw, bh)

        queue = list(pending)
        seen_displaced = set(pending)
        while queue:
            wid = queue.pop(0)
            ox, oy, ow, oh, osz = items[wid]
            min_x, min_y, max_x, max_y = self._grid_bounds(osz, output)
            # Build candidate ring around resting position biased away from the mover center.
            dx0 = (ox + ow * 0.5) - (sx + mw * 0.5)
            dy0 = (oy + oh * 0.5) - (sy + mh * 0.5)
            dirs = [(0, 1), (0, -1), (1, 0), (-1, 0)]
            dirs.sort(key=lambda d: -(d[0] * dx0 + d[1] * dy0))
            found: tuple[int, int] | None = None
            for step_sz in (CELL_STRIDE, GRID_GAP):
                for dist in range(1, 14):
                    candidates = []
                    for d_x, d_y in dirs:
                        candidates.append((ox + d_x * dist * step_sz, oy + d_y * dist * step_sz))
                    for d_x, d_y in ((1, 1), (-1, 1), (1, -1), (-1, -1)):
                        candidates.append((ox + d_x * dist * step_sz, oy + d_y * dist * step_sz))
                    for cx, cy in candidates:
                        nx, ny = self.snap_position(cx, cy, osz, output)
                        if not (min_x <= nx <= max_x and min_y <= ny <= max_y):
                            continue
                        if not any(self._rects_overlap(nx, ny, ow, oh, px, py, pw, ph, pad=pad)
                                   for k, (px, py, pw, ph) in placed.items() if k != wid):
                            found = (nx, ny)
                            break
                    if found is not None:
                        break
                if found is not None:
                    break
            if found is None:
                # Could not place without colliding — fail this pad pass.
                return None
            placed[wid] = (found[0], found[1], ow, oh)
            displaced[wid] = found
            # Any stable item colliding with the new spot also joins the cascade.
            for other_id, (px, py, pw, ph) in list(placed.items()):
                if other_id in ('__moving__', wid) or other_id in seen_displaced:
                    continue
                if self._rects_overlap(found[0], found[1], ow, oh, px, py, pw, ph, pad=pad):
                    seen_displaced.add(other_id)
                    del placed[other_id]
                    queue.append(other_id)

        return (sx, sy), displaced

    def plan_home_screen_drop(
        self,
        moving_id: str,
        moving_kind: str,
        moving_size: str,
        target_x: int,
        target_y: int,
        output: str,
        workspace: int,
        *,
        allow_merge: bool = True,
        base_positions: dict[str, tuple[int, int, str, int]] | None = None,
    ) -> dict[str, Any]:
        if allow_merge and moving_kind == 'app':
            hit = self._merge_target_at(
                target_x, target_y, moving_size, output, workspace,
                exclude_id=moving_id, base_positions=base_positions,
            )
            if hit:
                return {'mode': 'merge', 'target_id': hit, 'pos': (target_x, target_y), 'displacements': {}}
        for pad in (GRID_GAP, 0):
            res = self.solve_reflow(
                moving_id, moving_size, target_x, target_y, output, workspace,
                base_positions=base_positions, pad=pad,
            )
            if res is not None:
                return {'mode': 'place', 'target_id': '', 'pos': res[0], 'displacements': res[1]}
        # Full fallback: nearest strictly free position on this output/workspace.
        occ = [
            (
                base_positions[wid][0] if (base_positions and wid in base_positions) else w.x,
                base_positions[wid][1] if (base_positions and wid in base_positions) else w.y,
                *ITEM_SIZE_DIMENSIONS.get(base_positions[wid][2] if (base_positions and wid in base_positions) else w.size, SIZE_DIMENSIONS['small']),
            )
            for wid, w in self._placed.items()
            if wid != moving_id and not w.retired and not w.parked_display
            and (w.output == output or not self._outputs_known)
            and self._workspaces_overlap(base_positions[wid][3] if (base_positions and wid in base_positions) else w.workspace, workspace)
        ]
        free = self._free_grid_position(moving_size, output, occ)
        if free is not None:
            return {'mode': 'place', 'target_id': '', 'pos': free, 'displacements': {}}
        return {'mode': 'reject', 'target_id': '', 'pos': (target_x, target_y), 'displacements': {}}

    def snap_position(self, x: int, y: int, size_name: str, output: str = '') -> tuple[int, int]:
        min_x, min_y, max_x, max_y = self._grid_bounds(size_name, output)
        snapped_x = min_x + int(round((x - min_x) / GRID_GAP)) * GRID_GAP
        snapped_y = min_y + int(round((y - min_y) / GRID_GAP)) * GRID_GAP
        return (max(min_x, min(max_x, snapped_x)), max(min_y, min(max_y, snapped_y)))

    def install_widget(
        self,
        bundle: dict[str, Any],
        *,
        source_py: str | None = None,
        widget_id: str | None = None,
        size: str | None = None,
        x: int | None = None,
        y: int | None = None,
        output: str = '',
        display_id: str = '',
        workspace: int | None = None,
        visibility: str | None = None,
        settings: dict[str, Any] | None = None,
        restored: PlacedWidget | None = None,
    ) -> dict[str, Any]:
        """Place or update a widget. A new one without a connected `output` goes to the display in use, but
        a `display_id` whose monitor is disconnected keeps the widget parked in that bay. `restored` is a
        removed widget whose saved state, scene and moment win over the defaults in its bundle.
        """
        if self.is_locked():
            return {'ok': False, 'error': 'Session is locked.'}
        # The ID names the folder that Remove deletes.
        if (widget_id or '').strip() and not WIDGET_ID.fullmatch(widget_id.strip()):
            return {'ok': False, 'error': 'A widget ID has up to 64 letters, digits, hyphens and underscores.'}
        val = validate_widget_bundle(bundle, source_code=source_py)
        if not val['valid']:
            return {'ok': False, 'error': 'Widget failed 16-cell validation.', 'validation': val}
        req_vis = str(visibility) if visibility is not None else str(
            restored.visibility if restored else (bundle.get('visibility') or 'desktop')
        )
        if req_vis not in VISIBILITY_SCOPES:
            req_vis = 'desktop'
        if _widget_is_private(bundle) and req_vis in ('lock_screen', 'both'):
            return {'ok': False, 'error': 'Private widgets cannot be shown on the Lock Screen.'}

        with self._lock:
            wid = (widget_id or '').strip() or f"w-{uuid.uuid4().hex[:8]}"
            allowed_sizes = bundle.get('sizes') or ['small']
            pref = size or bundle.get('preferred_size') or allowed_sizes[0]
            chosen_size = pref if pref in allowed_sizes else allowed_sizes[0]
            existing = restored or self._placed.get(wid)
            eff_vis = str(visibility) if visibility is not None else (
                existing.visibility if existing is not None else req_vis
            )
            if eff_vis not in VISIBILITY_SCOPES or _widget_is_private(bundle):
                eff_vis = 'desktop'
            target_ws = (workspace if workspace is not None
                         else (existing.workspace if existing is not None else self._active_workspace_index()))
            saved_bay = bool(display_id)
            if existing is not None and not output and not display_id:
                output, display_id, saved_bay = existing.output, existing.display_id, True
            elif self._outputs_known and not display_id:
                output = self._preferred_placement_output(output)
            home = self._live_output(output, display_id)
            parked = home is None and self._outputs_known and saved_bay
            home = home or self._outputs[0]
            displacements: dict[str, tuple[int, int]] = {}
            if parked:
                gx, gy = (24 if x is None else x), (60 if y is None else y)
            elif x is not None and y is not None:
                plan = self.plan_home_screen_drop(wid, 'widget', chosen_size, x, y, home['name'], target_ws, allow_merge=False)
                if plan['mode'] == 'place':
                    gx, gy = plan['pos']
                    displacements = plan['displacements']
                else:
                    gx, gy = self._next_grid_position(chosen_size, home['name'], workspace=target_ws)
            else:
                gx, gy = self._next_grid_position(chosen_size, home['name'], workspace=target_ws)

            pw = PlacedWidget(
                widget_id=wid,
                bundle=json.loads(json.dumps(bundle)),
                size=chosen_size,
                output=output,
                display_id=display_id,
                x=gx if existing is None or x is not None else existing.x,
                y=gy if existing is None or y is not None else existing.y,
                workspace=target_ws,
                scene=restored.scene if restored else str(bundle.get('scene') or (existing.scene if existing else '')),
                moment=restored.moment if restored else str(
                    bundle.get('moment') or (existing.moment if existing else 'always')),
                visibility=eff_vis,
                settings=dict(settings if settings is not None else (existing.settings if existing else {})),
                state=dict(existing.state if existing else {}),
                source_py=source_py,
                parked_display=parked,
            )
            if not parked:
                self._assign_output(pw, home)
                for did, (dx, dy) in displacements.items():
                    if did in self._placed:
                        self._placed[did].x, self._placed[did].y = dx, dy
            if str((bundle.get('source') or {}).get('type') or '') == 'bookmark.work' and not pw.state.get('snapshot'):
                pw.state['snapshot'] = self._capture_live_workspace_snapshot()

            self._placed[wid] = pw
            self._save_persisted()
            if self.personal:
                self._watch_bundle_dir(wid, self._bundle_dir(wid))
            self.compute_occlusion()
            self._refresh_widget(pw, reason='install', sync_python=True)
            self._save_persisted()

        self._schedule_next_minute_tick()
        self._ensure_host_process()
        self.publish_state()
        return {'ok': True, 'widget_id': wid, 'size': chosen_size, 'x': pw.x, 'y': pw.y,
                'output': pw.output, 'display_id': pw.display_id, 'workspace': pw.workspace, 'validation': val}

    def install_app_launcher(
        self,
        desktop_id: str,
        *,
        x: int | None = None,
        y: int | None = None,
        output: str = '',
        workspace: int | None = None,
        allow_merge: bool = True,
    ) -> dict[str, Any]:
        """Place a 72×72 desktop app launcher on the Home Screen, merging into a group if dropped on one."""
        if self.is_locked():
            return {'ok': False, 'error': 'Session is locked.'}
        did = str(desktop_id or '').strip()
        if not did or did in (':apps', ':more', ':trash'):
            return {'ok': False, 'error': 'Invalid application id.'}
        with self._lock:
            target_ws = self._active_workspace_index() if workspace is None else int(workspace)
            out_name = self._preferred_placement_output(output) if self._outputs_known else (output or self._outputs[0]['name'])
            home = self._live_output(out_name, '') or self._outputs[0]
            out_name = home['name']
            wid = f'a-{uuid.uuid4().hex[:8]}'
            displacements: dict[str, tuple[int, int]] = {}
            if x is not None and y is not None:
                plan = self.plan_home_screen_drop(
                    wid, 'app', 'icon', int(x), int(y), out_name, target_ws, allow_merge=allow_merge,
                )
                if plan['mode'] == 'merge':
                    target = self._placed.get(plan['target_id'])
                    if target is not None:
                        return self._merge_app_into_item(target, did)
                if plan['mode'] == 'reject':
                    return {'ok': False, 'error': 'No free space on this display.'}
                gx, gy = plan['pos']
                displacements = plan['displacements']
            else:
                gx, gy = self._next_grid_position('icon', out_name, workspace=target_ws)
            pw = PlacedWidget(
                widget_id=wid,
                bundle=self._launcher_item_bundle('app', did),
                size='icon',
                output=out_name,
                x=gx,
                y=gy,
                workspace=target_ws,
                kind='app',
                desktop_id=did,
            )
            self._assign_output(pw, home)
            for other_id, (dx, dy) in displacements.items():
                if other_id in self._placed:
                    self._placed[other_id].x, self._placed[other_id].y = dx, dy
            self._placed[wid] = pw
            self._save_registry()
        self._ensure_host_process()
        self.publish_state()
        return {'ok': True, 'widget_id': wid, 'kind': 'app', 'desktop_id': did,
                'x': pw.x, 'y': pw.y, 'output': pw.output, 'workspace': pw.workspace}

    def _merge_app_into_item(self, target: PlacedWidget, desktop_id: str) -> dict[str, Any]:
        if target.kind == 'app':
            apps = [target.desktop_id]
            if desktop_id not in apps:
                apps.append(desktop_id)
            target.kind = 'group'
            target.desktop_id = ''
            target.group_name = ''  # Unnamed until the user names it inside the expanded group.
            target.group_apps = apps
            target.bundle = self._launcher_item_bundle('group', '', '')
        elif target.kind == 'group':
            if desktop_id not in target.group_apps:
                target.group_apps.append(desktop_id)
        else:
            return {'ok': False, 'error': 'Cannot group onto a widget.'}
        self._save_registry()
        self.publish_state()
        return {'ok': True, 'merged': True, 'widget_id': target.widget_id,
                'kind': 'group', 'group_apps': list(target.group_apps), 'group_name': target.group_name}

    def group_rename(self, group_id: str, name: str) -> dict[str, Any]:
        if self.is_locked():
            return {'ok': False, 'error': 'Session is locked.'}
        clean = ''.join(ch for ch in str(name or '') if ord(ch) >= 0x20 and ord(ch) != 0x7f).strip()[:40]
        with self._lock:
            w = self._placed.get(group_id)
            if w is None or w.kind != 'group':
                return {'ok': False, 'error': 'Group not found.'}
            w.group_name = clean
            w.bundle = self._launcher_item_bundle('group', '', clean)
            self._save_registry()
        self.publish_state()
        return {'ok': True, 'widget_id': group_id, 'group_name': clean}

    def group_reorder(self, group_id: str, from_index: int, to_index: int) -> dict[str, Any]:
        if self.is_locked():
            return {'ok': False, 'error': 'Session is locked.'}
        with self._lock:
            w = self._placed.get(group_id)
            if w is None or w.kind != 'group':
                return {'ok': False, 'error': 'Group not found.'}
            n = len(w.group_apps)
            if not (0 <= from_index < n and 0 <= to_index < n):
                return {'ok': False, 'error': 'Index out of range.'}
            item = w.group_apps.pop(from_index)
            w.group_apps.insert(to_index, item)
            self._save_registry()
        self.publish_state()
        return {'ok': True, 'group_apps': list(w.group_apps)}

    def _collapse_group_if_small(self, w: PlacedWidget) -> None:
        if w.kind != 'group':
            return
        if len(w.group_apps) == 1:
            sole = w.group_apps[0]
            w.kind = 'app'
            w.desktop_id = sole
            w.group_apps = []
            w.group_name = ''
            w.bundle = self._launcher_item_bundle('app', sole)
            if self._expanded_group_id == w.widget_id:
                self._expanded_group_id = ''
        elif len(w.group_apps) == 0:
            self._placed.pop(w.widget_id, None)
            if self._expanded_group_id == w.widget_id:
                self._expanded_group_id = ''

    def group_extract_app(
        self,
        group_id: str,
        index: int,
        *,
        x: int | None = None,
        y: int | None = None,
        output: str = '',
        workspace: int | None = None,
        place_on_desktop: bool = True,
    ) -> dict[str, Any]:
        if self.is_locked():
            return {'ok': False, 'error': 'Session is locked.'}
        with self._lock:
            w = self._placed.get(group_id)
            if w is None or w.kind != 'group' or not (0 <= index < len(w.group_apps)):
                return {'ok': False, 'error': 'Group item not found.'}
            did = w.group_apps.pop(index)
            out_name = output or w.output
            ws = w.workspace if workspace is None else int(workspace)
            self._collapse_group_if_small(w)
            self._save_registry()
        if not place_on_desktop:
            self.publish_state()
            self._retire_host_if_idle()
            return {'ok': True, 'removed_desktop_id': did}
        return self.install_app_launcher(did, x=x, y=y, output=out_name, workspace=ws, allow_merge=(x is not None and y is not None))

    def group_ungroup(self, group_id: str) -> dict[str, Any]:
        if self.is_locked():
            return {'ok': False, 'error': 'Session is locked.'}
        with self._lock:
            w = self._placed.get(group_id)
            if w is None or w.kind != 'group':
                return {'ok': False, 'error': 'Group not found.'}
            apps = list(w.group_apps)
            out, ws, gx, gy = w.output, w.workspace, w.x, w.y
            self._placed.pop(group_id, None)
            if self._expanded_group_id == group_id:
                self._expanded_group_id = ''
            self._save_registry()
        placed_ids = []
        for idx, did in enumerate(apps):
            res = self.install_app_launcher(
                did, x=(gx if idx == 0 else None), y=(gy if idx == 0 else None),
                output=out, workspace=ws, allow_merge=False,
            )
            if res.get('ok'):
                placed_ids.append(res['widget_id'])
        return {'ok': True, 'placed': placed_ids}

    def set_widget_workspace(self, widget_id: str, workspace: int | str) -> dict[str, Any]:
        if self.is_locked():
            return {'ok': False, 'error': 'Session is locked.'}
        target_ws: int
        if workspace == 'new':
            ws_ctrl = getattr(self.desktop, 'workspaces', None) if self.desktop is not None else None
            if ws_ctrl is None or getattr(ws_ctrl, 'count', 1) >= 8:
                return {'ok': False, 'error': 'Cannot create another workspace.'}
            target_ws = int(ws_ctrl.count)
            ws_ctrl.create(switch=False)
        else:
            target_ws = int(workspace)
            if target_ws < -1 or target_ws >= 8:
                return {'ok': False, 'error': 'Invalid workspace index.'}
        with self._lock:
            w = self._placed.get(widget_id)
            if w is None or w.retired:
                return {'ok': False, 'error': 'Item not found.'}
            w.workspace = target_ws
            if not w.parked_display:
                plan = self.plan_home_screen_drop(widget_id, w.kind, w.size, w.x, w.y, w.output, target_ws, allow_merge=False)
                if plan['mode'] == 'place':
                    w.x, w.y = plan['pos']
                    for did, (dx, dy) in plan['displacements'].items():
                        if did in self._placed:
                            self._placed[did].x, self._placed[did].y = dx, dy
            self._save_registry()
        self.compute_occlusion()
        self._schedule_next_minute_tick()
        self.publish_state()
        return {'ok': True, 'widget_id': widget_id, 'workspace': target_ws, 'x': w.x, 'y': w.y}

    def _begin_drag_session(self, item_id: str, external_key: str = '') -> None:
        if self._drag_item_id == item_id and self._drag_external_key == external_key and self._drag_base_positions:
            return
        self._drag_item_id = item_id
        self._drag_external_key = external_key
        self._drag_base_positions = {
            wid: (w.x, w.y, w.size, w.workspace)
            for wid, w in self._placed.items()
            if not w.retired and not w.parked_display
        }
        self._drag_preview_positions = {}
        self._drag_merge_target_id = ''
        self._drag_dock_target = None

    def _clear_drag_session(self) -> None:
        self._drag_item_id = ''
        self._drag_external_key = ''
        self._drag_base_positions = {}
        self._drag_preview_positions = {}
        self._drag_merge_target_id = ''
        self._drag_output = ''
        self._drag_dock_target = None
        layers = getattr(self.desktop, 'layers', None) if self.desktop is not None else None
        if layers is not None:
            layers.send('dockDropHighlight', target='')

    def _dock_hit_at(self, output: str, x: float, y: float) -> dict[str, Any] | None:
        if self.desktop is None:
            return None
        layers = getattr(self.desktop, 'layers', None)
        launcher = getattr(self.desktop, 'launcher', None)
        if layers is None or launcher is None:
            return None
        ow, oh = layers.sizes.get(output, (1440, 900))
        size = int(getattr(self.desktop.preferences, 'size', 40))
        pitch = size + 16
        pins = launcher._pinned_keys()
        trailing = [*launcher._transient_order, *launcher._pair_keys(), *launcher._folder_keys()]
        from launcher import dock_layout
        fixed, running, overflow = dock_layout(ow, size, pins, trailing, fixed_slots=3)
        count = 1 + len(fixed) + len(running) + (1 if overflow else 0) + 2
        sep = 12 if running else 0
        dock_w = 8 + count * pitch + sep
        dock_h = pitch + 8
        dock_left = (ow - dock_w) * 0.5
        dock_top = oh - dock_h - 8
        if dock_top - 12 <= y <= oh and dock_left - 8 <= x <= dock_left + dock_w + 8:
            trash_left = dock_left + 4 + (count - 1) * pitch + sep
            if x >= trash_left:
                return {'zone': 'trash', 'output': output}
            return {'zone': 'pin', 'output': output}
        return None

    def preview_external_app_drag(self, desktop_id: str, output: str, x: int, y: int) -> dict[str, Any]:
        with self._lock:
            self._begin_drag_session('__ext__', external_key=desktop_id)
            self._drag_output = output
            ws = self._active_workspace_index()
            plan = self.plan_home_screen_drop(
                '__ext__', 'app', 'icon', x - 36, y - 36, output, ws,
                allow_merge=True, base_positions=self._drag_base_positions,
            )
            self._drag_merge_target_id = plan['target_id'] if plan['mode'] == 'merge' else ''
            self._drag_preview_positions = plan['displacements']
        self.publish_state()
        return plan

    def cancel_external_app_drag(self) -> None:
        with self._lock:
            if not self._drag_external_key:
                return
            self._clear_drag_session()
        self.publish_state()

    def place_app_from_drag(self, desktop_id: str, output: str, x: int, y: int) -> dict[str, Any]:
        with self._lock:
            self._clear_drag_session()
        return self.install_app_launcher(desktop_id, x=x - 36, y=y - 36, output=output, allow_merge=True)

    def _pin_app_to_dock(self, desktop_id: str) -> bool:
        launcher = getattr(self.desktop, 'launcher', None) if self.desktop is not None else None
        if launcher is None or not desktop_id:
            return False
        if desktop_id not in launcher.pins.order and desktop_id in launcher.catalog.apps:
            launcher.change(desktop_id)
            return True
        return False

    def activate_item(self, widget_id: str) -> dict[str, Any]:
        if self.is_locked():
            return {'ok': False, 'error': 'Session is locked.'}
        with self._lock:
            w = self._placed.get(widget_id)
            if w is None:
                return {'ok': False, 'error': 'Item not found.'}
            kind, did = w.kind, w.desktop_id
        if kind == 'group':
            with self._lock:
                self._expanded_group_id = '' if self._expanded_group_id == widget_id else widget_id
            self.publish_state()
            return {'ok': True, 'expanded_group_id': self._expanded_group_id}
        if kind == 'app' and did:
            launcher = getattr(self.desktop, 'launcher', None) if self.desktop is not None else None
            if launcher is not None:
                launcher.activate_app(did)
                return {'ok': True, 'launched': did}
        return {'ok': False, 'error': 'Cannot activate item.'}

    def remove_widget(self, widget_id: str) -> dict[str, Any]:
        if self.is_locked():
            return {'ok': False, 'error': 'Session is locked.'}
        with self._lock:
            pw = self._placed.pop(widget_id, None)
            if pw is None:
                return {'ok': False, 'error': f'Widget {widget_id!r} not found.'}
            if self._expanded_group_id == widget_id:
                self._expanded_group_id = ''
            self._drop_secrets(pw)
            self._removed_undo.append(pw)
            for prefix in ('', 'cal:', 'folder:', 'store:', *(f'{name}:' for name in ONLINE_CALENDAR_REVISIONS)):
                mon = self._file_monitors.pop(prefix + widget_id, None)
                if mon is not None and hasattr(mon, 'cancel'):
                    mon.cancel()
            if self.personal and pw.kind == 'widget':
                shutil.rmtree(self._bundle_dir(widget_id), ignore_errors=True)
            self._save_persisted()
            has_upower_widget = any(self._source_type(w.bundle) in UPOWER_SOURCE_TYPES for w in self._placed.values())
            has_mail_widget = any(self._source_type(w.bundle) == 'mail.peek' for w in self._placed.values())

        if not has_upower_widget:
            self._detach_upower()
        if not has_mail_widget:
            self._detach_mail_store_watchers()
        self._schedule_next_minute_tick()
        self.publish_state()
        self._retire_host_if_idle()
        return {'ok': True, 'removed': widget_id}

    def undo_remove_widget(self) -> dict[str, Any]:
        with self._lock:
            if not self._removed_undo:
                return {'ok': False, 'error': 'Nothing to undo.'}
            pw = self._removed_undo[-1]
            if pw.kind in ('app', 'group'):
                out_name = self._preferred_placement_output(pw.output) if self._outputs_known else (pw.output or self._outputs[0]['name'])
                home = self._live_output(out_name, pw.display_id) or self._outputs[0]
                pw.output = home['name']
                self._assign_output(pw, home)
                if not pw.parked_display:
                    plan = self.plan_home_screen_drop(
                        pw.widget_id, pw.kind, pw.size, pw.x, pw.y, pw.output, pw.workspace, allow_merge=False,
                    )
                    if plan['mode'] == 'place':
                        pw.x, pw.y = plan['pos']
                        for did, (dx, dy) in plan['displacements'].items():
                            if did in self._placed:
                                self._placed[did].x, self._placed[did].y = dx, dy
                self._placed[pw.widget_id] = pw
                self._removed_undo.pop()
                self._save_registry()
                restored = {'ok': True, 'widget_id': pw.widget_id, 'kind': pw.kind,
                            'x': pw.x, 'y': pw.y, 'output': pw.output, 'workspace': pw.workspace}
            else:
                restored = None
        if restored is not None:
            self._ensure_host_process()
            self.publish_state()
            return restored
        with self._lock:
            if not self._removed_undo:
                return {'ok': False, 'error': 'Nothing to undo.'}
            pw = self._removed_undo.pop()

        def work() -> None:
            for key, (value, host) in pw.held_secrets.items():
                self._store_secret(pw.widget_id, pw.bundle, key, value, host)

        def restore(error: str) -> dict[str, Any]:
            with self._lock:
                result = self.install_widget(
                    pw.bundle,
                    source_py=pw.source_py,
                    widget_id=pw.widget_id,
                    size=pw.size,
                    x=pw.x,
                    y=pw.y,
                    output=pw.output,
                    display_id=pw.display_id,
                    settings=pw.settings,
                    restored=pw,
                )
                if not result['ok']:
                    self._removed_undo.append(pw)
                elif error:     # The widget is back. Its card says why it has no key.
                    self._placed[pw.widget_id].last_error = error
            if error:
                self.publish_state()
            return result

        if not secret_settings(pw.bundle):
            return restore('')
        return {'widget_id': pw.widget_id, **self._with_keyring(work, restore)}

    def bind_dropped_object(self, raw_path: str, *, place_immediately: bool = True, output: str = '') -> dict[str, Any]:
        """Tear-Off / Drop-to-Bind: turn a folder, .ics, .vcf, or note into a live widget."""
        if self.is_locked():
            return {'ok': False, 'error': 'Session is locked.'}
        if not raw_path:
            return {'ok': False, 'error': 'A path is required.'}
        p = Path(os.path.expanduser(raw_path))
        if is_protected_path(p):
            return {'ok': False, 'error': f'Protected credential path denied: {raw_path}'}
        if not p.exists():
            return {'ok': False, 'error': f'Path does not exist: {raw_path}'}

        catalog = {c['template_id']: c['bundle'] for c in builtin_catalog()}
        if p.is_dir():
            bnd = json.loads(json.dumps(catalog['folder-watch']))
            bnd['name'] = p.name or 'Folder'
            bnd['settings']['folder']['default'] = str(p.resolve())
            bnd['grants']['paths'] = [str(p.resolve())]
        elif p.suffix.lower() == '.ics':
            bnd = json.loads(json.dumps(catalog['up-next-calendar']))
            bnd['name'] = p.stem.replace('_', ' ').title()[:36] or 'Calendar'
        elif p.suffix.lower() in ('.vcf', '.vcard'):
            name = p.stem.replace('_', ' ').title()
            email_addr = ''
            try:
                for line in p.read_text(encoding='utf-8', errors='replace').splitlines():
                    if line.upper().startswith('FN:'):
                        name = line.split(':', 1)[1].strip() or name
                    elif line.upper().startswith('EMAIL'):
                        email_addr = line.split(':', 1)[1].strip()
            except OSError:
                pass
            bnd = {
                'widget': 1,
                'name': name[:40],
                'description': 'Contact drop card — drop files or text to draft an email.',
                'sizes': ['small', 'wide'],
                'source': {'type': 'contact.card'},
                'grants': {'local_sources': ['contact.card']},
                'settings': {
                    'name': {'type': 'text', 'label': 'Contact', 'default': name},
                    'email': {'type': 'text', 'label': 'Email', 'default': email_addr},
                },
                'sample': {
                    'name': name,
                    'email': email_addr or 'alex@example.org',
                    'organization': 'Drop file to compose Mail draft',
                },
                'empty': 'Contact unavailable',
                'view': {
                    'type': 'column',
                    'gap': 6,
                    'children': [
                        {'type': 'text', 'text': 'CONTACT', 'role': 'caption', 'tone': 'accent', 'icon': 'person', 'keep': 2},
                        {'type': 'text', 'text': '$settings.name', 'role': 'heading', 'tone': 'ink', 'keep': 1},
                        {'type': 'text', 'text': '$settings.email', 'role': 'caption', 'tone': 'secondary', 'keep': 1},
                        {'type': 'dropTarget', 'label': 'Drop file to draft email', 'accept': 'any', 'action': 'mail.compose_draft', 'args': {'to': '$settings.email', 'subject': 'For $settings.name'}, 'keep': 1},
                    ],
                },
            }
        else:
            # Note / Document Tear-Off card
            snippet = ''
            try:
                snippet = p.read_text(encoding='utf-8', errors='replace').strip().splitlines()[0][:80]
            except Exception:
                snippet = p.name
            bnd = {
                'widget': 1,
                'name': p.name[:40],
                'description': 'Pinned document shortcut & preview.',
                'sizes': ['small', 'wide'],
                'source': {'type': 'none'},
                'grants': {'paths': [str(p.resolve())]},
                'settings': {
                    'file_path': {'type': 'text', 'label': 'Document', 'default': str(p.resolve())},
                    'note': {'type': 'text', 'label': 'Preview line', 'default': snippet or p.name},
                },
                'sample': {'note': snippet or p.name},
                'empty': 'File unavailable',
                'view': {
                    'type': 'column',
                    'gap': 6,
                    'children': [
                        {'type': 'text', 'text': 'DOCUMENT', 'role': 'caption', 'tone': 'accent', 'icon': 'bookmark', 'keep': 2},
                        {'type': 'text', 'text': p.name[:32], 'role': 'action', 'tone': 'ink', 'keep': 1},
                        {'type': 'text', 'text': '$settings.note', 'role': 'caption', 'tone': 'secondary', 'maxLines': 2, 'keep': 1},
                        {'type': 'button', 'label': 'Open in Editor', 'style': 'tonal', 'action': 'editor.open', 'args': {'path': '$settings.file_path'}, 'keep': 1},
                    ],
                },
            }

        if place_immediately:
            return self.install_widget(bnd, size='wide', output=output)
        self.load_into_studio_draft(bnd, None, note=f'Bound to {p.name}')
        return {'ok': True, 'draft': bnd}

    def pin_structured_object(self, msg: dict[str, Any]) -> dict[str, Any]:
        """Pin a snapshot of an object supplied by a native app."""
        kind = msg.get('kind')
        output = str(msg.get('output') or '')
        produced = widget_producers.pin(msg, self.home_dir)
        if produced is not None:
            return self.install_widget(produced[0], size='wide', output=output, settings=produced[1])
        if kind == 'folder' or 'path' in msg:
            return self.bind_dropped_object(str(msg.get('path') or ''), place_immediately=True, output=output)

        bundle: dict[str, Any] = {
            'widget': 1, 'private': True, 'sizes': ['small', 'wide'],
            'source': {'type': 'none'}, 'sample': {}, 'empty': 'Pinned item unavailable',
        }
        if kind == 'event':
            bundle['name'] = 'Up Next'
            defaults = {'title': 'Design Review', 'location': 'Studio B',
                        'start_iso': (datetime.now().astimezone() + timedelta(days=1)).isoformat()}
            start = str(msg.get('start_iso') or '').strip()
            bundle['sample']['start_iso'] = defaults['start_iso']
            if format_countdown_value(start)[0] != '--':
                bundle['until'] = {'type': 'countdown_reached', 'target_setting': 'start_iso'}
            children = [
                {'type': 'text', 'role': 'heading', 'text': '$settings.title'},
                {'type': 'countdown', 'target': '$settings.start_iso', 'tone': 'accent'},
                {'type': 'text', 'role': 'caption', 'text': '$settings.location'},
            ]
        elif kind == 'contact':
            bundle['name'] = 'Contact'
            defaults = {'name': 'Contact', 'email': 'alex@example.org', 'phone': '555-0100', 'city': ''}
            children = [
                {'type': 'text', 'role': 'heading', 'text': '$settings.name'},
                {'type': 'text', 'role': 'caption', 'text': '$settings.email'},
                {'type': 'text', 'role': 'caption', 'text': '$settings.phone'},
            ]
            if str(msg.get('city') or '').strip():
                bundle['source'] = {'type': 'sky.daylight'}
                bundle['sample'] = {'phase': 'Daylight'}
                children.append({'type': 'text', 'role': 'caption', 'tone': 'accent',
                                 'text': '{$settings.city} · {$phase}'})
            else:
                bundle['source'] = {'type': 'contact.card', 'pinned': True}
        elif kind == 'note':
            bundle['name'] = 'Note'
            defaults = {'title': 'Note', 'text': 'First line\nSecond line'}
            children = [
                {'type': 'text', 'role': 'heading', 'text': '$settings.title'},
                {'type': 'text', 'role': 'caption', 'text': '$settings.text', 'maxLines': 3},
            ]
        else:
            return {'ok': False, 'error': 'Choose an event, contact, note, feed, recording, message or folder to pin.'}

        bundle['settings'] = {
            key: {'type': 'text', 'label': key.replace('_', ' ').capitalize(), 'default': value}
            for key, value in defaults.items()
        }
        bundle['view'] = {'type': 'column', 'gap': 4, 'children': children}
        settings = {key: str(msg.get(key) or '') for key in defaults}
        for key in ('title', 'name'):
            if key in defaults and not settings[key].strip():
                settings[key] = defaults[key]
        return self.install_widget(bundle, size='wide', output=output, settings=settings)

    def _perform_mpris_action(self, action: str) -> str | None:
        path = self.runtime_dir / MEDIA_FIXTURE
        if path.exists():
            data = self._read_widget_fixture(MEDIA_FIXTURE)
            if data is None or data.get('empty'):
                return 'No active media player.'
            if action == 'media.play_pause':
                data['playing'] = not data.get('playing')
            else:
                index = data.get('track_index', 0)
                step = 1 if action == 'media.next' else -1
                data['track_index'] = max(0, (index if isinstance(index, int) else 0) + step)
            data['last_action'] = action.removeprefix('media.')
            try:
                _atomic_write_private(path, json.dumps(data).encode('utf-8'))
            except OSError:
                return 'Could not update playback.'
            return None

        bus = self._mpris_connection()
        player = self._active_mpris_player(bus) if bus is not None else None
        if player is None:
            return 'No active media player.'
        try:
            bus.call_sync(player[0], MPRIS_PATH, MPRIS_PLAYER, MPRIS_ACTIONS[action], None, None,
                          Gio.DBusCallFlags.NO_AUTO_START, 150, None)
        except GLib.Error:
            return 'The media player did not accept the action.'
        return None

    def _perform_mpris_action_async(self, w: PlacedWidget | None, action: str) -> None:
        self._perform_mpris_action(action)
        if w is not None:
            GLib.idle_add(lambda: (self._refresh_widget(w, reason='action'), False)[1])

    def _perform_continuity_action(self, action: str, device_id: str, dropped_paths: list[str]) -> str | None:
        svc = getattr(self.desktop, 'continuity', None)
        peer = self._resolve_continuity_peer()
        if peer is None or peer['device_id'] != device_id:
            return 'The paired phone has changed.'
        path = self.runtime_dir / CONTINUITY_FIXTURE
        fixture = self._read_widget_fixture(CONTINUITY_FIXTURE) if svc is None else None
        if svc is None and fixture is None:
            return 'Continuity is unavailable.'

        try:
            if action == 'continuity.toggle_hotspot':
                connect = not peer['hotspot_active']
                if svc is not None:
                    if not svc.toggle_phone_hotspot(device_id, connect):
                        return 'The phone hotspot is unavailable.'
                elif fixture.get('pairedDevices'):
                    fixture['hotspotConnectedDevice'] = device_id if connect else ''
                    for entry in fixture['pairedDevices']:
                        if isinstance(entry, dict) and entry.get('id') == device_id:
                            entry['hotspotConnected'] = connect
                else:
                    fixture['hotspot_active'] = connect
            else:
                valid_paths = []
                for raw in dropped_paths:
                    dropped = _local_path(raw, self.home_dir)
                    if dropped is None:
                        return 'Protected or invalid file path denied.'
                    if dropped.is_file() and not dropped.is_symlink():
                        valid_paths.append(str(dropped))
                if not valid_paths:
                    return 'Drop a local file to send to the phone.'
                if svc is not None:
                    svc.send_files_to_peer(device_id, valid_paths)
                else:
                    fixture['sent_files'] = valid_paths
            if fixture is not None:
                _atomic_write_private(path, json.dumps(fixture).encode('utf-8'))
        except (OSError, ValueError):
            return 'Continuity could not complete the action.'
        return None

    def perform_widget_action(
        self,
        widget_id: str,
        action: str,
        args: dict[str, Any] | None = None,
        *,
        dropped_paths: list[str] | None = None,
        dropped_text: str | None = None,
    ) -> dict[str, Any]:
        """Execute a typed, reversible action or bi-directional drop on a widget."""
        if self.is_locked():
            return {'ok': False, 'error': 'Session is locked.'}
        act = str(action or '').strip()
        if any(act.lower().startswith(p) for p in FORBIDDEN_ACTION_PREFIXES):
            return {'ok': False, 'error': f'Forbidden widget action: {act}'}

        with self._lock:
            is_draft = widget_id == '__draft__'
            is_preview = widget_id.startswith('__preview__:')
            preview_item = None
            if is_preview:
                preview_tid = widget_id.split(':', 1)[1]
                preview_item = next((c for c in builtin_catalog() if c['template_id'] == preview_tid), None)
                if preview_item is None:
                    return {'ok': False, 'error': f'Unknown preview template {preview_tid!r}'}
                w = None
                target_state = self._catalog_preview_state.setdefault(preview_tid, {})
                target_bundle = preview_item['bundle']
                target_settings = _effective_settings(target_bundle, {})
            else:
                w = None if is_draft else self._placed.get(widget_id)
                if not is_draft and w is None:
                    return {'ok': False, 'error': f'Unknown widget {widget_id!r}'}
                if is_draft and self._draft_bundle is None:
                    return {'ok': False, 'error': 'There is no draft yet.'}
                target_state = {} if is_draft else w.state
                target_bundle = self._draft_bundle if is_draft else w.bundle
                target_settings = _effective_settings(target_bundle, {} if is_draft else w.settings)
            src_type = (target_bundle.get('source') or {}).get('type')

            if src_type == 'media.mpris' and act == 'media.open_listen':
                self._launch_desktop_target('Listen', [])
                return {'ok': True}
            media_action = src_type == 'media.mpris' and act in MPRIS_ACTIONS
            phone_action = src_type == 'continuity.peer' and act in ('continuity.toggle_hotspot', 'continuity.send_files')
            if media_action and self._off_loop():
                # A player that hangs takes its time over the answer, and the panel must not wait with it.
                self._executor.submit(self._perform_mpris_action_async, w, act)
                return {'ok': True}
            if media_action:
                error = self._perform_mpris_action(act)
            elif phone_action:
                if w is None or not w.last_good_data:
                    return {'ok': False, 'error': 'No paired phone is shown.'}
                shown_device = w.last_good_data.get('device_id')
                if (args or {}).get('device_id', shown_device) != shown_device:
                    return {'ok': False, 'error': 'The paired phone has changed.'}
                error = self._perform_continuity_action(act, shown_device, dropped_paths or [])
            if media_action or phone_action:
                if error:
                    return {'ok': False, 'error': error}
                if w is not None:
                    self._refresh_widget(w, reason='action')
                self.publish_state()
                return {'ok': True}

            if act == 'state.increment':
                today = date.today().isoformat()
                by_day = dict(target_state.get('by_day') or {}) if isinstance(target_state.get('by_day'), dict) else {}
                new_val = int(by_day.get(today, target_state.get('count', 0)) or 0) + int((args or {}).get('step', 1))
                by_day[today] = new_val
                target_state['by_day'] = by_day
                target_state['count'] = new_val
                if not is_draft and w is not None:
                    self._refresh_widget(w, reason='action')
                    self._save_persisted()
                self.publish_state()
                return {'ok': True, 'count': new_val}

            if act == 'state.reset':
                today = date.today().isoformat()
                by_day = dict(target_state.get('by_day') or {}) if isinstance(target_state.get('by_day'), dict) else {}
                by_day[today] = 0
                target_state['by_day'] = by_day
                target_state['count'] = 0
                if not is_draft and w is not None:
                    self._refresh_widget(w, reason='action')
                    self._save_persisted()
                self.publish_state()
                return {'ok': True, 'count': 0}

            if act == 'state.toggle':
                key = str((args or {}).get('key') or 'checked')
                target_state[key] = not bool(target_state.get(key, False))
                if not is_draft and not is_preview and w is not None:
                    self._refresh_widget(w, reason='action')
                    self._save_persisted()
                self._schedule_refresh_timers()
                self.publish_state()
                return {'ok': True, key: target_state[key]}

            if act == 'state.page':
                key = str((args or {}).get('key') or 'page')
                count = max(1, int((args or {}).get('count') or 1))
                if args is not None and 'index' in args:
                    new_idx = int(args['index']) % count
                else:
                    delta = int((args or {}).get('delta') or 1)
                    new_idx = (int(target_state.get(key) or 0) + delta) % count
                target_state[key] = new_idx
                if not is_draft and not is_preview and w is not None:
                    self._save_persisted()
                self.publish_state()
                return {'ok': True, key: new_idx}

            if act == 'state.set_text':
                key = str((args or {}).get('key') or 'text')
                max_len = max(1, min(500, int((args or {}).get('maxLength') or 160)))
                val = str((args or {}).get('text') or '').strip()[:max_len]
                target_state[key] = val
                if not is_draft and not is_preview and w is not None:
                    self._refresh_widget(w, reason='action')
                    self._save_persisted()
                self.publish_state()
                return {'ok': True, key: val}

            if act == 'state.append_item':
                key = str((args or {}).get('key') or 'items')
                text = str((args or {}).get('text') or '').strip()[:160]
                if text:
                    cur = list(target_state.get(key) or []) if isinstance(target_state.get(key), list) else []
                    cur.append({'title': text, 'detail': 'Added'})
                    target_state[key] = cur[-20:]
                if not is_draft and not is_preview and w is not None:
                    self._refresh_widget(w, reason='action')
                    self._save_persisted()
                self.publish_state()
                return {'ok': True, key: target_state.get(key, [])}

            plugin_entry = self._plugin_registry.plugin_for_action(act, str(src_type or ''))
            if plugin_entry is not None and plugin_entry.module is not None:
                handler = getattr(plugin_entry.module, 'on_action', None)
                if callable(handler):
                    plugin_res = handler(
                        self, act, args or {}, target_settings, target_state,
                        dropped_paths=dropped_paths, dropped_text=dropped_text,
                    )
                    if plugin_res is not None:
                        if not is_draft and not is_preview and w is not None:
                            self._refresh_widget(w, reason='action')
                            self._save_persisted()
                            self._schedule_refresh_timers()
                        self.publish_state()
                        return plugin_res

            if act.startswith('provider:') and not is_draft and not is_preview and w is not None:
                sub_act = act.split(':', 1)[1]
                self._refresh_widget(w, reason='action', sync_python=True, action=sub_act, action_args=args or {})
                self._save_persisted()
                self.publish_state()
                return {'ok': True}

            if act == 'bookmark.capture' and not is_draft and w is not None:
                w.state['snapshot'] = self._capture_live_workspace_snapshot()
                self._refresh_widget(w, reason='action')
                self._save_persisted()
                self.publish_state()
                return {'ok': True, 'snapshot': w.state['snapshot']}

            if act == 'bookmark.restore' and not is_draft and w is not None:
                res = self._restore_workspace_snapshot(w, target_settings)
                return res

            if act == 'note.append_text' and not is_draft and w is not None and dropped_text:
                cur = str(w.settings.get('body') or target_settings.get('body') or '').strip()
                added = dropped_text.strip()[:240]
                w.settings['body'] = f'{cur}\n{added}' if cur else added
                self._refresh_widget(w, reason='action')
                self._save_persisted()
                self.publish_state()
                return {'ok': True}

            if act == 'focus.toggle' and not is_draft and w is not None:
                total = max(60, int(target_settings.get('minutes') or 25) * 60)
                if w.state.get('focus_running') and float(w.state.get('focus_end') or 0) > time.time():
                    w.state['focus_running'] = False
                else:
                    w.state['focus_running'] = True
                    w.state['focus_end'] = time.time() + total
                self._refresh_widget(w, reason='action')
                self._save_persisted()
                self.publish_state()
                return {'ok': True}

            if act == 'focus.reset' and not is_draft and w is not None:
                w.state['focus_running'] = False
                w.state['focus_end'] = 0.0
                self._refresh_widget(w, reason='action')
                self._save_persisted()
                self.publish_state()
                return {'ok': True}

            if act == 'widget.retire' and not is_draft and not is_preview and w is not None:
                return self.remove_widget(w.widget_id)

        if src_type in widget_producers.SOURCES:
            produced = widget_producers.perform(
                src_type, act, target_settings,
                (w.last_good_data if w is not None else target_bundle.get('sample')) or {},
                home=self.home_dir, open_app=self._open_app, request_app=self._request_app,
                dropped_paths=dropped_paths, dropped_text=dropped_text,
            )
            if produced is not None:
                return produced

        # File / App / Bi-Directional Drop Actions (Tier-2 Reversible Drafts & Safe Keep-Both Copies!)
        if act in ('files.open', 'files.reveal'):
            target_p = str((args or {}).get('path') or target_settings.get('folder') or '').strip()
            if not target_p or is_protected_path(Path(os.path.expanduser(target_p))):
                return {'ok': False, 'error': 'Protected or empty path.'}
            self._launch_desktop_target('lumen-files', [os.path.expanduser(target_p)])
            return {'ok': True, 'opened': target_p}

        if act == 'editor.open':
            target_p = str((args or {}).get('path') or target_settings.get('file_path') or '').strip()
            if not target_p or is_protected_path(Path(os.path.expanduser(target_p))):
                return {'ok': False, 'error': 'Protected or empty path.'}
            self._launch_desktop_target('lumen-editor', [os.path.expanduser(target_p)])
            return {'ok': True, 'opened': target_p}

        if act == 'files.drop_copy':
            dest_raw = str((args or {}).get('path') or target_settings.get('folder') or '').strip()
            dest_dir = Path(os.path.expanduser(dest_raw))
            # A widget may name the folder, so never one that holds settings or programs to start.
            hidden = any(part.startswith('.') for part in dest_dir.resolve().relative_to(self.home_dir.resolve()).parts) \
                if dest_dir.resolve().is_relative_to(self.home_dir.resolve()) else False
            if not dest_raw or hidden or is_protected_path(dest_dir) or not dest_dir.is_dir():
                return {'ok': False, 'error': 'Invalid destination folder.'}
            copied: list[str] = []
            for src_raw in (dropped_paths or []):
                sp = Path(os.path.expanduser(src_raw))
                if is_protected_path(sp) or not sp.is_file():
                    continue
                target_file = _keep_both_destination(dest_dir, sp.name)
                shutil.copy2(sp, target_file)
                copied.append(str(target_file))
            if not is_draft and w is not None:
                self._refresh_widget(w, reason='action')
                self.publish_state()
            return {'ok': True, 'copied': copied}

        if act == 'mail.compose_draft':
            # Bi-directional Contact / Meeting drop -> prepares ONE unsent Mail draft (never auto-sends!).
            to_addr = str((args or {}).get('to') or target_settings.get('email') or '').strip()
            subj = str((args or {}).get('subject') or target_bundle.get('name') or 'Follow-up').strip()
            attachments = [
                str(Path(os.path.expanduser(p)).resolve())
                for p in (dropped_paths or [])
                if Path(os.path.expanduser(p)).is_file() and not is_protected_path(Path(os.path.expanduser(p)))
            ]
            body = (dropped_text or '').strip()
            draft_record = self._stage_unsent_mail_draft(to_addr=to_addr, subject=subj, body=body, attachments=attachments)
            return {'ok': True, 'draft': draft_record}

        return {'ok': True, 'action': act}

    def _capture_live_workspace_snapshot(self) -> dict[str, Any]:
        wins = []
        ws_idx = 0
        ws_name = 'Desk 1'
        if self.desktop is not None:
            if getattr(self.desktop, 'workspaces', None) is not None:
                ws_idx = int(self.desktop.workspaces.active)
                desks = getattr(self.desktop.workspaces, 'workspaces', ()) or ()
                if 0 <= ws_idx < len(desks):
                    ws_name = str(desks[ws_idx].get('name') or f'Desk {ws_idx + 1}')
            if getattr(self.desktop, 'switcher', None) is not None:
                for win in getattr(self.desktop.switcher, 'live_windows', ()) or ():
                    if win.get('transient') or (win.get('app_id') or '') == 'LumenWidgets':
                        continue
                    pl = win.get('placement') or self._session_geometry.get(int(win.get('id') or 0))
                    if isinstance(pl, (list, tuple)) and len(pl) >= 4:
                        wins.append({
                            'id': win.get('id'),
                            'app_id': str(win.get('app_id') or ''),
                            'placement': [int(x) for x in pl],
                            'maximized': bool(win.get('maximized')),
                            'workspace': int(win.get('workspace', ws_idx)),
                        })
        return {
            'workspace': ws_idx,
            'workspace_name': ws_name,
            'windows': wins,
            'files': [],
            'saved_iso': datetime.now().astimezone().isoformat(timespec='seconds'),
        }

    def _restore_workspace_snapshot(self, w: PlacedWidget, settings: dict[str, Any]) -> dict[str, Any]:
        snap = w.state.get('snapshot') if isinstance(w.state.get('snapshot'), dict) else {}
        restored = 0
        if self.desktop is not None and getattr(self.desktop, 'switcher', None) is not None:
            live = list(getattr(self.desktop.switcher, 'live_windows', ()) or ())
            dest_ws = int(snap.get('workspace', 0))
            if getattr(self.desktop, 'workspaces', None) is not None and dest_ws != int(self.desktop.workspaces.active):
                self.desktop.switcher.send_command(f'switch_workspace {dest_ws}')
            used_ids: set[Any] = set()
            for goal in snap.get('windows') or []:
                match = next(
                    (lw for lw in live if lw.get('id') not in used_ids and lw.get('app_id') == goal.get('app_id')),
                    None,
                )
                if match is not None and isinstance(goal.get('placement'), list) and len(goal['placement']) in (4, 7):
                    used_ids.add(match.get('id'))
                    coords = ' '.join(str(int(v)) for v in goal['placement'])
                    mx = int(bool(goal.get('maximized')))
                    if self.desktop.switcher.send_command(f"restore_view {match['id']} {coords} {mx} 0"):
                        restored += 1
        scene_name = str(settings.get('scene_name') or '').strip()
        if scene_name:
            self.set_active_scene(scene_name)
        return {'ok': True, 'restored_windows': restored, 'snapshot': snap}

    def _stage_unsent_mail_draft(
        self,
        *,
        to_addr: str,
        subject: str,
        body: str,
        attachments: list[str],
    ) -> dict[str, Any]:
        drafts_dir = self.runtime_dir / 'widget-mail-drafts'
        drafts_dir.mkdir(parents=True, exist_ok=True)
        draft_id = f'draft-{uuid.uuid4().hex[:8]}'
        record = {
            'draft_id': draft_id,
            'to': to_addr,
            'subject': subject,
            'body': body,
            'attachments': attachments,
            'unsent': True,
            'created_at': datetime.now().astimezone().isoformat(),
        }
        _atomic_write_private(
            drafts_dir / f'{draft_id}.json',
            json.dumps(record, indent=2, ensure_ascii=False).encode('utf-8'),
        )
        # If Desktop MCP controller is running, also dispatch pre-filled compose window when live Mail is open.
        if self.desktop is not None and getattr(self.desktop, 'mcp', None) is not None:
            try:
                if hasattr(self.desktop.mcp, 'open_mail_draft_from_widget'):
                    self.desktop.mcp.open_mail_draft_from_widget(record)
            except Exception:
                pass
        return record

    def _open_app(self, app: str, args: list[str]) -> None:
        if self.desktop is not None and hasattr(self.desktop, 'open'):
            self.desktop.open(app, args=args or None)
        else:
            self._launch_desktop_target(f'lumen-{app.lower()}', args)

    def _request_app(self, app: str, op: str, op_args: dict[str, Any], args: list[str]) -> None:
        """Ask a running app over the session bus, or open it with `args`."""
        def done(bus: Any, result: Any) -> None:
            try:
                accepted = json.loads(bus.call_finish(result).unpack()[0]).get('ok')
            except (GLib.Error, ValueError, AttributeError):
                accepted = False
            # Without arguments an open app only comes to the front.
            self._open_app(app, [] if accepted else args)

        name = f'org.lumenstep.{app.lower()}'
        if self.desktop is not None and Gio is not None:
            try:
                Gio.bus_get_sync(Gio.BusType.SESSION, None).call(
                    name, '/' + name.replace('.', '/'), 'org.lumenstep.MCP', 'Perform',
                    GLib.Variant('(ss)', (op, json.dumps(op_args))), GLib.VariantType('(s)'),
                    Gio.DBusCallFlags.NO_AUTO_START, 3000, None, done)
                return
            except GLib.Error:
                pass
        self._open_app(app, args)

    def _launch_desktop_target(self, cmd_name: str, args: list[str]) -> None:
        exe = shutil.which(cmd_name)
        if exe:
            try:
                subprocess.Popen([exe, *args], stdin=subprocess.DEVNULL)
                return
            except OSError:
                pass
        if self.desktop is not None and hasattr(self.desktop, 'open'):
            if 'files' in cmd_name:
                self.desktop.open('Files')
            elif 'editor' in cmd_name:
                self.desktop.open('Editor')
            elif cmd_name == 'Listen':
                self.desktop.open('Listen')

    # ------------------------------------------------------------------
    # "Create My Widget" Studio Conversational Flow (Agent + Local)
    # ------------------------------------------------------------------

    def export_widget_bundle(self, widget_id: str, dest_path: str | Path) -> dict[str, Any]:
        if self.is_locked():
            return {'ok': False, 'error': 'Session is locked.'}
        if not dest_path:
            return {'ok': False, 'error': 'An export path is required.'}
        try:
            dest = Path(dest_path).expanduser()
            if is_protected_path(dest, self.home_dir):
                return {'ok': False, 'error': 'Protected credential path denied.'}
            with self._lock:
                w = self._placed.get(widget_id)
                if w is None:
                    return {'ok': False, 'error': f'Unknown widget {widget_id!r}'}
                bundle = deepcopy(w.bundle)
                source_py = w.source_py

            def strip_path(value: Any) -> Any:
                if isinstance(value, str) and value.strip().startswith(('/', '~', str(self.home_dir))):
                    return ''
                if isinstance(value, list):
                    return [strip_path(item) for item in value]
                if isinstance(value, dict):
                    return {key: strip_path(item) for key, item in value.items()}
                return value

            grants = bundle.get('grants')
            if isinstance(grants, dict):
                grants.pop('cross_taint_owner_approved', None)
                if 'paths' in grants:
                    grants['paths'] = [p for p in strip_path(grants['paths'] or []) if p]
            for spec in (bundle.get('settings') or {}).values():
                if 'default' in spec:
                    spec['default'] = strip_path(spec['default'])
            pending = [bundle['view']]
            has_image = False
            while pending:
                node = pending.pop()
                kind = node.get('type')
                if kind == 'image':
                    has_image = True
                    raw_path = node.get('path', '')
                    if not raw_path.startswith('$'):
                        node['path'] = ''
                elif kind in ('column', 'row', 'grid', 'stack'):
                    pending.extend(node['children'])
            if has_image:
                bundle['sample'] = strip_path(bundle['sample'])
            archive = {'format': 'lumenwidget/1', 'bundle': bundle, 'source_py': source_py}
            _atomic_write_private(dest, (json.dumps(archive, indent=2, ensure_ascii=False) + '\n').encode('utf-8'))
        except (OSError, ValueError, RuntimeError) as exc:
            return {'ok': False, 'error': str(exc)}
        return {'ok': True, 'path': str(dest)}

    def reveal_widget_files(self, widget_id: str) -> dict[str, Any]:
        """Open a placed widget's folder in Files. Saved edits to its files appear on the card at once."""
        if self.is_locked():
            return {'ok': False, 'error': 'Session is locked.'}
        with self._lock:
            if widget_id not in self._placed:
                return {'ok': False, 'error': 'That widget is no longer on the desktop.'}
            folder = self._bundle_dir(widget_id)
        if not folder.is_dir():
            return {'ok': False, 'error': 'This session does not keep widget files.'}
        self._launch_desktop_target('lumen-files', [str(folder)])
        return {'ok': True, 'opened': str(folder)}

    def import_widget_preview(self, raw_path: str | Path, *, raise_studio: bool = True) -> dict[str, Any]:
        if self.is_locked():
            return {'ok': False, 'error': 'Session is locked.'}
        if not raw_path:
            return {'ok': False, 'error': 'A widget bundle path is required.'}
        try:
            path = Path(raw_path).expanduser()
            if is_protected_path(path, self.home_dir):
                return {'ok': False, 'error': 'Protected credential path denied.'}
            if path.is_dir():
                manifest = path / 'widget.json'
                source = path / 'source.py'
                if any(is_protected_path(p, self.home_dir) for p in (manifest, source)):
                    return {'ok': False, 'error': 'Protected credential path denied.'}
                if not manifest.is_file():
                    return {'ok': False, 'error': 'The widget folder needs a widget.json file.'}
                bundle = json.loads(manifest.read_text(encoding='utf-8'))
                source_py = source.read_text(encoding='utf-8') if source.is_file() else None
            else:
                if not path.is_file():
                    return {'ok': False, 'error': 'The widget bundle file does not exist.'}
                archive = json.loads(path.read_text(encoding='utf-8'))
                if not isinstance(archive, dict) or archive.get('format') != 'lumenwidget/1':
                    return {'ok': False, 'error': 'Expected a lumenwidget/1 bundle.'}
                bundle = archive.get('bundle')
                source_py = archive.get('source_py')
            if not isinstance(bundle, dict) or (source_py is not None and not isinstance(source_py, str)):
                return {'ok': False, 'error': 'Invalid widget bundle or Python source.'}
            grants = bundle.get('grants')
            if isinstance(grants, dict):
                grants.pop('cross_taint_owner_approved', None)
            validation = validate_widget_bundle(bundle, source_code=source_py)
        except (OSError, ValueError, TypeError, RuntimeError, OverflowError) as exc:
            return {'ok': False, 'error': str(exc)}
        if not validation['valid']:
            return {'ok': False, 'error': 'Widget failed 16-cell validation.', 'validation': validation}
        self.load_into_studio_draft(bundle, source_py, stamp='Imported Bundle (Review Grants)')
        if raise_studio:
            self.show_studio(mode='create')
        return {'ok': True, 'validation': validation}

    # ------------------------------------------------------------------
    # Create My Widget: the draft, its conversation and the assistant's job
    # ------------------------------------------------------------------

    def _publish_soon(self) -> None:
        """Publish from a worker thread."""
        if self.desktop is not None and GLib is not None:
            GLib.idle_add(lambda: (self.publish_state(), False)[1])
        else:
            self.publish_state()

    def _author(self) -> dict[str, Any] | None:
        """The connected assistant that writes custom widgets, or None."""
        assistant = getattr(self.desktop, 'assistant', None)
        if assistant is None:
            return None
        import assistant_drivers
        return assistant_drivers.connected_provider(assistant)

    @staticmethod
    def _author_label(author: dict[str, Any]) -> str:
        return f"{author['provider_name']} · {author['model_label']}"

    def _draft_say(self, role: str, text: str, stamp: str = '', detail: str = '') -> None:
        entry = {'role': role, 'text': text}
        if stamp:
            entry['stamp'] = stamp
        if detail:
            entry['detail'] = detail
        self._draft_messages.append(entry)
        del self._draft_messages[:-DRAFT_MESSAGE_LIMIT]

    def _draft_version(self) -> tuple[dict[str, Any], str | None, str, str, bool]:
        return (deepcopy(self._draft_bundle), self._draft_source_py, self._draft_provider_stamp,
                self._draft_size, self._draft_trusted)

    def _draft_put(self, version: tuple[dict[str, Any], str | None, str, str, bool]) -> None:
        bundle, self._draft_source_py, self._draft_provider_stamp, size, self._draft_trusted = version
        self._draft_bundle = bundle
        sizes = bundle.get('sizes') or ['small']
        size = size or bundle.get('preferred_size') or ('wide' if 'wide' in sizes else sizes[0])
        self._draft_size = size if size in sizes else sizes[0]
        self._draft_validation = validate_widget_bundle(bundle, source_code=self._draft_source_py)
        self._draft_live_reset()

    def _draft_live_reset(self) -> None:
        self._draft_data, self._draft_state, self._draft_notice = None, {}, ''
        self._draft_loading = False
        self._draft_serial += 1

    def _draft_replace(self, bundle: dict[str, Any], source_py: str | None, stamp: str, *, trusted: bool) -> None:
        if self._draft_bundle is not None:
            self._draft_undo.append(self._draft_version())
        self._draft_redo.clear()
        self._draft_put((deepcopy(bundle), source_py, stamp, '', trusted))

    def _draft_clear(self) -> None:
        self._draft_bundle, self._draft_source_py = None, None
        self._draft_validation, self._draft_provider_stamp = {}, ''
        self._draft_editing_id, self._draft_flipped, self._draft_trusted = '', False, False
        self._draft_settings = {}
        self._draft_secrets = {}
        self._draft_messages.clear()
        self._draft_undo.clear()
        self._draft_redo.clear()
        self._draft_live_reset()

    def reset_studio_draft(self) -> None:
        """Start Over: forget the draft and its conversation, and stop any request in flight."""
        self.cancel_studio_draft(quiet=True)
        with self._lock:
            self._draft_clear()
        self.publish_state()

    def load_into_studio_draft(
        self,
        bundle: dict[str, Any],
        source_py: str | None,
        *,
        editing_id: str = '',
        note: str = '',
        stamp: str = 'Template',
        trusted: bool = False,
    ) -> None:
        """Show a widget from outside the conversation as the draft. Only a `trusted` one is tried out live."""
        self.cancel_studio_draft(quiet=True)
        with self._lock:
            self._draft_replace(bundle, source_py, stamp, trusted=trusted)
            self._draft_editing_id = editing_id
            self._draft_settings = {}
            self._draft_secrets = {}
            if note:
                self._draft_say('note', note, stamp)
            self._studio_mode = 'create'
        self._draft_refresh_live()
        self.publish_state()

    def _draft_refresh_live(self) -> None:
        """Read live data for the preview, off the main loop. A stale answer is dropped."""
        with self._lock:
            bundle = self._draft_bundle
            if bundle is None or not self._draft_trusted or not self._draft_validation.get('valid'):
                return
            kind = self._source_type(bundle)
            if kind != 'python' and kind not in NETWORK_SOURCES:
                return
            settings = dict(self._draft_settings)
            if kind == widget_weather.SOURCE and not my_place.read_place() and not str(
                    _effective_settings(bundle, settings).get('location') or '').strip():
                return      # no place yet: the preview shows the example
            self._draft_loading = True
            args = (self._draft_serial, deepcopy(bundle), self._draft_source_py, dict(self._draft_state),
                    self._draft_size, settings, self._draft_editing_id, dict(self._draft_secrets))
        self._executor.submit(self._draft_trial, *args)

    def _draft_trial(self, serial: int, bundle: dict[str, Any], source_py: str | None,
                     state: dict[str, Any], size: str, settings: dict[str, Any],
                     editing_id: str = '', typed: dict[str, tuple[str, str]] | None = None) -> None:
        result = try_out_widget(bundle, source_py, self._draft_fetcher, state, size, settings,
                                self._source_inputs(bundle, editing_id, typed), my_place.read_place())
        with self._lock:
            if serial != self._draft_serial:
                return
            self._draft_apply_trial(result)
        self._publish_soon()

    def _draft_apply_trial(self, result: dict[str, Any]) -> None:
        self._draft_loading = False
        self._draft_data = result.get('data')
        self._draft_state = dict(result.get('state') or self._draft_state)
        if result.get('offline'):
            self._draft_notice = 'offline'
        else:
            self._draft_notice = str(result.get('notice') or result.get('problem') or '')

    def _draft_local(self, text: str, base: dict[str, Any] | None, base_source: str | None,
                     has_author: bool) -> tuple[dict[str, Any], str | None, str] | None:
        """What the ready-made set can do with a request at once. With an assistant connected it steps
        aside unless the request is plainly its own."""
        if base is not None:
            weather_edit = self._source_type(base) == widget_weather.SOURCE and bool(
                widget_weather.place_from_prompt(text) or widget_weather.bare_place(text)
                or widget_weather.units_from_prompt(text)
                or (widget_weather.means_here(text) and my_place.read_place()))
            if has_author and not weather_edit:
                return None
            return synthesize_widget_locally(text, base_bundle=base, base_source_py=base_source,
                                             home=my_place.read_place())
        topics = local_topics(text)
        if has_author and (len(topics) != 1 or topics[0] in STAND_IN_TOPICS):
            return None
        return synthesize_widget_locally(text, home=my_place.read_place())

    def start_studio_draft(self, prompt: str, *, refine: bool | None = None,
                           use_connected_agent: bool = True) -> dict[str, Any]:
        """Act on a request typed in Create My Widget. Returns at once; an assistant works in the background.

        A request changes the current draft when there is one, unless `refine` is False.
        """
        if self.is_locked():
            return {'ok': False, 'error': 'Session is locked.'}
        text = ' '.join((prompt or '').split())
        if not text:
            return {'ok': False, 'error': 'Describe the widget you want.'}
        with self._lock:
            if self._draft_job is not None:
                return {'ok': False, 'error': 'Still working on your last request.'}
            changing = self._draft_bundle is not None and refine is not False
            if not changing:
                self._draft_editing_id, self._draft_settings, self._draft_secrets = '', {}, {}
            base = deepcopy(self._draft_bundle) if changing else None
            base_source = self._draft_source_py if changing else None
            self._draft_say('user', text)
            self._studio_mode = 'create'
        author = self._author() if use_connected_agent else None
        local = self._draft_local(text, base, base_source, author is not None)
        if local is not None:
            bundle, source_py, summary = local
            with self._lock:
                self._draft_replace(bundle, source_py, 'Ready-made', trusted=True)
                self._draft_say('assistant', summary, 'Ready-made')
                validation = self._draft_validation
            self._draft_refresh_live()
            self.publish_state()
            return {'ok': True, 'bundle': bundle, 'validation': validation, 'summary': summary, 'stamp': 'Ready-made'}
        if author is None:
            sorry = NO_ASSISTANT_CHANGE if changing else NO_ASSISTANT
            with self._lock:
                self._draft_say('error', sorry)
            self.publish_state()
            return {'ok': False, 'error': sorry}

        import assistant_drivers
        job = DraftJob(agent=self._author_label(author), handle=assistant_drivers.BaseTurnHandle(),
                       phase=f"Asking {author['provider_name']}…")
        with self._lock:
            self._draft_job = job
        threading.Thread(target=self._draft_job_run, args=(job, text, base, base_source, author),
                         name='lumen-widget-author', daemon=True).start()
        self.publish_state()
        return {'ok': True, 'working': True, 'agent': job.agent}

    def generate_studio_draft(self, prompt: str, *, refine: bool = False,
                              use_connected_agent: bool = False) -> dict[str, Any]:
        """Draft from the ready-made set and return the result. It never waits on an assistant."""
        del use_connected_agent    # callers that want the assistant use start_studio_draft
        return self.start_studio_draft(prompt, refine=refine, use_connected_agent=False)

    def cancel_studio_draft(self, *, quiet: bool = False) -> bool:
        """Stop: end the assistant's turn and keep the draft as it was."""
        with self._lock:
            job, self._draft_job = self._draft_job, None
            if job is None:
                return False
            if not quiet:
                self._draft_say('note', 'Stopped. Nothing was changed.')
        job.handle.cancel()
        if not quiet:
            self.publish_state()
        return True

    def _draft_job_expire(self, job: DraftJob) -> None:
        with self._lock:
            if self._draft_job is not job:
                return
            self._draft_job = None
            self._draft_say('error', f'{job.agent} took too long to answer. Nothing was changed. Try again, '
                                     'or ask for something simpler.')
        job.handle.cancel()
        self._publish_soon()

    def _draft_phase(self, job: DraftJob, phase: str) -> None:
        with self._lock:
            if self._draft_job is not job or job.phase == phase:
                return
            job.phase = phase
        self._publish_soon()

    def _ask_assistant(self, author: dict[str, Any], request: str, handle: Any) -> str:
        """One turn with no tools, no folders and no desktop access: text in, text out."""
        import assistant_drivers
        scratch = self.runtime_dir / 'lumen-widget-author'
        scratch.mkdir(parents=True, exist_ok=True)
        os.chmod(scratch, 0o700)
        with tempfile.TemporaryDirectory(prefix='draft-', dir=str(scratch)) as cwd:
            turn = assistant_drivers.TurnRequest(
                prompt=request, cwd=cwd, full_access=False, mcp_command='',
                model=str(author.get('model') or ''), effort=str(author.get('effort') or ''))
            callbacks = assistant_drivers.TurnCallbacks(on_permission_request=lambda *_: False)
            return assistant_drivers.execute_provider_turn(author['spec'], turn, callbacks, handle, self.runtime_dir)

    def _draft_author(self, job: DraftJob, prompt: str, base: dict[str, Any] | None,
                      base_source: str | None, author: dict[str, Any]) -> dict[str, Any]:
        """Ask for the widget, check it, try it out, and send any problem back once for a correction."""
        if author['provider_id'] == 'local':
            guide = widget_author.compact_guide(TIME_FORMAT_HINT)
        else:
            guide = widget_author.guide({item['template_id']: item['bundle'] for item in builtin_catalog()},
                                        sorted(ALLOWED_SYMBOLS), TIME_FORMAT_HINT)
        attempt: dict[str, Any] | None = None
        problems: list[str] = []
        for correcting in (False, True):
            self._draft_phase(job, 'Fixing a problem…' if correcting else f"Asking {author['provider_name']}…")
            request = widget_author.build_request(prompt, guide, base_bundle=base, base_source=base_source,
                                                  attempt=attempt, problems=problems)
            answer = widget_author.parse_reply(self._ask_assistant(author, request, job.handle))
            if 'cannot' in answer:
                return answer
            bundle, source_py = answer['bundle'], answer['source_py']
            if isinstance(bundle.get('grants'), dict):
                bundle['grants'].pop('cross_taint_owner_approved', None)
            self._draft_phase(job, 'Checking the widget…')
            try:
                problems = [' '.join(str(error.get(key) or '') for key in ('path', 'error', 'fix')).strip()
                            for error in validate_widget_bundle(bundle, source_code=source_py)['errors']]
            except (ValueError, TypeError, AttributeError, KeyError, OverflowError) as exc:
                problems = [f'widget.json is malformed: {exc}']
            trial: dict[str, Any] = {}
            if not problems:
                hosts = self._declared_hosts(bundle)
                self._draft_phase(job, f'Trying it with {hosts[0]}…' if hosts else 'Trying it out…')
                trial = try_out_widget(
                    bundle, source_py, self._draft_fetcher, settings=self._draft_settings,
                    inputs=self._source_inputs(bundle, self._draft_editing_id, dict(self._draft_secrets)),
                    home=my_place.read_place())
                if trial.get('problem') and not trial.get('offline'):
                    problems = [f"Running it failed: {trial['problem']}"]
            if not problems:
                name = str(bundle.get('name') or 'your widget')
                return {'bundle': bundle, 'source_py': source_py, 'trial': trial,
                        'summary': answer['summary'] or f'Here is {name}.'}
            attempt = answer
        return {'error': f'{job.agent} wrote a widget, but it did not pass the desktop’s checks. '
                         'Nothing was changed. Try describing it another way.',
                'detail': '\n'.join(problems[:4])}

    def _draft_job_run(self, job: DraftJob, prompt: str, base: dict[str, Any] | None,
                       base_source: str | None, author: dict[str, Any]) -> None:
        watchdog = threading.Timer(DRAFT_TIMEOUT_SECONDS, self._draft_job_expire, args=(job,))
        watchdog.daemon = True
        watchdog.start()
        try:
            outcome = self._draft_author(job, prompt, base, base_source, author)
        except widget_author.AuthorError as exc:
            outcome = {'error': f'{exc} Nothing was changed. Try again.'}
        except Exception as exc:     # the provider's CLI failed; its message is the most useful thing to show
            outcome = {'error': f'{job.agent} could not finish. Nothing was changed.', 'detail': str(exc)[:300]}
        finally:
            watchdog.cancel()
        with self._lock:
            if self._draft_job is not job:
                return      # stopped or timed out, and already reported
            self._draft_job = None
            if 'bundle' in outcome:
                self._draft_replace(outcome['bundle'], outcome['source_py'], job.agent, trusted=True)
                self._draft_apply_trial(outcome['trial'])
                self._draft_say('assistant', outcome['summary'], job.agent)
            elif 'cannot' in outcome:
                self._draft_say('assistant', outcome['cannot'], job.agent)
            else:
                self._draft_say('error', outcome['error'], detail=outcome.get('detail', ''))
        self._publish_soon()

    def _draft_step(self, taken: list[Any], given: list[Any]) -> bool:
        self.cancel_studio_draft(quiet=True)
        with self._lock:
            if not taken or self._draft_bundle is None:
                return False
            given.append(self._draft_version())
            self._draft_put(taken.pop())
        self._draft_refresh_live()
        self.publish_state()
        return True

    def draft_undo(self) -> bool:
        return self._draft_step(self._draft_undo, self._draft_redo)

    def draft_redo(self) -> bool:
        return self._draft_step(self._draft_redo, self._draft_undo)

    # ------------------------------------------------------------------
    # Studio, Quick Peek, Scenes & Provenance Serialization
    # ------------------------------------------------------------------

    def show_studio(self, mode: str = 'browse', edit_widget_id: str = '') -> None:
        if self.is_locked():
            return
        with self._lock:
            self._studio_open = True
            self._studio_mode = mode if mode in ('browse', 'create', 'installed') else 'browse'
            pw = self._placed.get(edit_widget_id) if edit_widget_id else None
        if pw is not None:
            self.cancel_studio_draft(quiet=True)
            with self._lock:
                # The owner placed it, so the preview may show what the card shows.
                self._draft_clear()
                self._draft_put((deepcopy(pw.bundle), pw.source_py, 'On your desktop', pw.size, True))
                self._draft_editing_id = edit_widget_id
                self._draft_settings = dict(pw.settings)
                self._draft_data, self._draft_state = pw.last_good_data, dict(pw.state)
                self._draft_say('note', f"Editing {pw.bundle.get('name') or 'this widget'}. Describe a change, "
                                        'then choose Update Widget.')
                self._studio_mode = 'create'
        self._ensure_host_process()
        self.publish_state(raise_studio=True)

    def show_browser(self) -> None:
        self.show_studio(mode='browse')

    def toggle_quick_peek(self) -> None:
        if self.is_locked():
            return
        with self._lock:
            active = [w for w in self._placed.values() if not w.retired and not w.parked_display]
            if not active:
                self._quick_peek = False
                self._studio_open = True
                self._studio_mode = 'installed' if any(w.parked_display for w in self._placed.values()) else 'browse'
                self._ensure_host_process()
                self.publish_state(raise_studio=True)
                return
            self._quick_peek = not self._quick_peek
        if self._quick_peek and not self._desktop_enabled:
            self._refresh_all_visible(reason='quick_peek')
        else:
            self.compute_occlusion()
        self._schedule_next_minute_tick()
        self._ensure_host_process()
        self.publish_state()

    def set_desktop_enabled(self, enabled: bool) -> dict[str, Any]:
        if self.is_locked() or not isinstance(enabled, bool):
            return {'ok': False, 'error': 'Changing desktop visibility requires an unlocked session and a boolean value.'}
        with self._lock:
            if self._desktop_enabled == enabled:
                return {'ok': True}
            if self.personal:
                try:
                    _atomic_write_private(self.widgets_dir / 'widgets-state.json',
                                          json.dumps({'desktop_enabled': enabled}).encode('utf-8'))
                except OSError as exc:
                    return {'ok': False, 'error': str(exc)}
            self._desktop_enabled = enabled
        if enabled:
            self._refresh_all_visible(reason='desktop_enabled')
        self._schedule_next_minute_tick()
        self.publish_state()
        return {'ok': True}

    def set_active_scene(self, scene_name: str) -> None:
        with self._lock:
            self._active_scene = (scene_name or '').strip()
        self.compute_occlusion()
        self._refresh_all_visible(reason='scene_switch')
        self._schedule_next_minute_tick()
        self.publish_state()

    def provenance_summary(self, bundle: dict[str, Any], w: PlacedWidget | None = None) -> dict[str, Any]:
        src_cfg = bundle.get('source') or {'type': 'none'}
        src_t = str(src_cfg.get('type') or ('python' if src_cfg.get('file') else 'none'))
        grants = bundle.get('grants') if isinstance(bundle.get('grants'), dict) else {}
        hosts = list(grants.get('hosts') or src_cfg.get('hosts') or [])
        paths = list(grants.get('paths') or [])

        reads_map = {
            'none': 'Reads local widget state only.',
            'clock': 'Reads system clock.',
            'world_clock': 'Computes solar daylight locally from city timezone.',
            'calendar.next': 'Reads your upcoming Calendar events, including online accounts.',
            'calendar.month': 'Reads this month\'s Calendar events locally.',
            'files.folder': f"Reads folder {paths[0] if paths else 'in your account'}.",
            'files.photos': 'Reads image files in your chosen Photos folder locally.',
            'contact.card': 'Reads selected Contact card.',
            'sky.daylight': 'Reads pinned contact details and estimates daylight for the selected city.',
            'activities.live': 'Reads active desktop Live Activities.',
            'bookmark.work': 'Reads saved window layout snapshot.',
            'habit.checkin': 'Stores daily check-ins privately on this device.',
            'focus.timer': 'Tracks a local focus countdown timer.',
            'time.progress': 'Computes day and year progress from the system clock.',
            'power.devices': 'Reads battery levels on this computer and paired devices.',
            'system.disk': 'Reads local volume free space.',
            'system.telemetry': 'Reads CPU, memory and battery levels on this computer.',
            'media.mpris': 'Reads playback state and local album artwork.',
            'continuity.peer': 'Reads your paired phone status and recent received files.',
            'python': 'Runs one-shot Bubblewrap Python 3 sandbox.',
            widget_weather.SOURCE: 'Reads the forecast for the place you set. Weather data by Open-Meteo.com.',
            **widget_producers.READS,
            **PLUGIN_REGISTRY.reads_map(),
        }
        wake_map = {
            'none': 'Wakes only on your click.',
            'clock': 'Wakes once per minute while visible.',
            'world_clock': 'Wakes once per minute while visible.',
            'sky.daylight': 'Wakes once per minute while visible.',
            'calendar.next': 'Wakes when calendar events change.',
            'calendar.month': 'Wakes on day change or calendar updates.',
            'files.folder': 'Wakes on folder file changes (inotify).',
            'files.photos': 'Wakes on folder changes or slideshow step.',
            'contact.card': 'Wakes on interaction or drop.',
            'activities.live': 'Wakes on Live Activity transitions.',
            'bookmark.work': 'Wakes only on Capture or Resume.',
            'habit.checkin': 'Wakes only when you tap.',
            'focus.timer': 'Ticks once per minute while running and visible.',
            'time.progress': 'Wakes once per minute while visible.',
            'power.devices': 'Wakes once per minute while visible.',
            'system.disk': 'Wakes when revealed.',
            'system.telemetry': 'Wakes once per minute while visible.',
            'media.mpris': 'Wakes when the player, track or playback state changes.',
            'continuity.peer': 'Wakes on paired device updates.',
            'python': 'Wakes on refresh while visible; 0 wakeups when covered.',
            **widget_producers.WAKES,
            **PLUGIN_REGISTRY.wakes_map(),
        }
        every = self._refresh_interval(bundle)
        if every:
            span = f'{every // 3600} h' if every % 3600 == 0 else f'{max(1, every // 60)} min'
            wake_map[src_t] = f'Wakes every {span} while visible; never while covered.'
        if w is not None:
            pol = self.effective_refresh_policy(w)
        else:
            raw_pol = PLUGIN_REGISTRY.refresh_policy(src_t, _effective_settings(bundle, {}), {})
            if isinstance(raw_pol, dict) and raw_pol.get('mode') in REFRESH_MODES:
                pol = dict(raw_pol)
            elif isinstance(bundle.get('refresh'), dict) and bundle['refresh'].get('mode') in REFRESH_MODES:
                pol = dict(bundle['refresh'])
            elif every:
                pol = {'mode': 'polled', 'interval_seconds': every}
            else:
                pol = {'mode': 'event'}
        pol_summary = refresh_policy_summary(pol)
        net_line = f"Contacts HTTPS: {', '.join(hosts)}." if hosts else 'Contacts nobody (offline).'
        sends = (['My place'] if uses_place(bundle) else []) + [
            f"your {str(spec.get('label') or 'key').strip()}" for spec in secret_settings(bundle).values()]
        if hosts and sends:
            net_line = f"Contacts HTTPS: {', '.join(hosts)}, sending {' and '.join(sends)}."
        elif sends:
            net_line = 'Uses My place on this computer. Contacts nobody.'
        updated_line = 'Draft preview'
        if w is not None:
            if w.last_updated_ts > 0:
                updated_line = f'Updated {_relative_age(w.last_updated_ts)}'
            else:
                updated_line = 'Waiting for first sample'
            if w.last_fetch_offline:
                updated_line += ' · Offline'

        chips = []
        if src_t in PRIVATE_LOCAL_SOURCES:
            chips.append(src_t.split('.')[0].title())
        if hosts:
            chips.append('HTTPS: ' + hosts[0])
        else:
            chips.append('Offline')
        if src_t == 'python':
            chips.append('Sandboxed Python')
        else:
            chips.append('Zero-Process')
        if pol_summary:
            chips.append(pol_summary)

        return {
            'reads': ('Reads pinned contact details.' if src_t == 'contact.card' and src_cfg.get('pinned')
                      else reads_map.get(src_t, 'Reads local widget data.')),
            'network': net_line,
            'wakes': wake_map.get(src_t, 'Zero wakeups while covered.'),
            'refresh': pol_summary,
            'updated': updated_line,
            'chips': chips,
            'error': w.last_error if w is not None else '',
        }

    def _draft_facts(self, bundle: dict[str, Any], live: bool) -> list[str]:
        """What a person should know before adding the draft, in plain words."""
        origin = self.provenance_summary(bundle, None)
        hosts = self._declared_hosts(bundle)
        kind = self._source_type(bundle)
        facts = []
        if hosts:
            facts.append(f"Gets its data from {' and '.join(hosts)}.")
        elif kind == 'python':
            facts.append('Works out what it shows on this computer. It contacts nobody.')
        else:
            facts.append(f"{origin['reads']} It contacts nobody.")
        if kind == widget_weather.SOURCE:
            facts.append('Weather data by Open-Meteo.com.')
            here = my_place.read_place()
            if here and not str(_effective_settings(bundle, self._draft_settings).get('location') or '').strip():
                facts.append(f"Shows My place, {here['name']}, because no other place is set.")
        if uses_place(bundle):
            here = my_place.read_place()
            if not here:
                facts.append(f'Needs My place. Set it in {my_place.SETTINGS_PATH}.')
            elif hosts:
                facts.append(f"Sends My place, {here['name']}, to {' and '.join(hosts)}. "
                             'It is a town, to about a kilometre, never an address.')
            else:
                facts.append(f"Uses My place, {here['name']}, on this computer. It is not sent anywhere.")
        saved = self._secret_flags(bundle, self._draft_editing_id, self._draft_secrets)
        for key, spec in secret_settings(bundle).items():
            what = str(spec.get('label') or 'key').strip()
            facts.append(f'Sends your {what} to {_secret_host(bundle, key)} and nowhere else. '
                         'It is kept with your saved passwords, not in the widget.')
            if not saved.get(key):
                facts.append(f'Add your {what} under Settings to see real data.')
        if kind == 'python':
            facts.append('Runs a small script in a sandbox that cannot see your files.')
        every = self._refresh_interval(bundle)
        if every:
            span = (f'{every // 3600} hours' if every % 7200 == 0 else 'hour' if every == 3600
                    else f'{max(1, every // 60)} minutes')
            facts.append(f'Checks again every {span} while you can see it.')
        if self._draft_notice == 'offline':
            facts.append('Could not reach its data just now, so this preview shows example values.')
        elif not live and (kind == 'python' or kind in NETWORK_SOURCES) and not self._draft_loading:
            facts.append('This preview shows example values.')
        return facts

    @staticmethod
    def _setting_hints(bundle: dict[str, Any]) -> dict[str, str]:
        """Grey text for an empty field on the back: what happens, or what to type, while it is empty."""
        hints = {key: str(spec.get('help') or 'Paste your key')[:60] for key, spec in secret_settings(bundle).items()}
        if WidgetBroker._source_type(bundle) == widget_weather.SOURCE:
            here = my_place.read_place()
            hints['location'] = f"My place · {here['name']}" if here else 'Town or city'
        return hints

    def on_place_changed(self) -> None:
        """My place was set, changed or removed in System Settings: widgets that use it read again."""
        with self._lock:
            for w in self._placed.values():
                if uses_place(w.bundle) or self._source_type(w.bundle) == widget_weather.SOURCE:
                    w.last_attempt_ts = 0.0
                    w.state.pop('place', None)
                    self._refresh_widget(w, reason='action', sync_python=True)
            self._save_persisted()
            if self._draft_bundle is not None:
                self._draft_live_reset()
        self._draft_refresh_live()
        self.publish_state()

    def _draft_snapshot(self) -> dict[str, Any]:
        author = self._author() if self._studio_open else None
        job = self._draft_job
        payload: dict[str, Any] = {
            'empty': self._draft_bundle is None,
            'working': job is not None,
            'phase': job.phase if job else '',
            'working_agent': job.agent if job else '',
            'agent': self._author_label(author) if author else '',
            'ideas': draft_ideas(author is not None) if self._draft_bundle is None else [],
            'messages': list(self._draft_messages),
            'editing_id': self._draft_editing_id,
            'can_undo': bool(self._draft_undo) and self._draft_bundle is not None,
            'can_redo': bool(self._draft_redo) and self._draft_bundle is not None,
        }
        bundle = self._draft_bundle
        if bundle is None:
            return payload
        data = self._draft_data
        notice = '' if self._draft_notice == 'offline' else self._draft_notice
        live = data is not None
        if data is None and not notice:
            data = bundle.get('sample')
        solved = solve_widget_layout(bundle, self._draft_size, data, settings=self._draft_settings,
                                     state=self._draft_state, notice='' if data is not None else notice)
        payload.update({
            'name': str(bundle.get('name') or 'Custom Widget'),
            'description': str(bundle.get('description') or ''),
            'size': self._draft_size,
            'sizes': list(bundle.get('sizes') or ['small', 'wide']),
            'width': solved['width'],
            'height': solved['height'],
            'flipped': self._draft_flipped,
            'tree': solved['tree'],
            'provenance': self.provenance_summary(bundle, None),
            'settings_schema': bundle.get('settings') or {},
            'settings_values': {**_effective_settings(bundle, self._draft_settings),
                                **self._secret_flags(bundle, self._draft_editing_id, self._draft_secrets)},
            'settings_hints': self._setting_hints(bundle),
            'validation': {
                'valid': bool(self._draft_validation.get('valid')),
                'cell_count': int(self._draft_validation.get('cell_count', 16)),
                'elapsed_ms': self._draft_validation.get('elapsed_ms', 0.0),
                'errors': self._draft_validation.get('errors', []),
            },
            'stamp': self._draft_provider_stamp,
            'has_python': bool(self._draft_source_py),
            'live': live,
            'loading': self._draft_loading,
            'facts': self._draft_facts(bundle, live),
            'code': {'manifest': json.dumps(bundle, indent=2, ensure_ascii=False),
                     'source': self._draft_source_py or ''},
        })
        return payload

    @staticmethod
    def _shows_sample(w: PlacedWidget, src_type: Any, locked: bool) -> bool:
        """Sample data belongs to previews. Once a live source has answered or failed, no data means empty."""
        if src_type in ('media.mpris', 'continuity.peer') or src_type in NETWORK_SOURCES:
            return False
        return src_type == 'none' or not (w.last_updated_ts or w.last_attempt_ts or w.last_error or locked)

    def set_presentation_hidden(self, hidden):
        with self._lock:
            if hidden == self._presentation_hidden:
                return
            self._presentation_hidden = hidden
        self.publish_state()

    def _catalog_preview_data(self, item: dict[str, Any], state: dict[str, Any]) -> dict[str, Any]:
        bundle = item['bundle']
        src_t = self._source_type(bundle)
        eff_settings = _effective_settings(bundle, {})
        if src_t == 'clock':
            now_local = datetime.now().astimezone()
            sample = dict(bundle.get('sample') or {})
            sample.update({
                'clock': clock_format.format_time(now_local, mode=_time_mode(eff_settings.get('time_format'))),
                'day_date': clock_format.format_date(now_local, weekday=True),
                'hour': now_local.hour,
                'minute': now_local.minute,
            })
            return sample
        if src_t == 'world_clock':
            raw_cities = str(eff_settings.get('cities') or '').strip()
            if raw_cities:
                city_list = [c.strip() for c in raw_cities.split(',') if c.strip()][:4]
                return {'cities_rows': [
                    {'title': s['city'], 'detail': s['clock'], 'icon': s['symbol']}
                    for c_name in city_list
                    if (s := compute_solar_sky(c_name, time_format=eff_settings.get('time_format')))
                ]}
            city = str(eff_settings.get('city') or 'Tokyo')
            return compute_solar_sky(city, time_format=eff_settings.get('time_format'))
        if src_t == 'time.progress':
            return self._resolve_time_progress()
        if src_t in self._plugin_registry.source_types() and not _widget_is_private(bundle) and not self._declared_hosts(bundle):
            handled, res = self._plugin_registry.resolve_source(src_t, self, eff_settings, state)
            if handled and isinstance(res, dict):
                return res
        return dict(bundle.get('sample') or {})

    def _lock_screen_path(self) -> Path:
        return self.runtime_dir / LOCK_WIDGETS_FILENAME

    def snapshot_for_lock_screen(self) -> dict[str, Any]:
        """Read-only 'At a Glance' cards for Lock Screen Only / Both, strictly excluding private widgets."""
        with self._lock:
            cards: list[dict[str, Any]] = []
            for w in self._placed.values():
                if w.retired or w.kind != 'widget' or self._is_private_widget(w):
                    continue
                if w.visibility not in ('lock_screen', 'both'):
                    continue
                src_t = self._source_type(w.bundle)
                data_for_render = w.last_good_data
                if data_for_render is None and self._shows_sample(w, src_t, False):
                    data_for_render = w.bundle.get('sample')
                solved = solve_widget_layout(
                    w.bundle, w.size, data_for_render, settings=w.settings, state=w.state,
                )
                cards.append({
                    'widget_id': w.widget_id,
                    'name': str(w.bundle.get('name') or 'Widget'),
                    'size': w.size,
                    'size_label': SIZE_LABELS.get(w.size, w.size),
                    'width': solved['width'],
                    'height': solved['height'],
                    'visibility': w.visibility,
                    'tree': solved['tree'],
                    'updated_ts': w.last_updated_ts,
                })
            return {'op': 'lock_screen_widgets', 'widgets': cards}

    def _write_lock_screen_snapshot(self) -> None:
        try:
            self.runtime_dir.mkdir(parents=True, exist_ok=True)
            payload = self.snapshot_for_lock_screen()
            _atomic_write_private(
                self._lock_screen_path(),
                json.dumps(payload, ensure_ascii=False).encode('utf-8'),
            )
        except OSError:
            pass

    def _clear_lock_screen_snapshot(self) -> None:
        try:
            self._lock_screen_path().unlink(missing_ok=True)
        except OSError:
            pass

    def _build_catalog_payload_locked(self) -> list[dict[str, Any]]:
        reg_sig = (id(self._plugin_registry), self._plugin_registry.revision)
        if self._catalog_registry_sig != reg_sig:
            self._catalog_preview_cache.clear()
            self._catalog_registry_sig = reg_sig
        now_local = datetime.now().astimezone()
        time_key = (
            now_local.year, now_local.month, now_local.day,
            now_local.hour, now_local.minute,
            str(now_local.tzinfo), now_local.utcoffset(),
            clock_format.effective_clock_format(),
            clock_format.first_weekday(),
        )
        catalog_payload: list[dict[str, Any]] = []
        seen_tids: set[str] = set()
        for item in builtin_catalog():
            bnd = item['bundle']
            tid = item['template_id']
            seen_tids.add(tid)
            sizes_list = [s for s in (bnd.get('sizes') or ['small', 'medium']) if s in SIZE_DIMENSIONS]
            if not sizes_list:
                sizes_list = ['small']
            pref_sz = str(bnd.get('preferred_size') or '')
            if pref_sz not in sizes_list:
                pref_sz = 'medium' if 'medium' in sizes_list else sizes_list[0]
            pstate = self._catalog_preview_state.get(tid, {})
            state_key = json.dumps(pstate, sort_keys=True, default=str) if pstate else ''
            cache_key = (
                reg_sig, tid, time_key, state_key, item['category'],
                bnd.get('name', ''), bnd.get('description', ''), bnd.get('version', ''),
                tuple(sizes_list), pref_sz,
            )
            cached = self._catalog_preview_cache.get(tid)
            if cached is not None and cached[0] == cache_key:
                catalog_payload.append(cached[1])
                continue
            pdata = self._catalog_preview_data(item, pstate)
            previews: dict[str, dict[str, Any]] = {}
            for sz in sizes_list:
                psolved = solve_widget_layout(bnd, sz, pdata, settings={}, state=pstate)
                previews[sz] = {
                    'width': psolved['width'],
                    'height': psolved['height'],
                    'tree': psolved['tree'],
                }
            src_t = self._source_type(bnd)
            raw_pol = self._plugin_registry.refresh_policy(src_t, _effective_settings(bnd, {}), pstate)
            if not isinstance(raw_pol, dict) or raw_pol.get('mode') not in REFRESH_MODES:
                raw_pol = item.get('refresh') if isinstance(item.get('refresh'), dict) else {'mode': 'event'}
            entry = {
                'template_id': tid,
                'category': item['category'],
                'category_label': item['category_label'],
                'keywords': item['keywords'],
                'name': bnd['name'],
                'description': bnd.get('description', ''),
                'prompt_card': item['prompt_card'],
                'sizes': sizes_list,
                'preferred_size': pref_sz,
                'visibility': item['visibility'],
                'allowed_visibilities': item['allowed_visibilities'],
                'refresh_summary': refresh_policy_summary(raw_pol),
                'previews': previews,
            }
            self._catalog_preview_cache[tid] = (cache_key, entry)
            catalog_payload.append(entry)
        for stale in list(self._catalog_preview_cache):
            if stale not in seen_tids:
                self._catalog_preview_cache.pop(stale, None)
        return catalog_payload

    def snapshot_for_ui(self, *, raise_studio: bool = False, include_catalog: bool | None = None) -> dict[str, Any]:
        with self._lock:
            locked = self.is_locked()
            scheme = 'light'
            accent = DEFAULT_ACCENT
            tint = False
            if self.desktop is not None and getattr(self.desktop, 'settings', None) is not None:
                app = self.desktop.settings.appearance
                scheme = app.effective_scheme()
                accent = getattr(app, 'accent', None) or getattr(app, 'accent_hex', None) or DEFAULT_ACCENT
                tint = bool(getattr(app, 'tinted', getattr(app, 'tint', False)))

            widgets_payload = []
            labels = {out['name']: out['label'] for out in self._outputs}
            for w in self._placed.values():
                if w.retired:
                    continue
                px, py = self._drag_preview_positions.get(w.widget_id, (w.x, w.y))
                if w.kind in ('app', 'group'):
                    visible_now = self._widgets_shown() and self._matches_context(w) and not (locked and False)
                    entry: dict[str, Any] = {
                        'widget_id': w.widget_id,
                        'kind': w.kind,
                        'name': w.group_name if w.kind == 'group' else self._app_display_title(w.desktop_id),
                        'size': 'icon',
                        'sizes': ['icon'],
                        'width': 72,
                        'height': 72,
                        'x': px,
                        'y': py,
                        'output': w.output,
                        'display_id': w.display_id,
                        'display_label': '' if w.parked_display else labels.get(w.output, ''),
                        'workspace': w.workspace,
                        'parked': w.parked_display,
                        'visible': visible_now,
                        'occluded': w.occluded,
                        'flipped': False,
                        'completed': False,
                        'scene': w.scene,
                        'moment': w.moment,
                        'is_merge_target': (w.widget_id == self._drag_merge_target_id),
                    }
                    if w.kind == 'app':
                        entry['desktop_id'] = w.desktop_id
                        entry['app_title'] = self._app_display_title(w.desktop_id)
                        entry['app_icon'] = self._app_icon_b64(w.desktop_id)
                    else:
                        entry['group_name'] = w.group_name
                        entry['group_apps'] = list(w.group_apps)
                        entry['group_items'] = [
                            {
                                'desktop_id': did,
                                'title': self._app_display_title(did),
                                'icon': self._app_icon_b64(did),
                            }
                            for did in w.group_apps
                        ]
                    widgets_payload.append(entry)
                    continue
                src_type = (w.bundle.get('source') or {}).get('type')
                personal = self._is_private_widget(w)
                visible_now = (self._widgets_shown() and self._matches_context(w)
                               and w.visibility != 'lock_screen'
                               and not (locked and personal)
                               and not (self._presentation_hidden and
                                        (personal or src_type in NETWORK_SOURCES   # a forecast names the owner's town
                                         or src_type in ('habit.checkin', 'activities.live', 'media.mpris', 'python'))))
                data_for_render = w.last_good_data
                notice = w.notice
                if locked and src_type == 'continuity.peer':
                    data_for_render = None
                elif data_for_render is None and not notice:
                    if self._reaches_network(w.bundle) and not w.last_attempt_ts:
                        notice = 'Loading…'  # never sample readings passed off as live ones
                    elif self._shows_sample(w, src_type, locked):
                        data_for_render = w.bundle.get('sample')
                solved = solve_widget_layout(
                    w.bundle,
                    w.size,
                    data_for_render,
                    settings=w.settings,
                    state=w.state,
                    notice='' if data_for_render is not None else notice,
                )
                widgets_payload.append({
                    'widget_id': w.widget_id,
                    'kind': 'widget',
                    'name': str(w.bundle.get('name') or 'Widget'),
                    'size': w.size,
                    'size_label': SIZE_LABELS.get(w.size, w.size),
                    'sizes': list(w.bundle.get('sizes') or ['small']),
                    'width': solved['width'],
                    'height': solved['height'],
                    'x': px,
                    'y': py,
                    'output': w.output,
                    'display_id': w.display_id,
                    'display_label': '' if w.parked_display else labels.get(w.output, ''),
                    'workspace': w.workspace,
                    'parked': w.parked_display,
                    'visible': visible_now,
                    'occluded': w.occluded,
                    'flipped': w.flipped,
                    'completed': w.completed,
                    'scene': w.scene or str(w.bundle.get('scene') or ''),
                    'moment': w.moment or str(w.bundle.get('moment') or 'always'),
                    'visibility': w.visibility,
                    'visibility_label': VISIBILITY_LABELS.get(w.visibility, 'Desktop Only'),
                    'allowed_visibilities': self._allowed_visibilities_for(w.bundle),
                    'private': personal,
                    'refresh_summary': refresh_policy_summary(self.effective_refresh_policy(w)),
                    'tree': solved['tree'],
                    'provenance': self.provenance_summary(w.bundle, w),
                    'settings_schema': w.bundle.get('settings') or {},
                    'settings_values': {**_effective_settings(w.bundle, w.settings),
                                        **self._secret_flags(w.bundle, w.widget_id)},
                    'settings_hints': self._setting_hints(w.bundle),
                    'is_merge_target': False,
                })

            draft_payload = self._draft_snapshot()
            want_catalog = True if include_catalog is None else bool(include_catalog)
            catalog_payload = self._build_catalog_payload_locked() if want_catalog else []

            return {
                'op': 'state',
                'hide_personal': self._presentation_hidden,
                'locked': locked,
                'scheme': scheme,
                'accent': accent,
                'tint': tint,
                'active_scene': self._active_scene,
                'desktop_enabled': self._desktop_enabled,
                'placed_count': len(self._placed),
                'quick_peek': self._quick_peek and not locked,
                'wallpaper_drop_active': self._wallpaper_drop_active and not locked,
                'wallpaper_drop_paths': list(self._wallpaper_drop_paths) if not locked else [],
                'studio_open': self._studio_open and not locked,
                'studio_mode': self._studio_mode,
                'raise_studio': raise_studio,
                'size_labels': dict(SIZE_LABELS),
                'visibility_labels': dict(VISIBILITY_LABELS),
                'categories': [{'id': cid, 'label': clbl} for cid, clbl in CATEGORIES],
                'catalog': catalog_payload,
                'lock_screen_widgets': self.snapshot_for_lock_screen()['widgets'],
                'outputs': self.list_active_outputs(),
                'placement_output': self._preferred_placement_output(),
                'workspaces': self._workspace_list(),
                'active_workspace': self._active_workspace_index(),
                'expanded_group_id': '' if locked else self._expanded_group_id,
                'drag_active': bool(self._drag_item_id and not self._drag_external_key),
                'drag_output': self._drag_output,
                'drag_dock_target': self._drag_dock_target,
                'widgets': widgets_payload,
                'draft': draft_payload,
                'can_undo_remove': len(self._removed_undo) > 0,
                'commit_serial': self._surface_commit_serial,
            }

    # ------------------------------------------------------------------
    # UNIX Domain Socket Bridge (`$XDG_RUNTIME_DIR/lumen-widgets.sock`)
    # ------------------------------------------------------------------

    def _start_socket_server(self) -> None:
        self.runtime_dir.mkdir(parents=True, exist_ok=True)
        try:
            self.socket_path.unlink(missing_ok=True)
        except OSError:
            pass
        srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        srv.bind(str(self.socket_path))
        os.chmod(self.socket_path, 0o600)
        srv.listen(8)
        srv.settimeout(0.25)
        self._server_sock = srv
        t = threading.Thread(target=self._accept_loop, name='lumen-widgets-sock', daemon=True)
        self._accept_thread = t
        t.start()

    def _verify_same_uid(self, conn: socket.socket) -> bool:
        try:
            creds = conn.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, struct.calcsize('3i'))
            _, uid, _ = struct.unpack('3i', creds)
            return uid == os.getuid()
        except OSError:
            return False

    def _accept_loop(self) -> None:
        while not self._stopping and not self._stop_event.is_set():
            srv = self._server_sock
            if srv is None:
                break
            try:
                conn, _ = srv.accept()
            except socket.timeout:
                continue
            except OSError:
                break
            if self._stopping or self._stop_event.is_set():
                try:
                    conn.close()
                except OSError:
                    pass
                break
            if not self._verify_same_uid(conn):
                conn.close()
                continue
            # Snapshots go out from the shell's main loop. A card process that hangs is let
            # go of after a second, and connects again when it recovers.
            conn.setsockopt(socket.SOL_SOCKET, socket.SO_SNDTIMEO, struct.pack('ll', 1, 0))
            with self._lock:
                self._clients.append(conn)
                want_cat = self._studio_open and not self.is_locked() and self._studio_mode == 'browse'
                init_snap = self.snapshot_for_ui(include_catalog=want_cat)
                # Said once, on connecting: in the widgets themselves it would make every refresh look like a change.
                init_snap['wakeups'] = sum(w.wakeup_count for w in self._placed.values())
            self._send_to_client(conn, init_snap)
            threading.Thread(target=self._client_reader, args=(conn,), daemon=True).start()

    def _client_reader(self, conn: socket.socket) -> None:
        buf = b''
        try:
            while not self._stopping:
                chunk = conn.recv(65536)
                if not chunk:
                    break
                buf += chunk
                while b'\n' in buf:
                    line, buf = buf.split(b'\n', 1)
                    if not line.strip():
                        continue
                    try:
                        msg = json.loads(line.decode('utf-8'))
                    except ValueError:
                        continue
                    if isinstance(msg, dict):
                        if self.desktop is not None and GLib is not None:
                            GLib.idle_add(self._dispatch_client_op, conn, msg)
                        else:
                            self._dispatch_client_op(conn, msg)
        except OSError:
            pass
        finally:
            with self._lock:
                if conn in self._clients:
                    self._clients.remove(conn)
            try:
                conn.close()
            except OSError:
                pass

    def _dispatch_client_op(self, conn: socket.socket, msg: dict[str, Any]) -> bool:
        result = self._handle_client_op(msg)
        if result is not None:
            self._send_to_client(conn, {'op': 'result', 'request_op': msg['op'], **result})
        return False

    def _handle_client_op(self, msg: dict[str, Any]) -> dict[str, Any] | None:
        op = str(msg.get('op') or '')
        if self.is_locked() and op not in ('hello', 'outputs_changed'):
            return None

        if op in ('hello', 'outputs_changed'):
            self._note_host_outputs(msg.get('outputs'))
            self.publish_state()
        elif op == 'widget_export':
            return self.export_widget_bundle(str(msg.get('widget_id') or ''), str(msg.get('dest_path') or ''))
        elif op == 'widget_import_preview':
            return self.import_widget_preview(str(msg.get('path') or ''), raise_studio=bool(msg.get('raise_studio', True)))
        elif op == 'pin_object':
            return self.pin_structured_object(msg)
        elif op == 'set_desktop_enabled':
            enabled = msg.get('enabled')
            if not isinstance(enabled, bool):
                return {'ok': False, 'error': 'enabled must be a boolean.'}
            return self.set_desktop_enabled(enabled)
        elif op == 'background_drain':
            self._drain_trigger_files()
        elif op == 'wallpaper_drop_wake':
            self._set_wallpaper_drop(bool(msg.get('active')), msg.get('paths'))
            return {'ok': True}
        elif op == 'studio_close':
            with self._lock:
                self._studio_open = False
            self.publish_state()
            self._retire_host_if_idle()
        elif op == 'studio_mode':
            with self._lock:
                m = str(msg.get('mode') or 'browse')
                if m in ('browse', 'create', 'installed'):
                    self._studio_mode = m
            self.publish_state()
        elif op == 'peek_close':
            with self._lock:
                self._quick_peek = False
            self.compute_occlusion()
            self._schedule_next_minute_tick()
            self.publish_state()
            self._retire_host_if_idle()
        elif op == 'peek_toggle':
            self.toggle_quick_peek()
        elif op == 'studio_open':
            self.show_studio(
                mode=str(msg.get('mode') or 'browse'),
                edit_widget_id=str(msg.get('widget_id') or ''),
            )
        elif op == 'place_template':
            tid = str(msg.get('template_id') or '')
            item = next((c for c in builtin_catalog() if c['template_id'] == tid), None)
            if item is not None:
                if bool(msg.get('customize_first')):
                    self.load_into_studio_draft(
                        item['bundle'], item.get('source_py'), stamp='Ready-made', trusted=True,
                        note=f"Started from {item['bundle']['name']}. Describe a change, or add it as it is.")
                else:
                    req_sz = str(msg.get('size') or '').strip() or None
                    self.install_widget(
                        item['bundle'],
                        source_py=item.get('source_py'),
                        size=req_sz,
                        output=str(msg.get('output') or ''),
                    )
        elif op == 'draft_prompt':
            self.start_studio_draft(str(msg.get('prompt') or ''),
                                    refine=None if msg.get('refine') is None else bool(msg['refine']))
        elif op == 'draft_cancel':
            self.cancel_studio_draft()
        elif op == 'draft_reset':
            self.reset_studio_draft()
        elif op == 'draft_size':
            sz = str(msg.get('size') or 'wide')
            with self._lock:
                if sz in SIZE_DIMENSIONS and self._draft_bundle is not None:
                    self._draft_size = sz
                    if sz not in (self._draft_bundle.get('sizes') or []):
                        self._draft_bundle.setdefault('sizes', []).append(sz)
            self.publish_state()
        elif op == 'draft_flip':
            with self._lock:
                self._draft_flipped = not self._draft_flipped
            self.publish_state()
        elif op == 'draft_setting':
            skey = str(msg.get('key') or '')
            sval = msg.get('value')
            with self._lock:
                draft = self._draft_bundle or {}
                if skey in secret_settings(draft):
                    # A key never joins the draft's files. It waits here, bound to its host, until the widget is added.
                    if not str(sval or '').strip():
                        return None     # leaving the field empty keeps the key already entered
                    try:
                        self._draft_secrets[skey] = (widget_secrets.clean(sval), _secret_host(draft, skey))
                    except widget_secrets.SecretError as exc:
                        self._draft_say('error', str(exc))
                    self._draft_live_reset()
                elif skey and isinstance((draft.get('settings') or {}).get(skey), dict):
                    draft['settings'][skey]['default'] = sval
                    if skey in self._draft_settings:
                        self._draft_settings[skey] = sval
                    if isinstance(draft.get('sample'), dict) and skey in draft['sample']:
                        draft['sample'][skey] = sval
                    self._draft_validation = validate_widget_bundle(draft, source_code=self._draft_source_py)
                    self._draft_live_reset()
            self._draft_refresh_live()
            self.publish_state()
        elif op == 'draft_undo':
            self.draft_undo()
        elif op == 'draft_redo':
            self.draft_redo()
        elif op == 'draft_commit':
            with self._lock:
                if self._draft_bundle is None or self._draft_job is not None or self._draft_adding:
                    return {'ok': False, 'error': 'There is no finished draft to add.'}
                bnd = deepcopy(self._draft_bundle)
                src = self._draft_source_py
                edit_id = self._draft_editing_id
                sz = self._draft_size
                typed = {key: pair for key, pair in self._draft_secrets.items()
                         if key in secret_settings(bnd) and pair[1] == _secret_host(bnd, key)}
            output = str(msg.get('output') or '')
            wid = edit_id or f'w-{uuid.uuid4().hex[:8]}'

            def work() -> None:
                for key, (value, host) in typed.items():
                    self._store_secret(wid, bnd, key, value, host)

            def add(error: str) -> dict[str, Any]:
                with self._lock:
                    self._draft_adding = False
                    if error:
                        self._draft_say('error', error)
                if error:
                    self.publish_state()
                    return {'ok': False, 'error': error}
                res = self.install_widget(bnd, source_py=src, widget_id=wid, size=sz,
                                          output='' if edit_id else output)
                if not res.get('ok') and typed and not edit_id:
                    self._with_keyring(lambda: self.secrets.drop(wid), lambda problem: {'ok': not problem})
                if res.get('ok'):
                    if edit_id and output:  # An edit keeps its cell unless it changes displays.
                        self.set_widget_output(edit_id, output)
                    with self._lock:
                        self._draft_clear()     # the next visit to Create starts fresh
                        self._studio_mode = 'installed'
                    self.publish_state()
                return res

            if not typed:
                return add('')
            # The keys go to the keyring first, so the widget's first reading can use them.
            self._draft_adding = True
            return {'widget_id': wid, **self._with_keyring(work, add)}
        elif op == 'widget_reveal_files':
            return self.reveal_widget_files(str(msg.get('widget_id') or ''))
        elif op == 'widget_move':
            wid = str(msg.get('widget_id') or '')
            drop_ws = msg.get('workspace')
            target_zone = str(msg.get('drop_zone') or '')
            with self._lock:
                self._clear_drag_session()
                w = self._placed.get(wid)
                if w is None:
                    return None
                if target_zone == 'trash':
                    self.remove_widget(wid)
                    return {'ok': True, 'removed': wid}
                if target_zone == 'dock' and w.kind == 'app' and w.desktop_id:
                    self._pin_app_to_dock(w.desktop_id)
                    self.publish_state()
                    return {'ok': True, 'pinned': w.desktop_id}
                out = next((out for out in self._outputs if out['name'] == msg.get('output')), None)
                if w.parked_display and out is None:
                    return {'ok': False, 'error': 'That widget\'s display is disconnected.'}
                if out is not None and (w.parked_display or out['name'] != w.output):
                    w.display_id = ''
                    self._assign_output(w, out)
                if drop_ws is not None:
                    if drop_ws == 'new':
                        ws_ctrl = getattr(self.desktop, 'workspaces', None)
                        if ws_ctrl is not None and getattr(ws_ctrl, 'count', 1) < 8:
                            w.workspace = int(ws_ctrl.count)
                            ws_ctrl.create(switch=False)
                    else:
                        w.workspace = max(-1, min(7, int(drop_ws)))
                tx, ty = int(msg.get('x', w.x)), int(msg.get('y', w.y))
                plan = self.plan_home_screen_drop(
                    wid, w.kind, w.size, tx, ty, w.output, w.workspace,
                    allow_merge=(w.kind == 'app' and not target_zone),
                )
                if plan['mode'] == 'merge' and w.kind == 'app':
                    target = self._placed.get(plan['target_id'])
                    if target is not None and target is not w:
                        did = w.desktop_id
                        self._placed.pop(wid, None)
                        return self._merge_app_into_item(target, did)
                if plan['mode'] == 'place':
                    w.x, w.y = plan['pos']
                    for did, (dx, dy) in plan['displacements'].items():
                        if did in self._placed:
                            self._placed[did].x, self._placed[did].y = dx, dy
                self._save_registry()
            self.compute_occlusion()
            self.publish_state()
        elif op == 'widget_drag_move':
            wid = str(msg.get('widget_id') or '')
            out_name = str(msg.get('output') or '')
            tx, ty = int(msg.get('x', 0)), int(msg.get('y', 0))
            px, py = float(msg.get('pointer_x', tx)), float(msg.get('pointer_y', ty))
            with self._lock:
                w = self._placed.get(wid)
                if w is None:
                    return None
                self._begin_drag_session(wid)
                self._drag_output = out_name or w.output
                dock_hit = self._dock_hit_at(self._drag_output, px, py)
                self._drag_dock_target = dock_hit
                if dock_hit is not None:
                    self._drag_merge_target_id = ''
                    self._drag_preview_positions = {}
                    layers = getattr(self.desktop, 'layers', None) if self.desktop is not None else None
                    if layers is not None:
                        layers.send('dockDropHighlight', target=dock_hit['zone'], output=self._drag_output)
                else:
                    layers = getattr(self.desktop, 'layers', None) if self.desktop is not None else None
                    if layers is not None:
                        layers.send('dockDropHighlight', target='')
                    ws = self._active_workspace_index()
                    plan = self.plan_home_screen_drop(
                        wid, w.kind, w.size, tx, ty, self._drag_output, ws,
                        allow_merge=(w.kind == 'app'), base_positions=self._drag_base_positions,
                    )
                    self._drag_merge_target_id = plan['target_id'] if plan['mode'] == 'merge' else ''
                    self._drag_preview_positions = plan['displacements']
            self.publish_state()
        elif op == 'widget_drag_end':
            with self._lock:
                self._clear_drag_session()
            self.publish_state()
        elif op == 'place_app':
            return self.install_app_launcher(
                str(msg.get('desktop_id') or ''),
                x=int(msg['x']) if 'x' in msg and msg['x'] is not None else None,
                y=int(msg['y']) if 'y' in msg and msg['y'] is not None else None,
                output=str(msg.get('output') or ''),
                workspace=int(msg['workspace']) if 'workspace' in msg and msg['workspace'] is not None else None,
            )
        elif op == 'activate_item':
            return self.activate_item(str(msg.get('widget_id') or ''))
        elif op == 'launch_app':
            if self.is_locked():
                return {'ok': False, 'error': 'Session is locked.'}
            did = str(msg.get('desktop_id') or '')
            if msg.get('close_group'):
                with self._lock:
                    self._expanded_group_id = ''
                self.publish_state()
            launcher = getattr(self.desktop, 'launcher', None) if self.desktop is not None else None
            if launcher is not None and did:
                launcher.activate_app(did)
                return {'ok': True, 'launched': did}
            return {'ok': False, 'error': 'Cannot launch app.'}
        elif op == 'workspace_switch':
            if self.is_locked():
                return {'ok': False, 'error': 'Session is locked.'}
            ws_ctrl = getattr(self.desktop, 'workspaces', None) if self.desktop is not None else None
            if ws_ctrl is None:
                return {'ok': False, 'error': 'Workspaces unavailable.'}
            if 'delta' in msg:
                return {'ok': bool(ws_ctrl.switch_relative(int(msg['delta'])))}
            idx_val = msg.get('index')
            if idx_val == 'new':
                if getattr(ws_ctrl, 'count', 1) >= 8:
                    return {'ok': False, 'error': 'Maximum workspaces reached.'}
                return {'ok': bool(ws_ctrl.create(switch=True))}
            if idx_val is not None:
                return {'ok': bool(ws_ctrl.switch(index=int(idx_val)))}
            return {'ok': False, 'error': 'Missing workspace index.'}
        elif op == 'group_close':
            with self._lock:
                self._expanded_group_id = ''
            self.publish_state()
        elif op == 'group_rename':
            return self.group_rename(str(msg.get('widget_id') or ''), str(msg.get('name') or ''))
        elif op == 'group_reorder':
            return self.group_reorder(str(msg.get('widget_id') or ''), int(msg.get('from', 0)), int(msg.get('to', 0)))
        elif op == 'group_extract_app':
            return self.group_extract_app(
                str(msg.get('widget_id') or ''),
                int(msg.get('index', 0)),
                x=int(msg['x']) if 'x' in msg and msg['x'] is not None else None,
                y=int(msg['y']) if 'y' in msg and msg['y'] is not None else None,
                output=str(msg.get('output') or ''),
                workspace=int(msg['workspace']) if 'workspace' in msg and msg['workspace'] is not None else None,
                place_on_desktop=bool(msg.get('place', True)),
            )
        elif op == 'group_ungroup':
            return self.group_ungroup(str(msg.get('widget_id') or ''))
        elif op == 'pin_app_to_dock':
            ok = self._pin_app_to_dock(str(msg.get('desktop_id') or ''))
            return {'ok': ok}
        elif op == 'widget_set_workspace':
            ws_val = msg.get('workspace')
            return self.set_widget_workspace(str(msg.get('widget_id') or ''), ws_val if ws_val == 'new' else int(ws_val or 0))
        elif op == 'widget_set_output':
            return self.set_widget_output(str(msg.get('widget_id') or ''), str(msg.get('output') or ''))
        elif op == 'widget_resize':
            wid = str(msg.get('widget_id') or '')
            sz = str(msg.get('size') or '')
            with self._lock:
                w = self._placed.get(wid)
                if w is not None and w.kind == 'widget' and sz in SIZE_DIMENSIONS:
                    if sz not in (w.bundle.get('sizes') or []):
                        w.bundle.setdefault('sizes', []).append(sz)
                    w.size = sz
                    if not w.parked_display:
                        plan = self.plan_home_screen_drop(wid, 'widget', sz, w.x, w.y, w.output, w.workspace, allow_merge=False)
                        if plan['mode'] == 'place':
                            w.x, w.y = plan['pos']
                            for did, (dx, dy) in plan['displacements'].items():
                                if did in self._placed:
                                    self._placed[did].x, self._placed[did].y = dx, dy
                    self._save_persisted()
            self.compute_occlusion()
            self.publish_state()
        elif op == 'widget_flip':
            wid = str(msg.get('widget_id') or '')
            with self._lock:
                w = self._placed.get(wid)
                if w is not None:
                    w.flipped = not w.flipped
            self.publish_state()
        elif op == 'widget_setting':
            wid = str(msg.get('widget_id') or '')
            skey = str(msg.get('key') or '')
            sval = msg.get('value')
            with self._lock:
                w = self._placed.get(wid)
                if w is not None and skey in secret_settings(w.bundle):
                    if not str(sval or '').strip():
                        return None     # leaving the field empty keeps the saved key

                    def saved(error: str) -> dict[str, Any]:
                        with self._lock:
                            w.last_error = error    # the key in use is unchanged, so there is nothing to read again
                            if not error:
                                w.crash_count = 0
                                self._refresh_widget(w, reason='action', sync_python=True)
                        self.publish_state()
                        return {'ok': not error}

                    self._with_keyring(lambda: self._store_secret(wid, w.bundle, skey, str(sval)), saved)
                elif w is not None and skey:
                    if isinstance(sval, str) and (sval.startswith('/') or sval.startswith('~')):
                        if is_protected_path(Path(os.path.expanduser(sval))):
                            w.last_error = f'Protected credential path denied: {sval}'
                            self.publish_state()
                            return
                    w.settings[skey] = sval
                    self._refresh_widget(w, reason='action', sync_python=True)
                    self._save_persisted()
            self.publish_state()
        elif op == 'widget_scope':
            wid = str(msg.get('widget_id') or '')
            with self._lock:
                w = self._placed.get(wid)
                if w is not None:
                    if 'visibility' in msg:
                        new_vis = str(msg.get('visibility') or 'desktop')
                        if new_vis not in VISIBILITY_SCOPES:
                            return {'ok': False, 'error': f'Invalid visibility scope {new_vis!r}.'}
                        if self._is_private_widget(w) and new_vis in ('lock_screen', 'both'):
                            return {'ok': False, 'error': 'Private widgets cannot be shown on the Lock Screen.'}
                        w.visibility = new_vis
                    if 'scene' in msg:
                        w.scene = str(msg.get('scene') or '')
                        if not w.scene:
                            w.bundle.pop('scene', None)  # Its design would bring the old scene back.
                    if 'moment' in msg and str(msg.get('moment')) in MOMENT_CONDITIONS:
                        w.moment = str(msg['moment'])
                        if w.moment == 'always':
                            w.bundle.pop('moment', None)
                    self._save_persisted()
            if self.is_locked():
                self._write_lock_screen_snapshot()
            self.compute_occlusion()
            self._schedule_refresh_timers()
            self.publish_state()
            return {'ok': True}
        elif op == 'widget_duplicate':
            wid = str(msg.get('widget_id') or '')
            with self._lock:
                w = self._placed.get(wid)
                if w is not None:
                    copy_id = f'w-{uuid.uuid4().hex[:8]}'

                    def work() -> None:     # the copy reads the same service, so it gets the same keys
                        for key in secret_settings(w.bundle):
                            host = _secret_host(w.bundle, key)
                            if value := self.secrets.get(wid, key, host):
                                self._store_secret(copy_id, w.bundle, key, value, host)

                    def copy(error: str) -> dict[str, Any]:
                        if error:
                            w.last_error = error
                        return self.install_widget(
                            json.loads(json.dumps(w.bundle)),
                            source_py=w.source_py,
                            widget_id=copy_id,
                            size=w.size,
                            output='' if w.parked_display else w.output,
                            settings=dict(w.settings),
                        )

                    if secret_settings(w.bundle):
                        self._with_keyring(work, copy)
                    else:
                        copy('')
        elif op == 'widget_remove':
            self.remove_widget(str(msg.get('widget_id') or ''))
        elif op == 'place_changed':
            self.on_place_changed()
        elif op == 'undo_remove':
            self.undo_remove_widget()
        elif op == 'widget_retry':
            wid = str(msg.get('widget_id') or '')
            with self._lock:
                w = self._placed.get(wid)
                if w is not None:
                    w.crash_count = 0
                    self._refresh_widget(w, reason='retry', sync_python=True)
            self.publish_state()
        elif op == 'widget_action':
            self.perform_widget_action(
                str(msg.get('widget_id') or ''),
                str(msg.get('action') or ''),
                msg.get('args') if isinstance(msg.get('args'), dict) else None,
                dropped_paths=msg.get('dropped_paths') if isinstance(msg.get('dropped_paths'), list) else None,
                dropped_text=str(msg['dropped_text']) if isinstance(msg.get('dropped_text'), str) else None,
            )
        elif op == 'drop_bind':
            paths = msg.get('paths')
            raw_path = paths[0] if isinstance(paths, list) and paths else msg.get('path')
            drag_until = self._wallpaper_drop_until
            try:
                if isinstance(raw_path, str) and raw_path:
                    return self.bind_dropped_object(raw_path, place_immediately=bool(msg.get('place', True)),
                                                    output=str(msg.get('output') or ''))
            finally:
                with self._lock:
                    if drag_until and self._wallpaper_drop_until == drag_until:
                        self._set_wallpaper_drop(False)
        return None

    def _send_to_client(self, conn: socket.socket, payload: dict[str, Any]) -> bool:
        try:
            raw = (json.dumps(payload, ensure_ascii=False) + '\n').encode('utf-8')
            with self._send_lock:
                if payload.get('hide_personal', self._presentation_hidden) == self._presentation_hidden:
                    conn.sendall(raw)
            return True
        except OSError:
            return False

    def _broadcast(self, payload: dict[str, Any]) -> None:
        with self._lock:
            clients = list(self._clients)
        dead = []
        for c in clients:
            if not self._send_to_client(c, payload):
                dead.append(c)
        if dead:
            with self._lock:
                for c in dead:
                    if c in self._clients:
                        self._clients.remove(c)
                    try:
                        c.close()
                    except OSError:
                        pass

    def publish_state(self, *, raise_studio: bool = False) -> None:
        with self._lock:
            # Zero surface commits when locked or when every placed widget is occluded and studio/peek are closed!
            any_visible_unoccluded = self._widgets_shown() and any(
                not w.retired and not w.occluded and w.visibility != 'lock_screen' and self._matches_context(w)
                for w in self._placed.values()
            )
            if not self.is_locked() and (self._studio_open or self._quick_peek or any_visible_unoccluded
                                         or self._wallpaper_drop_active):
                self._surface_commit_serial += 1
            want_cat = self._studio_open and not self.is_locked() and self._studio_mode == 'browse'
            snap = self.snapshot_for_ui(raise_studio=raise_studio, include_catalog=want_cat)
            self._shown_placement = snap['placement_output']
        self._broadcast(snap)

    def sync_appearance(self) -> None:
        self.publish_state()

    def _shows_wall_time(self, w: PlacedWidget) -> bool:
        if (w.bundle.get('source') or {}).get('type') in (
            'clock', 'world_clock', 'calendar.next', 'calendar.month',
            'bookmark.work', 'focus.timer', 'time.progress',
        ):
            return True
        pol = self.effective_refresh_policy(w)
        if pol.get('mode') in ('minute', 'second', 'adaptive'):
            return True
        if 'clockFace' in json.dumps(w.bundle.get('view') or {}):
            return True
        # Rerun only the scripts that read the preference. `"format": "time"` views need no refresh.
        return re.search(r'\b(?:format_time|time_format|use_24h)\b', w.source_py or '') is not None

    def on_clock_format_changed(self) -> None:
        """Show the new 12-hour or 24-hour times at once. Covered cards catch up when revealed."""
        with self._lock:
            self._catalog_preview_cache.clear()
            for w in self._placed.values():
                if not w.occluded and self._matches_context(w) and self._shows_wall_time(w):
                    self._refresh_widget(w, reason='clock_format')
            # A draft made from a template carries the catalog's sample times.
            sample = (self._draft_bundle or {}).get('sample') or {}
            fresh = next(item['bundle']['sample'] for item in builtin_catalog()
                         if item['template_id'] == 'up-next-calendar')
            if [clock_format.parse_time(str(sample.get('when_label')).rpartition(' · ')[2]),
                    sample.get('title')] == [clock_format.parse_time('10:00'), fresh['title']]:
                sample.update(when_label=fresh['when_label'], upcoming=fresh['upcoming'])
        self.publish_state()

    def on_time_zone_changed(self) -> None:
        """The system's time zone changed: every card on show reads the clock again."""
        with self._lock:
            self._catalog_preview_cache.clear()
            for w in self._placed.values():
                if not w.occluded and self._matches_context(w):
                    self._refresh_widget(w, reason='time_zone')
        self.publish_state()

    def on_lock_changed(self, locked: bool) -> None:
        if locked:
            with self._lock:
                self._quick_peek = False
                self._studio_open = False
                self._set_wallpaper_drop(False)
                for w in self._placed.values():
                    if not w.retired and w.kind == 'widget' and not self._is_private_widget(w):
                        if w.visibility in ('lock_screen', 'both'):
                            # One-shot refresh before freezing background wakeups.
                            if w.last_good_data is None and self._source_type(w.bundle) in (
                                'clock', 'world_clock', 'time.progress', *self._plugin_registry.source_types()
                            ):
                                self._refresh_widget(w, reason='action')
            self._cancel_refresh_timers()
            with self._lock:
                self._screen_time_tracker.pause()
            self._write_lock_screen_snapshot()
        else:
            self._clear_lock_screen_snapshot()
            self._drain_trigger_files()
            self._refresh_all_visible(reason='unlocked')
            self._schedule_refresh_timers()
        self.publish_state()

    def shutdown(self) -> None:
        self._stopping = True
        self._stop_event.set()
        with self._lock:
            self._cancel_wallpaper_drop_timer()
        if self._wallpaper_drag_monitor is not None:
            self._wallpaper_drag_monitor.cancel()
            self._wallpaper_drag_monitor = None
        if self._mpris_bus is not None:
            for subscription in self._mpris_subscriptions:
                self._mpris_bus.signal_unsubscribe(subscription)
            self._mpris_subscriptions.clear()
            self._mpris_bus = None
        self._detach_upower()
        self._detach_mail_store_watchers()
        with self._lock:
            self._screen_time_tracker.pause()
        if self._continuity_hook is not None:
            svc, prior, on_change = self._continuity_hook
            if svc.on_change is on_change:
                svc.on_change = prior
            self._continuity_hook = None
        if self._out_monitor is not None and hasattr(self._out_monitor, 'cancel'):
            self._out_monitor.cancel()
            self._out_monitor = None
        if self.desktop is not None and getattr(self.desktop, 'switcher', None) is not None:
            if hasattr(self.desktop.switcher, 'remove_windows_listener'):
                self.desktop.switcher.remove_windows_listener(self._on_compositor_windows_changed)
        if self._ws_listener is not None and self.desktop is not None and getattr(self.desktop, 'workspaces', None) is not None:
            if hasattr(self.desktop.workspaces, 'remove_listener'):
                self.desktop.workspaces.remove_listener(self._ws_listener)
            self._ws_listener = None
        for source, handler in self._display_signals:
            source.disconnect(handler)
        self._display_signals.clear()
        if GLib is not None:
            if self._outputs_timer_id:
                GLib.source_remove(self._outputs_timer_id)
                self._outputs_timer_id = 0
            if self._continuity_attach_id:
                GLib.source_remove(self._continuity_attach_id)
                self._continuity_attach_id = 0
            if self._continuity_refresh_id:
                GLib.source_remove(self._continuity_refresh_id)
                self._continuity_refresh_id = 0
            self._cancel_refresh_timers()
            if self._trigger_timer_id:
                GLib.source_remove(self._trigger_timer_id)
                self._trigger_timer_id = 0
        with self._lock:
            for mon in self._file_monitors.values():
                if hasattr(mon, 'cancel'):
                    mon.cancel()
            self._file_monitors.clear()
            clients = list(self._clients)
            self._clients.clear()
        for c in clients:
            try:
                c.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
            try:
                c.close()
            except OSError:
                pass
        srv = self._server_sock
        self._server_sock = None
        if srv is not None:
            try:
                srv.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
            try:
                srv.close()
            except OSError:
                pass
        accept_thread = self._accept_thread
        self._accept_thread = None
        if accept_thread is not None and accept_thread is not threading.current_thread():
            accept_thread.join(timeout=1.0)
        try:
            self.socket_path.unlink(missing_ok=True)
        except OSError:
            pass
        if self._host_proc is not None:
            try:
                self._host_proc.terminate()
            except OSError:
                pass
            self._host_proc = None
        self._executor.shutdown(wait=False)


def _keep_both_destination(dest_dir: Path, filename: str) -> Path:
    safe_name = Path(filename).name.replace('\x00', '') or 'DroppedFile'
    cand = dest_dir / safe_name
    if not cand.exists():
        return cand
    stem = cand.stem
    suffix = cand.suffix
    idx = 2
    while True:
        numbered = dest_dir / f'{stem} ({idx}){suffix}'
        if not numbered.exists():
            return numbered
        idx += 1


def _human_bytes(n: int) -> str:
    val = float(max(0, n))
    for unit in ('B', 'KB', 'MB', 'GB', 'TB'):
        if val < 1024.0 or unit == 'TB':
            return f'{int(val)} B' if unit == 'B' else f'{val:.1f} {unit}'
        val /= 1024.0
    return f'{val:.1f} TB'


def _relative_age(ts: float) -> str:
    delta = max(0.0, time.time() - ts)
    if delta < 60:
        return 'just now'
    if delta < 3600:
        return f'{int(delta // 60)}m ago'
    if delta < 86400:
        return f'{int(delta // 3600)}h ago'
    return f'{int(delta // 86400)}d ago'
