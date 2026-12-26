# SPDX-License-Identifier: GPL-2.0-or-later
"""Live weather for the `weather.forecast` widget source.

The broker fetches both addresses below through its own allowlisted fetcher, so this module
only builds URLs and turns the answers into the fields a widget binds. Weather data by
Open-Meteo.com (CC BY 4.0), which needs no account or key.
"""
from __future__ import annotations

import json
import locale
import os
import re
from datetime import date
from typing import Any, Callable
from urllib.parse import urlencode

import clock_format

SOURCE = 'weather.forecast'
GEOCODING_HOST = 'geocoding-api.open-meteo.com'
FORECAST_HOST = 'api.open-meteo.com'
HOSTS = (GEOCODING_HOST, FORECAST_HOST)
REFRESH_SECONDS = 1800
FORECAST_DAYS = 6
UNITS = ('auto', 'fahrenheit', 'celsius')
EMPTY = 'Right-click and choose Flip to set a place.'   # or My place, set once in System Settings
# Countries whose forecasts are read in Fahrenheit.
FAHRENHEIT_COUNTRIES = frozenset({'US', 'BS', 'BZ', 'KY', 'PW', 'FM', 'MH', 'LR'})

US_STATES = {
    'al': 'Alabama', 'ak': 'Alaska', 'az': 'Arizona', 'ar': 'Arkansas', 'ca': 'California', 'co': 'Colorado',
    'ct': 'Connecticut', 'de': 'Delaware', 'dc': 'District of Columbia', 'fl': 'Florida', 'ga': 'Georgia',
    'hi': 'Hawaii', 'id': 'Idaho', 'il': 'Illinois', 'in': 'Indiana', 'ia': 'Iowa', 'ks': 'Kansas',
    'ky': 'Kentucky', 'la': 'Louisiana', 'me': 'Maine', 'md': 'Maryland', 'ma': 'Massachusetts',
    'mi': 'Michigan', 'mn': 'Minnesota', 'ms': 'Mississippi', 'mo': 'Missouri', 'mt': 'Montana',
    'ne': 'Nebraska', 'nv': 'Nevada', 'nh': 'New Hampshire', 'nj': 'New Jersey', 'nm': 'New Mexico',
    'ny': 'New York', 'nc': 'North Carolina', 'nd': 'North Dakota', 'oh': 'Ohio', 'ok': 'Oklahoma',
    'or': 'Oregon', 'pa': 'Pennsylvania', 'ri': 'Rhode Island', 'sc': 'South Carolina', 'sd': 'South Dakota',
    'tn': 'Tennessee', 'tx': 'Texas', 'ut': 'Utah', 'vt': 'Vermont', 'va': 'Virginia', 'wa': 'Washington',
    'wv': 'West Virginia', 'wi': 'Wisconsin', 'wy': 'Wyoming',
}

# WMO weather interpretation codes: (description, symbol by day, symbol by night).
_CONDITIONS: dict[int, tuple[str, str, str]] = {
    0: ('Clear', 'sun', 'moon'),
    1: ('Mostly clear', 'sun', 'moon'),
    2: ('Partly cloudy', 'cloud-sun', 'cloud'),
    3: ('Cloudy', 'cloud', 'cloud'),
    45: ('Fog', 'fog', 'fog'),
    48: ('Freezing fog', 'fog', 'fog'),
    51: ('Light drizzle', 'rain', 'rain'),
    53: ('Drizzle', 'rain', 'rain'),
    55: ('Heavy drizzle', 'rain', 'rain'),
    56: ('Freezing drizzle', 'rain', 'rain'),
    57: ('Freezing drizzle', 'rain', 'rain'),
    61: ('Light rain', 'rain', 'rain'),
    63: ('Rain', 'rain', 'rain'),
    65: ('Heavy rain', 'rain', 'rain'),
    66: ('Freezing rain', 'rain', 'rain'),
    67: ('Freezing rain', 'rain', 'rain'),
    71: ('Light snow', 'snow', 'snow'),
    73: ('Snow', 'snow', 'snow'),
    75: ('Heavy snow', 'snow', 'snow'),
    77: ('Snow grains', 'snow', 'snow'),
    80: ('Light showers', 'rain', 'rain'),
    81: ('Showers', 'rain', 'rain'),
    82: ('Heavy showers', 'rain', 'rain'),
    85: ('Snow showers', 'snow', 'snow'),
    86: ('Heavy snow showers', 'snow', 'snow'),
    95: ('Thunderstorm', 'storm', 'storm'),
    96: ('Thunderstorm with hail', 'storm', 'storm'),
    99: ('Thunderstorm with hail', 'storm', 'storm'),
}
SYMBOLS = frozenset(symbol for _, day, night in _CONDITIONS.values() for symbol in (day, night))

