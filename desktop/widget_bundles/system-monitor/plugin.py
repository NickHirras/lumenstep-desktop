# SPDX-License-Identifier: GPL-2.0-or-later
"""System Monitor widget plugin for LumenStep (CPU, RAM, GPU, Disk I/O, Network)."""
from __future__ import annotations

import math
import os
from pathlib import Path
import re
import time
from typing import Any


SOURCE_TYPES: tuple[str, ...] = ('monitor.system',)
ACTION_PREFIXES: tuple[str, ...] = ('sysmon.',)
PRIVATE_SOURCE: bool = False

POLL_INTERVAL_SECONDS = 15
POLL_COALESCE_SECONDS = 15
MAX_HISTORY = 16

REFRESH_POLICY: dict[str, Any] = {
    'mode': 'polled',
    'interval_seconds': POLL_INTERVAL_SECONDS,
    'coalesce_seconds': POLL_COALESCE_SECONDS,
}

READS: dict[str, str] = {
    'monitor.system': (
        'Reads aggregate Linux /proc and /sys counters for CPU, memory, GPU busy %, '
        'disk I/O, and network throughput; falls back to deterministic sample readings when unavailable.'
    ),
}
WAKES: dict[str, str] = {
    'monitor.system': 'Coalesced 15s poll while visible and Live is on; event-only when paused.',
}

PROC_STAT_PATH = Path('/proc/stat')
PROC_LOADAVG_PATH = Path('/proc/loadavg')
PROC_MEMINFO_PATH = Path('/proc/meminfo')
SYS_DRM_PATH = Path('/sys/class/drm')
PROC_DISKSTATS_PATH = Path('/proc/diskstats')
PROC_NET_DEV_PATH = Path('/proc/net/dev')

_WHOLE_DISK_RE = re.compile(r'^(?:sd[a-z]+|vd[a-z]+|xvd[a-z]+|nvme\d+n\d+|mmcblk\d+)$')
_HISTORY_KEYS: tuple[str, ...] = (
    'cpu_history',
    'ram_history',
    'gpu_history',
    'disk_history',
    'net_history',
)
_BASELINE_KEYS: tuple[str, ...] = (
    'prev_cpu',
    'prev_disk',
    'prev_net',
)

MOCK_CPU_HISTORY: tuple[float, ...] = (28, 31, 35, 33, 38, 44, 41, 39, 46, 42, 40, 37, 36, 38, 40, 42)
MOCK_RAM_HISTORY: tuple[float, ...] = (58, 59, 60, 61, 61, 62, 63, 62, 63, 64, 64, 63, 63, 64, 64, 64)
MOCK_GPU_HISTORY: tuple[float, ...] = (16, 18, 22, 24, 30, 34, 29, 27, 33, 31, 26, 29, 32, 31, 29, 28)
MOCK_DISK_HISTORY: tuple[float, ...] = (4.2, 6.8, 12.1, 8.4, 15.6, 22.0, 11.3, 9.8, 14.5, 19.2, 16.0, 13.4, 21.8, 17.5, 15.9, 18.4)
MOCK_NET_HISTORY: tuple[float, ...] = (1.1, 1.4, 2.2, 1.8, 3.1, 4.8, 2.9, 2.1, 3.4, 4.2, 3.8, 2.7, 3.9, 3.3, 3.2, 3.6)
MOCK_RAM_TOTAL_GIB = 16.0
MOCK_DISK_READ_MBS = 12.1
MOCK_DISK_WRITE_MBS = 6.3
MOCK_NET_RX_MBS = 2.9
MOCK_NET_TX_MBS = 0.7


def _is_preview(broker: Any, state: dict[str, Any]) -> bool:
    if broker is None:
        return True
    if isinstance(state, dict) and bool(state.get('_preview')):
        return True
    if bool(getattr(broker, 'is_preview', False)):
        return True
    preview_map = getattr(broker, '_catalog_preview_state', None)
    if isinstance(preview_map, dict) and any(v is state for v in preview_map.values()):
        return True
    return False


