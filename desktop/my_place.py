# SPDX-License-Identifier: GPL-2.0-or-later
"""My place: the town the owner says they are in, for the widgets they allow to use it.

The owner types it once in System Settings. Nothing here finds a location by itself, and the
coordinates are kept to about a kilometre: a town, never an address. It stays in a private file
on this computer until a widget the owner added sends it to that widget's data source.
"""
from __future__ import annotations

import json
import os
import tempfile
from pathlib import Path
from typing import Any, Callable

import widget_weather

PREFERENCE_FILE = 'lumenstep/place.json'
LOOKUP_HOST = widget_weather.GEOCODING_HOST
SETTINGS_PATH = 'System Settings → Desktop & Dock'
# What a widget may read. Nothing else about the lookup is kept.
FIELDS = ('name', 'region', 'country', 'country_code', 'latitude', 'longitude', 'timezone')
_UNSET: Any = object()
_session_place: Any = _UNSET     # a Preview session keeps its place in memory only


class PlaceError(Exception):
    """A problem the owner can fix, written for the Settings status line."""


def _preference_path(config_home: Path | None) -> Path:
    root = config_home or os.environ.get('XDG_CONFIG_HOME') or Path.home() / '.config'
    return Path(root) / PREFERENCE_FILE


def _clean(raw: Any) -> dict[str, Any] | None:
    if not isinstance(raw, dict):
        return None
    try:
        latitude, longitude = round(float(raw['latitude']), 2), round(float(raw['longitude']), 2)
    except (KeyError, TypeError, ValueError):
        return None
    name = ' '.join(str(raw.get('name') or '').split())[:80]
    if not name or not (-90 <= latitude <= 90 and -180 <= longitude <= 180):
        return None
    place = {key: ' '.join(str(raw.get(key) or '').split())[:80]
             for key in ('region', 'country', 'country_code', 'timezone')}
    return {'name': name, **place, 'latitude': latitude, 'longitude': longitude}


def read_place(config_home: Path | None = None) -> dict[str, Any] | None:
    """The saved place, or None when the owner has set none. A damaged file means none."""
    if config_home is None and _session_place is not _UNSET:
        return _session_place
    try:
        return _clean(json.loads(_preference_path(config_home).read_text(encoding='utf-8')))
    except (OSError, ValueError):
        return None


def write_place(place: dict[str, Any] | None, *, personal: bool = True,
                config_home: Path | None = None) -> dict[str, Any] | None:
    """Save the place privately, forget it when it is None, or keep it in memory for a Preview session."""
    global _session_place
    place = _clean(place) if place is not None else None
    if not personal:
        _session_place = place
        return place
    path = _preference_path(config_home)
    if place is None:
        path.unlink(missing_ok=True)
    else:
        path.parent.mkdir(parents=True, exist_ok=True)
        descriptor, temporary = tempfile.mkstemp(prefix='.lumenstep-place.', dir=path.parent)  # mode 0600
        try:
            with os.fdopen(descriptor, 'w', encoding='utf-8') as stream:
                json.dump(place, stream, ensure_ascii=False)
                stream.write('\n')
                stream.flush()
                os.fsync(stream.fileno())
            os.replace(temporary, path)
        except BaseException:
            Path(temporary).unlink(missing_ok=True)
            raise
    if config_home is None:
        _session_place = _UNSET
    return place


def label(place: dict[str, Any] | None) -> str:
    """`Cedar Falls, Iowa, United States`, or an empty string when no place is set."""
    if not place:
        return ''
    parts = [place.get('name'), place.get('region') if place.get('region') != place.get('name') else '',
             place.get('country')]
    return ', '.join(str(part) for part in parts if part)


def lookup(query: str, fetch: Callable[[str], str]) -> dict[str, Any]:
    """Find the town the owner typed. `fetch` reads one address from `LOOKUP_HOST`.

    Network errors propagate. A name nothing matches raises `PlaceError`.
    """
    typed = ' '.join(str(query or '').split())
    name, hints = widget_weather.split_place(typed)
    if not name:
        raise PlaceError('Type a town or city, such as “Lisbon” or “Springfield, IL”.')
    try:
        answer = json.loads(fetch(widget_weather.geocoding_url(name)))
    except ValueError as exc:
        raise PlaceError('The place lookup returned an unreadable answer. Try again.') from exc
    chosen = widget_weather.pick_place(answer.get('results') if isinstance(answer, dict) else None, hints)
    place = _clean({**chosen, 'region': chosen.get('admin1')}) if chosen else None
    if place is None:
        raise PlaceError(f'Couldn’t find “{typed}”. Check the spelling, or add a region: “Springfield, IL”.')
    return place
