# SPDX-License-Identifier: GPL-2.0-or-later
"""Zero-polling background reminder scheduler for Personal Apps (`~/Apps/`).

Loaded lazily behind a `doors.Door` only when `~/.local/state/lumenstep/personal-app-reminders.json`
exists and contains active reminders, keeping quiet sessions at 0 extra MB and 0 wakeups/s.

Security properties:
- Firing a reminder NEVER executes `app.py` in the background; it only posts stored static text.
- Code runs only if the user clicks "Open <AppName>" on the notification.
- Deleting/Trashing a folder in `~/Apps/` automatically prunes its scheduled reminders.
"""
from __future__ import annotations

import calendar
import ctypes
from datetime import datetime, timedelta
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time
from typing import Any, Callable

try:
    from gi.repository import Gio, GLib
except ImportError:  # Headless unit tests on macOS or without GI.
    Gio = GLib = None

REMINDERS_REL_PATH = 'lumenstep/personal-app-reminders.json'
MAX_PER_APP = 32
MAX_TOTAL = 128
MIN_REPEAT_MINUTES = 15
NEWS_WINDOW_SECONDS = 86400
SNOOZE_SECONDS = 900
MAX_TITLE_CHARS = 80
MAX_BODY_CHARS = 240
MAX_ID_CHARS = 64

_CLOCK_REALTIME = 0
_TFD_NONBLOCK = 0o4000
_TFD_CLOEXEC = 0o2000000
_TFD_TIMER_ABSTIME = 1
_TFD_TIMER_CANCEL_ON_SET = 2


class _Timespec(ctypes.Structure):
    _fields_ = [('tv_sec', ctypes.c_long), ('tv_nsec', ctypes.c_long)]


class _Itimerspec(ctypes.Structure):
    _fields_ = [('it_interval', _Timespec), ('it_value', _Timespec)]


def _load_libc_timerfd():
    if not sys.platform.startswith('linux'):
        return None
    try:
        libc = ctypes.CDLL(None, use_errno=True)
        libc.timerfd_create.argtypes = [ctypes.c_int, ctypes.c_int]
        libc.timerfd_create.restype = ctypes.c_int
        libc.timerfd_settime.argtypes = [
            ctypes.c_int, ctypes.c_int,
            ctypes.POINTER(_Itimerspec), ctypes.POINTER(_Itimerspec),
        ]
        libc.timerfd_settime.restype = ctypes.c_int
        return libc
    except (OSError, AttributeError):
        return None


_LIBC = _load_libc_timerfd()


def reminders_store_path() -> Path:
    override = os.environ.get('XDG_STATE_HOME', '').strip()
    base = Path(override).expanduser() if override else Path.home() / '.local/state'
    return base / REMINDERS_REL_PATH


def now_dt() -> datetime:
    """Current local wall-clock time, honoring LUMEN_REMINDER_CLOCK offset file in tests."""
    offset = 0.0
    clk = os.environ.get('LUMEN_REMINDER_CLOCK', '').strip()
    if clk:
        try:
            offset = float(Path(clk).read_text(encoding='utf-8').strip())
        except (OSError, ValueError):
            offset = 0.0
    return datetime.fromtimestamp(time.time() + offset)


def _clean_text(text: Any, limit: int) -> str:
    raw = str(text or '')
    cleaned = ''.join(ch for ch in raw if (ord(ch) >= 0x20 and ord(ch) != 0x7f) or ch in ('\n', '\t'))
    return ' '.join(cleaned.split())[:limit].strip()


def _clean_id(reminder_id: Any) -> str:
    raw = str(reminder_id or '').strip()
    cleaned = ''.join(ch for ch in raw if ch.isalnum() or ch in ('-', '_', '.', ':'))[:MAX_ID_CHARS]
    if not cleaned:
        raise ValueError('Reminder requires a non-empty id.')
    return cleaned


