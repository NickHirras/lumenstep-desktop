# SPDX-License-Identifier: GPL-2.0-or-later
"""AirPlay sound: what this computer plays, or a file, on a speaker.

Speakers come in two kinds, and many are both.

An AirPlay 2 speaker pairs as a HomeKit accessory does, nearly always for one
session and without a code, and is then set up as the sound of a mirrored
screen is (airplay_mirroring.py), with a session of its own in place of the
screen's. The sound is ALAC that stores the samples uncompressed, 352 to a
packet, each packet sealed.

The classic kind is what AirPort Express, older receivers and speakers and
Shairport Sync take: the sound is described in text (ANNOUNCE), its ports are
agreed on in a header (SETUP), and the packets travel in the clear or, where
the speaker asks for it, through AES-128 under a key wrapped for Apple's
published RSA key.

An AirPlay 2 speaker may keep time by PTP alone. PTP lives on ports that only
the system may open, so such a speaker is asked as a classic one instead,
which they nearly all still are. One that takes neither is left to the caller
(SoundUnavailable).

Every speaker plays a sample two seconds after it was heard here, as it does
for other senders: older ones hold that much before they play at all, and it is
what gives a lost packet time to be sent again.

There is no specification. The classic kind follows Shairport Sync
(github.com/mikebrady/shairport-sync), and what speakers have been seen to want
follows OwnTone (github.com/owntone/owntone-server) and pyatv
(github.com/postlund/pyatv). `desktop/airplay-test` plays to the real Shairport
Sync, built as each kind.

Run as a program, this is one session. The casting service starts it with one
line of JSON on standard input and tells it what to do by further lines: pause,
play, seek, volume. The end of standard input ends the session. Events leave as
JSON lines on standard output.
"""
from __future__ import annotations

import base64
from collections import deque
import json
import math
import os
import secrets
import selectors
import signal
import socket
import subprocess
import sys
import time
import uuid

import airplay_mirroring as am
import casting_crypto as crypto
from cast_streaming import _die_with_parent

RATE = am.SOUND_RATE
FRAME = am.SOUND_FRAME
FRAME_BYTES = am.SOUND_FRAME_BYTES
# A speaker adds a quarter of a second of its own to what it is told, so the two make two seconds.
DELAY = 77175
DELAY_SECONDS = (DELAY + 11025) / RATE
FIRST_SAMPLE = 10 * RATE                # far enough on that the one heard now is never before zero
SPEAKER_SYNC = 7
KEEP_ALIVE_INTERVAL = 2.0
SILENCE_SECONDS = 10.0
POSITION_INTERVAL = 1.0
LATE_SECONDS = 1.0                      # a file that arrives this much later than it is due is played later
READ_AHEAD = 64 * FRAME_BYTES
FEATURE_AUTH_SETUP = 1 << 26

# The key every classic speaker holds the other half of.
CLASSIC_KEY = int(
    'e7d744f2a2e2788b6c1f55a08eb70544a8fa7945aa8be6c62ce5f51cbdd4dc6842fe3d1083dd2edec1bfd4252dc02e6f'
    '398bdf0e6148ea84855e2e442da6d62664f674a1f304929ade4f6893ef2df6e711a8c77a0d91c9d980822e50d12922af'
    'ea40ea9f0e14c0f76938c5f3882fc0323dd9fe55155f51bb5921c201629fd73352d5e2efaabf9ba048d7b813a2b6767f'
    '6c3ccf1eb4ce673d037b0d2ea30c5fffeb06f8d08adde409571a9c689fef10728855dd8cfb9a8bef5c8943ef3b5faa15'
    'dde698beddf3599603eb3e6f61372bb628f6559f599a78bf500687aa7f4976c0562d412956f8989e18a6355bd8159782'
    '5e0fc875343ec782117625cdbf98447b', 16)


# What is said of a speaker that names a port that cannot be.
SPEAKER_REFUSED = 'The speaker answered with something unexpected. Restart it, then try again.'


class SoundUnavailable(am.MirroringUnavailable):
    """This speaker takes sound in neither of the ways it is offered here."""


class SpeakerBusy(am.AirPlayMirroringError):
    """The speaker plays something else and does not let go of it."""


class NotShared(SoundUnavailable):
    """The speaker plays only for the people of its home."""


