# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit and Cairo rendering tests for desktop/media_keys.py."""
from __future__ import annotations

import json
import os
from pathlib import Path
import socket
import sys
import tempfile
import types
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate()

import live_values
import media_keys
import power


def _write(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding='utf-8')


class _FakeSettings:
    def __init__(self, data=None):
        self.data = data if data is not None else {}
        self.live = live_values.LiveValues(later=mock.Mock(return_value=1), cancel=mock.Mock())
        self.channel = None
        self.shown_pages: list[int] = []
        self.refreshed = 0
        self.published = 0

    def publish_media(self):
        self.published += 1

    def show(self, page=0):
        self.shown_pages.append(page)

    def refresh_once(self):
        self.refreshed += 1
        return False

    def publish(self):
        self.published += 1


class _FakeDesktop:
    def __init__(self, settings):
        self.settings = settings


class _FakeOsd:
    def __init__(self):
        self.history: list[media_keys.OsdState] = []
        self.shutdown_called = False

    def show(self, state: media_keys.OsdState):
        self.history.append(state)

    def shutdown(self):
        self.shutdown_called = True


class MediaKeyStepTests(unittest.TestCase):
    def test_step_volume_unmutes_on_raise_and_preserves_mute_on_lower(self):
        self.assertEqual(media_keys.step_volume(50, False, 5), (55, False))
        self.assertEqual(media_keys.step_volume(98, False, 5), (100, False))
        self.assertEqual(media_keys.step_volume(3, False, -5), (0, False))
        # Raising while muted unmutes and raises.
        self.assertEqual(media_keys.step_volume(40, True, 5), (45, False))
        self.assertEqual(media_keys.step_volume(0, True, 5), (5, False))
        # Lowering while muted stays muted.
        self.assertEqual(media_keys.step_volume(40, True, -5), (35, True))

    def test_step_brightness_clamps_and_moves_coarse_hardware(self):
        self.assertEqual(media_keys.step_brightness(50, 5, maximum=1000), 55)
        self.assertEqual(media_keys.step_brightness(4, -5, maximum=1000), 1)
        self.assertEqual(media_keys.step_brightness(98, 5, maximum=1000), 100)
        # Coarse backlight (max_brightness=10) steps by at least 10% for normal press.
        self.assertEqual(media_keys.step_brightness(20, 5, maximum=10), 30)
        self.assertEqual(media_keys.step_brightness(20, -5, maximum=10), 10)
        # Fine step still moves by 1%.
        self.assertEqual(media_keys.step_brightness(20, 1, maximum=10), 21)

    def test_step_kbd_backlight_discrete_and_continuous(self):
        # 2-step ThinkPad keyboard backlight (0, 1, 2 -> 0%, 50%, 100%).
        pct, rem = media_keys.step_kbd_backlight(0, 0, 2, 'up', 100)
        self.assertEqual((pct, rem), (50, 50))
        pct, rem = media_keys.step_kbd_backlight(50, 1, 2, 'up', rem)
        self.assertEqual((pct, rem), (100, 100))
        pct, rem = media_keys.step_kbd_backlight(100, 2, 2, 'down', rem)
        self.assertEqual((pct, rem), (50, 50))
        pct, rem = media_keys.step_kbd_backlight(50, 1, 2, 'toggle', rem)
        self.assertEqual((pct, rem), (0, 50))
        pct, rem = media_keys.step_kbd_backlight(0, 0, 2, 'toggle', rem)
        self.assertEqual((pct, rem), (50, 50))

        # Continuous backlight (max=255) steps by 10%.
        pct, rem = media_keys.step_kbd_backlight(30, 77, 255, 'up', 100)
        self.assertEqual((pct, rem), (40, 40))

    def test_pinned_player_and_track_identity(self):
        import now_playing
        client = media_keys.MprisController(bus_getter=lambda: object())
        client._call = mock.Mock()
        props = dict(CanSeek=True, Position=0, CanPlay=False,
                     Metadata={'mpris:trackid': '/track/one', 'mpris:length': 25000000})
        first = dict(can_control=True, status='Paused', owner=':1.12', identity='Browser',
                     title='Song', artist='Singer', capabilities=props)
        second = dict(first, owner=':1.15', status='Playing')
        players = [first, second]
        self.assertIs(client.choose(players), second)
        self.assertTrue(now_playing.perform(client, players, dict(action='select', owner=':1.12')))
        self.assertIs(client.choose(players), first)
        seek = dict(action='seek', track='/track/one', owner=':1.12', value=6)
        self.assertFalse(now_playing.perform(client, players, dict(seek, action='toggle')))
        self.assertFalse(now_playing.perform(client, players, dict(seek, value=26)))
        self.assertFalse(now_playing.perform(client, players, dict(seek, track='/track/two')))
        self.assertFalse(now_playing.perform(client, [second], seek))
        client._call.assert_not_called()
        self.assertTrue(now_playing.perform(client, players, seek))
        self.assertEqual(client._call.call_args.args[-1].unpack(), ('/track/one', 6000000))
        client.discover_players = mock.Mock(return_value=[second])
        client._call.reset_mock()
        client.control('media-play-pause')
        client._call.assert_not_called()
        self.assertIs(client.choose([second]), second)
        self.assertIsNone(client.pinned)
        self.assertFalse(now_playing.artwork('https://example.invalid/cover.png'))
        self.assertFalse(now_playing.artwork('file:///etc/passwd'))

    def test_cover_art_is_small_upright_and_whole(self):
        import base64
        import io
        import tempfile
        from PIL import Image
        import now_playing
        with tempfile.TemporaryDirectory() as folder, mock.patch.dict(os.environ, XDG_CACHE_HOME=folder):
            # Red over blue as a person sees it, stored lying on its side as a camera does.
            seen = Image.new('RGB', (400, 800), 'blue')
            seen.paste('red', (0, 0, 400, 400))
            exif = Image.Exif()
            exif[0x112] = 6
            cover = Path(folder)/'cover.jpg'
            seen.transpose(Image.Transpose.ROTATE_90).save(cover, exif=exif)
            shown = Image.open(io.BytesIO(base64.b64decode(now_playing.artwork(cover.as_uri()))))
            self.assertEqual(shown.size, (96, 192))
            self.assertGreater(shown.getpixel((48, 20))[0], 200)
            self.assertGreater(shown.getpixel((48, 170))[2], 200)
            cover.write_bytes(cover.read_bytes()[:900])
            self.assertEqual(now_playing.artwork(cover.as_uri()), '')

    def test_select_mpris_player_priority(self):
        players = [
            {'bus_name': 'org.mpris.MediaPlayer2.vlc', 'status': 'Stopped', 'can_control': True},
            {'bus_name': 'org.mpris.MediaPlayer2.firefox', 'status': 'Paused', 'can_control': True},
            {'bus_name': 'org.mpris.MediaPlayer2.spotify', 'status': 'Playing', 'can_control': True},
            {'bus_name': 'org.mpris.MediaPlayer2.locked', 'status': 'Playing', 'can_control': False},
        ]
        self.assertEqual(media_keys.select_mpris_player(players)['bus_name'], 'org.mpris.MediaPlayer2.spotify')
        # A stopped player cannot displace a paused session.
        players[2]['status'] = 'Paused'
        self.assertEqual(
            media_keys.select_mpris_player(players, preferred='org.mpris.MediaPlayer2.vlc')['bus_name'],
            'org.mpris.MediaPlayer2.firefox',
        )
        self.assertEqual(
            media_keys.select_mpris_player(players, preferred=None)['bus_name'],
            'org.mpris.MediaPlayer2.firefox',
        )
        self.assertIsNone(media_keys.select_mpris_player([players[3]]))

    def test_media_pause_never_resumes_or_retries(self):
        client = media_keys.MprisController(bus_getter=lambda: object())
        a = dict(bus_name='a', status='Playing', started=1)
        b = dict(bus_name='b', status='Playing', started=2)
        client.discover_players = lambda: [a, b]
        client._call = mock.Mock()
        client.control('media-pause')
        self.assertEqual(client._call.call_args.args[1::3], ('b', 'Pause'))
        b['status'] = a['status'] = 'Paused'
        client.control('media-pause')
        self.assertEqual(client._call.call_args.args[1::3], ('b', 'Pause'))
        b['capabilities'] = {'CanGoNext': False}
        client.control('media-next')
        self.assertEqual(client._call.call_count, 2)
        client._call.side_effect = RuntimeError()
        client.control('media-prev')
        self.assertEqual(client._call.call_count, 3)

    def test_format_mpris_subtitle(self):
        self.assertEqual(
            media_keys.format_mpris_subtitle({'title': 'Blue in Green', 'artist': 'Miles Davis', 'identity': 'Music'}),
            'Miles Davis — Blue in Green',
        )
        self.assertEqual(
            media_keys.format_mpris_subtitle({'title': 'Track 1', 'artist': '', 'identity': 'Music'}),
            'Track 1',
        )
        self.assertEqual(
            media_keys.format_mpris_subtitle({'title': '', 'artist': '', 'identity': 'Firefox'}),
            'Firefox',
        )


class MediaKeysControllerTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.sysfs = self.root / 'sys'
        self.runtime = self.root / 'runtime'
        self.sysfs.mkdir()
        self.runtime.mkdir()
        self.commands: list[tuple[str, ...]] = []
        self.seat_messages: list[bytes] = []

        self.settings = _FakeSettings({
            'volume': 50,
            'mute': False,
            'input_volume': 70,
            'input_mute': False,
            'sink': {
                'devices': [{'id': 'alsa_output.builtin', 'label': 'Speakers', 'volume': 50, 'mute': False}],
                'selected': {'id': 'alsa_output.builtin', 'label': 'Speakers', 'volume': 50, 'mute': False},
            },
            'source': {
                'devices': [{'id': 'alsa_input.mic', 'label': 'Built-in Mic', 'volume': 70, 'mute': False}],
                'selected': {'id': 'alsa_input.mic', 'label': 'Built-in Mic', 'volume': 70, 'mute': False},
            },
        })
        self.osd = _FakeOsd()

        # Run callbacks synchronously in unit tests by patching GLib to None on media_keys.
        self.enterContext(mock.patch.object(media_keys, 'GLib', None))

        def fake_audio(*args):
            self.commands.append(args)
            return ''

        self.ctrl = media_keys.MediaKeys(
            _FakeDesktop(self.settings),
            runtime=self.runtime,
            sysfs=self.sysfs,
            audio_enabled=True,
            power_enabled=True,
            audio_runner=fake_audio,
            seat_sender=self.seat_messages.append,
            osd=self.osd,
            state_file=self.root / 'state.json',
        )
        self.addCleanup(self.ctrl.shutdown)

    def test_locked_playback_privacy(self):
        (self.runtime / 'locked').touch()
        self.ctrl.playing.preference = self.root / 'disabled'
        self.ctrl.playing.preference.touch()
        with mock.patch.object(self.ctrl.mpris, 'control') as command:
            self.ctrl.handle('media-next')
            command.assert_not_called()
            self.ctrl.playing.preference.unlink()
            self.ctrl.handle('media-next')
            command.assert_called_once_with('media-next')
            self.assertFalse(self.osd.history)

    def test_volume_and_mute_actions_update_state_and_osd(self):
        self.assertTrue(self.ctrl.handle('volume-up'))
        self.assertEqual(self.settings.data['volume'], 55)
        self.assertFalse(self.settings.data['mute'])
        self.assertEqual(self.osd.history[-1].value_text, '55%')
        self.assertIn(('pactl', 'set-sink-volume', 'alsa_output.builtin', '55%'), self.commands)

        self.assertTrue(self.ctrl.handle('volume-up-fine'))
        self.assertEqual(self.settings.data['volume'], 56)

        self.assertTrue(self.ctrl.handle('volume-mute'))
        self.assertTrue(self.settings.data['mute'])
        self.assertEqual(self.osd.history[-1].value_text, 'Muted')
        self.assertTrue(self.osd.history[-1].muted)
        self.assertIn(('pactl', 'set-sink-mute', 'alsa_output.builtin', '1'), self.commands)

        # Raising volume while muted unmutes automatically.
        self.assertTrue(self.ctrl.handle('volume-up'))
        self.assertFalse(self.settings.data['mute'])
        self.assertEqual(self.settings.data['volume'], 61)
        self.assertIn(('pactl', 'set-sink-mute', 'alsa_output.builtin', '0'), self.commands)
        self.assertIn(('pactl', 'set-sink-volume', 'alsa_output.builtin', '61%'), self.commands)

        # State file was written cleanly.
        saved = json.loads((self.root / 'state.json').read_text(encoding='utf-8'))
        self.assertEqual(saved['action'], 'volume-up')
        self.assertEqual(saved['value_text'], '61%')

    def test_mic_mute_toggles_source(self):
        self.assertTrue(self.ctrl.handle('mic-mute'))
        self.assertTrue(self.settings.data['input_mute'])
        self.assertEqual(self.osd.history[-1].title, 'Microphone')
        self.assertEqual(self.osd.history[-1].value_text, 'Muted')
        self.assertIn(('pactl', 'set-source-mute', 'alsa_input.mic', '1'), self.commands)

        self.assertTrue(self.ctrl.handle('mic-mute'))
        self.assertFalse(self.settings.data['input_mute'])
        self.assertEqual(self.osd.history[-1].value_text, 'On')
        self.assertIn(('pactl', 'set-source-mute', 'alsa_input.mic', '0'), self.commands)

    def test_brightness_and_keyboard_backlight_via_seat_control(self):
        _write(self.sysfs / 'class/backlight/intel_backlight/brightness', '500\n')
        _write(self.sysfs / 'class/backlight/intel_backlight/max_brightness', '1000\n')
        _write(self.sysfs / 'class/leds/tpacpi::kbd_backlight/brightness', '1\n')
        _write(self.sysfs / 'class/leds/tpacpi::kbd_backlight/max_brightness', '2\n')

        self.assertTrue(self.ctrl.handle('brightness-up'))
        self.assertEqual(self.seat_messages[-1], b'brightness 55')
        self.assertEqual(self.osd.history[-1].title, 'Brightness')
        self.assertEqual(self.osd.history[-1].value_text, '55%')

        # A second press counts from 55, before the hardware has followed.
        def due():
            _, send, key = self.settings.live._later.call_args.args
            send(key)

        self.assertTrue(self.ctrl.handle('brightness-up'))
        self.assertEqual(self.osd.history[-1].value_text, '60%')
        self.assertTrue(self.ctrl.handle('brightness-down-fine'))
        due()
        self.assertEqual(self.seat_messages, [b'brightness 55', b'brightness 59'])

        # Keyboard backlight steps discretely on a 2-level LED.
        self.assertTrue(self.ctrl.handle('kbd-brightness-up'))
        self.assertEqual(self.seat_messages[-1], b'kbd-brightness 100')
        self.assertEqual(self.osd.history[-1].title, 'Keyboard')
        self.assertEqual(self.osd.history[-1].value_text, '100%')

        self.assertTrue(self.ctrl.handle('kbd-brightness-toggle'))
        due()
        self.assertEqual(self.seat_messages[-1], b'kbd-brightness 0')
        self.assertEqual(self.osd.history[-1].value_text, 'Off')

        self.assertTrue(self.ctrl.handle('kbd-brightness-toggle'))
        due()
        self.assertEqual(self.seat_messages[-1], b'kbd-brightness 100')

    def test_missing_backlight_does_not_send_seat_request(self):
        self.assertTrue(self.ctrl.handle('brightness-up'))
        self.assertEqual(self.seat_messages, [])
        self.assertTrue(self.osd.history[-1].muted)
        self.assertIn('backlight', self.osd.history[-1].subtitle.lower())

    def test_display_key_opens_displays_settings_page(self):
        self.assertTrue(self.ctrl.handle('display-settings'))
        self.assertEqual(self.settings.shown_pages, [media_keys.DISPLAYS_SETTINGS_PAGE])

    def test_invalid_action_rejected(self):
        self.assertFalse(self.ctrl.handle('rm -rf /'))
        self.assertEqual(self.osd.history, [])

    def test_socket_datagram_delivery(self):
        with socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM) as client:
            client.sendto(b'volume-down', str(self.ctrl.socket_path))
        self.ctrl._on_socket_readable(self.ctrl._sock.fileno(), 0)
        self.assertEqual(self.settings.data['volume'], 45)
        self.assertEqual(self.osd.history[-1].value_text, '45%')

    def test_read_kbd_backlight_ignores_other_leds(self):
        _write(self.sysfs / 'class/leds/input0::capslock/brightness', '1\n')
        _write(self.sysfs / 'class/leds/input0::capslock/max_brightness', '1\n')
        self.assertIsNone(power.read_kbd_backlight(self.sysfs))
        _write(self.sysfs / 'class/leds/dell::kbd_backlight/brightness', '2\n')
        _write(self.sysfs / 'class/leds/dell::kbd_backlight/max_brightness', '2\n')
        kbd = power.read_kbd_backlight(self.sysfs)
        self.assertEqual(kbd, {'device': 'dell::kbd_backlight', 'percent': 100, 'raw': 2, 'max': 2})


class PowerButtonTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.runtime = Path(self.tmp.name)
        self.now = 100.0
        self.seat_messages: list[bytes] = []
        self.settings = _FakeSettings()
        self.settings.power_manager = mock.Mock()
        self.desktop = _FakeDesktop(self.settings)
        self.desktop.layers = types.SimpleNamespace(sleeping=False, last_resume=None)
        self.osd = _FakeOsd()

    def _make(self, *, power_enabled=True):
        ctrl = media_keys.MediaKeys(
            self.desktop,
            runtime=self.runtime,
            audio_enabled=False,
            power_enabled=power_enabled,
            seat_sender=self.seat_messages.append,
            osd=self.osd,
            clock=lambda: self.now,
        )
        self.addCleanup(ctrl.shutdown)
        return ctrl

    def _set_tablet_mode(self, enabled: bool):
        _write(self.runtime / media_keys.TABLET_STATE_FILE, json.dumps({'tablet_mode': enabled}))

    def test_clamshell_and_missing_state_ignore_short_press(self):
        ctrl = self._make()
        self.assertTrue(ctrl.handle('power-button'))
        self._set_tablet_mode(False)
        self.assertTrue(ctrl.handle('power-button'))
        self.assertEqual(self.seat_messages, [])
        self.settings.power_manager.prepare_suspend.assert_not_called()
        self.assertEqual(self.osd.history, [])

    def test_tablet_mode_locks_and_suspends_with_cooldown(self):
        ctrl = self._make()
        self._set_tablet_mode(True)
        self.assertTrue(ctrl.handle('power-button'))
        self.assertEqual(self.seat_messages, [b'suspend'])
        self.settings.power_manager.prepare_suspend.assert_called_once()

        # Pressing again 1 second later is ignored.
        self.now += 1.0
        self.assertTrue(ctrl.handle('power-button'))
        self.assertEqual(self.seat_messages, [b'suspend'])

        # After the cooldown expires, a fresh press suspends again.
        self.now += media_keys.POWER_BUTTON_COOLDOWN_S
        self.assertTrue(ctrl.handle('power-button'))
        self.assertEqual(self.seat_messages, [b'suspend', b'suspend'])

    def test_wake_bounce_and_sleeping_state_are_ignored(self):
        ctrl = self._make()
        self._set_tablet_mode(True)
        self.desktop.layers.sleeping = True
        self.assertTrue(ctrl.handle('power-button'))
        self.assertEqual(self.seat_messages, [])

        # Just resumed from sleep: a stray power-button wake event does not re-suspend.
        self.desktop.layers.sleeping = False
        self.desktop.layers.last_resume = self.now
        self.now += 1.0
        self.assertTrue(ctrl.handle('power-button'))
        self.assertEqual(self.seat_messages, [])

        # Once past the wake cooldown, tapping power suspends normally.
        self.now += media_keys.POWER_BUTTON_COOLDOWN_S
        self.assertTrue(ctrl.handle('power-button'))
        self.assertEqual(self.seat_messages, [b'suspend'])

    def test_preview_session_never_suspends_host(self):
        ctrl = self._make(power_enabled=False)
        self._set_tablet_mode(True)
        self.assertTrue(ctrl.handle('power-button'))
        self.assertEqual(self.seat_messages, [])
        self.settings.power_manager.prepare_suspend.assert_not_called()


if __name__ == '__main__':
    unittest.main()
