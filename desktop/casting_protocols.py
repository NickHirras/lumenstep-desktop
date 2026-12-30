# SPDX-License-Identifier: GPL-2.0-or-later
"""Discovery and protocol drivers for Google Cast v2, AirPlay 2 / HAP, and Miracast (MICE + WifiP2P)."""
from __future__ import annotations

from dataclasses import dataclass, field
import hashlib
import ipaddress
import json
import math
import os
from pathlib import Path
import plistlib
import re
import secrets
import select
import socket
import ssl
import struct
import subprocess
import threading
import time
from typing import Callable
from urllib.parse import quote, urlsplit
import uuid

import airplay_mirroring
import airplay_playback
import cast_streaming
import casting_crypto as crypto
from casting_media import QUALITY_PRESETS, MirroringProcess, ScreenCastPipeline, route_local_ip

MDNS_GROUP = '224.0.0.251'
MDNS_PORT = 5353
MDNS_SERVICES = (
    '_googlecast._tcp.local.',
    '_airplay._tcp.local.',
    '_raop._tcp.local.',
    '_display._tcp.local.',
)

# Google Cast Default Media Receiver app ID.
DEFAULT_MEDIA_RECEIVER_ID = 'CC1AD845'
NS_CONNECTION = 'urn:x-cast:com.google.cast.tp.connection'
NS_HEARTBEAT = 'urn:x-cast:com.google.cast.tp.heartbeat'
NS_RECEIVER = 'urn:x-cast:com.google.cast.receiver'
NS_MEDIA = 'urn:x-cast:com.google.cast.media'
NS_DEVICE_AUTH = 'urn:x-cast:com.google.cast.tp.deviceauth'
# How long a Google Cast device that proved who it was before has to prove it again.
CAST_AUTH_SECONDS = 5.0

# Wi-Fi Display Source Information Element (subelement 0: device info, session mgmt port 7236, max throughput).
WFD_SOURCE_IE = bytes([0x00, 0x00, 0x06, 0x00, 0x10, 0x1C, 0x44, 0x00, 0x32])
NM_DEVICE_TYPE_WIFI_P2P = 30
WIFI_DIRECT_SECONDS = 30.0
MICE_CMD_SOURCE_READY = 0x01
MICE_CMD_STOP_PROJECTION = 0x02
MICE_TLV_FRIENDLY_NAME = 0x00
MICE_TLV_RTSP_PORT = 0x02
MICE_TLV_SOURCE_ID = 0x03

# Wi-Fi Display's CEA formats this source sends, best first: the format's bit,
# the picture, and the bit of the lowest H.264 level that carries it.
WFD_CEA_FORMATS = (
    (1 << 8, (1920, 1080, 60), 1 << 4),     # level 4.2
    (1 << 7, (1920, 1080, 30), 1 << 2),     # level 4
    (1 << 5, (1280, 720, 30), 1 << 0),      # level 3.1
)
WFD_PROFILE_BASELINE = 0x01                 # Constrained Baseline: every sink takes it
WFD_PROFILE_HIGH = 0x02                     # Constrained High

PROTOCOL_LABELS = {
    'googlecast': 'Google Cast',
    'airplay2': 'AirPlay 2',
    'miracast': 'Miracast',
}


AIRPLAY_CODE_FLAGS = 0x08 | 0x200      # a code every time, or the first time
AIRPLAY_CODE_SHOWN = (200, 453)        # 453: it will show the code in a moment
AIRPLAY_REFUSALS = (401, 403, 470)


class CastAppUnavailableError(RuntimeError):
    """The receiver would not start the app it was asked for."""


class SoundUnavailableError(RuntimeError):
    """This AirPlay device takes no sound the way a speaker does."""


class PasswordRequiredError(RuntimeError):
    """The device wants its AirPlay password, or another than the one it was given."""


class PairingRequiredError(RuntimeError):
    """Raised when an AirPlay 2 receiver requires a 4-digit PIN pairing flow."""


# Apple devices announce a hardware code such as "AppleTV14,1", which means nothing to a person.
APPLE_MODELS = {
    'AppleTV': 'Apple TV', 'AudioAccessory': 'HomePod', 'AirPort': 'AirPort Express',
    'Mac': 'Mac', 'MacBook': 'MacBook', 'MacBookAir': 'MacBook Air', 'MacBookPro': 'MacBook Pro',
    'Macmini': 'Mac mini', 'MacPro': 'Mac Pro', 'iMac': 'iMac', 'iMacPro': 'iMac Pro',
}


def model_name(model: str, name: str = '') -> str:
    """The model as a person says it, or nothing when it is a code or the name says it already."""
    code = re.fullmatch(r'([A-Za-z]+)\d+,\d+', model.strip())
    shown = APPLE_MODELS.get(code.group(1), '') if code else model.strip()
    return '' if shown.lower() in name.lower() else shown


@dataclass
class CastTarget:
    id: str
    name: str
    protocol: str  # 'googlecast' | 'airplay2' | 'miracast'
    host: str
    port: int
    transport: str = 'lan'  # 'lan' | 'raop' | 'mice' | 'wifi-p2p'
    category: str = 'tv'  # 'tv' | 'speaker'
    model: str = ''
    supports_video: bool = True
    supports_audio: bool = True
    online: bool = True
    paired: bool = False
    manual: bool = False
    requires_pin: bool = False
    features: int = 0
    txt: dict[str, str] = field(default_factory=dict)
    # Where an AirPlay device takes sound the classic way, and what it says about that.
    speaker_port: int = 0
    speaker_txt: dict[str, str] = field(default_factory=dict)
    p2p_device_path: str = ''
    p2p_peer_path: str = ''
    hw_address: str = ''

    @property
    def kind(self) -> str:
        """What a person would call the device, for its picture: a Mac takes AirPlay as a television does."""
        if self.protocol == 'airplay2':
            if self.model.startswith(('Mac', 'iMac')):
                return 'computer'
            if self.model.startswith('AudioAccessory'):     # Apple's own speakers
                return 'speaker'
        return 'speaker' if self.category == 'speaker' else 'tv'

    def to_dict(self, *, active: bool = False) -> dict:
        return {
            'id': self.id,
            'name': self.name,
            'kind': self.kind,
            'protocol': self.protocol,
            'protocolLabel': PROTOCOL_LABELS.get(self.protocol, self.protocol),
            'host': self.host,
            'port': int(self.port),
            'transport': self.transport,
            'category': self.category,
            'model': model_name(self.model, self.name),
            'supportsVideo': bool(self.supports_video),
            'supportsAudio': bool(self.supports_audio),
            'online': bool(self.online),
            'paired': bool(self.paired),
            'manual': bool(self.manual),
            'requiresPin': bool(self.requires_pin),
            'active': bool(active),
        }


def _clean_label(raw: object, fallback: str = 'TV', limit: int = 80) -> str:
    text = str(raw or '')
    cleaned = ' '.join(''.join(ch for ch in text if ch.isprintable()).split())
    return cleaned[:limit] or fallback


def without_twins(targets: dict[str, CastTarget]) -> dict[str, CastTarget]:
    """One entry for each AirPlay device. A device announces itself as a screen
    (_airplay._tcp) and again as a speaker (_raop._tcp), and writes its address
    with colons in the first and without them in the second. The first keeps
    what the second says about the way it takes sound."""
    def device(target_id: str) -> str:
        return target_id.partition(':')[2].replace(':', '').upper()
    whole = {device(tid): t for tid, t in targets.items() if tid.startswith('airplay:')}
    alone = {}
    for tid, target in targets.items():
        twin = whole.get(device(tid)) if tid.startswith('raop:') else None
        if twin is None:
            alone[tid] = target
        else:
            twin.speaker_port, twin.speaker_txt = target.speaker_port, target.speaker_txt
    return alone


def takes_pictures(features: int) -> bool:
    """Whether an AirPlay device takes videos or a screen. One that says nothing about itself is a TV."""
    return not features or airplay_mirroring.shows_pictures(features)


def no_code_reason(target: CastTarget, code: int) -> str:
    """What to tell a person whose AirPlay device answered a request to show its
    code with this HTTP status instead."""
    if code not in AIRPLAY_REFUSALS:
        return f'{target.name} did not show a code. Try again.'
    # A Mac announces act=2 while it takes only devices signed in to its owner's Apple Account.
    # One added by address has announced nothing, and that is how a Mac starts out.
    if 'mac' in target.model.lower() and (not target.txt or target.txt.get('act') == '2'):
        return (f'{target.name} only accepts its owner’s Apple devices. On that Mac, search System Settings for '
                '“AirPlay Receiver” and set “Allow AirPlay for” to “Anyone on the Same Network”. Then try again.')
    return f'{target.name} does not accept this computer. Allow it in that device’s AirPlay settings, then try again.'


def forgotten_reason(target: CastTarget) -> str:
    return (f'{target.name} no longer knows this computer. In Settings → Casting, choose Forget… for it, '
            'then cast again.')


def _number(info: object, key: str) -> int:
    """A whole number from what a device said about itself, or 0 where it said something else."""
    try:
        return int(info.get(key) or 0) if isinstance(info, dict) else 0
    except (TypeError, ValueError, OverflowError):
        return 0


# --- Pure-stdlib mDNS / DNS-SD codec ---

def _encode_dns_name(name: str) -> bytes:
    out = bytearray()
    for part in name.strip('.').split('.'):
        raw = part.encode('utf-8')
        if not raw or len(raw) > 63:
            raise ValueError(f'Invalid DNS label: {part!r}')
        out.append(len(raw))
        out.extend(raw)
    out.append(0)
    return bytes(out)


def _decode_dns_name(packet: bytes, offset: int) -> tuple[str, int]:
    labels: list[str] = []
    pos = offset
    jumped = False
    end_pos = offset
    seen: set[int] = set()
    size = 0
    while pos < len(packet):
        # A name is 255 bytes at most. Longer ones only make decoding slow.
        if pos in seen or size > 255:
            break
        seen.add(pos)
        length = packet[pos]
        if length == 0:
            if not jumped:
                end_pos = pos + 1
            break
        if (length & 0xC0) == 0xC0:
            if pos + 1 >= len(packet):
                break
            ptr = ((length & 0x3F) << 8) | packet[pos + 1]
            if not jumped:
                end_pos = pos + 2
            pos = ptr
            jumped = True
            continue
        pos += 1
        if pos + length > len(packet):
            break
        labels.append(packet[pos:pos + length].decode('utf-8', 'replace'))
        size += length + 1
        pos += length
    return '.'.join(labels) + ('.' if labels else ''), end_pos


def encode_ptr_query(services: tuple[str, ...] = MDNS_SERVICES) -> bytes:
    """Build a DNS-SD PTR query packet for the requested service types."""
    header = struct.pack('!HHHHHH', 0, 0x0000, len(services), 0, 0, 0)
    body = bytearray()
    for svc in services:
        body.extend(_encode_dns_name(svc))
        body.extend(struct.pack('!HH', 12, 0x0001))  # QTYPE=PTR, QCLASS=IN
    return header + bytes(body)


def encode_dns_service_response(
    service_type: str,
    instance_name: str,
    host_name: str,
    ipv4: str,
    port: int,
    txt: dict[str, str],
) -> bytes:
    """Build an mDNS response packet advertising one service (used by loopback discovery tests)."""
    full_instance = f'{instance_name}.{service_type.strip(".")}.'
    svc_norm = service_type.strip('.') + '.'
    host_norm = host_name.strip('.') + '.'
    header = struct.pack('!HHHHHH', 0, 0x8400, 0, 1, 0, 3)

    def rr(name: str, rtype: int, rdata: bytes) -> bytes:
        return _encode_dns_name(name) + struct.pack('!HHIH', rtype, 0x0001, 120, len(rdata)) + rdata

    txt_raw = bytearray()
    for k, v in txt.items():
        entry = f'{k}={v}'.encode('utf-8')[:255]
        txt_raw.append(len(entry))
        txt_raw.extend(entry)
    if not txt_raw:
        txt_raw.append(0)

    answers = bytearray()
    answers.extend(rr(svc_norm, 12, _encode_dns_name(full_instance)))  # PTR
    answers.extend(rr(full_instance, 33, struct.pack('!HHH', 0, 0, port) + _encode_dns_name(host_norm)))  # SRV
    answers.extend(rr(full_instance, 16, bytes(txt_raw)))  # TXT
    answers.extend(rr(host_norm, 1, socket.inet_aton(ipv4)))  # A
    return header + bytes(answers)


