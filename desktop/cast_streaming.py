# SPDX-License-Identifier: GPL-2.0-or-later
"""Cast Streaming: how Chrome, ChromeOS and Android mirror a screen to Google Cast.

The receiver's mirroring app takes encoded frames over UDP and shows each one a
fixed time after it was captured (the target delay). It reports several times a
second which frames arrived and which packets are missing. The sender resends
what was lost, and when the receiver falls behind it starts again from a key
frame at a lower bitrate, so the picture never queues up behind the present.

Wire formats follow the Open Screen Library (chromium.googlesource.com/openscreen,
cast/streaming).

Run as a program, this is the media half of one mirroring session. The casting
service negotiates over the receiver's control channel, then starts this with
the result as one line of JSON on standard input. Events leave as JSON lines on
standard output. The end of standard input ends the session.
"""
from __future__ import annotations

from collections import OrderedDict
from dataclasses import dataclass, field
import ctypes
import json
import os
import secrets
import selectors
import signal
import socket
import struct
import subprocess
import sys
import time

import casting_crypto as crypto

MIRRORING_APP_ID = '0F5096E8'
NS_WEBRTC = 'urn:x-cast:com.google.cast.webrtc'

# Android TV receivers expect these two payload types whatever the codecs are.
VIDEO_PAYLOAD_TYPE = 96
AUDIO_PAYLOAD_TYPE = 127
VIDEO_TIMEBASE = 90000
AUDIO_TIMEBASE = 48000
AUDIO_FRAME_SECONDS = 0.01
AUDIO_FRAME_TICKS = int(AUDIO_TIMEBASE * AUDIO_FRAME_SECONDS)
AUDIO_BITRATE = 128000

TARGET_DELAY_MS = 400
MAX_PACKET_SIZE = 1500 - 20 - 8        # Ethernet MTU less the IPv4 and UDP headers
RTP_HEADER_SIZE = 19                   # 12 bytes of RTP, 7 of Cast
MAX_PAYLOAD_SIZE = MAX_PACKET_SIZE - RTP_HEADER_SIZE - 4   # 4 kept free, as Chrome does
ALL_PACKETS_LOST = 0xFFFF
MAX_UNACKED_FRAMES = 120               # frame numbers travel as one byte
RTCP_INTERVAL = 0.5
BURST_INTERVAL = 0.01
PACKETS_PER_BURST = int((24 << 20) / 8 * BURST_INTERVAL / MAX_PACKET_SIZE)
NTP_UNIX_OFFSET = 2208988800

MIN_BITRATE = 500000
STALL_SECONDS = 1.0                    # the oldest unconfirmed frame is this old: start again
BITRATE_HOLD_SECONDS = 5.0             # between two changes of bitrate
BITRATE_RAISE_SECONDS = 30.0           # this long without trouble before raising it
RECEIVER_SILENCE_SECONDS = 15.0
STATS_INTERVAL = 2.0

FRAME_MAGIC = b'LSC1'
FRAME_HEADER_SIZE = 20


class CastStreamingError(RuntimeError):
    pass


# --- Offer and answer ---

@dataclass
class StreamOffer:
    kind: str                          # 'video' or 'audio'
    index: int
    ssrc: int
    aes_key: bytes
    aes_iv_mask: bytes
    target_delay_ms: int = TARGET_DELAY_MS
    width: int = 0
    height: int = 0
    max_fps: int = 30
    max_bitrate: int = 0
    receiver_ssrc: int = 0

    @property
    def payload_type(self) -> int:
        return VIDEO_PAYLOAD_TYPE if self.kind == 'video' else AUDIO_PAYLOAD_TYPE

    @property
    def timebase(self) -> int:
        return VIDEO_TIMEBASE if self.kind == 'video' else AUDIO_TIMEBASE

    def to_offer(self) -> dict:
        common = {
            'index': self.index,
            'type': f'{self.kind}_source',
            'rtpProfile': 'cast',
            'rtpPayloadType': self.payload_type,
            'ssrc': self.ssrc,
            'targetDelay': self.target_delay_ms,
            'aesKey': self.aes_key.hex(),
            'aesIvMask': self.aes_iv_mask.hex(),
            'receiverRtcpEventLog': False,
            'timeBase': f'1/{self.timebase}',
            'codecParameter': '',
        }
        if self.kind == 'audio':
            return {**common, 'channels': 2, 'codecName': 'opus', 'bitRate': AUDIO_BITRATE,
                    'sampleRate': AUDIO_TIMEBASE}
        return {
            **common,
            'channels': 1,
            'codecName': 'h264',
            'maxFrameRate': str(self.max_fps),
            'maxBitRate': self.max_bitrate,
            'protection': '',
            'profile': '',
            'level': '',
            'errorRecoveryMode': 'castv2',
            'resolutions': [{'width': self.width, 'height': self.height}],
        }

    def to_config(self) -> dict:
        return {
            'kind': self.kind, 'ssrc': self.ssrc, 'receiverSsrc': self.receiver_ssrc,
            'aesKey': self.aes_key.hex(), 'aesIvMask': self.aes_iv_mask.hex(),
            'targetDelayMs': self.target_delay_ms, 'maxBitrate': self.max_bitrate,
        }

    @classmethod
    def from_config(cls, raw: dict, index: int = 0) -> 'StreamOffer':
        return cls(
            kind=str(raw['kind']), index=index, ssrc=int(raw['ssrc']),
            aes_key=bytes.fromhex(raw['aesKey']), aes_iv_mask=bytes.fromhex(raw['aesIvMask']),
            target_delay_ms=int(raw.get('targetDelayMs') or TARGET_DELAY_MS),
            max_bitrate=int(raw.get('maxBitrate') or 0), receiver_ssrc=int(raw['receiverSsrc']),
        )


