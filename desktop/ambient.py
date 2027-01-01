# SPDX-License-Identifier: GPL-2.0-or-later
"""Personal-session consent and scheduling for optional local assistance."""
from __future__ import annotations

import json
import os
from pathlib import Path
import sqlite3
import stat
import threading
import time

import local_policy
import recent_history

SOURCES = {'documents': ('note', 'pdf'), 'recording': ('recording',), 'article': ('article',),
           'event': ('event',), 'contact': ('contact',), 'mail': ('mail',)}
ALL_SOURCES = (*SOURCES, 'notes')
LOCAL_TOOLS = ('writing', 'meetings')
FEATURES = ('notifications', *LOCAL_TOOLS)
# Shared Notes are queried live. Toggling them never schedules or clears an index.
SWITCHES = ('enabled', 'paused', 'background', 'notes', *SOURCES, *FEATURES)
OFF = dict.fromkeys((*SWITCHES, 'cleanup'), False)


def preferences(directory):
    """Only a missing preference retains the original, on-demand keyword search."""
    try:
        raw = recent_history.read_bounded(directory / 'ambient.json', 4096, private=True)
        data = json.loads(raw)
        if isinstance(data, dict):
            data.setdefault('notes', False)  # Existing installations keep their other grants.
            if data.keys() == OFF.keys() and all(type(v) is bool for v in data.values()):
                return data
    except FileNotFoundError:
        return None
    except (ValueError, OSError, RecursionError):
        pass
    return OFF.copy()


def exclusions(directory):
    """Apply the same folder exclusions as Files, even to a cold, read-only cache."""
    try:
        raw = recent_history.read_bounded(directory / 'recents/history.json',
                                          recent_history.MAX_HISTORY_BYTES, private=True)
        paths = json.loads(raw).get('excluded', [])
        if isinstance(paths, list) and all(recent_history.recent_path(p) for p in paths):
            return tuple(Path(p) for p in paths)
    except FileNotFoundError:
        return ()
    except (AttributeError, OSError, ValueError, RecursionError):
        pass
    return (Path('/'),)


def kinds(prefs):
    if prefs is None:
        return None
    if not prefs['enabled'] or prefs['paused'] or prefs['cleanup']:
        return frozenset()
    return frozenset(kind for key, values in SOURCES.items() if prefs[key] for kind in values)