def parse_fire_time(at: Any, *, now: datetime | None = None) -> datetime:
    raw = str(at or '').strip()
    if not raw:
        raise ValueError('Reminder requires an ISO date/time in `at` (e.g. "2026-06-15T09:00").')
    if len(raw) == 10 and raw[4] == '-' and raw[7] == '-':
        # Date-only strings default to 09:00 local morning alert.
        raw = f'{raw}T09:00:00'
    if raw.endswith('Z'):
        raw = raw[:-1]
    try:
        dt = datetime.fromisoformat(raw)
    except ValueError as exc:
        raise ValueError(f'Invalid reminder time "{at}". Use ISO format like "2026-06-15T09:00".') from exc
    if dt.tzinfo is not None:
        dt = dt.astimezone().replace(tzinfo=None)
    return dt.replace(microsecond=0)


def normalize_repeat(repeat: Any) -> str | dict[str, int] | None:
    if repeat is None or repeat == '' or repeat is False:
        return None
    if isinstance(repeat, str):
        key = repeat.strip().lower()
        if key in ('none', 'once'):
            return None
        if key in ('daily', 'weekly', 'monthly', 'yearly'):
            return key
        raise ValueError('repeat must be None, "daily", "weekly", "monthly", "yearly", or {"every_days": N}.')
    if isinstance(repeat, dict):
        if 'every_days' in repeat:
            days = int(repeat['every_days'])
            if days < 1 or days > 3650:
                raise ValueError('every_days must be between 1 and 3650.')
            return {'every_days': days}
        if 'every_minutes' in repeat:
            mins = int(repeat['every_minutes'])
            if mins < MIN_REPEAT_MINUTES or mins > 525600:
                raise ValueError(f'every_minutes must be at least {MIN_REPEAT_MINUTES} minutes.')
            return {'every_minutes': mins}
    raise ValueError('Unsupported repeat specification.')


def _add_months(dt: datetime, months: int) -> datetime:
    total = (dt.year * 12 + (dt.month - 1)) + months
    year, month0 = divmod(total, 12)
    month = month0 + 1
    day = min(dt.day, calendar.monthrange(year, month)[1])
    return dt.replace(year=year, month=month, day=day)


def advance_occurrence(dt: datetime, repeat: Any, *, now: datetime) -> datetime | None:
    norm = normalize_repeat(repeat)
    if norm is None:
        return None
    nxt = dt
    for _ in range(10000):
        if norm == 'daily':
            nxt = nxt + timedelta(days=1)
        elif norm == 'weekly':
            nxt = nxt + timedelta(days=7)
        elif norm == 'monthly':
            nxt = _add_months(nxt, 1)
        elif norm == 'yearly':
            nxt = _add_months(nxt, 12)
        elif isinstance(norm, dict) and 'every_days' in norm:
            nxt = nxt + timedelta(days=norm['every_days'])
        elif isinstance(norm, dict) and 'every_minutes' in norm:
            nxt = nxt + timedelta(minutes=norm['every_minutes'])
        else:
            return None
        if nxt > now:
            return nxt
    return None


def _load_store(store_path: Path | None = None) -> dict[str, Any]:
    path = store_path or reminders_store_path()
    try:
        raw = json.loads(path.read_text(encoding='utf-8'))
        if isinstance(raw, dict) and isinstance(raw.get('reminders'), list):
            return raw
    except (OSError, ValueError):
        pass
    return {'version': 1, 'reminders': []}


def _save_store(data: dict[str, Any], store_path: Path | None = None) -> None:
    path = store_path or reminders_store_path()
    path.parent.mkdir(parents=True, exist_ok=True)
    payload = (json.dumps(data, indent=2, sort_keys=True) + '\n').encode('utf-8')
    fd, tmp_name = tempfile.mkstemp(prefix='.personal-reminders-', dir=str(path.parent))
    try:
        os.fchmod(fd, 0o600)
        with os.fdopen(fd, 'wb') as fh:
            fh.write(payload)
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(tmp_name, path)
    except BaseException:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise


