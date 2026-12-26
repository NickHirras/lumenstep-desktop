# SPDX-License-Identifier: GPL-2.0-or-later
"""Offline multi-city Weather & Forecast plugin for LumenStep Desktop Widgets."""
from __future__ import annotations

from datetime import date, timedelta
import hashlib
import re
from typing import Any

import my_place
import widget_weather


SOURCE_TYPES: tuple[str, ...] = ('weather.suite',)
ACTION_PREFIXES: tuple[str, ...] = ('weather_suite.',)
PRIVATE_SOURCE: bool = False

REFRESH_POLICY: dict[str, Any] = {
    'mode': 'polled',
    'interval_seconds': 900,
    'coalesce_seconds': 300,
}

READS: dict[str, str] = {
    'weather.suite': 'Provides offline multi-city weather profiles; optionally uses the My place city name.',
}
WAKES: dict[str, str] = {
    'weather.suite': 'Polls every 15 minutes (coalesced within 5 minutes) while visible.',
}

_PRESET_ORDER: tuple[str, ...] = (
    'San Francisco',
    'New York',
    'London',
    'Tokyo',
    'Seattle',
)

# Canonical readings stored in Celsius and km/h so unit toggles convert every field consistently.
_CITY_PROFILES: dict[str, dict[str, Any]] = {
    'san francisco': {
        'name': 'San Francisco',
        'region': 'United States',
        'temp_c': 16.0,
        'feels_c': 15.0,
        'condition': 'Partly cloudy',
        'icon': 'cloud-sun',
        'humidity': 62,
        'wind_kmh': 13.0,
        'uv': 5,
        'rain_pct': 10,
        'hourly_c': (14.0, 15.0, 16.0, 17.0, 18.0, 17.0, 15.0, 13.0, 12.0),
        'hourly_rain': (10, 10, 15, 20),
        'hourly_icons': ('cloud-sun', 'sun', 'cloud-sun', 'cloud'),
        'days': (
            (18.0, 11.0, 'Partly cloudy', 'cloud-sun'),
            (19.0, 12.0, 'Clear', 'sun'),
            (16.0, 11.0, 'Cloudy', 'cloud'),
            (14.0, 10.0, 'Light rain', 'rain'),
            (17.0, 11.0, 'Mostly clear', 'sun'),
        ),
    },
    'new york': {
        'name': 'New York',
        'region': 'United States',
        'temp_c': 7.0,
        'feels_c': 4.0,
        'condition': 'Clear',
        'icon': 'sun',
        'humidity': 48,
        'wind_kmh': 19.0,
        'uv': 3,
        'rain_pct': 5,
        'hourly_c': (4.0, 5.0, 7.0, 9.0, 10.0, 9.0, 7.0, 5.0, 4.0),
        'hourly_rain': (5, 5, 10, 10),
        'hourly_icons': ('sun', 'sun', 'cloud-sun', 'moon'),
        'days': (
            (10.0, 3.0, 'Clear', 'sun'),
            (11.0, 4.0, 'Mostly clear', 'sun'),
            (8.0, 2.0, 'Partly cloudy', 'cloud-sun'),
            (5.0, -1.0, 'Light snow', 'snow'),
            (7.0, 1.0, 'Clear', 'sun'),
        ),
    },
    'london': {
        'name': 'London',
        'region': 'United Kingdom',
        'temp_c': 11.0,
        'feels_c': 9.0,
        'condition': 'Light rain',
        'icon': 'rain',
        'humidity': 81,
        'wind_kmh': 22.0,
        'uv': 1,
        'rain_pct': 65,
        'hourly_c': (8.0, 9.0, 11.0, 12.0, 12.0, 11.0, 10.0, 9.0, 8.0),
        'hourly_rain': (65, 70, 55, 40),
        'hourly_icons': ('rain', 'rain', 'cloud', 'cloud'),
        'days': (
            (12.0, 7.0, 'Light rain', 'rain'),
            (11.0, 6.0, 'Cloudy', 'cloud'),
            (13.0, 8.0, 'Showers', 'rain'),
            (12.0, 7.0, 'Fog', 'fog'),
            (14.0, 8.0, 'Partly cloudy', 'cloud-sun'),
        ),
    },
    'tokyo': {
        'name': 'Tokyo',
        'region': 'Japan',
        'temp_c': 13.0,
        'feels_c': 12.0,
        'condition': 'Mostly clear',
        'icon': 'sun',
        'humidity': 54,
        'wind_kmh': 11.0,
        'uv': 4,
        'rain_pct': 15,
        'hourly_c': (9.0, 11.0, 13.0, 14.0, 15.0, 14.0, 12.0, 10.0, 9.0),
        'hourly_rain': (15, 10, 15, 25),
        'hourly_icons': ('sun', 'sun', 'cloud-sun', 'cloud'),
        'days': (
            (15.0, 8.0, 'Mostly clear', 'sun'),
            (16.0, 9.0, 'Clear', 'sun'),
            (14.0, 8.0, 'Partly cloudy', 'cloud-sun'),
            (12.0, 7.0, 'Rain', 'rain'),
            (15.0, 9.0, 'Clear', 'sun'),
        ),
    },
    'seattle': {
        'name': 'Seattle',
        'region': 'United States',
        'temp_c': 9.0,
        'feels_c': 7.0,
        'condition': 'Showers',
        'icon': 'rain',
        'humidity': 86,
        'wind_kmh': 16.0,
        'uv': 1,
        'rain_pct': 75,
        'hourly_c': (7.0, 8.0, 9.0, 10.0, 11.0, 10.0, 9.0, 8.0, 7.0),
        'hourly_rain': (75, 80, 60, 45),
        'hourly_icons': ('rain', 'rain', 'rain', 'cloud'),
        'days': (
            (11.0, 6.0, 'Showers', 'rain'),
            (10.0, 5.0, 'Cloudy', 'cloud'),
            (9.0, 5.0, 'Rain', 'rain'),
            (12.0, 6.0, 'Partly cloudy', 'cloud-sun'),
            (13.0, 7.0, 'Mostly clear', 'sun'),
        ),
    },
}