def new_stream_offers(*, width: int, height: int, fps: int, bitrate: int, audio: bool,
                      target_delay_ms: int = TARGET_DELAY_MS) -> list[StreamOffer]:
    """Audio first, as Chrome offers them. Audio takes its SSRC from the lower range."""
    def offer(kind: str, index: int, low: int, **extra) -> StreamOffer:
        return StreamOffer(kind=kind, index=index, ssrc=low + secrets.randbelow(50000),
                           aes_key=secrets.token_bytes(16), aes_iv_mask=secrets.token_bytes(16),
                           target_delay_ms=target_delay_ms, **extra)
    streams = [offer('audio', 0, 1)] if audio else []
    streams.append(offer('video', len(streams), 50001, width=width, height=height,
                         max_fps=fps, max_bitrate=bitrate))
    return streams


def offer_message(streams: list[StreamOffer], seq_num: int) -> dict:
    return {
        'type': 'OFFER',
        'seqNum': seq_num,
        'offer': {'castMode': 'mirroring', 'supportedStreams': [s.to_offer() for s in streams]},
    }


def apply_answer(message: dict, streams: list[StreamOffer]) -> int:
    """Record the receiver's SSRC on each stream it accepted. Returns its UDP port."""
    if message.get('result') != 'ok':
        detail = (message.get('error') or {}).get('description') or 'refused'
        raise CastStreamingError(f'The TV would not start mirroring ({detail}).')
    answer = message.get('answer') or {}
    indexes = answer.get('sendIndexes') or []
    ssrcs = answer.get('ssrcs') or []
    try:
        port = int(answer['udpPort'])
        accepted = {int(i): int(s) for i, s in zip(indexes, ssrcs, strict=True)}
    except (KeyError, TypeError, ValueError) as err:
        raise CastStreamingError('The TV sent an answer this computer does not understand.') from err
    if not 0 < port < 65536:
        raise CastStreamingError('The TV sent an answer this computer does not understand.')
    for stream in streams:
        stream.receiver_ssrc = accepted.get(stream.index, 0)
    if not any(s.kind == 'video' and s.receiver_ssrc for s in streams):
        raise CastStreamingError('The TV cannot show H.264 video from this computer.')
    return port


# --- Wire formats ---

def crypt_frame(key: bytes, iv_mask: bytes, frame_id: int, data: bytes) -> bytes:
    """AES-128-CTR with a counter made from the frame number. Encrypts and decrypts."""
    nonce = bytearray(16)
    struct.pack_into('>I', nonce, 8, frame_id & 0xFFFFFFFF)
    return crypto.aes128_ctr(key, bytes(a ^ b for a, b in zip(nonce, iv_mask)), data)