_PLACE_STOP = re.compile(
    r'\s+(?:for (?:the|this|today|tomorrow|next)|over the|this (?:week|weekend)|next \d|today|tomorrow|tonight|right now|'
    r'with|and|as (?:a|an)|every|in (?:celsius|fahrenheit|metric|imperial)|please)\b.*$', re.IGNORECASE)
_NOT_A_PLACE = re.compile(
    r'^(?:my (?:location|area|city|town|place)|here|me|us|where i (?:am|live)|(?:the |my )?current location|'
    r'an? (?:area|city|place|location)|the (?:week|weekend|day)|today|tomorrow|now)$', re.IGNORECASE)


# Words of a request or an instruction. A phrase holding one is not a place: "I would like a", "make it bigger".
_REQUEST_WORDS = re.compile(
    r'\b(?:i|me|we|you|would|like|want|need|can|could|please|show|make|add|remove|change|set|put|move|turn|switch|give|'
    r'get|create|build|display|hide|delete|undo|bigger|smaller|small|wide|large|colou?r|font|text|icons?|size|layout|'
    r'style|rename|title|widget|current|local|daily|weekly|hourly|live|days?|hours?|wind|humidity|rain|celsius|'
    r'fahrenheit|metric|imperial|it|this|that|more|less|why|what|how|yes|no|ok|okay|thanks?)\b', re.IGNORECASE)


# Words that lead up to a place without being one: "A weather widget", "today's forecast".
_FILLER = re.compile(
    r"\b(?:an?|the|my|our|some|any|simple|basic|nice|new|one|good|great|quick|today(?:'|’)?s?|tomorrow(?:'|’)?s?|"
    r"tonight(?:'|’)?s?|week(?:'|’)?s?|weekend(?:'|’)?s?|weekly|(?:\d+|two|three|five|seven|ten)[- ]day|outside|"
    r"extended|detailed|desktop|just|only)\b", re.IGNORECASE)


def _names_nothing(phrase: str) -> bool:
    return not re.search(r'[^\W\d_]', _FILLER.sub('', phrase))


class WeatherError(Exception):
    """A problem the owner can fix, shown on the face of the widget."""


def condition(code: Any, is_day: bool = True) -> tuple[str, str]:
    """Return the words and symbol for a WMO weather code."""
    try:
        words, day, night = _CONDITIONS[int(code)]
    except (KeyError, TypeError, ValueError):
        return 'Weather unavailable', 'cloud'
    return words, day if is_day else night


def default_units(env: dict[str, str] | None = None) -> str:
    """Fahrenheit where the user's region reads temperatures that way, otherwise Celsius."""
    e = os.environ if env is None else env
    tags = [e.get(name, '') for name in ('LC_ALL', 'LC_MEASUREMENT', 'LANG')]
    if env is None:
        # The country chosen under Formats in System Settings comes before the session's own.
        tags.insert(1, clock_format.account_formats().get('LC_MEASUREMENT', ''))
        try:
            tags.append(locale.getlocale()[0] or '')
        except (TypeError, ValueError):
            pass
    for tag in tags:
        match = re.match(r'[A-Za-z]{2,3}[_-]([A-Za-z]{2})\b', tag or '')
        if match:
            return 'fahrenheit' if match.group(1).upper() in FAHRENHEIT_COUNTRIES else 'celsius'
    return 'celsius'


