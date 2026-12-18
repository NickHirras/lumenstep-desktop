# SPDX-License-Identifier: GPL-2.0-or-later
"""One-shot, personal-login workspace. Only catalog IDs and built-ins can launch."""
from collections import Counter, defaultdict
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import plistlib
from tempfile import NamedTemporaryFile
from xml.parsers.expat import ExpatError

from gi.repository import GLib

STATE = Path(os.environ.get('XDG_STATE_HOME') or Path.home() / '.local/state') / 'lumenstep/session.json'
RUNTIME = Path(os.environ.get('XDG_RUNTIME_DIR', '/nonexistent'))
TERMINAL = RUNTIME / 'lumen-terminal'
MAX_BYTES = 4 * 1024 * 1024
CHECKPOINT_SECONDS = 30
EXCLUDED = {'lumencamera', 'lumencapture', 'org.lumenstep.camera', 'org.lumenstep.capture'}


def save(state, path=STATE):
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    data = json.dumps(state, allow_nan=False).encode()
    if len(data) > MAX_BYTES:
        raise ValueError('Session exceeds size limit')
    with NamedTemporaryFile(dir=path.parent, delete=False) as f:
        try:
            f.write(data)
            f.flush()
            os.fsync(f.fileno())
            os.replace(f.name, path)
            sync_directory(path.parent)
        finally:
            Path(f.name).unlink(missing_ok=True)


def sync_directory(directory):
    fd = os.open(directory, os.O_RDONLY | os.O_DIRECTORY)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def discard(path=STATE):
    try:
        path.unlink()
    except FileNotFoundError:
        return
    sync_directory(path.parent)


def consume(path=STATE, *, recover=False):
    """Unlink before parsing or starting anything, including on a failed restore."""
    try:
        with path.open('rb') as f:
            discard(path)
            data = f.read(MAX_BYTES + 1)
            if len(data) > MAX_BYTES:
                return None
            state = json.loads(data)
        if isinstance(state, dict) and state.get('version') == 1 and isinstance(state.get('windows'), list):
            if recover or not state.get('checkpoint'):
                return state
    except FileNotFoundError:
        pass
    except (ValueError, OSError, RecursionError) as error:
        print('Skipping saved session:', error)
    return None


def app_layout(app, pid):
    # A Settings password PTY deliberately has no workspace checkpoint.
    if type(pid) is not int or pid <= 0:
        return []
    try:
        path = TERMINAL / f'{pid}.plist' if app == 'Terminal' else RUNTIME / f'lumen-files-{pid}.plist'
        with path.open('rb') as f:
            layouts = plistlib.loads(f.read(MAX_BYTES))
        if not isinstance(layouts, list):
            return []
        if app == 'Files':
            return layouts
        for window in layouts:
            for tab in window['tabs']:
                for pane in tab['panes']:
                    if pane.pop('host', ''):
                        pane.clear()  # Remote panes become new local shells.
        return layouts
    except (OSError, ValueError, TypeError, KeyError, AttributeError, ExpatError,
            RecursionError, plistlib.InvalidFileException):
        return []


def prepare_layout(app, layouts):
    directory = TERMINAL if app == 'Terminal' else RUNTIME
    directory.mkdir(mode=0o700, exist_ok=True)
    if not isinstance(layouts, list):
        raise ValueError('Invalid app layout')
    data = plistlib.dumps(layouts)
    with NamedTemporaryFile(dir=directory, prefix='login-', delete=False) as f:
        f.write(data)
        return Path(f.name).name


def valid_placement(box):
    return (isinstance(box, list) and len(box) == 7 and
            all(type(n) is int for n in box) and 0 <= box[0] <= 0xffffffff and
            all(-1000000 <= n <= 1000000 for n in box[1:]) and
            min(box[1], box[2], box[5], box[6]) > 0)


def valid_tile(value):
    # The compositor rechecks individual cells, fractions, and occupancy.
    return (isinstance(value, list) and len(value) == 6
            and all(type(i) is int and 0 <= i <= 0x7fffffff for i in value)
            and value[0] > 0)


