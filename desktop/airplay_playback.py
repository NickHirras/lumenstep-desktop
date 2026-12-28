# SPDX-License-Identifier: GPL-2.0-or-later
"""AirPlay playback: a video the receiver fetches and plays itself.

The way older receivers take is one request, POST /play, with the address of
the video (casting_protocols.AirPlay2Session). A Mac on macOS 26 accepts that
request and opens a player that stays black, because it never tells the player
which session the request belongs to. What it does play is a stream of its own
kind inside a session, which Apple's receivers call Playback V2: the stream is
set up as the mirrored screen is, its commands and what the player reports are
property lists, the commands on the control connection and the reports on the
connection the receiver asks its questions on.

There is no specification. The messages were read from what a Mac accepts and
answers. A receiver that takes no such stream is left to the caller
(PlaybackUnavailable).
"""
from __future__ import annotations

import plistlib
import socket
import threading
import time
from typing import Callable
import uuid

import airplay_mirroring as am
import casting_crypto as crypto

PLAYBACK_STREAM = 130
PLAYBACK_CLIENT = 'A6B27562-B43A-4F2D-B75F-82391E250194'
PLIST = 'application/x-apple-binary-plist'
ASK_EVERY = 1.0                         # a session that says nothing is given up by the receiver


class PlaybackUnavailable(am.AirPlayMirroringError):
    """This receiver takes no such stream. It may still answer to POST /play."""


def _packed(value: dict) -> bytes:
    return plistlib.dumps(value, fmt=plistlib.FMT_BINARY)


def moment(seconds: float) -> dict:
    """A time as the player reads it (a CMTime)."""
    return {'value': round(max(0.0, seconds) * 1000), 'timescale': 1000, 'flags': 1, 'epoch': 0}


def seconds_of(value) -> float | None:
    """None for a time that is not known, such as the length of a live stream."""
    try:
        if int(value['flags']) & 0x1D != 1 or int(value['timescale']) <= 0:
            return None
        return int(value['value']) / int(value['timescale'])
    except (KeyError, TypeError, ValueError, OverflowError):
        return None


