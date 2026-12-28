# SPDX-License-Identifier: GPL-2.0-or-later
"""Sound on AirPlay speakers, against stand-in speakers of both kinds on this
machine alone. `shairport` mode plays to the real Shairport Sync, built as each
kind: run it through `desktop/airplay-test`, which gives it a container with no
network.
"""
from __future__ import annotations

import array
import base64
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import socket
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
import airplay_sound as sound
import casting
import casting_crypto as crypto
import casting_protocols as proto
from test_airplay_mirroring import MAC_FEATURES, TV_FEATURES, StandInReceiver, StandInTelevision, sound_command, sound_samples

HOMEPOD_FEATURES = 0x3C356BD04A7FCA00
SONOS_FEATURES = 0x1C340445F8A00


class StandInClassic(StandInReceiver):
    """A speaker of the classic kind. `answers` are the codes it gives in place
    of 200, by method. It ignores what it is asked at /feedback unless told
    otherwise, as older ones do."""

    def __init__(self, *, answers: dict[str, int] | None = None, **options):
        self.answers = {'POST /feedback': 501, **(answers or {})}
        self.asked: list[tuple[str, dict, bytes]] = []
        self.description = ''
        super().__init__(**options)

    def _answer(self, method, path, body):
        name = f'{method} {path}' if path.startswith('/') else method
        self.asked.append((name, dict(self.headers), body))
        code = self.answers.get(name, 200)
        if code != 200:
            return code, b'', ''
        if method == 'ANNOUNCE':
            self.description = body.decode()
        elif method == 'SETUP':
            self.sound = {'ct': 2}
            ports = self._take_sound()
            told = dict(part.split('=') for part in self.headers['transport'].split(';') if '=' in part)
            peer = (self._conn.getpeername()[0], int(told['timing_port']))
            threading.Thread(target=self._ask_the_time, args=(peer,), daemon=True).start()
            self.more_headers = ['Session: 1', 'Transport: RTP/AVP/UDP;unicast;mode=record;'
                                 f'server_port={ports["dataPort"]};control_port={ports["controlPort"]};timing_port=9']
        elif method == 'GET_PARAMETER':
            return 200, b'volume: -18.000000\r\n', 'text/parameters'
        elif method == 'TEARDOWN':
            self.torn_down.set()
        return 200, b'', ''

    def _open_sound(self, packet):
        return packet[12:], None

    def named(self, name: str) -> list[tuple[dict, bytes]]:
        return [(headers, body) for asked, headers, body in self.asked if asked == name]


class WrongPorts(StandInTelevision):
    """An AirPlay 2 speaker that names a port no computer has, for `named`:
    its events or the sound's own."""

    def __init__(self, named: str, **options):
        self.named = named
        super().__init__(**options)

    def _answer(self, method, path, body):
        code, reply, kind = super()._answer(method, path, body)
        if method == 'SETUP' and code == 200 and reply:
            said = plistlib.loads(reply)
            if self.named == 'events' and 'eventPort' in said:
                said['eventPort'] = 70000
            for stream in said.get('streams') or ():
                if self.named == 'sound' and 'controlPort' in stream:
                    stream['controlPort'] = 70000
            reply = plistlib.dumps(said, fmt=plistlib.FMT_BINARY)
        return code, reply, kind