def decode_dns_packet(packet: bytes) -> list[dict]:
    """Decode DNS resource records (PTR, TXT, SRV, A, AAAA) from a raw mDNS packet."""
    if len(packet) < 12:
        return []
    _, _, qdcount, ancount, nscount, arcount = struct.unpack('!HHHHHH', packet[:12])
    pos = 12
    for _ in range(qdcount):
        _, pos = _decode_dns_name(packet, pos)
        pos += 4
        if pos > len(packet):
            return []
    records: list[dict] = []
    for _ in range(ancount + nscount + arcount):
        if pos >= len(packet):
            break
        name, pos = _decode_dns_name(packet, pos)
        if pos + 10 > len(packet):
            break
        rtype, _, _, rdlen = struct.unpack('!HHIH', packet[pos:pos + 10])
        pos += 10
        if pos + rdlen > len(packet):
            break
        rdata = packet[pos:pos + rdlen]
        rdata_start = pos
        pos += rdlen
        if rtype == 12:  # PTR
            target, _ = _decode_dns_name(packet, rdata_start)
            records.append({'type': 'PTR', 'name': name.lower(), 'target': target})
        elif rtype == 16:  # TXT
            kv: dict[str, str] = {}
            tpos = 0
            while tpos < len(rdata):
                ln = rdata[tpos]
                tpos += 1
                if tpos + ln > len(rdata):
                    break
                item = rdata[tpos:tpos + ln].decode('utf-8', 'replace')
                tpos += ln
                if '=' in item:
                    k, v = item.split('=', 1)
                    kv[k] = v
                elif item:
                    kv[item] = ''
            records.append({'type': 'TXT', 'name': name.lower(), 'txt': kv})
        elif rtype == 33 and len(rdata) >= 6:  # SRV
            _, _, srv_port = struct.unpack('!HHH', rdata[:6])
            srv_host, _ = _decode_dns_name(packet, rdata_start + 6)
            records.append({'type': 'SRV', 'name': name.lower(), 'host': srv_host.lower(), 'port': srv_port})
        elif rtype == 1 and len(rdata) == 4:  # A
            records.append({'type': 'A', 'name': name.lower(), 'ip': socket.inet_ntoa(rdata)})
        elif rtype == 28 and len(rdata) == 16:  # AAAA
            records.append({'type': 'AAAA', 'name': name.lower(), 'ip': socket.inet_ntop(socket.AF_INET6, rdata)})
    return records


def _parse_airplay_features(raw: str) -> int:
    if not raw:
        return 0
    parts = [p.strip() for p in raw.split(',')]
    try:
        if len(parts) == 2:
            low = int(parts[0], 0) & 0xFFFFFFFF
            high = int(parts[1], 0) & 0xFFFFFFFF
            return low | (high << 32)
        return int(parts[0], 0)
    except ValueError:
        return 0


def is_on_this_network(ip: str) -> bool:
    """Whether a device that announced this address can be one nearby. Anyone on
    the network can announce anything, so a screen is offered neither at this
    computer's own address nor, from a home or office network, on the internet."""
    try:
        address = ipaddress.ip_address(ip)
    except ValueError:
        return False
    if address.is_loopback:
        return bool(os.getenv('LUMEN_MDNS_PORT')) or os.getenv('LUMEN_CAST_TEST') == '1'
    if address.is_multicast or address.is_unspecified or address.is_reserved:
        return False
    if address.version == 6 or not address.is_global:
        return True
    return ipaddress.ip_address(route_local_ip(ip)).is_global       # some networks give everyone a public one


def _flags(raw: object) -> int:
    try:
        return int(str(raw or '0'), 0)
    except ValueError:
        return 0


def announced_target(service: str, name: str, ip: str, port: int, txt: dict[str, str]) -> CastTarget | None:
    """The device behind one announcement on the network, or None where it
    names an address that cannot be one nearby."""
    if not is_on_this_network(ip):
        return None
    common = {'host': ip, 'supports_audio': True, 'txt': txt}
    if service.startswith('_googlecast._tcp'):
        model = _clean_label(txt.get('md'), fallback='')
        abilities = _flags(txt.get('ca'))
        video = bool(abilities & 0x01) if abilities else ('audio' not in model.lower() and 'mini' not in model.lower())
        return CastTarget(
            id=f"cast:{txt.get('id') or f'{ip}:{port}'}", name=_clean_label(txt.get('fn') or name),
            protocol='googlecast', port=port or 8009, category='tv' if video else 'speaker', model=model,
            supports_video=video, **common)
    if service.startswith('_airplay._tcp'):
        features = _parse_airplay_features(txt.get('features', ''))
        video = takes_pictures(features)
        return CastTarget(
            id=f"airplay:{txt.get('deviceid') or f'{ip}:{port}'}", name=_clean_label(name),
            protocol='airplay2', port=port or 7000, category='tv' if video else 'speaker',
            model=_clean_label(txt.get('model'), fallback=''), supports_video=video,
            requires_pin=bool(_flags(txt.get('flags')) & AIRPLAY_CODE_FLAGS), features=features, **common)
    if service.startswith('_raop._tcp'):
        device, at, label = name.partition('@')
        return CastTarget(
            id=f"raop:{device if at else f'{ip}:{port}'}", name=_clean_label(label if at else name),
            protocol='airplay2', port=port or 5000, transport='raop', category='speaker',
            model=_clean_label(txt.get('am'), fallback=''), supports_video=False,
            speaker_port=port or 5000, speaker_txt=txt, **common)
    if service.startswith('_display._tcp'):
        return CastTarget(
            id=f'mice:{ip}:{port}', name=_clean_label(txt.get('fn') or name), protocol='miracast',
            port=port or 7250, transport='mice', category='tv', model='Miracast over LAN',
            supports_video=True, **common)
    return None


def parse_mdns_records(records: list[dict]) -> list[CastTarget]:
    """Assemble discovered CastTarget objects from decoded DNS-SD records."""
    ptrs: dict[str, set[str]] = {}
    srvs: dict[str, tuple[str, int]] = {}
    txts: dict[str, dict[str, str]] = {}
    addrs: dict[str, str] = {}
    for rec in records:
        rtype = rec['type']
        if rtype == 'PTR':
            ptrs.setdefault(rec['name'], set()).add(rec['target'])
        elif rtype == 'SRV':
            srvs[rec['name']] = (rec['host'], int(rec['port']))
        elif rtype == 'TXT':
            txts.setdefault(rec['name'], {}).update(rec['txt'])
        elif rtype == 'A':
            addrs[rec['name']] = rec['ip']
        elif rtype == 'AAAA' and rec['name'] not in addrs:
            addrs[rec['name']] = rec['ip']

    targets: dict[str, CastTarget] = {}
    for svc_type, instances in ptrs.items():
        for inst in instances:
            key = inst.lower()
            if key not in srvs:
                continue
            host_name, port = srvs[key]
            ip = addrs.get(host_name, '')
            if not ip:
                continue
            short = inst.split('.' + svc_type.rstrip('.'), 1)[0].rstrip('.')
            target = announced_target(svc_type, short, ip, port, txts.get(key, {}))
            if target is not None:
                targets[target.id] = target
    return list(targets.values())


MDNS_MAX_RECORDS = 4096


def query_mdns_services(
    timeout: float = 1.2,
    *,
    group: str | None = None,
    port: int | None = None,
    unicast_target: tuple[str, int] | None = None,
) -> list[CastTarget]:
    """Query DNS-SD services via UDP multicast (or loopback unicast during offline tests)."""
    test_port = os.getenv('LUMEN_MDNS_PORT', '').strip()
    if test_port and test_port.isdigit() and unicast_target is None:
        unicast_target = ('127.0.0.1', int(test_port))
    target_addr = unicast_target or (group or MDNS_GROUP, port or MDNS_PORT)
    packet = encode_ptr_query(MDNS_SERVICES)
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM, socket.IPPROTO_UDP)
    records: list[dict] = []
    try:
        if unicast_target is None:
            sock.setsockopt(socket.IPPROTO_IP, socket.IP_MULTICAST_TTL, 2)
        sock.settimeout(0.2)
        sock.sendto(packet, target_addr)
        deadline = time.monotonic() + max(0.2, timeout)
        while time.monotonic() < deadline:
            try:
                data, _ = sock.recvfrom(65535)
                # A flood of answers must not fill memory or the list of screens.
                records.extend(decode_dns_packet(data)[:max(0, MDNS_MAX_RECORDS - len(records))])
            except socket.timeout:
                continue
            except OSError:
                break
    except OSError:
        return []
    finally:
        sock.close()
    return parse_mdns_records(records)


def parse_wfd_sink_ie(ie_bytes: bytes | bytearray | list[int]) -> bool:
    """Return True if WFD Information Element subelement 0 declares a Sink or Dual-Role device."""
    raw = bytes(ie_bytes)
    pos = 0
    while pos + 3 <= len(raw):
        sub_id = raw[pos]
        sub_len = struct.unpack('>H', raw[pos + 1:pos + 3])[0]
        pos += 3
        if pos + sub_len > len(raw):
            break
        payload = raw[pos:pos + sub_len]
        pos += sub_len
        if sub_id == 0 and len(payload) >= 2:
            dev_info = struct.unpack('>H', payload[:2])[0]
            return (dev_info & 0x03) in (1, 3)
    return False


def _nm_bus():
    try:
        from gi.repository import Gio
        if os.getenv('LUMEN_NM_BUS', '').strip().lower() == 'session':
            return Gio.bus_get_sync(Gio.BusType.SESSION, None)
        return Gio.bus_get_sync(Gio.BusType.SYSTEM, None)
    except Exception:
        return None


def _nm_service() -> str:
    return os.getenv('LUMEN_NM_SERVICE') or 'org.freedesktop.NetworkManager'


def discover_wifi_p2p_sinks(start_find: bool = False) -> list[CastTarget]:
    """Enumerate Miracast Wi-Fi Direct peers exposed by NetworkManager WifiP2P devices."""
    try:
        from gi.repository import Gio, GLib
    except (ImportError, ValueError):
        return []
    bus = _nm_bus()
    if bus is None:
        return []
    svc = _nm_service()
    results: list[CastTarget] = []
    try:
        res = bus.call_sync(
            svc, '/org/freedesktop/NetworkManager',
            'org.freedesktop.NetworkManager', 'GetDevices',
            None, GLib.VariantType('(ao)'), Gio.DBusCallFlags.NONE, 1500, None,
        )
        dev_paths = res.unpack()[0]
    except Exception:
        return []

    for dpath in dev_paths:
        try:
            dt = bus.call_sync(
                svc, dpath, 'org.freedesktop.DBus.Properties', 'Get',
                GLib.Variant('(ss)', ('org.freedesktop.NetworkManager.Device', 'DeviceType')),
                GLib.VariantType('(v)'), Gio.DBusCallFlags.NONE, 1000, None,
            ).unpack()[0]
            if int(dt) != NM_DEVICE_TYPE_WIFI_P2P:
                continue
            if start_find:
                try:
                    bus.call_sync(
                        svc, dpath, 'org.freedesktop.NetworkManager.Device.WifiP2P', 'StartFind',
                        GLib.Variant('(a{sv})', ({'wfd-ies': GLib.Variant('ay', WFD_SOURCE_IE)},)),
                        None, Gio.DBusCallFlags.NONE, 1500, None,
                    )
                except Exception:
                    pass
            peers_var = bus.call_sync(
                svc, dpath, 'org.freedesktop.DBus.Properties', 'Get',
                GLib.Variant('(ss)', ('org.freedesktop.NetworkManager.Device.WifiP2P', 'Peers')),
                GLib.VariantType('(v)'), Gio.DBusCallFlags.NONE, 1000, None,
            ).unpack()[0]
        except Exception:
            continue
        for ppath in peers_var:
            try:
                props = bus.call_sync(
                    svc, ppath, 'org.freedesktop.DBus.Properties', 'GetAll',
                    GLib.Variant('(s)', ('org.freedesktop.NetworkManager.WifiP2PPeer',)),
                    GLib.VariantType('(a{sv})'), Gio.DBusCallFlags.NONE, 1000, None,
                ).unpack()[0]
            except Exception:
                continue
            wfd_ies = props.get('WfdIEs') or b''
            if not parse_wfd_sink_ie(wfd_ies):
                continue
            hw = str(props.get('HwAddress') or '').strip()
            name = _clean_label(props.get('Name') or hw or 'Miracast Display')
            tid = f'p2p:{hw or ppath}'
            results.append(CastTarget(
                id=tid,
                name=name,
                protocol='miracast',
                host=hw,
                port=7236,
                transport='wifi-p2p',
                category='tv',
                model='Wi-Fi Direct Display',
                supports_video=True,
                supports_audio=True,
                p2p_device_path=dpath,
                p2p_peer_path=ppath,
                hw_address=hw,
            ))
    return results


