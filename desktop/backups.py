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

DEFAULT_HELPER = '/usr/lib/lumenstep/restore/history'
ACTIVITY_ID = 'backups:job'
REMINDER_KEY = 'backups:drive-overdue'
REMINDER_DAYS = 14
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
        'name': _str_value(src.get('name')),
        'encrypted': bool(src.get('encrypted')),
        'locked': bool(src.get('locked')),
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
        sysfs: Path | None = None,
        proc_mounts: Path | None = None,
        now_fn=None,
    ):
        self._schedule = schedule or (lambda fn: fn())
        self._on_change = on_change or (lambda: None)
        self._activities = activities
        self._notify = notify
        self._clear_notify = clear_notify
        self._is_battery_saver = is_battery_saver or read_battery_saver_file
        self._personal = bool(personal)
        self._state_home = state_home
        self._sysfs = sysfs
        self._proc_mounts = proc_mounts
        self._now_fn = now_fn or (lambda: datetime.now(timezone.utc))

        self._lock = threading.Lock()
        self._active = False
        self._proc: subprocess.Popen | None = None
        self._cancel_requested = False
        self._state = unavailable_status(personal=self._personal)
        self._loaded = False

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
                self._schedule(lambda: (self._apply_status(status_ev), on_done and on_done()))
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
                self._schedule(lambda: (self._apply_status(status_ev, note=success_note), on_done and on_done()))
                return
            if code == 0:
                code2, events2, _ = run_helper_json(['status'], timeout=10.0)
                status_ev2 = next((ev for ev in reversed(events2) if ev.get('event') == 'status'), None)
                if code2 == 0 and status_ev2 is not None:
                    self._schedule(lambda: (self._apply_status(status_ev2, note=success_note), on_done and on_done()))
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
                    self._schedule(lambda: (self._apply_status(status_ev, note=note), on_done and on_done()))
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
                    self._schedule(lambda: (self._apply_status(status_ev, note=note), on_done and on_done()))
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
        self._run_status_command(
            ['backup-forget'],
            success_note='Backup drive unpaired. Files on the drive were not erased.',
            fail_note="Couldn't forget this backup drive. Try again.",
            on_done=on_done,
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

            exe = helper_path()
            try:
                proc = subprocess.Popen(
                    [exe, *args],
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

            if stdin_payload is not None and proc.stdin is not None:
                try:
                    proc.stdin.write(json.dumps(stdin_payload) + '\n')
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
                    elif kind_ev == 'error':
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
                code_s, events_s, _ = run_helper_json(['status'], timeout=10.0)
                status_ev = next((ev for ev in reversed(events_s) if ev.get('event') == 'status'), None)

                def ok_finish():
                    self._drop_activity()
                    if code_s == 0 and status_ev is not None:
                        self._apply_status(status_ev, note=note)
                    else:
                        self._set_fields(busy=False, job={}, note=note)
                        self._emit()
                    if on_done:
                        on_done()

                self._schedule(ok_finish)
                return

            if stderr_text.strip():
                print(f'backups: {kind} failed: {stderr_text.strip()}', file=sys.stderr, flush=True)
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
            on_done=on_done,
        )
        return True

    def run_backup(self, *, password: str = '', manual: bool = True, on_done=None) -> bool:
        if not manual and self._is_battery_saver():
            self._set_fields(
                paused_battery_saver=True,
                note='Automatic backup paused while Battery Saver is active.',
            )
            self._emit()
            if on_done:
                self._schedule(on_done)
            return False
        stdin_payload = {'password': password} if password else None
        self._stream_job(
            kind='backup-run',
            label='Backing up files',
            args=['backup-run'],
            stdin_payload=stdin_payload,
            done_note='Backup finished.',
            fail_note="Couldn't finish the backup. Check that the drive is connected and try again.",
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
