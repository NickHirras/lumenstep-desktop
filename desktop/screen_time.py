# SPDX-License-Identifier: GPL-2.0-or-later
"""How long each app was in front, for the Screen Time widget. It counts from the first day, before one is placed."""
from __future__ import annotations

from datetime import date, datetime, timedelta
import json
import math
import os
from pathlib import Path
import re
import tempfile
import time
from typing import Any, Callable

SCREEN_TIME_STORE_REL = Path('.local') / 'state' / 'lumenstep' / 'widgets' / 'screen-time.json'
SCREEN_TIME_MAX_SPAN_SEC = 4 * 3600
SCREEN_TIME_MAX_DAYS = 14
SCREEN_TIME_ROLLUP_SEC = 60.0
SCREEN_TIME_IGNORED_APP_IDS = frozenset({'LumenWidgets', 'LumenShell', 'LumenMenus', 'LumenPanel'})


def write_private(path: Path, payload: bytes, mode: int = 0o600) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(prefix=f'.{path.name}.', dir=str(path.parent))
    tmp_path = Path(tmp_name)
    try:
        os.fchmod(fd, mode)
        with os.fdopen(fd, 'wb') as handle:
            handle.write(payload)
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(tmp_path, path)
    except Exception:
        try:
            tmp_path.unlink(missing_ok=True)
        except OSError:
            pass
        raise


