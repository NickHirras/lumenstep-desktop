# SPDX-License-Identifier: GPL-2.0-or-later
"""AirPlay screen mirroring: how an iPhone or a Mac shows its screen on a TV.

The receiver takes encoded frames over one TCP connection and shows each at the
time stamped on it, read against the sender's clock, which it asks for over UDP
every few seconds. Nothing is buffered as a video would be, so the picture
stays a fraction of a second behind the screen.

Receivers come in two kinds, told apart by what they announce.

The original kind is what UxPlay, RPiPlay and the receivers built on them
accept: two key pairs agree on a secret, the stream key travels wrapped in a
FairPlay message, and the frames are AES-128 in counter mode. Those receivers
unwrap the key with the published "playfair" code, which reads it from the
sender's two messages alone, so the messages here are fixed and FAIRPLAY_KEY is
what playfair makes of them.

The other kind is a television with AirPlay built in. It pairs as a HomeKit
accessory does, most of them once with a code on the screen, and the identity
kept from that pairing (`identity` in the configuration) opens every later
session. Requests then travel sealed, there is no FairPlay message, and each
frame is sealed with ChaCha20-Poly1305 under a key made from the session's
secret.

A receiver of neither kind, such as an Apple TV, which checks the FairPlay
message, is left to the caller, who plays the screen to it as a video instead
(MirroringUnavailable). A television that has yet to be paired is the caller's
to pair (PairingNeeded).

There is no specification. The original kind follows UxPlay's receiver
(github.com/FDH2/UxPlay, lib/raop_handlers.h and lib/raop_rtp_mirror.c). The
television's kind follows the doubletake sender (github.com/omarroth/doubletake,
internal/airplay). `desktop/airplay-test` checks this sender against both.

Run as a program, this is one mirroring session. The casting service starts it
with the receiver's address and the capture command as one line of JSON on
standard input. Events leave as JSON lines on standard output. The end of
standard input ends the session.
"""
from __future__ import annotations

from collections import deque
import hashlib
import json
import math
import os
import plistlib
import secrets
import selectors
import signal
import socket
import struct
import subprocess
import sys
import threading
import time
import uuid

import casting_crypto as crypto
from cast_streaming import FRAME_HEADER_SIZE, FRAME_MAGIC, _die_with_parent

FEATURE_SCREEN = 1 << 7                 # takes a mirrored screen
FEATURE_LEGACY_PAIRING = 1 << 27
# Any of these and the receiver pairs the HomeKit way, with other stream keys.
FEATURE_HOMEKIT_PAIRING = (1 << 38) | (1 << 43) | (1 << 46) | (1 << 48)
FEATURE_TELEVISION = (1 << 26) | (1 << 51)      # AirPlay built in by another maker
FEATURE_STREAM_CONNECTIONS = 1 << 59            # the newer shape of a sound stream's description
FEATURE_AAC_ELD = 1 << 21
SOUND_ALAC = 0x40000
SOUND_AAC_ELD = 0x1000000
STATUS_PIN_REQUIRED = 0x08                      # a code every time
STATUS_PASSWORD_REQUIRED = 0x80
STATUS_PAIR_ONCE = 0x200                        # a code the first time

USER_AGENT = 'AirPlay/409.16'
SOURCE_VERSION = '409.16'
SENDER_MODEL = 'MacBookPro18,3'
NTP_UNIX_OFFSET = 2208988800
PACKET_HEADER_SIZE = 128
PACKET_VIDEO = 0
PACKET_CODEC = 1
OPTION_KEY_FRAME = 0x0010
OPTION_H264_CODEC = 0x0116
PACKET_HEARTBEAT = 2
OPTION_HEARTBEAT = 0x001e
PLAYOUT_DELAY_MS = 90                   # what an iPhone asks for

# What a television is told, as doubletake tells it: a receiver chooses what it
# offers by the sender's version.
TV_USER_AGENT = 'AirPlay/935.7.1'
TV_SOURCE_VERSION = '980.71.1'
TV_PAIRING_KIND = '3'                   # X-Apple-HKP: the pairing other makers' receivers take
TV_PLAYOUT_DELAY_MS = 75                # each frame is stamped this far ahead of its capture
TV_SOUND_DELAY_MS = 85
HEARTBEAT_INTERVAL = 1.0
SETUP_ORDER_REFUSED = (400, 405, 406, 415, 455, 501)
SEALED_CHUNK = 1024

FAIRPLAY_HELLO = bytes.fromhex('46504c590301010000000004020003bb')


