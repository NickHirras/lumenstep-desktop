# SPDX-License-Identifier: GPL-2.0-or-later
"""Cross-Device Continuity service: authenticated pairing, handoff, peer drop, phone storage & hotspot."""
from __future__ import annotations

import base64
from dataclasses import dataclass, field
import hashlib
import hmac
import json
import os
from pathlib import Path
import re
import secrets
import shutil
import socket
import struct
import subprocess
import threading
import time
from urllib.parse import parse_qs, urlsplit

try:
    from gi.repository import Gio, GLib
except (ImportError, ValueError):  # pragma: no cover - pure stdlib unit env
    Gio = GLib = None

try:
    from switcher import APP_ID_TO_DESKTOP
except Exception:  # pragma: no cover
    APP_ID_TO_DESKTOP = {
        'LumenFiles': 'org.lumenstep.files.desktop',
        'LumenCalendar': 'org.lumenstep.calendar.desktop',
        'LumenContacts': 'org.lumenstep.contacts.desktop',
        'LumenMail': 'org.lumenstep.mail.desktop',
        'LumenEditor': 'org.lumenstep.editor.desktop',
        'LumenAssistant': 'org.lumenstep.assistant.desktop',
        'LumenPreview': 'org.lumenstep.preview.desktop',
        'LumenReader': 'org.lumenstep.reader.desktop',
        'LumenListen': 'org.lumenstep.music.desktop',
        'LumenWatch': 'org.lumenstep.tv.desktop',
        'LumenCamera': 'org.lumenstep.camera.desktop',
        'LumenTerminal': 'org.lumenstep.terminal.desktop',
        'LumenSettings': 'org.lumenstep.settings.desktop',
    }

PROTOCOL_VERSION = 1
HANDOFF_TTL_SECONDS = 300
EVERYONE_TIMEOUT_SECONDS = 600
MAX_DROP_SIZE_BYTES = 10 * 1024 * 1024 * 1024  # 10 GiB
MAX_CONTROL_LINE_BYTES = 65536
MAX_PEER_FRAME_BYTES = 4 * 1024 * 1024
MAX_SEEN_OFFERS = 4096
VISIBILITY_MODES = ('hidden', 'paired', 'everyone')
VISIBILITY_LABELS = ('Hidden', 'Paired Devices', 'Everyone for 10 Minutes')
ANCHOR_KINDS = frozenset({'paragraph', 'thread', 'timestamp', 'page', 'selection'})
FORBIDDEN_PAYLOAD_KEYS = frozenset({
    'password', 'passphrase', 'token', 'access_token', 'refresh_token',
    'cookie', 'cookies', 'secret', 'bearer', 'private_tab', 'clipboard',
    'unsaved_draft', 'draft', 'file_contents', 'content_bytes', 'local_path',
    'credentials', 'authorization',
})
FORBIDDEN_QUERY_KEYS = frozenset({
    'token', 'access_token', 'refresh_token', 'key', 'api_key', 'apikey',
    'auth', 'bearer', 'secret', 'sig', 'signature', 'session',
})

CONTINUITY_SOURCE = 'org.lumenstep.continuity'
KDECONNECT_BUS_NAME = 'org.kde.kdeconnect'
KDECONNECT_DAEMON_PATH = '/modules/kdeconnect'
KDECONNECT_DAEMON_IFACE = 'org.kde.kdeconnect.daemon'
KDECONNECT_DEVICE_IFACE = 'org.kde.kdeconnect.device'
KDECONNECT_BATTERY_IFACE = 'org.kde.kdeconnect.device.battery'
KDECONNECT_CONN_IFACE = 'org.kde.kdeconnect.device.connectivity_report'
KDECONNECT_SFTP_IFACE = 'org.kde.kdeconnect.device.sftp'

# RFC 3526 Group 14 (2048-bit MODP) for pure-stdlib ephemeral Diffie-Hellman pairing.
_DH_PRIME = int(
    'FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD129024E088A67CC74'
    '020BBEA63B139B22514A08798E3404DDEF9519B3CD3A431B302B0A6DF25F1437'
    '4FE1356D6D51C245E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7ED'
    'EE386BFB5A899FA5AE9F24117C4B1FE649286651ECE45B3DC2007CB8A163BF05'
    '98DA48361C55D39A69163FA8FD24CF5F83655D23DCA3AD961C62F356208552BB'
    '9ED529077096966D670C354E4ABC9804F1746C08CA18217C32905E462E36CE3B'
    'E39E772C180E86039B2783A2EC07A28FB5C55DF06F4C52C9DE2BCBF695581718'
    '3995497CEA956AE515D2261898FA051015728E5A8AACAA68FFFFFFFFFFFFFFFF',
    16,
)
_DH_GEN = 2

_SAFE_ID_RE = re.compile(r'^[A-Za-z0-9._:@+-]{1,128}$')
_APP_DESKTOP_MAP = {
    'reader': 'org.lumenstep.reader.desktop',
    'lumenreader': 'org.lumenstep.reader.desktop',
    'org.lumenstep.reader': 'org.lumenstep.reader.desktop',
    'org.lumenstep.reader.desktop': 'org.lumenstep.reader.desktop',
    'watch': 'org.lumenstep.tv.desktop',
    'lumenwatch': 'org.lumenstep.tv.desktop',
    'tv': 'org.lumenstep.tv.desktop',
    'org.lumenstep.tv': 'org.lumenstep.tv.desktop',
    'org.lumenstep.tv.desktop': 'org.lumenstep.tv.desktop',
    'listen': 'org.lumenstep.music.desktop',
    'lumenlisten': 'org.lumenstep.music.desktop',
    'music': 'org.lumenstep.music.desktop',
    'org.lumenstep.music': 'org.lumenstep.music.desktop',
    'org.lumenstep.music.desktop': 'org.lumenstep.music.desktop',
    'editor': 'org.lumenstep.editor.desktop',
    'lumeneditor': 'org.lumenstep.editor.desktop',
    'org.lumenstep.editor': 'org.lumenstep.editor.desktop',
    'org.lumenstep.editor.desktop': 'org.lumenstep.editor.desktop',
    'files': 'org.lumenstep.files.desktop',
    'lumenfiles': 'org.lumenstep.files.desktop',
    'org.lumenstep.files': 'org.lumenstep.files.desktop',
    'org.lumenstep.files.desktop': 'org.lumenstep.files.desktop',
    'preview': 'org.lumenstep.preview.desktop',
    'lumenpreview': 'org.lumenstep.preview.desktop',
    'org.lumenstep.preview': 'org.lumenstep.preview.desktop',
    'org.lumenstep.preview.desktop': 'org.lumenstep.preview.desktop',
    'mail': 'org.lumenstep.mail.desktop',
    'lumenmail': 'org.lumenstep.mail.desktop',
    'org.lumenstep.mail': 'org.lumenstep.mail.desktop',
    'org.lumenstep.mail.desktop': 'org.lumenstep.mail.desktop',
    'calendar': 'org.lumenstep.calendar.desktop',
    'lumencalendar': 'org.lumenstep.calendar.desktop',
    'org.lumenstep.calendar': 'org.lumenstep.calendar.desktop',
    'org.lumenstep.calendar.desktop': 'org.lumenstep.calendar.desktop',
    'contacts': 'org.lumenstep.contacts.desktop',
    'lumencontacts': 'org.lumenstep.contacts.desktop',
    'org.lumenstep.contacts': 'org.lumenstep.contacts.desktop',
    'org.lumenstep.contacts.desktop': 'org.lumenstep.contacts.desktop',
}
_DESKTOP_TO_NAME = {
    'org.lumenstep.reader.desktop': 'Reader',
    'org.lumenstep.tv.desktop': 'Watch',
    'org.lumenstep.music.desktop': 'Listen',
    'org.lumenstep.editor.desktop': 'Editor',
    'org.lumenstep.files.desktop': 'Files',
    'org.lumenstep.preview.desktop': 'Preview',
    'org.lumenstep.mail.desktop': 'Mail',
    'org.lumenstep.calendar.desktop': 'Calendar',
    'org.lumenstep.contacts.desktop': 'Contacts',
}
_DESKTOP_TO_PROGRAM = {
    'org.lumenstep.reader.desktop': 'Reader',
    'org.lumenstep.tv.desktop': 'Watch',
    'org.lumenstep.music.desktop': 'Listen',
    'org.lumenstep.editor.desktop': 'Editor',
    'org.lumenstep.files.desktop': 'Files',
    'org.lumenstep.preview.desktop': 'Preview',
    'org.lumenstep.mail.desktop': 'Mail',
    'org.lumenstep.calendar.desktop': 'Calendar',
    'org.lumenstep.contacts.desktop': 'Contacts',
}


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


def _safe_slug(raw: str) -> str:
    cleaned = re.sub(r'[^A-Za-z0-9._-]+', '-', str(raw).strip()).strip('.-')
    return cleaned[:64] or 'device'


def format_countdown(seconds: int) -> str:
    s = max(0, int(seconds))
    mins, secs = divmod(s, 60)
    return f'{mins:02d}:{secs:02d}'


def format_bytes(size: int) -> str:
    val = max(0, int(size))
    if val < 1024:
        return f'{val} B'
    if val < 1024 * 1024:
        return f'{val / 1024.0:.1f} KB'
    if val < 1024 * 1024 * 1024:
        return f'{val / (1024.0 * 1024.0):.1f} MB'
    return f'{val / (1024.0 * 1024.0 * 1024.0):.2f} GB'


def resolve_app_desktop_key(app_id: str) -> tuple[str, str]:
    raw = _clean_text(app_id, '', limit=160)
    cf = raw.casefold()
    if cf in _APP_DESKTOP_MAP:
        dk = _APP_DESKTOP_MAP[cf]
        return dk, _DESKTOP_TO_NAME.get(dk, raw)
    mapped = APP_ID_TO_DESKTOP.get(raw) or next(
        (v for k, v in APP_ID_TO_DESKTOP.items() if k.casefold() == cf), None
    )
    if mapped:
        return mapped, _DESKTOP_TO_NAME.get(mapped, raw.removeprefix('Lumen') or raw)
    if cf.endswith('.desktop') and _SAFE_ID_RE.fullmatch(raw):
        return raw, _DESKTOP_TO_NAME.get(raw, raw.removesuffix('.desktop').rsplit('.', 1)[-1].title())
    safe = _safe_slug(raw).lower()
    return f'app:{safe}', raw or 'Application'


