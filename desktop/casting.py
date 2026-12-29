# SPDX-License-Identifier: GPL-2.0-or-later
"""CastingService: unified Google Cast, AirPlay 2 & Miracast coordinator for LumenStep."""
from __future__ import annotations

from concurrent.futures import ThreadPoolExecutor
import json
import math
import os
from pathlib import Path
import shutil
import socket
import struct
import subprocess
import tempfile
import threading
import time
from typing import Callable

try:
    import cairo
except ImportError:  # pragma: no cover
    cairo = None

try:
    from gi.repository import GLib
except (ImportError, ValueError):  # pragma: no cover
    GLib = None

import airplay_mirroring
import cast_streaming
import casting_media
import casting_protocols

SOURCE_MODES = ('screen', 'window', 'audio')
SOURCE_LABELS = ('Screen', 'Window', 'Audio')
QUALITY_ORDER = ('1080p60', '1080p30', '720p30')
QUALITY_LABELS = ('1080p · 60 fps', '1080p · 30 fps', '720p · 30 fps')
CAST_ACTIVITY_ID = 'cast:active'
CAST_LEASE_ID = 'casting:screen'
CAST_APP = dict(
    app_key='org.lumenstep.settings.desktop',
    app_id='org.lumenstep.casting',
    app_name='Casting',
    icon_key='LumenSettings',
)


def casting_runtime_dir() -> Path:
    explicit = os.getenv('LUMEN_CAST_DIR', '').strip()
    if explicit:
        return Path(explicit)
    base = os.getenv('LUMEN_RUN') or os.getenv('XDG_RUNTIME_DIR') or '/tmp'
    return Path(base) / 'lumenstep-casting'


def casting_config_path() -> Path:
    xdg = os.getenv('XDG_CONFIG_HOME', '').strip()
    base = Path(xdg) if xdg.startswith('/') else Path.home() / '.config'
    return base / 'lumenstep' / 'casting.json'


def casting_pairings_path() -> Path:
    xdg = os.getenv('XDG_STATE_HOME', '').strip()
    base = Path(xdg) if xdg.startswith('/') else Path.home() / '.local/state'
    return base / 'lumenstep' / 'casting-pairings.json'


def _write_private_json(path: Path, data: object) -> None:
    path.parent.mkdir(parents=True, mode=0o700, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(prefix=f'.{path.name}.', dir=str(path.parent))
    try:
        raw = (json.dumps(data, indent=2) + '\n').encode('utf-8')
        with os.fdopen(fd, 'wb') as fh:
            os.fchmod(fh.fileno(), 0o600)
            fh.write(raw)
        os.replace(tmp_name, path)
    except OSError:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass


def _read_json(path: Path, default):
    try:
        return json.loads(path.read_text(encoding='utf-8'))
    except (OSError, ValueError):
        return default


def cast_indicator_surface(state: str = 'idle', dark: bool = True):
    """Draw a crisp 2x Cairo top-panel Cast icon matching kit/LumenIcons.h LMIconCast."""
    if cairo is None:
        return None
    surf = cairo.ImageSurface(cairo.FORMAT_ARGB32, 40, 40)
    surf.set_device_scale(2, 2)
    ctx = cairo.Context(surf)
    ctx.set_line_width(1.6)
    ctx.set_line_cap(cairo.LINE_CAP_ROUND)
    ctx.set_line_join(cairo.LINE_JOIN_ROUND)
    if state in ('casting', 'connecting'):
        ctx.set_source_rgba(0.45, 0.87, 0.68, 1.0) if state == 'casting' else ctx.set_source_rgba(0.65, 0.78, 1.0, 1.0)
    else:
        val = 1.0 if dark else 0.14
        ctx.set_source_rgba(val, val, val, 0.94)

    # Rounded screen frame leaving bottom-left open for wireless emitter arcs.
    ctx.move_to(2.5, 6.2)
    ctx.line_to(2.5, 5.0)
    ctx.curve_to(2.5, 4.17, 3.17, 3.5, 4.0, 3.5)
    ctx.line_to(16.0, 3.5)
    ctx.curve_to(16.83, 3.5, 17.5, 4.17, 17.5, 5.0)
    ctx.line_to(17.5, 14.5)
    ctx.curve_to(17.5, 15.33, 16.83, 16.0, 16.0, 16.0)
    ctx.line_to(13.0, 16.0)
    ctx.stroke()

    if state == 'casting':
        ctx.save()
        ctx.set_source_rgba(0.45, 0.87, 0.68, 0.24)
        ctx.rectangle(4.5, 5.5, 11.0, 8.5)
        ctx.fill()
        ctx.restore()

    # Concentric quarter-circle arcs radiating up-right from bottom-left emitter.
    for radius in (7.4, 4.1):
        ctx.arc(3.0, 15.5, radius, -math.pi * 0.5, 0.0)
        ctx.stroke()
    ctx.arc(3.2, 15.2, 1.05, 0.0, 2.0 * math.pi)
    ctx.fill()
    return surf


class CastIndicator:
    """Indicator-compatible shell model for the panel Cast icon."""
    _is_cast_indicator = True

    def __init__(self, title: str, state: str = 'idle'):
        self.title = title
        self.state = state
        self.icon = 'tv-symbolic'
        self.surface = cast_indicator_surface(state, dark=True)
        self.pixbuf = None


class PairingStore:
    """What is kept of each AirPlay device that was paired with or gave way to
    its password, in a file only its owner reads: the identity it knows this
    computer by, and for one that asks for its password every time a digest of
    it. The password itself is kept nowhere."""

    def __init__(self, path: Path | None = None, *, isolated: bool = False):
        self.path = path or casting_pairings_path()
        self.isolated = isolated
        self._lock = threading.Lock()
        self._memory: dict[str, dict] = {}
        if not isolated:
            loaded = _read_json(self.path, {})
            if isinstance(loaded, dict):
                self._memory = {str(k): v for k, v in loaded.items() if isinstance(v, dict)}

    def get(self, target_id: str) -> dict | None:
        with self._lock:
            identity = {k: v for k, v in self._memory.get(target_id, {}).items() if k != 'digest'}
            return identity or None

    def digest(self, target_id: str) -> dict | None:
        with self._lock:
            digest = self._memory.get(target_id, {}).get('digest')
            return dict(digest) if isinstance(digest, dict) else None

    def learn(self, target_id: str, learned: dict) -> None:
        """Keep what airplay_mirroring.Password learned."""
        identity, digest = learned.get('identity'), learned.get('digest')
        if identity or digest:
            self.set(target_id, {**(identity or self.get(target_id) or {}), **({'digest': digest} if digest else {})})

    def set(self, target_id: str, creds: dict) -> None:
        with self._lock:
            self._memory[target_id] = dict(creds)
            if not self.isolated:
                _write_private_json(self.path, self._memory)

    def delete(self, target_id: str) -> None:
        with self._lock:
            self._memory.pop(target_id, None)
            if not self.isolated:
                _write_private_json(self.path, self._memory)

    def paired_ids(self) -> set[str]:
        with self._lock:
            return set(self._memory.keys())


def _peer_uid_matches(conn: socket.socket) -> bool:
    if not hasattr(socket, 'SO_PEERCRED'):
        return True
    try:
        creds = conn.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, struct.calcsize('3i'))
        _, uid, _ = struct.unpack('3i', creds)
        return uid == os.getuid()
    except OSError:
        return False


