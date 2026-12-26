# SPDX-License-Identifier: GPL-2.0-or-later
"""AirPlay screen mirroring: wire formats, and whole sessions against a stand-in
receiver over loopback with a stand-in for the capture program.

The stand-in receiver is written from the same reading of the protocol as the
sender, so it shows that the two agree and that the sender keeps its place when
frames are dropped. `uxplay` mode is the check against someone else's code: it
mirrors a real H.264 picture to UxPlay and reads back what UxPlay decoded. Run
it through `desktop/airplay-test`, which gives it a container with no network.
"""
from __future__ import annotations

import json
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
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate()

import airplay_mirroring as am
import casting_crypto as crypto

UXPLAY_FEATURES = 0x527FFEE6            # what UxPlay 1.71 announces
PAIRING_FEATURES = UXPLAY_FEATURES | am.FEATURE_LEGACY_PAIRING
SPS = bytes.fromhex('6742c01fda014016ec0440000003004000000f03c60c92')
PPS = bytes.fromhex('68ce3c80')


# --- A receiver to send to ---

class StandInReceiver:
    """An AirPlay receiver of the original kind: pairs, takes the wrapped key,
    asks for the time and decrypts what arrives on the picture connection."""

    def __init__(self, *, features: int = PAIRING_FEATURES, status: int = 0, pairs: bool = True,
                 checks_key: bool = False, reads: bool = True):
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
        self.listener = socket.socket()
        self.listener.bind(('127.0.0.1', 0))
        self.listener.listen(1)
        self.port = self.listener.getsockname()[1]
        self._threads = [threading.Thread(target=self._serve, daemon=True)]
        self._threads[0].start()

    def close(self) -> None:
        self._closed = True
        self.reading.set()
        for sock in (self.listener, self._conn, self._data_conn, self._data_listener):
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
        try:
            conn, _ = self.listener.accept()
        except OSError:
            return
        self._conn = conn
        buf = b''
        while not self._closed:
            while b'\r\n\r\n' not in buf:
                try:
                    chunk = conn.recv(65536)
                except OSError:
                    return
                if not chunk:
                    return
                buf += chunk
            head, buf = buf.split(b'\r\n\r\n', 1)
            lines = head.decode('latin-1').split('\r\n')
            method, path = lines[0].split()[:2]
            headers = {k.strip().lower(): v.strip() for k, v in (line.split(':', 1) for line in lines[1:])}
            length = int(headers.get('content-length', 0))
            while len(buf) < length:
                chunk = conn.recv(65536)
                if not chunk:
                    return
                buf += chunk
            body, buf = buf[:length], buf[length:]
            self.requests.append(f'{method} {path if path.startswith("/") else "session"}')
            code, reply, kind = self._answer(method, path, body)
            if code is None:
                conn.close()
                return
            text = {200: 'OK', 466: 'Key Management Error'}.get(code, 'Error')
            out = [f'RTSP/1.0 {code} {text}', f'CSeq: {headers.get("cseq", "0")}', 'Server: AirTunes/220.68',
                   f'Content-Length: {len(reply)}']
            if kind:
                out.append(f'Content-Type: {kind}')
            try:
                conn.sendall(('\r\n'.join(out) + '\r\n\r\n').encode() + reply)
            except OSError:
                return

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
            if kind == am.PACKET_CODEC:
                sps_size = struct.unpack_from('>H', payload, 6)[0]
                pps_size = struct.unpack_from('>H', payload, 9 + sps_size)[0]
                self.configs.append({
                    'time': seconds, 'option': option, 'after': len(self.frames),
                    'sps': payload[8:8 + sps_size], 'pps': payload[11 + sps_size:11 + sps_size + pps_size],
                    'size': struct.unpack_from('<ff', header, 56),
                })
                continue
            clear = self._cipher.crypt(payload)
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


