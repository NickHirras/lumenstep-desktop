# SPDX-License-Identifier: GPL-2.0-or-later
"""Live Activities broker (SO_PEERCRED UNIX socket + MPRIS2) and panel model."""
from __future__ import annotations

import configparser
from dataclasses import dataclass, field, replace
import json
import os
from pathlib import Path
import re
import shlex
import socket
import struct

try:
    from gi.repository import Gio, GLib
    from notification_ui import reduced_motion as _ui_reduced_motion
except (ImportError, ValueError):  # Headless model tests can run without GI.
    Gio = GLib = None
    _ui_reduced_motion = None

try:
    from switcher import APP_ID_TO_DESKTOP
except Exception:  # pragma: no cover - unit env without GTK/switcher
    APP_ID_TO_DESKTOP = {
        'LumenFiles': 'org.lumenstep.files.desktop',
        'GWorkspace': 'org.lumenstep.files.desktop',
        'LumenCalendar': 'org.lumenstep.calendar.desktop',
        'SimpleAgenda': 'org.lumenstep.calendar.desktop',
        'LumenContacts': 'org.lumenstep.contacts.desktop',
        'AddressManager': 'org.lumenstep.contacts.desktop',
        'GNUMail': 'org.lumenstep.mail.desktop',
        'LumenMail': 'org.lumenstep.mail.desktop',
        'Gallery': 'org.lumenstep.controls.desktop',
        'LumenStore': 'org.lumenstep.store.desktop',
        'LumenEditor': 'org.lumenstep.editor.desktop',
        'LumenAssistant': 'org.lumenstep.assistant.desktop',
        'LumenPreview': 'org.lumenstep.preview.desktop',
        'LumenReader': 'org.lumenstep.reader.desktop',
        'LumenRecorder': 'org.lumenstep.recorder.desktop',
        'LumenListen': 'org.lumenstep.music.desktop',
        'LumenWatch': 'org.lumenstep.tv.desktop',
        'LumenCamera': 'org.lumenstep.camera.desktop',
        'LumenFonts': 'org.lumenstep.fonts.desktop',
        'LumenActivity': 'org.lumenstep.activity.desktop',
        'LumenCalculator': 'org.lumenstep.calculator.desktop',
        'LumenNotes': 'org.lumenstep.notes.desktop',
        'LumenInstaller': 'org.lumenstep.installer.desktop',
        'LumenRestore': 'org.lumenstep.restore.desktop',
        'LumenWelcome': 'org.lumenstep.welcome.desktop',
        'LumenVirtualMachines': 'org.lumenstep.virtual-machines.desktop',
        'LumenDictionary': 'org.lumenstep.dictionary.desktop',
        'LumenChess': 'org.lumenstep.chess.desktop',
        'LumenTerminal': 'org.lumenstep.terminal.desktop',
        'ProjectCenter': 'org.lumenstep.projectcenter.desktop',
        'InterfaceBuilder': 'org.lumenstep.interface-builder.desktop',
        'Gorm': 'org.lumenstep.interface-builder.desktop',
        'LumenSettings': 'org.lumenstep.settings.desktop',
    }

MPRIS_PREFIX = 'org.mpris.MediaPlayer2.'
MPRIS_PATH = '/org/mpris/MediaPlayer2'
MPRIS_ROOT = 'org.mpris.MediaPlayer2'
MPRIS_PLAYER = 'org.mpris.MediaPlayer2.Player'
MPRIS_TIMEOUT_MS = 2000
MPRIS_RETRY_SECONDS = 5
MPRIS_MAX_PLAYERS = 16
PROPS_IFACE = 'org.freedesktop.DBus.Properties'

SOCKET_FILENAME = 'lumen-activities.sock'
MAX_PEERS = 64
MAX_OPS_PER_PEER = 64
MAX_LINE_BYTES = 65536
PILL_MAX_WIDTH = 216
PILL_COMPACT_MAX_WIDTH = 116
PILL_HEIGHT = 24

_DESKTOP_ID_RE = re.compile(r'^[A-Za-z0-9_+-][A-Za-z0-9._+-]{0,199}$')
_GENERIC_WRAPPERS = frozenset({
    '', 'bash', 'sh', 'dash', 'zsh', 'env', 'python', 'python3',
    'true', 'false', 'dbus-run-session', 'nice', 'ionice', 'exec',
})
_BUILTIN_MPRIS_MAP = {
    'listen': 'org.lumenstep.music.desktop',
    'lumenlisten': 'org.lumenstep.music.desktop',
    'music': 'org.lumenstep.music.desktop',
    'org.lumenstep.music': 'org.lumenstep.music.desktop',
    'watch': 'org.lumenstep.tv.desktop',
    'lumenwatch': 'org.lumenstep.tv.desktop',
    'tv': 'org.lumenstep.tv.desktop',
    'org.lumenstep.tv': 'org.lumenstep.tv.desktop',
}
_BUILTIN_DISPLAY_NAMES = {
    'org.lumenstep.files': 'Files',
    'org.lumenstep.calendar': 'Calendar',
    'org.lumenstep.contacts': 'Contacts',
    'org.lumenstep.mail': 'Mail',
    'org.lumenstep.controls': 'Controls',
    'org.lumenstep.store': 'Store',
    'org.lumenstep.editor': 'Editor',
    'org.lumenstep.assistant': 'Assistant',
    'org.lumenstep.preview': 'Preview',
    'org.lumenstep.reader': 'Reader',
    'org.lumenstep.recorder': 'Recorder',
    'org.lumenstep.music': 'Listen',
    'org.lumenstep.tv': 'Watch',
    'org.lumenstep.camera': 'Camera',
    'org.lumenstep.fonts': 'Fonts',
    'org.lumenstep.activity': 'Activity Monitor',
    'org.lumenstep.calculator': 'Calculator',
    'org.lumenstep.notes': 'Notes',
    'org.lumenstep.installer': 'Install LumenStep',
    'org.lumenstep.restore': 'Restore LumenStep',
    'org.lumenstep.welcome': 'Welcome',
    'org.lumenstep.virtual-machines': 'Virtual Machines',
    'org.lumenstep.dictionary': 'Dictionary',
    'org.lumenstep.chess': 'Chess',
    'org.lumenstep.terminal': 'Terminal',
    'org.lumenstep.projectcenter': 'ProjectCenter',
    'org.lumenstep.interface-builder': 'Interface Builder',
    'org.lumenstep.settings': 'System Settings',
}