def validate_cast_address(raw: str) -> tuple[str, int | None]:
    """Validate a manually entered TV hostname or IPv4 address (with optional :port)."""
    text = (raw or '').strip()
    if not text or any(ch.isspace() for ch in text) or '://' in text or '@' in text or '/' in text:
        raise ValueError('Enter the TV’s address, such as 192.168.1.45. It is in the TV’s network settings.')
    host, port = text, None
    if ':' in text:
        h, p_str = text.rsplit(':', 1)
        if not p_str.isdigit():
            raise ValueError('The number after the colon must be between 1 and 65535.')
        port = int(p_str)
        if not 1 <= port <= 65535:
            raise ValueError('The number after the colon must be between 1 and 65535.')
        host = h
    if not host:
        raise ValueError('Enter the TV’s address, such as 192.168.1.45. It is in the TV’s network settings.')
    allow_local = os.getenv('LUMEN_CAST_ALLOW_LOCALHOST') == '1' or os.getenv('LUMEN_CAST_TEST') == '1'
    try:
        local = ipaddress.ip_address(host).is_loopback
    except ValueError:
        if not re.match(r'^[A-Za-z0-9.-]{1,253}$', host):
            raise ValueError('Enter the TV’s address, such as 192.168.1.45. It is in the TV’s network settings.') from None
        local = host.lower() == 'localhost'
    if local and not allow_local:
        raise ValueError('That is this computer’s own address. Enter the TV’s, from its network settings.')
    return host, port


def probe_address(raw: str, timeout: float = 1.2) -> CastTarget | None:
    """Probe a host/IP across Google Cast (8009), AirPlay 2 (7000) and Miracast MICE (7250)."""
    host, explicit_port = validate_cast_address(raw)
    try:
        resolved_ip = socket.gethostbyname(host)
    except OSError:
        raise ValueError('No TV was found by that name. Check it, or enter an address such as 192.168.1.45.')

    def tcp_open(p: int) -> bool:
        try:
            with socket.create_connection((resolved_ip, p), timeout=timeout):
                return True
        except OSError:
            return False

    cast_port = explicit_port if explicit_port else 8009
    if tcp_open(cast_port) and (explicit_port is None or explicit_port == 8009):
        return CastTarget(
            id=f'cast:{resolved_ip}:{cast_port}',
            name=host,
            protocol='googlecast',
            host=resolved_ip,
            port=cast_port,
            transport='lan',
            category='tv',
            model='Google Cast',
            supports_video=True,
            supports_audio=True,
            manual=True,
        )
    airplay_port = explicit_port if explicit_port else 7000
    if tcp_open(airplay_port) and (explicit_port is None or explicit_port == 7000):
        info = fetch_airplay_info(resolved_ip, airplay_port, timeout=timeout)
        name = _clean_label((info or {}).get('name') or host)
        flags = _number(info, 'statusFlags')
        features = _number(info, 'features')
        return CastTarget(
            id=f"airplay:{(info or {}).get('deviceID') or f'{resolved_ip}:{airplay_port}'}",
            name=name,
            protocol='airplay2',
            host=resolved_ip,
            port=airplay_port,
            transport='lan',
            category='tv' if takes_pictures(features) else 'speaker',
            model=_clean_label((info or {}).get('model') or 'AirPlay 2', fallback='AirPlay 2'),
            supports_video=takes_pictures(features),
            supports_audio=True,
            manual=True,
            requires_pin=bool(flags & AIRPLAY_CODE_FLAGS),
            features=features,
            speaker_port=airplay_port,
        )
    mice_port = explicit_port if explicit_port else 7250
    if tcp_open(mice_port):
        return CastTarget(
            id=f'mice:{resolved_ip}:{mice_port}',
            name=host,
            protocol='miracast',
            host=resolved_ip,
            port=mice_port,
            transport='mice',
            category='tv',
            model='Miracast over LAN',
            supports_video=True,
            supports_audio=True,
            manual=True,
        )
    return None


# --- Google Cast v2 Protobuf & Session ---

def _pb_varint(val: int) -> bytes:
    v = int(val) & ((1 << 64) - 1)
    out = bytearray()
    while True:
        byte = v & 0x7F
        v >>= 7
        if v:
            out.append(byte | 0x80)
        else:
            out.append(byte)
            break
    return bytes(out)


def _pb_read_varint(data: bytes, pos: int) -> tuple[int, int]:
    shift = 0
    val = 0
    while pos < len(data):
        b = data[pos]
        pos += 1
        if shift > 63:
            raise ValueError('Protobuf varint is too long')
        val |= (b & 0x7F) << shift
        if not (b & 0x80):
            return val, pos
        shift += 7
    raise ValueError('Truncated protobuf varint')


def _pb_fields(data: bytes) -> dict[int, list]:
    """The fields of one protobuf message by number: whole numbers, or bytes."""
    fields: dict[int, list] = {}
    pos = 0
    while pos < len(data):
        key, pos = _pb_read_varint(data, pos)
        if key & 7 == 0:
            value, pos = _pb_read_varint(data, pos)
        elif key & 7 == 2:
            size, pos = _pb_read_varint(data, pos)
            if pos + size > len(data):
                raise ValueError('Truncated protobuf field')
            value, pos = data[pos:pos + size], pos + size
        else:
            raise ValueError('Unexpected protobuf field')
        fields.setdefault(key >> 3, []).append(value)
    return fields


def _pb_bytes(fields: dict[int, list], number: int) -> bytes:
    value = fields.get(number, [b''])[0]
    if not isinstance(value, bytes):
        raise ValueError('Not bytes')
    return value


def device_auth_challenge(nonce: bytes) -> bytes:
    """A DeviceAuthMessage asking a Google Cast device to sign this connection's
    certificate and `nonce` with the key of its own certificate, by SHA-256."""
    challenge = b'\x12' + _pb_varint(len(nonce)) + nonce + b'\x18\x01'
    return b'\x0a' + _pb_varint(len(challenge)) + challenge


def device_identity(reply: bytes, tls_cert: bytes, nonce: bytes) -> str:
    """The SHA-256 fingerprint of the certificate a Google Cast device gave for
    itself, when its key signed `nonce` and the certificate of this very TLS
    connection. A reply recorded elsewhere signs another connection's. '' for
    anything else. Google's chain and the dates are not checked: certificates of
    receivers that still work have expired (March 2025), and the TLS certificate
    is replaced every day or two. What lasts is the device's own certificate."""
    try:
        response = _pb_bytes(_pb_fields(reply), 2)
        fields = _pb_fields(response)
        signature, cert, echoed = (_pb_bytes(fields, n) for n in (1, 2, 5))
        sha256 = fields.get(6, [0])[0] == 1
    except (ValueError, IndexError):
        return ''
    if not signature or not cert or not tls_cert or echoed not in (nonce, b''):
        return ''                       # some receivers sign the certificate alone
    if not crypto.certificate_signed(cert, echoed + tls_cert, signature, sha256=sha256):
        return ''
    return hashlib.sha256(cert).hexdigest()


def not_the_same_device(target: CastTarget) -> str:
    kind = 'speaker' if target.category == 'speaker' else 'TV'
    return (f'This may not be the same {kind} as last time, so nothing was sent to it. If {target.name} '
            f'was reset or replaced, choose Forget… for it in Settings → Casting, then cast again.')


def encode_cast_message(
    source_id: str,
    destination_id: str,
    namespace: str,
    payload: dict | str | bytes,
) -> bytes:
    """Encode a Google Cast v2 CastMessage protobuf with 4-byte BE length prefix."""
    out = bytearray()
    # field 1: protocol_version = 0 (CASTV2_1_0)
    out.append((1 << 3) | 0)
    out.extend(_pb_varint(0))
    for fnum, val in ((2, source_id), (3, destination_id), (4, namespace)):
        raw = val.encode('utf-8')
        out.append((fnum << 3) | 2)
        out.extend(_pb_varint(len(raw)))
        out.extend(raw)
    if isinstance(payload, bytes):
        out.append((5 << 3) | 0)
        out.extend(_pb_varint(1))
        out.append((7 << 3) | 2)
        out.extend(_pb_varint(len(payload)))
        out.extend(payload)
    else:
        raw = (payload if isinstance(payload, str) else json.dumps(payload)).encode('utf-8')
        out.append((5 << 3) | 0)
        out.extend(_pb_varint(0))
        out.append((6 << 3) | 2)
        out.extend(_pb_varint(len(raw)))
        out.extend(raw)
    return struct.pack('>I', len(out)) + bytes(out)


def decode_cast_message(data: bytes) -> dict:
    """Decode one raw CastMessage protobuf payload (without the 4-byte length prefix)."""
    pos = 0
    fields: dict = {'protocol_version': 0, 'source_id': '', 'destination_id': '',
                    'namespace': '', 'payload_type': 0, 'payload_utf8': '', 'payload_binary': b''}
    while pos < len(data):
        key, pos = _pb_read_varint(data, pos)
        fnum = key >> 3
        wire = key & 0x07
        if wire == 0:
            val, pos = _pb_read_varint(data, pos)
            if fnum == 1:
                fields['protocol_version'] = val
            elif fnum == 5:
                fields['payload_type'] = val
        elif wire == 2:
            ln, pos = _pb_read_varint(data, pos)
            raw = data[pos:pos + ln]
            pos += ln
            if fnum == 2:
                fields['source_id'] = raw.decode('utf-8', 'replace')
            elif fnum == 3:
                fields['destination_id'] = raw.decode('utf-8', 'replace')
            elif fnum == 4:
                fields['namespace'] = raw.decode('utf-8', 'replace')
            elif fnum == 6:
                fields['payload_utf8'] = raw.decode('utf-8', 'replace')
            elif fnum == 7:
                fields['payload_binary'] = raw
        else:
            break
    return fields


# How long one message may take to arrive once it has begun, and how long a
# receiver may say nothing at all. It answers a ping every five seconds.
CAST_FRAME_SECONDS = 5.0
CAST_SILENCE_SECONDS = 20.0


def _recv_all(sock: socket.socket, count: int, deadline: float | None = None,
              stop: threading.Event | None = None) -> bytes:
    buf = bytearray()
    while len(buf) < count:
        if deadline is not None and (time.monotonic() > deadline or (stop is not None and stop.is_set())):
            raise EOFError('The message did not arrive')
        try:
            chunk = sock.recv(count - len(buf))
        except socket.timeout:
            if deadline is None:
                raise
            continue                # what has arrived is kept
        if not chunk:
            raise EOFError('Connection closed')
        buf.extend(chunk)
    return bytes(buf)


def read_cast_frame(sock: socket.socket, stop: threading.Event | None = None) -> dict:
    deadline = time.monotonic() + CAST_FRAME_SECONDS
    hdr = _recv_all(sock, 4, deadline, stop)
    (size,) = struct.unpack('>I', hdr)
    if size <= 0 or size > 4 * 1024 * 1024:
        raise ValueError(f'Invalid Cast frame size: {size}')
    body = _recv_all(sock, size, deadline, stop)
    return decode_cast_message(body)