def _avahi_cached_targets() -> list[casting_protocols.CastTarget]:
    """Query Avahi daemon cache via avahi-browse when available (no extra Python bindings)."""
    if os.getenv('LUMEN_MDNS_PORT') or not shutil.which('avahi-browse'):
        return []
    targets: dict[str, casting_protocols.CastTarget] = {}
    for svc in ('_googlecast._tcp', '_airplay._tcp', '_raop._tcp', '_display._tcp'):
        try:
            raw = subprocess.check_output(
                ['avahi-browse', '-rpt', svc],
                text=True, stderr=subprocess.DEVNULL, timeout=1.5,
            )
        except (OSError, subprocess.SubprocessError):
            continue
        for line in raw.splitlines():
            if not line.startswith('=;'):
                continue
            parts = line.split(';')
            if len(parts) < 10:
                continue
            _, _, proto, name, stype, _, host_name, ip, port_s, txt_raw = parts[:10]
            if proto != 'IPv4' or not ip or not port_s.isdigit():
                continue
            port = int(port_s)
            txt: dict[str, str] = {}
            for tok in txt_raw.split('" "'):
                cleaned = tok.strip().strip('"')
                if '=' in cleaned:
                    k, v = cleaned.split('=', 1)
                    txt[k] = v
            target = casting_protocols.announced_target(stype, name, ip, port, txt)
            if target is not None:
                targets[target.id] = target
    return list(targets.values())


def _why(err: Exception, name: str) -> str:
    """What a person is told when something fails. Sentences written for them end
    in a full stop. Anything else is a program's own message and stays out of sight."""
    text = str(err)
    if isinstance(err, (RuntimeError, ValueError, OSError, airplay_mirroring.AirPlayMirroringError,
                        cast_streaming.CastStreamingError)) and text.endswith('.'):
        return text
    return f'{name} stopped answering. Check that it is on and on the same network, then try again.'


class _CastStopped(Exception):
    """This start goes no further: it was stopped, or it waits for a code to be typed."""


class _Pairing:
    """One attempt to pair with an AirPlay device, from asking it for a code
    until the code is typed here or somebody gives up. `params` are those of
    the cast that waits for it, or None for Pair on the device's own row."""

    def __init__(self, target: casting_protocols.CastTarget, params: dict | None = None):
        self.target = target
        self.params = params
        self.session = None                     # CodePairing | AirPlay2Session
        self.request: dict | None = None        # what is asked here, once the device shows its code


