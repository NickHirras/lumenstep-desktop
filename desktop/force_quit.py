# SPDX-License-Identifier: GPL-2.0-or-later
"""Force Quit Applications and Low-Memory Recovery controller for LumenStep.

Monitors Linux kernel PSI (/proc/pressure/memory) with zero background polling
and surfaces a resident LumenShell overlay list so the user can force-quit
unresponsive or memory-heavy apps and containers before slow swap stalls the
desktop. Also opens on demand via Super+Alt+Esc or the system menu.
"""
from __future__ import annotations

from dataclasses import dataclass
import os
from pathlib import Path
import re
import signal
import time

from gi.repository import Gio, GLib

# Trigger when kernel PSI reports >= 150ms of memory stall per 1s window.
PSI_TRIGGER_SPEC = b'some 150000 1000000\x00'
PSI_CRITICAL_AVG10 = 15.0
CRITICAL_AVAIL_RATIO = 0.08
CRITICAL_AVAIL_BYTES = 450 * 1024 * 1024
LOW_MEMORY_COOLDOWN_S = 60.0
HEADLESS_MIN_RSS_BYTES = 128 * 1024 * 1024
REFRESH_INTERVAL_MS = 2000
ICON_SIZE = 28

PROTECTED_COMMS = frozenset({
    'labwc',
    'labwc-native',
    'labwc-xwayland',
    'LumenShell',
    'gpbs',
    'gdnc',
    'swayidle',
    'swaylock',
    'swaylock-lumen',
    'lumen-vkbd',
    'clipboard-seat',
    'polkit-mate-authentication-agent-1',
    'nm-applet',
    'udiskie',
    'dbus-daemon',
    'pipewire',
    'pipewire-pulse',
    'wireplumber',
    'systemd',
    'greetd',
    'gnome-keyring-daemon',
    'xdg-desktop-portal',
    'xdg-desktop-portal-gtk',
    'xdg-document-portal',
    'xdg-permission-store',
    'at-spi-bus-launcher',
    'at-spi2-registryd',
    'gvfsd',
    'gvfsd-fuse',
    'gvfsd-metadata',
    'dconf-service',
})

PROTECTED_CMDLINE_SUBSTRINGS = (
    'desktop/shell.py',
    '/lumenstep/seat.py',
    'shell_supervisor.py',
    'LumenShell.app/LumenShell',
)


@dataclass(frozen=True)
class ProcessSample:
    pid: int
    ppid: int
    starttime: int
    comm: str
    cmdline: str
    rss_bytes: int
    cgroup_rel: str


@dataclass(frozen=True)
class MemoryStatus:
    total_bytes: int
    available_bytes: int
    swap_total_bytes: int
    swap_free_bytes: int
    psi_some_avg10: float

    @property
    def used_bytes(self) -> int:
        return max(0, self.total_bytes - self.available_bytes)

    @property
    def used_percent(self) -> int:
        if self.total_bytes <= 0:
            return 0
        return max(0, min(100, int(round(self.used_bytes * 100.0 / self.total_bytes))))

    @property
    def swap_used_bytes(self) -> int:
        return max(0, self.swap_total_bytes - self.swap_free_bytes)

    def summary_text(self) -> str:
        if self.total_bytes <= 0:
            return ''
        return f'{self.used_percent}% used \u00b7 {format_bytes(self.available_bytes)} free'


