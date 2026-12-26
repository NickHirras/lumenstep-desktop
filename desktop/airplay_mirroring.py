# SPDX-License-Identifier: GPL-2.0-or-later
"""AirPlay screen mirroring: how an iPhone or a Mac shows its screen on a TV.

The receiver takes encoded frames over one TCP connection and shows each at the
time stamped on it, read against the sender's clock, which it asks for over UDP
every few seconds. Nothing is buffered as a video would be, so the picture
stays a fraction of a second behind the screen.

This speaks the original form of the protocol, the one UxPlay, RPiPlay and the
receivers built on them accept: two key pairs agree on a secret, the stream key
travels wrapped in a FairPlay message, and the frames are AES-128 in counter
mode. Those receivers unwrap the key with the published "playfair" code, which
reads it from the sender's two messages alone, so the messages here are fixed
and FAIRPLAY_KEY is what playfair makes of them. A receiver that checks the
messages as Apple's own do, or that pairs the HomeKit way, is left to the
caller, who plays the screen to it as a video instead (MirroringUnavailable).

There is no specification. The wire formats follow UxPlay's receiver
(github.com/FDH2/UxPlay, lib/raop_handlers.h and lib/raop_rtp_mirror.c), and
`desktop/airplay-test` checks this sender against the real thing.

Run as a program, this is one mirroring session. The casting service starts it
with the receiver's address and the capture command as one line of JSON on
standard input. Events leave as JSON lines on standard output. The end of
standard input ends the session.
"""
from __future__ import annotations

from collections import deque
import hashlib
import json
import os
import plistlib
import secrets
import selectors
import signal
import socket
import struct
import subprocess
import sys
import time

import casting_crypto as crypto
from cast_streaming import FRAME_HEADER_SIZE, FRAME_MAGIC, _die_with_parent

FEATURE_SCREEN = 1 << 7                 # takes a mirrored screen
FEATURE_LEGACY_PAIRING = 1 << 27
# Any of these and the receiver pairs the HomeKit way, with other stream keys.
FEATURE_HOMEKIT_PAIRING = (1 << 38) | (1 << 43) | (1 << 46) | (1 << 48)
STATUS_PIN_REQUIRED = 0x08
STATUS_PASSWORD_REQUIRED = 0x80

USER_AGENT = 'AirPlay/409.16'
SOURCE_VERSION = '409.16'
SENDER_MODEL = 'MacBookPro18,3'
NTP_UNIX_OFFSET = 2208988800
PACKET_HEADER_SIZE = 128
PACKET_VIDEO = 0
PACKET_CODEC = 1
OPTION_KEY_FRAME = 0x0010
OPTION_H264_CODEC = 0x0116
PLAYOUT_DELAY_MS = 90                   # what an iPhone asks for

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


class AirPlayMirroringError(RuntimeError):
    pass


class MirroringUnavailable(AirPlayMirroringError):
    """This receiver does not take the stream sent here."""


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
    return b'\x80\xd3\x00\x07\x00\x00\x00\x00' + request[24:32].ljust(8, b'\x00') + stamp + stamp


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

    def __init__(self, key: bytes, iv: bytes):
        self.key = key
        self.iv = int.from_bytes(iv, 'big')
        self.position = 0

    def crypt(self, data: bytes) -> bytes:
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


# --- The control connection ---

class Control:
    """RTSP requests to the receiver, one at a time."""

    def __init__(self, host: str, port: int, *, device_id: str, timeout: float = SETUP_TIMEOUT):
        self.sock = socket.create_connection((host, port), timeout=timeout)
        self.local_ip = self.sock.getsockname()[0]
        self.cseq = 0
        self._headers = [
            f'User-Agent: {USER_AGENT}',
            f'X-Apple-Device-ID: 0x{device_id.replace(":", "").lower()}',
            f'DACP-ID: {secrets.token_hex(8).upper()}',
            f'Active-Remote: {secrets.randbits(32)}',
        ]

    def send(self, method: str, path: str, body: bytes = b'', content_type: str = '',
             extra: tuple[str, ...] = ()) -> None:
        self.cseq += 1
        lines = [f'{method} {path} RTSP/1.0', f'CSeq: {self.cseq}', *self._headers, *extra,
                 f'Content-Length: {len(body)}']
        if content_type:
            lines.append(f'Content-Type: {content_type}')
        self.sock.sendall(('\r\n'.join(lines) + '\r\n\r\n').encode('latin-1') + body)

    def request(self, method: str, path: str, body: bytes = b'', content_type: str = '',
                extra: tuple[str, ...] = ()) -> tuple[int, bytes]:
        self.send(method, path, body, content_type, extra)
        buf = b''
        while b'\r\n\r\n' not in buf:
            chunk = self.sock.recv(4096)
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
            chunk = self.sock.recv(65536)
            if not chunk:
                raise AirPlayMirroringError('The TV closed the connection.')
            body += chunk
        return code, body[:length]

    def plist(self, method: str, path: str, payload: dict) -> dict:
        code, body = self.request(method, path, plistlib.dumps(payload, fmt=plistlib.FMT_BINARY),
                                  'application/x-apple-binary-plist')
        if code != 200:
            raise AirPlayMirroringError(f'The TV refused to set up mirroring ({method} answered {code}).')
        try:
            reply = plistlib.loads(body) if body else {}
        except Exception:
            raise AirPlayMirroringError('The TV answered with something unexpected.') from None
        return reply if isinstance(reply, dict) else {}


