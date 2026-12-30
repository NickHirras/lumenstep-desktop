# SPDX-License-Identifier: GPL-2.0-or-later
"""Real-time hardware privacy monitor (microphone, camera, screen) and panel model."""
from __future__ import annotations

from concurrent.futures import ThreadPoolExecutor
import configparser
from dataclasses import dataclass
import json
import math
import os
from pathlib import Path
import re
import shlex
import shutil
import signal
import subprocess
import tempfile
import threading
import time

import media
import processes
from privacy_events import CameraWatch, PipeWireWatch
import rest

try:
    from gi.repository import Gio, GLib
    from notification_ui import reduced_motion as _ui_reduced_motion
except (ImportError, ValueError):  # Headless model tests can run without GI.
    Gio = GLib = None
    _ui_reduced_motion = None

CAP_MIC = 'mic'
CAP_CAMERA = 'camera'
CAP_SCREEN = 'screen'
CAP_ORDER = (CAP_MIC, CAP_CAMERA, CAP_SCREEN)
CAP_LABELS = {
    CAP_MIC: 'Microphone',
    CAP_CAMERA: 'Camera',
    CAP_SCREEN: 'Screen',
}
CAP_SHORT_LABELS = {
    CAP_MIC: 'Mic',
    CAP_CAMERA: 'Camera',
    CAP_SCREEN: 'Screen',
}

RECENT_LINGER_SECONDS = 5.0
POPOVER_WIDTH = 320
TEST_HOOK_FILENAME = 'lumen-privacy-test.json'

_GENERIC_WRAPPERS = frozenset({
    'pacat', 'parec', 'parecord', 'paplay', 'python', 'python3', 'bash', 'sh',
    'dash', 'zsh', 'env', 'pw-record', 'pw-cat', 'gst-launch-1.0', 'gst-launch',
    'dbus-run-session', 'xdg-desktop-portal', 'xdg-desktop-portal-gtk',
    'xdg-desktop-portal-wlr', 'pipewire', 'wireplumber',
})
_GENERIC_APP_NAMES = frozenset({
    '', 'pacat', 'parec', 'parecord', 'pulseaudio', 'alsa plug-in',
    'alsa plug-in [pacat]', 'alsa plug-in [parec]', 'alsa plug-in [python3]',
    'pipewire', 'python', 'python3', 'bash', 'sh', 'unknown',
})
_BUILTIN_NAMES = {
    'lumencapture': 'Screenshots & Recording',
    'lumen-screencopy': 'Screenshots & Recording',
    'lumen-screencast': 'Screenshots & Recording',
    'org.lumenstep.capture': 'Screenshots & Recording',
    'org.lumenstep.casting': 'Screen Cast',
    'org.lumenstep.captions': 'Live Captions',
    'live-captions': 'Live Captions',
    'org.lumenstep.dictation': 'Voice Dictation',
    'lumenrecorder': 'Recorder',
    'org.lumenstep.recorder': 'Recorder',
    'lumencamera': 'Camera',
    'org.lumenstep.camera': 'Camera',
    # Both open the camera themselves for a photo as the account's picture.
    'lumenwelcome': 'Welcome',
    'org.lumenstep.welcome': 'Welcome',
    'lumensettings': 'System Settings',
    'org.lumenstep.settings': 'System Settings',
    'obs': 'OBS Studio',
    'com.obsproject.studio': 'OBS Studio',
    'wf-recorder': 'Screen Recorder',
    'wl-screenrec': 'Screen Recorder',
    'kooha': 'Kooha',
    'ffmpeg': 'FFmpeg',
    'firefox': 'Firefox',
    'firefox-esr': 'Firefox',
    'org.mozilla.firefox': 'Firefox',
    'chromium': 'Chromium',
    'google-chrome': 'Chrome',
    'chrome': 'Chrome',
    'cheese': 'Cheese',
    'zoom': 'Zoom',
    'discord': 'Discord',
    'slack': 'Slack',
    'teams': 'Teams',
}
_SCREEN_CAPTURE_BINS = frozenset({'wf-recorder', 'wl-screenrec', 'kooha', 'lumen-screencopy'})
# lumen-screencast records the screen to a file with --record. Without it, it
# feeds a cast, which Casting reports itself.
_RECORDER_BIN, _RECORDER_ARG = 'lumen-screencast', '--record'
# Programs that can record the screen. What they were started with decides.
_RECORDERS = _SCREEN_CAPTURE_BINS | {'ffmpeg', _RECORDER_BIN}
_SCREEN_FFMPEG_INPUTS = frozenset({'kmsgrab', 'x11grab', 'pipewire', 'screencopy', 'xcbgrab'})
_CAPTURE_BINARIES = frozenset({'lumencapture', 'lumen-screencopy'})


def _load_tokens() -> dict:
    here = Path(__file__).resolve().parent
    for path in (here / 'tokens.json', here.parent / 'docs/hig/tokens.json',
                 Path('/opt/lumen/tokens.json')):
        if path.is_file():
            try:
                return json.loads(path.read_text(encoding='utf-8'))
            except (OSError, ValueError):
                pass
    return {}


TOKENS = _load_tokens()


def _hex_to_rgb(raw: str, fallback: tuple[int, int, int]) -> tuple[int, int, int]:
    if isinstance(raw, str):
        s = raw.strip().lstrip('#')
        if len(s) == 6:
            try:
                return (int(s[0:2], 16), int(s[2:4], 16), int(s[4:6], 16))
            except ValueError:
                pass
    return fallback


_PALETTE = TOKENS.get('palette') or {}
SUCCESS_LIGHT = _hex_to_rgb((_PALETTE.get('light') or {}).get('success', ''), (18, 105, 68))
SUCCESS_DARK = _hex_to_rgb((_PALETTE.get('dark') or {}).get('success', ''), (115, 222, 173))


def is_reduced_motion(env=None) -> bool:
    if _ui_reduced_motion is not None and env is None:
        if _ui_reduced_motion():
            return True
    environ = os.environ if env is None else env
    if environ.get('LUMEN_REDUCED_MOTION', '').strip().lower() in ('yes', '1', 'true'):
        return True
    rt = environ.get('XDG_RUNTIME_DIR') or environ.get('LUMEN_RUN')  # As motion.flag().
    if rt and (Path(rt) / 'lumen-reduced-motion').exists():
        return True
    return False


def _sanitize_label(raw: str | None, fallback: str = 'Application', limit: int = 64) -> str:
    if not isinstance(raw, str):
        return fallback
    cleaned = ' '.join(''.join(ch for ch in raw if ord(ch) >= 0x20 and ord(ch) != 0x7f).split())
    if not cleaned:
        return fallback
    return cleaned[:limit].rstrip()


def _join_words(words: list[str]) -> str:
    if not words:
        return ''
    if len(words) == 1:
        return words[0]
    if len(words) == 2:
        return f'{words[0]} and {words[1]}'
    return ', '.join(words[:-1]) + f', and {words[-1]}'


def _slug(value: str) -> str:
    return re.sub(r'[^a-z0-9._-]+', '-', value.strip().lower()).strip('-') or 'application'


@dataclass(frozen=True)
class PrivacyAccess:
    capability: str
    app_id: str
    app_name: str
    icon_name: str = ''
    pid: int | None = None
    stream_id: str = ''
    controllable: bool = False
    stop_kind: str = ''
    stop_target: str = ''
    is_lumen_capture: bool = False


def _default_desktop_dirs() -> list[Path]:
    dirs: list[Path] = []
    xdg_data_home = os.environ.get('XDG_DATA_HOME')
    if xdg_data_home:
        dirs.append(Path(xdg_data_home) / 'applications')
    else:
        dirs.append(Path.home() / '.local/share/applications')
    dirs.extend([
        Path('/usr/lib/lumenstep/applications'),
        Path('/usr/local/share/applications'),
        Path('/usr/share/applications'),
    ])
    for entry in os.environ.get('XDG_DATA_DIRS', '').split(':'):
        if entry:
            p = Path(entry) / 'applications'
            if p not in dirs:
                dirs.append(p)
    return dirs


def _exec_basename(raw_exec: str) -> str:
    if not raw_exec:
        return ''
    try:
        tokens = shlex.split(raw_exec)
    except ValueError:
        tokens = raw_exec.split()
    for token in tokens:
        if token == 'env' or ('=' in token and not token.startswith('/')):
            continue
        return Path(token).name
    return ''