@dataclass(frozen=True)
class ForceQuitEntry:
    key: str
    name: str
    app_id: str
    instance: str
    rss_bytes: int
    pids: tuple[tuple[int, int], ...]
    window_count: int
    unresponsive: bool
    paused: bool
    cgroup_path: str
    kind: str  # 'app' or 'scope'

    @property
    def primary_pid(self) -> int:
        return self.pids[0][0] if self.pids else 0

    @property
    def process_count(self) -> int:
        return len(self.pids)

    @property
    def memory_text(self) -> str:
        return format_bytes(self.rss_bytes) if self.rss_bytes > 0 else '\u2014'

    def detail_text(self) -> str:
        parts = []
        if self.unresponsive:
            parts.append('Not Responding')
        if self.paused:
            parts.append('Paused')
        if self.window_count > 1:
            parts.append(f'{self.window_count} windows')
        elif self.kind == 'scope' and self.process_count > 1:
            parts.append(f'{self.process_count} processes')
        return ' \u00b7 '.join(parts)

    def confirm_detail(self) -> str:
        bits = [self.memory_text]
        if self.primary_pid > 0:
            bits.append(f'PID {self.primary_pid}')
        if self.process_count > 1:
            bits.append(f'{self.process_count} processes')
        if self.window_count > 1:
            bits.append(f'{self.window_count} windows')
        return ' \u00b7 '.join(b for b in bits if b and b != '\u2014')


def format_bytes(num_bytes: int) -> str:
    value = max(0, int(num_bytes))
    if value >= 1024 ** 3:
        gb = value / (1024 ** 3)
        return f'{gb:.1f} GB' if gb < 10.0 else f'{gb:.0f} GB'
    if value >= 1024 ** 2:
        mb = value / (1024 ** 2)
        return f'{mb:.0f} MB' if mb >= 10.0 else f'{mb:.1f} MB'
    if value >= 1024:
        return f'{value // 1024} KB'
    return f'{value} B'


def parse_proc_stat(text: str) -> tuple[str, int, int, int] | None:
    """Return (comm, ppid, starttime, rss_pages) from /proc/<pid>/stat."""
    start = text.find('(')
    end = text.rfind(')')
    if start < 0 or end <= start:
        return None
    comm = text[start + 1:end]
    fields = text[end + 2:].split()
    # After ')': field[0]=state(3), [1]=ppid(4), ..., [19]=starttime(22), [21]=rss(24)
    if len(fields) < 22:
        return None
    try:
        ppid = int(fields[1])
        starttime = int(fields[19])
        rss_pages = max(0, int(fields[21]))
    except ValueError:
        return None
    return comm, ppid, starttime, rss_pages


def parse_meminfo(text: str, psi_some_avg10: float = 0.0) -> MemoryStatus:
    values: dict[str, int] = {}
    for line in text.splitlines():
        if ':' not in line:
            continue
        key, rest = line.split(':', 1)
        parts = rest.split()
        if not parts:
            continue
        try:
            amount = int(parts[0])
        except ValueError:
            continue
        if len(parts) > 1 and parts[1].lower() == 'kb':
            amount *= 1024
        values[key.strip()] = amount
    total = values.get('MemTotal', 0)
    avail = values.get('MemAvailable', values.get('MemFree', 0))
    return MemoryStatus(
        total_bytes=total,
        available_bytes=avail,
        swap_total_bytes=values.get('SwapTotal', 0),
        swap_free_bytes=values.get('SwapFree', 0),
        psi_some_avg10=max(0.0, float(psi_some_avg10)),
    )


def parse_psi_some_avg10(text: str) -> float:
    for line in text.splitlines():
        if not line.startswith('some '):
            continue
        match = re.search(r'avg10=([0-9]+(?:\.[0-9]+)?)', line)
        if match:
            try:
                return float(match.group(1))
            except ValueError:
                return 0.0
    return 0.0


def is_critical_memory(status: MemoryStatus) -> bool:
    if status.total_bytes <= 0:
        return False
    avail_ratio = status.available_bytes / float(status.total_bytes)
    low_avail = (
        avail_ratio < CRITICAL_AVAIL_RATIO
        or status.available_bytes < CRITICAL_AVAIL_BYTES
    )
    return low_avail and status.psi_some_avg10 >= PSI_CRITICAL_AVG10


