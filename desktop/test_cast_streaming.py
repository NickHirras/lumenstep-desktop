# SPDX-License-Identifier: GPL-2.0-or-later
"""Cast Streaming: wire formats against the Open Screen Library's own test packets,
one stream's bookkeeping with a clock the test holds, and whole sessions against
a stand-in receiver over loopback with a stand-in for the capture program.

The byte arrays marked "Open Screen" are the inputs of its unit tests
(cast/streaming/impl/*_unittest.cc, BSD license), so what this sender reads and
writes is checked against the reference and not only against itself.
"""
from __future__ import annotations

import json
import os
from pathlib import Path
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate()

import cast_streaming as cs
import casting_crypto as crypto

SENDER, RECEIVER = 1, 2


def offer(kind: str = 'video', **extra) -> cs.StreamOffer:
    ssrc = 60001 if kind == 'video' else 101
    return cs.StreamOffer(kind=kind, index=0 if kind == 'audio' else 1, ssrc=ssrc,
                          aes_key=bytes(range(16)), aes_iv_mask=bytes(range(100, 116)),
                          receiver_ssrc=ssrc + 1, max_bitrate=4000000, **extra)


class WireFormatTests(unittest.TestCase):
    def test_offer_names_h264_and_opus_the_way_android_tv_expects(self):
        streams = cs.new_stream_offers(width=1728, height=1080, fps=30, bitrate=4000000, audio=True)
        message = cs.offer_message(streams, 7)
        self.assertEqual((message['type'], message['seqNum']), ('OFFER', 7))
        self.assertEqual(message['offer']['castMode'], 'mirroring')
        audio, video = message['offer']['supportedStreams']
        self.assertEqual((audio['type'], audio['codecName'], audio['rtpPayloadType'], audio['timeBase']),
                         ('audio_source', 'opus', 127, '1/48000'))
        self.assertEqual((video['type'], video['codecName'], video['rtpPayloadType'], video['timeBase']),
                         ('video_source', 'h264', 96, '1/90000'))
        self.assertEqual(video['resolutions'], [{'width': 1728, 'height': 1080}])
        self.assertEqual((video['maxBitRate'], video['maxFrameRate'], video['targetDelay']),
                         (4000000, '30', cs.TARGET_DELAY_MS))
        for stream in (audio, video):
            self.assertEqual(stream['rtpProfile'], 'cast')
            self.assertEqual((len(stream['aesKey']), len(stream['aesIvMask'])), (32, 32))
        self.assertNotEqual(audio['aesKey'], video['aesKey'])
        self.assertNotEqual(audio['ssrc'], video['ssrc'])
        self.assertEqual([s['index'] for s in (audio, video)], [0, 1])
        only_video = cs.new_stream_offers(width=1280, height=720, fps=30, bitrate=2500000, audio=False)
        self.assertEqual([s.kind for s in only_video], ['video'])

    def test_answer_gives_the_port_and_the_receivers_ssrcs(self):
        streams = cs.new_stream_offers(width=1280, height=720, fps=30, bitrate=2500000, audio=True)
        port = cs.apply_answer({'type': 'ANSWER', 'result': 'ok', 'answer': {
            'udpPort': 43210, 'sendIndexes': [0, 1], 'ssrcs': [111, 222]}}, streams)
        self.assertEqual(port, 43210)
        self.assertEqual([s.receiver_ssrc for s in streams], [111, 222])

        # A speaker group takes the sound and not the picture.
        with self.assertRaisesRegex(cs.CastStreamingError, 'H.264'):
            cs.apply_answer({'result': 'ok', 'answer': {
                'udpPort': 43210, 'sendIndexes': [0], 'ssrcs': [111]}}, streams)
        with self.assertRaisesRegex(cs.CastStreamingError, 'no room'):
            cs.apply_answer({'result': 'error', 'error': {'code': 1, 'description': 'no room'}}, streams)
        for broken in ({'result': 'ok'}, {'result': 'ok', 'answer': {'udpPort': 'x'}},
                       {'result': 'ok', 'answer': {'udpPort': 0, 'sendIndexes': [1], 'ssrcs': [5]}},
                       {'result': 'ok', 'answer': {'udpPort': 9, 'sendIndexes': [0, 1], 'ssrcs': [5]}}):
            with self.assertRaises(cs.CastStreamingError):
                cs.apply_answer(broken, streams)

    def test_frame_encryption_counts_from_the_frame_number(self):
        key, mask = bytes(range(16)), bytes(range(100, 116))
        plain = b'The quick brown fox jumps over the lazy dog.' * 40
        for frame_id in (0, 1, 255, 256, 70000):
            counter = bytearray(mask)
            for i, byte in enumerate(frame_id.to_bytes(4, 'big')):
                counter[8 + i] ^= byte
            expected = subprocess.run(
                ['openssl', 'enc', '-aes-128-ctr', '-K', key.hex(), '-iv', counter.hex()],
                input=plain, capture_output=True, check=True).stdout
            encrypted = cs.crypt_frame(key, mask, frame_id, plain)
            self.assertEqual(encrypted, expected, frame_id)
            self.assertEqual(cs.crypt_frame(key, mask, frame_id, encrypted), plain)
        self.assertNotEqual(cs.crypt_frame(key, mask, 0, plain), cs.crypt_frame(key, mask, 1, plain))
        self.assertEqual(crypto.aes128_ctr(key, mask, b''), b'')

    def test_rtp_packet_carries_the_cast_header(self):
        packet = cs.rtp_packet(payload_type=96, sequence=0x1234, rtp_timestamp=0x01020304,
                               ssrc=0x0A0B0C0D, key=True, frame_id=0x105, packet_id=2, packets=3,
                               referenced_frame_id=0x105, payload=b'xyz')
        self.assertEqual(packet, bytes([
            0x80,                      # version 2, no padding, no extension, no CSRC
            0x80 | 96,                 # marker (the frame's last packet), payload type
            0x12, 0x34,                # sequence number
            0x01, 0x02, 0x03, 0x04,    # RTP timestamp
            0x0A, 0x0B, 0x0C, 0x0D,    # SSRC
            0xC0,                      # key frame, referenced frame follows, no extensions
            0x05,                      # frame number, low byte
            0x00, 0x02,                # packet number
            0x00, 0x02,                # last packet number
            0x05,                      # referenced frame, low byte
        ]) + b'xyz')
        self.assertEqual(len(packet) - 3, cs.RTP_HEADER_SIZE)
        middle = cs.rtp_packet(payload_type=127, sequence=0x1FFFF, rtp_timestamp=1 << 32, ssrc=5,
                               key=False, frame_id=7, packet_id=0, packets=3, referenced_frame_id=6,
                               payload=b'')
        self.assertEqual(middle[1], 127)                 # no marker before the last packet
        self.assertEqual(middle[2:8], b'\xff\xff\x00\x00\x00\x00')
        self.assertEqual((middle[12], middle[18]), (0x40, 6))
        self.assertEqual([cs.packet_count(n) for n in (0, 1, cs.MAX_PAYLOAD_SIZE, cs.MAX_PAYLOAD_SIZE + 1)],
                         [1, 1, 1, 2])
        self.assertLessEqual(cs.RTP_HEADER_SIZE + cs.MAX_PAYLOAD_SIZE, cs.MAX_PACKET_SIZE)

    def test_sender_report_matches_open_screen(self):
        # Open Screen, sender_report_unittest.cc, without the report block.
        expected = bytes([
            0b10000000, 200, 0x00, 0x06,
            0x00, 0x00, 0x00, 0x01,
            0xe0, 0x73, 0x2e, 0x54, 0x80, 0x00, 0x00, 0x00,
            0x00, 0x14, 0x99, 0x70,
            0x00, 0x00, 0x01, 0xff,
            0x00, 0x07, 0x11, 0x0d,
        ])
        self.assertEqual(cs.sender_report(1, 0xe0732e5480000000, 0x00149970, 0x1ff, 0x07110d), expected)
        self.assertEqual(cs.ntp_timestamp(0xe0732e54 - cs.NTP_UNIX_OFFSET + 0.5), 0xe0732e5480000000)

    def parse(self, packet, last_frame_id=0):
        return cs.parse_rtcp(bytes(packet), receiver_ssrc=RECEIVER, sender_ssrc=SENDER,
                             last_frame_id=last_frame_id)

    def test_reads_open_screen_receiver_report_and_picture_loss(self):
        report = [
            0b10000001, 201, 0x00, 0x07,
            0x00, 0x00, 0x00, 0x02,
            0x00, 0x00, 0x00, 0x01,
            0x05, 0x01, 0x02, 0x03,
            0x09, 0x09, 0x09, 0x02,
            0x00, 0x00, 0x00, 0xaa,
            0x0b, 0x0c, 0x8f, 0xed,
            0x00, 0x01, 0x00, 0x00,
        ]
        fb = self.parse(report)
        self.assertEqual((fb.last_report, fb.report_delay), (0x0b0c8fed, 1.0))
        self.assertFalse(fb.picture_lost)
        self.assertIsNone(fb.checkpoint)

        def picture_loss(receiver, sender):
            return [0b10000000 | 1, 206, 0x00, 0x02, 0, 0, 0, receiver, 0, 0, 0, sender]
        self.assertTrue(self.parse(picture_loss(2, 1)).picture_lost)
        self.assertFalse(self.parse(picture_loss(3, 1)).picture_lost)
        self.assertFalse(self.parse(picture_loss(2, 3)).picture_lost)
        # A compound packet: both parts count.
        both = self.parse(report + picture_loss(2, 1))
        self.assertTrue(both.picture_lost)
        self.assertEqual(both.last_report, 0x0b0c8fed)

        garbage = [0x42, 0x61, 0x16, 0x17, 0x26, 0x73, 0x74, 0x65, 0x72, 0x21, 0x21, 0x21]
        self.assertIsNone(self.parse(garbage))
        self.assertIsNone(self.parse(report[:-3]))
        self.assertIsNotNone(self.parse([]))

    def test_reads_open_screen_feedback(self):
        simple = [
            0b10000000 | 15, 206, 0x00, 0x04,
            0x00, 0x00, 0x00, 0x02,
            0x00, 0x00, 0x00, 0x01,
            ord('C'), ord('A'), ord('S'), ord('T'),
            0x0a, 0x00, 0x02, 0x26,
        ]
        fb = self.parse(simple, 42)
        self.assertEqual((fb.checkpoint, fb.playout_delay_ms, fb.nacks, fb.acks), (10, 550, [], []))
        # The same byte, when the newest frame is 0x22a, means frame 0x20a.
        self.assertEqual(self.parse(simple, 0x22a).checkpoint, 0x20a)

        nacks = [
            0b10000000 | 15, 206, 0x00, 0x0b,
            0x00, 0x00, 0x00, 0x02,
            0x00, 0x00, 0x00, 0x01,
            ord('C'), ord('A'), ord('S'), ord('T'),
            0x0a, 0x07, 0x02, 0x28,
            0x0b, 0x00, 0x03, 0b00000000,
            0x0b, 0x00, 0x07, 0b10001101,
            0x0d, 0xff, 0xff, 0b00000000,
            0x0b, 0x00, 0x0b, 0b00000000,
            0x0c, 0xff, 0xff, 0b00000000,
            0x0d, 0x00, 0x01, 0b00000000,
            0x0e, 0x00, 0x00, 0b01000010,
        ]
        fb = self.parse(nacks, 42)
        self.assertEqual((fb.checkpoint, fb.playout_delay_ms), (10, 552))
        # Open Screen then drops what a whole-frame entry already covers.
        self.assertEqual(sorted(set(fb.nacks) - {(13, 1)}), [
            (11, 3), (11, 7), (11, 8), (11, 10), (11, 11), (11, 15),
            (12, cs.ALL_PACKETS_LOST), (13, cs.ALL_PACKETS_LOST),
            (14, 0), (14, 2), (14, 7),
        ])

        smaller = [
            0b10000000 | 15, 206, 0x00, 0x07,
            0x00, 0x00, 0x00, 0x02,
            0x00, 0x00, 0x00, 0x01,
            ord('C'), ord('A'), ord('S'), ord('T'),
            0x0a, 0x01, 0x01, 0x26,
            0x0b, 0x00, 0x03, 0b00000000,
            ord('C'), ord('S'), ord('T'), ord('2'),
            0x99, 0x02,
            0b00000010, 0b00000000,
        ]
        fb = self.parse(smaller, 100)
        self.assertEqual((fb.checkpoint, fb.playout_delay_ms, fb.nacks, fb.acks), (10, 294, [(11, 3)], [13]))

        larger = [
            0b10000000 | 15, 206, 0x00, 0x08,
            0x00, 0x00, 0x00, 0x02,
            0x00, 0x00, 0x00, 0x01,
            ord('C'), ord('A'), ord('S'), ord('T'),
            0x0a, 0x00, 0x01, 0x26,
            ord('C'), ord('S'), ord('T'), ord('2'),
            0x99, 0x0a,
            0b11111111, 0b11111111,
            0b00000000, 0b00000001, 0b00000000, 0b00000000,
            0b00000000, 0b00000000, 0b00000000, 0b10000000,
        ]
        self.assertEqual(self.parse(larger, 100).acks, [*range(12, 28), 36, 91])

        # Another stream's feedback, and feedback before the first frame.
        other = list(simple)
        other[11] = 9
        self.assertIsNone(self.parse(other, 42).checkpoint)
        first = list(simple)
        first[16] = 0xff
        self.assertEqual(self.parse(first, -1).checkpoint, -1)
        self.assertIsNone(self.parse(simple[:-2] + [0, 0, 0, 0], 42) and None)

    def test_frame_numbers_grow_back_from_one_byte(self):
        self.assertEqual([cs.expand_at_most(limit, low) for limit, low in
                          ((42, 10), (0x22a, 0x0a), (300, 44), (300, 45), (-1, 255), (5, 250))],
                         [10, 0x20a, 300, 45, -1, -6])
        self.assertEqual([cs.expand_above(floor, low) for floor, low in
                          ((10, 11), (10, 10), (254, 0), (-1, 0), (0x20a, 0x0b))],
                         [11, 266, 256, 0, 0x20b])