def _dict(value: object) -> dict:
    return value if isinstance(value, dict) else {}


def _list(value: object) -> list:
    return value if isinstance(value, list) else []


def _finite(value: object) -> float | None:
    """A number a receiver sent, or None for anything else, infinity and NaN included."""
    try:
        number = float(value)
    except (TypeError, ValueError, OverflowError):
        return None
    return number if math.isfinite(number) else None


class GoogleCastSession:
    """Google Cast v2 TLS sender supporting Sony Google TV, Chromecast and Nest speakers."""

    def __init__(self, target: CastTarget, *, on_event: Callable[[dict], None] | None = None,
                 identity: str = ''):
        self.target = target
        self.on_event = on_event
        self.known_identity = identity      # what it proved to be the last time a cast worked
        self.identity = ''                  # what it proves to be now
        self._nonce = secrets.token_bytes(16)
        self._tls_cert = b''
        self._authed = threading.Event()
        self.source_id = 'sender-lumenstep'
        self._sock: ssl.SSLSocket | None = None
        self._send_lock = threading.Lock()
        self._req_id = 0
        self._stop_event = threading.Event()
        self._reader: threading.Thread | None = None
        self._heartbeat: threading.Thread | None = None
        self._transport_id = ''
        self._session_id = ''
        self._media_session_id: int | None = None
        self._ready = threading.Event()
        self._error = ''
        self.app_id = DEFAULT_MEDIA_RECEIVER_ID
        self._launch_refused = False
        self.gone = False                   # the receiver ended it or stopped answering
        self.lost = ''                      # what to tell the person, when it stopped answering
        self._ended_there = False           # closed by the receiver itself, which is answering
        self._answer: dict | None = None
        self._answered = threading.Event()

    def _next_req(self) -> int:
        self._req_id += 1
        return self._req_id

    def _send(self, dest: str, ns: str, payload: dict | bytes) -> None:
        packet = encode_cast_message(self.source_id, dest, ns, payload)
        with self._send_lock:
            sock = self._sock
            if sock is None:
                raise ConnectionError('Google Cast socket closed')
            sock.sendall(packet)

    def _wait_readable(self, sock: ssl.SSLSocket) -> bool:
        try:
            if sock.pending() > 0:
                return True
            readable, _, _ = select.select([sock], [], [], 0.05)
            return bool(readable)
        except (OSError, ValueError):
            return False

    def connect(self, timeout: float = 6.0, *, app_id: str = DEFAULT_MEDIA_RECEIVER_ID) -> None:
        """Open the control channel and start `app_id` on the receiver: its media
        player, or its mirroring app (cast_streaming.MIRRORING_APP_ID)."""
        self.app_id = app_id
        try:
            self._connect(timeout, app_id)
        except BaseException:
            self.stop()                     # no thread or socket stays behind a cast that never started
            raise

    def _connect(self, timeout: float, app_id: str) -> None:
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
        ctx.minimum_version = ssl.TLSVersion.TLSv1_2
        ctx.check_hostname = False
        ctx.verify_mode = ssl.CERT_NONE
        raw = socket.create_connection((self.target.host, self.target.port), timeout=timeout)
        raw.settimeout(timeout)
        self._sock = ctx.wrap_socket(raw, server_hostname=self.target.host)
        self._sock.settimeout(0.5)
        self._tls_cert = self._sock.getpeercert(binary_form=True) or b''
        if self._stop_event.is_set():
            raise ConnectionError('The cast was stopped')
        self._reader = threading.Thread(target=self._read_loop, daemon=True, name='cast-v2-reader')
        self._reader.start()
        # Asked first, so it is answered before the app has started.
        self._send('receiver-0', NS_DEVICE_AUTH, device_auth_challenge(self._nonce))
        if self.known_identity:
            self._authed.wait(CAST_AUTH_SECONDS)
            if self.identity != self.known_identity:
                raise RuntimeError(not_the_same_device(self.target))
        self._heartbeat = threading.Thread(target=self._heartbeat_loop, daemon=True, name='cast-v2-hb')
        self._heartbeat.start()

        self._send('receiver-0', NS_CONNECTION, {'type': 'CONNECT'})
        self._send('receiver-0', NS_RECEIVER, {'type': 'LAUNCH', 'appId': app_id,
                                                'requestId': self._next_req()})
        if not self._ready.wait(timeout=timeout):
            raise TimeoutError(self._error or f'{self.target.name} did not start casting. '
                                              'Restart it, then try again.')
        if self._launch_refused:
            raise CastAppUnavailableError(f'{self.target.name} cannot start that Cast app.')
        if self.gone or self._stop_event.is_set():
            raise ConnectionError(self._error or 'The cast was stopped')
        self._send(self._transport_id, NS_CONNECTION, {'type': 'CONNECT'})

    def offer_mirroring(self, streams: list[cast_streaming.StreamOffer], timeout: float = 8.0) -> int:
        """Offer these streams to the mirroring app. Records what it accepted on
        each stream and returns the UDP port it listens on."""
        seq_num = 1 + secrets.randbelow(1 << 30)
        self._answer = None
        self._answered.clear()
        self._send(self._transport_id, cast_streaming.NS_WEBRTC, cast_streaming.offer_message(streams, seq_num))
        deadline = time.monotonic() + timeout
        while self._answered.wait(max(0.0, deadline - time.monotonic())):
            answer = self._answer
            if answer is None:
                break                        # the connection closed
            if answer.get('seqNum') == seq_num:
                return cast_streaming.apply_answer(answer, streams)
            self._answered.clear()
        raise cast_streaming.CastStreamingError(
            self._error or f'{self.target.name} did not answer the offer to mirror.')

    def load_media(
        self,
        url: str,
        content_type: str = 'video/mp4',
        *,
        title: str = 'LumenStep Cast',
        subtitle: str = '',
        is_live: bool = False,
        start_seconds: float = 0.0,
    ) -> None:
        meta: dict = {'metadataType': 0, 'title': title}
        if subtitle:
            meta['subtitle'] = subtitle
        payload = {
            'type': 'LOAD',
            'requestId': self._next_req(),
            'autoplay': True,
            'currentTime': max(0.0, float(start_seconds)),
            'media': {
                'contentId': url,
                'contentType': content_type,
                'streamType': 'LIVE' if is_live else 'BUFFERED',
                'metadata': meta,
            },
        }
        self._send(self._transport_id, NS_MEDIA, payload)

    def play(self) -> None:
        if self._media_session_id is not None:
            self._send(self._transport_id, NS_MEDIA, {
                'type': 'PLAY', 'requestId': self._next_req(),
                'mediaSessionId': self._media_session_id,
            })

    def pause(self) -> None:
        if self._media_session_id is not None:
            self._send(self._transport_id, NS_MEDIA, {
                'type': 'PAUSE', 'requestId': self._next_req(),
                'mediaSessionId': self._media_session_id,
            })

    def seek(self, seconds: float) -> None:
        if self._media_session_id is not None:
            self._send(self._transport_id, NS_MEDIA, {
                'type': 'SEEK', 'requestId': self._next_req(),
                'mediaSessionId': self._media_session_id,
                'currentTime': max(0.0, float(seconds)),
            })

    def set_volume(self, level_pct: int, muted: bool | None = None) -> None:
        vol: dict = {'level': max(0.0, min(1.0, float(level_pct) / 100.0))}
        if muted is not None:
            vol['muted'] = bool(muted)
        self._send('receiver-0', NS_RECEIVER, {
            'type': 'SET_VOLUME', 'requestId': self._next_req(), 'volume': vol,
        })

    def stop(self) -> None:
        if self._stop_event.is_set():
            return
        self._stop_event.set()
        try:
            if self._media_session_id is not None and self._transport_id:
                self._send(self._transport_id, NS_MEDIA, {
                    'type': 'STOP', 'requestId': self._next_req(),
                    'mediaSessionId': self._media_session_id,
                })
            if self._session_id:
                self._send('receiver-0', NS_RECEIVER, {
                    'type': 'STOP', 'requestId': self._next_req(),
                    'sessionId': self._session_id,
                })
        except OSError:
            pass
        with self._send_lock:
            sock, self._sock = self._sock, None
        if sock is not None:
            try:
                sock.close()
            except OSError:
                pass
        if self._reader is not None and self._reader.is_alive() and threading.current_thread() != self._reader:
            self._reader.join(timeout=1.5)
        if self._heartbeat is not None and self._heartbeat.is_alive():
            self._heartbeat.join(timeout=1.5)

    def _heartbeat_loop(self) -> None:
        while not self._stop_event.wait(5.0):
            try:
                self._send('receiver-0', NS_HEARTBEAT, {'type': 'PING'})
            except OSError:
                break

    def _read_loop(self) -> None:
        try:
            self._follow()
        finally:
            # However the reading ends, nobody is left believing the cast goes on.
            self._answer = None
            self._answered.set()                 # nobody waits for an answer that cannot come
            self._authed.set()
            self._ready.set()
            if not self._stop_event.is_set():
                self.gone = True
                self._error = _stopped_answering(self.target)
                if not self._ended_there:
                    self.lost = self._error
                if self.on_event:
                    self.on_event({'event': 'closed'})

    def _follow(self) -> None:
        heard = time.monotonic()
        while not self._stop_event.is_set():
            sock = self._sock
            if sock is None:
                break
            if not self._wait_readable(sock):
                if self._stop_event.is_set() or self._sock is None:
                    break
                if time.monotonic() - heard > CAST_SILENCE_SECONDS:
                    break                        # switched off, or gone from the network
                continue
            try:
                with self._send_lock:
                    if self._sock is not sock:
                        break
                    msg = read_cast_frame(sock, self._stop_event)
                heard = time.monotonic()
            except socket.timeout:
                continue
            except (EOFError, OSError, ValueError):
                break
            ns = msg['namespace']
            if ns == NS_DEVICE_AUTH and not self._authed.is_set():
                self.identity = device_identity(msg['payload_binary'], self._tls_cert, self._nonce)
                self._authed.set()
                continue
            raw = msg['payload_utf8']
            if not raw:
                continue
            try:
                data = json.loads(raw)
            except (ValueError, RecursionError):
                continue
            if not isinstance(data, dict):
                continue
            if ns == NS_HEARTBEAT and data.get('type') == 'PING':
                try:
                    self._send(msg['source_id'] or 'receiver-0', NS_HEARTBEAT, {'type': 'PONG'})
                except OSError:
                    break
            elif ns == NS_RECEIVER and data.get('type') == 'LAUNCH_ERROR':
                self._launch_refused = True
                self._ready.set()
            elif ns == NS_CONNECTION and data.get('type') == 'CLOSE':
                if self._transport_id and msg['source_id'] == self._transport_id:
                    self._ended_there = True
                    break                    # the app closed its side
            elif ns == cast_streaming.NS_WEBRTC and data.get('type') == 'ANSWER':
                self._answer = data
                self._answered.set()
            elif ns == NS_RECEIVER and data.get('type') == 'RECEIVER_STATUS':
                status = _dict(data.get('status'))
                apps = [app for app in _list(status.get('applications')) if isinstance(app, dict)]
                if self._ready.is_set():
                    # The status lists what runs now. Without our session, something
                    # else has taken the TV, or it went back to its home screen.
                    if self._session_id and not any(
                            str(app.get('sessionId') or '') == self._session_id for app in apps):
                        self._ended_there = True
                        break
                else:
                    for app in apps:
                        if app.get('appId') == self.app_id and app.get('transportId'):
                            self._transport_id = str(app['transportId'])
                            self._session_id = str(app.get('sessionId') or '')
                            self._ready.set()
                            break
                vol = _dict(status.get('volume'))
                level = _finite(vol.get('level'))
                if self.on_event and level is not None:
                    self.on_event({
                        'event': 'volume',
                        'volume': int(round(max(0.0, min(1.0, level)) * 100)),
                        'muted': bool(vol.get('muted', False)),
                    })
            elif ns == NS_MEDIA and data.get('type') == 'MEDIA_STATUS':
                statuses = _list(data.get('status'))
                if statuses and isinstance(statuses[0], dict):
                    st = statuses[0]
                    number = _finite(st.get('mediaSessionId'))
                    if number is not None:
                        self._media_session_id = int(number)
                    if self.on_event:
                        self.on_event({
                            'event': 'media',
                            'playerState': str(st.get('playerState') or ''),
                            'position': max(0.0, _finite(st.get('currentTime')) or 0.0),
                        })


