# SPDX-License-Identifier: GPL-2.0-or-later
"""Lazy backend for System Settings -> Backups & Restore.

Communicates with the Slice 2A helper at $LUMEN_HISTORY_HELPER (or
/usr/lib/lumenstep/restore/history) using single-line JSON over stdout and
passing secrets strictly on stdin, never in argv, environment variables,
exceptions, or logs.

Imported lazily by desktop/settings.py only when Backups & Restore opens or a
backups.* action runs, so the idle shell has zero extra imports or wakeups.
"""
from __future__ import annotations

from datetime import datetime, timezone
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import threading
import time

try:
    from gi.repository import Gio, GLib
except ImportError:
    Gio = GLib = None

import backup_secrets

DEFAULT_HELPER = '/usr/lib/lumenstep/restore/history'
DEFAULT_AS_ROOT = '/usr/lib/lumenstep/as-root'
UDISKS_BUS = 'org.freedesktop.UDisks2'
UDISKS_ROOT = '/org/freedesktop/UDisks2'
UDISKS_BLOCK = 'org.freedesktop.UDisks2.Block'
OBJECT_MANAGER = 'org.freedesktop.DBus.ObjectManager'
PROPERTIES_IFACE = 'org.freedesktop.DBus.Properties'
ACTIVITY_ID = 'backups:job'
REMINDER_KEY = 'backups:drive-overdue'
UNLOCK_KEY = 'backups:unlock-needed'
REMINDER_DAYS = 14
DEFAULT_HOTPLUG_DEBOUNCE_MS = 600
DEFAULT_HOURLY_SECONDS = 3600
DEFAULT_AUTO_COOLDOWN_SECONDS = 3300
DEFAULT_AUTO_EXCLUDED = (
    'Caches',
    'Trash',
    'Containers',
    'Downloaded AI models',
    'Virtual machines',
)
PROTECTED_MOUNTS = frozenset({'/', '/home', '/boot', '/boot/efi', '/cdrom', '/isodevice'})

# Single lowercase tokens so user-facing sanitization never prints internal names.
_BANNED_TERMS = (
    'btrfs-progs',
    'cryptsetup-bin',
    'grub-btrfs',
    'btrfs',
    'snapper',
    'udisks2',
    'udisks',
    'polkit',
    'systemd',
    'd-bus',
    'dbus',
    'rclone',
    'gvfs',
    'labwc',
    'compositor',
    'cryptsetup',
    'luks2',
    'luks',
    'subvolume',
    '@snapshots',
    '@rootfs',
    '@home',
    'ficlone',
    'reflink',
    'qgroup',
    'csum',
    'apt',
    'cups',
)
_BANNED_RE = re.compile(
    r'(?<![a-z0-9_])(?:' + '|'.join(re.escape(term) for term in _BANNED_TERMS) + r')(?![a-z0-9_])',
    re.IGNORECASE,
)


def helper_path() -> str:
    override = (os.getenv('LUMEN_HISTORY_HELPER') or '').strip()
    return override if override else DEFAULT_HELPER


def _helper_command(args: list[str], *, personal: bool = True) -> list[str]:
    """Use as-root for privileged backup actions on installed personal sessions."""
    exe = helper_path()
    has_override = bool((os.getenv('LUMEN_HISTORY_HELPER') or '').strip())
    if (args and args[0] in ('backup-setup', 'backup-run')
            and personal and os.geteuid() != 0 and not has_override):
        as_root_bin = (os.getenv('LUMEN_AS_ROOT') or '').strip() or DEFAULT_AS_ROOT
        if os.path.isfile(as_root_bin) and os.access(as_root_bin, os.X_OK):
            return [as_root_bin, exe, *args]
    return [exe, *args]


def history_config_path(config_path: Path | None = None) -> Path:
    if config_path is not None:
        return Path(config_path)
    override = (os.getenv('LUMEN_HISTORY_CONFIG') or '').strip()
    if override:
        return Path(os.path.abspath(os.path.expanduser(override)))
    xdg = (os.getenv('XDG_CONFIG_HOME') or '').strip()
    if xdg:
        return Path(os.path.abspath(xdg)) / 'lumenstep' / 'history.json'
    return Path.home() / '.config' / 'lumenstep' / 'history.json'


def read_paired_config(config_path: Path | None = None) -> dict | None:
    """Read paired backup drive metadata from history.json without spawning a helper."""
    path = history_config_path(config_path)
    try:
        fd = os.open(path, os.O_RDONLY | getattr(os, 'O_NOFOLLOW', 0) | getattr(os, 'O_CLOEXEC', 0))
    except OSError:
        return None
    try:
        with os.fdopen(fd, 'rb') as handle:
            fd = -1
            raw = json.loads(handle.read(256 * 1024).decode('utf-8'))
    except (OSError, ValueError, UnicodeDecodeError):
        return None
    finally:
        if fd >= 0:
            try:
                os.close(fd)
            except OSError:
                pass
    if not isinstance(raw, dict):
        return None
    drive = raw.get('backup_drive')
    if not isinstance(drive, dict):
        return None
    return {
        'configured': True,
        'uuid': _str_value(drive.get('uuid')),
        'luks_uuid': _str_value(drive.get('luks_uuid')),
        'fs_uuid': _str_value(drive.get('fs_uuid')),
        'name': _str_value(drive.get('name')) or 'Backup Drive',
        'encrypted': bool(drive.get('encrypted', False)),
        'last_backup': _str_value(drive.get('last_backup')),
    }


def paired_uuids(drive: dict | None) -> set[str]:
    if not isinstance(drive, dict):
        return set()
    return {
        _str_value(drive.get(key))
        for key in ('uuid', 'luks_uuid', 'fs_uuid')
        if _str_value(drive.get(key))
    }


def primary_uuids_for_presence(drive: dict | None) -> set[str]:
    """Track outer encrypted device UUID alone so mapper open/close never oscillates presence."""
    if not isinstance(drive, dict):
        return set()
    luks_uuid = _str_value(drive.get('luks_uuid'))
    if drive.get('encrypted') and luks_uuid:
        return {luks_uuid}
    return paired_uuids(drive)


def _unwrap_variant(value):
    if hasattr(value, 'unpack') and callable(value.unpack):
        try:
            return value.unpack()
        except Exception:
            return value
    return value


def sanitize_user_message(raw, fallback: str) -> str:
    """Return calm plain-language copy free of internal tool or package names."""
    if not isinstance(raw, str):
        return fallback
    cleaned = ' '.join(raw.split())
    if not cleaned:
        return fallback
    if _BANNED_RE.search(cleaned):
        print(f'backups: filtered technical message: {cleaned}', file=sys.stderr, flush=True)
        return fallback
    return cleaned


def _int_value(value, default: int = 0) -> int:
    try:
        return max(0, int(value))
    except (TypeError, ValueError):
        return default


def _str_value(value) -> str:
    return value.strip() if isinstance(value, str) else ''


def _default_scrub(raw=None) -> dict:
    src = raw if isinstance(raw, dict) else {}
    state = _str_value(src.get('state')).lower()
    if state not in ('healthy', 'warning', 'unknown'):
        state = 'unknown'
    return {
        'state': state,
        'checked': _str_value(src.get('checked')),
        'errors': _int_value(src.get('errors')),
    }