class DesktopAppResolver:
    """Resolve app IDs, binaries, and client names to human-readable .desktop entries."""

    def __init__(self, desktop_dirs: list[Path | str] | None = None):
        self._desktop_dirs = [Path(d) for d in desktop_dirs] if desktop_dirs is not None else _default_desktop_dirs()
        self._by_id: dict[str, tuple[str, str, str]] = {}
        self._by_wm: dict[str, tuple[str, str, str]] = {}
        self._by_bin: dict[str, tuple[str, str, str]] = {}
        self._loaded = False

    def reload(self) -> None:
        self._by_id.clear()
        self._by_wm.clear()
        self._by_bin.clear()
        for directory in self._desktop_dirs:
            if not directory.is_dir():
                continue
            try:
                entries = sorted(directory.glob('*.desktop'))
            except OSError:
                continue
            for path in entries:
                parser = configparser.ConfigParser(interpolation=None)
                try:
                    parser.read(path, encoding='utf-8')
                except (OSError, configparser.Error):
                    continue
                if not parser.has_section('Desktop Entry'):
                    continue
                sec = parser['Desktop Entry']
                name = _sanitize_label(sec.get('Name', ''), '')
                if not name:
                    continue
                icon = _sanitize_label(sec.get('Icon', ''), '', limit=128)
                stem = path.stem
                record = (stem, name, icon)
                self._by_id.setdefault(stem.casefold(), record)
                wm = _sanitize_label(sec.get('StartupWMClass', ''), '')
                if wm:
                    self._by_wm.setdefault(wm.casefold(), record)
                exe = _exec_basename(sec.get('Exec', ''))
                if exe and exe.casefold() not in _GENERIC_WRAPPERS:
                    self._by_bin.setdefault(exe.casefold(), record)
        self._loaded = True

    def _ensure(self) -> None:
        if not self._loaded:
            self.reload()

    def _lookup_key(self, key: str | None) -> tuple[str, str, str] | None:
        if not isinstance(key, str):
            return None
        clean = key.strip().removesuffix('.desktop')
        if not clean:
            return None
        cf = clean.casefold()
        if cf in self._by_id:
            return self._by_id[cf]
        if cf in self._by_wm:
            return self._by_wm[cf]
        return None

    def resolve(
        self,
        *,
        portal_app_id: str | None = None,
        app_id: str | None = None,
        binary: str | None = None,
        app_name: str | None = None,
        pid: int | None = None,
    ) -> tuple[str, str, str]:
        self._ensure()
        base_bin = Path(binary).name if isinstance(binary, str) and binary.strip() else ''
        bin_cf = base_bin.casefold()
        name_clean = _sanitize_label(app_name, '')
        name_cf = name_clean.casefold()

        # 1. portal_app_id -> .desktop lookup
        hit = self._lookup_key(portal_app_id)
        if hit:
            return hit
        # 2. application.id -> .desktop lookup
        hit = self._lookup_key(app_id)
        if hit:
            return hit
        # 3. non-generic binary -> .desktop lookup
        if bin_cf and bin_cf not in _GENERIC_WRAPPERS:
            if bin_cf in self._by_bin:
                return self._by_bin[bin_cf]
            hit = self._lookup_key(base_bin)
            if hit:
                return hit
        # 4. meaningful application name
        if name_clean and name_cf not in _GENERIC_APP_NAMES:
            if name_cf in self._by_id:
                return self._by_id[name_cf]
            if name_cf in _BUILTIN_NAMES:
                resolved_name = _BUILTIN_NAMES[name_cf]
                return (_slug(resolved_name), resolved_name, '')
            canonical_id = (
                (portal_app_id or '').strip().removesuffix('.desktop')
                or (app_id or '').strip().removesuffix('.desktop')
                or _slug(name_clean)
            )
            icon_out = ''
            if canonical_id.startswith('userapp.'):
                rt = os.environ.get('LUMEN_RUN') or os.environ.get('XDG_RUNTIME_DIR')
                if rt:
                    cand_svg = Path(rt) / 'lumen-userapp-icons' / f'{canonical_id}.svg'
                    if cand_svg.is_file():
                        icon_out = str(cand_svg)
            return (canonical_id, name_clean, icon_out)
        # 5. friendly built-in fallback map / title-cased non-generic binary
        for candidate in (portal_app_id, app_id, base_bin):
            if not isinstance(candidate, str) or not candidate.strip():
                continue
            cf = candidate.strip().removesuffix('.desktop').casefold()
            if cf in _BUILTIN_NAMES:
                friendly = _BUILTIN_NAMES[cf]
                return (cf, friendly, '')
        if base_bin and bin_cf not in _GENERIC_WRAPPERS:
            pretty = base_bin.replace('-', ' ').replace('_', ' ').strip()
            if pretty:
                return (_slug(base_bin), pretty[:1].upper() + pretty[1:], '')
        if portal_app_id and portal_app_id.strip():
            raw_id = portal_app_id.strip().removesuffix('.desktop')
            tail = raw_id.rsplit('.', 1)[-1]
            if tail and not tail.isdigit():
                return (raw_id, tail[:1].upper() + tail[1:], '')
        if app_id and app_id.strip():
            raw_id = app_id.strip().removesuffix('.desktop')
            tail = raw_id.rsplit('.', 1)[-1]
            if tail and not tail.isdigit():
                return (raw_id, tail[:1].upper() + tail[1:], '')
        # 6. last resort
        return ('application', 'Application', '')


# ---------------------------------------------------------------------------
# Pure probe & parsing helpers
# ---------------------------------------------------------------------------

def is_monitor_source(src: dict) -> bool:
    if not isinstance(src, dict):
        return False
    name = src.get('name') or ''
    if isinstance(name, str) and name.endswith('.monitor'):
        return True
    if media.is_monitor(dict(src, name=name)):
        return True
    monitor_source = src.get('monitor_source')
    if isinstance(monitor_source, str) and monitor_source.strip():
        return True
    return False


def is_internal_peak_stream(source_output: dict) -> bool:
    if not isinstance(source_output, dict):
        return False
    resample = str(source_output.get('resample_method') or '').strip().lower()
    if resample == 'peaks':
        return True
    props = source_output.get('properties') or {}
    binary = Path(str(props.get('application.process.binary') or '')).name.lower()
    app_name = str(props.get('application.name') or '').strip()
    media_name = str(props.get('media.name') or '').strip().lower()
    if binary == 'mic-peak' or app_name == 'LumenStep Microphone Test':
        return True
    if media_name in ('peak detect', 'test microphone', 'peak-detect'):
        return True
    if 'pavucontrol' in binary and 'peak' in media_name:
        return True
    return False


def _parse_int(value) -> int | None:
    if isinstance(value, bool):
        return None
    if isinstance(value, int):
        return value
    if isinstance(value, str) and value.strip().isdigit():
        return int(value.strip())
    return None


def _is_capture_identity(pid: int | None, binary: str, app_name: str, app_id: str, capture_pids: set[int]) -> bool:
    if pid is not None and pid in capture_pids:
        return True
    b = Path(binary or '').name.lower()
    if b in _CAPTURE_BINARIES:
        return True
    aid = (app_id or '').lower()
    if aid in ('org.lumenstep.capture', 'lumencapture'):
        return True
    if (app_name or '').strip().lower() == 'lumencapture':
        return True
    return False


def parse_pulse_source_outputs(
    sources: list[dict],
    source_outputs: list[dict],
    *,
    resolver: DesktopAppResolver,
    default_source: str = '',
    capture_pids=(),
) -> tuple[list[PrivacyAccess], bool, bool]:
    """Parse PulseAudio/PipeWire sources and source-outputs JSON.

    Returns (accesses, mic_muted, mic_available).
    """
    capture_set = {int(p) for p in capture_pids if _parse_int(p) is not None}
    source_by_index: dict[int, dict] = {}
    mic_sources: list[dict] = []
    for src in sources or ():
        if not isinstance(src, dict):
            continue
        idx = _parse_int(src.get('index'))
        if idx is not None:
            source_by_index[idx] = src
        if not is_monitor_source(src):
            mic_sources.append(src)

    mic_available = bool(mic_sources)
    selected_src = None
    if default_source:
        selected_src = next((s for s in mic_sources if s.get('name') == default_source), None)
    if selected_src is None and mic_sources:
        selected_src = next((s for s in mic_sources if str(s.get('state', '')).upper() == 'RUNNING'), mic_sources[0])
    mic_muted = bool(selected_src.get('mute')) if selected_src else False

    accesses: list[PrivacyAccess] = []
    for item in source_outputs or ():
        if not isinstance(item, dict):
            continue
        if item.get('corked') is True:
            continue
        if is_internal_peak_stream(item):
            continue
        src_idx = _parse_int(item.get('source'))
        src = source_by_index.get(src_idx) if src_idx is not None else None
        if src is not None and is_monitor_source(src):
            continue
        props = item.get('properties') or {}
        if not isinstance(props, dict):
            props = {}
        pid = _parse_int(props.get('application.process.id'))
        binary = str(props.get('application.process.binary') or '')
        portal_app_id = str(props.get('pipewire.access.portal.app_id') or '')
        app_id_prop = str(props.get('application.id') or props.get('application.icon_name') or '')
        app_name_prop = str(props.get('application.name') or '')
        app_id, app_name, icon_name = resolver.resolve(
            portal_app_id=portal_app_id,
            app_id=app_id_prop,
            binary=binary,
            app_name=app_name_prop,
            pid=pid,
        )
        stream_id = f"pa:{item.get('index', pid or 0)}"
        is_cap = _is_capture_identity(pid, binary, app_name_prop, app_id, capture_set)
        accesses.append(PrivacyAccess(
            capability=CAP_MIC,
            app_id=app_id,
            app_name=app_name,
            icon_name=icon_name,
            pid=pid,
            stream_id=stream_id,
            controllable=False,
            is_lumen_capture=is_cap,
        ))
    return accesses, mic_muted, mic_available