def extract_cgroup_rel_path(cgroup_text: str) -> str:
    for line in cgroup_text.splitlines():
        if line.startswith('0::'):
            return line[3:].strip()
    return ''


def isolated_user_scope(cgroup_rel: str, uid: int) -> tuple[str, str] | None:
    """Return (scope_cgroup_rel, scope_name) if cgroup_rel is an isolated user app/container scope.

    Strictly excludes session-*.scope, session.slice, init.scope, and system slices.
    """
    prefix = f'/user.slice/user-{uid}.slice/user@{uid}.service/'
    if not cgroup_rel.startswith(prefix):
        return None
    rest = cgroup_rel[len(prefix):]
    if not rest or rest.startswith('session.slice') or rest.startswith('init.scope'):
        return None
    parts = [p for p in rest.split('/') if p]
    if not parts:
        return None
    # Match the outermost *.scope inside app.slice/, user.slice/, or directly under user@uid.service
    # (such as tmux-spawn-*.scope).
    if parts[0] in ('app.slice', 'user.slice'):
        for idx in range(1, len(parts)):
            if parts[idx].endswith('.scope'):
                scope_rel = prefix + '/'.join(parts[:idx + 1])
                return scope_rel, parts[idx]
        return None
    if parts[0].endswith('.scope'):
        return prefix + parts[0], parts[0]
    return None


def friendly_scope_name(scope_name: str, comms: list[str]) -> str:
    clean = scope_name[:-6] if scope_name.endswith('.scope') else scope_name
    if clean.startswith('snap.'):
        parts = clean.split('.')
        if len(parts) >= 2 and parts[1]:
            return parts[1].replace('-', ' ').title()
    if clean.startswith('app-'):
        # e.g. app-com.google.Chrome-3387 or app-gnome-firefox-1234
        body = clean[4:]
        body = re.sub(r'-[0-9a-fA-F]{4,}$', '', body)
        body = re.sub(r'-[0-9]+$', '', body)
        if '.' in body:
            body = body.rsplit('.', 1)[-1]
        if body:
            return body.replace('_', ' ').replace('-', ' ').strip()
    if clean.startswith('libpod-'):
        top = next((c for c in comms if c and c not in ('conmon', 'catatonit', 'podman-init', 'pause')), '')
        return f'Container ({top})' if top else 'Container'
    if clean.startswith('t3code-'):
        parts = clean.split('-')
        agent = parts[1].title() if len(parts) >= 2 and parts[1] else 'Agent'
        return f'T3 Code ({agent})'
    if clean.startswith('tmux-spawn-'):
        top = next((c for c in comms if c and c not in ('bash', 'sh', 'zsh', 'fish')), '')
        return f'Terminal Task ({top})' if top else 'Terminal Session'
    return comms[0] if comms else clean