def effective_units(raw: Any) -> str:
    choice = str(raw or 'auto').strip().lower()
    if choice.startswith('f'):
        return 'fahrenheit'
    if choice.startswith('c'):
        return 'celsius'
    return default_units()


def units_from_prompt(text: str) -> str | None:
    low = (text or '').lower()
    if re.search(r'\b(?:celsius|centigrade|metric)\b|°\s*c\b', low):
        return 'celsius'
    if re.search(r'\b(?:fahrenheit|imperial)\b|°\s*f\b', low):
        return 'fahrenheit'
    return None


_HERE = re.compile(
    r"\b(?:my (?:location|area|city|town|place|home|neighbou?rhood)|here|where i (?:am|live)|(?:my )?current location|"
    r'local(?:ly)?|near ?me|nearby|outside|at home)\b', re.IGNORECASE)


def means_here(text: str) -> bool:
    """Whether a request asks for wherever the owner is: "my area", "here", "local weather"."""
    return _HERE.search(text or '') is not None


def _clean_place(raw: str) -> str:
    place = _PLACE_STOP.sub('', raw.strip())
    place = re.sub(r'^(?:the city of|the town of|downtown)\s+', '', place, flags=re.IGNORECASE)
    place = place.strip(' \t.,;:!?"\'“”')
    if not place or len(place) > 60 or _NOT_A_PLACE.match(place) or not re.search(r'[^\W\d_]', place):
        return ''
    return place


def place_from_prompt(text: str) -> str:
    """Find the place in a request such as "weather and forecast for Cedar Falls, IA"."""
    prompt = ' '.join((text or '').split())
    patterns = (
        r"\bi(?:'|’)?m (?:in|near|at) (.+)$",
        r'\bi am (?:in|near|at) (.+)$',
        r'\bi live (?:in|near) (.+)$',
        r'\b(?:weather|forecast|temperature|conditions)\b.*\b(?:this|the|next) (?:week|weekend) (?:in|for|at|near) (.+)$',
        r'\b(?:weather|forecast|temperature|conditions)\b.*?\b(?:in|for|at|near|around) (.+)$',
        r'\b(?:in|for|at|near|around) (.+?)\s+(?:weather|forecast)\b',
        r'^(.+?)\s+(?:weather|forecast)\b',
    )
    for pattern in patterns:
        for match in re.finditer(pattern, prompt, re.IGNORECASE):
            raw = match.group(1)
            # "for my location, I'm in Dubuque" names the place after the comma.
            for candidate in (raw, *reversed(re.split(r',\s*', raw))) if _NOT_A_PLACE.match(
                    re.split(r',', raw)[0].strip()) else (raw,):
                place = _clean_place(candidate)
                # A place named before the word, as in "Lisbon weather", is a few words and nothing else.
                leading = pattern.startswith('^')
                if not place or _names_nothing(place):
                    continue
                if not (_REQUEST_WORDS.search(place) if leading else re.match(
                        r'(?:show|give|make|create|add|display|what|how)\b', place, re.IGNORECASE)):
                    return place
    return ''


def bare_place(text: str) -> str:
    """A short reply that is only a place, such as "Chicago" or "in Cedar Falls, IA"."""
    prompt = ' '.join((text or '').split())
    match = re.fullmatch(r"(?:(?:it(?:'|’)?s|use|try|set (?:it|the location) to|change (?:it|the location) to|"
                         r"i(?:'|’)?m in|in|for|at|near)\s+)?(.+)", prompt, re.IGNORECASE)
    if not match or len(prompt.split()) > 6:
        return ''
    place = match.group(1)
    if _REQUEST_WORDS.search(place) or _names_nothing(place):
        return ''
    place = _clean_place(place)
    return place.title() if place.islower() else place


def split_place(text: str) -> tuple[str, list[str]]:
    """Split "Cedar Falls, IA" into the name to search and the hints that pick one result."""
    parts = [part.strip() for part in str(text or '').split(',') if part.strip()]
    if not parts:
        return '', []
    return parts[0], [part.lower() for part in parts[1:]]