def _is_live(settings: dict[str, Any], state: dict[str, Any]) -> bool:
    if isinstance(state, dict) and 'live' in state:
        return bool(state['live'])
    raw = settings.get('live_monitoring', 'on') if isinstance(settings, dict) else 'on'
    return str(raw or 'on').strip().lower() != 'off'


def _history_window(settings: dict[str, Any]) -> int:
    raw = settings.get('history_samples', MAX_HISTORY) if isinstance(settings, dict) else MAX_HISTORY
    try:
        val = int(raw)
    except (TypeError, ValueError):
        val = MAX_HISTORY
    return max(1, min(MAX_HISTORY, val))


def _clamp_fraction(value: float) -> float:
    if not math.isfinite(value):
        return 0.0
    return max(0.0, min(1.0, value))


def _sanitize_history(raw: Any) -> list[float]:
    if not isinstance(raw, list):
        return []
    out: list[float] = []
    for item in raw[-MAX_HISTORY:]:
        if isinstance(item, bool):
            continue
        try:
            num = float(item)
        except (TypeError, ValueError):
            continue
        if math.isfinite(num) and num >= 0.0:
            out.append(round(num, 2))
    return out[-MAX_HISTORY:]


def _append_sample(history: list[float], value: float) -> list[float]:
    safe = round(max(0.0, value if math.isfinite(value) else 0.0), 2)
    return (history + [safe])[-MAX_HISTORY:]


def _format_rate_compact(mbs: float) -> str:
    val = max(0.0, mbs if math.isfinite(mbs) else 0.0)
    if val >= 100.0:
        return f'{val:.0f}M'
    if val >= 1.0:
        return f'{val:.1f}M'
    kbs = val * 1024.0
    return f'{kbs:.0f}K' if kbs >= 10.0 else f'{kbs:.1f}K'


def _format_rate_full(mbs: float) -> str:
    val = max(0.0, mbs if math.isfinite(mbs) else 0.0)
    if val >= 100.0:
        return f'{val:.0f} MB/s'
    if val >= 1.0:
        return f'{val:.1f} MB/s'
    kbs = val * 1024.0
    return f'{kbs:.0f} KB/s' if kbs >= 10.0 else f'{kbs:.1f} KB/s'


def _format_split(a_mbs: float, b_mbs: float) -> str:
    def _num(v: float) -> str:
        safe = max(0.0, v if math.isfinite(v) else 0.0)
        return f'{safe:.0f}' if safe >= 10.0 else f'{safe:.1f}'

    return f'{_num(a_mbs)} · {_num(b_mbs)}'


def _format_delta_pct(history: list[float]) -> str:
    if len(history) < 2:
        return '0%'
    diff = int(round(history[-1] - history[-2]))
    return f'{diff:+d}%'


def _parse_cpu_stat(text: str) -> tuple[int, int] | None:
    """Return (idle_ticks, total_ticks) from the aggregate `cpu` line of /proc/stat."""
    for line in text.splitlines():
        parts = line.split()
        if len(parts) >= 5 and parts[0] == 'cpu':
            try:
                nums = [int(x) for x in parts[1:]]
            except ValueError:
                return None
            idle = nums[3] + (nums[4] if len(nums) > 4 else 0)
            total = sum(nums[:8])
            if total <= 0:
                return None
            return (idle, total)
    return None


def _parse_loadavg(text: str, cpu_count: int | None = None) -> float | None:
    parts = text.split()
    if not parts:
        return None
    try:
        load1 = float(parts[0])
    except ValueError:
        return None
    if not math.isfinite(load1) or load1 < 0.0:
        return None
    cores = max(1, int(cpu_count or os.cpu_count() or 1))
    return _clamp_fraction(load1 / cores)


