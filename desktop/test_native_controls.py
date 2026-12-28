# SPDX-License-Identifier: GPL-2.0-or-later
"""Check the AppKit service boundary and isolated two-output pointer interaction."""
import os
from pathlib import Path
import subprocess
import time
import unittest
from unittest.mock import Mock, patch
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import live_values
from native_controls import NativeControls


class ControlTests(unittest.TestCase):
    def setUp(self):
        self.layers = Mock(sizes={'screen': (1280, 720)})
        self.controls = NativeControls(self.layers)
        self.desktop = self.layers.desktop
        self.desktop.layers = self.layers
        self.settings = self.desktop.settings
        self.mic = dict(id='mic', label='Studio microphone', volume=80, mute=False)
        self.settings.data = dict(source=dict(selected=self.mic, devices=[self.mic]),
                                  webcam=dict(devices=[dict(id='cam', label='Webcam')]))

    def indicator(self, key, button=1):
        return self.controls.dispatch(dict(kind='panelIndicator', key=key, button=button,
                                           x=1050, output='screen'))

    def test_status_notifier(self):
        item = Mock(menu_path='/Menu', only_menu=False, indicator=Mock())
        item.name = ':1.42'
        key = item.name + '/Item'
        self.desktop.tray.items = {key: item}
        self.indicator(key)
        self.indicator(key, 2)
        self.assertEqual([c.args for c in item.activate.call_args_list], [(1,), (2,)])
        self.assertEqual(self.indicator(key, 3), (item.name, '/Menu'))
        self.indicator(key, 5)
        method, args = item.send.call_args.args
        self.assertEqual((method, args.unpack()), ('Scroll', (-120, 'vertical')))
        item.only_menu = True
        self.assertEqual(self.indicator(key), (item.name, '/Menu'))
        item.indicator = None
        self.assertIsNone(self.indicator(key))
        self.desktop.tray.items.clear()
        self.assertIsNone(self.indicator(key))

    def test_shortcuts(self):
        self.indicator('sound', 4)
        self.settings.step_output_volume.assert_called_once_with(5)
        self.indicator('battery')
        self.settings.power_controls.native.assert_called_once()
        self.indicator('battery', 3)
        self.settings.show.assert_called_once_with(6)
        self.indicator('network', 3)
        self.settings.show.assert_called_with()
        self.indicator('capture')
        self.desktop.capture.on_trigger.assert_called_once_with()
        self.indicator('captureMic')
        self.desktop.capture.toggle_recording_mic_mute.assert_called_once_with()
        self.indicator('captureCam')
        self.desktop.capture.toggle_recording_webcam.assert_called_once_with()
        self.indicator('capturePause')
        self.desktop.capture.toggle_recording_pause.assert_called_once_with()

    def test_recording_presenter_indicators(self):
        cap = self.desktop.capture
        cap.indicators = []  # No GTK output surfaces in a native session.
        cap.state = 'recording'
        cap.countdown_left = 0
        cap.inputs = {'micAudio': 'usb_mic', 'webcam': {'device': 'testsrc2'}}
        cap.mic_indicator.return_value = (2, False, '', 'Mute recording microphone')
        cap.cam_indicator.return_value = (False, '', 'Hide webcam in recording')
        cap.pause_indicator.return_value = (False, '', 'Pause recording')
        cap.indicator.return_value = ('recording', '00:05', 'Stop recording')
        with patch('native_controls.recording_mic_icon', return_value='mic'), \
                patch('native_controls.recording_cam_icon', return_value='cam'), \
                patch('native_controls.recording_pause_icon', return_value='pause'), \
                patch('native_controls.camera_icon', return_value='stop'), \
                patch('native_controls.indicator', return_value={'key': 'stub'}):
            self.desktop.tray.items = {}
            self.desktop.clipboard = None
            icons = self.controls.indicators()
        keys = [item['key'] for item in icons if item['key'].startswith('capture')]
        self.assertEqual(keys, ['captureMic', 'captureCam', 'capturePause', 'capture'])

        # While paused, mic/cam hide cleanly and Pause switches to amber Resume beside Stop
        cap.state = 'paused'
        cap.pause_indicator.return_value = (True, 'Resume', 'Resume recording')
        cap.indicator.return_value = ('recording', '00:05 · Paused', 'Stop paused recording')
        with patch('native_controls.recording_pause_icon', return_value='resume'), \
                patch('native_controls.camera_icon', return_value='stop'), \
                patch('native_controls.indicator', return_value={'key': 'stub'}):
            icons = self.controls.indicators()
        keys = [item['key'] for item in icons if item['key'].startswith('capture')]
        self.assertEqual(keys, ['capturePause', 'capture'])
        self.assertEqual([i['text'] for i in icons if i['key'].startswith('capture')], ['Resume', '00:05 · Paused'])

    def test_private_content_switch_in_the_panel(self):
        cap = self.desktop.capture
        cap.state, cap.inputs = 'idle', {}
        self.desktop.tray.items = {}
        self.desktop.clipboard = None
        cap.demo.visible.return_value = frozenset()
        for can_show in (True, False):
            cap.demo.can_show.return_value = can_show
            self.assertEqual([i['key'] for i in self.controls.indicators()], ['showPrivate'] * can_show)
        self.indicator('showPrivate')
        cap.show_private.assert_called_once_with()
        cap.demo.visible.return_value = frozenset({'history'})
        cap.demo.shown_to = frozenset({'cast'})
        shown, = self.controls.indicators()
        self.assertEqual((shown['key'], shown['title']), ('demoMode', 'Private Content Shown · Hide'))
        cap.demo.shown_to = frozenset()
        reviewed, = self.controls.indicators()
        self.assertEqual(reviewed['title'], 'Demo Mode · Restore Privacy')
        self.indicator('demoMode')
        cap.restore_privacy.assert_called_once_with()

    def test_idle_indicators_omit_unified_quick_settings_items(self):
        self.desktop.tray.items = {}
        self.desktop.clipboard = None
        self.desktop.capture.state = 'idle'
        self.settings.casting_controls = Mock()
        self.settings.bluetooth = Mock()
        self.settings.network = Mock()
        self.settings.sound = Mock()
        self.settings.battery = Mock()
        icons = self.controls.indicators()
        keys = {item['key'] for item in icons}
        for omitted in ('cast', 'bluetooth', 'network', 'sound', 'battery', 'capture'):
            self.assertNotIn(omitted, keys)

    def test_network_provider_and_direct_fallback(self):
        self.settings.network_applet = Mock(menu_path='/Menu')
        self.settings.network_applet.name = ':1.111'
        self.assertEqual(self.indicator('network'), (':1.111', '/Menu'))
        self.settings.show.assert_not_called()
        self.settings.network_applet = None
        self.indicator('network')
        self.settings.show.assert_called_once_with()

    def test_now_playing_closes_panel_once(self):
        self.indicator('sound')
        event = dict(kind='mediaControls', serial=1, action='playing')
        self.controls.dispatch(event)
        self.controls.dispatch(event)
        self.desktop.media_keys.playing.show.assert_called_once_with()
        self.assertIsNone(self.controls.output)

    def test_media_edits_and_stale_devices(self):
        self.indicator('sound')
        kind, = self.layers.send.call_args.args
        self.assertEqual(kind, 'mediaControls')
        self.controls.tick()
        self.layers.send.assert_called_once()
        action = dict(kind=kind, serial=1, key='source', device='mic', action='volume', value=50)
        self.controls.dispatch(action)
        self.settings.set_media_volume.assert_called_once_with('source', 50)
        self.controls.dispatch(dict(action, value=145))
        self.settings.set_media_volume.assert_called_with('source', 145)
        self.controls.dispatch(dict(action, value=151))
        self.assertEqual(self.settings.set_media_volume.call_count, 2)
        self.controls.dispatch(dict(action, device='unknown'))
        self.controls.dispatch(dict(action, action='mute', value=True))
        self.settings.set_media_mute.assert_called_once_with('source', True)
        self.controls.dispatch(dict(action, key='webcam', action='device', device='cam'))
        self.controls.dispatch(dict(action, key='webcam', action='device', device='missing'))
        self.settings.set_media_device.assert_called_once_with('webcam', 'cam')
        self.settings.data['source']['selected'] = None
        self.controls.dispatch(action)
        self.controls.tick()
        self.assertEqual(self.layers.send.call_args.kwargs['sections'][1]['selected'], '')
        self.assertEqual(self.settings.set_media_volume.call_count, 2)
        self.indicator('sound')
        self.controls.dispatch(dict(action, action='dismiss'))
        self.assertEqual(self.controls.output, 'screen')
        self.layers.sizes.clear()
        self.controls.tick()
        self.assertIsNone(self.controls.output)

    def test_microphone_and_speaker_tests_require_current_instance_and_stop_on_dismiss(self):
        self.mic['index'] = 32
        self.settings.data['source']['can_test'] = True
        spk = dict(id='spk', label='Speakers', volume=70, mute=False, index=11)
        self.settings.data['sink'] = dict(selected=spk, devices=[spk], can_test=True,
                                          testing=False, test_stage='Left')
        self.indicator('sound')
        self.assertEqual(self.layers.send.call_args.kwargs['sections'][0]['testStage'], 'Left')
        self.settings.stop_microphone.reset_mock()
        self.settings.stop_output.reset_mock()
        message = dict(kind='mediaControls', action='test', key='source', device='mic', serial=1, value=32)
        self.controls.dispatch(dict(message, device='removed'))
        self.controls.dispatch(dict(message, value=31))
        self.settings.test_microphone.assert_not_called()
        self.controls.dispatch(message)
        self.settings.test_microphone.assert_called_once()

        auto_msg = dict(message, action='autoLevel')
        self.controls.dispatch(dict(auto_msg, value=31))
        self.settings.auto_level_microphone.assert_not_called()
        self.controls.dispatch(auto_msg)
        self.settings.auto_level_microphone.assert_called_once()
        self.controls.dispatch(dict(message, action='cancelAutoLevel'))
        self.settings.cancel_auto_level_microphone.assert_called_once()

        spk_msg = dict(kind='mediaControls', action='test', key='sink', device='spk', serial=1, value=11)
        self.controls.dispatch(dict(spk_msg, device='removed'))
        self.controls.dispatch(dict(spk_msg, value=99))
        self.settings.test_output.assert_not_called()
        self.controls.dispatch(spk_msg)
        self.settings.test_output.assert_called_once()
        self.controls.dispatch(dict(spk_msg, action='stopTest'))
        self.settings.stop_output.assert_called_once()

        self.controls.dispatch(dict(message, action='dismiss'))
        self.settings.stop_microphone.assert_called_once()
        self.assertEqual(self.settings.stop_output.call_count, 2)
        self.controls.dispatch(message)
        self.settings.test_microphone.assert_called_once()
        self.controls.dispatch(auto_msg)
        self.settings.auto_level_microphone.assert_called_once()

    def test_capture_keeps_the_service_snapshot_and_cancels_once(self):
        done = Mock()
        outputs = [dict(x=0, y=0, width=1280, height=720)]
        window = dict(label='Sample')
        with patch('native_controls.GLib.idle_add', side_effect=lambda fn, *args: fn(*args)):
            self.controls.start_pick('selection', [], outputs, done)
            self.controls.dispatch(dict(kind='controlCapture', serial=1, region=[-20, 30, 80, 90]))
            done.assert_called_once_with((0, 30, 60, 90))
            done.reset_mock()
            self.controls.start_pick('window', [window], outputs, done)
            self.controls.dispatch(dict(kind='controlCapture', serial=1, index=0))
            done.assert_not_called()
            self.controls.dispatch(dict(kind='controlCapture', serial=2, index=0))
            self.assertIs(done.call_args.args[0], window)
            done.reset_mock()
            pick_scroll = self.controls.start_pick('window', [window], outputs, done, allow_scroll=True, scroll=False)
            self.assertTrue(self.layers.send.call_args.kwargs['allowScroll'])
            self.assertFalse(self.layers.send.call_args.kwargs['scroll'])
            self.controls.dispatch(dict(kind='controlCapture', serial=3, index=0, scroll=True, point=[520, 340]))
            self.assertIs(done.call_args.args[0], window)
            self.assertTrue(pick_scroll.scroll)
            self.assertEqual(pick_scroll.pick_point, (520, 340))
            done.reset_mock()
            self.controls.start_pick('selection', [], outputs, done)
            self.desktop.layers = None
            self.controls.reset()
            self.controls.reset()
            done.assert_called_once_with(None)


