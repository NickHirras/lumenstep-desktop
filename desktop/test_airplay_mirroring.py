# SPDX-License-Identifier: GPL-2.0-or-later
"""AirPlay screen mirroring: wire formats, and whole sessions against a stand-in
receiver over loopback with stand-ins for the capture programs.

The stand-in receivers are written from the same reading of the protocol as
the sender, so they show that the two agree and that the sender keeps its place
when frames are dropped and packets of sound are lost. The checks against
someone else's code are `uxplay` mode, which mirrors a real H.264 picture and a
tone to UxPlay and reads back what UxPlay decoded, and `doubletake` mode, which
pairs with and mirrors to the test receiver of the doubletake project as a
television with a code and as one without, and has it decode a picture and a
tone. `capture` mode runs the command that listens to this computer against
a real sound server with nothing to play on. Run them through
`desktop/airplay-test`, which gives them a container with no network.
"""
from __future__ import annotations

import array
import hashlib
import ctypes
import json
import math
import os
from pathlib import Path
import plistlib
import re
import shutil
import signal
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import time
import types
import unittest
import unittest.mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate()

import airplay_mirroring as am
import casting_crypto as crypto
import casting_protocols as proto

UXPLAY_FEATURES = 0x527FFEE6            # what UxPlay 1.71 announces
PAIRING_FEATURES = UXPLAY_FEATURES | am.FEATURE_LEGACY_PAIRING
TV_FEATURES = 0x18bcf46007f8ad0         # what a television with AirPlay built in announces
MAC_FEATURES = 0x38174fde4a7fcfd5       # what a Mac on macOS 26 announces
APPLE_TV_FEATURES = 0x3C177FDE4A7FDFD5
SPS = bytes.fromhex('6742c01fda014016ec0440000003004000000f03c60c92')
AAC_ELD_CONFIG = bytes.fromhex('f8e85000')      # what a receiver takes a screen's AAC-ELD to be (UxPlay's decoder is given it)
NEEDS_ENCODER = 'needs the FDK AAC library (libfdk-aac2t64, in non-free)'
PPS = bytes.fromhex('68ce3c80')


# --- A receiver to send to ---

class StandInReceiver:
    """An AirPlay receiver of the original kind: pairs, takes the wrapped key,
    asks for the time and decrypts what arrives on the picture connection.

    It takes the sound on two UDP ports, unless `sound` is False, and opens
    each packet as it was told to. The packets numbered in `lose` do not arrive
    the first time, and it asks for each again.

    One with a `password` answers nothing before it is proved, request by
    request, in `capitals` as the first AirPort Express has it."""

    def __init__(self, *, features: int = PAIRING_FEATURES, status: int = 0, pairs: bool = True,
                 checks_key: bool = False, reads: bool = True, sound: bool = True, lose: tuple[int, ...] = (),
                 password: str = '', capitals: bool = False):
        self.password, self.capitals = password, capitals
        self._nonce = ''
        self.turned_away: list[str] = []                # what was asked without the password
        self.takes_sound = sound
        self.lose = set(lose)
        self.sound: dict = {}                           # the stream as the sender described it
        self.sound_packets: list[dict] = []
        self.sound_copies: dict[int, int] = {}          # how often each packet came once more, the same
        self.sound_strays: list[int] = []               # packets that came once more and not the same
        self._sound_heard: dict[int, bytes] = {}
        self._asked_again: set[int] = set()
        self.sound_syncs: list[dict] = []
        self.sound_not_kept: list[int] = []             # what the sender said it no longer has
        self._sound_socks: tuple[socket.socket, ...] = ()
        self.features = features
        self.status = status
        self.pairs = pairs
        self.checks_key = checks_key
        self.reading = threading.Event()
        if reads:
            self.reading.set()
        self.frames: list[dict] = []
        self.configs: list[dict] = []
        self.requests: list[str] = []
        self.timing_replies: list[tuple[float, bytes]] = []
        self.setup: dict = {}
        self.paired = False
        self.torn_down = threading.Event()
        self._ed_private, self._ed_public = crypto.ed25519_keypair()
        self._secret: bytes | None = None
        self._verify = None
        self._their_ed = self._their_x = self._our_x = b''
        self._key_message = b''
        self._key = b''
        self._closed = False
        self._conn: socket.socket | None = None
        self._data_conn: socket.socket | None = None
        self._data_listener: socket.socket | None = None
        self._cipher = None
        self._sealed: am.Sealed | None = None       # the control connection, once a television has paired
        self._seal_next: am.Sealed | None = None
        self.heartbeats = 0
        self.feedback = 0
        self.listener = socket.socket()
        self.listener.bind(('127.0.0.1', 0))
        self.listener.listen(1)
        self.port = self.listener.getsockname()[1]
        self._threads = [threading.Thread(target=self._serve, daemon=True)]
        self._threads[0].start()

    def close(self) -> None:
        self._closed = True
        self.reading.set()
        for sock in (self.listener, self._conn, self._data_conn, self._data_listener, *self._sound_socks):
            if sock is not None:
                try:
                    sock.shutdown(socket.SHUT_RDWR)
                except OSError:
                    pass
                sock.close()

    def hang_up(self) -> None:
        """What a receiver does when someone else takes it over."""
        for sock in (self._data_conn, self._conn):
            if sock is not None:
                try:
                    sock.shutdown(socket.SHUT_RDWR)
                except OSError:
                    pass

    def wait_for(self, check, timeout: float = 8.0) -> bool:
        end = time.monotonic() + timeout
        while time.monotonic() < end:
            if check():
                return True
            time.sleep(0.02)
        return bool(check())

    # The control connection

    def _serve(self) -> None:
        """One sender at a time, as often as one calls."""
        while not self._closed:
            try:
                conn, _ = self.listener.accept()
            except OSError:
                return
            self._sealed = self._seal_next = None
            self._serve_one(conn)

    def _guards(self) -> bool:
        return bool(self.password)

    def _proved(self, method: str, path: str) -> bool:
        said = dict(re.findall(r'(\w+)="([^"]*)"', self.headers.get('authorization', '')))

        def md5(text: str) -> str:
            digest = hashlib.md5(text.encode()).hexdigest()
            return digest.upper() if self.capitals else digest
        if not self._nonce or said.get('nonce') != self._nonce or said['uri'] != path:
            return False
        known = md5(f'{said["username"]}:the one here:{self.password}')
        return ((said['username'] == 'iTunes') == self.capitals
                and said['response'] == md5(f'{known}:{self._nonce}:{md5(f"{method}:{path}")}'))

    def _serve_one(self, conn: socket.socket) -> None:
        self._conn = conn
        self._nonce = ''
        buf = b''

        def more() -> bytes:
            try:
                chunk = conn.recv(65536)
                while chunk and self._sealed is not None:
                    chunk = self._sealed.open(chunk)
                    if chunk:
                        break
                    chunk = conn.recv(65536)
                return chunk
            except (OSError, am.AirPlayMirroringError):
                return b''

        while not self._closed:
            while b'\r\n\r\n' not in buf:
                chunk = more()
                if not chunk:
                    return
                buf += chunk
            head, buf = buf.split(b'\r\n\r\n', 1)
            lines = head.decode('latin-1').split('\r\n')
            method, path = lines[0].split()[:2]
            headers = {k.strip().lower(): v.strip() for k, v in (line.split(':', 1) for line in lines[1:])}
            length = int(headers.get('content-length', 0))
            while len(buf) < length:
                chunk = more()
                if not chunk:
                    return
                buf += chunk
            body, buf = buf[:length], buf[length:]
            self.requests.append(f'{method} {path if path.startswith("/") else "session"}')
            self.headers = headers
            self.more_headers: list[str] = []
            if self._guards() and not self._proved(method, path):
                self._nonce = os.urandom(8).hex()
                self.more_headers = [f'WWW-Authenticate: Digest realm="the one here", nonce="{self._nonce}"']
                code, reply, kind = 401, b'', ''
                self.turned_away.append(path)
            else:
                code, reply, kind = self._answer(method, path, body)
            if code is None:
                conn.close()
                return
            text = {200: 'OK', 466: 'Key Management Error'}.get(code, 'Error')
            out = [f'RTSP/1.0 {code} {text}', f'CSeq: {headers.get("cseq", "0")}', 'Server: AirTunes/220.68',
                   f'Content-Length: {len(reply)}', *self.more_headers]
            if kind:
                out.append(f'Content-Type: {kind}')
            data = ('\r\n'.join(out) + '\r\n\r\n').encode() + reply
            try:
                conn.sendall(self._sealed.seal(data) if self._sealed else data)
            except OSError:
                return
            if self._seal_next is not None:         # from the request after the one that paired
                self._sealed, self._seal_next = self._seal_next, None

    def _answer(self, method: str, path: str, body: bytes):
        binary, plist = 'application/octet-stream', 'application/x-apple-binary-plist'
        if (method, path) == ('GET', '/info'):
            return 200, plistlib.dumps({'features': self.features, 'statusFlags': self.status, 'name': 'Stand-in',
                                        'model': 'AppleTV3,2', 'pk': self._ed_public},
                                       fmt=plistlib.FMT_BINARY), plist
        if (method, path) == ('POST', '/pair-setup'):
            if not self.pairs or len(body) != 32:
                return 404, b'', ''
            self._their_ed = body
            return 200, self._ed_public, binary
        if (method, path) == ('POST', '/pair-verify'):
            if body[:1] == b'\x01' and len(body) == 68:
                self._their_x, their_ed = body[4:36], body[36:68]
                if their_ed != self._their_ed:
                    return None, b'', ''
                private, self._our_x = crypto.x25519_keypair()
                self._secret = crypto.x25519_shared_secret(private, self._their_x)
                self._verify = am.verify_cipher(self._secret)
                signature = crypto.ed25519_sign(self._ed_private, self._our_x + self._their_x)
                return 200, self._our_x + self._verify.crypt(signature), binary
            if body[:1] == b'\x00' and len(body) == 68 and self._verify is not None:
                signature = self._verify.crypt(body[4:])
                if not crypto.ed25519_verify(self._their_ed, self._their_x + self._our_x, signature):
                    return None, b'', ''
                self.paired = True
                return 200, b'', binary
            return None, b'', ''
        if (method, path) == ('POST', '/fp-setup'):
            if len(body) == 16 and body[4] == 3:
                return 200, b'FPLY\x03\x01\x02\x00\x00\x00\x00\x82\x02' + body[14:15] + bytes(128), binary
            if len(body) == 164 and body[4] == 3:
                if self.checks_key:
                    return 466, b'', ''
                self._key_message = body
                return 200, b'FPLY\x03\x01\x04\x00\x00\x00\x00\x14' + body[144:], binary
            return 400, b'', ''
        if method == 'SETUP':
            request = plistlib.loads(body)
            if 'ekey' in request:
                self.setup = request
                known = (self._key_message, request['ekey']) == (am.FAIRPLAY_KEY_MESSAGE, am.FAIRPLAY_WRAPPED_KEY)
                self._key = am.FAIRPLAY_KEY if known else os.urandom(16)
                if self._secret is not None:
                    self._key = am._digest(self._key, self._secret)
                peer = (self._conn.getpeername()[0], int(request['timingPort']))
                thread = threading.Thread(target=self._ask_the_time, args=(peer,), daemon=True)
                self._threads.append(thread)
                thread.start()
                return 200, plistlib.dumps({'timingPort': 0, 'eventPort': 0}, fmt=plistlib.FMT_BINARY), plist
            stream = request['streams'][0]
            if stream['type'] == 96:
                if not self.takes_sound:
                    return 400, b'', ''
                self.sound = stream
                return 200, plistlib.dumps({'streams': [self._take_sound()]}, fmt=plistlib.FMT_BINARY), plist
            self._cipher = am.stream_cipher(self._key, int(stream['streamConnectionID']))
            self._data_listener = socket.socket()
            self._data_listener.bind(('127.0.0.1', 0))
            self._data_listener.listen(1)
            thread = threading.Thread(target=self._take_picture, daemon=True)
            self._threads.append(thread)
            thread.start()
            reply = {'streams': [{'type': 110, 'dataPort': self._data_listener.getsockname()[1]}]}
            return 200, plistlib.dumps(reply, fmt=plistlib.FMT_BINARY), plist
        if method == 'TEARDOWN':
            self.torn_down.set()
        return 200, b'', ''

    # Sound

    def _take_sound(self) -> dict:
        """Two ports for the sound, named in the shape the description came in."""
        self._sound_socks = (socket.socket(socket.AF_INET, socket.SOCK_DGRAM),
                             socket.socket(socket.AF_INET, socket.SOCK_DGRAM))
        ports = []
        for sock, control in zip(self._sound_socks, (False, True)):
            sock.bind(('127.0.0.1', 0))
            sock.settimeout(0.2)
            ports.append(sock.getsockname()[1])
            thread = threading.Thread(target=self._hear_sound, args=(sock, control), daemon=True)
            self._threads.append(thread)
            thread.start()
        if getattr(self, 'connections', False):
            return {'type': 96, 'streamConnections': {
                'streamConnectionTypeRTP': {'streamConnectionKeyPort': ports[0]},
                'streamConnectionTypeRTCP': {'streamConnectionKeyPort': ports[1]}}}
        return {'type': 96, 'dataPort': ports[0], 'controlPort': ports[1]}

    def ask_again(self, sequence: int, count: int = 1) -> None:
        described = self.sound
        port = described.get('controlPort') or described['streamConnections']['streamConnectionTypeRTCP'][
            'streamConnectionKeyPort']
        self._sound_socks[1].sendto(struct.pack('>BBHHH', 0x80, am.SOUND_AGAIN, 9, sequence, count),
                                    (self._conn.getpeername()[0], port))

    def _hear_sound(self, sock: socket.socket, control: bool) -> None:
        while not self._closed:
            try:
                packet, address = sock.recvfrom(4096)
            except TimeoutError:
                continue
            except OSError:
                return
            arrived = time.monotonic()
            if control and packet[1] == am.SOUND_SYNC:
                play, stamp, sample = struct.unpack_from('>IQI', packet, 4)
                self.sound_syncs.append({'first': packet[0] == 0x90, 'play': play, 'sample': sample,
                                         'time': stamp / (1 << 32) - am.NTP_UNIX_OFFSET, 'arrived': arrived})
                continue
            if control and len(packet) == 8:
                self.sound_not_kept.append(struct.unpack_from('>H', packet, 4)[0])
                continue
            if control:
                packet = packet[4:]                     # a packet sent again, behind the answer's own header
            sequence, sample = struct.unpack_from('>HI', packet, 2)
            if sequence in self.lose and not control:    # lost with each copy that follows it
                if sequence not in self._asked_again:
                    self._asked_again.add(sequence)
                    self.ask_again(sequence)
                continue
            if sequence in self._sound_heard:
                if self._sound_heard[sequence] == packet:
                    self.sound_copies[sequence] = self.sound_copies.get(sequence, 0) + 1
                else:
                    self.sound_strays.append(sequence)
                continue
            self._sound_heard[sequence] = packet
            frame, number = self._open_sound(packet)
            self.sound_packets.append({
                'sequence': sequence, 'sample': sample, 'frame': frame, 'again': control,
                'pcm': plain_alac(frame) if self.sound.get('ct') == 2 else None,
                'arrived': arrived, 'size': len(packet), 'number': number, 'kind': packet[:2], 'from': address[1],
            })

    def _open_sound(self, packet: bytes) -> tuple[bytes, int | None]:
        """The ALAC packet inside, read through AES-128 as far as its whole blocks go."""
        whole = (len(packet) - 12) // 16 * 16
        return crypto.aes128_cbc(self._key, self.setup['eiv'], packet[12:12 + whole], decrypt=True) + packet[12 + whole:], None

    # Time and picture

    def _ask_the_time(self, peer) -> None:
        sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        sock.settimeout(0.5)
        try:
            while not self._closed:
                sent = time.monotonic()
                question = b'\x80\xd2\x00\x07' + bytes(20) + struct.pack('>Q', am.fixed_time(sent))
                try:
                    sock.sendto(question, peer)
                    self.timing_replies.append((sent, sock.recv(128)))
                except OSError:
                    pass
                time.sleep(0.2)
        finally:
            sock.close()

    def _read(self, size: int) -> bytes | None:
        data = b''
        while len(data) < size:
            try:
                chunk = self._data_conn.recv(size - len(data))
            except OSError:
                return None
            if not chunk:
                return None
            data += chunk
        return data

    def _open(self, header: bytes, payload: bytes) -> bytes:
        return self._cipher.crypt(payload)

    def _take_picture(self) -> None:
        try:
            self._data_conn, _ = self._data_listener.accept()
        except OSError:
            return
        while not self._closed:
            self.reading.wait()
            header = self._read(am.PACKET_HEADER_SIZE)
            if header is None:
                return
            size, kind, option, stamp = struct.unpack_from('<IHHQ', header)
            payload = self._read(size)
            if payload is None:
                return
            seconds = (stamp >> 32) + (stamp & 0xFFFFFFFF) / (1 << 32)
            if kind == am.PACKET_HEARTBEAT:
                self.heartbeats += 1
                continue
            if kind == am.PACKET_CODEC:
                sps_size = struct.unpack_from('>H', payload, 6)[0]
                pps_size = struct.unpack_from('>H', payload, 9 + sps_size)[0]
                self.configs.append({
                    'time': seconds, 'option': option, 'after': len(self.frames),
                    'sps': payload[8:8 + sps_size], 'pps': payload[11 + sps_size:11 + sps_size + pps_size],
                    'size': struct.unpack_from('<ff', header, 56),
                })
                continue
            clear = self._open(header, payload)
            units, at, whole = [], 0, True
            while at < len(clear):
                length = struct.unpack_from('>I', clear, at)[0]
                at += 4
                if at + length > len(clear) or length == 0 or clear[at] & 0x80:
                    whole = False
                    break
                units.append(clear[at:at + length])
                at += length
            frame = {'time': seconds, 'key': bool(option & am.OPTION_KEY_FRAME), 'whole': whole,
                     'units': units, 'arrived': time.monotonic()}
            if whole and units:
                text = units[-1][1:].split(b'\xaa', 1)[0].decode('ascii', 'replace').split()
                if len(text) == 2:
                    frame['number'], frame['captured'] = int(text[0]), int(text[1]) / 1e6
            self.frames.append(frame)