def upsert_reminder(
    app_dir: str | Path,
    app_name: str,
    app_slug: str,
    *,
    reminder_id: str,
    title: str,
    body: str = '',
    at: str,
    repeat: Any = None,
    store_path: Path | None = None,
    now: datetime | None = None,
) -> dict[str, Any]:
    resolved_dir = str(Path(app_dir).resolve())
    rid = _clean_id(reminder_id)
    clean_title = _clean_text(title, MAX_TITLE_CHARS)
    if not clean_title:
        raise ValueError('Reminder requires a non-empty title.')
    clean_body = _clean_text(body, MAX_BODY_CHARS)
    fire_dt = parse_fire_time(at, now=now)
    norm_repeat = normalize_repeat(repeat)
    ref_now = now or now_dt()
    if fire_dt <= ref_now and norm_repeat is not None:
        advanced = advance_occurrence(fire_dt, norm_repeat, now=ref_now)
        if advanced is not None:
            fire_dt = advanced

    store = _load_store(store_path)
    items: list[dict[str, Any]] = [r for r in store['reminders'] if isinstance(r, dict)]
    existing_idx = next(
        (i for i, r in enumerate(items) if r.get('app_dir') == resolved_dir and r.get('id') == rid),
        None,
    )
    if existing_idx is None:
        app_count = sum(1 for r in items if r.get('app_dir') == resolved_dir)
        if app_count >= MAX_PER_APP:
            raise ValueError(f'Each personal app can have at most {MAX_PER_APP} active reminders.')
        if len(items) >= MAX_TOTAL:
            raise ValueError(f'Maximum of {MAX_TOTAL} scheduled personal app reminders reached.')

    record = {
        'id': rid,
        'app_dir': resolved_dir,
        'app_name': _clean_text(app_name, 48) or Path(resolved_dir).name,
        'app_slug': str(app_slug or 'app')[:48],
        'title': clean_title,
        'body': clean_body,
        'next_at': fire_dt.isoformat(timespec='seconds'),
        'repeat': norm_repeat,
        'updated_at': ref_now.isoformat(timespec='seconds'),
    }
    if existing_idx is not None:
        items[existing_idx] = record
    else:
        items.append(record)
    store['reminders'] = items
    _save_store(store, store_path)
    return {
        'id': record['id'],
        'title': record['title'],
        'body': record['body'],
        'next_at': record['next_at'],
        'repeat': record['repeat'],
    }


def cancel_reminder(
    app_dir: str | Path,
    reminder_id: str | None = None,
    *,
    store_path: Path | None = None,
) -> int:
    resolved_dir = str(Path(app_dir).resolve())
    store = _load_store(store_path)
    items = [r for r in store['reminders'] if isinstance(r, dict)]
    before = len(items)
    if reminder_id is None or str(reminder_id).strip() == '':
        kept = [r for r in items if r.get('app_dir') != resolved_dir]
    else:
        rid = _clean_id(reminder_id)
        kept = [r for r in items if not (r.get('app_dir') == resolved_dir and r.get('id') == rid)]
    removed = before - len(kept)
    if removed:
        store['reminders'] = kept
        _save_store(store, store_path)
    return removed


def list_reminders(app_dir: str | Path, *, store_path: Path | None = None) -> list[dict[str, Any]]:
    resolved_dir = str(Path(app_dir).resolve())
    store = _load_store(store_path)
    out = []
    for r in store['reminders']:
        if isinstance(r, dict) and r.get('app_dir') == resolved_dir:
            out.append({
                'id': str(r.get('id') or ''),
                'title': str(r.get('title') or ''),
                'body': str(r.get('body') or ''),
                'next_at': str(r.get('next_at') or ''),
                'repeat': r.get('repeat'),
            })
    out.sort(key=lambda item: item['next_at'])
    return out


def snooze_reminder(
    app_dir: str | Path,
    reminder_id: str,
    *,
    title: str = '',
    body: str = '',
    app_name: str = '',
    app_slug: str = '',
    minutes: int = 15,
    store_path: Path | None = None,
    now: datetime | None = None,
) -> dict[str, Any]:
    ref_now = now or now_dt()
    due = (ref_now + timedelta(minutes=max(1, int(minutes)))).replace(microsecond=0)
    snooze_id = f'{_clean_id(reminder_id)}:snooze'[:MAX_ID_CHARS]
    return upsert_reminder(
        app_dir,
        app_name or Path(app_dir).name,
        app_slug or 'app',
        reminder_id=snooze_id,
        title=title or 'Reminder',
        body=body,
        at=due.isoformat(timespec='seconds'),
        repeat=None,
        store_path=store_path,
        now=ref_now,
    )


