# SPDX-License-Identifier: GPL-2.0-or-later
"""File History and Backup Drive client helpers for LumenStep apps and Settings.

Pure standard-library module with zero import-time side effects so shell startup
stays completely idle until a user opens File History or Backups & Restore.
"""
from __future__ import annotations

import datetime
import json
import os
from pathlib import Path
import re
import stat
import subprocess

DEFAULT_HELPER = '/usr/lib/lumenstep/restore/history'
ID_PATTERN = re.compile(r'^[A-Za-z0-9._-]{1,64}$')
KINDS = ('hourly', 'daily', 'manual', 'assistant', 'pre-restore', 'backup')
AUTO_EXCLUDED = (
    'Caches',
    'Trash',
    'Containers',
    'Downloaded AI models',
    'Virtual machines',
)
DEFAULT_LABELS = {
    'hourly': 'Saved automatically',
    'daily': 'Saved automatically',
    'manual': 'Saved milestone',
    'assistant': 'Before Assistant edit',
    'pre-restore': 'Before restoring files',
    'backup': 'Saved to backup drive',
}


class FileHistoryError(RuntimeError):
    def __init__(self, code: str, message: str):
        super().__init__(message)
        self.code = code


def helper_path() -> str:
    override = os.environ.get('LUMEN_HISTORY_HELPER', '').strip()
    return override if override else DEFAULT_HELPER


def history_dir(home: Path | str | None = None) -> Path:
    override = os.environ.get('LUMEN_HISTORY_DIR', '').strip()
    if override:
        return Path(os.path.abspath(os.path.expanduser(override)))
    base = Path(home) if home is not None else Path(os.environ.get('HOME') or os.path.expanduser('~'))
    return base / '.history'


def backup_history_dir(mount_path: Path | str | None = None, login: str | None = None) -> Path | None:
    override = os.environ.get('LUMEN_BACKUP_HISTORY_DIR', '').strip()
    if override:
        root = Path(os.path.abspath(os.path.expanduser(override)))
        if login and ID_PATTERN.match(login) and (root / login).is_dir():
            return root / login
        return root
    if mount_path is None:
        return None
    root = Path(mount_path) / '.lumenstep-backup'
    if login and ID_PATTERN.match(login):
        return root / login
    return root


def snapshot_files_dir(snapshot_id: str, *, source: str = 'local', home: Path | str | None = None,
                       mount_path: Path | str | None = None, login: str | None = None) -> Path | None:
    if not ID_PATTERN.match(snapshot_id or ''):
        return None
    if source == 'drive':
        base = backup_history_dir(mount_path=mount_path, login=login)
        if base is None:
            return None
        candidate = base / snapshot_id / 'files'
        if candidate.is_dir():
            return candidate
        if login and ID_PATTERN.match(login) and base.name == login:
            alt = base.parent / snapshot_id / 'files'
            return alt if alt.is_dir() else None
        return None
    return history_dir(home) / snapshot_id / 'files'


def read_meta(snapshot_dir: Path | str) -> dict | None:
    """Read a snapshot's meta.json without following symlinks."""
    folder = Path(snapshot_dir)
    if not ID_PATTERN.match(folder.name):
        return None
    try:
        folder_st = os.lstat(folder)
        if not stat.S_ISDIR(folder_st.st_mode):
            return None
        files_st = os.lstat(folder / 'files')
        if not stat.S_ISDIR(files_st.st_mode):
            return None
        fd = os.open(folder / 'meta.json', os.O_RDONLY | os.O_NOFOLLOW | getattr(os, 'O_CLOEXEC', 0))
    except OSError:
        return None
    try:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_size > 256 * 1024:
            return None
        with os.fdopen(fd, 'r', encoding='utf-8') as handle:
            fd = -1
            data = json.load(handle)
    except (OSError, ValueError, UnicodeDecodeError):
        return None
    finally:
        if fd >= 0:
            try:
                os.close(fd)
            except OSError:
                pass
    if not isinstance(data, dict):
        return None
    snap_id = data.get('id')
    if not isinstance(snap_id, str) or not ID_PATTERN.match(snap_id):
        return None
    kind = str(data.get('kind') or 'manual')
    if kind not in KINDS:
        kind = 'manual'
    meta = {
        'id': snap_id,
        'date': str(data.get('date') or ''),
        'timestamp': int(data.get('timestamp') or 0),
        'kind': kind,
        'label': str(data.get('label') or DEFAULT_LABELS[kind]),
        'source': 'drive' if data.get('source') == 'drive' else 'local',
        'generation': int(data.get('generation') or 0),
    }
    if meta['source'] == 'drive' and data.get('drive_name'):
        meta['drive_name'] = str(data['drive_name'])
    return meta


