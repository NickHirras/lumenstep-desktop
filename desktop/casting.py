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
from casting_media import (
    QUALITY_PRESETS,
    CastMediaServer,
    MirroringProcess,
    ScreenCastPipeline,
    guess_content_type,
    probe_screencast,
    pulse_monitor_available,
    route_local_ip,
    screencast_command,
    screencast_encoder_label,
)
from casting_protocols import (
    PROTOCOL_LABELS,
    AirPlay2Session,
    CastAppUnavailableError,
    CastTarget,
    GoogleCastSession,
    MiracastSession,
    PairingRequiredError,
    discover_wifi_p2p_sinks,
    _clean_label,
    probe_address,
    query_mdns_services,
    validate_cast_address,
    without_twins,
)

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
    """Stores AirPlay 2 long-term Ed25519 pairing credentials in secret storage or 0600 JSON."""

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
            val = self._memory.get(target_id)
            return dict(val) if isinstance(val, dict) else None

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


def _avahi_cached_targets() -> list[CastTarget]:
    """Query Avahi daemon cache via avahi-browse when available (no extra Python bindings)."""
    if os.getenv('LUMEN_MDNS_PORT') or not shutil.which('avahi-browse'):
        return []
    targets: dict[str, CastTarget] = {}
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
            if stype == '_googlecast._tcp':
                tid = f"cast:{txt.get('id') or f'{ip}:{port}'}"
                fn = _clean_label(txt.get('fn') or name)
                md = _clean_label(txt.get('md'), fallback='')
                ca = 0
                try:
                    ca = int(txt.get('ca', '0'), 0)
                except ValueError:
                    ca = 0
                has_vid = bool(ca & 0x01) if ca else ('audio' not in md.lower() and 'mini' not in md.lower())
                targets[tid] = CastTarget(
                    id=tid, name=fn, protocol='googlecast', host=ip, port=port,
                    transport='lan', category='tv' if has_vid else 'speaker', model=md,
                    supports_video=has_vid, supports_audio=True, txt=txt,
                )
            elif stype == '_airplay._tcp':
                dev_id = txt.get('deviceid') or f'{ip}:{port}'
                tid = f'airplay:{dev_id}'
                targets[tid] = CastTarget(
                    id=tid, name=_clean_label(name), protocol='airplay2', host=ip, port=port,
                    transport='lan', category='tv', model=_clean_label(txt.get('model'), fallback='AirPlay 2'),
                    supports_video=True, supports_audio=True, txt=txt,
                )
            elif stype == '_raop._tcp':
                dev_id = name.split('@', 1)[0] if '@' in name else f'{ip}:{port}'
                short = name.split('@', 1)[1] if '@' in name else name
                targets[f'raop:{dev_id}'] = CastTarget(
                    id=f'raop:{dev_id}', name=_clean_label(short), protocol='airplay2', host=ip, port=port,
                    transport='raop', category='speaker', model=_clean_label(txt.get('am'), fallback='AirPlay Audio'),
                    supports_video=False, supports_audio=True, txt=txt,
                )
            elif stype == '_display._tcp':
                targets[f'mice:{ip}:{port}'] = CastTarget(
                    id=f'mice:{ip}:{port}', name=_clean_label(txt.get('fn') or name), protocol='miracast',
                    host=ip, port=port, transport='mice', category='tv', model='Miracast over LAN',
                    supports_video=True, supports_audio=True, txt=txt,
                )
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
    """A cast that was stopped while it was still starting."""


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
        self.manual_targets: dict[str, CastTarget] = {}
        if self.enabled and os.getenv('LUMEN_CAST_TEST') != '1':
            self._load_config()

        # Discovery & UI state
        self._targets: dict[str, CastTarget] = dict(self.manual_targets)
        self.scanning = False
        self.page_active = False
        self.error = ''
        self.note = ''
        self.selected_output = ''
        self.selected_window: dict | None = None

        # Active session state
        self._session_obj = None  # GoogleCastSession | AirPlay2Session | MiracastSession
        self._media_server: CastMediaServer | None = None
        self._pipeline: ScreenCastPipeline | None = None
        self._mirroring: MirroringProcess | None = None
        self._hls_dir: Path | None = None
        self._session_info: dict = {'state': 'idle'}
        self._muted_sink_restore: str | None = None
        self._pending_pair_target: CastTarget | None = None
        self._pending_pair_session: AirPlay2Session | None = None
        self._pending_pair_request: dict | None = None
        self._pair_seq = 0
        self._pending_cast_params: dict | None = None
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
            self.manual_targets[tid] = CastTarget(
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
        saved = [t.to_dict() for t in self.manual_targets.values()]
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

    def _emit_change(self) -> None:
        self._publish_runtime_files()
        self._sync_activities()
        if self.on_change:
            if GLib is not None:
                GLib.idle_add(self._call_on_change)
            else:
                self.on_change()

    def _call_on_change(self) -> bool:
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
            label = self._session_info.get('mediaTitle') or f"{self._session_info.get('sourceMode', 'screen').title()} Cast"
            target_name = self._session_info.get('targetName') or 'TV'
            status = (
                f'Casting to {target_name}' if st == 'casting'
                else f'Connecting to {target_name}…'
            )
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

    def register_targets(self, targets: list[CastTarget], *, replace_discovered: bool = False) -> None:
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
                t.online = True
                self._targets[t.id] = t
            self._targets = without_twins(self._targets)
        self._emit_change()

    def scan(self, *, timeout: float = 1.2) -> None:
        if not self.enabled or self.scanning:
            return
        self.scanning = True
        self.error = ''
        self._emit_change()

        def worker():
            found: dict[str, CastTarget] = {}
            try:
                for t in _avahi_cached_targets():
                    found[t.id] = t
                for t in query_mdns_services(timeout=timeout):
                    found[t.id] = t
                for t in discover_wifi_p2p_sinks(start_find=True):
                    found[t.id] = t
            except Exception:
                self.error = 'The search for screens stopped early. Try again.'
            finally:
                self.scanning = False
                self.register_targets(list(found.values()), replace_discovered=False)

        self._pool.submit(worker)

    def add_address(self, raw_address: str) -> None:
        if not self.enabled:
            self.error = 'Casting is unavailable in Preview mode.'
            self._emit_change()
            return
        try:
            validate_cast_address(raw_address)
        except ValueError as err:
            self.error = str(err)
            self._emit_change()
            return
        self.error = ''
        self.note = f'Checking {raw_address.strip()}…'
        self._emit_change()

        def worker():
            try:
                target = probe_address(raw_address)
                if target is None:
                    self.error = 'No Google Cast, AirPlay 2 or Miracast receiver answered at that address.'
                    self.note = ''
                    self._emit_change()
                    return
                with self._lock:
                    target.manual = True
                    self.manual_targets[target.id] = target
                self.register_targets([target])
                self._save_config()
                self.note = f'Added {target.name} ({PROTOCOL_LABELS.get(target.protocol, target.protocol)}).'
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

    def _find_target(self, target_id: str) -> CastTarget | None:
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
            self.error = 'Casting is unavailable in Preview mode.'
            self._emit_change()
            return False
        target = self._find_target(target_id)
        if target is None:
            self.error = 'Selected TV is no longer available.'
            self._emit_change()
            return False
        mode = source_mode if source_mode in SOURCE_MODES else self.default_source
        want_audio = self.include_audio if include_audio is None else bool(include_audio)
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
            'targetId': target.id,
            'targetName': target.name,
            'protocol': target.protocol,
            'protocolLabel': PROTOCOL_LABELS.get(target.protocol, target.protocol),
            'sourceMode': mode,
            'mediaTitle': window_title or f"{mode.title()} Cast",
            'paused': False,
            'volume': 100,
            'muted': False,
            'position': 0.0,
        }
        self.error = ''
        self.note = ''
        self._emit_change()
        self._pool.submit(self._run_start_screen, target, params)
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
            self.error = 'Casting is unavailable in Preview mode.'
            self._emit_change()
            return False
        target = self._find_target(target_id)
        if target is None:
            self.error = 'Selected TV is no longer available.'
            self._emit_change()
            return False
        self.stop(quiet=True)
        ctype = content_type or guess_content_type(source, 'video/mp4')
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
            'targetId': target.id,
            'targetName': target.name,
            'protocol': target.protocol,
            'protocolLabel': PROTOCOL_LABELS.get(target.protocol, target.protocol),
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
        self._emit_change()
        self._pool.submit(self._run_start_media, target, params)
        return True

    @property
    def error(self) -> str:
        return self._error

    @error.setter
    def error(self, words: str) -> None:
        self._error, self.error_target = words, ''

    def _fail(self, target: CastTarget, err: Exception) -> None:
        """Something asked of one device failed, so it is said where that device is."""
        self.error = _why(err, target.name)
        self.error_target = target.id

    def _run_start_screen(self, target: CastTarget, params: dict, existing_session=None) -> None:
        sess = existing_session
        if isinstance(sess, airplay_mirroring.CodePairing):
            sess = None                         # its work is the identity now kept for this television
        try:
            mode = params['source_mode']
            if target.protocol == 'miracast':
                sess = MiracastSession(
                    target,
                    quality=self.quality,
                    source_mode=mode,
                    output_name=params['output_name'],
                    region=params['region'],
                    include_audio=params['include_audio'],
                    test_pattern=params['test_pattern'],
                    on_event=self._on_session_event,
                )
                sess.connect(timeout=10.0)
                self._session_obj = sess
            elif target.protocol == 'googlecast':
                sess = None
                if mode in ('screen', 'window') and not params['test_pattern']:
                    sess = self._start_mirroring(target, params)
                if sess is None:
                    sess = self._start_live_media(target, params)
                self._session_obj = sess
            elif (target.protocol == 'airplay2' and sess is None and target.transport != 'raop'
                  and mode in ('screen', 'window') and not params['test_pattern']
                  and (mirroring := self._start_airplay_mirroring(target, params)) is not None):
                if params['include_audio'] and not mirroring.sound:
                    # This receiver takes the picture alone.
                    params = {**params, 'include_audio': False}
                    self.note = self._sound_stays(target)
            elif target.protocol == 'airplay2':
                if sess is None:
                    sess = AirPlay2Session(
                        target,
                        pairing_creds=self.pairings.get(target.id),
                        on_save_pairing=lambda creds: self.pairings.set(target.id, creds),
                        on_event=self._on_session_event,
                    )
                    sess.connect(timeout=8.0)
                if target.transport != 'raop':
                    local_ip = route_local_ip(target.host)
                    srv = CastMediaServer(local_ip=local_ip, allowed_peer_ip=target.host)
                    self._media_server = srv
                    hls_dir = self.runtime_dir / f'hls-{int(time.time() * 1000)}'
                    hls_dir.mkdir(parents=True, mode=0o700, exist_ok=True)
                    self._hls_dir = hls_dir
                    pipe = ScreenCastPipeline(
                        source_mode=mode,
                        output_name=params['output_name'],
                        region=params['region'],
                        quality=self.quality,
                        include_audio=params['include_audio'],
                        target_format='hls',
                        hls_dir=hls_dir,
                        test_pattern=params['test_pattern'],
                    )
                    self._pipeline = pipe
                    pipe.start(stdout_pipe=False)
                    if not pipe.wait_for_hls(timeout=8.0):
                        raise RuntimeError('Screen capture did not start.')
                    url = srv.register_hls_dir(hls_dir, 'live.m3u8')
                    sess.load_media(url, 'application/vnd.apple.mpegurl')
                self._session_obj = sess
            else:
                raise RuntimeError(f'Unsupported protocol: {target.protocol}')

            if getattr(sess, 'gone', False) is True:
                raise ConnectionError('The receiver left while the cast started')
            self._session_info['state'] = 'casting'
            if mode in ('screen', 'window'):
                self._sync_privacy_lease(True)
            if params['include_audio']:
                self._apply_local_mute()
            self._emit_change()
        except PairingRequiredError as err:
            self._pending_pair_target = target
            self._pending_pair_session = getattr(err, 'session', None) or sess
            self._pending_cast_params = params
            self._pair_seq += 1
            self._pending_pair_request = {
                'id': self._pair_seq,
                'source': 'casting',
                'kind': 'pin',
                'deviceName': target.name,
                'prompt': str(err),
            }
            self._session_info['state'] = 'pairing'
            self._emit_change()
            if self.on_pairing:
                if GLib is not None:
                    GLib.idle_add(self._call_on_pairing, dict(self._pending_pair_request))
                else:
                    self.on_pairing(dict(self._pending_pair_request))
        except _CastStopped:
            pass
        except Exception as err:
            self._fail_start(sess, target, err)

    def _fail_start(self, sess, target: CastTarget, err: Exception) -> None:
        # A session that never became the cast's own is not ended by stop().
        if sess is not None and sess is not self._session_obj:
            sess.stop()
        self._fail(target, err)
        self.stop(quiet=True)

    def _start_mirroring(self, target: CastTarget, params: dict) -> GoogleCastSession | None:
        """Mirror the screen the way Chrome and Android do: the TV's mirroring
        app takes frames over UDP and shows each a fixed moment after it was
        captured (cast_streaming.py). None when this TV has no such app or
        takes no H.264 there, so the caller can play the screen as a video."""
        mode = params['source_mode']
        video = QUALITY_PRESETS[self.quality]
        command = screencast_command(video, source_mode=mode, output_name=params['output_name'],
                                     region=params['region'])
        if command is None:
            raise RuntimeError('Screen capture for casting is not installed.')
        found = probe_screencast(command)
        if found is None:
            raise RuntimeError('Could not inspect the selected display or window.')
        streams = cast_streaming.new_stream_offers(
            width=found[0], height=found[1], fps=video[2], bitrate=video[3],
            audio=bool(params['include_audio']) and pulse_monitor_available(),
        )
        sess = GoogleCastSession(target)
        sess.on_event = lambda ev, _s=sess: self._on_session_event(ev, session=_s)
        try:
            sess.connect(timeout=8.0, app_id=cast_streaming.MIRRORING_APP_ID)
            port = sess.offer_mirroring(streams)
        except (CastAppUnavailableError, cast_streaming.CastStreamingError):
            sess.stop()
            self.note = f'{target.name} does not mirror a screen directly. It plays this one as a video, a few seconds behind.'
            return None
        except BaseException:
            sess.stop()
            raise
        proc = MirroringProcess({
            'host': target.host,
            'port': port,
            'streams': [stream.to_config() for stream in streams],
            'videoCommand': command,
            'audio': any(stream.kind == 'audio' and stream.receiver_ssrc for stream in streams),
        }, on_event=lambda ev: self._on_mirroring_event(ev, proc))
        self._mirroring = proc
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

    def _show_code(self, target: CastTarget) -> airplay_mirroring.CodePairing:
        """Have a television show its code, for the person to type here."""
        return airplay_mirroring.CodePairing(
            target.host, target.port, on_save_pairing=lambda creds: self.pairings.set(target.id, creds))

    @staticmethod
    def _sound_stays(target: CastTarget) -> str:
        return f'Sound stays on this computer while {target.name} shows the screen.'

    def _start_airplay_mirroring(self, target: CastTarget, params: dict) -> MirroringProcess | None:
        """Mirror the screen as an iPhone does, a fraction of a second behind
        (airplay_mirroring.py). That program takes UxPlay and its relatives and
        televisions with AirPlay built in, and sends a television what plays
        on this computer too (`sound` on what is returned). None for any other
        receiver, so the caller can play the screen to it as a video. A
        television that has not seen this computer before shows its code first
        (PairingRequiredError)."""
        video = QUALITY_PRESETS[self.quality]
        command = screencast_command(video, source_mode=params['source_mode'],
                                     output_name=params['output_name'], region=params['region'])
        found = probe_screencast(command) if command else None
        if found is None:
            return None                          # the video path says what is wrong with capture
        sound = params['include_audio'] and pulse_monitor_available()
        proc = MirroringProcess({
            'host': target.host,
            'port': target.port,
            'name': socket.gethostname() or 'LumenStep',
            'identity': self.pairings.get(target.id),
            'videoCommand': command,
            'soundCommand': airplay_mirroring.sound_capture_command() if sound else None,
            'width': found[0],
            'height': found[1],
            'bitrate': video[3],
        }, program='airplay_mirroring.py', on_event=lambda ev: self._on_mirroring_event(ev, proc, target))
        self._mirroring = proc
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
        if proc.code == 'pairing':
            self.pairings.delete(target.id)     # what was kept, if anything, no longer opens it
            target.paired = False
            err = PairingRequiredError(f'Enter the 4-digit AirPlay code shown on {target.name}.')
            err.session = self._show_code(target)
            raise err
        raise RuntimeError(proc.error or 'The TV did not start showing the screen.')

    def _start_live_media(self, target: CastTarget, params: dict) -> GoogleCastSession:
        """Play the screen, or only this computer's sound, in the TV's media player."""
        mode = params['source_mode']
        local_ip = route_local_ip(target.host)
        srv = CastMediaServer(local_ip=local_ip, allowed_peer_ip=target.host)
        self._media_server = srv
        pipe = ScreenCastPipeline(
            source_mode=mode,
            output_name=params['output_name'],
            region=params['region'],
            quality=self.quality,
            include_audio=params['include_audio'],
            target_format='audio_only' if mode == 'audio' else 'fmp4',
            test_pattern=params['test_pattern'],
        )
        self._pipeline = pipe
        ctype = 'audio/aac' if mode == 'audio' else 'video/mp4'
        route = 'live.aac' if mode == 'audio' else 'live.mp4'
        url = srv.register_live_stream(lambda: pipe.start(stdout_pipe=True), route=route, content_type=ctype)
        sess = GoogleCastSession(target)
        sess.on_event = lambda ev, _s=sess: self._on_session_event(ev, session=_s)
        try:
            sess.connect(timeout=8.0)
            sess.load_media(
                url, ctype,
                title=params['window_title'] or f'LumenStep {mode.title()}',
                subtitle='Live cast',
                is_live=True,
            )
        except BaseException:
            sess.stop()                     # the caller never gets it to stop
            raise
        return sess

    def _on_mirroring_event(self, ev: dict, proc: MirroringProcess, target: CastTarget | None = None) -> None:
        if proc is not self._mirroring:
            return
        kind = ev.get('event')
        if ev.get('code') in ('unavailable', 'pairing'):
            return                               # not an error: the screen goes as a video, or after the code
        if kind == 'sound' and not ev.get('travels') and target is not None:
            # What plays here could no longer be listened to. The picture goes on.
            self.note = self._sound_stays(target)
            self._restore_local_mute()
            self._emit_change()
        elif kind == 'error':
            self.error = str(ev.get('message') or 'Screen mirroring stopped.')
            self.stop(quiet=True)
        elif kind in ('closed', 'ended'):
            self.error = 'Screen mirroring stopped.'
            self.stop(quiet=True)

    def _run_start_media(self, target: CastTarget, params: dict, existing_session=None) -> None:
        sess = existing_session
        try:
            source = params['source']
            ctype = params['content_type']
            is_url = source.startswith(('http://', 'https://'))
            url = source
            image_bytes = None
            if not is_url:
                src_path = Path(source)
                if not src_path.is_file():
                    raise FileNotFoundError('That media file could not be found.')
                if ctype.startswith('image/') and target.protocol == 'airplay2':
                    image_bytes = src_path.read_bytes()
                else:
                    local_ip = route_local_ip(target.host)
                    srv = CastMediaServer(local_ip=local_ip, allowed_peer_ip=target.host)
                    self._media_server = srv
                    url = srv.register_file(src_path, content_type=ctype)

            if target.protocol == 'googlecast':
                sess = GoogleCastSession(target)
                sess.on_event = lambda ev, _s=sess: self._on_session_event(ev, session=_s)
                sess.connect(timeout=8.0)
                sess.load_media(
                    url, ctype,
                    title=params['title'],
                    subtitle=params['subtitle'],
                    is_live=params['is_live'],
                    start_seconds=params['start_seconds'],
                )
            elif target.protocol == 'airplay2':
                if sess is None:
                    sess = AirPlay2Session(
                        target,
                        pairing_creds=self.pairings.get(target.id),
                        on_save_pairing=lambda creds: self.pairings.set(target.id, creds),
                        on_event=self._on_session_event,
                    )
                    sess.connect(timeout=8.0)
                sess.load_media(
                    url, ctype,
                    start_seconds=params['start_seconds'],
                    image_bytes=image_bytes,
                )
            else:
                raise RuntimeError('Miracast supports screen mirroring. Use Google Cast or AirPlay 2 for direct media.')

            self._session_obj = sess
            if getattr(sess, 'gone', False) is True:
                raise ConnectionError('The receiver left while the cast started')
            self._session_info['state'] = 'casting'
            self._emit_change()
        except PairingRequiredError as err:
            self._pending_pair_target = target
            self._pending_pair_session = sess
            self._pending_cast_params = params
            self._pair_seq += 1
            self._pending_pair_request = {
                'id': self._pair_seq,
                'source': 'casting',
                'kind': 'pin',
                'deviceName': target.name,
                'prompt': str(err),
            }
            self._session_info['state'] = 'pairing'
            self._emit_change()
            if self.on_pairing:
                if GLib is not None:
                    GLib.idle_add(self._call_on_pairing, dict(self._pending_pair_request))
                else:
                    self.on_pairing(dict(self._pending_pair_request))
        except Exception as err:
            self._fail_start(sess, target, err)

    def _call_on_pairing(self, req: dict | None) -> bool:
        if not self._stopped and self.on_pairing:
            self.on_pairing(req)
        return False

    def pair_target(self, target_id: str) -> None:
        target = self._find_target(target_id)
        if target is None or target.protocol != 'airplay2':
            return
        self.error = ''
        self.note = f'Asking {target.name} for a code…'
        self._emit_change()

        def worker():
            try:
                if airplay_mirroring.is_television(target.features):
                    sess = self._show_code(target)
                else:
                    sess = AirPlay2Session(
                        target,
                        pairing_creds=None,
                        on_save_pairing=lambda creds: self.pairings.set(target.id, creds),
                        on_event=self._on_session_event,
                    )
                    sess.begin_pin_pairing()
                self.note = ''
                self._pending_pair_target = target
                self._pending_pair_session = sess
                self._pending_cast_params = None
                self._pair_seq += 1
                self._pending_pair_request = {
                    'id': self._pair_seq,
                    'source': 'casting',
                    'kind': 'pin',
                    'deviceName': target.name,
                    'prompt': f'Enter the 4-digit AirPlay code shown on {target.name}.',
                }
                self._emit_change()
                if self.on_pairing:
                    if GLib is not None:
                        GLib.idle_add(self._call_on_pairing, dict(self._pending_pair_request))
                    else:
                        self.on_pairing(dict(self._pending_pair_request))
            except Exception as err:
                self.note = ''
                self._fail(target, err)
                self._emit_change()
        self._pool.submit(worker)

    def reply_pairing(self, req_id: int, accepted: bool, pin: str = '') -> None:
        req = self._pending_pair_request
        sess = self._pending_pair_session
        target = self._pending_pair_target
        params = self._pending_cast_params
        if not req or req['id'] != req_id:
            return
        self._pending_pair_request = None
        self._pending_pair_session = None
        self._pending_pair_target = None
        self._pending_cast_params = None
        if self.on_pairing:
            if GLib is not None:
                GLib.idle_add(self._call_on_pairing, None)
            else:
                self.on_pairing(None)
        if not accepted or sess is None or target is None:
            if sess is not None:
                sess.stop()
            self.stop(quiet=True)
            return

        def worker():
            try:
                sess.complete_pin_pairing(pin)
                target.paired = True
                if params is None:
                    sess.stop()
                    self.note = f'Paired with {target.name}.'
                    self._emit_change()
                elif params.get('kind') == 'screen':
                    self._run_start_screen(target, params, existing_session=sess)
                else:
                    self._run_start_media(target, params, existing_session=sess)
            except Exception as err:
                sess.stop()
                self._fail(target, err)
                self.stop(quiet=True)

        self._pool.submit(worker)

    def media_control(self, command: str, value: float = 0.0) -> bool:
        sess = self._session_obj
        if sess is None:
            return False
        try:
            if command == 'play':
                if hasattr(sess, 'play'):
                    sess.play()
                    self._session_info['paused'] = False
            elif command == 'pause':
                if hasattr(sess, 'pause'):
                    sess.pause()
                    self._session_info['paused'] = True
            elif command == 'toggle':
                if self._session_info.get('paused'):
                    if hasattr(sess, 'play'):
                        sess.play()
                    self._session_info['paused'] = False
                else:
                    if hasattr(sess, 'pause'):
                        sess.pause()
                    self._session_info['paused'] = True
            elif command == 'seek' and hasattr(sess, 'seek'):
                sess.seek(value)
                self._session_info['position'] = max(0.0, float(value))
            elif command == 'volume' and hasattr(sess, 'set_volume'):
                pct = max(0, min(100, int(round(value))))
                sess.set_volume(pct, muted=self._session_info.get('muted'))
                self._session_info['volume'] = pct
            elif command == 'mute' and hasattr(sess, 'set_volume'):
                muted = bool(value)
                sess.set_volume(self._session_info.get('volume', 100), muted=muted)
                self._session_info['muted'] = muted
            else:
                return False
        except Exception as err:
            self.error = _why(err, self._session_info.get('targetName') or 'The TV')
            self._emit_change()
            return False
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
            self.stop(quiet=True)

    def stop(self, *, quiet: bool = False) -> None:
        sess, self._session_obj = self._session_obj, None
        srv, self._media_server = self._media_server, None
        pipe, self._pipeline = self._pipeline, None
        mirroring, self._mirroring = self._mirroring, None
        hls_dir, self._hls_dir = self._hls_dir, None

        self._sync_privacy_lease(False)
        self._restore_local_mute()
        if mirroring is not None:
            mirroring.stop()
        if pipe is not None:
            pipe.stop()
        if srv is not None:
            srv.close()
        if sess is not None:
            sess.stop()
        if hls_dir is not None and hls_dir.exists():
            shutil.rmtree(hls_dir, ignore_errors=True)
        self._session_info = {'state': 'idle'}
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
        with self._lock:
            devices = []
            for t in sorted(self._targets.values(), key=lambda d: (not d.online, d.name.casefold())):
                t.paired = t.id in paired
                devices.append(t.to_dict(active=(t.id == active_id)))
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
            'encoder': screencast_encoder_label() if self.enabled else 'Software (H.264)',
            'devices': devices,
            'session': session_copy,
            'pairingRequest': dict(self._pending_pair_request) if self._pending_pair_request else None,
            'error': self.error,
            'errorTarget': self.error_target,
            'note': self.note,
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
            srv.settimeout(0.5)
            self._sock = srv
            self._sock_thread = threading.Thread(target=self._serve_socket, daemon=True, name='cast-ipc')
            self._sock_thread.start()
        except OSError:
            self._sock = None

    def _serve_socket(self) -> None:
        while not self._stopped and self._sock is not None:
            try:
                conn, _ = self._sock.accept()
            except socket.timeout:
                continue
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
        self.stop(quiet=True)
        srv, self._sock = self._sock, None
        if srv is not None:
            try:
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