def _app_still_installed(app_dir_str: str) -> bool:
    try:
        p = Path(app_dir_str)
        return p.is_dir() and not p.is_symlink() and (p / 'app.json').is_file()
    except OSError:
        return False


def collect_due_and_advance(
    store_path: Path | None = None,
    *,
    now: datetime | None = None,
) -> tuple[list[dict[str, Any]], float | None]:
    """Prune deleted apps, collect due reminders (within 24h), advance recurring ones, and return next epoch."""
    ref_now = now or now_dt()
    store = _load_store(store_path)
    items = [r for r in store['reminders'] if isinstance(r, dict)]
    due: list[dict[str, Any]] = []
    kept: list[dict[str, Any]] = []
    changed = False

    for rec in items:
        app_dir_str = str(rec.get('app_dir') or '')
        if not app_dir_str or not _app_still_installed(app_dir_str):
            changed = True
            continue
        try:
            fire_dt = parse_fire_time(rec.get('next_at'))
        except ValueError:
            changed = True
            continue
        if fire_dt <= ref_now:
            changed = True
            age = (ref_now - fire_dt).total_seconds()
            if age <= NEWS_WINDOW_SECONDS:
                due.append(dict(rec))
            nxt = advance_occurrence(fire_dt, rec.get('repeat'), now=ref_now)
            if nxt is not None:
                updated = dict(rec)
                updated['next_at'] = nxt.isoformat(timespec='seconds')
                kept.append(updated)
        else:
            kept.append(rec)

    if changed:
        store['reminders'] = kept
        _save_store(store, store_path)

    next_epoch: float | None = None
    for rec in kept:
        try:
            ts = parse_fire_time(rec.get('next_at')).timestamp()
        except ValueError:
            continue
        if next_epoch is None or ts < next_epoch:
            next_epoch = ts
    return due, next_epoch


def _resolve_app_host_bin() -> str:
    for cand in (
        '/usr/bin/lumen-app-host',
        '/opt/LumenAppHost.app/LumenAppHost',
        '/usr/lib/lumenstep/opt/LumenAppHost.app/LumenAppHost',
    ):
        if os.access(cand, os.X_OK):
            return cand
    return shutil.which('lumen-app-host') or '/usr/bin/lumen-app-host'