class Player:
    """The program as the casting service runs it."""

    def __init__(self, **config):
        self.events: list[dict] = []
        self.proc = subprocess.Popen([sys.executable, '-B', str(Path(__file__).with_name('airplay_sound.py'))],
                                     stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        self._write({'host': '127.0.0.1', **config})
        self._reader = threading.Thread(target=self._read, daemon=True)
        self._reader.start()

    def _write(self, line: dict) -> None:
        self.proc.stdin.write(json.dumps(line) + '\n')
        self.proc.stdin.flush()

    def _read(self) -> None:
        for line in self.proc.stdout:
            self.events.append(json.loads(line) | {'at': time.monotonic()})

    def tell(self, do: str, value: float = 0.0) -> None:
        self._write({'do': do, 'value': value})

    def named(self, kind: str) -> list[dict]:
        return [event for event in self.events if event['event'] == kind]

    def finish(self, timeout: float = 10.0) -> dict:
        """The last thing it says, once it has ended by itself."""
        self.proc.wait(timeout)
        self._reader.join(2.0)
        return {k: v for k, v in self.events[-1].items() if k != 'at'}

    def stop(self) -> None:
        try:
            self.proc.stdin.close()
        except OSError:
            pass
        try:
            self.proc.wait(5.0)
        except subprocess.TimeoutExpired:
            self.proc.kill()
            self.proc.wait()
        self._reader.join(2.0)
        self.proc.stdout.close()


def tone(path: Path, seconds: float) -> bytes:
    """A file with a tone that rises, so that no moment of it is like another. Returns its samples, big-endian."""
    subprocess.run(['ffmpeg', '-v', 'error', '-y', '-f', 'lavfi',
                    '-i', f'aevalsrc=0.2*sin(2*PI*(300+200*t)*t)|0.1*sin(2*PI*(500+100*t)*t):s=44100:d={seconds}',
                    '-c:a', 'pcm_s16le', str(path)], check=True)
    return subprocess.run(['ffmpeg', '-v', 'error', '-i', str(path), '-f', 's16be', '-'], check=True,
                          capture_output=True).stdout


class DescriptionTests(unittest.TestCase):
    def test_what_a_speaker_announces(self):
        def announced(service: str, name: str, txt: dict) -> proto.CastTarget:
            return proto.announced_target(service + '._tcp.local', name, '192.0.2.7', 7000, txt)

        def features(value: int) -> str:
            return f'0x{value & 0xffffffff:X},0x{value >> 32:X}'
        for value, video, alone in ((HOMEPOD_FEATURES, False, True), (SONOS_FEATURES, False, True),
                                    (TV_FEATURES, True, False), (MAC_FEATURES, True, True)):
            target = announced('_airplay', 'Kitchen', {'deviceid': 'AA:BB:CC:DD:EE:01', 'features': features(value)})
            self.assertEqual((target.features, target.supports_video, target.category, proto.plays_sound_alone(target)),
                             (value, video, 'tv' if video else 'speaker', alone))
        self.assertTrue(announced('_airplay', 'TV', {}).supports_video)         # says nothing about itself
        classic = announced('_raop', 'AABBCCDDEE01@Kitchen', {'et': '0,1', 'am': 'AirPort10,115'})
        self.assertEqual((classic.id, classic.name, classic.category), ('raop:AABBCCDDEE01', 'Kitchen', 'speaker'))
        both = proto.without_twins({t.id: t for t in (classic, announced(
            '_airplay', 'Kitchen', {'deviceid': 'AA:BB:CC:DD:EE:01', 'features': features(SONOS_FEATURES)}))})
        self.assertEqual([(t.id, t.speaker_port, t.speaker_txt['et']) for t in both.values()],
                         [('airplay:AA:BB:CC:DD:EE:01', 7000, '0,1')])

    def test_who_is_sent_sound_through_a_key(self):
        for txt, key in (({}, False), ({'et': '0,1'}, False), ({'et': '0,3,5'}, False), ({'et': '1'}, True),
                         ({'et': '0,1', 'ek': '1'}, True), ({'et': '0,1', 'am': 'AirPort4,107'}, True)):
            self.assertEqual(sound.wants_key(txt), key, txt)
        said = sound.describe(7, '192.0.2.1', 'fe80::1%eth0', (bytes(16), bytes(range(16)))).decode()
        self.assertIn('c=IN IP6 fe80::1\r\n', said)
        self.assertIn('a=fmtp:96 352 0 16 40 10 14 2 255 0 0 44100\r\n', said)
        self.assertEqual(base64.b64decode(said.split('a=aesiv:')[1].split('\r\n')[0] + '=='), bytes(range(16)))
        self.assertEqual(len(base64.b64decode(said.split('a=rsaaeskey:')[1].split('\r\n')[0] + '==')), 256)

    def test_a_key_is_wrapped_as_oaep_has_it(self):
        def mask(seed: bytes, size: int) -> bytes:
            return b''.join(hashlib.sha1(seed + i.to_bytes(4, 'big')).digest() for i in range(size // 20 + 1))[:size]

        def xor(a: bytes, b: bytes) -> bytes:
            return bytes(x ^ y for x, y in zip(a, b))
        message = os.urandom(16)
        # Raised to the power of one, what is wrapped is left as it was laid out.
        block = crypto.rsa_oaep_encrypt(sound.CLASSIC_KEY, 1, message)
        self.assertEqual((len(block), block[0]), (256, 0))
        seed = xor(block[1:21], mask(block[21:], 20))
        data = xor(block[21:], mask(seed, 235))
        self.assertEqual(data[:20], hashlib.sha1(b'').digest())
        self.assertEqual(data[20:].lstrip(b'\0'), b'\x01' + message)

    def test_ports_and_volumes(self):
        self.assertEqual(sound._transport({'transport': 'RTP/AVP/UDP;server_port=6001; control_port=6002;timing_port=x'}),
                         {'server_port': 6001, 'control_port': 6002})
        self.assertEqual(sound._transport({'transport': 'server_port=70000'}), {})
        self.assertEqual([sound.volume_percent(proto.decibels(level)) for level in (0, 1, 50, 100, 140)],
                         [0, 1, 50, 100, 100])
        self.assertEqual(proto.decibels(50, True), -144.0)


class SpeakerTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name)

    def wait(self, condition, timeout: float = 8.0) -> None:
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline and not condition():
            time.sleep(0.01)
        self.assertTrue(condition())

    def speaker(self, kind=StandInTelevision, **options):
        if kind is StandInTelevision:
            options.setdefault('features', HOMEPOD_FEATURES)
        speaker = kind(**options)
        self.addCleanup(speaker.close)
        return speaker

    def player(self, speaker=None, classic=None, **config) -> Player:
        player = Player(port=speaker.port if speaker else 0, classicPort=classic.port if classic else 0, **config)
        self.addCleanup(player.stop)
        return player

    def heard(self, speaker) -> bytes:
        return b''.join(packet['pcm'] for packet in sorted(speaker.sound_packets, key=lambda p: p['sample']))

    def played_whole(self, speaker, player: Player, source: bytes) -> None:
        """Each sample of the file reached the speaker once, at the pace it is
        played, to be heard two seconds after it left."""
        self.assertEqual(player.finish(), {'event': 'ended'})
        whole = source + bytes(-len(source) % am.SOUND_FRAME_BYTES)
        self.assertEqual(self.heard(speaker), whole)
        packets = speaker.sound_packets
        self.assertEqual([p['sample'] for p in packets],
                         [sound.FIRST_SAMPLE + n * am.SOUND_FRAME for n in range(len(packets))])
        self.assertEqual({p['kind'][1] for p in packets[1:]}, {0x60})
        self.assertEqual(packets[0]['kind'][1], 0xe0)
        seconds = len(source) / 4 / am.SOUND_RATE
        self.assertAlmostEqual(packets[-1]['arrived'] - packets[0]['arrived'], seconds, delta=0.3)
        first = speaker.sound_syncs[0]
        self.assertTrue(first['first'])
        self.assertEqual(first['sample'] - first['play'], sound.DELAY)
        self.assertAlmostEqual(first['time'], packets[0]['arrived'], delta=0.2)
        self.assertAlmostEqual(player.named('ended')[0]['at'] - player.named('playing')[0]['at'],
                               seconds + sound.DELAY_SECONDS, delta=0.4)
        self.assertTrue(speaker.torn_down.wait(2.0))
        self.assertTrue(speaker.timing_replies)

    def test_speakers_of_every_kind_play_a_file_to_its_end(self):
        path = self.folder / 'tone.wav'
        source = tone(path, 1.5)
        classic = StandInClassic
        cases = {
            'HomePod': self.speaker(),
            'the newer shape of a stream': self.speaker(connections=True),
            'another maker': self.speaker(features=SONOS_FEATURES),
            'another maker that says it wants a code': self.speaker(features=SONOS_FEATURES),
            'classic': self.speaker(classic),
        }
        cases['another maker that says it wants a code'].status = 0x244
        players = {name: self.player(**{'classic' if isinstance(speaker, classic) else 'speaker': speaker}, source=str(path))
                   for name, speaker in cases.items()}
        for name, speaker in cases.items():
            with self.subTest(name):
                self.played_whole(speaker, players[name], source)
        homepod = cases['HomePod']
        self.assertEqual([asked for asked in homepod.requests if 'session' in asked][:3],
                         ['SETUP session', 'RECORD session', 'SETUP session'])
        self.assertTrue(homepod.sound['isMedia'])
        self.assertEqual(homepod.volume_requests, ['GET_PARAMETER volume', 'SET_PARAMETER volume: -22.500000'])
        self.assertIn('RTSP/1.0 200 OK', homepod.event_answers[0])
        self.assertEqual({k: players['classic'].named('volume')[0][k] for k in ('volume', 'muted')}, {'volume': 40, 'muted': False})
        self.assertEqual([asked for asked, _, _ in cases['classic'].asked[:6]],
                         ['ANNOUNCE', 'SETUP', 'RECORD', 'GET_PARAMETER', 'SET_PARAMETER', 'POST /feedback'])

    def test_what_this_computer_plays(self):
        speakers = [self.speaker(), self.speaker(StandInClassic)]
        players = [self.player(speakers[0], soundCommand=sound_command(self.folder / 'one')),
                   self.player(classic=speakers[1], soundCommand=sound_command(self.folder / 'two'))]
        for speaker, player in zip(speakers, players):
            self.wait(lambda: len(speaker.sound_packets) > 150)
            heard = self.heard(speaker)
            self.assertEqual(heard, sound_samples(0, len(heard) // 4))
            self.assertEqual(player.events[-1]['event'], 'playing')
            player.tell('volume', -9.0)
            self.wait(lambda: any('-9.000000' in str(asked) for asked in
                                  (speaker.asked if isinstance(speaker, StandInClassic) else speaker.volume_requests)))
            player.stop()
            self.assertTrue(speaker.torn_down.wait(2.0))

    def test_pause_play_and_seek(self):
        path = self.folder / 'tone.wav'
        source = tone(path, 30.0)
        speaker = self.speaker(StandInClassic)
        player = self.player(classic=speaker, source=str(path), start=10.0)
        self.wait(lambda: len(speaker.sound_packets) > 60)
        self.assertEqual(speaker.sound_packets[0]['pcm'], source[10 * 176400:][:am.SOUND_FRAME_BYTES])
        player.tell('pause')
        self.wait(lambda: speaker.named('FLUSH'))
        self.wait(lambda: player.events[-1].get('playerState') == 'PAUSED')
        self.assertEqual(player.events[-1]['position'], 10.0)       # nobody has heard any of it yet
        time.sleep(0.1)
        still, last = len(speaker.sound_packets), speaker.sound_packets[-1]
        told = speaker.named('FLUSH')[0][0]['rtp-info']
        self.assertEqual(told, f'seq={last["sequence"] + 1};rtptime={last["sample"] + am.SOUND_FRAME}')
        time.sleep(0.4)
        self.assertEqual(len(speaker.sound_packets), still)
        player.tell('seek', 20.0)
        player.tell('play')
        self.wait(lambda: len(speaker.sound_packets) > still + 5)
        again = speaker.sound_packets[still]
        self.assertEqual(again['pcm'], source[20 * 176400:][:am.SOUND_FRAME_BYTES])
        self.assertEqual(len(speaker.named('FLUSH')), 1)            # one that is paused holds nothing
        self.assertEqual((again['kind'][1], again['sample']), (0xe0, last['sample'] + am.SOUND_FRAME))
        self.assertEqual([sync['sample'] for sync in speaker.sound_syncs if sync['first']],
                         [sound.FIRST_SAMPLE, again['sample']])
        self.wait(lambda: player.events[-1].get('position', 0) > 20.2)
        for nonsense in ('', '7', '{}', '{"do":"volume","value":"loud"}', '{"do":"seek","value":1e999}'):
            player.proc.stdin.write(nonsense + '\n')
        player.proc.stdin.flush()
        self.wait(lambda: player.events[-1].get('position', 0) > 21)

    def test_a_packet_a_speaker_missed_is_sent_again(self):
        path = self.folder / 'tone.wav'
        source = tone(path, 1.0)
        speaker = self.speaker(lose=(am.SOUND_FIRST_SEQUENCE + 20, am.SOUND_FIRST_SEQUENCE + 21))
        self.assertEqual(self.player(speaker, source=str(path)).finish(), {'event': 'ended'})
        self.assertEqual(sum(packet['again'] for packet in speaker.sound_packets), 2)
        self.assertEqual(self.heard(speaker)[:len(source)], source)

    def test_an_airplay_2_speaker_that_takes_none_of_it_is_asked_as_a_classic_one(self):
        path = self.folder / 'tone.wav'
        source = tone(path, 0.5)
        both, classic = self.speaker(clock='PTP'), self.speaker(StandInClassic)
        self.played_whole(classic, self.player(both, classic, source=str(path)), source)
        self.assertEqual(self.player(both, source=str(path)).finish()['code'], 'unavailable')

    def test_a_password_is_asked_for_once(self):
        path = self.folder / 'tone.wav'
        source = tone(path, 0.5)
        homepod = self.speaker(code='open sesame')
        mac = self.speaker(features=MAC_FEATURES, code='open sesame', password='open sesame')   # asks both ways
        homepod.status = mac.status = 0x284
        speakers = {
            'HomePod': homepod,
            'Mac': mac,
            'asked once paired': self.speaker(features=SONOS_FEATURES, password='open sesame'),
            'classic': self.speaker(StandInClassic, password='open sesame'),
            'the first AirPort Express': self.speaker(StandInClassic, password='open sesame', capitals=True),
        }

        def player(speaker, **more) -> Player:
            return self.player(**{'classic' if isinstance(speaker, StandInClassic) else 'speaker': speaker},
                               source=str(path), **more)
        for name, speaker in speakers.items():
            with self.subTest(name):
                for more in ({}, {'password': 'open says me'}):
                    turned_away = player(speaker, **more)
                    self.assertEqual(turned_away.finish()['code'], 'password')
                    self.assertEqual(turned_away.named('known'), [])
                right = player(speaker, password='open sesame')
                self.played_whole(speaker, right, source)
                self.assertNotIn('sesame', str(right.events))
                known = {what: right.named('known')[0].get(what) for what in ('identity', 'digest')}
                self.assertEqual([what for what, value in known.items() if value],
                                 ['identity'] if speaker is homepod else ['identity', 'digest'] if speaker is mac else ['digest'])
                speaker.sound_packets.clear()
                speaker._sound_heard.clear()
                later = player(speaker, **known)
                self.assertEqual(later.finish(), {'event': 'ended'})
                self.assertEqual(self.heard(speaker)[:len(source)], source)
                self.assertEqual(later.named('known'), [])
                if speaker is homepod:                              # and no longer the one it had
                    speaker.code = 'another'
                    speaker.controllers.clear()
                else:
                    speaker.password = 'another'
                    if speaker is mac:
                        speaker.cast_allowed = False                # nobody is asked before it is right
                self.assertEqual(player(speaker, **known).finish()['code'], 'password')

    def test_a_password_is_kept_though_the_cast_was_not_accepted(self):
        mac = self.speaker(features=MAC_FEATURES, code='open sesame', password='open sesame')
        mac.status, mac.cast_allowed = 0x284, None

        def say_no():
            # The person is asked once the password was right, however long that took.
            mac.asked_to_cast.wait(20)
            time.sleep(am.PERMISSION_AFTER + 0.7)
            mac.cast_allowed = False
        threading.Thread(target=say_no, daemon=True).start()
        path = self.folder / 'tone.wav'
        tone(path, 0.5)
        player = self.player(mac, source=str(path), password='open sesame')
        self.assertEqual(player.finish()['code'], 'declined')
        self.assertEqual([event['event'] for event in player.events], ['waiting', 'known', 'error'])

    def test_reasons(self):
        path = self.folder / 'tone.wav'
        tone(path, 0.5)
        shut = self.speaker()
        shut._pair_setup = lambda body: (470, b'', '')
        no_classic = self.speaker(StandInClassic, answers={'ANNOUNCE': 406})
        cases = [(self.player(classic=self.speaker(StandInClassic, answers={method: answer}), source=str(path)), code)
                 for method, answer, code in (('ANNOUNCE', 401, 'unavailable'), ('ANNOUNCE', 453, 'busy'),
                                              ('SETUP', 453, 'busy'), ('RECORD', 403, 'declined'),
                                              ('ANNOUNCE', 406, 'unavailable'))]
        cases += [(self.player(shut, source=str(path)), 'home'),
                  (self.player(shut, no_classic, source=str(path)), 'home')]
        for player, code in cases:
            said = player.finish()
            self.assertEqual((said['event'], said['code']), ('error', code))
        silent = self.folder / 'silent.mp4'
        subprocess.run(['ffmpeg', '-v', 'error', '-f', 'lavfi', '-i', 'color=red:size=64x64:duration=1', str(silent)], check=True)
        self.assertEqual(self.player(self.speaker(), source=str(silent)).finish()['message'],
                         'This has no sound that can be played.')

    def test_a_speaker_that_names_a_port_that_cannot_be(self):
        path = self.folder / 'tone.wav'
        tone(path, 0.5)
        for named in ('events', 'sound'):
            said = self.player(self.speaker(WrongPorts, named=named, features=HOMEPOD_FEATURES),
                               source=str(path)).finish()
            self.assertEqual((said['event'], said['message']), ('error', sound.SPEAKER_REFUSED), named)

    def test_a_speaker_that_goes_away(self):
        path = self.folder / 'tone.wav'
        tone(path, 20.0)
        speaker = self.speaker(StandInClassic)
        player = self.player(classic=speaker, source=str(path))
        self.wait(lambda: len(speaker.sound_packets) > 20)
        speaker.hang_up()
        self.assertEqual(player.finish(5.0)['message'], 'The speaker ended the session.')


class ServiceTests(SpeakerTests):
    """The same through the casting service."""
    for _name in [name for name in vars(SpeakerTests) if name.startswith('test_')]:
        locals()[_name] = None

    def setUp(self):
        super().setUp()
        self.service = casting.CastingService(enabled=True, runtime_dir=self.folder / 'cast', start_socket=False)
        self.service.pairings = casting.PairingStore(self.folder / 'pairings.json')     # and nobody's own
        self.addCleanup(self.service.shutdown)
        process = proto.MirroringProcess

        def listening(config, **options):       # to a program, in place of this computer's sound
            return process({**config, 'soundCommand': sound_command(self.folder / 'log')}, **options)
        proto.MirroringProcess = listening
        self.addCleanup(setattr, proto, 'MirroringProcess', process)

    def add(self, speaker, name: str = 'Kitchen', **options) -> None:
        classic = isinstance(speaker, StandInClassic)
        features = 0 if classic else speaker.features
        self.service.register_targets([proto.CastTarget(
            id='speaker-1', name=name, protocol='airplay2', host='127.0.0.1', port=speaker.port,
            transport='raop' if classic else 'lan', features=features,
            supports_video=not classic and proto.takes_pictures(features), **options)])

    def state(self) -> str:
        return self.service.snapshot()['session']['state']

    def test_a_screen_cast_to_a_speaker_is_its_sound(self):
        for speaker in (self.speaker(), self.speaker(StandInClassic)):
            self.add(speaker)
            self.assertTrue(self.service.start_screen_cast('speaker-1', source_mode='screen', include_audio=False))
            self.wait(lambda: self.state() == 'casting')
            snapshot = self.service.snapshot()
            self.assertEqual(snapshot['note'], 'Kitchen plays sound only, so it gets what plays on this computer.')
            self.assertEqual(snapshot['session']['sourceMode'], 'audio')
            self.wait(lambda: len(speaker.sound_packets) > 30)
            heard = self.heard(speaker)
            self.assertEqual(heard, sound_samples(0, len(heard) // 4))
            self.service.media_control('volume', 50)
            self.wait(lambda: '-15.000000' in str(getattr(speaker, 'asked' if isinstance(speaker, StandInClassic)
                                                          else 'volume_requests')))
            self.service.stop()
            self.assertTrue(speaker.torn_down.wait(3.0))
            self.assertEqual((self.state(), self.service.error), ('idle', ''))

    def test_a_file_plays_to_its_end_and_a_photo_is_refused(self):
        path = self.folder / 'tone.wav'
        tone(path, 1.0)
        speaker = self.speaker()
        self.add(speaker)
        self.service.start_media_cast('speaker-1', str(path), content_type='audio/wav')
        self.wait(lambda: self.state() == 'casting')
        self.assertEqual(self.service.snapshot()['session']['volume'], 25)
        self.wait(lambda: self.state() == 'idle')
        self.assertEqual(self.service.error, '')
        self.service.start_media_cast('speaker-1', str(path), content_type='image/jpeg')
        self.wait(lambda: self.service.error)
        self.assertEqual(self.service.error, 'Kitchen plays sound only and cannot show a photo.')

    def test_a_mac_is_sent_sound_as_a_speaker_once_it_is_accepted(self):
        mac = self.speaker(features=MAC_FEATURES)
        mac.cast_allowed = None
        self.add(mac, 'Studio Mac')
        self.service.start_screen_cast('speaker-1', source_mode='audio')
        self.wait(lambda: self.service.snapshot()['session'].get('hint'))
        mac.cast_allowed = True
        self.wait(lambda: self.state() == 'casting')
        self.wait(lambda: len(mac.sound_packets) > 10)
        self.assertEqual(mac.picture, {})

    def test_a_speaker_that_never_answers_is_let_go_of(self):
        speaker = self.speaker()
        speaker.cast_allowed = None
        self.add(speaker)
        self.service.start_screen_cast('speaker-1', source_mode='audio')
        self.assertTrue(speaker.asked_to_cast.wait(5.0))
        began = time.monotonic()
        self.service.stop()
        self.wait(lambda: self.state() == 'idle', 2.0)
        self.assertLess(time.monotonic() - began, 2.0)
        self.assertEqual(self.service.error, '')

    def test_a_password_is_typed_here(self):
        homepod = self.speaker(code='open sesame')
        homepod.status = 0x84
        for speaker in (homepod, self.speaker(StandInClassic, password='open sesame')):
            self.add(speaker)
            self.service.pairings.delete('speaker-1')

            def asked() -> dict:
                self.wait(lambda: self.service.snapshot()['pairingRequest'] or self.service.error)
                self.assertEqual(self.service.error, '')
                self.assertEqual(self.service.snapshot()['session']['status'], 'Waiting for its password')
                return self.service.snapshot()['pairingRequest']

            self.service.start_screen_cast('speaker-1', source_mode='audio')
            request = asked()
            self.assertEqual((request['kind'], request['deviceName'], request['wrong']), ('password', 'Kitchen', False))
            self.service.reply_pairing(request['id'], True, 'open says me')
            self.wait(lambda: (self.service.snapshot()['pairingRequest'] or request)['id'] != request['id'])
            request = asked()
            self.assertTrue(request['wrong'])
            self.service.reply_pairing(request['id'], False)
            self.wait(lambda: self.state() == 'idle')
            self.assertEqual((self.service.error, self.service.pairings.paired_ids()), ('', set()))

            self.service.start_screen_cast('speaker-1', source_mode='audio')
            self.service.reply_pairing(asked()['id'], True, 'open sesame')
            self.wait(lambda: self.state() == 'casting')
            self.wait(lambda: len(speaker.sound_packets) > 10)
            self.assertEqual(self.service.pairings.paired_ids(), {'speaker-1'})
            kept = self.folder / 'pairings.json'
            self.assertEqual((kept.stat().st_mode & 0o777, 'sesame' in kept.read_text()), (0o600, False))
            self.service.stop()
            self.assertTrue(speaker.torn_down.wait(3.0))
            self.service.start_screen_cast('speaker-1', source_mode='audio')    # which it gives way to from now on
            self.wait(lambda: self.state() == 'casting')
            self.assertIsNone(self.service.snapshot()['pairingRequest'])
            self.service.stop()
            self.wait(lambda: self.state() == 'idle')

    def test_what_is_said_when_it_does_not_play(self):
        for answer, words in ((453, 'is playing something else'), (406, 'does not take sound from this computer')):
            self.add(self.speaker(StandInClassic, answers={'ANNOUNCE': answer}))
            self.service.start_screen_cast('speaker-1', source_mode='audio')
            self.wait(lambda: self.service.error)
            self.assertIn('Kitchen ' + words, self.service.error)
        speaker = self.speaker(StandInClassic)
        self.add(speaker)
        self.service.start_screen_cast('speaker-1', source_mode='audio')
        self.wait(lambda: self.state() == 'casting')
        speaker.hang_up()
        self.wait(lambda: self.state() == 'idle')
        self.assertEqual(self.service.error, 'Kitchen ended the session.')


def shairport_check(kind: str) -> None:
    """Play a file on the real Shairport Sync and compare what it would have
    played aloud: every sample, two seconds behind, and nothing twice. `kind` is
    `plain` or `sealed` for Ubuntu's classic build and `airplay2` for the other,
    which keeps time by PTP alone, so it pairs and is then asked as a classic one.
    The last two are protected by a password, which is proved once and then kept.
    Then pause, go elsewhere and play again."""
    folder = Path(tempfile.mkdtemp())
    source = tone(folder / 'tone.wav', 4.0)
    os.makedirs('/run/dbus', exist_ok=True)
    subprocess.run(['dbus-daemon', '--system', '--fork'], check=True)
    subprocess.run(['avahi-daemon', '-D', '--no-drop-root', '--no-chroot'], check=True)
    newer = kind == 'airplay2'
    running = [subprocess.Popen(['nqptp'])] if newer else []
    guarded = kind != 'plain'
    (folder / 'config').write_text('general = { ' + ('password = "open sesame"; ' if guarded else '') +
                                   'ignore_volume_control = "yes"; '
                                   'audio_backend_buffer_desired_length_in_seconds = 0.15; };')
    log = open(folder / 'log', 'w')
    speaker = subprocess.Popen(['shairport-sync-airplay2' if newer else 'shairport-sync', '-c', str(folder / 'config'),
                                '-a', 'Kitchen', '-vv', '-u', '-o', 'stdout'], stdout=subprocess.PIPE, stderr=log)
    running.append(speaker)
    heard = bytearray()
    threading.Thread(target=lambda: [heard.extend(piece) for piece in iter(lambda: speaker.stdout.read1(65536), b'')],
                     daemon=True).start()

    def samples() -> bytes:
        swapped = array.array('h', bytes(heard[:len(heard) // 4 * 4]))
        swapped.byteswap()
        return swapped.tobytes()

    def wait(condition, timeout: float = 20.0) -> None:
        end = time.monotonic() + timeout
        while not condition():
            if time.monotonic() > end:
                raise AssertionError((player.events[-3:] if player else 'Shairport Sync did not start') and
                                     (folder / 'log').read_text()[-3000:])
            time.sleep(0.05)
    port, player = 7000 if newer else 5000, None

    def listening() -> bool:
        try:
            socket.create_connection(('127.0.0.1', port), 0.2).close()
            return True
        except OSError:
            return False
    try:
        wait(listening)                         # which takes ten seconds without a network
        where = {'port': port if newer else 0, 'classicPort': port, 'source': str(folder / 'tone.wav'),
                 'txt': {'et': '1' if kind == 'sealed' else '0,1'}}
        if guarded:
            for more in ({}, {'password': 'sesame'}):
                player = Player(**where, **more)
                assert player.finish(15.0)['code'] == 'password', player.events
        player = Player(**where, password='open sesame' if guarded else '')
        assert player.finish(15.0) == {'event': 'ended'}, player.events
        if guarded:
            where['digest'] = player.named('known')[0]['digest']
        time.sleep(0.5)
        # It starts to play silence when the first packet comes, then the file, in one piece. Of its own
        # accord it mutes the first nine packets it plays.
        muted = 9 * am.SOUND_FRAME_BYTES
        lead = samples().find(source[muted:muted + 4000]) - muted
        assert lead >= 0 and samples()[lead + muted:lead + len(source)] == source[muted:], 'Samples were lost'
        assert abs(lead / 176400 - sound.DELAY_SECONDS) < 0.25, lead / 176400
        said = (folder / 'log').read_text()
        assert ('NTP setup from' in said) == newer, 'It was not asked as an AirPlay 2 speaker first'

        heard.clear()
        player = Player(**where)
        wait(lambda: player.named('media') and player.named('media')[-1]['position'] > 0.4)
        player.tell('pause')
        wait(lambda: player.named('media')[-1]['playerState'] == 'PAUSED')
        after = int(player.named('media')[-1]['position'] * am.SOUND_RATE) * 4
        player.tell('seek', 3.0)
        player.tell('play')
        assert player.finish(15.0) == {'event': 'ended'}, player.events
        time.sleep(0.5)
        played = samples()
        rest = source[3 * 176400:]
        at = played.find(rest[muted:muted + 4000])
        assert at >= 0 and played[at:at + len(rest) - muted] == rest[muted:], 'Not what follows where it was sent'
        on = next(n for n in range(0, len(source), 7056) if played.find(source[after + n:after + n + 4000]) < 0) / 176400
        assert on < 0.3, f'It played on for {on} s after it was paused'
    finally:
        if player:
            player.stop()
        for proc in running:
            proc.terminate()
        shutil.copy(folder / 'log', f'/out/shairport-{kind}.log')


if __name__ == '__main__':
    if sys.argv[1:2] == ['shairport']:
        shairport_check(sys.argv[2])
        print(f'AIRPLAY SOUND TO SHAIRPORT SYNC ({sys.argv[2]}) PASSED')
    else:
        unittest.main()