def read_cpu_sample(
    prev_cpu: Any = None,
    *,
    stat_path: Path = PROC_STAT_PATH,
    loadavg_path: Path = PROC_LOADAVG_PATH,
    cpu_count: int | None = None,
) -> tuple[float, dict[str, int] | None, bool]:
    """Read CPU utilization fraction (0..1), next prev_cpu state, and whether it was live."""
    try:
        parsed = _parse_cpu_stat(stat_path.read_text(encoding='utf-8'))
    except OSError:
        parsed = None

    if parsed is not None:
        idle, total = parsed
        next_prev = {'idle': idle, 'total': total}
        if isinstance(prev_cpu, dict):
            try:
                d_idle = idle - int(prev_cpu.get('idle', 0))
                d_total = total - int(prev_cpu.get('total', 0))
            except (TypeError, ValueError):
                d_idle, d_total = 0, 0
            if d_total > 0 and d_idle >= 0:
                return (_clamp_fraction((d_total - d_idle) / d_total), next_prev, True)
        # First snapshot (or counter reset): prefer loadavg if readable, else cumulative busy ratio.
        try:
            load_frac = _parse_loadavg(loadavg_path.read_text(encoding='utf-8'), cpu_count=cpu_count)
        except OSError:
            load_frac = None
        if load_frac is not None:
            return (load_frac, next_prev, True)
        return (_clamp_fraction((total - idle) / total), next_prev, True)

    try:
        load_frac = _parse_loadavg(loadavg_path.read_text(encoding='utf-8'), cpu_count=cpu_count)
    except OSError:
        load_frac = None
    if load_frac is not None:
        return (load_frac, None, True)

    return (MOCK_CPU_HISTORY[-1] / 100.0, None, False)


def _parse_meminfo(text: str) -> tuple[float, float, float] | None:
    """Return (used_fraction, used_gib, total_gib) from /proc/meminfo text."""
    fields: dict[str, int] = {}
    for line in text.splitlines():
        if ':' not in line:
            continue
        key, rest = line.split(':', 1)
        parts = rest.split()
        if not parts:
            continue
        try:
            fields[key.strip()] = int(parts[0])
        except ValueError:
            continue
    total_kb = fields.get('MemTotal', 0)
    if total_kb <= 0:
        return None
    if 'MemAvailable' in fields:
        avail_kb = fields['MemAvailable']
    else:
        avail_kb = fields.get('MemFree', 0) + fields.get('Buffers', 0) + fields.get('Cached', 0)
    used_kb = max(0, min(total_kb, total_kb - max(0, avail_kb)))
    gib = 1024.0 * 1024.0
    return (_clamp_fraction(used_kb / total_kb), used_kb / gib, total_kb / gib)


def read_ram_sample(*, meminfo_path: Path = PROC_MEMINFO_PATH) -> tuple[float, float, float, bool]:
    try:
        parsed = _parse_meminfo(meminfo_path.read_text(encoding='utf-8'))
    except OSError:
        parsed = None
    if parsed is not None:
        frac, used_gib, total_gib = parsed
        return (frac, used_gib, total_gib, True)
    frac = MOCK_RAM_HISTORY[-1] / 100.0
    return (frac, MOCK_RAM_TOTAL_GIB * frac, MOCK_RAM_TOTAL_GIB, False)


def read_gpu_sample(*, drm_dir: Path = SYS_DRM_PATH) -> tuple[float, bool]:
    readings: list[float] = []
    try:
        candidates = sorted(drm_dir.glob('card*/device/gpu_busy_percent'))
    except OSError:
        candidates = []
    for path in candidates:
        try:
            val = float(path.read_text(encoding='utf-8').strip())
        except (OSError, ValueError):
            continue
        if math.isfinite(val):
            readings.append(_clamp_fraction(val / 100.0))
    if readings:
        return (max(readings), True)
    return (MOCK_GPU_HISTORY[-1] / 100.0, False)