class PersonalRemindersService:
    """In-shell lazy reminder scheduler using one timerfd (0 wakeups/s at rest)."""

    def __init__(
        self,
        desktop: Any,
        *,
        server: Any = None,
        store_path: Path | None = None,
        launcher: Callable[[str, str], None] | None = None,
    ) -> None:
        self.desktop = desktop
        self._server = server
        self.store_path = store_path or reminders_store_path()
        self._launcher = launcher or self._default_launch
        self._monitor = None
        self._tfd = -1
        self._tfd_watch = 0
        self._fallback_timer = 0
        self._closed = False
        if self._server is not None:
            try:
                self._server.close()
            except OSError:
                pass
            self._server = None
        self._start_watch()
        self.sync()

    def _default_launch(self, app_dir: str, reminder_id: str) -> None:
        host = _resolve_app_host_bin()
        if not os.access(host, os.X_OK):
            return
        try:
            subprocess.Popen(
                [host, app_dir, '--reminder', reminder_id],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                start_new_session=True,
            )
        except OSError:
            pass

    def _start_watch(self) -> None:
        if Gio is None:
            return
        try:
            self.store_path.parent.mkdir(parents=True, exist_ok=True)
            mon = Gio.File.new_for_path(str(self.store_path.parent)).monitor_directory(
                Gio.FileMonitorFlags.WATCH_MOVES, None
            )
            mon.connect('changed', self._on_file_changed)
            self._monitor = mon
        except (OSError, Exception):
            self._monitor = None

    def _on_file_changed(self, _mon, file, other, _event) -> None:
        target = self.store_path.name
        if any(f is not None and f.get_basename() == target for f in (file, other)):
            self.sync()

    def _clear_timers(self) -> None:
        if self._tfd_watch and GLib is not None:
            GLib.source_remove(self._tfd_watch)
            self._tfd_watch = 0
        if self._tfd >= 0:
            try:
                os.close(self._tfd)
            except OSError:
                pass
            self._tfd = -1
        if self._fallback_timer and GLib is not None:
            GLib.source_remove(self._fallback_timer)
            self._fallback_timer = 0

    def _arm_next(self, next_epoch: float | None) -> None:
        self._clear_timers()
        if self._closed or next_epoch is None or GLib is None:
            return
        now_ts = now_dt().timestamp()
        # Use Linux CLOCK_REALTIME timerfd + TFD_TIMER_CANCEL_ON_SET when available (0 wakeups/s at rest).
        if _LIBC is not None and not os.environ.get('LUMEN_REMINDER_CLOCK'):
            fd = _LIBC.timerfd_create(_CLOCK_REALTIME, _TFD_NONBLOCK | _TFD_CLOEXEC)
            if fd >= 0:
                sec = max(1, int(next_epoch))
                nsec = int(max(0.0, (next_epoch - int(next_epoch)) * 1e9))
                spec = _Itimerspec(_Timespec(0, 0), _Timespec(sec, nsec))
                flags = _TFD_TIMER_ABSTIME | _TFD_TIMER_CANCEL_ON_SET
                if _LIBC.timerfd_settime(fd, flags, ctypes.byref(spec), None) == 0:
                    self._tfd = fd
                    self._tfd_watch = GLib.io_add_watch(
                        fd, GLib.PRIORITY_DEFAULT, GLib.IO_IN | GLib.IO_ERR, self._on_timerfd
                    )
                    return
                os.close(fd)
        delay_ms = max(50, int(min(3600.0, max(0.05, next_epoch - now_ts)) * 1000))
        self._fallback_timer = GLib.timeout_add(delay_ms, self._on_fallback_timer)

    def _on_timerfd(self, fd, _cond) -> bool:
        try:
            os.read(fd, 8)
        except OSError:
            pass  # ECANCELED on wall-clock jump / timezone change -> resync immediately!
        self.sync()
        return False

    def _on_fallback_timer(self) -> bool:
        self._fallback_timer = 0
        self.sync()
        return False

    def _deliver(self, rec: dict[str, Any]) -> None:
        notif = getattr(self.desktop, 'notifications', None)
        if notif is None or not hasattr(notif, 'personal_app_reminder'):
            return
        app_dir = str(rec.get('app_dir') or '')
        rid = str(rec.get('id') or '')
        app_name = str(rec.get('app_name') or 'App')
        app_slug = str(rec.get('app_slug') or 'app')
        title = str(rec.get('title') or app_name)
        body = str(rec.get('body') or '')

        def _handle(action_key: str = 'default') -> None:
            if action_key == 'snooze':
                snooze_reminder(
                    app_dir, rid, title=title, body=body,
                    app_name=app_name, app_slug=app_slug,
                    minutes=15, store_path=self.store_path,
                )
                self.sync()
            else:
                self._launcher(app_dir, rid)

        notif.personal_app_reminder(
            slug=app_slug,
            app_name=app_name,
            reminder_id=rid,
            summary=title,
            body=body,
            opens=_handle,
        )

    def sync(self) -> list[dict[str, Any]]:
        if self._closed:
            return []
        due, next_epoch = collect_due_and_advance(self.store_path)
        for rec in due:
            self._deliver(rec)
        self._arm_next(next_epoch)
        return due

    def shutdown(self) -> None:
        self._closed = True
        self._clear_timers()
        if self._monitor is not None:
            try:
                self._monitor.cancel()
            except Exception:
                pass
            self._monitor = None