def default_socket_path() -> Path:
    explicit = os.getenv('LUMEN_ACTIVITIES_SOCKET', '').strip()
    if explicit:
        return Path(explicit)
    runtime = os.getenv('XDG_RUNTIME_DIR') or os.getenv('LUMEN_RUN') or '/tmp'
    return Path(runtime) / SOCKET_FILENAME


def is_reduced_motion(env=None) -> bool:
    if env is None and _ui_reduced_motion is not None:
        try:
            if _ui_reduced_motion():
                return True
        except Exception:
            pass
    environ = os.environ if env is None else env
    if environ.get('LUMEN_REDUCED_MOTION', '').strip().lower() in ('yes', '1', 'true'):
        return True
    rt = environ.get('XDG_RUNTIME_DIR') or environ.get('LUMEN_RUN')  # As motion.flag().
    if rt and (Path(rt) / 'lumen-reduced-motion').exists():
        return True
    return False


def _clean_text(raw, fallback: str = '', limit: int = 160) -> str:
    if not isinstance(raw, str):
        return fallback
    cleaned = ' '.join(''.join(ch for ch in raw if ord(ch) >= 0x20 and ord(ch) != 0x7f).split())
    if not cleaned:
        return fallback
    return cleaned[:limit].rstrip()


def _slug(value: str) -> str:
    return re.sub(r'[^a-z0-9._+-]+', '-', value.strip().lower()).strip('-') or 'application'


def _pretty_name(raw: str) -> str:
    text = Path(raw).stem if '/' in raw else raw
    text = text.replace('_', ' ').replace('-', ' ').strip()
    if not text:
        return 'Application'
    return text if any(ch.isupper() for ch in text) else text.title()


def _default_desktop_dirs() -> list[Path]:
    dirs: list[Path] = []
    xdg_data_home = os.environ.get('XDG_DATA_HOME')
    if xdg_data_home:
        dirs.append(Path(xdg_data_home) / 'applications')
    else:
        dirs.append(Path.home() / '.local/share/applications')
    for extra in (
        Path('/usr/lib/lumenstep/applications'),
        Path('/usr/local/share/applications'),
        Path('/usr/share/applications'),
    ):
        if extra not in dirs:
            dirs.append(extra)
    for entry in os.environ.get('XDG_DATA_DIRS', '').split(':'):
        if entry:
            path = Path(entry) / 'applications'
            if path not in dirs:
                dirs.append(path)
    return dirs


def _exec_tokens(raw_exec: str) -> list[str]:
    if not raw_exec:
        return []
    try:
        tokens = shlex.split(raw_exec)
    except ValueError:
        tokens = raw_exec.split()
    out = []
    for tok in tokens:
        if tok == 'env' or ('=' in tok and not tok.startswith('/')):
            continue
        if tok.startswith('%'):
            continue
        out.append(tok)
    return out


def _read_proc_info(pid: int) -> dict:
    info = {'exe': '', 'cmdline': [], 'comm': ''}
    if not isinstance(pid, int) or pid <= 0:
        return info
    proc = Path('/proc') / str(pid)
    try:
        info['exe'] = os.path.realpath(str(proc / 'exe'))
    except OSError:
        info['exe'] = ''
    try:
        raw = (proc / 'cmdline').read_bytes()
        info['cmdline'] = [part.decode('utf-8', 'replace') for part in raw.split(b'\x00') if part]
    except OSError:
        info['cmdline'] = []
    try:
        info['comm'] = (proc / 'comm').read_text(encoding='utf-8', errors='replace').strip()
    except OSError:
        info['comm'] = ''
    return info


def get_peer_cred(sock: socket.socket) -> tuple[int, int, int]:
    """Return (pid, uid, gid) via kernel SO_PEERCRED."""
    size = struct.calcsize('3i')
    raw = sock.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, size)
    return struct.unpack('3i', raw)


@dataclass
class ActivityItem:
    id: str
    source: str  # 'native' | 'mpris'
    kind: str  # 'job' | 'playback'
    app_key: str
    app_id: str
    app_name: str
    icon_key: str
    label: str
    status: str = ''
    completed: int = 0
    total: int = 0
    can_stop: bool = False
    stopping: bool = False
    can_show: bool = True
    playback_status: str = ''
    can_prev: bool = False
    can_play: bool = False
    can_pause: bool = False
    can_next: bool = False
    can_raise: bool = False
    bus_owner: str = ''
    bus_name: str = ''
    pid: int = 0
    verified_app: bool = True
    started_seq: int = 0
    raw_op_id: str = ''
    fallback_show_id: str = ''

    @property
    def measurable(self) -> bool:
        return self.kind != 'playback' and self.total > 0

    @property
    def progress(self) -> float | None:
        if not self.measurable:
            return None
        return max(0.0, min(1.0, self.completed / float(self.total)))

    @property
    def percent(self) -> int | None:
        prog = self.progress
        if prog is None:
            return None
        return int(round(prog * 100.0))


@dataclass
class _PeerConn:
    sock: socket.socket
    peer_pid: int
    peer_exe: str
    peer_cmdline: list[str]
    peer_comm: str
    watch_id: int = 0
    buf: bytearray = field(default_factory=bytearray)
    op_ids: set[str] = field(default_factory=set)