class Sender:
    """The sender as the casting service runs it: a program fed one line of JSON."""

    def __init__(self, port: int, command: list[str], *, bitrate: int = 4000000):
        self.events: list[dict] = []
        self.proc = subprocess.Popen(
            [sys.executable, '-B', str(Path(__file__).with_name('airplay_mirroring.py'))],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True,
        )
        self.proc.stdin.write(json.dumps({'host': '127.0.0.1', 'port': port, 'videoCommand': command,
                                          'width': 1280, 'height': 720, 'bitrate': bitrate}) + '\n')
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

    def test_a_receiver_of_another_kind_is_left_to_the_caller(self):
        am.check_receiver({'features': UXPLAY_FEATURES})
        for info in ({'features': 0}, {'features': UXPLAY_FEATURES | 1 << 38},
                     {'features': UXPLAY_FEATURES | 1 << 48}, {'features': UXPLAY_FEATURES, 'statusFlags': 8},
                     {'features': 'many'}):
            with self.assertRaises(am.MirroringUnavailable, msg=info):
                am.check_receiver(info)


class SessionTests(unittest.TestCase):
    def setUp(self):
        self.dir = Path(tempfile.mkdtemp(prefix='airplay-test-'))
        self.addCleanup(shutil.rmtree, self.dir, ignore_errors=True)
        self.log = self.dir / 'commands.log'

    def receiver(self, **options) -> StandInReceiver:
        receiver = StandInReceiver(**options)
        self.addCleanup(receiver.close)
        return receiver

    def sender(self, receiver: StandInReceiver, **options) -> Sender:
        sender = Sender(receiver.port, capture_command(self.log, **options))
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

    def test_a_homekit_receiver_is_left_to_the_caller(self):
        receiver = self.receiver(features=UXPLAY_FEATURES | 1 << 38 | 1 << 46)
        sender = self.sender(receiver)
        error = sender.wait_for('error')
        self.assertEqual((error or {}).get('code'), 'unavailable', sender.events)
        self.assertEqual(receiver.requests, ['GET /info'])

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

def uxplay_check(out: Path) -> None:
    """Mirror six seconds of a moving test picture to UxPlay and compare what it
    decoded with what was sent. Needs UxPlay, ffmpeg and a private Avahi, and
    so a container: see desktop/airplay-test."""
    work = Path(tempfile.mkdtemp(prefix='uxplay-'))
    os.makedirs('/run/dbus', exist_ok=True)
    subprocess.run(['dbus-daemon', '--system', '--fork'], check=True)
    subprocess.run(['avahi-daemon', '-D', '--no-drop-root', '--no-chroot'], check=True)
    video = work / 'sent.h264'
    subprocess.run(['ffmpeg', '-v', 'error', '-y', '-f', 'lavfi', '-i', 'testsrc2=size=1280x720:rate=30', '-t', '6',
                    '-pix_fmt', 'yuv420p', '-c:v', 'libx264', '-preset', 'veryfast', '-tune', 'zerolatency',
                    '-profile:v', 'high', '-g', '30', '-bsf:v', 'h264_metadata=aud=insert', '-f', 'h264', str(video)],
                   check=True)
    log = open(out / 'uxplay.log', 'w')
    uxplay = subprocess.Popen(['uxplay', '-n', 'StandIn', '-p', '7000', '-vs', 'fakesink', '-as', '0',
                               '-vdmp', str(work / 'received'), '-d'], cwd=work, stdout=log, stderr=log)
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
        sender = Sender(7001, capture_command(work / 'commands.log', source=str(video)))
        try:
            assert sender.wait_for('playing'), sender.events
            time.sleep(7.0)
            code = sender.stop()
        finally:
            sender.stop()
        assert code == 0 and sender.events[-1] == {'event': 'ended'}, sender.events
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
    latencies = sorted(float(value) for value in re.findall(r'latency = +(-?[0-9.]+)', text))
    assert len(latencies) >= 170, len(latencies)
    assert -0.05 < latencies[len(latencies) // 2] < 0.05, latencies[len(latencies) // 2]
    subprocess.run(['ffmpeg', '-v', 'error', '-y', '-i', str(received), '-vf', r'select=eq(n\,90)', '-frames:v', '1',
                    '-q:v', '4', str(out / 'airplay-received-by-uxplay.jpg')], check=True)
    print(f'UxPlay decoded all 180 frames, identical to what was sent; it measured each '
          f'{latencies[len(latencies) // 2] * 1000:.1f} ms after its capture time (median).')


if __name__ == '__main__':
    if sys.argv[1:2] == ['uxplay']:
        uxplay_check(Path(sys.argv[2]))
        print('AIRPLAY MIRRORING TO UXPLAY PASSED')
    else:
        unittest.main()