# ---------------------------------------------------------------------------
# Pure-stdlib Diffie-Hellman & Authenticated Encrypted Envelope (AEAD-style)
# ---------------------------------------------------------------------------

def generate_dh_keypair() -> tuple[int, int]:
    """Return (private_exponent, public_value) over RFC 3526 Group 14."""
    priv = int.from_bytes(secrets.token_bytes(32), 'big') | 1
    pub = pow(_DH_GEN, priv, _DH_PRIME)
    return priv, pub


def compute_dh_secret(private_exp: int, peer_pub: int) -> bytes:
    if not isinstance(peer_pub, int) or peer_pub < 2 or peer_pub >= _DH_PRIME - 1:
        raise ValueError('Invalid peer DH public value')
    shared = pow(peer_pub, private_exp, _DH_PRIME)
    return hashlib.sha256(shared.to_bytes((_DH_PRIME.bit_length() + 7) // 8, 'big')).digest()


def derive_pairing_material(shared_secret: bytes, id_a: str, id_b: str) -> tuple[str, bytes]:
    """Derive mutual 6-digit SAS verification code and 32-byte pinned channel key."""
    if not isinstance(shared_secret, (bytes, bytearray)) or len(shared_secret) < 16:
        raise ValueError('Invalid shared secret')
    ids = '|'.join(sorted((str(id_a), str(id_b)))).encode('utf-8')
    sas_digest = hmac.new(bytes(shared_secret), b'sas:' + ids, hashlib.sha256).digest()
    code = int.from_bytes(sas_digest[:4], 'big') % 1_000_000
    verification_code = f'{code // 1000:03d} {code % 1000:03d}'
    channel_key = hmac.new(bytes(shared_secret), b'channel-key-v1:' + ids, hashlib.sha256).digest()
    return verification_code, channel_key


def _subkeys(channel_key: bytes) -> tuple[bytes, bytes]:
    enc_key = hmac.new(channel_key, b'lumen-continuity-enc-v1', hashlib.sha256).digest()
    mac_key = hmac.new(channel_key, b'lumen-continuity-mac-v1', hashlib.sha256).digest()
    return enc_key, mac_key


def _xor_ctr(enc_key: bytes, nonce: bytes, data: bytes) -> bytes:
    out = bytearray(len(data))
    counter = 0
    pos = 0
    while pos < len(data):
        block = hashlib.sha256(enc_key + nonce + struct.pack('>Q', counter)).digest()
        take = min(len(block), len(data) - pos)
        for i in range(take):
            out[pos + i] = data[pos + i] ^ block[i]
        pos += take
        counter += 1
    return bytes(out)


def _canonical_header_bytes(header: dict) -> bytes:
    return json.dumps(header, sort_keys=True, separators=(',', ':')).encode('utf-8')


def seal_envelope(
    channel_key: bytes,
    *,
    source_id: str,
    dest_id: str,
    msg_type: str,
    payload: dict,
    version: int = PROTOCOL_VERSION,
) -> dict:
    """Encrypt and authenticate one Continuity protocol message."""
    if not isinstance(channel_key, (bytes, bytearray)) or len(channel_key) != 32:
        raise ValueError('Invalid channel key')
    header = {
        'version': int(version),
        'source_id': str(source_id),
        'dest_id': str(dest_id),
        'type': str(msg_type),
    }
    enc_key, mac_key = _subkeys(bytes(channel_key))
    nonce = secrets.token_bytes(16)
    plaintext = json.dumps(payload, sort_keys=True, separators=(',', ':')).encode('utf-8')
    ciphertext = _xor_ctr(enc_key, nonce, plaintext)
    mac = hmac.new(mac_key, _canonical_header_bytes(header) + b'\x00' + nonce + ciphertext, hashlib.sha256).digest()
    return {
        **header,
        'nonce': base64.b64encode(nonce).decode('ascii'),
        'ciphertext': base64.b64encode(ciphertext).decode('ascii'),
        'mac': base64.b64encode(mac).decode('ascii'),
    }


def open_envelope(envelope: dict, channel_key: bytes, *, expected_dest_id: str) -> tuple[dict, dict]:
    """Authenticate, verify recipient, and decrypt a Continuity envelope."""
    if not isinstance(envelope, dict):
        raise ValueError('Envelope must be a JSON object')
    if int(envelope.get('version', 0)) != PROTOCOL_VERSION:
        raise ValueError('Unsupported continuity protocol version')
    source_id = envelope.get('source_id')
    dest_id = envelope.get('dest_id')
    msg_type = envelope.get('type')
    if not isinstance(source_id, str) or not source_id or not isinstance(dest_id, str) or not isinstance(msg_type, str):
        raise ValueError('Malformed envelope header')
    if dest_id != expected_dest_id:
        raise ValueError('Wrong recipient device')
    try:
        nonce = base64.b64decode(envelope['nonce'], validate=True)
        ciphertext = base64.b64decode(envelope['ciphertext'], validate=True)
        provided_mac = base64.b64decode(envelope['mac'], validate=True)
    except Exception as err:
        raise ValueError('Invalid envelope encoding') from err
    if len(nonce) != 16 or len(provided_mac) != 32:
        raise ValueError('Invalid envelope nonce or MAC length')
    header = {
        'version': PROTOCOL_VERSION,
        'source_id': source_id,
        'dest_id': dest_id,
        'type': msg_type,
    }
    enc_key, mac_key = _subkeys(bytes(channel_key))
    expected_mac = hmac.new(
        mac_key, _canonical_header_bytes(header) + b'\x00' + nonce + ciphertext, hashlib.sha256
    ).digest()
    if not hmac.compare_digest(provided_mac, expected_mac):
        raise ValueError('Envelope authentication failed')
    plaintext = _xor_ctr(enc_key, nonce, ciphertext)
    try:
        payload = json.loads(plaintext.decode('utf-8'))
    except Exception as err:
        raise ValueError('Invalid envelope payload JSON') from err
    if not isinstance(payload, dict):
        raise ValueError('Envelope payload must be an object')
    return header, payload


# ---------------------------------------------------------------------------
# Safe Drop Filenames, Atomic Keep-Both Writer & Handoff Validation
# ---------------------------------------------------------------------------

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


def reserve_keep_both_path(downloads_dir: Path, filename: str) -> Path:
    """Compute the next non-colliding path in downloads_dir (`Photo.jpg`, `Photo (2).jpg`, ...)."""
    safe = validate_drop_filename(filename)
    target_dir = Path(downloads_dir)
    if not target_dir.is_dir():
        raise ValueError('Downloads directory does not exist')
    candidate = target_dir / safe
    if not candidate.exists() and not candidate.is_symlink():
        return candidate
    stem, ext = _split_filename_stem_ext(safe)
    for n in range(2, 10000):
        cand = target_dir / f'{stem} ({n}){ext}'
        if not cand.exists() and not cand.is_symlink():
            return cand
    raise ValueError('Too many filename collisions in Downloads')


def commit_staged_file(stage_path: Path, downloads_dir: Path, filename: str) -> Path:
    """Atomically publish stage_path into downloads_dir using hardlink Keep Both (zero overwrite)."""
    safe = validate_drop_filename(filename)
    target_dir = Path(downloads_dir)
    target_dir.mkdir(parents=True, exist_ok=True)
    if target_dir.is_symlink():
        raise ValueError('Refusing to write into symlinked Downloads directory')
    stem, ext = _split_filename_stem_ext(safe)
    for n in range(1, 10000):
        name = safe if n == 1 else f'{stem} ({n}){ext}'
        candidate = target_dir / name
        try:
            os.link(stage_path, candidate)
        except FileExistsError:
            continue
        stage_path.unlink(missing_ok=True)
        return candidate
    raise ValueError('Too many filename collisions in Downloads')


def validate_fallback_url(raw_url: str | None) -> str | None:
    """Allow only clean HTTPS web fallback URLs without userinfo or credential query params."""
    if not raw_url:
        return None
    if not isinstance(raw_url, str) or len(raw_url) > 1024:
        raise ValueError('Invalid fallback URL')
    if any(ord(ch) < 0x20 or ord(ch) == 0x7f for ch in raw_url):
        raise ValueError('Unsafe control character in fallback URL')
    parsed = urlsplit(raw_url)
    if parsed.scheme.lower() != 'https' or not parsed.hostname:
        raise ValueError('Fallback URL must use https://')
    if parsed.username or parsed.password:
        raise ValueError('Fallback URL must not contain credentials')
    query = parse_qs(parsed.query, keep_blank_values=True)
    for qk in query:
        if qk.lower() in FORBIDDEN_QUERY_KEYS:
            raise ValueError(f'Fallback URL contains forbidden query parameter: {qk}')
    return raw_url


def _scan_forbidden_values(obj) -> None:
    if isinstance(obj, dict):
        for k, v in obj.items():
            kl = str(k).lower()
            if kl in FORBIDDEN_PAYLOAD_KEYS or 'password' in kl or 'bearer' in kl or 'cookie' in kl:
                raise ValueError(f'Forbidden field in handoff payload: {k}')
            _scan_forbidden_values(v)
    elif isinstance(obj, (list, tuple)):
        for item in obj:
            _scan_forbidden_values(item)
    elif isinstance(obj, str):
        low = obj.lower()
        if ('bearer ' in low or low.startswith('file://') or low.startswith('/home/')
                or low.startswith('/etc/') or low.startswith('javascript:') or low.startswith('data:')):
            raise ValueError('Forbidden sensitive value or local path in handoff payload')


def validate_handoff_payload(payload: dict, *, expected_dest_id: str, now_wall: float) -> dict:
    """Enforce the full docs/hig/workflows.md Transfer Contract."""
    if not isinstance(payload, dict):
        raise ValueError('Handoff payload must be an object')
    _scan_forbidden_values(payload)
    if int(payload.get('version', 0)) != PROTOCOL_VERSION:
        raise ValueError('Unsupported handoff version')
    for key in ('offer_id', 'source_id', 'dest_id', 'app_id', 'resource_ref', 'revision'):
        val = payload.get(key)
        if not isinstance(val, str) or not val.strip() or len(val) > 256:
            raise ValueError(f'Missing or invalid handoff field: {key}')
    if payload['dest_id'] != expected_dest_id:
        raise ValueError('Wrong recipient device')
    anchor = payload.get('typed_anchor')
    if not isinstance(anchor, dict):
        raise ValueError('Missing typed_anchor')
    kind = str(anchor.get('kind') or '')
    if kind not in ANCHOR_KINDS:
        raise ValueError(f'Unsupported anchor kind: {kind}')
    try:
        issued_at = float(payload['issued_at'])
        expires_at = float(payload['expires_at'])
    except (KeyError, TypeError, ValueError) as err:
        raise ValueError('Invalid handoff timestamps') from err
    if expires_at <= issued_at or (expires_at - issued_at) > HANDOFF_TTL_SECONDS + 5:
        raise ValueError('Handoff TTL exceeds 5-minute limit')
    if now_wall >= expires_at:
        raise ValueError('Handoff offer expired')
    if issued_at > now_wall + 60:
        raise ValueError('Handoff issued_at is too far in the future')
    fallback_url = validate_fallback_url(payload.get('fallback_url'))
    clean_anchor = dict(anchor)
    clean_anchor['kind'] = kind
    if kind == 'timestamp':
        # Videos and audio ALWAYS resume paused (HIG invariant).
        clean_anchor['paused'] = True
    desktop_key, default_app_name = resolve_app_desktop_key(payload['app_id'])
    return {
        'version': PROTOCOL_VERSION,
        'offer_id': _clean_text(payload['offer_id'], '', 128),
        'source_id': _clean_text(payload['source_id'], '', 128),
        'dest_id': _clean_text(payload['dest_id'], '', 128),
        'app_id': _clean_text(payload['app_id'], '', 128),
        'desktop_key': desktop_key,
        'app_name': _clean_text(payload.get('app_name'), default_app_name, 80),
        'resource_ref': _clean_text(payload['resource_ref'], '', 256),
        'revision': _clean_text(payload['revision'], '', 128),
        'title': _clean_text(payload.get('title'), '', 120),
        'typed_anchor': clean_anchor,
        'fallback_url': fallback_url,
        'issued_at': issued_at,
        'expires_at': expires_at,
    }


def _atomic_write_json(path: Path, data, mode: int = 0o600) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.parent / f'.{path.name}.{os.getpid()}.{secrets.token_hex(4)}.tmp'
    raw = json.dumps(data, indent=2).encode('utf-8')
    fd = os.open(str(tmp), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, mode)
    try:
        os.write(fd, raw)
        os.fsync(fd)
    finally:
        os.close(fd)
    os.replace(tmp, path)


# ---------------------------------------------------------------------------
# Optional KDE Connect D-Bus Adapter (org.kde.kdeconnect)
# ---------------------------------------------------------------------------

class KDEConnectAdapter:
    """Queries org.kde.kdeconnect on the session bus when available; silently no-ops otherwise."""

    def __init__(self, *, bus=None, service_name: str = KDECONNECT_BUS_NAME, on_update=None):
        self._bus = bus
        self._service_name = service_name
        self._on_update = on_update
        self._available = False
        self._devices: dict[str, dict] = {}
        self._timer = 0
        self._stopped = False

    def _get_bus(self):
        if self._bus is not None:
            return self._bus
        if Gio is None:
            return None
        try:
            self._bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
            return self._bus
        except Exception:
            return None

    def _call(self, bus, path: str, iface: str, method: str, params=None):
        return bus.call_sync(
            self._service_name, path, iface, method, params, None,
            Gio.DBusCallFlags.NONE, 250, None,
        )

    def _get_prop(self, bus, path: str, iface: str, prop: str):
        try:
            res = self._call(
                bus, path, 'org.freedesktop.DBus.Properties', 'Get',
                GLib.Variant('(ss)', (iface, prop)),
            )
            return res.unpack()[0]
        except Exception:
            return None

    def refresh(self) -> dict[str, dict]:
        if self._stopped or Gio is None or GLib is None:
            return {}
        bus = self._get_bus()
        if bus is None:
            return {}
        try:
            owner = bus.call_sync(
                'org.freedesktop.DBus', '/org/freedesktop/DBus',
                'org.freedesktop.DBus', 'GetNameOwner',
                GLib.Variant('(s)', (self._service_name,)), None,
                Gio.DBusCallFlags.NONE, 150, None,
            ).unpack()[0]
            if not owner:
                self._available = False
                self._devices = {}
                return {}
            dev_ids = self._call(
                bus, KDECONNECT_DAEMON_PATH, KDECONNECT_DAEMON_IFACE, 'devices',
                GLib.Variant('(bb)', (False, False)),
            ).unpack()[0]
        except Exception:
            self._available = False
            self._devices = {}
            return {}

        self._available = True
        found: dict[str, dict] = {}
        for dev_id in dev_ids or ():
            if not isinstance(dev_id, str) or not _SAFE_ID_RE.fullmatch(dev_id):
                continue
            dpath = f'{KDECONNECT_DAEMON_PATH}/devices/{_safe_slug(dev_id)}'
            name = self._get_prop(bus, dpath, KDECONNECT_DEVICE_IFACE, 'name') or dev_id
            dtype = self._get_prop(bus, dpath, KDECONNECT_DEVICE_IFACE, 'type') or 'phone'
            paired = bool(self._get_prop(bus, dpath, KDECONNECT_DEVICE_IFACE, 'isPaired'))
            reachable = bool(self._get_prop(bus, dpath, KDECONNECT_DEVICE_IFACE, 'isReachable'))
            charge = self._get_prop(bus, f'{dpath}/battery', KDECONNECT_BATTERY_IFACE, 'charge')
            charging = self._get_prop(bus, f'{dpath}/battery', KDECONNECT_BATTERY_IFACE, 'isCharging')
            net_type = self._get_prop(bus, f'{dpath}/connectivity_report', KDECONNECT_CONN_IFACE, 'cellularNetworkType')
            net_strength = self._get_prop(bus, f'{dpath}/connectivity_report', KDECONNECT_CONN_IFACE, 'cellularNetworkStrength')
            sftp_mounted = False
            sftp_point = ''
            try:
                sftp_mounted = bool(self._call(bus, f'{dpath}/sftp', KDECONNECT_SFTP_IFACE, 'isMounted').unpack()[0])
                if sftp_mounted:
                    sftp_point = str(self._call(bus, f'{dpath}/sftp', KDECONNECT_SFTP_IFACE, 'mountPoint').unpack()[0] or '')
            except Exception:
                pass
            found[dev_id] = {
                'id': dev_id,
                'name': _clean_text(str(name), dev_id, 80),
                'category': 'phone' if 'phone' in str(dtype).lower() or 'tablet' in str(dtype).lower() else 'computer',
                'paired': paired,
                'online': reachable,
                'battery': int(charge) if isinstance(charge, int) and 0 <= charge <= 100 else None,
                'charging': bool(charging) if isinstance(charging, bool) else False,
                'networkType': _clean_text(str(net_type or ''), '', 16),
                'networkStrength': int(net_strength) if isinstance(net_strength, int) else None,
                'hotspotAvailable': bool(paired and reachable and net_type),
                'storageMounted': sftp_mounted,
                'mountPath': sftp_point,
                'source': 'kdeconnect',
            }
        self._devices = found
        if callable(self._on_update):
            self._on_update(found)
        return found

    def mount_sftp(self, dev_id: str) -> str:
        bus = self._get_bus()
        if bus is None or not self._available:
            return ''
        dpath = f'{KDECONNECT_DAEMON_PATH}/devices/{_safe_slug(dev_id)}/sftp'
        try:
            self._call(bus, dpath, KDECONNECT_SFTP_IFACE, 'mount')
            point = self._call(bus, dpath, KDECONNECT_SFTP_IFACE, 'mountPoint').unpack()[0]
            return str(point or '')
        except Exception:
            return ''

    def unmount_sftp(self, dev_id: str) -> bool:
        bus = self._get_bus()
        if bus is None or not self._available:
            return False
        dpath = f'{KDECONNECT_DAEMON_PATH}/devices/{_safe_slug(dev_id)}/sftp'
        try:
            self._call(bus, dpath, KDECONNECT_SFTP_IFACE, 'unmount')
            return True
        except Exception:
            return False

    def shutdown(self) -> None:
        self._stopped = True
        if self._timer and GLib is not None:
            try:
                GLib.source_remove(self._timer)
            except Exception:
                pass
            self._timer = 0


# ---------------------------------------------------------------------------
# Activities Bridge Client (SO_PEERCRED socket or in-process fallback)
# ---------------------------------------------------------------------------

class _ActivitiesBridge:
    def __init__(self, desktop):
        self._desktop = desktop
        self._sock: socket.socket | None = None
        self._active_ids: set[str] = set()
        self._inproc_ids: set[str] = set()

    def _controller(self):
        act = getattr(self._desktop, 'activities', None)
        return act if getattr(act, '_is_activities_controller', False) is True else None

    def _ensure_socket(self):
        ctrl = self._controller()
        if ctrl is None:
            return None
        if self._sock is not None:
            return self._sock
        sock_path = getattr(ctrl, 'socket_path', None)
        if not sock_path or not Path(sock_path).exists():
            return None
        try:
            s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            s.connect(str(sock_path))
            s.setblocking(False)
            self._sock = s
            return s
        except OSError:
            return None

    def upsert(self, op_id: str, label: str, status: str, completed: int, total: int, can_stop: bool = True) -> None:
        ctrl = self._controller()
        if ctrl is None:
            return
        payload = {
            'type': 'upsert',
            'id': op_id,
            'app_id': 'org.lumenstep.files',
            'kind': 'job',
            'label': label,
            'status': status,
            'completed': int(completed),
            'total': int(total),
            'can_stop': bool(can_stop),
        }
        # Prefer in-process ActivityItem update when running directly in the shell so
        # SO_PEERCRED doesn't attribute the transfer to Python/shell binary name.
        if hasattr(ctrl, '_native_items') and hasattr(ctrl, '_emit_changed'):
            from activities import ActivityItem
            item_id = f'continuity:{op_id}'
            existing = ctrl._native_items.get(item_id)
            seq = existing.started_seq if existing is not None else ctrl._next_seq()
            ctrl._native_items[item_id] = ActivityItem(
                id=item_id,
                source='native',
                kind='job',
                app_key='org.lumenstep.files.desktop',
                app_id='org.lumenstep.files',
                app_name='Continuity',
                icon_key='LumenFiles',
                label=label,
                status=status,
                completed=max(0, min(int(total), int(completed))) if total > 0 else 0,
                total=max(0, int(total)),
                can_stop=bool(can_stop),
                can_show=True,
                pid=os.getpid(),
                verified_app=True,
                started_seq=seq,
                raw_op_id=op_id,
            )
            self._inproc_ids.add(item_id)
            ctrl._emit_changed()
            return
        sock = self._ensure_socket()
        if sock is not None:
            try:
                sock.sendall((json.dumps(payload) + '\n').encode('utf-8'))
                self._active_ids.add(op_id)
            except OSError:
                self.close()

    def finish(self, op_id: str) -> None:
        ctrl = self._controller()
        if ctrl is None:
            return
        item_id = f'continuity:{op_id}'
        if item_id in self._inproc_ids and hasattr(ctrl, '_native_items'):
            self._inproc_ids.discard(item_id)
            if ctrl._native_items.pop(item_id, None) is not None and hasattr(ctrl, '_emit_changed'):
                ctrl._emit_changed()
            return
        if op_id in self._active_ids and self._sock is not None:
            self._active_ids.discard(op_id)
            try:
                self._sock.sendall((json.dumps({'type': 'finish', 'id': op_id}) + '\n').encode('utf-8'))
            except OSError:
                self.close()

    def close(self) -> None:
        ctrl = self._controller()
        if ctrl is not None and hasattr(ctrl, '_native_items') and self._inproc_ids:
            removed = False
            for iid in list(self._inproc_ids):
                if ctrl._native_items.pop(iid, None) is not None:
                    removed = True
            self._inproc_ids.clear()
            if removed and hasattr(ctrl, '_emit_changed'):
                ctrl._emit_changed()
        if self._sock is not None:
            try:
                self._sock.close()
            except OSError:
                pass
            self._sock = None
        self._active_ids.clear()


# ---------------------------------------------------------------------------
# ContinuityService
# ---------------------------------------------------------------------------

@dataclass
class _TransferState:
    offer_id: str
    peer_id: str
    peer_name: str
    direction: str  # 'incoming' | 'outgoing'
    filename: str
    declared_size: int
    received_bytes: int = 0
    stage_path: Path | None = None
    saved_path: Path | None = None
    canceled: bool = False
    completed: bool = False
    error: str = ''


class ContinuityService:
    """Authoritative shell service for Continuity, Peer Drop, Phone Storage & Phone Hotspot."""

    _is_continuity_service = True

    def __init__(
        self,
        desktop=None,
        *,
        personal: bool = False,
        seat: bool = False,
        device_id: str | None = None,
        device_name: str | None = None,
        runtime_dir: Path | str | None = None,
        downloads_dir: Path | str | None = None,
        clock=time.monotonic,
        wall_clock=time.time,
        bus=None,
        enable_kdeconnect: bool = True,
        enable_control_socket: bool = True,
        enable_peer_socket: bool = False,
        peer_bind_host: str = '127.0.0.1',
        peer_bind_port: int = 0,
        on_change=None,
        on_pairing=None,
    ):
        self.desktop = desktop
        self.personal = bool(personal)
        self.seat = bool(seat)
        self.clock = clock
        self.wall_clock = wall_clock
        self.on_change = on_change
        self.on_pairing = on_pairing

        self.runtime_dir = Path(runtime_dir) if runtime_dir is not None else continuity_runtime_dir()
        self.downloads_dir = Path(downloads_dir) if downloads_dir is not None else (Path.home() / 'Downloads')
        self.isolated = (not self.personal) and (os.getenv('LUMEN_CONTINUITY_TEST') != '1')

        self.device_id = device_id or f'lumen-{_safe_slug(socket.gethostname())}-{secrets.token_hex(4)}'
        self.device_name = device_name or f'LumenStep ({socket.gethostname()})'

        self.enabled = False
        self.visibility = 'hidden'
        self.everyone_expires_at: float | None = None
        self.locked = False
        self.sharing_privacy = False
        self.scanning = False
        self.busy = False
        self.note = ''
        self.error = ''

        # Internal cryptographic key store — NEVER serialized in snapshot() or peers.json!
        self._paired_peers: dict[str, dict] = {}
        self._peer_keys: dict[str, bytes] = {}
        self._nearby_peers: dict[str, dict] = {}
        self._pending_pairing: dict | None = None
        self._pairing_seq = 0
        self._pending_dh_priv: int | None = None

        self._pending_handoffs: dict[str, dict] = {}
        self._seen_offer_ids: dict[str, float] = {}
        self._pending_drops: dict[str, dict] = {}
        self._active_transfers: dict[str, _TransferState] = {}
        self._completed_drops: list[dict] = []

        self._active_hotspot_device: str | None = None
        self._hotspot_connecting = False
        self._sent_outbox: list[dict] = []

        self._activities = _ActivitiesBridge(desktop)
        self._kdeconnect = KDEConnectAdapter(bus=bus, on_update=self._on_kdeconnect_update) if enable_kdeconnect else None

        self._control_sock: socket.socket | None = None
        self._control_watch = 0
        self._peer_server_sock: socket.socket | None = None
        self._peer_port = 0
        self._peer_thread: threading.Thread | None = None
        self._tick_timer = 0
        self._stopped = False

        self._load_persisted_state()
        self._sync_fixture_if_present()
        if enable_control_socket and (self.personal or os.getenv('LUMEN_CONTINUITY_TEST') == '1' or runtime_dir is not None):
            self._start_control_socket()
        if enable_peer_socket:
            self.start_peer_server(host=peer_bind_host, port=peer_bind_port)
        if self._kdeconnect is not None and not self.isolated:
            self._kdeconnect.refresh()
        if GLib is not None and desktop is not None:
            self._tick_timer = GLib.timeout_add_seconds(1, self._on_tick)

    # --- Persistence & Runtime Bridges ---

    def _load_persisted_state(self) -> None:
        if not self.personal or self.isolated:
            return
        cfg = continuity_config_path()
        if not cfg.is_file():
            return
        try:
            raw = json.loads(cfg.read_text(encoding='utf-8'))
            if not isinstance(raw, dict):
                return
            self.enabled = bool(raw.get('enabled', False))
            vis = raw.get('visibility', 'hidden')
            # Never restore temporary "everyone" visibility across sessions.
            if vis == 'everyone':
                vis = 'paired' if raw.get('peers') else 'hidden'
            self.visibility = vis if (self.enabled and vis in ('hidden', 'paired')) else 'hidden'
            if isinstance(raw.get('device_id'), str) and _SAFE_ID_RE.fullmatch(raw['device_id']):
                self.device_id = raw['device_id']
        except (OSError, ValueError):
            pass

    def _save_persisted_state(self) -> None:
        if not self.personal or self.isolated:
            return
        try:
            _atomic_write_json(continuity_config_path(), {
                'device_id': self.device_id,
                'enabled': self.enabled,
                'visibility': 'paired' if self.visibility == 'everyone' else self.visibility,
                'peers': [
                    {'id': p['id'], 'name': p['name'], 'category': p.get('category', 'phone')}
                    for p in self._paired_peers.values()
                ],
            })
        except OSError:
            pass

    def _write_bridge_files(self) -> None:
        if self.isolated and os.getenv('LUMEN_CONTINUITY_TEST') != '1':
            return
        try:
            self.runtime_dir.mkdir(parents=True, exist_ok=True)
            peers_list = []
            mounts: dict[str, str] = {}
            if self.enabled and not self.locked:
                for pid, p in self._paired_peers.items():
                    peers_list.append({
                        'id': pid,
                        'name': p['name'],
                        'category': p.get('category', 'phone'),
                        'online': bool(p.get('online', True)),
                    })
                    mpath = p.get('mountPath', '')
                    if p.get('storageMounted') and isinstance(mpath, str) and Path(mpath).is_dir():
                        mounts[p['name']] = mpath
            _atomic_write_json(self.runtime_dir / 'peers.json', peers_list, mode=0o600)
            _atomic_write_json(self.runtime_dir / 'mounts.json', mounts, mode=0o600)
        except OSError:
            pass

    def _sync_fixture_if_present(self) -> bool:
        fix = load_continuity_fixture()
        if fix is None:
            return False
        self.enabled = bool(fix.get('enabled', True))
        vis = fix.get('visibility', 'paired')
        if vis in VISIBILITY_MODES:
            self.visibility = vis
            if vis == 'everyone' and self.everyone_expires_at is None:
                rem = int(fix.get('visibilityRemaining', EVERYONE_TIMEOUT_SECONDS))
                self.everyone_expires_at = self.clock() + max(1, rem)
        for raw_peer in fix.get('pairedDevices') or ():
            if not isinstance(raw_peer, dict) or not raw_peer.get('id'):
                continue
            pid = str(raw_peer['id'])
            existing = self._paired_peers.get(pid, {})
            entry = {
                'id': pid,
                'name': _clean_text(raw_peer.get('name'), pid, 80),
                'category': _clean_text(raw_peer.get('category'), 'phone', 24),
                'online': bool(raw_peer.get('online', True)),
                'battery': raw_peer.get('battery'),
                'charging': bool(raw_peer.get('charging', False)),
                'networkType': _clean_text(raw_peer.get('networkType', ''), '', 16),
                'hotspotAvailable': bool(raw_peer.get('hotspotAvailable', False)),
                'storageMounted': bool(raw_peer.get('storageMounted', False)),
                'mountPath': str(raw_peer.get('mountPath') or ''),
                'source': str(raw_peer.get('source') or 'fixture'),
            }
            self._paired_peers[pid] = {**existing, **entry}
            if pid not in self._peer_keys:
                self._peer_keys[pid] = hashlib.sha256(f'fixture-key:{pid}'.encode()).digest()
        for raw_near in fix.get('nearbyDevices') or ():
            if isinstance(raw_near, dict) and raw_near.get('id'):
                nid = str(raw_near['id'])
                self._nearby_peers[nid] = {
                    'id': nid,
                    'name': _clean_text(raw_near.get('name'), nid, 80),
                    'category': _clean_text(raw_near.get('category'), 'phone', 24),
                    'online': True,
                    'source': 'fixture',
                }
        for raw_h in fix.get('pendingHandoffs') or ():
            if not isinstance(raw_h, dict) or not raw_h.get('offer_id'):
                continue
            oid = str(raw_h['offer_id'])
            if oid in self._seen_offer_ids or oid in self._pending_handoffs:
                continue
            try:
                now = self.wall_clock()
                payload = dict(raw_h)
                payload.setdefault('version', PROTOCOL_VERSION)
                payload.setdefault('dest_id', self.device_id)
                payload.setdefault('issued_at', now)
                payload.setdefault('expires_at', now + HANDOFF_TTL_SECONDS)
                clean = validate_handoff_payload(payload, expected_dest_id=self.device_id, now_wall=now)
                if clean['source_id'] in self._paired_peers:
                    clean['source_name'] = self._paired_peers[clean['source_id']]['name']
                    self._pending_handoffs[oid] = clean
            except ValueError:
                pass
        if fix.get('hotspotConnectedDevice'):
            self._active_hotspot_device = str(fix['hotspotConnectedDevice'])
        self._write_bridge_files()
        return True

    def _emit_change(self) -> None:
        self._write_bridge_files()
        if callable(self.on_change):
            try:
                self.on_change()
            except Exception:
                pass

    def _emit_pairing(self, req: dict | None) -> None:
        if callable(self.on_pairing):
            try:
                self.on_pairing(req)
            except Exception:
                pass
        self._emit_change()

    def _post_hazard(self, key: str, summary: str, body: str, level: str = 'low') -> None:
        if self.locked or self.sharing_privacy:
            return
        host = getattr(self.desktop, 'notifications', None) if self.desktop is not None else None
        if host is not None and hasattr(host, 'system_hazard'):
            try:
                host.system_hazard(
                    key,
                    name='Continuity',
                    source=CONTINUITY_SOURCE,
                    summary=summary,
                    body=body,
                    level=level,
                    actions={'default': 'Review in Continuity'},
                )
            except Exception:
                pass

    def _clear_hazard(self, key: str) -> None:
        host = getattr(self.desktop, 'notifications', None) if self.desktop is not None else None
        if host is not None and hasattr(host, 'clear_hazard'):
            try:
                host.clear_hazard(key)
            except Exception:
                pass

    # --- State & Visibility Controls ---

    def set_enabled(self, enabled: bool) -> None:
        want = bool(enabled)
        if self.enabled == want:
            return
        self.enabled = want
        self.error = ''
        self.note = ''
        if not want:
            self.visibility = 'hidden'
            self.everyone_expires_at = None
            self.scanning = False
            self._pending_pairing = None
            self._pending_dh_priv = None
            self._revoke_all_active_state()
        else:
            if self.visibility == 'hidden' and self._paired_peers:
                self.visibility = 'paired'
        self._save_persisted_state()
        self._emit_change()

    def _revoke_all_active_state(self) -> None:
        for oid in list(self._pending_drops):
            self._clear_hazard(f'continuity-drop-{oid}')
        self._pending_drops.clear()
        for oid in list(self._active_transfers):
            self.cancel_transfer(oid, notify=False)
        self._pending_handoffs.clear()
        self._active_hotspot_device = None
        for peer in self._paired_peers.values():
            if peer.get('storageMounted'):
                if peer.get('source') == 'kdeconnect' and self._kdeconnect is not None:
                    self._kdeconnect.unmount_sftp(peer['id'])
                peer['storageMounted'] = False
                peer['mountPath'] = ''

    def visibility_remaining_seconds(self) -> int:
        if self.visibility != 'everyone' or self.everyone_expires_at is None:
            return 0
        return max(0, int(round(self.everyone_expires_at - self.clock())))

    def set_visibility(self, mode: str) -> None:
        if mode not in VISIBILITY_MODES:
            raise ValueError(f'Invalid visibility mode: {mode}')
        if not self.enabled and mode != 'hidden':
            raise ValueError('Enable Continuity before changing visibility')
        if self.locked and mode == 'everyone':
            raise ValueError('Cannot enable temporary visibility while locked')
        self.visibility = mode
        if mode == 'everyone':
            self.everyone_expires_at = self.clock() + EVERYONE_TIMEOUT_SECONDS
            self.note = 'Visible to everyone for 10 minutes.'
        else:
            self.everyone_expires_at = None
            self.note = ''
        self._save_persisted_state()
        self._emit_change()

    def set_locked(self, locked: bool) -> None:
        flag = bool(locked)
        if self.locked == flag:
            return
        self.locked = flag
        if flag:
            # Locking reverts temporary "Everyone" visibility and suppresses offers.
            if self.visibility == 'everyone':
                self.visibility = 'paired' if self._paired_peers else 'hidden'
                self.everyone_expires_at = None
            for oid in list(self._pending_drops):
                self._clear_hazard(f'continuity-drop-{oid}')
        self._emit_change()

    def set_sharing_privacy(self, active: bool) -> None:
        flag = bool(active)
        if self.sharing_privacy == flag:
            return
        self.sharing_privacy = flag
        self._emit_change()

    def set_scanning(self, scanning: bool) -> None:
        if not self.enabled:
            self.scanning = False
            return
        self.scanning = bool(scanning)
        if self.scanning and self._kdeconnect is not None and not self.isolated:
            self._kdeconnect.refresh()
        self._emit_change()

    def _on_tick(self) -> bool:
        if self._stopped:
            return False
        self.check_timers()
        return True

    def check_timers(self) -> bool:
        """Advance expiry timers, lock-file watcher, and Files outbox polling."""
        changed = False
        rt_lock = Path(os.getenv('LUMEN_RUN') or os.environ.get('XDG_RUNTIME_DIR') or '/tmp') / 'locked'
        if self.seat and rt_lock.exists() != self.locked and os.getenv('LUMEN_CONTINUITY_TEST') != '1':
            self.set_locked(rt_lock.exists())
            changed = True

        # 1. Auto-revert "Everyone for 10 Minutes" visibility at 600s.
        if self.visibility == 'everyone' and self.everyone_expires_at is not None:
            if self.clock() >= self.everyone_expires_at:
                self.visibility = 'paired' if self._paired_peers else 'hidden'
                self.everyone_expires_at = None
                self.note = 'Temporary visibility ended. Reverted to ' + (
                    'Paired Devices.' if self.visibility == 'paired' else 'Hidden.'
                )
                self._save_persisted_state()
                changed = True

        # 2. Prune expired handoff offers (5-minute TTL).
        now_wall = self.wall_clock()
        expired_handoffs = [oid for oid, h in self._pending_handoffs.items() if now_wall >= h['expires_at']]
        for oid in expired_handoffs:
            self._pending_handoffs.pop(oid, None)
            self._seen_offer_ids[oid] = now_wall
            changed = True

        # 3. Prune expired pending drops (5-minute TTL).
        expired_drops = [oid for oid, d in self._pending_drops.items() if now_wall >= d['expires_at']]
        for oid in expired_drops:
            self._pending_drops.pop(oid, None)
            self._clear_hazard(f'continuity-drop-{oid}')
            changed = True

        # 4. Process Files outbox files if any arrived without control socket.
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
                entry.unlink(missing_ok=True)
                continue
            entry.unlink(missing_ok=True)
            if isinstance(req, dict):
                self._handle_control_message(req)
                processed = True
        return processed

    # --- Pairing & Unpair ---

    def add_nearby_peer(self, peer_id: str, peer_name: str, *, category: str = 'phone',
                        host: str = '', port: int = 0) -> None:
        self._nearby_peers[peer_id] = {
            'id': peer_id,
            'name': _clean_text(peer_name, peer_id, 80),
            'category': _clean_text(category, 'phone', 24),
            'online': True,
            'host': host,
            'port': int(port) if port else 0,
            'source': 'local',
        }
        self._emit_change()

    def begin_pairing(
        self,
        peer_id: str,
        peer_name: str,
        *,
        category: str = 'phone',
        peer_pub: int | None = None,
        shared_secret: bytes | None = None,
        host: str = '',
        port: int = 0,
    ) -> dict:
        """Initiate mutual 6-digit verification code pairing (`Cancel` default)."""
        if not self.enabled:
            raise ValueError('Enable Continuity before pairing a device')
        if self.locked:
            raise ValueError('Unlock the screen before pairing a device')
        if not isinstance(peer_id, str) or not _SAFE_ID_RE.fullmatch(peer_id):
            raise ValueError('Invalid peer ID')
        if shared_secret is None:
            priv, local_pub = generate_dh_keypair()
            self._pending_dh_priv = priv
            if peer_pub is not None:
                shared_secret = compute_dh_secret(priv, peer_pub)
            else:
                shared_secret = hashlib.sha256(f'{local_pub}:{peer_id}'.encode('utf-8')).digest()
        code, channel_key = derive_pairing_material(shared_secret, self.device_id, peer_id)
        self._pairing_seq += 1
        req_id = self._pairing_seq
        self._pending_pairing = {
            'id': req_id,
            'deviceId': peer_id,
            'deviceName': _clean_text(peer_name, peer_id, 80),
            'category': _clean_text(category, 'phone', 24),
            'kind': 'confirm',
            'displayCode': code,
            'source': 'continuity',
            '_channel_key': channel_key,
            '_host': host,
            '_port': int(port) if port else 0,
        }
        public = self._public_pairing_request()
        self._emit_pairing(public)
        return public

    def pair_nearby_device(self, peer_id: str) -> dict | None:
        near = self._nearby_peers.get(peer_id)
        if near is None:
            self.error = 'Selected device is no longer nearby.'
            self._emit_change()
            return None
        return self.begin_pairing(
            near['id'], near['name'],
            category=near.get('category', 'phone'),
            host=near.get('host', ''),
            port=near.get('port', 0),
        )

    def _public_pairing_request(self) -> dict | None:
        if self._pending_pairing is None:
            return None
        return {k: v for k, v in self._pending_pairing.items() if not k.startswith('_')}

    def reply_pairing(self, req_id: int, accepted: bool, *, peer_confirmed: bool = True) -> bool:
        """Complete or cancel mutual 6-digit pairing. Both devices must confirm."""
        pending = self._pending_pairing
        if pending is None or int(pending['id']) != int(req_id):
            return False
        self._pending_pairing = None
        self._pending_dh_priv = None
        if not accepted or not peer_confirmed or not self.enabled or self.locked:
            self.note = 'Pairing canceled.'
            self._emit_pairing(None)
            return False
        pid = pending['deviceId']
        self._peer_keys[pid] = pending['_channel_key']
        self._paired_peers[pid] = {
            'id': pid,
            'name': pending['deviceName'],
            'category': pending['category'],
            'online': True,
            'battery': None,
            'charging': False,
            'networkType': '',
            'hotspotAvailable': False,
            'storageMounted': False,
            'mountPath': '',
            'host': pending.get('_host', ''),
            'port': pending.get('_port', 0),
            'source': 'continuity',
        }
        self._nearby_peers.pop(pid, None)
        if self.visibility == 'hidden':
            self.visibility = 'paired'
        self.note = f'Paired with {pending["deviceName"]}.'
        self._save_persisted_state()
        self._emit_pairing(None)
        return True

    def register_paired_peer_for_test(
        self,
        peer_id: str,
        peer_name: str,
        channel_key: bytes,
        *,
        category: str = 'phone',
        battery: int | None = None,
        network_type: str = '',
        hotspot_available: bool = False,
        storage_mounted: bool = False,
        mount_path: str = '',
        host: str = '',
        port: int = 0,
    ) -> None:
        self._peer_keys[peer_id] = bytes(channel_key)
        self._paired_peers[peer_id] = {
            'id': peer_id,
            'name': _clean_text(peer_name, peer_id, 80),
            'category': category,
            'online': True,
            'battery': battery,
            'charging': False,
            'networkType': network_type,
            'hotspotAvailable': hotspot_available,
            'storageMounted': storage_mounted,
            'mountPath': mount_path,
            'host': host,
            'port': int(port) if port else 0,
            'source': 'continuity',
        }
        self._emit_change()

    def unpair_device(self, device_id: str) -> bool:
        """Instantly revoke peer keys, active offers, mid-flight drops, hotspot & mounted storage."""
        peer = self._paired_peers.pop(device_id, None)
        self._peer_keys.pop(device_id, None)
        if peer is None:
            return False

        # 1. Revoke all pending handoff offers from this device.
        for oid in [k for k, v in self._pending_handoffs.items() if v.get('source_id') == device_id]:
            self._pending_handoffs.pop(oid, None)
            self._seen_offer_ids[oid] = self.wall_clock()

        # 2. Cancel all pending & in-flight drops from/to this device.
        for oid in [k for k, v in self._pending_drops.items() if v.get('source_id') == device_id]:
            self._pending_drops.pop(oid, None)
            self._clear_hazard(f'continuity-drop-{oid}')
        for oid in [k for k, t in self._active_transfers.items() if t.peer_id == device_id]:
            self.cancel_transfer(oid, notify=False)

        # 3. Unmount paired phone storage immediately.
        if peer.get('storageMounted'):
            if peer.get('source') == 'kdeconnect' and self._kdeconnect is not None:
                self._kdeconnect.unmount_sftp(device_id)
            peer['storageMounted'] = False
            peer['mountPath'] = ''

        # 4. Disconnect hotspot if active on this device.
        if self._active_hotspot_device == device_id:
            self._active_hotspot_device = None

        # 5. Revert temporary visibility if no paired peers left and not locked check.
        if not self._paired_peers and self.visibility == 'paired':
            self.visibility = 'hidden'

        self.note = f'Unpaired {peer["name"]}.'
        self._save_persisted_state()
        self._emit_change()
        return True

    # --- Phone Storage Mounts ---

    def set_storage_mounted(self, device_id: str, mounted: bool, *, mount_path: str | Path | None = None) -> bool:
        peer = self._paired_peers.get(device_id)
        if peer is None or not self.enabled:
            return False
        want = bool(mounted)
        if not want:
            if peer.get('source') == 'kdeconnect' and self._kdeconnect is not None:
                self._kdeconnect.unmount_sftp(device_id)
            peer['storageMounted'] = False
            peer['mountPath'] = ''
            self.note = f'Disconnected {peer["name"]} storage.'
            self._emit_change()
            return True

        target_path = ''
        if mount_path is not None:
            p = Path(mount_path)
            p.mkdir(parents=True, exist_ok=True)
            target_path = str(p)
        elif peer.get('source') == 'kdeconnect' and self._kdeconnect is not None:
            target_path = self._kdeconnect.mount_sftp(device_id)
        if not target_path:
            bridge = self.runtime_dir / 'mounts' / _safe_slug(device_id)
            bridge.mkdir(parents=True, exist_ok=True)
            target_path = str(bridge)
        peer['storageMounted'] = True
        peer['mountPath'] = target_path
        self.note = f'{peer["name"]} storage is available in Files.'
        self._emit_change()
        return True

    # --- Phone Hotspot (Network Popover) ---

    def phone_hotspot(self) -> dict | None:
        if not self.enabled or self.locked:
            return None
        for pid, peer in self._paired_peers.items():
            if peer.get('category') == 'phone' and peer.get('online') and peer.get('hotspotAvailable'):
                return {
                    'available': True,
                    'deviceId': pid,
                    'name': peer['name'],
                    'battery': peer.get('battery'),
                    'charging': bool(peer.get('charging', False)),
                    'networkType': str(peer.get('networkType') or 'Cellular'),
                    'connected': (self._active_hotspot_device == pid),
                    'connecting': self._hotspot_connecting,
                }
        return None

    def toggle_phone_hotspot(self, device_id: str | None, connect: bool) -> bool:
        if not self.enabled or self.locked:
            return False
        want = bool(connect)
        if not want:
            if self._active_hotspot_device is None or (device_id and self._active_hotspot_device != device_id):
                return False
            target_id = self._active_hotspot_device
            self._active_hotspot_device = None
            self.note = 'Disconnected from Phone Hotspot.'
            if self.personal and self.seat and shutil.which('nmcli') and os.getenv('LUMEN_CONTINUITY_TEST') != '1':
                ssid = self._paired_peers.get(target_id, {}).get('hotspotSsid')
                if ssid:
                    subprocess.Popen(['nmcli', 'connection', 'down', 'id', str(ssid)])
            self._emit_change()
            return True

        target = self._paired_peers.get(device_id) if device_id else None
        if target is None:
            hs = self.phone_hotspot()
            if hs is None:
                return False
            target = self._paired_peers.get(hs['deviceId'])
        if target is None or not target.get('online') or not target.get('hotspotAvailable'):
            return False
        self._active_hotspot_device = target['id']
        self.note = f'Connected to {target["name"]} Hotspot.'
        if self.personal and self.seat and shutil.which('nmcli') and os.getenv('LUMEN_CONTINUITY_TEST') != '1':
            ssid = target.get('hotspotSsid')
            if ssid:
                subprocess.Popen(['nmcli', 'device', 'wifi', 'connect', str(ssid)])
        self._emit_change()
        return True

    def _on_kdeconnect_update(self, devices: dict[str, dict]) -> None:
        if self._stopped:
            return
        changed = False
        for dev_id, info in devices.items():
            if info.get('paired'):
                existing = self._paired_peers.get(dev_id)
                if existing is not None:
                    merged = {**existing, **info}
                    if merged != existing:
                        self._paired_peers[dev_id] = merged
                        changed = True
                else:
                    self._nearby_peers[dev_id] = info
                    changed = True
            else:
                if self._nearby_peers.get(dev_id) != info:
                    self._nearby_peers[dev_id] = info
                    changed = True
        if changed:
            self._emit_change()

    # --- Task Handoff (`Continue from <Device>`) ---

    def _remember_seen(self, offer_id: str, now_wall: float) -> None:
        self._seen_offer_ids[offer_id] = now_wall
        if len(self._seen_offer_ids) > MAX_SEEN_OFFERS:
            oldest = sorted(self._seen_offer_ids.items(), key=lambda kv: kv[1])[:MAX_SEEN_OFFERS // 2]
            for k, _ in oldest:
                self._seen_offer_ids.pop(k, None)

    def create_handoff_envelope(
        self,
        dest_id: str,
        *,
        app_id: str,
        resource_ref: str,
        revision: str,
        typed_anchor: dict,
        title: str = '',
        offer_id: str | None = None,
        fallback_url: str | None = None,
        ttl_seconds: int = HANDOFF_TTL_SECONDS,
    ) -> dict:
        if dest_id not in self._peer_keys:
            raise ValueError('Destination device is not paired')
        now = self.wall_clock()
        payload = {
            'version': PROTOCOL_VERSION,
            'offer_id': offer_id or f'ho-{secrets.token_hex(8)}',
            'source_id': self.device_id,
            'dest_id': dest_id,
            'app_id': app_id,
            'resource_ref': resource_ref,
            'revision': revision,
            'title': title,
            'typed_anchor': dict(typed_anchor),
            'issued_at': now,
            'expires_at': now + max(1, min(HANDOFF_TTL_SECONDS, int(ttl_seconds))),
        }
        if fallback_url:
            payload['fallback_url'] = fallback_url
        return seal_envelope(
            self._peer_keys[dest_id],
            source_id=self.device_id,
            dest_id=dest_id,
            msg_type='handoff',
            payload=payload,
        )

    def receive_handoff_envelope(self, envelope: dict) -> dict:
        if not self.enabled:
            raise ValueError('Continuity is disabled')
        source_id = envelope.get('source_id') if isinstance(envelope, dict) else None
        key = self._peer_keys.get(source_id) if isinstance(source_id, str) else None
        if key is None or source_id not in self._paired_peers:
            raise ValueError('Unpaired or unknown source device')
        header, payload = open_envelope(envelope, key, expected_dest_id=self.device_id)
        if header['type'] != 'handoff':
            raise ValueError('Unexpected envelope type')
        if payload.get('source_id') != source_id:
            raise ValueError('Envelope source_id mismatch')
        return self.receive_handoff_offer(payload)

    def receive_handoff_offer(self, payload: dict) -> dict:
        self.check_timers()
        if not self.enabled:
            raise ValueError('Continuity is disabled')
        now = self.wall_clock()
        clean = validate_handoff_payload(payload, expected_dest_id=self.device_id, now_wall=now)
        source_id = clean['source_id']
        if source_id not in self._paired_peers:
            raise ValueError('Source device is not paired')
        oid = clean['offer_id']
        if oid in self._seen_offer_ids or oid in self._pending_handoffs:
            raise ValueError('Duplicate or replayed handoff offer')
        # Single pending offer per (source_id, resource_ref).
        for existing_id, existing in list(self._pending_handoffs.items()):
            if existing['source_id'] == source_id and existing['resource_ref'] == clean['resource_ref']:
                self._pending_handoffs.pop(existing_id, None)
                self._remember_seen(existing_id, now)
        clean['source_name'] = self._paired_peers[source_id]['name']
        self._pending_handoffs[oid] = clean
        self._emit_change()
        return clean

    def dock_handoff_map(self) -> dict[str, list[dict]]:
        self.check_timers()
        if not self.enabled or self.locked:
            return {}
        grouped: dict[str, list[dict]] = {}
        for oid, offer in self._pending_handoffs.items():
            dk = offer['desktop_key']
            grouped.setdefault(dk, []).append({
                'offer_id': oid,
                'source_id': offer['source_id'],
                'source_name': offer['source_name'],
                'app_id': offer['app_id'],
                'app_name': offer['app_name'],
                'title': '' if self.sharing_privacy else offer.get('title', ''),
                'anchor_kind': offer['typed_anchor']['kind'],
                'expires_at': offer['expires_at'],
            })
        return grouped

    def dismiss_handoff(self, offer_id: str) -> bool:
        offer = self._pending_handoffs.pop(offer_id, None)
        if offer is None:
            return False
        self._remember_seen(offer_id, self.wall_clock())
        self._emit_change()
        return True

    def accept_handoff(
        self,
        offer_id: str,
        *,
        desktop=None,
        installed_apps: set[str] | None = None,
        local_dirty: bool = False,
        current_revision: str | None = None,
        anchor_resolvable: bool = True,
        access_denied: bool = False,
    ) -> dict:
        self.check_timers()
        if not self.enabled:
            raise ValueError('Continuity is disabled')
        if self.locked:
            raise ValueError('Unlock the desktop to continue from another device')
        if offer_id in self._seen_offer_ids:
            raise ValueError('Duplicate or replayed handoff offer')
        offer = self._pending_handoffs.get(offer_id)
        if offer is None:
            raise ValueError('Handoff offer is no longer available')
        now = self.wall_clock()
        if now >= offer['expires_at']:
            self._pending_handoffs.pop(offer_id, None)
            self._remember_seen(offer_id, now)
            self._emit_change()
            raise ValueError('Handoff offer expired')
        if offer['source_id'] not in self._paired_peers:
            self._pending_handoffs.pop(offer_id, None)
            self._remember_seen(offer_id, now)
            self._emit_change()
            raise ValueError('Source device is no longer paired')

        # Consume offer once before launching anything.
        self._pending_handoffs.pop(offer_id, None)
        self._remember_seen(offer_id, now)
        self._emit_change()

        if access_denied:
            return {'status': 'review_access', 'offer_id': offer_id, 'resource_ref': offer['resource_ref']}
        if installed_apps is not None and offer['desktop_key'] not in installed_apps and offer['app_id'] not in installed_apps:
            if offer.get('fallback_url'):
                return {
                    'status': 'browser_fallback',
                    'offer_id': offer_id,
                    'url': offer['fallback_url'],
                    'resource_ref': offer['resource_ref'],
                }
            return {'status': 'review_access', 'offer_id': offer_id, 'reason': 'app_missing'}
        if local_dirty:
            return {
                'status': 'open_beside',
                'offer_id': offer_id,
                'app_id': offer['app_id'],
                'desktop_key': offer['desktop_key'],
                'resource_ref': offer['resource_ref'],
                'typed_anchor': dict(offer['typed_anchor']),
            }
        if current_revision is not None and current_revision != offer['revision'] and not anchor_resolvable:
            return {
                'status': 'open_from_start',
                'offer_id': offer_id,
                'app_id': offer['app_id'],
                'desktop_key': offer['desktop_key'],
                'resource_ref': offer['resource_ref'],
                'expected_revision': offer['revision'],
                'current_revision': current_revision,
            }

        anchor = dict(offer['typed_anchor'])
        if anchor.get('kind') == 'timestamp':
            anchor['paused'] = True

        target_desktop = desktop or self.desktop
        if target_desktop is not None and hasattr(target_desktop, 'open'):
            prog_name = _DESKTOP_TO_PROGRAM.get(offer['desktop_key'])
            if prog_name:
                try:
                    target_desktop.open(prog_name)
                except Exception:
                    pass
        return {
            'status': 'resumed',
            'offer_id': offer_id,
            'app_id': offer['app_id'],
            'desktop_key': offer['desktop_key'],
            'resource_ref': offer['resource_ref'],
            'revision': offer['revision'],
            'typed_anchor': anchor,
        }

    # --- Local Peer Drop ("Send to Device…" / Quick Share) ---

    def offer_incoming_drop(
        self,
        *,
        source_id: str,
        source_name: str,
        filename: str,
        size: int,
        offer_id: str | None = None,
        source_path: Path | str | None = None,
    ) -> dict:
        self.check_timers()
        if not self.enabled:
            raise ValueError('Continuity is disabled')
        if self.visibility == 'hidden':
            raise ValueError('Device is hidden from incoming drops')
        is_paired = source_id in self._paired_peers
        if self.visibility == 'paired' and not is_paired:
            raise ValueError('Only paired devices can send files right now')
        if self.visibility == 'everyone' and self.locked:
            raise ValueError('Unlock the desktop to receive nearby drops')
        safe_name = validate_drop_filename(filename)
        byte_size = int(size)
        if byte_size < 0 or byte_size > MAX_DROP_SIZE_BYTES:
            raise ValueError('File size out of allowed bounds')
        oid = offer_id or f'drop-{secrets.token_hex(6)}'
        if oid in self._seen_offer_ids or oid in self._pending_drops or oid in self._active_transfers:
            raise ValueError('Duplicate drop offer ID')
        now = self.wall_clock()
        offer = {
            'offer_id': oid,
            'source_id': str(source_id),
            'source_name': _clean_text(self._paired_peers.get(source_id, {}).get('name') or source_name, 'Nearby Device', 80),
            'filename': safe_name,
            'size': byte_size,
            'paired': is_paired,
            'issued_at': now,
            'expires_at': now + HANDOFF_TTL_SECONDS,
            '_source_path': str(source_path) if source_path is not None else '',
        }
        self._pending_drops[oid] = offer
        self._post_hazard(
            f'continuity-drop-{oid}',
            summary=f'{offer["source_name"]} wants to send a file',
            body=f'{safe_name} ({format_bytes(byte_size)})',
            level='low',
        )
        self._emit_change()
        return {k: v for k, v in offer.items() if not k.startswith('_')}

    def decline_drop(self, offer_id: str) -> bool:
        drop = self._pending_drops.pop(offer_id, None)
        if drop is None:
            return False
        self._remember_seen(offer_id, self.wall_clock())
        self._clear_hazard(f'continuity-drop-{offer_id}')
        self.note = f'Declined {drop["filename"]}.'
        self._emit_change()
        return True

    def accept_drop(self, offer_id: str, *, payload_bytes: bytes | None = None) -> dict:
        """Accept an incoming drop into atomic staging. Pass payload_bytes for immediate completion."""
        self.check_timers()
        drop = self._pending_drops.get(offer_id)
        if drop is None:
            raise ValueError('Drop offer is no longer available')
        if not self.enabled:
            self.decline_drop(offer_id)
            raise ValueError('Continuity is disabled')
        if self.visibility == 'paired' and drop['source_id'] not in self._paired_peers:
            self.decline_drop(offer_id)
            raise ValueError('Source device is no longer paired')
        safe_name = validate_drop_filename(drop['filename'])
        self._pending_drops.pop(offer_id, None)
        self._clear_hazard(f'continuity-drop-{offer_id}')

        self.downloads_dir.mkdir(parents=True, exist_ok=True)
        stage = self.downloads_dir / f'.lumen-drop-{_safe_slug(offer_id)}.part'
        fd = os.open(str(stage), os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        os.close(fd)
        tx = _TransferState(
            offer_id=offer_id,
            peer_id=drop['source_id'],
            peer_name=drop['source_name'],
            direction='incoming',
            filename=safe_name,
            declared_size=int(drop['size']),
            stage_path=stage,
        )
        self._active_transfers[offer_id] = tx
        self._activities.upsert(
            f'drop-{offer_id}',
            label=f'Receiving {safe_name}',
            status=f'From {tx.peer_name}',
            completed=0,
            total=max(1, tx.declared_size),
            can_stop=True,
        )
        self._emit_change()

        src_path = drop.get('_source_path') or ''
        if payload_bytes is not None:
            self.advance_transfer_chunk(offer_id, payload_bytes)
            return self.finalize_transfer(offer_id)
        if src_path and Path(src_path).is_file():
            with open(src_path, 'rb') as fh:
                while chunk := fh.read(65536):
                    if tx.canceled:
                        break
                    self.advance_transfer_chunk(offer_id, chunk)
            if not tx.canceled:
                return self.finalize_transfer(offer_id)
        return {'offer_id': offer_id, 'status': 'receiving', 'filename': safe_name, 'stage_path': str(stage)}

    def advance_transfer_chunk(self, offer_id: str, chunk: bytes) -> dict:
        tx = self._active_transfers.get(offer_id)
        if tx is None or tx.canceled or tx.stage_path is None:
            raise ValueError('Transfer is not active')
        if tx.received_bytes + len(chunk) > tx.declared_size:
            self.cancel_transfer(offer_id)
            raise ValueError('Incoming drop exceeded declared byte size')
        with open(tx.stage_path, 'ab') as fh:
            fh.write(chunk)
            fh.flush()
        tx.received_bytes += len(chunk)
        self._activities.upsert(
            f'drop-{offer_id}',
            label=f'Receiving {tx.filename}',
            status=f'{format_bytes(tx.received_bytes)} of {format_bytes(tx.declared_size)} · From {tx.peer_name}',
            completed=tx.received_bytes,
            total=max(1, tx.declared_size),
            can_stop=True,
        )
        self._emit_change()
        return {
            'offer_id': offer_id,
            'received': tx.received_bytes,
            'total': tx.declared_size,
            'percent': int(round(100.0 * tx.received_bytes / max(1, tx.declared_size))),
        }

    def finalize_transfer(self, offer_id: str) -> dict:
        tx = self._active_transfers.get(offer_id)
        if tx is None or tx.canceled or tx.stage_path is None:
            raise ValueError('Transfer is not active')
        if tx.received_bytes != tx.declared_size:
            self.cancel_transfer(offer_id)
            raise ValueError('Incoming drop byte size mismatch')
        with open(tx.stage_path, 'rb') as fh:
            os.fsync(fh.fileno())
        saved = commit_staged_file(tx.stage_path, self.downloads_dir, tx.filename)
        tx.saved_path = saved
        tx.completed = True
        self._active_transfers.pop(offer_id, None)
        self._remember_seen(offer_id, self.wall_clock())
        self._activities.finish(f'drop-{offer_id}')
        rec = {
            'offer_id': offer_id,
            'filename': saved.name,
            'path': str(saved),
            'size': tx.received_bytes,
            'source_name': tx.peer_name,
        }
        self._completed_drops.append(rec)
        del self._completed_drops[:-20]
        self.note = f'Saved {saved.name} to Downloads.'
        self._emit_change()
        return {'status': 'saved', **rec}

    def cancel_transfer(self, offer_id: str, *, notify: bool = True) -> bool:
        tx = self._active_transfers.pop(offer_id, None)
        if tx is None:
            return False
        tx.canceled = True
        if tx.stage_path is not None:
            tx.stage_path.unlink(missing_ok=True)
        self._remember_seen(offer_id, self.wall_clock())
        self._activities.finish(f'drop-{offer_id}')
        if notify:
            self.note = f'Canceled transfer of {tx.filename}.'
            self._emit_change()
        return True

    def send_files_to_peer(self, peer_id: str, paths: list[str]) -> dict:
        if not self.enabled:
            raise ValueError('Continuity is disabled')
        peer = self._paired_peers.get(peer_id)
        if peer is None:
            raise ValueError('Target device is not paired')
        valid_files: list[Path] = []
        for raw in paths or ():
            p = Path(str(raw))
            if p.is_symlink() or not p.is_file():
                continue
            validate_drop_filename(p.name)
            valid_files.append(p)
        if not valid_files:
            raise ValueError('No eligible regular files selected')
        record = {
            'peer_id': peer_id,
            'peer_name': peer['name'],
            'files': [{'name': p.name, 'size': p.stat().st_size} for p in valid_files],
            'timestamp': self.wall_clock(),
        }
        self._sent_outbox.append(record)
        self.note = f'Sent {len(valid_files)} file(s) to {peer["name"]}.'
        # If peer exposes a live TCP listener, deliver authenticated drop offers immediately.
        if peer.get('host') and peer.get('port'):
            key = self._peer_keys.get(peer_id)
            if key is not None:
                for p in valid_files:
                    env = seal_envelope(
                        key,
                        source_id=self.device_id,
                        dest_id=peer_id,
                        msg_type='drop_offer',
                        payload={
                            'offer_id': f'drop-{secrets.token_hex(6)}',
                            'source_id': self.device_id,
                            'source_name': self.device_name,
                            'filename': p.name,
                            'size': p.stat().st_size,
                        },
                    )
                    try:
                        send_envelope_tcp(peer['host'], int(peer['port']), env)
                    except OSError:
                        self.error = f'Could not reach {peer["name"]}.'
        self._emit_change()
        return record

    # --- Local AF_UNIX Control Socket (from LumenFiles) ---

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
                raw = conn.recv(MAX_CONTROL_LINE_BYTES)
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
        if action == 'list_peers':
            return {
                'ok': True,
                'peers': [
                    {'id': p['id'], 'name': p['name'], 'online': bool(p.get('online', True))}
                    for p in self._paired_peers.values()
                ],
            }
        if action == 'send_files':
            peer_id = str(req.get('peer_id') or '')
            paths = req.get('paths')
            if not isinstance(paths, list):
                return {'ok': False, 'error': 'Invalid paths'}
            try:
                rec = self.send_files_to_peer(peer_id, paths)
                return {'ok': True, 'sent': len(rec['files'])}
            except ValueError as err:
                return {'ok': False, 'error': str(err)}
        if action == 'open_settings':
            settings = getattr(self.desktop, 'settings', None) if self.desktop is not None else None
            if settings is not None and hasattr(settings, 'show'):
                settings.show('continuity')
            return {'ok': True}
        return {'ok': False, 'error': 'Unknown action'}

    # --- Loopback / LAN TCP Peer Envelope Server ---

    @property
    def peer_port(self) -> int:
        return self._peer_port

    def start_peer_server(self, host: str = '127.0.0.1', port: int = 0) -> int:
        if self._peer_server_sock is not None:
            return self._peer_port
        srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        srv.bind((host, int(port)))
        srv.listen(16)
        srv.settimeout(0.25)
        self._peer_server_sock = srv
        self._peer_port = srv.getsockname()[1]
        self._peer_thread = threading.Thread(target=self._peer_accept_loop, daemon=True)
        self._peer_thread.start()
        return self._peer_port

    def _peer_accept_loop(self) -> None:
        while not self._stopped and self._peer_server_sock is not None:
            try:
                conn, _addr = self._peer_server_sock.accept()
            except socket.timeout:
                continue
            except OSError:
                break
            try:
                conn.settimeout(2.0)
                buf = bytearray()
                while len(buf) < MAX_PEER_FRAME_BYTES:
                    chunk = conn.recv(65536)
                    if not chunk:
                        break
                    buf.extend(chunk)
                    if b'\n' in buf:
                        break
                line = bytes(buf.split(b'\n', 1)[0])
                reply = {'ok': False, 'error': 'Empty frame'}
                if line:
                    env = json.loads(line.decode('utf-8'))
                    reply = self._process_peer_envelope(env)
                conn.sendall((json.dumps(reply) + '\n').encode('utf-8'))
            except Exception as err:
                try:
                    conn.sendall((json.dumps({'ok': False, 'error': str(err)}) + '\n').encode('utf-8'))
                except OSError:
                    pass
            finally:
                try:
                    conn.close()
                except OSError:
                    pass

    def _process_peer_envelope(self, env: dict) -> dict:
        msg_type = env.get('type') if isinstance(env, dict) else None
        if msg_type == 'handoff':
            res = self.receive_handoff_envelope(env)
            return {'ok': True, 'offer_id': res['offer_id']}
        if msg_type == 'drop_offer':
            source_id = env.get('source_id')
            key = self._peer_keys.get(source_id)
            if key is None:
                raise ValueError('Unpaired sender')
            _hdr, payload = open_envelope(env, key, expected_dest_id=self.device_id)
            res = self.offer_incoming_drop(
                source_id=source_id,
                source_name=str(payload.get('source_name') or source_id),
                filename=str(payload.get('filename') or ''),
                size=int(payload.get('size', -1)),
                offer_id=payload.get('offer_id'),
            )
            return {'ok': True, 'offer_id': res['offer_id']}
        raise ValueError('Unsupported envelope message type')

    # --- Settings Snapshot (strictly non-secret!) ---

    def snapshot(self) -> dict:
        self.check_timers()
        rem = self.visibility_remaining_seconds()
        redacted = self.locked or self.sharing_privacy
        paired = [
            {
                'id': p['id'],
                'name': p['name'],
                'category': p.get('category', 'phone'),
                'online': bool(p.get('online', True)),
                'battery': None if self.locked else p.get('battery'),
                'charging': False if self.locked else bool(p.get('charging', False)),
                'networkType': '' if self.locked else str(p.get('networkType') or ''),
                'hotspotAvailable': False if self.locked else bool(p.get('hotspotAvailable', False)),
                'hotspotConnected': False if self.locked else (self._active_hotspot_device == p['id']),
                'storageMounted': bool(p.get('storageMounted', False)),
            }
            for p in self._paired_peers.values()
        ]
        nearby = [
            {
                'id': n['id'],
                'name': n['name'],
                'category': n.get('category', 'phone'),
                'online': bool(n.get('online', True)),
            }
            for n in self._nearby_peers.values()
        ] if self.enabled else []
        pending_drops = [] if redacted else [
            {
                'offer_id': d['offer_id'],
                'source_name': d['source_name'],
                'filename': d['filename'],
                'size': d['size'],
                'sizeLabel': format_bytes(d['size']),
            }
            for d in self._pending_drops.values()
        ]
        active_tx = [
            {
                'offer_id': t.offer_id,
                'peer_name': t.peer_name,
                'direction': t.direction,
                'filename': '' if redacted else t.filename,
                'percent': int(round(100.0 * t.received_bytes / max(1, t.declared_size))),
            }
            for t in self._active_transfers.values()
        ]
        pending_ho = [] if redacted else [
            {
                'offer_id': h['offer_id'],
                'source_name': h['source_name'],
                'app_name': h['app_name'],
                'title': h.get('title', ''),
                'ttlLabel': format_countdown(max(0, int(round(h['expires_at'] - self.wall_clock())))),
            }
            for h in self._pending_handoffs.values()
        ]
        return {
            'enabled': bool(self.enabled),
            'available': True,
            'isolated': bool(self.isolated),
            'visibility': self.visibility,
            'visibilityIndex': VISIBILITY_MODES.index(self.visibility),
            'visibilityRemaining': rem,
            'visibilityCountdown': format_countdown(rem),
            'scanning': bool(self.scanning),
            'busy': bool(self.busy),
            'locked': bool(self.locked),
            'deviceName': self.device_name,
            'pairedDevices': paired,
            'nearbyDevices': nearby,
            'pendingDrops': pending_drops,
            'activeTransfers': active_tx,
            'pendingHandoffs': pending_ho,
            'pairingRequest': None if self.locked else self._public_pairing_request(),
            'note': self.note,
            'error': self.error,
        }

    def shutdown(self) -> None:
        self._stopped = True
        if self._tick_timer and GLib is not None:
            try:
                GLib.source_remove(self._tick_timer)
            except Exception:
                pass
            self._tick_timer = 0
        if self._control_watch and GLib is not None:
            try:
                GLib.source_remove(self._control_watch)
            except Exception:
                pass
            self._control_watch = 0
        if self._control_sock is not None:
            try:
                self._control_sock.close()
            except OSError:
                pass
            self._control_sock = None
            (self.runtime_dir / 'control.sock').unlink(missing_ok=True)
        if self._peer_server_sock is not None:
            try:
                self._peer_server_sock.close()
            except OSError:
                pass
            self._peer_server_sock = None
        if self._peer_thread is not None:
            self._peer_thread.join(timeout=1.0)
            self._peer_thread = None
        self._revoke_all_active_state()
        if self.visibility == 'everyone':
            self.visibility = 'paired' if self._paired_peers else 'hidden'
            self.everyone_expires_at = None
        self._activities.close()
        if self._kdeconnect is not None:
            self._kdeconnect.shutdown()
        self._write_bridge_files()


def send_envelope_tcp(host: str, port: int, envelope: dict, *, timeout: float = 2.0) -> dict:
    """Send one newline-delimited JSON envelope over TCP and parse the JSON ack."""
    data = (json.dumps(envelope, separators=(',', ':')) + '\n').encode('utf-8')
    with socket.create_connection((host, int(port)), timeout=timeout) as sock:
        sock.settimeout(timeout)
        sock.sendall(data)
        buf = bytearray()
        while len(buf) < MAX_CONTROL_LINE_BYTES:
            chunk = sock.recv(4096)
            if not chunk:
                break
            buf.extend(chunk)
            if b'\n' in buf:
                break
        line = bytes(buf.split(b'\n', 1)[0])
        return json.loads(line.decode('utf-8')) if line else {'ok': False}
