# SPDX-License-Identifier: GPL-2.0-or-later
"""Continuity: a phone or tablet paired through KDE Connect, its files, and what it sends.

KDE Connect does the pairing, the encryption and the transfers, and remembers which phones are paired.
LumenStep has no pairing of its own, and does not offer to connect two computers.
"""
from __future__ import annotations

import json
import os
from pathlib import Path
import re
import secrets
import socket
import stat
import struct
import subprocess
import tempfile
import threading
import time
from urllib.parse import unquote, urlsplit

try:
    from gi.repository import Gio, GLib
except (ImportError, ValueError):  # pragma: no cover - pure stdlib unit env
    Gio = GLib = None

MAX_CONTROL_LINE_BYTES = 4 * 1024 * 1024     # the paths of thousands of files
SCAN_SECONDS = 15
CONTINUITY_SOURCE = 'org.lumenstep.continuity'
KDECONNECT_BUS_NAME = 'org.kde.kdeconnect'
KDECONNECT_DAEMON_PATH = '/modules/kdeconnect'
KDECONNECT_DAEMON_IFACE = 'org.kde.kdeconnect.daemon'
KDECONNECT_DEVICE_IFACE = 'org.kde.kdeconnect.device'
KDECONNECT_BATTERY_IFACE = 'org.kde.kdeconnect.device.battery'
KDECONNECT_CONN_IFACE = 'org.kde.kdeconnect.device.connectivity_report'
KDECONNECT_SFTP_IFACE = 'org.kde.kdeconnect.device.sftp'
KDECONNECT_SHARE_IFACE = 'org.kde.kdeconnect.device.share'
HANDHELD = ('phone', 'tablet')


def continuity_runtime_dir() -> Path:
    explicit = os.getenv('LUMEN_CONTINUITY_DIR', '').strip()
    if explicit:
        return Path(explicit)
    base = os.getenv('LUMEN_RUN') or os.getenv('XDG_RUNTIME_DIR') or '/tmp'
    return Path(base) / 'lumenstep-continuity'


def continuity_config_path() -> Path:
    xdg = os.getenv('XDG_CONFIG_HOME', '').strip()
    base = Path(xdg) if xdg.startswith('/') else Path.home() / '.config'
    return base / 'lumenstep' / 'continuity.json'


def continuity_fixture_path() -> Path | None:
    runtime = os.getenv('LUMEN_RUN') or os.getenv('XDG_RUNTIME_DIR')
    if not runtime:
        return None
    return Path(runtime) / 'lumen-continuity-test.json'


def load_continuity_fixture() -> dict | None:
    if os.getenv('LUMEN_CONTINUITY_TEST') != '1':
        return None
    path = continuity_fixture_path()
    if path is None or not path.is_file():
        return None
    try:
        raw = json.loads(path.read_text(encoding='utf-8'))
        return raw if isinstance(raw, dict) else None
    except (OSError, ValueError):
        return None


def _clean_text(raw, fallback: str = '', limit: int = 120) -> str:
    if not isinstance(raw, str):
        return fallback
    cleaned = ' '.join(''.join(ch for ch in raw if ord(ch) >= 0x20 and ord(ch) != 0x7f).split())
    if not cleaned:
        return fallback
    return cleaned[:limit].rstrip()


def _downloads_dir() -> Path:
    chosen = GLib.get_user_special_dir(GLib.UserDirectory.DIRECTORY_DOWNLOAD) if GLib is not None else None
    return Path(chosen) if chosen else Path.home() / 'Downloads'


def _safe_slug(raw: str) -> str:
    cleaned = re.sub(r'[^A-Za-z0-9._-]+', '-', str(raw).strip()).strip('.-')
    return cleaned[:64] or 'device'


def format_bytes(size: int) -> str:
    val = max(0, int(size))
    if val < 1024:
        return f'{val} B'
    if val < 1024 * 1024:
        return f'{val / 1024.0:.1f} KB'
    if val < 1024 * 1024 * 1024:
        return f'{val / (1024.0 * 1024.0):.1f} MB'
    return f'{val / (1024.0 * 1024.0 * 1024.0):.2f} GB'


def validate_drop_filename(name: str) -> str:
    """Strictly reject path traversal, separators, control bytes and empty names."""
    if not isinstance(name, str) or not name:
        raise ValueError('Filename must be a non-empty string')
    if '\x00' in name or any(ord(ch) < 0x20 or ord(ch) == 0x7f for ch in name):
        raise ValueError('Filename contains unsafe control characters')
    if '/' in name or '\\' in name:
        raise ValueError('Filename must not contain path separators')
    if name in ('.', '..') or '..' in name.split('/'):
        raise ValueError('Filename must not traverse directories')
    if name.startswith('.'):
        raise ValueError('Hidden dotfile drops are not permitted')
    if len(name.encode('utf-8')) > 200:
        raise ValueError('Filename exceeds maximum length')
    return name


def _split_filename_stem_ext(filename: str) -> tuple[str, str]:
    p = Path(filename)
    suffixes = p.suffixes
    if len(suffixes) >= 2 and suffixes[-2].lower() == '.tar':
        ext = ''.join(suffixes[-2:])
        stem = filename[:-len(ext)]
        return stem, ext
    if p.suffix and p.stem:
        return p.stem, p.suffix
    return filename, ''


def _atomic_write_json(path: Path, data, mode: int = 0o600) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.parent / f'.{path.name}.{os.getpid()}.{secrets.token_hex(4)}.tmp'
    raw = json.dumps(data, indent=2).encode('utf-8')
    fd = os.open(str(tmp), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, mode)
    with os.fdopen(fd, 'wb') as out:
        out.write(raw)
        out.flush()
        os.fsync(out.fileno())
    os.replace(tmp, path)


# ---------------------------------------------------------------------------
# Zero-Latency Local Drop Intake Classifier
# ---------------------------------------------------------------------------

DROP_IMAGE_EXTENSIONS = frozenset({'.png', '.jpg', '.jpeg', '.webp'})
DROP_AUDIO_EXTENSIONS = frozenset({'.wav', '.mp3', '.m4a', '.ogg', '.opus', '.flac'})
DROP_DOC_EXTENSIONS = frozenset({'.pdf', '.md', '.txt'})


def _read_local_header_bytes(path: Path, limit: int = 64) -> bytes | None:
    """Read up to `limit` header bytes from a regular non-symlink local file."""
    try:
        st = os.lstat(path)
    except OSError:
        return None
    if not stat.S_ISREG(st.st_mode):
        return None
    flags = os.O_RDONLY | getattr(os, 'O_NOFOLLOW', 0)
    try:
        fd = os.open(str(path), flags)
    except OSError:
        return None
    try:
        return os.read(fd, limit)
    except OSError:
        return None
    finally:
        try:
            os.close(fd)
        except OSError:
            pass


def _detect_header_category(header: bytes) -> str:
    """Classify obvious magic headers to block disguised executables or spoofed formats."""
    if not header:
        return 'unknown'
    if (
        header.startswith(b'\x7fELF')
        or header.startswith(b'#!')
        or header.startswith(b'MZ\x90')
        or header.startswith(b'MZ\x00')
        or header.startswith(b'PK\x03\x04')
        or header[:4] in (
            b'\xfe\xed\xfa\xce',
            b'\xfe\xed\xfa\xcf',
            b'\xce\xfa\xed\xfe',
            b'\xcf\xfa\xed\xfe',
            b'\xca\xfe\xba\xbe',
        )
    ):
        return 'unsafe'
    if (
        header.startswith(b'\x89PNG\r\n\x1a\n')
        or header.startswith(b'\xff\xd8\xff')
        or (len(header) >= 12 and header[:4] == b'RIFF' and header[8:12] == b'WEBP')
    ):
        return 'image'
    if (
        (len(header) >= 12 and header[:4] == b'RIFF' and header[8:12] == b'WAVE')
        or header.startswith(b'ID3')
        or (len(header) >= 2 and header[0] == 0xFF and (header[1] & 0xE0) == 0xE0)
        or (len(header) >= 8 and header[4:8] == b'ftyp')
        or header.startswith(b'OggS')
        or header.startswith(b'fLaC')
    ):
        return 'audio'
    if header.startswith(b'%PDF-'):
        return 'pdf'
    return 'unknown'


