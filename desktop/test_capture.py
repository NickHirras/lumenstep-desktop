# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit, Cairo icon, and real FFmpeg Hybrid MP4 crash-recovery tests for desktop/capture.py."""
from datetime import datetime
import io
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest.mock import Mock, patch
import wave

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate()

import capture



def recorder_stand_in(seconds: float | None = None) -> list[str]:
    """What lumen-screencast --record writes, without a screen: H.264 in NUT, as it happens, until told to stop."""
    length = [] if seconds is None else ['-t', str(seconds)]
    return ['ffmpeg', '-v', 'error', '-re', '-f', 'lavfi', '-i', 'testsrc2=size=320x240:rate=20', *length,
            '-c:v', 'libx264', '-preset', 'ultrafast', '-g', '20', '-flags', '+global_header',
            '-flush_packets', '1', '-f', 'nut', 'pipe:1']

class CaptureUnitTests(unittest.TestCase):
    @patch('capture.subprocess.check_output', return_value=b'\x89PNG\r\n\x1a\n')
    @patch('capture.discover_outputs')
    def test_note_capture_never_expands_or_reuses_a_stale_region(self, discover, read):
        outputs = [dict(name='A', x=-320, y=0, width=320, height=240, scale=2)]
        discover.return_value = outputs
        region = (-200, 10, 120, 80)
        for invalid in (None, (0, 0, 100, 80), (-200, 10, 0, 80)):
            with self.assertRaises(ValueError):
                capture.note_area_png(invalid, outputs, lambda: False)
        with self.assertRaises(ValueError):
            capture.note_area_png(region, outputs, lambda: True)
        with self.assertRaises(ValueError):
            capture.note_area_png(region, [dict(outputs[0], scale=1)], lambda: False)
        discover.return_value = [dict(outputs[0], width=4000, height=3000)]
        with self.assertRaisesRegex(ValueError, 'smaller'):
            capture.note_area_png((-320, 0, 4000, 3000), discover.return_value, lambda: False)
        discover.return_value = outputs
        read.assert_not_called()
        self.assertEqual(capture.note_area_png(region, outputs, lambda: False), read.return_value)
        self.assertEqual(read.call_args.args[0], ['grim', '-g', '-200,10 120x80', '-'])
        discover.side_effect = [outputs, []]
        with self.assertRaises(ValueError):
            capture.note_area_png(region, outputs, lambda: False)
        discover.side_effect = None
        with self.assertRaises(ValueError):
            capture.note_area_png(region, outputs, Mock(side_effect=[False, False, True]))
        read.return_value = b'X' * (16 * 1024 * 1024 + 1)
        with self.assertRaisesRegex(ValueError, 'smaller'):
            capture.note_area_png(region, outputs, lambda: False)

    def test_picker_cancels_if_renderer_or_output_disappears(self):
        controller = capture.Capture.__new__(capture.Capture)
        controller.desktop = Mock()
        layers = controller.desktop.layers
        for recovering, sizes in ((True, {'DP-1': (800, 600)}), (False, {'DP-2': (800, 600)})):
            layers.recovering, layers.sizes = recovering, sizes
            done = Mock()
            with patch.object(capture.GLib, 'idle_add') as idle:
                controller._open_picker('region', [], [{'name': 'DP-1'}], done)
            idle.assert_called_once_with(done, None)
            layers.controls.start_pick.assert_not_called()
            self.assertIsNone(controller.overlay)

    def test_default_dirs_respect_env_and_home(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = {'HOME': tmp, 'PATH': ''}
            self.assertEqual(capture.default_pictures_dir(env), Path(tmp) / 'Pictures')
            self.assertEqual(capture.default_videos_dir(env), Path(tmp) / 'Videos')
            env2 = {'HOME': tmp, 'LUMEN_PICTURES': '/custom/pics', 'LUMEN_VIDEOS': '/custom/vids'}
            self.assertEqual(capture.default_pictures_dir(env2), Path('/custom/pics'))
            self.assertEqual(capture.default_videos_dir(env2), Path('/custom/vids'))

    def test_unique_capture_path_deduplicates(self):
        with tempfile.TemporaryDirectory() as tmp:
            d = Path(tmp)
            now = datetime(2026, 12, 15, 17, 51, 12)
            p1 = capture.unique_capture_path(d, 'screenshot', now)
            self.assertEqual(p1.name, 'Screenshot 2026-12-15 17-51-12.png')
            p1.write_bytes(b'x')
            p2 = capture.unique_capture_path(d, 'screenshot', now)
            self.assertEqual(p2.name, 'Screenshot 2026-12-15 17-51-12 (2).png')
            v1 = capture.unique_capture_path(d, 'recording', now)
            self.assertEqual(v1.name, 'Screencast 2026-12-15 17-51-12.mp4')

    def test_screenshot_publication_never_replaces_a_new_occupant(self):
        with tempfile.TemporaryDirectory() as tmp:
            directory = Path(tmp)
            part = directory / 'partial'
            part.write_bytes(b'new')
            now = datetime(2026, 12, 15, 17, 51, 12)
            path = capture.unique_capture_path(directory, 'screenshot', now)
            path.write_bytes(b'other')
            with self.assertRaises(FileExistsError):
                capture.publish_screenshot(part, path)
            self.assertEqual(path.read_bytes(), b'other')
            path.unlink()
            path.symlink_to('missing')
            with self.assertRaises(FileExistsError):
                capture.publish_screenshot(part, path)
            free = capture.unique_capture_path(directory, 'screenshot', now)
            with patch('capture.os.link', side_effect=AssertionError('No hard links')):
                capture.publish_screenshot(part, free)
            self.assertTrue(path.is_symlink())
            self.assertFalse(part.exists())
            self.assertEqual(free.read_bytes(), b'new')

    def test_clamp_region(self):
        self.assertEqual(capture.clamp_region((100, 100, -40, -20), (0, 0, 800, 600)), (60, 80, 40, 20))
        self.assertEqual(capture.clamp_region((-20, 50, 100, 700), (0, 0, 800, 600)), (0, 50, 80, 550))

    def test_multi_monitor_region_helpers(self):
        outputs = [
            {'name': 'eDP-1', 'x': 0, 'y': 0, 'width': 1280, 'height': 720},
            {'name': 'DP-9', 'x': 1280, 'y': 0, 'width': 1920, 'height': 1080},
        ]
        # Dock selection near bottom of DP-9 stays in global DP-9 coordinates.
        self.assertEqual(
            capture.region_from_points((1840.2, 960.4), (2640.8, 1068.2), outputs),
            (1840, 960, 801, 108),
        )
        # Reverse drag (bottom-right to top-left) overhanging into dead space below eDP-1
        # trims cleanly to DP-9's left edge instead of capturing transparent space.
        self.assertEqual(
            capture.region_from_points((1600.0, 1050.0), (1260.0, 950.0), outputs),
            (1280, 950, 320, 100),
        )
        # Selection intentionally spanning both monitors preserves both halves.
        self.assertEqual(
            capture.region_from_points((1100.0, 200.0), (1500.0, 500.0), outputs),
            (1100, 200, 400, 300),
        )
        # Negative output positions are supported.
        neg_outputs = [
            {'name': 'DP-1', 'x': -1280, 'y': 0, 'width': 1280, 'height': 720},
            {'name': 'DP-9', 'x': 0, 'y': 0, 'width': 1920, 'height': 1080},
        ]
        self.assertEqual(
            capture.clamp_region_to_outputs((-1300, 100, 300, 200), neg_outputs),
            (-1280, 100, 280, 200),
        )
        # primary_output_for_region selects the output with the largest overlap.
        self.assertEqual(capture.primary_output_for_region((1840, 960, 800, 108), outputs), 'DP-9')
        self.assertEqual(capture.primary_output_for_region((1200, 100, 400, 900), outputs), 'DP-9')
        self.assertEqual(capture.primary_output_for_region((200, 100, 400, 300), outputs), 'eDP-1')

    def test_windows_snapshot_parsing_and_hit_test(self):
        with tempfile.TemporaryDirectory() as tmp:
            snap = Path(tmp) / 'lumen-windows'
            snap.write_text(json.dumps([
                {'app_id': 'LumenCapture', 'title': 'Screenshots & Recording', 'x': 200, 'y': 200, 'width': 540, 'height': 400, 'active': True},
                {'app_id': 'LumenEditor', 'title': 'FieldNotes.md', 'x': 300, 'y': 100, 'width': 600, 'height': 400, 'active': False},
                {'app_id': 'GWorkspace', 'title': 'Files', 'x': 100, 'y': 80, 'width': 900, 'height': 600, 'active': False},
            ]), encoding='utf-8')
            wins = capture.parse_windows_snapshot(snap)
            self.assertEqual(len(wins), 2)
            self.assertEqual(wins[0]['app_id'], 'LumenEditor')
            # Overlapping point hits top window (LumenEditor)
            self.assertEqual(capture.window_at_point(wins, 350, 200)['app_id'], 'LumenEditor')
            # Non-overlapping point hits lower window (GWorkspace)
            self.assertEqual(capture.window_at_point(wins, 150, 200)['app_id'], 'GWorkspace')
            self.assertIsNone(capture.window_at_point(wins, 10, 10))

    def test_match_window_disambiguates_duplicate_titles_across_displays(self):
        live = [
            {'app_id': 'LumenTerminal', 'title': 'Terminal', 'label': 'LumenTerminal — Terminal',
             'x': 120, 'y': 90, 'width': 640, 'height': 420, 'active': True},
            {'app_id': 'LumenTerminal', 'title': 'Terminal', 'label': 'LumenTerminal — Terminal',
             'x': 1620, 'y': 210, 'width': 780, 'height': 500, 'active': False},
        ]
        # Slightly moved window on DP-9 still matches DP-9, not eDP-1 (even though eDP-1 is topmost).
        picked_dp9 = dict(live[1], x=1610, y=205)
        self.assertEqual(capture.match_window(live, picked_dp9), live[1])
        picked_edp1 = dict(live[0], x=125, y=92)
        self.assertEqual(capture.match_window(live, picked_edp1), live[0])
        # Title changed on DP-9 still falls back to nearest matching app_id.
        renamed_dp9 = dict(live[1], title='bash — old')
        self.assertEqual(capture.match_window(live, renamed_dp9), live[1])

    def test_sample_color_requires_one_visible_pixel_and_unchanged_outputs(self):
        outputs = [dict(x=-800, y=10, width=800, height=450, scale=1.5)]
        with patch('capture.discover_outputs', return_value=outputs) as layout, \
                patch('capture.subprocess.check_output', return_value=b'P6\n1 1\n255\n\x00\n\xff') as read:
            self.assertEqual(capture.sample_color((-1, 10, 1, 1), outputs), '#000AFF')
            read.assert_called_once_with(['grim', '-s', '1', '-g', '-1,10 1x1', '-t', 'ppm', '-'], timeout=3)
            for region in [(0, 10, 1, 1), (-800, 9, 1, 1), (-8, 10, 2, 1)]:
                with self.assertRaises(ValueError):
                    capture.sample_color(region, outputs)
            layout.return_value = []
            with self.assertRaises(ValueError):
                capture.sample_color((-800, 10, 1, 1), outputs)
            self.assertEqual(read.call_count, 1)
            layout.return_value = outputs
            read.return_value = b'P6\n1 1\n255\n\xff'
            with self.assertRaises(ValueError):
                capture.sample_color((-800, 10, 1, 1), outputs)

    def test_grim_command_modes_and_pointer(self):
        c1 = capture.build_grim_command('/tmp/a.png', mode='screen', pointer=True)
        self.assertEqual(c1, ['grim', '-c', '/tmp/a.png'])
        c2 = capture.build_grim_command('/tmp/a.png', mode='screen', pointer=False, output_name='DP-1')
        self.assertEqual(c2, ['grim', '-o', 'DP-1', '/tmp/a.png'])
        c3 = capture.build_grim_command('/tmp/a.png', mode='selection', pointer=True, region=(10, 20, 300, 200))
        self.assertEqual(c3, ['grim', '-c', '-g', '10,20 300x200', '/tmp/a.png'])
        c4 = capture.build_grim_command('/tmp/a.png', mode='window', pointer=False, region=(50, 60, 800, 500))
        self.assertEqual(c4, ['grim', '-g', '50,60 800x500', '/tmp/a.png'])

    def test_screencopy_command_cursor_and_region(self):
        c1 = capture.build_screencopy_command('/opt/lumen/lumen-screencopy', pointer=True, fps=30)
        self.assertEqual(c1, ['/opt/lumen/lumen-screencopy', '--cursor', '1', '--fps', '30'])
        c2 = capture.build_screencopy_command(
            '/opt/lumen/lumen-screencopy', pointer=False, fps=24, region=(10, 20, 400, 300),
            probe=True, inhibit_idle=True,
        )
        self.assertEqual(c2, ['/opt/lumen/lumen-screencopy', '--cursor', '0', '--fps', '24', '--region', '10,20,400,300', '--probe'])
        c3 = capture.build_screencopy_command(
            '/opt/lumen/lumen-screencopy', pointer=True, fps=30, output_name='DP-1', inhibit_idle=True,
        )
        self.assertEqual(c3, ['/opt/lumen/lumen-screencopy', '--cursor', '1', '--fps', '30', '--output', 'DP-1', '--inhibit-idle'])

    def test_recorder_command_holds_a_paused_recording_to_its_encoder(self):
        helper = '/opt/lumen/lumen-screencast'
        self.assertEqual(
            capture.build_recorder_command(helper, pointer=True, fps=60, probe=True),
            [helper, '--h264', '--record', '--cursor', '1', '--fps', '60', '--probe'])
        self.assertEqual(
            capture.build_recorder_command(helper, pointer=False, fps=30, region=(10, 20, 401, 301),
                                           output_name='DP-1', encoder=capture.SOFTWARE_ENCODER),
            [helper, '--h264', '--record', '--cursor', '0', '--fps', '30', '--software',
             '--output', 'DP-1', '--region', '10,20,401,301', '--inhibit-idle'])
        self.assertIn('--hardware', capture.build_recorder_command(
            helper, pointer=True, fps=60, encoder=capture.HARDWARE_ENCODER))
        # The graphics card keeps the display's rate. The processor is left for the work being recorded.
        self.assertEqual(capture.recording_frame_rate(capture.HARDWARE_ENCODER), 60)
        self.assertEqual(capture.recording_frame_rate(capture.SOFTWARE_ENCODER), 30)

    def test_mux_command_toggle_combinations(self):
        # Picture only: copied as the recorder encoded it, from its first frame.
        c = capture.build_mux_command('/tmp/v.mp4')
        self.assertEqual(c[c.index('-f'):c.index('-i') + 2],
                         ['-f', 'nut', '-i', 'pipe:0'])
        self.assertEqual(c[c.index('-analyzeduration'):c.index('-f')], ['-analyzeduration', '0', '-fpsprobesize', '0'])
        self.assertEqual(c[c.index('-map'):c.index('-movflags')], ['-map', '0:v', '-c:v', 'copy', '-an'])
        self.assertIn('+hybrid_fragmented', c)
        self.assertIn('2000000', c)
        self.assertNotIn('-filter_complex', c)
        self.assertNotIn('-shortest', c)

        # System audio (@DEFAULT_MONITOR@) + mic audio -> AGC on mic + un-attenuated amix + safety limiter.
        # Each sound is placed by the clock it shares with the picture, which comes last.
        c2 = capture.build_mux_command(
            '/tmp/v.mp4', device_audio=capture.DEFAULT_AUDIO_MONITOR, mic_audio='mic.in',
        )
        inputs = [c2[i + 1] for i, arg in enumerate(c2) if arg == '-i']
        self.assertEqual(inputs, ['@DEFAULT_MONITOR@', 'mic.in', 'pipe:0'])
        self.assertEqual([c2[i + 1] for i, arg in enumerate(c2) if arg == '-isync'], ['2', '2'])
        self.assertLess(max(i for i, arg in enumerate(c2) if arg == '-isync'), c2.index('pipe:0'))
        fc2 = c2[c2.index('-filter_complex') + 1]
        self.assertIn(f'[0:a]{capture.AUDIO_SYNC_FILTER}[sysa]', fc2)
        self.assertIn(f'[1:a]{capture.MIC_AGC_FILTER}[mica]', fc2)
        self.assertIn('amix=inputs=2:duration=longest:dropout_transition=0:weights=0.85 1:normalize=0', fc2)
        self.assertIn('alimiter=limit=0.891:attack=5:release=50:level=false[aout]', fc2)
        self.assertEqual(c2[c2.index('-map'):c2.index('-c:a')], ['-map', '2:v', '-map', '[aout]', '-c:v', 'copy'])
        self.assertIn('aac', c2)
        self.assertIn('-shortest', c2)

        # Single mic audio (AGC enabled by default)
        c3 = capture.build_mux_command('/tmp/v.mp4', mic_audio='mic.in')
        self.assertEqual(c3[c3.index('-filter_complex') + 1], f'[0:a]{capture.MIC_AGC_FILTER}[aout]')
        self.assertEqual(c3[c3.index('-isync') + 1], '1')
        self.assertIn('1:v', c3)

        # Mic audio with AGC explicitly disabled still keeps drift-safe timestamp sync
        c4 = capture.build_mux_command('/tmp/v.mp4', mic_audio='mic.in', mic_agc=False)
        fc4 = c4[c4.index('-filter_complex') + 1]
        self.assertEqual(fc4, f'[0:a]{capture.AUDIO_SYNC_FILTER}[aout]')
        self.assertNotIn('dynaudnorm', fc4)

        # System audio alone is never given the microphone's chain.
        c5 = capture.build_mux_command('/tmp/v.mp4', device_audio=capture.DEFAULT_AUDIO_MONITOR)
        self.assertEqual(c5[c5.index('-filter_complex') + 1], f'[0:a]{capture.AUDIO_SYNC_FILTER}[aout]')

    def test_preferences_roundtrip_and_preview_isolation(self):
        with tempfile.TemporaryDirectory() as tmp:
            cfg = Path(tmp) / 'capture.json'
            prefs = capture.load_preferences(True, cfg)
            self.assertTrue(prefs['clipboard'])
            self.assertTrue(prefs['micAgc'])
            prefs.update(
                clipboard=False, mode='window', kind='recording', pointer=False,
                deviceAudio=True, micAudio=True, micAgc=False, webcam=True, delay=5,
            )
            capture.save_preferences(True, prefs, cfg)
            loaded = capture.load_preferences(True, cfg)
            self.assertEqual(loaded['mode'], 'window')
            self.assertEqual(loaded['kind'], 'recording')
            self.assertEqual(loaded['pointer'], False)
            self.assertFalse(loaded['clipboard'])
            self.assertEqual(loaded['deviceAudio'], True)
            self.assertEqual(loaded['micAudio'], True)
            self.assertEqual(loaded['micAgc'], False)
            self.assertEqual(loaded['webcam'], True)
            self.assertEqual(loaded['delay'], 5)
            # Preview ignores disk config
            preview = capture.load_preferences(False, cfg)
            self.assertEqual(preview['mode'], 'screen')
            self.assertEqual(preview['delay'], 0)
            self.assertTrue(preview['micAgc'])
            self.assertNotIn('deviceAudioSource', preview)
            self.assertEqual(preview['micAudioSource'], '')
            self.assertEqual(preview['webcamDevice'], '')
            self.assertEqual(preview['webcamWidth'], 240)
            self.assertEqual(preview['webcamPos'], [1.0, 1.0])

            # Legacy deviceAudioSource in saved config is ignored and cleaned out on save
            raw_legacy = json.loads(cfg.read_text(encoding='utf-8'))
            raw_legacy['deviceAudioSource'] = 'hdmi.monitor'
            cfg.write_text(json.dumps(raw_legacy), encoding='utf-8')
            migrated = capture.load_preferences(True, cfg)
            self.assertNotIn('deviceAudioSource', migrated)

            prefs.update(
                micAudioSource='usb.mic',
                webcamDevice='/dev/video2',
                webcamWidth=336,
                webcamPos=[0.25, 0.75],
            )
            capture.save_preferences(True, prefs, cfg)
            reloaded = capture.load_preferences(True, cfg)
            self.assertNotIn('deviceAudioSource', json.loads(cfg.read_text(encoding='utf-8')))
            self.assertEqual(reloaded['micAudioSource'], 'usb.mic')
            self.assertEqual(reloaded['webcamDevice'], '/dev/video2')
            self.assertEqual(reloaded['webcamWidth'], 336)
            self.assertEqual(reloaded['webcamPos'], [0.25, 0.75])

    def test_device_overrides_and_unplugged_refusal(self):
        service = capture.Capture.__new__(capture.Capture)
        service.checking_audio = False
        service.personal = False
        service.prefs = dict(
            kind='recording', mode='screen', delay=0,
            deviceAudio=True, micAudio=True, webcam=True,
            micAudioSource='usb.mic', webcamDevice='/dev/video2',
        )
        service.audio = dict(
            device_id='builtin.monitor', device_label='Built-in Audio',
            mic_id='internal.mic', mic_label='Internal Microphone',
            devices=[
                {'id': 'builtin.monitor', 'label': 'Built-in Audio', 'available': True, 'index': 1, 'mute': False},
                {'id': 'hdmi.monitor', 'label': 'HDMI Display', 'available': True, 'index': 2, 'mute': False},
            ],
            mics=[
                {'id': 'internal.mic', 'label': 'Internal Microphone', 'available': True, 'index': 3, 'mute': False},
                {'id': 'usb.mic', 'label': 'Studio USB Mic', 'available': True, 'index': 4, 'mute': False},
            ],
        )
        service.webcams = [
            {'id': '/dev/video2', 'device': '/dev/video2', 'name': 'Integrated Camera', 'label': 'Integrated Camera'},
            {'id': '/dev/video10', 'device': '/dev/video10', 'name': 'OBS Virtual Camera', 'label': 'OBS Virtual Camera'},
        ]
        service._active_webcam = lambda: service.webcams[0]
        service.outputs = [{'name': 'eDP-1', 'x': 0, 'y': 0, 'width': 1600, 'height': 1000}]
        service.status_note = ''
        service.error = False
        service.publish = Mock()

        dev_avail, dev_tip = service._system_audio_status()
        self.assertTrue(dev_avail)
        self.assertEqual(dev_tip, 'Captures active output (Built-in Audio)')
        enabled = service._enabled_inputs(service.audio, service._active_webcam())
        self.assertEqual(enabled['deviceAudio'], capture.DEFAULT_AUDIO_MONITOR)
        self.assertEqual(service._system_audio_status({'device_id': None}), (False, 'No audio output detected'))
        mic_grp = service._resolve_device_group('micAudio')
        self.assertEqual(mic_grp['index'], 2)
        self.assertEqual(mic_grp['resolved'], 'usb.mic')
        cam_grp = service._resolve_device_group('webcam')
        self.assertEqual(cam_grp['index'], 1)
        self.assertEqual(cam_grp['resolved']['device'], '/dev/video2')

        # Unplug the explicitly chosen microphone — must refuse rather than substitute.
        service.audio['mics'] = [
            {'id': 'internal.mic', 'label': 'Internal Microphone', 'available': True, 'index': 3, 'mute': False},
        ]
        missing_mic = service._resolve_device_group('micAudio')
        self.assertTrue(missing_mic['missing_override'])
        self.assertIsNone(missing_mic['resolved'])
        self.assertIn('Unavailable', missing_mic['choices'][missing_mic['index']])
        service._begin_requested_capture()
        self.assertTrue(service.error)
        self.assertIn('microphone is unavailable', service.status_note)
        service.publish.assert_called_once()

    def test_webcam_geometry_helpers(self):
        target = (0, 0, 1600, 1000)
        card = capture.webcam_card_rect(target, (1.0, 1.0), 240, top_inset=48)
        self.assertEqual(card, (1344, 804, 240, 180))
        self.assertEqual(capture.webcam_pos_from_rect(target, card, top_inset=48), (1.0, 1.0))

        resized = capture.webcam_resize_corner('nw', card, (1244, 704), target, top_inset=48)
        # Opposite corner (se) stays anchored at (1584, 984) with 4:3 ratio.
        self.assertEqual(resized[0] + resized[2], card[0] + card[2])
        self.assertEqual(resized[1] + resized[3], card[1] + card[3])
        self.assertEqual(resized[3], round(resized[2] * 3 / 4))
        self.assertGreater(resized[2], card[2])

        self.assertEqual(capture.next_webcam_preset_width(176), 240)
        self.assertEqual(capture.next_webcam_preset_width(240), 336)
        self.assertEqual(capture.next_webcam_preset_width(336), 176)

        cmd_alt = capture.webcam_ffmpeg_command('testsrc2:alt')
        self.assertIn('smptebars=size=640x480:rate=24', cmd_alt)
        cmd_cam = capture.webcam_ffmpeg_command('/dev/video2', retry_no_size=True)
        self.assertNotIn('-video_size', cmd_cam)

        # If a previously saved webcamDevice points to a filtered infrared node,
        # _resolve_device_group falls back cleanly to Default instead of Unavailable.
        service = capture.Capture.__new__(capture.Capture)
        service.prefs = {'webcamDevice': '/dev/video6'}
        service.audio = {}
        service.checking_audio = False
        rgb_cam = {'device': '/dev/video4', 'name': 'Lenovo Performance Camera', 'label': 'Lenovo Performance Camera'}
        service.webcams = [rgb_cam]
        service._active_webcam = lambda: rgb_cam
        with patch('capture.media.is_ir_webcam_device', side_effect=lambda p: p == '/dev/video6'):
            resolved = service._resolve_device_group('webcam')
        self.assertFalse(resolved['missing_override'])
        self.assertEqual(resolved['index'], 0)
        self.assertEqual(resolved['resolved'], rgb_cam)

    def test_shared_microphone_names(self):
        devices = [dict(name=f'alsa_input.long-card-name.{n}', description='USB Mic',
                        monitor_of_sink='4294967295') for n in [2, 1]]
        devices.append(dict(name='hdmi.monitor', description='USB Mic'))
        default = devices[0]['name']
        panel = capture.media.audio_devices('source', runner=lambda *args:
            default if 'get-default-source' in args else json.dumps(devices))
        with patch('capture.shutil.which', return_value='pactl'), patch(
            'capture.subprocess.check_output', side_effect=[json.dumps(devices), 'hdmi', default]
        ):
            found = capture.discover_audio_sources()
        self.assertEqual(found['mic_label'], panel['selected']['label'])
        self.assertNotEqual(found['mic_label'], found['device_label'])
        self.assertEqual(found['mic_id'], default)

    def test_missing_default_never_selects_first_input(self):
        devices = [{'name': 'usb.monitor'}, {'name': 'headset'}]
        with patch('capture.shutil.which', return_value='pactl'), patch(
            'capture.subprocess.check_output', side_effect=[json.dumps(devices), 'other', '']
        ):
            found = capture.discover_audio_sources()
        self.assertIsNone(found['device_id'])
        self.assertIsNone(found['mic_id'])

    def test_changed_input_after_delay_rejects_recording(self):
        service = capture.Capture.__new__(capture.Capture)
        service.prefs = dict(deviceAudio=True, webcam=False, micAudio=True, pointer=False)
        service.audio = dict(device_id='speakers.monitor', mic_id='headset')
        service.inputs = service._enabled_inputs(service.audio, None)
        self.assertEqual(service.inputs['deviceAudio'], capture.DEFAULT_AUDIO_MONITOR)
        service.outputs = []
        service.stopped = False
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        service.runtime = Path(tmp.name)
        service._set_state = Mock()
        service._failed = Mock()
        service._launch_recording = Mock()
        service._helper_binary = Mock(return_value=Mock())
        service._resolve_target_region = Mock(return_value=(None, 'Display'))
        service._active_webcam = Mock(return_value=None)
        service.pool = Mock()
        future = service.pool.submit.return_value
        future.exception.return_value = None
        # 1. Default microphone changed during countdown -> must reject
        future.result.return_value = (capture.SOFTWARE_ENCODER, '', dict(service.audio, mic_id='other'), [])
        with patch('capture.shutil.which', return_value='ffmpeg'), patch('capture.discover_webcams', return_value=[]), \
                patch('capture.GLib') as glib:
            glib.idle_add.side_effect = lambda callback, *args: callback(*args)
            service._start_recording(None, 'Display')
            future.add_done_callback.call_args.args[0](future)
        service._failed.assert_called_once()
        service._launch_recording.assert_not_called()

        # 2. Default output switched during countdown (e.g. speakers -> headphones) -> follows seamlessly via @DEFAULT_MONITOR@
        service._failed.reset_mock()
        service._launch_recording.reset_mock()
        future.result.return_value = (capture.SOFTWARE_ENCODER, '', dict(service.audio, device_id='headphones.monitor'), [])
        with patch('capture.shutil.which', return_value='ffmpeg'), patch('capture.discover_webcams', return_value=[]), \
                patch('capture.GLib') as glib:
            glib.idle_add.side_effect = lambda callback, *args: callback(*args)
            service._start_recording(None, 'Display')
            future.add_done_callback.call_args.args[0](future)
        service._failed.assert_not_called()
        service._launch_recording.assert_called_once()

        # 3. All audio outputs vanished during countdown -> must reject rather than record silently
        service._failed.reset_mock()
        service._launch_recording.reset_mock()
        future.result.return_value = (capture.SOFTWARE_ENCODER, '', dict(service.audio, device_id=None), [])
        with patch('capture.shutil.which', return_value='ffmpeg'), patch('capture.discover_webcams', return_value=[]), \
                patch('capture.GLib') as glib:
            glib.idle_add.side_effect = lambda callback, *args: callback(*args)
            service._start_recording(None, 'Display')
            future.add_done_callback.call_args.args[0](future)
        service._failed.assert_called_once()
        service._launch_recording.assert_not_called()

    def test_sync_recording_monitor_output_moves_only_monitor_stream(self):
        sources = [
            {'index': 1, 'name': 'builtin.monitor', 'monitor_of_sink': '0'},
            {'index': 2, 'name': 'hdmi.monitor', 'monitor_of_sink': '1'},
            {'index': 3, 'name': 'usb_mic', 'monitor_of_sink': 'n/a'},
        ]
        source_outputs = [
            {'index': 10, 'source': 1, 'properties': {'application.process.id': '4242'}},
            {'index': 11, 'source': 3, 'properties': {'application.process.id': '4242'}},
            {'index': 12, 'source': 1, 'properties': {'application.process.id': '9999'}},
        ]
        with patch('capture.shutil.which', return_value='pactl'), \
                patch('capture.subprocess.check_output', side_effect=['hdmi\n', json.dumps(sources), json.dumps(source_outputs)]), \
                patch('capture.subprocess.run', return_value=subprocess.CompletedProcess([], 0)) as run_mock:
            self.assertTrue(capture.sync_recording_monitor_output(4242))
            run_mock.assert_called_once()
            self.assertEqual(run_mock.call_args.args[0], ['pactl', 'move-source-output', '10', 'hdmi.monitor'])

        # Already on target monitor (e.g. PipeWire auto-migrated @DEFAULT_MONITOR@) -> no-op
        source_outputs[0]['source'] = 2
        with patch('capture.shutil.which', return_value='pactl'), \
                patch('capture.subprocess.check_output', side_effect=['hdmi\n', json.dumps(sources), json.dumps(source_outputs)]), \
                patch('capture.subprocess.run') as run_mock2:
            self.assertFalse(capture.sync_recording_monitor_output(4242))
            run_mock2.assert_not_called()

    def test_window_loss_does_not_capture_another_window(self):
        service = capture.Capture.__new__(capture.Capture)
        service.prefs = dict(mode='window')
        service.selected_window = dict(app_id='Editor', title='Notes')
        with tempfile.TemporaryDirectory() as tmp:
            service.runtime = Path(tmp)
            (service.runtime / 'lumen-windows').write_text(json.dumps([
                dict(app_id='Editor', title='Other', x=0, y=0, width=400, height=400)]))
            self.assertEqual(service._resolve_target_region(), (None, None))

    def test_screenshot_shutter(self):
        def grim(cmd, **kwargs):
            Path(cmd[-1]).write_bytes(b'image')
            return subprocess.CompletedProcess(cmd, 0)

        with tempfile.TemporaryDirectory() as tmp, patch('capture.subprocess.run', grim), \
                patch('capture.play_shutter_sound') as play:
            app = Mock()
            app.prefs = dict(mode='screen', pointer=False, picturesDir=tmp, sound=True)
            capture.Capture._take_screenshot(app, None, None)
            worker = app.pool.submit.call_args.args[0]
            app.prefs['sound'] = False
            self.assertTrue(worker().is_file())
            play.assert_called_once()
            with wave.open(str(play.call_args.args[0]), 'rb') as wav:
                self.assertEqual(wav.getnchannels(), 1)
                self.assertEqual(wav.getsampwidth(), 2)
                self.assertEqual(wav.getframerate(), 44100)
                self.assertTrue(any(wav.readframes(wav.getnframes())))

            play.reset_mock()
            capture.Capture._take_screenshot(app, None, None)
            app.pool.submit.call_args.args[0]()
            play.assert_not_called()

    @unittest.skipIf(capture.cairo is None, 'cairo unavailable')
    def test_tray_icon_cairo_states(self):
        import cairo

        def render_colors(state, countdown=0):
            surf = cairo.ImageSurface(cairo.FORMAT_ARGB32, 24, 24)
            ctx = cairo.Context(surf)
            capture.draw_tray_icon(ctx, 24, 24, state, countdown=countdown)
            buf = bytes(surf.get_data())
            reds = whites = 0
            for i in range(0, len(buf), 4):
                b, g, r, a = buf[i], buf[i + 1], buf[i + 2], buf[i + 3]
                if a > 120:
                    if r > 180 and g < 90 and b < 90:
                        reds += 1
                    elif r > 200 and g > 200 and b > 200:
                        whites += 1
            return reds, whites

        r_idle, w_idle = render_colors('idle')
        self.assertEqual(r_idle, 0)
        self.assertGreater(w_idle, 15)

        r_cd, w_cd = render_colors('countdown', countdown=3)
        self.assertGreater(r_cd, 80)
        self.assertGreater(w_cd, 5)

        r_rec, w_rec = render_colors('recording')
        self.assertGreater(r_rec, 80)
        self.assertGreater(w_rec, 20)

        r_cap, _ = render_colors('capturing')
        self.assertGreater(r_cap, 15)

        # Presenter mic & cam icons must never emit red stop-button pixels (r > 180, g < 90, b < 90).
        def count_stop_red(draw_fn):
            surf = cairo.ImageSurface(cairo.FORMAT_ARGB32, 22, 22)
            draw_fn(cairo.Context(surf), 22, 22)
            buf = bytes(surf.get_data())
            return sum(
                1 for i in range(0, len(buf), 4)
                if buf[i + 3] > 120 and buf[i + 2] > 180 and buf[i + 1] < 90 and buf[i] < 90
            )

        for step in range(5):
            for muted in (False, True):
                self.assertEqual(count_stop_red(lambda c, w, h, s=step, m=muted: capture.draw_recording_mic_icon(c, w, h, s, m)), 0)
        for hidden in (False, True):
            self.assertEqual(count_stop_red(lambda c, w, h, hd=hidden: capture.draw_recording_cam_icon(c, w, h, hd)), 0)
        for paused in (False, True):
            self.assertEqual(count_stop_red(lambda c, w, h, p=paused: capture.draw_recording_pause_icon(c, w, h, p)), 0)

    def test_scroll_stitcher_preserves_sticky_chrome_once_and_ignores_hover_and_scrollbar(self):
        from PIL import Image, ImageDraw

        win_w, win_h = 640, 480
        header_h, footer_h = 48, 28
        doc_h = 1400
        doc = Image.new('RGB', (win_w, doc_h), (250, 251, 253))
        dd = ImageDraw.Draw(doc)
        # Distinct content rows + top/middle/bottom color landmarks + blank gap
        for y in range(20, doc_h - 30, 44):
            if 520 <= y <= 620:
                continue  # 100px blank whitespace gap
            bar_w = 140 + ((y * 53) % 360)
            dd.rectangle((40, y, 40 + bar_w, y + 14), fill=(28, 34, 48))
            dd.rectangle((40, y + 20, 40 + (bar_w // 2), y + 26), fill=(110, 120, 140))
        # Exact color landmarks at top (y=30..44), mid (y=680..696), bottom (y=1140..1156)
        dd.rectangle((460, 30, 580, 44), fill=(220, 38, 38))       # Top red landmark
        dd.rectangle((460, 680, 580, 696), fill=(22, 163, 74))     # Mid green landmark
        dd.rectangle((460, 1140, 580, 1156), fill=(37, 99, 235))   # Bottom blue landmark

        viewport_h = win_h - header_h - footer_h  # 404 px

        def render_frame(scroll_y: int, with_hover: bool):
            frame = Image.new('RGB', (win_w, win_h), (250, 251, 253))
            frame.paste(doc.crop((0, scroll_y, win_w, scroll_y + viewport_h)), (0, header_h))
            fd = ImageDraw.Draw(frame)
            if with_hover:
                # Simulated 8% row hover wash in upper third (y=130..166)
                band = frame.crop((24, 130, win_w - 28, 166))
                band = Image.blend(band, Image.new('RGB', band.size, (66, 99, 235)), 0.08)
                frame.paste(band, (24, 130))
            # Stationary 48px unified header (distinct slate) & 28px status footer (distinct gold marker)
            fd.rectangle((0, 0, win_w, header_h - 1), fill=(34, 42, 62))
            fd.rectangle((0, win_h - footer_h, win_w, win_h), fill=(235, 224, 180))
            # Rounded bottom corner wallpaper pixels (magenta sentinel in 12x12 bottom corners)
            fd.rectangle((0, win_h - 10, 10, win_h), fill=(210, 20, 190))
            fd.rectangle((win_w - 10, win_h - 10, win_w, win_h), fill=(210, 20, 190))
            # Moving vertical scrollbar thumb on right edge
            sb_y = header_h + 6 + int((scroll_y / 800.0) * (viewport_h - 72))
            fd.rectangle((win_w - 12, sb_y, win_w - 4, sb_y + 60), fill=(150, 158, 175))
            return frame

        offsets = [0, 173, 358, 541, 719, 772]  # Final step clamps at 53px
        frames = [render_frame(off, with_hover=(idx > 0)) for idx, off in enumerate(offsets)]

        stitcher = capture.ScrollStitcher(frames[0], scale=1.0)
        deltas = [stitcher.add_frame(f) for f in frames[1:]]
        self.assertEqual(deltas, [173, 185, 183, 178, 53])
        self.assertEqual(stitcher.frame_count, 6)

        stitched = stitcher.finalize()
        self.assertEqual(stitched.size, (win_w, win_h + 772))

        # 1. Top header present at top (y=20) and NEVER repeated mid-image
        self.assertEqual(stitched.getpixel((100, 20)), (34, 42, 62))
        for y in range(header_h + 4, stitched.height - footer_h - 4):
            self.assertNotEqual(stitched.getpixel((100, y)), (34, 42, 62), f'Header leaked at y={y}')
            self.assertNotEqual(stitched.getpixel((100, y)), (235, 224, 180), f'Footer leaked at y={y}')
            self.assertNotEqual(stitched.getpixel((4, y)), (210, 20, 190), f'Bottom corner leaked at y={y}')

        # 2. Bottom footer and bottom corner sentinel present once at very bottom
        self.assertEqual(stitched.getpixel((100, stitched.height - 14)), (235, 224, 180))
        self.assertEqual(stitched.getpixel((4, stitched.height - 4)), (210, 20, 190))

        # 3. Top red, middle green, and bottom blue landmarks sit at exact stitched y = header_h + doc_y!
        self.assertEqual(stitched.getpixel((500, header_h + 36)), (220, 38, 38))
        self.assertEqual(stitched.getpixel((500, header_h + 688)), (22, 163, 74))
        self.assertEqual(stitched.getpixel((500, header_h + 1148)), (37, 99, 235))

        # 4. Right scrollbar gutter has zero repeated mid-image scrollbar thumbs!
        for y in range(header_h + 40, stitched.height - footer_h - 40):
            self.assertNotEqual(stitched.getpixel((win_w - 8, y)), (150, 158, 175),
                                f'Repeated scrollbar thumb artifact at y={y}')

    def test_scroll_stitcher_height_cap_and_non_scrollable_fallback(self):
        from PIL import Image, ImageDraw

        base = Image.new('RGB', (400, 300), (245, 247, 250))
        d = ImageDraw.Draw(base)
        d.rectangle((0, 0, 400, 47), fill=(40, 48, 68))
        d.rectangle((60, 120, 320, 140), fill=(25, 30, 42))
        d.rectangle((0, 276, 400, 300), fill=(220, 210, 170))

        # Identical frame (at bottom / non-scrollable) -> dy == 0, single frame preserved intact
        s_static = capture.ScrollStitcher(base)
        self.assertEqual(s_static.add_frame(base.copy()), 0)
        self.assertEqual(s_static.frame_count, 1)
        out_static = s_static.finalize()
        self.assertEqual(out_static.size, (400, 300))
        self.assertEqual(out_static.tobytes(), base.tobytes())

        # Uncorrelated dynamic noise (e.g. playing video) -> rejected cleanly as dy == 0
        v1 = Image.effect_noise((400, 300), 80).convert('RGB')
        v2 = Image.effect_noise((400, 300), 80).convert('RGB')
        self.assertEqual(capture.detect_scroll_shift(v1, v2)[0], 0)

        # Height cap preserves bottom footer
        tall_doc = Image.new('RGB', (400, 1600), (252, 252, 254))
        td = ImageDraw.Draw(tall_doc)
        for y in range(16, 1580, 32):
            td.rectangle((32, y, 120 + (y * 29) % 240, y + 12), fill=(24, 28, 40))

        def mk_frame(sy):
            im = Image.new('RGB', (400, 300), (252, 252, 254))
            im.paste(tall_doc.crop((0, sy, 400, sy + 228)), (0, 48))
            fd = ImageDraw.Draw(im)
            fd.rectangle((0, 0, 400, 47), fill=(40, 48, 68))
            fd.rectangle((0, 276, 400, 300), fill=(220, 210, 170))
            return im

        s_capped = capture.ScrollStitcher(mk_frame(0), max_height=620)
        for off in (120, 240, 360):
            dy = s_capped.add_frame(mk_frame(off))
            self.assertGreater(dy, 0)
            if s_capped.reached_limit:
                break
        self.assertTrue(s_capped.reached_limit)
        capped_img = s_capped.finalize()
        self.assertEqual(capped_img.size, (400, 620))
        self.assertEqual(capped_img.getpixel((100, 610)), (220, 210, 170))

    def test_choose_window_scroll_point_and_one_shot_scroll_dispatch(self):
        out = {'name': 'eDP-1', 'x': 0, 'y': 0, 'width': 1600, 'height': 1000}
        win = (200, 100, 800, 600)
        # Default LTR lands at 58% width, 30% height (below 48px header, above lower-half strip)
        sx, sy = capture.choose_window_scroll_point(win, out)
        self.assertEqual(sx, 200 + round(800 * 0.58))
        self.assertEqual(sy, 100 + round(600 * 0.30))
        # RTL mirrors horizontally to 42%
        sx_rtl, _ = capture.choose_window_scroll_point(win, out, rtl=True)
        self.assertEqual(sx_rtl, 200 + round(800 * 0.42))
        # Clicking the titlebar (y=112) clamps down below the 48px header while keeping clicked column x=310
        cx, cy = capture.choose_window_scroll_point(win, out, pick_point=(310, 112))
        self.assertEqual(cx, 310)
        self.assertGreaterEqual(cy, 200)

        # Dispatching ['scroll', True] auto-selects Screenshot + Window and resets on completion
        svc = capture.Capture.__new__(capture.Capture)
        svc.demo = capture.DemoMode(svc)
        svc.personal = False
        svc.state = 'idle'
        svc.error = False
        svc.copy_error = ''
        svc.status_note = ''
        svc.channel = object()
        svc.prefs = capture.load_preferences(False)
        svc.scroll_window = False
        svc.selected_window_point = (310, 240)
        svc.selected_region = None
        svc.selected_window = None
        svc.scroll_frames = 0
        svc._starting_capture = False
        svc.recording_mic_muted = False
        svc.recording_webcam_hidden = False
        svc.inputs = {}
        svc.feedback_timer = 0
        svc._sync_live_previews = Mock()
        svc.publish = Mock()
        svc._set_state = Mock()
        svc._update_indicator_tooltip = Mock()

        self.assertEqual(svc.prefs['mode'], 'screen')
        svc._dispatch(svc.channel, ['scroll', True])
        self.assertTrue(svc.scroll_window)
        self.assertEqual(svc.prefs['mode'], 'window')
        self.assertEqual(svc.prefs['kind'], 'screenshot')

        # Switching target away from window turns scroll_window off
        svc._dispatch(svc.channel, ['mode', 'selection'])
        self.assertFalse(svc.scroll_window)
        self.assertIsNone(svc.selected_window_point)

        # Re-enabling and completing a save resets one-shot scroll_window to False
        svc._dispatch(svc.channel, ['scroll', True])
        self.assertTrue(svc.scroll_window)
        with patch('capture.GLib') as glib:
            glib.timeout_add.return_value = 1
            svc.desktop = Mock()
            svc._finish_saved(Path('/tmp/Screenshot 2026-12-21.png'))
        self.assertFalse(svc.scroll_window)
        # The panel has closed, so a notification says where the picture is and leads there.
        notice = svc.desktop.notifications.shell_notice.call_args.kwargs
        self.assertEqual((notice['summary'], notice['body']), ('Screenshot saved in tmp', 'Screenshot 2026-12-21.png'))
        with patch.object(svc, '_reveal') as reveal:
            notice['opens']()
            reveal.assert_not_called()
            svc.desktop.settings.error.assert_called_once_with('“Screenshot 2026-12-21.png” is no longer in tmp.')
            with tempfile.NamedTemporaryFile(suffix='.png') as kept:
                svc._tell_saved(Path(kept.name))
                svc.desktop.notifications.shell_notice.call_args.kwargs['opens']()
                reveal.assert_called_once_with(Path(kept.name))

    def test_recording_elapsed_clock_and_agc_meter_helpers(self):
        self.assertEqual(capture.format_recording_elapsed(-5), '00:00')
        self.assertEqual(capture.format_recording_elapsed(0), '00:00')
        self.assertEqual(capture.format_recording_elapsed(59), '00:59')
        self.assertEqual(capture.format_recording_elapsed(60), '01:00')
        self.assertEqual(capture.format_recording_elapsed(3599), '59:59')
        self.assertEqual(capture.format_recording_elapsed(3600), '1:00:00')
        self.assertEqual(capture.format_recording_elapsed(7514), '2:05:14')

        # Raw passthrough when AGC is disabled
        p_raw, g_raw = capture.estimate_mic_meter_peak(0.04, agc_enabled=False, gain_state=6.0)
        self.assertAlmostEqual(p_raw, 0.04, places=5)
        self.assertEqual(g_raw, 6.0)

        # Below-gate background noise is suppressed instead of chattering the meter
        p_noise, g_noise = capture.estimate_mic_meter_peak(0.004, agc_enabled=True, gain_state=8.0)
        self.assertLess(p_noise, 0.002)
        self.assertEqual(g_noise, 8.0)

        # Sustained quiet voice (~ -30.5 dBFS peak) converges to healthy meter presence
        gain = 6.0
        p_quiet = 0.0
        for _ in range(12):
            p_quiet, gain = capture.estimate_mic_meter_peak(0.03, agc_enabled=True, gain_state=gain)
        self.assertGreater(p_quiet, 0.35)
        self.assertGreater(gain, 10.0)

        # Sudden loud speech (~ -0.4 dBFS) smoothly limits below -1.0 dBFS (0.891)
        p_loud, g_loud = capture.estimate_mic_meter_peak(0.95, agc_enabled=True, gain_state=gain)
        self.assertLessEqual(p_loud, 0.891)
        self.assertLess(g_loud, gain)

    def test_usable_recording_and_disk_space_guards(self):
        with tempfile.TemporaryDirectory() as tmp:
            mp4 = Path(tmp) / 'long-session.mp4'
            mp4.write_bytes(b'fragmented-mp4-bytes')

            # Fragmented Hybrid MP4 with N/A stream duration but valid 2-hour format duration
            hybrid_probe = json.dumps({
                'streams': [{'codec_type': 'video', 'duration': 'N/A', 'nb_frames': 'N/A'}],
                'format': {'duration': '7204.250000'},
            })
            with patch('capture.subprocess.check_output', return_value=hybrid_probe):
                self.assertTrue(capture.usable_recording(mp4))

            empty_probe = json.dumps({
                'streams': [{'codec_type': 'video', 'duration': 'N/A', 'nb_frames': '0'}],
                'format': {'duration': '0.000000'},
            })
            with patch('capture.subprocess.check_output', return_value=empty_probe):
                self.assertFalse(capture.usable_recording(mp4))

            # Pre-flight disk check refuses recording start cleanly before launching processes
            svc = capture.Capture.__new__(capture.Capture)
            svc.prefs = {'videosDir': tmp, 'micAgc': True}
            svc.inputs = {}
            svc.out = Path(tmp) / 'logs'
            svc._failed = Mock()
            with patch('capture.free_disk_bytes', return_value=16 * 1024 * 1024):
                svc._launch_recording(Path('/opt/lumen/lumen-screencast'), None, None, True, capture.SOFTWARE_ENCODER, '+hybrid_fragmented')
            svc._failed.assert_called_once()
            self.assertIn('disk space', svc._failed.call_args.args[0])

            # Mid-recording watchdog stops gracefully and finalizes before ENOSPC corrupts moov
            svc.state = 'recording'
            svc.locked = lambda: False
            svc.ffmpeg_proc = Mock(poll=Mock(return_value=None))
            svc.screencopy_proc = Mock(poll=Mock(return_value=None))
            svc.active_record_path = mp4
            svc._last_disk_check = time.monotonic() - 6.0
            svc._low_disk_notice = ''
            svc.stop_recording = Mock()
            with patch('capture.free_disk_bytes', return_value=12 * 1024 * 1024):
                keep_watching = svc._watch_recording()
            self.assertFalse(keep_watching)
            self.assertIn('Low disk space', svc._low_disk_notice)
            svc.stop_recording.assert_called_once_with(interrupted=False)

    def _recorder(self, tmp):
        svc = capture.Capture.__new__(capture.Capture)
        svc.state, svc.desktop, svc.out, svc.stopped = 'recording', None, Path(tmp), False
        svc.screencopy_proc = svc.ffmpeg_proc = svc.audio_follow_proc = svc._finishing = None
        svc.active_record_path, svc._record_segments = None, []
        return svc

    def test_the_recorder_s_summary_reaches_the_session_log(self):
        said = 'lumen-screencast: recorded 590 frames and 10 copies with libx264 at 30 a second'
        with tempfile.TemporaryDirectory() as tmp:
            svc = self._recorder(tmp)
            with patch('sys.stderr', new_callable=io.StringIO) as log:
                svc._log_recorder_summary()         # no recording was made
                Path(tmp, 'capture-recording.log').write_text(f'[aac @ 0x1] a muxer line\n{said}\n')
                svc._log_recorder_summary()
        self.assertEqual(log.getvalue(), said + '\n')

    def test_signing_out_never_waits_for_a_recording_or_loses_it(self):
        """The recorder is told to stop. ffmpeg then has all the time it needs, without the shell."""
        real = capture.build_mux_command
        slow = lambda path, **options: ['bash', '-c', '"$@"; sleep 2; touch "$0.whole"', str(path), *real(path, **options)]
        spec = dict(helper='', region=None, output_name='', pointer=False, encoder=capture.SOFTWARE_ENCODER,
                    hybrid_flags=capture.ffmpeg_hybrid_movflags(), device_audio=None, mic_audio=None, mic_agc=False)
        with tempfile.TemporaryDirectory() as tmp, \
                patch.object(capture, 'build_recorder_command', return_value=recorder_stand_in()), \
                patch.object(capture, 'build_mux_command', side_effect=slow):
            svc = self._recorder(tmp)
            first, second = Path(tmp, 'Screencast.mp4'), Path(tmp, '.Screencast.part001.mp4')
            first.write_bytes(b'before the pause')
            self.assertTrue(svc._start_recording_segment(spec, second))
            pictures, writer = svc.screencopy_proc, svc.ffmpeg_proc
            self.addCleanup(pictures.wait, 5)
            self.assertEqual(os.getsid(writer.pid), writer.pid)
            svc.active_record_path, svc._record_segments = first, [first, second]
            time.sleep(1)
            started = time.monotonic()
            svc._leave_recording()
            self.assertLess(time.monotonic() - started, .5)
            self.assertIsNone(writer.poll())
            self.assertEqual(writer.wait(10), 0)
            self.assertTrue(Path(tmp, '.Screencast.part001.mp4.whole').exists())
            self.assertTrue(capture.usable_recording(Path(tmp, 'Screencast (part 2).mp4')))
            self.assertTrue(first.exists())

    def test_signing_out_while_parts_are_joined_leaves_them_in_sight(self):
        with tempfile.TemporaryDirectory() as tmp:
            svc = self._recorder(tmp)
            parts = [Path(tmp, 'Screencast.mp4'), Path(tmp, '.Screencast.part001.mp4')]
            for part in (*parts, *capture.joining_files(parts[0])):
                part.write_bytes(b'footage')
            svc._finishing = parts, parts[0]
            svc._leave_recording()
            left = sorted(p.name for p in Path(tmp).iterdir())
            self.assertEqual(len(left), 2)
            self.assertFalse([name for name in left if name.startswith('.')])

    def test_restarting_waits_for_the_recording_but_not_for_good(self):
        with tempfile.TemporaryDirectory() as tmp:
            svc = self._recorder(tmp)
            svc.stop_recording = lambda: setattr(svc, '_finishing', ([Path(tmp, 'a.mp4')], Path(tmp, 'a.mp4')))
            ticks, ready = [], Mock()
            with patch.object(capture.GLib, 'timeout_add', side_effect=lambda ms, tick: ticks.append(tick)):
                svc.save_recording_then(ready, seconds=60)
                self.assertTrue(ticks[0]())
                ready.assert_not_called()
                svc._finishing = None
                self.assertFalse(ticks[0]())
                ready.assert_called_once()
                svc.save_recording_then(ready, seconds=0)
            self.assertEqual(ready.call_count, 2)

    def test_locking_ends_the_picker_and_opens_nothing(self):
        svc = capture.Capture.__new__(capture.Capture)
        svc.stopped, svc.preparing, svc.pending_timer, svc.countdown_timer = False, None, 0, 0
        svc.locked, svc.state, svc._opening, svc.channel = (lambda: True), 'picking', None, None
        svc.overlay = Mock(mode='selection')
        svc._scroll_abort_event, svc._scroll_stop_event = threading.Event(), threading.Event()
        for name in ('restore_privacy', '_dismiss_resume_prompt', '_clear_inspect_state', '_sync_live_previews', 'with_outputs'):
            setattr(svc, name, Mock())
        svc._lock_changed(None, None, None, capture.Gio.FileMonitorEvent.CREATED)
        svc.overlay._finish.assert_called_once_with(None)
        svc.show_dialog()
        svc.with_outputs.assert_not_called()

    def _finish(self, tmp, segments, *, state='recording', interrupted=False, usable=True, joined=True):
        svc = capture.Capture.__new__(capture.Capture)
        svc.state, svc.desktop, svc._resume_prompt_mode, svc.out = state, None, None, Path(tmp)
        svc.screencopy_proc = svc.ffmpeg_proc = None if state == 'paused' else Mock(poll=Mock(return_value=0), returncode=0)
        svc._pause_done, svc._pause_ok = None, True
        svc.active_record_path, svc._record_segments = segments[0], segments
        svc._low_disk_notice = ''
        svc._saved, svc._failed, svc._set_state = Mock(), Mock(), Mock()
        svc._dismiss_resume_prompt = svc._stop_audio_output_follower = svc._sync_live_previews = Mock()
        told = threading.Event()
        with patch.object(capture, 'usable_recording', return_value=usable), \
                patch.object(capture, 'concat_recording_segments',
                             side_effect=lambda parts, out: joined or len(parts) == 1), \
                patch.object(capture.GLib, 'idle_add', side_effect=lambda fn, *a: (fn(*a), told.set())):
            svc.stop_recording(interrupted=interrupted)
            self.assertTrue(told.wait(3))
        return svc

    def test_a_recording_that_cannot_be_joined_is_not_left_hidden(self):
        with tempfile.TemporaryDirectory() as tmp:
            parts = [Path(tmp, 'Screencast.mp4'), Path(tmp, '.Screencast.part001.mp4'), Path(tmp, '.Screencast.part002.mp4')]
            for part in parts:
                part.write_bytes(b'footage')
            Path(tmp, 'Screencast (part 2).mp4').write_bytes(b'mine')
            svc = self._finish(tmp, parts, state='paused', joined=False)
            svc._failed.assert_not_called()
            self.assertIn('3 parts', svc._saved.call_args.kwargs['detail'])
            self.assertEqual(sorted(p.name for p in Path(tmp).iterdir()), [
                'Screencast (part 2).mp4', 'Screencast (part 3).mp4', 'Screencast (part 4).mp4', 'Screencast.mp4'])
            self.assertEqual(Path(tmp, 'Screencast (part 2).mp4').read_bytes(), b'mine')

    def test_an_interrupted_recording_is_saved_when_it_can_be_played(self):
        with tempfile.TemporaryDirectory() as tmp:
            part = Path(tmp, 'Screencast.mp4')
            part.write_bytes(b'footage')
            svc = self._finish(tmp, [part], interrupted=True)
            svc._saved.assert_called_once()
            svc = self._finish(tmp, [part], interrupted=True, usable=False)
            svc._saved.assert_not_called()
            svc._failed.assert_called_once()

    def test_the_recorder_stops_with_the_shell(self):
        # A shell that dies has no stop button left, and the microphone would stay on.
        code = ('import subprocess, sys; sys.path.insert(0, sys.argv[1]); import capture; '
                'p = subprocess.Popen(["sleep", "30"], preexec_fn=capture._end_with_shell); '
                'print(p.pid, flush=True); sys.stdin.read()')
        shell = subprocess.Popen([sys.executable, '-B', '-c', code, str(Path(__file__).parent)],
                                 stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        pid = int(shell.stdout.readline())
        self.assertTrue(Path(f'/proc/{pid}').exists())
        shell.kill()
        shell.communicate()
        deadline = time.monotonic() + 3
        def running():
            try:
                return Path(f'/proc/{pid}/stat').read_text().split()[2] != 'Z'
            except (FileNotFoundError, ProcessLookupError):  # Gone, even while it is being read.
                return False
        while running():
            self.assertLess(time.monotonic(), deadline)
            time.sleep(.02)

    def test_locking_during_inspect_neither_sticks_nor_copies(self):
        with tempfile.TemporaryDirectory() as tmp:
            svc = capture.Capture.__new__(capture.Capture)
            svc.runtime, svc.stopped, svc.state = Path(tmp), False, 'idle'
            svc._inspect_gen = svc._inspect_running = svc.inspect_seq = 0
            svc.last_inspect = svc.last_inspect_png = svc.channel = svc.preparing = svc.pending_timer = svc.overlay = None
            svc.desktop = None
            svc._starting_capture = False
            svc._scroll_abort_event = svc._scroll_stop_event = threading.Event()
            svc._helper_binary = lambda: Path('/none')
            svc._set_state = lambda state, *a: setattr(svc, 'state', state)
            svc.restore_privacy = svc._dismiss_resume_prompt = svc._sync_live_previews = Mock()
            jobs = []
            svc.pool = Mock(submit=lambda work: Mock(add_done_callback=lambda done: jobs.append((work, done))))
            answer = Mock()
            svc.run_cli_inspect(mode='screen', region=None, output_name=None, outputs=[], copy=True, on_done=answer)
            self.assertEqual(svc.state, 'capturing')
            (svc.runtime / 'locked').touch()
            with patch.dict(os.environ, {'LUMEN_RUN': tmp}), \
                    patch.object(capture.GLib, 'idle_add', side_effect=lambda fn, *a: fn(*a)), \
                    patch.object(capture, 'capture_inspect_png'), \
                    patch.object(capture, 'inspect_image', return_value=dict(
                        text='secret', codes=[], dominant_hex='#000', width=1, height=1)), \
                    patch.object(capture, 'copy_text_to_clipboard') as copy:
                svc._lock_changed(None, None, None, capture.Gio.FileMonitorEvent.CREATED)
                self.assertEqual(svc.state, 'idle')
                work, done = jobs[0]
                reply = work()
                done(Mock(exception=lambda: None, result=lambda: reply))
                copy.assert_not_called()
            self.assertIn('locked', answer.call_args.args[0]['error'])

    def test_pause_resume_state_machine_and_elapsed_clock(self):
        with tempfile.TemporaryDirectory() as tmp:
            out_path = Path(tmp) / 'demo.mp4'
            out_path.write_bytes(b'seg0')

            svc = capture.Capture.__new__(capture.Capture)
            svc.demo = capture.DemoMode(svc)
            svc.demo.confirmed = frozenset({'history'})
            svc.state = 'recording'
            svc.stopped = False
            svc.locked = lambda: False
            svc.inputs = {'micAudio': 'usb_mic'}
            svc.prefs = {'videosDir': tmp, 'micAgc': True, 'clipboard': False}
            svc.out = Path(tmp) / 'logs'
            svc.cli = None
            svc.desktop = None
            svc.reopen = False
            svc.elapsed_timer = 0
            svc.countdown_left = 0
            svc.record_started_at = 100.0
            svc._record_segment_started_at = 100.0
            svc._record_elapsed_base = 0.0
            svc._record_segments = [out_path]
            svc._record_spec = {
                'helper': Path('/opt/lumen/lumen-screencast'),
                'region': None, 'output_name': 'eDP-1', 'pointer': True,
                'encoder': capture.SOFTWARE_ENCODER,
                'hybrid_flags': '+hybrid_fragmented',
                'device_audio': None, 'mic_audio': 'usb_mic', 'mic_agc': True,
                'out_path': out_path,
            }
            svc.active_record_path = out_path
            svc._pause_done = None
            svc._pause_ok = True
            svc._resuming_recording = False
            svc._resume_prompt_mode = None
            svc.recording_mic_muted = True
            svc.source_mic_muted = False
            svc.recording_webcam_hidden = False
            svc.audio_follow_proc = None
            svc._audio_follow_wake = None
            svc._last_disk_check = 0.0
            svc._low_disk_notice = ''
            svc.runtime = Path(tmp)
            svc._sync_live_previews = Mock()
            svc._update_indicator_tooltip = Mock()
            svc._apply_recording_mic_mute = Mock()

            fake_sc = Mock(poll=Mock(return_value=0), returncode=0, wait=Mock(return_value=0))
            fake_ff = Mock(poll=Mock(return_value=0), returncode=0, wait=Mock(return_value=0), pid=4242)
            svc.screencopy_proc = fake_sc
            svc.ffmpeg_proc = fake_ff

            # Pause after 12s of active recording
            with patch.object(capture.time, 'monotonic', return_value=112.0), \
                    patch.object(capture.GLib, 'timeout_add', return_value=0):
                svc.pause_recording()
                self.assertEqual(svc.state, 'paused')
                self.assertFalse(svc.demo.confirmed)
                self.assertEqual(svc.pause_indicator(), (True, 'Resume', 'Resume recording'))
                self.assertEqual(svc.indicator()[1], '00:12 · Paused')
                if svc._pause_done is not None:
                    svc._pause_done.wait(timeout=3)
                self.assertTrue(svc._pause_ok)

            # Even 60s later while paused, elapsed time stays frozen at 00:12
            with patch.object(capture.time, 'monotonic', return_value=172.0):
                self.assertEqual(svc._recording_elapsed_seconds(), 12)
                self.assertEqual(svc.indicator()[1], '00:12 · Paused')

            # Resume launches segment 1, restores muted mic, and resumes clock from 00:12
            resumed_ff = Mock(pid=5151, poll=Mock(return_value=None))
            def fake_start(spec, seg_path, append_log=False):
                seg_path.write_bytes(b'seg1')
                svc.screencopy_proc = Mock(poll=Mock(return_value=None), returncode=0, wait=Mock(return_value=0))
                svc.ffmpeg_proc = resumed_ff
                return True

            svc._start_recording_segment = Mock(side_effect=fake_start)
            done_resume = threading.Event()
            def run_idle(fn, *args):
                fn(*args)
                done_resume.set()
                return 0

            with patch.object(capture, 'free_disk_bytes', return_value=5 * 1024**3), \
                    patch.object(capture.time, 'monotonic', return_value=172.0), \
                    patch.object(capture.GLib, 'timeout_add', return_value=0), \
                    patch.object(capture.GLib, 'idle_add', side_effect=run_idle), \
                    patch.object(svc, '_check_resume_inputs', return_value={
                        'missing_display': None, 'missing_mic': None, 'missing_webcam': None,
                    }):
                svc.resume_recording()
                self.assertTrue(done_resume.wait(timeout=3))
                self.assertEqual(svc.state, 'recording')
                self.assertEqual(len(svc._record_segments), 2)
                self.assertEqual(svc._record_segments[1].name, '.demo.part001.mp4')
                svc._apply_recording_mic_mute.assert_called_once_with(5151, 'usb_mic', True, retries=8)

            # 8 seconds after resume -> total elapsed is 12 + 8 = 20s
            with patch.object(capture.time, 'monotonic', return_value=180.0):
                self.assertEqual(svc._recording_elapsed_seconds(), 20)
                self.assertEqual(svc.indicator()[1], '00:20')

    def test_resume_disconnected_devices_shows_recovery_dialog_and_handles_choices(self):
        with tempfile.TemporaryDirectory() as tmp:
            out_path = Path(tmp) / 'dock-demo.mp4'
            out_path.write_bytes(b'seg0')

            svc = capture.Capture.__new__(capture.Capture)
            svc.state = 'paused'
            svc.stopped = False
            svc.locked = lambda: False
            svc.inputs = {'micAudio': 'usb_mic', 'webcam': {'device': '/dev/video0', 'label': 'Logitech Brio'}}
            svc.prefs = {'videosDir': tmp, 'micAgc': True, 'clipboard': False}
            svc.out = Path(tmp) / 'logs'
            svc.desktop = Mock()
            svc.desktop.layers.dialogs = Mock()
            svc.active_record_path = out_path
            svc._record_segments = [out_path]
            svc._record_elapsed_base = 312.0
            svc._record_segment_started_at = 0.0
            svc.record_started_at = 0.0
            svc._pause_done = None
            svc._pause_ok = True
            svc._resuming_recording = False
            svc._resume_prompt_mode = None
            svc._record_spec = {
                'helper': Path('/opt/lumen/lumen-screencast'),
                'region': None, 'output_name': 'DP-1', 'output_label': 'DP-1',
                'pointer': True, 'encoder': capture.HARDWARE_ENCODER,
                'hybrid_flags': '+hybrid_fragmented',
                'device_audio': None, 'mic_audio': 'usb_mic', 'mic_label': 'Studio USB Mic',
                'mic_agc': True, 'webcam_label': 'Logitech Brio',
                'out_path': out_path,
            }
            svc.stop_recording = Mock()

            # 1. Undocked (display + mic + webcam gone): presents Keep Paused vs Stop & Save
            ev = threading.Event()
            def run_idle(fn, *args):
                fn(*args)
                ev.set()
                return 0

            with patch.object(capture, 'discover_outputs', return_value=[{'name': 'eDP-1', 'x': 0, 'y': 0, 'width': 1920, 'height': 1080}]), \
                    patch.object(capture, 'discover_audio_sources', return_value={'mics': []}), \
                    patch.object(capture, 'discover_webcams', return_value=[]), \
                    patch.object(capture.GLib, 'idle_add', side_effect=run_idle):
                svc.resume_recording()
                self.assertTrue(ev.wait(timeout=3))

            self.assertEqual(svc.state, 'paused')
            self.assertEqual(svc._resume_prompt_mode, 'blocking')
            dlg = svc.desktop.layers.dialogs.offer_capture_resume
            dlg.assert_called_once()
            title, body = dlg.call_args.args
            self.assertEqual(title, 'Recording devices disconnected')
            self.assertIn('DP-1', body)
            self.assertIn('Studio USB Mic', body)
            self.assertIn('05:12', body)
            self.assertEqual(dlg.call_args.kwargs['primary'], 'Stop & Save')
            self.assertEqual(dlg.call_args.kwargs['secondary'], 'Keep Paused')
            self.assertIsNone(dlg.call_args.kwargs['tertiary'])

            # Choosing Keep Paused leaves recording safely paused without stopping
            svc.answer_resume_prompt('cancel')
            self.assertEqual(svc.state, 'paused')
            svc.stop_recording.assert_not_called()

            # Choosing Stop & Save cleanly finalizes the completed pre-pause recording
            svc._resume_prompt_mode = 'blocking'
            svc.answer_resume_prompt('primary')
            svc.stop_recording.assert_called_once_with(interrupted=False)

            # 2. Webcam-only disconnect: offers Resume Without Cam, Keep Paused, and Stop & Save
            dlg.reset_mock()
            svc.stop_recording.reset_mock()
            ev.clear()
            with patch.object(capture, 'discover_outputs', return_value=[{'name': 'DP-1', 'x': 0, 'y': 0, 'width': 1920, 'height': 1080}]), \
                    patch.object(capture, 'discover_audio_sources', return_value={'mics': [{'id': 'usb_mic', 'available': True}]}), \
                    patch.object(capture, 'discover_webcams', return_value=[]), \
                    patch.object(capture.GLib, 'idle_add', side_effect=run_idle):
                svc.resume_recording()
                self.assertTrue(ev.wait(timeout=3))

            self.assertEqual(svc._resume_prompt_mode, 'webcam_only')
            self.assertEqual(dlg.call_args.kwargs['primary'], 'Resume Without Cam')
            self.assertEqual(dlg.call_args.kwargs['secondary'], 'Keep Paused')
            self.assertEqual(dlg.call_args.kwargs['tertiary'], 'Stop & Save')

            with patch.object(svc, 'resume_recording') as resume_again:
                svc.answer_resume_prompt('primary')
                self.assertNotIn('webcam', svc.inputs)
                resume_again.assert_called_once_with(skip_webcam_check=True)

    @unittest.skipIf(not shutil.which('ffmpeg') or not shutil.which('ffprobe'), 'ffmpeg/ffprobe unavailable')
    def test_concat_recording_segments_lossless_hybrid_mp4_av(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            seg0 = root / 'Recording 2026-12-23 at 15.05.17.mp4'
            seg1 = root / '.Recording 2026-12-23 at 15.05.17.part001.mp4'
            for idx, seg in enumerate((seg0, seg1)):
                freq = 330 if idx == 0 else 440
                subprocess.run([
                    'ffmpeg', '-hide_banner', '-loglevel', 'error', '-y',
                    '-f', 'lavfi', '-i', 'testsrc2=size=320x180:rate=30:duration=1.0',
                    '-f', 'lavfi', '-i', f'sine=frequency={freq}:sample_rate=48000:duration=1.0',
                    '-c:v', 'libx264', '-preset', 'ultrafast', '-pix_fmt', 'yuv420p', '-g', '30',
                    '-c:a', 'aac', '-b:a', '128k', '-ac', '2', '-ar', '48000',
                    '-movflags', '+hybrid_fragmented', '-frag_duration', '2000000',
                    '-f', 'mp4', str(seg),
                ], check=True)

            ok = capture.concat_recording_segments([seg0, seg1], seg0)
            self.assertTrue(ok)
            self.assertTrue(seg0.is_file())
            self.assertFalse(seg1.exists())
            self.assertFalse((root / '.Recording 2026-12-23 at 15.05.17.concat.txt').exists())

            info = json.loads(subprocess.check_output([
                'ffprobe', '-v', 'error', '-show_entries', 'format=duration:stream=codec_type',
                '-of', 'json', str(seg0),
            ], text=True))
            stream_types = {s['codec_type'] for s in info['streams']}
            self.assertEqual(stream_types, {'video', 'audio'})
            dur = float(info['format']['duration'])
            self.assertGreaterEqual(dur, 1.8)
            self.assertLessEqual(dur, 2.3)

    @unittest.skipIf(not shutil.which('ffmpeg'), 'ffmpeg unavailable')
    def test_mic_agc_dsp_normalizes_quiet_voice_gates_noise_and_mixes_without_cut(self):
        import array
        import math

        sr = 48000

        def synth_pcm(seconds: float, voice_amp: float) -> bytes:
            n = int(sr * seconds)
            samples = array.array('h')
            for i in range(n):
                t = i / sr
                # 45 Hz desk rumble (-42 dBFS) + deterministic room hiss (~ -54 dBFS)
                rumble = 0.008 * math.sin(2.0 * math.pi * 45.0 * t)
                hiss = 0.002 * math.sin(2.0 * math.pi * 3187.0 * t + math.sin(2.0 * math.pi * 97.0 * t))
                sig = rumble + hiss
                if voice_amp > 0.0:
                    # Speech-like syllabic envelope (3.5 Hz) over 165 Hz fundamental + formants
                    env = 0.45 + 0.55 * max(0.0, math.sin(2.0 * math.pi * 3.5 * t))
                    voiced = (
                        0.60 * math.sin(2.0 * math.pi * 165.0 * t)
                        + 0.28 * math.sin(2.0 * math.pi * 330.0 * t)
                        + 0.12 * math.sin(2.0 * math.pi * 990.0 * t)
                    )
                    sig += voice_amp * env * voiced
                s = max(-32767, min(32767, int(round(sig * 32767.0))))
                samples.append(s)
            return samples.tobytes()

        def measure_dbfs(pcm_bytes: bytes, skip_sec: float = 0.35) -> tuple[float, float]:
            arr = array.array('h')
            arr.frombytes(pcm_bytes)
            start = min(len(arr), int(sr * skip_sec))
            seg = arr[start:] if start < len(arr) else arr
            sq = sum((x / 32768.0) ** 2 for x in seg) / max(1, len(seg))
            pk = max((abs(x) / 32768.0 for x in seg), default=1e-9)
            rms_db = 20.0 * math.log10(max(1e-9, math.sqrt(sq)))
            peak_db = 20.0 * math.log10(max(1e-9, pk))
            return rms_db, peak_db

        def run_filter(filter_graph: str, inputs: list[bytes]) -> bytes:
            with tempfile.TemporaryDirectory() as tmp:
                cmd = ['ffmpeg', '-hide_banner', '-loglevel', 'error']
                for idx, data in enumerate(inputs):
                    p = Path(tmp) / f'in{idx}.raw'
                    p.write_bytes(data)
                    cmd.extend(['-f', 's16le', '-ar', str(sr), '-ac', '1', '-i', str(p)])
                cmd.extend(['-filter_complex', filter_graph, '-map', '[aout]', '-f', 's16le', '-ac', '1', '-ar', str(sr), 'pipe:1'])
                return subprocess.check_output(cmd, timeout=15)

        # 1. Quiet voice (~ -33 dBFS RMS) is boosted by >= +13 dB into clear broadcast loudness
        quiet_in = synth_pcm(2.2, voice_amp=0.045)
        quiet_in_rms, _ = measure_dbfs(quiet_in)
        quiet_out = run_filter(f'[0:a]{capture.MIC_AGC_FILTER}[aout]', [quiet_in])
        quiet_out_rms, quiet_out_peak = measure_dbfs(quiet_out)
        self.assertLess(quiet_in_rms, -30.0)
        self.assertGreater(quiet_out_rms - quiet_in_rms, 13.0)
        self.assertGreater(quiet_out_rms, -21.0)
        self.assertLess(quiet_out_rms, -11.0)
        self.assertLessEqual(quiet_out_peak, -0.85)

        # 2. Idle pause with 45 Hz rumble + room hiss stays gated (< -48 dBFS RMS, no noise pumping)
        pause_in = synth_pcm(2.0, voice_amp=0.0)
        pause_out = run_filter(f'[0:a]{capture.MIC_AGC_FILTER}[aout]', [pause_in])
        pause_out_rms, _ = measure_dbfs(pause_out)
        self.assertLess(pause_out_rms, -48.0)

        # 3. Loud close-mic voice (~ -6 dBFS peak) is compressed and brickwall-limited without clipping
        loud_in = synth_pcm(2.2, voice_amp=0.80)
        loud_out = run_filter(f'[0:a]{capture.MIC_AGC_FILTER}[aout]', [loud_in])
        loud_out_rms, loud_out_peak = measure_dbfs(loud_out)
        self.assertLessEqual(loud_out_peak, -0.85)
        self.assertLess(abs(loud_out_rms - quiet_out_rms), 6.5)

        # 4. Dual-input mixing (silent system audio + quiet mic) preserves full normalized voice level
        #    without FFmpeg amix's default -6.02 dB cut.
        silent_sys = bytes(len(quiet_in))
        dual_graph = (
            f'[0:a]{capture.AUDIO_SYNC_FILTER}[sysa];'
            f'[1:a]{capture.MIC_AGC_FILTER}[mica];'
            '[sysa][mica]amix=inputs=2:duration=longest:dropout_transition=0:'
            'weights=0.85 1:normalize=0,'
            'alimiter=limit=0.891:attack=5:release=50:level=false[aout]'
        )
        mixed_out = run_filter(dual_graph, [silent_sys, quiet_in])
        mixed_rms, mixed_peak = measure_dbfs(mixed_out)
        self.assertLess(abs(mixed_rms - quiet_out_rms), 0.5)
        self.assertLessEqual(mixed_peak, -0.85)

    @unittest.skipIf(not (shutil.which('ffmpeg') and shutil.which('ffprobe')), 'ffmpeg/ffprobe unavailable')
    def test_hybrid_mp4_clean_and_crash_recovery(self):
        with tempfile.TemporaryDirectory() as tmp:
            flags = capture.ffmpeg_hybrid_movflags()

            # 1. Clean stop, with sound beside the picture
            clean_mp4 = Path(tmp) / 'clean.mp4'
            cmd_clean = capture.build_mux_command(clean_mp4, mic_audio='anullsrc', hybrid_flags=flags)
            mic = cmd_clean.index('pulse')
            cmd_clean[mic:mic + 1] = ['lavfi']
            source = subprocess.Popen(recorder_stand_in(seconds=1.5), stdout=subprocess.PIPE)
            proc = subprocess.Popen(cmd_clean, stdin=source.stdout, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            source.stdout.close()
            _, err = proc.communicate(timeout=30)
            source.wait(timeout=5)
            self.assertEqual(proc.returncode, 0, err.decode('utf-8', 'replace'))
            probe = json.loads(subprocess.check_output(
                ['ffprobe', '-v', 'error', '-show_format', '-show_streams', '-of', 'json', str(clean_mp4)],
                text=True
            ))
            self.assertEqual([stream['codec_name'] for stream in probe['streams']], ['h264', 'aac'])
            self.assertEqual(probe['streams'][0]['width'], 320)
            # The file ends with the picture, though the sound would go on for ever.
            self.assertAlmostEqual(float(probe['format']['duration']), 1.5, delta=0.2)
            self.assertTrue(capture.usable_recording(clean_mp4))

            # 2. Sudden SIGKILL mid-recording -> Hybrid MP4 must still be valid & readable!
            crashed_mp4 = Path(tmp) / 'crashed.mp4'
            cmd_crash = capture.build_mux_command(crashed_mp4, hybrid_flags=flags)
            source = subprocess.Popen(recorder_stand_in(), stdout=subprocess.PIPE)
            proc2 = subprocess.Popen(cmd_crash, stdin=source.stdout, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            source.stdout.close()
            try:
                time.sleep(3.2)
                proc2.send_signal(signal.SIGKILL)
                proc2.wait(timeout=5)
            finally:
                source.kill()
                source.wait(timeout=5)
            self.assertTrue(crashed_mp4.is_file() and crashed_mp4.stat().st_size > 0)
            probe2 = json.loads(subprocess.check_output(
                ['ffprobe', '-v', 'error', '-show_format', '-show_streams', '-of', 'json', str(crashed_mp4)],
                text=True
            ))
            self.assertEqual(probe2['streams'][0]['codec_name'], 'h264')
            self.assertGreater(float(probe2['format']['duration']), 0.5)


@unittest.skipUnless(
    os.getenv('LUMEN_PODMAN_INTEGRATION') and capture.Gtk is not None,
    'Requires isolated two-output headless labwc',
)
class MultiMonitorCaptureIntegrationTests(unittest.TestCase):
    """Exercise native capture selection, grim, and lumen-screencopy across mixed-scale dual displays."""

    def setUp(self):
        self.orig = capture.discover_outputs()
        self.assertGreaterEqual(len(self.orig), 2, 'Expected two headless outputs')
        # HEADLESS-1: 1920x1080 @ 1.5 -> logical 1280x720 at (0, 0)
        # HEADLESS-2: 2560x1440 @ 1.333333 -> logical 1920x1080 at (1280, 0)
        subprocess.run([
            'wlr-randr',
            '--output', 'HEADLESS-1', '--custom-mode', '1920x1080', '--scale', '1.5', '--pos', '0,0',
            '--output', 'HEADLESS-2', '--custom-mode', '2560x1440', '--scale', '1.333333', '--pos', '1280,0',
        ], check=True)
        self._pump(0.25)

    def tearDown(self):
        cmd = ['wlr-randr']
        for out in self.orig:
            cmd.extend([
                '--output', out['name'],
                '--on', '--pos', f"{out['x']},{out['y']}",
                '--scale', f"{out['scale']:.6f}",
            ])
        subprocess.run(cmd, check=False)
        self._pump(0.15)

    @staticmethod
    def _pump(seconds: float):
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            while capture.Gtk.events_pending():
                capture.Gtk.main_iteration_do(False)
            time.sleep(0.01)

    @staticmethod
    def _wait_for(predicate, timeout: float = 4.0):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            while capture.Gtk.events_pending():
                capture.Gtk.main_iteration_do(False)
            if predicate():
                return True
            time.sleep(0.01)
        return False

    @staticmethod
    def _virtual_pointer():
        import socket
        import struct

        sock = socket.socket(socket.AF_UNIX)
        sock.connect(os.path.join(os.environ['XDG_RUNTIME_DIR'], os.environ['WAYLAND_DISPLAY']))

        def send(obj, opcode, *words):
            sock.sendall(struct.pack(f'={len(words)+2}I', obj, (8 + 4 * len(words)) << 16 | opcode, *words))

        send(1, 1, 2)
        send(1, 0, 3)
        iface = b'zwlr_virtual_pointer_manager_v1\0'
        while True:
            obj, hdr = struct.unpack('=II', sock.recv(8, socket.MSG_WAITALL))
            data = sock.recv((hdr >> 16) - 8, socket.MSG_WAITALL)
            if obj == 3:
                break
            if obj == 2 and data[8:8 + len(iface)] == iface:
                name, = struct.unpack_from('=I', data)
                padded = iface.ljust((len(iface) + 3) & ~3, b'\0')
                send(2, 0, name, len(iface), *struct.unpack(f'={len(padded)//4}I', padded), 1, 4)
                send(4, 0, 0, 5)

        def move(x, y):
            now = int(time.monotonic() * 1000) & 0xffffffff
            send(5, 1, now, int(x), int(y), 3200, 1080)
            send(5, 4)

        def button(down):
            now = int(time.monotonic() * 1000) & 0xffffffff
            send(5, 2, now, 0x110, 1 if down else 0)
            send(5, 4)

        return sock, move, button

    def _start_pick(self, start):
        """Start a picker and wait until its overlay is on both displays, however busy the computer is."""
        def corners():
            return [subprocess.run(['grim', '-t', 'ppm', '-g', f'{x},4 8x8', '-'], check=True,
                                   capture_output=True).stdout for x in (4, 1284)]
        before = corners()
        start()
        self.assertTrue(self._wait_for(lambda: all(a != b for a, b in zip(before, corners())), 15),
                        'The overlay did not appear on both displays')

    def test_selection_window_and_escape_on_mixed_scale_dual_displays(self):
        from PIL import Image

        outputs = capture.discover_outputs()
        by_name = {o['name']: o for o in outputs}
        self.assertEqual((by_name['HEADLESS-1']['x'], by_name['HEADLESS-1']['width'], by_name['HEADLESS-1']['height']), (0, 1280, 720))
        self.assertEqual((by_name['HEADLESS-2']['x'], by_name['HEADLESS-2']['width'], by_name['HEADLESS-2']['height']), (1280, 1920, 1080))

        # Paint a distinct solid background on each monitor + a bright orange dock bar
        # at the bottom center of HEADLESS-2 so pixel verification proves exact alignment.
        display = capture.Gdk.Display.get_default()
        markers = []
        for i in range(display.get_n_monitors()):
            mon = display.get_monitor(i)
            geo = mon.get_geometry()
            is_h2 = (geo.x == 1280)
            bg = capture.Gtk.Window()
            capture.Layer.init_for_window(bg)
            capture.Layer.set_monitor(bg, mon)
            capture.Layer.set_layer(bg, capture.Layer.Layer.BOTTOM)
            capture.Layer.set_exclusive_zone(bg, -1)
            for edge in (capture.Layer.Edge.TOP, capture.Layer.Edge.BOTTOM,
                         capture.Layer.Edge.LEFT, capture.Layer.Edge.RIGHT):
                capture.Layer.set_anchor(bg, edge, True)
            bg.set_app_paintable(True)

            def draw_bg(widget, ctx, h2=is_h2):
                if h2:
                    ctx.set_source_rgb(0.10, 0.16, 0.34)
                    ctx.paint()
                    # Simulated dock at bottom center of HEADLESS-2: local x=560..1360, y=990..1056
                    ctx.set_source_rgb(0.95, 0.52, 0.12)
                    ctx.rectangle(560, 990, 800, 66)
                    ctx.fill()
                else:
                    ctx.set_source_rgb(0.12, 0.65, 0.25)
                    ctx.paint()
                return True

            bg.connect('draw', draw_bg)
            bg.show_all()
            markers.append(bg)
        self.addCleanup(lambda: [w.destroy() for w in markers])
        self._pump(0.25)

        sock, move, button = self._virtual_pointer()
        self.addCleanup(sock.close)

        # 1. Selection around the dock at the bottom of HEADLESS-2 (global 1820..2660, 976..1068)
        picked = []
        from native_layers import NativeLayers
        # Use the real native picker. Keep its wallpaper and Dock off the
        # marked outputs so they cannot contaminate the pixel assertions.
        desktop = Mock(background='Dusk')
        with patch('native_layers.NativePanel'), patch('native_layers.NativeLauncher'):
            layers = desktop.layers = NativeLayers(desktop, '/work/build/Lumen.theme', Path('/'), {})
        self.addCleanup(layers.stop)
        layers.render = Mock()
        self.assertTrue(self._wait_for(lambda: layers.sizes.keys() == by_name.keys()))
        self._start_pick(lambda: layers.controls.start_pick('selection', [], outputs, picked.append))

        move(1820, 976)
        self._pump(0.08)
        button(True)
        self._pump(0.08)
        move(2660, 1068)
        self._pump(0.12)
        button(False)
        self.assertTrue(self._wait_for(lambda: len(picked) == 1), 'Selection overlay did not finish')
        self._pump(0.2)

        region = picked[0]
        self.assertIsNotNone(region)
        rx, ry, rw, rh = region
        self.assertAlmostEqual(rx, 1820, delta=2)
        self.assertAlmostEqual(ry, 976, delta=2)
        self.assertAlmostEqual(rw, 840, delta=4)
        self.assertAlmostEqual(rh, 92, delta=4)

        with tempfile.TemporaryDirectory() as tmp:
            shot = Path(tmp) / 'dock-selection.png'
            cmd = capture.build_grim_command(shot, mode='selection', pointer=False, region=region)
            subprocess.run(cmd, check=True)
            im = Image.open(shot).convert('RGBA')
            # 1.3333x physical resolution: ~1120 x 123
            self.assertAlmostEqual(im.width, round(rw * 4 / 3), delta=4)
            self.assertAlmostEqual(im.height, round(rh * 4 / 3), delta=4)
            pixels = list(im.getdata())
            # Must have zero transparent dead-space pixels and capture the orange dock bar.
            transparent = sum(1 for _, _, _, a in pixels if a < 250)
            orange = sum(1 for r, g, b, a in pixels if a > 250 and r > 200 and 100 < g < 170 and b < 70)
            green = sum(1 for r, g, b, a in pixels if a > 250 and g > 130 and r < 60 and b < 90)
            self.assertEqual(transparent, 0, 'Selection bled into transparent dead space')
            self.assertGreater(orange, len(pixels) * 0.4, f'Expected orange dock pixels, got {orange}/{len(pixels)}')
            self.assertEqual(green, 0, 'Selection captured pixels from HEADLESS-1 instead of HEADLESS-2')

        # 2. Screencopy probe for the same global region on HEADLESS-2
        helper = Path('/opt/lumen/lumen-screencopy')
        if helper.is_file():
            sc_out = capture.primary_output_for_region(region, outputs)
            self.assertEqual(sc_out, 'HEADLESS-2')
            probe_cmd = capture.build_screencopy_command(
                helper, pointer=False, fps=30, region=region, output_name=sc_out, probe=True
            )
            pw_s, ph_s, _ = subprocess.check_output(probe_cmd, text=True, timeout=5).strip().split()
            self.assertAlmostEqual(int(pw_s), round(rw * 4 / 3), delta=4)
            self.assertAlmostEqual(int(ph_s), round(rh * 4 / 3), delta=4)

        # 3. Real live windows across both displays (with identical titles!) verify:
        #    - labwc lumen-windows global coordinates on mixed scales
        #    - immediate hover highlight on cross-monitor enter-notify-event
        #    - exact window disambiguation & pixel-accurate grim capture on BOTH displays
        with tempfile.TemporaryDirectory() as win_tmp:
            helper_py = Path(win_tmp) / 'win.py'
            helper_py.write_text(
                'import gi, sys\n'
                'gi.require_version("Gtk", "3.0")\n'
                'from gi.repository import Gtk\n'
                'title, r, g, b, w, h = sys.argv[1], float(sys.argv[2]), float(sys.argv[3]), '
                'float(sys.argv[4]), int(sys.argv[5]), int(sys.argv[6])\n'
                'win = Gtk.Window(title=title)\n'
                'win.set_default_size(w, h)\n'
                'da = Gtk.DrawingArea()\n'
                'def draw(_w, ctx):\n'
                '    ctx.set_source_rgb(r, g, b); ctx.paint(); return True\n'
                'da.connect("draw", draw)\n'
                'win.add(da)\n'
                'win.show_all()\n'
                'Gtk.main()\n',
                encoding='utf-8',
            )
            snap_path = Path(os.environ['XDG_RUNTIME_DIR']) / 'lumen-windows'

            # Open identically-titled green window on HEADLESS-1 and orange window on HEADLESS-2.
            move(400, 300)
            self._pump(0.1)
            p_left = subprocess.Popen(['python3', str(helper_py), 'Shared Window', '0.12', '0.68', '0.28', '420', '280'])
            self.addCleanup(lambda: (p_left.terminate(), p_left.wait(timeout=5)))
            self.assertTrue(
                self._wait_for(lambda: len(capture.parse_windows_snapshot(snap_path)) >= 1),
                'Left test window did not appear in lumen-windows',
            )
            self._pump(0.25)

            move(2000, 400)
            self._pump(0.1)
            p_right = subprocess.Popen(['python3', str(helper_py), 'Shared Window', '0.92', '0.45', '0.12', '540', '360'])
            self.addCleanup(lambda: (p_right.terminate(), p_right.wait(timeout=5)))
            self.assertTrue(
                self._wait_for(lambda: len(capture.parse_windows_snapshot(snap_path)) >= 2),
                'Right test window did not appear in lumen-windows',
            )
            self._pump(0.25)

            live_wins = capture.parse_windows_snapshot(snap_path)
            win_left = next((w for w in live_wins if w['x'] < 1280), None)
            win_right = next((w for w in live_wins if w['x'] >= 1280), None)
            self.assertIsNotNone(win_left, f'Expected window on HEADLESS-1 in {live_wins}')
            self.assertIsNotNone(win_right, f'Expected window on HEADLESS-2 in {live_wins}')

            # Pick right window (on HEADLESS-2 @ 1.333x) and verify exact orange pixels.
            win_picked_r = []
            self._start_pick(lambda: layers.controls.start_pick('window', live_wins, outputs, win_picked_r.append))
            move(win_right['x'] + win_right['width'] // 2, win_right['y'] + win_right['height'] // 2)
            self._pump(.15)
            button(True)
            self._pump(0.06)
            button(False)
            self.assertTrue(self._wait_for(lambda: len(win_picked_r) == 1), 'Right window overlay did not finish')
            self.assertEqual(win_picked_r[0], win_right)
            self.assertEqual(capture.match_window(live_wins, win_picked_r[0]), win_right)
            self._pump(0.2)

            r_region = capture.clamp_region_to_outputs(
                (win_right['x'], win_right['y'], win_right['width'], win_right['height']), outputs
            )
            r_shot = Path(win_tmp) / 'win-right.png'
            subprocess.run(capture.build_grim_command(r_shot, mode='window', pointer=False, region=r_region), check=True)
            im_r = Image.open(r_shot).convert('RGBA')
            self.assertAlmostEqual(im_r.width, round(r_region[2] * 4 / 3), delta=4)
            self.assertAlmostEqual(im_r.height, round(r_region[3] * 4 / 3), delta=4)
            r_px = list(im_r.getdata())
            self.assertEqual(sum(1 for _, _, _, a in r_px if a < 250), 0)
            self.assertGreater(sum(1 for r, g, b, _ in r_px if r > 200 and 80 < g < 160 and b < 70), len(r_px) * 0.6)
            self.assertEqual(sum(1 for r, g, b, _ in r_px if g > 140 and r < 60 and b < 100), 0)

            # Pick left window (on HEADLESS-1 @ 1.5x) via cross-monitor jump (enter-notify-event)
            # and verify immediate hover highlight + exact green pixels.
            win_picked_l = []
            self._start_pick(lambda: layers.controls.start_pick('window', live_wins, outputs, win_picked_l.append))
            move(win_left['x'] + win_left['width'] // 2, win_left['y'] + win_left['height'] // 2)
            self._pump(.15)
            button(True)
            self._pump(0.06)
            button(False)
            self.assertTrue(self._wait_for(lambda: len(win_picked_l) == 1), 'Left window overlay did not finish')
            self.assertEqual(win_picked_l[0], win_left)
            self.assertEqual(capture.match_window(live_wins, win_picked_l[0]), win_left)
            self._pump(0.2)

            l_region = capture.clamp_region_to_outputs(
                (win_left['x'], win_left['y'], win_left['width'], win_left['height']), outputs
            )
            l_shot = Path(win_tmp) / 'win-left.png'
            subprocess.run(capture.build_grim_command(l_shot, mode='window', pointer=False, region=l_region), check=True)
            im_l = Image.open(l_shot).convert('RGBA')
            self.assertAlmostEqual(im_l.width, round(l_region[2] * 3 / 2), delta=4)
            self.assertAlmostEqual(im_l.height, round(l_region[3] * 3 / 2), delta=4)
            l_px = list(im_l.getdata())
            self.assertEqual(sum(1 for _, _, _, a in l_px if a < 250), 0)
            self.assertGreater(sum(1 for r, g, b, _ in l_px if g > 140 and r < 60 and b < 100), len(l_px) * 0.6)
            self.assertEqual(sum(1 for r, g, b, _ in l_px if r > 200 and 80 < g < 160 and b < 70), 0)

        # 4. Pressing Escape cancels cleanly even after pointer activity on HEADLESS-1.
        # Prime the headless seat's keyboard capability once so GTK binds wl_keyboard
        # (a real desktop always has a physical keyboard on the seat).
        subprocess.run(['wtype', '-k', 'Shift_L'], check=True)
        self._pump(0.1)
        cancelled = []

        def on_cancel(res):
            cancelled.append(res)
            capture.Gtk.main_quit()

        overlay_esc = layers.controls.start_pick('selection', [], outputs, on_cancel)
        move_id = capture.GLib.timeout_add(150, lambda: (move(300, 200), False)[1])
        esc_procs = []
        esc_id = capture.GLib.timeout_add(
            260, lambda: (esc_procs.append(subprocess.Popen(['wtype', '-k', 'Escape'])), False)[1]
        )
        timeout_id = capture.GLib.timeout_add(
            2000, lambda: (overlay_esc._finish('TIMEOUT'), False)[1]
        )
        capture.Gtk.main()
        for src_id in (move_id, esc_id, timeout_id):
            try:
                capture.GLib.source_remove(src_id)
            except Exception:
                pass
        for proc in esc_procs:
            proc.wait(timeout=5)
        self.assertEqual(cancelled, [None], 'Escape did not cancel multi-monitor overlay')
        self._pump(0.15)


if __name__ == '__main__':
    unittest.main()