class Speaker:
    """A speaker ready for sound: what open_speaker() hands to SpeakerSession."""

    def __init__(self, opening: am._Opening, url: str, sound: am.Sound, *, headers: tuple[str, ...] = (),
                 sealed_events: am.Sealed | None = None):
        self.control = opening.control
        self.clock = opening.clock
        self.events = opening.events
        self.events_sealed = sealed_events
        self.url = url
        self.sound = sound
        self.headers = headers              # what every request of this session carries
        self.volume = am.VOLUME_DEFAULT_DB
        self.keep_alive: tuple[str, str] | None = None

    def ready(self) -> None:
        """The speaker's own volume is kept. One that reports none starts low.
        It is told either way: some take no volume before they are told one."""
        control = self.control
        code, body = control.request('GET_PARAMETER', self.url, b'volume\r\n', 'text/parameters', self.headers)
        said = am._volume(body) if code == 200 else math.nan
        if math.isfinite(said) and said <= 0:
            self.volume = said
        control.request('SET_PARAMETER', self.url, f'volume: {self.volume:.6f}\r\n'.encode(), 'text/parameters',
                        self.headers)
        for asked in (('POST', '/feedback'), ('OPTIONS', '*')):
            if control.request(*asked, extra=self.headers)[0] == 200:
                self.keep_alive = asked
                break

    def close(self) -> None:
        self.clock.close()
        self.sound.close()
        for sock in (self.events, self.control.sock):
            if sock is not None:
                am.hang_up(sock)


def volume_percent(decibels: float) -> int:
    return max(0, min(100, round((decibels + 30) / 30 * 100)))


# --- AirPlay 2 ---

def pair_speaker(control: am.Control, info: dict, identity: dict | None) -> bytes:
    """The session's secret. Speakers of every maker pair for one session with
    the password they all have. They have nowhere to show a code, so one that
    says it wants one is asked all the same."""
    if am.shows_pictures(int(info.get('features') or 0)):
        return am.pair_television(control, info, identity)
    if am.wants_password(info):
        return am.pair_with_password(control, identity)
    return am._pair_in_passing(control)


def _sound_stream(stream_id: int, port: int, key: bytes, connections: bool) -> dict:
    stream = {
        'type': 96, 'streamConnectionID': stream_id, 'sr': RATE, 'ct': 2, 'spf': FRAME,
        'audioFormat': am.SOUND_ALAC, 'audioMode': 'default', 'isMedia': True, 'shk': key,
        'latencyMin': 11025, 'latencyMax': 88200, 'supportsDynamicStreamID': connections,
    }
    if connections:
        stream['streamConnections'] = {
            'streamConnectionTypeRTP': {'streamConnectionKeyUseStreamEncryptionKey': True},
            'streamConnectionTypeRTCP': {'streamConnectionKeyPort': port},
        }
    else:
        stream['controlPort'] = port
    return stream


def _open_airplay2(host: str, port: int, opening: am._Opening, name: str, identity: dict | None, waiting) -> Speaker:
    control = opening.control
    info = am.read_info(control)
    if not int(info.get('features') or 0) & am.FEATURE_HOMEKIT_PAIRING:
        raise SoundUnavailable('The speaker is not an AirPlay 2 speaker.')
    control.headers = [f'User-Agent: {am.TV_USER_AGENT}']
    device_id = am.sender_id()
    authority = f'[{host}]:{port}' if ':' in host else f'{host}:{port}'
    stream_id = secrets.randbits(63)
    url = f'rtsp://{authority}/{stream_id}'
    try:
        secret = pair_speaker(control, info, identity)
        control.sealed = am.Sealed.control(secret)
        reply = am.start_session(control, url, {
            'deviceID': device_id, 'macAddress': device_id, 'sessionUUID': str(uuid.uuid4()).upper(),
            'sourceVersion': am.TV_SOURCE_VERSION, 'timingProtocol': 'NTP', 'timingPort': opening.clock.port,
            'osBuildVersion': '13F69', 'model': 'Linux', 'name': name,
        }, info, waiting)
        event_port = am._port(reply.get('eventPort'), SPEAKER_REFUSED)
        if event_port:
            opening.events = socket.create_connection((host, event_port), timeout=am.SETUP_TIMEOUT)
        code, _ = control.request('RECORD', url)
        if code != 200:
            raise am.Refused('RECORD', code)
        sound_control, sound_data = opening.sound_ports()
        key = secrets.token_bytes(32)
        shapes = (False, True) if int(info.get('features') or 0) & am.FEATURE_STREAM_CONNECTIONS else (False,)
        for connections in shapes:
            try:
                reply = control.plist('SETUP', url, {'streams': [
                    _sound_stream(stream_id, sound_control.getsockname()[1], key, connections)]})
                break
            except am.Refused as err:
                if connections is shapes[-1] or err.code not in am.SETUP_ORDER_REFUSED:
                    raise
    except am.Refused as err:
        raise (NotShared if err.code in (403, 470) else SoundUnavailable)(str(err)) from None
    ports = am._sound_ports(reply, SPEAKER_REFUSED)
    if not all(ports):
        raise SoundUnavailable('The speaker named no ports for the sound.')
    sound = am.Sound(sound_data, sound_control, host, *ports, am.SealedSound(key), DELAY, sync_kind=SPEAKER_SYNC)
    speaker = Speaker(opening, url, sound, sealed_events=am.Sealed.events(secret))
    speaker.ready()
    return speaker