class StandInTelevision(StandInReceiver):
    """A television with AirPlay built in: it pairs as a HomeKit accessory
    does, with `code` on its screen or with none, takes its requests sealed
    from then on and opens each frame with the session's secret.

    `order` is 'session' for one that takes the session before its streams and
    'stream' for the older design that takes it with the first stream.
    `connections` is the shape of sound stream it accepts, `clock` the clock
    protocol it insists on.

    It opens each packet of sound with the key the stream's description gave.
    `sound_formats` is the mask of what it says it takes as a screen's sound,
    where it says more than its features do, which announce both ALAC and
    AAC-ELD as televisions do. `refuses_sound` is a form it refuses all the
    same, as the description numbers it. `record_last` makes one that is started only
    after its streams. `volume` is what it reports, None for one that has none
    to report. `plays` makes one with a player for videos, which is told things
    with `player` and says things through report().

    One of Apple's with a password is paired with by it as by a code (`code`
    and a status of 0x84). `password` makes one that asks for it once paired."""

    def __init__(self, *, code: str | None = None, order: str = 'session', connections: bool = False,
                 clock: str = 'NTP', features: int = TV_FEATURES, sound_formats: int | None = None,
                 refuses_sound: int = 0, record_last: bool = False, volume: float | None = -22.5,
                 plays: bool = False, **options):
        self.code = code
        self.asked, self.allowed = threading.Event(), threading.Event()
        self.allowed.set()                              # cleared, it waits for the person at it before it shows a code
        self.cast_allowed: bool | None = True           # None until the person at it has said whether this cast may start
        self.asked_to_cast = threading.Event()
        self.plays = plays
        self.player: list[dict] = []                    # what its player was told
        self.reports: am.Sealed | None = None
        self.record_last = record_last
        self.recorded_before: list[str] = []            # the streams not yet set up when it was started
        self.refuses_sound = refuses_sound
        self.order = order
        self.connections = connections
        self.clock = clock
        self.sound_formats = sound_formats
        self.volume = volume
        self.volume_requests: list[str] = []
        self.showing_code = False
        self.wait_after_wrong = 1                       # seconds, as a Mac has it at first
        self._not_before = 0.0
        self.controllers: dict[bytes, bytes] = {}       # who has paired: name to key
        self.name = b'AA:BB:CC:00:11:22'
        self.session: dict = {}
        self.picture: dict = {}
        self.record: dict = {}
        self.clock_questions: list[bytes] = []
        self.event_answers: list[str] = []
        self._srp = None
        self._picture_key = b''
        self._opened = 0
        self._verifying: tuple[bytes, bytes, bytes] | None = None
        self._events_listener: socket.socket | None = None
        self._events_conn: socket.socket | None = None
        self._clock_sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self._clock_sock.bind(('127.0.0.1', 0))
        self._clock_sock.settimeout(0.2)
        super().__init__(features=features, status=0x244 if code else 0x44, **options)
        thread = threading.Thread(target=self._hear_the_clock, daemon=True)
        self._threads.append(thread)
        thread.start()

    def close(self) -> None:
        super().close()
        for sock in (self._events_listener, self._events_conn, self._clock_sock):
            if sock is not None:
                sock.close()

    def _guards(self) -> bool:
        return super()._guards() and self._sealed is not None

    def knows(self, identity: dict) -> None:
        self.controllers[identity['client_id'].encode()] = bytes.fromhex(identity['client_ltpk'])

    @property
    def identity_key(self) -> str:
        return self._ed_public.hex()

    # Pairing

    @staticmethod
    def _steps(state: int, *items: tuple[int, bytes]) -> tuple[int, bytes, str]:
        return 200, crypto.tlv8_encode([(crypto.TLV_STATE, bytes([state])), *items]), 'application/octet-stream'

    def _pair_setup(self, body: bytes):
        step = crypto.tlv8_decode(body)
        state = step[crypto.TLV_STATE][0]
        refused = (crypto.TLV_ERROR, b'\x02')
        put_off = (crypto.TLV_RETRY_DELAY, bytes([self.wait_after_wrong]))
        if state == 1 and time.monotonic() < self._not_before:
            return self._steps(2, (crypto.TLV_ERROR, b'\x03'), put_off)
        if state == 1:
            flag = step.get(crypto.TLV_FLAGS, b'')
            passing = int.from_bytes(flag, 'little') == crypto.HAP_FLAG_TRANSIENT
            if passing and self.code:
                return self._steps(2, refused)          # a code is not got round by asking for none
            speaker = not am.shows_pictures(self.features)
            self._in_passing = passing and (speaker or not self.features & am.FEATURE_TELEVISION)
            if self._in_passing and len(flag) != 1:         # taken for no flag by some
                return 470, b'', ''
            if self._in_passing != (self.headers.get('x-apple-hkp') == '4'):
                return 470, b'', ''
            self._srp = crypto.HAPSRPServer('Pair-Setup', '3939' if self._in_passing else self.code or '')
            return self._steps(2, (crypto.TLV_SALT, self._srp.salt), (crypto.TLV_PUBLIC_KEY, self._srp.public_key))
        if state == 3:
            try:
                proof = self._srp.verify_client(step[crypto.TLV_PUBLIC_KEY], step[crypto.TLV_PROOF])
            except ValueError:
                self._not_before = time.monotonic() + self.wait_after_wrong
                return self._steps(4, refused, put_off)
            if self._in_passing:                        # one of Apple's own: this is all, and lasts the session
                self.paired = True
                self._begin(self._srp.session_key)
            return self._steps(4, (crypto.TLV_PROOF, proof))
        key = self._srp.session_key

        def derived(what: str) -> bytes:
            return crypto.hkdf_sha512(key, f'Pair-Setup-{what}-Salt'.encode(), f'Pair-Setup-{what}-Info'.encode(), 32)
        theirs = crypto.tlv8_decode(crypto.chacha20_poly1305_decrypt(
            derived('Encrypt'), b'\x00\x00\x00\x00PS-Msg05', step[crypto.TLV_ENCRYPTED_DATA]))
        name, public = theirs[crypto.TLV_IDENTIFIER], theirs[crypto.TLV_PUBLIC_KEY]
        if not crypto.ed25519_verify(public, derived('Controller-Sign') + name + public, theirs[crypto.TLV_SIGNATURE]):
            return self._steps(6, refused)
        self.controllers[name] = public
        ours = crypto.tlv8_encode([
            (crypto.TLV_IDENTIFIER, self.name), (crypto.TLV_PUBLIC_KEY, self._ed_public),
            (crypto.TLV_SIGNATURE, crypto.ed25519_sign(self._ed_private,
                                                       derived('Accessory-Sign') + self.name + self._ed_public)),
        ])
        return self._steps(6, (crypto.TLV_ENCRYPTED_DATA, crypto.chacha20_poly1305_encrypt(
            derived('Encrypt'), b'\x00\x00\x00\x00PS-Msg06', ours)))

    def _pair_verify(self, body: bytes):
        step = crypto.tlv8_decode(body)
        if step[crypto.TLV_STATE][0] == 1:
            their_x = step[crypto.TLV_PUBLIC_KEY]
            private, our_x = crypto.x25519_keypair()
            secret = crypto.x25519_shared_secret(private, their_x)
            key = crypto.hkdf_sha512(secret, b'Pair-Verify-Encrypt-Salt', b'Pair-Verify-Encrypt-Info', 32)
            self._verifying = (their_x, our_x, secret)
            ours = crypto.tlv8_encode([
                (crypto.TLV_IDENTIFIER, self.name),
                (crypto.TLV_SIGNATURE, crypto.ed25519_sign(self._ed_private, our_x + self.name + their_x)),
            ])
            return self._steps(2, (crypto.TLV_PUBLIC_KEY, our_x), (crypto.TLV_ENCRYPTED_DATA,
                               crypto.chacha20_poly1305_encrypt(key, b'\x00\x00\x00\x00PV-Msg02', ours)))
        their_x, our_x, secret = self._verifying
        key = crypto.hkdf_sha512(secret, b'Pair-Verify-Encrypt-Salt', b'Pair-Verify-Encrypt-Info', 32)
        theirs = crypto.tlv8_decode(crypto.chacha20_poly1305_decrypt(
            key, b'\x00\x00\x00\x00PV-Msg03', step[crypto.TLV_ENCRYPTED_DATA]))
        name = theirs[crypto.TLV_IDENTIFIER]
        known = self.controllers.get(name)
        if known is None or not crypto.ed25519_verify(known, their_x + name + our_x, theirs[crypto.TLV_SIGNATURE]):
            return self._steps(4, (crypto.TLV_ERROR, b'\x02'))
        self.paired = True
        self._begin(secret)
        return self._steps(4)

    def _begin(self, secret: bytes) -> None:
        self._secret = secret
        ours = am.Sealed.control(secret)                # the sender's two keys, the other way round
        self._seal_next = am.Sealed(ours.read_key, ours.write_key)

    # The session

    def _answer(self, method: str, path: str, body: bytes):
        plist = 'application/x-apple-binary-plist'

        def answer(reply: dict):
            return 200, plistlib.dumps(reply, fmt=plistlib.FMT_BINARY), plist
        if (method, path) == ('GET', '/info'):
            formats = {} if self.sound_formats is None else {'supportedFormats': {'screenStream': self.sound_formats}}
            return answer({'features': self.features, 'statusFlags': self.status, 'name': 'Stand-in',
                           'model': 'Television', 'sourceVersion': '377.40.00', 'pk': self._ed_public, **formats})
        if (method, path) == ('POST', '/pair-pin-start'):
            self.asked.set()
            if not self.allowed.wait(10.0):
                return 403, b'', ''
            self.showing_code = bool(self.code)
            return (200, b'', '') if self.code else (404, b'', '')
        if (method, path) == ('POST', '/pair-setup'):
            return (400, b'', '') if len(body) == 32 else self._pair_setup(body)     # not a bare key
        if (method, path) == ('POST', '/pair-verify'):
            return self._pair_verify(body)
        if self._sealed is None:
            return 403, b'', ''                         # nothing else is said in the open
        if method == 'SETUP':
            request = plistlib.loads(body)
            streams = request.get('streams') or []
            reply: dict = {}
            if 'timingProtocol' in request:
                if not streams and self.order == 'stream':
                    return 455, b'', ''
                if request['timingProtocol'] != self.clock:
                    return 400, b'', ''
                self.asked_to_cast.set()
                self.wait_for(lambda: self.cast_allowed is not None, 10.0)
                if not self.cast_allowed:
                    return 400, b'', ''
                self.session = request
                peer = (self._conn.getpeername()[0], int(request['timingPort']))
                thread = threading.Thread(target=self._ask_the_time, args=(peer,), daemon=True)
                self._threads.append(thread)
                thread.start()
                self._events_listener = socket.socket()
                self._events_listener.bind(('127.0.0.1', 0))
                self._events_listener.listen(1)
                thread = threading.Thread(target=self._send_an_event, daemon=True)
                self._threads.append(thread)
                thread.start()
                reply.update(eventPort=self._events_listener.getsockname()[1],
                             timingPort=self._clock_sock.getsockname()[1])
            elif not self.session:
                return 455, b'', ''
            for stream in streams:
                if stream['type'] == 96:
                    if ('streamConnections' in stream) != self.connections or ('controlPort' in stream) == self.connections:
                        return 400, b'', ''
                    if stream['ct'] == self.refuses_sound:
                        return 415, b'', ''
                    self.sound = stream
                    reply['streams'] = [self._take_sound()]
                elif stream['type'] == 110:
                    if not self.sound:
                        return 455, b'', ''
                    self.picture = stream
                    self._picture_key = am.picture_cipher(self._secret, int(stream['streamConnectionID'])).key
                    self._data_listener = socket.socket()
                    self._data_listener.bind(('127.0.0.1', 0))
                    self._data_listener.listen(1)
                    thread = threading.Thread(target=self._take_picture, daemon=True)
                    self._threads.append(thread)
                    thread.start()
                    reply['streams'] = [{'type': 110, 'dataPort': self._data_listener.getsockname()[1]}]
                elif stream['type'] == 130:
                    if not self.plays or not self.record:
                        return 501, b'', ''
                    self.stream = stream
                    reply['streams'] = [{'type': 130, 'streamID': 7}]
            return answer(reply)
        if method == 'RECORD':
            if not self.session or (self.record_last and not self.picture):
                return 455, b'', ''
            self.record = dict(self.headers)
            self.recorded_before = [name for name in ('sound', 'picture') if not getattr(self, name)]
        elif method in ('GET_PARAMETER', 'SET_PARAMETER'):
            self.volume_requests.append(f'{method} {body.decode().strip()}')
            if method == 'GET_PARAMETER':
                return (400, b'', '') if self.volume is None else (200, f'volume: {self.volume:.6f}\r\n'.encode(),
                                                                   'text/parameters')
        elif (method, path) == ('POST', '/feedback'):
            self.feedback += 1
        elif (method, path) == ('POST', '/command'):
            if self.headers.get('x-apple-streamid') != '7':
                return 500, b'', ''
            self.player.append(plistlib.loads(plistlib.loads(body)['params']['data']))
        elif method == 'TEARDOWN':
            self.torn_down.set()
        return 200, b'', ''

    def _open(self, header: bytes, payload: bytes) -> bytes:
        try:
            clear = crypto.chacha20_poly1305_decrypt(self._picture_key, am._counted(self._opened), payload, aad=header)
        except ValueError:
            clear = b''                                 # counted as a frame that is not whole
        self._opened += 1
        return clear

    def _open_sound(self, packet: bytes) -> tuple[bytes, int | None]:
        """Opened with the stream's key and the number behind the seal, the sample count signed with it."""
        try:
            frame = crypto.chacha20_poly1305_decrypt(self.sound['shk'], bytes(4) + packet[-8:], packet[12:-8],
                                                     aad=packet[4:12])
        except ValueError:
            frame = b''
        return frame, int.from_bytes(packet[-8:], 'little')

    def _hear_the_clock(self) -> None:
        """The sender's own questions, at the port named in the answer to SETUP."""
        while not self._closed:
            try:
                question, address = self._clock_sock.recvfrom(128)
            except TimeoutError:
                continue
            except OSError:
                return
            self.clock_questions.append(question)
            self._clock_sock.sendto(b'\x80\xd3' + question[2:8] + question[24:32] + bytes(16), address)

    def report(self, **what) -> None:
        """Something its player says, on the connection it asks its questions on."""
        body = plistlib.dumps({'params': {'data': plistlib.dumps(what, fmt=plistlib.FMT_BINARY)}}, fmt=plistlib.FMT_BINARY)
        self._events_conn.sendall(self.reports.seal(
            f'POST /command RTSP/1.0\r\nCSeq: 8\r\nContent-Length: {len(body)}\r\n\r\n'.encode() + body))

    def _send_an_event(self) -> None:
        """Ask the sender something on the connection it opens for that, as a
        television does about its clock and volume."""
        try:
            conn, _ = self._events_listener.accept()
        except OSError:
            return
        keys = am.Sealed.events(self._secret)
        sealed = am.Sealed(keys.read_key, keys.write_key)
        body = plistlib.dumps({'type': 'updateInfo', 'value': {'padding': 'x' * 1500}}, fmt=plistlib.FMT_BINARY)
        conn.settimeout(4.0)
        try:
            conn.sendall(sealed.seal(b'POST /command RTSP/1.0\r\nCSeq: 7\r\nContent-Type: application/x-apple-binary-plist'
                                     b'\r\nContent-Length: ' + str(len(body)).encode() + b'\r\n\r\n' + body))
            answer = b''
            while b'\r\n\r\n' not in answer:
                chunk = conn.recv(4096)
                if not chunk:
                    break
                answer += sealed.open(chunk)
            self.event_answers.append(answer.decode('latin-1'))
        except (OSError, am.AirPlayMirroringError):
            pass
        self.reports = sealed
        self._events_conn = conn                        # held open, as a television holds it


