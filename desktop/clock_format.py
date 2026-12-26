# SPDX-License-Identifier: GPL-2.0-or-later
"""12-hour or 24-hour wall times and the order of a date, shared by the panel, popovers, Settings and widgets.

How a place writes a date and a time comes from one table,
`formats-locales.tsv` beside this file: the order of day, month and year, the
12 or 24 hour clock and the day a week starts on, for the locale named by
LC_ALL, LC_TIME or LANG. LumenStep's apps read the same table through
kit/LumenFormats.h, so the panel and an app never disagree. The installer
sets the locale for the place: see region_formats.py, and formats.py for how
the table is made.

`auto` follows that table. A `12h` or `24h` choice is a desktop preference in
`lumenstep-clock.json`; the system locale and LC_TIME are never written.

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
from typing import Any, Mapping, NamedTuple

VALID_CLOCK_FORMATS = ('auto', '12h', '24h')
PREFERENCE_FILE = 'lumenstep-clock.json'
SYSTEM_LOCALE_FILES = (Path('/etc/locale.conf'), Path('/etc/default/locale'))
INTERFACE_SCHEMA = 'org.gnome.desktop.interface'
CONVENTIONS_FILE = Path(__file__).with_name('formats-locales.tsv')
_WALL_TIME = re.compile(r'(\d{1,2}):(\d{2})(?::(\d{2}))?(?:\s*([AaPp])\.?[Mm]\.?)?')

_session_mode: str | None = None  # Preview sessions keep the choice here and write nothing


class Conventions(NamedTuple):
    """How a locale writes. One line of formats-locales.tsv."""
    order: str              # 'DMY', 'MDY' or 'YMD'
    separator: str          # between the parts of a date in figures
    hours: int              # 12 or 24
    first_weekday: int      # 0 for Sunday to 6 for Saturday
    decimal: str
    thousands: str
    group: int              # 3, or 2 for 12,34,567
    paper: str              # 'A4' or 'Letter'
    units: str              # 'metric' or 'US'


# The language this desktop speaks. A session with no locale, the C locale and
# a name the table does not have are all written this way.
UNITED_STATES = Conventions('MDY', '/', 12, 0, '.', ',', 3, 'Letter', 'US')


@lru_cache(maxsize=1)
def _conventions_table() -> dict[str, Conventions]:
    found = {}
    try:
        lines = CONVENTIONS_FILE.read_text(encoding='utf-8').split('\n')
    except (OSError, ValueError):
        return found
    for line in lines:
        fields = line.split('\t')
        if line.startswith('#') or len(fields) != 9:
            continue
        name, written, hours, first, decimal, thousands, group, paper, units = fields
        if re.fullmatch(r'[DMY]{3}.', written) and hours in ('12', '24') and first in '0123456' and len(first) == 1:
            found[name] = Conventions(written[:3], written[3], int(hours), int(first), decimal, thousands,
                                      2 if group == '3;2' else 3, paper, units)
    return found


def conventions(name: str) -> Conventions:
    """How the locale called `name` writes: `en_GB.UTF-8`, `de_DE` or `sr_RS@latin`."""
    return _conventions_table().get(re.split(r'[.@]', name or '', maxsplit=1)[0], UNITED_STATES)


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


def time_conventions(env: Mapping[str, str] | None = None) -> Conventions:
    """How the user's LC_ALL, LC_TIME or LANG writes dates and times."""
    name = _locale_name(os.environ if env is None else env)
    if not name and env is None:
        name = _system_locale_name()
    return conventions(name)


def date_order(env: Mapping[str, str] | None = None) -> str:
    """`DMY`, `MDY` or `YMD`: the order the user's place writes a date in."""
    return time_conventions(env).order


def first_weekday(env: Mapping[str, str] | None = None) -> int:
    """The day a week starts on where the user is: 0 for Sunday, 1 for Monday, up to 6 for Saturday."""
    return time_conventions(env).first_weekday


def locale_prefers_24h(env: Mapping[str, str] | None = None) -> bool:
    """Whether the user's place writes times on a 24-hour clock."""
    return time_conventions(env).hours == 24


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