# --- Classic ---

class _InTheClear:
    @staticmethod
    def crypt(data: bytes, header: bytes) -> bytes:
        return data


def wants_key(txt: dict) -> bool:
    """Whether a speaker that announces this is sent sound only through a key."""
    kinds = str(txt.get('et') or '').split(',')
    return '1' in kinds and ('0' not in kinds or txt.get('ek') == '1' or str(txt.get('am') or '').startswith('AirPort4'))


def describe(session: int, ours: str, theirs: str, key: tuple[bytes, bytes] | None) -> bytes:
    """The sound, as ANNOUNCE describes it."""
    def at(address: str) -> str:
        return ('IP6 ' if ':' in address else 'IP4 ') + address.partition('%')[0]
    lines = ['v=0', f'o=iTunes {session} 0 IN {at(ours)}', 's=iTunes', f'c=IN {at(theirs)}', 't=0 0',
             'm=audio 0 RTP/AVP 96', 'a=rtpmap:96 AppleLossless',
             f'a=fmtp:96 {FRAME} 0 16 40 10 14 2 255 0 0 {RATE}']
    if key is not None:
        wrapped = crypto.rsa_oaep_encrypt(CLASSIC_KEY, 65537, key[0])
        lines += [f'a={what}:{base64.b64encode(value).decode().rstrip("=")}'
                  for what, value in (('rsaaeskey', wrapped), ('aesiv', key[1]))]
    return ('\r\n'.join(lines) + '\r\n').encode()


def _transport(headers: dict[str, str]) -> dict[str, int]:
    """The ports a classic speaker named in its answer to SETUP."""
    ports = {}
    for part in headers.get('transport', '').split(';'):
        what, _, value = part.strip().partition('=')
        if value.isascii() and value.isdigit() and int(value) < 65536:
            ports[what.lower()] = int(value)
    return ports


def _refused(code: int) -> am.AirPlayMirroringError:
    if code in (403, 470):
        return am.NotAccepted('This computer was not accepted on the speaker.')
    if code == 453:
        return SpeakerBusy('The speaker plays something else.')
    return SoundUnavailable(f'The speaker does not take this sound (it answered {code}).')