def plain_alac(frame: bytes) -> bytes | None:
    """The samples of an ALAC packet that stores them uncompressed, read field
    by field as a decoder reads them. None for anything else."""
    bits, left = int.from_bytes(frame, 'big'), len(frame) * 8

    def take(size: int) -> int:
        nonlocal left
        left -= size
        return bits >> left & (1 << size) - 1 if left >= 0 else -1
    pair, _, _, sized, shift, stored = take(3), take(4), take(12), take(1), take(2), take(1)
    if (pair, sized, shift, stored) != (1, 1, 0, 1):
        return None
    count = take(32)
    if not 0 < count <= 4096 or left < count * 32 + 3:
        return None
    pcm = take(count * 32).to_bytes(count * 4, 'big')
    return pcm if take(3) == 7 else None


# --- A capture program to read from ---

CAPTURE_PROGRAM = r'''
import os, select, struct, sys, time
log = open(sys.argv[1], 'a', buffering=1)
fps = float(sys.argv[3])
out = sys.stdout.buffer
units = []                              # a real picture: the access units of an Annex B file
if sys.argv[2] != 'drawn':
    unit = b''
    data = open(sys.argv[2], 'rb').read()
    marks = [i for i in range(len(data) - 5) if data[i:i + 4] == b'\0\0\0\1' and data[i + 4] & 31 == 9]
    units = [data[a:b] for a, b in zip(marks, marks[1:] + [len(data)])]
size = int(sys.argv[4])
start_code = b'\0\0\0\1'
sps, pps = bytes.fromhex(sys.argv[5]), bytes.fromhex(sys.argv[6])
key = True
n = 0
start = time.monotonic()
while not units or n < len(units):
    wait = start + n / fps - time.monotonic()
    ready, _, _ = select.select([0], [], [], max(0.0, wait))
    if ready:
        line = os.read(0, 256)
        if not line:
            sys.exit(0)
        for command in line.decode().split():
            log.write(command + '\n')
        if line[:1] in (b'K', b'B'):
            key = True
        continue
    micros = int(time.monotonic() * 1e6)
    if units:
        body = units[n]
        key = any(body[i + 3] & 31 == 5 for i in range(len(body) - 4) if body[i:i + 3] == b'\0\0\1')
    else:
        text = ('%d %d' % (n, micros)).encode()
        picture = bytes([0x65 if key else 0x41]) + text + b'\xaa' * (size - len(text))
        body = start_code + b'\x09\xf0' + (start_code + sps + start_code + pps if key else b'') + start_code + picture
    out.write(b'LSC1' + bytes([1 if key else 0, 0, 0, 0]) + struct.pack('>IQ', len(body), micros) + body)
    out.flush()
    key = False
    n += 1
while os.read(0, 256):
    pass
'''


def capture_command(log: Path, *, source: str = 'drawn', fps: float = 30, size: int = 1200) -> list[str]:
    return [sys.executable, '-c', CAPTURE_PROGRAM, str(log), source, str(fps), str(size), SPS.hex(), PPS.hex()]


# What plays on the computer: each sample says which it is, left the low half of
# its number and right the high half. Pieces leave at the pace they would be heard.
SOUND_PROGRAM = r'''
import struct, sys, time
out = sys.stdout.buffer
piece, limit = int(sys.argv[2]), int(sys.argv[3])
start = time.monotonic()
with open(sys.argv[1], 'w') as log:
    log.write(repr(start))
n = 0
try:
    while not limit or n < limit:
        n += piece
        wait = start + n / 44100 - time.monotonic()
        if wait > 0:
            time.sleep(wait)
        out.write(b''.join(struct.pack('>HH', i & 0xffff, i >> 16) for i in range(n - piece, n)))
        out.flush()
except BrokenPipeError:
    pass
'''


def sound_command(log: Path, *, piece: int = 441, limit: int = 0) -> list[str]:
    """`piece` samples at a time, ending after `limit` of them where one is given."""
    return [sys.executable, '-c', SOUND_PROGRAM, str(log), str(piece), str(limit)]


def sound_samples(first: int, count: int = am.SOUND_FRAME) -> bytes:
    return b''.join(struct.pack('>HH', i & 0xffff, i >> 16) for i in range(first, first + count))


class StandInEncoder:
    """In place of the AAC-ELD encoder, where a test is of what is done with
    its frames: it holds the first frame back and names the rest in turn."""

    FRAME = 480
    delay = 240
    made: list['StandInEncoder'] = []

    def __init__(self):
        self.given: list[bytes] = []
        self.closed = False
        self.made.append(self)

    @classmethod
    def available(cls) -> bool:
        return True

    def encode(self, pcm: bytes) -> bytes:
        self.given.append(pcm)
        return b'' if len(self.given) == 1 else b'frame %d' % len(self.given)

    def close(self) -> None:
        self.closed = True


def decode_aac_eld(frames: list[bytes]) -> tuple[list[int], list[int]]:
    """The left and right samples a receiver's decoder makes of AAC-ELD frames,
    told of the stream only what receivers take it to be. The decoder is the
    FDK AAC library's own."""
    library = ctypes.CDLL('libfdk-aac.so.2')
    library.aacDecoder_Open.restype = ctypes.c_void_p
    library.aacDecoder_Open.argtypes = [ctypes.c_int, ctypes.c_uint]
    library.aacDecoder_ConfigRaw.argtypes = [ctypes.c_void_p] * 3
    library.aacDecoder_Fill.argtypes = [ctypes.c_void_p] * 4
    library.aacDecoder_DecodeFrame.argtypes = [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_int, ctypes.c_uint]
    library.aacDecoder_Close.argtypes = [ctypes.c_void_p]

    def given(data: bytes):
        held = ctypes.create_string_buffer(data, len(data))
        return held, (ctypes.c_void_p * 1)(ctypes.addressof(held)), (ctypes.c_uint * 1)(len(data))
    decoder = library.aacDecoder_Open(0, 1)             # each frame on its own, as a packet carries it
    try:
        held, where, size = given(AAC_ELD_CONFIG)
        assert library.aacDecoder_ConfigRaw(decoder, where, size) == 0
        out = (ctypes.c_short * 4096)()
        samples = array.array('h')
        for frame in frames:
            held, where, size = given(frame)
            assert library.aacDecoder_Fill(decoder, where, size, ctypes.byref(ctypes.c_uint(len(frame)))) == 0
            error = library.aacDecoder_DecodeFrame(decoder, out, len(out), 0)
            assert error == 0, hex(error)
            samples.extend(out[:2 * am.AacEld.FRAME])
    finally:
        library.aacDecoder_Close(decoder)
    return list(samples[0::2]), list(samples[1::2])


class Sender:
    """The sender as the casting service runs it: a program fed one line of JSON."""

    def __init__(self, port: int, command: list[str], *, bitrate: int = 4000000, identity: dict | None = None,
                 sound: list[str] | None = None, **more):
        self.events: list[dict] = []
        self.proc = subprocess.Popen(
            [sys.executable, '-B', str(Path(__file__).with_name('airplay_mirroring.py'))],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True,
        )
        self.proc.stdin.write(json.dumps({'host': '127.0.0.1', 'port': port, 'videoCommand': command,
                                          'width': 1280, 'height': 720, 'bitrate': bitrate,
                                          'identity': identity, 'soundCommand': sound, **more}) + '\n')
        self.proc.stdin.flush()
        self._reader = threading.Thread(target=self._read, daemon=True)
        self._reader.start()

    def _read(self) -> None:
        for line in self.proc.stdout:
            self.events.append(json.loads(line))

    def named(self, kind: str) -> list[dict]:
        return [event for event in self.events if event['event'] == kind]

    def wait_for(self, kind: str, timeout: float = 8.0) -> dict | None:
        end = time.monotonic() + timeout
        while time.monotonic() < end and not self.named(kind):
            if self.proc.poll() is not None:
                self._reader.join(timeout=2.0)
                break
            time.sleep(0.02)
        found = self.named(kind)
        return found[0] if found else None

    def stop(self) -> int:
        try:
            self.proc.stdin.close()
        except OSError:
            pass
        try:
            code = self.proc.wait(timeout=8.0)
        except subprocess.TimeoutExpired:
            self.proc.kill()
            code = self.proc.wait()
        self._reader.join(timeout=2.0)
        self.proc.stdout.close()
        return code


def asked_for_code(host: str, port: int, **options) -> am.CodePairing:
    pairing = am.CodePairing(host, port, **options)
    pairing.begin_pin_pairing()
    return pairing


class PortTests(unittest.TestCase):
    def test_a_port_that_cannot_be_is_a_plain_failure(self):
        for port in (-1, 65536, 700000):
            picture = {'streams': [{'type': 110, 'dataPort': port}]}
            sound = {'streams': [{'type': 96, 'dataPort': port, 'controlPort': 5}]}
            for read, reply in ((am._picture_port, picture), (am._sound_ports, sound)):
                with self.subTest(port=port, read=read.__name__), \
                        self.assertRaisesRegex(am.AirPlayMirroringError, 'refused to start mirroring'):
                    read(reply)
        self.assertEqual(am._sound_ports({'streams': [{'type': 96, 'dataPort': 65535, 'controlPort': 1}]}),
                         (65535, 1))


