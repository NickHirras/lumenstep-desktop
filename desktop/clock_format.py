# SPDX-License-Identifier: GPL-2.0-or-later
"""12-hour or 24-hour wall times and the order of a date, shared by the panel, popovers, Settings and widgets.

`auto` reads the locale. A `12h` or `24h` choice is a desktop preference in
`lumenstep-clock.json`; the system locale and LC_TIME are never written.
Whether the day or the month comes first, and the day a week starts on, are
the locale's: the installer sets it for the place, see region_formats.py.

The widget sandbox loads this module too, so it needs only the standard library.
"""
from __future__ import annotations

from datetime import date, datetime, time
from functools import lru_cache
import json
import math
import os
from pathlib import Path
import re
import tempfile
from typing import Any, Mapping

VALID_CLOCK_FORMATS = ('auto', '12h', '24h')
PREFERENCE_FILE = 'lumenstep-clock.json'
SYSTEM_LOCALE_FILES = (Path('/etc/locale.conf'), Path('/etc/default/locale'))
INTERFACE_SCHEMA = 'org.gnome.desktop.interface'

# <time.h> and <langinfo.h> values on Linux with glibc.
_LC_TIME_MASK = 1 << 2
_D_FMT = 0x20029
_T_FMT = 0x2002A
_WEEK_1STDAY = 0x20066      # the date of a day that starts a week, as a number: 19971130 was a Sunday
_FIRST_WEEKDAY = 0x20068    # one byte: which day after that one a week starts on, from 1
# Places that keep a 12-hour clock. An English locale of one is always read
# this way: glibc writes en_AU, en_NZ, en_SG, en_AG and en_ZM on a 24-hour
# clock, and CLDR and the people there do not. desktop/formats.py checks the
# two agree for every English locale. Otherwise this is used only for a locale
# that is named but not installed.
_TWELVE_HOUR_TERRITORIES = frozenset(
    'US CA AU NZ IN PK BD PH MY EG SA AE KW QA BH OM JO AG SG ZM HK'.split())
_WALL_TIME = re.compile(r'(\d{1,2}):(\d{2})(?::(\d{2}))?(?:\s*([AaPp])\.?[Mm]\.?)?')

_session_mode: str | None = None  # Preview sessions keep the choice here and write nothing


def _locale_name(env: Mapping[str, str]) -> str:
    return next((env[key] for key in ('LC_ALL', 'LC_TIME', 'LANG') if env.get(key)), '')


def _system_locale_name() -> str:
    """The configured default, for a session started without locale variables."""
    for path in SYSTEM_LOCALE_FILES:
        try:
            lines = path.read_text(encoding='utf-8').splitlines()
        except (OSError, ValueError):
            continue
        pairs = (line.strip().partition('=') for line in lines if '=' in line and not line.lstrip().startswith('#'))
        if name := _locale_name({key.strip(): value.strip().strip('"\'') for key, _, value in pairs}):
            return name
    return ''


@lru_cache(maxsize=16)
def _name_prefers_24h(name: str) -> bool:
    return prefers_24h(name, _time_pattern)


def prefers_24h(name: str, time_pattern) -> bool:
    """Whether a locale writes times on a 24-hour clock. `time_pattern(name)` is its T_FMT, or '' when unknown."""
    base = re.split(r'[.@]', name, maxsplit=1)[0]
    if base in ('', 'C', 'POSIX'):
        return True
    language, _, territory = base.partition('_')
    if language == 'en' and territory in _TWELVE_HOUR_TERRITORIES:
        return False
    if pattern := time_pattern(name):
        return re.search(r'%[-_0^#EO]*[rIlpP]', pattern) is None
    return territory not in _TWELVE_HOUR_TERRITORIES or language == 'fr'


def _time_pattern(name: str) -> str:
    return _locale_text(name, _T_FMT)


def _locale_items(name: str, read):
    """What `read(libc, handle)` finds in a locale, through newlocale(), which leaves this process's locale alone."""
    try:
        import ctypes
        libc = ctypes.CDLL(None)
        libc.newlocale.restype = ctypes.c_void_p
        libc.newlocale.argtypes = (ctypes.c_int, ctypes.c_char_p, ctypes.c_void_p)
        libc.nl_langinfo_l.restype = ctypes.c_void_p
        libc.nl_langinfo_l.argtypes = (ctypes.c_int, ctypes.c_void_p)
        libc.freelocale.restype = None
        libc.freelocale.argtypes = (ctypes.c_void_p,)
        handle = libc.newlocale(_LC_TIME_MASK, name.encode(), None)
        if not handle:
            return None
        try:
            return read(ctypes, libc, handle)
        finally:
            libc.freelocale(handle)
    except (ImportError, OSError, AttributeError, ValueError):
        return None


