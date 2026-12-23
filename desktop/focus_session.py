# SPDX-License-Identifier: GPL-2.0-or-later
"""First-class timed Focus Sessions with reversible baseline state and Live Activities."""
from __future__ import annotations

from dataclasses import dataclass
import json
import math
import os
from pathlib import Path
import socket
import stat
import time

try:
    from gi.repository import Gio, GLib
except ImportError:  # pragma: no cover - headless unit tests without GI
    Gio = None
    GLib = None

MIN_DURATION_MINUTES = 1
MAX_DURATION_MINUTES = 240
DEFAULT_DURATION_MINUTES = 25
DEFAULT_EXTEND_MINUTES = 15

FOCUS_ACTIVITY_ID = 'focus:session'
FOCUS_SOCKET_OP_ID = 'focus-session'
FOCUS_NOTICE_SOURCE = 'org.lumenstep.focus'
FOCUS_NOTICE_KEY = 'focus:complete'

MPRIS_PREFIX = 'org.mpris.MediaPlayer2.'
MPRIS_LISTEN_BUS = 'org.mpris.MediaPlayer2.LumenListen'
MPRIS_PATH = '/org/mpris/MediaPlayer2'
MPRIS_PLAYER = 'org.mpris.MediaPlayer2.Player'
MPRIS_PROPS = 'org.freedesktop.DBus.Properties'

_MAX_SCENES_BYTES = 4 * 1024 * 1024


def clean_focus_title(raw: str | None, limit: int = 48) -> str:
    """Sanitize a focus session title to single-line printable text."""
    if not isinstance(raw, str):
        return ''
    cleaned = ' '.join(''.join(ch for ch in raw if ord(ch) >= 0x20 and ord(ch) != 0x7f).split())
    return cleaned[:limit].rstrip()


def _resolve_config_home(config_home: Path | str | None = None, home: Path | str | None = None) -> Path:
    if config_home is not None:
        return Path(config_home)
    env_cfg = (os.environ.get('XDG_CONFIG_HOME') or '').strip()
    if env_cfg and os.path.isabs(env_cfg):
        return Path(env_cfg)
    base_home = Path(home) if home is not None else Path.home()
    return base_home / '.config'


def _resolve_runtime_dir(runtime_dir: Path | str | None = None) -> Path:
    if runtime_dir is not None:
        return Path(runtime_dir)
    run = (os.environ.get('LUMEN_RUN') or os.environ.get('XDG_RUNTIME_DIR') or '').strip()
    if run:
        return Path(run)
    return Path(f'/tmp/lumen-runtime-{os.getuid()}')


def load_scenes_map(
    *,
    config_home: Path | str | None = None,
    home: Path | str | None = None,
) -> dict[str, dict]:
    """Read `$XDG_CONFIG_HOME/lumenstep/scenes.json` safely without following symlinks."""
    path = _resolve_config_home(config_home, home) / 'lumenstep' / 'scenes.json'
    try:
        flags = os.O_RDONLY | os.O_NONBLOCK
        if hasattr(os, 'O_NOFOLLOW'):
            flags |= os.O_NOFOLLOW
        fd = os.open(path, flags)
        with os.fdopen(fd, 'rb') as stream:
            info = os.fstat(stream.fileno())
            if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid():
                return {}
            if info.st_size <= 0 or info.st_size > _MAX_SCENES_BYTES:
                return {}
            raw = stream.read(_MAX_SCENES_BYTES + 1)
    except OSError:
        return {}
    if len(raw) > _MAX_SCENES_BYTES:
        return {}
    try:
        data = json.loads(raw.decode('utf-8'))
    except (UnicodeDecodeError, ValueError, RecursionError):
        return {}
    if not isinstance(data, dict) or data.get('version') != 1 or not isinstance(data.get('scenes'), dict):
        return {}
    out: dict[str, dict] = {}
    for name, scene in data['scenes'].items():
        if isinstance(name, str) and name.strip() and name.isprintable() and len(name.encode('utf-8')) <= 32:
            if isinstance(scene, dict):
                out[name.strip()] = scene
    return out


def list_saved_scenes(
    *,
    config_home: Path | str | None = None,
    home: Path | str | None = None,
) -> list[str]:
    """Return sorted saved scene names from `scenes.json`."""
    scenes = load_scenes_map(config_home=config_home, home=home)
    return sorted(scenes.keys(), key=str.casefold)


@dataclass
class _BaselineSnapshot:
    prior_indefinite_dnd: bool = False
    prior_dnd_active: bool = False
    prior_dnd_until: float = 0.0
    focus_enabled_quiet: bool = False
    used_quiet_for: bool = False
    applied_dnd_until: float = 0.0
    prior_digest_at: float = 0.0
    started_music: bool = False
    started_music_bus: str = ''
    started_music_owner: str = ''
    scene_undo: str = ''
    applied_scene: str = ''


