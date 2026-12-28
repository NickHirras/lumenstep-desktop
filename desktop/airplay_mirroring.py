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

Both kinds take what plays on this computer beside the picture, in packets
over UDP. The original kind is sent ALAC that stores the samples uncompressed,
352 to a packet, and reads it through AES-128 under the picture's key. A
television is sent AAC-ELD, 480 samples to a packet, as an iPhone sends it: the
one this was tried on (a Sony BRAVIA) accepts a description of ALAC as readily
and then plays nothing. It opens each packet with a key sent in the stream's
description. AAC-ELD is made by Fraunhofer's FDK AAC library where the
computer has it (AacEld); where it has not, a television gets the picture
alone. Once a second the receiver is told which sample belongs to which moment
of the sender's clock, and it plays each sample a fixed moment after that, so
sound and picture stay together. It asks again for a packet that did not
arrive.

Apple's own receivers take the picture as a television does. Tried on a Mac,
which answers nobody but its owner's devices until its settings say otherwise.
From then on it pairs for one session without a code and asks the person at it
whether to allow the cast instead. One that says it wants a code, or refuses to
go without, shows it once as a television does.

What a receiver announces does not say for certain what it takes, so it is
asked. One that refuses a step on the way is left to the caller, who plays the
screen to it as a video instead (MirroringUnavailable). A television that has
yet to be paired is the caller's to pair (PairingNeeded).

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

import array
from collections import deque
import ctypes
import fcntl
import hashlib
import hmac
import json
import math
import os
import plistlib
import re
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
FEATURE_ALAC = 1 << 19                  # what it takes as sound, where it gives no mask of formats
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
PAIRING_BACK_OFF, PAIRING_MAX_TRIES = 3, 5      # HomeKit's numbers for `not yet` and `not any more`
PAIRING_PATIENCE = 6                    # how many seconds a receiver may put pairing off in all
TV_PAIRING_KIND = '3'                   # X-Apple-HKP: the pairing other makers' receivers take
# How far ahead of its capture a frame is stamped for a television, and how
# long after it was heard a sample is played there, in milliseconds. Over a
# wireless network both are longer, as a sender's are, for what arrives late
# is not played at all.
TV_DELAYS_MS = (75, 85)
TV_DELAYS_WIRELESS_MS = (100, 170)
HEARTBEAT_INTERVAL = 1.0
SETUP_ORDER_REFUSED = (400, 405, 406, 415, 455, 501)
SEALED_CHUNK = 1024

SOUND_RATE = 44100
SOUND_DELAY = 85 * SOUND_RATE // 1000   # each sample is played this many samples after it was heard here,
                                        # where the television's delays above do not say otherwise
SOUND_FRAME = 352                       # samples in a packet of ALAC
SOUND_FRAME_BYTES = SOUND_FRAME * 4     # two channels of sixteen bits
SOUND_PACKET = 0x60
SOUND_SYNC = 0xd4
SOUND_AGAIN = 0xd5                      # the receiver asks for packets it missed
SOUND_AGAIN_ANSWER = 0xd6
SOUND_KEPT = 512                        # packets kept for the receiver to ask for again
SOUND_COPIES = 2                        # how many packets before it follow each one to a television, as `redundantAudio` says
SOUND_SYNC_INTERVAL = 1.0
SOUND_CLOCK_WINDOW = 2.0
SOUND_FIRST_SEQUENCE = 1
SOUND_FIRST_SAMPLE = SOUND_FRAME        # where the count of samples starts, as doubletake starts it
VOLUME_DEFAULT_DB = -20.0               # what a sender sets where the receiver has no volume to report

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
PERMISSION_TIMEOUT = 25.0               # a Mac also asks before a cast, and takes 15 s without an answer for a no
PERMISSION_AFTER = 1.5                  # one that has not answered by then is asking
INFO_TIMEOUT = 3.0
ACCEPT_TIMEOUT = 60.0                   # a Mac asks the person at it whether to allow this computer before it shows a code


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


NOT_THE_PAIRED_TV = ('This is not the TV that was paired with this computer. If you reset the TV, '
                     'choose Forget… for it in Settings → Casting, then cast again.')


class PairingNeeded(AirPlayMirroringError):
    """The television wants its code entered once before it takes a screen, or
    no longer knows the identity it was shown."""


class CodeNotShown(AirPlayMirroringError):
    """A receiver answered a request to show its code with this status instead."""
    def __init__(self, status: int):
        super().__init__(f'The TV would not show a code (it answered {status}).')
        self.status = status


class NotAccepted(AirPlayMirroringError):
    """The person at the receiver did not let this computer cast to it."""


class PasswordNeeded(AirPlayMirroringError):
    """The receiver is protected by a password, and none was given or not the one it has."""


class Refused(AirPlayMirroringError):
    def __init__(self, method: str, code: int, *, error: int = 0, wait: int = 0):
        super().__init__(f'The TV refused to set up mirroring ({method} answered {code}).')
        self.code = code
        self.error = error                      # why it does not pair, as HomeKit numbers it
        self.wait = wait                        # and for how many seconds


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


def alac_frame(pcm: bytes) -> bytes:
    """Stereo samples of sixteen bits, big-endian, as the ALAC packet that
    stores them as they are: a channel pair that gives its size and says it is
    not compressed, the samples, and the mark of the end. The header is 55 bits
    long, so the samples do not sit on byte boundaries."""
    head = (1 << 20 | 0b1001) << 32 | len(pcm) // 4
    bits = ((head << len(pcm) * 8 | int.from_bytes(pcm, 'big')) << 3 | 7) << 6
    return bits.to_bytes(len(pcm) + 8, 'big')