def _default_backup_drive(raw=None) -> dict:
    src = raw if isinstance(raw, dict) else {}
    return {
        'configured': bool(src.get('configured')),
        'connected': bool(src.get('connected')),
        'uuid': _str_value(src.get('uuid')),
        'luks_uuid': _str_value(src.get('luks_uuid')),
        'fs_uuid': _str_value(src.get('fs_uuid')),
        'name': _str_value(src.get('name')),
        'encrypted': bool(src.get('encrypted')),
        'locked': bool(src.get('locked')),
        'password_saved': bool(src.get('password_saved')),
        'last_backup': _str_value(src.get('last_backup')),
        'used_bytes': _int_value(src.get('used_bytes')),
        'total_bytes': _int_value(src.get('total_bytes')),
        'mount_path': _str_value(src.get('mount_path')),
    }


def _disk_name_for_device(device: str) -> str:
    base = Path(device).name
    if base.startswith(('nvme', 'mmcblk', 'loop')):
        match = re.match(r'^((?:nvme\d+n\d+|mmcblk\d+|loop\d+))p\d+$', base)
        if match:
            return match.group(1)
        return base
    return re.sub(r'\d+$', '', base)


def _protected_devices(proc_mounts: Path) -> set[str]:
    protected: set[str] = set()
    try:
        lines = proc_mounts.read_text(encoding='utf-8', errors='replace').splitlines()
    except OSError:
        return protected
    for line in lines:
        parts = line.split()
        if len(parts) < 2:
            continue
        source, target = parts[0], parts[1]
        if target in PROTECTED_MOUNTS and source.startswith('/dev/'):
            protected.add(source)
            disk = _disk_name_for_device(source)
            if disk:
                protected.add(f'/dev/{disk}')
    return protected


def _volume_is_protected(volume: str) -> bool:
    vol = _str_value(volume)
    if not vol:
        return False
    if vol in PROTECTED_MOUNTS:
        return True
    for part in re.split(r'\s+', vol):
        if part in PROTECTED_MOUNTS:
            return True
    return False


def filter_removable_drives(
    drives,
    *,
    sysfs: Path | None = None,
    proc_mounts: Path | None = None,
) -> list[dict]:
    """Keep only removable drives safe for backup setup."""
    if not isinstance(drives, list):
        return []
    sys_block = Path(sysfs) if sysfs is not None else Path('/sys/block')
    mounts_file = Path(proc_mounts) if proc_mounts is not None else Path('/proc/mounts')
    blocked = _protected_devices(mounts_file)
    result: list[dict] = []
    seen: set[str] = set()
    for item in drives:
        if not isinstance(item, dict):
            continue
        device = _str_value(item.get('device'))
        if not device.startswith('/dev/') or device in seen:
            continue
        if item.get('internal') is True or item.get('removable') is False:
            continue
        disk = _disk_name_for_device(device)
        if device in blocked or (disk and f'/dev/{disk}' in blocked):
            continue
        volumes = [str(v).strip() for v in (item.get('volumes') or []) if str(v).strip()]
        if any(_volume_is_protected(v) for v in volumes):
            continue
        removable_flag = sys_block / disk / 'removable' if disk else None
        if removable_flag is not None and removable_flag.exists():
            try:
                if removable_flag.read_text(encoding='utf-8').strip() == '0':
                    continue
            except OSError:
                continue
        seen.add(device)
        result.append({
            'device': device,
            'name': _str_value(item.get('name')) or Path(device).name,
            'size_bytes': _int_value(item.get('size_bytes')),
            'volumes': volumes,
        })
    return result


def unavailable_status(*, personal: bool = True, reason: str = '') -> dict:
    """Calm fallback when the history helper is not present."""
    if not reason:
        if not personal:
            reason = 'File History is turned off in Preview.'
        else:
            reason = 'File History is not available on this computer right now.'
    return {
        'available': False,
        'filesystem': 'directory',
        'local_enabled': False,
        'snapshot_count': 0,
        'oldest': '',
        'latest': '',
        'history_bytes': 0,
        'free_bytes': 0,
        'total_bytes': 0,
        'excluded': [],
        'auto_excluded': list(DEFAULT_AUTO_EXCLUDED),
        'scrub': _default_scrub(),
        'backup_drive': _default_backup_drive(),
        'removable_drives': [],
        'reason': sanitize_user_message(reason, 'File History is not available on this computer right now.'),
        'busy': False,
        'job': {},
        'error': '',
        'note': '',
        'paused_battery_saver': False,
    }


def parse_status_payload(
    raw,
    *,
    sysfs: Path | None = None,
    proc_mounts: Path | None = None,
) -> dict:
    if not isinstance(raw, dict):
        return unavailable_status()
    filesystem = _str_value(raw.get('filesystem')).lower()
    if filesystem not in ('btrfs', 'directory'):
        filesystem = 'directory'
    excluded_raw = raw.get('excluded') if isinstance(raw.get('excluded'), list) else []
    excluded = [str(p).strip() for p in excluded_raw if isinstance(p, str) and str(p).strip()]
    auto_raw = raw.get('auto_excluded') if isinstance(raw.get('auto_excluded'), list) else list(DEFAULT_AUTO_EXCLUDED)
    auto_excluded = [str(p).strip() for p in auto_raw if isinstance(p, str) and str(p).strip()]
    if not auto_excluded:
        auto_excluded = list(DEFAULT_AUTO_EXCLUDED)
    return {
        'available': bool(raw.get('available')),
        'filesystem': filesystem,
        'local_enabled': bool(raw.get('local_enabled')),
        'snapshot_count': _int_value(raw.get('snapshot_count')),
        'oldest': _str_value(raw.get('oldest')),
        'latest': _str_value(raw.get('latest')),
        'history_bytes': _int_value(raw.get('history_bytes')),
        'free_bytes': _int_value(raw.get('free_bytes')),
        'total_bytes': _int_value(raw.get('total_bytes')),
        'excluded': excluded,
        'auto_excluded': auto_excluded,
        'scrub': _default_scrub(raw.get('scrub')),
        'backup_drive': _default_backup_drive(raw.get('backup_drive')),
        'removable_drives': filter_removable_drives(
            raw.get('removable_drives'),
            sysfs=sysfs,
            proc_mounts=proc_mounts,
        ),
        'reason': sanitize_user_message(raw.get('reason'), ''),
    }


def _parse_json_line(line: str):
    line = (line or '').strip()
    if not line:
        return None
    try:
        data = json.loads(line)
    except ValueError:
        return None
    return data if isinstance(data, dict) else None


def _parse_timestamp_days_ago(value: str, now: datetime) -> float | None:
    text = _str_value(value)
    if not text:
        return None
    match = re.match(r'^(\d+(?:\.\d+)?)\s+days?\s+ago$', text, re.IGNORECASE)
    if match:
        return float(match.group(1))
    if re.fullmatch(r'\d+(?:\.\d+)?', text):
        try:
            dt = datetime.fromtimestamp(float(text), tz=timezone.utc)
            return max(0.0, (now - dt).total_seconds() / 86400.0)
        except (OverflowError, OSError, ValueError):
            return None
    iso = text[:-1] + '+00:00' if text.endswith('Z') else text
    try:
        dt = datetime.fromisoformat(iso)
    except ValueError:
        return None
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=timezone.utc)
    return max(0.0, (now - dt).total_seconds() / 86400.0)