def _parse_diskstats(text: str) -> tuple[int, int] | None:
    """Return cumulative (read_bytes, write_bytes) across whole physical block devices."""
    read_sectors = 0
    write_sectors = 0
    matched = False
    for line in text.splitlines():
        parts = line.split()
        if len(parts) < 14:
            continue
        dev_name = parts[2]
        if not _WHOLE_DISK_RE.match(dev_name):
            continue
        try:
            read_sectors += int(parts[5])
            write_sectors += int(parts[9])
            matched = True
        except ValueError:
            continue
    if not matched:
        return None
    return (read_sectors * 512, write_sectors * 512)


def read_disk_sample(
    prev_disk: Any = None,
    *,
    diskstats_path: Path = PROC_DISKSTATS_PATH,
    now_ts: float | None = None,
) -> tuple[float, float, dict[str, Any] | None, bool]:
    """Return (read_mbs, write_mbs, next_prev_disk, is_live)."""
    ts = float(time.time() if now_ts is None else now_ts)
    try:
        parsed = _parse_diskstats(diskstats_path.read_text(encoding='utf-8'))
    except OSError:
        parsed = None
    if parsed is None:
        return (MOCK_DISK_READ_MBS, MOCK_DISK_WRITE_MBS, None, False)

    read_bytes, write_bytes = parsed
    next_prev = {'read': read_bytes, 'write': write_bytes, 'ts': ts}
    if isinstance(prev_disk, dict):
        try:
            dt = ts - float(prev_disk.get('ts', ts))
            dr = read_bytes - int(prev_disk.get('read', read_bytes))
            dw = write_bytes - int(prev_disk.get('write', write_bytes))
        except (TypeError, ValueError):
            dt, dr, dw = 0.0, 0, 0
        if dt > 0.0 and dr >= 0 and dw >= 0:
            eff_dt = max(0.1, dt)
            mib = 1024.0 * 1024.0
            return (dr / mib / eff_dt, dw / mib / eff_dt, next_prev, True)
    return (0.0, 0.0, next_prev, True)


def _parse_net_dev(text: str) -> tuple[int, int] | None:
    """Return cumulative (rx_bytes, tx_bytes) across non-loopback interfaces."""
    rx_total = 0
    tx_total = 0
    matched = False
    for line in text.splitlines():
        if ':' not in line:
            continue
        iface, rest = line.split(':', 1)
        if iface.strip() == 'lo':
            continue
        parts = rest.split()
        if len(parts) < 9:
            continue
        try:
            rx_total += int(parts[0])
            tx_total += int(parts[8])
            matched = True
        except ValueError:
            continue
    if not matched:
        return None
    return (rx_total, tx_total)


def read_net_sample(
    prev_net: Any = None,
    *,
    net_dev_path: Path = PROC_NET_DEV_PATH,
    now_ts: float | None = None,
) -> tuple[float, float, dict[str, Any] | None, bool]:
    """Return (rx_mbs, tx_mbs, next_prev_net, is_live)."""
    ts = float(time.time() if now_ts is None else now_ts)
    try:
        parsed = _parse_net_dev(net_dev_path.read_text(encoding='utf-8'))
    except OSError:
        parsed = None
    if parsed is None:
        return (MOCK_NET_RX_MBS, MOCK_NET_TX_MBS, None, False)

    rx_bytes, tx_bytes = parsed
    next_prev = {'rx': rx_bytes, 'tx': tx_bytes, 'ts': ts}
    if isinstance(prev_net, dict):
        try:
            dt = ts - float(prev_net.get('ts', ts))
            dr = rx_bytes - int(prev_net.get('rx', rx_bytes))
            dt_x = tx_bytes - int(prev_net.get('tx', tx_bytes))
        except (TypeError, ValueError):
            dt, dr, dt_x = 0.0, 0, 0
        if dt > 0.0 and dr >= 0 and dt_x >= 0:
            eff_dt = max(0.1, dt)
            mib = 1024.0 * 1024.0
            return (dr / mib / eff_dt, dt_x / mib / eff_dt, next_prev, True)
    return (0.0, 0.0, next_prev, True)