def packet_count(size: int) -> int:
    return max(1, -(-size // MAX_PAYLOAD_SIZE))


def rtp_packet(*, payload_type: int, sequence: int, rtp_timestamp: int, ssrc: int, key: bool,
               frame_id: int, packet_id: int, packets: int, referenced_frame_id: int,
               payload: bytes) -> bytes:
    """The marker bit is on a frame's last packet. Every packet says how many there are."""
    last = packet_id == packets - 1
    return struct.pack(
        '>BBHIIBBHHB',
        0x80, (0x80 if last else 0) | payload_type, sequence & 0xFFFF,
        rtp_timestamp & 0xFFFFFFFF, ssrc,
        (0x80 if key else 0) | 0x40,
        frame_id & 0xFF, packet_id, packets - 1, referenced_frame_id & 0xFF,
    ) + payload


def ntp_timestamp(unix_time: float) -> int:
    seconds = int(unix_time)
    return ((seconds + NTP_UNIX_OFFSET) << 32) | int((unix_time - seconds) * (1 << 32))


def sender_report(ssrc: int, ntp: int, rtp_timestamp: int, packets: int, octets: int) -> bytes:
    return struct.pack('>BBHIQIII', 0x80, 200, 6, ssrc, ntp, rtp_timestamp & 0xFFFFFFFF,
                       packets & 0xFFFFFFFF, octets & 0xFFFFFFFF)


def expand_at_most(limit: int, low_byte: int) -> int:
    """The largest frame number up to `limit` that ends in `low_byte`."""
    return limit - ((limit - low_byte) & 0xFF)


def expand_above(floor: int, low_byte: int) -> int:
    """The smallest frame number above `floor` that ends in `low_byte`."""
    return floor + 1 + ((low_byte - floor - 1) & 0xFF)


@dataclass
class Feedback:
    last_report: int = 0               # middle 32 bits of the sender report it answers
    report_delay: float = 0.0          # how long the receiver held that report
    checkpoint: int | None = None      # every frame up to here has arrived
    playout_delay_ms: int = 0
    nacks: list[tuple[int, int]] = field(default_factory=list)
    acks: list[int] = field(default_factory=list)
    picture_lost: bool = False


def parse_rtcp(data: bytes, *, receiver_ssrc: int, sender_ssrc: int, last_frame_id: int) -> Feedback | None:
    """Read one compound RTCP packet from a receiver. None when it is malformed."""
    fb = Feedback()
    pos = 0
    while pos < len(data):
        if len(data) - pos < 4:
            return None
        first, kind, words = struct.unpack_from('>BBH', data, pos)
        if first >> 5 != 0b100:
            return None
        body = data[pos + 4:pos + 4 + words * 4]
        if len(body) < words * 4:
            return None
        pos += 4 + words * 4
        subtype = first & 0x1F

        if kind == 201:                                   # receiver report
            if len(body) < 4:
                return None
            if struct.unpack_from('>I', body)[0] != receiver_ssrc:
                continue
            for at in range(4, 4 + subtype * 24, 24):
                if len(body) < at + 24:
                    return None
                if struct.unpack_from('>I', body, at)[0] == sender_ssrc:
                    fb.last_report, delay = struct.unpack_from('>II', body, at + 16)
                    fb.report_delay = delay / 65536.0
                    break
        elif kind == 206 and subtype == 1:                # picture loss
            if len(body) < 8:
                return None
            if struct.unpack_from('>II', body) == (receiver_ssrc, sender_ssrc):
                fb.picture_lost = True
        elif kind == 206 and subtype == 15:               # Cast feedback
            if not _parse_cast_feedback(body, fb, receiver_ssrc, sender_ssrc, last_frame_id):
                return None
    return fb


def _parse_cast_feedback(body: bytes, fb: Feedback, receiver_ssrc: int, sender_ssrc: int,
                         last_frame_id: int) -> bool:
    if len(body) < 16:
        return False
    if struct.unpack_from('>II', body) != (receiver_ssrc, sender_ssrc):
        return True
    if body[8:12] != b'CAST':
        return False
    checkpoint = expand_at_most(last_frame_id, body[12])
    loss_fields = body[13]
    if fb.checkpoint is not None and fb.checkpoint > checkpoint:
        return True
    fb.checkpoint = checkpoint
    fb.playout_delay_ms = struct.unpack_from('>H', body, 14)[0]
    fb.nacks.clear()
    fb.acks.clear()
    pos = 16
    if len(body) < pos + 4 * loss_fields:
        return False
    for _ in range(loss_fields):
        frame_byte, packet_id, bits = struct.unpack_from('>BHB', body, pos)
        pos += 4
        frame_id = expand_above(checkpoint, frame_byte)
        fb.nacks.append((frame_id, packet_id))
        if packet_id != ALL_PACKETS_LOST:
            while bits:
                packet_id += 1
                if bits & 1:
                    fb.nacks.append((frame_id, packet_id))
                bits >>= 1
    if len(body) < pos + 6 or body[pos:pos + 4] != b'CST2':
        return True
    octets = body[pos + 5]
    pos += 6
    if len(body) < pos + octets:
        return False
    frame_id = checkpoint + 2
    for octet in body[pos:pos + octets]:
        for bit in range(8):
            if octet & (1 << bit):
                fb.acks.append(frame_id + bit)
        frame_id += 8
    return True


# --- One stream ---

class _Frame:
    __slots__ = ('frame_id', 'rtp_timestamp', 'reference_time', 'key', 'referenced_frame_id',
                 'data', 'packets', 'to_send', 'sent_at')

    def __init__(self, frame_id, rtp_timestamp, reference_time, key, referenced_frame_id, data):
        self.frame_id = frame_id
        self.rtp_timestamp = rtp_timestamp
        self.reference_time = reference_time
        self.key = key
        self.referenced_frame_id = referenced_frame_id
        self.data = data
        self.packets = packet_count(len(data))
        self.to_send = set(range(self.packets))
        self.sent_at: list[float | None] = [None] * self.packets


class StreamSender:
    """Sends the frames of one stream and follows what the receiver says of them.

    Times are seconds on the monotonic clock. `unix_offset` is what to add to one
    to get the time of day, which the receiver uses to line audio up with video.
    """

    def __init__(self, offer: StreamOffer, *, unix_offset: float | None = None):
        self.offer = offer
        self.unix_offset = (time.time() - time.monotonic()) if unix_offset is None else unix_offset
        self.target_delay = offer.target_delay_ms / 1000.0
        self.frames: dict[int, _Frame] = {}
        self.checkpoint = -1               # every frame up to here is confirmed or given up
        self.confirmed = -1                # the newest frame the receiver itself has confirmed
        self.last_enqueued = -1
        self.last_key = -1
        self.last_key_time = 0.0
        self.latest_expected = -1          # the newest frame the receiver knows of
        self.picture_lost_at = -2          # below last_key, so nothing is asked before the first frame
        self.round_trip = 0.0
        self.sequence = secrets.randbelow(1 << 16)
        self.packets_sent = 0
        self.octets_sent = 0
        self.packets_resent = 0
        self.packets_lost = 0              # sent again because the receiver said they were missing
        self.report_time: float | None = None
        self.report_rtp = 0
        self.reports: OrderedDict[int, float] = OrderedDict()
        self.next_report = 0.0
        self.last_heard: float | None = None

    @property
    def next_frame_id(self) -> int:
        return self.last_enqueued + 1

    @property
    def has_room(self) -> bool:
        """A receiver tells frames apart by one byte, and takes none numbered
        further than this past the last one it confirmed."""
        return self.next_frame_id - self.confirmed <= MAX_UNACKED_FRAMES

    @property
    def can_cancel(self) -> bool:
        """Giving frames up moves the numbers on without the receiver. Past half
        of what it will take, the frames on their way are how it catches up."""
        return self.next_frame_id - self.confirmed <= MAX_UNACKED_FRAMES // 2

    @property
    def needs_key_frame(self) -> bool:
        return self.last_key <= self.picture_lost_at

    def oldest_reference_time(self) -> float | None:
        return min((f.reference_time for f in self.frames.values()), default=None)

    def enqueue(self, data: bytes, *, key: bool, reference_time: float, rtp_timestamp: int) -> int:
        """Take one encoded frame. A frame that is not a key frame builds on the one before."""
        frame_id = self.next_frame_id
        if not self.has_room:
            raise CastStreamingError('Too many frames are waiting for the receiver.')
        encrypted = crypt_frame(self.offer.aes_key, self.offer.aes_iv_mask, frame_id, data)
        self.frames[frame_id] = _Frame(frame_id, rtp_timestamp, reference_time, key,
                                       frame_id if key or frame_id == 0 else frame_id - 1,
                                       encrypted)
        self.last_enqueued = frame_id
        if key:
            self.last_key = frame_id
            self.last_key_time = reference_time
        self.report_time = reference_time if self.report_time is None else max(reference_time, self.report_time)
        self.report_rtp = rtp_timestamp
        if self.round_trip == 0.0:
            # The receiver cannot time anything until it has had a sender report.
            self.next_report = 0.0
        return frame_id

    def cancel_in_flight(self) -> None:
        """Give up on every frame the receiver has not confirmed."""
        self.frames.clear()
        self.checkpoint = self.last_enqueued
        self.latest_expected = max(self.latest_expected, self.checkpoint)

    def build_packet(self, frame: _Frame, packet_id: int) -> bytes:
        start = packet_id * MAX_PAYLOAD_SIZE
        packet = rtp_packet(
            payload_type=self.offer.payload_type, sequence=self.sequence,
            rtp_timestamp=frame.rtp_timestamp, ssrc=self.offer.ssrc, key=frame.key,
            frame_id=frame.frame_id, packet_id=packet_id, packets=frame.packets,
            referenced_frame_id=frame.referenced_frame_id,
            payload=frame.data[start:start + MAX_PAYLOAD_SIZE],
        )
        self.sequence = (self.sequence + 1) & 0xFFFF
        return packet

    def _kickstart(self) -> tuple[_Frame, float] | None:
        """When every packet has gone out but the receiver has not shown that it
        knows of the newest frame, its last packet goes again after a while."""
        if self.latest_expected >= self.last_enqueued:
            return None
        frame = self.frames.get(self.last_enqueued)
        if frame is None or frame.sent_at[-1] is None:
            return None
        return frame, frame.sent_at[-1] + max(self.target_delay / 20, self.round_trip * 2)

    def next_packet(self, now: float) -> tuple[_Frame, int] | None:
        """The oldest packet waiting to go, or the kickstart packet when it is due."""
        for frame_id in sorted(self.frames):
            frame = self.frames[frame_id]
            if frame.to_send:
                return frame, min(frame.to_send)
        kick = self._kickstart()
        if kick is not None and kick[1] <= now:
            return kick[0], kick[0].packets - 1
        return None

    def packet_sent(self, frame: _Frame, packet_id: int, size: int, now: float) -> None:
        if frame.sent_at[packet_id] is not None:
            self.packets_resent += 1
        frame.to_send.discard(packet_id)
        frame.sent_at[packet_id] = now
        self.packets_sent += 1
        self.octets_sent += max(0, size - RTP_HEADER_SIZE)

    @property
    def has_packets(self) -> bool:
        return any(f.to_send for f in self.frames.values())

    def kickstart_time(self) -> float | None:
        kick = self._kickstart()
        return kick[1] if kick else None

    def take_report(self, now: float) -> bytes | None:
        """The sender report, when one is due. It ties the stream's own clock to
        the time of day at the moment it is sent."""
        if self.report_time is None or now < self.next_report:
            return None
        rtp = self.report_rtp + int(round((now - self.report_time) * self.offer.timebase))
        ntp = ntp_timestamp(now + self.unix_offset)
        self.reports[(ntp >> 16) & 0xFFFFFFFF] = now
        while len(self.reports) > 32:
            self.reports.popitem(last=False)
        self.next_report = now + RTCP_INTERVAL
        return sender_report(self.offer.ssrc, ntp, rtp, self.packets_sent, self.octets_sent)

    def on_feedback(self, fb: Feedback, now: float) -> None:
        self.last_heard = now
        sent = self.reports.get(fb.last_report)
        if sent is not None:
            measured = min(max(now - sent - fb.report_delay, 0.000075), self.target_delay)
            if self.round_trip == 0.0:
                self.round_trip = measured
            elif measured > self.round_trip:
                self.round_trip = (self.round_trip + measured) / 2
            else:
                self.round_trip = (7 * self.round_trip + measured) / 8

        if fb.picture_lost and not (self.checkpoint < self.last_key):
            # A key frame already on its way answers this; otherwise ask for one.
            self.picture_lost_at = max(self.checkpoint, self.last_key)

        if fb.checkpoint is not None and fb.checkpoint <= self.last_enqueued:
            self.confirmed = max(self.confirmed, fb.checkpoint)
            while self.checkpoint < fb.checkpoint:
                self.checkpoint += 1
                self.frames.pop(self.checkpoint, None)
            self.latest_expected = max(self.latest_expected, fb.checkpoint)

        if fb.acks and fb.acks[-1] <= self.last_enqueued:
            for frame_id in fb.acks:
                self.frames.pop(frame_id, None)
            self.latest_expected = max(self.latest_expected, fb.acks[-1])

        # A packet sent within the last round trip may have crossed this report.
        too_recent = now - self.round_trip
        for frame_id, packet_id in fb.nacks:
            frame = self.frames.get(frame_id)
            if frame is None:
                continue
            self.latest_expected = max(self.latest_expected, frame_id)
            wanted = range(frame.packets) if packet_id == ALL_PACKETS_LOST else (packet_id,)
            for pid in wanted:
                if (pid < frame.packets and pid not in frame.to_send
                        and frame.sent_at[pid] is not None and frame.sent_at[pid] <= too_recent):
                    frame.to_send.add(pid)
                    self.packets_lost += 1


# --- One session ---

def audio_capture_command(port: int, *, ffmpeg_bin: str = 'ffmpeg') -> list[str]:
    """What plays on this computer, as one Opus packet every 10 ms to a local port."""
    return [
        ffmpeg_bin, '-hide_banner', '-loglevel', 'error', '-nostdin',
        '-f', 'pulse', '-fragment_size', '1920', '-i', '@DEFAULT_MONITOR@',
        '-ac', '2', '-ar', str(AUDIO_TIMEBASE),
        '-c:a', 'libopus', '-application', 'lowdelay', '-frame_duration', '10',
        '-b:a', str(AUDIO_BITRATE),
        '-f', 'rtp', f'rtp://127.0.0.1:{port}?pkt_size=1400',
    ]


def _die_with_parent() -> None:
    try:
        ctypes.CDLL(None, use_errno=True).prctl(1, signal.SIGTERM)   # PR_SET_PDEATHSIG
    except (OSError, AttributeError):
        pass


class MirroringSession:
    """Reads encoded frames from the capture programs and keeps one receiver fed."""

    def __init__(self, host: str, port: int, streams: list[StreamOffer], *,
                 video_command: list[str], audio: bool = False,
                 emit=None, clock=time.monotonic):
        self.clock = clock
        self.emit = emit or (lambda event: None)
        self.video_command = video_command
        self.senders: dict[int, StreamSender] = {}
        self.video: StreamSender | None = None
        self.audio: StreamSender | None = None
        for offer in streams:
            if not offer.receiver_ssrc:
                continue
            sender = StreamSender(offer)
            self.senders[offer.receiver_ssrc] = sender
            if offer.kind == 'video':
                self.video = sender
            elif audio:
                self.audio = sender
        if self.video is None:
            raise CastStreamingError('The TV did not accept the video stream.')

        self.sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.sock.setsockopt(socket.SOL_SOCKET, socket.SO_SNDBUF, 1 << 20)
        self.sock.connect((host, port))
        self.sock.setblocking(False)
        self.selector = selectors.DefaultSelector()
        self.selector.register(self.sock, selectors.EVENT_READ, self._read_receiver)
        self._wake_r, self._wake_w = socket.socketpair()
        self._wake_r.setblocking(False)
        self.selector.register(self._wake_r, selectors.EVENT_READ, self._read_wake)

        self.video_proc: subprocess.Popen | None = None
        self.audio_proc: subprocess.Popen | None = None
        self.audio_sock: socket.socket | None = None
        self._video_buf = bytearray()
        self._stop = False
        self.error = ''

        self.max_bitrate = max(MIN_BITRATE, self.video.offer.max_bitrate or 4000000)
        self.bitrate = self.max_bitrate
        self._start = 0.0
        self._last_video_rtp = -1
        self._await_key = False
        self._key_asked = 0.0
        self._bitrate_changed = 0.0
        self._trouble = 0.0
        self._audio_frames = 0
        self._audio_base: float | None = None
        self._playing = False
        self._next_burst = 0.0
        self._next_stats = 0.0
        self._stat = self._new_stat()
        self._lost_mark = 0
        self._sent_mark = 0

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

    def _start_capture(self) -> None:
        self.video_proc = subprocess.Popen(
            self.video_command, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
            preexec_fn=_die_with_parent,
        )
        os.set_blocking(self.video_proc.stdout.fileno(), False)
        self.selector.register(self.video_proc.stdout, selectors.EVENT_READ, self._read_video)
        if self.audio is not None:
            self.audio_sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
            self.audio_sock.bind(('127.0.0.1', 0))
            self.audio_sock.setblocking(False)
            self.selector.register(self.audio_sock, selectors.EVENT_READ, self._read_audio)
            try:
                self.audio_proc = subprocess.Popen(
                    audio_capture_command(self.audio_sock.getsockname()[1]),
                    stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                    preexec_fn=_die_with_parent,
                )
            except OSError:
                self.audio_proc = None       # the picture is worth sending without sound

    @staticmethod
    def _end(proc: subprocess.Popen) -> None:
        if proc.stdin is not None:
            try:
                proc.stdin.close()           # the capture program ends with its input
            except OSError:
                pass
        else:
            proc.terminate()
        for ask in (proc.terminate, proc.kill):
            try:
                proc.wait(timeout=1.0)
                break
            except subprocess.TimeoutExpired:
                ask()
        else:
            proc.wait()
        if proc.stdout is not None:
            proc.stdout.close()

    def close(self) -> None:
        for proc in (self.video_proc, self.audio_proc):
            if proc is not None:
                self._end(proc)
        self.video_proc = self.audio_proc = None
        self.selector.close()
        for sock in (self.sock, self.audio_sock, self._wake_r, self._wake_w):
            if sock is not None:
                sock.close()

    # What arrives

    def _read_wake(self) -> None:
        try:
            self._wake_r.recv(64)
        except OSError:
            pass

    def _read_receiver(self) -> None:
        now = self.clock()
        while True:
            try:
                data = self.sock.recv(2048)
            except (BlockingIOError, InterruptedError):
                return
            except OSError:
                return                      # a port that is not open yet answers with an error
            if len(data) < 8:
                continue
            sender = self.senders.get(struct.unpack_from('>I', data, 4)[0])
            if sender is None:
                continue
            fb = parse_rtcp(data, receiver_ssrc=sender.offer.receiver_ssrc,
                            sender_ssrc=sender.offer.ssrc, last_frame_id=sender.last_enqueued)
            if fb is not None:
                sender.on_feedback(fb, now)

    def _command(self, line: str) -> None:
        proc = self.video_proc
        if proc is None or proc.stdin is None:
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

    def _video_frame(self, data: bytes, key: bool, captured: float) -> None:
        video = self.video
        if not video.has_room:
            self._await_key = True          # what comes after a dropped frame builds on it
        if self._await_key and not (key and video.has_room):
            self._stat['dropped'] += 1
            return
        self._await_key = False
        rtp = max(self._last_video_rtp + 1, int(round((captured - self._start) * VIDEO_TIMEBASE)))
        self._last_video_rtp = rtp
        video.enqueue(data, key=key, reference_time=captured, rtp_timestamp=rtp)
        self._stat['frames'] += 1
        self._stat['bytes'] += len(data)

    def _read_audio(self) -> None:
        now = self.clock()
        while True:
            try:
                packet = self.audio_sock.recv(2048)
            except (BlockingIOError, InterruptedError):
                return
            if len(packet) <= 12 or self.audio is None:
                continue
            # Packets come 10 ms apart, so they are counted. If the count and the
            # clock part ways (capture paused), the count follows the clock.
            if self._audio_base is None:
                self._audio_base = max(self._start, now - 0.02)
            expected = self._audio_base + self._audio_frames * AUDIO_FRAME_SECONDS
            if now - 0.02 - expected > 0.08:
                self._audio_frames = int(round((now - 0.02 - self._audio_base) / AUDIO_FRAME_SECONDS))
                expected = self._audio_base + self._audio_frames * AUDIO_FRAME_SECONDS
            if not self.audio.has_room:
                self._audio_frames += 1     # the receiver is not confirming: this one is not sent
                continue
            rtp = int(round((self._audio_base - self._start) * AUDIO_TIMEBASE)) + self._audio_frames * AUDIO_FRAME_TICKS
            self.audio.enqueue(packet[12:], key=True, reference_time=expected, rtp_timestamp=rtp)
            self._audio_frames += 1

    # Keeping up

    def _set_bitrate(self, bitrate: int, now: float) -> None:
        self.bitrate = bitrate
        self._bitrate_changed = now
        self._command(f'B {bitrate}')        # a new bitrate starts with a key frame

    def _start_again(self, now: float, why: str) -> None:
        """The receiver is too far behind to catch up frame by frame: drop what
        it has not confirmed and go on from a key frame, with fewer bits."""
        self.video.cancel_in_flight()
        self._await_key = True
        self._trouble = now
        self._stat['restarts'] += 1
        lower = max(MIN_BITRATE, int(self.bitrate * 0.6))
        # Before the first confirmation the TV is still opening its receiver.
        if self._playing and lower < self.bitrate and now - self._bitrate_changed >= BITRATE_HOLD_SECONDS:
            self._set_bitrate(lower, now)
        else:
            self._command('K')
        self._key_asked = now
        self.emit({'event': 'restart', 'reason': why, 'bitrate': self.bitrate})

    def _watch(self, now: float) -> None:
        video = self.video
        oldest = video.oldest_reference_time()
        if (oldest is not None and now - oldest > STALL_SECONDS and not self._await_key
                and video.can_cancel):
            self._start_again(now, 'the TV fell behind')
        elif ((video.needs_key_frame or self._await_key) and video.has_room
              and now - self._key_asked > 0.5):
            self._key_asked = now
            self._stat['keyRequests'] += 1
            self._command('K')

        # Only what the receiver reported missing counts as loss. The last packet
        # of a frame also goes again while the receiver is slow to mention it.
        sent = video.packets_sent - self._sent_mark
        lost = video.packets_lost - self._lost_mark
        if now >= self._next_stats:
            self._next_stats = now + STATS_INTERVAL
            self._sent_mark, self._lost_mark = video.packets_sent, video.packets_lost
            if sent > 50 and lost > sent * 0.1:
                self._trouble = now
                if now - self._bitrate_changed >= BITRATE_HOLD_SECONDS and self.bitrate > MIN_BITRATE:
                    self._set_bitrate(max(MIN_BITRATE, int(self.bitrate * 0.75)), now)
            elif (self.bitrate < self.max_bitrate and now - self._trouble >= BITRATE_RAISE_SECONDS
                  and now - self._bitrate_changed >= BITRATE_RAISE_SECONDS):
                self._set_bitrate(min(self.max_bitrate, int(self.bitrate * 1.25)), now)
            stat, self._stat = self._stat, self._new_stat()
            self.emit({
                'event': 'stats',
                'fps': round(stat['frames'] / STATS_INTERVAL, 1),
                'kbps': int(stat['bytes'] * 8 / STATS_INTERVAL / 1000),
                'roundTripMs': round(video.round_trip * 1000, 1),
                'lost': lost, 'dropped': stat['dropped'], 'restarts': stat['restarts'],
                'keyRequests': stat['keyRequests'],
                'bitrate': self.bitrate, 'waiting': len(video.frames),
                **({'audioWaiting': len(self.audio.frames)} if self.audio is not None else {}),
            })

        if not self._playing and video.confirmed >= 0:
            self._playing = True
            self.emit({'event': 'playing'})
        heard = video.last_heard
        if heard is None:
            heard = self._start
        if video.last_enqueued >= 0 and now - heard > RECEIVER_SILENCE_SECONDS:
            self._fail('The TV stopped answering.')
        if self.video_proc is not None and self.video_proc.poll() is not None:
            self._fail('Screen capture stopped.')

    def _burst(self, now: float) -> bool:
        """Send what is due, up to one burst. True when more is waiting."""
        room = PACKETS_PER_BURST
        order = [s for s in (self.audio, self.video) if s is not None]
        try:
            for sender in order:
                report = sender.take_report(now)
                if report is not None:
                    self.sock.send(report)
                    room -= 1
            for sender in order:
                while room > 0:
                    chosen = sender.next_packet(now)
                    if chosen is None:
                        break
                    packet = sender.build_packet(*chosen)
                    self.sock.send(packet)
                    sender.packet_sent(*chosen, len(packet), now)
                    room -= 1
        except OSError:
            return True                     # full, or nobody listening yet: try in the next burst
        return room == 0

    def run(self) -> None:
        self._start = self.clock()
        self._next_stats = self._start + STATS_INTERVAL
        try:
            self._start_capture()
            while not self._stop:
                now = self.clock()
                if now >= self._next_burst and self._burst(now):
                    self._next_burst = now + BURST_INTERVAL
                self._watch(now)
                if self._stop:
                    break
                wake = [now + 0.1]
                for sender in self.senders.values():
                    if sender.has_packets:
                        wake.append(self._next_burst)
                    kick = sender.kickstart_time()
                    if kick is not None:
                        wake.append(max(kick, self._next_burst))
                    if sender.report_time is not None:
                        wake.append(sender.next_report)
                for key, _ in self.selector.select(max(0.0, min(wake) - now)):
                    key.data()
        finally:
            self.close()
        if self.error:
            raise CastStreamingError(self.error)


def main() -> int:
    config = json.loads(sys.stdin.readline())

    def emit(event: dict) -> None:
        sys.stdout.write(json.dumps(event, separators=(',', ':')) + '\n')
        sys.stdout.flush()

    streams = [StreamOffer.from_config(raw, i) for i, raw in enumerate(config['streams'])]
    session = MirroringSession(
        config['host'], int(config['port']), streams,
        video_command=list(config['videoCommand']), audio=bool(config.get('audio')), emit=emit,
    )
    session.selector.register(sys.stdin, selectors.EVENT_READ, lambda: session.stop())
    signal.signal(signal.SIGTERM, lambda *_: session.stop())
    signal.signal(signal.SIGINT, lambda *_: session.stop())
    try:
        session.run()
    except CastStreamingError as err:
        emit({'event': 'error', 'message': str(err)})
        return 1
    emit({'event': 'ended'})
    return 0


if __name__ == '__main__':
    sys.exit(main())