class AacEld:
    """An encoder of AAC-ELD: Fraunhofer's FDK AAC library, where the computer
    has it (Ubuntu's libfdk-aac2 from universe, which the shell package
    recommends). AAC-ELD is the form a sender gives a television a
    screen's sound in, and the television this was tried on plays no other.
    Nothing else encodes it, so the library is looked for when sound is wanted
    and never required: without it such a television gets the picture alone."""

    FRAME = 480                             # samples in a packet
    BITRATE = 256000
    _SETTINGS = (                           # aacenc_lib.h: AACENC_PARAM
        (0x0100, 39),                       # AACENC_AOT: AAC-ELD
        (0x0103, SOUND_RATE),
        (0x0106, 2),                        # AACENC_CHANNELMODE: left and right
        (0x0107, 1),                        # AACENC_CHANNELORDER: as WAV orders them
        (0x0101, BITRATE),
        (0x0300, 0),                        # AACENC_TRANSMUX: each frame on its own, as a packet carries it
        (0x0104, 0),                        # AACENC_SBR_MODE: off
        (0x0105, FRAME),                    # AACENC_GRANULE_LENGTH
    )
    _library: ctypes.CDLL | None | bool = None

    class _Buffers(ctypes.Structure):       # AACENC_BufDesc
        _fields_ = [('count', ctypes.c_int), ('buffers', ctypes.POINTER(ctypes.c_void_p)),
                    ('kinds', ctypes.POINTER(ctypes.c_int)), ('sizes', ctypes.POINTER(ctypes.c_int)),
                    ('element_sizes', ctypes.POINTER(ctypes.c_int))]

    @classmethod
    def library(cls) -> ctypes.CDLL | None:
        if cls._library is None:
            try:
                library = ctypes.CDLL('libfdk-aac.so.2')
                library.aacEncOpen.argtypes = [ctypes.POINTER(ctypes.c_void_p), ctypes.c_uint, ctypes.c_uint]
                library.aacEncoder_SetParam.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_uint]
                library.aacEncInfo.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
                library.aacEncEncode.argtypes = [ctypes.c_void_p] + [ctypes.c_void_p] * 4
                library.aacEncClose.argtypes = [ctypes.POINTER(ctypes.c_void_p)]
                cls._library = library
            except (OSError, AttributeError):
                cls._library = False
        return cls._library or None

    @classmethod
    def available(cls) -> bool:
        """Whether this computer can make AAC-ELD: the library is here and makes frames of the length sent."""
        try:
            cls().close()
        except OSError:
            return False
        return True

    def __init__(self):
        self._lib = self.library()
        if self._lib is None:
            raise OSError('No AAC-ELD encoder is installed.')
        self._handle = ctypes.c_void_p()
        self._ask(self._lib.aacEncOpen(ctypes.byref(self._handle), 0, 2))
        try:
            for setting, value in self._SETTINGS:
                error = self._lib.aacEncoder_SetParam(self._handle, setting, value)
                # Ubuntu's fdk-aac-free omits SBR (already off) and answers 0x23 when asked for it.
                if not (setting == 0x0104 and value == 0 and error == 0x23):
                    self._ask(error)
            self._ask(self._lib.aacEncEncode(self._handle, None, None, None, None))     # takes the settings
            info = (ctypes.c_uint * 128)()                                              # AACENC_InfoStruct, with room
            self._ask(self._lib.aacEncInfo(self._handle, info))
            if info[4] != self.FRAME:
                raise OSError('The AAC-ELD encoder makes frames of another length.')
        except OSError:
            self.close()
            raise
        self.delay = int(info[5])           # samples the encoder holds back: what it gives trails what it was given
        self.config = bytes(info)[28:28 + info[23]]     # what a decoder is told of the stream (tests use it)
        self._out = ctypes.create_string_buffer(2048)
        self._taken = (ctypes.c_int * 16)()             # AACENC_OutArgs, with room

    @staticmethod
    def _ask(error: int) -> None:
        if error:
            raise OSError(f'The AAC-ELD encoder failed ({error:#x}).')

    def encode(self, pcm: bytes) -> bytes:
        """One frame of stereo samples, sixteen bits each in this machine's
        byte order, as the AAC-ELD frame a packet carries. Empty while the
        encoder has nothing to give."""
        samples = ctypes.create_string_buffer(pcm, len(pcm))
        given = (ctypes.c_int * 2)(len(pcm) // 2, 0)                                    # AACENC_InArgs
        one = lambda value: (ctypes.c_int * 1)(value)
        source = self._Buffers(1, (ctypes.c_void_p * 1)(ctypes.addressof(samples)), one(0), one(len(pcm)), one(2))
        target = self._Buffers(1, (ctypes.c_void_p * 1)(ctypes.addressof(self._out)), one(3),
                               one(len(self._out)), one(1))
        self._ask(self._lib.aacEncEncode(self._handle, ctypes.byref(source), ctypes.byref(target), given, self._taken))
        return self._out.raw[:self._taken[0]]

    def close(self) -> None:
        if self._handle:
            self._lib.aacEncClose(ctypes.byref(self._handle))
            self._handle = ctypes.c_void_p()


def sound_header(sequence: int, sample: int, first: bool = False) -> bytes:
    return struct.pack('>BBHII', 0x80, SOUND_PACKET | (0x80 if first else 0), sequence & 0xffff,
                       sample & 0xffffffff, 0)


def sound_sync(sample: float, now: float, delay: int, first: bool, kind: int = 4) -> bytes:
    """Which sample was heard at `now` by the sender's clock, and the one to
    play at that moment, `delay` samples before it."""
    sample = int(sample)
    return struct.pack('>BBHIQI', 0x90 if first else 0x80, SOUND_SYNC, kind, (sample - delay) & 0xffffffff,
                       fixed_time(now + NTP_UNIX_OFFSET), sample & 0xffffffff)


def sound_capture_command(*, ffmpeg_bin: str = 'ffmpeg') -> list[str]:
    """What plays on this computer, as the samples a packet carries, in pieces of one packet's worth."""
    return [
        ffmpeg_bin, '-hide_banner', '-loglevel', 'error', '-nostdin', '-filter_threads', '1',
        '-f', 'pulse', '-sample_rate', str(SOUND_RATE), '-channels', '2',
        '-fragment_size', str(SOUND_FRAME_BYTES), '-i', '@DEFAULT_MONITOR@',
        '-c:a', 'pcm_s16be', '-flush_packets', '1', '-f', 's16be', 'pipe:1',
    ]


def sound_asked_again(packet: bytes) -> tuple[int, int, int] | None:
    """The receiver's request for packets it missed: its number, the first
    sequence number and how many."""
    if len(packet) != 8 or packet[0] != 0x80 or packet[1] != SOUND_AGAIN:
        return None
    request, first, count = struct.unpack_from('>HHH', packet, 2)
    return (request, first, count) if count else None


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


class ChainedSound:
    """The original kind's sound: the whole 16-byte blocks of each packet
    through AES-128, chained from the same start every time, and what is left
    over in the clear."""

    def __init__(self, key: bytes, iv: bytes):
        self.key = key
        self.iv = iv

    def crypt(self, data: bytes, header: bytes) -> bytes:
        whole = len(data) // 16 * 16
        return crypto.aes128_cbc(self.key, self.iv, data[:whole]) + data[whole:]


class SealedSound:
    """A television's sound: each packet sealed with ChaCha20-Poly1305 under
    the stream's own key, its sample count and source signed with it, and the
    packet's number, counted from zero, after the seal."""

    def __init__(self, key: bytes):
        self.key = key
        self.count = 0

    def crypt(self, data: bytes, header: bytes) -> bytes:
        number = struct.pack('<Q', self.count)
        self.count += 1
        return crypto.chacha20_poly1305_encrypt(self.key, bytes(4) + number, data, aad=header[4:12]) + number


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

class Password:
    """A receiver's password: what was typed here, and what is kept from an
    earlier time in its place. A receiver of Apple's has it proved when it is
    paired with, and knows this computer by its identity from then on
    (_pair_with_password). Others ask before they answer anything, as a web site
    does (RFC 2617), and for those a digest of it is kept."""

    def __init__(self, typed: str = '', digest: dict | None = None):
        self.typed = typed
        self.digest = digest
        self.identity: dict | None = None       # what came of pairing with it

    def digests(self, realm: str) -> list[dict]:
        """What to answer a challenge with, one after the other. The first AirPort Express has a form of its own."""
        if not self.typed:
            return [self.digest] if self.digest and self.digest.get('realm') == realm else []
        return [{'user': user, 'realm': realm, 'capitals': capitals,
                 'digest': _md5(f'{user}:{realm}:{self.typed}', capitals)}
                for user, capitals in (('', False), ('iTunes', True))]

    def learned(self) -> dict:
        """What to keep of a password that was typed and turned out to be right."""
        found = {'identity': self.identity, 'digest': self.digest}
        return {what: value for what, value in found.items() if value} if self.typed else {}

    def tell(self, emit) -> None:
        """Said before anything else is, also where the cast fails after all: it was right."""
        if self.learned():
            emit({'event': 'known', **self.learned()})


def _md5(text: str, capitals: bool) -> str:
    digest = hashlib.md5(text.encode(), usedforsecurity=False).hexdigest()
    return digest.upper() if capitals else digest


def _authorization(proof: tuple[dict, str], method: str, path: str) -> str:
    known, nonce = proof
    asked = _md5(f'{method}:{path}', known['capitals'])
    answer = _md5(f'{known["digest"]}:{nonce}:{asked}', known['capitals'])
    return (f'Authorization: Digest username="{known["user"]}", realm="{known["realm"]}", nonce="{nonce}", '
            f'uri="{path}", response="{answer}"')


class Control:
    """RTSP requests to the receiver, one at a time."""

    def __init__(self, host: str, port: int, *, device_id: str, timeout: float = SETUP_TIMEOUT,
                 password: Password | None = None):
        self.sock = socket.create_connection((host, port), timeout=timeout)
        self.local_ip = self.sock.getsockname()[0]
        self.cseq = 0
        self.sealed: Sealed | None = None       # set once a television has been paired with
        self.answered: dict[str, str] = {}      # the headers of the last answer
        self.password = password or Password()
        self._proof: tuple[dict, str] | None = None     # a digest and the nonce to answer it with, once asked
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
        if self._proof:
            lines.append(_authorization(self._proof, method, path))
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

    def _challenge(self) -> tuple[str, str] | None:
        """The realm and the nonce of a receiver that wants its password before it answers."""
        kind, _, asked = self.answered.get('www-authenticate', '').partition(' ')
        found = dict(re.findall(r'(\w+)="([^"\r\n]*)"', asked))
        return (found.get('realm', ''), found['nonce']) if kind.lower() == 'digest' and 'nonce' in found else None

    def request(self, method: str, path: str, body: bytes = b'', content_type: str = '',
                extra: tuple[str, ...] = ()) -> tuple[int, bytes]:
        """Its status and what it carried. PasswordNeeded when the receiver
        wants a password for it and the one there is, if any, is not right."""
        asked = method, path, body, content_type, extra
        answer = self._exchange(*asked)
        challenge = self._challenge() if answer[0] == 401 else None
        if challenge is None:
            return answer
        for digest in self.password.digests(challenge[0]):
            self._proof = digest, challenge[1]
            answer = self._exchange(*asked)
            challenge = self._challenge() if answer[0] == 401 else None
            if challenge is None:
                self.password.digest = digest
                return answer
        self._proof = self.password.digest = None
        raise PasswordNeeded('The TV asks for a password.')

    def _exchange(self, method: str, path: str, body: bytes, content_type: str,
                  extra: tuple[str, ...]) -> tuple[int, bytes]:
        self.send(method, path, body, content_type, extra)
        # Limited in size and in all the time it takes: a code is paired in the shell's own process.
        # The time runs from its first bytes. Before those a person may have to be asked, and the
        # socket's own timeout limits that.
        deadline = None
        buf = b''
        while b'\r\n\r\n' not in buf:
            chunk = self.receive()
            if not chunk:
                raise AirPlayMirroringError('The TV closed the connection.')
            buf += chunk
            deadline = deadline or time.monotonic() + SETUP_TIMEOUT * 2
            if len(buf) > crypto.MAX_HEAD + crypto.MAX_BODY or time.monotonic() > deadline:
                raise AirPlayMirroringError('The TV answered with something unexpected.')
        head, body = buf.split(b'\r\n\r\n', 1)
        lines = head.decode('latin-1').split('\r\n')
        try:
            code = int(lines[0].split()[1])
        except (IndexError, ValueError):
            raise AirPlayMirroringError('The TV answered with something unexpected.') from None
        headers = {}
        for line in lines[1:]:
            name, _, value = line.partition(':')
            headers[name.strip().lower()] = value.strip()
        self.answered = headers
        try:
            length = crypto.body_length(headers)
        except ValueError:
            raise AirPlayMirroringError('The TV answered with something unexpected.') from None
        while len(body) < length:
            chunk = self.receive()
            if not chunk:
                raise AirPlayMirroringError('The TV closed the connection.')
            body += chunk
            if time.monotonic() > deadline:
                raise AirPlayMirroringError('The TV answered with something unexpected.')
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


def answer_requests(sock: socket.socket, sealed: Sealed | None, buf: bytearray, data: bytes) -> list[bytes]:
    """Answer the requests a receiver sent down its own connection, of which
    `data` has just arrived, and return what they carried. `buf` keeps what is
    not complete yet. Raises when what it sends makes no sense."""
    buf += sealed.open(data) if sealed else data
    bodies = []
    while (end := buf.find(b'\r\n\r\n')) >= 0:
        headers = {}
        for line in bytes(buf[:end]).decode('latin-1').split('\r\n')[1:]:
            header, _, value = line.partition(':')
            headers[header.strip().lower()] = value.strip()
        # A length below nothing would leave the request in place and answer it for ever.
        size = end + 4 + crypto.body_length(headers)
        if len(buf) < size:
            break
        bodies.append(bytes(buf[end + 4:size]))
        del buf[:size]
        answer = f'RTSP/1.0 200 OK\r\nCSeq: {headers.get("cseq", "0")}\r\nContent-Length: 0\r\n\r\n'.encode('latin-1')
        sock.sendall(sealed.seal(answer) if sealed else answer)
    if len(buf) > crypto.MAX_HEAD + crypto.MAX_BODY:
        raise ValueError('A request without end')
    return bodies


class SoundClock:
    """Where the sound's samples sit on the sender's clock. Samples arrive in
    pieces, each some time after its last sample was heard and never before,
    so the earliest arrivals say when the first sample was. The estimate moves
    earlier at once and later only by the least that a few seconds of arrivals
    were late, which follows a sound card that runs a little fast or slow and
    steps over samples the capture lost."""

    def __init__(self, first: int = SOUND_FIRST_SAMPLE):
        self.first = first                  # the number of the first sample
        self.start: float | None = None     # when it was heard
        self._late = math.inf
        self._window_ends = 0.0

    def heard(self, samples: int, now: float) -> None:
        """`samples` have arrived so far, the last of them at `now`."""
        seen = now - samples / SOUND_RATE
        if self.start is None:
            self.start = seen
            self._window_ends = now + SOUND_CLOCK_WINDOW
        elif seen < self.start:
            self.start = seen
        self._late = min(self._late, seen - self.start)
        if now >= self._window_ends:
            self.start += self._late
            self._late = math.inf
            self._window_ends = now + SOUND_CLOCK_WINDOW

    def sample_at(self, now: float) -> float:
        return self.first + (now - self.start) * SOUND_RATE


class Sound:
    """The sound stream of a link: packets leave one UDP port for the port the
    receiver named, and the port named to the receiver tells it the time and
    hears which packets it wants again."""

    def __init__(self, data: socket.socket, control: socket.socket, host: str, data_port: int,
                 control_port: int, cipher: ChainedSound | SealedSound, delay: int = SOUND_DELAY, *,
                 encoder: AacEld | None = None, copies: int = 0, sync_kind: int = 4):
        self.data = data
        self.sync_kind = sync_kind
        self.delay = delay                  # samples between hearing and playing
        self.encoder = encoder              # None for ALAC, which stores the samples as they are
        self.frame = encoder.FRAME if encoder else SOUND_FRAME      # samples in a packet
        self.copies = copies                # how many packets before it follow each one
        self.control = control
        self.to_data = (host, data_port)
        self.to_control = (host, control_port)
        self.cipher = cipher
        self.sent = 0
        self.sent_again = 0
        self._kept: dict[int, bytes] = {}

    @property
    def next_sequence(self) -> int:
        return (SOUND_FIRST_SEQUENCE + self.sent) & 0xffff

    def send(self, sample: int, pcm: bytes, first: bool = False) -> None:
        """One packet of samples, big-endian, the first of them numbered
        `sample`. The packets just before it follow it where copies are sent:
        a television is sent each three times over, as a sender sends them."""
        if self.encoder is None:
            frame = alac_frame(pcm)
        else:
            samples = array.array('h', pcm)
            if sys.byteorder == 'little':
                samples.byteswap()
            frame = self.encoder.encode(samples.tobytes())
            if not frame:
                return
        sequence = self.next_sequence
        header = sound_header(sequence, sample, first)
        packet = header + self.cipher.crypt(frame, header)
        self._kept[sequence] = packet
        self._kept.pop((sequence - SOUND_KEPT) & 0xffff, None)
        self.sent += 1
        self._to(self.data, packet, self.to_data)
        for back in range(1, min(self.copies, self.sent - 1) + 1):
            self._to(self.data, self._kept[(sequence - back) & 0xffff], self.to_data)

    def sync(self, clock: SoundClock, now: float, first: bool = False) -> None:
        """Tell the receiver which sample is heard now. An encoder's packets
        trail the samples it was given, so theirs are numbered that much on."""
        lag = self.encoder.delay if self.encoder else 0
        self._to(self.control, sound_sync(clock.sample_at(now) + lag, now, self.delay, first, self.sync_kind),
                 self.to_control)

    def answer(self) -> None:
        """Send again what the receiver says it missed, as it left the first
        time. For a packet no longer kept, the answer names it and carries nothing."""
        while True:
            try:
                packet, address = self.control.recvfrom(2048)
            except OSError:                 # nothing more waiting
                return
            _trace('sound control from', address[0], packet[:8].hex(), len(packet), 'bytes')
            asked = sound_asked_again(packet)
            if asked is None or address[0] != self.to_control[0]:
                continue
            request, first, count = asked
            for sequence in range(first, first + min(count, SOUND_KEPT + 1)):
                kept = self._kept.get(sequence & 0xffff)
                answer = struct.pack('>BBH', 0x80, SOUND_AGAIN_ANSWER, request)
                if kept is None:
                    self._to(self.control, answer + struct.pack('>HH', sequence & 0xffff, 0), address)
                    break
                self._to(self.control, answer + kept, address)
                self.sent_again += 1

    @staticmethod
    def _to(sock: socket.socket, packet: bytes, address: tuple) -> None:
        try:
            sock.sendto(packet, address)
        except OSError:
            pass                            # a packet that cannot leave now is one the receiver asks for again

    def close(self) -> None:
        if self.encoder is not None:
            self.encoder.close()
        for sock in (self.data, self.control):
            try:
                sock.close()
            except OSError:
                pass


class Link:
    """A receiver ready for frames: what open_link() hands to MirroringSession."""

    def __init__(self, control: Control, url: str, data: socket.socket, clock: 'SenderClock',
                 cipher: KeyStream | SealedFrames, events: socket.socket | None, *,
                 events_sealed: Sealed | None = None, lead: float = 0.0, heartbeat: bool = False,
                 sound: Sound | None = None, spare: tuple[socket.socket, ...] = ()):
        self.control = control
        self.url = url
        self.data = data
        self.clock = clock
        self.cipher = cipher
        self.events = events
        self.events_sealed = events_sealed
        self.lead = lead                    # how far ahead of its capture a frame is stamped
        self.heartbeat = heartbeat          # whether the picture's connection is kept awake between frames
        self.sound = sound                  # None where the receiver takes the picture alone
        self.spare = spare                  # then the ports named for a sound stream that carries nothing

    def close(self) -> None:
        self.clock.close()
        if self.sound is not None:
            self.sound.close()
        for sock in (self.data, self.events, *self.spare, self.control.sock):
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
    except PasswordNeeded:
        raise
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
    if is_television(features):
        return 'television'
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
_PAIRING_IN_PASSING = ('X-Apple-HKP: 4',)      # for one session, as Apple's own take it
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
        raise Refused('pairing', 470, error=int.from_bytes(reply[crypto.TLV_ERROR], 'little'),
                      wait=int.from_bytes(reply.get(crypto.TLV_RETRY_DELAY, b''), 'little'))
    return reply


def new_identity() -> dict:
    private, public = crypto.ed25519_keypair()
    return {'client_id': str(uuid.uuid4()), 'client_ltsk': private.hex(), 'client_ltpk': public.hex()}


def _begin_pairing(control: Control, first: list[tuple[int, bytes]]) -> dict:
    """The first step. After a wrong code or password a receiver takes no other
    for a while, a Mac for a second at first, so what is typed next may be right
    and has to wait."""
    patience = PAIRING_PATIENCE
    while True:
        try:
            return _pairing_step(control, '/pair-setup', first, _TV_PAIRING)
        except Refused as err:
            if err.error not in (PAIRING_BACK_OFF, PAIRING_MAX_TRIES):
                raise
            patience -= max(1, err.wait)
            if patience < 0 or err.error == PAIRING_MAX_TRIES:
                raise AirPlayMirroringError('Too many wrong tries. Wait a few minutes, then try again.') from None
            time.sleep(max(1, err.wait))


def _pair_setup(control: Control, code: str | None) -> dict:
    """Show the television an identity. With its code, the television proves
    it is the one showing the code and its key is kept beside ours. Without
    one, for a television that asks for none, nothing is proved either way:
    the password is the empty one and the identity lasts the session."""
    identity = new_identity()
    first = [(crypto.TLV_METHOD, b'\x00'), (crypto.TLV_STATE, b'\x01')]
    if code is None:
        first.append((crypto.TLV_FLAGS, struct.pack('<I', crypto.HAP_FLAG_TRANSIENT)))
    reply = _begin_pairing(control, first)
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
    """A receiver showing its code, until the code is typed here. What comes of
    it is the identity open_link() takes, in the form the casting service keeps
    for a receiver. stop() ends it from any thread, also while it waits."""

    def __init__(self, host: str, port: int, *, name: str = 'the TV', on_save_pairing=None):
        self.address = host, port
        self.name = name
        self.on_save_pairing = on_save_pairing
        self.control: Control | None = None
        self._stopped = False

    def begin_pin_pairing(self) -> None:
        """Returns once the code is on the receiver's screen. A Mac first asks the
        person at it whether to allow this computer, and answers when they have."""
        refused = f'This computer was not accepted on {self.name}. Try again, and accept it there.'
        asked_at = time.monotonic()
        try:
            self.control = Control(*self.address, device_id='02:00:00:00:00:00')
            if self._stopped:
                raise AirPlayMirroringError('Pairing was canceled.')
            self.control.headers = [f'User-Agent: {TV_USER_AGENT}']
            self.control.sock.settimeout(ACCEPT_TIMEOUT)
            code, _ = self.control.request('POST', '/pair-pin-start', extra=_TV_PAIRING)
            self.control.sock.settimeout(SETUP_TIMEOUT)
        except (OSError, AirPlayMirroringError) as err:
            self.stop()
            if self.control is not None and isinstance(err, TimeoutError):
                raise NotAccepted(refused) from None
            raise AirPlayMirroringError(f'There was no answer from {self.name}. Try again.') from None
        if code not in (200, 453):              # 453: it will show the code in a moment
            self.stop()
            if time.monotonic() - asked_at > PERMISSION_AFTER:
                raise NotAccepted(refused)      # as long as a person takes to say no
            raise CodeNotShown(code)

    def complete_pin_pairing(self, code: str) -> dict:
        code = (code or '').strip()
        if not (code.isascii() and code.isdigit() and 4 <= len(code) <= 8):
            raise ValueError(f'Enter the code shown on {self.name}.')
        try:
            identity = _pair_setup(self.control, code)
        except Refused:
            raise ValueError(f'That is not the code on {self.name}.') from None
        except OSError:
            raise AirPlayMirroringError(f'There was no answer from {self.name}. Try again.') from None
        finally:
            self.stop()
        if self.on_save_pairing:
            self.on_save_pairing(identity)
        return identity

    def stop(self) -> None:
        self._stopped = True
        if self.control is not None:
            hang_up(self.control.sock)


def hang_up(sock: socket.socket) -> None:
    """Close a connection that another thread may be waiting on. Closing alone does not wake it."""
    for end in (lambda: sock.shutdown(socket.SHUT_RDWR), sock.close):
        try:
            end()
        except OSError:
            pass


def is_television(features: int) -> bool:
    """Whether a receiver announcing these features is one mirrored to with an
    identity from CodePairing: a television, or one of Apple's own. A Mac takes
    the picture as a television does, with no FairPlay message."""
    return bool(features & FEATURE_SCREEN and features & FEATURE_HOMEKIT_PAIRING)


def shows_pictures(features: int) -> bool:
    """Whether a receiver takes videos or a screen, and is no speaker."""
    return bool(features & (1 << 0 | FEATURE_SCREEN | 1 << 49))


def is_apples(features: int) -> bool:
    """Whether a receiver that pairs as a HomeKit accessory is one of Apple's own."""
    return bool(features & FEATURE_HOMEKIT_PAIRING) and not features & FEATURE_TELEVISION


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
            raise AirPlayMirroringError(NOT_THE_PAIRED_TV)
    ours = crypto.tlv8_encode([
        (crypto.TLV_IDENTIFIER, name),
        (crypto.TLV_SIGNATURE, crypto.ed25519_sign(private, x_public + name + their_x)),
    ])
    _pairing_step(control, '/pair-verify', [
        (crypto.TLV_STATE, b'\x03'),
        (crypto.TLV_ENCRYPTED_DATA, crypto.chacha20_poly1305_encrypt(key, b'\x00\x00\x00\x00PV-Msg03', ours)),
    ], _TV_VERIFY)
    return secret


def sender_id() -> str:
    """The address this computer goes by, the same one each time: a Mac that
    just accepted a cast does not ask again for the next few minutes."""
    try:
        with open('/etc/machine-id', 'rb') as file:
            raw = hmac.digest(file.read().strip(), f'org.lumenstep.casting {os.getuid()}'.encode(), 'sha256')
    except OSError:
        raw = secrets.token_bytes(6)
    return ':'.join(f'{b:02X}' for b in bytes([raw[0] & 0xFE | 0x02]) + raw[1:6])


def start_session(control: Control, url: str, session: dict, info: dict, waiting=None) -> dict:
    """The first SETUP. One of Apple's own may ask the person at it whether to
    allow this cast and answers when they have. `waiting` is called when it does."""
    if int(info.get('features') or 0) & FEATURE_TELEVISION:
        return control.plist('SETUP', url, session)
    asking = threading.Event()

    def ask() -> None:
        asking.set()
        if waiting is not None:
            waiting()
    timer = threading.Timer(PERMISSION_AFTER, ask)
    timer.daemon = True
    control.sock.settimeout(PERMISSION_TIMEOUT)
    timer.start()
    try:
        reply = control.plist('SETUP', url, session)
    except TimeoutError:
        raise NotAccepted('This computer was not accepted on the TV.') from None
    except Refused as err:
        if asking.is_set() and err.code in (400, 403):
            raise NotAccepted('This computer was not accepted on the TV.') from None
        raise
    finally:
        timer.cancel()
        control.sock.settimeout(SETUP_TIMEOUT)
    return reply


def wants_password(info: dict) -> bool:
    return bool(int(info.get('statusFlags') or 0) & STATUS_PASSWORD_REQUIRED)


def pair_with_password(control: Control, identity: dict | None) -> bytes:
    """The session's secret, from a receiver that is paired with by its
    password as others are by a code. One that no longer takes the identity
    kept for it may have a new password, so that is asked for."""
    password = control.password
    if not password.typed:
        try:
            if identity:
                return verify_identity(control, identity)
        except Refused:
            pass
        raise PasswordNeeded('The TV asks for a password.')
    try:
        password.identity = _pair_setup(control, password.typed)
    except Refused:
        raise PasswordNeeded('The TV has another password.') from None
    return verify_identity(control, password.identity)


def pair_television(control: Control, info: dict, identity: dict | None) -> bytes:
    """The session's secret, from the identity kept for this receiver or, for
    one that asks for no code, from a pairing that lasts the session."""
    if wants_password(info):
        return pair_with_password(control, identity)
    television = bool(int(info.get('features') or 0) & FEATURE_TELEVISION)
    asks = bool(int(info.get('statusFlags') or 0) & (STATUS_PIN_REQUIRED | STATUS_PAIR_ONCE))
    if identity:
        try:
            return verify_identity(control, identity)
        except Refused:
            raise PairingNeeded('The TV no longer knows this computer.') from None
    if asks:
        raise PairingNeeded('The TV shows a code the first time.')
    if not television:
        try:
            return _pair_in_passing(control)
        except Refused:
            raise PairingNeeded('The TV shows a code the first time.') from None
    try:
        return verify_identity(control, _pair_setup(control, None))
    except Refused as err:
        raise MirroringUnavailable(str(err)) from None


def _pair_in_passing(control: Control) -> bytes:
    """Pair with one of Apple's own for this session alone, with the password
    they all have for that. Who may cast is asked at the receiver, not here."""
    reply = _pairing_step(control, '/pair-setup', [
        (crypto.TLV_METHOD, b'\x00'), (crypto.TLV_STATE, b'\x01'),
        (crypto.TLV_FLAGS, bytes([crypto.HAP_FLAG_TRANSIENT])),     # one byte: some take a longer flag for none
    ], _PAIRING_IN_PASSING)
    srp = crypto.HAPSRPClient('Pair-Setup', '3939')
    try:
        proof = srp.process_challenge(reply[crypto.TLV_SALT], reply[crypto.TLV_PUBLIC_KEY])
    except (KeyError, ValueError):
        raise AirPlayMirroringError('The TV answered with something unexpected.') from None
    reply = _pairing_step(control, '/pair-setup', [
        (crypto.TLV_STATE, b'\x03'), (crypto.TLV_PUBLIC_KEY, srp.public_key), (crypto.TLV_PROOF, proof),
    ], _PAIRING_IN_PASSING)
    if not srp.verify_server(reply.get(crypto.TLV_PROOF, b'')):
        raise AirPlayMirroringError('The TV answered with something unexpected.')
    return srp.session_key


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


TV_REFUSED = 'The TV refused to start mirroring. Restart it, then try again.'


def _port(value: object, refused: str = TV_REFUSED) -> int:
    """A port the receiver named, or 0 where it named none."""
    try:
        port = int(value or 0)
    except (TypeError, ValueError, OverflowError):
        port = -1
    if not 0 <= port <= 65535:
        raise AirPlayMirroringError(refused)
    return port


def _picture_port(reply: dict) -> int:
    for stream in reply.get('streams') or ():
        if isinstance(stream, dict) and int(stream.get('type') or 0) == 110:
            return _port(stream.get('dataPort'))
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
        self.sound: tuple[socket.socket, ...] = ()

    def sound_ports(self) -> tuple[socket.socket, socket.socket]:
        """Two UDP ports for the sound: the one named to the receiver and, as
        senders have it, the next one up for the packets themselves."""
        family, local_ip = self.clock.sock.family, self.control.local_ip
        for attempt in range(20):
            control = socket.socket(family, socket.SOCK_DGRAM)
            data = socket.socket(family, socket.SOCK_DGRAM)
            try:
                control.bind((local_ip, 0))
                port = control.getsockname()[1]
                data.bind((local_ip, port + 1 if attempt < 19 and port < 65535 else 0))
            except OSError:
                control.close()
                data.close()
                continue
            for sock in (control, data):
                sock.setblocking(False)
            self.sound = (control, data)
            return control, data
        raise AirPlayMirroringError('No port is free for the sound.')

    def close(self) -> None:
        self.clock.close()
        for sock in (self.data, self.events, *self.sound, self.control.sock):
            if sock is not None:
                sock.close()


def _open_original(host: str, opening: _Opening, info: dict, device_id: str, name: str,
                   want_sound: bool) -> Link:
    control = opening.control
    secret = pair(control, required=bool(int(info.get('features') or 0) & FEATURE_LEGACY_PAIRING))
    send_key(control)
    key = FAIRPLAY_KEY if secret is None else _digest(FAIRPLAY_KEY, secret)
    iv = secrets.token_bytes(16)            # where the sound's cipher starts each packet

    url = f'rtsp://{control.local_ip}/{secrets.randbits(32)}'
    try:
        reply = control.plist('SETUP', url, {
            'deviceID': device_id, 'macAddress': device_id, 'model': SENDER_MODEL, 'name': name,
            'sessionUUID': _session_uuid(),
            'sourceVersion': SOURCE_VERSION, 'isScreenMirroringSession': True,
            'timingProtocol': 'NTP', 'timingPort': opening.clock.port,
            'et': 32, 'ekey': FAIRPLAY_WRAPPED_KEY, 'eiv': iv,
        })
    except Refused as err:
        raise MirroringUnavailable(str(err)) from None
    event_port = _port(reply.get('eventPort'))
    if event_port:
        opening.events = socket.create_connection((host, event_port), timeout=SETUP_TIMEOUT)
    stream_id = secrets.randbits(63)
    reply = control.plist('SETUP', url, {'streams': [{
        'type': 110, 'streamConnectionID': stream_id, 'latencyMs': PLAYOUT_DELAY_MS,
        'timestampInfo': _TIMESTAMPS,
    }]})
    if not _picture_port(reply):
        raise AirPlayMirroringError('The TV did not open a connection for the picture.')
    sound = None
    if want_sound and _takes_alac(info):
        sound_control, sound_data = opening.sound_ports()
        try:
            sound_to = _sound_ports(control.plist('SETUP', url, {'streams': [
                _sound_stream(secrets.randbits(63), sound_control.getsockname()[1])]}))
        except Refused:
            sound_to = (0, 0)               # the picture is worth sending without sound
        if all(sound_to):
            sound = Sound(sound_data, sound_control, host, *sound_to, ChainedSound(key, iv))
    code, _ = control.request('RECORD', url)
    if code != 200:
        raise AirPlayMirroringError('The TV refused to start mirroring. Restart it, then try again.')
    opening.data = _connect_picture(host, reply)
    return Link(control, url, opening.data, opening.clock, stream_cipher(key, stream_id), opening.events,
                sound=sound, spare=() if sound else opening.sound)


def _sound_forms(info: dict) -> int | None:
    """What the receiver takes as a screen's sound: a mask of ALAC and AAC-ELD,
    from its mask of formats or else its features. None where what it says
    cannot be read, and nothing where it says nothing."""
    formats = info.get('supportedFormats')
    try:
        if isinstance(formats, dict) and formats:
            return int(formats.get('screenStream') or 0) & (SOUND_ALAC | SOUND_AAC_ELD)
        features = int(info.get('features') or 0)
    except (TypeError, ValueError):
        return None
    return (SOUND_ALAC if features & FEATURE_ALAC else 0) | (SOUND_AAC_ELD if features & FEATURE_AAC_ELD else 0)


def _takes_alac(info: dict) -> bool:
    """Whether the receiver takes a screen's sound as ALAC. One that says nothing takes it."""
    forms = _sound_forms(info)
    return forms is not None and (not forms or bool(forms & SOUND_ALAC))


def _television_sound(info: dict) -> tuple[bool, bool]:
    """How a television's sound stream is described, as ALAC or else AAC-ELD,
    and whether sound can be sent on it. AAC-ELD wherever it takes that: it is
    what senders give televisions, and one that announced both played only
    that. It needs the encoder this computer may not have (AacEld)."""
    eld = bool((_sound_forms(info) or 0) & SOUND_AAC_ELD)
    alac = _takes_alac(info) and not eld
    return alac, alac or (eld and AacEld.available())


def _sound_stream(stream_id: int, port: int, key: bytes = b'', *, alac: bool = True,
                  connections: bool = False, delay: int = SOUND_DELAY) -> dict:
    """The sound stream a mirrored screen has, as ALAC or else AAC-ELD, with
    the key a television opens it with. A television readies its session
    around both streams, so it is described one even when nothing can be sent
    on it."""
    stream = {
        'type': 96, 'streamConnectionID': stream_id, 'sr': SOUND_RATE,
        'ct': 2 if alac else 8, 'spf': SOUND_FRAME if alac else AacEld.FRAME,
        'audioFormat': SOUND_ALAC if alac else SOUND_AAC_ELD,
        'audioMode': 'default', 'usingScreen': True, 'redundantAudio': 2,
        'latencyMin': 0, 'latencyMax': delay,
    }
    if key:
        stream['shk'] = key
    if connections:
        stream.update({'isMedia': False, 'supportsDynamicStreamID': True, 'streamConnections': {
            'streamConnectionTypeRTP': {'streamConnectionKeyUseStreamEncryptionKey': True},
            'streamConnectionTypeRTCP': {'streamConnectionKeyPort': port},
        }})
    else:
        stream['controlPort'] = port
    return stream


def _over_wireless(local_ip: str) -> bool:
    """Whether the receiver is reached over a wireless network: whether the
    address it is reached from belongs to a wireless interface."""
    address, _, scope = local_ip.partition('%')
    try:
        packed = socket.inet_pton(socket.AF_INET6 if ':' in address else socket.AF_INET, address)
        names = [name for _, name in socket.if_nameindex()]
    except OSError:
        return False
    for name in names:
        if not any(os.path.exists(f'/sys/class/net/{name}/{mark}') for mark in ('wireless', 'phy80211')):
            continue
        if scope == name:
            return True
        try:
            if len(packed) == 4:
                with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as probe:
                    request = struct.pack('256s', name.encode())
                    found = fcntl.ioctl(probe, 0x8915, request)[20:24] == packed        # SIOCGIFADDR
            else:
                with open('/proc/net/if_inet6') as table:
                    found = any(line.split()[::5] == [packed.hex(), name] for line in table)
        except OSError:
            continue
        if found:
            return True
    return False


def _sound_ports(reply: dict, refused: str = TV_REFUSED) -> tuple[int, int]:
    """Where the receiver takes the sound's packets and where it is told the
    time, in either shape of its answer."""
    for stream in reply.get('streams') or ():
        if not isinstance(stream, dict) or int(stream.get('type') or 0) != 96:
            continue
        connections = stream.get('streamConnections')
        ports = []
        for plain, kind in (('dataPort', 'streamConnectionTypeRTP'), ('controlPort', 'streamConnectionTypeRTCP')):
            named = connections.get(kind) if isinstance(connections, dict) else None
            ports.append(_port((named.get('streamConnectionKeyPort') if isinstance(named, dict) else 0)
                               or stream.get(plain), refused))
        return ports[0], ports[1]
    return 0, 0


def _volume(body: bytes) -> float:
    """The receiver's volume in decibels, from its answer. NaN where it gives none."""
    for line in body.decode('latin-1').splitlines():
        name, _, value = line.partition(':')
        if name.strip().lower() == 'volume':
            try:
                return float(value)
            except ValueError:
                break
    return math.nan


def _ready_volume(control: Control, url: str) -> None:
    """A television keeps its own volume, and its remote changes it. Only one
    that reports none is set to the level a sender starts at, as an iPhone does."""
    try:
        code, body = control.request('GET_PARAMETER', url, b'volume\r\n', 'text/parameters')
        _trace('volume', _volume(body) if code == 200 else code)
        if code != 200 or not math.isfinite(_volume(body)):
            control.request('SET_PARAMETER', url, f'volume: {VOLUME_DEFAULT_DB:.6f}\r\n'.encode(),
                            'text/parameters')
    except TimeoutError:
        pass                                # one that does not answer is left as it is


def _open_television(host: str, port: int, opening: _Opening, info: dict, device_id: str, name: str,
                     identity: dict | None, want_sound: bool, waiting=None) -> Link:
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
    picture_delay, sound_delay = TV_DELAYS_WIRELESS_MS if _over_wireless(control.local_ip) else TV_DELAYS_MS
    sound_delay = sound_delay * SOUND_RATE // 1000

    def heard(reply: dict) -> None:
        """What any answer to SETUP may carry: where to ask for the time and
        the connection the television sends its own requests down."""
        nonlocal record, asked
        if reply.get('skipRecord') is True:
            record = False
        their_clock = _port(reply.get('timingPort'))
        if their_clock and not asked:
            asked = True
            opening.clock.ask(host, their_clock)
        event_port = _port(reply.get('eventPort'))
        if event_port and opening.events is None:
            opening.events = socket.create_connection((host, event_port), timeout=SETUP_TIMEOUT)

    def start(early: bool = False) -> None:
        """RECORD, once. A television listens for sound only on a stream set
        up in a session already started, so with sound the session is started
        before its streams. One that wants its streams first says so and is
        asked again after them."""
        nonlocal record
        if not record:
            return
        code, _ = control.request('RECORD', url, extra=(
            f'Session: {session_uuid}', 'Range: npt=0-', 'RTP-Info: seq=0;rtptime=0'))
        if code == 455 and early:
            return
        if code != 200:
            raise AirPlayMirroringError('The TV refused to start mirroring. Restart it, then try again.')
        record = False

    try:
        # The session first, then its streams. A television of an older design
        # refuses that and takes the session with its first stream.
        try:
            heard(start_session(control, url, {**session, 'updateSessionRequest': False,
                                               'combinedGetInfoWithControlSetup': True}, info, waiting))
            session = {}
        except Refused as err:
            if err.code not in SETUP_ORDER_REFUSED:
                raise
        alac, sendable = _television_sound(info)
        sendable = sendable and want_sound
        if not session and sendable:
            start(early=True)
        sound_control, sound_data = opening.sound_ports()
        sound_port = sound_control.getsockname()[1]
        sound_key = secrets.token_bytes(32)
        connections = bool(int(info.get('features') or 0) & FEATURE_STREAM_CONNECTIONS)
        # The features say which shape the description takes and which form
        # of sound. Where the television says otherwise, the other shape is
        # tried, and then the other form, on which nothing is sent.
        tries = [(form, shape) for form in (alac, not alac) for shape in (connections, not connections)]
        for form, shape in tries:
            try:
                reply = control.plist('SETUP', url, {**session, 'streams': [
                    _sound_stream(sound_id, sound_port, sound_key, alac=form, connections=shape, delay=sound_delay)]})
                break
            except Refused as err:
                if err.code not in SETUP_ORDER_REFUSED or (form, shape) == tries[-1]:
                    raise
        heard(reply)
        sound_to = _sound_ports(reply) if sendable and form == alac else (0, 0)
        # The stream's own key and counter are sent as doubletake sends them,
        # halves of the control connection's keys. A television seals the
        # picture under the session's secret and uses neither.
        reply = control.plist('SETUP', f'rtsp://{authority}/{picture_id}', {'streams': [{
            'type': 110, 'streamConnectionID': picture_id, 'latencyMs': picture_delay,
            'shk': control.sealed.write_key[:16], 'shiv': control.sealed.read_key[:16],
            'timestampInfo': _TIMESTAMPS,
        }]})
        heard(reply)
    except Refused as err:
        raise MirroringUnavailable(str(err)) from None
    opening.data = _connect_picture(host, reply)
    start()
    sound = None
    if all(sound_to):
        _ready_volume(control, url)
        sound = Sound(sound_data, sound_control, host, *sound_to, SealedSound(sound_key), sound_delay,
                      encoder=None if alac else AacEld(), copies=SOUND_COPIES)
    return Link(control, url, opening.data, opening.clock, picture_cipher(secret, picture_id), opening.events,
                events_sealed=Sealed.events(secret), lead=picture_delay / 1000, heartbeat=True,
                sound=sound, spare=() if sound else opening.sound)


def open_link(host: str, port: int, *, name: str = 'LumenStep', identity: dict | None = None,
              sound: bool = False, waiting=None, password: Password | None = None) -> Link:
    """Pair, agree on the picture's key and open the connection frames go down.
    With `sound`, the link carries what plays on this computer too, where the
    receiver takes it (Link.sound). `waiting` is called when the receiver asks
    the person at it whether to allow this."""
    device_id = sender_id()
    opening = _Opening(Control(host, port, device_id=device_id, password=password))
    try:
        info = read_info(opening.control)
        if check_receiver(info) == 'television':
            return _open_television(host, port, opening, info, device_id, name, identity, sound, waiting)
        return _open_original(host, opening, info, device_id, name, sound)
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
                 bitrate: int = 4000000, sound_command: list[str] | None = None, emit=None,
                 clock=time.monotonic):
        self.link = link
        self.clock = clock
        self.emit = emit or (lambda event: None)
        self.video_command = video_command
        self.sound_command = sound_command if link.sound is not None else None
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
        self.sound_proc: subprocess.Popen | None = None
        self.sound_clock = SoundClock()
        self._sound_buf = bytearray()
        self._sound_heard = 0               # samples read from the capture
        self._sound_framed = 0              # and how many of them have been cut into packets
        self._next_sound_sync = math.inf    # from the first packet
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
        return {'frames': 0, 'bytes': 0, 'dropped': 0, 'restarts': 0, 'keyRequests': 0, 'sound': 0}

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
        self._end_sound()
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
        try:
            answer_requests(link.events, link.events_sealed, self._events_buf, data)
        except (AirPlayMirroringError, ValueError, OSError):
            self.selector.unregister(link.events)   # the picture does not depend on it

    def _start_sound(self) -> None:
        try:
            self.sound_proc = subprocess.Popen(self.sound_command, stdin=subprocess.DEVNULL,
                                               stdout=subprocess.PIPE, preexec_fn=_die_with_parent)
        except OSError:
            return                          # the picture is worth sending without sound
        os.set_blocking(self.sound_proc.stdout.fileno(), False)
        self.selector.register(self.sound_proc.stdout, selectors.EVENT_READ, self._read_sound)
        self.selector.register(self.link.sound.control, selectors.EVENT_READ, self.link.sound.answer)

    def _end_sound(self) -> None:
        proc, self.sound_proc = self.sound_proc, None
        if proc is None:
            return
        self._next_sound_sync = math.inf
        for sock in (proc.stdout, self.link.sound.control):
            try:
                self.selector.unregister(sock)
            except (KeyError, ValueError):
                pass
        proc.kill()                         # it has nothing to finish, and asked nicely takes half a second
        proc.wait()
        proc.stdout.close()

    def _read_sound(self) -> None:
        try:
            chunk = self.sound_proc.stdout.read(1 << 16)
        except (BlockingIOError, InterruptedError):
            return
        if not chunk:
            if chunk is not None:
                self._end_sound()           # the picture goes on without it
                self.emit({'event': 'sound', 'travels': False})
            return
        now = self.clock()
        buf = self._sound_buf
        buf += chunk
        self._sound_heard += len(chunk)
        self.sound_clock.heard(self._sound_heard // 4, now)
        sound = self.link.sound
        size = sound.frame * 4              # two channels of sixteen bits
        while len(buf) >= size:
            sample = SOUND_FIRST_SAMPLE + self._sound_framed
            self._sound_framed += sound.frame
            # Sound starts with the picture: a television plays nothing before it has a frame to show.
            if self._playing:
                if not sound.sent:
                    sound.sync(self.sound_clock, now, first=True)
                    self._next_sound_sync = now + SOUND_SYNC_INTERVAL
                sound.send(sample, bytes(buf[:size]))
                self._stat['sound'] += 1
            del buf[:size]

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
                    self.emit({'event': 'playing', 'sound': self.sound_proc is not None})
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
        if now >= self._next_sound_sync:
            self._next_sound_sync = now + SOUND_SYNC_INTERVAL
            self.link.sound.sync(self.sound_clock, now)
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
                **({'soundPackets': stat['sound']} if self.sound_proc is not None else {}),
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
            if self.sound_command:
                self._start_sound()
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

    identity, digest = config.get('identity'), config.get('digest')
    password = Password(str(config.get('password') or ''), digest if isinstance(digest, dict) else None)
    try:
        link = open_link(config['host'], int(config['port']), name=str(config.get('name') or 'LumenStep'),
                         identity=identity if isinstance(identity, dict) else None,
                         sound=bool(config.get('soundCommand')),
                         waiting=lambda: emit({'event': 'waiting', 'seconds': PERMISSION_TIMEOUT}),
                         password=password)
    except (AirPlayMirroringError, OSError) as err:
        password.tell(emit)
        reasons = {PasswordNeeded: ('password', 5), MirroringUnavailable: ('unavailable', 2),
                   PairingNeeded: ('pairing', 3), NotAccepted: ('declined', 4)}
        code, status = reasons.get(type(err), ('', 1))
        message = str(err) if isinstance(err, AirPlayMirroringError) else 'The TV did not answer.'
        emit({'event': 'error', **({'code': code} if code else {}), 'message': message})
        return status
    password.tell(emit)
    session = MirroringSession(
        link, video_command=list(config['videoCommand']),
        width=int(config['width']), height=int(config['height']),
        bitrate=int(config.get('bitrate') or 4000000),
        sound_command=list(config.get('soundCommand') or ()) or None, emit=emit,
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