def discover_camera_nodes(
    sysfs_root: str | Path = '/sys/class/video4linux',
    dev_root: str | Path = '/dev',
) -> dict[str, str]:
    """Return {device_path: clean_name} for primary non-IR V4L2 camera capture nodes."""
    root = Path(sysfs_root)
    if not root.is_dir():
        return {}
    dev_dir = Path(dev_root)

    def sort_key(path: Path):
        m = re.fullmatch(r'video(\d+)', path.name)
        return (int(m.group(1)), path.name) if m else (10**9, path.name)

    nodes: dict[str, str] = {}
    try:
        entries = sorted(root.iterdir(), key=sort_key)
    except OSError:
        return {}
    for entry in entries:
        if not re.fullmatch(r'video\d+', entry.name):
            continue
        try:
            idx_text = (entry / 'index').read_text(encoding='utf-8').strip()
            if idx_text.isdigit() and int(idx_text) != 0:
                continue
        except OSError:
            pass
        raw_name = media._read_sysfs_text(entry / 'name') or entry.name
        if media.is_ir_webcam_node(entry):
            continue
        dev_path = str(dev_dir / entry.name)
        nodes[dev_path] = media.clean_webcam_name(raw_name) or entry.name
    return nodes


def _proc_exe(proc_pid_dir: Path) -> str:
    try:
        return os.readlink(proc_pid_dir / 'exe')
    except OSError:
        return ''


def _read_proc_identity(proc_pid_dir: Path) -> tuple[str, list[str]]:
    comm = ''
    argv: list[str] = []
    try:
        comm = (proc_pid_dir / 'comm').read_text(encoding='utf-8', errors='replace').strip()
    except OSError:
        pass
    try:
        raw = (proc_pid_dir / 'cmdline').read_bytes()
        argv = [part.decode('utf-8', 'replace') for part in raw.split(b'\0') if part]
    except OSError:
        pass
    return comm, argv


def probe_v4l2_camera_users(
    sysfs_root: str | Path = '/sys/class/video4linux',
    dev_root: str | Path = '/dev',
    proc_root: str | Path = '/proc',
    *,
    resolver: DesktopAppResolver,
    own_pids=(),
    capture_pids=(),
) -> list[PrivacyAccess]:
    """Scan /proc/<pid>/fd for open non-IR V4L2 camera devices."""
    camera_nodes = discover_camera_nodes(sysfs_root, dev_root)
    if not camera_nodes:
        return []
    proc_dir = Path(proc_root)
    if not proc_dir.is_dir():
        return []
    own_set = {int(p) for p in own_pids if _parse_int(p) is not None}
    capture_set = {int(p) for p in capture_pids if _parse_int(p) is not None}
    accesses: list[PrivacyAccess] = []
    seen_pid_dev: set[tuple[int, str]] = set()
    try:
        entries = list(proc_dir.iterdir())
    except OSError:
        return []
    for entry in entries:
        if not entry.name.isdigit():
            continue
        pid = int(entry.name)
        if pid in own_set:
            continue
        # Avoid allocating a Path and DirEntry for every open descriptor.
        fd_dir = str(entry / 'fd')
        try:
            fds = os.listdir(fd_dir)
        except OSError:
            continue
        for fd in fds:
            try:
                target = os.readlink(f'{fd_dir}/{fd}')
            except OSError:
                continue
            target_clean = target.removesuffix(' (deleted)')
            if target_clean not in camera_nodes:
                continue
            if (pid, target_clean) in seen_pid_dev:
                continue
            seen_pid_dev.add((pid, target_clean))
            exe = _proc_exe(entry)
            comm, argv = _read_proc_identity(entry)
            binary = Path(exe).name if exe else (Path(argv[0]).name if argv else comm)
            app_id, app_name, icon_name = resolver.resolve(
                binary=binary,
                app_name=comm,
                pid=pid,
            )
            is_cap = _is_capture_identity(pid, binary, comm, app_id, capture_set)
            accesses.append(PrivacyAccess(
                capability=CAP_CAMERA,
                app_id=app_id,
                app_name=app_name,
                icon_name=icon_name,
                pid=pid,
                stream_id=f'v4l2:{pid}:{target_clean}',
                controllable=False,
                is_lumen_capture=is_cap,
            ))
    return accesses


def parse_pipewire_nodes(
    pw_objects: list[dict],
    *,
    resolver: DesktopAppResolver,
    capture_pids=(),
) -> list[PrivacyAccess]:
    """Parse pw-dump JSON objects for running PipeWire video capture/screencast streams."""
    if not isinstance(pw_objects, list):
        return []
    capture_set = {int(p) for p in capture_pids if _parse_int(p) is not None}
    accesses: list[PrivacyAccess] = []
    for obj in pw_objects:
        if not isinstance(obj, dict) or obj.get('type') != 'PipeWire:Interface:Node':
            continue
        info = obj.get('info') or {}
        if not isinstance(info, dict):
            continue
        if str(info.get('state') or '').lower() != 'running':
            continue
        props = info.get('props') or {}
        if not isinstance(props, dict):
            continue
        media_class = str(props.get('media.class') or '')
        if media_class != 'Stream/Input/Video':
            continue
        node_id = _parse_int(obj.get('id'))
        role = str(props.get('media.role') or '').lower()
        combined = ' '.join([
            str(props.get('node.name') or ''),
            str(props.get('media.name') or ''),
            str(props.get('node.description') or ''),
            str(props.get('application.name') or ''),
        ]).lower()
        if media.is_ir_camera(combined) and 'screen' not in combined and role != 'screen':
            continue
        is_screen = (
            role == 'screen'
            or 'screencast' in combined
            or 'xdg-desktop-portal' in combined
            or 'desktop-capture' in combined
            or 'screen' in combined
        )
        pid = _parse_int(props.get('application.process.id'))
        binary = str(props.get('application.process.binary') or '')
        portal_app_id = str(props.get('pipewire.access.portal.app_id') or '')
        app_id_prop = str(props.get('application.id') or props.get('application.icon_name') or '')
        app_name_prop = str(props.get('application.name') or '')
        app_id, app_name, icon_name = resolver.resolve(
            portal_app_id=portal_app_id,
            app_id=app_id_prop,
            binary=binary,
            app_name=app_name_prop,
            pid=pid,
        )
        # A portal stream is never our raw screencopy helper, regardless of app name.
        is_cap = not is_screen and _is_capture_identity(pid, binary, app_name_prop, app_id, capture_set)
        cap = CAP_SCREEN if is_screen else CAP_CAMERA
        accesses.append(PrivacyAccess(
            capability=cap,
            app_id=app_id,
            app_name=app_name,
            icon_name=icon_name,
            pid=pid,
            stream_id=f'pw:{node_id if node_id is not None else 0}:{cap}',
            controllable=bool(is_screen and node_id is not None),
            stop_kind='pipewire' if (is_screen and node_id is not None) else '',
            stop_target=str(node_id) if (is_screen and node_id is not None) else '',
            is_lumen_capture=is_cap,
        ))
    return accesses