# --- AirPlay 2 / HAP Session ---

HTTP_SECONDS = 15.0
# How often an AirPlay device is asked whether it is still there, and how long a
# control waits for that question to be answered.
AIRPLAY_POLL_SECONDS = 5.0
AIRPLAY_BUSY_SECONDS = 2.0


def _stopped_answering(target: CastTarget) -> str:
    return f'{target.name} stopped answering. Check that it is on, then cast again.'


def _status_code(line: str) -> int:
    parts = line.split()
    if len(parts) < 2 or not parts[1].isdigit():
        raise ValueError('Not an answer')
    return int(parts[1][:4])


def _http_request(
    sock: socket.socket | crypto.HAPEncryptedSocket,
    method: str,
    path: str,
    *,
    headers: dict[str, str] | None = None,
    body: bytes = b'',
    encrypted: bool = False,
) -> tuple[int, dict[str, str], bytes]:
    hdrs = {'User-Agent': 'AirPlay/550.10', 'CSeq': '1'}
    if headers:
        hdrs.update(headers)
    if body and 'Content-Length' not in hdrs:
        hdrs['Content-Length'] = str(len(body))
    lines = [f'{method} {path} HTTP/1.1']
    for k, v in hdrs.items():
        lines.append(f'{k}: {v}')
    raw = ('\r\n'.join(lines) + '\r\n\r\n').encode('latin-1') + body
    sock.sendall(raw)
    if encrypted:
        assert isinstance(sock, crypto.HAPEncryptedSocket)
        start, resp_hdrs, resp_body = sock.read_http_message()
        code = _status_code(start)
        return code, resp_hdrs, resp_body
    assert isinstance(sock, socket.socket)
    # The answer's size and the whole time it may take are limited: a device can
    # send without end, or a byte at a time so that no single wait runs out. The
    # time runs from its first bytes: before those a person may have to be asked,
    # and the socket's own timeout is what limits that.
    deadline = None

    def more(limit: int) -> bytes:
        nonlocal deadline
        if deadline is not None and time.monotonic() > deadline:
            raise TimeoutError('The answer took too long')
        chunk = sock.recv(limit)
        if deadline is None:
            deadline = time.monotonic() + HTTP_SECONDS
        return chunk

    buf = bytearray()
    while b'\r\n\r\n' not in buf:
        chunk = more(4096)
        if not chunk:
            raise EOFError('AirPlay socket closed')
        buf.extend(chunk)
        if len(buf) > crypto.MAX_HEAD:
            raise ValueError('The answer is too long')
    sep = buf.index(b'\r\n\r\n')
    head = bytes(buf[:sep]).decode('latin-1').split('\r\n')
    code = _status_code(head[0])
    resp_hdrs = {}
    for line in head[1:]:
        if ':' in line:
            k, v = line.split(':', 1)
            resp_hdrs[k.strip().lower()] = v.strip()
    rest = bytes(buf[sep + 4:])
    clen = crypto.body_length(resp_hdrs)
    while len(rest) < clen:
        chunk = more(min(65536, clen - len(rest)))
        if not chunk:
            break
        rest += chunk
    return code, resp_hdrs, rest[:clen]


def fetch_airplay_info(host: str, port: int = 7000, timeout: float = 2.0) -> dict | None:
    try:
        with socket.create_connection((host, port), timeout=timeout) as sock:
            code, _, body = _http_request(sock, 'GET', '/info')
            if code == 200 and body:
                try:
                    data = plistlib.loads(body)
                    return data if isinstance(data, dict) else None
                except Exception:
                    return None
    except (OSError, EOFError, ValueError):
        return None
    return None


def decibels(level_pct: float, muted: bool | None = False) -> float:
    """A volume as AirPlay has it."""
    return -144.0 if muted or level_pct <= 0 else -30.0 + min(100.0, float(level_pct)) * 0.3