def _locale_text(name: str, item: int) -> str:
    """One of the locale's patterns, such as T_FMT. '' for a locale that is not installed."""
    return _locale_items(name, lambda ctypes, libc, handle: (
        ctypes.string_at(libc.nl_langinfo_l(item, handle) or b'').decode('utf-8', 'replace'))) or ''


@lru_cache(maxsize=16)
def _name_order(name: str) -> str:
    base = re.split(r'[.@]', name, maxsplit=1)[0]
    # C writes month first, like the United States English this desktop speaks.
    pattern = '' if base in ('', 'C', 'POSIX') else re.sub(r'%[-_0^#EO]+', '%', _locale_text(name, _D_FMT))
    day, month, year = pattern.find('%d'), min(
        (at for at in map(pattern.find, ('%m', '%b', '%B')) if at >= 0), default=-1), pattern.lower().find('%y')
    if min(day, month) < 0:
        return 'MDY'
    return 'YMD' if 0 <= year < min(day, month) else 'DMY' if day < month else 'MDY'


def date_order(env: Mapping[str, str] | None = None) -> str:
    """`DMY`, `MDY` or `YMD`: how the user's LC_ALL, LC_TIME or LANG writes a date."""
    name = _locale_name(os.environ if env is None else env)
    if not name and env is None:
        name = _system_locale_name()
    return _name_order(name)


@lru_cache(maxsize=16)
def _name_first_weekday(name: str) -> int:
    def read(ctypes, libc, handle):
        origin = (libc.nl_langinfo_l(_WEEK_1STDAY, handle) or 0) & 0xFFFFFFFF     # a 32-bit number in a pointer
        first = ctypes.string_at(libc.nl_langinfo_l(_FIRST_WEEKDAY, handle), 1)[0]
        year, month, day = origin // 10000, origin // 100 % 100, origin % 100
        return (date(year, month, day).isoweekday() + first - 1) % 7 if 1 <= first <= 7 else 0
    try:
        return 0 if re.split(r'[.@]', name, maxsplit=1)[0] in ('', 'C', 'POSIX') else _locale_items(name, read) or 0
    except (ValueError, TypeError, OverflowError):
        return 0


def first_weekday(env: Mapping[str, str] | None = None) -> int:
    """The day a week starts on where the user is: 0 for Sunday, 1 for Monday, up to 6 for Saturday."""
    name = _locale_name(os.environ if env is None else env)
    if not name and env is None:
        name = _system_locale_name()
    return _name_first_weekday(name)


def locale_prefers_24h(env: Mapping[str, str] | None = None) -> bool:
    """Whether the user's LC_ALL, LC_TIME or LANG writes times on a 24-hour clock."""
    name = _locale_name(os.environ if env is None else env)
    if not name and env is None:
        name = _system_locale_name()
    return _name_prefers_24h(name)


def _preference_path(config_home: Path | None) -> Path:
    root = config_home or os.environ.get('XDG_CONFIG_HOME') or Path.home() / '.config'
    return Path(root) / PREFERENCE_FILE


def read_clock_format_pref(config_home: Path | None = None) -> str:
    """The saved choice: `auto`, `12h` or `24h`. A missing or damaged file means `auto`."""
    if config_home is None and _session_mode is not None:
        return _session_mode
    try:
        data = json.loads(_preference_path(config_home).read_text(encoding='utf-8'))
    except (OSError, ValueError):
        return 'auto'
    mode = data.get('clock_format') if isinstance(data, dict) else None
    return mode if mode in VALID_CLOCK_FORMATS else 'auto'


def write_clock_format_pref(mode: str, *, personal: bool = True, config_home: Path | None = None) -> str:
    """Save the choice privately, or only in memory for a Preview session."""
    global _session_mode
    if mode not in VALID_CLOCK_FORMATS:
        raise ValueError('Choose ' + ', '.join(VALID_CLOCK_FORMATS))
    if not personal:
        _session_mode = mode
        return mode
    path = _preference_path(config_home)
    path.parent.mkdir(parents=True, exist_ok=True)
    descriptor, temporary = tempfile.mkstemp(prefix='.lumenstep-clock.', dir=path.parent)  # mode 0600
    try:
        with os.fdopen(descriptor, 'w', encoding='utf-8') as stream:
            json.dump({'clock_format': mode}, stream)
            stream.write('\n')
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(temporary, path)
    except BaseException:
        Path(temporary).unlink(missing_ok=True)
        raise
    if config_home is None:
        _session_mode = None
    return mode