class _ActivitiesSocketPeer:
    """Client peer for `$XDG_RUNTIME_DIR/lumen-activities.sock` when no in-process controller is attached."""

    def __init__(self, runtime_dir: Path, *, on_stop=None, on_show=None):
        self.runtime_dir = runtime_dir
        self.on_stop = on_stop
        self.on_show = on_show
        self._sock: socket.socket | None = None
        self._watch_id = 0
        self._rx_buf = bytearray()

    def _socket_path(self) -> Path:
        explicit = (os.environ.get('LUMEN_ACTIVITIES_SOCKET') or '').strip()
        if explicit:
            return Path(explicit)
        return self.runtime_dir / 'lumen-activities.sock'

    def _ensure_connected(self) -> bool:
        if self._sock is not None:
            return True
        spath = self._socket_path()
        try:
            st = os.stat(spath)
            if not stat.S_ISSOCK(st.st_mode):
                return False
            sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            sock.settimeout(0.3)
            sock.connect(str(spath))
            sock.setblocking(False)
            self._sock = sock
            if GLib is not None:
                self._watch_id = GLib.io_add_watch(
                    sock.fileno(),
                    GLib.PRIORITY_DEFAULT,
                    GLib.IO_IN | GLib.IO_HUP | GLib.IO_ERR,
                    self._on_io,
                )
            return True
        except OSError:
            self.close()
            return False

    def poll_commands(self) -> None:
        """Non-blocking drain for headless tests without a running GLib main loop."""
        if self._sock is None:
            return
        while True:
            try:
                chunk = self._sock.recv(4096)
            except BlockingIOError:
                break
            except OSError:
                self.close()
                return
            if not chunk:
                self.close()
                return
            self._rx_buf.extend(chunk)
        self._process_buffer()

    def _process_buffer(self) -> None:
        while True:
            idx = self._rx_buf.find(b'\n')
            if idx < 0:
                break
            raw = bytes(self._rx_buf[:idx])
            del self._rx_buf[:idx + 1]
            if not raw.strip():
                continue
            try:
                msg = json.loads(raw.decode('utf-8'))
            except (UnicodeDecodeError, ValueError):
                continue
            if not isinstance(msg, dict) or msg.get('id') != FOCUS_SOCKET_OP_ID:
                continue
            cmd = msg.get('type') or msg.get('cmd')
            if cmd == 'stop' and callable(self.on_stop):
                self.on_stop()
            elif cmd == 'show' and callable(self.on_show):
                self.on_show()

    def _on_io(self, _fd: int, cond: int) -> bool:
        if self._sock is None:
            self._watch_id = 0
            return False
        if cond & GLib.IO_IN:
            self.poll_commands()
        if self._sock is None or (cond & (GLib.IO_HUP | GLib.IO_ERR)):
            self.close()
            return False
        return True

    def upsert(self, *, label: str, status: str, completed: int, total: int, can_stop: bool = True) -> bool:
        payload = {
            'type': 'upsert',
            'id': FOCUS_SOCKET_OP_ID,
            'app_id': 'org.lumenstep.calendar',
            'kind': 'job',
            'label': label,
            'status': status,
            'completed': int(completed),
            'total': int(total),
            'can_stop': bool(can_stop),
        }
        return self._send(payload)

    def finish(self) -> bool:
        if self._sock is None:
            return False
        return self._send({'type': 'finish', 'id': FOCUS_SOCKET_OP_ID})

    def _send(self, payload: dict) -> bool:
        if not self._ensure_connected() or self._sock is None:
            return False
        raw = (json.dumps(payload, separators=(',', ':')) + '\n').encode('utf-8')
        try:
            self._sock.sendall(raw)
            return True
        except OSError:
            self.close()
            return False

    def close(self) -> None:
        if self._watch_id and GLib is not None:
            try:
                GLib.source_remove(self._watch_id)
            except Exception:
                pass
        self._watch_id = 0
        if self._sock is not None:
            try:
                self._sock.close()
            except OSError:
                pass
        self._sock = None
        self._rx_buf.clear()