def read_local_snapshots(home: Path | str | None = None) -> list[dict]:
    """List local File History snapshots directly without spawning a helper."""
    root = history_dir(home)
    try:
        if not stat.S_ISDIR(os.lstat(root).st_mode):
            return []
        entries = list(os.scandir(root))
    except OSError:
        return []
    found = []
    for entry in entries:
        meta = read_meta(entry.path)
        if meta is not None and meta['source'] == 'local':
            found.append(meta)
    found.sort(key=lambda item: (item['timestamp'], item['generation'], item['date'], item['id']), reverse=True)
    return found


def run_helper(*args: str, stdin_payload: dict | None = None, timeout: float = 30.0,
               on_progress=None) -> dict:
    """Invoke the File History helper and return its final JSON line."""
    command = [helper_path(), *args]
    send_text = json.dumps(stdin_payload) + '\n' if stdin_payload is not None else None
    try:
        proc = subprocess.Popen(
            command,
            stdin=subprocess.PIPE if send_text is not None else subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            encoding='utf-8',
            errors='replace',
        )
    except OSError as exc:
        raise FileHistoryError('unavailable', 'File History is not available on this computer.') from exc

    events: list[dict] = []
    try:
        if send_text is not None and proc.stdin is not None:
            try:
                proc.stdin.write(send_text)
            except OSError:
                pass
            finally:
                proc.stdin.close()
        if proc.stdout is not None:
            for raw in proc.stdout:
                line = raw.strip()
                if not line:
                    continue
                try:
                    event = json.loads(line)
                except ValueError:
                    continue
                if isinstance(event, dict):
                    events.append(event)
                    if event.get('event') == 'progress' and on_progress is not None:
                        on_progress(event)
        returncode = proc.wait(timeout=timeout)
    except subprocess.TimeoutExpired as exc:
        proc.kill()
        proc.wait()
        raise FileHistoryError('timeout', 'File History took too long to answer. Try again.') from exc
    finally:
        if proc.stdout is not None:
            proc.stdout.close()

    last = events[-1] if events else {}
    if last.get('event') == 'failed':
        raise FileHistoryError(str(last.get('code') or 'failed'),
                               str(last.get('message') or 'File History could not complete that request.'))
    if returncode != 0:
        raise FileHistoryError('failed', 'File History could not complete that request.')
    if not last:
        raise FileHistoryError('failed', 'File History did not send an answer.')
    return last


def status() -> dict:
    return run_helper('status')


def list_snapshots(rel_path: str | None = None) -> list[dict]:
    args = ['list']
    if rel_path is not None and rel_path != '':
        args.extend(['--path', rel_path])
    report = run_helper(*args)
    items = report.get('snapshots')
    return items if isinstance(items, list) else []


def create_snapshot(kind: str = 'manual', label: str | None = None) -> dict:
    args = ['create', '--kind', kind]
    if label is not None and label.strip():
        args.extend(['--label', label.strip()])
    return run_helper(*args)


def set_enabled(enabled: bool) -> dict:
    return run_helper('set-enabled', 'true' if enabled else 'false')


def add_excluded(path: str) -> dict:
    return run_helper('add-excluded', path)


def remove_excluded(path: str) -> dict:
    return run_helper('remove-excluded', path)


def thin_snapshots(keep_hours: float | int | None = None) -> dict:
    args = ['thin']
    if keep_hours is not None:
        args.extend(['--keep-hours', str(keep_hours)])
    return run_helper(*args)


def backup_setup(*, device: str, name: str, encrypt: bool = True, password: str = '',
                 on_progress=None, timeout: float = 600.0) -> dict:
    payload = {'device': device, 'name': name, 'encrypt': bool(encrypt), 'password': password}
    return run_helper('backup-setup', stdin_payload=payload, timeout=timeout, on_progress=on_progress)


def backup_run(*, password: str = '', on_progress=None, timeout: float = 600.0) -> dict:
    payload = {'password': password} if password else None
    return run_helper('backup-run', stdin_payload=payload, timeout=timeout, on_progress=on_progress)


def backup_forget() -> dict:
    return run_helper('backup-forget')


# --- Plain-language formatting -----------------------------------------------