class AirPlay2Session:
    """AirPlay 2 sender supporting HAP transient/PIN pairing, /pair-verify, /play and /photo."""

    def __init__(
        self,
        target: CastTarget,
        *,
        pairing_creds: dict | None = None,
        on_save_pairing: Callable[[dict], None] | None = None,
        on_event: Callable[[dict], None] | None = None,
        on_waiting: Callable[[], None] | None = None,
        password: airplay_mirroring.Password | None = None,
    ):
        self.target = target
        self.password = password
        self.on_waiting = on_waiting            # the receiver asks the person at it whether to allow this
        self.features = target.features
        self._player: airplay_playback.Playback | None = None
        self.pairing_creds = dict(pairing_creds) if pairing_creds else None
        self.on_save_pairing = on_save_pairing
        self.on_event = on_event
        self._raw_sock: socket.socket | None = None
        self._enc_sock: crypto.HAPEncryptedSocket | None = None
        self._rev_sock: socket.socket | None = None
        self._session_id = str(uuid.uuid4())
        self._client_id = str(uuid.uuid4())
        self._active = False
        self._forgotten = False
        self.gone = False
        self._lost = ''
        self._io_lock = threading.Lock()    # one request and its answer at a time
        self._stop_event = threading.Event()
        self._watcher: threading.Thread | None = None

    def _conn(self) -> tuple[socket.socket | crypto.HAPEncryptedSocket, bool]:
        if self._enc_sock is not None:
            return self._enc_sock, True
        if self._raw_sock is None:
            raise ConnectionError('AirPlay socket closed')
        return self._raw_sock, False

    def _req(self, method: str, path: str, *, headers: dict[str, str] | None = None,
             body: bytes = b'') -> tuple[int, dict[str, str], bytes]:
        if not self._io_lock.acquire(timeout=AIRPLAY_BUSY_SECONDS):
            raise TimeoutError(_stopped_answering(self.target))
        try:
            return self._exchange(method, path, headers=headers, body=body)
        finally:
            self._io_lock.release()

    def _exchange(self, method: str, path: str, *, headers: dict[str, str] | None = None,
                  body: bytes = b'') -> tuple[int, dict[str, str], bytes]:
        sock, enc = self._conn()
        hdrs = {'X-Apple-Session-ID': self._session_id}
        if path.startswith('/pair-'):
            hdrs['X-Apple-HKP'] = '3'       # the HomeKit kind of pairing. A Mac refuses a request that does not say so
        if headers:
            hdrs.update(headers)
        return _http_request(sock, method, path, headers=hdrs, body=body, encrypted=enc)

    @property
    def lost(self) -> str:
        """What to tell the person, when it stopped answering."""
        silent = self._player is not None and self._player.silent
        return _stopped_answering(self.target) if silent else self._lost

    def _activate(self) -> None:
        if self._stop_event.is_set():
            raise ConnectionError('AirPlay was stopped')
        self._active = True
        self._watcher = threading.Thread(target=self._watch, daemon=True, name='airplay-watch')
        self._watcher.start()

    def _still_answers(self) -> bool:
        """Ask for the position. Any answer, a refusal too, means it is there.
        The event connection is not asked: many receivers never answer it."""
        if not self._io_lock.acquire(timeout=1.0):
            return True                     # a control is waiting for its answer
        try:
            raw = self._raw_sock
            if raw is None:
                return False
            before = raw.gettimeout()
            raw.settimeout(CAST_SILENCE_SECONDS)
            try:
                self._exchange('GET', '/scrub')
            finally:
                raw.settimeout(before)
        except (EOFError, OSError):
            return False
        except ValueError:
            pass                            # something answered
        finally:
            self._io_lock.release()
        return True

    def _watch(self) -> None:
        while not self._stop_event.wait(AIRPLAY_POLL_SECONDS):
            if not self._still_answers() and not self._stop_event.is_set():
                self.gone = True
                self._lost = _stopped_answering(self.target)
                if self.on_event:
                    self.on_event({'event': 'closed'})
                return

    def connect(self, timeout: float = 6.0) -> None:
        self._raw_sock = socket.create_connection((self.target.host, self.target.port), timeout=timeout)
        info = None
        try:
            code, _, body = self._req('GET', '/info')
            if code == 200 and body:
                info = plistlib.loads(body)
            if not isinstance(info, dict):
                info = None
        except Exception:
            info = None

        self.features = _number(info, 'features') or self.features
        if airplay_mirroring.is_television(self.features):
            if self._open_player():
                return
            self._raw_sock = socket.create_connection((self.target.host, self.target.port), timeout=timeout)

        flags = _number(info, 'statusFlags')
        requires_pin = self.target.requires_pin or bool(flags & AIRPLAY_CODE_FLAGS)

        if self.pairing_creds:
            try:
                self._pair_verify(self.pairing_creds)
                self._open_reverse()
                self._activate()
                return
            except Exception:
                # Anyone can go by this device's name. One that was paired and cannot
                # prove it is that one plays nothing until a new code is typed.
                self.pairing_creds = None
                self._forgotten = requires_pin = True

        if requires_pin:
            raise PairingRequiredError(f'Type the 4 digits {self.target.name} is showing.')

        try:
            self._pair_setup_transient()
            self._open_reverse()
            self._activate()
        except Exception:
            # Receiver declined transient pairing: it wants the code on its screen.
            raise PairingRequiredError(f'Type the 4 digits {self.target.name} is showing.')

    def _open_player(self) -> bool:
        """Open a session of the kind a mirrored screen has, in which videos
        play. False where the receiver takes none, and POST /play is what is left."""
        if self._stop_event.is_set():
            raise ConnectionError('AirPlay playback was stopped')
        self._hang_up()                         # it has a connection of its own
        player = airplay_playback.Playback(
            self.target.host, self.target.port, self.pairing_creds, name=socket.gethostname() or 'LumenStep',
            on_event=self.on_event, waiting=self.on_waiting, password=self.password)
        self._player = player
        try:
            player.open()
        except airplay_mirroring.PasswordNeeded:
            self._player = None
            raise PasswordRequiredError(f'{self.target.name} asks for its AirPlay password.') from None
        except (airplay_playback.PlaybackUnavailable, airplay_mirroring.MirroringUnavailable):
            self._player = None
            return False
        except airplay_mirroring.PairingNeeded:
            self._player = None
            self._forgotten = bool(self.pairing_creds)
            raise PairingRequiredError(f'Type the 4 digits {self.target.name} is showing.') from None
        self._active = True
        return True

    @property
    def ended(self) -> bool:
        return self._player is not None and self._player.ended

    @property
    def takes_photos(self) -> bool:
        return self._player is None

    def begin_pin_pairing(self) -> None:
        """Have the receiver show its code, which may first ask the person at it
        whether to allow this computer. Raises with what to tell the person here
        when it does not, so nobody is asked for a code that is not there."""
        refused = f'This computer was not accepted on {self.target.name}. Try again, and accept it there.'
        asked_at = time.monotonic()
        try:
            if self._raw_sock is None and not self._stop_event.is_set():
                self._raw_sock = socket.create_connection((self.target.host, self.target.port), timeout=5.0)
            if self._stop_event.is_set() or self._raw_sock is None:
                raise ConnectionError('AirPlay pairing was canceled')
            sock = self._raw_sock
            sock.settimeout(airplay_mirroring.ACCEPT_TIMEOUT)
            code, _, _ = self._req('POST', '/pair-pin-start')
            sock.settimeout(5.0)
        except TimeoutError:
            self.stop()
            raise RuntimeError(refused) from None
        except (OSError, EOFError, ValueError, IndexError):
            self.stop()
            raise RuntimeError(f'There was no answer from {self.target.name}. Try again.') from None
        if code not in AIRPLAY_CODE_SHOWN:
            self.stop()
            if self._forgotten:
                raise RuntimeError(forgotten_reason(self.target))
            if time.monotonic() - asked_at > airplay_mirroring.PERMISSION_AFTER:
                raise RuntimeError(refused)             # as long as a person takes to say no
            raise RuntimeError(no_code_reason(self.target, code))

    def complete_pin_pairing(self, pin: str) -> dict:
        clean_pin = (pin or '').strip()
        if not re.match(r'^\d{4,8}$', clean_pin):
            raise ValueError('Enter the pairing code displayed on the TV.')
        if self._raw_sock is None:
            self._raw_sock = socket.create_connection((self.target.host, self.target.port), timeout=5.0)

        # M1: Client Start Request
        m1 = crypto.tlv8_encode([(crypto.TLV_METHOD, b'\x00'), (crypto.TLV_STATE, b'\x01')])
        code, _, body = self._req('POST', '/pair-setup', headers={'Content-Type': 'application/octet-stream'}, body=m1)
        if code != 200:
            raise ValueError(f'{self.target.name} did not take the code. Try again.')
        m2 = crypto.tlv8_decode(body)
        if crypto.TLV_ERROR in m2:
            raise ValueError(f'{self.target.name} did not take the code. Wait a minute, then try again.')

        srp = crypto.HAPSRPClient('Pair-Setup', clean_pin)
        m1_proof = srp.process_challenge(m2[crypto.TLV_SALT], m2[crypto.TLV_PUBLIC_KEY])

        # M3: SRP Verify Request
        m3 = crypto.tlv8_encode([
            (crypto.TLV_STATE, b'\x03'),
            (crypto.TLV_PUBLIC_KEY, srp.public_key),
            (crypto.TLV_PROOF, m1_proof),
        ])
        code, _, body = self._req('POST', '/pair-setup', headers={'Content-Type': 'application/octet-stream'}, body=m3)
        if code != 200:
            raise ValueError(f'That is not the code on {self.target.name}.')
        m4 = crypto.tlv8_decode(body)
        if crypto.TLV_ERROR in m4 or not srp.verify_server(m4.get(crypto.TLV_PROOF, b'')):
            raise ValueError(f'That is not the code on {self.target.name}.')

        # M5: Exchange long-term Ed25519 identity keys encrypted under SRP session key.
        enc_key = crypto.hkdf_sha512(srp.session_key, b'Pair-Setup-Encrypt-Salt', b'Pair-Setup-Encrypt-Info', 32)
        sign_key = crypto.hkdf_sha512(srp.session_key, b'Pair-Setup-Controller-Sign-Salt', b'Pair-Setup-Controller-Sign-Info', 32)
        client_ltsk, client_ltpk = crypto.ed25519_keypair()
        cid_bytes = self._client_id.encode('utf-8')
        info = sign_key + cid_bytes + client_ltpk
        sig = crypto.ed25519_sign(client_ltsk, info)
        sub_m5 = crypto.tlv8_encode([
            (crypto.TLV_IDENTIFIER, cid_bytes),
            (crypto.TLV_PUBLIC_KEY, client_ltpk),
            (crypto.TLV_SIGNATURE, sig),
        ])
        enc_m5 = crypto.chacha20_poly1305_encrypt(enc_key, b'\x00\x00\x00\x00PS-Msg05', sub_m5)
        m5 = crypto.tlv8_encode([(crypto.TLV_STATE, b'\x05'), (crypto.TLV_ENCRYPTED_DATA, enc_m5)])
        code, _, body = self._req('POST', '/pair-setup', headers={'Content-Type': 'application/octet-stream'}, body=m5)
        if code != 200:
            raise ValueError('The TV did not finish pairing. Cast again to get a new code.')
        m6 = crypto.tlv8_decode(body)
        if crypto.TLV_ERROR in m6:
            raise ValueError('The TV did not finish pairing. Cast again to get a new code.')
        dec_m6 = crypto.chacha20_poly1305_decrypt(enc_key, b'\x00\x00\x00\x00PS-Msg06', m6[crypto.TLV_ENCRYPTED_DATA])
        sub_m6 = crypto.tlv8_decode(dec_m6)
        acc_id = sub_m6[crypto.TLV_IDENTIFIER]
        acc_ltpk = sub_m6[crypto.TLV_PUBLIC_KEY]
        acc_sig = sub_m6[crypto.TLV_SIGNATURE]
        acc_sign_key = crypto.hkdf_sha512(srp.session_key, b'Pair-Setup-Accessory-Sign-Salt', b'Pair-Setup-Accessory-Sign-Info', 32)
        if not crypto.ed25519_verify(acc_ltpk, acc_sign_key + acc_id + acc_ltpk, acc_sig):
            raise ValueError('The TV did not finish pairing. Cast again to get a new code.')

        creds = {
            'client_id': self._client_id,
            'client_ltsk': client_ltsk.hex(),
            'client_ltpk': client_ltpk.hex(),
            'accessory_id': acc_id.decode('utf-8', 'replace'),
            'accessory_ltpk': acc_ltpk.hex(),
        }
        self.pairing_creds = creds
        if self.on_save_pairing:
            self.on_save_pairing(creds)
        if airplay_mirroring.is_television(self.features):
            if self._open_player():
                return creds
            self._raw_sock = socket.create_connection((self.target.host, self.target.port), timeout=5.0)
        self._pair_verify(creds)
        self._open_reverse()
        self._activate()
        return creds

    def _pair_setup_transient(self) -> None:
        m1 = crypto.tlv8_encode([
            (crypto.TLV_METHOD, b'\x00'),
            (crypto.TLV_STATE, b'\x01'),
            (crypto.TLV_FLAGS, bytes([crypto.HAP_FLAG_TRANSIENT])),
        ])
        kind = {'Content-Type': 'application/octet-stream', 'X-Apple-HKP': '4'}     # pairing for one session
        code, _, body = self._req('POST', '/pair-setup', headers=kind, body=m1)
        if code != 200:
            raise RuntimeError(f'Transient pair-setup failed (HTTP {code})')
        m2 = crypto.tlv8_decode(body)
        if crypto.TLV_ERROR in m2:
            raise RuntimeError('Transient pair-setup was refused')
        srp = crypto.HAPSRPClient('Pair-Setup', '3939')
        m1_proof = srp.process_challenge(m2[crypto.TLV_SALT], m2[crypto.TLV_PUBLIC_KEY])
        m3 = crypto.tlv8_encode([
            (crypto.TLV_STATE, b'\x03'),
            (crypto.TLV_PUBLIC_KEY, srp.public_key),
            (crypto.TLV_PROOF, m1_proof),
        ])
        code, _, body = self._req('POST', '/pair-setup', headers=kind, body=m3)
        if code != 200:
            raise RuntimeError(f'Transient pair-setup M3 failed (HTTP {code})')
        m4 = crypto.tlv8_decode(body)
        if crypto.TLV_ERROR in m4 or not srp.verify_server(m4.get(crypto.TLV_PROOF, b'')):
            raise RuntimeError('Transient SRP server verification failed')
        self._enc_sock = crypto.HAPEncryptedSocket(self._raw_sock, srp.session_key, is_server=False)

    def _pair_verify(self, creds: dict) -> None:
        client_ltsk = bytes.fromhex(creds['client_ltsk'])
        client_id = str(creds['client_id']).encode('utf-8')
        acc_ltpk = bytes.fromhex(creds['accessory_ltpk'])
        eph_priv, eph_pub = crypto.x25519_keypair()

        m1 = crypto.tlv8_encode([(crypto.TLV_STATE, b'\x01'), (crypto.TLV_PUBLIC_KEY, eph_pub)])
        code, _, body = self._req('POST', '/pair-verify', headers={'Content-Type': 'application/octet-stream'}, body=m1)
        if code != 200:
            raise RuntimeError('pair-verify M1 failed')
        m2 = crypto.tlv8_decode(body)
        acc_eph_pub = m2[crypto.TLV_PUBLIC_KEY]
        shared = crypto.x25519_shared_secret(eph_priv, acc_eph_pub)
        session_key = crypto.hkdf_sha512(shared, b'Pair-Verify-Encrypt-Salt', b'Pair-Verify-Encrypt-Info', 32)
        dec_m2 = crypto.chacha20_poly1305_decrypt(session_key, b'\x00\x00\x00\x00PV-Msg02', m2[crypto.TLV_ENCRYPTED_DATA])
        sub_m2 = crypto.tlv8_decode(dec_m2)
        acc_id = sub_m2[crypto.TLV_IDENTIFIER]
        if not crypto.ed25519_verify(acc_ltpk, acc_eph_pub + acc_id + eph_pub, sub_m2[crypto.TLV_SIGNATURE]):
            raise ValueError('Accessory pair-verify signature mismatch')

        sig = crypto.ed25519_sign(client_ltsk, eph_pub + client_id + acc_eph_pub)
        sub_m3 = crypto.tlv8_encode([(crypto.TLV_IDENTIFIER, client_id), (crypto.TLV_SIGNATURE, sig)])
        enc_m3 = crypto.chacha20_poly1305_encrypt(session_key, b'\x00\x00\x00\x00PV-Msg03', sub_m3)
        m3 = crypto.tlv8_encode([(crypto.TLV_STATE, b'\x03'), (crypto.TLV_ENCRYPTED_DATA, enc_m3)])
        code, _, body = self._req('POST', '/pair-verify', headers={'Content-Type': 'application/octet-stream'}, body=m3)
        if code != 200 or crypto.TLV_ERROR in crypto.tlv8_decode(body):
            raise RuntimeError('pair-verify M3 failed')
        self._enc_sock = crypto.HAPEncryptedSocket(self._raw_sock, shared, is_server=False)

    def _open_reverse(self) -> None:
        try:
            self._rev_sock = socket.create_connection((self.target.host, self.target.port), timeout=2.0)
            req = (
                'POST /reverse HTTP/1.1\r\n'
                'Upgrade: PTTH/1.0\r\n'
                'Connection: Upgrade\r\n'
                f'X-Apple-Purpose: event\r\n'
                f'X-Apple-Session-ID: {self._session_id}\r\n'
                'Content-Length: 0\r\n\r\n'
            ).encode('latin-1')
            self._rev_sock.sendall(req)
        except OSError:
            self._rev_sock = None

    def load_media(self, url: str, content_type: str = 'video/mp4', *,
                   start_seconds: float = 0.0, image_bytes: bytes | None = None, **_) -> None:
        if self._player is not None:
            self._player.play(url, start_seconds)
            return
        if image_bytes is not None:
            code, _, _ = self._req('PUT', '/photo', headers={'Content-Type': content_type}, body=image_bytes)
            if code >= 400:
                raise RuntimeError(f'AirPlay photo failed (HTTP {code})')
            return
        plist_body = plistlib.dumps({
            'Content-Location': url,
            'Start-Position': max(0.0, float(start_seconds)),
        }, fmt=plistlib.FMT_BINARY)
        code, _, _ = self._req(
            'POST', '/play',
            headers={'Content-Type': 'application/x-apple-binary-plist'},
            body=plist_body,
        )
        if code >= 400:
            raise RuntimeError(f'AirPlay play failed (HTTP {code})')

    def play(self) -> None:
        if self._player is not None:
            self._player.set_rate(1.0)
        elif self._active:
            self._req('POST', '/rate?value=1.000000')

    def pause(self) -> None:
        if self._player is not None:
            self._player.set_rate(0.0)
        elif self._active:
            self._req('POST', '/rate?value=0.000000')

    def seek(self, seconds: float) -> None:
        if self._player is not None:
            self._player.seek(seconds)
        elif self._active:
            self._req('POST', f'/scrub?position={max(0.0, float(seconds)):.6f}')

    def poll_position(self) -> float | None:
        if self._player is not None:
            return self._player.position()
        if not self._active:
            return None
        try:
            code, _, body = self._req('GET', '/scrub')
            if code == 200:
                m = re.search(r'position:\s*([0-9.]+)', body.decode('latin-1', 'replace'))
                if m:
                    return float(m.group(1))
        except Exception:
            pass
        return None

    def set_volume(self, level_pct: int, muted: bool | None = None) -> None:
        if not self._active:
            return
        vol_db = decibels(level_pct, muted)
        try:
            if self._player is not None:
                self._player.set_volume(vol_db, bool(muted or level_pct <= 0))
            else:
                self._req('POST', f'/volume?volume={vol_db:.2f}')
        except Exception:
            pass

    def stop(self) -> None:
        self._stop_event.set()
        if self._player is not None:
            self._player.stop()
        elif self._active and not self.gone:
            # A question still waiting for its answer is not waited for.
            if self._io_lock.acquire(timeout=1.0):
                try:
                    self._exchange('POST', '/stop')
                except Exception:
                    pass
                finally:
                    self._io_lock.release()
        self._active = False
        self._hang_up()
        watcher = self._watcher
        if watcher is not None and watcher is not threading.current_thread():
            watcher.join(timeout=0.5)       # one still knocking ends by itself

    def _hang_up(self) -> None:
        if self._raw_sock is not None:
            airplay_mirroring.hang_up(self._raw_sock)       # another thread may be waiting on it
        for attr in ('_enc_sock', '_raw_sock', '_rev_sock'):
            obj = getattr(self, attr, None)
            setattr(self, attr, None)
            if obj is not None:
                try:
                    obj.close()
                except OSError:
                    pass