class Link:
    """A receiver ready for frames: what open_link() hands to MirroringSession."""

    def __init__(self, control: Control, url: str, data: socket.socket, timing: socket.socket,
                 cipher: KeyStream, events: socket.socket | None):
        self.control = control
        self.url = url
        self.data = data
        self.timing = timing
        self.cipher = cipher
        self.events = events

    def close(self) -> None:
        for sock in (self.data, self.timing, self.events, self.control.sock):
            if sock is not None:
                try:
                    sock.close()
                except OSError:
                    pass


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


def check_receiver(info: dict) -> None:
    """Raise MirroringUnavailable unless this receiver takes the original protocol."""
    try:
        features = int(info.get('features') or 0)
        status = int(info.get('statusFlags') or 0)
    except (TypeError, ValueError):
        raise MirroringUnavailable('The TV did not describe itself.') from None
    if not features & FEATURE_SCREEN:
        raise MirroringUnavailable('The TV does not take a mirrored screen.')
    if features & FEATURE_HOMEKIT_PAIRING:
        raise MirroringUnavailable('The TV pairs the HomeKit way.')
    if status & (STATUS_PIN_REQUIRED | STATUS_PASSWORD_REQUIRED):
        raise MirroringUnavailable('The TV asks for a code.')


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


def open_link(host: str, port: int, *, name: str = 'LumenStep') -> Link:
    """Pair, hand over the stream key and open the connection frames go down."""
    device_id = ':'.join(f'{b:02X}' for b in bytes([secrets.randbits(8) & 0xFE | 0x02]) + secrets.token_bytes(5))
    control = Control(host, port, device_id=device_id)
    timing = data = events = None
    try:
        info = read_info(control)
        check_receiver(info)
        secret = pair(control, required=bool(int(info.get('features') or 0) & FEATURE_LEGACY_PAIRING))
        send_key(control)
        key = FAIRPLAY_KEY if secret is None else _digest(FAIRPLAY_KEY, secret)

        timing = socket.socket(socket.AF_INET6 if ':' in control.local_ip else socket.AF_INET, socket.SOCK_DGRAM)
        timing.bind((control.local_ip, 0))
        url = f'rtsp://{control.local_ip}/{secrets.randbits(32)}'
        try:
            reply = control.plist('SETUP', url, {
                'deviceID': device_id, 'macAddress': device_id, 'model': SENDER_MODEL, 'name': name,
                'sessionUUID': '-'.join(secrets.token_hex(n).upper() for n in (4, 2, 2, 2, 6)),
                'sourceVersion': SOURCE_VERSION, 'isScreenMirroringSession': True,
                'timingProtocol': 'NTP', 'timingPort': timing.getsockname()[1],
                'et': 32, 'ekey': FAIRPLAY_WRAPPED_KEY, 'eiv': secrets.token_bytes(16),
            })
        except AirPlayMirroringError as err:
            raise MirroringUnavailable(str(err)) from None
        event_port = int(reply.get('eventPort') or 0)
        if event_port:
            events = socket.create_connection((host, event_port), timeout=SETUP_TIMEOUT)
        stream_id = secrets.randbits(63)
        reply = control.plist('SETUP', url, {'streams': [{
            'type': 110, 'streamConnectionID': stream_id, 'latencyMs': PLAYOUT_DELAY_MS,
            'timestampInfo': [{'name': n} for n in ('SubSu', 'BePxT', 'AfPxT', 'BefEn', 'EmEnc')],
        }]})
        streams = reply.get('streams') or [{}]
        data_port = int(streams[0].get('dataPort') or 0) if isinstance(streams[0], dict) else 0
        if not data_port:
            raise AirPlayMirroringError('The TV did not open a connection for the picture.')
        code, _ = control.request('RECORD', url)
        if code != 200:
            raise AirPlayMirroringError(f'The TV refused to start mirroring (RECORD answered {code}).')
        data = socket.create_connection((host, data_port), timeout=SETUP_TIMEOUT)
        data.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        return Link(control, url, data, timing, stream_cipher(key, stream_id), events)
    except BaseException:
        for sock in (data, timing, events, control.sock):
            if sock is not None:
                sock.close()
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
        for sock, handler in ((link.data, self._data_ready), (link.timing, self._read_timing),
                              (link.control.sock, self._read_control), (link.events, self._read_events)):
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

    def _read_timing(self) -> None:
        while True:
            try:
                request, address = self.link.timing.recvfrom(128)
            except (BlockingIOError, InterruptedError):
                return
            except OSError:
                return
            if len(request) >= 32:
                try:
                    self.link.timing.sendto(timing_reply(request, self.clock()), address)
                except OSError:
                    pass

    def _read_control(self) -> None:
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
        try:
            data = self.link.events.recv(65536)
        except (BlockingIOError, InterruptedError):
            return
        except OSError:
            data = b''
        if not data:
            self.selector.unregister(self.link.events)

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
        out = b''
        if frame.config is not None and frame.config != self._sent_config:
            self._sent_config = frame.config
            out = codec_packet(*frame.config, self.width, self.height, frame.captured)
        self._out_key = frame.key
        self._stat['frames'] += 1
        self._stat['bytes'] += len(frame.payload)
        # Frames are encrypted in the order they leave: one that is dropped
        # while it waits never touches the key stream.
        return (out + packet_header(len(frame.payload), PACKET_VIDEO, OPTION_KEY_FRAME if frame.key else 0,
                                    frame.captured)
                + self.link.cipher.crypt(frame.payload))

    def _send(self) -> None:
        blocked = False
        while not blocked and not self._stop:
            if self._out is None:
                if not self._queue:
                    break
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
        self._next_feedback = now + FEEDBACK_INTERVAL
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

    try:
        link = open_link(config['host'], int(config['port']), name=str(config.get('name') or 'LumenStep'))
    except MirroringUnavailable as err:
        emit({'event': 'error', 'code': 'unavailable', 'message': str(err)})
        return 2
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