def _open_classic(host: str, opening: am._Opening, txt: dict) -> Speaker:
    control = opening.control
    control.headers.append(f'Client-Instance: {secrets.token_hex(8).upper()}')
    if '4' in str(txt.get('et') or '').split(','):
        # Some answer 403 to everything until they have been asked to prove who made them. The answer is not read.
        control.request('POST', '/auth-setup', b'\x01' + crypto.x25519_keypair()[1], 'application/octet-stream')
    session = secrets.randbits(32)
    ours = control.local_ip.partition('%')[0]
    url = f'rtsp://{f"[{ours}]" if ":" in ours else ours}/{session}'
    offers = [wants_key(txt)]
    if '1' in str(txt.get('et') or '').split(','):
        offers.append(not offers[0])
    for sealed in offers:
        key = (secrets.token_bytes(16), secrets.token_bytes(16)) if sealed else None
        code, _ = control.request('ANNOUNCE', url, describe(session, ours, host, key), 'application/sdp')
        if code in (200, 453):
            break
    if code != 200:
        raise _refused(code)
    sound_control, sound_data = opening.sound_ports()
    code, _ = control.request('SETUP', url, extra=(
        'Transport: RTP/AVP/UDP;unicast;interleaved=0-1;mode=record;'
        f'control_port={sound_control.getsockname()[1]};timing_port={opening.clock.port}',))
    if code != 200:
        raise _refused(code)
    ports = _transport(control.answered)
    named = control.answered.get('session', '').partition(';')[0].strip()
    if not ports.get('server_port') or not ports.get('control_port'):
        raise SoundUnavailable('The speaker named no ports for the sound.')
    headers = (f'Session: {named}',) if named else ()
    code, _ = control.request('RECORD', url, extra=(
        *headers, 'Range: npt=0-', f'RTP-Info: seq={am.SOUND_FIRST_SEQUENCE};rtptime={FIRST_SAMPLE}'))
    if code != 200:
        raise _refused(code)
    sound = am.Sound(sound_data, sound_control, host, ports['server_port'], ports['control_port'],
                     am.ChainedSound(*key) if key else _InTheClear(), DELAY, sync_kind=SPEAKER_SYNC)
    speaker = Speaker(opening, url, sound, headers=headers)
    speaker.ready()
    return speaker


def open_speaker(host: str, port: int = 0, *, classic_port: int = 0, txt: dict | None = None, name: str = 'LumenStep',
                 identity: dict | None = None, waiting=None, password: am.Password | None = None) -> Speaker:
    """Agree with a speaker on how it is sent sound. `port` is where it takes
    AirPlay 2 and `classic_port` where it takes the classic kind, which `txt`
    is what it announces about. `waiting` is called when it asks the person at
    it whether to allow this."""
    refusal: am.AirPlayMirroringError = SoundUnavailable('The speaker takes no sound.')
    for kind, at in (('airplay2', port), ('classic', classic_port)):
        if not at:
            continue
        opening = am._Opening(am.Control(host, at, device_id=am.sender_id(), password=password))
        try:
            if kind == 'airplay2':
                return _open_airplay2(host, at, opening, name, identity, waiting)
            return _open_classic(host, opening, txt or {})
        except am.MirroringUnavailable as err:
            opening.close()
            if not isinstance(refusal, NotShared):
                refusal = err
        except BaseException:
            opening.close()
            raise
    raise refusal


# --- Playing ---

def file_command(source: str, start: float = 0.0, *, ffmpeg_bin: str = 'ffmpeg') -> list[str]:
    """The sound of a file or an address, as the samples a packet carries."""
    remote = source.startswith(('http://', 'https://'))
    return [
        ffmpeg_bin, '-hide_banner', '-loglevel', 'error', '-nostdin',
        '-protocol_whitelist', 'http,https,httpproxy,tcp,tls,crypto' if remote else 'file',
        *(['-ss', f'{start:.3f}'] if start > 0 else []), '-i', source if remote else f'file:{source}',
        '-map', '0:a:0', '-ac', '2', '-ar', str(RATE), '-c:a', 'pcm_s16be', '-f', 's16be', 'pipe:1',
    ]