class SystemMemoryBackend:
    """Reads Linux /proc and /sys/fs/cgroup state and applies verified process actions."""

    def __init__(self, uid: int | None = None, cgroup_root: str = '/sys/fs/cgroup', proc_root: str = '/proc'):
        self.uid = os.getuid() if uid is None else int(uid)
        self.cgroup_root = Path(cgroup_root)
        self.proc_root = Path(proc_root)
        self.page_size = os.sysconf('SC_PAGE_SIZE') if hasattr(os, 'sysconf') else 4096

    def memory_status(self) -> MemoryStatus:
        try:
            mem_text = (self.proc_root / 'meminfo').read_text(encoding='utf-8', errors='replace')
        except OSError:
            mem_text = ''
        try:
            psi_text = (self.proc_root / 'pressure' / 'memory').read_text(encoding='utf-8', errors='replace')
            avg10 = parse_psi_some_avg10(psi_text)
        except OSError:
            avg10 = 0.0
        return parse_meminfo(mem_text, avg10)

    def open_psi_fd(self) -> int | None:
        psi_path = str(self.proc_root / 'pressure' / 'memory')
        try:
            fd = os.open(psi_path, os.O_RDWR | os.O_NONBLOCK)
        except OSError:
            return None
        try:
            os.write(fd, PSI_TRIGGER_SPEC)
        except OSError:
            os.close(fd)
            return None
        return fd

    def sample_processes(self) -> dict[int, ProcessSample]:
        result: dict[int, ProcessSample] = {}
        try:
            entries = os.listdir(self.proc_root)
        except OSError:
            return result
        for name in entries:
            if not name.isdigit():
                continue
            pid = int(name)
            pdir = self.proc_root / name
            try:
                st = pdir.stat()
                if st.st_uid != self.uid:
                    continue
                stat_text = (pdir / 'stat').read_text(encoding='utf-8', errors='replace')
            except OSError:
                continue
            parsed = parse_proc_stat(stat_text)
            if not parsed:
                continue
            comm, ppid, starttime, rss_pages = parsed
            try:
                raw_cmd = (pdir / 'cmdline').read_bytes()
                cmdline = raw_cmd.replace(b'\x00', b' ').decode('utf-8', errors='replace').strip()
            except OSError:
                cmdline = ''
            try:
                cg_text = (pdir / 'cgroup').read_text(encoding='utf-8', errors='replace')
                cgroup_rel = extract_cgroup_rel_path(cg_text)
            except OSError:
                cgroup_rel = ''
            result[pid] = ProcessSample(
                pid=pid,
                ppid=ppid,
                starttime=starttime,
                comm=comm,
                cmdline=cmdline,
                rss_bytes=rss_pages * self.page_size,
                cgroup_rel=cgroup_rel,
            )
        return result

    def verify_pid(self, pid: int, expected_starttime: int) -> bool:
        try:
            pdir = self.proc_root / str(pid)
            if pdir.stat().st_uid != self.uid:
                return False
            parsed = parse_proc_stat((pdir / 'stat').read_text(encoding='utf-8', errors='replace'))
        except OSError:
            return False
        return parsed is not None and parsed[2] == expected_starttime

    def cgroup_fs_path(self, scope_rel: str) -> str:
        if not scope_rel.startswith('/'):
            return ''
        return str(self.cgroup_root / scope_rel.lstrip('/'))

    def set_cgroup_freeze(self, cgroup_path: str, frozen: bool) -> bool:
        if not cgroup_path:
            return False
        freeze_file = Path(cgroup_path) / 'cgroup.freeze'
        try:
            freeze_file.write_text('1\n' if frozen else '0\n', encoding='ascii')
            return True
        except OSError:
            return False

    def kill_cgroup(self, cgroup_path: str) -> bool:
        if not cgroup_path:
            return False
        kill_file = Path(cgroup_path) / 'cgroup.kill'
        try:
            kill_file.write_text('1\n', encoding='ascii')
            return True
        except OSError:
            return False

    def kill_pid(self, pid: int) -> bool:
        try:
            os.kill(pid, signal.SIGKILL)
            return True
        except ProcessLookupError:
            return False
        except OSError:
            return False


def compute_protected_pids(
    samples: dict[int, ProcessSample],
    self_pid: int,
    uid: int,
) -> set[int]:
    protected: set[int] = set()
    # Protect this process and its entire ancestor chain (shell_supervisor, lumenstep-session, etc.).
    cur = self_pid
    seen: set[int] = set()
    while cur > 1 and cur not in seen:
        seen.add(cur)
        protected.add(cur)
        proc = samples.get(cur)
        if not proc:
            break
        cur = proc.ppid

    session_slice_prefix = f'/user.slice/user-{uid}.slice/user@{uid}.service/session.slice'
    init_scope_prefix = f'/user.slice/user-{uid}.slice/user@{uid}.service/init.scope'

    for pid, proc in samples.items():
        if proc.comm in PROTECTED_COMMS:
            protected.add(pid)
            continue
        if any(tok in proc.cmdline for tok in PROTECTED_CMDLINE_SUBSTRINGS):
            protected.add(pid)
            continue
        if proc.cgroup_rel.startswith(session_slice_prefix) or proc.cgroup_rel.startswith(init_scope_prefix):
            protected.add(pid)
    return protected


