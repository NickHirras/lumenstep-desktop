# SPDX-License-Identifier: GPL-2.0-or-later
"""Live Activities broker (SO_PEERCRED UNIX socket + MPRIS2) and GTK Live Update pill."""
from __future__ import annotations

import configparser
from dataclasses import dataclass, field
import json
import math
import os
from pathlib import Path
import re
import shlex
import socket
import struct
import time

try:
    import cairo
    import gi
    gi.require_version('Atk', '1.0')
    gi.require_version('Gdk', '3.0')
    gi.require_version('Gio', '2.0')
    gi.require_version('Gtk', '3.0')
    gi.require_version('Pango', '1.0')
    gi.require_version('PangoCairo', '1.0')
    from gi.repository import Atk, Gdk, Gio, GLib, Gtk, Pango, PangoCairo
    from notification_ui import SPATIAL_FAST, Spring, reduced_motion as _ui_reduced_motion
except (ImportError, ValueError):  # pragma: no cover - headless unit env without GTK
    cairo = Atk = Gdk = Gio = GLib = Gtk = Pango = PangoCairo = None
    SPATIAL_FAST = (38.0, 0.72)
    Spring = None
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
    'org.lumenstep.dictionary': 'Dictionary',
    'org.lumenstep.chess': 'Chess',
    'org.lumenstep.terminal': 'Terminal',
    'org.lumenstep.projectcenter': 'ProjectCenter',
    'org.lumenstep.interface-builder': 'Interface Builder',
    'org.lumenstep.settings': 'System Settings',
}

_STYLE_DATA = b"""
#bar button#activity-pill { padding: 0 2px; background: transparent; border: none; box-shadow: none; }
#bar button#activity-pill:hover { background: transparent; }
"""
_CSS_INSTALLED = False


def _install_css() -> None:
    global _CSS_INSTALLED
    if _CSS_INSTALLED or Gtk is None or Gdk is None:
        return
    screen = Gdk.Screen.get_default()
    if screen is None:
        return
    provider = Gtk.CssProvider()
    provider.load_from_data(_STYLE_DATA)
    Gtk.StyleContext.add_provider_for_screen(screen, provider, 825)
    _CSS_INSTALLED = True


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
    rt = environ.get('LUMEN_RUN') or environ.get('XDG_RUNTIME_DIR')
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


def _rounded_rect(ctx, x: float, y: float, w: float, h: float, r: float) -> None:
    r = max(0.0, min(r, w / 2.0, h / 2.0))
    ctx.new_sub_path()
    ctx.arc(x + w - r, y + r, r, -math.pi / 2.0, 0.0)
    ctx.arc(x + w - r, y + h - r, r, 0.0, math.pi / 2.0)
    ctx.arc(x + r, y + h - r, r, math.pi / 2.0, math.pi)
    ctx.arc(x + r, y + r, r, math.pi, 1.5 * math.pi)
    ctx.close_path()


def draw_play_icon(ctx, cx: float, cy: float, size: float = 10.0) -> None:
    half_h = size * 0.46
    left = cx - size * 0.28
    right = cx + size * 0.40
    ctx.save()
    ctx.new_path()
    ctx.move_to(left, cy - half_h)
    ctx.line_to(right, cy)
    ctx.line_to(left, cy + half_h)
    ctx.close_path()
    ctx.fill()
    ctx.restore()


def draw_gear_icon(ctx, cx: float, cy: float, size: float = 11.0) -> None:
    outer_r = size * 0.48
    inner_r = size * 0.34
    hole_r = size * 0.16
    teeth = 6
    ctx.save()
    ctx.new_path()
    step = math.tau / teeth
    for i in range(teeth):
        a0 = i * step
        for frac, rad in ((0.0, inner_r), (0.22, outer_r), (0.48, outer_r), (0.70, inner_r)):
            angle = a0 + frac * step - math.pi / 2.0
            px = cx + rad * math.cos(angle)
            py = cy + rad * math.sin(angle)
            if i == 0 and frac == 0.0:
                ctx.move_to(px, py)
            else:
                ctx.line_to(px, py)
    ctx.close_path()
    ctx.new_sub_path()
    ctx.arc_negative(cx, cy, hole_r, math.tau, 0.0)
    ctx.close_path()
    ctx.set_fill_rule(cairo.FILL_RULE_EVEN_ODD)
    ctx.fill()
    ctx.restore()