_SYNTH_CONDITIONS: tuple[tuple[str, str, int, int], ...] = (
    ('Clear', 'sun', 45, 5),
    ('Mostly clear', 'sun', 52, 10),
    ('Partly cloudy', 'cloud-sun', 60, 20),
    ('Cloudy', 'cloud', 70, 35),
    ('Light rain', 'rain', 80, 65),
    ('Fog', 'fog', 85, 25),
)

_MAX_CUSTOM_CITIES = 8
_LETTER_RE = re.compile(r'[^\W\d_]')


def refresh_policy(settings: dict[str, Any], state: dict[str, Any]) -> dict[str, Any]:
    return {
        **REFRESH_POLICY,
        'effective_mode': 'polled',
    }


def _uv_label(uv: int) -> str:
    if uv <= 2:
        return f'UV {uv} Low'
    if uv <= 5:
        return f'UV {uv} Mod'
    if uv <= 7:
        return f'UV {uv} High'
    return f'UV {uv} Very High'


def _uv_short(uv: int) -> str:
    return f'UV {uv}'


def convert_temp(celsius: float, units: str) -> int:
    value = celsius * 9.0 / 5.0 + 32.0 if units == 'fahrenheit' else celsius
    rounded = int(round(value))
    return 0 if rounded == 0 else rounded


def convert_wind(kmh: float, units: str) -> tuple[int, str]:
    if units == 'fahrenheit':
        return int(round(kmh * 0.621371)), 'mph'
    return int(round(kmh)), 'km/h'


def _deg(value: int) -> str:
    return f'{value}°'


def _effective_units(settings: dict[str, Any], state: dict[str, Any]) -> str:
    raw = str(state.get('units') or '').strip().lower()
    if raw in ('fahrenheit', 'celsius'):
        return raw
    return widget_weather.effective_units(settings.get('units'))


def _clean_city_name(raw: Any) -> str:
    text = ' '.join(str(raw or '').split()).strip(' \t.,;:!?"\'“”')
    if not text or len(text) > 40 or not _LETTER_RE.search(text):
        return ''
    preset = _CITY_PROFILES.get(text.lower())
    if preset is not None:
        return str(preset['name'])
    return text.title() if text.islower() else text


def _read_home_city() -> str:
    try:
        place = my_place.read_place()
    except Exception:
        return ''
    if isinstance(place, dict):
        return _clean_city_name(place.get('name'))
    return ''


def _city_list(settings: dict[str, Any], state: dict[str, Any]) -> list[str]:
    ordered: list[str] = []
    seen: set[str] = set()

    def add(name: str) -> None:
        clean = _clean_city_name(name)
        if clean and clean.lower() not in seen:
            seen.add(clean.lower())
            ordered.append(clean)

    home_city = _read_home_city()
    default_city = _clean_city_name(settings.get('city'))
    if default_city:
        add(default_city)
    elif home_city:
        add(home_city)

    for preset in _PRESET_ORDER:
        add(preset)

    custom = state.get('custom_cities')
    if isinstance(custom, list):
        for item in custom[:_MAX_CUSTOM_CITIES]:
            add(str(item))

    active = _clean_city_name(state.get('active_city'))
    if active:
        add(active)

    return ordered


