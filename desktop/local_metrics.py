# SPDX-License-Identifier: GPL-2.0-or-later
"""Read optional Linux resource samples on demand, without opening hardware nodes."""

import ctypes
from dataclasses import dataclass, field
import os
from pathlib import Path
import re
import threading
import time

_PROC = Path('/proc')
_POWERCAP = Path('/sys/class/powercap')
_DRM = Path('/sys/class/drm')
_MIB = 1024 ** 2
_PAGE_SIZE = os.sysconf('SC_PAGE_SIZE')
# Conservative guard against a full, invisible wrap in a two-point sample.
# Even a 10 kW CPU package must be unable to traverse the range in the interval.
_MAX_PACKAGE_WATTS = 10_000


def memory_speed(threads=4, size=64 * _MIB, seconds=.15, rounds=3):
    """Copy blocks too large for the processor's caches and return the best rate in GB/s, read plus written.

    Takes about half a second. ctypes releases the interpreter lock while it copies.
    """
    blocks = [(ctypes.create_string_buffer(size), ctypes.create_string_buffer(size)) for _ in range(threads)]
    for block in blocks:
        for half in block:
            ctypes.memset(half, 1, size)  # until written, every page is the same zero page
    best = 0.0
    for _ in range(rounds):
        copies, begin = [0] * threads, time.perf_counter()

        def copy(index):
            source, target = blocks[index]
            while time.perf_counter() - begin < seconds:
                ctypes.memmove(target, source, size)
                copies[index] += 1

        workers = [threading.Thread(target=copy, args=(index,)) for index in range(threads)]
        for worker in workers:
            worker.start()
        for worker in workers:
            worker.join()
        best = max(best, 2 * sum(copies) * size / (time.perf_counter() - begin) / 1e9)
    return best


def _uint(value):
    if not value.isascii() or not value.isdecimal():
        raise ValueError('expected an unsigned decimal')
    return int(value)


def _process(directory):
    try:
        # comm is enclosed in parentheses and can itself contain a closing paren.
        fields = (directory / 'stat').read_bytes().rsplit(b')', 1)[1].split()
        if fields[0] not in (b'Z', b'X', b'x'):
            # PPID, start time and RSS (pages), Linux stat fields 4, 22 and 24.
            return int(fields[1]), int(fields[19]), int(fields[21])
    except (OSError, IndexError, ValueError):
        pass
    return None


def _children(directory):
    try:
        for thread in (directory / 'task').iterdir():
            try:
                for child in (thread / 'children').read_text(encoding='ascii').split():
                    if child.isascii() and child.isdecimal():
                        yield int(child)
            except (OSError, ValueError):
                continue
    except OSError:
        pass


def _size(value):
    fields = value.split()
    units = {'B': 1, 'KiB': 1024, 'MiB': _MIB}
    if len(fields) == 1:
        return _uint(fields[0])
    if len(fields) == 2 and fields[1] in units:
        return _uint(fields[0]) * units[fields[1]]
    raise ValueError('unrecognized DRM memory quantity')


def _vram(directory):
    try:
        for entry in (directory / 'fdinfo').iterdir():
            try:
                fields = dict(line.split(':', 1) for line in entry.read_text(
                    encoding='ascii', errors='replace').splitlines() if line.startswith('drm-')
                    and ':' in line)
                if 'drm-driver' not in fields or 'drm-client-id' not in fields:
                    continue
                value = fields.get('drm-resident-vram', fields.get('drm-memory-vram'))
                if value is not None:
                    key = (fields.get('drm-pdev', '').strip(),
                           _uint(fields['drm-client-id'].strip()))
                    shared = _size(fields.get('drm-shared-vram', '0'))
                    yield key, _size(value), shared > 0
            except (OSError, ValueError):
                continue
    except OSError:
        pass