def refresh_policy(settings: dict[str, Any], state: dict[str, Any]) -> dict[str, Any]:
    if _is_live(settings, state):
        return {
            'mode': 'polled',
            'interval_seconds': POLL_INTERVAL_SECONDS,
            'coalesce_seconds': POLL_COALESCE_SECONDS,
            'effective_mode': 'polled',
        }
    return {
        'mode': 'event',
        'effective_mode': 'event',
    }


def _build_payload(
    *,
    live: bool,
    source_label: str,
    window: int,
    cpu_history: list[float],
    ram_history: list[float],
    gpu_history: list[float],
    disk_history: list[float],
    net_history: list[float],
    cpu_frac: float,
    ram_frac: float,
    ram_used_gib: float,
    ram_total_gib: float,
    gpu_frac: float,
    disk_r: float,
    disk_w: float,
    net_rx: float,
    net_tx: float,
) -> dict[str, Any]:
    cpu_view = cpu_history[-window:] if cpu_history else [round(cpu_frac * 100.0, 1)]
    ram_view = ram_history[-window:] if ram_history else [round(ram_frac * 100.0, 1)]
    gpu_view = gpu_history[-window:] if gpu_history else [round(gpu_frac * 100.0, 1)]
    disk_view = disk_history[-window:] if disk_history else [round(max(0.0, disk_r + disk_w), 2)]
    net_view = net_history[-window:] if net_history else [round(max(0.0, net_rx + net_tx), 2)]

    cpu_pct_i = int(round(_clamp_fraction(cpu_frac) * 100.0))
    ram_pct_i = int(round(_clamp_fraction(ram_frac) * 100.0))
    gpu_pct_i = int(round(_clamp_fraction(gpu_frac) * 100.0))
    disk_total = max(0.0, disk_r + disk_w)
    net_total = max(0.0, net_rx + net_tx)

    disk_short = _format_rate_compact(disk_total)
    net_short = _format_rate_compact(net_total)
    disk_rate = _format_rate_full(disk_total)
    net_rate = _format_rate_full(net_total)

    sample_count = len(cpu_view)
    status_label = f'{source_label} · {POLL_INTERVAL_SECONDS}s' if live else 'Paused'
    footer_mode = f'{source_label} {POLL_INTERVAL_SECONDS}s polling' if live else 'Polling paused'
    sample_word = '1 sample' if sample_count == 1 else f'{sample_count} samples'

    return {
        'live': live,
        'paused': not live,
        'status_label': status_label,
        'cpu_fraction': round(_clamp_fraction(cpu_frac), 4),
        'cpu_pct': f'{cpu_pct_i}%',
        'cpu_sub': f'{cpu_pct_i}% load',
        'cpu_delta': _format_delta_pct(cpu_view),
        'cpu_history': cpu_view,
        'ram_fraction': round(_clamp_fraction(ram_frac), 4),
        'ram_pct': f'{ram_pct_i}%',
        'ram_sub': f'{ram_used_gib:.1f} / {ram_total_gib:.0f}G',
        'ram_history': ram_view,
        'gpu_fraction': round(_clamp_fraction(gpu_frac), 4),
        'gpu_pct': f'{gpu_pct_i}%',
        'gpu_sub': f'{gpu_pct_i}% busy',
        'gpu_delta': _format_delta_pct(gpu_view),
        'gpu_history': gpu_view,
        'gpu_line': f'GPU {gpu_pct_i}%',
        'disk_rate': disk_rate,
        'disk_rw': f'R/W {_format_split(disk_r, disk_w)}',
        'disk_history': disk_view,
        'net_rate': net_rate,
        'net_rxtx': f'↓/↑ {_format_split(net_rx, net_tx)}',
        'net_history': net_view,
        'io_line': f'D {disk_short} · N {net_short}',
        'summary_compact': f'GPU {gpu_pct_i}% · D {disk_short}',
        'compute_compact': f'CPU {cpu_pct_i} · GPU {gpu_pct_i}',
        'compute_footer': f'{sample_word} · {footer_mode}',
        'overview_rows': [
            {'title': 'GPU', 'detail': f'{gpu_pct_i}%', 'icon': 'bolt'},
            {'title': 'Disk', 'detail': disk_short, 'icon': 'disk'},
            {'title': 'Net', 'detail': net_short, 'icon': 'chart'},
        ],
        'io_rows': [
            {'title': 'Disk I/O', 'detail': disk_short, 'icon': 'disk'},
            {'title': 'Network', 'detail': net_short, 'icon': 'chart'},
        ],
    }