def format_bytes(size_bytes: int | float) -> str:
    value = max(0.0, float(size_bytes))
    if value < 1000:
        return f'{int(round(value))} B'
    for unit in ('KB', 'MB', 'GB', 'TB'):
        value /= 1000.0
        if value < 1000 or unit == 'TB':
            if value >= 100 or unit == 'KB':
                return f'{int(round(value))} {unit}'
            return f'{value:.1f} {unit}'
    return f'{int(round(value))} TB'


def _parse_moment(date_str: str) -> datetime.datetime | None:
    if not date_str:
        return None
    try:
        parsed = datetime.datetime.fromisoformat(date_str)
    except ValueError:
        return None
    if parsed.tzinfo is None:
        return parsed.astimezone()
    return parsed


def _clock_text(moment: datetime.datetime) -> str:
    hour = moment.hour % 12 or 12
    return f'{hour}:{moment.minute:02d} {"AM" if moment.hour < 12 else "PM"}'


def format_when(date_str: str, *, now: datetime.datetime | None = None, compact: bool = False) -> str:
    moment = _parse_moment(date_str)
    if moment is None:
        return date_str
    current = (now or datetime.datetime.now().astimezone()).astimezone(moment.tzinfo)
    seconds = (current - moment).total_seconds()
    if compact and 0 <= seconds < 60:
        return 'Just now'
    if compact and 60 <= seconds < 3600:
        return f'{int(seconds // 60)}m ago'
    day_diff = (current.date() - moment.date()).days
    time_part = _clock_text(moment)
    if day_diff == 0:
        return f'Today, {time_part}'
    if day_diff == 1:
        return 'Yesterday' if compact else f'Yesterday, {time_part}'
    short_date = f'{moment.strftime("%a %b")} {moment.day}'
    return short_date if compact else f'{short_date}, {time_part}'


def format_milestone_label(meta: dict) -> str:
    label = str(meta.get('label') or '').strip()
    if label:
        return label
    kind = str(meta.get('kind') or 'manual')
    return DEFAULT_LABELS.get(kind, 'Saved milestone')


def format_source_footer(meta: dict, *, now: datetime.datetime | None = None) -> str:
    when = format_when(str(meta.get('date') or ''), now=now)
    if meta.get('source') == 'drive':
        drive_name = str(meta.get('drive_name') or 'Backup Drive')
        return f'Read-only · {when} · On \u201c{drive_name}\u201d'
    return f'Read-only · {when} · On this computer'


def format_history_summary(info: dict) -> str:
    if not info.get('available'):
        return 'File history is not available on this computer yet.'
    if not info.get('local_enabled', True):
        return 'File history is turned off on this computer.'
    count = int(info.get('snapshot_count') or 0)
    used = format_bytes(int(info.get('history_bytes') or 0))
    noun = 'snapshot' if count == 1 else 'snapshots'
    if count == 0:
        return 'Hourly for 24 hours, daily for 30 days · No snapshots yet'
    return f'Hourly for 24 hours, daily for 30 days · {count} {noun} · Using {used}'


def format_backup_summary(backup: dict, *, now: datetime.datetime | None = None) -> str:
    if not backup.get('configured'):
        return 'Local history protects against mistakes, not a broken or lost computer.'
    name = str(backup.get('name') or 'Backup Drive')
    if backup.get('locked'):
        return f'\u201c{name}\u201d is connected and locked.'
    if not backup.get('connected'):
        last = str(backup.get('last_backup') or '')
        if last:
            return f'\u201c{name}\u201d is not connected · Last backup {format_when(last, now=now)}'
        return f'\u201c{name}\u201d is not connected.'
    last = str(backup.get('last_backup') or '')
    used = int(backup.get('used_bytes') or 0)
    total = int(backup.get('total_bytes') or 0)
    parts = [f'\u201c{name}\u201d']
    if last:
        parts.append(f'Last backup {format_when(last, now=now)}')
    if total > 0:
        parts.append(f'{format_bytes(used)} of {format_bytes(total)} used')
    return ' · '.join(parts)


def format_health_summary(scrub: dict) -> str:
    state = str(scrub.get('state') or 'unknown')
    checked = str(scrub.get('checked') or '').strip()
    if state == 'warning':
        errors = int(scrub.get('errors') or 0)
        if errors > 0:
            noun = 'problem' if errors == 1 else 'problems'
            return f'Needs attention · Found {errors} unreadable {noun} during the last drive check.'
        return 'Needs attention · The last drive check found unreadable data.'
    if state == 'healthy':
        moment = _parse_moment(checked)
        if moment is not None:
            return f'Drive integrity verified {moment.strftime("%b")} {moment.day}'
        return f'Drive integrity verified {checked}' if checked else 'Drive integrity verified'
    return ''