class DesktopEntryIndex:
    """Index installed .desktop files and verify peer executables against claimed app IDs."""

    def __init__(self, desktop_dirs: list[Path | str] | None = None):
        self._dirs = [Path(d) for d in desktop_dirs] if desktop_dirs is not None else _default_desktop_dirs()
        self._by_stem: dict[str, dict] = {}
        self._by_exec: dict[str, list[dict]] = {}
        self._by_wm: dict[str, dict] = {}
        self._loaded = False

        # Reverse map from canonical desktop stem -> accepted APP_ID_TO_DESKTOP names.
        self._aliases_by_desktop: dict[str, set[str]] = {}
        for app_id, desktop_key in APP_ID_TO_DESKTOP.items():
            stem_cf = desktop_key.removesuffix('.desktop').casefold()
            self._aliases_by_desktop.setdefault(stem_cf, set()).add(app_id.casefold())

    def reload(self) -> None:
        self._by_stem.clear()
        self._by_exec.clear()
        self._by_wm.clear()
        for directory in self._dirs:
            if not directory.is_dir():
                continue
            try:
                paths = sorted(directory.glob('*.desktop'))
            except OSError:
                continue
            for path in paths:
                parser = configparser.ConfigParser(interpolation=None)
                try:
                    parser.read(path, encoding='utf-8')
                except (OSError, configparser.Error):
                    continue
                if not parser.has_section('Desktop Entry'):
                    continue
                sec = parser['Desktop Entry']
                name = _clean_text(sec.get('Name', ''), '', limit=80)
                if not name:
                    continue
                stem = path.stem
                stem_cf = stem.casefold()
                icon = _clean_text(sec.get('Icon', ''), stem, limit=128)
                wm = _clean_text(sec.get('StartupWMClass', ''), '', limit=80)
                tokens = _exec_tokens(sec.get('Exec', ''))
                exec_paths: set[str] = set()
                exec_bins: set[str] = set()
                for tok in tokens:
                    base = Path(tok).name.casefold()
                    if base in _GENERIC_WRAPPERS:
                        continue
                    exec_bins.add(base)
                    if tok.startswith('/'):
                        exec_paths.add(os.path.realpath(tok).casefold())
                    break
                # Also allow launcher scripts pointing to "<pkg>/start".
                if not exec_bins and tokens:
                    for tok in tokens[1:]:
                        cleaned = tok.removesuffix('-installed')
                        if cleaned.endswith('/start'):
                            parent_name = Path(cleaned).parent.name.casefold()
                            if parent_name:
                                exec_bins.add(parent_name)
                            break
                # Merge known APP_ID_TO_DESKTOP aliases (e.g. LumenFiles for org.lumenstep.files).
                record = {
                    'desktop_key': f'{stem}.desktop',
                    'stem': stem,
                    'name': name,
                    'icon': icon or stem,
                    'wm': wm,
                    'exec_paths': exec_paths,
                    'exec_bins': exec_bins,
                }
                if stem_cf not in self._by_stem:
                    self._by_stem[stem_cf] = record
                    if wm:
                        self._by_wm.setdefault(wm.casefold(), record)
                    for eb in exec_bins:
                        self._by_exec.setdefault(eb, []).append(record)
        self._loaded = True

    def _ensure(self) -> None:
        if not self._loaded:
            self.reload()

    def _peer_candidates(self, peer_exe: str, peer_cmdline: list[str] | None, peer_comm: str) -> tuple[set[str], set[str], str]:
        paths: set[str] = set()
        bins: set[str] = set()
        primary = ''
        if peer_exe:
            real = os.path.realpath(peer_exe)
            base = Path(real).name
            if base.casefold() not in _GENERIC_WRAPPERS:
                paths.add(real.casefold())
                bins.add(base.casefold())
                primary = base
            else:
                for arg in (peer_cmdline or ())[1:]:
                    if arg.startswith('-'):
                        continue
                    arg_base = Path(arg).name
                    if arg_base.casefold() not in _GENERIC_WRAPPERS:
                        bins.add(arg_base.casefold())
                        primary = arg_base
                        if arg.startswith('/'):
                            paths.add(os.path.realpath(arg).casefold())
                        break
        if not primary and peer_comm and peer_comm.casefold() not in _GENERIC_WRAPPERS:
            bins.add(peer_comm.casefold())
            primary = peer_comm
        if not primary and peer_exe:
            primary = Path(peer_exe).name
            bins.add(primary.casefold())
        # Include `.app` bundle base name (e.g. /opt/LumenFiles.app/LumenFiles).
        if peer_exe:
            for part in Path(peer_exe).parts:
                if part.endswith('.app'):
                    bins.add(part[:-4].casefold())
        return paths, bins, primary or 'application'

    def _matches_record(self, record: dict, paths: set[str], bins: set[str]) -> bool:
        stem_cf = record['stem'].casefold()
        if paths and (paths & record['exec_paths']):
            return True
        if bins and (bins & record['exec_bins']):
            return True
        aliases = self._aliases_by_desktop.get(stem_cf, ())
        if bins and any(a in bins for a in aliases):
            return True
        wm_cf = record['wm'].casefold()
        if wm_cf and wm_cf in bins:
            return True
        # Match `lumen-<name>` launch script against `<name>` or `org.lumenstep.<name>`.
        for b in bins:
            if b == stem_cf:
                return True
            if b.startswith('lumen-') and stem_cf.endswith('.' + b[6:]):
                return True
        return False

    def verify_peer(
        self,
        claimed_app_id: str,
        peer_exe: str,
        peer_cmdline: list[str] | None = None,
        peer_comm: str = '',
    ) -> tuple[str, str, str, str, bool]:
        """Verify peer executable against any claimed desktop ID.

        Returns (app_key, app_id, app_name, icon_key, verified_app).
        """
        self._ensure()
        paths, bins, primary = self._peer_candidates(peer_exe, peer_cmdline, peer_comm)
        raw_claim = _clean_text(claimed_app_id, '', limit=210).removesuffix('.desktop')
        claim_cf = raw_claim.casefold() if _DESKTOP_ID_RE.fullmatch(raw_claim) else ''

        # 1. If the peer claims an ID matching a known .desktop entry or built-in app,
        #    verify the kernel-reported executable really belongs to that app!
        if claim_cf:
            mapped_desktop = APP_ID_TO_DESKTOP.get(raw_claim) or next(
                (dk for aid, dk in APP_ID_TO_DESKTOP.items() if aid.casefold() == claim_cf), None
            )
            if mapped_desktop:
                claim_stem_cf = mapped_desktop.removesuffix('.desktop').casefold()
            else:
                claim_stem_cf = _BUILTIN_MPRIS_MAP.get(claim_cf, '').removesuffix('.desktop').casefold() or claim_cf

            record = self._by_stem.get(claim_stem_cf)
            if record is not None:
                if self._matches_record(record, paths, bins):
                    return (record['desktop_key'], record['stem'], record['name'], record['icon'], True)
                # Spoof attempt: reject the claimed app_id and attribute to peer exe!
                fallback_id = _slug(primary)
                return (f'app:{fallback_id}', fallback_id, _pretty_name(primary), primary, False)

            if claim_stem_cf in _BUILTIN_DISPLAY_NAMES:
                aliases = self._aliases_by_desktop.get(claim_stem_cf, set())
                tail = claim_stem_cf.rsplit('.', 1)[-1]
                allowed = aliases | {tail, f'lumen-{tail}', f'lumen{tail}', claim_stem_cf}
                if bins & allowed:
                    return (
                        f'{claim_stem_cf}.desktop',
                        claim_stem_cf,
                        _BUILTIN_DISPLAY_NAMES[claim_stem_cf],
                        next(iter(aliases), claim_stem_cf),
                        True,
                    )
                fallback_id = _slug(primary)
                return (f'app:{fallback_id}', fallback_id, _pretty_name(primary), primary, False)

        # 2. No valid claim (or unrecognized claim): resolve from verified peer executable.
        for b in sorted(bins):
            if b in self._by_exec:
                rec = self._by_exec[b][0]
                return (rec['desktop_key'], rec['stem'], rec['name'], rec['icon'], True)
            for aid, dk in APP_ID_TO_DESKTOP.items():
                if aid.casefold() == b:
                    stem = dk.removesuffix('.desktop')
                    rec = self._by_stem.get(stem.casefold())
                    if rec:
                        return (rec['desktop_key'], rec['stem'], rec['name'], rec['icon'], True)
                    return (dk, stem, _BUILTIN_DISPLAY_NAMES.get(stem.casefold(), aid), aid, True)

        fallback_id = _slug(primary)
        return (f'app:{fallback_id}', fallback_id, _pretty_name(primary), primary, not bool(claim_cf))

    def lookup_mpris(self, desktop_entry: str, identity: str, bus_name: str, pid: int = 0) -> tuple[str, str, str, str]:
        self._ensure()
        de = _clean_text(desktop_entry, '', limit=200).removesuffix('.desktop')
        de_cf = de.casefold()
        tail = bus_name.removeprefix(MPRIS_PREFIX).split('.')[0] if bus_name else ''
        for candidate in (de_cf, _BUILTIN_MPRIS_MAP.get(de_cf, '').removesuffix('.desktop').casefold(),
                          tail.casefold(), _BUILTIN_MPRIS_MAP.get(tail.casefold(), '').removesuffix('.desktop').casefold()):
            if not candidate:
                continue
            rec = self._by_stem.get(candidate)
            if rec:
                return (rec['desktop_key'], rec['stem'], _clean_text(identity, rec['name'], 80), rec['icon'])
            if candidate in _BUILTIN_DISPLAY_NAMES:
                aliases = self._aliases_by_desktop.get(candidate, set())
                icon = next(iter(aliases), candidate)
                return (f'{candidate}.desktop', candidate, _clean_text(identity, _BUILTIN_DISPLAY_NAMES[candidate], 80), icon)
            if f'org.lumenstep.{candidate}' in _BUILTIN_DISPLAY_NAMES:
                stem = f'org.lumenstep.{candidate}'
                aliases = self._aliases_by_desktop.get(stem, set())
                icon = next(iter(aliases), stem)
                return (f'{stem}.desktop', stem, _clean_text(identity, _BUILTIN_DISPLAY_NAMES[stem], 80), icon)
        name = _clean_text(identity, _pretty_name(tail or de or 'Media Player'), 80)
        app_id = _slug(de or tail or name)
        return (f'app:{app_id}', app_id, name, de or tail or 'audio-x-generic')