def geocoding_url(name: str) -> str:
    query = urlencode({'name': name, 'count': 10, 'language': 'en', 'format': 'json'})
    return f'https://{GEOCODING_HOST}/v1/search?{query}'


def forecast_url(latitude: float, longitude: float, units: str) -> str:
    fahrenheit = units == 'fahrenheit'
    query = urlencode({
        'latitude': f'{latitude:.4f}',
        'longitude': f'{longitude:.4f}',
        'current': 'temperature_2m,apparent_temperature,weather_code,is_day,wind_speed_10m,relative_humidity_2m',
        'daily': 'weather_code,temperature_2m_max,temperature_2m_min,precipitation_probability_max',
        'forecast_days': FORECAST_DAYS,
        'timezone': 'auto',
        'temperature_unit': 'fahrenheit' if fahrenheit else 'celsius',
        'wind_speed_unit': 'mph' if fahrenheit else 'kmh',
    })
    return f'https://{FORECAST_HOST}/v1/forecast?{query}'


def _hint_matches(hint: str, result: dict[str, Any]) -> bool:
    region = str(result.get('admin1') or '').lower()
    country = str(result.get('country') or '').lower()
    code = str(result.get('country_code') or '').lower()
    if hint in (region, country, code):
        return True
    if US_STATES.get(hint, '').lower() == region and code == 'us':
        return True
    return hint in ('usa', 'u.s.', 'u.s.a.', 'united states of america') and code == 'us' or (
        hint in ('uk', 'u.k.', 'england', 'britain', 'great britain') and code == 'gb')


def pick_place(results: Any, hints: list[str]) -> dict[str, Any] | None:
    """Choose the result every hint agrees with. Without hints the service's first answer stands."""
    found = [r for r in results if isinstance(r, dict) and r.get('latitude') is not None] if isinstance(
        results, list) else []
    for result in found:
        if all(_hint_matches(hint, result) for hint in hints):
            return result
    return None


def place_label(result: dict[str, Any]) -> tuple[str, str]:
    name = str(result.get('name') or '')
    region = str(result.get('admin1') or '')
    country = str(result.get('country') or '')
    detail = ', '.join(part for part in (region if region != name else '', country) if part)
    return name, detail


def _degrees(value: Any) -> str:
    try:
        return f'{round(float(value)):d}°'.replace('-0°', '0°')
    except (TypeError, ValueError):
        return '—'


def _day_name(iso_day: str, today: str) -> str:
    if iso_day == today:
        return 'Today'
    try:
        return date.fromisoformat(iso_day).strftime('%a')
    except ValueError:
        return iso_day


def build_data(place: dict[str, Any], forecast: dict[str, Any], units: str) -> dict[str, Any]:
    """Turn one forecast answer into the fields a widget binds."""
    current = forecast.get('current') if isinstance(forecast.get('current'), dict) else {}
    daily = forecast.get('daily') if isinstance(forecast.get('daily'), dict) else {}
    if current.get('temperature_2m') is None:
        raise ValueError('The forecast has no current reading.')
    words, symbol = condition(current.get('weather_code'), bool(current.get('is_day', 1)))
    days_iso = [str(day) for day in daily.get('time') or []]
    highs, lows = daily.get('temperature_2m_max') or [], daily.get('temperature_2m_min') or []
    codes, rain = daily.get('weather_code') or [], daily.get('precipitation_probability_max') or []
    today = str(current.get('time') or '')[:10] or (days_iso[0] if days_iso else '')
    days = []
    for index, iso_day in enumerate(days_iso[:FORECAST_DAYS]):
        if index >= len(highs) or index >= len(lows):
            break
        day_words, day_symbol = condition(codes[index] if index < len(codes) else None)
        days.append({
            'title': _day_name(iso_day, today),
            'detail': f'{_degrees(highs[index])} {_degrees(lows[index])}',
            'icon': day_symbol,
            'summary': day_words,
        })
    name, detail = place_label(place)
    speed = 'mph' if units == 'fahrenheit' else 'km/h'
    wind = current.get('wind_speed_10m')
    humidity = current.get('relative_humidity_2m')
    chance = rain[0] if rain and rain[0] is not None else None
    data = {
        'location': name,
        'region': detail,
        'temp': _degrees(current.get('temperature_2m')),
        'condition': words,
        'icon': symbol,
        'feels': f"Feels like {_degrees(current.get('apparent_temperature'))}",
        'high': _degrees(highs[0]) if highs else '—',
        'low': _degrees(lows[0]) if lows else '—',
        'high_low': f"H {_degrees(highs[0])}  L {_degrees(lows[0])}" if highs and lows else '',
        'wind': f'Wind {round(float(wind)):d} {speed}' if wind is not None else '',
        'humidity': f'Humidity {round(float(humidity)):d}%' if humidity is not None else '',
        'rain': f'Rain {round(float(chance)):d}%' if chance is not None else '',
        'days': days,
        'later': days[1:],
        'unit': '°F' if units == 'fahrenheit' else '°C',
    }
    return data