def classify_drop_intake(file_path: Path | str) -> list[dict]:
    """Zero-latency, zero-network local drop intake classifier inspecting extension + header."""
    if not file_path:
        return []
    p = Path(str(file_path))
    try:
        validate_drop_filename(p.name)
    except ValueError:
        return []
    _, ext = _split_filename_stem_ext(p.name)
    ext = ext.lower()
    if ext not in (DROP_IMAGE_EXTENSIONS | DROP_AUDIO_EXTENSIONS | DROP_DOC_EXTENSIONS):
        return []

    if p.is_symlink():
        return []
    if p.exists():
        header = _read_local_header_bytes(p, 64)
        if header is None:
            return []
        detected = _detect_header_category(header)
        if detected == 'unsafe':
            return []
        if ext in DROP_IMAGE_EXTENSIONS and detected in ('audio', 'pdf'):
            return []
        if ext in DROP_AUDIO_EXTENSIONS and detected in ('image', 'pdf'):
            return []
        if ext == '.pdf' and detected in ('image', 'audio'):
            return []
        if ext in ('.md', '.txt') and (detected in ('image', 'audio', 'pdf') or b'\x00' in header):
            return []

    if ext in DROP_IMAGE_EXTENSIONS:
        return [
            {'id': 'stage_assistant', 'action': 'stage_assistant', 'label': 'Ask Assistant…', 'kind': 'image'},
            {'id': 'inspect_ocr', 'action': 'inspect_ocr', 'label': 'Extract Text (OCR)', 'kind': 'image'},
            {'id': 'open_preview', 'action': 'open_preview', 'label': 'Open in Preview', 'kind': 'image'},
        ]
    if ext in DROP_AUDIO_EXTENSIONS:
        return [
            {'id': 'transcribe_editor', 'action': 'transcribe_editor', 'label': 'Transcribe to Editor', 'kind': 'audio'},
            {'id': 'open_listen', 'action': 'open_listen', 'label': 'Play in Listen', 'kind': 'audio'},
        ]
    return [
        {'id': 'stage_assistant', 'action': 'stage_assistant', 'label': 'Ask Assistant…', 'kind': 'document'},
        {'id': 'open_default', 'action': 'open_default', 'label': 'Open', 'kind': 'document'},
    ]


def _open_desktop_app(desktop, app_name: str, args: list[str] | None = None) -> bool:
    if desktop is None or not callable(getattr(desktop, 'open', None)):
        return False
    if args:
        try:
            desktop.open(app_name, args=list(args))
            return True
        except TypeError:
            desktop.open(app_name)
            return True
    desktop.open(app_name)
    return True


# ---------------------------------------------------------------------------
# KDE Connect on the session bus
# ---------------------------------------------------------------------------

_DEVICE_ID_RE = re.compile(r'^[A-Za-z0-9_]{1,128}$')   # it is part of an object path


class KDEConnectAdapter:
    """What KDE Connect says and does. Every call waits for its answer, so the service makes them from a thread."""

    def __init__(self, *, bus=None, started: Path | None = None):
        self._bus = bus
        self._watches: list[int] = []
        self._started = started     # names the KDE Connect that was started from here, also after a restart of the shell

    def _get_bus(self):
        if self._bus is None and Gio is not None:
            try:
                self._bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
            except GLib.Error:
                return None
        return self._bus

    def _call(self, path: str, iface: str, method: str, params=None, *, timeout: int = 2000,
              name: str = KDECONNECT_BUS_NAME):
        bus = self._get_bus()
        if bus is None:
            raise OSError('no session bus')
        return bus.call_sync(name, path, iface, method, params, None,
                             Gio.DBusCallFlags.NO_AUTO_START, timeout, None).unpack()

    def _does(self, dev_id: str, part: str, iface: str, method: str, params=None, *, timeout: int = 2000) -> bool:
        try:
            self._call(self.device_path(dev_id) + part, iface, method, params, timeout=timeout)
            return True
        except (GLib.Error, OSError, ValueError):
            return False

    @staticmethod
    def device_path(dev_id: str) -> str:
        if not _DEVICE_ID_RE.fullmatch(dev_id):
            raise ValueError('Not a KDE Connect device')
        return f'{KDECONNECT_DAEMON_PATH}/devices/{dev_id}'

    def listen(self, changed, received=None) -> None:
        """Say when KDE Connect comes or goes. With received, also when it has news, and which file it saved."""
        self.quiet()
        bus = self._get_bus()
        if bus is None:
            return

        def news(_bus, _sender, path, iface, member, params, *_extra):
            if iface == KDECONNECT_SHARE_IFACE and member == 'shareReceived':
                dev_id, args = path.removesuffix('/share').rsplit('/', 1)[-1], params.unpack()
                if args and isinstance(args[0], str):
                    received(dev_id, args[0])
                return
            changed()

        def bus_news(_bus, _sender, _path, _iface, member, params, *_extra):
            if member == 'ActivatableServicesChanged' or params.unpack()[0] == KDECONNECT_BUS_NAME:
                changed()

        none = Gio.DBusSignalFlags.NONE
        self._watches = [
            bus.signal_subscribe('org.freedesktop.DBus', 'org.freedesktop.DBus', None, '/org/freedesktop/DBus',
                                 None, none, bus_news),
        ]
        if received is not None:
            self._watches.append(bus.signal_subscribe(KDECONNECT_BUS_NAME, None, None, None, None, none, news))

    def quiet(self) -> None:
        for watch in self._watches:
            self._bus.signal_unsubscribe(watch)
        self._watches = []

    def state(self) -> str:
        """'missing' when it is not installed, 'running' when it answers, else 'silent'. Starts it when it can."""
        def bus_call(method, params=None, timeout=2000):
            return self._call('/org/freedesktop/DBus', 'org.freedesktop.DBus', method, params,
                              timeout=timeout, name='org.freedesktop.DBus')[0]
        try:
            if bus_call('NameHasOwner', GLib.Variant('(s)', (KDECONNECT_BUS_NAME,))):
                return 'running'
            if KDECONNECT_BUS_NAME not in bus_call('ListActivatableNames'):
                return 'missing'
            if bus_call('StartServiceByName', GLib.Variant('(su)', (KDECONNECT_BUS_NAME, 0)), 10000) == 1:
                self._remember(self.owner())
            return 'running'
        except (GLib.Error, OSError):
            return 'silent'

    def owner(self) -> str:
        """The connection that is KDE Connect now, or nothing when it does not run."""
        try:
            return self._call('/org/freedesktop/DBus', 'org.freedesktop.DBus', 'GetNameOwner',
                              GLib.Variant('(s)', (KDECONNECT_BUS_NAME,)), name='org.freedesktop.DBus')[0]
        except (GLib.Error, OSError):
            return ''

    def _remember(self, owner: str) -> None:
        if self._started is not None and owner:
            try:
                self._started.parent.mkdir(parents=True, exist_ok=True)
                _atomic_write_json(self._started, [self._bus.get_guid(), owner])
            except OSError:
                pass

    def _started_here(self, owner: str) -> bool:
        try:
            return json.loads(self._started.read_text(encoding='utf-8')) == [self._bus.get_guid(), owner]
        except (AttributeError, OSError, ValueError):
            return False

    def stop(self, *, whoever: bool = False) -> bool:
        """Quit KDE Connect if it was started from here, or whoever started it. False while it still runs.

        Its settings and pairings stay as they are, for the next time and for other desktops.
        """
        owner = self.owner()
        if owner and (whoever or self._started_here(owner)):
            try:
                self._call('/MainApplication', 'org.qtproject.Qt.QCoreApplication', 'quit', name=owner)
            except (GLib.Error, OSError):
                pass    # it can be gone before it answers
            end = time.monotonic() + 3
            while self.owner() == owner and time.monotonic() < end:
                time.sleep(.05)
        return not self.owner()

    def read(self) -> tuple[str, dict[str, dict]]:
        """How KDE Connect is, and the phones and tablets it knows."""
        state = self.state()
        if state != 'running':
            return state, {}
        try:
            ids = self._call(KDECONNECT_DAEMON_PATH, KDECONNECT_DAEMON_IFACE, 'devices',
                             GLib.Variant('(bb)', (False, False)))[0]
        except (GLib.Error, OSError):
            return 'silent', {}
        found = {}
        for dev_id in ids:
            if _DEVICE_ID_RE.fullmatch(dev_id):
                device = self._read_device(dev_id)
                if device is not None:
                    found[dev_id] = device
        return state, found

    def _properties(self, path: str, iface: str) -> dict:
        try:
            return self._call(path, 'org.freedesktop.DBus.Properties', 'GetAll', GLib.Variant('(s)', (iface,)))[0]
        except (GLib.Error, OSError):
            return {}   # a phone that is away has no battery to ask

    def _read_device(self, dev_id: str) -> dict | None:
        path = self.device_path(dev_id)
        about = self._properties(path, KDECONNECT_DEVICE_IFACE)
        if about.get('type') not in HANDHELD:
            return None
        paired, online, asked, asks = (about.get(name) is True for name in
                                       ('isPaired', 'isReachable', 'isPairRequested', 'isPairRequestedByPeer'))
        device = {
            'id': dev_id,
            'name': _clean_text(about.get('name'), 'Phone', 80),
            'category': 'phone',
            'paired': paired,
            'online': online,
            'asked': asked,
            'asks': asks,
            # KDE Connect always has a code, and makes another when somebody asks. Only that one can be compared.
            'code': _clean_text(about.get('verificationKey'), '', 32) if asked or asks else '',
            'battery': None, 'charging': False, 'networkType': '', 'hotspotAvailable': False,
            'storageMounted': False, 'mountPath': '',
            'source': 'kdeconnect',
        }
        if not (paired and online):
            return device
        power = self._properties(f'{path}/battery', KDECONNECT_BATTERY_IFACE)
        charge = power.get('charge')
        if type(charge) is int and 0 <= charge <= 100:
            device.update(battery=charge, charging=power.get('isCharging') is True)
        network = _clean_text(self._properties(f'{path}/connectivity_report', KDECONNECT_CONN_IFACE)
                              .get('cellularNetworkType'), '', 16)
        device.update(networkType=network, hotspotAvailable=bool(network))
        try:
            if self._call(f'{path}/sftp', KDECONNECT_SFTP_IFACE, 'isMounted')[0]:
                point = self._call(f'{path}/sftp', KDECONNECT_SFTP_IFACE, 'mountPoint')[0]
                device.update(storageMounted=bool(point), mountPath=str(point or ''))
        except (GLib.Error, OSError):
            pass
        return device

    def look(self) -> bool:
        """Ask the network again who is there."""
        try:
            self._call(KDECONNECT_DAEMON_PATH, KDECONNECT_DAEMON_IFACE, 'forceOnNetworkChange')
            return True
        except (GLib.Error, OSError):
            return False

    def ask_to_pair(self, dev_id: str) -> bool:
        return self._does(dev_id, '', KDECONNECT_DEVICE_IFACE, 'requestPairing')

    def answer_pairing(self, dev_id: str, accept: bool) -> bool:
        return self._does(dev_id, '', KDECONNECT_DEVICE_IFACE, 'acceptPairing' if accept else 'cancelPairing')

    def unpair(self, dev_id: str) -> bool:
        return self._does(dev_id, '', KDECONNECT_DEVICE_IFACE, 'unpair')

    def mount(self, dev_id: str) -> str:
        """Where the phone's files are, or nothing. KDE Connect itself gives up on a phone that does not answer."""
        path = self.device_path(dev_id) + '/sftp'
        try:
            if self._call(path, KDECONNECT_SFTP_IFACE, 'mountAndWait', timeout=30000)[0]:
                return str(self._call(path, KDECONNECT_SFTP_IFACE, 'mountPoint')[0] or '')
        except (GLib.Error, OSError):
            pass
        return ''

    def unmount(self, dev_id: str, *, timeout: int = 5000) -> bool:
        return self._does(dev_id, '/sftp', KDECONNECT_SFTP_IFACE, 'unmount', timeout=timeout)

    def share_files(self, dev_id: str, paths: list[Path]) -> bool:
        """Hand KDE Connect the files to send. It shows the transfer and its end itself."""
        uris = [p.absolute().as_uri() for p in paths]
        return self._does(dev_id, '/share', KDECONNECT_SHARE_IFACE, 'shareUrls',
                          GLib.Variant('(as)', (uris,)), timeout=500)