# --- A receiver to send to ---

def cast_feedback(receiver_ssrc: int, sender_ssrc: int, checkpoint: int,
                  losses: list[tuple[int, int]], acks: list[int]) -> bytes:
    body = struct.pack('>II4sBBH', receiver_ssrc, sender_ssrc, b'CAST', checkpoint & 0xFF,
                       len(losses), cs.TARGET_DELAY_MS)
    for frame_id, packet_id in losses:
        body += struct.pack('>BHB', frame_id & 0xFF, packet_id, 0)
    bits = 0
    for frame_id in acks:
        if 0 <= frame_id - (checkpoint + 2) < 16:
            bits |= 1 << (frame_id - (checkpoint + 2))
    body += b'CST2' + bytes([0, 2, bits & 0xFF, bits >> 8])
    return struct.pack('>BBH', 0x80 | 15, 206, len(body) // 4) + body


def receiver_report(receiver_ssrc: int, sender_ssrc: int, last_report: int = 0, delay: float = 0.0) -> bytes:
    return struct.pack('>BBHIIIIIII', 0x80 | 1, 201, 7, receiver_ssrc, sender_ssrc, 0, 0, 0,
                       last_report, int(delay * 65536))


def picture_loss(receiver_ssrc: int, sender_ssrc: int) -> bytes:
    return struct.pack('>BBHII', 0x80 | 1, 206, 2, receiver_ssrc, sender_ssrc)


class _ReceivedStream:
    def __init__(self, offer: cs.StreamOffer):
        self.offer = offer
        self.packets: dict[int, dict[int, bytes]] = {}
        self.meta: dict[int, tuple[bool, int, int, int]] = {}
        self.first_seen: dict[int, float] = {}
        self.frames: list[dict] = []
        self.checkpoint = -1
        self.highest = -1
        self.skipped = 0
        self.report: tuple[int, float] | None = None
        self.reports: list[tuple[int, int, float]] = []
        self.sequences: list[int] = []


class StandInReceiver:
    """What a Cast receiver does with a mirroring stream, as far as the sender
    can tell: it puts frames together, decrypts them in order and reports. Like
    Open Screen's, it takes no frame numbered further than MAX_UNACKED_FRAMES
    past the last one it used, and when a frame is late and never completes it
    goes on from the next whole key frame."""

    def __init__(self, streams: list[cs.StreamOffer]):
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.sock.bind(('127.0.0.1', 0))
        self.sock.settimeout(0.005)
        self.port = self.sock.getsockname()[1]
        self.streams = {s.ssrc: _ReceivedStream(s) for s in streams}
        self.lose: set[tuple[str, int, int]] = set()    # (kind, frame, packet): lost the first time
        self.lost: list[tuple[str, int, int]] = []
        self.deaf = False                                # hears nothing, says nothing
        self.report_interval = 0.02
        self.peer = None
        self._ask_key = False
        self._stop = threading.Event()
        self._thread = threading.Thread(target=self._run, daemon=True)
        self._thread.start()

    def stream(self, kind: str) -> _ReceivedStream:
        return next(s for s in self.streams.values() if s.offer.kind == kind)

    def ask_for_key_frame(self) -> None:
        self._ask_key = True

    def close(self) -> None:
        self._stop.set()
        self._thread.join(timeout=2)
        self.sock.close()

    def _run(self) -> None:
        next_report = 0.0
        while not self._stop.is_set():
            try:
                data, self.peer = self.sock.recvfrom(2048)
            except socket.timeout:
                data = b''
            except OSError:
                return
            if self.deaf:
                continue
            if data:
                self._packet(data)
            now = time.monotonic()
            if self.peer is not None and now >= next_report:
                next_report = now + self.report_interval
                self._report(now)

    def _packet(self, data: bytes) -> None:
        if data[1] == 200:
            ssrc, ntp, rtp = struct.unpack_from('>IQI', data, 4)
            stream = self.streams[ssrc]
            stream.report = ((ntp >> 16) & 0xFFFFFFFF, time.monotonic())
            stream.reports.append((ntp, rtp, time.time()))
            return
        first, second, sequence, rtp, ssrc, bits, frame_byte, packet_id, last_packet, ref_byte = \
            struct.unpack_from('>BBHIIBBHHB', data)
        stream = self.streams[ssrc]
        assert first == 0x80 and (second & 0x7F) == stream.offer.payload_type
        assert bits & 0x40 and not bits & 0x3F
        assert bool(second & 0x80) == (packet_id == last_packet)
        stream.sequences.append(sequence)
        frame_id = cs.expand_above(stream.checkpoint, frame_byte)
        loss = (stream.offer.kind, frame_id, packet_id)
        if loss in self.lose:
            self.lose.discard(loss)
            self.lost.append(loss)
            return
        if frame_id <= stream.checkpoint or frame_id > stream.checkpoint + cs.MAX_UNACKED_FRAMES:
            return
        stream.highest = max(stream.highest, frame_id)
        stream.packets.setdefault(frame_id, {})[packet_id] = data[cs.RTP_HEADER_SIZE:]
        stream.first_seen.setdefault(frame_id, time.monotonic())
        referenced = frame_id - ((frame_byte - ref_byte) & 0xFF)
        stream.meta[frame_id] = (bool(bits & 0x80), rtp, last_packet + 1, referenced)
        self._advance(stream)

    @staticmethod
    def _complete(stream: _ReceivedStream, frame_id: int) -> bool:
        parts = stream.packets.get(frame_id)
        return parts is not None and len(parts) == stream.meta[frame_id][2]

    def _advance(self, stream: _ReceivedStream) -> None:
        while True:
            following = stream.checkpoint + 1
            if not self._complete(stream, following):
                # Wait for it until it is late, then go on from a whole key frame.
                known = [f for f in stream.first_seen if f >= following]
                late = known and time.monotonic() >= stream.first_seen[min(known)] + stream.offer.target_delay_ms / 1000
                key = next((f for f in sorted(stream.packets)
                            if f > following and stream.meta[f][0] and self._complete(stream, f)), None)
                if not late or key is None:
                    break
                for skipped in range(following, key):
                    stream.packets.pop(skipped, None)
                    stream.meta.pop(skipped, None)
                    stream.first_seen.pop(skipped, None)
                stream.skipped += key - following
                following = key
            parts = stream.packets[following]
            key, rtp_timestamp, count, referenced = stream.meta[following]
            encrypted = b''.join(parts[i] for i in range(count))
            stream.frames.append({
                'id': following, 'key': key, 'rtp': rtp_timestamp, 'referenced': referenced,
                'data': cs.crypt_frame(stream.offer.aes_key, stream.offer.aes_iv_mask, following, encrypted),
                'at': time.monotonic(),
            })
            del stream.packets[following], stream.meta[following], stream.first_seen[following]
            stream.checkpoint = following

    def _report(self, now: float) -> None:
        for stream in self.streams.values():
            if stream.report is None:
                continue                                  # nothing to time against yet
            self._advance(stream)
            losses = []
            for frame_id in range(stream.checkpoint + 1, stream.highest + 1):
                parts = stream.packets.get(frame_id)
                if not parts:
                    losses.append((frame_id, cs.ALL_PACKETS_LOST))
                    continue
                losses += [(frame_id, pid) for pid in range(stream.meta[frame_id][2]) if pid not in parts]
            complete = [f for f in stream.packets if self._complete(stream, f)]
            report_id, heard = stream.report
            packet = receiver_report(stream.offer.receiver_ssrc, stream.offer.ssrc, report_id, now - heard)
            packet += cast_feedback(stream.offer.receiver_ssrc, stream.offer.ssrc, stream.checkpoint,
                                    losses[:255], complete)
            if self._ask_key and stream.offer.kind == 'video':
                self._ask_key = False
                packet += picture_loss(stream.offer.receiver_ssrc, stream.offer.ssrc)
            try:
                self.sock.sendto(packet, self.peer)
            except OSError:
                pass


# --- A capture program to read from ---

CAPTURE_PROGRAM = r'''
import os, select, struct, sys, time
log = open(sys.argv[1], 'a', buffering=1)
sizes = [int(n) for n in sys.argv[2].split(',')]
fps = float(sys.argv[3])
frames = int(sys.argv[4])
out = sys.stdout.buffer
key = True
n = 0
start = time.monotonic()
while frames == 0 or n < frames:
    wait = start + n / fps - time.monotonic()
    ready, _, _ = select.select([0], [], [], max(0.0, wait))
    if ready:
        line = os.read(0, 256)
        if not line:
            break
        for command in line.decode().split():
            log.write(command + '\n')
        if line[:1] in (b'K', b'B'):
            key = True
        continue
    micros = int(time.monotonic() * 1e6)
    size = sizes[n % len(sizes)]
    body = struct.pack('>QBQ', n, key, micros)
    body += bytes([n & 255]) * (size - len(body))
    out.write(b'LSC1' + bytes([1 if key else 0, 0, 0, 0]) + struct.pack('>IQ', len(body), micros) + body)
    out.flush()
    key = False
    n += 1
if frames:
    while os.read(0, 256):
        pass
log.write('end\n')
'''

AUDIO_PROGRAM = r'''
import socket, struct, sys, time
sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
port = int(sys.argv[1])
start = time.monotonic()
n = 0
while True:
    time.sleep(max(0.0, start + n * 0.01 - time.monotonic()))
    header = struct.pack('>BBHII', 0x80, 97, n & 0xFFFF, n * 480, 7)
    sock.sendto(header + struct.pack('>Qd', n, time.monotonic()) + b'o' * 60, ('127.0.0.1', port))
    n += 1
'''


def read_frame(data: bytes) -> tuple[int, bool, float]:
    number, key, micros = struct.unpack_from('>QBQ', data)
    assert data[17:] == bytes([number & 255]) * (len(data) - 17)
    return number, bool(key), micros / 1e6


def wait_for(condition, timeout: float = 8.0, what: str = 'condition'):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        result = condition()
        if result:
            return result
        time.sleep(0.01)
    raise AssertionError(f'Timed out waiting for {what}')


class StreamSenderTests(unittest.TestCase):
    def sender(self, kind='video') -> cs.StreamSender:
        return cs.StreamSender(offer(kind), unix_offset=1000.0)

    def send_all(self, sender, now):
        packets = []
        while (chosen := sender.next_packet(now)) is not None:
            packet = sender.build_packet(*chosen)
            sender.packet_sent(*chosen, len(packet), now)
            packets.append(packet)
        return packets

    def feedback(self, sender, now, **fields):
        sender.on_feedback(cs.Feedback(**fields), now)

    def test_frames_go_out_in_order_and_leave_when_confirmed(self):
        sender = self.sender()
        big = os.urandom(cs.MAX_PAYLOAD_SIZE * 2 + 10)
        self.assertEqual(sender.enqueue(big, key=True, reference_time=10.0, rtp_timestamp=900), 0)
        self.assertEqual(sender.enqueue(b'delta', key=False, reference_time=10.033, rtp_timestamp=3870), 1)
        self.assertEqual(sender.enqueue(b'key', key=True, reference_time=10.066, rtp_timestamp=6840), 2)
        packets = self.send_all(sender, 10.07)
        self.assertEqual(len(packets), 5)
        heads = [struct.unpack_from('>BBHIIBBHHB', p) for p in packets]
        self.assertEqual([(h[6], h[7], h[8], h[9], bool(h[5] & 0x80)) for h in heads], [
            (0, 0, 2, 0, True), (0, 1, 2, 0, True), (0, 2, 2, 0, True),
            (1, 0, 0, 0, False),                  # a delta frame builds on the frame before
            (2, 0, 0, 2, True),                   # a key frame on itself
        ])
        self.assertEqual([h[2] for h in heads], [(heads[0][2] + i) & 0xFFFF for i in range(5)])
        self.assertEqual([bool(h[1] & 0x80) for h in heads], [False, False, True, True, True])
        payload = b''.join(p[cs.RTP_HEADER_SIZE:] for p in packets[:3])
        self.assertEqual(cs.crypt_frame(sender.offer.aes_key, sender.offer.aes_iv_mask, 0, payload), big)
        self.assertIsNone(sender.next_packet(10.07))
        self.assertEqual(sender.oldest_reference_time(), 10.0)

        self.feedback(sender, 10.08, checkpoint=0, acks=[2])
        self.assertEqual(sorted(sender.frames), [1])
        self.feedback(sender, 10.09, checkpoint=2)
        self.assertEqual((sender.frames, sender.checkpoint, sender.oldest_reference_time()), ({}, 2, None))
        # A report about frames that were never sent changes nothing.
        self.feedback(sender, 10.1, checkpoint=9)
        self.assertEqual(sender.checkpoint, 2)

    def test_missing_packets_go_again_but_not_ones_still_on_their_way(self):
        sender = self.sender()
        sender.enqueue(os.urandom(cs.MAX_PAYLOAD_SIZE * 3), key=True, reference_time=1.0, rtp_timestamp=0)
        first = self.send_all(sender, 1.0)
        sender.round_trip = 0.02
        # Sent 5 ms ago with a 20 ms round trip: the report and the packet crossed.
        self.feedback(sender, 1.005, checkpoint=-1, nacks=[(0, 1)])
        self.assertIsNone(sender.next_packet(1.005))
        self.feedback(sender, 1.05, checkpoint=-1, nacks=[(0, 1)])
        again = self.send_all(sender, 1.05)
        self.assertEqual(len(again), 1)
        self.assertEqual(again[0][12:], first[1][12:])              # the same packet of the same frame
        self.assertNotEqual(again[0][2:4], first[1][2:4])           # under a new sequence number
        self.assertEqual((sender.packets_resent, sender.packets_lost), (1, 1))
        self.feedback(sender, 1.2, checkpoint=-1, nacks=[(0, cs.ALL_PACKETS_LOST), (5, 0), (0, 77)])
        self.assertEqual(len(self.send_all(sender, 1.2)), 3)

    def test_last_packet_goes_again_until_the_receiver_knows_the_frame(self):
        sender = self.sender()
        sender.enqueue(b'a' * 3000, key=True, reference_time=1.0, rtp_timestamp=0)
        sent = self.send_all(sender, 1.0)
        self.assertFalse(sender.has_packets)
        due = sender.kickstart_time()
        self.assertAlmostEqual(due, 1.0 + cs.TARGET_DELAY_MS / 1000 / 20)
        self.assertIsNone(sender.next_packet(due - 0.001))
        frame, packet_id = sender.next_packet(due)
        self.assertEqual(packet_id, frame.packets - 1)
        again = sender.build_packet(frame, packet_id)
        self.assertEqual(again[12:], sent[-1][12:])
        sender.packet_sent(frame, packet_id, len(again), due)
        # Sent twice, but nothing was reported missing: this is not loss.
        self.assertEqual((sender.packets_resent, sender.packets_lost), (1, 0))
        self.feedback(sender, due + 0.01, checkpoint=-1, nacks=[(0, 0)])
        self.assertIsNone(sender.kickstart_time())                # now it knows

    def test_picture_loss_asks_for_a_key_frame_unless_one_is_on_its_way(self):
        sender = self.sender()
        self.assertFalse(sender.needs_key_frame)
        sender.enqueue(b'k', key=True, reference_time=1.0, rtp_timestamp=0)
        self.send_all(sender, 1.0)
        self.feedback(sender, 1.01, picture_lost=True)
        self.assertFalse(sender.needs_key_frame)                  # frame 0 is the key frame it lacks
        self.feedback(sender, 1.02, checkpoint=0)
        sender.enqueue(b'd', key=False, reference_time=1.03, rtp_timestamp=2970)
        self.feedback(sender, 1.04, picture_lost=True)
        self.assertTrue(sender.needs_key_frame)
        sender.enqueue(b'k', key=True, reference_time=1.06, rtp_timestamp=5940)
        self.assertFalse(sender.needs_key_frame)

    def test_holds_no_more_frames_than_one_byte_can_tell_apart(self):
        sender = self.sender('audio')
        for n in range(cs.MAX_UNACKED_FRAMES):
            self.assertTrue(sender.has_room)
            sender.enqueue(b'o', key=True, reference_time=n * 0.01, rtp_timestamp=n * 480)
        self.assertFalse(sender.has_room)
        with self.assertRaises(cs.CastStreamingError):
            sender.enqueue(b'o', key=True, reference_time=2.0, rtp_timestamp=99999)
        # Giving frames up does not make room: the receiver would not know the
        # numbers that follow. Only its own word does.
        self.assertFalse(sender.can_cancel)
        sender.cancel_in_flight()
        self.assertEqual((sender.frames, sender.checkpoint), ({}, cs.MAX_UNACKED_FRAMES - 1))
        self.assertFalse(sender.has_room)
        self.feedback(sender, 2.0, checkpoint=9)
        self.assertEqual((sender.confirmed, sender.checkpoint), (9, cs.MAX_UNACKED_FRAMES - 1))
        self.assertTrue(sender.has_room)
        self.assertFalse(sender.can_cancel)
        self.assertEqual(sender.enqueue(b'o', key=True, reference_time=2.0, rtp_timestamp=99999),
                         cs.MAX_UNACKED_FRAMES)
        self.assertEqual(struct.unpack_from('>B', self.send_all(sender, 2.0)[0], 13)[0],
                         cs.MAX_UNACKED_FRAMES)
        self.feedback(sender, 2.1, checkpoint=cs.MAX_UNACKED_FRAMES - 30)
        self.assertTrue(sender.can_cancel)

    def test_reports_tie_the_stream_clock_to_the_time_of_day(self):
        sender = self.sender()
        self.assertIsNone(sender.take_report(5.0))                # nothing to report before a frame
        sender.enqueue(b'k', key=True, reference_time=5.0, rtp_timestamp=45000)
        report = sender.take_report(5.25)
        kind, ssrc, ntp, rtp = struct.unpack_from('>xBxxIQI', report)
        self.assertEqual((kind, ssrc), (200, sender.offer.ssrc))
        self.assertEqual(ntp, cs.ntp_timestamp(1005.25))
        self.assertEqual(rtp, 45000 + 90000 // 4)                 # a quarter second after the frame
        self.assertIsNone(sender.take_report(5.3))
        self.assertIsNotNone(sender.take_report(5.25 + cs.RTCP_INTERVAL))

        # The receiver held the first report 30 ms and its answer came 40 ms after it left.
        self.feedback(sender, 5.29, last_report=(ntp >> 16) & 0xFFFFFFFF, report_delay=0.03)
        self.assertAlmostEqual(sender.round_trip, 0.01, places=4)
        self.feedback(sender, 9.0, last_report=12345, report_delay=0.0)
        self.assertAlmostEqual(sender.round_trip, 0.01, places=4)  # not a report of ours


class SessionTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.dir = Path(self.tmp.name)
        self.program = self.dir / 'capture.py'
        self.program.write_text(CAPTURE_PROGRAM)
        self.log = self.dir / 'commands.log'
        self.log.touch()
        self.events: list[dict] = []
        self.session = None
        self.thread = None
        self.failure: list[Exception] = []

    def capture_command(self, sizes='300,5000,40000', fps=30, frames=0) -> list[str]:
        return [sys.executable, '-B', str(self.program), str(self.log), sizes, str(fps), str(frames)]

    def commands(self) -> list[str]:
        return self.log.read_text().split()

    def start(self, *, audio=False, **capture) -> StandInReceiver:
        streams = ([offer('audio')] if audio else []) + [offer('video')]
        receiver = StandInReceiver(streams)
        self.addCleanup(receiver.close)
        self.session = cs.MirroringSession('127.0.0.1', receiver.port, streams,
                                           video_command=self.capture_command(**capture),
                                           audio=audio, emit=self.events.append)

        def run():
            try:
                self.session.run()
            except Exception as err:
                self.failure.append(err)
        self.thread = threading.Thread(target=run, daemon=True)
        self.thread.start()
        self.addCleanup(self.finish)
        return receiver

    def finish(self):
        if self.session is not None:
            self.session.stop()
        self.thread.join(timeout=5)
        self.assertFalse(self.thread.is_alive())

    def named(self, name: str) -> list[dict]:
        return [e for e in self.events if e.get('event') == name]

    def test_frames_arrive_whole_in_order_and_on_time(self):
        receiver = self.start()
        video = receiver.stream('video')
        wait_for(lambda: len(video.frames) >= 60, what='60 frames')
        self.finish()
        self.assertEqual(self.failure, [])
        self.assertEqual([f['id'] for f in video.frames], list(range(len(video.frames))))
        seen = [read_frame(f['data']) for f in video.frames]
        self.assertEqual([n for n, _, _ in seen], list(range(len(seen))))
        self.assertEqual([f['key'] for f in video.frames], [True] + [False] * (len(seen) - 1))
        self.assertEqual([f['referenced'] for f in video.frames], [0] + list(range(len(seen) - 1)))
        self.assertEqual({len(f['data']) for f in video.frames}, {300, 5000, 40000})
        # Sent the moment it was captured: nothing waits behind anything else.
        delays = sorted(f['at'] - captured for f, (_, _, captured) in zip(video.frames, seen))
        self.assertLess(delays[len(delays) // 2], 0.05, delays)
        self.assertLess(delays[-1], 0.25, delays)
        # The stream's clock runs at 90 kHz from capture times.
        span = (video.frames[-1]['rtp'] - video.frames[0]['rtp']) / 90000
        self.assertAlmostEqual(span, seen[-1][2] - seen[0][2], delta=0.002)
        # A report lets the receiver place any frame on the sender's time of day.
        ntp, rtp, _ = video.reports[-1]
        offset = time.time() - time.monotonic()
        last = video.frames[-1]
        placed = (ntp / (1 << 32) - cs.NTP_UNIX_OFFSET) + (last['rtp'] - rtp) / 90000
        self.assertAlmostEqual(placed, seen[-1][2] + offset, delta=0.01)
        self.assertEqual(len(self.named('playing')), 1)
        self.assertEqual(self.named('restart'), [])
        self.assertEqual([c for c in self.commands() if c != 'end'], [])
        wait_for(lambda: 'end' in self.commands(), what='the capture program to end')

    def test_lost_packets_are_sent_again(self):
        receiver = self.start()
        receiver.lose = {('video', 2, 5), ('video', 2, 27), ('video', 4, 0), ('video', 5, 3),
                         ('video', 6, 0), ('video', 8, 10), ('video', 8, 11), ('video', 8, 12)}
        video = receiver.stream('video')
        wait_for(lambda: len(video.frames) >= 30, what='30 frames')
        self.finish()
        self.assertEqual(len(receiver.lost), 8)
        self.assertEqual([read_frame(f['data'])[0] for f in video.frames], list(range(len(video.frames))))
        self.assertGreaterEqual(self.session.video.packets_resent, 8)
        self.assertEqual(self.named('restart'), [])
        self.assertNotIn('K', self.commands())

    def test_a_receiver_slow_to_report_is_not_a_poor_network(self):
        # Small frames now and then, as from a nearly still screen, to a receiver
        # that reports ten times a second: the last packet of most frames goes
        # twice. (A real TV did this, and it was once taken for loss.)
        with patch.object(cs, 'BITRATE_HOLD_SECONDS', 0.0):
            receiver = self.start(sizes='300', fps=20)
            receiver.report_interval = 0.1
            wait_for(lambda: len(self.named('stats')) >= 2, timeout=10, what='two rounds of statistics')
        self.finish()
        self.assertGreater(self.session.video.packets_resent, 20)
        self.assertEqual(self.session.video.packets_lost, 0)
        self.assertEqual([(e['lost'], e['bitrate']) for e in self.named('stats')],
                         [(0, 4000000)] * len(self.named('stats')))
        self.assertNotIn('B', self.commands())

    def test_picture_loss_brings_a_key_frame(self):
        receiver = self.start()
        video = receiver.stream('video')
        wait_for(lambda: len(video.frames) >= 10, what='10 frames')
        receiver.ask_for_key_frame()
        wait_for(lambda: sum(f['key'] for f in video.frames) == 2, what='a second key frame')
        self.assertEqual(self.commands().count('K'), 1)
        key = [f for f in video.frames if f['key']][1]
        self.assertEqual(key['referenced'], key['id'])
        self.assertTrue(read_frame(key['data'])[1])

    def test_starts_again_from_a_key_frame_when_the_receiver_falls_behind(self):
        with patch.object(cs, 'STALL_SECONDS', 0.3), patch.object(cs, 'BITRATE_HOLD_SECONDS', 0.0):
            receiver = self.start()
            video = receiver.stream('video')
            wait_for(lambda: len(video.frames) >= 10 and self.named('playing'), what='playing')
            receiver.deaf = True
            wait_for(lambda: self.named('restart'), what='a restart')
            before = len(video.frames)
            receiver.deaf = False
            wait_for(lambda: len(video.frames) >= before + 10, what='frames after the restart')
        restart = self.named('restart')[0]
        self.assertEqual(restart['bitrate'], int(4000000 * 0.6))
        self.assertIn('B', self.commands())
        self.assertIn(str(int(4000000 * 0.6)), self.commands())
        after = video.frames[before:]
        # What it had not confirmed was dropped: it goes on from a key frame,
        # and nothing from the gap is delivered late.
        self.assertTrue(after[0]['key'])
        self.assertGreater(read_frame(after[0]['data'])[0], read_frame(video.frames[before - 1]['data'])[0] + 1)
        numbers = [read_frame(f['data'])[0] for f in after]
        self.assertEqual(numbers, list(range(numbers[0], numbers[0] + len(numbers))))
        delay = after[-1]['at'] - read_frame(after[-1]['data'])[2]
        self.assertLess(delay, 0.25)
        self.assertGreater(video.skipped, 0)

    def test_finds_its_way_back_after_a_long_silence(self):
        # Long enough to use up every frame number the receiver would take.
        with patch.object(cs, 'STALL_SECONDS', 0.3):
            receiver = self.start(fps=60, sizes='300,2000')
            video = receiver.stream('video')
            wait_for(lambda: len(video.frames) >= 10 and self.named('playing'), what='playing')
            receiver.deaf = True
            last = video.checkpoint
            wait_for(lambda: not self.session.video.has_room, what='the frame numbers to run out')
            time.sleep(0.5)
            self.assertLessEqual(self.session.video.last_enqueued, last + cs.MAX_UNACKED_FRAMES)
            before = len(video.frames)
            receiver.deaf = False
            wait_for(lambda: video.frames[-1]['at'] - read_frame(video.frames[-1]['data'])[2] < 0.1
                     and len(video.frames) > before + 30, what='fresh frames again')
        self.assertEqual(self.failure, [])
        # Every frame it was given builds on one it was given.
        have = set()
        for frame in video.frames:
            self.assertTrue(frame['key'] or frame['referenced'] in have, frame['id'])
            have.add(frame['id'])

    def test_sound_arrives_beside_the_picture(self):
        audio_program = self.dir / 'audio.py'
        audio_program.write_text(AUDIO_PROGRAM)
        with patch.object(cs, 'audio_capture_command',
                          lambda port: [sys.executable, '-B', str(audio_program), str(port)]):
            receiver = self.start(audio=True)
            audio, video = receiver.stream('audio'), receiver.stream('video')
            wait_for(lambda: len(audio.frames) >= 150 and len(video.frames) >= 30, what='sound and picture')
        self.finish()
        self.assertEqual(self.failure, [])
        self.assertTrue(all(f['key'] and f['referenced'] == f['id'] for f in audio.frames))
        numbers = [struct.unpack_from('>Q', f['data'])[0] for f in audio.frames]
        self.assertEqual(numbers, list(range(numbers[0], numbers[0] + len(numbers))))
        steps = {b['rtp'] - a['rtp'] for a, b in zip(audio.frames, audio.frames[1:])}
        self.assertEqual(steps, {480})

        # Both streams land on one clock: each frame is placed where it was made.
        def placed(stream, frame, timebase):
            ntp, rtp, _ = stream.reports[-1]
            return (ntp / (1 << 32) - cs.NTP_UNIX_OFFSET) + (frame['rtp'] - rtp) / timebase
        offset = time.time() - time.monotonic()
        sound = audio.frames[-1]
        made = struct.unpack_from('>d', sound['data'], 8)[0]
        self.assertAlmostEqual(placed(audio, sound, 48000), made + offset, delta=0.04)
        picture = video.frames[-1]
        self.assertAlmostEqual(placed(video, picture, 90000), read_frame(picture['data'])[2] + offset, delta=0.01)

    def test_ends_with_a_reason_when_capture_stops_or_the_receiver_goes_quiet(self):
        receiver = self.start(frames=5)
        wait_for(lambda: len(receiver.stream('video').frames) == 5, what='5 frames')
        self.session.video_proc.stdin.close()
        self.thread.join(timeout=5)
        self.assertEqual([str(e) for e in self.failure], ['Screen capture stopped.'])

        self.failure.clear()
        self.events.clear()
        with patch.object(cs, 'RECEIVER_SILENCE_SECONDS', 0.5), patch.object(cs, 'STALL_SECONDS', 0.2):
            quiet = self.start()
            quiet.deaf = True
            self.thread.join(timeout=5)
        self.assertEqual([str(e) for e in self.failure], ['The TV stopped answering.'])
        # Before the receiver had confirmed anything, its silence is not a reason to send less.
        self.assertTrue(self.named('restart'))
        self.assertTrue(all(e['bitrate'] == 4000000 for e in self.named('restart')))
        self.assertEqual(self.named('playing'), [])

    def test_runs_as_a_program_until_its_input_ends(self):
        streams = [offer('video')]
        receiver = StandInReceiver(streams)
        self.addCleanup(receiver.close)
        config = {'host': '127.0.0.1', 'port': receiver.port, 'audio': False,
                  'streams': [s.to_config() for s in streams],
                  'videoCommand': self.capture_command()}
        proc = subprocess.Popen([sys.executable, '-B', str(Path(cs.__file__))],
                                stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        self.addCleanup(proc.stdout.close)
        self.addCleanup(lambda: proc.poll() is None and proc.kill())
        proc.stdin.write(json.dumps(config) + '\n')
        proc.stdin.flush()
        first = json.loads(proc.stdout.readline())
        self.assertEqual(first, {'event': 'playing'})
        wait_for(lambda: len(receiver.stream('video').frames) >= 20, what='20 frames')
        proc.stdin.close()
        self.assertEqual(proc.wait(timeout=5), 0)
        lines = [json.loads(line) for line in proc.stdout.read().splitlines()]
        self.assertEqual(lines[-1], {'event': 'ended'})
        wait_for(lambda: 'end' in self.commands(), what='the capture program to end')
        # The keys reach it on standard input, never on a command line.
        self.assertNotIn(streams[0].aes_key.hex(), ' '.join(proc.args))


if __name__ == '__main__':
    unittest.main()