def probe_screen_capture_processes(
    proc_root: str | Path = '/proc',
    *,
    resolver: DesktopAppResolver,
    own_pids=(),
    capture_pids=(),
) -> list[PrivacyAccess]:
    """Detect active external screen-capture CLI processes (wf-recorder, wl-screenrec, ffmpeg)."""
    proc_dir = Path(proc_root)
    if not proc_dir.is_dir():
        return []
    own_set = {int(p) for p in own_pids if _parse_int(p) is not None}
    capture_set = {int(p) for p in capture_pids if _parse_int(p) is not None}
    accesses: list[PrivacyAccess] = []
    found = processes.running(_RECORDERS, proc_dir)
    try:
        entries = list(proc_dir.iterdir()) if found is None else [proc_dir / pid for pid in found]
    except OSError:
        return []
    for entry in entries:
        if not entry.name.isdigit():
            continue
        pid = int(entry.name)
        if pid in own_set:
            continue
        # Most processes can be ruled out without reading their arguments.
        # Protected or missing exe links still need the argv[0] fallback.
        exe = _proc_exe(entry)
        name = os.path.basename(exe).casefold()
        if exe and name not in _RECORDERS:
            continue
        comm, argv = _read_proc_identity(entry)
        if not argv:
            continue
        binary = Path(exe).name if exe else Path(argv[0]).name
        bin_cf = binary.casefold()
        matched = bin_cf in _SCREEN_CAPTURE_BINS or (bin_cf == _RECORDER_BIN and _RECORDER_ARG in argv)
        if not matched and bin_cf == 'ffmpeg':
            for idx, arg in enumerate(argv[:-1]):
                if arg == '-f' and argv[idx + 1].strip().lower() in _SCREEN_FFMPEG_INPUTS:
                    matched = True
                    break
        if not matched:
            continue
        # The kernel keeps fifteen letters of a program's name. The file has them all.
        app_id, app_name, icon_name = resolver.resolve(
            binary=binary, app_name=binary if comm and binary.startswith(comm) else comm, pid=pid)
        is_cap = pid in capture_set
        accesses.append(PrivacyAccess(
            capability=CAP_SCREEN,
            app_id=app_id,
            app_name=app_name,
            icon_name=icon_name,
            pid=pid,
            stream_id=f'proc:{pid}:screen',
            controllable=True,
            stop_kind='pid',
            stop_target=str(pid),
            is_lumen_capture=is_cap,
        ))
    return accesses


def probe_runtime_sharing_marker(
    runtime_dir: str | Path | None,
    *,
    resolver: DesktopAppResolver,
) -> list[PrivacyAccess]:
    """Read optional $LUMEN_RUN/sharing marker file."""
    if not runtime_dir:
        return []
    path = Path(runtime_dir) / 'sharing'
    if not path.exists():
        return []
    app_id_hint = ''
    app_name_hint = ''
    controllable = True
    try:
        raw = path.read_text(encoding='utf-8', errors='replace').strip()
    except OSError:
        raw = ''
    if raw:
        try:
            parsed = json.loads(raw)
            if isinstance(parsed, dict):
                app_id_hint = str(parsed.get('app_id') or '')
                app_name_hint = str(parsed.get('app') or parsed.get('app_name') or '')
                if 'controllable' in parsed:
                    controllable = bool(parsed['controllable'])
        except ValueError:
            app_name_hint = _sanitize_label(raw.splitlines()[0], '')
    app_id, app_name, icon_name = resolver.resolve(
        app_id=app_id_hint,
        app_name=app_name_hint or 'Screen Sharing',
    )
    return [PrivacyAccess(
        capability=CAP_SCREEN,
        app_id=app_id,
        app_name=app_name,
        icon_name=icon_name,
        stream_id=f'marker:{path}',
        controllable=controllable,
        stop_kind='marker',
        stop_target=str(path),
    )]


# Microphone leases that apps publish in $LUMEN_RUN, with the identity to use when one is not stated.
MIC_MARKERS = {
    'lumen-recorder-mic.json': ('org.lumenstep.recorder', 'Recorder'),
    'lumen-assistant-mic.json': ('org.lumenstep.assistant', 'Assistant'),
}


def probe_runtime_mic_marker(
    runtime_dir: str | Path | None,
    *,
    resolver: DesktopAppResolver,
) -> list[PrivacyAccess]:
    """Read the optional microphone lease files listed in MIC_MARKERS."""
    accesses = []
    for filename, (default_id, default_name) in MIC_MARKERS.items() if runtime_dir else ():
        path = Path(runtime_dir) / filename
        try:
            parsed = json.loads(path.read_text(encoding='utf-8'))
        except (OSError, ValueError):
            continue
        if not isinstance(parsed, dict):
            continue
        pid = _parse_int(parsed.get('pid'))
        if pid is not None and pid > 0:
            try:
                os.kill(pid, 0)
            except OSError:
                continue
        app_id, app_name, icon_name = resolver.resolve(
            app_id=str(parsed.get('app_id') or default_id),
            app_name=str(parsed.get('app_name') or default_name),
            pid=pid,
        )
        accesses.append(PrivacyAccess(
            capability=CAP_MIC,
            app_id=app_id,
            app_name=app_name,
            icon_name=icon_name,
            pid=pid,
            stream_id=f'mic-lease:{path}',
            controllable=False,
        ))
    return accesses


def probe_test_hook(
    runtime_dir: str | Path | None,
    *,
    resolver: DesktopAppResolver,
    enabled: bool = False,
) -> list[PrivacyAccess]:
    """Load deterministic test streams when LUMEN_PRIVACY_TEST=1."""
    if not enabled or not runtime_dir:
        return []
    path = Path(runtime_dir) / TEST_HOOK_FILENAME
    if not path.is_file():
        return []
    try:
        data = json.loads(path.read_text(encoding='utf-8'))
    except (OSError, ValueError):
        return []
    items = data.get('streams') if isinstance(data, dict) else None
    if not isinstance(items, list):
        return []
    accesses: list[PrivacyAccess] = []
    for idx, entry in enumerate(items):
        if not isinstance(entry, dict):
            continue
        cap = str(entry.get('capability') or '').lower()
        if cap not in CAP_ORDER:
            continue
        app_id_hint = str(entry.get('app_id') or '')
        app_name_hint = str(entry.get('app_name') or '')
        app_id, app_name, icon_name = resolver.resolve(
            app_id=app_id_hint,
            app_name=app_name_hint,
            pid=_parse_int(entry.get('pid')),
        )
        stream_id = str(entry.get('stream_id') or f'hook:{idx}:{cap}')
        controllable = bool(entry.get('controllable', cap == CAP_SCREEN))
        accesses.append(PrivacyAccess(
            capability=cap,
            app_id=app_id,
            app_name=app_name,
            icon_name=icon_name,
            pid=_parse_int(entry.get('pid')),
            stream_id=stream_id,
            controllable=controllable,
            stop_kind='hook' if controllable else '',
            stop_target=stream_id if controllable else '',
            is_lumen_capture=bool(entry.get('is_lumen_capture', False)),
        ))
    return accesses


# ---------------------------------------------------------------------------
# Stateful tracker with 5-second recent-access linger
# ---------------------------------------------------------------------------

def _group_by_app(items: list[dict]) -> list[dict]:
    grouped: dict[str, dict] = {}
    for item in items:
        key = item['app_id']
        entry = grouped.get(key)
        if entry is None:
            entry = {
                'app_id': key,
                'app_name': item['app_name'],
                'icon_name': item.get('icon_name', ''),
                'caps': [],
                'controllable': False,
                'ended_at': item.get('ended_at'),
            }
            grouped[key] = entry
        cap = item['capability']
        if cap not in entry['caps']:
            entry['caps'].append(cap)
        if item.get('controllable'):
            entry['controllable'] = True
        if item.get('ended_at') is not None:
            prev = entry['ended_at']
            entry['ended_at'] = max(prev, item['ended_at']) if prev is not None else item['ended_at']
    ordered = []
    for entry in grouped.values():
        entry['caps'] = [c for c in CAP_ORDER if c in entry['caps']]
        ordered.append(entry)
    ordered.sort(key=lambda e: e['app_name'].casefold())
    return ordered


def format_accessible_label(snapshot: dict) -> str:
    """Format the HIG-specified AT-SPI accessible label for the panel pill."""
    mode = snapshot.get('mode', 'hidden')
    if mode == 'active':
        parts = []
        for app in snapshot.get('active_apps') or ():
            cap_words = [CAP_LABELS[c] for c in app['caps'] if c in CAP_LABELS]
            if cap_words:
                parts.append(f"{app['app_name']} using {_join_words(cap_words)}")
        if parts:
            return 'Privacy: ' + '; '.join(parts)
        return 'Privacy indicator active'
    if mode == 'recent':
        recent_apps = snapshot.get('recent_apps') or ()
        if len(recent_apps) == 1:
            app = recent_apps[0]
            cap_words = [CAP_LABELS[c] for c in app['caps'] if c in CAP_LABELS]
            if cap_words:
                return f"Privacy: {_join_words(cap_words)} used recently by {app['app_name']}"
        parts = []
        for app in recent_apps:
            cap_words = [CAP_LABELS[c] for c in app['caps'] if c in CAP_LABELS]
            if cap_words:
                parts.append(f"{_join_words(cap_words)} used recently by {app['app_name']}")
        if parts:
            return 'Privacy: ' + '; '.join(parts)
        return 'Privacy: Used recently'
    return 'Privacy indicator'