def read_battery_saver_file(runtime_dir: Path | None = None) -> bool:
    base = runtime_dir
    if base is None:
        env = os.getenv('LUMEN_RUN') or os.getenv('XDG_RUNTIME_DIR') or ''
        if not env:
            return False
        base = Path(env)
    path = Path(base) / 'battery-saver.json'
    try:
        data = json.loads(path.read_text(encoding='utf-8'))
    except (OSError, ValueError):
        return False
    return bool(data.get('saver_active')) if isinstance(data, dict) else False


def reminder_state_path(state_home: Path | None = None) -> Path:
    if state_home is not None:
        base = Path(state_home)
    else:
        raw = os.getenv('XDG_STATE_HOME') or ''
        base = Path(raw) if raw else (Path.home() / '.local' / 'state')
    return base / 'lumenstep' / 'backup-reminder.json'


def _read_reminder_state(path: Path) -> dict:
    try:
        data = json.loads(path.read_text(encoding='utf-8'))
    except (OSError, ValueError):
        return {}
    return data if isinstance(data, dict) else {}


def _write_reminder_state(path: Path, data: dict) -> None:
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
        tmp = path.with_suffix('.json.tmp')
        tmp.write_text(json.dumps(data, indent=2) + '\n', encoding='utf-8')
        os.chmod(tmp, 0o600)
        os.replace(tmp, path)
    except OSError as exc:
        print(f'backups: could not save reminder state: {exc}', file=sys.stderr, flush=True)


def run_helper_json(args: list[str], *, stdin_payload: dict | None = None, timeout: float = 15.0) -> tuple[int, list[dict], str]:
    """Run the history helper synchronously and return (returncode, json_events, stderr)."""
    exe = helper_path()
    if not exe or not (os.path.isfile(exe) and os.access(exe, os.X_OK)):
        return 127, [], 'missing'
    stdin_text = (json.dumps(stdin_payload) + '\n') if stdin_payload is not None else None
    try:
        proc = subprocess.run(
            [exe, *args],
            input=stdin_text,
            capture_output=True,
            text=True,
            timeout=timeout,
            check=False,
        )
    except (OSError, subprocess.SubprocessError) as exc:
        print(f'backups: helper failed for {args[0] if args else ""}: {exc.__class__.__name__}', file=sys.stderr, flush=True)
        return 1, [], 'failed'
    events = []
    for line in (proc.stdout or '').splitlines():
        parsed = _parse_json_line(line)
        if parsed is not None:
            events.append(parsed)
    return proc.returncode, events, proc.stderr or ''


def read_history_bytes(*, timeout: float = 1.0) -> int:
    """Return local File History bytes safely for System Settings -> About."""
    code, events, _ = run_helper_json(['status'], timeout=timeout)
    if code != 0:
        return 0
    for event in reversed(events):
        if event.get('event') == 'status' or 'history_bytes' in event:
            return _int_value(event.get('history_bytes'))
    return 0