def _filler(label: bytes, size: int) -> bytes:
    return b''.join(hashlib.sha512(label + bytes([i])).digest() for i in range(-(-size // 64)))[:size]


FAIRPLAY_KEY_MESSAGE = (bytes.fromhex('46504c590301030000000098038f1a9c')
                        + _filler(b'LumenStep mirroring: key message', 148))
FAIRPLAY_WRAPPED_KEY = (bytes.fromhex('46504c59010201000000003c00000000')
                        + _filler(b'LumenStep mirroring: wrapped key', 56))
# playfair_decrypt(FAIRPLAY_KEY_MESSAGE, FAIRPLAY_WRAPPED_KEY) in UxPlay's lib/playfair.
FAIRPLAY_KEY = bytes.fromhex('be7dfa0cb8a3834351bb42c959175352')

MIN_BITRATE = 500000
LATE_SECONDS = 0.5                      # a frame has waited this long to leave: start again
BITRATE_HOLD_SECONDS = 5.0              # between two changes of bitrate
BITRATE_RAISE_SECONDS = 30.0            # this long without trouble before raising it
FEEDBACK_INTERVAL = 2.0
RECEIVER_SILENCE_SECONDS = 10.0
STATS_INTERVAL = 2.0
SETUP_TIMEOUT = 6.0
INFO_TIMEOUT = 3.0


TRACE = bool(os.environ.get('LUMEN_AIRPLAY_TRACE'))


def _trace(*what: object) -> None:
    """With LUMEN_AIRPLAY_TRACE set, each request and its answer on standard
    error: where to look when a television refuses something."""
    if TRACE:
        print('airplay:', *what, file=sys.stderr, flush=True)


class AirPlayMirroringError(RuntimeError):
    pass


class MirroringUnavailable(AirPlayMirroringError):
    """This receiver does not take the stream sent here."""


class PairingNeeded(AirPlayMirroringError):
    """The television wants its code entered once before it takes a screen, or
    no longer knows the identity it was shown."""


class Refused(AirPlayMirroringError):
    def __init__(self, method: str, code: int):
        super().__init__(f'The TV refused to set up mirroring ({method} answered {code}).')
        self.code = code


# --- Wire formats ---

def fixed_time(seconds: float) -> int:
    """Seconds as 32.32 fixed point, the form of every time on the wire."""
    whole = int(seconds)
    return (whole << 32) | int((seconds - whole) * (1 << 32))


def timing_reply(request: bytes, now: float) -> bytes:
    """Answer the receiver's clock question. Its send time comes back, with
    when the question arrived and when the answer left by the sender's clock.
    Those two carry the offset of 1900, which the times on frames do not."""
    stamp = struct.pack('>Q', fixed_time(now + NTP_UNIX_OFFSET))
    return b'\x80\xd3' + request[2:8] + request[24:32] + stamp + stamp


def timing_question(sequence: int, now: float) -> bytes:
    """What the receiver sends, sent to it: a television that names a clock
    port of its own starts asking once it has heard from the sender there."""
    return b'\x80\xd2' + struct.pack('>H', sequence) + bytes(20) + struct.pack('>Q', fixed_time(now + NTP_UNIX_OFFSET))


def is_timing_question(packet: bytes) -> bool:
    return len(packet) >= 32 and packet[:2] == b'\x80\xd2'


def packet_header(size: int, kind: int, option: int, seconds: float, sizes: bytes = b'') -> bytes:
    return (struct.pack('<IHHQ', size, kind, option, fixed_time(seconds)) + sizes).ljust(PACKET_HEADER_SIZE, b'\x00')


def codec_packet(sps: bytes, pps: bytes, width: int, height: int, seconds: float) -> bytes:
    """The decoder's parameter sets, sent in the clear ahead of the key frame
    they describe and stamped with the same time."""
    record = (bytes([1, sps[1], sps[2], sps[3], 0xff, 0xe1]) + struct.pack('>H', len(sps)) + sps
              + b'\x01' + struct.pack('>H', len(pps)) + pps)
    size = struct.pack('<ff', width, height)
    return packet_header(len(record), PACKET_CODEC, OPTION_H264_CODEC, seconds,
                         size + bytes(16) + size + size + size) + record


def split_nal_units(data: bytes) -> list[bytes]:
    """The NAL units of an Annex B byte stream, without their start codes."""
    units = []
    start = data.find(b'\x00\x00\x01')
    while start >= 0:
        start += 3
        end = data.find(b'\x00\x00\x01', start)
        unit = data[start:] if end < 0 else data[start:end]
        unit = unit.rstrip(b'\x00')         # a unit never ends in zero: these belong to the next start code
        if unit:
            units.append(unit)
        start = end
    return units


def length_prefixed(units: list[bytes]) -> bytes:
    return b''.join(struct.pack('>I', len(unit)) + unit for unit in units)


class KeyStream:
    """AES-128 in counter mode, carried from one frame into the next."""

    overhead = 0

    def __init__(self, key: bytes, iv: bytes):
        self.key = key
        self.iv = int.from_bytes(iv, 'big')
        self.position = 0

    def crypt(self, data: bytes, header: bytes = b'') -> bytes:
        skip = self.position % 16
        counter = ((self.iv + self.position // 16) % (1 << 128)).to_bytes(16, 'big')
        self.position += len(data)
        return crypto.aes128_ctr(self.key, counter, bytes(skip) + data)[skip:]


def _digest(*parts: bytes) -> bytes:
    return hashlib.sha512(b''.join(parts)).digest()[:16]


def stream_cipher(key: bytes, stream_id: int) -> KeyStream:
    return KeyStream(_digest(f'AirPlayStreamKey{stream_id}'.encode(), key),
                     _digest(f'AirPlayStreamIV{stream_id}'.encode(), key))


def verify_cipher(secret: bytes) -> KeyStream:
    return KeyStream(_digest(b'Pair-Verify-AES-Key', secret), _digest(b'Pair-Verify-AES-IV', secret))


def _counted(count: int) -> bytes:
    return bytes(4) + struct.pack('<Q', count)


class SealedFrames:
    """A television's picture: each frame sealed on its own with
    ChaCha20-Poly1305, numbered from zero, its packet header signed with it."""

    overhead = 16

    def __init__(self, key: bytes):
        self.key = key
        self.count = 0

    def crypt(self, data: bytes, header: bytes = b'') -> bytes:
        sealed = crypto.chacha20_poly1305_encrypt(self.key, _counted(self.count), data, aad=header)
        self.count += 1
        return sealed


def picture_cipher(secret: bytes, stream_id: int) -> SealedFrames:
    return SealedFrames(crypto.hkdf_sha512(secret, f'DataStream-Salt{stream_id}'.encode(),
                                           b'DataStream-Output-Encryption-Key', 32))


class Sealed:
    """A connection sealed as a HomeKit accessory's is: pieces of up to 1024
    bytes, each behind its length and numbered from zero in its direction."""

    def __init__(self, write_key: bytes, read_key: bytes):
        self.write_key = write_key
        self.read_key = read_key
        self.written = 0
        self.read = 0
        self._pending = bytearray()

    @classmethod
    def control(cls, secret: bytes) -> 'Sealed':
        return cls(crypto.hkdf_sha512(secret, b'Control-Salt', b'Control-Write-Encryption-Key', 32),
                   crypto.hkdf_sha512(secret, b'Control-Salt', b'Control-Read-Encryption-Key', 32))

    @classmethod
    def events(cls, secret: bytes) -> 'Sealed':
        """The receiver asks and the sender answers on this one, so the two keys trade places."""
        return cls(crypto.hkdf_sha512(secret, b'Events-Salt', b'Events-Read-Encryption-Key', 32),
                   crypto.hkdf_sha512(secret, b'Events-Salt', b'Events-Write-Encryption-Key', 32))

    def seal(self, data: bytes) -> bytes:
        out = bytearray()
        for start in range(0, len(data), SEALED_CHUNK):
            piece = data[start:start + SEALED_CHUNK]
            size = struct.pack('<H', len(piece))
            out += size + crypto.chacha20_poly1305_encrypt(self.write_key, _counted(self.written), piece, aad=size)
            self.written += 1
        return bytes(out)

    def open(self, data: bytes) -> bytes:
        """What has arrived, opened as far as it is complete."""
        pending = self._pending
        pending += data
        out = bytearray()
        while len(pending) >= 2:
            size = pending[0] | pending[1] << 8
            if len(pending) < 2 + size + 16:
                break
            try:
                out += crypto.chacha20_poly1305_decrypt(self.read_key, _counted(self.read),
                                                        bytes(pending[2:2 + size + 16]), aad=bytes(pending[:2]))
            except ValueError:
                raise AirPlayMirroringError('The TV answered with something unexpected.') from None
            self.read += 1
            del pending[:2 + size + 16]
        return bytes(out)


# --- The control connection ---

class Control:
    """RTSP requests to the receiver, one at a time."""

    def __init__(self, host: str, port: int, *, device_id: str, timeout: float = SETUP_TIMEOUT):
        self.sock = socket.create_connection((host, port), timeout=timeout)
        self.local_ip = self.sock.getsockname()[0]
        self.cseq = 0
        self.sealed: Sealed | None = None       # set once a television has been paired with
        self.headers = [
            f'User-Agent: {USER_AGENT}',
            f'X-Apple-Device-ID: 0x{device_id.replace(":", "").lower()}',
            f'DACP-ID: {secrets.token_hex(8).upper()}',
            f'Active-Remote: {secrets.randbits(32)}',
        ]

    def send(self, method: str, path: str, body: bytes = b'', content_type: str = '',
             extra: tuple[str, ...] = ()) -> None:
        self.cseq += 1
        lines = [f'{method} {path} RTSP/1.0', f'CSeq: {self.cseq}', *self.headers, *extra,
                 f'Content-Length: {len(body)}']
        if content_type:
            lines.append(f'Content-Type: {content_type}')
        data = ('\r\n'.join(lines) + '\r\n\r\n').encode('latin-1') + body
        self.sock.sendall(self.sealed.seal(data) if self.sealed else data)

    def receive(self) -> bytes:
        """The next of what the receiver sent, opened. Empty at the end of the connection."""
        while True:
            data = self.sock.recv(65536)
            if not data or self.sealed is None:
                return data
            data = self.sealed.open(data)
            if data:
                return data

    def request(self, method: str, path: str, body: bytes = b'', content_type: str = '',
                extra: tuple[str, ...] = ()) -> tuple[int, bytes]:
        self.send(method, path, body, content_type, extra)
        buf = b''
        while b'\r\n\r\n' not in buf:
            chunk = self.receive()
            if not chunk:
                raise AirPlayMirroringError('The TV closed the connection.')
            buf += chunk
        head, body = buf.split(b'\r\n\r\n', 1)
        lines = head.decode('latin-1').split('\r\n')
        try:
            code = int(lines[0].split()[1])
        except (IndexError, ValueError):
            raise AirPlayMirroringError('The TV answered with something unexpected.') from None
        length = 0
        for line in lines[1:]:
            name, _, value = line.partition(':')
            if name.strip().lower() == 'content-length':
                length = int(value.strip() or 0)
        while len(body) < length:
            chunk = self.receive()
            if not chunk:
                raise AirPlayMirroringError('The TV closed the connection.')
            body += chunk
        if TRACE:
            _trace(method, path, '->', code, body[:length][:200] if code != 200 else f'{length} bytes')
        return code, body[:length]

    def plist(self, method: str, path: str, payload: dict) -> dict:
        code, body = self.request(method, path, plistlib.dumps(payload, fmt=plistlib.FMT_BINARY),
                                  'application/x-apple-binary-plist')
        if code != 200:
            raise Refused(method, code)
        try:
            reply = plistlib.loads(body) if body else {}
        except Exception:
            raise AirPlayMirroringError('The TV answered with something unexpected.') from None
        return reply if isinstance(reply, dict) else {}


class Link:
    """A receiver ready for frames: what open_link() hands to MirroringSession."""

    def __init__(self, control: Control, url: str, data: socket.socket, clock: 'SenderClock',
                 cipher: KeyStream | SealedFrames, events: socket.socket | None, *,
                 events_sealed: Sealed | None = None, lead: float = 0.0, heartbeat: bool = False,
                 spare: socket.socket | None = None):
        self.control = control
        self.url = url
        self.data = data
        self.clock = clock
        self.cipher = cipher
        self.events = events
        self.events_sealed = events_sealed
        self.lead = lead                    # how far ahead of its capture a frame is stamped
        self.heartbeat = heartbeat          # whether the picture's connection is kept awake between frames
        self.spare = spare                  # the port named for a sound stream that carries nothing

    def close(self) -> None:
        self.clock.close()
        for sock in (self.data, self.events, self.spare, self.control.sock):
            if sock is not None:
                try:
                    sock.close()
                except OSError:
                    pass


class SenderClock:
    """Answers the receiver's clock questions from the moment the port is named
    to it: some receivers hold their answer to SETUP until they have asked."""

    def __init__(self, local_ip: str, clock=time.monotonic):
        self.clock = clock
        self.sock = socket.socket(socket.AF_INET6 if ':' in local_ip else socket.AF_INET, socket.SOCK_DGRAM)
        self.sock.bind((local_ip, 0))
        self.sock.settimeout(0.25)
        self.port = self.sock.getsockname()[1]
        self._closed = False
        threading.Thread(target=self._answer, name='airplay-clock', daemon=True).start()

    def _answer(self) -> None:
        while not self._closed:
            try:
                request, address = self.sock.recvfrom(128)
                if is_timing_question(request):     # not the answers to ask()
                    self.sock.sendto(timing_reply(request, self.clock()), address)
            except TimeoutError:
                continue
            except OSError:
                if self._closed:
                    return

    def ask(self, host: str, port: int) -> None:
        for sequence in (1, 2, 3):
            try:
                self.sock.sendto(timing_question(sequence, self.clock()), (host, port))
            except OSError:
                return
            if sequence < 3:
                time.sleep(0.1)

    def close(self) -> None:
        self._closed = True
        self.sock.close()


def read_info(control: Control) -> dict:
    """What the receiver says it is. One that does not answer the question as
    it is asked here may still play a video, so that is not an error yet."""
    control.sock.settimeout(INFO_TIMEOUT)
    try:
        code, body = control.request('GET', '/info')
    except (OSError, AirPlayMirroringError):
        raise MirroringUnavailable('The TV did not describe itself.') from None
    control.sock.settimeout(SETUP_TIMEOUT)
    if code != 200 or not body:
        raise MirroringUnavailable('The TV did not describe itself.')
    try:
        info = plistlib.loads(body)
    except Exception:
        raise MirroringUnavailable('The TV did not describe itself.') from None
    return info if isinstance(info, dict) else {}


def check_receiver(info: dict) -> str:
    """Which kind of receiver this is, 'original' or 'television'.
    MirroringUnavailable when it is neither."""
    try:
        features = int(info.get('features') or 0)
        status = int(info.get('statusFlags') or 0)
    except (TypeError, ValueError):
        raise MirroringUnavailable('The TV did not describe itself.') from None
    if not features & FEATURE_SCREEN:
        raise MirroringUnavailable('The TV does not take a mirrored screen.')
    if status & STATUS_PASSWORD_REQUIRED:
        raise MirroringUnavailable('The TV asks for a password.')
    if is_television(features):
        return 'television'
    if features & FEATURE_HOMEKIT_PAIRING:
        # Apple's own: it pairs the same way and then checks the FairPlay message.
        raise MirroringUnavailable('The TV pairs the HomeKit way and checks the key.')
    if status & STATUS_PIN_REQUIRED:
        raise MirroringUnavailable('The TV asks for a code.')
    return 'original'


def pair(control: Control, *, required: bool) -> bytes | None:
    """Agree on a secret with the receiver. None when it does not pair at all,
    which only a receiver that does not announce pairing may do."""
    ed_private, ed_public = crypto.ed25519_keypair()
    code, their_ed = control.request('POST', '/pair-setup', ed_public, 'application/octet-stream')
    if code != 200 or len(their_ed) != 32:
        if required:
            raise MirroringUnavailable('The TV did not accept pairing.')
        return None
    x_private, x_public = crypto.x25519_keypair()
    code, body = control.request('POST', '/pair-verify', b'\x01\x00\x00\x00' + x_public + ed_public,
                                 'application/octet-stream')
    if code != 200 or len(body) != 96:
        raise MirroringUnavailable('The TV did not accept pairing.')
    their_x, their_signature = body[:32], body[32:]
    secret = crypto.x25519_shared_secret(x_private, their_x)
    cipher = verify_cipher(secret)
    if not crypto.ed25519_verify(their_ed, their_x + x_public, cipher.crypt(their_signature)):
        raise AirPlayMirroringError('The TV did not prove which device it is.')
    ours = cipher.crypt(crypto.ed25519_sign(ed_private, x_public + their_x))
    code, _ = control.request('POST', '/pair-verify', b'\x00\x00\x00\x00' + ours, 'application/octet-stream')
    if code != 200:
        raise MirroringUnavailable('The TV did not accept pairing.')
    return secret


# --- Pairing with a television ---

_TV_PAIRING = (f'X-Apple-HKP: {TV_PAIRING_KIND}',)
# X-Apple-PD: the picture's key comes from this exchange's secret.
_TV_VERIFY = (*_TV_PAIRING, 'X-Apple-PD: 1')


def _pairing_step(control: Control, path: str, items: list[tuple[int, bytes]], headers: tuple[str, ...]) -> dict:
    code, body = control.request('POST', path, crypto.tlv8_encode(items), 'application/octet-stream', headers)
    if code != 200:
        raise Refused('pairing', code)
    try:
        reply = crypto.tlv8_decode(body)
    except ValueError:
        raise AirPlayMirroringError('The TV answered with something unexpected.') from None
    if crypto.TLV_ERROR in reply:
        raise Refused('pairing', 470)
    return reply


def new_identity() -> dict:
    private, public = crypto.ed25519_keypair()
    return {'client_id': str(uuid.uuid4()), 'client_ltsk': private.hex(), 'client_ltpk': public.hex()}


def _pair_setup(control: Control, code: str | None) -> dict:
    """Show the television an identity. With its code, the television proves
    it is the one showing the code and its key is kept beside ours. Without
    one, for a television that asks for none, nothing is proved either way:
    the password is the empty one and the identity lasts the session."""
    identity = new_identity()
    first = [(crypto.TLV_METHOD, b'\x00'), (crypto.TLV_STATE, b'\x01')]
    if code is None:
        first.append((crypto.TLV_FLAGS, struct.pack('<I', crypto.HAP_FLAG_TRANSIENT)))
    reply = _pairing_step(control, '/pair-setup', first, _TV_PAIRING)
    srp = crypto.HAPSRPClient('Pair-Setup', code or '')
    try:
        proof = srp.process_challenge(reply[crypto.TLV_SALT], reply[crypto.TLV_PUBLIC_KEY])
    except (KeyError, ValueError):
        raise AirPlayMirroringError('The TV answered with something unexpected.') from None
    reply = _pairing_step(control, '/pair-setup', [
        (crypto.TLV_STATE, b'\x03'), (crypto.TLV_PUBLIC_KEY, srp.public_key), (crypto.TLV_PROOF, proof),
    ], _TV_PAIRING)
    if (code is not None or crypto.TLV_PROOF in reply) and not srp.verify_server(reply.get(crypto.TLV_PROOF, b'')):
        raise AirPlayMirroringError('The TV did not prove which device it is.')

    def derived(what: str) -> bytes:
        return crypto.hkdf_sha512(srp.session_key, f'Pair-Setup-{what}-Salt'.encode(),
                                  f'Pair-Setup-{what}-Info'.encode(), 32)
    seal_key = derived('Encrypt')
    name = identity['client_id'].encode()
    public = bytes.fromhex(identity['client_ltpk'])
    ours = crypto.tlv8_encode([
        (crypto.TLV_IDENTIFIER, name), (crypto.TLV_PUBLIC_KEY, public),
        (crypto.TLV_SIGNATURE, crypto.ed25519_sign(bytes.fromhex(identity['client_ltsk']),
                                                   derived('Controller-Sign') + name + public)),
    ])
    reply = _pairing_step(control, '/pair-setup', [
        (crypto.TLV_ENCRYPTED_DATA, crypto.chacha20_poly1305_encrypt(seal_key, b'\x00\x00\x00\x00PS-Msg05', ours)),
        (crypto.TLV_STATE, b'\x05'),
    ], _TV_PAIRING)
    if code is None:
        return identity
    try:
        theirs = crypto.tlv8_decode(crypto.chacha20_poly1305_decrypt(
            seal_key, b'\x00\x00\x00\x00PS-Msg06', reply[crypto.TLV_ENCRYPTED_DATA]))
        their_name, their_key = theirs[crypto.TLV_IDENTIFIER], theirs[crypto.TLV_PUBLIC_KEY]
        proved = crypto.ed25519_verify(their_key, derived('Accessory-Sign') + their_name + their_key,
                                       theirs[crypto.TLV_SIGNATURE])
    except (KeyError, ValueError):
        proved = False
    if not proved:
        raise AirPlayMirroringError('The TV did not prove which device it is.')
    return {**identity, 'accessory_id': their_name.decode('utf-8', 'replace'), 'accessory_ltpk': their_key.hex()}


class CodePairing:
    """A television showing its code, until the code is typed here. What comes
    of it is the identity open_link() takes, in the form the casting service
    keeps for a receiver."""

    def __init__(self, host: str, port: int, *, on_save_pairing=None):
        self.on_save_pairing = on_save_pairing
        self.control = Control(host, port, device_id='02:00:00:00:00:00')
        self.control.headers = [f'User-Agent: {TV_USER_AGENT}']
        try:
            code, _ = self.control.request('POST', '/pair-pin-start', extra=_TV_PAIRING)
        except (OSError, AirPlayMirroringError):
            self.stop()
            raise AirPlayMirroringError('The TV did not answer.') from None
        if code not in (200, 453):              # 453: it will show the code in a moment
            self.stop()
            raise AirPlayMirroringError(f'The TV would not show a code (it answered {code}).')

    def complete_pin_pairing(self, code: str) -> dict:
        code = (code or '').strip()
        if not (code.isascii() and code.isdigit() and 4 <= len(code) <= 8):
            raise ValueError('Enter the pairing code displayed on the TV.')
        try:
            identity = _pair_setup(self.control, code)
        except Refused:
            raise ValueError('That is not the code on the TV.') from None
        except OSError:
            raise AirPlayMirroringError('The TV did not answer.') from None
        finally:
            self.stop()
        if self.on_save_pairing:
            self.on_save_pairing(identity)
        return identity

    def stop(self) -> None:
        try:
            self.control.sock.close()
        except OSError:
            pass


def is_television(features: int) -> bool:
    """Whether a receiver announcing these features is one mirrored to with an
    identity from CodePairing."""
    return bool(features & FEATURE_SCREEN and features & FEATURE_HOMEKIT_PAIRING and features & FEATURE_TELEVISION)


def verify_identity(control: Control, identity: dict) -> bytes:
    """Open a session with a television that has seen this identity before, in
    this session or when its code was entered. Returns the session's secret.
    `accessory_ltpk`, kept from the code, is the key the television must sign with."""
    try:
        private = bytes.fromhex(identity['client_ltsk'])
        name = str(identity['client_id']).encode()
        their_key = bytes.fromhex(identity.get('accessory_ltpk') or '')
    except (KeyError, TypeError, ValueError):
        raise PairingNeeded('The identity kept for this TV cannot be read.') from None
    x_private, x_public = crypto.x25519_keypair()
    reply = _pairing_step(control, '/pair-verify', [
        (crypto.TLV_STATE, b'\x01'), (crypto.TLV_PUBLIC_KEY, x_public),
    ], _TV_VERIFY)
    their_x = reply.get(crypto.TLV_PUBLIC_KEY, b'')[:32]
    if len(their_x) != 32:
        raise AirPlayMirroringError('The TV answered with something unexpected.')
    secret = crypto.x25519_shared_secret(x_private, their_x)
    key = crypto.hkdf_sha512(secret, b'Pair-Verify-Encrypt-Salt', b'Pair-Verify-Encrypt-Info', 32)
    if their_key:
        try:
            theirs = crypto.tlv8_decode(crypto.chacha20_poly1305_decrypt(
                key, b'\x00\x00\x00\x00PV-Msg02', reply[crypto.TLV_ENCRYPTED_DATA]))
            proved = crypto.ed25519_verify(their_key, their_x + theirs[crypto.TLV_IDENTIFIER] + x_public,
                                           theirs[crypto.TLV_SIGNATURE])
        except (KeyError, ValueError):
            proved = False
        if not proved:
            raise AirPlayMirroringError('The TV did not prove which device it is.')
    ours = crypto.tlv8_encode([
        (crypto.TLV_IDENTIFIER, name),
        (crypto.TLV_SIGNATURE, crypto.ed25519_sign(private, x_public + name + their_x)),
    ])
    _pairing_step(control, '/pair-verify', [
        (crypto.TLV_STATE, b'\x03'),
        (crypto.TLV_ENCRYPTED_DATA, crypto.chacha20_poly1305_encrypt(key, b'\x00\x00\x00\x00PV-Msg03', ours)),
    ], _TV_VERIFY)
    return secret


def pair_television(control: Control, info: dict, identity: dict | None) -> bytes:
    """The session's secret, from the identity kept for this television or, for
    one that asks for no code, from one made on the spot."""
    wants_code = bool(int(info.get('statusFlags') or 0) & (STATUS_PIN_REQUIRED | STATUS_PAIR_ONCE))
    if identity:
        try:
            return verify_identity(control, identity)
        except Refused:
            raise PairingNeeded('The TV no longer knows this computer.') from None
    if wants_code:
        raise PairingNeeded('The TV shows a code the first time.')
    try:
        return verify_identity(control, _pair_setup(control, None))
    except Refused as err:
        raise MirroringUnavailable(str(err)) from None


def send_key(control: Control) -> None:
    """The FairPlay exchange. A receiver that checks the key message refuses it
    here or at SETUP, and is not one this can mirror to."""
    kind = ('X-Apple-ET: 32',)             # FairPlay, as SETUP's `et` says again
    code, body = control.request('POST', '/fp-setup', FAIRPLAY_HELLO, 'application/octet-stream', kind)
    if code != 200 or len(body) != 142:
        raise MirroringUnavailable('The TV did not start the key exchange.')
    code, body = control.request('POST', '/fp-setup', FAIRPLAY_KEY_MESSAGE, 'application/octet-stream', kind)
    if code != 200 or body[12:] != FAIRPLAY_KEY_MESSAGE[144:]:
        raise MirroringUnavailable('The TV did not accept the key.')


_TIMESTAMPS = [{'name': n} for n in ('SubSu', 'BePxT', 'AfPxT', 'BefEn', 'EmEnc')]


def _session_uuid() -> str:
    return '-'.join(secrets.token_hex(n).upper() for n in (4, 2, 2, 2, 6))


def _picture_port(reply: dict) -> int:
    for stream in reply.get('streams') or ():
        if isinstance(stream, dict) and int(stream.get('type') or 0) == 110:
            return int(stream.get('dataPort') or 0)
    return 0


def _connect_picture(host: str, reply: dict) -> socket.socket:
    port = _picture_port(reply)
    if not port:
        raise AirPlayMirroringError('The TV did not open a connection for the picture.')
    data = socket.create_connection((host, port), timeout=SETUP_TIMEOUT)
    data.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
    return data


class _Opening:
    """The sockets of a link that is still being set up, closed together if it fails."""

    def __init__(self, control: Control):
        self.control = control
        self.clock = SenderClock(control.local_ip)
        self.data: socket.socket | None = None
        self.events: socket.socket | None = None
        self.spare: socket.socket | None = None

    def close(self) -> None:
        self.clock.close()
        for sock in (self.data, self.events, self.spare, self.control.sock):
            if sock is not None:
                sock.close()


def _open_original(host: str, opening: _Opening, info: dict, device_id: str, name: str) -> Link:
    control = opening.control
    secret = pair(control, required=bool(int(info.get('features') or 0) & FEATURE_LEGACY_PAIRING))
    send_key(control)
    key = FAIRPLAY_KEY if secret is None else _digest(FAIRPLAY_KEY, secret)

    url = f'rtsp://{control.local_ip}/{secrets.randbits(32)}'
    try:
        reply = control.plist('SETUP', url, {
            'deviceID': device_id, 'macAddress': device_id, 'model': SENDER_MODEL, 'name': name,
            'sessionUUID': _session_uuid(),
            'sourceVersion': SOURCE_VERSION, 'isScreenMirroringSession': True,
            'timingProtocol': 'NTP', 'timingPort': opening.clock.port,
            'et': 32, 'ekey': FAIRPLAY_WRAPPED_KEY, 'eiv': secrets.token_bytes(16),
        })
    except Refused as err:
        raise MirroringUnavailable(str(err)) from None
    event_port = int(reply.get('eventPort') or 0)
    if event_port:
        opening.events = socket.create_connection((host, event_port), timeout=SETUP_TIMEOUT)
    stream_id = secrets.randbits(63)
    reply = control.plist('SETUP', url, {'streams': [{
        'type': 110, 'streamConnectionID': stream_id, 'latencyMs': PLAYOUT_DELAY_MS,
        'timestampInfo': _TIMESTAMPS,
    }]})
    if not _picture_port(reply):
        raise AirPlayMirroringError('The TV did not open a connection for the picture.')
    code, _ = control.request('RECORD', url)
    if code != 200:
        raise AirPlayMirroringError(f'The TV refused to start mirroring (RECORD answered {code}).')
    opening.data = _connect_picture(host, reply)
    return Link(control, url, opening.data, opening.clock, stream_cipher(key, stream_id), opening.events)


def _takes_aac_eld(info: dict) -> bool:
    """Whether the receiver takes a screen's sound as AAC-ELD, which is what a
    sender offers first. It says so in a mask, or else in its features."""
    formats = info.get('supportedFormats')
    if isinstance(formats, dict) and formats:
        try:
            return bool(int(formats.get('screenStream') or 0) & SOUND_AAC_ELD)
        except (TypeError, ValueError):
            return False
    return bool(int(info.get('features') or 0) & FEATURE_AAC_ELD)


def _sound_stream(stream_id: int, port: int, *, aac_eld: bool, connections: bool) -> dict:
    """The sound stream a mirrored screen has. Nothing is sent on it here, but
    a television readies its session around both streams."""
    stream = {
        'type': 96, 'streamConnectionID': stream_id, 'sr': 44100,
        'ct': 8 if aac_eld else 2, 'spf': 480 if aac_eld else 352,
        'audioFormat': SOUND_AAC_ELD if aac_eld else SOUND_ALAC,
        'audioMode': 'default', 'usingScreen': True, 'redundantAudio': 2,
        'latencyMin': 0, 'latencyMax': TV_SOUND_DELAY_MS * 44100 // 1000,
        'shk': secrets.token_bytes(32),
    }
    if connections:
        stream.update({'isMedia': False, 'supportsDynamicStreamID': True, 'streamConnections': {
            'streamConnectionTypeRTP': {'streamConnectionKeyUseStreamEncryptionKey': True},
            'streamConnectionTypeRTCP': {'streamConnectionKeyPort': port},
        }})
    else:
        stream['controlPort'] = port
    return stream


def _open_television(host: str, port: int, opening: _Opening, info: dict, device_id: str, name: str,
                     identity: dict | None) -> Link:
    control = opening.control
    control.headers = [f'User-Agent: {TV_USER_AGENT}']
    secret = pair_television(control, info, identity)
    control.sealed = Sealed.control(secret)

    authority = f'[{host}]:{port}' if ':' in host else f'{host}:{port}'
    sound_id, picture_id = secrets.randbits(63), secrets.randbits(63)
    url = f'rtsp://{authority}/{sound_id}'
    session_uuid = _session_uuid()
    session = {
        'deviceID': device_id, 'macAddress': device_id, 'sessionUUID': session_uuid,
        'sourceVersion': TV_SOURCE_VERSION, 'isScreenMirroringSession': True,
        'timingProtocol': 'NTP', 'timingPort': opening.clock.port,
        'osBuildVersion': '13F69', 'model': 'Linux', 'name': name,
    }
    record, asked = True, False

    def heard(reply: dict) -> None:
        """What any answer to SETUP may carry: where to ask for the time and
        the connection the television sends its own requests down."""
        nonlocal record, asked
        if reply.get('skipRecord') is True:
            record = False
        their_clock = int(reply.get('timingPort') or 0)
        if their_clock and not asked:
            asked = True
            opening.clock.ask(host, their_clock)
        event_port = int(reply.get('eventPort') or 0)
        if event_port and opening.events is None:
            opening.events = socket.create_connection((host, event_port), timeout=SETUP_TIMEOUT)

    try:
        # The session first, then its streams. A television of an older design
        # refuses that and takes the session with its first stream.
        try:
            heard(control.plist('SETUP', url, {**session, 'updateSessionRequest': False,
                                               'combinedGetInfoWithControlSetup': True}))
            session = {}
        except Refused as err:
            if err.code not in SETUP_ORDER_REFUSED:
                raise
        opening.spare = socket.socket(opening.clock.sock.family, socket.SOCK_DGRAM)
        opening.spare.bind((control.local_ip, 0))
        spare_port = opening.spare.getsockname()[1]
        connections = bool(int(info.get('features') or 0) & FEATURE_STREAM_CONNECTIONS)
        aac_eld = _takes_aac_eld(info)
        try:
            reply = control.plist('SETUP', url, {**session, 'streams': [
                _sound_stream(sound_id, spare_port, aac_eld=aac_eld, connections=connections)]})
        except Refused as err:
            # The feature says which shape the description takes. Where the
            # television says otherwise, the other shape is tried once.
            if err.code not in SETUP_ORDER_REFUSED:
                raise
            reply = control.plist('SETUP', url, {**session, 'streams': [
                _sound_stream(sound_id, spare_port, aac_eld=aac_eld, connections=not connections)]})
        heard(reply)
        # The stream's own key and counter are sent as doubletake sends them,
        # halves of the control connection's keys. A television seals the
        # picture under the session's secret and uses neither.
        reply = control.plist('SETUP', f'rtsp://{authority}/{picture_id}', {'streams': [{
            'type': 110, 'streamConnectionID': picture_id, 'latencyMs': TV_PLAYOUT_DELAY_MS,
            'shk': control.sealed.write_key[:16], 'shiv': control.sealed.read_key[:16],
            'timestampInfo': _TIMESTAMPS,
        }]})
        heard(reply)
    except Refused as err:
        raise MirroringUnavailable(str(err)) from None
    opening.data = _connect_picture(host, reply)
    if record:
        code, _ = control.request('RECORD', url, extra=(
            f'Session: {session_uuid}', 'Range: npt=0-', 'RTP-Info: seq=0;rtptime=0'))
        if code != 200:
            raise AirPlayMirroringError(f'The TV refused to start mirroring (RECORD answered {code}).')
    return Link(control, url, opening.data, opening.clock, picture_cipher(secret, picture_id), opening.events,
                events_sealed=Sealed.events(secret), lead=TV_PLAYOUT_DELAY_MS / 1000, heartbeat=True,
                spare=opening.spare)


def open_link(host: str, port: int, *, name: str = 'LumenStep', identity: dict | None = None) -> Link:
    """Pair, agree on the picture's key and open the connection frames go down."""
    device_id = ':'.join(f'{b:02X}' for b in bytes([secrets.randbits(8) & 0xFE | 0x02]) + secrets.token_bytes(5))
    opening = _Opening(Control(host, port, device_id=device_id))
    try:
        info = read_info(opening.control)
        if check_receiver(info) == 'television':
            return _open_television(host, port, opening, info, device_id, name, identity)
        return _open_original(host, opening, info, device_id, name)
    except BaseException:
        opening.close()
        raise


# --- Sending ---

class _Frame:
    __slots__ = ('captured', 'key', 'config', 'payload')

    def __init__(self, captured: float, key: bool, config: tuple[bytes, bytes] | None, payload: bytes):
        self.captured = captured
        self.key = key
        self.config = config
        self.payload = payload


class MirroringSession:
    """Reads encoded frames from the capture program and keeps one receiver fed."""

    def __init__(self, link: Link, *, video_command: list[str], width: int, height: int,
                 bitrate: int = 4000000, emit=None, clock=time.monotonic):
        self.link = link
        self.clock = clock
        self.emit = emit or (lambda event: None)
        self.video_command = video_command
        self.width = width
        self.height = height
        self.max_bitrate = max(MIN_BITRATE, bitrate)
        self.bitrate = self.max_bitrate

        self.selector = selectors.DefaultSelector()
        self._wake_r, self._wake_w = socket.socketpair()
        self._wake_r.setblocking(False)
        self.selector.register(self._wake_r, selectors.EVENT_READ, self._read_wake)
        for sock, handler in ((link.data, self._data_ready), (link.control.sock, self._read_control),
                              (link.events, self._read_events)):
            if sock is not None:
                sock.setblocking(False)
                self.selector.register(sock, selectors.EVENT_READ, handler)
        self._want_write = False

        self.video_proc: subprocess.Popen | None = None
        self._video_buf = bytearray()
        self._queue: deque[_Frame] = deque()
        self._out: memoryview | None = None
        self._out_key = False
        self._sent_config: tuple[bytes, bytes] | None = None
        self._config: tuple[bytes, bytes] | None = None
        self._await_key = True              # the stream opens with a key frame
        self._key_asked = 0.0
        self._bitrate_changed = 0.0
        self._trouble = 0.0
        self._playing = False
        self._heard = 0.0
        self._next_feedback = 0.0
        self._next_heartbeat = math.inf     # from the first frame, where the link asks for them
        self._events_buf = bytearray()
        self._next_stats = 0.0
        self._stat = self._new_stat()
        self._stop = False
        self.error = ''

    @staticmethod
    def _new_stat() -> dict:
        return {'frames': 0, 'bytes': 0, 'dropped': 0, 'restarts': 0, 'keyRequests': 0}

    # Starting and stopping

    def stop(self) -> None:
        self._stop = True
        try:
            self._wake_w.send(b'x')
        except OSError:
            pass

    def _fail(self, message: str) -> None:
        if not self.error:
            self.error = message
        self._stop = True

    def close(self) -> None:
        proc, self.video_proc = self.video_proc, None
        if proc is not None:
            try:
                proc.stdin.close()               # the capture program ends with its input
            except OSError:
                pass
            for ask in (proc.terminate, proc.kill):
                try:
                    proc.wait(timeout=1.0)
                    break
                except subprocess.TimeoutExpired:
                    ask()
            else:
                proc.wait()
            proc.stdout.close()
        self.selector.close()
        control = self.link.control
        try:
            control.sock.settimeout(1.0)
            control.send('TEARDOWN', self.link.url)
        except OSError:
            pass
        self.link.close()
        self._wake_r.close()
        self._wake_w.close()

    # What arrives

    def _read_wake(self) -> None:
        try:
            self._wake_r.recv(64)
        except OSError:
            pass

    def _read_control(self) -> None:
        # Answers to /feedback: that they keep coming is all that is read from them.
        try:
            data = self.link.control.sock.recv(65536)
        except (BlockingIOError, InterruptedError):
            return
        except OSError:
            data = b''
        if not data:
            self._fail('The TV ended the session.')
            return
        self._heard = self.clock()

    def _read_events(self) -> None:
        """The television's own requests, about its clock and its volume. Each
        is answered, and none changes what is sent."""
        link = self.link
        try:
            data = link.events.recv(65536)
        except (BlockingIOError, InterruptedError):
            return
        except OSError:
            data = b''
        if not data:
            self.selector.unregister(link.events)
            return
        buf = self._events_buf
        try:
            buf += link.events_sealed.open(data) if link.events_sealed else data
            while True:
                end = buf.find(b'\r\n\r\n')
                if end < 0:
                    break
                cseq, length = '0', 0
                for line in bytes(buf[:end]).decode('latin-1').split('\r\n')[1:]:
                    header, _, value = line.partition(':')
                    if header.strip().lower() == 'cseq':
                        cseq = value.strip()
                    elif header.strip().lower() == 'content-length':
                        length = int(value.strip() or 0)
                if len(buf) < end + 4 + length:
                    break
                del buf[:end + 4 + length]
                answer = f'RTSP/1.0 200 OK\r\nCSeq: {cseq}\r\nContent-Length: 0\r\n\r\n'.encode('latin-1')
                link.events.sendall(link.events_sealed.seal(answer) if link.events_sealed else answer)
        except (AirPlayMirroringError, ValueError, OSError):
            self.selector.unregister(link.events)   # the picture does not depend on it

    def _command(self, line: str) -> None:
        proc = self.video_proc
        if proc is None:
            return
        try:
            proc.stdin.write(line.encode() + b'\n')
            proc.stdin.flush()
        except OSError:
            pass

    def _read_video(self) -> None:
        try:
            chunk = self.video_proc.stdout.read(1 << 20)
        except (BlockingIOError, InterruptedError):
            return
        if not chunk:
            if chunk is not None:
                self._fail('Screen capture stopped.')
            return
        buf = self._video_buf
        buf += chunk
        while len(buf) >= FRAME_HEADER_SIZE:
            if buf[:4] != FRAME_MAGIC:
                self._fail('Screen capture sent something unexpected.')
                return
            size, micros = struct.unpack_from('>IQ', buf, 8)
            if len(buf) < FRAME_HEADER_SIZE + size:
                break
            key = bool(buf[4] & 1)
            data = bytes(buf[FRAME_HEADER_SIZE:FRAME_HEADER_SIZE + size])
            del buf[:FRAME_HEADER_SIZE + size]
            self._video_frame(data, key, micros / 1e6)
        self._send()

    def _video_frame(self, data: bytes, key: bool, captured: float) -> None:
        sps = pps = None
        slices = []
        for unit in split_nal_units(data):
            kind = unit[0] & 0x1f
            if kind == 7:
                sps = unit
            elif kind == 8:
                pps = unit
            elif kind != 9:                     # access unit delimiters stay behind
                slices.append(unit)
        if sps and pps and len(sps) >= 4:
            self._config = (sps, pps)
        if not slices:
            return
        if self._await_key and not (key and self._config):
            self._stat['dropped'] += 1
            return
        self._await_key = False
        self._queue.append(_Frame(captured, key, self._config if key else None, length_prefixed(slices)))

    # What leaves

    def _next_bytes(self) -> bytes:
        frame = self._queue.popleft()
        cipher = self.link.cipher
        shown = frame.captured + self.link.lead
        out = b''
        if frame.config is not None and frame.config != self._sent_config:
            self._sent_config = frame.config
            out = codec_packet(*frame.config, self.width, self.height, shown)
        self._out_key = frame.key
        self._stat['frames'] += 1
        self._stat['bytes'] += len(frame.payload)
        # Frames are encrypted in the order they leave: one that is dropped
        # while it waits never touches the key stream or the count.
        header = packet_header(len(frame.payload) + cipher.overhead, PACKET_VIDEO,
                               OPTION_KEY_FRAME if frame.key else 0, shown)
        return out + header + cipher.crypt(frame.payload, header)

    def _send(self) -> None:
        blocked = False
        while not blocked and not self._stop:
            if self._out is None:
                if self.clock() >= self._next_heartbeat:
                    # Between two frames, never inside one.
                    self._next_heartbeat = self.clock() + HEARTBEAT_INTERVAL
                    self._out_key = False
                    self._out = memoryview(packet_header(0, PACKET_HEARTBEAT, OPTION_HEARTBEAT, 0))
                elif not self._queue:
                    break
                else:
                    self._out = memoryview(self._next_bytes())
            try:
                sent = self.link.data.send(self._out)
            except (BlockingIOError, InterruptedError):
                sent = 0
            except OSError:
                self._fail('The TV closed the picture.')
                return
            self._out = self._out[sent:]
            if not self._out:
                self._out = None
                if self._out_key and not self._playing:
                    self._playing = True
                    if self.link.heartbeat:
                        self._next_heartbeat = self.clock() + HEARTBEAT_INTERVAL
                    self.emit({'event': 'playing'})
            else:
                blocked = True
        if blocked != self._want_write and not self._stop:
            self._want_write = blocked
            events = selectors.EVENT_READ | (selectors.EVENT_WRITE if blocked else 0)
            self.selector.modify(self.link.data, events, self._data_ready)

    def _data_ready(self) -> None:
        # The receiver sends nothing on this connection: readable means closed.
        try:
            data = self.link.data.recv(4096)
        except (BlockingIOError, InterruptedError):
            data = None
        except OSError:
            data = b''
        if data == b'':
            self._fail('The TV closed the picture.')
            return
        self._send()

    # Keeping up

    def _set_bitrate(self, bitrate: int, now: float) -> None:
        self.bitrate = bitrate
        self._bitrate_changed = now
        self._command(f'B {bitrate}')        # a new bitrate starts with a key frame

    def _start_again(self, now: float) -> None:
        """Frames are waiting to leave faster than the network takes them. Drop
        the ones that have not started and go on from a key frame, with fewer bits."""
        self._stat['dropped'] += len(self._queue)
        self._queue.clear()
        self._await_key = True
        self._trouble = now
        self._stat['restarts'] += 1
        lower = max(MIN_BITRATE, int(self.bitrate * 0.6))
        if lower < self.bitrate and now - self._bitrate_changed >= BITRATE_HOLD_SECONDS:
            self._set_bitrate(lower, now)
        else:
            self._command('K')
        self._key_asked = now
        self.emit({'event': 'restart', 'reason': 'the TV fell behind', 'bitrate': self.bitrate})

    def _watch(self, now: float) -> None:
        if self._queue and now - self._queue[0].captured > LATE_SECONDS:
            self._start_again(now)
        elif self._await_key and now - self._key_asked > 0.5:
            self._key_asked = now
            self._stat['keyRequests'] += 1
            self._command('K')

        if now >= self._next_heartbeat and self._out is None:
            self._send()
        if now >= self._next_feedback:
            self._next_feedback = now + FEEDBACK_INTERVAL
            try:
                self.link.control.send('POST', '/feedback')
            except (BlockingIOError, InterruptedError):
                pass
            except OSError:
                self._fail('The TV ended the session.')
        if now - self._heard > RECEIVER_SILENCE_SECONDS:
            self._fail('The TV stopped answering.')

        if now >= self._next_stats:
            self._next_stats = now + STATS_INTERVAL
            if (self.bitrate < self.max_bitrate and now - self._trouble >= BITRATE_RAISE_SECONDS
                    and now - self._bitrate_changed >= BITRATE_RAISE_SECONDS):
                self._set_bitrate(min(self.max_bitrate, int(self.bitrate * 1.25)), now)
            stat, self._stat = self._stat, self._new_stat()
            self.emit({
                'event': 'stats',
                'fps': round(stat['frames'] / STATS_INTERVAL, 1),
                'kbps': int(stat['bytes'] * 8 / STATS_INTERVAL / 1000),
                'dropped': stat['dropped'], 'restarts': stat['restarts'],
                'keyRequests': stat['keyRequests'],
                'bitrate': self.bitrate, 'waiting': len(self._queue),
            })
        if self.video_proc is not None and self.video_proc.poll() is not None:
            self._fail('Screen capture stopped.')

    def run(self) -> None:
        now = self.clock()
        self._heard = now
        # A television counts from SETUP, and the first frame may be a while yet.
        self._next_feedback = now if self.link.heartbeat else now + FEEDBACK_INTERVAL
        self._next_stats = now + STATS_INTERVAL
        try:
            self.video_proc = subprocess.Popen(
                self.video_command, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                preexec_fn=_die_with_parent,
            )
            os.set_blocking(self.video_proc.stdout.fileno(), False)
            self.selector.register(self.video_proc.stdout, selectors.EVENT_READ, self._read_video)
            while not self._stop:
                self._watch(self.clock())
                if self._stop:
                    break
                for key, _ in self.selector.select(0.1):
                    key.data()
                    if self._stop:
                        break
        finally:
            self.close()
        if self.error:
            raise AirPlayMirroringError(self.error)


def main() -> int:
    config = json.loads(sys.stdin.readline())

    def emit(event: dict) -> None:
        sys.stdout.write(json.dumps(event, separators=(',', ':')) + '\n')
        sys.stdout.flush()

    identity = config.get('identity')
    try:
        link = open_link(config['host'], int(config['port']), name=str(config.get('name') or 'LumenStep'),
                         identity=identity if isinstance(identity, dict) else None)
    except MirroringUnavailable as err:
        emit({'event': 'error', 'code': 'unavailable', 'message': str(err)})
        return 2
    except PairingNeeded as err:
        emit({'event': 'error', 'code': 'pairing', 'message': str(err)})
        return 3
    except (AirPlayMirroringError, OSError) as err:
        message = str(err) if isinstance(err, AirPlayMirroringError) else 'The TV did not answer.'
        emit({'event': 'error', 'message': message})
        return 1
    session = MirroringSession(
        link, video_command=list(config['videoCommand']),
        width=int(config['width']), height=int(config['height']),
        bitrate=int(config.get('bitrate') or 4000000), emit=emit,
    )
    session.selector.register(sys.stdin, selectors.EVENT_READ, lambda: session.stop())
    signal.signal(signal.SIGTERM, lambda *_: session.stop())
    signal.signal(signal.SIGINT, lambda *_: session.stop())
    try:
        session.run()
    except AirPlayMirroringError as err:
        emit({'event': 'error', 'message': str(err)})
        return 1
    emit({'event': 'ended'})
    return 0


if __name__ == '__main__':
    sys.exit(main())