class WireFormatTests(unittest.TestCase):
    def test_times_are_seconds_in_32_32_fixed_point(self):
        self.assertEqual(am.fixed_time(1.5), (1 << 32) | (1 << 31))
        self.assertEqual(am.fixed_time(86400.25) >> 32, 86400)

    def test_a_timing_reply_returns_the_question_and_the_senders_clock(self):
        question = b'\x80\xd2\x00\x07' + bytes(20) + bytes(range(1, 9))
        reply = am.timing_reply(question, 100.5)
        self.assertEqual(len(reply), 32)
        self.assertEqual(reply[:2], b'\x80\xd3')
        self.assertEqual(reply[8:16], bytes(range(1, 9)))
        seconds, fraction = struct.unpack_from('>II', reply, 16)
        self.assertEqual((seconds - am.NTP_UNIX_OFFSET, fraction), (100, 1 << 31))
        self.assertEqual(reply[16:24], reply[24:32])

    def test_nal_units_are_found_behind_either_start_code(self):
        data = b'\0\0\0\1\x09\xf0\0\0\1\x67abc\0\0\0\1\x68d\0\0\1\x65\x88\x00\x00\x03\x00efg'
        self.assertEqual(am.split_nal_units(data),
                         [b'\x09\xf0', b'\x67abc', b'\x68d', b'\x65\x88\x00\x00\x03\x00efg'])
        self.assertEqual(am.split_nal_units(b'no start code'), [])
        self.assertEqual(am.length_prefixed([b'ab', b'c']), b'\0\0\0\2ab\0\0\0\1c')

    def test_the_codec_packet_is_what_uxplay_reads(self):
        packet = am.codec_packet(SPS, PPS, 1280, 720, 2.5)
        header, record = packet[:128], packet[128:]
        size, kind, option, stamp = struct.unpack_from('<IHHQ', header)
        self.assertEqual((size, kind, option), (len(record), 1, 0x0116))
        self.assertEqual(stamp, am.fixed_time(2.5))
        self.assertEqual(struct.unpack_from('<ff', header, 16), (1280.0, 720.0))
        self.assertEqual(struct.unpack_from('<ff', header, 56), (1280.0, 720.0))
        # raop_rtp_mirror.c: the SPS length at 6, the SPS at 8, the PPS length at 9 past it.
        self.assertEqual(struct.unpack_from('>H', record, 6)[0], len(SPS))
        self.assertEqual(record[8:8 + len(SPS)], SPS)
        self.assertEqual(struct.unpack_from('>H', record, 9 + len(SPS))[0], len(PPS))
        self.assertEqual(record[11 + len(SPS):], PPS)
        self.assertEqual(record[:4], bytes([1, SPS[1], SPS[2], SPS[3]]))

    def test_the_key_stream_runs_on_from_one_frame_into_the_next(self):
        key, iv = bytes(range(16)), bytes(range(240, 256))
        data = bytes(range(256)) * 3
        whole = crypto.aes128_ctr(key, iv, data)
        stream = am.KeyStream(key, iv)
        pieces = b''.join(stream.crypt(data[a:b]) for a, b in ((0, 5), (5, 37), (37, 37), (37, 300), (300, 768)))
        self.assertEqual(pieces, whole)

    def test_the_fixed_messages_have_the_shape_playfair_reads(self):
        self.assertEqual(len(am.FAIRPLAY_KEY_MESSAGE), 164)
        self.assertEqual(len(am.FAIRPLAY_WRAPPED_KEY), 72)
        self.assertEqual(am.FAIRPLAY_KEY_MESSAGE[:5], b'FPLY\x03')
        self.assertEqual(len(am.FAIRPLAY_KEY), 16)

    def test_a_timing_reply_keeps_the_number_the_question_gave_itself(self):
        question = am.timing_question(3, 12.0)
        self.assertTrue(am.is_timing_question(question))
        reply = am.timing_reply(question, 12.5)
        self.assertEqual(reply[2:8], question[2:8])
        self.assertEqual(reply[8:16], question[24:32])
        self.assertFalse(am.is_timing_question(reply))      # an answer is never answered

    def test_a_receiver_is_one_kind_or_the_other_or_left_to_the_caller(self):
        self.assertEqual(am.check_receiver({'features': UXPLAY_FEATURES}), 'original')
        self.assertEqual(am.check_receiver({'features': TV_FEATURES, 'statusFlags': 0x244}), 'television')
        for features in (TV_FEATURES, MAC_FEATURES, APPLE_TV_FEATURES, UXPLAY_FEATURES | 1 << 38, UXPLAY_FEATURES | 1 << 48):
            self.assertTrue(am.is_television(features), hex(features))
            self.assertEqual(am.check_receiver({'features': features}), 'television')
        for features in (UXPLAY_FEATURES, TV_FEATURES & ~am.FEATURE_SCREEN):
            self.assertFalse(am.is_television(features), hex(features))
        for info in ({'features': 0}, {'features': UXPLAY_FEATURES, 'statusFlags': 8}, {'features': 'many'}):
            with self.assertRaises(am.MirroringUnavailable, msg=info):
                am.check_receiver(info)

    def test_a_sealed_connection_opens_whatever_has_arrived_so_far(self):
        ours = am.Sealed(b'w' * 32, b'r' * 32)
        theirs = am.Sealed(b'r' * 32, b'w' * 32)
        message = bytes(range(256)) * 10                    # more than two pieces of 1024
        sealed = ours.seal(message)
        self.assertEqual(len(sealed), len(message) + 3 * (2 + 16))
        self.assertEqual(sealed[:2], struct.pack('<H', 1024))
        opened = b''.join(theirs.open(sealed[at:at + 700]) for at in range(0, len(sealed), 700))
        self.assertEqual(opened, message)
        self.assertEqual((ours.written, theirs.read), (3, 3))
        self.assertEqual(theirs.open(ours.seal(b'next')), b'next')      # the count carries on
        with self.assertRaises(am.AirPlayMirroringError):
            theirs.open(am.Sealed(b'x' * 32, b'r' * 32).seal(b'from someone else'))

    def test_a_televisions_frames_are_sealed_one_by_one_with_their_headers(self):
        secret = bytes(range(32))
        cipher = am.picture_cipher(secret, 1234)
        key = crypto.hkdf_sha512(secret, b'DataStream-Salt1234', b'DataStream-Output-Encryption-Key', 32)
        self.assertEqual(cipher.key, key)
        for count, payload in enumerate((b'first frame', b'second')):
            header = am.packet_header(len(payload) + cipher.overhead, am.PACKET_VIDEO, 0, 1.0)
            sealed = cipher.crypt(payload, header)
            self.assertEqual(len(sealed), struct.unpack_from('<I', header)[0])
            nonce = bytes(4) + struct.pack('<Q', count)
            self.assertEqual(crypto.chacha20_poly1305_decrypt(key, nonce, sealed, aad=header), payload)

    def test_the_pairing_proof_hashes_its_numbers_without_padding(self):
        """Worked out here from the definition, apart from the code under test.
        Only k and u pad to the size of N. A proof that pads the generator is
        one a television refuses, though client and stand-in would still agree."""
        def h(*parts: bytes) -> bytes:
            return hashlib.sha512(b''.join(parts)).digest()

        def plain(value: int) -> bytes:
            return value.to_bytes((value.bit_length() + 7) // 8, 'big')

        def padded(value: int) -> bytes:
            return value.to_bytes(384, 'big')
        n, g = crypto.SRP_N, crypto.SRP_G
        server = crypto.HAPSRPServer('Pair-Setup', '4826', salt=bytes(range(16)))
        client = crypto.HAPSRPClient('Pair-Setup', '4826')
        proof = client.process_challenge(server.salt, server.public_key)
        a, big_a, big_b = client.a, client.A, server.B
        x = int.from_bytes(h(server.salt, h(b'Pair-Setup:4826')), 'big')
        k = int.from_bytes(h(padded(n), padded(g)), 'big')
        u = int.from_bytes(h(padded(big_a), padded(big_b)), 'big')
        key = h(plain(pow((big_b - k * pow(g, x, n)) % n, a + u * x, n)))
        hn_xor_hg = bytes(i ^ j for i, j in zip(h(plain(n)), h(b'\x05')))
        expected = h(hn_xor_hg, h(b'Pair-Setup'), server.salt, plain(big_a), plain(big_b), key)
        self.assertEqual(proof, expected)
        self.assertEqual(client.session_key, key)
        self.assertTrue(client.verify_server(server.verify_client(client.public_key, proof)))
        self.assertEqual(client.expected_server_proof, h(plain(big_a), expected, key))


class SoundFormatTests(unittest.TestCase):
    def test_samples_are_stored_as_they_are_behind_a_header_of_55_bits(self):
        frame = am.alac_frame(bytes.fromhex('0001 0002 8003 7fff'))
        # A channel pair, no tag, nothing unused, its size given, no shift, not compressed: 0010000 000000000000 1001.
        self.assertEqual(frame[:2], bytes([0b00100000, 0b00000000]))
        self.assertEqual(frame[2] >> 1, 0b0001001)
        # Then the number of samples in 32 bits, the samples, and 111 for the end.
        self.assertEqual(int.from_bytes(frame, 'big') >> (len(frame) * 8 - 55) & 0xffffffff, 2)
        self.assertEqual(int.from_bytes(frame, 'big') >> 9 & (1 << 64) - 1, 0x0001_0002_8003_7fff)
        self.assertEqual(int.from_bytes(frame, 'big') & 0x1ff, 0b111_000000)
        self.assertEqual(plain_alac(frame), bytes.fromhex('0001 0002 8003 7fff'))
        whole = os.urandom(am.SOUND_FRAME_BYTES)
        self.assertEqual(len(am.alac_frame(whole)), am.SOUND_FRAME_BYTES + 8)
        self.assertEqual(plain_alac(am.alac_frame(whole)), whole)

    @unittest.skipUnless(am.AacEld.library(), NEEDS_ENCODER)        # with the library, the encoder must work
    def test_the_encoder_makes_the_aac_eld_a_receiver_expects_and_says_how_far_it_trails(self):
        encoder = am.AacEld()
        self.addCleanup(encoder.close)
        self.assertEqual((encoder.config, am.AacEld.FRAME), (AAC_ELD_CONFIG, 480))
        # Silence, then a tone on the left and half of it upside down on the right.
        tone = [int(8000 * math.sin(2 * math.pi * 2000 * (n - 2400) / 44100)) if n >= 2400 else 0
                for n in range(480 * 60)]
        frames = []
        for first in range(0, len(tone), 480):
            pcm = array.array('h')
            for value in tone[first:first + 480]:
                pcm.extend((value, -value // 2))
            frames.append(encoder.encode(pcm.tobytes()))
        self.assertTrue(all(frames))
        self.assertLessEqual(max(map(len, frames)), 1400)                       # one datagram each, sealed
        left, right = decode_aac_eld(frames)
        # What is decoded trails what was given by the delay the encoder names, to the sample:
        # one sample either way and a tone of 2 kHz is a quarter of its height out.
        off = lambda lag: max(abs(left[n + lag] - tone[n]) for n in range(4800, 24000))
        self.assertLess(off(encoder.delay), 1200)
        self.assertGreater(min(off(encoder.delay - 1), off(encoder.delay + 1)), 2000)
        self.assertLess(max(abs(right[n + encoder.delay] + tone[n] // 2) for n in range(4800, 24000)), 600)
        self.assertLess(max(abs(value) for value in left[:2400 + encoder.delay - 120]), 100)

    def test_the_original_kind_reads_whole_blocks_through_the_cipher_and_the_rest_as_it_is(self):
        key, iv = os.urandom(16), os.urandom(16)
        cipher = am.ChainedSound(key, iv)
        frame = os.urandom(am.SOUND_FRAME_BYTES + 8)
        for _ in range(2):                                              # every packet starts the chain again
            sent = cipher.crypt(frame, am.sound_header(1, 352))
            self.assertEqual(len(sent), len(frame))
            self.assertEqual(sent[-8:], frame[-8:])
            self.assertEqual(crypto.aes128_cbc(key, iv, sent[:-8], decrypt=True), frame[:-8])
        # AES-128 in CBC mode, as in NIST SP 800-38A, F.2.1.
        self.assertEqual(crypto.aes128_cbc(bytes.fromhex('2b7e151628aed2a6abf7158809cf4f3c'),
                                           bytes.fromhex('000102030405060708090a0b0c0d0e0f'),
                                           bytes.fromhex('6bc1bee22e409f96e93d7e117393172aae2d8a571e03ac9c9eb76fac45af8e51')),
                         bytes.fromhex('7649abac8119b246cee98e9b12e9197d5086cb9b507219ee95db113a917678b2'))

    def test_a_sealed_packet_carries_its_number_and_signs_its_sample_count(self):
        key = os.urandom(32)
        cipher = am.SealedSound(key)
        for number in range(3):
            header = am.sound_header(7 + number, 352 * number)
            self.assertEqual(header, bytes([0x80, 0x60, 0, 7 + number]) + struct.pack('>II', 352 * number, 0))
            sealed = cipher.crypt(b'sound', header)
            self.assertEqual(sealed[-8:], struct.pack('<Q', number))
            self.assertEqual(crypto.chacha20_poly1305_decrypt(key, bytes(4) + sealed[-8:], sealed[:-8],
                                                              aad=header[4:12]), b'sound')
            with self.assertRaises(ValueError):                         # the sequence number is not signed, the count is
                crypto.chacha20_poly1305_decrypt(key, bytes(4) + sealed[-8:], sealed[:-8], aad=header[:8])

    def test_the_time_is_told_as_a_sample_heard_now_and_the_one_to_play_now(self):
        packet = am.sound_sync(100000.7, 12.5, 3748, first=True)
        self.assertEqual(packet, bytes([0x90, 0xd4, 0, 4]) + struct.pack('>IQI', 96252, (12 + am.NTP_UNIX_OFFSET << 32) | 1 << 31, 100000))
        self.assertEqual(am.sound_sync(352, 0.0, 3748, first=False)[:8], bytes([0x80, 0xd4, 0, 4]) + struct.pack('>I', 2 ** 32 - 3396))

    def test_a_request_for_missed_packets_is_told_from_anything_else(self):
        self.assertEqual(am.sound_asked_again(bytes([0x80, 0xd5, 0, 9, 0x01, 0x02, 0, 3])), (9, 0x102, 3))
        for other in (bytes([0x80, 0xd5, 0, 9, 1, 2, 0, 0]), bytes([0x80, 0xd4, 0, 9, 1, 2, 0, 3]), bytes(8), b'\x80\xd5'):
            self.assertIsNone(am.sound_asked_again(other))

    def test_the_sounds_clock_goes_by_the_pieces_that_arrived_soonest(self):
        clock = am.SoundClock()
        rate = am.SOUND_RATE
        # Pieces of 10 ms, each arriving 3 ms after its last sample was heard, or later.
        for n, late in enumerate((0.020, 0.003, 0.009, 0.003, 0.030), 1):
            clock.heard(441 * n, 100.0 + n * 0.01 + late)
        self.assertAlmostEqual(clock.start, 100.003)
        self.assertAlmostEqual(clock.sample_at(101.003), am.SOUND_FIRST_SAMPLE + rate)
        # A sound card a little slow: after a few seconds the estimate has followed it, without a jump.
        steps = []
        for n in range(6, 1000):
            before = clock.start
            clock.heard(441 * n, 100.003 + n * 0.01 * 1.0002)
            steps.append(clock.start - before)
        self.assertAlmostEqual(clock.start, 100.003 + 0.002, delta=0.001)       # a window or two behind
        self.assertLess(max(steps), 0.0006)
        self.assertGreaterEqual(min(steps), 0)
        # Samples the capture lost: the count falls behind for good, and the estimate steps over them.
        base = clock.start
        for n in range(1000, 1400):
            clock.heard(441 * n, base + n * 0.01 + 0.05)
        self.assertAlmostEqual(clock.start, base + 0.05, delta=0.001)


class SessionTests(unittest.TestCase):
    def setUp(self):
        self.dir = Path(tempfile.mkdtemp(prefix='airplay-test-'))
        self.addCleanup(shutil.rmtree, self.dir, ignore_errors=True)
        self.log = self.dir / 'commands.log'

    def receiver(self, **options) -> StandInReceiver:
        receiver = StandInReceiver(**options)
        self.addCleanup(receiver.close)
        return receiver

    def sender(self, receiver: StandInReceiver, *, sound: list[str] | None = None, **options) -> Sender:
        sender = Sender(receiver.port, capture_command(self.log, **options), sound=sound)
        self.addCleanup(sender.stop)
        return sender

    def commands(self) -> list[str]:
        return self.log.read_text().split() if self.log.exists() else []

    def test_the_screen_arrives_in_order_and_on_time(self):
        receiver = self.receiver()
        sender = self.sender(receiver)
        self.assertIsNotNone(sender.wait_for('playing'), sender.events)
        self.assertTrue(receiver.wait_for(lambda: len(receiver.frames) >= 60))
        self.assertEqual(sender.stop(), 0)
        self.assertEqual(sender.events[-1], {'event': 'ended'})
        self.assertTrue(receiver.torn_down.wait(2.0))

        self.assertTrue(receiver.paired)
        self.assertEqual(receiver.requests[:8], [
            'GET /info', 'POST /pair-setup', 'POST /pair-verify', 'POST /pair-verify',
            'POST /fp-setup', 'POST /fp-setup', 'SETUP session', 'SETUP session'])
        self.assertEqual(receiver.requests[8], 'RECORD session')
        self.assertEqual(receiver.setup['timingProtocol'], 'NTP')
        self.assertTrue(receiver.setup['isScreenMirroringSession'])

        frames = receiver.frames
        self.assertTrue(all(frame['whole'] for frame in frames))
        self.assertEqual([frame['number'] for frame in frames], list(range(len(frames))))
        self.assertTrue(frames[0]['key'])
        self.assertEqual([frame['units'][0][0] & 31 for frame in frames[:2]], [5, 1])
        # The parameter sets travel once, ahead of the key frame and with its time.
        self.assertEqual(len(receiver.configs), 1)
        config = receiver.configs[0]
        self.assertEqual((config['sps'], config['pps'], config['after']), (SPS, PPS, 0))
        self.assertEqual(config['time'], frames[0]['time'])
        self.assertEqual(config['size'], (1280.0, 720.0))
        # Each frame carries the time it was captured, and left within a moment of it.
        for frame in frames:
            self.assertAlmostEqual(frame['time'], frame['captured'], places=5)
        delays = sorted(frame['arrived'] - frame['captured'] for frame in frames)
        self.assertLess(delays[len(delays) // 2], 0.05)

    def test_what_plays_on_this_computer_goes_with_the_screen(self):
        receiver = self.receiver(lose=(7,))
        sender = self.sender(receiver, sound=sound_command(self.dir / 'sound.log'))
        self.assertEqual(sender.wait_for('playing'), {'event': 'playing', 'sound': True})
        self.assertTrue(receiver.wait_for(lambda: len(receiver.sound_packets) >= 150 and len(receiver.sound_syncs) >= 2))
        # The sound stream is set up after the picture's, with no key of its own: the picture's opens it.
        self.assertEqual(receiver.requests[6:10], ['SETUP session'] * 3 + ['RECORD session'])
        self.assertEqual((receiver.sound['type'], receiver.sound['ct'], receiver.sound['spf'],
                          receiver.sound['audioFormat'], receiver.sound['usingScreen']), (96, 2, 352, 0x40000, True))
        self.assertNotIn('shk', receiver.sound)
        packets = {p['sequence']: p for p in receiver.sound_packets[:150]}
        self.assertEqual(sorted(packets), list(range(1, 151)))
        for packet in packets.values():
            self.assertEqual(packet['pcm'], sound_samples(packet['sample'] - am.SOUND_FIRST_SAMPLE), packet['sequence'])
            self.assertEqual((packet['kind'], packet['size']), (b'\x80\x60', 12 + am.SOUND_FRAME_BYTES + 8))
        self.assertEqual([seq for seq, p in packets.items() if p['again']], [7])
        self.assertEqual(packets[8]['sample'] - packets[7]['sample'], 352)
        syncs = receiver.sound_syncs
        self.assertTrue(syncs[0]['first'] and not syncs[1]['first'])
        heard_from = float((self.dir / 'sound.log').read_text())
        for sync in syncs:
            self.assertEqual(sync['sample'] - sync['play'] & 0xffffffff, am.SOUND_DELAY)
            self.assertAlmostEqual(sync['time'], heard_from + (sync['sample'] - am.SOUND_FIRST_SAMPLE) / 44100, delta=0.02)
        self.assertTrue(all(frame['whole'] for frame in receiver.frames))
        self.assertEqual(sender.stop(), 0)

    def test_sound_starts_with_the_picture(self):
        """What played before the first frame left is not sent after it, and
        the samples keep the numbers they were heard with."""
        receiver = self.receiver()
        late = ['sh', '-c', 'sleep 0.6; exec "$@"', 'sh', *capture_command(self.log)]
        sender = Sender(receiver.port, late, sound=sound_command(self.dir / 'sound.log'))
        self.addCleanup(sender.stop)
        self.assertEqual(sender.wait_for('playing'), {'event': 'playing', 'sound': True})
        self.assertTrue(receiver.wait_for(lambda: len(receiver.sound_packets) >= 20 and receiver.sound_syncs))
        first = receiver.sound_packets[0]
        self.assertEqual(first['sequence'], am.SOUND_FIRST_SEQUENCE)
        self.assertGreater(first['sample'], am.SOUND_FIRST_SAMPLE + 0.4 * am.SOUND_RATE)
        self.assertEqual(first['pcm'], sound_samples(first['sample'] - am.SOUND_FIRST_SAMPLE))
        sync = receiver.sound_syncs[0]
        heard_from = float((self.dir / 'sound.log').read_text())
        self.assertAlmostEqual(sync['time'], heard_from + (sync['sample'] - am.SOUND_FIRST_SAMPLE) / 44100, delta=0.02)
        self.assertEqual(sender.stop(), 0)

    def test_a_receiver_that_takes_no_sound_gets_the_picture_alone(self):
        for receiver in (self.receiver(sound=False), self.receiver(features=PAIRING_FEATURES & ~am.FEATURE_ALAC)):
            sender = self.sender(receiver, sound=sound_command(self.dir / 'sound.log'))
            self.assertEqual(sender.wait_for('playing'), {'event': 'playing', 'sound': False})
            self.assertTrue(receiver.wait_for(lambda: len(receiver.frames) >= 30))
            self.assertEqual((receiver.sound_packets, receiver.sound_syncs), ([], []))
            self.assertFalse((self.dir / 'sound.log').exists())                 # nothing was listened to
            self.assertEqual(sender.stop(), 0)

    def test_the_receiver_is_told_the_time_by_the_clock_on_the_frames(self):
        receiver = self.receiver()
        sender = self.sender(receiver)
        self.assertIsNotNone(sender.wait_for('playing'), sender.events)
        self.assertTrue(receiver.wait_for(lambda: len(receiver.timing_replies) >= 3))
        asked, reply = receiver.timing_replies[-1]
        self.assertEqual(reply[8:16], struct.pack('>Q', am.fixed_time(asked)))
        seconds, fraction = struct.unpack_from('>II', reply, 24)
        answered = seconds - am.NTP_UNIX_OFFSET + fraction / (1 << 32)
        self.assertAlmostEqual(answered, asked, delta=0.25)     # both read this machine's monotonic clock

    def test_a_receiver_that_does_not_announce_pairing_may_do_without(self):
        receiver = self.receiver(features=UXPLAY_FEATURES, pairs=False)
        sender = self.sender(receiver)
        self.assertIsNotNone(sender.wait_for('playing'), sender.events)
        self.assertTrue(receiver.wait_for(lambda: len(receiver.frames) >= 10))
        self.assertFalse(receiver.paired)
        self.assertTrue(all(frame['whole'] for frame in receiver.frames))

    def test_a_receiver_that_checks_the_key_message_is_left_to_the_caller(self):
        receiver = self.receiver(checks_key=True)
        sender = self.sender(receiver)
        error = sender.wait_for('error')
        self.assertIsNotNone(error, sender.events)
        self.assertEqual(error.get('code'), 'unavailable')
        self.assertEqual(sender.proc.wait(timeout=5.0), 2)
        self.assertEqual(self.commands(), [])           # the screen was never captured

    def test_a_receiver_that_falls_behind_gets_a_fresh_key_frame_not_a_queue(self):
        receiver = self.receiver(reads=False)
        sender = self.sender(receiver, fps=60, size=120000)
        self.assertIsNotNone(sender.wait_for('restart', timeout=15.0), sender.events)
        receiver.reading.set()
        self.assertTrue(receiver.wait_for(lambda: len(receiver.frames) > 40 and receiver.frames[-1]['key'] is False
                                          and time.monotonic() - receiver.frames[-1]['captured'] < 0.3, 15.0),
                        (len(receiver.frames), sender.events[-3:]))
        frames = list(receiver.frames)
        # Dropped frames never touched the key stream: everything still decrypts.
        self.assertTrue(all(frame['whole'] for frame in frames))
        numbers = [frame['number'] for frame in frames]
        gaps = [i for i in range(1, len(numbers)) if numbers[i] != numbers[i - 1] + 1]
        self.assertTrue(gaps)
        for i in gaps:
            self.assertTrue(frames[i]['key'], f'frame {numbers[i]} follows a gap and builds on what was dropped')
        self.assertTrue(any(command.startswith(('K', 'B')) for command in self.commands()))
        self.assertEqual(len(receiver.configs), 1)      # the same parameter sets are not sent again

    def test_a_receiver_that_hangs_up_ends_the_session_with_a_reason(self):
        receiver = self.receiver()
        sender = self.sender(receiver)
        self.assertIsNotNone(sender.wait_for('playing'), sender.events)
        receiver.hang_up()
        error = sender.wait_for('error')
        self.assertIsNotNone(error, sender.events)
        self.assertIn(error['message'], ('The TV closed the picture.', 'The TV ended the session.'))
        self.assertEqual(sender.proc.wait(timeout=5.0), 1)

    def test_a_receiver_that_does_not_describe_itself_is_left_to_the_caller(self):
        silent = socket.socket()
        silent.bind(('127.0.0.1', 0))
        silent.listen(1)
        self.addCleanup(silent.close)

        def hang_up():
            conn, _ = silent.accept()
            conn.recv(4096)
            conn.close()

        threading.Thread(target=hang_up, daemon=True).start()
        sender = Sender(silent.getsockname()[1], capture_command(self.log))
        self.addCleanup(sender.stop)
        error = sender.wait_for('error')
        self.assertEqual((error or {}).get('code'), 'unavailable', sender.events)

    def test_nobody_at_the_address_is_an_error_not_a_fallback(self):
        gone = socket.socket()
        gone.bind(('127.0.0.1', 0))
        port = gone.getsockname()[1]
        gone.close()
        sender = Sender(port, capture_command(self.log))
        self.addCleanup(sender.stop)
        error = sender.wait_for('error')
        self.assertEqual(error, {'event': 'error', 'message': 'The TV did not answer.'})


# --- The real UxPlay ---

class TelevisionTests(unittest.TestCase):
    """Whole sessions with a television: one that has AirPlay built in."""

    def setUp(self):
        self.dir = Path(tempfile.mkdtemp(prefix='airplay-test-'))
        self.addCleanup(shutil.rmtree, self.dir, ignore_errors=True)
        self.log = self.dir / 'commands.log'

    def television(self, **options) -> StandInTelevision:
        television = StandInTelevision(**options)
        self.addCleanup(television.close)
        return television

    def sender(self, television: StandInTelevision, identity: dict | None = None, *,
               sound: list[str] | None = None, **more) -> Sender:
        sender = Sender(television.port, capture_command(self.log), identity=identity, sound=sound, **more)
        self.addCleanup(sender.stop)
        return sender

    def heard_from(self) -> float:
        """When the sound's stand-in played its first sample."""
        return float((self.dir / 'sound.log').read_text())

    def assert_mirrors(self, television: StandInTelevision, sender: Sender) -> None:
        self.assertIsNotNone(sender.wait_for('playing'), sender.events)
        self.assertTrue(television.wait_for(lambda: len(television.frames) >= 45), len(television.frames))
        frames = television.frames[:45]
        self.assertTrue(all(frame['whole'] for frame in frames))        # each opened with its count and header
        self.assertEqual([frame['number'] for frame in frames], list(range(45)))
        self.assertTrue(frames[0]['key'])
        self.assertEqual(len(television.configs), 1)
        self.assertEqual((television.configs[0]['sps'], television.configs[0]['after']), (SPS, 0))
        self.assertEqual(sender.named('error'), [])

    def test_a_television_that_asks_no_code_is_mirrored_to(self):
        television = self.television()
        sender = self.sender(television)
        self.assert_mirrors(television, sender)
        # Pairing in the open, with an identity made for the session, then sealed.
        self.assertEqual(television.requests[:6], ['GET /info', 'POST /pair-setup', 'POST /pair-setup',
                                                   'POST /pair-setup', 'POST /pair-verify', 'POST /pair-verify'])
        self.assertEqual(television.requests[6:10], ['SETUP session'] * 3 + ['RECORD session'])
        self.assertEqual(len(television.controllers), 1)
        # The session, then a sound stream that carries nothing, then the picture.
        self.assertEqual(television.session['timingProtocol'], 'NTP')
        self.assertIs(television.session['isScreenMirroringSession'], True)
        self.assertEqual((television.sound['type'], television.sound['ct'], television.sound['spf'],
                          television.sound['audioFormat'], television.sound['redundantAudio']),
                         (96, 8, 480, 0x1000000, 2))                            # AAC-ELD, which it announces
        self.assertIn('controlPort', television.sound)
        self.assertEqual(len(television.sound['shk']), 32)
        self.assertEqual(sender.named('playing'), [{'event': 'playing', 'sound': False}])
        self.assertEqual((television.sound_packets, television.sound_syncs, television.volume_requests), ([], [], []))
        self.assertEqual((television.picture['type'], television.picture['latencyMs']), (110, 75))
        self.assertEqual(television.record.get('session'), television.session['sessionUUID'])
        # Each frame is stamped for when it is to be shown: its capture and the delay asked for.
        frames = television.frames[:45]
        for frame in frames:
            self.assertAlmostEqual(frame['time'] - frame['captured'], 0.075, places=4)
        self.assertEqual(television.configs[0]['time'], frames[0]['time'])
        # The television is answered at each of its doors and asked at its own.
        self.assertTrue(television.wait_for(lambda: len(television.timing_replies) >= 2))
        self.assertTrue(television.wait_for(lambda: len(television.clock_questions) == 3), television.clock_questions)
        self.assertTrue(all(am.is_timing_question(question) for question in television.clock_questions))
        self.assertTrue(television.wait_for(lambda: bool(television.event_answers)))
        self.assertTrue(television.event_answers[0].startswith('RTSP/1.0 200 OK\r\nCSeq: 7\r\n'),
                        television.event_answers)
        self.assertTrue(television.wait_for(lambda: television.feedback >= 2 and television.heartbeats >= 2, 6.0),
                        (television.feedback, television.heartbeats))
        self.assertEqual(sender.stop(), 0)
        self.assertTrue(television.torn_down.wait(2.0))
        self.assertTrue(all(frame['whole'] for frame in television.frames))      # heartbeats fell between frames

    def test_a_television_shows_its_code_once_and_knows_the_computer_after(self):
        television = self.television(code='4826')
        waiting = self.sender(television)
        error = waiting.wait_for('error')
        self.assertEqual((error or {}).get('code'), 'pairing', waiting.events)
        self.assertEqual(waiting.stop(), 3)
        self.assertEqual(television.requests, ['GET /info'])            # it is not asked for what it cannot give

        television = self.television(code='4826')
        pairing = asked_for_code('127.0.0.1', television.port)
        self.assertTrue(television.showing_code)
        with self.assertRaises(ValueError):
            pairing.complete_pin_pairing('48')                          # not a code: the television is not asked
        with self.assertRaisesRegex(ValueError, 'not the code'):
            pairing.complete_pin_pairing('0000')
        self.assertEqual(television.controllers, {})

        television = self.television(code='4826')
        kept = []
        identity = asked_for_code('127.0.0.1', television.port, on_save_pairing=kept.append).complete_pin_pairing(' 4826 ')
        self.assertEqual(kept, [identity])
        self.assertEqual(identity['accessory_ltpk'], television.identity_key)
        self.assertEqual(television.controllers, {identity['client_id'].encode(): bytes.fromhex(identity['client_ltpk'])})

        # Later, and as often as wanted: the identity opens a session with no code.
        for _ in range(2):
            later = self.television(code='4826')
            later._ed_private, later._ed_public = television._ed_private, television._ed_public
            later.knows(identity)
            sender = self.sender(later, identity)
            self.assert_mirrors(later, sender)
            self.assertEqual(later.requests[:3], ['GET /info', 'POST /pair-verify', 'POST /pair-verify'])
            self.assertEqual(sender.stop(), 0)

    def test_a_mac_takes_a_cast_without_a_code(self):
        receiver = self.television(features=MAC_FEATURES)
        sender = self.sender(receiver)
        self.assert_mirrors(receiver, sender)
        self.assertEqual(receiver.requests[:4], ['GET /info', 'POST /pair-setup', 'POST /pair-setup', 'SETUP session'])
        self.assertEqual(receiver.session['deviceID'], am.sender_id())
        self.assertEqual(sender.stop(), 0)

    def test_a_password_is_proved_once_and_the_television_then_knows_this_computer(self):
        receiver = self.television(code='open sesame', features=APPLE_TV_FEATURES)
        receiver.status = 0x84
        for more in ({}, {'password': 'open says me'}):
            sender = self.sender(receiver, **more)
            self.assertEqual((sender.wait_for('error') or {}).get('code'), 'password', sender.events)
            self.assertEqual(sender.named('known'), [])
            sender.stop()
        self.assertNotIn('POST /pair-pin-start', receiver.requests)
        receiver.wait_after_wrong, receiver._not_before = 60, time.monotonic() + 60     # after many wrong ones
        sender = self.sender(receiver, password='open sesame')
        self.assertIn('Too many wrong tries.', (sender.wait_for('error') or {}).get('message'))
        sender.stop()
        receiver.wait_after_wrong, receiver._not_before = 1, time.monotonic() + 1       # after the last one
        sender = self.sender(receiver, password='open sesame')
        self.assert_mirrors(receiver, sender)
        known = sender.named('known')[0]
        self.assertEqual(sender.stop(), 0)
        self.assertNotIn('digest', known)
        self.assertNotIn('sesame', str(known))
        receiver.frames.clear()
        receiver.configs.clear()
        sender = self.sender(receiver, known['identity'])
        self.assertIsNotNone(sender.wait_for('playing'), sender.events)
        self.assertEqual(sender.named('known'), [])
        sender.stop()
        receiver.controllers.clear()                        # as when it has a new password
        sender = self.sender(receiver, known['identity'])
        self.assertEqual((sender.wait_for('error') or {}).get('code'), 'password', sender.events)

    def test_a_password_that_is_asked_for_as_a_web_site_does(self):
        kinds = (lambda: self.television(password='geheim: ü'),
                 lambda: self.television(password='geheim: ü', features=MAC_FEATURES), None)
        for kind in kinds:
            if kind is None:
                receiver = StandInReceiver(password='geheim: ü')
                self.addCleanup(receiver.close)
            else:
                receiver = kind()
            sender = self.sender(receiver, password='geheim')
            self.assertEqual((sender.wait_for('error') or {}).get('code'), 'password', sender.events)
            receiver.requests.clear()
            receiver.turned_away.clear()
            sender = self.sender(receiver, password='geheim: ü')
            self.assertIsNotNone(sender.wait_for('playing'), sender.events)
            self.assertTrue(receiver.wait_for(lambda: 'POST /feedback' in receiver.requests))
            self.assertEqual(len(receiver.turned_away), 1)      # the first question, and no other
            digest = sender.named('known')[0]['digest']
            self.assertNotIn('geheim', str(sender.events))
            sender.stop()
            sender = self.sender(receiver, digest=digest)
            self.assertIsNotNone(sender.wait_for('playing'), sender.events)
            sender.stop()
            sender = self.sender(receiver, digest={**digest, 'digest': '0' * 32})
            self.assertEqual((sender.wait_for('error') or {}).get('code'), 'password', sender.events)

    def test_a_mac_shows_its_code_once_though_it_does_not_say_that_it_wants_one(self):
        def mac():
            receiver = self.television(code='4826', features=MAC_FEATURES)
            receiver.status = 0x4                                       # as one open to anyone on its network
            return receiver
        receiver = mac()
        sender = self.sender(receiver)
        error = sender.wait_for('error')
        self.assertEqual((error or {}).get('code'), 'pairing', sender.events)
        self.assertEqual(receiver.requests, ['GET /info', 'POST /pair-setup'])
        identity = asked_for_code('127.0.0.1', receiver.port).complete_pin_pairing('4826')
        later = mac()
        later._ed_private, later._ed_public = receiver._ed_private, receiver._ed_public
        later.knows(identity)
        sender = self.sender(later, identity)
        self.assert_mirrors(later, sender)
        self.assertNotIn('POST /fp-setup', later.requests)
        self.assertEqual(sender.stop(), 0)

    def test_a_mac_is_given_time_to_ask_the_person_at_it(self):
        receiver = self.television(code='4826', features=MAC_FEATURES)
        receiver.allowed.clear()
        with unittest.mock.patch.object(am, 'SETUP_TIMEOUT', 0.5):                    # longer than any other answer may take
            threading.Timer(1.5, receiver.allowed.set).start()
            asked_for_code('127.0.0.1', receiver.port).complete_pin_pairing('4826')
        self.assertEqual(receiver.requests.count('POST /pair-pin-start'), 1)
        receiver = self.television(code='4826', features=MAC_FEATURES)
        receiver.allowed.clear()
        with unittest.mock.patch.object(am, 'ACCEPT_TIMEOUT', 0.5), \
                self.assertRaisesRegex(am.NotAccepted, 'was not accepted on the TV'):
            asked_for_code('127.0.0.1', receiver.port)

    def test_waiting_for_a_mac_is_given_up_at_once(self):
        for pairing_with in (
                lambda port: am.CodePairing('127.0.0.1', port),
                lambda port: proto.AirPlay2Session(proto.CastTarget(
                    id='mac', name='Sample', protocol='airplay2', host='127.0.0.1', port=port))):
            receiver = self.television(code='4826', features=MAC_FEATURES)
            receiver.allowed.clear()
            pairing, said = pairing_with(receiver.port), []

            def ask():
                try:
                    pairing.begin_pin_pairing()
                except (am.AirPlayMirroringError, RuntimeError) as err:
                    said.append(err)
            waiting = threading.Thread(target=ask)
            waiting.start()
            self.assertTrue(receiver.asked.wait(3.0))
            pairing.stop()
            waiting.join(2.0)
            self.assertFalse(waiting.is_alive())
            self.assertEqual(len(said), 1)
            receiver.allowed.set()

    def test_a_mac_asks_before_each_cast_too(self):
        identity = am.new_identity()

        def mac(allowed, features=MAC_FEATURES):
            receiver = self.television(code='4826', features=features)
            receiver.knows(identity)
            receiver.cast_allowed = allowed
            return receiver, self.sender(receiver, {**identity, 'accessory_ltpk': receiver.identity_key})

        # It is waited for, and somebody is told.
        receiver, sender = mac(None)
        self.assertEqual((sender.wait_for('waiting') or {}).get('seconds'), am.PERMISSION_TIMEOUT)
        receiver.cast_allowed = True
        self.assert_mirrors(receiver, sender)
        first = receiver.session['deviceID']
        self.assertEqual(sender.stop(), 0)
        # A refusal is one, and not a reason to try another way.
        receiver, sender = mac(None)
        self.assertIsNotNone(sender.wait_for('waiting'))
        receiver.cast_allowed = False
        error = sender.wait_for('error')
        self.assertEqual((error or {}).get('code'), 'declined', sender.events)
        self.assertEqual(sum(request.startswith('SETUP') for request in receiver.requests), 1)
        # One that lets it in at once is not said to ask, and knows the computer by the same name.
        receiver, sender = mac(True)
        self.assert_mirrors(receiver, sender)
        self.assertNotIn('waiting', [event.get('event') for event in sender.events])
        self.assertEqual(receiver.session['deviceID'], first)
        self.assertEqual(sender.stop(), 0)

    def test_a_receiver_that_shows_no_code_says_with_what_it_answered(self):
        with self.assertRaises(am.CodeNotShown) as caught:
            asked_for_code('127.0.0.1', self.television().port)
        self.assertEqual(caught.exception.status, 404)

    def test_a_television_that_forgot_the_computer_shows_its_code_again(self):
        television = self.television(code='4826')
        sender = self.sender(television, {**am.new_identity(), 'accessory_ltpk': television.identity_key})
        error = sender.wait_for('error')
        self.assertEqual((error or {}).get('code'), 'pairing', sender.events)
        self.assertEqual(television.picture, {})

    def test_something_else_at_the_televisions_address_is_not_sent_the_screen(self):
        television = self.television(code='4826')
        identity = {**am.new_identity(), 'accessory_ltpk': crypto.ed25519_keypair()[1].hex()}
        television.knows(identity)
        sender = self.sender(television, identity)
        error = sender.wait_for('error')
        self.assertEqual((error or {}).get('message'), am.NOT_THE_PAIRED_TV, sender.events)
        self.assertNotIn('code', error)                                 # neither a fallback nor a new code
        self.assertEqual(television.requests, ['GET /info', 'POST /pair-verify'])

    def test_a_television_of_the_older_design_takes_the_session_with_its_first_stream(self):
        television = self.television(order='stream', connections=True)
        sender = self.sender(television)
        self.assert_mirrors(television, sender)
        # Refused twice on the way: the session on its own, then the shape of the sound stream.
        self.assertEqual(television.requests[6:11], ['SETUP session'] * 4 + ['RECORD session'])
        self.assertEqual(television.session['streams'][0]['type'], 96)
        self.assertIn('streamConnections', television.sound)
        self.assertNotIn('controlPort', television.sound)
        self.assertNotIn('timingProtocol', television.picture)

    def test_a_television_that_takes_alac_alone_plays_what_this_computer_plays(self):
        television = self.television(sound_formats=am.SOUND_ALAC)
        sender = self.sender(television, sound=sound_command(self.dir / 'sound.log'))
        self.assert_mirrors(television, sender)
        self.assertEqual(sender.named('playing'), [{'event': 'playing', 'sound': True}])
        # With sound the session is started before its streams are set up.
        self.assertEqual(television.requests[6:10], ['SETUP session', 'RECORD session'] + ['SETUP session'] * 2)
        self.assertEqual(television.recorded_before, ['sound', 'picture'])
        self.assertEqual(television.sound['latencyMax'], 3748)
        self.assertTrue(television.wait_for(lambda: len(television.sound_packets) >= 250 and len(television.sound_syncs) >= 2))
        packets, syncs = list(television.sound_packets), list(television.sound_syncs)
        # Every packet opens with the stream's key and its own number, and holds the samples its count names.
        self.assertEqual([p['sequence'] for p in packets], list(range(1, len(packets) + 1)))
        self.assertEqual([p['number'] for p in packets], list(range(len(packets))))
        self.assertEqual({p['kind'] for p in packets}, {b'\x80\x60'})
        for packet in packets:
            self.assertEqual(packet['pcm'], sound_samples(packet['sample'] - am.SOUND_FIRST_SAMPLE), packet['sequence'])
        self.assertEqual([b['sample'] - a['sample'] for a, b in zip(packets, packets[1:])], [352] * (len(packets) - 1))
        self.assertLessEqual(max(p['size'] for p in packets), 1472)             # one datagram, never split
        self.assertEqual({p['from'] for p in packets}, {television.sound['controlPort'] + 1})
        # Each is followed by the two before it once more, as a sender sends a television its sound.
        self.assertEqual({television.sound_copies.get(p['sequence']) for p in packets[:-3]}, {2})
        self.assertEqual(television.sound_strays, [])
        # Sound starts with the picture, not ahead of it.
        self.assertGreater(packets[0]['arrived'], television.frames[0]['arrived'] - 0.005)
        # The television is told when each sample was heard and to play it 85 ms after that.
        self.assertEqual([sync['first'] for sync in syncs[:3]], [True, False, False][:len(syncs)])
        self.assertLess(syncs[0]['arrived'], packets[0]['arrived'] + 0.005)
        heard_from = self.heard_from()
        for sync in syncs:
            self.assertEqual(sync['sample'] - sync['play'] & 0xffffffff, 3748)   # 85 ms of samples
            heard = heard_from + (sync['sample'] - am.SOUND_FIRST_SAMPLE) / 44100
            self.assertAlmostEqual(sync['time'], heard, delta=0.02)
        self.assertAlmostEqual(syncs[1]['arrived'] - syncs[0]['arrived'], 1.0, delta=0.25)
        # Its own volume is asked for and, as it has one, left alone.
        self.assertEqual(television.volume_requests, ['GET_PARAMETER volume'])
        # Each packet leaves as its samples arrive, well inside the 85 ms.
        waits = sorted(p['arrived'] - (heard_from + (p['sample'] - am.SOUND_FIRST_SAMPLE + 352) / 44100) for p in packets)
        self.assertLess(waits[len(waits) // 2], 0.03, waits[len(waits) // 2])
        self.assertTrue(any(stat.get('soundPackets', 0) > 200 for stat in sender.named('stats')), sender.named('stats'))
        self.assertEqual(sender.stop(), 0)

    def test_a_packet_the_television_missed_is_sent_again_as_it_was(self):
        television = self.television(order='stream', connections=True, lose=(5, 6, 40), sound_formats=am.SOUND_ALAC)
        sender = self.sender(television, sound=sound_command(self.dir / 'sound.log', piece=1000))
        self.assert_mirrors(television, sender)
        self.assertTrue(television.wait_for(lambda: len(television.sound_packets) >= 100))
        packets = {p['sequence']: p for p in television.sound_packets[:100]}
        self.assertEqual(sorted(packets), list(range(1, 101)))
        self.assertEqual({seq for seq, p in packets.items() if p['again']}, {5, 6, 40})
        for sequence in (5, 6, 40):
            again = packets[sequence]
            # The same packet, opened by the number it was sealed with, not a new one.
            self.assertEqual(again['number'], sequence - 1)
            self.assertEqual(again['pcm'], sound_samples(again['sample'] - am.SOUND_FIRST_SAMPLE))
            self.assertEqual(again['sample'] - packets[4]['sample'], (sequence - 4) * 352)
        # One it no longer keeps is named in an answer that carries nothing, and the asking stops there.
        television.ask_again(60000, 3)
        self.assertTrue(television.wait_for(lambda: bool(television.sound_not_kept)))
        time.sleep(0.2)
        self.assertEqual(television.sound_not_kept, [60000])
        self.assertEqual(sender.named('error'), [])

    def test_a_television_is_sent_aac_eld_with_each_packet_twice_more(self):
        television = self.television()
        StandInEncoder.made.clear()
        with unittest.mock.patch.object(am, 'AacEld', StandInEncoder):
            link = am.open_link('127.0.0.1', television.port, sound=True)
        self.addCleanup(link.close)
        encoder, = StandInEncoder.made
        self.assertEqual((television.sound['ct'], television.sound['spf'], television.sound['audioFormat']),
                         (8, 480, 0x1000000))
        self.assertEqual((television.recorded_before, link.sound.frame), (['sound', 'picture'], 480))
        given = [sound_samples(480 * n, 480) for n in range(6)]
        for n, pcm in enumerate(given):
            link.sound.send(am.SOUND_FIRST_SAMPLE + 480 * n, pcm)
        self.assertTrue(television.wait_for(lambda: len(television.sound_packets) == 5
                                            and sum(television.sound_copies.values()) == 7))
        # The encoder is given the samples in this machine's byte order.
        native = array.array('h', given[1])
        if sys.byteorder == 'little':
            native.byteswap()
        self.assertEqual(encoder.given[1], native.tobytes())
        # No packet leaves while the encoder gives nothing. Then each is numbered in turn and names the
        # sample its frame was made at, and the two before it follow it.
        self.assertEqual([(p['sequence'], p['number'], p['sample'], p['frame']) for p in television.sound_packets],
                         [(n, n - 1, am.SOUND_FIRST_SAMPLE + 480 * n, b'frame %d' % (n + 1)) for n in range(1, 6)])
        self.assertEqual((television.sound_copies, television.sound_strays), ({1: 2, 2: 2, 3: 2, 4: 1}, []))
        # What the encoder gives trails what it was given, so the time is told that many samples on.
        clock = am.SoundClock()
        clock.heard(am.SOUND_RATE, 10.0)
        link.sound.sync(clock, 10.0, first=True)
        self.assertTrue(television.wait_for(lambda: television.sound_syncs))
        sync = television.sound_syncs[0]
        self.assertEqual(sync['sample'], am.SOUND_FIRST_SAMPLE + am.SOUND_RATE + 240)
        self.assertEqual(sync['sample'] - sync['play'], 3748)
        self.assertAlmostEqual(sync['time'], 10.0, places=3)
        link.close()
        self.assertTrue(encoder.closed)

    @unittest.skipUnless(am.AacEld.library(), NEEDS_ENCODER)        # with the library, the encoder must work
    def test_a_television_plays_what_this_computer_plays(self):
        television = self.television()
        sender = self.sender(television, sound=sound_command(self.dir / 'sound.log'))
        self.assert_mirrors(television, sender)
        self.assertEqual(sender.named('playing'), [{'event': 'playing', 'sound': True}])
        self.assertEqual((television.sound['ct'], television.sound['spf'], television.sound['audioFormat']),
                         (8, 480, 0x1000000))
        self.assertEqual(television.recorded_before, ['sound', 'picture'])
        self.assertTrue(television.wait_for(lambda: len(television.sound_packets) >= 250 and len(television.sound_syncs) >= 2))
        packets, syncs = list(television.sound_packets), list(television.sound_syncs)
        self.assertEqual([p['sequence'] for p in packets], list(range(1, len(packets) + 1)))
        self.assertEqual([p['number'] for p in packets], list(range(len(packets))))
        # Sound heard before the picture's first frame is not sent, and a busy computer may hear some.
        skipped = packets[0]['sample'] - am.SOUND_FIRST_SAMPLE
        self.assertEqual(skipped % 480, 0)
        self.assertLess(skipped, am.SOUND_RATE)
        self.assertEqual([p['sample'] for p in packets],
                         [packets[0]['sample'] + 480 * n for n in range(len(packets))])
        self.assertLessEqual(max(p['size'] for p in packets), 1472)
        self.assertEqual({television.sound_copies.get(p['sequence']) for p in packets[:-3]}, {2})
        self.assertEqual(television.sound_strays, [])
        # A receiver's decoder makes of the packets what was played, the encoder's delay behind:
        # the stand-in plays a ramp on the left that starts over every 65536 samples.
        left, right = decode_aac_eld([p['frame'] for p in packets])
        compared = 0
        for n in range(960, len(left)):
            played = (skipped + n - 240) & 0xffff
            if abs(played - 0x8000) > 2400:                                     # away from where it starts over
                compared += 1
                self.assertLess(abs(left[n] - (played - 0x10000 if played & 0x8000 else played)), 400, n)
        self.assertGreater(compared, 100000)
        self.assertLess(max(map(abs, right[960:])), 100)
        # The time is told of the samples as they leave the encoder, so the sound plays when it was heard and 85 ms.
        heard_from = self.heard_from()
        for sync in syncs:
            self.assertEqual(sync['sample'] - sync['play'] & 0xffffffff, 3748)
            heard = heard_from + (sync['sample'] - 240 - am.SOUND_FIRST_SAMPLE) / 44100
            self.assertAlmostEqual(sync['time'], heard, delta=0.02)
        waits = sorted(p['arrived'] - (heard_from + (p['sample'] - am.SOUND_FIRST_SAMPLE + 480) / 44100) for p in packets)
        self.assertLess(waits[len(waits) // 2], 0.03, waits[len(waits) // 2])
        self.assertEqual(sender.named('error'), [])
        self.assertEqual(sender.stop(), 0)

    def test_without_an_encoder_a_television_that_takes_aac_eld_gets_the_picture_alone(self):
        television = self.television()
        with unittest.mock.patch.object(am.AacEld, '_library', False):
            self.assertFalse(am.AacEld.available())
            link = am.open_link('127.0.0.1', television.port, sound=True)
        self.addCleanup(link.close)
        self.assertIsNone(link.sound)
        # Its sound stream is described as it would be, and the session started after its streams.
        self.assertEqual((television.sound['ct'], television.sound['spf'], television.sound['audioFormat']),
                         (8, 480, 0x1000000))
        self.assertEqual((television.recorded_before, television.volume_requests), ([], []))

    def test_a_television_that_is_started_only_after_its_streams_is_asked_again(self):
        television = self.television(record_last=True, sound_formats=am.SOUND_ALAC)
        sender = self.sender(television, sound=sound_command(self.dir / 'sound.log'))
        self.assert_mirrors(television, sender)
        self.assertEqual(television.requests[6:11], ['SETUP session', 'RECORD session'] + ['SETUP session'] * 2
                         + ['RECORD session'])
        self.assertEqual(television.recorded_before, [])
        self.assertTrue(television.wait_for(lambda: len(television.sound_packets) >= 20))
        self.assertEqual(sender.stop(), 0)

    def test_over_a_wireless_network_a_television_is_given_longer_to_show_and_play(self):
        television = self.television(sound_formats=am.SOUND_ALAC)
        with unittest.mock.patch.object(am, '_over_wireless', return_value=True) as asked:
            link = am.open_link('127.0.0.1', television.port, sound=True)
        self.addCleanup(link.close)
        asked.assert_called_once_with('127.0.0.1')
        self.assertEqual((television.picture['latencyMs'], link.lead), (100, 0.1))
        self.assertEqual((television.sound['latencyMax'], link.sound.delay), (7497, 7497))      # 170 ms of samples
        clock = am.SoundClock()
        clock.heard(am.SOUND_RATE, 10.0)
        link.sound.sync(clock, 10.0, first=True)
        self.assertTrue(television.wait_for(lambda: television.sound_syncs))
        sync = television.sound_syncs[0]
        self.assertEqual(sync['sample'] - sync['play'] & 0xffffffff, 7497)

    def test_a_wireless_network_is_one_whose_interface_holds_the_address(self):
        self.assertFalse(am._over_wireless('127.0.0.1'))
        self.assertFalse(am._over_wireless('not an address'))
        wireless = lambda path: path in ('/sys/class/net/lo/wireless', '/sys/class/net/made-up/phy80211')
        with unittest.mock.patch.object(am.os.path, 'exists', wireless), \
                unittest.mock.patch.object(am.socket, 'if_nameindex', return_value=[(1, 'lo'), (9, 'made-up')]):
            self.assertTrue(am._over_wireless('127.0.0.1'))                     # the address of an interface that is
            self.assertFalse(am._over_wireless('192.0.2.7'))                    # an address no wireless interface holds
            self.assertTrue(am._over_wireless('fe80::1%made-up'))               # an address that names its interface
            self.assertFalse(am._over_wireless('fe80::1%eth0'))
            if ' lo\n' in Path('/proc/net/if_inet6').read_text():
                self.assertTrue(am._over_wireless('::1'))

    def test_a_television_that_refuses_the_sound_it_said_it_takes_still_shows_the_screen(self):
        # One that says ALAC and refuses it, in either shape, and one that says AAC-ELD and refuses that:
        # the other form is described, on which nothing is sent.
        for connections, formats, refused, described in ((False, am.SOUND_ALAC, 2, 8), (True, am.SOUND_ALAC, 2, 8),
                                                         (False, None, 8, 2)):
            television = self.television(sound_formats=formats, refuses_sound=refused, connections=connections)
            sender = self.sender(television, sound=sound_command(self.dir / 'sound.log'))
            self.assert_mirrors(television, sender)
            self.assertEqual(sender.named('playing'), [{'event': 'playing', 'sound': False}])
            self.assertEqual((television.sound['ct'], 'streamConnections' in television.sound), (described, connections))
            self.assertEqual((television.sound_packets, television.volume_requests), ([], []))
            self.assertFalse((self.dir / 'sound.log').exists())
            self.assertEqual(sender.stop(), 0)

    def test_a_television_with_no_volume_to_report_starts_where_a_sender_starts_it(self):
        television = self.television(volume=None, sound_formats=am.SOUND_ALAC)
        sender = self.sender(television, sound=sound_command(self.dir / 'sound.log'))
        self.assert_mirrors(television, sender)
        self.assertEqual(television.volume_requests, ['GET_PARAMETER volume', 'SET_PARAMETER volume: -20.000000'])
        self.assertTrue(television.wait_for(lambda: len(television.sound_packets) >= 20))

    def test_the_picture_goes_on_when_the_sound_stops(self):
        television = self.television(sound_formats=am.SOUND_ALAC)
        sender = self.sender(television, sound=sound_command(self.dir / 'sound.log', limit=44100))
        self.assert_mirrors(television, sender)
        self.assertEqual(sender.wait_for('sound'), {'event': 'sound', 'travels': False})
        seen = len(television.frames)
        self.assertTrue(television.wait_for(lambda: len(television.frames) >= seen + 30))
        heard = len(television.sound_packets)
        time.sleep(0.3)
        self.assertEqual(len(television.sound_packets), heard)
        self.assertEqual(sender.named('error'), [])
        self.assertEqual(sender.stop(), 0)

    def test_a_television_that_wants_another_clock_gets_the_screen_as_a_video(self):
        television = self.television(clock='PTP')
        sender = self.sender(television)
        error = sender.wait_for('error')
        self.assertEqual((error or {}).get('code'), 'unavailable', sender.events)
        self.assertEqual(sender.stop(), 2)
        self.assertEqual(television.picture, {})


def moving_picture(path: Path, seconds: int) -> None:
    """A real H.264 picture for a receiver that decodes what it is sent."""
    subprocess.run(['ffmpeg', '-v', 'error', '-y', '-f', 'lavfi', '-i', 'testsrc2=size=1280x720:rate=30',
                    '-t', str(seconds), '-pix_fmt', 'yuv420p', '-c:v', 'libx264', '-preset', 'veryfast',
                    '-tune', 'zerolatency', '-profile:v', 'high', '-g', '30', '-bsf:v', 'h264_metadata=aud=insert',
                    '-f', 'h264', str(path)], check=True)


TONE_PEAK = 2896                        # ffmpeg's sine is an eighth of full scale, and 3 dB less in each of two channels


def tone_command() -> list[str]:
    """A steady tone in place of what plays on the computer, at the pace it would be heard."""
    return ['ffmpeg', '-hide_banner', '-loglevel', 'error', '-nostdin', '-re', '-f', 'lavfi',
            '-i', f'sine=frequency=440:sample_rate={am.SOUND_RATE}', '-ac', '2',
            '-c:a', 'pcm_s16be', '-flush_packets', '1', '-f', 's16be', 'pipe:1']


def uxplay_check(out: Path) -> None:
    """Mirror six seconds of a moving test picture and a tone to UxPlay and
    compare what it decoded with what was sent. Needs UxPlay, ffmpeg and a
    private Avahi, and so a container: see desktop/airplay-test."""
    work = Path(tempfile.mkdtemp(prefix='uxplay-'))
    os.makedirs('/run/dbus', exist_ok=True)
    subprocess.run(['dbus-daemon', '--system', '--fork'], check=True)
    subprocess.run(['avahi-daemon', '-D', '--no-drop-root', '--no-chroot'], check=True)
    video = work / 'sent.h264'
    moving_picture(video, 6)
    log = open(out / 'uxplay.log', 'w')
    heard = work / 'heard.raw'              # in place of a loudspeaker: the samples UxPlay would play
    uxplay = subprocess.Popen(['uxplay', '-n', 'StandIn', '-p', '7000', '-vs', 'fakesink', '-as',
                               f'audioconvert ! audio/x-raw,format=S16LE,channels=2,rate={am.SOUND_RATE} ! '
                               f'filesink location={heard} append=true',
                               '-vdmp', str(work / 'received'), '-pw', 'open sesame', '-d'], cwd=work, stdout=log, stderr=log)
    try:
        end = time.monotonic() + 10
        while True:
            try:
                socket.create_connection(('127.0.0.1', 7001), timeout=0.5).close()
                break
            except OSError:
                if time.monotonic() > end:
                    raise SystemExit('UxPlay did not start: see uxplay.log')
                time.sleep(0.2)
        turned_away = Sender(7001, capture_command(work / 'commands.log', source=str(video)), password='sesame')
        assert (turned_away.wait_for('error') or {}).get('code') == 'password', turned_away.events
        turned_away.stop()
        sender = Sender(7001, capture_command(work / 'commands.log', source=str(video)), sound=tone_command(),
                        password='open sesame')
        try:
            assert sender.wait_for('playing') == {'event': 'playing', 'sound': True}, sender.events
            time.sleep(4 * am.STATS_INTERVAL + 0.3)     # until its fourth report, which counts the last frames
            code = sender.stop()
        finally:
            sender.stop()
        assert code == 0 and sender.events[-1] == {'event': 'ended'}, sender.events
        assert not sender.named('sound'), sender.events
        sent = sum(int(event['fps'] * am.STATS_INTERVAL + 0.5) for event in sender.named('stats'))
    finally:
        uxplay.send_signal(signal.SIGINT)
        try:
            uxplay.wait(timeout=5)
        except subprocess.TimeoutExpired:
            uxplay.kill()
        log.close()

    def probe(path: Path) -> str:
        return subprocess.run(['ffprobe', '-v', 'error', '-count_frames', '-select_streams', 'v:0', '-show_entries',
                               'stream=codec_name,profile,width,height,nb_read_frames', '-of', 'csv=p=0', str(path)],
                              check=True, capture_output=True, text=True).stdout.strip()

    received = work / 'received.h264'
    assert received.exists(), 'UxPlay wrote no picture: see uxplay.log'
    assert probe(received) == probe(video) == 'h264,High,1280,720,180', (probe(received), probe(video))
    assert sent >= 170, sender.events
    # What UxPlay decoded is the picture that was sent, frame for frame.
    digests = [subprocess.run(['ffmpeg', '-v', 'error', '-i', str(path), '-f', 'md5', '-'], check=True,
                              capture_output=True, text=True).stdout.strip() for path in (video, received)]
    assert digests[0] == digests[1], digests
    text = (out / 'uxplay.log').read_text(errors='replace')
    latencies = sorted(float(value) for value in re.findall(r'video: .*latency = +(-?[0-9.]+)', text))
    assert len(latencies) >= 170, len(latencies)
    assert -0.05 < latencies[len(latencies) // 2] < 0.05, latencies[len(latencies) // 2]
    subprocess.run(['ffmpeg', '-v', 'error', '-y', '-i', str(received), '-vf', r'select=eq(n\,90)', '-frames:v', '1',
                    '-q:v', '4', str(out / 'airplay-received-by-uxplay.jpg')], check=True)
    print(f'UxPlay decoded all 180 frames, identical to what was sent; it measured each '
          f'{latencies[len(latencies) // 2] * 1000:.1f} ms after its capture time (median).')
    # And what it would have played is the tone, at its level, for as long as it was sent.
    samples = array.array('h', heard.read_bytes()[:heard.stat().st_size // 4 * 4])
    if sys.byteorder == 'big':
        samples.byteswap()
    seconds = len(samples) / 2 / am.SOUND_RATE
    peak = max(abs(value) for value in samples)
    loud = (sum(value * value for value in samples) / len(samples)) ** 0.5
    assert 7.0 < seconds < 4 * am.STATS_INTERVAL + 1.5, seconds
    assert abs(peak - TONE_PEAK) <= 2 and abs(loud - TONE_PEAK / 2 ** 0.5) < 15, (peak, loud)
    # Each packet reached it ahead of the moment it is to be played, 85 ms after it was heard.
    early = sorted(-float(value) for value in re.findall(r'audio: .*latency = +(-?[0-9.]+)', text))
    assert len(early) >= 700 and 0.03 < early[len(early) // 2] < 0.11 and early[len(early) // 50] > 0, (
        len(early), early[len(early) // 2], early[:5])
    print(f'UxPlay decoded {seconds:.1f} s of the tone at its level (peak {peak}); the sound reached it '
          f'{early[len(early) // 2] * 1000:.0f} ms ahead of when it is to be played (median).')


def doubletake_check(out: Path) -> None:
    """Mirror to the doubletake project's test receiver, which follows what its
    authors saw televisions do: one that asks no code, one that shows a code,
    and one that insists on a clock protocol not spoken here. It opens every
    frame with keys it derived itself, so it tells whether the pairing and the
    sealing here are the real ones and not just the stand-in's. Then it is sent
    a moving picture and a tone, the tone as AAC-ELD, decodes both and plays
    them to nowhere at the times they carry, once as they arrive and once
    losing packets of sound on the way, and says what it heard. Needs the
    receiver built: see desktop/airplay-test."""
    work = Path(tempfile.mkdtemp(prefix='doubletake-'))
    counts: dict[str, dict[str, str]] = {}

    class Receiver:
        def __init__(self, name: str, profile: str, *options: str, decode: bool = False):
            self.name = name
            self.path = out / f'doubletake-{name}.log'
            self.log = open(self.path, 'w')
            self.proc = subprocess.Popen(['doubletake-test-receiver', '-profile', profile,
                                          f'-decode={str(decode).lower()}', '-debug',
                                          '-listen', '127.0.0.1:7000', *options], stdout=self.log, stderr=self.log)
            end = time.monotonic() + 10
            while 'listening on' not in self.path.read_text(errors='replace'):
                assert time.monotonic() < end and self.proc.poll() is None, f'{name}: the receiver did not start'
                time.sleep(0.05)

        def __enter__(self):
            return self

        def __exit__(self, *exc) -> None:
            self.proc.terminate()
            self.proc.wait(timeout=5)
            self.log.close()
            final = re.findall(r'^final stats: (.*)$', self.path.read_text(errors='replace'), re.M)
            counts[self.name] = dict(pair.split('=', 1) for pair in final[-1].split()) if final else {}

    def mirror(name: str, identity: dict | None = None, *, picture: str = 'drawn',
               sound: list[str] | None = None, seconds: float = 5.0) -> None:
        sender = Sender(7000, capture_command(work / f'{name}.capture', source=picture), identity=identity,
                        sound=sound)
        try:
            playing = sender.wait_for('playing')
            assert playing and playing['sound'] == bool(sound), (name, sender.events)
            time.sleep(seconds)
            assert not sender.named('error') and not sender.named('sound'), (name, sender.events)
        finally:
            code = sender.stop()
        assert code == 0, (name, code, sender.events)

    def refused(name: str, code: str, identity: dict | None = None) -> None:
        sender = Sender(7000, capture_command(work / f'{name}.capture'), identity=identity)
        try:
            error = sender.wait_for('error')
            assert (error or {}).get('code') == code, (name, sender.events)
        finally:
            sender.stop()

    def mirrored(name: str) -> int:
        seen = counts[name]
        frames = int(seen['video_decrypted'])
        assert frames >= 120 and seen['video_crypto_errors'] == '0', (name, seen)
        # Asked for the time and answered, sent an event and answered, kept alive, told at the end.
        assert seen['timing'] == '3/3' and seen['events'] == '1' and seen['teardown'] == '1', (name, seen)
        assert int(seen['feedback']) >= 2, (name, seen)
        return frames

    def heard(name: str) -> dict[str, str]:
        """What the receiver decoded and played: the tone at its level, every
        sample of it, and sound and picture that belong together."""
        seen = counts[name]
        mirrored(name)
        played = int(seen['audio_played'])
        assert played >= 4 * am.SOUND_RATE and int(seen['audio_samples']) - played < am.SOUND_RATE // 2, (name, seen)
        # AAC-ELD keeps a tone's strength and lets single samples stand a little above it.
        assert abs(int(seen['audio_peak']) - TONE_PEAK) <= TONE_PEAK * 0.1, (name, seen)
        assert abs(float(seen['audio_rms']) - TONE_PEAK / 2 ** 0.5) < 30, (name, seen)
        assert (seen['lost'], seen['missing_samples'], seen['decode_errors'], seen['timestamp_errors']) == (
            '0', '0', '0', '0'), (name, seen)
        assert int(seen['video_decoded']) >= 120, (name, seen)
        skew = re.fullmatch(r'([0-9.]+)(ms|µs|s)', seen['av_skew'])
        assert skew and float(skew[1]) * {'s': 1000, 'ms': 1, 'µs': 0.001}[skew[2]] < 100, (name, seen)
        return seen

    with Receiver('no-code', 'roku'):
        mirror('no-code')
    with Receiver('code', 'roku', '-auth', 'pin', '-code', '4826'):
        refused('code', 'pairing')
        try:
            asked_for_code('127.0.0.1', 7000).complete_pin_pairing('0000')
            raise AssertionError('a wrong code was taken')
        except ValueError:
            pass
        identity = asked_for_code('127.0.0.1', 7000).complete_pin_pairing('4826')
        mirror('code', identity)
        stranger = {**am.new_identity(), 'accessory_ltpk': identity['accessory_ltpk']}
        refused('code', 'pairing', stranger)
    with Receiver('other-clock', 'lg'):
        refused('other-clock', 'unavailable')
    assert int(counts['other-clock']['video_decrypted']) == 0, counts['other-clock']
    print(f"doubletake's receiver opened every frame it was sent: {mirrored('no-code')} with no code and "
          f"{mirrored('code')} after its code. It refused a wrong code and an identity it had not seen, "
          'and the one that wants another clock was left to the video path.')

    video = work / 'sent.h264'
    moving_picture(video, 12)
    # The receiver's picture decoder takes some tenths of a second to start the first time it is
    # used in a container, which its measure of sound against picture would count against the sender.
    with Receiver('first', 'roku', decode=True):
        mirror('first', picture=str(video), sound=tone_command(), seconds=1.5)
    with Receiver('sound', 'roku', decode=True):
        mirror('sound', picture=str(video), sound=tone_command())
    with Receiver('sound-lost', 'roku', '-audio-drop-every', '20', decode=True):
        mirror('sound-lost', picture=str(video), sound=tone_command())
    whole, mended = heard('sound'), heard('sound-lost')
    assert whole['recovered'] == '0' and int(mended['recovered']) >= 20, (whole, mended)
    print(f"It decoded {int(whole['audio_played']) / am.SOUND_RATE:.1f} s of the tone from AAC-ELD at its level "
          f"(peak {whole['audio_peak']}) with no sample missing, and played it within {whole['av_skew']} of the "
          f"picture. Losing every twentieth packet, it asked again for {mended['recovered']} and missed none.")


CLICK_PROGRAM = r"""
import array, subprocess, sys, time
player = subprocess.Popen(['pacat', '--playback', '--latency-msec=10', '--rate=44100', '--format=s16le',
                           '--channels=2', '-d', sys.argv[1]], stdin=subprocess.PIPE)
piece = 441
quiet, loud = bytes(piece * 4), array.array('h', [8000] * (piece * 2)).tobytes()
start, n = time.monotonic(), 0
while True:
    n += 1
    wait = start + n * piece / 44100 - time.monotonic()
    if wait > 0:
        time.sleep(wait)
    if n % 100 == 50:
        print(repr(time.monotonic()), flush=True)
    player.stdin.write(loud if n % 100 == 50 else quiet)
    player.stdin.flush()
"""


def capture_check(out: Path) -> None:
    """Listen to this computer as a cast does (sound_capture_command) on
    PipeWire, the sound server of an installed system, with a sink that plays
    to nowhere. Something clicks once a second. The sender's clock is to put
    each click where it was played, a second of sound is to be a second of
    samples, and muting or turning down the sink, as "Mute local speakers while
    casting" does, is to leave what is sent as it was. Needs PipeWire with a
    session bus of its own, and so a container: see desktop/airplay-test."""
    quiet = {'stdout': subprocess.DEVNULL, 'stderr': subprocess.DEVNULL}
    servers = [subprocess.Popen(['pipewire'], **quiet)]
    time.sleep(0.5)
    servers += [subprocess.Popen([name], **quiet) for name in ('wireplumber', 'pipewire-pulse')]
    end = time.monotonic() + 10
    while subprocess.run(['pactl', 'info'], **quiet).returncode:
        assert time.monotonic() < end, 'the sound server did not start'
        time.sleep(0.1)
    # A sink as PipeWire makes one for a sound card. (A null-sink module's monitor follows the sink's volume.)
    subprocess.run(['pw-cli', 'create-node', 'adapter', '{ factory.name=support.null-audio-sink node.name=nowhere '
                    'media.class=Audio/Sink object.linger=true audio.position=[FL FR] }'], check=True, **quiet)
    end = time.monotonic() + 10
    while subprocess.run(['pactl', 'set-default-sink', 'nowhere'], **quiet).returncode:
        assert time.monotonic() < end, 'the sink did not appear'
        time.sleep(0.1)

    def listen(seconds: float) -> tuple[array.array, am.SoundClock, list[float]]:
        """What the capture gave, the clock a session keeps of it and when each piece came."""
        proc = subprocess.Popen(am.sound_capture_command(), stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                stderr=subprocess.PIPE)
        clock, data, came = am.SoundClock(), bytearray(), []
        start = time.monotonic()
        while time.monotonic() - start < seconds:
            chunk = os.read(proc.stdout.fileno(), 1 << 16)
            assert chunk, proc.stderr.read()
            came.append(time.monotonic())
            data += chunk
            clock.heard(len(data) // 4, came[-1])
        proc.kill()
        proc.wait()
        complaints = proc.stderr.read().decode(errors='replace')
        proc.stdout.close()
        proc.stderr.close()
        assert not complaints, complaints
        samples = array.array('h', bytes(data[:len(data) // 4 * 4]))
        samples.byteswap()
        return samples[0::2], clock, came

    clicking = subprocess.Popen([sys.executable, '-c', CLICK_PROGRAM, 'nowhere'], stdout=subprocess.PIPE, text=True)
    time.sleep(1.2)
    left, clock, came = listen(9.0)
    clicking.kill()
    played = [float(line) for line in clicking.communicate()[0].split()]
    found, at = [], 0
    while at < len(left):
        if abs(left[at]) > 2000:
            found.append(at)
            at += am.SOUND_RATE // 2
        else:
            at += 1
    assert len(found) >= 7, found
    # A second of sound is a second of samples: nothing was dropped or sent twice on the way.
    apart = [b - a for a, b in zip(found, found[1:])]
    assert all(abs(samples - am.SOUND_RATE) <= 4 for samples in apart), apart
    # The moment the sender's clock gives a click is when it was handed to the sink, and a little for the way there.
    late = [(clock.start + sample / am.SOUND_RATE - min(played, key=lambda t: abs(t - clock.start - sample / am.SOUND_RATE)))
            * 1000 for sample in found]
    assert all(0 <= ms < 25 for ms in late), late
    gaps = sorted(b - a for a, b in zip(came, came[1:]))
    assert gaps[len(gaps) // 2] < 0.012, gaps[len(gaps) // 2]         # a packet's worth at a time

    def level() -> float:
        heard = listen(2.0)[0]
        heard = heard[len(heard) // 2:]
        return (sum(sample * sample for sample in heard) / len(heard)) ** 0.5

    tone = subprocess.Popen(['ffmpeg', '-hide_banner', '-loglevel', 'error', '-nostdin', '-re', '-f', 'lavfi',
                             '-i', f'sine=frequency=440:sample_rate={am.SOUND_RATE}', '-ac', '2',
                             '-f', 'pulse', '-device', 'nowhere', 'tone'])
    time.sleep(1.0)
    levels = {'as it was': level()}
    subprocess.run(['pactl', 'set-sink-mute', 'nowhere', '1'], check=True)
    time.sleep(0.3)
    levels['muted'] = level()
    subprocess.run(['pactl', 'set-sink-mute', 'nowhere', '0'], check=True)
    subprocess.run(['pactl', 'set-sink-volume', 'nowhere', '30%'], check=True)
    time.sleep(0.3)
    levels['turned down'] = level()
    tone.kill()
    tone.wait()
    for server in reversed(servers):
        server.terminate()
        server.wait()
    (out / 'capture.json').write_text(json.dumps({'late': late, 'apart': apart, 'levels': levels}, indent=1))
    assert all(abs(value - TONE_PEAK / 2 ** 0.5) < 20 for value in levels.values()), levels
    print(f'On PipeWire, {len(found)} clicks a second apart were each given the moment they were played, '
          f'{sorted(late)[len(late) // 2]:.1f} ms late (median), in pieces {gaps[len(gaps) // 2] * 1000:.1f} ms apart. '
          f'A tone was sent at its level with the sink muted and turned down.')


class HostileReceiverTests(unittest.TestCase):
    def test_an_answer_that_announces_an_endless_body_is_refused(self):
        here, there = socket.socketpair()
        self.addCleanup(here.close)
        self.addCleanup(there.close)
        here.settimeout(1.0)
        control = am.Control.__new__(am.Control)
        control.sock, control.cseq, control.sealed, control.headers, control._proof = here, 0, None, [], None
        there.sendall(b'RTSP/1.0 200 OK\r\nContent-Length: 999999999\r\n\r\n')
        with self.assertRaisesRegex(am.AirPlayMirroringError, 'unexpected'):
            control.request('GET', '/info')

    def test_a_length_below_nothing_from_the_tv_is_not_answered_for_ever(self):
        answers = []

        class Events:
            def recv(self, _):
                return b'POST /x RTSP/1.0\r\nContent-Length: -42\r\n\r\n'

            def sendall(self, data):
                answers.append(data)
                if len(answers) > 20:
                    raise KeyboardInterrupt

        session = types.SimpleNamespace(
            link=types.SimpleNamespace(events=Events(), events_sealed=None), _events_buf=bytearray(),
            selector=types.SimpleNamespace(unregister=lambda _: None))
        try:
            am.MirroringSession._read_events(session)
        except KeyboardInterrupt:
            pass
        self.assertEqual(answers, [])


if __name__ == '__main__':
    if sys.argv[1:2] == ['uxplay']:
        uxplay_check(Path(sys.argv[2]))
        print('AIRPLAY MIRRORING TO UXPLAY PASSED')
    elif sys.argv[1:2] == ['capture']:
        capture_check(Path(sys.argv[2]))
        print('LISTENING TO THIS COMPUTER FOR AIRPLAY PASSED')
    elif sys.argv[1:2] == ['doubletake']:
        doubletake_check(Path(sys.argv[2]))
        print('AIRPLAY MIRRORING TO THE DOUBLETAKE RECEIVER PASSED')
    else:
        unittest.main()
