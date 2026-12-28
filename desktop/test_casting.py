# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit, Settings UI, and headless Wayland shell tests for Wireless Casting."""
from __future__ import annotations

import hashlib
import ipaddress
import json
import os
from pathlib import Path
from types import SimpleNamespace
import plistlib
import re
import secrets
import socket
import ssl
import struct
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest.mock import MagicMock, patch
from urllib.error import HTTPError
from urllib.request import Request, urlopen

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate(integration=__name__ == '__main__' and sys.argv[1:2] not in ([], ['unit']))

import gi
gi.require_version('Gdk', '3.0')
gi.require_version('Gio', '2.0')
gi.require_version('Gtk', '3.0')
from gi.repository import Gio, GLib, Gtk

import activities
import cast_streaming
import casting
import casting_crypto as crypto
import casting_media
import casting_protocols as proto
import privacy
import test_airplay_mirroring as airplay_receiver
from test_cast_streaming import CAPTURE_PROGRAM, StandInReceiver, read_frame


# ---------------------------------------------------------------------------
# In-process Self-Signed TLS Cert Helper (uses openssl CLI inside container)
# ---------------------------------------------------------------------------

def _make_self_signed_cert(tmp_dir: Path, name: str = 'tv', *, expired: bool = False) -> tuple[Path, Path]:
    cert = tmp_dir / f'{name}.pem'
    key = tmp_dir / f'{name}.key'
    days = ['-not_before', '20150101000000Z', '-not_after', '20250309000000Z'] if expired else ['-days', '2']
    subprocess.run([
        'openssl', 'req', '-x509', '-newkey', 'rsa:2048', '-nodes',
        '-keyout', str(key), '-out', str(cert),
        *days, '-subj', '/CN=sony-bravia-mock.local',
    ], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    return cert, key


class CastDevice:
    """The certificate a Google Cast device was made with, and its key."""

    def __init__(self, tmp_dir: Path, name: str, *, expired: bool = False):
        pem, self.key = _make_self_signed_cert(tmp_dir, name, expired=expired)
        self.der = ssl.PEM_cert_to_DER_cert(pem.read_text())

    def reply(self, nonce: bytes, tls_cert: bytes) -> bytes:
        """Its answer to a challenge on a connection made with `tls_cert`."""
        signature = subprocess.run(['openssl', 'dgst', '-sha256', '-sign', str(self.key)],
                                   input=nonce + tls_cert, capture_output=True, check=True).stdout
        def field(number, raw):
            return bytes([number << 3 | 2]) + proto._pb_varint(len(raw)) + raw
        return field(2, field(1, signature) + field(2, self.der) + field(5, nonce) + b'\x30\x01')


# ---------------------------------------------------------------------------
# Mock Sony BRAVIA Google TV (Cast v2 TLS + mDNS loopback responder)
# ---------------------------------------------------------------------------

class MockGoogleTVServer:
    """`mirroring=False` is a receiver without the mirroring app. `h264=False`
    has the app but refuses the offer."""

    def __init__(self, tmp_dir: Path, *, mdns_port: int | None = None,
                 mirroring: bool = True, h264: bool = True, auth=None):
        # `auth(nonce, tls_cert)` answers a device's challenge. Without it, there is no answer.
        self.auth = auth
        self.mirroring = mirroring
        self.h264 = h264
        self.app_id = ''
        self.conns: list[ssl.SSLSocket] = []
        self.offer: dict = {}
        self.receiver: StandInReceiver | None = None
        cert, key = _make_self_signed_cert(tmp_dir, f'tls-{secrets.token_hex(4)}')
        self.tls_cert = ssl.PEM_cert_to_DER_cert(cert.read_text())
        self.ssl_ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        self.ssl_ctx.load_cert_chain(str(cert), str(key))
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self.sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.sock.bind(('127.0.0.1', 0))
        self.sock.listen(4)
        self.sock.settimeout(0.3)
        self.port = self.sock.getsockname()[1]
        self._stop = threading.Event()
        self.received_messages: list[dict] = []
        self.fetched_bytes = b''
        self.fetched_status = 0
        self.fetched_headers: dict[str, str] = {}
        self.live_prefix = b''
        self.thread = threading.Thread(target=self._serve, daemon=True, name='mock-gtv')
        self.thread.start()

        self.mdns_sock: socket.socket | None = None
        self.mdns_thread: threading.Thread | None = None
        if mdns_port is not None:
            ms = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
            ms.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            ms.bind(('127.0.0.1', mdns_port))
            ms.settimeout(0.2)
            self.mdns_sock = ms
            self.mdns_thread = threading.Thread(target=self._serve_mdns, daemon=True, name='mock-mdns')
            self.mdns_thread.start()

    def _serve_mdns(self) -> None:
        resp = proto.encode_dns_service_response(
            '_googlecast._tcp.local.',
            'BRAVIA-4K-UR3-abcd',
            'bravia.local.',
            '127.0.0.1',
            self.port,
            {'id': 'sony-bravia-1', 'fn': 'Sony BRAVIA Google TV', 'md': 'BRAVIA 4K UR3', 'ca': '5'},
        )
        while not self._stop.is_set() and self.mdns_sock is not None:
            try:
                _pkt, addr = self.mdns_sock.recvfrom(4096)
                self.mdns_sock.sendto(resp, addr)
            except socket.timeout:
                continue
            except OSError:
                break

    def _serve(self) -> None:
        while not self._stop.is_set():
            try:
                raw, _ = self.sock.accept()
            except socket.timeout:
                continue
            except OSError:
                break
            try:
                tls = self.ssl_ctx.wrap_socket(raw, server_side=True)
            except OSError:
                raw.close()
                continue
            threading.Thread(target=self._handle_conn, args=(tls,), daemon=True).start()

    def _send(self, conn: ssl.SSLSocket, src: str, dst: str, ns: str, payload: dict) -> None:
        conn.sendall(proto.encode_cast_message(src, dst, ns, payload))

    def _status(self, **extra) -> dict:
        names = {proto.DEFAULT_MEDIA_RECEIVER_ID: 'Default Media Receiver',
                 cast_streaming.MIRRORING_APP_ID: 'Chrome Mirroring'}
        apps = [{
            'appId': self.app_id,
            'displayName': names.get(self.app_id, 'Another App'),
            'sessionId': f'sess-{self.app_id}',
            'transportId': 'transport-gtv-1',
        }] if self.app_id else []
        return {'type': 'RECEIVER_STATUS', **extra,
                'status': {'applications': apps, 'volume': {'level': 0.5, 'muted': False}}}

    def take_over(self) -> None:
        """Someone starts another app with the TV's own remote."""
        self.app_id = 'YouTube'
        for conn in list(self.conns):
            try:
                self._send(conn, 'receiver-0', '*', proto.NS_RECEIVER, self._status())
            except OSError:
                pass

    def _answer(self, offer: dict) -> dict:
        self.offer = offer
        if not self.h264:
            return {'type': 'ANSWER', 'seqNum': offer.get('seqNum'), 'result': 'error',
                    'error': {'code': 1, 'description': 'no codec in common'}}
        supported = offer['offer']['supportedStreams']
        streams = [cast_streaming.StreamOffer(
            kind=o['type'].split('_')[0], index=o['index'], ssrc=o['ssrc'],
            aes_key=bytes.fromhex(o['aesKey']), aes_iv_mask=bytes.fromhex(o['aesIvMask']),
            target_delay_ms=o['targetDelay'], receiver_ssrc=o['ssrc'] + 1,
        ) for o in supported]
        if self.receiver is not None:
            self.receiver.close()
        self.receiver = StandInReceiver(streams)
        return {'type': 'ANSWER', 'seqNum': offer.get('seqNum'), 'result': 'ok', 'answer': {
            'castMode': 'mirroring', 'udpPort': self.receiver.port,
            'sendIndexes': [s.index for s in streams], 'ssrcs': [s.receiver_ssrc for s in streams],
        }}

    def _handle_conn(self, conn: ssl.SSLSocket) -> None:
        self.conns.append(conn)
        try:
            conn.settimeout(10.0)
            # Immediately send a PING so we verify sender replies PONG bidirectionally.
            self._send(conn, 'receiver-0', 'sender-lumenstep', proto.NS_HEARTBEAT, {'type': 'PING'})
            while not self._stop.is_set():
                try:
                    msg = proto.read_cast_frame(conn)
                except socket.timeout:
                    continue
                if msg['namespace'] == proto.NS_DEVICE_AUTH:
                    self.received_messages.append({'ns': msg['namespace'], 'payload': {'type': 'CHALLENGE'}})
                    if self.auth is not None:
                        challenge = proto._pb_fields(proto._pb_bytes(proto._pb_fields(msg['payload_binary']), 1))
                        reply = self.auth(proto._pb_bytes(challenge, 2), self.tls_cert)
                        conn.sendall(proto.encode_cast_message('receiver-0', msg['source_id'],
                                                               proto.NS_DEVICE_AUTH, reply))
                    continue
                payload = json.loads(msg['payload_utf8']) if msg['payload_utf8'] else {}
                self.received_messages.append({'ns': msg['namespace'], 'dest': msg['destination_id'], 'payload': payload})
                ns = msg['namespace']
                mtype = payload.get('type')
                if ns == proto.NS_HEARTBEAT and mtype == 'PING':
                    self._send(conn, 'receiver-0', msg['source_id'], proto.NS_HEARTBEAT, {'type': 'PONG'})
                elif ns == proto.NS_RECEIVER and mtype == 'LAUNCH':
                    if payload.get('appId') == cast_streaming.MIRRORING_APP_ID and not self.mirroring:
                        self._send(conn, 'receiver-0', msg['source_id'], proto.NS_RECEIVER, {
                            'type': 'LAUNCH_ERROR', 'requestId': payload.get('requestId', 1),
                            'reason': 'NOT_FOUND',
                        })
                        continue
                    self.app_id = payload.get('appId')
                    self._send(conn, 'receiver-0', msg['source_id'], proto.NS_RECEIVER,
                               self._status(requestId=payload.get('requestId', 1)))
                elif ns == proto.NS_RECEIVER and mtype == 'STOP':
                    self.app_id = ''
                elif ns == cast_streaming.NS_WEBRTC and mtype == 'OFFER':
                    self._send(conn, 'transport-gtv-1', msg['source_id'], cast_streaming.NS_WEBRTC,
                               self._answer(payload))
                elif ns == proto.NS_MEDIA and mtype == 'LOAD':
                    media = payload.get('media') or {}
                    url = media.get('contentId') or ''
                    is_live = (media.get('streamType') == 'LIVE')
                    if url.startswith('http://127.0.0.1:'):
                        if is_live:
                            threading.Thread(
                                target=self._fetch_url, args=(url,), kwargs={'is_live': True}, daemon=True
                            ).start()
                        else:
                            self._fetch_url(url, is_live=False)
                    self._send(conn, 'transport-gtv-1', msg['source_id'], proto.NS_MEDIA, {
                        'type': 'MEDIA_STATUS',
                        'requestId': payload.get('requestId', 2),
                        'status': [{
                            'mediaSessionId': 42,
                            'playerState': 'PLAYING',
                            'currentTime': float(payload.get('currentTime') or 0.0),
                        }],
                    })
                elif ns == proto.NS_MEDIA and mtype in ('PLAY', 'PAUSE', 'SEEK'):
                    st = 'PAUSED' if mtype == 'PAUSE' else 'PLAYING'
                    self._send(conn, 'transport-gtv-1', msg['source_id'], proto.NS_MEDIA, {
                        'type': 'MEDIA_STATUS',
                        'requestId': payload.get('requestId', 3),
                        'status': [{
                            'mediaSessionId': 42,
                            'playerState': st,
                            'currentTime': float(payload.get('currentTime') or 12.5),
                        }],
                    })
                elif ns == proto.NS_RECEIVER and mtype == 'SET_VOLUME':
                    status = self._status()
                    status['status']['volume'] = payload.get('volume') or {}
                    self._send(conn, 'receiver-0', msg['source_id'], proto.NS_RECEIVER, status)
        except (EOFError, OSError, ValueError):
            pass
        finally:
            self.conns.remove(conn)
            try:
                conn.close()
            except OSError:
                pass

    def _fetch_url(self, url: str, *, is_live: bool) -> None:
        try:
            headers = {} if is_live else {'Range': 'bytes=0-15'}
            req = Request(url, headers=headers)
            with urlopen(req, timeout=4.0) as resp:
                self.fetched_status = resp.status
                self.fetched_headers = {k.lower(): v for k, v in resp.headers.items()}
                if is_live:
                    self.live_prefix = resp.read(2048)
                else:
                    self.fetched_bytes = resp.read(64)
        except Exception:
            pass

    def stop(self) -> None:
        self._stop.set()
        if self.receiver is not None:
            self.receiver.close()
        try:
            self.sock.close()
        except OSError:
            pass
        if self.mdns_sock is not None:
            try:
                self.mdns_sock.close()
            except OSError:
                pass


# ---------------------------------------------------------------------------
# Mock Apple TV (AirPlay 2 / HAP TLV8 + SRP-6a + ChaCha20-Poly1305)
# ---------------------------------------------------------------------------

class MockAppleTVServer:
    def __init__(self, *, require_pin: bool = False, pin: str = '4829', code_status: int = 200):
        self.require_pin = require_pin
        self.code_status = code_status          # what it answers when asked to show its code
        self.pin = pin
        self.acc_ltsk, self.acc_ltpk = crypto.ed25519_keypair()
        self.acc_id = b'AA:BB:CC:DD:EE:01'
        self.paired_clients: dict[bytes, bytes] = {}
        self.requests: list[tuple[str, str, bytes]] = []
        self.fetched_hls = b''
        self.fetched_ts = b''
        self.pin_started = False
        self.scrub = ''                         # 'silent', 'hangup' or 'refuse' from now on
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self.sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.sock.bind(('127.0.0.1', 0))
        self.sock.listen(4)
        self.sock.settimeout(0.3)
        self.port = self.sock.getsockname()[1]
        self._stop = threading.Event()
        self.thread = threading.Thread(target=self._serve, daemon=True, name='mock-atv')
        self.thread.start()

    def _serve(self) -> None:
        while not self._stop.is_set():
            try:
                conn, _ = self.sock.accept()
            except socket.timeout:
                continue
            except OSError:
                break
            threading.Thread(target=self._handle, args=(conn,), daemon=True).start()

    def _send_http(self, sock, code: int, reason: str, body: bytes = b'',
                   ctype: str = 'application/octet-stream') -> None:
        hdr = (
            f'HTTP/1.1 {code} {reason}\r\n'
            f'Content-Type: {ctype}\r\n'
            f'Content-Length: {len(body)}\r\n\r\n'
        ).encode('latin-1')
        sock.sendall(hdr + body)

    def _read_plain(self, conn: socket.socket) -> tuple[str, dict[str, str], bytes]:
        buf = bytearray()
        while b'\r\n\r\n' not in buf:
            chunk = conn.recv(4096)
            if not chunk:
                raise EOFError()
            buf.extend(chunk)
        sep = buf.index(b'\r\n\r\n')
        lines = bytes(buf[:sep]).decode('latin-1').split('\r\n')
        hdrs = {}
        for ln in lines[1:]:
            if ':' in ln:
                k, v = ln.split(':', 1)
                hdrs[k.strip().lower()] = v.strip()
        rest = bytes(buf[sep + 4:])
        clen = int(hdrs.get('content-length', '0') or '0')
        while len(rest) < clen:
            chunk = conn.recv(min(65536, clen - len(rest)))
            if not chunk:
                break
            rest += chunk
        return lines[0], hdrs, rest[:clen]

    def _handle(self, conn: socket.socket) -> None:
        enc_sock: crypto.HAPEncryptedSocket | None = None
        srp: crypto.HAPSRPServer | None = None
        is_transient = False
        pv_key = b''
        pv_shared = b''
        acc_eph_priv = b''
        acc_eph_pub = b''
        client_eph_pub = b''
        try:
            conn.settimeout(3.0)
            while not self._stop.is_set():
                try:
                    if enc_sock is not None:
                        start, hdrs, body = enc_sock.read_http_message()
                        out_sock = enc_sock
                    else:
                        start, hdrs, body = self._read_plain(conn)
                        out_sock = conn
                except socket.timeout:
                    continue
                parts = start.split()
                if len(parts) < 2:
                    break
                method, path = parts[0], parts[1]
                self.requests.append((method, path, body))

                if method == 'GET' and path == '/info':
                    info = {
                        'deviceid': 'AA:BB:CC:DD:EE:01',
                        'name': 'Living Room Apple TV',
                        'model': 'AppleTV14,1',
                        'features': 0x3C177FDE4A7FDFD5,     # an Apple TV 4K's
                        'statusFlags': 0x08 if self.require_pin else 0x00,
                    }
                    self._send_http(out_sock, 200, 'OK',
                                    plistlib.dumps(info, fmt=plistlib.FMT_BINARY),
                                    'application/x-apple-binary-plist')
                elif method == 'SETUP':
                    self._send_http(out_sock, 501, 'Not Implemented')       # it does not take a mirrored screen
                elif method == 'POST' and path == '/reverse':
                    conn.sendall(b'HTTP/1.1 101 Switching Protocols\r\nUpgrade: PTTH/1.0\r\nConnection: Upgrade\r\n\r\n')
                    return
                elif method == 'POST' and path == '/pair-pin-start':
                    self.pin_started = self.code_status == 200
                    self._send_http(out_sock, self.code_status, 'OK' if self.pin_started else 'Refused')
                elif method == 'POST' and path == '/pair-setup':
                    tlv = crypto.tlv8_decode(body)
                    st = tlv.get(crypto.TLV_STATE, b'')
                    if st == b'\x01':
                        flags = tlv.get(crypto.TLV_FLAGS, b'\x00')[0]
                        is_transient = bool(flags & crypto.HAP_FLAG_TRANSIENT)
                        if is_transient and self.require_pin:
                            self._send_http(out_sock, 470, 'Connection Authorization Required',
                                            crypto.tlv8_encode([(crypto.TLV_STATE, b'\x02'), (crypto.TLV_ERROR, b'\x02')]))
                            continue
                        pin = '3939' if is_transient else self.pin
                        srp = crypto.HAPSRPServer('Pair-Setup', pin)
                        resp = crypto.tlv8_encode([
                            (crypto.TLV_STATE, b'\x02'),
                            (crypto.TLV_PUBLIC_KEY, srp.public_key),
                            (crypto.TLV_SALT, srp.salt),
                        ])
                        self._send_http(out_sock, 200, 'OK', resp)
                    elif st == b'\x03' and srp is not None:
                        try:
                            proof = srp.verify_client(tlv[crypto.TLV_PUBLIC_KEY], tlv[crypto.TLV_PROOF])
                        except ValueError:
                            self._send_http(out_sock, 200, 'OK',
                                            crypto.tlv8_encode([(crypto.TLV_STATE, b'\x04'), (crypto.TLV_ERROR, b'\x02')]))
                            continue
                        resp = crypto.tlv8_encode([
                            (crypto.TLV_STATE, b'\x04'),
                            (crypto.TLV_PROOF, proof),
                        ])
                        self._send_http(out_sock, 200, 'OK', resp)
                        if is_transient:
                            enc_sock = crypto.HAPEncryptedSocket(conn, srp.session_key, is_server=True)
                    elif st == b'\x05' and srp is not None:
                        enc_key = crypto.hkdf_sha512(srp.session_key, b'Pair-Setup-Encrypt-Salt',
                                                     b'Pair-Setup-Encrypt-Info', 32)
                        dec = crypto.chacha20_poly1305_decrypt(enc_key, b'\x00\x00\x00\x00PS-Msg05',
                                                               tlv[crypto.TLV_ENCRYPTED_DATA])
                        sub = crypto.tlv8_decode(dec)
                        cid, cpk = sub[crypto.TLV_IDENTIFIER], sub[crypto.TLV_PUBLIC_KEY]
                        csign = crypto.hkdf_sha512(srp.session_key, b'Pair-Setup-Controller-Sign-Salt',
                                                   b'Pair-Setup-Controller-Sign-Info', 32)
                        assert crypto.ed25519_verify(cpk, csign + cid + cpk, sub[crypto.TLV_SIGNATURE])
                        self.paired_clients[cid] = cpk
                        asign = crypto.hkdf_sha512(srp.session_key, b'Pair-Setup-Accessory-Sign-Salt',
                                                   b'Pair-Setup-Accessory-Sign-Info', 32)
                        asig = crypto.ed25519_sign(self.acc_ltsk, asign + self.acc_id + self.acc_ltpk)
                        sub_m6 = crypto.tlv8_encode([
                            (crypto.TLV_IDENTIFIER, self.acc_id),
                            (crypto.TLV_PUBLIC_KEY, self.acc_ltpk),
                            (crypto.TLV_SIGNATURE, asig),
                        ])
                        enc_m6 = crypto.chacha20_poly1305_encrypt(enc_key, b'\x00\x00\x00\x00PS-Msg06', sub_m6)
                        self._send_http(out_sock, 200, 'OK',
                                        crypto.tlv8_encode([(crypto.TLV_STATE, b'\x06'),
                                                            (crypto.TLV_ENCRYPTED_DATA, enc_m6)]))
                elif method == 'POST' and path == '/pair-verify':
                    tlv = crypto.tlv8_decode(body)
                    st = tlv.get(crypto.TLV_STATE, b'')
                    if st == b'\x01':
                        client_eph_pub = tlv[crypto.TLV_PUBLIC_KEY]
                        acc_eph_priv, acc_eph_pub = crypto.x25519_keypair()
                        pv_shared = crypto.x25519_shared_secret(acc_eph_priv, client_eph_pub)
                        pv_key = crypto.hkdf_sha512(pv_shared, b'Pair-Verify-Encrypt-Salt',
                                                    b'Pair-Verify-Encrypt-Info', 32)
                        sig = crypto.ed25519_sign(self.acc_ltsk, acc_eph_pub + self.acc_id + client_eph_pub)
                        sub = crypto.tlv8_encode([(crypto.TLV_IDENTIFIER, self.acc_id), (crypto.TLV_SIGNATURE, sig)])
                        enc = crypto.chacha20_poly1305_encrypt(pv_key, b'\x00\x00\x00\x00PV-Msg02', sub)
                        resp = crypto.tlv8_encode([
                            (crypto.TLV_STATE, b'\x02'),
                            (crypto.TLV_PUBLIC_KEY, acc_eph_pub),
                            (crypto.TLV_ENCRYPTED_DATA, enc),
                        ])
                        self._send_http(out_sock, 200, 'OK', resp)
                    elif st == b'\x03':
                        dec = crypto.chacha20_poly1305_decrypt(pv_key, b'\x00\x00\x00\x00PV-Msg03',
                                                               tlv[crypto.TLV_ENCRYPTED_DATA])
                        sub = crypto.tlv8_decode(dec)
                        cid = sub[crypto.TLV_IDENTIFIER]
                        cpk = self.paired_clients.get(cid)
                        if not cpk or not crypto.ed25519_verify(cpk, client_eph_pub + cid + acc_eph_pub,
                                                                sub[crypto.TLV_SIGNATURE]):
                            self._send_http(out_sock, 200, 'OK',
                                            crypto.tlv8_encode([(crypto.TLV_STATE, b'\x04'), (crypto.TLV_ERROR, b'\x02')]))
                            continue
                        self._send_http(out_sock, 200, 'OK', crypto.tlv8_encode([(crypto.TLV_STATE, b'\x04')]))
                        enc_sock = crypto.HAPEncryptedSocket(conn, pv_shared, is_server=True)
                elif method == 'POST' and path == '/play':
                    pl = plistlib.loads(body)
                    loc = pl.get('Content-Location', '')
                    if loc.startswith('http://127.0.0.1:') and loc.endswith('.m3u8'):
                        try:
                            with urlopen(loc, timeout=3.0) as r:
                                self.fetched_hls = r.read()
                            for ln in self.fetched_hls.decode('utf-8', 'replace').splitlines():
                                if ln and not ln.startswith('#'):
                                    seg_url = loc.rsplit('/', 1)[0] + '/' + ln
                                    with urlopen(seg_url, timeout=3.0) as sr:
                                        self.fetched_ts = sr.read(512)
                                    break
                        except Exception:
                            pass
                    self._send_http(out_sock, 200, 'OK')
                elif method == 'GET' and path == '/scrub' and self.scrub == 'hangup':
                    break
                elif method == 'GET' and path == '/scrub' and self.scrub == 'silent':
                    continue
                elif method == 'GET' and path == '/scrub' and self.scrub == 'refuse':
                    self._send_http(out_sock, 500, 'Refused')
                elif method == 'GET' and path == '/scrub':
                    self._send_http(out_sock, 200, 'OK', b'duration: 120.0\nposition: 33.5\n', 'text/parameters')
                else:
                    self._send_http(out_sock, 200, 'OK')
        except (EOFError, OSError, ValueError):
            pass
        finally:
            try:
                conn.close()
            except OSError:
                pass

    def stop(self) -> None:
        self._stop.set()
        try:
            self.sock.close()
        except OSError:
            pass


# ---------------------------------------------------------------------------
# Mock Miracast Sink ([MS-MICE] TCP + WFD RTSP 1.0 M1-M7 + UDP RTP receiver)
# ---------------------------------------------------------------------------

class MockMiracastSink:
    def __init__(self):
        self.mice_messages: list[dict] = []
        self.rtsp_stages: list[str] = []
        self.rtp_packets: list[bytes] = []
        self.udp = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.udp.bind(('127.0.0.1', 0))
        self.udp.settimeout(0.3)
        self.rtp_port = self.udp.getsockname()[1]
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self.sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.sock.bind(('127.0.0.1', 0))
        self.sock.listen(2)
        self.sock.settimeout(0.3)
        self.mice_port = self.sock.getsockname()[1]
        self._stop = threading.Event()
        self.thread = threading.Thread(target=self._serve_mice, daemon=True, name='mock-mice')
        self.udp_thread = threading.Thread(target=self._serve_udp, daemon=True, name='mock-rtp')
        self.thread.start()
        self.udp_thread.start()

    def _serve_udp(self) -> None:
        while not self._stop.is_set():
            try:
                pkt, _ = self.udp.recvfrom(2048)
                self.rtp_packets.append(pkt)
            except socket.timeout:
                continue
            except OSError:
                break

    def _serve_mice(self) -> None:
        while not self._stop.is_set():
            try:
                conn, _ = self.sock.accept()
            except socket.timeout:
                continue
            except OSError:
                break
            threading.Thread(target=self._handle_mice, args=(conn,), daemon=True).start()

    def _handle_mice(self, conn: socket.socket) -> None:
        try:
            conn.settimeout(1.0)
            while not self._stop.is_set():
                try:
                    hdr = conn.recv(4)
                    if not hdr:
                        break
                    size = int.from_bytes(hdr[:2], 'big')
                    rest = bytearray()
                    while len(rest) < size - 4:
                        chunk = conn.recv(size - 4 - len(rest))
                        if not chunk:
                            break
                        rest.extend(chunk)
                    msg = proto.decode_mice_message(hdr + bytes(rest))
                    self.mice_messages.append(msg)
                    if msg['command'] == proto.MICE_CMD_SOURCE_READY:
                        threading.Thread(target=self._run_rtsp_sink, args=(msg['rtsp_port'],), daemon=True).start()
                except socket.timeout:
                    continue
        except (OSError, ValueError):
            pass
        finally:
            try:
                conn.close()
            except OSError:
                pass

    def _read_rtsp(self, sock: socket.socket, buf: bytearray) -> tuple[str, dict[str, str], str]:
        while b'\r\n\r\n' not in buf:
            chunk = sock.recv(4096)
            if not chunk:
                raise EOFError()
            buf.extend(chunk)
        sep = buf.index(b'\r\n\r\n')
        lines = bytes(buf[:sep]).decode('latin-1').split('\r\n')
        hdrs = {}
        for ln in lines[1:]:
            if ':' in ln:
                k, v = ln.split(':', 1)
                hdrs[k.strip().lower()] = v.strip()
        clen = int(hdrs.get('content-length', '0') or '0')
        end = sep + 4 + clen
        while len(buf) < end:
            chunk = sock.recv(min(4096, end - len(buf)))
            if not chunk:
                raise EOFError()
            buf.extend(chunk)
        body = bytes(buf[sep + 4:end]).decode('utf-8', 'replace')
        del buf[:end]
        return lines[0], hdrs, body

    def _run_rtsp_sink(self, rtsp_port: int) -> None:
        rx_buf = bytearray()
        try:
            with socket.create_connection(('127.0.0.1', rtsp_port), timeout=4.0) as s:
                s.settimeout(4.0)
                # M1
                start, h, _ = self._read_rtsp(s, rx_buf)
                self.rtsp_stages.append('M1:' + start.split()[0])
                s.sendall(f"RTSP/1.0 200 OK\r\nCSeq: {h.get('cseq', '1')}\r\nPublic: org.wfa.wfd1.0\r\n\r\n".encode())
                # M2
                s.sendall(b'OPTIONS * RTSP/1.0\r\nCSeq: 1\r\nRequire: org.wfa.wfd1.0\r\n\r\n')
                start, _, _ = self._read_rtsp(s, rx_buf)
                self.rtsp_stages.append('M2:' + start.split()[1])
                # M3
                start, h, _ = self._read_rtsp(s, rx_buf)
                self.rtsp_stages.append('M3:' + start.split()[0])
                m3_resp = (
                    'wfd_video_formats: 00 00 02 02 000000ff 00000000 00000000 00 0000 0000 00 none none\r\n'
                    'wfd_audio_codecs: AAC 00000001 00\r\n'
                    f'wfd_client_rtp_ports: RTP/AVP/UDP;unicast {self.rtp_port} 0 mode=play\r\n'
                )
                s.sendall(
                    f"RTSP/1.0 200 OK\r\nCSeq: {h.get('cseq', '2')}\r\nContent-Type: text/parameters\r\n"
                    f"Content-Length: {len(m3_resp)}\r\n\r\n{m3_resp}".encode()
                )
                # M4
                start, h, _ = self._read_rtsp(s, rx_buf)
                self.rtsp_stages.append('M4:' + start.split()[0])
                s.sendall(f"RTSP/1.0 200 OK\r\nCSeq: {h.get('cseq', '3')}\r\n\r\n".encode())
                # M5
                start, h, body = self._read_rtsp(s, rx_buf)
                self.rtsp_stages.append('M5:' + ('SETUP' if 'SETUP' in body else 'OTHER'))
                s.sendall(f"RTSP/1.0 200 OK\r\nCSeq: {h.get('cseq', '4')}\r\n\r\n".encode())
                # M6
                s.sendall(
                    f'SETUP rtsp://127.0.0.1:{rtsp_port}/wfd1.0/streamid=0 RTSP/1.0\r\n'
                    f'CSeq: 2\r\nTransport: RTP/AVP/UDP;unicast;client_port={self.rtp_port}\r\n\r\n'.encode()
                )
                start, _, _ = self._read_rtsp(s, rx_buf)
                self.rtsp_stages.append('M6:' + start.split()[1])
                # M7
                s.sendall(
                    f'PLAY rtsp://127.0.0.1:{rtsp_port}/wfd1.0/streamid=0 RTSP/1.0\r\n'
                    'CSeq: 3\r\nSession: 12345678\r\n\r\n'.encode()
                )
                start, _, _ = self._read_rtsp(s, rx_buf)
                self.rtsp_stages.append('M7:' + start.split()[1])
                # Wait for TEARDOWN
                try:
                    start, _, body = self._read_rtsp(s, rx_buf)
                    if 'TEARDOWN' in body:
                        self.rtsp_stages.append('TEARDOWN')
                except (EOFError, OSError):
                    pass
        except (EOFError, OSError):
            pass

    def stop(self) -> None:
        self._stop.set()
        for s in (self.sock, self.udp):
            try:
                s.close()
            except OSError:
                pass


# ---------------------------------------------------------------------------
# Mock NetworkManager WifiP2P D-Bus Service (for unit testing discovery & cleanup)
# ---------------------------------------------------------------------------

class MockNMWifiP2PServer:
    _NM_XML = '''
    <node>
      <interface name="org.freedesktop.NetworkManager">
        <method name="GetDevices"><arg name="devices" type="ao" direction="out"/></method>
        <method name="AddAndActivateConnection2">
          <arg name="connection" type="a{sa{sv}}" direction="in"/>
          <arg name="device" type="o" direction="in"/>
          <arg name="specific_object" type="o" direction="in"/>
          <arg name="options" type="a{sv}" direction="in"/>
          <arg name="path" type="o" direction="out"/>
          <arg name="active_connection" type="o" direction="out"/>
          <arg name="result" type="a{sv}" direction="out"/>
        </method>
        <method name="DeactivateConnection"><arg name="active_connection" type="o" direction="in"/></method>
      </interface>
      <interface name="org.freedesktop.NetworkManager.Device">
        <property name="DeviceType" type="u" access="read"/>
        <property name="Ip4Config" type="o" access="read"/>
      </interface>
      <interface name="org.freedesktop.NetworkManager.IP4Config">
        <property name="AddressData" type="aa{sv}" access="read"/>
      </interface>
      <interface name="org.freedesktop.NetworkManager.Connection.Active">
        <property name="State" type="u" access="read"/>
      </interface>
      <interface name="org.freedesktop.NetworkManager.Device.WifiP2P">
        <method name="StartFind"><arg name="options" type="a{sv}" direction="in"/></method>
        <property name="Peers" type="ao" access="read"/>
      </interface>
      <interface name="org.freedesktop.NetworkManager.WifiP2PPeer">
        <property name="Name" type="s" access="read"/>
        <property name="HwAddress" type="s" access="read"/>
        <property name="WfdIEs" type="ay" access="read"/>
      </interface>
      <interface name="org.freedesktop.NetworkManager.Settings.Connection">
        <method name="Delete"/>
      </interface>
    </node>'''

    def __init__(self, bus: Gio.DBusConnection):
        self.bus = bus
        self.deactivated = False
        self.deleted = False
        self.activated_settings = None
        self.start_find_called = False
        self.asked_state = 0                    # the screen joins the link the third time it is asked
        self._ready = threading.Event()
        self._loop = GLib.MainLoop()
        parsed = Gio.DBusNodeInfo.new_for_xml(self._NM_XML)
        self._regs: list[int] = []
        self._own = Gio.bus_own_name_on_connection(
            bus, 'org.freedesktop.NetworkManager', Gio.BusNameOwnerFlags.REPLACE,
            lambda *_: self._ready.set(),
            lambda *_: self._ready.set(),
        )
        nm_i = parsed.lookup_interface('org.freedesktop.NetworkManager')
        dev_i = parsed.lookup_interface('org.freedesktop.NetworkManager.Device')
        p2p_i = parsed.lookup_interface('org.freedesktop.NetworkManager.Device.WifiP2P')
        peer_i = parsed.lookup_interface('org.freedesktop.NetworkManager.WifiP2PPeer')
        conn_i = parsed.lookup_interface('org.freedesktop.NetworkManager.Settings.Connection')
        self._regs.append(bus.register_object('/org/freedesktop/NetworkManager', nm_i, self._nm_call, None, None))
        self._regs.append(bus.register_object('/org/freedesktop/NetworkManager/Devices/1', dev_i, None, self._dev_get, None))
        self._regs.append(bus.register_object('/org/freedesktop/NetworkManager/Devices/1', p2p_i, self._p2p_call, self._p2p_get, None))
        self._regs.append(bus.register_object('/org/freedesktop/NetworkManager/WifiP2PPeer/1', peer_i, None, self._peer_get, None))
        for path, name in (('ActiveConnection/99', 'Connection.Active'), ('IP4Config/7', 'IP4Config')):
            self._regs.append(bus.register_object(f'/org/freedesktop/NetworkManager/{path}', parsed.lookup_interface(
                f'org.freedesktop.NetworkManager.{name}'), None, self._link_get, None))
        self._regs.append(bus.register_object('/org/freedesktop/NetworkManager/Settings/99', conn_i, self._conn_call, None, None))
        self._thread = threading.Thread(target=self._loop.run, daemon=True, name='mock-nm-loop')
        self._thread.start()
        self._ready.wait(timeout=2.0)

    def _nm_call(self, _conn, _sender, _path, _iface, method, params, inv):
        if method == 'GetDevices':
            inv.return_value(GLib.Variant('(ao)', (['/org/freedesktop/NetworkManager/Devices/1'],)))
        elif method == 'AddAndActivateConnection2':
            self.activated_settings = params.unpack()[0]
            inv.return_value(GLib.Variant('(ooa{sv})', (
                '/org/freedesktop/NetworkManager/Settings/99',
                '/org/freedesktop/NetworkManager/ActiveConnection/99',
                {},
            )))
        elif method == 'DeactivateConnection':
            self.deactivated = True
            inv.return_value(None)

    def _dev_get(self, _conn, _sender, _path, _iface, prop):
        if prop == 'DeviceType':
            return GLib.Variant('u', proto.NM_DEVICE_TYPE_WIFI_P2P)
        if prop == 'Ip4Config':
            return GLib.Variant('o', '/org/freedesktop/NetworkManager/IP4Config/7')
        return None

    def _link_get(self, _conn, _sender, _path, _iface, prop):
        if prop == 'State':
            self.asked_state += 1
            return GLib.Variant('u', 2 if self.asked_state > 2 else 1)
        return GLib.Variant('aa{sv}', [{'address': GLib.Variant('s', '127.0.0.2'), 'prefix': GLib.Variant('u', 24)}])

    def _p2p_call(self, _conn, _sender, _path, _iface, method, _params, inv):
        if method == 'StartFind':
            self.start_find_called = True
            inv.return_value(None)

    def _p2p_get(self, _conn, _sender, _path, _iface, prop):
        if prop == 'Peers':
            return GLib.Variant('ao', ['/org/freedesktop/NetworkManager/WifiP2PPeer/1'])
        return None

    def _peer_get(self, _conn, _sender, _path, _iface, prop):
        if prop == 'Name':
            return GLib.Variant('s', 'Conference Room TV')
        if prop == 'HwAddress':
            return GLib.Variant('s', '02:11:22:33:44:55')
        if prop == 'WfdIEs':
            # Subelement 0, len 6, dev_info = 0x0011 (WFD Sink = bits 0..1 == 1)
            return GLib.Variant('ay', bytes([0x00, 0x00, 0x06, 0x00, 0x11, 0x1C, 0x44, 0x00, 0x32]))
        return None

    def _conn_call(self, _conn, _sender, _path, _iface, method, _params, inv):
        if method == 'Delete':
            self.deleted = True
            inv.return_value(None)

    def stop(self) -> None:
        self._loop.quit()
        if self._thread.is_alive():
            self._thread.join(timeout=1.5)
        for r in self._regs:
            self.bus.unregister_object(r)
        if self._own:
            Gio.bus_unown_name(self._own)


# ---------------------------------------------------------------------------
# Unit Test Suite
# ---------------------------------------------------------------------------

class HostileDeviceTests(unittest.TestCase):
    """Whatever is on the network may answer badly, too much, too slowly or not at all."""

    def setUp(self):
        home = tempfile.TemporaryDirectory()
        self.addCleanup(home.cleanup)
        for change in (patch.dict(os.environ, {'XDG_CONFIG_HOME': f'{home.name}/config',
                                               'XDG_STATE_HOME': f'{home.name}/state'}),
                       patch.object(casting, 'screencast_encoder_label', return_value='Software (H.264)')):
            change.start()
            self.addCleanup(change.stop)
        self.home = Path(home.name)

    def _pair(self):
        a, b = socket.socketpair()
        self.addCleanup(a.close)
        self.addCleanup(b.close)
        return a, b

    def _within(self, seconds, work):
        """What `work` returned or raised. It fails the test by not ending in time."""
        result = []

        def run():
            try:
                result.append(work())
            except BaseException as err:
                result.append(err)

        thread = threading.Thread(target=run, daemon=True)
        thread.start()
        thread.join(seconds)
        self.assertFalse(thread.is_alive(), 'it never ended')
        return result[0]

    def test_a_name_longer_than_dns_allows_is_cut_short(self):
        packet = b''.join(b'\x3f' + b'a' * 63 for _ in range(200)) + b'\x00'
        name, _ = proto._decode_dns_name(packet, 0)
        self.assertLess(len(name), 400)

    def test_a_number_that_never_ends_is_refused(self):
        with self.assertRaisesRegex(ValueError, 'too long'):
            proto._pb_read_varint(b'\xff' * 100 + b'\x00', 0)

    def _answer(self, reply, trickle=False):
        server = socket.socket()
        server.bind(('127.0.0.1', 0))
        server.listen(1)
        self.addCleanup(server.close)

        def serve():
            conn, _ = server.accept()
            with conn:
                conn.recv(4096)
                try:
                    if trickle:
                        for byte in reply:
                            conn.sendall(bytes([byte]))
                            time.sleep(0.05)
                    else:
                        conn.sendall(reply)
                    time.sleep(0.2)
                except OSError:
                    pass

        threading.Thread(target=serve, daemon=True).start()
        return server.getsockname()[1]

    def test_a_person_who_is_asked_may_take_longer_than_an_answer_may(self):
        server = socket.create_server(('127.0.0.1', 0))
        self.addCleanup(server.close)

        def accept_late():
            for _ in range(2):
                conn, _ = server.accept()
                with conn:
                    conn.recv(4096)
                    time.sleep(0.6)
                    for piece in (b'RTSP/1.0 200 OK\r\n', b'Content-Length: 2\r\n\r\nok'):
                        conn.sendall(piece)
                        time.sleep(0.05)

        threading.Thread(target=accept_late, daemon=True).start()
        mirroring = airplay_receiver.am
        with patch.object(proto, 'HTTP_SECONDS', 0.2), patch.object(mirroring, 'SETUP_TIMEOUT', 0.1):
            with socket.create_connection(server.getsockname(), timeout=5.0) as sock:
                code, _, body = proto._http_request(sock, 'POST', '/pair-pin-start')
            self.assertEqual((code, body), (200, b'ok'))
            control = mirroring.Control(*server.getsockname(), device_id='02:00:00:00:00:01', timeout=5.0)
            self.addCleanup(control.sock.close)
            self.assertEqual(control.request('POST', '/pair-pin-start'), (200, b'ok'))

    def test_an_airplay_answer_that_makes_no_sense_is_no_answer(self):
        for reply in (b'HTTP/1.1\r\n\r\n', b'HTTP/1.1 200 OK\r\nContent-Length: many\r\n\r\n',
                      b'HTTP/1.1 200 OK\r\nContent-Length: 999999999\r\n\r\n', b'x' * 200000):
            port = self._answer(reply)
            found = self._within(5, lambda: proto.fetch_airplay_info('127.0.0.1', port, timeout=1.0))
            self.assertIsNone(found, reply[:60])

    def test_an_airplay_answer_sent_a_byte_at_a_time_is_given_up(self):
        port = self._answer(b'HTTP/1.1 200 OK\r\n' + b'x' * 200, trickle=True)
        with patch.object(proto, 'HTTP_SECONDS', 0.4, create=True):
            self.assertIsNone(self._within(3, lambda: proto.fetch_airplay_info('127.0.0.1', port, timeout=1.0)))

    def test_a_paired_receiver_cannot_announce_an_endless_answer(self):
        here, there = self._pair()
        ours = crypto.HAPEncryptedSocket(here, b's' * 32)
        theirs = crypto.HAPEncryptedSocket(there, b's' * 32, is_server=True)
        theirs.sendall(b'RTSP/1.0 200 OK\r\nContent-Length: 999999999\r\n\r\n')
        here.settimeout(1.0)
        self.assertIsInstance(self._within(3, ours.read_http_message), ValueError)

    def test_a_receiver_that_describes_itself_with_the_wrong_kinds_of_value_is_still_added(self):
        info = {'statusFlags': {'a': 1}, 'features': 'lots', 'name': 'Den'}
        with patch.object(proto.socket, 'create_connection', MagicMock()), \
                patch.object(proto, 'fetch_airplay_info', return_value=info):
            found = proto.probe_address('192.0.2.9:7000')
        self.assertEqual((found.name, found.features, found.requires_pin), ('Den', 0, False))

    def _cast_session(self, frames=b''):
        here, there = self._pair()

        class Plain:
            def __getattr__(self, name):
                return getattr(here, name)

            def pending(self):
                return 0

        events = []
        target = proto.CastTarget(id='cast:x', name='Den TV', protocol='googlecast', host='192.0.2.9',
                                  port=8009, transport='lan', category='tv')
        session = proto.GoogleCastSession(target, on_event=events.append)
        here.settimeout(0.5)
        session._sock = Plain()
        session._ready.set()
        there.sendall(frames)
        reader = threading.Thread(target=session._read_loop, daemon=True)
        session._reader = reader
        reader.start()
        return session, there, events, reader

    def test_only_a_receiver_that_stopped_answering_is_said_to_have(self):
        with patch.object(proto, 'CAST_SILENCE_SECONDS', 0.3):
            session, _, _, reader = self._cast_session()
            reader.join(3)
        self.assertEqual(session.lost, 'Den TV stopped answering. Check that it is on, then cast again.')
        closed = proto.encode_cast_message('app', 'sender-lumenstep', proto.NS_CONNECTION, {'type': 'CLOSE'})
        session, there, events, reader = self._cast_session()
        session._transport_id = 'app'
        there.sendall(closed)
        reader.join(3)
        self.assertEqual((events, session.lost), ([{'event': 'closed'}], ''))

    def test_a_screen_is_only_offered_at_an_address_on_this_network(self):
        with patch.object(proto, 'route_local_ip', return_value='192.168.1.7'):
            for ip in ('192.168.1.45', '10.0.0.4', '172.20.1.1', '169.254.3.3', 'fe80::1', '2001:db8::5'):
                self.assertTrue(proto.is_on_this_network(ip), ip)
            for ip in ('127.0.0.1', '::1', '8.8.8.8', '224.0.0.251', '0.0.0.0', '255.255.255.255', '', 'tv.local'):
                self.assertFalse(proto.is_on_this_network(ip), ip)
        with patch.object(proto, 'route_local_ip', return_value='130.60.4.7'):      # a university
            self.assertTrue(proto.is_on_this_network('130.60.9.9'))
        with patch.object(proto, 'route_local_ip', return_value='192.168.1.7'):
            for service in ('_googlecast._tcp', '_airplay._tcp', '_raop._tcp', '_display._tcp'):
                # from the system's discovery as from this computer's own
                self.assertIsNone(proto.announced_target(service, 'Den TV', '8.8.8.8', 8009, {}))
                self.assertIsNotNone(proto.announced_target(service, 'Den TV', '192.168.1.45', 8009, {}))

    def test_another_device_that_goes_by_a_paired_ones_name_gets_nothing(self):
        kept = {'client_id': 'me', 'client_ltsk': '11' * 32, 'client_ltpk': '22' * 32,
                'accessory_id': 'tv', 'accessory_ltpk': '33' * 32}
        mock = MockAppleTVServer()              # takes anyone, without a code
        self.addCleanup(mock.stop)
        target = proto.CastTarget(id='airplay:x', name='Den TV', protocol='airplay2', host='127.0.0.1',
                                  port=mock.port, transport='lan', category='tv')
        session = proto.AirPlay2Session(target, pairing_creds=kept)
        self.addCleanup(session.stop)
        with self.assertRaisesRegex(casting.airplay_mirroring.AirPlayMirroringError, 'not the TV that was paired'):
            session.connect(timeout=3.0)
        session = proto.AirPlay2Session(target, pairing_creds=kept)
        self.addCleanup(session.stop)
        with patch.object(session, '_open_player', return_value=False), \
                self.assertRaises(proto.PairingRequiredError):          # one that plays without mirroring
            session.connect(timeout=3.0)
        with patch.object(session, '_req', return_value=(404, {}, b'')), \
                self.assertRaisesRegex(RuntimeError, 'Den TV no longer knows this computer'):
            session.begin_pin_pairing()

        # The mirroring sender asked first, and was told the same.
        svc = casting.CastingService(enabled=True, runtime_dir=self.home / 'run', start_socket=False)
        self.addCleanup(svc.shutdown)
        svc.register_targets([target])
        svc.pairings.set(target.id, kept)
        sender = MagicMock(code='pairing', error='')
        sender.wait_until_playing.return_value = False
        code = MagicMock()
        code.begin_pin_pairing.side_effect = casting.airplay_mirroring.CodeNotShown(404)
        with patch.object(casting, 'MirroringProcess', return_value=sender), \
                patch.object(casting, 'screencast_command', return_value=['x']), \
                patch.object(casting, 'probe_screencast', return_value=(1280, 720, 'a', 'b')), \
                patch.object(svc, '_code_pairing', return_value=code), \
                patch.object(casting, 'AirPlay2Session') as video:
            svc.start_screen_cast(target.id, source_mode='screen')
            deadline = time.monotonic() + 3
            while not svc.error and time.monotonic() < deadline:
                time.sleep(0.02)
        self.assertIn('no longer knows this computer', svc.error)
        video.assert_not_called()
        self.assertEqual(svc.pairings.get(target.id), kept)

        # Nor is the sound of this computer, which a Mac takes as a speaker does.
        mac = proto.CastTarget(id='airplay:mac', name='Studio Mac', protocol='airplay2', host='127.0.0.1',
                               port=mock.port, transport='lan', category='tv',
                               features=airplay_receiver.MAC_FEATURES)
        svc.register_targets([mac])
        svc.pairings.set(mac.id, kept)
        speaker = MagicMock()
        speaker.connect.side_effect = proto.PairingRequiredError('Enter the code.')
        with patch.object(casting, 'AirPlaySpeaker', return_value=speaker), \
                patch.object(svc, '_code_pairing', return_value=code):
            svc.start_screen_cast(mac.id, source_mode='audio', include_audio=False)
            deadline = time.monotonic() + 3
            while not svc.error and time.monotonic() < deadline:
                time.sleep(0.02)
        self.assertEqual(svc.error, proto.forgotten_reason(mac))
        self.assertEqual(svc.pairings.get(mac.id), kept)

    def test_cast_messages_of_the_wrong_shape_are_passed_over(self):
        def frame(namespace, payload):
            return proto.encode_cast_message('receiver-0', 'sender-lumenstep', namespace, payload)

        receiver, media = proto.NS_RECEIVER, proto.NS_MEDIA
        bad = [
            (receiver, '[1]'), (receiver, '[' * 100000),
            (receiver, {'type': 'RECEIVER_STATUS', 'status': [1]}),
            (receiver, {'type': 'RECEIVER_STATUS', 'status': {'applications': [1], 'volume': {'level': 'loud'}}}),
            (receiver, '{"type":"RECEIVER_STATUS","status":{"volume":{"level":NaN}}}'),
            (media, {'type': 'MEDIA_STATUS', 'status': {'a': 1}}),
            (media, {'type': 'MEDIA_STATUS', 'status': [{'mediaSessionId': 'x', 'currentTime': {}}]}),
        ]
        frames = b''.join(frame(*one) for one in bad)
        frames += frame(receiver, {'type': 'RECEIVER_STATUS', 'status': {'volume': {'level': 0.5}}})
        session, there, events, reader = self._cast_session(frames)
        deadline = time.monotonic() + 3
        while time.monotonic() < deadline and not any(e.get('volume') == 50 for e in events):
            time.sleep(0.02)
        self.assertIn(50, [e.get('volume') for e in events])
        self.assertTrue(reader.is_alive())
        session.stop()
        self.assertFalse(reader.is_alive())

    def test_a_cast_receiver_that_goes_silent_ends_the_cast(self):
        with patch.object(proto, 'CAST_SILENCE_SECONDS', 0.3, create=True):
            session, _, events, reader = self._cast_session()
            reader.join(3)
        self.addCleanup(session.stop)
        self.assertEqual(events, [{'event': 'closed'}])

    def test_a_cast_can_be_stopped_while_its_receiver_sends_a_byte_at_a_time(self):
        session, there, _, reader = self._cast_session()
        done = threading.Event()

        def trickle():
            there.settimeout(1.0)
            try:
                for byte in struct.pack('>I', 1000) + b'x' * 200:
                    if done.is_set():
                        break
                    there.sendall(bytes([byte]))
                    time.sleep(0.1)
            except OSError:
                pass

        threading.Thread(target=trickle, daemon=True).start()
        self.addCleanup(done.set)
        time.sleep(0.5)
        self._within(3, session.stop)
        self.assertFalse(reader.is_alive())

    def test_a_cast_that_fails_part_way_is_taken_down_and_said_plainly(self):
        ended = []

        class Leaves:
            def __init__(self, target, **_):
                pass

            def connect(self, **_):
                pass

            def load_media(self, *_, **__):
                raise BrokenPipeError(32, 'Broken pipe')

            def stop(self):
                ended.append(True)

        svc = casting.CastingService(enabled=True, runtime_dir=self.home / 'run', start_socket=False)
        self.addCleanup(svc.shutdown)
        target = proto.CastTarget(id='cast:x', name='Den TV', protocol='googlecast', host='127.0.0.1',
                                  port=8009, transport='lan', category='tv')
        params = dict(source='http://192.0.2.1/a.mp4', content_type='video/mp4', title='a', subtitle='',
                      is_live=False, start_seconds=0.0, kind='media', attempt={'state': 'connecting'})
        svc._session_info = params['attempt']
        with patch.object(casting, 'GoogleCastSession', Leaves):
            svc._run_start(target, params)
        settle(svc)
        self.assertEqual(ended, [True])
        self.assertEqual(svc.error, 'Den TV stopped answering. Check that it is on and on the same network, '
                                    'then try again.')
        self.assertEqual(svc.snapshot()['session']['state'], 'idle')

    def test_a_screen_that_fails_to_load_leaves_no_session_behind(self):
        ended = []

        class Leaves:
            def __init__(self, target, **_):
                pass

            def connect(self, **_):
                pass

            def load_media(self, *_, **__):
                raise BrokenPipeError(32, 'Broken pipe')

            def stop(self):
                ended.append(True)

        svc = casting.CastingService(enabled=True, runtime_dir=self.home / 'run', start_socket=False)
        self.addCleanup(svc.shutdown)
        target = proto.CastTarget(id='cast:x', name='Den TV', protocol='googlecast', host='192.0.2.9',
                                  port=8009, transport='lan', category='tv')
        params = dict(source_mode='screen', output_name='', region=None, include_audio=False,
                      test_pattern=True, window_title='', kind='screen', attempt={'state': 'connecting'})
        svc._session_info = params['attempt']
        with patch.object(casting, 'GoogleCastSession', Leaves), patch.object(casting, 'CastMediaServer'), \
                patch.object(casting, 'ScreenCastPipeline'), \
                patch.object(casting, 'route_local_ip', return_value='127.0.0.1'):
            svc._run_start(target, params)
            settle(svc)
        self.assertEqual(ended, [True])

    def test_an_address_that_hangs_up_does_not_stay_being_checked(self):
        svc = casting.CastingService(enabled=True, runtime_dir=self.home / 'run', start_socket=False)
        self.addCleanup(svc.shutdown)
        with patch.object(casting, 'probe_address', side_effect=EOFError('AirPlay socket closed')):
            svc.add_address('192.0.2.9')
            svc._pool.shutdown(wait=True)
        self.assertEqual(svc.note, '')
        self.assertIn('192.0.2.9 stopped answering.', svc.error)

    def test_a_device_is_pictured_as_what_a_person_would_call_it(self):
        def kind(protocol, model, category='tv'):
            return casting.CastTarget(id='x', name='X', protocol=protocol, host='192.0.2.1', port=1,
                                      model=model, category=category).to_dict()['kind']
        for model in ('MacBookPro18,1', 'Mac14,2', 'Macmini9,1', 'iMac21,1'):
            self.assertEqual(kind('airplay2', model), 'computer', model)
        self.assertEqual(kind('airplay2', 'AppleTV14,1'), 'tv')
        self.assertEqual(kind('airplay2', 'AudioAccessory5,1'), 'speaker')
        self.assertEqual(kind('airplay2', 'Beam', 'speaker'), 'speaker')
        self.assertEqual(kind('googlecast', 'BRAVIA 4K UR3'), 'tv')
        self.assertEqual(kind('googlecast', 'MacroVision'), 'tv')
        self.assertEqual(kind('googlecast', 'Google Home Mini', 'speaker'), 'speaker')

    def test_names_from_the_system_discovery_are_cleaned_before_they_are_shown(self):
        line = '=;eth0;IPv4;Den;_googlecast._tcp;local;den.local;192.0.2.9;8009;"fn=Den\x1b[2J' + 'x' * 500 + '"'
        with patch.object(casting.shutil, 'which', return_value='/usr/bin/avahi-browse'), \
                patch.object(casting.subprocess, 'check_output', return_value=line):
            names = [t.name for t in casting._avahi_cached_targets()]
        self.assertTrue(names)
        for name in names:
            self.assertTrue(name.isprintable() and len(name) <= 80, repr(name))

    def test_a_request_with_the_wrong_kind_of_value_does_not_end_the_control_socket(self):
        svc = casting.CastingService(enabled=True, runtime_dir=self.home / 'run', start_socket=True)
        self.addCleanup(svc.shutdown)
        for request in ({'action': 'cast_media', 'startSeconds': [1]}, {'action': 'status'}):
            with socket.socket(socket.AF_UNIX) as client:
                client.settimeout(3.0)
                client.connect(str(svc.socket_path))
                client.sendall(json.dumps(request).encode() + b'\n')
                reply = client.recv(4096)
        self.assertIn(b'"ok": true', reply)

    def _miracast(self, host):
        target = proto.CastTarget(id='mice:x', name='Den TV', protocol='miracast', host=host,
                                  port=7250, transport='mice', category='tv')
        return proto.MiracastSession(target)

    def test_only_the_chosen_screen_may_fetch_a_miracast_picture(self):
        session = self._miracast('192.0.2.9')
        server = socket.socket()
        server.bind(('127.0.0.1', 0))
        server.listen(1)
        server.settimeout(1.0)
        self.addCleanup(server.close)
        session._rtsp_server = server
        thread = threading.Thread(target=session._run_rtsp_server, daemon=True)
        thread.start()
        with socket.create_connection(server.getsockname(), timeout=3.0) as stranger:
            self.assertEqual(stranger.recv(4096), b'')
        thread.join(4)
        self.assertFalse(thread.is_alive())

    def test_a_miracast_sink_cannot_send_a_message_without_end(self):
        here, there = self._pair()
        session = self._miracast('192.0.2.9')

        def flood():
            try:
                there.sendall(b'x' * 300000)
                there.shutdown(socket.SHUT_WR)
            except OSError:
                pass

        threading.Thread(target=flood, daemon=True).start()
        self.assertIsInstance(self._within(5, lambda: session._read_rtsp_msg(here)), ValueError)


def settle(svc) -> None:
    """Wait until the last cast has said goodbye, and let the desktop's own thread catch up."""
    if svc._ended is not None:
        svc._ended.result(10)
    if casting.GLib is not None:
        while casting.GLib.MainContext.default().iteration(False):
            pass


class _Receiver:
    """A session that only records what is done to it. `during` runs while it connects."""

    def __init__(self, during=None):
        self.during = during
        self.stopped = False
        self.on_event = None

    def connect(self, **_):
        if self.during:
            self.during()

    def load_media(self, *_, **__):
        pass

    def stop(self):
        self.stopped = True


class AwayAndLateTests(unittest.TestCase):
    """A device that leaves ends its cast, and a start that comes too late ends
    only what it made."""

    def setUp(self):
        home = tempfile.TemporaryDirectory()
        self.addCleanup(home.cleanup)
        self.home = Path(home.name)
        for change in (patch.dict(os.environ, {'XDG_CONFIG_HOME': f'{home.name}/config',
                                               'XDG_STATE_HOME': f'{home.name}/state'}),
                       patch.object(casting, 'screencast_encoder_label', return_value='Software (H.264)'),
                       patch.object(proto, 'AIRPLAY_POLL_SECONDS', 0.05, create=True),
                       patch.object(proto, 'CAST_SILENCE_SECONDS', 0.3)):
            change.start()
            self.addCleanup(change.stop)
        self.svc = casting.CastingService(enabled=True, runtime_dir=self.home / 'run', start_socket=False)
        self.addCleanup(self.svc.shutdown)
        self.old = self._target('old', 'Den TV')
        self.new = self._target('new', 'Hall TV')

    def _target(self, key, name, protocol='airplay2', port=7000, transport='lan'):
        target = proto.CastTarget(id=key, name=name, protocol=protocol, host='127.0.0.1', port=port,
                                  transport=transport, category='tv')
        self.svc.register_targets([target])
        return target

    def _until(self, check, seconds=2.0):
        deadline = time.monotonic() + seconds
        while not check() and time.monotonic() < deadline:
            time.sleep(0.02)
        return check()

    def _state(self):
        return self.svc.snapshot()['session']['state']

    # --- An AirPlay device that leaves ---

    def _airplay_cast(self):
        mock = MockAppleTVServer()
        self.addCleanup(mock.stop)
        target = self._target('atv', 'Den TV', port=mock.port)
        self.assertTrue(self.svc.start_media_cast(target.id, 'http://192.0.2.1/a.mp4'))
        self.assertTrue(self._until(lambda: self._state() == 'casting', 5))
        return mock, self.svc._session_obj

    def _assert_ended_and_said(self, session):
        self.assertTrue(self._until(lambda: self._state() == 'idle'), 'the cast went on')
        self.assertTrue(self._until(lambda: self.svc.error != ''))
        self.assertEqual(self.svc.error, 'Den TV stopped answering. Check that it is on, then cast again.')
        self.assertEqual(self.svc.error_target, 'atv')
        self.assertTrue(self._until(lambda: not session._watcher.is_alive()))

    def test_an_airplay_device_that_goes_silent_ends_the_cast(self):
        mock, session = self._airplay_cast()
        mock.scrub = 'silent'
        self._assert_ended_and_said(session)

    def test_an_airplay_device_that_hangs_up_ends_the_cast(self):
        mock, session = self._airplay_cast()
        mock.scrub = 'hangup'
        self._assert_ended_and_said(session)

    def test_an_airplay_device_that_answers_with_an_error_is_still_there(self):
        mock, session = self._airplay_cast()
        mock.scrub = 'refuse'
        time.sleep(0.6)
        self.assertEqual(self._state(), 'casting')
        self.assertIn('/scrub', [path for _, path, _ in mock.requests])
        self.assertTrue(self.svc.media_control('pause'))        # a control still gets its own answer
        self.assertTrue(self._until(lambda: '/rate?value=0.000000' in [path for _, path, _ in mock.requests]))
        self.assertEqual(self.svc.error, '')

    def test_a_control_the_device_does_not_answer_holds_nobody_up(self):
        class Slow(_Receiver):
            def pause(self):
                time.sleep(0.5)
                raise TimeoutError('timed out')

        self.svc._session_obj, self.svc._session_info = Slow(), {'state': 'casting', 'targetName': 'Den TV'}
        began = time.monotonic()
        self.assertTrue(self.svc.media_control('toggle'))
        self.assertLess(time.monotonic() - began, 0.2)
        self.assertTrue(self.svc.snapshot()['session']['paused'])
        self.assertTrue(self._until(lambda: self.svc.error.startswith('Den TV')))

    def test_a_device_that_reports_without_end_is_drawn_once_a_time(self):
        with patch.object(casting.GLib, 'idle_add') as later:
            self.svc.on_change = lambda: None
            self.svc._session_info = {'state': 'casting'}
            for n in range(500):
                self.svc._on_session_event({'event': 'media', 'playerState': 'PLAYING', 'position': n})
        self.assertEqual(later.call_count, 1)

    def test_a_player_of_apples_that_goes_silent_says_so(self):
        session = proto.AirPlay2Session(self.old)
        session._player = proto.airplay_playback.Playback('127.0.0.1', 1)
        self.assertEqual(session.lost, '')
        session._player._control = type('Control', (), {'request': staticmethod(unittest.mock.Mock(side_effect=TimeoutError)),
                                                        'sock': socket.socket()})()
        with self.assertRaises(Exception):
            session.pause()
        self.assertEqual(session.lost, 'Den TV stopped answering. Check that it is on, then cast again.')

    def test_a_cast_can_be_stopped_while_a_question_waits_for_its_answer(self):
        with patch.object(proto, 'CAST_SILENCE_SECONDS', 30.0):
            mock, session = self._airplay_cast()
            mock.scrub = 'silent'
            self.assertTrue(self._until(lambda: '/scrub' in [path for _, path, _ in mock.requests]))
            began = time.monotonic()
            self.svc.stop()
            self.assertLess(time.monotonic() - began, 0.3)      # the desktop's own thread asks for this
            settle(self.svc)
            self.assertLess(time.monotonic() - began, 1.8)
            self.assertFalse(session._watcher.is_alive())
        self.assertEqual(self.svc.error, '')

    def test_an_airplay_speaker_that_goes_away_ends_its_cast_and_only_its_own(self):
        made = []

        class Program:
            """airplay_sound.py, which notices by itself when an answer it waits for does not come."""

            def __init__(self, config, program, on_event):
                self.on_event, self.code, self.error = on_event, '', ''
                made.append(self)

            def wait_until_playing(self, _):
                return True

            def stop(self):
                pass

        gone = {'event': 'error', 'code': '',
                'message': 'The speaker stopped answering. Check that it is on, then cast again.'}
        self.svc.register_targets([proto.CastTarget(id='spk', name='Kitchen', protocol='airplay2', host='127.0.0.1',
                                                    port=5000, transport='raop', category='speaker',
                                                    supports_video=False)])
        with patch.object(proto, 'MirroringProcess', Program):
            for _ in range(2):
                self.assertTrue(self.svc.start_screen_cast('spk', source_mode='audio', include_audio=False))
                self.assertTrue(self._until(lambda: self._state() == 'casting'))
        made[0].on_event(gone)                  # the one before, late
        settle(self.svc)
        self.assertEqual((self._state(), self.svc.error), ('casting', ''))
        made[1].on_event(gone)
        self.assertTrue(self._until(lambda: self._state() == 'idle'))
        self.assertEqual(self.svc.error, 'Kitchen stopped answering. Check that it is on, then cast again.')
        self.assertEqual(self.svc.error_target, 'spk')

    def test_a_google_cast_that_goes_silent_says_so_and_one_taken_over_does_not(self):
        for lost in ('Den TV stopped answering. Check that it is on, then cast again.', ''):
            session = _Receiver()
            session.lost = lost
            self.svc.error = ''
            self.svc._session_obj = session
            self.svc._session_info = {'state': 'casting', 'targetId': 'old'}
            self.svc._on_session_event({'event': 'closed'}, session=session)
            self.assertEqual((self.svc.error, self._state()), (lost, 'idle'))

    # --- Starts that come too late ---

    def _overtaken(self, ending):
        """A cast to Den TV during which one to Hall TV is begun, after which
        the first ends the way `ending` says. Returns both sessions."""
        made = []

        def overtake():
            self.svc.start_media_cast('new', 'http://192.0.2.1/b.mp4')
            self.assertTrue(self._until(lambda: self._state() == 'casting'))
            ending()

        def receiver(target, **_):
            made.append(_Receiver(overtake if target.id == 'old' else None))
            return made[-1]

        params = dict(source='http://192.0.2.1/a.mp4', content_type='video/mp4', title='a', subtitle='',
                      is_live=False, start_seconds=0.0, kind='media', attempt={'state': 'connecting', 'targetId': 'old'})
        self.svc._session_info = params['attempt']
        with patch.object(casting, 'AirPlay2Session', receiver):
            self.svc._run_start(self.old, params)
        settle(self.svc)
        return made

    def _assert_newer_goes_on(self, made):
        old, new = made
        self.assertTrue(old.stopped)
        self.assertFalse(new.stopped)
        self.assertIs(self.svc._session_obj, new)
        self.assertEqual((self._state(), self.svc.error), ('casting', ''))
        self.assertEqual(self.svc.snapshot()['session']['targetId'], 'new')
        self.assertIsNone(self.svc.snapshot()['pairingRequest'])

    def test_a_start_that_fails_late_leaves_the_newer_cast_alone(self):
        def fail():
            raise TimeoutError('timed out')

        self._assert_newer_goes_on(self._overtaken(fail))

    def test_a_start_that_succeeds_late_does_not_replace_the_newer_cast(self):
        self._assert_newer_goes_on(self._overtaken(lambda: None))

    def test_a_code_asked_for_late_is_not_asked(self):
        def ask():
            raise proto.PairingRequiredError('Enter the code.')

        self._assert_newer_goes_on(self._overtaken(ask))

    def test_a_screen_capture_begun_after_stop_is_ended(self):
        running = []

        class Capture:
            def __init__(self, **_):
                pass

            def start(self, **_):
                service.stop()              # stopped just before the programs began
                running.append(True)

            def wait_for_hls(self, **_):
                return True

            def stop(self):
                running.clear()

        service = self.svc
        params = dict(source_mode='screen', output_name='', region=None, include_audio=False,
                      test_pattern=True, window_title='', kind='screen', attempt={'state': 'connecting'})
        service._session_info = params['attempt']
        session = _Receiver()
        with patch.object(casting, 'AirPlay2Session', return_value=session), \
                patch.object(casting, 'CastMediaServer'), patch.object(casting, 'ScreenCastPipeline', Capture), \
                patch.object(casting, 'route_local_ip', return_value='127.0.0.1'):
            service._run_start(self.old, params)
        settle(service)
        self.assertEqual(running, [])
        self.assertTrue(session.stopped)
        self.assertEqual((self._state(), service.error), ('idle', ''))

    def test_a_mirroring_program_started_after_stop_is_ended(self):
        made = []
        service = self.svc

        class Mirroring:
            def __init__(self, *_, **__):
                service.stop()
                self.stopped = False
                made.append(self)

            def wait_until_playing(self, _):
                return True

            def stop(self):
                self.stopped = True

        params = dict(source_mode='screen', output_name='', region=None, include_audio=False,
                      attempt={'state': 'connecting'})
        service._session_info = params['attempt']
        with patch.object(casting, 'MirroringProcess', Mirroring), \
                patch.object(casting, 'screencast_command', return_value=['x']), \
                patch.object(casting, 'probe_screencast', return_value=(1280, 720, 'a', 'b')):
            with self.assertRaises(casting._CastStopped):
                service._start_airplay_mirroring(self.old, params)
        settle(service)
        self.assertTrue(made[0].stopped)
        self.assertIsNone(service._mirroring)

    # --- Miracast ---

    def _miracast(self):
        target = self._target('wfd', 'Den TV', protocol='miracast', port=7250)
        session = proto.MiracastSession(target)
        self.addCleanup(session.stop)
        return session

    def test_stopping_miracast_ends_its_listening_thread(self):
        session = self._miracast()
        outcome = []

        def connect():
            try:
                session.connect(timeout=1.5)
            except (TimeoutError, OSError) as err:
                outcome.append(err)

        thread = threading.Thread(target=connect, daemon=True)
        thread.start()
        self.assertTrue(self._until(lambda: session._thread is not None and session._thread.is_alive()))
        time.sleep(0.1)
        session.stop()
        self.assertFalse(session._thread.is_alive())
        thread.join(3)

    def test_a_miracast_sink_naming_no_real_port_gets_no_picture(self):
        for port in (0, 70000):
            with self.subTest(port=port), patch.object(casting_media.ScreenCastPipeline, 'start'), \
                    patch.object(proto, 'ScreenCastPipeline') as pipeline:
                session = self._miracast()
                events: list = []
                session.on_event = events.append
                there = socket.socket()
                self.addCleanup(there.close)
                session._rtsp_server = socket.create_server(('127.0.0.1', 0))
                there.connect(session._rtsp_server.getsockname())
                there.settimeout(2)
                reply = 'RTSP/1.0 200 OK\r\nCSeq: 1\r\n\r\n'
                body = f'wfd_client_rtp_ports: RTP/AVP/UDP;unicast {port} 0 mode=play\r\n'
                there.sendall((reply + 'OPTIONS * RTSP/1.0\r\nCSeq: 1\r\n\r\n'
                               f'RTSP/1.0 200 OK\r\nContent-Length: {len(body)}\r\n\r\n{body}'
                               + reply * 2 + 'SETUP x RTSP/1.0\r\nCSeq: 2\r\n\r\n'
                               'PLAY x RTSP/1.0\r\nCSeq: 3\r\n\r\n').encode())
                session.target.transport = 'lan'
                thread = threading.Thread(target=session._run_rtsp_server, daemon=True)
                thread.start()
                self.assertTrue(self._until(lambda: events))
                pipeline.assert_not_called()
                session.stop()
                thread.join(2)


class SameCastDeviceTests(unittest.TestCase):
    """A Google Cast device that proved who it was when a cast to it worked must
    prove it again, and nothing is sent to one that does not."""

    def setUp(self):
        home = tempfile.TemporaryDirectory()
        self.addCleanup(home.cleanup)
        self.home = Path(home.name)
        for change in (patch.dict(os.environ, {'XDG_CONFIG_HOME': f'{home.name}/config',
                                               'XDG_STATE_HOME': f'{home.name}/state'}),
                       patch.object(casting, 'screencast_encoder_label', return_value='Software (H.264)'),
                       patch.object(proto, 'CAST_AUTH_SECONDS', 0.5)):
            change.start()
            self.addCleanup(change.stop)
        self.svc = casting.CastingService(enabled=True, runtime_dir=self.home / 'run', start_socket=False)
        self.addCleanup(self.svc.shutdown)
        # Its certificate expired, as those of many working receivers did in March 2025.
        self.den = CastDevice(self.home, 'den', expired=True)

    def _tv(self, auth):
        """A receiver that answers as Den TV does, at its own address and with a TLS certificate of its own."""
        mock = MockGoogleTVServer(self.home, auth=auth)
        self.addCleanup(mock.stop)
        self.target = proto.CastTarget(id='cast:den', name='Den TV', protocol='googlecast', host='127.0.0.1',
                                       port=mock.port, transport='lan', category='tv')
        self.svc.register_targets([self.target])
        return mock

    def _cast(self, mock) -> str:
        """What the person is told: '' when the cast started."""
        self.assertTrue(self.svc.start_media_cast('cast:den', 'https://example.invalid/film.mp4'))
        deadline = time.monotonic() + 5
        while self.svc.snapshot()['session']['state'] == 'connecting' and time.monotonic() < deadline:
            time.sleep(0.02)
        said, self.said_where = self.svc.error, self.svc.error_target
        self.svc.stop()
        settle(self.svc)
        return said

    def _kept(self):
        return (self.svc.pairings.get('cast:den') or {}).get('castIdentity')

    def _asserts_nothing_sent(self, mock, said):
        self.assertEqual(said, 'This may not be the same TV as last time, so nothing was sent to it. If Den TV '
                               'was reset or replaced, choose Forget… for it in Settings → Casting, then cast again.')
        self.assertEqual(self.said_where, 'cast:den')
        self.assertEqual([m['payload'].get('type') for m in mock.received_messages if m['ns'] != proto.NS_HEARTBEAT],
                         ['CHALLENGE'])

    def test_the_same_tv_with_a_new_tls_certificate_is_cast_to(self):
        self.assertEqual(self._cast(self._tv(self.den.reply)), '')
        self.assertEqual(self._kept(), hashlib.sha256(self.den.der).hexdigest())
        again = self._tv(self.den.reply)
        self.assertEqual(self._cast(again), '')
        self.assertIn('LAUNCH', [m['payload'].get('type') for m in again.received_messages])

    def test_another_device_under_its_name_gets_nothing(self):
        self.assertEqual(self._cast(self._tv(self.den.reply)), '')
        kept = self._kept()
        other = CastDevice(self.home, 'other')
        impostor = self._tv(other.reply)                     # proves it is another device
        self._asserts_nothing_sent(impostor, self._cast(impostor))
        real = self._tv(self.den.reply)                      # passes on what the real one signs for its own connection
        relay = self._tv(lambda nonce, _tls: self.den.reply(nonce, real.tls_cert))
        self._asserts_nothing_sent(relay, self._cast(relay))
        silent = self._tv(None)                              # stopped answering the question
        self._asserts_nothing_sent(silent, self._cast(silent))
        refuses = self._tv(lambda *_: b'\x1a\x02\x08\x00')    # answers with an error
        self._asserts_nothing_sent(refuses, self._cast(refuses))
        self.assertEqual(self._kept(), kept)

        # Forget… for it, and the next device under that name is the one known.
        self.svc.forget_target('cast:den')
        self.assertEqual(self._cast(self._tv(other.reply)), '')
        self.assertEqual(self._kept(), hashlib.sha256(other.der).hexdigest())

    def test_a_device_that_never_proved_who_it_is_keeps_working(self):
        for _ in range(2):
            self.assertEqual(self._cast(self._tv(None)), '')
        self.assertIsNone(self.svc.pairings.get('cast:den'))


class CastingUnitTests(unittest.TestCase):
    def setUp(self):
        # The service keeps preferences and pairings under the home folder. These are not ours to read.
        home = tempfile.TemporaryDirectory()
        self.addCleanup(home.cleanup)
        elsewhere = patch.dict(os.environ, {'XDG_CONFIG_HOME': f'{home.name}/config',
                                            'XDG_STATE_HOME': f'{home.name}/state'})
        elsewhere.start()
        self.addCleanup(elsewhere.stop)
        # Nor is the compositor this test may have been started under: nothing here asks it what it encodes with.
        label = patch.object(casting, 'screencast_encoder_label', return_value='Software (H.264)')
        label.start()
        self.addCleanup(label.stop)

    def test_activities_say_pairing_until_something_is_on_the_tv(self):
        shown = {}

        class Activities:
            def set_local(self, _id, **row):
                shown.update(row)

            def drop_local(self, _id):
                shown.clear()

        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        svc = casting.CastingService(enabled=True, runtime_dir=Path(tmp.name), start_socket=False)
        self.addCleanup(svc.shutdown)
        svc.desktop = SimpleNamespace(activities=Activities())
        svc._session_info = {'state': 'pairing', 'status': 'Waiting for its code', 'targetName': 'Den TV',
                             'sourceMode': 'screen'}
        svc._sync_activities()
        self.assertEqual((shown['label'], shown['status']), ('Pairing with Den TV', 'Waiting for its code'))
        svc._session_info.update(state='casting', status='Casting')
        svc._sync_activities()
        self.assertEqual((shown['label'], shown['status']), ('Screen Cast', 'Casting to Den TV'))

    def test_a_device_shows_its_model_as_a_person_says_it(self):
        def shown(model, name='Den'):
            return proto.CastTarget(id='x', name=name, protocol='airplay2', host='192.0.2.9', port=7000,
                                    model=model).to_dict()['model']
        self.assertEqual(shown('AppleTV14,1'), 'Apple TV')
        self.assertEqual(shown('MacBookPro18,1', "Sam's Laptop"), 'MacBook Pro')
        self.assertEqual(shown('AudioAccessory5,1'), 'HomePod')
        self.assertEqual(shown('Gizmo9,9'), '')
        self.assertEqual(shown('AppleTV14,1', 'Living Room Apple TV'), '')
        self.assertEqual(shown('BRAVIA 4K UR3', 'Sony BRAVIA Google TV'), 'BRAVIA 4K UR3')
        self.assertEqual(shown(''), '')

    def test_crypto_primitives_and_hap_socket(self):
        # TLV8 fragmentation > 255 bytes
        big = os.urandom(600)
        enc = crypto.tlv8_encode([(crypto.TLV_PUBLIC_KEY, big), (crypto.TLV_STATE, b'\x03')])
        dec = crypto.tlv8_decode(enc)
        self.assertEqual(dec[crypto.TLV_PUBLIC_KEY], big)
        self.assertEqual(dec[crypto.TLV_STATE], b'\x03')

        # HKDF-SHA512
        k1 = crypto.hkdf_sha512(b'secret', b'salt', b'info', 32)
        self.assertEqual(len(k1), 32)
        self.assertEqual(k1, crypto.hkdf_sha512(b'secret', b'salt', b'info', 32))

        # 3072-bit SRP-6a SHA-512 round-trip + wrong PIN rejection
        cli = crypto.HAPSRPClient('Pair-Setup', '4829')
        srv = crypto.HAPSRPServer('Pair-Setup', '4829')
        m1 = cli.process_challenge(srv.salt, srv.public_key)
        m2 = srv.verify_client(cli.public_key, m1)
        self.assertTrue(cli.verify_server(m2))
        self.assertEqual(cli.session_key, srv.session_key)

        bad_cli = crypto.HAPSRPClient('Pair-Setup', '0000')
        bad_m1 = bad_cli.process_challenge(srv.salt, srv.public_key)
        with self.assertRaises(ValueError):
            srv.verify_client(bad_cli.public_key, bad_m1)

        # X25519 + Ed25519
        a_sk, a_pk = crypto.x25519_keypair()
        b_sk, b_pk = crypto.x25519_keypair()
        self.assertEqual(crypto.x25519_shared_secret(a_sk, b_pk), crypto.x25519_shared_secret(b_sk, a_pk))
        e_sk, e_pk = crypto.ed25519_keypair()
        sig = crypto.ed25519_sign(e_sk, b'lumenstep-cast')
        self.assertTrue(crypto.ed25519_verify(e_pk, b'lumenstep-cast', sig))
        self.assertFalse(crypto.ed25519_verify(e_pk, b'tampered', sig))

        # HAPEncryptedSocket >1024B HTTP + tamper reject
        a, b = socket.socketpair()
        self.addCleanup(a.close)
        self.addCleanup(b.close)
        cs = crypto.HAPEncryptedSocket(a, k1, is_server=False)
        ss = crypto.HAPEncryptedSocket(b, k1, is_server=True)
        payload = b'X' * 2500
        raw_http = f'POST /play HTTP/1.1\r\nContent-Length: {len(payload)}\r\n\r\n'.encode() + payload
        cs.sendall(raw_http)
        start, hdrs, body = ss.read_http_message()
        self.assertEqual(start, 'POST /play HTTP/1.1')
        self.assertEqual(body, payload)

        # Tamper a single ciphertext byte
        a.sendall(b'\x05\x00' + b'\xff' * 21)
        with self.assertRaises(Exception):
            ss.recv_decrypted()

    def test_google_cast_discovery_tls_media_and_controls(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            sample_mp4 = tmp_path / 'sample.mp4'
            sample_mp4.write_bytes(b'0123456789ABCDEF' * 16)

            # Pick free loopback UDP port for mDNS mock
            udp = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
            udp.bind(('127.0.0.1', 0))
            mdns_port = udp.getsockname()[1]
            udp.close()

            mock = MockGoogleTVServer(tmp_path, mdns_port=mdns_port)
            self.addCleanup(mock.stop)

            with patch.dict(os.environ, {'LUMEN_MDNS_PORT': str(mdns_port), 'LUMEN_MDNS_HOST': '127.0.0.1'}):
                found = proto.query_mdns_services(timeout=0.5)
            # Also verify encoder/decoder directly if multicast env ignores loopback override
            if not found:
                pkt = proto.encode_dns_service_response(
                    '_googlecast._tcp.local.',
                    'BRAVIA-4K-UR3-abcd',
                    'bravia.local.', '127.0.0.1', mock.port,
                    {'id': 'sony-bravia-1', 'fn': 'Sony BRAVIA Google TV', 'md': 'BRAVIA 4K UR3', 'ca': '5'},
                )
                found = proto.parse_mdns_records(proto.decode_dns_packet(pkt))
            gtv = next(t for t in found if t.protocol == 'googlecast')
            self.assertEqual(gtv.name, 'Sony BRAVIA Google TV')
            self.assertEqual(gtv.port, mock.port)

            srv = casting_media.CastMediaServer(local_ip='127.0.0.1', allowed_peer_ip='127.0.0.1')
            self.addCleanup(srv.close)
            url = srv.register_file(sample_mp4, content_type='video/mp4')

            # Reject wrong token with 403
            bad_url = url.replace(srv.token, 'wrong-token')
            with self.assertRaises(HTTPError) as ctx:
                urlopen(bad_url, timeout=2.0)
            self.assertEqual(ctx.exception.code, 403)

            # Reject non-allowlisted peer IP with 403
            srv.allowed_peers = frozenset({'192.0.2.99'})
            with self.assertRaises(HTTPError) as ctx2:
                urlopen(url, timeout=2.0)
            self.assertEqual(ctx2.exception.code, 403)
            srv.allowed_peers = frozenset({'127.0.0.1'})

            events: list[dict] = []
            sess = proto.GoogleCastSession(gtv, on_event=events.append)
            self.addCleanup(sess.stop)
            sess.connect(timeout=4.0)
            sess.load_media(url, 'video/mp4', title='Test Video', is_live=False)
            deadline = time.monotonic() + 3.0
            while time.monotonic() < deadline and not mock.fetched_bytes:
                time.sleep(0.05)
            self.assertEqual(mock.fetched_status, 206)
            self.assertEqual(mock.fetched_bytes, b'0123456789ABCDEF')

            sess.pause()
            sess.seek(12.5)
            sess.play()
            sess.set_volume(65, muted=False)
            time.sleep(0.3)
            types = [m['payload'].get('type') for m in mock.received_messages]
            for expected in ('PONG', 'LAUNCH', 'LOAD', 'PAUSE', 'SEEK', 'PLAY', 'SET_VOLUME'):
                self.assertIn(expected, types, types)

            # Verify live fMP4 pipeline header (ftyp)
            pipe = casting_media.ScreenCastPipeline(
                source_mode='screen', quality='720p30', include_audio=False,
                target_format='fmp4', test_pattern=True,
            )
            self.addCleanup(pipe.stop)
            live_url = srv.register_live_stream(lambda: pipe.start(stdout_pipe=True), route='live.mp4')
            with urlopen(live_url, timeout=5.0) as r:
                head = r.read(1024)
            self.assertIn(b'ftyp', head)

    def test_airplay2_transient_pin_verify_hls_and_photo(self):
        # 1. Transient pairing (3939) + HLS + /photo + /scrub + /rate
        mock = MockAppleTVServer(require_pin=False)
        self.addCleanup(mock.stop)
        target = proto.CastTarget(
            id='atv-1', name='Living Room Apple TV', protocol='airplay2',
            host='127.0.0.1', port=mock.port, model='AppleTV14,1',
        )
        sess = proto.AirPlay2Session(target)
        self.addCleanup(sess.stop)
        sess.connect(timeout=4.0)
        with tempfile.TemporaryDirectory() as tmp:
            hls_dir = Path(tmp)
            pipe = casting_media.ScreenCastPipeline(
                source_mode='screen', quality='720p30', include_audio=False,
                target_format='hls', hls_dir=hls_dir, test_pattern=True,
            )
            self.addCleanup(pipe.stop)
            pipe.start(stdout_pipe=False)
            pipe.wait_for_hls(timeout=8.0)
            srv = casting_media.CastMediaServer(local_ip='127.0.0.1', allowed_peer_ip='127.0.0.1')
            self.addCleanup(srv.close)
            hls_url = srv.register_hls_dir(hls_dir, 'live.m3u8')
            sess.load_media(hls_url, 'application/vnd.apple.mpegurl')
            self.assertIn(b'#EXTM3U', mock.fetched_hls)
            self.assertTrue(len(mock.fetched_ts) > 0)
            pipe.stop()

        sess.load_media('', 'image/jpeg', image_bytes=b'\xff\xd8\xff\xe0MOCKJPEG')
        sess.pause()
        sess.play()
        sess.seek(33.5)
        self.assertAlmostEqual(sess.poll_position() or 0.0, 33.5)
        paths = [p for _, p, _ in mock.requests]
        for expected in ('/info', '/pair-setup', '/play', '/photo', '/rate?value=0.000000',
                         '/rate?value=1.000000', '/scrub?position=33.500000'):
            self.assertIn(expected, paths, paths)
        sess.stop()

        # 2. PIN-required AirPlay 2 pairing (M1-M6) -> save creds -> reconnect via /pair-verify
        mock_pin = MockAppleTVServer(require_pin=True, pin='4829')
        self.addCleanup(mock_pin.stop)
        saved: dict = {}
        pin_target = proto.CastTarget(
            id='atv-pin', name='Bedroom Apple TV', protocol='airplay2',
            host='127.0.0.1', port=mock_pin.port, requires_pin=True,
        )
        s1 = proto.AirPlay2Session(pin_target, on_save_pairing=saved.update)
        with self.assertRaises(proto.PairingRequiredError):
            s1.connect(timeout=4.0)
        s1.begin_pin_pairing()
        self.assertTrue(mock_pin.pin_started)
        creds = s1.complete_pin_pairing('4829')
        self.assertIn('accessory_ltpk', creds)
        s1.stop()

        s2 = proto.AirPlay2Session(pin_target, pairing_creds=saved)
        self.addCleanup(s2.stop)
        s2.connect(timeout=4.0)
        self.assertIn('/pair-verify', [p for _, p, _ in mock_pin.requests])

    def test_an_airplay_device_that_announces_itself_twice_is_listed_once(self):
        # A Mac, as one announced itself: colons in one address and none in the other.
        def announced(service, instance, txt):
            return proto.parse_mdns_records(proto.decode_dns_packet(proto.encode_dns_service_response(
                f'{service}._tcp.local.', instance, 'mac.local.', '192.0.2.6', 7000, txt)))
        screen = announced('_airplay', 'Sample’s MacBook Pro', {
            'deviceid': 'AA:BB:CC:DD:EE:02', 'model': 'MacBookPro18,1', 'flags': '0x204', 'act': '2',
            'features': '0x4A7FCFD5,0x38174FDE'})
        speaker = announced('_raop', 'AABBCCDDEE02@Sample’s MacBook Pro', {'am': 'MacBookPro18,1'})
        other = announced('_raop', 'AABBCCDDEE03@Kitchen', {'am': 'Speaker1,1'})
        self.assertEqual([len(screen), len(speaker), len(other)], [1, 1, 1])
        with tempfile.TemporaryDirectory() as tmp:
            # In either order, also when the two are heard in different scans.
            for order in ([screen + speaker + other], [speaker + other + screen],
                          [speaker, other, screen], [screen, other, speaker]):
                svc = casting.CastingService(enabled=True, runtime_dir=Path(tmp) / 'cast', start_socket=False)
                self.addCleanup(svc.shutdown)
                for heard in order:
                    svc.register_targets(heard)
                self.assertEqual({d['id'] for d in svc.snapshot()['devices']},
                                 {'airplay:AA:BB:CC:DD:EE:02', 'raop:AABBCCDDEE03'})

    def test_no_code_is_asked_for_when_an_airplay_device_shows_none(self):
        with tempfile.TemporaryDirectory() as tmp:
            asked = []
            svc = casting.CastingService(enabled=True, runtime_dir=Path(tmp) / 'cast', start_socket=False)
            svc.on_pairing = asked.append
            self.addCleanup(svc.shutdown)

            def refused(model, status, act, features=0):
                mock = MockAppleTVServer(require_pin=True, code_status=status)
                self.addCleanup(mock.stop)
                svc.register_targets([proto.CastTarget(
                    id='airplay:1', name='Sample', protocol='airplay2', host='127.0.0.1', port=mock.port,
                    model=model, requires_pin=True, features=features)])
                act('airplay:1')
                deadline = time.monotonic() + 8.0
                while time.monotonic() < deadline and not svc.error:
                    time.sleep(0.02)
                self._wait_state(svc, 'idle')
                snap = svc.snapshot()
                self.assertIsNone(snap['pairingRequest'])
                self.assertEqual(snap['errorTarget'], 'airplay:1')
                self.assertEqual(snap['note'], '')
                self.assertIn('/pair-pin-start', [path for _, path, _ in mock.requests])
                return snap['error']

            # A Mac that takes only its owner's devices, from Pair and from Cast.
            photo = Path(tmp) / 'photo.jpg'
            photo.write_bytes(b'JPEG')
            for features in (0, airplay_receiver.MAC_FEATURES):
                self.assertIn('Same Network', refused('MacBookPro18,1', 403, svc.pair_target, features))
            for act in (svc.pair_target, lambda tid: svc.start_media_cast(tid, str(photo), content_type='image/jpeg')):
                self.assertIn('set “Allow AirPlay for” to “Anyone on the Same Network”',
                              refused('MacBookPro18,1', 403, act))
            self.assertIn('AirPlay settings', refused('AppleTV14,1', 403, svc.pair_target))
            # One that says it takes others is not told to.
            self.assertNotIn('Same Network', proto.no_code_reason(proto.CastTarget(
                id='airplay:2', name='Sample', protocol='airplay2', host='', port=0, model='MacBookPro18,1',
                txt={'act': '0'}), 403))
            self.assertEqual(refused('AppleTV14,1', 500, svc.pair_target), 'Sample did not show a code. Try again.')
            self.assertEqual(asked, [])
            # The next thing said is not about that device.
            svc.error = 'Could not resolve that TV address.'
            self.assertEqual(svc.snapshot()['errorTarget'], '')

    def test_miracast_mice_rtsp_rtp_and_wifi_p2p(self):
        mock = MockMiracastSink()
        self.addCleanup(mock.stop)
        target = proto.CastTarget(
            id='mice-1', name='Office Miracast TV', protocol='miracast',
            host='127.0.0.1', port=mock.mice_port, transport='mice',
        )
        sess = proto.MiracastSession(target, quality='720p30', include_audio=False, test_pattern=True)
        sess.connect(timeout=8.0)
        deadline = time.monotonic() + 5.0
        while time.monotonic() < deadline and not mock.rtp_packets:
            time.sleep(0.05)
        self.assertTrue(mock.mice_messages and mock.mice_messages[0]['command'] == proto.MICE_CMD_SOURCE_READY)
        self.assertIn('friendly_name', mock.mice_messages[0])
        self.assertIn('rtsp_port', mock.mice_messages[0])
        for st in ('M1:OPTIONS', 'M2:200', 'M3:GET_PARAMETER', 'M4:SET_PARAMETER', 'M5:SETUP', 'M6:200', 'M7:200'):
            self.assertIn(st, mock.rtsp_stages, mock.rtsp_stages)
        self.assertTrue(len(mock.rtp_packets) > 0)
        # Verify RTP header PT=33 (MPEG-TS) and/or MPEG-TS sync byte 0x47
        first = mock.rtp_packets[0]
        self.assertEqual(first[1] & 0x7F, 33)
        self.assertEqual(first[12], 0x47)
        sess.stop()
        time.sleep(0.3)
        cmds = [m['command'] for m in mock.mice_messages]
        self.assertIn(proto.MICE_CMD_STOP_PROJECTION, cmds)
        self.assertIn('TEARDOWN', mock.rtsp_stages)

        # Wi-Fi Direct NM D-Bus discovery + activation + teardown cleanup
        bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
        nm_mock = MockNMWifiP2PServer(bus)
        self.addCleanup(nm_mock.stop)
        with patch.dict(os.environ, {'LUMEN_NM_BUS': 'session'}):
            sinks = proto.discover_wifi_p2p_sinks(start_find=True)
            self.assertTrue(nm_mock.start_find_called)
            self.assertEqual(len(sinks), 1)
            self.assertEqual(sinks[0].name, 'Conference Room TV')
            self.assertEqual(sinks[0].transport, 'wifi-p2p')
            p2p_sess = proto.MiracastSession(sinks[0], quality='720p30', include_audio=False, test_pattern=True)
            p2p_sess._start_p2p_if_needed()
            self.assertIsNotNone(nm_mock.activated_settings)

            # Only the direct link is offered the screen, and only what is on it gets any.
            offering = threading.Thread(target=lambda: self.assertRaises(TimeoutError, p2p_sess.connect, 3.0), daemon=True)
            offering.start()
            deadline = time.monotonic() + 5
            while not p2p_sess._rtsp_port and time.monotonic() < deadline:
                time.sleep(0.02)
            self.assertEqual(p2p_sess._rtsp_server.getsockname()[0], '127.0.0.2')
            for source, answer in (('127.0.1.9', b''), ('127.0.0.9', b'OPTIONS')):
                with socket.create_connection(('127.0.0.2', p2p_sess._rtsp_port), 2, (source, 0)) as sink:
                    sink.settimeout(2)
                    self.assertEqual(sink.recv(7), answer)
            offering.join(8)
            self.assertTrue(nm_mock.deactivated)
            self.assertTrue(nm_mock.deleted)

    def _wait_state(self, svc, state: str, timeout: float = 10.0) -> None:
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline and svc.snapshot()['session'].get('state') != state:
            time.sleep(0.05)
        self.assertEqual(svc.snapshot()['session'].get('state'), state,
                         msg=f"error={svc.error!r} session={svc.snapshot()['session']!r}")

    def _wait_code_asked(self, svc) -> dict:
        self._wait(lambda: svc.snapshot()['pairingRequest'] or svc.error, svc)
        request = svc.snapshot()['pairingRequest']
        self.assertIsNotNone(request, svc.error)
        return request

    def _wait(self, condition, svc, timeout: float = 10.0) -> None:
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline and not condition():
            time.sleep(0.02)
        self.assertTrue(condition(), svc.snapshot())

    def test_google_cast_mirrors_the_screen_as_chrome_does(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            mock = MockGoogleTVServer(tmp_path)
            self.addCleanup(mock.stop)
            program = tmp_path / 'capture.py'
            program.write_text(CAPTURE_PROGRAM)
            log = tmp_path / 'capture.log'
            log.touch()
            asked = []

            def command(video, **where):
                asked.append((video, where))
                return [sys.executable, '-B', str(program), str(log), '300,5000,40000', str(video[2]), '0']

            desk = type('Desktop', (), {})()
            priv_ctrl = privacy.PrivacyController(desk, backend=privacy.SystemProbeBackend(runtime_dir=tmp_path / 'priv'))
            desk.privacy = priv_ctrl
            self.addCleanup(priv_ctrl.shutdown)
            svc = casting.CastingService(enabled=True, desktop=desk, runtime_dir=tmp_path / 'cast', start_socket=False)
            self.addCleanup(svc.shutdown)
            svc.register_targets([proto.CastTarget(
                id='sony-1', name='Sony BRAVIA Google TV', protocol='googlecast',
                host='127.0.0.1', port=mock.port, model='BRAVIA 4K',
            )])

            with patch.object(casting, 'screencast_command', command), \
                 patch.object(casting, 'probe_screencast', return_value=(1728, 1080, 'h264_vaapi', '/dev/dri/renderD129')), \
                 patch.object(casting, 'pulse_monitor_available', return_value=False):
                self.assertTrue(svc.start_screen_cast('sony-1', source_mode='window', region=(10, 20, 800, 600)))
                self._wait_state(svc, 'casting')

                # It asked for the mirroring app and offered what the capture will send.
                launched = [m['payload']['appId'] for m in mock.received_messages if m['payload'].get('type') == 'LAUNCH']
                self.assertEqual(launched, [cast_streaming.MIRRORING_APP_ID])
                self.assertEqual(asked, [((1920, 1080, 30, 4000000),
                                          {'source_mode': 'window', 'output_name': '', 'region': (10, 20, 800, 600)})])
                self.assertEqual(mock.offer['offer']['castMode'], 'mirroring')
                offered = mock.offer['offer']['supportedStreams']
                self.assertEqual([o['type'] for o in offered], ['video_source'])
                self.assertEqual((offered[0]['codecName'], offered[0]['resolutions'], offered[0]['maxFrameRate'],
                                  offered[0]['maxBitRate'], offered[0]['targetDelay']),
                                 ('h264', [{'width': 1728, 'height': 1080}], '30', 4000000, 400))

                # Frames arrive whole and decrypt, each soon after it was captured.
                video = mock.receiver.stream('video')
                deadline = time.monotonic() + 5.0
                while time.monotonic() < deadline and len(video.frames) < 30:
                    time.sleep(0.05)
                seen = [read_frame(f['data']) for f in video.frames]
                self.assertGreaterEqual(len(seen), 30)
                self.assertEqual([n for n, _, _ in seen], list(range(len(seen))))
                delays = sorted(f['at'] - captured for f, (_, _, captured) in zip(video.frames, seen))
                self.assertLess(delays[len(delays) // 2], 0.05, delays)
                settle(svc)
                self.assertTrue(priv_ctrl.snapshot().get('screen_sharing'))
                # The keys went down a pipe, not onto a command line.
                sender = svc._mirroring.proc
                self.assertNotIn(offered[0]['aesKey'], Path(f'/proc/{sender.pid}/cmdline').read_text())

                # Someone starts another app with the TV's remote: the cast ends here too.
                mock.take_over()
                self._wait_state(svc, 'idle', 5.0)
                self.assertEqual(svc.error, '')
                settle(svc)
                self.assertFalse(priv_ctrl.snapshot().get('screen_sharing'))
                self.assertIsNotNone(sender.poll())
                self.assertIn('end', log.read_text().split())

                # Capture ends under a running cast: the cast ends and says why.
                self.assertTrue(svc.start_screen_cast('sony-1'))
                self._wait_state(svc, 'casting')
                subprocess.run(['pkill', '-P', str(svc._mirroring.proc.pid)], check=True)
                self._wait_state(svc, 'idle', 5.0)
                self.assertEqual(svc.error, 'Screen capture stopped.')
                settle(svc)
                self.assertFalse(priv_ctrl.snapshot().get('screen_sharing'))

    def test_google_cast_plays_the_screen_as_video_where_it_cannot_mirror(self):
        # H.264 as the capture helper would write it at a steady rate.
        steady = ['ffmpeg', '-hide_banner', '-loglevel', 'error', '-nostdin', '-re', '-f', 'lavfi',
                  '-i', 'testsrc2=size=320x180:rate=30', '-c:v', 'libx264', '-preset', 'ultrafast',
                  '-tune', 'zerolatency', '-g', '15', '-f', 'h264', '-']
        for name, refusal in (('no mirroring app', dict(mirroring=False)), ('no H.264 there', dict(h264=False))):
            with self.subTest(name), tempfile.TemporaryDirectory() as tmp:
                tmp_path = Path(tmp)
                mock = MockGoogleTVServer(tmp_path, **refusal)
                self.addCleanup(mock.stop)
                svc = casting.CastingService(enabled=True, runtime_dir=tmp_path / 'cast', start_socket=False)
                self.addCleanup(svc.shutdown)
                svc.register_targets([proto.CastTarget(
                    id='tv-1', name='Hall TV', protocol='googlecast', host='127.0.0.1', port=mock.port,
                )])
                with patch.object(casting, 'screencast_command', lambda video, **where: ['true']), \
                     patch.object(casting, 'probe_screencast', return_value=(1280, 720, 'libx264', '-')), \
                     patch.object(casting, 'pulse_monitor_available', return_value=False), \
                     patch.object(casting_media, 'pulse_monitor_available', return_value=False), \
                     patch.object(casting_media, 'screencast_command', lambda video, **where: steady):
                    self.assertTrue(svc.start_screen_cast('tv-1'))
                    self._wait_state(svc, 'casting')
                    launched = [m['payload']['appId'] for m in mock.received_messages
                                if m['payload'].get('type') == 'LAUNCH']
                    self.assertEqual(launched, [cast_streaming.MIRRORING_APP_ID, proto.DEFAULT_MEDIA_RECEIVER_ID])
                    self.assertIn('a few seconds behind', svc.snapshot()['note'])
                    self.assertIsNone(svc._mirroring)
                    deadline = time.monotonic() + 8.0
                    while time.monotonic() < deadline and not mock.live_prefix:
                        time.sleep(0.05)
                    self.assertIn(b'ftyp', mock.live_prefix)
                    svc.stop()
                    self.assertEqual(svc.snapshot()['session']['state'], 'idle')

    def test_airplay_mirrors_the_screen_to_a_receiver_of_the_original_kind(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            receiver = airplay_receiver.StandInReceiver()
            self.addCleanup(receiver.close)
            log = tmp_path / 'capture.log'
            asked = []

            def command(video, **where):
                asked.append((video, where))
                return airplay_receiver.capture_command(log)

            desk = type('Desktop', (), {})()
            priv_ctrl = privacy.PrivacyController(desk, backend=privacy.SystemProbeBackend(runtime_dir=tmp_path / 'priv'))
            desk.privacy = priv_ctrl
            self.addCleanup(priv_ctrl.shutdown)
            svc = casting.CastingService(enabled=True, desktop=desk, runtime_dir=tmp_path / 'cast', start_socket=False)
            self.addCleanup(svc.shutdown)
            svc.register_targets([proto.CastTarget(
                id='uxplay-1', name='Den Projector', protocol='airplay2', host='127.0.0.1', port=receiver.port,
            )])

            with patch.object(casting, 'screencast_command', command), \
                 patch.object(casting, 'probe_screencast', return_value=(1728, 1080, 'h264_vaapi', '/dev/dri/renderD129')), \
                 patch.object(svc, '_apply_local_mute') as muted:
                self.assertTrue(svc.start_screen_cast('uxplay-1', source_mode='screen', include_audio=True))
                self._wait_state(svc, 'casting')
                self.assertEqual(asked, [((1920, 1080, 30, 4000000),
                                          {'source_mode': 'screen', 'output_name': '', 'region': None})])
                self.assertTrue(receiver.paired)
                self.assertTrue(receiver.wait_for(lambda: len(receiver.frames) >= 30))
                frames = receiver.frames
                self.assertTrue(all(frame['whole'] for frame in frames))
                self.assertEqual([frame['number'] for frame in frames], list(range(len(frames))))
                delays = sorted(frame['arrived'] - frame['captured'] for frame in frames)
                self.assertLess(delays[len(delays) // 2], 0.05, delays)
                self.assertEqual(receiver.configs[0]['size'], (1728.0, 1080.0))
                settle(svc)
                self.assertTrue(priv_ctrl.snapshot().get('screen_sharing'))
                # Nothing here can be listened to, as in a session with no sound server. Only
                # the picture travels, so this computer keeps playing its sound, and says so.
                muted.assert_not_called()
                self.assertEqual(svc.snapshot()['note'], 'Sound stays on this computer while Den Projector shows the screen.')
                self.assertNotIn('/play', ' '.join(receiver.requests))

                # Stopping tells the receiver, and ends the capture.
                sender = svc._mirroring.proc
                svc.stop()
                self.assertTrue(receiver.torn_down.wait(3.0))
                settle(svc)
                self.assertIsNotNone(sender.poll())
                settle(svc)
                self.assertFalse(priv_ctrl.snapshot().get('screen_sharing'))

            # The receiver goes away under a running cast: the cast ends and says why.
            receiver = airplay_receiver.StandInReceiver()
            self.addCleanup(receiver.close)
            svc.register_targets([proto.CastTarget(
                id='uxplay-2', name='Den Projector', protocol='airplay2', host='127.0.0.1', port=receiver.port,
            )])
            with patch.object(casting, 'screencast_command', command), \
                 patch.object(casting, 'probe_screencast', return_value=(1728, 1080, 'h264_vaapi', '/dev/dri/renderD129')):
                self.assertTrue(svc.start_screen_cast('uxplay-2', include_audio=False))
                self._wait_state(svc, 'casting')
                self.assertEqual(svc.snapshot()['note'], '')
                receiver.hang_up()
                self._wait_state(svc, 'idle', 5.0)
                self.assertIn(svc.error, ('The TV closed the picture.', 'The TV ended the session.'))
                settle(svc)
                self.assertFalse(priv_ctrl.snapshot().get('screen_sharing'))

    def test_airplay_mirrors_to_a_television_once_its_code_is_typed(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            television = airplay_receiver.StandInTelevision(code='4826')
            self.addCleanup(television.close)
            svc = casting.CastingService(enabled=True, runtime_dir=tmp_path / 'cast', start_socket=False)
            self.addCleanup(svc.shutdown)
            target = proto.CastTarget(id='tv-1', name='Living Room TV', protocol='airplay2', host='127.0.0.1',
                                      port=television.port, features=airplay_receiver.TV_FEATURES, requires_pin=True)
            svc.register_targets([target])

            def cast():
                self.assertTrue(svc.start_screen_cast('tv-1', source_mode='screen', include_audio=True))

            def typed(code: str, accepted: bool = True) -> None:
                request = svc.snapshot()['pairingRequest']
                self.assertEqual((request['kind'], request['deviceName']), ('pin', 'Living Room TV'))
                svc.reply_pairing(request['id'], accepted, code)

            with patch.object(casting, 'screencast_command',
                              lambda video, **where: airplay_receiver.capture_command(tmp_path / 'capture.log')), \
                 patch.object(casting, 'probe_screencast', return_value=(1728, 1080, 'h264_vaapi', '/dev/dri/renderD129')):
                # The first time, the television shows its code and nothing is sent to it yet.
                cast()
                self._wait_code_asked(svc)
                self.assertTrue(television.showing_code)
                self.assertEqual(television.picture, {})
                typed('0000')
                self._wait_state(svc, 'idle')
                self.assertEqual(svc.error, 'That is not the code on Living Room TV.')
                self.assertEqual(svc.pairings.paired_ids(), set())

                # Dismissing the question ends it there.
                cast()
                self._wait_code_asked(svc)
                typed('', accepted=False)
                self._wait_state(svc, 'idle')
                self.assertEqual(television.controllers, {})

                # With the code, the screen follows without another step.
                cast()
                self._wait_code_asked(svc)
                typed('4826')
                self._wait_state(svc, 'casting', 12.0)
                self.assertEqual(svc.pairings.paired_ids(), {'tv-1'})
                self.assertEqual(svc.pairings.get('tv-1')['accessory_ltpk'], television.identity_key)
                self.assertTrue(target.paired)
                self.assertTrue(television.wait_for(lambda: len(television.frames) >= 30))
                self.assertTrue(all(frame['whole'] for frame in television.frames))
                self.assertEqual(television.configs[0]['size'], (1728.0, 1080.0))
                self.assertEqual(svc.snapshot()['note'], 'Sound stays on this computer while Living Room TV shows the screen.')
                self.assertNotIn('/play', ' '.join(television.requests))
                svc.stop()
                self.assertTrue(television.torn_down.wait(3.0))

                # From then on it asks nothing.
                asked = len(television.requests)
                seen = len(television.frames)
                cast()
                self._wait_state(svc, 'casting', 12.0)
                self.assertIsNone(svc.snapshot()['pairingRequest'])
                self.assertTrue(television.wait_for(lambda: len(television.frames) >= seen + 30))
                self.assertEqual(television.requests[asked:asked + 3], ['GET /info', 'POST /pair-verify', 'POST /pair-verify'])
                svc.stop()
                self._wait_state(svc, 'idle')

                # A television that was reset no longer knows this computer: it shows a code
                # again, and what was kept for it stays until that code replaces it, so
                # another device that takes its name cannot make this computer forget it.
                television.controllers.clear()
                television.showing_code = False
                cast()
                self._wait_code_asked(svc)
                self.assertTrue(television.showing_code)
                self.assertEqual(svc.pairings.paired_ids(), {'tv-1'})
                typed('', accepted=False)
                self._wait_state(svc, 'idle')
                self.assertEqual(television.controllers, {})

            # Pairing from the television's own row, with nothing to cast yet.
            svc.pair_target('tv-1')
            self.assertTrue(television.wait_for(lambda: svc.snapshot()['pairingRequest'] is not None))
            typed('4826')
            self.assertTrue(television.wait_for(lambda: len(television.controllers) == 1))
            self.assertTrue(television.wait_for(lambda: svc.snapshot()['note'] == 'Paired with Living Room TV.'))
            svc._pool.shutdown(wait=True)           # it writes its state to the folder that goes now

    def test_a_mac_that_asks_its_owner_is_waited_for_until_somebody_gives_up(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            asked = []
            svc = casting.CastingService(enabled=True, runtime_dir=tmp_path / 'cast', start_socket=False)
            svc.on_pairing = asked.append
            self.addCleanup(svc.shutdown)
            hint = 'If Studio Mac asks whether to allow this computer, accept it there. Its code comes next.'

            def mac() -> airplay_receiver.StandInTelevision:
                receiver = airplay_receiver.StandInTelevision(code='4826', features=airplay_receiver.MAC_FEATURES)
                self.addCleanup(receiver.close)
                receiver.allowed.clear()
                svc.register_targets([proto.CastTarget(
                    id='mac-1', name='Studio Mac', protocol='airplay2', host='127.0.0.1', port=receiver.port,
                    model='MacBookPro18,1', features=airplay_receiver.MAC_FEATURES)])
                return receiver

            def device() -> dict:
                return svc.snapshot()['devices'][0]

            # Pair, from the device's row. A cast to somewhere else goes on meanwhile.
            elsewhere = svc._session_info = {'state': 'casting', 'targetId': 'tv-2', 'targetName': 'TV'}
            receiver = mac()
            svc.pair_target('mac-1')
            self.assertTrue(device()['pairing'])                # from the moment it is pressed
            self.assertTrue(receiver.asked.wait(5.0))
            snap = svc.snapshot()
            self.assertEqual((snap['note'], snap['noteTarget']), (hint, 'mac-1'))
            self.assertIsNone(snap['pairingRequest'])
            svc.cancel_pairing()
            self.assertFalse(device()['pairing'])
            self.assertEqual(svc.snapshot()['note'], '')
            receiver.allowed.set()                              # accepted there after all: nothing asks for a code here
            # More than there are threads to wait, each given up for the next.
            for _ in range(6):
                receiver = mac()
                svc.pair_target('mac-1')
                self.assertTrue(receiver.asked.wait(5.0))
            self.assertIsNone(svc.snapshot()['pairingRequest'])
            receiver.allowed.set()
            request = self._wait_code_asked(svc)
            self.assertEqual(svc.snapshot()['note'], '')
            svc.reply_pairing(request['id'], False)
            self.assertFalse(device()['pairing'])
            self.assertIs(svc._session_info, elsewhere)
            self.assertEqual(svc.error, '')
            svc.stop()

            # Cast, which has to wait for the same thing.
            with patch.object(casting, 'screencast_command',
                              lambda video, **where: airplay_receiver.capture_command(tmp_path / 'capture.log')), \
                 patch.object(casting, 'probe_screencast', return_value=(1728, 1080, 'h264_vaapi', '/dev/dri/renderD129')):
                receiver = mac()
                told = len(asked)
                svc.start_screen_cast('mac-1', source_mode='screen')
                self.assertTrue(receiver.asked.wait(8.0))
                session = svc.snapshot()['session']
                self.assertEqual((session['state'], session['status'], session['hint']), ('pairing', 'Pairing…', hint))
                self.assertFalse(device()['pairing'])           # the cast is what is given up there
                svc.stop()
                self.assertEqual(svc.snapshot()['session'], {'state': 'idle'})
                receiver.allowed.set()
                time.sleep(0.5)
                self.assertEqual(svc.snapshot()['session'], {'state': 'idle'})
                self.assertIsNone(svc.snapshot()['pairingRequest'])
                self.assertEqual((svc.error, len(asked)), ('', told))
                self.assertEqual(receiver.picture, {})

                # Accepted there, the code is asked for here, and Stop takes that away too.
                for _ in range(2):
                    receiver = mac()
                    receiver.allowed.set()
                    svc.start_screen_cast('mac-1', source_mode='screen')
                    request = self._wait_code_asked(svc)
                    self.assertEqual(svc.snapshot()['session']['status'], 'Waiting for its code')
                    self.assertEqual(svc.snapshot()['note'], '')
                    if _ == 0:
                        svc.stop()
                        self.assertIsNone(svc.snapshot()['pairingRequest'])
                        svc.reply_pairing(request['id'], True, '4826')      # too late
                        self.assertEqual(receiver.controllers, {})
                svc.reply_pairing(request['id'], True, '4826')
                self._wait_state(svc, 'casting', 12.0)
                self.assertEqual(svc.snapshot()['session']['status'], 'Casting')
                self.assertTrue(receiver.wait_for(lambda: len(receiver.frames) >= 10))
                svc.stop()

                # It asks before a later cast too, for which there is no code.
                accept = 'Studio Mac is asking whether to allow this computer. Accept it there.'
                receiver.cast_allowed = None
                for answer in ('given up', False, True):
                    receiver.cast_allowed = None
                    svc.start_screen_cast('mac-1', source_mode='screen')
                    self._wait(lambda: svc.snapshot()['session'].get('hint'), svc)
                    snap = svc.snapshot()
                    self.assertEqual((snap['session']['state'], snap['session']['status'], snap['session']['hint']),
                                     ('connecting', 'Waiting to be accepted', accept))
                    self.assertEqual((snap['note'], snap['noteTarget']), (accept, 'mac-1'))
                    if answer == 'given up':
                        began = time.monotonic()
                        svc.stop()
                        self.assertLess(time.monotonic() - began, 1.0)      # the shell does not wait for the Mac
                        self.assertEqual((svc.error, svc.note), ('', ''))
                        self.assertEqual(svc.snapshot()['session'], {'state': 'idle'})
                    receiver.cast_allowed = answer is True
                    if answer == 'given up':
                        time.sleep(0.5)                                     # its own question ends before the next
                    if answer is False:
                        self._wait_state(svc, 'idle')
                        self.assertEqual((svc.error, svc.error_target),
                                         ('This computer was not accepted on Studio Mac. Try again, and accept it there.', 'mac-1'))
                        self.assertEqual(svc.note, '')
                        self.assertEqual(svc.pairings.paired_ids(), {'mac-1'})
                self._wait_state(svc, 'casting', 12.0)
                self.assertFalse(svc.snapshot()['session'].get('hint'))
                self.assertNotIn('Accept', svc.note)
                svc.stop()

    def test_airplay_sends_a_television_what_plays_on_this_computer(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            # One that takes ALAC, which needs no encoder to be installed: the service does
            # the same for either form of sound.
            television = airplay_receiver.StandInTelevision(sound_formats=airplay_receiver.am.SOUND_ALAC)
            self.addCleanup(television.close)
            svc = casting.CastingService(enabled=True, runtime_dir=tmp_path / 'cast', start_socket=False)
            self.addCleanup(svc.shutdown)
            svc.register_targets([proto.CastTarget(id='tv-1', name='Living Room TV', protocol='airplay2',
                                                   host='127.0.0.1', port=television.port,
                                                   features=airplay_receiver.TV_FEATURES)])
            playing = {'limit': 0}

            def sound():
                return airplay_receiver.sound_command(tmp_path / 'sound.log', **playing)

            with patch.object(casting, 'screencast_command',
                              lambda video, **where: airplay_receiver.capture_command(tmp_path / 'capture.log')), \
                 patch.object(casting, 'probe_screencast', return_value=(1728, 1080, 'h264_vaapi', '/dev/dri/renderD129')), \
                 patch.object(casting, 'pulse_monitor_available', return_value=True), \
                 patch.object(casting.airplay_mirroring, 'sound_capture_command', sound), \
                 patch.object(svc, '_apply_local_mute') as muted, \
                 patch.object(svc, '_restore_local_mute') as restored:
                # Sound goes with the picture, so there is nothing to say about it, and
                # this computer's speakers are the person's setting to quieten.
                self.assertTrue(svc.start_screen_cast('tv-1', source_mode='screen', include_audio=True))
                self._wait_state(svc, 'casting', 12.0)
                self.assertTrue(television.wait_for(lambda: len(television.sound_packets) >= 60))
                self.assertTrue(all(packet['pcm'] for packet in television.sound_packets))
                self.assertEqual(svc.snapshot()['note'], '')
                muted.assert_called_once()
                svc.stop()
                self.assertTrue(television.torn_down.wait(3.0))

                # Asked for the picture alone, nothing is listened to and nothing is sent.
                heard = len(television.sound_packets)
                (tmp_path / 'sound.log').unlink()
                self.assertTrue(svc.start_screen_cast('tv-1', source_mode='screen', include_audio=False))
                self._wait_state(svc, 'casting', 12.0)
                seen = len(television.frames)
                self.assertTrue(television.wait_for(lambda: len(television.frames) >= seen + 30))
                self.assertEqual((len(television.sound_packets), svc.snapshot()['note']), (heard, ''))
                self.assertFalse((tmp_path / 'sound.log').exists())
                muted.assert_called_once()
                svc.stop()
                self._wait_state(svc, 'idle')

                # What plays here stops being heard under a running cast: the picture
                # goes on, Settings says where the sound is, and the speakers come back.
                playing['limit'] = 22050
                self.assertTrue(svc.start_screen_cast('tv-1', source_mode='screen', include_audio=True))
                settle(svc)
                restored.reset_mock()                           # starting a cast ends the one before it
                self._wait_state(svc, 'casting', 12.0)
                self.assertTrue(television.wait_for(
                    lambda: svc.snapshot()['note'] == 'Sound stays on this computer while Living Room TV shows the screen.'))
                restored.assert_called_once()
                self.assertEqual(svc.snapshot()['session']['state'], 'casting')

    def test_airplay_plays_the_screen_as_video_where_it_cannot_mirror(self):
        # One of Apple's that pairs with its code, and then refuses the mirrored screen.
        steady = ['ffmpeg', '-hide_banner', '-loglevel', 'error', '-nostdin', '-re', '-f', 'lavfi',
                  '-i', 'testsrc2=size=320x180:rate=30', '-c:v', 'libx264', '-preset', 'ultrafast',
                  '-tune', 'zerolatency', '-g', '15', '-f', 'h264', '-']
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            mock = MockAppleTVServer(require_pin=True, pin='4829')
            self.addCleanup(mock.stop)
            svc = casting.CastingService(enabled=True, runtime_dir=tmp_path / 'cast', start_socket=False)
            self.addCleanup(svc.shutdown)
            svc.register_targets([proto.CastTarget(
                id='atv-1', name='Living Room Apple TV', protocol='airplay2', host='127.0.0.1', port=mock.port,
            )])
            with patch.object(casting, 'screencast_command', lambda video, **where: ['true']), \
                 patch.object(casting, 'probe_screencast', return_value=(1280, 720, 'libx264', '-')), \
                 patch.object(casting_media, 'pulse_monitor_available', return_value=False), \
                 patch.object(casting_media, 'screencast_command', lambda video, **where: steady):
                self.assertTrue(svc.start_screen_cast('atv-1'))
                self._wait_code_asked(svc)
                self.assertTrue(mock.pin_started)
                svc.reply_pairing(svc.snapshot()['pairingRequest']['id'], True, '4829')
                self._wait_state(svc, 'casting', 20.0)
                self.assertEqual(svc.error, '')
                self.assertIsNone(svc._mirroring)
                paths = [path for _, path, _ in mock.requests]
                self.assertEqual(paths[0], '/info')              # the mirroring sender asked, and stepped aside
                self.assertNotIn('/fp-setup', paths)
                self.assertIn('/play', paths)
                self.assertIn(b'#EXTM3U', mock.fetched_hls)
                svc.stop()
                self.assertEqual(svc.snapshot()['session']['state'], 'idle')

    def test_screen_pipelines_take_encoded_frames_and_only_pack_them(self):
        with tempfile.TemporaryDirectory() as tmp, \
             patch.object(casting_media, 'screencast_binary', return_value='/opt/lumen/lumen-screencast'), \
             patch.object(casting_media, 'pulse_monitor_available', return_value=False):
            hls = casting_media.ScreenCastPipeline(quality='1080p60', target_format='hls', hls_dir=Path(tmp) / 'hls')
            # Half-second segments need a key frame every half second.
            self.assertEqual(hls.build_capture_cmd(), [
                '/opt/lumen/lumen-screencast', '--h264', '--size', '1920x1080', '--fps', '60',
                '--bitrate', '5500000', '--cursor', '1', '--inhibit-idle', '--constant-rate', '--gop', '30',
            ])
            packed = hls.build_ffmpeg_cmd()
            self.assertEqual(packed[packed.index('-c:v') + 1], 'copy')
            self.assertIn('-use_wallclock_as_timestamps', packed)
            self.assertFalse({'libx264', 'h264_vaapi', '-vf'} & set(packed), packed)

            # A Miracast sink is sent the exact size it was told, in the profile it takes.
            miracast = casting_media.ScreenCastPipeline(
                source_mode='window', region=(1, 2, 300, 400), video=(1280, 720, 30, 2500000), baseline=True,
                audio_track=False, target_format='rtp_mpegts', rtp_url='rtp://127.0.0.1:9?pkt_size=1316',
            )
            self.assertEqual(miracast.build_capture_cmd()[2:], [
                '--size', '1280x720', '--fps', '30', '--bitrate', '2500000', '--cursor', '1', '--inhibit-idle',
                '--constant-rate', '--gop', '30', '--pad', '--baseline', '--region', '1,2,300,400',
            ])
            packed = miracast.build_ffmpeg_cmd()
            self.assertEqual(packed[packed.index('-c:v') + 1], 'copy')
            self.assertNotIn('-c:a', packed)
            self.assertNotIn('anullsrc', ' '.join(packed))

    def test_miracast_names_a_format_the_sink_lists(self):
        def caps(*codecs):
            return 'wfd_video_formats: 40 00 ' + ', '.join(
                f'{profile:02x} {level:02x} {cea:08x} 00000000 00000000 00 0000 0000 00 none none'
                for profile, level, cea in codecs) + '\r\nwfd_audio_codecs: LPCM 00000003 00\r\n'
        choose = proto.choose_wfd_video_format
        high, baseline = proto.WFD_PROFILE_HIGH, proto.WFD_PROFILE_BASELINE
        everything = 0x1ffff
        # (profile, level, format) bits, then what to send.
        self.assertEqual(choose(caps((baseline, 0x10, everything), (high, 0x10, everything)), '1080p60'),
                         (high, 0x10, 1 << 8, (1920, 1080, 60, 5500000)))
        self.assertEqual(choose(caps((baseline, 0x10, everything), (high, 0x10, everything)), '1080p30'),
                         (high, 0x04, 1 << 7, (1920, 1080, 30, 4000000)))
        self.assertEqual(choose(caps((baseline, 0x10, everything), (high, 0x10, everything)), '720p30'),
                         (high, 0x01, 1 << 5, (1280, 720, 30, 2500000)))
        # Level 4.1 does not carry 1080p at 60, and this sink takes only Baseline.
        self.assertEqual(choose(caps((baseline, 0x08, everything)), '1080p60'),
                         (baseline, 0x04, 1 << 7, (1920, 1080, 30, 4000000)))
        # 1080p only in Baseline, High up to 720p: the larger picture wins.
        self.assertEqual(choose(caps((baseline, 0x04, 0xff), (high, 0x02, 0x3f)), '1080p30'),
                         (baseline, 0x04, 1 << 7, (1920, 1080, 30, 4000000)))
        # No 1080p at all, or nothing this source reads: 720p, which every sink shows.
        self.assertEqual(choose(caps((high, 0x02, 0x3f)), '1080p60'), (high, 0x01, 1 << 5, (1280, 720, 30, 2500000)))
        self.assertEqual(choose('wfd_video_formats: none\r\n', '1080p30'),
                         (baseline, 0x01, 1 << 5, (1280, 720, 30, 2500000)))

    def test_casting_service_ipc_privacy_activities_and_lock(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            mock = MockGoogleTVServer(tmp_path)
            self.addCleanup(mock.stop)
            sample = tmp_path / 'movie.mp4'
            sample.write_bytes(b'MOVIEDATA' * 32)

            desk = type('Desktop', (), {})()
            act_ctrl = activities.ActivitiesController(desk, enable_mpris=False)
            priv_ctrl = privacy.PrivacyController(desk, backend=privacy.SystemProbeBackend(runtime_dir=tmp_path / 'priv'))
            desk.activities = act_ctrl
            desk.privacy = priv_ctrl
            self.addCleanup(priv_ctrl.shutdown)

            svc = casting.CastingService(enabled=True, desktop=desk, runtime_dir=tmp_path / 'cast')
            desk.casting = svc
            self.addCleanup(svc.shutdown)

            gtv = proto.CastTarget(
                id='sony-1', name='Sony BRAVIA Google TV', protocol='googlecast',
                host='127.0.0.1', port=mock.port, model='BRAVIA 4K',
            )
            svc.register_targets([gtv])
            targets_json = json.loads((svc.runtime_dir / 'targets.json').read_text())
            self.assertEqual(targets_json[0]['id'], 'sony-1')

            # Preview/isolated service refuses casting
            iso_svc = casting.CastingService(enabled=False, runtime_dir=tmp_path / 'iso', start_socket=False)
            self.addCleanup(iso_svc.shutdown)
            self.assertFalse(iso_svc.enabled)
            self.assertTrue(iso_svc.isolated)
            self.assertFalse(iso_svc.start_screen_cast('sony-1'))

            # Start screen cast -> acquires Privacy lease & Activities row
            opened = []
            svc.on_open_settings = lambda: opened.append(True)
            self.assertTrue(svc.start_screen_cast('sony-1', test_pattern=True))
            deadline = time.monotonic() + 8.0
            while time.monotonic() < deadline and svc.snapshot()['session'].get('state') != 'casting':
                time.sleep(0.05)
            self.assertEqual(
                svc.snapshot()['session']['state'], 'casting',
                msg=f"error={svc.error!r} session={svc.snapshot()['session']!r}",
            )
            settle(svc)
            self.assertTrue(priv_ctrl.snapshot().get('screen_sharing'))
            # Screen-lock auto-stop tears down immediately
            svc.on_screen_locked()
            self.assertEqual(svc.snapshot()['session']['state'], 'idle')
            settle(svc)
            self.assertFalse(priv_ctrl.snapshot().get('screen_sharing'))

            # Start again & stop via PrivacyController.stop_sharing()
            self.assertTrue(svc.start_screen_cast('sony-1', test_pattern=True))
            deadline = time.monotonic() + 8.0
            while time.monotonic() < deadline and svc.snapshot()['session'].get('state') != 'casting':
                time.sleep(0.05)
            self.assertEqual(
                svc.snapshot()['session']['state'], 'casting',
                msg=f"error={svc.error!r} session={svc.snapshot()['session']!r}",
            )
            settle(svc)
            priv_ctrl.stop_sharing()
            self.assertEqual(svc.snapshot()['session']['state'], 'idle')

            # Control socket IPC (cast_media, media_control, stop, open_settings)
            def ipc(req: dict) -> dict:
                with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
                    s.settimeout(3.0)
                    s.connect(str(svc.socket_path))
                    s.sendall((json.dumps(req) + '\n').encode())
                    return json.loads(s.recv(4096).decode().strip())

            self.assertTrue(ipc({'action': 'open_settings'})['ok'])
            self.assertTrue(ipc({
                'action': 'cast_media', 'targetId': 'sony-1',
                'source': str(sample), 'contentType': 'video/mp4', 'title': 'Movie',
            })['ok'])
            deadline = time.monotonic() + 4.0
            while time.monotonic() < deadline and (
                svc.snapshot()['session'].get('state') != 'casting'
                or getattr(svc._session_obj, '_media_session_id', None) is None
            ):
                time.sleep(0.05)
            self.assertTrue(ipc({'action': 'media_control', 'command': 'pause'})['ok'])
            self.assertTrue(svc.snapshot()['session']['paused'])
            self.assertTrue(ipc({'action': 'stop'})['ok'])
            self.assertEqual(svc.snapshot()['session']['state'], 'idle')


# ---------------------------------------------------------------------------
# System Settings -> Casting UI Suite (Xvfb)
# ---------------------------------------------------------------------------

def _sample_casting_state(**overrides) -> dict:
    st = {
        'enabled': True,
        'isolated': False,
        'scanning': False,
        'defaultSource': 'screen',
        'defaultSourceIndex': 0,
        'includeAudio': True,
        'muteLocal': False,
        'quality': '1080p30',
        'qualityIndex': 1,
        'encoder': 'Hardware VA-API (renderD129)',
        'devices': [
            {
                'id': 'sony-1', 'name': 'Sony BRAVIA Google TV', 'protocol': 'googlecast',
                'protocolLabel': 'Google Cast', 'host': '192.168.1.45', 'port': 8009,
                'transport': 'lan', 'category': 'tv', 'model': 'BRAVIA 4K UR3',
                'supportsVideo': True, 'supportsAudio': True,
                'online': True, 'paired': False, 'manual': False, 'requiresPin': False, 'active': False,
            },
            {
                'id': 'atv-1', 'name': 'Living Room Apple TV', 'protocol': 'airplay2',
                'protocolLabel': 'AirPlay 2', 'host': '192.168.1.52', 'port': 7000,
                'transport': 'lan', 'category': 'tv', 'model': proto.model_name('AppleTV14,1', 'Living Room Apple TV'),
                'supportsVideo': True, 'supportsAudio': True,
                'online': True, 'paired': False, 'manual': False, 'requiresPin': True, 'active': False,
            },
            {
                'id': 'mice-1', 'name': 'Conference Room TV', 'protocol': 'miracast',
                'protocolLabel': 'Miracast', 'host': '192.168.1.60', 'port': 7250,
                'transport': 'mice', 'category': 'tv', 'model': 'Wireless Display',
                'supportsVideo': True, 'supportsAudio': True,
                'online': True, 'paired': False, 'manual': True, 'requiresPin': False, 'active': False,
            },
        ],
        'session': {'state': 'idle'},
        'pairingRequest': None,
        'error': '',
        'note': '',
    }
    st.update(overrides)
    return st


def _run_settings_ui(app: str, theme: str, out: str):
    class Driver:
        def __init__(self):
            self.mine, theirs = socket.socketpair()
            env = dict(os.environ, LUMEN_SESSION_TEST='1', LUMEN_OUT=out)
            self.process = subprocess.Popen(
                [app + '/LumenSettings', '-GSTheme', theme, '-GSSuppressAppIcon', 'YES'],
                stdin=theirs, env=env,
            )
            theirs.close()
            self.mine.settimeout(0.2)
            self.buffer = b''
            self.window = None

        def send(self, payload):
            self.mine.sendall(json.dumps(payload).encode() + b'\n')

        def messages(self, wait=0.7):
            found = []
            end = time.time() + wait
            while time.time() < end:
                try:
                    chunk = self.mine.recv(65536)
                except socket.timeout:
                    continue
                if not chunk:
                    raise AssertionError('Settings closed its channel unexpectedly')
                self.buffer += chunk
                while b'\n' in self.buffer:
                    line, self.buffer = self.buffer.split(b'\n', 1)
                    found.append(json.loads(line))
            return found

        def xdo(self, *args):
            return subprocess.run(['xdotool', *args], check=True, capture_output=True, text=True).stdout.strip()

        def find(self):
            self.window = self.xdo('search', '--sync', '--onlyvisible', '--name', '^System Settings$').split()[0]
            self.xdo('windowfocus', self.window, 'sleep', '.4')

        def key(self, name):
            self.xdo('key', '--clearmodifiers', name)
            time.sleep(0.25)

        def type(self, text):
            self.xdo('type', '--delay', '35', '--clearmodifiers', text)
            time.sleep(0.25)

        def shot(self, name):
            time.sleep(0.45)
            subprocess.run(['import', '-window', self.window, f'{out}/{name}.png'], check=True)

        def appearance(self, mode):
            with open(os.environ['XDG_RUNTIME_DIR'] + '/lumen-appearance', 'w') as f:
                f.write(f'{mode} 4263EB 0\n')
            time.sleep(0.9)

    def expect(msgs, key):
        for m in msgs:
            if m[0] == key:
                return m
        raise AssertionError(f'{key!r} not found in {msgs!r}')

    d = Driver()
    try:
        d.find()
        d.xdo('windowmove', d.window, '20', '20', 'windowsize', d.window, '900', '780', 'sleep', '.4')
        base = lambda cst, **kw: dict(accounts=0, personal=1, seat=1, manager=0, inputs={}, note='', page=20, casting=cst, **kw)

        # 1. Light Casting page
        d.appearance('light')
        d.send(base(_sample_casting_state()))
        d.messages(0.5)
        d.shot('settings-casting-light')

        # 2. Ctrl+F search routing
        for term in ('google tv', 'airplay', 'miracast'):
            d.key('ctrl+f')
            d.type(term)
            time.sleep(0.3)
            assert Path(out, 'settings-page').read_text().strip() == 'Casting', term
            d.key('Escape')
            d.key('Escape')

        # 3. Search "Add TV by address" -> type IP & trigger Add
        d.messages(0.1)
        d.key('ctrl+f')
        d.type('add tv by address')
        d.key('Return')
        d.key('space')
        d.messages(0.2)
        # Also test direct entry via Enter on the address field
        d.send(base(_sample_casting_state()))
        d.messages(0.2)
        d.key('ctrl+f')
        d.type('default cast source')
        d.key('Return')
        d.key('space')
        d.messages(0.2)
        d.key('Escape')
        d.key('Escape')
        d.messages(0.2)

        # 4. AirPlay 4-digit PIN pairing sheet (Escape reject, then type 4829 + Return accept)
        pin_req = {
            'id': 11, 'source': 'casting', 'kind': 'pin',
            'deviceName': 'Living Room Apple TV',
        }
        d.send(base(_sample_casting_state(pairingRequest=pin_req)))
        d.messages(0.2)
        d.shot('settings-casting-pin-sheet')
        d.key('Escape')
        msg = expect(d.messages(), 'casting.pairing.reply')
        assert msg[1][:2] == [11, False], msg

        pin_req2 = dict(pin_req, id=12)
        d.appearance('dark')
        d.send(base(_sample_casting_state(pairingRequest=pin_req2)))
        d.messages(0.2)
        d.type('4829')
        d.key('Return')
        msgs = d.messages(0.7)
        rep = expect(msgs, 'casting.pairing.reply')
        assert rep[1] == [12, True, '4829'], rep

        # The same sheet for a password, which stays hidden.
        for number, (mode, wrong) in enumerate((('light', False), ('dark', False), ('light', True), ('dark', True)), 13):
            d.appearance(mode)
            d.send(base(_sample_casting_state(pairingRequest={
                'id': number, 'source': 'casting', 'kind': 'password', 'deviceName': 'Kitchen HomePod', 'wrong': wrong})))
            d.messages(0.6)
            d.type('sesame 7')
            d.shot(f'settings-casting-password-{"wrong-" if wrong else ""}{mode}')
            d.key('Return')
            rep = expect(d.messages(0.7), 'casting.pairing.reply')
            assert rep[1] == [number, True, 'sesame 7'], rep

        # 5. Dark Casting page with active session
        active_devs = list(_sample_casting_state()['devices'])
        active_devs[0] = dict(active_devs[0], active=True)
        d.send(base(_sample_casting_state(
            devices=active_devs,
            session={'state': 'casting', 'targetId': 'sony-1', 'targetName': 'Sony BRAVIA Google TV',
                     'status': 'Casting', 'protocolLabel': 'Google Cast', 'sourceMode': 'screen'},
        )))
        d.messages(0.3)
        d.shot('settings-casting-dark')

        # A device that would not be paired with says why under its own row.
        refusal = proto.no_code_reason(proto.CastTarget(
            id='mac-1', name='Sample’s MacBook Pro', protocol='airplay2', host='', port=0, model='MacBookPro18,1'), 403)
        mac = dict(_sample_casting_state()['devices'][1], id='mac-1', name='Sample’s MacBook Pro',
                   model=proto.model_name('MacBookPro18,1', 'Sample’s MacBook Pro'))
        for mode in ('dark', 'light'):
            d.appearance(mode)
            d.send(base(_sample_casting_state(devices=[mac, *_sample_casting_state()['devices']],
                                              error=refusal, errorTarget='mac-1')))
            d.messages(0.3)
            d.shot(f'settings-casting-refused-{mode}')

        # A device that asks the person at it first: what to do there, and a way out here.
        hint = 'If Sample’s MacBook Pro asks whether to allow this computer, accept it there. Its code comes next.'
        for mode in ('dark', 'light'):
            d.appearance(mode)
            d.send(base(_sample_casting_state(devices=[dict(mac, pairing=True), *_sample_casting_state()['devices']],
                                              note=hint, noteTarget='mac-1')))
            d.messages(1.2)
            d.shot(f'settings-casting-pairing-{mode}')
        # The same while a cast waits for it.
        d.send(base(_sample_casting_state(
            devices=[dict(mac, active=True), *_sample_casting_state()['devices']], note=hint, noteTarget='mac-1',
            session={'state': 'pairing', 'status': 'Pairing…', 'hint': hint, 'targetId': 'mac-1',
                     'targetName': 'Sample’s MacBook Pro', 'protocolLabel': 'AirPlay 2', 'sourceMode': 'screen'})))
        d.messages(0.4)
        d.shot('settings-casting-pairing-cast')

        # 6. Compact 320px width check
        d.appearance('light')
        d.send(base(_sample_casting_state()))
        d.xdo('windowsize', d.window, '320', '720', 'sleep', '.5')
        d.shot('settings-casting-compact-320')

        print('Verified System Settings -> Casting (Light, Dark, PIN sheet, Ctrl+F search, compact 320px)')
    finally:
        d.process.terminate()


# ---------------------------------------------------------------------------
# Headless Wayland Shell Integration Suite (labwc-native + Cast Popover)
# ---------------------------------------------------------------------------

def _run_shell_integration(shell_ui: str):
    import shell

    shots_dir = Path('/shots')
    os.environ['LUMEN_CAST_TEST'] = '1'
    tmp_dir = Path(tempfile.mkdtemp(prefix='lumen-cast-shell-'))
    mock_gtv = MockGoogleTVServer(tmp_dir)
    mock_atv = MockAppleTVServer(require_pin=True)
    mock_mice = MockMiracastSink()

    def pump(seconds: float = 0.0, cond=None):
        deadline = time.monotonic() + seconds
        while True:
            while Gtk.events_pending():
                Gtk.main_iteration_do(False)
            if cond is not None and cond():
                return
            if time.monotonic() >= deadline:
                break
            time.sleep(0.02)
        if cond is not None:
            raise AssertionError(f'[{shell_ui}] Timed out waiting for casting state')

    def capture(filename: str):
        subprocess.run(['grim', '-o', 'HEADLESS-1', str(shots_dir / filename)], check=True)

    with patch.object(shell, 'choose_startup_app', return_value=None):
        desktop = shell.Desktop()

    try:
        pump(5.0, lambda: desktop.layers is not None and bool(desktop.layers.sizes))
        svc = desktop.casting
        assert svc is not None and svc.enabled, 'CastingService not enabled in shell'
        svc.register_targets([
            proto.CastTarget(
                id='sony-1', name='Living Room Google TV', protocol='googlecast',
                host='127.0.0.1', port=mock_gtv.port, model='BRAVIA 4K',
            ),
            proto.CastTarget(
                id='atv-1', name='Studio Apple TV', protocol='airplay2',
                host='127.0.0.1', port=mock_atv.port, model='AppleTV14,1', requires_pin=True,
            ),
            proto.CastTarget(
                id='mice-1', name='Boardroom Display', protocol='miracast',
                host='127.0.0.1', port=mock_mice.mice_port, transport='mice',
            ),
        ])
        pump(0.4)

        if desktop.settings.appearance.effective_scheme() == 'dark':
            desktop.toggle_scheme()
            pump(0.4)

        out_name = next(iter(desktop.layers.sizes))
        panel_w = desktop.layers.sizes[out_name][0]

        # 1. Open Cast popover in Light mode
        desktop.settings.casting_controls.toggle_native(desktop.layers, out_name, panel_w - 260)
        pump(0.7, lambda: desktop.settings.casting_controls.is_open())
        pump(0.45)
        capture('casting-popover-light.png')

        # Tour frame (Light): System Settings -> Casting alongside open Cast popover
        desktop.settings.show('casting')
        pump(1.4)
        desktop.settings.casting_controls.toggle_native(desktop.layers, out_name, panel_w - 260)
        pump(0.7, lambda: desktop.settings.casting_controls.is_open())
        pump(0.45)
        capture('tour-casting.png')

        # A device that refuses says what to do about it, whole.
        svc._fail(svc._find_target('atv-1'), RuntimeError(proto.no_code_reason(proto.CastTarget(
            id='atv-1', name='Sample’s MacBook Pro', protocol='airplay2', host='', port=0, model='MacBookPro18,1'), 403)))
        svc._emit_change()
        pump(0.5)
        capture('casting-popover-refused.png')
        words = svc.error
        # The same list in Quick Settings, in both appearances.
        qs = desktop.settings.quick_settings
        qs.toggle_native(desktop.layers, out_name, panel_w - 135, view='cast')
        pump(1.5, lambda: qs.is_open() and not svc.scanning)
        for look in ('light', 'dark'):
            svc.error = words
            svc._emit_change()
            pump(0.6)
            capture(f'casting-quick-settings-refused-{look}.png')
            desktop.toggle_scheme()
            pump(0.4)
        qs.hide()
        svc.error = ''
        # A device that asks the person at it before it shows a code: what to do there, and a way out.
        mac = airplay_receiver.StandInTelevision(code='4826', features=airplay_receiver.MAC_FEATURES)
        mac.allowed.clear()
        svc.register_targets([proto.CastTarget(
            id='mac-1', name='Sample’s MacBook Pro', protocol='airplay2', host='127.0.0.1', port=mac.port,
            model='MacBookPro18,1', features=airplay_receiver.MAC_FEATURES)])
        qs.toggle_native(desktop.layers, out_name, panel_w - 135, view='cast')
        pump(1.5, lambda: qs.is_open())
        assert svc.start_screen_cast('mac-1')
        pump(8.0, mac.asked.is_set)
        pump(0.6)
        for look in ('light', 'dark'):
            capture(f'casting-quick-settings-pairing-{look}.png')
            desktop.toggle_scheme()
            pump(0.6)
        qs.hide()
        desktop.settings.casting_controls.toggle_native(desktop.layers, out_name, panel_w - 260)
        pump(1.0, lambda: desktop.settings.casting_controls.is_open())
        pump(0.6)
        capture('casting-popover-pairing.png')
        # Settings is not open. Once the code is on the other device, it opens to take it.
        desktop.settings.process.terminate()
        pump(4.0, lambda: not desktop.settings.channel)
        mac.allowed.set()
        pump(5.0, lambda: svc.snapshot()['pairingRequest'] is not None and bool(desktop.settings.channel))
        pump(1.6)
        capture('casting-code-asked.png')
        svc.stop()
        pump(1.0, lambda: svc.snapshot()['pairingRequest'] is None)
        pump(0.6)
        capture('casting-code-withdrawn.png')
        mac.close()
        desktop.settings.casting_controls.toggle_native(desktop.layers, out_name, panel_w - 260)
        pump(0.7, lambda: desktop.settings.casting_controls.is_open())

        # 2. Escape dismiss
        subprocess.Popen(['wtype', '-s', '60', '-k', 'Escape'])
        pump(2.0, lambda: not desktop.settings.casting_controls.is_open())

        # 3. Mirror this session's screen to the mock Google TV: lumen-screencast
        #    encodes it and cast_streaming.py sends it, as on a real computer.
        assert casting_media.screencast_binary(), 'lumen-screencast is not in this image'
        assert svc.start_screen_cast('sony-1')
        pump(15.0, lambda: svc.snapshot()['session'].get('state') == 'casting' or svc.error)
        assert svc.snapshot()['session'].get('state') == 'casting', svc.error
        assert desktop.privacy.snapshot().get('screen_sharing'), 'Hardware Privacy Pill should show active screen cast'
        pump(0.3)

        # What reached the TV decrypts to H.264 of the size that was offered,
        # and its first frame is a picture of this desktop.
        launched = [m['payload']['appId'] for m in mock_gtv.received_messages if m['payload'].get('type') == 'LAUNCH']
        assert launched == [cast_streaming.MIRRORING_APP_ID], launched
        offered = mock_gtv.offer['offer']['supportedStreams'][-1]
        received = mock_gtv.receiver.stream('video').frames
        assert received and received[0]['key'], 'no key frame reached the TV'
        stream_path = Path(os.environ['XDG_RUNTIME_DIR']) / 'received.h264'
        stream_path.write_bytes(b''.join(frame['data'] for frame in received))
        probed = subprocess.check_output(
            ['ffprobe', '-v', 'error', '-select_streams', 'v:0', '-show_entries', 'stream=codec_name,width,height',
             '-of', 'csv=p=0', str(stream_path)], text=True).strip()
        size = offered['resolutions'][0]
        assert probed == f"h264,{size['width']},{size['height']}", (probed, size)
        subprocess.run(['ffmpeg', '-v', 'error', '-y', '-i', str(stream_path), '-frames:v', '1',
                        str(shots_dir / 'casting-received-by-tv.png')], check=True)

        # Open active Cast popover in Dark mode (with green Hardware Privacy Pill visible)
        desktop.toggle_scheme()
        pump(0.6)
        desktop.settings.casting_controls.toggle_native(desktop.layers, out_name, panel_w - 260)
        pump(0.7, lambda: desktop.settings.casting_controls.is_open())
        pump(0.45)
        capture('casting-popover-active-dark.png')
        capture('tour-casting-active.png')

        # 4. Stop via Privacy Pill Stop Sharing contract
        desktop.privacy.stop_sharing()
        pump(3.0, lambda: svc.snapshot()['session'].get('state') == 'idle' and not desktop.privacy.snapshot().get('screen_sharing'))
        desktop.settings.casting_controls.hide()

        # 5. Reduce Motion check
        os.environ['LUMEN_REDUCED_MOTION'] = 'YES'
        try:
            desktop.settings.casting_controls.toggle_native(desktop.layers, out_name, panel_w - 260)
            pump(0.5, lambda: desktop.settings.casting_controls.is_open())
            assert desktop.settings.casting_controls.popover_state()['reducedMotion'] is True
            desktop.settings.casting_controls.hide()
        finally:
            os.environ.pop('LUMEN_REDUCED_MOTION', None)

        print(f'[{shell_ui}] Verified Cast popover (Light, Active Dark), screen mirroring ({probed}), Privacy Pill Stop Sharing & Reduce Motion')
    finally:
        desktop.settings.casting_controls.hide()
        desktop.casting.shutdown()
        mock_gtv.stop()
        mock_atv.stop()
        mock_mice.stop()
        if desktop.layers:
            desktop.layers.stop()


if __name__ == '__main__':
    mode = sys.argv[1] if len(sys.argv) > 1 else 'unit'
    if mode == 'unit':
        suite = unittest.TestSuite(unittest.defaultTestLoader.loadTestsFromTestCase(case)
                                   for case in (CastingUnitTests, HostileDeviceTests, AwayAndLateTests,
                                                SameCastDeviceTests))
        res = unittest.TextTestRunner(verbosity=2).run(suite)
        raise SystemExit(0 if res.wasSuccessful() else 1)
    if mode == 'settings':
        _run_settings_ui(sys.argv[2], sys.argv[3], sys.argv[4])
    elif mode == 'shell':
        _run_shell_integration(sys.argv[2])
    else:
        raise SystemExit(f'Unknown mode: {mode}')