class Playback:
    """A session with a receiver that plays videos. `on_event` hears, from a
    thread of this session, {'event': 'media', 'playerState', 'position'} and
    {'event': 'closed', 'failed'} once, when the video ends or the receiver
    stops it, and whether that was before it ever played. `waiting` is called
    when the receiver asks the person at it whether to allow this."""

    def __init__(self, host: str, port: int, identity: dict | None = None, *, name: str = 'LumenStep',
                 on_event: Callable[[dict], None] | None = None, waiting: Callable[[], None] | None = None):
        self.address = host, port
        self.identity = identity
        self.name = name
        self.on_event = on_event
        self.waiting = waiting
        self.duration: float | None = None
        self.state = 'loading'
        self._position, self._read_at, self._rate = 0.0, time.monotonic(), 0.0
        self._item = ''
        self._stream = 0
        self._url = ''
        self._control: am.Control | None = None
        self._clock: am.SenderClock | None = None
        self._events: socket.socket | None = None
        self._sealed: am.Sealed | None = None
        self._played = False
        self._asking = threading.Lock()         # one request at a time
        self._ending = threading.Lock()
        self._stopped = threading.Event()

    def open(self) -> None:
        host, port = self.address
        try:
            self._open(host, port)
        except BaseException:
            self.stop()
            raise

    def _open(self, host: str, port: int) -> None:
        device_id = am.sender_id()
        self._control = control = am.Control(host, port, device_id=device_id)
        control.headers = [f'User-Agent: {am.TV_USER_AGENT}']
        if self._stopped.is_set():
            raise am.AirPlayMirroringError('Playback was stopped.')
        info = am.read_info(control)
        secret = am.pair_television(control, info, self.identity)
        control.sealed = am.Sealed.control(secret)
        self._clock = clock = am.SenderClock(control.local_ip)
        authority = f'[{host}]:{port}' if ':' in host else f'{host}:{port}'
        self._url = f'rtsp://{authority}/{uuid.uuid4().int >> 65}'
        try:
            reply = am.start_session(control, self._url, {
                'deviceID': device_id, 'macAddress': device_id, 'sessionUUID': str(uuid.uuid4()).upper(),
                'sourceVersion': am.TV_SOURCE_VERSION, 'timingProtocol': 'NTP', 'timingPort': clock.port,
                'osBuildVersion': '13F69', 'model': 'Linux', 'name': self.name,
            }, info, self.waiting)
            event_port = int(reply.get('eventPort') or 0)
            if not event_port:
                raise PlaybackUnavailable('The TV reports nothing about what it plays.')
            self._events = socket.create_connection((host, event_port), timeout=am.SETUP_TIMEOUT)
            self._sealed = am.Sealed.events(secret)
            code, _ = control.request('RECORD', self._url)
            if code != 200:
                raise am.Refused('RECORD', code)
            reply = control.plist('SETUP', self._url, {'streams': [{
                'type': PLAYBACK_STREAM, 'clientTypeUUID': PLAYBACK_CLIENT, 'clientUUID': str(uuid.uuid4()).upper(),
            }]})
        except am.Refused as err:
            raise PlaybackUnavailable(str(err)) from None
        for stream in reply.get('streams') or ():
            if isinstance(stream, dict) and stream.get('type') == PLAYBACK_STREAM:
                self._stream = int(stream.get('streamID') or 0)
        if not self._stream:
            raise PlaybackUnavailable('The TV did not open a player.')
        if self._stopped.is_set():
            raise am.AirPlayMirroringError('Playback was stopped.')
        threading.Thread(target=self._listen, name='airplay-player', daemon=True).start()
        threading.Thread(target=self._keep_alive, name='airplay-feedback', daemon=True).start()

    # What is asked of the player

    def _ask(self, method: str, path: str, body: bytes = b'', content_type: str = '',
             extra: tuple[str, ...] = ()) -> int:
        with self._asking:
            if self._stopped.is_set() or self._control is None:
                raise am.AirPlayMirroringError('The TV closed the connection.')
            try:
                return self._control.request(method, path, body, content_type, extra)[0]
            except TimeoutError:
                pass
        self._close(tell=True)                  # a late answer would be taken for the next one's
        raise am.AirPlayMirroringError('The TV did not answer.')

    def command(self, kind: str, /, **what) -> None:
        code = self._ask('POST', '/command', _packed({'params': {'data': _packed({'type': kind, **what})}}), PLIST,
                         (f'X-Apple-StreamID: {self._stream}',))
        if code != 200:
            raise am.AirPlayMirroringError('The TV did not do that. Try again.')

    def play(self, url: str, start: float = 0.0) -> None:
        """Have it fetch a video, a playlist or sound from this address and play it from `start`."""
        self._item = str(uuid.uuid4()).upper()
        item = {'uuid': self._item, 'Content-Location': url}
        if start > 0:
            item['Start-Position'] = moment(start)
            self._position = start
        self.command('insertPlayQueueItem', item=item)
        self.command('setRate', rate=1.0)

    def set_rate(self, rate: float) -> None:
        self.command('setRate', rate=float(rate))

    def seek(self, seconds: float) -> None:
        self.command('seek', item={'uuid': self._item}, time=moment(seconds))
        self._position, self._read_at = max(0.0, seconds), time.monotonic()

    def set_volume(self, decibels: float, muted: bool) -> None:
        self.command('setProperty', property='muted', value=muted)
        if not muted:
            self._ask('SET_PARAMETER', self._url, f'volume: {decibels:.6f}\r\n'.encode(), 'text/parameters')

    # What it says

    def position(self) -> float:
        """Where it is by now, from what it last said."""
        now = self._position + self._rate * (time.monotonic() - self._read_at)
        return min(now, self.duration) if self.duration is not None else now

    def _heard(self, said: dict) -> None:
        kind = said.get('type')
        params = said.get('info' if kind == 'playbackInfo' else 'params')
        params = params if isinstance(params, dict) else {}
        name = said.get('name') if kind == 'playbackState' else params.get('playbackState')
        if kind not in ('playbackState', 'playbackInfo') or not isinstance(name, str):
            return
        if name == 'stopped':
            if kind == 'playbackState':         # the end of the video, or a video it cannot play
                self._close(tell=True, failed=not self._played)
            return
        position = seconds_of(params.get('position'))
        self._position = self.position() if position is None else position
        self._read_at = time.monotonic()
        self._rate = 1.0 if name == 'playing' else 0.0
        self.duration = seconds_of(params.get('duration')) or self.duration
        self._played = self._played or name == 'playing'
        self.state = name
        self._tell()

    def _tell(self) -> None:
        if self.on_event is not None and not self._stopped.is_set():
            self.on_event({'event': 'media', 'playerState': self.state.upper(), 'position': self.position()})

    def _listen(self) -> None:
        """Answer the receiver's requests, and take from them what the player reports."""
        buf = bytearray()
        try:
            self._events.settimeout(None)
            while not self._stopped.is_set():
                data = self._events.recv(65536)
                if not data:
                    break
                buf += self._sealed.open(data)
                while (end := buf.find(b'\r\n\r\n')) >= 0:
                    headers = {}
                    for line in bytes(buf[:end]).decode('latin-1').split('\r\n')[1:]:
                        header, _, value = line.partition(':')
                        headers[header.strip().lower()] = value.strip()
                    size = end + 4 + crypto.body_length(headers)
                    if len(buf) < size:
                        break
                    body = bytes(buf[end + 4:size])
                    del buf[:size]
                    self._events.sendall(self._sealed.seal(
                        f'RTSP/1.0 200 OK\r\nCSeq: {headers.get("cseq", "0")}\r\nContent-Length: 0\r\n\r\n'.encode('latin-1')))
                    try:
                        said = plistlib.loads(plistlib.loads(body)['params']['data'])
                    except Exception:
                        continue                # a question of the session's own, or nothing to read
                    if isinstance(said, dict):
                        self._heard(said)
                if len(buf) > crypto.MAX_HEAD + crypto.MAX_BODY:
                    break                       # a message without end
        except (OSError, ValueError, am.AirPlayMirroringError):
            pass
        self._close(tell=True)

    def _keep_alive(self) -> None:
        asked = 0
        while not self._stopped.wait(ASK_EVERY):
            try:
                self._ask('POST', '/feedback')
                if self._item:                  # it says by itself when it starts or stops, and not where it is
                    asked += 1
                    self.command('playbackInfo', kind='request', messageID=asked)
            except (OSError, am.AirPlayMirroringError):
                self._close(tell=True)
                return

    # The end

    def _close(self, tell: bool = False, failed: bool = False) -> None:
        with self._ending:
            first = not self._stopped.is_set()
            self._stopped.set()
        if self._clock is not None:
            self._clock.close()
        if first and self._stream and self._asking.acquire(timeout=0.5):
            try:
                self._control.sock.settimeout(1.0)
                self._control.send('TEARDOWN', self._url)
            except OSError:
                pass
            finally:
                self._asking.release()
        for sock in (self._events, self._control.sock if self._control is not None else None):
            if sock is not None:
                am.hang_up(sock)
        if first and tell and self.on_event is not None:
            self.on_event({'event': 'closed', 'failed': failed})

    @property
    def ended(self) -> bool:
        return self._stopped.is_set()

    def stop(self) -> None:
        """From any thread, also while it is being opened."""
        self._close()