def draw_progress_ring(ctx, cx: float, cy: float, radius: float, progress: float, track_rgba, arc_rgba, line_width: float = 2.0) -> None:
    p = max(0.0, min(1.0, float(progress)))
    ctx.save()
    ctx.set_line_width(line_width)
    ctx.set_line_cap(cairo.LINE_CAP_ROUND)
    ctx.set_source_rgba(*track_rgba)
    ctx.new_path()
    ctx.arc(cx, cy, radius, 0.0, math.tau)
    ctx.stroke()
    if p > 0.005:
        ctx.set_source_rgba(*arc_rgba)
        ctx.new_path()
        ctx.arc(cx, cy, radius, -math.pi / 2.0, -math.pi / 2.0 + p * math.tau)
        ctx.stroke()
    ctx.restore()


def _format_activity_percent_speech(pct: int) -> str:
    return f'{int(pct)} percent'


class ActivitiesController:
    """Hosts live LMActivity socket + MPRIS2 observer and draws the GTK Live Update pill."""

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
        self._mpris_poll_timer = 0
        self._notify_idle = 0
        self._listeners: list = []
        self._stopped = False

        # GTK Live Update Pill state
        self._pills: dict[object, dict] = {}
        self._reveal_spring = Spring(0.0, SPATIAL_FAST, quantum=0.005) if Spring else None
        self._reveal_timer = 0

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
            GLib.idle_add(self._refresh_mpris_idle)

    def _on_mpris_props_changed(self, _bus, _sender, _path, _iface, _signal, _params) -> None:
        GLib.idle_add(self._refresh_mpris_idle)

    def _refresh_mpris_idle(self) -> bool:
        if not self._stopped:
            self.refresh_mpris()
        return False

    def _on_mpris_poll(self) -> bool:
        if self._stopped:
            return False
        self.refresh_mpris()
        return True

    def _dbus_call(self, bus, dest: str, path: str, iface: str, method: str, params=None):
        return bus.call_sync(
            dest, path, iface, method, params, None,
            Gio.DBusCallFlags.NONE, 300, None,
        )

    def refresh_mpris(self) -> None:
        if not self._enable_mpris or self._stopped:
            return
        bus = self._session_bus()
        if bus is None or Gio is None or GLib is None:
            return
        # Keep a retry while players exist, ListNames fails or a D-Bus watch
        # is unavailable. Otherwise NameOwnerChanged wakes us for the first player.
        if not self._mpris_poll_timer:
            self._mpris_poll_timer = GLib.timeout_add_seconds(2, self._on_mpris_poll)
        try:
            names = sorted(
                n for n in self._dbus_call(
                    bus, 'org.freedesktop.DBus', '/org/freedesktop/DBus',
                    'org.freedesktop.DBus', 'ListNames',
                ).unpack()[0]
                if n.startswith(MPRIS_PREFIX)
            )
        except Exception:
            return

        if not names and self._mpris_watches:
            GLib.source_remove(self._mpris_poll_timer)
            self._mpris_poll_timer = 0

        next_items: dict[str, ActivityItem] = {}
        for bus_name in names:
            try:
                owner = self._dbus_call(
                    bus, 'org.freedesktop.DBus', '/org/freedesktop/DBus',
                    'org.freedesktop.DBus', 'GetNameOwner',
                    GLib.Variant('(s)', (bus_name,)),
                ).unpack()[0]
                props = self._dbus_call(
                    bus, owner, MPRIS_PATH, PROPS_IFACE, 'GetAll',
                    GLib.Variant('(s)', (MPRIS_PLAYER,)),
                ).unpack()[0]
            except Exception:
                continue

            status = str(props.get('PlaybackStatus') or 'Stopped')
            can_control = bool(props.get('CanControl', True))
            if status != 'Playing' or not can_control:
                continue

            identity = ''
            desktop_entry = ''
            can_raise = False
            try:
                root_props = self._dbus_call(
                    bus, owner, MPRIS_PATH, PROPS_IFACE, 'GetAll',
                    GLib.Variant('(s)', (MPRIS_ROOT,)),
                ).unpack()[0]
                if isinstance(root_props.get('Identity'), str):
                    identity = root_props['Identity']
                if isinstance(root_props.get('DesktopEntry'), str):
                    desktop_entry = root_props['DesktopEntry']
                can_raise = bool(root_props.get('CanRaise', False))
            except Exception:
                pass

            pid = 0
            try:
                pid = int(self._dbus_call(
                    bus, 'org.freedesktop.DBus', '/org/freedesktop/DBus',
                    'org.freedesktop.DBus', 'GetConnectionUnixProcessID',
                    GLib.Variant('(s)', (owner,)),
                ).unpack()[0])
            except Exception:
                pid = 0

            meta = props.get('Metadata') or {}
            title = _clean_text(meta.get('xesam:title') if isinstance(meta, dict) else '', '', limit=160)
            raw_artist = meta.get('xesam:artist') if isinstance(meta, dict) else ''
            if isinstance(raw_artist, (list, tuple)):
                artist = _clean_text(', '.join(str(a) for a in raw_artist if str(a).strip()), '', limit=120)
            else:
                artist = _clean_text(raw_artist, '', limit=120)

            app_key, app_id, app_name, icon_key = self.desktop_index.lookup_mpris(
                desktop_entry, identity, bus_name, pid=pid
            )
            item_id = f'mpris:{owner}'
            existing = self._mpris_items.get(item_id)
            seq = existing.started_seq if existing is not None else self._next_seq()
            track_label = title or app_name
            next_items[item_id] = ActivityItem(
                id=item_id,
                source='mpris',
                kind='playback',
                app_key=app_key,
                app_id=app_id,
                app_name=app_name,
                icon_key=icon_key,
                label=track_label,
                status=artist,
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
                started_seq=seq,
            )

        if next_items != self._mpris_items:
            self._mpris_items = next_items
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
            if mp.id in fallback_map and mp.fallback_show_id != fallback_map[mp.id]:
                mp.fallback_show_id = fallback_map[mp.id]
                mp.can_show = True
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
        """Build calm top-panel Live Update pill state shared by GTK and AppKit."""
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
        bus = self._session_bus()
        if bus is None or Gio is None or GLib is None:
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
        try:
            self._dbus_call(bus, target.bus_owner, MPRIS_PATH, iface, method)
        except Exception:
            return False
        if action in ('pause', 'play', 'play_pause', 'previous', 'next'):
            GLib.timeout_add(40, self._refresh_mpris_idle)
        return True

    # --- Change Fanout ---

    def _emit_changed(self) -> None:
        if GLib is not None:
            if not self._notify_idle:
                self._notify_idle = GLib.idle_add(self._flush_changed)
        else:
            self._flush_changed()

    def _flush_changed(self) -> bool:
        self._notify_idle = 0
        if self._reveal_spring is not None:
            model = self.panel_model()
            dest = 1.0 if model['visible'] else 0.0
            reduced = is_reduced_motion()
            self._reveal_spring.target(dest, spec=SPATIAL_FAST, reduced=reduced)
            if self._reveal_spring.active and not self._reveal_timer and GLib is not None:
                self._reveal_timer = GLib.timeout_add(16, self._tick_reveal)
        self._sync_all_pills()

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
        self._sync_all_pills()
        layers = getattr(self.desktop, 'layers', None)
        if layers is not None and getattr(layers, 'panel', None) is not None:
            layers.panel.redraw()

    def shutdown(self) -> None:
        self._stopped = True
        for attr in ('_notify_idle', '_reveal_timer', '_mpris_poll_timer', '_server_watch'):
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

    # --- GTK Top-Panel Live Update Pill ---

    def _palette(self) -> dict:
        appearance = getattr(getattr(self.desktop, 'settings', None), 'appearance', None)
        if appearance is not None:
            return appearance.effective_palette()
        return {
            'scheme': 'dark',
            'panel_fg': (255, 255, 255),
            'accent': (66, 99, 235),
            'accent_outline': (181, 197, 255),
        }

    def attach(self, view, bar) -> None:
        if Gtk is None:
            return
        _install_css()
        btn = Gtk.Button()
        btn.set_name('activity-pill')
        btn.set_no_show_all(True)
        area = Gtk.DrawingArea()
        area.set_size_request(64, PILL_HEIGHT)
        area.show()
        btn.add(area)
        btn.connect('clicked', lambda _b: self._on_pill_clicked(view))
        area.connect('draw', self._draw_pill, view)
        bar.pack_end(btn, False, False, 4)
        self._pills[view] = {'button': btn, 'area': area, 'compact': False}
        self.sync_view(view)

    def _on_pill_clicked(self, view) -> None:
        settings = getattr(self.desktop, 'settings', None)
        for attr in ('bluetooth_controls', 'network_controls'):
            ctrl = getattr(settings, attr, None)
            if ctrl is not None:
                ctrl.hide()
        for attr in ('clock_popover', 'privacy', 'workspaces'):
            ctrl = getattr(self.desktop, attr, None)
            if ctrl is not None and hasattr(ctrl, 'hide'):
                ctrl.hide()
        notifications = getattr(self.desktop, 'notifications', None)
        if notifications is not None:
            notifications.toggle(view.monitor, focus_activities=True)

    def _make_tnum_layout(self, area, text: str, font_desc):
        layout = area.create_pango_layout(text)
        layout.set_font_description(font_desc)
        attrs = Pango.AttrList()
        attrs.insert(Pango.attr_font_features_new('tnum=1'))
        layout.set_attributes(attrs)
        return layout

    def _measure_pill_width(self, area, compact: bool, model: dict) -> int:
        font = Pango.FontDescription('Inter Semi-Bold 12px')
        max_w = PILL_COMPACT_MAX_WIDTH if compact else PILL_MAX_WIDTH
        icon_w = 18.0
        if compact:
            text = model.get('compactText', '')
            lay = self._make_tnum_layout(area, text, font)
            tw, _ = lay.get_pixel_size()
            return int(max(44, min(max_w, 8 + icon_w + 4 + tw + 9)))
        prefix = model.get('text', '')
        suffix = model.get('suffix', '')
        pl = self._make_tnum_layout(area, prefix, font)
        pw, _ = pl.get_pixel_size()
        sw = 0
        if suffix:
            sl = self._make_tnum_layout(area, suffix, font)
            sw, _ = sl.get_pixel_size()
        return int(max(64, min(max_w, 8 + icon_w + 6 + pw + sw + 10)))

    def sync_view(self, view) -> None:
        info = self._pills.get(view)
        if not info:
            return
        btn = info['button']
        area = info['area']
        model = self.panel_model()
        alloc_w = view.panel.get_allocated_width()
        compact = 1 < alloc_w <= 1152
        info['compact'] = compact
        visible = bool(model.get('visible')) and not getattr(self.desktop, 'layers', None)
        btn.set_visible(visible)
        acc_label = model.get('accessibleLabel') or 'Live activity'
        acc = btn.get_accessible()
        acc.set_name(acc_label)
        acc.set_description('Open Activities in Notifications (Super+N)')
        notifications = getattr(self.desktop, 'notifications', None)
        btn.set_tooltip_text(None if (notifications and notifications.history) else acc_label)
        if visible:
            w = self._measure_pill_width(area, compact, model)
            area.set_size_request(w, PILL_HEIGHT)
            area.queue_draw()

    def _sync_all_pills(self) -> None:
        for view in list(self._pills):
            if view.panel.get_toplevel():
                self.sync_view(view)
            else:
                self._pills.pop(view, None)

    def _tick_reveal(self) -> bool:
        if self._reveal_spring is None or self._stopped:
            self._reveal_timer = 0
            return False
        if is_reduced_motion():
            self._reveal_spring.target(self._reveal_spring.destination, reduced=True)
            self._reveal_timer = 0
            self._sync_all_pills()
            return False
        moving = self._reveal_spring.advance()
        self._sync_all_pills()
        if not moving:
            self._reveal_timer = 0
            return False
        return True

    def _draw_pill(self, area, ctx, view) -> bool:
        model = self.panel_model()
        if not model.get('visible'):
            return False
        info = self._pills.get(view)
        compact = bool(info and info.get('compact'))
        btn = info['button'] if info else None
        flags = btn.get_state_flags() if btn else Gtk.StateFlags.NORMAL
        pressed = bool(flags & Gtk.StateFlags.ACTIVE)
        hovered = bool(flags & Gtk.StateFlags.PRELIGHT)
        notifications = getattr(self.desktop, 'notifications', None)
        is_open = bool(notifications and notifications.history)

        pal = self._palette()
        dark = pal.get('scheme') == 'dark'
        fg = tuple(c / 255.0 for c in pal['panel_fg'][:3])
        accent = tuple(c / 255.0 for c in pal.get('accent_outline', pal['accent'])[:3])

        w = float(area.get_allocated_width())
        h = float(area.get_allocated_height())
        r = h * 0.5

        ctx.save()
        if pressed:
            ctx.translate(w * 0.5, h * 0.5)
            ctx.scale(0.96, 0.96)
            ctx.translate(-w * 0.5, -h * 0.5)
        elif self._reveal_spring is not None and not is_reduced_motion():
            sv = max(0.88, min(1.05, self._reveal_spring.value))
            if abs(sv - 1.0) > 1e-3:
                ctx.translate(w * 0.5, h * 0.5)
                ctx.scale(sv, sv)
                ctx.translate(-w * 0.5, -h * 0.5)

        _rounded_rect(ctx, 0.5, 0.5, w - 1.0, h - 1.0, r)
        base_alpha = 0.28 if dark else 0.18
        if is_open:
            fill_alpha = base_alpha + 0.14
        elif hovered:
            fill_alpha = base_alpha + 0.08
        else:
            fill_alpha = base_alpha
        ctx.set_source_rgba(*accent, min(0.55, fill_alpha))
        ctx.fill_preserve()
        ctx.set_source_rgba(*accent, 0.78 if is_open else (0.58 if dark else 0.52))
        ctx.set_line_width(1.2 if is_open else 1.0)
        ctx.stroke()

        # Leading glyph: progress ring (measurable job), gear (indeterminate job), play triangle (playback)
        cx, cy = 14.5, h * 0.5
        kind = model.get('kind', 'job')
        if kind == 'progress' and model.get('progress') is not None:
            draw_progress_ring(
                ctx, cx, cy, 5.5, model['progress'],
                (*fg, 0.24), (*accent, 1.0), line_width=1.8,
            )
            ctx.set_source_rgba(*fg, 0.92)
            ctx.new_path()
            ctx.arc(cx, cy, 1.7, 0.0, math.tau)
            ctx.fill()
        elif kind == 'playback':
            ctx.set_source_rgba(*fg, 0.95)
            draw_play_icon(ctx, cx, cy, 9.5)
        else:
            ctx.set_source_rgba(*fg, 0.95)
            draw_gear_icon(ctx, cx, cy, 10.5)

        # Text with tabular numerals; keep suffix (` · 42%`) unclipped.
        font = Pango.FontDescription('Inter Semi-Bold 12px')
        tx = 25.0
        right_pad = 9.0
        avail = max(8.0, w - tx - right_pad)
        ctx.set_source_rgba(*fg, 0.98)
        if compact:
            lay = self._make_tnum_layout(area, model.get('compactText', ''), font)
            lay.set_width(int(avail * Pango.SCALE))
            lay.set_ellipsize(Pango.EllipsizeMode.END)
            _, th = lay.get_pixel_size()
            ctx.move_to(tx, (h - th) * 0.5)
            PangoCairo.show_layout(ctx, lay)
        else:
            suffix = model.get('suffix', '')
            prefix = model.get('text', '')
            sw = 0.0
            sl = None
            if suffix:
                sl = self._make_tnum_layout(area, suffix, font)
                sw, _ = sl.get_pixel_size()
            prefix_avail = max(8.0, avail - sw)
            pl = self._make_tnum_layout(area, prefix, font)
            pl.set_width(int(prefix_avail * Pango.SCALE))
            pl.set_ellipsize(Pango.EllipsizeMode.END)
            pw, ph = pl.get_pixel_size()
            ctx.move_to(tx, (h - ph) * 0.5)
            PangoCairo.show_layout(ctx, pl)
            if sl is not None:
                _, sh = sl.get_pixel_size()
                ctx.move_to(tx + min(prefix_avail, pw), (h - sh) * 0.5)
                PangoCairo.show_layout(ctx, sl)
        ctx.restore()
        return False