def resolve(settings: dict[str, Any], state: dict[str, Any], fetch: Callable[[str], str],
            home: dict[str, Any] | None = None) -> tuple[dict[str, Any] | None, dict[str, Any]]:
    """Look up the place once, then read its forecast. `fetch` is the broker's allowlisted GET.

    With no place set on the widget it shows `home`, the owner's My place, which needs no lookup.
    Returns the widget data and the state to keep. No place at all returns no data, so the card
    shows its empty message. Network failures propagate so the broker can keep the last reading.
    """
    query = ' '.join(str(settings.get('location') or '').split())
    units = effective_units(settings.get('units'))
    place = state.get('place') if isinstance(state.get('place'), dict) else None
    if not query:
        state = {key: value for key, value in state.items() if key != 'place'}
        if not home:
            return None, state
        place = {'name': str(home.get('name') or ''), 'admin1': str(home.get('region') or ''),
                 'country': str(home.get('country') or ''),
                 'latitude': float(home['latitude']), 'longitude': float(home['longitude'])}
    elif not place or place.get('query') != query.lower():
        name, hints = split_place(query)
        try:
            answer = json.loads(fetch(geocoding_url(name)))
        except ValueError as exc:
            raise ValueError('The place lookup returned an unreadable answer.') from exc
        chosen = pick_place(answer.get('results') if isinstance(answer, dict) else None, hints)
        if chosen is None:
            raise WeatherError(f'Couldn’t find “{query}”. Check the spelling on the back.')
        place = {
            'query': query.lower(),
            'name': str(chosen.get('name') or name),
            'admin1': str(chosen.get('admin1') or ''),
            'country': str(chosen.get('country') or ''),
            'latitude': float(chosen['latitude']),
            'longitude': float(chosen['longitude']),
        }
    try:
        forecast = json.loads(fetch(forecast_url(place['latitude'], place['longitude'], units)))
    except ValueError as exc:
        raise ValueError('The forecast returned an unreadable answer.') from exc
    if not isinstance(forecast, dict):
        raise ValueError('The forecast returned an unreadable answer.')
    return build_data(place, forecast, units), {**state, 'place': place} if query else state


def sample(location: str = '') -> dict[str, Any]:
    """Stand-in readings for previews and layout checks. Never shown on a placed widget."""
    name, hints = split_place(location or 'Lisbon')
    region = US_STATES.get(hints[0], hints[0].title()) if hints else ('Portugal' if not location else '')
    days = [
        {'title': 'Today', 'detail': '64° 52°', 'icon': 'cloud-sun', 'summary': 'Partly cloudy'},
        {'title': 'Thu', 'detail': '66° 54°', 'icon': 'sun', 'summary': 'Clear'},
        {'title': 'Fri', 'detail': '61° 55°', 'icon': 'rain', 'summary': 'Rain'},
        {'title': 'Sat', 'detail': '59° 50°', 'icon': 'cloud', 'summary': 'Cloudy'},
        {'title': 'Sun', 'detail': '63° 51°', 'icon': 'sun', 'summary': 'Mostly clear'},
        {'title': 'Mon', 'detail': '65° 53°', 'icon': 'cloud-sun', 'summary': 'Partly cloudy'},
    ]
    return {
        'location': name, 'region': region, 'temp': '61°', 'condition': 'Partly cloudy', 'icon': 'cloud-sun',
        'feels': 'Feels like 59°', 'high': '64°', 'low': '52°', 'high_low': 'H 64°  L 52°',
        'wind': 'Wind 8 mph', 'humidity': 'Humidity 62%', 'rain': 'Rain 10%',
        'days': days, 'later': days[1:], 'unit': '°F',
    }