def _active_city(settings: dict[str, Any], state: dict[str, Any], cities: list[str]) -> str:
    raw = _clean_city_name(state.get('active_city'))
    if raw:
        for city in cities:
            if city.lower() == raw.lower():
                return city
        return raw
    return cities[0] if cities else _PRESET_ORDER[0]


def _synthesize_profile(name: str) -> dict[str, Any]:
    digest = hashlib.sha256(name.lower().encode('utf-8')).digest()
    base_c = float(4 + (digest[0] % 22))
    cond, icon, humidity, rain_pct = _SYNTH_CONDITIONS[digest[1] % len(_SYNTH_CONDITIONS)]
    wind_kmh = float(8 + (digest[2] % 22))
    uv = 1 + (digest[3] % 8)
    feels_c = base_c - (2.0 if wind_kmh >= 18 else 1.0 if humidity >= 75 else 0.0)
    offsets = (-3.0, -1.5, 0.0, 1.5, 2.5, 2.0, 0.5, -1.0, -2.5)
    hourly_c = tuple(base_c + off for off in offsets)
    hourly_rain = tuple(max(0, min(95, rain_pct + d)) for d in (0, 5, -5, 10))
    hourly_icons = (icon, icon, 'cloud-sun' if icon == 'sun' else 'cloud', icon)
    days = []
    for idx in range(5):
        hi_off = float(2 + ((digest[4 + idx] % 5) - 1))
        lo_off = float(4 + (digest[9 + idx] % 4))
        d_cond, d_icon, _, _ = _SYNTH_CONDITIONS[(digest[1 + idx]) % len(_SYNTH_CONDITIONS)]
        days.append((base_c + hi_off, base_c - lo_off, d_cond, d_icon))
    return {
        'name': name,
        'region': 'Offline profile',
        'temp_c': base_c,
        'feels_c': feels_c,
        'condition': cond,
        'icon': icon,
        'humidity': humidity,
        'wind_kmh': wind_kmh,
        'uv': uv,
        'rain_pct': rain_pct,
        'hourly_c': hourly_c,
        'hourly_rain': hourly_rain,
        'hourly_icons': hourly_icons,
        'days': tuple(days),
    }


def _profile_for(city: str) -> dict[str, Any]:
    clean = _clean_city_name(city) or _PRESET_ORDER[0]
    preset = _CITY_PROFILES.get(clean.lower())
    if preset is not None:
        return preset
    return _synthesize_profile(clean)


def resolve(broker: Any, settings: dict[str, Any], state: dict[str, Any]) -> dict[str, Any]:
    units = _effective_units(settings, state)
    is_f = units == 'fahrenheit'
    unit_symbol = '°F' if is_f else '°C'
    cities = _city_list(settings, state)
    city = _active_city(settings, state, cities)
    city_idx = next((i for i, item in enumerate(cities) if item.lower() == city.lower()), 0)
    profile = _profile_for(city)

    temp_val = convert_temp(float(profile['temp_c']), units)
    feels_val = convert_temp(float(profile['feels_c']), units)
    wind_val, wind_unit = convert_wind(float(profile['wind_kmh']), units)
    humidity = int(profile['humidity'])
    uv = int(profile['uv'])
    rain_pct = int(profile['rain_pct'])

    hourly_temps = [convert_temp(float(v), units) for v in profile['hourly_c']]
    h_min_raw = min(hourly_temps)
    h_max_raw = max(hourly_temps)
    pad = 2 if is_f else 1
    hourly_delta_val = hourly_temps[-1] - hourly_temps[0]
    hourly_delta = f'{hourly_delta_val:+d}°' if hourly_delta_val else '0°'

    hourly_rows: list[dict[str, str]] = []
    slot_labels = ('Now', '+3h', '+6h', '+9h')
    slot_indices = (2, 4, 6, 8)
    for slot_lbl, s_idx, r_pct, s_icon in zip(
        slot_labels, slot_indices, profile['hourly_rain'], profile['hourly_icons'],
    ):
        hourly_rows.append({
            'title': slot_lbl,
            'detail': f'{_deg(hourly_temps[s_idx])} · {int(r_pct)}%',
            'icon': str(s_icon),
        })

    today = date.today()
    days_5: list[dict[str, Any]] = []
    for idx, (hi_c, lo_c, cond_txt, d_icon) in enumerate(profile['days'][:5]):
        hi_v = convert_temp(float(hi_c), units)
        lo_v = convert_temp(float(lo_c), units)
        day_title = 'Today' if idx == 0 else (today + timedelta(days=idx)).strftime('%a')
        days_5.append({
            'title': day_title,
            'detail': f'{_deg(hi_v)} {_deg(lo_v)}',
            'icon': str(d_icon),
            'summary': str(cond_txt),
            'high': hi_v,
            'low': lo_v,
        })

    today_hi = int(days_5[0]['high'])
    today_lo = int(days_5[0]['low'])
    uv_text = _uv_label(uv)

    return {
        'location': str(profile['name']),
        'region': str(profile['region']),
        'city_position': f'{city_idx + 1} of {len(cities)}',
        'temp': _deg(temp_val),
        'temp_value': temp_val,
        'unit': unit_symbol,
        'units': units,
        'is_fahrenheit': is_f,
        'condition': str(profile['condition']),
        'icon': str(profile['icon']),
        'high': _deg(today_hi),
        'low': _deg(today_lo),
        'high_low': f'H {_deg(today_hi)}  L {_deg(today_lo)}',
        'feels_text': f'Feels {_deg(feels_val)}',
        'humidity_text': f'Humidity {humidity}%',
        'wind_text': f'Wind {wind_val} {wind_unit}',
        'uv_text': uv_text,
        'feels_humidity': f'Feels {_deg(feels_val)} · {humidity}%',
        'wind_uv': f'{wind_val} {wind_unit} · {_uv_short(uv)}',
        'rain_text': f'Rain {rain_pct}%',
        'hourly_header': f'{profile["name"]} · Rain {rain_pct}% · {wind_val} {wind_unit}',
        'hourly_label': 'Next 12h',
        'hourly_delta': hourly_delta,
        'hourly_range': f'Low {_deg(h_min_raw)} · High {_deg(h_max_raw)} · {uv_text}',
        'hourly_short': f'Rain {rain_pct}% · {wind_val} {wind_unit}',
        'hourly_ticks': 'Now · +3h · +6h · +9h · +12h',
        'hourly_temps': hourly_temps,
        'hourly_min': h_min_raw - pad,
        'hourly_max': h_max_raw + pad,
        'hourly_rows': hourly_rows,
        'forecast_header': f'{profile["name"]} · 5-day ({unit_symbol})',
        'days_5': days_5,
    }