class Ambient:
    """One low-priority pass at a time. The shell calls tick once a second."""

    def __init__(self, personal, runtime):
        self.personal = personal
        self.lock = runtime / 'locked'
        self.directory = Path(os.getenv('XDG_STATE_HOME') or Path.home() / '.local/state') / 'lumenstep'
        self.prefs = preferences(self.directory) if personal else None
        self.private = lambda: False
        self.worker = None
        self.clear_legacy = False
        self.index = None
        self.stop = threading.Event()
        self.next_run = 0
        self.power_ok = False  # Wait for the first observation from Settings.
        self.status = ''
        self.result = None

    def allowed(self, feature):
        p = self.prefs
        return bool(self.personal and p and p['enabled'] and not p['paused'] and p.get(feature)
                    and not self.lock.exists() and not self.private() and not self.stop.is_set())

    def snapshot(self):
        if not self.personal:
            return {}
        return dict(self.prefs or OFF, managed=self.prefs is not None, status=self.status)

    def _save(self, data):
        self.directory.mkdir(mode=0o700, parents=True, exist_ok=True)
        info = self.directory.lstat()
        if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o022:
            raise OSError('Unsafe state directory')
        local_policy.save(self.directory / 'ambient.json', json.dumps(data))
        self.prefs = data
        self.next_run = 0

    def exclusions_changed(self):
        if self.personal:
            if self.prefs is None:
                # Keep ordinary keyword search available after privacy edits.
                self.clear_legacy = True
                self.next_run = 0
            else:
                self._save(dict(self.prefs, cleanup=True))

    def change(self, key, value):
        if not self.personal or self.lock.exists() or self.stop.is_set():
            raise PermissionError()
        p = (self.prefs or OFF).copy()
        if key == 'clear':
            p.update(cleanup=True, paused=p['enabled'])
        elif key == 'sources' and type(value) in (int, bool) and value in (0, 1) and p['enabled']:
            flag = bool(value)
            if all(p[s] == flag for s in ALL_SOURCES) and self.prefs is not None:
                return
            if any(p[s] != flag for s in SOURCES):
                p['cleanup'] = True
            for s in ALL_SOURCES:
                p[s] = flag
        elif key == 'local_tools' and type(value) in (int, bool) and value in (0, 1) and p['enabled']:
            flag = bool(value)
            if all(p[t] == flag for t in LOCAL_TOOLS) and self.prefs is not None:
                return
            for t in LOCAL_TOOLS:
                p[t] = flag
        elif (key in SWITCHES and type(value) in (int, bool) and value in (0, 1)
              and (key == 'enabled' or p['enabled'])):
            if p[key] == bool(value) and self.prefs is not None:
                return
            p[key] = bool(value)
            if key == 'enabled':
                p['paused'] = False
                if not value:
                    p = OFF.copy()
                elif not any(p[s] for s in ALL_SOURCES):
                    for src in SOURCES:
                        p[src] = True
            if key == 'enabled' or key in SOURCES:
                p['cleanup'] = True
        else:
            raise ValueError()
        self._save(p)
        self.status = 'Clearing the Recall index…' if p['cleanup'] else ''

    def _can_index(self):
        return self.power_ok and self.allowed('background') and bool(kinds(self.prefs))

    def _work(self, clear):
        import recall
        try:
            # Linux applies the priority to this thread, leaving the shell responsive.
            os.nice(15)
            if self.index is None:
                self.index = recall.RecallIndex(runtime_dir=self.lock.parent, personal=True)
            if clear:
                self.index.erase()
                self.result = 'cleared'
                return
            import local_models
            import local_runtime
            if not local_runtime.background_available() or local_models.performance() == 'battery':
                self.result = 'deferred'
                return
            stats = self.index.refresh(max_files=12, time_budget_ms=45,
                                       cancelled=lambda: not self._can_index())
            self.result = 'complete' if stats['complete'] else 'partial'
        except PermissionError:
            self.result = 'error' if clear else 'cancelled'
        except (OSError, ValueError, sqlite3.Error):
            self.result = 'error'

    def tick(self):
        """Return True only when Settings needs to redraw."""
        if not self.personal or self.stop.is_set() or (self.prefs is None and not self.clear_legacy):
            return False
        before = self.snapshot()
        now = time.monotonic()
        if self.worker:
            if self.worker.is_alive():
                return False
            self.worker = None
            if not self._can_index() and self.result in ('deferred', 'complete', 'partial'):
                self.result = 'cancelled'
            if self.result == 'cleared':
                try:
                    self.clear_legacy = False
                    if self.prefs is not None:
                        self._save(dict(self.prefs, cleanup=False))
                    self.status = 'Recall index cleared.'
                except OSError:
                    self.result = 'error'
            if self.result == 'error':
                self.status = 'Could not update the Recall index. Retrying in one minute.'
                self.next_run = now + 60
            elif self.result == 'deferred':
                self.status = 'Waiting for available resources.'
                self.next_run = now + 30
            elif self.result == 'cancelled':
                self.status = ''
            elif self.result == 'complete':
                self.status = 'Background indexing complete.'
                self.next_run = now + 300
        clear = self.clear_legacy or (self.prefs and self.prefs['cleanup'])
        if clear and self.result not in ('error', 'cleared'):
            self.next_run = 0
        if not clear and self.allowed('background') and kinds(self.prefs) and not self.power_ok:
            self.status = 'Waiting for AC power with Battery Saver off.'
            self.next_run = 0
        if (clear or self._can_index()) and now >= self.next_run:
            self.status = 'Clearing the Recall index…' if clear else 'Updating the Recall index…'
            self.result = None
            self.worker = threading.Thread(target=self._work, args=(clear,), name='lumen-index', daemon=True)
            self.worker.start()
        return before != self.snapshot()

    def shutdown(self):
        self.stop.set()
        if self.worker:
            self.worker.join(timeout=1)
        if self.index and not (self.worker and self.worker.is_alive()):
            self.index.close()