def _collect_descendants(root_pid: int, children: dict[int, list[int]], protected: set[int]) -> list[int]:
    found: list[int] = []
    stack = [root_pid]
    visited: set[int] = set()
    while stack:
        pid = stack.pop()
        if pid in visited or pid in protected:
            continue
        visited.add(pid)
        found.append(pid)
        for child in children.get(pid, ()):
            if child not in visited and child not in protected:
                stack.append(child)
    return found


def collect_force_quit_entries(
    samples: dict[int, ProcessSample],
    live_windows: list[dict],
    resolver,
    *,
    uid: int,
    self_pid: int,
    paused_cgroups: set[str],
    cgroup_path_fn,
    headless_min_rss: int = HEADLESS_MIN_RSS_BYTES,
) -> list[ForceQuitEntry]:
    """Group live GUI applications and heavy background user scopes for Force Quit."""
    protected = compute_protected_pids(samples, self_pid, uid)
    children: dict[int, list[int]] = {}
    scope_pids: dict[str, list[int]] = {}
    scope_names: dict[str, str] = {}

    for pid, proc in samples.items():
        children.setdefault(proc.ppid, []).append(pid)
        if pid in protected:
            continue
        iso = isolated_user_scope(proc.cgroup_rel, uid)
        if iso is not None:
            scope_rel, scope_name = iso
            scope_pids.setdefault(scope_rel, []).append(pid)
            scope_names[scope_rel] = scope_name

    groups: dict[str, dict] = {}
    claimed_scopes: set[str] = set()
    claimed_pids: set[int] = set()

    for win in live_windows or ():
        pid = int(win.get('pid') or 0)
        app_id = str(win.get('app_id') or '')
        title = str(win.get('title') or '')
        instance = str(win.get('instance') or '')
        if pid in protected:
            continue
        proc = samples.get(pid)
        scope_rel = ''
        cgroup_fs = ''
        if proc is not None:
            iso = isolated_user_scope(proc.cgroup_rel, uid)
            if iso is not None:
                scope_rel = iso[0]
                cgroup_fs = cgroup_path_fn(scope_rel)

        if resolver is not None:
            display = resolver.display_name(app_id, title, instance) or app_id or title or (proc.comm if proc else 'Application')
        else:
            display = app_id or title or (proc.comm if proc else 'Application')

        key = f'scope:{scope_rel}' if scope_rel else f'app:{(app_id or display).lower()}'
        grp = groups.get(key)
        if grp is None:
            grp = {
                'key': key,
                'name': display,
                'app_id': app_id,
                'instance': instance,
                'pids': set(),
                'window_count': 0,
                'unresponsive': False,
                'cgroup_path': cgroup_fs,
                'kind': 'app',
            }
            groups[key] = grp
        grp['window_count'] += 1
        if win.get('unresponsive'):
            grp['unresponsive'] = True
        if not grp['app_id'] and app_id:
            grp['app_id'] = app_id
        if scope_rel:
            claimed_scopes.add(scope_rel)
            for spid in scope_pids.get(scope_rel, ()):
                if spid not in protected:
                    grp['pids'].add(spid)
        elif pid > 0 and pid in samples:
            for dpid in _collect_descendants(pid, children, protected):
                grp['pids'].add(dpid)

    for grp in groups.values():
        claimed_pids.update(grp['pids'])

    # Add heavy non-GUI user scopes (e.g. podman containers, background workers) that
    # are consuming substantial RAM even though they have no Wayland window.
    for scope_rel, pids in scope_pids.items():
        if scope_rel in claimed_scopes:
            continue
        unclaimed = [p for p in pids if p not in claimed_pids and p not in protected]
        if not unclaimed:
            continue
        total_rss = sum(samples[p].rss_bytes for p in unclaimed if p in samples)
        cgroup_fs = cgroup_path_fn(scope_rel)
        is_paused = bool(cgroup_fs and cgroup_fs in paused_cgroups)
        if total_rss < headless_min_rss and not is_paused:
            continue
        sorted_pids = sorted(unclaimed, key=lambda p: samples[p].rss_bytes if p in samples else 0, reverse=True)
        comms = [samples[p].comm for p in sorted_pids if p in samples]
        name = friendly_scope_name(scope_names.get(scope_rel, ''), comms)
        key = f'scope:{scope_rel}'
        groups[key] = {
            'key': key,
            'name': name,
            'app_id': '',
            'instance': '',
            'pids': set(unclaimed),
            'window_count': 0,
            'unresponsive': False,
            'cgroup_path': cgroup_fs,
            'kind': 'scope',
        }

    entries: list[ForceQuitEntry] = []
    for grp in groups.values():
        pid_list = sorted(
            (p for p in grp['pids'] if p in samples),
            key=lambda p: samples[p].rss_bytes,
            reverse=True,
        )
        if not pid_list:
            continue
        rss_total = sum(samples[p].rss_bytes for p in pid_list)
        pid_pairs = tuple((p, samples[p].starttime) for p in pid_list)
        cgroup_path = grp['cgroup_path']
        entries.append(
            ForceQuitEntry(
                key=grp['key'],
                name=grp['name'],
                app_id=grp['app_id'],
                instance=grp['instance'],
                rss_bytes=rss_total,
                pids=pid_pairs,
                window_count=grp['window_count'],
                unresponsive=bool(grp['unresponsive']),
                paused=bool(cgroup_path and cgroup_path in paused_cgroups),
                cgroup_path=cgroup_path,
                kind=grp['kind'],
            )
        )

    entries.sort(key=lambda e: (not e.unresponsive, not e.paused, -e.rss_bytes, e.name.lower()))
    return entries