# ---------------------------------------------------------------------------
# ContinuityService
# ---------------------------------------------------------------------------

class ContinuityService:
    """The shell's side of a paired phone, for Settings, Files, the panel and widgets."""

    _is_continuity_service = True

    def __init__(self, desktop=None, *, personal: bool = False, seat: bool = False,
                 runtime_dir: Path | str | None = None, downloads_dir: Path | str | None = None,
                 clock=time.monotonic, bus=None, enable_control_socket: bool = True,
                 on_change=None, on_pairing=None):
        self.desktop = desktop
        self.personal = bool(personal)
        self.seat = bool(seat)
        self.clock = clock
        self.on_change = on_change
        self.on_pairing = on_pairing

        self.runtime_dir = Path(runtime_dir) if runtime_dir is not None else continuity_runtime_dir()
        self.downloads_dir = Path(downloads_dir) if downloads_dir is not None else _downloads_dir()
        self.isolated = not self.personal and os.getenv('LUMEN_CONTINUITY_TEST') != '1'

        self.enabled = False
        self.locked = False
        self.sharing_privacy = False
        self.scanning = False
        self.note = ''
        self.error = ''

        # 'running', 'missing' or 'silent', once KDE Connect was asked. While Continuity is off, 'kept' when it
        # runs on because another app or desktop started it.
        self._service = ''
        self._turned_off = False        # by the person, unlike never turned on
        self._paired_peers: dict[str, dict] = {}
        self._nearby_peers: dict[str, dict] = {}
        self._asked: dict[str, bool] = {}       # phones asked to pair, and whether the question has gone out
        self._pairing_request: dict | None = None
        self._pairing_seq = 0
        self._opening: set[str] = set()         # phones whose files are being opened
        self._completed_drops: list[dict] = []
        self._active_hotspot_device: str | None = None
        self._scan_ends = 0.0
        self._reading = self._read_again = False
        self._refresh_timer = 0

        self._kdeconnect = KDEConnectAdapter(bus=bus, started=self.runtime_dir / 'kdeconnect-started.json')
        self._control_sock: socket.socket | None = None
        self._control_watch = 0
        self._tick_timer = 0
        self._stopped = False

        self._load_persisted_state()
        self._sync_fixture_if_present()
        if enable_control_socket and (self.personal or os.getenv('LUMEN_CONTINUITY_TEST') == '1' or runtime_dir is not None):
            self._start_control_socket()
        if self.enabled:
            self._listen()
        elif self._turned_off:
            self._end_kde_connect()
        if GLib is not None and desktop is not None:
            self._tick_timer = GLib.timeout_add_seconds(1, self._on_tick)

    # --- What is kept, and what Files reads ---

    def _load_persisted_state(self) -> None:
        if not self.personal:
            return
        try:
            raw = json.loads(continuity_config_path().read_text(encoding='utf-8'))
        except (OSError, ValueError):
            return
        self.enabled = isinstance(raw, dict) and raw.get('enabled') is True
        self._turned_off = isinstance(raw, dict) and raw.get('enabled') is False

    def _save_persisted_state(self) -> None:
        if not self.personal:
            return
        try:
            _atomic_write_json(continuity_config_path(), {'enabled': self.enabled})
        except OSError:
            pass

    def _write_bridge_files(self) -> None:
        if self.isolated:
            return
        peers_list, mounts = [], {}
        if self.enabled and not self.locked:
            for p in self._paired_peers.values():
                peers_list.append({'id': p['id'], 'name': p['name'], 'category': p.get('category', 'phone'),
                                   'online': bool(p.get('online', True))})
                if p.get('storageMounted') and p.get('mountPath'):
                    mounts[p['name']] = p['mountPath']
        try:
            self.runtime_dir.mkdir(parents=True, exist_ok=True)
            _atomic_write_json(self.runtime_dir / 'peers.json', peers_list, mode=0o600)
            _atomic_write_json(self.runtime_dir / 'mounts.json', mounts, mode=0o600)
        except OSError:
            pass

    def _sync_fixture_if_present(self) -> None:
        fix = load_continuity_fixture()
        if fix is None:
            return
        self.enabled = bool(fix.get('enabled', True))
        self._service = str(fix.get('service') or 'running')
        for key, kept in (('pairedDevices', self._paired_peers), ('nearbyDevices', self._nearby_peers)):
            for raw in fix.get(key) or ():
                if isinstance(raw, dict) and raw.get('id'):
                    kept[str(raw['id'])] = {
                        'online': True, 'battery': None, 'charging': False, 'networkType': '', 'hotspotAvailable': False,
                        'storageMounted': False, 'mountPath': '', 'category': 'phone', 'source': 'fixture', **raw,
                        'id': str(raw['id']), 'name': _clean_text(raw.get('name'), 'Phone', 80)}
        self._write_bridge_files()

    # --- Saying things ---

    def _emit_change(self) -> None:
        self._write_bridge_files()
        if callable(self.on_change):
            self.on_change()

    def _post_drop_completed_notice(self, rec: dict) -> None:
        if self.locked:
            return
        # While the screen is shared, Notifications shows no banner and hides its list. The file waits there.
        host = getattr(self.desktop, 'notifications', None) if self.desktop is not None else None
        if host is None:
            return
        oid = str(rec.get('offer_id') or '')
        fname = str(rec.get('filename') or 'File')
        sender = str(rec.get('source_name') or 'Paired Device')
        sz_label = str(rec.get('sizeLabel') or format_bytes(int(rec.get('size') or 0)))
        actions = rec.get('intake_actions') or []
        primary = actions[0] if actions else {'action': 'reveal_files', 'label': 'Show in Files'}
        act_id = str(primary.get('action') or 'reveal_files')
        act_label = str(primary.get('label') or 'Show in Files')
        summary = f'Received {fname}'
        body = f'From {sender} · Saved to Downloads ({sz_label})'
        if callable(getattr(host, 'shell_notice', None)):
            try:
                host.shell_notice(
                    f'continuity-saved-{oid}',
                    source=CONTINUITY_SOURCE,
                    level='new',
                    summary=summary,
                    body=body,
                    action=act_label,
                    opens=lambda offer=oid, action_name=act_id: self.run_drop_intake_action(offer, action_name),
                )
                return
            except Exception:
                pass
        if callable(getattr(host, 'notify', None)):
            try:
                host.notify(
                    None,
                    'Continuity',
                    0,
                    'org.lumenstep.files',
                    summary,
                    body,
                    ['default', act_label],
                    {'desktop-entry': 'org.lumenstep.files'},
                    5000,
                )
            except Exception:
                pass

    def _clear_drop_completed_notice(self, offer_id: str) -> None:
        host = getattr(self.desktop, 'notifications', None) if self.desktop is not None else None
        if host is not None and callable(getattr(host, 'clear_notice', None)):
            try:
                host.clear_notice(f'continuity-saved-{offer_id}')
            except Exception:
                pass

    def _could_not(self, summary: str, body: str) -> None:
        """Say what did not happen where the person is: the request may have come from Files or a widget."""
        self.error = f'{summary}. {body}'
        host = getattr(self.desktop, 'notifications', None) if self.desktop is not None else None
        if not self.locked and callable(getattr(host, 'shell_notice', None)):
            try:
                host.shell_notice('continuity-failed', source=CONTINUITY_SOURCE, level='new', summary=summary, body=body)
            except Exception:
                pass
        self._emit_change()

    # --- On, off, locked ---

    def set_enabled(self, enabled: bool) -> None:
        want = bool(enabled)
        if self.enabled == want:
            return
        self.enabled = want
        self.error = self.note = ''
        if want:
            self._listen()
        else:
            mounted = [p['id'] for p in self._paired_peers.values()
                       if p.get('storageMounted') and p.get('source') == 'kdeconnect']
            self._forget_devices()
            self._end_kde_connect(mounted)
        self._save_persisted_state()
        self._emit_change()

    def _end_kde_connect(self, mounted=()) -> None:
        """Off means that a phone reaches nothing here: KDE Connect also shares the clipboard and controls players."""
        if self._no_kde_connect():
            return
        self._kdeconnect.listen(self._news)

        def end():
            for dev_id in mounted:
                self._kdeconnect.unmount(dev_id)
            return self.enabled or self._kdeconnect.stop()
        self._in_background(end, self._ended)

    def _ended(self, gone: bool) -> None:
        service = '' if gone else 'kept'
        if not self.enabled and service != self._service:
            self._service = service
            self._emit_change()

    def stop_kde_connect(self) -> None:
        """The person asks to stop the one that another app started."""
        if self.enabled or self._no_kde_connect():
            return

        def done(gone):
            self._ended(gone)
            if not gone and not self.enabled:
                self._could_not('KDE Connect is still running', 'Close the app that uses it, or sign out and back in.')
        self.error = ''
        self._in_background(lambda: self._kdeconnect.stop(whoever=True), done)

    def _forget_devices(self) -> None:
        self._paired_peers.clear()
        self._nearby_peers.clear()
        self._asked.clear()
        self._opening.clear()
        self._active_hotspot_device = None
        self._service = ''
        self.scanning = False
        self._take_request(None)

    def set_locked(self, locked: bool) -> None:
        flag = bool(locked)
        if self.locked == flag:
            return
        self.locked = flag
        if flag:
            for d in self._completed_drops:
                self._clear_drop_completed_notice(d['offer_id'])
        self._emit_change()

    def set_sharing_privacy(self, active: bool) -> None:
        if self.sharing_privacy != bool(active):
            self.sharing_privacy = bool(active)
            self._emit_change()

    def _on_tick(self) -> bool:
        if self._stopped:
            return False
        self.check_timers()
        return True

    def check_timers(self) -> bool:
        """The lock screen, the end of a search, and what Files left when it could not reach the socket."""
        changed = False
        rt_lock = Path(os.getenv('LUMEN_RUN') or os.environ.get('XDG_RUNTIME_DIR') or '/tmp') / 'locked'
        if self.seat and rt_lock.exists() != self.locked and os.getenv('LUMEN_CONTINUITY_TEST') != '1':
            self.set_locked(rt_lock.exists())
            changed = True
        if self.scanning and self.clock() >= self._scan_ends:
            self.scanning = False
            changed = True
        if self._poll_outbox():
            changed = True
        if changed:
            self._emit_change()
        return changed

    def _poll_outbox(self) -> bool:
        outbox = self.runtime_dir / 'outbox'
        if not outbox.is_dir():
            return False
        processed = False
        for entry in sorted(outbox.glob('*.json')):
            try:
                req = json.loads(entry.read_text(encoding='utf-8'))
            except (OSError, ValueError):
                req = None
            entry.unlink(missing_ok=True)
            if isinstance(req, dict):
                self._handle_control_message(req)
                processed = True
        return processed

    # --- What KDE Connect knows ---

    def _in_background(self, job, done=None) -> None:
        """Run job away from the desktop, which must not wait for a phone, and hand its answer to done here."""
        def finish(answer):
            if not self._stopped:
                done(answer)
            return False

        def work():
            answer = job()
            if done is not None:
                GLib.idle_add(finish, answer)

        threading.Thread(target=work, daemon=True).start()

    def _no_kde_connect(self) -> bool:
        return self.isolated or Gio is None or os.getenv('LUMEN_CONTINUITY_TEST') == '1'

    def _listen(self) -> None:
        if self._no_kde_connect():
            return
        self._kdeconnect.listen(self._news, self.receive_file)
        self.refresh()

    def _news(self) -> None:
        """A phone can have a lot to say at once. Read it all a moment later, once."""
        if not self._refresh_timer and not self._stopped:
            self._refresh_timer = GLib.timeout_add(250, self._after_news)

    def _after_news(self) -> bool:
        self._refresh_timer = 0
        self.refresh()
        return False

    def refresh(self) -> None:
        if self._stopped:
            return
        if not self.enabled:
            self._in_background(lambda: not self._kdeconnect.owner(), self._ended)
            return
        if self._reading:
            self._read_again = True
            return
        self._reading = True
        self._in_background(self._kdeconnect.read, self._take)

    def _take(self, answer) -> None:
        self._reading = False
        again, self._read_again = self._read_again, False
        if self.enabled:
            self._apply(*answer)
            if again:
                self.refresh()

    def _apply(self, state: str, devices: dict[str, dict]) -> None:
        paired = {i: d for i, d in devices.items() if d['paired']}
        nearby = {i: d for i, d in devices.items() if not d['paired'] and d['online']}
        before = (self._service, self._paired_peers, self._nearby_peers, self.note, self.error)
        for dev_id in list(self._asked):
            device = devices.get(dev_id)
            if device is not None and device['paired']:
                self.note, self.error = f'Paired with {device["name"]}.', ''
            elif device is not None and (device['asked'] or not self._asked[dev_id]):
                continue
            else:
                name = device['name'] if device is not None else 'The phone'
                self.note, self.error = '', f'{name} did not accept. Unlock it, keep KDE Connect open on it, then choose Pair again.'
            del self._asked[dev_id]
        self._service, self._paired_peers, self._nearby_peers = state, paired, nearby
        self._take_request(next((d for d in nearby.values() if d['asks']), None))
        if before != (self._service, self._paired_peers, self._nearby_peers, self.note, self.error):
            self._emit_change()

    def set_scanning(self, scanning: bool) -> None:
        self.scanning = bool(scanning) and self.enabled
        if self.scanning:
            self.error = self.note = ''
            self._scan_ends = self.clock() + SCAN_SECONDS
            if not self.isolated and os.getenv('LUMEN_CONTINUITY_TEST') != '1':
                self._in_background(self._kdeconnect.look, lambda _found: self.refresh())
        self._emit_change()

    # --- Pairing: KDE Connect's, with its code on both screens ---

    def pair_nearby_device(self, dev_id: str) -> bool:
        """Ask a phone to pair. The person compares the code and accepts on the phone."""
        device = self._nearby_peers.get(dev_id)
        if not self.enabled or self.locked or dev_id in self._asked:
            return False
        if device is None:
            self.error = 'That phone is no longer nearby. Open KDE Connect on it, then look again.'
            self._emit_change()
            return False
        self._asked[dev_id] = False
        self.error = self.note = ''

        def asked(ok):
            if ok and dev_id in self._asked:
                self._asked[dev_id] = True
            elif not ok and self._asked.pop(dev_id, None) is not None:
                self.error = f'Couldn’t ask {device["name"]} to pair. Unlock it, keep it on the same network, then try again.'
                self._emit_change()
            self.refresh()

        self._in_background(lambda: self._kdeconnect.ask_to_pair(dev_id), asked)
        self._emit_change()
        return True

    def cancel_pairing(self, dev_id: str) -> None:
        if self._asked.pop(dev_id, None) is not None:
            self._in_background(lambda: self._kdeconnect.answer_pairing(dev_id, False), lambda _ok: self.refresh())
            self._emit_change()

    def _take_request(self, device: dict | None) -> None:
        """A phone asks to pair, or no longer does."""
        old = self._pairing_request
        if device is None:
            new = None
        elif old is not None and (old['deviceId'], old['displayCode']) == (device['id'], device['code']):
            return
        else:
            self._pairing_seq += 1
            new = {'id': self._pairing_seq, 'deviceId': device['id'], 'deviceName': device['name'],
                   'kind': 'confirm', 'displayCode': device['code'], 'source': 'continuity'}
        self._pairing_request = new
        if new != old and callable(self.on_pairing):
            self.on_pairing(None if self.locked else new)

    def reply_pairing(self, req_id: int, accepted: bool) -> bool:
        """Accept or refuse the phone that asked."""
        request = self._pairing_request
        if request is None or request['id'] != req_id or not self.enabled or self.locked:
            return False
        dev_id, name = request['deviceId'], request['deviceName']
        self._pairing_request = None

        def answered(ok):
            if accepted:
                self.note = f'Paired with {name}.' if ok else ''
                self.error = '' if ok else f'Couldn’t pair with {name}. Ask again from the phone.'
                self._emit_change()
            self.refresh()

        self._in_background(lambda: self._kdeconnect.answer_pairing(dev_id, bool(accepted)), answered)
        self._emit_change()
        return True

    def unpair_device(self, dev_id: str) -> bool:
        """KDE Connect forgets the phone, and what was open on it closes."""
        peer = self._paired_peers.get(dev_id)
        if peer is None:
            return False
        name = peer['name']

        def gone(ok):
            if ok:
                self._paired_peers.pop(dev_id, None)
                if self._active_hotspot_device == dev_id:
                    self._active_hotspot_device = None
                self.note, self.error = f'Unpaired {name}.', ''
            else:
                self.error = f'Couldn’t unpair {name}. Try again.'
            self._emit_change()
            self.refresh()

        if peer.get('source') != 'kdeconnect':
            gone(True)
            return True

        def forget():
            if peer.get('storageMounted'):
                self._kdeconnect.unmount(dev_id)
            return self._kdeconnect.unpair(dev_id)

        self._in_background(forget, gone)
        return True

    # --- The phone's files ---

    def set_storage_mounted(self, dev_id: str, mounted: bool) -> bool:
        peer = self._paired_peers.get(dev_id)
        if peer is None or not self.enabled or dev_id in self._opening or peer.get('source') != 'kdeconnect':
            return False
        name = peer['name']
        self._opening.add(dev_id)
        self.error = self.note = ''

        def opened(point):
            self._opening.discard(dev_id)
            now = self._paired_peers.get(dev_id)
            if now is None:
                return
            if not point:
                # An empty folder in its place would look like a phone with nothing on it.
                self._could_not(f'Couldn’t open the files on {name}', 'Unlock it, keep it on the same network, then try again.')
                return
            now.update(storageMounted=True, mountPath=point)
            self.note = f'The files on {name} are in Files.'
            self._emit_change()

        def closed(ok):
            self._opening.discard(dev_id)
            now = self._paired_peers.get(dev_id)
            if ok and now is not None:
                now.update(storageMounted=False, mountPath='')
                self.note = f'Closed the files on {name}.'
            elif not ok:
                self.error = f'Couldn’t close the files on {name}. Close what is open from it, then try again.'
            self._emit_change()

        if mounted:
            self._in_background(lambda: self._kdeconnect.mount(dev_id), opened)
        else:
            self._in_background(lambda: self._kdeconnect.unmount(dev_id), closed)
        self._emit_change()
        return True

    # --- Phone Hotspot (Network Popover) ---

    def phone_hotspot(self) -> dict | None:
        if not self.enabled or self.locked:
            return None
        for pid, peer in self._paired_peers.items():
            if peer.get('online') and peer.get('hotspotAvailable'):
                return {
                    'available': True,
                    'deviceId': pid,
                    'name': peer['name'],
                    'battery': peer.get('battery'),
                    'charging': bool(peer.get('charging', False)),
                    'networkType': str(peer.get('networkType') or 'Cellular'),
                    'connected': self._active_hotspot_device == pid,
                    'connecting': False,
                }
        return None

    def toggle_phone_hotspot(self, device_id: str | None, connect: bool) -> bool:
        hotspot = self.phone_hotspot()
        if hotspot is None or (device_id and device_id != hotspot['deviceId']):
            return False
        if self.personal:
            # The phone does not say which network is its hotspot, and nothing here can turn it on.
            self._could_not(f'Join the hotspot on {hotspot["name"]} in Wi-Fi',
                            'Turn on the hotspot on the phone, then choose its network in the Wi-Fi list.')
            return False
        self._active_hotspot_device = hotspot['deviceId'] if connect else None
        self._emit_change()
        return True

    # --- Files the phone sent ---

    def receive_file(self, dev_id: str, url: str) -> None:
        """KDE Connect saved a file in Downloads. Offer what can be done with it."""
        peer = self._paired_peers.get(dev_id)
        parts = urlsplit(url)
        if peer is None or not self.enabled or parts.scheme != 'file' or parts.netloc:
            return
        path = Path(unquote(parts.path))
        try:
            st = os.lstat(path)
            if (not stat.S_ISREG(st.st_mode) or st.st_uid != os.getuid()
                    or path.parent.resolve() != self.downloads_dir.resolve()):
                return
        except (OSError, ValueError):
            return
        rec = {
            'offer_id': f'drop-{secrets.token_hex(6)}',
            'filename': path.name,
            'path': str(path),
            'size': st.st_size,
            'sizeLabel': format_bytes(st.st_size),
            'source_id': dev_id,
            'source_name': peer['name'],
            'intake_actions': classify_drop_intake(path),
        }
        self._completed_drops.append(rec)
        del self._completed_drops[:-20]
        self._post_drop_completed_notice(rec)
        self._emit_change()

    def _is_session_locked(self) -> bool:
        if self.locked:
            return True
        if (self.runtime_dir / 'locked').exists():
            return True
        parent = self.runtime_dir.parent
        if parent != Path('/tmp') and (parent / 'locked').exists():
            return True
        env_run = (os.getenv('LUMEN_RUN') or '').strip()
        if env_run and Path(env_run) != Path('/tmp') and (Path(env_run) / 'locked').exists():
            return True
        return False

    def _revalidate_completed_drop_file(self, offer_id: str) -> tuple[dict, Path, os.stat_result]:
        self.check_timers()
        if not self.enabled:
            raise ValueError('Continuity is disabled')
        if self._is_session_locked():
            raise ValueError('Unlock the desktop before opening received files')
        rec = next((d for d in reversed(self._completed_drops) if d.get('offer_id') == offer_id), None)
        if rec is None:
            raise ValueError('Completed drop is no longer available')
        raw_path = str(rec.get('path') or '').strip()
        if not raw_path:
            raise ValueError('Completed drop path is missing')
        p = Path(raw_path)
        if p.is_symlink() or p.parent.is_symlink():
            raise ValueError('Refusing to open symlinked drop path')
        try:
            st = os.lstat(p)
        except OSError as err:
            raise ValueError('Received file is no longer in Downloads') from err
        if not stat.S_ISREG(st.st_mode):
            raise ValueError('Received path is not a regular file')
        if st.st_uid != os.getuid():
            raise ValueError('Received file is not owned by the current user')
        try:
            if p.resolve().parent != self.downloads_dir.resolve():
                raise ValueError('Received file moved outside Downloads')
        except OSError as err:
            raise ValueError('Could not verify received file location') from err
        return rec, p, st

    @staticmethod
    def _read_regular_bytes_nofollow(path: Path, max_bytes: int) -> bytes:
        flags = os.O_RDONLY | getattr(os, 'O_NOFOLLOW', 0)
        fd = os.open(str(path), flags)
        try:
            st = os.fstat(fd)
            if not stat.S_ISREG(st.st_mode) or st.st_uid != os.getuid():
                raise ValueError('File failed ownership or regular-file check')
            if st.st_size > max_bytes:
                raise ValueError('Received file is too large for inline staging')
            chunks: list[bytes] = []
            rem = max_bytes
            while rem > 0:
                buf = os.read(fd, min(65536, rem))
                if not buf:
                    break
                chunks.append(buf)
                rem -= len(buf)
            return b''.join(chunks)
        finally:
            try:
                os.close(fd)
            except OSError:
                pass

    def _prepare_image_bytes_for_assistant(self, image_path: Path) -> tuple[bytes, int, int]:
        raw = self._read_regular_bytes_nofollow(image_path, 16 * 1024 * 1024)
        if len(raw) >= 24 and raw[:8] == b'\x89PNG\r\n\x1a\n' and raw[12:16] == b'IHDR':
            w, h = struct.unpack('>II', raw[16:24])
            return raw, int(w), int(h)
        try:
            from io import BytesIO
            from PIL import Image
            with Image.open(BytesIO(raw)) as im:
                w, h = im.size
                buf = BytesIO()
                im.save(buf, format='PNG')
                return buf.getvalue(), int(w), int(h)
        except Exception:
            return raw, 0, 0

    def _read_document_excerpt_offline(self, doc_path: Path, size_bytes: int, source_name: str) -> str:
        ext = doc_path.suffix.lower()
        if ext in ('.md', '.txt'):
            raw = self._read_regular_bytes_nofollow(doc_path, 65536)
            txt = raw.decode('utf-8', errors='replace')
            cleaned = ''.join(ch for ch in txt if ch in ('\n', '\t') or (ord(ch) >= 0x20 and ord(ch) != 0x7f))
            return cleaned[:8000].strip() or f'Document: {doc_path.name}'
        if ext == '.pdf':
            header = _read_local_header_bytes(doc_path, 8) or b''
            pdftotext = shutil.which('pdftotext')
            if pdftotext and header.startswith(b'%PDF-'):
                try:
                    proc = subprocess.run(
                        [pdftotext, '-f', '1', '-l', '3', '-nopgbrk', str(doc_path), '-'],
                        stdin=subprocess.DEVNULL,
                        capture_output=True,
                        text=True,
                        timeout=2.5,
                        check=False,
                    )
                    if proc.returncode == 0 and (proc.stdout or '').strip():
                        excerpt = ''.join(
                            ch for ch in proc.stdout if ch in ('\n', '\t') or (ord(ch) >= 0x20 and ord(ch) != 0x7f)
                        ).strip()[:8000]
                        if excerpt:
                            return excerpt
                except (OSError, subprocess.SubprocessError):
                    pass
            return f'PDF document from {source_name}: {doc_path.name} ({format_bytes(size_bytes)})'
        return f'Document from {source_name}: {doc_path.name}'

    def _transcribe_audio_memo_offline(self, audio_path: Path, source_name: str) -> str:
        """Transcribe an audio memo 100% locally via whisper-cli / test fixture (zero cloud upload)."""
        if os.getenv('LUMEN_CONTINUITY_TEST') == '1':
            fix = load_continuity_fixture() or {}
            per_file = fix.get('transcripts') if isinstance(fix.get('transcripts'), dict) else {}
            if isinstance(per_file.get(audio_path.name), str) and per_file[audio_path.name].strip():
                return per_file[audio_path.name].strip()
            if isinstance(fix.get('transcript'), str) and fix['transcript'].strip():
                return fix['transcript'].strip()
            return f'Offline transcript of {audio_path.name} from {source_name}.'

        import dictation

        backend = dictation.discover_backend(runtime_dir=self.runtime_dir)
        if not backend.get('ready') or backend.get('backend') == 'unavailable':
            raise ValueError('Prepare an offline speech model in System Settings → Input Devices → Voice Dictation first.')

        tmp_wav: Path | None = None
        target_wav = audio_path
        try:
            ffmpeg_bin = shutil.which('ffmpeg')
            if audio_path.suffix.lower() != '.wav' or ffmpeg_bin:
                if not ffmpeg_bin and audio_path.suffix.lower() != '.wav':
                    raise ValueError('ffmpeg is required to decode compressed audio memos offline.')
                if ffmpeg_bin:
                    self.runtime_dir.mkdir(parents=True, exist_ok=True)
                    fd, tmp_name = tempfile.mkstemp(prefix='.lumen-memo-', suffix='.wav', dir=str(self.runtime_dir))
                    os.fchmod(fd, 0o600)
                    os.close(fd)
                    tmp_wav = Path(tmp_name)
                    conv = subprocess.run(
                        [
                            ffmpeg_bin, '-nostdin', '-v', 'error', '-y',
                            '-i', str(audio_path),
                            '-ar', '16000', '-ac', '1', '-c:a', 'pcm_s16le',
                            str(tmp_wav),
                        ],
                        stdin=subprocess.DEVNULL,
                        capture_output=True,
                        text=True,
                        timeout=60.0,
                        check=False,
                    )
                    if conv.returncode == 0 and tmp_wav.is_file() and tmp_wav.stat().st_size > 44:
                        target_wav = tmp_wav

            if backend['backend'] == 'whisper_vulkan':
                cfg = backend.get('config') or {}
                cmd = [
                    'nice', '-n', '15',
                    *dictation.build_whisper_cli_command(
                        backend['binary'],
                        backend['model_path'],
                        target_wav,
                        use_gpu=bool(cfg.get('use_gpu', True)),
                    ),
                ]
                run_env = os.environ.copy()
                if cfg.get('vk_visible_devices'):
                    run_env['GGML_VK_VISIBLE_DEVICES'] = str(cfg['vk_visible_devices'])
                proc = subprocess.run(
                    cmd,
                    stdin=subprocess.DEVNULL,
                    capture_output=True,
                    text=True,
                    timeout=120.0,
                    check=False,
                    env=run_env,
                )
                if proc.returncode != 0:
                    raise ValueError('Local whisper-cli transcription failed.')
                cleaned = dictation.clean_whisper_raw_output(proc.stdout or '')
            elif backend['backend'] == 'faster_whisper':
                cmd = dictation.build_faster_whisper_command(target_wav, str(backend.get('model') or 'small.en'))
                proc = subprocess.run(
                    cmd,
                    stdin=subprocess.DEVNULL,
                    capture_output=True,
                    text=True,
                    timeout=120.0,
                    check=False,
                )
                if proc.returncode != 0:
                    raise ValueError('Local faster-whisper transcription failed.')
                cleaned = dictation.clean_whisper_raw_output(proc.stdout or '')
            else:
                cleaned = f'Offline transcript of {audio_path.name} from {source_name}.'
            return cleaned or '(No speech detected in audio memo.)'
        finally:
            if tmp_wav is not None:
                tmp_wav.unlink(missing_ok=True)

    def run_drop_intake_action(self, offer_id: str, action: str) -> dict:
        """Execute one user-chosen intake action on a completed Continuity drop."""
        rec, saved_path, st = self._revalidate_completed_drop_file(offer_id)
        live_actions = classify_drop_intake(saved_path)
        clean_action = (action or '').strip()
        matched = next((a for a in live_actions if a['action'] == clean_action), None)
        if matched is None and clean_action != 'reveal_files':
            raise ValueError(f'Intake action {clean_action!r} is not supported for {saved_path.name}')
        self.error = ''

        if clean_action == 'stage_assistant':
            kind = matched['kind'] if matched else 'document'
            assistant = getattr(self.desktop, 'assistant', None) if self.desktop is not None else None
            if kind == 'image':
                img_bytes, w, h = self._prepare_image_bytes_for_assistant(saved_path)
                if assistant is not None and callable(getattr(assistant, 'stage_inspect_attachment', None)) and img_bytes:
                    staged = assistant.stage_inspect_attachment(
                        png_bytes=img_bytes,
                        width=w,
                        height=h,
                        region_label=saved_path.name,
                        open_ui=True,
                    )
                    self.note = f'Staged {saved_path.name} in Assistant.'
                    self._emit_change()
                    return {
                        'ok': True,
                        'action': 'stage_assistant',
                        'kind': 'image',
                        'path': str(saved_path),
                        'thread_id': staged.get('thread_id', ''),
                        'attachment': staged.get('attachment'),
                    }
                if assistant is not None and callable(getattr(assistant, 'show', None)):
                    att = {'kind': 'image', 'title': saved_path.name, 'image_path': str(saved_path)}
                    assistant.show(attachment=att, auto_send=False)
                    self.note = f'Staged {saved_path.name} in Assistant.'
                    self._emit_change()
                    return {'ok': True, 'action': 'stage_assistant', 'kind': 'image', 'path': str(saved_path), 'attachment': att}
                if self.desktop is not None and callable(getattr(self.desktop, 'show_assistant', None)):
                    self.desktop.show_assistant()
                    self.note = f'Opened Assistant for {saved_path.name}.'
                    self._emit_change()
                    return {'ok': True, 'action': 'stage_assistant', 'kind': 'image', 'path': str(saved_path)}
                raise ValueError('Assistant is unavailable in this session')

            excerpt = self._read_document_excerpt_offline(saved_path, int(st.st_size), str(rec.get('source_name') or 'Phone'))
            att = {
                'id': f'att-{secrets.token_hex(4)}',
                'kind': 'document',
                'title': saved_path.name,
                'path': str(saved_path),
                'folder': str(saved_path.parent),
                'text': excerpt,
            }
            if assistant is not None and callable(getattr(assistant, 'show', None)):
                assistant.show(attachment=att, auto_send=False)
                tid = str(getattr(assistant, 'active_thread_id', '') or '')
                if tid and callable(getattr(assistant, '_dispatch_ui_op', None)):
                    assistant._dispatch_ui_op({'op': 'attach_folder', 'thread_id': tid, 'path': str(saved_path.parent)})
                self.note = f'Staged {saved_path.name} in Assistant.'
                self._emit_change()
                return {
                    'ok': True,
                    'action': 'stage_assistant',
                    'kind': 'document',
                    'path': str(saved_path),
                    'thread_id': tid,
                    'attachment': att,
                }
            if self.desktop is not None and callable(getattr(self.desktop, 'show_assistant', None)):
                self.desktop.show_assistant()
                self.note = f'Opened Assistant for {saved_path.name}.'
                self._emit_change()
                return {'ok': True, 'action': 'stage_assistant', 'kind': 'document', 'path': str(saved_path), 'attachment': att}
            raise ValueError('Assistant is unavailable in this session')

        if clean_action == 'inspect_ocr':
            cap = getattr(self.desktop, 'capture', None) if self.desktop is not None else None
            if cap is not None and callable(getattr(cap, 'inspect_file', None)):
                ocr_res = cap.inspect_file(saved_path)
            else:
                import capture as capture_mod
                ocr_res = capture_mod.inspect_image(saved_path)
                if cap is not None:
                    if isinstance(getattr(cap, 'prefs', None), dict):
                        cap.prefs['kind'] = 'inspect'
                    cap.last_inspect = ocr_res
                    cap.last_inspect_png = (
                        self._read_regular_bytes_nofollow(saved_path, 16 * 1024 * 1024)
                        if st.st_size <= 16 * 1024 * 1024
                        else None
                    )
                    cap.inspect_seq = int(getattr(cap, 'inspect_seq', 0)) + 1
                    cap.status_note = str(ocr_res.get('summary') or f'Inspected {saved_path.name} offline.')
                    if callable(getattr(cap, 'show_dialog', None)) and not getattr(cap, 'channel', None):
                        cap.show_dialog()
                    elif callable(getattr(cap, 'publish', None)):
                        cap.publish()
            self.note = f'Extracted text from {saved_path.name} offline.'
            self._emit_change()
            return {'ok': True, 'action': 'inspect_ocr', 'path': str(saved_path), 'inspect': ocr_res}

        if clean_action == 'transcribe_editor':
            sender = str(rec.get('source_name') or 'Paired Phone')
            transcript = self._transcribe_audio_memo_offline(saved_path, sender)
            drafts_dir = self.runtime_dir / 'transcripts'
            drafts_dir.mkdir(parents=True, exist_ok=True)
            try:
                os.chmod(drafts_dir, 0o700)
            except OSError:
                pass
            draft_path = drafts_dir / f'{_safe_slug(saved_path.stem)}-transcript-{secrets.token_hex(4)}.md'
            md_body = (
                f'# Voice Memo Transcript — {saved_path.name}\n\n'
                f'- **From:** {sender}\n'
                f'- **Audio:** `{saved_path}`\n\n'
                f'{transcript}\n'
            ).encode('utf-8')
            fd = os.open(str(draft_path), os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
            try:
                os.fchmod(fd, 0o600)
                with os.fdopen(fd, 'wb') as handle:
                    handle.write(md_body)
                    handle.flush()
                    os.fsync(handle.fileno())
            except Exception:
                draft_path.unlink(missing_ok=True)
                raise
            os.chmod(draft_path, 0o600)
            _open_desktop_app(self.desktop, 'Editor', args=[str(draft_path)])
            self.note = f'Opened transcript of {saved_path.name} in Editor.'
            self._emit_change()
            return {
                'ok': True,
                'action': 'transcribe_editor',
                'app': 'Editor',
                'path': str(saved_path),
                'draft_path': str(draft_path),
                'transcript': transcript,
            }

        if clean_action == 'open_preview':
            _open_desktop_app(self.desktop, 'Preview', args=[str(saved_path)])
            self.note = f'Opened {saved_path.name} in Preview.'
            self._emit_change()
            return {'ok': True, 'action': 'open_preview', 'app': 'Preview', 'path': str(saved_path)}

        if clean_action == 'open_listen':
            _open_desktop_app(self.desktop, 'Listen', args=[str(saved_path)])
            self.note = f'Playing {saved_path.name} in Listen.'
            self._emit_change()
            return {'ok': True, 'action': 'open_listen', 'app': 'Listen', 'path': str(saved_path)}

        if clean_action == 'open_default':
            target_app = 'Preview' if saved_path.suffix.lower() == '.pdf' else 'Editor'
            _open_desktop_app(self.desktop, target_app, args=[str(saved_path)])
            self.note = f'Opened {saved_path.name} in {target_app}.'
            self._emit_change()
            return {'ok': True, 'action': 'open_default', 'app': target_app, 'path': str(saved_path)}

        _open_desktop_app(self.desktop, 'Files', args=['--select', str(saved_path)])
        self.note = f'Revealed {saved_path.name} in Files.'
        self._emit_change()
        return {'ok': True, 'action': 'reveal_files', 'app': 'Files', 'path': str(saved_path)}

    # --- Files to the phone ---

    def send_files_to_peer(self, peer_id: str, paths: list[str]) -> dict:
        if not self.enabled:
            raise ValueError('Turn on Continuity in System Settings, then try again.')
        peer = self._paired_peers.get(peer_id)
        if peer is None:
            raise ValueError('That phone is no longer paired. Pair it in System Settings → Continuity.')
        files = [p for p in (Path(str(raw)) for raw in paths or ()) if p.is_file() and not p.is_symlink()]
        if not files:
            raise ValueError('Folders and links can’t be sent. Choose one or more files.')
        what = files[0].name if len(files) == 1 else f'{len(files)} files'
        if not (peer.get('online') and peer.get('source') == 'kdeconnect' and self._kdeconnect.share_files(peer_id, files)):
            self._could_not(f'Couldn’t send {what} to {peer["name"]}', 'Make sure it is on, unlocked and on the same network, then try again.')
            raise ValueError(self.error)
        self.error, self.note = '', f'Sending {what} to {peer["name"]}.'
        self._emit_change()
        return {'peer_id': peer_id, 'files': [p.name for p in files]}

    # --- Local AF_UNIX control socket (from LumenFiles) ---

    def _start_control_socket(self) -> None:
        if self._control_sock is not None:
            return
        sock_path = self.runtime_dir / 'control.sock'
        try:
            self.runtime_dir.mkdir(parents=True, exist_ok=True)
            if sock_path.exists() or sock_path.is_symlink():
                sock_path.unlink(missing_ok=True)
            sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            sock.setblocking(False)
            sock.bind(str(sock_path))
            os.chmod(sock_path, 0o600)
            sock.listen(16)
            self._control_sock = sock
            if GLib is not None:
                self._control_watch = GLib.io_add_watch(
                    sock.fileno(), GLib.IO_IN | GLib.IO_HUP | GLib.IO_ERR, self._on_control_accept
                )
        except OSError:
            self._control_sock = None

    def _on_control_accept(self, _fd: int, condition: int) -> bool:
        if self._stopped or self._control_sock is None:
            return False
        if condition & (GLib.IO_ERR | GLib.IO_HUP):
            return False
        while True:
            try:
                conn, _ = self._control_sock.accept()
            except BlockingIOError:
                break
            except OSError:
                break
            try:
                size = struct.calcsize('3i')
                _pid, uid, _gid = struct.unpack('3i', conn.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, size))
                if uid != os.getuid():
                    conn.close()
                    continue
                conn.settimeout(0.5)
                raw = b''
                while b'\n' not in raw and len(raw) < MAX_CONTROL_LINE_BYTES:
                    piece = conn.recv(65536)
                    if not piece:
                        break
                    raw += piece
                line = raw.split(b'\n', 1)[0]
                if line:
                    req = json.loads(line.decode('utf-8'))
                    reply = self._handle_control_message(req) if isinstance(req, dict) else {'ok': False}
                    conn.sendall((json.dumps(reply) + '\n').encode('utf-8'))
            except (OSError, ValueError):
                pass
            finally:
                try:
                    conn.close()
                except OSError:
                    pass
        return True

    def _handle_control_message(self, req: dict) -> dict:
        action = req.get('action')
        if action == 'send_files':
            paths = req.get('paths')
            if not isinstance(paths, list):
                return {'ok': False, 'error': 'Invalid paths'}
            try:
                rec = self.send_files_to_peer(str(req.get('peer_id') or ''), paths)
                return {'ok': True, 'sent': len(rec['files'])}
            except ValueError as err:
                return {'ok': False, 'error': str(err)}
        if action == 'open_settings':
            settings = getattr(self.desktop, 'settings', None) if self.desktop is not None else None
            if settings is not None and hasattr(settings, 'show'):
                settings.show('continuity')
            return {'ok': True}
        return {'ok': False, 'error': 'Unknown action'}

    # --- What everybody reads ---

    def _latest_drop(self) -> dict | None:
        for d in reversed(self._completed_drops):
            path = Path(d['path'])
            try:
                st = os.lstat(path)
            except OSError:
                continue
            if stat.S_ISREG(st.st_mode) and st.st_uid == os.getuid() and not path.parent.is_symlink():
                return {**{k: d[k] for k in ('offer_id', 'filename', 'size', 'sizeLabel', 'source_name')},
                        'intake_actions': classify_drop_intake(path)}
        return None

    def snapshot(self) -> dict:
        self.check_timers()
        private = self.locked or self.sharing_privacy
        paired = [
            {
                'id': p['id'],
                'name': p['name'],
                'category': p.get('category', 'phone'),
                'online': bool(p.get('online', True)),
                'battery': None if self.locked else p.get('battery'),
                'charging': not self.locked and bool(p.get('charging')),
                'networkType': '' if self.locked else str(p.get('networkType') or ''),
                'hotspotAvailable': not self.locked and bool(p.get('hotspotAvailable')),
                'hotspotConnected': not self.locked and self._active_hotspot_device == p['id'],
                'storageMounted': bool(p.get('storageMounted')),
                'storageBusy': p['id'] in self._opening,
            }
            for p in self._paired_peers.values()
        ]
        nearby = [
            {
                'id': n['id'],
                'name': n['name'],
                'category': n.get('category', 'phone'),
                'online': True,
                'waiting': n['id'] in self._asked,
                'code': n.get('code', '') if n['id'] in self._asked and not self.locked else '',
            }
            for n in self._nearby_peers.values()
        ]
        return {
            'enabled': bool(self.enabled),
            'service': self._service,
            'isolated': bool(self.isolated),
            'scanning': bool(self.scanning),
            'locked': bool(self.locked),
            'pairedDevices': paired,
            'nearbyDevices': nearby,
            'latestDrop': None if private or not self.enabled else self._latest_drop(),
            'pairingRequest': None if self.locked else self._pairing_request,
            'note': self.note,
            'error': self.error,
        }

    def shutdown(self) -> None:
        self._stopped = True
        for name in ('_tick_timer', '_refresh_timer', '_control_watch'):
            if getattr(self, name):
                GLib.source_remove(getattr(self, name))
                setattr(self, name, 0)
        self._kdeconnect.quiet()
        if self._control_sock is not None:
            self._control_sock.close()
            self._control_sock = None
            (self.runtime_dir / 'control.sock').unlink(missing_ok=True)
        for peer in self._paired_peers.values():
            if peer.get('storageMounted') and peer.get('source') == 'kdeconnect':
                self._kdeconnect.unmount(peer['id'], timeout=250)
        self._paired_peers.clear()
        self._write_bridge_files()