class ActiveWindowTracker:
    """Tracks foreground app durations from compositor window focus events."""

    def __init__(
        self,
        store_path: Path | None,
        *,
        resolver: Any = None,
        clock: Callable[[], float] | None = None,
    ) -> None:
        self._store_path = store_path
        self._resolver = resolver
        self._clock = clock or time.time
        self._days: dict[str, dict[str, Any]] = {}
        self._active_app: str | None = None
        self._active_since: float | None = None
        self._last_flush_ts: float = 0.0
        self._saved_at: float = 0.0
        self._has_live_events: bool = False
        self._load()

    @property
    def active_app(self) -> str | None:
        return self._active_app

    @property
    def has_live_data(self) -> bool:
        return self._has_live_events or bool(self._days)

    @staticmethod
    def _valid_day_key(raw: Any) -> str | None:
        key = str(raw or '').strip()
        if not re.fullmatch(r'\d{4}-\d{2}-\d{2}', key):
            return None
        try:
            date.fromisoformat(key)
        except ValueError:
            return None
        return key

    def _load(self) -> None:
        if self._store_path is None or not self._store_path.is_file():
            return
        try:
            payload = json.loads(self._store_path.read_text(encoding='utf-8'))
        except (OSError, ValueError):
            return
        if not isinstance(payload, dict) or not isinstance(payload.get('days'), dict):
            return
        days: dict[str, dict[str, Any]] = {}
        for raw_key, raw_day in payload['days'].items():
            dkey = self._valid_day_key(raw_key)
            if dkey is None or not isinstance(raw_day, dict):
                continue
            raw_apps = raw_day.get('apps_seconds')
            if not isinstance(raw_apps, dict):
                continue
            cleaned: dict[str, float] = {}
            for app_name, raw_sec in raw_apps.items():
                name = str(app_name or '').strip()[:24]
                if not name or isinstance(raw_sec, bool):
                    continue
                try:
                    sec = float(raw_sec)
                except (TypeError, ValueError):
                    continue
                if math.isfinite(sec) and sec > 0:
                    cleaned[name] = sec
            if cleaned:
                days[dkey] = {'apps_seconds': cleaned}
        self._days = self._prune_days(days)

    @staticmethod
    def _prune_days(days: dict[str, dict[str, Any]]) -> dict[str, dict[str, Any]]:
        keys = sorted(days.keys())
        if len(keys) <= SCREEN_TIME_MAX_DAYS:
            return days
        keep = set(keys[-SCREEN_TIME_MAX_DAYS:])
        return {k: v for k, v in days.items() if k in keep}

    @staticmethod
    def _apps_from_seconds(sec_map: dict[str, float]) -> tuple[int, list[dict[str, Any]]]:
        total_min = int(round(sum(sec_map.values()) / 60.0)) if sec_map else 0
        apps: list[dict[str, Any]] = []
        for name, secs in sec_map.items():
            mins = int(round(secs / 60.0))
            if mins > 0:
                apps.append({'name': name[:24], 'minutes': mins})
        apps.sort(key=lambda entry: (-entry['minutes'], entry['name'].lower()))
        return max(0, total_min), apps[:8]

    def _save(self, now_ts: float) -> None:
        self._saved_at = now_ts
        if self._store_path is None:
            return
        self._days = self._prune_days(self._days)
        today_key = datetime.fromtimestamp(now_ts).astimezone().date().isoformat()
        existing: dict[str, Any] = {}
        if self._store_path.is_file():
            try:
                loaded = json.loads(self._store_path.read_text(encoding='utf-8'))
                if isinstance(loaded, dict):
                    existing = loaded
            except (OSError, ValueError):
                existing = {}
        preserved_keys = (
            'goal_hours', 'active_range', 'streak_days',
            'today_focus_minutes', 'focus_sessions_today', 'streak_extended_today',
        )
        payload: dict[str, Any] = {k: existing[k] for k in preserved_keys if k in existing}
        today_secs = (self._days.get(today_key) or {}).get('apps_seconds') or {}
        today_minutes, today_apps = self._apps_from_seconds(today_secs)
        payload.update({
            'version': 2,
            'date': today_key,
            'today_minutes': today_minutes,
            'today_apps': today_apps,
            'days': self._days,
        })
        try:
            self._store_path.parent.mkdir(parents=True, exist_ok=True)
            write_private(self._store_path, json.dumps(payload, indent=2).encode('utf-8'))
        except OSError:
            pass

    def _extract_app_name(self, win: dict[str, Any]) -> str | None:
        if win.get('minimized'):
            return None
        app_id = str(win.get('app_id') or '').strip()
        if app_id in SCREEN_TIME_IGNORED_APP_IDS:
            return None
        title = str(win.get('title') or '').strip()
        instance = str(win.get('instance') or '').strip()
        if self._resolver is not None and callable(getattr(self._resolver, 'display_name', None)):
            try:
                resolved = str(self._resolver.display_name(app_id, title, instance) or '').strip()
                if resolved:
                    return resolved[:24]
            except Exception:
                pass
        raw = app_id or instance or title
        if not raw:
            return None
        if raw.endswith('.desktop'):
            raw = raw[:-8]
        if '.' in raw:
            raw = raw.rsplit('.', 1)[-1]
        if raw.startswith('Lumen') and len(raw) > 5 and raw[5].isupper():
            raw = raw[5:]
        if raw and raw == raw.lower():
            raw = raw.capitalize()
        raw = raw.strip()
        return raw[:24] if raw else None

    @staticmethod
    def _add_span_into(
        days: dict[str, dict[str, Any]], app_name: str, start_ts: float, end_ts: float,
    ) -> float:
        delta = end_ts - start_ts
        if delta <= 0:
            return 0.0
        delta = min(delta, float(SCREEN_TIME_MAX_SPAN_SEC))
        cursor = end_ts - delta
        while cursor < end_ts:
            dt = datetime.fromtimestamp(cursor).astimezone()
            next_day = (dt + timedelta(days=1)).replace(hour=0, minute=0, second=0, microsecond=0)
            seg_end = min(end_ts, next_day.timestamp())
            if seg_end <= cursor:
                break
            dkey = dt.date().isoformat()
            apps_map = days.setdefault(dkey, {'apps_seconds': {}})['apps_seconds']
            apps_map[app_name] = float(apps_map.get(app_name, 0.0)) + (seg_end - cursor)
            cursor = seg_end
        return delta

    def _credit_span(self, app_name: str, start_ts: float, end_ts: float) -> float:
        credited = self._add_span_into(self._days, app_name, start_ts, end_ts)
        if credited > 0:
            self._days = self._prune_days(self._days)
        return credited

    def on_windows_changed(self, windows: list[dict[str, Any]], *, now_ts: float | None = None) -> bool:
        now = float(self._clock() if now_ts is None else now_ts)
        focused = next(
            (w for w in (windows or ()) if isinstance(w, dict) and w.get('focused') and not w.get('minimized')),
            None,
        )
        new_app = self._extract_app_name(focused) if focused is not None else None
        self._has_live_events = True
        if new_app != self._active_app:
            credited = 0.0
            if self._active_app is not None and self._active_since is not None:
                credited = self._credit_span(self._active_app, self._active_since, now)
            self._active_app = new_app
            self._active_since = now if new_app is not None else None
            self._last_flush_ts = now
            # Going back and forth between windows is counted at once and written now and then.
            if credited > 0 and (not self._saved_at or now - self._saved_at >= SCREEN_TIME_ROLLUP_SEC / 4):
                self._save(now)
            return True
        if (
            self._active_app is not None
            and self._active_since is not None
            and (now - self._last_flush_ts) >= SCREEN_TIME_ROLLUP_SEC
        ):
            credited = self._credit_span(self._active_app, self._active_since, now)
            self._active_since = now
            self._last_flush_ts = now
            if credited > 0:
                self._save(now)
            return True
        return False

    def flush(self, *, now_ts: float | None = None) -> bool:
        if self._active_app is None or self._active_since is None:
            return False
        now = float(self._clock() if now_ts is None else now_ts)
        credited = self._credit_span(self._active_app, self._active_since, now)
        self._active_since = now
        self._last_flush_ts = now
        if credited > 0:
            self._save(now)
            return True
        return False

    def pause(self, *, now_ts: float | None = None) -> bool:
        now = float(self._clock() if now_ts is None else now_ts)
        credited = 0.0
        if self._active_app is not None and self._active_since is not None:
            credited = self._credit_span(self._active_app, self._active_since, now)
        self._active_app = None
        self._active_since = None
        self._last_flush_ts = now
        if credited > 0:
            self._save(now)
            return True
        return False

    def reset_today(self, *, now_ts: float | None = None) -> None:
        now = float(self._clock() if now_ts is None else now_ts)
        today_key = datetime.fromtimestamp(now).astimezone().date().isoformat()
        self._days[today_key] = {'apps_seconds': {}}
        if self._active_app is not None:
            self._active_since = now
            self._last_flush_ts = now
        self._save(now)

    def snapshot(self, *, now_ts: float | None = None) -> dict[str, Any]:
        now = float(self._clock() if now_ts is None else now_ts)
        days_copy: dict[str, dict[str, Any]] = {
            k: {'apps_seconds': dict(v.get('apps_seconds') or {})}
            for k, v in self._days.items()
        }
        if self._active_app is not None and self._active_since is not None and now > self._active_since:
            self._add_span_into(days_copy, self._active_app, self._active_since, now)
        today_date = datetime.fromtimestamp(now).astimezone().date()
        today_key = today_date.isoformat()
        yday_key = (today_date - timedelta(days=1)).isoformat()

        def _bucket(sec_map: dict[str, float]) -> dict[str, Any]:
            mins, apps = self._apps_from_seconds(sec_map)
            return {'minutes': mins, 'apps': apps}

        today_obj = _bucket((days_copy.get(today_key) or {}).get('apps_seconds') or {})
        yday_entry = days_copy.get(yday_key)
        yday_obj = _bucket(yday_entry['apps_seconds']) if yday_entry and yday_entry.get('apps_seconds') else None

        week_keys = [(today_date - timedelta(days=offset)).isoformat() for offset in range(7)]
        present_days = [
            k for k in week_keys
            if k in days_copy and (days_copy[k].get('apps_seconds') or {})
        ]
        if present_days:
            day_count = len(present_days)
            totals: dict[str, float] = {}
            for dkey in present_days:
                for name, secs in days_copy[dkey]['apps_seconds'].items():
                    totals[name] = totals.get(name, 0.0) + float(secs)
            avg_map = {name: secs / day_count for name, secs in totals.items()}
            week_obj: dict[str, Any] | None = _bucket(avg_map)
        else:
            week_obj = None

        return {
            'has_live_data': self.has_live_data,
            'active_app': self._active_app,
            'date': today_key,
            'today': today_obj,
            'yesterday': yday_obj,
            'week': week_obj,
        }


class Alone:
    """Counts while no widget service runs, and hands the count over when one starts."""

    def __init__(self, switcher: Any, store_path: Path | None, locked: Callable[[], bool]) -> None:
        self.tracker = ActiveWindowTracker(store_path, resolver=switcher.resolver)
        self._switcher, self._locked = switcher, locked
        switcher.add_windows_listener(self._windows)

    def _windows(self, windows: list[dict[str, Any]]) -> None:
        if not self._locked():
            self.tracker.on_windows_changed(windows)

    def hand_over(self) -> ActiveWindowTracker:
        self._switcher.remove_windows_listener(self._windows)
        return self.tracker