def format_pill_text(mode: str, caps: list[str], *, compact: bool = False) -> str:
    if compact or not caps:
        return ''
    if mode == 'recent':
        return 'Recent'
    if len(caps) == 1:
        return CAP_SHORT_LABELS.get(caps[0], '')
    if len(caps) == 2:
        return ' · '.join(CAP_SHORT_LABELS.get(c, c) for c in caps)
    return f'{len(caps)} active'


class PrivacyTracker:
    """Pure state machine tracking active streams and a 5-second recent-access linger."""

    def __init__(self, linger_seconds: float = RECENT_LINGER_SECONDS, clock=time.monotonic):
        self.linger_seconds = float(linger_seconds)
        self.clock = clock
        self._active: dict[tuple[str, str], PrivacyAccess] = {}
        self._recent: dict[tuple[str, str], dict] = {}
        self._snapshot: dict = {
            'mode': 'hidden',
            'visible': False,
            'active_caps': [],
            'recent_caps': [],
            'active_apps': [],
            'recent_apps': [],
            'active_streams': [],
            'screen_sharing': False,
            'can_stop_sharing': False,
            'mic_muted': False,
            'mic_available': False,
            'show_mic_mute': False,
            'next_expiry_delay': None,
            'updated_at': 0.0,
        }
        self._snapshot['accessible_label'] = format_accessible_label(self._snapshot)

    def update(
        self,
        active_accesses: list[PrivacyAccess],
        *,
        now: float | None = None,
        suppress_lumen_capture: bool = False,
        mic_muted: bool = False,
        mic_available: bool = False,
    ) -> dict:
        ts = self.clock() if now is None else float(now)
        filtered = [
            item for item in (active_accesses or ())
            if not (suppress_lumen_capture and item.is_lumen_capture)
        ]

        next_active: dict[tuple[str, str], PrivacyAccess] = {}
        for item in filtered:
            key = (item.app_id, item.capability)
            existing = next_active.get(key)
            if existing is None or (item.controllable and not existing.controllable):
                next_active[key] = item

        # Move disappeared active streams into recent linger.
        for key, prev in self._active.items():
            if key not in next_active:
                self._recent[key] = {
                    'app_id': prev.app_id,
                    'app_name': prev.app_name,
                    'icon_name': prev.icon_name,
                    'capability': prev.capability,
                    'ended_at': ts,
                }

        # Re-activated streams cancel recent linger immediately.
        for key in next_active:
            self._recent.pop(key, None)

        # Evict expired recent entries.
        expired_keys = [
            key for key, entry in self._recent.items()
            if (ts - entry['ended_at']) >= self.linger_seconds
        ]
        for key in expired_keys:
            self._recent.pop(key, None)

        self._active = next_active

        active_items = [
            {
                'app_id': item.app_id,
                'app_name': item.app_name,
                'icon_name': item.icon_name,
                'capability': item.capability,
                'controllable': item.controllable,
            }
            for item in next_active.values()
        ]
        recent_items = list(self._recent.values())

        active_caps = [c for c in CAP_ORDER if any(i['capability'] == c for i in active_items)]
        recent_caps = [c for c in CAP_ORDER if any(i['capability'] == c for i in recent_items)]
        active_apps = _group_by_app(active_items)
        recent_apps = _group_by_app(recent_items)

        if active_caps:
            mode = 'active'
        elif recent_caps:
            mode = 'recent'
        else:
            mode = 'hidden'

        next_expiry_delay = None
        if self._recent:
            remaining = [max(0.0, self.linger_seconds - (ts - e['ended_at'])) for e in self._recent.values()]
            next_expiry_delay = min(remaining)

        screen_sharing = CAP_SCREEN in active_caps
        can_stop_sharing = any(
            item.capability == CAP_SCREEN and item.controllable
            for item in next_active.values()
        )
        show_mic_mute = (CAP_MIC in active_caps) or (CAP_MIC in recent_caps) or bool(mic_muted and mic_available)

        snap = {
            'mode': mode,
            'visible': mode != 'hidden',
            'active_caps': active_caps,
            'recent_caps': recent_caps,
            'active_apps': active_apps,
            'recent_apps': recent_apps,
            'active_streams': list(filtered),
            'screen_sharing': screen_sharing,
            'can_stop_sharing': can_stop_sharing,
            'mic_muted': bool(mic_muted),
            'mic_available': bool(mic_available),
            'show_mic_mute': bool(show_mic_mute),
            'next_expiry_delay': next_expiry_delay,
            'updated_at': ts,
        }
        snap['accessible_label'] = format_accessible_label(snap)
        self._snapshot = snap
        return snap

    @property
    def snapshot(self) -> dict:
        return self._snapshot


def build_panel_model(snapshot: dict, *, reduced_motion: bool = False) -> dict:
    mode = snapshot.get('mode', 'hidden')
    caps = list(snapshot.get('active_caps') if mode == 'active' else snapshot.get('recent_caps') or ())
    return {
        'visible': bool(snapshot.get('visible', False)),
        'mode': mode,
        'caps': caps,
        'activeCaps': list(snapshot.get('active_caps') or ()),
        'recentCaps': list(snapshot.get('recent_caps') or ()),
        'micMuted': bool(snapshot.get('mic_muted', False)),
        'micAvailable': bool(snapshot.get('mic_available', False)),
        'screenSharing': bool(snapshot.get('screen_sharing', False)),
        'canStopSharing': bool(snapshot.get('can_stop_sharing', False)),
        'pillText': format_pill_text(mode, caps, compact=False),
        'accessibleLabel': snapshot.get('accessible_label') or format_accessible_label(snapshot),
        'reducedMotion': bool(reduced_motion),
    }


def build_popover_state(snapshot: dict, *, reduced_motion: bool = False, private_content: str = '') -> dict:
    now = float(snapshot.get('updated_at') or 0.0)
    mode = snapshot.get('mode', 'hidden')
    active_apps = [
        {
            'appId': app['app_id'],
            'appName': app['app_name'],
            'caps': list(app['caps']),
            'capLabels': [CAP_LABELS[c] for c in app['caps'] if c in CAP_LABELS],
            'controllable': bool(app.get('controllable', False)),
            'muted': bool(snapshot.get('mic_muted', False) and CAP_MIC in app['caps']),
        }
        for app in (snapshot.get('active_apps') or ())
    ]
    recent_apps = [
        {
            'appId': app['app_id'],
            'appName': app['app_name'],
            'caps': list(app['caps']),
            'capLabels': [CAP_LABELS[c] for c in app['caps'] if c in CAP_LABELS],
            'secondsAgo': max(0, int(round(now - app['ended_at']))) if app.get('ended_at') is not None else 0,
        }
        for app in (snapshot.get('recent_apps') or ())
    ]
    return {
        'mode': mode,
        'visible': bool(snapshot.get('visible', False)),
        'activeCaps': list(snapshot.get('active_caps') or ()),
        'recentCaps': list(snapshot.get('recent_caps') or ()),
        'activeApps': active_apps,
        'recentApps': recent_apps,
        'micMuted': bool(snapshot.get('mic_muted', False)),
        'micAvailable': bool(snapshot.get('mic_available', False)),
        'showMicMute': bool(snapshot.get('show_mic_mute', False)),
        'screenSharing': bool(snapshot.get('screen_sharing', False)),
        'canStopSharing': bool(snapshot.get('can_stop_sharing', False)),
        'privateContent': private_content,
        'accessibleLabel': snapshot.get('accessible_label') or format_accessible_label(snapshot),
        'reducedMotion': bool(reduced_motion),
    }


# ---------------------------------------------------------------------------
# System probe backend (injectable/mockable for unit & integration tests)
# ---------------------------------------------------------------------------