def verify_peer_identity(
    claimed_app_id: str,
    peer_pid: int,
    *,
    desktop_index: DesktopEntryIndex | None = None,
    proc_reader=_read_proc_info,
) -> tuple[str, str, str, str, bool]:
    info = proc_reader(peer_pid) if peer_pid > 0 else {'exe': '', 'cmdline': [], 'comm': ''}
    index = desktop_index if desktop_index is not None else DesktopEntryIndex()
    return index.verify_peer(claimed_app_id, info.get('exe', ''), info.get('cmdline') or [], info.get('comm', ''))


def _format_activity_percent_speech(pct: int) -> str:
    return f'{int(pct)} percent'


class ActivitiesController:
    """Hosts live LMActivity socket + MPRIS2 observer and updates the Live Update pill."""

    _is_activities_controller = True

    def __init__(
        self,
        desktop,
        *,
        socket_path: Path | str | None = None,
        desktop_dirs: list[Path | str] | None = None,
        proc_reader=_read_proc_info,
        bus=None,
        enable_socket: bool = True,
        enable_mpris: bool = True,
    ):
        self.desktop = desktop
        self.socket_path = Path(socket_path) if socket_path is not None else default_socket_path()
        self.desktop_index = DesktopEntryIndex(desktop_dirs)
        self._proc_reader = proc_reader
        self._bus = bus
        self._enable_socket = enable_socket
        self._enable_mpris = enable_mpris

        self._seq = 0
        self._server_sock: socket.socket | None = None
        self._server_watch = 0
        self._peers: dict[int, _PeerConn] = {}
        self._native_items: dict[str, ActivityItem] = {}
        self._local_handlers: dict[str, object] = {}
        self._mpris_items: dict[str, ActivityItem] = {}
        self._mpris_watches: list[int] = []
        self._mpris_retry_timer = 0
        self._mpris_listing: bool | str = False
        self._mpris_players: dict[str, str] = {}  # unique name -> well-known name
        self._mpris_roots: dict[str, tuple[dict, int]] = {}  # who a player is, and its process
        self._mpris_reading: dict[str, bool] = {}  # True when it changed during the reading
        self._notify_idle = 0
        self._listeners: list = []
        self._stopped = False


        if self._enable_socket:
            self._start_socket_server()
        if self._enable_mpris:
            self._start_mpris_observer()

    def add_listener(self, callback) -> None:
        if callback not in self._listeners:
            self._listeners.append(callback)

    def remove_listener(self, callback) -> None:
        if callback in self._listeners:
            self._listeners.remove(callback)

    def _next_seq(self) -> int:
        self._seq += 1
        return self._seq

    # --- UNIX Domain Socket Server ---

    def _start_socket_server(self) -> None:
        if self._server_sock is not None:
            return
        try:
            self.socket_path.parent.mkdir(parents=True, exist_ok=True)
            if self.socket_path.exists() or self.socket_path.is_symlink():
                self.socket_path.unlink(missing_ok=True)
            sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            sock.setblocking(False)
            sock.bind(str(self.socket_path))
            os.chmod(self.socket_path, 0o600)
            sock.listen(32)
            self._server_sock = sock
            if GLib is not None:
                self._server_watch = GLib.io_add_watch(
                    sock.fileno(),
                    GLib.IO_IN | GLib.IO_HUP | GLib.IO_ERR,
                    self._on_accept,
                )
        except OSError as error:
            print(f'Activities socket unavailable at {self.socket_path}: {error}', flush=True)
            if self._server_sock is not None:
                try:
                    self._server_sock.close()
                except OSError:
                    pass
                self._server_sock = None

    def _on_accept(self, _fd: int, condition: int) -> bool:
        if self._stopped or self._server_sock is None:
            return False
        if condition & (GLib.IO_ERR | GLib.IO_HUP):
            return False
        while True:
            try:
                conn, _ = self._server_sock.accept()
            except BlockingIOError:
                break
            except OSError:
                break
            self.accept_peer(conn)
        return True

    def accept_peer(self, conn: socket.socket) -> _PeerConn | None:
        """Accept and authenticate a peer socket via kernel SO_PEERCRED."""
        try:
            if len(self._peers) >= MAX_PEERS:
                conn.close()
                return None
            peer_pid, peer_uid, _ = get_peer_cred(conn)
            if peer_uid != os.getuid() or peer_pid <= 0:
                conn.close()
                return None
            conn.setblocking(False)
            info = self._proc_reader(peer_pid)
        except OSError:
            try:
                conn.close()
            except OSError:
                pass
            return None
        peer = _PeerConn(
            sock=conn,
            peer_pid=peer_pid,
            peer_exe=info.get('exe', ''),
            peer_cmdline=list(info.get('cmdline') or ()),
            peer_comm=info.get('comm', ''),
        )
        self._peers[conn.fileno()] = peer
        if GLib is not None:
            peer.watch_id = GLib.io_add_watch(
                conn.fileno(),
                GLib.IO_IN | GLib.IO_HUP | GLib.IO_ERR,
                self._on_peer_io,
            )
        return peer

    def _on_peer_io(self, fd: int, condition: int) -> bool:
        peer = self._peers.get(fd)
        if peer is None:
            return False
        closed = False
        if condition & GLib.IO_IN:
            while True:
                try:
                    chunk = peer.sock.recv(4096)
                except BlockingIOError:
                    break
                except OSError:
                    closed = True
                    break
                if not chunk:
                    closed = True
                    break
                if len(peer.buf) + len(chunk) > MAX_LINE_BYTES:
                    closed = True
                    break
                peer.buf.extend(chunk)
            self._drain_peer_lines(peer)
        if closed or (condition & (GLib.IO_HUP | GLib.IO_ERR)):
            self._drop_peer(fd)
            return False
        return True

    def _drain_peer_lines(self, peer: _PeerConn) -> None:
        while True:
            idx = peer.buf.find(b'\n')
            if idx < 0:
                break
            raw = bytes(peer.buf[:idx])
            del peer.buf[:idx + 1]
            if not raw.strip():
                continue
            try:
                payload = json.loads(raw.decode('utf-8'))
            except (UnicodeDecodeError, ValueError):
                continue
            if isinstance(payload, dict):
                self.handle_peer_message(peer, payload)

    def handle_peer_message(self, peer: _PeerConn, payload: dict) -> bool:
        """Process one JSON message from an authenticated peer (never trusting payload['pid'])."""
        msg_type = payload.get('type')
        raw_op_id = _clean_text(payload.get('id'), '', limit=128)
        if not raw_op_id:
            return False
        item_id = f'native:{peer.peer_pid}:{raw_op_id}'

        if msg_type == 'finish':
            peer.op_ids.discard(item_id)
            if self._native_items.pop(item_id, None) is not None:
                self._emit_changed()
                return True
            return False

        if msg_type != 'upsert':
            return False

        if item_id not in self._native_items and len(peer.op_ids) >= MAX_OPS_PER_PEER:
            return False

        label = _clean_text(payload.get('label'), 'Background task', limit=160)
        status = _clean_text(payload.get('status'), '', limit=160)
        claimed_app_id = _clean_text(payload.get('app_id'), '', limit=210)
        kind = 'playback' if payload.get('kind') == 'playback' else 'job'

        try:
            total = int(payload.get('total', 0) or 0)
        except (TypeError, ValueError):
            total = 0
        try:
            completed = int(payload.get('completed', 0) or 0)
        except (TypeError, ValueError):
            completed = 0
        if total <= 0:
            completed, total = 0, 0
        else:
            completed = max(0, min(total, completed))

        can_stop = bool(payload.get('can_stop', False))
        stopping = bool(payload.get('stopping', False))

        app_key, app_id, app_name, icon_key, verified = self.desktop_index.verify_peer(
            claimed_app_id,
            peer.peer_exe,
            peer.peer_cmdline,
            peer.peer_comm,
        )

        existing = self._native_items.get(item_id)
        seq = existing.started_seq if existing is not None else self._next_seq()
        item = ActivityItem(
            id=item_id,
            source='native',
            kind=kind,
            app_key=app_key,
            app_id=app_id,
            app_name=app_name,
            icon_key=icon_key,
            label=label,
            status=status,
            completed=completed,
            total=total,
            can_stop=can_stop and not stopping,
            stopping=stopping,
            can_show=True,
            pid=peer.peer_pid,
            verified_app=verified,
            started_seq=seq,
            raw_op_id=raw_op_id,
        )
        self._native_items[item_id] = item
        peer.op_ids.add(item_id)
        self._emit_changed()
        return True

    def _drop_peer(self, fd: int) -> None:
        peer = self._peers.pop(fd, None)
        if peer is None:
            return
        if peer.watch_id and GLib is not None:
            try:
                GLib.source_remove(peer.watch_id)
            except Exception:
                pass
            peer.watch_id = 0
        try:
            peer.sock.close()
        except OSError:
            pass
        removed = False
        for item_id in list(peer.op_ids):
            if self._native_items.pop(item_id, None) is not None:
                removed = True
        peer.op_ids.clear()
        if removed:
            self._emit_changed()

    def set_local(self, item_id: str, *, app_key: str, app_id: str, app_name: str, icon_key: str, label: str,
                  status: str = '', completed: int = 0, total: int = 0, can_stop: bool = False,
                  stopping: bool = False, command=None) -> None:
        """Publish or update work the shell runs itself, such as a print job.

        `command(name, item)` receives 'show' and 'stop' and returns whether it acted.
        """
        existing = self._native_items.get(item_id)
        total = max(0, int(total))
        item = ActivityItem(
            id=item_id, source='native', kind='job', app_key=app_key, app_id=app_id,
            app_name=_clean_text(app_name), icon_key=icon_key, label=_clean_text(label, 'Background task'),
            status=_clean_text(status), completed=max(0, min(total, int(completed))), total=total,
            can_stop=can_stop and not stopping, stopping=stopping, can_show=True, pid=os.getpid(),
            verified_app=True, started_seq=existing.started_seq if existing else self._next_seq(),
            raw_op_id=item_id)
        self._local_handlers[item_id] = command
        if item != existing:
            self._native_items[item_id] = item
            self._emit_changed()

    def drop_local(self, item_id: str) -> None:
        self._local_handlers.pop(item_id, None)
        if self._native_items.pop(item_id, None) is not None:
            self._emit_changed()

    def _send_peer_command(self, item: ActivityItem, command: str) -> bool:
        local = self._local_handlers.get(item.id)
        if callable(local):
            try:
                return bool(local(command, item))
            except Exception:
                return False
        for peer in list(self._peers.values()):
            if item.id in peer.op_ids:
                data = (json.dumps({'type': command, 'id': item.raw_op_id}) + '\n').encode('utf-8')
                try:
                    peer.sock.send(data, socket.MSG_NOSIGNAL | socket.MSG_DONTWAIT)
                    return True
                except OSError:
                    self._drop_peer(peer.sock.fileno())
                    return False
        return False

    # --- MPRIS2 Session-Bus Observer ---

    def _session_bus(self):
        if self._bus is not None:
            return self._bus
        gm = getattr(self.desktop, 'global_menu', None)
        bus = getattr(gm, 'bus', None) if gm is not None else None
        if bus is not None:
            return bus
        if Gio is None:
            return None
        try:
            self._bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
            return self._bus
        except GLib.Error:
            return None

    def _start_mpris_observer(self) -> None:
        bus = self._session_bus()
        if bus is None or Gio is None or GLib is None:
            return
        try:
            sub1 = bus.signal_subscribe(
                'org.freedesktop.DBus',
                'org.freedesktop.DBus',
                'NameOwnerChanged',
                '/org/freedesktop/DBus',
                None,
                Gio.DBusSignalFlags.NONE,
                self._on_name_owner_changed,
            )
            sub2 = bus.signal_subscribe(
                None,
                PROPS_IFACE,
                'PropertiesChanged',
                MPRIS_PATH,
                MPRIS_PLAYER,
                Gio.DBusSignalFlags.NONE,
                self._on_mpris_props_changed,
            )
            self._mpris_watches = [sub1, sub2]
        except Exception:
            self._mpris_watches = []
        self.refresh_mpris()

    def _on_name_owner_changed(self, _bus, _sender, _path, _iface, _signal, params) -> None:
        name, _old, _new = params.unpack()
        if isinstance(name, str) and name.startswith(MPRIS_PREFIX):
            self.refresh_mpris()

    def _on_mpris_props_changed(self, _bus, sender, _path, _iface, _signal, _params) -> None:
        if sender in self._mpris_players:
            self._read_player(sender)
        else:
            self.refresh_mpris()

    def _on_mpris_retry(self) -> bool:
        self._mpris_retry_timer = 0
        self.refresh_mpris()
        return False

    def _retry_mpris(self) -> None:
        if not self._mpris_retry_timer and not self._stopped:
            self._mpris_retry_timer = GLib.timeout_add_seconds(MPRIS_RETRY_SECONDS, self._on_mpris_retry)

    def _dbus_call(self, dest: str, path: str, iface: str, method: str, params=None, done=None) -> bool:
        """Ask without waiting. `done` receives the reply, or None if there was none.

        A player that hangs, or a browser that is paging in, must not hold up
        the panel, so nothing here waits on another program.
        """
        bus = self._session_bus()
        if bus is None or Gio is None or GLib is None:
            return False

        def finished(connection, result):
            try:
                reply = connection.call_finish(result).unpack()
            except GLib.Error:
                reply = None
            if done is not None and not self._stopped:
                done(reply)

        bus.call(dest, path, iface, method, params, None, Gio.DBusCallFlags.NO_AUTO_START,
                 MPRIS_TIMEOUT_MS, None, finished)
        return True

    def refresh_mpris(self) -> None:
        """Find the players on the bus. Their own signals say when one changes."""
        if not self._enable_mpris or self._stopped:
            return
        if self._mpris_listing:
            self._mpris_listing = 'again'
            return
        self._mpris_listing = self._dbus_call(
            'org.freedesktop.DBus', '/org/freedesktop/DBus', 'org.freedesktop.DBus', 'ListNames',
            done=self._players_listed)

    def _players_listed(self, reply) -> None:
        again, self._mpris_listing = self._mpris_listing == 'again', False
        if again:
            self.refresh_mpris()
            return
        if reply is None:
            self._retry_mpris()
            return
        names = sorted(n for n in reply[0] if n.startswith(MPRIS_PREFIX))[:MPRIS_MAX_PLAYERS]
        gone = set(self._mpris_players.values()) - set(names)
        for owner in [o for o, name in self._mpris_players.items() if name in gone]:
            self._drop_player(owner)
        for name in names:
            self._dbus_call('org.freedesktop.DBus', '/org/freedesktop/DBus', 'org.freedesktop.DBus',
                            'GetNameOwner', GLib.Variant('(s)', (name,)),
                            done=lambda owner, name=name: self._player_found(name, owner))
        if names and not self._mpris_watches:
            self._retry_mpris()  # without signals, looking again is the only way

    def _player_found(self, name: str, owner) -> None:
        if owner is None:
            return  # it left again, and NameOwnerChanged says so
        for old in [o for o, known in self._mpris_players.items() if known == name and o != owner[0]]:
            self._drop_player(old)
        self._mpris_players[owner[0]] = name
        self._read_player(owner[0])

    def _drop_player(self, owner: str) -> None:
        self._mpris_players.pop(owner, None)
        self._mpris_roots.pop(owner, None)
        if not self._mpris_players and self._mpris_retry_timer:
            GLib.source_remove(self._mpris_retry_timer)  # it was for a player that has quit
            self._mpris_retry_timer = 0
        if self._mpris_items.pop(f'mpris:{owner}', None) is not None:
            self._emit_changed()

    def _read_player(self, owner: str) -> None:
        """Read one player. Changes that arrive meanwhile lead to one more reading."""
        if owner in self._mpris_reading:
            self._mpris_reading[owner] = True
            return
        self._mpris_reading[owner] = False
        root = self._mpris_roots.get(owner)

        def settled():
            if self._mpris_reading.pop(owner, False) and owner in self._mpris_players:
                self._read_player(owner)

        def played(reply):
            if owner in self._mpris_players:
                if reply is None:
                    self._show_player(owner, {}, {}, 0)
                    self._retry_mpris()
                else:
                    self._show_player(owner, reply[0], *root)
            settled()

        def read_state():
            self._dbus_call(owner, MPRIS_PATH, PROPS_IFACE, 'GetAll',
                            GLib.Variant('(s)', (MPRIS_PLAYER,)), done=played)

        def known(part, reply):
            nonlocal root
            parts[part] = reply[0] if reply else None
            if len(parts) == 2:
                root = parts['root'] or {}, int(parts['pid'] or 0)
                if parts['root'] is not None:  # who a player is does not change
                    self._mpris_roots[owner] = root
                read_state()

        if root is not None:
            read_state()
            return
        parts: dict = {}
        self._dbus_call(owner, MPRIS_PATH, PROPS_IFACE, 'GetAll', GLib.Variant('(s)', (MPRIS_ROOT,)),
                        done=lambda reply: known('root', reply))
        self._dbus_call('org.freedesktop.DBus', '/org/freedesktop/DBus', 'org.freedesktop.DBus',
                        'GetConnectionUnixProcessID', GLib.Variant('(s)', (owner,)),
                        done=lambda reply: known('pid', reply))

    def _show_player(self, owner: str, props: dict, root: dict, pid: int) -> None:
        item_id = f'mpris:{owner}'
        existing = self._mpris_items.get(item_id)
        status = str(props.get('PlaybackStatus') or 'Stopped')
        if status != 'Playing' or not props.get('CanControl', True):
            if existing is not None:
                del self._mpris_items[item_id]
                self._emit_changed()
            return

        def text(value) -> str:
            return value if isinstance(value, str) else ''

        bus_name = self._mpris_players[owner]
        can_raise = bool(root.get('CanRaise', False))
        meta = props.get('Metadata')
        meta = meta if isinstance(meta, dict) else {}
        title = _clean_text(text(meta.get('xesam:title')), '', limit=160)
        artist = meta.get('xesam:artist')
        if isinstance(artist, (list, tuple)):
            artist = ', '.join(str(a) for a in artist if str(a).strip())
        app_key, app_id, app_name, icon_key = self.desktop_index.lookup_mpris(
            text(root.get('DesktopEntry')), text(root.get('Identity')), bus_name, pid=pid
        )
        item = ActivityItem(
            id=item_id,
            source='mpris',
            kind='playback',
            app_key=app_key,
            app_id=app_id,
            app_name=app_name,
            icon_key=icon_key,
            label=title or app_name,
            status=_clean_text(text(artist), '', limit=120),
            can_stop=False,
            can_show=can_raise,
            playback_status=status,
            can_prev=bool(props.get('CanGoPrevious', False)),
            can_play=bool(props.get('CanPlay', True)),
            can_pause=bool(props.get('CanPause', True)),
            can_next=bool(props.get('CanGoNext', False)),
            can_raise=can_raise,
            bus_owner=owner,
            bus_name=bus_name,
            pid=pid,
            verified_app=True,
            started_seq=existing.started_seq if existing is not None else self._next_seq(),
        )
        if existing != item:
            self._mpris_items[item_id] = item
            self._emit_changed()

    def set_mpris_items_for_test(self, items: list[ActivityItem]) -> None:
        self._mpris_items = {item.id: item for item in items}
        self._emit_changed()

    # --- Querying & Commands ---

    def items(self) -> list[ActivityItem]:
        """Return deduplicated live activities sorted in start order."""
        mpris_list = list(self._mpris_items.values())
        native_list = list(self._native_items.values())

        suppressed_native: set[str] = set()
        fallback_map: dict[str, str] = {}
        for mp in mpris_list:
            for nat in native_list:
                is_playback = (nat.kind == 'playback' or (nat.total <= 0 and nat.label.casefold().endswith(' playback')))
                if not is_playback:
                    continue
                if (mp.pid and nat.pid == mp.pid) or nat.app_key == mp.app_key:
                    suppressed_native.add(nat.id)
                    fallback_map.setdefault(mp.id, nat.id)

        merged: list[ActivityItem] = []
        for mp in mpris_list:
            if mp.id in fallback_map:
                mp = replace(mp, fallback_show_id=fallback_map[mp.id], can_show=True)
            merged.append(mp)
        for nat in native_list:
            if nat.id not in suppressed_native:
                merged.append(nat)
        merged.sort(key=lambda it: (it.started_seq, it.id))
        return merged

    def item(self, item_id: str) -> ActivityItem | None:
        return next((a for a in self.items() if a.id == item_id), None)

    def dock_summary(self, app_key: str, window_count: int = 0) -> dict | None:
        """Compute dock 16-unit badge & progress ring state for one app key.

        Never averages unrelated jobs! Only a single measurable job gets a progress ring.
        """
        app_items = [a for a in self.items() if a.app_key == app_key]
        if not app_items:
            return None
        jobs = [a for a in app_items if a.kind != 'playback']
        single_measurable = (len(jobs) == 1 and jobs[0].total > 0)
        if single_measurable:
            progress = jobs[0].progress
            percent = jobs[0].percent
            show_badge = True
            badge = 'job'
        else:
            progress = None
            percent = None
            show_badge = (window_count == 0)
            badge = ('playback' if (not jobs and any(a.kind == 'playback' for a in app_items)) else 'job') if show_badge else ''

        if single_measurable:
            accessible = f'{jobs[0].label}, {percent}%'
        elif len(jobs) == 1:
            accessible = jobs[0].label
        elif len(jobs) > 1:
            accessible = f'{len(jobs)} active tasks'
        else:
            track = app_items[0].label
            accessible = f'Playing {track}' if track else 'Playing'

        return {
            'show_badge': show_badge,
            'badge': badge,
            'progress': progress,
            'percent': percent,
            'count': len(app_items),
            'accessible': accessible,
            'primary_id': app_items[0].id,
            'app_name': app_items[0].app_name,
            'icon_key': app_items[0].icon_key,
            'app_id': app_items[0].app_id,
        }

    def active_app_meta(self) -> dict[str, dict]:
        meta: dict[str, dict] = {}
        for item in self.items():
            if item.app_key not in meta:
                meta[item.app_key] = {
                    'desktop_key': item.app_key if item.app_key.endswith('.desktop') else None,
                    'app_id': item.app_id,
                    'icon_key': item.icon_key,
                    'app_name': item.app_name,
                }
        return meta

    def panel_model(self) -> dict:
        """Build calm top-panel Live Update pill state for the panel."""
        live = self.items()
        reduced = is_reduced_motion()
        if not live:
            return {'visible': False, 'count': 0, 'reducedMotion': reduced}

        measurable = [a for a in live if a.measurable]
        jobs = [a for a in live if a.kind != 'playback']
        primary = measurable[0] if measurable else (jobs[0] if jobs else live[0])

        extra = len(live) - 1
        more_speech = f', and {extra} more' if extra > 0 else ''
        if primary.measurable:
            pct = primary.percent
            kind = 'progress'
            text = primary.label
            suffix = f' · {pct}%'
            compact_text = f'{pct}%'
            acc = f'Live activity: {primary.app_name} {primary.label} {_format_activity_percent_speech(pct)}{more_speech}'
        elif primary.kind == 'playback':
            kind = 'playback'
            text = f'{primary.app_name} · {primary.label}' if primary.label and primary.label != primary.app_name else primary.app_name
            suffix = ''
            compact_text = primary.app_name
            acc = f'Live activity: {primary.app_name} playing {primary.label}{more_speech}'
        else:
            kind = 'job'
            text = f'{primary.app_name} · {primary.label}' if primary.label and primary.label != primary.app_name else primary.app_name
            suffix = ''
            compact_text = primary.app_name
            acc = f'Live activity: {primary.app_name} {primary.label}{more_speech}'

        return {
            'visible': True,
            'count': len(live),
            'kind': kind,
            'progress': primary.progress,
            'percent': primary.percent,
            'text': text,
            'suffix': suffix,
            'compactText': compact_text,
            'accessibleLabel': acc,
            'reducedMotion': reduced,
        }

    def show(self, item_id: str) -> bool:
        target = self.item(item_id)
        if target is None:
            return False
        if target.source == 'native':
            return self._send_peer_command(target, 'show')
        if target.can_raise:
            return self.mpris_action(item_id, 'raise')
        if target.fallback_show_id and target.fallback_show_id in self._native_items:
            return self._send_peer_command(self._native_items[target.fallback_show_id], 'show')
        return False

    def show_app(self, app_key: str) -> bool:
        app_items = [a for a in self.items() if a.app_key == app_key]
        if not app_items:
            return False
        jobs = [a for a in app_items if a.kind != 'playback']
        return self.show((jobs[0] if jobs else app_items[0]).id)

    def stop(self, item_id: str) -> bool:
        target = self._native_items.get(item_id)
        if target is None:
            return False
        return self._send_peer_command(target, 'stop')

    def mpris_action(self, item_id: str, action: str) -> bool:
        target = self._mpris_items.get(item_id)
        if target is None:
            return False
        method_map = {
            'previous': (MPRIS_PLAYER, 'Previous', target.can_prev),
            'next': (MPRIS_PLAYER, 'Next', target.can_next),
            'pause': (MPRIS_PLAYER, 'Pause', target.can_pause),
            'play': (MPRIS_PLAYER, 'Play', target.can_play),
            'play_pause': (MPRIS_PLAYER, 'PlayPause', target.can_pause or target.can_play),
            'raise': (MPRIS_ROOT, 'Raise', target.can_raise),
        }
        spec = method_map.get(action)
        if spec is None or not spec[2]:
            return False
        iface, method, _ = spec
        # Some players change the track without saying so. Look once it has answered.
        return self._dbus_call(target.bus_owner, MPRIS_PATH, iface, method,
                               done=lambda _reply: self._read_player(target.bus_owner)
                               if target.bus_owner in self._mpris_players else None)

    # --- Change Fanout ---

    def _emit_changed(self) -> None:
        if GLib is not None:
            if not self._notify_idle:
                self._notify_idle = GLib.idle_add(self._flush_changed)
        else:
            self._flush_changed()

    def _flush_changed(self) -> bool:
        self._notify_idle = 0

        notifications = getattr(self.desktop, 'notifications', None)
        if notifications is not None and hasattr(notifications, 'changed'):
            notifications.changed()

        launcher = getattr(self.desktop, 'launcher', None)
        if launcher is not None and hasattr(launcher, '_sync_windows'):
            launcher._sync_windows(rebuild=False)

        layers = getattr(self.desktop, 'layers', None)
        if layers is not None:
            if getattr(layers, 'panel', None) is not None:
                layers.panel.redraw()
            layers.dock()

        for cb in list(self._listeners):
            try:
                cb()
            except Exception:
                pass
        return False

    def sync_appearance(self) -> None:
        layers = getattr(self.desktop, 'layers', None)
        if layers is not None and getattr(layers, 'panel', None) is not None:
            layers.panel.redraw()

    def shutdown(self) -> None:
        self._stopped = True
        for attr in ('_notify_idle', '_mpris_retry_timer', '_server_watch'):
            tid = getattr(self, attr, 0)
            if tid and GLib is not None:
                try:
                    GLib.source_remove(tid)
                except Exception:
                    pass
                setattr(self, attr, 0)
        bus = self._session_bus()
        if bus is not None:
            for sub in self._mpris_watches:
                try:
                    bus.signal_unsubscribe(sub)
                except Exception:
                    pass
        self._mpris_watches.clear()
        for fd in list(self._peers):
            self._drop_peer(fd)
        if self._server_sock is not None:
            try:
                self._server_sock.close()
            except OSError:
                pass
            self._server_sock = None
        if self._enable_socket:
            try:
                self.socket_path.unlink(missing_ok=True)
            except OSError:
                pass