class BackupsService:
    """Owns asynchronous helper requests, progress streaming, and 14-day reminders."""

    def __init__(
        self,
        *,
        schedule=None,
        on_change=None,
        activities=None,
        notify=None,
        clear_notify=None,
        is_battery_saver=None,
        personal: bool = True,
        state_home: Path | None = None,
        config_path: Path | None = None,
        runtime_dir: Path | None = None,
        sysfs: Path | None = None,
        proc_mounts: Path | None = None,
        secrets=None,
        system_bus=None,
        hotplug_debounce_ms: int = DEFAULT_HOTPLUG_DEBOUNCE_MS,
        hourly_interval_seconds: int = DEFAULT_HOURLY_SECONDS,
        auto_cooldown_seconds: int = DEFAULT_AUTO_COOLDOWN_SECONDS,
        now_fn=None,
        mono_fn=None,
    ):
        self._schedule = schedule or (lambda fn: fn())
        self._on_change = on_change or (lambda: None)
        self._activities = activities
        self._notify = notify
        self._clear_notify = clear_notify
        self._runtime_dir = Path(runtime_dir) if runtime_dir is not None else None
        if is_battery_saver is not None:
            self._is_battery_saver = is_battery_saver
        else:
            self._is_battery_saver = lambda: read_battery_saver_file(self._runtime_dir)
        self._personal = bool(personal)
        self._state_home = state_home
        self._config_path = Path(config_path) if config_path is not None else None
        self._sysfs = sysfs
        self._proc_mounts = proc_mounts
        self._secrets = secrets if secrets is not None else backup_secrets.open_store(self._personal)
        self._system_bus = system_bus
        self._hotplug_debounce_ms = max(0, int(hotplug_debounce_ms))
        self._hourly_interval_seconds = max(1, int(hourly_interval_seconds))
        self._auto_cooldown_seconds = max(0, int(auto_cooldown_seconds))
        self._now_fn = now_fn or (lambda: datetime.now(timezone.utc))
        self._mono_fn = mono_fn or time.monotonic

        self._lock = threading.Lock()
        self._active = False
        self._proc: subprocess.Popen | None = None
        self._cancel_requested = False
        self._state = unavailable_status(personal=self._personal)
        self._loaded = False

        self._monitoring = False
        self._monitor_closed = False
        self._bus = None
        self._bus_subs: list[int] = []
        self._drive_object_paths: set[str] = set()
        self._drive_present_on_bus = False
        self._debounce_source = 0
        self._hourly_source = 0
        self._battery_monitor = None
        self._pending_battery_resume = False
        self._unlock_notified_uuid = ''
        self._last_job_end_mono = 0.0

    def _lookup_saved_password(self, drive_info: dict | None) -> str:
        if not isinstance(drive_info, dict):
            return ''
        seen: set[str] = set()
        for key in ('uuid', 'luks_uuid', 'fs_uuid'):
            ident = _str_value(drive_info.get(key))
            if not ident or ident in seen:
                continue
            seen.add(ident)
            secret = self._secrets.get(ident)
            if secret:
                return secret
        return ''

    def _attach_password_saved(self, raw_status: dict) -> dict:
        if not isinstance(raw_status, dict):
            return raw_status
        drive = raw_status.get('backup_drive')
        if not isinstance(drive, dict):
            return raw_status
        out = dict(raw_status)
        drive_copy = dict(drive)
        if drive_copy.get('configured') and drive_copy.get('encrypted'):
            drive_copy['password_saved'] = bool(self._lookup_saved_password(drive_copy))
        else:
            drive_copy['password_saved'] = False
        out['backup_drive'] = drive_copy
        return out

    def _drop_saved_passwords(self, drive_info: dict | None) -> None:
        for ident in paired_uuids(drive_info):
            self._secrets.drop(ident)

    def _current_paired_info(self) -> dict | None:
        paired = read_paired_config(self._config_path)
        if paired is not None:
            return paired
        with self._lock:
            drive = dict(self._state.get('backup_drive') or {})
        if drive.get('configured'):
            return drive
        return None

    def _is_in_job(self) -> bool:
        with self._lock:
            return bool(self._state.get('job')) or (self._proc is not None and self._proc.poll() is None)

    def _remove_source(self, source_id: int) -> None:
        if source_id and GLib is not None:
            try:
                GLib.source_remove(source_id)
            except Exception:
                pass

    def _arm_hourly_timer(self) -> None:
        if self._hourly_source or GLib is None:
            return
        self._hourly_source = GLib.timeout_add_seconds(self._hourly_interval_seconds, self.handle_hourly_tick)

    def _cancel_hourly_timer(self) -> None:
        if self._hourly_source:
            src, self._hourly_source = self._hourly_source, 0
            self._remove_source(src)

    def _cancel_debounce_timer(self) -> None:
        if self._debounce_source:
            src, self._debounce_source = self._debounce_source, 0
            self._remove_source(src)

    def _battery_file_path(self) -> Path | None:
        base = self._runtime_dir
        if base is None:
            env = (os.getenv('LUMEN_RUN') or os.getenv('XDG_RUNTIME_DIR') or '').strip()
            if not env:
                return None
            base = Path(env)
        return base / 'battery-saver.json'

    def _arm_battery_watch(self) -> None:
        if self._battery_monitor is not None or Gio is None:
            return
        path = self._battery_file_path()
        if path is None:
            return
        try:
            monitor = Gio.File.new_for_path(str(path)).monitor_file(Gio.FileMonitorFlags.NONE, None)
            monitor.connect('changed', lambda *_: self.handle_battery_saver_changed())
            self._battery_monitor = monitor
        except (OSError, Exception):
            self._battery_monitor = None

    def _cancel_battery_watch(self) -> None:
        if self._battery_monitor is not None:
            try:
                self._battery_monitor.cancel()
            except Exception:
                pass
            self._battery_monitor = None

    def _set_drive_present(self, present: bool) -> None:
        self._drive_present_on_bus = bool(present)
        if present:
            self._arm_hourly_timer()
            if callable(self._clear_notify):
                self._clear_notify(REMINDER_KEY)
        else:
            self._cancel_debounce_timer()
            self._cancel_hourly_timer()
            self._pending_battery_resume = False
            self._cancel_battery_watch()
            self._unlock_notified_uuid = ''
            if callable(self._clear_notify):
                self._clear_notify(UNLOCK_KEY)

    @staticmethod
    def _is_outer_matching_block(obj_path: str, block_props: dict, paired: dict) -> bool:
        if not isinstance(block_props, dict):
            return False
        wanted = primary_uuids_for_presence(paired)
        if not wanted:
            return False
        backing = str(_unwrap_variant(block_props.get('CryptoBackingDevice')) or '/')
        if backing != '/' or '/block_devices/dm_' in obj_path or 'lumenstep-backup-' in obj_path:
            return False
        id_uuid = _str_value(_unwrap_variant(block_props.get('IdUUID')))
        return bool(id_uuid and id_uuid in wanted)

    def _schedule_hotplug_backup(self) -> None:
        self._cancel_debounce_timer()
        if GLib is None:
            self._on_hotplug_settled()
            return
        if self._hotplug_debounce_ms <= 0:
            self._on_hotplug_settled()
            return
        self._debounce_source = GLib.timeout_add(self._hotplug_debounce_ms, self._on_hotplug_settled)

    def _on_hotplug_settled(self) -> bool:
        self._debounce_source = 0
        if not self._drive_present_on_bus or self._is_in_job():
            return False
        if self._last_job_end_mono and (self._mono_fn() - self._last_job_end_mono) < 3.0:
            return False
        self.run_backup(manual=False)
        return False

    def handle_managed_objects(self, objects: dict) -> None:
        paired = self._current_paired_info()
        if not paired:
            self._drive_object_paths.clear()
            self._set_drive_present(False)
            self.check_reminder({'configured': False})
            return
        matches = {
            str(obj_path)
            for obj_path, ifaces in (objects or {}).items()
            if isinstance(ifaces, dict) and self._is_outer_matching_block(
                str(obj_path), ifaces.get(UDISKS_BLOCK), paired
            )
        }
        self._drive_object_paths = matches
        if not matches:
            self._set_drive_present(False)
            self.check_reminder({**paired, 'configured': True, 'connected': False})
            return
        self._set_drive_present(True)
        self.check_reminder({**paired, 'configured': True, 'connected': True})
        days = _parse_timestamp_days_ago(paired.get('last_backup', ''), self._now_fn())
        if days is None or (days * 86400.0) >= self._auto_cooldown_seconds:
            self._schedule_hotplug_backup()

    def handle_udisks_added(self, obj_path: str, interfaces: dict) -> None:
        paired = self._current_paired_info()
        if not paired or not isinstance(interfaces, dict):
            return
        if not self._is_outer_matching_block(str(obj_path), interfaces.get(UDISKS_BLOCK), paired):
            return
        was_present = self._drive_present_on_bus
        self._drive_object_paths.add(str(obj_path))
        self._set_drive_present(True)
        if not was_present:
            self._unlock_notified_uuid = ''
            if self._active:
                self.refresh(quiet=True)
            self._schedule_hotplug_backup()

    def handle_udisks_properties_changed(self, obj_path: str, iface_name: str, changed: dict) -> None:
        if iface_name != UDISKS_BLOCK or not isinstance(changed, dict):
            return
        paired = self._current_paired_info()
        if not paired:
            return
        if 'IdUUID' not in changed:
            return
        props = {
            'IdUUID': changed.get('IdUUID'),
            'CryptoBackingDevice': changed.get('CryptoBackingDevice', '/'),
        }
        if not self._is_outer_matching_block(str(obj_path), props, paired):
            return
        was_present = self._drive_present_on_bus
        self._drive_object_paths.add(str(obj_path))
        self._set_drive_present(True)
        if not was_present:
            self._unlock_notified_uuid = ''
            if self._active:
                self.refresh(quiet=True)
            self._schedule_hotplug_backup()

    def handle_udisks_removed(self, obj_path: str, interfaces: list | tuple) -> None:
        path = str(obj_path)
        if path not in self._drive_object_paths:
            return
        if interfaces and UDISKS_BLOCK not in interfaces:
            return
        self._drive_object_paths.discard(path)
        if not self._drive_object_paths:
            self._set_drive_present(False)
            if self._active:
                self.refresh(quiet=True)

    def handle_hourly_tick(self) -> bool:
        if not self._drive_present_on_bus:
            self._hourly_source = 0
            return False
        if not self._is_in_job():
            self.run_backup(manual=False)
        return True

    def handle_battery_saver_changed(self) -> None:
        if (self._pending_battery_resume
                and self._drive_present_on_bus
                and not self._is_battery_saver()
                and not self._is_in_job()):
            self._pending_battery_resume = False
            self._cancel_battery_watch()
            self.run_backup(manual=False)

    def _query_managed_objects(self) -> None:
        bus = self._bus
        if bus is None:
            return

        def done(conn, result):
            if self._monitor_closed or not self._monitoring:
                return
            try:
                variant = conn.call_finish(result)
                objects = variant.unpack()[0] if variant is not None else {}
            except Exception:
                self.handle_managed_objects({})
                return
            self.handle_managed_objects(objects if isinstance(objects, dict) else {})

        try:
            bus.call(
                UDISKS_BUS,
                UDISKS_ROOT,
                OBJECT_MANAGER,
                'GetManagedObjects',
                None,
                GLib.VariantType('(a{oa{sa{sv}}})') if GLib is not None else None,
                Gio.DBusCallFlags.NONE,
                5000,
                None,
                done,
            )
        except Exception:
            self.handle_managed_objects({})

    def _attach_bus(self, bus) -> None:
        if self._monitor_closed or not self._monitoring or bus is None:
            return
        self._bus = bus

        def on_added(_conn, _sender, _path, _iface, _signal, params):
            try:
                obj_path, interfaces = params.unpack()
            except Exception:
                return
            self.handle_udisks_added(obj_path, interfaces)

        def on_removed(_conn, _sender, _path, _iface, _signal, params):
            try:
                obj_path, interfaces = params.unpack()
            except Exception:
                return
            self.handle_udisks_removed(obj_path, interfaces)

        def on_props(_conn, _sender, obj_path, _iface, _signal, params):
            try:
                iface_name, changed, _invalidated = params.unpack()
            except Exception:
                return
            self.handle_udisks_properties_changed(obj_path, iface_name, changed)

        def on_owner(_conn, _sender, _path, _iface, _signal, params):
            try:
                _name, _old_owner, new_owner = params.unpack()
            except Exception:
                return
            if new_owner:
                self._query_managed_objects()

        self._bus_subs = [
            bus.signal_subscribe(UDISKS_BUS, OBJECT_MANAGER, 'InterfacesAdded', UDISKS_ROOT, None,
                                 Gio.DBusSignalFlags.NONE, on_added),
            bus.signal_subscribe(UDISKS_BUS, OBJECT_MANAGER, 'InterfacesRemoved', UDISKS_ROOT, None,
                                 Gio.DBusSignalFlags.NONE, on_removed),
            bus.signal_subscribe(UDISKS_BUS, PROPERTIES_IFACE, 'PropertiesChanged', None, UDISKS_BLOCK,
                                 Gio.DBusSignalFlags.NONE, on_props),
            bus.signal_subscribe('org.freedesktop.DBus', 'org.freedesktop.DBus', 'NameOwnerChanged',
                                 '/org/freedesktop/DBus', UDISKS_BUS, Gio.DBusSignalFlags.NONE, on_owner),
        ]
        self._query_managed_objects()

    def start_monitoring(self) -> None:
        if self._monitoring or self._monitor_closed:
            return
        self._monitoring = True
        if Gio is None:
            self.handle_managed_objects({})
            return
        if self._system_bus is not None:
            self._attach_bus(self._system_bus)
            return

        def got_bus(_src, result):
            if self._monitor_closed or not self._monitoring:
                return
            try:
                bus = Gio.bus_get_finish(result)
            except Exception:
                self.handle_managed_objects({})
                return
            self._attach_bus(bus)

        try:
            Gio.bus_get(Gio.BusType.SYSTEM, None, got_bus)
        except Exception:
            self.handle_managed_objects({})

    def stop_monitoring(self) -> None:
        self._monitoring = False
        self._cancel_debounce_timer()
        self._cancel_hourly_timer()
        self._cancel_battery_watch()
        self._pending_battery_resume = False
        self._drive_object_paths.clear()
        self._drive_present_on_bus = False
        self._unlock_notified_uuid = ''
        if self._bus is not None:
            for sub_id in self._bus_subs:
                try:
                    self._bus.signal_unsubscribe(sub_id)
                except Exception:
                    pass
        self._bus_subs = []
        self._bus = None

    def shutdown(self) -> None:
        self._monitor_closed = True
        self.stop_monitoring()
        self.cancel_job()

    def snapshot(self) -> dict:
        with self._lock:
            out = dict(self._state)
            out['scrub'] = dict(self._state.get('scrub') or {})
            out['backup_drive'] = dict(self._state.get('backup_drive') or {})
            out['removable_drives'] = [dict(d) for d in (self._state.get('removable_drives') or [])]
            out['excluded'] = list(self._state.get('excluded') or [])
            out['auto_excluded'] = list(self._state.get('auto_excluded') or DEFAULT_AUTO_EXCLUDED)
            out['job'] = dict(self._state.get('job') or {})
            out['loaded'] = self._loaded
            return out

    def _emit(self) -> None:
        self._schedule(self._on_change)

    def _set_fields(self, **updates) -> None:
        with self._lock:
            self._state.update(updates)

    def _apply_status(self, raw_status: dict, *, note: str = '', error: str = '', busy: bool = False) -> None:
        parsed = parse_status_payload(raw_status, sysfs=self._sysfs, proc_mounts=self._proc_mounts)
        parsed.update(
            busy=busy,
            job={} if not busy else dict(self._state.get('job') or {}),
            error=sanitize_user_message(error, '') if error else '',
            note=sanitize_user_message(note, '') if note else '',
            paused_battery_saver=bool(self._state.get('paused_battery_saver')) if not note else False,
        )
        with self._lock:
            self._state = parsed
            self._loaded = True
        self.check_reminder(parsed.get('backup_drive'))
        self._emit()

    def _activity_command(self, command: str, _item=None) -> bool:
        if command == 'stop':
            self.cancel_job()
            return True
        if command == 'show':
            self._emit()
            return True
        return False

    def _publish_activity(self, *, label: str, status: str, completed: int, total: int, stopping: bool = False) -> None:
        if self._activities is None or not hasattr(self._activities, 'set_local'):
            return
        try:
            self._activities.set_local(
                ACTIVITY_ID,
                app_key='settings',
                app_id='LumenSettings',
                app_name='System Settings',
                icon_key='settings',
                label=label,
                status=status,
                completed=completed,
                total=total,
                can_stop=not stopping,
                stopping=stopping,
                command=self._activity_command,
            )
        except Exception as exc:
            print(f'backups: activity update failed: {exc.__class__.__name__}', file=sys.stderr, flush=True)

    def _drop_activity(self) -> None:
        if self._activities is None or not hasattr(self._activities, 'drop_local'):
            return
        try:
            self._activities.drop_local(ACTIVITY_ID)
        except Exception as exc:
            print(f'backups: activity clear failed: {exc.__class__.__name__}', file=sys.stderr, flush=True)

    def _helper_missing(self) -> bool:
        exe = helper_path()
        return not exe or not (os.path.isfile(exe) and os.access(exe, os.X_OK))

    def _run_on_thread(self, target) -> threading.Thread:
        thread = threading.Thread(target=target, daemon=True)
        thread.start()
        return thread

    def set_active(self, active: bool) -> None:
        self._active = bool(active)
        if self._active:
            self.refresh()

    def refresh(self, *, on_done=None, quiet: bool = False) -> None:
        if self._helper_missing():
            fallback = unavailable_status(personal=self._personal)
            with self._lock:
                self._state = fallback
                self._loaded = True
            self._emit()
            if on_done:
                self._schedule(on_done)
            return

        if not quiet:
            self._set_fields(busy=True, error='')
            self._emit()

        def worker():
            code, events, stderr = run_helper_json(['status'], timeout=10.0)
            status_ev = next((ev for ev in reversed(events) if ev.get('event') == 'status'), None)
            if code == 0 and status_ev is not None:
                enriched = self._attach_password_saved(status_ev)
                self._schedule(lambda: (self._apply_status(enriched), on_done and on_done()))
                return
            if code == 127:
                def missing():
                    with self._lock:
                        self._state = unavailable_status(personal=self._personal)
                        self._loaded = True
                    self._emit()
                    if on_done:
                        on_done()
                self._schedule(missing)
                return
            if stderr.strip():
                print(f'backups: status failed: {stderr.strip()}', file=sys.stderr, flush=True)
            def failed():
                self._set_fields(busy=False, error="Couldn't read File History status right now. Try again.")
                self._emit()
                if on_done:
                    on_done()
            self._schedule(failed)

        self._run_on_thread(worker)

    def _run_status_command(self, args: list[str], *, success_note: str, fail_note: str, on_done=None) -> None:
        if self._helper_missing():
            self._set_fields(error='File History is not available on this computer right now.')
            self._emit()
            return
        self._set_fields(busy=True, error='', note='')
        self._emit()

        def worker():
            code, events, stderr = run_helper_json(args, timeout=15.0)
            status_ev = next((ev for ev in reversed(events) if ev.get('event') == 'status'), None)
            if code == 0 and status_ev is not None:
                enriched = self._attach_password_saved(status_ev)
                self._schedule(lambda: (self._apply_status(enriched, note=success_note), on_done and on_done()))
                return
            if code == 0:
                code2, events2, _ = run_helper_json(['status'], timeout=10.0)
                status_ev2 = next((ev for ev in reversed(events2) if ev.get('event') == 'status'), None)
                if code2 == 0 and status_ev2 is not None:
                    enriched2 = self._attach_password_saved(status_ev2)
                    self._schedule(lambda: (self._apply_status(enriched2, note=success_note), on_done and on_done()))
                    return
            raw_err = next((ev.get('error') or ev.get('message') for ev in reversed(events) if ev.get('event') == 'error'), '')
            if stderr.strip():
                print(f'backups: {args[0]} failed: {stderr.strip()}', file=sys.stderr, flush=True)
            msg = sanitize_user_message(raw_err, fail_note)
            def failed():
                self._set_fields(busy=False, error=msg)
                self._emit()
                if on_done:
                    on_done()
            self._schedule(failed)

        self._run_on_thread(worker)

    def set_enabled(self, enabled: bool, *, on_done=None) -> None:
        flag = 'true' if enabled else 'false'
        note = 'File History is on.' if enabled else 'File History is paused.'
        self._run_status_command(
            ['set-enabled', flag],
            success_note=note,
            fail_note="Couldn't update File History right now. Try again.",
            on_done=on_done,
        )

    def create_milestone(self, label: str = '', *, kind: str = 'milestone', on_done=None) -> None:
        clean_label = _str_value(label)[:80]
        args = ['create', '--kind', _str_value(kind) or 'milestone']
        if clean_label:
            args.extend(['--label', clean_label])
        if self._helper_missing():
            self._set_fields(error='File History is not available on this computer right now.')
            self._emit()
            return
        self._set_fields(busy=True, error='', note='')
        self._emit()

        def worker():
            code, events, stderr = run_helper_json(args, timeout=20.0)
            if code == 0:
                code2, events2, _ = run_helper_json(['status'], timeout=10.0)
                status_ev = next((ev for ev in reversed(events2) if ev.get('event') == 'status'), None)
                note = f'Saved milestone “{clean_label}”.' if clean_label else 'Saved milestone.'
                if code2 == 0 and status_ev is not None:
                    enriched = self._attach_password_saved(status_ev)
                    self._schedule(lambda: (self._apply_status(enriched, note=note), on_done and on_done()))
                else:
                    self._schedule(lambda: (self._set_fields(busy=False, note=note), self._emit(), on_done and on_done()))
                return
            raw_err = next((ev.get('error') or ev.get('message') for ev in reversed(events) if ev.get('event') == 'error'), '')
            if stderr.strip():
                print(f'backups: create failed: {stderr.strip()}', file=sys.stderr, flush=True)
            msg = sanitize_user_message(raw_err, "Couldn't save a milestone right now. Try again.")
            self._schedule(lambda: (self._set_fields(busy=False, error=msg), self._emit(), on_done and on_done()))

        self._run_on_thread(worker)

    def add_excluded(self, path: str, *, on_done=None) -> None:
        clean = _str_value(path)
        if not clean:
            self._set_fields(error='Choose a folder to exclude.')
            self._emit()
            return
        self._run_status_command(
            ['add-excluded', clean],
            success_note='Folder excluded from File History.',
            fail_note="Couldn't exclude that folder. Try again.",
            on_done=on_done,
        )

    def remove_excluded(self, path: str, *, on_done=None) -> None:
        clean = _str_value(path)
        if not clean:
            return
        self._run_status_command(
            ['remove-excluded', clean],
            success_note='Folder will be included in File History again.',
            fail_note="Couldn't update excluded folders. Try again.",
            on_done=on_done,
        )

    def thin(self, keep_hours: int, *, on_done=None) -> None:
        try:
            hours = int(keep_hours)
        except (TypeError, ValueError):
            hours = 168
        if hours < 1:
            hours = 24
        if self._helper_missing():
            self._set_fields(error='File History is not available on this computer right now.')
            self._emit()
            return
        self._set_fields(busy=True, error='', note='')
        self._emit()

        def worker():
            code, events, stderr = run_helper_json(['thin', '--keep-hours', str(hours)], timeout=30.0)
            if code == 0:
                thinned = next((ev for ev in reversed(events) if ev.get('event') == 'thinned'), {})
                removed = _int_value(thinned.get('removed'))
                freed = _int_value(thinned.get('freed_bytes'))
                if removed == 0:
                    note = 'No older automatic copies needed to be removed.'
                elif freed >= 1_000_000_000:
                    note = f'Freed {freed / 1_000_000_000:.1f} GB from {removed} older copies.'
                elif freed >= 1_000_000:
                    note = f'Freed {freed / 1_000_000:.1f} MB from {removed} older copies.'
                else:
                    note = f'Removed {removed} older copies.'
                code2, events2, _ = run_helper_json(['status'], timeout=10.0)
                status_ev = next((ev for ev in reversed(events2) if ev.get('event') == 'status'), None)
                if code2 == 0 and status_ev is not None:
                    enriched = self._attach_password_saved(status_ev)
                    self._schedule(lambda: (self._apply_status(enriched, note=note), on_done and on_done()))
                else:
                    self._schedule(lambda: (self._set_fields(busy=False, note=note), self._emit(), on_done and on_done()))
                return
            raw_err = next((ev.get('error') or ev.get('message') for ev in reversed(events) if ev.get('event') == 'error'), '')
            if stderr.strip():
                print(f'backups: thin failed: {stderr.strip()}', file=sys.stderr, flush=True)
            msg = sanitize_user_message(raw_err, "Couldn't free up space right now. Try again.")
            self._schedule(lambda: (self._set_fields(busy=False, error=msg), self._emit(), on_done and on_done()))

        self._run_on_thread(worker)

    def forget_drive(self, *, on_done=None) -> None:
        previous = self._current_paired_info() or {}

        def finished():
            self._drop_saved_passwords(previous)
            self.stop_monitoring()
            if callable(self._clear_notify):
                self._clear_notify(UNLOCK_KEY)
            if on_done:
                on_done()

        self._run_status_command(
            ['backup-forget'],
            success_note='Backup drive unpaired. Files on the drive were not erased.',
            fail_note="Couldn't forget this backup drive. Try again.",
            on_done=finished,
        )

    def cancel_job(self) -> bool:
        with self._lock:
            self._cancel_requested = True
            proc = self._proc
            job = dict(self._state.get('job') or {})
        if not job:
            return False
        job['stopping'] = True
        job['status'] = 'Canceling…'
        self._set_fields(job=job)
        self._schedule(lambda: self._publish_activity(
            label=job.get('label') or 'Backup',
            status='Canceling…',
            completed=_int_value(job.get('completed')),
            total=_int_value(job.get('total')),
            stopping=True,
        ))
        self._emit()
        if proc is not None and proc.poll() is None:
            try:
                proc.terminate()
            except OSError:
                pass
        return True

    def _stream_job(
        self,
        *,
        kind: str,
        label: str,
        args: list[str],
        stdin_payload: dict | None,
        done_note: str,
        fail_note: str,
        revalidate_device: str = '',
        manual: bool = True,
        save_password: str = '',
        save_label: str = '',
        use_saved_password: bool = False,
        on_done=None,
    ) -> None:
        with self._lock:
            if self._proc is not None and self._proc.poll() is None:
                return
            self._cancel_requested = False

        if self._helper_missing():
            self._set_fields(error='File History is not available on this computer right now.')
            self._emit()
            return

        job = {'kind': kind, 'label': label, 'status': 'Starting…', 'completed': 0, 'total': 100, 'stopping': False}
        self._set_fields(busy=True, error='', note='', job=job, paused_battery_saver=False)
        self._publish_activity(label=label, status='Starting…', completed=0, total=100)
        self._emit()

        def worker():
            if revalidate_device:
                code_s, events_s, _ = run_helper_json(['status'], timeout=10.0)
                status_ev = next((ev for ev in reversed(events_s) if ev.get('event') == 'status'), None)
                if code_s != 0 or status_ev is None:
                    self._finish_stream_error("Couldn't verify the selected drive. Nothing was erased.", on_done)
                    return
                safe_drives = filter_removable_drives(
                    status_ev.get('removable_drives'),
                    sysfs=self._sysfs,
                    proc_mounts=self._proc_mounts,
                )
                if not any(d['device'] == revalidate_device for d in safe_drives):
                    self._finish_stream_error('That drive is no longer available as a removable backup drive. Nothing was erased.', on_done)
                    return

            effective_payload = dict(stdin_payload) if isinstance(stdin_payload, dict) else None
            used_saved = False
            paired_snapshot = self._current_paired_info() or {}
            if kind == 'backup-run' and use_saved_password and not (effective_payload or {}).get('password'):
                if paired_snapshot.get('encrypted', True):
                    saved_pw = self._lookup_saved_password(paired_snapshot)
                    if saved_pw:
                        effective_payload = {'password': saved_pw}
                        used_saved = True

            cmd = _helper_command(args, personal=self._personal)
            try:
                proc = subprocess.Popen(
                    cmd,
                    stdin=subprocess.PIPE,
                    stdout=subprocess.PIPE,
                    stderr=subprocess.PIPE,
                    text=True,
                    bufsize=1,
                )
            except OSError as exc:
                print(f'backups: could not start {kind}: {exc.__class__.__name__}', file=sys.stderr, flush=True)
                self._finish_stream_error(fail_note, on_done)
                return

            with self._lock:
                self._proc = proc
                already_canceled = self._cancel_requested

            if effective_payload is not None and proc.stdin is not None:
                try:
                    proc.stdin.write(json.dumps(effective_payload) + '\n')
                    proc.stdin.flush()
                except OSError:
                    pass
                finally:
                    try:
                        proc.stdin.close()
                    except OSError:
                        pass
            elif proc.stdin is not None:
                try:
                    proc.stdin.close()
                except OSError:
                    pass

            if already_canceled:
                try:
                    proc.terminate()
                except OSError:
                    pass

            done_ev = None
            error_ev = None
            if proc.stdout is not None:
                for line in proc.stdout:
                    ev = _parse_json_line(line)
                    if ev is None:
                        continue
                    kind_ev = ev.get('event')
                    if kind_ev == 'progress':
                        status_txt = sanitize_user_message(
                            ev.get('message') or ev.get('phase') or ev.get('status'),
                            'Working…',
                        )
                        completed = _int_value(ev.get('completed', ev.get('percent', 0)))
                        total = _int_value(ev.get('total', 100), 100) or 100
                        completed = min(completed, total)

                        def update_progress(msg=status_txt, c=completed, t=total):
                            with self._lock:
                                cur = dict(self._state.get('job') or {})
                                if not cur:
                                    return
                                cur.update(status=msg, completed=c, total=t)
                                self._state['job'] = cur
                            self._publish_activity(label=label, status=msg, completed=c, total=t, stopping=bool(cur.get('stopping')))
                            self._emit()

                        self._schedule(update_progress)
                    elif kind_ev == 'done':
                        done_ev = ev
                    elif kind_ev in ('error', 'failed'):
                        error_ev = ev

            stderr_text = ''
            if proc.stderr is not None:
                try:
                    stderr_text = proc.stderr.read()
                except OSError:
                    stderr_text = ''
            returncode = proc.wait()
            for stream in (proc.stdout, proc.stderr):
                if stream is not None:
                    try:
                        stream.close()
                    except OSError:
                        pass

            with self._lock:
                self._proc = None
                self._last_job_end_mono = self._mono_fn()
                canceled = self._cancel_requested

            if canceled:
                def cancelled_finish():
                    self._drop_activity()
                    self._set_fields(busy=False, job={}, note='Canceled.')
                    self._emit()
                    if on_done:
                        on_done()
                self._schedule(cancelled_finish)
                return

            if returncode == 0 and error_ev is None:
                note = done_note
                if kind == 'backup-run' and isinstance(done_ev, dict) and _str_value(done_ev.get('last_backup')):
                    note = f'Backup finished ({_str_value(done_ev.get("last_backup"))}).'
                save_warning = ''
                if save_password:
                    drive_id = _str_value((done_ev or {}).get('uuid')) or _str_value(paired_snapshot.get('uuid'))
                    if not drive_id:
                        code_id, events_id, _ = run_helper_json(['status'], timeout=10.0)
                        st_id = next((ev for ev in reversed(events_id) if ev.get('event') == 'status'), None)
                        if code_id == 0 and isinstance(st_id, dict):
                            drive_id = _str_value((st_id.get('backup_drive') or {}).get('uuid'))
                    if drive_id:
                        saved_ok = self._secrets.put(drive_id, save_password, label=save_label)
                        if not saved_ok:
                            save_warning = ' Automatic plug-in unlock could not be saved.'
                if save_warning:
                    note = note + save_warning
                code_s, events_s, _ = run_helper_json(['status'], timeout=10.0)
                status_ev = next((ev for ev in reversed(events_s) if ev.get('event') == 'status'), None)
                enriched = self._attach_password_saved(status_ev) if isinstance(status_ev, dict) else None

                def ok_finish():
                    self._drop_activity()
                    self._unlock_notified_uuid = ''
                    self._pending_battery_resume = False
                    if callable(self._clear_notify):
                        self._clear_notify(UNLOCK_KEY)
                    if code_s == 0 and enriched is not None:
                        self._apply_status(enriched, note=note)
                    else:
                        self._set_fields(busy=False, job={}, note=note)
                        self._emit()
                    if kind == 'backup-setup':
                        self.start_monitoring()
                    if on_done:
                        on_done()

                self._schedule(ok_finish)
                return

            if stderr_text.strip():
                print(f'backups: {kind} failed: {stderr_text.strip()}', file=sys.stderr, flush=True)
            err_code = _str_value((error_ev or {}).get('code')).lower() if isinstance(error_ev, dict) else ''
            if kind == 'backup-run' and err_code in ('auth', 'locked'):
                if used_saved:
                    self._drop_saved_passwords(paired_snapshot)
                if not manual:
                    drive_name = _str_value(paired_snapshot.get('name')) or 'your backup drive'
                    drive_key = _str_value(paired_snapshot.get('uuid')) or drive_name
                    code_s, events_s, _ = run_helper_json(['status'], timeout=10.0)
                    status_ev = next((ev for ev in reversed(events_s) if ev.get('event') == 'status'), None)
                    enriched = self._attach_password_saved(status_ev) if isinstance(status_ev, dict) else None

                    def bg_locked_finish():
                        self._drop_activity()
                        if self._unlock_notified_uuid != drive_key:
                            self._unlock_notified_uuid = drive_key
                            if callable(self._notify):
                                self._notify(
                                    UNLOCK_KEY,
                                    summary='Unlock backup drive',
                                    body=f'Open Backups & Restore and enter the password for “{drive_name}” to back up.',
                                    action='Backups & Restore',
                                )
                        if code_s == 0 and enriched is not None:
                            self._apply_status(enriched)
                        else:
                            self._set_fields(busy=False, job={})
                            self._emit()
                        if on_done:
                            on_done()

                    self._schedule(bg_locked_finish)
                    return

            raw_err = (error_ev.get('error') or error_ev.get('message')) if isinstance(error_ev, dict) else ''
            self._finish_stream_error(sanitize_user_message(raw_err, fail_note), on_done)

        self._run_on_thread(worker)

    def _finish_stream_error(self, message: str, on_done=None) -> None:
        def finish():
            self._drop_activity()
            self._set_fields(busy=False, job={}, error=message)
            self._emit()
            if on_done:
                on_done()
        self._schedule(finish)

    def setup_drive(self, *, device: str, name: str, encrypt: bool = True, password: str = '', on_done=None) -> bool:
        clean_dev = _str_value(device)
        clean_name = _str_value(name) or 'LumenStep Backup'
        if not clean_dev.startswith('/dev/'):
            self._set_fields(error='Choose a removable drive to set up.')
            self._emit()
            return False
        if encrypt and not password:
            self._set_fields(error='Enter a password to lock this backup drive.')
            self._emit()
            return False
        # Password travels solely on stdin JSON, never in argv, env, or logs.
        payload = {
            'device': clean_dev,
            'name': clean_name,
            'encrypt': bool(encrypt),
            'password': password if encrypt else '',
        }
        self._stream_job(
            kind='backup-setup',
            label='Setting up backup drive',
            args=['backup-setup'],
            stdin_payload=payload,
            done_note=f'Backup drive “{clean_name}” is ready.',
            fail_note="Couldn't set up that backup drive. Nothing more was changed.",
            revalidate_device=clean_dev,
            manual=True,
            save_password=password if encrypt else '',
            save_label=f'LumenStep Backup ({clean_name})',
            on_done=on_done,
        )
        return True

    def run_backup(self, *, password: str = '', remember: bool = True, manual: bool = True, on_done=None) -> bool:
        if not manual and self._is_battery_saver():
            self._pending_battery_resume = True
            self._arm_battery_watch()
            self._set_fields(
                paused_battery_saver=True,
                note='Automatic backup paused while Battery Saver is active.',
            )
            self._emit()
            if on_done:
                self._schedule(on_done)
            return False
        stdin_payload = {'password': password} if password else None
        paired = self._current_paired_info() or {}
        drive_name = _str_value(paired.get('name')) or 'Backup Drive'
        self._stream_job(
            kind='backup-run',
            label='Backing up files',
            args=['backup-run'],
            stdin_payload=stdin_payload,
            done_note='Backup finished.',
            fail_note="Couldn't finish the backup. Check that the drive is connected and try again.",
            manual=manual,
            save_password=password if (password and remember) else '',
            save_label=f'LumenStep Backup ({drive_name})',
            use_saved_password=not bool(password),
            on_done=on_done,
        )
        return True

    def check_reminder(self, drive: dict | None = None) -> bool:
        """Post one quiet notification-history reminder after 14 days unplugged."""
        info = drive if isinstance(drive, dict) else (self._state.get('backup_drive') or {})
        path = reminder_state_path(self._state_home)
        configured = bool(info.get('configured'))
        connected = bool(info.get('connected'))
        uuid = _str_value(info.get('uuid')) or _str_value(info.get('name')) or 'default'
        last_backup = _str_value(info.get('last_backup'))

        if not configured or connected:
            if callable(self._clear_notify):
                self._clear_notify(REMINDER_KEY)
            if path.exists():
                existing = _read_reminder_state(path)
                if existing.get('reminded'):
                    _write_reminder_state(path, {'uuid': uuid, 'last_backup': last_backup, 'reminded': False, 'key': ''})
            return False

        days = _parse_timestamp_days_ago(last_backup, self._now_fn())
        if days is None or days < REMINDER_DAYS:
            return False

        key = f'{uuid}|{last_backup}'
        existing = _read_reminder_state(path)
        if existing.get('reminded') and existing.get('key') == key:
            return False

        name = _str_value(info.get('name')) or 'your backup drive'
        whole_days = int(days)
        body = f'Connect “{name}” to keep an off-computer copy. Last backup was {whole_days} days ago.'
        if callable(self._notify):
            self._notify(
                REMINDER_KEY,
                summary='Backup drive not connected',
                body=body,
                action='Backups & Restore',
            )
        _write_reminder_state(
            path,
            {
                'uuid': uuid,
                'last_backup': last_backup,
                'key': key,
                'reminded': True,
                'reminded_at': self._now_fn().isoformat(),
            },
        )
        return True
