# SPDX-License-Identifier: GPL-2.0-or-later
"""Placement for managed text inference. Profiles supply numbers, never launch options."""
import json
import math
import os
import stat
import tempfile
from pathlib import Path

import local_metrics

MODES = ('automatic', 'performance', 'balanced', 'battery', 'gpu-free')
_TIMES = {'startup', 'cold_first', 'cold_total', 'warm_first', 'warm_total'}
_FIELDS = _TIMES | {'tokens_per_second', 'ram_mib', 'vram_mib', 'package_j'}


def _private_text(path, limit):
    try:
        info = path.lstat()
        if (stat.S_ISREG(info.st_mode) and info.st_uid == os.getuid()
                and not info.st_mode & 0o022 and info.st_size <= limit):
            return path.read_text().strip()
    except (OSError, UnicodeError):
        pass
    return ''


def preference(root):
    mode = _private_text(root/'performance', 32)
    return mode if mode in MODES else 'automatic'


def save(path, text):
    with tempfile.NamedTemporaryFile('w', dir=path.parent, delete=False) as out:
        staged = Path(out.name)
        try:
            out.write(text)
            out.flush()
            os.replace(staged, path)
        finally:
            staged.unlink(missing_ok=True)


def results(profile, devices):
    """An empty row records a failed trial. Reject partial or malformed profiles."""
    try:
        data = json.loads(_private_text(profile, 65536))
        if not isinstance(data, dict) or data.keys() != {d.id for d in devices}:
            return {}
        for row in data.values():
            if not isinstance(row, dict):
                return {}
            if not row:
                continue
            if not _TIMES <= row.keys() <= _FIELDS:
                return {}
            if any(type(v) not in (int, float) or not 0 <= v < 1e9 for v in row.values()):
                return {}
            if any(not 0 < row[k + '_first'] <= row[k + '_total'] for k in ('cold', 'warm')):
                return {}
        return data
    except (ValueError, RecursionError):
        return {}


def latency(row):
    # One cold and two warm short requests. Include compilation in the cold turn.
    if not row:
        return math.inf
    return row['startup'] + row['cold_total'] + 2 * row['warm_total']


def fastest(data):
    return min((key for key, row in data.items() if row), key=lambda key: latency(data[key]), default=None)


def candidates(devices, data, mode, *, on_ac, saver, pressure, grammar):
    """Rank only at a turn boundary. An experimental backend must win Optimize."""
    winner = fastest(data)
    choices = [d for d in devices if (not d.requires_optimization or d.id == winner)
               and not (grammar and d.fastflow)]
    if mode == 'gpu-free':
        return [d for d in choices if d.id == 'cpu']
    conserve = saver or mode == 'battery' or (mode == 'automatic' and not on_ac)
    # Package energy misses discrete graphics and isn't whole-system energy.
    # Avoid powering an accelerator when conserving, without claiming a saving.
    if conserve:
        choices.sort(key=lambda d: (not data.get(d.id), d.id != 'cpu', latency(data.get(d.id))))
        return choices

    # For longer answers compare warm generation rates, when all successful
    # candidates report them. Never mix rates and elapsed times in one ranking.
    rates = all(data[d.id].get('tokens_per_second') for d in choices if data.get(d.id))

    def rank(device):
        row = data.get(device.id, {})
        elapsed = latency(row)
        busy = (device.backend in ('vulkan', 'adreno') and mode != 'performance'
                and (local_metrics.gpu_busy(device.node) or 0) >= 80)
        if pressure:
            return (not row, row.get('ram_mib', math.inf), busy, elapsed)
        if mode == 'performance' and row:
            sustained = -row['tokens_per_second'] if rates else row['warm_total']
            return (False, sustained, row['warm_first'], elapsed)
        if mode == 'balanced':
            # Within 25% of the fastest time, spare graphics memory. Before
            # calibration use CPU, as there is no evidence offload will help.
            if not winner:
                return (device.id != 'cpu',)
            close = elapsed <= latency(data[winner]) * 1.25
            vram = 0 if device.id == 'cpu' else row.get('vram_mib', math.inf)
            return (not row, busy, not close, vram if close else 0, elapsed)
        return (not row, busy, elapsed)

    return sorted(choices, key=rank)


def describe(device, row):
    if not row:
        return f'{device.label} · Test failed'

    def measurement(key, unit, digits=0):
        return f'{row[key]:.{digits}f} {unit}' if key in row else 'unavailable'
    cold = row['startup'] + row['cold_first']
    return (f"{device.label} · Startup {row['startup']:.2f} s · First token {cold:.2f} s cold, "
            f"{row['warm_first']:.2f} s warm · Speed {measurement('tokens_per_second', 'tokens/s', 1)} · "
            f"RAM {measurement('ram_mib', 'MiB')} · VRAM {measurement('vram_mib', 'MiB')} · "
            f"Package energy {measurement('package_j', 'J', 2)}")
