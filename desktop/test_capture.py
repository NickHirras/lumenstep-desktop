# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit, Cairo icon, and real FFmpeg Hybrid MP4 crash-recovery tests for desktop/capture.py."""
from datetime import datetime
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest
import wave

sys.path.insert(0, str(Path(__file__).resolve().parent))
import capture
import shutter


class CaptureUnitTests(unittest.TestCase):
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

    def test_clamp_region_and_even_dimensions(self):
        self.assertEqual(capture.clamp_region((100, 100, -40, -20), (0, 0, 800, 600)), (60, 80, 40, 20))
        self.assertEqual(capture.clamp_region((-20, 50, 100, 700), (0, 0, 800, 600)), (0, 50, 80, 550))
        self.assertEqual(capture.even_dimensions(841, 523), (840, 522))
        self.assertEqual(capture.even_dimensions(1, 1), (2, 2))

    def test_windows_snapshot_parsing_and_hit_test(self):
        with tempfile.TemporaryDirectory() as tmp:
            snap = Path(tmp) / 'lumen-windows'
            snap.write_text(json.dumps([
                {'app_id': 'LumenCapture', 'title': 'Screenshot & Recording', 'x': 200, 'y': 200, 'width': 540, 'height': 400, 'active': True},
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
            '/opt/lumen/lumen-screencopy', pointer=False, fps=24, region=(10, 20, 400, 300), probe=True
        )
        self.assertEqual(c2, ['/opt/lumen/lumen-screencopy', '--cursor', '0', '--fps', '24', '--region', '10,20,400,300', '--probe'])

    def test_ffmpeg_command_toggle_combinations(self):
        # Video only
        c = capture.build_ffmpeg_command('/tmp/v.mp4', width=801, height=601, pixfmt='bgr0', fps=30)
        self.assertIn('-an', c)
        self.assertIn('+hybrid_fragmented', c)
        self.assertIn('scale=800:600,format=yuv420p[vout]', c[c.index('-filter_complex') + 1])

        # Device audio + mic audio -> amix
        c2 = capture.build_ffmpeg_command(
            '/tmp/v.mp4', width=1280, height=720, device_audio='sink.monitor', mic_audio='mic.in'
        )
        fc2 = c2[c2.index('-filter_complex') + 1]
        self.assertIn('amix=inputs=2', fc2)
        self.assertIn('-c:a', c2)
        self.assertIn('aac', c2)
        self.assertIn('-shortest', c2)

        # Webcam PiP + single audio
        c3 = capture.build_ffmpeg_command(
            '/tmp/v.mp4', width=1280, height=720, mic_audio='mic.in', webcam_device='/dev/video0'
        )
        fc3 = c3[c3.index('-filter_complex') + 1]
        self.assertIn('overlay=W-w-16:H-h-16', fc3)
        self.assertIn('/dev/video0', c3)
        self.assertIn('2:a', c3)

    def test_preferences_roundtrip_and_preview_isolation(self):
        with tempfile.TemporaryDirectory() as tmp:
            cfg = Path(tmp) / 'capture.json'
            prefs = capture.load_preferences(True, cfg)
            self.assertTrue(prefs['clipboard'])
            prefs.update(clipboard=False, mode='window', kind='recording', pointer=False, deviceAudio=True, micAudio=True, webcam=True, delay=5)
            capture.save_preferences(True, prefs, cfg)
            loaded = capture.load_preferences(True, cfg)
            self.assertEqual(loaded['mode'], 'window')
            self.assertEqual(loaded['kind'], 'recording')
            self.assertEqual(loaded['pointer'], False)
            self.assertFalse(loaded['clipboard'])
            self.assertEqual(loaded['deviceAudio'], True)
            self.assertEqual(loaded['micAudio'], True)
            self.assertEqual(loaded['webcam'], True)
            self.assertEqual(loaded['delay'], 5)
            # Preview ignores disk config
            preview = capture.load_preferences(False, cfg)
            self.assertEqual(preview['mode'], 'screen')
            self.assertEqual(preview['delay'], 0)

    def test_shutter_wav_synthesis(self):
        with tempfile.TemporaryDirectory() as tmp:
            wav_path = Path(tmp) / 'shutter.wav'
            shutter.synthesize_shutter(wav_path)
            self.assertTrue(wav_path.is_file())
            with wave.open(str(wav_path), 'rb') as w:
                self.assertEqual(w.getnchannels(), 1)
                self.assertEqual(w.getsampwidth(), 2)
                self.assertEqual(w.getframerate(), 44100)
                self.assertGreater(w.getnframes(), 4000)
                data = w.readframes(w.getnframes())
                self.assertTrue(any(b != 0 for b in data))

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

    @unittest.skipIf(not (shutil.which('ffmpeg') and shutil.which('ffprobe')), 'ffmpeg/ffprobe unavailable')
    def test_hybrid_mp4_clean_and_crash_recovery(self):
        with tempfile.TemporaryDirectory() as tmp:
            flags = capture.ffmpeg_hybrid_movflags()
            w, h, fps = 320, 240, 20
            frame = bytes([40, 120, 210, 255]) * (w * h)

            # 1. Clean stop with webcam PiP overlay
            clean_mp4 = Path(tmp) / 'clean.mp4'
            cmd_clean = capture.build_ffmpeg_command(
                clean_mp4, width=w, height=h, pixfmt='bgr0', fps=fps,
                webcam_device='testsrc2', hybrid_flags=flags
            )
            proc = subprocess.Popen(cmd_clean, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            _, err = proc.communicate(input=frame * 30, timeout=20)
            self.assertEqual(proc.returncode, 0, err.decode('utf-8', 'replace'))
            probe = json.loads(subprocess.check_output(
                ['ffprobe', '-v', 'error', '-show_format', '-show_streams', '-of', 'json', str(clean_mp4)],
                text=True
            ))
            self.assertEqual(probe['streams'][0]['codec_name'], 'h264')
            self.assertEqual(probe['streams'][0]['width'], 320)

            # 2. Sudden SIGKILL mid-recording -> Hybrid MP4 must still be valid & readable!
            crashed_mp4 = Path(tmp) / 'crashed.mp4'
            cmd_crash = capture.build_ffmpeg_command(
                crashed_mp4, width=w, height=h, pixfmt='bgr0', fps=fps, hybrid_flags=flags
            )
            proc2 = subprocess.Popen(cmd_crash, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            try:
                for _ in range(70):
                    proc2.stdin.write(frame)
                    proc2.stdin.flush()
                    time.sleep(0.03)
                proc2.send_signal(signal.SIGKILL)
                proc2.wait(timeout=5)
            finally:
                for stream in (proc2.stdin, proc2.stdout, proc2.stderr):
                    if stream:
                        try:
                            stream.close()
                        except OSError:
                            pass
            self.assertTrue(crashed_mp4.is_file() and crashed_mp4.stat().st_size > 0)
            probe2 = json.loads(subprocess.check_output(
                ['ffprobe', '-v', 'error', '-show_format', '-show_streams', '-of', 'json', str(crashed_mp4)],
                text=True
            ))
            self.assertEqual(probe2['streams'][0]['codec_name'], 'h264')
            self.assertGreater(float(probe2['format']['duration']), 0.5)


if __name__ == '__main__':
    unittest.main()