@unittest.skipUnless(os.environ.get('LUMEN_PODMAN_INTEGRATION'), 'Requires private headless labwc')
class ControlIntegration(unittest.TestCase):
    def test_failed_change_refreshes_without_retrying_on_default(self):
        import settings
        service = settings.Settings.__new__(settings.Settings)
        service.media_errors, service.level_writes = {}, {}
        service.mic_test, service.live = None, live_values.LiveValues(later=Mock(return_value=1), cancel=Mock())
        service.desktop, service.sound, service.media_popover = Mock(), Mock(), Mock()
        service.writes, service.refresh_once = Mock(), Mock()
        service.writes.submit.side_effect = lambda job: job()
        device = dict(id='usb', label='Studio', volume=62, mute=True)
        service.data = dict(source=dict(devices=[device], selected=device))
        with patch.object(settings, 'AUDIO', True), patch.object(settings, 'command') as command, \
                patch.object(settings.GLib, 'idle_add', side_effect=lambda fn, *args: fn(*args)):
            command.side_effect = OSError('unplugged')
            service.set_media_volume('source', 20)
            command.assert_called_once_with('pactl', 'set-source-volume', 'usb', '20%')
            self.assertTrue(device['mute'])
            self.assertIn('source', service.media_errors)
            service.refresh_once.assert_called_once()
            service.data['source']['selected'] = None
            service.refresh = Mock()
            service.set_media_mute('source', False)
            command.assert_called_once()
            service.data['source']['selected'] = device
            command.side_effect = None
            service.set_media_mute('source', False)
            self.assertNotIn('source', service.media_errors)
            command.assert_called_with('pactl', 'set-source-mute', 'usb', '0')

    def test_media_and_capture(self):
        import capture
        with patch.dict(os.environ, LUMEN_NATIVE='1'):
            import shell
            with patch.object(shell, 'choose_startup_app', return_value=None):
                desktop = shell.Desktop()
        layers = desktop.layers
        self.assertIsNotNone(layers)
        self.addCleanup(lambda: desktop.layers and desktop.layers.stop())

        def pump(delay=.12, condition=None):
            deadline = time.monotonic() + delay
            while time.monotonic() < deadline:
                while shell.Gtk.events_pending():
                    shell.Gtk.main_iteration_do(False)
                if condition and condition():
                    return
                time.sleep(.01)
            if condition:
                self.assertTrue(condition())

        pump(5, lambda: len(layers.sizes) == 2 and not desktop.settings.pending)
        pointer = subprocess.Popen(['python3', str(Path(__file__).with_name('pointer.py'))],
                                   text=True, stdin=subprocess.PIPE)
        self.addCleanup(pointer.wait, 3)
        self.addCleanup(pointer.stdin.close)

        def move(command):
            print(command, file=pointer.stdin, flush=True)
            pump()

        outputs = capture.discover_outputs()
        self.assertEqual(len(outputs), 2)
        left, right = sorted(outputs, key=lambda out: out['x'])
        self.assertEqual(left['x']+left['width'], right['x'])
        self.assertEqual((left['width'], left['height']), (right['width'], right['height']))

        with patch.object(desktop.settings, 'refresh'), patch.object(desktop.settings, 'set_media_volume') as set_volume:
            speaker = dict(id='speaker', label='Headphones', volume=35, mute=False)
            desktop.settings.data = dict(sink=dict(devices=[speaker], selected=speaker))
            layers.controls.dispatch(dict(kind='panelIndicator', key='sound', button=4))
            set_volume.assert_called_once_with('sink', 40)
            set_volume.reset_mock()
            self.assertFalse(hasattr(desktop.settings, 'media_popover'))
            layers.controls.dispatch(dict(kind='panelIndicator', key='sound', x=450, button=1,
                                          output=right['name']))
            # Wait for the layer to map before the first synthetic keyboard
            # appears. A key sent before the exclusive grab goes to the client.
            from io import BytesIO
            from PIL import Image

            def card_visible():
                frame = subprocess.check_output(['grim', '-o', right['name'], '-s', '1', '-'])
                return min(Image.open(BytesIO(frame)).getpixel((315, 86))[:3]) > 210

            pump(5, card_visible)
            subprocess.run(['wtype', '-s', '120', '-k', 'Tab', '-s', '100', '-k', 'Tab',
                            '-s', '100', '-k', 'Right'], check=True)
            pump(2, lambda: set_volume.called)
            set_volume.assert_called_once_with('sink', 36)
            # An unhandled accelerator must not loop between the slider and its card.
            subprocess.run(['wtype', '-M', 'ctrl', '-k', 'a', '-m', 'ctrl',
                            '-s', '80', '64', '-k', 'Return'], check=True)
            pump(2, lambda: set_volume.call_count == 2)
            set_volume.assert_called_with('sink', 64)
            # Right output, center of the output slider. The volume is heard while it moves,
            # at most every 40 ms, and always ends where the hand lets go.
            def point(x, y):
                move(f"{round(800+800*x/right['width'])} {round(1000*y/right['height'])}")

            def volumes():
                return [call.args[1] for call in set_volume.call_args_list]

            set_volume.reset_mock()
            point(375, 126)
            move('down')
            began = time.monotonic()
            for x in range(385, 480, 10):
                point(x, 126)
            pump(10, lambda: len(volumes()) > 1)
            held = volumes()
            self.assertGreater(len(held), 1)
            self.assertEqual(held, sorted(held))
            move('up')
            pump(.25)
            self.assertLessEqual(len(volumes()), (time.monotonic()-began)/.04 + 2)
            self.assertGreaterEqual(volumes()[-1], held[-1])
            # A new default output ends the drag. The rest of it reaches neither device.
            point(400, 126)
            move('down')
            count = len(volumes())
            point(420, 126)
            pump(10, lambda: len(volumes()) > count)
            pump(.1)
            count = len(volumes())
            replacement = dict(speaker, id='replacement')
            desktop.settings.data['sink'] = dict(devices=[replacement], selected=replacement)
            layers.controls.tick()
            pump(.25)
            point(300, 126)
            move('up')
            pump(.25)
            self.assertEqual(len(volumes()), count)
            subprocess.run(['wtype', '-s', '80', '-k', 'Escape'], check=True)
            pump(2, lambda: layers.controls.output is None)

            # From a fresh panel, travel backwards through Settings to Now Playing.
            with patch.object(desktop.media_keys.playing, 'show') as show:
                layers.controls.dispatch(dict(kind='panelIndicator', key='sound', x=450, button=1,
                                              output=right['name']))
                pump(5, card_visible)
                subprocess.run(['wtype', '-s', '120', '-k', 'Up', '-s', '100', '-k', 'Up',
                                '-s', '100', '-k', 'Return'], check=True)
                pump(2, lambda: show.called)
                show.assert_called_once_with()
                self.assertIsNone(layers.controls.output)

        picked = []
        layers.controls.start_pick('selection', [], outputs, picked.append)
        pump(.4)
        for command in ('900 200', 'down', '1200 600', 'up'):
            move(command)
        pump(2, lambda: bool(picked))
        w, h = right['width'], right['height']
        self.assertIsNotNone(picked[0])
        for actual, expected in zip(picked[0], (right['x']+w/8, right['y']+h/5, w*3/8, h*2/5)):
            self.assertAlmostEqual(actual, expected, delta=2)
        layers.controls.start_pick('window', [], outputs, picked.append)
        pump(.35)
        subprocess.run(['wtype', '-s', '80', '-k', 'Escape'], check=True)
        pump(2, lambda: len(picked) == 2)
        self.assertIsNone(picked[1])

    def test_live_pulseaudio_auto_level_and_readonly_test(self):
        import array
        import math
        import tempfile
        import threading
        import media
        import settings

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            fifo = root / 'mic.fifo'
            env = dict(os.environ, HOME=tmp, XDG_RUNTIME_DIR=tmp, PULSE_SERVER=f'unix:{root}/pa.sock')
            env.pop('PULSE_COOKIE', None)
            env.pop('DBUS_SESSION_BUS_ADDRESS', None)
            pa = subprocess.Popen([
                'pulseaudio', '-n', '--use-pid-file=false', '--exit-idle-time=-1',
                '-L', f'module-native-protocol-unix socket={root}/pa.sock auth-anonymous=true',
                '-L', 'module-null-sink sink_name=speakers sink_properties=device.description=Speakers',
                '-L', f'module-pipe-source source_name=quiet_mic file={fifo} format=s16le rate=16000 channels=1 source_properties=device.description=Studio_USB_Mic',
            ], env=env, stderr=subprocess.DEVNULL)
            self.addCleanup(pa.wait, 3)
            self.addCleanup(pa.terminate)
            for _ in range(80):
                if (root / 'pa.sock').exists() and fifo.exists():
                    break
                time.sleep(0.025)
            subprocess.run(['pactl', 'set-default-sink', 'speakers'], env=env, check=True)
            subprocess.run(['pactl', 'set-default-source', 'quiet_mic'], env=env, check=True)
            subprocess.run(['pactl', 'set-source-volume', 'quiet_mic', '85%'], env=env, check=True)

            # Stream continuous 200 Hz voice (~0.22 true peak at 100% unity) directly into pipe-source FIFO
            chunk = array.array(
                'h',
                [int(0.22 * 32767 * math.sin(2.0 * math.pi * 200.0 * i / 16000.0)) for i in range(320)],
            ).tobytes()
            stop_feed = threading.Event()
            self.addCleanup(stop_feed.set)

            def feeder():
                try:
                    fd = os.open(str(fifo), os.O_WRONLY)
                except OSError:
                    return
                try:
                    while not stop_feed.is_set():
                        os.write(fd, chunk)
                        time.sleep(0.018)
                except OSError:
                    pass
                finally:
                    os.close(fd)

            threading.Thread(target=feeder, daemon=True).start()

            with patch.dict(os.environ, env, clear=True), \
                    patch.object(settings, 'AUDIO', True), \
                    patch.object(settings, 'RUNTIME', root):
                svc = settings.Settings.__new__(settings.Settings)
                svc.media_errors, svc.level_writes = {}, {}
                svc.mic_test, svc.mic_auto_leveler, svc.mic_timer = None, None, 0
                svc.revision, svc.pending, svc.updating = 0, False, False
                svc.channel, svc.last = None, b''
                svc.desktop, svc.sound, svc.media_popover = Mock(), Mock(), Mock()
                svc.desktop.layers = None
                from concurrent.futures import ThreadPoolExecutor
                pool = ThreadPoolExecutor(max_workers=1)
                self.addCleanup(pool.shutdown, wait=False)
                self.addCleanup(svc.stop_microphone)
                svc.pool = svc.writes = pool
                svc.live = live_values.LiveValues()
                self.addCleanup(svc.live.close)
                svc.publish_media = Mock()

                def refresh_sync():
                    src = media.audio_devices('source')
                    src['can_test'] = True
                    if svc.mic_test:
                        src['testing'] = True
                        if svc.mic_auto_leveler is not None:
                            src['auto_leveling'] = True
                    svc.data = {'source': src, 'sink': media.audio_devices('sink')}
                    return False

                svc.refresh = refresh_sync
                svc.refresh_once = refresh_sync
                refresh_sync()
                self.assertEqual(svc.data['source']['selected']['volume'], 85)

                def pump(sec, cond=None):
                    end = time.monotonic() + sec
                    while time.monotonic() < end:
                        while settings.GLib.MainContext.default().iteration(False):
                            pass
                        if cond and cond():
                            return True
                        time.sleep(0.015)
                    return bool(cond and cond())

                # 1. Read-only Test microphone must NEVER modify PulseAudio source gain.
                svc.test_microphone(auto_level=False)
                pump(0.6)
                svc.stop_microphone()
                pump(0.15)
                self.assertEqual(media.audio_devices('source')['selected']['volume'], 85)

                # 2. Adjust for me boosts quiet_mic past 100% into 120..150% and finishes automatically.
                svc.auto_level_microphone()
                self.assertTrue(pump(6.0, lambda: svc.mic_test is None))
                pump(0.25)
                calibrated = media.audio_devices('source')['selected']['volume']
                self.assertGreaterEqual(calibrated, 120)
                self.assertLessEqual(calibrated, 150)


if __name__ == '__main__':
    unittest.main()