class SystemProbeBackend:
    """Non-blocking probe implementation using pactl, sysfs V4L2, /proc, pw-dump, and markers."""

    def __init__(self, runtime_dir: Path | None = None, resolver: DesktopAppResolver | None = None,
                 *, pulse=None):
        raw_rt = os.environ.get('LUMEN_RUN') or os.environ.get('XDG_RUNTIME_DIR')
        self.runtime_dir = Path(runtime_dir) if runtime_dir is not None else (Path(raw_rt) if raw_rt else None)
        self.resolver = resolver or DesktopAppResolver()
        self.test_hook_enabled = os.environ.get('LUMEN_PRIVACY_TEST') == '1'
        self._has_pactl = shutil.which('pactl') is not None
        self.pulse = pulse or media.PulseQueries()
        self._has_pw_dump = shutil.which('pw-dump') is not None
        self._default_source = ''
        self.pipewire = self.cameras = None  # Set while something says when these change.
        self._cameras_changed = True
        self._camera_users: list[PrivacyAccess] = []

    def watch(self, changed) -> None:
        """Call `changed` from any thread when a stream or camera starts or stops."""
        def camera():
            self._cameras_changed = True
            changed()

        if self._has_pw_dump:
            self.pipewire = PipeWireWatch(changed)
        self.cameras = CameraWatch(camera)

    def stop(self) -> None:
        for watch in (self.pipewire, self.cameras):
            if watch is not None:
                watch.stop()

    def _camera_accesses(self, own_pids, capture_pids) -> list[PrivacyAccess]:
        """Looking through every open file takes a while. Do it when a camera was used."""
        live = self.cameras is not None and self.cameras.live
        if self._cameras_changed or self._camera_users or not live:
            self._cameras_changed = False
            self._camera_users = probe_v4l2_camera_users(
                resolver=self.resolver, own_pids=own_pids, capture_pids=capture_pids)
        return self._camera_users

    def _run_json(self, *args, timeout: float = 1.5):
        try:
            raw = subprocess.check_output(
                args,
                text=True,
                errors='replace',
                timeout=timeout,
                stderr=subprocess.DEVNULL,
                env=dict(os.environ, LC_ALL='C.UTF-8', NO_COLOR='1'),
            )
            return json.loads(raw)
        except (OSError, subprocess.SubprocessError, ValueError):
            return None

    def _pulse_status(self, capture_pids):
        try:
            sources = json.loads(self.pulse.read('pactl', '--format=json', 'list', 'sources', timeout=1.5))
        except (OSError, subprocess.SubprocessError, ValueError):
            # No server (common in Preview). Don't launch two more clients.
            return [], False, False
        try:
            outputs = json.loads(self.pulse.read('pactl', '--format=json', 'list', 'source-outputs', timeout=1.5))
        except (OSError, subprocess.SubprocessError, ValueError):
            outputs = []
        try:
            default = self.pulse.read('pactl', 'get-default-source', timeout=1.5)
        except (OSError, subprocess.SubprocessError):
            default = ''
        if default and not default.endswith('.monitor'):
            self._default_source = default
        return parse_pulse_source_outputs(
            sources if isinstance(sources, list) else [],
            outputs if isinstance(outputs, list) else [],
            resolver=self.resolver, default_source=default, capture_pids=capture_pids,
        )

    def _capture_pids(self, desktop) -> set[int]:
        pids: set[int] = set()
        capture = getattr(desktop, 'capture', None)
        if capture is None:
            return pids
        for attr in ('screencopy_proc', 'ffmpeg_proc', 'webcam_proc', 'process'):
            proc = getattr(capture, attr, None)
            if proc is not None and getattr(proc, 'poll', lambda: 1)() is None:
                pid = getattr(proc, 'pid', None)
                if isinstance(pid, int):
                    pids.add(pid)
        return pids

    def probe(self, desktop=None) -> dict:
        own_pids = {os.getpid()}
        capture_pids = self._capture_pids(desktop)
        accesses: list[PrivacyAccess] = []
        mic_muted = False
        mic_available = False

        if self._has_pactl:
            pa_accesses, mic_muted, mic_available = self._pulse_status(capture_pids)
            accesses.extend(pa_accesses)

        accesses.extend(self._camera_accesses(own_pids, capture_pids))

        pw_objects = None
        if self._has_pw_dump:
            pw_objects = self.pipewire.objects() if self.pipewire is not None else None
            if pw_objects is None:
                pw_objects = self._run_json('pw-dump')
            if isinstance(pw_objects, list):
                accesses.extend(parse_pipewire_nodes(
                    pw_objects,
                    resolver=self.resolver,
                    capture_pids=capture_pids,
                ))

        accesses.extend(probe_screen_capture_processes(
            resolver=self.resolver,
            own_pids=own_pids,
            capture_pids=capture_pids,
        ))
        accesses.extend(probe_runtime_sharing_marker(
            self.runtime_dir,
            resolver=self.resolver,
        ))
        accesses.extend(probe_runtime_mic_marker(
            self.runtime_dir,
            resolver=self.resolver,
        ))
        if self.test_hook_enabled:
            accesses.extend(probe_test_hook(
                self.runtime_dir,
                resolver=self.resolver,
                enabled=True,
            ))

        capture = getattr(desktop, 'capture', None)
        suppress_capture = bool(capture is not None and getattr(capture, 'state', 'idle') == 'recording')
        return {
            'accesses': accesses,
            'screen_probe_ok': isinstance(pw_objects, list) or not (
                Path(os.getenv('XDG_RUNTIME_DIR', '/run')) / 'pipewire-0').exists(),
            'mic_muted': mic_muted,
            'mic_available': mic_available,
            'suppress_lumen_capture': suppress_capture,
        }

    def set_mic_mute(self, muted: bool) -> bool:
        if not self._has_pactl:
            return False
        target = self._default_source or '@DEFAULT_SOURCE@'
        try:
            default_now = media.command('pactl', 'get-default-source', timeout=1.5)
        except (OSError, subprocess.SubprocessError):
            default_now = ''
        if default_now and not default_now.endswith('.monitor'):
            target = default_now
            self._default_source = default_now
        try:
            subprocess.check_call(
                ['pactl', 'set-source-mute', target, '1' if muted else '0'],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                timeout=2.0,
            )
            return True
        except (OSError, subprocess.SubprocessError):
            return False
        finally:
            self.pulse.invalidate()

    def stop_sharing(self, streams: list[PrivacyAccess], desktop=None) -> bool:
        stopped_any = False
        capture = getattr(desktop, 'capture', None)
        if capture is not None and getattr(capture, 'state', 'idle') in ('recording', 'paused'):
            capture.stop_recording()
            stopped_any = True

        hook_ids_to_remove: set[str] = set()
        for item in streams:
            if item.capability != CAP_SCREEN or not item.controllable:
                continue
            if item.stop_kind == 'casting':
                casting = getattr(desktop, 'casting', None)
                if casting is not None and hasattr(casting, 'stop'):
                    casting.stop()
                    stopped_any = True
            elif item.stop_kind == 'pipewire' and item.stop_target and shutil.which('pw-cli'):
                try:
                    subprocess.Popen(
                        ['pw-cli', 'destroy', item.stop_target],
                        stdout=subprocess.DEVNULL,
                        stderr=subprocess.DEVNULL,
                    )
                    stopped_any = True
                except OSError:
                    pass
            elif item.stop_kind == 'pid' and item.stop_target.isdigit():
                try:
                    os.kill(int(item.stop_target), signal.SIGTERM)
                    stopped_any = True
                except OSError:
                    pass
            elif item.stop_kind == 'marker' and item.stop_target:
                try:
                    Path(item.stop_target).unlink(missing_ok=True)
                    stopped_any = True
                except OSError:
                    pass
            elif item.stop_kind == 'hook' and item.stop_target:
                hook_ids_to_remove.add(item.stop_target)

        if hook_ids_to_remove and self.test_hook_enabled and self.runtime_dir:
            hook_path = self.runtime_dir / TEST_HOOK_FILENAME
            if hook_path.is_file():
                try:
                    data = json.loads(hook_path.read_text(encoding='utf-8'))
                    streams_list = data.get('streams') if isinstance(data, dict) else []
                    kept = []
                    for idx, entry in enumerate(streams_list):
                        if not isinstance(entry, dict):
                            continue
                        cap = str(entry.get('capability') or '').lower()
                        sid = str(entry.get('stream_id') or f'hook:{idx}:{cap}')
                        if sid in hook_ids_to_remove or cap == CAP_SCREEN:
                            stopped_any = True
                            continue
                        kept.append(entry)
                    fd, tmp = tempfile.mkstemp(prefix='.privacy-hook-', dir=str(hook_path.parent))
                    with os.fdopen(fd, 'w', encoding='utf-8') as fh:
                        json.dump({'streams': kept}, fh)
                    os.replace(tmp, hook_path)
                except (OSError, ValueError):
                    pass
        return stopped_any