def bundle(location: str = '', units: str = 'auto') -> dict[str, Any]:
    """The ready-made Weather widget: no script, one place setting and a five-day outlook."""
    name = split_place(location)[0]
    return {
        'widget': 1,
        'name': f'{name} Weather' if name else 'Weather',
        'description': 'Current conditions and a five-day forecast for a place you choose.',
        'sizes': ['small', 'medium', 'large', 'wide'],
        'preferred_size': 'medium',
        'source': {'type': SOURCE, 'refresh_seconds': REFRESH_SECONDS},
        'grants': {'hosts': list(HOSTS)},
        'settings': {
            'location': {'type': 'text', 'label': 'Place', 'default': location},
            'units': {'type': 'choice', 'label': 'Units', 'default': units if units in UNITS else 'auto',
                      'options': list(UNITS)},
        },
        'sample': sample(location),
        'empty': EMPTY,
        'view': {
            'type': 'column',
            'gap': 6,
            'children': [
                {'type': 'row', 'gap': 12, 'align': 'top', 'keep': 1, 'children': [
                    {'type': 'column', 'gap': 2, 'keep': 1, 'children': [
                        {'type': 'text', 'text': '$location', 'role': 'medium', 'tone': 'secondary', 'keep': 1},
                        {'type': 'row', 'gap': 8, 'keep': 1, 'children': [
                            {'type': 'symbol', 'name': '$icon', 'size': 32, 'tone': 'accent', 'keep': 1},
                            {'type': 'number', 'value': '$temp', 'role': 'display', 'tone': 'ink', 'keep': 1},
                        ]},
                        {'type': 'text', 'text': '$condition', 'role': 'medium', 'tone': 'ink', 'keep': 1},
                        {'type': 'text', 'text': '$high_low', 'role': 'caption', 'tone': 'secondary', 'keep': 2},
                    ]},
                    {'type': 'list', 'items': '$later', 'max': 4, 'emptyText': 'No forecast yet',
                     'sizes': ['medium', 'wide'], 'keep': 1},
                ]},
                {'type': 'row', 'gap': 8, 'sizes': ['large'], 'keep': 3, 'children': [
                    {'type': 'text', 'text': '$feels', 'role': 'caption', 'tone': 'secondary', 'keep': 3},
                    {'type': 'text', 'text': '$wind', 'role': 'caption', 'tone': 'secondary', 'keep': 3},
                    {'type': 'text', 'text': '$rain', 'role': 'caption', 'tone': 'secondary', 'keep': 3},
                ]},
                {'type': 'list', 'items': '$later', 'max': 5, 'emptyText': 'No forecast yet',
                 'sizes': ['large'], 'keep': 2},
            ],
        },
    }


# ---------------------------------------------------------------------------
# Weather glyphs. One description in a unit square, painted by both the Cairo
# and the AppKit renderer, so a symbol looks the same in a preview and on a card.
#   ['c', cx, cy, r]                         stroked circle
#   ['d', cx, cy, r]                         filled dot
#   ['l', x1, y1, x2, y2]                    line
#   ['p', closed, [segment, ...]]            path of ['m', x, y], ['l', x, y] and
#                                            ['a', cx, cy, r, from°, to°] (angles grow clockwise on screen)
# ---------------------------------------------------------------------------