class SpeakerSession:
    """Keeps one speaker fed with what a program writes: `command(start)` is
    the program from a moment on. What this computer plays arrives as it is
    heard and is numbered by when that was. A file is read ahead and sent at
    the pace it is played."""

    def __init__(self, speaker: Speaker, command, *, live: bool, start: float = 0.0, emit=None, clock=time.monotonic):
        self.speaker = speaker
        self.command = command
        self.live = live
        self.emit = emit or (lambda event: None)
        self.clock = clock
        self.selector = selectors.DefaultSelector()
        self._wake_r, self._wake_w = socket.socketpair()
        self._wake_r.setblocking(False)
        self.selector.register(self._wake_r, selectors.EVENT_READ, lambda: self._wake_r.recv(64))
        for sock, handler in ((speaker.control.sock, self._read_control), (speaker.events, self._read_events),
                              (speaker.sound.control, speaker.sound.answer)):
            if sock is not None:
                sock.setblocking(False)
                self.selector.register(sock, selectors.EVENT_READ, handler)
        self._events_buf = bytearray()
        self._answer = bytearray()
        self._asks: deque[tuple] = deque()      # one at a time: not every speaker reads a second before it answered
        self._asked_at: float | None = None
        self._next_keep_alive = 0.0
        self._next_sync = math.inf
        self._next_position = 0.0

        self._proc: subprocess.Popen | None = None
        self._reading = False
        self._buf = bytearray()
        self._heard = 0                         # bytes read since the program started
        self._next = FIRST_SAMPLE      # the number of the sample that leaves next
        self._timeline = am.SoundClock(self._next)
        self._first = True                      # the next packet is the first the speaker gets, or the first after a pause
        self._from = max(0.0, start)            # where in the file the timeline begins
        self._played = False
        self._paused = False
        self._ends = math.inf
        self._stop = False
        self.error = ''

    # From outside

    def stop(self) -> None:
        self._stop = True
        try:
            self._wake_w.send(b'x')
        except OSError:
            pass

    def tell(self, line: str) -> None:
        """One line from the casting service."""
        try:
            said = json.loads(line)
            do, value = said['do'], float(said.get('value') or 0.0)
        except (ValueError, TypeError, KeyError, AttributeError):
            return
        if do == 'volume' and -144 <= value <= 0:
            self._ask('SET_PARAMETER', self.speaker.url, f'volume: {value:.6f}\r\n'.encode(), 'text/parameters')
        elif do == 'pause' and not self._paused:
            self._begin_again(self.position(), paused=True)
        elif do == 'play' and self._paused:
            self._begin_again(self._from, paused=False)
        elif do == 'seek' and not self.live and math.isfinite(value):
            self._begin_again(max(0.0, value), paused=self._paused)

    def position(self) -> float:
        """Where in the file a person at the speaker is now."""
        if self._paused or self._timeline.start is None:
            return self._from
        heard = (self.clock() - self._timeline.start) - DELAY_SECONDS
        return self._from + max(0.0, min(heard, (self._next - self._timeline.first) / RATE))

    # What is asked of the speaker

    def _ask(self, *request, extra: tuple[str, ...] = ()) -> None:
        self._asks.append((request, (*self.speaker.headers, *extra)))
        self._send_ask()

    def _send_ask(self) -> None:
        if self._asked_at is not None or not self._asks:
            return
        request, extra = self._asks.popleft()
        self._asked_at = self.clock()
        control = self.speaker.control
        try:
            control.sock.settimeout(1.0)
            control.send(*request, extra=extra)
            control.sock.setblocking(False)
        except OSError:
            self._fail('The speaker ended the session.')

    def _read_control(self) -> None:
        control = self.speaker.control
        try:
            data = control.sock.recv(65536)
        except (BlockingIOError, InterruptedError):
            return
        except OSError:
            data = b''
        if not data:
            self._fail('The speaker ended the session.')
            return
        buf = self._answer
        try:
            buf += control.sealed.open(data) if control.sealed else data
            while (end := buf.find(b'\r\n\r\n')) >= 0:
                headers = {}
                for line in bytes(buf[:end]).decode('latin-1').split('\r\n')[1:]:
                    what, _, value = line.partition(':')
                    headers[what.strip().lower()] = value.strip()
                size = end + 4 + crypto.body_length(headers)
                if len(buf) < size:
                    break
                del buf[:size]
                self._asked_at = None
            if len(buf) > crypto.MAX_HEAD + crypto.MAX_BODY:
                raise ValueError('An answer without end')
        except (am.AirPlayMirroringError, ValueError):
            self._fail('The speaker answered with something unexpected.')
            return
        self._send_ask()

    def _read_events(self) -> None:
        events = self.speaker.events
        try:
            data = events.recv(65536)
        except (BlockingIOError, InterruptedError):
            return
        except OSError:
            data = b''
        try:
            if not data:
                raise ValueError('closed')
            am.answer_requests(events, self.speaker.events_sealed, self._events_buf, data)
        except (am.AirPlayMirroringError, ValueError, OSError):
            self.selector.unregister(events)    # the sound does not depend on it

    def _fail(self, message: str) -> None:
        self.error = self.error or message
        self._stop = True

    # The samples

    def _start_program(self) -> None:
        self._proc = subprocess.Popen(self.command(self._from), stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                      preexec_fn=_die_with_parent)
        os.set_blocking(self._proc.stdout.fileno(), False)
        self._heard = 0
        self._read_more(True)

    def _end_program(self) -> None:
        proc, self._proc = self._proc, None
        if proc is None:
            return
        if self._reading:
            self.selector.unregister(proc.stdout)
            self._reading = False
        proc.kill()
        proc.wait()
        proc.stdout.close()

    def _read_more(self, more: bool) -> None:
        if more != self._reading and self._proc is not None:
            self._reading = more
            if more:
                self.selector.register(self._proc.stdout, selectors.EVENT_READ, self._read_sound)
            else:
                self.selector.unregister(self._proc.stdout)

    def _begin_again(self, position: float, *, paused: bool) -> None:
        """The speaker drops what it holds, and what comes next is a new beginning."""
        if not self._paused:                    # one that is paused holds nothing
            self._ask('FLUSH', self.speaker.url,
                      extra=(f'RTP-Info: seq={self.speaker.sound.next_sequence};rtptime={self._next & 0xffffffff}',))
        self._paused = paused
        self._first = True
        self._next_sync = math.inf
        self._ends = math.inf
        if not self.live:                       # what this computer plays goes on, heard or not
            self._end_program()
            self._buf.clear()
            self._from = position
            self._timeline = am.SoundClock(self._next)
            if not paused:
                self._start_program()
        self._say_position()

    def _read_sound(self) -> None:
        try:
            chunk = self._proc.stdout.read(1 << 16 if self.live else READ_AHEAD)
        except (BlockingIOError, InterruptedError):
            return
        if chunk is None:
            return
        if not chunk:
            self._end_program()
            if self.live:
                self._fail('What this computer plays could no longer be listened to.')
            elif not self._heard and not self._played:
                self._fail('This has no sound that can be played.')
            else:
                self._buf += bytes(-len(self._buf) % FRAME_BYTES)       # silence to the end of the last packet
                self._send_file()
            return
        now = self.clock()
        self._heard += len(chunk)
        self._buf += chunk
        if self.live:
            self._timeline.heard(self._heard // 4, now)
            while len(self._buf) >= FRAME_BYTES:
                self._send_packet(now)
        else:
            self._send_file()

    def _send_file(self) -> None:
        """Every packet of the file that is due."""
        now = self.clock()
        timeline = self._timeline
        if self._paused:
            return
        while len(self._buf) >= FRAME_BYTES:
            sent = (self._next - timeline.first) / RATE
            if timeline.start is None:
                timeline.start = now
            if timeline.start + sent > now:
                break
            if timeline.start + sent < now - LATE_SECONDS:
                timeline.start = now - sent
                self._first = True
            self._send_packet(now)
        self._read_more(len(self._buf) < READ_AHEAD)
        if self._proc is None and not self._buf and self._ends == math.inf:
            self._ends = (now if timeline.start is None
                          else timeline.start + (self._next - timeline.first) / RATE + DELAY_SECONDS)

    def _send_packet(self, now: float) -> None:
        pcm = bytes(self._buf[:FRAME_BYTES])
        del self._buf[:FRAME_BYTES]
        sample, self._next = self._next, self._next + FRAME
        if self._paused:
            return
        sound = self.speaker.sound
        if self._first:
            sound.sync(self._timeline, now, first=True)
            self._next_sync = now + am.SOUND_SYNC_INTERVAL
        sound.send(sample, pcm, first=self._first)
        self._first = False
        if not self._played:
            self._played = True
            if not self.live:
                self.emit({'event': 'playing', 'sound': True})

    def _say_position(self) -> None:
        self._next_position = self.clock() + POSITION_INTERVAL
        said = {'event': 'media', 'playerState': 'PAUSED' if self._paused else 'PLAYING'}
        if not self.live:
            said['position'] = round(self.position(), 2)
        self.emit(said)

    def run(self) -> None:
        now = self.clock()
        self._next_keep_alive = now + KEEP_ALIVE_INTERVAL
        volume = self.speaker.volume
        try:
            try:
                self._start_program()
            except OSError:
                self._fail('Sound cannot be read on this computer.')
            self.emit({'event': 'volume', 'volume': volume_percent(volume), 'muted': volume <= -144})
            if self.live and not self._stop:
                self.emit({'event': 'playing', 'sound': True})      # a computer that is silent is cast all the same
            while not self._stop:
                now = self.clock()
                if self._asked_at is not None and now - self._asked_at > SILENCE_SECONDS:
                    self._fail('The speaker stopped answering. Check that it is on, then cast again.')
                    break
                if self.speaker.keep_alive and now >= self._next_keep_alive:
                    self._next_keep_alive = now + KEEP_ALIVE_INTERVAL
                    if self._asked_at is None:
                        self._ask(*self.speaker.keep_alive)
                if now >= self._next_sync:
                    self._next_sync = now + am.SOUND_SYNC_INTERVAL
                    self.speaker.sound.sync(self._timeline, now)
                if not self.live:
                    self._send_file()
                    if now >= self._next_position and self._played and not self._paused:
                        self._say_position()
                    if now >= self._ends:
                        break
                for key, _ in self.selector.select(0.1 if self.live or not self._buf else 0.02):
                    key.data()
                    if self._stop:
                        break
        finally:
            self.close()
        if self.error:
            raise am.AirPlayMirroringError(self.error)

    def close(self) -> None:
        self._end_program()
        self.selector.close()
        control = self.speaker.control
        try:
            control.sock.settimeout(1.0)
            control.send('TEARDOWN', self.speaker.url, extra=self.speaker.headers)
        except OSError:
            pass
        self.speaker.close()
        self._wake_r.close()
        self._wake_w.close()


REASONS = (
    (NotShared, 'home'), (am.MirroringUnavailable, 'unavailable'), (am.PairingNeeded, 'pairing'), (am.NotAccepted, 'declined'),
    (am.PasswordNeeded, 'password'), (SpeakerBusy, 'busy'),
)


def main() -> int:
    orders = open(0, 'rb', buffering=0, closefd=False)      # what follows the first line is left where it can be waited for
    config = json.loads(orders.readline())

    def emit(event: dict) -> None:
        sys.stdout.write(json.dumps(event, separators=(',', ':')) + '\n')
        sys.stdout.flush()

    def fail(err: Exception) -> int:
        code = next((code for kind, code in REASONS if isinstance(err, kind)), '')
        message = str(err) if isinstance(err, am.AirPlayMirroringError) else 'The speaker did not answer.'
        emit({'event': 'error', 'code': code, 'message': message})
        return 1

    identity, txt, digest = config.get('identity'), config.get('txt'), config.get('digest')
    password = am.Password(str(config.get('password') or ''), digest if isinstance(digest, dict) else None)
    source = str(config.get('source') or '')
    try:
        speaker = open_speaker(
            config['host'], int(config.get('port') or 0), classic_port=int(config.get('classicPort') or 0),
            txt=txt if isinstance(txt, dict) else None, name=str(config.get('name') or 'LumenStep'),
            identity=identity if isinstance(identity, dict) else None,
            waiting=lambda: emit({'event': 'waiting', 'seconds': am.PERMISSION_TIMEOUT}), password=password)
    except (am.AirPlayMirroringError, OSError, ValueError) as err:
        password.tell(emit)
        return fail(err)
    password.tell(emit)
    live = list(config.get('soundCommand') or ()) or am.sound_capture_command()
    session = SpeakerSession(speaker, (lambda start: file_command(source, start)) if source else (lambda start: live),
                             live=not source, start=float(config.get('start') or 0.0), emit=emit)
    pending = bytearray()

    def told() -> None:
        data = orders.read(65536)
        if not data:
            session.stop()
            return
        pending.extend(data)
        while (end := pending.find(b'\n')) >= 0:
            line = bytes(pending[:end]).decode('utf-8', 'replace')
            del pending[:end + 1]
            session.tell(line)

    session.selector.register(orders, selectors.EVENT_READ, told)
    signal.signal(signal.SIGTERM, lambda *_: session.stop())
    signal.signal(signal.SIGINT, lambda *_: session.stop())
    try:
        session.run()
    except am.AirPlayMirroringError as err:
        return fail(err)
    emit({'event': 'ended'})
    return 0


if __name__ == '__main__':
    sys.exit(main())