def memory(pid: int) -> dict:
    """Return available MiB totals for the live worker rooted at Popen.pid.

    RAM sums process RSS once per process. Shared pages can appear in multiple
    RSS values. VRAM sums reported resident bytes once per DRM client, including
    inherited or duplicated fds only once. VRAM is omitted when multiple
    clients report potentially overlapping buffers. Processes can exit or be
    inaccessible during this best-effort sample.
    """
    if type(pid) is not int or pid <= 0:
        return {}
    root = _process(_PROC / str(pid))
    if root is None:
        return {}

    pending = [(pid, root[0], root[1])]
    seen = set()
    resident_pages = 0
    have_rss = False
    clients = {}
    while pending:
        child, parent, started_after = pending.pop()
        if child in seen:
            continue
        directory = _PROC / str(child)
        process = _process(directory)
        if process is None or process[0] != parent or process[1] < started_after:
            continue
        descendants = list(_children(directory))
        vram = list(_vram(directory))
        current = _process(directory)
        if current is None or current[:2] != process[:2]:
            continue
        if child != pid:
            current_parent = _process(_PROC / str(parent))
            if current_parent is None or current_parent[1] != started_after:
                continue
        seen.add(child)
        pending.extend((descendant, child, process[1]) for descendant in descendants)
        if process[2] >= 0:
            resident_pages += process[2]
            have_rss = True
        for key, size, shared in vram:
            old_size, old_shared = clients.get(key, (0, False))
            clients[key] = max(size, old_size), shared or old_shared

    current_root = _process(_PROC / str(pid))
    if current_root is None or current_root[:2] != root[:2]:
        return {}
    result = {}
    if have_rss:
        result['ram_mib'] = resident_pages * _PAGE_SIZE / _MIB
    if clients and (len(clients) == 1 or not any(shared for _, shared in clients.values())):
        result['vram_mib'] = sum(size for size, _ in clients.values()) / _MIB
    return result


@dataclass(frozen=True)
class _Counter:
    identity: tuple
    range_uj: int
    value_uj: int


@dataclass(frozen=True)
class _Energy:
    started_ns: int
    ended_ns: int
    packages: dict = field(repr=False)


def energy() -> _Energy | None:
    """Snapshot readable CPU package powercap counters for a short interval.

    Package counters include other work on the same hardware. They measure
    neither worker energy specifically nor the computer's total energy use.
    """
    started = time.clock_gettime_ns(time.CLOCK_BOOTTIME)
    packages = {}
    try:
        for zone in _POWERCAP.iterdir():
            # The class lists zones at all depths. Only root zones are candidates.
            if not re.fullmatch(r'[^:]+:[0-9]+', zone.name):
                continue
            name = (zone / 'name').read_text(encoding='ascii').strip()
            if not re.fullmatch(r'package-[0-9]+', name):
                continue
            limit = _uint((zone / 'max_energy_range_uj').read_text(encoding='ascii').strip())
            with (zone / 'energy_uj').open(encoding='ascii') as source:
                info = os.fstat(source.fileno())
                value = _uint(source.read().strip())
            identity = (info.st_dev, info.st_ino, info.st_mode, info.st_uid, info.st_gid)
            counter = _Counter(identity, limit, value)
            if value >= limit:
                return None
            existing = packages.get(name)
            if existing is not None:
                if existing.identity != identity or existing.range_uj != limit:
                    return None
                continue
            packages[name] = counter
    except (OSError, ValueError):
        return None
    if packages:
        ended = time.clock_gettime_ns(time.CLOCK_BOOTTIME)
        return _Energy(started, ended, packages)
    return None


def joules(before: _Energy | None, after: _Energy | None) -> float | None:
    """Return a package energy delta for comparable snapshots, or None.

    Drop counter decreases (a wrap or reset) and intervals long enough to hide
    a full wrap. BOOTTIME includes time spent suspended.
    """
    if before is None or after is None or before.packages.keys() != after.packages.keys():
        return None
    if after.started_ns < before.ended_ns:
        return None

    max_uj = (after.ended_ns - before.started_ns) * _MAX_PACKAGE_WATTS // 1000
    total = 0
    for name, previous in before.packages.items():
        current = after.packages[name]
        delta = current.value_uj - previous.value_uj
        if (current.identity != previous.identity or current.range_uj != previous.range_uj
                or max_uj >= current.range_uj or not 0 <= delta <= max_uj):
            return None
        total += delta
    return total / 1_000_000


def gpu_busy(node: Path | None) -> int | None:
    """Return driver-reported device-wide utilization for an active render node.

    Skip missing runtime power state and inactive devices. Never open the device
    or change its power policy. The kernel may change power state between reads.
    """
    if node is None or node.parent != Path('/dev/dri') or not re.fullmatch(
            r'renderD[0-9]+', node.name):
        return None
    device = _DRM / node.name / 'device'
    status = device / 'power' / 'runtime_status'
    try:
        if status.read_text(encoding='ascii').strip() != 'active':
            return None
        percent = _uint((device / 'gpu_busy_percent').read_text(encoding='ascii').strip())
        if 0 <= percent <= 100 and status.read_text(encoding='ascii').strip() == 'active':
            return percent
    except (OSError, ValueError):
        pass
    return None