def _remember_custom_city(state: dict[str, Any], city: str) -> bool:
    if city.lower() in _CITY_PROFILES:
        return False
    raw = state.get('custom_cities')
    custom = [str(c) for c in raw if isinstance(c, str)] if isinstance(raw, list) else []
    if any(c.lower() == city.lower() for c in custom):
        return False
    custom.append(city)
    state['custom_cities'] = custom[-_MAX_CUSTOM_CITIES:]
    return True


def on_action(
    broker: Any,
    action: str,
    args: dict[str, Any],
    settings: dict[str, Any],
    state: dict[str, Any],
    *,
    dropped_paths: list[str] | None = None,
    dropped_text: str | None = None,
) -> dict[str, Any] | None:
    if action == 'weather_suite.toggle_units':
        explicit = str(args.get('units') or '').strip().lower()
        if explicit in ('fahrenheit', 'f', '°f'):
            new_units = 'fahrenheit'
        elif explicit in ('celsius', 'c', '°c'):
            new_units = 'celsius'
        else:
            cur = _effective_units(settings, state)
            new_units = 'celsius' if cur == 'fahrenheit' else 'fahrenheit'
        state['units'] = new_units
        is_f = new_units == 'fahrenheit'
        return {
            'ok': True,
            'units': new_units,
            'unit': '°F' if is_f else '°C',
            'is_fahrenheit': is_f,
        }

    if action == 'weather_suite.next_city':
        cities = _city_list(settings, state)
        cur = _active_city(settings, state, cities)
        cur_idx = next((i for i, item in enumerate(cities) if item.lower() == cur.lower()), 0)
        nxt_idx = (cur_idx + 1) % len(cities)
        nxt_city = cities[nxt_idx]
        state['active_city'] = nxt_city
        return {'ok': True, 'city': nxt_city, 'index': nxt_idx, 'count': len(cities)}

    if action == 'weather_suite.set_city':
        raw = args.get('text') or args.get('city') or dropped_text or ''
        city = _clean_city_name(raw)
        if not city:
            return {'ok': False, 'error': 'Enter a city name (1–40 characters).'}
        added = _remember_custom_city(state, city)
        state['active_city'] = city
        return {'ok': True, 'city': city, 'added': added}

    if action == 'weather_suite.select_city':
        cities = _city_list(settings, state)
        if 'index' in args and isinstance(args['index'], int):
            idx = args['index'] % len(cities)
            city = cities[idx]
            state['active_city'] = city
            return {'ok': True, 'city': city, 'index': idx}
        city = _clean_city_name(args.get('city') or args.get('text') or '')
        if not city:
            return {'ok': False, 'error': 'City name is required.'}
        _remember_custom_city(state, city)
        state['active_city'] = city
        return {'ok': True, 'city': city}

    return None