def effective_clock_format(mode: str | None = None, *, config_home: Path | None = None) -> str:
    """Resolve `mode`, or the saved choice when it is None, to `12h` or `24h`."""
    if mode not in VALID_CLOCK_FORMATS:
        mode = read_clock_format_pref(config_home)
    if mode == 'auto':
        return '24h' if locale_prefers_24h() else '12h'
    return mode


def format_time(dt: datetime | time, *, mode: str | None = None, seconds: bool = False) -> str:
    """`5:15 PM` or `17:15`. AM and PM never come from strftime, which drops them in some locales."""
    tail = f':{dt.minute:02d}' + (f':{dt.second:02d}' if seconds else '')
    if effective_clock_format(mode) == '24h':
        return f'{dt.hour:02d}{tail}'
    return f'{dt.hour % 12 or 12}{tail} {"AM" if dt.hour < 12 else "PM"}'


def parse_time(value: Any) -> datetime | None:
    """Read a datetime, epoch seconds, ISO 8601 date-time, `HH:MM` or `h:MM PM`.

    A value with a UTC offset becomes local time. `HH:MM` keeps its reading.
    """
    try:
        if isinstance(value, datetime):
            return value.astimezone() if value.tzinfo is not None else value
        if isinstance(value, (int, float)):
            return datetime.fromtimestamp(value) if not isinstance(value, bool) and math.isfinite(value) else None
        if not isinstance(value, str):
            return None
        text = value.strip()
        if match := _WALL_TIME.fullmatch(text):
            hour, minute, second = int(match[1]), int(match[2]), int(match[3] or 0)
            if match[4]:
                if not 1 <= hour <= 12:
                    return None
                hour = hour % 12 + (12 if match[4] in 'Pp' else 0)
            return datetime.combine(date(2000, 1, 1), time(hour, minute, second))
        if not re.match(r'\d{4}-\d{2}-\d{2}[Tt ]\d', text):
            return None
        return parse_time(datetime.fromisoformat(text))
    except (ValueError, OverflowError, OSError):
        return None


def format_value(value: Any, *, mode: str | None = None, seconds: bool = False) -> str | None:
    """Format anything `parse_time` reads, or return None when it holds no time."""
    parsed = parse_time(value)
    return None if parsed is None else format_time(parsed, mode=mode, seconds=seconds)


def format_date(day: date, *, weekday: bool = False, long: bool = False, year: bool = False) -> str:
    """`Dec 25` or `25 Dec`, in the order the locale writes a date.

    `weekday` leads with the day's name, `long` spells the names out and
    `year` adds the year: `Friday, December 25, 2026` or `Friday, 25 December 2026`.
    A locale that puts the year first keeps the month before the day.
    """
    month = f'{day:%B}' if long else f'{day:%b}'
    name = (f'{day:%A}' if long else f'{day:%a}') if weekday else ''
    if date_order() == 'DMY':
        text = f'{day.day} {month}' + (f' {day.year}' if year else '')
        return f"{name}{',' if long else ''} {text}" if name else text
    text = f'{month} {day.day}' + (f', {day.year}' if year else '')
    return f'{name}, {text}' if name else text


def format_panel_clock(dt: datetime, *, mode: str | None = None) -> tuple[str, str]:
    """The panel's full clock, and the short one for a crowded panel."""
    short = format_time(dt, mode=mode)
    return f'{dt:%a}  {format_date(dt)}     {short}', short


def sync_gsettings_clock_format(effective: str) -> None:
    """Tell GTK apps, where the desktop schema is installed."""
    if effective not in ('12h', '24h'):
        return
    try:
        from gi.repository import Gio
        source = Gio.SettingsSchemaSource.get_default()
        schema = source.lookup(INTERFACE_SCHEMA, True) if source else None
        if schema is None or not schema.has_key('clock-format'):
            return
        settings = Gio.Settings.new_full(schema, None, None)
        if settings.get_string('clock-format') != effective:
            settings.set_string('clock-format', effective)
    except Exception as error:  # GTK apps are a courtesy; the desktop's own clocks already changed
        print('Could not update the clock format for GTK apps:', error, flush=True)