class FocusSessionController:
    """Orchestrates a calm, reversible timed Focus Session across the desktop."""

    APP_META = dict(
        app_key='org.lumenstep.calendar.desktop',
        app_id='org.lumenstep.calendar',
        app_name='Focus',
        icon_key='LumenCalendar',
    )

    def __init__(
        self,
        desktop=None,
        *,
        activities=None,
        notifications=None,
        mpris=None,
        runtime_dir: Path | str | None = None,
        config_home: Path | str | None = None,
        home_dir: Path | str | None = None,
        clock=time.monotonic,
        enable_socket_client: bool = True,
    ):
        self.desktop = desktop
        self._activities_override = activities
        self._notifications_override = notifications
        self._mpris_override = mpris
        self.runtime_dir = _resolve_runtime_dir(runtime_dir)
        self.home_dir = Path(home_dir) if home_dir is not None else Path.home()
        self.config_home = _resolve_config_home(config_home, self.home_dir)
        self._clock = clock

        self._active = False
        self._paused = False
        self._title = ''
        self._scene_name = ''
        self._quiet = True
        self._play_music = False
        self._duration_minutes = DEFAULT_DURATION_MINUTES
        self._total_seconds = 0.0
        self._end_mono = 0.0
        self._paused_remaining = 0.0
        self._baseline: _BaselineSnapshot | None = None
        self._tick_timer = 0
        self._music_retry_timer = 0
        self._music_retry_attempts = 0
        self._last_published_signature: tuple | None = None
        self._listeners: list = []
        self._stopped = False

        self._socket_peer = (
            _ActivitiesSocketPeer(
                self.runtime_dir,
                on_stop=lambda: self.stop(),
                on_show=self._show_focus_controls,
            )
            if enable_socket_client
            else None
        )

    # --- Dependency Accessors ---

    @property
    def _activities(self):
        if self._activities_override is not None:
            return self._activities_override
        if self.desktop is not None:
            act = getattr(self.desktop, 'activities', None)
            if act is not None and hasattr(act, 'set_local'):
                return act
        return None

    @property
    def _notifications(self):
        if self._notifications_override is not None:
            return self._notifications_override
        if self.desktop is not None:
            return getattr(self.desktop, 'notifications', None)
        return None

    @property
    def _mpris(self):
        if self._mpris_override is not None:
            return self._mpris_override
        if self.desktop is not None:
            mk = getattr(self.desktop, 'media_keys', None)
            ctrl = getattr(mk, 'mpris', None)
            if ctrl is not None:
                return ctrl
        return None

    def is_locked(self) -> bool:
        if (self.runtime_dir / 'locked').exists():
            return True
        if self.desktop is not None:
            cap = getattr(self.desktop, 'capture', None)
            if cap is not None and callable(getattr(cap, 'locked', None)):
                try:
                    if cap.locked() is True:
                        return True
                except Exception:
                    pass
        return False

    def add_listener(self, callback) -> None:
        if callable(callback) and callback not in self._listeners:
            self._listeners.append(callback)

    def remove_listener(self, callback) -> None:
        if callback in self._listeners:
            self._listeners.remove(callback)

    def _notify_listeners(self) -> None:
        for cb in list(self._listeners):
            try:
                cb()
            except Exception:
                pass

    # --- Calculations & Formatting ---

    def _remaining_seconds_now(self, now: float | None = None) -> float:
        if not self._active:
            return 0.0
        if self._paused:
            return max(0.0, self._paused_remaining)
        cur = self._clock() if now is None else now
        return max(0.0, self._end_mono - cur)

    def _display_title(self, *, locked: bool = False) -> str:
        if locked or not self._title:
            return 'Focus'
        return self._title

    def _format_label(self, remaining_sec: float, *, locked: bool = False) -> str:
        head = self._display_title(locked=locked)
        if locked or self._paused:
            rem_min = max(1, int(math.ceil(remaining_sec / 60.0))) if remaining_sec > 0 else 1
            if locked:
                return f'Focus \u00b7 Paused ({rem_min}m left)'
            return f'{head} \u00b7 {rem_min}m left (Paused)'
        rem_min = max(1, int(math.ceil(remaining_sec / 60.0)))
        return f'{head} \u00b7 {rem_min}m left'

    def status(self) -> dict:
        """Return a privacy-safe snapshot of the current Focus session."""
        locked = self.is_locked()
        scenes = list_saved_scenes(config_home=self.config_home, home=self.home_dir)
        if not self._active:
            return {
                'ok': True,
                'active': False,
                'paused': False,
                'title': '',
                'display_title': 'Focus',
                'label': 'Focus',
                'duration_minutes': 0,
                'remaining_seconds': 0,
                'remaining_minutes': 0,
                'progress': 0.0,
                'quiet': False,
                'play_music': False,
                'started_music': False,
                'scene': '',
                'scene_undo': '',
                'can_extend': False,
                'available_scenes': [] if locked else scenes,
            }

        rem_sec = self._remaining_seconds_now()
        total_sec = max(1.0, self._total_seconds)
        elapsed_sec = max(0.0, min(total_sec, total_sec - rem_sec))
        progress = max(0.0, min(1.0, elapsed_sec / total_sec))
        rem_min = max(1, int(math.ceil(rem_sec / 60.0))) if rem_sec > 0 else 0
        display_title = self._display_title(locked=locked)
        label = self._format_label(rem_sec, locked=locked)
        base = self._baseline or _BaselineSnapshot()
        return {
            'ok': True,
            'active': True,
            'paused': bool(self._paused or locked),
            'title': '' if locked else self._title,
            'display_title': display_title,
            'label': label,
            'duration_minutes': int(round(total_sec / 60.0)),
            'remaining_seconds': int(math.ceil(rem_sec)),
            'remaining_minutes': rem_min,
            'progress': round(progress, 4),
            'quiet': bool(self._quiet),
            'play_music': bool(self._play_music),
            'started_music': bool(base.started_music),
            'scene': '' if locked else self._scene_name,
            'scene_undo': '' if locked else base.scene_undo,
            'can_extend': rem_sec + 60.0 <= MAX_DURATION_MINUTES * 60.0,
            'available_scenes': [] if locked else scenes,
        }

    def popover_model(self) -> dict:
        """Compact Focus control model shared by GTK and AppKit Date & Clock popovers."""
        st = self.status()
        if not st['active']:
            return {
                'active': False,
                'label': 'Focus',
                'presets': [25, 45],
            }
        return {
            'active': True,
            'paused': st['paused'],
            'label': st['label'],
            'title': st['display_title'],
            'remainingMinutes': st['remaining_minutes'],
            'progress': st['progress'],
            'quiet': st['quiet'],
            'canExtend': st['can_extend'],
        }

    # --- Lifecycle: Start, Extend, Lock/Unlock, Stop, Complete ---

    @staticmethod
    def _validate_minutes(value, field_name: str = 'duration_minutes') -> int:
        if isinstance(value, bool) or not isinstance(value, (int, float)):
            raise ValueError(f'{field_name} must be an integer between {MIN_DURATION_MINUTES} and {MAX_DURATION_MINUTES}.')
        mins = int(value)
        if mins != value or not (MIN_DURATION_MINUTES <= mins <= MAX_DURATION_MINUTES):
            raise ValueError(f'{field_name} must be between {MIN_DURATION_MINUTES} and {MAX_DURATION_MINUTES} minutes.')
        return mins

    def start(
        self,
        *,
        duration_minutes: int = DEFAULT_DURATION_MINUTES,
        title: str = '',
        scene_name: str = '',
        quiet: bool = True,
        play_music: bool = False,
    ) -> dict:
        if self._stopped:
            raise RuntimeError('FocusSessionController is shut down.')
        if self.is_locked():
            raise PermissionError('Cannot start a Focus session while the screen is locked.')

        mins = self._validate_minutes(duration_minutes, 'duration_minutes')
        cleaned_title = clean_focus_title(title)
        want_quiet = bool(quiet)
        want_music = bool(play_music)

        canonical_scene = ''
        raw_scene = (scene_name or '').strip()
        if raw_scene:
            scenes = load_scenes_map(config_home=self.config_home, home=self.home_dir)
            if raw_scene in scenes:
                canonical_scene = raw_scene
            else:
                matched = next((k for k in scenes if k.casefold() == raw_scene.casefold()), '')
                if not matched:
                    raise ValueError(f'Unknown scene: {raw_scene}')
                canonical_scene = matched

        now = self._clock()
        duration_sec = float(mins * 60)

        # Snapshot pre-focus baseline only when entering Focus from idle so
        # restarting/adjusting an active Focus session never mistakes Focus's
        # own DND or music state for the user's pre-focus baseline!
        if not self._active or self._baseline is None:
            baseline = self._capture_baseline()
        else:
            baseline = self._baseline
            if not want_quiet and baseline.focus_enabled_quiet:
                self._restore_quiet_baseline(baseline, now)
                baseline.focus_enabled_quiet = False
                baseline.used_quiet_for = False
                baseline.applied_dnd_until = 0.0

        # Label what arrives from here on, even when the person was already in Do Not Disturb.
        self._annotate_quiet('focus' if want_quiet else None, cleaned_title)

        # 1. Apply Quiet / Do Not Disturb BEFORE scene application so console_scenes
        #    respects active timed DND (`Keeping timed Do Not Disturb`).
        if want_quiet:
            self._apply_quiet(baseline, int(duration_sec))

        # 2. Apply optional named workspace scene.
        if canonical_scene:
            undo_receipt = self._apply_scene(canonical_scene, quiet_override=want_quiet)
            baseline.applied_scene = canonical_scene
            if undo_receipt:
                baseline.scene_undo = undo_receipt

        # 3. Start or resume Listen / active MPRIS2 player if requested.
        if want_music:
            self._apply_music_start(baseline)

        self._active = True
        self._paused = False
        self._title = cleaned_title
        self._scene_name = canonical_scene
        self._quiet = want_quiet
        self._play_music = want_music
        self._duration_minutes = mins
        self._total_seconds = duration_sec
        self._end_mono = now + duration_sec
        self._paused_remaining = 0.0
        self._baseline = baseline
        self._last_published_signature = None

        self._ensure_tick_timer()
        self._publish_activity(force=True)
        self._notify_listeners()
        return self.status()

    def extend(self, minutes: int = DEFAULT_EXTEND_MINUTES) -> dict:
        if not self._active:
            raise RuntimeError('No active Focus session to extend.')
        if self.is_locked():
            raise PermissionError('Cannot modify Focus session while the screen is locked.')
        add_mins = self._validate_minutes(minutes, 'minutes')
        now = self._clock()
        rem_sec = self._remaining_seconds_now(now)
        max_rem_sec = float(MAX_DURATION_MINUTES * 60)
        added_sec = max(0.0, min(float(add_mins * 60), max_rem_sec - rem_sec))
        if added_sec > 0.0:
            self._total_seconds += added_sec
            if self._paused:
                self._paused_remaining += added_sec
            else:
                self._end_mono += added_sec
            if self._quiet and self._baseline is not None and self._baseline.focus_enabled_quiet:
                self._extend_quiet_if_unmodified(self._baseline, int(math.ceil(rem_sec + added_sec)))
        self._publish_activity(force=True)
        self._notify_listeners()
        return self.status()

    def on_lock_changed(self, locked: bool) -> None:
        """Pause Focus countdown and redact private titles while screen is locked."""
        if not self._active:
            return
        now = self._clock()
        if locked and not self._paused:
            self._paused_remaining = max(0.0, self._end_mono - now)
            self._paused = True
            self._publish_activity(force=True)
            self._notify_listeners()
        elif not locked and self._paused:
            self._end_mono = now + max(0.0, self._paused_remaining)
            self._paused_remaining = 0.0
            self._paused = False
            if self._remaining_seconds_now(now) <= 0.0:
                self._complete()
                return
            self._publish_activity(force=True)
            self._notify_listeners()

    def tick(self) -> bool:
        """Advance timer state; returns True while Focus remains active."""
        if self._socket_peer is not None:
            self._socket_peer.poll_commands()
        if not self._active or self._stopped:
            self._cancel_tick_timer()
            return False

        locked = self.is_locked()
        if locked != self._paused:
            self.on_lock_changed(locked)
            if not self._active:
                return False

        if self._paused:
            return True

        now = self._clock()
        rem = self._end_mono - now
        if rem <= 0.0:
            self._complete()
            return False

        self._publish_activity(force=False)
        return True

    def _on_glib_tick(self) -> bool:
        keep = self.tick()
        if not keep:
            self._tick_timer = 0
        return keep

    def stop(self, *, undo_scene: bool = False) -> dict:
        """End the Focus session early and restore pre-focus baseline state."""
        if not self._active:
            return {'ok': True, 'active': False, 'was_active': False}
        result = self._teardown_session(natural_completion=False, undo_scene=undo_scene)
        self._notify_listeners()
        return result

    def _complete(self) -> None:
        """Handle natural timer expiry: restore baseline, then post one calm notification."""
        completed_title = self._title
        duration_mins = int(round(max(60.0, self._total_seconds) / 60.0))
        prior_digest_at = self._baseline.prior_digest_at if self._baseline else 0.0
        self._teardown_session(natural_completion=True, undo_scene=False)
        digest = self._quiet_digest()
        missed = digest.get('total', 0) if digest.get('created_at', 0.0) != prior_digest_at else 0
        self._post_completion_notification(completed_title, duration_mins, missed)
        self._notify_listeners()

    def _teardown_session(self, *, natural_completion: bool, undo_scene: bool) -> dict:
        now = self._clock()
        baseline = self._baseline or _BaselineSnapshot()

        self._cancel_tick_timer()
        self._cancel_music_retry()
        self._withdraw_activity()

        restored_quiet = self._restore_quiet_baseline(baseline, now)
        self._annotate_quiet(None)
        paused_music = False
        if baseline.started_music:
            paused_music = self._pause_focus_started_music(baseline)

        undid_scene = False
        if undo_scene and baseline.scene_undo:
            undid_scene = self._undo_scene(baseline.scene_undo)

        self._active = False
        self._paused = False
        self._title = ''
        self._scene_name = ''
        self._total_seconds = 0.0
        self._end_mono = 0.0
        self._paused_remaining = 0.0
        self._baseline = None
        self._last_published_signature = None

        return {
            'ok': True,
            'active': False,
            'was_active': True,
            'completed': natural_completion,
            'restored_quiet': restored_quiet,
            'paused_music': paused_music,
            'undid_scene': undid_scene,
        }

    def shutdown(self) -> None:
        self._stopped = True
        self._cancel_tick_timer()
        self._cancel_music_retry()
        if self._active:
            self._withdraw_activity()
            self._annotate_quiet(None)
            self._active = False
        if self._socket_peer is not None:
            self._socket_peer.close()

    # --- Baseline Snapshot & Restoration Helpers ---

    def _capture_baseline(self) -> _BaselineSnapshot:
        notif = self._notifications
        indef_dnd = False
        dnd_active = False
        dnd_until = 0.0
        if notif is not None:
            dnd_active = bool(getattr(notif, 'dnd', False))
            if hasattr(notif, '_dnd'):
                indef_dnd = bool(getattr(notif, '_dnd'))
            else:
                indef_dnd = dnd_active and not float(getattr(notif, 'dnd_until', 0.0) or 0.0)
            dnd_until = float(getattr(notif, 'dnd_until', 0.0) or 0.0)
        return _BaselineSnapshot(
            prior_indefinite_dnd=indef_dnd,
            prior_dnd_active=dnd_active,
            prior_dnd_until=dnd_until,
            prior_digest_at=self._quiet_digest().get('created_at', 0.0),
        )

    def _annotate_quiet(self, reason: str | None, title: str = '') -> None:
        annotate = getattr(self._notifications, 'set_quiet_context', None)
        if callable(annotate):
            annotate(reason, title=title)

    def _quiet_digest(self) -> dict:
        digest = getattr(self._notifications, 'quiet_digest', None)
        return digest if isinstance(digest, dict) else {}

    def _apply_quiet(self, baseline: _BaselineSnapshot, seconds: int) -> None:
        notif = self._notifications
        if notif is None:
            return
        if baseline.prior_indefinite_dnd or bool(getattr(notif, '_dnd', False)):
            return
        clamped = max(1, min(86400, int(seconds)))
        quiet_for = getattr(notif, 'quiet_for', None)
        if callable(quiet_for):
            try:
                quiet_for(clamped)
                baseline.focus_enabled_quiet = True
                baseline.used_quiet_for = True
                baseline.applied_dnd_until = float(getattr(notif, 'dnd_until', 0.0) or 0.0)
                return
            except Exception:
                pass
        try:
            notif.dnd = True
            if callable(getattr(notif, 'changed', None)):
                notif.changed()
            baseline.focus_enabled_quiet = True
            baseline.used_quiet_for = False
            baseline.applied_dnd_until = 0.0
        except Exception:
            pass

    def _extend_quiet_if_unmodified(self, baseline: _BaselineSnapshot, new_remaining_seconds: int) -> None:
        notif = self._notifications
        if notif is None or not baseline.focus_enabled_quiet:
            return
        if not bool(getattr(notif, 'dnd', False)):
            # User manually turned DND off mid-session; respect their override.
            return
        if baseline.used_quiet_for:
            if bool(getattr(notif, '_dnd', False)):
                return
            cur_until = float(getattr(notif, 'dnd_until', 0.0) or 0.0)
            if baseline.applied_dnd_until > 0.0 and cur_until > 0.0 and abs(cur_until - baseline.applied_dnd_until) > 2.5:
                # User manually set a different timed quiet duration; keep it.
                return
            try:
                notif.quiet_for(max(1, min(86400, int(new_remaining_seconds))))
                baseline.applied_dnd_until = float(getattr(notif, 'dnd_until', 0.0) or 0.0)
            except Exception:
                pass

    def _restore_quiet_baseline(self, baseline: _BaselineSnapshot, now: float) -> bool:
        notif = self._notifications
        if notif is None or not baseline.focus_enabled_quiet:
            return False
        if baseline.prior_indefinite_dnd:
            return False
        if not bool(getattr(notif, 'dnd', False)):
            # User already turned DND off manually mid-session.
            return False

        if baseline.used_quiet_for:
            # If user manually switched indefinite DND on mid-session, respect it.
            if bool(getattr(notif, '_dnd', False)):
                return False
            cur_until = float(getattr(notif, 'dnd_until', 0.0) or 0.0)
            if baseline.applied_dnd_until > 0.0 and cur_until > 0.0 and abs(cur_until - baseline.applied_dnd_until) > 2.5:
                return False

        # Restore prior timed DND if it still has remaining duration; otherwise turn DND off.
        if baseline.prior_dnd_until > now + 1.0 and callable(getattr(notif, 'quiet_for', None)):
            try:
                notif.quiet_for(max(1, min(86400, int(round(baseline.prior_dnd_until - now)))))
                return True
            except Exception:
                pass

        try:
            notif.dnd = False
            if callable(getattr(notif, 'changed', None)):
                notif.changed()
            return True
        except Exception:
            return False

    # --- Optional Scene Application & Undo ---

    def _apply_scene(self, scene_name: str, *, quiet_override: bool) -> str:
        if self.desktop is None:
            return ''
        ws = getattr(self.desktop, 'workspaces', None)
        sw = getattr(self.desktop, 'switcher', None)
        if ws is not None and sw is not None and hasattr(ws, 'workspaces'):
            try:
                import console_scenes
                live_wins = list(getattr(sw, 'live_windows', None) or ())
                mask = 'quiet' if quiet_override else ''
                dry = console_scenes.handle(
                    self.desktop,
                    ['_plan_scene', scene_name, mask, '--dry-run'],
                    live_wins,
                )
                rev = dry.get('revision')
                if isinstance(rev, str) and rev:
                    applied = console_scenes.handle(
                        self.desktop,
                        ['_plan_scene', scene_name, mask, '--revision', rev],
                        live_wins,
                    )
                    return str(applied.get('undo') or '')
            except Exception:
                pass
        widgets = getattr(self.desktop, 'widgets', None)
        if widgets is not None and callable(getattr(widgets, 'set_active_scene', None)):
            try:
                widgets.set_active_scene(scene_name)
            except Exception:
                pass
        return ''

    def _undo_scene(self, undo_receipt: str) -> bool:
        if self.desktop is None or not undo_receipt:
            return False
        sw = getattr(self.desktop, 'switcher', None)
        if sw is None:
            return False
        try:
            import console_scenes
            live_wins = list(getattr(sw, 'live_windows', None) or ())
            console_scenes.handle(self.desktop, ['_plan', 'undo', undo_receipt], live_wins)
            return True
        except Exception:
            return False

    # --- MPRIS2 / `Listen` Audio Playback ---

    def _discover_mpris_players(self) -> list[dict]:
        mpris = self._mpris
        if mpris is not None and callable(getattr(mpris, 'discover_players', None)):
            try:
                return [p for p in mpris.discover_players() if p.get('can_control', True)]
            except Exception:
                return []
        if Gio is None or GLib is None:
            return []
        try:
            from media_keys import MprisController
            temp = MprisController(bus_getter=lambda: Gio.bus_get_sync(Gio.BusType.SESSION, None))
            return [p for p in temp.discover_players() if p.get('can_control', True)]
        except Exception:
            return []

    def _invoke_mpris_method(self, player: dict, method: str) -> bool:
        mpris = self._mpris
        if mpris is not None and callable(getattr(mpris, '_call', None)) and callable(getattr(mpris, '_bus', None)):
            try:
                bus = mpris._bus()
                if bus is None:
                    return False
                mpris._call(bus, player['owner'], MPRIS_PATH, MPRIS_PLAYER, method)
                return True
            except Exception:
                return False
        if Gio is None:
            return False
        try:
            bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
            bus.call_sync(
                player['owner'],
                MPRIS_PATH,
                MPRIS_PLAYER,
                method,
                None,
                None,
                Gio.DBusCallFlags.NONE,
                500,
                None,
            )
            return True
        except Exception:
            return False

    def _pick_player_for_focus(self, players: list[dict]) -> dict | None:
        if not players:
            return None
        listen_p = next(
            (
                p for p in players
                if p.get('bus_name') == MPRIS_LISTEN_BUS
                or 'listen' in str(p.get('identity') or '').casefold()
                or 'lumenlisten' in str(p.get('bus_name') or '').casefold()
            ),
            None,
        )
        if listen_p is not None:
            return listen_p
        mpris = self._mpris
        if mpris is not None and callable(getattr(mpris, 'choose', None)):
            chosen = mpris.choose(players)
            if chosen is not None:
                return chosen
        return players[0]

    def _apply_music_start(self, baseline: _BaselineSnapshot) -> None:
        self._cancel_music_retry()
        players = self._discover_mpris_players()
        if any(p.get('status') == 'Playing' for p in players):
            # Music is already playing before Focus started — keep it playing and
            # do not mark started_music=True unless an active Focus session already owned it.
            return
        target = self._pick_player_for_focus(players)
        if target is not None:
            if target.get('capabilities', {}).get('CanPlay', True) and self._invoke_mpris_method(target, 'Play'):
                baseline.started_music = True
                baseline.started_music_bus = str(target.get('bus_name') or '')
                baseline.started_music_owner = str(target.get('owner') or '')
                return
        # No active MPRIS2 player yet: launch Listen if desktop is available and start once registered.
        if self.desktop is not None and callable(getattr(self.desktop, 'open', None)):
            try:
                self.desktop.open('Listen')
                baseline.started_music = True
                baseline.started_music_bus = MPRIS_LISTEN_BUS
                self._schedule_music_play_retry()
            except Exception:
                pass

    def _schedule_music_play_retry(self) -> None:
        self._cancel_music_retry()
        if GLib is None:
            return
        self._music_retry_attempts = 0
        self._music_retry_timer = GLib.timeout_add(250, self._on_music_retry_tick)

    def _on_music_retry_tick(self) -> bool:
        if not self._active or self._stopped or self._paused or self._baseline is None:
            self._music_retry_timer = 0
            return False
        self._music_retry_attempts += 1
        players = self._discover_mpris_players()
        if any(p.get('status') == 'Playing' for p in players):
            self._music_retry_timer = 0
            return False
        target = self._pick_player_for_focus(players)
        if target is not None and self._invoke_mpris_method(target, 'Play'):
            self._baseline.started_music_bus = str(target.get('bus_name') or MPRIS_LISTEN_BUS)
            self._baseline.started_music_owner = str(target.get('owner') or '')
            self._music_retry_timer = 0
            return False
        if self._music_retry_attempts >= 20:
            self._music_retry_timer = 0
            return False
        return True

    def _cancel_music_retry(self) -> None:
        if self._music_retry_timer and GLib is not None:
            try:
                GLib.source_remove(self._music_retry_timer)
            except Exception:
                pass
        self._music_retry_timer = 0
        self._music_retry_attempts = 0

    def _pause_focus_started_music(self, baseline: _BaselineSnapshot) -> bool:
        players = self._discover_mpris_players()
        playing = [p for p in players if p.get('status') == 'Playing']
        if not playing:
            return False
        target = None
        if baseline.started_music_owner:
            target = next((p for p in playing if p.get('owner') == baseline.started_music_owner), None)
        if target is None and baseline.started_music_bus:
            target = next((p for p in playing if p.get('bus_name') == baseline.started_music_bus), None)
        if target is None:
            target = self._pick_player_for_focus(playing)
        if target is None:
            return False
        if not target.get('capabilities', {}).get('CanPause', True):
            return False
        return self._invoke_mpris_method(target, 'Pause')

    # --- Live Activities & Completion Notification ---

    def _publish_activity(self, *, force: bool = False) -> None:
        if not self._active:
            return
        locked = self.is_locked()
        rem_sec = self._remaining_seconds_now()
        total_sec = max(1, int(round(self._total_seconds)))
        completed_sec = max(0, min(total_sec, int(round(total_sec - rem_sec))))
        label = self._format_label(rem_sec, locked=locked)
        if locked:
            status_text = 'Paused while locked'
        elif self._paused:
            status_text = 'Paused'
        else:
            parts = []
            if self._quiet:
                parts.append('Quiet on')
            if self._scene_name:
                parts.append(self._scene_name)
            status_text = ' \u00b7 '.join(parts) if parts else 'Focus session'

        # Coalesce updates to avoid redundant socket/UI churn within the same second/percent.
        pct_bucket = int(round((completed_sec / float(total_sec)) * 100.0))
        sig = (label, status_text, pct_bucket, locked, self._paused)
        if not force and sig == self._last_published_signature:
            return
        prev_label = self._last_published_signature[0] if self._last_published_signature else None
        self._last_published_signature = sig

        act = self._activities
        if act is not None:
            act.set_local(
                FOCUS_ACTIVITY_ID,
                **self.APP_META,
                label=label,
                status=status_text,
                completed=completed_sec,
                total=total_sec,
                can_stop=True,
                stopping=False,
                command=self._on_activity_command,
            )
        elif self._socket_peer is not None:
            self._socket_peer.upsert(
                label=label,
                status=status_text,
                completed=completed_sec,
                total=total_sec,
                can_stop=True,
            )

        if not force and prev_label is not None and prev_label != label:
            self._notify_listeners()

    def _withdraw_activity(self) -> None:
        act = self._activities
        if act is not None and callable(getattr(act, 'drop_local', None)):
            act.drop_local(FOCUS_ACTIVITY_ID)
        if self._socket_peer is not None:
            self._socket_peer.finish()

    def _on_activity_command(self, name: str, _item=None) -> bool:
        if name == 'stop':
            self.stop()
            return True
        if name == 'show':
            return self._show_focus_controls()
        return False

    def _show_focus_controls(self) -> bool:
        if self.desktop is None or self.is_locked():
            return False
        popover = getattr(self.desktop, 'clock_popover', None)
        if popover is None:
            return False
        layers = getattr(self.desktop, 'layers', None)
        if layers is not None and getattr(layers, 'sizes', None):
            output = next(iter(layers.sizes), '')
            if output:
                width = layers.sizes[output][0]
                popover.toggle_native(layers, output, max(0, width - 120))
                return True
        views = getattr(self.desktop, 'views', None) or {}
        monitor = next(iter(views), None)
        if monitor is not None:
            view = views[monitor]
            popover.toggle(monitor, getattr(view, 'clock', None))
            return True
        return False

    def _post_completion_notification(self, completed_title: str, duration_minutes: int, missed: int = 0) -> None:
        notif = self._notifications
        body = (
            f'{completed_title} ({duration_minutes}m) finished.'
            if completed_title
            else f'{duration_minutes}-minute Focus session finished.'
        )
        if missed:
            body += f' {missed} notifications arrived while you were focused.'
        if notif is not None:
            if callable(getattr(notif, 'shell_notice', None)):
                try:
                    notif.shell_notice(
                        FOCUS_NOTICE_KEY,
                        source=FOCUS_NOTICE_SOURCE,
                        level='new',
                        summary='Focus session complete',
                        body=body,
                        action='Open Calendar',
                        opens=lambda: self.desktop and self.desktop.open('Calendar'),
                    )
                    return
                except Exception:
                    pass
            if callable(getattr(notif, 'notify', None)):
                try:
                    notif.notify(
                        None,
                        'Focus',
                        0,
                        'org.lumenstep.calendar',
                        'Focus session complete',
                        body,
                        [],
                        {'desktop-entry': 'org.lumenstep.calendar'},
                        5000,
                    )
                    return
                except Exception:
                    pass

    def _ensure_tick_timer(self) -> None:
        if self._tick_timer or GLib is None:
            return
        self._tick_timer = GLib.timeout_add_seconds(1, self._on_glib_tick)

    def _cancel_tick_timer(self) -> None:
        if self._tick_timer and GLib is not None:
            try:
                GLib.source_remove(self._tick_timer)
            except Exception:
                pass
        self._tick_timer = 0