def plays_sound_alone(target: CastTarget) -> bool:
    """Whether sound without a picture goes to this AirPlay device as to a
    speaker: to speakers, and to Apple's own. A television of another maker may
    take it and play nothing."""
    return target.protocol == 'airplay2' and (not target.supports_video or airplay_mirroring.is_apples(target.features))


class AirPlaySpeaker:
    """What this computer plays, or a file, on an AirPlay speaker: a session of
    airplay_sound.py in a program of its own."""

    def __init__(self, target: CastTarget, *, source: str = '', start_seconds: float = 0.0,
                 identity: dict | None = None, password: str = '', digest: dict | None = None,
                 on_event: Callable[[dict], None] | None = None, on_known: Callable[[dict], None] | None = None,
                 on_waiting: Callable[[], None] | None = None):
        self.target = target
        self.on_event = on_event
        self.on_known = on_known                # what to keep of a password that was right
        self.on_waiting = on_waiting
        self.ended = False
        self.volume: dict = {}                  # what the speaker is set to, once it plays
        self._stopped = False
        self._settled = False
        self._proc = MirroringProcess({
            'host': target.host,
            'port': 0 if target.transport == 'raop' else target.port,
            'classicPort': target.speaker_port or target.port,
            'txt': target.speaker_txt,
            'name': socket.gethostname() or 'LumenStep',
            'identity': identity,
            'password': password,
            'digest': digest,
            'source': source,
            'start': start_seconds,
        }, program='airplay_sound.py', on_event=self._heard)

    def connect(self, timeout: float = 25.0) -> None:
        playing = self._proc.wait_until_playing(timeout)
        self._settled = True
        if playing:
            return
        code, name = self._proc.code, self.target.name
        words = self._proc.error or f'{name} did not start playing. Try again.'
        self.stop()
        if code == 'unavailable':
            raise SoundUnavailableError(f'{name} does not take sound from this computer.')
        if code == 'pairing':
            raise PairingRequiredError(f'Type the 4 digits {name} is showing.')
        if code == 'declined':
            raise airplay_mirroring.NotAccepted(words)
        if code == 'password':
            raise PasswordRequiredError(f'{name} asks for its AirPlay password.')
        if code == 'home':
            raise RuntimeError(f'{name} plays only for people in its home. In the Home app on an iPhone, '
                               'let anyone on the same network play on it, then try again.')
        if code == 'busy':
            raise RuntimeError(f'{name} is playing something else. Stop that, then try again.')
        raise RuntimeError(words.replace('The speaker', name))

    def _heard(self, event: dict) -> None:
        kind = event.get('event')
        if kind == 'waiting':
            if self.on_waiting:
                self.on_waiting()
        elif kind == 'known':
            if self.on_known:
                self.on_known(event)
        elif kind == 'volume':
            self.volume = {'volume': event['volume'], 'muted': event['muted']}
        elif kind == 'media':
            if self.on_event:
                self.on_event(event)
        elif kind in ('ended', 'closed', 'error'):
            self.ended = True
            if self._settled and not self._stopped and self.on_event:
                said = str(event.get('message') or '') if kind == 'error' else ''
                self.on_event({'event': 'closed', 'failed': kind != 'ended',
                               'reason': said.replace('The speaker', self.target.name)})

    def play(self) -> None:
        self._proc.tell('play')

    def pause(self) -> None:
        self._proc.tell('pause')

    def seek(self, seconds: float) -> None:
        self._proc.tell('seek', max(0.0, float(seconds)))

    def set_volume(self, level_pct: int, muted: bool | None = None) -> None:
        self._proc.tell('volume', decibels(level_pct, muted))

    def stop(self) -> None:
        self._stopped = True
        self._proc.stop()


# --- Miracast (MICE TCP 7250 + WifiP2P + WFD RTSP 1.0 M1-M7) ---

def encode_mice_message(command: int, *, friendly_name: str = 'LumenStep',
                        rtsp_port: int = 7236, source_id: bytes | None = None) -> bytes:
    """Encode an [MS-MICE] SOURCE_READY (0x01) or STOP_PROJECTION (0x02) binary frame."""
    tlvs = bytearray()
    if command == MICE_CMD_SOURCE_READY:
        name_bytes = friendly_name.encode('utf-16-le')
        tlvs.extend(struct.pack('>BH', MICE_TLV_FRIENDLY_NAME, len(name_bytes)) + name_bytes)
        port_bytes = struct.pack('>H', int(rtsp_port))
        tlvs.extend(struct.pack('>BH', MICE_TLV_RTSP_PORT, len(port_bytes)) + port_bytes)
    sid = source_id if (source_id and len(source_id) == 16) else uuid.uuid4().bytes
    tlvs.extend(struct.pack('>BH', MICE_TLV_SOURCE_ID, len(sid)) + sid)
    total_size = 4 + len(tlvs)
    return struct.pack('>HBB', total_size, 0x01, command) + bytes(tlvs)


def decode_mice_message(frame: bytes) -> dict:
    if len(frame) < 4:
        raise ValueError('Truncated MICE frame')
    size, version, command = struct.unpack('>HBB', frame[:4])
    if size > len(frame):
        raise ValueError('Incomplete MICE frame')
    result: dict = {'size': size, 'version': version, 'command': command}
    pos = 4
    while pos + 3 <= size:
        tlv_type, tlv_len = struct.unpack('>BH', frame[pos:pos + 3])
        pos += 3
        val = frame[pos:pos + tlv_len]
        pos += tlv_len
        if tlv_type == MICE_TLV_FRIENDLY_NAME:
            result['friendly_name'] = val.decode('utf-16-le', 'replace')
        elif tlv_type == MICE_TLV_RTSP_PORT and len(val) == 2:
            result['rtsp_port'] = struct.unpack('>H', val)[0]
        elif tlv_type == MICE_TLV_SOURCE_ID:
            result['source_id'] = val
    return result


def choose_wfd_video_format(sink_caps: str, quality: str) -> tuple[int, int, int, tuple[int, int, int, int]]:
    """From a sink's wfd_video_formats, the largest format it lists that is no
    more than `quality` asks for: the H.264 profile bit, level bit and CEA bit to
    name in M4, and the stream to send (width, height, frames and bits a second).

    The sink lists one codec per profile, each with its highest level and the
    formats it shows. Constrained High is preferred where the sink has it.
    """
    want_w, want_h, want_fps, _ = QUALITY_PRESETS[quality]
    codecs: list[tuple[int, int, int]] = []
    match = re.search(r'wfd_video_formats:\s*(\S[^\r\n]*)', sink_caps)
    for index, entry in enumerate(match.group(1).split(',') if match else []):
        fields = entry.split()[2 if index == 0 else 0:]     # the first follows 'native' and 'preferred'
        try:
            codecs.append((int(fields[0], 16), int(fields[1], 16), int(fields[2], 16)))
        except (IndexError, ValueError):
            continue
    codecs.sort(key=lambda codec: not codec[0] & WFD_PROFILE_HIGH)
    for cea_bit, (width, height, fps), level_bit in WFD_CEA_FORMATS:
        if height > want_h or fps > want_fps:
            continue
        for profiles, level, cea in codecs:
            if cea & cea_bit and level >= level_bit:
                profile = WFD_PROFILE_HIGH if profiles & WFD_PROFILE_HIGH else WFD_PROFILE_BASELINE
                bitrate = QUALITY_PRESETS[f'{height}p{fps}'][3]
                return profile, level_bit, cea_bit, (width, height, fps, bitrate)
    cea_bit, (width, height, fps), level_bit = WFD_CEA_FORMATS[-1]
    return WFD_PROFILE_BASELINE, level_bit, cea_bit, (width, height, fps, QUALITY_PRESETS['720p30'][3])