def _mock_payload(live: bool, window: int) -> dict[str, Any]:
    ram_frac = MOCK_RAM_HISTORY[-1] / 100.0
    return _build_payload(
        live=live,
        source_label='Sample',
        window=window,
        cpu_history=list(MOCK_CPU_HISTORY),
        ram_history=list(MOCK_RAM_HISTORY),
        gpu_history=list(MOCK_GPU_HISTORY),
        disk_history=list(MOCK_DISK_HISTORY),
        net_history=list(MOCK_NET_HISTORY),
        cpu_frac=MOCK_CPU_HISTORY[-1] / 100.0,
        ram_frac=ram_frac,
        ram_used_gib=MOCK_RAM_TOTAL_GIB * ram_frac,
        ram_total_gib=MOCK_RAM_TOTAL_GIB,
        gpu_frac=MOCK_GPU_HISTORY[-1] / 100.0,
        disk_r=MOCK_DISK_READ_MBS,
        disk_w=MOCK_DISK_WRITE_MBS,
        net_rx=MOCK_NET_RX_MBS,
        net_tx=MOCK_NET_TX_MBS,
    )


def resolve(broker: Any, settings: dict[str, Any], state: dict[str, Any]) -> dict[str, Any]:
    eff_settings = settings if isinstance(settings, dict) else {}
    eff_state = state if isinstance(state, dict) else {}
    live = _is_live(eff_settings, eff_state)
    window = _history_window(eff_settings)

    # Preview safety: never touch /proc or /sys during catalog/card previews.
    if _is_preview(broker, eff_state):
        return _mock_payload(live=live, window=window)

    cpu_hist = _sanitize_history(eff_state.get('cpu_history'))
    ram_hist = _sanitize_history(eff_state.get('ram_history'))
    gpu_hist = _sanitize_history(eff_state.get('gpu_history'))
    disk_hist = _sanitize_history(eff_state.get('disk_history'))
    net_hist = _sanitize_history(eff_state.get('net_history'))

    if not live:
        if not cpu_hist and 'last_snapshot' not in eff_state:
            return _mock_payload(live=False, window=window)
        snap = eff_state.get('last_snapshot') if isinstance(eff_state.get('last_snapshot'), dict) else {}
        cpu_frac = float(snap.get('cpu_frac', (cpu_hist[-1] / 100.0) if cpu_hist else 0.0))
        ram_frac = float(snap.get('ram_frac', (ram_hist[-1] / 100.0) if ram_hist else 0.0))
        ram_total_gib = float(snap.get('ram_total_gib', MOCK_RAM_TOTAL_GIB))
        ram_used_gib = float(snap.get('ram_used_gib', ram_total_gib * ram_frac))
        gpu_frac = float(snap.get('gpu_frac', (gpu_hist[-1] / 100.0) if gpu_hist else 0.0))
        disk_r = float(snap.get('disk_r', disk_hist[-1] if disk_hist else 0.0))
        disk_w = float(snap.get('disk_w', 0.0))
        net_rx = float(snap.get('net_rx', net_hist[-1] if net_hist else 0.0))
        net_tx = float(snap.get('net_tx', 0.0))
        return _build_payload(
            live=False,
            source_label='Paused',
            window=window,
            cpu_history=cpu_hist,
            ram_history=ram_hist,
            gpu_history=gpu_hist,
            disk_history=disk_hist,
            net_history=net_hist,
            cpu_frac=cpu_frac,
            ram_frac=ram_frac,
            ram_used_gib=ram_used_gib,
            ram_total_gib=ram_total_gib,
            gpu_frac=gpu_frac,
            disk_r=disk_r,
            disk_w=disk_w,
            net_rx=net_rx,
            net_tx=net_tx,
        )

    now_ts = time.time()
    cpu_frac, next_cpu, cpu_live = read_cpu_sample(eff_state.get('prev_cpu'))
    ram_frac, ram_used_gib, ram_total_gib, ram_live = read_ram_sample()
    gpu_frac, _gpu_live = read_gpu_sample()
    disk_r, disk_w, next_disk, _disk_live = read_disk_sample(eff_state.get('prev_disk'), now_ts=now_ts)
    net_rx, net_tx, next_net, _net_live = read_net_sample(eff_state.get('prev_net'), now_ts=now_ts)

    if next_cpu is not None:
        eff_state['prev_cpu'] = next_cpu
    else:
        eff_state.pop('prev_cpu', None)
    if next_disk is not None:
        eff_state['prev_disk'] = next_disk
    else:
        eff_state.pop('prev_disk', None)
    if next_net is not None:
        eff_state['prev_net'] = next_net
    else:
        eff_state.pop('prev_net', None)

    disk_total = round(max(0.0, disk_r + disk_w), 2)
    net_total = round(max(0.0, net_rx + net_tx), 2)

    cpu_hist = _append_sample(cpu_hist, cpu_frac * 100.0)
    ram_hist = _append_sample(ram_hist, ram_frac * 100.0)
    gpu_hist = _append_sample(gpu_hist, gpu_frac * 100.0)
    disk_hist = _append_sample(disk_hist, disk_total)
    net_hist = _append_sample(net_hist, net_total)

    eff_state['cpu_history'] = cpu_hist
    eff_state['ram_history'] = ram_hist
    eff_state['gpu_history'] = gpu_hist
    eff_state['disk_history'] = disk_hist
    eff_state['net_history'] = net_hist
    eff_state['last_snapshot'] = {
        'cpu_frac': round(cpu_frac, 4),
        'ram_frac': round(ram_frac, 4),
        'ram_used_gib': round(ram_used_gib, 2),
        'ram_total_gib': round(ram_total_gib, 2),
        'gpu_frac': round(gpu_frac, 4),
        'disk_r': round(disk_r, 3),
        'disk_w': round(disk_w, 3),
        'net_rx': round(net_rx, 3),
        'net_tx': round(net_tx, 3),
    }

    source_label = 'Live' if (cpu_live or ram_live) else 'Sample'
    return _build_payload(
        live=True,
        source_label=source_label,
        window=window,
        cpu_history=cpu_hist,
        ram_history=ram_hist,
        gpu_history=gpu_hist,
        disk_history=disk_hist,
        net_history=net_hist,
        cpu_frac=cpu_frac,
        ram_frac=ram_frac,
        ram_used_gib=ram_used_gib,
        ram_total_gib=ram_total_gib,
        gpu_frac=gpu_frac,
        disk_r=disk_r,
        disk_w=disk_w,
        net_rx=net_rx,
        net_tx=net_tx,
    )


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
    eff_settings = settings if isinstance(settings, dict) else {}
    eff_state = state if isinstance(state, dict) else {}

    if action == 'sysmon.toggle_live':
        new_live = not _is_live(eff_settings, eff_state)
        eff_state['live'] = new_live
        return {'ok': True, 'live': new_live}

    if action == 'sysmon.reset_history':
        for key in _HISTORY_KEYS:
            eff_state[key] = []
        for key in _BASELINE_KEYS:
            eff_state.pop(key, None)
        eff_state.pop('last_snapshot', None)
        eff_state['reset_count'] = int(eff_state.get('reset_count') or 0) + 1
        return {'ok': True, 'cleared': True}

    return None
