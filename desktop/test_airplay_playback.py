# SPDX-License-Identifier: GPL-2.0-or-later
"""AirPlay playback against a stand-in receiver with a player, on this machine alone."""
from __future__ import annotations

import json
from pathlib import Path
import subprocess
import tempfile
import threading
import time
import unittest
from urllib.request import Request, urlopen

import testenv
testenv.isolate()

import airplay_mirroring as am
import airplay_playback as ap
import casting
import casting_protocols as proto
from test_airplay_mirroring import MAC_FEATURES, StandInTelevision


def at(seconds: float) -> dict:
    return {'value': round(seconds * 600), 'timescale': 600, 'flags': 1, 'epoch': 0}


UNKNOWN = {'value': 0, 'timescale': 0, 'flags': 17, 'epoch': 0}     # how long a live stream is


class PlaybackTests(unittest.TestCase):
    def receiver(self, **options) -> tuple[StandInTelevision, dict]:
        options.setdefault('plays', True)
        options.setdefault('code', '4826')
        receiver = StandInTelevision(features=MAC_FEATURES, **options)
        self.addCleanup(receiver.close)
        identity = am.new_identity()
        receiver.knows(identity)
        return receiver, {**identity, 'accessory_ltpk': receiver.identity_key}

    def playback(self, receiver, identity, **options) -> ap.Playback:
        self.events: list[dict] = []
        playback = ap.Playback('127.0.0.1', receiver.port, identity, on_event=self.events.append, **options)
        self.addCleanup(playback.stop)
        return playback

    def wait(self, condition, timeout: float = 5.0) -> None:
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline and not condition():
            time.sleep(0.01)
        self.assertTrue(condition())

    def test_times(self):
        self.assertEqual(ap.seconds_of(ap.moment(12.5)), 12.5)
        self.assertEqual(ap.seconds_of(ap.moment(-1)), 0.0)
        for value in (UNKNOWN, {}, None, 7, {**at(1), 'flags': 0}, {**at(1), 'flags': 5}):
            self.assertIsNone(ap.seconds_of(value), value)

    def test_a_video_is_played_and_followed(self):
        receiver, identity = self.receiver()
        playback = self.playback(receiver, identity)
        playback.open()
        self.assertEqual(receiver.stream['clientTypeUUID'], ap.PLAYBACK_CLIENT)
        self.assertNotIn('isScreenMirroringSession', receiver.session)
        self.assertEqual(receiver.session['deviceID'], am.sender_id())
        self.wait(lambda: receiver.reports is not None)
        playback.play('http://192.0.2.1/film.mp4', 30.0)
        inserted, started = receiver.player[:2]
        item = inserted['item']['uuid']
        self.assertEqual(inserted, {'type': 'insertPlayQueueItem', 'item': {
            'uuid': item, 'Content-Location': 'http://192.0.2.1/film.mp4', 'Start-Position': ap.moment(30.0)}})
        self.assertEqual(started, {'type': 'setRate', 'rate': 1.0})

        # What it says about itself, and what is asked for between.
        receiver.report(type='notification', name='readyToPlay', item={'uuid': item})
        receiver.report(type='playbackState', name='playing', item={'uuid': item},
                        params={'position': at(30), 'duration': at(120), 'rate': 1.0})
        self.wait(lambda: self.events)
        self.assertEqual(self.events[0]['playerState'], 'PLAYING')
        self.assertAlmostEqual(self.events[0]['position'], 30.0, delta=0.1)
        time.sleep(0.3)
        self.assertAlmostEqual(playback.position(), 30.3, delta=0.15)
        self.wait(lambda: [said for said in receiver.player if said['type'] == 'playbackInfo'])
        self.assertGreaterEqual(receiver.feedback, 1)
        receiver.report(type='playbackInfo', kind='response', messageID=1,
                        info={'position': at(50), 'duration': at(120), 'playbackState': 'playing', 'rate': 1.0})
        self.wait(lambda: playback.position() >= 50.0)
        receiver.report(type='playbackInfo', kind='response', messageID=2,
                        info={'position': UNKNOWN, 'duration': UNKNOWN, 'playbackState': 'stopped'})     # between items

        playback.set_rate(0.0)
        playback.seek(80.0)
        self.assertEqual([said for said in receiver.player if said['type'] in ('setRate', 'seek')][1:],
                         [{'type': 'setRate', 'rate': 0.0},
                          {'type': 'seek', 'item': {'uuid': item}, 'time': ap.moment(80.0)}])
        receiver.report(type='playbackState', name='paused')
        self.wait(lambda: self.events[-1]['playerState'] == 'PAUSED')
        still = playback.position()
        time.sleep(0.2)
        self.assertEqual(playback.position(), still)
        self.assertAlmostEqual(still, 80.0, delta=0.5)
        playback.set_volume(-12.0, False)
        playback.set_volume(-144.0, True)
        self.assertEqual([said['value'] for said in receiver.player if said['type'] == 'setProperty'], [False, True])
        self.assertEqual(receiver.volume_requests, ['SET_PARAMETER volume: -12.000000'])

        receiver.report(type='playbackState', name='stopped', reason='ended')
        self.wait(lambda: playback.ended)
        self.wait(lambda: self.events[-1] == {'event': 'closed', 'failed': False})
        self.assertTrue(receiver.torn_down.wait(3.0))
        playback.stop()
        self.assertEqual(sum(event['event'] == 'closed' for event in self.events), 1)
        with self.assertRaises(am.AirPlayMirroringError):
            playback.set_rate(1.0)

    def test_a_video_that_never_plays_and_a_receiver_that_goes(self):
        receiver, identity = self.receiver()
        playback = self.playback(receiver, identity)
        playback.open()
        self.wait(lambda: receiver.reports is not None)
        playback.play('http://192.0.2.1/film.mp4')
        receiver.report(type='playbackState', name='loading')
        receiver.report(type='playbackState', name='stopped', reason='error')
        self.wait(lambda: self.events and self.events[-1] == {'event': 'closed', 'failed': True})

        receiver, identity = self.receiver()
        playback = self.playback(receiver, identity)
        playback.open()
        self.wait(lambda: receiver.reports is not None)
        receiver.close()
        self.wait(lambda: self.events and self.events[-1]['event'] == 'closed')

    def test_who_is_left_to_the_caller(self):
        receiver, identity = self.receiver(plays=False)
        with self.assertRaises(ap.PlaybackUnavailable):
            self.playback(receiver, identity).open()
        with self.assertRaises(am.PairingNeeded):
            self.playback(receiver, None).open()
        with self.assertRaises(am.PairingNeeded):
            self.playback(receiver, {**am.new_identity(), 'accessory_ltpk': receiver.identity_key}).open()

    def test_its_owner_is_waited_for(self):
        receiver, identity = self.receiver()
        receiver.cast_allowed = None
        asking = threading.Event()
        playback = self.playback(receiver, identity, waiting=asking.set)
        failed = []

        def opening():
            try:
                playback.open()
            except (am.AirPlayMirroringError, OSError) as err:
                failed.append(err)
        thread = threading.Thread(target=opening)
        thread.start()
        self.assertTrue(asking.wait(5.0))
        began = time.monotonic()
        playback.stop()
        thread.join(3.0)
        self.assertLess(time.monotonic() - began, 1.0)
        self.assertEqual(len(failed), 1)
        self.assertEqual(self.events, [])
        receiver.cast_allowed = False

        receiver, identity = self.receiver()
        receiver.cast_allowed = None
        threading.Timer(am.PERMISSION_AFTER + 0.5, lambda: setattr(receiver, 'cast_allowed', False)).start()
        with self.assertRaises(am.NotAccepted):
            self.playback(receiver, identity).open()