class CastingService:
    """Manages casting preferences, discovery, AirPlay pairing, active stream, privacy lease & IPC."""
    _is_casting_service = True

    def __init__(
        self,
        *,
        enabled: bool = False,
        desktop=None,
        runtime_dir: Path | None = None,
        on_change: Callable[[], None] | None = None,
        on_pairing: Callable[[dict | None], None] | None = None,
        on_open_settings: Callable[[], None] | None = None,
        start_socket: bool = True,
    ):
        self.enabled = bool(enabled or os.getenv('LUMEN_CAST_TEST') == '1')
        self.isolated = not self.enabled
        self.desktop = desktop
        self.runtime_dir = runtime_dir or casting_runtime_dir()
        self.socket_path = self.runtime_dir / 'control.sock'
        self.on_change = on_change
        self.on_pairing = on_pairing
        self.on_open_settings = on_open_settings
        self.config_path = casting_config_path()
        self.pairings = PairingStore(isolated=self.isolated or os.getenv('LUMEN_CAST_TEST') == '1')
        self._pool = ThreadPoolExecutor(max_workers=3, thread_name_prefix='cast')
        self._lock = threading.Lock()
        self._stopped = False

        # Preferences
        self.default_source = 'screen'
        self.include_audio = True
        self.mute_local = False
        self.quality = '1080p30'
        self.manual_targets: dict[str, casting_protocols.CastTarget] = {}
        if self.enabled and os.getenv('LUMEN_CAST_TEST') != '1':
            self._load_config()

        # Discovery & UI state
        self._targets: dict[str, casting_protocols.CastTarget] = dict(self.manual_targets)
        self.scanning = False
        self.page_active = False
        self.error = ''
        self.note = ''
        self.selected_output = ''
        self.selected_window: dict | None = None

        # Active session state
        self._session_obj = None  # GoogleCastSession | AirPlay2Session | MiracastSession
        self._media_server: casting_media.CastMediaServer | None = None
        self._pipeline: casting_media.ScreenCastPipeline | None = None
        self._mirroring: casting_media.MirroringProcess | casting_protocols.AirPlaySpeaker | None = None
        self._hls_dir: Path | None = None
        self._opening = None                    # a session still on its way to a device
        self._ending = ThreadPoolExecutor(max_workers=1, thread_name_prefix='cast-end')
        self._ended = None                      # what is left to end of the cast before
        self._controls = ThreadPoolExecutor(max_workers=1, thread_name_prefix='cast-control')
        self._change_told = False
        self._session_info: dict = {'state': 'idle'}
        self._muted_sink_restore: str | None = None
        self._pairing: _Pairing | None = None
        self._pair_seq = 0
        self._sock: socket.socket | None = None
        self._sock_thread: threading.Thread | None = None
        self.indicator = CastIndicator('Casting', 'idle') if self.enabled else None

        self._ensure_runtime_files()
        if start_socket and self.enabled:
            self._start_control_socket()

    def _load_config(self) -> None:
        raw = _read_json(self.config_path, {})
        if not isinstance(raw, dict):
            return
        if raw.get('defaultSource') in SOURCE_MODES:
            self.default_source = raw['defaultSource']
        if isinstance(raw.get('includeAudio'), bool):
            self.include_audio = raw['includeAudio']
        if isinstance(raw.get('muteLocal'), bool):
            self.mute_local = raw['muteLocal']
        if raw.get('quality') in QUALITY_ORDER:
            self.quality = raw['quality']
        for entry in raw.get('savedTargets') or ():
            if not isinstance(entry, dict) or not entry.get('id') or not entry.get('host'):
                continue
            tid = str(entry['id'])
            self.manual_targets[tid] = casting_protocols.CastTarget(
                id=tid,
                name=str(entry.get('name') or entry['host']),
                protocol=str(entry.get('protocol') or 'googlecast'),
                host=str(entry['host']),
                port=int(entry.get('port') or 8009),
                transport=str(entry.get('transport') or 'lan'),
                category=str(entry.get('category') or 'tv'),
                model=str(entry.get('model') or ''),
                supports_video=bool(entry.get('supportsVideo', True)),
                supports_audio=bool(entry.get('supportsAudio', True)),
                online=False,
                manual=bool(entry.get('manual', True)),
            )

    def _save_config(self) -> None:
        if self.isolated or os.getenv('LUMEN_CAST_TEST') == '1':
            return
        # What a device announced is kept as it was, not as it is shown.
        saved = [dict(t.to_dict(), model=t.model) for t in self.manual_targets.values()]
        _write_private_json(self.config_path, {
            'defaultSource': self.default_source,
            'includeAudio': self.include_audio,
            'muteLocal': self.mute_local,
            'quality': self.quality,
            'savedTargets': saved,
        })

    def _ensure_runtime_files(self) -> None:
        try:
            self.runtime_dir.mkdir(parents=True, mode=0o700, exist_ok=True)
            os.chmod(self.runtime_dir, 0o700)
        except OSError:
            return
        self._publish_runtime_files()

    def _publish_runtime_files(self) -> None:
        active_id = self._session_info.get('targetId') if self._session_info.get('state') in (
            'connecting', 'pairing', 'casting'
        ) else ''
        paired = self.pairings.paired_ids()
        with self._lock:
            items = []
            for t in sorted(self._targets.values(), key=lambda d: (not d.online, d.name.casefold())):
                t.paired = t.id in paired
                items.append(t.to_dict(active=(t.id == active_id)))
            session_copy = dict(self._session_info)
        _write_private_json(self.runtime_dir / 'targets.json', items)
        _write_private_json(self.runtime_dir / 'session.json', session_copy)
        self._sync_indicator()

    def _sync_indicator(self) -> None:
        if not self.enabled:
            self.indicator = None
            return
        st = self._session_info.get('state', 'idle')
        if st == 'casting':
            title = f"Casting to {self._session_info.get('targetName') or 'Device'}"
            self.indicator = CastIndicator(title, 'casting')
        elif st in ('connecting', 'pairing'):
            title = f"Connecting to {self._session_info.get('targetName') or 'Device'}…"
            self.indicator = CastIndicator(title, 'connecting')
        else:
            self.indicator = CastIndicator('Cast to Device', 'idle')

    @staticmethod
    def _on_desktop(change: Callable[[], None]) -> None:
        """The panel and Activities belong to the thread that draws them."""
        if GLib is None or threading.current_thread() is threading.main_thread():
            change()
        else:
            GLib.idle_add(lambda: (change(), False)[1])

    def _emit_change(self) -> None:
        self._publish_runtime_files()
        self._on_desktop(self._sync_activities)
        if self.on_change:
            if GLib is None:
                self.on_change()
            elif not self._change_told:         # a device can report faster than the desktop draws
                self._change_told = True
                GLib.idle_add(self._call_on_change)

    def _call_on_change(self) -> bool:
        self._change_told = False
        if not self._stopped and self.on_change:
            self.on_change()
        return False

    def _sync_privacy_lease(self, active: bool) -> None:
        desktop = self.desktop
        priv = getattr(desktop, 'privacy', None) if desktop is not None else None
        if priv is None or not hasattr(priv, 'acquire_lease'):
            return
        if active:
            priv.acquire_lease(
                CAST_LEASE_ID,
                capability='screen',
                app_id='org.lumenstep.casting',
                app_name='Screen Cast',
                controllable=True,
                stop_kind='casting',
                stop_target='active',
            )
        else:
            priv.release_lease(CAST_LEASE_ID)

    def _sync_activities(self) -> None:
        desktop = self.desktop
        act = getattr(desktop, 'activities', None) if desktop is not None else None
        if act is None or not hasattr(act, 'set_local'):
            return
        st = self._session_info.get('state', 'idle')
        if st in ('connecting', 'pairing', 'casting'):
            target_name = self._session_info.get('targetName') or 'TV'
            if st == 'casting':
                label = self._session_info.get('mediaTitle') or f"{self._session_info.get('sourceMode', 'screen').title()} Cast"
                status = f'Casting to {target_name}'
            else:   # nothing is shown on it yet: say what it waits for
                label = f'Pairing with {target_name}' if st == 'pairing' else f'Connecting to {target_name}'
                status = self._session_info.get('status') or 'Connecting…'
            if self._session_info.get('paused'):
                status = f'Paused on {target_name}'
            act.set_local(
                CAST_ACTIVITY_ID,
                **CAST_APP,
                label=label,
                status=status,
                can_stop=True,
                command=lambda name, _item: self._activity_command(name),
            )
        else:
            act.drop_local(CAST_ACTIVITY_ID)

    def _activity_command(self, name: str) -> bool:
        if name == 'stop':
            self.stop()
            return True
        if name == 'show' and self.on_open_settings:
            self.on_open_settings()
            return True
        return False

    # --- Preferences & Discovery ---

    def set_page_active(self, active: bool) -> None:
        self.page_active = bool(active)
        if active and self.enabled:
            self.scan()

    def set_preference(self, key: str, value) -> bool:
        if key == 'defaultSource' and value in SOURCE_MODES:
            self.default_source = value
        elif key == 'includeAudio' and isinstance(value, (bool, int)):
            self.include_audio = bool(value)
        elif key == 'muteLocal' and isinstance(value, (bool, int)):
            self.mute_local = bool(value)
        elif key == 'quality' and value in QUALITY_ORDER:
            self.quality = value
        else:
            return False
        self._save_config()
        self._emit_change()
        return True

    def register_targets(self, targets: list[casting_protocols.CastTarget], *, replace_discovered: bool = False) -> None:
        with self._lock:
            if replace_discovered:
                kept = {tid: t for tid, t in self._targets.items() if t.manual}
                for t in kept.values():
                    t.online = False
                self._targets = kept
            for t in targets:
                if t.id in self._targets:
                    old = self._targets[t.id]
                    t.manual = t.manual or old.manual
                    if not t.speaker_txt and old.speaker_txt:       # its other announcement was not heard this time
                        t.speaker_port, t.speaker_txt = old.speaker_port, old.speaker_txt
                t.online = True
                self._targets[t.id] = t
            self._targets = casting_protocols.without_twins(self._targets)
        self._emit_change()

    def scan(self, *, timeout: float = 1.2) -> None:
        if not self.enabled or self.scanning:
            return
        self.scanning = True
        self.error = ''
        self._emit_change()

        def worker():
            found: dict[str, casting_protocols.CastTarget] = {}
            try:
                for t in _avahi_cached_targets():
                    found[t.id] = t
                for t in casting_protocols.query_mdns_services(timeout=timeout):
                    found[t.id] = t
                for t in casting_protocols.discover_wifi_p2p_sinks(start_find=True):
                    found[t.id] = t
            except Exception:
                self.error = 'The search for screens stopped early. Try again.'
            finally:
                self.scanning = False
                self.register_targets(list(found.values()), replace_discovered=False)

        self._pool.submit(worker)

    def add_address(self, raw_address: str) -> None:
        if not self.enabled:
            self.error = 'Casting is off in the preview.'
            self._emit_change()
            return
        try:
            casting_protocols.validate_cast_address(raw_address)
        except ValueError as err:
            self.error = str(err)
            self._emit_change()
            return
        self.error = ''
        self.note = f'Checking {raw_address.strip()}…'
        self._emit_change()

        def worker():
            try:
                target = casting_protocols.probe_address(raw_address)
                if target is None:
                    self.error = 'No TV or speaker answered at that address. Check that it is on, then try again.'
                    self.note = ''
                    self._emit_change()
                    return
                with self._lock:
                    target.manual = True
                    self.manual_targets[target.id] = target
                self.register_targets([target])
                self._save_config()
                self.note = f'Added {target.name} ({casting_protocols.PROTOCOL_LABELS.get(target.protocol, target.protocol)}).'
                self.error = ''
                self._emit_change()
            except Exception as err:
                self.error = _why(err, raw_address.strip())
                self.note = ''
                self._emit_change()

        self._pool.submit(worker)

    def forget_target(self, target_id: str) -> bool:
        with self._lock:
            target = self._targets.pop(target_id, None)
            self.manual_targets.pop(target_id, None)
        self.pairings.delete(target_id)
        pairing = self._pairing
        if pairing is not None and pairing.target.id == target_id:
            self.cancel_pairing()
        if self._session_info.get('targetId') == target_id:
            self.stop()
        if target is not None:
            self._save_config()
            self.note = f'Removed {target.name}.'
            self._emit_change()
            return True
        return False

    # --- Local Speaker Mute Helper ---

    def _apply_local_mute(self) -> None:
        if not self.mute_local or not shutil.which('pactl') or os.getenv('LUMEN_CAST_TEST') == '1':
            return
        try:
            default_sink = subprocess.check_output(
                ['pactl', 'get-default-sink'], text=True, stderr=subprocess.DEVNULL, timeout=1.5
            ).strip()
            muted_now = subprocess.check_output(
                ['pactl', 'get-sink-mute', default_sink], text=True, stderr=subprocess.DEVNULL, timeout=1.5
            ).strip().lower()
            if default_sink and 'no' in muted_now:
                subprocess.run(
                    ['pactl', 'set-sink-mute', default_sink, '1'],
                    stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=1.5,
                )
                self._muted_sink_restore = default_sink
        except (OSError, subprocess.SubprocessError):
            pass

    def _restore_local_mute(self) -> None:
        sink = self._muted_sink_restore
        self._muted_sink_restore = None
        if not sink or not shutil.which('pactl'):
            return
        try:
            subprocess.run(
                ['pactl', 'set-sink-mute', sink, '0'],
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=1.5,
            )
        except (OSError, subprocess.SubprocessError):
            pass

    # --- Starting & Stopping Cast Sessions ---

    def _find_target(self, target_id: str) -> casting_protocols.CastTarget | None:
        with self._lock:
            return self._targets.get(target_id)

    def start_screen_cast(
        self,
        target_id: str,
        *,
        source_mode: str | None = None,
        output_name: str = '',
        region: tuple[int, int, int, int] | None = None,
        window_title: str = '',
        include_audio: bool | None = None,
        test_pattern: bool = False,
    ) -> bool:
        if not self.enabled:
            self.error = 'Casting is off in the preview.'
            self._emit_change()
            return False
        target = self._find_target(target_id)
        if target is None:
            self.error = 'That TV or speaker is no longer on the network. Check that it is on, then try again.'
            self._emit_change()
            return False
        mode = source_mode if source_mode in SOURCE_MODES else self.default_source
        want_audio = self.include_audio if include_audio is None else bool(include_audio)
        shows_nothing = not target.supports_video and mode != 'audio'
        if shows_nothing:
            mode, want_audio, window_title = 'audio', True, ''
        self.cancel_pairing()
        self.stop(quiet=True)
        params = dict(
            kind='screen',
            target_id=target_id,
            source_mode=mode,
            output_name=output_name or self.selected_output,
            region=region,
            window_title=window_title,
            include_audio=want_audio,
            test_pattern=test_pattern,
        )
        self._session_info = {
            'state': 'connecting',
            'status': 'Connecting…',
            'targetId': target.id,
            'targetName': target.name,
            'protocol': target.protocol,
            'protocolLabel': casting_protocols.PROTOCOL_LABELS.get(target.protocol, target.protocol),
            'sourceMode': mode,
            'mediaTitle': window_title or f"{mode.title()} Cast",
            'paused': False,
            'volume': 100,
            'muted': False,
            'position': 0.0,
        }
        self.error = ''
        self.note = ''
        if shows_nothing:
            self._say(target, f'{target.name} plays sound only, so it gets what plays on this computer.')
        params['attempt'] = self._session_info
        self._emit_change()
        self._pool.submit(self._run_start, target, params)
        return True

    def start_media_cast(
        self,
        target_id: str,
        source: str,
        *,
        content_type: str = '',
        title: str = '',
        subtitle: str = '',
        is_live: bool = False,
        start_seconds: float = 0.0,
    ) -> bool:
        if not self.enabled:
            self.error = 'Casting is off in the preview.'
            self._emit_change()
            return False
        target = self._find_target(target_id)
        if target is None:
            self.error = 'That TV or speaker is no longer on the network. Check that it is on, then try again.'
            self._emit_change()
            return False
        self.cancel_pairing()
        self.stop(quiet=True)
        ctype = content_type or casting_media.guess_content_type(source, 'video/mp4')
        media_title = title or (Path(source).name if not source.startswith(('http://', 'https://')) else 'Stream')
        params = dict(
            kind='media',
            target_id=target_id,
            source=source,
            content_type=ctype,
            title=media_title,
            subtitle=subtitle,
            is_live=bool(is_live),
            start_seconds=float(start_seconds or 0.0),
        )
        self._session_info = {
            'state': 'connecting',
            'status': 'Connecting…',
            'targetId': target.id,
            'targetName': target.name,
            'protocol': target.protocol,
            'protocolLabel': casting_protocols.PROTOCOL_LABELS.get(target.protocol, target.protocol),
            'sourceMode': 'media',
            'mediaTitle': media_title,
            'subtitle': subtitle,
            'isLive': bool(is_live),
            'paused': False,
            'volume': 100,
            'muted': False,
            'position': float(start_seconds or 0.0),
        }
        self.error = ''
        params['attempt'] = self._session_info
        self._emit_change()
        self._pool.submit(self._run_start, target, params)
        return True

    @property
    def error(self) -> str:
        return self._error

    @error.setter
    def error(self, words: str) -> None:
        self._error, self.error_target = words, ''

    @property
    def note(self) -> str:
        return self._note

    @note.setter
    def note(self, words: str) -> None:
        self._note, self.note_target = words, ''

    def _say(self, target: casting_protocols.CastTarget, words: str) -> None:
        """What is going on with one device is said where that device is."""
        self.note = words
        self.note_target = target.id

    def _fail(self, target: casting_protocols.CastTarget, err: Exception) -> None:
        """Something asked of one device failed, so it is said where that device is."""
        self.error = _why(err, target.name)
        self.error_target = target.id

    def _started_still(self, params: dict) -> None:
        """Raises when the cast these are for was stopped, or another one took its place."""
        if self._session_info is not params['attempt']:
            raise _CastStopped()

    def _keep(self, params: dict, attr: str, part, end: Callable[[], None]) -> None:
        """Hold a part of the cast these are for, where stop() finds it. When that
        cast is over, the part ends at once, and a newer cast keeps its own."""
        with self._lock:
            current = self._session_info is params['attempt']
            if current:
                setattr(self, attr, part)
        if not current:
            end()
            raise _CastStopped()

    def _run_start(self, target: casting_protocols.CastTarget, params: dict, existing_session=None) -> None:
        open_cast = self._open_screen if params['kind'] == 'screen' else self._open_media
        try:
            if self._ended is not None:
                self._ended.result()            # its goodbye would end this one, on the same device
            if existing_session is not None:
                self._keep(params, '_opening', existing_session, existing_session.stop)
            sess = open_cast(target, params, existing_session)
            self._keep(params, '_session_obj', sess, sess.stop if sess is not None else lambda: None)
            self._opening = None
            if getattr(sess, 'gone', False) is True:
                raise ConnectionError('The receiver left while the cast started')
            self._accepted(target)
            identity = getattr(sess, 'identity', '')
            if isinstance(identity, str) and identity and self.pairings.get(target.id) is None:
                self.pairings.set(target.id, {'castIdentity': identity})    # what it must prove next time
            params['attempt'].update(state='casting', status='Casting')
            if params['kind'] == 'screen':
                if params['source_mode'] in ('screen', 'window'):
                    self._on_desktop(lambda: self._sync_privacy_lease(self._session_info is params['attempt']))
                if params['include_audio']:
                    self._apply_local_mute()
                    if self._session_info is not params['attempt']:
                        self._restore_local_mute()      # stopped meanwhile
            self._emit_change()
            if getattr(sess, 'ended', False):
                self._on_session_event({'event': 'closed'}, session=sess)      # before anyone was listening
        except _CastStopped:
            pass
        except Exception as err:
            if isinstance(err, airplay_mirroring.NotAccepted):
                err = self._not_accepted(target)
            self.stop(quiet=True, attempt=params['attempt'], why=_why(err, target.name))

    def _open_airplay(self, target: casting_protocols.CastTarget, params: dict) -> casting_protocols.AirPlay2Session:
        """A session that plays videos and photos. The first time, the device
        shows its code, and the cast goes on once that is typed."""
        password = airplay_mirroring.Password(params.get('password', ''), self.pairings.digest(target.id))
        sess = casting_protocols.AirPlay2Session(
            target,
            password=password,
            pairing_creds=self.pairings.get(target.id),
            on_save_pairing=lambda creds: self.pairings.set(target.id, creds),
            on_waiting=lambda: self._say_accept(target),
        )
        sess.on_event = lambda ev: self._on_session_event(ev, session=sess)
        self._keep(params, '_opening', sess, sess.stop)
        try:
            sess.connect(timeout=8.0)
        except casting_protocols.PairingRequiredError:
            self._opening = None            # from here on, canceling the code ends it
        except casting_protocols.PasswordRequiredError:
            self._opening = None
            sess.stop()
            self._ask_for_password(target, params)
        else:
            self._started_still(params)
            return sess
        finally:
            self.pairings.learn(target.id, password.learned())      # it was right, whatever came after
        self._ask_for_code(self._new_pairing(target, params), sess)
        raise _CastStopped()

    def _open_screen(self, target: casting_protocols.CastTarget, params: dict, sess=None):
        if isinstance(sess, airplay_mirroring.CodePairing):
            sess = None                         # its work is the identity now kept for this television
        mode = params['source_mode']
        if target.protocol == 'miracast':
            sess = casting_protocols.MiracastSession(
                target,
                quality=self.quality,
                source_mode=mode,
                output_name=params['output_name'],
                region=params['region'],
                include_audio=params['include_audio'],
                test_pattern=params['test_pattern'],
            )
            sess.on_event = lambda ev, _s=sess: self._on_session_event(ev, session=_s)
            self._keep(params, '_opening', sess, sess.stop)
            sess.connect(timeout=10.0)
            return sess
        if target.protocol == 'googlecast':
            if mode in ('screen', 'window') and not params['test_pattern']:
                sess = self._start_mirroring(target, params)
                if sess is not None:
                    return sess
            return self._start_live_media(target, params)
        if target.protocol != 'airplay2':
            raise RuntimeError(f'Unsupported protocol: {target.protocol}')
        if mode == 'audio' and casting_protocols.plays_sound_alone(target):
            speaker = self._open_speaker(target, params)
            if speaker is not None:
                return speaker
        if sess is None and mode in ('screen', 'window') and not params['test_pattern']:
            mirroring = self._start_airplay_mirroring(target, params)
            if mirroring is not None:
                if params['include_audio'] and not mirroring.sound:
                    # This receiver takes the picture alone.
                    params['include_audio'] = False
                    self.note = self._sound_stays(target)
                return None                     # self._mirroring is what stops it
        if sess is None:
            sess = self._open_airplay(target, params)
        local_ip = casting_media.route_local_ip(target.host)
        srv = casting_media.CastMediaServer(local_ip=local_ip, allowed_peer_ip=target.host)
        self._keep(params, '_media_server', srv, srv.close)
        hls_dir = self.runtime_dir / f'hls-{int(time.time() * 1000)}'
        hls_dir.mkdir(parents=True, mode=0o700, exist_ok=True)
        self._keep(params, '_hls_dir', hls_dir, lambda: shutil.rmtree(hls_dir, ignore_errors=True))
        pipe = casting_media.ScreenCastPipeline(
            source_mode=mode,
            output_name=params['output_name'],
            region=params['region'],
            quality=self.quality,
            include_audio=params['include_audio'],
            target_format='hls',
            hls_dir=hls_dir,
            test_pattern=params['test_pattern'],
        )
        self._keep(params, '_pipeline', pipe, pipe.stop)
        pipe.start(stdout_pipe=False)
        if self._pipeline is not pipe:
            pipe.stop()                     # stopped before it had begun
            raise _CastStopped()
        if not pipe.wait_for_hls(timeout=8.0):
            raise RuntimeError('Screen capture did not start.')
        url = srv.register_hls_dir(hls_dir, 'live.m3u8')
        sess.load_media(url, 'application/vnd.apple.mpegurl')
        return sess

    def _google_cast(self, target: casting_protocols.CastTarget, params: dict) -> casting_protocols.GoogleCastSession:
        """A session with a Google Cast device. One that proved who it was the
        first time a cast to it worked must prove it again before anything is sent."""
        kept = self.pairings.get(target.id) or {}
        sess = casting_protocols.GoogleCastSession(target, identity=str(kept.get('castIdentity') or ''))
        sess.on_event = lambda ev, _s=sess: self._on_session_event(ev, session=_s)
        self._keep(params, '_opening', sess, sess.stop)
        return sess

    def _start_mirroring(self, target: casting_protocols.CastTarget, params: dict) -> casting_protocols.GoogleCastSession | None:
        """Mirror the screen the way Chrome and Android do: the TV's mirroring
        app takes frames over UDP and shows each a fixed moment after it was
        captured (cast_streaming.py). None when this TV has no such app or
        takes no H.264 there, so the caller can play the screen as a video."""
        mode = params['source_mode']
        video = casting_media.QUALITY_PRESETS[self.quality]
        command = casting_media.screencast_command(video, source_mode=mode, output_name=params['output_name'],
                                     region=params['region'])
        if command is None:
            raise RuntimeError('Part of casting is missing on this computer. Install LumenStep’s updates, then try again.')
        found = casting_media.probe_screencast(command)
        if found is None:
            raise RuntimeError('That screen or window could not be read. Choose it again.')
        streams = cast_streaming.new_stream_offers(
            width=found[0], height=found[1], fps=video[2], bitrate=video[3],
            audio=bool(params['include_audio']) and casting_media.pulse_monitor_available(),
        )
        sess = self._google_cast(target, params)
        try:
            sess.connect(timeout=8.0, app_id=cast_streaming.MIRRORING_APP_ID)
            port = sess.offer_mirroring(streams)
        except (casting_protocols.CastAppUnavailableError, cast_streaming.CastStreamingError):
            sess.stop()
            self._started_still(params)
            self.note = f'{target.name} does not mirror a screen directly. It plays this one as a video, a few seconds behind.'
            return None
        except BaseException:
            sess.stop()
            raise
        proc = casting_media.MirroringProcess({
            'host': target.host,
            'port': port,
            'streams': [stream.to_config() for stream in streams],
            'videoCommand': command,
            'audio': any(stream.kind == 'audio' and stream.receiver_ssrc for stream in streams),
        }, on_event=lambda ev: self._on_mirroring_event(ev, proc))
        self._keep(params, '_mirroring', proc, proc.stop)
        if not proc.wait_until_playing(10.0):
            failure = proc.error or 'The TV did not start showing the screen.'
            stopped = self._mirroring is not proc        # by the user, or by the error it reported
            if not stopped:
                self._mirroring = None
            proc.stop()
            sess.stop()
            if stopped:
                raise _CastStopped()
            raise RuntimeError(failure)
        return sess

    def _open_speaker(self, target: casting_protocols.CastTarget, params: dict, source: str = '') -> casting_protocols.AirPlaySpeaker | None:
        """Play this computer's sound, or a file, on an AirPlay device as on a
        speaker. None for one that takes no sound that way and can play a video
        without a picture instead."""
        speaker = casting_protocols.AirPlaySpeaker(
            target,
            source=source,
            start_seconds=params.get('start_seconds', 0.0),
            identity=self.pairings.get(target.id),
            password=params.get('password', ''),
            digest=self.pairings.digest(target.id),
            on_known=lambda learned: self.pairings.learn(target.id, learned),
            on_event=lambda ev: self._on_session_event(ev, session=speaker),
            on_waiting=lambda: self._say_accept(target),
        )
        self._keep(params, '_opening', speaker, speaker.stop)     # what stops it while it starts
        try:
            speaker.connect()
        except casting_protocols.PairingRequiredError:
            self._opening = None                # it has ended, and canceling the code ends the cast
            self._started_still(params)
            try:
                self._ask_for_code(self._new_pairing(target, params), self._code_pairing(target))
            except airplay_mirroring.CodeNotShown as err:
                if self.pairings.get(target.id):        # it may be another that goes by its name
                    raise RuntimeError(casting_protocols.forgotten_reason(target)) from None
                raise RuntimeError(casting_protocols.no_code_reason(target, err.status)) from None
            raise _CastStopped() from None
        except casting_protocols.PasswordRequiredError:
            self._opening = None
            self._ask_for_password(target, params)
        except casting_protocols.SoundUnavailableError:
            self._opening = None
            self._started_still(params)
            if not target.supports_video:
                raise
            return None
        params['attempt'].update(speaker.volume)
        return speaker

    # --- Pairing with an AirPlay device ---

    def _code_pairing(self, target: casting_protocols.CastTarget) -> airplay_mirroring.CodePairing:
        return airplay_mirroring.CodePairing(
            target.host, target.port, name=target.name,
            on_save_pairing=lambda creds: self.pairings.set(target.id, creds))

    def _new_pairing(self, target: casting_protocols.CastTarget, params: dict | None = None) -> _Pairing:
        pairing = _Pairing(target, params)
        self.cancel_pairing()
        with self._lock:
            self._pairing = pairing
        if params is not None and self._session_info is not params['attempt']:
            self._drop_pairing(pairing)         # its cast was stopped before there was anything to cancel
        return pairing

    def _drop_pairing(self, pairing: _Pairing) -> bool:
        """Whether this was still the attempt going on. Afterwards none is."""
        with self._lock:
            current = self._pairing is pairing
            if current:
                self._pairing = None
        return current

    def cancel_pairing(self) -> None:
        """Give up on pairing, whether the device has yet to answer or the code to be typed."""
        with self._lock:
            pairing, self._pairing = self._pairing, None
        if pairing is None:
            return
        self.note = ''
        if pairing.session is not None:
            pairing.session.stop()
        if pairing.request is not None:
            self._tell_pairing(None)
        self._emit_change()

    def _tell_pairing(self, req: dict | None) -> None:
        if self.on_pairing:
            if GLib is not None:
                GLib.idle_add(self._call_on_pairing, dict(req) if req else None)
            else:
                self.on_pairing(dict(req) if req else None)

    def _ask_for_code(self, pairing: _Pairing, sess) -> None:
        """Have the device show its code, then ask for it here. A Mac asks the
        person at it first, so this waits for them, and says so. Raises
        _CastStopped when somebody gave up meanwhile."""
        target, params = pairing.target, pairing.params
        pairing.session = sess
        hint = f'If {target.name} asks whether to allow this computer, accept it there. Its code comes next.'
        with self._lock:
            current = self._pairing is pairing
            if current and params is not None:
                params['attempt'].update(state='pairing', status='Pairing…', hint=hint)
        if not current:
            sess.stop()
            raise _CastStopped()
        self._say(target, hint)
        self._emit_change()
        try:
            sess.begin_pin_pairing()
        except Exception:
            sess.stop()
            if not self._drop_pairing(pairing):
                raise _CastStopped() from None
            self.note = ''
            if params is not None:
                params['attempt'].update(state='connecting', status='Connecting…', hint='')
            raise
        self._ask_here(pairing, 'pin', 'Waiting for its code')

    def _ask_for_password(self, target: casting_protocols.CastTarget, params: dict) -> None:
        """The cast ends here and starts again once the device's password is
        typed. Always raises _CastStopped."""
        self._ask_here(self._new_pairing(target, params), 'password', 'Waiting for its password',
                       wrong=bool(params.pop('password', '')))
        raise _CastStopped()

    def _ask_here(self, pairing: _Pairing, kind: str, status: str, **more) -> None:
        with self._lock:
            current = self._pairing is pairing
            if current:
                self._pair_seq += 1
                pairing.request = {'id': self._pair_seq, 'source': 'casting', 'kind': kind,
                                   'deviceName': pairing.target.name, **more}
                if pairing.params is not None:
                    pairing.params['attempt'].update(state='pairing', status=status, hint='')
        if not current:
            if pairing.session is not None:
                pairing.session.stop()
            raise _CastStopped()
        self.note = ''
        self._emit_change()
        self._tell_pairing(pairing.request)

    def _say_accept(self, target: casting_protocols.CastTarget) -> None:
        """The device asks the person at it whether to allow this cast."""
        hint = f'{target.name} is asking whether to allow this computer. Accept it there.'
        with self._lock:
            if self._session_info.get('state') != 'connecting' or self._session_info.get('targetId') != target.id:
                return
            self._session_info.update(status='Waiting to be accepted', hint=hint)
        self._say(target, hint)
        self._emit_change()

    def _accepted(self, target: casting_protocols.CastTarget) -> None:
        if self._session_info.pop('hint', '') and self.note_target == target.id:
            self.note = ''

    @staticmethod
    def _not_accepted(target: casting_protocols.CastTarget) -> RuntimeError:
        return RuntimeError(f'This computer was not accepted on {target.name}. Try again, and accept it there.')

    @staticmethod
    def _sound_stays(target: casting_protocols.CastTarget) -> str:
        return f'Sound stays on this computer while {target.name} shows the screen.'

    def _start_airplay_mirroring(self, target: casting_protocols.CastTarget, params: dict) -> casting_media.MirroringProcess | None:
        """Mirror the screen as an iPhone does, a fraction of a second behind
        (airplay_mirroring.py). That program takes UxPlay and its relatives and
        televisions with AirPlay built in, and sends a television what plays
        on this computer too (`sound` on what is returned). None for any other
        receiver, so the caller can play the screen to it as a video. A
        television that has not seen this computer before shows its code first,
        and the cast goes on once that is typed."""
        video = casting_media.QUALITY_PRESETS[self.quality]
        command = casting_media.screencast_command(video, source_mode=params['source_mode'],
                                     output_name=params['output_name'], region=params['region'])
        found = casting_media.probe_screencast(command) if command else None
        if found is None:
            return None                          # the video path says what is wrong with capture
        sound = params['include_audio'] and casting_media.pulse_monitor_available()
        proc = casting_media.MirroringProcess({
            'host': target.host,
            'port': target.port,
            'name': socket.gethostname() or 'LumenStep',
            'identity': self.pairings.get(target.id),
            'password': params.get('password', ''),
            'digest': self.pairings.digest(target.id),
            'videoCommand': command,
            'soundCommand': airplay_mirroring.sound_capture_command() if sound else None,
            'width': found[0],
            'height': found[1],
            'bitrate': video[3],
        }, program='airplay_mirroring.py', on_event=lambda ev: self._on_mirroring_event(ev, proc, target))
        self._keep(params, '_mirroring', proc, proc.stop)
        if proc.wait_until_playing(12.0):
            return proc
        stopped = self._mirroring is not proc        # by the user, or by the error it reported
        if not stopped:
            self._mirroring = None
        proc.stop()
        if stopped:
            raise _CastStopped()
        if proc.code == 'unavailable':
            return None
        if proc.code == 'password':
            self._ask_for_password(target, params)
        if proc.code == 'pairing':
            try:
                self._ask_for_code(self._new_pairing(target, params), self._code_pairing(target))
            except airplay_mirroring.CodeNotShown:
                if self.pairings.get(target.id):
                    raise RuntimeError(casting_protocols.forgotten_reason(target)) from None  # it may be another that goes by its name
                return None                      # it may play a video without one, and says why where it does not
            raise _CastStopped()
        raise RuntimeError(proc.error or 'The TV did not start showing the screen.')

    def _start_live_media(self, target: casting_protocols.CastTarget, params: dict) -> casting_protocols.GoogleCastSession:
        """Play the screen, or only this computer's sound, in the TV's media player."""
        mode = params['source_mode']
        local_ip = casting_media.route_local_ip(target.host)
        srv = casting_media.CastMediaServer(local_ip=local_ip, allowed_peer_ip=target.host)
        self._keep(params, '_media_server', srv, srv.close)
        pipe = casting_media.ScreenCastPipeline(
            source_mode=mode,
            output_name=params['output_name'],
            region=params['region'],
            quality=self.quality,
            include_audio=params['include_audio'],
            target_format='audio_only' if mode == 'audio' else 'fmp4',
            test_pattern=params['test_pattern'],
        )
        self._keep(params, '_pipeline', pipe, pipe.stop)
        ctype = 'audio/aac' if mode == 'audio' else 'video/mp4'
        route = 'live.aac' if mode == 'audio' else 'live.mp4'
        url = srv.register_live_stream(lambda: pipe.start(stdout_pipe=True), route=route, content_type=ctype)
        sess = self._google_cast(target, params)
        sess.connect(timeout=8.0)
        sess.load_media(
            url, ctype,
            title=params['window_title'] or f'LumenStep {mode.title()}',
            subtitle='Live cast',
            is_live=True,
        )
        return sess

    def _on_mirroring_event(self, ev: dict, proc: casting_media.MirroringProcess, target: casting_protocols.CastTarget | None = None) -> None:
        info = self._session_info
        if proc is not self._mirroring:
            return
        kind = ev.get('event')
        if ev.get('code') in ('unavailable', 'pairing', 'password'):
            return                               # not an error: the screen goes as a video, or after what is typed here
        if kind == 'known' and target is not None:
            self.pairings.learn(target.id, ev)
            return
        if kind == 'waiting' and target is not None:
            self._say_accept(target)
            return
        if kind == 'playing' and target is not None:
            self._accepted(target)
            return
        if kind == 'sound' and not ev.get('travels') and target is not None:
            # What plays here could no longer be listened to. The picture goes on.
            self.note = self._sound_stays(target)
            self._restore_local_mute()
            self._emit_change()
        elif kind == 'error':
            words = str(ev.get('message') or 'Screen mirroring stopped.')
            if target is not None:
                words = _why(self._not_accepted(target) if ev.get('code') == 'declined' else RuntimeError(words),
                             target.name)
            self.stop(quiet=True, attempt=info, why=words)
        elif kind in ('closed', 'ended'):
            self.stop(quiet=True, attempt=info, why='Screen mirroring stopped.')

    def _open_media(self, target: casting_protocols.CastTarget, params: dict, sess=None):
        source = params['source']
        ctype = params['content_type']
        url = source
        image_bytes = None
        if target.protocol == 'miracast':
            raise RuntimeError(f'{target.name} takes your screen, but not a file. Cast your screen to it instead.')
        if target.protocol == 'airplay2' and not target.supports_video:
            if ctype.startswith('image/'):
                raise RuntimeError(f'{target.name} plays sound only and cannot show a photo.')
            if not source.startswith(('http://', 'https://')) and not Path(source).is_file():
                raise FileNotFoundError('That media file could not be found.')
            return self._open_speaker(target, params, source)
        if not source.startswith(('http://', 'https://')):
            src_path = Path(source)
            if not src_path.is_file():
                raise FileNotFoundError('That media file could not be found.')
            if ctype.startswith('image/') and target.protocol == 'airplay2':
                image_bytes = src_path.read_bytes()
            elif self._media_server is None:     # it may have been there since before the code was typed
                srv = casting_media.CastMediaServer(local_ip=casting_media.route_local_ip(target.host), allowed_peer_ip=target.host)
                self._keep(params, '_media_server', srv, srv.close)
                params['url'] = srv.register_file(src_path, content_type=ctype)
            url = params.get('url', source)

        if target.protocol == 'googlecast':
            sess = self._google_cast(target, params)
            sess.connect(timeout=8.0)
            self._started_still(params)
            sess.load_media(
                url, ctype,
                title=params['title'],
                subtitle=params['subtitle'],
                is_live=params['is_live'],
                start_seconds=params['start_seconds'],
            )
            return sess
        if sess is None:
            sess = self._open_airplay(target, params)
        if image_bytes is not None and not sess.takes_photos:
            url = self._serve_still(target, src_path, params)
            sess.load_media(url)
            sess.pause()
            return sess
        sess.load_media(
            url, ctype,
            start_seconds=params['start_seconds'],
            image_bytes=image_bytes,
        )
        return sess

    def _serve_still(self, target: casting_protocols.CastTarget, photo: Path, params: dict) -> str:
        folder = self.runtime_dir / f'still-{int(time.time() * 1000)}'
        folder.mkdir(parents=True, mode=0o700, exist_ok=True)
        self._keep(params, '_hls_dir', folder, lambda: shutil.rmtree(folder, ignore_errors=True))
        casting_media.still_video(photo, folder / 'photo.mp4')
        srv = casting_media.CastMediaServer(local_ip=casting_media.route_local_ip(target.host), allowed_peer_ip=target.host)
        self._keep(params, '_media_server', srv, srv.close)
        return srv.register_file(folder / 'photo.mp4', content_type='video/mp4')

    def _call_on_pairing(self, req: dict | None) -> bool:
        if not self._stopped and self.on_pairing:
            self.on_pairing(req)
        return False

    def pair_target(self, target_id: str) -> None:
        target = self._find_target(target_id)
        if target is None or target.protocol != 'airplay2':
            return
        self.error = ''
        pairing = self._new_pairing(target)
        self._emit_change()

        def worker():
            if target.features & airplay_mirroring.FEATURE_HOMEKIT_PAIRING:
                sess = self._code_pairing(target)
            else:
                sess = casting_protocols.AirPlay2Session(
                    target,
                    pairing_creds=None,
                    on_save_pairing=lambda creds: self.pairings.set(target.id, creds),
                )
            try:
                self._ask_for_code(pairing, sess)
            except _CastStopped:
                pass
            except Exception as err:
                if isinstance(err, airplay_mirroring.CodeNotShown):
                    err = RuntimeError(casting_protocols.no_code_reason(target, err.status))
                self._fail(target, err)
                self._emit_change()
        self._pool.submit(worker)

    def reply_pairing(self, req_id: int, accepted: bool, pin: str = '') -> None:
        pairing = self._pairing
        if pairing is None or pairing.request is None or pairing.request['id'] != req_id:
            return
        params = pairing.params
        if not accepted:
            self.cancel_pairing()
            if params is not None:
                self.stop(quiet=True)
            return
        if not self._drop_pairing(pairing):
            return
        self._tell_pairing(None)
        target, sess = pairing.target, pairing.session
        if params is not None:
            params['attempt'].update(state='connecting', status='Connecting…')
        self._emit_change()
        if sess is None:                        # a password, which the cast itself takes along
            params['password'] = pin
            self._pool.submit(self._run_start, target, params)
            return

        def worker():
            try:
                sess.complete_pin_pairing(pin)
                target.paired = True
                if params is None:
                    sess.stop()
                    self._say(target, f'Paired with {target.name}.')
                    self._emit_change()
                    return
                self._started_still(params)
            except _CastStopped:
                sess.stop()
            except Exception as err:
                sess.stop()
                if params is None:
                    self._fail(target, err)
                    self._emit_change()
                else:
                    self.stop(quiet=True, attempt=params['attempt'], why=_why(err, target.name))
            else:
                self._run_start(target, params, existing_session=sess)

        self._pool.submit(worker)

    def media_control(self, command: str, value: float = 0.0) -> bool:
        """Ask the device to do something with what it plays. What is shown here
        changes at once; the device is asked on another thread, in order."""
        sess, info = self._session_obj, self._session_info
        if sess is None:
            return False
        if command == 'toggle':
            command = 'play' if info.get('paused') else 'pause'
        if command in ('play', 'pause') and hasattr(sess, command):
            ask = getattr(sess, command)
            info['paused'] = command == 'pause'
        elif command == 'seek' and hasattr(sess, 'seek'):
            info['position'] = max(0.0, float(value))
            ask = lambda: sess.seek(value)
        elif command in ('volume', 'mute') and hasattr(sess, 'set_volume'):
            if command == 'volume':
                info['volume'] = max(0, min(100, int(round(value))))
            else:
                info['muted'] = bool(value)
            level, muted = info.get('volume', 100), info.get('muted')
            ask = lambda: sess.set_volume(level, muted=muted)
        else:
            return False

        def worker() -> None:
            try:
                ask()
            except Exception as err:
                if self._session_obj is sess:
                    self.error = _why(err, info.get('targetName') or 'The TV')
                    self._emit_change()

        self._controls.submit(worker)
        self._emit_change()
        return True

    def _on_session_event(self, ev: dict, *, session=None) -> None:
        if session is not None and session is not self._session_obj:
            return
        kind = ev.get('event')
        if kind == 'volume':
            self._session_info['volume'] = ev['volume']
            self._session_info['muted'] = ev['muted']
            self._emit_change()
        elif kind == 'media':
            ps = ev.get('playerState', '')
            if ps == 'PAUSED':
                self._session_info['paused'] = True
            elif ps == 'PLAYING':
                self._session_info['paused'] = False
            if 'position' in ev:
                self._session_info['position'] = ev['position']
            self._emit_change()
        elif kind == 'closed':
            info = self._session_info
            words = getattr(session, 'lost', '')
            if ev.get('failed'):
                name = info.get('targetName') or 'The TV'
                words = _why(RuntimeError(ev.get('reason') or f'{name} could not play this.'), name)
            self.stop(quiet=True, attempt=info, why=words)

    def stop(self, *, quiet: bool = False, attempt: dict | None = None, why: str = '') -> None:
        """End the cast, or only the one `attempt` is about, and say `why` where
        its device is. Saying goodbye to the device is left to another thread:
        one that was switched off takes seconds not to answer."""
        with self._lock:                        # from here on, what is still starting is not this cast
            if attempt is not None and self._session_info is not attempt:
                return
            if why:
                self.error, self.error_target = why, self._session_info.get('targetId') or ''
            stopped, self._session_info = self._session_info, {'state': 'idle'}
            sess, self._session_obj = self._session_obj, None
            opening, self._opening = self._opening, None
            srv, self._media_server = self._media_server, None
            pipe, self._pipeline = self._pipeline, None
            mirroring, self._mirroring = self._mirroring, None
            hls_dir, self._hls_dir = self._hls_dir, None
        if self.note_target and self.note_target == stopped.get('targetId'):
            self.note = ''                      # what was asked of a device for this cast
        pairing = self._pairing
        if pairing is not None and pairing.params is not None:
            self.cancel_pairing()               # nothing waits for its code any more

        def end() -> None:
            if opening is not None and opening is not sess:
                opening.stop()
            if mirroring is not None:
                mirroring.stop()
            if pipe is not None:
                pipe.stop()
            if srv is not None:
                srv.close()
            self._on_desktop(lambda: self._sync_privacy_lease(False))
            self._restore_local_mute()
            if sess is not None:
                sess.stop()
            if hls_dir is not None:
                shutil.rmtree(hls_dir, ignore_errors=True)

        self._ended = self._ending.submit(end)
        if not quiet:
            self.error = ''
        self._emit_change()

    def on_screen_locked(self) -> None:
        """Immediately halt screen/window casting and clean temp buffers on screen lock."""
        if self._session_info.get('state') in ('connecting', 'pairing', 'casting'):
            if self._session_info.get('sourceMode') in ('screen', 'window'):
                self.stop(quiet=True)

    def snapshot(self) -> dict:
        paired = self.pairings.paired_ids()
        active_id = self._session_info.get('targetId') if self._session_info.get('state') in (
            'connecting', 'pairing', 'casting'
        ) else ''
        pairing = self._pairing
        pairing_id = pairing.target.id if pairing is not None and pairing.params is None else ''
        with self._lock:
            devices = []
            for t in sorted(self._targets.values(), key=lambda d: (not d.online, d.name.casefold())):
                t.paired = t.id in paired
                devices.append({**t.to_dict(active=(t.id == active_id)), 'pairing': t.id == pairing_id})
            session_copy = dict(self._session_info)
        return {
            'enabled': self.enabled,
            'isolated': self.isolated,
            'scanning': self.scanning,
            'defaultSource': self.default_source,
            'defaultSourceIndex': SOURCE_MODES.index(self.default_source),
            'includeAudio': self.include_audio,
            'muteLocal': self.mute_local,
            'quality': self.quality,
            'qualityIndex': QUALITY_ORDER.index(self.quality),
            'devices': devices,
            'session': session_copy,
            'pairingRequest': dict(pairing.request) if pairing is not None and pairing.request else None,
            'error': self.error,
            'errorTarget': self.error_target,
            'note': self.note,
            'noteTarget': self.note_target,
        }

    # --- Private AF_UNIX control socket for Watch, Listen & Files ---

    def _start_control_socket(self) -> None:
        sock_path = self.runtime_dir / 'control.sock'
        try:
            self.runtime_dir.mkdir(parents=True, mode=0o700, exist_ok=True)
            if sock_path.exists():
                sock_path.unlink()
            srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            srv.bind(str(sock_path))
            os.chmod(sock_path, 0o600)
            srv.listen(8)
            self._sock = srv
            self._sock_thread = threading.Thread(target=self._serve_socket, daemon=True, name='cast-ipc')
            self._sock_thread.start()
        except OSError:
            self._sock = None

    def _serve_socket(self) -> None:
        while not self._stopped and self._sock is not None:
            try:
                conn, _ = self._sock.accept()
            except OSError:
                break
            try:
                if not _peer_uid_matches(conn):
                    conn.sendall(b'{"ok":false,"error":"unauthorized"}\n')
                    continue
                conn.settimeout(2.0)
                buf = bytearray()
                deadline = time.monotonic() + 2.0
                while len(buf) < 65536 and time.monotonic() < deadline:
                    chunk = conn.recv(4096)
                    if not chunk:
                        break
                    nl = chunk.find(b'\n')
                    if nl >= 0:
                        buf.extend(chunk[:nl])
                        break
                    buf.extend(chunk)
                req = json.loads(buf.decode('utf-8')) if buf else {}
                resp = self._handle_ipc(req) if isinstance(req, dict) else {'ok': False, 'error': 'invalid'}
                conn.sendall((json.dumps(resp) + '\n').encode('utf-8'))
            except (OSError, ValueError, TypeError, OverflowError, RecursionError):
                try:
                    conn.sendall(b'{"ok":false,"error":"bad_request"}\n')
                except OSError:
                    pass
            finally:
                try:
                    conn.close()
                except OSError:
                    pass

    def _handle_ipc(self, req: dict) -> dict:
        action = str(req.get('action') or '')
        if action == 'cast_media':
            ok = self.start_media_cast(
                str(req.get('targetId') or ''),
                str(req.get('source') or ''),
                content_type=str(req.get('contentType') or ''),
                title=str(req.get('title') or ''),
                subtitle=str(req.get('subtitle') or ''),
                is_live=bool(req.get('isLive')),
                start_seconds=float(req.get('startSeconds') or 0.0),
            )
            return {'ok': ok, 'error': '' if ok else self.error}
        if action == 'media_control':
            ok = self.media_control(str(req.get('command') or ''), float(req.get('value') or 0.0))
            return {'ok': ok}
        if action == 'stop':
            self.stop()
            return {'ok': True}
        if action == 'open_settings':
            if self.on_open_settings:
                if GLib is not None:
                    GLib.idle_add(lambda: (self.on_open_settings(), False)[1])
                else:
                    self.on_open_settings()
            return {'ok': True}
        if action == 'status':
            return {'ok': True, 'session': dict(self._session_info)}
        return {'ok': False, 'error': 'unknown_action'}

    def shutdown(self) -> None:
        self._stopped = True
        self.cancel_pairing()
        self.stop(quiet=True)
        srv, self._sock = self._sock, None
        if srv is not None:
            try:
                srv.shutdown(socket.SHUT_RDWR)  # Ends the wait for a caller. Closing it alone does not.
                srv.close()
            except OSError:
                pass
        sock_path = self.runtime_dir / 'control.sock'
        try:
            sock_path.unlink(missing_ok=True)
        except OSError:
            pass
        if self._sock_thread is not None and self._sock_thread.is_alive():
            self._sock_thread.join(timeout=1.0)
        self._pool.shutdown(wait=False, cancel_futures=True)
        self._controls.shutdown(wait=False, cancel_futures=True)
        self._ending.shutdown(wait=True)        # the device is told, and its speaker taken off this computer