class PrivacyController:
    """Shared privacy monitor, automatic sharing-DND hook and AppKit bridge."""

    def __init__(self, desktop, *, backend=None, linger_seconds: float = RECENT_LINGER_SECONDS):
        self.desktop = desktop
        self.backend = backend or SystemProbeBackend()
        self.tracker = PrivacyTracker(linger_seconds=linger_seconds)
        self._pool = ThreadPoolExecutor(max_workers=1)
        self._polling = False
        self._pending_refresh = False
        self._stopped = False
        self._each_second = 0
        self._expiry_timer = 0
        self._debounce_timer = 0
        self._camera_source = 0
        self._rt_monitor = None
        self._pa_proc = None
        self._pa_thread = None
        self._last_sharing = False
        self._load = None
        self._last_process = b''
        self._recorders: set[str] = set()
        self._watch_streams = True  # Until the first look.
        self._leases: dict[str, PrivacyAccess] = {}
        self._leases_lock = threading.Lock()

        self.native_output: str | None = None
        self.native_anchor = 0
        self.serial = 0

        if GLib is not None:
            self._start_monitors()
            self.refresh_now()

    def _start_monitors(self) -> None:
        self._each_second = rest.every_second(self._on_poll_tick, always=True)
        rt = getattr(self.backend, 'runtime_dir', None)
        if rt is not None and Gio is not None:
            try:
                rt.mkdir(parents=True, exist_ok=True)
                self._rt_monitor = Gio.File.new_for_path(str(rt)).monitor_directory(
                    Gio.FileMonitorFlags.NONE, None
                )
                self._rt_monitor.connect('changed', self._on_runtime_changed)
            except GLib.Error:
                self._rt_monitor = None
        if isinstance(self.backend, SystemProbeBackend):
            self.backend.watch(lambda: GLib.idle_add(self._schedule_debounced_refresh))
            if self.backend.cameras.fd >= 0:
                self._camera_source = GLib.io_add_watch(self.backend.cameras.fd, GLib.PRIORITY_DEFAULT, GLib.IO_IN, self.backend.cameras.read)
        if getattr(self.backend, '_has_pactl', False) and isinstance(self.backend, SystemProbeBackend):
            self._pa_thread = threading.Thread(target=self._watch_pulseaudio, daemon=True)
            self._pa_thread.start()

    def _watch_pulseaudio(self) -> None:
        pulse = self.backend.pulse
        while not self._stopped:
            proc = None
            connected = False
            try:
                proc = subprocess.Popen(
                    ['pactl', 'subscribe'],
                    stdout=subprocess.PIPE,
                    stderr=subprocess.DEVNULL,
                    text=True,
                    errors='replace',
                    env=dict(os.environ, LC_ALL='C.UTF-8'),
                )
                self._pa_proc = proc
                if proc.stdout is not None:
                    for line in proc.stdout:
                        if self._stopped:
                            break
                        # The first event proves that subscription is live.
                        # Ignore subsequent client events from our own probes.
                        first = not connected
                        if first:
                            connected = True
                            pulse.subscription(True)
                        elif any(name in line for name in (' on source', ' on server', ' on card', ' on sink ')):
                            pulse.event()
                        if first or ' on source' in line or ' on server' in line:
                            GLib.idle_add(self._schedule_debounced_refresh)
                proc.wait()
            except OSError:
                break
            finally:
                pulse.subscription(False)
                if connected and not self._stopped:
                    GLib.idle_add(self._schedule_debounced_refresh)
                if proc is not None and proc.stdout is not None:
                    try:
                        proc.stdout.close()
                    except OSError:
                        pass
                self._pa_proc = None
            if not self._stopped:
                time.sleep(2.0)

    def _on_runtime_changed(self, _monitor, file_obj, _other, _event) -> None:
        name = file_obj.get_basename() if file_obj is not None else ''
        if name in ('sharing', TEST_HOOK_FILENAME, 'lumen-reduced-motion', *MIC_MARKERS):
            self._schedule_debounced_refresh()

    def _schedule_debounced_refresh(self) -> bool:
        if self._stopped or GLib is None:
            return False
        if self._debounce_timer:
            return False
        self._debounce_timer = GLib.timeout_add(80, self._run_debounced_refresh)
        return False

    def _run_debounced_refresh(self) -> bool:
        self._debounce_timer = 0
        self.refresh_now()
        return False

    def _events(self) -> bool:
        """Does everything that can start or stop a stream say so?"""
        backend = self.backend
        return (self._rt_monitor is not None and isinstance(backend, SystemProbeBackend) and backend.cameras.live
                and (backend.pipewire is None or backend.pipewire.objects() is not None))

    def _on_poll_tick(self) -> None:
        """Streams and cameras say when they start. A screen recorder run by name does not, but it is a new process."""
        if self._stopped:
            return
        process = self._newest_process()
        demo = getattr(getattr(self.desktop, 'capture', None), 'demo', None)
        if not self._events() or self._watch_streams or not process or (demo and demo.owner):
            self._last_process = process
            self.refresh_now()
        elif process != self._last_process and not self._polling:
            self._last_process = process
            self._pool.submit(self._look_for_recorders)

    def _newest_process(self) -> bytes:
        """The number of the process started last, or nothing."""
        try:
            if self._load is None:
                self._load = os.open('/proc/loadavg', os.O_RDONLY | os.O_CLOEXEC)
            return os.pread(self._load, 128, 0).split()[-1]
        except (OSError, IndexError):
            return b''

    def _look_for_recorders(self) -> None:
        """A new process is seldom a recorder. Only one that is asks for everything, which starts programs too."""
        found = {access.stream_id for access in probe_screen_capture_processes(
            resolver=self.backend.resolver, own_pids={os.getpid()})}
        if found != self._recorders:
            GLib.idle_add(lambda: self.refresh_now() and False)

    def _ends_unsaid(self, access) -> bool:
        """Can this stream end without an event? Then look each second until it has."""
        kind = access.stream_id.partition(':')[0]
        return kind not in ('pw', 'v4l2', 'pa') or kind == 'pa' and not self.backend.pulse.live

    def refresh_now(self) -> None:
        if self._stopped:
            return
        if self._polling:
            self._pending_refresh = True
            return
        self._polling = True
        self._pending_refresh = False
        demo = getattr(getattr(self.desktop, 'capture', None), 'demo', None)
        owner = demo.owner if demo else None

        def work():
            return self.backend.probe(self.desktop)

        def done(future):
            if self._stopped:
                return False
            self._polling = False
            try:
                result = future.result()
            except Exception:
                result = None
            if isinstance(result, dict):
                accesses = result.get('accesses') or []
                self._watch_streams = any(map(self._ends_unsaid, accesses))
                self._recorders = {access.stream_id for access in accesses if access.stream_id.startswith('proc:')}
                self._apply_probe_result(result)
            if demo and demo.shown_to and not (isinstance(result, dict) and result.get('screen_probe_ok', True)):
                self.desktop.capture.restore_privacy()  # Nobody can say who sees the screen now.
            if owner and owner is demo.owner:
                # Ignore a probe begun before this segment. A failed probe,
                # unrecognized owner or overlapping stream ends the exception.
                streams = (result.get('accesses') if isinstance(result, dict)
                           and result.get('screen_probe_ok') else None)
                demo.observed(self._merge_leases(streams or []))
                self.desktop.notifications.poll()
            if self._pending_refresh and not self._stopped:
                self.refresh_now()
            return False

        fut = self._pool.submit(work)
        if GLib is not None:
            fut.add_done_callback(lambda f: GLib.idle_add(done, f))
        else:
            done(fut)

    def _current_leases(self) -> list[PrivacyAccess]:
        with self._leases_lock:
            return list(self._leases.values())

    def _merge_leases(self, streams: list[PrivacyAccess]) -> list[PrivacyAccess]:
        base = [item for item in (streams or ()) if not str(item.stream_id).startswith('lease:')]
        base.extend(self._current_leases())
        return base

    def _sync_leases_now(self) -> dict:
        prev = self.tracker.snapshot
        suppress_cap = getattr(getattr(self.desktop, 'capture', None), 'state', 'idle') == 'recording'
        merged = self._merge_leases(prev.get('active_streams') or [])
        snap = self.tracker.update(
            merged,
            suppress_lumen_capture=suppress_cap,
            mic_muted=bool(prev.get('mic_muted', False)),
            mic_available=bool(prev.get('mic_available', False)),
        )
        self._schedule_expiry(snap.get('next_expiry_delay'))
        self._sync_sharing_dnd(bool(snap['screen_sharing']))
        self._on_state_updated(prev, snap)
        return snap

    def acquire_lease(
        self,
        lease_id: str,
        *,
        capability: str = CAP_MIC,
        app_id: str = 'org.lumenstep.captions',
        app_name: str = 'Live Captions',
        icon_name: str = '',
        controllable: bool = False,
        stop_kind: str = '',
        stop_target: str = '',
    ) -> PrivacyAccess:
        """Register an in-process hardware capture lease (e.g. Live Captions, Screen Cast)."""
        if capability not in CAP_ORDER:
            raise ValueError(f'Unsupported privacy capability: {capability!r}')
        key = str(lease_id or '').strip()
        if not key:
            raise ValueError('lease_id must be non-empty')
        access = PrivacyAccess(
            capability=capability,
            app_id=_sanitize_label(app_id, 'application'),
            app_name=_sanitize_label(app_name, 'Application'),
            icon_name=_sanitize_label(icon_name, '', limit=128),
            pid=os.getpid(),
            stream_id=f'lease:{key}',
            controllable=bool(controllable),
            stop_kind=str(stop_kind or ''),
            stop_target=str(stop_target or ''),
        )
        with self._leases_lock:
            self._leases[key] = access
        self._sync_leases_now()
        return access

    def release_lease(self, lease_id: str) -> bool:
        """Release an in-process hardware capture lease, starting the standard 5-second linger."""
        key = str(lease_id or '').strip()
        if not key:
            return False
        with self._leases_lock:
            removed = self._leases.pop(key, None)
        if removed is None:
            return False
        self._sync_leases_now()
        return True

    def _apply_probe_result(self, result: dict) -> None:
        prev = self.tracker.snapshot
        snap = self.tracker.update(
            self._merge_leases(result.get('accesses') or []),
            suppress_lumen_capture=bool(result.get('suppress_lumen_capture', False)),
            mic_muted=bool(result.get('mic_muted', False)),
            mic_available=bool(result.get('mic_available', False)),
        )
        self._schedule_expiry(snap.get('next_expiry_delay'))
        self._sync_sharing_dnd(bool(snap['screen_sharing']))
        self._on_state_updated(prev, snap)

    def _schedule_expiry(self, delay: float | None) -> None:
        if GLib is None:
            return
        if self._expiry_timer:
            GLib.source_remove(self._expiry_timer)
            self._expiry_timer = 0
        if delay is not None:
            ms = max(20, int(math.ceil(delay * 1000)) + 25)
            self._expiry_timer = GLib.timeout_add(ms, self._on_expiry_timer)

    def _on_expiry_timer(self) -> bool:
        self._expiry_timer = 0
        if self._stopped:
            return False
        prev = self.tracker.snapshot
        suppress_cap = getattr(getattr(self.desktop, 'capture', None), 'state', 'idle') == 'recording'
        snap = self.tracker.update(
            self._merge_leases(prev.get('active_streams') or []),
            suppress_lumen_capture=suppress_cap,
            mic_muted=bool(prev.get('mic_muted', False)),
            mic_available=bool(prev.get('mic_available', False)),
        )
        self._schedule_expiry(snap.get('next_expiry_delay'))
        self._sync_sharing_dnd(bool(snap['screen_sharing']))
        self._on_state_updated(prev, snap)
        return False

    def _sync_sharing_dnd(self, sharing: bool) -> None:
        notifications = getattr(self.desktop, 'notifications', None)
        if sharing == self._last_sharing:
            demo = getattr(getattr(self.desktop, 'capture', None), 'demo', None)
            if demo and demo.shown_to:
                notifications.poll()  # Another app may have joined.
            return
        self._last_sharing = sharing
        if notifications is not None and hasattr(notifications, 'set_sharing_privacy'):
            notifications.set_sharing_privacy(sharing)

    def _on_state_updated(self, prev: dict, snap: dict) -> None:
        if not prev.get('visible') and not snap['visible'] and self.native_output is None:
            return
        layers = getattr(self.desktop, 'layers', None)
        if layers is not None:
            layers.panel.redraw()
            if self.native_output is not None:
                self._send_native(present=True)
        qs = getattr(getattr(self.desktop, 'settings', None), 'quick_settings', None)
        if getattr(qs, '_is_quick_settings', False) is True:
            qs.on_external_change()

    def is_reduced_motion(self) -> bool:
        return is_reduced_motion()

    def panel_model(self) -> dict:
        return build_panel_model(self.tracker.snapshot, reduced_motion=self.is_reduced_motion())

    def snapshot(self) -> dict:
        return self.tracker.snapshot

    def private_content(self) -> str:
        """Is private content 'shown' or 'hidden' on a shared screen? Empty when there is nothing to switch."""
        demo = self.desktop.capture.demo
        return 'shown' if demo.visible() else 'hidden' if demo.can_show() else ''

    def popover_state(self) -> dict:
        return build_popover_state(self.tracker.snapshot, reduced_motion=self.is_reduced_motion(),
                                   private_content=self.private_content())

    def toggle_mic_mute(self) -> None:
        target_muted = not bool(self.tracker.snapshot.get('mic_muted', False))
        # Optimistically update local UI, then confirm via backend probe.
        prev = self.tracker.snapshot
        suppress_cap = getattr(getattr(self.desktop, 'capture', None), 'state', 'idle') == 'recording'
        snap = self.tracker.update(
            prev.get('active_streams') or [],
            suppress_lumen_capture=suppress_cap,
            mic_muted=target_muted,
            mic_available=bool(prev.get('mic_available', False)),
        )
        self._on_state_updated(prev, snap)

        def run():
            ok = self.backend.set_mic_mute(target_muted)
            if GLib is not None:
                GLib.idle_add(lambda: (self.refresh_now(), False)[1])
            return ok

        self._pool.submit(run)

    def stop_sharing(self) -> None:
        streams = list(self.tracker.snapshot.get('active_streams') or ())
        self.backend.stop_sharing(streams, self.desktop)
        self.refresh_now()

    def open_sound_settings(self) -> None:
        self.hide()
        settings = getattr(self.desktop, 'settings', None)
        if settings is not None:
            settings.show('sound')

    def shutdown(self) -> None:
        self._stopped = True
        with self._leases_lock:
            self._leases.clear()
        self.hide()
        rest.stop(self._each_second)
        for attr in ('_expiry_timer', '_debounce_timer'):
            tid = getattr(self, attr, 0)
            if tid and GLib is not None:
                GLib.source_remove(tid)
                setattr(self, attr, 0)
        if self._camera_source:
            GLib.source_remove(self._camera_source)
            self._camera_source = 0
        if hasattr(self.backend, 'stop'):
            self.backend.stop()
        if self._load is not None:
            os.close(self._load)
            self._load = None
        if self._rt_monitor is not None:
            self._rt_monitor.cancel()
            self._rt_monitor = None
        if self._pa_proc is not None:
            try:
                self._pa_proc.terminate()
            except OSError:
                pass
            self._pa_proc = None
        if self._last_sharing:
            self._sync_sharing_dnd(False)
        self._pool.shutdown(wait=False, cancel_futures=True)

    def sync_appearance(self) -> None:
        layers = getattr(self.desktop, 'layers', None)
        if layers is not None:
            layers.panel.redraw()
            if self.native_output is not None:
                self._send_native(present=True)
        qs = getattr(getattr(self.desktop, 'settings', None), 'quick_settings', None)
        if getattr(qs, '_is_quick_settings', False) is True:
            qs.on_external_change()

    # --- Popover coordination ---

    def is_open(self) -> bool:
        return self.native_output is not None

    def hide(self) -> None:
        if self.native_output is not None:
            layers = getattr(self.desktop, 'layers', None)
            self.native_output = None
            if layers is not None:
                layers.send('privacyControls', present=False, serial=self.serial)
                layers.panel.redraw()

    def _close_competing(self) -> None:
        if getattr(self.desktop, 'notifications', None) and self.desktop.notifications.history:
            self.desktop.notifications.hide()
        if getattr(self.desktop, 'clock_popover', None) and self.desktop.clock_popover.is_open():
            self.desktop.clock_popover.hide()
        if getattr(self.desktop, 'workspaces', None) and self.desktop.workspaces.is_open():
            self.desktop.workspaces.hide()
        qs = getattr(getattr(self.desktop, 'settings', None), 'quick_settings', None)
        if getattr(qs, '_is_quick_settings', False) is True and qs.is_open():
            qs.hide()

    # --- AppKit popover bridge ---

    def _send_native(self, present: bool) -> None:
        layers = getattr(self.desktop, 'layers', None)
        if layers is None:
            return
        if not present:
            layers.send('privacyControls', present=False, serial=self.serial)
            return
        payload = self.popover_state()
        layers.send(
            'privacyControls',
            present=True,
            serial=self.serial,
            output=self.native_output,
            x=self.native_anchor,
            **payload,
        )

    def toggle_native(self, layers, output: str, anchor_x: int) -> None:
        if self.native_output == output:
            self.hide()
            return
        self._close_competing()
        pc = self.desktop.settings.power_controls
        if pc.output is not None:
            pc.output = None
            layers.send('powerControls', present=False, serial=pc.serial)
        self.serial += 1
        self.native_output = output
        self.native_anchor = int(anchor_x)
        self._send_native(present=True)
        layers.panel.redraw()

    def dispatch_native(self, message: dict) -> None:
        if message.get('serial') != self.serial:
            return
        action = message.get('action')
        if action == 'dismiss':
            if self.native_output is not None:
                self.native_output = None
                layers = getattr(self.desktop, 'layers', None)
                if layers is not None:
                    layers.panel.redraw()
            return
        if action == 'toggleMicMute':
            self.toggle_mic_mute()
        elif action == 'stopSharing':
            self.stop_sharing()
        elif action == 'togglePrivate':
            self.desktop.capture.toggle_private()
            self.sync_appearance()
        elif action == 'openSettings':
            self.open_sound_settings()