class MiracastSession:
    """Miracast WFD Source supporting MS-MICE over LAN (TCP 7250) and NetworkManager WifiP2P."""

    def __init__(
        self,
        target: CastTarget,
        *,
        quality: str = '1080p30',
        source_mode: str = 'screen',
        output_name: str = '',
        region: tuple[int, int, int, int] | None = None,
        include_audio: bool = True,
        test_pattern: bool = False,
        on_event: Callable[[dict], None] | None = None,
    ):
        self.target = target
        self.quality = quality if quality in QUALITY_PRESETS else '1080p30'
        self.source_mode = source_mode
        self.output_name = output_name
        self.region = region
        self.include_audio = include_audio
        self.test_pattern = test_pattern
        self.on_event = on_event
        self.source_guid = uuid.uuid4().bytes
        self._rtsp_server: socket.socket | None = None
        self._rtsp_conn: socket.socket | None = None
        self._rtsp_buf = bytearray()
        self._mice_sock: socket.socket | None = None
        self._rtsp_port = 0
        self._sink_rtp_port = 1028
        self._sink_ip = target.host
        self._local_ip = '127.0.0.1'
        self._cseq = 0
        self._pipeline: ScreenCastPipeline | None = None
        self._thread: threading.Thread | None = None
        self._stop_event = threading.Event()
        self._playing = threading.Event()
        self._p2p_active_path = ''
        self._p2p_conn_path = ''
        self._link: ipaddress.IPv4Interface | None = None       # ours on a Wi-Fi Direct link
        self.gone = False
        self.lost = ''

    def _next_cseq(self) -> int:
        self._cseq += 1
        return self._cseq

    def _start_p2p_if_needed(self) -> None:
        if self.target.transport != 'wifi-p2p':
            return
        from gi.repository import Gio, GLib
        bus = _nm_bus()
        if bus is None:
            raise RuntimeError("This computer can't connect straight to that screen right now. Restart the computer and try again.")
        svc = _nm_service()
        settings = {
            'connection': {
                'id': GLib.Variant('s', f'LumenCast-{self.target.name[:24]}'),
                'type': GLib.Variant('s', 'wifi-p2p'),
                'autoconnect': GLib.Variant('b', False),
            },
            'wifi-p2p': {
                'peer': GLib.Variant('s', self.target.hw_address),
                'wfd-ies': GLib.Variant('ay', WFD_SOURCE_IE),
            },
        }
        res = bus.call_sync(
            svc, '/org/freedesktop/NetworkManager',
            'org.freedesktop.NetworkManager', 'AddAndActivateConnection2',
            GLib.Variant('(a{sa{sv}}ooa{sv})', (
                settings, self.target.p2p_device_path, self.target.p2p_peer_path or '/',
                {'persist': GLib.Variant('s', 'volatile')},
            )),
            GLib.VariantType('(ooa{sv})'), Gio.DBusCallFlags.NONE, 10000, None,
        )
        conn_path, active_path, _ = res.unpack()
        self._p2p_conn_path = conn_path
        self._p2p_active_path = active_path
        self._link = self._wait_for_link(bus, svc)

    def _wait_for_link(self, bus, svc: str) -> ipaddress.IPv4Interface:
        """This computer's address on the direct link, once the screen has joined.
        It may ask the person at it first."""
        from gi.repository import Gio, GLib

        def read(path: str, interface: str, name: str):
            return bus.call_sync(
                svc, path, 'org.freedesktop.DBus.Properties', 'Get',
                GLib.Variant('(ss)', (f'org.freedesktop.NetworkManager.{interface}', name)),
                GLib.VariantType('(v)'), Gio.DBusCallFlags.NONE, 1500, None,
            ).unpack()[0]

        deadline = time.monotonic() + WIFI_DIRECT_SECONDS
        while time.monotonic() < deadline:
            try:
                state = read(self._p2p_active_path, 'Connection.Active', 'State')
                if state == 2:                  # activated
                    config = read(self.target.p2p_device_path, 'Device', 'Ip4Config')
                    for entry in read(config, 'IP4Config', 'AddressData'):
                        return ipaddress.ip_interface(f"{entry['address']}/{entry['prefix']}")
                elif state > 2:
                    break
            except (GLib.Error, KeyError, ValueError):
                pass                            # not there yet, or no longer
            if self._stop_event.wait(0.2):
                raise ConnectionError('The cast was stopped')
        raise RuntimeError(f'{self.target.name} did not connect. Turn on screen mirroring there, then try again.')

    def _teardown_p2p(self) -> None:
        if not self._p2p_active_path and not self._p2p_conn_path:
            return
        try:
            from gi.repository import Gio, GLib
            bus = _nm_bus()
            if bus is not None:
                svc = _nm_service()
                if self._p2p_active_path:
                    bus.call_sync(
                        svc, '/org/freedesktop/NetworkManager',
                        'org.freedesktop.NetworkManager', 'DeactivateConnection',
                        GLib.Variant('(o)', (self._p2p_active_path,)),
                        None, Gio.DBusCallFlags.NONE, 2000, None,
                    )
                if self._p2p_conn_path:
                    bus.call_sync(
                        svc, self._p2p_conn_path,
                        'org.freedesktop.NetworkManager.Settings.Connection', 'Delete',
                        None, None, Gio.DBusCallFlags.NONE, 2000, None,
                    )
        except Exception:
            pass
        self._p2p_active_path = ''
        self._p2p_conn_path = ''

    def connect(self, timeout: float = 8.0) -> None:
        if self._stop_event.is_set():
            raise ConnectionError('The cast was stopped')
        if self.target.transport == 'wifi-p2p':
            self._start_p2p_if_needed()
        # Over Wi-Fi Direct the screen is offered on that link alone, not to the network.
        self._local_ip = str(self._link.ip) if self._link is not None else route_local_ip(self._sink_ip)

        srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        try:
            srv.bind((self._local_ip, 7236))
        except OSError:
            srv.bind((self._local_ip, 0))
        srv.listen(1)
        srv.settimeout(timeout)
        self._rtsp_server = srv
        self._rtsp_port = srv.getsockname()[1]

        self._thread = threading.Thread(target=self._run_rtsp_server, daemon=True, name='miracast-rtsp')
        self._thread.start()

        if self.target.transport == 'mice':
            hostname = socket.gethostname() or 'LumenStep'
            self._mice_sock = socket.create_connection((self.target.host, self.target.port), timeout=timeout)
            self._mice_sock.sendall(encode_mice_message(
                MICE_CMD_SOURCE_READY,
                friendly_name=hostname,
                rtsp_port=self._rtsp_port,
                source_id=self.source_guid,
            ))

        if not self._playing.wait(timeout=timeout) or self._pipeline is None:
            self.stop()
            raise TimeoutError(f'{self.target.name} did not start showing the screen. '
                               'Turn on screen mirroring there, then try again.')

    def _read_rtsp_msg(self, sock: socket.socket) -> tuple[str, dict[str, str], str]:
        buf = self._rtsp_buf
        deadline = time.monotonic() + HTTP_SECONDS

        def more(limit: int) -> bytes:
            if time.monotonic() > deadline:
                raise TimeoutError('The message took too long')
            return sock.recv(limit)

        while b'\r\n\r\n' not in buf:
            chunk = more(4096)
            if not chunk:
                raise EOFError('RTSP closed')
            buf.extend(chunk)
            if len(buf) > crypto.MAX_HEAD:
                raise ValueError('The message is too long')
        sep = buf.index(b'\r\n\r\n')
        lines = bytes(buf[:sep]).decode('latin-1').split('\r\n')
        hdrs: dict[str, str] = {}
        for ln in lines[1:]:
            if ':' in ln:
                k, v = ln.split(':', 1)
                hdrs[k.strip().lower()] = v.strip()
        end = sep + 4 + crypto.body_length(hdrs)
        while len(buf) < end:
            chunk = more(min(4096, end - len(buf)))
            if not chunk:
                raise EOFError('RTSP closed mid-body')
            buf.extend(chunk)
        body = bytes(buf[sep + 4:end]).decode('utf-8', 'replace')
        del buf[:end]
        return lines[0], hdrs, body

    def _send_rtsp(self, sock: socket.socket, start: str, headers: dict[str, str], body: str = '') -> None:
        raw_body = body.encode('utf-8')
        hdrs = dict(headers)
        if raw_body:
            hdrs['Content-Length'] = str(len(raw_body))
        lines = [start] + [f'{k}: {v}' for k, v in hdrs.items()]
        sock.sendall(('\r\n'.join(lines) + '\r\n\r\n').encode('latin-1') + raw_body)

    def _run_rtsp_server(self) -> None:
        srv = self._rtsp_server
        if srv is None:
            return
        self._rtsp_buf.clear()
        try:
            while True:
                conn, peer = srv.accept()
                # The screen goes to whoever connects, so only the chosen one may. Over
                # Wi-Fi Direct the link itself has no one else on it.
                if self._link is not None:
                    chosen = ipaddress.ip_address(peer[0]) in self._link.network
                else:
                    chosen = peer[0] == socket.gethostbyname(self.target.host)
                if chosen:
                    break
                conn.close()
            self._rtsp_conn = conn
            self._sink_ip = peer[0]
            conn.settimeout(5.0)

            # M1: Source -> Sink OPTIONS
            self._send_rtsp(conn, 'OPTIONS * RTSP/1.0', {
                'CSeq': str(self._next_cseq()),
                'Require': 'org.wfa.wfd1.0',
            })
            self._read_rtsp_msg(conn)

            # M2: Sink -> Source OPTIONS
            start, hdrs, _ = self._read_rtsp_msg(conn)
            self._send_rtsp(conn, 'RTSP/1.0 200 OK', {
                'CSeq': hdrs.get('cseq', '1'),
                'Public': 'org.wfa.wfd1.0, GET_PARAMETER, SET_PARAMETER',
            })

            # M3: Source -> Sink GET_PARAMETER
            m3_body = 'wfd_video_formats\r\nwfd_audio_codecs\r\nwfd_client_rtp_ports\r\n'
            self._send_rtsp(conn, 'GET_PARAMETER rtsp://localhost/wfd1.0 RTSP/1.0', {
                'CSeq': str(self._next_cseq()),
                'Content-Type': 'text/parameters',
            }, m3_body)
            _, _, sink_caps = self._read_rtsp_msg(conn)
            m_port = re.search(r'RTP/AVP/UDP;unicast\s+(\d+)', sink_caps)
            if m_port:
                port = int(m_port.group(1))
                if not 0 < port < 65536:
                    raise ValueError('No such port')
                self._sink_rtp_port = port
            profile, level, cea, video = choose_wfd_video_format(sink_caps, self.quality)
            # The sound goes as AAC (two channels, 48 kHz). A sink that takes only
            # LPCM gets the picture without sound.
            aac = re.search(r'wfd_audio_codecs:[^\r\n]*\bAAC\s+([0-9a-fA-F]{8})', sink_caps)
            has_aac = bool(aac and int(aac.group(1), 16) & 1)

            # M4: Source -> Sink SET_PARAMETER
            m4_body = (
                f'wfd_video_formats: 00 00 {profile:02x} {level:02x} {cea:08x} 00000000 00000000 '
                '00 0000 0000 00 none none\r\n'
                + ('wfd_audio_codecs: AAC 00000001 00\r\n' if has_aac else '') +
                f'wfd_presentation_URL: rtsp://{self._local_ip}/wfd1.0/streamid=0 none\r\n'
                f'wfd_client_rtp_ports: RTP/AVP/UDP;unicast {self._sink_rtp_port} 0 mode=play\r\n'
            )
            self._send_rtsp(conn, 'SET_PARAMETER rtsp://localhost/wfd1.0 RTSP/1.0', {
                'CSeq': str(self._next_cseq()),
                'Content-Type': 'text/parameters',
            }, m4_body)
            self._read_rtsp_msg(conn)

            # M5: Source -> Sink trigger SETUP
            self._send_rtsp(conn, 'SET_PARAMETER rtsp://localhost/wfd1.0 RTSP/1.0', {
                'CSeq': str(self._next_cseq()),
                'Content-Type': 'text/parameters',
            }, 'wfd_trigger_method: SETUP\r\n')
            self._read_rtsp_msg(conn)

            # M6: Sink -> Source SETUP
            _, hdrs, _ = self._read_rtsp_msg(conn)
            self._send_rtsp(conn, 'RTSP/1.0 200 OK', {
                'CSeq': hdrs.get('cseq', '2'),
                'Session': '12345678;timeout=30',
                'Transport': f'RTP/AVP/UDP;unicast;client_port={self._sink_rtp_port}-{self._sink_rtp_port + 1}',
            })

            # M7: Sink -> Source PLAY
            _, hdrs, _ = self._read_rtsp_msg(conn)
            self._send_rtsp(conn, 'RTSP/1.0 200 OK', {
                'CSeq': hdrs.get('cseq', '3'),
                'Session': '12345678',
            })

            rtp_url = f'rtp://{self._sink_ip}:{self._sink_rtp_port}?pkt_size=1316'
            self._pipeline = ScreenCastPipeline(
                source_mode=self.source_mode,
                output_name=self.output_name,
                region=self.region,
                video=video,
                baseline=profile == WFD_PROFILE_BASELINE,
                include_audio=self.include_audio,
                audio_track=has_aac,
                target_format='rtp_mpegts',
                rtp_url=rtp_url,
                test_pattern=self.test_pattern,
            )
            self._pipeline.start(stdout_pipe=False)
            self._playing.set()

            # M16 keepalive loop
            while not self._stop_event.wait(15.0):
                try:
                    self._send_rtsp(conn, 'GET_PARAMETER rtsp://localhost/wfd1.0 RTSP/1.0', {
                        'CSeq': str(self._next_cseq()),
                        'Session': '12345678',
                    })
                    self._read_rtsp_msg(conn)
                except TimeoutError:
                    self.lost = _stopped_answering(self.target)
                    break
        except (EOFError, OSError, ValueError):
            pass
        finally:
            self._playing.set()                 # nobody waits for a picture that cannot come
            if not self._stop_event.is_set():
                self.gone = True
                if self.on_event:
                    self.on_event({'event': 'closed'})

    def stop(self) -> None:
        if self._stop_event.is_set():
            return
        self._stop_event.set()
        if self._rtsp_conn is not None:
            try:
                self._send_rtsp(self._rtsp_conn, 'SET_PARAMETER rtsp://localhost/wfd1.0 RTSP/1.0', {
                    'CSeq': str(self._next_cseq()),
                    'Content-Type': 'text/parameters',
                }, 'wfd_trigger_method: TEARDOWN\r\n')
            except OSError:
                pass
            try:
                self._rtsp_conn.shutdown(socket.SHUT_RDWR)    # wakes the thread's read
            except OSError:
                pass
            try:
                self._rtsp_conn.close()
            except OSError:
                pass
            self._rtsp_conn = None
        if self._mice_sock is not None:
            try:
                self._mice_sock.sendall(encode_mice_message(MICE_CMD_STOP_PROJECTION, source_id=self.source_guid))
            except OSError:
                pass
            try:
                self._mice_sock.close()
            except OSError:
                pass
            self._mice_sock = None
        if self._rtsp_server is not None:
            try:
                self._rtsp_server.shutdown(socket.SHUT_RDWR)  # wakes a waiting accept
            except OSError:
                pass
            try:
                self._rtsp_server.close()
            except OSError:
                pass
            self._rtsp_server = None
        if self._thread is not None and self._thread is not threading.current_thread():
            self._thread.join(timeout=2.0)
        if self._pipeline is not None:      # after the thread, which may have been starting it
            self._pipeline.stop()
            self._pipeline = None
        self._teardown_p2p()