class ServiceTests(PlaybackTests):
    """The same through the casting service, as Watch and Files ask for it."""
    test_times = test_a_video_is_played_and_followed = test_a_video_that_never_plays_and_a_receiver_that_goes = None
    test_who_is_left_to_the_caller = test_its_owner_is_waited_for = None

    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name)
        self.service = casting.CastingService(enabled=True, runtime_dir=self.folder / 'cast', start_socket=False)
        self.service.pairings = casting.PairingStore(self.folder / 'pairings.json')     # and nobody's own
        self.addCleanup(self.service.shutdown)

    def mac(self, *, paired: bool = True, features: int = MAC_FEATURES, **options) -> StandInTelevision:
        receiver, identity = self.receiver(**options)
        self.service.register_targets([proto.CastTarget(
            id='mac-1', name='Studio Mac', protocol='airplay2', host='127.0.0.1', port=receiver.port,
            model='MacBookPro18,1', features=features)])
        self.service.pairings.delete('mac-1')
        if paired:
            self.service.pairings.set('mac-1', identity)
        return receiver

    def state(self) -> str:
        return self.service.snapshot()['session']['state']

    def asked_for(self, receiver) -> str:
        return next(said['item']['Content-Location'] for said in receiver.player if said['type'] == 'insertPlayQueueItem')

    def test_a_file_is_played_once_the_password_is_typed(self):
        film = self.folder / 'film.mp4'
        film.write_bytes(bytes(256))
        receiver = self.mac(paired=False, code='open sesame')
        receiver.status = 0x84
        self.service.start_media_cast('mac-1', str(film), content_type='video/mp4')
        self.wait(lambda: self.service.snapshot()['pairingRequest'] or self.service.error)
        request = self.service.snapshot()['pairingRequest']
        self.assertEqual(request['kind'], 'password')
        self.service.reply_pairing(request['id'], True, 'open sesame')
        self.wait(lambda: self.state() == 'casting', 10.0)
        self.assertTrue(self.asked_for(receiver))
        self.service.stop()
        self.service.start_media_cast('mac-1', str(film), content_type='video/mp4')
        self.wait(lambda: self.state() == 'casting', 10.0)
        self.assertIsNone(self.service.snapshot()['pairingRequest'])

    def test_a_file_is_played_once_the_code_is_typed_and_ends_by_itself(self):
        film = self.folder / 'film.mp4'
        film.write_bytes(bytes(range(256)) * 8)
        # One added by its address has announced nothing: what it is comes from asking it.
        receiver = self.mac(paired=False, features=0)
        self.assertTrue(self.service.start_media_cast('mac-1', str(film), content_type='video/mp4', start_seconds=5.0))
        self.wait(lambda: self.service.snapshot()['pairingRequest'] or self.service.error)
        self.service.reply_pairing(self.service.snapshot()['pairingRequest']['id'], True, '4826')
        self.wait(lambda: self.state() == 'casting', 10.0)
        with urlopen(Request(self.asked_for(receiver), headers={'Range': 'bytes=0-1'})) as reply:
            self.assertEqual((reply.status, reply.read()), (206, b'\x00\x01'))
        self.assertNotIn('POST /play', receiver.requests)
        self.wait(lambda: receiver.reports is not None)
        receiver.report(type='playbackState', name='playing', params={'position': at(5), 'duration': at(60)})
        self.wait(lambda: self.service._session_info.get('position', 0) >= 5)
        self.service.media_control('pause')
        self.service.media_control('seek', 20.0)
        self.service.media_control('volume', 50)
        self.wait(lambda: receiver.player and any(said['type'] == 'setProperty' for said in receiver.player))
        self.assertEqual([said['type'] for said in receiver.player if said['type'] != 'playbackInfo'],
                         ['insertPlayQueueItem', 'setRate', 'setRate', 'seek', 'setProperty'])
        self.assertEqual(self.service.error, '')
        receiver.report(type='playbackState', name='stopped', reason='ended')
        self.wait(lambda: self.state() == 'idle')
        self.assertEqual(self.service.error, '')

        # The next has no code, and says when it cannot be played.
        receiver = self.mac()
        self.service.start_media_cast('mac-1', str(film), content_type='video/mp4')
        self.wait(lambda: self.state() == 'casting', 10.0)
        self.wait(lambda: receiver.reports is not None)
        receiver.report(type='playbackState', name='stopped', reason='error')
        self.wait(lambda: self.state() == 'idle')
        self.assertEqual((self.service.error, self.service.error_target), ('Studio Mac could not play this.', 'mac-1'))

    def test_a_mac_that_wants_no_code_is_not_paired_with(self):
        receiver = self.mac(paired=False, code=None)
        film = self.folder / 'film.mp4'
        film.write_bytes(b'film')
        self.service.start_media_cast('mac-1', str(film), content_type='video/mp4')
        self.wait(lambda: self.state() == 'casting', 10.0)
        self.assertEqual(self.service.pairings.paired_ids(), set())
        self.assertNotIn('POST /pair-pin-start', receiver.requests)
        self.assertEqual(len(receiver.player), 2)

    def test_a_photo_is_shown_as_a_video_that_stands_still(self):
        photo = self.folder / 'photo.jpg'
        subprocess.run(['ffmpeg', '-v', 'error', '-f', 'lavfi', '-i', 'color=red:size=3001x2001', '-frames:v', '1', str(photo)],
                       check=True)
        receiver = self.mac()
        self.service.start_media_cast('mac-1', str(photo), content_type='image/jpeg')
        self.wait(lambda: self.state() == 'casting', 15.0)
        self.assertEqual([said.get('rate') for said in receiver.player if said['type'] == 'setRate'], [1.0, 0.0])
        found = json.loads(subprocess.check_output(['ffprobe', '-v', 'error', '-show_streams', '-of', 'json',
                                                    self.asked_for(receiver)]))['streams'][0]
        self.assertEqual((found['codec_name'], found['pix_fmt']), ('h264', 'yuv420p'))
        self.assertLessEqual(found['width'], 1920)
        self.assertAlmostEqual(found['width'] / found['height'], 1.5, delta=0.01)
        self.service.stop()
        self.wait(lambda: not list((self.folder / 'cast').glob('still-*')))

        broken = self.folder / 'broken.jpg'
        broken.write_bytes(b'JPEG')
        self.service.start_media_cast('mac-1', str(broken), content_type='image/jpeg')
        self.wait(lambda: self.service.error, 10.0)
        self.assertEqual(self.service.error, 'That photo could not be read.')

    def test_its_owner_is_asked_for_and_may_say_no(self):
        film = self.folder / 'film.mp4'
        film.write_bytes(b'film')
        receiver = self.mac()
        receiver.cast_allowed = None
        self.service.start_media_cast('mac-1', str(film), content_type='video/mp4')
        self.wait(lambda: self.service.snapshot()['session'].get('hint'))
        self.assertEqual(self.service.snapshot()['note'], 'Studio Mac is asking whether to allow this computer. Accept it there.')
        receiver.cast_allowed = False
        self.wait(lambda: self.state() == 'idle')
        self.assertEqual(self.service.error, 'This computer was not accepted on Studio Mac. Try again, and accept it there.')
        self.assertEqual(self.service.pairings.paired_ids(), {'mac-1'})


if __name__ == '__main__':
    unittest.main()
