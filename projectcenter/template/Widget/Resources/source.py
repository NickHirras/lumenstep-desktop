# SPDX-License-Identifier: GPL-2.0-or-later
"""Data for the widget. It runs once per refresh in a sandbox with no network.

load(ctx) returns the values that widget.json reads as $name. The tide is a
simple cosine model from one known high water. Do not use it for navigation.
"""
import math
from datetime import datetime

PERIOD = 12.42  # hours between high tides


def number(value, fallback):
    try:
        result = float(value)
    except (TypeError, ValueError):
        return fallback
    return result if math.isfinite(result) else fallback


def load(ctx):
    try:
        high = datetime.strptime(str(ctx.settings.get('high_water', '')).strip(), '%H:%M')
    except ValueError:
        return None  # Shows the "empty" message.
    try:
        now = datetime.fromisoformat(ctx.now_iso)
    except ValueError:
        now = datetime.now()
    hours = now.hour + now.minute / 60
    since = (hours - high.hour - high.minute / 60) % PERIOD
    tidal_range = max(0.0, number(ctx.settings.get('range_m'), 2.4))

    def height(offset):
        return round(tidal_range / 2 * (1 + math.cos(2 * math.pi * (since + offset) / PERIOD)), 1)

    rising = since > PERIOD / 2
    until = PERIOD - since if rising else PERIOD / 2 - since
    minutes = round(until * 60)

    # Day length from the latitude and the sun's declination.
    latitude = math.radians(max(-65.0, min(65.0, number(ctx.settings.get('latitude'), 42))))
    day = now.timetuple().tm_yday
    declination = math.radians(-23.44) * math.cos(2 * math.pi * (day + 10) / 365)
    daylight = 24 / math.pi * math.acos(-math.tan(latitude) * math.tan(declination))
    light = round(daylight * 60)

    return {
        'station': str(ctx.settings.get('station') or 'Tide'),
        'height': f'{height(0):.1f}',
        'trend': 'Rising tide' if rising else 'Falling tide',
        'next_tide': f'{"High" if rising else "Low"} water in {minutes // 60} h {minutes % 60} m',
        'daylight_pct': round(daylight / 24 * 100),
        'daylight': f'{light // 60} h {light % 60} m sun',
        'history': [height(offset) for offset in range(-12, 1, 2)],
    }