class ForceQuitController:
    """Manages the Force Quit Applications and Low-Memory Recovery overlay."""

    def __init__(
        self,
        desktop,
        out_dir: Path | None = None,
        *,
        backend: SystemMemoryBackend | None = None,
        test_mode: bool = False,
        clock=time.monotonic,
    ):
        self.desktop = desktop
        self.out_dir = out_dir
        self.backend = backend or SystemMemoryBackend()
        self.test_mode = test_mode
        self.clock = clock

        self.visible = False
        self.mode = 'manual'  # 'manual' or 'low_memory'
        self.entries: list[ForceQuitEntry] = []
        self.selected_index = 0
        self.confirm_target: ForceQuitEntry | None = None
        self.status_text = ''
        self.memory_status = MemoryStatus(0, 0, 0, 0, 0.0)
        self.paused_cgroups: set[str] = set()
        self._last_low_memory_dismiss = -LOW_MEMORY_COOLDOWN_S

        self._refresh_source: int | None = None
        self._psi_fd: int | None = None
        self._psi_watch: int | None = None
        self._trigger_monitor = None
        self._test_monitor = None

        self._watch_triggers()
        if not self.test_mode:
            self._setup_psi_watch()

    def _watch_triggers(self) -> None:
        if self.out_dir is None:
            return
        self._trigger_path = self.out_dir / 'show-force-quit'
        try:
            self._trigger_monitor = Gio.File.new_for_path(str(self._trigger_path)).monitor_file(
                Gio.FileMonitorFlags.NONE, None
            )
            self._trigger_monitor.connect('changed', self._on_trigger_file)
            GLib.idle_add(self._on_trigger_file)
        except Exception:
            self._trigger_monitor = None

    def _on_trigger_file(self, *_args) -> bool:
        if not self._trigger_path.exists():
            return False
        try:
            self._trigger_path.unlink(missing_ok=True)
        except OSError:
            pass
        self.toggle_manual()
        return False

    def _setup_psi_watch(self) -> None:
        fd = self.backend.open_psi_fd()
        if fd is None:
            return
        self._psi_fd = fd
        self._psi_watch = GLib.io_add_watch(
            fd,
            GLib.IOCondition.PRI | GLib.IOCondition.ERR | GLib.IOCondition.HUP,
            self._on_psi_event,
        )

    def _on_psi_event(self, _fd, condition) -> bool:
        if condition & (GLib.IOCondition.ERR | GLib.IOCondition.HUP):
            self._close_psi_watch()
            return False
        if self.visible:
            return True
        if self._is_session_locked():
            return True
        if self.clock() - self._last_low_memory_dismiss < LOW_MEMORY_COOLDOWN_S:
            return True
        status = self.backend.memory_status()
        if is_critical_memory(status):
            self.show_low_memory()
        return True

    def _is_session_locked(self) -> bool:
        notifications = getattr(self.desktop, 'notifications', None)
        if notifications is not None and getattr(notifications, 'locked', False):
            return True
        return bool(getattr(self.desktop, '_was_locked', False))

    def _close_psi_watch(self) -> None:
        if self._psi_watch is not None:
            try:
                GLib.source_remove(self._psi_watch)
            except Exception:
                pass
            self._psi_watch = None
        if self._psi_fd is not None:
            try:
                os.close(self._psi_fd)
            except OSError:
                pass
            self._psi_fd = None

    def _stop_refresh(self) -> None:
        if self._refresh_source is not None:
            try:
                GLib.source_remove(self._refresh_source)
            except Exception:
                pass
            self._refresh_source = None

    def _start_refresh(self) -> None:
        self._stop_refresh()
        self._refresh_source = GLib.timeout_add(REFRESH_INTERVAL_MS, self._on_refresh_tick)

    def _on_refresh_tick(self) -> bool:
        if not self.visible:
            self._refresh_source = None
            return False
        if self.confirm_target is not None:
            # Keep the reviewed target frozen while confirmation is on screen.
            return True
        self._refresh_entries(keep_selection=True)
        self._present()
        return True

    def toggle_manual(self) -> None:
        if self.visible and self.mode == 'manual':
            self.hide()
        else:
            self.show_manual()

    def show_manual(self) -> None:
        self.mode = 'manual'
        self.confirm_target = None
        self.status_text = ''
        self.visible = True
        self._refresh_entries(keep_selection=False)
        self._start_refresh()
        self._present()

    def show_low_memory(self, *, force: bool = False) -> None:
        if not force and self._is_session_locked():
            return
        self.mode = 'low_memory'
        self.confirm_target = None
        self.status_text = ''
        self.visible = True
        self._refresh_entries(keep_selection=False)
        self._pause_top_hog()
        if self.paused_cgroups:
            self._refresh_entries(keep_selection=True)
        self._start_refresh()
        self._present()

    def _pause_top_hog(self) -> None:
        """Pause the single highest-RSS isolated user scope during a low-memory crisis."""
        candidates = [e for e in self.entries if e.cgroup_path]
        if not candidates:
            return
        top = max(candidates, key=lambda e: e.rss_bytes)
        if top.cgroup_path in self.paused_cgroups:
            return
        if self.backend.set_cgroup_freeze(top.cgroup_path, True):
            self.paused_cgroups.add(top.cgroup_path)

    def _unpause_all(self) -> None:
        for cg in list(self.paused_cgroups):
            self.backend.set_cgroup_freeze(cg, False)
            self.paused_cgroups.discard(cg)

    def hide(self) -> None:
        was_low_mem = self.visible and self.mode == 'low_memory'
        self.visible = False
        self.confirm_target = None
        self._stop_refresh()
        self._unpause_all()
        if was_low_mem:
            self._last_low_memory_dismiss = self.clock()
        layers = getattr(self.desktop, 'layers', None)
        if layers is not None and getattr(layers, 'dialogs', None) is not None:
            layers.dialogs.hide('forceQuit')

    def shutdown(self) -> None:
        self._close_psi_watch()
        self._stop_refresh()
        self._unpause_all()
        self.visible = False
        self.confirm_target = None

    def _refresh_entries(self, *, keep_selection: bool) -> None:
        selected_key = ''
        if keep_selection and 0 <= self.selected_index < len(self.entries):
            selected_key = self.entries[self.selected_index].key

        self.memory_status = self.backend.memory_status()
        samples = self.backend.sample_processes()
        switcher = getattr(self.desktop, 'switcher', None)
        live_windows = list(getattr(switcher, 'live_windows', ()) or ())
        resolver = getattr(switcher, 'resolver', None)
        self.entries = collect_force_quit_entries(
            samples,
            live_windows,
            resolver,
            uid=self.backend.uid,
            self_pid=os.getpid(),
            paused_cgroups=self.paused_cgroups,
            cgroup_path_fn=self.backend.cgroup_fs_path,
        )
        if selected_key:
            for idx, entry in enumerate(self.entries):
                if entry.key == selected_key:
                    self.selected_index = idx
                    return
        self.selected_index = min(self.selected_index, max(0, len(self.entries) - 1))

    def _present(self) -> None:
        layers = getattr(self.desktop, 'layers', None)
        if layers is None or getattr(layers, 'dialogs', None) is None:
            return
        layers.dialogs.offer_force_quit(self)

    def handle_action(self, action: str, index: int = 0) -> None:
        if not self.visible:
            return
        if action == 'cancel':
            if self.confirm_target is not None:
                self.confirm_target = None
                self._present()
            else:
                self.hide()
        elif action == 'select':
            if self.confirm_target is None and 0 <= index < len(self.entries):
                self.selected_index = index
        elif action == 'request_kill':
            if self.confirm_target is not None:
                return
            idx = index if 0 <= index < len(self.entries) else self.selected_index
            if 0 <= idx < len(self.entries):
                self.selected_index = idx
                self.confirm_target = self.entries[idx]
                self._present()
        elif action == 'confirm_kill':
            target = self.confirm_target
            self.confirm_target = None
            if target is not None:
                self._execute_force_quit(target)
                self._present()
        elif action == 'activity':
            self.hide()
            open_act = getattr(self.desktop, 'open_activity', None)
            if callable(open_act):
                open_act()

    def _execute_force_quit(self, target: ForceQuitEntry) -> None:
        samples = self.backend.sample_processes()
        protected = compute_protected_pids(samples, os.getpid(), self.backend.uid)
        verified_pids = [
            pid for pid, start in target.pids
            if pid not in protected and self.backend.verify_pid(pid, start)
        ]

        killed = False
        if verified_pids:
            if target.cgroup_path and self.backend.kill_cgroup(target.cgroup_path):
                killed = True
            else:
                for pid in verified_pids:
                    if self.backend.kill_pid(pid):
                        killed = True

        if target.cgroup_path and target.cgroup_path in self.paused_cgroups:
            self.backend.set_cgroup_freeze(target.cgroup_path, False)
            self.paused_cgroups.discard(target.cgroup_path)

        # Refresh after killing; if the process is still tearing down in /proc for a few ms,
        # omit the killed key from this immediate view and let the next 2s tick re-read.
        self._refresh_entries(keep_selection=False)
        if killed:
            self.entries = [e for e in self.entries if e.key != target.key]
            self.selected_index = min(self.selected_index, max(0, len(self.entries) - 1))
            freed = f' \u00b7 Freed {target.memory_text}' if target.rss_bytes > 0 else ''
            self.status_text = f'Force quit {target.name}{freed}'
        else:
            self.status_text = f'{target.name} had already closed'