class Workspace:
    def __init__(self, desktop, programs, path=STATE):
        self.desktop = desktop
        self.switcher = desktop.switcher
        self.builtins = {ident.casefold(): name for name, (ident, _) in programs.items()
                         if ident.casefold() not in EXCLUDED}
        self.builtins['lumensettings'] = 'System Settings'
        self.launcher = getattr(desktop, 'launcher', None)
        self.pending = defaultdict(list)
        self.seen = set()
        self.scheduled = None
        self.candidates = None
        self.front = None
        self.path = path
        self.timer = self.writer = self.last_checkpoint = None

    def start_checkpoints(self):
        if not self.timer:
            self.writer = ThreadPoolExecutor(max_workers=1, thread_name_prefix='workspace')
            self.timer = GLib.timeout_add_seconds(CHECKPOINT_SECONDS, self.checkpoint)

    def stop_checkpoints(self):
        if self.timer:
            GLib.source_remove(self.timer)
            self.timer = None
            # A late write must never undo an opt-out or an explicit logout.
            self.writer.shutdown(wait=True)
            self.writer = self.last_checkpoint = None

    def forget(self):
        self.stop_checkpoints()
        discard(self.path)

    def checkpoint(self):
        if not self.pending:
            self.switcher.snapshot_session(self.capture_checkpoint)
        return True

    def capture_checkpoint(self, windows):
        # A timed-out compositor request isn't an empty workspace.
        if self.writer and windows is not None:
            self.writer.submit(self.write_checkpoint, self.snapshot(windows))

    def write_checkpoint(self, state):
        # Keep serialization and durable writes off the shell's UI thread.
        if state == self.last_checkpoint:
            return
        try:
            if state['windows']:
                save(dict(state, checkpoint=True), self.path)
            else:
                discard(self.path)
            self.last_checkpoint = state
        except (ValueError, OSError, TypeError, RecursionError) as error:
            print('Could not checkpoint workspace:', error)

    def identify(self, window):
        aid = window.get('app_id', '').casefold()
        if not aid or window.get('transient') or aid in EXCLUDED:
            return None
        if aid in self.builtins:
            return self.builtins[aid]
        if self.launcher:
            # Never use the switcher's fuzzy icon/name guesses to start a program.
            for ident in (window.get('instance'), aid):
                key, _ = self.switcher.resolver.match_catalog_entry(
                    ident, self.launcher.catalog.apps, allow_fallback=False)
                if key and not key.startswith('org.lumenstep.'):
                    return key
            # Some GTK clients report just "mousepad" for org.xfce.mousepad.
            # Require both the ID suffix and executable, with no ambiguity.
            if '.' not in aid:
                matches = [key for key, info in self.launcher.catalog.apps.items()
                           if not key.startswith('org.lumenstep.')
                           and key.casefold().endswith(f'.{aid}.desktop')
                           and Path(info.get_executable() or '').name.casefold() == aid]
                if len(matches) == 1:
                    return matches[0]
        return None

    def snapshot(self, windows):
        result = dict(version=1, windows=[], terminal=[])
        processes = {}
        groups = {}
        counts = Counter(self.identify(w) for w in windows)
        # labwc lists the front window first. Save in creation order to
        # match multi-window clients even when their focus order changes.
        front = next((w for w in windows if not w.get('minimized') and self.identify(w)), None)
        for win in sorted(windows, key=lambda w: w.get('id', 0)):
            key = self.identify(win)
            if not key or win.get('unresponsive'):
                continue
            if key == 'Files':
                result['files'] = app_layout(key, win.get('pid'))
            if key == 'Terminal':
                pid = win.get('pid')
                if pid not in processes:
                    processes[pid] = app_layout(key, pid)
                    result['terminal'].extend(processes[pid])
                if not processes[pid]:
                    continue
            placement = win.get('return_placement') or win.get('placement')
            result['windows'].append(dict(app=key, placement=placement, front=win is front,
                                          minimized=bool(win.get('minimized')),
                                          maximized=bool(win.get('maximized'))))
            tile = win.get('tile')
            if counts[key] == 1 and valid_tile(tile) and valid_placement(placement):
                # Group labels are local to this snapshot. Never persist a live ID.
                group = groups.setdefault(tile[0], len(groups) + 1)
                result['windows'][-1]['tile'] = [group, *tile[1:]]
        return result

    def restore(self, state):
        catalog = self.launcher.catalog.apps if self.launcher else {}
        for win in state['windows']:
            if not isinstance(win, dict) or not isinstance(win.get('app'), str):
                continue
            key = win['app']
            if key in self.builtins.values() or (key in catalog and not key.startswith('org.lumenstep.')):
                self.pending[key].append(win)
        self.unique = {key for key, saved in self.pending.items() if len(saved) == 1}
        existing = {self.identify(w) for w in self.switcher.live_windows}
        for key in existing:
            self.pending.pop(key, None)
        if not self.pending:
            return
        self.switcher.add_windows_listener(self.schedule)
        GLib.timeout_add_seconds(15, self.finish)
        for key in list(self.pending):
            try:
                if key == 'System Settings':
                    self.desktop.settings.show()
                elif key in self.builtins.values():
                    env = {}
                    if key in ('Files', 'Terminal'):
                        env[f'LUMEN_{key.upper()}_LAYOUT'] = prepare_layout(key, state.get(key.lower(), []))
                    self.desktop.open(key, restore_env=env)
                else:
                    self.launcher.launch(key)
            except (ValueError, TypeError, OverflowError, RecursionError, OSError, GLib.Error) as error:
                print('Skipping unavailable login app:', key, error)
                self.pending.pop(key, None)

    def schedule(self, windows):
        # Files and other clients briefly map a startup window before their
        # actual document windows. Only place views that survived startup.
        candidates = frozenset(w['id'] for w in windows if self.identify(w) in self.pending)
        if self.candidates == candidates:
            return
        self.candidates = candidates
        # Measure from the last candidate change. A transient view from
        # a slower app may appear just before the first app's deadline.
        if self.scheduled:
            GLib.source_remove(self.scheduled)
        self.scheduled = GLib.timeout_add(500, self.place) if candidates else None

    def place(self):
        self.scheduled = None
        windows = self.switcher.live_windows
        counts = Counter(self.identify(w) for w in windows)
        for window in sorted(windows, key=lambda w: w['id']):
            wid = window['id']
            if wid in self.seen:
                continue
            key = self.identify(window)
            if key not in self.pending:
                continue
            self.seen.add(wid)
            saved = self.pending[key].pop(0)
            if not self.pending[key]:
                del self.pending[key]
            if saved.get('front') is True and not saved.get('minimized'):
                self.front = wid
            box = saved.get('placement')
            if valid_placement(box):
                args = [wid, *box, int(saved.get('maximized') is True), int(saved.get('minimized') is True)]
                if key in self.unique and counts[key] == 1 and valid_tile(saved.get('tile')):
                    args.extend(saved['tile'])
                self.switcher.send_command('restore_view ' + ' '.join(map(str, args)))
        if not self.pending:
            # Avoid taking focus from an unrelated app started during login.
            if self.front and all(w['id'] in self.seen for w in windows if w.get('focused')):
                self.switcher.focus_view(self.front)
            self.finish()

    def finish(self):
        if self.scheduled:
            GLib.source_remove(self.scheduled)
            self.scheduled = None
        self.front = None
        self.pending.clear()
        self.switcher.remove_windows_listener(self.schedule)
        return False