def _rays(cx: float, cy: float, inner: float, outer: float, angles: tuple[int, ...]) -> list[list[Any]]:
    import math
    return [['l', round(cx + inner * math.cos(math.radians(a)), 4), round(cy + inner * math.sin(math.radians(a)), 4),
             round(cx + outer * math.cos(math.radians(a)), 4), round(cy + outer * math.sin(math.radians(a)), 4)]
            for a in angles]


def _cloud(scale: float = 1.0, dx: float = 0.0, dy: float = 0.0) -> list[Any]:
    def at(x: float, y: float) -> tuple[float, float]:
        return round(dx + scale * x, 4), round(dy + scale * y, 4)

    def bump(cx: float, cy: float, r: float, start: int, end: int) -> list[Any]:
        return ['a', *at(cx, cy), round(scale * r, 4), start, end]

    # Base line, then the right, top and left bumps traced anticlockwise back to the start.
    return ['p', True, [['m', *at(0.28, 0.74)], ['l', *at(0.72, 0.74)],
                        bump(0.72, 0.59, 0.15, 90, -90), bump(0.50, 0.46, 0.22, -10, -170),
                        bump(0.28, 0.59, 0.15, -90, -270)]]


def _crescent() -> list[Any]:
    import math
    (ox, oy, orad), (ix, iy, irad) = (0.48, 0.52, 0.33), (0.64, 0.40, 0.28)
    dist = math.hypot(ix - ox, iy - oy)
    along = (orad ** 2 - irad ** 2 + dist ** 2) / (2 * dist)
    half = math.sqrt(max(0.0, orad ** 2 - along ** 2))
    mx, my = ox + along * (ix - ox) / dist, oy + along * (iy - oy) / dist
    points = [(mx + sign * half * (iy - oy) / dist, my - sign * half * (ix - ox) / dist) for sign in (1, -1)]

    def angle(cx: float, cy: float, point: tuple[float, float]) -> float:
        return math.degrees(math.atan2(point[1] - cy, point[0] - cx))

    start, end = angle(ox, oy, points[1]), angle(ox, oy, points[0])
    if end < start:
        end += 360
    inner_start, inner_end = angle(ix, iy, points[0]), angle(ix, iy, points[1])
    if inner_end > inner_start:
        inner_end -= 360
    return ['p', True, [['m', round(points[1][0], 4), round(points[1][1], 4)],
                        ['a', ox, oy, orad, round(start, 2), round(end, 2)],
                        ['a', ix, iy, irad, round(inner_start, 2), round(inner_end, 2)]]]


_SMALL_CLOUD = (0.9, 0.05, -0.06)
GLYPHS: dict[str, list[list[Any]]] = {
    'sun': [['c', 0.5, 0.5, 0.19], *_rays(0.5, 0.5, 0.31, 0.43, tuple(range(0, 360, 45)))],
    'moon': [_crescent()],
    'cloud': [_cloud()],
    'cloud-sun': [['c', 0.70, 0.33, 0.12], *_rays(0.70, 0.33, 0.19, 0.27, (180, 225, 270, 315, 0, 45)),
                  _cloud(0.8, 0.0, 0.2)],
    'rain': [_cloud(*_SMALL_CLOUD), ['l', 0.36, 0.72, 0.31, 0.88], ['l', 0.53, 0.72, 0.48, 0.88],
             ['l', 0.70, 0.72, 0.65, 0.88]],
    'snow': [_cloud(*_SMALL_CLOUD), ['d', 0.33, 0.80, 0.055], ['d', 0.51, 0.87, 0.055], ['d', 0.69, 0.80, 0.055]],
    'storm': [_cloud(*_SMALL_CLOUD), ['p', False, [['m', 0.56, 0.66], ['l', 0.44, 0.80], ['l', 0.56, 0.80],
                                                    ['l', 0.46, 0.96]]]],
    'fog': [['l', 0.18, 0.34, 0.74, 0.34], ['l', 0.30, 0.50, 0.86, 0.50], ['l', 0.18, 0.66, 0.70, 0.66],
            ['l', 0.34, 0.82, 0.82, 0.82]],
}
