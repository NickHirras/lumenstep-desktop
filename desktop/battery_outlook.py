# SPDX-License-Identifier: GPL-2.0-or-later
"""Time left on a device's battery, learned from the device's own readings.

docs/hig/README.md, Device batteries: no device says how long it will last, so
an estimate is shown only once the device's readings have earned one. The
memory is the caller's per-device `entry`, which it saves as JSON. Of the
current run, discharging or charging, `entry['history']` keeps where it started
and the latest point where the level moved on. Times are seconds since the
epoch and are always passed in.
"""
import math

# docs/hig/tokens.json, power.
DEVICE_ESTIMATE_FALL_PERCENT = 10
DEVICE_ESTIMATE_DAYS = 3
DEVICE_ESTIMATE_RISE_PERCENT = 5

JITTER_PERCENT = 1          # A level that steps back by this much is the same run.
LONGEST_CHARGE = 12 * 3600  # A slower charge than this is not worth a figure.
DAY = 86400


def _number(value):
    return type(value) in (int, float) and math.isfinite(value)


def _percent(value):
    return type(value) is int and 0 <= value <= 100


def _history(entry):
    """The stored run, or None where there is none or it makes no sense."""
    history = entry.get('history')
    if not isinstance(history, dict) or history.get('run') not in ('down', 'up'):
        return None
    for point in (history.get('start'), history.get('last')):
        if not (isinstance(point, list) and len(point) == 2
                and _number(point[0]) and _percent(point[1])):
            return None
    return history if history['start'][0] <= history['last'][0] else None


def note(entry: dict, now: float, capacity: int | None, charging: bool | None) -> bool:
    """Record a live, measured reading. True if `entry` changed."""
    if not _percent(capacity) or not _number(now):
        return False
    run = 'up' if charging is True else 'down'
    history = _history(entry)
    if history and history['run'] == run and now >= history['last'][0]:
        gain = capacity - history['last'][1]
        if run == 'down':
            gain = -gain
        if gain > 0:
            history['last'] = [now, capacity]
            return True
        if gain >= -JITTER_PERCENT:
            return False
    entry['history'] = {'run': run, 'start': [now, capacity], 'last': [now, capacity]}
    return True


def _days_left(days):
    if days < 1:
        return 'Less than a day left'
    if days < 14:
        whole = int(days + 0.5)
        if whole < 14:
            return f'About {whole} day{"" if whole == 1 else "s"} left'
    weeks = max(2, int(days // 7))
    return f'About {weeks} weeks left' if weeks <= 8 else 'More than 2 months left'


def _until_full(seconds):
    minutes = max(5, 5 * int(seconds / 300 + 0.5))
    hours, minutes = divmod(minutes, 60)
    words = [f'{hours} hr'] if hours else []
    if minutes:
        words.append(f'{minutes} min')
    return f'About {" ".join(words)} until full'


def phrase(entry: dict, now: float, capacity: int | None, charging: bool | None) -> str:
    """The estimate to show beside this reading, or '' where none is earned."""
    history = _history(entry)
    run = 'up' if charging is True else 'down'
    if not history or history['run'] != run or not _percent(capacity) or not _number(now):
        return ''
    since, first = history['start']
    elapsed = now - since
    if now < history['last'][0] or elapsed <= 0:
        return ''
    if run == 'down':
        fall = first - capacity
        if fall < DEVICE_ESTIMATE_FALL_PERCENT or elapsed < DEVICE_ESTIMATE_DAYS * DAY:
            return ''
        return _days_left(capacity * elapsed / fall / DAY)
    rise = capacity - first
    if rise < DEVICE_ESTIMATE_RISE_PERCENT or capacity >= 100:
        return ''
    seconds = (100 - capacity) * elapsed / rise
    return _until_full(seconds) if seconds <= LONGEST_CHARGE else ''
